$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
. (Join-Path $projectRoot 'Run-GameAndMod.ps1')
$release = Get-ModRelease
$outDir = Join-Path $projectRoot 'release'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$zipPath = Join-Path $outDir "GF2ShoulderSurfing-v$($release.Version)-EN.zip"

$files = @(
    'Run-GameAndMod.cmd',
    'Run-GameAndMod.ps1',
    'GameClient.ps1',
    'Attach-Mod.cmd',
    'Attach-Mod.ps1',
    'Prepare-Bindings.ps1',
    'BindingCache.ps1',
    '.env.example',
    "build/$($release.Loader)",
    "build/$($release.Dll)",
    'build/GF2BindingDump.dll',
    'build/matcher/GF2BindingMatcher.exe',
    'build/matcher/baseline.json'
)
foreach ($rel in $files) {
    $full = Join-Path $projectRoot $rel
    if (!(Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Missing required file: $rel (run .\Build.ps1 first)"
    }
}
$matcherDir = Join-Path $projectRoot 'build/matcher'
$matcherFiles = @(Get-ChildItem -LiteralPath $matcherDir -Recurse -File | ForEach-Object {
    $_.FullName.Substring($projectRoot.Length + 1).Replace('\', '/')
})
$allFiles = @($files[0..($files.Count - 3)] + $matcherFiles) | Select-Object -Unique
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($rel in $allFiles) {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, (Join-Path $projectRoot $rel), $rel, [IO.Compression.CompressionLevel]::Optimal
        )
    }
} finally { $zip.Dispose() }
Write-Host "Release package created: $zipPath"
