import QWSCore
import Charts
import SwiftUI

/// Pick a profile, then shape it on the timeline. Changes save immediately.
struct PlanView: View {
    @EnvironmentObject var model: AppModel
    @State private var renaming: RefreshProfile?
    @State private var newName = ""
    @State private var renameError: String?
    @State private var confirmDelete = false
    @State private var resetCandidate: (profile: RefreshProfile, revision: Int)?
    @State private var resetError: String?
    @State private var showingGuide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            profileBar
            if let resetError {
                Text(resetError).font(.caption).foregroundStyle(.red)
            }
            if let p = model.activeProfile {
                if p.isEmpty && model.profiles.count > 1 {
                    Text(tr("当前方案为空。可从上方切回已有方案，或直接编辑时间轴。", "This plan is empty. Choose a saved plan above or edit the timeline."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ProfileEditor(profile: p).id(p.id)
            } else {
                Card {
                    Text(tr("还没有方案", "No plan yet")).font(.headline)
                    Button(tr("新建方案", "New plan")) { model.newProfile(copying: nil) }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .sheet(item: $renaming) { p in
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("重命名方案", "Rename plan")).font(.headline)
                TextField(tr("方案名称", "Plan name"), text: $newName).frame(width: 280)
                    .onChange(of: newName) { _ in renameError = nil }
                if let renameError { Text(renameError).font(.caption).foregroundStyle(.red).frame(width: 280, alignment: .leading) }
                HStack {
                    Spacer()
                    Button(tr("取消", "Cancel")) { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button(tr("好", "OK")) { finishRename(p) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
        }
        .confirmationDialog(tr("删除方案「\(model.activeProfile?.name ?? "")」？", "Delete plan “\(model.activeProfile?.name ?? "")”?"), isPresented: $confirmDelete) {
            Button(tr("删除", "Delete"), role: .destructive) { if let id = model.activeProfile?.id { model.deleteProfile(id: id) } }
        }
    }

    private var profileBar: some View {
        HStack(spacing: 10) {
            Text(tr("方案", "Plan")).font(.system(size: 13, weight: .semibold))
            Picker("", selection: Binding(get: { model.activeProfile?.id ?? "" }, set: { model.activateProfile(id: $0) })) {
                if model.activeProfile == nil { Text(tr("选择方案", "Choose plan")).tag("") }
                ForEach(model.snapshot?.config.selectableProfiles ?? []) { p in Text(p.name).tag(p.id) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 220)
            Menu {
                Button(tr("复制当前方案", "Duplicate current plan")) { model.newProfile(copying: model.activeProfile) }
                    .disabled(model.activeProfile == nil)
                Button(tr("新建空白方案", "New empty plan")) { model.newProfile(copying: nil) }
                Divider()
                Button(tr("重命名…", "Rename…")) {
                    renameError = nil
                    newName = model.activeProfile?.name ?? ""
                    renaming = model.activeProfile
                }
                .disabled(model.activeProfile == nil)
                if let config = model.snapshot?.config, let p = config.activeProfile, p.id == AppConfig.standardDayID {
                    Button(tr("重置默认方案…", "Reset default plan…")) {
                        resetError = nil
                        resetCandidate = (p, config.revision)
                    }
                }
                Button(tr("删除…", "Delete…"), role: .destructive) { confirmDelete = true }
                    .disabled(model.profiles.count <= 1)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(tr("方案操作", "Plan actions"))
            .help(tr("方案操作", "Plan actions"))
            .confirmationDialog(tr("重置默认方案？", "Reset the default plan?"), isPresented: Binding(
                get: { resetCandidate != nil }, set: { if !$0 { resetCandidate = nil } }
            ), titleVisibility: .visible, presenting: resetCandidate) { candidate in
                Button(tr("重置", "Reset"), role: .destructive) {
                    let p = candidate.profile
                    let defaults = RefreshProfile.standardDay(id: p.id, name: p.name)
                    switch model.saveProfileEdit(base: p, edited: defaults, expectRevision: candidate.revision) {
                    case .saved: resetError = nil
                    case .conflict: resetError = tr("未重置：方案已更改，请核对后重试。", "Not reset: the plan changed. Review it and try again.")
                    case .failed(let reason): resetError = tr("未重置：", "Not reset: ") + reason
                    }
                }
                Button(tr("取消", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(tr("开窗将恢复为 05:00、10:00、15:00、20:00，工作时间恢复为 08–12、13–18、18–23。本方案的续跑标记会清除，名称和其他方案不变。", "Restore openings to 05:00, 10:00, 15:00 and 20:00, and work hours to 08–12, 13–18 and 18–23. This plan’s continuation marks will be cleared. Its name and other plans stay unchanged."))
            }
            Spacer()
            Button { showingGuide.toggle() } label: {
                Label(tr("设置指引", "Plan guide"), systemImage: "questionmark.circle")
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $showingGuide) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(tr("什么时候开窗？", "When should I open a window?")).font(.headline)
                    Text(tr("想在 10:00 恢复额度，就设 05:00 开窗。窗口从第一次计费请求开始，持续 5 小时。", "Want fresh quota at 10:00? Schedule 05:00. The first counted request starts the five-hour window."))
                    Text(tr("点「开窗」行的空白处加时间，拖动标签改时间。在「工作」行拖出忙碌时段，可获得推荐。", "Click empty space on Openings to add a time; drag a label to move it. Drag out busy hours on Work for a recommendation."))
                    Text(tr("要在开窗时续跑，点标签选「开窗＋继续」，并在概览允许自动继续；否则只开窗。", "To resume interrupted work at that time, choose Open + continue on the label and allow continuation in Overview. Otherwise it just opens."))
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 360)
            }
        }
    }

    private func finishRename(_ p: RefreshProfile) {
        if let issue = model.nameIssue(newName, excluding: p.id) { renameError = issue; return }
        if model.renameProfile(id: p.id, to: newName) { renaming = nil }
        else { renameError = model.lastError }
    }
}

/// Timeline + recommendations for one profile. Used by the plan page and the first-run setup.
///
/// Saving (review 12-26, P1): the editor remembers `base`, the stored version it started from, and writes only
/// the edited fields (work time, refresh times) if the stored profile still equals `base`. Changes made elsewhere
/// (CLI, rename) are adopted while the editor has nothing unsaved; a real clash shows a choice instead of
/// silently overwriting. "已保存" appears only after the write succeeded.
struct ProfileEditor: View {
    @EnvironmentObject var model: AppModel
    @State var profile: RefreshProfile
    /// When false (first-run setup), edits stay local until the caller saves them.
    var autoSave = true
    var onChange: (RefreshProfile) -> Void = { _ in }

    @State private var base: RefreshProfile?
    @State private var saveState: SaveState = .idle
    @State private var habitState: HabitState = .idle
    @State private var habitScope: HabitScope = .allDay
    @State private var habitHistory: (intervals: [DateInterval], observedAt: Date)?
    @State private var habitRequestID = UUID()
    @State private var recommendation: RefreshRecommendation?
    private let habitDays = 28

    private var planZone: String { (model.snapshot?.config.plan.calendar() ?? .current).timeZone.identifier }

    /// One step, scoped to this editor. A stored recommendation can only be undone at the exact revision it wrote.
    @State private var recommendationUndo: (before: RefreshProfile, applied: RefreshProfile, revision: Int?)?
    @State private var showNotes = false

    enum SaveState: Equatable { case idle, saved(Date), conflict(RefreshProfile), failed(String) }

    enum HabitState {
        case idle, loading
        case ready(UsageHabit, RefreshRecommendation)
        case insufficient(String), failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                TimelineEditor(profile: $profile) { p in commit(p) }
                statusLine
            }
            Card(tr("推荐开窗时间", "Recommended openings"), trailing: recommendationUndo.map { _ in
                AnyView(Button(tr("撤销", "Undo")) { undoRecommendation() }
                    .buttonStyle(.bordered).controlSize(.small)
                    .accessibilityLabel(tr("撤销采用推荐", "Undo recommendation"))
                    .help(tr("恢复采用前的开窗、工作时间和续跑标记", "Restore the previous openings, work hours and continuation marks")))
            }) {
                Group {
                    workRecommendationRow(recommendation)
                    Divider()
                    habitRow
                }
                .disabled(autoSave && base.map { !sameSchedule($0, profile) } == true)
                Divider()
                IntensityChart(profile: profile)
            }
        }
        .onAppear {
            if base == nil { base = profile }
            recompute(profile.workBlocks)
        }
        .onChange(of: profile.workBlocks) { blocks in
            recompute(blocks)
            if habitScope == .workHours { updateHabitPreview() }
        }
        .onChange(of: planZone) { _ in updateHabitPreview() }
        .onChange(of: model.language) { _ in updateHabitPreview() }
        .onChange(of: model.snapshot?.reading?.accountTag) { _ in resetHabitAnalysis() }
        .onDisappear { resetHabitAnalysis() }
        .onChange(of: model.activeProfile) { stored in adoptExternal(stored) }
        .onChange(of: model.snapshot?.config.revision) { revision in
            if autoSave, recommendationUndo?.revision != revision { recommendationUndo = nil }
        }
    }

    /// The recommender searches thousands of sets (a few hundred ms): run it off the main thread, keep the latest.
    private func recompute(_ blocks: [FocusBlock]) {
        recommendation = nil
        guard !blocks.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let rec = RefreshRecommender.recommend(blocks: blocks)
            DispatchQueue.main.async { if profile.workBlocks == blocks { recommendation = rec } }
        }
    }

    // MARK: Saving

    private enum EditIntent { case manual, recommendation, undo(Int?) }

    private func commit(_ p: RefreshProfile, intent: EditIntent = .manual) {
        let previous = profile
        recommendationUndo = nil  // A new edit replaces the one-step undo, even if that edit fails.
        var writtenRevision: Int?
        if autoSave {
            let expected: Int?
            if case .undo(let revision) = intent { expected = revision } else { expected = nil }
            switch model.saveProfileEdit(base: base ?? previous, edited: p, expectRevision: expected) {
            case .saved(let at, let revision):
                writtenRevision = revision
                saveState = .saved(at)
            case .conflict(let current):
                if case .manual = intent { saveState = .conflict(current) }
                else {
                    // Never offer to override a newer CLI edit with a stale recommendation/undo.
                    profile = current
                    base = current
                    saveState = .failed(tr("方案已更改，已载入最新内容。", "The plan changed; its latest settings were loaded."))
                }
                return
            case .failed(let message):
                saveState = .failed(message)
                return
            }
        }
        // Recommendations and their undo only change the displayed schedule AFTER a successful save (or in a draft).
        profile = p
        base = p
        onChange(p)
        if case .recommendation = intent { recommendationUndo = (previous, p, writtenRevision) }
    }

    private func sameSchedule(_ a: RefreshProfile, _ b: RefreshProfile) -> Bool {
        a.id == b.id && a.workBlocks == b.workBlocks && a.refreshTimes == b.refreshTimes
            && a.continueAt == b.continueAt && a.recommendationSource == b.recommendationSource
    }

    /// The stored profile changed (our own save, a rename, or the CLI).
    private func adoptExternal(_ stored: RefreshProfile?) {
        guard autoSave, let stored, stored.id == profile.id else { return }
        if let undo = recommendationUndo, !sameSchedule(stored, undo.applied) { recommendationUndo = nil }
        let unsaved = base.map { !sameSchedule($0, profile) } ?? false
        if !unsaved {
            profile = stored
            base = stored
        } else if base.map({ !sameSchedule(stored, $0) }) == true {
            saveState = .conflict(stored)
        }
        profile.name = stored.name
    }

    /// Save state, then — quietly, grey, only when there is something — how parts of the plan interact (12-27:
    /// inform, never block; no warning colours on every visit). Expands on click.
    private var statusLine: some View {
        let notes = profile.notes(autoContinueOn: model.snapshot?.config.automation.autoContinue ?? false)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if autoSave { saveStatus }
                if !notes.isEmpty {
                    Button { showNotes.toggle() } label: {
                        Text(tr("\(notes.count) 处提示", "\(notes.count) note\(notes.count == 1 ? "" : "s")") + (showNotes ? " ▴" : " ▾"))
                    }
                    .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                }
            }
            if showNotes {
                ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                    Text("· " + n.message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private var saveStatus: some View {
        switch saveState {
        case .idle:
            EmptyView()
        case .saved(let at):
            Label(tr("已保存 \(UIText.time(at, .current))", "Saved \(UIText.time(at, .current))"), systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Label(tr("没有保存：", "Not saved: ") + message, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .conflict(let current):
            HStack(spacing: 8) {
                Label(tr("这个方案刚在别处被修改（如命令行）。", "This plan was just changed elsewhere (e.g. the command line)."), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Palette.warn)
                Button(tr("载入最新", "Load latest")) {
                    profile = current
                    base = current
                    saveState = .idle
                }
                .controlSize(.small)
                Button(tr("用我的修改覆盖", "Keep my changes")) {
                    base = current
                    var mine = profile
                    mine.name = current.name
                    commit(mine)
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: Recommendations

    @ViewBuilder
    private func workRecommendationRow(_ rec: RefreshRecommendation?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(tr("按工作时间", "By work time")).font(.callout).frame(width: 96, alignment: .leading)
            if let rec {
                let openings = rec.anchorTimes.sorted()
                if openings.isEmpty {
                    Text(tr("预计无需提前开窗", "No early opening needed")).font(.callout)
                    adoptionControl(openings: openings, source: .workTime)
                    Spacer()
                    // "No early opening" is not the same as "no interruption" (review 12-26 v2).
                    Text(rec.naturalInterrupted < 0.5 ? tr("预计不会中断", "No interruption expected") : tr("提前开窗帮不上", "Opening early would not help"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(openings.map(\.description).joined(separator: " · ")).font(.callout.monospacedDigit())
                    adoptionControl(openings: openings, source: .workTime)
                    Spacer()
                    Text(tr("估计每天少等 \(max(0, Int(rec.naturalInterrupted.rounded()) - Int(max(0, -rec.score).rounded()))) 分钟", "Est. \(max(0, Int(rec.naturalInterrupted.rounded()) - Int(max(0, -rec.score).rounded()))) min/day less waiting"))
                        .font(.caption).foregroundStyle(.secondary)
                        .help(tr("模型估算：连续高强度使用时，每天中断约 \(Int(max(0, -rec.score).rounded())) 分钟，不提前开窗约 \(Int(rec.naturalInterrupted.rounded())) 分钟", "Model estimate under heavy use: ~\(Int(max(0, -rec.score).rounded())) min/day interrupted vs ~\(Int(rec.naturalInterrupted.rounded())) without"))
                }
            } else {
                Text(profile.workBlocks.isEmpty ? tr("先拖出工作时间", "Drag your work time first") : tr("正在计算…", "Calculating…"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private var habitRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(tr("按我的习惯", "By my habits")).font(.callout).frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Picker(tr("分析范围", "Analysis scope"), selection: Binding(get: { habitScope }, set: { scope in
                    guard scope != habitScope else { return }
                    habitScope = scope
                    updateHabitPreview()
                })) {
                    Text(tr("全天", "All day")).tag(HabitScope.allDay)
                    Text(tr("仅工作时段", "Work hours only")).tag(HabitScope.workHours)
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                .help(tr("只筛选使用记录，不限制开窗时间，也不会修改方案。", "Filter the activity used for analysis, not when windows may open. Your plan stays unchanged."))
                if habitScope == .workHours && profile.workBlocks.isEmpty {
                    Text(tr("先在「工作」行添加时段，或选「全天」。", "Add work hours on the Work row, or choose All day."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    habitResult
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var habitResult: some View {
        switch habitState {
        case .idle:
            Button(tr("分析我的使用", "Analyze my usage")) { loadHabit() }.controlSize(.small)
                .help(tr("只读取近四周的回合时间，不读取对话内容，也不会修改方案。", "Preview from four weeks of turn timing. No conversation content is read or plan changed."))
        case .loading:
            ProgressView().controlSize(.small).accessibilityLabel(tr("正在分析", "Analyzing"))
        case .insufficient(let message):
            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(tr("重试", "Retry")) { loadHabit() }.controlSize(.small)
            }
        case .ready(let habit, let rec):
            let openings = rec.anchorTimes.sorted()
            HStack(spacing: 8) {
                Text(openings.isEmpty ? tr("预计无需提前开窗", "No early opening needed") : openings.map(\.description).joined(separator: " · "))
                    .font(.callout.monospacedDigit())
                    .help(tr("当前范围有 \(habit.activeDays) 天、\(habit.sampleCount) 个回合的使用记录。", "Based on \(habit.activeDays) days and \(habit.sampleCount) turns in this scope."))
                adoptionControl(openings: openings, source: .habit(habitScope))
                if !rec.workBlocks.isEmpty && rec.workBlocks != profile.workBlocks {
                    Menu {
                        Button(tr("用常用时段替换工作时间", "Replace work hours with usual hours")) {
                            // A separate, explicit edit: keep the opening times and continuation marks intact.
                            commit(profile.with(workBlocks: rec.workBlocks), intent: .recommendation)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(tr("习惯推荐的更多操作", "More habit actions"))
                    .help(tr("常用时段：", "Usual hours: ") + rec.workBlocks.map(\.description).joined(separator: " · "))
                }
            }
        }
    }

    @ViewBuilder private func adoptionControl(openings: [LocalTime], source: RecommendationSource) -> some View {
        if profile.isUsingRecommendation(source, openings: openings) {
            Pill(text: tr("已采用", "In use"), color: Palette.good, systemImage: "checkmark")
        } else {
            Button(tr("采用", "Use")) {
                commit(profile.adopting(openings: openings, from: source), intent: .recommendation)
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help(openings.isEmpty ? tr("取消计划开窗，保留工作时段。", "Clear scheduled openings; keep work hours.")
                    : tr("只采用开窗时间，保留工作时段。", "Apply opening times only; keep work hours."))
        }
    }

    private func resetHabitAnalysis() {
        habitRequestID = UUID()
        habitHistory = nil
        habitState = .idle
    }

    private func loadHabit() {
        let id = UUID()
        habitRequestID = id
        habitState = .loading
        model.loadHabitHistory(days: habitDays) { result in
            guard habitRequestID == id else { return }
            switch result {
            case .success(let intervals):
                habitHistory = (intervals, Date())
                updateHabitPreview()
            case .failure(let e):
                habitState = .failed(tr("读取失败：", "Read failed: ") + "\(e)")
            }
        }
    }

    private func updateHabitPreview() {
        guard let history = habitHistory else { return } // A pending read will use the latest scope.
        let id = UUID(), scope = habitScope, blocks = profile.workBlocks, days = habitDays
        let calendar = model.snapshot?.config.plan.calendar() ?? .current
        habitRequestID = id
        habitState = .loading
        DispatchQueue.global(qos: .userInitiated).async {
            let h = UsageHabit.build(intervals: history.intervals, now: history.observedAt, days: days, calendar: calendar, scope: scope, workBlocks: blocks)
            let rec = h.recommendation()
            DispatchQueue.main.async {
                guard habitRequestID == id, habitScope == scope, planZone == calendar.timeZone.identifier,
                      scope == .allDay || profile.workBlocks == blocks else { return }
                if let rec { habitState = .ready(h, rec) }
                else if !h.hasEnoughData {
                    habitState = .insufficient(tr("此范围有 \(h.activeDays) 天、\(h.sampleCount) 个回合；至少需要 3 天、10 个回合。", "This scope has \(h.activeDays) days and \(h.sampleCount) turns; at least 3 days and 10 turns are needed."))
                } else {
                    habitState = .insufficient(tr("此范围内未识别出足够长的常用时段。", "No sustained usage period found in this scope."))
                }
            }
        }
    }

    private func undoRecommendation() {
        guard let undo = recommendationUndo, sameSchedule(profile, undo.applied) else {
            recommendationUndo = nil
            return
        }
        commit(undo.before, intent: .undo(undo.revision))
    }
}

/// Average use by time of day over recent weeks, with the plan on top: are refreshes in the middle of heavy use?
/// From local readings (no conversation data). Unit: 5-hour windows per hour.
struct IntensityChart: View {
    @EnvironmentObject var model: AppModel
    var profile: RefreshProfile
    @State private var weeks = 4
    @State private var metric: QuotaMetric = .intensity
    @State private var hoverHour: Double?
    @State private var data: IntensityProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                QuotaMetricPicker(metric: $metric)
                Text(metric == .intensity ? tr("半小时均值 · 窗/小时", "30-min means · windows/h") : tr("半小时均值 · %", "30-min means · %"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $weeks) {
                    Text(tr("1 周", "1 wk")).tag(1)
                    Text(tr("4 周", "4 wk")).tag(4)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let d = data, d.daysWithData > 0 {
                let runs = d.runs(for: metric), yMax = metric.upperBound(peak: d.peak)
                Chart {
                    ForEach(profile.workBlocks, id: \.self) { b in
                        RectangleMark(xStart: .value("s", Double(b.start.minuteOfDay) / 60), xEnd: .value("e", Double(b.end.minuteOfDay) / 60))
                            .foregroundStyle(Palette.workFill.opacity(0.45))
                    }
                    ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                        ForEach(run, id: \.minuteOfDay) { s in
                            let hour = Double(s.minuteOfDay + d.slotMinutes / 2) / 60
                            if let value = s.value(for: metric) {
                                if run.count == 1 {
                                    PointMark(x: .value("h", hour), y: .value(metric.label, value))
                                        .symbolSize(16).foregroundStyle(metric.color)
                                } else {
                                    LineMark(x: .value("h", hour), y: .value(metric.label, value), series: .value("segment", index))
                                        .interpolationMethod(.monotone)
                                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                        .foregroundStyle(metric.color)
                                }
                            }
                        }
                    }
                    ForEach(d.slots, id: \.minuteOfDay) { s in
                        if s.hadLimitedReading {
                            RuleMark(xStart: .value("", Double(s.minuteOfDay) / 60), xEnd: .value("", Double(s.minuteOfDay + d.slotMinutes) / 60), y: .value("", yMax * 0.025))
                                .lineStyle(StrokeStyle(lineWidth: 3, dash: [2, 2])).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(profile.windowStarts, id: \.self) { t in
                        RuleMark(x: .value("r", Double(t.minuteOfDay) / 60))
                            .foregroundStyle(Palette.refreshSolid.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .chartXScale(domain: 0...24)
                .chartXAxis { AxisMarks(values: Array(stride(from: 0, through: 24, by: 3))) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)") } } }
                .chartYScale(domain: 0...yMax)
                .chartYAxis { AxisMarks(values: [0.0, yMax / 2, yMax]) { v in
                    AxisGridLine(); AxisValueLabel { if let n = v.as(Double.self) { Text(metric.axisValue(n)) } }
                } }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                if case .active(let location) = phase {
                                    hoverHour = proxy.value(atX: location.x - geo[proxy.plotAreaFrame].origin.x)
                                } else { hoverHour = nil }
                            }
                            .overlay(alignment: .topLeading) {
                                if let h = hoverHour, h >= 0, h < 24 {
                                    let s = d.slots[Int(h * 60) / d.slotMinutes]
                                    Text(slotDetail(s, width: d.slotMinutes)).font(.caption.monospacedDigit())
                                        .padding(3).background(Color(nsColor: .controlBackgroundColor)).allowsHitTesting(false)
                                }
                            }
                    }
                }
                .overlay {
                    if runs.isEmpty, hoverHour == nil {
                        Text(tr("暂无可计算的强度（读数不足或受限）", "No measurable intensity: insufficient or limited readings"))
                            .font(.caption).foregroundStyle(.secondary).padding(4).background(Color(nsColor: .controlBackgroundColor)).allowsHitTesting(false)
                    }
                }
                .frame(height: 110)
                Text(tr("虚线：计划开窗 · 蓝底：工作时间 · 灰点线：曾受限（需求未知）· \(d.daysWithData) 天有读数",
                        "Dashes: planned openings · blue: work time · grey dots: limited (demand unknown) · \(d.daysWithData) days with readings"))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(tr("所选周数内暂无有效的 5 小时窗读数。三个指标共用本地额度记录。",
                        "No valid 5-hour readings in this period. All three metrics use the same local history."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { load() }
        .onChange(of: weeks) { _ in data = nil; load() }
        .onChange(of: model.snapshot?.reading?.readAt) { _ in load() }
    }

    private func slotDetail(_ slot: IntensitySlot, width: Int) -> String {
        let label = "\(LocalTime(minuteOfDay: slot.minuteOfDay))–\(LocalTime(minuteOfDay: slot.minuteOfDay + width))"
        return label + " · " + (slot.value(for: metric).map { metric.label + " " + metric.displayValue($0) } ?? tr("无有效观测", "No usable data"))
            + (slot.hadLimitedReading ? tr(" · 曾受限", " · limited") : "")
    }

    private func load() {
        let store = model.store
        let w = weeks
        DispatchQueue.global(qos: .userInitiated).async {
            let cal = (try? store.load())?.plan.calendar() ?? .current
            let p = UsageSeries.intensity(store.loadHistory(), days: w * 7, now: Date(), calendar: cal)
            DispatchQueue.main.async { if w == weeks { data = p } }
        }
    }
}
