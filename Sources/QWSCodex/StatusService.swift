import Foundation
import QWSCore

/// Everything a UI needs to show "where are we and what happens next". Shared by CLI and app.
public struct StatusSnapshot: Sendable {
    public var now: Date
    public var config: AppConfig
    /// `live` = read just now, `cached` = last stored reading, `none` = no reading.
    public var source: String
    public var reading: QuotaReading?
    public var account: AccountSummary?
    public var readError: String?
    public var window: ShortWindowView
    public var action: EngineAction
    public var route: RouteReport
    public var today: [BlockOccurrence]
    /// Estimates only — never present these as confirmed refreshes.
    public var forecast: [ForecastEntry]
    /// Recent sanitized readings (for usage-rate estimation).
    public var recentReadings: [QuotaReading]
    public var lastSleep: SleepWindow?
    public var missedAnchors: [MissedAnchor]
    /// Most recent open-window attempt by this app (any outcome).
    public var lastAnchor: AnchorAttempt?
    /// The app's last open-window attempts (newest last), for timelines.
    public var recentAnchors: [AnchorAttempt] = []
    /// No Codex executable could be found on this Mac.
    public var runtimeMissing: Bool = false
    /// A gate that stops app requests whatever the window phase (see `DecisionEngine.standingBlock`).
    public var standingBlock: Reason? = nil
    /// One shared verdict on whether the app may send a background request right now (see `SendGate`).
    public var executability: Executability = .ready
}

public enum StatusService {
    /// Decisions that stop the app from opening windows regardless of the plan.
    public static let blockingCodes: Set<String> = ["engine.paused", "engine.weekly_low", "engine.usage_not_allowed",
                                                    "engine.no_short_window", "engine.observe_only"]

    /// Loads config, optionally reads Codex live (read-only), classifies with the previous stored reading,
    /// evaluates the engine and produces a forecast. Never sends a model request.
    public static func snapshot(store: ConfigStore, live: Bool, confirm: Bool = false, clientVersion: String,
                                now: Date = Date()) throws -> StatusSnapshot {
        let config = try store.load()
        var state = store.loadState()
        let calendar = config.plan.calendar()

        var source = "none"
        var account: AccountSummary?
        var latest: QuotaReading?
        var readError: String?
        var runtimeMissing = false
        if !live {
            latest = state.recentReadings.last
            source = latest == nil ? "none" : "cached"
        } else if let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first {
            do {
                let series = try CodexStatusReader.readSeries(runtime: runtime, salt: try store.installSalt(), clientVersion: clientVersion,
                                                              count: confirm ? 2 : 1, interval: 25)
                for s in series {
                    state.record(s.reading)
                    try? store.appendHistory(HistorySample(reading: s.reading, strategy: config.effectiveStrategy?.id, paused: config.paused,
                                                       workBlocks: config.opening.mode == .automatic ? [] : config.activeProfile?.workBlocks))
                }
                latest = series.last?.reading
                account = series.last?.account
                source = "live"
                // Append under the lock rather than overwriting the whole state (sleep/notice fields may have changed).
                _ = try? store.updateState { st in for s in series { st.record(s.reading) } }
            } catch {
                readError = "\(error)"
                latest = state.recentReadings.last
                source = latest == nil ? "none" : "cached"
            }
        } else {
            readError = "未找到可用的 Codex 运行时"
            runtimeMissing = true
        }

        var window: ShortWindowView
        if let latest {
            let previous = state.recentReadings.last { r in
                let age = latest.readAt.timeIntervalSince(r.readAt)
                return age >= 20 && age <= 900
            }
            window = WindowClassifier.classify(latest: latest, previous: previous)
            // A cached "running" window whose refresh time has already passed is not running any more.
            if window.phase == .active, let r = window.resetsAt, r <= now {
                window = ShortWindowView(phase: .unanchored, confirmed: false, usedPercent: 0, windowMinutes: window.windowMinutes,
                                         observedAt: latest.readAt, evidence: "unanchored.cached_reset_passed")
            }
        } else {
            window = .unknown(at: now, evidence: readError == nil ? "unknown.no_reading" : "unknown.read_failed")
        }
        let strategy = config.effectiveStrategy
        let ledgerCorrupt = (try? store.loadAnchorLedgerChecked()) == nil
        let ledger = store.loadAnchorLedger().attempts
        // Records of the account currently signed in (A's targets neither block nor stand in for B's).
        let handled = AnchorLedger(attempts: ledger).handledTargets(for: latest?.accountTag)
        let executability = SendGate.evaluate(config: config, reading: latest, accountType: account?.type ?? latest?.accountType,
                                              window: window, now: now, ledgerCorrupt: ledgerCorrupt)
        // Only reading-shape checks (pool, window length, weekly period, window state); the gates already cover
        // pause, weekly amount, usage permission, strategy and the authorized account.
        let evidence = QuotaEvidence.checks(reading: latest, accountType: account?.type ?? latest?.accountType, now: now,
                                            minWeeklyRemaining: config.safety.minWeeklyRemainingPercent)
            .filter { !$0.ok && ["pool", "short_window", "window_state", "weekly_invalid"].contains($0.id) }
            .map(\.message)
        let plan = config.opening.mode == .automatic ? Plan() : config.plan
        var input = EngineInput(now: now, plan: plan, strategy: strategy, paused: config.isPaused(at: now),
                                window: window, weeklyUsedPercent: latest?.weekly?.usedPercent,
                                ordinaryUsageAllowed: latest?.ordinaryUsageAllowed, safety: config.safety,
                                handledTargets: handled, evidenceFailures: evidence, justWoke: state.justWoke(at: now))
        input.wakeSleep = state.lastClosedSleep
        var action = DecisionEngine.evaluate(input)
        let block = DecisionEngine.standingBlock(input)
        // The shared gate wins over the strategy's wish when the window is not running: overview, menu, CLI and
        // forecast then all say the same thing about why nothing will be sent (review 12-26 v2).
        if window.phase != .active, let blocked = executability.block {
            action = .wait(until: nil, plannedAnchor: nil, blocked)
        }
        let dayStart = calendar.startOfDay(for: now)
        let today = plan.blocks(from: dayStart, to: dayStart.addingTimeInterval(86_400), calendar: calendar)
        var forecast: [ForecastEntry] = []
        if window.phase == .active || window.phase == .unanchored {
            // Forecast app actions only when rule and eligibility pass (a reading slightly older than "fresh" still
            // shows the plan as an estimate; unknown, contradictory or long-stale readings show none).
            let appActs = executability.eligible && block == nil
            forecast = Forecaster.forecast(plan: plan, strategy: appActs ? strategy : nil, window: window,
                                           now: now, safety: config.safety, handledTargets: handled)
        }
        return StatusSnapshot(now: now, config: config, source: source, reading: latest, account: account, readError: readError,
                              window: window, action: action, route: CodexEnvironment.routeReport(), today: today, forecast: forecast,
                              recentReadings: state.recentReadings, lastSleep: state.lastClosedSleep,
                              missedAnchors: state.missedAnchors, lastAnchor: ledger.last, recentAnchors: Array(ledger.suffix(20)),
                              runtimeMissing: runtimeMissing, standingBlock: block, executability: executability)
    }
}
