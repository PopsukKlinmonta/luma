#!/usr/bin/env python3
"""Benchmark programs report the error code when they cannot read their input file.

Build logs.lm, loops.lm and processing.lm from bench/compare in debug and release, and run each one
in an empty folder. Each program must stop with exit code 101 and name error 2 (no such file).

Usage: bench_file_errors.py COMPILER
"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CASES = (
    ("logs/logs.lm", [], "cannot read requests.csv, error 2"),
    ("loops/loops.lm", ["nested", "1"], "cannot read input, error 2"),
    ("processing/processing.lm", ["append", "1", "1", "1"], "cannot read input, error 2"),
)


def main():
    luma = str(Path(sys.argv[1]).resolve())
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        empty = Path(tmp) / "empty"
        empty.mkdir()
        for profile in ([], ["--release"]):
            for source, args, expected in CASES:
                name = " ".join([source, *profile])
                exe = Path(tmp) / Path(source).stem
                build = subprocess.run([luma, "build", *profile, str(ROOT / "bench/compare" / source), "-o", str(exe)],
                                       capture_output=True, text=True)
                if build.returncode != 0:
                    print(f"{name}: build failed\n{build.stdout}{build.stderr}")
                    failures += 1
                    continue
                run = subprocess.run([str(exe), *args], cwd=empty, stdin=subprocess.DEVNULL,
                                     capture_output=True, text=True, timeout=60)
                if run.returncode != 101 or not re.search(re.escape(expected) + r"(?!\d)", run.stderr):
                    print(f"{name}: exit {run.returncode}, stderr {run.stderr.strip()!r}, expected {expected!r}")
                    failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
