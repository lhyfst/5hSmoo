import Foundation
import QWSCore

enum WindowsGrant { case opening, continuation }

func openingFields(_ o: OpeningSettings) -> Object {
    ["mode": o.mode.rawValue, "configured": o.configured, "missed": o.configured ? o.missed.rawValue : "skip",
     "restricted": o.restricted, "start": o.start.description, "end": o.end.description,
     "everyScheduled": o.everyScheduled, "allowDelayedContinuation": o.allowDelayedContinuation]
}

func openingDescription(_ o: OpeningSettings) -> String {
    if o.mode == .automatic {
        let range = o.restricted ? "\(o.start)–\(o.end)" : tr("全天", "all day")
        return tr("自动开窗（额度恢复时）；续跑时段：", "Automatic opening on quota recovery; continuation hours: ") + range
    }
    let delay = o.configured && o.missed == .delay
    return tr("定时开窗；错过时：", "Scheduled; if missed: ") + (delay ? tr("自动延迟", "delay") : tr("跳过", "skip"))
        + tr("；续跑范围：", "; continuation: ") + (o.everyScheduled ? tr("每次开窗", "every opening") : tr("指定标记点", "marked openings"))
        + (delay && o.allowDelayedContinuation ? tr("（含延迟开窗）", " (including delayed openings)") : "")
}

func recommendsAutomatic(_ config: AppConfig) -> Bool {
    !config.opening.configured && config.activeProfile == nil && config.plan.isEmpty &&
        !config.automation.backgroundRequests && !config.automation.autoContinue
}

func grantSummary(_ config: AppConfig, store: ConfigStore) -> Reply {
    let grants = store.windowsGrants(for: config)
    let on = tr("已开启", "on"), off = tr("已关闭", "off")
    let text = openingDescription(config.opening) + "\n" + tr("本机开窗总开关：", "Opening on this installation: ") + (grants.opening ? on : off)
        + "\n" + tr("本机开窗时续跑：", "Continuation at openings: ") + (grants.continuation ? on : off)
        + "\n" + tr("接电时防止自动睡眠：", "Prevent idle sleep on AC power: ") + (config.keepAwakeOnAC ? on : off)
        + "\n" + tr("修订号：", "Revision: ") + String(config.revision)
    return Reply(["revision": config.revision, "openingEnabled": grants.opening, "opening": openingFields(config.opening),
                  "recommendAutomatic": recommendsAutomatic(config),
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
    let options = try Options(args.dropFirst(), allowing: ["--expect-revision"],
                              flags: action == "on" ? (grant == .opening ? ["--automatic", "--confirm"] : ["--confirm"]) : [])
    let expected = try options.expectedRevision()
    let store = try makeStore(), config = try store.load()
    try checkRevision(expected, config)
    if action == "show" { return grantSummary(config, store: store) }

    // Never create installation state to display or revoke permission. installSalt takes its own lock,
    // so obtain it before the revision-checked configuration transaction, not inside that transaction.
    let on = action == "on"
    let automatic = options["--automatic"] != nil
    guard !automatic || recommendsAutomatic(config) else { throw CLIError.unexpected }
    // A legacy grant command must not silently enable sends outside the original observed schedule.
    let o = config.opening
    if on && (automatic || o.mode == .automatic || (o.configured && (o.missed == .delay || o.everyScheduled))) {
        guard options["--confirm"] != nil, expected != nil else { throw CLIError.confirmOpening }
    }
    let installation = on ? try store.installSalt() : nil
    let saved = try store.update(expectRevision: expected ?? config.revision, by: "windows-cli") { c in
        if automatic {
            var settings = OpeningSettings(); settings.mode = .automatic
            c.applyOpening(settings, continuation: false, at: Date())
            c.automation.windowsContinuationInstallation = nil
        }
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
            if on && o.configured && o.mode == .scheduled && o.missed == .delay && !o.allowDelayedContinuation {
                c.opening.allowDelayedContinuation = true
                c.automation.autoContinueSince = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
            }
            c.automation.autoContinue = on
            c.automation.windowsContinuationInstallation = installation
        }
    }
    return grantSummary(saved, store: store)
}
