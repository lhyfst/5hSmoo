#requires -Version 7.0
# Invoked by smoke_windows.ps1 -Automation, only after ZIP verification. Uses its clear-environment
# launcher/process cleanup. No test switches in production: independent workers cross one real minute.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Check ($IsWindows -and $envMap.QWS_REQUIRE_FAKE -ceq '1') 'Automation acceptance requires the isolated smoke harness.'
$autoFake = Join-Path $root 'automatic synthetic codex.exe'
$src = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '../tools/fake-codex/WindowsAutomation.cs')).FullName
$cc = Receive-Run (Start-Isolated $csc @('/nologo','/noconfig','/target:exe','/platform:x64','/r:System.dll','/r:System.Core.dll','/r:System.Web.Extensions.dll',"/out:$autoFake",$src))
Check ($cc.Code -eq 0 -and [IO.File]::Exists($autoFake)) "Automation fixture compilation failed: $($cc.Text)$($cc.ErrorText)"
function New-World([string]$mode) {
    $c = $envMap.Clone(); $base = Join-Path $root "auto $mode"
    $c.USERPROFILE = $c.HOME = Join-Path $base 'profile'; $c.HOMEPATH = $c.HOME.Substring($drive.Length)
    $c.APPDATA = Join-Path $c.HOME 'AppData/Roaming'; $c.LOCALAPPDATA = Join-Path $c.HOME 'AppData/Local'
    $c.TEMP = $c.TMP = Join-Path $base 'tmp'; $c.DOTNET_BUNDLE_EXTRACT_BASE_DIR = Join-Path $c.TEMP 'bundle'
    $c.QWS_HOME = Join-Path $c.HOME 'schedule'; $c.CODEX_HOME = Join-Path $c.HOME '.codex'
    $c.QWS_CODEX = $autoFake; $c.QWS_REQUIRE_FAKE = '1'; $c.QWS_FAKE_MODE = $mode; $c.QWS_FAKE_RESET = '0'
    $c.QWS_FAKE_STATE = Join-Path $base 'original workspace'; $c.Remove('QWS_FAKE_LOG')
    foreach ($dir in $c.APPDATA,$c.LOCALAPPDATA,$c.TEMP,$c.CODEX_HOME,$c.QWS_FAKE_STATE) { $null = [IO.Directory]::CreateDirectory($dir) }
    $c
}
function Invoke-Local($c,[string[]]$argv,[int]$exitCode=0) {
    Read-JsonReply (Receive-Run (Start-Isolated $cli ($argv+'--json') -Context $c)) $exitCode
}
function Worker($c) { Start-Isolated $cli @('scheduler','run') -Context $c -Pipe }
function Wait-For([scriptblock]$condition,[int]$seconds,[string]$description) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $seconds) {
        $value=& $condition; if ($value) { return $value }; Start-Sleep -Milliseconds 300
    }
    throw "Timed out: $description"
}
function Traces($c) {
    foreach ($p in [IO.Directory]::GetFiles($c.QWS_FAKE_STATE,'*.trace')) {
        # Allow the writer to append as we sample. Only complete, parseable lines are events.
        $file=[IO.FileStream]::new($p,'Open','Read',[IO.FileShare]::ReadWrite)
        try { $r=[IO.StreamReader]::new($file); $lines=$r.ReadToEnd() } finally { $file.Dispose() }
        foreach ($line in $lines.Split("`n")) {
            if ($line -cmatch '^(\d+) ([a-zA-Z0-9/:]+)$') { [pscustomobject]@{ms=[long]$Matches[1]; op=$Matches[2]; session=$p} }
        }
    }
}
function Ledger($c,[string]$name) {
    $p=Join-Path $c.QWS_HOME $name
    if ([IO.File]::Exists($p)) {
        # Do not obstruct the writer's atomic file replacement while polling its result on Windows.
        $f=[IO.File]::Open($p,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try { $r=[IO.StreamReader]::new($f); ConvertFrom-Json -InputObject ($r.ReadToEnd()) -AsHashtable } finally { $f.Dispose() }
    }
}
function Finish-Worker($w,[switch]$Byte) {
    if ($Byte) { $w.Process.StandardInput.BaseStream.WriteByte(1); $w.Process.StandardInput.BaseStream.Flush() }
    else { $w.Process.StandardInput.Close() }
    $stopped=Receive-Run $w 12
    Check ($stopped.Code -eq 0) 'Worker did not stop cleanly on its owner pipe.'
}
function Desktop-Worker($desktop) {
    # Inspect this GUI's own child, not an installed service or another user's processes.
    Wait-For {
        $p=$desktop.Process; $p.Refresh(); Check (-not $p.HasExited) 'Desktop exited early.'
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id) AND Name='smoo.exe'" | Where-Object {
                $_.ExecutablePath -eq $cli -and $_.CommandLine -match '"?scheduler"?\s+"?run"?\s*$'
            } | Select-Object -First 1
        }
    } 40 'normal WinForms launch with packaged scheduler child'
}
function Close-DesktopAndWorker($desktop,$owned) {
    $workerProcess=[Diagnostics.Process]::GetProcessById($owned.ProcessId)
    try {
        Check ($desktop.Process.CloseMainWindow()) 'Desktop close was not accepted.'
        $closed=Receive-Run $desktop 12
        Check ($closed.Code -eq 0 -and $workerProcess.WaitForExit(12000)) 'Desktop closed without stopping its worker.'
    } finally { $workerProcess.Dispose() }
}

$worlds=@{}; foreach ($mode in 'desktop','race','turn','queue','refuse','late','revoked') { $worlds[$mode]=New-World $mode }
try {
$c=$worlds.desktop; $desktop=Start-Isolated $gui -Context $c; $owned=Desktop-Worker $desktop
$g=Invoke-Local $c @('automation','show'); $cont=Invoke-Local $c @('continue','show')
Check (-not $g.openingEnabled -and -not $cont.continuationEnabled -and $g.revision -eq 0) 'Fresh desktop was authorized.'
Close-DesktopAndWorker $desktop $owned
Check (-not [IO.Directory]::Exists($c.QWS_HOME) -and @(Traces $c).Count -eq 0) 'Unauthorized desktop touched provider or initialized schedule home.'
$invalid=Invoke-Local $c @('plan','apply','--open','06:00','--continue-at','06:01') 2
Check ($invalid.error.code -ceq 'plan.invalid_continue_at' -and -not [IO.Directory]::Exists($c.QWS_HOME)) 'A continuation marker outside the plan was accepted or written.'

# Allow startup and pre-reset observation even on a loaded hosted runner; never inject a clock
# into the application. The chosen local time handles midnight rollover.
$now=[datetimeoffset]::Now
$due=[datetimeoffset]::FromUnixTimeSeconds(([long][Math]::Ceiling(($now.ToUnixTimeSeconds()+75)/60.0))*60).ToLocalTime()
$t=$due.ToString('HH:mm',[Globalization.CultureInfo]::InvariantCulture)
$dueMs=$due.ToUnixTimeMilliseconds(); $reset=$due.ToUnixTimeSeconds()-12
# Previous opening counted 35 seconds after its minute: both initial reads still see the old window.
$checkRelay = [version]($v.version -split '[-+]')[0] -ge [version]'0.5.4'
$relayReset = $due.ToUnixTimeSeconds()+35
$workers=@(); $desktop=$null
foreach ($mode in 'desktop','turn','queue','refuse','race','revoked','late') {
    $c=$worlds[$mode]; $c.QWS_FAKE_RESET=[string]$reset
    if ($checkRelay -and $mode -eq 'turn') { $c.QWS_FAKE_RESET=[string]$relayReset }
    $marked=$mode -in 'turn','queue','refuse'; $marker=if ($marked) { $t } else { 'none' }
    $params=@('--open',$t,'--continue-at',$marker,'--expect-revision','0')
    $prev=Invoke-Local $c (@('plan','preview')+$params)
    Check (-not $prev.applied -and $prev.revision -eq 0 -and -not [IO.Directory]::Exists($c.QWS_HOME)) "Preview wrote state: $mode"
    $plan=Invoke-Local $c (@('plan','apply')+$params)
    $marks=if ($marked) { $t } else { '' }
    Check ($plan.applied -and $plan.revision -eq 1 -and ($plan.profile.continueAt -join ',') -ceq $marks -and $plan.windows[0].start -ceq $t) "Wrong saved openings: $mode"
    $g=Invoke-Local $c @('automation','on','--expect-revision','1'); Check ($g.openingEnabled -and -not $g.continuationEnabled -and $g.revision -eq 2) 'Incorrect opening grant.'
    if ($marked) {
        $g=Invoke-Local $c @('continue','on','--expect-revision','2'); Check ($g.openingEnabled -and $g.continuationEnabled -and $g.revision -eq 3) 'Incorrect continuation grant.'
    }
    Check (@(Traces $c).Count -eq 0) 'Granting a permission or editing a plan made a provider request.'
    if ($mode -eq 'desktop') {
        $stale=Invoke-Local $c @('automation','off','--expect-revision','1') 3
        Check ($stale.error.code -ceq 'config.revision_conflict' -and (Invoke-Local $c @('automation','show')).openingEnabled) 'Stale authorization edit took effect.'
        # Bogus sentinel (never a credential) must be stripped by the isolated exec sender.
        $c.oPeNaI_aPi_KeY='synthetic-only'; $c.OpEnAi_BaSe_Url='http://127.0.0.1:1'
        $desktop=Start-Isolated $gui -Context $c; $owned=Desktop-Worker $desktop
    } elseif ($mode -ne 'late') {
        $workers+=Worker $c
        if ($mode -eq 'race') { $workers+=Worker $c }
    }
}
Check ([datetimeoffset]::Now.ToUnixTimeSeconds() -lt $reset) 'Host too slow to configure cases before the synthetic recovery.'
foreach ($mode in 'turn','queue','refuse') {
    $c=$worlds[$mode]; $null=Wait-For { @(Traces $c | Where-Object op -ceq 'quota:100').Count -gt 0 } 40 "initial exhausted observation ($mode)"
}
# Revoke the scheduled opening during its 25-second second-read window. A late starter,
# set up in advance but NOT running across the boundary, must not backfill it either.
$c=$worlds.revoked
$null=Wait-For { @(Traces $c | Where-Object { $_.op -ceq 'quota:0' -and $_.ms -ge $dueMs }).Count -gt 0 } 160 'first scheduled read before revocation'
$off=Invoke-Local $c @('automation','off','--expect-revision','2'); Check (-not $off.openingEnabled -and $off.revision -eq 3) 'Revocation was not persisted.'
$workers+=Worker $worlds.late

# Wait for real read-back / durable results, not merely for fake invocation. Cases run concurrently.
foreach ($mode in 'desktop','race','turn','queue','refuse') {
    $c=$worlds[$mode]
    $expected=@{desktop='confirmed';race='confirmed';turn='confirmed';queue='unverified';refuse='failed'}[$mode]
    $null=Wait-For {
        $ev=@(Traces $c); Check (@($ev | Where-Object op -ceq 'REJECT').Count -eq 0) "Fixture rejected argv or RPC: $mode ($(@($ev | ForEach-Object op) -join ','))"
        $a=Ledger $c 'anchors.json'
        if ($a -and $a.attempts.Count -gt 0 -and $a.attempts[0].status -ne 'sending') {
            Check ($a.attempts.Count -eq 1 -and $a.attempts[0].status -ceq $expected -and $a.attempts[0].trigger -ceq 'scheduled') "Wrong opening verdict for $mode (expected $expected, got $($a.attempts[0].status))."
            return $true
        }
    } 135 "scheduled $mode verdict"
}
Close-DesktopAndWorker $desktop $owned
foreach ($w in $workers) { Finish-Worker $w -Byte:($w -eq $workers[0]) }
foreach ($mode in $worlds.Keys) {
    $c=$worlds[$mode]; $ev=@(Traces $c); $writes=@($ev | Where-Object { $_.op -cin 'exec','turn/start','queue' })
    Check (@($ev | Where-Object op -ceq 'REJECT').Count -eq 0) "Fixture rejected traffic in $mode"
    if ($mode -in 'revoked','late') { Check ($writes.Count -eq 0) "Unexpected dispatch: $mode"; continue }
    $op=@{desktop='exec';race='exec';turn='turn/start';queue='queue';refuse='turn/start'}[$mode]
    Check ($writes.Count -eq 1 -and $writes[0].op -ceq $op -and $writes[0].ms -ge $dueMs) "Wrong/repeated/premature dispatch: $mode"
    $when=$writes[0].ms
    $idleFrom=$dueMs
    if ($checkRelay -and $mode -eq 'turn') {
        $idleFrom=$relayReset*1000
        $old=@($ev | Where-Object { $_.op -ceq 'quota:100' -and $_.ms -ge $dueMs -and $_.ms -lt $idleFrom })
        Check ($old.Count -ge 1 -and $when -le ($dueMs+180000)) 'Relay must observe the old window and stay within the original opening deadline.'
    }
    $idle=@($ev | Where-Object { $_.op -ceq 'quota:0' -and $_.ms -ge $idleFrom -and $_.ms -le $when })
    $pair=@($idle | Group-Object session | Where-Object { $_.Count -ge 2 -and ($_.Group[-1].ms-$_.Group[0].ms) -ge 25000 })
    Check ($pair.Count -gt 0) "Missing same-session idle reads spaced at least 25 real seconds: $mode"
    $post=if ($mode -in 'queue','refuse') { 'quota:0' } else { 'quota:1' }
    Check (@($ev | Where-Object { $_.op -ceq $post -and $_.ms -ge ($when+12000) }).Count -gt 0) "Missing real post-dispatch read-back: $mode"
    if ($mode -in 'turn','queue','refuse') {
        $l=Ledger $c 'continuations.json'; $r=$l.records[0]; $expected=@{turn='started';queue='unverified';refuse='failed'}[$mode]
        Check ($l.records.Count -eq 1 -and $r.threadId -ceq '01234567-89ab-4cde-8fab-0123456789ab' -and $r.failedTurnId -ceq 'quota-interrupted' -and $r.status -ceq $expected) "Wrong original turn/continuation outcome: $mode"
        if ($mode -eq 'turn') { Check ($r.newTurnId -ceq 'accepted-turn' -and $l.lastRun.started -eq 1) 'Accepted turn not recorded.' }
        if ($mode -eq 'queue') { Check ($r.note -ceq 'queued' -and $l.lastRun.started -eq 0) 'Queue receipt was reported as started.' }
        $grantRev=3
        if ($hasScheduleParity -and $mode -eq 'turn') {
            # Workers have exited. Reuse this fixture's existing genuine CLI grants; don't create/fake any for the power test.
            foreach ($action in 'on','off') {
                $power=Invoke-Local $c @('settings','keep-awake',$action,'--expect-revision',"$grantRev"); $grantRev++
                $saved=Invoke-Local $c @('plan','show')
                Check ($power.revision -eq $grantRev -and $power.keepAwakeOnAC -eq ($action -ceq 'on') -and $saved.revision -eq $grantRev -and
                    $saved.openingEnabled -and $saved.continuationEnabled -and ($saved.profiles[0].continueAt -join ',') -ceq $t -and
                    ($saved.windows.start -join ',') -ceq $t -and @(Traces $c).Count -eq $ev.Count) 'Power preference disturbed existing grants/plan or contacted the synthetic provider.'
            }
        }
        $off=Invoke-Local $c @('continue','off','--expect-revision',"$grantRev"); Check ($off.openingEnabled -and -not $off.continuationEnabled -and $off.revision -eq ($grantRev+1)) 'Disabling continuation changed the opening grant.'
    }
    foreach ($f in [IO.Directory]::GetFiles($c.QWS_HOME,'*',[IO.SearchOption]::AllDirectories)) {
        Check (-not [IO.File]::ReadAllText($f).Contains('SMOO_FIXTURE_PRIVATE')) 'Private account/provider text leaked into state.'
    }
    Check ([IO.Directory]::GetFileSystemEntries($c.CODEX_HOME).Count -eq 0) 'The fixture or app wrote Codex account data.'
}
if ([version]($v.version -split '[-+]')[0] -ge [version]'0.6.0') {
    # A separate, empty installation. No real connectivity change or schedule is needed.
    $c = New-World 'automatic'; $c.QWS_FAKE_MODE = 'race'
    $c.QWS_RECHECK_EVENT = [guid]::NewGuid().ToString('D')
    $signal = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, ('Local\5hSmoo-Recheck-' + $c.QWS_RECHECK_EVENT))
    $autoWorker = $null
    try {
        $g = Invoke-Local $c @('automation','on','--automatic','--confirm','--expect-revision','0')
        Check ($g.openingEnabled -and -not $g.continuationEnabled) 'Automatic opening changed the continuation grant.'
        $autoWorker = Worker $c
        $null = Wait-For {
            $a = Ledger $c 'anchors.json'
            if ($a -and $a.attempts.Count -gt 0) { return $a.attempts[0].status -ceq 'confirmed' }
        } 95 'automatic opening without a profile'
        $a = Ledger $c 'anchors.json'
        Check ($a.attempts.Count -eq 1 -and $a.attempts[0].reasonCode -ceq 'automatic.open') 'Expected one automatic opening.'
        $before = @(Traces $c | Where-Object op -ceq 'quota:1').Count
        $null = $signal.Set()
        $null = Wait-For { @(Traces $c | Where-Object op -ceq 'quota:1').Count -gt $before } 25 'network recovery quota recheck'
        Check (@(Traces $c | Where-Object op -ceq 'exec').Count -eq 1) 'Recheck sent an extra request.'
        Write-Host 'PASS automatic opening: no timetable, verified send and read-only reconnect.'
    } finally {
        $signal.Dispose()
        if ($autoWorker) { Finish-Worker $autoWorker }
    }
}
Write-Host 'PASS extracted Windows automation: pristine desktop and hosted worker lifecycle, real minute, >=25s quota confirmations and read-back, fixed exec, original-thread turn, unverified active-writer queue, refusal without fallback, competing workers, revoke and no catch-up.'
} catch {
    # Output only synthetic operation names and machine reason codes, never request contents or state.
    foreach ($entry in $worlds.GetEnumerator()) {
        $c=$entry.Value; $ops=@(Traces $c | Sort-Object ms | Select-Object -ExpandProperty op -Last 20)
        $events=Join-Path $c.QWS_HOME 'events.jsonl'; $codes=@()
        if ([IO.File]::Exists($events)) {
            foreach ($line in (Get-Content -LiteralPath $events -Tail 10)) {
                if ($line -cmatch '"code"\s*:\s*"([a-zA-Z0-9_.-]+)"') { $codes+=$Matches[1] }
            }
        }
        Write-Host "$($entry.Key): fixture=[$($ops -join ',')] events=[$($codes -join ',')]"
    }
    throw
}
