import QWSCodex
import QWSCore
import SwiftUI

/// One 5-hour window on today's timeline.
struct TimelineWindow: Equatable {
    var start: Date
    var end: Date
    /// Opened by this app (shown with a hollow dot at its start).
    var appOpened: Bool
    /// From the forecast, not observed (dashed).
    var estimated: Bool
}

extension StatusSnapshot {
    /// Today's windows: the app's confirmed opens, the running window, and the forecast — deduplicated.
    func todayWindows(calendar: Calendar) -> [TimelineWindow] {
        let length: TimeInterval = 300 * 60
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = dayStart.addingTimeInterval(86_400)
        var out: [TimelineWindow] = []
        func add(_ w: TimelineWindow) {
            guard w.end > dayStart, w.start < dayEnd else { return }
            if out.contains(where: { abs($0.end.timeIntervalSince(w.end)) < 180 }) { return }
            out.append(w)
        }
        let confirmed = recentAnchors.filter { $0.status == .confirmed }
        if window.phase == .active, let resets = window.resetsAt {
            let mine = confirmed.contains { $0.resetsAt.map { abs($0.timeIntervalSince(resets)) < 180 } ?? false }
            add(TimelineWindow(start: resets.addingTimeInterval(-length), end: resets, appOpened: mine, estimated: false))
        }
        for a in confirmed {
            add(TimelineWindow(start: a.startedAt, end: a.resetsAt ?? a.startedAt.addingTimeInterval(length), appOpened: true, estimated: false))
        }
        for e in forecast where e.kind == .appAnchor || e.kind == .userAnchor {
            add(TimelineWindow(start: e.time, end: e.time.addingTimeInterval(length), appOpened: e.kind == .appAnchor, estimated: true))
        }
        return out.sorted { $0.start < $1.start }
    }
}

/// Today at a glance: 5-hour windows (orange) over work time (blue), with "now".
/// Same visual language as the plan editor.
struct TodayTimeline: View {
    var blocks: [BlockOccurrence]
    var windows: [TimelineWindow]
    var now: Date
    var calendar: Calendar
    var compact = false
    var showWork = true

    private var dayStart: Date { calendar.startOfDay(for: now) }
    private var gutter: CGFloat { compact ? 0 : (L10n.current == .en ? 58 : 34) }
    private var windowLane: CGFloat { compact ? 14 : 20 }
    private var workLane: CGFloat { compact ? 12 : 18 }
    private let gap: CGFloat = 3

    private func x(_ d: Date, _ w: CGFloat) -> CGFloat {
        CGFloat(min(max(d.timeIntervalSince(dayStart) / 86_400, 0), 1)) * w
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                if !compact {
                    VStack(alignment: .leading, spacing: gap) {
                        Text(tr("窗口", "Window")).frame(height: windowLane)
                        if showWork { Text(tr("工作", "Work")).frame(height: workLane) }
                    }
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: gutter, alignment: .leading)
                }
                Canvas { ctx, size in draw(&ctx, size) }
                    .frame(height: windowLane + (showWork ? gap + workLane : 0))
            }
            HStack(spacing: 0) {
                if !compact { Color.clear.frame(width: gutter, height: 1) }
                HStack {
                    ForEach([0, 6, 12, 18, 24], id: \.self) { h in
                        Text("\(h)").font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                        if h < 24 { Spacer() }
                    }
                }
            }
            if !compact {
                HStack(spacing: 12) {
                    LegendItem(color: Palette.windowStroke, text: tr("5 小时窗口（虚框为预计）", "5-hour window (dashed = estimate)"))
                    LegendItem(color: Palette.refreshSolid, text: tr("App 开窗", "App opened"), shape: .dot)
                    if showWork { LegendItem(color: Palette.workStroke, text: tr("工作时间", "Work time")) }
                }
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .padding(.leading, gutter)
            }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width
        let wy: CGFloat = 0, ky = windowLane + gap
        // Tracks.
        ctx.fill(Path(roundedRect: CGRect(x: 0, y: wy, width: w, height: windowLane), cornerRadius: 4), with: .color(Palette.track))
        if showWork {
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: ky, width: w, height: workLane), cornerRadius: 4), with: .color(Palette.track))
            // Work blocks.
            for b in blocks {
                let x0 = x(b.start, w), x1 = x(b.end, w)
                let r = CGRect(x: x0, y: ky + 1, width: max(1, x1 - x0), height: workLane - 2)
                ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(Palette.workFill))
                ctx.stroke(Path(roundedRect: r, cornerRadius: 4), with: .color(Palette.workStroke), lineWidth: 1)
            }
        }
        // Windows.
        for win in windows {
            let x0 = x(win.start, w) + 1, x1 = x(win.end, w) - 1
            guard x1 > x0 else { continue }
            let r = CGRect(x: x0, y: wy + 2, width: x1 - x0, height: windowLane - 4)
            let path = Path(roundedRect: r, cornerRadius: 3)
            ctx.fill(path, with: .color(win.estimated ? Palette.windowFill.opacity(0.45) : Palette.windowFill))
            ctx.stroke(path, with: .color(Palette.windowStroke),
                       style: StrokeStyle(lineWidth: 1, dash: win.estimated ? [3, 2] : []))
            if win.appOpened, win.start >= dayStart {
                let cx = x(win.start, w), cy = wy + windowLane / 2, d: CGFloat = compact ? 6 : 8
                let dot = Path(ellipseIn: CGRect(x: cx - d / 2, y: cy - d / 2, width: d, height: d))
                ctx.fill(dot, with: .color(Color(nsColor: .controlBackgroundColor)))
                ctx.stroke(dot, with: .color(Palette.refreshSolid), lineWidth: 1.6)
            }
        }
        // Now.
        let nx = x(now, w)
        var line = Path()
        line.move(to: CGPoint(x: nx, y: 0))
        line.addLine(to: CGPoint(x: nx, y: size.height))
        ctx.stroke(line, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
    }
}
