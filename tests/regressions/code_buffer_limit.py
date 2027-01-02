#!/usr/bin/env python3
"""Machine code and read-only data buffer limits must fail with a named error
and leave no output file instead of overwriting adjacent compiler buffers.

Usage: code_buffer_limit.py LUMA
"""
import os
import platform
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

LUMA = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/luma")


def gen_cast_program(fns: int, path: Path) -> None:
    row = "  v = v" + " as u64 as f64" * 60 + ";\n"
    body = row * 80
    with path.open("w", encoding="utf-8") as o:
        o.write('function title(): void { println("first text of the program"); }\n')
        for i in range(fns):
            o.write(f"function step{i}(a: f64): f64 {{\n  let v = a;\n{body}  return v;\n}}\n")
        o.write('function main(): void {\n  title();\n  let t = 0.0;\n')
        o.writelines(f"  t = t + step{i}(2.0);\n" for i in range(fns))
        o.write('  println(t);\n  println("last text of the program");\n}\n')


def gen_single_huge_fn(path: Path) -> None:
    row = "  v = v" + " as u64 as f64" * 60 + ";\n"
    with path.open("w", encoding="utf-8") as o:
        o.write("function huge(a: f64): f64 {\n  let v = a;\n" + row * 56000 + "  return v;\n}\n")
        o.write("function main(): void { println(huge(2.0)); }\n")


def gen_rodata_overflow(path: Path) -> None:
    chunk = "B" * 60000
    with path.open("w", encoding="utf-8") as o:
        for i in range(30):
            o.write(f"struct T{i} {{ x: i64 }}\n")
        o.write("function sink(s: str): i64 { return s.len(); }\n")
        o.write("function emit_many<T>(x: T): i64 {\n  let n: i64 = 0;\n")
        for j in range(100):
            o.write(f'  n = n + sink("{j:03d}{chunk}");\n')
        o.write("  return n;\n}\n")
        o.write("function main(): void {\n  let t: i64 = 0;\n")
        for i in range(30):
            o.write(f"  t = t + emit_many<T{i}>(T{i} {{ x: {i} }});\n")
        o.write("  println(t);\n}\n")


def run_build(src: Path, out: Path, *extra: str) -> tuple[int, str]:
    p = subprocess.run(
        [LUMA, "build", str(src), "-o", str(out), *extra],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=120,
    )
    return p.returncode, p.stdout + p.stderr


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="luma_code_limit_") as tmp:
        d = Path(tmp)

        # 1. 700 functions (> 256 MiB x86-64 code): must fail naming the code size limit
        #    and leave no output file (debug and release).
        src700 = d / "big700.lm"
        gen_cast_program(700, src700)
        for flags in (("--target", "x86_64"), ("--target", "x86_64", "--release")):
            out = d / ("big700_" + ("rel" if "--release" in flags else "dbg"))
            code, text = run_build(src700, out, *flags)
            assert code == 1, f"expected exit 1 for 700 fns {flags}, got {code}: {text[:300]!r}"
            assert "256 MiB" in text and "code size limit" in text, f"missing limit error: {text[:300]!r}"
            assert not out.exists(), f"failed build left output file: {out}"
        src700.unlink()

        # 2. Single giant function (> 256 MiB): must stop cleanly with the same limit error.
        src_one = d / "one_huge.lm"
        gen_single_huge_fn(src_one)
        out_one = d / "one_huge"
        code, text = run_build(src_one, out_one, "--target", "x86_64")
        assert code == 1, f"expected exit 1 for single huge fn, got {code}: {text[:300]!r}"
        assert "256 MiB" in text and "code size limit" in text, f"missing limit error: {text[:300]!r}"
        assert not out_one.exists(), f"failed build left output file: {out_one}"
        src_one.unlink()

        # 3. 560 functions (< 256 MiB): must still build and run with expected output.
        src560 = d / "big560.lm"
        gen_cast_program(560, src560)
        out560 = d / "big560"
        want_out = "first text of the program\n1120\nlast text of the program\n"
        if sys.platform == "darwin":
            code, text = run_build(src560, out560, "--target", "macos-x86_64")
            assert code == 0, f"560 fns macos-x86_64 build failed ({code}): {text[:300]!r}"
            runner = ["arch", "-x86_64"] if platform.machine() == "arm64" and shutil.which("arch") else []
            r = subprocess.run([*runner, str(out560)], capture_output=True, text=True, timeout=120)
            assert r.returncode == 0 and r.stdout == want_out, f"560 fns run failed: rc={r.returncode} out={r.stdout!r}"
        else:
            code, text = run_build(src560, out560, "--target", "x86_64")
            assert code == 0, f"560 fns x86_64 build failed ({code}): {text[:300]!r}"
            if sys.platform.startswith("linux") and platform.machine() in ("x86_64", "amd64"):
                r = subprocess.run([str(out560)], capture_output=True, text=True, timeout=120)
                assert r.returncode == 0 and r.stdout == want_out, f"560 fns run failed: rc={r.returncode} out={r.stdout!r}"
        out560.unlink(missing_ok=True)
        src560.unlink()

        # 4. Read-only data (> 128 MiB): must fail naming the 128 MiB limit on x86_64 and ARM64.
        src_ro = d / "rodata_overflow.lm"
        gen_rodata_overflow(src_ro)
        for target in ("x86_64", "linux-arm64"):
            out_ro = d / f"ro_{target}"
            code, text = run_build(src_ro, out_ro, "--target", target)
            assert code == 1, f"expected exit 1 for rodata overflow ({target}), got {code}: {text[:300]!r}"
            assert "128 MiB" in text, f"missing 128 MiB rodata limit error ({target}): {text[:300]!r}"
            assert not out_ro.exists(), f"failed build left output file: {out_ro}"
        src_ro.unlink()

    print("PASS code and rodata buffer limits")


if __name__ == "__main__":
    main()
