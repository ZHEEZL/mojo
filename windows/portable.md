# Mojo for Windows x64

This is an independent community build from the Windows fork. Modular has
not endorsed it. The compiler version includes the source revision. See
`LICENSE` and `Licenses` for the applicable terms and third-party notices.

Extract the entire archive and open PowerShell in the extracted folder.
For an MSI installation, open **Mojo Windows Dev** from the Start menu.
Use the launcher to find the bundled standard library and runtime DLLs.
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
The package targets CPU programs. The separate NVPTX test compiler and
MAX GPU runtime are not included.
