# Build a portable Yonder folder and zip it into dist/.
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Build = if ($env:YONDER_BUILD_DIR) { $env:YONDER_BUILD_DIR } else { Join-Path $Root "client\build-windows" }
$Dist = Join-Path $Root "dist"
$Stage = Join-Path $Dist "Yonder"
$Zip = Join-Path $Dist "Yonder-windows.zip"

function Find-Exe {
    $candidates = @(
        (Join-Path $Build "bin\Yonder.exe"),
        (Join-Path $Build "bin\Release\Yonder.exe"),
        (Join-Path $Build "bin\yonder_client.exe"),
        (Join-Path $Build "bin\Release\yonder_client.exe")
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    return $null
}

function Copy-VcRedist([string]$Dest) {
    $roots = @(
        "${env:ProgramFiles}\Microsoft Visual Studio",
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio"
    )
    $dirs = @(
        # VsDevCmd locates redistributables even for custom VS installations
        # such as the local Parallels VM's C:\YonderTestVS.
        if ($env:VCToolsRedistDir) {
            Get-ChildItem -Path (Join-Path $env:VCToolsRedistDir "x64\Microsoft.VC*.CRT") `
                -Directory -ErrorAction SilentlyContinue
        }
        foreach ($root in $roots) {
            if (-not (Test-Path $root)) { continue }
            Get-ChildItem -Path (Join-Path $root "*\*\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT") `
                -Directory -ErrorAction SilentlyContinue
        }
    )
    if ($dirs.Count -gt 0) {
        $crt = $dirs[-1].FullName
        Copy-Item (Join-Path $crt "*.dll") $Dest
        Write-Host "==> VC++ CRT from $crt"
        return
    }
    throw "VC++ CRT DLLs not found; install the Visual Studio x64 redistributable build components."
}

Write-Host "==> Configuring Release client..."
New-Item -ItemType Directory -Force -Path $Build | Out-Null

$cmakeArgs = @("-S", (Join-Path $Root "client"), "-B", $Build,
               "-DBUILD_TESTING=OFF", "-DYONDER_BUILD_PERF_TESTS=OFF")
$buildExtra = @()
$haveCl = [bool](Get-Command cl -ErrorAction SilentlyContinue)
$haveNinja = [bool](Get-Command ninja -ErrorAction SilentlyContinue)
if ($haveCl -and $haveNinja) {
    $cmakeArgs += @("-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release")
} else {
    $cmakeArgs += @("-G", "Visual Studio 17 2022", "-A", "x64")
    $buildExtra += @("--config", "Release")
}
& cmake @cmakeArgs
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }

Write-Host "==> Building..."
& cmake --build $Build --target yonder_client @buildExtra
if ($LASTEXITCODE -ne 0) { throw "cmake build failed" }

$Exe = Find-Exe
if (-not $Exe) { throw "Yonder.exe not found under $Build\bin" }
$ExeDir = Split-Path $Exe -Parent

Write-Host "==> Staging $Stage"
if (Test-Path $Dist) {
    Remove-Item -Recurse -Force (Join-Path $Dist "Yonder") -ErrorAction SilentlyContinue
    Remove-Item -Force $Zip -ErrorAction SilentlyContinue
}
New-Item -ItemType Directory -Force -Path $Stage | Out-Null

& cmake --install $Build --config Release --prefix $Stage --component Runtime
if ($LASTEXITCODE -ne 0) { throw "package install failed" }
Move-Item (Join-Path $Stage "yonder_client.exe") (Join-Path $Stage "Yonder.exe")
Copy-Item (Join-Path $PSScriptRoot "README.txt") $Stage
New-Item -ItemType Directory -Force -Path (Join-Path $Stage "licenses") | Out-Null
Get-ChildItem (Join-Path $Build "_deps") -Directory -Filter "*-src" | ForEach-Object {
    $Dependency = $_
    Get-ChildItem $_.FullName -File | Where-Object { $_.Name -match '^(LICENSE|COPYING)' } | ForEach-Object {
        Copy-Item $_.FullName (Join-Path $Stage ("licenses\" + $Dependency.Name + "-" + $_.Name))
    }
}

Copy-VcRedist $Stage

Get-ChildItem $Stage -Filter "*.pdb" -ErrorAction SilentlyContinue | Remove-Item -Force
Get-ChildItem $Stage -Filter "*_d.dll" -ErrorAction SilentlyContinue | Remove-Item -Force

foreach ($rel in @("Yonder.exe", "SDL2.dll", "assets\stick.png", "shaders\world.vert.spv", "shaders\cull.comp.spv", "shaders\present.frag.spv", "licenses\FidelityFX-FSR2.txt")) {
    if (-not (Test-Path (Join-Path $Stage $rel))) { throw "missing $rel in staged package" }
}

& python (Join-Path $Root "release\build_metadata.py") (Join-Path $Stage "release.json")
if ($LASTEXITCODE -ne 0) { throw "release identity generation failed" }
Copy-Item (Join-Path $Stage "release.json") (Join-Path $Dist "release.json")

Write-Host "==> Zipping..."
# Windows PowerShell 5.1 Compress-Archive writes backslash member names, which
# the release operator correctly rejects as unsafe. Python writes portable ZIP
# paths and avoids a large serialized PowerShell progress stream through prlctl.
& python -c "import shutil,sys; shutil.make_archive(sys.argv[1], 'zip', root_dir=sys.argv[2], base_dir='Yonder')" `
    (Join-Path $Dist "Yonder-windows") $Dist
if ($LASTEXITCODE -ne 0) { throw "package ZIP creation failed" }

Write-Host "==> $Stage"
Write-Host "==> $Zip"
$zipSize = (Get-Item $Zip).Length
Write-Host ("zip {0:N1} MB" -f ($zipSize / 1MB))
