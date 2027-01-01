import Foundation
import QWSCore
#if os(Windows)
import WinSDK
#endif

private func run(_ raw: [String]) throws -> Reply {
    var args = raw
    let jsonCount = args.filter { $0 == "--json" }.count
    guard jsonCount <= 1 else { throw CLIError.duplicate }
    if let i = args.firstIndex(of: "--json") {
        if i > 0, ["--name", "--blocks", "--open", "--continue-at", "--expect-revision", "--profile", "--mode", "--hours", "--continuation", "--missed", "--resume"].contains(args[i - 1]) {
            throw CLIError.missingValue
        }
        args.remove(at: i)
    }
    let command = args.isEmpty ? "help" : args.removeFirst()
    switch command {
    case "version", "--version", "-V":
        guard args.isEmpty else { throw CLIError.unexpected }
        return Reply(["version": QWSVersion.display], QWSVersion.display)
    case "help", "--help", "-h":
        guard args.isEmpty else { throw CLIError.unexpected }
        let help = """
        smoo — 5hSmoo for Windows \(QWSVersion.display)
        \(tr("查看 Codex 额度，编辑本地计划，分别授权自动开窗和续跑。两项默认关闭。", "Read Codex quota, edit local plans, and separately authorize scheduled openings and continuation. Both permissions default to off."))

        smoo version | help
        smoo status [--offline]
        smoo plan show
        smoo plan preview|apply [--blocks HH:mm-HH:mm,...|none] [--open HH:mm,...|none]
                                [--continue-at HH:mm,...|none] [--new] [--name NAME] [--expect-revision N]
        smoo plan preview|apply --mode automatic [--hours all|22:00-06:00] --continuation on|off
                                --expect-revision N [--confirm]
        smoo plan preview|apply --mode scheduled --missed delay|skip --resume marked|every
                                --continuation on|off --expect-revision N [--confirm] [--profile ID] [--open ...]
        smoo plan recommend [--blocks HH:mm-HH:mm,...]
        smoo profile list
        smoo profile use <ID|NAME> [--expect-revision N]
        smoo automation show|on|off [--expect-revision N] [--confirm] [--automatic]
        smoo continue show|on|off [--expect-revision N] [--confirm]
        smoo settings keep-awake show|on|off [--expect-revision N]
        smoo scheduler run

        \(tr("所有命令可加 --json；QWS_LANG=en 可切换英文。status 绝不发送消息；离线模式不读取 Codex，也不显示缓存。", "Add --json to any command. Set QWS_LANG=zh for Chinese. Status never sends a message; offline mode skips Codex and never shows cached quota."))
        \(tr("--open 指每天的开窗时刻，不是刷新时刻。--continue-at 只能标记其中的时刻。none 表示清空；省略标记时，保留仍在计划内的标记。", "--open sets daily opening times, not reset times. --continue-at marks a subset of those openings. Use none to clear a list; omitted marks are kept for openings still in the plan."))
        \(tr("preview 和 recommend 不写入。不带 --mode 的 apply 只保存计划。指定 --mode 时 apply 还将更新续跑授权，必须加 --confirm --expect-revision N，总开关不变。", "Preview and recommend write nothing. Apply without --mode saves the plan only. With --mode, apply also sets continuation consent and requires --confirm --expect-revision N. The master switch is unchanged."))
        \(tr("自动开窗无需计划；--hours 只限制续跑，可跨午夜。定时开窗可同时编辑方案；delay 允许补开，若开启续跑则包括符合范围的延迟开窗。every 不改动原标记。", "Automatic mode needs no plan. --hours only restricts continuation and can cross midnight. Scheduled mode accepts plan edits. Delay includes eligible delayed openings in continuation when enabled. Every preserves individual marks."))
        \(tr("--new --name NAME 从空白新建独立方案，apply 时才切换；否则编辑当前方案。", "Use --new --name NAME to start a separate blank plan and switch only on apply. Otherwise edit the active plan."))
        \(tr("automation on 允许本机按已保存方式用当前登录的合资格个人 Plus 账号开窗；首次无方案可加 --automatic。continue on 另行允许按上述范围向因五小时额度中断的原对话发送「继续」。自动、延迟或每次开窗授权需加 --confirm --expect-revision N。单独开启续跑不会发送。", "Automation on allows requests under the saved mode for the currently signed-in eligible personal Plus account. Add --automatic for a new installation without a plan. Continue on separately allows resuming conversations interrupted by the five-hour limit within the selected scope. Automatic, delayed or every-opening grants require --confirm --expect-revision N. Continuation alone does not send."))
        \(tr("保持托盘运行即可调度。scheduler run 是托盘的子进程命令，需要父进程保持标准输入管道打开。", "Keep the tray running for scheduled actions. Scheduler run is the tray worker and requires its parent to keep a stdin pipe open."))
        \(tr("示例（含空格的值用双引号）：", "Examples (quote values containing spaces):"))
          smoo plan preview --blocks "08:00-12:00, 13:00-18:00" --open "05:00, 10:00" --continue-at 10:00
          smoo profile use standard-day
        """
        return Reply(["version": QWSVersion.display, "help": help], help)
    case "status":
        guard args.isEmpty || args == ["--offline"] else { throw CLIError.unexpected }
        return status(offline: !args.isEmpty)
    case "plan": return try plan(args)
    case "profile": return try profileCommand(args)
    case "automation": return try grantCommand(.opening, args)
    case "continue": return try grantCommand(.continuation, args)
    case "settings": return try settingsCommand(args)
    case "scheduler": return try runWindowsScheduler(args)
    case "anchor":
        throw CLIError(2, "windows.unsupported", tr("Windows 不提供手动开窗命令。", "Manual opening is not available on Windows."))
    default:
        throw CLIError(2, "usage.unknown_command", tr("未知命令，请运行 smoo help。", "Unknown command. Run smoo help."))
    }
}

L10n.current = L10n.resolve(stored: nil)
let raw = Array(CommandLine.arguments.dropFirst())
let response: Reply
do { response = try run(raw) }
catch let error as CLIError { response = error.reply }
catch let error as StoreError { response = CLIError(store: error).reply }
catch { response = CLIError(1, "internal", tr("操作失败。", "Operation failed.")).reply }
let code = response.write(json: raw.contains("--json"))
#if os(Windows)
ExitProcess(UInt32(code))
#else
exit(code)
#endif
