@echo off
setlocal DisableDelayedExpansion
cd /d "%~dp0.."
if not exist windows\out\perf mkdir windows\out\perf
if not defined BAZEL_VC for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "BAZEL_VC=%%i\VC"
call "%BAZEL_VC%\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
call windows\out\opt\mojo.cmd build --emit object -O3 --target-cpu znver4 windows\bench_strings.mojo -o windows\out\perf\mojo.obj || exit /b 1
cd windows\out\perf
set "PATH=%CD%\..\opt\out\native;%PATH%"
link /nologo /dll /noentry /out:mojo.dll /export:all_digits /export:count_lines mojo.obj ..\opt\out\native\CompilerRT.if.lib ucrt.lib vcruntime.lib kernel32.lib >link.log || (type link.log 1>&2 & exit /b 1)
cl /nologo /std:c++20 /EHsc /O2 /arch:AVX512 /Fe:bench.exe ..\..\bench_strings.cpp >compile.log 2>&1 || (type compile.log 1>&2 & exit /b 1)
bench.exe %*
exit /b %errorlevel%
