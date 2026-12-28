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
