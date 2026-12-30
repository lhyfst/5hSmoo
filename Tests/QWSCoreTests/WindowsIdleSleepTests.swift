import Foundation
import XCTest
@testable import QWSCore
#if os(Windows)
import WinSDK
#endif

final class WindowsIdleSleepTests: XCTestCase {
    // An internal boundary, not a runtime switch: the same lease/request state machine runs on both CI platforms.
    private final class Fixture {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-power-\(UUID())"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var ac: UInt8? = 1, wake: UInt64? = 7, uptime: TimeInterval = 100
        var createOK = true, setOK = true, clearOK = true
        var calls = [String]()
        var config: AppConfig {
            var c = AppConfig()
            c.keepAwakeOnAC = true
            c.automation.backgroundRequests = true
            c.automation.ruleVersion = AutomationConsent.currentRuleVersion
            c.strategy = StrategySelection(id: "targets")
            c.upsertProfile(RefreshProfile(name: "Test").with(openingTimes: [LocalTime(5)]), activate: true)
            return c
        }
        func controller() -> WindowsIdleSleep {
            WindowsIdleSleep(system: WindowsIdleSleepSystem(acLineStatus: { self.ac }, lastWake: { self.wake }, uptime: { self.uptime },
                create: { self.calls.append("create"); return self.createOK ? UnsafeMutableRawPointer(bitPattern: 1) : nil },
                set: { _ in self.calls.append("set"); return self.setOK }, clear: { _ in self.calls.append("clear"); return self.clearOK },
                close: { _ in self.calls.append("close"); return true }))
        }
        func tick(_ power: WindowsIdleSleep) { power.reconcile(activeConfig: config, store: store, at: now) }
    }

    func testTransitionsNeverStackRequestsAndExitClosesOnce() {
        let f = Fixture(), power = f.controller()
        let acquire = ["create", "set"], release = ["clear", "close"]
        for source in [UInt8(0), 255, 9, nil] {
            f.ac = source; f.tick(power)
        }
        XCTAssertEqual(f.calls, [])
        for source in [UInt8(0), 255, nil] {
            f.ac = 1; f.tick(power); f.tick(power)
            f.ac = source; f.tick(power); f.tick(power)
            XCTAssertEqual(f.calls, acquire + release)
            f.calls = []
        }
        f.ac = 1; f.tick(power)
        f.wake = 8; f.tick(power); f.tick(power) // OS may have cleared the old request on suspend.
        XCTAssertEqual(f.calls, acquire + release + acquire)
        f.wake = nil; f.tick(power) // Can't tell whether an old handle is still active: fail closed.
        XCTAssertEqual(f.calls, acquire + release + acquire + release)
        f.wake = 9; f.tick(power); power.stop(); power.stop()
        XCTAssertEqual(f.calls, acquire + release + acquire + release + acquire + release)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.store.directory.path), "Power checks must not create any files")
    }

    func testRequestErrorsBackOffAndCloseEvenIfClearFails() {
        let f = Fixture(), power = f.controller()
        f.createOK = false; f.tick(power)
        f.uptime += 29; f.tick(power)
        XCTAssertEqual(f.calls, ["create"])
        f.uptime += 1; f.createOK = true; f.setOK = false; f.tick(power); f.tick(power)
        XCTAssertEqual(f.calls, ["create", "create", "set", "close"])
        f.uptime += 30; f.setOK = true; f.tick(power)
        f.clearOK = false; power.stop(); power.stop()
        XCTAssertEqual(f.calls, ["create", "create", "set", "close", "create", "set", "clear", "close"])
    }

    func testLossOfLeaseConfigOrValidScheduleReleasesAndDoesNotSendOrRepair() throws {
        let f = Fixture(), power = f.controller()
        let blockers: [(inout AppConfig) -> Void] = [
            { $0.keepAwakeOnAC = false }, { $0.automation.backgroundRequests = false }, { $0.paused = true },
            { $0.pausedUntil = TemporaryPause(until: f.now.addingTimeInterval(60)) }, { $0.strategy = nil },
            { $0.strategy?.parameters = ["edgeFraction": 5] }, { $0.profiles = []; $0.plan = Plan() },
            { $0.upsertProfile(RefreshProfile(name: "No targets"), activate: true) }
        ]
        for block in blockers {
            f.tick(power)
            var c = f.config; block(&c)
            power.reconcile(activeConfig: c, store: f.store, at: f.now)
            XCTAssertEqual(f.calls, ["create", "set", "clear", "close"])
            f.calls = []
        }
        f.tick(power)
        power.reconcile(activeConfig: nil, store: f.store, at: f.now) // no worker lease, revoked local grant, or load failed
        XCTAssertEqual(f.calls, ["create", "set", "clear", "close"])
        f.calls = []
        f.tick(power)
        try FileManager.default.createDirectory(at: f.store.directory, withIntermediateDirectories: true)
        let bad = Data("invalid ledger".utf8)
        try bad.write(to: f.store.anchorsURL)
        f.tick(power); f.tick(power)
        XCTAssertEqual(f.calls, ["create", "set", "clear", "close"])
        XCTAssertEqual(try Data(contentsOf: f.store.anchorsURL), bad)
    }

    func testDeinitializationReleasesOwnedRequest() {
        let f = Fixture()
        var power: WindowsIdleSleep? = f.controller()
        f.tick(power!); power = nil
        XCTAssertEqual(f.calls, ["create", "set", "clear", "close"])
    }

    #if os(Windows)
    func testLedgerReadDeniedByWindowsSharingIsNotAnEmptyLedger() throws {
        let f = Fixture(), power = f.controller()
        _ = try f.store.updateAnchorLedger { _ in }
        f.tick(power)
        let file: HANDLE? = f.store.anchorsURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return nil }
            return String(cString: path).withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
        }
        guard let file, file != INVALID_HANDLE_VALUE else { return XCTFail("Could not lock fixture ledger") }
        f.tick(power)
        XCTAssertEqual(f.calls, ["create", "set", "clear", "close"])
        XCTAssertTrue(CloseHandle(file))
        f.tick(power)
        XCTAssertEqual(f.calls, ["create", "set", "clear", "close", "create", "set"])
    }

    func testNativeSystemRequiredRequestIsSetClearedAndClosed() throws {
        // Test the adapter on this OS, not a claimed hardware transition. Do not keep a battery-powered PC awake.
        let api = WindowsIdleSleepSystem.live
        let source = api.acLineStatus()
        if source == 0 { throw XCTSkip("On battery; native AC/DC transitions are not simulated at the OS layer") }
        print("Native power adapter probe: ACLineStatus=\(source.map(String.init) ?? "unavailable")")
        XCTAssertNotNil(api.lastWake(), "The read-only LastWakeTime query must work on the supported Windows host")
        let handle = try XCTUnwrap(api.create(), "PowerCreateRequest failed: \(GetLastError())")
        var flags: DWORD = 0
        XCTAssertTrue(GetHandleInformation(handle, &flags))
        XCTAssertTrue(api.set(handle), "PowerSetRequest(SystemRequired) failed: \(GetLastError())")
        let cleared = api.clear(handle), closed = api.close(handle)
        // Check immediately, before subsequent test assertions or allocations can reuse the numeric handle.
        let stillOpen = GetHandleInformation(handle, &flags), error = GetLastError()
        XCTAssertTrue(cleared, "PowerClearRequest(SystemRequired) failed")
        XCTAssertTrue(closed)
        XCTAssertFalse(stillOpen)
        XCTAssertEqual(error, DWORD(ERROR_INVALID_HANDLE))
    }
    #endif
}
