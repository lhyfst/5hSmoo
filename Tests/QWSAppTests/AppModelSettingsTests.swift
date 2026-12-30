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
        model.setAutoContinue(false)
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

        model.setAutoContinue(true)
        XCTAssertNotNil(model.lastError)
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
        model.setAutoContinue(false)
        model.pauseForToday()
        XCTAssertEqual(store.loadEvents().map(\.code), ["fixture"])
        XCTAssertEqual(try Data(contentsOf: store.configURL), damaged)
    }

    @MainActor func testRenameChangesOnlyNameAfterAnotherWriterRevokesMarksAndEditsTimes() throws {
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
        model.renameProfile(id: "a", to: "  Renamed  ")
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
        model.renameProfile(id: "a", to: "Renamed")
        XCTAssertNotNil(model.lastError)
        XCTAssertEqual(try writer.load(), removed)
        XCTAssertEqual(model.snapshot?.config, removed)
    }
}
