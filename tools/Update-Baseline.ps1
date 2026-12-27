<#
.SYNOPSIS
    Maintainer utility to diagnose new GF2 game patches or roll update/baseline.json +
    src/BindingMigration.h + src/BindingProfile.h forward without waiting for upstream.
.DESCRIPTION
    -Mode Diagnose (default): Read-only check of a live running game (or captured metadata JSON +
      Assembly-CSharp.dll.bytes) against update/baseline.json. Prints exact missing/ambiguous
      classes and top candidate live shapes if a major game update broke structural bindings.
    -Mode Refresh: Generates a refreshed update/baseline.json, src/BindingMigration.h, and
      baselineIdentity in src/BindingProfile.h from a verified match, round-trip verifies
      profile issuance, and applies them atomically so you can run .\Build.ps1.
#>
param(
    [ValidateSet('Diagnose', 'Refresh')]
    [string]$Mode = 'Diagnose',
    [string]$Client = '',
    [int]$GamePid = 0,
    [string]$MetadataPath = '',
    [string]$AssemblyPath = '',
    [string]$SourceTag = '',
    [string]$Python = 'python',
    [int]$TimeoutSeconds = 120
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $projectRoot 'Run-GameAndMod.ps1')
. (Join-Path $projectRoot 'Prepare-Bindings.ps1')

$workDir = Join-Path $projectRoot ('.cache/baseline-maintenance/' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

function Ensure-MatcherPythonDeps([string]$PyExe) {
    $depsDir = Join-Path $projectRoot '.cache/matcher/python-deps'
    New-Item -ItemType Directory -Path $depsDir -Force | Out-Null
    $oldPyPath = $env:PYTHONPATH
    $env:PYTHONPATH = if ($oldPyPath) { "$depsDir;$oldPyPath" } else { $depsDir }
    & $PyExe -c "import dncil" 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'Installing dncil==1.0.2 into .cache/matcher/python-deps...'
        & $PyExe -m pip install --disable-pip-version-check --no-warn-script-location `
            --target $depsDir --cache-dir (Join-Path $projectRoot '.cache/matcher/pip-cache') 'dncil==1.0.2'
        if ($LASTEXITCODE -ne 0) { throw 'Failed to install dncil==1.0.2 for update/match_bindings.py.' }
    }
}

function Find-CachedFullMetadata([int]$TargetPid = 0) {
    $bindingsCacheRoot = Join-Path $projectRoot '.cache/bindings'
    if (!(Test-Path -LiteralPath $bindingsCacheRoot -PathType Container)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $bindingsCacheRoot -Filter 'metadata-*.json' -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -gt 64KB } | Sort-Object LastWriteTimeUtc -Descending)
    if ($TargetPid -gt 0) {
        $byPid = @($files | Where-Object { $_.Name -eq "metadata-$TargetPid.json" })
        if ($byPid.Count -gt 0) { return $byPid[0].FullName }
    }
    if ($files.Count -gt 0) { return $files[0].FullName }
    return $null
}

$buildDir = Join-Path $projectRoot 'build'
$baselinePath = Join-Path $projectRoot 'update/baseline.json'
$matchScript = Join-Path $projectRoot 'update/match_bindings.py'

if (!$MetadataPath -or !$AssemblyPath) {
    $procs = @(Get-Process -Name GF2_Exilium -ErrorAction SilentlyContinue)
    if (!$procs.Count) {
        throw 'Either supply -MetadataPath and -AssemblyPath, or have the target GF2_Exilium.exe client running (logged into main menu).'
    }
    $targetGame = if ($GamePid -gt 0) {
        $procs | Where-Object Id -EQ $GamePid | Select-Object -First 1
    } else {
        (Select-RunningGameProcess -Processes $procs -RequestedClient $Client).Process
    }
    if (!$targetGame) { throw 'Target GF2_Exilium.exe process not found.' }
    if (!$AssemblyPath) {
        $AssemblyPath = Get-BindingManagedAssembly $targetGame.Path
    }
    if ((Test-AssemblySupportsDarKov $AssemblyPath) -eq 'Unsupported') {
        throw "Selected client ($($targetGame.Path)) does not include GF.DarKov (4.0+) yet."
    }
    if (!$MetadataPath) {
        $cachedMeta = Find-CachedFullMetadata $targetGame.Id
        if ($cachedMeta) {
            Write-Host "Reusing full metadata capture for PID=$($targetGame.Id): $cachedMeta"
            $MetadataPath = $cachedMeta
        } else {
            Write-Host "Capturing full runtime metadata from PID=$($targetGame.Id) (no cache candidate -> full class dump)..."
            $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
            $MetadataPath = Invoke-BindingCollector $targetGame $buildDir $workDir $deadline
        }
    }
}

if (!(Test-Path -LiteralPath $MetadataPath -PathType Leaf)) { throw "Metadata file not found: $MetadataPath" }
if (!(Test-Path -LiteralPath $AssemblyPath -PathType Leaf)) { throw "Assembly file not found: $AssemblyPath" }

$oldPyPath = $env:PYTHONPATH
try {
    Ensure-MatcherPythonDeps $Python
    $diagHeader = Join-Path $workDir 'BindingMigration.preview.h'
    $diagReport = Join-Path $workDir 'diagnostic-report.json'

    Write-Host "Running semantic analysis against baseline: $baselinePath"
    Write-Host "  Metadata : $MetadataPath"
    Write-Host "  Assembly : $AssemblyPath"
    & $Python $matchScript --baseline $baselinePath --metadata $MetadataPath --assembly $AssemblyPath `
        --output $diagHeader --report $diagReport --format header --diagnose
    $matchExit = $LASTEXITCODE
    $reportObj = [IO.File]::ReadAllText($diagReport, [Text.Encoding]::UTF8) | ConvertFrom-Json

    if ($matchExit -ne 0 -or !$reportObj.success) {
        Write-Host ''
        Write-Host "=== PATCH DIAGNOSTIC FAILURE ===" -ForegroundColor Red
        Write-Host "Error: $($reportObj.error)" -ForegroundColor Yellow
        if ($reportObj.diagnostics) {
            Write-Host "Resolved types before stop: $($reportObj.diagnostics.resolvedTypes) / $($reportObj.diagnostics.totalRequiredTypes)"
            foreach ($zt in @($reportObj.diagnostics.zeroCandidateTypes)) {
                Write-Host "  Missing logical type: $($zt.logical) (was $($zt.previousTarget) in $($zt.image))" -ForegroundColor Cyan
                foreach ($cand in @($zt.closestLiveClasses)) {
                    Write-Host "    Candidate: $($cand.name) (overlap=$($cand.shapeOverlapRatio), fields=$($cand.fields), methods=$($cand.methods))"
                }
            }
        }
        Write-Host "Full JSON diagnostic report saved to: $diagReport"
        exit 1
    }

    Write-Host ''
    Write-Host ("ALL BINDINGS VERIFIED: types={0} fields={1} methods={2}" -f `
        $reportObj.counts.types, $reportObj.counts.fields, $reportObj.counts.methods) -ForegroundColor Green
    Write-Host "Report: $diagReport"

    if ($Mode -eq 'Diagnose') {
        Write-Host 'Diagnose complete (no repository files modified). Use -Mode Refresh to roll baseline.json + C++ headers forward.'
        exit 0
    }

    # -Mode Refresh: build refreshed baseline.json, self-verify profile generation, then update repo files
    if (!$SourceTag) {
        $verInfo = Get-ClientResourceInfo (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $AssemblyPath)))))
        $SourceTag = "$(Get-Date -Format 'yyyy-MM-dd') maintainer refresh"
    }
    $newBaseline = Join-Path $workDir 'baseline.new.json'
    $refreshReport = Join-Path $workDir 'refresh-report.json'
    & $Python $matchScript --baseline $baselinePath --metadata $MetadataPath --assembly $AssemblyPath `
        --output $newBaseline --report $refreshReport --format baseline --source $SourceTag
    if ($LASTEXITCODE -ne 0) { throw "Failed to generate refreshed baseline. Report: $refreshReport" }

    $newBaselineObj = [IO.File]::ReadAllText($newBaseline, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $newIdentity = [string]$newBaselineObj.assemblySha256
    if ($newIdentity.Length -ne 64) { throw "Invalid refreshed baseline assemblySha256: $newIdentity" }

    # Round-trip self-test using the newly generated baseline
    $metaObj = [IO.File]::ReadAllText($MetadataPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $verifyProfile = Join-Path $workDir 'verify.bindings'
    $verifyReport = Join-Path $workDir 'verify-report.json'
    & $Python $matchScript --baseline $newBaseline --metadata $MetadataPath --assembly $AssemblyPath `
        --output $verifyProfile --report $verifyReport --format profile `
        --expected-pid ([int]$metaObj.pid) --process-birth ([int64]$metaObj.processBirth) --expected-assembly-hash $newIdentity
    if ($LASTEXITCODE -ne 0) { throw "Round-trip verification of refreshed baseline failed: $verifyReport" }

    $profileHeaderPath = Join-Path $projectRoot 'src/BindingProfile.h'
    $profileHeaderText = [IO.File]::ReadAllText($profileHeaderPath, [Text.Encoding]::UTF8)
    $updatedProfileHeader = [regex]::Replace(
        $profileHeaderText,
        'baselineIdentity\s*=\s*"[0-9a-f]{64}"',
        "baselineIdentity = `"$newIdentity`""
    )
    if ($updatedProfileHeader -notmatch [regex]::Escape($newIdentity)) {
        throw 'Could not update baselineIdentity in src/BindingProfile.h.'
    }

    Copy-Item -LiteralPath $newBaseline -Destination $baselinePath -Force
    Copy-Item -LiteralPath $diagHeader -Destination (Join-Path $projectRoot 'src/BindingMigration.h') -Force
    [IO.File]::WriteAllText($profileHeaderPath, $updatedProfileHeader, [Text.UTF8Encoding]::new($false))

    Write-Host ''
    Write-Host 'BASELINE REFRESH APPLIED:' -ForegroundColor Green
    Write-Host "  update/baseline.json     -> assemblySha256=$newIdentity"
    Write-Host "  src/BindingMigration.h   -> updated"
    Write-Host "  src/BindingProfile.h     -> baselineIdentity=$newIdentity"
    Write-Host 'Next steps: run .\Build.ps1 and .\Package-Release.ps1 to recompile DLL + GF2BindingMatcher.exe with the new baseline.'
} finally {
    $env:PYTHONPATH = $oldPyPath
}
