import XCTest
@testable import QWSCodex
@testable import QWSCore

/// Launch scope 12-26 §2: continue interrupted conversations once after a verified 5-hour recovery.
final class FakeGateway: ThreadGateway, @unchecked Sendable {
    var threads: [ThreadCandidate]
    var started: [(String, String)] = []
    var startError: Error?
    var queued = false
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

    func startContinuation(threadId: String, text: String, clientMessageId: String, account: (tag: String, salt: String), authorize: () -> Bool) throws -> ContinuationReceipt {
        guard authorize() else { throw ContinuationCancelled() }
        if let startError { throw startError }
        if queued { return .queued }
        started.append((threadId, text))
        if let i = threads.firstIndex(where: { $0.threadId == threadId }) {
            threads[i].lastTurnId = "cont-\(threadId)"
            threads[i].lastTurnStatus = "inProgress"
        }
        return .started(turnId: "cont-\(threadId)")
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
        let workspace = dir.appendingPathComponent(id)
        if cwd == nil { XCTAssertNoThrow(try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)) }
        return ThreadCandidate(threadId: id, cwd: cwd ?? workspace.path, lastTurnId: "turn-\(id)", lastTurnStatus: status, lastTurnError: error, lastTurnEndedAt: time)
    }

    @discardableResult
    func dispatch(_ g: FakeGateway, trigger: AnchorTrigger = .scheduled, dryRun: Bool = false, expectedTarget: Date? = nil) -> AnchorRunResult {
        let w = world!
        return AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender, continuationGateway: g,
                              now: { w.now }, sleep: { w.advance($0) }).run(trigger: trigger, dryRun: dryRun, expectedTarget: expectedTarget)
    }

    private func appendExhaustion(seen: Date, reset: Date, weekly: Double = 40) throws {
        let reading = QuotaReading(readAt: seen,
            short: WindowReading(usedPercent: 100, windowMinutes: 300, resetsAt: reset),
            weekly: WindowReading(usedPercent: weekly, windowMinutes: 10_080, resetsAt: at(0, day: 9)),
            ordinaryUsageAllowed: false, limitReached: true, planType: "plus", accountType: "chatgpt",
            accountTag: "acct", pool: "codex")
        try store.appendHistory(HistorySample(reading: reading, strategy: "targets", paused: false))
    }

    private func automatic(at time: Date, restricted: Bool = true, enabled: Bool = true) throws -> FakeGateway {
        world.now = time.addingTimeInterval(-25) // the second confirming read is exactly at the boundary
        let stopped = time.addingTimeInterval(-7200)
        let reset = time.addingTimeInterval(-3600)
        try store.update(by: "test") {
            $0.profiles = []; $0.activeProfileID = nil; $0.plan = Plan()
            var options = OpeningSettings()
            options.mode = .automatic
            options.restricted = restricted
            $0.applyOpening(options, continuation: enabled, at: stopped)
        }
        try appendExhaustion(seen: stopped, reset: reset)
        return FakeGateway([interrupted("original", at: stopped)])
    }

    private func local(_ hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 6, hour: hour))!
    }

    func testAutomaticUsesActualLocalHoursAndIndependentMasterSwitch() throws {
        for (hour, restricted, enabled, resume) in [(22, true, true, true), (0, true, true, true), (5, true, true, true),
                                                    (6, true, true, false), (21, true, true, false), (12, false, true, true),
                                                    (0, false, false, false)] {
            try setUpWithError()
            let gateway = try automatic(at: local(hour), restricted: restricted, enabled: enabled)
            let attempt = try XCTUnwrap(dispatch(gateway).attempt)
            XCTAssertNil(attempt.targetAt)
            XCTAssertEqual(attempt.reasonCode, resume ? AnchorAttempt.continuationReason : "automatic.open", "hour \(hour)")
            XCTAssertEqual(gateway.started.count, resume ? 1 : 0)
            XCTAssertEqual(sender.sends, resume ? 0 : 1)
            XCTAssertEqual(store.loadContinuationLedger().lastRun != nil, resume)
        }
    }

    func testAutomaticRechecksLocalCutoffAndGrantRightBeforeSending() throws {
        for scenario in ["cutoff", "switch", "weekly", "paused", "active", "stale"] {
            try setUpWithError()
            let gateway = try automatic(at: local(6).addingTimeInterval(-1), restricted: scenario != "stale")
            var checks = 0
            gateway.onRecheck = { _ in
                checks += 1
                guard checks == 2 else { return }
                switch scenario {
                case "cutoff": self.world.advance(1)
                case "stale": self.world.advance(181)
                case "switch": _ = try? self.store.update(by: "test") { $0.automation.autoContinue = false }
                case "paused": _ = try? self.store.update(by: "test") { $0.paused = true }
                case "weekly": self.world.weeklyUsed = 99
                default: self.world.anchoredAt = self.world.now; self.world.used = 1
                }
            }
            XCTAssertEqual(dispatch(gateway).attempt?.status, .failed, scenario)
            XCTAssertEqual(store.loadContinuationLedger().records.first?.note, "cancelled")
            XCTAssertTrue(gateway.started.isEmpty)
            XCTAssertEqual(sender.sends, 0)
        }
    }

    func testAutomaticNeverContinuesARecoveryFromBeforeConsentOrAnotherAccount() throws {
        for other in [true, false] {
            try setUpWithError()
            let gateway = try automatic(at: local(2))
            if other { world.tags = Array(repeating: "other", count: 8) }
            else { try store.update(by: "test") { $0.automation.autoContinueSince = self.local(2).addingTimeInterval(-60) } }
            XCTAssertEqual(dispatch(gateway).attempt?.reasonCode, "automatic.open")
            XCTAssertTrue(gateway.started.isEmpty)
            XCTAssertNil(store.loadContinuationLedger().lastRun)
            XCTAssertEqual(sender.sends, 1)
        }
    }

    func testAutomaticContinuationConsumesIdleAcrossRestartWithoutTinyFallback() throws {
        for scenario in ["started", "queued", "timeout", "refused"] {
            try setUpWithError()
            let gateway = try automatic(at: local(1))
            gateway.queued = scenario == "queued"
            if scenario == "timeout" { gateway.startError = AppServerError.timeout("turn/start") }
            if scenario == "refused" { gateway.startError = AppServerError.rpc(code: "-32600", message: "") }
            let attempt = try XCTUnwrap(dispatch(gateway).attempt)
            XCTAssertEqual(attempt.reasonCode, AnchorAttempt.continuationReason)
            XCTAssertEqual(attempt.status, scenario == "refused" ? .failed : .unverified)
            store = ConfigStore(directory: dir)
            world.now = local(8) // outside continuation hours and past the rolling five-hour cap
            XCTAssertEqual(dispatch(gateway).reason.code, "executor.idle_handled")
            XCTAssertEqual(store.loadContinuationLedger().records.count, 1)
            XCTAssertEqual(sender.sends, 0)
        }
    }

    func testDelayedContinuationFollowsOriginalMarkOrEveryOnlyWhenAuthorized() throws {
        for (every, marked, delayed, resume) in [(false, true, true, true), (true, false, true, true),
                                                 (false, false, true, false), (true, false, false, false)] {
            try setUpWithError()
            try store.update(by: "test") {
                $0.upsertProfile(RefreshProfile(name: "test", refreshTimes: [LocalTime(11)], continueAt: marked ? [LocalTime(6)] : []), activate: true)
                var options = OpeningSettings()
                options.everyScheduled = every
                options.allowDelayedContinuation = delayed
                $0.applyOpening(options, continuation: true, at: self.at(12))
            }
            world.now = at(6, 15, day: 5)
            let gateway = FakeGateway([interrupted("original", at: at(2, day: 5))])
            let attempt = try XCTUnwrap(dispatch(gateway).attempt)
            XCTAssertEqual(attempt.targetAt, at(11, day: 5))
            XCTAssertEqual(gateway.started.count, resume ? 1 : 0)
            XCTAssertEqual(sender.sends, resume ? 0 : 1)
            XCTAssertEqual(attempt.reasonCode, resume ? AnchorAttempt.continuationReason : "targets.anchor_late_within_block")
        }
    }

    func testDelayedContinuationCannotOutliveDeadlineOrBackdateConsent() throws {
        for lateConsent in [true, false] {
            try setUpWithError()
            try store.update(by: "test") {
                var options = OpeningSettings()
                options.allowDelayedContinuation = true
                $0.applyOpening(options, continuation: true, at: lateConsent ? self.at(4, day: 5) : self.at(12))
            }
            world.now = at(6, 59, day: 5)
            let gateway = FakeGateway([interrupted("original", at: at(2, day: 5))])
            gateway.onRecheck = { _ in self.world.advance(40) }
            dispatch(gateway)
            XCTAssertEqual(sender.sends, lateConsent ? 1 : 0)
            XCTAssertTrue(gateway.started.isEmpty)
            XCTAssertTrue(store.loadContinuationLedger().records.isEmpty)
        }
    }

    func testSkipRequiresObservedOccurrenceAndAllowsExactlyThreeMinutesForChecks() throws {
        try store.update(by: "test") {
            var options = OpeningSettings()
            options.everyScheduled = true
            options.allowDelayedContinuation = true
            options.missed = .skip
            $0.applyOpening(options, continuation: true, at: self.at(12))
            $0.upsertProfile(RefreshProfile(name: "test", refreshTimes: [LocalTime(11)]), activate: true)
        }
        let gateway = FakeGateway([interrupted("original", at: at(2, day: 5))])
        let opening = at(6, day: 5), target = at(11, day: 5)
        XCTAssertNil(dispatch(gateway).attempt, "no clock observation")
        world.now = opening.addingTimeInterval(156)
        XCTAssertNil(dispatch(gateway, expectedTarget: target).attempt, "181 s after opening")
        world.now = opening.addingTimeInterval(155)
        XCTAssertEqual(dispatch(gateway, expectedTarget: target).attempt?.reasonCode, AnchorAttempt.continuationReason)
        XCTAssertEqual(gateway.started.count, 1)
        XCTAssertEqual(sender.sends, 0)
    }

    func testMarkedEveningOpeningContinuesDespiteThreeSecondResetJitter() throws {
        try store.update(by: "test") {
            var profile = RefreshProfile.standardDay(name: "Evening")
            profile.continueAt = [LocalTime(20)]
            $0.upsertProfile(profile, activate: true)
        }
        let stop = at(17, 40, day: 5)
        let reset = at(20, 1, day: 5).addingTimeInterval(58)
        // Six synthetic readings within 15 minutes, one outlier outside it, then 48 normal readings.
        for minute in [1, 3, 6, 9, 12, 14] {
            try appendExhaustion(seen: stop.addingTimeInterval(Double(minute) * 60), reset: reset)
        }
        try appendExhaustion(seen: stop.addingTimeInterval(16 * 60), reset: reset.addingTimeInterval(3))
        for i in 0..<48 {
            try appendExhaustion(seen: at(18, 3, day: 5).addingTimeInterval(Double(i) * 149), reset: reset)
        }
        let gateway = FakeGateway([interrupted("evening", at: stop)])
        world.now = at(20, 2, day: 5).addingTimeInterval(5)
        let attempt = try XCTUnwrap(dispatch(gateway).attempt)
        XCTAssertEqual(attempt.reasonCode, AnchorAttempt.continuationReason)
        XCTAssertEqual(attempt.targetAt, at(1, day: 6))
        XCTAssertEqual(gateway.started.map(\.0), ["evening"])
        XCTAssertEqual(sender.sends, 0)
        let ledger = try store.loadContinuationLedgerChecked()
        XCTAssertEqual(ledger.records.map(\.status), [.started])
        XCTAssertEqual(ledger.lastRun?.started, 1)
        XCTAssertEqual(ledger.processedRecoveries.count, 1)
    }

    func testLegacyRecoveryMinuteOnEitherSideOfMidnightIsNotReprocessed() throws {
        let midnight = at(0, day: 6)
        for shift in [-2.0, 1.0] {
            try setUpWithError()
            let reset = midnight.addingTimeInterval(shift)
            let old = midnight.addingTimeInterval(shift < 0 ? 1 : -2)
            let stopped = at(23, 30, day: 5)
            try appendExhaustion(seen: stopped, reset: reset)
            let key = "acct|\(Int(old.timeIntervalSince1970 / 60))"
            try store.updateContinuationLedger { $0.processedRecoveries = [key] }
            store = ConfigStore(directory: dir)
            world.now = at(6, day: 6)
            let g = FakeGateway([interrupted("already-checked", at: stopped)])
            XCTAssertEqual(dispatch(g).attempt?.reasonCode, "targets.anchor_on_time")
            XCTAssertTrue(g.started.isEmpty)
            XCTAssertEqual(sender.sends, 1, "this separate scheduled opening remains eligible for an ordinary request")
            let ledger = try store.loadContinuationLedgerChecked()
            XCTAssertEqual(ledger.processedRecoveries, [key])
            XCTAssertNil(ledger.lastRun, "do not scan the same recovery twice")
        }
    }

    func testJitterCannotMoveConsentOrMaskWeeklyExhaustion() throws {
        let stop = at(2, day: 5), reset = at(3, day: 5)
        // Only the earlier timestamp carries the weekly veto; selecting the latest alone would resume.
        try appendExhaustion(seen: stop.addingTimeInterval(60), reset: reset.addingTimeInterval(-3), weekly: 100)
        let g = FakeGateway([interrupted("blocked", at: stop)])
        XCTAssertEqual(dispatch(g).attempt?.reasonCode, "targets.anchor_on_time")
        XCTAssertEqual(store.loadContinuationLedger().lastRun?.skipped.map(\.code), ["continue.weekly_limit"])
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 1)

        try setUpWithError()
        try appendExhaustion(seen: stop, reset: reset.addingTimeInterval(3))
        try store.update(by: "test") { $0.automation.autoContinueSince = reset.addingTimeInterval(1) }
        XCTAssertEqual(dispatch(g).attempt?.reasonCode, "targets.anchor_on_time")
        XCTAssertNil(store.loadContinuationLedger().lastRun, "uncertain reset straddles consent")
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 1)
    }

    func testJitterGroupDoesNotChainExtendOrPassBeforeLatestReset() throws {
        let stop = at(2, day: 5), reset = at(3, day: 5)
        let evidence = [0.0, 5, 10].map { offset in
            ExhaustionEvidence(accountTag: "acct", windowReset: reset.addingTimeInterval(offset),
                               seenAt: offset == 0 ? stop : stop.addingTimeInterval(901), weeklyHadRoom: true)
        }
        var idle = world.reading().reading
        idle.readAt = reset.addingTimeInterval(8)
        XCTAssertNil(ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence))
        idle.readAt = reset.addingTimeInterval(30)
        let recovery = try XCTUnwrap(ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence.reversed()))
        XCTAssertEqual(recovery.recoveredAt, reset.addingTimeInterval(5))
        let c = interrupted("test", at: stop)
        func decision(_ readings: [ExhaustionEvidence]) -> [ContinuationPlanner.Decision] {
            ContinuationPlanner.plan(candidates: [c], recovery: recovery, asOf: idle.readAt, lookBackHours: 24,
                                     evidence: readings, ledger: .init())
        }
        XCTAssertEqual(decision(evidence), [.skip(c, code: "continue.reset_mismatch")])
        var near = evidence[1]
        near.seenAt = stop.addingTimeInterval(900)
        XCTAssertEqual(decision([near]), [.start(c)], "both inclusive limits: five seconds and fifteen minutes")
        near.accountTag = "other"
        XCTAssertEqual(decision([near]), [.skip(c, code: "continue.no_evidence")])
        XCTAssertEqual(decision([evidence[1]]), [.skip(c, code: "continue.no_evidence")])
        idle.readAt = reset.addingTimeInterval(12 * 3600 + 6)
        XCTAssertNil(ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence))
    }

    func testJitterDoesNotPromoteUnrelatedReadingsOrWeakenFiveHourBoundary() throws {
        let valid = try XCTUnwrap(store.loadHistory().first)
        var differentPool = valid, differentWindow = valid, differentAccount = valid, notExhausted = valid
        differentPool.reading.pool = "other"
        differentWindow.reading.short?.windowMinutes = 60
        differentAccount.reading.accountTag = "other"
        notExhausted.reading.short?.usedPercent = 99
        let unrelated = [differentPool, differentWindow, differentAccount, notExhausted]
        XCTAssertTrue(ExhaustionEvidence.from(history: unrelated, accountTag: "acct").isEmpty)

        let end = at(3, day: 5), stop = end.addingTimeInterval(-5 * 3600)
        let c = interrupted("outside", at: stop)
        let evidence = [0.0, 3].map { offset in
            ExhaustionEvidence(accountTag: "acct", windowReset: end.addingTimeInterval(offset),
                               seenAt: stop.addingTimeInterval(60), weeklyHadRoom: true)
        }
        let idle = world.reading().reading
        let recovery = try XCTUnwrap(ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence))
        let late = interrupted("late", at: end.addingTimeInterval(1))
        XCTAssertEqual(ContinuationPlanner.plan(candidates: [c, late], recovery: recovery, asOf: idle.readAt,
                                                lookBackHours: 24, evidence: evidence, ledger: .init()),
                       [.skip(late, code: "continue.outside_window"), .skip(c, code: "continue.reset_mismatch")])
    }

    func testRecoveryKeysDoNotCollapseOtherAccountsOrIndependentWindows() {
        let boundary = at(3, day: 5)
        func recovery(_ offset: Double, account: String = "acct") -> RecoveryEvent {
            let time = boundary.addingTimeInterval(offset)
            return RecoveryEvent(recoveredAt: time, exhaustedWindowReset: time, accountTag: account)
        }
        var ledger = ContinuationLedger()
        ledger.markProcessed(recovery(-2))
        ledger.markProcessed(recovery(1))
        XCTAssertEqual(ledger.processedRecoveries.count, 1)
        XCTAssertTrue(ledger.hasProcessed(recovery(1)))
        XCTAssertFalse(ledger.hasProcessed(recovery(1, account: "other")))
        XCTAssertFalse(ledger.hasProcessed(recovery(30)))
        XCTAssertFalse(ledger.hasProcessed(recovery(5 * 3600)))
    }

    func testUnrelatedWakeCannotConsumeTonightsMarkedOpening() throws {
        try store.update(by: "test") {
            $0.upsertProfile(RefreshProfile(name: "Evening", workBlocks: [FocusBlock(start: LocalTime(8), end: LocalTime(12))],
                                            refreshTimes: [LocalTime(1)], continueAt: [LocalTime(20)]), activate: true)
        }
        world.now = at(5, 15, day: 5)
        _ = try store.updateState {
            $0.beginSleep(at: self.at(5, 5, day: 5))
            $0.endSleep(at: self.world.now)
        }
        let gateway = FakeGateway([])
        XCTAssertNil(dispatch(gateway).attempt)
        XCTAssertTrue(try store.loadAnchorLedgerChecked().attempts.isEmpty)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertTrue(gateway.started.isEmpty)

        let stop = at(17, day: 5)
        try store.appendHistory(HistorySample(reading: QuotaReading(readAt: stop,
            short: WindowReading(usedPercent: 100, windowMinutes: 300, resetsAt: at(19, day: 5)),
            weekly: WindowReading(usedPercent: 40, windowMinutes: 10_080, resetsAt: at(0, day: 9)),
            ordinaryUsageAllowed: true, limitReached: true, planType: "plus", accountType: "chatgpt",
            accountTag: "acct", pool: "codex"), strategy: nil, paused: false))
        gateway.threads = [interrupted("evening", at: stop)]
        world.now = at(20, day: 5)
        XCTAssertEqual(dispatch(gateway).attempt?.targetAt, at(1, day: 6))
        XCTAssertEqual(gateway.started.map(\.0), ["evening"])
        XCTAssertEqual(sender.sends, 0)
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
        let g = FakeGateway([interrupted("old", at: at(1, 30, day: 5)), interrupted("recent", at: at(2, 12, day: 5)),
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
        let rejected = try XCTUnwrap(dispatch(g).attempt)
        XCTAssertEqual(rejected.status, .failed)
        XCTAssertNotNil(rejected.verifiedAt)
        XCTAssertGreaterThan(try XCTUnwrap(store.loadHistory().last?.reading.readAt), rejected.startedAt)
        let ledger = store.loadContinuationLedger()
        XCTAssertEqual(ledger.lastRun?.skipped.map(\.code), ["continue.refused"])
        XCTAssertEqual(ledger.records.first?.note, "refused:-32600")
        XCTAssertTrue(ledger.processedRecoveries.isEmpty)
        XCTAssertNil(dispatch(g).attempt)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(store.loadContinuationLedger().records.count, 1)
        // Reopen the store after the ten-minute backoff. The old target is still within flexible tolerance.
        store = ConfigStore(directory: dir)
        world.now = at(6, 15, day: 5)
        XCTAssertEqual(try store.loadAnchorLedgerChecked().handledTargets(for: "acct"), [at(11, day: 5)])
        XCTAssertTrue(try store.loadAnchorLedgerChecked().handledTargets(for: "other").isEmpty)
        XCTAssertNil(dispatch(g).attempt)
        XCTAssertEqual(sender.sends, 0, "a refused continuation must not become a late tiny request")
        XCTAssertEqual(store.loadAnchorLedger().attempts.count, 1)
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
            if checks > 1 {
                candidate.lastTurnId = "user-finished"
                candidate.lastTurnStatus = "completed"
                self.world.anchoredAt = self.world.now
                self.world.used = 1
            }
        }
        let attempt = try XCTUnwrap(dispatch(g).attempt)
        XCTAssertEqual(attempt.status, .failed, "the user's own window is not a confirmed app opening")
        XCTAssertTrue(attempt.occupiesTarget)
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
        let g = FakeGateway([interrupted("old", at: at(1, 50, day: 5), cwd: dir.path), interrupted("new", at: at(2, 0, day: 5), cwd: dir.path)])
        dispatch(g)
        let run = try XCTUnwrap(store.loadContinuationLedger().lastRun)
        XCTAssertEqual(g.started.map(\.0), ["new"])
        XCTAssertEqual(run.skipped.map(\.code), ["continue.workspace_conflict"])
    }

    func testQueueReceiptOccupiesTargetButCannotProveAnyTurnStartedOrCompleted() throws {
        let g = FakeGateway([interrupted("original", at: at(2, day: 5))]); g.queued = true
        let attempt = try XCTUnwrap(dispatch(g).attempt)
        let ledger = try store.loadContinuationLedgerChecked()
        XCTAssertTrue(attempt.occupiesTarget)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(ledger.lastRun?.started, 0)
        XCTAssertEqual(ledger.records.first?.status, .unverified)
        XCTAssertEqual(ledger.records.first?.note, "queued")
        XCTAssertNil(ledger.records.first?.newTurnId)
        let another = interrupted("original", at: at(2, day: 5))
        var ambiguous = another; ambiguous.lastTurnId = "different-id"
        let reset = at(3, day: 5)
        let result = ContinuationPlanner.plan(candidates: [ambiguous], recovery: .init(recoveredAt: reset, exhaustedWindowReset: reset, accountTag: "acct"),
                                              lookBackHours: 24, evidence: [.init(accountTag: "acct", windowReset: reset, seenAt: at(2, day: 5), weeklyHadRoom: true)], ledger: ledger)
        XCTAssertEqual(result, [.skip(ambiguous, code: "continue.unverified")], "the next id might itself be the queued continuation")
    }

    func testGenericLimitNeedsNearbyFullReadingInTheSameResetWithoutWeeklyContradiction() throws {
        let end = at(2, day: 5), reset = at(3, day: 5)
        let c = interrupted("original", at: end)
        let recovery = RecoveryEvent(recoveredAt: reset, exhaustedWindowReset: reset, accountTag: "acct")
        let evidence = ExhaustionEvidence(accountTag: "acct", windowReset: reset, seenAt: end, weeklyHadRoom: true)
        var old = evidence; old.windowReset = reset.addingTimeInterval(-500)
        var distant = evidence; distant.seenAt = end.addingTimeInterval(-3600)
        var wrong = evidence; wrong.accountTag = "other"
        var weekly = evidence; weekly.weeklyHadRoom = false
        XCTAssertEqual(ContinuationPlanner.plan(candidates: [c], recovery: recovery, lookBackHours: 24, evidence: [old], ledger: .init()),
                       [.skip(c, code: "continue.reset_mismatch")])
        for sample in [distant, wrong] {
            XCTAssertEqual(ContinuationPlanner.plan(candidates: [c], recovery: recovery, lookBackHours: 24, evidence: [sample], ledger: .init()),
                           [.skip(c, code: "continue.no_evidence")])
        }
        XCTAssertEqual(ContinuationPlanner.plan(candidates: [c], recovery: recovery, lookBackHours: 24, evidence: [evidence, weekly], ledger: .init()),
                       [.skip(c, code: "continue.weekly_limit")])
        XCTAssertNotEqual(ThreadParsing.errorCode(["codexErrorInfo": ["usageLimitExceeded": ["kind": "unknown"]]]), "usageLimitExceeded")
    }

    func testWorkerRevocationAtFinalOriginalTurnCheckBlocksBothPayloads() throws {
        let g = FakeGateway([interrupted("original", at: at(2, day: 5))])
        final class Grant: @unchecked Sendable { var active = true }
        let grant = Grant()
        var checks = 0
        g.onRecheck = { _ in checks += 1; if checks == 2 { grant.active = false } }
        let w = try XCTUnwrap(world)
        let executor = AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender, continuationGateway: g,
                                      now: { w.now }, sleep: { w.advance($0) })
        _ = executor.run(trigger: .scheduled, authorized: { _ in grant.active })
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(store.loadContinuationLedger().records.last?.note, "cancelled")
    }

    func testMissingWorkspaceIsNotResumed() throws {
        let g = FakeGateway([interrupted("gone", at: at(2, day: 5), cwd: dir.appendingPathComponent("absent").path)])
        dispatch(g)
        XCTAssertTrue(g.started.isEmpty)
        XCTAssertEqual(store.loadContinuationLedger().lastRun?.skipped.map(\.code), ["continue.workspace_missing"])
    }

    #if os(Windows)
    func testWindowsWorkspaceRequiresALocalAbsoluteDirectory() {
        XCTAssertEqual(ThreadParsing.workspace(#"\\?\C:\Codex\测试\"#), #"C:\Codex\测试"#)
        XCTAssertEqual(ThreadParsing.workspace("C:/Codex/测试"), #"C:\Codex\测试"#)
        for raw in [#"\\server\share"#, #"\\?\UNC\server\share"#, #"\\.\pipe\test"#, #"C:relative"#, "/tmp", #"C:\work\..\other"#] {
            XCTAssertNil(ThreadParsing.workspace(raw))
        }
    }
    #endif

    /// The only permitted mutations are resuming a thread and starting one turn.
    func testContinuationChannelAllowList() {
        XCTAssertEqual(ContinuationClient.allowedMethods, ["initialize", "account/read", "account/rateLimits/read", "thread/list", "thread/turns/list", "thread/resume", "turn/start"])
        for m in ["thread/start", "account/rateLimitResetCredit/consume", "config/value/write", "turn/steer", "thread/inject_items",
                  "command/exec", "fs/writeFile", "account/logout"] {
            XCTAssertFalse(ContinuationClient.allowedMethods.contains(m), m)
        }
        XCTAssertFalse(AppServerClient.allowedMethods.contains("turn/start"), "the read-only client stays read-only")
    }
}

#if !os(Windows)
/// The bundled Python fixture is a Unix executable. Packaged Windows exercises the same paths with a native EXE.
final class LiveGatewayFakeRuntimeTests: XCTestCase {
    let id = UUID().uuidString
    let salt = "fixture-install"
    func testLiveGatewayAgainstFakeRuntime() throws { try check(activeWriter: false) }
    func testThreadOwnedByDesktopGoesThroughQueue() throws { try check(activeWriter: true) }

    private func check(activeWriter: Bool) throws {
        let fake = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/fake-codex/codex").path
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-fakegw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stateFile = dir.appendingPathComponent("state.json"), logFile = dir.appendingPathComponent("log.txt")
        let state: [String: Any] = ["threads": [["id": id, "status": "failed", "error": "usageLimitExceeded", "endedAgo": 600, "activeWriter": activeWriter]]]
        try JSONSerialization.data(withJSONObject: state).write(to: stateFile)
        var env = ProcessInfo.processInfo.environment
        env["QWS_FAKE_STATE"] = stateFile.path; env["QWS_FAKE_LOG"] = logFile.path
        let gw = LiveThreadGateway(runtime: CodexRuntime(path: fake, source: .environment), clientVersion: "t", maxTurnSeconds: 5, environment: env)
        let listed = try gw.listCandidates(since: Date().addingTimeInterval(-86_400), maxThreads: 50)
        let t = try XCTUnwrap(listed.threads.first)
        XCTAssertEqual(t.lastTurnError, "usageLimitExceeded")
        XCTAssertEqual(t.lastTurnStatus, "failed")
        XCTAssertFalse(t.nonInteractive)
        let tag = try XCTUnwrap(CodexParsing.tag("fake-account", salt: salt))
        func start(_ account: String, _ authorize: Bool) throws -> ContinuationReceipt {
            try gw.startContinuation(threadId: id, text: "continue", clientMessageId: "x", account: (account, salt), authorize: { authorize })
        }
        for (identity, grant) in [(tag, false), ("other-account", true)] {
            XCTAssertThrowsError(try start(identity, grant)) { XCTAssertTrue($0 is ContinuationCancelled) }
            XCTAssertEqual(try gw.lastTurn(threadId: id)?.lastTurnId, "turn-\(id)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: logFile.path))
        }
        XCTAssertEqual(try start(tag, true), activeWriter ? .queued : .started(turnId: "cont-\(id)"))
        XCTAssertEqual(try gw.lastTurn(threadId: id)?.lastTurnId, "cont-\(id)", "even a changed last id cannot turn a queue receipt into a start acknowledgement")
        let log = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertEqual(log.contains("turn/start"), !activeWriter)
        XCTAssertEqual(log.contains("queue"), activeWriter)
    }

    func testFragmentedReplyFastExitAndApprovalDenialAreNotTaskCompletion() throws {
        let code = #"""
        import json, sys
        def emit(obj):
            data = json.dumps(obj).encode() + b'\n'
            for i in range(0, len(data), 500):
                sys.stdout.buffer.write(data[i:i+500]); sys.stdout.buffer.flush()
        request = json.loads(sys.stdin.readline())
        emit({'id': 99, 'method': 'item/commandExecution/requestApproval', 'params': {}})
        denied = json.loads(sys.stdin.readline())
        emit({'id': request['id'], 'result': {'denied': denied['id'] == 99 and 'error' in denied and 'result' not in denied, 'padding': 'p' * 16000}})
        emit({'method': 'turn/completed', 'params': {'threadId': 'other', 'turn': {'id': 'same'}}})
        """#
        let client = try ContinuationClient(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", code])
        defer { client.close() }
        let result = try client.request("initialize", timeout: 3)
        XCTAssertEqual(result["denied"] as? Bool, true)
        XCTAssertEqual((result["padding"] as? String)?.count, 16000)
        XCTAssertFalse(client.waitForTurnCompleted(threadId: "original", turnId: "same", timeout: 2), "EOF and an unrelated completion are not completion of this turn")
        XCTAssertTrue(client.waitForTurnCompleted(threadId: "other", turnId: "same", timeout: 1))
        client.close(); client.close()
    }
}
#endif
