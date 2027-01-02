"""Measure nested loops, Euclid's algorithm and both orders of ASCII bounds."""
import argparse
import json
import math
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from batch import EXE, LUMA, timed_run
from profiles import compare, compile_binary, profile, profiles


def inputs(folder, seed):
    rng = random.Random(seed)
    text = b"@AZ[az09" + bytes(rng.randrange(32, 127) for _ in range(32761))
    (folder / "input").write_bytes(text)
    # Reference values are computed independently of all timed binaries.
    value = seed
    for c in text.lower() * 32:
        value = (value * 31 + c) % (1 << 24)
    return {
        "nested": sum(((i ^ j) * (i + seed) + j) % 65536
                      for i in range(1024) for j in range(1024)),
        "math": sum(math.gcd(i + seed, 3 * i + 7) for i in range(1, 100001)),
        "forward": value,
        "reverse": value,
    }


def train(exe, seed):
    other = seed ^ 32768
    for case, result in inputs(exe.parent, other).items():
        timed_run(exe.parent, [exe, case, str(other)], result)
    return other


def run(args, folder):
    tools, builds = {}, {}
    for ext, label, cmd in profiles(args):
        source = HERE / ("loops." + ext)
        exe = folder / (label + EXE)
        if cmd[0] not in tools:
            version = subprocess.check_output([cmd[0], "--version"], text=True)
            tools[cmd[0]] = version.splitlines()[0]
        compile_binary(cmd, source, exe)
        builds[exe] = dict(flags=cmd, language=ext, bytes=exe.stat().st_size)
        if args.pgo and label.endswith("_lto"):
            pgo = folder / (label + "_pgo" + EXE)
            row = profile(cmd, source, pgo, ext, tools[cmd[0]], lambda path: train(path, args.seed))
            row.pop("samples_ms")
            builds[pgo] = dict(row, language=ext)

    result = dict(platform=platform.platform(), tools=tools, seed=args.seed, cases={},
                  builds={exe.stem: meta for exe, meta in builds.items()})
    if hasattr(os, "sched_getaffinity"):
        result["cpus"] = sorted(os.sched_getaffinity(0))
    print(tools)
    order = list(builds)
    rng = random.Random(802)
    for case, expected in inputs(folder, args.seed).items():
        print(case, expected, flush=True)
        rows = {exe: dict(language=builds[exe]["language"], samples_ms=[]) for exe in order}
        for i in range(args.n + 1):
            rng.shuffle(order)
            for exe in order:
                ns = timed_run(folder, [exe, case, str(args.seed)], expected)
                if i:
                    rows[exe]["samples_ms"].append(ns / 1e6)
        for exe in builds:
            print(f"  {exe.stem:16} {statistics.median(rows[exe]['samples_ms']):.4f} ms")
        result["cases"][case] = dict(expected=expected, paired=compare(rows) if args.n >= 5 else [],
                                     samples_ms={x.stem: r["samples_ms"] for x, r in rows.items()})
    if args.json:
        args.json.write_text(json.dumps(result, indent=2) + "\n", encoding="utf8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=LUMA)
    parser.add_argument("--seed", type=int, default=173)
    parser.add_argument("-n", type=int, default=40)
    parser.add_argument("--clang", help="also build C with this Clang executable")
    parser.add_argument("--tuned", action="store_true")
    parser.add_argument("--pgo", action="store_true")
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if not 0 <= args.seed <= 65535 or args.n < 1:
        parser.error("use a 16-bit unsigned seed and a positive number of rounds")
    args.tuned |= args.pgo
    with tempfile.TemporaryDirectory() as directory:
        run(args, Path(directory).resolve())
