import Foundation
import QWSCore
import QWSCodex

/// Project only quota fields. No account tags, arbitrary server messages, paths or prior readings
/// can enter the output. Each invocation reads independently and does not persist anything.
func status(offline: Bool) -> Reply {
    func report(_ reading: QuotaReading? = nil, error: String? = nil, code: String? = nil) -> Reply {
        let iso = ISO8601DateFormatter() // UTC, with an explicit Z
        func window(_ w: WindowReading?) -> Any {
            guard let w else { return NSNull() }
            return ["usedPercent": w.usedPercent, "windowMinutes": w.windowMinutes as Any? ?? NSNull(),
                    "resetsAt": w.resetsAt.map(iso.string(from:)) as Any? ?? NSNull()] as Object
        }
        var fields: Object = ["offline": offline, "source": reading == nil ? "none" : "live",
                              "readError": error as Any? ?? NSNull(), "automation": ["scope": "status", "canSend": false] as Object]
        var text: String
        if let reading {
            fields["reading"] = ["readAt": iso.string(from: reading.readAt), "short": window(reading.short), "weekly": window(reading.weekly)] as Object
            func describe(_ w: WindowReading?) -> String {
                guard let w else { return tr("无数据", "not reported") }
                let reset = w.resetsAt.map(iso.string(from:)) ?? tr("未知", "unknown")
                return tr("已用 \(w.usedPercent)%；刷新 \(reset)", "\(w.usedPercent)% used; resets \(reset)")
            }
            text = tr("Codex 实时额度", "Live Codex quota") + "\n" + tr("短窗：", "Short: ") + describe(reading.short)
                + "\n" + tr("周窗：", "Weekly: ") + describe(reading.weekly)
        } else {
            fields["reading"] = NSNull()
            text = error ?? tr("离线：未读取 Codex，也不显示缓存。", "Offline: Codex was not contacted. No cached reading is shown.")
        }
        if let code, let error { fields["error"] = ["code": code, "message": error] }
        return Reply(fields, text, code: error == nil ? 0 : 4)
    }
    guard !offline else { return report() }
    let config: AppConfig
    do { config = try makeStore().load() }
    catch { return report(error: tr("无法读取本地配置；未启动 Codex。", "Local configuration is unavailable; Codex was not started."), code: "config.unavailable") }
    guard let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first else {
        return report(error: tr("未找到 Codex。请将 QWS_CODEX 设为可信 Codex 原生 .exe 的绝对路径（非 .cmd）。", "Codex not found. Set QWS_CODEX to the absolute path of your trusted native Codex .exe (not .cmd)."), code: "codex.unavailable")
    }
    let reading: QuotaReading
    do {
        reading = try CodexStatusReader.read(runtime: runtime, salt: "", clientVersion: QWSVersion.display, timeout: 8).reading
    } catch {
        // The raw error can contain arbitrary provider text. Do not print or persist it.
        return report(error: tr("无法读取实时额度。请确认 Codex 已登录，且 QWS_CODEX 指向可信原生 .exe。", "Live quota unavailable. Check your Codex login and that QWS_CODEX points to a trusted native .exe."), code: "codex.read_failed")
    }
    let windows = [reading.short, reading.weekly].compactMap { $0 }
    guard reading.pool == "codex", !windows.isEmpty,
          windows.allSatisfy({ (0...100).contains($0.usedPercent) && ($0.windowMinutes ?? 0) > 0 }) else {
        return report(error: tr("Codex 未返回可显示的额度窗口。", "Codex did not return usable quota windows."), code: "codex.no_quota")
    }
    return report(reading)
}
