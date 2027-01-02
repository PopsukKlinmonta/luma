"""Compare complete single-core CLI workloads on Linux x86-64."""

import argparse
from bisect import bisect_left
from itertools import accumulate, islice, permutations
import json
from math import gcd
import os
from pathlib import Path
import platform
import random
import shutil
from statistics import median
import subprocess
import sys
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from profiles import paired_bootstrap


def build(args, folder, trial=0):
    commands = {
        "Luma": [args.luma, "build", "--release", "--single-core", "workloads.lm"],
        "Calx": [args.calx, "build", "--release", "--jobs", "1", "workloads.calx"],
    }
    if args.blood:
        commands["Blood"] = [args.blood, "build", "--release", "--opt", "3"]
    programs, metadata = {}, {}
    order = list(commands)
    offset = trial % len(order)
    for name in order[offset:] + order[:offset]:
        command = commands[name]
        src = folder / (name + "-source")
        src.mkdir()
        for source in (["workloads.blood", "package.blood"] if name == "Blood" else [command[-1]]):
            shutil.copyfile(HERE / source, src / source)
        exe = folder / name
        env = dict(os.environ, CALX_CACHE=str(folder / "calx-cache"),
                   XDG_CACHE_HOME=str(folder / (name + "-cache")), CALX_NO_UPDATE_CHECK="1")
        version_flag = {"Luma": "-vV", "Calx": "version", "Blood": "--version"}[name]
        version = subprocess.check_output([command[0], version_flag], cwd=src, env=env,
                                          text=True).splitlines()[0]
        record = dict(version=version, flags=command[1:])
        for phase in (["build", "rebuild"] if args.builds_only else ["build"]):
            start = perf_counter_ns()
            subprocess.run([*command, "-o", exe], cwd=src, env=env,
                           check=True, stdout=subprocess.DEVNULL)
            elapsed = perf_counter_ns() - start
            record[phase + "_ns"] = elapsed
            print(f"{name} {phase} {elapsed / 1e6:.3f} ms, {exe.stat().st_size:,} bytes",
                  flush=True)
        record["bytes"] = exe.stat().st_size
        programs[name] = exe
        metadata[name] = record
    return programs, metadata


def words(seed):
    while True:
        seed = (1664525 * seed + 1013904223) % (2 ** 32)
        yield seed


def numeric(seed):
    total = sum(gcd(*divmod(n, 65536)) for n in islice(words(seed), 500000))
    stream = words(seed)
    keys = list(accumulate(n // (2 ** 29) for n in islice(stream, 32768)))
    positions = sum(bisect_left(keys, n // 32768) for n in islice(stream, 250000))
    yield ["gcd", str(seed)], f"{total}\n"
    yield ["search", str(seed)], f"{positions}\n"


def logs(folder, seed):
    rng = random.Random(seed)
    names = [f"log{i:03}.csv" for i in range(128)]
    errors = size = 0
    for name in names:
        rows = [(rng.choice((200, 200, 204, 403, 503)), rng.randrange(10000, 100000))
                for _ in range(6000)]
        errors += sum(status >= 500 for status, _ in rows)
        size += sum(count for _, count in rows)
        (folder / name).write_bytes("".join(f"{s},{b}\n" for s, b in rows).encode())
    for mode in ("logs", "logs-fixed"):
        yield [mode, *names], f"{len(names) * 6000}\n{errors}\n{size}\n"


def timed_run(exe, args, expected):
    start = perf_counter_ns()
    output = subprocess.check_output([exe, *args], cwd=exe.parent, timeout=30)
    elapsed = perf_counter_ns() - start
    if output != expected.encode():
        raise RuntimeError(f"{exe.name} {args[0]} returned {output!r}, expected {expected!r}")
    return elapsed


def check_edges(folder, programs):
    (folder / "empty.csv").write_bytes(b"")
    (folder / "edge.csv").write_bytes(b"499,10000\n500,99999\n")
    for args, expected in [*numeric(0), *numeric(2**32 - 1),
                           (["logs", "empty.csv", "edge.csv"], "2\n1\n109999\n"),
                           (["logs-fixed", "empty.csv", "edge.csv"], "2\n1\n109999\n")]:
        for exe in programs.values():
            timed_run(exe, args, expected)


def compare(times, baseline):
    changes = [100 * (a / b - 1) for a, b in zip(times, baseline)]
    mid, lo, hi = paired_bootstrap(changes)
    return dict(median_pct=mid, interval95_pct=[lo, hi])


def measure(programs, args, expected, seed, rounds):
    print(f"{args[0]} seed {seed}, expected {expected.split()}", flush=True)
    for exe in programs.values():
        timed_run(exe, args, expected)
    samples = {name: [] for name in programs}
    orders = list(permutations(programs))
    rng = random.Random(seed)
    for i in range(rounds):
        if i % len(orders) == 0:
            rng.shuffle(orders)
        for name in orders[i % len(orders)]:
            samples[name].append(timed_run(programs[name], args, expected))

    medians = {name: median(times) / 1e6 for name, times in samples.items()}
    minima = {name: min(times) / 1e6 for name, times in samples.items()}
    pairs = {}
    for name, value in medians.items():
        print(f"  {name:5s} median {value:.3f} ms, min {minima[name]:.3f} ms")
        if name != "Luma":
            pairs[name] = compare(samples["Luma"], samples[name])
            lo, hi = pairs[name]["interval95_pct"]
            print(f"  Luma time vs {name} {pairs[name]['median_pct']:+.2f}% "
                  f"(paired 95% interval {lo:+.2f}% to {hi:+.2f}%)")
    return dict(workload=args[0], seed=seed, expected=expected, samples_ns=samples,
                median_ms=medians, min_ms=minima, luma_time_change=pairs)


def measure_builds(args):
    trials = []
    for trial in range(args.n):
        with tempfile.TemporaryDirectory(prefix="luma-build-") as tmp:
            programs, builds = build(args, Path(tmp).resolve(), trial)
            check_edges(Path(tmp), programs)
            trials.append(builds)
    for name in trials[0]:
        for phase in ("build", "rebuild"):
            ms = [row[name][phase + "_ns"] / 1e6 for row in trials]
            print(f"{name} {phase} median {median(ms):.3f} ms, min {min(ms):.3f} ms")
    return trials


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", default=HERE.parents[2] / "build" / "luma")
    parser.add_argument("--calx", default="calx")
    parser.add_argument("--blood", help="include Blood using this compiler")
    parser.add_argument("--cpu", type=int, default=None)
    parser.add_argument("-n", type=int, help="rounds (default 48 runtime or 5 build rounds)")
    parser.add_argument("--builds-only", action="store_true",
                        help="time fresh builds and unchanged rebuilds in new directories")
    parser.add_argument("--seed", action="append", type=int, help="repeatable, defaults to 173 and 5827")
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    if platform.system() != "Linux" or not hasattr(os, "sched_getaffinity") or not hasattr(os, "sched_setaffinity"):
        parser.error("calx comparison requires Linux with CPU affinity support")
    allowed = os.sched_getaffinity(0)
    if args.cpu is None:
        args.cpu = min(allowed)
    if args.n is None:
        args.n = 5 if args.builds_only else 48
    seeds = args.seed or [173, 5827]
    if args.cpu not in allowed:
        parser.error("choose an available logical CPU")
    if args.n < 1 or any(not 0 <= seed < 2**32 for seed in seeds):
        parser.error("use positive rounds and unsigned 32-bit seeds")
    for key in ["luma", "calx"] + (["blood"] if args.blood else []):
        tool = shutil.which(getattr(args, key))
        if not tool:
            parser.error(f"set --{key} to an executable compiler")
        setattr(args, key, Path(tool).resolve())
    os.sched_setaffinity(0, {args.cpu})
    print(f"{platform.platform()}, CPU {args.cpu}, {args.n} rounds")
    result = dict(platform=platform.platform(), cpu=args.cpu, rounds=args.n)
    if args.builds_only:
        result["trials"] = measure_builds(args)
    else:
        with tempfile.TemporaryDirectory(prefix="luma-compare-") as tmp:
            folder = Path(tmp).resolve()
            programs, result["builds"] = build(args, folder)
            check_edges(folder, programs)
            rows = []
            for seed in seeds:
                for command, expected in [*numeric(seed), *logs(folder, seed)]:
                    rows.append(measure(programs, command, expected, seed, args.n))
            result["results"] = rows
    if args.json:
        args.json.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
