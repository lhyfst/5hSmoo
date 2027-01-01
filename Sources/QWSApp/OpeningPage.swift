import QWSCore
import SwiftUI

/// The scrollable part of the Openings page. The same controls are used at first launch.
struct PlanView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingGuide = false
    @State private var rename: RefreshProfile?
    @State private var confirmDelete = false
    @State private var confirmReset = false
    private var automatic: Bool { model.draft.settings.mode == .automatic }
    private var controller: MainWindowController { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                HStack(spacing: 12) {
                    Text(tr("开窗方式", "Opening mode")).font(.headline)
                    Picker(tr("开窗方式", "Opening mode"), selection: Binding(get: { model.draft.settings.mode }, set: model.changeMode)) {
                        Text(OpeningMode.automatic.displayName).tag(OpeningMode.automatic)
                        Text(OpeningMode.scheduled.displayName).tag(OpeningMode.scheduled)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize().disabled(model.draft.creating)
                    if automatic && model.needsOnboarding {
                        Pill(text: tr("推荐", "Recommended"), color: Palette.good, systemImage: "checkmark")
                    }
                    Spacer()
                    if !automatic { guide }
                }
                if automatic {
                    Text(tr("启用后，5 小时窗口空闲时自动开窗。无需设置方案，也不用打开 Codex。",
                            "Once enabled, opens whenever the 5-hour window is idle. No plan needed, and Codex can stay closed."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Divider()
                    profileBar
                    HStack {
                        Text(tr("错过开窗时", "Missed openings"))
                        Spacer()
                        Picker(tr("错过开窗时", "Missed openings"), selection: $model.draft.settings.missed) {
                            Text(tr("自动延迟", "Delay automatically")).tag(MissedOpening.delay)
                            Text(tr("跳过", "Skip")).tag(MissedOpening.skip)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    .help(tr("自动延迟会在条件允许时重新评估；跳过只在准点运行。", "Delay rechecks when conditions allow. Skip acts only on openings observed on time."))
                }
            }
            ContinuationOptions()
            if automatic {
                if !model.needsOnboarding {
                    Card(tr("历史使用", "Usage history")) { IntensityChart(profile: nil) }
                }
            } else if let profile = model.draft.profile {
                ProfileEditor(profile: Binding(get: { model.draft.profile ?? profile }, set: { model.draft.profile = $0 }))
                    .id(profile.id).id(model.editorGeneration)
            } else {
                Button(tr("新建方案", "New plan")) { create(copy: false) }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
        .sheet(item: $rename) { profile in
            RenamePlan(profile: profile) { name in
                if model.draft.activeID == profile.id { model.draft.profile?.name = name }
                rename = nil
            }
        }
    }

    private var profileBar: some View {
        HStack(spacing: 6) {
            if model.draft.creating {
                Text(tr("方案名称", "Plan name")).font(.headline)
                TextField(tr("输入方案名称", "Enter a plan name"), text: Binding(
                    get: { model.draft.profile?.name ?? "" }, set: { model.draft.profile?.name = $0 }))
                    .textFieldStyle(.roundedBorder).accessibilityLabel(tr("方案名称", "Plan name"))
            } else {
                Text(tr("方案", "Plan")).font(.headline)
                Menu {
                    ForEach(model.draft.choices) { p in
                        Button {
                            guard p.id != model.draft.activeID else { return }
                            controller.requestLeave(model) { if $0 { model.selectProfile(id: p.id) } }
                        } label: {
                            if p.id == model.draft.activeID { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                        }
                    }
                } label: {
                    Text(model.draft.profile?.name ?? tr("选择方案", "Choose a plan")).lineLimit(1)
                }
                .frame(maxWidth: 220).fixedSize(horizontal: true, vertical: false)
                actions
                Spacer()
                if model.draft.profile?.openingTimes.isEmpty == true {
                    Text(tr("未安排开窗", "No openings scheduled")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        Menu {
            Button(tr("复制当前方案", "Duplicate current plan")) { create(copy: true) }.disabled(model.draft.profile == nil)
            Button(tr("新建空白方案", "New empty plan")) { create(copy: false) }
            Divider()
            Button(tr("重命名…", "Rename…")) { rename = model.draft.profile }.disabled(model.draft.profile == nil)
            if model.draft.activeID == AppConfig.standardDayID {
                Button(tr("重置默认方案…", "Reset default plan…")) { confirmReset = true }
            }
            Button(tr("删除…", "Delete…"), role: .destructive) { confirmDelete = true }
                .disabled(model.draft.profiles.count <= 1)
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(tr("方案操作", "Plan actions")).help(tr("方案操作", "Plan actions"))
        .confirmationDialog(tr("删除方案「\(model.draft.profile?.name ?? "")」？", "Delete “\(model.draft.profile?.name ?? "")”?"),
                            isPresented: $confirmDelete, titleVisibility: .visible, presenting: model.draft.activeID) { id in
            Button(tr("删除", "Delete"), role: .destructive) { model.deleteDraftProfile(id: id) }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("保存后生效。", "Takes effect when saved.")) }
        .confirmationDialog(tr("重置默认方案？", "Reset the default plan?"), isPresented: $confirmReset, titleVisibility: .visible) {
            Button(tr("重置", "Reset"), role: .destructive) {
                guard let p = model.draft.profile, p.id == AppConfig.standardDayID else { return }
                model.draft.profile = .standardDay(id: p.id, name: p.name)
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("恢复默认工作时段和 05:00、10:00、15:00、20:00 开窗，清除本方案的续跑标记。保存后生效。",
                    "Restore default work hours and 05:00, 10:00, 15:00 and 20:00 openings. Clears this plan’s continuation marks when saved."))
        }
    }

    private func create(copy: Bool) {
        controller.requestLeave(model) { proceed in
            if proceed { model.newProfile(copying: copy ? model.draft.profile : nil) }
        }
    }

    private var guide: some View {
        Button { showingGuide.toggle() } label: {
            Label(tr("设置指引", "Plan guide"), systemImage: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .popover(isPresented: $showingGuide) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("什么时候开窗？", "When should I open a window?")).font(.headline)
                Text(tr("想在 10:00 恢复额度，就设 05:00 开窗。窗口从第一次计费请求开始，持续 5 小时。", "Want fresh quota at 10:00? Schedule 05:00. The first counted request starts the five-hour window."))
                Text(tr("点「开窗」行空白处添加时间，拖动标签改时间。在「工作」行拖出忙碌时段，可获得推荐。", "Click empty space on Openings to add a time; drag a label to move it. Drag out busy hours on Work for a recommendation."))
                Text(tr("自动续跑选择「指定开窗点」时，点时间标签选「开窗＋继续」。紫色为续跑标记，保存后生效。", "For selected openings, click a time and choose Open + continue. Purple marks take effect after saving with auto-resume on."))
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 360)
        }
    }
}

private struct RenamePlan: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var profile: RefreshProfile
    var done: (String) -> Void

    var body: some View {
        let issue = model.draft.nameIssue(profile.name, excluding: profile.id)
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("重命名方案", "Rename plan")).font(.headline)
            TextField(tr("方案名称", "Plan name"), text: $profile.name)
            if let issue { Text(issue).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(tr("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("好", "OK")) { done(profile.name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .disabled(issue != nil).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 280).padding(18)
    }
}

private struct ContinuationOptions: View {
    @EnvironmentObject var model: AppModel
    @State private var showLast = false
    private var automatic: Bool { model.draft.settings.mode == .automatic }

    var body: some View {
        Card {
            SwitchRow(title: tr("自动续跑", "Auto-resume"),
                      detail: tr("开窗时继续因 5 小时额度耗尽而中断的对话。", "Resume conversations interrupted by the 5-hour quota limit at opening."),
                      isOn: Binding(get: { model.draft.continuation }, set: model.setContinuation))
            if model.draft.continuation {
                Divider()
                if automatic { automaticOptions } else { scheduledOptions }
                HStack(spacing: 6) {
                    Text(tr("回查", "Look back"))
                    TextField(tr("小时", "Hours"), value: $model.draft.hours, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 46).multilineTextAlignment(.center)
                    Stepper("", value: $model.draft.hours, in: 1...72).labelsHidden()
                    Menu {
                        ForEach([6, 12, 24, 48, 72], id: \.self) { h in Button("\(h)") { model.draft.hours = h } }
                    } label: { EmptyView() }.menuStyle(.borderlessButton).fixedSize()
                    Text(tr("小时内的中断（1–72）", "hours (1–72)"))
                    Spacer()
                    if model.lastContinuationRun != nil {
                        Button(showLast ? tr("收起", "Hide") : tr("记录", "Record")) { showLast.toggle() }.buttonStyle(.link)
                    }
                }
                .font(.callout)
                if showLast, let run = model.lastContinuationRun {
                    Text(ContinuationText.summary(run)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.snapshot?.config.automation.autoContinue == true {
                if model.draft.continuation {
                    Text(tr("关闭自动续跑立即生效。", "Turning off auto-resume takes effect immediately.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(tr("立即关闭已保存的续跑授权", "Revoke saved resume permission now")) { model.setContinuation(false) }
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder private var automaticOptions: some View {
        HStack {
            Picker(tr("续跑时段", "Resume period"), selection: $model.draft.settings.restricted) {
                Text(tr("全天", "All day")).tag(false)
                Text(tr("指定时段", "Time range")).tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            if model.draft.settings.restricted {
                timePicker(tr("开始", "Start"), $model.draft.settings.start)
                Text("–")
                if model.draft.settings.end < model.draft.settings.start { Text(tr("次日", "Next day")).font(.caption) }
                timePicker(tr("结束", "End"), $model.draft.settings.end)
            }
        }
        if model.draft.settings.restricted {
            Text(tr("只限制续跑时段，其他时间仍可自动开窗。", "Only resume is restricted. Automatic opening still runs outside this period."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// A fixed reference day and UTC avoid changing wall-clock minutes during DST transitions.
    private func timePicker(_ label: String, _ value: Binding<LocalTime>) -> some View {
        DatePicker(label, selection: Binding(get: {
            Date(timeIntervalSinceReferenceDate: Double(value.wrappedValue.minuteOfDay * 60))
        }, set: { date in
            let minute = Int(date.timeIntervalSinceReferenceDate / 60) % 1440
            value.wrappedValue = LocalTime(minuteOfDay: (minute + 1440) % 1440)
        }), displayedComponents: .hourAndMinute)
        .labelsHidden().environment(\.timeZone, .gmt).environment(\.locale, Locale(identifier: "en_GB")).fixedSize()
    }

    @ViewBuilder private var scheduledOptions: some View {
        Picker(tr("续跑时机", "Resume at"), selection: $model.draft.settings.everyScheduled) {
            Text(tr("指定开窗点", "Selected openings")).tag(false)
            Text(tr("每次开窗", "Every opening")).tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
        if model.draft.settings.missed == .delay {
            Toggle(tr("延迟开窗时也允许续跑", "Allow resume at delayed openings too"), isOn: $model.draft.settings.allowDelayedContinuation)
                .font(.callout)
        }
        if !model.draft.settings.everyScheduled && model.draft.profile?.continueAt.isEmpty != false {
            Text(tr("还没有续跑标记。点下方时间标签，选择「开窗＋继续」。", "No openings selected. Click a time below and choose Open + continue."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Kept outside the scroll view, even when the window is at its minimum height.
struct OpeningFooter: View {
    @EnvironmentObject private var model: AppModel
    private var controller: MainWindowController { .shared }

    var body: some View {
        Divider()
        HStack(spacing: 10) {
            Group {
                if let issue = model.draft.issue ?? model.draftError {
                    Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                } else if model.needsOnboarding {
                    Text(tr("启用会使用当前登录的个人 Plus 账号，消耗少量额度。仅查看不会发送请求。", "Enable uses some quota on the signed-in personal Plus account. View only sends no opening requests."))
                        .foregroundStyle(.secondary)
                } else if model.hasChanges {
                    Label(tr("未保存", "Unsaved changes"), systemImage: "pencil.circle").foregroundStyle(Palette.warn)
                } else if let at = model.savedAt {
                    Label(tr("保存成功 ", "Saved successfully ") + UIText.time(at, .current), systemImage: "checkmark.circle").foregroundStyle(Palette.good)
                } else {
                    Label(tr("已保存", "Saved"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if model.draft.creating {
                Button(tr("取消", "Cancel")) { model.revertDraft() }.keyboardShortcut(.cancelAction)
            }
            if model.needsOnboarding {
                Button(tr("仅查看", "View only")) { controller.requestSave(model, enable: false) }
                Button(tr("启用", "Enable")) { controller.requestSave(model, enable: true) }
                    .buttonStyle(SolidButtonStyle())
                    .disabled(model.draft.issue != nil || (model.draft.settings.mode == .scheduled && model.draft.profile?.openingTimes.isEmpty != false))
            } else {
                if !model.draft.creating {
                    Button(tr("还原", "Revert")) { model.revertDraft() }.disabled(!model.hasChanges)
                        .help(tr("还原到上次保存的设置", "Restore the last saved settings"))
                }
                Button(model.draft.creating ? tr("保存方案", "Save plan") : tr("保存", "Save")) { controller.requestSave(model) }
                    .keyboardShortcut("s", modifiers: .command).buttonStyle(SolidButtonStyle())
                    .disabled(!model.hasChanges || model.draft.issue != nil)
            }
        }
        .controlSize(.large).padding(.horizontal, 18).padding(.vertical, 12)
    }
}
