import XCTest
@testable import QWSCodex
@testable import QWSCore

/// A tiny model of the provider: the short window floats while idle and is fixed once a counted request arrives.
final class FakeWorld: @unchecked Sendable {
    let lock = NSLock()
    var now: Date
    var anchoredAt: Date?
    var used: Double = 0
    var accountType = "chatgpt"
    var tags: [String] = []
    var weeklyUsed: Double = 20
    var readCount = 0
    let window: TimeInterval = 300 * 60
    // Knobs for the review's P0 cases.
    var noTags = false
    var weeklyMissing = false
    var allowedMissing = false
    var windowMinutes = 300
    var expiredExhausted = false
    var failSingleReads = false
    /// Runs between the two pre-send reads (e.g. the user pauses, or opens the window).
    var midRead: (() -> Void)?
    // Knobs for the 12-26 v2 review: contradictory readings and account changes.
    var pool: String? = nil
    var limitReachedWhileFloating = false
    var weeklyMinutes = 10_080
    var weeklyResetPast = false
    var floatingLeadExtra: TimeInterval = 0
    /// Window length reported by single reads after sending (nil = same as `windowMinutes`).
    var postWindowMinutes: Int? = nil
    var postPool: String? = nil
    var planType = "plus"
    /// Applied to the first of the two pre-send reads only.
    var mutateFirstRead: ((inout QuotaReading) -> Void)? = nil

    init(now: Date) { self.now = now }

    func advance(_ s: TimeInterval) { lock.lock(); now = now.addingTimeInterval(s); lock.unlock() }

    func reading() -> CodexStatus {
        lock.lock(); defer { lock.unlock() }
        if let a = anchoredAt, now >= a.addingTimeInterval(window) { anchoredAt = nil; used = 0 }
        var resets = anchoredAt.map { $0.addingTimeInterval(window) } ?? now.addingTimeInterval(window)
        var shortUsed = anchoredAt == nil ? 0 : used
        if expiredExhausted { resets = now.addingTimeInterval(-3600); shortUsed = 100 }
        if floatingLeadExtra != 0, anchoredAt == nil { resets = now.addingTimeInterval(window + floatingLeadExtra) }
        let tag: String? = noTags ? nil : (readCount < tags.count ? tags[readCount] : "acct")
        readCount += 1
        let weeklyReset = weeklyResetPast ? now.addingTimeInterval(-3600) : now.addingTimeInterval(3 * 86_400)
        let r = QuotaReading(readAt: now,
                             short: WindowReading(usedPercent: shortUsed, windowMinutes: windowMinutes, resetsAt: resets),
                             weekly: weeklyMissing ? nil : WindowReading(usedPercent: weeklyUsed, windowMinutes: weeklyMinutes, resetsAt: weeklyReset),
                             ordinaryUsageAllowed: allowedMissing ? nil : true, limitReached: limitReachedWhileFloating,
                             planType: planType, accountType: accountType, accountTag: tag, pool: pool)
        return CodexStatus(reading: r, account: AccountSummary(type: accountType, planType: "plus", requiresOpenaiAuth: true))
    }
}

struct FakeReader: QuotaReader {
    let world: FakeWorld
    struct ReadFailed: Error {}

    func read(count: Int, interval: TimeInterval) throws -> [CodexStatus] {
        if count == 1 && world.failSingleReads { throw ReadFailed() }
        var out: [CodexStatus] = []
        for i in 0..<count {
            if i > 0 {
                world.advance(interval)
                world.midRead?()
            }
            var s = world.reading()
            if count == 2, i == 0, let m = world.mutateFirstRead { m(&s.reading) }
            if count == 1, let m = world.postWindowMinutes, let short = s.reading.short {
                s.reading.short = WindowReading(usedPercent: short.usedPercent, windowMinutes: m, resetsAt: short.resetsAt)
            }
            if count == 1, let p = world.postPool { s.reading.pool = p }
            out.append(s)
        }
        return out
    }
}

final class FakeSender: AnchorSender, @unchecked Sendable {
    let world: FakeWorld
    var counts = true
    var exit: SendResult.Exit = .ok
    var sends = 0
    var commandLine: [String] { ["fake-codex", "exec"] }

    init(world: FakeWorld) { self.world = world }

    func send(timeout: TimeInterval) -> SendResult {
        sends += 1
        world.advance(4)
        if counts && exit != .launchFailed {
            world.lock.lock()
            if world.anchoredAt == nil { world.anchoredAt = world.now; world.used = 1 }
            world.lock.unlock()
        }
        world.advance(3)
        return SendResult(exit: exit, exitCode: exit == .ok ? 0 : 1, durationSeconds: 7)
    }
}

final class AnchorExecutorTests: XCTestCase {
    var dir: URL!
    var store: ConfigStore!
    var world: FakeWorld!
    var sender: FakeSender!
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-exec-\(UUID().uuidString)", isDirectory: true)
        store = ConfigStore(directory: dir)
        // Monday 2027-01-04 05:00 Shanghai: the ideal anchor for a 10:00 target.
        world = FakeWorld(now: cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 5))!)
        sender = FakeSender(world: world)
    }

    func executor() -> AnchorExecutor {
        let w = world!
        return AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender,
                              now: { w.now }, sleep: { w.advance($0) })
    }

    func enableAutomation(strategy: String = "targets", profile: RefreshProfile? = nil) throws {
        try store.update(by: "test") {
            var plan = Plan.classicWeekdays()
            plan.timeZoneIdentifier = "Asia/Shanghai"
            $0.plan = plan
            if let profile { $0.upsertProfile(profile, activate: true) }
            $0.strategy = StrategySelection(id: strategy)
            $0.automation.backgroundRequests = true
            $0.automation.ruleVersion = AutomationConsent.currentRuleVersion
        }
    }

    func at(_ h: Int, _ m: Int = 0, day: Int = 4) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))!
    }

    func enableAutomaticWithoutPlan() throws {
        try store.update(by: "test") {
            var settings = OpeningSettings()
            settings.mode = .automatic
            $0.applyOpening(settings, continuation: false, at: self.at(0))
            $0.automation.backgroundRequests = true
            $0.automation.ruleVersion = AutomationConsent.currentRuleVersion
        }
    }

    func testAutomaticOpensWithoutPlanAndRearmsOnlyAfterReset() throws {
        try enableAutomaticWithoutPlan()
        let config = try store.load()
        XCTAssertTrue(config.profiles.isEmpty && config.plan.isEmpty)
        world.now = at(3, 43)
        XCTAssertNil(executor().run(trigger: .scheduled, expectedTarget: at(10)).attempt)
        let lock = try XCTUnwrap(store.tryAcquireExecutorLock())
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.busy")
        lock.release()
        let a = try XCTUnwrap(executor().run(trigger: .scheduled).attempt)
        XCTAssertNil(a.targetAt)
        XCTAssertEqual(a.reasonCode, "automatic.open")
        XCTAssertEqual(a.status, .confirmed)
        XCTAssertEqual(store.loadHistory().first?.strategy, "automatic")
        XCTAssertEqual(store.loadHistory().first?.workBlocks, [])
        let reset = try XCTUnwrap(a.resetsAt)
        world.anchoredAt = nil // contradictory live report just before the verified reset
        world.now = reset.addingTimeInterval(-30)
        XCTAssertNil(executor().run(trigger: .scheduled).attempt)
        world.now = reset
        store = ConfigStore(directory: dir)
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed)
        XCTAssertEqual(sender.sends, 2)
    }

    func testAutomaticAmbiguousCrashAndNotCountedNeverRepeatForFloatingIdle() throws {
        for scenario in ["timeout", "unverified", "notCounted", "crash"] {
            try setUpWithError()
            try enableAutomaticWithoutPlan()
            sender.counts = false
            if scenario == "crash" {
                try store.updateAnchorLedger { $0.append(AnchorAttempt(trigger: .scheduled, reasonCode: "automatic.open",
                                                                       startedAt: self.world.now, accountTag: "acct")) }
            } else {
                world.failSingleReads = scenario == "unverified"
                if scenario == "timeout" { sender.exit = .timeout }
                XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, scenario == "notCounted" ? .notCounted : .unverified)
                world.failSingleReads = false
            }
            store = ConfigStore(directory: dir)
            for hour in [6, 11, 21] {
                world.now = at(hour)
                XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.idle_handled", scenario)
            }
            XCTAssertEqual(sender.sends, scenario == "crash" ? 0 : 1)
            if scenario == "crash" { XCTAssertEqual(store.loadAnchorLedger().last?.status, .abandoned) }
            world.anchoredAt = world.now
            world.used = 10
            XCTAssertNil(executor().run(trigger: .scheduled).attempt)
            world.advance(world.window)
            sender.counts = true
            sender.exit = .ok
            XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed, scenario)
        }
    }

    func testAutomaticDefiniteFailuresAllowOnlyOneBackedOffRetryPerIdle() throws {
        try enableAutomaticWithoutPlan()
        sender.exit = .launchFailed
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .failed)
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.backoff")
        world.advance(11 * 60)
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .failed)
        world.advance(11 * 60)
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.attempt_cap")
        world.advance(6 * 3600)
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.idle_handled")
        XCTAssertEqual(sender.sends, 2)
    }

    func testAutomaticPreservesEligibilityAndTwoFreshReads() throws {
        for scenario in ["plus", "weekly", "account", "allowed", "future", "stale", "active", "changed"] {
            try setUpWithError()
            try enableAutomaticWithoutPlan()
            let store = self.store!
            switch scenario {
            case "plus": world.mutateFirstRead = { $0.planType = "team" }
            case "weekly": world.weeklyUsed = 98
            case "account": world.tags = ["a", "b"]
            case "allowed": world.allowedMissing = true
            case "future": world.midRead = { self.world.advance(-30) }
            case "stale": world.midRead = { self.world.advance(180) }
            case "active": world.anchoredAt = world.now.addingTimeInterval(-900)
            default: world.midRead = { _ = try? store.update(by: "test") { $0.opening.restricted = true } }
            }
            XCTAssertNil(executor().run(trigger: .scheduled).attempt, scenario)
            XCTAssertEqual(sender.sends, 0, scenario)
        }
    }

    func testClosedSchedulerHostAndChangedOccurrenceNeverSend() throws {
        try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10)]))
        let w = world!
        // The host closes while collecting the two readings.
        let stopped = executor().run(trigger: .scheduled, expectedTarget: at(10), authorized: { _ in w.readCount < 2 })
        XCTAssertEqual(stopped.reason.code, "executor.authorization_changed")
        XCTAssertNil(stopped.attempt)
        XCTAssertEqual(sender.sends, 0)
        world.now = at(5)
        let wrong = executor().run(trigger: .scheduled, expectedTarget: at(11))
        XCTAssertEqual(wrong.reason.code, "executor.slot_changed")
        XCTAssertTrue(store.loadAnchorLedger().attempts.isEmpty)
        XCTAssertEqual(sender.sends, 0)
    }

    func testSecondCloseOpeningIsNotShadowedByAnEarlierMissedOne() throws {
        try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10), LocalTime(10, 1)]))
        world.now = at(5, 1)
        let r = executor().run(trigger: .scheduled, expectedTarget: at(10, 1))
        XCTAssertEqual(r.attempt?.targetAt, at(10, 1))
        XCTAssertEqual(r.attempt?.status, .confirmed)
        XCTAssertEqual(sender.sends, 1)
    }

    func testObservedConsecutiveOpeningsWaitForActualResetAndConfirmAgain() throws {
        try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10), LocalTime(15)]))
        let config = try store.load()
        var clock = OpeningClock()
        func tick(_ date: Date) -> Date? {
            world.now = date
            return clock.tick(at: date, revision: config.revision, config: config)
        }
        XCTAssertNil(tick(at(5).addingTimeInterval(-1)))
        let first = try XCTUnwrap(tick(at(5).addingTimeInterval(1)))
        let a = try XCTUnwrap(executor().run(trigger: .scheduled, expectedTarget: first).attempt)
        let reset = at(10).addingTimeInterval(30) // 05:00:01 + 25 s confirming + 4 s until counted + 5 h
        XCTAssertEqual(a.resetsAt, reset)
        XCTAssertEqual(a.status, .confirmed)
        XCTAssertNil(tick(at(10).addingTimeInterval(-1)))
        let next = try XCTUnwrap(tick(at(10).addingTimeInterval(1)))
        let b = try XCTUnwrap(executor().run(trigger: .scheduled, expectedTarget: next).attempt)
        XCTAssertEqual(b.status, .confirmed)
        XCTAssertEqual(b.targetAt, at(15))
        XCTAssertEqual(b.reasonCode, "targets.anchor_on_time")
        XCTAssertEqual(b.startedAt, reset.addingTimeInterval(25))
        let reads = store.loadHistory().map(\.reading.readAt).filter { $0 >= at(10) && $0 <= b.startedAt }
        XCTAssertEqual(reads, [1, 26, 30, 55].map { at(10).addingTimeInterval($0) })
        var lateClock = OpeningClock()
        XCTAssertNil(lateClock.tick(at: at(10).addingTimeInterval(1), revision: config.revision, config: config))
        XCTAssertNil(lateClock.tick(at: reset, revision: config.revision, config: config))
        XCTAssertEqual(sender.sends, 2)
        XCTAssertEqual(try store.loadAnchorLedgerChecked().handledTargets, [at(10), at(15)])
        XCTAssertTrue(store.loadContinuationLedger().records.isEmpty)
    }

    func testObservedOpeningStraddlingResetKeepsItsContinuation() throws {
        try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10)], continueAt: [LocalTime(5)]))
        try store.update(by: "test") {
            $0.automation.autoContinue = true
            $0.automation.autoContinueSince = self.at(0)
        }
        let w = world!
        w.anchoredAt = at(0).addingTimeInterval(10)
        w.used = 100
        w.pool = "codex"
        w.mutateFirstRead = { $0.ordinaryUsageAllowed = false; $0.limitReached = true }
        let gateway = FakeGateway([ThreadCandidate(threadId: "t", cwd: dir.path, lastTurnId: "turn", lastTurnStatus: "failed",
                                                   lastTurnError: "usageLimitExceeded", lastTurnEndedAt: at(4, 59))])
        let executor = AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender, continuationGateway: gateway,
                                      now: { w.now }, sleep: { w.advance($0) })
        let attempt = try XCTUnwrap(executor.run(trigger: .scheduled, expectedTarget: at(10)).attempt)
        XCTAssertEqual(attempt.startedAt, at(5).addingTimeInterval(50))
        XCTAssertEqual(attempt.targetAt, at(10))
        XCTAssertEqual(attempt.reasonCode, "continue.at_opening")
        XCTAssertEqual(attempt.status, .unverified)
        XCTAssertEqual(gateway.started.map(\.0), ["t"])
        XCTAssertEqual(store.loadContinuationLedger().records.first?.status, .started)
        XCTAssertEqual(sender.sends, 0)
    }

    func testObservedOpeningRecheckRejectsChangesAndCannotRepeat() throws {
        for scenario in ["host closed", "closed during confirmation", "revoked", "account switched", "user opened", "clock jumped",
                         "new reset", "missing permission", "late", "strict", "no target"] {
            try setUpWithError()
            try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10)]))
            let w = world!, store = self.store!, opening = at(5)
            w.anchoredAt = at(0).addingTimeInterval(60)
            if scenario == "account switched" { w.tags = ["acct", "acct", "other", "other"] }
            if scenario == "late" { w.anchoredAt = at(0).addingTimeInterval(156) }
            if scenario == "strict" {
                w.anchoredAt = at(0).addingTimeInterval(90)
                try store.update(by: "test") { $0.strategy = StrategySelection(id: "targets-strict", parameters: ["toleranceMinutes": 1]) }
            }
            let executor = AnchorExecutor(store: store, reader: FakeReader(world: w), sender: sender, now: { w.now }, sleep: { delay in
                w.advance(scenario == "clock jumped" ? -1 : delay)
                if scenario == "revoked", w.now == opening.addingTimeInterval(28) {
                    _ = try? store.update(by: "test") { $0.automation.backgroundRequests = false }
                }
                if scenario == "user opened", w.readCount == 3 { w.anchoredAt = w.now; w.used = 10 }
                if scenario == "new reset" { w.anchoredAt = opening.addingTimeInterval(120 - w.window) }
                if scenario == "missing permission" { w.allowedMissing = w.readCount == 2 }
            })
            let result = executor.run(trigger: .scheduled, expectedTarget: scenario == "no target" ? nil : at(10), authorized: { _ in
                if scenario == "host closed" { return w.now < opening.addingTimeInterval(28) }
                if scenario == "closed during confirmation" { return w.now < opening.addingTimeInterval(63) }
                return true
            })
            XCTAssertNil(result.attempt, scenario)
            XCTAssertEqual(sender.sends, 0, scenario)
            XCTAssertTrue(try store.loadAnchorLedgerChecked().attempts.isEmpty, scenario)
            XCTAssertTrue(store.loadContinuationLedger().records.isEmpty, scenario)
            if ["user opened", "new reset", "missing permission"].contains(scenario) { XCTAssertEqual(w.readCount, 4, scenario) }
            if scenario == "missing permission" { XCTAssertEqual(result.reason.code, "preflight.usage_allowed") }
            if scenario == "account switched" { XCTAssertEqual(result.reason.code, "preflight.same_account") }
            if scenario == "closed during confirmation" {
                XCTAssertEqual(w.readCount, 3)
                XCTAssertEqual(w.now, opening.addingTimeInterval(63))
            }
            if ["late", "strict", "no target", "clock jumped", "host closed"].contains(scenario) {
                XCTAssertEqual(w.readCount, 2, scenario)
                XCTAssertLessThanOrEqual(w.now, opening.addingTimeInterval(28), scenario)
            }
        }
    }

    func testObservedOpeningDoesNotRecheckPreviouslyAttemptedTargets() throws {
        try enableAutomation(profile: RefreshProfile(name: "QA", refreshTimes: [LocalTime(10)]))
        for status in [AnchorStatus.failed, .notCounted, .unverified, .abandoned] {
            world.now = at(5)
            world.anchoredAt = at(0).addingTimeInterval(45)
            var prior = AnchorAttempt(trigger: .scheduled, reasonCode: "targets.anchor_on_time", startedAt: at(4), targetAt: at(10), accountTag: "acct")
            prior.status = status
            try store.updateAnchorLedger { $0.attempts = [prior] }
            let reads = world.readCount
            XCTAssertNil(executor().run(trigger: .scheduled, expectedTarget: at(10)).attempt)
            XCTAssertEqual(world.readCount - reads, 2)
            XCTAssertEqual(try store.loadAnchorLedgerChecked().attempts, [prior])
        }
        XCTAssertEqual(sender.sends, 0)
    }

    // MARK: Review 12-26 P0 regressions

    /// P0: pausing, switching automation off or changing the plan during the ~25 s of pre-send reads must cancel.
    func testConfigChangeDuringPreflightCancels() throws {
        let changes: [(String, (inout AppConfig) -> Void)] = [
            ("pause", { $0.paused = true }),
            ("automation off", { $0.automation.backgroundRequests = false }),
            ("switch profile", { $0.upsertProfile(RefreshProfile(name: "晚间", refreshTimes: [LocalTime(21)]), activate: true) }),
        ]
        for (label, change) in changes {
            try setUpWithError()
            try enableAutomation()
            let store = self.store!
            world.midRead = { _ = try? store.update(by: "user") { change(&$0) } }
            let result = executor().run(trigger: .scheduled)
            XCTAssertEqual(sender.sends, 0, label)
            XCTAssertTrue(["executor.config_changed", "engine.paused"].contains(result.reason.code), "\(label): \(result.reason.code)")
            XCTAssertTrue(store.loadAnchorLedger().attempts.isEmpty, label)
        }
    }

    func testInvalidBackupStopsDispatchEvenIfRevisionWasNotBumped() throws {
        try enableAutomation(profile: .standardDay(id: "primary", name: "Day"))
        var invalid = try store.load()
        invalid.profiles.append(.standardDay(id: "backup", name: "Day"))
        let bytes = try ConfigStore.encoder.encode(invalid)
        let url = store.configURL
        world.midRead = {
            do { try bytes.write(to: url, options: .atomic) }
            catch { XCTFail("Failed to replace the fixture: \(error)") }
        }
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "executor.config_changed")
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "engine.plan_invalid")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertTrue(try store.loadAnchorLedgerChecked().attempts.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    /// P0: one target is processed once. 09:00–24:00 with only 10:00 used to open at ~05:00, 10:01 and 15:01.
    func testOneTargetIsServedOnce() throws {
        try enableAutomation(profile: RefreshProfile(name: "长段", workBlocks: [FocusBlock(parsing: "09:00-24:00")!],
                                                     refreshTimes: [LocalTime(10)]))
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed)
        XCTAssertEqual(store.loadAnchorLedger().last?.targetAt, at(10))
        for time in [at(10, 1), at(15, 1), at(20)] {
            world.now = time
            let r = executor().run(trigger: .scheduled)
            XCTAssertNil(r.attempt, "\(time): \(r.reason.code)")
        }
        XCTAssertEqual(sender.sends, 1)
    }

    /// The normal back-to-back plan still relays at each refresh.
    func testRelayStillWorksForChainedTargets() throws {
        try enableAutomation(profile: RefreshProfile(name: "三段", workBlocks: Plan.classicWeekdays().week["mon"]!.blocks,
                                                     refreshTimes: [LocalTime(10), LocalTime(15), LocalTime(20)]))
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.targetAt, at(10))
        world.now = at(10, 1)
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.targetAt, at(15))
        world.now = at(15, 3)   // the 10:01 relay (sent ~10:01:30) refreshes ~15:01:30
        let third = executor().run(trigger: .scheduled)
        XCTAssertEqual(third.attempt?.targetAt, at(20), third.reason.code + " " + third.reason.message)
        XCTAssertEqual(sender.sends, 3)
    }

    /// P0: an unverified send is never re-sent for the same target, even when the window later reads idle.
    func testUnverifiedIsNotResent() throws {
        try enableAutomation()
        sender.counts = false
        world.failSingleReads = true
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .unverified)
        world.failSingleReads = false
        world.advance(11 * 60)
        let again = executor().run(trigger: .scheduled)
        XCTAssertNil(again.attempt, again.reason.code)
        XCTAssertEqual(sender.sends, 1)
    }

    /// P0: a ledger that exists but cannot be decoded stops dispatch and is left untouched.
    func testCorruptLedgerStopsDispatchAndIsKept() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: store.anchorsURL)
        let r = executor().run(trigger: .manual)
        XCTAssertEqual(r.reason.code, "executor.ledger_corrupt")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(try String(contentsOf: store.anchorsURL, encoding: .utf8), "{not json")
        let moved = try XCTUnwrap(store.setAsideCorruptLedger())
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertNotNil(try? store.loadAnchorLedgerChecked())
    }

    /// P0: missing identity or quota evidence never reaches the sender.
    func testInsufficientEvidenceIsRefused() throws {
        let cases: [(String, (FakeWorld) -> Void, String)] = [
            ("no account tag", { $0.noTags = true }, "preflight.same_account"),
            ("no weekly read", { $0.weeklyMissing = true }, "preflight.weekly_invalid"),
            ("no usage permission", { $0.allowedMissing = true }, "preflight.usage_allowed"),
            ("240-minute window", { $0.windowMinutes = 240 }, "preflight.short_window"),
            ("expired and exhausted read", { $0.expiredExhausted = true }, "preflight.window_state"),
        ]
        for (label, setup, code) in cases {
            try setUpWithError()
            setup(world)
            let r = executor().run(trigger: .manual)
            XCTAssertEqual(sender.sends, 0, label)
            XCTAssertEqual(r.reason.code, code, label)
        }
    }

    /// P0: a read-back from another account cannot claim the window as ours.
    func testAccountChangeDuringReadBackIsNotConfirmed() throws {
        world.tags = ["a", "a", "b", "b", "b"]
        let a = try XCTUnwrap(executor().run(trigger: .manual).attempt)
        XCTAssertEqual(a.status, .unverified)
        XCTAssertEqual(a.note, "account_changed")
    }

    /// The user opening the window between our two reads is recognised (and nothing is sent).
    func testUserOpenedDuringPreflight() throws {
        let world = self.world!
        world.midRead = {
            world.lock.lock(); world.anchoredAt = world.now.addingTimeInterval(-3); world.used = 2; world.lock.unlock()
        }
        let r = executor().run(trigger: .manual)
        XCTAssertEqual(r.reason.code, "preflight.user_opened")
        XCTAssertEqual(sender.sends, 0)
    }

    func testScheduledRequiresConsent() throws {
        let result = executor().run(trigger: .scheduled)
        XCTAssertEqual(result.reason.code, "executor.consent_off")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(world.readCount, 0, "no reads either")
    }

    func testScheduledAnchorIsSentOnceAndConfirmed() throws {
        try enableAutomation()
        let result = executor().run(trigger: .scheduled)
        guard case .attempted(let attempt, let preflight) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(sender.sends, 1)
        XCTAssertTrue(preflight.passed)
        XCTAssertEqual(preflight.decision?.code, "targets.anchor_on_time")
        XCTAssertEqual(attempt.status, .confirmed)
        XCTAssertEqual(attempt.exit, "ok")
        XCTAssertEqual(attempt.resetsAt, world.anchoredAt?.addingTimeInterval(300 * 60))
        let ledger = store.loadAnchorLedger()
        XCTAssertEqual(ledger.attempts.count, 1)
        XCTAssertEqual(ledger.attempts[0].status, .confirmed)
        XCTAssertGreaterThanOrEqual(store.loadHistory().count, 3, "pre- and post-reads are recorded for statistics")

        XCTAssertEqual(store.loadEvents().last?.code, "anchor.confirmed", "every outcome is logged")
        // Running again immediately must not send a second request.
        world.advance(60)
        let again = executor().run(trigger: .scheduled)
        XCTAssertEqual(sender.sends, 1)
        // Per-identity rules run after the reads: either the running window or the recent confirmation stops it.
        XCTAssertTrue(["executor.recently_confirmed", "preflight.window_idle", "engine.window_active"].contains(again.reason.code), again.reason.code)
        XCTAssertEqual(store.loadAnchorLedger().attempts.count, 1)
    }

    func testDryRunSendsNothingAndWritesNoLedger() throws {
        let result = executor().run(trigger: .manual, dryRun: true)
        guard case .dryRun(let p) = result else { return XCTFail("\(result)") }
        XCTAssertTrue(p.passed)
        XCTAssertEqual(sender.sends, 0)
        XCTAssertTrue(store.loadAnchorLedger().attempts.isEmpty)
    }

    func testActiveWindowIsNeverAnchored() throws {
        world.anchoredAt = world.now.addingTimeInterval(-3600)
        world.used = 40
        for (zone, resetTime) in [(cal.timeZone.identifier, "09:00"), ("UTC", "01:00")] {
            try store.update(by: "test") { $0.plan.timeZoneIdentifier = zone }
            let result = executor().run(trigger: .manual)
            XCTAssertEqual(result.reason.code, "preflight.window_idle")
            XCTAssertTrue(result.reason.message.contains("已用 40%"), result.reason.message)
            XCTAssertTrue(result.reason.message.contains("\(resetTime) 刷新"), result.reason.message)
            XCTAssertTrue(result.reason.message.contains("之后再试"), result.reason.message)
            XCTAssertFalse(result.reason.message.contains("fixed_reset"), "no internal evidence codes for an active window")
            XCTAssertEqual(sender.sends, 0)
        }
    }

    func testApiKeyAccountIsRefused() throws {
        world.accountType = "apiKey"
        let result = executor().run(trigger: .manual)
        XCTAssertEqual(result.reason.code, "preflight.account")
        XCTAssertEqual(sender.sends, 0)
    }

    func testAccountSwitchBetweenReadsIsRefused() throws {
        world.tags = ["a", "b"]
        XCTAssertEqual(executor().run(trigger: .manual).reason.code, "preflight.same_account")
        XCTAssertEqual(sender.sends, 0)
    }

    func testWeeklyQuotaLowIsRefused() throws {
        world.weeklyUsed = 97
        XCTAssertEqual(executor().run(trigger: .manual).reason.code, "preflight.weekly")
        XCTAssertEqual(sender.sends, 0)
    }

    func testStrategySaysWaitIsRefused() throws {
        try enableAutomation()
        world.now = cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 3))!
        let result = executor().run(trigger: .scheduled)
        XCTAssertEqual(result.reason.code, "preflight.strategy")
        XCTAssertEqual(sender.sends, 0)
    }

    func testRequestThatDoesNotCountIsRecordedAndBackedOff() throws {
        sender.counts = false
        let result = executor().run(trigger: .manual)
        XCTAssertEqual(result.attempt?.status, .notCounted)
        XCTAssertEqual(sender.sends, 1)
        world.advance(60)
        XCTAssertEqual(executor().run(trigger: .manual).reason.code, "executor.backoff")
        XCTAssertEqual(sender.sends, 1)
        world.advance(11 * 60)
        _ = executor().run(trigger: .manual)
        XCTAssertEqual(sender.sends, 2, "one bounded retry after the backoff")
        world.advance(11 * 60)
        XCTAssertEqual(executor().run(trigger: .manual).reason.code, "executor.attempt_cap")
        XCTAssertEqual(sender.sends, 2)
    }

    func testLaunchFailureIsFailed() throws {
        sender.exit = .launchFailed
        XCTAssertEqual(executor().run(trigger: .manual).attempt?.status, .failed)
    }

    func testBusyLockSkips() throws {
        let held = try XCTUnwrap(store.tryAcquireExecutorLock())
        defer { held.release() }
        XCTAssertEqual(executor().run(trigger: .manual).reason.code, "executor.busy")
        XCTAssertEqual(sender.sends, 0)
    }

    // MARK: Review 12-26 v2 regressions

    /// v2 P0: only the verified target strategies may send in the background; the others stay for simulation and
    /// manual anchoring. Clearing the refresh times stops dispatch whatever the strategy.
    func testOnlyTargetStrategiesSendInBackground() throws {
        for id in ["earliest", "lookahead", "protect-next", "natural"] {
            try setUpWithError()
            try enableAutomation(strategy: id)
            world.advance(60)
            let r = executor().run(trigger: .scheduled)
            XCTAssertEqual(r.reason.code, "executor.strategy_not_allowed", id)
            XCTAssertEqual(sender.sends, 0, id)
        }
        // targets-strict is allowed (it serves explicit targets).
        try setUpWithError()
        try enableAutomation(strategy: "targets-strict")
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed)

        // Empty refresh times with a profile: nothing is sent, even for the allowed strategy.
        try setUpWithError()
        try enableAutomation(profile: RefreshProfile(name: "空", workBlocks: [FocusBlock(parsing: "08:00-12:00")!], refreshTimes: []))
        let r = executor().run(trigger: .scheduled)
        XCTAssertEqual(r.reason.code, "executor.no_targets")
        XCTAssertEqual(sender.sends, 0)

        // Manual anchoring keeps its own meaning and still works with any strategy.
        try setUpWithError()
        try enableAutomation(strategy: "lookahead")
        XCTAssertEqual(executor().run(trigger: .manual).attempt?.status, .confirmed)
    }

    /// v2 P0: contradictory readings never reach the sender.
    func testContradictoryReadingsAreRefused() throws {
        let cases: [(String, (FakeWorld) -> Void, String)] = [
            ("other pool", { $0.pool = "other" }, "preflight.pool"),
            ("limit reached while floating", { $0.limitReachedWhileFloating = true }, "preflight.window_state"),
            ("weekly period 1440 min", { $0.weeklyMinutes = 1_440 }, "preflight.weekly_invalid"),
            ("weekly reset already past", { $0.weeklyResetPast = true }, "preflight.weekly_invalid"),
            ("floating reset 500 min ahead", { $0.floatingLeadExtra = 200 * 60 }, "preflight.window_state"),
        ]
        for (label, setup, code) in cases {
            try setUpWithError()
            setup(world)
            let r = executor().run(trigger: .manual)
            XCTAssertEqual(sender.sends, 0, label)
            XCTAssertEqual(r.reason.code, code, label)
        }
    }

    /// v2 P0: the read-back must agree on window length and pool; otherwise the outcome stays unknown.
    func testReadBackMustMatchWindowAndPool() throws {
        world.postWindowMinutes = 240
        let a = try XCTUnwrap(executor().run(trigger: .manual).attempt)
        XCTAssertEqual(a.status, .unverified)
        XCTAssertEqual(a.note, "window_changed")
        XCTAssertEqual(sender.sends, 1)

        try setUpWithError()
        world.postPool = "other"
        let b = try XCTUnwrap(executor().run(trigger: .manual).attempt)
        XCTAssertEqual(b.status, .unverified)
        XCTAssertEqual(b.note, "pool_changed")
    }

    /// Launch scope 12-26: no long-term binding. Opening follows the machine rule and the current eligible login;
    /// identity still links records: A's confirmed window or handled target neither blocks nor stands in for B.
    func testCurrentLoginRuleWithoutBinding() throws {
        try enableAutomation()
        try store.update(by: "test") { $0.automation.authorizedAccountTag = "someone-else" }   // legacy field: ignored
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed, "the old binding no longer blocks")

        // A confirmed a window for 10:00; the login switches to B at 10:01 for the 15:00 target: B is served.
        try setUpWithError()
        try enableAutomation(profile: RefreshProfile(name: "三段", workBlocks: Plan.classicWeekdays().week["mon"]!.blocks,
                                                     refreshTimes: [LocalTime(10), LocalTime(15), LocalTime(20)]))
        world.tags = Array(repeating: "A", count: 5)
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.accountTag, "A")
        world.now = at(10, 1)
        world.readCount = 0
        world.tags = Array(repeating: "B", count: 10)
        let b = executor().run(trigger: .scheduled)
        XCTAssertEqual(b.attempt?.accountTag, "B", b.reason.code + " " + b.reason.message)
        XCTAssertEqual(b.attempt?.targetAt, at(15))
        XCTAssertEqual(sender.sends, 2)
    }

    /// An upgrade from a version whose consent named one account never sends until the machine rule is confirmed.
    func testLegacyConsentNeedsRuleConfirmation() throws {
        try enableAutomation()
        try store.update(by: "test") { $0.automation.ruleVersion = 0 }
        let r = executor().run(trigger: .scheduled)
        XCTAssertEqual(r.reason.code, "engine.rule_unconfirmed")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(world.readCount, 0)
    }

    /// Launch scope 12-26: background sending is for personal Plus only (other plans: planning and manual tools).
    func testOnlyPlusSendsInBackground() throws {
        try enableAutomation()
        world.planType = "team"
        let r = executor().run(trigger: .scheduled)
        XCTAssertEqual(r.reason.code, "preflight.plan")
        XCTAssertEqual(sender.sends, 0)
        XCTAssertEqual(executor().run(trigger: .manual).attempt?.status, .confirmed, "manual opening is the user's own call")
    }

    /// Review 12-26 v3 P0.2: a bad first read is not masked by a good second one.
    func testEachPreReadMustPass() throws {
        let cases: [(String, (inout QuotaReading) -> Void)] = [
            ("first read other pool", { $0.pool = "other" }),
            ("first read usage not allowed", { $0.ordinaryUsageAllowed = false }),
            ("first read limit reached", { $0.limitReached = true }),
            ("first read no weekly", { $0.weekly = nil }),
            ("first read used 5 %", { $0.short?.usedPercent = 5 }),
            ("first read negative percent", { $0.short?.usedPercent = -5 }),
        ]
        for (label, mutate) in cases {
            try setUpWithError()
            world.mutateFirstRead = mutate
            let r = executor().run(trigger: .manual)
            XCTAssertEqual(sender.sends, 0, "\(label): \(r.reason.code)")
        }
    }

    /// "Pause for today" stops scheduled sending until the next midnight; indefinite pause still wins.
    func testPauseForToday() throws {
        try enableAutomation()
        try store.update(by: "test") { $0.pausedUntil = TemporaryPause(until: self.at(0, day: 5)) }
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "engine.paused_today")
        XCTAssertEqual(sender.sends, 0)
        world.now = at(5, day: 5)
        try store.update(by: "test") { $0.plan.timeZoneIdentifier = "Asia/Shanghai" }
        let next = executor().run(trigger: .scheduled)
        XCTAssertNotEqual(next.reason.code, "engine.paused_today", "expired at midnight")
    }

    /// Review 12-26 v3: switching the language during the pre-send checks does not cancel the run.
    func testLanguageChangeDuringPreflightDoesNotCancel() throws {
        try enableAutomation()
        let store = self.store!
        world.midRead = { _ = try? store.update(by: "user") { $0.language = .en } }
        XCTAssertEqual(executor().run(trigger: .scheduled).attempt?.status, .confirmed)
        L10n.current = .zh
    }

    func testPausedScheduledSkips() throws {
        try enableAutomation()
        try store.update(by: "test") { $0.paused = true }
        XCTAssertEqual(executor().run(trigger: .scheduled).reason.code, "engine.paused")
        XCTAssertEqual(sender.sends, 0)
    }
}

#if !os(Windows) // POSIX shell fixtures; Windows exercises the packaged sender against a native test executable.
final class CodexExecSenderTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-sender-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Writes an executable shell script standing in for `codex`.
    func fakeCodex(_ body: String) throws -> String {
        let url = dir.appendingPathComponent("codex")
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url.path
    }

    func testArgumentsEnvironmentAndSuccess() throws {
        let record = dir.appendingPathComponent("record.txt").path
        let exe = try fakeCodex("""
        for a in "$@"; do echo "ARG:$a" >> "\(record)"; done
        echo "ENV_KEY:${OPENAI_API_KEY:-unset}" >> "\(record)"
        echo "ENV_BASE:${OPENAI_BASE_URL:-unset}" >> "\(record)"
        echo "ENV_HOME:${CODEX_HOME:-unset}" >> "\(record)"
        echo "PWD:$(pwd)" >> "\(record)"
        echo '{"type":"thread.started"}'
        echo '{"type":"turn.completed"}'
        exit 0
        """)
        let sender = CodexExecSender(executable: exe, workingDirectory: dir.path, model: nil,
                                     baseEnvironment: ["PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "sk-should-be-stripped",
                                                       "OPENAI_BASE_URL": "https://example.invalid", "CODEX_HOME": "/tmp/ch"])
        let result = sender.send(timeout: 20)
        XCTAssertEqual(result.exit, .ok)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.turnFailed)
        XCTAssertFalse(result.usageLimitHint)
        let lines = try String(contentsOfFile: record, encoding: .utf8).split(separator: "\n").map(String.init)
        let args = lines.filter { $0.hasPrefix("ARG:") }.map { String($0.dropFirst(4)) }
        XCTAssertEqual(args.first, "exec")
        for flag in ["--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check", "--json"] {
            XCTAssertTrue(args.contains(flag), flag)
        }
        XCTAssertEqual(args[args.firstIndex(of: "-s")! + 1], "read-only")
        XCTAssertEqual(args[args.firstIndex(of: "-C")! + 1], dir.path)
        XCTAssertEqual(args.last, CodexExecSender.prompt)
        XCTAssertFalse(args.contains("-m"), "no model is forced unless configured")
        XCTAssertTrue(lines.contains("ENV_KEY:unset"), "API key must not reach the child")
        XCTAssertTrue(lines.contains("ENV_BASE:unset"), "base URL override must not reach the child")
        XCTAssertTrue(lines.contains("ENV_HOME:/tmp/ch"), "CODEX_HOME is kept (auth lives there)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("PWD:") && $0.hasSuffix(dir.lastPathComponent) })
        XCTAssertFalse(args.contains { $0.contains("dangerously") })
    }

    func testModelOverride() {
        let sender = CodexExecSender(executable: "/x/codex", workingDirectory: "/w", model: "small-model", baseEnvironment: [:])
        let args = sender.arguments
        XCTAssertEqual(args[args.firstIndex(of: "-m")! + 1], "small-model")
        XCTAssertEqual(args.last, CodexExecSender.prompt)
        XCTAssertEqual(sender.commandLine.first, "/x/codex")
        XCTAssertTrue(sender.environment["PATH"]?.contains("/usr/bin") ?? false)
    }

    func testFailureAndUsageLimitClassification() throws {
        let exe = try fakeCodex("""
        echo '{"type":"turn.failed","error":{"message":"You have hit your usage limit."}}'
        exit 1
        """)
        let result = CodexExecSender(executable: exe, workingDirectory: dir.path, baseEnvironment: ["PATH": "/usr/bin:/bin"]).send(timeout: 20)
        XCTAssertEqual(result.exit, .nonzero)
        XCTAssertEqual(result.exitCode, 1)
        XCTAssertTrue(result.turnFailed)
        XCTAssertTrue(result.usageLimitHint)
    }

    func testTimeoutAndLaunchFailure() throws {
        let exe = try fakeCodex("sleep 30\n")
        let started = Date()
        let result = CodexExecSender(executable: exe, workingDirectory: dir.path, baseEnvironment: ["PATH": "/usr/bin:/bin"]).send(timeout: 1)
        XCTAssertEqual(result.exit, .timeout)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let missing = CodexExecSender(executable: dir.appendingPathComponent("nope").path, workingDirectory: dir.path, baseEnvironment: [:]).send(timeout: 5)
        XCTAssertEqual(missing.exit, .launchFailed)
    }
}
#endif
