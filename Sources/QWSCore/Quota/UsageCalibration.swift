import Foundation

/// Estimates how fast one short window is actually consumed, from consecutive readings of the same window.
///
/// This is a measurement, not a model: it is only as good as the readings it sees. Long idle gaps inside
/// a window pull the rate down, so treat it as a mild under-estimate of heavy use — which is the safe
/// direction for `lookahead.heavyHours` (guessing the window lasts longer makes the app less pushy).
public enum UsageCalibration {
    public struct Estimate: Codable, Equatable, Sendable {
        public var percentPerHour: Double
        public var hoursPerFullWindow: Double
        public var spanMinutes: Double
        public var samples: Int
        public var observedAt: Date
    }

    public static func estimate(readings: [QuotaReading]) -> Estimate? {
        struct Point { var at: Date; var used: Double; var resets: Date }
        let points: [Point] = readings.compactMap { r in
            guard let s = r.short, let resets = s.resetsAt else { return nil }
            return Point(at: r.readAt, used: s.usedPercent, resets: resets)
        }.sorted { $0.at < $1.at }
        guard points.count >= 2 else { return nil }

        // Group by window identity (same resetsAt) and measure first → last inside each group.
        var groups: [Date: [Point]] = [:]
        for p in points { groups[p.resets, default: []].append(p) }
        var best: Estimate?
        for (_, group) in groups {
            guard let first = group.first, let last = group.last, group.count >= 2 else { continue }
            guard last.used >= first.used else { continue }
            let hours = last.at.timeIntervalSince(first.at) / 3600
            let delta = last.used - first.used
            guard hours >= 0.08, delta > 0 else { continue }
            let rate = delta / hours
            guard rate.isFinite, rate > 0.05, rate < 2_000 else { continue }
            let candidate = Estimate(percentPerHour: rate, hoursPerFullWindow: 100 / rate,
                                     spanMinutes: hours * 60, samples: group.count, observedAt: last.at)
            if best == nil || candidate.spanMinutes > best!.spanMinutes { best = candidate }
        }
        return best
    }

    /// Suggests a `heavyHours` value for lookahead strategies: measured rate, clamped to the parameter range,
    /// nudged down 20 % because measurement includes idle pauses while "heavy" means continuous use.
    public static func suggestedHeavyHours(_ estimate: Estimate?) -> Double? {
        guard let estimate else { return nil }
        let adjusted = estimate.hoursPerFullWindow * 0.8
        return min(5, max(0.5, (adjusted * 10).rounded() / 10))
    }
}
