# Native Windows x64 port

This experimental branch tracks Modular's Mojo sources. The full compiler
does not build yet. There is no working mojo.exe in this branch.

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

## Reproduce compiler analysis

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

The Build action requests compilation of //Mojo:mojo after analysis.
Both commands are development diagnostics until the native build is complete.

## Native build status

Bazel 9.0.0 completed analysis of //Mojo:mojo on x64 Windows with 287
packages, 29,159 configured targets and one requested target. The Build
action reaches MSVC compilation. A successful Analyze run executes no
compiler actions and does not produce mojo.exe.

The Windows configuration uses the system allocator for AsyncRT globals.
It omits the unsupported LLDB tools from the launcher and disables Crashpad
uploads and nonfatal crash dumps. LLVM fatal errors still go to stderr.
The development launcher skips the Unix runtool initializer, so runtime
path discovery needs verification once the compiler links.

For an end-to-end check, build the compiler, run Mojo/examples/hello.mojo,
then compile it to a standalone PE executable and run it from a fresh
PowerShell session. None of those three checks has passed yet.

Build requires Visual Studio C++ Build Tools with an x64 compiler and Windows
SDK. The tested combination is MSVC 14.44 and SDK 10.0.26100.0. The script
discovers VC via vswhere and accepts BAZEL_VC and MOJO_WINDOWS_BAZEL_ROOT.
Run ./windows/build.ps1 Build to resume the incremental build.

The Windows Protobuf bootstrap uses cmd.exe to invoke protoc directly.
Both plugin.upb and plugin.upb_minitable outputs were generated. The
standard library Win32 loader tests still require a working Mojo compiler.
