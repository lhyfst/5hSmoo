import Foundation

extension RefreshProfile {
    public static func standardDay(id: String = UUID().uuidString, name: String) -> Self {
        RefreshProfile(id: id, name: name,
                       workBlocks: [FocusBlock(start: LocalTime(8), end: LocalTime(12)),
                                    FocusBlock(start: LocalTime(13), end: LocalTime(18)),
                                    FocusBlock(start: LocalTime(18), end: LocalTime(23))])
            .with(openingTimes: [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)])
    }

    /// Only the unmodified, explicitly selected built-in template is eligible. A personal plan with identical
    /// times, a renamed copy, or one with continuation marks is still the user's plan.
    fileprivate var isOriginalStandardDay: Bool {
        id == AppConfig.standardDayID && ["默认方案", "Default plan"].contains(name) && continueAt.isEmpty
            && refreshTimes == [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)]
            && workBlocks == [FocusBlock(start: LocalTime(9), end: LocalTime(12)), FocusBlock(start: LocalTime(13), end: LocalTime(18))]
    }
}

extension AppConfig {
    public static let standardDayID = "standard-day"

    mutating func upgradeOriginalStandardDayIfNeeded() {
        guard let i = profiles.firstIndex(where: { $0.isOriginalStandardDay }) else { return }
        profiles[i] = .standardDay(id: Self.standardDayID, name: profiles[i].name)
        syncPlanFromActiveProfile()
    }

    /// A bundled template, not a stored or active plan. Selecting it creates an editable local copy.
    public var standardDayTemplate: RefreshProfile? {
        let saved = effectiveProfiles
        guard !saved.contains(where: { $0.id == Self.standardDayID }) else { return nil }
        let base = tr("默认方案", "Default plan")
        let names = Set(saved.map(\.name))
        var name = base, suffix = 2
        while names.contains(name) { name = "\(base) (\(suffix))"; suffix += 1 }
        return RefreshProfile.standardDay(id: Self.standardDayID, name: name)
    }

    public var selectableProfiles: [RefreshProfile] {
        effectiveProfiles + (standardDayTemplate.map { [$0] } ?? [])
    }

    @discardableResult
    public mutating func selectProfileOrTemplate(id: String) -> Bool {
        if id == Self.standardDayID, let template = standardDayTemplate {
            upsertProfile(template, activate: true)
        } else if effectiveProfiles.contains(where: { $0.id == id }) {
            activateProfile(id: id)
        } else { return false }
        return true
    }
}

/// The two legacy schedules compute their refresh targets from work-block midpoints.
public enum PlanPreset: String, CaseIterable, Sendable {
    case early
    case late

    public var title: String {
        switch self {
        case .early: return "早一些：08–12、13–17、18–22"
        case .late: return "晚一些：10–13、14–19、20–24"
        }
    }

    /// Where the refreshes land (block midpoints), for the one-line explanation.
    public var refreshSummary: String {
        switch self {
        case .early: return "约 10:00、15:00、20:00 刷新"
        case .late: return "约 11:30、16:30、22:00 刷新"
        }
    }

    public var blocks: [FocusBlock] {
        let spans: [String]
        switch self {
        case .early: spans = ["08:00-12:00", "13:00-17:00", "18:00-22:00"]
        case .late: spans = ["10:00-13:00", "14:00-19:00", "20:00-24:00"]
        }
        return spans.compactMap(FocusBlock.init(parsing:))
    }

    /// Weekdays always; weekends optional. Keeps the time zone of `base` (nil = follow the Mac).
    public func plan(includeWeekends: Bool, base: Plan = Plan()) -> Plan {
        var plan = base
        plan.week = [:]
        plan.exceptions = [:]
        let days: [Weekday] = includeWeekends ? Weekday.mondayFirst : [.monday, .tuesday, .wednesday, .thursday, .friday]
        for d in days { plan.week[d.key] = DayPlan(blocks: blocks) }
        return plan
    }
}
