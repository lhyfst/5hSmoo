import Foundation
import QWSCore

/// Only the opening page's editable fields. In particular the master switch is never part of a draft.
struct OpeningDraft: Equatable {
    var settings: OpeningSettings
    var continuation: Bool
    var hours: Int
    var profiles: [RefreshProfile]
    var activeID: String?
    var creating = false

    init(_ config: AppConfig) {
        settings = config.opening
        continuation = config.automation.autoContinue
        if !continuation { settings.allowDelayedContinuation = false }
        hours = config.automation.autoContinueHours
        profiles = config.effectiveProfiles
        activeID = config.activeProfile?.id
        if config.needsOnboarding && !settings.configured && config.strategy == nil && !config.automation.backgroundRequests {
            settings.mode = .automatic
            continuation = false
        }
    }

    var profile: RefreshProfile? {
        get { profiles.first { $0.id == activeID } }
        set {
            guard let newValue, let i = profiles.firstIndex(where: { $0.id == newValue.id }), newValue.id == activeID else { return }
            profiles[i] = newValue
        }
    }

    var choices: [RefreshProfile] {
        var catalog = AppConfig()
        catalog.profiles = profiles
        return catalog.selectableProfiles
    }

    mutating func select(_ p: RefreshProfile) {
        if !profiles.contains(where: { $0.id == p.id }) { profiles.append(p) }
        activeID = p.id
    }

    mutating func changeMode(_ mode: OpeningMode, saved: OpeningDraft) {
        guard mode != settings.mode else { return }
        settings.mode = mode
        // Never transfer an existing grant to another kind of opening.
        continuation = mode == saved.settings.mode && saved.continuation
        settings.allowDelayedContinuation = mode == saved.settings.mode && saved.settings.allowDelayedContinuation
        if mode == .scheduled, profile == nil, let standard = choices.first { select(standard) }
        if mode == .automatic, saved.profiles.isEmpty, profiles == saved.choices {
            profiles = []; activeID = nil // simply previewing the standard template must not install it
        }
    }

    func nameIssue(_ name: String, excluding id: String?) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return tr("请填写方案名称。", "Enter a plan name.") }
        if trimmed.rangeOfCharacter(from: .controlCharacters) != nil {
            return tr("名称不能含控制字符。", "Remove control characters from the name.")
        }
        if profiles.contains(where: { $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            return tr("已有同名方案，请换个名称。", "That plan name is already in use. Choose another.")
        }
        return nil
    }

    var issue: String? {
        if continuation && !(1...72).contains(hours) { return tr("请输入 1–72 小时。", "Enter 1–72 hours.") }
        if continuation && settings.mode == .automatic && settings.restricted && !settings.validRange {
            return tr("请选择不同的起止时间。", "Choose different start and end times.")
        }
        if let p = profile { return nameIssue(p.name, excluding: p.id) }
        return nil
    }

    func requiresConfirmation(from saved: OpeningDraft) -> Bool {
        if settings.mode != saved.settings.mode { return true }
        guard continuation else { return false }
        if !saved.continuation || hours > saved.hours { return true }
        let old = saved.settings
        if settings.mode == .automatic {
            return old.restricted && (!settings.restricted || settings.start != old.start || settings.end != old.end)
        }
        if settings.allowDelayedContinuation && settings.missed == .delay && (!old.allowDelayedContinuation || old.missed == .skip) { return true }
        if settings.everyScheduled && !old.everyScheduled { return true }
        let before = old.everyScheduled ? saved.profile?.openingTimes : saved.profile?.continueAt
        let after = settings.everyScheduled ? profile?.openingTimes : profile?.continueAt
        return !Set(after ?? []).isSubset(of: before ?? [])
    }

    var scope: String {
        guard continuation else { return tr("自动续跑关闭", "Auto-resume off") }
        if settings.mode == .automatic {
            return settings.restricted ? tr("仅在 \(settings.start)–\(settings.end) 开窗时续跑", "Resume at openings between \(settings.start) and \(settings.end)")
                : tr("全天开窗时均可续跑", "Resume at openings all day")
        }
        let times = settings.everyScheduled ? tr("每次开窗", "Every opening") : tr("指定开窗点", "Selected openings")
        return times + (settings.missed == .delay && settings.allowDelayedContinuation
            ? tr("（包括延迟开窗）", " (including delayed openings)") : tr("（仅准时开窗）", " (on time only)"))
    }
}

extension OpeningMode {
    var displayName: String {
        self == .automatic ? tr("自动开窗", "Automatic") : tr("定时开窗", "Scheduled")
    }
}
