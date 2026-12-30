#if os(Windows)
import WinSDK
#else
import CryptoKit
#endif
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
        if let n = any as? NSNumber {
            let value = n.doubleValue
            guard value == 0 || value == 1 else { return value }
            // Bool also bridges to NSNumber (0/1). Preserve the JSON type without requiring CoreFoundation.
            guard let json = try? JSONSerialization.data(withJSONObject: n, options: .fragmentsAllowed) else { return nil }
            return try? JSONDecoder().decode(Double.self, from: json)
        }
        if let s = any as? String { return Double(s) }
        return nil
    }

    static func window(_ any: Any?) -> WindowReading? {
        guard let w = any as? [String: Any], let used = number(w["usedPercent"]), (0...100).contains(used) else { return nil }
        let minutes = number(w["windowDurationMins"]).flatMap { Int32(exactly: $0) }.flatMap { $0 > 0 ? Int($0) : nil }
        let resets = number(w["resetsAt"]).flatMap { (0...253_402_300_799).contains($0) ? Date(timeIntervalSince1970: $0) : nil }
        return WindowReading(usedPercent: used, windowMinutes: minutes, resetsAt: resets)
    }

    public static func tag(_ value: String?, salt: String) -> String? {
        #if os(Windows)
        // A quota-only status call supplies no install salt and does not need any identifier.
        guard !salt.isEmpty, let value, !value.isEmpty,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        var bytes = Array((salt + ":" + value).utf8)
        guard let size = ULONG(exactly: bytes.count) else { return nil }
        var algorithm: BCRYPT_ALG_HANDLE?
        let opened = "SHA256".withCString(encodedAs: UTF16.self) { BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0) }
        guard opened == 0, let algorithm else { return nil }
        defer { _ = BCryptCloseAlgorithmProvider(algorithm, 0) }
        var digest = [UInt8](repeating: 0, count: 32)
        guard BCryptHash(algorithm, nil, 0, &bytes, size, &digest, 32) == 0 else { return nil }
        #else
        guard let value, !value.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data((salt + ":" + value).utf8))
        #endif
        return digest.prefix(5).map { String(format: "%02x", $0) }.joined()
    }

    // Only protocol categories may cross the Windows preview's JSON/UI boundary. An unknown provider
    // string (including a bucket name) is not an identifier we need to expose.
    private static func category(_ any: Any?, allowed: Set<String>) -> String? {
        guard let value = any as? String else { return nil }
        #if os(Windows)
        return allowed.contains(value) ? value : "unknown"
        #else
        return value
        #endif
    }
    private static let accountTypes: Set<String> = ["apiKey", "chatgpt", "amazonBedrock", "gcp"]
    private static let planTypes: Set<String> = [
        "free", "go", "plus", "pro", "prolite", "promax", "team", "self_serve_business_prolite", "self_serve_business_usage_based",
        "business", "ent26", "hc_consumption", "law", "finserv", "enterprise_cbp_automation", "enterprise_cbp_usage_based",
        "enterprise", "edu", "edu_plus", "edu_pro", "sci", "sci_plus", "unknown",
    ]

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
        let snapshotPlan = snapshot["planType"] as? String, loginPlan = acct?["planType"] as? String
        let snapshotID = result["accountId"] as? String
        #if os(Windows)
        // Only the usage backend's owner identifies the pool. Never use email, userId, a plan
        // name or another plausible-looking field as a fallback. Contradictory evidence cannot authorize.
        let routingID = (account?["workspaceRouting"] as? [String: Any])?["chatgptAccountId"] as? String
        let sameOwner = routingID == nil || routingID == snapshotID
        let samePlan = snapshotPlan == nil || loginPlan == nil || snapshotPlan == loginPlan
        // In 0.180 the backend's accountId alone is NOT validated. Codex returns a non-null
        // ordinaryUsageAllowed only after matching both backend account and user to active auth.
        // A real false can identify exhaustion; it can never authorize an opening. Numeric 0/1 cannot stand in.
        let allowed = (result["ordinaryUsageAllowed"] as? NSNumber).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
            .flatMap { try? JSONDecoder().decode(Bool.self, from: $0) }
        let accountTag = allowed != nil && acct?["type"] as? String == "chatgpt" && sameOwner && samePlan ? tag(snapshotID, salt: salt) : nil
        #else
        let accountTag = tag(snapshotID, salt: salt)
        let allowed = result["ordinaryUsageAllowed"] as? Bool
        #endif
        return QuotaReading(readAt: readAt, short: short, weekly: weekly,
                            ordinaryUsageAllowed: allowed,
                            limitReached: reached,
                            planType: category(snapshotPlan ?? loginPlan, allowed: planTypes),
                            accountType: category(acct?["type"], allowed: accountTypes),
                            accountTag: accountTag,
                            pool: sanitizedPool(pool))
    }

    private static func sanitizedPool(_ pool: String?) -> String? {
        #if os(Windows)
        return pool.map { $0 == "codex" ? $0 : "other" }
        #else
        return pool
        #endif
    }

    public static func account(_ result: [String: Any]?) -> AccountSummary {
        let acct = result?["account"] as? [String: Any]
        return AccountSummary(type: category(acct?["type"], allowed: accountTypes), planType: category(acct?["planType"], allowed: planTypes),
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
        try readSeries(runtime: runtime, salt: salt, clientVersion: clientVersion, count: count, timeout: timeout) {
            Thread.sleep(forTimeInterval: interval)
        }
    }

    static func readSeries(runtime: CodexRuntime, salt: String, clientVersion: String, count: Int,
                           timeout: TimeInterval = 20, waitForNext: () throws -> Void) throws -> [CodexStatus] {
        #if os(Windows)
        let client = try AppServerClient(executable: URL(fileURLWithPath: runtime.path),
                                         environment: CodexExecSender.subscriptionEnvironment(ProcessInfo.processInfo.environment))
        #else
        let client = try AppServerClient(executable: URL(fileURLWithPath: runtime.path))
        #endif
        defer { client.close() }
        _ = try client.request("initialize", params: [
            "clientInfo": ["name": clientName, "title": "5hSmoo", "version": clientVersion],
        ], timeout: timeout)
        try client.notify("initialized")
        #if !os(Windows)
        let account = try? client.request("account/read", params: ["refreshToken": false], timeout: timeout)
        #endif
        var out: [CodexStatus] = []
        for i in 0..<max(1, count) {
            if i > 0 { try waitForNext() }
            #if os(Windows)
            // Account kind and plan must be fresh for *each* preflight reading, just like accountId
            // (which comes only from this usage snapshot; never substitute account/read.userId or email).
            let account = try client.request("account/read", params: ["refreshToken": false], timeout: timeout)
            #endif
            // excludeResetCreditDetails: background-style read; supportsLunaReserve deliberately omitted.
            let limits = try client.request("account/rateLimits/read", params: ["excludeResetCreditDetails": true], timeout: timeout)
            let reading = CodexParsing.reading(rateLimits: limits, account: account, readAt: Date(), salt: salt)
            out.append(CodexStatus(reading: reading, account: CodexParsing.account(account)))
        }
        return out
    }
}
