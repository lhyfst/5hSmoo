using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Smoo.Tray;

internal sealed class UiError(string message, bool conflict = false) : Exception(message)
{
    public bool Conflict { get; } = conflict;
}

internal static class LocalCli
{
    // Only the packaged sibling executable is trusted; neither cwd nor PATH is consulted.
    public static Task<string> Run(string[] arguments, CancellationToken stop) =>
        Task.Run(() => RunProcess(arguments, stop), stop);

    internal static ProcessStartInfo StartInfo(string[] arguments)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "smoo.exe");
        if (!File.Exists(path)) throw new UiError("未找到同目录的 smoo.exe，请完整解压 Windows 安装包。");
        var info = new ProcessStartInfo(path) {
            WorkingDirectory = AppContext.BaseDirectory, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        foreach (var arg in arguments) info.ArgumentList.Add(arg);
        return info;
    }

    private static async Task<string> RunProcess(string[] arguments, CancellationToken stop)
    {
        using var child = new Process { StartInfo = StartInfo(arguments) };
        stop.ThrowIfCancellationRequested();
        if (!child.Start()) throw new UiError("无法启动随包的 smoo.exe。");
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limit.CancelAfter(TimeSpan.FromSeconds(20));
        using var cleanup = limit.Token.Register(() => {
            try { child.Kill(entireProcessTree: true); } catch (Exception) { /* Already exited or terminating. */ }
        });
        try {
            var output = Drain(child.StandardOutput, true, limit.Token);
            var errors = Drain(child.StandardError, false, limit.Token);
            await Task.WhenAll(output, errors, child.WaitForExitAsync(limit.Token)).WaitAsync(limit.Token);
            if (child.ExitCode == 3 && arguments[0] is "plan" or "profile" or "automation" or "continue" or "settings")
                throw new UiError("本机设置已在别处修改。请重新载入，核对计划和授权后重试。", conflict: true);
            if (child.ExitCode == 4 && arguments[0] == "status")
                throw QuotaUnavailable(await output);
            if (child.ExitCode == 2 && arguments[0] == "plan") {
                switch (ErrorCode(await output)) {
                    case "plan.invalid_name": throw new UiError("方案名称不能为空或含控制字符。");
                    case "plan.duplicate_name": throw new UiError("方案名称已存在，请换个名称。");
                }
            }
            if (child.ExitCode != 0)
                throw new UiError("命令未成功。请检查本机计划设置后重试。");
            return await output;
        } catch (Exception) when (limit.IsCancellationRequested && !stop.IsCancellationRequested) {
            throw new UiError("读取或保存超时；请稍后重试。");
        }
    }

    private static string? ErrorCode(string json)
    {
        try {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("error", out var e) &&
                e.ValueKind == JsonValueKind.Object && e.TryGetProperty("code", out var c) && c.ValueKind == JsonValueKind.String)
                return c.GetString();
        } catch (JsonException) { }
        return null;
    }

    internal static UiError QuotaUnavailable(string json)
    {
        return new UiError(ErrorCode(json) switch {
            "codex.unavailable" => "未找到 Codex。请安装 Codex CLI，或将 QWS_CODEX 设为可信 codex.exe 的完整路径，再重新打开 5hSmoo。",
            "codex.read_failed" => "无法读取实时额度。请确认 Codex 已登录，再点「刷新额度」。",
            "codex.no_quota" => "Codex 没有返回可显示的额度窗口。",
            "config.unavailable" => "无法读取本机配置；未启动 Codex。请检查计划目录是否可访问。",
            _ => "额度暂不可用，此次没有取得实时读数。"
        });
    }

    private static async Task<string> Drain(StreamReader reader, bool keep, CancellationToken token)
    {
        // Drain both pipes concurrently, never retain diagnostics, and cap untrusted JSON.
        const int cap = 1024 * 1024;
        var buf = new char[4096];
        var text = new StringBuilder();
        var oversized = false;
        int count;
        while ((count = await reader.ReadAsync(buf.AsMemory(), token)) != 0) {
            if (!keep || oversized) continue;
            if (text.Length + count > cap) oversized = true;
            else text.Append(buf, 0, count);
        }
        if (oversized) throw new UiError("CLI 返回的内容过大，无法显示。");
        return text.ToString();
    }
}

internal sealed record Quota(double? UsedPercent, int? WindowMinutes, DateTimeOffset? ResetsAt);
internal sealed record Reading(Quota? Short, Quota? Weekly);
internal sealed record Status(string Source, JsonElement ReadError, Reading? Reading);
internal sealed record WorkBlock(string Start, string End);
internal sealed record Profile(string Id, string Name, string[] OpeningTimes, WorkBlock[] WorkBlocks, [property: JsonRequired] string[] ContinueAt);
internal sealed record Window(string Start, string Refresh);
internal sealed record Opening([property: JsonRequired] string Mode, [property: JsonRequired] bool Configured,
    [property: JsonRequired] string Missed, [property: JsonRequired] bool Restricted,
    [property: JsonRequired] string Start, [property: JsonRequired] string End,
    [property: JsonRequired] bool EveryScheduled, [property: JsonRequired] bool AllowDelayedContinuation)
{
    internal static readonly Opening Legacy = new("scheduled", false, "skip", false, "22:00", "06:00", false, false);
    internal bool Automatic => Mode == "automatic";
    internal string Title => Automatic ? "自动开窗" : "定时开窗";
    internal string Hours => Restricted ? $"{Start}-{End}" : "all";
    internal string Summary => Automatic
        ? "电脑醒着时，额度恢复后自动开窗。续跑时段：" + (Restricted ? Hours : "全天")
        : "错过开窗时：" + (Missed == "delay" ? "自动延迟，符合条件时补开" : "跳过") +
          "。续跑范围：" + (EveryScheduled ? "每次开窗" : "指定标记点") + (AllowDelayedContinuation ? "（含延迟开窗）" : "");
}
internal sealed record Permissions([property: JsonRequired] int Revision, [property: JsonRequired] bool OpeningEnabled,
    [property: JsonRequired] bool ContinuationEnabled, [property: JsonRequired] Opening Opening);
internal sealed record PowerSetting([property: JsonRequired] int Revision, [property: JsonRequired] bool KeepAwakeOnAC,
    [property: JsonRequired] bool OpeningEnabled, [property: JsonRequired] bool ContinuationEnabled);
internal sealed record Plan([property: JsonRequired] int Revision, [property: JsonRequired] string? ActiveProfileID, Profile[] Profiles, Window[] Windows,
    [property: JsonRequired] bool OpeningEnabled, [property: JsonRequired] bool ContinuationEnabled, [property: JsonRequired] bool KeepAwakeOnAC,
    [property: JsonRequired] Opening Opening, [property: JsonRequired] bool RecommendAutomatic);
internal sealed record PlanNote(string Code, string Message);
internal sealed record Change([property: JsonRequired] int Revision, [property: JsonRequired] bool Applied, Profile? Profile, Window[] Windows,
    PlanNote[]? Notes = null, Opening? Opening = null, bool? ContinuationEnabled = null, bool? OpeningEnabled = null);

internal sealed record PlanEdit(Draft Draft, string Name, bool Create, string? ProfileID, Opening Opening, bool Continue, bool Enabled);
internal sealed record Draft(string Blocks, string Openings, string ContinueAt)
{
    public const string DefaultBlocks = "08:00-12:00,13:00-18:00,18:00-23:00";
    public const string DefaultOpenings = "05:00,10:00,15:00,20:00";
    public static readonly Draft Standard = new(DefaultBlocks, DefaultOpenings, "none");

    public static Draft FromProfile(Profile? profile) => profile == null ? new("none", "none", "none") :
        Parse(string.Join(',', profile.WorkBlocks.Select(b => b.Start + "-" + b.End)), string.Join(',', profile.OpeningTimes),
            string.Join(',', profile.ContinueAt));

    public static string Lines(string value) => value == "none" ? "" : value.Replace(",", Environment.NewLine);
    internal static string[] Items(string text) => text.Split(['\r', '\n', ',', '，', '、'],
        StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
    private static string List(string[] items) => items.Length == 0 ? "none" : string.Join(',', items);
    private static int Minute(string s, bool end = false)
    {
        if (end && s == "24:00") return 1440;
        if (!TimeOnly.TryParseExact(s, "HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out var t))
            throw new UiError("请用 24 小时制 HH:mm，如 08:00；24:00 只能用作结束时间。");
        return t.Hour * 60 + t.Minute;
    }
    public static Draft Parse(string blocks, string openings, string continueAt)
    {
        var b = Items(blocks.Replace('–', '-'));
        var o = Items(openings);
        var c = Items(continueAt);
        var ranges = new List<(int Start, int End)>();
        foreach (var block in b) {
            var pair = block.Split('-');
            if (pair.Length != 2) throw new UiError("工作时段应为 HH:mm-HH:mm，如 08:00-12:00。");
            var start = Minute(pair[0]);
            var end = Minute(pair[1], end: true);
            if (start >= end) throw new UiError("结束时间须晚于开始；跨午夜时请拆为两段。");
            if (ranges.Any(r => r.Start < end && start < r.End)) throw new UiError("工作时段不能重叠。");
            ranges.Add((start, end));
        }
        if (o.Select(t => Minute(t)).Distinct().Count() != o.Length) throw new UiError("开窗时刻不能重复。");
        if (c.Select(t => Minute(t)).Distinct().Count() != c.Length) throw new UiError("续跑时刻不能重复。");
        if (c.Except(o, StringComparer.Ordinal).Any()) throw new UiError("续跑时刻必须是左侧已列出的计划开窗时刻；不需要时请留空。");
        return new(List(b), List(o), List(c));
    }
}

internal sealed class Client(Func<string[], CancellationToken, Task<string>> run)
{
    private static readonly JsonSerializerOptions Json = new() { PropertyNameCaseInsensitive = true };
    private async Task<T> Read<T>(string[] args, CancellationToken stop) where T : class
        => JsonSerializer.Deserialize<T>(await run(args, stop), Json) ?? throw new JsonException();
    public Task<Status> Status(bool offline, CancellationToken stop) => Read<Status>(
        offline ? ["status", "--offline", "--json"] : ["status", "--json"], stop);

    public Task<Plan> Show(CancellationToken stop) => ReadPlan(["plan", "show", "--json"], stop);

    private async Task<Plan> ReadPlan(string[] args, CancellationToken stop)
    {
        var plan = await Read<Plan>(args, stop);
        if (plan.Revision < 0 || plan.Profiles == null || plan.Windows == null || plan.Opening == null ||
            plan.Opening.Mode is not ("automatic" or "scheduled") || plan.Opening.Missed is not ("delay" or "skip") ||
            plan.RecommendAutomatic && (plan.Opening.Configured || plan.OpeningEnabled || plan.ContinuationEnabled || plan.ActiveProfileID != null) ||
            plan.Profiles.Any(p => string.IsNullOrWhiteSpace(p.Id) || p.Name == null) ||
            (plan.ActiveProfileID == null ? plan.Profiles.Length != 0 : !plan.Profiles.Any(p => p.Id == plan.ActiveProfileID)))
            throw new JsonException();
        return plan;
    }

    public async Task<Permissions> Authorize(bool continuation, bool enabled, int expected, CancellationToken stop, bool automatic = false)
    {
        string[] consent = enabled ? (automatic ? ["--automatic", "--confirm"] : ["--confirm"]) : [];
        var p = await Read<Permissions>([continuation ? "continue" : "automation", enabled ? "on" : "off", .. consent,
            "--expect-revision", expected.ToString(CultureInfo.InvariantCulture), "--json"], stop);
        if (p.Revision <= expected || p.Opening == null || (continuation ? p.ContinuationEnabled : p.OpeningEnabled) != enabled) throw new JsonException();
        return p;
    }

    public async Task<PowerSetting> KeepAwake(bool enabled, int expected, CancellationToken stop)
    {
        var p = await Read<PowerSetting>(["settings", "keep-awake", enabled ? "on" : "off", "--expect-revision",
            expected.ToString(CultureInfo.InvariantCulture), "--json"], stop);
        if (p.Revision <= expected || p.KeepAwakeOnAC != enabled) throw new JsonException();
        return p;
    }

    public async Task<string[]> Recommend(string blocks, int expected, CancellationToken stop)
    {
        var p = await Read<Change>(["plan", "recommend", "--blocks", blocks, "--json"], stop);
        if (p.Applied || p.Profile?.OpeningTimes == null || p.Windows == null) throw new JsonException();
        if (p.Revision != expected) throw new UiError("本机设置已在别处修改。请重新载入后重试。", conflict: true);
        return p.Profile.OpeningTimes; // The draft, not the stored profile, owns continuation marks.
    }

    public async Task<Change> Edit(bool apply, PlanEdit edit, int expected, CancellationToken stop)
    {
        var draft = edit.Draft;
        var o = edit.Opening;
        string[] target = edit.Create ? ["--new"] : edit.ProfileID is string id ? ["--profile", id] : [];
        string[] options = o.Automatic ? ["--hours", o.Hours] : [.. target, "--name", edit.Name,
            "--blocks", draft.Blocks, "--open", draft.Openings, "--continue-at", draft.ContinueAt,
            "--missed", o.Missed, "--resume", o.EveryScheduled ? "every" : "marked"];
        var plan = await Read<Change>(["plan", apply ? "apply" : "preview", .. options,
            "--mode", o.Mode, "--continuation", edit.Continue ? "on" : "off", .. (apply ? new[] { "--confirm" } : Array.Empty<string>()),
            "--expect-revision", expected.ToString(CultureInfo.InvariantCulture), "--json"], stop);
        static bool Matches(IEnumerable<string> values, string csv) => values.Order(StringComparer.Ordinal)
            .SequenceEqual(Draft.Items(Draft.Lines(csv)).Order(StringComparer.Ordinal));
        if (plan.Applied != apply || (apply ? plan.Revision != expected + 1 : plan.Revision != expected) ||
            plan.Opening != o || plan.ContinuationEnabled != edit.Continue || plan.OpeningEnabled != edit.Enabled || plan.Windows == null)
            throw new JsonException();
        if (o.Automatic) {
            if (plan.Profile != null || plan.Windows.Length != 0) throw new JsonException();
            return plan;
        }
        if (plan.Profile?.OpeningTimes == null || plan.Profile.ContinueAt == null ||
            edit.ProfileID != null && plan.Profile.Id != edit.ProfileID ||
            string.IsNullOrWhiteSpace(plan.Profile.Id) || plan.Profile.Name != edit.Name || plan.Profile.WorkBlocks == null ||
            !Matches(plan.Profile.WorkBlocks.Select(b => b.Start + "-" + b.End), draft.Blocks) ||
            !Matches(plan.Profile.OpeningTimes, draft.Openings) || !Matches(plan.Profile.ContinueAt, draft.ContinueAt) ||
            !Matches(plan.Windows.Select(w => w.Start), draft.Openings)) throw new JsonException();
        return plan;
    }
}
