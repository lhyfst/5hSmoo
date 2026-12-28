import XCTest
@testable import QWSCore

/// Review 12-26 v2: Simplified Chinese by default, English optional; switching changes text only.
final class L10nTests: XCTestCase {
    override func tearDown() { L10n.current = .zh }

    func testDefaultIsChineseAndEnglishIsOptional() {
        L10n.current = .zh
        XCTAssertEqual(tr("已暂停", "Paused"), "已暂停")
        L10n.current = .en
        XCTAssertEqual(tr("已暂停", "Paused"), "Paused")
        XCTAssertEqual(L10n.resolve(stored: nil), ProcessInfo.processInfo.environment["QWS_LANG"]?.hasPrefix("en") == true ? .en : .zh)
    }

    /// Reason codes and check ids are the stable interface; only messages change with the language.
    func testCodesDoNotChangeWithLanguage() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let r = QuotaReading(readAt: now, short: WindowReading(usedPercent: 0, windowMinutes: 240, resetsAt: now.addingTimeInterval(14_400)),
                             weekly: nil, ordinaryUsageAllowed: nil, accountType: "chatgpt", accountTag: "a")
        L10n.current = .zh
        let zh = QuotaEvidence.checks(reading: r, accountType: "chatgpt", now: now, minWeeklyRemaining: 5)
        L10n.current = .en
        let en = QuotaEvidence.checks(reading: r, accountType: "chatgpt", now: now, minWeeklyRemaining: 5)
        XCTAssertEqual(zh.map(\.id), en.map(\.id))
        XCTAssertEqual(zh.map(\.ok), en.map(\.ok))
        XCTAssertNotEqual(zh.map(\.message), en.map(\.message))
        XCTAssertTrue(en.allSatisfy { $0.message.range(of: "\\p{Han}", options: .regularExpression) == nil }, "\(en.map(\.message))")
    }

    func testLedgerRepairHintsNameTheShippedCommandInBothLanguages() throws {
        var config = AppConfig()
        config.automation = AutomationConsent(backgroundRequests: true, ruleVersion: AutomationConsent.currentRuleVersion)
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var input = NoticeInput(now: now, notificationsEnabled: true, automationOn: true, reading: nil, readFailed: false)
        input.ledgerCorrupt = true

        for lang in [Lang.zh, .en] {
            L10n.current = lang
            let reason = try XCTUnwrap(SendGate.ruleBlock(config: config, now: now, ledgerCorrupt: true))
            var memory = NoticeMemory()
            let notice = try XCTUnwrap(NoticePolicy.evaluate(input, memory: &memory).first { $0.key == "ledger_corrupt" })
            for hint in [reason.message, notice.body, StoreError.corrupt("anchors.json").description] {
                let commands = hint.matches(of: #/[A-Za-z0-9_-]+ repair ledger\b/#).map { String($0.output) }
                XCTAssertEqual(commands, ["smoo repair ledger"], hint)
                XCTAssertEqual(hint.range(of: #"\p{Han}"#, options: .regularExpression) != nil, lang == .zh, hint)
            }
            // The CLI's ledger repair only moves anchors.json, never either of these files.
            for file in ["state.json", "continuations.json"] {
                XCTAssertFalse(StoreError.corrupt(file).description.contains("repair ledger"), file)
            }
        }
    }

    /// Switching the language never touches the plan, the time zone or the consent.
    func testLanguageFieldIsIndependentOfPlan() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("smoo-l10n-\(UUID().uuidString)"))
        try store.update(by: "t") {
            $0.upsertProfile(RefreshProfile(name: "x", workBlocks: [FocusBlock(parsing: "09:00-13:00")!], refreshTimes: [LocalTime(11)]), activate: true)
            $0.plan.timeZoneIdentifier = "Asia/Shanghai"
            $0.automation.backgroundRequests = true
        }
        let before = try store.load()
        try store.update(by: "t") { $0.language = .en }
        let after = try store.load()
        XCTAssertEqual(after.language, .en)
        XCTAssertEqual(after.profiles, before.profiles)
        XCTAssertEqual(after.plan, before.plan)
        XCTAssertEqual(after.automation, before.automation)
    }
}
