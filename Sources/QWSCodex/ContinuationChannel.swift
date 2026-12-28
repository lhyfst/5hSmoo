import Foundation
import QWSCore

/// Talks to the Codex runtime for "continue after recovery" (launch scope 12-26 §2).
/// Separate from the read-only `AppServerClient` on purpose: that client can never write; this one can do exactly
/// two writes — resume a thread and start one turn in it — and nothing else (no thread creation, no config writes,
/// no credit redemption). Server-initiated requests (approvals, input) are declined, so a task that needs a new
/// permission stops instead of being approved by this app.
public protocol ThreadGateway: AnyObject, Sendable {
    /// Recent, non-archived threads visible to the current account, newest first, last turn included.
    /// `incomplete` = more pages existed than were read.
    func listCandidates(since: Date, maxThreads: Int) throws -> (threads: [ThreadCandidate], incomplete: Bool)
    /// The thread's last turn right now (re-check just before sending).
    func lastTurn(threadId: String) throws -> ThreadCandidate?
    /// Resumes the thread without changing its approval or sandbox policy and starts one turn with `text`.
    /// Returns the new turn id when the service accepted it.
    func startContinuation(threadId: String, text: String, clientMessageId: String, authorize: () -> Bool) throws -> String
}

/// The guard was revoked before turn/start or queue; no continuation was sent.
struct ContinuationCancelled: Error {}

public final class LiveThreadGateway: ThreadGateway, @unchecked Sendable {
    let runtime: CodexRuntime
    let clientVersion: String
    /// Keeps each started turn's app-server alive until the turn completes (or this long), so closing our process
    /// does not cut the work short.
    let maxTurnSeconds: TimeInterval
    /// After `codex queue`, how often / how long to look for the turn the owner started.
    let queueLookups: Int
    let queueLookupInterval: TimeInterval

    public init(runtime: CodexRuntime, clientVersion: String, maxTurnSeconds: TimeInterval = 6 * 3600,
                queueLookups: Int = 15, queueLookupInterval: TimeInterval = 2) {
        self.runtime = runtime
        self.clientVersion = clientVersion
        self.maxTurnSeconds = maxTurnSeconds
        self.queueLookups = queueLookups
        self.queueLookupInterval = queueLookupInterval
    }

    private func session() throws -> ContinuationClient {
        let c = try ContinuationClient(executable: URL(fileURLWithPath: runtime.path))
        _ = try c.request("initialize", params: [
            "clientInfo": ["name": CodexStatusReader.clientName, "title": "5hSmoo", "version": clientVersion],
        ])
        try c.notify("initialized")
        return c
    }

    public func listCandidates(since: Date, maxThreads: Int) throws -> (threads: [ThreadCandidate], incomplete: Bool) {
        let c = try session()
        defer { c.close() }
        var out: [ThreadCandidate] = []
        var cursor: String?
        var incomplete = false
        pages: for _ in 0..<10 {
            var params: [String: Any] = ["limit": 50, "currentAccountOnly": true, "archived": false,
                                         "sortKey": "updated_at", "sortDirection": "desc", "useStateDbOnly": true]
            if let cursor { params["cursor"] = cursor }
            let page = try c.request("thread/list", params: params, timeout: 30)
            for thread in (page["data"] as? [[String: Any]]) ?? [] {
                if let updated = ThreadParsing.date(thread["updatedAt"]), updated < since { break pages }
                // Title and preview may come with the listing: never read, shown or stored.
                guard let id = thread["id"] as? String else { continue }
                if out.count >= maxThreads { incomplete = true; break pages }
                out.append(try candidate(thread: thread, client: c, id: id))
            }
            cursor = page["nextCursor"] as? String
            if cursor == nil { break }
            if out.count >= maxThreads { incomplete = true; break }
        }
        return (out, incomplete)
    }

    public func lastTurn(threadId: String) throws -> ThreadCandidate? {
        let c = try session()
        defer { c.close() }
        let page = try c.request("thread/list", params: ["includedThreadIds": [threadId], "currentAccountOnly": true,
                                                         "archived": false, "useStateDbOnly": true], timeout: 30)
        guard let thread = (page["data"] as? [[String: Any]])?.first(where: { ($0["id"] as? String) == threadId }) else { return nil }
        return try candidate(thread: thread, client: c, id: threadId)
    }

    private func candidate(thread: [String: Any], client c: ContinuationClient, id: String) throws -> ThreadCandidate {
        let turns = try? c.request("thread/turns/list", params: ["threadId": id, "limit": 1, "itemsView": "notLoaded"], timeout: 30)
        let last = (turns?["data"] as? [[String: Any]])?.first
        let status = (thread["status"] as? [String: Any])?["type"] as? String
        let flags = ((thread["status"] as? [String: Any])?["activeFlags"] as? [String]) ?? []
        let source = (thread["source"] as? String) ?? ((thread["source"] as? [String: Any]).flatMap { $0.keys.first })
        let nonInteractive = ["exec", "subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther"]
            .contains(source ?? "") || thread["parentThreadId"] as? String != nil || (thread["ephemeral"] as? Bool ?? false)
        return ThreadCandidate(threadId: id, cwd: thread["cwd"] as? String, lastTurnId: last?["id"] as? String,
                               lastTurnStatus: last?["status"] as? String,
                               lastTurnError: ThreadParsing.errorCode(last?["error"]),
                               lastTurnEndedAt: ThreadParsing.date(last?["completedAt"]) ?? ThreadParsing.date(last?["startedAt"]),
                               busy: status == "active" || !flags.isEmpty, archived: false, nonInteractive: nonInteractive)
    }

    public func startContinuation(threadId: String, text: String, clientMessageId: String, authorize: () -> Bool) throws -> String {
        let c = try session()
        do {
            // No approval/sandbox/model/cwd overrides: the thread keeps its original policy.
            do {
                _ = try c.request("thread/resume", params: ["threadId": threadId, "excludeTurns": true], timeout: 60)
            } catch AppServerError.rpc(_, let message) where message.contains("active writer") {
                // The desktop app (or another client) has this thread loaded and owns it: nothing can be started from
                // here. Hand the message to that owner through Codex's own queue instead (real case 12-27).
                c.close()
                return try queueForOwner(threadId: threadId, text: text, authorize: authorize)
            }
            guard authorize() else { throw ContinuationCancelled() }
            let started = try c.request("turn/start", params: [
                "threadId": threadId,
                "input": [["type": "text", "text": text]],
                "clientUserMessageId": clientMessageId,
            ], timeout: 60)
            guard let turn = started["turn"] as? [String: Any], let turnId = turn["id"] as? String else {
                c.close()
                throw AppServerError.malformed("turn/start")
            }
            // Keep this app-server alive until the turn completes, in the background.
            let limit = maxTurnSeconds
            DispatchQueue.global(qos: .utility).async {
                _ = c.waitForTurnCompleted(threadId: threadId, turnId: turnId, timeout: limit)
                c.close()
            }
            return turnId
        } catch {
            c.close()
            throw error
        }
    }

    /// `codex queue --thread <id> --message <text>`: the thread's current owner submits it as the next turn.
    /// Returns the new turn id once the owner has started it (looked up for a short while), else `queued:<message id>`.
    func queueForOwner(threadId: String, text: String, authorize: () -> Bool) throws -> String {
        let before = try? lastTurn(threadId: threadId)?.lastTurnId
        guard authorize() else { throw ContinuationCancelled() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: runtime.path)
        p.arguments = ["queue", "--thread", threadId, "--message", text]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw AppServerError.launchFailed("queue") }
        let deadline = Date().addingTimeInterval(60)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); throw AppServerError.timeout("queue") }
        let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard p.terminationStatus == 0 else { throw AppServerError.rpc(code: "queue_\(p.terminationStatus)", message: "") }
        // "Queued message <id> for thread <id>."
        let queuedId = output.split(separator: " ").dropFirst(2).first.map(String.init) ?? "?"
        for _ in 0..<queueLookups {
            if let now = try? lastTurn(threadId: threadId)?.lastTurnId, now != before { return now }
            Thread.sleep(forTimeInterval: queueLookupInterval)
        }
        return "queued:\(queuedId)"
    }
}

/// Minimal JSON-RPC client for the continuation channel. Allow-list: reads plus `thread/resume` and `turn/start`.
public final class ContinuationClient: @unchecked Sendable {
    public static let allowedMethods: Set<String> = ["initialize", "thread/list", "thread/turns/list", "thread/resume", "turn/start"]

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var responses: [Int: [String: Any]] = [:]
    private var waiters: [Int: DispatchSemaphore] = [:]
    private var nextID = 1
    private var eof = false
    private var completedTurns: Set<String> = []
    private let completion = DispatchSemaphore(value: 0)

    public init(executable: URL, arguments: [String] = ["app-server"]) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.ingest(h.availableData) }
        do { try process.run() } catch { throw AppServerError.launchFailed("进程无法启动") }
    }

    deinit { close() }

    public func request(_ method: String, params: [String: Any]? = nil, timeout: TimeInterval = 20) throws -> [String: Any] {
        guard Self.allowedMethods.contains(method) else { throw AppServerError.methodNotAllowed(method) }
        let sem = DispatchSemaphore(value: 0)
        lock.lock()
        let id = nextID; nextID += 1
        waiters[id] = sem
        let closed = eof
        lock.unlock()
        if closed { throw AppServerError.closed }
        var message: [String: Any] = ["id": id, "method": method]
        if let params { message["params"] = params }
        try send(message)
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock(); waiters[id] = nil; lock.unlock()
            throw AppServerError.timeout(method)
        }
        lock.lock(); let response = responses.removeValue(forKey: id); lock.unlock()
        guard let response else { throw AppServerError.closed }
        if let error = response["error"] as? [String: Any] {
            // Only a known, content-free reason is kept (raw server text may carry paths or ids).
            let raw = (error["message"] as? String) ?? ""
            throw AppServerError.rpc(code: error["code"].map { "\($0)" } ?? "?", message: raw.contains("active writer") ? "active writer" : "")
        }
        return (response["result"] as? [String: Any]) ?? [:]
    }

    public func notify(_ method: String) throws {
        guard method == "initialized" else { throw AppServerError.methodNotAllowed(method) }
        try send(["method": method])
    }

    /// Waits for `turn/completed` of this turn (or the process to end, or the timeout).
    public func waitForTurnCompleted(threadId: String, turnId: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock(); let done = completedTurns.contains(turnId) || eof; lock.unlock()
            if done { return true }
            _ = completion.wait(timeout: .now() + 5)
        }
        return false
    }

    public func close() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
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
            } else if let method, let id = obj["id"] {
                // Approvals and input requests are declined: a task that needs a new permission stops here.
                _ = method
                try? send(["id": id, "error": ["code": -32601, "message": "declined by 5hSmoo auto-continue"]])
            } else if method == "turn/completed",
                      let params = obj["params"] as? [String: Any],
                      let turn = params["turn"] as? [String: Any], let tid = turn["id"] as? String {
                lock.lock(); completedTurns.insert(tid); lock.unlock()
                completion.signal()
            }
        }
    }
}
