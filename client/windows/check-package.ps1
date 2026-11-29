# Validate a relocated archive without a display or GPU. Run the graphical
# --demo --validation smoke check separately on a Vulkan-capable Windows host.
param([Parameter(Mandatory = $true)][string]$Archive)
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Archive = (Resolve-Path $Archive).Path
$Check = Join-Path ([System.IO.Path]::GetTempPath()) ("yonder-package-" + [guid]::NewGuid())
$OldPath = $env:PATH
try {
    $Moved = Join-Path $Check "moved package"
    $Working = Join-Path $Check "unrelated working directory"
    New-Item -ItemType Directory -Force -Path $Moved, $Working | Out-Null
    Expand-Archive -LiteralPath $Archive -DestinationPath $Moved
    $Package = Join-Path $Moved "Yonder"
    foreach ($File in @("Yonder.exe", "SDL2.dll", "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
                        "README.txt", "assets\stick.png", "assets\model-manifest.json", "licenses\FidelityFX-FSR2.txt")) {
        if (-not (Test-Path (Join-Path $Package $File) -PathType Leaf)) { throw "Missing $File" }
    }
    foreach ($Shader in @("world.vert", "world.frag", "bark.frag", "water.frag", "ocean-water.frag", "distant.vert", "distant.tesc", "distant.tese", "terrain-surface.frag", "shadow.vert", "shadow.frag",
                          "cull.comp", "reset.comp", "depth-pyramid.comp", "outline.vert", "outline.frag",
                          "atmosphere.comp", "atmosphere.frag", "present.frag")) {
        $Bytes = [System.IO.File]::ReadAllBytes((Join-Path $Package "shaders\$Shader.spv"))
        if ($Bytes.Length -lt 20 -or [BitConverter]::ToUInt32($Bytes, 0) -ne 0x07230203) {
            throw "Invalid SPIR-V shader: $Shader"
        }
    }
    $Legacy = Get-ChildItem $Package -Recurse -File | Where-Object {
        $_.Name -match '^(ogre|plugins|resources)\.cfg$|Ogre.*\.dll$|^(RenderSystem_|Plugin_|Codec_).*\.dll$' -or
        $_.Extension -in @('.compositor', '.material', '.program', '.hlsl', '.vert', '.frag', '.inc')
    }
    if ($Legacy) { throw "Legacy renderer files in package: $($Legacy.FullName -join ', ')" }

    # Exclude SDK/build tool directories so they cannot supply missing SDL/CRT DLLs.
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    Push-Location $Working
    try {
        $Output = & (Join-Path $Package "Yonder.exe") --help 2>&1
        if ($LASTEXITCODE -ne 0 -or ($Output -join "`n") -notmatch 'Yonder Vulkan client') {
            throw "Relocated client failed to start: $Output"
        }
    } finally {
        Pop-Location
    }
    Write-Host "Relocated Windows package passed loader, asset and shader checks."
} finally {
    $env:PATH = $OldPath
    if (Test-Path $Check) { Remove-Item -LiteralPath $Check -Recurse -Force }
}
