import Foundation
import XCTest
@testable import QWSCore

final class OpeningClockTests: XCTestCase {
    private func config(_ openings: [LocalTime]) -> AppConfig {
        var c = AppConfig()
        c.plan.timeZoneIdentifier = "UTC"
        c.upsertProfile(RefreshProfile(name: "QA").with(openingTimes: openings), activate: true)
        return c
    }
    func testOnlyArmedContinuousCrossingAtExplicitOpeningDispatches() throws {
        let opening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        let c = config([LocalTime(20)])
        func ticks(_ observations: [(Double, Int?)]) -> [Date] {
            var clock = OpeningClock()
            return observations.compactMap { clock.tick(at: opening.addingTimeInterval($0.0), revision: $0.1, config: c) }
        }
        XCTAssertEqual(ticks([(-2, 1), (1, 1), (3, 1)]), [opening.addingTimeInterval(18000)])
        XCTAssertEqual(ticks([(1, 1), (4, 1)]), []) // opened after the boundary
        XCTAssertEqual(ticks([(-60, 1), (1, 1)]), []) // suspend or a clock jump
        XCTAssertEqual(ticks([(-1, nil), (1, 1)]), []) // enabled too late
        XCTAssertEqual(ticks([(-1, 1), (1, 2)]), []) // edited at the boundary
        XCTAssertEqual(ticks([(-3599, 1), (-3598, 1)]), [])
    }
    func testAutomaticChecksWithoutProfileOnStartEnableWakeAndTenMinuteCadence() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        var c = AppConfig(), clock = OpeningClock()
        var settings = OpeningSettings()
        settings.mode = .automatic
        c.applyOpening(settings, continuation: false, at: start)
        XCTAssertNil(c.activeProfile)
        XCTAssertEqual(clock.check(at: start, config: c), .recheck)
        XCTAssertNil(clock.check(at: start, config: c))
        for second in 1..<600 {
            XCTAssertNil(clock.check(at: start.addingTimeInterval(Double(second)), config: c))
        }
        XCTAssertEqual(clock.check(at: start.addingTimeInterval(600), config: c), .recheck)
        c.revision += 1
        XCTAssertEqual(clock.check(at: start.addingTimeInterval(601), config: c), .recheck)
        XCTAssertNil(clock.check(at: start.addingTimeInterval(602), config: c))
        XCTAssertEqual(clock.check(at: start.addingTimeInterval(720), config: c), .recheck)
        XCTAssertNil(clock.check(at: start.addingTimeInterval(721), config: c))
        XCTAssertNil(clock.check(at: start.addingTimeInterval(850), config: c, busy: true))
        XCTAssertEqual(clock.check(at: start.addingTimeInterval(851), config: c), .recheck)
        XCTAssertNil(clock.check(at: start.addingTimeInterval(852), config: c))
    }

    func testReconnectBringsAutomaticCheckForwardButNeverRevivesSkippedTime() {
        let start = Date(timeIntervalSince1970: 18_010)
        var c = config([LocalTime(5)]), clock = OpeningClock(), settings = OpeningSettings()
        settings.mode = .automatic
        c.applyOpening(settings, continuation: false, at: start)
        XCTAssertEqual(clock.check(at: start, config: c), .recheck)
        let online = start.addingTimeInterval(2)
        XCTAssertNil(clock.check(at: online, config: c, busy: true, recheckAt: online))
        XCTAssertEqual(clock.check(at: online.addingTimeInterval(1), config: c), .recheck)
        XCTAssertNil(clock.check(at: online.addingTimeInterval(2), config: c, recheckAt: online))
        settings.mode = .scheduled; settings.missed = .skip
        c.applyOpening(settings, continuation: false, at: start)
        c.revision += 1
        XCTAssertNil(clock.check(at: online.addingTimeInterval(3), config: c))
        XCTAssertNil(clock.check(at: online.addingTimeInterval(4), config: c, recheckAt: online.addingTimeInterval(4)))
    }

    func testAutomaticIgnoresSavedOpeningAndChecksKnownResetOnce() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T19:59:59Z"))
        var c = config([LocalTime(20)]), clock = OpeningClock()
        var settings = OpeningSettings()
        settings.mode = .automatic
        c.applyOpening(settings, continuation: true, at: start)
        let reset = start.addingTimeInterval(9)
        var reading = QuotaReading(readAt: start, short: WindowReading(usedPercent: 100, windowMinutes: 300, resetsAt: reset), weekly: nil)
        let next = OpeningClock.recheckAfterRead(reading, at: start)
        XCTAssertEqual(next, reset)
        XCTAssertEqual(clock.check(at: start, config: c), .recheck)
        XCTAssertNil(clock.check(at: start.addingTimeInterval(1), config: c, recheckAt: next))
        XCTAssertNil(clock.check(at: start.addingTimeInterval(8), config: c))
        XCTAssertEqual(clock.check(at: reset, config: c), .recheck)
        XCTAssertNil(clock.check(at: reset.addingTimeInterval(1), config: c, recheckAt: reset))
        reading.short = WindowReading(usedPercent: 0, windowMinutes: 300, resetsAt: start.addingTimeInterval(18000))
        XCTAssertNil(OpeningClock.recheckAfterRead(reading, at: start))
        reading.weekly = WindowReading(usedPercent: 100, windowMinutes: 10080, resetsAt: reset)
        XCTAssertEqual(OpeningClock.recheckAfterRead(reading, at: start), reset)
        reading.readAt = reset
        reading.short = nil
        XCTAssertNil(OpeningClock.recheckAfterRead(reading, at: reset))
    }

    func testReadFailureBacksOffWithoutDuplicateChecks() throws {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        var c = AppConfig(), clock = OpeningClock(), settings = OpeningSettings()
        settings.mode = .automatic
        c.applyOpening(settings, continuation: false, at: start)
        XCTAssertEqual(clock.check(at: start, config: c), .recheck)
        let retry = OpeningClock.recheckAfterRead(nil, at: start)
        XCTAssertEqual(retry, start.addingTimeInterval(30))
        XCTAssertNil(clock.check(at: start.addingTimeInterval(1), config: c, recheckAt: retry))
        for second in 2..<30 { XCTAssertNil(clock.check(at: start.addingTimeInterval(Double(second)), config: c)) }
        XCTAssertEqual(clock.check(at: start.addingTimeInterval(30), config: c), .recheck)
        XCTAssertNil(clock.check(at: start.addingTimeInterval(31), config: c))
    }

    func testOnlyExplicitDelayCanRecheckMissedEligibleTarget() throws {
        let opening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        let target = opening.addingTimeInterval(18000)
        let late = opening.addingTimeInterval(15 * 60)
        var c = config([LocalTime(20)])
        c.strategy = StrategySelection(id: "targets")
        for mode in [nil, MissedOpening.skip, .delay] {
            var clock = OpeningClock()
            if let mode {
                var settings = OpeningSettings()
                settings.missed = mode
                c.applyOpening(settings, continuation: false, at: opening)
            }
            let expected: OpeningClock.Check? = mode == .delay ? .recheck : nil
            XCTAssertEqual(clock.check(at: late, config: c), expected)
            XCTAssertNil(clock.check(at: late.addingTimeInterval(1), config: c))
            clock = OpeningClock()
            XCTAssertNil(clock.check(at: opening.addingTimeInterval(-5), config: c))
            XCTAssertEqual(clock.check(at: late, config: c), expected)
            XCTAssertNil(clock.check(at: opening.addingTimeInterval(2 * 3600), config: c))
            XCTAssertFalse(OpeningClock.recheckDue(at: late, config: c, handledTargets: [target]))
            clock = OpeningClock()
            XCTAssertNil(clock.check(at: opening.addingTimeInterval(-1), config: c))
            XCTAssertEqual(clock.check(at: opening, config: c), .observed(target))
            XCTAssertNil(clock.check(at: opening.addingTimeInterval(1), config: c))
            XCTAssertEqual(clock.check(at: opening.addingTimeInterval(3), config: c, recheckAt: opening.addingTimeInterval(3)), expected)
        }
    }

    func testBusyWorkerRetainsObservedTargetOnlyWhileContinuouslyArmed() throws {
        let opening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T20:00:00Z"))
        var c = config([LocalTime(20)]), clock = OpeningClock()
        var settings = OpeningSettings()
        settings.missed = .skip
        c.applyOpening(settings, continuation: false, at: opening)
        XCTAssertNil(clock.check(at: opening.addingTimeInterval(-1), config: c))
        XCTAssertNil(clock.check(at: opening, config: c, busy: true))
        var interrupted = clock
        XCTAssertNil(interrupted.check(at: opening.addingTimeInterval(60), config: c))
        XCTAssertEqual(clock.check(at: opening.addingTimeInterval(2), config: c)?.expectedTarget, opening.addingTimeInterval(18000))
        XCTAssertNil(clock.check(at: opening.addingTimeInterval(3), config: c))
    }

    func testImportedFlagsDontAuthorizeEvenAfterReadingState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("smoo grants \(UUID())")
        let store = ConfigStore(directory: root)
        var c = config([LocalTime(20)])
        c.automation.backgroundRequests = true; c.automation.autoContinue = true
        c.automation.ruleVersion = AutomationConsent.currentRuleVersion; c.automation.autoContinueSince = Date()
        XCTAssertFalse(store.windowsGrants(for: c).opening)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let salt = try store.installSalt()
        c.automation.windowsOpeningInstallation = salt
        XCTAssertTrue(store.windowsGrants(for: c).opening); XCTAssertFalse(store.windowsGrants(for: c).continuation)
        c.automation.windowsContinuationInstallation = salt
        _ = try store.update(by: "test") { $0 = c }
        XCTAssertTrue(store.windowsGrants(for: try store.load()).continuation)
        let other = ConfigStore(directory: root.appendingPathComponent("another installation"))
        _ = try other.installSalt()
        XCTAssertFalse(other.windowsGrants(for: c).opening); XCTAssertFalse(other.windowsGrants(for: c).continuation)
        try Data("invalid".utf8).write(to: store.stateURL)
        XCTAssertFalse(store.windowsGrants(for: c).opening); XCTAssertFalse(store.windowsGrants(for: c).continuation)
    }
}
