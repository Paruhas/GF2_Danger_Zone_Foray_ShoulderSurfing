$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BindingCache.ps1')
if ($null -eq $script:BindingQuietMilliseconds) { $script:BindingQuietMilliseconds = 1500 }

function Get-BindingManagedAssembly([string]$Executable) {
    $base = Join-Path (Split-Path -Parent $Executable) 'GF2_Exilium_Data/LocalCache/Data/ClientRes_Windows'
    if (!(Test-Path -LiteralPath $base)) { throw 'Game resource cache (ClientRes_Windows) not found; complete in-game resource updates first.' }
    $candidates = @(Get-ChildItem -LiteralPath $base -Directory | ForEach-Object {
        $path = Join-Path $_.FullName 'Codes/Assembly-CSharp.dll.bytes'
        if (Test-Path -LiteralPath $path -PathType Leaf) { Get-Item -LiteralPath $path }
    } | Sort-Object LastWriteTimeUtc -Descending)
    if (!$candidates.Count) { throw 'Current Assembly-CSharp.dll.bytes not found; complete in-game resource updates first.' }
    # StreamingAssets may contain an older assembly and is never substituted.
    return $candidates[0].FullName
}

function Assert-BindingGame($Game, [long]$Birth) {
    $Game.Refresh()
    if ($Game.HasExited -or $Game.StartTime.ToUniversalTime().ToFileTimeUtc() -ne $Birth) {
        throw 'Game exited or restarted during automatic binding preparation; re-run the launcher.'
    }
    if (@(Get-GameModModules $Game).Count) { throw 'Mod is already loaded in this process; cannot replace active bindings.' }
}

function Get-BindingCodesSnapshot([string]$Executable) {
    $base = Join-Path (Split-Path -Parent $Executable) 'GF2_Exilium_Data/LocalCache/Data/ClientRes_Windows'
    if (!(Test-Path -LiteralPath $base -PathType Container)) { return $null }
    $assembly = try { Get-BindingManagedAssembly $Executable } catch { $null }
    if (!$assembly) { return '' }
    $codesDir = Split-Path -Parent $assembly
    $files = @(Get-ChildItem -LiteralPath $codesDir -Filter '*.dll.bytes' -File -ErrorAction SilentlyContinue |
        Sort-Object Name)
    if (!$files.Count -or ($files | Where-Object { $_.Length -le 0 })) { return '' }
    return ($files | ForEach-Object {
        "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)"
    }) -join "`n"
}

function Wait-BindingIdentity($Game, [string]$Build, [long]$Birth, [datetime]$Deadline,
    [int]$QuietMilliseconds = $script:BindingQuietMilliseconds) {
    $stableSnapshot = ''
    $stableSince = [datetime]::MinValue
    $pollMs = 250
    if ($QuietMilliseconds -gt 0 -and $QuietMilliseconds -lt 250) { $pollMs = [Math]::Max(25, $QuietMilliseconds) }
    while ($true) {
        Assert-BindingGame $Game $Birth
        $snapshot = Get-BindingCodesSnapshot $Game.Path
        $now = Get-Date
        if ($snapshot) {
            if ($snapshot -ne $stableSnapshot) {
                $stableSnapshot = $snapshot
                $stableSince = $now
            }
            if ((($now - $stableSince).TotalMilliseconds -ge $QuietMilliseconds)) {
                try {
                    $identity = Get-BindingIdentity $Game $Build
                    if ((Get-BindingCodesSnapshot $Game.Path) -eq $stableSnapshot) {
                        return $identity
                    }
                } catch [IO.IOException], [UnauthorizedAccessException] {
                    # GameAOTLoader is actively writing or cleaning up Codes; retry until quiet.
                }
                $stableSnapshot = ''
            }
        } else {
            $stableSnapshot = ''
        }
        if ((Get-Date) -ge $Deadline) {
            Assert-BindingGame $Game $Birth
            [void](Get-BindingManagedAssembly $Game.Path)
            throw 'Timed out waiting for game script assemblies (Codes\*.dll.bytes) to settle; finish updating game resources and retry.'
        }
        Start-Sleep -Milliseconds $pollMs
    }
}

function Invoke-BindingCollectorLoad([string]$Loader, [string]$Dll, [int]$GameId) {
    & $Loader $Dll $GameId
    if ($LASTEXITCODE -ne 0) { throw "Metadata collector failed to load (exit code $LASTEXITCODE)." }
}

function Invoke-BindingCollector($Game, [string]$Build, [string]$Run, [datetime]$Deadline) {
    $collectorDir = Join-Path $Run 'collector'
    New-Item -ItemType Directory -Path $collectorDir -Force | Out-Null
    $dll = Join-Path $collectorDir 'GF2BindingDump.dll'
    Copy-Item -LiteralPath (Join-Path $Build 'GF2BindingDump.dll') -Destination $dll
    $candidate = Join-Path $Run 'bindings.candidate'
    if (Test-Path -LiteralPath $candidate) { Copy-Item -LiteralPath $candidate -Destination $collectorDir }
    if (@($Game.Modules | Where-Object ModuleName -eq 'GF2BindingDump.dll').Count) {
        throw 'Metadata collector is still running in this game process; wait for it to finish before retrying.'
    }
    $loaderName = if (Get-Command Get-ModRelease -ErrorAction SilentlyContinue) { (Get-ModRelease).Loader } else { 'GF2Attach.exe' }
    Invoke-BindingCollectorLoad (Join-Path $Build $loaderName) $dll $Game.Id | ForEach-Object { Write-Host ([string]$_) }
    $metadata = Join-Path $collectorDir "metadata-$($Game.Id).json"
    do {
        $Game.Refresh()
        if ($Game.HasExited) { throw 'Game exited during metadata collection.' }
        $loaded = @($Game.Modules | Where-Object ModuleName -eq 'GF2BindingDump.dll').Count
        if ((Test-Path -LiteralPath $metadata) -and !$loaded) { return $metadata }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $Deadline)
    throw 'Timed out waiting for metadata collection. Ensure game login/resource updates have completed; do not re-inject.'
}

function Invoke-BindingMatcher([string]$Matcher, [string]$Baseline, [string]$Metadata,
    [string]$Assembly, [string]$Output, [string]$Report, [int]$GameId, [long]$Birth, [string]$Hash) {
    & $Matcher --baseline $Baseline --metadata $Metadata --assembly $Assembly --output $Output --report $Report `
        --format profile --expected-pid $GameId --process-birth $Birth --expected-assembly-hash $Hash
    if ($LASTEXITCODE -ne 0) { throw "Automatic semantic matcher could not uniquely verify all bindings; loading stopped. Report: $Report" }
}

function Publish-BindingProfile([string]$Generated, [string]$Target, [string]$Run) {
    if (Test-Path -LiteralPath $Target) { Copy-Item -LiteralPath $Target -Destination (Join-Path $Run 'bindings.previous') }
    $pending = "$Target.$([Guid]::NewGuid().ToString('N')).pending"
    try {
        Copy-Item -LiteralPath $Generated -Destination $pending
        Move-Item -LiteralPath $pending -Destination $Target -Force
    } finally {
        if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending -Force }
    }
}

function Prepare-ModBindings($Game, [string]$Build, [datetime]$Deadline) {
    $matcher = Join-Path $Build 'matcher/GF2BindingMatcher.exe'
    $baseline = Join-Path $Build 'matcher/baseline.json'
    $loaderName = if (Get-Command Get-ModRelease -ErrorAction SilentlyContinue) { (Get-ModRelease).Loader } else { 'GF2Attach.exe' }
    foreach ($path in @($matcher, $baseline, (Join-Path $Build 'GF2BindingDump.dll'), (Join-Path $Build $loaderName))) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing automatic matching component (extract full release archive): $path" }
    }
    $birth = $Game.StartTime.ToUniversalTime().ToFileTimeUtc()
    Assert-BindingGame $Game $birth
    $run = Join-Path $PSScriptRoot ('.cache/bindings/' + $Game.Id + '-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $run -Force | Out-Null
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $identity = Wait-BindingIdentity $Game $Build $birth $Deadline
    if ((Get-Command Test-AssemblySupportsDarKov -ErrorAction SilentlyContinue) -and
        (Test-AssemblySupportsDarKov $identity.Assembly) -eq 'Unsupported') {
        throw 'This game build does not include Danger Zone Foray (GF.DarKov 4.0+) yet; mod injection skipped.'
    }
    $candidate = Join-Path $run 'bindings.candidate'
    $cached = Read-BindingCache $identity $candidate $Game.Id $birth
    if ($cached) { Write-Host 'Game and mod files unchanged; verifying cached bindings against live process...' }
    Write-Host "Collecting and matching runtime bindings for PID=$($Game.Id)..."
    $metadata = Invoke-BindingCollector $Game $Build $run $Deadline
    Write-Host ("Metadata captured in {0:F1} s; running semantic verification..." -f $timer.Elapsed.TotalSeconds)
    # The matcher parses this large capture once and checks complete, PID and
    # process birth before issuing a profile. PowerShell reads only its small
    # verified report; materializing the same class graph here costs ~25 s.
    Assert-BindingGame $Game $birth
    $assembly = $identity.Assembly
    $hash = $identity.Hash
    $generated = Join-Path $run 'bindings.generated'
    $report = Join-Path $run 'matching.json'
    $verification = Read-CachedBindingVerification $metadata $Game.Id $birth $hash
    if ($verification) {
        if (!$cached) { throw 'Collector verified an unrequested cache' }
        Copy-Item -LiteralPath $candidate -Destination $generated
        $result = @{ success=$true; format='profile'; pid=$Game.Id; processBirth=$birth; assemblySha256=$hash;
            counts=$verification.counts; cache=$true; liveMetadataVerified=$true }
        [IO.File]::WriteAllText($report,($result | ConvertTo-Json -Depth 4),[Text.UTF8Encoding]::new($false))
    } else {
        Invoke-BindingMatcher $matcher $baseline $metadata $assembly $generated $report $Game.Id $birth $hash
    }
    $result = [IO.File]::ReadAllText($report, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if (!$result.success -or $result.format -ne 'profile' -or $result.pid -ne $Game.Id -or
        $result.processBirth -ne $birth -or $result.assemblySha256 -ne $hash -or
        !(Test-Path -LiteralPath $generated -PathType Leaf)) { throw "Automatic binding report validation failed: $report" }
    Assert-BindingGame $Game $birth
    if ((Get-BindingIdentity $Game $Build).Key -ne $identity.Key) {
        throw 'Game resources changed during binding preparation; finish updating and retry.'
    }
    Publish-BindingProfile $generated (Join-Path $Build 'GF2ShoulderSurfing.bindings') $run
    Save-BindingCache $identity $generated
    $timer.Stop()
    Write-Host "Bindings verified: types=$($result.counts.types) fields=$($result.counts.fields) methods=$($result.counts.methods). No DLL recompile required."
    Write-Host ("Total capture + match time: {0:F1} s." -f $timer.Elapsed.TotalSeconds)
    Write-Host "Match report: $report"
}
