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

    func testPowerPreferenceIsOptInAndNotASendingGrant() throws {
        for json in ["{}", #"{"keepAwakeOnAC":"true"}"#] {
            let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
            XCTAssertFalse(config.keepAwakeOnAC)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-power-\(UUID())")
        let store = ConfigStore(directory: dir)
        let original = try store.load()
        XCTAssertFalse(original.keepAwakeOnAC)
        let saved = try store.update(by: "test") { $0.keepAwakeOnAC = true }
        XCTAssertTrue(try ConfigStore(directory: dir).load().keepAwakeOnAC)
        XCTAssertEqual(original.dispatchSignature, saved.dispatchSignature)
        XCTAssertEqual(original.automation, saved.automation)
        XCTAssertFalse(saved.allowsIdleSleepPrevention(at: Date(), ledgerCorrupt: false))
    }

    func testKeepAwakeNeedsAnEnabledUnpausedRunnableSchedule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var c = AppConfig()
        c.keepAwakeOnAC = true
        c.automation.backgroundRequests = true
        c.automation.ruleVersion = AutomationConsent.currentRuleVersion
        c.upsertProfile(RefreshProfile(name: "QA").with(openingTimes: [LocalTime(5)]), activate: true)
        c.strategy = StrategySelection(id: "targets")
        XCTAssertTrue(c.allowsIdleSleepPrevention(at: now, ledgerCorrupt: false))
        XCTAssertFalse(c.allowsIdleSleepPrevention(at: now, ledgerCorrupt: true))
        let blocked: [(inout AppConfig) -> Void] = [
            { $0.keepAwakeOnAC = false }, { $0.automation.backgroundRequests = false },
            { $0.automation.ruleVersion = 0 }, { $0.paused = true },
            { $0.pausedUntil = TemporaryPause(until: now.addingTimeInterval(300)) },
            { $0.upsertProfile(RefreshProfile(name: "Empty"), activate: true) },
            { $0.plan.timeZoneIdentifier = "Invalid/Fixture" },
            { $0.strategy = nil }, { $0.strategy = StrategySelection(id: "lookahead") },
            { $0.strategy = StrategySelection(id: "targets", parameters: ["edgeFraction": 5]) }
        ]
        for change in blocked {
            var other = c; change(&other)
            XCTAssertFalse(other.allowsIdleSleepPrevention(at: now, ledgerCorrupt: false))
        }
        c.pausedUntil = TemporaryPause(until: now)
        XCTAssertTrue(c.allowsIdleSleepPrevention(at: now, ledgerCorrupt: false))
    }

    func testDisplaySleepIsNotSystemSleep() {
        let p = PowerSettings.parse(pmsetG: " displaysleep 0\n disksleep 0\n", pmsetSched: "")
        XCTAssertNil(p.sleepMinutes)
    }
}
