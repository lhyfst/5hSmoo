import XCTest
@testable import QWSCore

final class PlanPresetTests: XCTestCase {
    func testPresetsAreValidAndRefreshWhereTheySay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let monday = cal.date(from: DateComponents(year: 2027, month: 1, day: 4))!
        let expected: [PlanPreset: [String]] = [.early: ["10:00", "15:00", "20:00"], .late: ["11:30", "16:30", "22:00"]]
        for preset in PlanPreset.allCases {
            var base = Plan()
            base.timeZoneIdentifier = "Asia/Shanghai"
            let plan = preset.plan(includeWeekends: false, base: base)
            XCTAssertTrue(plan.validate().isEmpty, "\(preset)")
            XCTAssertEqual(plan.timeZoneIdentifier, "Asia/Shanghai")
            XCTAssertEqual(plan.week.count, 5)
            let f = DateFormatter()
            f.timeZone = cal.timeZone
            f.dateFormat = "HH:mm"
            let targets = plan.targets(from: monday, to: monday.addingTimeInterval(86_400), calendar: cal).map { f.string(from: $0.time) }
            XCTAssertEqual(targets, expected[preset], "\(preset)")
            XCTAssertTrue(preset.refreshSummary.contains(expected[preset]![0]))
        }
        XCTAssertEqual(PlanPreset.early.plan(includeWeekends: true).week.count, 7)
    }

    func testStandardDayIsAnOptInLocalCopy() throws {
        var c = AppConfig()
        let firstRun = try XCTUnwrap(c.standardDayTemplate)
        XCTAssertEqual(firstRun.openingTimes.map(\.description), ["05:00", "10:00", "15:00", "20:00"])
        XCTAssertEqual(firstRun.refreshTimes.map(\.description), ["01:00", "10:00", "15:00", "20:00"])
        XCTAssertEqual(firstRun.workBlocks.map(\.description), ["08:00-12:00", "13:00-18:00", "18:00-23:00"])
        XCTAssertTrue(firstRun.continueAt.isEmpty)
        XCTAssertTrue(c.needsOnboarding)
        XCTAssertNil(c.activeProfile)
        let personal = RefreshProfile(name: firstRun.name, refreshTimes: [LocalTime(13)])
        c.upsertProfile(personal, activate: true)
        let before = c
        XCTAssertEqual(c.selectableProfiles.map(\.id), [personal.id, AppConfig.standardDayID])
        XCTAssertNotEqual(c.selectableProfiles[1].name, personal.name)
        XCTAssertEqual(c, before, "Listing a template must not change settings or choose it")
        XCTAssertTrue(c.selectProfileOrTemplate(id: AppConfig.standardDayID))
        XCTAssertEqual(c.activeProfile?.refreshTimes, firstRun.refreshTimes)
        XCTAssertEqual(c.effectiveProfiles.first, personal)
        XCTAssertEqual(c.automation, before.automation)
        XCTAssertNil(c.standardDayTemplate)
        XCTAssertTrue(c.selectProfileOrTemplate(id: personal.id))
        XCTAssertEqual(c.activeProfile, personal)
        XCTAssertEqual(c.selectableProfiles.count, 2)
    }

    func testOldStandardTemplateMigratesOnceWithoutChangingPersonalRules() throws {
        let old = RefreshProfile(id: AppConfig.standardDayID, name: "默认方案",
                                 workBlocks: PlanText.parseBlocks("09:00-12:00,13:00-18:00").blocks,
                                 refreshTimes: [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)])
        var c = AppConfig()
        c.upsertProfile(old, activate: true)
        var personal = old
        personal.id = "personal"
        personal.name = "My own times"
        c.upsertProfile(personal)
        c.plan.timeZoneIdentifier = "Asia/Shanghai"
        c.automation.backgroundRequests = true
        func decodePreviousBuild(_ c: AppConfig) throws -> AppConfig {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String: Any])
            json.removeValue(forKey: "standardDayVersion")
            return try JSONDecoder().decode(AppConfig.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let upgraded = try decodePreviousBuild(c)
        XCTAssertEqual(upgraded.activeProfile?.openingTimes, [LocalTime(5), LocalTime(10), LocalTime(15), LocalTime(20)])
        XCTAssertTrue(try XCTUnwrap(upgraded.activeProfile).continueAt.isEmpty)
        XCTAssertEqual(upgraded.profiles.last, personal)
        XCTAssertEqual(upgraded.plan.timeZoneIdentifier, c.plan.timeZoneIdentifier)
        XCTAssertEqual(upgraded.plan.week["mon"]?.targets, upgraded.activeProfile?.refreshTimes)
        XCTAssertEqual(upgraded.automation, c.automation)
        c.activateProfile(id: personal.id)
        XCTAssertEqual(try decodePreviousBuild(c).activeProfile, personal)
        var edited = old
        edited.continueAt = [LocalTime(0)]
        c.upsertProfile(edited, activate: true)
        XCTAssertEqual(try decodePreviousBuild(c).activeProfile, edited)
        c.upsertProfile(old.with(workBlocks: []), activate: true)
        XCTAssertEqual(try decodePreviousBuild(c).activeProfile, old.with(workBlocks: []))
        // A new-build user who explicitly recreates the old hours must keep them on future launches.
        c.upsertProfile(old, activate: true)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c)).activeProfile, old)
    }

    func testExplicitStandardDayResetKeepsLocalNameAndOtherSettings() throws {
        var c = AppConfig()
        var original = RefreshProfile.standardDay(id: AppConfig.standardDayID, name: "我的早班")
            .with(openingTimes: [LocalTime(4), LocalTime(10)]).with(workBlocks: [])
        original.continueAt = [LocalTime(10)]
        let personal = RefreshProfile(name: "夜班", refreshTimes: [LocalTime(5)], continueAt: [LocalTime(0)])
        c.upsertProfile(original, activate: true)
        c.upsertProfile(personal)
        c.automation.autoContinue = true
        c.automation.backgroundRequests = true
        c.plan.timeZoneIdentifier = "Asia/Shanghai"
        let before = c
        let defaults = RefreshProfile.standardDay(id: original.id, name: original.name)
        XCTAssertEqual(c.applyProfileEdit(base: original, edited: defaults), .applied)
        XCTAssertEqual(c.activeProfile, defaults)
        XCTAssertEqual(c.activeProfile?.openingTimes.map(\.description), ["05:00", "10:00", "15:00", "20:00"])
        XCTAssertEqual(c.activeProfile?.workBlocks.map(\.description), ["08:00-12:00", "13:00-18:00", "18:00-23:00"])
        XCTAssertEqual(c.activeProfile?.continueAt, [])
        XCTAssertEqual(c.profiles.last, personal)
        XCTAssertEqual(c.automation, before.automation)
        XCTAssertEqual(c.plan.timeZoneIdentifier, before.plan.timeZoneIdentifier)
        XCTAssertEqual(c.plan.week["mon"]?.targets, defaults.refreshTimes)
    }

    func testDefaultSchedulesActualWallClockOpeningsAcrossMidnight() throws {
        let p = RefreshProfile.standardDay(name: "test")
        let plan = p.plan(timeZoneIdentifier: "Asia/Shanghai"), cal = plan.calendar()
        let day = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 4)))
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: day))
        let duration = TimeInterval(RefreshProfile.windowMinutes * 60)
        let starts = plan.targets(from: day.addingTimeInterval(duration), to: tomorrow.addingTimeInterval(duration), calendar: cal)
            .map { $0.time.addingTimeInterval(-duration) }
        XCTAssertEqual(starts, [5, 10, 15, 20].map { cal.date(on: day, at: LocalTime($0)) })
        XCTAssertEqual(p.plan(timeZoneIdentifier: nil).week["sun"]?.blocks.count, 3)
    }

    func testOnboardingOnlyForUnconfiguredUsers() {
        var c = AppConfig()
        XCTAssertTrue(c.needsOnboarding)
        c.plan = PlanPreset.early.plan(includeWeekends: false)
        XCTAssertFalse(c.needsOnboarding, "existing CLI setups are not interrupted")
        var d = AppConfig()
        d.onboardedAt = Date()
        XCTAssertFalse(d.needsOnboarding)
    }

    func testStoredBlankPlanIsNeverFirstRunEvenOnOlderInstallations() throws {
        var config = AppConfig()
        config.upsertProfile(RefreshProfile(name: "My plan"), activate: true)
        XCTAssertTrue(config.plan.isEmpty)
        XCTAssertNil(config.onboardedAt)
        XCTAssertFalse(config.needsOnboarding)
        config.upsertProfile(.standardDay(name: "Work"), activate: true)
        config.upsertProfile(RefreshProfile(name: "Empty"), activate: true)
        let restarted = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(restarted.plan.isEmpty)
        XCTAssertFalse(restarted.needsOnboarding)
        XCTAssertEqual(restarted.activeProfile?.name, "Empty")
    }

    func testOlderConfigWithoutNewFieldsDecodes() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-preset-\(UUID().uuidString)"))
        try store.update(by: "test") { $0.plan = PlanPreset.late.plan(includeWeekends: false) }
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.configURL)) as! [String: Any]
        json.removeValue(forKey: "onboardedAt")
        json.removeValue(forKey: "anchorModel")
        try JSONSerialization.data(withJSONObject: json).write(to: store.configURL)
        let loaded = try store.load()
        XCTAssertNil(loaded.onboardedAt)
        XCTAssertFalse(loaded.needsOnboarding)
    }
}
