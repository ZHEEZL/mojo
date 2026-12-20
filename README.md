# Mojo for Windows x64

This experimental fork of [Modular](https://github.com/modular/modular)
builds the Mojo compiler and standard library natively on Windows.
You can run a Mojo program through the JIT or compile it into a Windows
x64 executable. Both paths work without WSL.

[Build guide](windows/README.md) · [Mojo examples](Mojo/examples) · [Language documentation](https://mojolang.org/docs/)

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

## What works today

- `./windows/build.ps1 TestCompiler` checks the output and exit codes of
  both the JIT and the compiled example after staging.
- `./windows/build.ps1 TestStdlib` runs the Mojo tests for C type widths,
  timers, sleep and dynamic library loading against the staged compiler.
- `./windows/build.ps1 TestFile` checks Unicode file paths, byte reads and
  writes, 64-bit seeks and file errors through both the JIT and a native executable.
- `./windows/build.ps1 TestNative` checks DLL loading, runtime initialization,
  aligned allocation and CPython discovery.
- [Component tests](windows/README.md#reproduce-the-component-tests) cover
  the Windows x64 C ABI, memory allocation and Unicode DLL paths.

This is an unoptimized development build. LLDB and Crashpad are disabled,
and the default configuration omits AMDGPU. The full upstream test suite
and MAX workloads remain unverified on Windows.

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
