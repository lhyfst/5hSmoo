import XCTest
@testable import QWSCore

final class RefreshProfileTests: XCTestCase {
    func t(_ s: String) -> LocalTime { LocalTime(parsing: s)! }
    func b(_ s: String) -> FocusBlock { FocusBlock(parsing: s)! }
    func times(_ r: RefreshRecommendation?) -> [String] { r?.refreshTimes.map(\.description) ?? [] }

    // MARK: Profile rules

    func testGapsAnchorsAndPlacement() {
        let p = RefreshProfile(name: "工作日", refreshTimes: [t("15:00"), t("10:00"), t("20:00")])
        XCTAssertEqual(p.refreshTimes.map(\.description), ["10:00", "15:00", "20:00"])
        XCTAssertEqual(p.gaps, [300, 300, 840])
        XCTAssertEqual(p.anchorTimes.map(\.description), ["05:00", "10:00", "15:00"])
        XCTAssertTrue(p.validate().isEmpty)
        XCTAssertTrue(p.looseGaps.isEmpty, "back-to-back chain; the overnight gap is not a warning")
        XCTAssertFalse(p.canPlaceRefresh(at: 12 * 60))
        XCTAssertTrue(p.canPlaceRefresh(at: 2 * 60 + 30), "02:30 is 6.5 h after 20:00 (wrapping) and 7.5 h before 10:00")
    }

    /// 12-25 user feedback: the 06:00 pre-open for an 11:00 refresh must be visible.
    func testPlannedWindowsAndPreOpen() {
        let p = RefreshProfile(name: "x", refreshTimes: [t("11:00"), t("16:00"), t("21:00")])
        XCTAssertEqual(p.plannedWindows.map(\.openTime.description), ["06:00", "11:00", "16:00"])
        XCTAssertEqual(p.plannedWindows.map(\.isPreOpen), [true, false, false])
        XCTAssertEqual(p.chain, [.preOpen(t("06:00"), previousEvening: false), .refresh(t("11:00")), .refresh(t("16:00")), .refresh(t("21:00"))])
        XCTAssertEqual(p.plannedWindows[0].segments.map { [$0.start, $0.end] }, [[360, 660]])

        // A gap longer than 5 h means a second pre-open.
        let loose = RefreshProfile(name: "x", refreshTimes: [t("10:00"), t("16:00")])
        XCTAssertEqual(loose.chain, [.preOpen(t("05:00"), previousEvening: false), .refresh(t("10:00")),
                                     .preOpen(t("11:00"), previousEvening: false), .refresh(t("16:00"))])

        // An early refresh opens the previous evening; the window is split across midnight.
        let early = RefreshProfile(name: "x", refreshTimes: [t("03:00"), t("08:00")])
        XCTAssertEqual(early.chain.first, .preOpen(t("22:00"), previousEvening: true))
        XCTAssertEqual(early.plannedWindows[0].segments.map { [$0.start, $0.end] }, [[0, 180], [1320, 1440]])
        XCTAssertFalse(early.plannedWindows[1].isPreOpen)
        XCTAssertTrue(RefreshProfile(name: "x").chain.isEmpty)
    }

    /// Review 12-26: causal order across midnight ("15:00 预开 → 20:00 刷新", "21:00 预开 → 次日 02:00 刷新").
    func testChainGroupsCausalOrder() {
        func render(_ p: RefreshProfile) -> [String] {
            p.chainGroups.map { g in
                "\(g.preOpen)>" + g.refreshes.map { ($0.nextDay ? "+" : "") + $0.time.description }.joined(separator: ",")
            }
        }
        XCTAssertEqual(render(RefreshProfile(name: "x", refreshTimes: [t("11:00"), t("16:00"), t("21:00")])), ["06:00>11:00,16:00,21:00"])
        XCTAssertEqual(render(RefreshProfile(name: "x", refreshTimes: [t("02:00"), t("08:00"), t("14:00"), t("20:00")])),
                       ["03:00>08:00", "09:00>14:00", "15:00>20:00", "21:00>+02:00"])
        XCTAssertEqual(render(RefreshProfile(name: "x", refreshTimes: [t("03:00"), t("08:00")])), ["22:00>+03:00,+08:00"])
        XCTAssertEqual(render(RefreshProfile(name: "x", refreshTimes: [t("16:00"), t("21:00"), t("02:00")])), ["11:00>16:00,21:00,+02:00"])
        XCTAssertTrue(RefreshProfile(name: "x").chainGroups.isEmpty)
    }

    func testLongChainAndClosedCycleHaveNoInventedEndpoint() throws {
        let long = RefreshProfile(name: "dense", refreshTimes: [1, 6, 11, 16, 21, 2].map { LocalTime($0) })
        XCTAssertTrue(long.validate().isEmpty)
        let chain = try XCTUnwrap(long.chainGroups.first)
        XCTAssertFalse(chain.isCycle)
        XCTAssertEqual(chain.preOpen, LocalTime(20))
        XCTAssertEqual(chain.refreshes.map(\.time), [1, 6, 11, 16, 21, 2].map { LocalTime($0) })
        XCTAssertEqual(chain.refreshes.map(\.dayOffset), [1, 1, 1, 1, 1, 2])
        XCTAssertFalse(long.anchorTimes.contains(try XCTUnwrap(chain.refreshes.last).time))

        // A full +5 h cycle visits all 24 hour slots, even with a separate finite chain at :30.
        let hourly = (0..<24).map { LocalTime($0) }
        let mixed = RefreshProfile(name: "loop", refreshTimes: hourly + [LocalTime(7, 30)])
        XCTAssertTrue(mixed.validate().isEmpty)
        let groups = mixed.chainGroups
        XCTAssertEqual(groups.count, 2)
        let loop = try XCTUnwrap(groups.first(where: \.isCycle))
        XCTAssertEqual(loop.refreshes.count, hourly.count)
        XCTAssertEqual(Set(loop.refreshes.map(\.time)), Set(hourly))
        XCTAssertEqual(loop.refreshes.last?.time, loop.preOpen)
        XCTAssertEqual(groups.first(where: { !$0.isCycle })?.refreshes.map(\.time), [LocalTime(7, 30)])
    }

    /// Review 12-26: clearing refresh times turns the plan off — no hidden midpoint targets.
    func testProfileWithoutRefreshTimesHasNoTargets() {
        let p = RefreshProfile(name: "x", workBlocks: [b("09:00-10:00"), b("11:00-12:00")])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let plan = p.plan(timeZoneIdentifier: "Asia/Shanghai")
        let day = cal.date(from: DateComponents(year: 2027, month: 1, day: 4))!
        XCTAssertTrue(plan.targets(from: day, to: day.addingTimeInterval(86_400), calendar: cal).isEmpty)
        XCTAssertEqual(plan.blocks(from: day, to: day.addingTimeInterval(86_400), calendar: cal).count, 2)
        // Legacy plans keep their midpoint fallback.
        XCTAssertEqual(Plan.classicWeekdays().targets(from: day, to: day.addingTimeInterval(86_400), calendar: cal).count, 3)
    }

    /// Review 12-26 P1: renaming then dragging must keep the new name; a CLI change must not be overwritten.
    func testFieldLevelEditKeepsRenameAndDetectsConflicts() {
        var c = AppConfig()
        let original = RefreshProfile(id: "p", name: "工作日", workBlocks: [b("10:00-14:00")], refreshTimes: [t("12:00")])
        c.upsertProfile(original, activate: true)
        // Renamed elsewhere; the editor still holds the old name.
        var renamed = original
        renamed.name = "新名字"
        c.upsertProfile(renamed)
        var edited = original
        edited.refreshTimes = [t("12:30")]
        XCTAssertEqual(c.applyProfileEdit(base: original, edited: edited), .applied)
        XCTAssertEqual(c.activeProfile?.name, "新名字")
        XCTAssertEqual(c.activeProfile?.refreshTimes, [t("12:30")])
        // The CLI changed the times; an editor still based on the older version gets a conflict, nothing written.
        var cli = c.activeProfile!
        cli.workBlocks = [b("08:00-17:00")]
        cli.refreshTimes = [t("14:00")]
        c.upsertProfile(cli)
        var stale = edited
        stale.workBlocks = [b("09:00-13:00")]
        guard case .conflict(let current) = c.applyProfileEdit(base: edited, edited: stale) else { return XCTFail("expected conflict") }
        XCTAssertEqual(current.refreshTimes, [t("14:00")])
        XCTAssertEqual(c.activeProfile?.workBlocks, [b("08:00-17:00")], "the CLI change survives")
    }

    func testEqualOpeningsOnlyMarkTheExplicitSourceAndUndoRestoresIt() throws {
        let openings = [t("06:30"), t("11:30"), t("16:30"), t("21:30")]
        let legacy = #"{"id":"p","name":"test","workBlocks":[],"refreshTimes":["02:30","11:30","16:30","21:30"],"continueAt":["06:30"]}"#
        let original = try JSONDecoder().decode(RefreshProfile.self, from: Data(legacy.utf8))
            .with(workBlocks: [b("08:00-12:00")])
        let sources: [RecommendationSource] = [.workTime, .habit(.allDay), .habit(.workHours)]
        func marked(_ p: RefreshProfile) -> [RecommendationSource] { sources.filter { p.isUsingRecommendation($0, openings: openings) } }
        XCTAssertTrue(marked(original).isEmpty, "legacy times alone must never claim a source")
        var c = AppConfig()
        c.upsertProfile(original, activate: true)
        let signature = c.dispatchSignature
        let byWork = original.adopting(openings: openings, from: .workTime)
        let byHabit = byWork.adopting(openings: openings, from: .habit(.allDay))
        XCTAssertEqual(c.applyProfileEdit(base: original, edited: byWork), .applied)
        XCTAssertEqual(c.applyProfileEdit(base: byWork, edited: byHabit), .applied)
        let saved = try XCTUnwrap(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c)).activeProfile)
        XCTAssertEqual(marked(saved), [.habitAllDay])
        XCTAssertEqual(saved.workBlocks, original.workBlocks)
        XCTAssertEqual(saved.continueAt, original.continueAt)
        XCTAssertEqual(c.dispatchSignature, signature, "a badge is not scheduling policy")
        XCTAssertEqual(c.applyProfileEdit(base: byWork, edited: original), .conflict(saved), "a stale editor cannot overwrite another adoption")
        XCTAssertEqual(c.applyProfileEdit(base: byHabit, edited: byWork), .applied)
        XCTAssertEqual(marked(try XCTUnwrap(c.activeProfile)), [.workTime])
        XCTAssertNil(saved.with(openingTimes: [t("04:00")]).recommendationSource)
        XCTAssertNil(saved.with(workBlocks: []).recommendationSource)
    }

    func testRecommendationUndoRestoresDroppedMarksAndWorkBlocksAtWrittenRevisionOnly() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-undo-\(UUID().uuidString)"))
        var before = RefreshProfile(name: "早班", workBlocks: [b("08:00-12:00")]).with(openingTimes: [t("04:00"), t("09:00")])
        before.continueAt = before.openingTimes
        try store.update(by: "test") { $0.upsertProfile(before, activate: true) }
        let recommended = before.with(openingTimes: [t("09:00"), t("14:00")]).with(workBlocks: [b("12:00-18:00")])
        XCTAssertEqual(recommended.continueAt, [t("09:00")])
        let applied = try store.update(by: "app") { XCTAssertEqual($0.applyProfileEdit(base: before, edited: recommended), .applied) }
        let undone = try store.update(expectRevision: applied.revision, by: "app") {
            XCTAssertEqual($0.applyProfileEdit(base: recommended, edited: before), .applied)
        }
        XCTAssertEqual(undone.activeProfile, before)
        // Even if later edits produce the very same schedule, the old undo no longer owns it.
        let newer = try store.update(by: "cli") { $0.upsertProfile(recommended) }
        XCTAssertThrowsError(try store.update(expectRevision: applied.revision, by: "app") { _ in XCTFail("Stale undo must not run") })
        XCTAssertEqual(try store.load(), newer)
    }

    func testStaleEditorCannotWriteInactiveOrDeletedPlan() {
        var c = AppConfig()
        let a = RefreshProfile(name: "A"), b = RefreshProfile(name: "B")
        c.upsertProfile(a, activate: true)
        c.upsertProfile(b, activate: true)
        let switched = c
        XCTAssertEqual(c.applyProfileEdit(base: a, edited: a.with(openingTimes: [LocalTime(12)])), .inactive)
        XCTAssertEqual(c.applyProfileEdit(base: a, edited: b), .inactive)
        XCTAssertEqual(c, switched)
        c.removeProfile(id: a.id)
        let deleted = c
        XCTAssertEqual(c.applyProfileEdit(base: a, edited: a), .inactive)
        XCTAssertEqual(c, deleted)
    }

    func testDuplicateProfileNamesRejected() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-dup-\(UUID().uuidString)"))
        try store.update(by: "t") {
            $0.upsertProfile(RefreshProfile(name: "A", refreshTimes: [t("10:00")]), activate: true)
            $0.upsertProfile(RefreshProfile(name: "B", refreshTimes: [t("11:00")]))
        }
        let b = try XCTUnwrap(store.load().profiles.first { $0.name == "B" })
        XCTAssertThrowsError(try store.update(by: "t") { var r = b; r.name = "A"; $0.upsertProfile(r) })
    }

    func testPlacementRulesPrecisely() {
        let p = RefreshProfile(name: "x", refreshTimes: [t("10:00"), t("15:00"), t("20:00")])
        XCTAssertTrue(p.canPlaceRefresh(at: 1 * 60), "20:00→01:00 = 5 h, 01:00→10:00 = 9 h")
        XCTAssertFalse(p.canPlaceRefresh(at: 0 * 60 + 30), "20:00→00:30 = 4.5 h")
        XCTAssertFalse(p.canPlaceRefresh(at: 16 * 60, excluding: 1), "16:00 is 4 h before 20:00")
        XCTAssertTrue(p.canPlaceRefresh(at: 15 * 60, excluding: 1))
        let full = RefreshProfile(name: "x", refreshTimes: [t("00:00"), t("05:00"), t("10:00"), t("15:00")])
        XCTAssertFalse(full.canPlaceRefresh(at: 20 * 60 + 30), "at most 4 refreshes a day")
    }

    func testValidationCatchesWrapAndOverlap() {
        // Close refreshes are allowed (12-27: inform, never block) and explained in notes, across midnight too.
        let wrap = RefreshProfile(name: "x", refreshTimes: [t("01:00"), t("22:00")])
        XCTAssertTrue(wrap.validate().isEmpty)
        XCTAssertEqual(wrap.notes(autoContinueOn: false).map(\.code), ["spacing.tight"], "22:00→01:00 is 3 h")
        XCTAssertEqual(RefreshProfile(name: "x", refreshTimes: [t("10:00"), t("14:00")]).notes(autoContinueOn: false).first?.code, "spacing.tight")
        XCTAssertFalse(RefreshProfile(name: "x", workBlocks: [b("08:00-12:00"), b("11:00-13:00")]).validate().isEmpty)
        XCTAssertFalse(RefreshProfile(name: " ").validate().isEmpty)
        let loose = RefreshProfile(name: "x", refreshTimes: [t("10:00"), t("16:00")])
        XCTAssertTrue(loose.validate().isEmpty)
        XCTAssertEqual(loose.looseGaps.first?.minutes, 360)
    }

    func testPlanIsSameEveryDay() {
        let p = RefreshProfile(name: "x", workBlocks: [b("08:00-12:00")], refreshTimes: [t("10:00")])
        let plan = p.plan(timeZoneIdentifier: "Asia/Shanghai")
        XCTAssertEqual(plan.week.count, 7)
        XCTAssertEqual(plan.week["sat"], DayPlan(blocks: [b("08:00-12:00")], targets: [t("10:00")], explicitTargetsOnly: true))
        XCTAssertEqual(plan.timeZoneIdentifier, "Asia/Shanghai")
        XCTAssertTrue(RefreshProfile(name: "empty").plan(timeZoneIdentifier: nil).isEmpty)
    }

    func testLegacyMigrationAndActiveProfileSync() throws {
        var c = AppConfig()
        c.plan = Plan.classicWeekdays(targets: [t("10:00"), t("15:00"), t("20:00")])
        c.plan.timeZoneIdentifier = "Asia/Shanghai"
        XCTAssertEqual(c.effectiveProfiles.first?.id, "legacy")
        XCTAssertEqual(c.activeProfile?.name, "我的方案", "the migrated plan is the active profile before anything is stored")
        var probe = c
        probe.upsertProfile(RefreshProfile(name: "新的"), activate: false)
        XCTAssertEqual(probe.activeProfile?.name, "我的方案", "adding a profile must not switch away from the migrated one")
        XCTAssertEqual(probe.plan.week["mon"]?.targets.count, 3)
        var sprint = RefreshProfile(name: "赶工", workBlocks: [b("09:00-23:00")], refreshTimes: [t("11:00"), t("16:00"), t("21:00")])
        c.upsertProfile(sprint, activate: true)
        XCTAssertEqual(c.profiles.map(\.name), ["我的方案", "赶工"], "legacy plan kept as a profile")
        XCTAssertEqual(c.plan.week["sun"]?.targets.map(\.description), ["11:00", "16:00", "21:00"])
        XCTAssertEqual(c.plan.timeZoneIdentifier, "Asia/Shanghai")
        c.activateProfile(id: "legacy")
        XCTAssertEqual(c.plan.week["sun"]?.targets.map(\.description), ["10:00", "15:00", "20:00"], "weekends follow the profile now")
        sprint.name = "冲刺"
        c.upsertProfile(sprint)
        XCTAssertEqual(c.activeProfileID, "legacy", "editing another profile does not switch")
        c.removeProfile(id: "legacy")
        XCTAssertEqual(c.activeProfile?.name, "冲刺")
        c.removeProfile(id: sprint.id)
        XCTAssertEqual(c.profiles.count, 1, "the last profile cannot be removed")
    }

    func testOneTimeMigrationAppliesEveryDay() {
        var c = AppConfig()
        c.plan = Plan.classicWeekdays(targets: [t("10:00"), t("15:00"), t("20:00")])
        XCTAssertNil(c.plan.week["sat"])
        XCTAssertTrue(c.migrateToProfilesIfNeeded())
        XCTAssertEqual(c.plan.week["sat"]?.targets.map(\.description), ["10:00", "15:00", "20:00"])
        XCTAssertFalse(c.migrateToProfilesIfNeeded(), "only once")
        var empty = AppConfig()
        XCTAssertFalse(empty.migrateToProfilesIfNeeded())
    }

    func testStorePersistsProfilesAndRejectsInvalidOnes() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-prof-\(UUID().uuidString)"))
        try store.update(by: "t") { $0.upsertProfile(RefreshProfile(name: "A", refreshTimes: [t("10:00")]), activate: true) }
        XCTAssertEqual(try store.load().activeProfile?.name, "A")
        XCTAssertThrowsError(try store.update(by: "t") {
            $0.upsertProfile(RefreshProfile(name: "A", refreshTimes: [t("12:00")]))
        }, "duplicate names are still refused")
        // A config written before profiles existed still loads.
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.configURL)) as! [String: Any]
        json.removeValue(forKey: "profiles")
        json.removeValue(forKey: "activeProfileID")
        try JSONSerialization.data(withJSONObject: json).write(to: store.configURL)
        XCTAssertTrue(try store.load().profiles.isEmpty)
    }

    func testMergeOverlappingBlocks() {
        let merged = FocusBlock.mergeOverlapping([b("13:00-15:00"), b("08:00-12:00"), b("11:00-12:30"), b("12:30-13:00"), b("14:00-14:15")])
        XCTAssertEqual(merged.map(\.description), ["08:00-12:30", "12:30-13:00", "13:00-15:00"])
    }

    // MARK: Recommendation

    func testRecommendationForClassicDay() {
        let r = RefreshRecommender.recommend(blocks: [b("08:00-12:00"), b("13:00-17:00"), b("18:00-22:00")])
        XCTAssertEqual(times(r), ["10:00", "15:00", "20:00"])
        XCTAssertEqual(r?.anchorTimes.first?.description, "05:00")
        XCTAssertEqual(r?.blocksRefreshedMidway, 3)
    }

    /// The user's own day (review 12-26 confirmed 11/16/21 as the best set for it).
    func testRecommendationForUsersDay() {
        XCTAssertEqual(times(RefreshRecommender.recommend(blocks: [b("09:00-13:00"), b("14:00-18:00"), b("19:00-24:00")])),
                       ["11:00", "16:00", "21:00"])
    }

    /// Review 12-26 cases found by searching beyond contiguous 5-hour chains.
    func testRecommendationSearchesBeyondChains() {
        // Two blocks with an ideal gap: one window fewer than the 3-point chain, same (zero) interruption.
        XCTAssertEqual(times(RefreshRecommender.recommend(blocks: [b("09:00-13:00"), b("19:00-23:00")])), ["11:00", "21:00"])
        // Night owl with a large daytime gap: a cross-midnight set interrupts nothing, the old chain lost 30 min/day.
        let owl = RefreshRecommender.recommend(blocks: [b("00:00-05:30"), b("13:30-14:30"), b("19:00-21:30")])!
        XCTAssertTrue(owl.validate())
        XCTAssertEqual(RefreshRecommender.evaluate(blocks: owl.workBlocks, refreshTimes: owl.refreshTimes).interrupted, 0, accuracy: 0.5,
                       times(owl).description)
        // Natural baseline: a short day never runs out, so nothing is recommended.
        let short = RefreshRecommender.recommend(blocks: [b("09:00-11:00")])
        XCTAssertNotNil(short)
        XCTAssertEqual(times(short), [], "no early opening needed")
    }

    /// The day model follows the executor's rule (review 12-26): a target is served at most once and a passed
    /// target is never chased late. 09–24 with only 10:00 used to score as if the app opened at 05:00, 10:01, 15:01.
    func testDayModelServesEachTargetOnce() {
        let model = DayModel(planBlocks: [b("09:00-24:00")], demandBlocks: [b("09:00-24:00")], heavyHours: 3)
        XCTAssertEqual(model.evaluate(targets: [600]).appAnchors, 1)
        let relay = DayModel(planBlocks: [b("08:00-12:00"), b("13:00-17:00"), b("18:00-22:00")],
                             demandBlocks: [b("08:00-12:00"), b("13:00-17:00"), b("18:00-22:00")], heavyHours: 3)
        XCTAssertEqual(relay.evaluate(targets: [600, 900, 1200]).appAnchors, 3, "a normal relay still opens each window")
    }

    func testHabitMergesParallelTurns() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10))!
        // Three threads running the same 30 minutes count as 30 minutes, not 90.
        let parallel = (0..<3).map { _ in DateInterval(start: day0, duration: 1800) }
        let habit = UsageHabit.build(intervals: parallel, now: day0.addingTimeInterval(86_400), calendar: cal)
        XCTAssertEqual(habit.slotMinutes.reduce(0, +), 30, accuracy: 0.01)
        XCTAssertEqual(habit.sampleCount, 3)
    }

    func testRecommendationForOtherShapes() {
        XCTAssertEqual(times(RefreshRecommender.recommend(blocks: [b("10:00-13:00"), b("14:00-19:00"), b("20:00-24:00")])),
                       ["12:00", "17:00", "22:00"])
        // One long heavy day: no refresh wasted outside work time, fewer interruptions than doing nothing.
        let long = RefreshRecommender.recommend(blocks: [b("09:00-21:00")])!
        XCTAssertFalse(long.refreshTimes.isEmpty)
        XCTAssertTrue(long.refreshTimes.allSatisfy { $0.minuteOfDay >= 9 * 60 && $0.minuteOfDay <= 21 * 60 }, times(long).description)
        let e = RefreshRecommender.evaluate(blocks: [b("09:00-21:00")], refreshTimes: long.refreshTimes)
        XCTAssertLessThan(e.interrupted, e.natural)
        // A start that would make a later refresh unreachable is not recommended (12-25 finding: 16:00 alone).
        let irregular = RefreshRecommender.recommend(blocks: [b("09:00-11:00"), b("13:00-19:00"), b("21:00-23:00")])!
        XCTAssertNotEqual(times(irregular), ["16:00"])
        XCTAssertLessThan(RefreshRecommender.evaluate(blocks: irregular.workBlocks, refreshTimes: irregular.refreshTimes).interrupted, 30)
        // Night owl (the user's measured habit shape): 00:00–02:30 and 14:30–16:00.
        let owl = RefreshRecommender.recommend(blocks: [b("00:00-02:30"), b("14:30-16:00")])
        XCTAssertNotNil(owl)
        XCTAssertTrue(owl!.validate(), "\(times(owl))")
        XCTAssertNil(RefreshRecommender.recommend(blocks: []))
    }

    func testRecommendationsAlwaysValid() {
        var rng = SplitMix64(seed: 7)
        for _ in 0..<60 {
            var blocks: [FocusBlock] = []
            var cursor = Int.random(in: 0...20, using: &rng) * 30
            while cursor < 1380 && blocks.count < 4 {
                let len = Int.random(in: 1...12, using: &rng) * 30
                let end = min(1440, cursor + len)
                blocks.append(FocusBlock(start: LocalTime(minuteOfDay: cursor), end: LocalTime(minuteOfDay: end)))
                cursor = end + Int.random(in: 1...8, using: &rng) * 30
            }
            guard let r = RefreshRecommender.recommend(blocks: blocks) else { continue }
            XCTAssertTrue(r.validate(), "\(blocks) → \(times(r))")
            XCTAssertTrue(r.refreshTimes.allSatisfy { $0.minuteOfDay % 30 == 0 })
        }
    }

    // MARK: Habits

    func testHabitInferenceFromTurnTimes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        var intervals: [DateInterval] = []
        for d in 0..<6 {
            let base = day0.addingTimeInterval(Double(d) * 86_400)
            for m in stride(from: 0, to: 150, by: 15) { intervals.append(DateInterval(start: base.addingTimeInterval(Double(m) * 60), duration: 600)) }
            for m in stride(from: 870, to: 960, by: 15) { intervals.append(DateInterval(start: base.addingTimeInterval(Double(m) * 60), duration: 600)) }
        }
        let habit = UsageHabit.build(intervals: intervals, now: day0.addingTimeInterval(7 * 86_400), calendar: cal)
        XCTAssertEqual(habit.activeDays, 6)
        XCTAssertTrue(habit.hasEnoughData)
        XCTAssertEqual(habit.inferredBlocks().map(\.description), ["00:00-02:30", "14:30-16:00"])
        XCTAssertNotNil(habit.recommendation())
        XCTAssertNil(UsageHabit.build(intervals: Array(intervals.prefix(3)), now: day0.addingTimeInterval(7 * 86_400), calendar: cal).recommendation())
    }

    func testHabitWorkScopeClipsTurnsBeforeCountingSamplesAndParallelMinutes() {
        let cal = Plan(timeZoneIdentifier: "Asia/Shanghai").calendar()
        let day = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let hours = [b("09:10-10:05"), b("10:25-11:40"), b("10:30-11:00")]
        func turn(_ start: String, _ end: String) -> DateInterval {
            DateInterval(start: cal.date(on: day, at: t(start)), end: cal.date(on: day, at: t(end)))
        }
        let now = cal.date(on: day, at: t("11:20"))
        let turns = [turn("09:00", "11:50"), turn("09:30", "10:40"), turn("10:05", "10:25"),
                     turn("09:08", "09:09"), turn("11:20", "12:00")]
        let work = UsageHabit.build(intervals: turns, now: now, calendar: cal, scope: .workHours, workBlocks: hours)
        XCTAssertEqual(work.activeDays, 1)
        XCTAssertEqual(work.sampleCount, 2, "padding outside, the break, and the future are not evidence")
        XCTAssertEqual(Array(work.slotMinutes[18...22]), [20, 30, 10, 30, 20])
        XCTAssertEqual(work.slotMinutes.reduce(0, +), 110)
        let none = UsageHabit.build(intervals: turns, now: now, calendar: cal, scope: .workHours)
        XCTAssertEqual(none.sampleCount, 0)
        XCTAssertEqual(none.activeDays, 0)
        XCTAssertTrue(none.inferredBlocks().isEmpty)
        XCTAssertNil(none.recommendation())
        let all = UsageHabit.build(intervals: turns, now: now, calendar: cal)
        XCTAssertEqual(all, UsageHabit.build(intervals: turns, now: now, calendar: cal, scope: .allDay, workBlocks: hours))
        XCTAssertEqual(all.sampleCount, 4)
        XCTAssertEqual(all.slotMinutes.reduce(0, +), 140)
    }

    func testHabitWorkScopeThresholdAndInferredBreak() throws {
        let cal = Plan(timeZoneIdentifier: "Asia/Shanghai").calendar()
        let hours = [b("09:10-13:00"), b("13:30-17:40")]
        func turns(on day: Int, from: String, to: String, count: Int) -> [DateInterval] {
            let date = cal.date(from: DateComponents(year: 2026, month: 12, day: day))!
            return Array(repeating: DateInterval(start: cal.date(on: date, at: t(from)), end: cal.date(on: date, at: t(to))), count: count)
        }
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 6))!
        let observed = (1...3).flatMap { turns(on: $0, from: "08:00", to: "18:00", count: 3) }
        let late = turns(on: 4, from: "20:00", to: "23:55", count: 10)
        func work(_ input: [DateInterval]) -> UsageHabit {
            UsageHabit.build(intervals: input, now: now, calendar: cal, scope: .workHours, workBlocks: hours)
        }
        let tooFewTurns = work(observed + late)
        XCTAssertEqual(tooFewTurns.activeDays, 3)
        XCTAssertEqual(tooFewTurns.sampleCount, 9)
        XCTAssertFalse(tooFewTurns.hasEnoughData)
        XCTAssertNil(tooFewTurns.recommendation())
        XCTAssertFalse(work(turns(on: 2, from: "10:00", to: "12:00", count: 12) + late).hasEnoughData)
        XCTAssertTrue(UsageHabit.build(intervals: observed + late, now: now, calendar: cal).hasEnoughData)
        let enough = work(observed + late + turns(on: 1, from: "09:30", to: "17:00", count: 1))
        XCTAssertEqual(enough.sampleCount, 10)
        XCTAssertTrue(enough.hasEnoughData)
        XCTAssertEqual(enough.inferredBlocks(), hours, "the inferred hot period must not bridge lunch or round outside work")
        let rec = try XCTUnwrap(enough.recommendation())
        XCTAssertEqual(rec.workBlocks, hours)
        XCTAssertTrue(rec.anchorTimes.contains { $0 < hours[0].start }, "work scope constrains the evidence, not pre-opening")
    }

    func testHabitClipsObservationAcrossMidnightAndCountsBothLocalDaysOnce() {
        let cal = Plan(timeZoneIdentifier: "Asia/Kathmandu").calendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 0, minute: 20))!
        let from = now.addingTimeInterval(-86_400)
        let spanning = DateInterval(start: from.addingTimeInterval(-2 * 86_400), end: now.addingTimeInterval(86_400))
        let old = DateInterval(start: from.addingTimeInterval(-60), end: from)
        let future = DateInterval(start: now, duration: 3600)
        let turns = [old, spanning, future]
        let work = UsageHabit.build(intervals: turns, now: now, days: 1, calendar: cal, scope: .workHours,
                                   workBlocks: [b("23:50-24:00"), b("00:00-00:30")])
        XCTAssertEqual(work.activeDays, 2)
        XCTAssertEqual(work.sampleCount, 1)
        XCTAssertEqual(work.slotMinutes[0], 15, "10 eligible minutes yesterday, 20 today")
        XCTAssertEqual(work.slotMinutes[47], 5)
        XCTAssertEqual(work.slotMinutes.reduce(0, +), 20)
        let all = UsageHabit.build(intervals: turns, now: now, days: 1, calendar: cal)
        XCTAssertEqual(all.activeDays, 2)
        XCTAssertEqual(all.sampleCount, 1)
        XCTAssertEqual(all.slotMinutes.reduce(0, +), 720)
    }

    func testHabitAllDayPaddingDoesNotInventAnActiveDay() {
        let cal = Plan(timeZoneIdentifier: "Asia/Shanghai").calendar()
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23, minute: 59))!
        let turn = DateInterval(start: start, duration: 20)
        let now = start.addingTimeInterval(600)
        let all = UsageHabit.build(intervals: [turn], now: now, calendar: cal)
        XCTAssertEqual(all.activeDays, 1)
        XCTAssertEqual(all.sampleCount, 1)
        XCTAssertEqual(all.slotMinutes.reduce(0, +), 5)
        let work = UsageHabit.build(intervals: [turn], now: now, calendar: cal, scope: .workHours,
                                   workBlocks: [b("00:00-01:00")])
        XCTAssertEqual(work.activeDays, 0)
        XCTAssertEqual(work.sampleCount, 0)
        XCTAssertEqual(work.slotMinutes.reduce(0, +), 0)
    }

    func testHabitWorkScopeOnBothSidesOfDST() {
        let cal = Plan(timeZoneIdentifier: "America/New_York").calendar()
        let iso = ISO8601DateFormatter()
        func scan(_ start: String, _ end: String, _ block: String) -> UsageHabit {
            let iv = DateInterval(start: iso.date(from: start)!, end: iso.date(from: end)!)
            return UsageHabit.build(intervals: [iv], now: iv.end, calendar: cal, scope: .workHours, workBlocks: [b(block)])
        }
        let fall = scan("2026-11-01T01:00:00-04:00", "2026-11-01T02:00:00-05:00", "01:15-01:45")
        XCTAssertEqual(fall.sampleCount, 1)
        XCTAssertEqual(fall.activeDays, 1)
        XCTAssertEqual(Array(fall.slotMinutes[2...3]), [30, 30], "both occurrences contribute real elapsed time")
        let spring = scan("2026-03-08T01:00:00-05:00", "2026-03-08T04:00:00-04:00", "02:15-03:20")
        XCTAssertEqual(spring.slotMinutes.reduce(0, +), 20, "no time can be attributed to a missing hour")
        XCTAssertEqual(spring.slotMinutes[6], 20)
    }

    // MARK: Simulation: does following the recommendation actually help?

    func testRecommendedRefreshesReduceInterruptionsInSimulation() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let start = cal.date(from: DateComponents(year: 2027, month: 1, day: 4))!
        let shapes: [[FocusBlock]] = [
            [b("08:00-12:00"), b("13:00-17:00"), b("18:00-22:00")],
            [b("09:00-11:00"), b("13:00-19:00"), b("21:00-23:00")],
            [b("10:00-13:00"), b("14:00-19:00"), b("20:00-24:00")],
        ]
        for blocks in shapes {
            let rec = try XCTUnwrap(RefreshRecommender.recommend(blocks: blocks))
            let profile = RefreshProfile(name: "r", workBlocks: blocks, refreshTimes: rec.refreshTimes)
            let plan = profile.plan(timeZoneIdentifier: "Asia/Shanghai")
            var demand: [DemandSession] = []
            for d in 0..<7 {
                let day = start.addingTimeInterval(Double(d) * 86_400)
                for blk in blocks {
                    demand.append(DemandSession(start: cal.date(on: day, at: blk.start), end: cal.date(on: day, at: blk.end), percentPerHour: 100.0 / 3))
                }
            }
            let scenario = Scenario(id: "rec", title: "", summary: "", calendar: cal, start: start, days: 7, plan: plan, demand: demand,
                                    awake: [DateInterval(start: start.addingTimeInterval(-86_400), end: start.addingTimeInterval(9 * 86_400))])
            let natural = Simulator.run(scenario, strategy: NaturalStrategy()).metrics.interruptedMinutes
            let withRec = Simulator.run(scenario, strategy: try StrategyRegistry.make("targets")).metrics.interruptedMinutes
            XCTAssertLessThan(withRec, natural * 0.8, "\(blocks.map(\.description)) rec \(times(rec)): \(withRec) vs natural \(natural)")
        }
    }
}

extension RefreshRecommendation {
    func validate() -> Bool { RefreshProfile(name: "v", refreshTimes: refreshTimes).validate().isEmpty }
}

extension RefreshProfileTests {
    func testTailRefreshCandidate() {
        let p = RefreshProfile(name: "x", refreshTimes: [LocalTime(11), LocalTime(16), LocalTime(21)])
        XCTAssertEqual(p.tailRefreshCandidate?.description, "02:00", "21:00 + 5 h, next morning")
        var with = p
        with.refreshTimes.append(LocalTime(2))
        XCTAssertNil(with.tailRefreshCandidate, "already four / tail present")
        XCTAssertTrue(RefreshProfile(name: "y", refreshTimes: with.refreshTimes).validate().isEmpty)
        // 10/15/20 + tail 01:00 leaves a 9-hour gap to 10:00: valid.
        XCTAssertEqual(RefreshProfile(name: "z", refreshTimes: [LocalTime(10), LocalTime(15), LocalTime(20)]).tailRefreshCandidate?.description, "01:00")
        // A tail that would come within 5 h of the first refresh is not offered.
        XCTAssertNil(RefreshProfile(name: "w", refreshTimes: [LocalTime(6), LocalTime(11), LocalTime(16), LocalTime(21)]).tailRefreshCandidate)
        XCTAssertNil(RefreshProfile(name: "v", refreshTimes: [LocalTime(4), LocalTime(9), LocalTime(19)]).tailRefreshCandidate)
    }

    func testOvernightRestGapIsNotAWarning() {
        // With the tail 02:00 the rest gap is 02:00→11:00, not the midnight wrap.
        XCTAssertTrue(RefreshProfile(name: "x", refreshTimes: [LocalTime(2), LocalTime(11), LocalTime(16), LocalTime(21)]).looseGaps.isEmpty)
        // An early refresh does not hide a real daytime gap: 09:00→20:00 is still flagged, 20:00→04:00 is the rest.
        let p = RefreshProfile(name: "y", refreshTimes: [LocalTime(4), LocalTime(9), LocalTime(20)])
        XCTAssertEqual(p.looseGaps.map { "\($0.from)-\($0.to)" }, ["09:00-20:00"])
    }
}

extension RefreshProfileTests {
    func testNotesForContinueAndOrdinaryPlans() {
        let plain = RefreshProfile(name: "x", refreshTimes: [LocalTime(11), LocalTime(16), LocalTime(21)])
        XCTAssertTrue(plain.notes(autoContinueOn: true).isEmpty, "an ordinary plan has nothing to say")
        var night = plain
        night.continueAt = [LocalTime(16)]
        XCTAssertEqual(night.notes(autoContinueOn: false).map(\.code), ["continue.off"])
        XCTAssertTrue(night.notes(autoContinueOn: true).isEmpty, "real work replaces the planned opening; no extra night window")
        XCTAssertEqual(night.with(refreshTimes: [LocalTime(11), LocalTime(16)]).continueAt, [])
        XCTAssertEqual(night.with(workBlocks: []).continueAt, [LocalTime(16)])
        XCTAssertEqual(night.windowStarts.map(\.description), ["06:00", "11:00", "16:00"])
        XCTAssertTrue(night.isAppOpened(windowStartingAt: LocalTime(16)))
        XCTAssertFalse(night.isAppOpened(windowStartingAt: LocalTime(21)), "after the last refresh your own use opens it")
    }

    func testContinueAtRoundTripsButLegacyMarksNeverAuthorizeASend() throws {
        let p = RefreshProfile(name: "x", refreshTimes: [LocalTime(11)], continueAt: [LocalTime(6), LocalTime(11)])
        XCTAssertEqual(p.continueAt, [LocalTime(6)], "an end without a new opening cannot be authorized")
        let encoded = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(RefreshProfile.self, from: encoded), p)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("continueAfter"))
        let old = #"{"id":"a","name":"x","workBlocks":[],"refreshTimes":["11:00"],"continueAfter":["06:00","11:00"]}"#
        XCTAssertEqual(try JSONDecoder().decode(RefreshProfile.self, from: Data(old.utf8)).continueAt, [])
    }

    func testConcurrentOpeningMarkEditCannotBeOverwritten() {
        let p = RefreshProfile(name: "x", refreshTimes: [LocalTime(11)])
        var config = AppConfig(), changed = p
        config.upsertProfile(p)
        changed.continueAt = [LocalTime(6)]
        XCTAssertEqual(config.applyProfileEdit(base: p, edited: changed), .applied)
        XCTAssertEqual(config.applyProfileEdit(base: p, edited: p), .conflict(changed))
        XCTAssertEqual(config.activeProfile?.continueAt, [LocalTime(6)])
    }
}
