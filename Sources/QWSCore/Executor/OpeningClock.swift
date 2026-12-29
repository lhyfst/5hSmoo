import Foundation

/// A running host may act on a minute boundary it observed, not one it discovered after launch, sleep or a clock jump.
public struct OpeningClock {
    private var last: Date?
    private var generation: Int?
    public init() {}

    public mutating func tick(at now: Date, revision: Int?, config: AppConfig) -> Date? {
        defer { last = now; generation = revision }
        guard let revision, revision == generation, let last, now > last, now.timeIntervalSince(last) <= 10,
              let profile = config.activeProfile else { return nil }
        let cal = config.plan.calendar()
        guard let opening = cal.dateInterval(of: .minute, for: now)?.start, last < opening else { return nil }
        let local = LocalTime(minuteOfDay: cal.component(.hour, from: opening) * 60 + cal.component(.minute, from: opening))
        guard profile.openingTimes.contains(local), profile.isAppOpened(windowStartingAt: local) else { return nil }
        let target = opening.addingTimeInterval(TimeInterval(RefreshProfile.windowMinutes * 60))
        // An exception or DST transition can change the target the shared strategy would use. Never substitute another opening.
        return config.plan.targets(from: target, to: target.addingTimeInterval(1), calendar: cal).contains { $0.explicit && $0.time == target } ? target : nil
    }
}
