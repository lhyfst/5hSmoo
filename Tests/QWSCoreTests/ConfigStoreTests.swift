import Dispatch
import XCTest
@testable import QWSCore

final class ConfigStoreTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-tests-\(UUID().uuidString)", isDirectory: true)
    }

    func testDefaultsAreObserveOnlyAndNoConsent() throws {
        let config = try ConfigStore(directory: dir).load()
        XCTAssertNil(config.strategy, "no default strategy is chosen for the user")
        XCTAssertFalse(config.automation.backgroundRequests)
        XCTAssertFalse(config.automation.launchAtLogin)
        XCTAssertEqual(config.revision, 0)
    }

    func testUpdateBumpsRevisionAndPersists() throws {
        let store = ConfigStore(directory: dir)
        let a = try store.update(by: "cli") { $0.plan = Plan.classicWeekdays() }
        XCTAssertEqual(a.revision, 1)
        let b = try store.update(expectRevision: 1, by: "app") { $0.paused = true }
        XCTAssertEqual(b.revision, 2)
        let reloaded = try ConfigStore(directory: dir).load()
        XCTAssertEqual(reloaded, b)
        XCTAssertEqual(reloaded.updatedBy, "app")
        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.configURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
    }

    func testStoreLockIsExclusiveAndReleasesAfterThrownMutation() throws {
        let store = ConfigStore(directory: dir)
        let marker = StoreError.io("test mutation")
        XCTAssertThrowsError(try store.withLock { () -> Void in
            XCTAssertNil(ExclusiveFileLock.tryAcquire(at: store.lockURL))
            let executor = try XCTUnwrap(store.tryAcquireExecutorLock())
            executor.release()
            throw marker
        }) { XCTAssertEqual($0 as? StoreError, marker) }
        let next = try XCTUnwrap(ExclusiveFileLock.tryAcquire(at: store.lockURL))
        next.release()
        next.release()
        XCTAssertEqual(try store.update(by: "test") { $0.paused = true }.revision, 1)
    }

    func testWriterWaitsForAnotherHolderAndDoubleReleaseDoesNotReleaseItsSuccessor() throws {
        let store = ConfigStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let first = try XCTUnwrap(ExclusiveFileLock.tryAcquire(at: store.lockURL))
        defer { first.release() }
        let starting = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            starting.signal()
            do {
                try store.withLock {
                    entered.signal()
                    _ = finish.wait(timeout: .now() + 5)
                }
            } catch { XCTFail("writer must wait, not fail: \(error)") }
        }
        defer { finish.signal() }
        XCTAssertEqual(starting.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(entered.wait(timeout: .now() + 0.1), .timedOut)
        first.release()
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        first.release()
        XCTAssertNil(ExclusiveFileLock.tryAcquire(at: store.lockURL))
        finish.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertNotNil(ExclusiveFileLock.tryAcquire(at: store.lockURL))
    }

    func testStaleRevisionIsRejected() throws {
        let store = ConfigStore(directory: dir)
        try store.update(by: "cli") { $0.paused = true }
        try store.update(by: "app") { $0.paused = false }
        XCTAssertThrowsError(try store.update(expectRevision: 1, by: "cli") { $0.paused = true }) { error in
            XCTAssertEqual(error as? StoreError, .revisionConflict(expected: 1, actual: 2))
        }
        XCTAssertFalse(try store.load().paused)
    }

    func testInvalidPlanLeavesFileUntouched() throws {
        let store = ConfigStore(directory: dir)
        try store.update(by: "cli") { $0.plan = Plan.classicWeekdays() }
        XCTAssertThrowsError(try store.update(by: "cli") {
            $0.plan.week["mon"] = DayPlan(blocks: [FocusBlock(parsing: "08:00-12:00")!, FocusBlock(parsing: "11:00-13:00")!], targets: [])
        })
        XCTAssertEqual(try store.load().revision, 1)
    }

    private func storeWithInvalidBackup() throws -> ConfigStore {
        let store = ConfigStore(directory: dir)
        let installation = try store.installSalt()
        var config = AppConfig()
        config.revision = 7
        config.automation = AutomationConsent(backgroundRequests: true, ruleVersion: AutomationConsent.currentRuleVersion)
        config.automation.autoContinue = true
        config.automation.autoContinueSince = Date(timeIntervalSince1970: 10)
        config.automation.windowsOpeningInstallation = installation
        config.automation.windowsContinuationInstallation = installation
        config.upsertProfile(RefreshProfile(id: "active", name: "A", refreshTimes: [LocalTime(10)]), activate: true)
        config.upsertProfile(RefreshProfile(id: "backup", name: "A", refreshTimes: [LocalTime(1)], continueAt: [LocalTime(20)]))
        try store.write(config, to: store.configURL)
        return store
    }

    func testInvalidBackupPermitsOnlyReductionsAndKeepsWindowsGrantsIndependent() throws {
        let store = try storeWithInvalidBackup()
        let original = try store.load()
        XCTAssertTrue(original.plan.validate().isEmpty)
        XCTAssertEqual(original.profileIssues.count, 1)
        XCTAssertTrue(store.windowsGrants(for: original).opening)
        XCTAssertTrue(store.windowsGrants(for: original).continuation)
        XCTAssertThrowsError(try store.update(expectRevision: 6, by: "windows-cli") { $0.paused = true }) {
            XCTAssertEqual($0 as? StoreError, .revisionConflict(expected: 6, actual: 7))
        }
        let now = Date(timeIntervalSince1970: 100)
        let until = TemporaryPause(until: now.addingTimeInterval(100))
        try store.update(expectRevision: 7, by: "cli", now: now) { $0.pausedUntil = until }
        try store.update(expectRevision: 8, by: "cli", now: now) { $0.paused = true }
        try store.update(expectRevision: 9, by: "windows-cli", now: now) {
            $0.automation.autoContinue = false
            $0.automation.autoContinueSince = nil
            $0.automation.windowsContinuationInstallation = nil
        }
        let partial = try store.load()
        XCTAssertTrue(store.windowsGrants(for: partial).opening)
        XCTAssertFalse(store.windowsGrants(for: partial).continuation)
        try store.update(expectRevision: 10, by: "windows-cli", now: now) {
            $0.automation.backgroundRequests = false
            $0.automation.windowsOpeningInstallation = nil
        }
        let saved = try ConfigStore(directory: dir).load()
        XCTAssertFalse(store.windowsGrants(for: saved).opening)
        XCTAssertFalse(saved.automation.backgroundRequests)
        XCTAssertFalse(saved.automation.autoContinue)
        XCTAssertTrue(saved.paused)
        XCTAssertEqual(saved.pausedUntil, until)
        XCTAssertEqual(saved.revision, 11)
        XCTAssertEqual(saved.updatedBy, "windows-cli")
        XCTAssertEqual(saved.profiles, original.profiles)
        XCTAssertEqual(saved.plan, original.plan)
        XCTAssertEqual(saved.profileIssues, original.profileIssues)
    }

    func testRevocationDoesNotNormalizeInvalidBackupOnDisk() throws {
        let store = ConfigStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = Data("""
        {"revision":9,"automation":{"backgroundRequests":true,"ruleVersion":2,"extra":3},
         "profiles":[{"id":"a","name":"A","refreshTimes":["10:00"]},
                     {"id":"b","name":"A","refreshTimes":["15:00","10:00"],"continueAt":["20:00"],"extra":42}]}
        """.utf8)
        try data.write(to: store.configURL)
        XCTAssertEqual(try store.load().profiles[1].continueAt, [], "read-time filtering must not become a repair")
        try store.update(expectRevision: 9, by: "cli") { $0.automation.backgroundRequests = false }
        let before = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.configURL)) as? NSDictionary)
        let profiles = try XCTUnwrap(before["profiles"] as? NSArray)
        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(after["profiles"] as? NSArray, profiles)
        XCTAssertEqual((after["automation"] as? NSDictionary)?["extra"] as? Int, 3)
        let saved = try store.load()
        XCTAssertEqual(saved.revision, 10)
        XCTAssertFalse(saved.automation.backgroundRequests)
        XCTAssertEqual(saved.profileIssues.count, 1)
    }

    func testInvalidBackupRejectsMixedChangesReauthorizationAndShorterPauses() throws {
        let store = try storeWithInvalidBackup()
        let now = Date(timeIntervalSince1970: 100)
        try store.update(by: "cli", now: now) {
            $0.automation.autoContinue = false
            $0.pausedUntil = TemporaryPause(until: now.addingTimeInterval(100))
        }
        let before = try Data(contentsOf: store.configURL)
        let issues = try store.load().profileIssues
        let changes: [(inout AppConfig) -> Void] = [
            { $0.automation.backgroundRequests = false; $0.automation.autoContinue = true },
            { $0.automation.backgroundRequests = false; $0.automation.autoContinueHours = 72 },
            { $0.paused = true; $0.profiles[1].continueAt = [] },
            { $0.paused = true; $0.automation.windowsOpeningInstallation = "other" },
            { $0.pausedUntil = nil },
            { $0.pausedUntil = TemporaryPause(until: now.addingTimeInterval(1)) },
            { $0.keepAwakeOnAC = true }
        ]
        for change in changes {
            XCTAssertThrowsError(try store.update(expectRevision: 8, by: "cli", now: now, change)) {
                XCTAssertEqual($0 as? StoreError, .invalidPlan(issues))
            }
            XCTAssertEqual(try Data(contentsOf: store.configURL), before)
        }
        try store.update(expectRevision: 8, by: "cli") { $0.profiles[1].name = "B" }
        XCTAssertTrue(try store.load().profileIssues.isEmpty)
    }

    func testRuntimeStateKeepsFewReadings() throws {
        let store = ConfigStore(directory: dir)
        for i in 0..<6 {
            _ = try store.updateState { $0.record(QuotaReading(readAt: Date(timeIntervalSince1970: Double(i)), short: nil, weekly: nil)) }
        }
        let state = store.loadState()
        XCTAssertEqual(state.recentReadings.count, 4)
        XCTAssertEqual(state.recentReadings.last?.readAt, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(store.loadState().installSalt, state.installSalt)
    }
}

/// Review 12-26 v3 P0.1: the install salt is created once and shared, so one account gives one tag from the first read.
final class InstallSaltTests: XCTestCase {
    func testSaltIsStableAcrossCallsStoresAndConcurrentFirstReads() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-salt-\(UUID().uuidString)")
        let unique = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try ConfigStore(directory: dir).installSalt() } }
            var results = Set<String>()
            for try await salt in group { results.insert(salt) }
            return results
        }
        XCTAssertEqual(unique.count, 1, "\(unique)")
        XCTAssertFalse(unique.first!.isEmpty)
        // A later state update keeps it; a new store instance (restart) reads the same value.
        let store = ConfigStore(directory: dir)
        // Simulate the reported race: a state write right after first use must not mint a second salt.
        _ = try store.updateState { $0.beginSleep(at: Date()) }
        XCTAssertEqual(try ConfigStore(directory: dir).installSalt(), unique.first!)
        XCTAssertEqual(store.loadState().installSalt, unique.first!)
    }

    func testFirstStateUpdatePersistsItsSaltBeforeFirstQuotaRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-salt-\(UUID().uuidString)")
        let store = ConfigStore(directory: dir)
        let state = try store.updateState { $0.beginSleep(at: Date()) }
        XCTAssertFalse(state.installSalt.isEmpty)
        XCTAssertEqual(try ConfigStore(directory: dir).installSalt(), state.installSalt)
    }

    func testCorruptStateIsNotSilentlyReplaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-salt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigStore(directory: dir)
        let writer = ConfigStore(directory: dir) // another app/CLI instance using the same lock
        for text in [#"{"installSalt":"previous","#, "{}", #"{"installSalt":""}"#, #"{"installSalt":12}"#] {
            let original = Data(text.utf8)
            try original.write(to: store.stateURL)
            XCTAssertThrowsError(try store.installSalt()) {
                XCTAssertEqual($0 as? StoreError, .corrupt("state.json"))
            }
            XCTAssertThrowsError(try writer.updateState { _ in XCTFail("Must not mutate an unreadable state") }) {
                XCTAssertEqual($0 as? StoreError, .corrupt("state.json"))
            }
            XCTAssertEqual(try Data(contentsOf: store.stateURL), original)
        }
    }
}
