using System.Text.Json;

namespace Smoo.Tray;

// Exercise the packaged WinForms window, native layout and real CLI argument/JSON boundary.
// No production process runner, Codex, tray registration or user configuration is used.
internal static class SelfTest
{
    private static void Check(bool ok, string name)
    {
        if (!ok) throw new InvalidOperationException(name);
    }

    private sealed class Fixture
    {
        internal int Revision, Writes, Calls, PermissionWrites, PowerWrites, Recommendations;
        internal bool NoQuota, OpeningEnabled, ContinuationEnabled, KeepAwakeOnAC, WrongPreviewMark;
        internal string LastEdit = "";
        internal Opening Mode = Opening.Legacy;
        internal bool WrongScope;
        private readonly Dictionary<string, Profile> saved = [];
        internal string? ActiveID;
        private void MatchRevision(string raw)
        {
            if (!int.TryParse(raw, out int expected) || expected != Revision) throw new UiError("设置已在别处修改。请重新载入。", true);
        }
        internal async Task<string> Run(string[] args, CancellationToken token)
        {
            ++Calls; await Task.Yield(); token.ThrowIfCancellationRequested();
            if (args.SequenceEqual(["status", "--offline", "--json"]) || NoQuota && args.SequenceEqual(["status", "--json"]))
                return """{"source":"none","reading":null,"readError":"synthetic-private","automation":{"canSend":false}}""";
            if (args.SequenceEqual(["status", "--json"]))
                return """{"source":"live","reading":{"short":{"usedPercent":37.5,"windowMinutes":300,"resetsAt":"2030-01-02T03:04:00Z"},"weekly":null},"readError":null,"automation":{"canSend":false}}""";
            var windows = new[] { new { start = "05:00", refresh = "10:00" }, new { start = "10:00", refresh = "15:00" },
                new { start = "15:00", refresh = "20:00" }, new { start = "20:00", refresh = "01:00" } };
            if (args.SequenceEqual(["plan", "show", "--json"]))
                return JsonSerializer.Serialize(new { revision = Revision, openingEnabled = OpeningEnabled, continuationEnabled = ContinuationEnabled, keepAwakeOnAC = KeepAwakeOnAC,
                    opening = Mode, recommendAutomatic = !Mode.Configured && ActiveID == null && !OpeningEnabled && !ContinuationEnabled,
                    profiles = saved.Values, activeProfileID = ActiveID, windows = ActiveID == null ? [] : windows });
            if (args is ["settings", "keep-awake", "on" or "off", "--expect-revision", _, "--json"]) {
                MatchRevision(args[4]); ++PowerWrites; ++Revision; KeepAwakeOnAC = args[2] == "on";
                return JsonSerializer.Serialize(new { revision = Revision, openingEnabled = OpeningEnabled, continuationEnabled = ContinuationEnabled, keepAwakeOnAC = KeepAwakeOnAC });
            }
            if (args.SequenceEqual(["plan", "recommend", "--blocks", Draft.DefaultBlocks, "--json"])) {
                ++Recommendations;
                // A stored mark in the reply MUST NOT grant that point in the user's draft.
                var profile = new { id = "test", name = "离线示例", openingTimes = new[] { "05:00", "09:00" }, workBlocks = Array.Empty<object>(), continueAt = new[] { "05:00" } };
                return JsonSerializer.Serialize(new { revision = Revision, applied = false, profile, windows = Array.Empty<object>() });
            }
            Check(args is [.., "--expect-revision", _, "--json"], "missing revision"); MatchRevision(args[^2]);
            if (args[0] is "automation" or "continue") {
                Check(args[1] == "off" || args[0] == "automation" && args.Contains("--confirm"), "unconfirmed grant");
                ++PermissionWrites; ++Revision;
                if (args.Contains("--automatic")) Mode = Opening.Legacy with { Mode = "automatic", Configured = true, Missed = "delay" };
                if (args[0] == "automation") OpeningEnabled = args[1] == "on"; else ContinuationEnabled = false;
                return JsonSerializer.Serialize(new { revision = Revision, openingEnabled = OpeningEnabled, continuationEnabled = ContinuationEnabled, opening = Mode });
            }
            string Value(string key) => Array.IndexOf(args, key) is int i && i >= 0 ? args[i + 1] : throw new InvalidOperationException(key);
            bool create = args[2] == "--new", applied = args[1] == "apply", resume = Value("--continuation") == "on";
            Check(args[0] == "plan" && args[1] is "preview" or "apply" && args.Contains("--confirm") == applied, "unexpected command or consent");
            LastEdit = string.Join(' ', args);
            var mode = Mode with { Mode = Value("--mode"), Configured = true, AllowDelayedContinuation = false };
            Profile? result = null;
            if (mode.Automatic) {
                if (!Mode.Configured && ActiveID == null) mode = mode with { Missed = "delay" };
                Check(!args.Contains("--name") && !args.Contains("--blocks") && !args.Contains("--open"), "automatic mode sent a profile");
                string hours = Value("--hours"); mode = mode with { Restricted = hours != "all" };
                if (mode.Restricted) mode = mode with { Start = hours[..5], End = hours[6..] };
            } else {
                mode = mode with { Missed = Value("--missed"), EveryScheduled = Value("--resume") == "every",
                    AllowDelayedContinuation = resume && Value("--missed") == "delay" };
                Check(Value("--blocks") == Draft.DefaultBlocks && Value("--open") == Draft.DefaultOpenings, "changed draft");
                string[] marks = Value("--continue-at") == "none" ? [] : Value("--continue-at").Split(',');
                string id = create ? $"new-{saved.Count + 1}" : args.Contains("--profile") ? Value("--profile") : ActiveID ?? "test";
                result = new Profile(id, Value("--name"), Draft.DefaultOpenings.Split(','),
                    Draft.DefaultBlocks.Split(',').Select(b => new WorkBlock(b[..5], b[6..])).ToArray(), !applied && WrongPreviewMark ? ["05:00"] : marks);
                if (applied) { ActiveID = result.Id; saved[result.Id] = result; }
            }
            if (applied) { ++Revision; ++Writes; Mode = mode; ContinuationEnabled = resume; }
            return JsonSerializer.Serialize(new { revision = Revision, applied, profile = result, windows = mode.Automatic ? [] : windows,
                opening = mode, continuationEnabled = WrongScope ? !resume : resume, openingEnabled = OpeningEnabled });
        }
    }

    public static int Run()
    {
        int exit = 1;
        try {
            LoginAtStartup.SelfTest(); ScheduleTimelineSelfTest.Run();
            var data = new Fixture(); bool consent = false; var prompts = new List<string>();
            DialogResult leave = DialogResult.Cancel; int leavePrompts = 0;
            var loginState = new LoginStartupState(false, true, "合成登录项"); int loginWrites = 0;
            using var form = new MainForm(new Client(data.Run), () => loginState,
                on => { ++loginWrites; return loginState = loginState with { Registered = on }; },
                text => { prompts.Add(text); return consent; }, () => { ++leavePrompts; return leave; }) { ShowInTaskbar = false, Opacity = 0 };
            form.Shown += async (_, _) => {
                try {
                    T Find<T>(string name) where T : Control => (T)form.Controls.Find(name, true).Single();
                    var opening = form.EnableItem; var continuation = Find<Button>("ContinuationSwitch");
                    var power = Find<Button>("KeepAwakeSwitch"); var login = Find<Button>("LoginSwitch"); var tabs = Find<TabControl>("SettingsTabs");
                    var marks = Find<TextBox>("续跑时刻"); var points = Find<TextBox>("计划开窗"); var timeline = Find<ScheduleTimeline>("ScheduleTimeline");
                    var auto = Find<RadioButton>("自动开窗"); var scheduled = Find<RadioButton>("定时开窗");
                    var range = Find<RadioButton>("指定时段"); var start = Find<TextBox>("续跑开始"); var end = Find<TextBox>("续跑结束");
                    var every = Find<RadioButton>("每次开窗"); var marked = Find<RadioButton>("指定标记点"); var delay = Find<RadioButton>("自动延迟");
                    Check(tabs.TabPages.Cast<TabPage>().Select(t => t.Text).SequenceEqual(["概览", "开窗"]) && tabs.SelectedIndex == 0 &&
                        power.Visible && login.Visible && !continuation.Visible && !timeline.Visible && power.Parent == login.Parent &&
                        power.Bottom <= login.Top && form.Controls.Find("OpeningSwitch", true).Length == 0 && !opening.Enabled && !continuation.Enabled,
                        "overview first two system controls; only tray has master switch");
                    var missing = LocalCli.QuotaUnavailable("""{"error":{"code":"codex.unavailable","message":"synthetic-private"}}""").Message;
                    Check(missing.Contains("QWS_CODEX") && !missing.Contains("synthetic-private"), "actionable missing runtime without provider text");
                    await form.RefreshQuota(true);
                    Check(form.State.quota.Contains("尚无") && !form.State.quota.Contains("synthetic"), "offline quota fallback");
                    await form.RefreshQuota(false);
                    Check(form.State.shortText.Contains("37") && form.State.quota.Contains("实时"), "live quota JSON");
                    data.NoQuota = true; await form.RefreshQuota(false);
                    Check(!form.State.shortText.Contains("37") && form.State.quota.Contains("不可用"), "failed read clears previous quota");
                    await form.LoadPlan(); int calls = data.Calls;
                    Check(form.State.canPreview && !form.State.reviewed && opening.Text == "启用" && !opening.Checked && continuation.Text == "自动续跑：已关闭" &&
                        power.Text == "接电时防止自动睡眠：已关闭" && login.Text == "开机自动启动：已关闭" && loginWrites == 0, "load empty plan without implicit registration or grants");
                    login.PerformClick(); Check(loginWrites == 1 && login.Text.EndsWith("已开启") && data.Calls == calls, "explicit login selection does not invoke CLI");
                    login.PerformClick(); Check(loginWrites == 2 && !loginState.Registered && data.Revision == 0, "explicit login removal independent of config");
                    opening.PerformClick();
                    Check(prompts.Count == 1 && prompts[0].StartsWith("开启自动开窗？") && prompts[0].Contains("真实请求") && data.Calls == calls, "declined authorization never invokes CLI");
                    tabs.SelectedIndex = 1;
                    Check(auto.Checked && !timeline.Visible && !power.Visible && continuation.Visible && !range.Visible, "automatic suggested on first launch");
                    continuation.PerformClick(); range.PerformClick();
                    Check(start.Visible && start.Text == "22:00" && end.Text == "06:00" && data.Calls == calls && !data.ContinuationEnabled, "cross-midnight draft without grant");
                    end.Text = start.Text; await form.SavePlan();
                    Check(data.Calls == calls && form.State.note.Contains("不同"), "invalid range cannot save");
                    continuation.PerformClick(); await form.PreviewPlan();
                    Check(!start.Visible && form.State.reviewed && data.LastEdit.Contains("--hours all"), "hidden invalid range cannot block turning off continuation");
                    continuation.PerformClick(); range.PerformClick(); data.WrongScope = true; await form.PreviewPlan();
                    Check(!form.State.reviewed && data.Writes == 0, "unexpected scope in preview");
                    data.WrongScope = false; await form.SavePlan();
                    Check(data.Writes == 0 && data.LastEdit.Contains("--hours 22:00-06:00") && prompts[^1].Contains("原对话权限"), "declined automatic continuation");
                    await form.CancelDraft(); scheduled.PerformClick(); calls = data.Calls;
                    Check(timeline.Visible && form.HasLayout && !auto.Checked && delay.Checked && marked.Checked, "new scheduled editor defaults to delay and explicit marks");
                    Find<RadioButton>("跳过").PerformClick();
                    form.FillDefault();
                    Check(Draft.Parse(form.State.blocks, form.State.openings, marks.Text) == Draft.Standard && data.Calls == calls, "defaults only edit the draft; no marked openings");
                    marks.Text = "20:00";
                    await form.Recommend();
                    Check(data.Recommendations == 1 && data.Writes == 0 && data.Revision == 0 && !form.State.reviewed &&
                        Draft.Parse(form.State.blocks, points.Text, marks.Text) == new Draft(Draft.DefaultBlocks, "05:00,09:00,20:00", "20:00"),
                        "recommend operates on work hours, retains hand-marked point and never borrows stored marks");
                    form.UndoRecommendation(); Check(Draft.Parse(form.State.blocks, points.Text, marks.Text) == Draft.Standard with { ContinueAt = "20:00" } && data.Writes == 0, "undo restores full pre-recommendation draft");
                    points.Text = points.Text.Replace("20:00", "20:30"); Check(marks.Text == "", "text move revokes only removed point");
                    points.Text = points.Text.Replace("20:30", "20:00"); Check(marks.Text == "", "recreated point not implicitly authorized");
                    calls = data.Calls;
                    var valid = Draft.Parse("22:00-24:00\n00:00-02:00", "", ""); Check(valid.Openings == "none", "empty list and midnight");
                    try { Draft.Parse("08:00-13:00,12:00-15:00", "", ""); throw new InvalidOperationException("overlap accepted"); } catch (UiError) { }
                    marks.Text = "19:00"; await form.PreviewPlan();
                    Check(data.Calls == calls && !form.State.reviewed && form.State.note.Contains("必须"), "invalid mark rejected before CLI");
                    marks.Clear(); data.WrongPreviewMark = true; await form.PreviewPlan();
                    Check(!form.State.reviewed && data.Writes == 0, "invalid CLI reply cannot add continuation to a preview");
                    data.WrongPreviewMark = false; await form.PreviewPlan();
                    Check(form.State.reviewed && form.State.windows.Contains("次日 01:00") && data.Writes == 0, "preview with next-day reset");
                    await form.SavePlan(); Check(data.Writes == 0 && form.State.reviewed, "cancel makes no writes");
                    form.FillDefault(); Check(!form.State.reviewed, "edits invalidate preview");
                    await form.PreviewPlan(); consent = true; data.Revision = 1;
                    await form.SavePlan();
                    Check(!form.State.reviewed && !form.State.canPreview && form.State.note.Contains("重新载入") && data.Writes == 0, "stale guarded apply");
                    await form.LoadPlan(); scheduled.PerformClick(); form.FillDefault(); marks.Text = "20:00"; await form.PreviewPlan();
                    Check(form.State.windows.Contains("次日 01:00（可续跑）"), "marked opening in preview");
                    await form.SavePlan();
                    Check(data.Writes == 1 && data.LastEdit.Contains("--continue-at 20:00") && data.LastEdit.EndsWith("--confirm --expect-revision 1 --json") &&
                        !form.State.reviewed && form.State.note.Contains("已保存") && prompts[^1].Contains("续跑时刻：20:00"), "fresh confirmed save includes mark");
                    await form.LoadPlan(); Check(marks.Text == "20:00" && data.PermissionWrites == 0, "saved mark survives reload without authorization");
                    every.PerformClick(); delay.PerformClick(); await form.PreviewPlan(); await form.Toggle(true);
                    Check(!data.OpeningEnabled && !data.ContinuationEnabled && !form.State.reviewed && marks.ReadOnly && marks.Text == "20:00", "scope only changes draft, preserves marks");
                    consent = false; await form.SavePlan();
                    Check(!data.ContinuationEnabled && prompts[^1].Contains("每次开窗") && prompts[^1].Contains("含延迟开窗"), "broad scope requires explicit approval");
                    consent = true; await form.SavePlan();
                    Check(data.Mode.EveryScheduled && data.Mode.AllowDelayedContinuation && data.ContinuationEnabled && marks.Text == "20:00", "confirmed continuation without master grant");
                    marked.PerformClick(); Check(!marks.ReadOnly && marks.Text == "20:00", "explicit marks restored");
                    marks.Clear(); await form.PreviewPlan(); await form.Toggle(false);
                    Check(data.OpeningEnabled && data.ContinuationEnabled && opening.Checked && opening.Text == "停用" && prompts[^1].Contains("已单独授权续跑") && !form.State.reviewed, "tray uses saved scope and invalidates preview");
                    consent = false; int count = prompts.Count;
                    await form.Toggle(true); await form.Toggle(false);
                    Check(prompts.Count == count && !data.OpeningEnabled && !data.ContinuationEnabled && data.PermissionWrites == 3 && marks.Text == "", "revocations immediate despite draft");
                    consent = true; ++data.Revision; await form.Toggle(false);
                    Check(!continuation.Enabled && data.PermissionWrites == 3 && form.State.note.Contains("重新载入"), "stale authorization rejected");
                    await form.LoadPlan(); Check(opening.Enabled && continuation.Enabled && marks.Text == "20:00", "reload reconciles plan and authorization");
                    marked.PerformClick(); marks.Clear(); await form.PreviewPlan(); count = prompts.Count;
                    await form.TogglePower();
                    Check(data.KeepAwakeOnAC && data.PowerWrites == 1 && data.PermissionWrites == 3 && !data.OpeningEnabled && !data.ContinuationEnabled &&
                        !form.State.reviewed && !opening.Checked && power.Text.EndsWith("已开启") && data.Writes == 2 && loginWrites == 2 && count == prompts.Count,
                        "keep awake independent of login and sending; invalidates stale preview");
                    consent = true; ++data.Revision; await form.TogglePower();
                    Check(data.PowerWrites == 1 && !power.Enabled && !opening.Enabled && form.State.note.Contains("重新载入"), "power revision conflict fails closed");
                    await form.LoadPlan(); await form.TogglePower();
                    Check(data.PowerWrites == 2 && !data.KeepAwakeOnAC && power.Text.EndsWith("已关闭") && marks.Text == "20:00" && loginWrites == 2, "guarded power off without plan/registration writes");
                    loginState = new(false, false, "合成冲突"); await form.LoadPlan();
                    Check(!login.Enabled && loginWrites == 2 && form.State.canPreview, "foreign login entry never overwritten on load; plan remains editable");
                    var name = Find<TextBox>("方案名称"); var list = Find<ComboBox>("当前方案"); var create = Find<Button>("新建方案");
                    var cancel = Find<Button>("还原"); var save = Find<Button>("保存");
                    create.PerformClick(); calls = data.Calls;
                    Check(name.Text == "新方案" && points.Text == "" && marks.Text == "" && list.Enabled && cancel.Enabled && data.ActiveID == "test", "new draft leaves current profile active");
                    name.Text = "  "; await form.PreviewPlan();
                    Check(form.State.note.Contains("不能为空") && !save.Enabled && data.Calls == calls, "blank name rejected inline");
                    name.Text = " 我的方案 "; await form.PreviewPlan();
                    Check(form.State.note.Contains("已存在") && data.Calls == calls, "duplicate name rejected inline");
                    cancel.PerformClick();
                    Check(name.Text == "我的方案" && marks.Text == "20:00" && !cancel.Enabled && data.Calls == calls, "cancel restores name and marks locally");
                    create.PerformClick(); name.Text = " 周末 A "; form.FillDefault(); await form.PreviewPlan(); name.Focus();
                    Check(save.Enabled && !save.Focused && !save.UseVisualStyleBackColor && save.ForeColor == Color.White && save.BackColor.GetBrightness() < .5f &&
                        data.LastEdit.Contains("preview --new --name 周末 A --blocks") && data.Writes == 2, "named preview retains contrast without focus; no write");
                    name.Text = "周末 B"; Check(!form.State.reviewed, "rename invalidates preview");
                    await form.PreviewPlan(); await form.SavePlan();
                    Check(prompts[^1].Contains("新建并切换到「周末 B」") && data.LastEdit.Contains("apply --new --name 周末 B --blocks") &&
                        data.Writes == 3 && data.ActiveID == "new-2" && list.Enabled && list.Items.Count == 2, "new profile saved separately");
                    name.Text = "我的方案"; await form.PreviewPlan(); Check(form.State.note.Contains("已存在"), "rename to existing profile rejected");
                    cancel.PerformClick(); Check(name.Text == "周末 B" && marks.Text == "", "cancel rename restores current name");
                    var original = list.Items.Cast<Profile>().Single(p => p.Id == "test");
                    name.Text = "未保存"; await form.SwitchPlan(original);
                    Check(leavePrompts == 1 && data.Writes == 3 && name.Text == "未保存", "cancel switch keeps draft");
                    leave = DialogResult.No; await form.SwitchPlan(original);
                    Check(leavePrompts == 2 && data.Writes == 3 && data.ActiveID == "new-2" && marks.Text == "20:00", "discard then select changes draft only");
                    consent = false; await form.SavePlan(); Check(data.Writes == 3 && data.ActiveID == "new-2", "declined switch does not write");
                    consent = true; await form.SavePlan();
                    Check(data.Writes == 4 && data.ActiveID == "test" && name.Text == "我的方案" && marks.Text == "20:00" && data.PermissionWrites == 3, "confirmed switch restores previous plan without permission changes");
                    name.Text = "工作日"; leave = DialogResult.Yes;
                    await form.SwitchPlan(list.Items.Cast<Profile>().Single(p => p.Id == "new-2"));
                    Check(leavePrompts == 3 && data.Writes == 5 && data.ActiveID == "test" && name.Text == "周末 B" && list.Items.Count == 2, "save before selecting another profile");
                    await form.CancelDraft();
                    create.PerformClick(); form.FillDefault(); await form.PreviewPlan();
                    Check(save.Enabled, "third plan preview has a distinct ID");
                    ++data.Revision; await form.SavePlan();
                    Check(!save.Enabled && cancel.Enabled && name.Text == "新方案" && data.Writes == 5 && !form.State.canPreview &&
                        form.State.note.Contains("重新载入"), "stale new plan stays cancellable");
                    await form.CancelDraft(); Check(name.Text == "工作日" && marks.Text == "20:00" && form.State.canPreview && data.Writes == 5, "cancel reads back after conflict");
                    auto.PerformClick(); continuation.PerformClick(); range.PerformClick(); await form.SavePlan();
                    Check(data.Mode.Automatic && data.Mode.Restricted && data.ContinuationEnabled && !data.OpeningEnabled &&
                        data.ActiveID == "test" && prompts[^1].Contains("22:00-06:00") && !timeline.Visible, "automatic does not replace schedule or grant master");
                    end.Text = start.Text; await form.Toggle(true);
                    Check(!start.Visible && !data.ContinuationEnabled && end.Text == "06:00", "immediate revocation discards hidden invalid range");
                    scheduled.PerformClick();
                    Check(marks.Text == "20:00" && !data.ContinuationEnabled, "automatic revocation keeps marks");
                    Task FinishNavigation()
                    {
                        // Queue behind the form's BeginInvoke, not the thread's separate synchronization control.
                        var fence = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                        form.BeginInvoke(fence.SetResult); return fence.Task;
                    }
                    leave = DialogResult.Cancel; form.Close(); await FinishNavigation();
                    Check(!form.IsDisposed && scheduled.Checked && leavePrompts == 4, "cancel window close keeps draft");
                    leave = DialogResult.No; tabs.SelectedIndex = 0; await FinishNavigation();
                    Check(tabs.SelectedIndex == 0 && auto.Checked && leavePrompts == 5 && data.Writes == 6, "discard draft before navigating");
                    Console.WriteLine("PASS 5hSmoo tray: native tabs, timeline, quota, reversible work-hours draft, named plans, guarded previews, tray authorization, independent power and login settings"); exit = 0;
                } catch (Exception e) { Console.Error.WriteLine("FAIL 5hSmoo tray self-test: " + e.Message); }
                finally { consent = true; leave = DialogResult.No; form.Close(); }
            };
            Application.Run(form);
        } catch (Exception e) {
            var detail = e is InvalidOperationException && (e.Message.StartsWith("timeline:") || e.Message.StartsWith("Login shortcut:")) ? e.Message : e.GetType().Name;
            Console.Error.WriteLine("FAIL 5hSmoo tray startup: " + detail);
        }
        return exit;
    }
}
