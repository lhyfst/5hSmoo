import XCTest
@testable import QWSCore

/// Launch scope 12-26 §3 / review v3 §4: re-evaluate the rest of the day on wake, conservatively.
final class WakeReplanTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return c }()
    func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: h, minute: m))! }
    func plan(_ blocks: [String], _ refresh: [Int]) -> Plan {
        RefreshProfile(name: "x", workBlocks: blocks.map { FocusBlock(parsing: $0)! }, refreshTimes: refresh.map { LocalTime($0) })
            .plan(timeZoneIdentifier: "Asia/Shanghai")
    }

    /// Three heavy blocks, woke at 07:30 (past the 07:24 limit for 11:00): opening now is clearly better.
    func testOpensNowWhenItClearlyHelps() throws {
        let p = plan(["09:00-13:00", "14:00-18:00", "19:00-24:00"], [11, 16, 21])
        let o = try XCTUnwrap(WakeReplan.evaluate(plan: p, strategy: try StrategyRegistry.make("targets"), now: at(7, 30), windowIdle: true))
        XCTAssertTrue(o.openNow, "\(o)")
        XCTAssertGreaterThanOrEqual(o.keepPlanMinutes - o.openNowMinutes, WakeReplan.minGain)
    }

    /// Two blocks with a six-hour gap: opening now would take away the 16:00 pre-open for the evening; keep the plan.
    func testKeepsPlanWhenOpeningNowHurtsLater() throws {
        let p = plan(["09:00-13:00", "19:00-23:00"], [11, 21])
        let o = try XCTUnwrap(WakeReplan.evaluate(plan: p, strategy: try StrategyRegistry.make("targets"), now: at(7, 30), windowIdle: true))
        XCTAssertFalse(o.openNow, "\(o)")
    }

    /// Never changes anything when the strategy would open anyway, when the window is not idle, or in strict mode.
    func testOnlyAppliesWhenFlexibleWouldSkip() throws {
        let p = plan(["09:00-13:00", "14:00-18:00", "19:00-24:00"], [11, 16, 21])
        XCTAssertNil(WakeReplan.evaluate(plan: p, strategy: try StrategyRegistry.make("targets"), now: at(7, 0), windowIdle: true),
                     "07:00 is still within the late window: the strategy opens by itself")
        XCTAssertNil(WakeReplan.evaluate(plan: p, strategy: try StrategyRegistry.make("targets"), now: at(7, 30), windowIdle: false))
        XCTAssertNil(WakeReplan.evaluate(plan: p, strategy: try StrategyRegistry.make("targets-strict"), now: at(7, 30), windowIdle: true))
    }

    func testMissExplanationOnlySaysAsleepWithEvidence() {
        L10n.current = .zh
        let a = MissExplainer.text(missedTarget: at(11), plannedAnchor: at(6), sleptThrough: true, wokeAt: at(7, 30),
                                   nextChance: nil, expectedRefresh: at(12, 30), calendar: cal)
        XCTAssertTrue(a.contains("06:00 时 Mac 在睡眠") && a.contains("12:30"), a)
        let b = MissExplainer.text(missedTarget: at(11), plannedAnchor: at(6), sleptThrough: false, wokeAt: nil,
                                   nextChance: at(11), expectedRefresh: nil, calendar: cal)
        XCTAssertTrue(b.contains("未能按时执行") && !b.contains("睡眠") && b.contains("下一次机会是 11:00"), b)
    }
}

extension WakeReplanTests {
    func testEngineOpensOnWakeOnlyRightAfterWaking() throws {
        let p = plan(["09:00-13:00", "14:00-18:00", "19:00-24:00"], [11, 16, 21])
        let s = try StrategyRegistry.make("targets")
        let idle = ShortWindowView(phase: .unanchored, confirmed: true, usedPercent: 0, observedAt: at(7, 30), evidence: "t")
        let woke = DecisionEngine.evaluate(EngineInput(now: at(7, 30), plan: p, strategy: s, paused: false, window: idle, justWoke: true))
        guard case .anchorNow(let r) = woke else { return XCTFail("\(woke)") }
        XCTAssertEqual(r.code, "wake.open_now")
        XCTAssertEqual(r.target, at(11), "the missed first target is the one served (each target once)")
        let normal = DecisionEngine.evaluate(EngineInput(now: at(7, 30), plan: p, strategy: s, paused: false, window: idle, justWoke: false))
        if case .anchorNow = normal { XCTFail("no wake, no change to the strategy") }
    }
}
