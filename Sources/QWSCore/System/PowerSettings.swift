import Foundation

extension AppConfig {
    /// A power preference is independent of quota availability and grants no permission to send.
    public func allowsIdleSleepPrevention(at now: Date, ledgerCorrupt: Bool) -> Bool {
        guard keepAwakeOnAC, automation.openingAccepted, plan.validate().isEmpty, profileIssues.isEmpty,
              SendGate.ruleBlock(config: self, now: now, ledgerCorrupt: ledgerCorrupt) == nil,
              let strategy else { return false }
        return (try? StrategyRegistry.make(strategy.id, strategy.parameters)) != nil
    }
}

/// Read-only interpretation of `pmset -g` and `pmset -g sched`. The app never changes power settings.
public struct PowerSettings: Codable, Equatable, Sendable {
    /// System sleep idle minutes currently in use; 0 = never sleeps automatically.
    public var sleepMinutes: Int?
    /// Process names currently preventing sleep (transient; e.g. an open app).
    public var sleepPreventedBy: [String]
    /// User-visible repeating wake/power-on schedules, raw lines.
    public var repeatingEvents: [String]

    public var neverSleeps: Bool { sleepMinutes == 0 }
    public var hasRepeatingWake: Bool { repeatingEvents.contains { $0.lowercased().contains("wake") || $0.lowercased().contains("poweron") } }

    public static func parse(pmsetG: String, pmsetSched: String) -> PowerSettings {
        var sleep: Int?
        var prevented: [String] = []
        for raw in pmsetG.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("sleep ") || line.hasPrefix("sleep\t") else { continue }
            let rest = line.dropFirst("sleep".count).trimmingCharacters(in: .whitespaces)
            sleep = Int(rest.prefix { $0.isNumber })
            if let open = rest.firstIndex(of: "("), let close = rest.lastIndex(of: ")"), open < close {
                let inside = rest[rest.index(after: open)..<close]
                if let byRange = inside.range(of: "prevented by ") {
                    prevented = inside[byRange.upperBound...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                }
            }
        }
        var repeating: [String] = []
        var inRepeating = false
        for raw in pmsetSched.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("repeating power events") { inRepeating = true; continue }
            if line.lowercased().hasPrefix("scheduled power events") { inRepeating = false; continue }
            if inRepeating && !line.isEmpty { repeating.append(line) }
        }
        var seen = Set<String>()
        return PowerSettings(sleepMinutes: sleep, sleepPreventedBy: prevented.filter { seen.insert($0).inserted },
                             repeatingEvents: repeating)
    }
}
