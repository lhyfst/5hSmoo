import IOKit.ps
import IOKit.pwr_mgt
import XCTest
@testable import QWSApp

final class IdleSleepControllerTests: XCTestCase {
    private final class FakePower {
        var source: String? = kIOPMACPowerKey
        var canObserve = true, canAcquire = true, canRelease = true
        var registrations = 0, cancellations = 0, acquisitions = 0
        var releases: [IOPMAssertionID] = []
        // Retain even cancelled callbacks to model notifications already queued at stop.
        var callbacks: [@MainActor () -> Void] = []

        var system: IdleSleepSystem {
            IdleSleepSystem(powerSource: { self.source }, observe: { callback in
                self.registrations += 1
                guard self.canObserve else { return nil }
                self.callbacks.append(callback)
                return { self.cancellations += 1 }
            }, acquire: {
                self.acquisitions += 1
                return self.canAcquire ? IOPMAssertionID(self.acquisitions) : nil
            }, release: { id in
                self.releases.append(id)
                return self.canRelease
            })
        }
    }

    @MainActor func testOnlyFreshACAndFreshEligibilityHoldOneAssertion() {
        let power = FakePower(), controller = IdleSleepController(system: power.system)
        var eligible = true
        controller.setEligible(true) // Construction/loading config must not start the feature.
        controller.start { [weak controller] in controller?.setEligible(eligible) }
        defer { controller.stop() }
        XCTAssertEqual(power.acquisitions, 0)
        for limited in [kIOPMBatteryPowerKey, kIOPMUPSPowerKey, "Future source", nil] as [String?] {
            let previous = power.acquisitions
            power.source = kIOPMACPowerKey
            power.callbacks[0]()
            power.callbacks[0]()
            XCTAssertEqual(power.acquisitions, previous + 1)
            power.source = limited
            power.callbacks[0]()
            power.callbacks[0]()
            XCTAssertEqual(power.releases.count, previous + 1)
            XCTAssertEqual(power.releases.last, IOPMAssertionID(previous + 1))
            XCTAssertEqual(power.acquisitions, previous + 1)
        }
        power.source = kIOPMACPowerKey
        eligible = false // A config change while unplugged must not be undone on reconnection.
        power.callbacks[0]()
        XCTAssertEqual(power.acquisitions, 4)
        controller.setEligible(true)
        controller.setEligible(false)
        XCTAssertEqual(power.releases, [1, 2, 3, 4, 5])
        XCTAssertEqual(power.registrations, 1)
    }

    @MainActor func testMonitoringAndAssertionErrorsRetryWithoutExtraTimers() {
        let power = FakePower(), controller = IdleSleepController(system: power.system)
        power.canObserve = false
        controller.start {}
        controller.setEligible(true)
        XCTAssertEqual(power.registrations, 2)
        XCTAssertEqual(power.acquisitions, 0, "AC alone is insufficient if unplugging can't be observed")

        power.canObserve = true
        power.canAcquire = false
        controller.setEligible(true)
        power.canAcquire = true
        controller.setEligible(true)
        controller.setEligible(true)
        XCTAssertEqual(power.registrations, 3)
        XCTAssertEqual(power.acquisitions, 2)
        power.canRelease = false
        controller.setEligible(false)
        power.canRelease = true
        controller.stop()
        controller.stop()
        XCTAssertEqual(power.releases, [2, 2], "a failed release should not lose the handle")
        XCTAssertEqual(power.cancellations, 1)
    }

    @MainActor func testLateCallbacksCannotActAfterStopOrAcrossRestart() {
        let power = FakePower(), controller = IdleSleepController(system: power.system)
        var notices = 0
        let reconcile: @MainActor () -> Void = { [weak controller] in
            notices += 1
            controller?.setEligible(true)
        }
        controller.start(onPowerChange: reconcile)
        controller.start(onPowerChange: reconcile)
        let stale = power.callbacks[0]
        stale()
        controller.stop()
        controller.stop()
        stale()
        controller.setEligible(true)
        XCTAssertEqual(notices, 1)
        XCTAssertEqual(power.releases, [1])
        XCTAssertEqual(power.acquisitions, 1)

        controller.start(onPowerChange: reconcile)
        stale()
        XCTAssertEqual(notices, 1)
        XCTAssertEqual(power.acquisitions, 1)
        power.callbacks[1]()
        controller.stop()
        XCTAssertEqual(notices, 2)
        XCTAssertEqual(power.releases, [1, 2])
        XCTAssertEqual(power.cancellations, 2)
    }

    @MainActor func testDroppingControllerCleansUpAndQueuedCallbackIsSafe() {
        let power = FakePower()
        var controller: IdleSleepController? = IdleSleepController(system: power.system)
        controller?.start { XCTFail("A deallocated controller must not forward notifications") }
        controller?.setEligible(true)
        controller = nil
        power.callbacks[0]()
        XCTAssertEqual(power.releases, [1])
        XCTAssertEqual(power.cancellations, 1)
    }

    @MainActor func testDirectoryMonitorSeesAtomicReplacementAfterCLIUpdate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-power-monitor-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = dir.appendingPathComponent("config.json")
        try Data("before".utf8).write(to: config, options: .atomic)
        let noticed = expectation(description: "observe replacement, not just the old config inode")
        var delivered = false
        let monitor = try XCTUnwrap(ScheduleDirectoryMonitor(directory: dir) { invalidated in
            if !delivered, !invalidated, (try? Data(contentsOf: config)) == Data("after".utf8) {
                delivered = true
                noticed.fulfill()
            }
        })
        defer { withExtendedLifetime(monitor) {} }
        try Data("after".utf8).write(to: config, options: .atomic)
        await fulfillment(of: [noticed], timeout: 3)
    }

    @MainActor func testLiveAssertionTypeAndReleaseOnAC() throws {
        let live = IdleSleepSystem()
        try XCTSkipUnless(live.powerSource() == kIOPMACPowerKey, "Requires a Mac reporting AC power")
        var system = live, actualID: IOPMAssertionID?
        system.acquire = { actualID = live.acquire(); return actualID }
        let controller = IdleSleepController(system: system)
        controller.start {}
        defer { controller.stop() }
        controller.setEligible(true)
        let id = try XCTUnwrap(actualID)
        let properties = try XCTUnwrap(IOPMAssertionCopyProperties(id)?.takeRetainedValue() as NSDictionary?)
        XCTAssertEqual(properties[kIOPMAssertionTypeKey] as? String, kIOPMAssertPreventUserIdleSystemSleep)
        XCTAssertEqual(properties[kIOPMAssertionLevelKey] as? Int, Int(kIOPMAssertionLevelOn))
        controller.stop()
        XCTAssertNil(IOPMAssertionCopyProperties(id)?.takeRetainedValue())
    }
}
