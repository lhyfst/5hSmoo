import XCTest
@testable import QWSCore

final class PlanTests: XCTestCase {
    var shanghai: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }

    func date(_ cal: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func testLocalTimeParsing() {
        XCTAssertEqual(LocalTime(parsing: "08:00")?.minuteOfDay, 480)
        XCTAssertEqual(LocalTime(parsing: "9:05")?.minuteOfDay, 545)
        XCTAssertEqual(LocalTime(parsing: "24:00")?.minuteOfDay, 1440)
        XCTAssertNil(LocalTime(parsing: "24:01"))
        XCTAssertNil(LocalTime(parsing: "8:5"))
        XCTAssertNil(LocalTime(parsing: "abc"))
        XCTAssertEqual(LocalTime(15, 0).description, "15:00")
    }

    func testWeekdaySets() {
        XCTAssertEqual(Weekday.parseSet("weekdays"), [.monday, .tuesday, .wednesday, .thursday, .friday])
        XCTAssertEqual(Weekday.parseSet("mon-wed,sat"), [.monday, .tuesday, .wednesday, .saturday])
        XCTAssertEqual(Weekday.parseSet("wed,wed"), [.wednesday])
        XCTAssertNil(Weekday.parseSet("funday"))
    }

    func testBlocksAndDerivedTargets() {
        var plan = Plan.classicWeekdays()
        plan.timeZoneIdentifier = "Asia/Shanghai"
        let cal = plan.calendar()
        let monday = date(cal, 2027, 1, 4)
        let blocks = plan.blocks(from: monday, to: monday.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0].start, date(cal, 2027, 1, 4, 8))
        XCTAssertEqual(blocks[2].end, date(cal, 2027, 1, 4, 22))
        let targets = plan.targets(from: monday, to: monday.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(targets.map(\.time), [10, 15, 20].map { date(cal, 2027, 1, 4, $0) })
        XCTAssertTrue(targets.allSatisfy { !$0.explicit && $0.block != nil })
        let saturday = date(cal, 2027, 1, 9)
        XCTAssertTrue(plan.blocks(from: saturday, to: saturday.addingTimeInterval(86_400), calendar: cal).isEmpty)
    }

    func testExceptionOverridesTemplateAndExplicitTargets() {
        var plan = Plan.classicWeekdays()
        plan.timeZoneIdentifier = "Asia/Shanghai"
        plan.apply([.setDate("2027-01-06", DayPlan(blocks: [FocusBlock(parsing: "13:00-17:00")!], targets: [LocalTime(15, 30)]))])
        let cal = plan.calendar()
        let wed = date(cal, 2027, 1, 6)
        let blocks = plan.blocks(from: wed, to: wed.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(blocks.count, 1)
        let targets = plan.targets(from: wed, to: wed.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets[0].time, date(cal, 2027, 1, 6, 15, 30))
        XCTAssertTrue(targets[0].explicit)
        plan.apply([.clearDate("2027-01-06")])
        XCTAssertEqual(plan.blocks(from: wed, to: wed.addingTimeInterval(86_400), calendar: cal).count, 3)
    }

    func testValidation() {
        var plan = Plan()
        plan.week["mon"] = DayPlan(blocks: [FocusBlock(parsing: "08:00-12:00")!, FocusBlock(parsing: "11:00-13:00")!],
                                   targets: [LocalTime(10), LocalTime(14)])
        let issues = plan.validate()
        XCTAssertTrue(issues.contains { $0.message.contains("重叠") })
        XCTAssertFalse(issues.contains { $0.message.contains("5 小时") }, "close refreshes are allowed (12-27); notes explain them")
        XCTAssertTrue(Plan.classicWeekdays(targets: [LocalTime(10), LocalTime(15), LocalTime(20)]).validate().isEmpty)
    }

    func testDSTDayKeepsWallClockBlocks() {
        var plan = Plan()
        plan.timeZoneIdentifier = "America/New_York"
        plan.week["sun"] = DayPlan(blocks: [FocusBlock(parsing: "01:00-04:00")!, FocusBlock(parsing: "08:00-12:00")!])
        let cal = plan.calendar()
        let dstDay = date(cal, 2027, 3, 14) // clocks jump 02:00 → 03:00
        let blocks = plan.blocks(from: dstDay, to: dstDay.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].duration, 2 * 3600, "01:00-04:00 is only two real hours on the spring-forward day")
        XCTAssertEqual(blocks[1].duration, 4 * 3600)
        XCTAssertEqual(cal.component(.hour, from: blocks[1].start), 8)
    }

    func testDateKeys() {
        let cal = shanghai
        XCTAssertNotNil(Plan.parseDateKey("2027-02-28", calendar: cal))
        XCTAssertNil(Plan.parseDateKey("2027-02-30", calendar: cal))
        XCTAssertNil(Plan.parseDateKey("2027/02/01", calendar: cal))
    }
}
