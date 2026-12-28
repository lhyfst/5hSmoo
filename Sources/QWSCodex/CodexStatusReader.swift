import CryptoKit
import Foundation
import QWSCore

/// Sanitized account summary: never contains email, names, ids or tokens.
public struct AccountSummary: Codable, Equatable, Sendable {
    public var type: String?
    public var planType: String?
    public var requiresOpenaiAuth: Bool?
}

public struct CodexStatus: Sendable {
    public var reading: QuotaReading
    public var account: AccountSummary
}

public enum CodexParsing {
    static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    static func window(_ any: Any?) -> WindowReading? {
        guard let w = any as? [String: Any], let used = number(w["usedPercent"]) else { return nil }
        let minutes = number(w["windowDurationMins"]).map { Int($0) }
        let resets = number(w["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
        return WindowReading(usedPercent: used, windowMinutes: minutes, resetsAt: resets)
    }

    public static func tag(_ value: String?, salt: String) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data((salt + ":" + value).utf8))
        return digest.prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    /// Builds a reading from `account/rateLimits/read` (+ optional `account/read`) results.
    /// Picks the `codex` bucket of `rateLimitsByLimitId`. When the multi-bucket map exists but has no `codex`
    /// bucket, the answer is about other pools only and the legacy single-bucket field is NOT used as a fallback
    /// (review 12-26 v2). The legacy shape without a bucket map is still accepted; its own `limitId` names the pool
    /// when present, so an explicit `other` there is not mistaken for the Codex pool.
    public static func reading(rateLimits result: [String: Any], account: [String: Any]?, readAt: Date, salt: String) -> QuotaReading {
        let byID = result["rateLimitsByLimitId"] as? [String: Any]
        let legacy = result["rateLimits"] as? [String: Any]
        let snapshot: [String: Any]
        let pool: String?
        if let byID, !byID.isEmpty {
            if let codex = byID["codex"] as? [String: Any] {
                snapshot = codex
                pool = "codex"
            } else {
                let other = byID.keys.sorted().first { byID[$0] is [String: Any] }
                snapshot = other.flatMap { byID[$0] as? [String: Any] } ?? [:]
                pool = other ?? "other"
            }
        } else if let legacy {
            snapshot = legacy
            pool = (legacy["limitId"] as? String) ?? "codex"
        } else {
            snapshot = [:]
            pool = nil
        }
        let windows = [window(snapshot["primary"]), window(snapshot["secondary"])].compactMap { $0 }
        let (short, weekly) = QuotaReading.assign(windows: windows)
        let reached = snapshot["rateLimitReachedType"].map { !($0 is NSNull) } ?? false
        let acct = account?["account"] as? [String: Any]
        return QuotaReading(readAt: readAt, short: short, weekly: weekly,
                            ordinaryUsageAllowed: result["ordinaryUsageAllowed"] as? Bool,
                            limitReached: reached,
                            planType: (snapshot["planType"] as? String) ?? (acct?["planType"] as? String),
                            accountType: acct?["type"] as? String,
                            accountTag: tag(result["accountId"] as? String, salt: salt),
                            pool: pool)
    }

    public static func account(_ result: [String: Any]?) -> AccountSummary {
        let acct = result?["account"] as? [String: Any]
        return AccountSummary(type: acct?["type"] as? String, planType: acct?["planType"] as? String,
                              requiresOpenaiAuth: result?["requiresOpenaiAuth"] as? Bool)
    }
}

/// Starts `codex app-server`, reads account type and rate limits, and shuts it down. Sends no model request.
public enum CodexStatusReader {
    public static let clientName = "quota_window_scheduler"

    public static func read(runtime: CodexRuntime, salt: String, clientVersion: String, timeout: TimeInterval = 20) throws -> CodexStatus {
        try readSeries(runtime: runtime, salt: salt, clientVersion: clientVersion, count: 1, interval: 0, timeout: timeout)[0]
    }

    /// `count` reads `interval` seconds apart within one app-server session (for floating-reset confirmation).
    public static func readSeries(runtime: CodexRuntime, salt: String, clientVersion: String, count: Int,
                                  interval: TimeInterval, timeout: TimeInterval = 20) throws -> [CodexStatus] {
        let client = try AppServerClient(executable: URL(fileURLWithPath: runtime.path))
        defer { client.close() }
        _ = try client.request("initialize", params: [
            "clientInfo": ["name": clientName, "title": "5hSmoo", "version": clientVersion],
        ], timeout: timeout)
        try client.notify("initialized")
        let account = try? client.request("account/read", params: ["refreshToken": false], timeout: timeout)
        var out: [CodexStatus] = []
        for i in 0..<max(1, count) {
            if i > 0 { Thread.sleep(forTimeInterval: interval) }
            // excludeResetCreditDetails: background-style read; supportsLunaReserve deliberately omitted.
            let limits = try client.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true], timeout: timeout)
            let reading = CodexParsing.reading(rateLimits: limits, account: account, readAt: Date(), salt: salt)
            out.append(CodexStatus(reading: reading, account: CodexParsing.account(account)))
        }
        return out
    }
}
