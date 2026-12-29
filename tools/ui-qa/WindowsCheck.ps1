#requires -Version 7.0
# Run from smoke_windows.ps1: it owns the isolated profile, fixture and child cleanup.
param(
    [Parameter(Mandatory)][scriptblock]$StartDesktop, [Parameter(Mandatory)][scriptblock]$FinishDesktop,
    [Parameter(Mandatory)][scriptblock]$ShowPlan, [Parameter(Mandatory)][scriptblock]$Trace,
    [Parameter(Mandatory)][string]$Config, [Parameter(Mandatory)][string]$ReadTrace
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $IsWindows) { throw 'Windows is required for the native window check.' }

# No desktop-wide enumeration, simulated keyboard/mouse input, or focus changes. BM_CLICK
# goes to a WinForms Button; the owned native MessageBox receives its own button's command.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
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
    readonly int pid; readonly IntPtr main;
    public SmooTestWindow(int pid, IntPtr main) { this.pid = pid; this.main = main; }
    bool Own(IntPtr w) => w != IntPtr.Zero && GetWindowThreadProcessId(w, out var p) != 0 && p == pid;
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
        var button = Button(caption);
        return Own(button) && PostMessageW(button, 0x00F5, IntPtr.Zero, IntPtr.Zero); // BM_CLICK, async: save opens a modal loop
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
            [SmooTestWindow]::new($desktop.Process.Id, $desktop.Process.MainWindowHandle)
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
function Assert-State([string]$ExpectedTrace, [string]$ExpectedHash) {
    if ((& $Trace) -cne $ExpectedTrace) { throw "WinForms [$phase]: unexpected provider calls." }
    if ((Get-FileHash -LiteralPath $Config).Hash -cne $ExpectedHash) { throw "WinForms [$phase]: unexpected config write." }
}
function Close-Desktop {
    if (-not $desktop.Process.CloseMainWindow()) { throw "WinForms [$phase]: close was not accepted." }
    $closed = & $FinishDesktop $desktop
    if ($closed.Code -ne 0 -or $closed.Text -or $closed.ErrorText) { throw "WinForms [$phase]: unclean exit." }
}

$phase = 'offline launch'
$initialTrace = & $Trace; $afterRefresh = $initialTrace + $ReadTrace; $initialHash = (Get-FileHash -LiteralPath $Config).Hash
$revision = 2; $savedRevision = $revision + 1
$offlineText = '尚无本机读数'; $name = '烟测 Plan'
$pairs = @('05:00 → 10:00', '10:00 → 15:00', '15:00 → 20:00', '20:00 → 次日 01:00')
$desktop = & $StartDesktop; $ui = Get-TestWindow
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
Press '填入默认排程'; Wait-Captions @('默认排程已填入草稿，尚未保存')
Assert-State $afterRefresh $initialHash
Press '预览草稿'; Wait-Captions (@("已预览修订 $revision 的草稿，尚未保存") + $pairs)
Assert-State $afterRefresh $initialHash

$phase = 'decline save'
Press '保存预览'; $null = Wait-UI { $ui.Answer(7) }
$null = Wait-UI { $ui.Ready('保存预览') } # modal closed; preview still available
Assert-State $afterRefresh $initialHash

$phase = 'confirm save and independent CLI readback'
Press '保存预览'; $null = Wait-UI { $ui.Answer(6) }
Wait-Captions (@('已保存到本机', "本机修订 $savedRevision") + $pairs)
$plan = & $ShowPlan
$active = @($plan.profiles | Where-Object { $_.id -ceq $plan.activeProfileID })
$times = '05:00,10:00,15:00,20:00'
if ($plan.revision -ne $savedRevision -or $active.Count -ne 1 -or $active[0].name -cne $name -or
    ($active[0].openingTimes -join ',') -cne $times -or ($plan.windows.start -join ',') -cne $times -or
    ($plan.windows.refresh -join ',') -cne '10:00,15:00,20:00,01:00') { throw "WinForms [$phase]: wrong persisted plan." }
$savedHash = (Get-FileHash -LiteralPath $Config).Hash
Close-Desktop; Assert-State $afterRefresh $savedHash

$phase = 'offline relaunch'
$desktop = & $StartDesktop; $ui = Get-TestWindow
Wait-Captions (@($offlineText, $name, "本机修订 $savedRevision") + $pairs)
Close-Desktop; Assert-State $afterRefresh $savedHash
Write-Host 'PASS production WinForms: offline launch/relaunch, one manual read, real preview, decline without write, confirmed save +1 and all four openings.'
