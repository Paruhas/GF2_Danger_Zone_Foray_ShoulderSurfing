param([string]$MsvcRoot = $env:VCToolsInstallDir, [string]$SdkRoot = $env:WindowsSdkDir, [string]$SdkVersion = $env:WindowsSDKVersion, [string]$OutputDir = '')
$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
$outDir = if ($OutputDir) { [IO.Path]::GetFullPath($OutputDir) } else { Join-Path $projectRoot 'build' }
$taskTemp = Join-Path $projectRoot '.cache/temp'
New-Item -ItemType Directory -Path $outDir,$taskTemp -Force | Out-Null
$env:TEMP = $taskTemp
$env:TMP = $taskTemp
$helperScript = Join-Path $projectRoot 'Run-GameAndMod.ps1'
if (!(Test-Path -LiteralPath $helperScript)) { $helperScript = Join-Path $projectRoot 'Start-GameAndMod.ps1' }
. $helperScript
if (Get-Command Import-LocalEnv -ErrorAction SilentlyContinue) { Import-LocalEnv }
if (!$MsvcRoot) { $MsvcRoot = $env:MSVC_ROOT }
if (!$SdkRoot) { $SdkRoot = $env:SDK_ROOT }
if (!$SdkVersion) { $SdkVersion = $env:SDK_VERSION }
if (!$MsvcRoot -or !$SdkRoot) {
    throw 'Use an x64 Visual Studio developer shell, configure MSVC_ROOT/SDK_ROOT in .env, or supply -MsvcRoot and -SdkRoot.'
}
if (!$SdkVersion) {
    $SdkVersion = (Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'Include') -Directory | Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
}
$SdkVersion = $SdkVersion.TrimEnd('\','/')
$compiler = Join-Path $MsvcRoot 'bin/Hostx64/x64/cl.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw "Compiler not found: $compiler" }
$env:PATH = (Split-Path -Parent $compiler) + ';' + $env:PATH
$includes = @("/I$MsvcRoot/include", "/I$SdkRoot/Include/$SdkVersion/ucrt", "/I$SdkRoot/Include/$SdkVersion/shared", "/I$SdkRoot/Include/$SdkVersion/um")
$libs = @("/LIBPATH:$MsvcRoot/lib/x64", "/LIBPATH:$SdkRoot/Lib/$SdkVersion/ucrt/x64", "/LIBPATH:$SdkRoot/Lib/$SdkVersion/um/x64")
$flags = @('/nologo','/O2','/MT','/W4','/EHsc','/std:c++17','/utf-8') + $includes
$release = Get-ModRelease
$native = Join-Path $projectRoot 'vendor/minhook/src'
$sources = @((Join-Path $projectRoot 'src/ShoulderSurfing.cpp'), "$native/buffer.c", "$native/hook.c", "$native/trampoline.c", "$native/hde/hde64.c")
Push-Location -LiteralPath $outDir
try {
    & $compiler @flags /LD @sources "/Fe:$($release.Dll)" /link @libs user32.lib gdi32.lib /MAP
    if ($LASTEXITCODE -ne 0) { throw 'DLL build failed' }
    & $compiler @flags (Join-Path $projectRoot 'src/Loader.cpp') "/Fe:$($release.Loader)" /link @libs
    if ($LASTEXITCODE -ne 0) { throw 'Loader build failed' }
    & $compiler @flags /LD (Join-Path $projectRoot 'src/BindingDump.cpp') "$native/hde/hde64.c" '/Fe:GF2BindingDump.dll' /link @libs
    if ($LASTEXITCODE -ne 0) { throw 'Metadata collector build failed' }
    $ini = Join-Path $outDir 'GF2ShoulderSurfing.ini'
    $defaultIni = Join-Path $projectRoot 'GF2ShoulderSurfing.ini'
    if (!(Test-Path -LiteralPath $ini) -and (Test-Path -LiteralPath $defaultIni)) { Copy-Item -LiteralPath $defaultIni -Destination $ini }
} finally { Pop-Location }
& (Join-Path $projectRoot 'update/Build-Matcher.ps1') -OutputDir $outDir
Write-Host "Build complete: $outDir"
