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
        revisionLabel = Caption("正在读取…"), overviewPlan = Caption("正在读取本机计划…"), planNote = Caption("正在读取本机计划…"),
        authNote = Caption("正在读取本机授权…"), loginNote = Caption("仅在此 Windows 用户登录后启动。"), schedulerNote = Caption("正在启动本机调度器…");
    private readonly Button refresh = ActionButton("刷新额度"), reload = ActionButton("重新载入"), reloadSettings = ActionButton("重新读取设置"),
        defaults = ActionButton("填入默认排程"), preview = ActionButton("预览草稿"), save = ActionButton("保存预览", true),
        recommend = ActionButton("按工作时段推荐"), undo = ActionButton("撤销推荐"),
        create = ActionButton("新建方案"), cancel = ActionButton("取消草稿"),
        powerSwitch = SettingButton("KeepAwakeSwitch", "接电时防止自动睡眠"), loginSwitch = SettingButton("LoginSwitch", "开机自动启动"),
        continuationSwitch = SettingButton("ContinuationSwitch", "开窗时可自动继续");
    internal readonly ToolStripMenuItem EnableItem = new("启用") { Name = "OpeningSwitch" };
    private readonly TabControl tabs = new() { Name = "SettingsTabs", AccessibleName = "设置导航", Dock = DockStyle.Fill };
    private readonly ScheduleTimeline timeline = new();
    private readonly TextBox blocks = Editor("工作时段"), openings = Editor("计划开窗"), continueAt = Editor("续跑时刻"), windows = Editor("预计刷新时刻");
    private readonly Func<LoginStartupState> readLogin;
    private readonly Func<bool, LoginStartupState> setLogin;
    private LoginStartupState? loginState;
    private Task worker = Task.CompletedTask;
    private readonly ComboBox profiles = new() { Name = "当前方案", AccessibleName = "当前方案", DisplayMember = nameof(Profile.Name),
        DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Top };
    private readonly TextBox planName = new() { Name = "方案名称", AccessibleName = "方案名称", Dock = DockStyle.Top };
    private Profile[] savedProfiles = [];
    private Profile? active;
    private bool planBusy, quotaBusy, filling, creating, dirty, validDraft, openingEnabled, continuationEnabled, keepAwake;
    private int? revision;
    private (Draft draft, bool dirty)? beforeRecommendation;
    private Window[] savedWindows = [];
    private (PlanEdit edit, string id, int revision)? reviewed;

    public MainForm(Client cli, Func<LoginStartupState> readLogin, Func<bool, LoginStartupState> setLogin, Func<string, bool>? confirm = null)
    {
        this.cli = cli; this.readLogin = readLogin; this.setLogin = setLogin;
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
        MinimumSize = new Size(580, 420); ClientSize = new Size(760, 680);
        Padding = new Padding(12, 6, 12, 6);
        Controls.Add(tabs);
        var overview = Page("概览"); var plan = Page("计划");

        var header = Grid(3); header.ColumnStyles[0] = new ColumnStyle(SizeType.Absolute, 54);
        header.ColumnStyles[1] = new ColumnStyle(SizeType.Percent, 100); header.ColumnStyles[2] = new ColumnStyle(SizeType.AutoSize);
        header.Controls.Add(new PictureBox { Image = logo, SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(44, 44), AccessibleName = "5hSmoo 标志" }, 0, 0);
        var title = Caption("5hSmoo"); title.Font = titleFont; title.ForeColor = Ink; header.Controls.Add(title, 1, 0);
        var badge = Caption("WINDOWS · 设置"); badge.ForeColor = Amber; badge.Anchor = AnchorStyles.Right; header.Controls.Add(badge, 2, 0);
        Controls.Add(header);

        var settings = Card(overview); Row(settings, Heading("本机设置", reloadSettings));
        Row(settings, powerSwitch); Row(settings, Caption("接电、已启用且有可执行计划时才防止自动睡眠；仍可关屏、合盖或手动睡眠。"));
        Row(settings, loginSwitch); Row(settings, loginNote);
        Row(settings, continuationSwitch); Row(settings, Caption("还需在托盘启用调度，并在计划中逐个标记「开窗＋继续」。"));
        Row(settings, authNote); Row(settings, schedulerNote);

        var quotaCard = Card(overview);
        Row(quotaCard, Heading("额度状态", refresh)); Row(quotaCard, quotaNote);
        var quotas = Grid(2);
        quotas.Controls.Add(Caption("短窗额度"), 0, 0); quotas.Controls.Add(Caption("周额度"), 1, 0);
        quotas.Controls.Add(shortQuota, 0, 1); quotas.Controls.Add(weekQuota, 1, 1);
        shortQuota.ForeColor = weekQuota.ForeColor = Ink;
        Row(quotaCard, quotas);

        Row(quotaCard, overviewPlan);

        var planCard = Card(plan);
        var chooser = Flow(); chooser.Controls.AddRange([create, reload, revisionLabel]);
        var actions = Flow(); actions.Controls.AddRange([preview, save, cancel]);
        Row(planCard, PlanRow("当前方案", profiles, chooser));
        Row(planCard, PlanRow("方案名称", planName, actions));
        Row(planCard, planNote);
        Row(planCard, timeline);
        var suggestions = Flow(); suggestions.Controls.AddRange([recommend, undo, defaults]); Row(planCard, suggestions);
        var editGrid = Grid(3);
        editGrid.Controls.Add(Caption("工作时段（08:00-12:00）"), 0, 0);
        editGrid.Controls.Add(Caption("计划开窗（05:00）"), 1, 0);
        editGrid.Controls.Add(Caption("续跑时刻（可留空）"), 2, 0);
        editGrid.Controls.Add(blocks, 0, 1); editGrid.Controls.Add(openings, 1, 1); editGrid.Controls.Add(continueAt, 2, 1); Row(planCard, editGrid);
        Row(planCard, Caption("计划开窗 → 预计刷新"));
        windows.ReadOnly = true; windows.Height = 44; windows.BackColor = Mist; Row(planCard, windows);
        var hide = ActionButton("隐藏到托盘");
        var footer = Flow(); footer.Dock = DockStyle.Bottom; footer.Controls.Add(hide);
        footer.Controls.Add(Caption("隐藏后继续调度；关闭窗口或从托盘退出会结束本实例。")); Controls.Add(footer);
        menu.Items.Add(EnableItem); menu.Items.Add("设置…", null, (_, _) => RestoreWindow());
        menu.Items.Add("退出 5hSmoo", null, (_, _) => { if (!Visible && dirty) RestoreWindow(); Close(); });
        tray.Text = "5hSmoo · 额度与日程"; tray.Icon = brand; tray.ContextMenuStrip = menu;
        tray.DoubleClick += (_, _) => RestoreWindow();
        hide.Click += (_, _) => Hide();
        create.Click += (_, _) => NewPlan(); cancel.Click += async (_, _) => await CancelDraft();
        profiles.SelectionChangeCommitted += async (_, _) => {
            if (profiles.SelectedItem is Profile p) await SwitchPlan(p);
        };
        planName.TextChanged += Edited; blocks.TextChanged += Edited; openings.TextChanged += Edited; continueAt.TextChanged += Edited;
        timeline.DraftChanged += draft => { Fill(draft); Edited(null, EventArgs.Empty); };
        EnableItem.Click += async (_, _) => { if (!Visible && !openingEnabled) RestoreWindow(); await Toggle(false); };
        continuationSwitch.Click += async (_, _) => await Toggle(true);
        powerSwitch.Click += async (_, _) => await TogglePower(); loginSwitch.Click += (_, _) => ToggleLogin();
        refresh.Click += async (_, _) => await RefreshQuota(false);
        reload.Click += async (_, _) => await LoadPlan(); reloadSettings.Click += async (_, _) => await LoadPlan();
        defaults.Click += (_, _) => FillDefault(); recommend.Click += async (_, _) => await Recommend(); undo.Click += (_, _) => UndoRecommendation();
        preview.Click += async (_, _) => await PreviewPlan(); save.Click += async (_, _) => await SavePlan();
        UpdateButtons();
    }

    // Only Program's production path calls this, once the UI message loop is running. Login need not show a form.
    internal async void StartDesktop()
    {
        tray.Visible = true;
        var progress = new Progress<string>(s => { if (!stop.IsCancellationRequested) schedulerNote.Text = s; });
        worker = Task.Run(() => SchedulerWorker.Run(progress, stop.Token));
        await Task.WhenAll(LoadPlan(), RefreshQuota(true));
    }

    private TableLayoutPanel Page(string title)
    {
        var tab = new TabPage(title) { AccessibleName = title, AutoScroll = true, BackColor = Mist };
        var page = Grid(1); page.Padding = new Padding(7, 1, 7, 4); tab.Controls.Add(page); tabs.TabPages.Add(tab);
        return page;
    }
    private static Button SettingButton(string id, string title)
    {
        var b = ActionButton(title); b.Name = id; b.AccessibleName = title; return b;
    }
    private static Label Caption(string text) => new() { Text = text, ForeColor = Muted, AutoSize = true,
        Anchor = AnchorStyles.Left, Margin = new Padding(3, 4, 3, 4), UseMnemonic = false };
    private static TextBox Editor(string label) => new() { Name = label, AccessibleName = label, Multiline = true, WordWrap = true,
        ScrollBars = ScrollBars.Vertical, Height = 90, MaxLength = 4096, Dock = DockStyle.Top, BorderStyle = BorderStyle.FixedSingle };
    private static Button ActionButton(string text, bool primary = false) => new() { Name = text, Text = text, AutoSize = true,
        FlatStyle = FlatStyle.Flat, UseVisualStyleBackColor = false, ForeColor = primary ? Color.White : Blue, BackColor = primary ? Blue : Color.White,
        Margin = new Padding(3, 3, 6, 3), Padding = new Padding(6, 2, 6, 2), Cursor = Cursors.Hand };
    private static TableLayoutPanel PlanRow(string label, Control field, FlowLayoutPanel buttons)
    {
        var row = Grid(3); row.ColumnStyles[0] = new ColumnStyle(SizeType.AutoSize);
        row.ColumnStyles[1] = new ColumnStyle(SizeType.Percent, 100); row.ColumnStyles[2] = new ColumnStyle(SizeType.AutoSize);
        buttons.WrapContents = false; buttons.Dock = DockStyle.None;
        row.Controls.Add(Caption(label), 0, 0); row.Controls.Add(field, 1, 0); row.Controls.Add(buttons, 2, 0);
        return row;
    }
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
        planName.ReadOnly = blocks.ReadOnly = openings.ReadOnly = continueAt.ReadOnly = !ready;
        reload.Enabled = reloadSettings.Enabled = !planBusy;
        create.Enabled = ready && !dirty; profiles.Enabled = create.Enabled && savedProfiles.Length > 1;
        cancel.Enabled = !planBusy && (dirty || reviewed.HasValue);
        defaults.Enabled = preview.Enabled = EnableItem.Enabled = continuationSwitch.Enabled = powerSwitch.Enabled = ready;
        timeline.Enabled = ready && validDraft; recommend.Enabled = timeline.Enabled && beforeRecommendation == null;
        undo.Enabled = ready && beforeRecommendation != null; save.Enabled = ready && reviewed.HasValue;
        save.BackColor = save.Enabled ? Blue : Mist; save.ForeColor = save.Enabled ? Color.White : Muted;
        save.FlatAppearance.BorderColor = save.Enabled ? Blue : Muted;
        EnableItem.Checked = revision.HasValue && openingEnabled;
        void StateText(Button button, bool? state) => button.Text = button.AccessibleName + "：" + (state switch { true => "已开启", false => "已关闭", null => "状态未知" });
        StateText(continuationSwitch, revision.HasValue ? continuationEnabled : null);
        StateText(powerSwitch, revision.HasValue ? keepAwake : null);
        StateText(loginSwitch, loginState is { CanChange: true } ? loginState.Registered : null);
        loginSwitch.Enabled = !planBusy && loginState is { CanChange: true };
    }
    private void Edited(object? sender, EventArgs e)
    {
        if (filling) return;
        if (sender == openings) {
            // A mark identifies one exact clock time. Moving/deleting a point never grants its replacement.
            var remaining = Draft.Items(openings.Text);
            var marks = Draft.Items(continueAt.Text);
            var retained = marks.Where(t => remaining.Contains(t, StringComparer.Ordinal)).ToArray();
            if (retained.Length != marks.Length) {
                filling = true; try { continueAt.Text = string.Join(Environment.NewLine, retained); } finally { filling = false; }
            }
        }
        try { timeline.SetDraft(CurrentDraft()); validDraft = true; } catch (UiError) { validDraft = false; }
        timeline.SetWindows([]);
        dirty = true; reviewed = null; beforeRecommendation = null; windows.Clear();
        planNote.Text = NameIssue() ?? (creating ? "新建草稿，保存后切换。" : "草稿未保存，请先预览。");
        UpdateButtons();
    }
    private string? NameIssue()
    {
        string name = planName.Text.Trim();
        if (name.Length == 0) return "方案名称不能为空。";
        if (name.StartsWith("--", StringComparison.Ordinal) || name.Any(char.IsControl)) return "方案名称不能以 -- 开头或含控制字符。";
        try {
            string key = name.Normalize();
            return savedProfiles.Any(p => (creating || p.Id != active?.Id) && p.Name.Trim().Normalize() == key)
                ? "方案名称已存在，请换个名称。" : null;
        } catch (ArgumentException) { return "方案名称含无效字符。"; }
    }
    private Draft CurrentDraft() => Draft.Parse(blocks.Text, openings.Text, continueAt.Text);
    private void Fill(Draft d, string? name = null)
    {
        filling = true;
        try {
            if (name != null) planName.Text = name;
            blocks.Text = Draft.Lines(d.Blocks); openings.Text = Draft.Lines(d.Openings); continueAt.Text = Draft.Lines(d.ContinueAt);
            timeline.SetDraft(d); validDraft = true;
        } finally { filling = false; }
    }
    private void NewPlan()
    {
        if (planBusy || dirty || !revision.HasValue) return;
        var names = savedProfiles.Select(p => p.Name.Trim()).ToHashSet(StringComparer.Ordinal);
        string name = "新方案";
        for (int i = 2; names.Contains(name); ++i) name = $"新方案 {i}";
        creating = true; Fill(Draft.FromProfile(null), name); Edited(null, EventArgs.Empty);
        planName.Focus(); planName.SelectAll();
    }
    internal Task CancelDraft()
    {
        if (planBusy) return Task.CompletedTask;
        // A conflicting or unconfirmed write invalidates the cache. Read back before discarding the draft.
        if (revision is not int rev) return LoadPlan(discardDraft: true);
        Loaded(rev, active, savedWindows); planNote.Text = "已取消草稿。"; UpdateButtons();
        return Task.CompletedTask;
    }
    internal void FillDefault()
    {
        Fill(Draft.Standard); Edited(null, EventArgs.Empty); planNote.Text = NameIssue() ?? "默认排程已填入草稿，尚未保存。";
    }
    internal Task Recommend() => WithPlan(async () => {
        if (revision is not int rev || beforeRecommendation.HasValue) return;
        var before = CurrentDraft(); bool wasDirty = dirty;
        if (before.Blocks == "none") throw new UiError("请先添加至少一段 30 分钟的工作时间，再按工作时段推荐。");
        planNote.Text = "正在按草稿的工作时段计算推荐…";
        var suggestions = await cli.Recommend(before.Blocks, rev, stop.Token); if (stop.IsCancellationRequested) return;
        // Do not import the stored profile's marks or discard a hand-marked opening in this draft.
        var marks = before.ContinueAt == "none" ? [] : before.ContinueAt.Split(',');
        var combined = suggestions.Union(marks, StringComparer.Ordinal).Order(StringComparer.Ordinal);
        var next = Draft.Parse(Draft.Lines(before.Blocks), string.Join(',', combined), Draft.Lines(before.ContinueAt));
        Fill(next); Edited(null, EventArgs.Empty); beforeRecommendation = (before, wasDirty);
        planNote.Text = NameIssue() ?? "工作时段推荐已填入草稿，保留手工续跑标记。";
    });
    internal void UndoRecommendation()
    {
        if (planBusy || beforeRecommendation is not { } before) return;
        Fill(before.draft); Edited(null, EventArgs.Empty);
        if (!before.dirty) {
            dirty = false; timeline.SetWindows(savedWindows); windows.Text = DisplayWindows(savedWindows, Draft.Items(continueAt.Text));
        }
        planNote.Text = NameIssue() ?? "已撤销推荐。"; UpdateButtons();
    }
    private static string DisplayWindows(Window[] planned, string[] marks) => planned.Length == 0 ? "无计划开窗。" :
        string.Join("     ·     ", planned.Select(w => $"{w.Start} → {(string.CompareOrdinal(w.Refresh, w.Start) < 0 ? "次日 " : "")}{w.Refresh}{(marks.Contains(w.Start) ? "（可续跑）" : "")}"));
    private void SetRevision(int rev)
    {
        revision = rev; revisionLabel.Text = $"本机修订 {rev}";
        var current = active == null ? "未设置方案" : string.Concat(active.Name.Where(c => !char.IsControl(c)).Take(40));
        overviewPlan.Text = $"{current}   ·   {revisionLabel.Text}";
    }
    private string PermissionSummary() => $"自动开窗：{(openingEnabled ? "已开启" : "已关闭")}　·　自动续跑：{(continuationEnabled ? "已开启" : "已关闭")}";
    private void Loaded(int rev, Profile? p, Window[] planned)
    {
        Fill(Draft.FromProfile(p), p?.Name ?? "我的方案"); savedWindows = planned; timeline.SetWindows(planned);
        reviewed = null; beforeRecommendation = null; dirty = creating = false; active = p;
        profiles.Items.Clear(); profiles.Items.AddRange(savedProfiles); profiles.SelectedItem = p;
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
                beforeRecommendation = null; timeline.SetWindows([]); windows.Text = "预览已失效。";
            }
            if (!revision.HasValue) { authNote.Text = planNote.Text; overviewPlan.Text = revisionLabel.Text = "待重新载入"; }
        } catch (Exception) when (stop.IsCancellationRequested) { }
        finally { planBusy = false; if (!stop.IsCancellationRequested) UpdateButtons(); }
    }
    private void ShowPlan(Plan p)
    {
        savedProfiles = p.Profiles;
        Loaded(p.Revision, p.Profiles.SingleOrDefault(row => row.Id == p.ActiveProfileID), p.Windows);
        openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled; keepAwake = p.KeepAwakeOnAC; authNote.Text = PermissionSummary();
        planNote.Text = active == null ? "请填写方案并预览。" : "当前为本机计划。";
    }
    internal Task LoadPlan(bool discardDraft = false) => WithPlan(async () => {
        ShowLogin(readLogin());
        if (dirty && !discardDraft && !confirm("重新载入会用本机方案替换当前草稿。继续？")) return;
        revision = null; reviewed = null; planNote.Text = "正在读取计划…"; authNote.Text = "正在读取本机授权…"; UpdateButtons();
        var p = await cli.Show(stop.Token); if (stop.IsCancellationRequested) return;
        ShowPlan(p);
    });
    internal Task SwitchPlan(Profile target) => WithPlan(async () => {
        profiles.SelectedItem = active;
        if (dirty || revision is not int rev || target.Id == active?.Id || !savedProfiles.Contains(target)) return;
        var draft = Draft.FromProfile(target);
        if (!confirm($"切换到「{target.Name}」？\n\n计划开窗：{Human(draft.Openings)}\n续跑时刻：{Human(draft.ContinueAt)}\n\n授权不变，已开启的自动执行将按此方案运行。")) return;
        var p = await cli.UseProfile(target.Id, rev, stop.Token); if (stop.IsCancellationRequested) return;
        ShowPlan(p);
    }, saving: true);
    internal void ToggleLogin()
    {
        if (planBusy || loginState is not { CanChange: true } shown) return;
        var current = readLogin();
        if (current.CanChange && current.Registered == shown.Registered) {
            // Explicit user action only: no reconciliation writes on launch, reload, or config changes.
            current = setLogin(!shown.Registered);
        }
        ShowLogin(current); UpdateButtons();
    }
    private void ShowLogin(LoginStartupState state)
    {
        loginState = state; loginNote.Text = "Windows 用户登录后启动托盘。" + state.Detail;
    }
    private void SettingsChanged(int rev, string note)
    {
        SetRevision(rev); reviewed = null;
        if (dirty) { timeline.SetWindows([]); windows.Text = "请预览新的草稿。"; planNote.Text = "本机设置已更新，草稿未保存，请重新预览。"; }
        else planNote.Text = note;
    }
    internal Task TogglePower() => WithPlan(async () => {
        if (revision is not int rev) return;
        var p = await cli.KeepAwake(!keepAwake, rev, stop.Token); if (stop.IsCancellationRequested) return;
        if (p.OpeningEnabled != openingEnabled || p.ContinuationEnabled != continuationEnabled) throw new JsonException();
        keepAwake = p.KeepAwakeOnAC; SettingsChanged(p.Revision, "已更新接电防睡眠；工作日程和发送授权未改变。");
    }, saving: true);
    internal Task Toggle(bool continuation) => WithPlan(async () => {
        if (revision is not int rev) return;
        bool enable = !(continuation ? continuationEnabled : openingEnabled);
        string feature = continuation ? "自动续跑" : "自动开窗";
        string action = continuation
            ? "当自动开窗也已开启，只在已标记的开窗时刻、确认额度恢复且对话因额度中断后，才向原对话发送「继续」。这是真实订阅请求，后续任务可能继续消耗额度。沿用原对话权限，不跳过审批。"
            : "在已保存的计划开窗时刻，条件满足时会向当前登录的 Codex 订阅发送少量真实请求，可能消耗额度。" +
              (continuationEnabled ? "你已单独授权续跑：已标记的开窗还可能向因额度中断的原对话发送「继续」。" : "未单独授权续跑，只执行普通开窗。");
        if (enable && !confirm($"开启{feature}？\n\n{action}\n\n仅对已保存的计划生效。关闭后不再新派发，已发送的请求无法撤回。")) return;
        authNote.Text = "正在更新本机授权…";
        var p = await cli.Authorize(continuation, enable, rev, stop.Token); if (stop.IsCancellationRequested) return;
        openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled;
        authNote.Text = PermissionSummary() + (enable ? "" : "。该项不再新派发。");
        SettingsChanged(p.Revision, "已更新授权；工作日程未改变。");
    }, saving: true);
    internal Task PreviewPlan() => WithPlan(async () => {
        if (revision is not int rev) return;
        reviewed = null;
        if (NameIssue() is string issue) throw new UiError(issue);
        var edit = new PlanEdit(CurrentDraft(), planName.Text.Trim(), creating); planNote.Text = "正在预览…";
        var p = await cli.Edit(false, edit, rev, stop.Token); if (stop.IsCancellationRequested) return;
        if (creating ? savedProfiles.Any(row => row.Id == p.Profile.Id) : active != null && p.Profile.Id != active.Id) throw new JsonException();
        // Always save the exact argument snapshot whose effects were just reviewed.
        reviewed = (edit, p.Profile.Id, p.Revision); timeline.SetWindows(p.Windows); windows.Text = DisplayWindows(p.Windows, p.Profile.ContinueAt);
        planNote.Text = $"已预览修订 {p.Revision} 的草稿，尚未保存。";
        if (p.Notes?.Any(n => n.Code == "spacing.tight") == true)
            planNote.Text += " 有开窗相隔不到五小时；如果前一窗仍有效，后一窗会跳过。";
    });
    internal Task SavePlan() => WithPlan(async () => {
        if (reviewed is not { } snapshot || revision != snapshot.revision) return;
        var draft = snapshot.edit.Draft;
        string action = snapshot.edit.Create || active == null ? "新建并切换到" : "更新方案";
        if (!confirm($"将此预览保存到本机（基于修订 {snapshot.revision}）？\n\n{action}「{snapshot.edit.Name}」\n工作时段：{Human(draft.Blocks)}\n计划开窗：{Human(draft.Openings)}\n续跑时刻：{Human(draft.ContinueAt)}\n\n不会改变授权开关；已开启的自动执行将按新计划运行。")) return;
        reviewed = null; planNote.Text = "正在保存…";
        var p = await cli.Edit(true, snapshot.edit, snapshot.revision, stop.Token); if (stop.IsCancellationRequested) return;
        if (p.Profile.Id != snapshot.id) throw new JsonException();
        savedProfiles = [.. savedProfiles.Where(row => row.Id != p.Profile.Id), p.Profile];
        Loaded(p.Revision, p.Profile, p.Windows); planNote.Text = "已保存到本机；授权开关未改变。";
    }, saving: true);
    private static string Human(string csv) => csv == "none" ? "无（清空）" : csv.Replace(",", "、");

    internal (bool canPreview, bool canSave, string blocks, string openings, string note, string quota, string shortText, string windows) State =>
        (preview.Enabled, save.Enabled, blocks.Text, openings.Text, planNote.Text, quotaNote.Text, shortQuota.Text, windows.Text);
    internal bool HasLayout => IsHandleCreated && blocks.Width > 120 && openings.Left > blocks.Left && continueAt.Left > openings.Left &&
        planName.Width > 120 && profiles.Width > 120 && preview.Width > 0 && save.Left >= preview.Right && cancel.Left >= save.Right &&
        windows.Width > 240 && timeline.Width > 240 &&
        menu.Items.Cast<ToolStripItem>().Select(i => i.Text).SequenceEqual(["启用", "设置…", "退出 5hSmoo"]);
}
