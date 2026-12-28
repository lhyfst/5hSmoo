import Foundation

/// Mechanics assumed by the simulator. Capacities are in "percent of one short window".
public struct QuotaRules: Codable, Equatable, Sendable {
    public var windowMinutes: Int
    public var windowCapacity: Double
    /// nil = the weekly window never binds in this scenario.
    public var weeklyCapacity: Double?
    public var weeklyMinutes: Int
    /// Short-window cost of one app-sent anchoring request.
    public var appRequestCost: Double

    public init(windowMinutes: Int = 300, windowCapacity: Double = 100, weeklyCapacity: Double? = nil,
                weeklyMinutes: Int = 10_080, appRequestCost: Double = 0.5) {
        self.windowMinutes = windowMinutes
        self.windowCapacity = windowCapacity
        self.weeklyCapacity = weeklyCapacity
        self.weeklyMinutes = weeklyMinutes
        self.appRequestCost = appRequestCost
    }
}

/// Real demand in the scenario (what the user actually does), independent of the plan.
public struct DemandSession: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// Short-window percent consumed per hour while the session runs.
    public var percentPerHour: Double

    public init(start: Date, end: Date, percentPerHour: Double) {
        self.start = start
        self.end = end
        self.percentPerHour = percentPerHour
    }
}

public struct Scenario: Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var calendar: Calendar
    public var start: Date
    public var days: Int
    /// What the app knows: the user's plan.
    public var plan: Plan
    public var demand: [DemandSession]
    /// When the Mac is awake and the app can act.
    public var awake: [DateInterval]
    /// When the network / provider is unreachable (app cannot read or send).
    public var offline: [DateInterval]
    public var rules: QuotaRules
    /// Optional running window at `start` (for forecasts from live state).
    public var initialAnchoredAt: Date? = nil
    public var initialUsedPercent: Double = 0
    /// Targets the app already acted on before `start` (from the real ledger, for forecasts).
    public var handledTargets: [Date] = []

    public init(id: String, title: String, summary: String, calendar: Calendar, start: Date, days: Int, plan: Plan,
                demand: [DemandSession], awake: [DateInterval], offline: [DateInterval] = [], rules: QuotaRules = QuotaRules()) {
        self.id = id
        self.title = title
        self.summary = summary
        self.calendar = calendar
        self.start = start
        self.days = days
        self.plan = plan
        self.demand = demand
        self.awake = awake
        self.offline = offline
        self.rules = rules
    }

    public var end: Date { calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86_400) }
}
