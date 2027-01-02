#!/usr/bin/env python3
"""Time a complete small CSV log summary including startup and file I/O."""

import argparse
import os
from pathlib import Path
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent))
from profiles import c_compiler
EXT = ".exe" if os.name == "nt" else ""


def run(runs, luma):
    raw_cc = os.environ["CC"] if "CC" in os.environ else (shutil.which("cc") or shutil.which("gcc") or "cl")
    cc = c_compiler(raw_cc, "CC")
    is_msvc = Path(next((t for t in reversed(cc) if not t.startswith("-")), cc[0])).stem.lower() == "cl"
    with tempfile.TemporaryDirectory(prefix="luma_logs_") as tmp:
        out = Path(tmp)
        programs = {lang: out / (lang + EXT) for lang in ("Luma", "C", "Rust")}
        builds = [
            [luma, "build", "--release", "--single-core", ROOT / "logs.lm", "-o", programs["Luma"]],
            ([*cc, "/O2", ROOT / "logs.c", "/Fe:" + str(programs["C"])]
             if is_msvc else
             [*cc, "-O3", ROOT / "logs.c", "-o", programs["C"]]),
            ["rustc", "-O", ROOT / "logs.rs", "-o", programs["Rust"]],
        ]
        for cmd in builds:
            subprocess.run(cmd, check=True, cwd=tmp)
        rng = random.Random(42)
        for count in (750, 3000, 6000):
            rows = [(rng.choice([200, 200, 204, 403, 503]), rng.randrange(10000, 100000))
                    for _ in range(count)]
            data = "".join(f"{s},{b}\n" for s, b in rows).encode()
            (out / "requests.csv").write_bytes(data)
            expected = f"{count}\n{sum(s >= 500 for s, _ in rows)}\n{sum(b for _, b in rows)}\n"
            samples = {name: [] for name in programs}
            order = list(programs)
            for i in range(runs + 1):
                rng.shuffle(order)
                for name in order:
                    start = time.perf_counter_ns()
                    result = subprocess.check_output([programs[name]], cwd=tmp, timeout=15)
                    elapsed = (time.perf_counter_ns() - start) / 1e6
                    if result.decode().replace("\r\n", "\n") != expected:
                        raise RuntimeError(f"{name} returned {result!r}, expected {expected!r}")
                    if i:
                        samples[name].append(elapsed)
            print(f"{len(data)} bytes, startup + read + parse + output, {runs} runs")
            for name, ms in samples.items():
                print(f"{name:6} median {statistics.median(ms):.3f} ms  min {min(ms):.3f} ms  "
                      f"{programs[name].stat().st_size} B")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-n", type=int, default=40)
    parser.add_argument("--luma", type=Path, default=ROOT.parents[2] / "build" / ("luma" + EXT))
    args = parser.parse_args()
    if args.n < 1:
        parser.error("sample count must be positive")
    run(args.n, args.luma.resolve())
