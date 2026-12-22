@echo off
setlocal DisableDelayedExpansion
set "stage=%~dp0out\native"
if not exist "%stage%\std.mojoc" (
    echo Run windows\build.ps1 Stage first. 1>&2
    exit /b 1
)
if /i "%~1"=="build" (
    call :setupVC
    if errorlevel 1 exit /b 1
)
set "PATH=%stage%;%PATH%"
set "MODULAR_MOJO_MAX_IMPORT_PATH=%stage%"
set "MODULAR_MOJO_MAX_COMPILERRT_PATH=%stage%\CompilerRT.dll"
if exist "%stage%\lld.exe" set "MODULAR_MOJO_MAX_LLD_PATH=%stage%\lld.exe"
set "MODULAR_CRASH_REPORTING_ENABLED=0"
set "MODULAR_TELEMETRY_ENABLED=0"
"%stage%\mojo.exe" %*
exit /b %errorlevel%

:setupVC
if /i "%VSCMD_ARG_TGT_ARCH%"=="x64" exit /b 0
if defined BAZEL_VC goto initVC
for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "BAZEL_VC=%%i\VC"
:initVC
if not exist "%BAZEL_VC%\Auxiliary\Build\vcvars64.bat" (
    echo Install Visual Studio x64 C++ Build Tools or set BAZEL_VC. 1>&2
    exit /b 1
)
call "%BAZEL_VC%\Auxiliary\Build\vcvars64.bat" >nul
exit /b %errorlevel%
