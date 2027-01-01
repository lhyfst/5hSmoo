import Foundation
import QWSCore

extension Commands {
    static func openingSummary(_ config: AppConfig) -> String {
        let s = config.opening
        let mode: String
        let scope: String
        if s.mode == .automatic {
            mode = tr("自动开窗", "Automatic")
            scope = s.restricted ? "\(s.start)–\(s.end)" : tr("全天", "All day")
        } else {
            mode = s.missed == .skip ? tr("定时开窗 · 错过跳过", "Scheduled · skip missed openings")
                                      : tr("定时开窗 · 自动延迟", "Scheduled · bounded delay")
            scope = s.everyScheduled ? tr("每次开窗", "Every opening") : tr("指定开窗点", "Marked openings")
        }
        let resume = config.automation.autoContinue ? scope : tr("关", "Off")
        return mode + tr(" · 续跑：\(resume)", " · Continue: \(resume)")
    }

    /// Mode changes are separate from timeline edits: preview never creates or activates a profile.
    static func openingMode(_ name: String, args: inout Args, store: ConfigStore, expect: Int?, apply: Bool, json: Bool) throws {
        let confirm = args.flag("--confirm")
        guard let mode = OpeningMode(rawValue: name), let value = try args.option("--continuation"), ["on", "off"].contains(value),
              apply == confirm, !apply || expect != nil else {
            throw usagePlan(tr("请指定 --mode automatic|scheduled 和 --continuation on|off。应用需 --confirm --expect-revision N。",
                               "Specify --mode automatic|scheduled and --continuation on|off. Apply requires --confirm --expect-revision N."))
        }
        let current = try store.load()
        if let expect, expect != current.revision { throw StoreError.revisionConflict(expected: expect, actual: current.revision) }
        var settings = current.opening
        settings.mode = mode
        var command = "smoo plan apply --mode \(name) --continuation \(value)"
        switch mode {
        case .automatic:
            let hours = try args.option("--hours") ?? "all"
            settings.restricted = hours != "all"
            if settings.restricted {
                let range = hours.components(separatedBy: "-")
                guard range.count == 2, let start = LocalTime(parsing: range[0]), let end = LocalTime(parsing: range[1]),
                      start.hour < 24, end.hour < 24, start != end, hours == "\(start)-\(end)" else {
                    throw usagePlan(tr("续跑时段请用 all 或 22:00-06:00，起止不能相同。", "Use all or 22:00-06:00 with distinct endpoints."))
                }
                settings.start = start; settings.end = end
            }
            command += " --hours \(hours)"
        case .scheduled:
            guard let missed = try args.option("--missed").flatMap(MissedOpening.init(rawValue:)),
                  let scope = try args.option("--resume"), ["marked", "every"].contains(scope) else {
                throw usagePlan(tr("定时开窗需 --missed delay|skip --resume marked|every", "Scheduled mode needs --missed delay|skip --resume marked|every"))
            }
            settings.missed = missed
            settings.everyScheduled = scope == "every"
            command += " --missed \(missed.rawValue) --resume \(scope)"
        }
        try args.ensureEmpty()
        settings.allowDelayedContinuation = value == "on" && mode == .scheduled && settings.missed == .delay
        command += " --expect-revision \(current.revision) --confirm"
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
        var result = current
        if apply {
            result = try store.update(expectRevision: current.revision, by: "cli") {
                $0.applyOpening(settings, continuation: value == "on", at: now)
            }
        } else {
            result.applyOpening(settings, continuation: value == "on", at: now)
        }
        if json {
            Output.json(["revision": result.revision, "opening": Output.encodable(result.opening), "applied": apply,
                         "autoContinueOn": result.automation.autoContinue, "backgroundRequests": result.automation.backgroundRequests,
                         "applyCommand": (apply ? nil : command) as Any])
        } else {
            print(openingSummary(result))
            print(result.automation.openingAccepted && !result.isPaused(at: now) ? tr("后台已启用，保存后按新方式运行。", "Background opening is enabled; the saved mode will run.")
                                                                               : tr("后台未启用或已暂停。", "Background opening is off or paused."))
            if result.automation.autoContinue { print(tr("续跑可能修改原项目并消耗额度。", "Continuation may modify projects and use quota.")) }
            if !apply { print(tr("仅预览。确认后执行：", "Preview only. To confirm: ") + command) }
        }
    }
}
