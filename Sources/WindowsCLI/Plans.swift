import Foundation
import QWSCore

private func profileJSON(_ p: RefreshProfile) -> Object {
    ["id": p.id, "name": p.name, "workBlocks": p.workBlocks.map { ["start": $0.start.description, "end": $0.end.description] },
     "openingTimes": p.openingTimes.map(\.description), "continueAt": p.continueAt.map(\.description)]
}

private func windows(_ p: RefreshProfile) -> [[String: String]] {
    p.plannedWindows.sorted { $0.openTime < $1.openTime }.map { ["start": $0.openTime.description, "refresh": $0.refreshTime.description] }
}

private func describe(_ p: RefreshProfile) -> String {
    let blocks = p.workBlocks.isEmpty ? tr("无", "none") : PlanText.format(p.workBlocks)
    let openings = p.plannedWindows.sorted { $0.openTime < $1.openTime }.map { "\($0.openTime) → \($0.refreshTime)" }
    let marks = p.continueAt.isEmpty ? tr("无", "none") : PlanText.format(p.continueAt)
    return "\(p.name) [\(p.id)]\n" + tr("工作时段：", "Work hours: ") + blocks + "\n"
        + tr("计划开窗 → 刷新：", "Planned opening → reset: ") + (openings.isEmpty ? tr("无", "none") : openings.joined(separator: ", ")) + "\n"
        + tr("标为续跑的开窗时刻：", "Openings marked for continuation: ") + marks
}

private func show(_ config: AppConfig, store: ConfigStore, templates: Bool = false) -> Reply {
    let profiles = templates ? config.selectableProfiles : config.effectiveProfiles
    let templateID = templates ? config.standardDayTemplate?.id : nil
    let active = config.activeProfile
    let entries = profiles.map { p -> Object in
        var obj = profileJSON(p)
        if templates { obj["isTemplate"] = p.id == templateID }
        return obj
    }
    let lines = profiles.map { p in
        (p.id == active?.id ? "* " : "") + describe(p) + (p.id == templateID ? tr("（未选择的内置模板）", " (built-in template, not selected)") : "")
    }
    let text = lines.isEmpty ? tr("尚无定时方案。推荐自动开窗，无需填写计划。", "No scheduled plan. Automatic mode needs no plan.") : lines.joined(separator: "\n\n")
    let grants = grantSummary(config, store: store)
    var fields = grants.fields
    fields["profiles"] = entries
    fields["activeProfileID"] = active?.id as Any? ?? NSNull()
    fields["windows"] = active.map(windows) ?? []
    return Reply(fields, text + "\n" + grants.text)
}

private func result(_ p: RefreshProfile, revision: Int, applied: Bool, title: String) -> Reply {
    Reply(["revision": revision, "applied": applied, "profile": profileJSON(p), "windows": windows(p)],
          "\(title) (\(tr("修订号", "revision")) \(revision))\n" + describe(p))
}

func checkRevision(_ expected: Int?, _ config: AppConfig) throws {
    if let expected, expected != config.revision { throw StoreError.revisionConflict(expected: expected, actual: config.revision) }
}

// PlanText owns time/range conversion; this CLI grammar prevents dropped empty elements or extra
// punctuation from silently turning a malformed --open or --blocks argument into a different plan.
private let clock = #"[0-9]{1,2}[:：][0-9]{2}"#
private func matchesList(_ text: String, item: String) -> Bool {
    let pattern = #"\A\s*"# + item + #"(?:(?:\s*[,，、;；]\s*|\s+)"# + item + #")*\s*\z"#
    return text.range(of: pattern, options: .regularExpression) != nil
}
private func parseBlocks(_ raw: String) throws -> [FocusBlock] {
    if raw == "none" { return [] }
    let parsed = PlanText.parseBlocks(raw)
    guard matchesList(raw, item: clock + #"\s*[-–—~～到至]\s*"# + clock), !parsed.blocks.isEmpty, parsed.invalid.isEmpty else {
        throw CLIError(2, "plan.invalid_blocks", tr("--blocks 格式应为 08:00-12:00,13:00-18:00，或 none。", "Use --blocks 08:00-12:00,13:00-18:00, or none."))
    }
    return parsed.blocks
}
private func parseTimes(_ raw: String, option: String) throws -> [LocalTime] {
    if raw == "none" { return [] }
    let parsed = PlanText.parseTimes(raw)
    let code = option == "--open" ? "plan.invalid_open" : "plan.invalid_continue_at"
    guard matchesList(raw, item: clock), !parsed.times.isEmpty, parsed.invalid.isEmpty else {
        throw CLIError(2, code, tr("\(option) 需为 00:00–23:59 的时刻列表，或 none。", "Use \(option) with times from 00:00 to 23:59, or none."))
    }
    if option == "--continue-at", Set(parsed.times).count != parsed.times.count {
        throw CLIError(2, code, tr("--continue-at 中的时刻不能重复。", "Times in --continue-at must be distinct."))
    }
    return parsed.times
}

// A mode change is a single revision-checked transaction with an explicit continuation scope.
// Legacy plan-only commands never opt a Windows installation into delayed openings.
private struct OpeningEdit {
    static let keys: Set<String> = ["--mode", "--hours", "--missed", "--resume", "--continuation"]
    var settings: OpeningSettings
    let continuation: Bool

    init?(_ opts: Options, config: AppConfig, apply: Bool, editsProfile: Bool) throws {
        let current = config.opening
        guard let mode = opts["--mode"] else {
            guard !Self.keys.contains(where: { opts[$0] != nil }), opts["--confirm"] == nil, opts["--profile"] == nil else { throw CLIError.unexpected }
            return nil
        }
        guard let value = opts["--continuation"], ["off", "on"].contains(value) else { throw CLIError.unexpected }
        if apply && (opts["--confirm"] == nil || opts["--expect-revision"] == nil) { throw CLIError.confirmOpening }
        continuation = value == "on"
        settings = current
        switch mode {
        case "automatic":
            guard !editsProfile, opts["--missed"] == nil, opts["--resume"] == nil else { throw CLIError.unexpected }
            settings.mode = .automatic
            if !current.configured && !recommendsAutomatic(config) { settings.missed = .skip }
            let hours = opts["--hours"] ?? "all"
            settings.restricted = hours != "all"
            if settings.restricted {
                let range = hours.components(separatedBy: "-")
                guard range.count == 2, let start = LocalTime(parsing: range[0]), let end = LocalTime(parsing: range[1]),
                      start.description == range[0], end.description == range[1], start != end, start.hour < 24, end.hour < 24 else {
                    throw CLIError(2, "opening.invalid_hours", tr("续跑时段请用 all 或 22:00-06:00，起止不能相同。", "Use --hours all or 22:00-06:00 with distinct endpoints."))
                }
                settings.start = start; settings.end = end
            }
        case "scheduled":
            guard opts["--hours"] == nil, let missed = opts["--missed"].flatMap(MissedOpening.init(rawValue:)),
                  let scope = opts["--resume"], ["marked", "every"].contains(scope) else { throw CLIError.unexpected }
            settings.mode = .scheduled; settings.missed = missed; settings.everyScheduled = scope == "every"
        default: throw CLIError.unexpected
        }
        settings.allowDelayedContinuation = continuation && settings.mode == .scheduled && settings.missed == .delay
    }

    func commit(to config: inout AppConfig, installation: String?) {
        // A grant imported from another machine cannot backdate consent on this one.
        if config.automation.windowsContinuationInstallation != installation { config.automation.autoContinueSince = nil }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up))
        config.applyOpening(settings, continuation: continuation, at: now)
        config.automation.windowsContinuationInstallation = installation
    }
}

func plan(_ args: [String]) throws -> Reply {
    let rest = args.dropFirst()
    switch args.first {
    case "show":
        guard rest.isEmpty else { throw CLIError.unexpected }
        let store = try makeStore()
        return try show(store.load(), store: store)
    case "recommend", "preview", "apply":
        let recommend = args.first == "recommend", apply = args.first == "apply"
        let profileKeys: Set<String> = ["--blocks", "--open", "--continue-at", "--name", "--profile"]
        let opts = try Options(rest, allowing: recommend ? ["--blocks"] : profileKeys.union(OpeningEdit.keys).union(["--expect-revision"]),
                               flags: recommend ? [] : (apply ? ["--new", "--confirm"] : ["--new"]))
        let create = opts["--new"] != nil, editsProfile = profileKeys.contains { opts[$0] != nil }
        if create && opts["--profile"] != nil { throw CLIError.unexpected }
        if create && opts["--name"] == nil {
            throw CLIError(2, "plan.invalid_name", tr("新建方案请指定 --name。", "Use --name with --new."))
        }
        guard recommend || editsProfile || opts["--mode"] != nil else {
            throw CLIError(2, "plan.no_changes", tr("请至少指定一个修改。", "Specify at least one change."))
        }
        let expected = try opts.expectedRevision()
        let blocks = try opts["--blocks"].map(parseBlocks)
        let openings = try opts["--open"].map { try parseTimes($0, option: "--open") }
        let marks = try opts["--continue-at"].map { try parseTimes($0, option: "--continue-at") }
        let store = try makeStore(), config = try store.load()
        try checkRevision(expected, config)
        let mode = try OpeningEdit(opts, config: config, apply: apply, editsProfile: editsProfile)
        var p = config.activeProfile ?? RefreshProfile(id: "manual", name: tr("我的方案", "My plan"))
        if let id = opts["--profile"] {
            guard let selected = config.effectiveProfiles.first(where: { $0.id == id }) else {
                throw CLIError(2, "profile.not_found", tr("找不到该方案。", "Plan not found."))
            }
            p = selected
        }
        if create {
            // Allocate the same unused ID for preview and apply at this revision. Never inherit marks.
            let ids = Set(config.effectiveProfiles.map(\.id))
            var suffix = 1
            while ids.contains("manual-\(suffix)") { suffix += 1 }
            p = RefreshProfile(id: "manual-\(suffix)", name: "")
        }
        if let name = opts["--name"] {
            p.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.name.isEmpty, p.name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw CLIError(2, "plan.invalid_name", tr("方案名称不能为空或含控制字符。", "Plan name cannot be empty or contain control characters."))
            }
            guard !config.effectiveProfiles.contains(where: { $0.id != p.id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == p.name }) else {
                throw CLIError(2, "plan.duplicate_name", tr("方案名称已存在，请换个名称。", "That plan name is already in use."))
            }
        }
        if let blocks { p = p.with(workBlocks: blocks) }
        if let openings { p = p.with(openingTimes: openings) }
        if let marks {
            guard Set(marks).isSubset(of: Set(p.openingTimes)) else {
                throw CLIError(2, "plan.invalid_continue_at", tr("--continue-at 只能选择计划内的开窗时刻。", "--continue-at can only mark planned opening times."))
            }
            p.continueAt = marks
        }
        // Match store validation in the preview, without creating the directory, lock or file.
        var preview = config
        if editsProfile || recommend { preview.upsertProfile(p, activate: true) }
        let issues = preview.profileIssues + preview.plan.validate()
        guard issues.isEmpty else { throw StoreError.invalidPlan(issues) }
        if recommend {
            guard let r = RefreshRecommender.recommend(blocks: p.workBlocks) else {
                throw CLIError(2, "plan.no_recommendation", tr("推荐至少需要一段 30 分钟的工作时间。", "Work-hours recommendations require at least one 30-minute block."))
            }
            p = p.with(refreshTimes: r.refreshTimes)
            return result(p, revision: config.revision, applied: false, title: tr("按工作时段推荐（模型估算，未保存）", "Work-hours recommendation (model estimate, not saved)"))
        }
        if apply {
            // installSalt takes a separate lock. Never call it during a preview or while holding the config lock.
            let installation = mode?.continuation == true ? try store.installSalt() : nil
            preview = try store.update(expectRevision: expected ?? config.revision, by: "windows-cli") { current in
                if editsProfile { current.upsertProfile(p, activate: true) }
                mode?.commit(to: &current, installation: installation)
            }
        } else {
            mode?.commit(to: &preview, installation: nil)
        }
        let title = !apply ? tr("预览，未保存", "Preview, not saved") : mode == nil
            ? tr("已保存本地计划，未更改授权", "Saved local plan; permissions unchanged") : tr("已保存开窗设置", "Opening settings saved")
        var reply = editsProfile ? result(p, revision: preview.revision, applied: apply, title: title)
            : Reply(["revision": preview.revision, "applied": apply, "profile": NSNull(), "windows": []], "\(title) (\(preview.revision))")
        let grants = store.windowsGrants(for: preview)
        let continuation = apply ? grants.continuation : mode?.continuation ?? grants.continuation
        if mode != nil {
            reply.fields["opening"] = openingFields(preview.opening)
            reply.fields["continuationEnabled"] = continuation
            reply.fields["openingEnabled"] = grants.opening
            reply.text += "\n" + openingDescription(preview.opening) + "\n" + tr("续跑：", "Continuation: ") + (continuation ? tr("开启", "on") : tr("关闭", "off"))
        }
        if !apply && editsProfile {
            let notes = p.notes(autoContinueOn: continuation)
            reply.fields["notes"] = notes.map { ["code": $0.code, "message": $0.message] }
            for note in notes { reply.text += "\n" + note.message }
        }
        return reply
    default: throw CLIError.unexpected
    }
}

func profileCommand(_ args: [String]) throws -> Reply {
    switch args.first {
    case "list":
        guard args.count == 1 else { throw CLIError.unexpected }
        let store = try makeStore()
        return try show(store.load(), store: store, templates: true)
    case "use":
        guard args.count >= 2, !args[1].hasPrefix("--") else { throw CLIError.missingValue }
        let target = args[1], expected = try Options(args.dropFirst(2), allowing: ["--expect-revision"]).expectedRevision()
        let store = try makeStore(), c = try store.load()
        try checkRevision(expected, c)
        let profiles = c.selectableProfiles
        guard let p = profiles.first(where: { $0.id == target }) ?? profiles.first(where: { $0.name == target }) else {
            throw CLIError(2, "profile.not_found", tr("找不到该方案。请运行 smoo profile list。", "Plan not found. Run smoo profile list."))
        }
        let saved = try store.update(expectRevision: expected ?? c.revision, by: "windows-cli") { _ = $0.selectProfileOrTemplate(id: p.id) }
        return show(saved, store: store)
    default: throw CLIError.unexpected
    }
}
