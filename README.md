# Mojo for Windows x64

**Status: experimental preview · Native CPU execution works · GPU support is experimental**

This community fork of [Modular](https://github.com/modular/modular) runs
Mojo directly on Windows x64 without WSL. Run a program with the JIT or
compile it to a Windows executable and ship the required runtime DLLs alongside it.

[Build from source](#build-from-source) · [Run your first program](#run-your-first-program) · [Build guide](windows/README.md) · [Mojo documentation](https://mojolang.org/docs/)

## Project readiness

**Ready for local CPU development and testing.** Try the examples, file I/O
and Windows DLL calls. Validate your own dependencies before deploying an
application. The full upstream test suite and MAX workloads remain unverified.

| Area | Evidence from Windows x64 testing |
| --- | --- |
| Compiler and runtime | The same Hello World program passed through the JIT and as a compiled `.exe`. |
| Standard library | 50/50 selected tests passed for C type widths, timers, DLL loading and I/O errors. |
| Files and paths | Tests passed for Unicode paths, file I/O, directories, symlinks and junctions. UNC tests cover path parsing only. |
| Extended coverage | 14 selected suites cover algorithms, Base64, bit operations, collections and strings. |
| Debugging | The Windows launcher omits LLDB and Crashpad. JIT exception unwinding still needs testing. |

The Windows runtime provides signed 128-bit division and remainder helpers.
The [extended checks](windows/README.md#extended-checks) run BitSet bounds
violations in separate Windows processes.

### Local development builds

The following results come from local builds beyond
[`942d80e8`](https://github.com/ZHEEZL/mojo/commit/942d80e8). That checkout
supports the CPU workflow below. Later features require the corresponding
changes to the build scripts and sources.

- **Optimized build and Python.** The optimized compiler passed JIT and
  executable checks. Selected CPython interop tests passed on Windows x64.
- **Packaging.** The portable ZIP and unsigned per-user MSI were tested
  locally. The MSI check covered upgrade, execution, uninstall and
  preservation of user data. The package version is separate from the
  compiler's development version, `1.4.0.dev0`.
- **NVIDIA.** A separate NVPTX build produced a kernel tested on an RTX 5070
  Laptop GPU. A native Mojo host launched it through the CUDA Driver API.
  All 64 outputs matched. Full MAX GPU runtime support remains unverified.
  The default build omits AMDGPU.

## Build from source

Use x64 PowerShell, Git, Visual Studio C++ Build Tools and the Windows SDK.
The port was tested with MSVC 14.44, SDK 10.0.26100.0 and Bazel 9.0.0.
Choose a short checkout path. The first build compiles LLVM and can take
several hours.

```powershell
git clone --branch windows-native https://github.com/ZHEEZL/mojo.git
cd mojo
```

[Download and verify the Windows Bazel executable](windows/README.md#build-the-compiler),
then build the compiler, runtime and standard library together.

```powershell
./windows/build.ps1 Stage -ReuseServer
./windows/mojo.cmd --version
```

## Run your first program

The [hello example](Mojo/examples/hello.mojo) contains just two lines of Mojo.

```mojo
def main():
    print("Hello, Mojo!")
```

Run it directly, then compile and launch the same program as a Windows executable.

```powershell
./windows/mojo.cmd run Mojo/examples/hello.mojo
./windows/mojo.cmd build Mojo/examples/hello.mojo -o windows/out/native/hello.exe
./windows/out/native/hello.exe
```

Both runs print `Hello, Mojo!`. The executable depends on the runtime DLLs
in `windows/out/native`. Keep them beside the executable or add their
directory to `PATH` for the process.

## Verify your build

After `Stage`, run these checks from the repository root in x64 PowerShell.

```powershell
./windows/build.ps1 TestCompiler
./windows/build.ps1 TestStdlib
./windows/build.ps1 TestExtended -KeepGoing
./windows/build.ps1 TestInt128
./windows/build.ps1 TestPython
./windows/build.ps1 TestFile
./windows/build.ps1 TestPaths
./windows/build.ps1 TestLinks
```

`TestCompiler` checks output and exit codes. `TestStdlib` runs the selected
standard library suites. The remaining commands exercise Windows file and
directory operations. See the [build guide](windows/README.md) for
prerequisites, component tests and additional options in your checkout.

The default configuration uses Bazel fastbuild. If your build script
supports `-Optimized`, use the matching launcher for that build.

```powershell
./windows/build.ps1 Stage -Optimized -ReuseServer
./windows/out/opt/mojo.cmd run Mojo/examples/hello.mojo
```

## Upstream project

This fork tracks the [Modular Platform](https://github.com/modular/modular).
See the [Mojo documentation](https://mojolang.org/docs/) and
[MAX documentation](https://max.modular.com/) for the upstream projects.

## License

Mojo and its contributions are licensed under the Apache License v2.0
with LLVM Exceptions. See [Licenses/APACHE_LICENSE](Licenses/APACHE_LICENSE).

Portions of the MAX source code and its binary distribution are licensed
under the [Licenses/MAX_LICENSE](Licenses/MAX_LICENSE), with the
remainder of the source under the Apache License v2.0 with LLVM
Exceptions. See [Licenses/APACHE_LICENSE](Licenses/APACHE_LICENSE).

### Third party licenses

You are entirely responsible for checking and validating the licenses of third
parties (for example, Hugging Face) for related software and libraries that are
downloaded.
