import XCTest
@testable import QWSCodex
import QWSCore

final class CodexAdapterTests: XCTestCase {
    func testActivityUsesCompletionTimeWhenDurationIsMissing() throws {
        let turn: [String: Any] = ["startedAt": 1_800_000_000, "completedAt": 1_800_000_600]
        XCTAssertEqual(ThreadParsing.activityInterval(turn)?.duration, 600)
        XCTAssertEqual(ThreadParsing.activityInterval(turn.merging(["durationMs": 90_000]) { _, new in new })?.duration, 90)
        XCTAssertEqual(ThreadParsing.activityInterval(turn.merging(["durationMs": 0]) { _, new in new })?.duration, 600)
        XCTAssertEqual(ThreadParsing.activityInterval(["startedAt": 1_800_000_000])?.duration, 0)
        XCTAssertEqual(ThreadParsing.activityInterval(["startedAt": 1_800_000_000, "completedAt": 1_800_100_000])?.duration, 10 * 3600)
        XCTAssertNil(ThreadParsing.activityInterval(["completedAt": 1_800_000_600]))
    }

    func testAllowListExcludesAnythingThatSpendsOrWrites() {
        let forbidden = ["account/rateLimitResetCredit/consume", "account/login/start", "account/logout", "thread/start",
                         "thread/resume", "thread/read", "thread/items/list", "thread/inject_items", "turn/start", "turn/steer",
                         "config/value/write", "config/batchWrite", "modelProvider/config/write",
                         "account/sendAddCreditsNudgeEmail"]
        for m in forbidden { XCTAssertFalse(AppServerClient.allowedMethods.contains(m), m) }
        XCTAssertEqual(AppServerClient.allowedMethods, ["initialize", "account/read", "account/rateLimits/read",
                                                        "thread/list", "thread/turns/list"])
    }

    func testDisallowedMethodIsRejectedBeforeSending() throws {
        let client = try AppServerClient(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [])
        defer { client.close() }
        XCTAssertThrowsError(try client.request("account/rateLimitResetCredit/consume")) { error in
            XCTAssertEqual(error as? AppServerError, .methodNotAllowed("account/rateLimitResetCredit/consume"))
        }
        XCTAssertThrowsError(try client.notify("thread/start"))
    }

    func testParsesMeasuredRateLimitShape() {
        let result: [String: Any] = [
            "accountId": "acct-raw-id",
            "ordinaryUsageAllowed": true,
            "rateLimitResetCredits": ["availableCount": 1, "credits": NSNull()],
            "rateLimits": ["limitId": "codex", "planType": "plus",
                           "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813],
                           "secondary": ["usedPercent": 14, "windowDurationMins": 10_080, "resetsAt": 1_797_849_569],
                           "rateLimitReachedType": NSNull()],
            "rateLimitsByLimitId": ["codex": ["limitId": "codex", "planType": "plus",
                                              "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813],
                                              "secondary": ["usedPercent": 14, "windowDurationMins": 10_080, "resetsAt": 1_797_849_569],
                                              "rateLimitReachedType": NSNull()]],
        ]
        let account: [String: Any] = ["account": ["type": "chatgpt", "planType": "plus", "email": "someone@example.com"],
                                      "requiresOpenaiAuth": true]
        let r = CodexParsing.reading(rateLimits: result, account: account, readAt: Date(timeIntervalSince1970: 1_797_275_813), salt: "s")
        XCTAssertEqual(r.short?.windowMinutes, 300)
        XCTAssertEqual(r.weekly?.usedPercent, 14)
        XCTAssertEqual(r.ordinaryUsageAllowed, true)
        XCTAssertFalse(r.limitReached)
        XCTAssertEqual(r.planType, "plus")
        XCTAssertEqual(r.accountType, "chatgpt")
        XCTAssertNotNil(r.accountTag)
        XCTAssertNotEqual(r.accountTag, "acct-raw-id")
        XCTAssertNotEqual(CodexParsing.tag("acct-raw-id", salt: "other"), r.accountTag, "tag depends on the local salt")
        let encoded = String(decoding: try! JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(encoded.contains("example.com"))
        XCTAssertFalse(encoded.contains("acct-raw-id"))
        XCTAssertEqual(WindowClassifier.classify(latest: r).phase, .unanchored)
        let summary = CodexParsing.account(account)
        XCTAssertEqual(summary.type, "chatgpt")
    }

    func testInvalidWindowNumbersNeverBecomeAnActionableReading() {
        func window(_ used: Any, minutes: Any = 300, reset: Any = 1_800_000_000) -> WindowReading? {
            CodexParsing.window(["usedPercent": used, "windowDurationMins": minutes, "resetsAt": reset])
        }
        XCTAssertNil(window(true)) // JSON booleans bridge through NSNumber on both platforms.
        XCTAssertNil(window(false))
        XCTAssertEqual(window(0)?.usedPercent, 0)
        XCTAssertEqual(window(1)?.usedPercent, 1)
        for invalid in ["NaN", "Infinity", "-1", "101", "1e300"] { XCTAssertNil(window(invalid), invalid) }
        for invalid in ["NaN", "Infinity", "0", "-1", "1.5", "1e300"] {
            XCTAssertNil(window(1, minutes: invalid)?.windowMinutes, invalid)
        }
        for invalid in ["NaN", "-1", "1e300"] { XCTAssertNil(window(1, reset: invalid)?.resetsAt, invalid) }
        XCTAssertEqual(window("12.5", minutes: "300")?.windowMinutes, 300)
        XCTAssertEqual(window("12.5")?.usedPercent, 12.5)
    }

    /// v2 P0: when the multi-pool map exists but has no `codex` bucket, the legacy single-bucket field is NOT a
    /// fallback — even if it is labelled `codex` (it was observed labelled `other`). The legacy shape without a
    /// pool map is still accepted; its own `limitId` names the pool.
    func testOtherPoolIsNotMistakenForCodex() {
        let otherBucket: [String: Any] = ["limitId": "other", "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813],
                                          "secondary": ["usedPercent": 1, "windowDurationMins": 10_080, "resetsAt": 1_797_849_569]]
        let result: [String: Any] = ["accountId": "a", "ordinaryUsageAllowed": true,
                                     "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813]],
                                     "rateLimitsByLimitId": ["other": otherBucket]]
        let r = CodexParsing.reading(rateLimits: result, account: ["account": ["type": "chatgpt"]], readAt: Date(), salt: "s")
        XCTAssertEqual(r.pool, "other")
        XCTAssertEqual(r.short?.windowMinutes, 300, "these are the other pool's windows, not the codex ones")
        XCTAssertEqual(WindowClassifier.classify(latest: r).phase, .unknown, "the legacy codex field must not be used")
        XCTAssertEqual(WindowClassifier.classify(latest: r).evidence, "unknown.other_pool")

        // Legacy single-bucket shape with an explicit other limitId.
        let legacy: [String: Any] = ["accountId": "a", "ordinaryUsageAllowed": true,
                                     "rateLimits": ["limitId": "other", "primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813]]]
        let l = CodexParsing.reading(rateLimits: legacy, account: nil, readAt: Date(), salt: "s")
        XCTAssertEqual(l.pool, "other")
        XCTAssertEqual(WindowClassifier.classify(latest: l).phase, .unknown)

        // Legacy shape without any limitId: the pre-pool protocol, still the codex pool.
        let old: [String: Any] = ["accountId": "a", "ordinaryUsageAllowed": true,
                                  "rateLimits": ["primary": ["usedPercent": 0, "windowDurationMins": 300, "resetsAt": 1_797_293_813]]]
        let o = CodexParsing.reading(rateLimits: old, account: nil, readAt: Date(), salt: "s")
        XCTAssertEqual(o.pool, "codex")
        XCTAssertNotNil(o.short)
    }

    /// CI guard: with QWS_REQUIRE_FAKE=1 a real Codex is never discovered, even when installed.
    func testRequireFakeNeverFallsBackToRealCodex() {
        let none = CodexRuntimeLocator.candidates(configured: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                                  environment: ["QWS_REQUIRE_FAKE": "1", "PATH": "/usr/bin:/bin:/opt/homebrew/bin"],
                                                  home: NSHomeDirectory())
        XCTAssertTrue(none.isEmpty, "no fake given → nothing at all")
        let fake = CodexRuntimeLocator.candidates(configured: nil, environment: ["QWS_REQUIRE_FAKE": "1", "QWS_CODEX": "/bin/sh"],
                                                  home: NSHomeDirectory())
        XCTAssertEqual(fake.map(\.path), ["/bin/sh"])
    }

    func testRouteReportDetectsThirdPartyProviderWithoutSecrets() {
        let toml = """
        model = "gpt-x"
        model_provider = "aihubmix"

        [model_providers.aihubmix]
        name = "AIHubMix"
        base_url = "https://aihubmix.com/v1"
        experimental_bearer_token = "sk-secret-should-never-appear"
        """
        let r = CodexEnvironment.routeReport(configText: toml, environment: ["OPENAI_API_KEY": "sk-x"])
        XCTAssertEqual(r.configuredProvider, "aihubmix")
        XCTAssertEqual(r.providerBaseHost, "aihubmix.com")
        XCTAssertEqual(r.routingEnvVars, ["OPENAI_API_KEY"])
        XCTAssertFalse(r.looksLikeOfficialRoute)
        let encoded = String(decoding: try! JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(encoded.contains("sk-"))
    }

    func testRouteReportDefaultIsOfficial() {
        let toml = """
        model = "gpt-6.3-astra"
        [features]
        something = true
        [mcp_servers.x]
        base_url = "http://localhost:1"
        """
        let r = CodexEnvironment.routeReport(configText: toml, environment: [:])
        XCTAssertNil(r.configuredProvider)
        XCTAssertTrue(r.looksLikeOfficialRoute)
    }

    /// Shapes follow the read-only probe of 2026-12-22 (codex-cli 0.179.0): a desktop thread whose last turn
    /// failed with `usageLimitExceeded`, returned with `itemsView: notLoaded` (no items).
    func testThreadSummaryDetectsUsageLimitInterruption() {
        let thread: [String: Any] = ["id": "t-1", "name": NSNull(), "preview": "重构 auth 模块\n第二行不显示",
                                     "modelProvider": "openai", "updatedAt": 1_797_871_440, "status": ["type": "notLoaded"]]
        let turn: [String: Any] = ["id": "turn-9", "status": "failed", "items": [], "completedAt": 1_797_871_440,
                                   "error": ["message": "You've hit your usage limit.", "codexErrorInfo": "usageLimitExceeded"]]
        let s = ThreadParsing.summary(thread: thread, lastTurn: turn)!
        XCTAssertTrue(s.interruptedByUsageLimit)
        XCTAssertEqual(s.lastTurnError, "usageLimitExceeded")
        XCTAssertNil(s.title, "the preview (first message) is never used as a title")
        XCTAssertEqual(s.provider, "openai")
        XCTAssertEqual(s.lastTurnAt, Date(timeIntervalSince1970: 1_797_871_440))

        let ok = ThreadParsing.summary(thread: thread, lastTurn: ["status": "completed", "error": NSNull()])!
        XCTAssertFalse(ok.interruptedByUsageLimit)
        XCTAssertNil(ok.lastTurnError)
        let rate = ThreadParsing.summary(thread: thread, lastTurn: ["status": "failed",
                                                                    "error": ["message": "x", "codexErrorInfo": "rateLimitExceeded"]])!
        XCTAssertFalse(rate.interruptedByUsageLimit, "a short-term rate limit is not the usage quota")
        let http = ThreadParsing.summary(thread: thread, lastTurn: ["status": "failed",
                                                                    "error": ["message": "x", "codexErrorInfo": ["httpConnectionFailed": ["httpStatusCode": 502]]]])!
        XCTAssertEqual(http.lastTurnError, "httpConnectionFailed")
        let running = ThreadParsing.summary(thread: ["id": "t-2", "name": String(repeating: "长", count: 60)], lastTurn: ["status": "inProgress"])!
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.title?.count, 41, "titles are truncated for display")
        XCTAssertNil(ThreadParsing.summary(thread: ["name": "no id"], lastTurn: nil))
    }
}

/// Review 12-26: status, forecast and decision must agree (offline snapshot from stored readings).
final class StatusConsistencyTests: XCTestCase {
    func makeStore(weeklyUsed: Double, resetsInSeconds: TimeInterval, automation: Bool, readAgo: TimeInterval = 30) throws -> ConfigStore {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-status-\(UUID().uuidString)"))
        try store.update(by: "t") {
            $0.upsertProfile(RefreshProfile(name: "x", workBlocks: [FocusBlock(parsing: "09:00-13:00")!],
                                            refreshTimes: [LocalTime(11), LocalTime(16), LocalTime(21)]), activate: true)
            $0.strategy = StrategySelection(id: "targets")
            $0.automation.backgroundRequests = automation
            $0.automation.ruleVersion = AutomationConsent.currentRuleVersion
        }
        let readAt = Date().addingTimeInterval(-readAgo)
        let reading = QuotaReading(readAt: readAt,
                                   short: WindowReading(usedPercent: 10, windowMinutes: 300, resetsAt: readAt.addingTimeInterval(resetsInSeconds)),
                                   weekly: WindowReading(usedPercent: weeklyUsed, windowMinutes: 10_080, resetsAt: readAt.addingTimeInterval(86_400)),
                                   ordinaryUsageAllowed: true, planType: "plus", accountType: "chatgpt", accountTag: "a")
        _ = try store.updateState { $0.record(reading) }
        return store
    }

    func testNoAppForecastWhenWeeklyIsLowOrAutomationOff() throws {
        for (weekly, automation) in [(98.0, true), (10.0, false)] {
            let store = try makeStore(weeklyUsed: weekly, resetsInSeconds: 3600, automation: automation)
            let s = try StatusService.snapshot(store: store, live: false, clientVersion: "t")
            XCTAssertFalse(s.forecast.contains { $0.kind == .appAnchor }, "weekly \(weekly) automation \(automation)")
        }
        let ok = try StatusService.snapshot(store: try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true),
                                            live: false, clientVersion: "t")
        XCTAssertTrue(ok.forecast.contains { $0.kind == .appAnchor })
    }

    func testCachedWindowPastItsRefreshIsNotShownAsRunning() throws {
        let store = try makeStore(weeklyUsed: 10, resetsInSeconds: 600, automation: true, readAgo: 3600)
        let s = try StatusService.snapshot(store: store, live: false, clientVersion: "t")
        XCTAssertNotEqual(s.window.phase, .active)
        XCTAssertFalse(s.window.confirmed)
    }

    /// v2: one shared verdict. A reading missing any piece of evidence (weekly, usage permission, account id,
    /// account type) blocks sending, and no app forecast is drawn — same answer for overview, menu, CLI and executor.
    func testMissingEvidenceBlocksSendingAndForecast() throws {
        func snapshot(_ mutate: (inout QuotaReading) -> Void) throws -> StatusSnapshot {
            let store = try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true)
            var st = store.loadState()
            mutate(&st.recentReadings[st.recentReadings.count - 1])
            _ = try store.updateState { $0.recentReadings = st.recentReadings }
            return try StatusService.snapshot(store: store, live: false, clientVersion: "t")
        }
        let cases: [(String, (inout QuotaReading) -> Void, String)] = [
            ("no weekly", { $0.weekly = nil }, "engine.weekly_invalid"),
            ("no usage permission", { $0.ordinaryUsageAllowed = nil }, "engine.usage_not_allowed"),
            ("no account id", { $0.accountTag = nil }, "engine.no_account_id"),
            ("240-minute window", { $0.short?.windowMinutes = 240 }, "engine.no_short_window"),
            ("limit reached while floating", { $0.limitReached = true; $0.short?.usedPercent = 0; $0.short?.resetsAt = $0.readAt.addingTimeInterval(18_030) }, "engine.window_state"),
        ]
        for (label, mutate, code) in cases {
            let s = try snapshot(mutate)
            XCTAssertFalse(s.executability.canSend, label)
            XCTAssertEqual(s.executability.block?.code, code, label)
            XCTAssertFalse(s.forecast.contains { $0.kind == .appAnchor }, label)
            XCTAssertFalse(s.action.reason.code.hasPrefix("targets."), "\(label): \(s.action.reason.code)")
        }
        let ok = try snapshot { _ in }
        XCTAssertTrue(ok.executability.canSend)
        XCTAssertTrue(ok.forecast.contains { $0.kind == .appAnchor })
    }

    /// Launch scope 12-26: no long-term binding; the legacy field never blocks. A consent from an older version that
    /// promised one account is asked once; a stale reading is "waiting", not "can send".
    func testMachineRuleAndFreshness() throws {
        let store = try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true)
        try store.update(by: "t") { $0.automation.authorizedAccountTag = "someone-else" }
        XCTAssertTrue(try StatusService.snapshot(store: store, live: false, clientVersion: "t").executability.canSend)
        try store.update(by: "t") { $0.automation.ruleVersion = 0 }
        let legacy = try StatusService.snapshot(store: store, live: false, clientVersion: "t")
        XCTAssertEqual(legacy.executability.block?.code, "engine.rule_unconfirmed")
        XCTAssertFalse(legacy.forecast.contains { $0.kind == .appAnchor })

        let stale = try StatusService.snapshot(store: try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true, readAgo: 11 * 60),
                                               live: false, clientVersion: "t")
        XCTAssertFalse(stale.executability.canSend, "11 minutes old: eligible, not verified now")
        let veryStale = try StatusService.snapshot(store: try makeStore(weeklyUsed: 10, resetsInSeconds: 7200, automation: true, readAgo: 40 * 60),
                                                   live: false, clientVersion: "t")
        XCTAssertTrue(veryStale.executability.waiting)
        XCTAssertFalse(veryStale.forecast.contains { $0.kind == .appAnchor })
    }

    func testPauseTodayBlocks() throws {
        let store = try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true)
        try store.update(by: "t") { $0.pausedUntil = TemporaryPause(until: Date().addingTimeInterval(3600)) }
        let s = try StatusService.snapshot(store: store, live: false, clientVersion: "t")
        XCTAssertEqual(s.executability.block?.code, "engine.paused_today")
        XCTAssertFalse(s.forecast.contains { $0.kind == .appAnchor })
    }

    /// v2: a strategy without per-target identity never sends in the background; the gate says so.
    func testNonTargetStrategyIsBlockedInBackground() throws {
        let store = try makeStore(weeklyUsed: 10, resetsInSeconds: 3600, automation: true)
        try store.update(by: "t") { $0.strategy = StrategySelection(id: "earliest") }
        let s = try StatusService.snapshot(store: store, live: false, clientVersion: "t")
        XCTAssertEqual(s.executability.block?.code, "engine.strategy_not_allowed")
        XCTAssertFalse(s.forecast.contains { $0.kind == .appAnchor })
    }
}
