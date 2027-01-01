import Foundation
import QWSCore

let helpTextZH = """
smoo — 5hSmoo · Codex 五小时额度助手 \(smooVersion)

让 Codex 的 5 小时额度窗口尽量在你的专注时段中间刷新。
后台开窗需 smoo automation on、菜单栏 App 在运行且 Mac 醒着；手动开窗需 smoo anchor --yes。
默认只发送极小的 "Reply with OK."。另行允许续跑后，符合条件的原对话可在允许的开窗时机收到继续指令，可能修改项目并消耗额度。

用法：smoo <命令> [选项]   （任意命令加 --json 输出结构化结果）

  status [--confirm] [--offline]   当前窗口状态、今天的计划、下一步与原因
  doctor [--redact [--with-schedule]]
                                   只读诊断；--redact 输出可公开粘贴的脱敏摘要（默认只给作息的数量，--with-schedule 才含具体时间）
  plan show                        查看方案（每天相同；不分周几）
  plan recommend [--blocks …] [--habit [--habit-scope all|work] [--days N]]
                                   按工作时间或近期使用习惯推荐开窗。习惯默认分析过去 28 天的全天回合；work 只分析 --blocks 或当前工作时段内的使用。
                                   采用推荐只改开窗时刻；只有显式 --blocks 才设置工作时间。
  plan preview|apply [--blocks 08:00-12:00,13:00-18:00,18:00-23:00|none] [--open 05:00,10:00,15:00,20:00|none]
                     [--continue-at 20:00|none] [--recommend [--habit [--habit-scope all|work] [--days N]]] [--name 名字] [--timezone Asia/Shanghai|system] [--expect-revision N]
                                   --open 设置每天的开窗时刻；--continue-at 只标记其中要继续的时刻，none 清除。preview 不写入。
                                   兼容旧参数 --refresh（设置窗口终点）；--open 不能与 --refresh 或 --recommend 同时使用。
                                   预览生成的 apply 命令会固定开窗；--from-recommendation 仅记录已采用的来源，不会重新分析或授权发送。
  profile list|use <名字>|new <名字> [--copy]|rename <旧> <新>|delete <名字>
                                   列出已存方案和内置模板；profile use standard-day 才启用默认方案，不会覆盖其他方案
  strategy list                    可供试用的策略（未替你选择默认）
  strategy use <id> [--param k=v]… 选择要试用的策略
  strategy clear                   回到只观察
  pause [--today] | resume        暂停 / 恢复后台调度（--today：暂停到明天 00:00）
  automation [status|on|off]       查看 / 开启 / 关闭后台自动开窗（默认关闭）
  anchor --dry-run                 现在开窗前的全部检查（读两次额度，约 25 秒），不发送
  anchor --yes                     手动开一次窗：检查通过才发送，发送后回读确认
  threads [--interrupted] [--limit N] [--show-titles]
                                   最近的对话及最后一个回合状态，标出因额度用完而中断的（不读对话消息；
                                   默认隐藏标题和对话 ID，可放心粘贴）
  continue [status|on [--hours N]|off]
                                   在选定的开窗时机续跑符合条件的任务；回查 1–72 小时
  plan preview|apply --mode automatic --continuation on|off [--hours all|22:00-06:00]
  plan preview|apply --mode scheduled --continuation on|off --missed delay|skip --resume marked|every
                                   切换开窗方式不改变后台开关。apply 需 --confirm --expect-revision N。
  repair ledger                    开窗记录损坏时移到一旁（原件保留），恢复自动开窗
  log [--tail N] [--kind anchor|decision|power|read|notice|config]
                                   调试日志：开窗、跳过原因、睡眠唤醒、读取失败、通知、配置变化
  stats [--weeks N]                周额度利用率与 5 小时窗统计（数据来自本机读数历史）
  usage [--weeks 4] [--slot 30]    按一天中的时段统计平均使用强度（每小时用掉几个窗），设计方案时参考
  simulate [--scenario id|all] [--strategy id|all] [--heavy-hours 3] [--days 28]
                                   用合成场景离线对照各策略（不联网）
  language [zh|en]                 查看或切换界面语言（存入配置）
  version | help

示例：smoo plan preview --blocks 08:00-12:00,13:00-18:00,18:00-23:00 --open 05:00,10:00,15:00,20:00 --continue-at 20:00
语言：QWS_LANG=en 或 smoo language en 切换为英文（命令、JSON 字段和错误码不变）
"""

let helpTextEN = """
smoo — 5hSmoo · 5-hour quota planner for Codex \(smooVersion)

Starts Codex's 5-hour quota window early so it tends to refresh in the middle of your work.
Background opening requires smoo automation on, a running menu-bar app and an awake Mac. A manual opening requires smoo anchor --yes.
The default request is a tiny "Reply with OK.". If continuation is separately enabled, an eligible opening can resume interrupted conversations, changing projects and using quota.

Usage: smoo <command> [options]   (add --json to any command for structured output)

  status [--confirm] [--offline]   window state, today's plan, next step and why
  doctor [--redact [--with-schedule]]
                                   read-only diagnostics; --redact prints a summary safe to paste (schedule as counts unless --with-schedule)
  plan show                        show plans (same every day; no weekdays)
  plan recommend [--blocks …] [--habit [--habit-scope all|work] [--days N]]
                                   recommend openings from work time or recent habits (default: 28 days, all hours). Scope work counts only use during --blocks or the current plan’s work hours.
                                   Adopting a recommendation changes openings only, unless --blocks is explicit.
  plan preview|apply [--blocks 08:00-12:00,13:00-18:00,18:00-23:00|none] [--open 05:00,10:00,15:00,20:00|none]
                     [--continue-at 20:00|none] [--recommend [--habit [--habit-scope all|work] [--days N]]] [--name NAME] [--timezone Asia/Shanghai|system] [--expect-revision N]
                                   --open sets daily opening times; --continue-at marks which of them should continue, or none to clear. Preview writes nothing.
                                   The legacy --refresh still sets window ends. Do not combine --open with --refresh or --recommend.
                                   The preview’s apply command pins the openings; --from-recommendation records the adopted source without rerunning analysis or authorizing sends.
  profile list|use <name>|new <name> [--copy]|rename <old> <new>|delete <name>
                                   list saved plans and the built-in template; profile use standard-day selects the default plan without overwriting other plans
  strategy list                    strategies for simulation (only targets / targets-strict send in the background)
  strategy use <id> [--param k=v]… select a strategy
  strategy clear                   back to observe only
  pause [--today] | resume        pause / resume background scheduling (--today: until midnight)
  automation [status|on|off]       show / turn on / turn off automatic opening (off by default)
  anchor --dry-run                 every pre-send check (two reads, ~25 s), sends nothing
  anchor --yes                     open one window now: sent only if every check passes, then verified
  threads [--interrupted] [--limit N] [--show-titles]
                                   recent conversations and their last turn status (no messages read;
                                   titles and ids hidden unless --show-titles)
  continue [status|on [--hours N]|off]
                                   resume eligible interrupted conversations at permitted openings (look back 1–72 h)
  plan preview|apply --mode automatic --continuation on|off [--hours all|22:00-06:00]
  plan preview|apply --mode scheduled --continuation on|off --missed delay|skip --resume marked|every
                                   does not toggle background opening; apply requires --confirm --expect-revision N
  repair ledger                    move a damaged open-window record aside (kept) and resume
  log [--tail N] [--kind anchor|decision|power|read|notice|config]
                                   debug log: openings, skip reasons, sleep/wake, read failures, notices, config
  stats [--weeks N]                weekly utilization and 5-hour window statistics (local reading history)
  usage [--weeks 4] [--slot 30]    average use by time of day (5-hour windows per hour), for designing a plan
  simulate [--scenario id|all] [--strategy id|all] [--heavy-hours 3] [--days 28]
                                   offline comparison of strategies on synthetic scenarios
  language [zh|en]                 show or set the interface language (stored in the config)
  version | help

Example: smoo plan preview --blocks 08:00-12:00,13:00-18:00,18:00-23:00 --open 05:00,10:00,15:00,20:00 --continue-at 20:00
"""

L10n.current = L10n.resolve(stored: (try? ConfigStore().load())?.language)
var args = Args(Array(CommandLine.arguments.dropFirst()))
let wantsJSON = args.flag("--json")
// `--version` / `--help` look like flags, so `positional()` (which skips `--…`) would never see them.
let command: String
if args.flag("--version", "-V") { command = "version" }
else if args.flag("--help", "-h") { command = "help" }
else { command = args.positional() ?? "help" }

do {
    switch command {
    case "status": try Commands.status(&args, json: wantsJSON)
    case "doctor": try Commands.doctor(&args, json: wantsJSON)
    case "plan": try Commands.plan(&args, json: wantsJSON)
    case "profile", "profiles": try Commands.profile(&args, json: wantsJSON)
    case "strategy", "strategies": try Commands.strategy(&args, json: wantsJSON)
    case "pause": try Commands.setPaused(true, &args, json: wantsJSON)
    case "resume": try Commands.setPaused(false, &args, json: wantsJSON)
    case "stats": try Commands.stats(&args, json: wantsJSON)
    case "usage": try Commands.usage(&args, json: wantsJSON)
    case "automation": try Commands.automation(&args, json: wantsJSON)
    case "anchor": try Commands.anchor(&args, json: wantsJSON)
    case "threads": try Commands.threads(&args, json: wantsJSON)
    case "log", "logs": try Commands.log(&args, json: wantsJSON)
    case "repair": try Commands.repair(&args, json: wantsJSON)
    case "simulate", "sim": try Commands.simulate(&args, json: wantsJSON)
    case "version", "--version", "-V":
        if wantsJSON { Output.json(["version": smooVersion]) } else { print(smooVersion) }
    case "language", "lang": try Commands.language(&args, json: wantsJSON)
    case "continue": try Commands.continueCommand(&args, json: wantsJSON)
    case "help", "--help", "-h":
        let text = L10n.current == .en ? helpTextEN : helpTextZH
        if wantsJSON { Output.json(["version": smooVersion, "help": text]) } else { print(text) }
    default:
        throw CLIError(exit: .usage, code: "usage.unknown_command", message: tr("未知命令 \(command)（见 smoo help）", "Unknown command \(command) (see smoo help)"))
    }
    exit(ExitCode.ok.rawValue)
} catch let e as Commands.HabitAnalysisError {
    if wantsJSON {
        Output.json(["error": ["code": e.error.code, "message": e.error.message], "habitAnalysis": e.analysis.json])
    } else {
        FileHandle.standardError.write(Data("smoo: \(e.error.message)\n".utf8))
    }
    exit(e.error.exit.rawValue)
} catch let e as CLIError {
    if wantsJSON {
        var error: [String: Any] = ["code": e.code, "message": e.message]
        if !e.issues.isEmpty { error["issues"] = e.issues }
        Output.json(["error": error])
    } else {
        FileHandle.standardError.write(Data("smoo: \(e.message)\n".utf8))
    }
    exit(e.exit.rawValue)
} catch let e as StoreError {
    let exitCode: ExitCode
    if case .revisionConflict = e { exitCode = .conflict } else { exitCode = .failure }
    let code: String
    switch e {
    case .revisionConflict: code = "config.revision_conflict"
    case .invalidPlan: code = "plan.invalid"
    case .unsupportedSchema: code = "config.unsupported_schema"
    case .io: code = "config.io"
    case .corrupt: code = "store.corrupt"
    }
    var issues: [String] = []
    if case .invalidPlan(let list) = e { issues = list.map(\.message) }
    if wantsJSON { Output.json(["error": ["code": code, "message": e.description, "issues": issues] as [String: Any]]) } else {
        FileHandle.standardError.write(Data("smoo: \(e.description)\n".utf8))
    }
    exit(exitCode.rawValue)
} catch {
    if wantsJSON { Output.json(["error": ["code": "internal", "message": "\(error)"]]) } else {
        FileHandle.standardError.write(Data("smoo: \(error)\n".utf8))
    }
    exit(ExitCode.failure.rawValue)
}
