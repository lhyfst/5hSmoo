import Foundation

/// A focus block on one day, wall-clock. Overnight blocks are not supported in v1.
public struct FocusBlock: Codable, Hashable, Sendable, CustomStringConvertible {
    public var start: LocalTime
    public var end: LocalTime

    public init(start: LocalTime, end: LocalTime) {
        self.start = start
        self.end = end
    }

    /// Parses `08:00-12:00`.
    public init?(parsing text: String) {
        let parts = text.split(separator: "-").map(String.init)
        guard parts.count == 2, let s = LocalTime(parsing: parts[0]), let e = LocalTime(parsing: parts[1]), s < e else {
            return nil
        }
        self.init(start: s, end: e)
    }

    public var lengthMinutes: Int { end.minuteOfDay - start.minuteOfDay }
    public var description: String { "\(start)-\(end)" }
}

/// What the user wants on one day: focus blocks and optional explicit refresh wishes.
/// When `targets` is empty, strategies that need targets use each block's midpoint.
public struct DayPlan: Codable, Hashable, Sendable {
    public var blocks: [FocusBlock]
    public var targets: [LocalTime]
    /// When true, an empty `targets` means "no refresh targets" instead of "use block midpoints".
    /// Profiles always set this: what the timeline shows is exactly what runs (review 12-26).
    public var explicitTargetsOnly: Bool

    public init(blocks: [FocusBlock] = [], targets: [LocalTime] = [], explicitTargetsOnly: Bool = false) {
        self.blocks = blocks.sorted { $0.start < $1.start }
        self.targets = targets.sorted()
        self.explicitTargetsOnly = explicitTargetsOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(blocks: try c.decodeIfPresent([FocusBlock].self, forKey: .blocks) ?? [],
                  targets: try c.decodeIfPresent([LocalTime].self, forKey: .targets) ?? [],
                  explicitTargetsOnly: try c.decodeIfPresent(Bool.self, forKey: .explicitTargetsOnly) ?? false)
    }

    public static let off = DayPlan()

    public var isOff: Bool { blocks.isEmpty && targets.isEmpty }
}

public struct PlanIssue: Codable, Equatable, Sendable {
    public var scope: String
    public var message: String
}

/// The single plan shared by GUI and CLI.
public struct Plan: Codable, Equatable, Sendable {
    /// IANA identifier; nil means "use the Mac's current time zone".
    public var timeZoneIdentifier: String?
    /// Keys: `mon` … `sun`. Missing key = no plan that weekday.
    public var week: [String: DayPlan]
    /// Keys: `yyyy-MM-dd`. Overrides the weekday template for that date.
    public var exceptions: [String: DayPlan]

    public init(timeZoneIdentifier: String? = nil, week: [String: DayPlan] = [:], exceptions: [String: DayPlan] = [:]) {
        self.timeZoneIdentifier = timeZoneIdentifier
        self.week = week
        self.exceptions = exceptions
    }

    /// The illustrative weekday template from the handover (08–12 / 13–17 / 18–22, weekends off).
    /// Used by synthetic scenarios and as a *template* the user may pick — not an applied default.
    public static func classicWeekdays(targets: [LocalTime] = []) -> Plan {
        let day = DayPlan(blocks: [
            FocusBlock(start: LocalTime(8), end: LocalTime(12)),
            FocusBlock(start: LocalTime(13), end: LocalTime(17)),
            FocusBlock(start: LocalTime(18), end: LocalTime(22)),
        ], targets: targets)
        var week: [String: DayPlan] = [:]
        for d in [Weekday.monday, .tuesday, .wednesday, .thursday, .friday] { week[d.key] = day }
        return Plan(week: week)
    }

    public func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        if let id = timeZoneIdentifier, let tz = TimeZone(identifier: id) {
            cal.timeZone = tz
        } else {
            cal.timeZone = .current
        }
        return cal
    }

    public func dayPlan(for date: Date, calendar: Calendar) -> DayPlan {
        if let exception = exceptions[Plan.dateKey(date, calendar: calendar)] { return exception }
        let weekday = Weekday(rawValue: calendar.component(.weekday, from: date)) ?? .monday
        return week[weekday.key] ?? .off
    }

    public var isEmpty: Bool {
        week.values.allSatisfy(\.isOff) && exceptions.isEmpty
    }

    public static func dateKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func parseDateKey(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        guard let date, dateKey(date, calendar: calendar) == key else { return nil }
        return date
    }

    public func validate() -> [PlanIssue] {
        var issues: [PlanIssue] = []
        if let id = timeZoneIdentifier, TimeZone(identifier: id) == nil {
            issues.append(PlanIssue(scope: "timeZone", message: "未知时区 \(id)"))
        }
        func check(_ day: DayPlan, scope: String) {
            for (a, b) in zip(day.blocks, day.blocks.dropFirst()) where b.start < a.end {
                issues.append(PlanIssue(scope: scope, message: "专注段 \(a) 与 \(b) 重叠"))
            }
            // Refreshes closer than 5 h are allowed (the user's plan wins, 12-27); the scheduler skips what it cannot reach.
            for t in day.targets where t.minuteOfDay >= 1440 {
                issues.append(PlanIssue(scope: scope, message: "刷新点 \(t) 超出当天"))
            }
        }
        for (key, day) in week {
            guard Weekday(key: key) != nil else {
                issues.append(PlanIssue(scope: key, message: "未知星期键 \(key)"))
                continue
            }
            check(day, scope: key)
        }
        let cal = calendar()
        for (key, day) in exceptions {
            if Plan.parseDateKey(key, calendar: cal) == nil {
                issues.append(PlanIssue(scope: key, message: "日期格式应为 yyyy-MM-dd"))
            }
            check(day, scope: key)
        }
        return issues
    }
}

// MARK: - Absolute occurrences

public struct BlockOccurrence: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var dayKey: String

    public var midpoint: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public func contains(_ date: Date) -> Bool { date >= start && date < end }
    public func strictlyInside(_ date: Date) -> Bool { date > start && date < end }
    /// In the middle half of the block (a quarter of the block kept on each side). Metric definition only.
    public func inMiddleHalf(_ date: Date) -> Bool {
        let q = duration / 4
        return date >= start.addingTimeInterval(q) && date <= end.addingTimeInterval(-q)
    }
}

public struct TargetOccurrence: Equatable, Sendable {
    public var time: Date
    public var block: BlockOccurrence?
    /// True when the user explicitly asked for this refresh time; false when derived from a block midpoint.
    public var explicit: Bool
}

extension Calendar {
    /// Wall-clock time on the day containing `day`. DST gaps resolve forward.
    public func date(on day: Date, at time: LocalTime) -> Date {
        let start = startOfDay(for: day)
        if time.minuteOfDay == 1440 {
            return self.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        }
        var comps = dateComponents([.year, .month, .day], from: start)
        comps.hour = time.hour
        comps.minute = time.minute
        return self.date(from: comps) ?? start.addingTimeInterval(TimeInterval(time.minuteOfDay * 60))
    }
}

extension Plan {
    /// Days (start-of-day) overlapping [from, to].
    func days(from: Date, to: Date, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: from)
        while day <= to {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    /// Focus blocks whose interval overlaps [from, to), in time order.
    public func blocks(from: Date, to: Date, calendar: Calendar) -> [BlockOccurrence] {
        var result: [BlockOccurrence] = []
        for day in days(from: from, to: to, calendar: calendar) {
            let key = Plan.dateKey(day, calendar: calendar)
            for block in dayPlan(for: day, calendar: calendar).blocks {
                let occ = BlockOccurrence(start: calendar.date(on: day, at: block.start),
                                          end: calendar.date(on: day, at: block.end),
                                          dayKey: key)
                if occ.end > from && occ.start < to { result.append(occ) }
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    /// Refresh wishes in [from, to): explicit targets if the day has any, else block midpoints.
    public func targets(from: Date, to: Date, calendar: Calendar) -> [TargetOccurrence] {
        var result: [TargetOccurrence] = []
        for day in days(from: from, to: to, calendar: calendar) {
            let key = Plan.dateKey(day, calendar: calendar)
            let plan = dayPlan(for: day, calendar: calendar)
            let blocks = plan.blocks.map {
                BlockOccurrence(start: calendar.date(on: day, at: $0.start), end: calendar.date(on: day, at: $0.end), dayKey: key)
            }
            if plan.targets.isEmpty {
                if plan.explicitTargetsOnly { continue }
                for b in blocks { result.append(TargetOccurrence(time: b.midpoint, block: b, explicit: false)) }
            } else {
                for t in plan.targets {
                    let time = calendar.date(on: day, at: t)
                    result.append(TargetOccurrence(time: time, block: blocks.first { $0.strictlyInside(time) }, explicit: true))
                }
            }
        }
        return result.filter { $0.time >= from && $0.time < to }.sorted { $0.time < $1.time }
    }
}
