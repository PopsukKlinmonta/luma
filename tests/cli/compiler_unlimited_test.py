#!/usr/bin/env python3
"""Stress-test all unlocked limits of the main Luma compiler (build/luma)."""

import errno
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
LUMA = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "build" / "luma"


def compile_and_run(src: str, name: str, tmp: Path, extra_args=None, runner=()) -> tuple[str, Path]:
    src_path = tmp / f"{name}.lm"
    bin_path = tmp / name
    src_path.write_text(src, encoding="utf-8")
    cmd = [str(LUMA), "build", str(src_path), "-o", str(bin_path)]
    if extra_args:
        cmd.extend(extra_args)
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        raise AssertionError(f"{name}: compile failed (rc={r.returncode}):\n{r.stdout}\n{r.stderr}")
    rr = subprocess.run([*runner, str(bin_path)], capture_output=True, text=True, timeout=30)
    if rr.returncode != 0:
        raise AssertionError(f"{name}: runtime failed (rc={rr.returncode}):\n{rr.stdout}\n{rr.stderr}")
    return rr.stdout, bin_path


def verify_macos_x64(src_path: Path, x64_bin: Path, expected: list[str], label: str):
    r = subprocess.run([str(LUMA), "build", str(src_path),
                        "--target", "macos-x86_64", "-o", str(x64_bin)],
                       capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, f"{label} macos-x86_64 compile failed:\n{r.stdout}\n{r.stderr}"
    if sys.platform == "darwin":
        try:
            rx = subprocess.run([str(x64_bin)], capture_output=True, text=True, timeout=30)
        except OSError as exc:
            if exc.errno == getattr(errno, "EBADARCH", 86):
                print(f"[SKIP] {label} — macOS x86_64 run skipped (Rosetta 2 unavailable)")
                print(f"[PASS] {label} — native run + macOS x86_64 build!")
                return
            raise
        if rx.returncode != 0:
            raise AssertionError(
                f"{label} macos-x86_64 runtime failed (rc={rx.returncode}):\n{rx.stdout}\n{rx.stderr}"
            )
        assert rx.stdout.strip().splitlines() == expected, (
            f"{label} macos-x86_64 mismatch: got {rx.stdout.strip().splitlines()}, expected {expected}"
        )
        print(f"[PASS] {label} — native and macOS x86_64 verified!")
        return
    print(f"[PASS] {label} — native run + macOS x86_64 build!")


def test_many_int_params(tmp: Path):
    # 12, 25, and 50 integer parameters + nested calls + recursion
    def make_sum_fn(n: int) -> str:
        params = ", ".join(f"p{i}: i64" for i in range(n))
        body = " + ".join(f"(p{i} * {i + 1})" for i in range(n))
        return f"function sum{n}({params}): i64 {{ return {body}; }}\n"

    def expected_sum(n: int) -> int:
        return sum((i + 1) * (i + 1) for i in range(n))

    src = (
        "function id(x: i64): i64 { return x; }\n"
        + make_sum_fn(12)
        + make_sum_fn(25)
        + make_sum_fn(50)
        + """
function rec10(d: i64, a1: i64, a2: i64, a3: i64, a4: i64, a5: i64, a6: i64, a7: i64, a8: i64, a9: i64): i64 {
    if (d <= 0) {
        return a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9;
    }
    return rec10(d - 1, a1 + 1, a2 + 1, a3 + 1, a4 + 1, a5 + 1, a6 + 1, a7 + 1, a8 + 1, a9 + 1);
}
function main() {
"""
        + f"    println(sum12({', '.join(str(i + 1) for i in range(12))}));\n"
        + f"    println(sum25({', '.join(f'id({i + 1})' for i in range(25))}));\n"
        + f"    println(sum50({', '.join(str(i + 1) for i in range(50))}));\n"
        + "    println(rec10(5, 1, 2, 3, 4, 5, 6, 7, 8, 9));\n"
        + "}\n"
    )
    out, _ = compile_and_run(src, "many_int_params", tmp)
    lines = out.strip().splitlines()
    exp_rec = sum(range(1, 10)) + 5 * 9
    expected = [str(expected_sum(12)), str(expected_sum(25)), str(expected_sum(50)), str(exp_rec)]
    assert lines == expected, f"many_int_params mismatch: got {lines}, expected {expected}"

    # Also verify x86_64 codegen builds cleanly (and execute via Rosetta 2 on macOS if available)
    verify_macos_x64(
        tmp / "many_int_params.lm",
        tmp / "many_int_params_x64",
        expected,
        "Unlimited int params (12, 25 nested, 50, recursive 10)",
    )


def test_many_mixed_f64_slice_sret_params(tmp: Path):
    # Test 16 f64 params + mixed i64/f64/str/slice splitting across x6 & spill + sret struct return!
    fparams = ", ".join(f"f{i}: f64" for i in range(16))
    fsum = " + ".join(f"f{i}" for i in range(16))
    fargs = ", ".join(f"{i + 1}.5" for i in range(16))
    src = f"""
struct Pair {{
    a: i64,
    b: i64,
}}

function sumF16({fparams}): f64 {{
    return {fsum};
}}

// is_sret takes x0; i1..i5 take x1..x5; sl1 takes x6 (ptr) + spill0 (len);
// f1..f8 take d0..d6 + spill1; s takes spill2; i6..i8 take spill3..spill5!
function megaMixed(
    i1: i64, i2: i64, i3: i64, i4: i64, i5: i64,
    sl1: readonly i64[],
    f1: f64, f2: f64, f3: f64, f4: f64, f5: f64, f6: f64, f7: f64, f8: f64,
    s: str,
    i6: i64, i7: i64, i8: i64,
    sl2: readonly i64[]
): Pair {{
    let acc = i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8;
    for (let k = 0; k < sl1.len(); k = k + 1) {{
        acc = acc + sl1[k];
    }}
    for (let k = 0; k < sl2.len(); k = k + 1) {{
        acc = acc + sl2[k];
    }}
    const fsum = f1 + f2 + f3 + f4 + f5 + f6 + f7 + f8;
    return Pair {{ a: acc + s.len(), b: fsum as i64 }};
}}

function main() {{
    const f16 = sumF16({fargs});
    println(f16 as i64);
    const a1: i64[3] = [100, 200, 300];
    let v2 = Vec<i64>.new();
    v2.push(7);
    v2.push(8);
    const p = megaMixed(
        1, 2, 3, 4, 5,
        a1,
        1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0,
        "hello!",
        6, 7, 8,
        v2
    );
    println(p.a);
    println(p.b);
}}
"""
    out, _ = compile_and_run(src, "many_mixed", tmp)
    lines = out.strip().splitlines()
    exp_f16 = int(sum(i + 1.5 for i in range(16)))
    exp_a = sum(range(1, 9)) + 600 + 15 + 6
    exp_b = sum(range(1, 9))
    expected = [str(exp_f16), str(exp_a), str(exp_b)]
    assert lines == expected, f"many_mixed mismatch: got {lines}, expected {expected}"

    # Verify x86_64 codegen too!
    verify_macos_x64(
        tmp / "many_mixed.lm",
        tmp / "many_mixed_x64",
        expected,
        "Mixed 16x f64 + split-slice + Vec->slice + str + sret",
    )


def test_10000_functions(tmp: Path):
    n = 10000
    parts = [f"function f0(x: i64): i64 {{ return x + 1; }}\n"]
    for i in range(1, n):
        parts.append(f"function f{i}(x: i64): i64 {{ return x + {i % 7}; }}\n")
    parts.append("function main() {\n    let s = 0;\n")
    for i in range(0, n, 10):
        parts.append(f"    s = s + f{i}(1);\n")
    parts.append("    println(s);\n}\n")
    out, _ = compile_and_run("".join(parts), "ten_k_fns", tmp)
    expected = sum((2 if i == 0 else 1 + (i % 7)) for i in range(0, n, 10))
    assert out.strip() == str(expected), f"10k fns mismatch: got {out.strip()}, expected {expected}"
    print(f"[PASS] 10,000 functions compiled & executed (sum={expected})!")


def test_large_arm64_binary_rodata_gt_1mb(tmp: Path):
    # Generate >1.2 MiB of reachable ARM64 machine code BEFORE .rodata, and print strings from both ends!
    # Previously failed past ±1 MiB because `adr` only had signed 21-bit offset.
    runner = ()
    flags = []
    if platform.machine().lower() not in ("arm64", "aarch64"):
        if not shutil.which("qemu-aarch64"):
            print("[SKIP] ARM64 rodata execution requires qemu-aarch64 on this host")
            return
        flags = ["--target", "linux-arm64"]
        runner = ("qemu-aarch64",)
    n_fns = 320
    parts = []
    for f in range(n_fns):
        body = ["    let a = x + 1; let b = x + 2;"]
        for k in range(80):
            body.append(f"    a = ((a + b) & 65535) + {(k * 37 + f) & 1023}; b = b ^ (a + {k});")
        body.append("    return a + b;")
        parts.append(f"function big{f}(x: i64): i64 {{\n" + "\n".join(body) + "\n}\n")
    parts.append('function main() {\n    println("START_RODATA_OK");\n    let s = 0;\n')
    for f in range(n_fns):
        parts.append(f"    s = s + big{f}({f});\n")
    parts.append('    if (s != 0) { println("END_RODATA_PAST_1MB_OK"); }\n}\n')
    out, bin_path = compile_and_run("".join(parts), "big_rodata_arm64", tmp, flags, runner)
    size = bin_path.stat().st_size
    lines = out.strip().splitlines()
    assert size > 1_100_000, f"Expected binary >1.1 MiB to test >1 MiB adrp+add, got {size} bytes"
    assert lines == ["START_RODATA_OK", "END_RODATA_PAST_1MB_OK"], f"rodata mismatch: {lines}"
    # Also verify Linux ARM64 (ARM Native) ELF64 cross-compile of >1 MiB adrp+add rodata binary!
    la64_bin = tmp / "big_rodata_linux_arm64"
    r = subprocess.run([str(LUMA), "build", str(tmp / "big_rodata_arm64.lm"),
                        "--target", "linux-arm64", "-o", str(la64_bin)],
                       capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, f"linux-arm64 >1 MiB compile failed:\n{r.stdout}\n{r.stderr}"
    la64_bytes = la64_bin.read_bytes()
    assert la64_bytes[:4] == b"\x7fELF" and la64_bytes[18] == 183 and len(la64_bytes) > 1_100_000
    print(f"[PASS] ARM64 rodata verified ({size:,} bytes executed, {len(la64_bytes):,} bytes Linux ELF)")


def test_large_source_gt_10mb(tmp: Path):
    padding = "// " + ("LumaUnlockedSourceArena0123456789" * 3) + "\n"
    repeats = (10 * 1024 * 1024) // len(padding) + 100
    src = (padding * repeats) + "function main() { println(987654321); }\n"
    assert len(src) > 10 * 1024 * 1024
    out, _ = compile_and_run(src, "src_10mb", tmp)
    assert out.strip() == "987654321", f"10MB source mismatch: {out!r}"
    print(f"[PASS] >10 MiB source file ({len(src):,} bytes) compiled & executed!")


def test_many_locals_fields_enums(tmp: Path):
    # 500 locals in one function + struct with 600 fields + enum with 600 variants
    sfields = "\n".join(f"    f{i}: i64," for i in range(600))
    evars = "\n".join(f"    V{i}," for i in range(600))
    inits = "\n".join(f"    let v{i} = {i + 1};" for i in range(500))
    vsum = " + ".join(f"v{i}" for i in range(500))
    s_inits = ", ".join(f"f{i}: {i}" for i in range(600))
    src = f"""
struct HugeStruct {{
{sfields}
}}

enum HugeEnum {{
{evars}
}}

function manyLocals(): i64 {{
{inits}
    return {vsum};
}}

function main() {{
    const hs = HugeStruct {{ {s_inits} }};
    const e = HugeEnum.V599;
    let ev = 0;
    if (e == HugeEnum.V599) {{ ev = 599; }}
    println(manyLocals());
    println(hs.f0 + hs.f599);
    println(ev);
}}
"""
    out, _ = compile_and_run(src, "many_locals_fields_enums", tmp)
    lines = out.strip().splitlines()
    exp = [str(500 * 501 // 2), "599", "599"]
    assert lines == exp, f"locals/fields/enums mismatch: got {lines}, expected {exp}"
    print("[PASS] 500 local vars + 600 struct fields + 600 enum variants verified!")


def test_many_switch_arms(tmp):
    # Every arm jumps to a common exit, including those beyond the old 1024 limit.
    cases = "".join(f"case {i}: y = {i + 1};\n" for i in range(1026))
    arms = "".join(f"{i} => {i + 1},\n" for i in range(1026))
    src = f"""
function choose(x: i64): i64 {{
    let y = 0;
    switch (x) {{ {cases} default: y = -1; }}
    return y;
}}
function value(x: i64): i64 {{
    return match (x) {{ {arms} _ => -1 }};
}}
function main() {{
    for (const i of 1023..1027) {{
        println(choose(i));
        println(value(i));
    }}
}}
"""
    targets = [([], ())]
    if sys.platform == "linux" and platform.machine() == "x86_64" and shutil.which("qemu-aarch64"):
        targets.append((["--target", "linux-arm64"], ("qemu-aarch64",)))
    for flags, runner in targets:
        for profile in ([], ["--release"]):
            out, _ = compile_and_run(src, "many_switch_arms", tmp, flags + profile, runner)
            assert out.splitlines() == ["1024", "1024", "1025", "1025", "1026", "1026", "-1", "-1"], out
    print("[PASS] Large switch and match arms join before the default")


def main():
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d)
        test_many_int_params(tmp)
        test_many_mixed_f64_slice_sret_params(tmp)
        test_10000_functions(tmp)
        test_large_arm64_binary_rodata_gt_1mb(tmp)
        test_large_source_gt_10mb(tmp)
        test_many_locals_fields_enums(tmp)
        test_many_switch_arms(tmp)
    print("\nALL 7 UNLOCKED COMPILER STRESS TESTS PASSED!")


if __name__ == "__main__":
    main()
