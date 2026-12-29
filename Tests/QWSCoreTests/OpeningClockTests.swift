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
