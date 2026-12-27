# Native Windows x64 port

This experimental branch builds a native x64 Windows compiler with MSVC.
The development build reports `Mojo 1.4.0.dev0` followed by the abbreviated
Git revision. The suffix `-dirty` indicates tracked local changes at build
time. The default configuration uses fastbuild. A separate
[optimized build](#optimized-compiler) is available.

## Reproduce the component tests

Run in x64 PowerShell from the repository root. The tests use Zig's native
Windows C and C++ toolchain. Python is only needed to install its wheel.
No Bash, WSL, container or POSIX emulation is used by these tests.

```powershell
py -3.11 -m pip install --only-binary=:all: --target .win-tools ziglang==0.15.2
./windows/build.ps1 TestRuntime
./windows/build.ps1 TestABI
```

- TestRuntime builds the actual CompilerRT memory implementation and
  Support allocator into windows/out/MojoMemory.dll. A linked client checks
  allocation, default and explicit alignment, writes, invalid alignment,
  zero length and release. A second executable uses the compiler's Windows
  loader helper to load a copy from a Unicode path, call exports and unload it.
  This covers the helper in isolation. The full plugin manager needs LLVM.
- TestABI checks the Windows LLP64 data model and inspects Clang LLVM IR for
  an x64 MSVC target. It also runs a native C executable. The reference
  signatures correspond to the new cases in
  [cabi-kgen-types.mlir](../Mojo/test/kgen/kgen-to-llvm/cabi-kgen-types.mlir).
  Verifying the Mojo lowering itself requires kgen-opt and FileCheck.
  The [stdlib tests](../Mojo/stdlib/test/sys/test_c_types.mojo) require Mojo.

The allocator DLL is only a component test artifact. It cannot run Mojo
programs on its own.

## Build the compiler

Upstream pins a BuildBuddy Bazel distribution without a Windows executable.
These commands use stock Windows Bazel 9.0.0 and skip the Unix build wrapper
and its rc files. The first analysis fetches and extracts LLVM and other
dependencies into a Bazel cache on the project drive. Use a short checkout path.

```powershell
New-Item -ItemType Directory -Force .win-tools | Out-Null
$url = 'https://releases.bazel.build/9.0.0/release/bazel-9.0.0-windows-x86_64.exe'
Invoke-WebRequest $url -OutFile .win-tools/bazel.exe
if ((Get-FileHash .win-tools/bazel.exe).Hash -ne '463FAEE497DF2913854D80776784137CB47F42960B4EF4E4F85068C8DA4849A8') {
    throw 'Bazel checksum mismatch'
}
./windows/build.ps1 Analyze
```

Analyze checks the build graph only. Build requests //Mojo:mojo.
Stage also builds the runtime and copies the compiler, import library,
DLLs and std.mojoc into `windows/out/native`.

```powershell
./windows/build.ps1 Stage -ReuseServer
./windows/mojo.cmd --version
./windows/mojo.cmd --help
./windows/mojo.cmd run Mojo/examples/hello.mojo
./windows/mojo.cmd build Mojo/examples/hello.mojo -o windows/out/native/hello.exe
./windows/out/native/hello.exe
```

The launcher scopes DLL lookup and Mojo configuration to the child process.
For `build` it initializes the x64 Visual Studio environment. Keep the
runtime DLLs next to generated executables or put their directory on PATH.
The example prints `Hello, Mojo!` in both modes. To rebuild the example
and check both outputs and exit codes, run `./windows/build.ps1 TestCompiler`
after Stage. This test uses the staged compiler and requires no Bazel server.

## Check the standard library

Run `./windows/build.ps1 TestFile` after staging to exercise
[`open`](test_file.mojo) through the JIT and a native executable. The test
creates folders and overwrites `windows/out/io test/данные/пример.txt`.
It checks `r`, `w`, `rw` and `a`, mixed path separators, a seek beyond
4 GiB, and errors for missing files and embedded NULs. The Windows CRT
opens files in binary mode so offsets count bytes and newlines are preserved.

Run `./windows/build.ps1 TestPaths` for directory creation, removal,
Unicode names and path splitting through the JIT and a native executable.
The UNC cases operate on strings only and do not contact a file server.

Run `./windows/build.ps1 TestLinks` on a volume that supports junctions
and symbolic links. This test needs permission to create directory symlinks.
It checks that both kinds of link lead to a file and that only a symbolic
link reports true for `islink`. It removes the temporary links and target
after the test.

After staging, run the following command from the repository root.

```powershell
./windows/build.ps1 TestStdlib
```

This runs four suites through the JIT and stops on the first failed suite.

| Suite | Coverage |
| --- | --- |
| [C types](../Mojo/stdlib/test/sys/test_c_types.mojo) | Windows LLP64 integer widths |
| [Time](../Mojo/stdlib/test/time/test_time.mojo) | Performance counters, elapsed time and fractional sleeps |
| [Dynamic libraries](../Mojo/stdlib/test/sys/test_dlhandle.mojo) | DLL handles, C calls, Unicode paths and loader errors |
| [I/O errors](../Mojo/stdlib/test/io/test_io_error.mojo) | Error codes, portable error kinds and formatting |

These suites compile on each invocation. Allow several minutes for a
development build. To check a suite as a native executable, use the same
source file with `build` and put the executable beside the staged DLLs.

```powershell
./windows/mojo.cmd build Mojo/stdlib/test/time/test_time.mojo -o windows/out/native/test_time.exe
./windows/out/native/test_time.exe
```

## Extended checks

After staging, run `./windows/build.ps1 TestExtended -KeepGoing` for 14 suites
covering algorithms, Base64, bit operations, collections and strings.
Use `TestInt128` to check signed 128-bit division and remainder through both
JIT and native compilation. Add `-Optimized` to test the optimized build.

The BitSet suite uses a temporary copy of the test source to replace its
POSIX fork harness. Four child processes must terminate with the Windows
illegal-instruction status and the expected bounds error. The parent suite
then checks the ordinary assertions. The source in the checkout is unchanged.

## Python interop

After Stage, run `./windows/build.ps1 TestPython` with x64 CPython on
`PATH`. To select an interpreter explicitly, set `$env:MOJO_PYTHON` to
the full path to its `python.exe`. The test uses the repository's Python
fixtures and asks the selected interpreter for its DLL. It restores the
caller's environment when finished.

With CPython 3.11.0, the seven JIT suites cover 86 tests for environment
variables, CPython APIs, interpreter version handling, imports, conversions,
exceptions and object ownership. The script also compiles the six interop
tests to `windows/out/native/python_interop.exe` and runs them with the same
fixture path. These checks cover calling Python from Mojo. Building importable
Python extension modules is separate.

## Optimized compiler

`./windows/build.ps1 Stage -Optimized -ReuseServer` uses Bazel's opt configuration.
It recompiles LLVM and the compiler, and stages the result separately from
the default build. Run `./windows/out/opt/mojo.cmd run Mojo/examples/hello.mojo`
to select it. Pass `-Optimized` to `TestCompiler`, `TestStdlib` or `TestPython`
to check that build. Use `python windows/package.py --optimized` to produce
`windows/out/mojo-windows-x64-opt.zip`. For an MSI, add `--msi` with a
new package version.

## String benchmarks

After `Stage -Optimized`, run `./windows/bench_strings.cmd` from the
repository root on a Zen 4 CPU with AVX-512BW. It builds the Mojo wrappers
with `-O3 --target-cpu znver4` and the C++20 harness with MSVC
`/O2 /arch:AVX512`. It requires the x64 Visual Studio C++ Build Tools.
Do not run this CPU-specific benchmark on a machine without AVX-512BW.

The harness compares `StringSpan.count("\n")` and `is_ascii_digit()` with
`std::count`, `std::all_of` and explicit AVX-512 loops. It checks short
inputs, byte offsets and guarded page boundaries before timing. Each CSV row
reports median nanoseconds per call over 11 shuffled rounds after one warmup.
The inputs are reused in memory. The measurements include indirect calls
but exclude compilation, file I/O, allocation and encoding conversion.
For a before/after comparison, save the old `windows/out/perf/mojo.dll`
as `before.dll` in the same folder and run `./windows/bench_strings.cmd before.dll`
after rebuilding the standard library. The old DLL must use a compatible runtime.

## Portable Windows archive

After staging, run `python windows/package.py` from the repository root.
The packager checks the compiler revision against Git and all eight runtime
files against SHA-256 values recorded in `out/stage.json` by Stage. Run Stage
again after changing the build or refreshing only the runtime DLLs.
It packages only the compiler, runtime, standard library, launcher, sample,
instructions and license files. It extracts the ZIP to a temporary directory
with spaces, Cyrillic characters and an exclamation mark, then checks the
version and runs the example through both JIT and native compilation.
On success it writes `windows/out/mojo-windows-x64.zip` and a SHA-256 file.
See the [portable instructions](portable.md) for prerequisites.

## Windows Installer

Run `MojoSetup.exe` for the English or Russian setup wizard. It contains the
x64 MSI and installs for the current user. The default folder is
`%LOCALAPPDATA%\Programs\MojoWindowsDev`. You can choose another folder,
add it to your user PATH, and choose Start menu and desktop shortcuts.
Open a new terminal to use the updated PATH. The machine PATH stays unchanged.
Select **Launch Mojo** and run `mojo.cmd run hello.mojo` to test the compiler.
Run the same EXE again for repair or removal.

For unattended deployment, the MSI accepts `INSTALLFOLDER`, `ADDTOPATH=1`,
`STARTMENU=0` and `DESKTOPLINK=1`. By default only the Start menu shortcut
is enabled. Windows Settings also supports removal.
Keep projects outside the installation directory.

To build the unsigned MSI after staging, use a .NET SDK and WiX 5.
The three-part installer version tracks package revisions independently
of the compiler's development version. Increase it for each upgrade.

```powershell
dotnet tool install wix --version 5.0.2 --tool-path .win-tools/wix
.win-tools/wix/wix.exe extension add -g WixToolset.UI.wixext/5.0.2
python windows/package.py --optimized --msi 1.4.10
```

In a profile without an existing installation, the following test installs
the package in a temporary directory, runs the compiler and uninstalls it.
Pass `-PreviousMsi` with an earlier MSI path to test upgrading as well.

```powershell
./windows/test_msi.ps1 -Msi windows/out/mojo-windows-x64-1.4.8.msi -PreviousMsi windows/out/release-1.4.7/mojo-windows-x64-1.4.7.msi -ExpectedZip windows/out/mojo-windows-x64-opt.zip -ExpectedCompiler windows/out/opt/out/native/mojo.exe
```

## AMD HIP and NVIDIA CUDA GPU support

`./windows/build.ps1 Stage -Optimized -WithAMDGPU -ReuseServer -Jobs 3` builds
and stages a unified `mojo.exe` with CPU, AMDGPU and NVPTX backends alongside
`lld.exe`, `DeviceContext.{dll,if.lib}`, `Runtime.{dll,if.lib}` and
`Compilation.{dll,if.lib}`.

On Windows hosts where MSVC `cl.exe` hits `fatal error C1060` on LLVM's 36 MB
`AMDGPUGenInstrInfo.inc` table inside `AMDGPUMCTargetDesc.cpp`,
`bazel/public-patches/llvm_project.bzl` routes only that single translation unit
through `windows/compile_amdgpu_desc.py` using Zig Clang targeting the MSVC ABI
and STL (`-nostdinc++`, `/MD`, `msvcprt.lib`, `_MSC_VER=1900`, `-O2 -g0`).
`windows/mojo.cmd` sets `MODULAR_MOJO_MAX_LLD_PATH` when `lld.exe` sits beside
`mojo.exe`. `ObjectCompiler.cpp` closes temporary object and linker-log handles
before launching `lld.exe` to avoid Windows sharing violations (`0x20`).

```powershell
./windows/build.ps1 TestHIP -Optimized -AmdArch gfx1036
./windows/build.ps1 TestMAXGPU -Optimized -AmdArch gfx1036 -CudaArch sm_120
./windows/build.ps1 TestCUDA -ReuseServer -CudaArch sm_120
./windows/build.ps1 TestJITUnwind -Optimized
```

Verified on Ryzen 9 7845HX (Radeon 610M `gfx1036` + RTX 5070 Laptop `sm_120`):
- `TestHIP`: HIP memory round-trip (`test_hip.py`) plus extracting the embedded
  `gfx1036` `.hsaco` and launching it directly via `amdhip64_6.dll` (`test_hip.mojo`),
  checking 61 incremented and 3 unchanged elements. When `hsa-runtime64.dll` is
  absent on Windows, `AcceleratorArch.cpp` falls back to `hipGetDevicePropertiesR0600`
  (`gcnArchName` at offset 1160).
- `TestMAXGPU`: end-to-end `max.gpu.host.DeviceContext` compilation and execution
  (`windows/test_max_gpu.mojo` and `gpu_hello.mojo`) on both `amd:gfx1036` and
  `nvidia:sm_120` using the single unified `mojo.exe`.
- `TestCUDA`: PTX emission and loading via `nvcuda.dll` from Python and Mojo.
- `TestJITUnwind`: nested calls raising and catching errors with `finally` cleanup
  in both JIT (using `RtlAddFunctionTable`/`RtlDeleteFunctionTable` in
  `COFFImageBasePlugin`) and native executables.

Known limitations:
- Release packages are unsigned and were verified with a minimal `PATH`, not on a
  separate clean Windows VM.
- `max/mojo` sources, `ptxas.exe` / `nvptxcompiler`, and GPU drivers are not bundled.
- `//Mojo:MojoLLDB` cannot link on Windows with `link_llvm_dylib=false`: both
  `MojoLLDB` and `lldb24.0.0git.dll` statically link the same 89 LLVM libraries
  without MSVC `LLVM_ABI` export annotations (even after patching
  `lldb24.0.0git` to link `//bazel/internal:LLVMSupport`).
  `@llvm-project//lldb:gdb-server` is marked `@platforms//:incompatible` on Windows;
  standalone `@llvm-project//lldb:lldb` analyzes cleanly but is not bundled.
  `TestDebug` verifies CodeView/PDB source breakpoints and stepping via `dbgeng.lib`.
- `windows/upstream.txt` covers 232 standalone suites (including `math/test_bf16_narrow`,
  `builtin/test_math`, `os/test_stat`, `os/test_listdir`, `os/test_link`,
  `os/test_symlink`, `os/test_isatty`, and `tempfile/test_tempfile`).
  `TestUpstream` automatically defaults `MOJO_PYTHON` when unset.
- `Mojo/stdlib/test/gpu/` (6 suites) pass 12/12 on both `amd:gfx1036` and
  `nvidia:sm_120`.
- `HIPDriver.cpp` falls back from `amdhip64_6.dll` to `amdhip64_7.dll` (ROCm 7).
  `CUDACompilationDevice.cpp` and `CUDACompilationDriver.cpp` enable
  `MODULAR_NVPTX_COMPILER_PATH` (`ptxas.exe`) and `NVPTX.dll` on Windows.
  `Target/lib/Support/HostMemory.cpp` implements `queryHostMemory()` via
  `GlobalMemoryStatusEx`.
- `math/test_bf16_narrow.mojo` and `windows/verify_bf16_2e32.mojo` verify the
  subnormal-preserving `f32 -> bf16` narrowing (`(abs_b - 0x8001) < 0x007F7FFF`).
- `StringSpan.count()` uses AVX-512BW `VPSADBW` batch accumulation (`width == 64`),
  with the 4-way `reduce_bit_count()` fallback on other targets.
- Windows stdlib gaps remaining: `fcntl`, `fchdir`, `os/process.mojo` (`CreateProcessW`),
  `net/` (`Winsock2`), `experimental/sync/test_mutex` (`SRWLOCK`), and `sys/test_mman`.
  Windows UCRT Bessel references (`_j0`, `_y1`) diverge from exact series values
  at `j0(-49.9997)` and `y1(12.0)`/`y1(+inf)`.

## Native build status

The Windows configuration uses the system allocator for AsyncRT globals.
It omits the unsupported LLDB tools from the launcher and disables Crashpad
uploads and nonfatal crash dumps. LLVM fatal errors still go to stderr.
MSVC reports LNK4217 warnings about imported symbols that resolve locally
when the compiler links static LLVM components alongside runtime DLLs.

Build requires Visual Studio C++ Build Tools with an x64 compiler and Windows
SDK. The tested combination is MSVC 14.44 and SDK 10.0.26100.0. The script
discovers VC via vswhere and accepts BAZEL_VC and MOJO_WINDOWS_BAZEL_ROOT.
Run ./windows/build.ps1 Build to resume the incremental build.

For shorter Windows development cycles, use the same Bazel flags and cache
with a named target or the native runtime check.

```powershell
./windows/build.ps1 Build -Targets //Support:Globals -ReuseServer
./windows/build.ps1 TestNative -ReuseServer
```

`-ReuseServer` keeps Bazel available for five idle minutes. Without it the
script uses batch mode. Bazel runs up to four jobs by default. Use `-Jobs`
to tune parallelism and `-KeepGoing` to build independent targets after
the first error.

The Windows script makes AMDGPU optional because compiling the generated
register tables with MSVC consumed over 30 GB in a single process. Use
`-WithAMDGPU` to restore the full backend list. Changing this option
reconfigures LLVM and recompiles most C++ targets. The default build
does not provide an AMDGPU code generator.

`TestNative` requires x64 Python 3.8+ on PATH as
`python` with the standard venv module. It builds AsyncRT globals, the MLRT
compilation driver and CompilerRT using MSVC. It stages the runtime DLLs
in `windows/out/native` under the names in their PE import tables, loads
them in a fresh Python process and checks the
initial CPU device and MAX context pointers, aligned allocation, conversion
from double to binary16 and CPython
discovery in a virtual environment with spaces and non-ASCII characters in
its path. It does not execute Mojo code.

The Windows Protobuf bootstrap uses cmd.exe to invoke protoc directly.
Both plugin.upb and plugin.upb_minitable outputs were generated. The
full upstream test suites remain unverified. The JIT resolves UCRT and
kernel32 symbols and uses a local
COFF image base for each graph. The smoke test does not cover exception
unwinding through JIT code.
