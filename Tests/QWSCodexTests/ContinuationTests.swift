import XCTest
@testable import QWSCodex
@testable import QWSCore

/// Launch scope 12-26 §2: continue interrupted conversations once after a verified 5-hour recovery.
final class FakeGateway: ThreadGateway, @unchecked Sendable {
    var threads: [ThreadCandidate]
    var started: [(String, String)] = []
    var startError: Error?
    /// Applied to a thread when it is re-checked just before sending (e.g. the user continued meanwhile).
    var onRecheck: ((inout ThreadCandidate) -> Void)?

    init(_ threads: [ThreadCandidate]) { self.threads = threads }

    func listCandidates(since: Date, maxThreads: Int) throws -> (threads: [ThreadCandidate], incomplete: Bool) {
        (Array(threads.prefix(maxThreads)), threads.count > maxThreads)
    }

    func lastTurn(threadId: String) throws -> ThreadCandidate? {
        guard var t = threads.first(where: { $0.threadId == threadId }) else { return nil }
        onRecheck?(&t)
        return t
    }

    func startContinuation(threadId: String, text: String, clientMessageId: String, authorize: () -> Bool) throws -> String {
        guard authorize() else { throw ContinuationCancelled() }
        if let startError { throw startError }
        started.append((threadId, text))
        if let i = threads.firstIndex(where: { $0.threadId == threadId }) {
            threads[i].lastTurnId = "cont-\(threadId)"
            threads[i].lastTurnStatus = "inProgress"
        }
        return "cont-\(threadId)"
    }
}

final class ContinuationTests: XCTestCase {
    var dir: URL!
    var store: ConfigStore!
    var world: FakeWorld!
    var sender: FakeSender!
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return c }()
    func at(_ h: Int, _ m: Int = 0, day: Int = 4) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))! }

    /// Night scenario: 22:00 window starts, 02:00 the task stops on the 5-hour limit, the window ends 03:00.
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-cont-\(UUID().uuidString)")
        store = ConfigStore(directory: dir)
        world = FakeWorld(now: at(6, day: 5))
        sender = FakeSender(world: world)
        try store.update(by: "t") {
            $0.strategy = StrategySelection(id: "targets")
            $0.automation.backgroundRequests = true
            $0.automation.ruleVersion = AutomationConsent.currentRuleVersion
            $0.automation.autoContinue = true
            $0.automation.autoContinueHours = 24
            $0.automation.autoContinueSince = self.at(12)
            // A late final window ended at 03:00. Explicitly mark the next 06:00 pre-open and 11:00 relay.
            $0.plan.timeZoneIdentifier = "Asia/Shanghai"
            $0.upsertProfile(RefreshProfile(name: "p", refreshTimes: [LocalTime(2), LocalTime(11), LocalTime(16), LocalTime(21)],
                                            continueAt: [LocalTime(6), LocalTime(11)]), activate: true)
        }
        // History: the short window ending 03:00 was seen exhausted at 02:00, weekly had room.
        let reset = at(3, 0, day: 5)
        try store.appendHistory(HistorySample(reading: QuotaReading(readAt: at(2, 0, day: 5),
                                                                    short: WindowReading(usedPercent: 100, windowMinutes: 300, resetsAt: reset),
                                                                    weekly: WindowReading(usedPercent: 40, windowMinutes: 10_080, resetsAt: at(0, day: 9)),
                                                                    ordinaryUsageAllowed: true, limitReached: true, planType: "plus",
                                                                    accountType: "chatgpt", accountTag: "acct", pool: "codex"),
                                              strategy: nil, paused: false))
    }

    func interrupted(_ id: String, at time: Date, error: String = "usageLimitExceeded", status: String = "failed",
                     cwd: String? = nil) -> ThreadCandidate {
        ThreadCandidate(threadId: id, cwd: cwd, lastTurnId: "turn-\(id)", lastTurnStatus: status, lastTurnError: error, lastTurnEndedAt: time)
    }

    @discardableResult
    func dispatch(_ g: FakeGateway, trigger: AnchorTrigger = .scheduled, dryRun: Bool = false) -> AnchorRunResult {
        let w = world!
        return AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender, continuationGateway: g,
                              now: { w.now }, sleep: { w.advance($0) }).run(trigger: trigger, dryRun: dryRun)
    }

    func testNightEndAndRecoveryDoNotConsumeTheMarkedMorningOpening() throws {
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5)), interrupted("b", at: at(1, 58, day: 5))])
        for h in [0, 2, 3] { // midnight, bare end, late actual recovery
            world.now = at(h, day: 5)
            XCTAssertNil(dispatch(g).attempt)
            XCTAssertTrue(store.loadContinuationLedger().processedRecoveries.isEmpty)
            XCTAssertTrue(g.started.isEmpty)
            XCTAssertEqual(sender.sends, 0)
        }
        world.now = at(6, day: 5)
        let attempt = try XCTUnwrap(dispatch(g).attempt)
        XCTAssertEqual(attempt.targetAt, at(11, day: 5))
        XCTAssertTrue(attempt.occupiesTarget, "never fall back even if a successful turn is not yet metered")
        XCTAssertEqual(store.loadContinuationLedger().lastRun?.started, 2)
        XCTAssertEqual(g.started.map(\.0).sorted(), ["a", "b"])
        XCTAssertEqual(g.started.first?.1, ContinuationPlanner.message)
        world.now = at(6, 15, day: 5)
        XCTAssertNil(dispatch(g).attempt, "target stays handled across a restart")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(g.started.count, 2)
        let raw = try String(contentsOf: store.continuationsURL, encoding: .utf8)
        XCTAssertFalse(raw.contains(ContinuationPlanner.message))
    }

    func testExcludesWeeklyRateLimitUserStopAndOtherErrors() throws {
        let g = FakeGateway([
            interrupted("rate", at: at(2, 0, day: 5), error: "rateLimitExceeded"),
            interrupted("stop", at: at(2, 0, day: 5), error: "", status: "interrupted"),
            interrupted("net", at: at(2, 0, day: 5), error: "httpConnectionFailed"),
            ThreadCandidate(threadId: "done", lastTurnId: "t", lastTurnStatus: "completed", lastTurnError: nil, lastTurnEndedAt: at(2, 0, day: 5)),
            ThreadCandidate(threadId: "busy", lastTurnId: "t", lastTurnStatus: "failed", lastTurnError: "usageLimitExceeded",
                            lastTurnEndedAt: at(2, 0, day: 5), busy: true),
            ThreadCandidate(threadId: "sub", lastTurnId: "t", lastTurnStatus: "failed", lastTurnError: "usageLimitExceeded",
                            lastTurnEndedAt: at(2, 0, day: 5), nonInteractive: true),
        ])
        g.threads[1].lastTurnError = nil
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(run.started, 0)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(Set(run.skipped.map(\.code)), ["continue.other_error", "continue.user_stopped", "continue.resolved",
                                                      "continue.busy", "continue.not_interactive"])
    }

    func testWeeklyLimitIsNotContinued() throws {
        // Rebuild history: weekly was exhausted too.
        let reset = at(3, 0, day: 5)
        try FileManager.default.removeItem(at: store.historyURL)
        try store.appendHistory(HistorySample(reading: QuotaReading(readAt: at(2, 0, day: 5),
                                                                    short: WindowReading(usedPercent: 100, windowMinutes: 300, resetsAt: reset),
                                                                    weekly: WindowReading(usedPercent: 100, windowMinutes: 10_080, resetsAt: at(0, day: 9)),
                                                                    ordinaryUsageAllowed: true, limitReached: true, planType: "plus",
                                                                    accountType: "chatgpt", accountTag: "acct", pool: "codex"),
                                              strategy: nil, paused: false))
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(run.started, 0)
        XCTAssertEqual(run.skipped.map(\.code), ["continue.weekly_limit"])
    }

    func testLookBackWindowAndNoEvidence() throws {
        try store.update(by: "t") { $0.automation.autoContinueHours = 4 }
        let g = FakeGateway([interrupted("old", at: at(1, 30, day: 5)), interrupted("recent", at: at(2, 30, day: 5)),
                             interrupted("noev", at: at(23, 0, day: 4))])
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(g.started.map(\.0), ["recent"])
        XCTAssertTrue(run.skipped.contains { $0.code == "continue.outside_window" })
    }

    func testAlreadyContinuedByUserOrChangedMeanwhileIsSkipped() throws {
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        g.onRecheck = { $0.lastTurnId = "user-turn"; $0.lastTurnStatus = "completed" }
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(run.started, 0)
        XCTAssertEqual(run.skipped.map(\.code), ["continue.changed_meanwhile"])
    }

    func testOffPausedAccountChangeAndSwitchedOnAfterRecovery() throws {
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        let cases: [(inout AppConfig) -> Void] = [
            { $0.automation.backgroundRequests = false }, { $0.automation.ruleVersion = 0 },
            { $0.paused = true }, { $0.strategy = StrategySelection(id: "natural") },
        ]
        for change in cases {
            try setUpWithError()
            try store.update(by: "t") { change(&$0) }
            XCTAssertNil(dispatch(g).attempt)
            XCTAssertEqual(sender.sends, 0)
            XCTAssertTrue(g.started.isEmpty)
        }
        try setUpWithError()
        try store.update(by: "t") { $0.automation.autoContinueSince = self.at(4, day: 5) }
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty, "do not reach back to recoveries from before consent")
        XCTAssertEqual(sender.sends, 1)
        try setUpWithError()
        world.tags = ["acct", "acct", "other"] // switch between opening preflight and turn/start
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 0)
    }

    func testUnknownOutcomeIsNeverResentAndOwnContinuationIsNotChained() throws {
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        g.startError = AppServerError.timeout("turn/start")
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(run.skipped.map(\.code), ["continue.unverified"])
        let ledger = store.loadContinuationLedger()
        XCTAssertTrue(ledger.answered(account: "acct", thread: "a", turn: "turn-a"), "unknown occupies the failed turn")
        XCTAssertEqual(store.loadAnchorLedger().last?.status, .unverified)
        world.now = at(6, 15, day: 5)
        dispatch(g)
        XCTAssertEqual(store.loadContinuationLedger().records.count, 1)
        XCTAssertEqual(sender.sends, 0, "the tiny request cannot be retried for an uncertain continuation")

        // Own continuation failing again on the next recovery is not continued again.
        var own = ContinuationLedger()
        own.append(ContinuationRecord(accountTag: "acct", threadId: "x", failedTurnId: "t0", recoveredAt: at(3, day: 5),
                                      exhaustedWindowReset: at(3, day: 5), startedAt: at(3, day: 5), status: .started))
        own.records[0].newTurnId = "turn-x"
        let d = ContinuationPlanner.plan(candidates: [interrupted("x", at: at(2, 0, day: 5))],
                                         recovery: RecoveryEvent(recoveredAt: at(3, day: 5), exhaustedWindowReset: at(3, day: 5), accountTag: "acct"),
                                         lookBackHours: 24,
                                         evidence: [ExhaustionEvidence(accountTag: "acct", windowReset: at(3, day: 5), seenAt: at(2, day: 5), weeklyHadRoom: true)],
                                         ledger: own)
        XCTAssertEqual(d, [.skip(interrupted("x", at: at(2, 0, day: 5)), code: "continue.own_continuation")])
    }

    func testRefusalUsesOpeningBackoffWithoutStackingATinyRequest() throws {
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        g.startError = AppServerError.rpc(code: "-32600", message: "")
        XCTAssertEqual(dispatch(g).attempt?.status, .failed)
        let ledger = store.loadContinuationLedger()
        XCTAssertEqual(ledger.lastRun?.skipped.map(\.code), ["continue.refused"])
        XCTAssertEqual(ledger.records.first?.note, "refused:-32600")
        XCTAssertTrue(ledger.processedRecoveries.isEmpty)
        XCTAssertNil(dispatch(g).attempt)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(store.loadContinuationLedger().records.count, 1)
        g.startError = nil
        world.now = at(11, day: 5)
        dispatch(g)
        XCTAssertEqual(g.started.count, 1, "the next marked relay may try the still-unanswered turn")
        XCTAssertEqual(sender.sends, 0)
    }

    /// Nothing is continued unless the window is marked in the plan (12-27: off by default, set per window).
    func testOnlyMarkedWindowsContinue() throws {
        try store.update(by: "t") {
            var p = $0.activeProfile!
            p.continueAt = [LocalTime(11)]
            $0.upsertProfile(p, activate: true)
        }
        let g = FakeGateway([interrupted("a", at: at(2, 0, day: 5))])
        XCTAssertEqual(dispatch(g).attempt?.status, .confirmed)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 1)
        XCTAssertTrue(store.loadContinuationLedger().processedRecoveries.isEmpty)
    }

    func testManualDryRunAndFlexibleCatchupDoNotContinue() throws {
        let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
        dispatch(g, dryRun: true)
        XCTAssertEqual(sender.sends, 0)
        dispatch(g, trigger: .manual)
        XCTAssertEqual(sender.sends, 1)
        XCTAssertTrue(g.started.isEmpty)
        try setUpWithError()
        world.now = at(6, 10, day: 5)
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty, "a flexible late opening is not consent for a late continuation")
        XCTAssertEqual(sender.sends, 1)
    }

    func testUserContinuesBetweenResumeAndSend() throws {
        let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
        var checks = 0
        g.onRecheck = { candidate in
            checks += 1
            if checks > 1 { candidate.lastTurnId = "user-finished"; candidate.lastTurnStatus = "completed" }
        }
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(store.loadContinuationLedger().lastRun?.skipped.map(\.code), ["continue.cancelled"])
    }

    func testStrictStrategyCutoffWinsEvenWithinConfirmationGrace() throws {
        try store.update(by: "t") { $0.strategy = StrategySelection(id: "targets-strict", parameters: ["toleranceMinutes": 1]) }
        let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
        g.onRecheck = { _ in self.world.advance(90) }
        XCTAssertNil(dispatch(g).attempt)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 0)
    }

    func testDeadlineAndAuthorizationAreRecheckedAfterListing() throws {
        for late in [true, false] {
            try setUpWithError()
            let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
            g.onRecheck = { _ in
                if late { self.world.advance(181) }
                else { _ = try? self.store.update(by: "t") { $0.automation.autoContinue = false } }
            }
            XCTAssertNil(dispatch(g).attempt)
            XCTAssertTrue(g.started.isEmpty)
            XCTAssertEqual(sender.sends, 0)
        }
    }

    func testOffSwitchFallsBackButCorruptLedgerFailsClosed() throws {
        let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
        try store.update(by: "t") { $0.automation.autoContinue = false }
        XCTAssertEqual(dispatch(g).attempt?.status, .confirmed)
        XCTAssertEqual(sender.sends, 1)
        XCTAssertTrue(g.started.isEmpty)
        try setUpWithError()
        try Data("broken".utf8).write(to: store.continuationsURL)
        XCTAssertEqual(dispatch(g).reason.code, "continue.ledger_corrupt")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertTrue(g.started.isEmpty)
    }

    func testNoContinuationBeforeRecovery() throws {
        // The current opening predates the first verified recovery (no real reset until 03:00).
        let g = FakeGateway([interrupted("a", at: at(2, day: 5))])
        try store.update(by: "t") {
            $0.upsertProfile(RefreshProfile(name: "early", refreshTimes: [LocalTime(7, 30)], continueAt: [LocalTime(2, 30)]), activate: true)
        }
        world.now = at(2, 30, day: 5)
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 1, "normal opening still obeys the independently confirmed idle state")
        XCTAssertTrue(store.loadContinuationLedger().processedRecoveries.isEmpty)
    }

    func testSameWorkspaceOnlyLatestStarts() throws {
        let g = FakeGateway([interrupted("old", at: at(1, 50, day: 5), cwd: "/tmp"), interrupted("new", at: at(2, 0, day: 5), cwd: "/tmp")])
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(g.started.map(\.0), ["new"])
        XCTAssertEqual(run.skipped.map(\.code), ["continue.workspace_conflict"])
    }

    /// The channel can never do more than resume a thread and start one turn.
    func testContinuationChannelAllowList() {
        XCTAssertEqual(ContinuationClient.allowedMethods, ["initialize", "thread/list", "thread/turns/list", "thread/resume", "turn/start"])
        for m in ["thread/start", "account/rateLimitResetCredit/consume", "config/value/write", "turn/steer", "thread/inject_items",
                  "command/exec", "fs/writeFile", "account/logout"] {
            XCTAssertFalse(ContinuationClient.allowedMethods.contains(m), m)
        }
        XCTAssertFalse(AppServerClient.allowedMethods.contains("turn/start"), "the read-only client stays read-only")
    }
}

/// The live channel against the bundled fake runtime (real JSON-RPC, no network): list, re-check, resume + start.
final class LiveGatewayFakeRuntimeTests: XCTestCase {
    func testLiveGatewayAgainstFakeRuntime() throws {
        let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/fake-codex/codex").path
        guard FileManager.default.isExecutableFile(atPath: fake) else { throw XCTSkip("fake runtime not found") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-fakegw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let statePath = dir.appendingPathComponent("state.json").path
        let logPath = dir.appendingPathComponent("log.txt").path
        let state: [String: Any] = ["threads": [["id": "t1", "status": "failed", "error": "usageLimitExceeded", "endedAgo": 600],
                                                ["id": "t2", "status": "completed", "endedAgo": 900]]]
        try JSONSerialization.data(withJSONObject: state).write(to: URL(fileURLWithPath: statePath))
        setenv("QWS_FAKE_STATE", statePath, 1)
        setenv("QWS_FAKE_LOG", logPath, 1)
        defer { unsetenv("QWS_FAKE_STATE"); unsetenv("QWS_FAKE_LOG") }

        let gw = LiveThreadGateway(runtime: CodexRuntime(path: fake, source: .environment), clientVersion: "t", maxTurnSeconds: 5)
        let listed = try gw.listCandidates(since: Date().addingTimeInterval(-86_400), maxThreads: 50)
        let t1 = try XCTUnwrap(listed.threads.first { $0.threadId == "t1" })
        XCTAssertEqual(t1.lastTurnError, "usageLimitExceeded")
        XCTAssertEqual(t1.lastTurnStatus, "failed")
        XCTAssertEqual(try gw.lastTurn(threadId: "t1")?.lastTurnId, "turn-t1")
        XCTAssertThrowsError(try gw.startContinuation(threadId: "t1", text: "continue", clientMessageId: "x", authorize: { false })) {
            XCTAssertTrue($0 is ContinuationCancelled)
        }
        XCTAssertEqual(try gw.lastTurn(threadId: "t1")?.lastTurnId, "turn-t1", "revocation before turn/start leaves the conversation alone")
        let newTurn = try gw.startContinuation(threadId: "t1", text: "continue", clientMessageId: "x", authorize: { true })
        XCTAssertEqual(newTurn, "cont-t1")
        XCTAssertTrue((try String(contentsOfFile: logPath, encoding: .utf8)).contains("turn/start t1"))
        XCTAssertEqual(try gw.lastTurn(threadId: "t1")?.lastTurnId, "cont-t1", "the thread now ends with the continuation")
    }

    /// Real case 12-27: the desktop app has the thread loaded, so `thread/resume` is refused ("active writer").
    /// The message then goes through `codex queue`, which the owner submits.
    func testThreadOwnedByDesktopGoesThroughQueue() throws {
        let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/fake-codex/codex").path
        guard FileManager.default.isExecutableFile(atPath: fake) else { throw XCTSkip("fake runtime not found") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-fakeq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let statePath = dir.appendingPathComponent("state.json").path
        let logPath = dir.appendingPathComponent("log.txt").path
        let state: [String: Any] = ["threads": [["id": "t1", "status": "failed", "error": "usageLimitExceeded", "endedAgo": 600,
                                                 "activeWriter": true]]]
        try JSONSerialization.data(withJSONObject: state).write(to: URL(fileURLWithPath: statePath))
        setenv("QWS_FAKE_STATE", statePath, 1)
        setenv("QWS_FAKE_LOG", logPath, 1)
        defer { unsetenv("QWS_FAKE_STATE"); unsetenv("QWS_FAKE_LOG") }

        let gw = LiveThreadGateway(runtime: CodexRuntime(path: fake, source: .environment), clientVersion: "t", maxTurnSeconds: 5,
                                   queueLookups: 2, queueLookupInterval: 0.1)
        XCTAssertThrowsError(try gw.startContinuation(threadId: "t1", text: "continue", clientMessageId: "x", authorize: { false })) {
            XCTAssertTrue($0 is ContinuationCancelled)
        }
        XCTAssertEqual(try gw.lastTurn(threadId: "t1")?.lastTurnId, "turn-t1", "a revoked grant cannot enqueue a message")
        XCTAssertEqual(try gw.startContinuation(threadId: "t1", text: "continue", clientMessageId: "x", authorize: { true }), "cont-t1")
        let log = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(log.contains("queue t1"))
        XCTAssertFalse(log.contains("turn/start"), "nothing is started from our own server")
    }
}
