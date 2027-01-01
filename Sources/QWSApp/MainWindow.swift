import AppKit
import QWSCodex
import QWSCore
import SwiftUI

/// One window for everything: first-run setup, then Overview / Openings / Stats.
/// Fixed size (review 12-26 v2): switching tabs, loading data or showing a warning never resizes or moves the
/// window; content that does not fit scrolls, and the main actions stay reachable.
struct MainWindow: View {
    @EnvironmentObject var model: AppModel
    /// Target outer size; shrunk to the screen's visible area on small displays.
    static let preferredSize = CGSize(width: 680, height: 640)

    @State private var tabControlID = UUID()
    /// `--tab plan|stats` (development) opens a specific tab.
    @State private var tab: String = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--tab"), i + 1 < args.count { return args[i + 1] }
        return "overview"
    }()

    var body: some View {
        Group {
            VStack(spacing: 0) {
                if model.needsOnboarding {
                    HStack {
                        AppIconView(size: 32)
                        Text(tr("设置开窗方式", "Set up openings")).font(.title2.bold())
                        Spacer()
                        LanguageSwitch()
                    }
                    .padding(.horizontal, 18).padding(.top, 12)
                } else {
                    Picker("", selection: Binding(get: { tab }, set: { next in
                        guard next != tab else { return }
                        MainWindowController.shared.requestLeave(model) { proceed in
                            if proceed { tab = next }
                            else { tabControlID = UUID() } // restore the native highlight after a cancelled change
                        }
                    })) {
                        Text(tr("概览", "Overview")).tag("overview")
                        Text(tr("开窗", "Openings")).tag("plan")
                        Text(tr("统计", "Statistics")).tag("stats")
                        #if DEBUG
                        Text(tr("日志", "Log")).tag("log")
                        #endif
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 340).padding(.top, 8).id(tabControlID)
                }
                if model.needsOnboarding || tab == "plan" {
                    scrolling(PlanView())
                    OpeningFooter()
                } else if tab == "stats" {
                    scrolling(StatsView())
                } else {
                    #if DEBUG
                    if tab == "log" { LogView() } else { scrolling(OverviewView()) }
                    #else
                    scrolling(OverviewView())
                    #endif
                }
            }
        }
        .frame(minWidth: 640, idealWidth: Self.preferredSize.width, maxWidth: .infinity,
               minHeight: 480, idealHeight: Self.preferredSize.height, maxHeight: .infinity)
        .onAppear {
            model.refreshLoginItemState()
            // Pre-0.5.7 could leave an empty plan active before onboarding was recorded.
            if model.snapshot?.config.opening.mode == .scheduled && model.activeProfile?.isEmpty == true && !CommandLine.arguments.contains("--tab") { tab = "plan" }
        }
    }

    private func scrolling<V: View>(_ content: V) -> some View {
        ScrollView(.vertical) {
            content.frame(maxWidth: .infinity, alignment: .topLeading)
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) })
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
            TodayTimeline(blocks: s.today, windows: s.todayWindows(calendar: cal), now: s.now, calendar: cal,
                          showWork: s.config.opening.mode == .scheduled)
                .padding(.top, 2)
            if s.config.opening.mode == .scheduled, let drift = targetDrift(s, cal) {
                Label(drift, systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(alignment: .top, spacing: 0) {
                fact(tr("周额度", "Weekly quota"), s.reading?.weekly.map { tr("已用 \(Int($0.usedPercent.rounded()))%", "\(Int($0.usedPercent.rounded()))% used") } ?? "—",
                     detail: weeklyDetail(s, cal))
                fact(tr("开窗方式", "Opening mode"), s.config.opening.mode.displayName,
                     detail: s.config.opening.mode == .scheduled ? s.config.activeProfile?.name : tr("无需方案", "No plan needed"))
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
        if !c.automation.backgroundRequests { return Pill(text: tr("开窗已关闭", "Opening off"), color: .secondary, systemImage: "power") }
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
        return Pill(text: tr("开窗已启用", "Opening enabled"), color: Palette.good, systemImage: "checkmark")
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
            SwitchRow(title: tr("启用开窗", "Enable openings"),
                      detail: tr("使用当前登录的个人 Plus 账号，消耗少量额度。", "Uses some quota on the currently signed-in personal Plus account."),
                      isOn: Binding(get: { model.automationSwitch }, set: model.setAutomationSwitch))
            Divider()
            SwitchRow(title: tr("接电时防止自动睡眠", "Prevent idle sleep on AC power"),
                      isOn: Binding(get: { model.keepAwakeOnAC }, set: { model.setKeepAwakeOnAC($0) }))
                .help(tr("仅在开窗已启用且可以运行时生效。屏幕可以熄灭。", "Only while opening is enabled and available. The display can turn off."))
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
        case "continue.no_evidence": return tr("中断前后未观测到耗尽", "no exhaustion reading near the interruption")
        case "continue.reset_mismatch": return tr("耗尽记录与恢复窗口不符", "exhaustion belongs to a different window")
        case "continue.workspace_conflict": return tr("同一工作区", "same workspace")
        case "continue.own_continuation": return tr("自动继续后再次中断", "stopped again after auto-continue")
        case "continue.unverified": return tr("结果不明，不再发送", "outcome unknown, not re-sent")
        case "continue.refused": return tr("Codex 拒绝，稍后重试", "refused by Codex, will retry")
        case "continue.refused_repeatedly": return tr("Codex 多次拒绝，已放弃", "refused repeatedly, gave up")
        default: return code
        }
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
