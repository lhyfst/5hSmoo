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
        case attempted(SendResult)       // always consumes this opening, even on explicit refusal
    }

    /// Called only for a real anchorNow, then again at dispatch. Scheduled marks belong to the original
    /// opening, not the later wall-clock minute. Automatic hours use the machine's current local time.
    static func permits(config: AppConfig, decision: Reason?, at time: Date) -> Bool {
        guard config.automation.autoContinue, let decision else { return false }
        let settings = config.opening
        if settings.mode == .automatic {
            return decision.code == "automatic.open" && decision.target == nil && settings.allowsAutomaticContinuation(at: time)
        }
        let delayed = settings.configured && settings.missed == .delay && settings.allowDelayedContinuation
        guard decision.code == "targets.anchor_on_time" || (delayed && decision.code == "targets.anchor_late_within_block"),
              let target = decision.target else { return false }
        let date = target.addingTimeInterval(-Double(RefreshProfile.windowMinutes * 60))
        let every = settings.configured && settings.everyScheduled
        guard let profile = config.activeProfile else { return every }
        let cal = config.plan.calendar()
        let t = LocalTime(minuteOfDay: cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date))
        let end = LocalTime(minuteOfDay: cal.component(.hour, from: target) * 60 + cal.component(.minute, from: target))
        return (every || profile.continueAt.contains(t)) && profile.isAppOpened(windowStartingAt: t)
            && profile.refreshOpening(windowStartingAt: t) == end
    }

    func dispatch(config: AppConfig, target: Date?, observed: Bool, idle: QuotaReading, previouslyHandled: [Date], maxThreads: Int = 200,
                  reserveOpening: () -> Bool) -> Outcome {
        let cancelled = Reason("continue.cancelled", tr("开窗时点、设置或额度已变化，本次不再发送", "The opening time, settings or quota changed; nothing further will be sent"))
        let ledgerError = Reason("continue.ledger_corrupt", tr("无法核对续跑记录，本次不发送", "Cannot verify the continuation record; nothing will be sent"))
        guard transportAuthorized() else { return .stop(cancelled) }
        guard let tag = idle.accountTag, let salt = try? store.installSalt(), let ledger = try? store.loadContinuationLedgerChecked() else { return .stop(ledgerError) }
        // Listing/rechecking can be slow. Recheck the grants, deadline, current login and quota immediately before
        // every send (including the tiny fallback). Once our first turn starts, its window need no longer be idle.
        func canStillSend(requireIdle: Bool) -> Bool {
            guard transportAuthorized(), let status = (try? reader.read(count: 1, interval: 0))?.last,
                  transportAuthorized(), let current = try? store.load(), current.dispatchSignature == config.dispatchSignature else { return false }
            let time = now(), r = status.reading
            // A long scan cannot turn a single new reading into proof of a different idle period.
            if requireIdle && time.timeIntervalSince(idle.readAt) > current.safety.maxReadingAgeSeconds { return false }
            if let target {
                let opening = target.addingTimeInterval(-Double(RefreshProfile.windowMinutes * 60))
                guard time >= opening, !observed || time.timeIntervalSince(opening) <= TargetTimesStrategy.onTimeGrace else { return false }
            }
            guard SendGate.ruleBlock(config: current, now: time, ledgerCorrupt: false) == nil,
                  r.accountTag == tag, !r.limitReached, r.readAt >= idle.readAt,
                  let short = r.short, (0..<99.5).contains(short.usedPercent),
                  let weekly = r.weekly, (0..<99.5).contains(weekly.usedPercent),
                  (0...current.safety.maxReadingAgeSeconds).contains(time.timeIntervalSince(r.readAt)),
                  SendGate.eligibilityBlock(reading: r, accountType: status.account.type, now: time, safety: current.safety) == nil else { return false }
            // Re-evaluate the same target as well: a stricter strategy can run out of time before the
            // three-minute confirmation grace does. Exclude only this run's own reservation.
            let context = StrategyContext(now: time, plan: current.plan, weeklyUsedPercent: weekly.usedPercent,
                                          handledTargets: previouslyHandled, requiredTarget: target)
            guard let strategy = current.effectiveStrategy, case .anchorNow(let decision) = strategy.decide(context),
                  decision.target == target, Self.permits(config: current, decision: decision, at: time) else { return false }
            let view = WindowClassifier.classify(latest: r, previous: idle)
            return view.phase == .unanchored || (!requireIdle && view.phase == .active)
        }

        func ordinaryIfSafe() -> Outcome { canStillSend(requireIdle: true) ? .ordinary : .stop(cancelled) }
        let history = store.loadHistory()
        let evidence = ExhaustionEvidence.from(history: history, accountTag: tag)
        guard let recovery = ContinuationPlanner.recovery(previous: nil, current: idle, evidence: evidence),
              let enabledAt = config.automation.autoContinueSince, recovery.recoveredAt >= enabledAt else { return ordinaryIfSafe() }
        guard !ledger.hasProcessed(recovery) else { return ordinaryIfSafe() }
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
                guard canStillSend(requireIdle: started == 0), recovery.isRecent(at: now()),
                      now().timeIntervalSince(ended) <= Double(hours) * 3600 else {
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
                            && canStillSend(requireIdle: started == 0) && recovery.isRecent(at: now())
                            && now().timeIntervalSince(ended) <= Double(hours) * 3600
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
                if started > 0 || uncertain || (blocked == nil && !refused && !listed.incomplete) { $0.markProcessed(recovery) }
                $0.lastRun = run
            }
        } catch { blocked = ledgerError }
        store.log("continue", "continue.run", "开窗时续跑：已开始 \(started) 条，跳过 \(skipped.count) 条")
        if reserved {
            let result = SendResult(exit: uncertain ? .timeout : (started > 0 ? .ok : .nonzero))
            return .attempted(result)
        }
        if let blocked { return .stop(blocked) }
        return ordinaryIfSafe()
    }
}
