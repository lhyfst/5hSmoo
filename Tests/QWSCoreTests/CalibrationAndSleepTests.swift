import XCTest
@testable import QWSCore

final class UsageCalibrationTests: XCTestCase {
    func reading(_ t: TimeInterval, used: Double, resets: TimeInterval?) -> QuotaReading {
        QuotaReading(readAt: Date(timeIntervalSince1970: t),
                     short: WindowReading(usedPercent: used, windowMinutes: 300, resetsAt: resets.map { Date(timeIntervalSince1970: $0) }),
                     weekly: nil)
    }

    /// The four readings actually taken on 2026-12-15 from 03:40:45 to 03:53:05 inside one window.
    func testMeasuredSeries() {
        let base: TimeInterval = 1_797_274_845
        let readings = [
            reading(base, used: 20, resets: 1_797_291_963),
            reading(base + 20, used: 20, resets: 1_797_291_963),
            reading(base + 46, used: 20, resets: 1_797_291_963),
            reading(base + 740, used: 24, resets: 1_797_291_963),
        ]
        let est = try! XCTUnwrap(UsageCalibration.estimate(readings: readings))
        XCTAssertEqual(est.spanMinutes, 740 / 60, accuracy: 0.1)
        XCTAssertEqual(est.percentPerHour, 4 / (740 / 3600), accuracy: 0.2)
        XCTAssertEqual(est.hoursPerFullWindow, 100 / (4 / (740 / 3600)), accuracy: 0.05)
        XCTAssertEqual(est.samples, 4)
        let suggested = try! XCTUnwrap(UsageCalibration.suggestedHeavyHours(est))
        XCTAssertLessThan(suggested, est.hoursPerFullWindow, "suggestion is nudged down and clamped")
        XCTAssertGreaterThanOrEqual(suggested, 0.5)
    }

    func testNeedsTwoPointsInOneWindow() {
        let a = reading(1_000, used: 10, resets: 20_000)
        XCTAssertNil(UsageCalibration.estimate(readings: [a]))
        XCTAssertNil(UsageCalibration.estimate(readings: []))
        // Different windows: usage resets, so no rate can be inferred.
        XCTAssertNil(UsageCalibration.estimate(readings: [a, reading(9_000, used: 5, resets: 30_000)]))
        // Same window but usage went down (should not happen) — ignored rather than guessed.
        XCTAssertNil(UsageCalibration.estimate(readings: [reading(1_000, used: 30, resets: 20_000), reading(5_000, used: 10, resets: 20_000)]))
    }

    func testTinySpanIsRejected() {
        XCTAssertNil(UsageCalibration.estimate(readings: [reading(1_000, used: 10, resets: 20_000), reading(1_060, used: 11, resets: 20_000)]))
    }

    func testSuggestionClampsToParameterRange() {
        let slow = UsageCalibration.Estimate(percentPerHour: 1, hoursPerFullWindow: 100, spanMinutes: 600, samples: 9, observedAt: Date())
        XCTAssertEqual(UsageCalibration.suggestedHeavyHours(slow), 5)
        let fast = UsageCalibration.Estimate(percentPerHour: 400, hoursPerFullWindow: 0.25, spanMinutes: 60, samples: 9, observedAt: Date())
        XCTAssertEqual(UsageCalibration.suggestedHeavyHours(fast), 0.5)
    }
}

final class RuntimeStateTests: XCTestCase {
    func testSleepWindowAndMissedAnchor() {
        var state = RuntimeState()
        let planned = Date(timeIntervalSince1970: 10_000)
        state.notePlannedAnchor(planned)
        state.beginSleep(at: Date(timeIntervalSince1970: 9_000))
        // Still asleep: nothing is decided yet.
        XCTAssertNil(state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: 9_500)))
        XCTAssertTrue(state.sleepWindows.last!.isOpen)
        state.endSleep(at: Date(timeIntervalSince1970: 12_000))
        let miss = state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: 12_100))
        XCTAssertEqual(miss?.plannedAt, planned)
        XCTAssertEqual(miss?.reason, "sleep")
        XCTAssertNil(state.plannedAnchor)
        XCTAssertEqual(state.missedAnchors.count, 1)
        // Only once.
        XCTAssertNil(state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: 12_200)))
    }

    func testAnchorWhileAwakeIsNotReportedAsMissed() {
        var state = RuntimeState()
        let planned = Date(timeIntervalSince1970: 10_000)
        state.notePlannedAnchor(planned)
        XCTAssertNil(state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: 10_500)), "passed while awake")
        XCTAssertEqual(state.plannedAnchor, planned)
        state.beginSleep(at: Date(timeIntervalSince1970: 20_000))
        state.endSleep(at: Date(timeIntervalSince1970: 21_000))
        XCTAssertNil(state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: 21_100)))
        XCTAssertTrue(state.missedAnchors.isEmpty, "a long-finished plan is stale, not a sleep miss")
        XCTAssertNil(state.plannedAnchor, "stale plans are dropped after an hour")
    }

    func testPlannedAnchorWriteSuppressionAndTrimming() {
        var state = RuntimeState()
        XCTAssertTrue(state.notePlannedAnchor(Date(timeIntervalSince1970: 10_000)))
        XCTAssertFalse(state.notePlannedAnchor(Date(timeIntervalSince1970: 10_030)), "within a minute: no disk churn")
        XCTAssertTrue(state.notePlannedAnchor(Date(timeIntervalSince1970: 10_600)))
        for i in 0..<10 {
            state.beginSleep(at: Date(timeIntervalSince1970: Double(i) * 100))
            state.endSleep(at: Date(timeIntervalSince1970: Double(i) * 100 + 50))
        }
        XCTAssertEqual(state.sleepWindows.count, 8)
        for i in 0..<7 {
            state.notePlannedAnchor(Date(timeIntervalSince1970: Double(100_000 + i * 100)))
            state.beginSleep(at: Date(timeIntervalSince1970: Double(99_000 + i * 1_000)))
            state.endSleep(at: Date(timeIntervalSince1970: Double(99_500 + i * 1_000)))
            state.reconcileMissedAnchor(now: Date(timeIntervalSince1970: Double(99_600 + i * 1_000)))
        }
        XCTAssertEqual(state.missedAnchors.count, 5)
    }

    func testDecodingOlderStateFile() throws {
        let legacy = #"{"recentReadings": [], "installSalt": "abc"}"#
        let state = try JSONDecoder().decode(RuntimeState.self, from: Data(legacy.utf8))
        XCTAssertEqual(state.installSalt, "abc")
        XCTAssertTrue(state.sleepWindows.isEmpty)
        XCTAssertNil(state.plannedAnchor)
    }
}
