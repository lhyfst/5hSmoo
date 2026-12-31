import Foundation

/// For display, not a scheduling signal. A full week's lead at 0% is not a reset appointment.
public enum WeeklyResetEvidence: Codable, Equatable, Sendable {
    case fixed(Date), floating, unknown
}

extension QuotaReading {
    public var weeklyResetEvidence: WeeklyResetEvidence {
        guard pool == nil || pool == "codex", let w = weekly,
              w.windowMinutes == QuotaEvidence.supportedWeeklyMinutes, (0...100).contains(w.usedPercent),
              let end = w.resetsAt else { return .unknown }
        let lead = end.timeIntervalSince(readAt)
        guard lead > 0, lead <= WeeklyRecovery.period + WeeklyRecovery.jitter else { return .unknown }
        if w.usedPercent == 0, lead >= WeeklyRecovery.period - WeeklyRecovery.jitter { return .floating }
        return .fixed(end)
    }
}

/// One display marker for a transition supported by local readings, not a scheduling signal.
public struct WeeklyRecovery: Equatable, Sendable {
    public enum Evidence: Equatable, Sendable {
        case firstDetected         // first reading showing all weekly quota available again
        case inferredFromNextReset // a fixed new week end minus 168 elapsed hours, inside the observed transition
    }

    public let time: Date
    public let evidence: Evidence

    static let period = TimeInterval(QuotaEvidence.supportedWeeklyMinutes * 60)
    static let jitter: TimeInterval = 15 * 60

    struct Period {
        var start: Date
        var deadline: Date
        var recovery: Date?
        var samples: [HistorySample] = []
    }

    /// A fixed deadline anchors a period. A changed estimate alone does not prove another one began.
    /// Reuse the day chart's transitions, including zeros with floating or missing deadlines.
    static func periods(in samples: [HistorySample]) -> [Period] {
        var markers = events(in: samples)[...]
        var groups: [Period] = []
        var firstFloating: Date?
        for sample in samples {
            let reading = sample.reading
            let evidence = reading.weeklyResetEvidence
            if evidence == .floating, firstFloating == nil { firstFloating = reading.readAt }
            guard case .fixed(let end) = evidence else { continue }
            let start = min(reading.readAt, end.addingTimeInterval(-period))
            if let i = groups.indices.last, let last = groups[i].samples.last?.reading.readAt {
                // A cached reading for a retired period must not raise the next period's peak.
                if i > 0 && end <= groups[i - 1].deadline.addingTimeInterval(jitter) { continue }
                while let first = markers.first, first.time <= last { markers.removeFirst() }
                // A fixed 0% period has no positive-to-zero marker. A floating interval followed
                // by a distinct, newly anchored deadline still separates that measured 0% from the next peak.
                let floatingEnd = firstFloating.flatMap { $0 > last && start > last ? min(start, $0) : nil }
                let recovery = markers.first.flatMap { $0.time <= reading.readAt ? $0.time : nil } ?? floatingEnd
                let previous = groups[i].deadline
                let expired = previous <= reading.readAt && start >= previous.addingTimeInterval(-jitter)
                let newDeadline = end.timeIntervalSince(previous) > jitter
                if recovery != nil && !newDeadline && reading.weekly?.usedPercent == 0 {
                    // The meter can return to zero before the provider updates the old deadline.
                    continue
                }
                if newDeadline && (recovery != nil || expired) {
                    // First use can be hours after the observed zero. That idle gap is not lost coverage.
                    let boundary = min(previous, recovery ?? previous)
                    groups[i].recovery = boundary
                    groups.append(Period(start: max(start, boundary), deadline: end))
                } else {
                    groups[i].deadline = end
                }
            } else {
                groups.append(Period(start: start, deadline: end))
            }
            firstFloating = nil
            groups[groups.count - 1].samples.append(sample)
        }
        if let i = groups.indices.last, let last = groups[i].samples.last?.reading.readAt {
            groups[i].recovery = markers.first(where: { $0.time > last })?.time ?? firstFloating
        }
        return groups
    }

    /// Consume time-ordered readings for one account. A missing reset date need not hide a directly observed zero.
    static func events(in samples: [HistorySample]) -> [WeeklyRecovery] {
        let readings = samples.map(\.reading).filter { r in
            guard r.pool == nil || r.pool == "codex", let w = r.weekly,
                  w.windowMinutes == QuotaEvidence.supportedWeeklyMinutes, (0...100).contains(w.usedPercent) else { return false }
            return true // The meter can still show a full recovery when its boundary date is missing or stale.
        }
        var result: [WeeklyRecovery] = []
        var lastOldEnd: Date?, lastNewEnd: Date?
        for i in readings.indices.dropFirst() {
            let old = readings[i - 1], new = readings[i]
            guard let tag = old.accountTag, tag == new.accountTag,
                  let before = old.weekly?.usedPercent, let after = new.weekly?.usedPercent else { continue }
            let gap = new.readAt.timeIntervalSince(old.readAt)
            let fullAgain = before > 0 && after == 0
            // A full reading is still a detection after a long absence, but cannot date missed weeks.
            guard gap > 0, gap < period || fullAgain else { continue }

            let oldEnd = old.weekly?.resetsAt
            if let oldEnd, let lastOldEnd, oldEnd.timeIntervalSince(lastOldEnd) <= jitter { continue } // replay of a retired week
            var fixedEnd: Date?
            if case .fixed(let end) = new.weeklyResetEvidence {
                fixedEnd = end
            } else if fullAgain && gap < period {
                // The zero meter is evidence, its floating date is not. Consult the first subsequent anchor only.
                for later in readings.dropFirst(i + 1) {
                    guard later.accountTag == tag, later.readAt.timeIntervalSince(new.readAt) < period else { break }
                    if case .fixed(let end) = later.weeklyResetEvidence { fixedEnd = end; break }
                    if later.weekly?.usedPercent != 0 { break }
                }
            }
            // A later first use may start a fresh week; it cannot move recovery past this known-full reading.
            var marker = fullAgain ? WeeklyRecovery(time: new.readAt, evidence: .firstDetected) : nil
            if gap < period, let end = fixedEnd, oldEnd.map({ end.timeIntervalSince($0) > jitter }) ?? true {
                let start = end.addingTimeInterval(-period)
                let changedPeriod: Bool
                if case .fixed(let previousEnd) = old.weeklyResetEvidence {
                    changedPeriod = after < before || (previousEnd <= new.readAt && start >= previousEnd.addingTimeInterval(-jitter))
                } else { changedPeriod = false }
                if (fullAgain || changedPeriod), start > old.readAt, start <= new.readAt {
                    marker = WeeklyRecovery(time: start, evidence: .inferredFromNextReset)
                }
            }
            guard let marker else { continue }

            if let end = fixedEnd, let lastNewEnd, end.timeIntervalSince(lastNewEnd) <= jitter { continue }
            if let end = oldEnd { lastOldEnd = end }
            if let end = fixedEnd { lastNewEnd = end }
            result.append(marker)
        }
        return result
    }
}
