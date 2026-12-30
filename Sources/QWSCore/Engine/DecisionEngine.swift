import Foundation

/// Product-level safety gates applied around any strategy. These are not scheduling heuristics.
public struct SafetyPolicy: Codable, Equatable, Sendable {
    /// Do not start windows when the weekly window has less than this much left.
    public var minWeeklyRemainingPercent: Double
    /// Readings older than this are treated as unknown.
    public var maxReadingAgeSeconds: TimeInterval

    public init(minWeeklyRemainingPercent: Double = 5, maxReadingAgeSeconds: TimeInterval = 180) {
        self.minWeeklyRemainingPercent = minWeeklyRemainingPercent
        self.maxReadingAgeSeconds = maxReadingAgeSeconds
    }
}

public enum EngineAction: Equatable, Sendable {
    /// Start a window now (the executor must still re-read state right before sending).
    case anchorNow(Reason)
    /// Nothing to send now. `plannedAnchor` is set when a strategy intends to anchor later.
    case wait(until: Date?, plannedAnchor: Date?, Reason)

    public var reason: Reason {
        switch self {
        case .anchorNow(let r), .wait(_, _, let r): return r
        }
    }

    /// When the strategy intends to start a window (nil = nothing planned / anchor now).
    public var plannedAnchor: Date? {
        if case .wait(_, let planned, _) = self { return planned }
        return nil
    }

    /// When the app should look again, if earlier than its normal poll.
    public var nextCheck: Date? {
        if case .wait(let until, _, _) = self { return until }
        return nil
    }
}

public struct EngineInput: Sendable {
    public var now: Date
    public var plan: Plan
    public var calendar: Calendar?
    public var strategy: SchedulingStrategy?
    public var paused: Bool
    public var window: ShortWindowView
    public var weeklyUsedPercent: Double?
    public var ordinaryUsageAllowed: Bool?
    public var safety: SafetyPolicy
    /// Targets already acted on (from the anchor ledger).
    public var handledTargets: [Date]
    /// A host that observed a specific clock boundary must not serve an earlier, flexible target in its place.
    public var requiredTarget: Date? = nil
    /// Evidence checks from `QuotaEvidence` that did not pass (e.g. weekly period abnormal, account not allowed).
    /// Any failing check blocks background sending. Empty for callers that do not supply a reading.
    public var evidenceFailures: [String]
    /// The Mac woke (from a recorded sleep) shortly before `now`: allow the conservative rest-of-day re-evaluation.
    public var justWoke: Bool = false
    /// Live callers also provide the interval, so an unrelated nap cannot revive an earlier opening.
    public var wakeSleep: SleepWindow?

    public init(now: Date, plan: Plan, calendar: Calendar? = nil, strategy: SchedulingStrategy?, paused: Bool,
                window: ShortWindowView, weeklyUsedPercent: Double? = nil, ordinaryUsageAllowed: Bool? = nil,
                safety: SafetyPolicy = SafetyPolicy(), handledTargets: [Date] = [], evidenceFailures: [String] = [],
                justWoke: Bool = false) {
        self.justWoke = justWoke
        self.now = now
        self.plan = plan
        self.calendar = calendar
        self.strategy = strategy
        self.paused = paused
        self.window = window
        self.weeklyUsedPercent = weeklyUsedPercent
        self.ordinaryUsageAllowed = ordinaryUsageAllowed
        self.safety = safety
        self.handledTargets = handledTargets
        self.evidenceFailures = evidenceFailures
    }
}

/// Whether the app may send a background request right now — one verdict for onboarding, overview, menu, forecast,
/// CLI and the executor (review 12-26 v2: "won't send" must mean the same thing everywhere).
public struct Executability: Equatable, Sendable {
    /// Verified now: rule, eligibility and a fresh reading all pass, so a due target would be served.
    public var canSend: Bool
    /// Why not, when the user can act on it (paused, automation off, missing evidence, unsupported plan, …).
    public var block: Reason?
    /// Not verifiable right now (unknown / contradictory window, or no recent reading): wait for the next read.
    public var waiting: Bool
    /// Rule and eligibility pass (the reading may be older than "fresh"): planned app actions can be shown as
    /// estimates, but nothing is claimed as certain until the next fresh reading (review 12-26 v3).
    public var eligible: Bool

    public init(canSend: Bool, block: Reason?, waiting: Bool, eligible: Bool? = nil) {
        self.canSend = canSend
        self.block = block
        self.waiting = waiting
        self.eligible = eligible ?? canSend
    }

    public static let ready = Executability(canSend: true, block: nil, waiting: false)
}

public enum SendGate {
    /// Plans the first release supports for background sending (launch scope 12-26: personal Plus only). Other plans
    /// can use planning, statistics and manual tools; this list widens once verified.
    public static let supportedPlans: Set<String> = ["plus"]

    /// Is the user's *rule* able to send (consent, pause, plan, strategy)? Independent of any reading.
    public static func ruleBlock(config: AppConfig, now: Date, ledgerCorrupt: Bool) -> Reason? {
        if config.paused { return Reason("engine.paused", tr("已暂停：不发送任何请求", "Paused: nothing is sent")) }
        if let p = config.pausedUntil, p.isActive(at: now) {
            return Reason("engine.paused_today", tr("今天已暂停，\(hhmm(p.until, config.plan.calendar())) 起恢复", "Paused for today; resumes at \(hhmm(p.until, config.plan.calendar()))"))
        }
        if !config.automation.backgroundRequests {
            return Reason("engine.automation_off", tr("自动开窗已关闭（只显示状态）", "Automatic opening is off (status only)"))
        }
        if config.automation.needsRuleConfirmation {
            return Reason("engine.rule_unconfirmed", tr("自动开窗未开启（升级后需重新打开一次）", "Automatic opening is off (switch it on once after the update)"))
        }
        if ledgerCorrupt {
            return Reason("engine.ledger_corrupt", tr("开窗记录损坏，已停止自动开窗（运行 smoo repair ledger）", "The open-window record is damaged; automatic opening stopped (run smoo repair ledger)"))
        }
        if !config.plan.validate().isEmpty || !config.profileIssues.isEmpty {
            return Reason("engine.plan_invalid", tr("方案无效，已停止自动开窗。请检查所有方案。", "Automatic opening stopped: check all plans for invalid settings."))
        }
        // A plan without any refresh target (a profile with refresh times cleared) never sends. Older per-weekday
        // plans may derive targets from block midpoints; those count as targets.
        let cal = config.plan.calendar()
        if config.plan.targets(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(2 * 86_400), calendar: cal).isEmpty {
            return Reason("engine.no_targets", tr("当前方案没有刷新时刻，不会自动开窗", "The current plan has no refresh times; nothing will be opened automatically"))
        }
        guard let selected = config.strategy else {
            return Reason("engine.observe_only", tr("尚未选择策略：只观察，不发请求", "No strategy selected: observe only, nothing is sent"))
        }
        if !StrategyRegistry.backgroundIDs.contains(selected.id) {
            return Reason("engine.strategy_not_allowed", tr("后台自动开窗只支持目标刷新时刻策略（targets / targets-strict）；当前是 \(selected.id)，不会发送", "Background opening supports only the target-time strategies (targets / targets-strict); \(selected.id) is selected, so nothing is sent"))
        }
        return nil
    }

    /// Does this reading carry what background sending needs (eligibility only, not freshness)?
    public static func eligibilityBlock(reading: QuotaReading, accountType: String?, now: Date, safety: SafetyPolicy) -> Reason? {
        if let f = QuotaEvidence.firstFailure(reading: reading, accountType: accountType ?? reading.accountType, now: now,
                                              minWeeklyRemaining: safety.minWeeklyRemainingPercent) {
            let code: String
            switch f.id {
            case "account": code = "engine.not_subscription"
            case "usage_allowed": code = "engine.usage_not_allowed"
            case "weekly": code = "engine.weekly_low"
            case "weekly_invalid": code = "engine.weekly_invalid"
            case "short_window": code = "engine.no_short_window"
            case "pool": code = "engine.other_pool"
            case "window_state": code = "engine.window_state"
            default: code = "engine.evidence"
            }
            return Reason(code, f.message)
        }
        if reading.accountTag == nil {
            return Reason("engine.no_account_id", tr("后端没有返回账号标识，无法核对是同一账号", "The service returned no account id; cannot check it is the same account"))
        }
        let plan = reading.planType?.lowercased()
        if !(plan.map(supportedPlans.contains) ?? false) {
            return Reason("engine.plan_unsupported", tr("首发版只为个人 Plus 账号自动开窗（当前：\(reading.planType ?? "未知")）；计划和统计仍可使用", "This release opens windows automatically only for personal Plus accounts (current: \(reading.planType ?? "unknown")); planning and statistics still work"))
        }
        return nil
    }

    public static func evaluate(config: AppConfig, reading: QuotaReading?, accountType: String?, window: ShortWindowView,
                                now: Date, ledgerCorrupt: Bool) -> Executability {
        if let block = ruleBlock(config: config, now: now, ledgerCorrupt: ledgerCorrupt) {
            return .init(canSend: false, block: block, waiting: false)
        }
        guard let reading else {
            return .init(canSend: false, block: Reason("engine.no_reading", tr("还没有读到额度", "No quota reading yet")), waiting: false)
        }
        if let block = eligibilityBlock(reading: reading, accountType: accountType, now: now, safety: config.safety) {
            return .init(canSend: false, block: block, waiting: false)
        }
        if window.phase == .notApplicable {
            return .init(canSend: false, block: Reason("engine.no_short_window", tr("当前账号没有短周期窗口，无需排程", "This account has no short window; nothing to schedule")), waiting: false)
        }
        // Eligible, but not verified *now* (review 12-26 v3: stale readings showed canSend=true): an unknown window
        // or a reading older than one poll interval plus slack waits for the next read; a reading older than the
        // engine's freshness limit is eligible but not "can send" — the executor re-reads twice anyway.
        let age = now.timeIntervalSince(reading.readAt)
        if window.phase == .unknown || age > 15 * 60 {
            return .init(canSend: false, block: nil, waiting: true, eligible: false)
        }
        if age > config.safety.maxReadingAgeSeconds {
            return .init(canSend: false, block: nil, waiting: false, eligible: true)
        }
        return .ready
    }
}

/// Gates a strategy with pause/observe-only/phase/safety rules. Pure and deterministic.
public enum DecisionEngine {
    /// Gates that stop any app request regardless of the window phase (paused, account not allowed, weekly low,
    /// no short window, no strategy). `evaluate` only reaches them once the window is idle; forecasts and UI need
    /// them while a window is still running too (review 12-26: forecast must match what will really happen).
    public static func standingBlock(_ input: EngineInput) -> Reason? {
        if input.paused { return Reason("engine.paused", tr("已暂停：不发送任何请求", "Paused: nothing is sent")) }
        if input.window.phase == .notApplicable {
            return Reason("engine.no_short_window", tr("当前账号没有短周期窗口，无需排程", "This account has no short window; nothing to schedule"))
        }
        if input.ordinaryUsageAllowed == false {
            return Reason("engine.usage_not_allowed", tr("账号当前不允许普通订阅用量，不发请求", "Ordinary subscription usage is not allowed right now; nothing is sent"))
        }
        if let weekly = input.weeklyUsedPercent, 100 - weekly < input.safety.minWeeklyRemainingPercent {
            return Reason("engine.weekly_low", tr("周额度所剩不多，不主动开窗", "Little weekly quota left; no early opening"))
        }
        if input.strategy == nil { return Reason("engine.observe_only", tr("尚未选择策略：只观察，不发请求", "No strategy selected: observe only, nothing is sent")) }
        return nil
    }

    public static func evaluate(_ input: EngineInput) -> EngineAction {
        let cal = input.calendar ?? input.plan.calendar()
        if input.paused {
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.paused", tr("已暂停：不发送任何请求", "Paused: nothing is sent")))
        }
        let window = input.window
        switch window.phase {
        case .notApplicable:
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.no_short_window", tr("当前账号没有短周期窗口，无需排程", "This account has no short window; nothing to schedule")))
        case .unknown:
            return .wait(until: input.now.addingTimeInterval(300), plannedAnchor: nil,
                         Reason("engine.state_unknown", tr("无法确认窗口状态（\(window.evidence)），本次不发请求", "Cannot confirm the window state (\(window.evidence)); nothing is sent this time")))
        case .active:
            let until = window.resetsAt
            let text = until.map { tr("窗口进行中，约 \(hhmm($0, cal)) 刷新", "Window running, refreshes around \(hhmm($0, cal))") } ?? tr("窗口进行中", "Window running")
            return .wait(until: until, plannedAnchor: nil, Reason("engine.window_active", text))
        case .unanchored:
            break
        }
        if input.now.timeIntervalSince(window.observedAt) > input.safety.maxReadingAgeSeconds {
            return .wait(until: input.now.addingTimeInterval(60), plannedAnchor: nil,
                         Reason("engine.reading_stale", tr("读数过旧，先重新读取", "Reading too old; reading again first")))
        }
        if input.ordinaryUsageAllowed == false {
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.usage_not_allowed", tr("账号当前不允许普通订阅用量，不发请求", "Ordinary subscription usage is not allowed right now; nothing is sent")))
        }
        if let weekly = input.weeklyUsedPercent, 100 - weekly < input.safety.minWeeklyRemainingPercent {
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.weekly_low", tr("周额度所剩不多，不主动开窗", "Little weekly quota left; no early opening")))
        }
        if let failure = input.evidenceFailures.first {
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.evidence", failure))
        }
        guard let strategy = input.strategy else {
            return .wait(until: nil, plannedAnchor: nil, Reason("engine.observe_only", tr("尚未选择策略：只观察，不发请求", "No strategy selected: observe only, nothing is sent")))
        }
        let ctx = StrategyContext(now: input.now, plan: input.plan, calendar: cal, windowMinutes: window.windowMinutes,
                                  weeklyUsedPercent: input.weeklyUsedPercent, handledTargets: input.handledTargets, requiredTarget: input.requiredTarget)
        switch strategy.decide(ctx) {
        case .anchorNow(let reason):
            guard window.confirmed else {
                return .wait(until: input.now.addingTimeInterval(30), plannedAnchor: input.now,
                             Reason("engine.confirm_first", tr("准备开窗，先用第二次读数确认窗口确实空闲", "About to open; confirming with a second read that the window is idle"), target: reason.target))
            }
            return .anchorNow(reason)
        case .anchorLater(let date, let reason):
            if let woke = wakeReplan(input, ctx: ctx, strategy: strategy, cal: cal) { return woke }
            return .wait(until: date, plannedAnchor: date, reason)
        case .hold(let reason, let recheck):
            if let woke = wakeReplan(input, ctx: ctx, strategy: strategy, cal: cal) { return woke }
            return .wait(until: recheck, plannedAnchor: nil, reason)
        }
    }

    /// Right after a wake, when the flexible strategy would skip the missed target: open now only if the rest-of-day
    /// comparison clearly favours it. A host pinned to a specific minute never uses Mac wake replanning.
    static func wakeReplan(_ input: EngineInput, ctx: StrategyContext, strategy: SchedulingStrategy, cal: Calendar) -> EngineAction? {
        guard input.justWoke, input.requiredTarget == nil, input.window.phase == .unanchored, input.window.confirmed,
              let outcome = WakeReplan.evaluate(plan: input.plan, strategy: strategy, now: input.now, windowIdle: true,
                                                handledTargets: input.handledTargets, calendar: cal, sleep: input.wakeSleep),
              outcome.openNow else { return nil }
        let refresh = input.now.addingTimeInterval(ctx.windowLength)
        let saved = Int((outcome.keepPlanMinutes - outcome.openNowMinutes).rounded())
        return .anchorNow(Reason("wake.open_now",
                                 tr("醒来后重新评估：现在开窗约 \(hhmm(refresh, cal)) 刷新，预计今天少等约 \(saved) 分钟（模型估算）",
                                    "Re-evaluated on wake: opening now refreshes around \(hhmm(refresh, cal)), about \(saved) min less waiting today (model estimate)"),
                                 target: outcome.target))
    }
}
