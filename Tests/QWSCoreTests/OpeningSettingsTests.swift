import XCTest
@testable import QWSCore

final class OpeningSettingsTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func time(_ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        Date(timeIntervalSince1970: TimeInterval((hour * 60 + minute) * 60 + second))
    }

    private func saved(_ mode: OpeningMode, missed: MissedOpening = .delay) -> AppConfig {
        var config = AppConfig()
        config.automation = AutomationConsent(backgroundRequests: true, ruleVersion: AutomationConsent.currentRuleVersion)
        config.plan.timeZoneIdentifier = "UTC"
        if mode == .scheduled { config.upsertProfile(.standardDay(name: "Example"), activate: true) }
        var options = OpeningSettings()
        options.mode = mode
        options.missed = missed
        config.applyOpening(options, continuation: false, at: time(0))
        return config
    }

    private func input(_ config: AppConfig, at now: Date, target: Date? = nil) -> EngineInput {
        var input = EngineInput(now: now, plan: config.plan, calendar: calendar, strategy: config.effectiveStrategy,
                                paused: config.isPaused(at: now), window: ShortWindowView(phase: .unanchored, confirmed: true,
                                usedPercent: 0, observedAt: now, evidence: "unanchored.floating_reset"))
        input.requiredTarget = target
        return input
    }

    func testAutomaticHasNoTimetableOrImplicitConsent() throws {
        var config = AppConfig()
        var settings = OpeningSettings()
        settings.mode = .automatic
        config.applyOpening(settings, continuation: false, at: time(1))
        XCTAssertTrue(config.plan.isEmpty && config.profiles.isEmpty)
        XCTAssertFalse(config.needsOnboarding)
        XCTAssertFalse(config.automation.autoContinue)
        XCTAssertEqual(SendGate.ruleBlock(config: config, now: time(2), ledgerCorrupt: false)?.code, "engine.automation_off")
        config.automation = AutomationConsent(backgroundRequests: true, ruleVersion: AutomationConsent.currentRuleVersion)
        XCTAssertNil(SendGate.ruleBlock(config: config, now: time(2), ledgerCorrupt: false))
        XCTAssertNotNil(SendGate.ruleBlock(config: config, now: time(2), ledgerCorrupt: true))
        config.strategy = nil
        XCTAssertNil(config.effectiveStrategy)
        XCTAssertEqual(SendGate.ruleBlock(config: config, now: time(2), ledgerCorrupt: false)?.code, "engine.observe_only")
    }

    func testAutomaticCannotStartFromFullPercentageAlone() {
        let config = saved(.automatic)
        var idle = input(config, at: time(9))
        XCTAssertEqual(DecisionEngine.evaluate(idle).reason.code, "automatic.open")
        XCTAssertNil(DecisionEngine.evaluate(idle).reason.target)
        idle.window.confirmed = false
        XCTAssertEqual(DecisionEngine.evaluate(idle).reason.code, "engine.confirm_first")
        idle.window.phase = .active
        idle.window.confirmed = true
        idle.window.resetsAt = time(14)
        XCTAssertEqual(DecisionEngine.evaluate(idle).nextCheck, time(14))
        idle.window.phase = .unanchored
        idle.weeklyUsedPercent = 99
        XCTAssertEqual(DecisionEngine.evaluate(idle).reason.code, "engine.weekly_low")
        idle.weeklyUsedPercent = 10
        idle.requiredTarget = time(14)
        XCTAssertEqual(DecisionEngine.evaluate(idle).reason.code, "automatic.not_applicable")
        idle.requiredTarget = nil
        idle.window.windowMinutes = 240
        XCTAssertEqual(DecisionEngine.evaluate(idle).reason.code, "automatic.not_applicable")
    }

    func testLegacyPlanAndPurpleMarksSurviveModeRoundTrip() throws {
        let legacy = Data(#"{"schemaVersion":1,"strategy":{"id":"targets","parameters":{}},"automation":{"autoContinue":true,"backgroundRequests":true,"ruleVersion":2},"profiles":[{"id":"A","name":"A","refreshTimes":["01:00"],"continueAt":["20:00"]}],"activeProfileID":"A"}"#.utf8)
        var c = try JSONDecoder().decode(AppConfig.self, from: legacy)
        c.syncPlanFromActiveProfile()
        let before = c
        XCTAssertEqual(c.opening.mode, .scheduled)
        XCTAssertFalse(c.opening.configured || c.opening.allowDelayedContinuation || c.opening.everyScheduled)
        XCTAssertEqual(c.effectiveStrategy?.id, "targets")
        var options = c.opening
        options.mode = .automatic
        c.applyOpening(options, continuation: false, at: time(2))
        XCTAssertFalse(c.automation.autoContinue)
        XCTAssertTrue(c.automation.openingAccepted)
        XCTAssertNotEqual(c.dispatchSignature, before.dispatchSignature)
        XCTAssertEqual(c.effectiveStrategy?.id, "automatic")
        options.mode = .scheduled
        options.everyScheduled = true
        c.applyOpening(options, continuation: true, at: time(4))
        XCTAssertEqual(c.automation.autoContinueSince, time(4))
        XCTAssertEqual(c.activeProfileID, before.activeProfileID)
        XCTAssertEqual(c.profiles, before.profiles)
        XCTAssertEqual(c.plan, before.plan)
        XCTAssertEqual(c.activeProfile?.continueAt, [LocalTime(20)])
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(c)), c)
    }

    func testOvernightIsHalfOpenAndUsesLocalWallTime() {
        var c = saved(.automatic)
        var s = c.opening
        s.restricted = true
        c.applyOpening(s, continuation: true, at: time(0))
        let allowed = { (d: Date) in c.opening.allowsAutomaticContinuation(at: d, calendar: self.calendar) }
        XCTAssertFalse(allowed(time(21, 59, 59)))
        XCTAssertTrue(allowed(time(22)))
        XCTAssertTrue(allowed(time(24)))
        XCTAssertTrue(allowed(time(29, 59, 59)))
        XCTAssertFalse(allowed(time(30)))
        var local = calendar
        local.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        XCTAssertTrue(c.opening.allowsAutomaticContinuation(at: time(14), calendar: local))
        s.start = LocalTime(9); s.end = LocalTime(17)
        c.applyOpening(s, continuation: true, at: time(1))
        XCTAssertTrue(allowed(time(9)))
        XCTAssertFalse(allowed(time(17)))
        XCTAssertEqual(c.automation.autoContinueSince, time(1))
        c.applyOpening(s, continuation: true, at: time(2))
        XCTAssertEqual(c.automation.autoContinueSince, time(1))
        s.restricted = false
        c.applyOpening(s, continuation: true, at: time(3))
        XCTAssertEqual(c.automation.autoContinueSince, time(3))
        XCTAssertTrue(allowed(time(20)))
    }

    func testInvalidRangeOrMissingModeNeverFallsBackToAllDay() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let saved = try store.update(by: "test") { $0 = self.saved(.automatic) }
        for end in [LocalTime(22), LocalTime(24)] {
            var bad = saved.opening
            bad.restricted = true; bad.end = end
            XCTAssertFalse(bad.allowsAutomaticContinuation(at: time(23), calendar: calendar))
            XCTAssertThrowsError(try store.update(by: "test") { $0.applyOpening(bad, continuation: true, at: self.time(0)) })
            XCTAssertEqual(try store.load(), saved)
            var disabled = saved
            disabled.applyOpening(bad, continuation: false, at: time(1))
            XCTAssertTrue(disabled.opening.validRange)
            XCTAssertFalse(disabled.automation.autoContinue)
            bad.mode = .scheduled
            disabled.applyOpening(bad, continuation: true, at: time(2))
            XCTAssertTrue(disabled.opening.issues.isEmpty)
            XCTAssertFalse(disabled.opening.allowsAutomaticContinuation(at: time(23)))
        }
        XCTAssertThrowsError(try JSONDecoder().decode(AppConfig.self, from: Data(#"{"schemaVersion":2}"#.utf8)))
    }

    func testSkipRequiresObservedOccurrenceEvenSecondsAfterOpening() {
        let c = saved(.scheduled, missed: .skip)
        XCTAssertEqual(DecisionEngine.evaluate(input(c, at: time(4, 59, 58))).plannedAnchor, time(5))
        var woke = input(c, at: time(5, 0, 1))
        woke.justWoke = true
        XCTAssertEqual(DecisionEngine.evaluate(woke).plannedAnchor, time(10))
        let verified = input(c, at: time(5, 0, 31), target: time(10))
        XCTAssertEqual(DecisionEngine.evaluate(verified).reason.code, "targets.anchor_on_time")
        XCTAssertEqual(DecisionEngine.evaluate(input(c, at: time(5, 3), target: time(10))).reason.code, "targets.anchor_on_time")
        XCTAssertNil(DecisionEngine.evaluate(input(c, at: time(5, 3, 1), target: time(10))).reason.target)
        var handled = verified
        handled.handledTargets = [time(10)]
        XCTAssertNil(DecisionEngine.evaluate(handled).reason.target)
        let plan = RefreshProfile.standardDay(name: "Forecast").with(workBlocks: []).plan(timeZoneIdentifier: "UTC")
        let forecast = Forecaster.forecast(plan: plan, strategy: c.effectiveStrategy, window: woke.window, now: woke.now)
        XCTAssertEqual(forecast.first(where: { $0.kind == .appAnchor })?.time, time(10))
    }

    func testDelayHasAHardCutoffEvenAfterWaking() {
        let c = saved(.scheduled)
        XCTAssertEqual(DecisionEngine.evaluate(input(c, at: time(4, 59, 59))).plannedAnchor, time(5))
        XCTAssertEqual(DecisionEngine.evaluate(input(c, at: time(6, 2))).reason.code, "targets.anchor_late_within_block")
        // 08–12 leaves 15% at the end: 11:24 refresh, i.e. 06:24 opening.
        XCTAssertEqual(DecisionEngine.evaluate(input(c, at: time(6, 24))).reason.target, time(10))
        var late = input(c, at: time(6, 24, 1))
        late.justWoke = true
        late.wakeSleep = SleepWindow(start: time(3), end: late.now)
        XCTAssertEqual(DecisionEngine.evaluate(late).plannedAnchor, time(10))
    }
}
