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
    func submit(_ body: @escaping @Sendable () -> Void) {
        lock.lock()
        guard !busy else { lock.unlock(); return }
        busy = true
        inFlight.enter()
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            defer { self.lock.lock(); self.busy = false; self.lock.unlock(); self.inFlight.leave() }
            body()
        }
    }
}

private func observeExhaustion(store: ConfigStore, config: AppConfig) {
    guard hostConnected(), let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first,
          let salt = config.automation.windowsContinuationInstallation,
          let s = try? CodexStatusReader.read(runtime: runtime, salt: salt, clientVersion: QWSVersion.display, timeout: 8),
          let tag = s.reading.accountTag, hostConnected(), let current = try? store.load(),
          current.revision == config.revision else { return }
    let grants = store.windowsGrants(for: current)
    guard grants.opening, grants.continuation else { return }
    let sample = HistorySample(reading: s.reading, strategy: config.strategy?.id, paused: false, workBlocks: config.activeProfile?.workBlocks)
    guard !ExhaustionEvidence.from(history: [sample], accountTag: tag).isEmpty else { return }
    try? store.appendHistory(sample)
}
#endif

func runWindowsScheduler(_ arguments: [String]) throws -> Reply {
    guard arguments == ["run"] else { throw CLIError.unexpected }
    #if os(Windows)
    guard hostConnected() else { throw CLIError(2, "scheduler.no_host", tr("调度器由运行中的托盘应用管理。", "The running tray app manages the scheduler.")) }
    let store = try makeStore(), action = WorkerAction(), observation = WorkerAction(), idleSleep = WindowsIdleSleep()
    var clock = OpeningClock(), lease: ExclusiveFileLock?, lastObservation = Date.distantPast
    while hostConnected() {
        let now = Date()
        var activePowerConfig: AppConfig? // nil on every path without a live, authorized scheduling lease.
        if let config = try? store.load() {
            let grants = store.windowsGrants(for: config)
            if grants.opening && SendGate.ruleBlock(config: config, now: now, ledgerCorrupt: false) == nil {
                if lease == nil { lease = ExclusiveFileLock.tryAcquire(at: store.directory.appendingPathComponent(".windows-scheduler.lock")) }
                if lease != nil {
                    activePowerConfig = config
                    let target = clock.tick(at: now, revision: config.revision, config: config)
                    if let target {
                        // Keep the parent/pipe and the concrete occurrence live through the two preflight reads and through queue hand-off.
                        let signature = config.dispatchSignature
                        let allowed: @Sendable (Bool) -> Bool = { continuation in
                            let elapsed = Date().timeIntervalSince(target.addingTimeInterval(-TimeInterval(RefreshProfile.windowMinutes * 60)))
                            guard hostConnected(), (0...TargetTimesStrategy.onTimeGrace).contains(elapsed), let live = try? store.load(),
                                  live.dispatchSignature == signature else { return false }
                            let g = store.windowsGrants(for: live)
                            return g.opening && (!continuation || g.continuation)
                        }
                        action.submit {
                            guard allowed(false) else { return }
                            do {
                                let executor = try AnchorExecutor.live(store: store, clientVersion: QWSVersion.display)
                                _ = executor.run(trigger: .scheduled, expectedTarget: target, authorized: allowed)
                            } catch { store.log("anchor", "executor.unavailable", "Scheduler: Codex or the local store is unavailable.") }
                        }
                    } else if grants.continuation, config.activeProfile?.continueAt.isEmpty == false, now.timeIntervalSince(lastObservation) >= 60 {
                        lastObservation = now
                        observation.submit { observeExhaustion(store: store, config: config) }
                    }
                } else { clock = OpeningClock() }
            } else { clock = OpeningClock(); lastObservation = .distantPast }
        } else { clock = OpeningClock() }
        guard hostConnected() else { break }
        idleSleep.reconcile(activeConfig: activePowerConfig, store: store, at: now)
        if activePowerConfig == nil { lease = nil } // Release the power request before another worker can own the lease.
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
