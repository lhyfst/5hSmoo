import XCTest
import QWSCore
@testable import QWSApp

final class AppModelSettingsTests: XCTestCase {
    /// A real file shared by two writers. Do not start the scheduler or request a live reading.
    private func makeStore(invalidBackup: Bool = false) throws -> ConfigStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-settings-\(UUID().uuidString)")
        let store = ConfigStore(directory: dir)
        var config = try store.update(by: "fixture") {
            $0.automation = AutomationConsent(backgroundRequests: true, ruleVersion: AutomationConsent.currentRuleVersion)
            $0.automation.autoContinue = true
            $0.automation.autoContinueSince = Date(timeIntervalSince1970: 100)
            $0.strategy = StrategySelection(id: "targets")
            $0.upsertProfile(RefreshProfile(id: "a", name: "A", refreshTimes: [LocalTime(1), LocalTime(10)],
                                            continueAt: [LocalTime(20)]), activate: true)
            $0.upsertProfile(RefreshProfile(id: "b", name: "B", refreshTimes: [LocalTime(15)]))
        }
        if invalidBackup {
            config.profiles[1].name = "A"
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(config).write(to: store.configURL, options: .atomic)
        }
        return store
    }

    @MainActor func testBlankDraftAndDuplicateAreNotAppliedUntilSave() throws {
        let store = try makeStore()
        let original = try store.load()
        let bytes = try Data(contentsOf: store.configURL)
        let model = AppModel(store: store)
        for base in [nil, original.activeProfile] {
            model.newProfile(copying: base)
            let draft = try XCTUnwrap(model.draft.profile)
            XCTAssertEqual(draft.isEmpty, base == nil)
            XCTAssertEqual(draft.continueAt, base?.continueAt ?? [])
            XCTAssertNotEqual(draft.id, original.activeProfileID)
            XCTAssertEqual(model.activeProfile, original.activeProfile)
            XCTAssertFalse(model.needsOnboarding)
            model.revertDraft()
            XCTAssertFalse(model.draft.creating)
            XCTAssertFalse(model.saveDraft(), "a cancelled draft is not a pending save")
            XCTAssertEqual(try Data(contentsOf: store.configURL), bytes)
        }
    }

    @MainActor func testNamedPlanSurvivesRestartAndLeavesPermissionsAlone() throws {
        let store = try makeStore()
        let original = try store.update(by: "fixture") { c in
            c.profiles[0].name = tr("我的方案", "My plan")
            c.upsertProfile(RefreshProfile(name: tr("方案 2", "Plan 2")), activate: true)
        }
        let model = AppModel(store: store)
        XCTAssertFalse(model.needsOnboarding)
        XCTAssertTrue(model.automationSwitch)
        model.newProfile(copying: nil)
        var draft = try XCTUnwrap(model.draft.profile).with(openingTimes: [LocalTime(20)])
        XCTAssertNil(model.draft.issue)
        draft.continueAt = [LocalTime(20)]
        for invalid in ["  ", "  B  ", "A\tB"] {
            draft.name = invalid
            model.draft.profile = draft
            XCTAssertFalse(model.saveDraft())
            XCTAssertEqual(try store.load(), original)
            XCTAssertNotNil(model.draft.profile)
        }
        draft.name = "  Evening  "
        model.draft.profile = draft
        XCTAssertTrue(model.saveDraft(confirmed: true))
        XCTAssertFalse(model.draft.creating)
        let saved = try store.load()
        XCTAssertEqual(saved.profiles.dropLast().map(\.id), original.profiles.map(\.id))
        XCTAssertEqual(saved.activeProfile?.name, "Evening")
        XCTAssertEqual(saved.activeProfile?.continueAt, [LocalTime(20)])
        XCTAssertEqual(saved.automation, original.automation)
        XCTAssertEqual(saved.revision, original.revision + 1)
        XCTAssertTrue(store.loadAnchorLedger().attempts.isEmpty)
        let restarted = AppModel(store: store)
        XCTAssertFalse(restarted.needsOnboarding)
        restarted.selectProfile(id: "a")
        XCTAssertEqual(restarted.activeProfile?.name, "Evening")
        XCTAssertTrue(restarted.saveDraft(confirmed: true))
        XCTAssertEqual(restarted.activeProfile?.id, "a")
    }

    @MainActor func testDraftConflictDoesNotOverwriteAnExternalPlan() throws {
        let store = try makeStore()
        let model = AppModel(store: store)
        model.newProfile(copying: nil)
        let draft = try XCTUnwrap(model.draft.profile)
        let external = try store.update(by: "cli") { $0.upsertProfile(.standardDay(name: draft.name), activate: true) }
        XCTAssertFalse(model.saveDraft(confirmed: true))
        XCTAssertEqual(try store.load(), external)
        XCTAssertNotNil(model.draft.profile)
        model.revertDraft()
        XCTAssertEqual(model.activeProfile?.id, external.activeProfileID)
    }

    @MainActor func testFirstRunDefaultsToAutomaticButDoesNotEnableWithoutConsent() throws {
        for enabled in [false, true] {
            let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-setup-\(UUID())"))
            let model = AppModel(store: store)
            XCTAssertTrue(model.needsOnboarding)
            XCTAssertFalse(model.automationSwitch)
            XCTAssertEqual(model.draft.settings.mode, .automatic)
            XCTAssertFalse(model.draft.continuation)
            XCTAssertEqual(model.draft.settings.start, LocalTime(22))
            XCTAssertEqual(model.draft.settings.end, LocalTime(6))
            XCTAssertFalse(model.hasChanges)
            XCTAssertTrue(model.saveDraft(enable: enabled))
            let restarted = AppModel(store: store)
            XCTAssertFalse(restarted.needsOnboarding)
            XCTAssertNil(restarted.activeProfile)
            XCTAssertEqual(restarted.draft.settings.mode, .automatic)
            XCTAssertEqual(restarted.automationSwitch, enabled)
            XCTAssertFalse(restarted.draft.continuation)
            XCTAssertTrue(store.loadAnchorLedger().attempts.isEmpty)
        }
    }

    @MainActor func testModeSwitchCannotTransferExistingResumeOrEraseSchedule() throws {
        let store = try makeStore(), original = try store.load()
        let model = AppModel(store: store)
        XCTAssertEqual(model.draft.settings.mode, .scheduled)
        XCTAssertTrue(model.draft.continuation)
        XCTAssertFalse(model.draft.settings.everyScheduled)
        XCTAssertFalse(model.draft.settings.allowDelayedContinuation)
        model.changeMode(.automatic)
        XCTAssertFalse(model.draft.continuation)
        XCTAssertTrue(model.needsConfirmation)
        XCTAssertFalse(model.saveDraft())
        XCTAssertEqual(try store.load(), original)
        model.setContinuation(true)
        model.draft.settings.restricted = true
        model.draft.hours = 18
        XCTAssertFalse(model.saveDraft())
        XCTAssertTrue(model.saveDraft(confirmed: true))
        let saved = try store.load()
        XCTAssertEqual(saved.opening.mode, .automatic)
        XCTAssertEqual(saved.profiles, original.profiles)
        XCTAssertEqual(saved.plan, original.plan)
        XCTAssertEqual(saved.automation.autoContinueHours, 18)
        XCTAssertNotEqual(saved.automation.autoContinueSince, original.automation.autoContinueSince)
        XCTAssertNotNil(model.savedAt)
        XCTAssertFalse(model.hasChanges)
        model.draft.settings.restricted = false
        XCTAssertTrue(model.needsConfirmation)
        model.revertDraft()
        model.changeMode(.scheduled)
        XCTAssertFalse(model.draft.continuation)
        XCTAssertTrue(model.saveDraft(confirmed: true))
        XCTAssertFalse(try store.load().automation.autoContinue)
        XCTAssertEqual(model.activeProfile?.continueAt, [LocalTime(20)])
    }

    @MainActor func testEveryOpeningAndDelayRequireSeparateApprovalAndPreserveMarks() throws {
        let store = try makeStore(), model = AppModel(store: store)
        model.draft.settings.everyScheduled = true
        XCTAssertFalse(model.saveDraft())
        XCTAssertTrue(model.saveDraft(confirmed: true))
        XCTAssertEqual(try store.load().activeProfile?.continueAt, [LocalTime(20)])
        XCTAssertFalse(try store.load().opening.allowDelayedContinuation)
        model.draft.settings.allowDelayedContinuation = true
        XCTAssertFalse(model.saveDraft())
        XCTAssertTrue(model.saveDraft(confirmed: true))
        model.draft.settings.everyScheduled = false
        XCTAssertTrue(model.saveDraft())
        XCTAssertEqual(model.draft.profile?.continueAt, [LocalTime(20)])
        model.draft.settings.missed = .skip
        XCTAssertTrue(model.saveDraft())
        model.draft.settings.missed = .delay
        XCTAssertTrue(model.needsConfirmation)
    }

    @MainActor func testImmediateOffWinsOverDraftAndRevert() throws {
        let store = try makeStore(), model = AppModel(store: store)
        model.draft.profile?.name = "Pending"
        model.draft.settings.everyScheduled = true
        model.setAutomationSwitch(false)
        model.setContinuation(false)
        let disabled = try store.load()
        XCTAssertFalse(disabled.automation.backgroundRequests)
        XCTAssertFalse(disabled.automation.autoContinue)
        XCTAssertFalse(model.draft.continuation)
        XCTAssertTrue(model.hasChanges)
        XCTAssertEqual(disabled.activeProfile?.name, "A")
        XCTAssertTrue(model.saveDraft())
        XCTAssertEqual(try store.load().activeProfile?.name, "Pending")
        XCTAssertFalse(try store.load().automation.backgroundRequests)
        XCTAssertFalse(try store.load().automation.autoContinue)
        model.setContinuation(true)
        XCTAssertTrue(model.needsConfirmation)
        model.revertDraft()
        XCTAssertFalse(model.draft.continuation)
        XCTAssertFalse(model.automationSwitch)
    }

    @MainActor func testHiddenInvalidTimesDoNotTrapTheEditor() throws {
        for disable in [true, false] {
            let store = try makeStore(), model = AppModel(store: store)
            model.changeMode(.automatic)
            model.setContinuation(true)
            model.draft.settings.restricted = true
            model.draft.settings.end = model.draft.settings.start
            XCTAssertFalse(model.saveDraft(confirmed: true))
            XCTAssertNotNil(model.draft.issue)
            if disable { model.setContinuation(false) } else { model.changeMode(.scheduled) }
            XCTAssertNil(model.draft.issue)
            XCTAssertTrue(model.saveDraft(confirmed: true))
            XCTAssertTrue(try store.load().opening.validRange)
        }
    }

    @MainActor func testClockEdgeOnlyOnConfiguredSkipAndNotAfterSleepOrRevisionChange() throws {
        let store = try makeStore()
        var c = try store.load()
        c.opening.missed = .skip
        c.opening.configured = true
        let at = c.plan.calendar().date(on: Date(), at: LocalTime(20))
        XCTAssertNil(AppModel(store: store).observedTarget(at: at, config: c))
        for (lead, revision) in [(4, c.revision + 1), (12, c.revision), (4, c.revision)] {
            let model = AppModel(store: store)
            var previous = c
            previous.revision = revision
            XCTAssertNil(model.observedTarget(at: at.addingTimeInterval(-Double(lead)), config: previous))
            let target = model.observedTarget(at: at.addingTimeInterval(1), config: c)
            XCTAssertEqual(target, lead == 4 && revision == c.revision ? at.addingTimeInterval(5 * 3600) : nil)
            XCTAssertNil(model.observedTarget(at: at.addingTimeInterval(5), config: c))
        }
        for key in ["auto", "delay", "off", "paused"] {
            let model = AppModel(store: store)
            var other = c
            if key == "auto" { other.opening.mode = .automatic }
            if key == "delay" { other.opening.missed = .delay }
            if key == "off" { other.automation.backgroundRequests = false }
            if key == "paused" { other.paused = true }
            XCTAssertNil(model.observedTarget(at: at.addingTimeInterval(-2), config: other))
            XCTAssertNil(model.observedTarget(at: at, config: other))
        }
    }

    @MainActor func testInvalidBackupAllowsRevocationAndPauseButRejectsResumeAndNewGrants() throws {
        let store = try makeStore(invalidBackup: true)
        let model = AppModel(store: store)
        let original = try store.load()
        XCTAssertTrue(model.automationSwitch)
        XCTAssertTrue(original.automation.autoContinue)
        XCTAssertEqual(original.profileIssues.count, 1)
        XCTAssertEqual(model.snapshot?.executability.block?.code, "engine.plan_invalid")
        model.setAutomationSwitch(false)
        XCTAssertFalse(model.automationSwitch)
        XCTAssertFalse(try store.load().automation.backgroundRequests)
        XCTAssertTrue(try store.load().automation.autoContinue)
        model.setContinuation(false)
        model.pauseForToday()
        model.setPaused(true)
        let saved = try store.load()
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.snapshot?.config, saved)
        XCTAssertEqual(saved.revision, original.revision + 4)
        XCTAssertEqual(saved.profiles, original.profiles)
        XCTAssertTrue(saved.paused)
        XCTAssertTrue(try XCTUnwrap(saved.pausedUntil).isActive(at: Date()))
        XCTAssertFalse(saved.automation.autoContinue)
        let success = ["automation.off", "continue.off", "pause.today"]
        XCTAssertEqual(store.loadEvents().map(\.code), success)

        model.setContinuation(true)
        XCTAssertFalse(model.saveDraft(confirmed: true))
        XCTAssertNotNil(model.draftError)
        model.setPaused(false)
        XCTAssertNotNil(model.lastError)
        XCTAssertEqual(try store.load(), saved)
        XCTAssertEqual(model.snapshot?.config, saved)
        XCTAssertEqual(store.loadEvents().map(\.code), success)
    }

    @MainActor func testUnreadableConfigDoesNotReportRevocationOrPause() throws {
        let store = try makeStore()
        let model = AppModel(store: store)
        XCTAssertTrue(model.automationSwitch)
        store.log("config", "fixture", "before failure")
        let damaged = Data(#"{"revision":1,"#.utf8)
        try damaged.write(to: store.configURL, options: .atomic)
        model.setAutomationSwitch(false)
        XCTAssertNotNil(model.lastError)
        XCTAssertTrue(model.automationSwitch)
        model.setContinuation(false)
        model.pauseForToday()
        model.draft.profile?.name = "Unsaved"
        XCTAssertFalse(model.saveDraft())
        XCTAssertTrue(model.hasChanges)
        XCTAssertEqual(model.draft.profile?.name, "Unsaved")
        XCTAssertNotNil(model.draftError)
        model.revertDraft()
        XCTAssertFalse(model.hasChanges, "discard should still allow leaving after a failed save")
        XCTAssertEqual(store.loadEvents().map(\.code), ["fixture"])
        XCTAssertEqual(try Data(contentsOf: store.configURL), damaged)
    }

    @MainActor func testStaleRenameCannotRestoreRevokedMarksOrOverwriteEditedTimes() throws {
        let store = try makeStore()
        let model = AppModel(store: store)
        let writer = ConfigStore(directory: store.directory)
        let edited = try writer.update(expectRevision: 1, by: "cli") {
            $0.profiles[0].continueAt = []
            $0.profiles[0].refreshTimes = [LocalTime(1), LocalTime(11)]
            $0.profiles[0].recommendationSource = .workTime
            $0.syncPlanFromActiveProfile()
        }
        XCTAssertEqual(model.activeProfile?.continueAt, [LocalTime(20)])
        XCTAssertEqual(model.activeProfile?.openingTimes, [LocalTime(5), LocalTime(20)])
        model.draft.profile?.name = "  Renamed  "
        XCTAssertFalse(model.saveDraft())
        XCTAssertEqual(try store.load(), edited)
        XCTAssertEqual(model.draft.profile?.name, "  Renamed  ")
        model.revertDraft()
        model.draft.profile?.name = "  Renamed  "
        XCTAssertTrue(model.saveDraft())
        let saved = try writer.load()
        var expected = edited.profiles
        expected[0].name = "Renamed"
        XCTAssertEqual(saved.profiles, expected)
        XCTAssertEqual(saved.plan, edited.plan)
        XCTAssertEqual(saved.automation, edited.automation)
        XCTAssertEqual(saved.revision, edited.revision + 1)
        XCTAssertEqual(model.snapshot?.config, saved)
        XCTAssertNil(model.lastError)
    }

    @MainActor func testRenameCannotRecreateDeletedProfile() throws {
        let store = try makeStore()
        let model = AppModel(store: store)
        let writer = ConfigStore(directory: store.directory)
        let removed = try writer.update(expectRevision: 1, by: "cli") { $0.removeProfile(id: "a") }
        XCTAssertEqual(model.activeProfile?.id, "a")
        XCTAssertEqual(removed.profiles.map(\.id), ["b"])
        model.draft.profile?.name = "Renamed"
        XCTAssertFalse(model.saveDraft())
        XCTAssertNotNil(model.draftError)
        XCTAssertEqual(try writer.load(), removed)
        XCTAssertEqual(model.snapshot?.config, removed)
    }
}
