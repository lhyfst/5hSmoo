import Foundation

public struct SimulationOptions: Sendable {
    /// How often the app re-reads state while awake (it also wakes at planned times and on Mac wake).
    public var pollMinutes: Int
    public var safety: SafetyPolicy
    public var recordEvents: Bool

    public init(pollMinutes: Int = 10, safety: SafetyPolicy = SafetyPolicy(), recordEvents: Bool = false) {
        self.pollMinutes = pollMinutes
        self.safety = safety
        self.recordEvents = recordEvents
    }
}

public struct SimEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case userAnchor = "anchor.user"
        case appAnchor = "anchor.app"
        case refresh
        case missedAsleep = "missed.asleep"
        case missedOffline = "missed.offline"
    }

    public var time: Date
    public var kind: Kind
    public var detail: String
}

public struct Metrics: Codable, Equatable, Sendable {
    public var days: Int = 0
    public var demandMinutes: Double = 0
    /// Primary metric: minutes of real demand that could not be served.
    public var interruptedMinutes: Double = 0
    public var interruptedFocusMinutes: Double = 0
    public var weeklyBlockedMinutes: Double = 0
    public var appAnchors: Int = 0
    public var userAnchors: Int = 0
    public var appRequestCost: Double = 0
    public var servedPercent: Double = 0
    public var refreshes: Int = 0
    public var focusBlocks: Int = 0
    public var blocksWithMidRefresh: Int = 0
    public var targets: Int = 0
    public var targetHits: Int = 0
    public var targetDeviationMinutesTotal: Double = 0
    public var plannedMissedAsleep: Int = 0
    public var plannedMissedOffline: Int = 0
    /// Days with any real demand (the denominator users care about).
    public var activeDays: Int = 0

    public var interruptedPerDay: Double { days > 0 ? interruptedMinutes / Double(days) : 0 }
    public var interruptedPerActiveDay: Double { activeDays > 0 ? interruptedMinutes / Double(activeDays) : 0 }
    /// Short-window capacity actually used per active day, in full windows.
    public var windowsUsedPerActiveDay: Double { activeDays > 0 ? servedPercent / 100 / Double(activeDays) : 0 }
    public var appAnchorsPerDay: Double { days > 0 ? Double(appAnchors) / Double(days) : 0 }
    public var appAnchorsPerActiveDay: Double { activeDays > 0 ? Double(appAnchors) / Double(activeDays) : 0 }
    public var meanTargetDeviation: Double? { targetHits > 0 ? targetDeviationMinutesTotal / Double(targetHits) : nil }
    public var midRefreshRate: Double { focusBlocks > 0 ? Double(blocksWithMidRefresh) / Double(focusBlocks) : 0 }
}

public struct SimulationResult: Sendable {
    public var scenarioID: String
    public var strategyID: String
    public var metrics: Metrics
    public var events: [SimEvent]
}

/// Minute-stepped replay of a scenario with one strategy. Deterministic.
public enum Simulator {
    public static func run(_ scenario: Scenario, strategy: SchedulingStrategy?, strategyID: String? = nil,
                           options: SimulationOptions = SimulationOptions()) -> SimulationResult {
        let start = scenario.start
        let total = Int(scenario.end.timeIntervalSince(start) / 60)
        let rules = scenario.rules
        let W = rules.windowMinutes
        let cal = scenario.calendar
        func time(_ m: Int) -> Date { start.addingTimeInterval(Double(m) * 60) }
        func minuteIndex(_ d: Date) -> Int { Int((d.timeIntervalSince(start) / 60).rounded(.up)) }

        // Precompute per-minute inputs.
        var demand = [Double](repeating: 0, count: total)
        for s in scenario.demand {
            let a = max(0, Int((s.start.timeIntervalSince(start) / 60).rounded(.down)))
            let b = min(total, Int((s.end.timeIntervalSince(start) / 60).rounded(.down)))
            if a < b { for m in a..<b { demand[m] += s.percentPerHour / 60 } }
        }
        func mask(_ intervals: [DateInterval]) -> [Bool] {
            var out = [Bool](repeating: false, count: total)
            for i in intervals {
                let a = max(0, Int((i.start.timeIntervalSince(start) / 60).rounded(.down)))
                let b = min(total, Int((i.end.timeIntervalSince(start) / 60).rounded(.down)))
                if a < b { for m in a..<b { out[m] = true } }
            }
            return out
        }
        let awake = mask(scenario.awake)
        let offline = mask(scenario.offline)
        let blocks = scenario.plan.blocks(from: start, to: scenario.end, calendar: cal)
        let focus = mask(blocks.map { DateInterval(start: $0.start, end: $0.end) })

        var metrics = Metrics()
        metrics.days = scenario.days
        var events: [SimEvent] = []
        func log(_ m: Int, _ kind: SimEvent.Kind, _ detail: String = "") {
            if options.recordEvents { events.append(SimEvent(time: time(m), kind: kind, detail: detail)) }
        }

        var anchoredAt: Int? = scenario.initialAnchoredAt.map { Int(($0.timeIntervalSince(start) / 60).rounded(.down)) }
        var used = scenario.initialAnchoredAt == nil ? 0.0 : scenario.initialUsedPercent
        var weeklyAnchoredAt: Int? = nil
        var weeklyUsed = 0.0
        var refreshTimes: [Date] = []
        var nextEval = 0
        var plannedAnchor: Int? = nil
        var handledTargets = scenario.handledTargets
        var wasAwake = false

        func weeklyRemaining() -> Double {
            guard let cap = rules.weeklyCapacity else { return .infinity }
            return max(0, cap - weeklyUsed)
        }
        func charge(_ amount: Double, at m: Int) {
            used += amount
            if rules.weeklyCapacity != nil {
                if weeklyAnchoredAt == nil { weeklyAnchoredAt = m }
                weeklyUsed += amount
            }
        }

        for m in 0..<total {
            // 1. Expire windows.
            if let a = anchoredAt, m >= a + W {
                anchoredAt = nil
                used = 0
                refreshTimes.append(time(a + W))
                log(a + W, .refresh)
            }
            if let wa = weeklyAnchoredAt, m >= wa + rules.weeklyMinutes {
                weeklyAnchoredAt = nil
                weeklyUsed = 0
            }

            // 2. Planned anchors that pass while the app cannot act are missed (never replayed).
            let canAct = awake[m] && !offline[m]
            if let p = plannedAnchor, m >= p, !canAct {
                if !awake[m] { metrics.plannedMissedAsleep += 1; log(m, .missedAsleep) } else { metrics.plannedMissedOffline += 1; log(m, .missedOffline) }
                plannedAnchor = nil
            }

            // 3. App decision.
            let justWoke = awake[m] && !wasAwake
            wasAwake = awake[m]
            if canAct && (m >= nextEval || justWoke) {
                let now = time(m)
                let view: ShortWindowView
                if let a = anchoredAt {
                    view = ShortWindowView(phase: .active, confirmed: true, resetsAt: time(a + W), usedPercent: used,
                                           windowMinutes: W, observedAt: now, evidence: "sim")
                } else {
                    view = ShortWindowView(phase: .unanchored, confirmed: true, usedPercent: 0, windowMinutes: W,
                                           observedAt: now, evidence: "sim")
                }
                let weeklyPct = rules.weeklyCapacity.map { weeklyUsed / $0 * 100 }
                var input = EngineInput(now: now, plan: scenario.plan, calendar: cal, strategy: strategy,
                                        paused: false, window: view, weeklyUsedPercent: weeklyPct,
                                        safety: options.safety, handledTargets: handledTargets)
                if strategy is SkipMissedStrategy, plannedAnchor == m, !justWoke {
                    input.requiredTarget = time(m + W)
                }
                let action = DecisionEngine.evaluate(input)
                switch action {
                case .anchorNow(let reason):
                    if anchoredAt == nil && weeklyRemaining() > rules.appRequestCost {
                        anchoredAt = m
                        charge(rules.appRequestCost, at: m)
                        metrics.appAnchors += 1
                        metrics.appRequestCost += rules.appRequestCost
                        log(m, .appAnchor, reason.code)
                        if let t = reason.target { handledTargets.append(t) }
                    }
                    plannedAnchor = nil
                    nextEval = m + options.pollMinutes
                case .wait(let until, let planned, _):
                    plannedAnchor = planned.map(minuteIndex)
                    var next = m + options.pollMinutes
                    if let u = until { next = min(next, max(m + 1, minuteIndex(u))) }
                    nextEval = next
                }
            }

            // 4. User demand.
            let d = demand[m]
            if d > 0 {
                metrics.demandMinutes += 1
                let weeklyLeft = weeklyRemaining()
                if anchoredAt == nil && weeklyLeft > 0 {
                    anchoredAt = m
                    metrics.userAnchors += 1
                    log(m, .userAnchor)
                }
                var served = 0.0
                let windowLeft = anchoredAt != nil ? max(0, rules.windowCapacity - used) : 0
                if anchoredAt != nil {
                    served = min(d, windowLeft, weeklyLeft)
                    charge(served, at: m)
                }
                metrics.servedPercent += served
                let lost = (d - served) / d
                metrics.interruptedMinutes += lost
                if focus[m] { metrics.interruptedFocusMinutes += lost }
                if lost > 0 && weeklyLeft < min(d, windowLeft) + 1e-9 && weeklyLeft < .infinity {
                    metrics.weeklyBlockedMinutes += lost
                }
            }
        }
        metrics.refreshes = refreshTimes.count
        metrics.activeDays = Set(scenario.demand.map { Plan.dateKey($0.start, calendar: cal) }).count

        // Refresh placement metrics.
        metrics.focusBlocks = blocks.count
        metrics.blocksWithMidRefresh = blocks.filter { b in refreshTimes.contains { b.inMiddleHalf($0) } }.count
        let targets = scenario.plan.targets(from: start, to: scenario.end, calendar: cal)
        metrics.targets = targets.count
        for t in targets {
            let candidates = refreshTimes.filter { r in
                if let b = t.block { return b.inMiddleHalf(r) }
                return abs(r.timeIntervalSince(t.time)) <= 3600
            }
            if let best = candidates.map({ abs($0.timeIntervalSince(t.time)) / 60 }).min() {
                metrics.targetHits += 1
                metrics.targetDeviationMinutesTotal += best
            }
        }
        return SimulationResult(scenarioID: scenario.id, strategyID: strategyID ?? strategy?.id ?? "observe-only",
                                metrics: metrics, events: events)
    }
}
