#!/usr/bin/env python3
"""Verify nested inlining across the 64-call per-function budget boundary.

Generates functions with 1 to 80 nested helper calls (both even and odd leading
budget alignment, plus depth-3 chains and f64 helpers) and verifies that debug
and release builds produce the exact expected values with no clobbered scratch
registers.

Usage: inline_budget.py LUMA [TARGET [RUNNER...]]
"""
import subprocess
import sys
import tempfile
from pathlib import Path


def generate_source():
    lines = [
        "function twice(v: i64): i64 { return v + v; }",
        "function pack(hi: i64, lo: i64): i64 { const d = twice(lo); return hi * 1000 + d + lo; }",
        "function step2(hi: i64, lo: i64): i64 { return hi * 1000 + twice(lo) + lo; }",
        "function step3(hi: i64, lo: i64): i64 { return step2(hi, lo) + hi * 10 + lo; }",
        "function ftwice(v: f64): f64 { return v + v; }",
        "function fpack(hi: f64, lo: f64): f64 { const d = ftwice(lo); return hi * 1000.0 + d + lo; }",
    ]
    calls = []
    expected = []

    # 1..80 nested 2-level calls with 0 and 1 leading leaf calls (hits budget 63->64)
    for prefix in (0, 1):
        for n in range(1, 81):
            fname = f"c2_{prefix}_{n}"
            body = ["let s = 0;"]
            want = 0
            for _ in range(prefix):
                body.append("s = s + twice(1);")
                want += 2
            for i in range(1, n + 1):
                body.append(f"s = s + pack({i}, 7);")
                want += i * 1000 + 21
            body.append("println(s);")
            lines.append(f"function {fname}() {{\n    " + "\n    ".join(body) + "\n}")
            calls.append(f"    {fname}();")
            expected.append(str(want))

    # Nested 3-level calls (5 xRegs <= 6, genuinely inlined at depth 3) around budget boundary 62/63->64/65
    for prefix in (0, 1, 2):
        for n in (1, 2, 19, 20, 21, 22, 23, 24, 25):
            fname = f"c3_{prefix}_{n}"
            body = ["let s = 0;"]
            want = 0
            for _ in range(prefix):
                body.append("s = s + twice(1);")
                want += 2
            for i in range(1, n + 1):
                body.append(f"s = s + step3({i}, 7);")
                want += i * 1010 + 28
            body.append("println(s);")
            lines.append(f"function {fname}() {{\n    " + "\n    ".join(body) + "\n}")
            calls.append(f"    {fname}();")
            expected.append(str(want))

    # f64 nested 2-level calls around budget boundary (counts 30..36, prefix 0 and 1)
    for prefix in (0, 1):
        for n in range(30, 37):
            fname = f"cf_{prefix}_{n}"
            body = ["let s: f64 = 0.0;"]
            want = 0
            for _ in range(prefix):
                body.append("s = s + ftwice(1.0);")
                want += 2
            for i in range(1, n + 1):
                body.append(f"s = s + fpack({i}.0, 7.0);")
                want += i * 1000 + 21
            body.append("println(s as i64);")
            lines.append(f"function {fname}() {{\n    " + "\n    ".join(body) + "\n}")
            calls.append(f"    {fname}();")
            expected.append(str(want))

    lines.append("function main() {\n" + "\n".join(calls) + "\n}")
    return "\n".join(lines) + "\n", expected


def main():
    luma = str(Path(sys.argv[1]).resolve())
    target = sys.argv[2:3]
    runner = sys.argv[3:]
    source, want = generate_source()
    with tempfile.TemporaryDirectory(prefix="luma-inl-budget-") as d:
        src = Path(d, "budget_sweep.lm")
        src.write_text(source)
        for mode in ([], ["--release"]):
            out = Path(d, f"budget_sweep_{len(mode)}")
            cmd = [luma, "build", str(src), "-o", str(out), *(["--target", *target] if target else []), *mode]
            b = subprocess.run(cmd, capture_output=True, text=True)
            if b.returncode:
                sys.exit(f"inline_budget: build failed ({mode})\n{b.stdout}{b.stderr}"[:2000])
            r = subprocess.run([*runner, str(out)], capture_output=True, text=True, timeout=60)
            if r.returncode:
                sys.exit(f"inline_budget: run failed ({mode}, rc={r.returncode})\n{r.stderr}"[:2000])
            got = r.stdout.splitlines()
            if got != want:
                for idx, (g, w) in enumerate(zip(got, want)):
                    if g != w:
                        sys.exit(f"inline_budget: mismatch at case {idx} ({mode}): got {g!r}, want {w!r}")
                sys.exit(f"inline_budget: line count mismatch ({mode}): got {len(got)}, want {len(want)}")


if __name__ == "__main__":
    main()
