"""Run the same checked radix program with two Luma compilers."""
import argparse
import csv
from pathlib import Path
import random
import statistics
import subprocess
import tempfile
import time

import radix


def measure(folder, before, after, seed, rounds):
    _, source, _ = radix.sources(folder, "lm", seed)
    expected = radix.expected(seed)
    binaries = [folder / "before", folder / "after"]
    for compiler, binary in zip((before, after), binaries):
        subprocess.run([compiler, "build", "--release", "--single-core", source, "-o", binary],
                       check=True, stdout=subprocess.DEVNULL, timeout=30)

    samples = [[], []]
    rng = random.Random(seed)
    for iteration in range(rounds + 4):
        for index in rng.sample([0, 1], 2):
            start = time.perf_counter_ns()
            output = subprocess.check_output([binaries[index]], timeout=5)
            elapsed = (time.perf_counter_ns() - start) / 1e6
            if output != expected:
                raise RuntimeError(f"wrong output from {binaries[index].name} for seed {seed}")
            if iteration >= 4:
                samples[index].append(elapsed)

    changes = [100 * (new / old - 1) for old, new in zip(*samples)]
    median = statistics.median
    bootstrap = sorted(median(rng.choices(changes, k=rounds)) for _ in range(4000))
    print(f"{seed}  {median(samples[0]):.3f} -> {median(samples[1]):.3f} ms  "
          f"{median(changes):+.2f}%  95% interval "
          f"[{bootstrap[100]:+.2f}%, {bootstrap[3899]:+.2f}%]")
    return [(seed, i, a, b) for i, (a, b) in enumerate(zip(*samples), start=1)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--csv", type=Path)
    parser.add_argument("--rounds", type=int, default=80)
    args = parser.parse_args()
    if args.rounds < 5:
        parser.error("use at least five paired rounds")
    before = args.before.resolve()
    after = args.after.resolve()
    before_version = subprocess.check_output([before, "-V"], text=True).strip()
    after_version = subprocess.check_output([after, "-V"], text=True).strip()
    print(f"before: {before_version}\nafter:  {after_version}", flush=True)
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for seed in (123456789, 422462129, 42, 0, 2147483647):
            for row in measure(Path(tmp), before, after, seed, args.rounds):
                rows.append((*row, before_version, after_version))
    if args.csv:
        with args.csv.open("w", newline="") as file:
            writer = csv.writer(file, lineterminator="\n")
            writer.writerow(("seed", "round", "before_ms", "after_ms", "before", "after"))
            writer.writerows(rows)


if __name__ == "__main__":
    main()
