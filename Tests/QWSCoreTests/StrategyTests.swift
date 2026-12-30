import XCTest
@testable import QWSCore

final class StrategyTests: XCTestCase {
    var plan: Plan = {
        var p = Plan.classicWeekdays()
        p.timeZoneIdentifier = "Asia/Shanghai"
        return p
    }()

    func at(_ h: Int, _ m: Int = 0, day: Int = 4) -> Date {
        plan.calendar().date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))!
    }

    func ctx(_ now: Date) -> StrategyContext { StrategyContext(now: now, plan: plan) }

    func testNaturalNeverAnchors() {
        guard case .hold = NaturalStrategy().decide(ctx(at(5))) else { return XCTFail() }
    }

    func testTargetsPlansBackFromTarget() throws {
        let s = try StrategyRegistry.make("targets")
        XCTAssertEqual(s.decide(ctx(at(3))).plannedAnchor, at(5))
        guard case .anchorNow(let r) = s.decide(ctx(at(5))) else { return XCTFail("on time") }
        XCTAssertEqual(r.code, "targets.anchor_on_time")
        // Woke at 06:00: refresh 11:00 still lands well inside 08–12 → fire late.
        guard case .anchorNow(let late) = s.decide(ctx(at(6))) else { return XCTFail("late") }
        XCTAssertEqual(late.code, "targets.anchor_late_within_block")
        // 12-23 real run: decided at 05:00:04, sent at 05:00:33 after the two confirming reads — still on time.
        guard case .anchorNow(let slight) = s.decide(ctx(at(5).addingTimeInterval(33))) else { return XCTFail("slight") }
        XCTAssertEqual(slight.code, "targets.anchor_on_time")
        // Woke at 07:00: refresh 12:00 would be at the block edge → skip to 15:00 target.
        XCTAssertEqual(s.decide(ctx(at(7))).plannedAnchor, at(10))
    }

    /// Review 12-26: a target whose time has passed, or that was already handled, is never served late.
    func testPastAndHandledTargetsAreSkipped() throws {
        var p = Plan()
        p.timeZoneIdentifier = "Asia/Shanghai"
        p.week["mon"] = DayPlan(blocks: [FocusBlock(parsing: "09:00-24:00")!], targets: [LocalTime(10)])
        let s = try StrategyRegistry.make("targets")
        let c = { (now: Date, handled: [Date]) in StrategyContext(now: now, plan: p, handledTargets: handled) }
        XCTAssertEqual(s.decide(c(self.at(5), [])).reason.target, self.at(10))
        guard case .hold = s.decide(c(self.at(10, 1), [])) else { return XCTFail("10:00 is due; no late anchor for it") }
        guard case .hold = s.decide(c(self.at(6), [self.at(10)])) else { return XCTFail("handled target is skipped") }
        guard case .anchorNow = s.decide(c(self.at(6), [])) else { return XCTFail("late but before the target is fine") }
    }

    func testStrictTargetsSkipLateAnchors() throws {
        let s = try StrategyRegistry.make("targets-strict")
        XCTAssertEqual(s.decide(ctx(at(6))).plannedAnchor, at(10))
        guard case .anchorNow = s.decide(ctx(at(5, 5))) else { return XCTFail("within tolerance") }
    }

    func testEarliestFiresWhenWindowCoversFocus() throws {
        let s = try StrategyRegistry.make("earliest")
        XCTAssertEqual(s.decide(ctx(at(1))).plannedAnchor, at(3, 30))
        guard case .anchorNow = s.decide(ctx(at(6))) else { return XCTFail() }
    }

    func testLookaheadPicksMidMorningRefreshFromMidnight() throws {
        let s = try StrategyRegistry.make("lookahead")
        let d = s.decide(ctx(at(0)))
        XCTAssertEqual(d.plannedAnchor, at(5), "\(d)")
    }

    func testLookaheadDoesNothingWhenUserWillAnchorAnyway() throws {
        let s = try StrategyRegistry.make("lookahead")
        guard case .hold(let r, _) = s.decide(ctx(at(8, 30))) else { return XCTFail() }
        XCTAssertEqual(r.code, "lookahead.no_gain")
    }

    func testLookaheadWithoutHeavyLoadHolds() throws {
        // If a full window lasts longer than any block, no anchor can reduce interruptions.
        let s = try StrategyRegistry.make("lookahead", ["heavyHours": 5])
        guard case .hold = s.decide(ctx(at(0))) else { return XCTFail() }
    }

    func testProtectNextOnlyLooksAtNextBlock() throws {
        let s = try StrategyRegistry.make("protect-next")
        XCTAssertEqual(s.decide(ctx(at(0))).plannedAnchor, at(5))
    }

    func testRegistryRejectsBadParameters() {
        XCTAssertThrowsError(try StrategyRegistry.make("lookahead", ["nope": 1]))
        XCTAssertThrowsError(try StrategyRegistry.make("lookahead", ["heavyHours": 99]))
        XCTAssertThrowsError(try StrategyRegistry.make("unknown"))
        XCTAssertEqual(Set(StrategyRegistry.all.map(\.id)).count, StrategyRegistry.all.count)
    }

    // MARK: Engine gates

    func view(_ phase: WindowPhase, confirmed: Bool = true, at now: Date, resets: Date? = nil) -> ShortWindowView {
        ShortWindowView(phase: phase, confirmed: confirmed, resetsAt: resets, usedPercent: 0, observedAt: now, evidence: "test")
    }

    func engine(_ now: Date, _ v: ShortWindowView, strategy: SchedulingStrategy? = NaturalStrategy(), paused: Bool = false,
                weekly: Double? = nil, allowed: Bool? = nil) -> EngineAction {
        DecisionEngine.evaluate(EngineInput(now: now, plan: plan, strategy: strategy, paused: paused, window: v,
                                            weeklyUsedPercent: weekly, ordinaryUsageAllowed: allowed))
    }

    func testInvalidInactivePlanStopsAutomaticDispatchUntilRepaired() {
        var config = AppConfig()
        config.strategy = StrategySelection(id: "targets")
        config.automation.backgroundRequests = true
        config.automation.ruleVersion = AutomationConsent.currentRuleVersion
        config.upsertProfile(.standardDay(id: "active", name: "Day"), activate: true)
        config.upsertProfile(.standardDay(id: "other", name: "Day"))
        XCTAssertEqual(SendGate.ruleBlock(config: config, now: at(5), ledgerCorrupt: false)?.code, "engine.plan_invalid")
        config.profiles[1].name = "Other"
        XCTAssertNil(SendGate.ruleBlock(config: config, now: at(5), ledgerCorrupt: false))
    }

    func testEngineGates() throws {
        let now = at(5)
        let targets = try StrategyRegistry.make("targets")
        XCTAssertEqual(engine(now, view(.unanchored, at: now), strategy: targets).reason.code, "targets.anchor_on_time")
        XCTAssertEqual(engine(now, view(.unanchored, at: now), strategy: targets, paused: true).reason.code, "engine.paused")
        XCTAssertEqual(engine(now, view(.unanchored, at: now), strategy: nil).reason.code, "engine.observe_only")
        XCTAssertEqual(engine(now, view(.unanchored, confirmed: false, at: now), strategy: targets).reason.code, "engine.confirm_first")
        XCTAssertEqual(engine(now, view(.unanchored, at: now), strategy: targets, weekly: 97).reason.code, "engine.weekly_low")
        XCTAssertEqual(engine(now, view(.unanchored, at: now), strategy: targets, allowed: false).reason.code, "engine.usage_not_allowed")
        XCTAssertEqual(engine(now, view(.unanchored, at: now.addingTimeInterval(-600)), strategy: targets).reason.code, "engine.reading_stale")
        XCTAssertEqual(engine(now, view(.unknown, at: now), strategy: targets).reason.code, "engine.state_unknown")
        let active = engine(now, view(.active, at: now, resets: at(9)), strategy: targets)
        guard case .wait(let until, nil, let r) = active else { return XCTFail() }
        XCTAssertEqual(until, at(9))
        XCTAssertEqual(r.code, "engine.window_active")
    }
}
