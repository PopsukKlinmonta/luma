#!/usr/bin/env python3
"""Check and measure the eleven compute kernels and development loop on Linux x86-64 or ARM64.

Run make and make bootstrap, then
taskset -c 6 python3 -B bench/bench20/compute.py --output /tmp/compute.json

Each program emits all 154 answers. The Linux race timer timestamps the
writes in the kernel, dropping the first five seeds of each kernel from
timings only. Programs run with warm toolchain caches. Startup includes
printing 42. The fix loop edits a file, checks rejection, restores it and
checks acceptance. Language checkers range from syntax checks to builds.
"""

import argparse
from contextlib import chdir
import os
import platform
import shutil
import statistics
import subprocess
import time
from pathlib import Path

import bench_compute_dev as suite

# bench_compute_dev adds the shared bench/race directory to the import path.
import measure


def _replace_checked(src, old, new, label):
    if old not in src:
        raise ValueError(f"{label} Linux patch failed: missing {old!r}")
    return src.replace(old, new)


def linux_specs(languages, make_bad):
    specs = {s["name"]: s for s in languages}
    # The x86-64 self-host does not implement fs.readFile. Both Luma
    # compilers read the complete fixture into the same fixed-size array.
    src = _replace_checked(
        specs["Luma"]["src"],
        suite.rb.HEADER["lm"],
        'import * as fs from "fs";\nimport * as os from "os";\n',
        "Luma/compute",
    )
    for filename in ("text.dat", "numbers.json", "block.dat"):
        size = Path(filename).stat().st_size
        src = _replace_checked(
            src,
            f'const text = load("{filename}");',
            f'let text: u8[{size}] = [0; {size}]; '
            f'if (fs.readBytes("{filename}", text) != {size}) {{ panic("bad length"); }}',
            f"Luma/compute/{filename}",
        )
    specs["Luma"]["src"] = src
    specs["Luma-Selfhost"] = dict(specs["Luma"], name="Luma-Selfhost")
    # The original interpreted programs use fewer seeds on macOS.
    specs["Python3"]["src"] = suite.b17.py_src(measure.WARM + measure.SAMPLES)
    for spec in specs.values():
        spec["bad"] = make_bad(spec["src"], spec["kind"])
    return specs


def linux_cmd(name, cmd):
    cmd = list(cmd)
    if name == "Luma-Selfhost":
        cmd[0] = str(suite.ROOT / "build/luma-selfhost")
    elif name != "Luma":
        tool = Path(cmd[0]).name
        cmd[0] = {"clang": "gcc", "clang++": "g++"}.get(tool, tool)
    if platform.machine() == "x86_64" and name in ("C", "C++", "Nim"):
        cmd = [arg.replace("-mcpu=native", "-march=native") for arg in cmd]
    return cmd


def invoke(cmd, folder, *, reject=False, expected=None):
    env = dict(os.environ, BLOOD_CPU="native")
    start = time.perf_counter_ns()
    result = subprocess.run(cmd, cwd=folder, env=env, capture_output=True, timeout=180)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    if (result.returncode <= 0 if reject else result.returncode != 0):
        message = (result.stderr or result.stdout).decode(errors="replace")[:500]
        raise ValueError(f"{cmd[0]} returned {result.returncode} (reject={reject}) {message}")
    if expected is not None and result.stdout.strip() != expected:
        raise ValueError(f"expected {expected!r}, got {result.stdout[:80]!r}")
    return elapsed


def commands(spec, folder, tiny=False):
    name = spec["name"]
    folder.mkdir()
    (folder / "chk").mkdir()
    src = folder / ("Race." + spec["ext"])
    if name == "Blood":
        package = "tiny" if tiny else "race"
        (folder / "package.blood").write_text(
            f'Package {{\n    name: "{package}"\n    version: "0.1.0"\n    entry: "{package}.main"\n}}\n'
        )
        src = folder / "main.blood"
    src.write_text(spec["tiny" if tiny else "src"])
    target = folder / "app"
    build = None
    if spec["build"]:
        build = linux_cmd(name, spec["build"](folder, src, target))
    check = linux_cmd(name, spec["check"](folder, src))
    run = spec["run"](folder, src, target)
    if not spec["compiled"] or name == "Java":
        run = linux_cmd(name, run)
    if name in ("Lua", "PHP", "Ruby", "Perl"):
        run.pop()
        if not tiny:
            run.append(str(measure.WARM + measure.SAMPLES))
    artifact = folder / "Race.class" if name == "Java" else target
    return src, build, check, run, artifact


def record(row, key, values):
    row.setdefault("samples_ms", {})[key] = values
    row[key + "_ms"] = statistics.median(values)


def benchmark(spec, reference, rounds, launches, row):
    name = spec["name"]
    work = Path.cwd() / name.replace("+", "p")
    src, build, check, run, binary = commands(spec, work)
    row["commands"] = {
        key: [arg.replace(str(work), "{work}").replace(str(suite.ROOT), "{root}") for arg in cmd]
        for key, cmd in (("build", build), ("check", check), ("run", run)) if cmd
    }
    if not shutil.which((build or run)[0]):
        row["skipped"] = "missing " + (build or run)[0]
        return
    if build:
        builds = []
        for i in range(rounds + 1):
            # Keep the toolchain warm but actually compile a changed source.
            # The last build always has the original workload.
            src.write_text(spec["src"] + "\n" * (rounds - i))
            builds.append(invoke(build, work))
        row["bin_bytes"] = binary.stat().st_size
        record(row, "build", builds[1:])

    totals = {key: [] for key in suite.KERNEL_NAMES}
    for _ in range(launches):
        measurements, actual, _ = measure.measure_compute(name, run)
        if actual != reference:
            i = next(i for i, pair in enumerate(zip(actual, reference)) if pair[0] != pair[1])
            k, seed = divmod(i, measure.WARM + measure.SAMPLES)
            raise ValueError(f"{suite.KERNEL_NAMES[k]}({seed + 1}) got {actual[i]}, expected {reference[i]}")
        for values, batch in zip(totals.values(), measurements, strict=True):
            values.extend(batch)
    row["verified"] = True
    row["kernel_samples_ms"] = totals
    row["kernels"] = {k: statistics.median(values) for k, values in totals.items()}
    row["sum_ms"] = sum(row["kernels"].values())

    small = work / "tiny"
    _, tiny_build, _, tiny_run, _ = commands(spec, small, tiny=True)
    if tiny_build:
        invoke(tiny_build, small)
    starts = [invoke(tiny_run, small, expected=b"42") for _ in range(1 + max(7, rounds))]
    record(row, "startup", starts[1:])
    if not shutil.which(check[0]):
        row["check_skipped"] = f"missing {check[0]}"
        return
    timings = [invoke(check, work) for _ in range(1 + rounds)]
    record(row, "check", timings[1:])
    bad = spec["bad"]
    if bad == spec["src"]:
        raise ValueError("no invalid edit")
    cycles = []
    for _ in range(1 + rounds):
        start = time.perf_counter_ns()
        src.write_text(bad)
        invoke(check, work, reject=True)
        src.write_text(spec["src"])
        invoke(check, work)
        cycles.append((time.perf_counter_ns() - start) / 1e6)
    record(row, "fix_cycle", cycles[1:])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--revision", help="revision of an exported source tree without .git")
    parser.add_argument("--only", help="comma-separated entrant names")
    parser.add_argument("--output", type=Path, required=True, help="new JSON file")
    parser.add_argument("--rounds", type=int, default=3, help="timed build, check and fix cycles")
    parser.add_argument("--launches", type=int, default=1, help="compute process launches per language")
    args = parser.parse_args()
    output = args.output.resolve()
    if output.exists() or min(args.rounds, args.launches) < 1:
        parser.error("choose a new output file and positive sample counts")
    output.parent.mkdir(parents=True, exist_ok=True)
    report = {
        "system": platform.platform(),
        "affinity": sorted(os.sched_getaffinity(0)),
        "revision": subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=suite.ROOT, text=True
        ).strip() if (suite.ROOT / ".git").exists() else args.revision or "unknown",
        "rounds": args.rounds,
        "launches": args.launches,
        "warmup": measure.WARM,
        "samples": measure.SAMPLES,
        "results": {},
    }
    failed = False
    with suite.compute_cases() as (work, languages, make_bad), chdir(work):
        specs = linux_specs(languages, make_bad)
        names = args.only.split(",") if args.only else list(specs)
        if set(names) - specs.keys():
            parser.error(f"unknown entrant, choose from {', '.join(specs)}")
        print("Generating reference checksums", flush=True)
        reference = [fn(i) for fn in suite.kernels.TESTS
                     for i in range(1, measure.WARM + measure.SAMPLES + 1)]
        report["checksums"] = reference
        for name in names:
            print(name, flush=True)
            row = {"verified": False}
            report["results"][name] = row
            try:
                benchmark(specs[name], reference, args.rounds, args.launches, row)
            except (OSError, ValueError, RuntimeError, TimeoutError, subprocess.SubprocessError) as exc:
                row["error"] = str(exc)
                failed = True
            print(row.get("error") or row.get("skipped") or f"{row['sum_ms']:.3f} ms", flush=True)
            measure.save(output, report)
    return int(failed or not any(r["verified"] for r in report["results"].values()))


if __name__ == "__main__":
    raise SystemExit(main())
