#requires -Version 7.0
# Test the actual distribution on Windows x64; run from a checkout, not from inside the ZIP.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Archive)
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
function Start-Isolated([string]$Exe, [string[]]$Argv = @()) {
    $info = [Diagnostics.ProcessStartInfo]::new($Exe)
    $info.UseShellExecute = $false; $info.WorkingDirectory = $work; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8; $info.StandardErrorEncoding = [Text.Encoding]::UTF8
    $info.Environment.Clear()  # Never inherit runner credentials, SDK/Swift paths, HOME, Codex settings, etc.
    foreach ($pair in $envMap.GetEnumerator()) { $info.Environment[$pair.Key] = $pair.Value }
    foreach ($arg in $Argv) { $info.ArgumentList.Add($arg) }
    $proc = [Diagnostics.Process]::Start($info); $children.Add($proc)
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
    $v = Run-Cli @('version'); Check ($v.version -match '^\d+\.\d+\.\d+-windows-preview\.\d+$') 'Unexpected CLI version.'
    Check ((Run-Cli @('help')).help.Contains('plan preview')) 'Help missing plan commands.'
    $okTrace = "launch`ninitialize`ninitialized`naccount/read`naccount/rateLimits/read`n"
    foreach ($mode in 'fast', 'split', 'error', 'timeout') {
        $envMap.QWS_FAKE_MODE = $mode
        $before = Calls
        if ($mode -in 'fast', 'split') {
            $s = Run-Cli @('status')
            Check ($s.source -eq 'live' -and $s.offline -eq $false -and $null -eq $s.readError -and $s.automation.canSend -eq $false) 'Expected live read-only status.'
            $a = $s.reading.short; $b = $s.reading.weekly
            Check ($a.usedPercent -eq 37.5 -and $a.windowMinutes -eq 300 -and ([datetimeoffset]$a.resetsAt).ToUnixTimeSeconds() -eq 1893456000) 'Incorrect 5h reading.'
            Check ($b.usedPercent -eq 61 -and $b.windowMinutes -eq 10080 -and ([datetimeoffset]$b.resetsAt).ToUnixTimeSeconds() -eq 1893974400) 'Incorrect weekly reading.'
        } else {
            $s = Run-Cli @('status') 4; Check-NoReading $s $false
            Check ($s.error.code -eq 'codex.read_failed' -and $s.readError) "Expected sanitized $mode error."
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
    foreach ($verb in 'anchor', 'continue', 'automation') {
        $denied = Run-Cli @($verb) 2; Check ($denied.error.code -eq 'windows.unsupported') "Expected rejection: $verb"
    }
    Check ((Calls) -ceq $before) 'Offline, missing or unsupported command contacted provider.'
    Write-Host 'PASS status: only four approved protocol messages; both windows, split CRLF, fast exit, sanitized RPC error/timeout, missing and offline.'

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
    Check ((Calls) -ceq $before) 'Local plans contacted provider.'
    Write-Host 'PASS plans: recommendation, preview, confirmed save, stale and concurrent revision checks.'

    $self = Receive-Run (Start-Isolated $gui @('--self-test')) 45
    Check ($self.Code -eq 0 -and $self.Text.Contains('PASS 5hSmoo tray')) "Native WinForms self-test failed (exit $($self.Code)). $($self.ErrorText)"
    # Control text comes from the actual production WinForms window. No input simulation,
    # screen size, global desktop focus or interactive shell is needed on hosted runners.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class SmooSmokeWindow {
    delegate bool Visit(IntPtr w, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr w, Visit fn, IntPtr unused);
    [DllImport("user32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)] static extern IntPtr SendMessageTimeoutW(IntPtr w, uint msg, UIntPtr size, [Out] StringBuilder text, uint flags, uint ms, out UIntPtr result);
    public static string Captions(IntPtr parent) {
        var all = new StringBuilder();
        EnumChildWindows(parent, delegate(IntPtr w, IntPtr unused) {
            var text = new StringBuilder(512); UIntPtr count;
            if (SendMessageTimeoutW(w, 0x000D, (UIntPtr)512, text, 2, 200, out count) != IntPtr.Zero) all.AppendLine(text.ToString());
            return true;
        }, IntPtr.Zero);
        return all.ToString();
    }
}
'@
    $savedHash = (Get-FileHash -LiteralPath $config).Hash
    $desktop = Start-Isolated $gui; $p = $desktop.Process
    $clock = [Diagnostics.Stopwatch]::StartNew(); $ready = $false
    while ($clock.Elapsed.TotalSeconds -lt 40 -and -not $p.HasExited) {
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero -and $p.MainWindowTitle.StartsWith('5hSmoo')) {
            $labels = [SmooSmokeWindow]::Captions($p.MainWindowHandle)
            if ($labels.Contains('尚无本机读数') -and $labels.Contains('烟测 Plan') -and $labels.Contains('本机修订 2')) { $ready = $true; break }
        }
        Start-Sleep -Milliseconds 150
    }
    Check ($ready -and $p.Responding) 'Production window did not display the real offline status and saved plan.'
    Check ($p.CloseMainWindow()) 'Production window did not accept close.'
    $closed = Receive-Run $desktop 10
    Check ($closed.Code -eq 0 -and (Calls) -ceq $before -and (Get-FileHash -LiteralPath $config).Hash -eq $savedHash) 'Opening/closing the window sent, wrote, or exited abnormally.'
    Check (@(Get-ChildItem -LiteralPath $codexHome -Force).Count -eq 0 -and @(Get-ChildItem -LiteralPath $work -Force).Count -eq 0) 'Unexpected account or working-directory files.'
    Write-Host 'PASS WinForms self-test and no-argument launch: offline initial quota, real plan, responsive close; no provider launch.'
} finally {
    foreach ($child in $children) {
        try { if (-not $child.HasExited) { $child.Kill($true); $null = $child.WaitForExit(5000) } } finally { $child.Dispose() }
    }
    # The directory is unique to this invocation and contains only extracted files and synthetic state.
    [IO.Directory]::Delete($root, $true)
}
