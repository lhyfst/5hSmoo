import XCTest
@testable import QWSCore

final class UsageSeriesTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }()

    func d(_ h: Int, _ m: Int = 0, day: Int = 23) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    func s(_ t: Date, _ used: Double, _ resets: Date) -> HistorySample {
        HistorySample(reading: QuotaReading(readAt: t, short: WindowReading(usedPercent: used, windowMinutes: 300, resetsAt: resets),
                                            weekly: nil, accountTag: "a"), strategy: nil, paused: false)
    }

    /// Shape of the real 12-23 data: a window 10:03–15:03 used 13 % by 13:52 and 44 % by ~14:50, then a new window.
    func samples() -> [HistorySample] {
        let w1 = d(15, 3)
        let w2 = d(20, 8)
        return [
            s(d(12, 0), 0, w1), s(d(13, 42), 0, w1), s(d(13, 52), 13, w1), s(d(14, 22), 31, w1), s(d(14, 52), 44, w1),
            s(d(15, 0), 44, w1),
            s(d(15, 5), 0, d(20, 5)),        // floating (idle) after the refresh
            s(d(15, 9), 0, w2), s(d(16, 0), 6, w2), s(d(17, 0), 6, w2),
        ]
    }

    func testIncrementsAndDailyTotal() {
        let inc = UsageSeries.increments(samples())
        XCTAssertEqual(inc.map(\.percent), [13, 18, 13, 6])
        let day = UsageSeries.day(d(12), samples: samples(), now: d(17, 30), calendar: cal)
        XCTAssertEqual(day.totalPercent, 50, accuracy: 1e-9)
        XCTAssertEqual(day.refreshes, [d(15, 3)])
    }

    func weekly(_ t: Date, _ used: Double, _ resets: Date, tag: String? = "a") -> HistorySample {
        HistorySample(reading: QuotaReading(readAt: t, short: nil, weekly: WindowReading(usedPercent: used,
                                            windowMinutes: 10_080, resetsAt: resets), accountTag: tag), strategy: nil, paused: false)
    }

    func testEarlyWeeklyRecoveryUsesFirstFullReadingNotLaterFirstUse() throws {
        let week = 7 * 86_400.0
        let last = d(1, 46), first = d(12, 11), active = d(13)
        var before = weekly(last, 23, d(15, day: 25))
        before.reading.short = WindowReading(usedPercent: 95, windowMinutes: 300, resetsAt: d(4))
        let reads = [before, weekly(first, 0, first.addingTimeInterval(week)),
                     weekly(d(12, 21), 0, d(12, 21).addingTimeInterval(week)),
                     weekly(active, 2, d(12, 45).addingTimeInterval(week))]
        let day = UsageSeries.day(first, samples: reads.reversed(), now: active, calendar: cal)
        XCTAssertEqual(day.refreshes, [d(4)], "5-hour markers are independent")
        XCTAssertEqual(day.weeklyRecoveries.count, 1, "newly anchored use after a floating phase is not a second recovery")
        let event = try XCTUnwrap(day.weeklyRecoveries.first)
        XCTAssertEqual(event.time, first)
        XCTAssertEqual(event.evidence, .firstDetected)
    }

    func testInferredWeeklyRefreshIsOnJustOneDay() {
        let midnight = d(0, day: 24), last = d(23, 55), first = d(0, 5, day: 24)
        for boundary in [midnight.addingTimeInterval(-60), midnight] {
            for used in [2.0, 45.0] { // the intervening use may hide the drop
                let reads = [weekly(last, 40, boundary), weekly(first, used, boundary.addingTimeInterval(168 * 3600))]
                let event = WeeklyRecovery(time: boundary, evidence: .inferredFromNextReset)
                XCTAssertEqual(UsageSeries.day(last, samples: reads, now: first, calendar: cal).weeklyRecoveries, boundary < midnight ? [event] : [])
                XCTAssertEqual(UsageSeries.day(first, samples: reads, now: first, calendar: cal).weeklyRecoveries, boundary < midnight ? [] : [event])
                XCTAssertTrue(UsageSeries.day(first, samples: reads, now: boundary, calendar: cal).weeklyRecoveries.isEmpty, "no post-reset reading yet")
            }
        }
    }

    func testWeeklyBackdatingUsesElapsedHoursAcrossDaylightSaving() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let start = ny.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 12))!
        let end = ny.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 13))!
        let first = start.addingTimeInterval(300)
        let reads = [weekly(start.addingTimeInterval(-300), 28, start), weekly(first, 1, end)]
        XCTAssertEqual(UsageSeries.day(first, samples: reads, now: first, calendar: ny).weeklyRecoveries,
                       [WeeklyRecovery(time: start, evidence: .inferredFromNextReset)])
    }

    func testASecondReadingCanFixTheResetButNeverMoveItPastFirstDetection() {
        let week = 168 * 3600.0, last = d(23, 45), first = d(0, 0, day: 24), active = d(0, 30, day: 24)
        let old = weekly(last, 23, d(18, day: 25))
        let zero = weekly(first, 0, first.addingTimeInterval(week - 300)) // a moving prediction, not 23:55
        for start in [last, d(23, 55), first.addingTimeInterval(60)] {
            let reads = [old, zero, weekly(active, 2, start.addingTimeInterval(week))]
            let all = [last, first].flatMap { UsageSeries.day($0, samples: reads, now: active, calendar: cal).weeklyRecoveries }
            let plausible = start > last && start <= first
            XCTAssertEqual(all, [WeeklyRecovery(time: plausible ? start : first, evidence: plausible ? .inferredFromNextReset : .firstDetected)])
            XCTAssertEqual(UsageSeries.day(first, samples: reads, now: first, calendar: cal).weeklyRecoveries,
                           [WeeklyRecovery(time: first, evidence: .firstDetected)], "do not consult a future anchor")
        }
    }

    func testFullWeeklyReadingNeedsNoResetTimestampButDoesNeedEarlierUse() {
        let before = weekly(d(10), 23, d(18, day: 25))
        var zero = weekly(d(11), 0, d(18, day: 25))
        zero.reading.weekly?.resetsAt = nil
        XCTAssertEqual(WeeklyRecovery.events(in: [before, zero]), [WeeklyRecovery(time: d(11), evidence: .firstDetected)])
        zero.reading.weekly?.resetsAt = d(10, 59) // Provider has updated the percentage before updating the date.
        XCTAssertEqual(WeeklyRecovery.events(in: [before, zero]), [WeeklyRecovery(time: d(11), evidence: .firstDetected)])
        XCTAssertTrue(WeeklyRecovery.events(in: [zero]).isEmpty)
        let muchLater = d(11).addingTimeInterval(16 * 86_400)
        let newWeek = weekly(muchLater, 0, muchLater.addingTimeInterval(168 * 3600))
        XCTAssertEqual(WeeklyRecovery.events(in: [before, newWeek]), [WeeklyRecovery(time: muchLater, evidence: .firstDetected)],
                       "long absence: record detection of full quota, not a series of invented reset dates")
    }

    func testNoWeeklyMarkerFromJitterFloatingReadsOrUnrelatedAccounts() {
        let week = 7 * 86_400.0, last = d(10), first = d(11), oldEnd = d(12, day: 25)
        let before = weekly(last, 23, oldEnd)
        func events(_ reads: [HistorySample]) -> [WeeklyRecovery] {
            UsageSeries.day(first, samples: reads, now: d(22), calendar: cal).weeklyRecoveries
        }
        XCTAssertTrue(events([before, weekly(first, 22, oldEnd.addingTimeInterval(6 * 60))]).isEmpty)
        XCTAssertTrue(events([before, weekly(first, 1, oldEnd.addingTimeInterval(2 * 3600))]).isEmpty, "adjusted prediction with no new period")
        XCTAssertTrue(events([weekly(last, 0, last.addingTimeInterval(week)), weekly(first, 0, first.addingTimeInterval(week))]).isEmpty)
        XCTAssertTrue(events([before, weekly(first, 0, first.addingTimeInterval(week), tag: "b")]).isEmpty)
        XCTAssertTrue(events([before, weekly(first, 0, first.addingTimeInterval(week), tag: nil)]).isEmpty)
        XCTAssertTrue(events([weekly(last, 23, oldEnd, tag: nil), weekly(first, 0, first.addingTimeInterval(week), tag: nil)]).isEmpty)
        XCTAssertTrue(events([weekly(last.addingTimeInterval(-2 * week), 60, oldEnd.addingTimeInterval(-2 * week)),
                              weekly(first, 1, first.addingTimeInterval(week))]).isEmpty, "do not assert one recovery for multiple missing weeks")
        XCTAssertTrue(events([before]).isEmpty)
        var invalid = weekly(first, 0, first.addingTimeInterval(week))
        invalid.reading.weekly?.windowMinutes = 1440
        XCTAssertTrue(events([before, invalid]).isEmpty)
        invalid.reading.weekly?.windowMinutes = 10_080
        invalid.reading.pool = "other"
        XCTAssertTrue(events([before, invalid]).isEmpty)
        let newEnd = first.addingTimeInterval(week)
        let replay = [before, weekly(first, 1, newEnd), weekly(d(11, 5), 23, oldEnd), weekly(d(11, 7), 1, newEnd)]
        XCTAssertEqual(events(replay).count, 1, "an old cached boundary reappearing must not duplicate the recovery")
    }

    func testCurveShowsActualReadingsOnEitherSideOfRefresh() {
        let day = UsageSeries.day(d(12), samples: samples(), now: d(17, 30), calendar: cal)
        let around = day.points.filter { $0.time >= d(15, 0) && $0.time <= d(15, 6) }
        XCTAssertEqual(around.map(\.usedPercent), [44, 0], "refresh marker is separate; do not invent readings")
        XCTAssertNotEqual(around.first?.segment, around.last?.segment)
        XCTAssertEqual(day.points.first?.usedPercent, 0)
        XCTAssertTrue(day.points.map(\.time) == day.points.map(\.time).sorted())
    }

    func testDailyTotalsIncludeEmptyDays() {
        let totals = UsageSeries.dailyTotals(samples(), days: 3, now: d(10, day: 24), calendar: cal)
        XCTAssertEqual(totals.count, 3)
        XCTAssertEqual(totals.map(\.percent), [0, 50, 0])
        XCTAssertEqual(totals.map(\.hasData), [false, true, false], "days without readings are unknown, not zero use")
        XCTAssertEqual(UsageSeries.daysWithData(samples(), calendar: cal), [cal.startOfDay(for: d(12))])
        XCTAssertFalse(UsageSeries.day(d(12, day: 22), samples: samples(), now: d(10, day: 24), calendar: cal).hasData)
        XCTAssertTrue(UsageSeries.day(d(12), samples: samples(), now: d(10, day: 24), calendar: cal).hasData)
    }

    func testTodaysWorkOverlayFollowsEditsWithoutNewReadings() {
        let readAt = d(16, 55), now = d(17)
        let previous = PlanText.parseBlocks("00:00-05:30,16:30-18:00,19:30-21:00,23:00-24:00").blocks
        let edited = PlanText.parseBlocks("09:00-13:00,14:00-18:00,19:00-24:00").blocks
        var sample = s(readAt, 25, d(20))
        sample.workBlocks = previous
        func chart(_ active: [FocusBlock]) -> DayUsage {
            UsageSeries.day(now, samples: [sample], now: now, calendar: cal, activeWorkBlocks: active)
        }
        XCTAssertEqual(chart(previous).workBlocks, previous)
        let after = chart(edited)
        XCTAssertEqual(after.workBlocks, edited)
        XCTAssertFalse(after.usesCurrentWorkBlocksForPastDay)
        XCTAssertEqual(cal.date(on: after.dayStart, at: edited.last!.end), d(0, day: 24))
        XCTAssertEqual(after.points, chart(previous).points, "only the background changes")
        XCTAssertTrue(chart([]).workBlocks.isEmpty, "clearing the plan must not bring back a recorded work block")
        XCTAssertEqual(sample.workBlocks, previous)
    }

    func testPastWorkOverlayUsesLastRecordedScheduleForThatDayAndAccount() {
        let today = d(0, 5, day: 24), yesterday = d(23, 59)
        let current = PlanText.parseBlocks("09:00-13:00,14:00-18:00,19:00-24:00").blocks
        let old = PlanText.parseBlocks("00:00-05:30").blocks
        func sample(_ time: Date, _ work: [FocusBlock]?, _ tag: String = "a") -> HistorySample {
            var sample = s(time, 10, time.addingTimeInterval(3_600))
            sample.workBlocks = work
            sample.reading.accountTag = tag
            return sample
        }
        func chart(_ saved: [FocusBlock]?) -> DayUsage {
            let reads = [sample(today, current), sample(yesterday, nil), sample(d(23, 58), old, "b"), sample(d(23, 57), saved)]
            return UsageSeries.day(yesterday, samples: reads, now: today, calendar: cal, activeWorkBlocks: current)
        }
        XCTAssertEqual(chart(old).workBlocks, old)
        XCTAssertEqual(chart([]).workBlocks, [], "an explicitly empty past schedule is not missing data")
        XCTAssertFalse(chart([]).usesCurrentWorkBlocksForPastDay)
        XCTAssertEqual(chart(nil).workBlocks, current)
        XCTAssertTrue(chart(nil).usesCurrentWorkBlocksForPastDay, "legacy history uses a labelled fallback")
    }

    /// Review 12-26: 15:06:18 and 15:06:19 were drawn as two refreshes on the day chart.
    func testRefreshReportedOneSecondApartIsOneRefresh() {
        let a = d(15, 6).addingTimeInterval(18), b = a.addingTimeInterval(1)
        let edge = d(20, 6).addingTimeInterval(59), edge2 = edge.addingTimeInterval(1)   // across a minute boundary
        let list = [s(d(14, 0), 20, a), s(d(14, 10), 30, b), s(d(15, 30), 5, edge), s(d(15, 40), 8, edge2)]
        let day = UsageSeries.day(d(12), samples: list, now: d(23), calendar: cal)
        XCTAssertEqual(day.refreshes.count, 2)
        XCTAssertEqual(day.points.map(\.usedPercent), [20, 30, 5, 8], "reset jitter adds neither level readings nor spurious segments")
        XCTAssertEqual(day.points.map(\.segment), [0, 0, 1, 1])
    }

    func testCurveBreaksWhereReadingsStop() {
        let w = d(14, 0)
        let list = [s(d(9, 10), 5, w), s(d(9, 20), 8, w), s(d(12, 0), 30, w), s(d(12, 10), 31, w)]
        let day = UsageSeries.day(d(12), samples: list, now: d(13), calendar: cal)
        XCTAssertEqual(day.points.map(\.segment), [0, 0, 1, 1], "no flat line through 2.5 h without readings")
    }

    func testOtherAccountIgnored() {
        var other = s(d(16, 30), 90, d(20, 8))
        other.reading.accountTag = "b"
        var mixed = samples()
        mixed.insert(other, at: 0)
        mixed.append(s(d(17, 30), 10, d(20, 8)))
        XCTAssertEqual(UsageSeries.day(d(12), samples: mixed, now: d(18), calendar: cal).totalPercent, 54, accuracy: 1e-9)
    }
}

extension UsageSeriesTests {
    /// Intensity spreads each increment over the time between readings; unobserved time is not zero use.
    func testIntensityPerSlot() {
        let slots = UsageSeries.dayIntensity(samples(), day: d(12), calendar: cal, now: d(17, 30))
        func at(_ h: Int, _ m: Int) -> (start: Date, windowsPerHour: Double?, limited: Bool)? { slots.first { $0.start == d(h, m) } }
        XCTAssertNil(at(9, 0)?.windowsPerHour, "no readings before 12:00: unknown, not zero")
        XCTAssertNil(at(12, 30)?.windowsPerHour, "12:00→13:42 is a 102-minute gap: unobserved")
        // 14:30 slot: 22 of the 30 min of 14:22→14:52 (+13 %) = 9.53 %, then 14:52–15:00 idle → 0.19 windows/hour.
        XCTAssertEqual(at(14, 30)?.windowsPerHour ?? -1, 0.19, accuracy: 0.01)
        XCTAssertNil(at(15, 0)?.windowsPerHour, "three readings from different windows are not an observed zero rate")
        let profile = UsageSeries.intensity(samples(), days: 7, now: d(17, 30), calendar: cal)
        XCTAssertEqual(profile.daysWithData, 1)
        XCTAssertEqual(profile.slots.count, 48)
        XCTAssertEqual(profile.slots[29].windowsPerHour, 0.19, accuracy: 0.01, "14:30 slot")
        XCTAssertEqual(profile.slots[18].observed, 0, "09:00 never observed")
    }

    func testIntensityKeepsPartialSlotsAndBreaksUnobservedStretches() {
        let r = d(13)
        let reads = [s(d(9), 0, r), s(d(9, 10), 10, r), s(d(11), 10, r), s(d(11, 10), 20, r)]
        let p = UsageSeries.intensity(reads, days: 1, now: d(11, 10), calendar: cal)
        XCTAssertEqual(p.observedRuns.map { $0.map(\.minuteOfDay) }, [[9 * 60], [11 * 60]])
        XCTAssertEqual(p.slots[22].windowsPerHour, 0.6, accuracy: 0.001)
    }

    func testAllThreeMetricsUseSameHistoryAndWeightCoveredTime() throws {
        let a = d(12), b = d(12, day: 24)
        var reads = [s(d(8), 10, a), s(d(8, 10), 40, a), s(d(8, 30), 40, a),
                     s(d(8, day: 24), 90, b), s(d(8, 10, day: 24), 90, b)]
        // Extra polling in the 90% stretch must not multiply its weight.
        for minute in 1..<10 { reads.append(s(d(8, minute, day: 24), 90, b)) }
        let now = d(9, day: 24)
        for days in [7, 28] {
            let p = UsageSeries.intensity(reads, days: days, now: now, calendar: cal)
            let slot = p.slots[16]
            XCTAssertEqual(p.daysWithData, 2)
            XCTAssertEqual(try XCTUnwrap(slot.value(for: .used)), 45, accuracy: 1e-9) // (10×10 + 40×20 + 90×10) / 40
            XCTAssertEqual(try XCTUnwrap(slot.value(for: .remaining)), 55, accuracy: 1e-9)
            XCTAssertEqual(try XCTUnwrap(slot.value(for: .intensity)), 0.45, accuracy: 1e-9)
            XCTAssertEqual(p.slots[17].value(for: .used), 40, "an isolated endpoint is an actual level, not a rate")
            XCTAssertNil(p.slots[17].value(for: .intensity))
            XCTAssertTrue(QuotaMetric.allCases.allSatisfy { p.slots[18].value(for: $0) == nil })
        }
    }

    func testAdjacentObservedSlotsAcrossRefreshStayDisconnected() {
        let r = d(9, 30), r2 = d(14, 30)
        let reads = [s(d(9, 10), 75, r), s(d(9, 20), 75, r), s(d(9, 31), 15, r2), s(d(9, 41), 15, r2)]
        let p = UsageSeries.intensity(reads, days: 7, now: d(10), calendar: cal)
        XCTAssertEqual(p.slots[18].meanUsedPercent, 75); XCTAssertEqual(p.slots[19].meanUsedPercent, 15)
        for metric in QuotaMetric.allCases { XCTAssertEqual(p.runs(for: metric).map(\.count), [1, 1]) }
        let runs = UsageSeries.dayRateRuns(UsageSeries.dayRates(reads, day: d(9), calendar: cal, now: d(10)))
        XCTAssertEqual(runs.map { $0.map(\.time) }, [[d(9, 10), d(9, 15), d(9, 20)], [d(9, 31), d(9, 36), d(9, 41)]])
        // Old window's last sample exactly on a slot edge must not anchor a line to the next window's mean.
        let edge = [s(d(9, 10), 75, d(9, 32)), s(d(9, 30), 75, d(9, 32)),
                    s(d(9, 35), 5, d(14, 33)), s(d(9, 45), 5, d(14, 33))]
        let mixed = UsageSeries.intensity(edge, days: 1, now: d(10), calendar: cal)
        XCTAssertEqual(mixed.slots[19].meanUsedPercent, 5)
        XCTAssertEqual(mixed.runs(for: .used).map(\.count), [1, 1])
    }

    func testNoIntensityThroughMissingReadingInsideOneBucket() throws {
        let r = d(13)
        var missing = s(d(9, 10), 20, r); missing.reading.short = nil
        let reads = [s(d(9), 10, r), s(d(9, 5), 15, r), missing, s(d(9, 15), 20, r), s(d(9, 25), 30, r)]
        let slot = try XCTUnwrap(UsageSeries.dayRates(reads, day: d(9), calendar: cal, now: d(10)).first { $0.start == d(9) })
        XCTAssertEqual(slot.spans.map(\.start), [d(9), d(9, 15)])
        XCTAssertEqual(slot.spans.map(\.end), [d(9, 5), d(9, 25)])
        XCTAssertEqual(try XCTUnwrap(slot.windowsPerHour), 0.6, accuracy: 1e-9)
    }

    func testDoNotMixAccountsPoolsUnsupportedWindowsOrMissingLevels() {
        let r = d(13)
        var other = s(d(9, 10), 95, r); other.reading.accountTag = "b"
        var wrongPool = s(d(9, 12), 90, r); wrongPool.reading.pool = "other"
        var wrongLength = s(d(9, 14), 85, r); wrongLength.reading.short?.windowMinutes = 60
        var raw = s(d(9, 20), 32, r); raw.reading.short?.resetsAt = nil
        let reads = [other, wrongPool, wrongLength, raw]
        let p = UsageSeries.intensity(reads, days: 7, now: d(10), calendar: cal)
        XCTAssertEqual(p.slots[18].value(for: .used), 32); XCTAssertNil(p.slots[18].value(for: .intensity))
        XCTAssertEqual(UsageSeries.day(d(9), samples: reads, now: d(10), calendar: cal).points.map(\.usedPercent), [32])
        XCTAssertEqual(UsageSeries.intensity([wrongPool, wrongLength], days: 7, now: d(10), calendar: cal).daysWithData, 0)
    }

    func testLimitedIsNotAnObservedZeroAndStillHasActualLevels() {
        let r = d(13)
        var reads = [s(d(9), 20, r), s(d(9, 10), 20, r)]
        for i in reads.indices { reads[i].reading.ordinaryUsageAllowed = false }
        let slot = UsageSeries.intensity(reads, days: 7, now: d(10), calendar: cal).slots[18]
        XCTAssertTrue(slot.hadLimitedReading); XCTAssertEqual(slot.limited, 1)
        XCTAssertNil(slot.value(for: .intensity)); XCTAssertEqual(slot.value(for: .remaining), 80)
        let daily = UsageSeries.dayRates(reads, day: d(9), calendar: cal, now: d(10))[18]
        XCTAssertNil(daily.windowsPerHour); XCTAssertTrue(daily.limited)
        let single = UsageSeries.intensity([reads[0]], days: 7, now: d(10), calendar: cal).slots[18]
        XCTAssertTrue(single.hadLimitedReading); XCTAssertEqual(single.value(for: .used), 20)
    }

    func testDailyRateCurveStopsAtLimitsAndMissingReadings() throws {
        let r = d(13)
        var limited = s(d(9, 10), 20, r); limited.reading.ordinaryUsageAllowed = false
        var missing = s(d(9, 50), 65, r); missing.reading.short = nil
        let reads = [s(d(9), 10, r), limited, s(d(9, 20), 50, r), s(d(9, 30), 60, r),
                     s(d(9, 40), 65, r), missing, s(d(10), 70, r), s(d(10, 10), 75, r)]
        let rates = UsageSeries.dayRates(reads, day: d(9), calendar: cal, now: d(11))
        // Exclude both the limited time and the unexplained level jump during it from intensity.
        XCTAssertEqual(try XCTUnwrap(rates[18].windowsPerHour), 0.6, accuracy: 1e-9)
        let runs = UsageSeries.dayRateRuns(rates)
        XCTAssertEqual(runs.map { $0.map(\.time) }, [[d(9), d(9, 5), d(9, 10)],
                                                  [d(9, 20), d(9, 25), d(9, 35), d(9, 40)],
                                                  [d(10), d(10, 5), d(10, 10)]])
        let p = UsageSeries.intensity(reads, days: 1, now: d(11), calendar: cal)
        XCTAssertEqual(p.slots[18].limited, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(p.slots[18].value(for: .intensity)), 0.6, accuracy: 1e-9)
        XCTAssertTrue(p.limitedHours.isEmpty)
    }

    func testAverageBandsKeepHolesAndDoNotExpandIsolatedLimitedReadings() {
        let r = d(13)
        var missing = s(d(9, 10), 100, r); missing.reading.short = nil
        let reads = [s(d(9), 100, r), s(d(9, 6), 100, r), missing, s(d(9, 15), 100, r),
                     s(d(9, 30), 100, r), s(d(9, 45), 100, r), s(d(11), 100, r)]
        let p = UsageSeries.intensity(reads, days: 7, now: d(12), calendar: cal)
        XCTAssertEqual(p.limitedHours, [9.0..<9.1, 9.25..<9.75])
        XCTAssertTrue(p.slots[22].hadLimitedReading)
        XCTAssertTrue(p.observedRuns.isEmpty)
        XCTAssertTrue(UsageSeries.dayRateRuns(UsageSeries.dayRates(reads, day: d(9), calendar: cal, now: d(12))).isEmpty)
    }

    func testPartialDaysLimitedShowFractionNotFullSlotHatch() throws {
        let r = d(13), next = d(13, day: 24)
        let reads = [s(d(9), 100, r), s(d(9, 20), 100, r),
                     s(d(9, day: 24), 20, next), s(d(9, 10, day: 24), 30, next)]
        let p = UsageSeries.intensity(reads, days: 7, now: d(10, day: 24), calendar: cal)
        let slot = p.slots[18]
        XCTAssertEqual(slot.observed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(slot.limited, 2.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(slot.value(for: .intensity)), 0.6, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(slot.value(for: .used)), 220.0 / 3, accuracy: 1e-9)
        XCTAssertTrue(p.limitedHours.isEmpty)
    }

    func testIntensityMarksLimitedTime() {
        let r = d(15)
        let full = [s(d(12), 60, r), s(d(12, 10), 100, r), s(d(12, 20), 100, r), s(d(12, 30), 100, r)]
        let slots = UsageSeries.dayIntensity(full, day: d(12), calendar: cal, now: d(13))
        XCTAssertEqual(slots.first { $0.start == d(12) }?.limited, true, "2 of 3 intervals at 100 %: demand unknown")
    }
}
