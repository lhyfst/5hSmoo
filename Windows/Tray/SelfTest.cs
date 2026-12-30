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
        private string[]? savedMarks;
        private object Profile(string[] marks) => new { id = "test", name = "离线示例", openingTimes = Draft.DefaultOpenings.Split(','),
            workBlocks = Draft.DefaultBlocks.Split(',').Select(b => new { start = b[..5], end = b[6..] }), continueAt = marks };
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
                    profiles = savedMarks == null ? Array.Empty<object>() : new[] { Profile(savedMarks) }, activeProfileID = savedMarks == null ? null : "test",
                    windows = savedMarks == null ? [] : windows });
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
            if (args is ["automation" or "continue", "on" or "off", "--expect-revision", _, "--json"]) {
                MatchRevision(args[3]); ++PermissionWrites; ++Revision;
                if (args[0] == "automation") OpeningEnabled = args[1] == "on"; else ContinuationEnabled = args[1] == "on";
                return JsonSerializer.Serialize(new { revision = Revision, openingEnabled = OpeningEnabled, continuationEnabled = ContinuationEnabled });
            }
            Check(args is ["plan", "preview" or "apply", "--blocks", Draft.DefaultBlocks, "--open", Draft.DefaultOpenings,
                "--continue-at", "none" or "20:00", "--expect-revision", _, "--json"], "unexpected command or changed draft");
            LastEdit = string.Join(' ', args); MatchRevision(args[9]);
            bool applied = args[1] == "apply"; string[] marks = args[7] == "none" ? [] : args[7].Split(',');
            if (applied) { ++Revision; ++Writes; savedMarks = marks; }
            return JsonSerializer.Serialize(new { revision = Revision, applied, profile = Profile(!applied && WrongPreviewMark ? ["05:00"] : marks), windows });
        }
    }

    public static int Run()
    {
        int exit = 1;
        try {
            LoginAtStartup.SelfTest(); ScheduleTimelineSelfTest.Run();
            var data = new Fixture(); bool consent = false; var prompts = new List<string>();
            var loginState = new LoginStartupState(false, true, "合成登录项"); int loginWrites = 0;
            using var form = new MainForm(new Client(data.Run), () => loginState,
                on => { ++loginWrites; return loginState = loginState with { Registered = on }; },
                text => { prompts.Add(text); return consent; }) { ShowInTaskbar = false, Opacity = 0 };
            form.Shown += async (_, _) => {
                try {
                    T Find<T>(string name) where T : Control => (T)form.Controls.Find(name, true).Single();
                    var opening = form.EnableItem; var continuation = Find<Button>("ContinuationSwitch");
                    var power = Find<Button>("KeepAwakeSwitch"); var login = Find<Button>("LoginSwitch"); var tabs = Find<TabControl>("SettingsTabs");
                    var marks = Find<TextBox>("续跑时刻"); var points = Find<TextBox>("计划开窗"); var timeline = Find<ScheduleTimeline>("ScheduleTimeline");
                    Check(tabs.TabPages.Cast<TabPage>().Select(t => t.Text).SequenceEqual(["概览", "计划"]) && tabs.SelectedIndex == 0 &&
                        power.Visible && login.Visible && continuation.Visible && !timeline.Visible && power.Parent == login.Parent && power.Parent == continuation.Parent &&
                        power.Bottom <= login.Top && login.Bottom <= continuation.Top && form.Controls.Find("OpeningSwitch", true).Length == 0,
                        "overview first two system controls, then independent continuation; only tray has master switch");
                    tabs.SelectedIndex = 1;
                    Check(timeline.Visible && !power.Visible && data.Calls == 0 && form.HasLayout && !form.State.canSave && !opening.Enabled && !continuation.Enabled, "plan layout and initial controls");
                    tabs.SelectedIndex = 0;
                    var missing = LocalCli.QuotaUnavailable("""{"error":{"code":"codex.unavailable","message":"synthetic-private"}}""").Message;
                    Check(missing.Contains("QWS_CODEX") && !missing.Contains("synthetic-private"), "actionable missing runtime without provider text");
                    await form.RefreshQuota(true);
                    Check(form.State.quota.Contains("尚无") && !form.State.quota.Contains("synthetic"), "offline quota fallback");
                    await form.RefreshQuota(false);
                    Check(form.State.shortText.Contains("37") && form.State.quota.Contains("实时"), "live quota JSON");
                    data.NoQuota = true; await form.RefreshQuota(false);
                    Check(!form.State.shortText.Contains("37") && form.State.quota.Contains("不可用"), "failed read clears previous quota");
                    await form.LoadPlan(); int calls = data.Calls;
                    Check(form.State.canPreview && !form.State.canSave && opening.Text == "启用" && !opening.Checked && continuation.Text == "开窗时可自动继续：已关闭" &&
                        power.Text == "接电时防止自动睡眠：已关闭" && login.Text == "开机自动启动：已关闭" && loginWrites == 0, "load empty plan without implicit registration or grants");
                    login.PerformClick(); Check(loginWrites == 1 && login.Text.EndsWith("已开启") && data.Calls == calls, "explicit login selection does not invoke CLI");
                    login.PerformClick(); Check(loginWrites == 2 && !loginState.Registered && data.Revision == 0, "explicit login removal independent of config");
                    opening.PerformClick(); continuation.PerformClick();
                    Check(prompts.Count == 2 && prompts[0].StartsWith("开启自动开窗？") && prompts[0].Contains("真实请求") &&
                        prompts[1].StartsWith("开启自动续跑？") && prompts[1].Contains("原对话权限") && data.Calls == calls, "declined authorization never invokes CLI");
                    tabs.SelectedIndex = 1; form.FillDefault();
                    Check(Draft.Parse(form.State.blocks, form.State.openings, marks.Text) == Draft.Standard && data.Calls == calls, "defaults only edit the draft; no marked openings");
                    marks.Text = "20:00";
                    await form.Recommend();
                    Check(data.Recommendations == 1 && data.Writes == 0 && data.Revision == 0 && !form.State.canSave &&
                        Draft.Parse(form.State.blocks, points.Text, marks.Text) == new Draft(Draft.DefaultBlocks, "05:00,09:00,20:00", "20:00"),
                        "recommend operates on work hours, retains hand-marked point and never borrows stored marks");
                    form.UndoRecommendation(); Check(Draft.Parse(form.State.blocks, points.Text, marks.Text) == Draft.Standard with { ContinueAt = "20:00" } && data.Writes == 0, "undo restores full pre-recommendation draft");
                    points.Text = points.Text.Replace("20:00", "20:30"); Check(marks.Text == "", "text move revokes only removed point");
                    points.Text = points.Text.Replace("20:30", "20:00"); Check(marks.Text == "", "recreated point not implicitly authorized");
                    calls = data.Calls;
                    var valid = Draft.Parse("22:00-24:00\n00:00-02:00", "", ""); Check(valid.Openings == "none", "empty list and midnight");
                    try { Draft.Parse("08:00-13:00,12:00-15:00", "", ""); throw new InvalidOperationException("overlap accepted"); } catch (UiError) { }
                    marks.Text = "19:00"; await form.PreviewPlan();
                    Check(data.Calls == calls && !form.State.canSave && form.State.note.Contains("必须"), "invalid mark rejected before CLI");
                    marks.Clear(); data.WrongPreviewMark = true; await form.PreviewPlan();
                    Check(!form.State.canSave && data.Writes == 0, "invalid CLI reply cannot add continuation to a preview");
                    data.WrongPreviewMark = false; await form.PreviewPlan();
                    Check(form.State.canSave && form.State.windows.Contains("次日 01:00") && data.Writes == 0, "preview with next-day reset");
                    await form.SavePlan(); Check(data.Writes == 0 && form.State.canSave, "cancel makes no writes");
                    form.FillDefault(); Check(!form.State.canSave, "edits invalidate preview");
                    await form.PreviewPlan(); consent = true; data.Revision = 1;
                    await form.SavePlan();
                    Check(!form.State.canSave && !form.State.canPreview && form.State.note.Contains("重新载入") && data.Writes == 0, "stale guarded apply");
                    await form.LoadPlan(); form.FillDefault(); marks.Text = "20:00"; await form.PreviewPlan();
                    Check(form.State.windows.Contains("次日 01:00（可续跑）"), "marked opening in preview");
                    await form.SavePlan();
                    Check(data.Writes == 1 && data.LastEdit.EndsWith("--continue-at 20:00 --expect-revision 1 --json") &&
                        !form.State.canSave && form.State.note.Contains("已保存") && prompts[^1].Contains("续跑时刻：20:00"), "fresh confirmed save includes mark");
                    await form.LoadPlan(); Check(marks.Text == "20:00" && data.PermissionWrites == 0, "saved mark survives reload without authorization");
                    marks.Clear(); await form.PreviewPlan(); await form.Toggle(true);
                    Check(!data.OpeningEnabled && data.ContinuationEnabled && continuation.Text == "开窗时可自动继续：已开启" && !form.State.canSave && marks.Text == "", "independent continuation on, keeps dirty draft, invalidates preview");
                    await form.Toggle(false);
                    Check(data.OpeningEnabled && data.ContinuationEnabled && opening.Checked && opening.Text == "启用" && prompts[^1].Contains("已单独授权续跑"), "confirmed tray enable discloses and preserves continuation");
                    consent = false; int count = prompts.Count;
                    await form.Toggle(true); await form.Toggle(false);
                    Check(prompts.Count == count && !data.OpeningEnabled && !data.ContinuationEnabled && data.PermissionWrites == 4, "revocations need no confirmation");
                    consent = true; ++data.Revision; await form.Toggle(true);
                    Check(!continuation.Enabled && data.PermissionWrites == 4 && form.State.note.Contains("重新载入"), "stale authorization rejected");
                    await form.LoadPlan(); Check(opening.Enabled && continuation.Enabled && marks.Text == "20:00", "reload reconciles plan and authorization");
                    marks.Clear(); await form.PreviewPlan(); count = prompts.Count;
                    await form.TogglePower();
                    Check(data.KeepAwakeOnAC && data.PowerWrites == 1 && data.PermissionWrites == 4 && !data.OpeningEnabled && !data.ContinuationEnabled &&
                        !form.State.canSave && !opening.Checked && power.Text.EndsWith("已开启") && data.Writes == 1 && loginWrites == 2 && count == prompts.Count,
                        "keep awake independent of login and sending; invalidates stale preview");
                    consent = true; ++data.Revision; await form.TogglePower();
                    Check(data.PowerWrites == 1 && !power.Enabled && !opening.Enabled && form.State.note.Contains("重新载入"), "power revision conflict fails closed");
                    await form.LoadPlan(); await form.TogglePower();
                    Check(data.PowerWrites == 2 && !data.KeepAwakeOnAC && power.Text.EndsWith("已关闭") && marks.Text == "20:00" && loginWrites == 2, "guarded power off without plan/registration writes");
                    loginState = new(false, false, "合成冲突"); await form.LoadPlan();
                    Check(!login.Enabled && loginWrites == 2 && form.State.canPreview, "foreign login entry never overwritten on load; plan remains editable");
                    Console.WriteLine("PASS 5hSmoo tray: native tabs, timeline, quota, reversible work-hours draft, guarded previews, tray authorization, independent power and login settings"); exit = 0;
                } catch (Exception e) { Console.Error.WriteLine("FAIL 5hSmoo tray self-test: " + e.Message); }
                finally { consent = true; form.Close(); }
            };
            Application.Run(form);
        } catch (Exception e) {
            var detail = e is InvalidOperationException && (e.Message.StartsWith("timeline:") || e.Message.StartsWith("Login shortcut:")) ? e.Message : e.GetType().Name;
            Console.Error.WriteLine("FAIL 5hSmoo tray startup: " + detail);
        }
        return exit;
    }
}
