# Build a portable Yonder folder and zip it into dist/.
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Build = if ($env:YONDER_BUILD_DIR) { $env:YONDER_BUILD_DIR } else { Join-Path $Root "client\build" }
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
    Write-Warning "VC++ CRT DLLs not found; install the VC++ Redistributable if Yonder.exe fails to start."
}

Write-Host "==> Configuring Release client..."
New-Item -ItemType Directory -Force -Path $Build | Out-Null

$cmakeArgs = @("-S", (Join-Path $Root "client"), "-B", $Build)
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

function Copy-OgreDeps([string]$From, [string]$Dest) {
    $want = @("zlib.dll", "zlib1.dll", "zdll.dll", "pugixml.dll", "zziplib.dll", "zzip.dll")
    Get-ChildItem $From -Recurse -File -Filter "*.dll" -ErrorAction SilentlyContinue |
        Where-Object { $want -contains $_.Name } |
        ForEach-Object {
            Copy-Item $_.FullName $Dest -Force
            Write-Host "==> $($_.Name) from $($_.DirectoryName)"
        }
}

Copy-Item $Exe (Join-Path $Stage "Yonder.exe")
Get-ChildItem $ExeDir -Filter "*.dll" | Copy-Item -Destination $Stage
Copy-OgreDeps $Build $Stage
Copy-Item (Join-Path $Root "client\windows\plugins.cfg") $Stage
Copy-Item (Join-Path $Root "client\windows\resources.cfg") $Stage
Copy-Item (Join-Path $Root "client\windows\server.cfg") $Stage
Copy-Item (Join-Path $Root "client\macos\Yonder.png") $Stage
if (Test-Path (Join-Path $Root "client\windows\Yonder.ico")) {
    Copy-Item (Join-Path $Root "client\windows\Yonder.ico") $Stage
}
Copy-Item -Recurse (Join-Path $Root "client\assets") (Join-Path $Stage "assets")

$ogreMedia = Join-Path $Build "_deps\ogre-src\Media"
if (-not (Test-Path $ogreMedia)) {
    throw "Ogre Media not found at $ogreMedia"
}
New-Item -ItemType Directory -Force -Path (Join-Path $Stage "Media") | Out-Null
Copy-Item -Recurse (Join-Path $ogreMedia "Main") (Join-Path $Stage "Media\Main")
Copy-Item -Recurse (Join-Path $ogreMedia "RTShaderLib") (Join-Path $Stage "Media\RTShaderLib")

Copy-VcRedist $Stage

Get-ChildItem $Stage -Filter "*.pdb" -ErrorAction SilentlyContinue | Remove-Item -Force
Get-ChildItem $Stage -Filter "*_d.dll" -ErrorAction SilentlyContinue | Remove-Item -Force

$required = @(
    "Yonder.exe",
    "SDL2.dll",
    "OgreMain.dll",
    "OgreBites.dll",
    "OgreRTShaderSystem.dll",
    "OgreOverlay.dll",
    "RenderSystem_Direct3D11.dll",
    "RenderSystem_GL3Plus.dll",
    "Codec_STBI.dll",
    "plugins.cfg",
    "resources.cfg",
    "server.cfg",
    "assets\stick.png",
    "Media\Main\OgreUnifiedShader.h"
)
foreach ($rel in $required) {
    $p = Join-Path $Stage $rel
    if (-not (Test-Path $p)) { throw "missing $rel in staged package" }
}
$zlib = @("zlib.dll", "zlib1.dll", "zdll.dll") |
    ForEach-Object { Join-Path $Stage $_ } |
    Where-Object { Test-Path $_ }
if (-not $zlib) {
    throw "missing zlib.dll (Codec_STBI needs it to load PNG/JPEG)"
}

Write-Host "==> Zipping..."
Push-Location $Dist
try {
    Compress-Archive -Path "Yonder" -DestinationPath $Zip -Force
} finally {
    Pop-Location
}

Write-Host "==> $Stage"
Write-Host "==> $Zip"
$zipSize = (Get-Item $Zip).Length
Write-Host ("zip {0:N1} MB" -f ($zipSize / 1MB))
