import Foundation

/// One provider-reported limit window, as read (no interpretation).
public struct WindowReading: Codable, Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?

    public init(usedPercent: Double, windowMinutes: Int?, resetsAt: Date?) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }
}

/// A sanitized read of the account's limits. Contains no identity beyond an opaque local tag.
public struct QuotaReading: Codable, Equatable, Sendable {
    public var readAt: Date
    /// The shortest window under one day (the "5h" window), if any applies.
    public var short: WindowReading?
    /// The longest window of at least one day (weekly), if any.
    public var weekly: WindowReading?
    public var ordinaryUsageAllowed: Bool?
    public var limitReached: Bool
    public var planType: String?
    public var accountType: String?
    /// Salted hash of the backend account id; used only to notice account switches.
    public var accountTag: String?
    /// The quota pool this reading describes (`codex` = the subscription 5-hour pool; other ids are not scheduled).
    /// nil for older readings that did not record it.
    public var pool: String?

    public init(readAt: Date, short: WindowReading?, weekly: WindowReading?, ordinaryUsageAllowed: Bool? = nil,
                limitReached: Bool = false, planType: String? = nil, accountType: String? = nil, accountTag: String? = nil,
                pool: String? = nil) {
        self.readAt = readAt
        self.short = short
        self.weekly = weekly
        self.ordinaryUsageAllowed = ordinaryUsageAllowed
        self.limitReached = limitReached
        self.planType = planType
        self.accountType = accountType
        self.accountTag = accountTag
        self.pool = pool
    }

    /// Splits provider windows into short (< 1 day) and weekly (≥ 1 day) by duration.
    public static func assign(windows: [WindowReading]) -> (short: WindowReading?, weekly: WindowReading?) {
        let known = windows.filter { $0.windowMinutes != nil }
        let short = known.filter { $0.windowMinutes! < 1440 }.min { $0.windowMinutes! < $1.windowMinutes! }
        let weekly = known.filter { $0.windowMinutes! >= 1440 }.max { $0.windowMinutes! < $1.windowMinutes! }
        return (short, weekly)
    }
}

public enum WindowPhase: String, Codable, Sendable {
    /// A window is running; it refreshes at `resetsAt`.
    case active
    /// No window is running; the next counted request starts one.
    case unanchored
    /// The account has no short window (e.g. some plans), nothing to schedule.
    case notApplicable
    /// Could not determine (read failed, missing fields, stale, account mismatch …).
    case unknown
}

/// The app's interpretation of the short window at one moment.
public struct ShortWindowView: Codable, Equatable, Sendable {
    public var phase: WindowPhase
    /// Whether the phase is backed by evidence strong enough to act on.
    public var confirmed: Bool
    public var resetsAt: Date?
    public var usedPercent: Double?
    public var windowMinutes: Int
    public var observedAt: Date
    /// Stable machine-readable explanation, e.g. `unanchored.floating_reset`.
    public var evidence: String

    public init(phase: WindowPhase, confirmed: Bool, resetsAt: Date? = nil, usedPercent: Double? = nil,
                windowMinutes: Int = 300, observedAt: Date, evidence: String) {
        self.phase = phase
        self.confirmed = confirmed
        self.resetsAt = resetsAt
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.observedAt = observedAt
        self.evidence = evidence
    }

    public var anchoredAt: Date? {
        guard phase == .active, let r = resetsAt else { return nil }
        return r.addingTimeInterval(-TimeInterval(windowMinutes * 60))
    }

    public static func unknown(at date: Date, evidence: String, windowMinutes: Int = 300) -> ShortWindowView {
        ShortWindowView(phase: .unknown, confirmed: false, windowMinutes: windowMinutes, observedAt: date, evidence: evidence)
    }
}

/// Interprets readings. Measured on codex-cli 0.177.4 (2026-12-15): while no short window is running,
/// `resetsAt - readAt` stays equal to the window length (the reset time floats with the wall clock);
/// once a window starts, `resetsAt` is fixed and the lead shrinks. A single read with lead ≈ length is
/// ambiguous only if a window started within the last `toleranceSeconds`; a second read resolves it.
public enum WindowClassifier {
    public static func classify(latest: QuotaReading, previous: QuotaReading? = nil,
                                toleranceSeconds: TimeInterval = 5,
                                minSeparationSeconds: TimeInterval = 20) -> ShortWindowView {
        let now = latest.readAt
        if let pool = latest.pool, pool != "codex" {
            // The provider answered, but for another quota pool: nothing to schedule and never a reason to send.
            return .unknown(at: now, evidence: "unknown.other_pool")
        }
        guard let short = latest.short else {
            return ShortWindowView(phase: .notApplicable, confirmed: true, windowMinutes: 0, observedAt: now,
                                   evidence: "none.no_short_window")
        }
        let minutes = short.windowMinutes ?? 300
        let length = TimeInterval(minutes * 60)
        guard let resetsAt = short.resetsAt else {
            return .unknown(at: now, evidence: "unknown.missing_reset_time", windowMinutes: minutes)
        }
        if resetsAt <= now {
            // Live reads never report a past reset (an idle window floats to now + length), so this is stale or
            // anomalous data: probably idle, but never strong enough to act on (review 12-26).
            return ShortWindowView(phase: .unanchored, confirmed: false, usedPercent: short.usedPercent,
                                   windowMinutes: minutes, observedAt: now, evidence: "unanchored.reset_passed")
        }
        let lead = resetsAt.timeIntervalSince(now)
        if lead > length + toleranceSeconds {
            // A reset further away than one window length cannot belong to this window (review 12-26): contradictory.
            return .unknown(at: now, evidence: "unknown.reset_too_far", windowMinutes: minutes)
        }
        if short.usedPercent > 0 || lead < length - toleranceSeconds {
            return ShortWindowView(phase: .active, confirmed: true, resetsAt: resetsAt, usedPercent: short.usedPercent,
                                   windowMinutes: minutes, observedAt: now,
                                   evidence: short.usedPercent > 0 ? "active.usage_recorded" : "active.fixed_reset")
        }
        if latest.limitReached {
            // "Limit reached" while the window floats empty and ordinary use is allowed: it is not clear which pool
            // is exhausted (review 12-26). Never act on a contradictory reading.
            return .unknown(at: now, evidence: "unknown.limit_reached", windowMinutes: minutes)
        }
        // lead ≈ length and 0 % used: floating (unanchored) or started within the last few seconds.
        // A previous read whose window has already ended (its resetsAt ≤ now) describes a different window and
        // cannot confirm anything; comparing against it made every post-reset read "inconsistent" (12-24, ~5 min late).
        if let prev = previous, let prevShort = prev.short, let prevReset = prevShort.resetsAt,
           prevReset > now,
           prevShort.windowMinutes == short.windowMinutes, prev.accountTag == latest.accountTag {
            let separation = now.timeIntervalSince(prev.readAt)
            if separation >= minSeparationSeconds {
                let shift = resetsAt.timeIntervalSince(prevReset)
                if abs(shift - separation) <= toleranceSeconds {
                    return ShortWindowView(phase: .unanchored, confirmed: true, usedPercent: 0, windowMinutes: minutes,
                                           observedAt: now, evidence: "unanchored.floating_reset")
                }
                if abs(shift) <= toleranceSeconds {
                    return ShortWindowView(phase: .active, confirmed: true, resetsAt: resetsAt, usedPercent: 0,
                                           windowMinutes: minutes, observedAt: now, evidence: "active.fixed_reset")
                }
                return .unknown(at: now, evidence: "unknown.inconsistent_reads", windowMinutes: minutes)
            }
        }
        return ShortWindowView(phase: .unanchored, confirmed: false, usedPercent: 0, windowMinutes: minutes,
                               observedAt: now, evidence: "unanchored.single_read")
    }
}

/// Evidence a reading must carry before the app may send on its own. One list shared by the executor's preflight
/// and by the status/forecast/UI gates, so "won't send" means the same thing everywhere (review 12-26 v2).
public enum QuotaEvidence {
    public static let supportedShortMinutes = 300
    public static let supportedWeeklyMinutes = 10_080

    public struct Check: Equatable, Sendable {
        public var id: String
        public var ok: Bool
        public var message: String
    }

    public static func checks(reading: QuotaReading?, accountType: String?, now: Date,
                              minWeeklyRemaining: Double) -> [Check] {
        var out: [Check] = []
        let acct = accountType ?? reading?.accountType
        out.append(Check(id: "account", ok: acct == "chatgpt",
                         message: acct == "chatgpt" ? tr("ChatGPT 订阅登录", "ChatGPT subscription login") : tr("不是 ChatGPT 订阅登录（\(acct ?? "未知")）", "Not a ChatGPT subscription login (\(acct ?? "unknown"))")))
        let pool = reading?.pool
        let poolOK = pool == nil || pool == "codex"
        out.append(Check(id: "pool", ok: poolOK,
                         message: poolOK ? tr("Codex 额度池", "Codex quota pool") : tr("读到的是其他额度池（\(pool ?? "?")），不是 Codex 5 小时池", "The reading is for another quota pool (\(pool ?? "?")), not the Codex 5-hour pool")))

        if let s = reading?.short {
            let ok = s.windowMinutes == supportedShortMinutes
            out.append(Check(id: "short_window", ok: ok,
                             message: ok ? tr("5 小时窗口", "5-hour window") : tr("只支持 5 小时窗口（读到 \(s.windowMinutes.map(String.init) ?? "未知") 分钟）", "Only the 5-hour window is supported (read \(s.windowMinutes.map(String.init) ?? "unknown") minutes)")))
        } else {
            let msg = poolOK ? tr("账号没有短周期窗口", "This account has no short window") : tr("没有读到 Codex 5 小时窗口", "No Codex 5-hour window in the reading")
            out.append(Check(id: "short_window", ok: false, message: msg))
        }

        if let w = reading?.weekly {
            let left = 100 - w.usedPercent
            var problem: String?
            if w.windowMinutes != supportedWeeklyMinutes {
                problem = tr("周额度周期异常（读到 \(w.windowMinutes.map(String.init) ?? "未知") 分钟，应为 10080）", "Unexpected weekly period (read \(w.windowMinutes.map(String.init) ?? "unknown") minutes, expected 10080)")
            } else if let r = w.resetsAt {
                if r <= now { problem = tr("周额度的重置时间已过去（读数异常）", "The weekly reset time is in the past (anomalous reading)") }
                else if r.timeIntervalSince(now) > 7 * 86_400 + 3600 { problem = tr("周额度重置时间超过 7 天（读数异常）", "The weekly reset is more than 7 days away (anomalous reading)") }
            } else {
                problem = tr("周额度没有重置时间（读数异常）", "The weekly window has no reset time (anomalous reading)")
            }
            if let problem {
                out.append(Check(id: "weekly_invalid", ok: false, message: problem))
            } else {
                out.append(Check(id: "weekly", ok: left >= minWeeklyRemaining,
                                 message: tr("周额度剩余 \(Int(left.rounded()))%", "Weekly quota left \(Int(left.rounded()))%")))
            }
        } else {
            out.append(Check(id: "weekly_invalid", ok: false, message: tr("没有读到周额度，无法确认剩余", "No weekly quota in the reading; cannot confirm what is left")))
        }

        switch reading?.ordinaryUsageAllowed {
        case true?: out.append(Check(id: "usage_allowed", ok: true, message: tr("允许普通订阅用量", "Ordinary subscription usage allowed")))
        case false?: out.append(Check(id: "usage_allowed", ok: false, message: tr("后端不允许普通订阅用量", "The service does not allow ordinary subscription usage")))
        case nil: out.append(Check(id: "usage_allowed", ok: false, message: tr("后端没有返回普通用量许可，无法确认", "The service did not say whether ordinary usage is allowed")))
        }
        // The short window itself must be a consistent, confirmed-idle-able state: 300 minutes, reset within one
        // window length, not "limit reached" while floating, not a stale past reset (review 12-26 v2).
        if let s = reading?.short {
            let minutes = s.windowMinutes ?? supportedShortMinutes
            let length = TimeInterval(minutes * 60)
            if let r = s.resetsAt {
                if r <= now {
                    out.append(Check(id: "window_state", ok: false, message: tr("短窗的刷新时间已过去（读数异常或过期）", "The short window\u{2019}s refresh time is in the past (stale or anomalous reading)")))
                } else if r.timeIntervalSince(now) > length + 5 {
                    out.append(Check(id: "window_state", ok: false, message: tr("短窗的刷新时间超过一个窗长（读数矛盾）", "The refresh is further away than one window length (contradictory reading)")))
                } else if reading?.limitReached == true, s.usedPercent <= 0, r.timeIntervalSince(now) >= length - 5 {
                    out.append(Check(id: "window_state", ok: false, message: tr("读数同时显示已用尽和窗口空闲，无法判断哪个额度池耗尽", "The reading says both \u{201C}limit reached\u{201D} and \u{201C}idle\u{201D}; unclear which pool ran out")))
                }
            } else {
                out.append(Check(id: "window_state", ok: false, message: tr("短窗没有刷新时间（读数异常）", "The short window has no refresh time (anomalous reading)")))
            }
        }
        return out
    }

    /// First failing check, or nil when the reading supports background scheduling.
    public static func firstFailure(reading: QuotaReading?, accountType: String?, now: Date, minWeeklyRemaining: Double) -> Check? {
        checks(reading: reading, accountType: accountType, now: now, minWeeklyRemaining: minWeeklyRemaining).first { !$0.ok }
    }
}
