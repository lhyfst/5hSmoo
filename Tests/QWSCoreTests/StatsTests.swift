import XCTest
@testable import QWSCore

final class StatsTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    func d(_ y: Int, _ mo: Int, _ day: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: day, hour: h, minute: mi))!
    }

    func sample(_ t: Date, shortUsed: Double? = nil, shortResets: Date? = nil, weeklyUsed: Double? = nil,
                weeklyResets: Date? = nil, limitReached: Bool = false, tag: String? = "a") -> HistorySample {
        let short = shortUsed.map { WindowReading(usedPercent: $0, windowMinutes: 300, resetsAt: shortResets) }
        let weekly = weeklyUsed.map { WindowReading(usedPercent: $0, windowMinutes: 10_080, resetsAt: weeklyResets) }
        return HistorySample(reading: QuotaReading(readAt: t, short: short, weekly: weekly, limitReached: limitReached, accountTag: tag),
                             strategy: nil, paused: false)
    }

    func testWeeklyUtilizationAndLowerBound() {
        let prevReset = d(2026, 12, 18, 23, 38)
        let curReset = d(2026, 12, 25, 23, 38)
        let samples = [
            sample(d(2026, 12, 14, 10), weeklyUsed: 40, weeklyResets: prevReset),
            sample(d(2026, 12, 17, 12), weeklyUsed: 72, weeklyResets: prevReset),
            sample(d(2026, 12, 20, 2), weeklyUsed: 16, weeklyResets: curReset),
            sample(d(2026, 12, 20, 3), weeklyUsed: 20, weeklyResets: curReset),
        ]
        let s = StatsCalculator.compute(samples: samples, plan: Plan.classicWeekdays(), now: d(2026, 12, 20, 4),
                                        weeksToShow: 2, calendar: cal)
        XCTAssertEqual(s.weeks.count, 2)
        XCTAssertEqual(s.weeks[0].usedPercent, 72)
        XCTAssertTrue(s.weeks[0].isLowerBound, "last reading was more than an hour before the reset")
        XCTAssertFalse(s.weeks[0].inProgress)
        XCTAssertEqual(s.weeks[1].usedPercent, 20)
        XCTAssertTrue(s.weeks[1].inProgress)
        XCTAssertFalse(s.weeks[1].isLowerBound)
        XCTAssertEqual(s.currentWeek?.usedPercent, 20)
        XCTAssertEqual(s.sampleCount, 4)
        XCTAssertEqual(s.coverageDays, 3)
    }

    func testCurrentWeekIsProjectedAfterAnUnseenReset() {
        let oldReset = d(2026, 12, 18, 23, 38)
        let samples = [sample(d(2026, 12, 18, 12), weeklyUsed: 80, weeklyResets: oldReset)]
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2026, 12, 20, 4), weeksToShow: 2, calendar: cal)
        XCTAssertEqual(s.weeks.count, 2)
        XCTAssertEqual(s.weeks[0].usedPercent, 80)
        XCTAssertFalse(s.weeks[0].inProgress)
        XCTAssertTrue(s.weeks[1].inProgress, "the new week has no readings yet")
        XCTAssertNil(s.weeks[1].usedPercent)
        XCTAssertTrue(s.currentWeek?.inProgress ?? false)
        let atReset = StatsCalculator.compute(samples: samples, plan: Plan(), now: oldReset, weeksToShow: 2, calendar: cal)
        XCTAssertNil(atReset.currentWeeklyReset)
        XCTAssertNil(atReset.currentWeek?.usedPercent, "do not copy the old period when the clock hits its boundary")
    }

    /// Real sequence of 2026-12-20 → 12-22: the period announced to reset 12-25 23:38 (16 % used) was replaced on
    /// 12-22 15:45:46 by a new period anchored by the first request (resets 12-29 15:45:46).
    func testEarlyResetKeepsPreviousPeriod() {
        let oldReset = d(2026, 12, 25, 23, 38)
        let newReset = d(2026, 12, 29, 15, 45)
        let samples = [
            sample(d(2026, 12, 20, 2, 38), weeklyUsed: 16, weeklyResets: oldReset),
            sample(d(2026, 12, 20, 2, 40), weeklyUsed: 16, weeklyResets: oldReset),
            sample(d(2026, 12, 22, 16, 24), weeklyUsed: 0, weeklyResets: newReset),
        ]
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2026, 12, 22, 17), weeksToShow: 3, calendar: cal)
        XCTAssertEqual(s.weeks.count, 3)
        XCTAssertNil(s.weeks[0].usedPercent, "padding before the first observed period")
        XCTAssertEqual(s.weeks[1].usedPercent, 16, "the cut-short period must not disappear")
        XCTAssertTrue(s.weeks[1].endedEarly)
        XCTAssertEqual(s.weeks[1].weekEnd, d(2026, 12, 22, 15, 45))
        XCTAssertTrue(s.weeks[1].isLowerBound)
        XCTAssertFalse(s.weeks[1].inProgress)
        XCTAssertEqual(s.weeks[2].usedPercent, 0)
        XCTAssertTrue(s.weeks[2].inProgress)
        XCTAssertFalse(s.weeks[2].endedEarly)
        let summary = s.summaryText(calendar: cal)
        XCTAssertTrue(summary.contains("16%（12-22 提前重置）"))
        XCTAssertTrue(summary.contains("观测峰值"))
        XCTAssertFalse(summary.contains("≥16%"))
    }

    func testWeeklyPeakClosesAtObservedRecoveryBeforeLaterUse() throws {
        let last = d(2027, 2, 10, 9, 10), zero = d(2027, 2, 10, 9, 20), start = d(2027, 2, 10, 11)
        let week = WeeklyRecovery.period
        let history = [sample(last, weeklyUsed: 52, weeklyResets: d(2027, 2, 15)),
                       sample(zero, weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(week)),
                       sample(zero.addingTimeInterval(600), weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(week + 600)),
                       sample(start.addingTimeInterval(1200), weeklyUsed: 3, weeklyResets: start.addingTimeInterval(week))]
        for now in [zero, start.addingTimeInterval(1800)] {
            let s = StatsCalculator.compute(samples: history.reversed(), plan: Plan(), now: now, calendar: cal)
            let observed = s.weeks.filter { $0.usedPercent != nil }
            let previous = try XCTUnwrap(observed.first)
            XCTAssertEqual(previous.weekEnd, zero)
            XCTAssertFalse(previous.isLowerBound, "idle time after recovery is covered, not a missing tail")
            XCTAssertTrue(previous.endedEarly)
            XCTAssertEqual(observed.map(\.usedPercent), now == zero ? [52] : [52, 3])
            XCTAssertEqual(s.currentWeek?.weekStart, now == zero ? nil : start)
        }
    }

    func testWeeklyPeakKeepsCoverageFlagAcrossGenuineGap() throws {
        let last = d(2027, 2, 10, 1), zero = d(2027, 2, 10, 11)
        let s = StatsCalculator.compute(samples: [sample(last, weeklyUsed: 23, weeklyResets: d(2027, 2, 15)),
                                                  sample(zero, weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(WeeklyRecovery.period))],
                                        plan: Plan(), now: zero, calendar: cal)
        let observed = try XCTUnwrap(s.weeks.last)
        XCTAssertEqual(observed.weekEnd, zero)
        XCTAssertTrue(observed.isLowerBound)
        XCTAssertEqual(observed.usedPercent, 23)
        XCTAssertFalse(s.summaryText(calendar: cal).contains("≥23%"))
    }

    func testMovingDeadlineWithoutRecoveryIsNotAnotherWeeklyPeriod() {
        let first = d(2027, 2, 10, 9), reset = d(2027, 2, 15)
        let history = [sample(first, weeklyUsed: 35, weeklyResets: reset),
                       sample(first.addingTimeInterval(600), weeklyUsed: 39, weeklyResets: reset.addingTimeInterval(7200)),
                       sample(first.addingTimeInterval(1200), weeklyUsed: 36, weeklyResets: reset.addingTimeInterval(3600))]
        let s = StatsCalculator.compute(samples: history, plan: Plan(), now: first.addingTimeInterval(1800), calendar: cal)
        XCTAssertEqual(s.weeks.compactMap(\.usedPercent), [39])
        XCTAssertEqual(s.currentWeek?.sampleCount, 3)
        XCTAssertEqual(s.currentWeek?.weekEnd, reset.addingTimeInterval(3600))
        XCTAssertEqual(s.currentWeeklyReset, .fixed(reset.addingTimeInterval(3600)))
    }

    func testConsecutiveEarlyRecoveriesStaySeparateWithoutReplayingRetiredSamples() {
        let week = WeeklyRecovery.period
        let start = d(2027, 2, 1, 8)
        var history: [HistorySample] = []
        let peaks = [45.0, 19, 31, 49, 26, 35]
        for (index, peak) in peaks.enumerated() {
            let base = start.addingTimeInterval(Double(index) * 86_400)
            let end = base.addingTimeInterval(week)
            let zero = base.addingTimeInterval(22 * 3600)
            history.append(sample(base.addingTimeInterval(1800), weeklyUsed: 1, weeklyResets: end))
            if index > 0 {
                history.append(sample(base.addingTimeInterval(1900), weeklyUsed: 98, weeklyResets: end.addingTimeInterval(-86_400)))
            }
            history.append(sample(zero.addingTimeInterval(-600), weeklyUsed: peak, weeklyResets: end))
            if index + 1 < peaks.count {
                history.append(sample(zero, weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(week)))
            }
        }
        let s = StatsCalculator.compute(samples: history, plan: Plan(), now: d(2027, 2, 7, 7), calendar: cal)
        let observed = s.weeks.filter { $0.usedPercent != nil }
        XCTAssertEqual(observed.compactMap(\.usedPercent), peaks)
        XCTAssertTrue(observed.dropLast().allSatisfy { $0.endedEarly && !$0.isLowerBound })
        XCTAssertEqual(s.currentWeek?.usedPercent, peaks.last)
        XCTAssertEqual(observed.dropLast().map(\.weekEnd), WeeklyRecovery.events(in: history).map(\.time))
    }

    func testZeroWithUnknownDeadlineClosesOldPeriodWithoutInventingANewOne() {
        let t = d(2027, 2, 10, 9), zero = t.addingTimeInterval(600)
        let history = [sample(t, weeklyUsed: 37, weeklyResets: d(2027, 2, 15)), sample(zero, weeklyUsed: 0)]
        let s = StatsCalculator.compute(samples: history, plan: Plan(), now: zero, calendar: cal)
        XCTAssertNil(s.currentWeek)
        XCTAssertNil(s.currentWeeklyReset)
        XCTAssertEqual(s.weeks.last?.weekEnd, zero)
        XCTAssertEqual(s.weeks.compactMap(\.usedPercent), [37])
    }

    func testFixedZeroPeriodSurvivesFloatingIntervalAndNewAnchor() {
        let first = d(2027, 2, 10, 8), zero = d(2027, 2, 11, 8), next = d(2027, 2, 11, 9)
        let week = WeeklyRecovery.period
        let history = [sample(first, weeklyUsed: 0, weeklyResets: first.addingTimeInterval(week - 1800)),
                       sample(zero, weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(week)),
                       sample(zero.addingTimeInterval(600), weeklyUsed: 0, weeklyResets: zero.addingTimeInterval(week + 600)),
                       sample(next, weeklyUsed: 15, weeklyResets: next.addingTimeInterval(week))]
        let s = StatsCalculator.compute(samples: history, plan: Plan(), now: next, weeksToShow: 2, calendar: cal)
        XCTAssertEqual(s.weeks.compactMap(\.usedPercent), [0, 15])
        XCTAssertEqual(s.weeks.first?.weekEnd, zero)
        XCTAssertEqual(s.currentWeek?.weekStart, next)
        XCTAssertTrue(WeeklyRecovery.events(in: history).isEmpty, "do not invent a usage drop for the day chart")
    }

    func testGapBetweenPeriodsIsPlaceholder() {
        let a = d(2026, 12, 4, 10)
        let b = d(2026, 12, 25, 10)
        let s = StatsCalculator.compute(samples: [sample(d(2026, 12, 1, 9), weeklyUsed: 50, weeklyResets: a),
                                                  sample(d(2026, 12, 20, 9), weeklyUsed: 30, weeklyResets: b)],
                                        plan: Plan(), now: d(2026, 12, 20, 10), weeksToShow: 8, calendar: cal)
        let values = s.weeks.map(\.usedPercent)
        XCTAssertEqual(values.suffix(4), [50, nil, nil, 30])
        XCTAssertEqual(s.weeks.count, 8)
    }

    func testMissingWeeksAreNil() {
        let curReset = d(2026, 12, 25, 23, 38)
        let s = StatsCalculator.compute(samples: [sample(d(2026, 12, 20, 3), weeklyUsed: 20, weeklyResets: curReset)],
                                        plan: Plan(), now: d(2026, 12, 20, 4), weeksToShow: 4, calendar: cal)
        XCTAssertEqual(s.weeks.count, 4)
        XCTAssertNil(s.weeks[0].usedPercent)
        XCTAssertEqual(s.weeks.last?.usedPercent, 20)
    }

    func testFloatingWeeklyReadingsHaveNoFixedPeriodOrDate() {
        let t = d(2027, 1, 4, 8), week = 7 * 86_400.0
        let floating = [0.0, 600, 7200].map { delta in
            sample(t.addingTimeInterval(delta), weeklyUsed: 0, weeklyResets: t.addingTimeInterval(delta + week - 2))
        }
        let s = StatsCalculator.compute(samples: floating, plan: Plan(), now: t.addingTimeInterval(8000), calendar: cal)
        XCTAssertEqual(s.currentWeeklyReset, .floating)
        XCTAssertNil(s.currentWeek)
        XCTAssertTrue(s.weeks.isEmpty)
        XCTAssertTrue(s.summaryText(calendar: cal).contains("重置时间尚未固定"))
        XCTAssertFalse(s.summaryText(calendar: cal).contains("提前重置"))
        let old = sample(t.addingTimeInterval(-3600), weeklyUsed: 20, weeklyResets: t.addingTimeInterval(86_400))
        let mixed = StatsCalculator.compute(samples: [old] + floating, plan: Plan(), now: t.addingTimeInterval(8000), calendar: cal)
        XCTAssertEqual(mixed.currentWeeklyReset, .floating)
        XCTAssertNil(mixed.currentWeek)
        XCTAssertEqual(mixed.weeks.compactMap(\.usedPercent), [20], "do not turn floating timestamps into periods")
        let stale = StatsCalculator.compute(samples: [old], plan: Plan(), now: t.addingTimeInterval(2 * 86_400), calendar: cal)
        XCTAssertNil(stale.currentWeeklyReset, "a projected period is not a known reset time")
        let fixed = sample(t, weeklyUsed: 0, weeklyResets: t.addingTimeInterval(week - 3600))
        XCTAssertEqual(fixed.reading.weeklyResetEvidence, .fixed(t.addingTimeInterval(week - 3600)))
    }

    func testWindowUtilizationExhaustionAndRefreshPlacement() {
        var plan = Plan()
        plan.timeZoneIdentifier = "Asia/Shanghai"
        plan.week["mon"] = DayPlan(blocks: [FocusBlock(parsing: "08:00-12:00")!, FocusBlock(parsing: "13:00-17:00")!])
        let monday = (2027, 1, 4)
        let aReset = d(monday.0, monday.1, monday.2, 10, 0)
        let bReset = d(monday.0, monday.1, monday.2, 13, 30)
        let samples = [
            sample(d(2027, 1, 4, 5, 0), shortUsed: 0.5, shortResets: aReset),
            sample(d(2027, 1, 4, 8, 0), shortUsed: 50, shortResets: aReset),
            sample(d(2027, 1, 4, 9, 30), shortUsed: 100, shortResets: aReset),
            sample(d(2027, 1, 4, 8, 30), shortUsed: 0.5, shortResets: bReset),
            sample(d(2027, 1, 4, 12, 0), shortUsed: 40, shortResets: bReset),
            sample(d(2027, 1, 4, 13, 0), shortUsed: 60, shortResets: bReset),
        ]
        let s = StatsCalculator.compute(samples: samples, plan: plan, now: d(2027, 1, 4, 14, 0), calendar: cal)
        XCTAssertEqual(s.windowsCompleted, 2)
        XCTAssertEqual(s.averageWindowUtilization ?? 0, 80, accuracy: 0.001)
        XCTAssertEqual(s.windowsUsed90Plus, 1)
        XCTAssertEqual(s.windowsExhausted, 1)
        XCTAssertEqual(s.exhaustionEvents.count, 1)
        XCTAssertEqual(s.exhaustionEvents[0].waitMinutes, 30, accuracy: 0.001)
        XCTAssertFalse(s.exhaustionEvents[0].ongoing)
        XCTAssertEqual(s.totalWaitMinutes, 30, accuracy: 0.001)
        XCTAssertEqual(s.refreshesInFocus, 2)
        XCTAssertEqual(s.refreshesInMiddleHalf, 1, "10:00 is mid-block; 13:30 is at the start of the afternoon block")
    }

    func testUnanchoredFloatingReadIsNotAWindow() {
        let t = d(2027, 1, 4, 6, 0)
        // 0 % used with a full 5 h lead is the floating "not started" state.
        let s = StatsCalculator.compute(samples: [sample(t, shortUsed: 0, shortResets: t.addingTimeInterval(18_000))],
                                        plan: Plan(), now: t.addingTimeInterval(60), calendar: cal)
        XCTAssertEqual(s.windowsCompleted, 0)
        XCTAssertEqual(s.sampleCount, 1)
    }

    func testOngoingExhaustionUsesExpectedWait() {
        let reset = d(2027, 1, 4, 20, 0)
        let s = StatsCalculator.compute(samples: [sample(d(2027, 1, 4, 18, 0), shortUsed: 100, shortResets: reset)],
                                        plan: Plan(), now: d(2027, 1, 4, 19, 0), calendar: cal)
        XCTAssertEqual(s.windowsCompleted, 0)
        XCTAssertEqual(s.exhaustionEvents.count, 1)
        XCTAssertTrue(s.exhaustionEvents[0].ongoing)
        XCTAssertEqual(s.exhaustionEvents[0].waitMinutes, 120, accuracy: 0.001)
        XCTAssertEqual(s.totalWaitMinutes, 120, accuracy: 0.001)
    }

    func testAccountSwitchKeepsLatestAccountOnly() {
        let reset = d(2026, 12, 25, 23, 38)
        let samples = [
            sample(d(2026, 12, 19, 10), weeklyUsed: 50, weeklyResets: reset, tag: "old"),
            sample(d(2026, 12, 20, 2), weeklyUsed: 10, weeklyResets: reset, tag: "new"),
            sample(d(2026, 12, 20, 3), weeklyUsed: 12, weeklyResets: reset, tag: "new"),
        ]
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2026, 12, 20, 4), calendar: cal)
        XCTAssertEqual(s.accountCount, 2)
        XCTAssertEqual(s.sampleCount, 2)
        XCTAssertEqual(s.currentWeek?.usedPercent, 12)
    }

    func anchor(_ t: Date, _ s: AnchorStatus, resets: Date? = nil) -> AnchorAttempt {
        var x = AnchorAttempt(trigger: .scheduled, reasonCode: "t", startedAt: t, accountTag: "a")
        x.status = s
        x.resetsAt = resets
        return x
    }

    /// Window figures (app opens included) cover the last 14 days, not "this week" (review 12-26: scopes were mixed).
    func testConfirmedAppAnchorsInLast14Days() {
        let curReset = d(2026, 12, 25, 23, 38)
        let anchors = [anchor(d(2026, 12, 1, 5), .confirmed),    // older than 14 days
                       anchor(d(2026, 12, 17, 5), .confirmed),   // previous weekly period, still within 14 days
                       anchor(d(2026, 12, 19, 5), .confirmed),
                       anchor(d(2026, 12, 20, 5), .notCounted),
                       anchor(d(2026, 12, 21, 5), .confirmed)]
        let s = StatsCalculator.compute(samples: [sample(d(2026, 12, 21, 6), weeklyUsed: 30, weeklyResets: curReset)],
                                        plan: Plan(), now: d(2026, 12, 21, 7), calendar: cal, anchors: anchors)
        XCTAssertEqual(s.appAnchors, 3)
        XCTAssertEqual(s.windowDays, 14)
        XCTAssertTrue(s.summaryText(calendar: cal).contains("近 14 天 App 开窗：3 次"))
    }

    func testWindowFiguresCoverLast14DaysOnly() {
        let old = d(2026, 12, 1, 10), recent = d(2026, 12, 20, 10)
        let s = StatsCalculator.compute(samples: [sample(d(2026, 12, 1, 9), shortUsed: 100, shortResets: old),
                                                  sample(d(2026, 12, 20, 9), shortUsed: 40, shortResets: recent)],
                                        plan: Plan(), now: d(2026, 12, 21), calendar: cal)
        XCTAssertEqual(s.windowsCompleted, 1)
        XCTAssertEqual(s.windowsExhausted, 0, "the exhausted window is three weeks old")
        XCTAssertTrue(s.exhaustionEvents.isEmpty)
        XCTAssertEqual(s.averageWindowUtilization ?? 0, 40, accuracy: 0.001)
    }

    /// Review 12-26: the same readings scored 10/11 or 7/11 depending on today's plan. Refreshes are judged against
    /// the work time recorded with the readings; only history without a record falls back to today's plan.
    func testRefreshesJudgedByPlanInEffectThen() {
        let morning = [FocusBlock(parsing: "08:00-12:00")!]
        let r1 = d(2027, 1, 4, 10, 0), r2 = d(2027, 1, 5, 15, 0)
        var withPlan = sample(d(2027, 1, 4, 9, 0), shortUsed: 30, shortResets: r1)
        withPlan.workBlocks = morning
        let samples = [withPlan, sample(d(2027, 1, 5, 14, 0), shortUsed: 30, shortResets: r2)]
        func plan(_ block: String) -> Plan { RefreshProfile(name: "x", workBlocks: [FocusBlock(parsing: block)!]).plan(timeZoneIdentifier: "Asia/Shanghai") }

        let a = StatsCalculator.compute(samples: samples, plan: plan("13:00-17:00"), now: d(2027, 1, 6), calendar: cal)
        XCTAssertEqual(a.windowsCompleted, 2)
        XCTAssertEqual(a.refreshesInMiddleHalf, 2, "10:00 by the recorded 08–12; 15:00 by today's 13–17")
        XCTAssertEqual(a.refreshesJudgedByCurrentPlan, 1)

        let b = StatsCalculator.compute(samples: samples, plan: plan("18:00-22:00"), now: d(2027, 1, 6), calendar: cal)
        XCTAssertEqual(b.refreshesInMiddleHalf, 1, "changing today's plan must not rewrite the recorded day")
        XCTAssertTrue(b.summaryText(calendar: cal).contains("按当前方案回算"))
    }

    func testRefreshReportedOneSecondApartIsOneWindow() {
        let a = d(2027, 1, 4, 15, 6).addingTimeInterval(59)
        let samples = [sample(d(2027, 1, 4, 12), shortUsed: 20, shortResets: a),
                       sample(d(2027, 1, 4, 13), shortUsed: 40, shortResets: a.addingTimeInterval(1))]
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2027, 1, 5), calendar: cal)
        XCTAssertEqual(s.windowsCompleted, 1)
        XCTAssertEqual(s.averageWindowUtilization ?? 0, 40, accuracy: 0.001)
    }

    func testAppWindowsWithoutObservedUse() {
        let r1 = d(2027, 1, 4, 11, 0), r2 = d(2027, 1, 4, 16, 0), r3 = d(2027, 1, 4, 21, 0)
        let samples = [sample(d(2027, 1, 4, 7), shortUsed: 0, shortResets: r1), sample(d(2027, 1, 4, 10), shortUsed: 0, shortResets: r1),
                       sample(d(2027, 1, 4, 12), shortUsed: 0, shortResets: r2), sample(d(2027, 1, 4, 15), shortUsed: 35, shortResets: r2),
                       sample(d(2027, 1, 4, 17), shortUsed: 0, shortResets: r3)]
        let anchors = [anchor(d(2027, 1, 4, 6), .confirmed, resets: r1),
                       anchor(d(2027, 1, 4, 11), .confirmed, resets: r2),
                       anchor(d(2027, 1, 4, 16), .confirmed, resets: r3)]   // still running: not judged yet
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2027, 1, 4, 18), calendar: cal, anchors: anchors)
        XCTAssertEqual(s.appAnchors, 3)
        XCTAssertEqual(s.appWindowsWithoutUse, 1)
        XCTAssertTrue(s.summaryText(calendar: cal).contains("其中 1 个窗口结束时未观测到使用"))
    }

    func testEmptyHistory() {
        let s = StatsCalculator.compute(samples: [], plan: Plan(), now: d(2026, 12, 20), calendar: cal)
        XCTAssertEqual(s.sampleCount, 0)
        XCTAssertTrue(s.weeks.isEmpty)
        XCTAssertNil(s.currentWeek)
        XCTAssertNil(s.averageWindowUtilization)
        XCTAssertTrue(s.summaryText(calendar: cal).contains("还没有统计读数"))
    }

    func testSummaryTextContainsKeyNumbers() {
        let reset = d(2027, 1, 4, 10, 0)
        let s = StatsCalculator.compute(samples: [sample(d(2027, 1, 4, 9, 30), shortUsed: 100, shortResets: reset)],
                                        plan: Plan(), now: d(2027, 1, 4, 11, 0), calendar: cal)
        let text = s.summaryText(calendar: cal)
        XCTAssertTrue(text.contains("5 小时窗"))
        XCTAssertTrue(text.contains("观测到的额度耗尽时长"))
        XCTAssertFalse(text.contains("用尽后等待"), "renamed: it is observed exhaustion, not measured waiting")
        XCTAssertTrue(text.contains("数据"))
    }

    // MARK: History store

    func testHistoryAppendLoadAndPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-history-\(UUID().uuidString)", isDirectory: true)
        let store = ConfigStore(directory: dir)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        try store.appendHistory(sample(t, shortUsed: 10, shortResets: t.addingTimeInterval(18_000), weeklyUsed: 30, weeklyResets: t.addingTimeInterval(500_000)))
        try store.appendHistory(sample(t.addingTimeInterval(600), shortUsed: 20, shortResets: t.addingTimeInterval(18_000), weeklyUsed: 31, weeklyResets: t.addingTimeInterval(500_000)))
        let loaded = store.loadHistory()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].reading.short?.usedPercent, 10)
        XCTAssertEqual(loaded[1].reading.weekly?.usedPercent, 31)
        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.historyURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
    }

    func testHistorySurvivesBadUTF8AndATornTailDuringAutomaticCompaction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-history-\(UUID())", isDirectory: true)
        let store = ConfigStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.appendHistory(sample(now.addingTimeInterval(-60), weeklyUsed: 20, weeklyResets: now), now: now)
        var data = try Data(contentsOf: store.historyURL)
        data.append(contentsOf: [0xFF, 0x0A])
        data.append(Data(repeating: 0x78, count: ConfigStore.historyCompactThreshold))
        try data.write(to: store.historyURL)
        XCTAssertEqual(store.loadHistory().count, 1)
        try store.appendHistory(sample(now, weeklyUsed: 30, weeklyResets: now), now: now)
        XCTAssertEqual(store.loadHistory().compactMap { $0.reading.weekly?.usedPercent }, [20, 30])
        XCTAssertLessThan(try Data(contentsOf: store.historyURL).count, ConfigStore.historyCompactThreshold)
    }

    func testCompactionDoesNotReplaceWhollyUnreadableHistory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-history-\(UUID())", isDirectory: true)
        let store = ConfigStore(directory: dir)
        try store.compactHistory()
        for bad in [Data([0xFF, 0x0A]), Data("not-json\n".utf8)] {
            try bad.write(to: store.historyURL)
            XCTAssertThrowsError(try store.compactHistory())
            XCTAssertEqual(try Data(contentsOf: store.historyURL), bad)
        }
    }

    func testHistorySkipsMalformedLinesAndCompactsOldSamples() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo-history-\(UUID().uuidString)", isDirectory: true)
        let store = ConfigStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try store.appendHistory(sample(now.addingTimeInterval(-200 * 86_400), weeklyUsed: 5, weeklyResets: now))
        try store.appendHistory(sample(now.addingTimeInterval(-60), weeklyUsed: 50, weeklyResets: now))
        let handle = try FileHandle(forWritingTo: store.historyURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not-json\n".utf8))
        try handle.close()
        XCTAssertEqual(store.loadHistory().count, 2, "malformed line is skipped")
        try store.compactHistory(now: now, keepDays: 120)
        let after = store.loadHistory()
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].reading.weekly?.usedPercent, 50)
    }
}

extension StatsTests {
    /// Readings around a weekly reset reported reset times minutes apart; they are one period, not three.
    func testWeeklyResetJitterIsOnePeriod() {
        let a = d(2026, 12, 26, 6, 54), b = d(2026, 12, 26, 6, 59), c = d(2026, 12, 26, 7, 0)
        let old = d(2026, 12, 26, 6, 0)
        let samples = [sample(d(2026, 12, 25, 10), weeklyUsed: 32, weeklyResets: old.addingTimeInterval(54 * 60)),
                       sample(d(2026, 12, 26, 7, 1), weeklyUsed: 0, weeklyResets: a.addingTimeInterval(7 * 86_400)),
                       sample(d(2026, 12, 26, 7, 2), weeklyUsed: 0, weeklyResets: b.addingTimeInterval(7 * 86_400)),
                       sample(d(2026, 12, 26, 9), weeklyUsed: 44, weeklyResets: c.addingTimeInterval(7 * 86_400))]
        let s = StatsCalculator.compute(samples: samples, plan: Plan(), now: d(2026, 12, 27), weeksToShow: 3, calendar: cal)
        XCTAssertEqual(s.weeks.compactMap(\.usedPercent), [32, 44])
    }
}
