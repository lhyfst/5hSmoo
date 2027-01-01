#requires -Version 7.0
# Test the actual distribution on Windows x64; run from a checkout, not from inside the ZIP.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Archive, [switch]$Automation, [string]$SignedOutCodex)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
function Check([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
Check ($IsWindows -and [Environment]::Is64BitProcess) 'Use x64 PowerShell 7 on Windows.'

$name = '5hSmoo-Windows-x64'
$zip = (Get-Item -LiteralPath $Archive).FullName
Check ([IO.Path]::GetFileName($zip) -ceq "$name.zip") 'Unexpected archive name.'
$sidecar = [IO.File]::ReadAllText("$zip.sha256").TrimEnd("`r", "`n")
Check ($sidecar -cmatch ('\A([A-Fa-f0-9]{64})  ' + [regex]::Escape("$name.zip") + '\z')) 'Invalid checksum sidecar.'
$expectedHash = $Matches[1]
$required = @('smoo.exe', '5hSmoo.exe', 'swiftCore.dll', 'Foundation.dll', 'FoundationEssentials.dll',
    'FoundationInternationalization.dll', '_FoundationICU.dll', 'VCRUNTIME140.dll', 'LICENSE',
    'Licenses/Components.txt', 'Licenses/Swift.txt', 'Licenses/Foundation-and-FoundationICU.txt',
    'Licenses/libdispatch-and-corelibs-foundation.txt', 'Licenses/ICU-76.1.txt',
    'Licenses/dotnet-runtime-MIT.txt', 'Licenses/dotnet-LICENSE.txt', 'Licenses/dotnet-ThirdPartyNotices.txt')
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
# Keep the verified archive open (no write/delete sharing) through inspection and extraction.
$stream = [IO.File]::Open($zip, 'Open', 'Read', 'Read')
$root = Join-Path ([IO.Path]::GetTempPath()) "5hSmoo 验收 $([guid]::NewGuid().ToString('N'))"
try {
    $actual = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash
    Check ($actual -eq $expectedHash) 'ZIP SHA-256 mismatch.'
    $stream.Position = 0
    $bundle = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read, $true)
    try {
        foreach ($entry in $bundle.Entries) {
            $key = $entry.FullName
            Check ($seen.Add($key)) 'Duplicate ZIP entry.'
            Check (($entry.ExternalAttributes -band 0x400) -eq 0 -and (($entry.ExternalAttributes -shr 16) -band 0xf000) -ne 0xa000) 'Link in ZIP.'
            if ($key -ceq "$name/" -or $key -ceq "$name/Licenses/") { continue }
            Check ($key.StartsWith("$name/", [StringComparison]::Ordinal) -and $entry.Length -gt 0) 'Unexpected package layout.'
            $rel = $key.Substring($name.Length + 1)
            $runtimeDll = $rel -match '\A(?:swift(?:Core|CRT|WinSDK|Dispatch|Synchronization|Observation|Distributed|RegexBuilder|_Builtin_float|_Concurrency|_Differentiation|_RegexParser|_StringProcessing|_Volatile)|BlocksRuntime|dispatch|Foundation(?:Essentials|Internationalization|Networking|XML)?|_FoundationICU|(?:vcruntime|msvcp|concrt|vccorlib)\d+[a-z0-9_]*)\.dll\z'
            Check ($rel -in $required -or $runtimeDll) "Not on the distribution allowlist: $rel"
        }
        foreach ($rel in $required) { Check ($seen.Contains("$name/$rel")) "Missing package file: $rel" }
        # No source, test fixture, shell shim or SDK can pass the above allowlist.
        $null = New-Item -ItemType Directory -Path $root
        [IO.Compression.ZipFileExtensions]::ExtractToDirectory($bundle, $root)
    } finally { $bundle.Dispose() }
} finally { $stream.Dispose() }
Write-Host "PASS ZIP checksum and contents: $actual"

$pkg = Join-Path $root $name
$cli = Join-Path $pkg 'smoo.exe'
$gui = Join-Path $pkg '5hSmoo.exe'
$work = Join-Path $root 'empty cwd'
$profileDir = Join-Path $root '用户 profile'
$codexHome = Join-Path $profileDir '.codex'
$qws = Join-Path $profileDir 'plan home'
$temp = Join-Path $root 'temp'
$log = Join-Path $root 'fixture-calls.txt'
$fake = Join-Path $root 'synthetic codex.exe'
$sys = [Environment]::SystemDirectory
$win = [IO.Directory]::GetParent($sys).FullName
$drive = [IO.Path]::GetPathRoot($profileDir).TrimEnd('\')
$envMap = @{
    SystemRoot=$win; WINDIR=$win; SystemDrive=[IO.Path]::GetPathRoot($win).TrimEnd('\'); ComSpec=(Join-Path $sys 'cmd.exe'); PATH="$sys;$win";
    USERPROFILE=$profileDir; HOME=$profileDir; HOMEDRIVE=$drive; HOMEPATH=$profileDir.Substring($drive.Length);
    APPDATA=(Join-Path $profileDir 'AppData/Roaming'); LOCALAPPDATA=(Join-Path $profileDir 'AppData/Local');
    TEMP=$temp; TMP=$temp; DOTNET_BUNDLE_EXTRACT_BASE_DIR=(Join-Path $temp 'bundles');
    QWS_HOME=$qws; CODEX_HOME=$codexHome; QWS_REQUIRE_FAKE='1'; QWS_CODEX=$fake; QWS_LANG='en';
    QWS_FAKE_LOG=$log; QWS_FAKE_MODE='fast'
}
$children = [Collections.Generic.List[Diagnostics.Process]]::new()
function Start-Isolated([string]$Exe, [string[]]$Argv = @(), [switch]$Rpc, [switch]$Pipe, [hashtable]$Context = $envMap) {
    $info = [Diagnostics.ProcessStartInfo]::new($Exe)
    $info.UseShellExecute = $false; $info.WorkingDirectory = $work; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8; $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $info.Environment.Clear()  # Never inherit runner credentials, SDK/Swift paths, HOME, Codex settings, etc.
    foreach ($pair in $Context.GetEnumerator()) { $info.Environment[$pair.Key] = $pair.Value }
    foreach ($arg in $Argv) { $info.ArgumentList.Add($arg) }
    if ($Rpc -or $Pipe) { $info.RedirectStandardInput = $true; $info.StandardInputEncoding = [Text.UTF8Encoding]::new($false) }
    $proc = [Diagnostics.Process]::Start($info); $children.Add($proc)
    if ($Rpc) { return [pscustomobject]@{ Process=$proc; Err=$proc.StandardError.ReadToEndAsync() } }
    [pscustomobject]@{ Process=$proc; Out=$proc.StandardOutput.ReadToEndAsync(); Err=$proc.StandardError.ReadToEndAsync() }
}
function Receive-Run($Run, [int]$Seconds = 25) {
    $proc = $Run.Process
    Check ($proc.WaitForExit($Seconds * 1000)) "Child did not exit within $Seconds seconds: $($proc.StartInfo.FileName)"
    Check ([Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($Run.Out, $Run.Err), 5000)) 'Child output pipes did not close.'
    $outText = $Run.Out.Result; $errText = $Run.Err.Result
    Check (($outText + $errText) -notmatch 'SMOO_FIXTURE_PRIVATE') 'Private provider output escaped to stdout/stderr.'
    [pscustomobject]@{ Code=$proc.ExitCode; Text=$outText; ErrorText=$errText }
}
function Read-JsonReply($Result, [int]$Code) {
    Check ($Result.Code -eq $Code) "Wrong exit code: expected $Code, got $($Result.Code)."
    Check ([string]::IsNullOrWhiteSpace($Result.ErrorText)) 'JSON invocation wrote unexpected diagnostics.'
    ConvertFrom-Json -InputObject $Result.Text -AsHashtable -ErrorAction Stop
}
function Run-Cli([string[]]$Argv, [int]$Code = 0) {
    Read-JsonReply (Receive-Run (Start-Isolated $cli ($Argv + '--json'))) $Code
}
function Calls { if ([IO.File]::Exists($log)) { [IO.File]::ReadAllText($log) } else { '' } }
function Check-NoReading($Status, [bool]$Offline) {
    Check ($Status.Contains('reading') -and $null -eq $Status.reading -and $Status.source -eq 'none' -and
        $Status.offline -is [bool] -and $Status.offline -eq $Offline -and $Status.automation.canSend -is [bool] -and -not $Status.automation.canSend) 'Expected no quota, no sending and accurate offline flag.'
}

try {
    foreach ($d in $work, $codexHome, $envMap.APPDATA, $envMap.LOCALAPPDATA, $temp) { $null = [IO.Directory]::CreateDirectory($d) }
    $csc = Join-Path $win 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $fixture = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '../tools/fake-codex/WindowsAdapter.cs')).FullName
    $compile = Receive-Run (Start-Isolated $csc @('/nologo', '/noconfig', '/target:exe', '/platform:x64', '/r:System.dll',
        '/r:System.Xml.dll', '/r:System.Runtime.Serialization.dll', '/r:System.ServiceModel.Web.dll', "/out:$fake", $fixture))
    Check ($compile.Code -eq 0 -and [IO.File]::Exists($fake)) "Fixture compilation failed: $($compile.Text)$($compile.ErrorText)"
    $v = Run-Cli @('version'); Check ($v.version -cmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') 'Unexpected CLI version.'
    $helpText = (Run-Cli @('help')).help
    Check ($helpText.Contains('plan preview')) 'Help missing plan commands.'
    $hasAutomation = $helpText.Contains('--continue-at')
    $hasScheduleParity = $helpText.Contains('settings keep-awake')
    $hasNamedPlans = $helpText.Contains('--new')
    $hasOpeningModes = $helpText.Contains('--mode automatic') -and $helpText.Contains('--mode scheduled')
    Check (([version]($v.version -split '[-+]')[0] -lt [version]'0.6.0') -or $hasOpeningModes) 'New package missing opening modes in help.'
    Check (([version]($v.version -split '[-+]')[0] -lt [version]'0.5.7') -or $hasNamedPlans) 'New package missing --new in help.'
    Check (([version]($v.version -split '[-+]')[0] -lt [version]'0.5.3') -or $hasScheduleParity) 'New package missing settings keep-awake in help; refusing to run only legacy checks.'
    Check (-not $Automation -or $hasAutomation) 'The requested automation acceptance needs an automation-enabled package.'
    $okTrace = "launch`ninitialize`ninitialized`naccount/read`naccount/rateLimits/read`n"
    foreach ($mode in 'fast', 'split', 'weekly-only', 'signed-out', 'other-pool', 'error', 'timeout') {
        $envMap.QWS_FAKE_MODE = $mode
        $before = Calls
        if ($mode -in 'fast', 'split', 'weekly-only') {
            $s = Run-Cli @('status')
            Check ($s.source -eq 'live' -and $s.offline -eq $false -and $null -eq $s.readError -and $s.automation.canSend -eq $false) 'Expected live read-only status.'
            $a = $s.reading.short; $b = $s.reading.weekly
            if ($mode -eq 'weekly-only') { Check ($null -eq $a) 'Missing five-hour reading was invented.' }
            else { Check ($a.usedPercent -eq 37.5 -and $a.windowMinutes -eq 300 -and ([datetimeoffset]$a.resetsAt).ToUnixTimeSeconds() -eq 1893456000) 'Incorrect 5h reading.' }
            Check ($b.usedPercent -eq 61 -and $b.windowMinutes -eq 10080 -and ([datetimeoffset]$b.resetsAt).ToUnixTimeSeconds() -eq 1893974400) 'Incorrect weekly reading.'
        } else {
            $s = Run-Cli @('status') 4; Check-NoReading $s $false
            $expectedCode = if ($mode -eq 'other-pool') { 'codex.no_quota' } else { 'codex.read_failed' }
            Check ($s.error.code -eq $expectedCode -and $s.readError) "Expected sanitized $mode error."
        }
        Check ((Calls) -ceq ($before + $okTrace)) "Unexpected read-only app-server trace: $mode"
    }
    $before = Calls; $envMap.QWS_FAKE_MODE = 'error'
    $plain = Receive-Run (Start-Isolated $cli @('status'))
    Check ($plain.Code -eq 4 -and $plain.Text.Length -eq 0 -and $plain.ErrorText.Trim().Length -gt 0 -and
        (Calls) -ceq ($before + $okTrace)) 'Expected a sanitized plain-text failure on stderr only.'
    $before = Calls
    $s = Run-Cli @('status', '--offline'); Check-NoReading $s $true
    Check ($null -eq $s.readError) 'Offline status is not a failure.'
    $envMap.QWS_CODEX = Join-Path $root 'does not exist.exe'
    $s = Run-Cli @('status') 4; Check-NoReading $s $false
    Check ($s.error.code -eq 'codex.unavailable') 'Missing native Codex did not fail closed.'
    $envMap.QWS_CODEX = $fake; $envMap.QWS_FAKE_MODE = 'fast'
    $noAnchor = Run-Cli @('anchor') 2; Check ($noAnchor.error.code -eq 'windows.unsupported') 'Direct sends must stay unavailable.'
    foreach ($verb in 'continue', 'automation') {
        if ($hasAutomation) {
            $g = Run-Cli @($verb,'show')
            Check ($g.revision -eq 0 -and $g.openingEnabled -is [bool] -and -not $g.openingEnabled -and
                $g.continuationEnabled -is [bool] -and -not $g.continuationEnabled) 'Missing or non-default initial grants.'
        } else {
            $denied = Run-Cli @($verb) 2; Check ($denied.error.code -eq 'windows.unsupported') "Expected legacy rejection: $verb"
        }
    }
    Check ((Calls) -ceq $before) 'Offline, missing or unsupported command contacted provider.'
    Write-Host 'PASS status: both windows, weekly only, other bucket, signed out, split CRLF, fast exit, timeout, missing and offline; four read-only protocol messages.'

    # Normal discovery, without access to any host installation: LOCALAPPDATA, APPDATA,
    # cwd and every entry in PATH are synthetic. The fixture also checks its own exact path.
    $oldEnv = $envMap.Clone()
    try {
        foreach ($key in 'QWS_HOME','QWS_CODEX','QWS_REQUIRE_FAKE') { $envMap.Remove($key) }
        $envMap.QWS_FAKE_MODE = 'discovery'
        $testBin = [IO.Directory]::CreateDirectory((Join-Path $root 'isolated bin')).FullName
        $envMap.PATH = $testBin
        [IO.File]::WriteAllText((Join-Path $testBin 'codex.cmd'), '@exit /b 88')
        $none = Run-Cli @('status') 4
        Check ($none.error.code -eq 'codex.unavailable' -and (Calls) -ceq $before) 'A script shim was treated as a native Codex installation.'
        $npm = Join-Path $envMap.APPDATA 'npm/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/codex/codex.exe'
        $standalone = Join-Path $envMap.LOCALAPPDATA 'Programs/OpenAI/Codex/bin/codex.exe'
        foreach ($exe in $npm,$standalone) {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($exe))
            [IO.File]::Copy($fake, $exe)
            $envMap.QWS_FAKE_EXPECT_EXE = [IO.Path]::GetFullPath($exe)
            $s = Run-Cli @('status')
            Check ($s.source -eq 'live' -and $s.reading.short.usedPercent -eq 37.5 -and (Calls) -ceq ($before + $okTrace)) 'Did not discover the expected native Codex fixture.'
            $before = Calls
        }
        $envMap.QWS_CODEX = Join-Path $root 'invalid explicit.exe'
        $missing = Run-Cli @('status') 4
        Check ($missing.error.code -eq 'codex.unavailable' -and (Calls) -ceq $before) 'An invalid explicit path fell back to another installation.'
        $envMap.Remove('QWS_CODEX')
        $defaultDir = Join-Path $envMap.LOCALAPPDATA '5hSmoo'
        $initial = Run-Cli @('plan','show')
        Check ($initial.revision -eq 0 -and -not [IO.Directory]::Exists($defaultDir)) 'First run or quota reads wrote into the default schedule directory.'
        $chosen = Run-Cli @('profile','use','standard-day','--expect-revision','0')
        $defaultConfig = Join-Path $defaultDir 'config.json'
        Check ($chosen.revision -eq 1 -and ($chosen.windows.start -join ',') -ceq '05:00,10:00,15:00,20:00' -and [IO.File]::Exists($defaultConfig)) 'Default template not saved to the default user path.'
        [IO.File]::WriteAllText($defaultConfig, '{invalid fixture')
        $null = Run-Cli @('plan','apply','--open','07:00') 1
        $blocked = Run-Cli @('status') 4
        Check ($blocked.error.code -eq 'config.unavailable' -and [IO.File]::ReadAllText($defaultConfig) -ceq '{invalid fixture' -and (Calls) -ceq $before) 'Damaged configuration was overwritten or a provider was contacted.'
        Write-Host 'PASS first run: native npm and standalone discovery/precedence, no shim or invalid-path fallback, default profile location, corrupt config preserved.'
    } finally { $envMap = $oldEnv }

    if ($hasScheduleParity) {
        # Run the real login argument directly; never register a Startup item or automate the OS shell.
        $loginTrace = Calls
        Check (-not [IO.Directory]::Exists($qws) -and [IO.Directory]::GetFileSystemEntries($codexHome).Count -eq 0) 'Login smoke needs a pristine private schedule and empty Codex home.'
        $power = Run-Cli @('settings','keep-awake','show','--expect-revision','0')
        Check ($power.revision -eq 0 -and $power.keepAwakeOnAC -is [bool] -and -not $power.keepAwakeOnAC -and
            -not $power.openingEnabled -and -not $power.continuationEnabled -and -not [IO.Directory]::Exists($qws) -and (Calls) -ceq $loginTrace) 'Pristine keep-awake show wrote state or was not off and unauthorized.'
        $loginRun = Start-Isolated $gui @('--login'); $loginHost = $loginRun.Process; $loginWorker = $null
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($clock.Elapsed.TotalSeconds -lt 40) {
            $loginHost.Refresh()
            Check (-not $loginHost.HasExited -and $loginHost.MainWindowHandle -eq [IntPtr]::Zero) 'Login launch exited or showed a main window.'
            $rows = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($loginHost.Id) AND Name='smoo.exe'" | Where-Object {
                $_.ExecutablePath -eq $cli -and $_.CommandLine -match '"?scheduler"?\s+"?run"?\s*$'
            })
            if ($rows.Count -gt 0) {
                Check ($rows.Count -eq 1) 'Multiple workers for this login launch.'
                $loginWorker = [Diagnostics.Process]::GetProcessById($rows[0].ProcessId)
                $null = $loginWorker.Handle # pin this specific process for liveness and cleanup
                Check ($loginWorker.MainModule.FileName -eq $cli -and -not $loginHost.HasExited) 'Login worker is not from the tested ZIP.'
                $children.Add($loginWorker); break
            }
            Start-Sleep -Milliseconds 150
        }
        Check ($null -ne $loginWorker) 'Login launch did not start its packaged scheduler.'
        # Sample at least two worker ticks. No focus changes, synthetic input or tray interactions.
        for ($i = 0; $i -lt 10; $i++) {
            $loginHost.Refresh()
            Check (-not $loginHost.HasExited -and $loginHost.MainWindowHandle -eq [IntPtr]::Zero -and -not $loginWorker.WaitForExit(200)) 'Login GUI surfaced or its worker exited early.'
        }
        # CloseMainWindow deliberately ignores hidden windows. Find the hidden settings form on THIS
        # child's threads, not the shell. WM_CLOSE takes the normal disposal path; never kill the worker to pass.
        Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public static class SmooLoginSmoke {
    delegate bool Visit(IntPtr w, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint tid, Visit fn, IntPtr unused);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)] static extern int GetWindowTextW(IntPtr w, StringBuilder text, int capacity);
    [DllImport("user32.dll", ExactSpelling=true)] static extern bool PostMessageW(IntPtr w, uint msg, IntPtr wp, IntPtr lp);
    public static bool CloseHiddenForm(Process host) {
        foreach (ProcessThread thread in host.Threads) {
            bool posted = false;
            EnumThreadWindows((uint)thread.Id, (w, ignored) => {
                if (host.HasExited || GetWindowThreadProcessId(w, out var owner) == 0 || owner != host.Id || IsWindowVisible(w)) return true;
                var title = new StringBuilder(128);
                if (GetWindowTextW(w, title, title.Capacity) > 0 && title.ToString() == "5hSmoo · 额度与日程")
                    posted = PostMessageW(w, 0x0010, IntPtr.Zero, IntPtr.Zero);
                return !posted;
            }, IntPtr.Zero);
            if (posted) return true;
        }
        return false;
    }
}
'@
        Check ([SmooLoginSmoke]::CloseHiddenForm($loginHost)) 'Could not close the hidden settings form belonging to this login launch.'
        $closed = Receive-Run $loginRun 12
        Check ($closed.Code -eq 0 -and $loginWorker.WaitForExit(12000) -and $loginWorker.ExitCode -eq 0) 'Hidden login host or its worker did not exit cleanly.'
        $grants = Run-Cli @('automation','show')
        Check ($grants.revision -eq 0 -and -not $grants.openingEnabled -and -not $grants.continuationEnabled -and
            -not [IO.Directory]::Exists($qws) -and [IO.Directory]::GetFileSystemEntries($codexHome).Count -eq 0 -and (Calls) -ceq $loginTrace) 'Login launch wrote state, granted sends or contacted the synthetic provider.'
        Write-Host 'PASS --login: hidden packaged GUI, live sibling scheduler, clean worker exit on host loss, no provider calls, permissions or account files.'
    }
    $plan = Run-Cli @('plan', 'show'); Check ($plan.revision -eq 0 -and $plan.profiles.Count -eq 0) 'Initial plan not empty.'
    $profiles = Run-Cli @('profile', 'list'); Check ('standard-day' -in $profiles.profiles.id) 'Standard-day template not found.'
    $recommended = Run-Cli @('plan','recommend','--blocks','08:00-12:00'); Check (-not $recommended.applied -and $recommended.windows.Count -gt 0) 'No read-only recommendation.'
    $edit = @('--name', '烟测 Plan', '--blocks', '08:00-12:00,13:00-18:00', '--open', '05:00,20:00', '--expect-revision', '0')
    $preview = Run-Cli (@('plan', 'preview') + $edit)
    Check ($preview.applied -eq $false -and $preview.revision -eq 0 -and $preview.profile.name -ceq '烟测 Plan' -and
        ($preview.windows.start -join ',') -ceq '05:00,20:00' -and ($preview.windows.refresh -join ',') -ceq '10:00,01:00') 'Preview argument/overnight contract changed.'
    Check (-not [IO.Directory]::Exists($qws)) 'Read-only commands wrote to the pristine configuration home.'
    $saved = Run-Cli (@('plan', 'apply') + $edit)
    Check ($saved.applied -eq $true -and $saved.revision -eq 1) 'Confirmed apply did not increment revision.'
    $config = Join-Path $qws 'config.json'; $savedHash = (Get-FileHash -LiteralPath $config).Hash
    $stale = Run-Cli (@('plan', 'apply') + $edit) 3
    Check ($stale.error.code -eq 'config.revision_conflict' -and (Get-FileHash -LiteralPath $config).Hash -eq $savedHash) 'Stale apply changed configuration.'
    # Both independent processes start before waiting. Exactly one may commit against revision 1.
    $race = @(foreach ($t in '08:00', '09:00') { Start-Isolated $cli @('plan', 'apply', '--open', $t, '--expect-revision', '1', '--json') })
    $results = @(foreach ($run in $race) { Receive-Run $run })
    Check (($results.Code | Sort-Object) -join ',' -eq '0,3') 'Concurrent guarded apply did not have exactly one winner.'
    $won = Read-JsonReply ($results | Where-Object Code -eq 0) 0
    $lost = Read-JsonReply ($results | Where-Object Code -eq 3) 3
    $shown = Run-Cli @('plan', 'show')
    Check ($lost.error.code -eq 'config.revision_conflict' -and $won.applied -and $shown.revision -eq 2 -and
        $shown.profiles[0].name -ceq '烟测 Plan' -and $shown.windows.Count -eq 1 -and $shown.windows[0].start -eq $won.profile.openingTimes[0]) 'Winning plan did not survive a separate read.'
    if ($hasNamedPlans) {
        $unchangedHash = (Get-FileHash -LiteralPath $config).Hash
        $new = @('plan','apply','--new','--expect-revision','2')
        Check ((Run-Cli $new 2).error.code -ceq 'plan.invalid_name') 'Missing name accepted.'
        Check ((Run-Cli ($new + @('--name','  ')) 2).error.code -ceq 'plan.invalid_name') 'Blank name accepted.'
        Check ((Run-Cli ($new + @('--name',' 烟测 Plan ')) 2).error.code -ceq 'plan.duplicate_name') 'Existing name accepted.'
        $fresh = Run-Cli @('plan','preview','--new','--name',' 独立方案 ','--expect-revision','2')
        Check (-not $fresh.applied -and $fresh.profile.id -cne $shown.activeProfileID -and $fresh.profile.name -ceq '独立方案' -and
            $fresh.windows.Count -eq 0 -and $fresh.profile.workBlocks.Count -eq 0 -and $fresh.profile.continueAt.Count -eq 0 -and
            (Get-FileHash -LiteralPath $config).Hash -ceq $unchangedHash) 'New-plan preview wrote config or copied the active plan.'
    }
    Check ((Calls) -ceq $before) 'Local plans contacted provider.'
    Write-Host 'PASS plans: recommendation, preview, confirmed save, stale and concurrent revision checks.'

    if ($hasOpeningModes) {
        $modeTrace = Calls
        $oldHome = $envMap.QWS_HOME
        try {
            $envMap.QWS_HOME = Join-Path $root 'opening modes'
            $fresh = Run-Cli @('plan','show')
            Check ($fresh.recommendAutomatic -and -not $fresh.openingEnabled -and -not $fresh.continuationEnabled) 'First launch must recommend without granting.'
            $auto = @('--mode','automatic','--hours','22:00-06:00','--continuation','on','--expect-revision','0')
            $preview = Run-Cli (@('plan','preview') + $auto)
            Check (-not $preview.applied -and $null -eq $preview.profile -and $preview.opening.restricted -and $preview.continuationEnabled) 'Automatic preview requires a profile or dropped the continuation range.'
            $bad = Run-Cli @('plan','preview','--mode','automatic','--hours','06:00-06:00','--continuation','on') 2
            $denied = Run-Cli (@('plan','apply') + $auto) 2
            Check ($bad.error.code -ceq 'opening.invalid_hours' -and $denied.error.code -ceq 'opening.confirm' -and -not [IO.Directory]::Exists($envMap.QWS_HOME)) 'Preview or unconfirmed scope wrote state.'
            $savedMode = Run-Cli (@('plan','apply') + $auto + '--confirm')
            $state = Run-Cli @('plan','show')
            Check ($savedMode.applied -and $state.profiles.Count -eq 0 -and $state.opening.mode -ceq 'automatic' -and $state.opening.start -ceq '22:00' -and
                $state.opening.end -ceq '06:00' -and $state.continuationEnabled -and -not $state.openingEnabled) 'Cross-midnight continuation did not save independently.'
            $denied = Run-Cli @('automation','on') 2
            $granted = Run-Cli @('automation','on','--confirm','--expect-revision','1')
            Check ($denied.error.code -ceq 'opening.confirm' -and $granted.openingEnabled -and $granted.continuationEnabled) 'Automatic master consent was not explicit.'
            $scheduled = @('--mode','scheduled','--missed','delay','--resume','every','--continuation','on','--expect-revision','2','--open','05:00,20:00','--continue-at','20:00')
            $preview = Run-Cli (@('plan','preview') + $scheduled)
            $denied = Run-Cli (@('plan','apply') + $scheduled) 2
            $savedMode = Run-Cli (@('plan','apply') + $scheduled + '--confirm')
            $stale = Run-Cli (@('plan','apply') + $scheduled + '--confirm') 3
            Check ($preview.opening.everyScheduled -and $denied.error.code -ceq 'opening.confirm' -and $savedMode.opening.allowDelayedContinuation -and
                ($savedMode.profile.continueAt -join ',') -ceq '20:00' -and $stale.error.code -ceq 'config.revision_conflict') 'Delayed/every-opening consent, revision, or marks changed.'
            $source = Join-Path $envMap.QWS_HOME 'config.json'
            $envMap.QWS_HOME = [IO.Directory]::CreateDirectory((Join-Path $root 'imported modes')).FullName
            [IO.File]::Copy($source, (Join-Path $envMap.QWS_HOME 'config.json'))
            $imported = Run-Cli @('plan','show')
            $granted = Run-Cli @('automation','on','--confirm','--expect-revision','3')
            Check (-not $imported.openingEnabled -and -not $imported.continuationEnabled -and $granted.openingEnabled -and -not $granted.continuationEnabled) 'Imported grants became active.'
            $envMap.QWS_HOME = Join-Path $root 'new user'
            $first = Run-Cli @('automation','on','--automatic','--confirm','--expect-revision','0')
            Check ($first.openingEnabled -and $first.opening.mode -ceq 'automatic' -and -not $first.continuationEnabled -and (Calls) -ceq $modeTrace) 'Explicit first use changed other grants or contacted provider.'
        } finally { $envMap.QWS_HOME = $oldHome }
        Write-Host 'PASS Windows opening modes: no profile, overnight scope, explicit grants, mark preservation, revision guard and no grant import.'
    }

    $self = Receive-Run (Start-Isolated $gui @('--self-test')) 45
    Check ($self.Code -eq 0 -and $self.Text.Contains('PASS 5hSmoo tray')) "Native WinForms self-test failed (exit $($self.Code)). $($self.ErrorText)"
    $desktopCheck = Join-Path $PSScriptRoot '../tools/ui-qa/WindowsCheck.ps1'
    & $desktopCheck
    if ($hasScheduleParity) {
        # No GUI or worker is running. These operations must be ordinary config edits, never power API calls or grants.
        $beforePower = Calls
        $initial = Run-Cli @('plan','show'); $rev = $initial.revision
        function Schedule-And-Grants($p) {
            ConvertTo-Json -Depth 12 -Compress -InputObject @($p.activeProfileID, $p.profiles, $p.windows, $p.openingEnabled, $p.continuationEnabled)
        }
        $unchanged = Schedule-And-Grants $initial
        $powerArgs = @('settings','keep-awake')
        $startHash = (Get-FileHash -LiteralPath $config).Hash
        $display = Run-Cli ($powerArgs + @('show','--expect-revision',"$rev"))
        Check ($display.revision -eq $rev -and $display.keepAwakeOnAC -is [bool] -and -not $display.keepAwakeOnAC -and
            (Get-FileHash -LiteralPath $config).Hash -ceq $startHash) 'Power preference is not read-only and off by default.'
        foreach ($action in 'on','off') {
            $updated = Run-Cli ($powerArgs + @($action,'--expect-revision',"$rev"))
            $enabled = $action -ceq 'on'; $next = $rev + 1
            $currentHash = (Get-FileHash -LiteralPath $config).Hash
            $staleAction = if ($enabled) { 'off' } else { 'on' }
            $stale = Run-Cli ($powerArgs + @($staleAction,'--expect-revision',"$rev")) 3
            $display = Run-Cli ($powerArgs + @('show','--expect-revision',"$next")); $actualPlan = Run-Cli @('plan','show')
            foreach ($reply in @($updated, $display, $actualPlan)) {
                Check ($reply.revision -eq $next -and $reply.keepAwakeOnAC -is [bool] -and $reply.keepAwakeOnAC -eq $enabled -and
                    $reply.openingEnabled -is [bool] -and -not $reply.openingEnabled -and $reply.continuationEnabled -is [bool] -and -not $reply.continuationEnabled) 'Power preference and grants did not round-trip independently.'
            }
            Check ($stale.error.code -ceq 'config.revision_conflict' -and (Schedule-And-Grants $actualPlan) -ceq $unchanged -and
                (Get-FileHash -LiteralPath $config).Hash -ceq $currentHash -and (Calls) -ceq $beforePower) 'Power edit altered the plan/grants, accepted a stale revision, or contacted the provider.'
            $rev = $next
        }
        Write-Host 'PASS isolated keep-awake show/on/off, persisted CAS revisions, stale writes refused, no plan/grant/provider changes.'
    }
    Check (@(Get-ChildItem -LiteralPath $codexHome -Force).Count -eq 0 -and @(Get-ChildItem -LiteralPath $work -Force).Count -eq 0) 'Unexpected account or working-directory files.'

    if ($Automation) { & (Join-Path $PSScriptRoot 'test_windows_automation.ps1') }

    if ($SignedOutCodex) {
        Check ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted') 'Official signed-out check is restricted to disposable hosted runners.'
        $upstream = (Get-Item -LiteralPath $SignedOutCodex).FullName
        Check ((Get-FileHash -LiteralPath $upstream).Hash -eq '1ced3037c27ab68bd7e53e7ef5801293fea743ec7474b6318d2788c8d0bbf9a2') 'Unexpected upstream Codex executable.'
        foreach ($key in 'QWS_REQUIRE_FAKE','QWS_FAKE_MODE','QWS_FAKE_LOG') { $envMap.Remove($key) }
        $envMap.QWS_CODEX = $upstream
        $signedProfile = Join-Path $root 'signed out profile'
        $envMap.HOME = $envMap.USERPROFILE = $signedProfile; $envMap.HOMEPATH = $signedProfile.Substring($drive.Length)
        $envMap.APPDATA = [IO.Directory]::CreateDirectory((Join-Path $signedProfile 'AppData/Roaming')).FullName
        $envMap.LOCALAPPDATA = [IO.Directory]::CreateDirectory((Join-Path $signedProfile 'AppData/Local')).FullName
        $envMap.CODEX_HOME = [IO.Directory]::CreateDirectory((Join-Path $signedProfile '.codex')).FullName
        $envMap.QWS_HOME = Join-Path $signedProfile 'schedule'
        $envMap.HTTP_PROXY = $envMap.HTTPS_PROXY = $envMap.ALL_PROXY = 'http://127.0.0.1:1'
        $version = Receive-Run (Start-Isolated $upstream @('--version'))
        Check ($version.Code -eq 0 -and $version.Text.Trim() -ceq 'codex-cli 0.180.0') 'Unexpected upstream CLI version.'
        $execHelp = Receive-Run (Start-Isolated $upstream @('exec','--help'))
        $queueHelp = Receive-Run (Start-Isolated $upstream @('queue','--help'))
        Check ($execHelp.Code -eq 0 -and $execHelp.Text.Contains('--ephemeral') -and $execHelp.Text.Contains('--sandbox')) 'Official CLI lacks the expected opening command options.'
        Check ($queueHelp.Code -eq 0 -and $queueHelp.Text.Contains('--thread') -and $queueHelp.Text.Contains('--message')) 'Official CLI lacks the expected active-writer queue options.'
        $login = Receive-Run (Start-Isolated $upstream @('login','status'))
        Check ($login.Code -eq 1 -and ($login.Text + $login.ErrorText).Contains('Not logged in')) 'Refusing to probe an unverified signed-out state.'
        $rpc = (Start-Isolated $upstream @('app-server') -Rpc).Process
        $rpc.StandardInput.AutoFlush = $true
        function Read-Reply([int]$Id) {
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while ($clock.Elapsed.TotalSeconds -lt 10) {
                $line = $rpc.StandardOutput.ReadLineAsync()
                Check ($line.Wait([int][Math]::Max(1,10000-$clock.ElapsedMilliseconds)) -and $null -ne $line.Result) "No upstream reply for request $Id."
                $reply = ConvertFrom-Json -AsHashtable -InputObject $line.Result
                if ($reply.Contains('id') -and $reply.id -eq $Id -and -not $reply.Contains('method')) { return $reply }
            }
            throw "Upstream request $Id timed out."
        }
        $rpc.StandardInput.WriteLine('{"id":1,"method":"initialize","params":{"clientInfo":{"name":"smoo_acceptance","title":"5hSmoo","version":"1"}}}')
        Check ((Read-Reply 1).Contains('result')) 'Official app-server rejected initialize.'
        $rpc.StandardInput.WriteLine('{"method":"initialized"}')
        $rpc.StandardInput.WriteLine('{"id":2,"method":"account/read","params":{"refreshToken":false}}')
        $account = (Read-Reply 2).result
        Check ($account.Contains('account') -and $null -eq $account.account) 'Official app-server did not confirm an empty account.'
        $rpc.StandardInput.WriteLine('{"id":3,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}')
        $limits = Read-Reply 3
        Check ($limits.Contains('error') -and $limits.error.message -match 'auth|log.?in|logged.?in|sign.?in|ChatGPT') 'Expected a sign-in requirement from the official quota method.'
        $rpc.StandardInput.Close()
        if (-not $rpc.WaitForExit(3000)) { $rpc.Kill($true); Check ($rpc.WaitForExit(3000)) 'Official app-server did not exit.' }
        $unavailable = Run-Cli @('status') 4; Check-NoReading $unavailable $false
        Check ($unavailable.error.code -eq 'codex.read_failed' -and -not [IO.Directory]::Exists($envMap.QWS_HOME)) 'Packaged CLI accepted absent quota or wrote a reading.'
        Write-Host 'PASS official Windows codex-cli 0.180.0: signed out, initialize/account read accepted, quota requires login, packaged smoo shows no reading.'
    }
} finally {
    foreach ($child in $children) {
        try { if (-not $child.HasExited) { $child.Kill($true); $null = $child.WaitForExit(5000) } } finally { $child.Dispose() }
    }
    # The directory is unique to this invocation and contains only extracted files and synthetic state.
    [IO.Directory]::Delete($root, $true)
}
