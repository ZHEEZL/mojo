"""Compile AMDGPUMCTargetDesc.cpp with Zig Clang targeting MSVC ABI and STL.

MSVC cl.exe hits fatal error C1060 on AMDGPUGenInstrInfo.inc (36 MB, ~293k
lines) even with /Od and /Zc:inline- on a 16 GB host. Zig's bundled Clang
compiles the same translation unit cleanly at -O2 against MSVC's STL and CRT
headers when invoked with -nostdinc++ and matching /MD /EHsc defines, yielding
a standard x64 COFF object whose /FAILIFMISMATCH directives match cl.exe.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def find_vc_include(vc_dir: str | None) -> Path:
    if not vc_dir:
        vswhere = Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / (
            r"Microsoft Visual Studio\Installer\vswhere.exe"
        )
        if vswhere.is_file():
            out = subprocess.check_output(
                [
                    str(vswhere),
                    "-latest",
                    "-products",
                    "*",
                    "-requires",
                    "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
                    "-property",
                    "installationPath",
                ],
                text=True,
            ).strip()
            if out:
                vc_dir = str(Path(out) / "VC")
    if not vc_dir:
        raise RuntimeError("Cannot locate Visual Studio VC directory (set BAZEL_VC).")
    msvc_root = Path(vc_dir) / "Tools" / "MSVC"
    versions = sorted(p for p in msvc_root.iterdir() if (p / "include").is_dir())
    if not versions:
        raise RuntimeError(f"No MSVC include directory found under {msvc_root}")
    return versions[-1] / "include"


def find_sdk_include(sdk_version: str | None) -> Path:
    sdk_root = Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / (
        r"Windows Kits\10\Include"
    )
    if sdk_version and (sdk_root / sdk_version / "ucrt").is_dir():
        return sdk_root / sdk_version
    candidates = sorted(p for p in sdk_root.iterdir() if (p / "ucrt").is_dir())
    if not candidates:
        raise RuntimeError(f"No Windows SDK include directory found under {sdk_root}")
    return candidates[-1]


def quote_rsp(arg: str) -> str:
    if any(ch in arg for ch in (' ', '\t')):
        return '"' + arg + '"'
    return arg


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--zig", required=True)
    parser.add_argument("--source", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--params", required=True)
    parser.add_argument("--mode", default="opt")
    parser.add_argument("--vc", default=os.environ.get("BAZEL_VC"))
    parser.add_argument("--winsdk", default=os.environ.get("BAZEL_WINSDK_FULL_VERSION"))
    args = parser.parse_args()

    zig = Path(args.zig)
    if not zig.is_file():
        raise RuntimeError(f"Zig compiler not found: {zig}")

    msvc_inc = find_vc_include(args.vc)
    sdk_inc = find_sdk_include(args.winsdk)

    # Match MSVC 14.x /MD /EHsc /std:c++20 ABI and STL layout.
    # Toolset directory 14.44.xxxxx corresponds to compiler _MSC_VER 19.44.xxxxx.
    msvc_ver = msvc_inc.parent.name.split(".")
    if len(msvc_ver) >= 2 and msvc_ver[0].isdigit() and msvc_ver[1].isdigit():
        toolset_major = int(msvc_ver[0])
        cl_major = toolset_major + 5 if toolset_major == 14 else 19
        compat_ver = f"{cl_major}.{msvc_ver[1]}"
    else:
        compat_ver = "19.44"

    cmd: list[str] = [
        "-nostdinc++",
        "-target",
        "x86_64-windows-msvc",
        "-mcpu=x86_64",
        "-std=c++20",
        "-D_DLL",
        "-D_MT",
        "-D_HAS_EXCEPTIONS=1",
        "-fms-compatibility",
        "-fms-extensions",
        f"-fms-compatibility-version={compat_ver}",
        "-fexceptions",
        "-fcxx-exceptions",
        "-ffunction-sections",
        "-fdata-sections",
        "-Wno-everything",
    ]
    if args.mode == "opt":
        cmd.extend(["-O2", "-DNDEBUG", "-g0"])
    elif args.mode == "dbg":
        cmd.extend(["-O0", "-g"])
    else:
        cmd.extend(["-O0", "-g0"])

    for inc in (msvc_inc, sdk_inc / "ucrt", sdk_inc / "shared", sdk_inc / "um"):
        cmd.extend(["-isystem", inc.as_posix()])

    seen_defines: set[str] = set()
    seen_includes: set[str] = set()
    with open(args.params, encoding="utf-8") as fh:
        for raw in fh:
            line = raw.strip()
            if not line:
                continue
            if line.startswith("-D") or line.startswith("/D"):
                d = "-D" + line[2:]
                if d not in seen_defines:
                    seen_defines.add(d)
                    cmd.append(d)
            elif line.startswith("-I") or line.startswith("/I"):
                p = line[2:].replace("\\", "/")
                if p not in seen_includes:
                    seen_includes.add(p)
                    cmd.append("-I" + p)
            elif line.startswith("-isystem="):
                p = line[len("-isystem="):].replace("\\", "/")
                if p not in seen_includes:
                    seen_includes.add(p)
                    cmd.extend(["-isystem", p])

    # Ensure standard Windows/LLVM defines match MSVC cl.exe defaults.
    for d in (
        "-DNOMINMAX",
        "-D_CRT_SECURE_NO_DEPRECATE",
        "-D_CRT_SECURE_NO_WARNINGS",
        "-D_WIN32_WINNT=0x0601",
    ):
        if d not in seen_defines:
            seen_defines.add(d)
            cmd.append(d)

    cmd.extend(["-c", args.source.replace("\\", "/"), "-o", args.output.replace("\\", "/")])

    with tempfile.TemporaryDirectory(prefix="zig-amdgpu-") as tmp:
        rsp = Path(tmp) / "flags.rsp"
        rsp.write_text("\n".join(quote_rsp(a) for a in cmd) + "\n", encoding="utf-8")
        env = os.environ.copy()
        env["ZIG_GLOBAL_CACHE_DIR"] = str(Path(tmp) / "gcache")
        env["ZIG_LOCAL_CACHE_DIR"] = str(Path(tmp) / "lcache")
        proc = subprocess.run([str(zig), "c++", f"@{rsp}"], env=env)
        if proc.returncode != 0:
            return proc.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
