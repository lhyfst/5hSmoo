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
    private readonly Func<DialogResult> leaveDraft;
    private readonly RadioButton automatic = Choice("自动开窗"), scheduled = Choice("定时开窗"),
        delay = Choice("自动延迟"), skip = Choice("跳过"), marked = Choice("指定标记点"), every = Choice("每次开窗"),
        allDay = Choice("全天"), restricted = Choice("指定时段");
    private readonly TextBox startTime = Clock("续跑开始", "22:00"), endTime = Clock("续跑结束", "06:00");
    private readonly TableLayoutPanel automaticCard = Grid(1), scheduledCard = Grid(1);
    private readonly FlowLayoutPanel hours = Flow(), range = Flow(), actions = Flow();
    private readonly Label scopeNote = Caption(""), statusLabel = Caption(""), markLabel = Caption("续跑时刻（可留空）");
    private readonly Button revoke = ActionButton("立即撤销续跑");
    private readonly ToolStripMenuItem modeItem = new("正在读取…") { Enabled = false };
    private Opening savedOpening = Opening.Legacy;
    private Profile? editing;
    private bool suggested, draftContinue, closing, leaving;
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
        defaults = ActionButton("填入默认排程"), preview = ActionButton("预览草稿"), save = ActionButton("保存", true),
        recommend = ActionButton("按工作时段推荐"), undo = ActionButton("撤销推荐"),
        create = ActionButton("新建方案"), cancel = ActionButton("还原"),
        powerSwitch = SettingButton("KeepAwakeSwitch", "接电时防止自动睡眠"), loginSwitch = SettingButton("LoginSwitch", "开机自动启动"),
        continuationSwitch = SettingButton("ContinuationSwitch", "自动续跑");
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
    private (PlanEdit edit, string? id, int revision)? reviewed;

    public MainForm(Client cli, Func<LoginStartupState> readLogin, Func<bool, LoginStartupState> setLogin,
        Func<string, bool>? confirm = null, Func<DialogResult>? leaveDraft = null)
    {
        this.cli = cli; this.readLogin = readLogin; this.setLogin = setLogin;
        this.leaveDraft = leaveDraft ?? (() => MessageBox.Show(this,
            "开窗设置尚未保存。是否先保存？\n\n是：预览并确认保存\n否：放弃草稿\n取消：继续编辑", "5hSmoo · 未保存",
            MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question, MessageBoxDefaultButton.Button3));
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
        var overview = Page("概览"); var plan = Page("开窗");

        var header = Grid(3); header.ColumnStyles[0] = new ColumnStyle(SizeType.Absolute, 54);
        header.ColumnStyles[1] = new ColumnStyle(SizeType.Percent, 100); header.ColumnStyles[2] = new ColumnStyle(SizeType.AutoSize);
        header.Controls.Add(new PictureBox { Image = logo, SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(44, 44), AccessibleName = "5hSmoo 标志" }, 0, 0);
        var title = Caption("5hSmoo"); title.Font = titleFont; title.ForeColor = Ink; header.Controls.Add(title, 1, 0);
        var badge = Caption("WINDOWS · 设置"); badge.ForeColor = Amber; badge.Anchor = AnchorStyles.Right; header.Controls.Add(badge, 2, 0);
        Controls.Add(header);

        var settings = Card(overview); Row(settings, Heading("本机设置", reloadSettings));
        Row(settings, powerSwitch); Row(settings, Caption("接电且开窗调度生效时防止自动睡眠；仍可关屏、合盖或手动睡眠。"));
        Row(settings, loginSwitch); Row(settings, loginNote);
        Row(settings, authNote); Row(settings, revoke); Row(settings, schedulerNote);

        var quotaCard = Card(overview);
        Row(quotaCard, Heading("额度状态", refresh)); Row(quotaCard, quotaNote);
        var quotas = Grid(2);
        quotas.Controls.Add(Caption("短窗额度"), 0, 0); quotas.Controls.Add(Caption("周额度"), 1, 0);
        quotas.Controls.Add(shortQuota, 0, 1); quotas.Controls.Add(weekQuota, 1, 1);
        shortQuota.ForeColor = weekQuota.ForeColor = Ink;
        Row(quotaCard, quotas);

        Row(quotaCard, overviewPlan);

        var planCard = Card(plan);
        var modes = Flow(); modes.Controls.AddRange([Caption("开窗方式"), automatic, scheduled, continuationSwitch]);
        Row(planCard, modes); Row(planCard, scopeNote); Row(planCard, automaticCard); Row(planCard, scheduledCard);
        Row(automaticCard, Caption("电脑醒着时，额度恢复后就自动开窗。无需打开 Codex，也不用填写计划。"));
        range.Controls.AddRange([startTime, Caption("至"), endTime, Caption("可跨午夜，仅限制续跑")]);
        hours.Controls.AddRange([Caption("续跑时段"), allDay, restricted, range]); Row(automaticCard, hours);
        var chooser = Flow(); chooser.Controls.Add(create);
        Row(scheduledCard, PlanRow("当前方案", profiles, chooser));
        var suggestions = Flow(); suggestions.Controls.AddRange([recommend, undo, defaults]);
        Row(scheduledCard, PlanRow("方案名称", planName, suggestions));
        var missed = Flow(); missed.Controls.AddRange([Caption("错过开窗时"), delay, skip]);
        var scope = Flow(); scope.Controls.AddRange([Caption("续跑范围"), marked, every]);
        var policies = Flow(); policies.Controls.AddRange([missed, scope]); Row(scheduledCard, policies);
        Row(scheduledCard, timeline);
        var editGrid = Grid(3);
        editGrid.Controls.Add(Caption("工作时段（08:00-12:00）"), 0, 0);
        editGrid.Controls.Add(Caption("计划开窗（05:00）"), 1, 0);
        editGrid.Controls.Add(markLabel, 2, 0);
        editGrid.Controls.Add(blocks, 0, 1); editGrid.Controls.Add(openings, 1, 1); editGrid.Controls.Add(continueAt, 2, 1); Row(scheduledCard, editGrid);
        Row(scheduledCard, Caption("计划开窗 → 预计刷新"));
        windows.ReadOnly = true; windows.Height = 44; windows.BackColor = Mist; Row(scheduledCard, windows);
        var bottom = Grid(1); bottom.Dock = DockStyle.Bottom; bottom.BackColor = Color.White;
        actions.Controls.AddRange([preview, save, cancel, reload, statusLabel, revisionLabel]);
        Row(bottom, planNote); Row(bottom, actions); Controls.Add(bottom); bottom.Visible = false;
        tabs.SelectedIndexChanged += (_, _) => bottom.Visible = tabs.SelectedIndex == 1;
        tabs.Deselecting += LeaveTab;
        var hide = ActionButton("隐藏到托盘");
        var footer = Flow(); footer.Dock = DockStyle.Bottom; footer.Controls.Add(hide);
        footer.Controls.Add(Caption("隐藏后继续调度；关闭窗口或从托盘退出会结束本实例。")); Controls.Add(footer);
        menu.Items.Add(modeItem); menu.Items.Add(EnableItem); menu.Items.Add("设置…", null, (_, _) => RestoreWindow());
        menu.Items.Add("退出 5hSmoo", null, (_, _) => { if (!Visible && dirty) RestoreWindow(); Close(); });
        tray.Text = "5hSmoo · 额度与日程"; tray.Icon = brand; tray.ContextMenuStrip = menu;
        tray.DoubleClick += (_, _) => RestoreWindow();
        hide.Click += (_, _) => Hide();
        create.Click += async (_, _) => await NewPlan(); cancel.Click += async (_, _) => await CancelDraft();
        automatic.AutoCheck = scheduled.AutoCheck = false;
        automatic.Click += async (_, _) => await ChooseMode(true);
        scheduled.Click += async (_, _) => await ChooseMode(false);
        foreach (var choice in new[] { delay, skip, marked, every, allDay, restricted })
            choice.CheckedChanged += (_, _) => { if (choice.Checked) Edited(choice, EventArgs.Empty); };
        startTime.TextChanged += Edited; endTime.TextChanged += Edited;
        revoke.Click += async (_, _) => { if (continuationEnabled) await Toggle(true); };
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
    private static RadioButton Choice(string title) => new() { Name = title, AccessibleName = title, Text = title,
        AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(6, 5, 9, 5) };
    private static TextBox Clock(string title, string value) => new() { Name = title, AccessibleName = title, Text = value,
        Width = 64, MaxLength = 5, TextAlign = HorizontalAlignment.Center };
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
    // WinForms selection/close events are synchronous. Cancel first; resume navigation only after
    // both the preview and confirmed CAS write succeed, never from inside a native modal loop.
    private async Task<bool> ResolveDraft(bool exiting = false)
    {
        if (planBusy || leaving) return false;
        if (!dirty) return true;
        leaving = true;
        try {
            switch (leaveDraft()) {
                case DialogResult.Yes: await SavePlan(); return !dirty;
                case DialogResult.No:
                    if (exiting) return true;
                    await CancelDraft(); return !dirty;
                default: return false;
            }
        } finally { leaving = false; }
    }
    private void LeaveTab(object? sender, TabControlCancelEventArgs e)
    {
        if (e.TabPageIndex != 1 || !dirty) return;
        e.Cancel = true;
        if (!planBusy && !leaving) BeginInvoke(async () => { if (await ResolveDraft()) tabs.SelectedIndex = 0; });
    }
    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (e.CloseReason == CloseReason.UserClosing && !closing && dirty) {
            e.Cancel = true;
            if (!planBusy && !leaving) BeginInvoke(async () => {
                if (await ResolveDraft(exiting: true)) { closing = true; Close(); }
            });
        }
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
        bool auto = automatic.Checked;
        automaticCard.Visible = auto; scheduledCard.Visible = scheduled.Checked;
        hours.Visible = draftContinue; range.Visible = restricted.Checked;
        automatic.Enabled = scheduled.Enabled = automaticCard.Enabled = scheduledCard.Enabled = ready;
        planName.ReadOnly = blocks.ReadOnly = openings.ReadOnly = !ready;
        continueAt.ReadOnly = !ready || every.Checked;
        markLabel.Text = every.Checked ? "原标记（已保留）" : "续跑时刻（可留空）";
        timeline.SetEveryOpening(every.Checked);
        reload.Enabled = reloadSettings.Enabled = !planBusy;
        create.Enabled = ready && !creating; profiles.Enabled = ready && savedProfiles.Length > (creating ? 0 : 1);
        cancel.Enabled = !planBusy && (dirty || reviewed.HasValue);
        defaults.Enabled = preview.Enabled = EnableItem.Enabled = continuationSwitch.Enabled = powerSwitch.Enabled = ready;
        timeline.Enabled = ready && validDraft; recommend.Enabled = timeline.Enabled && beforeRecommendation == null;
        undo.Enabled = ready && beforeRecommendation != null;
        save.Enabled = ready && (dirty || suggested || reviewed.HasValue) && (auto || validDraft && NameIssue() == null);
        statusLabel.Text = dirty ? "未保存 · 仍按原设置运行" : suggested ? "推荐自动开窗 · 尚未启用" : "已载入";
        statusLabel.ForeColor = dirty ? Amber : Muted;
        scopeNote.Text = (draftContinue ? "额度恢复后，可向因额度中断的原对话发送「继续」。" : "自动续跑关闭时，只开窗。") +
            (continuationEnabled ? "关闭续跑立即生效。" : "开启需保存并确认，且须在托盘启用开窗。");
        revoke.Visible = continuationEnabled; revoke.Enabled = ready;
        modeItem.Text = !revision.HasValue ? "正在读取…" : suggested ? "推荐自动开窗 · 未启用" : savedOpening.Title + (openingEnabled ? " · 已启用" : " · 未启用");
        EnableItem.Text = openingEnabled ? "停用" : "启用";
        save.BackColor = save.Enabled ? Blue : Mist; save.ForeColor = save.Enabled ? Color.White : Muted;
        save.FlatAppearance.BorderColor = save.Enabled ? Blue : Muted;
        EnableItem.Checked = revision.HasValue && openingEnabled;
        void StateText(Button button, bool? state) => button.Text = button.AccessibleName + "：" + (state switch { true => "已开启", false => "已关闭", null => "状态未知" });
        StateText(continuationSwitch, revision.HasValue ? draftContinue : null);
        if (draftContinue && !continuationEnabled) continuationSwitch.Text = "自动续跑：待确认";
        StateText(powerSwitch, revision.HasValue ? keepAwake : null);
        StateText(loginSwitch, loginState is { CanChange: true } ? loginState.Registered : null);
        loginSwitch.Enabled = !planBusy && loginState is { CanChange: true };
    }
    private bool ProfileChanged() => creating || editing?.Id != active?.Id || planName.Text.Trim() != (active?.Name ?? "我的方案") ||
        !validDraft || CurrentDraft() != savedDraft;
    private Draft? savedDraft;
    private async Task ChooseMode(bool auto)
    {
        if (planBusy || revision == null || automatic.Checked == auto) return;
        // Do not lose hidden edits when saving the other mode, or apply a hidden schedule by accident.
        if (dirty && !await ResolveDraft()) return;
        automatic.Checked = auto; scheduled.Checked = !auto;
        Edited(null, EventArgs.Empty);
    }
    private bool Changed() => draftContinue != continuationEnabled || automatic.Checked != (suggested || savedOpening.Automatic) ||
        (automatic.Checked ? draftContinue && (restricted.Checked != savedOpening.Restricted || restricted.Checked &&
            (startTime.Text != savedOpening.Start || endTime.Text != savedOpening.End)) :
            delay.Checked != (savedOpening.Missed == "delay") || every.Checked != savedOpening.EveryScheduled || ProfileChanged());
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
        dirty = Changed(); reviewed = null; beforeRecommendation = null; windows.Clear();
        if (!dirty) ShowWindows(savedWindows);
        planNote.Text = (scheduled.Checked ? NameIssue() : null) ?? (creating ? "新建草稿，保存后切换。" :
            !dirty ? "已还原到原设置。" : "草稿未保存，保存前将预览并确认。");
        UpdateButtons();
    }
    private string? NameIssue()
    {
        string name = planName.Text.Trim();
        if (name.Length == 0) return "方案名称不能为空。";
        if (name.StartsWith("--", StringComparison.Ordinal) || name.Any(char.IsControl)) return "方案名称不能以 -- 开头或含控制字符。";
        try {
            string key = name.Normalize();
            return savedProfiles.Any(p => (creating || p.Id != editing?.Id) && p.Name.Trim().Normalize() == key)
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
    private async Task NewPlan()
    {
        if (planBusy || !revision.HasValue || creating || dirty && ProfileChanged() && !await ResolveDraft()) return;
        automatic.Checked = false; scheduled.Checked = true; editing = null; profiles.SelectedIndex = -1;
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
            dirty = false; ShowWindows(savedWindows);
        }
        planNote.Text = NameIssue() ?? "已撤销推荐。"; UpdateButtons();
    }
    private static string DisplayWindows(Window[] planned, string[] marks) => planned.Length == 0 ? "无计划开窗。" :
        string.Join("     ·     ", planned.Select(w => $"{w.Start} → {(string.CompareOrdinal(w.Refresh, w.Start) < 0 ? "次日 " : "")}{w.Refresh}{(marks.Contains(w.Start) ? "（可续跑）" : "")}"));
    private void ShowWindows(Window[] planned)
    {
        timeline.SetWindows(planned);
        windows.Text = DisplayWindows(planned, Draft.Items(every.Checked ? openings.Text : continueAt.Text));
    }
    private void SetRevision(int rev)
    {
        revision = rev; revisionLabel.Text = $"本机修订 {rev}";
        var current = active == null ? "未设置方案" : string.Concat(active.Name.Where(c => !char.IsControl(c)).Take(40));
        var title = suggested ? "推荐自动开窗 · 无需计划，确认后启用" : savedOpening.Automatic ? savedOpening.Title : $"定时开窗 · {current}";
        overviewPlan.Text = $"{title}   ·   {revisionLabel.Text}";
    }
    private string PermissionSummary() => $"开窗总开关：{(openingEnabled ? "已开启" : "已关闭")}　·　自动续跑：{(continuationEnabled ? "已开启" : "已关闭")}　·　在「开窗」页编辑，在托盘启停。";
    private void Loaded(int rev, Profile? p, Window[] planned)
    {
        // Keep the stop/revoke paths available even when the stored timeline needs repairs.
        try {
            savedDraft = Draft.FromProfile(p); Fill(savedDraft, p?.Name ?? "我的方案");
        } catch (UiError) when (p != null) {
            savedDraft = null; validDraft = false; filling = true;
            try {
                planName.Text = p.Name;
                blocks.Text = string.Join(Environment.NewLine, p.WorkBlocks.Select(b => b.Start + "-" + b.End));
                openings.Text = string.Join(Environment.NewLine, p.OpeningTimes);
                continueAt.Text = string.Join(Environment.NewLine, p.ContinueAt);
                timeline.SetDraft(Draft.FromProfile(null));
            } finally { filling = false; }
        }
        savedWindows = planned;
        reviewed = null; beforeRecommendation = null; dirty = creating = false; active = editing = p;
        filling = true;
        try {
            automatic.Checked = suggested || savedOpening.Automatic; scheduled.Checked = !automatic.Checked;
            draftContinue = continuationEnabled;
            delay.Checked = savedOpening.Missed == "delay"; skip.Checked = !delay.Checked;
            every.Checked = savedOpening.EveryScheduled; marked.Checked = !every.Checked;
            restricted.Checked = savedOpening.Restricted; allDay.Checked = !restricted.Checked;
            startTime.Text = savedOpening.Start; endTime.Text = savedOpening.End;
            profiles.Items.Clear(); profiles.Items.AddRange(savedProfiles); profiles.SelectedItem = p;
        } finally { filling = false; }
        SetRevision(rev); ShowWindows(planned); authNote.Text = PermissionSummary();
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
        savedProfiles = p.Profiles; suggested = p.RecommendAutomatic;
        savedOpening = suggested ? p.Opening with { Missed = "delay" } : p.Opening;
        openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled; keepAwake = p.KeepAwakeOnAC;
        Loaded(p.Revision, p.Profiles.SingleOrDefault(row => row.Id == p.ActiveProfileID), p.Windows);
        planNote.Text = suggested ? "推荐自动开窗。可直接在托盘点「启用」并确认。" : savedOpening.Automatic ? "当前为自动开窗。" :
            "当前为本机计划。" + (savedOpening.Configured ? "" : "沿用旧版：只在观察到开窗时执行，不补开。");
    }
    internal Task LoadPlan(bool discardDraft = false) => WithPlan(async () => {
        ShowLogin(readLogin());
        if (dirty && !discardDraft && !confirm("重新载入会用本机方案替换当前草稿。继续？")) return;
        revision = null; reviewed = null; planNote.Text = "正在读取计划…"; authNote.Text = "正在读取本机授权…"; UpdateButtons();
        var p = await cli.Show(stop.Token); if (stop.IsCancellationRequested) return;
        ShowPlan(p);
    });
    internal async Task SwitchPlan(Profile target)
    {
        profiles.SelectedItem = editing;
        if (target.Id == editing?.Id || !savedProfiles.Contains(target) || !await ResolveDraft() || revision == null) return;
        var selected = savedProfiles.SingleOrDefault(p => p.Id == target.Id);
        if (selected == null) return;
        try {
            var draft = Draft.FromProfile(selected);
            editing = selected; creating = false; profiles.SelectedItem = selected;
            automatic.Checked = false; scheduled.Checked = true;
            Fill(draft, selected.Name); Edited(null, EventArgs.Empty);
            if (dirty) planNote.Text = $"已选择「{selected.Name}」，保存后切换。";
        } catch (Exception e) { planNote.Text = SafeError(e); }
    }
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
    private const string ResumeConsent = "仅当确认五小时额度恢复且原对话因额度中断时，才会发送「继续」。沿用原对话权限，不跳过审批；后续任务可能继续消耗额度。";
    private const string RequestConsent = "使用当前登录的合资格个人 Plus 账号向 Codex 发送真实请求，可能消耗额度。";
    private void DiscardRange()
    {
        filling = true;
        try {
            restricted.Checked = savedOpening.Restricted; allDay.Checked = !restricted.Checked;
            startTime.Text = savedOpening.Start; endTime.Text = savedOpening.End;
        } finally { filling = false; }
    }
    internal Task Toggle(bool continuation)
    {
        if (planBusy || revision == null) return Task.CompletedTask;
        if (continuation && !continuationEnabled) {
            draftContinue = !draftContinue;
            if (!draftContinue) DiscardRange();
            Edited(null, EventArgs.Empty);
            return Task.CompletedTask;
        }
        return WithPlan(async () => {
            if (revision is not int rev) return;
            bool enable = !continuation && !openingEnabled, first = enable && suggested;
            var mode = first ? Opening.Legacy with { Mode = "automatic", Configured = true, Missed = "delay" } : savedOpening;
            string action = mode.Summary + "。\n" + RequestConsent + "\n" +
                (continuationEnabled ? "你已单独授权续跑。" + ResumeConsent : "未单独授权续跑，只执行普通开窗。");
            if (enable && !confirm($"开启{mode.Title}？\n\n{action}\n\n{(first ? "将采用推荐的自动开窗。" : "仅按已保存的设置运行。")}" +
                "不会应用未保存的草稿。关闭后不再新派发，已发送的请求无法撤回。")) return;
            authNote.Text = "正在更新本机授权…";
            var p = await cli.Authorize(continuation, enable, rev, stop.Token, first); if (stop.IsCancellationRequested) return;
            if (p.Opening != mode || (continuation ? p.OpeningEnabled != openingEnabled : p.ContinuationEnabled != continuationEnabled)) throw new JsonException();
            savedOpening = p.Opening; suggested &= !first;
            openingEnabled = p.OpeningEnabled; continuationEnabled = p.ContinuationEnabled;
            if (continuation) {
                draftContinue = false; DiscardRange(); dirty = dirty && Changed();
            }
            authNote.Text = PermissionSummary() + (enable ? "" : "。该项不再新派发。");
            SettingsChanged(p.Revision, continuation ? "已立即撤销续跑。" : "已更新开窗总开关。");
        }, saving: true);
    }
    internal Task PreviewPlan() => WithPlan(async () => {
        if (revision is not int rev) return;
        reviewed = null;
        var o = savedOpening with { Configured = true, AllowDelayedContinuation = false };
        if (automatic.Checked) {
            o = o with { Mode = "automatic", Restricted = restricted.Checked };
            if (restricted.Checked) {
                static bool Valid(string t) => TimeOnly.TryParseExact(t, "HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out _);
                if (Valid(startTime.Text) && Valid(endTime.Text) && startTime.Text != endTime.Text)
                    o = o with { Start = startTime.Text, End = endTime.Text };
                else if (draftContinue) throw new UiError("请用 HH:mm 输入两个不同的续跑时刻，允许跨午夜。");
                else o = o with { Restricted = false };
            }
        } else {
            if (NameIssue() is string issue) throw new UiError(issue);
            o = o with { Mode = "scheduled", Missed = delay.Checked ? "delay" : "skip", EveryScheduled = every.Checked,
                AllowDelayedContinuation = draftContinue && delay.Checked };
        }
        var edit = new PlanEdit(o.Automatic ? Draft.FromProfile(null) : CurrentDraft(), planName.Text.Trim(), creating,
            editing?.Id, o, draftContinue, openingEnabled); planNote.Text = "正在预览…";
        var p = await cli.Edit(false, edit, rev, stop.Token); if (stop.IsCancellationRequested) return;
        if (creating && savedProfiles.Any(row => row.Id == p.Profile?.Id)) throw new JsonException();
        // Always save the exact argument snapshot whose effects were just reviewed.
        reviewed = (edit, p.Profile?.Id, p.Revision);
        if (!o.Automatic) ShowWindows(p.Windows);
        planNote.Text = $"已预览修订 {p.Revision} 的草稿，尚未保存。" + o.Title + " · " + o.Summary;
        if (p.Notes?.Any(n => n.Code == "spacing.tight") == true)
            planNote.Text += " 有开窗相隔不到五小时；如果前一窗仍有效，后一窗会跳过。";
    });
    internal async Task SavePlan()
    {
        if (planBusy || revision == null) return;
        if (!reviewed.HasValue) await PreviewPlan();
        if (reviewed is not { } snapshot || revision != snapshot.revision) return;
        await WithPlan(async () => {
            var edit = snapshot.edit; var draft = edit.Draft; var o = edit.Opening;
            string action = edit.Create || active == null ? "新建并切换到" : edit.ProfileID == active.Id ? "更新方案" : "切换到";
            string profile = o.Automatic ? "不修改或执行定时方案。" :
                $"{action}「{edit.Name}」\n工作时段：{Human(draft.Blocks)}\n计划开窗：{Human(draft.Openings)}\n续跑时刻：" +
                (o.EveryScheduled ? "每次开窗（保留原标记）" : Human(draft.ContinueAt));
            string mode = o.Mode == savedOpening.Mode ? o.Title : $"从{savedOpening.Title}切换为{o.Title}";
            string consent = edit.Continue ? "同意在上述范围自动续跑。" + ResumeConsent : "不授权自动续跑。";
            string master = openingEnabled ? "开窗已启用，保存后立即按此设置运行。" + RequestConsent : "保存不会启用开窗，需在托盘另行启用。";
            if (!confirm($"将此预览保存到本机（基于修订 {snapshot.revision}）？\n\n{mode}\n{o.Summary}\n{profile}\n\n{consent}\n{master}")) return;
            reviewed = null; planNote.Text = "正在保存…";
            var p = await cli.Edit(true, edit, snapshot.revision, stop.Token); if (stop.IsCancellationRequested) return;
            if (p.Profile?.Id != snapshot.id) throw new JsonException();
            if (p.Profile != null) savedProfiles = [.. savedProfiles.Where(row => row.Id != p.Profile.Id), p.Profile];
            savedOpening = o; continuationEnabled = edit.Continue; suggested = false;
            Loaded(p.Revision, p.Profile ?? active, o.Automatic ? savedWindows : p.Windows);
            planNote.Text = "已保存到本机；" + (openingEnabled ? "开窗已启用。" : "在托盘点「启用」后运行。");
        }, saving: true);
    }
    private static string Human(string csv) => csv == "none" ? "无（清空）" : csv.Replace(",", "、");

    internal (bool canPreview, bool reviewed, string blocks, string openings, string note, string quota, string shortText, string windows) State =>
        (preview.Enabled, save.Enabled && reviewed.HasValue, blocks.Text, openings.Text, planNote.Text, quotaNote.Text, shortQuota.Text, windows.Text);
    internal bool HasLayout => IsHandleCreated && blocks.Width > 120 && openings.Left > blocks.Left && continueAt.Left > openings.Left &&
        planName.Width > 120 && profiles.Width > 120 && preview.Width > 0 && save.Left >= preview.Right && cancel.Left >= save.Right &&
        windows.Width > 240 && timeline.Width > 240 &&
        menu.Items[0] == modeItem && menu.Items[1] == EnableItem &&
        menu.Items.Cast<ToolStripItem>().Skip(2).Select(i => i.Text).SequenceEqual(["设置…", "退出 5hSmoo"]);
}
