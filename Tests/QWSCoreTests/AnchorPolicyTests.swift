import XCTest
@testable import QWSCore

final class AnchorPolicyTests: XCTestCase {
    let window: TimeInterval = 300 * 60
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func attempt(_ offset: TimeInterval, _ status: AnchorStatus) -> AnchorAttempt {
        var a = AnchorAttempt(trigger: .scheduled, reasonCode: "t", startedAt: t0.addingTimeInterval(offset))
        a.status = status
        return a
    }

    func testEmptyLedgerAllows() {
        XCTAssertNil(AnchorPolicy.blockReason(AnchorLedger(), now: t0, windowLength: window))
    }

    func testInFlightBlocksAndStaleBecomesAbandoned() {
        var ledger = AnchorLedger(attempts: [attempt(-60, .sending)])
        XCTAssertEqual(AnchorPolicy.blockReason(ledger, now: t0, windowLength: window)?.code, "executor.in_flight")
        XCTAssertFalse(AnchorPolicy.expireStale(&ledger, now: t0))
        XCTAssertTrue(AnchorPolicy.expireStale(&ledger, now: t0.addingTimeInterval(20 * 60)))
        XCTAssertEqual(ledger.attempts[0].status, .abandoned)
        // Abandoned still counts toward the cap / backoff, so it is not silently re-sent right away.
        XCTAssertEqual(AnchorPolicy.blockReason(ledger, now: t0.addingTimeInterval(5 * 60), windowLength: window)?.code, "executor.backoff")
    }

    func testRecentlyConfirmedBlocksUntilWindowEnds() {
        let ledger = AnchorLedger(attempts: [attempt(-3600, .confirmed)])
        XCTAssertEqual(AnchorPolicy.blockReason(ledger, now: t0, windowLength: window)?.code, "executor.recently_confirmed")
        XCTAssertNil(AnchorPolicy.blockReason(ledger, now: t0.addingTimeInterval(4 * 3600 + 60), windowLength: window))
    }

    func testBackoffThenCap() {
        let one = AnchorLedger(attempts: [attempt(-5 * 60, .notCounted)])
        XCTAssertEqual(AnchorPolicy.blockReason(one, now: t0, windowLength: window)?.code, "executor.backoff")
        XCTAssertNil(AnchorPolicy.blockReason(one, now: t0.addingTimeInterval(6 * 60), windowLength: window))
        let two = AnchorLedger(attempts: [attempt(-40 * 60, .notCounted), attempt(-20 * 60, .failed)])
        XCTAssertEqual(AnchorPolicy.blockReason(two, now: t0, windowLength: window)?.code, "executor.attempt_cap")
        XCTAssertNil(AnchorPolicy.blockReason(two, now: t0.addingTimeInterval(5 * 3600), windowLength: window))
    }

    func testOnlyContinuationFailuresPermanentlyOccupyTheirTarget() {
        var ordinary = attempt(-900, .failed)
        ordinary.targetAt = t0
        var refused = ordinary
        refused.reasonCode = "continue.at_opening" // Also applies to ledgers written by older builds.
        XCTAssertFalse(ordinary.occupiesTarget)
        XCTAssertTrue(refused.occupiesTarget)
        XCTAssertEqual(refused.status, .failed)
        XCTAssertNil(AnchorPolicy.blockReason(AnchorLedger(attempts: [refused]), now: t0, windowLength: window))
    }

    func testAutomaticClaimNeedsAnInterveningRealResetNotElapsedTime() {
        var claim = AnchorAttempt(trigger: .scheduled, reasonCode: "automatic.open", startedAt: t0, accountTag: "a")
        let first = t0.addingTimeInterval(2 * window)
        func blocked(_ history: [HistorySample] = [], automatic: Bool = true, account: String = "a") -> Bool {
            AnchorPolicy.idleBlockReason(.init(attempts: [claim]), accountTag: account, automatic: automatic,
                                         firstReadAt: first, history: history) != nil
        }
        for status in [AnchorStatus.sending, .abandoned, .unverified, .notCounted] {
            claim.status = status
            XCTAssertTrue(blocked())
            XCTAssertTrue(blocked(automatic: false), "changing mode does not create a new idle period")
            XCTAssertFalse(blocked(account: "b"))
        }
        var sample = HistorySample(reading: QuotaReading(readAt: first.addingTimeInterval(-window),
            short: WindowReading(usedPercent: 0, windowMinutes: 300, resetsAt: first), weekly: nil,
            planType: "plus", accountType: "chatgpt", accountTag: "a", pool: "codex"), strategy: nil, paused: false)
        XCTAssertTrue(blocked([sample]), "a floating reset passing does not release a claim")
        sample.reading.short?.usedPercent = 1
        XCTAssertFalse(blocked([sample]))
        sample.reading.accountTag = "other"
        XCTAssertTrue(blocked([sample]))
        sample.reading.accountTag = "a"
        sample.reading.pool = "other"
        XCTAssertTrue(blocked([sample]))
        sample.reading.pool = "codex"
        sample.reading.short?.resetsAt = first.addingTimeInterval(1)
        XCTAssertTrue(blocked([sample]), "both idle reads must follow the reset")
        claim.status = .failed
        XCTAssertFalse(blocked())
        claim.reasonCode = AnchorAttempt.continuationReason
        XCTAssertTrue(blocked(), "even a refused continuation occupies this opening")
    }

    func testLedgerTrimsAndUpdates() {
        var ledger = AnchorLedger()
        for i in 0..<(AnchorLedger.keep + 5) { ledger.append(attempt(Double(i), .confirmed)) }
        XCTAssertEqual(ledger.attempts.count, AnchorLedger.keep)
        let id = ledger.last!.id
        ledger.update(id) { $0.status = .failed }
        XCTAssertEqual(ledger.last?.status, .failed)
    }

    // MARK: Verifier

    func view(_ phase: WindowPhase, confirmed: Bool = true, resets: Date? = nil) -> ShortWindowView {
        ShortWindowView(phase: phase, confirmed: confirmed, resetsAt: resets, usedPercent: 0, observedAt: t0, evidence: "t")
    }

    func testVerifier() {
        let from = t0, to = t0.addingTimeInterval(8)
        XCTAssertEqual(AnchorVerifier.verdict(view(.active, resets: t0.addingTimeInterval(window + 4)), sentFrom: from, sentTo: to, tolerance: 180),
                       .confirmed(resetsAt: t0.addingTimeInterval(window + 4)))
        XCTAssertEqual(AnchorVerifier.verdict(view(.active, resets: t0.addingTimeInterval(window - 3600)), sentFrom: from, sentTo: to, tolerance: 180),
                       .preempted(resetsAt: t0.addingTimeInterval(window - 3600)))
        XCTAssertEqual(AnchorVerifier.verdict(view(.unanchored), sentFrom: from, sentTo: to, tolerance: 180), .notCounted)
        XCTAssertEqual(AnchorVerifier.verdict(view(.unanchored, confirmed: false), sentFrom: from, sentTo: to, tolerance: 180), .pending)
        XCTAssertEqual(AnchorVerifier.verdict(view(.active, confirmed: false, resets: t0.addingTimeInterval(window)), sentFrom: from, sentTo: to, tolerance: 180), .pending)
        XCTAssertEqual(AnchorVerifier.verdict(view(.unknown), sentFrom: from, sentTo: to, tolerance: 180), .pending)
    }

    func testLedgerPersistenceAndExecutorLock() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-anchor-\(UUID().uuidString)", isDirectory: true)
        let store = ConfigStore(directory: dir)
        try store.updateAnchorLedger { $0.append(self.attempt(0, .confirmed)) }
        XCTAssertEqual(store.loadAnchorLedger().attempts.count, 1)
        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.anchorsURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
        let first = try XCTUnwrap(store.tryAcquireExecutorLock())
        XCTAssertNil(store.tryAcquireExecutorLock(), "second holder must be refused")
        first.release()
        XCTAssertNotNil(store.tryAcquireExecutorLock())
        let sandbox = try store.anchorSandboxDirectory()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.path))
    }
}
