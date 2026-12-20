[CmdletBinding()]
param(
    [ValidateSet("Analyze", "Build", "Stage", "TestABI", "TestRuntime", "TestNative",
                 "TestCompiler", "TestStdlib", "TestFile", "TestPaths", "TestLinks")]
    [string]$Action = "Analyze",
    [string]$Bazel = "$PSScriptRoot/../.win-tools/bazel.exe",
    [string]$Zig = "$PSScriptRoot/../.win-tools/ziglang/zig.exe",
    [string[]]$Targets = @("//Mojo:mojo"),
    [ValidateRange(1, 1024)]
    [int]$Jobs = 4,
    [switch]$WithAMDGPU,
    [switch]$KeepGoing,
    [switch]$ReuseServer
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
    if ($Action -eq "TestLinks") {
        $exe = "$PSScriptRoot/out/native/test_links.exe"
        & ./windows/mojo.cmd build windows/test_links.mojo -o $exe
        if ($LASTEXITCODE) { throw "Link test compilation failed" }
        $dir = New-Item -ItemType Directory -Path "$PSScriptRoot/out/links-$([guid]::NewGuid())"
        Push-Location $dir.FullName
        try {
            $target = New-Item -ItemType Directory -Path target
            New-Item -ItemType File -Path target/data.txt | Out-Null
            $junction = New-Item -ItemType Junction -Path junction -Target $target.FullName
            $symlink = New-Item -ItemType SymbolicLink -Path symlink -Target $target.FullName
            if ($junction.LinkType -ne "Junction" -or $symlink.LinkType -ne "SymbolicLink") {
                throw "Incorrect link types in the test fixture"
            }
            & $exe
            if ($LASTEXITCODE) { throw "Windows link test failed" }
            if (-not (Test-Path -LiteralPath target/data.txt -PathType Leaf)) {
                throw "Link test lost the target file"
            }
        } finally {
            Pop-Location
            foreach ($name in "symlink", "junction") {
                $link = Join-Path $dir.FullName $name
                $item = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
                if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    [IO.Directory]::Delete($link)
                }
            }
            [IO.File]::Delete("$($dir.FullName)/target/data.txt")
            [IO.Directory]::Delete("$($dir.FullName)/target")
            [IO.Directory]::Delete($dir.FullName)
        }
    } elseif ($Action -in "TestFile", "TestPaths") {
        $test = if ($Action -eq "TestFile") { "test_file" } else { "test_paths" }
        $source = "windows/$test.mojo"
        $exe = "windows/out/native/$test.exe"
        & ./windows/mojo.cmd run $source
        if ($LASTEXITCODE) { throw "$test JIT test failed" }
        & ./windows/mojo.cmd build $source -o $exe
        if ($LASTEXITCODE) { throw "$test compilation failed" }
        & $exe
        if ($LASTEXITCODE) { throw "$test native test failed" }
    } elseif ($Action -eq "TestStdlib") {
        $suites = @("sys/test_c_types", "time/test_time", "sys/test_dlhandle", "io/test_io_error")
        foreach ($suite in $suites) {
            Write-Output "Running $suite"
            & ./windows/mojo.cmd run "Mojo/stdlib/test/$suite.mojo"
            if ($LASTEXITCODE) { throw "$suite failed with code $LASTEXITCODE" }
        }
    } elseif ($Action -eq "TestCompiler") {
        $example = "Mojo/examples/hello.mojo"
        $exe = "windows/out/native/hello.exe"
        & ./windows/mojo.cmd build $example -o $exe
        if ($LASTEXITCODE) { throw "Mojo build failed" }
        $output = & $exe
        if ($LASTEXITCODE -or ($output -join "`n") -cne "Hello, Mojo!") {
            throw "Unexpected native output ($LASTEXITCODE): $output"
        }
        Write-Output "Passed native executable test."
        $output = & ./windows/mojo.cmd run $example
        if ($LASTEXITCODE -or ($output -join "`n") -cne "Hello, Mojo!") {
            throw "Unexpected JIT output ($LASTEXITCODE): $output"
        }
        Write-Output "Passed JIT test."
    } elseif ($Action -eq "TestRuntime") {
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
        if ($Action -in "TestNative", "Stage") {
            $Targets = @("//AsyncRT:RuntimeGlobals", "//Mojo:CompilerRT", "//MLRT:Driver/Compilation")
            if ($Action -eq "Stage") { $Targets += "//Mojo:mojo" }
        }
        $flags = @("--lockfile_mode=off", "--enable_bzlmod", "--@llvm-project//lldb:enable_python=false", "--incompatible_enable_proto_toolchain_resolution=false")
        # Keep extracted dependencies in the output tree. Junctions into
        # TEMP can silently lose source files during Windows disk cleanup.
        $flags += "--repo_contents_cache="
        $flags += "--@llvm-project//llvm:link_llvm_dylib=false"
        if (-not $WithAMDGPU) {
            $flags += "--repo_env=MOJO_WINDOWS_OPTIONAL_AMDGPU=1"
        }
        $outputRoot = $env:MOJO_WINDOWS_BAZEL_ROOT
        if (-not $outputRoot) { $outputRoot = "$PSScriptRoot/../.win-tools/bazel-root" }
        if ($Action -eq "Analyze") { $flags += "--nobuild" }
        if ($KeepGoing -or $Action -eq "Analyze") { $flags += "--keep_going" }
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
        # Match common.bazelrc across consumers and host tools. MSVC's
        # default __cplusplus value selects incompatible OTel wrapper types.
        $flags += @("--@opentelemetry-cpp//api:with_cxx_stdlib=2017",
                    "--experimental_propagate_custom_flag=@opentelemetry-cpp//api:with_cxx_stdlib")
        # Use LLVM's export annotations on both sides of the DLL boundary.
        # Auto-exporting LLVM would also export MSVC standard library templates.
        $flags += "--per_file_copt=external/.*/llvm/lib/(Support|Demangle|BinaryFormat|TargetParser)/.*[.]cpp@/DLLVM_ENABLE_LLVM_EXPORT_ANNOTATIONS,/DLLVM_EXPORTS"
        # The inline LLVM_ABI class raw_ldbg_ostream needs one exporting TU.
        $flags += "--per_file_copt=external/.*/llvm/lib/Support/Debug[.]cpp@/FIllvm/Support/DebugLog.h"
        # LLVM_MAKE_OPT_ID forwards variadic arguments before token pasting.
        $flags += "--per_file_copt=external/.*/(llvm/lib/ToolDrivers|llvm/lib/ExecutionEngine/JITLink|llvm/tools|lld|clang/lib/Driver)/.*[.]cpp@/Zc:preprocessor"
        $flags += "--per_file_copt=^(Mojo/tools/|Support/lib/Driver/).*[.]cpp@/Zc:preprocessor,/Zc:__cplusplus,/utf-8"
        # LLVM MC, Option and Rewrite are linked statically into the compiler.
        $flags += "--per_file_copt=^(Support|AsyncRT|Mojo/lib/CompilerRT|MLRT|Target)/.*[.]cpp,-^Support/lib/(MDialect|Driver|Compiler)/@/DLLVM_ENABLE_LLVM_EXPORT_ANNOTATIONS"
        $startup = if ($ReuseServer) { "--max_idle_secs=300" } else { "--batch" }
        # Concurrent MLIR compilations can exhaust the Windows commit limit.
        & $Bazel $startup "--output_user_root=$outputRoot" --ignore_all_rc_files build "--jobs=$Jobs" @Targets @flags
        if ($LASTEXITCODE) { throw "Bazel $Action failed. See the first error above." }
        if ($Action -in "TestNative", "Stage") {
            $stage = "windows/out/native"
            New-Item -ItemType Directory -Force $stage | Out-Null
            Copy-Item bazel-bin/bazel/internal/LLVMSupport.dll $stage -Force
            Copy-Item bazel-bin/Support/Globals.dll $stage -Force
            Copy-Item bazel-bin/Mojo/CompilerRT.dll $stage -Force
            Copy-Item bazel-bin/MLRT/Driver/Compilation.dll $stage -Force
            # The generated import library uses the Bazel target name.
            Copy-Item bazel-bin/AsyncRT/AsyncRTRuntimeGlobals.dll "$stage/RuntimeGlobals.dll" -Force
            if ($Action -eq "Stage") {
                Copy-Item bazel-bin/Mojo/CompilerRT.if.lib $stage -Force
                Copy-Item bazel-bin/Mojo/tools/mojo/mojo.exe $stage -Force
                Copy-Item bazel-bin/Mojo/stdlib/std/std.mojoc $stage -Force
                & ./windows/mojo.cmd --version
                if ($LASTEXITCODE) { throw "Staged compiler failed to start" }
            } else {
                & python windows/test_native.py
                if ($LASTEXITCODE) { throw "Native DLL load test failed" }
            }
        }
    }
} finally {
    $env:ZIG_GLOBAL_CACHE_DIR = $oldCache
    $env:BAZEL_VC = $oldVC
    $env:BAZEL_WINSDK_FULL_VERSION = $oldSDK
    Pop-Location
}
