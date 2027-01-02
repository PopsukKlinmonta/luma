#!/usr/bin/env python3
"""Check self-hosted os.exec exit codes, signal statuses, fork errors, and run propagation."""

import argparse
import os
from pathlib import Path
import platform
import resource
import subprocess
import sys
import tempfile


CHILD_SOURCE = """import * as os from "os";

function main() {
    println(os.exec("exit 0"));
    println(os.exec("exit 42"));
    println(os.exec("kill -9 $$"));
    println(os.exec("kill -SEGV $$"));
    println(os.exec("kill -TERM $$"));
    println(os.exec("kill -ABRT $$"));
}
"""

FORK_SOURCE = """import * as os from "os";

function main() {
    println(os.exec("exit 42"));
}
"""

STACK_OVERFLOW_SOURCE = """function down(n: i64): i64 {
    if (n < 0) { return 0; }
    return down(n + 1) + n;
}

function main() { println(down(1)); }
"""


def has_rosetta():
    if sys.platform != "darwin" or platform.machine() != "arm64":
        return False
    probe = subprocess.run(["arch", "-x86_64", "/usr/bin/true"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return probe.returncode == 0


def check_target(compiler, work, label, target_args, runner):
    child_src = work / "child.lm"
    child_src.write_text(CHILD_SOURCE)
    expected = ["0", "42", "137", "139", "143", "134"]

    for profile, flags in (("debug", []), ("release", ["--release"])):
        binary = work / f"child_{label}_{profile}"
        binary.unlink(missing_ok=True)
        subprocess.run([compiler, "build", *flags, *target_args, child_src, "-o", binary],
                       cwd=work, stdout=subprocess.DEVNULL, check=True, timeout=30)
        res = subprocess.run([*runner, binary], cwd=work,
                             stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
        assert res.returncode == 0 and not res.stderr, (label, profile, res)
        assert res.stdout.splitlines() == expected, (label, profile, res.stdout.splitlines(), expected)


def check_fork_failure(compiler, work, label, target_args, runner):
    if os.name != "posix" or os.geteuid() == 0:
        return
    fork_src = work / "fork_fail.lm"
    fork_src.write_text(FORK_SOURCE)
    binary = work / f"fork_fail_{label}"
    binary.unlink(missing_ok=True)
    subprocess.run([compiler, "build", *target_args, fork_src, "-o", binary],
                   cwd=work, stdout=subprocess.DEVNULL, check=True, timeout=30)

    def block_fork():
        _, hard = resource.getrlimit(resource.RLIMIT_NPROC)
        resource.setrlimit(resource.RLIMIT_NPROC, (0, hard))

    res = subprocess.run([*runner, binary], cwd=work, preexec_fn=block_fork,
                         stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    assert res.returncode == 0 and res.stdout.strip() == "-1", (label, res)


def check_run_signal(compiler, work):
    for sig, want in (("TERM", 143), ("9", 137)):
        run_dir = work / f"run_{sig}"
        run_dir.mkdir()
        src = run_dir / "sig.lm"
        src.write_text(
            'import * as os from "os";\n'
            f'function main() {{ os.exec("kill -{sig} $PPID"); }}\n'
        )
        res = subprocess.run([compiler, "run", src.name], cwd=run_dir,
                             stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
        assert res.returncode == want, (sig, want, res)
        assert not (run_dir / ".luma_tmp_run").exists(), (sig, "leftover .luma_tmp_run")

    if sys.platform == "linux":
        run_dir = work / "run_segv"
        run_dir.mkdir()
        src = run_dir / "deep.lm"
        src.write_text(STACK_OVERFLOW_SOURCE)
        res = subprocess.run([compiler, "run", src.name], cwd=run_dir,
                             stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
        assert res.returncode == 139, ("stack overflow", res)
        assert not (run_dir / ".luma_tmp_run").exists(), "leftover .luma_tmp_run"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--qemu", help="also run generated Linux ARM64 programs with qemu-aarch64")
    args = parser.parse_args()
    compiler = args.compiler.resolve()

    if os.name != "posix":
        print("Skipped POSIX os.exec signal test on non-POSIX host")
        return

    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        check_target(compiler, work, "native", [], [])
        check_fork_failure(compiler, work, "native", [], [])
        check_run_signal(compiler, work)
        checked = ["native"]

        if has_rosetta():
            check_target(compiler, work, "macos_x64", ["--target", "macos-x86_64"], ["arch", "-x86_64"])
            check_fork_failure(compiler, work, "macos_x64", ["--target", "macos-x86_64"], ["arch", "-x86_64"])
            checked.append("macos-x86_64")

        if args.qemu:
            check_target(compiler, work, "linux_arm64", ["--target", "linux-arm64"], [args.qemu])
            checked.append("linux-arm64")

    print(f"Checked self-hosted os.exec signal statuses, fork errors, and run propagation ({', '.join(checked)})")


if __name__ == "__main__":
    main()
