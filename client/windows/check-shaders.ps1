# Compile every shipped shader with the same SM4 options as WorldView.
param(
    [string]$OgreMain = (Join-Path $PSScriptRoot "..\build\_deps\ogre-src\Media\Main")
)
$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ShaderCompiler {
    [ComImport, Guid("8BA5FB08-5195-40e2-AC58-0D989C3A0102"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Blob {
        [PreserveSig] IntPtr GetBufferPointer();
        [PreserveSig] UIntPtr GetBufferSize();
    }
    [DllImport("d3dcompiler_47.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int D3DCompileFromFile(string file, IntPtr defines, IntPtr include,
        [MarshalAs(UnmanagedType.LPStr)] string entry,
        [MarshalAs(UnmanagedType.LPStr)] string target,
        uint flags, uint effectFlags, out Blob code, out Blob errors);
    public static void Compile(string file, string target) {
        Blob code = null, errors = null;
        try {
            // Standard file includes; D3DCOMPILE_ENABLE_BACKWARDS_COMPATIBILITY.
            int result = D3DCompileFromFile(file, IntPtr.Zero, new IntPtr(1),
                "main", target, 1u << 12, 0, out code, out errors);
            if (result < 0) throw new Exception(file + "\n" + (errors == null
                ? result.ToString() : Marshal.PtrToStringAnsi(errors.GetBufferPointer())));
        } finally {
            if (code != null) Marshal.ReleaseComObject(code);
            if (errors != null) Marshal.ReleaseComObject(errors);
        }
    }
}
'@
$Temp = Join-Path ([IO.Path]::GetTempPath()) ("yonder-shaders-" + [guid]::NewGuid())
New-Item -ItemType Directory $Temp | Out-Null
try {
    Copy-Item (Join-Path $OgreMain "*") $Temp -Recurse
    $Assets = Join-Path $PSScriptRoot "..\assets"
    Copy-Item (Join-Path $Assets "*.inc") $Temp
    # Shader variants can include another stage source before it is compiled.
    Copy-Item (Join-Path $Assets "*.frag") $Temp
    Copy-Item (Join-Path $Assets "*.vert") $Temp
    $Shaders = Get-ChildItem $Assets -File | Where-Object { $_.Extension -in ".vert", ".frag" }
    $Failures = @()
    foreach ($Shader in $Shaders) {
        $Vertex = $Shader.Extension -eq ".vert"
        $Stage = if ($Vertex) { "VERTEX" } else { "FRAGMENT" }
        $Target = if ($Vertex) { "vs_4_0" } else { "ps_4_0" }
        $Source = "#define OGRE_HLSL 4`n#define OGRE_${Stage}_SHADER 1`n" + [IO.File]::ReadAllText($Shader.FullName)
        $File = Join-Path $Temp $Shader.Name
        [IO.File]::WriteAllText($File, $Source)
        try {
            [ShaderCompiler]::Compile($File, $Target)
            Write-Host "PASS $($Shader.Name) ($Target)"
        } catch {
            $Failures += $Shader.Name
            Write-Host $_.Exception.Message
        }
    }
    if ($Failures.Count) { throw "Shader compilation failed: $($Failures -join ', ')" }
    Write-Host "Compiled $($Shaders.Count) shaders successfully."
} finally {
    Remove-Item $Temp -Recurse -Force
}
