import Foundation
import QWSCodex
import QWSCore

enum Commands {
    // MARK: status

    static func status(_ args: inout Args, json: Bool) throws {
        let confirm = args.flag("--confirm")
        let offline = args.flag("--offline")
        try args.ensureEmpty()
        let snap = try StatusService.snapshot(store: ConfigStore(), live: !offline, confirm: confirm, clientVersion: smooVersion)
        let (config, now, source, account, latest, readError) = (snap.config, snap.now, snap.source, snap.account, snap.reading, snap.readError)
        let (view, action, route, today, forecast) = (snap.window, snap.action, snap.route, snap.today, snap.forecast)
        let calendar = config.plan.calendar()
        let weeklyReset = latest?.weeklyResetEvidence ?? .unknown
        let resetKind: String, resetAt: Date?, resetText: String
        switch weeklyReset {
        case .fixed(let date):
            (resetKind, resetAt) = ("fixed", date)
            resetText = tr("读数预计 \(Fmt.time(date, calendar: calendar)) 重置", "reading estimates a reset at \(Fmt.time(date, calendar: calendar))")
        case .floating:
            (resetKind, resetAt) = ("floating", nil)
            resetText = tr("重置时间浮动，尚无固定时刻", "reset estimate is moving; no fixed time yet")
        case .unknown:
            (resetKind, resetAt) = ("unknown", nil)
            resetText = tr("重置时间未知", "reset time unknown")
        }

        if json {
            var actionObj: [String: Any] = ["reason": ["code": action.reason.code, "message": action.reason.message]]
            switch action {
            case .anchorNow: actionObj["kind"] = "anchorNow"
            case .wait(let until, let planned, _):
                actionObj["kind"] = "wait"
                actionObj["until"] = until as Any
                actionObj["plannedAnchor"] = planned as Any
            }
            Output.json([
                "schema": 1,
                "source": source,
                "readError": readError as Any,
                "account": account.map { Output.encodable($0) } as Any,
                "reading": latest.map { Output.encodable($0) } as Any,
                "shortWindow": Output.encodable(view),
                "weeklyReset": ["kind": resetKind, "resetsAt": resetAt as Any] as [String: Any],
                "route": Output.encodable(route),
                "officialRoute": route.looksLikeOfficialRoute,
                "plan": ["revision": config.revision, "today": today.map { ["start": $0.start, "end": $0.end] }],
                "strategy": config.strategy.map { Output.encodable($0) } as Any,
                "opening": Output.encodable(config.opening),
                "paused": config.paused,
                "next": actionObj,
                "forecast": forecast.map { ["time": $0.time, "kind": $0.kind.rawValue, "estimated": true] },
                "automation": ["backgroundRequests": config.automation.backgroundRequests,
                               "canSend": snap.executability.canSend,
                               "blockedReason": snap.executability.block.map { ["code": $0.code, "message": $0.message] } as Any,
                               "waiting": snap.executability.waiting] as [String: Any],
                "lastAnchor": snap.lastAnchor.map { Output.encodable($0) } as Any,
            ])
            return
        }

        var lines: [String] = []
        if let account {
            let type = account.type == "chatgpt" ? tr("ChatGPT 登录", "ChatGPT login") : (account.type == "apiKey" ? tr("API Key 登录", "API key login") : (account.type ?? tr("未知登录", "unknown login")))
            lines.append("Codex" + tr("：", ": ") + "\(type) · \(account.planType ?? latest?.planType ?? tr("未知套餐", "unknown plan"))" + tr("（\(source == "live" ? "实时读取" : "缓存") \(latest.map { Fmt.time($0.readAt, calendar: calendar) } ?? "")）", " (\(source == "live" ? "live" : "cached") \(latest.map { Fmt.time($0.readAt, calendar: calendar) } ?? ""))"))
        } else if let latest {
            lines.append(tr("Codex：缓存读数 ", "Codex: cached reading ") + Fmt.time(latest.readAt, calendar: calendar))
        }
        if let readError { lines.append(tr("读取失败：", "Read failed: ") + readError) }
        lines.append(tr("5 小时窗：", "5-hour window: ") + phaseText(view, calendar: calendar))
        if let weekly = latest?.weekly {
            lines.append(tr("周额度：已用 \(Fmt.pct(weekly.usedPercent))", "Weekly quota: \(Fmt.pct(weekly.usedPercent)) used") + " · " + resetText)
        }
        if route.looksLikeOfficialRoute {
            lines.append(tr("请求线路：官方默认（openai）", "Route: official default (openai)"))
        } else {
            lines.append(tr("请求线路：⚠︎ 配置了 ", "Route: ⚠︎ configured ") + "\(route.configuredProvider ?? route.configuredProfile ?? tr("自定义线路", "a custom route"))\(route.providerBaseHost.map { " (\($0))" } ?? "")" + tr("，请求可能不走订阅额度", "; requests may not use the subscription quota"))
        }
        lines.append(tr("今天：", "Today: ") + (today.isEmpty ? tr("无专注段", "no work time") : today.map { "\(Fmt.time($0.start, calendar: calendar))-\(Fmt.time($0.end, calendar: calendar))" }.joined(separator: tr("、", ", "))))
        if config.opening.configured {
            lines.append(openingSummary(config))
        } else if let sel = config.strategy {
            let name = StrategyNames.name(sel.id)
            lines.append(tr("策略：", "Strategy: ") + "\(name) (\(sel.id))" + (config.paused ? tr(" · 已暂停", " · paused") : ""))
        } else {
            lines.append(tr("策略：未选择（只观察，不发请求）", "Strategy: none (observe only, nothing sent)") + (config.paused ? tr(" · 已暂停", " · paused") : ""))
        }
        lines.append(tr("下一步：", "Next: ") + action.reason.message)
        if !forecast.isEmpty {
            let text = forecast.prefix(8).map { e -> String in
                let t = Fmt.time(e.time, calendar: calendar, now: now)
                switch e.kind {
                case .appAnchor: return tr("\(t) 软件开窗", "\(t) app opens")
                case .userAnchor: return tr("\(t) 你开窗", "\(t) you open")
                case .refresh: return tr("\(t) 刷新", "\(t) refresh")
                }
            }.joined(separator: " → ")
            lines.append(tr("预计（假设专注段一开始就用 Codex、Mac 醒着）：", "Forecast (assuming you use Codex from the start of each work block and the Mac is awake): ") + text)
        }
        if let est = UsageCalibration.estimate(readings: snap.recentReadings) {
            let suggested = UsageCalibration.suggestedHeavyHours(est)
            lines.append("实测消耗：约 \(Fmt.num(est.percentPerHour, 0))%/小时（\(Fmt.num(est.spanMinutes, 0)) 分钟内 \(est.samples) 次读数）→ 一窗约够 \(Fmt.num(est.hoursPerFullWindow, 1)) 小时"
                         + (suggested.map { "；lookahead 的 heavyHours 可用 \(Fmt.num($0, 1))" } ?? ""))
        }
        if let sleep = snap.lastSleep, let end = sleep.end {
            lines.append("上次系统睡眠：\(Fmt.time(sleep.start, calendar: calendar, now: now))–\(Fmt.time(end, calendar: calendar, now: now))"
                         + "（\(Fmt.num(sleep.duration(until: now) / 3600, 1)) 小时；睡眠期间无法开窗）")
        }
        if let miss = snap.missedAnchors.last {
            lines.append(tr("上次错过：计划 \(Fmt.time(miss.plannedAt, calendar: calendar, now: now)) 开窗，那时系统在睡眠；醒来后按当时状态重排，没有补发", "Last missed: the \(Fmt.time(miss.plannedAt, calendar: calendar, now: now)) opening was during sleep; re-planned on wake, not sent late"))
        }
        if let last = snap.lastAnchor {
            var line = tr("上次软件开窗：", "Last app opening: ") + AnchorText.statusText(last, calendar: calendar)
            if let target = last.targetAt, let actual = last.resetsAt, abs(actual.timeIntervalSince(target)) >= 600 {
                let mins = Int((actual.timeIntervalSince(target) / 60).rounded())
                line += "（目标 \(Fmt.time(target, calendar: calendar, now: now)) · 实际 \(Fmt.time(actual, calendar: calendar, now: now)) · \(mins > 0 ? "晚" : "早") \(abs(mins)) 分钟"
                    + (last.reasonCode == "targets.anchor_late_within_block" ? "，理想开窗时上一窗口仍在进行" : "") + "）"
            }
            lines.append(line)
        }
        if config.automation.backgroundRequests {
            if let block = snap.executability.block {
                lines.append(tr("自动开窗：已开启，但当前不会发送——", "Automatic opening: on, but nothing will be sent now — ") + block.message)
            } else if snap.executability.waiting {
                lines.append(tr("自动开窗：已开启，但暂时无法确认窗口状态（\(view.evidence)），等待重新读取", "Automatic opening: on, but the window state cannot be confirmed yet (\(view.evidence)); waiting for the next read"))
            } else {
                lines.append(tr("自动开窗：已开启（到点且确认空闲时按方案开窗；标记时点可用获准的原对话开窗）", "Automatic opening: on (opens when due and confirmed idle; marked openings may use authorized conversations)"))
            }
        } else {
            lines.append(tr("自动开窗：未开启，后台不开窗也不续跑（开启：smoo automation on）", "Automatic opening: off; no background opening or continuation (turn on: smoo automation on)"))
        }
        print(lines.joined(separator: "\n"))
    }

    // MARK: doctor

    static func doctor(_ args: inout Args, json: Bool) throws {
        // `--redact`: an issue-safe summary — versions, reason codes and the plan's shape only; no paths,
        // profile names, account ids or conversation titles (review 12-26 v2).
        let redact = args.flag("--redact")
        let withSchedule = args.flag("--with-schedule")
        try args.ensureEmpty()
        if redact { return try doctorRedacted(json: json, withSchedule: withSchedule) }
        struct Check { var id: String; var status: String; var summary: String }
        var checks: [Check] = []
        let store = ConfigStore()
        checks.append(Check(id: "system", status: "info", summary: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"))

        let config = try? store.load()
        let runtimes = CodexRuntimeLocator.discover(configured: config?.codexPath)
        if runtimes.isEmpty {
            checks.append(Check(id: "runtime", status: "fail", summary: "未找到 Codex。请安装官方 Codex 桌面版或 CLI 后重试（本程序不会自动安装）"))
        } else {
            for (i, rt) in runtimes.enumerated() {
                let where_ = rt.source == .desktopApp ? "桌面版内置（\(rt.appBundle ?? "")）" : rt.source.rawValue
                checks.append(Check(id: "runtime", status: i == 0 ? "ok" : "info",
                                    summary: "\(i == 0 ? "使用" : "备选") \(rt.version ?? "版本未知") · \(where_) · \(rt.path)"))
            }
        }
        if let rt = runtimes.first {
            let login = CodexEnvironment.loginStatus(runtime: rt)
            let isChatGPT = login.summary.localizedCaseInsensitiveContains("chatgpt")
            checks.append(Check(id: "login", status: login.ok ? (isChatGPT ? "ok" : "warn") : "fail",
                                summary: login.ok ? (isChatGPT ? "\(login.summary)（订阅登录）" : "\(login.summary)：不是 ChatGPT 订阅登录，5 小时窗不适用") : "未登录：请在 Codex 中用 ChatGPT 账号登录一次"))
        }
        let route = CodexEnvironment.routeReport()
        if route.looksLikeOfficialRoute {
            checks.append(Check(id: "route", status: "ok", summary: "Codex 配置未改写请求线路（默认 openai）" + (route.routingEnvVars.isEmpty ? "" : "；已设置环境变量 \(route.routingEnvVars.joined(separator: ","))")))
        } else {
            let detail = [route.configuredProvider.map { "model_provider=\($0)" }, route.configuredProfile.map { "profile=\($0)" },
                          route.providerBaseHost.map { "host=\($0)" }, route.routingEnvVars.isEmpty ? nil : "env=\(route.routingEnvVars.joined(separator: ","))"]
                .compactMap { $0 }.joined(separator: " ")
            checks.append(Check(id: "route", status: "warn", summary: "请求可能被改道到第三方（\(detail)）；未来执行时必须单次指定官方线路"))
        }
        if let rt = runtimes.first {
            do {
                let status = try CodexStatusReader.read(runtime: rt, salt: try store.installSalt(), clientVersion: smooVersion)
                let r = status.reading
                checks.append(Check(id: "account", status: status.account.type == "chatgpt" ? "ok" : "warn",
                                    summary: "账号类型 \(status.account.type ?? "?") · 套餐 \(status.account.planType ?? r.planType ?? "?")"))
                if let s = r.short {
                    checks.append(Check(id: "short_window", status: "ok", summary: "短窗 \(s.windowMinutes.map(String.init) ?? "?") 分钟 · 已用 \(Fmt.pct(s.usedPercent))"))
                } else {
                    checks.append(Check(id: "short_window", status: "warn", summary: "账号没有短周期窗口：无需排程"))
                }
                if let w = r.weekly {
                    checks.append(Check(id: "weekly_window", status: w.usedPercent >= 95 ? "warn" : "ok", summary: "周额度已用 \(Fmt.pct(w.usedPercent))"))
                }
                if r.ordinaryUsageAllowed == false {
                    checks.append(Check(id: "usage_allowed", status: "warn", summary: "后端表示当前不允许普通订阅用量"))
                }
            } catch {
                checks.append(Check(id: "account", status: "fail", summary: "只读额度接口失败：\(error)"))
            }
        }
        if let config {
            let issues = config.plan.validate()
            checks.append(Check(id: "config", status: issues.isEmpty ? "ok" : "fail",
                                summary: "配置 \(store.configURL.path) · 修订号 \(config.revision)" + (issues.isEmpty ? "" : " · 问题：\(issues.map(\.message).joined(separator: "；"))")))
            if config.opening.mode == .scheduled && config.plan.isEmpty { checks.append(Check(id: "plan", status: "warn", summary: "还没有计划：用 smoo plan apply 设置开窗时间")) }
            if let sel = config.strategy {
                let ok = (try? StrategyRegistry.make(sel.id, sel.parameters)) != nil
                checks.append(Check(id: "strategy", status: ok ? "ok" : "fail", summary: ok ? "试用策略 \(sel.id)" : "策略 \(sel.id) 无效"))
            } else {
                checks.append(Check(id: "strategy", status: "info", summary: "未选择策略：只观察"))
            }
        } else {
            checks.append(Check(id: "config", status: "fail", summary: "无法读取配置 \(store.configURL.path)"))
        }
        let power = readPowerSettings()
        if let power {
            let summary: String
            let status: String
            if power.neverSleeps {
                status = "ok"
                summary = "系统不会自动睡眠：夜里的开窗计划可以执行"
            } else if power.hasRepeatingWake {
                status = "ok"
                summary = "已设置定时唤醒：\(power.repeatingEvents.joined(separator: "；"))（请确认早于计划开窗时刻）"
            } else {
                let prevented = power.sleepPreventedBy.isEmpty ? "" : "（此刻被 \(power.sleepPreventedBy.prefix(3).joined(separator: "、")) 暂时阻止）"
                status = "info"
                summary = "亮屏时不会空闲睡眠；息屏后按空闲 \(power.sleepMinutes.map(String.init) ?? "?") 分钟进入系统睡眠\(prevented)，睡眠期间无法开窗。本程序不修改电源设置，醒来后会立即按当时状态重排"
            }
            checks.append(Check(id: "power", status: status, summary: summary))
        }
        do {
            _ = try store.loadAnchorLedgerChecked()
        } catch {
            checks.append(Check(id: "ledger", status: "fail", summary: "\(error)"))
        }
        let consentOn = config?.automation.backgroundRequests ?? false
        checks.append(Check(id: "automation", status: "info",
                            summary: consentOn ? "自动开窗已开启（只在菜单栏 App 运行时生效）" : "自动开窗未开启：只观察，不发请求"))
        if let last = store.loadAnchorLedger().last {
            let status: String
            switch last.status {
            case .confirmed, .preempted: status = "ok"
            case .notCounted, .failed: status = "warn"
            default: status = "info"
            }
            checks.append(Check(id: "last_anchor", status: status, summary: AnchorText.statusText(last)))
        }

        if json {
            Output.json(["checks": checks.map { ["id": $0.id, "status": $0.status, "summary": $0.summary] }])
            return
        }
        let mark = ["ok": "✓", "warn": "!", "fail": "✗", "info": "·"]
        for c in checks { print("\(mark[c.status] ?? "·") \(Fmt.pad(c.id, 14)) \(c.summary)") }
    }

    /// Issue-safe diagnostics: nothing that identifies the user, their files or their conversations.
    static func doctorRedacted(json: Bool, withSchedule: Bool = false) throws {
        let store = ConfigStore()
        let config = try? store.load()
        let snap = try? StatusService.snapshot(store: store, live: false, clientVersion: smooVersion)
        let runtime = CodexRuntimeLocator.discover(configured: config?.codexPath).first
        let profile = config?.activeProfile
        let last = store.loadAnchorLedger().attempts.suffix(5)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var fields: [(String, String)] = [
            ("smoo", smooVersion),
            ("macOS", "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"),
            ("codex", runtime?.version ?? (runtime == nil ? "not found" : "unknown")),
            ("codexSource", runtime?.source.rawValue ?? "-"),
            ("route", CodexEnvironment.routeReport().looksLikeOfficialRoute ? "official" : "custom"),
            ("accountType", snap?.reading?.accountType ?? "-"),
            ("plan", snap?.reading?.planType ?? "-"),
            ("pool", snap?.reading?.pool ?? "-"),
            ("shortWindowMinutes", snap?.reading?.short?.windowMinutes.map(String.init) ?? "-"),
            ("window", snap.map { "\($0.window.phase.rawValue)/\($0.window.evidence)" } ?? "-"),
            ("automation", config.map { $0.automation.backgroundRequests ? "on" : "off" } ?? "-"),
            ("paused", config.map { $0.paused ? "yes" : "no" } ?? "-"),
            ("strategy", config?.strategy?.id ?? "none"),
            ("gate", snap.map { $0.executability.block?.code ?? ($0.executability.waiting ? "waiting" : "ready") } ?? "-"),
            // The schedule itself is personal: by default only its shape (review 12-26 v3). --with-schedule adds times.
            ("workBlocks", profile.map { withSchedule ? $0.workBlocks.map(\.description).joined(separator: ",") : "\($0.workBlocks.count)" } ?? "-"),
            ("refreshTimes", profile.map { withSchedule ? $0.refreshTimes.map(\.description).joined(separator: ",") : "\($0.refreshTimes.count)" } ?? "-"),
            ("crossesMidnight", profile.map { p in p.plannedWindows.contains { $0.opensPreviousEvening } ? "yes" : "no" } ?? "-"),
            ("autoContinue", config.map { $0.automation.autoContinue ? "on/\($0.automation.autoContinueHours)h" : "off" } ?? "-"),
            ("recentAttempts", last.map { "\($0.status.rawValue):\($0.reasonCode)\($0.note.map { "/\($0)" } ?? "")" }.joined(separator: " ")),
        ]
        if (try? store.loadAnchorLedgerChecked()) == nil { fields.append(("ledger", "corrupt")) }
        if json {
            Output.json(Dictionary(uniqueKeysWithValues: fields))
            return
        }
        print(tr("诊断摘要（已脱敏：不含路径、方案名、账号标识或对话标题，可直接贴到 issue）", "Diagnostics (redacted: no paths, plan names, account ids or conversation titles; safe to paste in an issue)"))
        for (k, v) in fields { print("  \(Fmt.pad(k, 20)) \(v.isEmpty ? "-" : v)") }
    }

    /// Runs read-only `pmset -g` / `pmset -g sched`.
    static func readPowerSettings() -> PowerSettings? {
        func run(_ args: [String]) -> String? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        guard let g = run(["-g"]), let sched = run(["-g", "sched"]) else { return nil }
        return PowerSettings.parse(pmsetG: g, pmsetSched: sched)
    }

    // MARK: plan (the active refresh profile)

    static func usagePlan(_ m: String) -> CLIError { CLIError(exit: .usage, code: "usage.plan", message: m) }

    static func parseBlocksOption(_ v: String) throws -> [FocusBlock] {
        if v == "none" { return [] }
        let r = PlanText.parseBlocks(v)
        guard !r.blocks.isEmpty, r.invalid.isEmpty else {
            throw usagePlan(tr("工作时间格式应为 08:00-12:00，用逗号分开；清除请使用 none", "Use comma-separated work times such as 08:00-12:00, or none to clear"))
        }
        return r.blocks
    }

    static func parseTimesOption(_ v: String, option: String) throws -> [LocalTime] {
        if v == "none" { return [] }
        // Keep the supported list separators, but never let an empty element, extra colon or 24:00
        // turn into a different opening. Duplicates are compared after parsing (5:00 == 05:00).
        let syntax = #/\s*[0-9]{1,2}[:：][0-9]{2}(?:(?:\s*[,，、;；]\s*|\s+)[0-9]{1,2}[:：][0-9]{2})*\s*/#
        let r = PlanText.parseTimes(v)
        guard v.wholeMatch(of: syntax) != nil, !r.times.isEmpty, r.invalid.isEmpty else {
            throw usagePlan(tr("\(option) 需要 00:00–23:59 的时刻列表，或 none", "\(option) needs times from 00:00 to 23:59, or none"))
        }
        guard Set(r.times).count == r.times.count else {
            let message = tr("\(option) 中的时刻不能重复", "Times in \(option) must be distinct")
            if option == "--continue-at" { throw usagePlan(message) }
            throw CLIError(exit: .usage, code: "plan.invalid", message: message, issues: [message])
        }
        return r.times
    }

    static func describe(_ p: RefreshProfile, active: Bool) -> [String] {
        var lines = ["\(active ? "● " : "  ")\(p.name)" + (active ? tr("（当前）", " (current)") : "")]
        lines.append(tr("    工作时间：", "    Work time: ") + (p.workBlocks.isEmpty ? tr("未设置", "not set") : p.workBlocks.map(\.description).joined(separator: tr("、", ", "))))
        if p.openingTimes.isEmpty {
            lines.append(tr("    未设置开窗时刻（不会自动开窗）", "    No opening times set (nothing opens automatically)"))
        } else {
            lines += openingLines(p)
        }
        for n in p.notes(autoContinueOn: autoContinueOn) { lines.append(tr("    提示：", "    Note: ") + n.message) }
        return lines
    }

    static func openingLines(_ p: RefreshProfile) -> [String] {
        p.openingTimes.map { t in
            let mode = p.continueAt.contains(t) ? tr("开窗＋继续", "Open + continue") : tr("开窗", "Open")
            return "    \(t) · \(mode)"
        }
    }

    static func profileJSON(_ p: RefreshProfile) -> [String: Any] {
        var fields = Output.encodable(p) as? [String: Any] ?? [:]
        fields["openingTimes"] = p.openingTimes.map(\.description)
        return fields
    }

    /// Set by `plan` so `describe` can tell whether "continue" marks take effect.
    nonisolated(unsafe) static var autoContinueOn = false

    static func openingMode(_ p: RefreshProfile, _ t: LocalTime) -> String {
        p.continueAt.contains(t) ? "openAndContinue" : "openOnly"
    }

    /// Only real planned windows. A bare refresh has no start action or implied next window.
    static func windowsJSON(_ p: RefreshProfile) -> [[String: Any]] {
        p.plannedWindows.sorted { $0.openTime < $1.openTime }.map { w in
            ["start": w.openTime.description, "refresh": w.refreshTime.description, "openedBy": "app",
             "kind": w.isPreOpen ? "preOpen" : "relay", "mode": openingMode(p, w.openTime)]
        }
    }

    static func pointsJSON(_ p: RefreshProfile) -> [[String: Any]] {
        let opens = Set(p.anchorTimes), ends = Set(p.refreshTimes)
        return opens.union(ends).sorted().map { t in
            ["time": t.description, "kind": opens.contains(t) ? (ends.contains(t) ? "relay" : "preOpen") : "refreshOnly",
             "mode": opens.contains(t) ? openingMode(p, t) : "noOpening"]
        }
    }

    static func notesJSON(_ p: RefreshProfile) -> [[String: Any]] {
        p.notes(autoContinueOn: autoContinueOn).map { ["code": $0.code, "message": $0.message] }
    }

    static func parseContinueOption(_ v: String, profile: RefreshProfile) throws -> [LocalTime] {
        let times = try parseTimesOption(v, option: "--continue-at")
        if let bad = times.first(where: { !profile.isAppOpened(windowStartingAt: $0) }) {
            throw usagePlan(tr("\(bad) 不是计划开窗；--continue-at 只能选择 --open 列表中的时刻", "\(bad) is not a planned opening; --continue-at can only mark times in the opening list (--open)"))
        }
        return times
    }

    /// "No early opening" has two meanings the text must keep apart (review 12-26 v2): early opening would not help
    /// (may still interrupt), versus the model expects no interruption at all.
    static func noEarlyOpenText(_ rec: RefreshRecommendation) -> String {
        if rec.naturalInterrupted < 0.5 {
            return tr("当前模型预计无中断：这样的作息自然使用也不会因额度用完而中断，不需要提前开窗", "The model expects no interruption with natural use; no early opening is needed.")
        }
        return tr("提前开窗预计不会减少中断：这样的作息自然使用也会在额度用完时等待，本程序的开窗帮不上忙，所以不建议开", "The model expects some waiting when quota runs out, but opening early would not reduce it. No early opening is recommended.")
    }

    struct HabitOptions: Sendable {
        let scope: HabitScope
        let days: Int

        static func parse(_ args: inout Args, recommend: Bool) throws -> Self? {
            let enabled = args.flag("--habit")
            let rawScope = try args.option("--habit-scope"), rawDays = try args.option("--days")
            guard enabled else {
                guard rawScope == nil, rawDays == nil else { throw usagePlan(tr("--habit-scope 和 --days 只用于 --habit", "--habit-scope and --days require --habit")) }
                return nil
            }
            guard recommend else { throw usagePlan(tr("--habit 需要 --recommend", "--habit requires --recommend")) }
            guard let scope = HabitScope(rawValue: rawScope ?? "all") else { throw usagePlan(tr("--habit-scope 应为 all 或 work", "--habit-scope must be all or work")) }
            guard let days = Int(rawDays ?? "28"), days > 0 else { throw usagePlan(tr("--days 需要正整数天数", "--days must be a positive integer")) }
            return Self(scope: scope, days: days)
        }
    }

    struct HabitAnalysis: Sendable {
        let options: HabitOptions
        let filterBlocks: [FocusBlock]
        let timeZone: String
        let habit: UsageHabit

        var json: [String: Any] {
            ["scope": options.scope.rawValue, "days": options.days, "timeZone": timeZone,
             "filterBlocks": filterBlocks.map(\.description), "activeDays": habit.activeDays, "sampleCount": habit.sampleCount,
             "inferredBlocks": habit.inferredBlocks().map(\.description)]
        }

        var summary: String {
            let scope = options.scope == .allDay ? tr("全天", "all day") : tr("仅工作时段", "work hours only") + " (" + filterBlocks.map(\.description).joined(separator: ", ") + ")"
            return tr("习惯分析：\(scope)；过去 \(options.days) 天，范围内有 \(habit.activeDays) 天、\(habit.sampleCount) 个回合（不读对话内容）",
                      "Habit analysis: \(scope); \(habit.activeDays) active days and \(habit.sampleCount) turns in scope over the last \(options.days) days (no messages read)")
        }
    }

    struct HabitAnalysisError: Error {
        let error: CLIError
        let analysis: HabitAnalysis
    }

    static func plan(_ args: inout Args, json: Bool) throws {
        let sub = args.positional() ?? "show"
        let store = ConfigStore()
        switch sub {
        case "show":
            try args.ensureEmpty()
            let config = try store.load()
            autoContinueOn = config.automation.autoContinue
            let profiles = config.effectiveProfiles
            let activeID = config.activeProfile?.id
            if json {
                Output.json(["revision": config.revision, "activeProfileID": activeID as Any,
                             "profiles": profiles.map(profileJSON), "autoContinueOn": config.automation.autoContinue,
                             "opening": Output.encodable(config.opening),
                             "windows": config.activeProfile.map(windowsJSON) ?? [], "points": config.activeProfile.map(pointsJSON) ?? [],
                             "notes": config.activeProfile.map(notesJSON) ?? []])
                return
            }
            if config.opening.configured { print(openingSummary(config)) }
            if config.opening.mode == .automatic {
                if profiles.isEmpty { return }
                print(tr("保留的定时方案（当前不执行）：", "Saved schedules (inactive):"))
            } else if profiles.isEmpty {
                print(tr("还没有方案。用 smoo plan preview --open 05:00,10:00,15:00,20:00 预览，或用 smoo profile use standard-day 选择默认方案", "No plan yet. Preview with smoo plan preview --open 05:00,10:00,15:00,20:00 or select the default with smoo profile use standard-day")); return
            }
            for p in profiles { describe(p, active: p.id == activeID).forEach { print($0) } }
        case "recommend":
            let options = try HabitOptions.parse(&args, recommend: true)
            let blocksArg = try args.option("--blocks")
            try args.ensureEmpty()
            let config = try store.load()
            let blocks = try blocksArg.map(parseBlocksOption) ?? config.activeProfile?.workBlocks ?? []
            let rec: RefreshRecommendation
            var analysis: HabitAnalysis?
            if let options {
                (analysis, rec) = try habitRecommendation(config: config, options: options, blocks: blocks)
            } else {
                guard !blocks.isEmpty else { throw usagePlan(tr("请设置工作时间，例如 --blocks 08:00-12:00,13:00-18:00,18:00-23:00", "Set work time, for example --blocks 08:00-12:00,13:00-18:00,18:00-23:00")) }
                guard let r = RefreshRecommender.recommend(blocks: blocks) else { throw CLIError(exit: .failure, code: "plan.no_recommendation", message: tr("没有可推荐的开窗时刻", "No opening recommendation is available")) }
                rec = r
            }
            let proposed = (config.activeProfile ?? RefreshProfile(name: tr("我的方案", "My plan"))).with(workBlocks: blocks, refreshTimes: rec.refreshTimes)
            let issues = proposed.validate().map(\.message)
            guard issues.isEmpty else { throw CLIError(exit: .usage, code: "plan.invalid", message: issues.joined(separator: "；"), issues: issues) }
            let e = RefreshRecommender.evaluate(blocks: rec.workBlocks, refreshTimes: rec.refreshTimes)
            var previewArgs = "plan preview --recommend"
            if let options { previewArgs += " --habit --habit-scope \(options.scope.rawValue) --days \(options.days)" }
            if let blocksArg { previewArgs += " --blocks " + Fmt.shellQuote(blocksArg) }
            previewArgs += " --expect-revision \(config.revision)"
            if json {
                Output.json(["openingTimes": proposed.openingTimes.map(\.description), "refreshTimes": rec.refreshTimes.map(\.description), "anchorTimes": rec.anchorTimes.map(\.description),
                             "workBlocks": proposed.workBlocks.map(\.description), "writesWorkBlocks": blocksArg != nil,
                             "modelWorkBlocks": rec.workBlocks.map(\.description), "blocksRefreshedMidway": rec.blocksRefreshedMidway,
                             "modelInterruptedMinutes": e.interrupted.rounded(), "modelNaturalMinutes": e.natural.rounded(),
                             "requestsPerDay": rec.requestsPerDay, "habit": options != nil, "habitAnalysis": analysis?.json as Any, "previewCommand": previewArgs])
                return
            }
            if let analysis { print(analysis.summary) }
            print(tr("方案工作时间：", "Plan work time: ") + (blocks.isEmpty ? tr("未设置", "not set") : blocks.map(\.description).joined(separator: tr("、", ", "))))
            if rec.refreshTimes.isEmpty {
                print(tr("推荐：", "Recommendation: ") + noEarlyOpenText(rec))
                print(tr("预览：smoo ", "Preview: smoo ") + previewArgs)
                return
            }
            print(tr("推荐开窗：", "Recommended openings:"))
            openingLines(proposed).forEach { print($0) }
            print(tr("估算：主场景（连续高强度使用、约 3 小时用满一窗）下，每天因额度中断约 \(Int(e.interrupted.rounded())) 分钟，不提前开窗约 \(Int(e.natural.rounded())) 分钟；排名综合多种使用强度（模型估算，非实测）", "Estimate: in the main scenario (continuous heavy use, a window used up in ~3 h), ~\(Int(e.interrupted.rounded())) min/day interrupted vs ~\(Int(e.natural.rounded())) without opening early; ranking mixes several intensities (model estimate, not measured)"))
            print(tr("预览：smoo ", "Preview: smoo ") + previewArgs)
        case "preview", "apply":
            let expect = try args.option("--expect-revision").map { s -> Int in
                guard let n = Int(s) else { throw CLIError(exit: .usage, code: "usage.revision", message: "--expect-revision 需要整数") }
                return n
            }
            if let mode = try args.option("--mode") {
                return try openingMode(mode, args: &args, store: store, expect: expect, apply: sub == "apply", json: json)
            }
            let blocksArg = try args.option("--blocks")
            let openArg = try args.option("--open")
            let refreshArg = try args.option("--refresh")
            if args.flag("--continue") {
                throw CLIError(exit: .usage, code: "usage.continue_replaced", message: tr("旧 --continue 表示窗口结束后继续，不能转换为开窗授权。请确认开窗时刻后使用 --continue-at HH:mm,... 或 none", "The old --continue meant after a window ends, not permission to continue at its opening. Review the opening times and use --continue-at HH:mm,... or none"))
            }
            let continueArg = try args.option("--continue-at")
            let nameArg = try args.option("--name")
            let tz = try args.option("--timezone")
            let recommend = args.flag("--recommend")
            let options = try HabitOptions.parse(&args, recommend: recommend)
            let pinnedSource = try args.option("--from-recommendation").map { raw -> RecommendationSource in
                guard sub == "apply", openArg != nil, expect != nil, !recommend, let source = RecommendationSource(rawValue: raw) else {
                    throw usagePlan(tr("--from-recommendation 仅用于 plan apply --open … --expect-revision N 的预览快照；可选 workTime、habitAllDay、habitWorkHours，不可与 --recommend 合用",
                                       "--from-recommendation is for a plan apply --open … --expect-revision N preview snapshot only; use workTime, habitAllDay or habitWorkHours, without --recommend"))
                }
                return source
            }
            try args.ensureEmpty()
            if openArg != nil && (refreshArg != nil || recommend) {
                throw usagePlan(tr("--open 不能与 --refresh 或 --recommend 同时使用", "Do not combine --open with --refresh or --recommend"))
            }
            guard blocksArg != nil || openArg != nil || refreshArg != nil || continueArg != nil || nameArg != nil || tz != nil || recommend else {
                throw usagePlan(tr("没有任何修改。例：smoo plan preview --open 05:00,10:00,15:00,20:00", "Nothing to change. Try smoo plan preview --open 05:00,10:00,15:00,20:00"))
            }
            if let tz, tz != "system", TimeZone(identifier: tz) == nil { throw usagePlan("未知时区：\(tz)") }
            let config = try store.load()
            autoContinueOn = config.automation.autoContinue
            if let expect, expect != config.revision { throw StoreError.revisionConflict(expected: expect, actual: config.revision) }
            var profile = config.activeProfile ?? RefreshProfile(name: tr("我的方案", "My plan"))
            if let nameArg { profile.name = nameArg }
            if let blocksArg { profile = profile.with(workBlocks: try parseBlocksOption(blocksArg)) }
            if let openArg {
                let openings = try parseTimesOption(openArg, option: "--open")
                profile = pinnedSource.map { profile.adopting(openings: openings, from: $0) } ?? profile.with(openingTimes: openings)
            }
            if let refreshArg { profile = profile.with(refreshTimes: try parseTimesOption(refreshArg, option: "--refresh")) }
            var analysis: HabitAnalysis?
            if recommend {
                if let options {
                    let (a, r) = try habitRecommendation(config: config, options: options, blocks: profile.workBlocks, timeZone: tz)
                    analysis = a
                    profile = profile.adopting(openings: r.anchorTimes, from: .habit(options.scope))
                } else {
                    guard let r = RefreshRecommender.recommend(blocks: profile.workBlocks) else { throw usagePlan("推荐需要工作时间（--blocks）") }
                    profile = profile.adopting(openings: r.anchorTimes, from: .workTime)
                }
            }
            profile = profile.with()
            if let continueArg { profile.continueAt = try parseContinueOption(continueArg, profile: profile) }
            let issues = profile.validate()
            if !issues.isEmpty {
                if !json {
                    print(tr("未写入：", "Not written:"))
                    describe(profile, active: true).forEach { print($0) }
                }
                // One error object for --json (review 12-26: two concatenated objects broke parsers).
                throw CLIError(exit: .usage, code: "plan.invalid", message: issues.map(\.message).joined(separator: "；"),
                               issues: issues.map(\.message))
            }
            if sub == "preview" {
                var parts = ["smoo", "plan", "apply"]
                if blocksArg != nil { parts.append("--blocks " + (profile.workBlocks.isEmpty ? "none" : profile.workBlocks.map(\.description).joined(separator: ","))) }
                parts.append("--open " + (profile.openingTimes.isEmpty ? "none" : profile.openingTimes.map(\.description).joined(separator: ",")))
                parts.append("--continue-at " + (profile.continueAt.isEmpty ? "none" : profile.continueAt.map(\.description).joined(separator: ",")))
                if let source = profile.recommendationSource { parts.append("--from-recommendation " + source.rawValue) }
                if let nameArg { parts.append("--name " + Fmt.shellQuote(nameArg)) }
                if let tz { parts.append("--timezone " + Fmt.shellQuote(tz)) }
                parts.append("--expect-revision \(config.revision)")
                let applyCommand = parts.joined(separator: " ")
                if json {
                    let zone = tz.map { $0 == "system" ? TimeZone.current.identifier : $0 } ?? config.plan.calendar().timeZone.identifier
                    Output.json(["revision": config.revision, "profile": profileJSON(profile), "issues": Output.encodable(issues),
                                 "timeZone": zone, "applied": false, "windows": windowsJSON(profile), "points": pointsJSON(profile),
                                 "notes": notesJSON(profile), "autoContinueOn": autoContinueOn, "applyCommand": applyCommand,
                                 "writesWorkBlocks": blocksArg != nil, "habitAnalysis": analysis?.json as Any])
                } else {
                    print(tr("预览（未写入；当前修订号 \(config.revision)）", "Preview (nothing written; current revision \(config.revision))"))
                    if let analysis { print(analysis.summary) }
                    describe(profile, active: true).forEach { print($0) }
                    print(tr("应用：", "Apply: ") + applyCommand)
                }
                return
            }
            let updated = try store.update(expectRevision: expect ?? config.revision, by: "cli") {
                if let tz { $0.plan.timeZoneIdentifier = tz == "system" ? nil : tz }
                $0.upsertProfile(profile, activate: true)
            }
            if json {
                Output.json(["revision": updated.revision, "profile": profileJSON(profile), "applied": true,
                             "windows": windowsJSON(profile), "points": pointsJSON(profile), "notes": notesJSON(profile),
                             "autoContinueOn": autoContinueOn, "writesWorkBlocks": blocksArg != nil, "habitAnalysis": analysis?.json as Any])
            } else {
                print(tr("已应用（修订号 \(updated.revision)）", "Applied (revision \(updated.revision))"))
                if let analysis { print(analysis.summary) }
                describe(profile, active: true).forEach { print($0) }
            }
        default:
            throw usagePlan("plan 子命令：show | recommend [--habit] | preview | apply")
        }
    }

    static func habitRecommendation(config: AppConfig, options: HabitOptions, blocks: [FocusBlock], timeZone: String? = nil) throws -> (HabitAnalysis, RefreshRecommendation) {
        let filter = options.scope == .workHours ? blocks : []
        if options.scope == .workHours && filter.isEmpty {
            throw CLIError(exit: .usage, code: "habit.no_work_blocks", message: tr("仅工作时段分析需要工作时间：请在当前方案设置，或使用 --blocks 08:00-12:00；若要分析全天，使用 --habit-scope all",
                                                                              "Work-hours analysis needs work time: set it in the current plan or pass --blocks 08:00-12:00. Use --habit-scope all to analyze all day."))
        }
        guard let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first else {
            throw CLIError(exit: .codexUnavailable, code: "codex.unavailable", message: "未找到可用的 Codex 运行时")
        }
        var plan = config.plan
        if let timeZone { plan.timeZoneIdentifier = timeZone == "system" ? nil : timeZone }
        let calendar = plan.calendar()
        let intervals = try ThreadInspector.turnIntervals(runtime: runtime, clientVersion: smooVersion, days: options.days)
        let habit = UsageHabit.build(intervals: intervals, now: Date(), days: options.days, calendar: calendar, scope: options.scope, workBlocks: filter)
        let analysis = HabitAnalysis(options: options, filterBlocks: filter, timeZone: calendar.timeZone.identifier, habit: habit)
        guard habit.hasEnoughData else {
            throw HabitAnalysisError(error: CLIError(exit: .failure, code: "habit.not_enough", message: analysis.summary + tr("。数据不足：至少需要 3 天、10 个回合", ". Not enough data: need at least 3 active days and 10 turns.")), analysis: analysis)
        }
        guard let r = habit.recommendation() else {
            throw HabitAnalysisError(error: CLIError(exit: .failure, code: "plan.no_recommendation", message: analysis.summary + tr("。未能推断出足够长的使用时段，无法推荐开窗", ". No sustained use period could be inferred; no recommendation is available.")), analysis: analysis)
        }
        return (analysis, r)
    }

    // MARK: profile

    static func profile(_ args: inout Args, json: Bool) throws {
        let sub = args.positional() ?? "list"
        let store = ConfigStore()
        func find(_ name: String, in c: AppConfig, templates: Bool = false) throws -> RefreshProfile {
            let candidates = templates ? c.selectableProfiles : c.effectiveProfiles
            guard let p = candidates.first(where: { $0.id == name }) ?? candidates.first(where: { $0.name == name }) else {
                throw CLIError(exit: .usage, code: "profile.not_found", message: "没有名为「\(name)」的方案（smoo profile list）")
            }
            return p
        }
        switch sub {
        case "list":
            try args.ensureEmpty()
            let config = try store.load()
            let activeID = config.activeProfile?.id, templateID = config.standardDayTemplate?.id
            if json {
                let profiles = config.selectableProfiles.map { p -> [String: Any] in
                    var item = profileJSON(p)
                    item["isTemplate"] = p.id == templateID
                    return item
                }
                autoContinueOn = config.automation.autoContinue
                Output.json(["revision": config.revision, "activeProfileID": activeID as Any, "profiles": profiles,
                             "autoContinueOn": autoContinueOn, "windows": config.activeProfile.map(windowsJSON) ?? [],
                             "points": config.activeProfile.map(pointsJSON) ?? [], "notes": config.activeProfile.map(notesJSON) ?? []])
            } else {
                for p in config.selectableProfiles {
                    let label = p.id == templateID ? tr(" · 内置模板（尚未保存）", " · built-in template (not yet saved)") : ""
                    print("\(p.id == activeID ? "● " : "  ")\(p.name) [\(p.id)]\(label)")
                }
            }
        case "use":
            guard let name = args.positional() else { throw usagePlan("用法：smoo profile use <名字或 ID>") }
            try args.ensureEmpty()
            let c = try store.load()
            let p = try find(name, in: c, templates: true)
            let updated = try store.update(expectRevision: c.revision, by: "cli") { $0.selectProfileOrTemplate(id: p.id) }
            if json { Output.json(["revision": updated.revision, "activeProfileID": p.id]) } else { print(tr("已切换到「\(p.name)」", "Switched to “\(p.name)”")) }
        case "new":
            guard let name = args.positional() else { throw usagePlan("用法：smoo profile new <名字> [--copy]") }
            let copy = args.flag("--copy")
            try args.ensureEmpty()
            let c = try store.load()
            if c.effectiveProfiles.contains(where: { $0.name == name }) { throw usagePlan("已有名为「\(name)」的方案") }
            let base = copy ? c.activeProfile : nil
            let p = RefreshProfile(name: name, workBlocks: base?.workBlocks ?? [], refreshTimes: base?.refreshTimes ?? [],
                                   continueAt: base?.continueAt ?? [])
            let updated = try store.update(expectRevision: c.revision, by: "cli") { $0.upsertProfile(p, activate: false) }
            if json { Output.json(["revision": updated.revision, "profile": profileJSON(p)]) } else {
                print(tr("已新建「\(name)」（未切换）。切换：smoo profile use \(Fmt.shellQuote(name))", "Created “\(name)” (not active). Switch: smoo profile use \(Fmt.shellQuote(name))"))
            }
        case "rename":
            guard let old = args.positional(), let new = args.positional() else { throw usagePlan("用法：smoo profile rename <旧名> <新名>") }
            try args.ensureEmpty()
            let c = try store.load()
            var p = try find(old, in: c)
            p.name = new
            let updated = try store.update(expectRevision: c.revision, by: "cli") { $0.upsertProfile(p) }
            if json { Output.json(["revision": updated.revision]) } else { print(tr("已重命名为「\(new)」", "Renamed to “\(new)”")) }
        case "delete":
            guard let name = args.positional() else { throw usagePlan("用法：smoo profile delete <名字>") }
            try args.ensureEmpty()
            let c = try store.load()
            let p = try find(name, in: c)
            guard c.effectiveProfiles.count > 1 else { throw usagePlan("至少保留一个方案") }
            let updated = try store.update(expectRevision: c.revision, by: "cli") { $0.removeProfile(id: p.id) }
            if json { Output.json(["revision": updated.revision]) } else { print(tr("已删除「\(p.name)」；当前方案：\(updated.activeProfile?.name ?? "—")", "Deleted “\(p.name)”; current plan: \(updated.activeProfile?.name ?? "—")")) }
        default:
            throw usagePlan("profile 子命令：list | use | new | rename | delete")
        }
    }

    // MARK: strategy

    static func strategy(_ args: inout Args, json: Bool) throws {
        let sub = args.positional() ?? "list"
        let store = ConfigStore()
        switch sub {
        case "list":
            try args.ensureEmpty()
            let current = try store.load().strategy
            if json {
                Output.json(["selected": current.map { Output.encodable($0) } as Any,
                             "strategies": StrategyRegistry.all.map { d in
                                 ["id": d.id, "name": d.name, "summary": d.summary,
                                  "parameters": d.parameters.map { ["key": $0.key, "default": $0.defaultValue,
                                                                    "min": $0.range.lowerBound, "max": $0.range.upperBound,
                                                                    "summary": $0.summary] }] as [String: Any]
                             }])
                return
            }
            print(tr("可试用的策略（当前：\(current?.id ?? "未选择，只观察")）；后台只有 targets / targets-strict 会发送", "Strategies (current: \(current?.id ?? "none, observe only")); only targets / targets-strict send in the background"))
            for d in StrategyRegistry.all {
                print("\n  \(d.id) — \(StrategyNames.name(d.id))\(current?.id == d.id ? tr("  ← 当前", "  ← current") : "")")
                print("    \(d.summary)")
                for p in d.parameters {
                    print("    · \(p.key) = \(Fmt.num(p.defaultValue, 2))（\(Fmt.num(p.range.lowerBound, 2))…\(Fmt.num(p.range.upperBound, 2))）\(p.summary)")
                }
            }
        case "use":
            guard let id = args.positional() else { throw CLIError(exit: .usage, code: "usage.strategy", message: "用法：smoo strategy use <id> [--param k=v]") }
            let expect = try args.option("--expect-revision").flatMap(Int.init)
            var params: [String: Double] = [:]
            for kv in try args.options("--param") {
                let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, let v = Double(parts[1]) else {
                    throw CLIError(exit: .usage, code: "usage.param", message: "参数格式应为 key=数值：\(kv)")
                }
                params[parts[0]] = v
            }
            try args.ensureEmpty()
            do { _ = try StrategyRegistry.make(id, params) } catch let e as StrategyError {
                throw CLIError(exit: .usage, code: "strategy.invalid", message: e.description)
            }
            let updated = try store.update(expectRevision: expect, by: "cli") { $0.strategy = StrategySelection(id: id, parameters: params) }
            if json { Output.json(["revision": updated.revision, "strategy": Output.encodable(updated.strategy)]) } else {
                let on = updated.automation.backgroundRequests
                print(tr("已选择试用策略 \(id)（修订号 \(updated.revision)）。", "Selected strategy \(id) (revision \(updated.revision)). ")
                      + (on ? "自动开窗已开启：菜单栏 App 运行时会按此策略开窗。" : "自动开窗未开启：只影响「下一步」和「预计」，不会发送请求（开启：smoo automation on）。"))
                if !StrategyRegistry.backgroundIDs.contains(id) {
                    print(tr("注意：后台自动开窗只支持目标刷新时刻策略（targets / targets-strict）。\(id) 可用于模拟和手动 smoo anchor，不会在后台发送。", "Note: background opening supports only targets / targets-strict. \(id) works for simulation and manual smoo anchor, never in the background."))
                }
            }
        case "clear":
            try args.ensureEmpty()
            let updated = try store.update(by: "cli") { $0.strategy = nil }
            if json { Output.json(["revision": updated.revision, "strategy": NSNull()]) } else { print(tr("已回到只观察（修订号 \(updated.revision)）", "Back to observe only (revision \(updated.revision))")) }
        default:
            throw CLIError(exit: .usage, code: "usage.strategy", message: "strategy 子命令：list | use | clear")
        }
    }

    // MARK: pause / resume

    static func setPaused(_ paused: Bool, _ args: inout Args, json: Bool) throws {
        let today = args.flag("--today")
        try args.ensureEmpty()
        let store = ConfigStore()
        if paused && today {
            // Until the next midnight in the plan's time zone; the indefinite pause stays untouched.
            let cal = (try store.load()).plan.calendar()
            let until = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date().addingTimeInterval(86_400)
            let updated = try store.update(by: "cli") { $0.pausedUntil = TemporaryPause(until: until) }
            if json { Output.json(["pausedUntil": until, "revision": updated.revision]); return }
            print(tr("今天已暂停，\(Fmt.time(until, calendar: cal)) 起恢复；暂停期间错过的请求不会补发", "Paused for today; resumes at \(Fmt.time(until, calendar: cal)); nothing skipped meanwhile is sent later"))
            return
        }
        let updated = try store.update(by: "cli") {
            $0.paused = paused
            if !paused { $0.pausedUntil = nil }
        }
        if json { Output.json(["paused": paused, "revision": updated.revision]) } else {
            print(paused ? tr("已暂停：后台不会发送任何请求（登录不受影响）", "Paused: nothing is sent in the background (your login is unaffected)") : tr("已恢复", "Resumed"))
        }
    }

    // MARK: automation / anchor

    static func automation(_ args: inout Args, json: Bool) throws {
        let sub = args.positional() ?? "status"
        try args.ensureEmpty()
        let store = ConfigStore()
        switch sub {
        case "status":
            let config = try store.load()
            let on = config.automation.backgroundRequests
            if json {
                Output.json(["backgroundRequests": on, "paused": config.paused, "strategy": config.strategy?.id as Any,
                             "opening": Output.encodable(config.opening), "revision": config.revision,
                             "lastAnchor": store.loadAnchorLedger().last.map { Output.encodable($0) } as Any])
                return
            }
            print(tr("自动开窗：", "Automatic opening: ") + (on ? tr("已开启", "on") : tr("未开启", "off")) + (config.isPaused(at: Date()) ? tr("（但当前已暂停）", " (but paused now)") : ""))
            if on && config.strategy == nil { print(tr("提示：还没有选择策略，所以不会发送任何请求（smoo strategy use <id>）", "Note: no strategy selected, so nothing is sent (smoo strategy use <id>)")) }
            if config.automation.needsRuleConfirmation { print(tr("提示：自动开窗规则已更新，运行 smoo automation on 确认本机规则，或 smoo automation off 改为仅查看", "Note: the rule changed; run smoo automation on to accept the machine rule, or smoo automation off for view only")) }
            if let last = store.loadAnchorLedger().last { print(tr("上次：", "Last: ") + AnchorText.statusText(last)) }
        case "on", "off":
            let on = sub == "on"
            // Switching on means "run my plan": without a strategy the engine would only observe (review 12-26).
            var adoptedDefault = false
            let updated = try store.update(by: "cli") {
                $0.automation.backgroundRequests = on
                if on && $0.strategy == nil {
                    $0.strategy = StrategySelection(id: "targets")
                    adoptedDefault = true
                }
                // The machine rule: this Mac's plan, the currently signed-in eligible personal Plus login.
                if on { $0.automation.ruleVersion = AutomationConsent.currentRuleVersion }
            }
            if json {
                Output.json(["backgroundRequests": on, "revision": updated.revision])
                return
            }
            if on {
                print(tr("已启用后台开窗（修订号 \(updated.revision)）", "Background opening enabled (revision \(updated.revision))"))
                print(openingSummary(updated))
                print(tr("App 运行、Mac 醒着且两次读数确认空闲时才会开窗。普通开窗请求消耗少量额度；授权范围内的续跑还可能修改原项目。",
                         "Requires the app to be running, the Mac awake and two reads confirming idle. Opening uses a little quota. Authorized continuations may also modify projects."))
                print(tr("结果不明时不补发。可用 smoo automation off 或 smoo pause 停止新的后台动作。", "Nothing is re-sent if the outcome is unclear. Use smoo automation off or smoo pause to stop new background actions."))
                if adoptedDefault { print(tr("已同时采用默认策略（targets）：按方案的开窗时刻执行。", "Also selected the default strategy (targets): follow the plan’s opening times.")) }
                else if let id = updated.strategy?.id, !StrategyRegistry.backgroundIDs.contains(id) {
                    print(tr("注意：后台自动开窗只支持目标刷新时刻策略（targets / targets-strict）；当前是 \(id)，不会发送。", "Note: background opening supports only targets / targets-strict; \(id) is selected, so nothing is sent."))
                }
                if updated.opening.mode == .scheduled && (updated.activeProfile?.openingTimes.isEmpty ?? true) {
                    print(tr("提示：当前方案还没有开窗时刻，不会自动开窗（smoo plan preview --open 05:00,10:00,15:00,20:00）", "Note: no opening times are set, so nothing opens automatically (smoo plan preview --open 05:00,10:00,15:00,20:00)"))
                }
                print(tr("规则：按这台 Mac 上的计划，使用 Codex 当前登录的个人 Plus 账号；切换到另一个符合条件的个人账号后计划仍生效。", "Rule: follows this Mac's plan with the personal Plus account Codex is currently signed in to; switching to another eligible personal account keeps the plan."))
            } else {
                print(tr("已关闭自动开窗（修订号 \(updated.revision)）：不会再触发计划开窗或继续；已开始的任务请在原对话里停止", "Automatic opening off (revision \(updated.revision)): no new scheduled openings or continuations; stop running tasks in their conversations"))
            }
        default:
            throw CLIError(exit: .usage, code: "usage.automation", message: "automation 子命令：status | on | off")
        }
    }

    static func anchor(_ args: inout Args, json: Bool) throws {
        let dryRun = args.flag("--dry-run")
        let yes = args.flag("--yes")
        try args.ensureEmpty()
        guard dryRun || yes else {
            throw CLIError(exit: .usage, code: "usage.anchor",
                           message: "开窗会发送一条极小请求并消耗少量额度。先用 smoo anchor --dry-run 检查，确认后用 smoo anchor --yes")
        }
        let store = ConfigStore()
        let executor: AnchorExecutor
        do {
            executor = try AnchorExecutor.live(store: store, clientVersion: smooVersion)
        } catch {
            throw CLIError(exit: .codexUnavailable, code: "codex.unavailable", message: "\(error)")
        }
        if !json { print(dryRun ? "检查中（读两次额度，约 25 秒；不发送）…" : "检查中（读两次额度，约 25 秒）…") }
        let result = executor.run(trigger: .manual, dryRun: dryRun)
        let calendar = (try? store.load().plan.calendar()) ?? .current
        func preflightLines(_ p: AnchorPreflight?) -> [String] {
            guard let p else { return [] }
            return p.checks.map { "\($0.ok ? "✓" : "✗") \(Fmt.pad($0.id, 14)) \($0.message)" }
        }
        if json {
            var obj: [String: Any] = ["reason": ["code": result.reason.code, "message": result.reason.message]]
            switch result {
            case .skipped(_, let p):
                obj["outcome"] = "skipped"
                obj["checks"] = p?.checks.map { ["id": $0.id, "ok": $0.ok, "message": $0.message] } ?? []
            case .dryRun(let p):
                obj["outcome"] = "dry_run"
                obj["checks"] = p.checks.map { ["id": $0.id, "ok": $0.ok, "message": $0.message] }
                obj["command"] = p.command
            case .attempted(let a, let p):
                obj["outcome"] = "attempted"
                obj["attempt"] = Output.encodable(a)
                obj["checks"] = p.checks.map { ["id": $0.id, "ok": $0.ok, "message": $0.message] }
            }
            Output.json(obj)
            return
        }
        switch result {
        case .skipped(let reason, let p):
            preflightLines(p).forEach { print($0) }
            print(tr("未发送：", "Not sent: ") + reason.message)
        case .dryRun(let p):
            preflightLines(p).forEach { print($0) }
            print(tr("检查全部通过。用 smoo anchor --yes 会执行：", "All checks passed. smoo anchor --yes would run:"))
            print("  " + p.command.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " "))
        case .attempted(let a, let p):
            preflightLines(p).forEach { print($0) }
            print(tr("结果：", "Result: ") + AnchorText.statusText(a, calendar: calendar))
            if a.status == .notCounted {
                print(tr("说明：请求已完成，但窗口没有开始计时。可能没有计入这个订阅额度池；本程序不会自动重发。", "The request finished but the window did not start; it may not count toward this subscription pool. It will not be re-sent."))
            }
        }
    }

    // MARK: repair

    static func repair(_ args: inout Args, json: Bool) throws {
        guard args.positional() == "ledger" else { throw CLIError(exit: .usage, code: "usage.repair", message: "用法：smoo repair ledger") }
        try args.ensureEmpty()
        let store = ConfigStore()
        let moved = try store.setAsideCorruptLedger()
        if json { Output.json(["movedTo": moved?.path as Any, "repaired": moved != nil]); return }
        if let moved {
            print(tr("已把损坏的开窗记录移到 \(moved.path)；自动开窗会在下次检查时恢复。", "Moved the damaged record to \(moved.path); automatic opening resumes at the next check."))
        } else {
            print(tr("开窗记录可以正常读取，无需修复。", "The record reads fine; nothing to repair."))
        }
    }

    // MARK: log

    static func log(_ args: inout Args, json: Bool) throws {
        let tail = try args.option("--tail").flatMap(Int.init) ?? 40
        let kind = try args.option("--kind")
        try args.ensureEmpty()
        let store = ConfigStore()
        var events = store.loadEvents()
        if let kind { events = events.filter { $0.kind == kind } }
        events = Array(events.suffix(max(1, tail)))
        if json {
            Output.json(["events": events.map { ["time": $0.time, "kind": $0.kind, "code": $0.code, "message": $0.message] }])
            return
        }
        if events.isEmpty { print("还没有日志（\(store.eventsURL.path)）"); return }
        let cal = (try? store.load().plan.calendar()) ?? .current
        for e in events {
            print(Fmt.pad(Fmt.time(e.time, calendar: cal, now: .distantPast), 13) + Fmt.pad(e.kind, 10) + Fmt.pad(e.code, 34) + e.message)
        }
    }

    // MARK: threads

    static func threads(_ args: inout Args, json: Bool) throws {
        let limit = try args.option("--limit").flatMap(Int.init) ?? 15
        let onlyInterrupted = args.flag("--interrupted")
        // Titles come from the first line of a conversation and ids identify it: hidden unless asked for, so the
        // default output is safe to paste into an issue (review 12-26 v2).
        let showTitles = args.flag("--show-titles")
        try args.ensureEmpty()
        let config = try ConfigStore().load()
        guard let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first else {
            throw CLIError(exit: .codexUnavailable, code: "codex.unavailable", message: "未找到可用的 Codex 运行时")
        }
        var list: [ThreadSummary]
        do {
            list = try ThreadInspector.recent(runtime: runtime, clientVersion: smooVersion, limit: limit)
        } catch {
            throw CLIError(exit: .codexUnavailable, code: "codex.thread_list_failed", message: "读取对话列表失败：\(AppServerError.code(of: error))")
        }
        if onlyInterrupted { list = list.filter(\.interruptedByUsageLimit) }
        let calendar = config.plan.calendar()
        if json {
            Output.json(["threads": list.enumerated().map { i, t -> [String: Any] in
                var obj: [String: Any] = ["index": i + 1, "provider": t.provider as Any, "lastTurnStatus": t.lastTurnStatus as Any,
                                          "lastTurnError": t.lastTurnError as Any, "lastTurnAt": t.lastTurnAt as Any,
                                          "interruptedByUsageLimit": t.interruptedByUsageLimit]
                if showTitles { obj["id"] = t.id; obj["title"] = t.title as Any }
                return obj
            }, "titlesShown": showTitles])
            return
        }
        if list.isEmpty {
            print(onlyInterrupted ? "最近的对话里没有因额度用完而中断的" : "没有找到对话")
            return
        }
        print(tr("最近的 Codex 对话（只读：只看最后一个回合的状态；不读取对话消息，不保存任何内容）", "Recent Codex conversations (read-only: last turn status only; no messages read, nothing stored)"))
        if !showTitles { print(tr("标题和对话 ID 已隐藏，可放心粘贴；本机查看可加 --show-titles", "Titles and ids are hidden, safe to paste; add --show-titles to see them locally")) }
        for (i, t) in list.enumerated() {
            let state: String
            if t.interruptedByUsageLimit { state = "⚠︎ 额度用完中断" }
            else if t.isRunning { state = "进行中" }
            else if t.lastTurnStatus == "completed" { state = "完成" }
            else if let s = t.lastTurnStatus { state = s + (t.lastTurnError.map { "（\($0)）" } ?? "") }
            else { state = "—" }
            let when = (t.lastTurnAt ?? t.updatedAt).map { Fmt.time($0, calendar: calendar) } ?? "—"
            let provider = (t.provider == nil || t.provider == "openai") ? "" : " [\(t.provider!)]"
            let label = showTitles ? Fmt.pad(t.title ?? tr("（未命名）", "(untitled)"), 44) + t.id : tr("对话 #\(i + 1)", "Conversation #\(i + 1)")
            print("  " + Fmt.pad(when, 12) + Fmt.pad(state, 18) + label + provider)
        }
    }

    // MARK: continue (additional consent for marked plan openings)

    static func continueCommand(_ args: inout Args, json: Bool) throws {
        let sub = args.positional() ?? "status"
        let store = ConfigStore()
        switch sub {
        case "status":
            try args.ensureEmpty()
            let config = try store.load(), ledger = store.loadContinuationLedger()
            let c = config.automation, marks = config.activeProfile?.continueAt.map(\.description) ?? []
            if json {
                Output.json(["autoContinue": c.autoContinue, "hours": c.autoContinueHours, "opening": Output.encodable(config.opening),
                             "backgroundRequests": c.backgroundRequests, "continueAt": marks,
                             "lastRun": ledger.lastRun.map { Output.encodable($0) } as Any,
                             "records": ledger.records.suffix(20).map { ["status": $0.status.rawValue, "startedAt": $0.startedAt,
                                                                        "recoveredAt": $0.recoveredAt] as [String: Any] }])
                return
            }
            print(openingSummary(config) + tr("（回查 \(c.autoContinueHours) 小时）", " (look back \(c.autoContinueHours) h)"))
            if config.opening.mode == .scheduled && !config.opening.everyScheduled {
                print(tr("当前方案标记：", "Marked openings in the current plan: ") + (marks.isEmpty ? tr("无，不会续跑", "none; no continuation") : marks.joined(separator: ", ")))
            }
            if !c.openingAccepted { print(tr("后台开窗未授权，不会续跑", "Background opening is not authorized; no continuation")) }
            if let r = ledger.lastRun {
                print(tr("上次检查：", "Last check: ") + tr("开始 \(r.started) 条，跳过 \(r.skipped.count) 条", "started \(r.started), skipped \(r.skipped.count)")
                      + (r.skipped.isEmpty ? "" : "（" + r.skipped.map(\.code).joined(separator: ", ") + "）"))
            }
        case "on", "off":
            let hours = try args.option("--hours").map { value -> Int in
                guard sub == "on", let n = Int(value), (1...72).contains(n) else {
                    throw CLIError(exit: .usage, code: "usage.continue", message: tr("用法：smoo continue on --hours 1…72", "Usage: smoo continue on --hours 1…72"))
                }
                return n
            }
            try args.ensureEmpty()
            let on = sub == "on"
            let updated = try store.update(by: "cli") {
                if on && (!$0.automation.autoContinue || $0.automation.autoContinueSince == nil) {
                    $0.automation.autoContinueSince = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
                }
                if !on { $0.automation.autoContinueSince = nil }
                $0.automation.autoContinue = on
                if let hours { $0.automation.autoContinueHours = hours }
            }
            if json { Output.json(["autoContinue": on, "hours": updated.automation.autoContinueHours, "revision": updated.revision]); return }
            if on {
                print(openingSummary(updated))
                if updated.opening.mode == .scheduled && !updated.opening.everyScheduled {
                    print(tr("仅在 --continue-at 标记的开窗时刻续跑。", "Only openings marked with --continue-at can resume work."))
                }
                print(tr("后台已启用且符合开窗条件时，回查 \(updated.automation.autoContinueHours) 小时。因五小时额度中断且符合条件的原对话（同一工作区去重）各收到一条继续指令，代替极小的开窗请求：",
                         "With background opening enabled, eligible openings look back \(updated.automation.autoContinueHours) h. Conversations interrupted by the 5-hour limit (one per workspace) can receive a continuation instead of the tiny opening request:"))
                print("  " + ContinuationPlanner.message)
                print(tr("没有符合条件的对话时只开窗；续跑已尝试则不补发小请求。可能修改原项目并消耗额度。关闭继续：smoo continue off。", "With no eligible conversation, only open the window. After a continuation attempt, do not send an extra tiny request. Continuing may change projects and use quota. Turn off with smoo continue off."))
            } else {
                print(tr("已关闭继续：未发送的继续请求已撤销。计划开窗仍按自动开窗设置执行；已开始的任务请在原对话里停止", "Continuation off: unsent continuations are cancelled. Scheduled openings still follow the automatic opening setting; stop running tasks in their conversations"))
            }
        default:
            throw CLIError(exit: .usage, code: "usage.continue", message: tr("continue 子命令：status | on [--hours N] | off", "continue subcommands: status | on [--hours N] | off"))
        }
    }

    // MARK: language

    /// `smoo language [zh|en]`: shows or stores the interface language. Only text changes; commands, JSON keys
    /// and error codes stay the same.
    static func language(_ args: inout Args, json: Bool) throws {
        let value = args.positional()
        try args.ensureEmpty()
        let store = ConfigStore()
        if let value {
            guard let lang = Lang(rawValue: value.lowercased().hasPrefix("en") ? "en" : (value.lowercased().hasPrefix("zh") ? "zh" : value)) else {
                throw CLIError(exit: .usage, code: "usage.language", message: tr("语言应为 zh 或 en", "Language must be zh or en"))
            }
            let updated = try store.update(by: "cli") { $0.language = lang }
            L10n.current = lang
            if json { Output.json(["language": lang.rawValue, "revision": updated.revision]); return }
            print(tr("界面语言：简体中文（方案和排程不变）", "Interface language: English (plans and schedules unchanged)"))
        } else {
            let lang = L10n.current
            if json { Output.json(["language": lang.rawValue]); return }
            print(lang == .en ? "en" : "zh")
        }
    }

    // MARK: stats

    static func stats(_ args: inout Args, json: Bool) throws {
        let weeks = try args.option("--weeks").flatMap(Int.init) ?? 8
        try args.ensureEmpty()
        let store = ConfigStore()
        let config = try store.load()
        let snapshot = StatsCalculator.compute(samples: store.loadHistory(), plan: config.plan, now: Date(),
                                               weeksToShow: max(1, min(weeks, 52)), anchors: store.loadAnchorLedger().attempts)
        if json {
            Output.json(Output.encodable(snapshot))
            return
        }
        print(snapshot.summaryText(calendar: config.plan.calendar()))
    }

    /// Average use by time of day, for designing a plan (an agent reads `--json`). Windows per hour per slot.
    static func usage(_ args: inout Args, json: Bool) throws {
        let weeks = try args.option("--weeks").flatMap(Int.init) ?? 4
        let slot = try args.option("--slot").flatMap(Int.init) ?? 30
        try args.ensureEmpty()
        guard [15, 30, 60].contains(slot) else { throw CLIError(exit: .usage, code: "usage.slot", message: "--slot 只能是 15、30 或 60") }
        let store = ConfigStore()
        let config = try store.load()
        let cal = config.plan.calendar()
        let p = UsageSeries.intensity(store.loadHistory(), days: max(1, min(weeks, 12)) * 7, now: Date(), calendar: cal, slotMinutes: slot)
        if json {
            Output.json(["days": p.days, "daysWithData": p.daysWithData, "slotMinutes": p.slotMinutes, "unit": "windowsPerHour",
                         "note": "1.0 = at this pace one full 5-hour window is used in an hour; observed = share of the slot covered by readings; limited = share spent with the window used up (real demand unknown)",
                         "slots": p.slots.map { s -> [String: Any] in
                             ["start": LocalTime(minuteOfDay: s.minuteOfDay).description,
                              "windowsPerHour": (s.windowsPerHour * 1000).rounded() / 1000,
                              "meanUsedPercent": s.value(for: .used) as Any, "meanRemainingPercent": s.value(for: .remaining) as Any,
                              "observed": (s.observed * 100).rounded() / 100, "limited": (s.limited * 100).rounded() / 100]
                         }])
            return
        }
        print(tr("近 \(p.days) 天的平均使用强度（\(p.daysWithData) 天有读数；单位：每小时用掉几个 5 小时窗）",
                 "Average use over the last \(p.days) days (\(p.daysWithData) days with readings; unit: 5-hour windows per hour)"))
        let peak = max(0.01, p.peak)
        for sl in p.slots where sl.minuteOfDay % 60 == 0 || slot == 60 {
            let hour = p.slots.filter { $0.minuteOfDay / 60 == sl.minuteOfDay / 60 }
            let observed = hour.map(\.observed).max() ?? 0
            let v = hour.map(\.windowsPerHour).reduce(0, +) / Double(max(1, hour.count))
            let bar = observed < 0.05 ? tr("（无读数）", "(no data)") : String(repeating: "█", count: Int((v / peak * 30).rounded()))
            let lim = (hour.map(\.limited).max() ?? 0) > 0.3 ? tr(" 额度用尽", " used up") : ""
            print(String(format: "%@  %5.2f  %@%@", LocalTime(minuteOfDay: sl.minuteOfDay).description, v, bar, lim))
        }
    }

    // MARK: simulate

    static func simulate(_ args: inout Args, json: Bool) throws {
        let scenarioArg = try args.option("--scenario") ?? "all"
        let strategyArg = try args.option("--strategy") ?? "all"
        let heavy = try args.option("--heavy-hours").flatMap(Double.init) ?? 3
        let days = try args.option("--days").flatMap(Int.init) ?? 28
        let poll = try args.option("--poll").flatMap(Int.init) ?? 10
        let events = args.flag("--events")
        var overrides: [String: Double] = [:]
        for kv in try args.options("--param") {
            let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let v = Double(parts[1]) else { throw CLIError(exit: .usage, code: "usage.param", message: "参数格式应为 key=数值：\(kv)") }
            overrides[parts[0]] = v
        }
        try args.ensureEmpty()
        let options = SyntheticScenarios.Options(heavyHours: heavy, days: days)
        let scenarioIDs = scenarioArg == "all" ? SyntheticScenarios.ids : scenarioArg.split(separator: ",").map(String.init)
        let scenarios = try scenarioIDs.map { id -> Scenario in
            guard let s = SyntheticScenarios.make(id, options) else {
                throw CLIError(exit: .usage, code: "usage.scenario", message: "未知场景 \(id)；可选：\(SyntheticScenarios.ids.joined(separator: ", "))")
            }
            return s
        }
        let descriptors = try (strategyArg == "all" ? StrategyRegistry.all.map(\.id) : strategyArg.split(separator: ",").map(String.init))
            .map { try StrategyRegistry.descriptor($0) }
        let strategies: [(String, SchedulingStrategy)] = try descriptors.map { d in
            let applicable = overrides.filter { kv in d.parameters.contains { $0.key == kv.key } }
            return (d.id, try d.instantiate(applicable))
        }

        var results: [SimulationResult] = []
        for s in scenarios {
            for (id, strat) in strategies {
                results.append(Simulator.run(s, strategy: strat, strategyID: id,
                                             options: SimulationOptions(pollMinutes: poll, recordEvents: events)))
            }
        }

        if json {
            Output.json([
                "assumptions": ["heavyHours": heavy, "days": days, "pollMinutes": poll, "windowMinutes": 300,
                                "note": "合成场景的结果是模拟，不是实测"],
                "results": results.map { r -> [String: Any] in
                    var obj: [String: Any] = ["scenario": r.scenarioID, "strategy": r.strategyID, "metrics": Output.encodable(r.metrics),
                                              "interruptedPerActiveDay": r.metrics.interruptedPerActiveDay,
                                              "windowsUsedPerActiveDay": r.metrics.windowsUsedPerActiveDay,
                                              "appAnchorsPerActiveDay": r.metrics.appAnchorsPerActiveDay,
                                              "midRefreshRate": r.metrics.midRefreshRate]
                    if events { obj["events"] = Output.encodable(r.events) }
                    return obj
                },
            ])
            return
        }

        print("离线模拟（合成场景，非实测）· 高强度时一窗约用 \(Fmt.num(heavy)) 小时 · \(days) 天 · 每 \(poll) 分钟复核")
        print("指标（均按「有使用的天」平均）：中断=有真实需求却没额度的分钟（首要）；用量=实际用到几个满窗；段中刷新=专注段中间一半出现刷新的比例；命中=目标所在段中间一半有刷新；偏差=命中时离目标的分钟；请求=软件主动开窗次数；错过=计划开窗时 Mac 睡着/断网的次数")
        for s in scenarios {
            print("\n■ \(s.title)（\(s.id)）— \(s.summary)")
            print("  " + Fmt.pad("策略", 16) + Fmt.pad("中断/天", 10) + Fmt.pad("用量/天", 9) + Fmt.pad("段中刷新", 10) + Fmt.pad("命中", 10) + Fmt.pad("偏差", 6) + Fmt.pad("请求/天", 9) + "错过")
            for r in results where r.scenarioID == s.id {
                let m = r.metrics
                let hit = "\(m.targetHits)/\(m.targets)"
                let dev = m.meanTargetDeviation.map { Fmt.num($0, 0) } ?? "—"
                print("  " + Fmt.pad(r.strategyID, 16) + Fmt.pad(Fmt.num(m.interruptedPerActiveDay, 0), 10)
                      + Fmt.pad(Fmt.num(m.windowsUsedPerActiveDay, 2), 9)
                      + Fmt.pad(Fmt.pct((m.midRefreshRate * 100).rounded()), 10) + Fmt.pad(hit, 10) + Fmt.pad(dev, 6)
                      + Fmt.pad(Fmt.num(m.appAnchorsPerActiveDay, 2), 9) + "\(m.plannedMissedAsleep)/\(m.plannedMissedOffline)")
                if events {
                    let cal = s.calendar
                    for e in r.events.prefix(40) { print("      \(Fmt.time(e.time, calendar: cal, now: .distantPast)) \(e.kind.rawValue) \(e.detail)") }
                }
            }
        }
    }
}
