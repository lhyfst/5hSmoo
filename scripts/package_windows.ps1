#requires -Version 7.0
# Run after `swift build -c release --product smoo` and self-contained, single-file
# `dotnet publish -c Release -r win-x64`. OutDir must not already exist.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SwiftBin,
    [Parameter(Mandatory)][string]$TrayBin,
    [Parameter(Mandatory)][string]$OutDir
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Assert-X64PE([string]$File) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($File))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw "Not a PE file: $File" }
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw "Not an x64 PE file: $File"
        }
    } finally { $reader.Dispose() }
}

function Get-LatestVersionDir([string]$Parent) {
    Get-ChildItem -LiteralPath $Parent -Directory |
        Where-Object { $_.Name -match '^\d+\.\d+\.\d+(\.\d+)?$' } |
        Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
}

function Get-PinnedNotice([string]$RelativeURL, [string]$Sha256, [string]$Destination) {
    # Only license text is fetched, from immutable-content-checked upstream releases.
    Invoke-WebRequest -Uri "https://raw.githubusercontent.com/$RelativeURL" -OutFile $Destination
    if ((Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -ne $Sha256) {
        throw "Unexpected license contents: $RelativeURL"
    }
}

if (-not $IsWindows) { throw 'Package on Windows x64 with the same toolchain used for the release build.' }
$OutDir = [IO.Path]::TrimEndingDirectorySeparator($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir))
if (Test-Path -LiteralPath $OutDir) { throw "Refusing to reuse output directory: $OutDir" }
$cli = (Get-Item -LiteralPath (Join-Path $SwiftBin 'smoo.exe')).FullName
$tray = (Get-Item -LiteralPath (Join-Path $TrayBin '5hSmoo.exe')).FullName
foreach ($sidecar in '5hSmoo.runtimeconfig.json', '5hSmoo.deps.json') {
    if (Test-Path -LiteralPath (Join-Path $TrayBin $sidecar)) { throw "Expected a single-file publish; found $sidecar" }
}
Assert-X64PE $cli
Assert-X64PE $tray

# Official WiX layout, swiftlang/swift-installer-scripts at swift-6.3.3-RELEASE:
# platforms/Windows/shared/shared.wxs and rtl/{shared,legacy}/lib/*.wxs.
$version = '6.3.3'
$swiftc = (Get-Command swiftc.exe -CommandType Application | Select-Object -First 1).Source
$infoJson = & $swiftc -print-target-info
if ($LASTEXITCODE -ne 0) { throw 'swiftc -print-target-info failed' }
$info = ($infoJson -join "`n") | ConvertFrom-Json
if ($info.target.triple -notmatch '^x86_64-unknown-windows-msvc[\d.]*$' -or
    $info.compilerVersion -notmatch ('\b' + [regex]::Escape($version) + '\b')) {
    throw "Expected Swift $version for Windows x64, got $($info.compilerVersion) / $($info.target.triple)"
}
$bin = (Get-Item -LiteralPath $swiftc).Directory
$install = $bin.Parent.Parent.Parent.Parent.FullName
$runtime = Join-Path $install "Runtimes\$version\usr\bin"
Write-Host "Compiler: $swiftc ($($info.target.triple)); runtime: $runtime"
if (-not (Test-Path -LiteralPath (Join-Path $runtime 'swiftCore.dll') -PathType Leaf)) {
    throw "Expected the official, matching Swift runtime in $runtime; compiler library paths: $($info.paths.runtimeLibraryPaths -join '; ')"
}

# Do not pick up arbitrary DLLs in PATH or redistribute copies from System32.
# Microsoft's documented application-local source is VC/Redist/MSVC/<version>/x64/*.CRT.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Visual Studio x64 C++ tools/redist not found' }
$vc = Join-Path $vs 'VC'
$tools = Get-LatestVersionDir (Join-Path $vc 'Tools\MSVC')
$dumpbin = (Get-Item -LiteralPath (Join-Path $tools.FullName 'bin\Hostx64\x64\dumpbin.exe')).FullName
$redist = Get-LatestVersionDir (Join-Path $vc 'Redist\MSVC')
$crt = @(Get-ChildItem -LiteralPath (Join-Path $redist.FullName 'x64') -Directory |
    Where-Object { $_.Name -match '^Microsoft\.VC\d+\.CRT$' })
if ($crt.Count -ne 1) { throw "Expected one x64 CRT redistributable under $($redist.FullName)" }
Write-Host "PE imports: $dumpbin; app-local VC++ CRT: $($crt[0].FullName)"

# Only these names can come from Swift's redistributable runtime. Use its import
# closure, not the whole runtime/toolchain. ICU 76.1 data is embedded in _FoundationICU.
$swiftNames = @(
    'swiftCore', 'swiftCRT', 'swiftWinSDK', 'swiftDispatch', 'swiftSynchronization',
    'swiftObservation', 'swiftDistributed', 'swiftRegexBuilder', 'swift_Builtin_float',
    'swift_Concurrency', 'swift_Differentiation', 'swift_RegexParser', 'swift_StringProcessing',
    'swift_Volatile', 'BlocksRuntime', 'dispatch', 'Foundation', 'FoundationEssentials',
    'FoundationInternationalization', '_FoundationICU', 'FoundationNetworking', 'FoundationXML'
) | ForEach-Object { "$_.dll" }
$packageName = '5hSmoo-Windows-x64'
# Stage beside OutDir and rename only the complete package. A failed/concurrent
# build cannot publish a partial ZIP or replace a previous result.
$stage = "$OutDir.staging-$([guid]::NewGuid().ToString('N'))"
$pkg = [IO.Directory]::CreateDirectory((Join-Path $stage $packageName)).FullName
$pending = [Collections.Generic.Queue[string]]::new()
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
function Add-Binary([string]$File) {
    $name = [IO.Path]::GetFileName($File)
    if ($seen.Add($name)) {
        Assert-X64PE $File
        $target = Join-Path $pkg $name
        [IO.File]::Copy($File, $target)
        $pending.Enqueue($target)
        Write-Host "  $name"
    }
}
Add-Binary $cli
Add-Binary $tray
# Also include the Foundation internationalization backend even if dynamically loaded.
foreach ($name in 'Foundation.dll', 'FoundationInternationalization.dll', '_FoundationICU.dll') {
    Add-Binary (Join-Path $runtime $name)
}
while ($pending.Count -gt 0) {
    $file = $pending.Dequeue()
    $lines = & $dumpbin /nologo /dependents $file
    if ($LASTEXITCODE -ne 0) { throw "Cannot inspect PE imports: $file" }
    foreach ($line in $lines) {
        if ($line -notmatch '^\s*([A-Za-z0-9_.-]+\.dll)\s*$') { continue }
        $dep = $Matches[1]
        if ($seen.Contains($dep)) { continue }
        if ($dep -in $swiftNames) {
            Add-Binary (Join-Path $runtime $dep)
        } elseif ($dep -match '^(vcruntime|msvcp|concrt|vccorlib)\d+[a-z0-9_]*\.dll$') {
            Add-Binary (Join-Path $crt[0].FullName $dep)
        } elseif ($dep -match '^(api|ext)-ms-(win|onecore)-') {
            continue # Windows API-set contracts are not redistributable files.
        } elseif ($dep -match '^(swift|foundation|_foundation|icu.+\d|msvc[pr]\d|vcruntime)' -or
                  -not (Test-Path -LiteralPath (Join-Path ([Environment]::SystemDirectory) $dep) -PathType Leaf)) {
            throw "Unresolved/non-system import $dep in $file; do not copy DLLs from PATH"
        }
    }
}
foreach ($required in 'swiftCore.dll', 'FoundationEssentials.dll', 'VCRUNTIME140.dll') {
    if (-not $seen.Contains($required)) { throw "Missing expected PE dependency: $required" }
}

[IO.File]::Copy((Join-Path $PSScriptRoot '..\LICENSE'), (Join-Path $pkg 'LICENSE'))
$notices = (New-Item -ItemType Directory -Path (Join-Path $pkg 'Licenses')).FullName
$tag = "swift-$version-RELEASE"
Get-PinnedNotice "swiftlang/swift/$tag/LICENSE.txt" '770af8291f708538d8ff885a0bbc4e045cd700531741c4f99528d435c14d7f55' (Join-Path $notices 'Swift.txt')
Get-PinnedNotice "swiftlang/swift-foundation/$tag/LICENSE.md" '2245a990b635558be210fb3eb4f8a6f7a49aebc0fefbf5859146a65ddc7ddcf3' (Join-Path $notices 'Foundation-and-FoundationICU.txt')
Get-PinnedNotice "swiftlang/swift-corelibs-libdispatch/$tag/LICENSE" '0ca84095d1de77cad1a866ebbad28f8db98a0826c6055d92b0608c5baa1643e2' (Join-Path $notices 'libdispatch-and-corelibs-foundation.txt')
Get-PinnedNotice 'unicode-org/icu/release-76-1/LICENSE' '01edac20612b1e590c1c1cfb02b7218c6adc7b0a944eda7a1e03aeee10725aed' (Join-Path $notices 'ICU-76.1.txt')
Get-PinnedNotice 'dotnet/runtime/v10.0.0/LICENSE.TXT' 'cfc21f5e8bd655ae997eec916138b707b1d290b83272c02a95c9f821b8c87310' (Join-Path $notices 'dotnet-runtime-MIT.txt')
$dotnet = (Get-Item -LiteralPath (Get-Command dotnet.exe -CommandType Application | Select-Object -First 1).Source).DirectoryName
[IO.File]::Copy((Join-Path $dotnet 'LICENSE.txt'), (Join-Path $notices 'dotnet-LICENSE.txt'))
[IO.File]::Copy((Join-Path $dotnet 'ThirdPartyNotices.txt'), (Join-Path $notices 'dotnet-ThirdPartyNotices.txt'))
@"
Swift $version, swift-foundation, swift-corelibs-foundation, libdispatch and FoundationICU:
Copyright Apple Inc. and the Swift project authors. See the accompanying licenses.
ICU 76.1: Copyright Unicode, Inc. and others. See ICU-76.1.txt for additional notices.
.NET Windows Desktop: Copyright .NET Foundation and contributors. https://dotnet.microsoft.com/
Microsoft Visual C++ Redistributable: Copyright Microsoft Corporation, all rights reserved.
The project MIT license does not apply to these Microsoft DLLs. Distribution is subject to
Microsoft Visual Studio license terms for Distributable Code; the publisher must be licensed.
https://visualstudio.microsoft.com/license-terms/
https://learn.microsoft.com/cpp/windows/redistributing-visual-cpp-files
App-local runtime updates are delivered with the app, not by a system runtime installer.
"@ | Set-Content -LiteralPath (Join-Path $notices 'Components.txt') -Encoding utf8NoBOM

$zip = Join-Path $stage "$packageName.zip"
[IO.Compression.ZipFile]::CreateFromDirectory($pkg, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $packageName.zip" | Set-Content -LiteralPath "$zip.sha256" -Encoding ascii
[IO.Directory]::Move($stage, $OutDir)
Write-Host "Created $(Join-Path $OutDir "$packageName.zip") (SHA-256 $hash)"
