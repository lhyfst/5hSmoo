import Foundation

/// Which recommendation the user explicitly adopted. Equal times alone are not evidence of adoption.
public enum RecommendationSource: String, Codable, Sendable {
    case workTime, habitAllDay, habitWorkHours

    public static func habit(_ scope: HabitScope) -> Self { scope == .allDay ? .habitAllDay : .habitWorkHours }
}

/// A named refresh plan that repeats every day (no weekday distinction, by design).
/// `refreshTimes` are what the app aims for; `workBlocks` are optional and only drive recommendations,
/// statistics overlays and the "late but still inside a block" tolerance.
public struct RefreshProfile: Codable, Equatable, Sendable, Identifiable {
    public static let windowMinutes = 300
    public static let maxRefreshes = 4

    public var id: String
    public var name: String
    public var workBlocks: [FocusBlock] {
        didSet { if workBlocks != oldValue { recommendationSource = nil } }
    }
    public var refreshTimes: [LocalTime] {
        didSet { if refreshTimes != oldValue { recommendationSource = nil } }
    }
    /// Explicit permission to use a qualifying interrupted conversation instead of the tiny request at these openings.
    public var continueAt: [LocalTime]
    /// Presentation metadata only: never inferred from legacy times or interpreted as permission to send.
    public var recommendationSource: RecommendationSource?

    public init(id: String = UUID().uuidString, name: String, workBlocks: [FocusBlock] = [], refreshTimes: [LocalTime] = [],
                continueAt: [LocalTime] = []) {
        self.id = id
        self.name = name
        self.workBlocks = workBlocks.sorted { $0.start < $1.start }
        self.refreshTimes = refreshTimes.sorted()
        self.continueAt = []
        self.continueAt = Set(continueAt).intersection(anchorTimes).sorted()
    }

    // Intentionally ignore legacy `continueAfter`: it authorized a different action at a different time.
    enum CodingKeys: String, CodingKey { case id, name, workBlocks, refreshTimes, continueAt, recommendationSource }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  workBlocks: try c.decodeIfPresent([FocusBlock].self, forKey: .workBlocks) ?? [],
                  refreshTimes: try c.decodeIfPresent([LocalTime].self, forKey: .refreshTimes) ?? [],
                  continueAt: try c.decodeIfPresent([LocalTime].self, forKey: .continueAt) ?? [])
        recommendationSource = try c.decodeIfPresent(String.self, forKey: .recommendationSource).flatMap(RecommendationSource.init(rawValue:))
    }

    /// Keeps explicit marks only for openings that are still planned.
    public func with(workBlocks: [FocusBlock]? = nil, refreshTimes: [LocalTime]? = nil) -> RefreshProfile {
        var p = self
        p.workBlocks = (workBlocks ?? self.workBlocks).sorted { $0.start < $1.start }
        p.refreshTimes = (refreshTimes ?? self.refreshTimes).sorted()
        p.continueAt = Set(continueAt).intersection(p.anchorTimes).sorted()
        return p
    }

    public func adopting(openings: [LocalTime], from source: RecommendationSource) -> Self {
        var p = with(openingTimes: openings)
        p.recommendationSource = source
        return p
    }

    public func isUsingRecommendation(_ source: RecommendationSource, openings: [LocalTime]) -> Bool {
        recommendationSource == source && openingTimes == openings.sorted()
    }

    public var isEmpty: Bool { workBlocks.isEmpty && refreshTimes.isEmpty }

    /// The open-window time for each refresh (refresh − 5 h, wrapping to the previous evening).
    public var anchorTimes: [LocalTime] { refreshTimes.map(Self.openingTime(forRefresh:)) }

    private static func openingTime(forRefresh time: LocalTime) -> LocalTime {
        LocalTime(minuteOfDay: (time.minuteOfDay - windowMinutes + 1440) % 1440)
    }

    /// The 5-hour windows the app plans each day: opened at `refresh − 5 h`, refreshing at `refresh`.
    /// A window whose opening does not coincide with another refresh is a *pre-open* (预开窗): the app opens it
    /// on its own while the window is idle (e.g. 06:00 for an 11:00 refresh). The others are relays (接力):
    /// opened right at the previous refresh.
    public struct PlannedWindow: Equatable, Sendable {
        /// Opening minute, may be negative (the previous evening) for early-morning refreshes.
        public var openMinute: Int
        public var refreshMinute: Int
        public var isPreOpen: Bool

        public var openTime: LocalTime { LocalTime(minuteOfDay: (openMinute + 1440) % 1440) }
        public var refreshTime: LocalTime { LocalTime(minuteOfDay: refreshMinute) }
        public var opensPreviousEvening: Bool { openMinute < 0 }

        /// Pieces inside one 0…1440 day (a window opening the previous evening is split in two).
        public var segments: [(start: Int, end: Int)] {
            openMinute >= 0 ? [(openMinute, refreshMinute)] : [(0, refreshMinute), (1440 + openMinute, 1440)]
        }
    }

    public var plannedWindows: [PlannedWindow] {
        let refreshes = Set(refreshTimes.map(\.minuteOfDay))
        return refreshTimes.map { r in
            let open = r.minuteOfDay - Self.windowMinutes
            return PlannedWindow(openMinute: open, refreshMinute: r.minuteOfDay,
                                 isPreOpen: !refreshes.contains((open + 1440) % 1440))
        }
    }

    /// One day's events in chain order: pre-opens and refreshes (relay openings coincide with refreshes).
    public enum ChainEvent: Equatable, Sendable {
        case preOpen(LocalTime, previousEvening: Bool)
        case refresh(LocalTime)
    }

    public var chain: [ChainEvent] {
        var events: [(Int, ChainEvent)] = []
        for w in plannedWindows {
            if w.isPreOpen { events.append((w.openMinute, .preOpen(w.openTime, previousEvening: w.opensPreviousEvening))) }
            events.append((w.refreshMinute, .refresh(w.refreshTime)))
        }
        return events.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// A chain can cross more than one midnight in a manually entered dense plan.
    public struct ChainRefresh: Equatable, Sendable {
        public let time: LocalTime
        public let dayOffset: Int
        public var nextDay: Bool { dayOffset > 0 }
        public var displayTime: String {
            switch dayOffset {
            case 0: return time.description
            case 1: return tr("次日 \(time)", "next day \(time)")
            default: return tr("第 \(dayOffset + 1) 天 \(time)", "day \(dayOffset + 1) \(time)")
            }
        }
    }

    public struct ChainGroup: Equatable, Sendable {
        /// For a loop this is merely its earliest clock time, not a first opening.
        public let preOpen: LocalTime
        public let isCycle: Bool
        public let refreshes: [ChainRefresh]
    }

    public var chainGroups: [ChainGroup] {
        let opens = Set(anchorTimes), targets = Set(refreshTimes)
        var remaining = opens, groups: [ChainGroup] = []
        // Each opening has exactly one successor (+5 h) and at most one predecessor. Visit roots
        // first, then any closed components; a real opening is consumed at most once in either case.
        for start in opens.subtracting(targets).sorted() + opens.sorted() where remaining.contains(start) {
            var current = start, absoluteMinute = start.minuteOfDay
            var refreshes: [ChainRefresh] = []
            while remaining.remove(current) != nil {
                absoluteMinute += Self.windowMinutes
                current = LocalTime(minuteOfDay: absoluteMinute % 1440)
                refreshes.append(ChainRefresh(time: current, dayOffset: absoluteMinute / 1440))
            }
            groups.append(ChainGroup(preOpen: start, isCycle: current == start, refreshes: refreshes))
        }
        return groups.sorted { $0.preOpen < $1.preOpen }
    }

    /// Gap in minutes from each refresh to the next one, the last one wrapping to the first of the next day.
    public var gaps: [Int] {
        let m = refreshTimes.map(\.minuteOfDay)
        guard m.count > 1 else { return m.isEmpty ? [] : [1440] }
        return m.indices.map { i in i + 1 < m.count ? m[i + 1] - m[i] : 1440 - m[i] + m[0] }
    }

    /// Can a refresh be placed at `minute` without coming within 5 h of the others (ignoring `excluding`)?
    public func canPlaceRefresh(at minute: Int, excluding: Int? = nil) -> Bool {
        guard (0..<1440).contains(minute) else { return false }
        let others = refreshTimes.enumerated().filter { $0.offset != excluding }.map(\.element.minuteOfDay)
        if others.count >= Self.maxRefreshes { return false }
        return others.allSatisfy { o in
            let d = abs(o - minute)
            return min(d, 1440 - d) >= Self.windowMinutes
        }
    }

    public func validate() -> [PlanIssue] {
        var issues: [PlanIssue] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { issues.append(PlanIssue(scope: "name", message: "方案需要一个名字")) }
        for (a, b) in zip(workBlocks, workBlocks.dropFirst()) where b.start < a.end {
            issues.append(PlanIssue(scope: name, message: "工作时间 \(a) 与 \(b) 重叠"))
        }
        if refreshTimes.contains(where: { $0.minuteOfDay >= 1440 }) {
            issues.append(PlanIssue(scope: name, message: "刷新时刻应在 00:00–23:59"))
        }
        if Set(refreshTimes).count != refreshTimes.count {
            issues.append(PlanIssue(scope: name, message: "刷新时刻重复"))
        }
        // Refreshes closer than 5 h are allowed (the user's plan wins, 12-27); `notes` explains the consequence.
        return issues
    }

    /// Clock order as shown to users; `anchorTimes` keeps the legacy order corresponding to `refreshTimes`.
    public var openingTimes: [LocalTime] { anchorTimes.sorted() }
    public var windowStarts: [LocalTime] { Array(Set(anchorTimes)).sorted() }

    /// The scheduler stores window ends; the editor and CLI accept the clock time at which to open.
    public static func refreshTime(forOpening time: LocalTime) -> LocalTime {
        LocalTime(minuteOfDay: (time.minuteOfDay + windowMinutes) % 1440)
    }

    public func with(openingTimes: [LocalTime]) -> Self {
        with(refreshTimes: openingTimes.map(Self.refreshTime(forOpening:)))
    }

    public func isAppOpened(windowStartingAt t: LocalTime) -> Bool { anchorTimes.contains(t) }

    /// Gaps longer than 5 h need an idle window in between; using Codex then moves the next refresh earlier.
    public var looseGaps: [(from: LocalTime, to: LocalTime, minutes: Int)] {
        guard refreshTimes.count > 1 else { return [] }
        let all = gaps
        // The overnight rest gap is expected to be loose; only daytime gaps are worth a warning. It is the gap that
        // covers most of 00:00–06:00 (ties: the midnight wrap), so a tail refresh such as 02:00 moves it to 02:00→11:00.
        let night = all.indices.map { i -> Int in
            let a = refreshTimes[i].minuteOfDay, e = a + all[i]
            return [(0, 360), (1440, 1800)].reduce(0) { $0 + max(0, min(e, $1.1) - max(a, $1.0)) }
        }
        let rest = night.indices.max { night[$0] < night[$1] || (night[$0] == night[$1] && $0 < $1) }
        return all.enumerated().compactMap { i, g in
            guard g > Self.windowMinutes, i != rest else { return nil }
            return (refreshTimes[i], refreshTimes[(i + 1) % refreshTimes.count], g)
        }
    }

    /// The engine-level plan: the same day every day.
    public func plan(timeZoneIdentifier: String?) -> Plan {
        var plan = Plan(timeZoneIdentifier: timeZoneIdentifier)
        guard !isEmpty else { return plan }
        let day = DayPlan(blocks: workBlocks, targets: refreshTimes, explicitTargetsOnly: true)
        for d in Weekday.mondayFirst { plan.week[d.key] = day }
        return plan
    }

    /// Best-effort conversion of an older per-weekday plan (first configured day wins).
    public static func fromLegacy(_ plan: Plan, name: String = "我的方案") -> RefreshProfile? {
        guard let day = Weekday.mondayFirst.compactMap({ plan.week[$0.key] }).first(where: { !$0.isOff }) else { return nil }
        return RefreshProfile(id: "legacy", name: name, workBlocks: day.blocks, refreshTimes: day.targets)
    }
}

extension AppConfig {
    public var activeProfile: RefreshProfile? {
        let all = effectiveProfiles
        return all.first { $0.id == activeProfileID } ?? all.first
    }

    /// Profiles to show: stored ones, or one migrated from an older per-weekday plan.
    public var effectiveProfiles: [RefreshProfile] {
        if !profiles.isEmpty { return profiles }
        return RefreshProfile.fromLegacy(plan).map { [$0] } ?? []
    }

    /// One-time move from the old per-weekday plan to a stored profile applied every day. Returns true if it changed.
    public mutating func migrateToProfilesIfNeeded() -> Bool {
        guard profiles.isEmpty, let legacy = RefreshProfile.fromLegacy(plan) else { return false }
        profiles = [legacy]
        activeProfileID = legacy.id
        syncPlanFromActiveProfile()
        return true
    }

    /// Stores the migrated legacy profile (if any) and makes sure an active profile is set.
    mutating func materializeProfiles() {
        if profiles.isEmpty { profiles = effectiveProfiles }
        if activeProfileID == nil || !profiles.contains(where: { $0.id == activeProfileID }) { activeProfileID = profiles.first?.id }
    }

    /// Adds or replaces a profile; if it is (or becomes) the active one, the engine plan follows.
    public mutating func upsertProfile(_ profile: RefreshProfile, activate: Bool = false) {
        materializeProfiles()
        let profile = profile.with() // prune marks for removed openings even when a caller edited the arrays directly
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        if activate || activeProfileID == nil { activeProfileID = profile.id }
        syncPlanFromActiveProfile()
    }

    public mutating func activateProfile(id: String) {
        materializeProfiles()
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        syncPlanFromActiveProfile()
    }

    public mutating func removeProfile(id: String) {
        materializeProfiles()
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles.first?.id }
        syncPlanFromActiveProfile()
    }

    public enum ProfileEditOutcome: Equatable {
        case applied
        /// The editor's plan was switched or deleted; never edit an inactive plan or recreate a deleted one.
        case inactive
        /// The stored profile no longer matches the editor's starting point; nothing was changed.
        case conflict(RefreshProfile)
    }

    /// The editor only owns the active plan's schedule and continuation marks; never replace the stored name.
    public mutating func applyProfileEdit(base: RefreshProfile, edited: RefreshProfile) -> ProfileEditOutcome {
        guard var current = activeProfile, current.id == base.id, edited.id == base.id else { return .inactive }
        if current.workBlocks != base.workBlocks || current.refreshTimes != base.refreshTimes
            || current.continueAt != base.continueAt || current.recommendationSource != base.recommendationSource { return .conflict(current) }
        current.workBlocks = edited.workBlocks
        current.refreshTimes = edited.refreshTimes
        current.continueAt = edited.with().continueAt
        current.recommendationSource = edited.recommendationSource
        upsertProfile(current, activate: activeProfile?.id == current.id)
        return .applied
    }

    /// Profile names must be unique (switching by name would otherwise pick an arbitrary one).
    public var profileIssues: [PlanIssue] {
        var seen = Set<String>()
        var issues: [PlanIssue] = []
        for p in profiles {
            let key = p.name.trimmingCharacters(in: .whitespaces)
            if !seen.insert(key).inserted { issues.append(PlanIssue(scope: key, message: "已有名为「\(key)」的方案")) }
        }
        return issues + profiles.flatMap { $0.validate() }
    }

    public mutating func syncPlanFromActiveProfile() {
        guard let p = activeProfile else { return }
        plan = p.plan(timeZoneIdentifier: plan.timeZoneIdentifier)
    }
}

extension FocusBlock {
    /// Overlapping blocks are merged; touching ones stay separate; blocks shorter than 30 minutes are dropped.
    public static func mergeOverlapping(_ blocks: [FocusBlock]) -> [FocusBlock] {
        var out: [FocusBlock] = []
        for b in blocks.sorted(by: { $0.start < $1.start }) where b.lengthMinutes >= 30 {
            if let last = out.last, b.start < last.end {
                out[out.count - 1] = FocusBlock(start: last.start, end: max(last.end, b.end))
            } else {
                out.append(b)
            }
        }
        return out
    }
}

/// A consequence of the user's own plan, told quietly (12-27: inform, never block; the user may mean it).
public struct PlanNote: Codable, Equatable, Sendable {
    /// Stable code: `spacing.tight`, `refresh.many`, `gap.idle`, `continue.off`.
    public var code: String
    public var message: String
}

extension RefreshProfile {
    /// The refresh that makes the app open the window starting at `t` (that window ends at `t + 5 h`).
    public func refreshOpening(windowStartingAt t: LocalTime) -> LocalTime { Self.refreshTime(forOpening: t) }

    /// Describe conflicts using the same opening times the user can click, not their derived ends.
    public func notes(autoContinueOn: Bool) -> [PlanNote] {
        var out: [PlanNote] = []
        let starts = openingTimes
        if starts.count > 1 {
            for (a, b) in zip(starts, starts.dropFirst() + starts.prefix(1)) where (b.minuteOfDay - a.minuteOfDay + 1440) % 1440 < Self.windowMinutes {
                out.append(PlanNote(code: "spacing.tight", message: tr(
                    "\(a) 和 \(b) 开窗相隔不到 5 小时；前一窗仍在用时，后一次会跳过。",
                    "The \(a) and \(b) openings are less than five hours apart. If the earlier window is still active, the later opening is skipped.")))
            }
        }
        if starts.count > Self.maxRefreshes {
            out.append(PlanNote(code: "refresh.many", message: tr(
                "每天计划开窗 \(starts.count) 次，部分时点可能落在已有窗口内。",
                "There are \(starts.count) openings per day; some may fall within an existing window.")))
        }
        for g in looseGaps {
            let next = Self.openingTime(forRefresh: g.to)
            out.append(PlanNote(code: "gap.idle", message: tr(
                "在 \(g.from)–\(next) 使用 Codex 可能自行开启窗口，影响 \(next) 的开窗。",
                "Using Codex between \(g.from) and \(next) may start a window before your \(next) opening.")))
        }
        if !continueAt.isEmpty && !autoContinueOn {
            out.append(PlanNote(code: "continue.off", message: tr(
                "已标记开窗时继续，但设置里的自动继续未开启；届时只按原计划开窗",
                "Some openings are marked to continue, but auto-continue is off in Settings; only the normal opening is planned")))
        }
        return out
    }

    /// The optional "tail window" (launch discussion 12-27): one more refresh 5 h after the last refresh of the day,
    /// so the window after the last target is opened by the app too (a predictable night-time recovery, e.g. for
    /// auto-continue). Nil when it would not fit (5-hour spacing, max refreshes) or already exists.
    public var tailRefreshCandidate: LocalTime? {
        guard let last = refreshTimes.max(), refreshTimes.count < Self.maxRefreshes else { return nil }
        let m = (last.minuteOfDay + Self.windowMinutes) % 1440
        guard !refreshTimes.contains(where: { $0.minuteOfDay == m }), canPlaceRefresh(at: m) else { return nil }
        return LocalTime(minuteOfDay: m)
    }
}
