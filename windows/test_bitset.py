"""Run BitSet death tests in child executables on Windows, which lacks fork."""

import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Mojo/stdlib/test/collections/test_bitset.mojo"


def main(launcher: Path) -> None:
    # Keep the original closures and ordinary assertions. Replace only the
    # POSIX harness in a temporary copy. Check each trap before reporting
    # the parent suite, including its neighboring-bit assertion.
    source = SOURCE.read_text(encoding="utf-8")
    assertion = re.compile(
        r'    _assert_aborts\(\n        trigger,\n        contains="([^"]+)",\n    \)'
    )
    messages = []

    def child_branch(match: re.Match) -> str:
        messages.append(match[1])
        return (
            f'    if getenv("MOJO_BITSET_CHILD") == "{len(messages)}":\n'
            '        trigger()\n'
            '        raise Error("Expected the negative index to abort")'
        )

    source = assertion.sub(child_branch, source)
    if len(messages) != 4 or "_assert_aborts(" in source:
        raise RuntimeError("Review updated BitSet death test fixtures")
    source = "from std.os import getenv\n" + source
    env = os.environ.copy()
    env.pop("MOJO_BITSET_CHILD", None)
    env["PATH"] = str(launcher.parent / "out/native") + os.pathsep + env["PATH"]
    with tempfile.TemporaryDirectory(dir=ROOT / "windows/out") as work:
        fixture = Path(work) / "bitset_windows.mojo"
        fixture.write_text(source, encoding="utf-8")
        exe = fixture.with_suffix(".exe")
        subprocess.run(
            [launcher, "build", "-I", "Mojo/stdlib/test", fixture, "-o", exe],
            cwd=ROOT, check=True, env=env,
        )
        for i, message in enumerate(messages, 1):
            child = subprocess.run(
                [exe], env={**env, "MOJO_BITSET_CHILD": str(i)}, timeout=60,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            # llvm.trap lowers to UD2 (STATUS_ILLEGAL_INSTRUCTION) on x64.
            if child.returncode != 0xC000001D or message.encode() not in child.stdout:
                raise RuntimeError(f"Child {i}: {child.returncode:#x} {child.stdout[-800:]!r}")
        print("Verified four BitSet bounds traps and their diagnostics.", flush=True)
        subprocess.run([exe], check=True, env=env, timeout=60)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
