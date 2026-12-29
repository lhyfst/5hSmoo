import Foundation
import QWSCore

/// Alternative payload for an already approved scheduled opening. No independent poll/timer or public send entry.
/// The caller holds the shared executor lock, has two confirming idle reads, and owns quota read-back.
struct ContinuationRunner {
    let store: ConfigStore
    let gateway: ThreadGateway
    let reader: QuotaReader
    let now: @Sendable () -> Date
    var transportAuthorized: @Sendable () -> Bool = { true }

    enum Outcome {
        case ordinary                    // no eligible task; normal opening is still safe
        case stop(Reason)                // cannot safely dispatch either payload
        case attempted(SendResult, occupiesTarget: Bool)
    }

    /// Only a planned opening, never a wake-up replan or a flexible catch-up. The short grace period is the
    /// target strategy's existing allowance for confirming reads; do not send a continuation before the opening.
    static func markedOpening(config: AppConfig, decision: Reason?) -> Date? {
        guard config.automation.autoContinue, let profile = config.activeProfile,
              decision?.code == "targets.anchor_on_time", let target = decision?.target else { return nil }
        let date = target.addingTimeInterval(-Double(RefreshProfile.windowMinutes * 60))
        let cal = config.plan.calendar()
        let t = LocalTime(minuteOfDay: cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date))
        let end = LocalTime(minuteOfDay: cal.component(.hour, from: target) * 60 + cal.component(.minute, from: target))
        guard profile.continueAt.contains(t), profile.isAppOpened(windowStartingAt: t),
              profile.refreshOpening(windowStartingAt: t) == end else { return nil }
        return date
    }

    func dispatch(config: AppConfig, opening: Date, idle: QuotaReading, previouslyHandled: [Date], maxThreads: Int = 200,
                  reserveOpening: () -> Bool) -> Outcome {
        let cancelled = Reason("continue.cancelled", tr("开窗时点、设置或额度已变化，本次不再发送", "The opening time, settings or quota changed; nothing further will be sent"))
        let ledgerError = Reason("continue.ledger_corrupt", tr("无法核对续跑记录，本次不发送", "Cannot verify the continuation record; nothing will be sent"))
        guard transportAuthorized() else { return .stop(cancelled) }
        guard let tag = idle.accountTag, let salt = try? store.installSalt(), let ledger = try? store.loadContinuationLedgerChecked() else { return .stop(ledgerError) }
        // Listing/rechecking can be slow. Recheck the grants, deadline, current login and quota immediately before
        // every send (including the tiny fallback). Once our first turn starts, its window need no longer be idle.
        func canStillSend(requireIdle: Bool) -> Bool {
            guard transportAuthorized(), let status = (try? reader.read(count: 1, interval: 0))?.last,
                  let current = try? store.load(), current.dispatchSignature == config.dispatchSignature else { return false }
            let time = now(), r = status.reading, elapsed = time.timeIntervalSince(opening)
            guard (0...TargetTimesStrategy.onTimeGrace).contains(elapsed),
                  SendGate.ruleBlock(config: current, now: time, ledgerCorrupt: false) == nil,
                  r.accountTag == tag, !r.limitReached,
                  let short = r.short, (0..<99.5).contains(short.usedPercent),
                  let weekly = r.weekly, (0..<99.5).contains(weekly.usedPercent),
                  (0...current.safety.maxReadingAgeSeconds).contains(time.timeIntervalSince(r.readAt)),
                  SendGate.eligibilityBlock(reading: r, accountType: status.account.type, now: time, safety: current.safety) == nil else { return false }
            // Re-evaluate the same target as well: a stricter strategy can run out of time before the
            // three-minute confirmation grace does. Exclude only this run's own reservation.
            let context = StrategyContext(now: time, plan: current.plan, weeklyUsedPercent: weekly.usedPercent,
                                          handledTargets: previouslyHandled, requiredTarget: opening.addingTimeInterval(TimeInterval(RefreshProfile.windowMinutes * 60)))
            guard let s = current.strategy, let strategy = try? StrategyRegistry.make(s.id, s.parameters),
                  case .anchorNow(let decision) = strategy.decide(context),
                  Self.markedOpening(config: current, decision: decision) == opening else { return false }
            let view = WindowClassifier.classify(latest: r, previous: idle)
            return transportAuthorized() && (view.phase == .unanchored || (!requireIdle && view.phase == .active))
        }

        func ordinaryIfSafe() -> Outcome { canStillSend(requireIdle: true) ? .ordinary : .stop(cancelled) }
        let history = store.loadHistory()
        let evidence = ExhaustionEvidence.from(history: history, accountTag: tag)
        guard let recovery = ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence),
              let enabledAt = config.automation.autoContinueSince, recovery.recoveredAt >= enabledAt else { return ordinaryIfSafe() }
        let key = ContinuationLedger.recoveryKey(recovery)
        guard !ledger.processedRecoveries.contains(key) else { return ordinaryIfSafe() }
        let hours = config.automation.autoContinueHours
        let since = now().addingTimeInterval(-Double(hours) * 3600)
        let listed: (threads: [ThreadCandidate], incomplete: Bool)
        do { listed = try gateway.listCandidates(since: since, maxThreads: maxThreads) } catch {
            return .stop(Reason("continue.list_failed", tr("无法核对原对话，本次不发送", "Cannot verify the original conversations; nothing will be sent")))
        }
        let decisions = ContinuationPlanner.plan(candidates: listed.threads, recovery: recovery, asOf: now(), lookBackHours: hours,
                                                 evidence: evidence, ledger: ledger)
        let earliest = history.first { $0.reading.accountTag == tag }?.reading.readAt
        let covered = earliest.map { min(Double(hours), max(0, now().timeIntervalSince($0) / 3600)) } ?? 0
        let index = Dictionary(listed.threads.enumerated().map { ($1.threadId, $0 + 1) }, uniquingKeysWith: { a, _ in a })
        var started = 0, reserved = false, uncertain = false, refused = false
        var blocked: Reason?
        var skipped: [ContinuationRun.Skip] = []
        for decision in decisions {
            switch decision {
            case .skip(let c, let code): skipped.append(.init(threadIndex: index[c.threadId] ?? 0, code: code))
            case .start(let c):
                func skip(_ code: String) { skipped.append(.init(threadIndex: index[c.threadId] ?? 0, code: code)) }
                guard let failed = c.lastTurnId, let ended = c.lastTurnEndedAt,
                      now().timeIntervalSince(ended) <= Double(hours) * 3600 else { skip("continue.outside_window"); continue }
                guard let latest = try? gateway.lastTurn(threadId: c.threadId), latest == c else { skip("continue.changed_meanwhile"); continue }
                func workspacePresent() -> Bool {
                    guard let cwd = c.cwd else { return false }
                    var dir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: cwd, isDirectory: &dir) && dir.boolValue
                }
                guard workspacePresent() else { skip("continue.workspace_missing"); continue }
                guard canStillSend(requireIdle: started == 0), now().timeIntervalSince(ended) <= Double(hours) * 3600 else {
                    skip("continue.cancelled"); blocked = cancelled; break
                }
                if !reserved {
                    guard reserveOpening() else { blocked = ledgerError; break }
                    reserved = true
                }
                var record = ContinuationRecord(accountTag: tag, threadId: c.threadId, failedTurnId: failed,
                                                recoveredAt: recovery.recoveredAt, exhaustedWindowReset: recovery.exhaustedWindowReset,
                                                startedAt: now())
                do {
                    let updated = try store.updateContinuationLedger {
                        if !$0.answered(account: tag, thread: c.threadId, turn: failed) { $0.append(record) }
                    }
                    guard updated.records.contains(where: { $0.id == record.id }) else { skip("continue.already_handled"); continue }
                } catch { blocked = ledgerError; uncertain = true; break }
                do {
                    let receipt = try gateway.startContinuation(threadId: c.threadId, text: ContinuationPlanner.message, clientMessageId: record.id,
                                                                account: (tag, salt)) {
                        // Re-read the original turn and grant after resume (or its active-writer refusal).
                        transportAuthorized() && (try? gateway.lastTurn(threadId: c.threadId)) == c && workspacePresent()
                            && canStillSend(requireIdle: started == 0) && now().timeIntervalSince(ended) <= Double(hours) * 3600 && transportAuthorized()
                    }
                    switch receipt {
                    case .queued:
                        record.status = .unverified; record.note = "queued"; uncertain = true; skip("continue.unverified")
                    case .started(let id):
                        record.status = .started; record.newTurnId = id; started += 1
                    }
                } catch is ContinuationCancelled {
                    record.status = .failed; record.note = "cancelled"; blocked = cancelled; skip("continue.cancelled")
                } catch AppServerError.rpc(let code, _) {
                    record.status = .failed; record.note = "refused:\(code)"; refused = true; skip("continue.refused")
                } catch {
                    record.status = .unverified; record.note = AppServerError.code(of: error); uncertain = true; skip("continue.unverified")
                }
                do { try store.updateContinuationLedger { $0.update(record.id) { $0 = record } } }
                catch { blocked = ledgerError; uncertain = true }
            }
            if blocked != nil || uncertain { break }
        }
        let run = ContinuationRun(at: now(), recoveredAt: recovery.recoveredAt, lookBackHours: hours, started: started,
                                  skipped: skipped, coveredHours: covered, scanIncomplete: listed.incomplete)
        do {
            try store.updateContinuationLedger {
                if started > 0 || uncertain || (blocked == nil && !refused && !listed.incomplete) { $0.processedRecoveries.append(key) }
                if $0.processedRecoveries.count > 200 { $0.processedRecoveries.removeFirst($0.processedRecoveries.count - 200) }
                $0.lastRun = run
            }
        } catch { blocked = ledgerError }
        store.log("continue", "continue.run", "开窗时续跑：已开始 \(started) 条，跳过 \(skipped.count) 条")
        if reserved {
            let result = SendResult(exit: uncertain ? .timeout : (started > 0 ? .ok : .nonzero))
            return .attempted(result, occupiesTarget: started > 0 || uncertain)
        }
        if let blocked { return .stop(blocked) }
        return ordinaryIfSafe()
    }
}
