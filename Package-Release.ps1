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
    'Attach-Mod.cmd',
    'Attach-Mod.ps1',
    '.env.example',
    "build/$($release.Loader)",
    "build/$($release.Dll)"
)
foreach ($rel in $files) {
    $full = Join-Path $projectRoot $rel
    if (!(Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Missing required file: $rel (run .\Build.ps1 first)"
    }
}
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($rel in $files) {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, (Join-Path $projectRoot $rel), $rel, [IO.Compression.CompressionLevel]::Optimal
        )
    }
} finally { $zip.Dispose() }
Write-Host "Release package created: $zipPath"
