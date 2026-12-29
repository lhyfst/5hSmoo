import Foundation
import QWSCore
#if os(Windows)
import WinSDK
#endif

// Windows exposes only the read-only Codex adapter and local plan commands. There is no dispatch path.
private func run(_ raw: [String]) throws -> Reply {
    var args = raw
    let jsonCount = args.filter { $0 == "--json" }.count
    guard jsonCount <= 1 else { throw CLIError.duplicate }
    if let i = args.firstIndex(of: "--json") {
        if i > 0, ["--name", "--blocks", "--open", "--expect-revision"].contains(args[i - 1]) {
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
        \(tr("只读查看 Codex 额度、编辑本地计划。不会发送请求开窗或继续对话。", "Read Codex quota and edit local plans. Never opens windows or resumes conversations."))

        smoo version | help
        smoo status [--offline]
        smoo plan show
        smoo plan preview|apply [--blocks HH:mm-HH:mm,...|none] [--open HH:mm,...|none]
                                [--name NAME] [--expect-revision N]
        smoo plan recommend [--blocks HH:mm-HH:mm,...]
        smoo profile list
        smoo profile use <ID|NAME> [--expect-revision N]

        \(tr("所有命令可加 --json；QWS_LANG=en 可切换英文。离线模式不读取 Codex，也不显示缓存。", "Add --json to any command. Set QWS_LANG=zh for Chinese. Offline mode skips Codex and never shows cached quota."))
        \(tr("--open 为每天的开窗时刻，不是刷新时刻。none 表示清空；省略的字段不变。", "--open sets daily opening times, not reset times. Use none to clear a list; omitted fields stay unchanged."))
        \(tr("preview 和按工作时段 recommend 不写入；apply 只保存本地计划，不授权执行。", "Preview and work-hours recommendations write nothing. Apply saves the local plan without authorizing any action."))
        \(tr("示例（含空格的值用双引号）：", "Examples (quote values containing spaces):"))
          smoo plan preview --blocks "08:00-12:00, 13:00-18:00" --open "05:00, 10:00"
          smoo profile use standard-day
        """
        return Reply(["version": QWSVersion.display, "help": help], help)
    case "status":
        guard args.isEmpty || args == ["--offline"] else { throw CLIError.unexpected }
        return status(offline: !args.isEmpty)
    case "plan": return try plan(args)
    case "profile": return try profileCommand(args)
    case "automation", "anchor", "continue":
        throw CLIError(2, "windows.unsupported", tr("Windows 版不支持发送开窗请求或继续对话。", "Windows does not send opening requests or resume conversations."))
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
