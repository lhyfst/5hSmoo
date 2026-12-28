import Foundation

/// One sanitized reading kept in the local history file. Contains only numbers, timestamps and
/// the opaque account tag — never conversation content, project paths or e-mail addresses.
public struct HistorySample: Codable, Equatable, Sendable {
    public var reading: QuotaReading
    /// Which strategy was selected when this reading was taken (nil = observe only).
    public var strategy: String?
    public var paused: Bool
    /// Work time of the profile in effect when this reading was taken. Lets statistics judge past refreshes
    /// against the plan of that day instead of today's (review 12-26). nil in samples written before 12-26.
    public var workBlocks: [FocusBlock]?

    public init(reading: QuotaReading, strategy: String?, paused: Bool, workBlocks: [FocusBlock]? = nil) {
        self.reading = reading
        self.strategy = strategy
        self.paused = paused
        self.workBlocks = workBlocks
    }
}

/// Refresh instants the provider reports a second or two apart for the same window (15:06:18 / 15:06:19)
/// are one refresh. Shared by the statistics and the day chart so both count windows the same way.
public struct ResetClusters: Sendable {
    public static let tolerance: TimeInterval = 90
    private var representatives: [Date] = []

    public init() {}

    /// The first-seen instant within `tolerance` of `date`, or `date` itself (which becomes a new representative).
    public mutating func canonical(_ date: Date) -> Date {
        if let r = representatives.last(where: { abs($0.timeIntervalSince(date)) <= Self.tolerance }) { return r }
        representatives.append(date)
        return date
    }

    /// Looks up without adding.
    public func existing(_ date: Date) -> Date? {
        representatives.last { abs($0.timeIntervalSince(date)) <= Self.tolerance }
    }
}
