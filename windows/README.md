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
dependencies into a Bazel cache under TEMP. Use a short checkout path.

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

## Current build blockers

Native Bazel 9.0.0 loads the LLVM overlay and reaches target analysis. The
last run reported missing Windows selections for the following dependencies.

- //bazel/internal:tcmalloc_numa_aware and tcmalloc_want_numa_aware.
  AsyncRT RuntimeGlobals still requests the Linux/macOS allocator libraries.
  Its system allocator option needs a Windows configuration and matching
  dependency selection. CompilerRT memory tests do not build AsyncRT.
- @crashpad//:client. The vendored build supports macOS and Linux.
  The launcher disables crash reporting at run time, but the binary still
  links the client. A Windows build needs a native backend or a
  compile-time opt-out.

The Windows entry point disables LLDB Python integration because LLVM's
dynamic script interpreter configuration excludes Windows. Windows support
for the rest of the host toolchain, linking, JIT, standard library and
runtime remains unverified. The first end-to-end acceptance test is to run
Mojo/examples/hello.mojo with a source-built Windows compiler and execute
the program again as a standalone PE executable.
