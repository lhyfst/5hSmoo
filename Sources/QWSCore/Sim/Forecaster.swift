import Foundation

/// A forecast is an estimate, never a confirmed refresh. Used for "预计" displays.
public struct ForecastEntry: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case appAnchor = "anchor.app", userAnchor = "anchor.user", refresh }
    public var time: Date
    public var kind: Kind
    public var detail: String
}

public enum Forecaster {
    /// Replays the next `hours` assuming the user starts using Codex at each focus block start at
    /// `percentPerHour`, the Mac stays awake and online. Returns anchors and refreshes in time order.
    public static func forecast(plan: Plan, strategy: SchedulingStrategy?, window: ShortWindowView, now: Date,
                                hours: Double = 24, percentPerHour: Double = 100.0 / 3,
                                safety: SafetyPolicy = SafetyPolicy(), handledTargets: [Date] = []) -> [ForecastEntry] {
        let cal = plan.calendar()
        // The simulator steps whole minutes from its start; align to the next wall-clock minute.
        let now = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.up) * 60)
        let end = now.addingTimeInterval(hours * 3600)
        let blocks = plan.blocks(from: now, to: end, calendar: cal)
        let demand = blocks.map { DemandSession(start: max($0.start, now), end: min($0.end, end), percentPerHour: percentPerHour) }
            .filter { $0.start < $0.end }
        var scenario = Scenario(id: "forecast", title: "forecast", summary: "", calendar: cal, start: now,
                                days: 1, plan: plan, demand: demand,
                                awake: [DateInterval(start: now.addingTimeInterval(-60), end: end.addingTimeInterval(86_400))],
                                rules: QuotaRules(windowMinutes: window.windowMinutes > 0 ? window.windowMinutes : 300))
        if window.phase == .active, let anchored = window.anchoredAt {
            scenario.initialAnchoredAt = anchored
            scenario.initialUsedPercent = window.usedPercent ?? 0
        }
        scenario.days = Int((hours / 24).rounded(.up))
        scenario.handledTargets = handledTargets
        let result = Simulator.run(scenario, strategy: strategy, options: SimulationOptions(safety: safety, recordEvents: true))
        return result.events.compactMap { e -> ForecastEntry? in
            guard e.time < end else { return nil }
            switch e.kind {
            case .appAnchor: return ForecastEntry(time: e.time, kind: .appAnchor, detail: e.detail)
            case .userAnchor: return ForecastEntry(time: e.time, kind: .userAnchor, detail: "")
            case .refresh: return ForecastEntry(time: e.time, kind: .refresh, detail: "")
            default: return nil
            }
        }.sorted { $0.time < $1.time }
    }
}
