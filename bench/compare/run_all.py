#!/usr/bin/env python3
"""Comprehensive cross-language benchmark & safety suite: Luma vs C, Rust, Go, Python."""

import argparse
import json
import platform
import os
import re
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent.parent
LUMA = (REPO / "build" / "luma").resolve()
TMP = REPO / "build" / "compare_tmp"


TIME_BIN = shutil.which("time") or "/usr/bin/time"


def measure_rss_kib(cmd: list[str]) -> int:
    """Measure true child Peak RSS (KiB) via external `time -f %M` (avoids Python fork RSS inheritance)."""
    if not Path(TIME_BIN).exists():
        return 0
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        tpath = tf.name
    try:
        subprocess.run(
            [TIME_BIN, "-o", tpath, "-f", "%M", *cmd],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        txt = Path(tpath).read_bytes().strip()
        for line in reversed(txt.splitlines()):
            if line.strip().isdigit():
                return int(line.strip())
    except OSError:
        pass
    finally:
        try:
            os.unlink(tpath)
        except OSError:
            pass
    return 0


def run_measured(cmd: list[str], env: dict[str, str] | None = None) -> tuple[float, int, str, str]:
    """Run cmd and return (elapsed_s, returncode, stdout, stderr)."""
    t0 = time.perf_counter()
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
    elapsed = time.perf_counter() - t0
    rc = proc.returncode if proc.returncode >= 0 else 128 + (-proc.returncode)
    return elapsed, rc, proc.stdout, proc.stderr


def compile_cmd(cmd: list[str]) -> float:
    t0 = time.perf_counter()
    subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    return time.perf_counter() - t0


def read_vmhwm_kib(pid: int) -> int:
    try:
        text = Path(f"/proc/{pid}/status").read_bytes()
        m = re.search(rb"^VmHWM:\s+(\d+)\s+kB", text, re.M)
        if m:
            return int(m.group(1))
        m = re.search(rb"^VmRSS:\s+(\d+)\s+kB", text, re.M)
        if m:
            return int(m.group(1))
    except OSError:
        pass
    return 0


def wait_for_port(port: int, timeout: float = 5.0) -> bool:
    deadline = time.perf_counter() + timeout
    while time.perf_counter() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                return True
        except OSError:
            time.sleep(0.02)
    return False


def section(title: str) -> None:
    print("\n" + "=" * 106)
    print(f"  {title}")
    print("=" * 106)


def check_output(name: str, output: str, expected: str) -> None:
    if output.strip() != expected:
        sys.exit(f"FAILED {name}: wrong output\nExpected:\n{expected}\nGot:\n{output.strip()}")


def run_math_bench(runs: int) -> dict[str, dict]:
    section("1. INTEGER MATH BENCHMARK — SINGLE-CORE & MULTI-CORE (primes, fib, collatz, gcd, mod_pow)")
    mdir = ROOT / "math"
    bdir = TMP / "math"
    bdir.mkdir(parents=True, exist_ok=True)

    bins: dict[str, tuple[list[str], float | None, int, str]] = {}

    # Single-core targets
    luma_1c = bdir / "luma_1c"
    ct = compile_cmd([str(LUMA), "build", "--release", "--single-core", str(mdir / "math.lm"), "-o", str(luma_1c)])
    bins["Luma 1C (ovf ON)"] = ([str(luma_1c)], ct, luma_1c.stat().st_size, "1T, overflow checks ON (default)")

    luma_1c_no = bdir / "luma_1c_no"
    ct = compile_cmd([str(LUMA), "build", "--release", "--single-core", "--no-overflow-checks", str(mdir / "math.lm"), "-o", str(luma_1c_no)])
    bins["Luma 1C (ovf OFF)"] = ([str(luma_1c_no)], ct, luma_1c_no.stat().st_size, "1T, --no-overflow-checks")

    c_o3 = bdir / "c_o3"
    ct = compile_cmd(["gcc", "-O3", "-o", str(c_o3), str(mdir / "math.c")])
    bins["C (gcc -O3)"] = ([str(c_o3)], ct, c_o3.stat().st_size, "1T, no overflow checks")

    c_trapv = bdir / "c_trapv"
    ct = compile_cmd(["gcc", "-O3", "-ftrapv", "-o", str(c_trapv), str(mdir / "math.c")])
    bins["C (gcc -O3 -ftrapv)"] = ([str(c_trapv)], ct, c_trapv.stat().st_size, "1T, signed overflow checks ON")

    c_o0 = bdir / "c_o0"
    ct = compile_cmd(["gcc", "-O0", "-o", str(c_o0), str(mdir / "math.c")])
    bins["C (gcc -O0)"] = ([str(c_o0)], ct, c_o0.stat().st_size, "1T, unoptimized")

    rs_o3 = bdir / "rs_o3"
    ct = compile_cmd(["rustc", "-C", "opt-level=3", "-o", str(rs_o3), str(mdir / "math.rs")])
    bins["Rust (-O3)"] = ([str(rs_o3)], ct, rs_o3.stat().st_size, "1T, no overflow checks")

    rs_ov = bdir / "rs_ov"
    ct = compile_cmd(["rustc", "-C", "opt-level=3", "-C", "overflow-checks=yes", "-o", str(rs_ov), str(mdir / "math.rs")])
    bins["Rust (-O3 +ovf)"] = ([str(rs_ov)], ct, rs_ov.stat().st_size, "1T, overflow checks ON")

    rs_dbg = bdir / "rs_dbg"
    ct = compile_cmd(["rustc", "-o", str(rs_dbg), str(mdir / "math.rs")])
    bins["Rust (debug)"] = ([str(rs_dbg)], ct, rs_dbg.stat().st_size, "1T, overflow checks ON")

    go_1c = bdir / "go_1c"
    ct = compile_cmd(["go", "build", "-o", str(go_1c), str(mdir / "math.go")])
    bins["Go (single-core)"] = ([str(go_1c)], ct, go_1c.stat().st_size, "1T, wraps on overflow")

    bins["Python 3 (1T)"] = ([sys.executable, str(mdir / "bench_math.py")], None, (mdir / "bench_math.py").stat().st_size, "1T, arbitrary precision")

    # Multi-core / multi-threaded targets
    luma_mc = bdir / "luma_mc"
    ct = compile_cmd([str(LUMA), "build", "--release", str(mdir / "math.lm"), "-o", str(luma_mc)])
    bins["Luma MC (ovf ON)"] = ([str(luma_mc)], ct, luma_mc.stat().st_size, "auto-MT, overflow checks ON (default)")

    luma_mc_no = bdir / "luma_mc_no"
    ct = compile_cmd([str(LUMA), "build", "--release", "--no-overflow-checks", str(mdir / "math.lm"), "-o", str(luma_mc_no)])
    bins["Luma MC (ovf OFF)"] = ([str(luma_mc_no)], ct, luma_mc_no.stat().st_size, "auto-MT, --no-overflow-checks")

    c_mt = bdir / "c_mt"
    ct = compile_cmd(["gcc", "-O3", "-pthread", "-o", str(c_mt), str(mdir / "math_mt.c")])
    bins["C (gcc -O3 pthreads)"] = ([str(c_mt)], ct, c_mt.stat().st_size, "manual pthreads MT")

    rs_mt = bdir / "rs_mt"
    ct = compile_cmd(["rustc", "-C", "opt-level=3", "-o", str(rs_mt), str(mdir / "math_mt.rs")])
    bins["Rust (-O3 threads)"] = ([str(rs_mt)], ct, rs_mt.stat().st_size, "manual std::thread MT")

    go_mt = bdir / "go_mt"
    ct = compile_cmd(["go", "build", "-o", str(go_mt), str(mdir / "math_mt.go")])
    bins["Go (goroutines)"] = ([str(go_mt)], ct, go_mt.stat().st_size, "manual goroutines MT")

    bins["Python 3 (multiproc)"] = ([sys.executable, str(mdir / "math_mt.py")], None, (mdir / "math_mt.py").stat().st_size, "manual fork Pool")

    expected = (mdir / "expected.txt").read_text(encoding="ascii").strip()
    results: dict[str, dict] = {}
    for name, (cmd, ct, sz, note) in bins.items():
        n_iters = min(runs, 3) if "Python" in name else runs
        times: list[float] = []
        for _ in range(n_iters):
            el, rc, out, err = run_measured(cmd)
            if rc != 0:
                sys.exit(f"FAILED {name}: rc={rc} stderr={err}")
            check_output(name, out, expected)
            times.append(el * 1000.0)
        rss = measure_rss_kib(cmd)
        results[name] = {
            "min_ms": min(times),
            "med_ms": statistics.median(times),
            "compile_ms": (ct * 1000.0) if ct is not None else None,
            "size": sz,
            "rss_kib": rss,
            "note": note,
        }

    print(f"Verified identical output across all {len(bins)} builds:")
    for line in expected.splitlines():
        print(f"  {line}")

    print("\n--- Single-Core (1 thread) ---")
    print(f"{'Target':<24} | {'Median ms':>9} | {'Min ms':>8} | {'Compile ms':>10} | {'Size (B)':>10} | {'Peak RSS':>9} | Notes")
    print("-" * 106)
    for name in [
        "Luma 1C (ovf OFF)",
        "Luma 1C (ovf ON)",
        "C (gcc -O3)",
        "C (gcc -O3 -ftrapv)",
        "Rust (-O3)",
        "Rust (-O3 +ovf)",
        "Go (single-core)",
        "C (gcc -O0)",
        "Rust (debug)",
        "Python 3 (1T)",
    ]:
        r = results[name]
        ct_s = f"{r['compile_ms']:10.2f}" if r["compile_ms"] is not None else f"{'—':>10}"
        print(f"{name:<24} | {r['med_ms']:9.2f} | {r['min_ms']:8.2f} | {ct_s} | {r['size']:10,d} | {r['rss_kib']:6,d} KB | {r['note']}")

    print("\n--- Multi-Core / Multi-Threaded (all 32 HW threads available) ---")
    print(f"{'Target':<24} | {'Median ms':>9} | {'Min ms':>8} | {'Compile ms':>10} | {'Size (B)':>10} | {'Peak RSS':>9} | Notes")
    print("-" * 106)
    for name in [
        "Luma MC (ovf OFF)",
        "Luma MC (ovf ON)",
        "Go (goroutines)",
        "C (gcc -O3 pthreads)",
        "Rust (-O3 threads)",
        "Python 3 (multiproc)",
    ]:
        r = results[name]
        ct_s = f"{r['compile_ms']:10.2f}" if r["compile_ms"] is not None else f"{'—':>10}"
        print(f"{name:<24} | {r['med_ms']:9.2f} | {r['min_ms']:8.2f} | {ct_s} | {r['size']:10,d} | {r['rss_kib']:6,d} KB | {r['note']}")

    return results


def run_sort_bench(runs: int) -> dict[str, dict]:
    section("2. SORTING CORRECTNESS & SPEED (5 edge cases + 40 x 10,000 Hoare Quicksort + multiset checks)")
    sdir = ROOT / "sort"
    bdir = TMP / "sort"
    bdir.mkdir(parents=True, exist_ok=True)

    bins: dict[str, tuple[list[str], float | None, int, str]] = {}

    luma_rel = bdir / "luma_sort"
    ct = compile_cmd([str(LUMA), "build", "--release", str(sdir / "sort.lm"), "-o", str(luma_rel)])
    bins["Luma MC (ovf ON)"] = ([str(luma_rel)], ct, luma_rel.stat().st_size, "auto-MT, bounds + ovf checks ON")

    luma_rel_no = bdir / "luma_sort_no"
    ct = compile_cmd([str(LUMA), "build", "--release", "--no-overflow-checks", str(sdir / "sort.lm"), "-o", str(luma_rel_no)])
    bins["Luma MC (ovf OFF)"] = ([str(luma_rel_no)], ct, luma_rel_no.stat().st_size, "auto-MT, bounds ON, --no-ovf")

    luma_1c = bdir / "luma_sort_1c"
    ct = compile_cmd([str(LUMA), "build", "--release", "--single-core", str(sdir / "sort.lm"), "-o", str(luma_1c)])
    bins["Luma 1C (ovf ON)"] = ([str(luma_1c)], ct, luma_1c.stat().st_size, "1T, bounds + ovf checks ON")

    luma_1c_no = bdir / "luma_sort_1c_no"
    ct = compile_cmd([str(LUMA), "build", "--release", "--single-core", "--no-overflow-checks", str(sdir / "sort.lm"), "-o", str(luma_1c_no)])
    bins["Luma 1C (ovf OFF)"] = ([str(luma_1c_no)], ct, luma_1c_no.stat().st_size, "1T, bounds ON, --no-ovf")

    c_o3 = bdir / "c_sort_o3"
    ct = compile_cmd(["gcc", "-O3", "-o", str(c_o3), str(sdir / "sort.c")])
    bins["C (gcc -O3)"] = ([str(c_o3)], ct, c_o3.stat().st_size, "NO bounds/overflow checks")

    rs_o3 = bdir / "rs_sort_o3"
    ct = compile_cmd(["rustc", "-C", "opt-level=3", "-o", str(rs_o3), str(sdir / "sort.rs")])
    bins["Rust (-O3)"] = ([str(rs_o3)], ct, rs_o3.stat().st_size, "bounds checks ON")

    go_bin = bdir / "go_sort"
    ct = compile_cmd(["go", "build", "-o", str(go_bin), str(sdir / "sort.go")])
    bins["Go"] = ([str(go_bin)], ct, go_bin.stat().st_size, "bounds checks ON")

    bins["Python 3"] = ([sys.executable, str(sdir / "sort.py")], None, (sdir / "sort.py").stat().st_size, "bounds checks ON")

    expected = (sdir / "expected.txt").read_text(encoding="ascii").strip()
    results: dict[str, dict] = {}
    for name, (cmd, ct, sz, note) in bins.items():
        n_iters = min(runs, 3) if "Python" in name else runs
        times: list[float] = []
        for _ in range(n_iters):
            el, rc, out, err = run_measured(cmd)
            if rc != 0:
                sys.exit(f"FAILED {name}: rc={rc} stderr={err}")
            check_output(name, out, expected)
            times.append(el * 1000.0)
        rss = measure_rss_kib(cmd)
        results[name] = {
            "min_ms": min(times),
            "med_ms": statistics.median(times),
            "compile_ms": (ct * 1000.0) if ct is not None else None,
            "size": sz,
            "rss_kib": rss,
            "note": note,
        }

    print("Verified identical sorting & checksum output across all languages:")
    for line in expected.splitlines():
        print(f"  {line}")
    print()
    print(f"{'Target':<22} | {'Median ms':>9} | {'Min ms':>8} | {'Compile ms':>10} | {'Size (B)':>10} | {'Peak RSS':>9} | Notes")
    print("-" * 106)
    for name, r in results.items():
        ct_s = f"{r['compile_ms']:10.2f}" if r["compile_ms"] is not None else f"{'—':>10}"
        print(f"{name:<22} | {r['med_ms']:9.2f} | {r['min_ms']:8.2f} | {ct_s} | {r['size']:10,d} | {r['rss_kib']:6,d} KB | {r['note']}")

    return results


def probe_compile_run(src: Path, compile_args: list[str] | None, run_args: list[str]) -> tuple[str, str]:
    if compile_args is not None:
        cp = subprocess.run(compile_args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if cp.returncode != 0:
            first = (cp.stderr or cp.stdout).strip().splitlines()[0] if (cp.stderr or cp.stdout).strip() else "compile error"
            return "COMPILE_ERR", first[:80]
    _, rc, out, err = run_measured(run_args)
    if rc == 0:
        return "SILENT_OK", (out.strip().splitlines()[0] if out.strip() else "exit 0")[:60]
    first = (err.strip() or out.strip() or f"exit {rc}").splitlines()[0]
    return f"TRAP({rc})", first[:70]


def run_safety_and_mem_audit() -> tuple[list[tuple], dict[str, dict]]:
    section("3. MEMORY SAFETY, OVERFLOW, DIV0, SHIFT & MEMORY MANAGEMENT AUDIT")
    sdir = TMP / "safety"
    if sdir.exists():
        shutil.rmtree(sdir)
    sdir.mkdir(parents=True)

    # Probe 1: Signed i64 overflow (runtime dynamic)
    probes = []

    def add_case(label: str, lm: str, c: str, rs: str, go: str, py: str) -> None:
        d = sdir / re.sub(r"[^a-z0-9]+", "_", label.lower()).strip("_")
        d.mkdir(parents=True, exist_ok=True)
        flm, fc, frs, fgo, fpy = d / "p.lm", d / "p.c", d / "p.rs", d / "p.go", d / "p.py"
        flm.write_text(lm)
        fc.write_text(c)
        frs.write_text(rs)
        fgo.write_text(go)
        fpy.write_text(py)

        lm_dbg = probe_compile_run(flm, [str(LUMA), "build", str(flm), "-o", str(d / "lm_dbg")], [str(d / "lm_dbg")])
        lm_rel = probe_compile_run(flm, [str(LUMA), "build", "--release", str(flm), "-o", str(d / "lm_rel")], [str(d / "lm_rel")])
        lm_no = probe_compile_run(flm, [str(LUMA), "build", "--release", "--no-overflow-checks", str(flm), "-o", str(d / "lm_no")], [str(d / "lm_no")])
        c_o3 = probe_compile_run(fc, ["gcc", "-O3", "-o", str(d / "c_o3"), str(fc)], [str(d / "c_o3")])
        rs_dbg = probe_compile_run(frs, ["rustc", "-o", str(d / "rs_dbg"), str(frs)], [str(d / "rs_dbg")])
        rs_o3 = probe_compile_run(frs, ["rustc", "-C", "opt-level=3", "-o", str(d / "rs_o3"), str(frs)], [str(d / "rs_o3")])
        go_res = probe_compile_run(fgo, ["go", "build", "-o", str(d / "go_bin"), str(fgo)], [str(d / "go_bin")])
        py_res = probe_compile_run(fpy, None, [sys.executable, str(fpy)])
        probes.append((label, lm_dbg, lm_rel, lm_no, c_o3, rs_dbg, rs_o3, go_res, py_res))

    # 1. Signed i64 overflow
    add_case(
        "Signed overflow (i64.MAX+1)",
        "function add1(x: i64): i64 { return x + 1; }\nfunction main() { println(add1(i64.MAX)); }\n",
        "#include <stdio.h>\n#include <stdint.h>\n#include <limits.h>\n__attribute__((noinline)) int64_t add1(int64_t x){return x+1;}\nint main(void){printf(\"%lld\\n\",(long long)add1(INT64_MAX));}\n",
        "#[inline(never)] fn add1(x: i64) -> i64 { x + 1 }\nfn main() { println!(\"{}\", add1(i64::MAX)); }\n",
        "package main\nimport (\"fmt\"; \"math\")\n//go:noinline\nfunc add1(x int64) int64 { return x + 1 }\nfunc main(){ fmt.Println(add1(math.MaxInt64)) }\n",
        "x = (1 << 63) - 1\nprint(x + 1)\n",
    )

    # 2. Unsigned u8 overflow (200 + 100)
    add_case(
        "Unsigned overflow (u8 200+100)",
        "function addU8(a: u8, b: u8): u8 { return a + b; }\nfunction main() { println(addU8(200, 100)); }\n",
        "#include <stdio.h>\n#include <stdint.h>\n__attribute__((noinline)) uint8_t add_u8(uint8_t a, uint8_t b){return (uint8_t)(a+b);}\nint main(void){printf(\"%u\\n\", add_u8(200, 100));}\n",
        "#[inline(never)] fn add_u8(a: u8, b: u8) -> u8 { a + b }\nfn main() { println!(\"{}\", add_u8(200, 100)); }\n",
        "package main\nimport \"fmt\"\n//go:noinline\nfunc addU8(a, b uint8) uint8 { return a + b }\nfunc main(){ fmt.Println(addU8(200, 100)) }\n",
        "print(200 + 100)\n",
    )

    # 3. Runtime out-of-bounds array read
    add_case(
        "Runtime OOB index a[4]/len 4",
        "function pick(xs: readonly i64[], idx: i64): i64 { return xs[idx]; }\nfunction main() { const a = [10, 20, 30, 40]; println(pick(a, 4)); }\n",
        "#include <stdio.h>\n#include <stdint.h>\n__attribute__((noinline)) int64_t pick(const int64_t *a, int i){return a[i];}\nint main(void){int64_t a[4]={10,20,30,40}; printf(\"%lld\\n\",(long long)pick(a,4));}\n",
        "#[inline(never)] fn pick(a: &[i64], i: usize) -> i64 { a[i] }\nfn main() { let a = [10i64, 20, 30, 40]; println!(\"{}\", pick(&a, 4)); }\n",
        "package main\nimport \"fmt\"\n//go:noinline\nfunc pick(a []int64, i int) int64 { return a[i] }\nfunc main(){ a := []int64{10,20,30,40}; fmt.Println(pick(a, 4)) }\n",
        "a = [10, 20, 30, 40]\nprint(a[4])\n",
    )

    # 4. Compile-time constant OOB index
    add_case(
        "Compile-time OOB a[10]/len 4",
        "const a = [10, 20, 30, 40];\nprintln(a[10]);\n",
        "#include <stdio.h>\nint main(void){int a[4]={10,20,30,40}; printf(\"%d\\n\",a[10]);}\n",
        "fn main() { let a = [10, 20, 30, 40]; println!(\"{}\", a[10]); }\n",
        "package main\nimport \"fmt\"\nfunc main(){ a := [4]int{10,20,30,40}; fmt.Println(a[10]) }\n",
        "a = [10, 20, 30, 40]\nprint(a[10])\n",
    )

    # 5. Division by zero
    add_case(
        "Division by zero (10 / 0)",
        "function div(a: i64, b: i64): i64 { return a / b; }\nfunction main() { println(div(10, 0)); }\n",
        "#include <stdio.h>\n#include <stdint.h>\n__attribute__((noinline)) int64_t dv(int64_t a, int64_t b){return a/b;}\nint main(void){printf(\"%lld\\n\",(long long)dv(10,0));}\n",
        "#[inline(never)] fn dv(a: i64, b: i64) -> i64 { a / b }\nfn main() { println!(\"{}\", dv(10, 0)); }\n",
        "package main\nimport \"fmt\"\n//go:noinline\nfunc dv(a, b int64) int64 { return a / b }\nfunc main(){ fmt.Println(dv(10, 0)) }\n",
        "def dv(a, b): return a // b\nprint(dv(10, 0))\n",
    )

    # 6. Oversized shift (1 << 64)
    add_case(
        "Oversized shift (1 << 64)",
        "function sh(a: i64, b: i64): i64 { return a << b; }\nfunction main() { println(sh(1, 64)); }\n",
        "#include <stdio.h>\n#include <stdint.h>\n__attribute__((noinline)) int64_t sh(int64_t a, int b){return a << b;}\nint main(void){printf(\"%lld\\n\",(long long)sh(1,64));}\n",
        "#[inline(never)] fn sh(a: i64, b: u32) -> i64 { a << b }\nfn main() { println!(\"{}\", sh(1, 64)); }\n",
        "package main\nimport \"fmt\"\n//go:noinline\nfunc sh(a int64, b uint) int64 { return a << b }\nfunc main(){ fmt.Println(sh(1, 64)) }\n",
        "print(1 << 64)\n",
    )

    # 7. Immutable reassignment
    add_case(
        "Mutating immutable binding",
        "const x = 1;\nx = 2;\nprintln(x);\n",
        "#include <stdio.h>\nint main(void){const int x = 1; x = 2; printf(\"%d\\n\", x);}\n",
        "fn main() { let x = 1; x = 2; println!(\"{}\", x); }\n",
        "package main\nimport \"fmt\"\nfunc main(){ const x = 1; x = 2; fmt.Println(x) }\n",
        "x = 1\nx = 2\nprint(x)\n",
    )

    print(f"{'Check':<31} | {'Luma def':<11} | {'Luma -noovf':<11} | {'C (-O3)':<11} | {'Rust dbg':<11} | {'Rust -O3':<11} | {'Go':<11} | {'Python'}")
    print("-" * 118)
    for label, ld, lr, lno, co, rd, ro, go, py in probes:
        assert ld[0] == lr[0], f"Luma debug vs release mismatch on {label}: {ld} vs {lr}"
        print(f"{label:<31} | {lr[0]:<11} | {lno[0]:<11} | {co[0]:<11} | {rd[0]:<11} | {ro[0]:<11} | {go[0]:<11} | {py[0]}")

    # Also measure minimal Hello World binary size + Peak RSS across all 5 languages
    hdir = TMP / "hello"
    hdir.mkdir(parents=True, exist_ok=True)
    (hdir / "h.lm").write_text('println("hello");\n')
    (hdir / "h.c").write_text('#include <stdio.h>\nint main(void){puts("hello");return 0;}\n')
    (hdir / "h.rs").write_text('fn main(){println!("hello");}\n')
    (hdir / "h.go").write_text('package main\nimport "fmt"\nfunc main(){fmt.Println("hello")}\n')
    (hdir / "h.py").write_text('print("hello")\n')

    compile_cmd([str(LUMA), "build", "--release", str(hdir / "h.lm"), "-o", str(hdir / "h_luma")])
    compile_cmd(["gcc", "-O3", "-o", str(hdir / "h_c"), str(hdir / "h.c")])
    compile_cmd(["rustc", "-C", "opt-level=3", "-o", str(hdir / "h_rs"), str(hdir / "h.rs")])
    compile_cmd(["go", "build", "-o", str(hdir / "h_go"), str(hdir / "h.go")])

    hello_stats: dict[str, dict] = {}
    print("\n--- Minimal Binary Size & Peak RSS (Hello World) ---")
    print(f"{'Language':<16} | {'Binary Size':>12} | {'Peak RSS':>10} | {'Memory Model'}")
    print("-" * 92)
    models = [
        ("Luma (--release)", [str(hdir / "h_luma")], (hdir / "h_luma").stat().st_size, "Zero libc, zero GC, static stack/BSS"),
        ("C (gcc -O3)", [str(hdir / "h_c")], (hdir / "h_c").stat().st_size, "Manual malloc/free + glibc dynamic"),
        ("Rust (-O3)", [str(hdir / "h_rs")], (hdir / "h_rs").stat().st_size, "Ownership/borrow + std/glibc dynamic"),
        ("Go", [str(hdir / "h_go")], (hdir / "h_go").stat().st_size, "Static runtime + concurrent GC"),
        ("Python 3", [sys.executable, str(hdir / "h.py")], (hdir / "h.py").stat().st_size, "CPython VM + refcount + cyclic GC"),
    ]
    for name, cmd, sz, model in models:
        rss_vals = [measure_rss_kib(cmd) for _ in range(3)]
        med_rss = int(statistics.median(rss_vals))
        hello_stats[name] = {"size": sz, "rss_kib": med_rss, "model": model}
        print(f"{name:<16} | {sz:10,d} B | {med_rss:7,d} KB | {model}")

    return probes, hello_stats


def parse_client_line(line: str) -> dict[str, float]:
    out: dict[str, float] = {}
    for tok in line.strip().split():
        k, v = tok.split("=")
        out[k] = float(v)
    return out


def run_http_bench(reqs_seq: int, reqs_conc: int, runs: int, *, matched=False,
                   report=None, directory=TMP) -> dict[str, dict]:
    section(f"4. HTTP/1.1 & TCP/UDP NETWORK BENCHMARK (median of {runs} rounds, {reqs_seq} reqs @ 1 conn, {reqs_conc} reqs @ 8 conns)")
    hdir = ROOT / "http"
    bdir = directory / "http"
    bdir.mkdir(parents=True, exist_ok=True)

    # First verify Luma native TCP+UDP loopback correctness
    _, rc, out, err = run_measured([str(LUMA), str(REPO / "examples" / "net_tcp_udp_test.lm")])
    if rc != 0 or "PING_TCP_LUMA" not in out or "HELLO_UDP_LUMA" not in out:
        sys.exit(f"Luma TCP+UDP loopback test failed: rc={rc}\n{out}\n{err}")
    print("Luma TCP + UDP loopback correctness check: PASS (PING_TCP_LUMA / PONG_TCP_LUMA / HELLO_UDP_LUMA)")

    # Build fast C load client
    client = bdir / "client"
    compile_cmd(["gcc", "-O3", "-pthread", "-o", str(client), str(hdir / "client.c")])

    # Build servers
    luma_srv = bdir / "srv_luma"
    ct_lm = compile_cmd([str(LUMA), "build", "--release", str(hdir / "server.lm"), "-o", str(luma_srv)])
    luma_srv_1c = bdir / "srv_luma_1c"
    ct_lm_1c = compile_cmd([str(LUMA), "build", "--release", "--single-core", str(hdir / "server.lm"), "-o", str(luma_srv_1c)])
    c_srv = bdir / "srv_c"
    ct_c = compile_cmd(["gcc", "-O3", "-pthread", "-o", str(c_srv), str(hdir / "server.c")])
    c_final = bdir / "srv_c_final"
    ct_final = compile_cmd(["gcc", "-O3", "-pthread", "-DCOALESCE_CLOSE",
                            "-o", str(c_final), str(hdir / "server.c")])
    rs_srv = bdir / "srv_rs"
    ct_rs = compile_cmd(["rustc", "-C", "opt-level=3", "-o", str(rs_srv), str(hdir / "server.rs")])
    go_srv = bdir / "srv_go"
    rs_final = bdir / "srv_rs_coalesce"
    ct_rs_final = compile_cmd(["rustc", "-C", "opt-level=3", "--cfg", "coalesce",
                               "-o", str(rs_final), str(hdir / "server.rs")])
    if not matched:
        ct_go = compile_cmd(["go", "build", "-o", str(go_srv), str(hdir / "server.go")])

    workers = min(8, len(os.sched_getaffinity(0)))
    servers = [
        ("Luma (auto-MT net)", [str(luma_srv)], 18951, ct_lm, luma_srv.stat().st_size, f"auto-MT {workers}W zero-libc POSIX"),
        ("Luma (1C net)", [str(luma_srv_1c)], 18951, ct_lm_1c, luma_srv_1c.stat().st_size, "1-worker zero-libc POSIX"),
        (f"C ({workers}W pool)", [str(c_srv), "18952", str(workers)], 18952, ct_c, c_srv.stat().st_size, f"{workers}-worker POSIX sockets"),
        (f"Rust ({workers}W pool)", [str(rs_srv), "18953", str(workers)], 18953, ct_rs, rs_srv.stat().st_size, f"{workers}-worker std::net"),
        ("C (1-worker)", [str(c_srv), "18952"], 18952, ct_c, c_srv.stat().st_size, "1-worker POSIX sockets"),
        ("C (1-worker MSG_MORE)", [str(c_final), "18952"], 18952, ct_final,
         c_final.stat().st_size, "1-worker, coalesce final send with FIN"),
        ("Rust (1-worker)", [str(rs_srv), "18953"], 18953, ct_rs, rs_srv.stat().st_size, "1-worker std::net"),
        ("Rust (1-worker MSG_MORE)", [str(rs_final), "18953"], 18953, ct_rs_final,
         rs_final.stat().st_size, "1-worker, coalesce final send with FIN"),
        (f"C ({workers}W MSG_MORE)", [str(c_final), "18952", str(workers)], 18952,
         ct_final, c_final.stat().st_size, "shared listener with MSG_MORE"),
        (f"Rust ({workers}W MSG_MORE)", [str(rs_final), "18953", str(workers)], 18953,
         ct_rs_final, rs_final.stat().st_size, "shared listener with MSG_MORE"),
    ]
    if not matched:
        servers.extend([
            ("Go (1-worker)", [str(go_srv), "18954"], 18954, ct_go, go_srv.stat().st_size, "1-worker net.Listen"),
            ("Go (goroutines)", [str(go_srv), "18955", "--concurrent"], 18955, ct_go, go_srv.stat().st_size, "goroutine-per-conn"),
            ("Python 3 (socket)", [sys.executable, str(hdir / "server.py"), "18956"], 18956, None, (hdir / "server.py").stat().st_size, "1-worker socket"),
        ])

    def measure(port, requests, connections):
        cp = subprocess.run([str(client), str(port), str(requests), str(connections)],
                            capture_output=True, text=True, timeout=60)
        if cp.returncode:
            sys.exit(f"HTTP client failed on port {port}: {cp.stdout} {cp.stderr}")
        metrics = parse_client_line(cp.stdout)
        if metrics["ok"] != requests or metrics["errs"]:
            sys.exit(f"Invalid HTTP responses on port {port}: {cp.stdout}")
        return metrics

    # Rotate order to distribute thermal drift. Reopen the listening socket
    # for each sample so each implementation sees the same warmup.
    samples = {s[0]: [] for s in servers}
    for i in range(runs):
        offset = i % len(servers)
        for name, cmd, port, ct, size, note in servers[offset:] + servers[:offset]:
            proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL)
            try:
                if not wait_for_port(port) or proc.poll() is not None:
                    sys.exit(f"Server {name} did not listen on port {port}")
                measure(port, 200, 1)
                if name.startswith(("Luma ", "C ", "Rust ")):
                    expected = 1 if "1-worker" in name or "1C" in name else workers
                    threads = len(list(Path(f"/proc/{proc.pid}/task").iterdir()))
                    if threads != expected:
                        sys.exit(f"{name} started {threads} threads, expected {expected}")
                seq = measure(port, reqs_seq, 1)
                conc = measure(port, reqs_conc, 8)
                if proc.poll() is not None:
                    sys.exit(f"Server {name} exited before measurement completed")
                samples[name].append({
                    "seq_rps": seq["rps"], "seq_p50": seq["p50_us"], "seq_p99": seq["p99_us"],
                    "c8_rps": conc["rps"], "c8_p50": conc["p50_us"], "c8_p99": conc["p99_us"],
                    "rss_kib": read_vmhwm_kib(proc.pid),
                })
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()

    results = {}
    for name, _, _, ct, size, note in servers:
        rows = samples[name]
        entry = {k: statistics.median(row[k] for row in rows) for k in rows[0]}
        entry.update(size=size, compile_ms=ct * 1000.0 if ct is not None else None, note=note,
                     rss_kib=int(entry["rss_kib"]))
        results[name] = entry

    print()
    print(f"{'Server':<22} | {'1-conn req/s':>12} | {'p50 us':>7} | {'8-conn req/s':>12} | {'p99 us':>7} | {'Peak RSS':>9} | {'Size (B)':>10} | Notes")
    print("-" * 112)
    for name, r in results.items():
        print(
            f"{name:<22} | {r['seq_rps']:12,.0f} | {r['seq_p50']:7.1f} | {r['c8_rps']:12,.0f} | {r['c8_p99']:7.1f} | "
            f"{r['rss_kib']:6,d} KB | {r['size']:10,d} | {r['note']}"
        )

    if report:
        report.write_text(json.dumps(dict(system=platform.platform(), workers=workers,
                                          cpus=sorted(os.sched_getaffinity(0)),
                                          requests=[reqs_seq, reqs_conc], samples=samples,
                                          medians=results), indent=2) + "\n")
    return results


def run_algo_bench(runs: int) -> dict[str, dict]:
    section("2b. SYSTEMS ALGORITHMS (Sieve 20x60k, Binary Search 400k, SplitMix64 4M, 64x64 Matmul)")
    adir = ROOT / "algorithms"
    builds = [
        ("Luma (ovf ON)", [str(LUMA), "build", "--release", str(adir / "algo.lm"), "-o", str(TMP / "algo_luma_ovf")], [str(TMP / "algo_luma_ovf")], TMP / "algo_luma_ovf", "bounds + overflow ON (default)"),
        ("Luma (ovf OFF)", [str(LUMA), "build", "--release", "--no-overflow-checks", str(adir / "algo.lm"), "-o", str(TMP / "algo_luma_noovf")], [str(TMP / "algo_luma_noovf")], TMP / "algo_luma_noovf", "bounds ON, --no-overflow-checks"),
        ("C (gcc -O3)", ["gcc", "-O3", str(adir / "algo.c"), "-o", str(TMP / "algo_c")], [str(TMP / "algo_c")], TMP / "algo_c", "no bounds/overflow checks"),
        ("Rust (-O3)", ["rustc", "-C", "opt-level=3", str(adir / "algo.rs"), "-o", str(TMP / "algo_rs")], [str(TMP / "algo_rs")], TMP / "algo_rs", "bounds ON, overflow OFF"),
        ("Rust (-O3 +ovf)", ["rustc", "-C", "opt-level=3", "-C", "overflow-checks=on", str(adir / "algo.rs"), "-o", str(TMP / "algo_rs_ovf")], [str(TMP / "algo_rs_ovf")], TMP / "algo_rs_ovf", "bounds + overflow ON"),
        ("Go", ["go", "build", "-o", str(TMP / "algo_go"), str(adir / "algo.go")], [str(TMP / "algo_go")], TMP / "algo_go", "bounds ON, wraps on overflow"),
        ("Python 3", None, [sys.executable, str(adir / "algo.py")], adir / "algo.py", "interpreted"),
    ]
    results = {}
    expected = (adir / "expected.txt").read_text(encoding="ascii").strip()
    for name, ccmd, rcmd, bin_path, note in builds:
        ctime = compile_cmd(ccmd) * 1000.0 if ccmd else 0.0
        n_runs = min(runs, 3) if "Python" in name else runs
        times = []
        for _ in range(n_runs):
            sec, rc, stdout, stderr = run_measured(rcmd)
            if rc != 0:
                sys.exit(f"{name} failed (rc={rc}): {stderr}")
            check_output(name, stdout, expected)
            times.append(sec * 1000.0)
        rss = measure_rss_kib(rcmd)
        results[name] = {
            "median": statistics.median(times),
            "min": min(times),
            "compile_ms": ctime,
            "size": bin_path.stat().st_size,
            "rss_kib": rss,
            "note": note,
        }
    print(f"Verified identical algorithm checksum across all {len(results)} builds:")
    for line in expected.splitlines():
        print(f"  {line}")
    fastest = min(r["median"] for r in results.values())
    print(f"{'Target':<18} | {'Median ms':>9} | {'Min ms':>8} | {'vs Fast':>7} | {'Compile ms':>10} | {'Size (B)':>10} | {'Peak RSS':>9} | Notes")
    print("-" * 108)
    for name, r in sorted(results.items(), key=lambda kv: kv[1]["median"]):
        cstr = f"{r['compile_ms']:10.2f}" if r["compile_ms"] > 0 else f"{'—':>10}"
        print(
            f"{name:<18} | {r['median']:9.2f} | {r['min']:8.2f} | {r['median']/fastest:6.2f}x | "
            f"{cstr} | {r['size']:10,d} | {r['rss_kib']:6,d} KB | {r['note']}"
        )
    return results


def main() -> None:
    parser = argparse.ArgumentParser(description="Run full Luma cross-language benchmark & safety suite")
    parser.add_argument("-n", "--runs", type=int, default=5, help="Timed runs per benchmark (default: 5)")
    parser.add_argument("--http-reqs", type=int, default=5000, help="HTTP requests per mode (default: 5000)")
    parser.add_argument("--results", type=Path, help="save raw --only matched samples here")
    parser.add_argument("--seed", type=int, default=173, help="16-bit seed for --only matched")
    parser.add_argument("--clang", help="also test Clang for matched loops and radix sort")
    parser.add_argument("--tuned", action="store_true", help="add native and LTO loops and sort builds")
    parser.add_argument("--pgo", action="store_true", help="also train profiles for loops and sort")
    parser.add_argument("--only", choices=["all", "matched", "math", "sort", "algo", "safety", "logs", "files", "processing", "http"], default="all")
    args = parser.parse_args()
    if args.runs < 1 or args.http_reqs < 1:
        parser.error("runs and HTTP request counts must be positive")

    if not LUMA.exists():
        sys.exit(f"Luma compiler not found at {LUMA}. Run `make` first.")
    if args.only == "matched":
        if not 0 <= args.seed <= 65535:
            parser.error("use a 16-bit seed")
        if args.results:
            args.results.mkdir(parents=True, exist_ok=True)
        flags = ["-n", str(args.runs), "--seed", str(args.seed), "--luma", str(LUMA)]
        if args.clang:
            flags.extend(["--clang", args.clang])
        if args.tuned:
            flags.append("--tuned")
        if args.pgo:
            flags.append("--pgo")
        for name, script in (("loops", "loops/run.py"), ("radix", "sort/radix.py")):
            output = ["--json", args.results / (name + ".json")] if args.results else []
            subprocess.run([sys.executable, ROOT / script, *flags, *output], check=True)
        with tempfile.TemporaryDirectory() as temp:
            run_http_bench(args.http_reqs, args.http_reqs, args.runs, matched=True,
                           report=args.results / "http.json" if args.results else None,
                           directory=Path(temp))
        return
    if args.results or args.pgo or args.tuned or args.clang or args.seed != 173:
        parser.error("the additional build, seed and results options require --only matched")
    TMP.mkdir(parents=True, exist_ok=True)

    if args.only in ("all", "math"):
        run_math_bench(args.runs)
    if args.only in ("all", "sort"):
        run_sort_bench(args.runs)
    if args.only in ("all", "algo"):
        run_algo_bench(args.runs)
    if args.only in ("all", "safety"):
        run_safety_and_mem_audit()
    if args.only in ("all", "logs"):
        section("CSV LOG SUMMARY (startup, file I/O and parsing)")
        sys.stdout.flush()
        subprocess.run([sys.executable, str(ROOT / "logs" / "run.py"),
                        "--luma", str(LUMA), "-n", str(args.runs)], check=True)
    if args.only in ("all", "files"):
        section("FILE I/O (warm reads, overwrites and new files)")
        sys.stdout.flush()
        subprocess.run([sys.executable, str(ROOT / "files" / "run.py"),
                        "--luma", str(LUMA), "--rounds", str(args.runs)], check=True)
    if args.only in ("all", "processing"):
        section("VECTORS, JSON INTEGERS AND ASCII FOLDING (single-core)")
        sys.stdout.flush()
        subprocess.run([sys.executable, str(ROOT / "processing" / "run.py"),
                        "--luma", str(LUMA), "--rounds", str(args.runs)], check=True)
    if args.only in ("all", "http"):
        run_http_bench(args.http_reqs, args.http_reqs, args.runs)

    shutil.rmtree(TMP, ignore_errors=True)


if __name__ == "__main__":
    main()
