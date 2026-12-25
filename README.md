# Mojo for Windows x64

[![Windows x64 Release (MSI + ZIP)](https://github.com/ZHEEZL/mojo/actions/workflows/windows-release.yml/badge.svg)](https://github.com/ZHEEZL/mojo/actions/workflows/windows-release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/ZHEEZL/mojo?include_prereleases&label=Windows%20MSI)](https://github.com/ZHEEZL/mojo/releases)
![Platform](https://img.shields.io/badge/Windows-x64%20(Intel%20%26%20AMD)-0078D6)
![License](https://img.shields.io/badge/License-Apache%202.0%20%2B%20LLVM-blue)

Native **Windows x64** port and performance-optimized community fork of [Modular Mojo](https://github.com/modular/modular). Run Mojo directly on Windows **without WSL, containers, or POSIX emulation** — via JIT (`mojo run`) or compiled native Windows executables (`mojo build`), with Intel & AMD x64 CPU support and experimental AMD HIP + NVIDIA CUDA GPU execution.

[Download Installer (`.msi`)](#quick-install-msi--portable-zip) · [Performance vs Rust](#performance-mojo-14-vs-rust-1100) · [Capabilities & Tests](#feature-matrix) · [Build from Source](#build-from-source) · [Detailed Windows Guide](windows/README.md)

---

## Quick Install (MSI / Portable ZIP)

> Prebuilt binaries are built automatically by GitHub Actions on `windows-2022` and tested end-to-end (`test_msi.ps1`).

1. Open [**Releases**](https://github.com/ZHEEZL/mojo/releases) and download:
   - **`mojo-windows-x64-<version>.msi`** — per-user Windows installer (`%LOCALAPPDATA%\Programs\MojoWindowsDev`, no admin privileges required, Start Menu shortcut, clean uninstall), **or**
   - **`mojo-windows-x64-opt.zip`** — portable archive (extract anywhere).
2. Open **Mojo Windows Dev** from the Start Menu (or open PowerShell in the extracted folder) and run:

```powershell
.\mojo.cmd --version
.\mojo.cmd run hello.mojo
.\mojo.cmd build hello.mojo -o out\native\hello.exe
.\out\native\hello.exe
```

Both commands print `Hello, Mojo!`.

### Intel & AMD x64 Compatibility

- **Portable compiler binaries:** `mojo.exe` and all runtime DLLs are compiled for baseline **x86-64 (SSE2)** — no host-specific `/arch:AVX2` or `/arch:AVX512` flags — so the installer runs on any x64 **Intel or AMD** CPU.
- **Automatic per-CPU codegen:** `std.mojoc` is portable IR; SIMD fast paths (`AVX2`, `AVX-512F`, `AVX-512BW`) are guarded by compile-time feature checks (`CompilationTarget._has_feature`) and dispatch cleanly to the target CPU.
- **Verified across 7 CPU targets in CI:** `x86-64`, `haswell`, `alderlake` (Intel without AVX-512), `skylake-avx512`, `znver2`, `znver3` (AMD without AVX-512), and `znver4`.

> **Prerequisites:** `mojo.cmd run` works out of the box (requires standard x64 Visual C++ Redistributable). `mojo.cmd build` links native `.exe` binaries using Visual Studio x64 C++ Build Tools.

---

## Performance: Mojo 1.4 vs Rust 1.100

Measured on **AMD Ryzen 9 7845HX (Zen 4)**, single-threaded, pinned to core 2, `HIGH_PRIORITY_CLASS`, shuffled round order, median of measured rounds, comparing **Mojo `1.4.0.dev0`** (`-O3 --target-cpu znver4`) against **Rust `1.100.1`** (`-C opt-level=3 -C target-cpu=native -C codegen-units=1`). Every benchmark verifies bit-exact / checksum-exact output against Rust on every run.

### Real-World End-to-End Benchmarks (8 / 8 wins)

| # | Workload | Mojo-std (`Dict`) | **Mojo (opt)** | Rust-std | Rust-FxHash | **Mojo vs Rust** | Verification |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| 1 | **1BRC CSV** (2M rows, 28.4 MB, 413 stations) | 87.18 ms | **54.83 ms** | 138.08 ms | 99.48 ms | **2.52×** / **1.81×** | Exact checksum |
| 2 | **NDJSON Log Parser + GroupBy** (200k rows, 23 MB) | 30.88 ms | **13.76 ms** | — | 33.18 ms | **1.07×** std / **2.41×** opt | Exact checksum |
| 3 | **Dijkstra Shortest Paths** (200k V, 1.6M E, CSR) | — | **67.40 ms** | 117.55 ms | — | **1.74×** | Full `dist[]` equality |
| 4a | **LZ4 Block Compress** (8 MB logs, 4.82× ratio) | — | **11.24 ms** (746 MB/s) | 14.12 ms (594 MB/s) | — | **1.26×** | Cross-decompress `memcmp` |
| 4b | **LZ4 Block Decompress** (8 MB logs) | — | **3.60 ms** (2332 MB/s) | 8.78 ms (955 MB/s) | — | **2.44×** | Cross-decompress `memcmp` |
| 5 | **SQL HashJoin + GroupBy + OrderBy** (50k × 1M) | 13.71 ms | **7.64 ms** | 18.00 ms | 10.41 ms | **2.35×** / **1.36×** | Exact checksum |
| 6 | **1080p Image Pipeline** (RGB→Gray→Blur5×5→Sobel) | — | **1.69 ms** | 8.41 ms | — | **4.97×** | Bit-exact `memcmp` |
| 7 | **K-Means 32D** (65,536 pts × 16 × 10 iters) | — | **46.46 ms** | 182.06 ms | — | **3.92×** | `diff = 0` assignments |

**Geometric mean speedup:** **2.23×** vs fastest Rust (`FxHash`/std) · **2.49×** vs `Rust-std` (SipHash).

### Standard Library Optimizations Included in This Fork

All stdlib changes are verified with `-D ASSERT=all` (**268/268** tests passing across `test_sort`, `test_list`, `test_string_span`, `test_dict`, `test_hash`, `test_hasher`):

- **Integral `sort` ([`sort.mojo`](Mojo/stdlib/std/builtin/sort.mojo)):** Adaptive MSD radix sort with OR-diff bit-width detection, in-place Ska partitioning for large arrays, zero-alloc single-byte counting and small-cardinality (`K <= 32`) fast paths, and AVX-512 bitonic networks (for `u64`/`i64` and `u32`/`i32`, exhaustively proved via the 0-1 principle across all 2³² inputs for `n = 32`).
  - **265 / 267 wins vs `Rust-std`** (`slice::sort_unstable`) and **267 / 267 wins vs `Rust-rdst`** (`rdst 0.20.14`) for `n >= 256` across `u64`/`u32`/`i32` (up to **3.3–4.6×** vs `std` and **2.0–8.9×** vs `rdst`; up to **15.8×** on structured patterns).
- **`StringSpan` ([`string_span.mojo`](Mojo/stdlib/std/collections/string/string_span.mojo)):** Inlined branchless `<= 16`-byte equality + outlined SIMD long equality, inlined short-string `is_ascii_digit()` scalar fast path, and AVX-512BW `VPSADBW` batch `count()`.
- **`Dict` & `AHasher` ([`dict.mojo`](Mojo/stdlib/std/collections/dict.mojo), [`_ahash.mojo`](Mojo/stdlib/std/hash/_ahash.mojo), [`hasher.mojo`](Mojo/stdlib/std/hash/hasher.mojo)):** Inlined `AHasher` hot path (with outlined `> 16`-byte loop), inlined `HasherBuilder.hash` and `Dict.find`, and lookup-before-resize in `Dict.setdefault`.

---

## Feature Matrix

| Area | Status on Windows x64 | Details |
| --- | --- | --- |
| **Compiler & Runtime** | Working | JIT (`mojo run`) and native `.exe` (`mojo build`) verified; signed 128-bit div/rem helpers included. |
| **Standard Library** | Working (232+ suites) | `windows/upstream.txt` tracks 232 passing upstream suites; `TestStdlib`, `TestExtended`, and `TestInt128` pass. |
| **Files, Paths & Links** | Working | Unicode paths, >4 GiB seeks, directories, NTFS junctions and symlinks verified in JIT and native `.exe`. |
| **Exceptions & Debugging** | Working | SEH/JIT unwinding (`TestJITUnwind`) and CodeView/PDB source breakpoints via `dbgeng.lib` (`TestDebug`). |
| **Python Interop** | Working | 86 CPython interop tests passing on x64 CPython 3.11 (JIT + native `.exe`). |
| **AMD HIP & NVIDIA CUDA** | Experimental | Unified `-WithAMDGPU` build runs `max.gpu.host.DeviceContext` (`TestMAXGPU`, `TestHIP`, `TestCUDA`, 12/12 `stdlib/test/gpu`) on `amd:gfx1036` and `nvidia:sm_120`. |
| **Packaging & CI** | Automated | GitHub Actions workflow builds, cross-CPU verifies, tests (`test_msi.ps1`), and publishes `.msi` + `.zip` + `.sha256`. |

Known Windows stdlib gaps: POSIX-only modules (`fcntl`, `fchdir`, `sys/mman`), `os/process.mojo` (`CreateProcessW`), `net/` (`Winsock2`), and `MojoLLDB` static linking. See [windows/README.md](windows/README.md) for details.

---

## Build from Source

Requires x64 PowerShell, Git, Visual Studio C++ Build Tools (tested with MSVC 14.44 + Windows SDK 10.0.26100.0), and stock Windows Bazel 9.0.0. Use a short checkout path (e.g. `D:\projects\mojo`).

```powershell
git clone --branch windows-native https://github.com/ZHEEZL/mojo.git
cd mojo

# Download & verify Bazel 9.0.0
New-Item -ItemType Directory -Force .win-tools | Out-Null
Invoke-WebRequest "https://releases.bazel.build/9.0.0/release/bazel-9.0.0-windows-x86_64.exe" -OutFile .win-tools/bazel.exe
if ((Get-FileHash .win-tools/bazel.exe).Hash -ne "463FAEE497DF2913854D80776784137CB47F42960B4EF4E4F85068C8DA4849A8") { throw "Checksum mismatch" }

# Build & stage optimized compiler (Intel + AMD portable x86-64)
./windows/build.ps1 Stage -Optimized -ReuseServer
./windows/out/opt/mojo.cmd --version
./windows/out/opt/mojo.cmd run Mojo/examples/hello.mojo
```

### Run Tests & Build Local MSI Installer

```powershell
# Core verification suites
./windows/build.ps1 TestCompiler -Optimized
./windows/build.ps1 TestStdlib -Optimized
./windows/build.ps1 TestExtended -Optimized -KeepGoing
./windows/build.ps1 TestJITUnwind -Optimized
./windows/build.ps1 TestPython -Optimized

# Package portable ZIP + WiX v5 per-user MSI and run end-to-end install test
dotnet tool install wix --version 5.0.2 --tool-path .win-tools/wix
python windows/package.py --optimized --msi 1.4.9
./windows/test_msi.ps1 `
  -Msi windows/out/mojo-windows-x64-1.4.9.msi `
  -ExpectedZip windows/out/mojo-windows-x64-opt.zip `
  -ExpectedCompiler windows/out/opt/out/native/mojo.exe
```

To include AMDGPU + NVPTX backends and `lld.exe`, install `ziglang==0.15.2` into `.win-tools` and pass `-WithAMDGPU` to `Stage` (see [windows/README.md](windows/README.md#amd-hip-and-nvidia-cuda-gpu-support)).

### Triggering a GitHub Release

- **By tag:** push any `vX.Y.Z` tag (e.g. `git tag -a v1.4.10 -m "Release 1.4.10" && git push origin v1.4.10`) to build, test, and publish the `.msi` and `.zip` release automatically.
- **Manual run:** trigger [**Windows x64 Release (MSI + ZIP)**](.github/workflows/windows-release.yml) via `workflow_dispatch` with custom version and optional `include_gpu` flag.

---

## Upstream Project

This fork is based on the [Modular Platform](https://github.com/modular/modular).
See the [Mojo documentation](https://mojolang.org/docs/) and [MAX documentation](https://max.modular.com/) for official upstream documentation.

## License

Mojo and its contributions are licensed under the Apache License v2.0 with LLVM Exceptions. See [Licenses/APACHE_LICENSE](Licenses/APACHE_LICENSE).

Portions of the MAX source code and its binary distribution are licensed under the [Licenses/MAX_LICENSE](Licenses/MAX_LICENSE), with the remainder of the source under the Apache License v2.0 with LLVM Exceptions. See [Licenses/APACHE_LICENSE](Licenses/APACHE_LICENSE).

### Third-Party Licenses

You are entirely responsible for checking and validating the licenses of third parties (for example, Hugging Face) for related software and libraries that are downloaded.
