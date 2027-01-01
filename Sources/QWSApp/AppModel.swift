import AppKit
import Foundation
import Network
import QWSCodex
import QWSCore
import SwiftUI

/// Single source of UI state. Reads go through the same StatusService as the CLI.
///
/// Wake policy (decided with the user): the app never asks "should we schedule a wake?".
/// While the Mac is awake — screen on or off — the strategy runs normally. If the Mac was asleep when a
/// planned open-window time passed, that action is not replayed afterwards; on wake we record why it was
/// missed and re-decide from the current state immediately (no deadband, no waiting for the next poll).
@MainActor
final class AppModel: ObservableObject {
    nonisolated static let version = QWSVersion.display
    static let shared = AppModel()
    /// Re-read interval while running in the background (read-only, cheap).
    static let pollSeconds: TimeInterval = 600
    /// Delay before the confirming second read when the state is still ambiguous.
    nonisolated static let confirmDelay: TimeInterval = 22

    @Published private(set) var snapshot: StatusSnapshot? {
        didSet { if let config = snapshot?.config { observeConfig(config) } }
    }
    @Published private(set) var isRefreshing = false
    @Published var lastError: String?
    @Published private(set) var lastMiss: MissedAnchor?
    @Published private(set) var lastWakeAt: Date?
    @Published private(set) var isAnchoring = false
    /// Why the last scheduled run did or did not send (for the panel).
    @Published private(set) var lastExecutorReason: Reason?

    let store: ConfigStore
    private var timer: Timer?
    private var confirmTimer: Timer?
    private var planTimer: Timer?
    private var boundaryTimer: Timer?
    private var boundaryClock = OpeningClock()
    private var networkMonitor: NWPathMonitor?
    private var wasOffline = false
    private var observers: [NSObjectProtocol] = []
    /// Held only while automation is on: keeps timers on time (no App Nap) but still allows idle system sleep.
    private var activity: NSObjectProtocol?
    @Published private(set) var keepAwakeOnAC = false
    private let idleSleep = IdleSleepController()
    private var schedulerRunning = false
    private var sleepConfigMonitor: ScheduleDirectoryMonitor?

    init(store: ConfigStore = ConfigStore()) {
        self.store = store
        L10n.current = L10n.resolve(stored: (try? store.load())?.language)
        language = L10n.current
        reloadCached()
        lastMiss = store.loadState().missedAnchors.last
        lastContinuationRun = store.loadContinuationLedger().lastRun
    }

    /// Interface language. Switching re-renders everything; drafts, time zone and schedules are untouched.
    @Published private(set) var language: Lang = .zh

    func setLanguage(_ lang: Lang) {
        guard lang != L10n.current else { return }
        L10n.current = lang
        language = lang
        // Only the language field is written: no plan, profile or schedule changes (review 12-26 v2).
        _ = try? store.update(by: "app") { $0.language = lang }
        MainWindowController.shared.languageChanged()
        reloadCached()
    }

    deinit {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    func start() {
        guard !schedulerRunning else { return }
        schedulerRunning = true
        migrateIfNeeded()
        if let config = snapshot?.config { updateActivity(config) }
        observePowerEvents()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkChanged(online: path.status == .satisfied) }
        }
        networkMonitor = monitor
        monitor.start(queue: .main)
        idleSleep.start { [weak self] in self?.syncIdleSleep() }
        syncIdleSleep()
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func networkChanged(online: Bool) {
        guard schedulerRunning else { return }
        defer { wasOffline = !online }
        if online, wasOffline, snapshot?.config.opening.mode == .automatic { refresh() }
    }

    func stop() {
        schedulerRunning = false
        networkMonitor?.cancel()
        networkMonitor = nil
        wasOffline = false
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        boundaryClock = OpeningClock()
        idleSleep.stop()
        sleepConfigMonitor = nil
        timer?.invalidate()
        timer = nil
        confirmTimer?.invalidate()
        confirmTimer = nil
        planTimer?.invalidate()
        planTimer = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    /// Config/plan may have been changed by the CLI; re-derive without a network read.
    @discardableResult
    func reloadCached() -> AppConfig? {
        defer { syncIdleSleep() }
        do {
            let s = try StatusService.snapshot(store: store, live: false, clientVersion: Self.version)
            snapshot = s
            updateActivity(s.config)
            return s.config
        } catch {
            lastError = "\(error)"
            return nil
        }
    }

    // MARK: - Scheduling

    private var lastLoggedDecision: String?
    private var lastReadFailed = false

    private func afterLiveSnapshot(_ s: StatusSnapshot, dispatch: Bool) {
        logTransitions(s)
        updateActivity(s.config)
        evaluateNotices(s)
        guard dispatch else { return } // A user-requested status read neither sends nor replaces the background timer.
        schedulePlanTimer(s)
        maybeAnchor(s)
    }

    /// The last continuation check (shown on demand in settings).
    @Published private(set) var lastContinuationRun: ContinuationRun?

    /// Debug log: only changes (new decision code, reads starting/stopping to fail), never every poll.
    private func logTransitions(_ s: StatusSnapshot) {
        let code = s.action.reason.code
        if code != lastLoggedDecision {
            store.log("decision", code, s.action.reason.message)
            lastLoggedDecision = code
        }
        let failed = s.readError != nil
        if failed != lastReadFailed {
            store.log("read", failed ? "read.failed" : "read.recovered", failed ? "读取额度失败：\(s.readError ?? "")" : "读取恢复")
            lastReadFailed = failed
        }
    }

    /// Rare, actionable notifications only (see `NoticePolicy`). Successful opens are never announced.
    private func evaluateNotices(_ s: StatusSnapshot) {
        let c = s.config
        let attempts = store.loadAnchorLedger().attempts
        var input = NoticeInput(now: s.now, notificationsEnabled: c.automation.notifications,
                                automationOn: c.automation.openingAccepted && !c.isPaused(at: s.now) && c.strategy != nil,
                                reading: s.readError == nil ? s.reading : nil, readFailed: s.readError != nil,
                                runtimeMissing: s.runtimeMissing, accountType: s.account?.type, attempts: attempts)
        input.ledgerCorrupt = (try? store.loadAnchorLedgerChecked()) == nil
        var shown: [AppNotice] = []
        _ = try? store.updateState { state in
            shown = NoticePolicy.evaluate(input, memory: &state.notices)
        }
        for n in shown {
            store.log("notice", n.key, "通知：\(n.title) — \(n.body)")
            Notifier.post(n)
        }
    }

    // MARK: - Settings that apply immediately

    var needsOnboarding: Bool { snapshot?.config.needsOnboarding == true }
    private var openingBase = AppConfig()
    @Published var draft = OpeningDraft(AppConfig()) {
        didSet { if oldValue != draft { draftError = nil; savedAt = nil } }
    }
    @Published private(set) var draftError: String?
    @Published private(set) var savedAt: Date?
    @Published private(set) var editorGeneration = UUID()
    private var savedDraft: OpeningDraft { OpeningDraft(openingBase) }
    var hasChanges: Bool { draft != savedDraft }
    var needsConfirmation: Bool {
        draft.requiresConfirmation(from: savedDraft) || (openingBase.automation.openingAccepted && openingBase.strategy?.id != "targets")
    }

    /// Never rebase a pending edit onto a different plan, strategy or grant. Only immediate controls
    /// may advance the baseline; a revocation must also erase any grant in the in-memory editor.
    private func observeConfig(_ current: AppConfig) {
        guard current != openingBase else { return }
        if !hasChanges { resetDraft(to: current); return }
        var allowed = openingBase
        allowed.revision = current.revision
        allowed.updatedAt = current.updatedAt
        allowed.updatedBy = current.updatedBy
        allowed.language = current.language
        allowed.keepAwakeOnAC = current.keepAwakeOnAC
        allowed.automation.notifications = current.automation.notifications
        allowed.automation.launchAtLogin = current.automation.launchAtLogin
        allowed.automation.backgroundRequests = current.automation.backgroundRequests
        allowed.automation.ruleVersion = current.automation.ruleVersion
        allowed.paused = current.paused
        allowed.pausedUntil = current.pausedUntil
        if !current.automation.autoContinue && openingBase.automation.autoContinue {
            allowed.automation.autoContinue = false
            allowed.automation.autoContinueSince = current.automation.autoContinueSince
            draft.continuation = false
            draft.settings.allowDelayedContinuation = false
        }
        if allowed == current { openingBase = current }
        else { draftError = conflictMessage }
    }

    private var conflictMessage: String {
        tr("设置已在别处更改。草稿已保留，请还原后重新编辑。", "Settings changed elsewhere. Your draft is intact. Revert to load the latest settings before editing again.")
    }

    private func resetDraft(to config: AppConfig) {
        openingBase = config
        draft = OpeningDraft(config)
        draftError = nil
        savedAt = nil
        editorGeneration = UUID()
    }

    /// Discard is local and never writes. Even a corrupt file must not trap someone in the editor.
    func revertDraft() {
        resetDraft(to: reloadCached() ?? snapshot?.config ?? openingBase)
    }

    func changeMode(_ mode: OpeningMode) {
        draft.changeMode(mode, saved: savedDraft)
    }

    func setContinuation(_ on: Bool) {
        if !on && snapshot?.config.automation.autoContinue == true {
            guard apply({ $0.automation.autoContinue = false; $0.automation.autoContinueSince = nil }) else {
                draftError = lastError; return
            }
            store.log("config", "continue.off", "关闭额度恢复后自动继续")
        }
        draft.continuation = on
        if !on { draft.settings.allowDelayedContinuation = false }
    }

    func selectProfile(id: String) {
        guard let p = draft.choices.first(where: { $0.id == id }) else { draftError = conflictMessage; return }
        changeMode(.scheduled)
        draft.select(p)
    }

    func newProfile(copying base: RefreshProfile?) {
        guard !draft.creating else { return }
        var number = 1, name = tr("我的方案", "My plan")
        while draft.nameIssue(name, excluding: nil) != nil {
            number += 1; name = tr("方案 \(number)", "Plan \(number)")
        }
        let p = RefreshProfile(name: name, workBlocks: base?.workBlocks ?? [], refreshTimes: base?.refreshTimes ?? [],
                               continueAt: base?.continueAt ?? [])
        draft.select(p)
        changeMode(.scheduled)
        draft.creating = true
    }

    func deleteDraftProfile(id: String) {
        guard draft.profiles.count > 1, draft.activeID == id else { return }
        draft.profiles.removeAll { $0.id == id }
        draft.activeID = draft.profiles.first?.id
    }

    /// One compare-and-swap for the entire page. `enable` is only accepted during first-run setup.
    @discardableResult func saveDraft(confirmed: Bool = false, enable: Bool? = nil) -> Bool {
        guard (enable != nil) == needsOnboarding, hasChanges || enable != nil else { return false }
        if let issue = draft.issue { draftError = issue; return false }
        guard !needsConfirmation || confirmed else { return false }
        let base = openingBase, value = draft, now = Date()
        let saved: AppConfig
        do {
            saved = try store.update(expectRevision: base.revision, by: "app", now: now) { config in
                guard config == base else { throw StoreError.revisionConflict(expected: base.revision, actual: config.revision) }
                if value.profiles != base.effectiveProfiles || value.activeID != base.activeProfile?.id {
                    config.profiles = value.profiles
                    if let i = config.profiles.firstIndex(where: { $0.id == value.activeID }) {
                        config.profiles[i].name = config.profiles[i].name.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    config.activeProfileID = value.activeID
                    config.syncPlanFromActiveProfile()
                }
                config.applyOpening(value.settings, continuation: value.continuation, at: now)
                config.automation.autoContinueHours = min(ContinuationPlanner.maxHours, max(ContinuationPlanner.minHours, value.hours))
                if let enable {
                    config.onboardedAt = now
                    config.automation.backgroundRequests = enable
                    if enable { config.automation.ruleVersion = AutomationConsent.currentRuleVersion }
                }
            }
        } catch StoreError.revisionConflict {
            reloadCached(); draftError = conflictMessage; return false
        } catch {
            draftError = tr("保存失败：", "Could not save: ") + String(describing: error); return false
        }
        guard reloadAfterSaving(saved), let current = snapshot?.config else { draftError = lastError; return false }
        resetDraft(to: current)
        savedAt = now
        store.log("config", "opening.saved", "保存开窗设置：\(current.opening.mode.displayName) · \(value.scope)")
        if schedulerRunning { refresh(dispatch: automationSwitch) }
        return true
    }

    @Published private(set) var loginItemEnabled = LoginItem.isEnabled

    /// Turning automatic opening on accepts the current machine rule: this Mac's plan, using whichever eligible
    /// personal Plus login Codex currently has (no long-term account binding, launch scope 12-26).
    func setAutomation(_ on: Bool, clearPause: Bool = false) {
        guard apply(expectRevision: on ? snapshot?.config.revision : nil, {
            $0.automation.backgroundRequests = on
            // Switching on means "run my plan" (review 12-26: on + no strategy only observed, but looked green).
            if on && $0.strategy == nil { $0.strategy = StrategySelection(id: "targets") }
            if on { $0.automation.ruleVersion = AutomationConsent.currentRuleVersion }
            if on && clearPause { $0.paused = false }
        }) else { return }
        store.log("config", on ? "automation.on" : "automation.off", on ? "开启自动开窗" : "关闭自动开窗")
        if on && schedulerRunning { refresh() }
    }

    /// The menu panel's “Enable” switch. On = automatic opening accepted under the
    /// current machine rule and not paused; switching on also clears an indefinite pause and accepts the rule (an
    /// upgraded install sees it off until switched on — no separate "confirm rule" button).
    var automationSwitch: Bool {
        guard let c = snapshot?.config else { return false }
        return c.automation.openingAccepted && !c.paused
    }

    func setAutomationSwitch(_ on: Bool) {
        setAutomation(on, clearPause: snapshot?.config.paused == true)
    }

    /// "Pause for today": until the next midnight in the plan's time zone. Indefinite pause still wins.
    func pauseForToday() {
        let cal = (snapshot?.config.plan ?? Plan()).calendar()
        let midnight = cal.startOfDay(for: Date()).addingTimeInterval(86_400)
        let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? midnight
        guard apply({ $0.pausedUntil = TemporaryPause(until: next) }) else { return }
        store.log("config", "pause.today", "今天暂停至 \(UIText.time(next, cal))")
    }

    func resumeFromTodayPause() {
        guard apply({ $0.pausedUntil = nil }) else { return }
        store.log("config", "pause.today_cleared", "取消今天暂停")
        refresh()
    }

    func setNotifications(_ on: Bool) {
        guard apply({ $0.automation.notifications = on }) else { return }
        if on { Notifier.requestAuthorization() }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            apply { $0.automation.launchAtLogin = on }
        } catch {
            lastError = tr("无法\(on ? "开启" : "关闭")开机自动启动：", "Could not turn \(on ? "on" : "off") open at login: ") + error.localizedDescription
        }
        loginItemEnabled = LoginItem.isEnabled
    }

    func refreshLoginItemState() { loginItemEnabled = LoginItem.isEnabled }

    /// Why the app will not open windows right now, if anything stops it. Shared by the overview and the menu panel.
    func blockingMessage(_ s: StatusSnapshot) -> String? {
        if let block = s.executability.block { return block.message }
        if s.executability.waiting { return tr("暂时读不到额度（或读数矛盾），不会发送", "Cannot read the quota right now (or the reading is contradictory); nothing will be sent") }
        if let block = s.standingBlock { return block.message }
        if StatusService.blockingCodes.contains(s.action.reason.code) { return s.action.reason.message }
        return nil
    }

    /// The anchor ledger exists but cannot be read (automatic opening is stopped until repaired).
    var ledgerCorrupt: Bool { (try? store.loadAnchorLedgerChecked()) == nil }

    /// Path of the bundled `smoo` command (shown so users and Codex can call it without hunting inside the bundle).
    nonisolated static var cliPath: String? {
        let p = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bin/smoo").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    /// Older configs planned per weekday; profiles apply every day (user decision 2026-12-25).
    private func migrateIfNeeded() {
        guard let config = try? store.load(), config.profiles.isEmpty, !config.effectiveProfiles.isEmpty else { return }
        var changed = false
        if apply(expectRevision: config.revision, by: "app-migration", { changed = $0.migrateToProfilesIfNeeded() }), changed {
            store.log("config", "profile.migrated", "旧的按星期计划已迁移为每天相同的方案「\(activeProfile?.name ?? "我的方案")」")
        }
    }

    // MARK: - Profiles

    var profiles: [RefreshProfile] { snapshot?.config.effectiveProfiles ?? [] }
    var activeProfile: RefreshProfile? { snapshot?.config.activeProfile }

    /// Read timing metadata once per analysis. The editor can preview different scopes locally on the same sample.
    func loadHabitHistory(days: Int, completion: @escaping (Result<[DateInterval], Error>) -> Void) {
        let store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> [DateInterval] in
                let config = try store.load()
                guard let runtime = CodexRuntimeLocator.candidates(configured: config.codexPath).first else {
                    throw AppServerError.launchFailed(tr("未找到 Codex", "No Codex runtime found"))
                }
                return try ThreadInspector.turnIntervals(runtime: runtime, clientVersion: AppModel.version, days: days)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Only report a successful change once the UI has read back the committed revision.
    private func reloadAfterSaving(_ saved: AppConfig) -> Bool {
        guard let current = reloadCached() else { return false }
        guard current.revision == saved.revision else {
            lastError = tr("设置已更改，请检查最新内容。", "Settings changed. Please check the latest values.")
            return false
        }
        lastError = nil
        return true
    }

    @discardableResult
    private func apply(expectRevision: Int? = nil, by actor: String = "app",
                       _ mutate: (inout AppConfig) throws -> Void) -> Bool {
        do {
            let saved = try store.update(expectRevision: expectRevision, by: actor, mutate)
            return reloadAfterSaving(saved)
        } catch {
            reloadCached()
            lastError = "\(error)"
            return false
        }
    }

    func setKeepAwakeOnAC(_ on: Bool) {
        apply { $0.keepAwakeOnAC = on }
    }

    /// Re-read local policy, never a potentially stale quota snapshot. A CLI pause/off must also release the assertion.
    private func syncIdleSleep() {
        if schedulerRunning, sleepConfigMonitor == nil {
            sleepConfigMonitor = ScheduleDirectoryMonitor(directory: store.directory) { [weak self] invalidated in
                guard let self, self.schedulerRunning else { return }
                if invalidated { self.sleepConfigMonitor = nil }
                self.syncIdleSleep()
            }
        }
        let config = try? store.load()
        let preference = config?.keepAwakeOnAC ?? false
        if keepAwakeOnAC != preference { keepAwakeOnAC = preference }
        guard schedulerRunning, sleepConfigMonitor != nil, preference, let config else {
            idleSleep.setEligible(false)
            return
        }
        idleSleep.setEligible(config.allowsIdleSleepPrevention(at: Date(), ledgerCorrupt: ledgerCorrupt))
    }

    private func updateActivity(_ config: AppConfig) {
        let wanted = schedulerRunning && config.automation.openingAccepted && config.strategy != nil
        let watchBoundary = wanted && !config.paused && config.opening.mode == .scheduled && config.opening.missed == .skip
        if watchBoundary, boundaryTimer == nil {
            observeBoundary()
            let tick = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.observeBoundary() }
            }
            RunLoop.main.add(tick, forMode: .common)
            boundaryTimer = tick
        } else if !watchBoundary, let tick = boundaryTimer {
            tick.invalidate()
            boundaryTimer = nil
            boundaryClock = OpeningClock()
        }
        if wanted, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                             reason: "按计划在到点时开窗")
        } else if !wanted, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    /// Re-check exactly when the engine asks (planned anchor time, window reset) if that is before the next poll.
    private func schedulePlanTimer(_ s: StatusSnapshot) {
        planTimer?.invalidate()
        planTimer = nil
        var checks = [s.action.nextCheck].compactMap { $0 }
        if s.window.phase == .active, let reset = s.window.resetsAt {
            checks.append(reset)
            if s.config.automation.autoContinue, (s.window.usedPercent ?? 0) >= 90 {
                checks.append(s.now.addingTimeInterval(180))
            }
        }
        if case .fixed(let reset) = s.reading?.weeklyResetEvidence { checks.append(reset) }
        guard let next = checks.filter({ $0 > s.now }).min() else { return }
        let delay = next.timeIntervalSince(Date())
        // Even a reset a second away (or crossed while reading) must not wait another ten minutes.
        guard delay <= Self.pollSeconds else { return }
        let t = Timer(timeInterval: max(0.5, delay + 0.5), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        planTimer = t
    }

    /// Skip mode observes a clock edge independently of the quota poll. A fresh poll after the edge
    /// already forecasts tomorrow. Only the executor's own fresh reads may authorize this exact target.
    private func observeBoundary() {
        guard schedulerRunning, let s = snapshot else { return }
        if let target = observedTarget(at: Date(), config: s.config) { maybeAnchor(s, expectedTarget: target) }
    }

    func observedTarget(at now: Date, config: AppConfig) -> Date? {
        guard config.opening.configured, config.opening.mode == .scheduled, config.opening.missed == .skip,
              config.automation.openingAccepted, config.strategy != nil, !config.isPaused(at: now) else {
            boundaryClock = OpeningClock()
            return nil
        }
        return boundaryClock.check(at: now, config: config, busy: isAnchoring)?.expectedTarget
    }

    private func maybeAnchor(_ s: StatusSnapshot, expectedTarget: Date? = nil) {
        let c = s.config
        guard schedulerRunning, c.automation.openingAccepted, !c.isPaused(at: Date()), c.strategy != nil, !isAnchoring else { return }
        if c.opening.mode == .scheduled && c.opening.missed == .skip {
            guard expectedTarget != nil, SendGate.ruleBlock(config: c, now: Date(), ledgerCorrupt: ledgerCorrupt) == nil else { return }
        } else {
            guard expectedTarget == nil, s.source == "live", s.executability.canSend else { return }
            if case .wait(_, let planned, let reason) = s.action {
                guard reason.code == "engine.confirm_first" || (planned.map { $0.timeIntervalSince(s.now) <= 30 } ?? false) else { return }
            }
            if let block = AnchorPolicy.blockReason(store.loadAnchorLedger(), now: Date(), windowLength: 300 * 60, accountTag: s.reading?.accountTag) {
                lastExecutorReason = block
                return
            }
        }
        let signature = c.dispatchSignature
        isAnchoring = true
        let store = self.store
        DispatchQueue.global(qos: .utility).async {
            let result: AnchorRunResult
            do {
                result = try AnchorExecutor.live(store: store, clientVersion: AppModel.version)
                    .run(trigger: .scheduled, expectedTarget: expectedTarget) { _ in
                        (try? store.load().dispatchSignature) == signature
                    }
            } catch {
                result = .skipped(Reason("executor.unavailable", "\(error)"), nil)
            }
            DispatchQueue.main.async {
                self.isAnchoring = false
                self.lastExecutorReason = result.reason
                self.lastContinuationRun = store.loadContinuationLedger().lastRun
                self.reloadCached()
            }
        }
    }

    private var pendingScheduledRefresh = false

    func refresh(confirm: Bool = false, dispatch: Bool = true) {
        guard !isRefreshing else {
            if dispatch { pendingScheduledRefresh = true }
            return
        }
        isRefreshing = true
        let store = self.store
        let count = confirm ? 2 : 1
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try Self.read(store: store, count: count) }
            DispatchQueue.main.async {
                self.isRefreshing = false
                guard self.schedulerRunning else { return }
                self.syncIdleSleep()
                switch result {
                case .success(let s):
                    // A read started before Save or Cancel must not put the old setup screen back.
                    if let current = self.snapshot, current.config.revision > s.config.revision {
                        self.reloadCached()
                        if dispatch { self.pendingScheduledRefresh = true }
                        break
                    }
                    self.snapshot = s
                    self.lastError = s.readError
                    if dispatch { self.persistPlannedAnchor(s.action.plannedAnchor) }
                    self.afterLiveSnapshot(s, dispatch: dispatch)
                    // Only a background read may schedule a dispatch-capable confirmation.
                    if dispatch && !s.window.confirmed && s.window.phase == .unanchored && count == 1 && !self.isAnchoring {
                        self.scheduleConfirmation()
                    }
                case .failure(let e):
                    self.lastError = "\(e)"
                }
                if self.pendingScheduledRefresh {
                    self.pendingScheduledRefresh = false
                    self.refresh()
                }
            }
        }
    }

    /// Same pipeline as the CLI, with the number of reads the UI needs.
    nonisolated static func read(store: ConfigStore, count: Int) throws -> StatusSnapshot {
        var snap = try StatusService.snapshot(store: store, live: true, confirm: false, clientVersion: version)
        guard count > 1 else { return snap }
        Thread.sleep(forTimeInterval: confirmDelay)
        snap = try StatusService.snapshot(store: store, live: true, confirm: false, clientVersion: version)
        return snap
    }

    func setPaused(_ paused: Bool) {
        apply { $0.paused = paused }
    }

    // MARK: - Power events

    private func observePowerEvents() {
        let center = NSWorkspace.shared.notificationCenter
        func add(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in body() }
            })
        }
        add(NSWorkspace.willSleepNotification) { [weak self] in
            guard let self else { return }
            self.boundaryClock = OpeningClock()
            _ = try? self.store.updateState { $0.beginSleep(at: Date()) }
            self.store.log("power", "power.sleep", "系统进入睡眠")
        }
        add(NSWorkspace.didWakeNotification) { [weak self] in self?.handleWake() }
        add(NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in self?.handleWake() }
        // Screen back on while the system stayed awake: nothing was missed, just refresh the numbers.
        add(NSWorkspace.screensDidWakeNotification) { [weak self] in self?.refresh() }
    }

    /// Woke up (or the user unlocked the Mac): close the sleep window, note missed anchors, re-decide now.
    private func handleWake() {
        let now = Date()
        lastWakeAt = now
        var detected: MissedAnchor?
        _ = try? store.updateState {
            $0.endSleep(at: now)
            detected = $0.reconcileMissedAnchor(now: now)
        }
        store.log("power", "power.wake", "系统唤醒，立即重排")
        if let detected {
            lastMiss = detected
            store.log("power", "anchor.missed_sleep", "计划 \(UIText.time(detected.plannedAt, .current)) 开窗时系统在睡眠，未补发")
        }
        reloadCached()
        refresh()
        // A second read a moment later resolves "possibly idle" into a confirmed state.
        scheduleConfirmation(after: 8)
    }

    private func scheduleConfirmation(after delay: TimeInterval? = nil) {
        guard confirmTimer == nil else { return }
        confirmTimer = Timer.scheduledTimer(withTimeInterval: delay ?? Self.confirmDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.confirmTimer = nil
                self?.refresh()
            }
        }
    }

    private func persistPlannedAnchor(_ anchor: Date?) {
        var probe = store.loadState()
        guard probe.notePlannedAnchor(anchor) else { return }
        // Mutate under the lock instead of overwriting the whole file (other fields may have changed meanwhile).
        _ = try? store.updateState { _ = $0.notePlannedAnchor(anchor) }
    }

    /// Menu-bar state by shape (launch scope 12-26 §5): paused, needs attention, running (a window is open), idle.
    var menuIconState: MenuBarIcon.State {
        guard let s = snapshot else { return .idle }
        if s.config.isPaused(at: Date()) { return .paused }
        if s.window.phase == .unknown && s.readError != nil { return .attention }
        if model_ledgerCorrupt { return .attention }
        return s.window.phase == .active ? .running : .idle
    }

    private var model_ledgerCorrupt: Bool { ledgerCorrupt }
}

enum UIText {
    static func time(_ d: Date, _ cal: Calendar, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.timeZone = cal.timeZone
        f.dateFormat = cal.isDate(d, inSameDayAs: now) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }

    static func window(_ v: ShortWindowView, _ cal: Calendar) -> String {
        switch v.phase {
        case .active:
            let r = v.resetsAt.map { time($0, cal) } ?? "?"
            let used = v.usedPercent.map { "\(Int($0))%" } ?? "—"
            return tr("进行中 · 已用 \(used) · \(r) 刷新", "Running · \(used) used · refreshes \(r)")
        case .unanchored:
            return v.confirmed ? tr("空闲（未开窗）", "Idle (no window)") : tr("可能空闲（正在读第二次确认）", "Probably idle (confirming with a second read)")
        case .notApplicable:
            return tr("账号没有短周期窗口", "This account has no short window")
        case .unknown:
            return tr("状态未知", "Unknown")
        }
    }

    static func strategyName(_ sel: StrategySelection?) -> String {
        guard let sel else { return tr("未选择（只观察）", "None (observe only)") }
        return StrategyNames.name(sel.id)
    }
}
