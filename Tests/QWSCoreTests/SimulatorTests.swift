import XCTest
@testable import QWSCore

final class SimulatorTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2027, month: 1, day: 4 + day, hour: h, minute: m))!
    }

    /// One heavy 08–12 block on Monday; a full window lasts `heavyHours`.
    /// `sleepUntil`: the Mac is awake 00:00–01:00, then sleeps until that hour.
    func singleBlockScenario(heavyHours: Double, sleepUntil: Int? = nil, weeklyCapacity: Double? = nil) -> Scenario {
        var plan = Plan()
        plan.timeZoneIdentifier = "Asia/Shanghai"
        plan.week["mon"] = DayPlan(blocks: [FocusBlock(parsing: "08:00-12:00")!])
        let awake = sleepUntil.map { [DateInterval(start: at(0, 0), end: at(0, 1)), DateInterval(start: at(0, $0), end: at(1, 0))] }
            ?? [DateInterval(start: at(-1, 0), end: at(2, 0))]
        return Scenario(id: "single", title: "", summary: "", calendar: cal, start: at(0, 0), days: 1, plan: plan,
                        demand: [DemandSession(start: at(0, 8), end: at(0, 12), percentPerHour: 100 / heavyHours)],
                        awake: awake, rules: QuotaRules(weeklyCapacity: weeklyCapacity))
    }

    func testNaturalExhaustsMidBlock() {
        let r = Simulator.run(singleBlockScenario(heavyHours: 2), strategy: NaturalStrategy())
        XCTAssertEqual(r.metrics.interruptedMinutes, 120, accuracy: 0.5)
        XCTAssertEqual(r.metrics.userAnchors, 1)
        XCTAssertEqual(r.metrics.appAnchors, 0)
    }

    func testLookaheadAddsMidBlockRefresh() throws {
        let r = Simulator.run(singleBlockScenario(heavyHours: 2), strategy: try StrategyRegistry.make("lookahead", ["heavyHours": 2]),
                              options: SimulationOptions(recordEvents: true))
        XCTAssertEqual(r.metrics.interruptedMinutes, 0, accuracy: 1.5)
        XCTAssertEqual(r.metrics.appAnchors, 1)
        XCTAssertEqual(r.events.first { $0.kind == .appAnchor }?.time, at(0, 5))
        XCTAssertEqual(r.metrics.blocksWithMidRefresh, 1)
    }

    func testSleepingMacMissesPlanAndDoesNotReplay() throws {
        let r = Simulator.run(singleBlockScenario(heavyHours: 2, sleepUntil: 7), strategy: try StrategyRegistry.make("targets-strict"),
                              options: SimulationOptions(recordEvents: true))
        XCTAssertEqual(r.metrics.plannedMissedAsleep, 1)
        XCTAssertEqual(r.metrics.appAnchors, 0, "a missed 05:00 anchor must not be sent late")
        XCTAssertEqual(r.metrics.interruptedMinutes, 120, accuracy: 0.5)
    }

    func testAppNeverAnchorsDuringActiveWindow() throws {
        for id in StrategyRegistry.all.map(\.id) {
            for scenario in SyntheticScenarios.all(.init(days: 3)) {
                let r = Simulator.run(scenario, strategy: try StrategyRegistry.make(id), options: SimulationOptions(recordEvents: true))
                var activeUntil: Date? = nil
                for e in r.events.sorted(by: { ($0.time, $0.kind == .refresh ? 0 : 1) < ($1.time, $1.kind == .refresh ? 0 : 1) }) {
                    switch e.kind {
                    case .refresh: activeUntil = nil
                    case .appAnchor, .userAnchor:
                        if let u = activeUntil { XCTFail("\(id)/\(scenario.id): anchor at \(e.time) while active until \(u)") }
                        activeUntil = e.time.addingTimeInterval(300 * 60)
                    default: break
                    }
                }
            }
        }
    }

    func testNaturalNeverSendsAndSimulationIsDeterministic() {
        let s = SyntheticScenarios.make("mixed-alwayson", .init(days: 7))!
        let a = Simulator.run(s, strategy: NaturalStrategy())
        let b = Simulator.run(SyntheticScenarios.make("mixed-alwayson", .init(days: 7))!, strategy: NaturalStrategy())
        XCTAssertEqual(a.metrics, b.metrics)
        XCTAssertEqual(a.metrics.appAnchors, 0)
    }

    func testWeeklyGateBlocksAppAnchors() throws {
        var s = singleBlockScenario(heavyHours: 2, weeklyCapacity: 3)
        s.demand.insert(DemandSession(start: at(0, 0), end: at(0, 0, 3), percentPerHour: 60), at: 0) // uses ~3 %, weekly empty
        let r = Simulator.run(s, strategy: try StrategyRegistry.make("lookahead", ["heavyHours": 2]))
        XCTAssertEqual(r.metrics.appAnchors, 0)
        XCTAssertGreaterThan(r.metrics.weeklyBlockedMinutes, 200)
    }

    func testForecastFromActiveWindow() throws {
        var plan = Plan.classicWeekdays()
        plan.timeZoneIdentifier = "Asia/Shanghai"
        let now = at(0, 9)
        let view = ShortWindowView(phase: .active, confirmed: true, resetsAt: at(0, 13), usedPercent: 20, observedAt: now, evidence: "t")
        let f = Forecaster.forecast(plan: plan, strategy: NaturalStrategy(), window: view, now: now, hours: 12)
        XCTAssertEqual(f.first?.kind, .refresh)
        XCTAssertEqual(f.first?.time, at(0, 13))
        XCTAssertTrue(f.contains { $0.kind == .userAnchor && $0.time == at(0, 13) })
    }
}
