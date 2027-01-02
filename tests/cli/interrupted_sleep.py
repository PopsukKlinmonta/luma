"""Verify Linux sleeps resume with the remaining interval after EINTR."""

from pathlib import Path
import platform
import re
import struct
import subprocess
import sys
import tempfile


def check(compiler, work, module, call):
    source = work / "sleep.lm"
    source.write_text(f'import * as {module} from "{module}";\n'
                      f'function main() {{ {module}.{call}; }}\n')
    # Model a signal after 90 ms. Check the syscall arguments directly so
    # scheduling delays cannot make a short sleep pass.
    remaining = struct.pack("<qq", 0, 10_000_000).hex()
    interrupt = f"inject=nanosleep:error=EINTR:when=1:poke_exit=@arg2={remaining}"
    target = "linux-arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x86_64"
    exe = work / target
    subprocess.run([compiler, "build", "--target", target, "--release", source, "-o", exe],
                   check=True, timeout=30)
    trace = subprocess.run(["strace", "-e", "trace=nanosleep", "-e", interrupt, exe],
                           capture_output=True, text=True, check=True, timeout=10).stderr
    intervals = [int(ns) for ns in re.findall(r"nanosleep\(\{tv_sec=0, tv_nsec=(\d+)\}", trace)]
    if intervals != [100_000_000, 10_000_000]:
        raise AssertionError((target, call, trace))
    print("PASS", target, call, "resumed the remaining 10 ms")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        for module, call in (("os", "sleepMs(100)"), ("time", "sleepUs(100000)")):
            check(Path(sys.argv[1]).resolve(), Path(tmp), module, call)
