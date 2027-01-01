using System.Globalization;

namespace Smoo.Tray;

// The chart edits only the three text fields of a Draft. Window endpoints come from the
// CLI's revision-checked plan, never from a second implementation of scheduling rules.
internal class ScheduleTimeline : Control
{
    private const int Day = 1440, Step = 30;
    private static readonly Color Orange = Color.FromArgb(166, 73, 13), Purple = Color.FromArgb(105, 56, 153),
        Blue = Color.FromArgb(34, 97, 167), Track = Color.FromArgb(241, 244, 249), Ink = Color.FromArgb(31, 45, 65);
    private readonly record struct Period(int Start, int End);
    private enum Gesture { None, AddPoint, MovePoint, AddWork, MoveWork, StartWork, EndWork }

    private readonly Label status = new() { Name = "TimelineStatus", AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft, UseMnemonic = false },
        keys = new() { Text = "键盘：↑↓ 切行，←→ 半小时，PgUp/PgDn 逐项，Insert 添加，Shift＋←→ 移动，Delete 删除。", AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft };
    private readonly Button open = ButtonFor("TimelineOpenOnly", "开窗"), mark = ButtonFor("TimelineContinue", "开窗＋继续"),
        remove = ButtonFor("TimelineDelete", "删除开窗");
    private Draft draft = new("none", "none", "none");
    private int[] points = [];
    private HashSet<int> marks = [];
    private Period[] work = [], windows = [];
    private bool workLane, dragging, everyOpening;

    // Every-opening scope is a display overlay, never a mutation of the stored marks.
    public void SetEveryOpening(bool value)
    {
        if (everyOpening == value) return;
        everyOpening = value; hint = null; UpdateEditor();
    }
    private bool Marked(int t) => everyOpening || marks.Contains(t);
    private int cursorMinute, anchorX;
    private int? selectedPoint;
    private Period? selectedWork;
    private Gesture gesture;
    private int pointerX;
    private string? hint;

    public event Action<Draft>? DraftChanged;

    public ScheduleTimeline()
    {
        Name = "ScheduleTimeline"; Text = AccessibleName = "24 小时排程时间轴";
        AccessibleRole = AccessibleRole.Grouping;
        AccessibleDescription = "左右移动半小时，上下切换开窗和工作行，PageUp/PageDown 选择前后项目，Insert 新增，Shift 加左右移动选中项，Delete 删除。Tab 进入开窗动作；也可用时间文本框精确编辑。";
        SetStyle(ControlStyles.Selectable | ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        TabStop = true; Dock = DockStyle.Top; BackColor = Color.White; ForeColor = Ink;
        Controls.AddRange([status, keys, open, mark, remove]); Size = new Size(560, 183);
        open.Click += (_, _) => SetMark(false); mark.Click += (_, _) => SetMark(true);
        remove.Click += (_, _) => { DeleteSelection(); Focus(); };
        UpdateEditor();
    }

    private static Button ButtonFor(string name, string text) => new() { Name = name, Text = text,
        AccessibleName = text, UseVisualStyleBackColor = true, Visible = false };
    private int S(int n) => LogicalToDeviceUnits(n);
    private int LeftX => S(44);
    private int WidthX => Math.Max(1, ClientSize.Width - LeftX - S(12));
    private int X(int minute) => LeftX + (int)Math.Round(minute * WidthX / (double)Day);
    private int Raw(int x) => (int)Math.Round(Math.Clamp((x - LeftX) / (double)WidthX, 0, 1) * Day);
    private static int Snap(double m) => (int)Math.Round(m / Step, MidpointRounding.AwayFromZero) * Step;
    private int At(int x) => Snap(Raw(x));
    private int Shift(int x) => Snap((x - anchorX) * (double)Day / WidthX);
    private static int Wrap(int m) => (m % Day + Day) % Day;
    private static string Clock(int m) => FormattableString.Invariant($"{m / 60:00}:{m % 60:00}");
    private static int Minute(string hhmm) => hhmm == "24:00" ? Day : (int)TimeOnly.ParseExact(hhmm, "HH:mm", CultureInfo.InvariantCulture).ToTimeSpan().TotalMinutes;
    private static string[] Items(string list) => list == "none" ? [] : list.Split(',');
    private static string BlockText(Period b) => $"{Clock(b.Start)}-{Clock(b.End)}";

    // SetDraft takes the validated result of Draft.Parse / FromProfile (never partially typed text).
    public void SetDraft(Draft d)
    {
        if (d == draft) return;
        EndGesture(); draft = d;
        points = Items(d.Openings).Select(Minute).Order().ToArray(); marks = Items(d.ContinueAt).Select(Minute).ToHashSet();
        work = Items(d.Blocks).Select(b => new Period(Minute(b[..5]), Minute(b[6..]))).OrderBy(b => b.Start).ToArray();
        if (selectedPoint is int p && !points.Contains(p)) selectedPoint = null;
        if (selectedWork is Period b && !work.Contains(b)) selectedWork = null;
        windows = []; hint = null; UpdateEditor();
    }

    public void SetWindows(Window[] planned)
    {
        windows = planned.Select(w => new Period(Minute(w.Start), Minute(w.Refresh))).Where(w => points.Contains(w.Start)).ToArray();
        UpdateEditor();
    }

    protected override void OnLayout(LayoutEventArgs levent)
    {
        base.OnLayout(levent);
        if (status == null) return;
        status.SetBounds(0, S(121), ClientSize.Width, S(26)); keys.SetBounds(0, S(150), ClientSize.Width, S(28));
        open.SetBounds(0, S(150), S(65), S(28)); mark.SetBounds(S(69), S(150), S(100), S(28));
        remove.SetBounds(workLane ? 0 : S(173), S(150), S(110), S(28));
    }

    private void UpdateEditor()
    {
        bool point = selectedPoint.HasValue;
        open.Visible = mark.Visible = point; remove.Visible = point || selectedWork.HasValue;
        keys.Visible = !point && !selectedWork.HasValue;
        remove.Text = remove.AccessibleName = workLane ? "删除工作时段" : "删除开窗";
        bool marked = selectedPoint is int t && Marked(t);
        open.Enabled = point && !everyOpening && marked; mark.Enabled = point && !everyOpening && !marked;
        string info;
        if (selectedPoint is int p) {
            info = $"{Clock(p)} · {(marked ? "开窗＋继续" : "仅开窗")}";
            var w = windows.FirstOrDefault(w => w.Start == p);
            if (w.Start != w.End) info += $"　→　{(w.End < w.Start ? "次日 " : "")}{Clock(w.End)} 预计刷新";
        } else if (selectedWork is Period b) info = $"工作时段 {BlockText(b)} · 拖中间移动，拖边缘调整。";
        else info = "点开窗行空白添加，点标签选动作；在工作行拖出时段。";
        status.Text = hint == null ? info : hint + "　" + info;
        PerformLayout(); Invalidate();
    }

    private void Select(int? p, Period? b, bool inWork, int m)
    {
        selectedPoint = p; selectedWork = b; workLane = inWork; cursorMinute = m; hint = null; UpdateEditor();
    }

    // Reuse Draft.Parse's constraints and error explanations. Never emit a partial or invalid edit.
    private bool Commit(IEnumerable<int>? starts = null, IEnumerable<int>? continued = null, IEnumerable<Period>? blocks = null)
    {
        Draft next;
        try {
            next = Draft.Parse(blocks == null ? Draft.Lines(draft.Blocks) : string.Join(',', blocks.OrderBy(b => b.Start).Select(BlockText)),
                starts == null ? Draft.Lines(draft.Openings) : string.Join(',', starts.Order().Select(Clock)),
                continued == null ? Draft.Lines(draft.ContinueAt) : string.Join(',', continued.Order().Select(Clock)));
        } catch (UiError e) { hint = e.Message; UpdateEditor(); return false; }
        if (next != draft) { SetDraft(next); DraftChanged?.Invoke(next); }
        return true;
    }

    private void SetMark(bool enabled)
    {
        if (selectedPoint is not int t || !points.Contains(t)) return;
        var next = new HashSet<int>(marks);
        if (enabled ? next.Add(t) : next.Remove(t)) Commit(continued: next);
    }

    private void PlacePoint(int? original, int destination)
    {
        destination = Wrap(destination);
        if (original == destination || original == null && points.Contains(destination)) { Select(destination, null, false, destination); return; }
        bool lostMark = original is int t && marks.Contains(t);
        // A moved / removed point loses its own mark. No destination (including a close neighbour) inherits it.
        if (!Commit(points.Where(p => p != original).Append(destination), marks.Where(p => p != original))) return;
        Select(destination, null, false, destination);
        if (lostMark) { hint = everyOpening ? "已取消原时刻的标记，仍按每次开窗续跑。" : "已取消原时刻的继续标记；新时刻仅开窗。"; UpdateEditor(); }
    }

    private void PlaceWork(Period? original, Period b)
    {
        if (Commit(blocks: work.Where(w => w != original).Append(b))) Select(null, b, true, b.Start);
    }
    private void DeleteSelection()
    {
        if (selectedPoint is int t) Commit(points.Where(p => p != t), marks.Where(p => p != t));
        else if (selectedWork is Period b) Commit(blocks: work.Where(w => w != b));
    }

    // Badges use distinct centers; their leader and small dot always touch the true opening minute.
    // On a densely populated or narrow chart keep every dot and the selected label; PgUp/PgDn
    // and the time fields still distinguish minute-precise neighbours sharing a physical pixel.
    private IEnumerable<(int Time, Rectangle Bounds)> Badges()
    {
        int width = Math.Min(S(60), WidthX), gap = S(2), left = LeftX;
        bool dense = points.Length * (width + gap) > WidthX;
        for (int i = 0; i < points.Length; i++) {
            int t = points[i]; if (dense && selectedPoint != t) continue;
            int max = LeftX + WidthX - width - (dense ? 0 : (points.Length - i - 1) * (width + gap));
            int x = Math.Clamp(X(t) - width / 2, left, max);
            yield return (t, new Rectangle(x, S(3), width, S(23)));
            left = x + width + gap;
        }
    }
    private int? PointHit(Point at)
    {
        foreach (var (t, rect) in Badges()) if (rect.Contains(at)) return t;
        return points.Where(t => Math.Abs(X(t) - at.X) <= S(6)).OrderBy(t => Math.Abs(X(t) - at.X)).Cast<int?>().FirstOrDefault();
    }
    private bool WorkHit(int px, out Period block, out Gesture op)
    {
        // At a shared edge, either touching block's handle is reachable from its own side.
        block = work.FirstOrDefault(b => X(b.Start) <= px && px < X(b.End));
        if (block == default) block = work.FirstOrDefault(b => Math.Min(Math.Abs(X(b.Start) - px), Math.Abs(X(b.End) - px)) <= S(5));
        if (block == default) { op = Gesture.AddWork; return false; }
        int ds = Math.Abs(X(block.Start) - px), de = Math.Abs(X(block.End) - px);
        op = Math.Min(ds, de) > S(5) ? Gesture.MoveWork : ds <= de ? Gesture.StartWork : Gesture.EndWork;
        return true;
    }
    private static bool Covers(Period w, int m) => w.Start > w.End ? m >= w.Start || m < w.End : w.Start <= m && m < w.End;
    private static IEnumerable<Period> Segments(Period w) => w.Start > w.End ? [new(w.Start, Day), new(0, w.End)] : [w];

    private Period ProposedWork(int px)
    {
        int m = At(px), a = At(anchorX);
        if (gesture == Gesture.AddWork) {
            int s = Math.Min(a, m), e = Math.Max(a, m);
            return s == e ? new(Math.Min(s, Day - Step), Math.Min(Day, s + Step)) : new(s, e);
        }
        var b = selectedWork!.Value;
        // Minute-precise text entries (including short blocks) stay representable on the chart.
        int length = b.End - b.Start, minLength = Math.Min(Step, length);
        if (gesture == Gesture.StartWork) return b with { Start = Math.Clamp(m, 0, b.End - minLength) };
        if (gesture == Gesture.EndWork) return b with { End = Math.Clamp(m, b.Start + minLength, Day) };
        int start = Math.Clamp(b.Start + Shift(px), 0, Day - length); return new(start, start + length);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left || e.X < LeftX || e.X > LeftX + WidthX) return;
        Focus(); int m = Raw(e.X); anchorX = pointerX = e.X; dragging = false;
        if (e.Y < S(42)) {
            var hit = PointHit(e.Location); Select(hit, null, false, hit ?? Wrap(At(e.X)));
            gesture = hit.HasValue ? Gesture.MovePoint : Gesture.AddPoint;
        } else if (e.Y >= S(44) && e.Y < S(68)) {
            var hit = windows.Where(w => Covers(w, m)).OrderByDescending(w => selectedPoint == w.Start).Select(w => (int?)w.Start).FirstOrDefault();
            Select(hit, null, false, hit ?? Wrap(At(e.X))); return;
        } else if (e.Y >= S(72) && e.Y < S(100)) {
            bool hit = WorkHit(e.X, out var b, out var op); Select(null, hit ? b : null, true, hit ? b.Start : At(e.X)); gesture = op;
        } else return;
        Capture = true;
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (gesture != Gesture.None) { pointerX = e.X; dragging |= Math.Abs(e.X - anchorX) >= S(4); Invalidate(); return; }
        bool overWork = e.Y >= S(72) && e.Y < S(100) && WorkHit(e.X, out _, out var op) && op is Gesture.StartWork or Gesture.EndWork;
        Cursor = overWork ? Cursors.SizeWE : Cursors.Default;
    }
    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left || gesture == Gesture.None) return;
        var op = gesture; bool moved = dragging || Math.Abs(e.X - anchorX) >= S(4);
        Period? value = moved && op is Gesture.AddWork or Gesture.MoveWork or Gesture.StartWork or Gesture.EndWork ? ProposedWork(e.X) : null;
        EndGesture();
        if (op == Gesture.AddPoint && !moved) PlacePoint(null, At(anchorX));
        else if (op == Gesture.MovePoint && moved && selectedPoint is int p) PlacePoint(p, p + Shift(e.X));
        else if (value is Period b) PlaceWork(op == Gesture.AddWork ? null : selectedWork, b);
    }
    private void EndGesture() { gesture = Gesture.None; dragging = false; if (Capture) Capture = false; Invalidate(); }
    protected override void OnMouseCaptureChanged(EventArgs e) { base.OnMouseCaptureChanged(e); if (!Capture) { gesture = Gesture.None; dragging = false; Invalidate(); } }

    protected override bool IsInputKey(Keys keyData) => (keyData & Keys.KeyCode) is Keys.Left or Keys.Right or Keys.Up or Keys.Down or
        Keys.Enter or Keys.PageUp or Keys.PageDown or Keys.Escape or Keys.Home or Keys.End or Keys.Insert or Keys.Delete || base.IsInputKey(keyData);
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        int dx = e.KeyCode == Keys.Left ? -Step : Step;
        if (e.KeyCode == Keys.Escape) { EndGesture(); Select(null, null, workLane, cursorMinute); }
        else if (gesture != Gesture.None) return;
        else if (e.KeyCode == Keys.Delete) DeleteSelection();
        else if (e.Shift && e.KeyCode is Keys.Left or Keys.Right) {
            if (selectedPoint is int t) PlacePoint(t, t + dx);
            else if (selectedWork is Period b) {
                int d = Math.Clamp(dx, -b.Start, Day - b.End); PlaceWork(b, new(b.Start + d, b.End + d));
            }
        } else if (e.KeyCode is Keys.Enter or Keys.Insert or Keys.Space) {
            if (workLane && selectedWork == null) { int s = Math.Min(cursorMinute, Day - Step); PlaceWork(null, new(s, s + Step)); }
            else if (!workLane && selectedPoint == null) PlacePoint(null, cursorMinute);
            else if (!workLane && e.KeyCode == Keys.Enter) (open.Enabled ? open : mark).Focus();
        } else if (e.KeyCode is Keys.Up or Keys.Down or Keys.Home or Keys.End or Keys.Left or Keys.Right or Keys.PageUp or Keys.PageDown) {
            bool wk = e.KeyCode == Keys.Down || (e.KeyCode != Keys.Up && workLane);
            var times = wk ? work.Select(b => b.Start).ToArray() : points;
            int m = e.KeyCode switch {
                Keys.Home => 0, Keys.End => Day - Step, Keys.Left or Keys.Right => Math.Clamp(cursorMinute + dx, 0, Day - Step),
                Keys.PageDown when times.Length > 0 => times.FirstOrDefault(t => t > cursorMinute, times[0]),
                Keys.PageUp when times.Length > 0 => times.LastOrDefault(t => t < cursorMinute, times[^1]), _ => cursorMinute };
            var b = wk ? work.Where(b => Covers(b, m)).Cast<Period?>().FirstOrDefault() : null;
            Select(!wk && points.Contains(m) ? m : null, b, wk, m);
            if (selectedPoint == null && selectedWork == null) { hint = $"{(wk ? "工作" : "开窗")} {Clock(m)} · Insert 新增。"; UpdateEditor(); }
        } else return;
        e.Handled = e.SuppressKeyPress = true;
    }
    protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Invalidate(); }
    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); Invalidate(); }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e); var g = e.Graphics;
        Rectangle Lane(int y, int h) => new(LeftX, S(y), WidthX, S(h));
        void Fill(Color c, Rectangle rect) { using var brush = new SolidBrush(c); g.FillRectangle(brush, rect); }
        void Line(Color c, int x0, int y0, int x1, int y1) { using var pen = new Pen(c); g.DrawLine(pen, x0, y0, x1, y1); }
        void TextIn(string s, Rectangle rect, Color c) => TextRenderer.DrawText(g, s, Font, rect, c,
            TextFormatFlags.NoPadding | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine);
        void Label(string text, int y, int h) => TextIn(text, new(0, S(y), LeftX - S(3), S(h)), Ink);
        void Bar(Period b, int y, int h, Color fill, Color edge, bool selected = false) {
            int x = X(b.Start), w = X(b.End) - x; if (w <= 0) return;
            var r = new Rectangle(x, S(y), w, S(h)); Fill(fill, r);
            using var pen = new Pen(selected ? Ink : edge, selected ? S(2) : 1); g.DrawRectangle(pen, r.X, r.Y, Math.Max(0, r.Width - 1), r.Height);
        }
        Label("开窗", 0, 40); Label("窗口", 44, 24); Label("工作", 72, 28);
        Fill(Track, Lane(27, 14)); Fill(Track, Lane(44, 24)); Fill(Track, Lane(72, 28));
        for (int h = 0; h <= 24; h += 3) {
            int x = X(h * 60); Line(Color.LightGray, x, S(29), x, S(101));
            TextIn(h.ToString(CultureInfo.InvariantCulture), new(x - S(12), S(101), S(24), S(19)), Ink);
        }
        foreach (var w in windows.OrderBy(w => w.Start == selectedPoint))
            foreach (var part in Segments(w)) Bar(part, 48, 15, Color.FromArgb(130, 251, 201, 139), Orange, w.Start == selectedPoint);
        if (windows.Length == 0) TextIn(points.Length == 0 ? "无计划窗口" : "预览草稿后显示预计窗口", Lane(44, 24), Ink);
        foreach (var b in work) {
            Bar(b, 75, 22, Color.FromArgb(205, 227, 249), Blue, selectedWork == b);
            if (X(b.End) - X(b.Start) >= S(94)) TextIn(BlockText(b), new(X(b.Start), S(75), X(b.End) - X(b.Start), S(22)), Ink);
        }
        foreach (var (t, rect) in Badges()) {
            bool marked = Marked(t); var color = marked ? Purple : Orange;
            Line(color, rect.Left + rect.Width / 2, rect.Bottom - 1, X(t), S(34)); Fill(color, rect);
            TextIn(Clock(t) + (marked ? "+" : ""), rect, Color.White);
            if (selectedPoint == t) { using var pen = new Pen(Ink, S(2)); g.DrawRectangle(pen, rect); }
        }
        foreach (int t in points) {
            var color = Marked(t) ? Purple : Orange; Fill(color, new(X(t) - S(2), S(30), S(5), S(9)));
        }
        if (dragging && gesture == Gesture.MovePoint && selectedPoint is int p) {
            int t = Wrap(p + Shift(pointerX)), x = X(t); Line(Orange, x, 0, x, S(44));
            var r = new Rectangle(Math.Clamp(x - S(27), LeftX, Math.Max(LeftX, LeftX + WidthX - S(54))), S(4), S(54), S(22));
            Fill(Orange, r); TextIn(Clock(t), r, Color.White);
        } else if (dragging && gesture is Gesture.AddWork or Gesture.StartWork or Gesture.EndWork or Gesture.MoveWork)
            Bar(ProposedWork(pointerX), 74, 24, Color.FromArgb(150, 115, 176, 237), Blue, true);
        if (Focused) {
            int y = workLane ? 72 : 27, h = workLane ? 28 : 14;
            ControlPaint.DrawFocusRectangle(g, Lane(y, h)); Line(Ink, X(cursorMinute), S(y), X(cursorMinute), S(y + h));
        }
    }
}
