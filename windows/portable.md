# Mojo for Windows x64

This is an independent community build from the Windows fork. Modular has
not endorsed it. The compiler version includes the source revision. See
`LICENSE` and `Licenses` for the applicable terms and third-party notices.

Extract the entire archive and open PowerShell in the extracted folder.
For an MSI installation, open **Mojo Windows Dev** from the Start menu.
Use the launcher to find the bundled standard library, `lld.exe` and runtime DLLs.
This experimental development build requires the x64 Visual C++ runtime.
For native builds install Visual Studio C++ Build Tools with the Windows SDK.

```powershell
.\mojo.cmd --version
.\mojo.cmd run hello.mojo
.\mojo.cmd build hello.mojo -o out\native\hello.exe
.\out\native\hello.exe
```

The last command runs the compiled program alongside its DLLs. To run it
elsewhere, copy the DLLs from `out\native` beside it. Keep the original
folder structure intact when moving the compiler. To call Python from Mojo,
set `$env:MOJO_PYTHON` to an installed x64 CPython executable.

## GPU support (AMD HIP and NVIDIA CUDA)

This optimized bundle includes a unified `mojo.exe` with CPU, AMDGPU and NVPTX
backends, `lld.exe` (for linking AMDGPU `.hsaco` code objects) and the MAX GPU
runtime libraries (`DeviceContext.dll`, `DeviceContext.if.lib`, `Runtime.dll`,
`Runtime.if.lib`, `Compilation.dll`, `Compilation.if.lib`).
To build programs that import `max.gpu`, pass `-I <repo>\max\mojo`, the target
accelerator (`--target-accelerator amd:gfx1036` or `--target-accelerator nvidia:sm_120`),
and `-Xlinker out\native\DeviceContext.if.lib -Xlinker out\native\Runtime.if.lib`.
The `max/mojo` sources, `ptxas.exe` / `nvptxcompiler` and GPU drivers are not
bundled. Note that GPU execution requires the corresponding vendor driver
(`amdhip64_6.dll` or `amdhip64_7.dll` for AMD, or `nvcuda.dll` + `nvml.dll` for NVIDIA).
You can also set `MODULAR_NVPTX_COMPILER_PATH` to an external `ptxas.exe` or
`MODULAR_NVPTX_LIBRARY_PATH` to an `NVPTX.dll` library.
