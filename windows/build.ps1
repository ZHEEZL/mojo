[CmdletBinding()]
param(
    [ValidateSet("Analyze", "Build", "Stage", "TestABI", "TestRuntime", "TestNative",
                 "TestCompiler", "TestStdlib", "TestExtended", "TestFile", "TestPaths", "TestLinks",
                 "TestDebug", "TestJITUnwind", "TestUpstream", "TestPython", "TestCUDA", "TestHIP",
                 "TestMAXGPU", "TestInt128")]
    [string]$Action = "Analyze",
    [string]$Bazel = "$PSScriptRoot/../.win-tools/bazel.exe",
    [string]$Zig = "$PSScriptRoot/../.win-tools/ziglang/zig.exe",
    [string[]]$Targets = @("//Mojo:mojo"),
    [ValidateRange(1, 1024)]
    [int]$Jobs = 4,
    [switch]$Optimized,
    [switch]$WithAMDGPU,
    [ValidatePattern('^sm_[0-9]+[a-z]?$')]
    [string]$CudaArch = "sm_120",
    [ValidatePattern('^gfx[0-9a-z]+$')]
    [string]$AmdArch = "gfx1036",
    [switch]$KeepGoing,
    [switch]$ReuseServer
)

$ErrorActionPreference = "Stop"
if ($env:OS -ne "Windows_NT" -or $env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    throw "Run this script in native x64 Windows PowerShell."
}

$bundle = if ($Optimized) { "$PSScriptRoot/out/opt" } else { $PSScriptRoot }
if ($Action -eq "TestCUDA") { $bundle = "$bundle/out/nvidia" }
$launcher = "$bundle/mojo.cmd"
$stage = "$bundle/out/native"
Push-Location "$PSScriptRoot/.."
$oldCache = $env:ZIG_GLOBAL_CACHE_DIR
$oldVC = $env:BAZEL_VC
$oldSDK = $env:BAZEL_WINSDK_FULL_VERSION
try {
    if ($Action -in "TestABI", "TestRuntime") {
        New-Item -ItemType Directory -Force windows/out | Out-Null
        $env:ZIG_GLOBAL_CACHE_DIR = "$PWD/.win-tools/cache"
    }
    if ($Action -eq "TestPython") {
        $saved = @{}
        foreach ($key in "MOJO_PYTHON", "MOJO_PYTHON_LIBRARY", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE", "TEST_MYVAR") {
            $saved[$key] = [Environment]::GetEnvironmentVariable($key)
        }
        try {
            if (-not $env:MOJO_PYTHON) { $env:MOJO_PYTHON = (Get-Command python.exe).Source }
            $env:MOJO_PYTHON_LIBRARY = $null
            $env:PYTHONDONTWRITEBYTECODE = "1"
            $env:PYTHONPATH = "$PWD\Mojo\stdlib\test\python"
            $env:TEST_MYVAR = "MyValue"
            foreach ($suite in "os/test_env", "python/test_python_cpython", "python/test_python_info",
                     "python/test_python_interop", "python/test_python_error_handling",
                     "python/test_python_object", "python/test_ownership") {
                Write-Output "Running $suite"
                & $launcher run "Mojo/stdlib/test/$suite.mojo"
                if ($LASTEXITCODE) { throw "$suite failed with code $LASTEXITCODE" }
            }
            $exe = "$stage/python_interop.exe"
            Write-Output "Building and running native Python interop tests"
            & $launcher build Mojo/stdlib/test/python/test_python_interop.mojo -o $exe
            if ($LASTEXITCODE) { throw "Python interop compilation failed" }
            & $exe
            if ($LASTEXITCODE) { throw "Native Python interop test failed" }
        } finally {
            foreach ($key in $saved.Keys) {
                [Environment]::SetEnvironmentVariable($key, $saved[$key], "Process")
            }
        }
    } elseif ($Action -eq "TestLinks") {
        $exe = "$stage/test_links.exe"
        & $launcher build windows/test_links.mojo -o $exe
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
    } elseif ($Action -in "TestFile", "TestPaths", "TestInt128", "TestJITUnwind") {
        $test = switch ($Action) {
            "TestFile" { "test_file" }
            "TestPaths" { "test_paths" }
            "TestInt128" { "test_int128" }
            "TestJITUnwind" { "test_jit_unwind" }
        }
        $source = "windows/$test.mojo"
        $exe = "$stage/$test.exe"
        & $launcher run $source
        if ($LASTEXITCODE) { throw "$test JIT test failed" }
        & $launcher build $source -o $exe
        if ($LASTEXITCODE) { throw "$test compilation failed" }
        & $exe
        if ($LASTEXITCODE) { throw "$test native test failed" }
    } elseif ($Action -eq "TestHIP") {
        $gpuDir = if (Test-Path "$bundle/out/gpu/out/native/mojo.exe") { "$bundle/out/gpu" } else { $bundle }
        $gpuLauncher = "$gpuDir/mojo.cmd"
        $gpuStage = "$gpuDir/out/native"
        & python windows/test_hip.py
        if ($LASTEXITCODE) { throw "HIP memory round-trip test failed" }
        $tmp = New-Item -ItemType Directory -Force -Path "$gpuDir/hip_verify"
        $hostExe = "$gpuStage/hip_host_extract.exe"
        & $gpuLauncher build -I max/mojo --target-accelerator "amd:$AmdArch" -Xlinker "$gpuStage/DeviceContext.if.lib" -Xlinker "$gpuStage/Runtime.if.lib" windows/test_max_gpu.mojo -o $hostExe
        if ($LASTEXITCODE) { throw "AMD HSACO host build failed" }
        $extracted = & python -c "import struct, re, pathlib; data=pathlib.Path(r'$hostExe').read_bytes(); pos=0; out=None
while True:
    idx=data.find(b'\x7fELF', pos)
    if idx < 0: break
    pos=idx+1
    if idx+64 <= len(data):
        e_type, e_mach = struct.unpack_from('<HH', data, idx+16)
        if e_mach == 0xE0:
            e_shoff = struct.unpack_from('<Q', data, idx+40)[0]
            e_shentsize, e_shnum = struct.unpack_from('<HH', data, idx+58)
            elf = data[idx:idx+e_shoff+e_shentsize*e_shnum]
            m = re.findall(rb'(test_max_gpu_add_one_kernel_[A-Za-z0-9_]+)', elf)
            if m:
                out = pathlib.Path(r'$($tmp.FullName)/add_one_$AmdArch.hsaco')
                out.write_bytes(elf)
                print(f'{out}|{m[0].decode()}')
                break
if out is None: raise SystemExit('No AMDGPU HSACO found')"
        if ($LASTEXITCODE -or -not $extracted) { throw "HSACO extraction failed" }
        $parts = "$extracted".Trim().Split('|', 2)
        $hipExe = "$gpuStage/test_hip.exe"
        & $gpuLauncher build windows/test_hip.mojo -o $hipExe
        if ($LASTEXITCODE) { throw "test_hip.mojo build failed" }
        & $hipExe $parts[0] $parts[1]
        if ($LASTEXITCODE) { throw "Native Mojo HIP kernel launch failed" }
    } elseif ($Action -eq "TestMAXGPU") {
        $gpuDir = if (Test-Path "$bundle/out/gpu/out/native/mojo.exe") { "$bundle/out/gpu" } else { $bundle }
        $gpuLauncher = "$gpuDir/mojo.cmd"
        $gpuStage = "$gpuDir/out/native"
        foreach ($accel in "amd:$AmdArch", "nvidia:$CudaArch") {
            $tag = $accel -replace '[:]', '_'
            Write-Output "Testing MAX DeviceContext on $accel"
            $exe = "$gpuStage/test_max_$tag.exe"
            & $gpuLauncher build -I max/mojo --target-accelerator $accel -Xlinker "$gpuStage/DeviceContext.if.lib" -Xlinker "$gpuStage/Runtime.if.lib" windows/test_max_gpu.mojo -o $exe
            if ($LASTEXITCODE) { throw "MAX GPU compute build failed for $accel" }
            & $exe
            if ($LASTEXITCODE) { throw "MAX GPU compute run failed for $accel" }
            $hello = "$gpuStage/gpu_hello_$tag.exe"
            & $gpuLauncher build -I max/mojo --target-accelerator $accel -Xlinker "$gpuStage/DeviceContext.if.lib" -Xlinker "$gpuStage/Runtime.if.lib" Mojo/docs/site/code/tools/notebooks/gpu_hello.mojo -o $hello
            if ($LASTEXITCODE) { throw "gpu_hello build failed for $accel" }
            $out = & $hello
            if ($LASTEXITCODE -or ($out -join "`n") -cne "Hello from the GPU") { throw "gpu_hello failed for $accel ($LASTEXITCODE): $out" }
            Write-Output "Passed MAX DeviceContext compute and hello on $accel."
        }
    } elseif ($Action -eq "TestDebug") {
        $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        $bat = "$vs\VC\Auxiliary\Build\vcvars64.bat"
        $source = "Mojo/examples/hello.mojo"
        $line = (Select-String -Path $source -SimpleMatch 'print("Hello, Mojo!")').LineNumber
        if (!$line) { throw "Missing hello breakpoint" }
        & $launcher build -O0 -g -Xlinker /DEBUG -Xlinker "/PDB:$stage/debug_hello.pdb" $source -o "$stage/debug_hello.exe"
        if ($LASTEXITCODE) { throw "Debug build failed" }
        Push-Location $stage
        try {
            & cmd.exe /d /c "call `"$bat`" >nul && cl /nologo /EHsc /std:c++20 /Fo:test_debug.obj /Fe:test_debug.exe `"$PSScriptRoot\test_debug.cpp`" dbgeng.lib && test_debug.exe debug_hello.exe hello.mojo $line"
            if ($LASTEXITCODE) { throw "Debugger check failed" }
        } finally {
            Pop-Location
        }
    } elseif ($Action -in "TestStdlib", "TestExtended", "TestUpstream") {
        $suites = @("sys/test_c_types", "time/test_time", "sys/test_dlhandle", "io/test_io_error")
        if ($Action -eq "TestExtended") {
            $suites = @(
                "algorithm/test_map", "algorithm/test_tile", "algorithm/test_vectorize",
                "base64/test_base64", "bit/test_bit", "bit/test_mask",
                "collections/test_array", "collections/test_bitset", "collections/test_dict",
                "collections/test_deque", "collections/test_counter", "collections/test_list",
                "collections/string/test_string_span", "collections/string/test_string"
            )
        }
        if ($Action -eq "TestUpstream") {
            $suites = Get-Content "$PSScriptRoot/upstream.txt"
        }
        $failures = @()
        $savedPython = $env:MOJO_PYTHON
        try {
            if ($Action -eq "TestUpstream" -and -not $env:MOJO_PYTHON) {
                $env:MOJO_PYTHON = (Get-Command python.exe).Source
            }
            foreach ($suite in $suites) {
                Write-Output "Running $suite"
                if ($suite -eq "collections/test_bitset") {
                    & python windows/test_bitset.py $launcher
                } elseif ($suite -eq "format/test_format") {
                    # Adjacent format/test_utils.mojo shadows the test_utils package.
                    Copy-Item "Mojo/stdlib/test/$suite.mojo" "$stage/test_format.mojo"
                    & $launcher run -I Mojo/stdlib/test "$stage/test_format.mojo"
                } else {
                    & $launcher run -I Mojo/stdlib/test "Mojo/stdlib/test/$suite.mojo"
                }
                if ($LASTEXITCODE) {
                    if (!$KeepGoing) { throw "$suite failed with code $LASTEXITCODE" }
                    $failures += $suite
                }
            }
        } finally {
            [Environment]::SetEnvironmentVariable("MOJO_PYTHON", $savedPython, "Process")
        }
        if ($failures.Count) { throw "Failed suites: $($failures -join ', ')" }
    } elseif ($Action -eq "TestCompiler") {
        $example = "Mojo/examples/hello.mojo"
        $exe = "$stage/hello.exe"
        & $launcher build $example -o $exe
        if ($LASTEXITCODE) { throw "Mojo build failed" }
        $output = & $exe
        if ($LASTEXITCODE -or ($output -join "`n") -cne "Hello, Mojo!") {
            throw "Unexpected native output ($LASTEXITCODE): $output"
        }
        Write-Output "Passed native executable test."
        $output = & $launcher run $example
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
        $staging = $Action -in "TestNative", "Stage", "TestCUDA"
        if ($staging) {
            $Targets = @("//AsyncRT:RuntimeGlobals", "//Mojo:CompilerRT", "//MLRT:Driver/Compilation")
            if ($Action -eq "Stage") {
                $Targets += "//Mojo/stdlib/std:std"
                if ($WithAMDGPU) {
                    $Targets += @(
                        "//Mojo/tools/mojo:mojo-nvidia",
                        "//MLRT:Driver/Runtime",
                        "//MLRT:Driver/DeviceContext",
                        "@llvm-project//lld:lld"
                    )
                } else {
                    $Targets += "//Mojo:mojo"
                }
            }
            if ($Action -eq "TestCUDA") {
                $Targets += @("//Mojo/tools/mojo:mojo-nvidia", "//Mojo/stdlib/std:std")
            }
        }
        $flags = @("--lockfile_mode=off", "--enable_bzlmod", "--@llvm-project//lldb:enable_python=false", "--incompatible_enable_proto_toolchain_resolution=false")
        # Keep extracted dependencies in the output tree. Junctions into
        # TEMP can silently lose source files during Windows disk cleanup.
        $flags += "--repo_contents_cache="
        $revision = git describe --always --abbrev=12 --dirty --exclude '*'
        if ($LASTEXITCODE -or $revision -notmatch '^[0-9a-f]{12,40}(-dirty)?$') {
            throw 'Cannot determine Git revision for the Windows compiler'
        }
        $flags += "--//:modular_version_sha=$revision"
        if ($Optimized) { $flags += "--compilation_mode=opt" }
        $flags += "--@llvm-project//llvm:link_llvm_dylib=false"
        if (-not $WithAMDGPU) {
            $flags += "--repo_env=MOJO_WINDOWS_OPTIONAL_AMDGPU=1"
        } elseif (Test-Path $Zig) {
            $flags += "--repo_env=MOJO_WINDOWS_ZIG=$((Resolve-Path -LiteralPath $Zig).Path)"
        }
        $outputRoot = $env:MOJO_WINDOWS_BAZEL_ROOT
        if (-not $outputRoot) { $outputRoot = "$PSScriptRoot/../.win-tools/bazel-root" }
        if ($env:MOJO_WINDOWS_BAZEL_DISK_CACHE) {
            $flags += "--disk_cache=$($env:MOJO_WINDOWS_BAZEL_DISK_CACHE)"
        }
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
        # its own spelling of the language-standard flag plus /utf-8 for fmt.
        $flags += @("--cxxopt=/std:c++20", "--cxxopt=/utf-8",
                    "--host_cxxopt=/std:c++20", "--host_cxxopt=/utf-8")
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
        if ($staging) {
            New-Item -ItemType Directory -Force $stage | Out-Null
            Copy-Item bazel-bin/bazel/internal/LLVMSupport.dll $stage -Force
            Copy-Item bazel-bin/Support/Globals.dll $stage -Force
            Copy-Item bazel-bin/Mojo/CompilerRT.dll $stage -Force
            Copy-Item bazel-bin/Mojo/CompilerRT.if.lib $stage -Force
            Copy-Item bazel-bin/MLRT/Driver/Compilation.dll $stage -Force
            # The generated import library uses the Bazel target name.
            Copy-Item bazel-bin/AsyncRT/AsyncRTRuntimeGlobals.dll "$stage/RuntimeGlobals.dll" -Force
            if ($Action -eq "TestCUDA") {
                $dir = $bundle
                Copy-Item windows/mojo.cmd $dir -Force
                Copy-Item bazel-bin/Mojo/tools/mojo/mojo-nvidia.exe "$stage/mojo.exe" -Force
                Copy-Item bazel-bin/Mojo/stdlib/std/std.mojoc $stage -Force
                $prefix = "test_$([guid]::NewGuid().ToString('N'))"
                $fixture = "Mojo/test/max_license/nvptx-plugin/emit_asm_gpu_kernel.mojo"
                & $launcher build --emit asm -I max/mojo --target-accelerator "nvidia:$CudaArch" -o "$dir/$prefix.s" $fixture
                if ($LASTEXITCODE) { throw "Mojo PTX emission failed" }
                $ptx = @(Get-ChildItem -LiteralPath $dir -Filter "${prefix}_*.ptx")
                if ($ptx.Count -ne 1) { throw "Expected one PTX kernel" }
                & python windows/test_cuda.py $ptx[0].FullName
                if ($LASTEXITCODE) { throw "CUDA driver test failed" }
                $kernel = $ptx[0].BaseName.Substring($prefix.Length + 1)
                $exe = "$stage/test_cuda.exe"
                & $launcher build windows/test_cuda.mojo -o $exe
                if ($LASTEXITCODE) { throw "Native Mojo CUDA host compilation failed" }
                & $exe $ptx[0].FullName $kernel
                if ($LASTEXITCODE) { throw "Native Mojo CUDA host run failed" }
            } elseif ($Action -eq "Stage") {
                $srcMojo = if ($WithAMDGPU) { "bazel-bin/Mojo/tools/mojo/mojo-nvidia.exe" } else { "bazel-bin/Mojo/tools/mojo/mojo.exe" }
                Copy-Item $srcMojo "$stage/mojo.exe" -Force
                # Keep narrow filesystem paths in UTF-8 even on legacy system
                # code pages. Embed before hashing the staged compiler.
                $mt = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\mt.exe" |
                    Sort-Object { [version]$_.Directory.Parent.Name } -Descending |
                    Select-Object -First 1
                if (-not $mt) { throw "Windows SDK x64 Manifest Tool (mt.exe) not found" }
                (Get-Item -LiteralPath "$stage/mojo.exe").IsReadOnly = $false
                & $mt.FullName -nologo -manifest "$PSScriptRoot/mojo.exe.manifest" "-outputresource:$stage/mojo.exe;#1"
                if ($LASTEXITCODE) { throw "Failed to embed UTF-8 manifest in mojo.exe" }
                Copy-Item bazel-bin/Mojo/stdlib/std/std.mojoc $stage -Force
                $stageList = @("mojo.exe", "std.mojoc", "CompilerRT.dll", "CompilerRT.if.lib",
                               "LLVMSupport.dll", "Globals.dll", "RuntimeGlobals.dll", "Compilation.dll")
                if ($WithAMDGPU) {
                    Copy-Item bazel-bin/external/+llvm_configure+llvm-project/lld/lld.exe "$stage/lld.exe" -Force
                    Copy-Item bazel-bin/MLRT/Driver/Compilation.if.lib $stage -Force
                    Copy-Item bazel-bin/MLRT/Driver/Runtime.dll $stage -Force
                    Copy-Item bazel-bin/MLRT/Driver/Runtime.if.lib $stage -Force
                    Copy-Item bazel-bin/MLRT/Driver/DeviceContext.dll $stage -Force
                    Copy-Item bazel-bin/MLRT/Driver/DeviceContext.if.lib $stage -Force
                    $stageList += @("lld.exe", "Compilation.if.lib", "Runtime.dll", "Runtime.if.lib",
                                    "DeviceContext.dll", "DeviceContext.if.lib")
                }
                if ($Optimized) {
                    Copy-Item windows/mojo.cmd $launcher -Force
                }
                $version = & $launcher --version
                if ($LASTEXITCODE -or "$version" -notlike "Mojo * ($revision)") {
                    throw "Unexpected compiler version for $revision ($version)"
                }
                # TestNative may refresh DLLs independently of the compiler.
                # Record the exact set staged together for subsequent packaging.
                $files = @{}
                foreach ($name in $stageList) {
                    $files[$name] = (Get-FileHash -LiteralPath "$stage/$name").Hash
                }
                @{ revision = $revision; optimized = [bool]$Optimized; gpu = [bool]$WithAMDGPU; files = $files } |
                    ConvertTo-Json | Set-Content -LiteralPath "$bundle/out/stage.json" -Encoding ascii
                Write-Output $version
            } else {
                & python windows/test_native.py $stage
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
