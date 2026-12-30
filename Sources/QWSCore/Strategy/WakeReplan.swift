import Foundation

/// Re-evaluates the rest of the day when the Mac becomes usable after the ideal opening time has passed
/// (launch scope 12-26 §3, review v3 §4).
///
/// Only in the flexible `targets` mode, only when the strategy itself would skip the first target, the window is
/// confirmed idle and nothing else (pause, auto-continue) takes precedence. It compares, for the remaining work blocks
/// of today, under three intensity scenarios (2, 3, 4 hours to use up a window):
///  - open now, then keep following the plan;
///  - keep the plan (skip the missed target, leave the chance to the next feasible pre-open).
/// "Open now" is adopted only if it saves at least `minGain` minutes on average and loses at most `maxLoss` minutes in
/// any scenario (conservative candidate rule from review v3; still to be validated on independent schedules).
/// When results are close, the plan with fewer requests wins. Strict mode is never relaxed.
public enum WakeReplan {
    public static let minGain = 10.0
    public static let maxLoss = 5.0
    public static let heavyHoursScenarios = [2.0, 3.0, 4.0]

    public struct Outcome: Equatable, Sendable {
        /// The unserved refresh whose opening was missed, never a later plan occurrence.
        public var target: Date
        public var openNow: Bool
        /// Average interrupted minutes for the rest of today: (keep plan, open now).
        public var keepPlanMinutes: Double
        public var openNowMinutes: Double
        public var worstLoss: Double
    }

    /// `now` must be within today; `windowIdle` = confirmed idle by two reads.
    public static func evaluate(plan: Plan, strategy: SchedulingStrategy, now: Date, windowIdle: Bool,
                                handledTargets: [Date] = [], calendar: Calendar? = nil, sleep: SleepWindow? = nil) -> Outcome? {
        guard windowIdle, strategy.id == "targets" else { return nil }
        let cal = calendar ?? plan.calendar()
        let ctx = StrategyContext(now: now, plan: plan, calendar: cal, handledTargets: handledTargets)
        if case .anchorNow = strategy.decide(ctx) { return nil }
        // A future refresh alone is not a missed opening. Compare absolute instants across midnight.
        guard let missed = ctx.targets.first(where: { target in
            let opening = target.time.addingTimeInterval(-ctx.windowLength)
            guard opening <= now, now < target.time, !ctx.isHandled(target.time) else { return false }
            guard let sleep else { return true }
            guard let end = sleep.end else { return false }
            return sleep.start <= opening && opening <= end && end <= now
        }), let dayEnd = cal.dateInterval(of: .day, for: now)?.end else { return nil }
        let remaining = plan.blocks(from: now, to: dayEnd, calendar: cal).filter { $0.end > now }
        guard !remaining.isEmpty else { return nil }

        var keep: [Double] = [], open: [Double] = []
        for heavy in heavyHoursScenarios {
            keep.append(simulate(plan: plan, strategy: strategy, now: now, until: dayEnd, blocks: remaining, heavy: heavy,
                                 openNow: false, handled: handledTargets, cal: cal))
            open.append(simulate(plan: plan, strategy: strategy, now: now, until: dayEnd, blocks: remaining, heavy: heavy,
                                 openNow: true, handled: handledTargets, cal: cal))
        }
        let avgKeep = keep.reduce(0, +) / Double(keep.count)
        let avgOpen = open.reduce(0, +) / Double(open.count)
        let worst = zip(open, keep).map { $0 - $1 }.max() ?? 0
        let adopt = avgKeep - avgOpen >= minGain && worst <= maxLoss
        return Outcome(target: missed.time, openNow: adopt, keepPlanMinutes: avgKeep, openNowMinutes: avgOpen, worstLoss: worst)
    }

    static func simulate(plan: Plan, strategy: SchedulingStrategy, now: Date, until: Date, blocks: [BlockOccurrence],
                         heavy: Double, openNow: Bool, handled: [Date], cal: Calendar) -> Double {
        let start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.up) * 60)
        let demand = blocks.map { DemandSession(start: max($0.start, start), end: min($0.end, until), percentPerHour: 100 / heavy) }
            .filter { $0.start < $0.end }
        var scenario = Scenario(id: "wake", title: "", summary: "", calendar: cal, start: start, days: 1, plan: plan, demand: demand,
                                awake: [DateInterval(start: start.addingTimeInterval(-60), end: until.addingTimeInterval(86_400))])
        scenario.handledTargets = handled
        if openNow {
            scenario.initialAnchoredAt = start
            scenario.initialUsedPercent = scenario.rules.appRequestCost
        }
        let r = Simulator.run(scenario, strategy: strategy, options: SimulationOptions(pollMinutes: 5))
        return r.metrics.interruptedMinutes
    }
}

/// Plain-language reason for a missed or shifted target (launch scope 12-26 §3): only says "asleep" when a sleep
/// record covers it.
public enum MissExplainer {
    public static func text(missedTarget: Date?, plannedAnchor: Date?, sleptThrough: Bool, wokeAt: Date?,
                            nextChance: Date?, expectedRefresh: Date?, calendar: Calendar) -> String {
        func t(_ d: Date) -> String { hhmm(d, calendar) }
        var parts: [String] = []
        if let p = plannedAnchor {
            if sleptThrough, let w = wokeAt {
                parts.append(tr("\(t(p)) 时 Mac 在睡眠，\(t(w)) 已唤醒", "The Mac was asleep at \(t(p)); awake since \(t(w))"))
            } else {
                parts.append(tr("\(t(p)) 未能按时执行", "Could not run at \(t(p))"))
            }
        }
        if let r = expectedRefresh {
            parts.append(tr("预计 \(t(r)) 刷新", "expected refresh \(t(r))"))
        } else if let n = nextChance {
            if let m = missedTarget {
                parts.append(tr("已错过 \(t(m)) 的目标，下一次机会是 \(t(n))", "missed the \(t(m)) target; next chance at \(t(n))"))
            } else {
                parts.append(tr("下一次机会是 \(t(n))", "next chance at \(t(n))"))
            }
        }
        return parts.joined(separator: tr("。", ". "))
    }
}
