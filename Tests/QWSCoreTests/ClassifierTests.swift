import XCTest
@testable import QWSCore

/// Numbers come from the measured read-only probe on 2026-12-15 (codex-cli 0.177.4, Plus).
final class ClassifierTests: XCTestCase {
    func reading(_ readAt: TimeInterval, used: Double = 0, resets: TimeInterval?, minutes: Int = 300, tag: String? = "a") -> QuotaReading {
        QuotaReading(readAt: Date(timeIntervalSince1970: readAt),
                     short: WindowReading(usedPercent: used, windowMinutes: minutes, resetsAt: resets.map { Date(timeIntervalSince1970: $0) }),
                     weekly: WindowReading(usedPercent: 14, windowMinutes: 10_080, resetsAt: Date(timeIntervalSince1970: 1_797_849_569)),
                     accountTag: tag)
    }

    func testSingleFloatingReadIsUnconfirmedUnanchored() {
        let v = WindowClassifier.classify(latest: reading(1_797_275_813, resets: 1_797_293_813))
        XCTAssertEqual(v.phase, .unanchored)
        XCTAssertFalse(v.confirmed)
        XCTAssertEqual(v.evidence, "unanchored.single_read")
    }

    func testMeasuredFloatingSeriesConfirmsUnanchored() {
        // Two of the four measured reads, 47 s apart; resetsAt moved with the wall clock.
        let first = reading(1_797_275_828, resets: 1_797_293_828)
        let second = reading(1_797_275_875, resets: 1_797_293_875)
        let v = WindowClassifier.classify(latest: second, previous: first)
        XCTAssertEqual(v.phase, .unanchored)
        XCTAssertTrue(v.confirmed)
        XCTAssertEqual(v.evidence, "unanchored.floating_reset")
    }

    /// Real sequence of 2026-12-24: last read of the old window at 09:56:21 (resets 10:00:37), first read after the
    /// reset at 10:00:41 (floating, resets 15:00:41). The old read must not be used for confirmation.
    func testReadFromExpiredWindowIsIgnored() {
        let oldWindow = reading(1_797_965_781, resets: 1_797_966_037)              // 09:56:21, resets 10:00:37
        let afterReset = reading(1_797_966_041, resets: 1_797_966_041 + 18_000)    // 10:00:41, floating
        let v = WindowClassifier.classify(latest: afterReset, previous: oldWindow)
        XCTAssertEqual(v.phase, .unanchored)
        XCTAssertFalse(v.confirmed, "one read of the new state; the executor confirms with its own two reads")
        XCTAssertEqual(v.evidence, "unanchored.single_read")
    }

    func testFixedResetWithZeroUsageIsActive() {
        let first = reading(1_000, resets: 1_000 + 18_000)
        let second = reading(1_040, resets: 1_000 + 18_000)
        let v = WindowClassifier.classify(latest: second, previous: first)
        XCTAssertEqual(v.phase, .active)
        XCTAssertTrue(v.confirmed)
        XCTAssertEqual(v.anchoredAt, Date(timeIntervalSince1970: 1_000))
    }

    func testUsageOrShrinkingLeadMeansActive() {
        XCTAssertEqual(WindowClassifier.classify(latest: reading(1_000, used: 3, resets: 1_000 + 18_000)).phase, .active)
        let v = WindowClassifier.classify(latest: reading(1_000, used: 0, resets: 1_000 + 17_000))
        XCTAssertEqual(v.phase, .active)
        XCTAssertTrue(v.confirmed)
    }

    /// Review 12-26: an expired, 100 %-used read must not be enough to send.
    func testPassedResetIsUnanchoredButNotConfirmed() {
        let v = WindowClassifier.classify(latest: reading(20_000, used: 100, resets: 19_000))
        XCTAssertEqual(v.phase, .unanchored)
        XCTAssertFalse(v.confirmed)
        XCTAssertEqual(v.evidence, "unanchored.reset_passed")
    }

    func testNoShortWindowAndMissingReset() {
        let none = QuotaReading(readAt: Date(timeIntervalSince1970: 0), short: nil, weekly: nil)
        XCTAssertEqual(WindowClassifier.classify(latest: none).phase, .notApplicable)
        XCTAssertEqual(WindowClassifier.classify(latest: reading(0, resets: nil)).phase, .unknown)
    }

    func testAccountSwitchIgnoresPreviousRead() {
        let first = reading(1_000, resets: 19_000, tag: "a")
        let second = reading(1_040, resets: 19_040, tag: "b")
        XCTAssertFalse(WindowClassifier.classify(latest: second, previous: first).confirmed)
    }

    func testTooCloseReadsDoNotConfirm() {
        let first = reading(1_000, resets: 19_000)
        let second = reading(1_005, resets: 19_005)
        XCTAssertFalse(WindowClassifier.classify(latest: second, previous: first).confirmed)
    }

    /// v2: contradictory readings are "unknown", never a reason to act.
    func testContradictoryReadingsAreUnknown() {
        // Floating reset 500 minutes ahead for a 300-minute window.
        let far = reading(1_000, resets: 1_000 + 500 * 60)
        XCTAssertEqual(WindowClassifier.classify(latest: far).phase, .unknown)
        XCTAssertEqual(WindowClassifier.classify(latest: far).evidence, "unknown.reset_too_far")
        // "Limit reached" while the window floats empty.
        var reached = reading(1_000, resets: 1_000 + 18_000)
        reached.limitReached = true
        XCTAssertEqual(WindowClassifier.classify(latest: reached).phase, .unknown)
        XCTAssertEqual(WindowClassifier.classify(latest: reached).evidence, "unknown.limit_reached")
        // Another pool.
        var other = reading(1_000, resets: 1_000 + 18_000)
        other.pool = "other"
        XCTAssertEqual(WindowClassifier.classify(latest: other).phase, .unknown)
        // An explicit codex pool is fine.
        var codex = reading(1_000, resets: 1_000 + 18_000)
        codex.pool = "codex"
        XCTAssertEqual(WindowClassifier.classify(latest: codex).phase, .unanchored)
    }

    func testAssignWindowsByDuration() {
        let (s, w) = QuotaReading.assign(windows: [
            WindowReading(usedPercent: 1, windowMinutes: 10_080, resetsAt: nil),
            WindowReading(usedPercent: 2, windowMinutes: 300, resetsAt: nil),
        ])
        XCTAssertEqual(s?.windowMinutes, 300)
        XCTAssertEqual(w?.windowMinutes, 10_080)
        let (s2, w2) = QuotaReading.assign(windows: [WindowReading(usedPercent: 1, windowMinutes: 10_080, resetsAt: nil)])
        XCTAssertNil(s2)
        XCTAssertNotNil(w2)
    }
}
