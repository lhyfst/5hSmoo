using System.Globalization;
using System.Reflection;
using System.Text.Json;

namespace Smoo.Tray;

internal sealed class MainForm : Form
{
    private static readonly Color Ink = Color.FromArgb(28, 45, 72), Muted = Color.FromArgb(76, 93, 118),
        Blue = Color.FromArgb(29, 91, 203), Mist = Color.FromArgb(246, 248, 252), Amber = Color.FromArgb(145, 66, 15);
    private readonly Client cli;
    private readonly Func<string, bool> confirm;
    private readonly CancellationTokenSource stop = new();
    private readonly NotifyIcon tray = new();
    private readonly ContextMenuStrip menu = new();
    private readonly Icon brand;
    private readonly Bitmap logo;
    private readonly Font titleFont, sectionFont;
    private readonly Label quotaNote = Caption("正在读取本机状态…"), shortQuota = Caption("—"), weekQuota = Caption("—"),
        planName = Caption("正在读取本机计划…"), planNote = Caption("预览不会写入；保存前会再次确认。"),
        authNote = Caption("正在读取本机授权…"), schedulerNote = Caption("正在启动本机调度器…");
    private readonly Button refresh = ActionButton("刷新额度"), reload = ActionButton("重新载入"),
        defaults = ActionButton("填入默认排程"), preview = ActionButton("预览草稿"), save = ActionButton("保存预览", true),
        openingSwitch = ActionButton("自动开窗：状态未知"), continuationSwitch = ActionButton("自动续跑：状态未知");
    private readonly TextBox blocks = Editor("工作时段"), openings = Editor("计划开窗"), continueAt = Editor("续跑时刻"), windows = Editor("预计刷新时刻");
    private Task worker = Task.CompletedTask;
    private string profileName = "";
    private bool planBusy, quotaBusy, filling, dirty, openingEnabled, continuationEnabled;
    private int? revision;
    private (Draft draft, int revision)? reviewed;

    public MainForm(Client cli, Func<string, bool>? confirm = null, bool testing = false)
    {
        this.cli = cli;
        openingSwitch.Name = "OpeningSwitch"; continuationSwitch.Name = "ContinuationSwitch";
        this.confirm = confirm ?? (s => MessageBox.Show(this, s, "5hSmoo · 确认", MessageBoxButtons.YesNo,
            MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) == DialogResult.Yes);
        using (var resource = Assembly.GetExecutingAssembly().GetManifestResourceStream("Smoo.Brand.ico")!)
        using (var source = new Icon(resource, 48, 48)) brand = (Icon)source.Clone();
        logo = brand.ToBitmap();
        titleFont = new Font(Font.FontFamily, 19, FontStyle.Bold);
        sectionFont = new Font(Font.FontFamily, 12, FontStyle.Bold);
        Text = "5hSmoo · 额度与日程";
        AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi;
        BackColor = Mist; ForeColor = Ink; Icon = brand;
        StartPosition = FormStartPosition.CenterScreen;
        MinimumSize = new Size(576, 430); ClientSize = new Size(700, 720);
        var viewport = new Panel { Dock = DockStyle.Fill, AutoScroll = true };
        Controls.Add(viewport);
        var page = Grid(1); page.Padding = new Padding(18, 12, 18, 6); page.Dock = DockStyle.Top;
        viewport.Controls.Add(page);

        var header = Grid(3); header.ColumnStyles[0] = new ColumnStyle(SizeType.Absolute, 54);
        header.ColumnStyles[1] = new ColumnStyle(SizeType.Percent, 100); header.ColumnStyles[2] = new ColumnStyle(SizeType.AutoSize);
        header.Controls.Add(new PictureBox { Image = logo, SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(44, 44), AccessibleName = "5hSmoo 标志" }, 0, 0);
        var title = Caption("5hSmoo"); title.Font = titleFont; title.ForeColor = Ink; header.Controls.Add(title, 1, 0);
        var badge = Caption("WINDOWS 预览"); badge.ForeColor = Amber; badge.Anchor = AnchorStyles.Right; header.Controls.Add(badge, 2, 0);
        Row(page, header);
        Row(page, Caption("查看 Codex 额度，安排工作日。自动开窗与自动续跑默认关闭。"));

        var quotaCard = Card(page);
        Row(quotaCard, Heading("额度状态", refresh)); Row(quotaCard, quotaNote);
        var quotas = Grid(2);
        quotas.Controls.Add(Caption("短窗额度"), 0, 0); quotas.Controls.Add(Caption("周额度"), 1, 0);
        quotas.Controls.Add(shortQuota, 0, 1); quotas.Controls.Add(weekQuota, 1, 1);
        shortQuota.ForeColor = weekQuota.ForeColor = Ink;
        Row(quotaCard, quotas);

        var authCard = Card(page);
        var authTitle = Caption("自动执行"); authTitle.Font = sectionFont; authTitle.ForeColor = Ink; Row(authCard, authTitle);
        Row(authCard, Caption("开窗会发少量真实订阅请求；续跑沿用原对话权限，不跳过审批。"));
        var switches = Flow(); switches.Controls.AddRange([openingSwitch, continuationSwitch]); Row(authCard, switches);
        Row(authCard, authNote); Row(authCard, schedulerNote);

        var planCard = Card(page); Row(planCard, Heading("工作日程", reload)); Row(planCard, planName);
        var editGrid = Grid(3);
        editGrid.Controls.Add(Caption("工作时段（08:00-12:00）"), 0, 0);
        editGrid.Controls.Add(Caption("计划开窗（05:00）"), 1, 0);
        editGrid.Controls.Add(Caption("续跑时刻（可留空）"), 2, 0);
        editGrid.Controls.Add(blocks, 0, 1); editGrid.Controls.Add(openings, 1, 1); editGrid.Controls.Add(continueAt, 2, 1); Row(planCard, editGrid);
        Row(planCard, Caption("每行一项。续跑只选已有开窗时刻，未选的时刻按普通开窗处理。"));
        var actions = Flow(); actions.Controls.AddRange([defaults, preview, save]); Row(planCard, actions);
        Row(planCard, Caption("计划开窗 → 预计刷新（约 5 小时后，不代表已经开窗）"));
        windows.ReadOnly = true; windows.Height = 44; windows.BackColor = Mist; Row(planCard, windows);
        Row(planCard, planNote);
        var hide = ActionButton("隐藏到托盘");
        var footer = Flow(); footer.Controls.Add(hide); footer.Controls.Add(Caption("隐藏继续调度；关闭窗口或从托盘退出会结束本实例。")); Row(page, footer);
        menu.Items.Add("显示主窗口", null, (_, _) => RestoreWindow());
        menu.Items.Add("退出 5hSmoo", null, (_, _) => Close());
        tray.Text = "5hSmoo · 额度与日程"; tray.Icon = brand; tray.ContextMenuStrip = menu;
        tray.DoubleClick += (_, _) => RestoreWindow();
        hide.Click += (_, _) => Hide();
        blocks.TextChanged += Edited; openings.TextChanged += Edited; continueAt.TextChanged += Edited;
        openingSwitch.Click += async (_, _) => await Toggle(false);
        continuationSwitch.Click += async (_, _) => await Toggle(true);
        refresh.Click += async (_, _) => await RefreshQuota(false);
        reload.Click += async (_, _) => await LoadPlan();
        defaults.Click += (_, _) => FillDefault();
        preview.Click += async (_, _) => await PreviewPlan(); save.Click += async (_, _) => await SavePlan();
        UpdateButtons();
        if (!testing) {
            tray.Visible = true;
            Shown += async (_, _) => {
                var progress = new Progress<string>(s => { if (!stop.IsCancellationRequested) schedulerNote.Text = s; });
                worker = Task.Run(() => SchedulerWorker.Run(progress, stop.Token));
                await Task.WhenAll(LoadPlan(), RefreshQuota(true));
            };
        }
    }

    private static Label Caption(string text) => new() { Text = text, ForeColor = Muted, AutoSize = true,
        Anchor = AnchorStyles.Left, Margin = new Padding(3, 4, 3, 4), UseMnemonic = false };
    private static TextBox Editor(string label) => new() { Name = label, AccessibleName = label, Multiline = true, WordWrap = true,
        ScrollBars = ScrollBars.Vertical, Height = 90, MaxLength = 4096, Dock = DockStyle.Top, BorderStyle = BorderStyle.FixedSingle };
    private static Button ActionButton(string text, bool primary = false) => new() { Text = text, AutoSize = true,
        FlatStyle = FlatStyle.Flat, ForeColor = primary ? Color.White : Blue, BackColor = primary ? Blue : Color.White,
        Margin = new Padding(3, 3, 6, 3), Padding = new Padding(6, 2, 6, 2), Cursor = Cursors.Hand };
    private static FlowLayoutPanel Flow() => new() { Dock = DockStyle.Top, AutoSize = true, WrapContents = true,
        AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = Padding.Empty };
    private static TableLayoutPanel Grid(int columns)
    {
        var g = new TableLayoutPanel { Dock = DockStyle.Top, Margin = Padding.Empty, ColumnCount = columns,
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, GrowStyle = TableLayoutPanelGrowStyle.AddRows };
        for (int i = 0; i < columns; i++) g.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f / columns));
        return g;
    }
    private static void Row(TableLayoutPanel grid, Control c)
    {
        var index = grid.RowCount++; grid.RowStyles.Add(new RowStyle(SizeType.AutoSize)); grid.Controls.Add(c, 0, index);
    }
    private static TableLayoutPanel Card(TableLayoutPanel page)
    {
        var c = Grid(1); c.Padding = new Padding(10, 5, 10, 6); c.Margin = new Padding(0, 7, 0, 2);
        c.BackColor = Color.White; Row(page, c); return c;
    }
    private TableLayoutPanel Heading(string text, Button action)
    {
        var g = Grid(2); g.ColumnStyles[0] = new ColumnStyle(SizeType.Percent, 100);
        g.ColumnStyles[1] = new ColumnStyle(SizeType.AutoSize); var label = Caption(text); label.Font = sectionFont;
        label.ForeColor = Ink; g.Controls.Add(label, 0, 0); g.Controls.Add(action, 1, 0); return g;
    }
    private void RestoreWindow() { Show(); if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal; Activate(); }
    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason == CloseReason.UserClosing && dirty && !confirm("草稿尚未保存。确定退出 5hSmoo？")) e.Cancel = true;
        if (!e.Cancel) { tray.Visible = false; stop.Cancel(); }
        base.OnFormClosing(e);
    }
    protected override void Dispose(bool disposing)
    {
        if (disposing && !IsDisposed) {
            // Do not leave a child behind when Application.Run returns. The supervisor runs entirely off the UI thread.
            stop.Cancel(); worker.GetAwaiter().GetResult();
            tray.Dispose(); menu.Dispose(); stop.Dispose(); logo.Dispose(); brand.Dispose(); titleFont.Dispose(); sectionFont.Dispose();
        }
        base.Dispose(disposing);
    }

    private static string SafeError(Exception e) => e is UiError error ? error.Message :
        e is JsonException ? "CLI 返回了不兼容的数据。请使用同一版本的完整 Windows 包。" : "操作未成功。请检查同目录的 smoo.exe 后重试。";
    private static string QuotaLine(Quota? q)
    {
        if (q?.UsedPercent is not double used || !(used >= 0 && used <= 100)) return "暂无读数";
        string period = q.WindowMinutes switch { 300 => "5 小时窗", 10080 => "7 天窗", > 0 => $"{q.WindowMinutes} 分钟窗", _ => "时长未知" };
        string reset = q.ResetsAt?.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture) ?? "未知";
        return $"已用 {used:0.#}% · {period}\n重置：{reset}";
    }
    internal async Task RefreshQuota(bool offline)
    {
        if (quotaBusy) return;
        quotaBusy = true; refresh.Enabled = false; quotaNote.Text = offline ? "正在查看本机状态…" : "正在向 Codex 请求只读额度…";
        shortQuota.Text = weekQuota.Text = "—";
        try {
            var data = await cli.Status(offline, stop.Token); if (stop.IsCancellationRequested) return;
            bool readError = data.ReadError.ValueKind switch {
                JsonValueKind.Undefined or JsonValueKind.Null => false,
                JsonValueKind.String => !string.IsNullOrWhiteSpace(data.ReadError.GetString()), _ => true
            };
            string source = data.Source switch { "live" when !offline => "实时读数", "cached" => "本机缓存（非实时）", _ => "未取得实时读数" };
            quotaNote.Text = data.Reading == null ? (offline ? "尚无本机读数。点击「刷新额度」读取当前额度。" : "额度暂不可用，请确认 Codex 已安装且已登录。") : source;
            if (readError && data.Reading != null) quotaNote.Text += " · 本次读取失败";
            shortQuota.Text = QuotaLine(data.Reading?.Short); weekQuota.Text = QuotaLine(data.Reading?.Weekly);
        } catch (Exception e) when (!stop.IsCancellationRequested) { quotaNote.Text = SafeError(e); }
        catch (Exception) when (stop.IsCancellationRequested) { }
        finally { quotaBusy = false; if (!stop.IsCancellationRequested) refresh.Enabled = true; }
    }

    private void UpdateButtons()
    {
        bool ready = !planBusy && revision.HasValue;
        blocks.ReadOnly = openings.ReadOnly = continueAt.ReadOnly = planBusy; reload.Enabled = defaults.Enabled = !planBusy;
        preview.Enabled = openingSwitch.Enabled = continuationSwitch.Enabled = ready; save.Enabled = ready && reviewed.HasValue;
        openingSwitch.Text = !revision.HasValue ? "自动开窗：状态未知" : openingEnabled ? "关闭自动开窗" : "开启自动开窗";
        continuationSwitch.Text = !revision.HasValue ? "自动续跑：状态未知" : continuationEnabled ? "关闭自动续跑" : "开启自动续跑";
    }
    private void Edited(object? sender, EventArgs e)
    {
        if (filling) return;
        dirty = true; reviewed = null; windows.Text = "请预览新的草稿。";
        planNote.Text = revision.HasValue ? "草稿未保存；留空表示清除该项。请先预览。" : "请先重新载入当前计划。";
        UpdateButtons();
    }
    private void Fill(Draft d)
    {
        filling = true;
        try { blocks.Text = Draft.Lines(d.Blocks); openings.Text = Draft.Lines(d.Openings); continueAt.Text = Draft.Lines(d.ContinueAt); }
        finally { filling = false; }
    }
    internal void FillDefault()
    {
        Fill(Draft.Standard); Edited(null, EventArgs.Empty); planNote.Text = "默认排程已填入草稿，尚未保存。";
    }
    private static string DisplayWindows(Window[] planned, string[] marks) => planned.Length == 0 ? "无计划开窗。" :
        string.Join("     ·     ", planned.Select(w => $"{w.Start} → {(string.CompareOrdinal(w.Refresh, w.Start) < 0 ? "次日 " : "")}{w.Refresh}{(marks.Contains(w.Start) ? "（可续跑）" : "")}"));
    private void SetRevision(int rev)
    {
        revision = rev; planName.Text = $"{profileName}   ·   本机修订 {rev}";
    }
    private string PermissionSummary() => $"自动开窗：{(openingEnabled ? "已开启" : "已关闭")}　·　自动续跑：{(continuationEnabled ? "已开启" : "已关闭")}";
    private void Loaded(int rev, Profile? p, Window[] planned)
    {
        var draft = Draft.FromProfile(p); Fill(draft); reviewed = null; dirty = false;
        profileName = p == null ? "未设置方案" : string.Concat((p.Name ?? "当前方案").Where(c => !char.IsControl(c)).Take(40));
        SetRevision(rev); windows.Text = DisplayWindows(planned, p?.ContinueAt ?? []);
    }
    private async Task WithPlan(Func<Task> work, bool saving = false)
    {
        if (planBusy) return;
        planBusy = true; UpdateButtons();
        try { await work(); }
        catch (Exception e) when (!stop.IsCancellationRequested) {
            reviewed = null; planNote.Text = SafeError(e);
            if (saving || e is UiError { Conflict: true }) {
                revision = null;
                if (saving && e is not UiError { Conflict: true }) planNote.Text += " 操作结果未确认，请重新载入。";
                windows.Text = "预览已失效。";
            }
            if (!revision.HasValue) { authNote.Text = "当前授权状态未知，请重新载入。"; planName.Text = "待重新载入"; }
        } catch (Exception) when (stop.IsCancellationRequested) { }
        finally { planBusy = false; if (!stop.IsCancellationRequested) UpdateButtons(); }
    }
    internal Task LoadPlan() => WithPlan(async () => {
        if (dirty && !confirm("重新载入会用本机方案替换当前草稿。继续？")) return;
        revision = null; reviewed = null; planNote.Text = "正在读取计划…"; authNote.Text = "正在读取本机授权…"; UpdateButtons();
        var p = await cli.Show(stop.Token); if (stop.IsCancellationRequested) return;
        Loaded(p.Revision, p.Profiles.SingleOrDefault(row => row.Id == p.ActiveProfileID), p.Windows);
        openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled; authNote.Text = PermissionSummary();
        planNote.Text = "当前为本机计划；编辑后请先预览，再保存。";
    });
    internal Task Toggle(bool continuation) => WithPlan(async () => {
        if (revision is not int rev) return;
        bool enable = !(continuation ? continuationEnabled : openingEnabled);
        string feature = continuation ? "自动续跑" : "自动开窗";
        string action = continuation
            ? "当自动开窗也已开启，只在已标记的开窗时刻、确认额度恢复且对话因额度中断后，才向原对话发送「继续」。这是真实订阅请求，后续任务可能继续消耗额度。沿用原对话权限，不跳过审批。"
            : "在已保存的计划开窗时刻，条件满足时会向当前登录的 Codex 订阅发送少量真实请求，可能消耗额度。未单独授权续跑时，只执行普通开窗。";
        if (enable && !confirm($"开启{feature}？\n\n{action}\n\n仅对已保存的计划生效。关闭后不再新派发，已发送的请求无法撤回。")) return;
        authNote.Text = "正在更新本机授权…";
        var p = await cli.Authorize(continuation, enable, rev, stop.Token); if (stop.IsCancellationRequested) return;
        openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled; SetRevision(p.Revision);
        authNote.Text = PermissionSummary() + (enable ? "" : "。该项不再新派发。");
        reviewed = null;
        if (dirty) { windows.Text = "请预览新的草稿。"; planNote.Text = "授权已更新，草稿未保存，请重新预览。"; }
        else planNote.Text = "已更新授权；工作日程未改变。";
    }, saving: true);
    internal Task PreviewPlan() => WithPlan(async () => {
        if (revision is not int rev) return;
        reviewed = null; var draft = Draft.Parse(blocks.Text, openings.Text, continueAt.Text); planNote.Text = "正在预览，不写入…";
        var p = await cli.Edit(false, draft, rev, stop.Token); if (stop.IsCancellationRequested) return;
        // Always save the exact argument snapshot whose effects were just reviewed.
        reviewed = (draft, p.Revision); windows.Text = DisplayWindows(p.Windows, p.Profile.ContinueAt);
        planNote.Text = $"已预览修订 {p.Revision} 的草稿，尚未保存。";
    });
    internal Task SavePlan() => WithPlan(async () => {
        if (reviewed is not { } snapshot || revision != snapshot.revision) return;
        if (!confirm($"将此预览保存到本机（基于修订 {snapshot.revision}）？\n\n工作时段：{Human(snapshot.draft.Blocks)}\n计划开窗：{Human(snapshot.draft.Openings)}\n续跑时刻：{Human(snapshot.draft.ContinueAt)}\n\n不会改变授权开关；已开启的自动执行将按新计划运行。")) return;
        reviewed = null; planNote.Text = "正在保存已确认的预览…";
        var p = await cli.Edit(true, snapshot.draft, snapshot.revision, stop.Token); if (stop.IsCancellationRequested) return;
        Loaded(p.Revision, p.Profile, p.Windows); planNote.Text = "已保存到本机；授权开关未改变。";
    }, saving: true);
    private static string Human(string csv) => csv == "none" ? "无（清空）" : csv.Replace(",", "、");

    internal (bool canPreview, bool canSave, string blocks, string openings, string note, string quota, string shortText, string windows) State =>
        (preview.Enabled, save.Enabled, blocks.Text, openings.Text, planNote.Text, quotaNote.Text, shortQuota.Text, windows.Text);
    internal bool HasLayout => IsHandleCreated && blocks.Width > 120 && openings.Left > blocks.Left && continueAt.Left > openings.Left &&
        preview.Width > 0 && save.Left >= preview.Right && windows.Width > 240 && menu.Items.Count == 2;
}
