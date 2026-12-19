[CmdletBinding()]
param(
    [ValidateSet("Analyze", "Build", "TestABI", "TestRuntime")]
    [string]$Action = "Analyze",
    [string]$Bazel = "$PSScriptRoot/../.win-tools/bazel.exe",
    [string]$Zig = "$PSScriptRoot/../.win-tools/ziglang/zig.exe"
)

$ErrorActionPreference = "Stop"
if ($env:OS -ne "Windows_NT" -or $env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    throw "Run this script in native x64 Windows PowerShell."
}

Push-Location "$PSScriptRoot/.."
$oldCache = $env:ZIG_GLOBAL_CACHE_DIR
$oldVC = $env:BAZEL_VC
$oldSDK = $env:BAZEL_WINSDK_FULL_VERSION
try {
    if ($Action -in "TestABI", "TestRuntime") {
        New-Item -ItemType Directory -Force windows/out | Out-Null
        $env:ZIG_GLOBAL_CACHE_DIR = "$PWD/.win-tools/cache"
    }
    if ($Action -eq "TestRuntime") {
        $flags = @("-std=c++20", "-shared", "-DMODULAR_BUILDING_COMPILERRT",
                   "-DMODULAR_BUILDING_LIBRARY", "-ISupport/include",
                   "Mojo/lib/CompilerRT/Memory.cpp", "Support/lib/AlignedAlloc.cpp",
                   "-o", "windows/out/MojoMemory.dll")
        & $Zig c++ @flags
        if ($LASTEXITCODE) { throw "Failed to build Mojo runtime memory DLL" }
        & $Zig c++ -I. -ISupport/include windows/memory.cpp windows/out/Memory.lib -o windows/out/memory.exe
        if ($LASTEXITCODE) { throw "Failed to link runtime test" }
        & ./windows/out/memory.exe
        if ($LASTEXITCODE) { throw "Runtime test failed with code $LASTEXITCODE" }
        $pluginDir = "windows/out/$([char]0x394) test"
        New-Item -ItemType Directory -Force $pluginDir | Out-Null
        Copy-Item windows/out/MojoMemory.dll -Destination $pluginDir -Force
        & $Zig c++ -std=c++20 -IMojo/include windows/plugin.cpp -o windows/out/plugin.exe
        if ($LASTEXITCODE) { throw "Failed to build plugin test" }
        & ./windows/out/plugin.exe
        if ($LASTEXITCODE) { throw "Plugin test failed with code $LASTEXITCODE" }
        Write-Output "Passed Mojo CompilerRT Windows allocator and plugin DLL tests."
    } elseif ($Action -eq "TestABI") {
        & $Zig cc -target x86_64-windows-msvc -S -emit-llvm windows/abi.c -o windows/out/abi.ll
        if ($LASTEXITCODE) { throw "Failed to emit MSVC LLVM IR" }
        $ir = Get-Content windows/out/abi.ll -Raw
        if ($ir -notmatch 'define .*i64 @win64_double\(i64 ' -or
            $ir -notmatch 'define .*void @win64_indirect\(ptr [^,]*sret\(%struct.Pair\)[^,]*, ptr [^,]*, ptr [^)]+\)') {
            throw "Unexpected Windows x64 C ABI"
        }
        & $Zig cc windows/abi.c -o windows/out/abi.exe
        if ($LASTEXITCODE) { throw "Failed to build native C probe" }
        & ./windows/out/abi.exe
        if ($LASTEXITCODE) { throw "Native C probe failed" }
        Write-Output "Passed Clang MSVC IR checks and native Windows C execution."
    } else {
        $flags = @("--lockfile_mode=off", "--enable_bzlmod", "--@llvm-project//lldb:enable_python=false")
        # Keep large Bazel outputs off the system drive. Reuse any existing
        # repository cache from the legacy TEMP location when available.
        $outputRoot = $env:MOJO_WINDOWS_BAZEL_ROOT
        if (-not $outputRoot) { $outputRoot = "$PSScriptRoot/../.win-tools/bazel-root" }
        $legacyCache = "$env:TEMP/mjb/cache/repos/v1"
        if (Test-Path $legacyCache) { $flags += @("--repository_cache=$legacyCache") }
        if ($Action -eq "Analyze") { $flags += @("--nobuild", "--keep_going") }
        # Locate the non-default MSVC installation for Bazel's toolchain
        # autodetection unless the caller already configured one.
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        if (-not $env:BAZEL_VC -and (Test-Path $vswhere)) {
            $install = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
            if ($install) { $env:BAZEL_VC = Join-Path $install VC }
        }
        if (-not $env:BAZEL_WINSDK_FULL_VERSION -and (Test-Path "C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0")) {
            $env:BAZEL_WINSDK_FULL_VERSION = "10.0.26100.0"
        }
        # The upstream RC files request C++20 (and are skipped here); MSVC needs
        # its own spelling of the language-standard flag.
        $flags += @("--cxxopt=/std:c++20", "--host_cxxopt=/std:c++20")
        & $Bazel --batch "--output_user_root=$outputRoot" --ignore_all_rc_files build //Mojo:mojo @flags
        if ($LASTEXITCODE) { throw "Bazel $Action failed. See the first error above." }
    }
} finally {
    $env:ZIG_GLOBAL_CACHE_DIR = $oldCache
    $env:BAZEL_VC = $oldVC
    $env:BAZEL_WINSDK_FULL_VERSION = $oldSDK
    Pop-Location
}
