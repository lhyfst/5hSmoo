import XCTest
@testable import QWSCore

final class PowerSettingsTests: XCTestCase {
    /// Shape observed on this Mac (MacBook on AC, macOS 26.4).
    let observedG = """
    System-wide power settings:
    Currently in use:
     standby              1
     powernap             1
     disksleep            10
     sleep                1 (sleep prevented by runningboardd, runningboardd, ChatGPT, Electron, powerd)
     displaysleep         10
    """
    let observedSched = """
    Scheduled power events:
     [0]  wake at 12/14/2026 19:55:27 by 'com.apple.alarm.user-invisible-com.apple.calaccessd.travelEngine.periodicRefreshTimer'
    """

    func testObservedShape() {
        let p = PowerSettings.parse(pmsetG: observedG, pmsetSched: observedSched)
        XCTAssertEqual(p.sleepMinutes, 1)
        XCTAssertEqual(p.sleepPreventedBy, ["runningboardd", "ChatGPT", "Electron", "powerd"])
        XCTAssertFalse(p.neverSleeps)
        XCTAssertFalse(p.hasRepeatingWake, "one-off system alarms are not a user wake schedule")
    }

    func testNeverSleepsAndRepeatingWake() {
        let g = "Currently in use:\n sleep                0\n displaysleep 10\n"
        let sched = """
        Repeating power events:
          wakepoweron at 4:50AM weekdays only
        Scheduled power events:
         [0]  wake at 12/14/2026 19:55:27 by 'x'
        """
        let p = PowerSettings.parse(pmsetG: g, pmsetSched: sched)
        XCTAssertTrue(p.neverSleeps)
        XCTAssertEqual(p.repeatingEvents, ["wakepoweron at 4:50AM weekdays only"])
        XCTAssertTrue(p.hasRepeatingWake)
    }

    func testDisplaySleepIsNotSystemSleep() {
        let p = PowerSettings.parse(pmsetG: " displaysleep 0\n disksleep 0\n", pmsetSched: "")
        XCTAssertNil(p.sleepMinutes)
    }
}
