import Foundation

public struct WeeklyStat: Codable, Equatable, Sendable {
    public var weekStart: Date
    public var weekEnd: Date
    /// Highest `weekly.usedPercent` observed in this week. nil when no reading covers it.
    public var usedPercent: Double?
    /// True when the last reading came more than an hour before the reset, so the real figure may be higher.
    public var isLowerBound: Bool
    public var inProgress: Bool
    /// The period was cut short: a new weekly period started before this one's announced reset.
    /// `weekEnd` is then the start of the next period.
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
        // A period ends at the provider's weekly resetsAt and nominally lasts 7 days. Periods are NOT a fixed grid:
        // observed 2026-12-22, a period ended before its announced reset and the next one was anchored by the first
        // counted request (weekly resetsAt = that request + 7 d, same second as the 5 h window). So periods are built
        // from the observed resetsAt values; a period cut short by the next one is marked `endedEarly`.

        let step = WeeklyRecovery.period
        let fixedSamples = samples.filter {
            if case .fixed = $0.reading.weeklyResetEvidence { return true }
            return false
        }
        if let latest = samples.last(where: { $0.reading.weekly != nil })?.reading,
           let reportedEnd = latest.weekly?.resetsAt, reportedEnd > now, latest.weeklyResetEvidence != .unknown {
            snapshot.currentWeeklyReset = latest.weeklyResetEvidence
        }
        // Readings right around a reset can report a reset time a few minutes apart (observed 12-26: 06:54, 06:59,
        // 07:00); they belong to one period. Merge reset times within 15 minutes, keyed by the latest of them.
        var weeklyGroups: [Int: [HistorySample]] = [:]
        let rawEnds = Set(fixedSamples.compactMap { $0.reading.weekly?.resetsAt.map { Int($0.timeIntervalSince1970 / 60) } }).sorted()
        var canonical: [Int: Int] = [:]
        var cluster: [Int] = []
        func flush() { if let last = cluster.last { for k in cluster { canonical[k] = last } }; cluster = [] }
        for k in rawEnds {
            if let prev = cluster.last, k - prev > 15 { flush() }
            cluster.append(k)
        }
        flush()
        for s in fixedSamples {
            guard let w = s.reading.weekly, let resets = w.resetsAt else { continue }
            let key = Int(resets.timeIntervalSince1970 / 60)
            weeklyGroups[canonical[key] ?? key, default: []].append(s)
        }
        var ends = weeklyGroups.keys.sorted().map { Date(timeIntervalSince1970: Double($0) * 60) }
        if let lastEnd = ends.last, now >= lastEnd, snapshot.currentWeeklyReset != .floating {
            // The latest period has ended and the next one has no reading yet: project it so "本周" is not stale.
            ends.append(lastEnd.addingTimeInterval(((now.timeIntervalSince(lastEnd) / step).rounded(.down) + 1) * step))
        }
        func placeholder(_ start: Date) -> WeeklyStat {
            WeeklyStat(weekStart: start, weekEnd: start.addingTimeInterval(step), usedPercent: nil, isLowerBound: false,
                       inProgress: false, endedEarly: false, sampleCount: 0, coverageDays: 0)
        }
        var weeks: [WeeklyStat] = []
        var previousEnd: Date?
        for (i, end) in ends.enumerated() {
            let start = end.addingTimeInterval(-step)
            if let prev = previousEnd {
                let missing = Int((start.timeIntervalSince(prev) / step).rounded(.down))
                if missing > 0 {
                    for k in stride(from: missing, through: 1, by: -1) { weeks.append(placeholder(start.addingTimeInterval(-Double(k) * step))) }
                }
            }
            let group = weeklyGroups[Int(end.timeIntervalSince1970 / 60)] ?? []
            let nextStart = i + 1 < ends.count ? ends[i + 1].addingTimeInterval(-step) : nil
            let endedEarly = nextStart.map { $0 < end } ?? false
            let effectiveEnd = endedEarly ? max(start, nextStart!) : end
            let inProgress = i == ends.count - 1 && now < effectiveEnd && snapshot.currentWeeklyReset != .floating
            let last = group.map { $0.reading.readAt }.max()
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
        snapshot.currentWeek = snapshot.currentWeeklyReset == .floating ? nil : snapshot.weeks.last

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
            let value = cw.usedPercent.map { "\(cw.isLowerBound ? "≥" : "")\(Int($0.rounded()))%" } ?? "暂无"
            let state = cw.inProgress ? "本周进行中，已记录 \(cw.coverageDays) 天"
                : (cw.endedEarly ? "该周期在 \(dayTime(cw.weekEnd)) 前已提前重置" : "周额度已于 \(dayTime(cw.weekEnd)) 重置")
            lines.append("周额度利用率（按周额度重置时刻划分）：\(value)（\(state)）")
        }
        if !weeks.isEmpty {
            let trend = weeks.map { w -> String in
                let v = w.usedPercent.map { "\(w.isLowerBound ? "≥" : "")\(Int($0.rounded()))%" } ?? "—"
                return "\(day(w.weekStart)) \(v)" + (w.endedEarly ? "（\(day(w.weekEnd)) 提前重置）" : "")
            }.joined(separator: " · ")
            lines.append("近 \(weeks.count) 周：\(trend)")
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
