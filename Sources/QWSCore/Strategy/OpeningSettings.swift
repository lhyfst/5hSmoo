import Foundation

public enum OpeningMode: String, Codable, Sendable { case scheduled, automatic }
public enum MissedOpening: String, Codable, Sendable { case delay, skip }

/// The mode and its options do not replace a saved timeline or grant permission to send.
public struct OpeningSettings: Codable, Equatable, Sendable {
    public var mode: OpeningMode = .scheduled
    public var missed: MissedOpening = .delay
    public var restricted = false
    public var start = LocalTime(22)
    public var end = LocalTime(6)
    public var everyScheduled = false
    public var allowDelayedContinuation = false
    /// A legacy Windows installation must not begin catching up simply because the app was updated.
    public var configured = false

    public init() {}

    public var validRange: Bool { start < LocalTime(24) && end < LocalTime(24) && start != end }

    public func allowsAutomaticContinuation(at date: Date, calendar: Calendar = .current) -> Bool {
        guard mode == .automatic, configured else { return false }
        guard restricted else { return true }
        guard validRange else { return false }
        let time = LocalTime(calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        return start < end ? start <= time && time < end : time >= start || time < end
    }

    var issues: [PlanIssue] {
        if !configured && self != OpeningSettings() {
            return [PlanIssue(scope: "opening", message: tr("请确认开窗方式", "Confirm the opening mode"))]
        }
        guard restricted && !validRange else { return [] }
        return [PlanIssue(scope: "opening", message: tr("续跑起止时间须在 00:00–23:59 之间且不能相同", "Choose two different times between 00:00 and 23:59"))]
    }
}

extension AppConfig {
    /// Called inside a revision-checked save, after the user has confirmed the requested scope.
    public mutating func applyOpening(_ settings: OpeningSettings, continuation: Bool, at now: Date) {
        var next = settings
        next.configured = true
        // An invalid, hidden editor value must not trap the user in a different mode.
        if !next.validRange && (!continuation || next.mode == .scheduled || !next.restricted) {
            let previous = opening.validRange ? opening : OpeningSettings()
            next.start = previous.start
            next.end = previous.end
        }
        // An earlier scheduler must not silently run the saved timeline instead of the new mode.
        schemaVersion = Self.currentSchema
        if !continuation {
            automation.autoContinueSince = nil
        } else if !automation.autoContinue || automation.autoContinueSince == nil || opening.mode != next.mode
                    || (next.mode == .scheduled && (opening.everyScheduled != next.everyScheduled
                        || opening.allowDelayedContinuation != next.allowDelayedContinuation || opening.missed != next.missed))
                    || (next.mode == .automatic && (opening.restricted != next.restricted
                        || (next.restricted && (opening.start != next.start || opening.end != next.end)))) {
            // ConfigStore persists ISO timestamps at whole-second resolution. Never round a grant backward.
            automation.autoContinueSince = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.up))
        }
        automation.autoContinue = continuation
        opening = next
        if strategy?.id != "targets" { strategy = StrategySelection(id: "targets") }
    }

    /// Keep the legacy CLI strategy gate: `strategy clear` still means observation only.
    public var effectiveStrategy: SchedulingStrategy? {
        guard let strategy, let base = try? StrategyRegistry.make(strategy.id, strategy.parameters) else { return nil }
        guard opening.configured && StrategyRegistry.backgroundIDs.contains(strategy.id) else { return base }
        if opening.mode == .automatic { return AutomaticOpeningStrategy() }
        if opening.missed == .skip { return SkipMissedStrategy() }
        if var targets = base as? TargetTimesStrategy {
            targets.boundedDelay = true
            return targets
        }
        return base
    }
}

struct AutomaticOpeningStrategy: SchedulingStrategy {
    let id = "automatic"
    func decide(_ ctx: StrategyContext) -> Decision {
        guard ctx.requiredTarget == nil, ctx.windowLength == 5 * 3600 else {
            return .hold(Reason("automatic.not_applicable", tr("开窗条件已变化", "Opening conditions changed")), recheckAt: nil)
        }
        return .anchorNow(Reason("automatic.open", tr("窗口空闲，自动开窗", "Window idle; opening automatically")))
    }
}

/// An observed boundary buys time to finish verification, not a grace period for late starts.
struct SkipMissedStrategy: SchedulingStrategy {
    let id = "targets-skip"
    func decide(_ ctx: StrategyContext) -> Decision {
        for target in ctx.targets where target.explicit && !ctx.isHandled(target.time) {
            let opening = target.time.addingTimeInterval(-ctx.windowLength)
            if opening > ctx.now {
                return .anchorLater(opening, Reason("targets.anchor_for_target",
                    tr("下次开窗 \(hhmm(opening, ctx.calendar))", "Next opening at \(hhmm(opening, ctx.calendar))"), target: target.time))
            }
            if ctx.requiredTarget == target.time && ctx.now.timeIntervalSince(opening) <= TargetTimesStrategy.onTimeGrace {
                return .anchorNow(Reason("targets.anchor_on_time", tr("按计划开窗", "Opening as planned"), target: target.time))
            }
        }
        return .hold(Reason("targets.none_reachable", tr("等待下次开窗", "Waiting for the next opening")), recheckAt: nil)
    }
}
