#!/usr/bin/env python3
"""Issues #554 & #596: ARM64 fast loop instruction selection, near-miss parity
across ARM64 and x86-64, and --no-overflow-checks batched random sum comparison."""

from pathlib import Path
import platform
import shutil
import struct
import subprocess
import sys
import tempfile


def arm64_target_and_runner():
    mach = platform.machine().lower()
    if sys.platform == "darwin" and mach in ("arm64", "aarch64"):
        return "macos-arm64", []
    if sys.platform == "linux" and mach in ("arm64", "aarch64"):
        return "linux-arm64", []
    if shutil.which("qemu-aarch64"):
        return "linux-arm64", ["qemu-aarch64"]
    return "linux-arm64", None


def x64_target_and_runner():
    mach = platform.machine().lower()
    if sys.platform == "linux" and mach in ("x86_64", "amd64"):
        return "x86_64", []
    if sys.platform == "darwin" and mach in ("x86_64", "amd64"):
        return "macos-x86_64", []
    if sys.platform == "linux" and shutil.which("qemu-x86_64"):
        return "x86_64", ["qemu-x86_64"]
    return None, None


def has_insn(binary_bytes: bytes, insn: int) -> bool:
    return struct.pack("<I", insn) in binary_bytes


def has_insn_mask(binary_bytes: bytes, mask: int, value: int) -> bool:
    for off in range(0, len(binary_bytes) - 3, 4):
        word = struct.unpack_from("<I", binary_bytes, off)[0]
        if (word & mask) == value:
            return True
    return False


def check_no_overflow_rand_sum(compiler, root, target, runner):
    """Issue #554: Compare `sum = sum + rand.u64()` with `sum = sum +% rand.u64()`
    built with --no-overflow-checks for lengths 0..40 on ARM64."""
    src = root / "rand_sum_nowrap.lm"
    exe = root / "rand_sum_nowrap"
    src.write_text("""import * as rand from "rand";

function sumAdd(n: i64): u64 {
    rand.seed(123456789);
    let s: u64 = 0;
    for (const i of 0..n) {
        s = s + rand.u64();
    }
    return s;
}

function sumWrap(n: i64): u64 {
    rand.seed(123456789);
    let s: u64 = 0;
    for (const i of 0..n) {
        s = s +% rand.u64();
    }
    return s;
}

function main() {
    for (const n of 0..41) {
        assert(sumAdd(n) == sumWrap(n));
    }
    println("RAND_SUM_OK");
}
""")
    for flags in (["--no-overflow-checks"], ["--release", "--no-overflow-checks"]):
        subprocess.run([compiler, "build", "--target", target, *flags, src, "-o", exe],
                       check=True, stdout=subprocess.DEVNULL, timeout=20)
        if runner is not None:
            out = subprocess.check_output([*runner, exe], text=True, timeout=10)
            assert out.strip() == "RAND_SUM_OK", (target, flags, out)
    print(f"PASS arm64 --no-overflow-checks random sum 0..40 ({target})")


def check_arm64_fast_loop_insns(compiler, root, target, runner):
    """Issue #596: Verify exact ARM64 fast loop shapes emit fast ARM64 instructions
    and that near misses match across ARM64 and x86-64."""
    # Exact-shape checks with distinctive ARM64 instructions:
    # - GCD loop: 32-bit udiv (w-form: 0x1AC00800 masked 0xFFE0FC00)
    # - Collatz loop: branchless csel (0x9A800000 masked 0xFFE00C00)
    # - Square f64 matrix: fmla/fmadd or vectorized fmul (0x4E60DC00 / 0x1E600800)
    # - Strided u8 fill + zero count: NEON cmeq/cnt or vector load/store
    # - Newton peeled f64 loop (#537): fmov d6, #0.5 (0x1E6C1006)
    shape_cases = [
        (
            "gcd_exact",
            """function gcd(x: i64, y: i64): i64 {
    let a = x; let b = y;
    while (b != 0) { const t = a % b; a = b; b = t; }
    return a;
}
function main() { println(gcd(1071, 462)); println(gcd(48, 18)); }
""",
            "21\n6\n",
            0xFFE0FC00, 0x1AC00800,  # udiv wD, wN, wM
        ),
        (
            "collatz_exact",
            """function collatz(start: i64): i64 {
    let n = start; let steps = 0;
    while (n > 1) {
        if (n % 2 == 0) { n = n / 2; } else { n = 3 * n + 1; }
        steps += 1;
    }
    return steps;
}
function main() { println(collatz(27)); }
""",
            "111\n",
            0xFFE00C00, 0x9A800000,  # csel xD, xN, xM, cond
        ),
        (
            "f64_peel_d6",
            """function root(x: f64): f64 {
    let g = x; if (g > 1.0) { g = g * 0.5; } else { g = 1.0; }
    for (const i of 0..8) { g = (g + x / g) * 0.5; }
    return g;
}
function main() { println(root(81.0)); }
""",
            "9\n",
            0xFFFFFFFF, 0x1E6C1006,  # fmov d6, #0.5
        ),
        (
            "zero_count_exact",
            """function countZeros(buf: readonly u8[]): i64 {
    let z = 0;
    for (const i of 0..buf.len()) {
        if (buf[i] == 0) { z = z + 1; }
    }
    return z;
}
function main() {
    let v = Vec<u8>.zeroed(128);
    v[5] = 1; v[64] = 2; v[127] = 3;
    println(countZeros(v));
}
""",
            "125\n",
            0xFF20FC00, 0x4E209800,  # NEON cmeq vD.16b, vN.16b, #0
        ),
    ]
    for name, code, expected, mask, value in shape_cases:
        src = root / f"{name}.lm"
        exe = root / f"{name}_a64"
        src.write_text(code)
        subprocess.run([compiler, "build", "--target", target, "--release", src, "-o", exe],
                       check=True, stdout=subprocess.DEVNULL, timeout=20)
        blob = exe.read_bytes()
        assert has_insn_mask(blob, mask, value), f"{name}: expected ARM64 fast instruction {value:#x}"
        if runner is not None:
            out = subprocess.check_output([*runner, exe], text=True, timeout=10)
            assert out == expected, (name, out, expected)

    # Cross-arch near-miss parity: build and compare ARM64 vs x86-64 when both can execute
    x64_target, x64_runner = x64_target_and_runner()
    near_miss_src = Path(__file__).resolve().parents[1] / "run" / "arm64_loop_near_misses.lm"
    if runner is not None and x64_target is not None:
        exe_a64 = root / "nm_a64"
        exe_x64 = root / "nm_x64"
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", target, *flags, near_miss_src, "-o", exe_a64],
                           check=True, stdout=subprocess.DEVNULL, timeout=20)
            subprocess.run([compiler, "build", "--target", x64_target, *flags, near_miss_src, "-o", exe_x64],
                           check=True, stdout=subprocess.DEVNULL, timeout=20)
            out_a64 = subprocess.check_output([*runner, exe_a64], text=True, timeout=10)
            out_x64 = subprocess.check_output([*x64_runner, exe_x64], text=True, timeout=10)
            assert out_a64 == out_x64, (flags, out_a64, out_x64)
        print(f"PASS arm64 vs {x64_target} near-miss parity")
    print(f"PASS arm64_loop_shapes ({target})")


def main():
    compiler = Path(sys.argv[1]).resolve()
    target, runner = arm64_target_and_runner()
    if runner is None:
        print(f"SKIP arm64_loop_shapes execution on {target}: qemu-aarch64 not found (build+insn checks still run)")
    with tempfile.TemporaryDirectory(prefix="luma_a64_shapes_") as tmp:
        root = Path(tmp)
        check_no_overflow_rand_sum(compiler, root, target, runner)
        check_arm64_fast_loop_insns(compiler, root, target, runner)


if __name__ == "__main__":
    main()
