import Foundation

public enum AnchorTrigger: String, Codable, Sendable {
    /// The background scheduler decided it is time (requires the user's background-request consent).
    case scheduled
    /// The user explicitly asked for one window now (`smoo anchor --yes`).
    case manual
}

public enum AnchorStatus: String, Codable, Sendable {
    /// Recorded before the request is sent; a crash leaves it here (later expired to `abandoned`).
    case sending
    /// Read-back shows a window anchored at the time of our request.
    case confirmed
    /// A window was already started by someone else (other device, the user) around the same time.
    case preempted
    /// The request finished but read-back shows no window started: it did not count toward this pool.
    case notCounted = "not_counted"
    /// The request could not be sent or failed, and no window was started.
    case failed
    /// Sent, but read-back could not tell what happened. Never re-sent automatically within the cap.
    case unverified
    /// A `sending` record older than the in-flight timeout (the process probably died).
    case abandoned
}

/// One open-window attempt. Stores only times, codes and flags — never model output or error text.
public struct AnchorAttempt: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var trigger: AnchorTrigger
    public var reasonCode: String
    public var startedAt: Date
    public var finishedAt: Date?
    /// `ok` | `nonzero` | `timeout` | `launch_failed`
    public var exit: String?
    public var exitCode: Int32?
    /// The command output mentioned a usage/rate limit (classified, raw text not kept).
    public var usageLimitHint: Bool
    public var status: AnchorStatus
    /// The verified refresh time of the window we started (or found).
    public var resetsAt: Date?
    public var verifiedAt: Date?
    /// The refresh target this attempt served (scheduled attempts only).
    public var targetAt: Date?
    /// Short machine note about verification, e.g. `account_changed`.
    public var note: String?
    /// Local opaque account tag the attempt was sent for (to keep statistics per account).
    public var accountTag: String?

    public init(id: String = UUID().uuidString, trigger: AnchorTrigger, reasonCode: String, startedAt: Date,
                targetAt: Date? = nil, accountTag: String? = nil) {
        self.id = id
        self.trigger = trigger
        self.reasonCode = reasonCode
        self.startedAt = startedAt
        self.finishedAt = nil
        self.exit = nil
        self.exitCode = nil
        self.usageLimitHint = false
        self.status = .sending
        self.resetsAt = nil
        self.verifiedAt = nil
        self.targetAt = targetAt
        self.note = nil
        self.accountTag = accountTag
    }

    /// Recorded before dispatch, so even a refusal or restart cannot change this opening's payload.
    public static let continuationReason = "continue.at_opening"

    /// Automatic openings have no calendar target. Keep this distinction even when the payload is a continuation.
    var automaticOpening: Bool {
        trigger == .scheduled && targetAt == nil && (reasonCode == "automatic.open" || reasonCode == Self.continuationReason)
    }

    /// A failed continuation consumes this occurrence, not the thread's eligibility at a later mark.
    public var occupiesTarget: Bool {
        if reasonCode == Self.continuationReason { return true }
        switch status {
        case .sending, .confirmed, .preempted, .unverified, .abandoned: return true
        case .notCounted, .failed: return false
        }
    }
}

public struct AnchorLedger: Codable, Equatable, Sendable {
    public static let keep = 300
    public var attempts: [AnchorAttempt] = []

    public init(attempts: [AnchorAttempt] = []) {
        self.attempts = attempts
    }

    public var last: AnchorAttempt? { attempts.last }

    /// Targets already acted on; the strategy skips them (one target is processed at most once).
    public var handledTargets: [Date] { attempts.filter(\.occupiesTarget).compactMap(\.targetAt) }

    /// Business records of one identity (launch scope 12-26: A's records must not block or stand in for B's).
    /// Attempts without a recorded identity (older versions) are attributed to every identity — conservative:
    /// they still count against duplicates and caps, so an upgrade never re-sends.
    public func attempts(for accountTag: String?) -> [AnchorAttempt] {
        guard let accountTag else { return attempts }
        return attempts.filter { $0.accountTag == nil || $0.accountTag == accountTag }
    }

    public func handledTargets(for accountTag: String?) -> [Date] {
        attempts(for: accountTag).filter(\.occupiesTarget).compactMap(\.targetAt)
    }

    public mutating func append(_ attempt: AnchorAttempt) {
        attempts.append(attempt)
        if attempts.count > AnchorLedger.keep { attempts.removeFirst(attempts.count - AnchorLedger.keep) }
    }

    public mutating func update(_ id: String, _ mutate: (inout AnchorAttempt) -> Void) {
        guard let i = attempts.lastIndex(where: { $0.id == id }) else { return }
        mutate(&attempts[i])
    }
}

/// Rules that bound how often the app may send. Pure functions, unit-tested.
public enum AnchorPolicy {
    /// A `sending` record older than this is considered dead.
    public static let inFlightTimeout: TimeInterval = 15 * 60
    /// Minimum spacing between two attempts.
    public static let minRetryInterval: TimeInterval = 10 * 60
    /// At most this many attempts within one window length (5 h).
    public static let maxAttemptsPerWindow = 2

    /// Marks stale `sending` records as `abandoned`. Returns true when something changed.
    @discardableResult
    public static func expireStale(_ ledger: inout AnchorLedger, now: Date) -> Bool {
        var changed = false
        for i in ledger.attempts.indices where ledger.attempts[i].status == .sending {
            if now.timeIntervalSince(ledger.attempts[i].startedAt) > inFlightTimeout {
                ledger.attempts[i].status = .abandoned
                changed = true
            }
        }
        return changed
    }

    /// Global rate guard over every attempt of this Mac, whatever the account: at most this many in 5 hours.
    public static let maxAttemptsPerWindowAllAccounts = 4

    /// Why a new attempt must not be made now, or nil when it is allowed.
    /// `accountTag`: the identity about to be served. Per-identity rules (recently confirmed, attempt cap, backoff)
    /// look only at that identity's records; the in-flight guard and a global total cap apply to all.
    /// Rules over every attempt of this Mac whatever the account: one request in flight, a total cap.
    public static func globalBlockReason(_ ledger: AnchorLedger, now: Date, windowLength: TimeInterval) -> Reason? {
        if ledger.attempts.contains(where: { $0.status == .sending && now.timeIntervalSince($0.startedAt) <= inFlightTimeout }) {
            return Reason("executor.in_flight", tr("上一次开窗请求还在进行中", "The previous opening request is still in progress"))
        }
        if ledger.attempts.filter({ now.timeIntervalSince($0.startedAt) < windowLength }).count >= maxAttemptsPerWindowAllAccounts {
            return Reason("executor.global_cap", tr("这台 Mac 最近 5 小时已尝试多次，暂停开窗", "This Mac has made several attempts in the last 5 hours; pausing"))
        }
        return nil
    }

    /// Floating resets are not occurrence IDs. An automatic opening claims the continuous idle period, even
    /// across restarts or mode changes. Only a real intervening window ending before BOTH idle reads releases it.
    /// The ordinary rate limits still apply; only a definite ordinary failure gets one retry in that idle period.
    public static func idleBlockReason(_ ledger: AnchorLedger, accountTag: String, automatic: Bool, firstReadAt: Date,
                                       history: @autoclosure () -> [HistorySample]) -> Reason? {
        var failures = 0
        for attempt in ledger.attempts(for: accountTag).reversed() {
            if let reset = attempt.resetsAt, attempt.status == .confirmed || attempt.status == .preempted {
                if reset <= firstReadAt { return nil }
                return Reason("executor.recently_confirmed", tr("上次开窗尚未刷新", "The last window has not reset yet"))
            }
            guard automatic || attempt.automaticOpening else { continue }
            if attempt.status == .failed && attempt.reasonCode != AnchorAttempt.continuationReason {
                failures += 1
                if failures < maxAttemptsPerWindow { continue }
            }
            // A later live observation may have confirmed what the immediate read-back could not. Elapsed
            // time alone is not evidence, nor are another login's readings or the constantly moving idle reset.
            let active = history().reversed().first { sample in
                let r = sample.reading
                guard r.readAt >= attempt.startedAt, r.readAt < firstReadAt, r.accountTag == accountTag,
                      r.accountType == "chatgpt", r.planType?.lowercased() == "plus", r.pool == nil || r.pool == "codex",
                      let short = r.short, short.windowMinutes == QuotaEvidence.supportedShortMinutes,
                      (0...100).contains(short.usedPercent) else { return false }
                return WindowClassifier.classify(latest: r).phase == .active
            }
            if let reset = active?.reading.short?.resetsAt, reset <= firstReadAt { return nil }
            return Reason("executor.idle_handled", tr("本次空闲已尝试开窗，等待下一次窗口刷新", "This idle period was already served; waiting for the next window reset"))
        }
        return nil
    }

    public static func blockReason(_ ledger: AnchorLedger, now: Date, windowLength: TimeInterval, accountTag: String? = nil) -> Reason? {
        if let global = globalBlockReason(ledger, now: now, windowLength: windowLength) { return global }
        let attempts = ledger.attempts(for: accountTag)
        // A window we confirmed must still be running; if readings say otherwise, something is off — do not pile on.
        if attempts.contains(where: { $0.status == .confirmed && now.timeIntervalSince($0.startedAt) < windowLength - 300 }) {
            return Reason("executor.recently_confirmed", tr("不到 5 小时前已确认开过窗；为安全起见不再发送", "A window was confirmed less than 5 hours ago; not sending again"))
        }
        let recent = attempts.filter { now.timeIntervalSince($0.startedAt) < windowLength }
        if recent.count >= maxAttemptsPerWindow {
            return Reason("executor.attempt_cap", tr("最近 5 小时已尝试 \(recent.count) 次，不再重试", "\(recent.count) attempts in the last 5 hours; not retrying"))
        }
        if let last = attempts.last, now.timeIntervalSince(last.startedAt) < minRetryInterval {
            return Reason("executor.backoff", tr("距上一次尝试不足 \(Int(minRetryInterval / 60)) 分钟", "Less than \(Int(minRetryInterval / 60)) minutes since the last attempt"))
        }
        return nil
    }
}

public enum AnchorVerdict: Equatable, Sendable {
    case confirmed(resetsAt: Date)
    case preempted(resetsAt: Date)
    case notCounted
    case pending
}

/// Decides from a post-send reading whether our request started the window.
public enum AnchorVerifier {
    public static func verdict(_ view: ShortWindowView, sentFrom: Date, sentTo: Date, tolerance: TimeInterval) -> AnchorVerdict {
        switch view.phase {
        case .active:
            guard view.confirmed, let anchored = view.anchoredAt, let resets = view.resetsAt else { return .pending }
            if anchored >= sentFrom.addingTimeInterval(-tolerance) && anchored <= sentTo.addingTimeInterval(tolerance) {
                return .confirmed(resetsAt: resets)
            }
            return .preempted(resetsAt: resets)
        case .unanchored:
            return view.confirmed ? .notCounted : .pending
        case .notApplicable, .unknown:
            return .pending
        }
    }
}

// MARK: - Persistence

extension ConfigStore {
    public var anchorsURL: URL { directory.appendingPathComponent("anchors.json") }
    var executorLockURL: URL { directory.appendingPathComponent(".executor.lock") }

    /// For display only: an unreadable ledger shows as empty here. Anything that may send must use
    /// `loadAnchorLedgerChecked()`, which refuses a ledger that exists but cannot be decoded.
    public func loadAnchorLedger() -> AnchorLedger {
        (try? loadAnchorLedgerChecked()) ?? AnchorLedger()
    }

    /// Missing file → empty ledger; a file that exists but cannot be read or decoded → `StoreError.corrupt`.
    public func loadAnchorLedgerChecked() throws -> AnchorLedger {
        guard FileManager.default.fileExists(atPath: anchorsURL.path) else { return AnchorLedger() }
        guard let data = try? Data(contentsOf: anchorsURL),
              let ledger = try? ConfigStore.decoder.decode(AnchorLedger.self, from: data) else {
            throw StoreError.corrupt(anchorsURL.lastPathComponent)
        }
        return ledger
    }

    /// Never overwrites a corrupt ledger (the original is kept for inspection and repair).
    @discardableResult
    public func updateAnchorLedger(_ mutate: (inout AnchorLedger) -> Void) throws -> AnchorLedger {
        try withLock {
            var ledger = try loadAnchorLedgerChecked()
            mutate(&ledger)
            try write(ledger, to: anchorsURL)
            return ledger
        }
    }

    /// Moves an unreadable ledger aside (`anchors.corrupt-<time>.json`) so dispatch can resume. Returns the new path.
    @discardableResult
    public func setAsideCorruptLedger(now: Date = Date()) throws -> URL? {
        try withLock {
            guard (try? loadAnchorLedgerChecked()) == nil else { return nil }
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let dest = directory.appendingPathComponent("anchors.corrupt-\(f.string(from: now)).json")
            try FileManager.default.moveItem(at: anchorsURL, to: dest)
            return dest
        }
    }

    /// Non-blocking exclusive lock held for a whole send-and-verify cycle (shared by app and CLI).
    public func tryAcquireExecutorLock() -> ExclusiveFileLock? {
        guard (try? StoreFiles.createDirectory(at: directory)) != nil else { return nil }
        return ExclusiveFileLock.tryAcquire(at: executorLockURL)
    }

    /// An empty working directory for the minimal request (nothing for the model to read or touch).
    public func anchorSandboxDirectory() throws -> URL {
        let url = directory.appendingPathComponent("anchor-sandbox", isDirectory: true)
        do {
            try StoreFiles.createDirectory(at: url)
        } catch {
            throw StoreError.io("无法创建 \(url.path)：\(error.localizedDescription)")
        }
        return url
    }
}
