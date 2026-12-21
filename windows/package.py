"""Package the staged Windows toolchain and test the extracted archive."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile


WINDOWS = Path(__file__).resolve().parent
ROOT = WINDOWS.parent
OUT = WINDOWS / "out"
RUNTIME = (
    "mojo.exe", "std.mojoc", "CompilerRT.dll", "CompilerRT.if.lib",
    "LLVMSupport.dll", "Globals.dll", "RuntimeGlobals.dll", "Compilation.dll",
)


def verify(archive: Path, stage: Path, revision: str) -> None:
    record = json.loads((stage.parent / "stage.json").read_text(encoding="ascii"))
    if record["revision"] != revision or record["optimized"] != (stage != OUT / "native"):
        raise RuntimeError("Stage revision or configuration mismatch. Re-run Stage.")
    with tempfile.TemporaryDirectory(prefix="Mojo тест! ") as directory:
        with zipfile.ZipFile(archive) as package:
            package.extractall(directory)
        for name in RUNTIME:
            path = Path(directory) / "out/native" / name
            if file_digest(path) != record["files"][name].lower():
                raise RuntimeError(f"{name} changed after Stage. Re-run Stage.")
        env = os.environ.copy()
        env["PATH"] = os.pathsep.join(
            p for p in env["PATH"].split(os.pathsep)
            if Path(p) not in (OUT / "native", OUT / "opt/out/native", stage)
        )
        for command in (
            r"mojo.cmd --version",
            r"mojo.cmd run hello.mojo",
            r"mojo.cmd build hello.mojo -o out\native\hello.exe",
            r"out\native\hello.exe",
        ):
            print(command, flush=True)
            output = subprocess.check_output(
                [env["COMSPEC"], "/d", "/v:on", "/c", command],
                cwd=directory, env=env, text=True,
            ).strip()
            if command.endswith("--version"):
                if not output.startswith("Mojo ") or not output.endswith(f"({revision})"):
                    raise RuntimeError(f"Unexpected version: {output}")
            elif "build " not in command and output != "Hello, Mojo!":
                raise RuntimeError(f"Unexpected output: {output}")
            if output:
                print(output, flush=True)


def build_msi(archive: Path, version: str) -> None:
    wix = ROOT / ".win-tools/wix/wix.exe"
    target = OUT / f"mojo-windows-x64-{version}.msi"
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        candidate = Path(work) / target.name
        with zipfile.ZipFile(archive) as package:
            package.extractall(work)
        subprocess.run(
            [wix, "build", WINDOWS / "mojo.wxs", "-arch", "x64", "-pdbtype",
             "none", "-d", f"Version={version}", "-o", candidate],
            cwd=work, check=True,
        )
        candidate.replace(target)
    checksum(target)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--msi", metavar="VERSION", help="also build a per-user MSI")
    parser.add_argument("--optimized", action="store_true", help="package Stage -Optimized output")
    args = parser.parse_args()
    if args.msi is not None and not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.msi):
        parser.error("--msi requires a three-part numeric version")
    revision = subprocess.check_output(
        ["git", "describe", "--always", "--abbrev=12", "--dirty", "--exclude", "*"],
        cwd=ROOT, text=True,
    ).strip()
    if revision.endswith("-dirty"):
        print("Warning: local build contains uncommitted changes.")
    stage = (OUT / "opt/out" if args.optimized else OUT) / "native"
    archive = OUT / ("mojo-windows-x64-opt.zip" if args.optimized else "mojo-windows-x64.zip")
    with tempfile.TemporaryDirectory(dir=OUT) as work:
        candidate = Path(work) / archive.name
        with zipfile.ZipFile(candidate, "w", zipfile.ZIP_DEFLATED, compresslevel=3) as package:
            for name in RUNTIME:
                package.write(stage / name, f"out/native/{name}")
            package.write(WINDOWS / "mojo.cmd", "mojo.cmd")
            package.write(WINDOWS / "portable.md", "README.md")
            package.write(ROOT / "Mojo/examples/hello.mojo", "hello.mojo")
            package.write(ROOT / "LICENSE", "LICENSE")
            for name in ("APACHE_LICENSE", "MAX_LICENSE", "Third-Party-Notices"):
                package.write(ROOT / "Licenses" / name, f"Licenses/{name}")
        verify(candidate, stage, revision)
        candidate.replace(archive)
    checksum(archive)
    if args.msi:
        build_msi(archive, args.msi)


def file_digest(archive: Path) -> str:
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def checksum(archive: Path) -> None:
    digest = file_digest(archive)
    archive.with_name(archive.name + ".sha256").write_text(
        f"{digest}  {archive.name}\n", encoding="ascii"
    )
    print(archive, digest)


if __name__ == "__main__":
    main()
