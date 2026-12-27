param([int]$GamePid = 0, [int]$TimeoutSeconds = 180, [string]$Client = '')
$ErrorActionPreference = 'Stop'
$buildDir = Join-Path $PSScriptRoot 'build'
$helperScript = Join-Path $PSScriptRoot 'Run-GameAndMod.ps1'
if (!(Test-Path -LiteralPath $helperScript)) { $helperScript = Join-Path $PSScriptRoot 'Start-GameAndMod.ps1' }
. $helperScript -TimeoutSeconds $TimeoutSeconds
. (Join-Path $PSScriptRoot 'Prepare-Bindings.ps1')
$release = Get-ModRelease
$loader = Join-Path $buildDir $release.Loader
$dll = Join-Path $buildDir $release.Dll
if (!(Test-Path -LiteralPath $loader) -or !(Test-Path -LiteralPath $dll)) { throw 'Run Build.ps1 or extract the full release package first.' }
$gameProcesses = @(Get-Process -Name GF2_Exilium -ErrorAction SilentlyContinue)
if (!$gameProcesses.Count) {
    throw 'No running GF2_Exilium.exe process found. Start the game first or use Run-GameAndMod.cmd.'
}
if ($GamePid -eq 0) {
    if (Get-Command Select-RunningGameProcess -ErrorAction SilentlyContinue) {
        $picked = Select-RunningGameProcess -Processes $gameProcesses -RequestedClient $Client
        $GamePid = $picked.Pid
    } else {
        if ($gameProcesses.Count -ne 1) { throw 'Multiple games running. Specify -GamePid.' }
        $GamePid = $gameProcesses[0].Id
    }
}
$selectedGame = $gameProcesses | Where-Object Id -EQ $GamePid | Select-Object -First 1
if (!$selectedGame) { throw "PID $GamePid is not a running GF2_Exilium process." }

$selectedExe = try { $selectedGame.Path } catch { $null }
if ($selectedExe -and (Get-Command Get-ClientResourceInfo -ErrorAction SilentlyContinue)) {
    $resInfo = Get-ClientResourceInfo $selectedExe
    if ($resInfo.DarKovState -eq 'Unsupported') {
        throw "Selected game process (PID=$GamePid, version=$($resInfo.ClientVersion)) does not contain Danger Zone Foray (GF.DarKov 4.0+) yet. Mod injection skipped."
    }
}

Write-Host "Version=$($release.Version); automatic semantic matching and runtime validation for PID=$GamePid."
$loaded = @($selectedGame.Modules | Where-Object { $_.ModuleName -like 'GF2ShoulderSurfing*.dll' })
if ($loaded | Where-Object { $_.ModuleName -ne $release.Dll -or [IO.Path]::GetFullPath($_.FileName) -ne [IO.Path]::GetFullPath($dll) }) {
    throw 'Another mod version/path is loaded in this process. Exit and restart the game first.'
}
$logPath = [IO.Path]::ChangeExtension($dll, '.log')
[long]$offset = 0
if (!$loaded.Count -and (Test-Path -LiteralPath $logPath)) { $offset = (Get-Item -LiteralPath $logPath).Length }
$lease = [Threading.Mutex]::new($false, "Local\GF2ShoulderSurfing-Attach-$GamePid")
$globalLease = [Threading.Mutex]::new($false, 'Local\GF2ShoulderSurfing-AttachGlobal')
$ownsLease = $false
$ownsGlobalLease = $false
try {
    try { $ownsLease = $lease.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ownsLease = $true }
    if (!$ownsLease) { throw "Another attach script is already processing PID=$GamePid; wait for it to finish." }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $selectedGame.Refresh()
    $loaded = @(Get-GameModModules $selectedGame)
    if ($loaded.Count) {
        if ($loaded | Where-Object { $_.ModuleName -ne $release.Dll -or [IO.Path]::GetFullPath($_.FileName) -ne [IO.Path]::GetFullPath($dll) }) {
            throw 'Another mod version/path is loaded in this process. Exit and restart the game first.'
        }
        $offset = 0
        Wait-ModReady $selectedGame $logPath $offset $deadline
    } else {
        Wait-GameReady $selectedGame $deadline
        $waitMs = [Math]::Max(1000, [int][Math]::Min([int]::MaxValue, (($deadline - (Get-Date)).TotalMilliseconds)))
        try { $ownsGlobalLease = $globalLease.WaitOne($waitMs) } catch [Threading.AbandonedMutexException] { $ownsGlobalLease = $true }
        if (!$ownsGlobalLease) { throw 'Timed out waiting for another client''s binding attachment to finish.' }
        if (Test-Path -LiteralPath $logPath) { $offset = (Get-Item -LiteralPath $logPath).Length }
        Prepare-ModBindings $selectedGame $buildDir $deadline
        & $loader $dll $GamePid
        if ($LASTEXITCODE -ne 0) { throw "Attach failed, exit code $LASTEXITCODE" }
        Wait-ModReady $selectedGame $logPath $offset $deadline
    }
} finally {
    if ($ownsGlobalLease) { $globalLease.ReleaseMutex() }
    $globalLease.Dispose()
    if ($ownsLease) { $lease.ReleaseMutex() }
    $lease.Dispose()
}
Write-Host "READY: runtime initialized for PID=$GamePid. Initialization log: $logPath"
