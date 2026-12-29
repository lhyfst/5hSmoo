import Dispatch
import Foundation
import QWSCore

/// Result of handing off the message. Neither receipt says that the task finished.
public enum ContinuationReceipt: Equatable, Sendable {
    case started(turnId: String)
    case queued
}

public protocol ThreadGateway: AnyObject, Sendable {
    /// Recent, non-archived threads visible to the current account, newest first, last turn included.
    func listCandidates(since: Date, maxThreads: Int) throws -> (threads: [ThreadCandidate], incomplete: Bool)
    func lastTurn(threadId: String) throws -> ThreadCandidate?
    /// Preserve the original thread's permissions and recheck both the sending account and the local grant.
    func startContinuation(threadId: String, text: String, clientMessageId: String, account: (tag: String, salt: String),
                           authorize: () -> Bool) throws -> ContinuationReceipt
}

/// The guard was revoked before turn/start or queue; no continuation was sent.
struct ContinuationCancelled: Error {}

public final class LiveThreadGateway: ThreadGateway, @unchecked Sendable {
    let runtime: CodexRuntime
    let clientVersion: String
    let maxTurnSeconds: TimeInterval
    let environment: [String: String]

    public init(runtime: CodexRuntime, clientVersion: String, maxTurnSeconds: TimeInterval = 6 * 3600,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.runtime = runtime
        self.clientVersion = clientVersion
        self.maxTurnSeconds = maxTurnSeconds
        self.environment = CodexExecSender.subscriptionEnvironment(environment)
    }

    private func session() throws -> ContinuationClient {
        let c = try ContinuationClient(executable: URL(fileURLWithPath: runtime.path), environment: environment)
        _ = try c.request("initialize", params: [
            "clientInfo": ["name": CodexStatusReader.clientName, "title": "5hSmoo", "version": clientVersion],
        ])
        try c.notify("initialized")
        return c
    }

    private static let keptSessions = DispatchGroup()
    /// Keep the Windows worker (and therefore its process tree) owned until every directly started app-server closes.
    public static func finishOwnedSessions() { keptSessions.wait() }

    private static let sources = ["cli", "vscode", "appServer"]
    // Do not set cwd here: on Windows the tray's launch directory isn't the thread's workspace.
    private var threadFilter: [String: Any] {
        ["currentAccountOnly": true, "archived": false, "useStateDbOnly": true,
         "modelProviders": ["openai"], "sourceKinds": Self.sources]
    }

    public func listCandidates(since: Date, maxThreads: Int) throws -> (threads: [ThreadCandidate], incomplete: Bool) {
        let c = try session()
        defer { c.close() }
        var out: [ThreadCandidate] = []
        var cursor: String?
        for _ in 0..<10 {
            var params = threadFilter
            params["limit"] = 50; params["sortKey"] = "updated_at"; params["sortDirection"] = "desc"
            if let cursor { params["cursor"] = cursor }
            let page = try c.request("thread/list", params: params, timeout: 30)
            guard let threads = page["data"] as? [[String: Any]] else { throw AppServerError.malformed("thread/list") }
            for thread in threads {
                if let updated = ThreadParsing.date(thread["updatedAt"]), updated < since { return (out, false) }
                guard let id = thread["id"] as? String, !id.isEmpty else { continue }
                if out.count >= maxThreads { return (out, true) }
                out.append(try candidate(thread: thread, client: c, id: id))
            }
            cursor = page["nextCursor"] as? String
            if cursor == nil { return (out, false) }
            if out.count >= maxThreads { break }
        }
        return (out, true)
    }

    public func lastTurn(threadId: String) throws -> ThreadCandidate? {
        let c = try session()
        defer { c.close() }
        var params = threadFilter
        params["includedThreadIds"] = [threadId]
        let page = try c.request("thread/list", params: params, timeout: 30)
        guard let thread = (page["data"] as? [[String: Any]])?.first(where: { ($0["id"] as? String) == threadId }) else { return nil }
        return try candidate(thread: thread, client: c, id: threadId)
    }

    private func candidate(thread: [String: Any], client c: ContinuationClient, id: String) throws -> ThreadCandidate {
        let turns = try c.request("thread/turns/list", params: ["threadId": id, "limit": 1, "itemsView": "notLoaded"], timeout: 30)
        guard let rows = turns["data"] as? [[String: Any]] else { throw AppServerError.malformed("thread/turns/list") }
        let last = rows.first
        let status = thread["status"] as? [String: Any]
        let type = status?["type"] as? String
        let cwd = ThreadParsing.workspace(thread["cwd"] as? String)
        let nonInteractive = !Self.sources.contains(thread["source"] as? String ?? "") || thread["parentThreadId"] as? String != nil
            || (thread["ephemeral"] as? Bool ?? false) || thread["modelProvider"] as? String != "openai" || cwd == nil
        return ThreadCandidate(threadId: id, cwd: cwd, lastTurnId: last?["id"] as? String,
                               lastTurnStatus: last?["status"] as? String, lastTurnError: ThreadParsing.errorCode(last?["error"]),
                               lastTurnEndedAt: ThreadParsing.date(last?["completedAt"]),
                               busy: (type != "idle" && type != "notLoaded") || !((status?["activeFlags"] as? [String]) ?? []).isEmpty,
                               archived: thread["archived"] as? Bool ?? false, nonInteractive: nonInteractive)
    }

    public func startContinuation(threadId: String, text: String, clientMessageId: String, account: (tag: String, salt: String),
                                  authorize: () -> Bool) throws -> ContinuationReceipt {
        let c = try session()
        do {
            // An independent preflight connection might not share this app-server's login.
            let login = try c.request("account/read", params: ["refreshToken": false])
            let limits = try c.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true])
            let r = CodexParsing.reading(rateLimits: limits, account: login, readAt: Date(), salt: account.salt)
            guard r.accountType == "chatgpt", r.planType == "plus", r.pool == "codex", r.accountTag == account.tag,
                  r.ordinaryUsageAllowed == true, !r.limitReached, authorize() else { throw ContinuationCancelled() }
            do {
                // No model/cwd/sandbox/approval/config overrides, and no history hydration.
                let reply = try c.request("thread/resume", params: ["threadId": threadId, "excludeTurns": true], timeout: 60)
                guard (reply["thread"] as? [String: Any])?["id"] as? String == threadId,
                      reply["modelProvider"] as? String == "openai" else { throw ContinuationCancelled() }
            } catch AppServerError.rpc("-32600", "active writer") {
                c.close()
                // The official queue accepts names as well as IDs: never let it resolve a name to another thread.
                guard UUID(uuidString: threadId) != nil, authorize() else { throw ContinuationCancelled() }
                let output = try BoundedProcess.run(executable: runtime.path, arguments: ["queue", "--thread", threadId, "--message", text],
                                                    environment: environment, currentDirectory: nil, timeout: 60)
                guard !output.timedOut else { throw AppServerError.timeout("queue") }
                // Loss of the CLI connection is not proof a message was never enqueued. Never retry it.
                guard output.status == 0 else { throw AppServerError.closed }
                return .queued
            }
            guard authorize() else { throw ContinuationCancelled() }
            let started = try c.request("turn/start", params: [
                "threadId": threadId, "input": [["type": "text", "text": text]], "clientUserMessageId": clientMessageId,
            ], timeout: 60)
            guard let turn = started["turn"] as? [String: Any], let turnId = turn["id"] as? String, !turnId.isEmpty else {
                throw AppServerError.malformed("turn/start")
            }
            let limit = maxTurnSeconds
            Self.keptSessions.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { Self.keptSessions.leave() }
                _ = c.waitForTurnCompleted(threadId: threadId, turnId: turnId, timeout: limit)
                c.close()
            }
            return .started(turnId: turnId)
        } catch {
            c.close()
            throw error
        }
    }
}

/// JSON-RPC on the continuation channel: reads plus thread/resume and turn/start, never approval grants.
public final class ContinuationClient: @unchecked Sendable {
    public static let allowedMethods: Set<String> = ["initialize", "account/read", "account/rateLimits/read", "thread/list", "thread/turns/list", "thread/resume", "turn/start"]

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var buffer = Data()
    private var responses: [Int: [String: Any]] = [:]
    private var waiters: [Int: DispatchSemaphore] = [:]
    private var nextID = 1
    private var eof = false, didClose = false
    private struct Turn: Hashable { let thread: String; let id: String }
    private var completedTurns = Set<Turn>()
    private let completion = DispatchSemaphore(value: 0)

    public init(executable: URL, arguments: [String] = ["app-server"], environment: [String: String]? = nil) throws {
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw AppServerError.launchFailed("进程无法启动") }
        let output = stdoutPipe.fileHandleForReading
        #if os(Windows)
        WindowsPipeReader.start(output, process: process, whileOpen: { [weak self] in self?.isOpen == true }, ingest: { [weak self] in self?.ingest($0) })
        #else
        output.readabilityHandler = { [weak self] h in self?.ingest(h.availableData) }
        #endif
    }

    deinit { close() }

    private var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return !didClose && !eof }

    public func request(_ method: String, params: [String: Any]? = nil, timeout: TimeInterval = 20) throws -> [String: Any] {
        guard Self.allowedMethods.contains(method) else { throw AppServerError.methodNotAllowed(method) }
        let sem = DispatchSemaphore(value: 0)
        lock.lock()
        guard !eof, !didClose else { lock.unlock(); throw AppServerError.closed }
        let id = nextID; nextID += 1
        waiters[id] = sem
        lock.unlock()
        defer { lock.lock(); waiters[id] = nil; responses[id] = nil; lock.unlock() }
        var message: [String: Any] = ["id": id, "method": method]
        if let params { message["params"] = params }
        try send(message)
        guard sem.wait(timeout: .now() + timeout) == .success else { throw AppServerError.timeout(method) }
        lock.lock(); let response = responses.removeValue(forKey: id); lock.unlock()
        guard let response else { throw AppServerError.closed }
        if let error = response["error"] as? [String: Any] {
            let code = (error["code"] as? Int32).map(String.init) ?? "?"
            let raw = error["message"] as? String
            // Only the original thread's known writer conflict qualifies. Never retain raw error text.
            let threadId = params?["threadId"] as? String
            let writer = method == "thread/resume" && code == "-32600" && threadId.map { raw == "thread \($0) already has an active writer" } == true
            throw AppServerError.rpc(code: code, message: writer ? "active writer" : "")
        }
        guard let result = response["result"] as? [String: Any] else { throw AppServerError.malformed(method) }
        return result
    }

    public func notify(_ method: String) throws {
        guard method == "initialized" else { throw AppServerError.methodNotAllowed(method) }
        try send(["method": method])
    }

    /// Returns false on EOF or timeout; a terminal notification releases the process, not a claim of task success.
    public func waitForTurnCompleted(threadId: String, turnId: String, timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + timeout
        while true {
            lock.lock()
            let done = completedTurns.contains(Turn(thread: threadId, id: turnId)), closed = eof || didClose
            lock.unlock()
            if done || closed { return done }
            if completion.wait(timeout: deadline) == .timedOut { return false }
        }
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
        if process.isRunning {
            process.terminate()
            let deadline = DispatchTime.now() + 3
            while process.isRunning && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            #if !os(Windows)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            #endif
        }
        try? stdinPipe.fileHandleForWriting.close()
    }

    private func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        writeLock.lock(); defer { writeLock.unlock() }
        guard isOpen else { throw AppServerError.closed }
        do { try stdinPipe.fileHandleForWriting.write(contentsOf: data) } catch { throw AppServerError.closed }
    }

    private func ingest(_ data: Data) {
        lock.lock()
        if data.isEmpty {
            eof = true
            let pending = waiters; waiters.removeAll()
            lock.unlock()
            pending.values.forEach { $0.signal() }
            completion.signal()
            return
        }
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer.subdata(in: buffer.startIndex..<nl))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        lock.unlock()
        for line in lines {
            guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let method = obj["method"] as? String
            if let id = obj["id"] as? Int, method == nil {
                lock.lock()
                let w = waiters.removeValue(forKey: id)
                if w != nil { responses[id] = obj }
                lock.unlock()
                w?.signal()
            } else if method != nil, let id = obj["id"] {
                // Decline every server-initiated request (including all approvals); never send a positive result.
                try? send(["id": id, "error": ["code": -32601, "message": "declined by 5hSmoo auto-continue"]])
            } else if method == "turn/completed", let params = obj["params"] as? [String: Any], let thread = params["threadId"] as? String,
                      let turn = params["turn"] as? [String: Any], let id = turn["id"] as? String {
                lock.lock(); completedTurns.insert(Turn(thread: thread, id: id)); lock.unlock()
                completion.signal()
            }
        }
    }
}
