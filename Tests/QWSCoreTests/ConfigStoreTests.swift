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
        let attrs = try FileManager.default.attributesOfItem(atPath: store.configURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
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
    func testSaltIsStableAcrossCallsStoresAndConcurrentFirstReads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-salt-\(UUID().uuidString)")
        let results = NSMutableArray()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let s = try? ConfigStore(directory: dir).installSalt()
            objc_sync_enter(results); results.add(s ?? ""); objc_sync_exit(results)
        }
        let unique = Set(results.compactMap { $0 as? String })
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
