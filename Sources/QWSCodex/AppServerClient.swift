import Foundation

public enum AppServerError: Error, CustomStringConvertible, Equatable {
    case methodNotAllowed(String)
    case launchFailed(String)
    case timeout(String)
    case closed
    case rpc(code: String, message: String)
    case malformed(String)

    /// A short code without paths, account details or raw server text — safe for logs.
    public static func code(of error: Error) -> String {
        guard let e = error as? AppServerError else { return "error" }
        switch e {
        case .methodNotAllowed: return "method_not_allowed"
        case .launchFailed: return "launch_failed"
        case .timeout: return "timeout"
        case .closed: return "closed"
        case .rpc(let code, _): return "rpc_\(code)"
        case .malformed: return "malformed"
        }
    }

    public var description: String {
        switch self {
        case .methodNotAllowed(let m): return "出于安全考虑，本程序不调用 \(m)"
        case .launchFailed(let m): return "无法启动 Codex app-server：\(m)"
        case .timeout(let m): return "\(m) 超时"
        case .closed: return "Codex app-server 已退出"
        case .rpc(let code, _): return "Codex 返回错误（代码 \(code)）"
        case .malformed(let m): return "无法解析 Codex 返回：\(m)"
        }
    }
}

/// Minimal newline-delimited JSON-RPC client for `codex app-server` over stdio.
///
/// Read-only by construction: only the methods in `allowedMethods` can be sent. In particular it can
/// never call `account/rateLimitResetCredit/consume`, login/logout, config writes, or start threads/turns.
public final class AppServerClient: @unchecked Sendable {
    /// Read-only methods only. `thread/list` and `thread/turns/list` are used with content-free options
    /// (state DB only; `itemsView: notLoaded`) to see turn status and error codes, never messages.
    public static let allowedMethods: Set<String> = ["initialize", "account/read", "account/rateLimits/read",
                                                     "thread/list", "thread/turns/list"]
    public static let allowedNotifications: Set<String> = ["initialized"]

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var responses: [Int: [String: Any]] = [:]
    private var waiters: [Int: DispatchSemaphore] = [:]
    private var nextID = 1
    private var eof = false

    public init(executable: URL, arguments: [String] = ["app-server"], environment: [String: String]? = nil) throws {
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.ingest(data)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }
        do {
            try process.run()
        } catch {
            throw AppServerError.launchFailed("进程无法启动")
        }
    }

    deinit { close() }

    public func request(_ method: String, params: [String: Any]? = nil, timeout: TimeInterval = 20) throws -> [String: Any] {
        guard AppServerClient.allowedMethods.contains(method) else { throw AppServerError.methodNotAllowed(method) }
        let semaphore = DispatchSemaphore(value: 0)
        lock.lock()
        let id = nextID
        nextID += 1
        waiters[id] = semaphore
        let alreadyClosed = eof
        lock.unlock()
        if alreadyClosed { throw AppServerError.closed }

        var message: [String: Any] = ["id": id, "method": method]
        if let params { message["params"] = params }
        try send(message)

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock(); waiters[id] = nil; lock.unlock()
            throw AppServerError.timeout(method)
        }
        lock.lock()
        let response = responses.removeValue(forKey: id)
        lock.unlock()
        guard let response else { throw AppServerError.closed }
        if let error = response["error"] as? [String: Any] {
            let code = error["code"].map { "\($0)" } ?? "?"
            let text = (error["message"] as? String) ?? "unknown"
            throw AppServerError.rpc(code: code, message: String(text.prefix(200)))
        }
        guard let result = response["result"] as? [String: Any] else {
            if response["result"] is NSNull { return [:] }
            throw AppServerError.malformed("\(method) 缺少 result")
        }
        return result
    }

    public func notify(_ method: String) throws {
        guard AppServerClient.allowedNotifications.contains(method) else { throw AppServerError.methodNotAllowed(method) }
        try send(["method": method])
    }

    public func close() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning && Date() < deadline { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        do {
            try stdinPipe.fileHandleForWriting.write(contentsOf: data)
        } catch {
            throw AppServerError.closed
        }
    }

    private func ingest(_ data: Data) {
        lock.lock()
        if data.isEmpty {
            eof = true
            let pending = waiters
            waiters.removeAll()
            lock.unlock()
            pending.values.forEach { $0.signal() }
            return
        }
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<newline))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        for line in lines { handle(line) }
    }

    private func handle(_ line: Data) {
        guard !line.isEmpty, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let hasMethod = object["method"] != nil
        if let id = object["id"] as? Int, !hasMethod {
            lock.lock()
            let waiter = waiters.removeValue(forKey: id)
            if waiter != nil { responses[id] = object }
            lock.unlock()
            waiter?.signal()
        } else if hasMethod, let id = object["id"] {
            // Server-initiated request (approvals, token refresh, …): decline; we never act on them.
            try? send(["id": id, "error": ["code": -32601, "message": "not supported by 5hSmoo"]])
        }
        // Notifications are ignored.
    }
}
