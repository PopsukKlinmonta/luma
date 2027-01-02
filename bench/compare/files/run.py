#!/usr/bin/env python3
"""Compare warm file operations in release builds, excluding startup and setup."""

import argparse
import json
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
import batch
from profiles import compile_binary, compiler_version, profile, profiles

CASES = ("read-text", "read-helper-text", "read-bytes", "write-text", "write-bytes", "create-bytes")


def fixture(directory, size, seed):
    rng = random.Random(seed ^ size)
    (directory / "bytes").write_bytes(rng.randbytes(size))
    for filename in ("text", "other"):
        (directory / filename).write_bytes(rng.randbytes(size).translate(
            bytes(32 + i % 95 for i in range(256))))


def variants(programs, op, matched):
    for name, binary in programs.items():
        family = name.partition("-")[0]
        rust = family == "Rust"
        control = family in ("Rust", "C", "Clang")
        if control and op in ("read-text", "read-helper-text"):
            yield name, binary, "read-text"
            if rust:
                yield name + "-reuse", binary, "reuse-text"
                if matched:
                    yield name + "-aligned", binary, "aligned-text"
        else:
            yield name, binary, op
            if matched and op in ("read-text", "read-helper-text"):
                yield name + "-buffered", binary, "buffered-text"
            if rust and op == "read-bytes":
                yield name + "-owned", binary, "read-owned"
                if matched:
                    yield name + "-aligned", binary, "aligned-bytes"
            if control and op in ("write-text", "write-bytes"):
                yield name + "-in-place", binary, "overwrite-text" if op == "write-text" else "overwrite"


def train(directory, name, path, evaluation_seed):
    # The high bit keeps training disjoint from the size-adjusted fixture seeds.
    seed = evaluation_seed ^ 0x40000000
    size = 16381
    fixture(directory, size, seed)
    for op in CASES:
        sample = operation(directory, size, op, 32)
        for _, _, mode in variants({name: path}, op, True):
            sample(path, mode)
    return seed


def build(args, directory, info):
    if not args.matched:
        return batch.build(args, directory, HERE / "io")

    programs = {}
    builds = info["builds"] = {}
    if args.baseline:
        programs["Before"] = directory / "Before"
        compile_binary([args.baseline.resolve(), "build", "--release", "--single-core"],
                       HERE / "io.lm", programs["Before"])

    for ext, label, cmd in profiles(args):
        prefix, _, suffix = label.partition("_")
        name = {"lm": "Luma", "rs": "Rust", "c": "C", "clang": "Clang"}[prefix]
        if suffix:
            name += "-" + suffix
        source = HERE / ("io." + ext)
        binary = programs[name] = directory / name
        flag = "-V" if ext == "lm" else "--version"
        version = compiler_version(cmd, flag)
        compile_binary(cmd, source, binary)
        builds[name] = dict(flags=cmd, version=version, bytes=binary.stat().st_size)
        if args.pgo and suffix == "lto":
            pgo = programs[name + "-pgo"] = directory / (name + "-pgo")
            row = profile(cmd, source, pgo, ext, version,
                          lambda path: train(directory, name, path, args.seed))
            del row["samples_ms"]
            builds[name + "-pgo"] = dict(version=version, **row)
    return programs


def operation(directory, size, op, count):
    """Use identical setup and output validation for training and timed runs."""
    payload = (directory / ("text" if op.endswith("text") else "bytes")).read_bytes()
    expected = count * size
    if op.startswith("read"):
        expected += count * (payload[0] + payload[size // 2] + payload[-1])
    other = (directory / "other").read_bytes()
    out = directory / "out"

    def run(binary, mode):
        if op.startswith("write"):
            out.write_bytes(b"!" * size)
        elapsed = batch.timed_run(directory, [binary, mode, str(size), str(count)], expected)
        if op == "create-bytes":
            for i in range(count):
                path = directory / f"new-{i}"
                if path.read_bytes() != bytes([i & 1]) + payload[1:]:
                    raise RuntimeError(f"{binary}: wrong contents in {path}")
                path.unlink()
        elif op == "write-bytes":
            if out.read_bytes() != bytes([(count - 1) & 1]) + payload[1:]:
                raise RuntimeError(f"{binary}: binary output mismatch")
        elif op == "write-text" and out.read_bytes() != (payload, other)[(count - 1) & 1]:
            raise RuntimeError(f"{binary}: text output mismatch")
        return elapsed / count

    return run


def compare(args, programs, directory, size, op):
    # Bound process-lifetime string allocations and the number of new files.
    cap = 16384 if op.startswith("read") else 256 if op == "create-bytes" else 1024
    count = min(cap, max(1, args.mib * 1024 * 1024 // size))
    sample = operation(directory, size, op, count)
    order = list(variants(programs, op, args.matched))
    samples = {name: [] for name, _, _ in order}
    rng = random.Random(args.seed ^ size)
    for run in range(args.rounds + 1):
        rng.shuffle(order)
        for name, binary, mode in order:
            elapsed = sample(binary, mode)
            if run:
                samples[name].append(elapsed)
    medians = {name: statistics.median(values) for name, values in samples.items()}
    times = "  ".join(f"{name} {ns/1000:.3f} us/op" for name, ns in medians.items())
    rivals = {name: ns for name, ns in medians.items() if not name.startswith(("Luma", "Before"))}
    best = min(rivals, key=rivals.get)
    luma = min((name for name in medians if name.startswith("Luma")), key=medians.get)
    print(f"{op:16} {size:8} B x {count:5}   {times}   best {best}/{luma} {rivals[best]/medians[luma]:.2f}x",
          flush=True)
    return dict(op=op, bytes=size, count=count, ns_per_op=samples, median_ns=medians)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=batch.LUMA)
    parser.add_argument("--baseline", type=Path, help="Earlier Luma compiler for the same source")
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--mib", type=int, default=32, help="Target MiB per batch, subject to operation caps")
    parser.add_argument("--sizes", type=int, nargs="+", default=[64, 4096, 61440, 1048576])
    parser.add_argument("--cases", choices=CASES, nargs="+", default=CASES)
    parser.add_argument("--cpu", type=int, help="Pin the harness and children to one CPU on Linux")
    parser.add_argument("--json", type=Path, help="Save every timed sample in nanoseconds per operation")
    parser.add_argument("--seed", type=int, default=0, help="fixture and ordering seed")
    parser.add_argument("--matched", action="store_true", help="include POSIX C ($CC or gcc)")
    parser.add_argument("--clang", help="include Clang as a second C compiler")
    parser.add_argument("--tuned", action="store_true", help="add native and LTO builds")
    parser.add_argument("--pgo", action="store_true", help="also train on separate fixtures")
    args = parser.parse_args()
    args.tuned = args.tuned or args.pgo
    args.matched = args.matched or args.tuned or args.clang is not None
    if args.matched and os.name != "posix":
        parser.error("the matched C benchmark requires POSIX")
    if not 0 <= args.seed <= 0xffffffff:
        parser.error("use a 32-bit unsigned seed")
    if args.rounds < 1 or not 1 <= args.mib <= 256 or not all(1 <= n <= 16 << 20 for n in args.sizes):
        parser.error("use positive rounds, 1..256 MiB and file sizes from 1 byte to 16 MiB")
    if args.cpu is not None:
        batch.pin_cpu(parser, args.cpu)
    info = dict(seed=args.seed, system=platform.platform(), cpu=args.cpu, rounds=args.rounds, mib=args.mib,
                rust=subprocess.check_output(["rustc", "--version"], text=True).strip(),
                luma=subprocess.check_output([args.luma.resolve(), "--version"], text=True).strip())
    if args.baseline:
        info["baseline"] = subprocess.check_output([args.baseline.resolve(), "--version"], text=True).strip()
    print(info)
    results = []
    with tempfile.TemporaryDirectory(prefix="luma-io-") as tmp:
        directory = Path(tmp).resolve()
        programs = build(args, directory, info)
        print(f"Median microseconds per operation, warm cache, no fsync, directory {directory}")
        for size in args.sizes:
            fixture(directory, size, args.seed)
            for op in args.cases:
                if size > 0xFF00 and op.endswith("text"):
                    print(f"{op:16} {size:8} B: exceeds the fs.readFile limit")
                    continue
                results.append(compare(args, programs, directory, size, op))
    if args.json:
        args.json.write_text(json.dumps(dict(info=info, results=results), indent=2) + "\n")


if __name__ == "__main__":
    main()
