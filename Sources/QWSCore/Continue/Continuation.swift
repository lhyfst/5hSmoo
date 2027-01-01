import Foundation

/// At an authorized opening, a verified recovery may qualify interrupted conversations
/// for one continuation each instead of a tiny request. A recovery alone never triggers a send.

/// What the app knows about one conversation, without its content.
public struct ThreadCandidate: Equatable, Sendable {
    public var threadId: String
    /// Working directory of the thread (used to detect two tasks touching the same workspace).
    public var cwd: String?
    public var lastTurnId: String?
    /// `completed` | `interrupted` | `failed` | `inProgress`
    public var lastTurnStatus: String?
    /// `codexErrorInfo` code of the last turn, e.g. `usageLimitExceeded`.
    public var lastTurnError: String?
    public var lastTurnEndedAt: Date?
    /// Thread is waiting on an approval or on user input, or currently running.
    public var busy: Bool
    public var archived: Bool
    /// A sub-agent / review / exec thread rather than an interactive conversation.
    public var nonInteractive: Bool

    public init(threadId: String, cwd: String? = nil, lastTurnId: String?, lastTurnStatus: String?, lastTurnError: String?,
                lastTurnEndedAt: Date?, busy: Bool = false, archived: Bool = false, nonInteractive: Bool = false) {
        self.threadId = threadId
        self.cwd = cwd
        self.lastTurnId = lastTurnId
        self.lastTurnStatus = lastTurnStatus
        self.lastTurnError = lastTurnError
        self.lastTurnEndedAt = lastTurnEndedAt
        self.busy = busy
        self.archived = archived
        self.nonInteractive = nonInteractive
    }
}

/// A verified recovery of the short window: the old window ended and quota is usable again (fresh reading).
public struct RecoveryEvent: Equatable, Sendable {
    /// This is an authorization check, not the wider tolerance used to draw usage charts.
    static let resetTolerance: TimeInterval = 5

    /// Compare every sample against one endpoint; pairwise chaining would widen the band.
    static func resetBand(endingAt end: Date) -> ClosedRange<Date> {
        end.addingTimeInterval(-resetTolerance)...end
    }

    /// Also checked at dispatch: listing threads and rechecking the original turn can take time.
    public func isRecent(at time: Date) -> Bool {
        time >= exhaustedWindowReset && time.timeIntervalSince(recoveredAt) <= 12 * 3600
    }

    /// Earliest reported end in this window. Jitter must not extend consent, age or interruption cutoffs.
    public var recoveredAt: Date
    /// Latest reported end, which must already have passed. Also preserves the legacy ledger key.
    public var exhaustedWindowReset: Date
    public var accountTag: String

    public init(recoveredAt: Date, exhaustedWindowReset: Date, accountTag: String) {
        self.recoveredAt = recoveredAt
        self.exhaustedWindowReset = exhaustedWindowReset
        self.accountTag = accountTag
    }
}

public enum ContinuationStatus: String, Codable, Sendable {
    /// Recorded before sending, so a crash never leads to a silent duplicate.
    case sending
    /// The service accepted the new turn (it started). Not "work done".
    case started
    /// Sent, but it could not be confirmed that the turn started. Never re-sent.
    case unverified
    /// The service refused the request (nothing started).
    case failed
    case abandoned
}

/// One continuation attempt. Stores identifiers, times and codes only — never conversation content.
public struct ContinuationRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var accountTag: String
    public var threadId: String
    /// The interrupted turn this continuation answers (dedupe key with account and thread).
    public var failedTurnId: String
    public var recoveredAt: Date
    public var exhaustedWindowReset: Date
    public var startedAt: Date
    public var status: ContinuationStatus
    /// New turn id returned by the service, if any.
    public var newTurnId: String?
    public var note: String?

    public init(id: String = UUID().uuidString, accountTag: String, threadId: String, failedTurnId: String,
                recoveredAt: Date, exhaustedWindowReset: Date, startedAt: Date, status: ContinuationStatus = .sending) {
        self.id = id
        self.accountTag = accountTag
        self.threadId = threadId
        self.failedTurnId = failedTurnId
        self.recoveredAt = recoveredAt
        self.exhaustedWindowReset = exhaustedWindowReset
        self.startedAt = startedAt
        self.status = status
    }

    /// Answered (or possibly answered): never send for this failed turn again.
    public var occupies: Bool { status != .failed }
}

/// The last check's outcome, shown on demand in settings ("已开始 2 条，已跳过 1 条"). Codes, no content.
public struct ContinuationRun: Codable, Equatable, Sendable {
    public struct Skip: Codable, Equatable, Sendable {
        public var threadIndex: Int
        public var code: String
        public init(threadIndex: Int, code: String) {
            self.threadIndex = threadIndex
            self.code = code
        }
    }
    public var at: Date
    public var recoveredAt: Date?
    public var lookBackHours: Int
    public var started: Int
    public var skipped: [Skip]
    /// How far back the scan could actually verify (history coverage), in hours; may be below `lookBackHours`.
    public var coveredHours: Double
    /// The thread listing was cut short (more pages than allowed): candidates may be missing.
    public var scanIncomplete: Bool
    public var reason: String?

    public init(at: Date, recoveredAt: Date?, lookBackHours: Int, started: Int, skipped: [Skip], coveredHours: Double,
                scanIncomplete: Bool, reason: String? = nil) {
        self.at = at
        self.recoveredAt = recoveredAt
        self.lookBackHours = lookBackHours
        self.started = started
        self.skipped = skipped
        self.coveredHours = coveredHours
        self.scanIncomplete = scanIncomplete
        self.reason = reason
    }
}

public struct ContinuationLedger: Codable, Equatable, Sendable {
    public static let keep = 500
    public var records: [ContinuationRecord] = []
    /// Recovery events already processed (accountTag + exhausted window reset), so one recovery is checked once.
    public var processedRecoveries: [String] = []
    public var lastRun: ContinuationRun?

    public init() {}

    private static func recoveryKey(account: String, reset: Date) -> String {
        "\(account)|\(Int(reset.timeIntervalSince1970 / 60))"
    }

    public static func recoveryKey(_ e: RecoveryEvent) -> String {
        recoveryKey(account: e.accountTag, reset: e.exhaustedWindowReset)
    }

    /// Older ledgers store whole minutes. Only consult a neighbouring key if the jitter band crosses it.
    public func hasProcessed(_ recovery: RecoveryEvent) -> Bool {
        let jitter = RecoveryEvent.resetTolerance
        return [0, -jitter, jitter].contains { offset in
            let reset = recovery.exhaustedWindowReset.addingTimeInterval(offset)
            return processedRecoveries.contains(Self.recoveryKey(account: recovery.accountTag, reset: reset))
        }
    }

    public mutating func markProcessed(_ recovery: RecoveryEvent) {
        guard !hasProcessed(recovery) else { return }
        processedRecoveries.append(Self.recoveryKey(recovery))
        if processedRecoveries.count > 200 { processedRecoveries.removeFirst(processedRecoveries.count - 200) }
    }

    /// Refused attempts for one interrupted turn (nothing started). Retried on later checks up to `maxRefusals`.
    public static let maxRefusals = 3
    public func refusals(account: String, thread: String, turn: String) -> Int {
        records.filter { $0.status == .failed && $0.accountTag == account && $0.threadId == thread && $0.failedTurnId == turn }.count
    }

    public func answered(account: String, thread: String, turn: String) -> Bool {
        records.contains { $0.occupies && $0.accountTag == account && $0.threadId == thread && $0.failedTurnId == turn }
    }

    /// A continuation this app started is still the thread's last turn and failed again: never chain (one user task
    /// gets one automatic continuation until the user starts the next round).
    public func isOwnTurn(account: String, thread: String, turn: String) -> Bool {
        records.contains { $0.accountTag == account && $0.threadId == thread && $0.newTurnId == turn }
    }

    public mutating func append(_ r: ContinuationRecord) {
        records.append(r)
        if records.count > Self.keep { records.removeFirst(records.count - Self.keep) }
    }

    public mutating func update(_ id: String, _ mutate: (inout ContinuationRecord) -> Void) {
        guard let i = records.lastIndex(where: { $0.id == id }) else { return }
        mutate(&records[i])
    }
}

/// Evidence that the 5-hour window (not the weekly one) ran out around a time, from the local reading history.
public struct ExhaustionEvidence: Equatable, Sendable {
    public var accountTag: String
    /// `resetsAt` of the exhausted short window.
    public var windowReset: Date
    /// Timestamp of this individual exhausted reading; weekly evidence can differ even within one short window.
    public var seenAt: Date
    /// The weekly quota still had room then (otherwise it was the weekly limit).
    public var weeklyHadRoom: Bool

    public init(accountTag: String, windowReset: Date, seenAt: Date, weeklyHadRoom: Bool) {
        self.accountTag = accountTag
        self.windowReset = windowReset
        self.seenAt = seenAt
        self.weeklyHadRoom = weeklyHadRoom
    }

    /// Short windows that were seen exhausted, from readings of one account (pool codex, 300 minutes).
    public static func from(history: [HistorySample], accountTag: String) -> [ExhaustionEvidence] {
        var out: [ExhaustionEvidence] = []
        for s in history {
            let r = s.reading
            guard r.accountTag == accountTag, r.pool == "codex", r.accountType == "chatgpt", r.planType == "plus",
                  let short = r.short, short.windowMinutes == 300, let reset = short.resetsAt, reset > r.readAt,
                  reset.timeIntervalSince(r.readAt) <= 300 * 60 + 5,
                  short.usedPercent == 100 else { continue }
            let weeklyRoom = r.weekly.map { w in
                w.windowMinutes == QuotaEvidence.supportedWeeklyMinutes && (0..<99.5).contains(w.usedPercent)
                    && (w.resetsAt.map { $0 > r.readAt && $0.timeIntervalSince(r.readAt) <= 7 * 86_400 + 3600 } ?? false)
            } ?? false
            out.append(ExhaustionEvidence(accountTag: accountTag, windowReset: reset, seenAt: r.readAt, weeklyHadRoom: weeklyRoom))
        }
        return out.sorted { $0.windowReset < $1.windowReset }
    }
}

public enum ContinuationPlanner {
    public static let maxHours = 72
    public static let minHours = 1

    /// The fixed message sent to the original conversation (shown to the user before they turn the switch on).
    public static var message: String {
        // The model does not see the usage-limit error of the failed turn, so the message states it explicitly.
        // Permission grants in Codex last one turn: the continuation must request them again the usual way instead of
        // stopping (real case 12-27: "need new approval → stop" made it quit at the first write outside the sandbox).
        tr("上一轮因为 Codex 用量额度耗尽被中断，现在额度已恢复。请先核对已经完成的部分，然后继续完成上一轮的任务，不要重复已完成的步骤。权限按本对话原来的方式处理：上一轮申请过的权限只对那一轮有效，需要时照常重新申请。只有任务其实已经完成、权限申请被拒绝或无法确认进度时，才停下并说明原因。",
           "The previous turn was interrupted because the Codex usage limit ran out; the quota is back now. First check what was already done, then continue the previous task without repeating finished steps. Handle permissions the way this conversation always has: permissions granted in the previous turn applied to that turn only, so request them again as usual when needed. Stop and explain only if the task is actually finished, a permission request is refused, or the progress cannot be confirmed.")
    }

    public enum Decision: Equatable, Sendable {
        case start(ThreadCandidate)
        case skip(ThreadCandidate, code: String)
    }

    /// Check the look-back limit at dispatch, not just at recovery (which may have been hours earlier).
    /// Eligible interval: `asOf − hours ≤ interruption end < recoveredAt`.
    public static func plan(candidates: [ThreadCandidate], recovery: RecoveryEvent, asOf: Date? = nil, lookBackHours: Int,
                            evidence: [ExhaustionEvidence], ledger: ContinuationLedger) -> [Decision] {
        let hours = min(maxHours, max(minHours, lookBackHours))
        let from = (asOf ?? recovery.exhaustedWindowReset).addingTimeInterval(-Double(hours) * 3600)
        let band = RecoveryEvent.resetBand(endingAt: recovery.exhaustedWindowReset)
        var out: [Decision] = []
        var usedWorkspaces = Set<String>()
        // Most recent interruption first, so a workspace conflict keeps the latest task.
        let ordered = candidates.sorted { ($0.lastTurnEndedAt ?? .distantPast) > ($1.lastTurnEndedAt ?? .distantPast) }
        for c in ordered {
            func skip(_ code: String) { out.append(.skip(c, code: code)) }
            guard let turn = c.lastTurnId, let ended = c.lastTurnEndedAt else { skip("continue.no_turn_info"); continue }
            if c.archived || c.nonInteractive { skip("continue.not_interactive"); continue }
            if c.busy || c.lastTurnStatus == "inProgress" { skip("continue.busy"); continue }
            guard c.lastTurnStatus == "failed" || c.lastTurnStatus == "interrupted" else { skip("continue.resolved"); continue }
            guard c.lastTurnError == "usageLimitExceeded" else {
                skip(c.lastTurnStatus == "interrupted" && c.lastTurnError == nil ? "continue.user_stopped" : "continue.other_error"); continue
            }
            guard ended >= from, ended < recovery.recoveredAt else { skip("continue.outside_window"); continue }
            if ledger.isOwnTurn(account: recovery.accountTag, thread: c.threadId, turn: turn) { skip("continue.own_continuation"); continue }
            if ledger.answered(account: recovery.accountTag, thread: c.threadId, turn: turn) { skip("continue.already_handled"); continue }
            // A queue receipt/timeout or crash can leave us without our new turn ID. A different last ID
            // is not proof the user started it; do not chain another continuation on that thread.
            if ledger.records.contains(where: { $0.accountTag == recovery.accountTag && $0.threadId == c.threadId &&
                $0.occupies && $0.newTurnId == nil }) { skip("continue.unverified"); continue }
            if ledger.refusals(account: recovery.accountTag, thread: c.threadId, turn: turn) >= ContinuationLedger.maxRefusals {
                skip("continue.refused_repeatedly"); continue
            }
            // Attribution: the same identity's 5-hour window was seen exhausted around the interruption, with weekly
            // room left (otherwise it was the weekly limit, which this recovery does not lift).
            let nearby = evidence.filter { e in
                e.accountTag == recovery.accountTag && abs(e.seenAt.timeIntervalSince(ended)) <= 15 * 60
            }
            guard !nearby.isEmpty else { skip("continue.no_evidence"); continue }
            let matches = nearby.filter { band.contains($0.windowReset) }
            guard !matches.isEmpty, matches.allSatisfy({ ended < $0.windowReset }),
                  recovery.exhaustedWindowReset.timeIntervalSince(ended) <= 5 * 3600 else {
                skip("continue.reset_mismatch"); continue
            }
            guard matches.allSatisfy(\.weeklyHadRoom) else { skip("continue.weekly_limit"); continue }
            if let cwd = c.cwd {
                #if os(Windows)
                let key = cwd.replacingOccurrences(of: "/", with: "\\").lowercased()
                #else
                let key = cwd
                #endif
                guard usedWorkspaces.insert(key).inserted else { skip("continue.workspace_conflict"); continue }
            }
            out.append(.start(c))
        }
        return out
    }

    /// A verified recovery from a fresh pair of facts: the history shows an exhausted five-hour window,
    /// and a fresh reading now is past its reset with quota usable. A floating idle
    /// reset moving with the clock is *not* a new recovery each time.
    public static func recovery(previous: QuotaReading?, current: QuotaReading, evidence: [ExhaustionEvidence]) -> RecoveryEvent? {
        guard let tag = current.accountTag, current.ordinaryUsageAllowed == true,
              current.pool == nil || current.pool == "codex",
              let short = current.short, short.windowMinutes == 300, short.usedPercent < 99.5, !current.limitReached,
              let weekly = current.weekly, weekly.usedPercent < 99.5 else { return nil }
        if let p = previous, p.accountTag != tag { return nil }
        // Wait for every reported end of the latest window, but never use a late outlier to
        // make a pre-consent or stale recovery eligible. Keep the individual observations intact.
        let resets = evidence.lazy.filter { $0.accountTag == tag && $0.seenAt <= current.readAt }.map(\.windowReset)
        guard let latest = resets.max(), latest <= current.readAt else { return nil }
        let band = RecoveryEvent.resetBand(endingAt: latest)
        guard let earliest = resets.filter(band.contains).min() else { return nil }
        let recovery = RecoveryEvent(recoveredAt: earliest, exhaustedWindowReset: latest, accountTag: tag)
        return recovery.isRecent(at: current.readAt) ? recovery : nil
    }
}

// MARK: - Persistence

extension ConfigStore {
    public var continuationsURL: URL { directory.appendingPathComponent("continuations.json") }

    /// Missing file → empty; a file that exists but cannot be decoded → `StoreError.corrupt` (never sends then).
    public func loadContinuationLedgerChecked() throws -> ContinuationLedger {
        guard FileManager.default.fileExists(atPath: continuationsURL.path) else { return ContinuationLedger() }
        guard let data = try? Data(contentsOf: continuationsURL),
              let ledger = try? ConfigStore.decoder.decode(ContinuationLedger.self, from: data) else {
            throw StoreError.corrupt(continuationsURL.lastPathComponent)
        }
        return ledger
    }

    public func loadContinuationLedger() -> ContinuationLedger { (try? loadContinuationLedgerChecked()) ?? ContinuationLedger() }

    @discardableResult
    public func updateContinuationLedger(_ mutate: (inout ContinuationLedger) -> Void) throws -> ContinuationLedger {
        try withLock {
            var ledger = try loadContinuationLedgerChecked()
            mutate(&ledger)
            try write(ledger, to: continuationsURL)
            return ledger
        }
    }
}
