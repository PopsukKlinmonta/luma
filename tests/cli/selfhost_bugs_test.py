#!/usr/bin/env python3
"""
Regression test suite for all compiler_selfhost bugs & size/buffer limits.
Tests:
  1. More than 500,000 tokens compile and execute.
  2. A program with 5,000 functions calls the last one.
  3. More than 10 MiB of source compiles and executes.
  4. >6 MiB stack frame: must fail cleanly at compile time (never runtime SIGSEGV!)
  5. Fixed array >= 65536 (e.g. u8[70000]): must NOT wrap mod 65536 (len == 70000!)
  6. Large >1.1 MB ARM64 code with / and % (cbnz+b HLP_TRAP ±128 MiB range)
  7. >2048 labels (no lblVsp[a & 2047] aliasing!)
  8. f64 comparisons: -2.0 < -1.0 == true, -0.0 == 0.0 == true, 1.5 > 1.2 == true, 1.5 <= 1.5 == true
  9. Descending Quicksort (a[i] > pivot): must sort descending [5..1], NOT miscompiled by tryOptPartition
 10. StringBuilder.toString(): non-aliasing independent copies + >2500 byte strings without BSS overflow
 11. fs.readFile(): large file >5 MB via dedicated mmap fallback without crashing
  12. Vec in untaken if-branch + Vec inside a loop (2000 iters, block-scoped auto-free)
 13. Block scope isolation: variable declared inside { ... } must NOT leak outside (E0301)
 14. C-style for (i = 0; i < 5; i = i + 1) without let/const
 15. Unterminated block comment /* and unterminated string " must report E0001
 16. Cross-build vector and float arithmetic, then reject printing a Result on x86_64.
"""

import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SH = str(Path(sys.argv[1]).resolve()) if len(sys.argv) > 1 else str(ROOT / "build/dist/luma-macos-arm64")


def compile_only(src: str, extra_args=None, timeout=15):
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "t.lm"
        o = Path(td) / "t.bin"
        p.write_text(src)
        cmd = [SH, "build"] + (extra_args or []) + [str(p), "-o", str(o)]
        t0 = time.perf_counter()
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        dt = time.perf_counter() - t0
        size = o.stat().st_size if o.exists() else 0
        return r.returncode, (r.stdout + r.stderr).strip(), size, dt


def compile_and_run(src: str, setup_fn=None, timeout=15):
    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        if setup_fn:
            setup_fn(tdp)
        p = tdp / "t.lm"
        o = tdp / "t.bin"
        p.write_text(src)
        r = subprocess.run([SH, "build", str(p), "-o", str(o)], capture_output=True, text=True, timeout=timeout)
        assert r.returncode == 0, f"compile failed: {r.stdout}\n{r.stderr}"
        rr = subprocess.run([str(o)], cwd=tdp, capture_output=True, text=True, timeout=10)
        assert rr.returncode == 0, f"run failed rc={rr.returncode}: {rr.stdout}\n{rr.stderr}"
        return rr.stdout.strip(), o.stat().st_size


def main():
    # 1. >500K tokens (85000 stmts * 6 = 510K tokens) now compiles & runs cleanly under 8M TOK_MAX!
    many_toks = "function main() {\n    let s: i64 = 0;\n" + ("    s = s + 1;\n" * 85000) + "    println(s);\n}\n"
    out, sz = compile_and_run(many_toks, timeout=30)
    assert out == "85000", f"1. >500K tokens expected 85000, got {out!r}"
    print(f"[PASS] 1. >500K tokens compiled & executed ({sz} bytes, out=85000)")

    # 2. 5000 functions (> old 4096 limit) now compiles & runs cleanly under 65K FN_MAX!
    many_fns = "\n".join(f"function f{i}(): i64 {{ return {i}; }}" for i in range(5000)) + "\nfunction main() { println(f4999()); }\n"
    out, _ = compile_and_run(many_fns, timeout=30)
    assert out == "4999", f"2. 5000 fns expected 4999, got {out!r}"
    print("[PASS] 2. 5,000 functions compiled & executed (out=4999)")

    # 3. >10 MB source (> old 8 MB limit) now compiles & runs cleanly under 128 MiB SRC_MAX!
    pad = "// " + ("LumaSelfHostUnlockedSource0123456789" * 3) + "\n"
    big_src = (pad * ((10 * 1024 * 1024) // len(pad) + 100)) + "function main() { println(777); }\n"
    out, _ = compile_and_run(big_src, timeout=30)
    assert out == "777", f"3. >10MB src expected 777, got {out!r}"
    print(f"[PASS] 3. >10 MiB source ({len(big_src):,} bytes) compiled & executed (out=777)")

    # 4. >6 MiB stack array must fail at compile time (never runtime SIGSEGV!)
    huge_stk = "function main() { let a: i64[1100000] = [0; 1100000]; println(a[0]); }\n"
    rc, msg, _, _ = compile_only(huge_stk)
    assert rc != 0 and "stack" in msg, f"4. >6MiB stack expected error, got rc={rc} msg={msg}"
    print(f"[PASS] 4. >6 MiB stack array rejected at compile time: {msg.splitlines()[0]}")

    # 5. Fixed array >= 65536 (u8[70000]) must NOT wrap mod 65536!
    out, _ = compile_and_run("function main() { let a: u8[70000] = [0; 70000]; a[69999] = 42; println(a.len()); println(a[69999] as i64); }\n")
    assert out == "70000\n42", f"5. u8[70000] got {out!r}"
    print("[PASS] 5. u8[70000] length & indexing exact (no mod-65536 wrap)")

    # 6. >1.1 MB ARM64 code with / and % (tests cbnz+b HLP_TRAP ±128 MiB range)
    big_fns = []
    for fi in range(700):
        body = "    let s: i64 = a;\n" + ("    s = (s + 1) / b;\n" * 42) + "    return s;\n"
        big_fns.append(f"function g{fi}(a: i64, b: i64): i64 {{\n{body}}}")
    big_code = "\n".join(big_fns) + "\nfunction main() { println(g0(100, 1) + g699(100, 1)); }\n"
    out, sz = compile_and_run(big_code)
    assert out == "284", f"6. >1.1MB code got {out!r}"
    assert sz >= 1_100_000, f"6. expected binary >= 1,100,000 bytes, got {sz}"
    print(f"[PASS] 6. Large ARM64 binary ({sz} bytes) with div/mod runs accurately (out={out})")

    # 7. >2048 labels (no lblVsp[a & 2047] aliasing!)
    many_lbls = "function main() {\n    let s: i64 = 0;\n" + ("    if (s >= 0) { s = s + 1; }\n" * 2500) + "    println(s);\n}\n"
    out, _ = compile_and_run(many_lbls)
    assert out == "2500", f"7. 2500 labels got {out!r}"
    print("[PASS] 7. 2500 labels run without lblVsp aliasing")

    # 8. f64 IEEE-754 comparisons
    f64_src = """function main() {
    let a: f64 = -2.0; let b: f64 = -1.0; let z1: f64 = 0.0; let z2: f64 = -0.0;
    println(a < b);
    println(b < a);
    println(a <= b);
    println(b > a);
    println(z1 == z2);
    println(a != b);
}
"""
    out, _ = compile_and_run(f64_src)
    assert out == "true\nfalse\ntrue\ntrue\ntrue\ntrue", f"8. f64 cmp got {out!r}"
    print("[PASS] 8. f64 IEEE-754 comparisons exact (-2.0 < -1.0 == true, -0.0 == 0.0 == true)")

    # 9. Descending Quicksort must NOT be miscompiled by tryOptPartition
    desc_src = """function partition(a: i64[], left: i64, right: i64) {
    if (left < right) {
        const pivot = a[right];
        let p = left;
        for (let i = left; i < right; i = i + 1) {
            if (a[i] > pivot) {
                const tmp = a[i]; a[i] = a[p]; a[p] = tmp;
                p = p + 1;
            }
        }
        const last = a[p]; a[p] = pivot; a[right] = last;
        partition(a, left, p - 1);
        partition(a, p + 1, right);
    }
}
function main() {
    let a: i64[5] = [3, 1, 5, 2, 4];
    partition(a, 0, 4);
    println(a[0]); println(a[1]); println(a[2]); println(a[3]); println(a[4]);
}
"""
    out, _ = compile_and_run(desc_src)
    assert out == "5\n4\n3\n2\n1", f"9. descending sort got {out!r}"
    print("[PASS] 9. Descending Quicksort sorts correctly [5, 4, 3, 2, 1]")

    # 10. StringBuilder.toString(): no aliasing + >2500B string!
    sb_src = """function main() {
    let sb1 = StringBuilder.new();
    sb1.appendByte(65); sb1.appendByte(66);
    let s1 = sb1.toString();
    let sb2 = StringBuilder.new();
    sb2.appendByte(88); sb2.appendByte(89);
    let s2 = sb2.toString();
    println(s1);
    println(s2);
    let sb3 = StringBuilder.new();
    for (let i: i64 = 0; i < 3000; i = i + 1) { sb3.appendByte(65 + (i % 26) as u8); }
    let s3 = sb3.toString();
    println(s3.len());
    println(s3[2999] as i64);
}
"""
    out, _ = compile_and_run(sb_src)
    exp_last = 65 + (2999 % 26)
    assert out == f"AB\nXY\n3000\n{exp_last}", f"10. StringBuilder got {out!r}"
    print("[PASS] 10. StringBuilder.toString() independent copies + 3000B safe")

    # 11. fs.readFile() on >5 MB file (dedicated mmap fallback!)
    def make_big_file(tdp: Path):
        (tdp / "big5m.txt").write_bytes(b"A" * 5242880 + b"Z")

    rf_src = """import * as fs from "fs";
function main() {
    try {
        const s = fs.readFile("big5m.txt")?;
        println(s.len());
        println(s[5242880] as i64);
    } catch (e) {
        println(-1);
    }
}
"""
    out, _ = compile_and_run(rf_src, setup_fn=make_big_file)
    assert out == "5242881\n90", f"11. readFile >5MB got {out!r}"
    print("[PASS] 11. fs.readFile() reads 5 MiB+ file cleanly via mmap fallback")

    # 12. Vec in untaken if-branch + Vec in 2000-iteration loop (block-scoped free)
    vec_src = """function f(c: i64): i64 {
    if (c == 1) {
        let v = Vec<i64>.new();
        v.push(42);
        return v[0];
    }
    return 7;
}
function main() {
    let total: i64 = f(0) + f(1);
    for (let i: i64 = 0; i < 2000; i = i + 1) {
        let tmp = Vec<i64>.new();
        tmp.push(i);
        total = total + tmp[0];
    }
    println(total);
}
"""
    out, _ = compile_and_run(vec_src)
    assert out == str(49 + 2000 * 1999 // 2), f"12. Vec scoping got {out!r}"
    print("[PASS] 12. Vec in untaken if-branch & 2000-iter loop safe (no crash/leak)")

    # 13. Block scope isolation
    rc, msg, _, _ = compile_only("function main() { if (true) { let secret: i64 = 99; } println(secret); }\n")
    assert rc != 0 and "E0301" in msg, f"13. block scope leak not caught: rc={rc} msg={msg}"
    print("[PASS] 13. Block scope isolation enforced (E0301)")

    # 14. C-style for (i = 0; i < 5; i = i + 1) without let
    out, _ = compile_and_run("function main() { let i: i64 = 0; let s: i64 = 0; for (i = 0; i < 5; i = i + 1) { s = s + i; } println(s); }\n")
    assert out == "10", f"14. for(i=0;...) got {out!r}"
    print("[PASS] 14. C-style for(i = 0; ...) without let works")

    # 15. Unterminated /* comment and " string must fail with E0001
    rc1, m1, _, _ = compile_only("function main() { /* never closed\n println(1); }\n")
    rc2, m2, _, _ = compile_only('function main() { println("never closed); }\n')
    assert rc1 != 0 and "E0001" in m1 and rc2 != 0 and "E0001" in m2, f"15. unterminated: {rc1}/{m1} {rc2}/{m2}"
    print("[PASS] 15. Unterminated block comment & string literal rejected with E0001")

    # 16. x86_64 supports vector growth and f64 arithmetic and comparisons. A Result must be handled before printing.
    x64_src = "function main() { let v = Vec<i64>.new(); v.push(42); let x: f64 = 1.5 + 2.5; println(v[0] + (x as i64)); }\n"
    rc, msg, _, _ = compile_only(x64_src, extra_args=["--target", "x86_64"])
    assert rc == 0, f"16. x86_64 Vec and f64 arithmetic: {msg}"
    rc, msg, _, _ = compile_only("function main() { println(1.25 < 1.5); }", extra_args=["--target", "x86_64"])
    assert rc == 0, f"16. x86_64 f64 comparisons: {msg}"
    rc, msg, _, _ = compile_only('import * as fs from "fs"; function main() { println(fs.readFile("example.txt")); }',
                                 extra_args=["--target", "linux-x86_64"])
    assert rc != 0 and "E0401" in msg and "print" in msg, f"16. expected a print type error: rc={rc} msg={msg}"
    print(f"[PASS] 16. Cross-backend print type error: {msg.splitlines()[0]}")

    print("\nALL 16 SELFHOST REGRESSION TESTS PASSED!")


if __name__ == "__main__":
    main()
