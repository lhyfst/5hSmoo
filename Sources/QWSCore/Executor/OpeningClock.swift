import Foundation

/// The tray ticks once a second while it owns the scheduling lease. Only an observed
/// boundary may pin the executor to an occurrence; a recheck never implies permission to send.
public struct OpeningClock {
    public enum Check: Equatable, Sendable {
        case observed(Date)
        case recheck

        public var expectedTarget: Date? {
            if case .observed(let target) = self { return target }
            return nil
        }
    }

    private var last: Date?
    private var generation: Int?
    private var lastCheck = Date.distantPast
    private var nextCheck = Date.distantPast
    private var pending: Date?
    public init() {}

    /// A read can bring the next check forward, but a floating or expired reset cannot
    /// keep firing. On a failed read retry the existing quota source, never a network probe.
    public static func recheckAfterRead(_ reading: QuotaReading?, at now: Date) -> Date? {
        guard let reading else { return now.addingTimeInterval(30) }
        let window = WindowClassifier.classify(latest: reading)
        let short = window.phase == .active ? window.resetsAt : nil
        return [short, reading.weekly?.resetsAt].compactMap { $0 }.filter { $0 > reading.readAt }.min()
    }

    /// Consult the same strategy before polling and again with the live account's ledger.
    /// In particular the strategy's 30-second lead is not permission to start a timer early.
    public static func recheckDue(at now: Date, config: AppConfig, handledTargets: [Date] = []) -> Bool {
        guard config.opening.configured, let strategy = config.effectiveStrategy else { return false }
        if config.opening.mode == .automatic { return true }
        guard config.opening.missed == .delay else { return false }
        let context = StrategyContext(now: now, plan: config.plan, handledTargets: handledTargets)
        guard case .anchorNow(let reason) = strategy.decide(context), let target = reason.target,
              target.addingTimeInterval(-context.windowLength) <= now,
              context.targets.contains(where: { $0.explicit && $0.time == target }) else { return false }
        return true
    }

    public mutating func check(at now: Date, config: AppConfig, busy: Bool = false, recheckAt: Date? = nil) -> Check? {
        let gap = last.map { now.timeIntervalSince($0) } ?? 0
        if generation != config.revision || gap > 10 || gap < 0 { nextCheck = now; pending = nil }
        // An observation can finish after another check already serviced the same reset.
        if let recheckAt, recheckAt > lastCheck { nextCheck = min(nextCheck, recheckAt) }
        // An in-flight recheck must not consume a minute boundary. Keep only the newest
        // occurrence, and only while continuous observation and the original grace hold.
        pending = tick(at: now, revision: config.revision, config: config) ?? pending
        if busy {
            if !config.opening.configured { pending = nil } // Legacy workers never queued an opening.
            return nil
        }
        guard pending != nil || now >= nextCheck else { return nil }
        lastCheck = now
        nextCheck = now.addingTimeInterval(600)
        if let target = pending {
            pending = nil
            let opening = target.addingTimeInterval(-TimeInterval(RefreshProfile.windowMinutes * 60))
            if now.timeIntervalSince(opening) <= TargetTimesStrategy.onTimeGrace { return .observed(target) }
        }
        return Self.recheckDue(at: now, config: config) ? .recheck : nil
    }

    /// Never infer a boundary after launch, sleep, a clock jump or a settings change.
    public mutating func tick(at now: Date, revision: Int?, config: AppConfig) -> Date? {
        defer { last = now; generation = revision }
        guard config.opening.mode == .scheduled, let revision, revision == generation, let last,
              now > last, now.timeIntervalSince(last) <= 10, let profile = config.activeProfile else { return nil }
        let cal = config.plan.calendar()
        guard let opening = cal.dateInterval(of: .minute, for: now)?.start, last < opening else { return nil }
        let local = LocalTime(minuteOfDay: cal.component(.hour, from: opening) * 60 + cal.component(.minute, from: opening))
        guard profile.openingTimes.contains(local), profile.isAppOpened(windowStartingAt: local) else { return nil }
        let target = opening.addingTimeInterval(TimeInterval(RefreshProfile.windowMinutes * 60))
        // An exception or DST transition can change the target the shared strategy would use. Never substitute another opening.
        return config.plan.targets(from: target, to: target.addingTimeInterval(1), calendar: cal).contains { $0.explicit && $0.time == target } ? target : nil
    }
}
