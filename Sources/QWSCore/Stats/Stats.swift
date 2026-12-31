import Foundation

public struct WeeklyStat: Codable, Equatable, Sendable {
    public var weekStart: Date
    public var weekEnd: Date
    /// Highest `weekly.usedPercent` observed in this week. nil when no reading covers it.
    public var usedPercent: Double?
    /// True when the last reading came more than an hour before the reset, so the real figure may be higher.
    public var isLowerBound: Bool
    public var inProgress: Bool
    /// Recovery was observed before the announced deadline. `weekEnd` can precede the next first use.
    public var endedEarly: Bool
    public var sampleCount: Int
    public var coverageDays: Int
}

public struct WindowStat: Codable, Equatable, Sendable {
    public var start: Date
    public var resetsAt: Date
    public var maxUsedPercent: Double
    public var exhausted: Bool
    public var completed: Bool
}

public struct ExhaustionEvent: Codable, Equatable, Sendable {
    public var resetsAt: Date
    public var firstSeenAt: Date
    /// Observed exhaustion: minutes from the first reading at 100 % until the refresh (or until now while ongoing).
    /// May miss waiting before that reading, and may include time after the user stopped working.
    public var waitMinutes: Double
    public var ongoing: Bool
}

/// Everything the statistics page and `smoo stats` show. Pure output of `StatsCalculator`.
/// Two scopes, never mixed (review 12-26): the weekly figures cover the current weekly period;
/// the window figures cover the last `windowDays` days.
public struct StatsSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var firstSampleAt: Date?
    public var lastSampleAt: Date?
    public var sampleCount: Int
    public var coverageDays: Int
    public var accountCount: Int
    public var currentWeek: WeeklyStat?
    /// Latest evidence about the next reset; nil if missing, expired or contradictory. Never a calendar projection.
    public var currentWeeklyReset: WeeklyResetEvidence?
    /// Oldest first; includes the current (possibly partial) week.
    public var weeks: [WeeklyStat]
    /// Span of the window figures below, in days.
    public var windowDays: Int = StatsCalculator.windowDays
    public var windowsCompleted: Int
    /// Mean of the maximum usedPercent of each completed 5-hour window.
    public var averageWindowUtilization: Double?
    public var windowsUsed90Plus: Int
    public var windowsExhausted: Int
    public var exhaustionEvents: [ExhaustionEvent]
    public var totalWaitMinutes: Double
    /// Refreshes (completed short windows) that landed strictly inside a work block of the plan in effect then.
    public var refreshesInFocus: Int
    /// Refreshes that landed in the middle half of a work block.
    public var refreshesInMiddleHalf: Int
    /// Refreshes judged against today's plan because no plan was recorded with their readings (older history).
    public var refreshesJudgedByCurrentPlan: Int = 0
    /// Windows this app started (confirmed by read-back) in the last `windowDays` days.
    public var appAnchors: Int
    /// Of those that have ended, how many showed no use at all afterwards (the open cost quota but nobody needed it).
    public var appWindowsWithoutUse: Int = 0
}

public enum StatsCalculator {
    /// Window figures look at the last two weeks.
    public static let windowDays = 14

    public static func compute(samples rawSamples: [HistorySample], plan: Plan, now: Date = Date(),
                               weeksToShow: Int = 8, calendar: Calendar? = nil,
                               anchors: [AnchorAttempt] = []) -> StatsSnapshot {
        let cal = calendar ?? plan.calendar()
        let history = rawSamples.filter { $0.reading.readAt <= now }
        let accountTags = Set(history.compactMap { $0.reading.accountTag })
        let samples = UsageSeries.accountSamples(history)

        var snapshot = StatsSnapshot(generatedAt: now, firstSampleAt: samples.first?.reading.readAt,
                                     lastSampleAt: samples.last?.reading.readAt, sampleCount: samples.count,
                                     coverageDays: Set(samples.map { Plan.dateKey($0.reading.readAt, calendar: cal) }).count,
                                     accountCount: accountTags.count, currentWeek: nil, weeks: [],
                                     windowsCompleted: 0, averageWindowUtilization: nil, windowsUsed90Plus: 0,
                                     windowsExhausted: 0, exhaustionEvents: [], totalWaitMinutes: 0,
                                     refreshesInFocus: 0, refreshesInMiddleHalf: 0, appAnchors: 0)
        guard !samples.isEmpty else { return snapshot }

        // MARK: Weekly periods
        let step = WeeklyRecovery.period
        var periods = WeeklyRecovery.periods(in: samples)
        if let latest = samples.last(where: { $0.reading.weekly != nil })?.reading,
           let reportedEnd = latest.weekly?.resetsAt, reportedEnd > now {
            switch latest.weeklyResetEvidence {
            case .floating: snapshot.currentWeeklyReset = .floating
            case .fixed:
                if let active = periods.last, active.recovery == nil, active.deadline > now {
                    snapshot.currentWeeklyReset = .fixed(active.deadline)
                }
            case .unknown: break
            }
        }
        if let lastEnd = periods.last?.deadline, now >= lastEnd, snapshot.currentWeeklyReset != .floating {
            // Project an empty current slot, never a reading or a known reset time.
            let elapsed = (now.timeIntervalSince(lastEnd) / step).rounded(.down)
            periods.append(.init(start: lastEnd.addingTimeInterval(elapsed * step), deadline: lastEnd.addingTimeInterval((elapsed + 1) * step)))
        }
        func placeholder(_ start: Date) -> WeeklyStat {
            WeeklyStat(weekStart: start, weekEnd: start.addingTimeInterval(step), usedPercent: nil, isLowerBound: false,
                       inProgress: false, endedEarly: false, sampleCount: 0, coverageDays: 0)
        }
        var weeks: [WeeklyStat] = []
        var previousEnd: Date?
        for (i, period) in periods.enumerated() {
            let start = period.start
            if let prev = previousEnd {
                let missing = Int((start.timeIntervalSince(prev) / step).rounded(.down))
                if missing > 0 {
                    for k in stride(from: missing, through: 1, by: -1) { weeks.append(placeholder(start.addingTimeInterval(-Double(k) * step))) }
                }
            }
            let group = period.samples
            let effectiveEnd = min(period.recovery ?? period.deadline, period.deadline)
            let endedEarly = effectiveEnd < period.deadline
            let inProgress = i == periods.count - 1 && now < effectiveEnd && snapshot.currentWeeklyReset != .floating
            let last = group.last?.reading.readAt
            let lowerBound = !inProgress && (last.map { effectiveEnd.timeIntervalSince($0) > 3600 } ?? false)
            weeks.append(WeeklyStat(weekStart: start, weekEnd: effectiveEnd,
                                    usedPercent: group.compactMap { $0.reading.weekly?.usedPercent }.max(),
                                    isLowerBound: lowerBound, inProgress: inProgress, endedEarly: endedEarly,
                                    sampleCount: group.count,
                                    coverageDays: Set(group.map { Plan.dateKey($0.reading.readAt, calendar: cal) }).count))
            previousEnd = effectiveEnd
        }
        if let first = weeks.first, weeks.count < weeksToShow {
            let pad = (1...(weeksToShow - weeks.count)).reversed().map { placeholder(first.weekStart.addingTimeInterval(-Double($0) * step)) }
            weeks.insert(contentsOf: pad, at: 0)
        }
        snapshot.weeks = Array(weeks.suffix(max(1, weeksToShow)))
        snapshot.currentWeek = snapshot.weeks.last.flatMap { $0.inProgress ? $0 : nil }

        // MARK: 5-hour windows (only anchored windows; floating resetsAt values are not windows)

        struct Point { var t: Date; var used: Double; var limitReached: Bool }
        var clusters = ResetClusters()
        var windowGroups: [Date: [Point]] = [:]
        for s in samples {
            guard let short = s.reading.short, let resets = short.resetsAt else { continue }
            let t = s.reading.readAt
            let length = TimeInterval((short.windowMinutes ?? 300) * 60)
            guard resets > t else { continue }
            let active = short.usedPercent > 0 || s.reading.limitReached || resets.timeIntervalSince(t) < length - 5
            guard active else { continue }
            windowGroups[clusters.canonical(resets), default: []].append(Point(t: t, used: short.usedPercent, limitReached: s.reading.limitReached))
        }

        let spanStart = now.addingTimeInterval(-Double(windowDays) * 86_400)
        var completed: [WindowStat] = []
        var events: [ExhaustionEvent] = []
        for (resetsAt, points) in windowGroups where resetsAt > spanStart {
            let maxUsed = points.map(\.used).max() ?? 0
            let exhausted = points.contains { $0.limitReached || $0.used >= 99.5 }
            let isCompleted = resetsAt <= now
            if isCompleted {
                completed.append(WindowStat(start: resetsAt.addingTimeInterval(-5 * 3600), resetsAt: resetsAt,
                                            maxUsedPercent: maxUsed, exhausted: exhausted, completed: true))
            }
            if exhausted, let first = points.filter({ $0.limitReached || $0.used >= 99.5 }).map(\.t).min() {
                // Wait from first seeing the window exhausted until it resets (for an ongoing window: expected wait).
                let wait = max(0, resetsAt.timeIntervalSince(first)) / 60
                events.append(ExhaustionEvent(resetsAt: resetsAt, firstSeenAt: first, waitMinutes: wait, ongoing: !isCompleted))
            }
        }
        completed.sort { $0.resetsAt < $1.resetsAt }
        events.sort { $0.firstSeenAt < $1.firstSeenAt }
        snapshot.windowsCompleted = completed.count
        snapshot.windowsUsed90Plus = completed.filter { $0.maxUsedPercent >= 90 }.count
        snapshot.windowsExhausted = completed.filter(\.exhausted).count
        snapshot.averageWindowUtilization = completed.isEmpty ? nil : completed.map(\.maxUsedPercent).reduce(0, +) / Double(completed.count)
        snapshot.exhaustionEvents = events
        snapshot.totalWaitMinutes = events.map(\.waitMinutes).reduce(0, +)
        // Judge each refresh against the work time recorded with the readings of that window, so changing the plan
        // today does not rewrite past results. Older history without a record falls back to today's plan (counted).
        let recorded = samples.filter { $0.workBlocks != nil }
        for w in completed {
            let blocks: [BlockOccurrence]
            if let s = recorded.last(where: { $0.reading.readAt <= w.resetsAt.addingTimeInterval(60)
                                              && $0.reading.readAt > w.resetsAt.addingTimeInterval(-5 * 3600) }),
               let work = s.workBlocks {
                blocks = occurrences(work, on: w.resetsAt, calendar: cal)
            } else {
                blocks = plan.blocks(from: cal.startOfDay(for: w.resetsAt), to: w.resetsAt.addingTimeInterval(1), calendar: cal)
                snapshot.refreshesJudgedByCurrentPlan += 1
            }
            if let block = blocks.first(where: { $0.strictlyInside(w.resetsAt) }) {
                snapshot.refreshesInFocus += 1
                if block.inMiddleHalf(w.resetsAt) { snapshot.refreshesInMiddleHalf += 1 }
            }
        }

        let tag = samples.last?.reading.accountTag
        let mine = anchors.filter { $0.accountTag == tag && $0.status == .confirmed && $0.startedAt > spanStart && $0.startedAt <= now }
        snapshot.appAnchors = mine.count
        snapshot.appWindowsWithoutUse = mine.filter { a in
            guard let r = a.resetsAt, r <= now, let key = clusters.existing(r), let points = windowGroups[key] else { return false }
            return (points.map(\.used).max() ?? 0) < 1
        }.count
        return snapshot
    }

    /// Absolute work blocks on the day containing `date`.
    static func occurrences(_ blocks: [FocusBlock], on date: Date, calendar: Calendar) -> [BlockOccurrence] {
        let day = calendar.startOfDay(for: date)
        let key = Plan.dateKey(day, calendar: calendar)
        return blocks.map { BlockOccurrence(start: calendar.date(on: day, at: $0.start), end: calendar.date(on: day, at: $0.end), dayKey: key) }
    }
}

// MARK: - Human-readable CLI summary

extension StatsSnapshot {
    public func summaryText(calendar: Calendar) -> String {
        let f = DateFormatter()
        f.timeZone = calendar.timeZone
        f.locale = L10n.locale
        func day(_ d: Date) -> String { f.dateFormat = "M-d"; return f.string(from: d) }
        func dayTime(_ d: Date) -> String { f.dateFormat = "M-d HH:mm"; return f.string(from: d) }
        var lines: [String] = []
        if sampleCount == 0 {
            return "还没有统计读数。App 运行时每 10 分钟记录一次（只记数字，不上传）。"
        }
        if currentWeeklyReset == .floating {
            lines.append("周额度已用 0%（重置时间尚未固定）")
        } else if let cw = currentWeek {
            let value = cw.usedPercent.map { "\(Int($0.rounded()))%" } ?? "暂无"
            let state = cw.inProgress ? "本周进行中，已记录 \(cw.coverageDays) 天"
                : (cw.endedEarly ? "该周期在 \(dayTime(cw.weekEnd)) 前已提前重置" : "周额度已于 \(dayTime(cw.weekEnd)) 重置")
            lines.append("周额度利用率（观测峰值）：\(value)（\(state)）")
        }
        if !weeks.isEmpty {
            let trend = weeks.map { w -> String in
                let v = w.usedPercent.map { "\(Int($0.rounded()))%" } ?? "—"
                return "\(day(w.weekStart)) \(v)" + (w.endedEarly ? "（\(day(w.weekEnd)) 提前重置）" : "")
            }.joined(separator: " · ")
            lines.append("近 \(weeks.count) 个周期的观测峰值：\(trend)")
        }
        if windowsCompleted > 0 {
            let avg = averageWindowUtilization.map { "\(Int($0.rounded()))%" } ?? "—"
            lines.append("近 \(windowDays) 天 5 小时窗：完成 \(windowsCompleted) 个，平均用到 \(avg)；≥90% 的 \(windowsUsed90Plus) 个；用尽 \(windowsExhausted) 次")
            var placement = "刷新落点：\(windowsCompleted) 次刷新中，\(refreshesInMiddleHalf) 次落在工作时间中段，\(refreshesInFocus) 次落在工作时间内"
            if refreshesJudgedByCurrentPlan > 0 { placement += "（其中 \(refreshesJudgedByCurrentPlan) 次没有当时的方案记录，按当前方案回算）" }
            lines.append(placement)
        } else {
            lines.append("近 \(windowDays) 天 5 小时窗：还没有完整的窗口记录")
        }
        if !exhaustionEvents.isEmpty {
            lines.append("观测到的额度耗尽时长：共约 \(String(format: "%.1f", totalWaitMinutes / 60)) 小时（\(exhaustionEvents.count) 次；从读到 100% 到刷新，含进行中；可能漏掉读数之前的部分，也可能包含已收工的时间）")
        }
        if appAnchors > 0 {
            var line = "近 \(windowDays) 天 App 开窗：\(appAnchors) 次（均经回读确认）"
            if appWindowsWithoutUse > 0 { line += "，其中 \(appWindowsWithoutUse) 个窗口结束时未观测到使用" }
            lines.append(line)
        }
        let from = firstSampleAt.map(day) ?? "—"
        lines.append("数据：从 \(from) 开始，共 \(sampleCount) 条读数，覆盖 \(coverageDays) 天")
        return lines.joined(separator: "\n")
    }
}
