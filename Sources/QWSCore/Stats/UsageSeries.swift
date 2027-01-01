import Foundation

public enum QuotaMetric: CaseIterable, Sendable {
    case intensity, used, remaining
}

/// One actual reading, not an inferred zero at a refresh. Segments never bridge missing data or a new window.
public struct UsagePoint: Equatable, Sendable {
    public var time: Date
    public var usedPercent: Double
    public var segment: Int
    public var limited: Bool

    public init(time: Date, usedPercent: Double, segment: Int = 0, limited: Bool = false) {
        self.time = time
        self.usedPercent = usedPercent
        self.segment = segment
        self.limited = limited
    }
}

public struct DayUsage: Equatable, Sendable {
    public var dayStart: Date
    /// Observed short-window levels during this day; refresh events are separate, not invented readings.
    public var points: [UsagePoint]
    /// Refreshes (ends of anchored windows) that happened during this day.
    public var refreshes: [Date]
    /// Weekly refresh markers on this day, separate from 5-hour refreshes.
    public var weeklyRecoveries: [WeeklyRecovery] = []
    /// Windows opened by the app (confirmed) during this day.
    public var appAnchors: [Date]
    /// Short-window percent consumed during this day (100 = one full 5-hour window).
    public var totalPercent: Double
    /// At least one reading was taken this day (a day without readings is unknown, not zero use).
    public var hasData: Bool = true
    /// Work-time overlay: the active plan for today, the day's last recorded schedule for past dates.
    public var workBlocks: [FocusBlock] = []
    public var usesCurrentWorkBlocksForPastDay: Bool = false
}

/// One bar of the daily chart.
public struct DailyTotal: Equatable, Sendable {
    public var day: Date
    public var percent: Double
    /// False when no reading was taken that day: show it as missing, not as zero.
    public var hasData: Bool
}

/// Turns 10-minute readings into usage curves and per-day totals. Pure; only the latest account is used.
public enum UsageSeries {
    struct Point {
        var t: Date; var used: Double; var resets: Date?; var anchored: Bool
        var limited: Bool; var segment: Int
    }

    /// A gap between readings longer than this breaks the curve.
    static let gapBreak: TimeInterval = 40 * 60

    /// The latest identified account only. Keep anonymous legacy history only when there are no tagged reads.
    public static func accountSamples(_ samples: [HistorySample]) -> [HistorySample] {
        let sorted = samples.sorted { $0.reading.readAt < $1.reading.readAt }
        let tag = sorted.last(where: { $0.reading.accountTag != nil })?.reading.accountTag
        return sorted.filter { $0.reading.accountTag == tag }
    }

    static func points(_ accountSamples: [HistorySample]) -> [Point] {
        var clusters = ResetClusters(), result: [Point] = []
        var segment = 0, interrupted = false
        for (index, sample) in accountSamples.enumerated() {
            let r = sample.reading, t = r.readAt
            // Multiple snapshots at one instant are one observation.
            if index + 1 < accountSamples.count, accountSamples[index + 1].reading.readAt == t { continue }
            guard r.pool == nil || r.pool == "codex", let short = r.short,
                  short.windowMinutes == QuotaEvidence.supportedShortMinutes, (0...100).contains(short.usedPercent) else {
                interrupted = true; continue
            }
            let lead = short.resetsAt?.timeIntervalSince(t)
            let validReset = lead.map { $0 > 0 && $0 <= 300 * 60 + 5 } ?? false
            let anchored = validReset && (short.usedPercent > 0 || (lead ?? 0) < 300 * 60 - 5)
            let resets = anchored ? short.resetsAt.map { clusters.canonical($0) } : nil
            if let prev = result.last,
               interrupted || !validReset || prev.resets != resets || short.usedPercent < prev.used || t.timeIntervalSince(prev.t) > gapBreak {
                segment += 1
            }
            let limited = short.usedPercent >= 99.5 || r.limitReached || r.ordinaryUsageAllowed == false || (r.weekly?.usedPercent ?? 0) >= 99.5
            result.append(Point(t: t, used: short.usedPercent, resets: resets, anchored: anchored, limited: limited, segment: segment))
            // A reported percentage is still a reading without a reliable reset; don't infer a rate from it.
            interrupted = !validReset
        }
        return result
    }

    /// Usage added between consecutive readings, attributed to the later reading's time.
    public static func increments(_ samples: [HistorySample]) -> [(time: Date, percent: Double)] {
        increments(points(accountSamples(samples)))
    }

    private static func increments(_ pts: [Point]) -> [(time: Date, percent: Double)] {
        var out: [(Date, Double)] = []
        for (prev, cur) in zip(pts, pts.dropFirst()) {
            guard cur.anchored else { continue }
            if let a = prev.resets, let b = cur.resets, abs(a.timeIntervalSince(b)) < 60 {
                if cur.used > prev.used { out.append((cur.t, cur.used - prev.used)) }
            } else if cur.used > 0 {
                // A new window: everything it shows was used since it started.
                out.append((cur.t, cur.used))
            }
        }
        return out
    }

    public static func day(_ day: Date, samples: [HistorySample], anchors: [AnchorAttempt] = [], now: Date = Date(),
                           calendar: Calendar, activeWorkBlocks: [FocusBlock] = []) -> DayUsage {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let account = accountSamples(samples.filter { $0.reading.readAt <= now })
        let pts = points(account)
        let recoveries = WeeklyRecovery.events(in: account).filter { $0.time >= start && $0.time < end }
        var refreshes = Set<Date>()
        for p in pts { if let r = p.resets, r >= start, r < end, r <= now { refreshes.insert(r) } }
        let curve = pts.filter { $0.t >= start && $0.t < end }.map {
            UsagePoint(time: $0.t, usedPercent: $0.used, segment: $0.segment, limited: $0.limited)
        }
        let total = increments(pts).filter { $0.time >= start && $0.time < end }.map(\.percent).reduce(0, +)
        let tag = account.last?.reading.accountTag
        let opened = anchors.filter { $0.accountTag == tag && $0.status == .confirmed && $0.startedAt >= start && $0.startedAt < end }.map(\.startedAt)
        let hasData = account.contains { $0.reading.readAt >= start && $0.reading.readAt < end }
        let isPast = end <= now
        let recorded = isPast ? account.last { $0.reading.readAt >= start && $0.reading.readAt < end && $0.workBlocks != nil }?.workBlocks : nil
        return DayUsage(dayStart: start, points: curve, refreshes: refreshes.sorted(), weeklyRecoveries: recoveries,
                        appAnchors: opened, totalPercent: total, hasData: hasData,
                        workBlocks: recorded ?? activeWorkBlocks, usesCurrentWorkBlocksForPastDay: isPast && recorded == nil)
    }

    /// Daily totals for the last `days` days (oldest first). Days without readings have `hasData == false`.
    public static func dailyTotals(_ samples: [HistorySample], days: Int, now: Date, calendar: Calendar) -> [DailyTotal] {
        let today = calendar.startOfDay(for: now)
        let account = accountSamples(samples.filter { $0.reading.readAt <= now })
        let pts = points(account), inc = increments(pts)
        let observed = Set(pts.map { calendar.startOfDay(for: $0.t) })
        return (0..<days).reversed().map { back in
            let d = calendar.date(byAdding: .day, value: -back, to: today) ?? today
            let next = calendar.date(byAdding: .day, value: 1, to: d) ?? d.addingTimeInterval(86_400)
            return DailyTotal(day: d, percent: inc.filter { $0.time >= d && $0.time < next }.map(\.percent).reduce(0, +),
                              hasData: observed.contains(d))
        }
    }

    /// Days (start-of-day) that have at least one reading, newest last.
    public static func daysWithData(_ samples: [HistorySample], calendar: Calendar) -> [Date] {
        Array(Set(accountSamples(samples).map { calendar.startOfDay(for: $0.reading.readAt) })).sorted()
    }
}

// MARK: - Usage intensity (12-27)

/// How fast the 5-hour quota was used in one slot of the day. Unit: windows per hour (1.0 = at this pace one full
/// 5-hour window is gone in an hour). `observed` = fraction of the slot covered by readings; `limited` = fraction
/// of that observed time spent limited. Only unrestricted intervals contribute to the rate.
public struct IntensitySlot: Codable, Equatable, Sendable {
    public var minuteOfDay: Int
    public var windowsPerHour: Double
    public var observed: Double
    public var limited: Double
    /// Mean observed 5-hour level, not cumulative daily consumption. Nil means no level was read.
    public var meanUsedPercent: Double?
    public var hadLimitedReading: Bool = false
    public var levelJoinsPrevious: Bool = false
    public var rateJoinsPrevious: Bool = false

    public func value(for metric: QuotaMetric) -> Double? {
        switch metric {
        case .intensity: return observed > 0 && limited < 1 ? windowsPerHour : nil
        case .used: return meanUsedPercent
        case .remaining: return meanUsedPercent.map { 100 - $0 }
        }
    }
}

public struct DayIntensitySlot: Sendable {
    public var start: Date
    public struct Span: Sendable {
        public var start: Date; public var end: Date; public var limited: Bool
        public var midpoint: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }
    public var spans: [Span]
    public var windowsPerHour: Double?
    public var limited: Bool
    public var joinsPrevious: Bool
}

/// Average intensity over the last `days` days, per `slotMinutes` slot of the day.
public struct IntensityProfile: Codable, Equatable, Sendable {
    public var days: Int
    public var slotMinutes: Int
    /// Days that had any reading.
    public var daysWithData: Int
    /// Mean over observed time only (a slot nobody observed is unknown, not zero).
    public var slots: [IntensitySlot]
    /// Exact local-clock coverage for wholly limited slots; mixed slots report a fraction instead.
    public var limitedHours: [Range<Double>] = []

    /// Do not draw a line across clock hours with no usable observations.
    public func runs(for metric: QuotaMetric) -> [[IntensitySlot]] {
        var runs: [[IntensitySlot]] = [], previous: Int?
        for s in slots where s.value(for: metric) != nil {
            let linked = metric == .intensity ? s.rateJoinsPrevious : s.levelJoinsPrevious
            if linked, previous == s.minuteOfDay - slotMinutes, !runs.isEmpty { runs[runs.count - 1].append(s) }
            else { runs.append([s]) }
            previous = s.minuteOfDay
        }
        return runs
    }
    public var observedRuns: [[IntensitySlot]] { runs(for: .intensity) }

    /// Highest slot mean, for scaling charts.
    public var peak: Double { slots.map(\.windowsPerHour).max() ?? 0 }
}

extension UsageSeries {
    private struct Bucket {
        var used = 0.0, seconds = 0.0, limitedSeconds = 0.0
        var levelSeconds = 0.0, readingsSum = 0.0, readingCount = 0
        var hadLimitedReading = false
        var segment: Int?, mixedSegments = false
        mutating func observe(segment id: Int) {
            if let segment, segment != id { mixedSegments = true }
            segment = id
        }
        var spans: [DayIntensitySlot.Span] = []
        var firstSegment: Int?, lastSegment: Int?
        var levelJoinsPrevious = false, rateJoinsPrevious = false
        var rate: Double? { seconds > limitedSeconds ? used / 100 / ((seconds - limitedSeconds) / 3600) : nil }
    }

    /// Attribute only brackets inside one window with continuous readings. Levels are the observed step
    /// values, weighted by covered seconds, not a ramp interpolated between percentages. Never extrapolate
    /// beyond the final observation. Single readings still contribute a level fallback, but never a rate.
    private static func buckets(_ pts: [Point], from: Date, to: Date, slotMinutes: Int) -> [Bucket] {
        let width = Double(slotMinutes * 60)
        let n = Int((to.timeIntervalSince(from) / width).rounded(.up))
        guard n > 0 else { return [] }
        var out = Array(repeating: Bucket(), count: n)
        for p in pts where p.t >= from && p.t < to {
            let i = Int(p.t.timeIntervalSince(from) / width)
            out[i].observe(segment: p.segment)
            out[i].readingsSum += p.used; out[i].readingCount += 1
            out[i].hadLimitedReading = out[i].hadLimitedReading || p.limited
        }
        for (a, b) in zip(pts, pts.dropFirst()) where a.segment == b.segment {
            let span = b.t.timeIntervalSince(a.t)
            guard span > 0 else { continue }
            let inc = max(0, b.used - a.used)
            var t = max(a.t, from)
            let end = min(b.t, to)
            while t < end {
                let i = Int(t.timeIntervalSince(from) / width)
                let next = min(end, from.addingTimeInterval(Double(i + 1) * width))
                let piece = next.timeIntervalSince(t)
                out[i].observe(segment: a.segment)
                if a.limited { out[i].limitedSeconds += piece }
                else { out[i].used += inc * piece / span }
                out[i].levelSeconds += a.used * piece
                out[i].seconds += piece
                if out[i].spans.isEmpty { out[i].firstSegment = a.segment }
                if let j = out[i].spans.indices.last, out[i].spans[j].end == t,
                   out[i].lastSegment == a.segment, out[i].spans[j].limited == a.limited {
                    out[i].spans[j].end = next
                } else { out[i].spans.append(.init(start: t, end: next, limited: a.limited)) }
                out[i].lastSegment = a.segment
                t = next
            }
            // An actual endpoint at the next bucket's start can join levels even if no later rate exists.
            if b.t >= from, b.t < to {
                let i = Int(b.t.timeIntervalSince(from) / width)
                if i > 0, a.t < from.addingTimeInterval(Double(i) * width) { out[i].levelJoinsPrevious = true }
            }
        }
        for i in out.indices where i > 0 {
            guard let prev = out[i - 1].spans.last, let cur = out[i].spans.first else { continue }
            let linked = prev.end == cur.start && out[i - 1].lastSegment == out[i].firstSegment
            out[i].rateJoinsPrevious = linked && !prev.limited && !cur.limited
            out[i].levelJoinsPrevious = out[i].levelJoinsPrevious || linked
        }
        return out
    }

    /// Average intensity by time of day over the last `days` days (only observed time counts).
    public static func intensity(_ samples: [HistorySample], days: Int, now: Date, calendar: Calendar,
                                 slotMinutes: Int = 30) -> IntensityProfile {
        let today = calendar.startOfDay(for: now)
        let perDay = 1440 / slotMinutes
        var totals = Array(repeating: Bucket(), count: perDay), withData = 0
        var coverage = Array(repeating: [Range<Double>](), count: perDay)
        let account = points(accountSamples(samples.filter { $0.reading.readAt <= now }))
        for back in 0..<days {
            guard let d = calendar.date(byAdding: .day, value: -back, to: today),
                  let next = calendar.date(byAdding: .day, value: 1, to: d) else { continue }
            let day = account.filter { $0.t >= d.addingTimeInterval(-gapBreak) && $0.t <= next.addingTimeInterval(gapBreak) }
            guard day.contains(where: { $0.t >= d && $0.t < next }) else { continue }
            withData += 1
            let dayBuckets = buckets(day, from: d, to: next, slotMinutes: slotMinutes)
            for (i, v) in dayBuckets.enumerated() {
                let time = d.addingTimeInterval(Double(i * slotMinutes * 60))
                let minute = calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
                let k = minute / slotMinutes // local clock slot, including both copies of a repeated DST hour
                guard k < perDay else { continue }
                totals[k].used += v.used; totals[k].seconds += v.seconds; totals[k].limitedSeconds += v.limitedSeconds
                totals[k].levelSeconds += v.levelSeconds
                totals[k].hadLimitedReading = totals[k].hadLimitedReading || v.hadLimitedReading || v.limitedSeconds > 0
                for span in v.spans where span.limited {
                    let base = Double(minute * 60)
                    let start = (base + span.start.timeIntervalSince(time)) / 3600
                    let end = (base + span.end.timeIntervalSince(time)) / 3600
                    coverage[k].append(start..<end)
                }
                if v.readingCount > 0 { // If no duration is covered, weight observed days equally, not polling frequency.
                    totals[k].readingsSum += v.readingsSum / Double(v.readingCount); totals[k].readingCount += 1
                }
                // A bucket containing a reset/gap can report a mean, but that mean isn't an endpoint
                // of either window. Render it as a point unless another day actually connects the slots.
                let unmixed = i > 0 && !v.mixedSegments && !dayBuckets[i - 1].mixedSegments
                totals[k].levelJoinsPrevious = totals[k].levelJoinsPrevious || (unmixed && v.levelJoinsPrevious)
                totals[k].rateJoinsPrevious = totals[k].rateJoinsPrevious || (unmixed && v.rateJoinsPrevious)
            }
        }
        let slots = totals.enumerated().map { i, v -> IntensitySlot in
            let mean = v.seconds > 0 ? v.levelSeconds / v.seconds : (v.readingCount > 0 ? v.readingsSum / Double(v.readingCount) : nil)
            return IntensitySlot(minuteOfDay: i * slotMinutes, windowsPerHour: v.rate ?? 0,
                                 observed: min(1, v.seconds / Double(max(1, withData) * slotMinutes * 60)),
                                 limited: v.seconds > 0 ? v.limitedSeconds / v.seconds : 0,
                                 meanUsedPercent: mean, hadLimitedReading: v.hadLimitedReading,
                                 levelJoinsPrevious: v.levelJoinsPrevious, rateJoinsPrevious: v.rateJoinsPrevious)
        }
        var limitedHours: [Range<Double>] = []
        for i in slots.indices where slots[i].limited == 1 {
            for span in coverage[i].sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = limitedHours.last, last.upperBound >= span.lowerBound {
                    limitedHours[limitedHours.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
                } else { limitedHours.append(span) }
            }
        }
        return IntensityProfile(days: days, slotMinutes: slotMinutes, daysWithData: withData, slots: slots, limitedHours: limitedHours)
    }

    /// One day's actual covered spans per slot. Fully limited time is not an observed zero demand.
    public static func dayRates(_ samples: [HistorySample], day: Date, calendar: Calendar, now: Date,
                                slotMinutes: Int = 30) -> [DayIntensitySlot] {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let account = accountSamples(samples.filter { $0.reading.readAt <= now }).filter {
            $0.reading.readAt >= start.addingTimeInterval(-gapBreak) && $0.reading.readAt <= end.addingTimeInterval(gapBreak)
        }
        return buckets(points(account), from: start, to: end, slotMinutes: slotMinutes).enumerated().map { i, v in
            DayIntensitySlot(start: start.addingTimeInterval(Double(i * slotMinutes * 60)),
                             spans: v.spans, windowsPerHour: v.rate,
                             limited: v.limitedSeconds > 0, joinsPrevious: v.rateJoinsPrevious)
        }
    }

    /// Curve knots sit at the centers of usable spans. Extend only to the observed ends of each run;
    /// a limit, reset or missing observation can split a single half-hour into several runs.
    public static func dayRateRuns(_ slots: [DayIntensitySlot]) -> [[(time: Date, rate: Double)]] {
        var runs: [[(time: Date, rate: Double)]] = []
        for (i, slot) in slots.enumerated() {
            guard let rate = slot.windowsPerHour else { continue }
            for (j, span) in slot.spans.enumerated() where !span.limited {
                if j > 0 || !slot.joinsPrevious || runs.isEmpty { runs.append([(span.start, rate)]) }
                runs[runs.count - 1].append((span.midpoint, rate))
                if j + 1 < slot.spans.count || i + 1 == slots.count || !slots[i + 1].joinsPrevious {
                    runs[runs.count - 1].append((span.end, rate))
                }
            }
        }
        return runs
    }

    public static func dayIntensity(_ samples: [HistorySample], day: Date, calendar: Calendar, now: Date,
                                    slotMinutes: Int = 30) -> [(start: Date, windowsPerHour: Double?, limited: Bool)] {
        dayRates(samples, day: day, calendar: calendar, now: now, slotMinutes: slotMinutes).map {
            ($0.start, $0.windowsPerHour, $0.limited)
        }
    }
}
