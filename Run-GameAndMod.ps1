param([int]$TimeoutSeconds = 180, [switch]$WaitOnFailure, [string]$Client = '')
$ErrorActionPreference = 'Stop'

# Shared by the launcher, manual attach, build and package scripts.
function Get-ModRelease {
    $loader = 'GF2Loader.exe'
    if (!(Test-Path -LiteralPath (Join-Path (Join-Path $PSScriptRoot 'build') $loader)) -and (Test-Path -LiteralPath (Join-Path (Join-Path $PSScriptRoot 'build') 'GF2Attach.exe'))) {
        $loader = 'GF2Attach.exe'
    }
    return [pscustomobject]@{ Version = '0.59.1.1'; Dll = 'GF2ShoulderSurfingV59.dll'; Loader = $loader }
}

function Write-LauncherLog([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') [PID=$PID] $Message"
    if ($script:LauncherLog) {
        $mutex = [Threading.Mutex]::new($false, 'Local\GF2ShoulderSurfing-LauncherLog')
        $locked = $false
        try {
            try { $locked = $mutex.WaitOne(2000) } catch [Threading.AbandonedMutexException] { $locked = $true }
            $previous = [IO.Path]::ChangeExtension($script:LauncherLog, 'previous.log')
            if ((Test-Path -LiteralPath $script:LauncherLog) -and (Get-Item -LiteralPath $script:LauncherLog).Length -ge 1MB) {
                Move-Item -LiteralPath $script:LauncherLog -Destination $previous -Force
            }
            [IO.File]::AppendAllText($script:LauncherLog, "$line`r`n", [Text.UTF8Encoding]::new($false))
        } finally {
            if ($locked) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
    }
    Write-Host $Message
}

function Import-LocalEnv([string]$Path = (Join-Path $PSScriptRoot '.env')) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    foreach ($rawLine in Get-Content -LiteralPath $Path -Encoding UTF8) {
        $line = $rawLine.Trim()
        if (!$line -or $line.StartsWith('#')) { continue }
        $sep = $line.IndexOf('=')
        if ($sep -lt 1) { continue }
        $key = $line.Substring(0, $sep).Trim()
        $val = $line.Substring($sep + 1).Trim().Trim('"').Trim("'")
        if ($key -and [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable($key, 'Process'))) {
            [Environment]::SetEnvironmentVariable($key, $val, 'Process')
        }
    }
}

$gameClientModule = Join-Path $PSScriptRoot 'GameClient.ps1'
if (Test-Path -LiteralPath $gameClientModule -PathType Leaf) {
    . $gameClientModule
}

function Get-InstalledGameExecutable {
    Import-LocalEnv
    if (Get-Command Resolve-StartupGameClient -ErrorAction SilentlyContinue) {
        $selected = Resolve-StartupGameClient -RequestedClient $Client
        $script:ResolvedStartupClient = $selected
        return $selected.Executable
    }
    if (![string]::IsNullOrWhiteSpace($env:GF2_GAME_EXE)) {
        $configured = $env:GF2_GAME_EXE.Trim().Trim('"')
        if (Test-Path -LiteralPath $configured -PathType Leaf) { return $configured }
        throw "GF2_GAME_EXE in .env does not exist: $configured"
    }
    try {
        $key = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\GF2Exilium'
        $value = (Get-ItemProperty -LiteralPath $key -Name InstPath -ErrorAction Stop).InstPath
        if (![string]::IsNullOrWhiteSpace($value)) {
            $installRoot = [IO.Path]::GetFullPath(([string]$value).Trim().Trim('"'))
            $executable = Join-Path $installRoot 'GF2 Game/GF2_Exilium.exe'
            if (Test-Path -LiteralPath $executable -PathType Leaf) { return $executable }
        }
    } catch {}
    $candidates = @(
        'C:\Program Files\bilibili Game\GF2_Exilium\Games\GF2_Exilium.exe',
        'D:\Program Files\bilibili Game\GF2_Exilium\Games\GF2_Exilium.exe'
    )
    foreach ($cand in $candidates) {
        if (Test-Path -LiteralPath $cand -PathType Leaf) { return $cand }
    }
    throw 'Game not found (GF2_Exilium.exe). Run Run-GameAndMod.cmd to browse for your game folder, or launch the game manually and run Attach-Mod.cmd.'
}
$script:DefaultGetInstalledGameExecutable = (Get-Command Get-InstalledGameExecutable).ScriptBlock

function Get-TargetGame([string]$Executable) {
    $matchingGames = @(Get-Process -Name GF2_Exilium -ErrorAction SilentlyContinue | Where-Object {
        try { [string]::Equals($_.Path, $Executable, [StringComparison]::OrdinalIgnoreCase) } catch { $false }
    })
    if ($matchingGames.Count -gt 1) { throw "Multiple GF2_Exilium processes are running from the same path ($Executable). Keep only one instance per client." }
    if ($matchingGames.Count -eq 1) { return $matchingGames[0] }
    return $null
}

function Get-GameModModules($Game) {
    return @($Game.Modules | Where-Object { $_.ModuleName -like 'GF2ShoulderSurfing*.dll' })
}

function Wait-GameReady($Game, [datetime]$Deadline) {
    while ((Get-Date) -lt $Deadline) {
        $Game.Refresh()
        if ($Game.HasExited) { throw 'Game exited while waiting for startup.' }
        $modules = @($Game.Modules | ForEach-Object ModuleName)
        $age = ((Get-Date) - $Game.StartTime).TotalSeconds
        if ($modules -contains 'GameAssembly.dll' -and $modules -contains 'UnityPlayer.dll' -and
            $Game.MainWindowHandle -ne [IntPtr]::Zero -and $age -ge 10) { return }
        Start-Sleep -Milliseconds 500
    }
    throw 'Timed out waiting for game startup. Confirm the game can start normally.'
}

# Read only bytes appended after this loading attempt. Old READY messages may
# exist in a reused file and must never be treated as this attempt's success.
function Read-AppendedModLog([string]$Path, [long]$Offset) {
    if (!(Test-Path -LiteralPath $Path)) { return '' }
    $sharing = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    try {
        $file = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $sharing)
        try {
            if ($file.Length -lt $Offset) { $Offset = 0 } # runtime log rotation
            [void]$file.Seek($Offset, [IO.SeekOrigin]::Begin)
            $reader = New-Object IO.StreamReader($file, [Text.Encoding]::UTF8, $true, 4096, $true)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $file.Dispose() }
    } catch [IO.IOException] {
        return ''
    }
}

function Get-ModInitializationState([string]$Text, [int]$GameId) {
    $lines = @($Text -split '\r?\n' | Where-Object { $_ -match "PID=$GameId(?:\s|$)" })
    if ($lines | Where-Object { $_ -match 'INITIALIZATION FAILED:|ERROR:.*disabled' }) { return 'failed' }
    if ($lines | Where-Object { $_ -match '\bREADY:' }) { return 'ready' }
    return 'waiting'
}

function Wait-ModReady($Game, [string]$LogPath, [long]$Offset, [datetime]$Deadline) {
    while ((Get-Date) -lt $Deadline) {
        $Game.Refresh()
        if ($Game.HasExited) { throw 'Game exited during mod initialization. Keep the build directory logs for inspection.' }
        $text = Read-AppendedModLog $LogPath $Offset
        $state = Get-ModInitializationState $text $Game.Id
        if ($state -eq 'failed') { throw "Mod initialization failed. Check log: $LogPath" }
        if ($state -eq 'ready') { return }
        Start-Sleep -Milliseconds 250
    }
    throw "Timed out waiting for mod READY. Check $LogPath and ensure login/resource updates have completed; do not re-inject."
}

function Invoke-ModAttach([int]$GameId, [int]$WaitSeconds = 180) {
    & (Join-Path $PSScriptRoot 'Attach-Mod.ps1') -GamePid $GameId -TimeoutSeconds $WaitSeconds | ForEach-Object { Write-LauncherLog ([string]$_) }
    if (!$?) { throw 'Attach-Mod.ps1 execution failed.' }
}

function Invoke-OneClickStartup {
    $script:LauncherLog = Join-Path $PSScriptRoot 'build/GF2ShoulderSurfing-launcher.log'
    $script:ResolvedStartupClient = $null
    try {
        $build = Join-Path $PSScriptRoot 'build'
        if (!(Test-Path -LiteralPath $build -PathType Container)) { throw 'Missing build directory. Extract the full release archive or run Build.ps1 first.' }
        Write-LauncherLog 'Starting one-click launcher.'
        $release = Get-ModRelease
        $dll = Join-Path $build $release.Dll
        $loader = Join-Path $build $release.Loader
        if (!(Test-Path -LiteralPath $dll) -or !(Test-Path -LiteralPath $loader)) { throw 'Missing mod DLL or loader binary in build directory. Use the full release package.' }
        $usingDefaultResolver = ((Get-Command Get-InstalledGameExecutable).ScriptBlock -eq $script:DefaultGetInstalledGameExecutable)
        $executable = Get-InstalledGameExecutable
        $selectedClient = $script:ResolvedStartupClient
        if (!$selectedClient) {
            $selectedClient = [pscustomobject]@{
                Id = 'custom'; Label = 'Game Client'; Executable = $executable
                SteamAppId = ''; SteamExe = ''; ClientVersion = 'Unknown'; DarKovState = 'Unknown'
            }
        }
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        Write-LauncherLog "Version=$($release.Version) Client=$($selectedClient.Label) Game=$executable"
        Write-LauncherLog 'Automatic semantic matching on first load; validates runtime APIs, ABI, and all bindings for the target PID.'
        $game = Get-TargetGame $executable
        $freshLaunch = $false
        if (!$game) {
            Write-LauncherLog "Launching $($selectedClient.Label)..."
            $freshLaunch = $true
            if ($usingDefaultResolver -and $selectedClient.SteamAppId -and (Get-Command Start-GameClientProcess -ErrorAction SilentlyContinue)) {
                $game = Start-GameClientProcess $selectedClient $deadline
            } else {
                # The game is an interactive application the user explicitly wants
                # to open; no visible helper or service is launched.
                $game = Start-Process -FilePath $executable -WorkingDirectory (Split-Path -Parent $executable) -PassThru
            }
        } else {
            Write-LauncherLog "Reusing running game process PID=$($game.Id)."
        }

        try {
            Wait-GameReady $game $deadline
        } catch {
            if ($freshLaunch) {
                $respawnDeadline = (Get-Date).AddSeconds(8)
                $respawned = $null
                while ((Get-Date) -lt $respawnDeadline -and !$respawned) {
                    Start-Sleep -Milliseconds 500
                    $respawned = Get-TargetGame $executable
                    if ($respawned -and $respawned.Id -eq $game.Id) { $respawned = $null }
                }
                if ($respawned) {
                    Write-LauncherLog "Detected launcher/Steam process handoff to PID=$($respawned.Id); continuing wait..."
                    $game = $respawned
                    Wait-GameReady $game $deadline
                } else {
                    throw
                }
            } else {
                throw
            }
        }

        $darKovState = $selectedClient.DarKovState
        $clientVersion = $selectedClient.ClientVersion
        if ($usingDefaultResolver -and (Get-Command Get-ClientResourceInfo -ErrorAction SilentlyContinue)) {
            $liveRes = Get-ClientResourceInfo $executable
            $darKovState = $liveRes.DarKovState
            $clientVersion = $liveRes.ClientVersion
        }
        if ($darKovState -eq 'Unsupported') {
            Write-LauncherLog "LAUNCHED (NO MOD): $($selectedClient.Label) (PID=$($game.Id), version=$clientVersion) started normally."
            Write-LauncherLog "SKIPPED MOD INJECTION: Client version $clientVersion does not include Danger Zone Foray (GF.DarKov 4.0+) yet. Once this server updates to 4.0+, mod injection will activate automatically."
            if ($WaitOnFailure) { Start-Sleep -Seconds 4 }
            return 0
        }

        $loaded = @(Get-GameModModules $game)
        if ($loaded | Where-Object { $_.ModuleName -ne $release.Dll }) { throw 'Another mod version is already loaded in this game process. Exit and restart the game first.' }
        $logPath = [IO.Path]::ChangeExtension($dll, '.log')
        [long]$offset = 0
        if ($loaded.Count) {
            if ([IO.Path]::GetFullPath($loaded[0].FileName) -ne [IO.Path]::GetFullPath($dll)) { throw 'The same mod DLL name is already loaded from another folder. Restart the game first.' }
            # Already loaded: check its READY for the current process instead
            # of increasing LoadLibrary reference counts or resetting camera.
            Write-LauncherLog 'Mod is already loaded in this process; verifying initialization status.'
        } else {
            if (Test-Path -LiteralPath $logPath) { $offset = (Get-Item -LiteralPath $logPath).Length }
            Write-LauncherLog "Attaching $($release.Dll) to PID=$($game.Id)..."
            Invoke-ModAttach $game.Id ([Math]::Max(1, [int][Math]::Ceiling(($deadline - (Get-Date)).TotalSeconds)))
        }
        Wait-ModReady $game $logPath $offset $deadline
        Write-LauncherLog "SUCCESS: Mod READY for PID=$($game.Id). Press F7 for shoulder view, F10 for settings."
        return 0
    } catch {
        if ($_.Exception.Message -match 'Selection cancelled by user') {
            try { Write-LauncherLog 'CANCELLED: Client selection cancelled by user.' } catch {}
            return 1
        }
        $message = "FAILED: $($_.Exception.Message)"
        try { Write-LauncherLog $message } catch { Write-Host $message }
        if ($WaitOnFailure) { [void](Read-Host 'Startup failed; press Enter to close this window (logs saved in build directory)') }
        return 1
    }
}

if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-OneClickStartup) }
