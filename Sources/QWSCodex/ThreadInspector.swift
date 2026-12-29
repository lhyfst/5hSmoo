import Foundation

/// Status of one Codex conversation, without its content.
/// `title` is held in memory for display only and is never written to disk by this app.
public struct ThreadSummary: Equatable, Sendable {
    public var id: String
    public var title: String?
    public var provider: String?
    public var updatedAt: Date?
    /// `completed` | `interrupted` | `failed` | `inProgress` | nil (no turns)
    public var lastTurnStatus: String?
    /// `codexErrorInfo` code of the last turn, e.g. `usageLimitExceeded`.
    public var lastTurnError: String?
    public var lastTurnAt: Date?

    /// The last turn stopped because the subscription usage limit was reached.
    public var interruptedByUsageLimit: Bool {
        (lastTurnStatus == "failed" || lastTurnStatus == "interrupted") && lastTurnError == "usageLimitExceeded"
    }

    public var isRunning: Bool { lastTurnStatus == "inProgress" }
}

public enum ThreadParsing {
    static func date(_ any: Any?) -> Date? {
        guard let n = CodexParsing.number(any), n.isFinite else { return nil }
        // Seconds since epoch (milliseconds would be > 1e12).
        let seconds = n > 1e12 ? n / 1000 : n
        return (0...253_402_300_799).contains(seconds) ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// Only a local absolute directory can be the original workspace. In particular do not probe a UNC share or
    /// interpret a drive-relative path against the tray's launch directory. Rust can return a verbatim drive path.
    static func workspace(_ raw: String?) -> String? {
        guard let raw, !raw.contains("\0") else { return nil }
        #if os(Windows)
        var path = raw.replacingOccurrences(of: "/", with: "\\")
        if path.hasPrefix(#"\\?\"#) { path = String(path.dropFirst(4)) }
        let bytes = Array(path.utf8.prefix(3))
        guard bytes.count == 3, ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])),
              bytes[1] == 58, bytes[2] == 92, !path.dropFirst(2).contains(":"),
              !path.split(separator: "\\").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        while path.count > 3 && path.hasSuffix("\\") { path.removeLast() }
        return path
        #else
        guard raw.hasPrefix("/") else { return nil }
        return raw
        #endif
    }

    static let maximumTurnDuration: TimeInterval = 10 * 3600

    static func activityInterval(_ turn: [String: Any]) -> DateInterval? {
        guard let start = date(turn["startedAt"]) else { return nil }
        let elapsed = date(turn["completedAt"])?.timeIntervalSince(start)
        let measured = CodexParsing.number(turn["durationMs"]).map { $0 / 1000 }
        let seconds = [measured, elapsed].compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? 0
        return DateInterval(start: start, duration: min(seconds, maximumTurnDuration))
    }

    static func errorCode(_ error: Any?) -> String? {
        guard let err = error as? [String: Any] else { return nil }
        if let info = err["codexErrorInfo"] as? String { return info }
        if let info = err["codexErrorInfo"] as? [String: Any], info.count == 1, let key = info.keys.first {
            // usageLimitExceeded is a string in 0.180. Never interpret an unknown object payload as authorization.
            return key == "usageLimitExceeded" ? "other" : key
        }
        return "message_only"
    }

    /// Display title: the user-set thread name only. The listing may also carry a preview of the first message; it is
    /// never used as a title, shown or stored (review 12-26 v3). Memory only.
    static func title(_ thread: [String: Any]) -> String? {
        guard let raw = (thread["name"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
        let line = raw.split(separator: "\n").first.map(String.init) ?? raw
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 40 ? String(trimmed.prefix(40)) + "…" : trimmed
    }

    public static func summary(thread: [String: Any], lastTurn: [String: Any]?) -> ThreadSummary? {
        guard let id = thread["id"] as? String else { return nil }
        return ThreadSummary(id: id, title: title(thread), provider: thread["modelProvider"] as? String,
                             updatedAt: date(thread["updatedAt"]),
                             lastTurnStatus: lastTurn?["status"] as? String,
                             lastTurnError: errorCode(lastTurn?["error"]),
                             lastTurnAt: date(lastTurn?["completedAt"]) ?? date(lastTurn?["startedAt"]))
    }
}

/// Lists recent conversations and the status of their last turn (read-only, content-free).
public enum ThreadInspector {
    /// When the user worked with Codex: one interval per turn (start … start + duration), last `days` days.
    /// Uses `itemsView: notLoaded`, so no message is ever read. Nothing is stored.
    public static func turnIntervals(runtime: CodexRuntime, clientVersion: String, days: Int = 28,
                                     maxThreads: Int = 100, timeout: TimeInterval = 30) throws -> [DateInterval] {
        let client = try AppServerClient(executable: URL(fileURLWithPath: runtime.path))
        defer { client.close() }
        _ = try client.request("initialize", params: [
            "clientInfo": ["name": CodexStatusReader.clientName, "title": "5hSmoo", "version": clientVersion],
        ], timeout: timeout)
        try client.notify("initialized")
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        let listed = try client.request("thread/list", params: ["limit": maxThreads, "currentAccountOnly": true, "useStateDbOnly": true], timeout: timeout)
        var out: [DateInterval] = []
        for thread in (listed["data"] as? [[String: Any]]) ?? [] {
            guard let id = thread["id"] as? String else { continue }
            if let updated = ThreadParsing.date(thread["updatedAt"]), updated < since { continue }
            var cursor: String?
            for _ in 0..<10 {
                var params: [String: Any] = ["threadId": id, "limit": 100, "itemsView": "notLoaded"]
                if let cursor { params["cursor"] = cursor }
                guard let page = try? client.request("thread/turns/list", params: params, timeout: timeout) else { break }
                var reachedOld = false
                for turn in (page["data"] as? [[String: Any]]) ?? [] {
                    guard let interval = ThreadParsing.activityInterval(turn) else { continue }
                    // An earlier-started turn can still overlap the look-back window.
                    if interval.start < since.addingTimeInterval(-ThreadParsing.maximumTurnDuration) { reachedOld = true; continue }
                    if interval.end >= since { out.append(interval) }
                }
                cursor = page["nextCursor"] as? String
                if cursor == nil || reachedOld { break }
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    public static func recent(runtime: CodexRuntime, clientVersion: String, limit: Int = 20,
                              timeout: TimeInterval = 30) throws -> [ThreadSummary] {
        let client = try AppServerClient(executable: URL(fileURLWithPath: runtime.path))
        defer { client.close() }
        _ = try client.request("initialize", params: [
            "clientInfo": ["name": CodexStatusReader.clientName, "title": "5hSmoo", "version": clientVersion],
        ], timeout: timeout)
        try client.notify("initialized")
        let listed = try client.request("thread/list", params: ["limit": max(1, min(limit, 100)), "useStateDbOnly": true],
                                        timeout: timeout)
        let threads = (listed["data"] as? [[String: Any]]) ?? []
        var out: [ThreadSummary] = []
        for thread in threads {
            guard let id = thread["id"] as? String else { continue }
            let turns = try? client.request("thread/turns/list", params: ["threadId": id, "limit": 1, "itemsView": "notLoaded"],
                                            timeout: timeout)
            let last = (turns?["data"] as? [[String: Any]])?.first
            if let s = ThreadParsing.summary(thread: thread, lastTurn: last) { out.append(s) }
        }
        return out.sorted { ($0.lastTurnAt ?? $0.updatedAt ?? .distantPast) > ($1.lastTurnAt ?? $1.updatedAt ?? .distantPast) }
    }
}
