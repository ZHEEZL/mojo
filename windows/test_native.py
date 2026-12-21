"""Check the staged MSVC runtime in a fresh Windows process."""

import ctypes
import os
import struct
import sys
import tempfile
import venv
from pathlib import Path


def check_python(compiler: ctypes.CDLL) -> None:
    import _winapi

    discover = compiler.KGEN_CompilerRT_Python_SetPythonPath
    discover.argtypes = []
    discover.restype = ctypes.c_char_p
    with tempfile.TemporaryDirectory(prefix="Mojo тест Δ ") as directory:
        venv.EnvBuilder(with_pip=False).create(directory)
        os.environ["MOJO_PYTHON"] = str(Path(directory) / "Scripts" / "python.exe")
        os.environ.pop("MOJO_PYTHON_LIBRARY", None)
        error = discover()
        if error != b"":
            raise RuntimeError(error)
        # Native environment changes aren't reflected in os.environ.
        path = ctypes.create_unicode_buffer(32768)
        length = ctypes.windll.kernel32.GetEnvironmentVariableW(
            "PYTHONEXECUTABLE", path, len(path)
        )
        if not 0 < length < len(path) or path.value != os.environ["MOJO_PYTHON"]:
            raise RuntimeError(f"Incorrect interpreter path: {path.value}")
        length = ctypes.windll.kernel32.GetEnvironmentVariableW(
            "MOJO_PYTHON_LIBRARY", path, len(path)
        )
        if not 0 < length < len(path) or not os.path.samefile(
            path.value, _winapi.GetModuleFileName(sys.dllhandle)
        ):
            raise RuntimeError(f"Incorrect CPython DLL path: {path.value}")


def check_half(compiler: ctypes.CDLL) -> None:
    convert = compiler.__truncdfhf2
    convert.argtypes = [ctypes.c_double]
    convert.restype = ctypes.c_float
    # One value just above a tie would round down via an intermediate float.
    for value in (0.0, -0.0, 2**-24, 1 + 2**-11, 1 + 2**-11 + 2**-40,
                  -0.12345679, 65504.0, float("inf"), float("-inf")):
        bits = struct.pack("<f", convert(value))[:2]
        if bits != struct.pack("<e", value):
            raise RuntimeError(f"Incorrect binary16 conversion for {value}")


def main() -> None:
    stage = Path(__file__).resolve().parent / "out" / "native"
    if len(sys.argv) > 1:
        stage = Path(sys.argv[1]).resolve()
    # Restrict dependency lookup to the staged DLLs and Windows system DLLs.
    flags = 0x100 | 0x800  # LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | SYSTEM32
    runtime = ctypes.CDLL(str(stage / "RuntimeGlobals.dll"), winmode=flags)
    support = ctypes.CDLL(str(stage / "Globals.dll"), winmode=flags)

    # MSVC x64 names of the two context accessors. Neither should have
    # created a device or a MAX context merely by loading the libraries.
    for lib, symbol in (
        (runtime, "?getGlobalCPUDevicePointer@AsyncRT@M@@YAPEAVCPUDevice@12@XZ"),
        (support, "?getCurrentMaxContextPointerOrNull@M@@YAPEAVContext@1@XZ"),
    ):
        getter = getattr(lib, symbol)
        getter.argtypes = []
        getter.restype = ctypes.c_void_p
        if getter() is not None:
            raise RuntimeError(f"Unexpected initial state from {symbol}")
    ctypes.CDLL(str(stage / "Compilation.dll"), winmode=flags)
    compiler = ctypes.CDLL(str(stage / "CompilerRT.dll"), winmode=flags)
    alloc = compiler.KGEN_CompilerRT_AlignedAlloc
    alloc.argtypes = [ctypes.c_ssize_t, ctypes.c_ssize_t]
    alloc.restype = ctypes.c_void_p
    release = compiler.KGEN_CompilerRT_AlignedFree
    release.argtypes = [ctypes.c_void_p]
    release.restype = None
    ptr = alloc(64, 513)
    try:
        if not ptr or ptr % 64:
            raise RuntimeError("CompilerRT failed to allocate aligned memory")
        ctypes.memset(ptr, 17, 513)
    finally:
        release(ptr)
    check_half(compiler)
    check_python(compiler)
    print("Passed MSVC DLL, global state, allocation, binary16 and CPython checks.")


if __name__ == "__main__":
    main()
