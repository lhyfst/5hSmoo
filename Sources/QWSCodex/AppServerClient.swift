import Dispatch
import Foundation
#if os(Windows)
import WinSDK

/// Single reader per handle. Reading only already available bytes avoids corelibs waiting for
/// a full buffer; consumers can cancel even when a descendant inherits the pipe's writing end.
internal enum WindowsPipeReader {
    /// nil = closed, empty = still open but no bytes, otherwise a bounded chunk.
    static func next(_ handle: FileHandle, buffer: inout [UInt8]) -> Data? {
        var available: DWORD = 0
        guard PeekNamedPipe(handle._handle, nil, 0, nil, &available, nil) else { return nil }
        guard available > 0 else { return Data() }
        var count: DWORD = 0
        let read = buffer.withUnsafeMutableBytes {
            ReadFile(handle._handle, $0.baseAddress, min(available, DWORD($0.count)), &count, nil)
        }
        return read && count > 0 ? Data(buffer.prefix(Int(count))) : nil
    }

    /// Delivers all available bytes before EOF (one final empty Data), including for fast-exiting children.
    static func start(_ handle: FileHandle, process: Process? = nil, whileOpen: @escaping @Sendable () -> Bool,
                      ingest: @escaping @Sendable (Data) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var buffer = [UInt8](repeating: 0, count: 8192)
            var postExitDeadline: DispatchTime?
            // Observe the child itself; Foundation's termination notification can lag if a
            // descendant inherits a handle. Our synchronization-only handle is never used to kill.
            let child = process.flatMap { OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: $0.processIdentifier)) }
            defer { if let child { CloseHandle(child) } }
            while whileOpen() {
                if postExitDeadline == nil, process?.isRunning == false || child.map({ WaitForSingleObject($0, 0) == WAIT_OBJECT_0 }) == true {
                    postExitDeadline = .now() + 1
                }
                if let end = postExitDeadline, DispatchTime.now() >= end { break }
                guard let data = next(handle, buffer: &buffer) else { break }
                if !data.isEmpty { ingest(data) }
                else if postExitDeadline != nil { break } // Checked *after* observing exit and draining pending bytes.
                else { Thread.sleep(forTimeInterval: 0.01) }
            }
            ingest(Data())
        }
    }
}
#endif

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
    #if os(Windows)
    public static let allowedMethods: Set<String> = ["initialize", "account/read", "account/rateLimits/read"]
    #else
    public static let allowedMethods: Set<String> = ["initialize", "account/read", "account/rateLimits/read",
                                                     "thread/list", "thread/turns/list"]
    #endif
    public static let allowedNotifications: Set<String> = ["initialized"]

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var didClose = false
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
        // Do not retain, parse or print diagnostic output; it may contain identity or server text.
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppServerError.launchFailed("进程无法启动")
        }
        let output = stdoutPipe.fileHandleForReading
        #if os(Windows)
        WindowsPipeReader.start(output, process: process, whileOpen: { [weak self] in self?.isOpen == true },
                                ingest: { [weak self] in self?.ingest($0) })
        #else
        output.readabilityHandler = { [weak self] handle in self?.ingest(handle.availableData) }
        #endif
    }

    deinit { close() }

    public func request(_ method: String, params: [String: Any]? = nil, timeout: TimeInterval = 20) throws -> [String: Any] {
        guard AppServerClient.allowedMethods.contains(method) else { throw AppServerError.methodNotAllowed(method) }
        let semaphore = DispatchSemaphore(value: 0)
        lock.lock()
        guard !eof, !didClose else { lock.unlock(); throw AppServerError.closed }
        let id = nextID
        nextID += 1
        waiters[id] = semaphore
        lock.unlock()
        defer { lock.lock(); waiters[id] = nil; responses[id] = nil; lock.unlock() }

        var message: [String: Any] = ["id": id, "method": method]
        if let params { message["params"] = params }
        try send(message)

        if semaphore.wait(timeout: .now() + timeout) == .timedOut { throw AppServerError.timeout(method) }
        lock.lock()
        let response = responses.removeValue(forKey: id)
        lock.unlock()
        guard let response else { throw AppServerError.closed }
        if let error = response["error"] as? [String: Any] {
            // A nonconforming server can put arbitrary text (including identity) in either field.
            let code = (error["code"] as? Int32).map(String.init) ?? "?"
            throw AppServerError.rpc(code: code, message: "")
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

    private var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return !didClose
    }

    public func close() {
        lock.lock()
        guard !didClose else { lock.unlock(); return }
        didClose = true
        lock.unlock()
        #if !os(Windows)
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        #endif
        ingest(Data())
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            // Windows Foundation uses TerminateProcess; no POSIX signals and no unbounded wait.
            let deadline = DispatchTime.now() + 3
            while process.isRunning && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            #if !os(Windows)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            #endif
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
