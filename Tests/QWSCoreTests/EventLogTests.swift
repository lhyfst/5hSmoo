import XCTest
@testable import QWSCore

final class EventLogTests: XCTestCase {
    func testAppendLoadFilterAndPermissions() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-log-\(UUID().uuidString)"))
        XCTAssertTrue(store.loadEvents().isEmpty)
        store.log("anchor", "anchor.confirmed", "自动开窗：05:00 软件开窗，已确认", at: Date(timeIntervalSince1970: 1))
        store.log("power", "power.wake", "系统唤醒", at: Date(timeIntervalSince1970: 2))
        store.log("anchor", "x", String(repeating: "长", count: 500), at: Date(timeIntervalSince1970: 3))
        let all = store.loadEvents()
        XCTAssertEqual(all.map(\.code), ["anchor.confirmed", "power.wake", "x"])
        XCTAssertEqual(all.last?.message.count, 300, "messages are capped")
        XCTAssertEqual(store.loadEvents(limit: 1).map(\.code), ["x"])
        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.eventsURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
    }
}
