import Foundation

/// Wall-clock time of day, minute precision. `24:00` is allowed only as a block end.
public struct LocalTime: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let minuteOfDay: Int

    public init(minuteOfDay: Int) {
        precondition((0...1440).contains(minuteOfDay), "minuteOfDay out of range")
        self.minuteOfDay = minuteOfDay
    }

    public init(_ hour: Int, _ minute: Int = 0) {
        self.init(minuteOfDay: hour * 60 + minute)
    }

    /// Parses `H:mm` / `HH:mm`; returns nil for malformed input.
    public init?(parsing text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              parts[1].count == 2, (0...24).contains(h), (0..<60).contains(m) else { return nil }
        let total = h * 60 + m
        guard total <= 1440 else { return nil }
        self.init(minuteOfDay: total)
    }

    public var hour: Int { minuteOfDay / 60 }
    public var minute: Int { minuteOfDay % 60 }

    public var description: String { String(format: "%02d:%02d", hour, minute) }

    public static func < (lhs: LocalTime, rhs: LocalTime) -> Bool { lhs.minuteOfDay < rhs.minuteOfDay }
}

extension LocalTime: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = LocalTime(parsing: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid time \(text)")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum Weekday: Int, CaseIterable, Codable, Sendable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    public var key: String {
        switch self {
        case .monday: return "mon"
        case .tuesday: return "tue"
        case .wednesday: return "wed"
        case .thursday: return "thu"
        case .friday: return "fri"
        case .saturday: return "sat"
        case .sunday: return "sun"
        }
    }

    public var chineseName: String {
        switch self {
        case .monday: return "周一"
        case .tuesday: return "周二"
        case .wednesday: return "周三"
        case .thursday: return "周四"
        case .friday: return "周五"
        case .saturday: return "周六"
        case .sunday: return "周日"
        }
    }

    /// Monday-first ordering for display.
    public static let mondayFirst: [Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]

    public init?(key: String) {
        guard let match = Weekday.allCases.first(where: { $0.key == key.lowercased() }) else { return nil }
        self = match
    }

    /// Expands `mon,tue`, `weekdays`, `weekend`, `all`, `mon-fri` into weekdays.
    public static func parseSet(_ text: String) -> [Weekday]? {
        var result: [Weekday] = []
        for raw in text.lowercased().split(separator: ",") {
            let token = raw.trimmingCharacters(in: .whitespaces)
            switch token {
            case "weekdays", "workdays": result += [.monday, .tuesday, .wednesday, .thursday, .friday]
            case "weekend", "weekends": result += [.saturday, .sunday]
            case "all", "everyday", "daily": result += mondayFirst
            default:
                if token.contains("-") {
                    let ends = token.split(separator: "-").map(String.init)
                    guard ends.count == 2, let a = Weekday(key: ends[0]), let b = Weekday(key: ends[1]),
                          let ia = mondayFirst.firstIndex(of: a), let ib = mondayFirst.firstIndex(of: b), ia <= ib
                    else { return nil }
                    result += mondayFirst[ia...ib]
                } else {
                    guard let day = Weekday(key: token) else { return nil }
                    result.append(day)
                }
            }
        }
        var seen = Set<Weekday>()
        return result.filter { seen.insert($0).inserted }
    }
}
