import XCTest
@testable import QWSCore

final class PlanTextTests: XCTestCase {
    func testLenientBlocks() {
        let r = PlanText.parseBlocks("13:00–17:00，08:00-12:00、 18:00 ~ 22:00")
        XCTAssertEqual(r.invalid, [])
        XCTAssertEqual(r.blocks.map(\.description), ["08:00-12:00", "13:00-17:00", "18:00-22:00"])
        XCTAssertEqual(PlanText.parseBlocks("9:00到11:30").blocks.map(\.description), ["09:00-11:30"])
    }

    func testInvalidTokensAreReported() {
        let r = PlanText.parseBlocks("08:00-12:00, 12:00-11:00, lunch")
        XCTAssertEqual(r.blocks.count, 1)
        XCTAssertEqual(r.invalid, ["12:00-11:00", "lunch"])
        XCTAssertEqual(PlanText.parseTimes("24:00").invalid, ["24:00"])
    }

    func testTimesAndRoundTrip() {
        let r = PlanText.parseTimes("15：00, 10:00")
        XCTAssertEqual(r.times, [LocalTime(10), LocalTime(15)])
        XCTAssertEqual(PlanText.format(r.times), "10:00, 15:00")
        XCTAssertEqual(PlanText.parseBlocks("").blocks, [])
    }
}
