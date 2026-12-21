//===----------------------------------------------------------------------===//
// Copyright (c) 2026, Modular Inc. All rights reserved.
//
// Licensed under the Apache License v2.0 with LLVM Exceptions:
// https://llvm.org/LICENSE.txt
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

#include "Support/Process.h"
#include "Support/SymbolExport.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/Program.h"
#include <array>
#include <cctype>
#include <cstdio>
#include <memory>
#include <optional>
#include <string>

#ifdef _WIN32
#include "llvm/ADT/SmallString.h"
#include "llvm/Support/ConvertUTF.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/FileUtilities.h"
#include "llvm/Support/MemoryBuffer.h"
#include <cstdlib>
#endif

using namespace M;

using llvm::sys::findProgramByName;
using llvm::sys::fs::is_regular_file;

#ifndef _WIN32
// Works across ubuntu 20.04, 22.04, macos, pyenv, conda, venv, virtual
const char *FIND_LIBPYTHON = R"PROG(
import os
import sys
from pathlib import Path
from sysconfig import get_config_var
ext = "dll" if os.name == "nt" else "dylib" if sys.platform == "darwin" else "so"
pyver = get_config_var("py_version_short")
abiflags = get_config_var("ABIFLAGS") or ""
binary = f"libpython{pyver}{abiflags}.{ext}"
for libpython in [Path(get_config_var(p)) / binary for p in ["LIBPL", "LIBDIR"]]:
    if libpython.exists():
        print(libpython.resolve())
        exit(0)
exit(1)
)PROG";
#endif

//===----------------------------------------------------------------------===//
// KGEN_CompilerRT_Python_SetPythonPath
//===----------------------------------------------------------------------===//

// TODO: add a subprocess module to Mojo so this can all be done natively
// Returns path to a libpython of the same version as `pythonBin`
static std::optional<std::string> findLibPython(const std::string &pythonBin) {
#ifdef _WIN32
  // Ask CPython which DLL it loaded, including in a virtual environment.
  // Pass argv directly so neither cmd.exe nor its quoting rules are involved.
  constexpr auto script =
      "import _winapi,sys;"
      "sys.stdout.buffer.write(_winapi.GetModuleFileName(sys.dllhandle)"
      ".encode('utf-8'))";
  llvm::SmallString<128> path;
  if (llvm::sys::fs::createTemporaryFile("mojo-python", "txt", path))
    return std::nullopt;
  llvm::FileRemover cleanup(path);
  if (llvm::sys::ExecuteAndWait(pythonBin, {pythonBin, "-c", script},
                                std::nullopt, {std::nullopt, path.str(),
                                               std::nullopt}) != 0)
    return std::nullopt;
  auto output = llvm::MemoryBuffer::getFile(path);
  if (!output || !(*output)->getBufferSize())
    return std::nullopt;
  return (*output)->getBuffer().str();
#else
  std::string cmd = pythonBin + " -c '" + FIND_LIBPYTHON + "'";
  std::array<char, 128> buffer;
  std::string result;
  std::unique_ptr<FILE, decltype(&pclose)> pipe(popen(cmd.c_str(), "r"),
                                                pclose);
  if (!pipe) {
    return std::nullopt;
  }
  while (fgets(buffer.data(), buffer.size(), pipe.get()) != nullptr) {
    result += buffer.data();
  }
  std::erase_if(result, ::isspace);
  return result;
#endif
}

COMPILERRT_EXPORT COMPILERRT_VISIBILITY_EXPORT const char *
KGEN_CompilerRT_Python_SetPythonPath() {
  auto pythonBin = llvm::sys::Process::GetEnv("MOJO_PYTHON").value_or("");
  if (!pythonBin.empty() && !is_regular_file(pythonBin))
    return "`MOJO_PYTHON` is not set to a file path.";

  // If MOJO_PYTHON is unset, look for an interpreter on PATH.
  if (pythonBin.empty()) {
#ifdef _WIN32
    // python3.exe can be a Windows Store alias even with CPython installed.
    auto pythonBinErr = findProgramByName("python");
    if (!pythonBinErr)
      pythonBinErr = findProgramByName("python3");
#else
    auto pythonBinErr = findProgramByName("python3");
    if (!pythonBinErr)
      pythonBinErr = findProgramByName("python");
#endif
    if (pythonBinErr)
      pythonBin = *pythonBinErr;
  }

  // `PYTHONEXECUTABLE` enables multiprocessing, and adding virtual environment
  // site-modules. Not strictly required in an environment with no executable.
  if (!pythonBin.empty()) {
#ifdef _WIN32
    // CPython reads the UCRT environment during Py_Initialize. Updating
    // only the Win32 environment leaves its cached executable path stale.
    std::wstring wideBin;
    if (!llvm::ConvertUTF8toWide(pythonBin, wideBin) ||
        _wputenv_s(L"PYTHONEXECUTABLE", wideBin.c_str()) != 0)
      return "cannot set `PYTHONEXECUTABLE`";
#else
    if (failed(setProcessEnv("PYTHONEXECUTABLE", pythonBin)))
      return "cannot set `PYTHONEXECUTABLE`";
#endif
  }

  // If `MOJO_PYTHON_LIBRARY` is not set, run a Python script to find it.
  auto libpython = llvm::sys::Process::GetEnv("MOJO_PYTHON_LIBRARY");
  if (!libpython && !pythonBin.empty())
    libpython = findLibPython(pythonBin);

  // Intentionally setting MOJO_PYTHON_LIBRARY to "" should result in
  // `dlopen(nullptr, ..)`, to look for CPython symbols in the current process.
  // That behavior is important on platforms (Linux), where the Python `python`
  // executable statically links the CPython implementation but can't be
  // `dlopen()`'d directly because it is a PIE executable.
  if (!libpython || (*libpython != "" && !is_regular_file(*libpython)))
    return "found no suitable Python library to link to";

  if (failed(setProcessEnv("MOJO_PYTHON_LIBRARY", *libpython)))
    return "cannot set `MOJO_PYTHON_LIBRARY`";

  return "";
}
