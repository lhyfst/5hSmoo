import QWSCodex
import QWSCore
import SwiftUI

/// A glance, not a dashboard: when the window refreshes, what happens next, today's timeline, and quick actions.
struct MenuPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Brand.name).font(.system(size: 13, weight: .semibold))
                Spacer()
                if model.isRefreshing || model.isAnchoring {
                    ProgressView().controlSize(.small)
                } else {
                    Button { model.refresh(dispatch: false) } label: { Label(tr("刷新读数", "Refresh readings"), systemImage: "arrow.clockwise") }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help(tr("只重新读取额度，不手动开窗", "Read the quota again; does not open a window"))
                }
            }
            if let s = model.snapshot {
                content(s)
            } else {
                Text(tr("尚无读数", "No reading yet")).foregroundStyle(.secondary)
            }
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).lineLimit(3)
            }
            Divider()
            // One row: the automatic-opening switch on the left, window and quit on the right.
            HStack(spacing: 8) {
                if model.snapshot != nil, !model.needsOnboarding {
                    Toggle(tr("启用", "Enable"),
                           isOn: Binding(get: { model.automationSwitch }, set: { model.setAutomationSwitch($0) }))
                        .toggleStyle(.switch)
                        .accessibilityLabel(tr("启用自动开窗", "Enable automatic opening"))
                        .help(tr("启用或停用自动开窗", "Turn automatic opening on or off"))
                }
                Spacer()
                Button(tr("设置", "Settings")) { MainWindowController.shared.show() }
                Button(tr("退出", "Quit")) { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { model.reloadCached() }
    }

    @ViewBuilder
    private func content(_ s: StatusSnapshot) -> some View {
        let cal = s.config.plan.calendar()
        VStack(alignment: .leading, spacing: 8) {
            if model.needsOnboarding {
                Text(tr("还没有方案。点「设置」开始。", "No plan yet. Choose Settings to get started.")).font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(headline(s, cal)).font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                    Text(caption(s)).font(.caption).foregroundStyle(.secondary)
                }
                Text(statusLine(s, cal)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TodayTimeline(blocks: s.today, windows: s.todayWindows(calendar: cal), now: s.now, calendar: cal, compact: true)
                if let last = s.lastAnchor, last.status != .confirmed, last.status != .preempted,
                   s.now.timeIntervalSince(last.startedAt) < 6 * 3600 {
                    Label(tr("上次自动开窗：", "Last automatic opening: ") + AnchorText.statusText(last, calendar: cal), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let miss = model.lastMiss, s.now.timeIntervalSince(miss.detectedAt) < 6 * 3600 {
                    Text(missText(miss, s, cal))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// "06:00 时 Mac 在睡眠，07:30 已唤醒。预计 12:30 刷新" / "…下一次机会是 16:00" (launch scope 12-26 §3).
    private func missText(_ miss: MissedAnchor, _ s: StatusSnapshot, _ cal: Calendar) -> String {
        let expected = s.window.phase == .active ? s.window.resetsAt : nil
        let next = s.forecast.first(where: { $0.kind == .appAnchor })?.time ?? s.action.plannedAnchor
        return MissExplainer.text(missedTarget: miss.plannedAt.addingTimeInterval(300 * 60), plannedAnchor: miss.plannedAt,
                                  sleptThrough: miss.reason == "sleep", wokeAt: miss.detectedAt,
                                  nextChance: next, expectedRefresh: expected, calendar: cal)
    }

    private func headline(_ s: StatusSnapshot, _ cal: Calendar) -> String {
        switch s.window.phase {
        case .active: return s.window.resetsAt.map { tr(UIText.time($0, cal, now: s.now) + " 刷新", "Refreshes " + UIText.time($0, cal, now: s.now)) } ?? tr("进行中", "Running")
        case .unanchored: return tr("窗口空闲", "Window idle")
        case .notApplicable: return tr("不适用", "N/A")
        case .unknown: return tr("读不到额度", "No reading")
        }
    }

    private func caption(_ s: StatusSnapshot) -> String {
        if s.window.phase == .active, let used = s.window.usedPercent { return tr("已用 \(Int(used.rounded()))%", "\(Int(used.rounded()))% used") }
        return ""
    }

    private func statusLine(_ s: StatusSnapshot, _ cal: Calendar) -> String {
        if s.config.activeProfile?.isEmpty == true {
            return tr("当前方案为空。在「设置 → 计划」选择或编辑方案。", "Empty plan. Choose or edit one in Settings → Plan.")
        }
        if let block = model.blockingMessage(s) { return block }
        if model.isAnchoring { return tr("正在开窗…", "Opening…") }
        if let next = s.forecast.first(where: { $0.kind == .appAnchor }) {
            return tr("下次开窗 \(UIText.time(next.time, cal, now: s.now))", "Next opening \(UIText.time(next.time, cal, now: s.now))")
        }
        return s.action.reason.message
    }
}
