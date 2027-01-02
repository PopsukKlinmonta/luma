"""Compare checked i64 sums on one Linux x86-64 CPU with AVX2."""
import argparse
import json
import os
from pathlib import Path
import platform
import random
import shutil
from statistics import median
import subprocess
import tempfile
from time import perf_counter_ns

HERE = Path(__file__).resolve().parent
ELEMENTS = 1 << 24
CASES = [(4, 173), (1024, 173), (8193, 173), (8193, 5827),
         (8192, 8_888_888_888), (262144, 173)]

READ_ARGS = """import * as os from "os";

function number(index: i64): i64 {
    try { return i64.parse(os.argStr(index))?; }
    catch (e) { panic(e); }
}

function main() {
    const n = number(1);
    const k = number(2);
    assert(n >= 2 && n <= 16777216 && k >= 1 && k <= 10000000000);
"""


def resolve_tool(parser, flag, value):
    if "/" in value or (os.altsep and os.altsep in value):
        path = Path(value).resolve()
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"{flag}: executable not found: {value}")
        return str(path)
    found = shutil.which(value)
    if not found:
        parser.error(f"{flag}: executable not found on PATH: {value}")
    return os.path.abspath(found)


def luma_source(fixed):
    if fixed:
        n, factor = fixed
        start, last, count = "function main() {\n", n - 1, ELEMENTS // n
    else:
        start, n, last = READ_ARGS, "n", "n - 1"
        factor, count = "(k ^ (i & 255))", "16777216 / n"
    return start + f"""    let values = Vec<i64>.new();
    for (const i of 0..{n}) {{ values.push(((i & 1) * 2 - 1) * {factor}); }}
    values[{last}] = 0;
    let total: i64 = 0;
    for (const i of 0..{count}) {{
        values[0] = (i & 1) as i64;
        const pass = values.sum();
        total += pass;
    }}
    println(total);
}}
"""


STARTUP_LUMA = """function main() {
    println(0);
}
"""

STARTUP_C = """#include <stdio.h>
int main(void) {
    puts("0");
    return 0;
}
"""

STARTUP_RUST = """fn main() {
    println!("0");
}
"""


def run_unit_tests(directory, args):
    base_c = ["-O3", "-march=native", "-DTEST_SUM"]
    base_rust = ["--edition=2021", "-C", "opt-level=3", "-C", "target-cpu=native",
                 "-C", "overflow-checks=yes", "-C", "codegen-units=1", "--test"]
    c_cases = (
        ("wide_and_tail", 0),
        ("overflow_before_cancellation", 101),
        ("underflow_in_tail", 101),
    )
    for mode in ("ordered", "guarded"):
        c_flags = list(base_c)
        rust_flags = list(base_rust)
        if mode == "guarded":
            c_flags.append("-DGUARDED")
            rust_flags += ["--cfg", "guarded"]
        rust_test = directory / f"test-Rust-{mode}"
        subprocess.run([args.rustc, *rust_flags, "sum.rs", "-o", rust_test],
                       cwd=directory, check=True, stdout=subprocess.DEVNULL)
        proc = subprocess.run([str(rust_test)], cwd=directory, timeout=30,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if proc.returncode != 0:
            raise RuntimeError(f"Rust-{mode} unit tests failed:\n{proc.stdout}{proc.stderr}")
        for label, compiler in (("GCC", args.gcc), ("Clang", args.clang)):
            if not compiler:
                continue
            c_test = directory / f"test-{label}-{mode}"
            subprocess.run([compiler, *c_flags, "sum.c", "-o", c_test],
                           cwd=directory, check=True, stdout=subprocess.DEVNULL)
            for case, want_rc in c_cases:
                c_proc = subprocess.run([str(c_test), case], cwd=directory, timeout=10,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
                if c_proc.returncode != want_rc:
                    raise RuntimeError(
                        f"{label}-{mode} unit test {case} exited with {c_proc.returncode}, "
                        f"expected {want_rc}: {c_proc.stderr.strip()}"
                    )


def build_startup(directory, args):
    (directory / "startup.lm").write_text(STARTUP_LUMA)
    (directory / "startup.c").write_text(STARTUP_C)
    (directory / "startup.rs").write_text(STARTUP_RUST)
    commands = {}
    for label, path in (("Luma", args.luma), ("Before", args.baseline)):
        if path:
            commands[label] = [path, "build", "--release", "--single-core", "startup.lm"]
    c_flags = ["-O3", "-march=native"]
    rust_flags = ["--edition=2021", "-C", "opt-level=3", "-C", "target-cpu=native",
                  "-C", "overflow-checks=yes", "-C", "codegen-units=1"]
    for label, compiler in (("GCC", args.gcc), ("Clang", args.clang)):
        if compiler:
            commands[label] = [compiler, *c_flags, "startup.c"]
    commands["Rust"] = [args.rustc, *rust_flags, "startup.rs"]
    for label, cmd in commands.items():
        subprocess.run([*cmd, "-o", f"startup-{label}"], cwd=directory, check=True, stdout=subprocess.DEVNULL)
    return commands


def build(directory, args, fixed=None):
    (directory / "sum.lm").write_text(luma_source(fixed))
    commands = {}
    for label, path in (("Luma", args.luma), ("Before", args.baseline)):
        if path:
            commands[label] = [path, "build", "--release", "--single-core", "sum.lm"]
    c_flags = ["-O3", "-march=native"]
    rust_flags = ["--edition=2021", "-C", "opt-level=3", "-C", "target-cpu=native",
                  "-C", "overflow-checks=yes", "-C", "codegen-units=1"]
    if fixed:
        n, k = fixed
        c_flags += [f"-DN={n}", f"-DK={k}LL"]
        (directory / "config.rs").write_text(f"({n}, {k})\n")
        rust_flags += ["--cfg", "fixed"]
    for mode in ("ordered", "guarded"):
        if mode == "guarded":
            c_flags += ["-DGUARDED"]
            rust_flags += ["--cfg", "guarded"]
        for label, compiler in (("GCC", args.gcc), ("Clang", args.clang)):
            if compiler:
                commands[f"{label}-{mode}"] = [compiler, *c_flags, "sum.c"]
        commands[f"Rust-{mode}"] = [args.rustc, *rust_flags, "sum.rs"]
    for label, cmd in commands.items():
        subprocess.run([*cmd, "-o", label], cwd=directory, check=True, stdout=subprocess.DEVNULL)
    return commands


def _time_commands(directory, commands, exe_prefix, argv, answer, rounds, rng, err_ctx):
    order = list(commands)
    samples = {name: [] for name in order}
    for i in range(rounds + 2):
        if i % 2:
            order.reverse()
        else:
            rng.shuffle(order)
        for label in order:
            start = perf_counter_ns()
            output = subprocess.check_output(["./" + exe_prefix + label, *argv], cwd=directory, timeout=10)
            elapsed = perf_counter_ns() - start
            if output != answer:
                raise RuntimeError(f"{label} {err_ctx} expected {answer!r}, got {output!r}")
            if i >= 2:
                samples[label].append(elapsed)
    minimum = {key: min(vals) / 1e6 for key, vals in samples.items()}
    medians = {key: median(vals) / 1e6 for key, vals in samples.items()}
    return samples, minimum, medians


def measure_startup(directory, commands, rounds, rng):
    answer = b"0\n"
    samples, minimum, medians = _time_commands(
        directory, commands, "startup-", [], answer, rounds, rng, "startup")
    print("startup expected 0", flush=True)
    for key in commands:
        print(f"  {key:16} min {minimum[key]:8.4f} ms  median {medians[key]:8.4f} ms")
    return dict(startup=True, expected=0, samples_ns=samples, min_ms=minimum, median_ms=medians,
                commands=commands,
                sizes={label: (directory / f"startup-{label}").stat().st_size for label in commands})


def measure(directory, commands, n, k, runtime, rounds, rng):
    count = ELEMENTS // n
    # The last slot is zero. Slot zero alternates between zero and one.
    middle = [k ^ (i & 255) if runtime else k for i in range(1, n - 1)]
    expected = (sum(middle[::2]) - sum(middle[1::2])) * count + count // 2
    answer = f"{expected}\n".encode()
    argv = [str(n), str(k)] if runtime else []
    samples, minimum, medians = _time_commands(
        directory, commands, "", argv, answer, rounds, rng, f"{n} {k}")
    print("runtime" if runtime else "fixed", n, k, f"expected {expected}", flush=True)
    for key in commands:
        print(f"  {key:16} min {minimum[key]:8.4f} ms  median {medians[key]:8.4f} ms")
    return dict(length=n, factor=k, runtime=runtime, repetitions=count, expected=expected,
                samples_ns=samples, min_ms=minimum, median_ms=medians, commands=commands,
                sizes={label: (directory / label).stat().st_size for label in commands})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", default=str(HERE.parents[2] / "build/luma"))
    parser.add_argument("--baseline", help="earlier Luma compiler")
    parser.add_argument("--clang", help="also compile C with this Clang executable")
    parser.add_argument("--cpu", type=int, help="logical CPU, defaults to the first allowed one")
    parser.add_argument("--seed", type=int, default=203937, help="shuffle seed")
    parser.add_argument("-n", "--rounds", type=int, default=40)
    parser.add_argument("--json", type=Path, help="save commands, sizes and per-round timings")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("rounds must be positive")
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        parser.error("use a Linux x86-64 machine with AVX2")
    cpus = os.sched_getaffinity(0)
    if args.cpu is None:
        args.cpu = min(cpus)
    if args.cpu not in cpus:
        parser.error("select a CPU in the current affinity mask")
    os.sched_setaffinity(0, {args.cpu})
    args.luma = resolve_tool(parser, "--luma", args.luma)
    if args.baseline:
        args.baseline = resolve_tool(parser, "--baseline", args.baseline)
    if args.clang:
        args.clang = resolve_tool(parser, "--clang", args.clang)
    args.gcc = resolve_tool(parser, "gcc", "gcc")
    args.rustc = resolve_tool(parser, "rustc", "rustc")
    cpus = Path("/proc/cpuinfo").read_text().strip().split("\n\n")
    cpu = next(block for block in cpus if int(block.splitlines()[0].split(":")[1]) == args.cpu)
    info = {k.strip(): v.strip() for k, _, v in (line.partition(":") for line in cpu.splitlines())}
    if "avx2" not in info["flags"].split():
        parser.error("guarded C and Rust variants need AVX2")
    tools = [args.luma, args.baseline, args.gcc, args.clang, args.rustc]
    versions = {cmd: subprocess.check_output([cmd, "--version"], text=True).splitlines()[0]
                for cmd in tools if cmd}
    metadata = dict(platform=platform.platform(), cpu=args.cpu, cpu_model=info["model name"],
                    seed=args.seed, rounds=args.rounds, versions=versions)
    print(metadata, flush=True)
    rng = random.Random(args.seed)
    results = {}
    with tempfile.TemporaryDirectory(prefix="luma-sum-") as tmp:
        directory = Path(tmp)
        for src in ("sum.c", "sum.rs"):
            shutil.copyfile(HERE / src, directory / src)
        run_unit_tests(directory, args)
        startup_cmds = build_startup(directory, args)
        results["startup"] = measure_startup(directory, startup_cmds, args.rounds, rng)
        for mode in ("fixed", "runtime"):
            if mode == "runtime":
                commands = build(directory, args)
            for n, k in CASES:
                if mode == "fixed":
                    commands = build(directory, args, (n, k))
                results[f"{mode}-{n}-{k}"] = measure(
                    directory, commands, n, k, mode == "runtime", args.rounds, rng)
    if args.json:
        args.json.write_text(json.dumps(dict(metadata=metadata, results=results), indent=2) + "\n")


if __name__ == "__main__":
    main()
