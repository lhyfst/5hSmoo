import Foundation
import QWSCore
import QWSCodex
#if os(Windows)
import WinSDK

/// The tray owns the write end of this pipe. A console, a regular file, a closed pipe or an explicit stop byte is not a live host.
private func hostConnected() -> Bool {
    let handle = GetStdHandle(STD_INPUT_HANDLE)
    guard GetFileType(handle) == DWORD(FILE_TYPE_PIPE) else { return false }
    var pending: DWORD = 0
    return PeekNamedPipe(handle, nil, 0, nil, &pending, nil) && pending == 0
}

private final class WorkerAction: @unchecked Sendable {
    private let lock = NSLock()
    private let inFlight = DispatchGroup()
    func finish() { inFlight.wait() }
    private var busy = false
    private var recheckAt: Date?

    /// Only the scheduler thread advances the clock. Consume each completion hint once.
    func poll() -> (busy: Bool, recheckAt: Date?) {
        lock.lock()
        defer { recheckAt = nil; lock.unlock() }
        return (busy, recheckAt)
    }

    func submit(_ body: @escaping @Sendable () -> Date?) {
        lock.lock()
        guard !busy else { lock.unlock(); return }
        busy = true
        inFlight.enter()
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let next = body()
            self.lock.lock()
            self.recheckAt = next
            self.busy = false
            self.lock.unlock()
            self.inFlight.leave()
        }
    }
}

/// One read-only sample, never a substitute for the executor's two fresh preflight reads.
/// The additional minute observations retain only the exhaustion evidence needed for continuation.
private func inspectQuota(store: ConfigStore, config: AppConfig, evidenceOnly: Bool,
                          authorized: (Bool) -> Bool) -> (ready: Bool, next: Date?) {
    guard authorized(evidenceOnly), let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first,
          let salt = config.automation.windowsOpeningInstallation else { return (false, nil) }
    let status = try? CodexStatusReader.read(runtime: runtime, salt: salt, clientVersion: QWSVersion.display, timeout: 8)
    guard authorized(evidenceOnly) else { return (false, nil) }
    let now = Date()
    let next = OpeningClock.recheckAfterRead(status?.reading, at: now)
    guard let status, let tag = status.reading.accountTag else { return (false, evidenceOnly ? nil : next) }
    let reading = status.reading
    let sample = HistorySample(reading: reading, strategy: config.effectiveStrategy?.id, paused: false,
                               workBlocks: config.opening.mode == .automatic ? [] : config.activeProfile?.workBlocks)
    if !evidenceOnly || !ExhaustionEvidence.from(history: [sample], accountTag: tag).isEmpty {
        try? store.appendHistory(sample)
    }
    guard !evidenceOnly, WindowClassifier.classify(latest: reading).phase == .unanchored,
          SendGate.eligibilityBlock(reading: reading, accountType: status.account.type, now: now, safety: config.safety) == nil,
          let ledger = try? store.loadAnchorLedgerChecked(),
          OpeningClock.recheckDue(at: now, config: config, handledTargets: ledger.handledTargets(for: tag)),
          AnchorPolicy.idleBlockReason(ledger, accountTag: tag, automatic: config.opening.mode == .automatic,
                                       firstReadAt: reading.readAt, history: store.loadHistory()) == nil else { return (false, next) }
    return (true, next)
}

private func runCheck(_ check: OpeningClock.Check, store: ConfigStore, config: AppConfig,
                      authorized: @escaping @Sendable (Bool) -> Bool) -> Date? {
    if check == .recheck {
        let probe = inspectQuota(store: store, config: config, evidenceOnly: false, authorized: authorized)
        guard probe.ready else { return probe.next }
    }
    guard authorized(false) else { return nil }
    do {
        let executor = try AnchorExecutor.live(store: store, clientVersion: QWSVersion.display)
        let result = executor.run(trigger: .scheduled, expectedTarget: check.expectedTarget, authorized: authorized)
        if case .skipped(let reason, let preflight) = result {
            if reason.code == "executor.read_failed" { return OpeningClock.recheckAfterRead(nil, at: Date()) }
            // The executor's last read also knows about near weekly resets, not just the short window.
            if config.opening.configured, let window = preflight?.window, let latest = store.loadState().recentReadings.last,
               abs(latest.readAt.timeIntervalSince(window.observedAt)) < 1 {
                return OpeningClock.recheckAfterRead(latest, at: Date())
            }
            return preflight?.window?.resetsAt
        }
        return result.attempt?.resetsAt
    } catch {
        store.log("anchor", "executor.unavailable", "Scheduler: Codex or the local store is unavailable.")
        return nil
    }
}
#endif

func runWindowsScheduler(_ arguments: [String]) throws -> Reply {
    guard arguments == ["run"] else { throw CLIError.unexpected }
    #if os(Windows)
    guard hostConnected() else { throw CLIError(2, "scheduler.no_host", tr("调度器由运行中的托盘应用管理。", "The running tray app manages the scheduler.")) }
    let store = try makeStore(), action = WorkerAction(), observation = WorkerAction(), idleSleep = WindowsIdleSleep()
    var clock = OpeningClock(), lease: ExclusiveFileLock?, lastObservation = Date.distantPast
    let reconnect = ProcessInfo.processInfo.environment["QWS_RECHECK_EVENT"].flatMap { name -> HANDLE? in
        guard UUID(uuidString: name) != nil else { return nil }
        return ("Local\\5hSmoo-Recheck-" + name).withCString(encodedAs: UTF16.self) {
            OpenEventW(DWORD(SYNCHRONIZE), false, $0)
        }
    }
    defer { if let reconnect { CloseHandle(reconnect) } }
    while hostConnected() {
        let now = Date()
        var activePowerConfig: AppConfig? // nil on every path without a live, authorized scheduling lease.
        if let config = try? store.load() {
            let grants = store.windowsGrants(for: config)
            if grants.opening && SendGate.ruleBlock(config: config, now: now, ledgerCorrupt: false) == nil {
                if lease == nil { lease = ExclusiveFileLock.tryAcquire(at: store.directory.appendingPathComponent(".windows-scheduler.lock")) }
                if lease != nil {
                    activePowerConfig = config
                    let work = action.poll(), evidence = observation.poll()
                    let online = reconnect.map { WaitForSingleObject($0, 0) == WAIT_OBJECT_0 } ?? false
                    let next = online ? now : [work.recheckAt, evidence.recheckAt].compactMap { $0 }.min()
                    let check = clock.check(at: now, config: config, busy: work.busy, recheckAt: next)
                    let wantsEvidence = grants.continuation && (config.opening.mode == .automatic || config.opening.everyScheduled
                                                               || config.activeProfile?.continueAt.isEmpty == false)
                    let observe = wantsEvidence && !work.busy && !evidence.busy && now.timeIntervalSince(lastObservation) >= 60
                    if check != nil || observe {
                        // Keep the parent/pipe, saved permissions and (only for an observed boundary)
                        // the exact occurrence live through both reads and the final queue hand-off.
                        let signature = config.dispatchSignature
                        let allowed: @Sendable (Bool) -> Bool = { continuation in
                            if let target = check?.expectedTarget {
                                let elapsed = Date().timeIntervalSince(target.addingTimeInterval(-TimeInterval(RefreshProfile.windowMinutes * 60)))
                                guard (0...TargetTimesStrategy.onTimeGrace).contains(elapsed) else { return false }
                            }
                            guard hostConnected(), let live = try? store.load(), live.dispatchSignature == signature,
                                  SendGate.ruleBlock(config: live, now: Date(), ledgerCorrupt: false) == nil else { return false }
                            let g = store.windowsGrants(for: live)
                            return g.opening && (!continuation || g.continuation)
                        }
                        lastObservation = now
                        if let check {
                            action.submit { runCheck(check, store: store, config: config, authorized: allowed) }
                        } else {
                            observation.submit { inspectQuota(store: store, config: config, evidenceOnly: true, authorized: allowed).next }
                        }
                    }
                }
            }
        }
        guard hostConnected() else { break }
        idleSleep.reconcile(activeConfig: activePowerConfig, store: store, at: now)
        if activePowerConfig == nil {
            clock = OpeningClock(); lastObservation = .distantPast
            lease = nil // Release the power request before another worker can own the lease.
        }
        Thread.sleep(forTimeInterval: 1)
    }
    idleSleep.stop() // Do not keep the PC awake while waiting for a pending Codex action to finish.
    action.finish(); observation.finish()
    LiveThreadGateway.finishOwnedSessions()
    lease?.release()
    return Reply(["running": false], tr("调度器已停止。", "Scheduler stopped."))
    #else
    throw CLIError(2, "scheduler.no_host", "The Windows tray owns the scheduler.")
    #endif
}
