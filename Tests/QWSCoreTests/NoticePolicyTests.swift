import XCTest
@testable import QWSCore

final class NoticePolicyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func reading(_ offset: TimeInterval, short: Double, resetsIn: TimeInterval, weekly: Double = 20) -> QuotaReading {
        let at = t0.addingTimeInterval(offset)
        return QuotaReading(readAt: at, short: WindowReading(usedPercent: short, windowMinutes: 300, resetsAt: at.addingTimeInterval(resetsIn)),
                            weekly: WindowReading(usedPercent: weekly, windowMinutes: 10_080, resetsAt: at.addingTimeInterval(86_400)),
                            accountType: "chatgpt")
    }

    func input(_ r: QuotaReading?, failed: Bool = false, enabled: Bool = true, automation: Bool = true,
               runtimeMissing: Bool = false, account: String? = "chatgpt", attempts: [AnchorAttempt] = []) -> NoticeInput {
        NoticeInput(now: r?.readAt ?? t0, notificationsEnabled: enabled, automationOn: automation, reading: r, readFailed: failed,
                    runtimeMissing: runtimeMissing, accountType: account, attempts: attempts)
    }

    func testNormalOperationIsSilent() {
        var m = NoticeMemory()
        for i in 0..<30 {
            XCTAssertTrue(NoticePolicy.evaluate(input(reading(Double(i) * 600, short: Double(i), resetsIn: 3600)), memory: &m).isEmpty)
        }
    }

    /// User decision 2026-12-25: running out and getting the quota back is normal — no notification.
    func testRunningOutAndRecoveringIsSilent() {
        var m = NoticeMemory()
        XCTAssertTrue(NoticePolicy.evaluate(input(reading(0, short: 100, resetsIn: 1800)), memory: &m).isEmpty)
        XCTAssertTrue(NoticePolicy.evaluate(input(reading(1810, short: 0, resetsIn: 18_000)), memory: &m).isEmpty)
    }

    func testDisabledNotificationsShowNothingButStillDeduplicate() {
        var m = NoticeMemory()
        XCTAssertTrue(NoticePolicy.evaluate(input(nil, failed: true, enabled: false, runtimeMissing: true), memory: &m).isEmpty)
        XCTAssertTrue(m.active.contains("runtime"))
    }

    func testReadFailuresNotifyOnceAfterThresholdAndResetOnSuccess() {
        var m = NoticeMemory()
        var shown = 0
        for _ in 0..<(NoticePolicy.readFailureThreshold + 5) {
            shown += NoticePolicy.evaluate(input(nil, failed: true), memory: &m).count
        }
        XCTAssertEqual(shown, 1)
        _ = NoticePolicy.evaluate(input(reading(0, short: 0, resetsIn: 3600)), memory: &m)
        XCTAssertEqual(m.consecutiveReadFailures, 0)
        XCTAssertFalse(m.active.contains("read_failing"))
        for _ in 0..<(NoticePolicy.readFailureThreshold - 1) {
            XCTAssertTrue(NoticePolicy.evaluate(input(nil, failed: true), memory: &m).isEmpty)
        }
    }

    func testSetupProblemsOnlyWhenAutomationIsOn() {
        var m = NoticeMemory()
        XCTAssertTrue(NoticePolicy.evaluate(input(nil, failed: true, automation: false, runtimeMissing: true), memory: &m).isEmpty)
        XCTAssertEqual(NoticePolicy.evaluate(input(nil, failed: true, runtimeMissing: true), memory: &m).map(\.key), ["runtime"])
        XCTAssertTrue(NoticePolicy.evaluate(input(nil, failed: true, runtimeMissing: true), memory: &m).isEmpty, "not repeated")
        var m2 = NoticeMemory()
        XCTAssertEqual(NoticePolicy.evaluate(input(reading(0, short: 0, resetsIn: 3600), account: "apiKey"), memory: &m2).map(\.key), ["account"])
        XCTAssertTrue(NoticePolicy.evaluate(input(reading(600, short: 0, resetsIn: 3000), account: "apiKey"), memory: &m2).isEmpty)
        _ = NoticePolicy.evaluate(input(reading(1200, short: 0, resetsIn: 3000)), memory: &m2)
        XCTAssertFalse(m2.active.contains("account"))
    }

    func attempt(_ offset: TimeInterval, _ status: AnchorStatus) -> AnchorAttempt {
        var a = AnchorAttempt(trigger: .scheduled, reasonCode: "t", startedAt: t0.addingTimeInterval(offset))
        a.status = status
        return a
    }

    func testAnchorFailingNeedsTwoInARowAndClearsOnSuccess() {
        var m = NoticeMemory()
        let r = reading(0, short: 0, resetsIn: 3600)
        XCTAssertTrue(NoticePolicy.evaluate(input(r, attempts: [attempt(-9000, .confirmed), attempt(-600, .failed)]), memory: &m).isEmpty)
        let two = [attempt(-9000, .confirmed), attempt(-1200, .notCounted), attempt(-600, .failed)]
        XCTAssertEqual(NoticePolicy.evaluate(input(r, attempts: two), memory: &m).map(\.key), ["anchor_failing"])
        XCTAssertTrue(NoticePolicy.evaluate(input(r, attempts: two), memory: &m).isEmpty)
        XCTAssertTrue(NoticePolicy.evaluate(input(r, attempts: two + [attempt(0, .confirmed)]), memory: &m).isEmpty)
        XCTAssertFalse(m.active.contains("anchor_failing"))
        XCTAssertTrue(NoticePolicy.evaluate(input(r, attempts: two + [attempt(-100, .sending)]), memory: &m).count == 1,
                      "an in-flight attempt neither resolves nor hides a failing streak")
    }

    func testCorruptLedgerNotifiesOnceWhileAutomationIsOn() {
        var m = NoticeMemory()
        var i = input(reading(0, short: 0, resetsIn: 3600))
        i.ledgerCorrupt = true
        XCTAssertEqual(NoticePolicy.evaluate(i, memory: &m).map(\.key), ["ledger_corrupt"])
        XCTAssertTrue(NoticePolicy.evaluate(i, memory: &m).isEmpty)
        i.ledgerCorrupt = false
        _ = NoticePolicy.evaluate(i, memory: &m)
        XCTAssertFalse(m.active.contains("ledger_corrupt"))
    }

    func testMemoryDecodesFromOlderState() throws {
        let state = try JSONDecoder().decode(RuntimeState.self, from: Data(#"{"installSalt":"x"}"#.utf8))
        XCTAssertEqual(state.notices, NoticeMemory())
    }
}
