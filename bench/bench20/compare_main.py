#!/usr/bin/env python3
"""Interleave Linux assembly compiler builds, checks and generated programs."""

import argparse
from contextlib import chdir
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess
import time

from compute import linux_specs, measure, suite


def compare_compilers(compilers, work, source, expected, rounds, launches, skipped_out=None):
    """Check each executable before comparing launch order and kernel times."""
    program = work / "loops.lm"
    program.write_text(source)
    result = {}
    cases = {"hello": suite.ROOT / "examples/scripts/hello.lm",
             "http": suite.ROOT / "examples/http_realworld/main.lm",
             "loops": program}
    order = list(compilers)
    rng = random.Random(2027)
    for name, compiler in compilers.items():
        version = subprocess.check_output([compiler, "-V"], text=True).strip()
        if "native self-hosted" in version or not version.startswith("luma "):
            raise ValueError(f"Expected a full Luma compiler, got {version}")
        result[name] = {"compiler": version, "sha256": sha256(compiler.read_bytes()).hexdigest(),
                        "timings_ms": {}, "programs": {},
                        "kernels_ms": {k: [] for k in suite.KERNEL_NAMES}}

    # Preflight: candidate must accept every case; if only a base compiler rejects
    # a case (e.g. PR uses a new language feature), skip that case as not comparable.
    comparable_cases = {}
    not_comparable = {}
    for label, src in cases.items():
        if "candidate" in compilers:
            cand_cmd = [compilers["candidate"], "check"]
            if label == "loops":
                cand_cmd.append("--single-core")
            cand_cmd.append(src)
            subprocess.run(cand_cmd, stdout=subprocess.DEVNULL, check=True)
        rejected_by = []
        for name, compiler in compilers.items():
            if name == "candidate":
                continue
            cmd = [compiler, "check"]
            if label == "loops":
                cmd.append("--single-core")
            cmd.append(src)
            proc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
            if proc.returncode != 0:
                rejected_by.append(name)
        if rejected_by:
            reason = f"not comparable (rejected by {', '.join(rejected_by)})"
            not_comparable[label] = reason
            print(f"{label}: {reason}")
        else:
            comparable_cases[label] = src
    if skipped_out is not None:
        skipped_out.update(not_comparable)

    for label, src in comparable_cases.items():
        for mode in ("check", "build"):
            for i in range(rounds + 3):
                rng.shuffle(order)
                for name in order:
                    binary = work / name
                    command = [compilers[name], mode]
                    if label == "loops":
                        command.append("--single-core")
                    command.append(src)
                    if mode == "build":
                        binary.unlink(missing_ok=True)
                        command += ["--release", "-o", binary]
                    start = time.perf_counter_ns()
                    subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
                    ms = (time.perf_counter_ns() - start) / 1e6
                    if i >= 3:
                        result[name]["timings_ms"].setdefault(f"{label}-{mode}", []).append(ms)
                    if mode == "build":
                        blob = binary.read_bytes()
                        meta = {"bytes": len(blob), "sha256": sha256(blob).hexdigest()}
                        if result[name]["programs"].setdefault(label, meta) != meta:
                            raise SystemExit(f"Unstable {label} binary from {name}")

    if "loops" in comparable_cases:
        for i in range(launches):
            order = order[1:] + order[:1]
            for name in order:
                values, actual, _ = measure.measure_compute(name, [str(work / name)])
                if actual != expected:
                    raise SystemExit(f"Bad answers from {name}, launch {i+1}")
                for kernel, times in zip(suite.KERNEL_NAMES, values, strict=True):
                    result[name]["kernels_ms"][kernel].extend(times)
    for name, row in result.items():
        times = {k: round(statistics.median(v), 4) for k, v in row["timings_ms"].items()}
        if "loops" in comparable_cases:
            row["compute_ms"] = sum(statistics.median(v) for v in row["kernels_ms"].values())
            print(name, times, round(row["compute_ms"], 4))
        else:
            row["compute_ms"] = None
            print(name, times, "not comparable")
    return result


def paired_times(row):
    # The seeds within one process share the same scheduling conditions.
    # Count that launch once when comparing it with its partner.
    n = measure.SAMPLES
    has_kernels = all(row["kernels_ms"].values())
    if not has_kernels:
        return dict(row["timings_ms"])
    kernels = {k: [statistics.median(times[i:i+n]) for i in range(0, len(times), n)]
               for k, times in row["kernels_ms"].items()}
    totals = [sum(values) for values in zip(*kernels.values(), strict=True)]
    return {**row["timings_ms"], "All kernels": totals, **kernels}


def slowdown(before, after):
    # A zero baseline has no percentage change. Dropping just that pair
    # would shift the split between halves and bias the warning threshold.
    changes = [100 * (b - a) / a if a else None for a, b in zip(before, after, strict=True)]
    if None in changes:
        return None, False
    mid = len(changes) // 2
    halves = statistics.median(changes[:mid]), statistics.median(changes[mid:])
    warn = min(halves) > 10 and sum(c > 0 for c in changes) >= 0.75 * len(changes)
    return statistics.median(changes), warn


def ci_summary(report):
    rows = report["results"]
    base, pr = (paired_times(rows[k]) for k in ("baseline", "candidate"))
    lines = ["### Assembly compiler performance on Linux x86-64", ""]
    not_comp = report.get("not_comparable") or {}
    if not_comp:
        skipped_desc = ", ".join(f"`{k}` ({v})" for k, v in not_comp.items())
        lines += [f"Not comparable: {skipped_desc}.", ""]
    if "loops" in not_comp:
        lines += [f"{report['rounds']} pairs per comparable command. Compute kernels skipped (not comparable).", ""]
    else:
        lines += [f"{report['rounds']} pairs per command and {report['launches']} pairs of launches. "
                  f"All {len(report['answers'])} answers matched on each launch.", ""]
    lines += ["| Workload | Base median (ms) | PR median (ms) | Median paired change |",
              "| --- | ---: | ---: | ---: |"]
    for name, before in base.items():
        after = pr[name]
        change, warn = slowdown(before, after)
        label = f"**{name}**" if warn else name
        delta = "N/A (zero baseline)" if change is None else f"{change:+.1f}%"
        lines.append(f"| {label} | {statistics.median(before):.4f} | "
                     f"{statistics.median(after):.4f} | {delta} |")
        if warn:
            print(f"::warning title=Assembly compiler performance::{name} took {change:.1f}% "
                  "longer in paired runs. Inspect assembly.json in linux-comparisons.")
    lines += ["", "Bold rows were over 10% slower in both halves by median paired change "
              "and slower in at least 75% of pairs. Confirm on a quiet CPU.", "",
              "| Release executable | Base bytes | PR bytes |", "| --- | ---: | ---: |"]
    for name, binary in rows["baseline"]["programs"].items():
        size = rows["candidate"]["programs"][name]["bytes"]
        lines.append(f"| {name} | {binary['bytes']} | {size} |")
    summary = "\n".join(lines) + "\n"
    print(summary)
    if dest := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(dest, "a") as out:
            out.write(summary)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=60)
    parser.add_argument("--launches", type=int, default=12)
    parser.add_argument("--ci", action="store_true",
                        help="pin to one available CPU and warn about repeated slowdowns")
    args = parser.parse_args()
    if min(args.rounds, args.launches) < 1 or args.output.exists():
        parser.error("Use positive counts and a new output path")
    if args.ci:
        if args.rounds < 40 or args.launches < 12:
            parser.error("--ci needs at least 40 rounds and 12 launches")
        os.sched_setaffinity(0, {min(os.sched_getaffinity(0))})
    compilers = {"baseline": args.baseline.resolve(), "candidate": suite.ROOT / "build/luma"}
    if args.previous:
        compilers["previous"] = args.previous.resolve()
    skipped = {}
    with suite.compute_cases() as (work, languages, make_bad), chdir(work):
        source = linux_specs(languages, make_bad)["Luma"]["src"]
        answers = [f(seed) for f in suite.kernels.TESTS
                   for seed in range(1, measure.WARM + measure.SAMPLES + 1)]
        rows = compare_compilers(compilers, work, source, answers, args.rounds, args.launches,
                                 skipped_out=skipped)
    report = {"revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=suite.ROOT, text=True).strip(),
              "platform": platform.platform(), "cpu_affinity": sorted(os.sched_getaffinity(0)),
              "rounds": args.rounds, "launches": args.launches, "answers": answers, "results": rows}
    if skipped:
        report["not_comparable"] = skipped
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    if args.ci:
        ci_summary(report)
