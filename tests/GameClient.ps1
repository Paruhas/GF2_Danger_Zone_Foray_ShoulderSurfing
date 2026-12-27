$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'Run-GameAndMod.ps1')

function Assert($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
}

$root = Join-Path $project ('.cache/gameclient-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -Force | Out-Null

function New-FakeUnityClient([string]$Dir, [string]$ClientResVer = '', [string]$Marker = '') {
    New-Item -ItemType Directory -Path (Join-Path $Dir 'GF2_Exilium_Data') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $Dir 'GF2_Exilium.exe'), 'unity-exe')
    [IO.File]::WriteAllText((Join-Path $Dir 'GameAssembly.dll'), 'il2cpp')
    if ($ClientResVer) {
        $codes = Join-Path $Dir ("GF2_Exilium_Data/LocalCache/Data/ClientRes_Windows/$ClientResVer/Codes")
        New-Item -ItemType Directory -Path $codes -Force | Out-Null
        $asm = Join-Path $codes 'Assembly-CSharp.dll.bytes'
        $buf = New-Object byte[] 128
        $buf[0] = 0x4D; $buf[1] = 0x5A
        if ($Marker) {
            $mb = [Text.Encoding]::ASCII.GetBytes($Marker)
            $mb.CopyTo($buf, 16)
        }
        [IO.File]::WriteAllBytes($asm, $buf)
    }
    return [IO.Path]::GetFullPath((Join-Path $Dir 'GF2_Exilium.exe'))
}

try {
    # 1. Version bump check
    $rel = Get-ModRelease
    Assert ($rel.Version -eq '0.59.1.1' -and $rel.Dll -eq 'GF2ShoulderSurfingV59.dll') "Unexpected ModRelease version/dll: $($rel.Version) / $($rel.Dll)"

    # 2. Resolve-UnityGameExecutable: Bilibili outer launcher -> inner Games\GF2_Exilium.exe, Official -> GF2 Game\GF2_Exilium.exe
    $biliRoot = Join-Path $root 'bilibili Game/GF2_Exilium'
    New-Item -ItemType Directory -Path $biliRoot -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $biliRoot 'GF2_Exilium.exe'), 'outer-launcher')
    [IO.File]::WriteAllText((Join-Path $biliRoot 'GF2_ExiliumUninst.exe'), 'uninstaller')
    $biliUnityExe = New-FakeUnityClient (Join-Path $biliRoot 'Games') '4.0.5142' 'GF.DarKov.DarKovGameRoot'

    Assert ((Resolve-UnityGameExecutable (Join-Path $biliRoot 'GF2_Exilium.exe')) -eq $biliUnityExe) 'Outer Bilibili launcher did not resolve to inner Games\GF2_Exilium.exe'
    Assert ((Resolve-UnityGameExecutable ("`"" + (Join-Path $biliRoot 'GF2_ExiliumUninst.exe') + "`" /S")) -eq $biliUnityExe) 'Quoted UninstallString with args did not resolve to Games\GF2_Exilium.exe'

    $officialRoot = Join-Path $root 'OfficialGF2'
    $officialExe = New-FakeUnityClient (Join-Path $officialRoot 'GF2 Game') '4.0.5136' 'DarKovGameRoot'
    Assert ((Resolve-UnityGameExecutable $officialRoot) -eq $officialExe) 'Official root did not resolve to GF2 Game\GF2_Exilium.exe'
    Assert ($null -eq (Resolve-UnityGameExecutable (Join-Path $root 'EmptyFolder'))) 'Invalid directory must return null'

    # 3. Steam VDF + ACF discovery across multiple Steam libraries (HaoPlay 3308670 & Darkwinter 3347400)
    $steamPrimary = Join-Path $root 'SteamPrimary'
    $steamSecondary = Join-Path $root 'SteamSecondary'
    New-Item -ItemType Directory -Path (Join-Path $steamPrimary 'steamapps'), (Join-Path $steamSecondary 'steamapps') -Force | Out-Null
    $fakeSteamExe = Join-Path $steamPrimary 'steam.exe'
    [IO.File]::WriteAllText($fakeSteamExe, 'steam-launcher')

    $escapedPrimary = $steamPrimary.Replace('\', '\\')
    $escapedSecondary = $steamSecondary.Replace('\', '\\')
    $vdfText = @"
"libraryfolders"
{
    "0"
    {
        "path"      "$escapedPrimary"
    }
    "1"
    {
        "path"      "$escapedSecondary"
    }
}
"@
    [IO.File]::WriteAllText((Join-Path $steamPrimary 'steamapps/libraryfolders.vdf'), $vdfText)

    $haoplayExe = New-FakeUnityClient (Join-Path $steamPrimary 'steamapps/common/EXILIUM') '3.0.5388' 'DarkSpace.DarkGameRoot'
    [IO.File]::WriteAllText((Join-Path $steamPrimary 'steamapps/appmanifest_3308670.acf'), @"
"AppState"
{
    "appid"         "3308670"
    "LauncherPath"  "$($fakeSteamExe.Replace('\', '\\'))"
    "name"          "GIRLS' FRONTLINE 2: EXILIUM"
    "installdir"    "EXILIUM"
}
"@)

    $darkwinterExe = New-FakeUnityClient (Join-Path $steamSecondary 'steamapps/common/GIRLS'' FRONTLINE 2 EXILIUM') '3.0.5388' 'DarkSpace.DarkGameRoot'
    [IO.File]::WriteAllText((Join-Path $steamSecondary 'steamapps/appmanifest_3347400.acf'), @"
"AppState"
{
    "appid"         "3347400"
    "name"          "GIRLS' FRONTLINE 2: EXILIUM"
    "installdir"    "GIRLS' FRONTLINE 2 EXILIUM"
}
"@)

    $steamClients = @(Get-SteamGameClients -SteamPath $steamPrimary -SteamExe $fakeSteamExe)
    $hp = $steamClients | Where-Object SteamAppId -EQ '3308670' | Select-Object -First 1
    $dw = $steamClients | Where-Object SteamAppId -EQ '3347400' | Select-Object -First 1
    Assert ($null -ne $hp -and $hp.Executable -eq $haoplayExe -and $hp.SteamExe -eq ([IO.Path]::GetFullPath($fakeSteamExe))) 'HaoPlay Steam 3308670 discovery failed'
    Assert ($null -ne $dw -and $dw.Executable -eq $darkwinterExe -and $dw.SteamExe -eq ([IO.Path]::GetFullPath($fakeSteamExe))) 'Darkwinter Steam 3347400 discovery across secondary library failed'

    # 4. Test-AssemblySupportsDarKov including 4MB chunk boundary straddling
    $biliInfo = Get-ClientResourceInfo $biliUnityExe
    $hpInfo = Get-ClientResourceInfo $haoplayExe
    Assert ($biliInfo.ClientVersion -eq '4.0.5142' -and $biliInfo.DarKovState -eq 'Supported') '4.0 Bilibili assembly not marked Supported'
    Assert ($hpInfo.ClientVersion -eq '3.0.5388' -and $hpInfo.DarKovState -eq 'Unsupported') '3.0 Steam assembly not marked Unsupported'

    $nonPeFile = Join-Path $root 'short.dll.bytes'
    [IO.File]::WriteAllText($nonPeFile, 'text-fixture')
    Assert ((Test-AssemblySupportsDarKov $nonPeFile) -eq 'Unknown') 'Short non-PE fixture must return Unknown'

    $boundaryFile = Join-Path $root 'boundary.dll.bytes'
    $boundarySize = (4 * 1024 * 1024) + 64
    $boundaryBytes = New-Object byte[] $boundarySize
    $boundaryBytes[0] = 0x4D; $boundaryBytes[1] = 0x5A
    $needleBytes = [Text.Encoding]::ASCII.GetBytes('DarKovGameRoot')
    $needleBytes.CopyTo($boundaryBytes, (4 * 1024 * 1024) - 6)
    [IO.File]::WriteAllBytes($boundaryFile, $boundaryBytes)
    Assert ((Test-AssemblySupportsDarKov $boundaryFile) -eq 'Supported') 'Chunk-boundary DarKovGameRoot needle was missed'

    # 5. saved-clients.json round-trip + full Get-DiscoveredGameClients execution under $ErrorActionPreference = 'Stop'
    $savedJson = Join-Path $root 'saved-clients.json'
    $savedResolved = Save-CustomClientPath (Join-Path $biliRoot 'GF2_Exilium.exe') $savedJson
    Assert ($savedResolved -eq $biliUnityExe) 'Save-CustomClientPath did not normalize outer launcher path'
    $reloaded = @(Get-SavedClientPaths $savedJson)
    Assert ($reloaded.Count -eq 1 -and $reloaded[0] -eq $biliUnityExe) 'Saved client path did not reload cleanly'
    $allDiscovered = @(Get-DiscoveredGameClients $savedJson)
    Assert ([bool]($allDiscovered | Where-Object Executable -EQ $biliUnityExe)) 'Get-DiscoveredGameClients did not include saved custom client'

    # 6. Pre-4.0 Launch-Only orchestration in Invoke-OneClickStartup (launches game, skips mod attach)
    $fakePre40Proc = [pscustomobject]@{ Id = 3088; HasExited = $false }
    $fakePre40Proc | Add-Member -MemberType ScriptMethod -Name Refresh -Value {}
    $script:Pre40Starts = 0
    $script:Pre40Attaches = 0
    $script:Pre40Logs = @()
    function Write-LauncherLog([string]$Message) { $script:Pre40Logs += $Message }
    function Resolve-StartupGameClient([string]$RequestedClient = '') {
        return [pscustomobject]@{
            Id = 'steam'; Label = 'Steam (Global - HaoPlay)'; Executable = $haoplayExe
            SteamAppId = '3308670'; SteamExe = $fakeSteamExe; ClientVersion = '3.0.5388'; DarKovState = 'Unsupported'
        }
    }
    function Get-TargetGame([string]$Executable) { return $null }
    function Start-GameClientProcess($Client, [datetime]$Deadline) { $script:Pre40Starts++; return $fakePre40Proc }
    function Wait-GameReady($Game, [datetime]$Deadline) {}
    function Invoke-ModAttach([int]$GameId, [int]$WaitSeconds = 180) { $script:Pre40Attaches++ }

    $pre40Exit = Invoke-OneClickStartup
    Assert ($pre40Exit -eq 0 -and $script:Pre40Starts -eq 1 -and $script:Pre40Attaches -eq 0) 'Pre-4.0 client failed Launch-Only startup or attempted mod injection'
    Assert (($script:Pre40Logs -join "`n") -match 'LAUNCHED \(NO MOD\)') 'Pre-4.0 Launch-Only message not logged'

    Write-Host 'GameClient verification: v0.59.1.1 metadata, launcher-to-Unity resolution, multi-library Steam VDF/ACF discovery (3308670 & 3347400), chunk-boundary PE DarKov check, saved-clients.json persistence, and pre-4.0 Launch-Only startup passed.'
} finally {
    $resolved = [IO.Path]::GetFullPath($root)
    Assert ($resolved.StartsWith([IO.Path]::GetFullPath((Join-Path $project '.cache')) + [IO.Path]::DirectorySeparatorChar)) 'Cleanup escaped .cache'
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
