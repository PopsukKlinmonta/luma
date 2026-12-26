#!/usr/bin/env python3
"""Portable compile latency and file sizes for the full desktop compiler."""

import argparse
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--luma", required=True, type=Path)
compiler = parser.parse_args().luma.resolve()
examples = Path(__file__).resolve().parents[1] / "examples"

with tempfile.TemporaryDirectory(prefix="luma_size_") as tmp:
    print(f"Compiler size {compiler.stat().st_size} B")
    for source, flags in (("scripts/hello.lm", []), ("scripts/fib.lm", []),
                          ("mbr_boot/src/main.lm", ["--target", "mbr"])):
        exe = Path(tmp) / ("boot.bin" if flags else "sample.exe")
        times = []
        for i in range(51 if source.endswith("fib.lm") else 1):
            start = time.perf_counter_ns()
            subprocess.run([compiler, "build", *flags, examples / source, "-o", exe],
                           check=True, stdout=subprocess.DEVNULL, timeout=30)
            if i:
                times.append((time.perf_counter_ns() - start) / 1e6)
        if flags and exe.stat().st_size != 512:
            raise SystemExit("MBR size must be 512 bytes")
        print(f"{source} {exe.stat().st_size} B")
        if times:
            print(f"50 builds, median {statistics.median(times):.3f} ms, min {min(times):.3f} ms")
