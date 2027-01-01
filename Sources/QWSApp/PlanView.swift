import QWSCore
import Charts
import SwiftUI

/// Timeline and recommendations edit the same in-memory profile. Only OpeningFooter can save it.
struct ProfileEditor: View {
    @EnvironmentObject var model: AppModel
    @Binding var profile: RefreshProfile

    @State private var habitState: HabitState = .idle
    @State private var habitScope: HabitScope = .allDay
    @State private var habitHistory: (intervals: [DateInterval], observedAt: Date)?
    @State private var habitRequestID = UUID()
    @State private var recommendation: RefreshRecommendation?
    private let habitDays = 28

    private var planZone: String { (model.snapshot?.config.plan.calendar() ?? .current).timeZone.identifier }

    @State private var recommendationUndo: (before: RefreshProfile, applied: RefreshProfile)?
    @State private var showNotes = false

    enum HabitState {
        case idle, loading
        case ready(UsageHabit, RefreshRecommendation)
        case insufficient(String), failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                TimelineEditor(profile: $profile, everyOpening: model.draft.continuation && model.draft.settings.everyScheduled) { _ in recommendationUndo = nil }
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
                Divider()
                IntensityChart(profile: profile)
            }
        }
        .onAppear {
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

    private func adopt(_ p: RefreshProfile) {
        recommendationUndo = (profile, p)
        profile = p
    }

    private var statusLine: some View {
        let notes = profile.notes(autoContinueOn: model.draft.continuation)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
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
                            adopt(profile.with(workBlocks: rec.workBlocks))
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
                adopt(profile.adopting(openings: openings, from: source))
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
        defer { recommendationUndo = nil }
        guard let undo = recommendationUndo else { return }
        var before = undo.before, applied = undo.applied
        before.name = profile.name; applied.name = profile.name
        if profile == applied { profile = before }
    }
}

/// Average use by time of day over recent weeks, with the plan on top: are refreshes in the middle of heavy use?
/// From local readings (no conversation data). Unit: 5-hour windows per hour.
struct IntensityChart: View {
    @EnvironmentObject var model: AppModel
    var profile: RefreshProfile?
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
                    ForEach(profile?.workBlocks ?? [], id: \.self) { b in
                        RectangleMark(xStart: .value("s", Double(b.start.minuteOfDay) / 60), xEnd: .value("e", Double(b.end.minuteOfDay) / 60))
                            .foregroundStyle(Palette.workFill.opacity(0.45))
                    }
                    ForEach(Array(runs.enumerated()), id: \.offset) { index, run in
                        ForEach(run, id: \.minuteOfDay) { s in
                            let hour = Double(s.minuteOfDay + d.slotMinutes / 2) / 60
                            if let value = s.value(for: metric) {
                                if run.count == 1 {
                                    PointMark(x: .value("h", hour), y: .value(metric.label, value))
                                        .symbolSize(10).foregroundStyle(metric.color)
                                } else {
                                    LineMark(x: .value("h", hour), y: .value(metric.label, value), series: .value("segment", index))
                                        .interpolationMethod(metric == .intensity ? .monotone : .stepCenter)
                                        .lineStyle(metric.chartStroke)
                                        .foregroundStyle(metric.color)
                                }
                            }
                        }
                    }
                    ForEach(profile?.windowStarts ?? [], id: \.self) { t in
                        RuleMark(x: .value("r", Double(t.minuteOfDay) / 60))
                            .foregroundStyle(Palette.refreshSolid.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .quotaLimitBands(d.limitedHours)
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
                                    let center = Double(s.minuteOfDay + d.slotMinutes / 2) / 60
                                    if let value = s.value(for: metric), let x = proxy.position(forX: center), let y = proxy.position(forY: value) {
                                        let plot = geo[proxy.plotAreaFrame]
                                        Circle().fill(metric.color).frame(width: 6, height: 6)
                                            .position(x: plot.minX + x, y: plot.minY + y).allowsHitTesting(false)
                                    }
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
                Text((profile == nil ? "" : tr("虚线：计划开窗 · 蓝底：工作时间 · ", "Dashes: openings · blue: work · "))
                    + tr("灰斜纹：受限 · \(d.daysWithData) 天有读数", "Grey stripes: limited · \(d.daysWithData) days with readings"))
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
        let value = slot.value(for: metric).map { metric.label + " " + metric.displayValue($0) } ?? tr("无有效观测", "No usable data")
        let detail = label + " · " + value
        if slot.limited > 0 {
            let percent = slot.limited.formatted(.percent.precision(.fractionLength(0...1)))
            return detail + tr(" · 观测时长中 \(percent) 受限，需求未知", " · Limited for \(percent) of observed time; demand unknown")
        }
        return detail + (slot.hadLimitedReading ? tr(" · 曾受限，需求未知", " · Limited reading; demand unknown") : "")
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
