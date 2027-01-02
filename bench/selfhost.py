#!/usr/bin/env python3
"""Compare Luma compiler generations on the same sources (Linux x86-64)."""
import argparse
import hashlib
import json
from pathlib import Path
import random
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
COMPARE_DIR = str(ROOT / "bench/compare")
if COMPARE_DIR not in sys.path:
    sys.path.insert(0, COMPARE_DIR)
from run_all import EXPECTED_MATH_OUTPUT, EXPECTED_SORT_OUTPUT

SRC = ROOT / "compiler_selfhost/src"
MATH = ROOT / "bench/compare/math/math.lm"
SORT = ROOT / "bench/compare/sort/sort.lm"
MATH_OUTPUT = (EXPECTED_MATH_OUTPUT + "\n").encode()
SORT_OUTPUT = (EXPECTED_SORT_OUTPUT + "\n").encode()


def compare(compilers, work, rounds, include_sort=False):
    jobs = {}
    results = {}
    for label, compiler in compilers.items():
        build = [compiler, "build", "--release", "--single-core"]
        binary = work / f"{label}-math"
        subprocess.run([*build, MATH, "-o", binary], check=True, stdout=subprocess.DEVNULL, timeout=30)
        math = subprocess.check_output([binary], timeout=10)
        if math != MATH_OUTPUT:
            raise SystemExit(f"Wrong math output from {compiler}")
        image = work / f"{label}-compiler"
        rebuild = [*build, "main.lm", "-o", image]
        subprocess.run(rebuild, cwd=SRC, check=True, stdout=subprocess.DEVNULL, timeout=30)
        jobs[label, "check"] = ([compiler, "check", "main.lm"], None, None)
        jobs[label, "build"] = (rebuild, image, image.read_bytes())
        jobs[label, "math"] = ([binary], None, MATH_OUTPUT)
        sizes = f"{image.stat().st_size} byte compiler, {binary.stat().st_size} byte math program"
        if include_sort:
            sort = work / f"{label}-sort"
            subprocess.run([*build, SORT, "-o", sort], check=True, stdout=subprocess.DEVNULL, timeout=30)
            if subprocess.check_output([sort], timeout=10) != SORT_OUTPUT:
                raise SystemExit(f"Wrong sort output from {compiler}")
            jobs[label, "sort"] = ([sort], None, SORT_OUTPUT)
            sizes += f", {sort.stat().st_size} byte sort program"
        print(label, sizes)
        results[label] = {
            "compiler_sha256": hashlib.sha256(compiler.read_bytes()).hexdigest(),
            "version": subprocess.check_output([compiler, "-V"], text=True, timeout=10).strip(),
            "output_bytes": {"build": image.stat().st_size, "math": binary.stat().st_size},
        }
        if include_sort:
            results[label]["output_bytes"]["sort"] = sort.stat().st_size

    rng = random.Random(2027)
    samples = {key: [] for key in jobs}
    for i in range(rounds + 2):
        for key in rng.sample(list(jobs), len(jobs)):
            cmd, image, expected = jobs[key]
            if image:
                image.unlink()
            start = time.perf_counter_ns()
            out = subprocess.check_output(cmd, cwd=SRC)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            if expected is not None and (image.read_bytes() if image else out) != expected:
                raise SystemExit(f"Output changed for {key}")
            if i >= 2:
                samples[key].append(elapsed)
    print(f"Median milliseconds over {rounds} interleaved runs after two warmups")
    tasks = ["check", "build", "math"]
    if include_sort:
        tasks.append("sort")
    for label in compilers:
        print(label, *(f"{task} {statistics.median(samples[label, task]):.2f}" for task in tasks))
        results[label]["runs_ms"] = {task: samples[label, task] for task in tasks}
    print("Minimum milliseconds")
    for label in compilers:
        print(label, *(f"{task} {min(samples[label, task]):.2f}" for task in tasks))
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path, help="also time a previous self-built compiler")
    parser.add_argument("--rounds", type=int, default=20)
    parser.add_argument("--sort", action="store_true", help="also verify and time the sorting benchmark")
    parser.add_argument("--output", type=Path, help="write verified raw timings and compiler details as JSON")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("rounds must be positive")
    compilers = {"full": ROOT / "build/luma", "self": ROOT / "build/luma-selfhost"}
    if args.previous:
        compilers["previous"] = args.previous.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        results = compare(compilers, Path(tmp), args.rounds, args.sort)
    if args.output:
        report = {
            "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            "warmups": 2,
            "rounds": args.rounds,
            "build_flags": ["--release", "--single-core"],
            "results": results,
        }
        args.output.write_text(json.dumps(report, indent=2) + "\n")
