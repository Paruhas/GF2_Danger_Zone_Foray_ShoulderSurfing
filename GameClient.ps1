$ErrorActionPreference = 'Stop'

$script:KnownSteamApps = @(
    [pscustomobject]@{ AppId = '3308670'; Label = 'Steam (Global - HaoPlay)' },
    [pscustomobject]@{ AppId = '3347400'; Label = 'Steam (Global - Darkwinter)' }
)

function Test-IsUnityGameDirectory([string]$Directory) {
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $false }
    if (!(Test-Path -LiteralPath $Directory -PathType Container)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Directory 'GF2_Exilium.exe') -PathType Leaf) -and
           (Test-Path -LiteralPath (Join-Path $Directory 'GameAssembly.dll') -PathType Leaf) -and
           (Test-Path -LiteralPath (Join-Path $Directory 'GF2_Exilium_Data') -PathType Container)
}

function Format-CleanCandidatePath([string]$RawPath) {
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return $null }
    $trimmed = $RawPath.Trim()
    if ($trimmed.StartsWith('"')) {
        $endQuote = $trimmed.IndexOf('"', 1)
        if ($endQuote -gt 1) { $trimmed = $trimmed.Substring(1, $endQuote - 1) }
    } else {
        $exeIdx = $trimmed.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
        if ($exeIdx -gt 0) { $trimmed = $trimmed.Substring(0, $exeIdx + 4) }
    }
    $trimmed = $trimmed.Trim().Trim('"').Trim("'")
    if (!$trimmed) { return $null }
    try { return [IO.Path]::GetFullPath($trimmed) } catch { return $null }
}

function Resolve-UnityGameExecutable([string]$InputPath) {
    $cleaned = Format-CleanCandidatePath $InputPath
    if (!$cleaned) { return $null }
    $baseDir = if (Test-Path -LiteralPath $cleaned -PathType Container) {
        $cleaned
    } elseif (Test-Path -LiteralPath $cleaned -PathType Leaf) {
        Split-Path -Parent $cleaned
    } else {
        $parent = Split-Path -Parent $cleaned
        if ($parent -and (Test-Path -LiteralPath $parent -PathType Container)) { $parent } else { return $null }
    }
    $parentDir = Split-Path -Parent $baseDir
    $candidateDirs = @($baseDir, (Join-Path $baseDir 'Games'), (Join-Path $baseDir 'GF2 Game'))
    if ($parentDir) {
        $candidateDirs += @((Join-Path $parentDir 'Games'), (Join-Path $parentDir 'GF2 Game'))
    }
    foreach ($dir in $candidateDirs) {
        if (Test-IsUnityGameDirectory $dir) {
            return [IO.Path]::GetFullPath((Join-Path $dir 'GF2_Exilium.exe'))
        }
    }
    return $null
}

function Test-AssemblySupportsDarKov([string]$AssemblyPath) {
    if ([string]::IsNullOrWhiteSpace($AssemblyPath) -or !(Test-Path -LiteralPath $AssemblyPath -PathType Leaf)) {
        return 'Unknown'
    }
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($AssemblyPath)
    $sharing = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $latin1 = [Text.Encoding]::GetEncoding(28591)
    $needle = 'DarKovGameRoot'
    $stream = [IO.File]::Open($resolved, [IO.FileMode]::Open, [IO.FileAccess]::Read, $sharing)
    try {
        if ($stream.Length -lt 64) { return 'Unknown' }
        $mz = New-Object byte[] 2
        if ($stream.Read($mz, 0, 2) -ne 2 -or $mz[0] -ne 0x4D -or $mz[1] -ne 0x5A) {
            return 'Unknown'
        }
        [void]$stream.Seek(0, [IO.SeekOrigin]::Begin)
        $buffer = New-Object byte[] (4 * 1024 * 1024)
        $carry = ''
        while ($true) {
            $read = $stream.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $chunk = $carry + $latin1.GetString($buffer, 0, $read)
            if ($chunk.IndexOf($needle, [StringComparison]::Ordinal) -ge 0) {
                return 'Supported'
            }
            $keep = [Math]::Min(32, $chunk.Length)
            $carry = if ($keep -gt 0) { $chunk.Substring($chunk.Length - $keep) } else { '' }
        }
        return 'Unsupported'
    } finally {
        $stream.Dispose()
    }
}

function Get-ClientResourceInfo([string]$Executable) {
    $version = 'Unpacked on launch'
    $assembly = $null
    $darKov = 'Unknown'
    if (![string]::IsNullOrWhiteSpace($Executable)) {
        $resRoot = Join-Path (Split-Path -Parent $Executable) 'GF2_Exilium_Data/LocalCache/Data/ClientRes_Windows'
        if (Test-Path -LiteralPath $resRoot -PathType Container) {
            $dirs = @(Get-ChildItem -LiteralPath $resRoot -Directory -ErrorAction SilentlyContinue)
            $withCodes = @($dirs | ForEach-Object {
                $cand = Join-Path $_.FullName 'Codes/Assembly-CSharp.dll.bytes'
                if (Test-Path -LiteralPath $cand -PathType Leaf) {
                    [pscustomobject]@{ Version = $_.Name; Item = (Get-Item -LiteralPath $cand) }
                }
            } | Sort-Object { $_.Item.LastWriteTimeUtc } -Descending)
            if ($withCodes.Count -gt 0) {
                $version = $withCodes[0].Version
                $assembly = $withCodes[0].Item.FullName
                $darKov = try { Test-AssemblySupportsDarKov $assembly } catch { 'Unknown' }
            } elseif ($dirs.Count -gt 0) {
                $version = ($dirs | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).Name
            }
        }
    }
    return [pscustomobject]@{ ClientVersion = $version; Assembly = $assembly; DarKovState = $darKov }
}

function Get-VdfKeyValue([string]$Content, [string]$Key) {
    $escaped = [regex]::Escape($Key)
    $m = [regex]::Match($Content, '"' + $escaped + '"\s+"([^"]*)"', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($m.Success) { return ($m.Groups[1].Value -replace '\\\\', '\') }
    return $null
}

function Get-SteamLibraryRoots([string]$SteamPath) {
    $roots = New-Object 'System.Collections.Generic.List[string]'
    if (![string]::IsNullOrWhiteSpace($SteamPath)) {
        $fullSteam = Format-CleanCandidatePath $SteamPath
        if ($fullSteam -and (Test-Path -LiteralPath $fullSteam -PathType Container)) {
            $roots.Add($fullSteam)
            $vdf = Join-Path $fullSteam 'steamapps/libraryfolders.vdf'
            if (Test-Path -LiteralPath $vdf -PathType Leaf) {
                $raw = [IO.File]::ReadAllText($vdf, [Text.Encoding]::UTF8)
                foreach ($m in [regex]::Matches($raw, '"path"\s+"([^"]+)"', [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
                    $libPath = Format-CleanCandidatePath ($m.Groups[1].Value -replace '\\\\', '\')
                    if ($libPath -and (Test-Path -LiteralPath $libPath -PathType Container) -and
                        !($roots | Where-Object { [string]::Equals($_, $libPath, [StringComparison]::OrdinalIgnoreCase) })) {
                        $roots.Add($libPath)
                    }
                }
            }
        }
    }
    return @($roots)
}

function Get-SteamMetadataForExecutable([string]$Executable, [string]$DefaultSteamExe = '') {
    if ([string]::IsNullOrWhiteSpace($Executable)) { return $null }
    $gameDir = Split-Path -Parent $Executable
    $commonDir = Split-Path -Parent $gameDir
    if (!$commonDir -or [IO.Path]::GetFileName($commonDir) -notmatch '^common$') { return $null }
    $steamAppsDir = Split-Path -Parent $commonDir
    if (!$steamAppsDir -or [IO.Path]::GetFileName($steamAppsDir) -notmatch '^steamapps$') { return $null }
    $installFolderName = [IO.Path]::GetFileName($gameDir)
    foreach ($known in $script:KnownSteamApps) {
        $acf = Join-Path $steamAppsDir ("appmanifest_$($known.AppId).acf")
        if (Test-Path -LiteralPath $acf -PathType Leaf) {
            $raw = [IO.File]::ReadAllText($acf, [Text.Encoding]::UTF8)
            $installDir = Get-VdfKeyValue $raw 'installdir'
            if ($installDir -and [string]::Equals($installDir, $installFolderName, [StringComparison]::OrdinalIgnoreCase)) {
                $launcher = Get-VdfKeyValue $raw 'LauncherPath'
                if (!$launcher) { $launcher = $DefaultSteamExe }
                return [pscustomobject]@{ AppId = $known.AppId; Label = $known.Label; SteamExe = (Format-CleanCandidatePath $launcher) }
            }
        }
    }
    return $null
}

function Get-SteamGameClients([string]$SteamPath = '', [string]$SteamExe = '') {
    if (!$SteamPath) {
        $reg = Get-ItemProperty -LiteralPath 'Registry::HKEY_CURRENT_USER\Software\Valve\Steam' -ErrorAction SilentlyContinue
        if ($reg) {
            if ($reg.SteamPath) { $SteamPath = [string]$reg.SteamPath }
            if (!$SteamExe -and $reg.SteamExe) { $SteamExe = [string]$reg.SteamExe }
        }
    }
    $cleanSteamExe = Format-CleanCandidatePath $SteamExe
    if (!$cleanSteamExe -and $SteamPath) {
        $candSteamExe = Format-CleanCandidatePath (Join-Path $SteamPath 'steam.exe')
        if ($candSteamExe -and (Test-Path -LiteralPath $candSteamExe -PathType Leaf)) { $cleanSteamExe = $candSteamExe }
    }
    $found = @()
    foreach ($lib in (Get-SteamLibraryRoots $SteamPath)) {
        $steamApps = Join-Path $lib 'steamapps'
        foreach ($known in $script:KnownSteamApps) {
            $acf = Join-Path $steamApps ("appmanifest_$($known.AppId).acf")
            if (!(Test-Path -LiteralPath $acf -PathType Leaf)) { continue }
            $raw = [IO.File]::ReadAllText($acf, [Text.Encoding]::UTF8)
            $installDir = Get-VdfKeyValue $raw 'installdir'
            if (!$installDir) { continue }
            $exe = Resolve-UnityGameExecutable (Join-Path (Join-Path $steamApps 'common') $installDir)
            if (!$exe) { continue }
            $launcher = Format-CleanCandidatePath (Get-VdfKeyValue $raw 'LauncherPath')
            if (!$launcher -or !(Test-Path -LiteralPath $launcher -PathType Leaf)) { $launcher = $cleanSteamExe }
            $found += [pscustomobject]@{
                Id = 'steam'
                Label = $known.Label
                Executable = $exe
                SteamAppId = $known.AppId
                SteamExe = $launcher
            }
        }
    }
    $uninstSubPaths = @(
        'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($known in $script:KnownSteamApps) {
        foreach ($subPath in $uninstSubPaths) {
            try {
                $regKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$subPath\Steam App $($known.AppId)")
                if ($regKey) {
                    try {
                        $loc = [string]$regKey.GetValue('InstallLocation', '')
                        if ($loc) {
                            $exe = Resolve-UnityGameExecutable $loc
                            if ($exe) {
                                $found += [pscustomobject]@{
                                    Id = 'steam'
                                    Label = $known.Label
                                    Executable = $exe
                                    SteamAppId = $known.AppId
                                    SteamExe = $cleanSteamExe
                                }
                            }
                        }
                    } finally { $regKey.Dispose() }
                }
            } catch {}
        }
    }
    return $found
}

function Get-SavedClientsFilePath {
    return (Join-Path (Join-Path $PSScriptRoot 'build') 'saved-clients.json')
}

function Get-SavedClientPaths([string]$FilePath = (Get-SavedClientsFilePath)) {
    if (!(Test-Path -LiteralPath $FilePath -PathType Leaf)) { return @() }
    try {
        $obj = [IO.File]::ReadAllText($FilePath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($obj -and $obj.paths) {
            return @($obj.paths | ForEach-Object { Resolve-UnityGameExecutable ([string]$_) } | Where-Object { $_ })
        }
    } catch {}
    return @()
}

function Save-CustomClientPath([string]$Executable, [string]$FilePath = (Get-SavedClientsFilePath)) {
    $resolved = Resolve-UnityGameExecutable $Executable
    if (!$resolved) { return $null }
    $existing = @(Get-SavedClientPaths $FilePath)
    if (!($existing | Where-Object { [string]::Equals($_, $resolved, [StringComparison]::OrdinalIgnoreCase) })) {
        $existing += $resolved
    }
    $parent = Split-Path -Parent $FilePath
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $payload = @{ schema = 1; paths = @($existing) } | ConvertTo-Json -Depth 3
    [IO.File]::WriteAllText($FilePath, $payload, [Text.UTF8Encoding]::new($false))
    return $resolved
}

function Get-ClientKindFromPath([string]$Executable) {
    $steamMeta = Get-SteamMetadataForExecutable $Executable
    if ($steamMeta) {
        return [pscustomobject]@{ Id = 'steam'; Label = $steamMeta.Label; SteamAppId = $steamMeta.AppId; SteamExe = $steamMeta.SteamExe }
    }
    if ($Executable -match 'bilibili' -or $Executable -match '\\Games\\GF2_Exilium\.exe$') {
        return [pscustomobject]@{ Id = 'bilibili'; Label = 'Bilibili (CN Server)'; SteamAppId = ''; SteamExe = '' }
    }
    if ($Executable -match '\\GF2 Game\\GF2_Exilium\.exe$') {
        return [pscustomobject]@{ Id = 'official'; Label = 'Official Standalone Launcher'; SteamAppId = ''; SteamExe = '' }
    }
    if ($Executable -match 'steamapps\\common\\') {
        return [pscustomobject]@{ Id = 'steam'; Label = 'Steam (Global Server)'; SteamAppId = ''; SteamExe = '' }
    }
    return [pscustomobject]@{ Id = 'custom'; Label = 'Custom Game Client'; SteamAppId = ''; SteamExe = '' }
}

function Add-UniqueClientRecord($List, [string]$Id, [string]$Label, [string]$CandidatePath, [string]$SteamAppId = '', [string]$SteamExe = '') {
    $exe = Resolve-UnityGameExecutable $CandidatePath
    if (!$exe) { return }
    $existing = $List | Where-Object { [string]::Equals($_.Executable, $exe, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
    if ($existing) {
        if (!$existing.SteamAppId -and $SteamAppId) { $existing.SteamAppId = $SteamAppId }
        if (!$existing.SteamExe -and $SteamExe) { $existing.SteamExe = $SteamExe }
        return
    }
    if (!$SteamAppId) {
        $inferred = Get-ClientKindFromPath $exe
        if ($Id -eq 'custom') { $Id = $inferred.Id; $Label = $inferred.Label }
        if ($inferred.SteamAppId) { $SteamAppId = $inferred.SteamAppId }
        if (!$SteamExe -and $inferred.SteamExe) { $SteamExe = $inferred.SteamExe }
    }
    $res = Get-ClientResourceInfo $exe
    $List.Add([pscustomobject]@{
        Id = $Id
        Label = $Label
        Executable = $exe
        SteamAppId = [string]$SteamAppId
        SteamExe = [string]$SteamExe
        ClientVersion = $res.ClientVersion
        Assembly = $res.Assembly
        DarKovState = $res.DarKovState
        RunningPid = 0
        ModLoaded = $false
    })
}

function Update-ClientsLiveProcessState($Clients) {
    $procs = @(Get-Process -Name GF2_Exilium -ErrorAction SilentlyContinue)
    foreach ($c in $Clients) {
        $c.RunningPid = 0
        $c.ModLoaded = $false
        $matched = @($procs | Where-Object {
            $p = try { $_.Path } catch { $null }
            $p -and [string]::Equals($p, $c.Executable, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($matched.Count -ge 1) {
            $c.RunningPid = $matched[0].Id
            $mods = @(try { $matched[0].Modules | Where-Object { $_.ModuleName -like 'GF2ShoulderSurfing*.dll' } } catch { @() })
            $c.ModLoaded = ($mods.Count -gt 0)
        }
    }
}

function Get-DiscoveredGameClients([string]$SavedClientsFile = (Get-SavedClientsFilePath)) {
    if (Get-Command Import-LocalEnv -ErrorAction SilentlyContinue) { Import-LocalEnv }
    $list = New-Object 'System.Collections.Generic.List[object]'

    # 1. Explicit .env per-client paths (if configured)
    if (![string]::IsNullOrWhiteSpace($env:GF2_BILIBILI_EXE)) {
        Add-UniqueClientRecord $list 'bilibili' 'Bilibili (CN Server)' $env:GF2_BILIBILI_EXE
    }
    if (![string]::IsNullOrWhiteSpace($env:GF2_STEAM_EXE)) {
        Add-UniqueClientRecord $list 'steam' 'Steam (Global Server)' $env:GF2_STEAM_EXE
    }
    if (![string]::IsNullOrWhiteSpace($env:GF2_OFFICIAL_EXE)) {
        Add-UniqueClientRecord $list 'official' 'Official Standalone Launcher' $env:GF2_OFFICIAL_EXE
    }
    if (![string]::IsNullOrWhiteSpace($env:GF2_GAME_EXE)) {
        Add-UniqueClientRecord $list 'custom' 'Configured Client (.env)' $env:GF2_GAME_EXE
    }

    # 2. Bilibili CN Registry (via .NET Registry API to avoid PS 5.1 RegistryProvider bugs) + standard drives
    $cnTitlePattern = [regex]::Unescape('\u5c11\u5973\u524d\u7ebf2')
    $regHives = @(
        [pscustomobject]@{ Hive = [Microsoft.Win32.Registry]::LocalMachine; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' },
        [pscustomobject]@{ Hive = [Microsoft.Win32.Registry]::LocalMachine; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' },
        [pscustomobject]@{ Hive = [Microsoft.Win32.Registry]::CurrentUser;  Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
    )
    foreach ($h in $regHives) {
        $rootKey = $null
        try {
            $rootKey = $h.Hive.OpenSubKey($h.Path)
            if (!$rootKey) { continue }
            foreach ($subName in @($rootKey.GetSubKeyNames())) {
                $subKey = $null
                try {
                    $subKey = $rootKey.OpenSubKey($subName)
                    if (!$subKey) { continue }
                    $dispName = [string]$subKey.GetValue('DisplayName', '')
                    $uninstStr = [string]$subKey.GetValue('UninstallString', '')
                    if ($subName -ieq 'GF2_Exilium' -or
                        ($dispName -and $dispName -match $cnTitlePattern) -or
                        ($uninstStr -and $uninstStr -match 'GF2_ExiliumUninst')) {
                        foreach ($valName in @('InstallLocation', 'UninstallString', 'DisplayIcon')) {
                            $propVal = [string]$subKey.GetValue($valName, '')
                            if ($propVal) { Add-UniqueClientRecord $list 'bilibili' 'Bilibili (CN Server)' $propVal }
                        }
                    }
                } catch {} finally {
                    if ($subKey) { $subKey.Dispose() }
                }
            }
        } catch {} finally {
            if ($rootKey) { $rootKey.Dispose() }
        }
    }
    $driveRoots = @(try {
        [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady } | ForEach-Object { $_.RootDirectory.FullName }
    } catch { @('C:\', 'D:\') })
    foreach ($drv in $driveRoots) {
        Add-UniqueClientRecord $list 'bilibili' 'Bilibili (CN Server)' (Join-Path $drv 'Program Files\bilibili Game\GF2_Exilium\Games\GF2_Exilium.exe')
        Add-UniqueClientRecord $list 'bilibili' 'Bilibili (CN Server)' (Join-Path $drv 'bilibili Game\GF2_Exilium\Games\GF2_Exilium.exe')
    }

    # 3. Steam Global (HaoPlay & Darkwinter across all Steam Library folders)
    foreach ($sc in @(Get-SteamGameClients)) {
        Add-UniqueClientRecord $list $sc.Id $sc.Label $sc.Executable $sc.SteamAppId $sc.SteamExe
    }

    # 4. Official Standalone Registry
    $offKey = $null
    try {
        $offKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\WOW6432Node\GF2Exilium')
        if ($offKey) {
            $instPath = [string]$offKey.GetValue('InstPath', '')
            if ($instPath) { Add-UniqueClientRecord $list 'official' 'Official Standalone Launcher' $instPath }
        }
    } catch {} finally {
        if ($offKey) { $offKey.Dispose() }
    }

    # 5. Any currently running GF2_Exilium.exe from an unlisted folder + saved custom paths
    foreach ($saved in @(Get-SavedClientPaths $SavedClientsFile)) {
        Add-UniqueClientRecord $list 'custom' 'Saved Game Client' $saved
    }
    foreach ($proc in @(Get-Process -Name GF2_Exilium -ErrorAction SilentlyContinue)) {
        $p = try { $proc.Path } catch { $null }
        if ($p) { Add-UniqueClientRecord $list 'custom' 'Running Game Client' $p }
    }

    $result = @($list.ToArray())
    Update-ClientsLiveProcessState $result
    return $result
}

function Format-ClientStatusTag($Client) {
    $parts = @("v$($Client.ClientVersion)")
    if ($Client.RunningPid -gt 0) {
        $parts += $(if ($Client.ModLoaded) { "Running PID=$($Client.RunningPid), Mod Loaded" } else { "Running PID=$($Client.RunningPid)" })
    }
    if ($Client.DarKovState -eq 'Supported') {
        $parts += 'DarKov Ready'
    } elseif ($Client.DarKovState -eq 'Unsupported') {
        $parts += 'Launch Only - No DarKov Mode Yet'
    }
    return ($parts -join ' | ')
}

function Invoke-StaCallback([scriptblock]$Action, [object]$State) {
    if ([Threading.Thread]::CurrentThread.GetApartmentState() -eq [Threading.ApartmentState]::STA) {
        return (& $Action $State)
    }
    $box = [hashtable]::Synchronized(@{ Result = $null; Error = $null })
    $thread = [Threading.Thread]::new([Threading.ParameterizedThreadStart]{
        param($ctx)
        try {
            $ctx.Box.Result = & $ctx.Action $ctx.State
        } catch {
            $ctx.Box.Error = $_
        }
    })
    $thread.SetApartmentState([Threading.ApartmentState]::STA)
    $thread.IsBackground = $true
    $thread.Start([pscustomobject]@{ Action = $Action; State = $State; Box = $box })
    $thread.Join()
    if ($box.Error) { throw $box.Error }
    return $box.Result
}

function Select-GameExecutableViaDialog([string]$SavedClientsFile = (Get-SavedClientsFilePath)) {
    if (![Environment]::UserInteractive) { return $null }
    $picked = Invoke-StaCallback -State $null -Action {
        param($unused)
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.Application]::EnableVisualStyles()
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = 'Select GF2_Exilium.exe (Steam, Bilibili, or Standalone Game Folder)'
        $dlg.Filter = 'GF2_Exilium (GF2_Exilium.exe)|GF2_Exilium.exe|Executable (*.exe)|*.exe'
        $dlg.CheckFileExists = $true
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dlg.FileName
        }
        return $null
    }
    if (!$picked) { return $null }
    $resolved = Resolve-UnityGameExecutable $picked
    if (!$resolved) {
        if ([Environment]::UserInteractive) {
            Invoke-StaCallback -State $picked -Action {
                param($badPath)
                Add-Type -AssemblyName System.Windows.Forms
                [void][System.Windows.Forms.MessageBox]::Show(
                    "Could not find Unity GameAssembly.dll / GF2_Exilium_Data next to:`r`n$badPath`r`n`r`nPlease select GF2_Exilium.exe inside the game folder (e.g. EXILIUM\ or Games\ or GF2 Game\).",
                    'GF2 Shoulder Surfing - Invalid Game Folder',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
            }
        }
        throw "Selected executable is not a valid Unity GF2_Exilium installation: $picked"
    }
    [void](Save-CustomClientPath $resolved $SavedClientsFile)
    return $resolved
}

function Show-ClientSelectionDialog($Items, [string]$Title, [string]$Subtitle, [bool]$AllowBrowse = $true,
    [string]$SavedClientsFile = (Get-SavedClientsFilePath)) {
    if ([Environment]::UserInteractive) {
        try {
            $choice = Invoke-StaCallback -State ([pscustomobject]@{
                Items = @($Items); Title = $Title; Subtitle = $Subtitle; AllowBrowse = $AllowBrowse
            }) -Action {
                param($cfg)
                Add-Type -AssemblyName System.Windows.Forms
                Add-Type -AssemblyName System.Drawing
                [System.Windows.Forms.Application]::EnableVisualStyles()

                $form = New-Object System.Windows.Forms.Form
                $form.Text = $cfg.Title
                $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
                $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
                $form.MaximizeBox = $false
                $form.MinimizeBox = $false
                $form.TopMost = $true
                $form.ClientSize = New-Object System.Drawing.Size(560, (118 + ($cfg.Items.Count * 66)))
                $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

                $lbl = New-Object System.Windows.Forms.Label
                $lbl.Text = $cfg.Subtitle
                $lbl.Location = New-Object System.Drawing.Point(16, 14)
                $lbl.Size = New-Object System.Drawing.Size(528, 36)
                $form.Controls.Add($lbl)

                $script:DialogSelection = $null
                $y = 54
                for ($i = 0; $i -lt $cfg.Items.Count; $i++) {
                    $item = $cfg.Items[$i]
                    $btn = New-Object System.Windows.Forms.Button
                    $btn.Location = New-Object System.Drawing.Point(16, $y)
                    $btn.Size = New-Object System.Drawing.Size(528, 56)
                    $btn.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
                    $btn.Text = "  $($item.PrimaryText)`r`n  $($item.SecondaryText)"
                    $btn.Tag = $i
                    $btn.Add_Click({
                        param($sender, $e)
                        $script:DialogSelection = [pscustomobject]@{ Kind = 'Index'; Value = [int]$sender.Tag }
                        $sender.FindForm().DialogResult = [System.Windows.Forms.DialogResult]::OK
                        $sender.FindForm().Close()
                    })
                    $form.Controls.Add($btn)
                    if ($i -eq 0) { $form.AcceptButton = $btn }
                    $y += 64
                }

                if ($cfg.AllowBrowse) {
                    $browseBtn = New-Object System.Windows.Forms.Button
                    $browseBtn.Text = 'Browse GF2_Exilium.exe...'
                    $browseBtn.Location = New-Object System.Drawing.Point(16, ($y + 6))
                    $browseBtn.Size = New-Object System.Drawing.Size(210, 34)
                    $browseBtn.Add_Click({
                        param($sender, $e)
                        $dlg = New-Object System.Windows.Forms.OpenFileDialog
                        $dlg.Title = 'Select GF2_Exilium.exe'
                        $dlg.Filter = 'GF2_Exilium (GF2_Exilium.exe)|GF2_Exilium.exe|Executable (*.exe)|*.exe'
                        $dlg.CheckFileExists = $true
                        if ($dlg.ShowDialog($sender.FindForm()) -eq [System.Windows.Forms.DialogResult]::OK) {
                            $script:DialogSelection = [pscustomobject]@{ Kind = 'Browse'; Value = $dlg.FileName }
                            $sender.FindForm().DialogResult = [System.Windows.Forms.DialogResult]::OK
                            $sender.FindForm().Close()
                        }
                    })
                    $form.Controls.Add($browseBtn)
                }

                $cancelBtn = New-Object System.Windows.Forms.Button
                $cancelBtn.Text = 'Cancel'
                $cancelBtn.Location = New-Object System.Drawing.Point(444, ($y + 6))
                $cancelBtn.Size = New-Object System.Drawing.Size(100, 34)
                $cancelBtn.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
                $form.Controls.Add($cancelBtn)
                $form.CancelButton = $cancelBtn

                $res = $form.ShowDialog()
                $form.Dispose()
                if ($res -eq [System.Windows.Forms.DialogResult]::OK) { return $script:DialogSelection }
                return [pscustomobject]@{ Kind = 'Cancel'; Value = $null }
            }
            if ($choice.Kind -eq 'Cancel') { throw 'Selection cancelled by user.' }
            if ($choice.Kind -eq 'Browse') {
                $resolved = Resolve-UnityGameExecutable ([string]$choice.Value)
                if (!$resolved) { throw "Selected file is not a valid Unity GF2_Exilium installation: $($choice.Value)" }
                [void](Save-CustomClientPath $resolved $SavedClientsFile)
                $list = New-Object 'System.Collections.Generic.List[object]'
                Add-UniqueClientRecord $list 'custom' 'Custom Game Client' $resolved
                Update-ClientsLiveProcessState $list
                return $list[0]
            }
            return $Items[[int]$choice.Value].Payload
        } catch {
            if ($_.Exception.Message -match 'cancelled by user|not a valid Unity GF2_Exilium') { throw }
        }
    }

    # Console fallback when non-GUI / WinForms unavailable
    Write-Host ''
    Write-Host "=== $Title ==="
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Write-Host ("[{0}] {1}" -f ($i + 1), $Items[$i].PrimaryText)
        Write-Host ("    {0}" -f $Items[$i].SecondaryText)
    }
    if ($AllowBrowse) { Write-Host '[B] Browse / enter path to GF2_Exilium.exe' }
    Write-Host '[Q] Cancel'
    $ans = (Read-Host 'Select option').Trim()
    if (!$ans -or $ans -match '^[Qq]$') { throw 'Selection cancelled by user.' }
    if ($AllowBrowse -and $ans -match '^[Bb]$') {
        $manual = Read-Host 'Enter path to GF2_Exilium.exe'
        $resolved = Resolve-UnityGameExecutable $manual
        if (!$resolved) { throw "Invalid GF2_Exilium path: $manual" }
        [void](Save-CustomClientPath $resolved $SavedClientsFile)
        $list = New-Object 'System.Collections.Generic.List[object]'
        Add-UniqueClientRecord $list 'custom' 'Custom Game Client' $resolved
        Update-ClientsLiveProcessState $list
        return $list[0]
    }
    $idx = 0
    if ([int]::TryParse($ans, [ref]$idx) -and $idx -ge 1 -and $idx -le $Items.Count) {
        return $Items[$idx - 1].Payload
    }
    throw "Invalid selection: $ans"
}

function Match-RequestedClient($Clients, [string]$Selector) {
    if ([string]::IsNullOrWhiteSpace($Selector) -or $Selector -match '^(auto|ask)$') { return $null }
    $needle = $Selector.Trim()
    $asPath = Resolve-UnityGameExecutable $needle
    if ($asPath) {
        $existing = $Clients | Where-Object { [string]::Equals($_.Executable, $asPath, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
        if ($existing) { return $existing }
        $list = New-Object 'System.Collections.Generic.List[object]'
        Add-UniqueClientRecord $list 'custom' 'Custom Game Client' $asPath
        Update-ClientsLiveProcessState $list
        return $list[0]
    }
    $byId = @($Clients | Where-Object {
        $_.Id -ieq $needle -or $_.Label -like "*$needle*" -or
        ($needle -ieq 'cn' -and $_.Id -eq 'bilibili') -or
        ($needle -ieq 'global' -and $_.Id -eq 'steam') -or
        ($needle -ieq 'haoplay' -and $_.SteamAppId -eq '3308670') -or
        ($needle -ieq 'darkwinter' -and $_.SteamAppId -eq '3347400')
    })
    if ($byId.Count -eq 1) { return $byId[0] }
    if ($byId.Count -gt 1) { return $null }
    throw "Requested client '$Selector' was not found. Discovered clients: $(($Clients | ForEach-Object { $_.Label }) -join ', ')"
}

function Resolve-StartupGameClient([string]$RequestedClient = '', [string]$SavedClientsFile = (Get-SavedClientsFilePath)) {
    $clients = @(Get-DiscoveredGameClients $SavedClientsFile)
    $effectiveSelector = if (![string]::IsNullOrWhiteSpace($RequestedClient)) {
        $RequestedClient
    } elseif (![string]::IsNullOrWhiteSpace($env:GF2_DEFAULT_CLIENT)) {
        $env:GF2_DEFAULT_CLIENT
    } else {
        ''
    }

    if ($effectiveSelector) {
        $matched = Match-RequestedClient $clients $effectiveSelector
        if ($matched) { return $matched }
    }

    if ($clients.Count -eq 0) {
        $browsed = Select-GameExecutableViaDialog $SavedClientsFile
        if ($browsed) {
            $list = New-Object 'System.Collections.Generic.List[object]'
            Add-UniqueClientRecord $list 'custom' 'Custom Game Client' $browsed
            Update-ClientsLiveProcessState $list
            return $list[0]
        }
        throw 'Game not found (GF2_Exilium.exe). Run Run-GameAndMod.cmd and browse to your GF2_Exilium.exe folder, or launch the game manually and run Attach-Mod.cmd.'
    }

    if ($clients.Count -eq 1) { return $clients[0] }

    $version = if (Get-Command Get-ModRelease -ErrorAction SilentlyContinue) { (Get-ModRelease).Version } else { '' }
    $items = @(foreach ($c in $clients) {
        [pscustomobject]@{
            PrimaryText = "$($c.Label)   [$(Format-ClientStatusTag $c)]"
            SecondaryText = $c.Executable
            Payload = $c
        }
    })
    return (Show-ClientSelectionDialog -Items $items `
        -Title "GF2 Shoulder Surfing v$version - Select Game Client" `
        -Subtitle 'Multiple Girls'' Frontline 2 clients were detected. Click a server to launch (you can run both simultaneously):' `
        -AllowBrowse $true -SavedClientsFile $SavedClientsFile)
}

function Select-RunningGameProcess($Processes, [string]$RequestedClient = '') {
    $discovered = @(Get-DiscoveredGameClients)
    $entries = @(foreach ($p in $Processes) {
        $exe = try { $p.Path } catch { $null }
        $known = if ($exe) {
            $discovered | Where-Object { [string]::Equals($_.Executable, $exe, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
        } else { $null }
        $label = if ($known) { $known.Label } elseif ($exe) { (Get-ClientKindFromPath $exe).Label } else { 'GF2_Exilium Process' }
        $res = if ($known) { $known } elseif ($exe) { Get-ClientResourceInfo $exe } else { [pscustomobject]@{ ClientVersion = 'Unknown'; DarKovState = 'Unknown' } }
        $mods = @(try { $p.Modules | Where-Object { $_.ModuleName -like 'GF2ShoulderSurfing*.dll' } } catch { @() })
        $modLoaded = ($mods.Count -gt 0)
        [pscustomobject]@{
            Process = $p
            Pid = $p.Id
            Id = if ($known) { $known.Id } elseif ($exe) { (Get-ClientKindFromPath $exe).Id } else { 'unknown' }
            SteamAppId = if ($known) { $known.SteamAppId } else { '' }
            Label = $label
            Executable = [string]$exe
            ClientVersion = $res.ClientVersion
            DarKovState = $res.DarKovState
            ModLoaded = $modLoaded
        }
    })

    if (![string]::IsNullOrWhiteSpace($RequestedClient)) {
        $needle = $RequestedClient.Trim()
        $filtered = @($entries | Where-Object {
            $_.Id -ieq $needle -or $_.Label -like "*$needle*" -or
            ($needle -ieq 'cn' -and $_.Id -eq 'bilibili') -or
            ($needle -ieq 'global' -and $_.Id -eq 'steam') -or
            ($needle -ieq 'haoplay' -and $_.SteamAppId -eq '3308670') -or
            ($needle -ieq 'darkwinter' -and $_.SteamAppId -eq '3347400')
        })
        if ($filtered.Count -eq 1) { return $filtered[0] }
        if ($filtered.Count -eq 0) { throw "No running GF2_Exilium process matches -Client '$RequestedClient'." }
        $entries = $filtered
    }

    if ($entries.Count -eq 1) { return $entries[0] }

    $version = if (Get-Command Get-ModRelease -ErrorAction SilentlyContinue) { (Get-ModRelease).Version } else { '' }
    $items = @(foreach ($e in $entries) {
        $tags = @("PID=$($e.Pid)", "v$($e.ClientVersion)")
        $tags += $(if ($e.ModLoaded) { 'Mod Already Loaded' } else { 'Mod Not Loaded' })
        if ($e.DarKovState -eq 'Supported') { $tags += 'DarKov Ready' }
        elseif ($e.DarKovState -eq 'Unsupported') { $tags += 'No DarKov Mode Yet' }
        [pscustomobject]@{
            PrimaryText = "$($e.Label)   [$($tags -join ' | ')]"
            SecondaryText = $(if ($e.Executable) { $e.Executable } else { "PID $($e.Pid)" })
            Payload = $e
        }
    })
    return (Show-ClientSelectionDialog -Items $items `
        -Title "GF2 Shoulder Surfing v$version - Select Running Game to Attach" `
        -Subtitle 'Multiple GF2_Exilium processes are running. Choose the exact process to attach the mod to:' `
        -AllowBrowse $false)
}

function Start-GameClientProcess($Client, [datetime]$Deadline) {
    if ($Client.SteamAppId) {
        if ($Client.SteamExe -and (Test-Path -LiteralPath $Client.SteamExe -PathType Leaf)) {
            [void](Start-Process -FilePath $Client.SteamExe -ArgumentList @('-applaunch', $Client.SteamAppId))
        } else {
            [void](Start-Process -FilePath "steam://rungameid/$($Client.SteamAppId)")
        }
        while ((Get-Date) -lt $Deadline) {
            $spawned = Get-TargetGame $Client.Executable
            if ($spawned) { return $spawned }
            Start-Sleep -Milliseconds 500
        }
        throw "Timed out waiting for Steam (AppID $($Client.SteamAppId)) to launch GF2_Exilium.exe. Ensure you are logged into Steam."
    }
    return (Start-Process -FilePath $Client.Executable -WorkingDirectory (Split-Path -Parent $Client.Executable) -PassThru)
}
