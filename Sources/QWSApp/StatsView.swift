import AppKit
import Charts
import QWSCore
import SwiftUI

/// Statistics: a day's 5-hour-window usage curve (the key data), daily usage for two weeks, weekly utilization.
/// All data is computed locally from `history.jsonl` (readings every 10 minutes while the app runs); nothing is uploaded.
struct StatsView: View {
    @EnvironmentObject var model: AppModel
    @State private var stats: StatsSnapshot?
    @State private var samples: [HistorySample] = []
    @State private var anchors: [AnchorAttempt] = []
    private var plan: Plan { model.snapshot?.config.plan ?? Plan() }
    private var calendar: Calendar { plan.calendar() }
    @State private var day = Date()
    @State private var metric: QuotaMetric = .intensity
    @State private var didChooseInitialDay = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let stats, stats.sampleCount > 0 {
                Card { dayChart }
                tiles(stats)
                HStack(alignment: .top, spacing: 12) {
                    Card { dailyChart }
                    Card { weeklyChart(stats) }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Card { emptyState }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear { load() }
        .onChange(of: model.snapshot?.reading?.readAt) { _ in load() }
        .onChange(of: plan) { _ in load() }
    }

    /// Three equal tiles: this week's quota, the 5-hour windows of the last 14 days, the app's openings.
    private func tiles(_ s: StatsSnapshot) -> some View {
        HStack(alignment: .top, spacing: 12) {
            tile(tr("本周额度", "This week"), s.currentWeeklyReset == .floating ? "0%" : percentText(s.currentWeek?.usedPercent),
                 weeklyResetDetail(s.currentWeeklyReset))
            tile(tr("5 小时窗平均用量", "Avg 5-hour window use"), percentText(s.averageWindowUtilization),
                 tr("近 \(s.windowDays) 天 \(s.windowsCompleted) 个窗 · 用尽 \(s.windowsExhausted) 次", "\(s.windowsCompleted) windows, \(s.windowDays) days · \(s.windowsExhausted) ran out"))
            tile(tr("刷新落在工作中段", "Refresh mid-work"), s.windowsCompleted > 0 ? "\(s.refreshesInMiddleHalf)/\(s.windowsCompleted)" : "—",
                 tr("App 开窗 \(s.appAnchors) 次", "App opened \(s.appAnchors) times")
                    + (s.appWindowsWithoutUse > 0 ? tr("，\(s.appWindowsWithoutUse) 次后未使用", ", \(s.appWindowsWithoutUse) unused") : ""))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func weeklyResetDetail(_ evidence: WeeklyResetEvidence?) -> String {
        switch evidence {
        case .fixed(let t): return tr("预计 \(format(t, "M/d HH:mm")) 重置", "Expected reset \(format(t, "MMM d HH:mm"))")
        case .floating: return tr("重置时间尚未固定", "Reset time not yet fixed")
        default: return tr("重置时间未知", "Reset time unknown")
        }
    }

    private func tile(_ title: String, _ value: String, _ detail: String?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("还没有统计读数", "No readings yet")).font(.headline)
            Text(tr("App 在后台每 10 分钟读一次额度并记录。积累一段时间后，这里会显示每天的额度用量曲线、近两周的每日用量和周额度利用率。", "The app reads the quota every 10 minutes in the background. After a while this page shows each day\u{2019}s usage curve, two weeks of daily usage and weekly utilization."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 20)
    }

    // MARK: One day

    private var dayChart: some View {
        let now = Date()
        let work = model.snapshot?.config.opening.mode == .automatic ? [] : model.activeProfile?.workBlocks ?? []
        let u = UsageSeries.day(day, samples: samples, anchors: anchors, now: now, calendar: calendar, activeWorkBlocks: work)
        let start = u.dayStart
        let rates = UsageSeries.dayRates(samples, day: start, calendar: calendar, now: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr("5 小时窗用量 · ", "5-hour window usage · ") + format(start, tr("M月d日 EEE", "EEE, MMM d"))).font(.system(size: 13, weight: .semibold))
                if !u.points.isEmpty {
                    Text(tr("观测到用掉 \(windows(u.totalPercent)) 个窗", "\(windows(u.totalPercent)) windows of observed use")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { shiftDay(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                Button(tr("今天", "Today")) { day = Date() }.buttonStyle(.borderless).disabled(calendar.isDateInToday(day))
                Button { shiftDay(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
                    .disabled(calendar.isDateInToday(day))
            }
            HStack(spacing: 10) {
                QuotaMetricPicker(metric: $metric)
                Text(metric.dayCaption).font(.caption).foregroundStyle(.secondary)
            }
            DayUsageChart(usage: u, start: start, end: end, blocks: u.workBlocks.map { (calendar.date(on: start, at: $0.start), calendar.date(on: start, at: $0.end)) },
                          calendar: calendar, metric: metric, intensity: rates)
                .frame(height: 150)
            HStack(spacing: 12) {
                if !u.workBlocks.isEmpty {
                    legend(Palette.workFill, u.usesCurrentWorkBlocksForPastDay ? tr("工作时间（当前方案）", "Work time (current plan)") : tr("工作时间", "Work time"))
                }
                if !u.refreshes.isEmpty {
                    HStack(spacing: 4) {
                        Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 14, y: 4)) }
                            .stroke(Palette.refreshSolid, style: StrokeStyle(lineWidth: 1, dash: [3, 2])).frame(width: 14, height: 8)
                        Text(tr("5 小时刷新", "5-hour reset"))
                    }
                }
                if !u.appAnchors.isEmpty { Label(tr("App 开窗", "App opened"), systemImage: "triangle.fill").foregroundStyle(Palette.refreshSolid) }
                if !u.weeklyRecoveries.isEmpty { legend(Palette.continueMark, tr("周刷新", "Weekly reset")) }
                if rates.contains(where: \.limited) {
                    HStack(spacing: 4) { LimitHatch().frame(width: 14, height: 9); Text(tr("受限", "Limited")) }
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            ForEach(u.weeklyRecoveries, id: \.time) { recovery in
                Text(recoveryDetail(recovery)).font(.caption).foregroundStyle(Palette.continueMark)
                    .help(recovery.evidence == .firstDetected
                          ? tr("首次读到周额度恢复为 100% 的时间；实际刷新可能更早。", "First reading with 100% weekly quota available; the refresh may have happened earlier.")
                          : tr("根据下一次已固定的周重置时间减去 168 小时推算，并非直接观测。", "Estimated from the next fixed weekly reset minus 168 hours, not directly observed."))
            }
        }
    }

    private func recoveryDetail(_ r: WeeklyRecovery) -> String {
        let time = format(r.time, "HH:mm")
        return tr("周额度刷新 \(time)", "Weekly quota refresh \(time)")
    }

    // MARK: Two weeks

    private var dailyChart: some View {
        let totals = UsageSeries.dailyTotals(samples, days: 14, now: Date(), calendar: calendar)
        // Days without readings get a short grey stub so they do not read as "used nothing".
        let stub = max(0.2, totals.map { $0.percent / 100 }.max() ?? 0) * 0.06
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("近 14 天每日用量", "Daily usage, last 14 days")).font(.system(size: 13, weight: .semibold))
            Text(tr("单位：个窗 · 灰 = 无读数", "Unit: windows · grey = no data")).font(.caption2).foregroundStyle(.secondary)
            Chart {
                ForEach(totals, id: \.day) { t in
                    if t.hasData {
                        BarMark(x: .value("日期", t.day, unit: .day), y: .value("窗", t.percent / 100))
                            .foregroundStyle(calendar.isDate(t.day, inSameDayAs: day) ? Palette.windowStroke : Palette.windowStroke.opacity(0.35))
                    } else {
                        BarMark(x: .value("日期", t.day, unit: .day), y: .value("窗", stub))
                            .foregroundStyle(Color.secondary.opacity(calendar.isDate(t.day, inSameDayAs: day) ? 0.45 : 0.2))
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { v in
                    AxisValueLabel { if let d = v.as(Date.self) { Text(format(d, "M/d")) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            let origin = geo[proxy.plotAreaFrame].origin
                            if let d: Date = proxy.value(atX: location.x - origin.x) { day = d }
                        }
                }
            }
            .frame(height: 110)
        }
    }

    // MARK: Weekly utilization

    /// Past weekly periods' peak usage, as a line (requested: weekly quota utilization over time).
    private func weeklyChart(_ s: StatsSnapshot) -> some View {
        // One slot per quota period, not per calendar day. Keep internal gaps but omit leading padding.
        let weeks = Array(s.weeks.drop(while: { $0.usedPercent == nil }))
        let ticks = weeks.indices.filter { weeks.count <= 6 || (weeks.count - 1 - $0).isMultiple(of: 2) }
        // Place labels away from the middle gridline, reserving room only near the outer edges.
        let peaks = weeks.compactMap(\.usedPercent)
        let lowerInset: CGFloat = peaks.contains { $0 < 22 } ? 18 : 0
        let upperInset: CGFloat = peaks.contains { $0 > 78 } ? 18 : 0
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("每周额度利用率", "Weekly quota utilization")).font(.system(size: 13, weight: .semibold))
            Text(tr("每个周期观测到的最高用量", "Highest observed use per period")).font(.caption2).foregroundStyle(.secondary)
            if weeks.isEmpty {
                Text(tr("还没有周额度记录", "No weekly readings yet")).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                Chart {
                    ForEach(weeks.indices, id: \.self) { i in
                        let w = weeks[i]
                        if let peak = w.usedPercent {
                            let segment = weeks[..<i].lastIndex(where: { $0.usedPercent == nil }) ?? -1
                            LineMark(x: .value("周期", i), y: .value("%", peak), series: .value("连续周期", segment))
                                .foregroundStyle(Palette.workStroke)
                            PointMark(x: .value("周期", i), y: .value("%", peak))
                                .foregroundStyle(w.inProgress ? Palette.workStroke.opacity(0.45) : Palette.workStroke)
                                .accessibilityLabel(Text(format(w.weekStart, "M/d HH:mm")))
                                .accessibilityValue(Text(percentText(peak)))
                                .annotation(position: peak < 50 ? .bottom : .top, spacing: 3) {
                                    Text(percentText(peak)).font(.system(size: 9).monospacedDigit())
                                        .foregroundStyle(.secondary).fixedSize()
                                        .help(weeklyDetail(w))
                                }
                        }
                    }
                }
                .chartXScale(domain: -0.5...(Double(weeks.count) - 0.5))
                .chartYScale(domain: 0...100, range: .plotDimension(startPadding: lowerInset, endPadding: upperInset))
                .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                .chartXAxis {
                    AxisMarks(values: ticks) { v in
                        AxisValueLabel(centered: false, anchor: .top) {
                            if let i = v.as(Int.self), weeks.indices.contains(i) {
                                Text(format(weeks[i].weekStart, "M/d")).font(.system(size: 9).monospacedDigit()).fixedSize()
                            }
                        }
                    }
                }
                .frame(height: 110)
            }
        }
    }

    private func weeklyDetail(_ week: WeeklyStat) -> String {
        let start = format(week.weekStart, "M/d HH:mm")
        let end = week.inProgress ? tr("至今", "now") : format(week.weekEnd, "M/d HH:mm")
        let detail = week.isLowerBound ? tr(" · 周期末读数不完整", " · Incomplete readings near the end") : ""
        return "\(start) – \(end) · \(percentText(week.usedPercent))\(detail)"
    }

    private func hours(_ minutes: Double) -> String {
        minutes < 90 ? tr("\(Int(minutes.rounded())) 分钟", "\(Int(minutes.rounded())) min") : String(format: tr("%.1f 小时", "%.1f h"), minutes / 60)
    }

    // MARK: Helpers

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 6); Text(text) }
    }

    private func windows(_ percent: Double) -> String { String(format: "%.1f", percent / 100) }

    private func percentText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    private func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.timeZone = calendar.timeZone
        f.locale = L10n.locale
        f.dateFormat = pattern
        return f.string(from: date)
    }

    private func shiftDay(_ delta: Int) {
        if let d = calendar.date(byAdding: .day, value: delta, to: day), d <= Date() { day = d }
    }

    private func load() {
        let store = model.store
        let history = store.loadHistory()
        samples = UsageSeries.accountSamples(history)
        anchors = store.loadAnchorLedger().attempts
        stats = StatsCalculator.compute(samples: history, plan: plan, now: Date(), anchors: anchors)
        // Open on the most recent day with usage, else today.
        guard !didChooseInitialDay, !samples.isEmpty else { return }
        didChooseInitialDay = true
        let today = UsageSeries.day(day, samples: samples, now: Date(), calendar: calendar)
        if calendar.isDateInToday(day), today.totalPercent == 0, today.weeklyRecoveries.isEmpty,
           let busiest = UsageSeries.dailyTotals(samples, days: 14, now: Date(), calendar: calendar).last(where: { $0.percent > 0 }) {
            day = busiest.day
        }
    }
}

extension QuotaMetric {
    var label: String {
        switch self {
        case .intensity: return tr("使用强度", "Intensity")
        case .used: return tr("已用额度", "Quota used")
        case .remaining: return tr("剩余额度", "Quota left")
        }
    }

    var dayCaption: String {
        switch self {
        case .intensity: return tr("每半小时平均 · 窗/小时", "30-min average · windows/h")
        case .used: return tr("5 小时窗已用百分比", "Used % of the 5-hour window")
        case .remaining: return tr("5 小时窗剩余百分比", "Remaining % of the 5-hour window")
        }
    }

    var color: Color {
        switch self {
        case .intensity: return Palette.intensity
        case .used: return Palette.windowStroke
        case .remaining: return Palette.workStroke
        }
    }

    var chartStroke: StrokeStyle { StrokeStyle(lineWidth: 1.5, lineJoin: .round) }

    func axisValue(_ v: Double) -> String { self == .intensity ? String(format: "%g", v) : "\(Int(v.rounded()))%" }
    func displayValue(_ v: Double) -> String {
        self == .intensity ? String(format: tr("%.2f 窗/小时", "%.2f windows/h"), v) : String(format: "%g%%", (v * 10).rounded() / 10)
    }
    func upperBound(peak: Double) -> Double {
        guard self == .intensity else { return 100 }
        guard peak > 0 else { return 1 }
        let unit = pow(10, floor(log10(peak)))
        return ([1.0, 2, 5, 10].first { $0 * unit >= peak } ?? 10) * unit
    }
}

struct QuotaMetricPicker: View {
    @Binding var metric: QuotaMetric
    var body: some View {
        Picker(tr("指标", "Metric"), selection: $metric) {
            ForEach(QuotaMetric.allCases, id: \.self) { m in Text(m.label).tag(m) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help(tr("三项指标来自同一份本地额度记录，切换无需重新采样。", "All three metrics use the same local quota history; switching requires no new readings."))
    }
}

private struct LimitHatch: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.12)))
            var lines = Path()
            for x in stride(from: -size.height, to: size.width, by: 6) {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(lines, with: .color(.gray.opacity(0.38)), lineWidth: 0.8)
        }
    }
}

extension View {
    /// One continuous pattern behind the marks, clipped to actual observations (dates or clock hours).
    func quotaLimitBands<X: Plottable & Comparable>(_ ranges: [Range<X>]) -> some View {
        chartBackground { proxy in
            if !ranges.isEmpty {
                GeometryReader { geo in
                    let plot = geo[proxy.plotAreaFrame]
                    LimitHatch()
                        .frame(width: plot.width, height: plot.height)
                        .mask {
                            Path { path in
                                for range in ranges {
                                    guard let x = proxy.position(forX: range.lowerBound),
                                          let end = proxy.position(forX: range.upperBound) else { continue }
                                    path.addRect(CGRect(x: min(x, end), y: 0, width: abs(end - x), height: plot.height))
                                }
                            }
                        }
                        .offset(x: plot.minX, y: plot.minY)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// The one-day usage chart, split into small builders (keeps the type checker fast).
struct DayUsageChart: View {
    var usage: DayUsage
    var start: Date
    var end: Date
    var blocks: [(Date, Date)]
    var calendar: Calendar
    var metric: QuotaMetric
    var intensity: [DayIntensitySlot]
    @State private var hover: Date?

    private var yMax: Double { metric.upperBound(peak: intensity.compactMap(\.windowsPerHour).max() ?? 0) }
    private var hasValues: Bool { metric == .intensity ? intensity.contains { $0.windowsPerHour != nil } : !usage.points.isEmpty }
    private var limitedText: String { tr("受限，需求未知", "Limited; demand unknown") }
    private var emptyMessage: String {
        if metric == .intensity {
            if intensity.contains(where: \.limited) || usage.points.contains(where: \.limited) { return limitedText }
            if !usage.points.isEmpty { return tr("连续读数不足，无法计算强度", "Not enough consecutive readings for intensity") }
        }
        return tr("这一天没有有效的 5 小时窗读数", "No valid 5-hour readings this day")
    }
    private func level(_ p: UsagePoint) -> Double { metric == .remaining ? 100 - p.usedPercent : p.usedPercent }

    private struct Selection { var time: Date; var value: Double?; var text: String }
    private func selection(at h: Date) -> Selection? {
        guard h >= start, h < end else { return nil }
        let slot = intensity.last { $0.start <= h }
        let span = slot?.spans.first { $0.start <= h && h < $0.end }
        let nearest = usage.points.min { abs($0.time.timeIntervalSince(h)) < abs($1.time.timeIntervalSince(h)) }
        let nearby = nearest.flatMap { abs($0.time.timeIntervalSince(h)) <= 120 ? $0 : nil }
        if metric == .intensity {
            if let slot, let span, !span.limited, let rate = slot.windowsPerHour {
                let range = "\(hhmm(slot.start))–\(hhmm(slot.start.addingTimeInterval(1800)))"
                return Selection(time: span.midpoint, value: rate, text: range + " · " + metric.displayValue(rate))
            }
            guard span?.limited == true || nearby?.limited == true else { return nil }
            let time = span == nil ? nearby?.time ?? h : h
            return Selection(time: time, value: nil, text: "\(hhmm(time)) · \(limitedText)")
        }
        // Snap close to real samples without snapping out of (or into) a limited span.
        let p: UsagePoint
        if let nearby, span == nil || nearby.limited == span?.limited {
            p = nearby
        } else if let before = usage.points.last(where: { $0.time <= h }), let after = usage.points.first(where: { $0.time > h }), before.segment == after.segment {
            p = before
        } else if span?.limited == true {
            return Selection(time: h, value: nil, text: "\(hhmm(h)) · \(limitedText)")
        } else { return nil }
        return Selection(time: p.time, value: level(p), text: "\(hhmm(p.time)) · \(metric.label) \(metric.displayValue(level(p)))" + (p.limited ? " · " + limitedText : ""))
    }

    var body: some View {
        Chart {
            blockMarks
            refreshMarks
            anchorMarks
            if metric == .intensity { intensityMarks } else { usageMarks }
            weeklyRecoveryMarks
            hoverMarks
        }
        .quotaLimitBands(intensity.flatMap(\.spans).filter(\.limited).map { $0.start..<$0.end })
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(Color.clear).contentShape(Rectangle())
                    .overlay(alignment: .topLeading) {
                        if let h = hover, h >= start, h < end {
                            Text(selection(at: h)?.text ?? tr("\(hhmm(h)) · 无有效观测", "\(hhmm(h)) · No observation"))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .controlBackgroundColor)).shadow(radius: 1))
                                .padding(.leading, 4).allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if !hasValues, hover == nil {
                            Text(emptyMessage).font(.caption).foregroundStyle(.secondary).padding(5)
                                .background(Color(nsColor: .controlBackgroundColor)).allowsHitTesting(false)
                        }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            let x = loc.x - geo[proxy.plotAreaFrame].origin.x
                            hover = proxy.value(atX: x)
                        case .ended:
                            hover = nil
                        }
                    }
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: 0...yMax)
        .chartXAxis {
            AxisMarks(values: hourTicks) { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Date.self) { Text(hour(d)) } }
            }
        }
        .chartYAxis {
            AxisMarks(values: [0.0, yMax / 2, yMax]) { v in
                AxisGridLine()
                AxisValueLabel { if let n = v.as(Double.self) { Text(metric.axisValue(n)) } }
            }
        }
    }

    private var hourTicks: [Date] {
        stride(from: 0, to: 24, by: 3).compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: start) } + [end]
    }

    private func hour(_ d: Date) -> String {
        d == end ? "24" : "\(calendar.component(.hour, from: d))"
    }

    @ChartContentBuilder private var blockMarks: some ChartContent {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
            RectangleMark(xStart: .value("开始", b.0), xEnd: .value("结束", b.1), yStart: .value("", 0), yEnd: .value("", yMax))
                .foregroundStyle(Palette.workFill.opacity(0.5))
        }
    }

    @ChartContentBuilder private var refreshMarks: some ChartContent {
        ForEach(usage.refreshes, id: \.self) { r in
            RuleMark(x: .value("刷新", r))
                .foregroundStyle(Palette.refreshSolid.opacity(0.8))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
    }

    @ChartContentBuilder private var weeklyRecoveryMarks: some ChartContent {
        ForEach(usage.weeklyRecoveries, id: \.time) { r in
            RuleMark(x: .value(tr("周额度刷新", "Weekly quota refresh"), r.time))
                .lineStyle(StrokeStyle(lineWidth: 2))
                .foregroundStyle(Palette.continueMark)
        }
    }

    @ChartContentBuilder private var intensityMarks: some ChartContent {
        ForEach(Array(UsageSeries.dayRateRuns(intensity).enumerated()), id: \.offset) { index, run in
            ForEach(run, id: \.time) { p in
                LineMark(x: .value("", p.time), y: .value(metric.label, p.rate), series: .value("", index))
                    .interpolationMethod(.monotone).lineStyle(metric.chartStroke).foregroundStyle(metric.color)
            }
        }
    }

    @ChartContentBuilder private var anchorMarks: some ChartContent {
        ForEach(usage.appAnchors, id: \.self) { a in
            PointMark(x: .value("开窗", a), y: .value("用量", 0))
                .symbol(.triangle)
                .symbolSize(40)
                .foregroundStyle(Palette.refreshSolid)
        }
    }

    @ChartContentBuilder private var hoverMarks: some ChartContent {
        if let h = hover, let selected = selection(at: h) {
            RuleMark(x: .value("", selected.time)).foregroundStyle(Color.secondary.opacity(0.5))
            if let value = selected.value {
                PointMark(x: .value("", selected.time), y: .value(metric.label, value)).foregroundStyle(metric.color).symbolSize(30)
            }
        }
    }

    private func hhmm(_ d: Date) -> String {
        let f = DateFormatter(); f.timeZone = calendar.timeZone; f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    @ChartContentBuilder private var usageMarks: some ChartContent {
        ForEach(Array(usage.points.enumerated()), id: \.offset) { i, p in
            if (i == 0 || usage.points[i - 1].segment != p.segment) &&
                (i + 1 == usage.points.count || usage.points[i + 1].segment != p.segment) {
                PointMark(x: .value("", p.time), y: .value(metric.label, level(p)))
                    .symbolSize(10).foregroundStyle(metric.color)
                    .accessibilityLabel(p.limited ? limitedText : metric.label)
            } else {
                LineMark(x: .value("", p.time), y: .value(metric.label, level(p)), series: .value("", p.segment))
                    .interpolationMethod(.stepEnd).lineStyle(metric.chartStroke).foregroundStyle(metric.color)
                    .accessibilityLabel(p.limited ? limitedText : metric.label)
            }
        }
    }
}
