#requires -Version 7.0
# Internal to smoke_windows.ps1 after ZIP verification. No PID, HWND or arbitrary executable parameter.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Check ($IsWindows -and $envMap.QWS_REQUIRE_FAKE -ceq '1' -and $envMap.QWS_CODEX -ceq $fake -and
    $gui -ceq (Join-Path $pkg '5hSmoo.exe')) 'Native window acceptance needs the isolated package and synthetic provider.'

# Only message this invocation's own no-argument GUI and its children. Never move the system
# cursor, inject global input, inspect the shell/tray, or operate the production Startup switch.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
public sealed class SmooTestWindow {
    delegate bool Visit(IntPtr w, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, Visit fn, IntPtr unused);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr w);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr w, uint cmd);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr w, int id);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)] static extern int GetClassNameW(IntPtr w, StringBuilder buf, int size);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)] static extern IntPtr SendMessageTimeoutW(IntPtr w, uint msg, UIntPtr size, [Out] StringBuilder buf, uint flags, uint ms, out UIntPtr result);
    [DllImport("user32.dll", ExactSpelling=true)] static extern bool PostMessageW(IntPtr w, uint msg, IntPtr wp, IntPtr lp);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr w, out Rect r);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w, out Rect r);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr w);
    [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr w);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll", ExactSpelling=true)] static extern IntPtr SendMessageTimeoutW(IntPtr w, uint msg, UIntPtr wp, IntPtr lp, uint flags, uint ms, out UIntPtr result);
    readonly Process child; readonly IntPtr main;
    public SmooTestWindow(Process child) { this.child = child; this.main = child.MainWindowHandle; }
    bool Own(IntPtr w) => w != IntPtr.Zero && !child.HasExited && GetWindowThreadProcessId(w, out var p) != 0 && p == child.Id;
    static string Class(IntPtr w) { var b = new StringBuilder(256); GetClassNameW(w, b, b.Capacity); return b.ToString(); }
    static string Text(IntPtr w) {
        var b = new StringBuilder(512);
        return SendMessageTimeoutW(w, 0x000D, (UIntPtr)b.Capacity, b, 2, 150, out _) != IntPtr.Zero ? b.ToString() : "";
    }
    List<IntPtr> Children(IntPtr parent) {
        var list = new List<IntPtr>();
        if (Own(parent)) EnumChildWindows(parent, (w, _) => { if (Own(w) && IsWindowVisible(w)) list.Add(w); return true; }, IntPtr.Zero);
        return list;
    }
    public string Captions() => string.Join("\n", Children(main).Select(Text));
    IntPtr Button(string caption) => Own(main) && IsWindowEnabled(main) ? Children(main).FirstOrDefault(w =>
        Class(w).IndexOf(".BUTTON.", StringComparison.OrdinalIgnoreCase) >= 0 && IsWindowEnabled(w) && Text(w) == caption) : IntPtr.Zero;
    public bool Ready(string caption) => Own(Button(caption));
    public bool Click(string caption) {
        // An accidental caption substitution cannot toggle authorizations or login registration.
        if (!(new[]{"刷新额度","填入默认排程","按工作时段推荐","撤销推荐","预览草稿","保存预览","保存","还原","重新载入","开窗＋继续","新建方案","取消草稿","自动开窗","每次开窗","自动延迟"}).Contains(caption)) return false;
        var button = Button(caption);
        return Own(button) && PostMessageW(button, 0x00F5, IntPtr.Zero, IntPtr.Zero); // BM_CLICK, async: save opens a modal loop
    }
    IntPtr Tabs() => Children(main).SingleOrDefault(w => Class(w).IndexOf("SysTabControl32", StringComparison.OrdinalIgnoreCase) >= 0);
    static int Query(IntPtr w, uint msg) => SendMessageTimeoutW(w, msg, UIntPtr.Zero, IntPtr.Zero, 2, 200, out var n) != IntPtr.Zero ? unchecked((int)n.ToUInt32()) : -1;
    public bool OnPage(int index) {
        var tabs = Tabs();
        return Own(tabs) && Query(tabs, 0x1304) == 2 && Query(tabs, 0x130B) == index && // TCM_GETITEMCOUNT / GETCURSEL
            Children(tabs).Any(w => index == 0 ? Text(w) == "概览" : Text(w) == "开窗" || Text(w) == "计划"); // actual visible TabPage
    }
    public bool ToPlan() {
        var tabs = Tabs();
        // Unlike TCM_SETCURSEL, SETCURFOCUS on ordinary tabs notifies WinForms (TCN_SELCHANGE).
        return Own(tabs) && OnPage(0) && PostMessageW(tabs, 0x1330, (IntPtr)1, IntPtr.Zero);
    }
    public bool SettingsInOrder(bool modes) {
        int bottom = int.MinValue;
        var buttons = Children(main).Where(w => Class(w).IndexOf(".BUTTON.", StringComparison.OrdinalIgnoreCase) >= 0).ToArray();
        var names = modes ? new[]{"接电时防止自动睡眠", "开机自动启动"} : new[]{"接电时防止自动睡眠", "开机自动启动", "开窗时可自动继续"};
        foreach (var name in names) {
            var w = buttons.SingleOrDefault(b => Text(b).StartsWith(name + "：", StringComparison.Ordinal));
            if (!Own(w) || !GetWindowRect(w, out var r) || r.Top < bottom || r.Bottom <= r.Top) return false;
            bottom = r.Bottom;
        }
        return !buttons.Any(b => new[]{"开启自动开窗", "关闭自动开窗", "启用"}.Contains(Text(b)));
    }
    public bool Timeline(bool workLane, int fromMinute, int toMinute) {
        const string name = "24 小时排程时间轴";
        var w = Children(main).SingleOrDefault(item => Text(item) == name);
        if (!Own(w) || !IsWindowEnabled(w) || !OnPage(1) || fromMinute < 0 || toMinute < 0 || fromMinute >= 1440 || toMinute >= 1440) return false;
        // Calculate in the control's native client pixels, including on scaled monitors.
        var old = SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(w));
        try {
            if (!GetClientRect(w, out var r)) return false;
            double scale = GetDpiForWindow(w) / 96.0;
            int left = (int)Math.Round(44 * scale), width = r.Right - left - (int)Math.Round(12 * scale);
            int y = (int)Math.Round((workLane ? 84 : 34) * scale);
            if (scale <= 0 || width < 120 || y >= r.Bottom) return false;
            IntPtr Point(int m) => (IntPtr)((y << 16) | (left + (int)Math.Round(width * m / 1440.0)));
            return PostMessageW(w, 0x0201, (IntPtr)1, Point(fromMinute)) &&
                (fromMinute == toMinute || PostMessageW(w, 0x0200, (IntPtr)1, Point(toMinute))) &&
                PostMessageW(w, 0x0202, IntPtr.Zero, Point(toMinute)); // WM_LBUTTONDOWN, optional drag, WM_LBUTTONUP
        } finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
    }
    public bool Answer(int id) {
        if (!Own(main) || IsWindowEnabled(main) || (id != 6 && id != 7)) return false;
        var dialog = GetWindow(main, 6); // GW_ENABLEDPOPUP; GW_OWNER below must be this exact main form
        if (!Own(dialog) || GetWindow(dialog, 4) != main || Class(dialog) != "#32770" || Text(dialog) != "5hSmoo · 确认" ||
            !Children(dialog).Any(w => Text(w).Contains("将此预览保存到本机"))) return false;
        var button = GetDlgItem(dialog, id);
        return Own(button) && Class(button) == "Button" && IsWindowEnabled(button) &&
            PostMessageW(dialog, 0x0111, (IntPtr)id, button); // WM_COMMAND / BN_CLICKED, IDYES or IDNO
    }
}
'@

function Wait-UI([scriptblock]$Condition) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $desktop.Process.HasExited -and $clock.Elapsed.TotalSeconds -lt 40) {
        $result = & $Condition
        if ($result) { return $result }
        Start-Sleep -Milliseconds 120
    }
    throw "WinForms [$phase]: window exited or expected state timed out."
}
function Get-TestWindow {
    Wait-UI {
        $desktop.Process.Refresh()
        if ($desktop.Process.MainWindowHandle -ne [IntPtr]::Zero -and $desktop.Process.MainWindowTitle -ceq '5hSmoo · 额度与日程') {
            Check ($children.Contains($desktop.Process) -and $desktop.Process.StartInfo.FileName -ceq $gui -and
                $desktop.Process.StartInfo.ArgumentList.Count -eq 0) 'Refusing a window outside this no-argument test launch.'
            [SmooTestWindow]::new($desktop.Process)
        }
    }
}
function Wait-Captions([string[]]$Parts) {
    $null = Wait-UI {
        $text = $ui.Captions()
        foreach ($part in $Parts) { if (-not $text.Contains($part)) { return $false } }
        return $true
    }
}
function Press([string]$Button) { $null = Wait-UI { $ui.Click($Button) } }
function Open-PlanPage {
    $null = Wait-UI { $ui.OnPage(0) -and $ui.SettingsInOrder($hasOpeningModes) }
    Check (-not $ui.Ready('预览草稿')) 'Plan controls should not appear on Overview.'
    $null = Wait-UI { $ui.ToPlan() }
    $null = Wait-UI { $ui.OnPage(1) -and $ui.Ready('预览草稿') }
    Wait-Captions @('24 小时排程时间轴')
    Check (-not $ui.Ready('刷新额度')) 'Overview controls should not appear on Plan.'
}
function Assert-State([string]$ExpectedTrace, [string]$ExpectedHash) {
    if ((Calls) -cne $ExpectedTrace) { throw "WinForms [$phase]: unexpected provider calls." }
    if ((Get-FileHash -LiteralPath $config).Hash -cne $ExpectedHash) { throw "WinForms [$phase]: unexpected config write." }
}
function Close-Desktop {
    if (-not $desktop.Process.CloseMainWindow()) { throw "WinForms [$phase]: close was not accepted." }
    $closed = Receive-Run $desktop 12
    if ($closed.Code -ne 0 -or $closed.Text -or $closed.ErrorText) { throw "WinForms [$phase]: unclean exit." }
}

$saveButton = if ($hasOpeningModes) { '保存' } else { '保存预览' }
$cancelButton = if ($hasOpeningModes) { '还原' } else { '取消草稿' }
$phase = 'offline launch'
$initialTrace = Calls; $afterRefresh = $initialTrace + $okTrace; $initialHash = (Get-FileHash -LiteralPath $config).Hash
$revision = 2; $savedRevision = $revision + 1
$offlineText = '尚无本机读数'; $name = '烟测 Plan'
$times = '05:00,10:00,15:00,20:00'; $resets = '10:00,15:00,20:00,01:00'
$pairs = @('05:00 → 10:00', '10:00 → 15:00', '15:00 → 20:00', '20:00 → 次日 01:00')
$desktop = Start-Isolated $gui; $ui = Get-TestWindow
Wait-Captions @($offlineText, $name, "本机修订 $revision")
Assert-State $initialTrace $initialHash

$phase = 'manual quota refresh'
Press '刷新额度'
$null = Wait-UI {
    $text = $ui.Captions()
    $text.Contains('实时读数') -and $text -cmatch '已用 37[.,]5% · 5 小时窗' -and $text.Contains('已用 61% · 7 天窗')
}
Assert-State $afterRefresh $initialHash

$phase = 'default draft and preview'
if ($hasScheduleParity) { Open-PlanPage }
if ($hasOpeningModes) {
    Wait-Captions @('开窗方式','定时开窗','沿用旧版','错过开窗时','指定标记点')
    Press '自动开窗'; Wait-Captions @('无需打开 Codex','未保存 · 仍按原设置运行')
    Check (-not $ui.Ready('填入默认排程')) 'Automatic mode should hide the schedule editor.'
    Press '预览草稿'; Wait-Captions @("已预览修订 $revision",'电脑醒着时')
    Assert-State $afterRefresh $initialHash
    Press $cancelButton; Wait-Captions @('已取消草稿','24 小时排程时间轴')
}
Press '填入默认排程'; Wait-Captions @('默认排程已填入草稿，尚未保存')
Assert-State $afterRefresh $initialHash
if ($hasScheduleParity) {
    $phase = 'native timeline: move work, add an opening, select a different opening for continuation'
    $null = Wait-UI { $ui.Timeline($true, 600, 540) } # drag 10:00→09:00 inside the 08:00–12:00 block
    Wait-Captions @('07:00-11:00')
    $null = Wait-UI { $ui.Timeline($false, 120, 120) }; Wait-Captions @('02:00 · 仅开窗')
    $null = Wait-UI { $ui.Timeline($false, 1200, 1200) }; Wait-Captions @('20:00 · 仅开窗')
    Press '开窗＋继续'; Wait-Captions @('20:00 · 开窗＋继续')
    Assert-State $afterRefresh $initialHash
    $phase = 'recommend and undo without committing changes'
    Press '按工作时段推荐'; Wait-Captions @('工作时段推荐已填入草稿'); Assert-State $afterRefresh $initialHash
    Press '撤销推荐'; Wait-Captions @('已撤销推荐', '02:00', '07:00-11:00'); Assert-State $afterRefresh $initialHash
    $times = '02:00,' + $times; $resets = '07:00,' + $resets
    $pairs[3] += '（可续跑）'; $pairs += '02:00 → 07:00'
}
$phase = 'preview without write'
Press '预览草稿'; Wait-Captions (@("已预览修订 $revision 的草稿，尚未保存") + $pairs)
if ($hasScheduleParity) { Wait-Captions @('相隔不到五小时') } # 02:00 and 05:00: informative, never a save blocker
Assert-State $afterRefresh $initialHash

$phase = 'decline save'
Press $saveButton; $null = Wait-UI { $ui.Answer(7) }
$null = Wait-UI { $ui.Ready($saveButton) } # modal closed; preview still available
Assert-State $afterRefresh $initialHash

$phase = 'confirm save and independent CLI readback'
Press $saveButton; $null = Wait-UI { $ui.Answer(6) }
Wait-Captions (@('已保存到本机', "本机修订 $savedRevision") + $pairs)
$plan = Run-Cli @('plan', 'show')
$active = @($plan.profiles | Where-Object { $_.id -ceq $plan.activeProfileID })
if ($plan.revision -ne $savedRevision -or $active.Count -ne 1 -or $active[0].name -cne $name -or
    ($active[0].openingTimes -join ',') -cne $times -or ($plan.windows.start -join ',') -cne $times -or
    ($plan.windows.refresh -join ',') -cne $resets) { throw "WinForms [$phase]: wrong persisted plan." }
$savedHash = (Get-FileHash -LiteralPath $config).Hash
if ($hasScheduleParity) {
    $blocks = ($active[0].workBlocks | ForEach-Object { $_.start + '-' + $_.end }) -join ','
    Check ($blocks -ceq '07:00-11:00,13:00-18:00,18:00-23:00' -and ($active[0].continueAt -join ',') -ceq '20:00' -and
        $plan.openingEnabled -is [bool] -and -not $plan.openingEnabled -and $plan.continuationEnabled -is [bool] -and -not $plan.continuationEnabled) 'Wrong work range/marker or a draft granted sending permission.'
    if ($hasOpeningModes) {
        Check ($plan.opening.mode -ceq 'scheduled' -and $plan.opening.missed -ceq 'skip' -and -not $plan.opening.everyScheduled) 'Legacy edit unexpectedly broadened sending.'
        Press '每次开窗'; Wait-Captions @('原标记（已保留）')
        Press '自动延迟'; Press '预览草稿'; Wait-Captions @('自动延迟，符合条件时补开','05:00 → 10:00（可续跑）')
        Assert-State $afterRefresh $savedHash
        Press $cancelButton; Wait-Captions (@('已取消草稿') + $pairs)
    }
    Press '重新载入'; Wait-Captions (@('当前为本机计划', '07:00-11:00', "本机修订 $savedRevision") + $pairs)
}
Close-Desktop; Assert-State $afterRefresh $savedHash

$phase = 'offline relaunch'
$desktop = Start-Isolated $gui; $ui = Get-TestWindow
Wait-Captions @($offlineText, $name, "本机修订 $savedRevision")
if ($hasScheduleParity) { Open-PlanPage }
Wait-Captions $pairs
if ($hasNamedPlans) {
    $phase = 'cancel new named draft and restore saved plan'
    Press '新建方案'; Wait-Captions @('新建草稿', '新方案')
    Press '填入默认排程'; Wait-Captions @('默认排程已填入草稿')
    Press '预览草稿'; Wait-Captions @("已预览修订 $savedRevision 的草稿")
    Assert-State $afterRefresh $savedHash
    Press $cancelButton; Wait-Captions (@('已取消草稿', $name, '07:00-11:00') + $pairs)
    Check (-not $ui.Ready($saveButton)) 'Cancelled draft still saveable.'
    Assert-State $afterRefresh $savedHash
    $phase = 'create independent plan only on confirmed save'
    Press '新建方案'; Wait-Captions @('新建草稿', '新方案')
    Press '填入默认排程'; Wait-Captions @('默认排程已填入草稿')
    Press '预览草稿'; Wait-Captions @("已预览修订 $savedRevision 的草稿")
    Assert-State $afterRefresh $savedHash
    Press $saveButton; $null = Wait-UI { $ui.Answer(6) }
    Wait-Captions @('已保存到本机', "本机修订 $($savedRevision + 1)")
    $created = Run-Cli @('plan','show')
    $old = @($created.profiles | Where-Object { $_.id -ceq $plan.activeProfileID })
    $new = @($created.profiles | Where-Object { $_.id -ceq $created.activeProfileID })
    Check ($created.profiles.Count -eq 2 -and $old.Count -eq 1 -and $new.Count -eq 1 -and $old[0].name -ceq $name -and
        ($old[0].openingTimes -join ',') -ceq $times -and ($old[0].continueAt -join ',') -ceq '20:00' -and
        $new[0].name -ceq '新方案' -and $new[0].continueAt.Count -eq 0 -and -not $created.openingEnabled -and -not $created.continuationEnabled) 'New plan replaced old plan, inherited marks or changed grants.'
    $savedHash = (Get-FileHash -LiteralPath $config).Hash
}
Close-Desktop; Assert-State $afterRefresh $savedHash
Write-Host 'PASS production WinForms: offline launch/relaunch, one manual read, real preview, decline without write, confirmed save +1 and exact packaged CLI readback.'
if ($hasScheduleParity) { Write-Host 'PASS native Overview/Plan, settings order, timeline drag/add/select/continue, reversible recommendation and reload without granting or sending.' }
