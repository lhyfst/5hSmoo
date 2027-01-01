import Foundation
import QWSCore

/// Read-only access to the account's limits (injectable for tests).
public protocol QuotaReader: Sendable {
    /// `count` reads, `interval` seconds apart.
    func read(count: Int, interval: TimeInterval) throws -> [CodexStatus]
    /// A single session, with an interruptible wait supplied by the scheduled executor.
    func readPair(waitForSecond: () throws -> Void) throws -> [CodexStatus]
}

public extension QuotaReader {
    func readPair(waitForSecond: () throws -> Void) throws -> [CodexStatus] {
        let first = try read(count: 1, interval: 0)
        try waitForSecond()
        return first + (try read(count: 1, interval: 0))
    }
}

public struct LiveQuotaReader: QuotaReader {
    public var runtime: CodexRuntime
    public var salt: String
    public var clientVersion: String

    public init(runtime: CodexRuntime, salt: String, clientVersion: String) {
        self.runtime = runtime
        self.salt = salt
        self.clientVersion = clientVersion
    }

    public func read(count: Int, interval: TimeInterval) throws -> [CodexStatus] {
        try CodexStatusReader.readSeries(runtime: runtime, salt: salt, clientVersion: clientVersion, count: count, interval: interval)
    }

    public func readPair(waitForSecond: () throws -> Void) throws -> [CodexStatus] {
        try CodexStatusReader.readSeries(runtime: runtime, salt: salt, clientVersion: clientVersion, count: 2, waitForNext: waitForSecond)
    }
}

public struct PreflightCheck: Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var message: String
}

public struct AnchorPreflight: Sendable {
    public var checks: [PreflightCheck] = []
    public var window: ShortWindowView?
    public var decision: Reason?
    public var command: [String] = []

    public var passed: Bool { !checks.isEmpty && checks.allSatisfy(\.ok) }
    public var firstFailure: PreflightCheck? { checks.first { !$0.ok } }
}

public enum AnchorRunResult: Sendable {
    case skipped(Reason, AnchorPreflight?)
    case dryRun(AnchorPreflight)
    case attempted(AnchorAttempt, AnchorPreflight)

    public var attempt: AnchorAttempt? {
        if case .attempted(let a, _) = self { return a }
        return nil
    }

    public var reason: Reason {
        switch self {
        case .skipped(let r, _): return r
        case .dryRun(let p): return p.decision ?? Reason("executor.dry_run", tr("预检通过（未发送）", "All checks passed (nothing sent)"))
        case .attempted(let a, _): return Reason("executor.\(a.status.rawValue)", AnchorText.statusText(a))
        }
    }
}

public enum AnchorText {
    /// `HH:mm` today, otherwise `M-d HH:mm`.
    public static func clock(_ d: Date, calendar: Calendar, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.timeZone = calendar.timeZone
        f.dateFormat = calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : "M-d HH:mm"
        return f.string(from: d)
    }

    public static func statusText(_ a: AnchorAttempt, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        let at = f.string(from: a.startedAt)
        let resets = a.resetsAt.map { f.string(from: $0) }
        switch a.status {
        case .sending: return tr("\(at) 正在开窗…", "\(at) opening…")
        case .confirmed: return tr("\(at) 软件开窗，已确认", "\(at) opened by the app, confirmed") + (resets.map { tr("，\($0) 刷新", ", refreshes \($0)") } ?? "")
        case .preempted: return tr("\(at) 发送时窗口已被别处开启", "\(at) the window had already been opened elsewhere") + (resets.map { tr("，\($0) 刷新", ", refreshes \($0)") } ?? "")
        case .notCounted: return tr("\(at) 请求已发送，但窗口没有开始计时（可能没有计入订阅额度）", "\(at) sent, but the window did not start (it may not count toward the subscription)")
        case .failed: return tr("\(at) 开窗失败", "\(at) opening failed") + (a.usageLimitHint ? tr("（提示额度受限）", " (usage limit mentioned)") : "")
        case .unverified: return tr("\(at) 已发送，暂未确认窗口是否开启", "\(at) sent, not yet confirmed whether the window started") + (a.note == "account_changed" ? tr("（回读时账号已变化）", " (the account changed during read-back)") : tr("；不会自动重发", "; it will not be re-sent"))
        case .abandoned: return tr("\(at) 开窗中断（进程未完成）", "\(at) opening interrupted (process did not finish)")
        }
    }
}

/// Sends one minimal request only when the short window is confirmed idle and every gate passes,
/// then verifies from read-back whether the window really started. Never re-sends within one run.
public final class AnchorExecutor: @unchecked Sendable {
    public struct Timing: Sendable {
        /// Spacing of the two pre-send reads (confirms the floating, i.e. idle, state).
        public var confirmInterval: TimeInterval = 25
        /// Waits before each read-back after sending.
        public var verifyDelays: [TimeInterval] = [12, 25, 40]
        /// How far the observed anchor may be from our send interval and still count as ours.
        public var tolerance: TimeInterval = 180
        public var sendTimeout: TimeInterval = 150

        public init() {}
    }

    let store: ConfigStore
    let reader: QuotaReader
    let sender: AnchorSender
    let continuationGateway: ThreadGateway?
    let timing: Timing
    let now: @Sendable () -> Date
    let sleep: @Sendable (TimeInterval) -> Void

    public init(store: ConfigStore, reader: QuotaReader, sender: AnchorSender, continuationGateway: ThreadGateway? = nil, timing: Timing = Timing(),
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.store = store
        self.reader = reader
        self.sender = sender
        self.continuationGateway = continuationGateway
        self.timing = timing
        self.now = now
        self.sleep = sleep
    }

    /// Builds the production executor: discovered Codex runtime, empty sandbox directory, official-route sender.
    public static func live(store: ConfigStore, clientVersion: String) throws -> AnchorExecutor {
        let config = try store.load()
        guard let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first else {
            throw AppServerError.launchFailed(tr("未找到可用的 Codex 运行时", "No usable Codex runtime found"))
        }
        let sandbox = try store.anchorSandboxDirectory()
        let salt = try store.installSalt()
        return AnchorExecutor(store: store,
                              reader: LiveQuotaReader(runtime: runtime, salt: salt, clientVersion: clientVersion),
                              sender: CodexExecSender(executable: runtime.path, workingDirectory: sandbox.path, model: config.anchorModel),
                              continuationGateway: LiveThreadGateway(runtime: runtime, clientVersion: clientVersion))
    }

    /// Runs once and records the outcome in the debugging log.
    public func run(trigger: AnchorTrigger, dryRun: Bool = false, expectedTarget: Date? = nil,
                    authorized: @escaping @Sendable (Bool) -> Bool = { _ in true }) -> AnchorRunResult {
        let result = runOnce(trigger: trigger, dryRun: dryRun, expectedTarget: expectedTarget, authorized: authorized)
        let who = trigger == .manual ? "手动" : "自动"
        switch result {
        case .attempted(let a, _):
            store.log("anchor", "anchor.\(a.status.rawValue)", "\(who)开窗：\(AnchorText.statusText(a))（exit \(a.exit ?? "?")）")
        case .dryRun:
            store.log("anchor", "anchor.dry_run", "\(who)预检通过（未发送）")
        case .skipped(let r, _):
            store.log("anchor", r.code, "\(who)开窗未发送：\(r.message)")
        }
        return result
    }

    /// Only an observed Windows opening can wait for the previous window. Its first pair must
    /// show one fixed reset, or straddle that reset. Neither read counts as proof of idle.
    private func pendingReset(_ pair: [CodexStatus], target: Date, config: AppConfig, ledger: AnchorLedger) -> Date? {
        guard pair.count == 2 else { return nil }
        let first = pair[0].reading, last = pair[1].reading
        let opening = target.addingTimeInterval(-TimeInterval(RefreshProfile.windowMinutes * 60))
        guard let tag = first.accountTag, last.accountTag == tag,
              first.readAt >= opening, first.readAt < last.readAt, last.readAt <= now(),
              let reset = first.short?.resetsAt, reset > first.readAt,
              reset.timeIntervalSince(opening) <= TargetTimesStrategy.onTimeGrace,
              last.readAt < reset ? last.short?.resetsAt == reset : WindowClassifier.classify(latest: last).phase == .unanchored else { return nil }
        for status in pair {
            let r = status.reading
            guard SendGate.supportedPlans.contains(r.planType?.lowercased() ?? ""),
                  let short = r.short, (0...100).contains(short.usedPercent),
                  let weekly = r.weekly, (0...100).contains(weekly.usedPercent) else { return nil }
            // A known exhausted short window may deny usage until reset. Both fresh reads
            // below must independently grant it again before either dispatch path can run.
            for check in QuotaEvidence.checks(reading: r, accountType: status.account.type, now: r.readAt,
                                              minWeeklyRemaining: config.safety.minWeeklyRemainingPercent) where !check.ok {
                guard check.id == "usage_allowed", r.ordinaryUsageAllowed == false,
                      short.usedPercent == 100, short.resetsAt == reset else { return nil }
            }
        }
        // Use every attempt, even a failed one; this is a recheck before a first dispatch, never a retry.
        let earliestSend = max(now(), reset).addingTimeInterval(timing.confirmInterval)
        let context = StrategyContext(now: earliestSend, plan: config.plan, weeklyUsedPercent: last.weekly?.usedPercent,
                                      handledTargets: ledger.attempts(for: tag).compactMap(\.targetAt), requiredTarget: target)
        guard AnchorPolicy.blockReason(ledger, now: now(), windowLength: context.windowLength, accountTag: tag) == nil,
              let strategy = config.effectiveStrategy,
              case .anchorNow(let decision) = strategy.decide(context), decision.target == target,
              decision.code == "targets.anchor_on_time" else { return nil }
        return reset
    }

    /// Poll the tray's existing host/grant check while waiting. Bound even a stalled or jumping wall clock.
    private func waitForRead(until date: Date, deadline: Date, authorized: (Bool) -> Bool) -> Bool {
        for _ in 0...Int(TargetTimesStrategy.onTimeGrace) {
            guard authorized(false) else { return false }
            let start = now()
            guard start <= deadline else { return false }
            if start >= date { return true }
            sleep(min(1, date.timeIntervalSince(start)))
            let elapsed = now().timeIntervalSince(start)
            guard elapsed > 0, elapsed <= 10 else { return false }
        }
        return false
    }

    private func runOnce(trigger: AnchorTrigger, dryRun: Bool, expectedTarget: Date?,
                         authorized: @escaping @Sendable (Bool) -> Bool) -> AnchorRunResult {
        let revoked = Reason("executor.authorization_changed", tr("授权或托盘状态已改变，本次不发送", "Authorization or scheduler lifetime changed; nothing sent"))
        guard authorized(false) else { return .skipped(revoked, nil) }
        var config: AppConfig
        do { config = try store.load() } catch {
            return .skipped(Reason("executor.config", "\(error)"), nil)
        }
        if trigger == .scheduled {
            // Use the same mode-aware rule gate as the status, menu and CLI.
            if let block = SendGate.ruleBlock(config: config, now: now(), ledgerCorrupt: false) {
                return .skipped(block.code == "engine.automation_off"
                                ? Reason("executor.consent_off", block.message)
                                : (block.code == "engine.no_targets" ? Reason("executor.no_targets", block.message)
                                   : (block.code == "engine.strategy_not_allowed" ? Reason("executor.strategy_not_allowed", block.message) : block)), nil)
            }
        }
        guard let lock = store.tryAcquireExecutorLock() else {
            return .skipped(Reason("executor.busy", tr("另一个开窗流程正在进行", "Another opening is in progress")), nil)
        }
        defer { lock.release() }

        // The ledger is the only memory of what was already sent: if it cannot be read, nothing is sent.
        let ledger: AnchorLedger
        do {
            try store.updateAnchorLedger { AnchorPolicy.expireStale(&$0, now: self.now()) }
            ledger = try store.loadAnchorLedgerChecked()
        } catch {
            return .skipped(Reason("executor.ledger_corrupt", "\(error)"), nil)
        }
        let windowLength: TimeInterval = 300 * 60
        // Global guard first (in flight, total cap over every identity); per-identity rules once the reads say who.
        if let block = AnchorPolicy.globalBlockReason(ledger, now: now(), windowLength: windowLength) {
            return .skipped(block, nil)
        }

        // 1. Two pre-send reads.
        var preflight = AnchorPreflight(command: sender.commandLine)
        var pre: [CodexStatus]
        do {
            pre = try reader.read(count: 2, interval: timing.confirmInterval)
            record(pre, config: config)
            if trigger == .scheduled, !dryRun, let expectedTarget,
               let reset = pendingReset(pre, target: expectedTarget, config: config, ledger: ledger) {
                let tag = pre[0].reading.accountTag
                let deadline = expectedTarget.addingTimeInterval(-windowLength + TargetTimesStrategy.onTimeGrace)
                // Replace the pair exactly once, in one fresh session, before reserving anything.
                let latestStart = deadline.addingTimeInterval(-timing.confirmInterval)
                guard waitForRead(until: reset, deadline: latestStart, authorized: authorized),
                      let live = try? store.load(), live.dispatchSignature == config.dispatchSignature else { return .skipped(revoked, nil) }
                do {
                    pre = try reader.readPair {
                        let due = now().addingTimeInterval(timing.confirmInterval)
                        guard due <= deadline, waitForRead(until: due, deadline: deadline, authorized: authorized) else {
                            throw CancellationError()
                        }
                    }
                } catch is CancellationError { return .skipped(revoked, nil) }
                guard pre.count == 2, pre[0].reading.readAt >= reset, pre[1].reading.readAt <= now(),
                      pre[1].reading.readAt.timeIntervalSince(pre[0].reading.readAt) >= timing.confirmInterval else {
                    return .skipped(Reason("executor.read_failed", tr("没有新读数", "No fresh reading")), nil)
                }
                record(pre, config: config)
                guard pre.allSatisfy({ $0.reading.accountTag == tag }) else {
                    return .skipped(Reason("preflight.same_account", tr("复核期间账号已变化", "Account changed during recheck")), nil)
                }
                guard authorized(false), (try? store.loadAnchorLedgerChecked()) == ledger else { return .skipped(revoked, nil) }
            }
        } catch {
            return .skipped(Reason("executor.read_failed", tr("读取额度失败（\(AppServerError.code(of: error))）", "Reading the quota failed (\(AppServerError.code(of: error)))")), nil)
        }
        let readTime = now()
        guard pre.count == 2, let latest = pre.last,
              pre.allSatisfy({ $0.reading.readAt <= readTime && readTime.timeIntervalSince($0.reading.readAt) <= config.safety.maxReadingAgeSeconds }) else {
            return .skipped(Reason("executor.read_failed", tr("没有两次新读数", "Two fresh readings are required")), nil)
        }
        let previous = pre[0].reading
        let view = WindowClassifier.classify(latest: latest.reading, previous: previous)
        preflight.window = view

        func check(_ id: String, _ ok: Bool, _ message: String) { preflight.checks.append(PreflightCheck(id: id, ok: ok, message: message)) }
        // Every read of the pair must pass on its own (review 12-26 v3: a bad first read was masked by a good second
        // one). Account type, pool, window length, weekly period, usage permission and window state per read.
        for (i, status) in pre.enumerated() {
            let type = status.account.type ?? status.reading.accountType
            for c in QuotaEvidence.checks(reading: status.reading, accountType: type, now: status.reading.readAt,
                                          minWeeklyRemaining: config.safety.minWeeklyRemainingPercent) where !c.ok || i == pre.count - 1 {
                check(c.id, c.ok, pre.count > 1 && i < pre.count - 1 ? tr("第一次读数：", "First read: ") + c.message : c.message)
            }
            if i == 0, view.phase == .unanchored, WindowClassifier.classify(latest: previous).phase != .unanchored {
                check("window_idle", false, tr("第一次读数不为空闲，无法证明窗口连续空闲", "The first read does not support a continuously idle window"))
            }
            if let short = status.reading.short, !(0...100).contains(short.usedPercent) {
                check("window_state", false, tr("读数中的用量百分比超出范围", "A usage percentage in the reading is out of range"))
            }
            if let weekly = status.reading.weekly, !(0...100).contains(weekly.usedPercent) {
                check("weekly_invalid", false, tr("周额度百分比超出范围", "The weekly percentage is out of range"))
            }
            if trigger == .scheduled, !SendGate.supportedPlans.contains(status.reading.planType?.lowercased() ?? "") {
                check("plan", false, tr("后台开窗仅支持个人 Plus 账号", "Background opening requires a personal Plus account"))
            }
        }
        if Set(pre.map { $0.reading.pool ?? "codex" }).count > 1 {
            check("pool", false, tr("两次读数来自不同额度池", "The two reads come from different quota pools"))
        }
        // Identity must be checkable: both reads carry the same (hashed) account id. Which account may send is a
        // machine rule now (no long-term binding); identity only links records and catches a switch mid-run.
        let tags = pre.map(\.reading.accountTag)
        if tags.contains(where: { $0 == nil }) {
            check("same_account", false, tr("后端没有返回账号标识，无法核对是同一账号", "The service returned no account id; cannot check it is the same account"))
        } else {
            check("same_account", Set(tags).count == 1, Set(tags).count == 1 ? tr("两次读数为同一账号", "Both reads are the same account") : tr("两次读数账号不一致", "The two reads are different accounts"))
        }
        let currentTag = tags.last ?? nil
        if trigger == .scheduled {
            let plan = latest.reading.planType?.lowercased()
            let ok = plan.map(SendGate.supportedPlans.contains) ?? false
            check("plan", ok, ok ? tr("个人 Plus 账号", "Personal Plus account")
                  : tr("首发版只为个人 Plus 账号自动开窗（当前：\(latest.reading.planType ?? "未知")）", "This release opens automatically only for personal Plus accounts (current: \(latest.reading.planType ?? "unknown"))"))
        }
        if let block = AnchorPolicy.blockReason(ledger, now: now(), windowLength: windowLength, accountTag: currentTag),
           trigger == .manual || preflight.passed {
            check("ledger", false, block.message)
            preflight.decision = block
            return .skipped(block, preflight)
        }
        let idle = view.phase == .unanchored && view.confirmed
        let cal = config.plan.calendar()
        var idleHint: String?
        let idleMessage: String
        var idleCheckID = "window_idle"
        switch view.phase {
        case .unanchored where view.confirmed:
            idleMessage = tr("窗口空闲（两次读数确认）", "Window idle (confirmed by two reads)")
        case .active:
            let used = view.usedPercent.map { "\(Int($0.rounded()))%" } ?? "?"
            let resets = view.resetsAt.map { AnchorText.clock($0, calendar: cal, now: now()) } ?? "?"
            if WindowClassifier.classify(latest: previous).phase == .unanchored, view.anchoredAt.map({ $0 > previous.readAt.addingTimeInterval(-5) }) ?? false {
                // Opened between our two reads — most likely by the user. Nothing to send.
                idleCheckID = "user_opened"
                idleMessage = tr("两次读取之间窗口已被开启（多半是你正在使用），约 \(resets) 刷新", "The window was opened between the two reads (probably by you), refreshes around \(resets)")
                idleHint = tr("本次无需发送", "Nothing to send")
            } else {
                idleMessage = tr("窗口已在进行中：已用 \(used)，约 \(resets) 刷新", "The window is already running: \(used) used, refreshes around \(resets)")
                idleHint = tr("现在发送不会改变刷新时间，所以不发。\(resets) 之后再试，或开启自动开窗让 App 到点处理", "Sending now would not change the refresh time, so nothing is sent. Try after \(resets), or turn on automatic opening")
            }
        case .unanchored:
            idleMessage = view.evidence == "unanchored.reset_passed"
                ? tr("读数显示的刷新时间已经过去（读数异常或过期）", "The reading\u{2019}s refresh time is in the past (stale or anomalous)") : tr("两次读数无法确认窗口空闲（\(view.evidence)）", "The two reads could not confirm an idle window (\(view.evidence))")
            idleHint = tr("为安全起见不发，稍后重新读取", "Not sent to be safe; will read again later")
        case .unknown:
            idleMessage = tr("无法确认窗口状态（\(view.evidence)）", "Cannot confirm the window state (\(view.evidence))")
            idleHint = tr("为安全起见不发", "Not sent to be safe")
        case .notApplicable:
            idleMessage = tr("账号没有短周期窗口", "This account has no short window")
        }
        check(idleCheckID, idle, idleMessage)
        func scheduledAction(at decisionTime: Date) -> EngineAction {
            let state = store.loadState()
            var input = EngineInput(now: decisionTime, plan: config.plan, strategy: config.effectiveStrategy, paused: config.isPaused(at: decisionTime),
                                    window: view, weeklyUsedPercent: latest.reading.weekly?.usedPercent,
                                    ordinaryUsageAllowed: latest.reading.ordinaryUsageAllowed, safety: config.safety,
                                    handledTargets: ledger.handledTargets(for: currentTag), justWoke: state.justWoke(at: decisionTime))
            input.wakeSleep = state.lastClosedSleep
            input.requiredTarget = expectedTarget
            return DecisionEngine.evaluate(input)
        }
        var target: Date?
        if trigger == .scheduled {
            if preflight.passed, let currentTag,
               let block = AnchorPolicy.idleBlockReason(ledger, accountTag: currentTag, automatic: config.opening.mode == .automatic,
                                                        firstReadAt: previous.readAt, history: store.loadHistory()) {
                check("ledger", false, block.message)
                preflight.decision = block
                return .skipped(block, preflight)
            }
            let action = scheduledAction(at: now())
            preflight.decision = action.reason
            target = action.reason.target
            if case .anchorNow = action { check("strategy", true, action.reason.message) } else { check("strategy", false, action.reason.message) }
        } else {
            preflight.decision = Reason("manual", tr("手动开窗", "Manual opening"))
        }

        if let failure = preflight.firstFailure, failure.id != "strategy" || expectedTarget == nil {
            let hint = ["window_idle", "user_opened"].contains(failure.id) ? idleHint.map { "。" + $0 } ?? "" : ""
            return .skipped(Reason("preflight.\(failure.id)", failure.message + hint), preflight)
        }
        if let expectedTarget, !preflight.passed || target != expectedTarget || preflight.decision?.code != "targets.anchor_on_time" {
            return .skipped(Reason("executor.slot_changed", tr("已错过原定开窗，不补发", "The original opening was missed; not sending")), preflight)
        }
        guard authorized(false) else { return .skipped(revoked, preflight) }
        if dryRun { return .dryRun(preflight) }

        // The two reads take ~25 s; the user may have paused, switched off or changed the plan meanwhile.
        // Re-read the configuration right before sending and give up on any change (review 12-26, P0).
        if let current = try? store.load() {
            // Any change that affects dispatch cancels; display-only changes (language) do not (review 12-26 v3).
            if trigger == .scheduled && current.dispatchSignature != config.dispatchSignature {
                return .skipped(Reason("executor.config_changed", tr("检查期间设置有变化（暂停、关闭或换方案），本次不发送，按新设置重新安排", "Settings changed during the checks (pause, off or another plan); not sent, re-planning with the new settings")), preflight)
            }
            if current.isPaused(at: now()) && !config.isPaused(at: now()) {
                return .skipped(Reason("engine.paused", tr("检查期间已暂停，本次不发送", "Paused during the checks; not sent")), preflight)
            }
        } else {
            return .skipped(Reason("executor.config", tr("无法重新读取设置，本次不发送", "Could not re-read the settings; not sent")), preflight)
        }

        // 2. Record before sending, so a crash can never lead to a silent duplicate.
        let accountTag = currentTag
        var attempt = AnchorAttempt(trigger: trigger, reasonCode: preflight.decision?.code ?? "manual", startedAt: now(),
                                    targetAt: target, accountTag: accountTag)
        func reserve() -> Bool {
            attempt.startedAt = now()
            let updated = try? store.updateAnchorLedger { current in
                if current == ledger { current.append(attempt) }
            }
            return updated?.last?.id == attempt.id
        }
        // Both payloads share this reservation, executor lock and read-back. A crash between writing the opening
        // ledger and writing/sending a continuation cannot cause a second request for this target on restart.
        var continuationResult: SendResult?
        if trigger == .scheduled, ContinuationRunner.permits(config: config, decision: preflight.decision, at: now()) {
            if let target, now() < target.addingTimeInterval(-windowLength) {
                return .skipped(Reason("continue.before_opening", tr("尚未到标记的开窗时点", "The marked opening is not due yet")), preflight)
            }
            guard let gateway = continuationGateway else {
                return .skipped(Reason("continue.unavailable", tr("续跑通道不可用，本次不发送", "Continuation unavailable; nothing will be sent")), preflight)
            }
            guard authorized(true) else { return .skipped(revoked, preflight) }
            let runner = ContinuationRunner(store: store, gateway: gateway, reader: reader, now: now,
                                            transportAuthorized: { authorized(true) })
            switch runner.dispatch(config: config, target: target, observed: expectedTarget != nil, idle: latest.reading,
                                   previouslyHandled: ledger.handledTargets(for: accountTag), reserveOpening: {
                attempt.reasonCode = AnchorAttempt.continuationReason
                return reserve()
            }) {
            case .ordinary: break
            case .stop(let reason): return .skipped(reason, preflight)
            case .attempted(let result): continuationResult = result
            }
        }

        // 3. A fallback after a slow thread scan still has to serve this exact occurrence. Check again
        // after persisting the reservation, without counting that reservation as an earlier attempt.
        func ordinaryAuthorized() -> Bool {
            guard authorized(false) else { return false }
            guard trigger == .scheduled else { return true }
            guard let live = try? store.load(), live.dispatchSignature == config.dispatchSignature else { return false }
            let time = now()
            guard time >= latest.reading.readAt, time.timeIntervalSince(previous.readAt) <= live.safety.maxReadingAgeSeconds,
                  SendGate.ruleBlock(config: live, now: time, ledgerCorrupt: false) == nil,
                  case .anchorNow(let decision) = scheduledAction(at: time), decision.target == target else { return false }
            return expectedTarget == nil || decision.code == "targets.anchor_on_time"
        }
        let result: SendResult
        if let continuationResult { result = continuationResult }
        else {
            guard ordinaryAuthorized() else { return .skipped(revoked, preflight) }
            guard reserve() else {
                return .skipped(Reason("executor.ledger", tr("无法写入开窗记录，未发送", "Could not write the open-window record; not sent")), preflight)
            }
            guard ordinaryAuthorized() else {
                _ = try? store.updateAnchorLedger { $0.update(attempt.id) { $0.status = .failed; $0.note = "cancelled" } }
                return .skipped(revoked, preflight)
            }
            result = sender.send(timeout: timing.sendTimeout)
        }
        attempt.finishedAt = now()
        attempt.exit = result.exit.rawValue
        attempt.exitCode = result.exitCode
        attempt.usageLimitHint = result.usageLimitHint
        let afterSend = attempt
        _ = try? store.updateAnchorLedger { $0.update(afterSend.id) { $0 = afterSend } }

        // 4. Read back (never re-send here). A read from another account or another quota pool cannot confirm
        // anything; a read with a different window length is contradictory and keeps the outcome unknown.
        let expectedMinutes = latest.reading.short?.windowMinutes
        let expectedPool = latest.reading.pool
        var verdict = AnchorVerdict.pending
        var post: [QuotaReading] = []
        for delay in timing.verifyDelays {
            sleep(delay)
            guard let status = (try? reader.read(count: 1, interval: 0))?.last else { continue }
            record([status], config: config)
            let r = status.reading
            guard r.accountTag != nil, r.accountTag == accountTag else {
                attempt.note = "account_changed"
                verdict = .pending
                break
            }
            if let p = r.pool, p != (expectedPool ?? "codex") {
                attempt.note = "pool_changed"
                verdict = .pending
                break
            }
            if r.short?.windowMinutes != expectedMinutes {
                attempt.note = "window_changed"
                verdict = .pending
                break
            }
            let prev = post.last { r.readAt.timeIntervalSince($0.readAt) >= 20 }
            post.append(r)
            let v = WindowClassifier.classify(latest: r, previous: prev)
            verdict = AnchorVerifier.verdict(v, sentFrom: attempt.startedAt, sentTo: attempt.finishedAt ?? attempt.startedAt,
                                             tolerance: timing.tolerance)
            if verdict != .pending { break }
        }
        attempt.verifiedAt = now()
        switch verdict {
        case _ where continuationResult?.exit == .nonzero:
            // Explicit refusal or cancellation: a simultaneous user opening cannot confirm ours.
            attempt.status = .failed
        case .confirmed(let resets):
            attempt.status = .confirmed
            attempt.resetsAt = resets
        case .preempted(let resets):
            attempt.status = .preempted
            attempt.resetsAt = resets
        case .notCounted:
            // Even if the quota meter is still floating, a real turn was accepted or may be queued. Never
            // mark that target retryable merely because its quota use has not appeared yet.
            if continuationResult != nil || result.exit == .timeout { attempt.status = .unverified }
            else { attempt.status = result.exit == .ok && !result.turnFailed ? .notCounted : .failed }
        case .pending:
            attempt.status = result.exit == .launchFailed ? .failed : .unverified
        }
        let final = attempt
        _ = try? store.updateAnchorLedger { $0.update(final.id) { $0 = final } }
        return .attempted(final, preflight)
    }

    private func record(_ statuses: [CodexStatus], config: AppConfig) {
        _ = try? store.updateState { state in for s in statuses { state.record(s.reading) } }
        let automatic = config.opening.mode == .automatic
        for s in statuses {
            try? store.appendHistory(HistorySample(reading: s.reading, strategy: config.effectiveStrategy?.id, paused: config.paused,
                                                   workBlocks: automatic ? [] : config.activeProfile?.workBlocks))
        }
    }
}
