import AppKit
import QWSCore
import SwiftUI

/// The editable times are starts. Refresh endpoints are an implementation detail of the scheduler.
struct TimelineEditor: View {
    @Binding var profile: RefreshProfile
    var everyOpening: Bool
    var onCommit: (RefreshProfile) -> Void

    enum BlockOp { case create(anchor: Int), move(index: Int, grab: Int, length: Int), resizeStart(Int), resizeEnd(Int) }

    @State private var draftBlocks: [FocusBlock]?
    @State private var blockOp: BlockOp?
    @State private var draftPoint: (original: LocalTime, shown: LocalTime)?
    @State private var selectedBlock: Int?
    @State private var editingTime: LocalTime?
    @State private var hint: String?

    private var gutter: CGFloat { L10n.current == .en ? 58 : 34 }
    private let badgeWidth: CGFloat = 54 // Fits HH:mm and the continuation symbol.
    private let pinLane: CGFloat = 30
    private let windowLane: CGFloat = 26
    private let workLane: CGFloat = 46
    private let axisHeight: CGFloat = 16
    private let gap: CGFloat = 4
    private var totalHeight: CGFloat { pinLane + windowLane + workLane + axisHeight + 3 * gap }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let points = profile.openingTimes
                let w = max(geo.size.width - gutter, CGFloat(points.count) * (badgeWidth + 4))
                ScrollView(.horizontal, showsIndicators: w > geo.size.width - gutter) {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: gap) {
                            laneLabel(tr("开窗", "Openings"), pinLane)
                            laneLabel(tr("窗口", "Window"), windowLane)
                            laneLabel(tr("工作", "Work"), workLane)
                            Color.clear.frame(height: axisHeight)
                        }
                        .frame(width: gutter, alignment: .leading)
                        VStack(spacing: gap) {
                            pointLane(points, width: w)
                            windowLaneView(width: w)
                            workLaneView(width: w)
                            axisView(width: w)
                        }
                        .overlay(alignment: .topLeading) { connectors(width: w).allowsHitTesting(false).accessibilityHidden(true) }
                    }
                }
            }
            .frame(height: totalHeight)
            footer
        }
        .overlayPreferenceValue(TimelineInteractionAreas.self) { areas in
            if editingTime != nil || selectedBlock != nil || hint != nil {
                GeometryReader { geo in
                    TimelineBoundaryView(areas: areas.map { geo[$0] }, dismiss: clearSelection)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onChange(of: profile.openingTimes) { times in
            if let editingTime, !times.contains(editingTime) { clearSelection() }
        }
        .onDisappear { clearSelection() }
        .onDeleteCommand { deleteSelection() }
    }

    private func laneLabel(_ text: String, _ height: CGFloat) -> some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).frame(height: height)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let t = editingTime, profile.isAppOpened(windowStartingAt: t) {
                pointEditor(t).timelineInteractionArea()
            } else if let i = selectedBlock, profile.workBlocks.indices.contains(i) {
                let b = profile.workBlocks[i]
                HStack(spacing: 8) {
                    Text(tr("工作时间", "Work time"))
                    stepper(b.start.description, minus: { nudgeBlock(i, start: -30) }, plus: { nudgeBlock(i, start: 30) })
                    Text("–")
                    stepper(b.end.description, minus: { nudgeBlock(i, end: -30) }, plus: { nudgeBlock(i, end: 30) })
                    Button(role: .destructive) { deleteSelection() } label: { Label(tr("删除", "Delete"), systemImage: "trash") }.controlSize(.small)
                }
                .timelineInteractionArea()
            } else {
                Text(tr("点空白处添加开窗，点时间标签编辑。", "Click empty space on Openings to add a time; click a time to edit."))
            }
            if let hint { Text(hint) }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func clearSelection() {
        editingTime = nil
        selectedBlock = nil
        hint = nil
    }

    private func selectPoint(_ t: LocalTime) {
        selectedBlock = nil
        editingTime = t
        hint = nil
    }

    private func destination(_ t: LocalTime) -> String {
        let r = profile.refreshOpening(windowStartingAt: t)
        return (r < t ? tr("次日 ", "next day ") : "") + r.description
    }

    private func modeLabel(_ continues: Bool) -> String {
        continues ? tr("开窗＋继续", "Open + continue") : tr("开窗", "Open")
    }

    private func pointEditor(_ t: LocalTime) -> some View {
        HStack(spacing: 10) {
            stepper(t.description, minus: { nudge(t, by: -30) }, plus: { nudge(t, by: 30) })
            Picker(tr("\(t) 的开窗动作", "Action at \(t)"), selection: Binding(get: { everyOpening || profile.continueAt.contains(t) }, set: { enabled in
                guard !everyOpening, profile.isAppOpened(windowStartingAt: t) else { return }
                var edited = profile
                edited.continueAt = enabled ? Array(Set(edited.continueAt + [t])).sorted() : edited.continueAt.filter { $0 != t }
                hint = nil
                commit(edited)
            })) {
                Text(modeLabel(false)).tag(false)
                Text(modeLabel(true)).tag(true)
            }
            .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize().disabled(everyOpening)
            Button(role: .destructive) { deleteSelection() } label: { Label(tr("删除", "Delete"), systemImage: "trash") }
                .controlSize(.small).accessibilityLabel(tr("删除 \(t) 的开窗", "Delete opening at \(t)"))
        }
    }

    private func stepper(_ value: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            Button(action: minus) { Image(systemName: "minus").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless).help(tr("提前半小时", "30 minutes earlier"))
                .accessibilityLabel(tr("将 \(value) 提前半小时", "Move \(value) 30 minutes earlier"))
            Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit()).frame(minWidth: 40)
            Button(action: plus) { Image(systemName: "plus").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.borderless).help(tr("推后半小时", "30 minutes later"))
                .accessibilityLabel(tr("将 \(value) 推后半小时", "Move \(value) 30 minutes later"))
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(Palette.track))
    }

    private func nudgeBlock(_ i: Int, start: Int = 0, end: Int = 0) {
        var blocks = profile.workBlocks
        guard blocks.indices.contains(i) else { clearSelection(); return }
        let b = blocks[i]
        let s = max(0, b.start.minuteOfDay + start), e = min(1440, b.end.minuteOfDay + end)
        guard e - s >= 30 else { hint = tr("工作时间至少半小时", "Work time must be at least 30 minutes"); return }
        blocks[i] = FocusBlock(start: LocalTime(minuteOfDay: s), end: LocalTime(minuteOfDay: e))
        let merged = FocusBlock.mergeOverlapping(blocks)
        hint = nil
        if merged.count != blocks.count { selectedBlock = nil }
        commit(profile.with(workBlocks: merged))
    }

    private func nudge(_ time: LocalTime, by delta: Int) {
        moveOpening(time, to: LocalTime(minuteOfDay: (time.minuteOfDay + delta + 1440) % 1440))
    }

    private func moveOpening(_ original: LocalTime?, to time: LocalTime) {
        guard original != time else { return }
        var starts = profile.openingTimes
        if let original {
            guard let i = starts.firstIndex(of: original) else { return }
            starts.remove(at: i)
        }
        guard !starts.contains(time) else { hint = tr("这里已有开窗。", "An opening is already scheduled here."); return }
        selectPoint(time)
        let edited = profile.with(openingTimes: starts + [time])
        if !everyOpening && edited.continueAt != profile.continueAt {
            hint = tr("新时间只开窗；原时间的继续许可已取消。", "The new time opens only; the old continuation permission was cleared.")
        }
        commit(edited) // Tight spacing is allowed; the plan’s notes explain it without blocking the edit.
    }

    // MARK: Geometry

    private func x(_ minute: Int, _ w: CGFloat) -> CGFloat { CGFloat(minute) / 1440 * w }
    private func rawMinute(_ x: CGFloat, _ w: CGFloat) -> Double { Double(max(0, min(w, x)) / max(1, w)) * 1440 }
    private func snap(_ x: CGFloat, _ w: CGFloat) -> Int { Int((rawMinute(x, w) / 30).rounded()) * 30 }
    private var effectiveProfile: RefreshProfile {
        guard let d = draftPoint, d.shown != d.original, !profile.openingTimes.contains(d.shown) else { return profile }
        return profile.with(openingTimes: profile.openingTimes.filter { $0 != d.original } + [d.shown])
    }

    private func connectors(width w: CGFloat) -> some View {
        let bottom = pinLane + gap + windowLane + gap + workLane * 0.40
        let openings = effectiveProfile.openingTimes
        return Canvas { ctx, _ in
            for t in openings {
                let tx = x(t.minuteOfDay, w)
                var p = Path()
                p.move(to: CGPoint(x: tx, y: pinLane))
                p.addLine(to: CGPoint(x: tx, y: bottom))
                ctx.stroke(p, with: .color(Palette.refreshSolid.opacity(0.65)), lineWidth: 1)
                ctx.fill(Path(ellipseIn: CGRect(x: tx - 2.5, y: bottom - 2.5, width: 5, height: 5)), with: .color(Palette.refreshSolid))
            }
        }
        .frame(width: w, height: totalHeight)
    }

    // Keep close and midnight-adjacent labels visible on one row. Each leader still touches its true start.
    private func badgeCenters(_ points: [LocalTime], width w: CGFloat) -> [CGFloat] {
        var centers: [CGFloat] = []
        for (i, point) in points.enumerated() {
            let spacing = badgeWidth + 4
            let left = centers.last.map { $0 + spacing } ?? badgeWidth / 2
            let right = w - badgeWidth / 2 - CGFloat(points.count - i - 1) * spacing
            centers.append(min(max(left, x(point.minuteOfDay, w)), right))
        }
        return centers
    }

    private func pointLane(_ points: [LocalTime], width w: CGFloat) -> some View {
        let centers = badgeCenters(points, width: w)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { v in
                    moveOpening(nil, to: LocalTime(minuteOfDay: snap(v.location.x, w) % 1440))
                })
            ForEach(Array(points.enumerated()), id: \.element) { i, point in
                let dragging = draftPoint?.original == point
                let shown = dragging ? draftPoint!.shown : point
                let center = dragging ? min(w - badgeWidth / 2, max(badgeWidth / 2, x(shown.minuteOfDay, w))) : centers[i]
                let continues = everyOpening || (point == shown && profile.continueAt.contains(point))
                let collision = point != shown && points.contains(shown)
                let fill: Color = collision ? .secondary : (continues ? Palette.continueBadgeFill : Palette.refreshSolid)
                Path { line in
                    line.move(to: CGPoint(x: center, y: 21))
                    line.addLine(to: CGPoint(x: x(shown.minuteOfDay, w), y: pinLane))
                }
                .stroke((continues ? Palette.continueMark : fill).opacity(0.65), lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true)
                Button { editingTime == point ? clearSelection() : selectPoint(point) } label: {
                    HStack(spacing: 3) {
                        Text(shown.description).font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        if continues { Image(systemName: "play.fill").font(.system(size: 8)) }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .foregroundStyle(continues ? Palette.continueBadgeText : Color.white).background(Capsule().fill(fill))
                    .overlay(Capsule().strokeBorder(editingTime == point ? Color.primary : .clear, lineWidth: 1.5))
                    .fixedSize().contentShape(Capsule())
                }
                .buttonStyle(.plain).help("\(shown) · " + modeLabel(continues))
                .accessibilityLabel(tr("\(shown) 开窗", "Opening at \(shown)")).accessibilityValue(modeLabel(continues))
                .accessibilityAddTraits(editingTime == point ? .isSelected : [])
                .highPriorityGesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("openingLane"))
                    .onChanged { v in
                        let raw = Double(point.minuteOfDay) + Double(v.translation.width / max(w, 1)) * 1440
                        let snapped = Int((raw / 30).rounded()) * 30
                        draftPoint = (point, LocalTime(minuteOfDay: (snapped % 1440 + 1440) % 1440))
                    }.onEnded { _ in
                        guard let d = draftPoint else { return }
                        draftPoint = nil
                        moveOpening(d.original, to: d.shown)
                    })
                .position(x: center, y: 12).zIndex(dragging ? 1 : 0)
            }
        }
        .frame(width: w, height: pinLane).coordinateSpace(name: "openingLane").timelineInteractionArea()
    }

    private func windowLaneView(width w: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Palette.track)
            ForEach(effectiveProfile.plannedWindows, id: \.openTime) { win in
                ForEach(Array(win.segments.enumerated()), id: \.offset) { _, seg in
                    let x0 = x(seg.start, w) + 1, x1 = x(seg.end, w) - 1
                    if x1 > x0 {
                        Button { selectPoint(win.openTime) } label: {
                            RoundedRectangle(cornerRadius: 4).fill(Palette.windowFill)
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(editingTime == win.openTime ? Color.primary : Palette.windowStroke,
                                                                                       lineWidth: editingTime == win.openTime ? 2 : 1))
                                .frame(width: x1 - x0, height: windowLane - 6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("计划窗口 \(win.openTime) 至 \(destination(win.openTime))", "Planned window \(win.openTime) to \(destination(win.openTime))"))
                        .accessibilityHint(tr("选择开窗动作", "Choose opening action"))
                        .help(tr("点击设置 \(win.openTime) 的开窗动作", "Set the opening action at \(win.openTime)"))
                        .timelineInteractionArea()
                        .offset(x: x0, y: 3)
                    }
                }
            }
        }
        .frame(width: w, height: windowLane)
    }

    // MARK: Work lane

    private func workLaneView(width w: CGFloat) -> some View {
        let blocks = draftBlocks ?? profile.workBlocks
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(Palette.track)
            ForEach(Array(stride(from: 60, to: 1440, by: 60)), id: \.self) { m in
                Rectangle().fill(m % 180 == 0 ? Palette.grid.opacity(1.6) : Palette.grid.opacity(0.5))
                    .frame(width: 1, height: workLane - 12)
                    .offset(x: x(m, w), y: 6)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                let bx = x(b.start.minuteOfDay, w), bw = max(2, x(b.end.minuteOfDay, w) - bx)
                let selected = selectedBlock == i
                RoundedRectangle(cornerRadius: 6)
                    .fill(Palette.workFill)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.primary : Palette.workStroke,
                                                                           lineWidth: selected ? 2 : 1))
                    .frame(width: bw, height: workLane - 8)
                    .offset(x: bx, y: 4)
                let label = blockLabel(b, width: bw)
                if !label.isEmpty {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.workText)
                        .lineLimit(1).fixedSize()
                        .offset(x: bx + 7, y: workLane - 21)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: w, height: workLane)
        .timelineInteractionArea()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { blockDragChanged($0, w) }.onEnded { blockDragEnded($0, w) })
        .onContinuousHover { phase in
            if case .active(let p) = phase, edgeHit(p.x, w) != nil { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        }
    }

    private func blockLabel(_ b: FocusBlock, width: CGFloat) -> String {
        if width > 70 { return "\(b.start.hour):\(String(format: "%02d", b.start.minute))–\(b.end.hour):\(String(format: "%02d", b.end.minute))" }
        if width > 36 { return "\(b.start.hour)–\(b.end.hour)" }
        return ""
    }

    private func edgeHit(_ px: CGFloat, _ w: CGFloat) -> (index: Int, start: Bool)? {
        for (i, b) in profile.workBlocks.enumerated() {
            if abs(x(b.start.minuteOfDay, w) - px) <= 6 { return (i, true) }
            if abs(x(b.end.minuteOfDay, w) - px) <= 6 { return (i, false) }
        }
        return nil
    }

    private func blockDragChanged(_ v: DragGesture.Value, _ w: CGFloat) {
        let base = profile.workBlocks
        if blockOp == nil {
            let sx = v.startLocation.x
            if let e = edgeHit(sx, w) {
                blockOp = e.start ? .resizeStart(e.index) : .resizeEnd(e.index)
            } else if let i = base.firstIndex(where: { x($0.start.minuteOfDay, w) <= sx && sx <= x($0.end.minuteOfDay, w) }) {
                let b = base[i]
                blockOp = .move(index: i, grab: Int(rawMinute(sx, w)) - b.start.minuteOfDay, length: b.lengthMinutes)
            } else {
                blockOp = .create(anchor: snap(sx, w))
            }
        }
        guard let op = blockOp else { return }
        var blocks = base
        let m = snap(v.location.x, w)
        switch op {
        case .create(let anchor):
            // Both ends snap to the nearest half hour, then order them: dragging left or right gives the same block
            // (review 12-26: 13:00→09:00 used to give 09:00–13:30).
            var s = min(anchor, m), e = max(anchor, m)
            if e - s < 30 { e = min(1440, s + 30); s = e - 30 }
            blocks.append(FocusBlock(start: LocalTime(minuteOfDay: s), end: LocalTime(minuteOfDay: e)))
        case .move(let i, let grab, let length):
            let raw = Int(rawMinute(v.location.x, w)) - grab
            let s = max(0, min(1440 - length, Int((Double(raw) / 30).rounded()) * 30))
            blocks[i] = FocusBlock(start: LocalTime(minuteOfDay: s), end: LocalTime(minuteOfDay: s + length))
        case .resizeStart(let i):
            let s = max(0, min(blocks[i].end.minuteOfDay - 30, m))
            blocks[i] = FocusBlock(start: LocalTime(minuteOfDay: s), end: blocks[i].end)
        case .resizeEnd(let i):
            let e = min(1440, max(blocks[i].start.minuteOfDay + 30, m))
            blocks[i] = FocusBlock(start: blocks[i].start, end: LocalTime(minuteOfDay: e))
        }
        draftBlocks = blocks.sorted { $0.start < $1.start }
    }

    private func blockDragEnded(_ v: DragGesture.Value, _ w: CGFloat) {
        defer { draftBlocks = nil; blockOp = nil }
        let tap = hypot(v.translation.width, v.translation.height) < 3
        editingTime = nil
        if tap {
            switch blockOp {
            case .move(let i, _, _), .resizeStart(let i), .resizeEnd(let i):
                selectedBlock = selectedBlock == i ? nil : i
            default:
                selectedBlock = nil
            }
            hint = nil
            return
        }
        guard let draft = draftBlocks else { return }
        selectedBlock = nil
        hint = nil
        commit(profile.with(workBlocks: FocusBlock.mergeOverlapping(draft)))
    }

    // MARK: Axis

    private func axisView(width w: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(stride(from: 0, through: 24, by: 3)), id: \.self) { h in
                Text("\(h)")
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .position(x: min(w - 6, max(6, x(h * 60, w))), y: axisHeight / 2)
            }
        }
        .frame(width: w, height: axisHeight)
    }

    // MARK: Selection & commit

    private func deleteSelection() {
        if let t = editingTime {
            guard profile.isAppOpened(windowStartingAt: t) else { return }
            clearSelection()
            commit(profile.with(openingTimes: profile.openingTimes.filter { $0 != t }))
        } else if let i = selectedBlock, profile.workBlocks.indices.contains(i) {
            var blocks = profile.workBlocks
            blocks.remove(at: i)
            selectedBlock = nil
            commit(profile.with(workBlocks: blocks))
        }
    }

    private func commit(_ p: RefreshProfile) {
        profile = p
        onCommit(p)
    }
}

// Report the actual interactive bounds, including each piece of a midnight-spanning window.
// Noninteractive space (even within the timeline) is outside the selection.
private struct TimelineInteractionAreas: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) { value += nextValue() }
}

private extension View {
    func timelineInteractionArea() -> some View {
        anchorPreference(key: TimelineInteractionAreas.self, value: .bounds) { [$0] }
    }
}

private struct TimelineBoundaryView: NSViewRepresentable {
    var areas: [CGRect]
    var dismiss: () -> Void

    func makeNSView(context: Context) -> TimelineSelectionBoundary { TimelineSelectionBoundary() }
    func updateNSView(_ view: TimelineSelectionBoundary, context: Context) {
        view.areas = areas
        view.dismiss = dismiss
    }
}

final class TimelineSelectionBoundary: NSView {
    fileprivate var areas: [CGRect] = []
    var dismiss: () -> Void = {}
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? MainNSWindow)?.timelineSelection = self
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let old = window as? MainNSWindow, old.timelineSelection === self { old.timelineSelection = nil }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissal(for location: NSPoint) -> (() -> Void)? {
        let point = convert(location, from: nil)
        return visibleRect.contains(point) && areas.contains { $0.contains(point) } ? nil : dismiss
    }
}
