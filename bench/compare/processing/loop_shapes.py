"""Compare trial division and decimal loop spellings with two compilers."""

import argparse
from contextlib import chdir
import json
import os
from pathlib import Path
import platform
import random
from statistics import median
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent), str(HERE.parents[1] / "race")]
import batch
import build
import kernels


CASES = (
    (kernels.primes, "(d * d) <= x", "x >= (d * d)"),
    (kernels.numbers, "((value * 10) + c) - 48", "(value * 10) + (c - 48)"),
)


def compare(fn, old, new, compilers, rounds):
    count = build.WARM + build.SAMPLES
    source = build.HEADER["lm"] + build.Emit("lm").function(fn) + f"""
function main() {{
    println("ready");
    assert((fs.readLine() ?? "") == "go");
    let total = 0;
    for (const i of 1..{count + 1}) {{
        total += {fn.__name__}(i + os.argc() - 1);
    }}
    println(total);
}}
"""
    if source.count(old) != 1:
        raise ValueError(f"expected one occurrence of {old!r} in {fn.__name__}")
    expected = sum(fn(i) for i in range(1, count + 1))
    samples = {}
    for spelling, code in (("original", source), ("variant", source.replace(old, new))):
        Path("case.lm").write_text(code)
        for name, compiler in compilers.items():
            binary = name + "-" + spelling
            subprocess.run([compiler, "build", "--release", "--single-core", "case.lm", "-o", binary],
                           stdout=subprocess.DEVNULL, check=True)
            samples[binary] = []

    order = list(samples)
    rng = random.Random(171)
    for n in range(rounds + 1):
        if n % len(order) == 1:
            rng.shuffle(order)
        for binary in order:
            elapsed = batch.timed_run(Path.cwd(), [Path.cwd() / binary], expected)
            if n:
                samples[binary].append(elapsed / count / 1e6)
        order = order[1:] + order[:1]
    print(fn.__name__, " ".join(f"{k}: {median(v):.4f} ms" for k, v in samples.items()), flush=True)
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--luma", type=Path, default=Path(build.LUMA))
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--rounds", type=int, default=24)
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if args.rounds <= 0:
        parser.error("--rounds must be positive")
    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    compilers = {"before": args.baseline.resolve(), "after": args.luma.resolve()}
    versions = {
        name: subprocess.check_output([compiler, "-V"], text=True).strip()
        for name, compiler in compilers.items()
    }
    print(f"before: {versions['before']}\nafter:  {versions['after']}", flush=True)
    with tempfile.TemporaryDirectory() as tmp, chdir(tmp):
        kernels.inputs()
        results = {fn.__name__: compare(fn, old, new, compilers, args.rounds)
                   for fn, old, new in CASES}
    if args.json:
        payload = {
            "platform": platform.platform(),
            "before": versions["before"],
            "after": versions["after"],
            "cpu": args.cpu,
            "ms_per_call": results,
        }
        args.json.write_text(json.dumps(payload, indent=2) + "\n")


if __name__ == "__main__":
    main()
