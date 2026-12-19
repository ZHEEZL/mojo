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
        if ($Action -eq "Analyze") { $flags += @("--nobuild", "--keep_going") }
        & $Bazel --batch "--output_user_root=$env:TEMP/mjb" --ignore_all_rc_files build //Mojo:mojo @flags
        if ($LASTEXITCODE) { throw "Bazel $Action failed. See the first error above." }
    }
} finally {
    $env:ZIG_GLOBAL_CACHE_DIR = $oldCache
    Pop-Location
}
