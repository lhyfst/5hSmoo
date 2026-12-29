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
        internal int Revision, Writes, Calls;
        internal bool NoQuota;
        internal string LastEdit = "";
        internal async Task<string> Run(string[] args, CancellationToken token)
        {
            ++Calls; await Task.Yield(); token.ThrowIfCancellationRequested();
            if (args.SequenceEqual(["status", "--offline", "--json"]) || NoQuota && args.SequenceEqual(["status", "--json"]))
                return """{"source":"none","reading":null,"readError":"synthetic-private","automation":{"canSend":false}}""";
            if (args.SequenceEqual(["status", "--json"]))
                return """{"source":"live","reading":{"short":{"usedPercent":37.5,"windowMinutes":300,"resetsAt":"2030-01-02T03:04:00Z"},"weekly":null},"readError":null,"automation":{"canSend":false}}""";
            if (args.SequenceEqual(["plan", "show", "--json"]))
                return JsonSerializer.Serialize(new { revision = Revision, profiles = Array.Empty<object>(), activeProfileID = (string?)null, windows = Array.Empty<object>() });
            Check(args is ["plan", "preview" or "apply", "--blocks", Draft.DefaultBlocks, "--open", Draft.DefaultOpenings,
                "--expect-revision", _, "--json"], "unexpected command or changed draft");
            LastEdit = string.Join(' ', args);
            if (!int.TryParse(args[7], out int expected) || expected != Revision) throw new UiError("计划已在别处修改。请重新载入。", true);
            bool applied = args[1] == "apply";
            if (applied) { ++Revision; ++Writes; }
            var profile = new { id = "test", name = "离线示例", openingTimes = Draft.DefaultOpenings.Split(','),
                workBlocks = Draft.DefaultBlocks.Split(',').Select(b => new { start = b[..5], end = b[6..] }) };
            return JsonSerializer.Serialize(new { revision = Revision, applied, profile,
                windows = new[] { new { start = "05:00", refresh = "10:00" }, new { start = "20:00", refresh = "01:00" } } });
        }
    }

    public static int Run()
    {
        int exit = 1;
        try {
            var data = new Fixture(); bool consent = false;
            using var form = new MainForm(new Client(data.Run), _ => consent, testing: true) { ShowInTaskbar = false, Opacity = 0 };
            form.Shown += async (_, _) => {
                try {
                    Check(form.HasLayout && !form.State.canSave, "main layout and initial controls");
                    var missing = LocalCli.QuotaUnavailable("""{"error":{"code":"codex.unavailable","message":"synthetic-private"}}""").Message;
                    Check(missing.Contains("QWS_CODEX") && !missing.Contains("synthetic-private"), "actionable missing runtime without provider text");
                    await form.RefreshQuota(true);
                    Check(form.State.quota.Contains("尚无") && !form.State.quota.Contains("synthetic"), "offline quota fallback");
                    await form.RefreshQuota(false);
                    Check(form.State.shortText.Contains("37") && form.State.quota.Contains("实时"), "live quota JSON");
                    data.NoQuota = true; await form.RefreshQuota(false);
                    Check(!form.State.shortText.Contains("37") && form.State.quota.Contains("不可用"), "failed read clears previous quota");
                    await form.LoadPlan(); int calls = data.Calls;
                    Check(form.State.canPreview && !form.State.canSave, "load empty plan");
                    form.FillDefault();
                    Check(Draft.Parse(form.State.blocks, form.State.openings) == Draft.Standard && data.Calls == calls, "defaults only edit the draft");
                    var valid = Draft.Parse("22:00-24:00\n00:00-02:00", ""); Check(valid.Openings == "none", "empty list and midnight");
                    try { Draft.Parse("08:00-13:00,12:00-15:00", ""); throw new InvalidOperationException("overlap accepted"); } catch (UiError) { }
                    await form.PreviewPlan();
                    Check(form.State.canSave && form.State.windows.Contains("次日 01:00") && data.Writes == 0, "preview with next-day reset");
                    await form.SavePlan(); Check(data.Writes == 0 && form.State.canSave, "cancel makes no writes");
                    form.FillDefault(); Check(!form.State.canSave, "edits invalidate preview");
                    await form.PreviewPlan(); consent = true; data.Revision = 1;
                    await form.SavePlan();
                    Check(!form.State.canSave && !form.State.canPreview && form.State.note.Contains("重新载入") && data.Writes == 0, "stale guarded apply");
                    await form.LoadPlan(); form.FillDefault(); await form.PreviewPlan(); await form.SavePlan();
                    Check(data.Writes == 1 && data.LastEdit.EndsWith("--expect-revision 1 --json") &&
                        !form.State.canSave && form.State.note.Contains("已保存"), "fresh confirmed save");
                    Console.WriteLine("PASS 5hSmoo tray: native layout, quota, default plan, preview, cancel, conflict and save"); exit = 0;
                } catch (Exception e) { Console.Error.WriteLine("FAIL 5hSmoo tray self-test: " + e.Message); }
                finally { consent = true; form.Close(); }
            };
            Application.Run(form);
        } catch (Exception e) { Console.Error.WriteLine("FAIL 5hSmoo tray startup: " + e.GetType().Name); }
        return exit;
    }
}
