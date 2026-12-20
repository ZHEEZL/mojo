# Native Windows x64 port

This experimental branch builds a native x64 Windows compiler with MSVC.
The development build reports `Mojo 1.4.0.dev0 (deadbeef)`. The revision
is a placeholder. This is an unoptimized build and precompiling the standard
library can take several minutes.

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
initial CPU device and MAX context pointers, aligned allocation and CPython
discovery in a virtual environment with spaces and non-ASCII characters in
its path. It does not execute Mojo code.

The Windows Protobuf bootstrap uses cmd.exe to invoke protoc directly.
Both plugin.upb and plugin.upb_minitable outputs were generated. The
standard library Win32 loader tests and full upstream test suites remain
unverified. The JIT resolves UCRT and kernel32 symbols and uses a local
COFF image base for each graph. The smoke test does not cover exception
unwinding through JIT code.
