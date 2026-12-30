import AppKit
import QWSCodex
import QWSCore
import SwiftUI

/// One window for everything: first-run setup, then Overview / Plan / Stats.
/// Fixed size (review 12-26 v2): switching tabs, loading data or showing a warning never resizes or moves the
/// window; content that does not fit scrolls, and the main actions stay reachable.
struct MainWindow: View {
    @EnvironmentObject var model: AppModel
    /// Target outer size; shrunk to the screen's visible area on small displays.
    static let preferredSize = CGSize(width: 680, height: 640)

    /// `--tab plan|stats` (development) opens a specific tab.
    @State private var tab: String = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--tab"), i + 1 < args.count { return args[i + 1] }
        return "overview"
    }()

    var body: some View {
        Group {
            if model.needsOnboarding {
                OnboardingView()
            } else {
                TabView(selection: $tab) {
                    scrolling(OverviewView()).tabItem { Text(tr("概览", "Overview")) }.tag("overview")
                    scrolling(PlanView()).tabItem { Text(tr("计划", "Plan")) }.tag("plan")
                    scrolling(StatsView()).tabItem { Text(tr("统计", "Statistics")) }.tag("stats")
                    #if DEBUG
                    LogView().tabItem { Text(tr("日志", "Log")) }.tag("log")   // development builds only
                    #endif
                }
                .padding(.top, 6)
            }
        }
        .frame(minWidth: 640, idealWidth: Self.preferredSize.width, maxWidth: .infinity,
               minHeight: 480, idealHeight: Self.preferredSize.height, maxHeight: .infinity)
        .onAppear { model.refreshLoginItemState() }
    }

    private func scrolling<V: View>(_ content: V) -> some View {
        ScrollView(.vertical) {
            content.frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) })
        }
    }
}

// MARK: - First run

struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @State private var draft: RefreshProfile = OnboardingView.defaultProfile
    @State private var launchAtLogin = true
    @State private var notifications = true

    static var defaultProfile: RefreshProfile {
        .standardDay(name: tr("我的方案", "My plan"))
    }

    /// Codex present, signed in with a subscription, and the reading carries the evidence background sending needs
    /// (5-hour window, weekly period, usage permission, account id). A 240-minute window is NOT ready (review 12-26 v2).
    private var codexReady: Bool {
        guard let s = model.snapshot, !s.runtimeMissing, s.readError == nil else { return false }
        let reading = s.reading
        let accountType = s.account?.type ?? reading?.accountType
        return QuotaEvidence.firstFailure(reading: reading, accountType: accountType, now: s.now,
                                          minWeeklyRemaining: s.config.safety.minWeeklyRemainingPercent) == nil
            && s.window.phase != .notApplicable && reading?.accountTag != nil
    }

    private var detecting: Bool { model.snapshot == nil || model.isRefreshing }

    var body: some View {
        // The setup scrolls; the decision row (consent text + buttons) is pinned at the bottom so the primary
        // action is reachable on small screens and with larger text (review 12-26 v2).
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 12) {
                            AppIconView(size: 44)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Brand.name).font(.system(size: 26, weight: .bold))
                                Text(Brand.subtitle).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            LanguageSwitch()
                        }
                        Text(tr("让 Codex 的 5 小时额度在你工作中途恢复。", "Have Codex\u{2019}s 5-hour quota refresh in the middle of your work."))
                            .font(.title3).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            codexCheck
                            if !codexReady && model.snapshot != nil {
                                Button(tr("重新检测", "Check again")) { model.refresh(dispatch: false) }.controlSize(.small)
                            }
                        }
                        .padding(.top, 4)
                    }
                    ProfileEditor(profile: draft, autoSave: false) { draft = $0 }
                    Card {
                        SwitchRow(title: tr("开机自动启动", "Open at login"), detail: tr("登录后在菜单栏后台运行，不打扰你", "Runs quietly in the menu bar after you log in"), isOn: $launchAtLogin,
                                  disabled: !LoginItem.isAvailable)
                        Divider()
                        SwitchRow(title: tr("出问题时通知我", "Notify me about problems"), detail: tr("例如自动开窗连续失效；一切正常时不会通知", "e.g. automatic opening keeps failing; silent when all is well"), isOn: $notifications,
                                  disabled: !Notifier.isAvailable)
                    }
                }
                .padding(22)
            }
            Divider()
            HStack(alignment: .center, spacing: 16) {
                consentText
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    Button(codexReady ? tr("启用自动开窗", "Turn on automatic opening") : tr("保存方案", "Save plan")) {
                        model.completeOnboarding(profile: draft, enableAutomation: codexReady,
                                                 launchAtLogin: launchAtLogin, notifications: notifications)
                    }
                    .buttonStyle(.borderedProminent)
                    // Enter acts on the primary action only once the state is known, so a detection finishing
                    // mid-typing cannot turn a keystroke into "enable" (review 12-26 v2).
                    .keyboardShortcut(codexReady ? .defaultAction : nil)
                    .controlSize(.large)
                    .disabled(draft.isEmpty)
                    if codexReady {
                        Button(tr("仅查看，不自动开窗", "View only, never open automatically")) {
                            model.completeOnboarding(profile: draft, enableAutomation: false,
                                                     launchAtLogin: launchAtLogin, notifications: notifications)
                        }
                        .buttonStyle(.link).font(.caption)
                    }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
        .background(Color.gray.opacity(0.07))
    }

    /// State the actual openings the user is authorizing, including evening starts that cross midnight.
    private var consentText: some View {
        let times = draft.openingTimes.map(\.description).joined(separator: tr("、", ", "))
        return VStack(alignment: .leading, spacing: 3) {
            if times.isEmpty {
                Text(tr("没有安排开窗，保存后不会自动开窗。", "No openings scheduled. Saving this plan will not open any windows.")).foregroundStyle(.secondary)
            } else {
                Text(tr("每天尝试开窗：\(times)", "Try to open daily at \(times)")).fontWeight(.semibold)
                Text(tr("第一次计费请求开始 5 小时窗口。自动开窗消耗少量额度，不增加额度；关闭窗口后仍在后台运行，可在菜单栏暂停。", "The first billable request starts a five-hour window. Automatic opening uses a little quota and adds none. It keeps running after you close this window; pause it from the menu bar."))
                    .foregroundStyle(.secondary)
                DisclosureGroup(tr("如何工作", "How it works")) {
                    Text(MachineRule.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
            if !codexReady && model.snapshot != nil {
                Text(tr("Codex 还没就绪：先保存方案，检测通过后在「概览」里打开自动开窗。", "Codex is not ready: save the plan now and turn on automatic opening in Overview once the check passes.")).foregroundStyle(Palette.warn)
            }
        }
    }

    @ViewBuilder
    private var codexCheck: some View {
        let s = model.snapshot
        if s?.runtimeMissing == true {
            Pill(text: tr("没有找到 Codex：请先安装 ChatGPT（Codex）桌面版并登录", "Codex not found: install the ChatGPT (Codex) desktop app and sign in"), color: .red, systemImage: "xmark")
        } else if let s, let type = s.account?.type ?? s.reading?.accountType {
            let failure = QuotaEvidence.firstFailure(reading: s.reading, accountType: type, now: s.now,
                                                     minWeeklyRemaining: s.config.safety.minWeeklyRemainingPercent)
            if type != "chatgpt" {
                Pill(text: tr("当前 Codex 不是 ChatGPT 订阅登录，5 小时额度窗口不适用", "Codex is not signed in with a ChatGPT subscription; the 5-hour window does not apply"), color: Palette.warn, systemImage: "exclamationmark")
            } else if s.window.phase == .notApplicable {
                Pill(text: tr("这个账号没有 5 小时额度窗口，无需调度", "This account has no 5-hour window; nothing to schedule"), color: Palette.warn, systemImage: "exclamationmark")
            } else if let failure {
                Pill(text: tr("已登录 ChatGPT，但不能自动开窗：", "Signed in to ChatGPT, but automatic opening is not possible: ") + failure.message, color: Palette.warn, systemImage: "exclamationmark")
            } else if s.reading?.accountTag == nil {
                Pill(text: tr("已登录 ChatGPT，但后端没有返回账号标识，无法确认是同一账号", "Signed in to ChatGPT, but no account id was returned; cannot check it is the same account"), color: Palette.warn, systemImage: "exclamationmark")
            } else {
                Pill(text: tr("已检测到 Codex · ChatGPT 订阅登录", "Codex found · ChatGPT subscription") + (s.reading?.planType.map { " · \($0)" } ?? ""), color: Palette.good,
                     systemImage: "checkmark")
            }
        } else if s?.readError != nil {
            Pill(text: tr("读不到 Codex 额度：请打开 Codex 确认已登录", "Cannot read the Codex quota: open Codex and check you are signed in"), color: Palette.warn, systemImage: "exclamationmark")
        } else {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(tr("正在检测 Codex…", "Checking Codex…")).font(.callout) }
        }
    }
}

// MARK: - Overview

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @State private var copiedCLI = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = model.snapshot {
                statusCard(s)
            }
            settingsCard
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Status

    @ViewBuilder
    private func statusCard(_ s: StatusSnapshot) -> some View {
        let cal = s.config.plan.calendar()
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(caption(s)).font(.caption).foregroundStyle(.secondary)
                    Text(headline(s, cal)).font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                    Text(subtitle(s, cal)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    statePill(s)
                    if model.isRefreshing || model.isAnchoring {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { model.refresh(dispatch: false) } label: {
                            Label(tr("刷新读数", "Refresh readings"), systemImage: "arrow.clockwise")
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help(tr("只重新读取额度，不手动开窗", "Read the quota again; does not open a window"))
                    }
                }
            }
            TodayTimeline(blocks: s.today, windows: s.todayWindows(calendar: cal), now: s.now, calendar: cal)
                .padding(.top, 2)
            if let drift = targetDrift(s, cal) {
                Label(drift, systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(alignment: .top, spacing: 0) {
                fact(tr("周额度", "Weekly quota"), s.reading?.weekly.map { tr("已用 \(Int($0.usedPercent.rounded()))%", "\(Int($0.usedPercent.rounded()))% used") } ?? "—",
                     detail: weeklyDetail(s, cal))
                fact(tr("当前方案", "Current plan"), s.config.activeProfile?.name ?? "—",
                     detail: s.config.activeProfile.map { $0.openingTimes.map(\.description).joined(separator: " · ") })
                fact(tr("上次开窗", "Last opened"), s.lastAnchor.map { UIText.time($0.startedAt, cal, now: s.now) } ?? "—",
                     detail: s.lastAnchor.map { anchorStatus($0) })
            }
            if !s.route.looksLikeOfficialRoute {
                Label(tr("Codex 配置了第三方线路；自动开窗仍只走官方线路，但你平时的请求可能不计入订阅额度。", "Codex is configured with a third-party route; automatic opening still uses the official route, but your own requests may not count toward the subscription."), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func weeklyDetail(_ s: StatusSnapshot, _ cal: Calendar) -> String? {
        guard let reading = s.reading else { return nil }
        switch reading.weeklyResetEvidence {
        case .fixed(let time) where time > s.now:
            return tr("\(UIText.time(time, cal, now: s.now)) 预计重置", "Expected reset \(UIText.time(time, cal, now: s.now))")
        case .floating: return tr("下次重置尚未固定", "Next reset not fixed yet")
        default: return nil
        }
    }

    /// "目标 16:00 · 实际 17:01 · 沿用上一窗口" — target refresh, actual refresh and why they differ (review 12-26 v2:
    /// "the relay is fast, the target can still be an hour off"; do not let it look like the relay got stuck).
    private func targetDrift(_ s: StatusSnapshot, _ cal: Calendar) -> String? {
        guard let a = s.recentAnchors.last(where: { $0.status == .confirmed || $0.status == .preempted }),
              let target = a.targetAt, let actual = a.resetsAt,
              s.now.timeIntervalSince(actual) < 6 * 3600 else { return nil }
        let off = actual.timeIntervalSince(target)
        guard abs(off) >= 10 * 60 else { return nil }
        let minutes = Int((abs(off) / 60).rounded())
        let amount = minutes >= 60 ? tr("\(minutes / 60) 小时", "\(minutes / 60) h") + (minutes % 60 > 0 ? tr(" \(minutes % 60) 分", " \(minutes % 60) min") : "") : tr("\(minutes) 分钟", "\(minutes) min")
        let why: String
        if a.status == .preempted {
            why = tr("窗口已被你自己开启，沿用实际窗口", "you opened the window yourself; your window was kept")
        } else if a.reasonCode == "targets.anchor_late_within_block" {
            // The previous window was still running at the ideal open time, so this one could only start later.
            why = off > 0 ? tr("理想开窗时上一窗口还在进行（或 Mac 未醒），开窗晚了，刷新随之推后 \(amount)", "the previous window was still running at the ideal time (or the Mac was asleep), so it opened late and the refresh moved \(amount) later") : tr("提前 \(amount)", "\(amount) early")
        } else {
            why = off > 0 ? tr("晚 \(amount)", "\(amount) late") : tr("早 \(amount)", "\(amount) early")
        }
        return tr("目标 \(UIText.time(target, cal, now: s.now)) · 实际 \(UIText.time(actual, cal, now: s.now)) · \(why)", "Target \(UIText.time(target, cal, now: s.now)) · actual \(UIText.time(actual, cal, now: s.now)) · \(why)")
    }

    private func caption(_ s: StatusSnapshot) -> String {
        switch s.window.phase {
        case .active: return tr("5 小时窗口进行中 · 下次刷新", "5-hour window running · next refresh")
        case .unanchored: return tr("5 小时窗口", "5-hour window")
        case .notApplicable, .unknown: return tr("5 小时窗口", "5-hour window")
        }
    }

    private func headline(_ s: StatusSnapshot, _ cal: Calendar) -> String {
        switch s.window.phase {
        case .active: return s.window.resetsAt.map { UIText.time($0, cal, now: s.now) } ?? tr("进行中", "Running")
        case .unanchored: return tr("空闲", "Idle")
        case .notApplicable: return tr("不适用", "N/A")
        case .unknown: return tr("暂时读不到", "No reading")
        }
    }

    /// Order (review 12-26): what blocks the app → the confirmed window → the next planned action; cached data
    /// is labelled with its read time.
    private func subtitle(_ s: StatusSnapshot, _ cal: Calendar) -> String {
        let c = s.config
        var parts: [String] = []
        if let block = blockingMessage(s) {
            parts.append(block)
        } else {
            if s.window.phase == .active, let used = s.window.usedPercent { parts.append(tr("已用 \(Int(used.rounded()))%", "\(Int(used.rounded()))% used")) }
            if model.isAnchoring {
                parts.append(tr("正在开窗…", "Opening…"))
            } else if let next = s.forecast.first(where: { $0.kind == .appAnchor }) {
                parts.append(tr("下次开窗 \(UIText.time(next.time, cal, now: s.now))", "next opening \(UIText.time(next.time, cal, now: s.now))"))
            } else if c.automation.backgroundRequests, s.window.phase == .unanchored {
                parts.append(s.action.reason.message)
            }
        }
        if s.source != "live", let r = s.reading { parts.append(tr("读于 \(UIText.time(r.readAt, cal, now: s.now))（缓存）", "read at \(UIText.time(r.readAt, cal, now: s.now)) (cached)")) }
        return parts.joined(separator: " · ")
    }

    /// Why the app will not open windows right now, if anything stops it.
    private func blockingMessage(_ s: StatusSnapshot) -> String? { model.blockingMessage(s) }

    private func statePill(_ s: StatusSnapshot) -> Pill {
        let c = s.config
        if c.paused { return Pill(text: tr("已暂停", "Paused"), color: .secondary, systemImage: "pause.fill") }
        if let p = c.pausedUntil, p.isActive(at: s.now) { return Pill(text: tr("今天已暂停", "Paused today"), color: .secondary, systemImage: "moon.zzz") }
        if !c.automation.backgroundRequests { return Pill(text: tr("自动开窗关闭", "Automatic opening off"), color: .secondary, systemImage: "power") }
        if model.ledgerCorrupt { return Pill(text: tr("已停止", "Stopped"), color: .red, systemImage: "xmark") }
        if blockingMessage(s) != nil {
            // A different account than the one the user consented for: offer to confirm once, right here.
            if s.config.automation.needsRuleConfirmation {
                return Pill(text: tr("规则待确认", "Confirm rule"), color: Palette.warn, systemImage: "person.crop.circle.badge.questionmark")
            }
            if s.executability.block?.code == "engine.paused_today" {
                return Pill(text: tr("今天已暂停", "Paused today"), color: .secondary, systemImage: "moon.zzz")
            }
            return Pill(text: tr("暂不开窗", "Not opening"), color: Palette.warn, systemImage: "exclamationmark")
        }
        return Pill(text: tr("自动开窗运行中", "Automatic opening on"), color: Palette.good, systemImage: "checkmark")
    }

    private func anchorStatus(_ a: AnchorAttempt) -> String {
        switch a.status {
        case .confirmed: return tr("已确认", "confirmed") + (a.resetsAt.map { tr("，\(UIText.time($0, .current)) 刷新", ", refreshes \(UIText.time($0, .current))") } ?? "")
        case .preempted: return tr("已被别处开启", "already opened elsewhere")
        case .notCounted: return tr("未生效", "did not count")
        case .failed: return tr("失败", "failed")
        case .unverified: return tr("未确认", "unverified")
        case .abandoned: return tr("中断", "interrupted")
        case .sending: return tr("进行中", "in progress")
        }
    }

    private func fact(_ title: String, _ value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Settings

    private var settingsCard: some View {
        let c = model.snapshot?.config
        return Card(tr("设置", "Settings")) {
            // Notes only where the title alone could mislead: the two switches that spend quota.
            SwitchRow(title: tr("自动开窗", "Automatic opening"),
                      isOn: Binding(get: { model.automationSwitch }, set: { model.setAutomationSwitch($0) }))
            Divider()
            AutoContinueRow()
            Divider()
            SwitchRow(title: tr("接电时防止自动睡眠", "Prevent idle sleep on AC power"),
                      isOn: Binding(get: { model.keepAwakeOnAC }, set: { model.setKeepAwakeOnAC($0) }))
                .help(tr("仅在自动开窗启用且有计划时生效。屏幕可以熄灭。", "Only while automatic opening is enabled with a schedule. The display can turn off."))
                .accessibilityIdentifier("keepAwakeOnAC")
            Divider()
            SwitchRow(title: tr("开机自动启动", "Open at login"),
                      isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLaunchAtLogin($0) }),
                      disabled: !LoginItem.isAvailable)
            if LoginItem.needsApproval {
                HStack {
                    Text(tr("需要在系统设置里允许", "Needs approval in System Settings")).font(.caption).foregroundStyle(.orange)
                    Button(tr("打开登录项设置", "Open Login Items")) { LoginItem.openSystemSettings() }.controlSize(.small)
                }
            }
            Divider()
            SwitchRow(title: tr("通知", "Notifications"),
                      isOn: Binding(get: { c?.automation.notifications ?? false }, set: { model.setNotifications($0) }),
                      disabled: !Notifier.isAvailable)
            Divider()
            HStack {
                Text(tr("语言", "Language")).font(.system(size: 13))
                Spacer()
                LanguageSwitch()
            }
            Divider()
            AboutRow(copiedCLI: $copiedCLI).id(model.language)
        }
    }
}

/// Project pages open in the default browser; no release asset is selected or installed by the app.
struct AboutRow: View {
    @Binding var copiedCLI: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(Brand.name) \(QWSVersion.display)").font(.system(size: 13))
                .help((Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).map { tr("构建 \($0)", "Build \($0)") } ?? QWSVersion.display)
            Spacer()
            Menu(tr("更多", "More")) {
                if let pages = ProjectLinks.bundledGitHub {
                    Link(tr("GitHub 主页", "GitHub home"), destination: pages.home)
                    Link(tr("问题反馈", "Report an issue"), destination: pages.issues)
                    Link(tr("查看新版本", "View releases"), destination: pages.releases)
                } else {
                    Text(tr("此构建未配置 GitHub 链接", "GitHub links unavailable in this build"))
                }
                Link(tr("邮件反馈：\(ProjectLinks.feedbackAddress)", "Email: \(ProjectLinks.feedbackAddress)"), destination: ProjectLinks.feedbackURL)
                if let path = AppModel.cliPath {
                    Divider()
                    Button(copiedCLI ? tr("已复制", "Copied") : tr("复制命令行路径", "Copy CLI path")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(path, forType: .string)
                        copiedCLI = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedCLI = false }
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }
}

/// "额度恢复后自动继续" (launch scope 12-26 §2): one switch, an integer-hours look-back, an on-demand result line.
struct AutoContinueRow: View {
    @EnvironmentObject var model: AppModel
    @State private var confirming = false
    @State private var showLast = false
    @State private var hoursText = ""
    @State private var editingHours = false
    @FocusState private var hoursFocused: Bool

    var body: some View {
        let a = model.snapshot?.config.automation
        let on = a?.autoContinue ?? false
        VStack(alignment: .leading, spacing: 8) {
            SwitchRow(title: tr("开窗时可自动继续", "Allow continuation at opening"),
                      isOn: Binding(get: { on }, set: { v in if v { confirming = true } else { model.setAutoContinue(false) } }))
            if on {
                HStack(spacing: 6) {
                    Text(tr("回查", "Look back")).font(.callout)
                    hoursField(current: a?.autoContinueHours ?? 24)
                    Text(tr("小时内的中断", "hours")).font(.callout)
                    Spacer()
                    if model.lastContinuationRun != nil {
                        Button(showLast ? tr("收起", "Hide") : tr("记录", "Record")) { showLast.toggle() }
                            .buttonStyle(.link).font(.callout)
                    }
                }
                if model.activeProfile?.continueAt.isEmpty != false {
                    Text(tr("未选择开窗时点，不会自动继续。请在「计划」点要续跑的时间。", "No openings selected. Choose a time in Plan to allow continuation there."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if showLast, let r = model.lastContinuationRun { Text(ContinuationText.summary(r)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .sheet(isPresented: $confirming) {
            AutoContinueConfirm(hours: a?.autoContinueHours ?? 24) { accepted in
                confirming = false
                if accepted { model.setAutoContinue(true) }
            }
        }
    }

    /// Typed integer hours (1–72) with a dropdown of common values.
    /// Shown as plain text; becomes an editable integer field only when clicked (so it is never the window's
    /// initial focus). Enter or clicking elsewhere commits; values clamp to 1–72. A dropdown offers common values.
    @ViewBuilder
    private func hoursField(current: Int) -> some View {
        HStack(spacing: 2) {
            if editingHours {
                TextField("", text: Binding(get: { hoursText }, set: { hoursText = $0.filter(\.isNumber) }))
                    .textFieldStyle(.roundedBorder).frame(width: 46).multilineTextAlignment(.center)
                    .focused($hoursFocused)
                    .onSubmit { commit(current) }
                    .onChange(of: hoursFocused) { f in if !f { commit(current) } }
                    .onAppear { hoursText = "\(current)"; hoursFocused = true }
            } else {
                Text("\(current)")
                    .font(.callout.monospacedDigit())
                    .frame(width: 46, alignment: .center)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
                    .contentShape(Rectangle())
                    .onTapGesture { editingHours = true }
            }
            Menu {
                ForEach([6, 12, 24, 48, 72], id: \.self) { h in Button("\(h)") { editingHours = false; model.setAutoContinueHours(h) } }
            } label: { EmptyView() }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private func commit(_ current: Int) {
        if let v = Int(hoursText) { model.setAutoContinueHours(v) }
        editingHours = false
    }
}

/// The one-time confirmation: a short, wide panel instead of a tall alert.
struct AutoContinueConfirm: View {
    var hours: Int
    var done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("仅在标记的开窗时点，向符合条件的中断对话各发送一次：", "Only at marked openings, send this once to each eligible interrupted conversation:")).font(.headline)
            Text(ContinuationPlanner.message)
                .font(.callout).foregroundStyle(.secondary)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(tr("取消", "Cancel")) { done(false) }.keyboardShortcut(.cancelAction)
                Button(tr("开启", "Turn on")) { done(true) }.keyboardShortcut(.defaultAction).buttonStyle(SolidButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

enum ContinuationText {
    static func summary(_ r: ContinuationRun) -> String {
        let cal = Calendar.current
        var s = tr("\(UIText.time(r.at, cal)) 检查：已开始 \(r.started) 条，已跳过 \(r.skipped.count) 条",
                   "Checked \(UIText.time(r.at, cal)): started \(r.started), skipped \(r.skipped.count)")
        let reasons = Dictionary(grouping: r.skipped, by: \.code).map { "\(label($0.key)) \($0.value.count)" }.sorted()
        if !reasons.isEmpty { s += tr("（", " (") + reasons.joined(separator: tr("，", ", ")) + tr("）", ")") }
        if r.coveredHours + 0.5 < Double(r.lookBackHours) {
            s += tr("。可核实记录只覆盖约 \(Int(r.coveredHours)) 小时", ". Verifiable records cover only about \(Int(r.coveredHours)) hours")
        }
        if r.scanIncomplete { s += tr("。对话太多，未扫描完", ". Too many conversations; scan incomplete") }
        return s
    }

    static func label(_ code: String) -> String {
        switch code {
        case "continue.weekly_limit": return tr("周额度", "weekly limit")
        case "continue.other_error", "continue.user_stopped": return tr("非五小时额度", "not the 5-hour limit")
        case "continue.resolved", "continue.already_handled", "continue.changed_meanwhile": return tr("已继续或已处理", "already continued")
        case "continue.busy": return tr("正在运行或待审批", "running or waiting")
        case "continue.outside_window": return tr("超出回查时间", "outside the look-back")
        case "continue.no_evidence": return tr("缺少耗尽证据", "no evidence")
        case "continue.workspace_conflict": return tr("同一工作区", "same workspace")
        case "continue.own_continuation": return tr("自动继续后再次中断", "stopped again after auto-continue")
        case "continue.unverified": return tr("结果不明，不再发送", "outcome unknown, not re-sent")
        case "continue.refused": return tr("Codex 拒绝，稍后重试", "refused by Codex, will retry")
        case "continue.refused_repeatedly": return tr("Codex 多次拒绝，已放弃", "refused repeatedly, gave up")
        default: return code
        }
    }
}

/// The machine rule shown when automatic opening is first turned on (launch scope 12-26 §1).
enum MachineRule {
    static var text: String {
        tr("按这台 Mac 上的计划，使用 Codex 当前登录的个人 Plus 账号。切换到另一个符合条件的个人账号后，计划仍生效。开窗会消耗少量额度，可随时暂停。",
           "Follows the plan on this Mac and uses the personal Plus account Codex is currently signed in to. If you switch to another eligible personal account, the plan keeps working. Opening a window uses a little quota; pause any time.")
    }
}

/// 简体中文 / English. Remembered in the config; switching keeps drafts, time zone and schedules (review 12-26 v2).
struct LanguageSwitch: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker("", selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
            Text("简体中文").tag(Lang.zh)
            Text("English").tag(Lang.en)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

#if DEBUG
/// Debugging log (development builds only; release builds use `smoo log`).
struct LogView: View {
    @EnvironmentObject var model: AppModel
    @State private var events: [EventRecord] = []
    @State private var kind = "all"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("", selection: $kind) {
                    ForEach(["all", "anchor", "decision", "power", "read", "notice", "config"], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 140)
                Spacer()
                Text("仅开发版可见").font(.caption2).foregroundStyle(.tertiary)
                Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(filtered.reversed().enumerated()), id: \.offset) { _, e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(UIText.time(e.time, .current, now: .distantPast)).frame(width: 84, alignment: .leading)
                            Text(e.kind).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                            Text(e.code).foregroundStyle(.secondary).frame(width: 190, alignment: .leading).lineLimit(1)
                            Text(e.message).lineLimit(2)
                        }
                        .font(.system(size: 11).monospacedDigit())
                    }
                }
            }
            .frame(height: 360)
        }
        .padding(18)
        .onAppear { load() }
    }

    private var filtered: [EventRecord] { kind == "all" ? events : events.filter { $0.kind == kind } }
    private func load() { events = model.store.loadEvents(limit: 500) }
}
#endif
