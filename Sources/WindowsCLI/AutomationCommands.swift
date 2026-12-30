import Foundation
import QWSCore

enum WindowsGrant { case opening, continuation }

func grantSummary(_ config: AppConfig, store: ConfigStore) -> Reply {
    let grants = store.windowsGrants(for: config)
    let on = tr("已开启", "on"), off = tr("已关闭", "off")
    let text = tr("本机自动开窗：", "Automatic opening on this installation: ") + (grants.opening ? on : off)
        + "\n" + tr("本机开窗时续跑：", "Continuation at marked openings: ") + (grants.continuation ? on : off)
        + "\n" + tr("接电时防止自动睡眠：", "Prevent idle sleep on AC power: ") + (config.keepAwakeOnAC ? on : off)
        + "\n" + tr("修订号：", "Revision: ") + String(config.revision)
    return Reply(["revision": config.revision, "openingEnabled": grants.opening,
                  "continuationEnabled": grants.continuation, "keepAwakeOnAC": config.keepAwakeOnAC], text)
}

func settingsCommand(_ args: [String]) throws -> Reply {
    guard args.count >= 2, args[0] == "keep-awake", ["show", "on", "off"].contains(args[1]) else {
        throw CLIError.unexpected
    }
    let expected = try Options(args.dropFirst(2), allowing: ["--expect-revision"]).expectedRevision()
    let store = try makeStore(), config = try store.load()
    try checkRevision(expected, config)
    if args[1] == "show" { return grantSummary(config, store: store) }
    let saved = try store.update(expectRevision: expected ?? config.revision, by: "windows-cli") {
        $0.keepAwakeOnAC = args[1] == "on"
    }
    return grantSummary(saved, store: store)
}

func grantCommand(_ grant: WindowsGrant, _ args: [String]) throws -> Reply {
    guard let action = args.first, ["show", "on", "off"].contains(action) else { throw CLIError.unexpected }
    let expected = try Options(args.dropFirst(), allowing: ["--expect-revision"]).expectedRevision()
    let store = try makeStore(), config = try store.load()
    try checkRevision(expected, config)
    if action == "show" { return grantSummary(config, store: store) }

    // Never create installation state to display or revoke permission. installSalt takes its own lock,
    // so obtain it before the revision-checked configuration transaction, not inside that transaction.
    let on = action == "on"
    let installation = on ? try store.installSalt() : nil
    let saved = try store.update(expectRevision: expected, by: "windows-cli") { c in
        switch grant {
        case .opening:
            c.automation.backgroundRequests = on
            c.automation.windowsOpeningInstallation = installation
            if on {
                c.automation.ruleVersion = AutomationConsent.currentRuleVersion
                if c.strategy == nil { c.strategy = StrategySelection(id: "targets") }
            }
        case .continuation:
            if !on {
                c.automation.autoContinueSince = nil
            } else if !c.automation.autoContinue || c.automation.windowsContinuationInstallation != installation || c.automation.autoContinueSince == nil {
                // Persisted ISO dates have whole-second precision. Never admit a recovery before consent.
                c.automation.autoContinueSince = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
            }
            c.automation.autoContinue = on
            c.automation.windowsContinuationInstallation = installation
        }
    }
    return grantSummary(saved, store: store)
}
