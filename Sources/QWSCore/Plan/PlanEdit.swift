import Foundation

/// Declarative plan changes shared by CLI and GUI.
public enum PlanEdit: Equatable, Sendable {
    /// Replace the template for the given weekdays.
    case setDays([Weekday], DayPlan)
    /// Override one date (`yyyy-MM-dd`); `.off` means "no plan that day".
    case setDate(String, DayPlan)
    /// Remove a date override.
    case clearDate(String)
    /// nil = follow the Mac's time zone.
    case setTimeZone(String?)
}

extension Plan {
    public mutating func apply(_ edits: [PlanEdit]) {
        for edit in edits {
            switch edit {
            case .setDays(let days, let dayPlan):
                for d in days {
                    if dayPlan.isOff { week.removeValue(forKey: d.key) } else { week[d.key] = dayPlan }
                }
            case .setDate(let key, let dayPlan):
                exceptions[key] = dayPlan
            case .clearDate(let key):
                exceptions.removeValue(forKey: key)
            case .setTimeZone(let id):
                timeZoneIdentifier = id
            }
        }
    }

    public func applying(_ edits: [PlanEdit]) -> Plan {
        var copy = self
        copy.apply(edits)
        return copy
    }

    /// One line per weekday + exceptions, for humans.
    public func describeLines() -> [String] {
        func describe(_ day: DayPlan) -> String {
            if day.isOff { return "不安排" }
            var s = day.blocks.map(\.description).joined(separator: "、")
            if s.isEmpty { s = "无专注段" }
            if !day.targets.isEmpty { s += "；希望刷新 " + day.targets.map(\.description).joined(separator: "、") }
            return s
        }
        var lines = Weekday.mondayFirst.map { "\($0.chineseName)  \(describe(week[$0.key] ?? .off))" }
        for key in exceptions.keys.sorted() {
            lines.append("\(key)  \(describe(exceptions[key]!))（单日例外）")
        }
        lines.append("时区  \(timeZoneIdentifier ?? "跟随系统（\(TimeZone.current.identifier)）")")
        return lines
    }
}
