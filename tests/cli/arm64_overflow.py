"""Compare checked and unchecked ARM64 loop execution in both profiles."""

from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


TESTS = Path(__file__).resolve().parents[1]


def radix(check):
    hist = (TESTS / "runtime/hist_max.lm").read_text()
    scatter = (TESTS / "runtime/scatter_min.lm").read_text()
    for k in (2, 3):
        case = hist.replace("highBytes[2]", f"highBytes[{k}]")
        check(case, "6\n-9223372036854775808\n", location="10:9")
        case = case.replace("highBytes[", "lowBytes[", 1).replace("256 + 3", "256 + k")
        case = case.replace("println(lowBytes[3])", f"println(lowBytes[{k}])")
        check(case, "-9223372036854775808\n1\n", location="9:9")
    check(scatter, None, location="10:9")
    # A high index outside the second table must not mask low overflow.
    case = hist.replace("highBytes[2] =", "lowBytes[3] =").replace("k * 256 + 3", "65539")
    check(case, None, location="9:9")


def arithmetic(check):
    # The full compiler infers a u64 range index. Exercise the original
    # uncast XOR shape as well as the shared, explicitly typed fixture.
    wide = (TESTS / "runtime/overflow_affine_u64.lm").read_text()
    assert "(j as u64)" in wide
    check(wide.replace("(j as u64)", "j"), "220\n92\n", location="6:36")
    check("""function powMod(x: i64, e: i64): i64 {
    let base = x;
    let left = e;
    let acc = 1;
    while (left > 0) {
        if (left % 2 == 1) { acc = (acc * base) % 1000007; }
        base = (base * base) % 1000007;
        left = left / 2;
    }
    return acc;
}
function main() { println(powMod(5000000000, 5)); }""", "782573\n")
    check("""function firstFactor(number: i64, from: i64): i64 {
    let n = number;
    let d = from;
    while (d * d <= n) {
        if (n % d == 0) { break; }
        d += 1;
    }
    return d;
}
function main() { println(firstFactor(35, 4294967296)); }""", "4294967297\n")
    check("""function steps(from: i64): i64 {
    let n = from;
    let c = 0;
    while (n > 1) {
        if (n % 2 == 0) { n = n / 2; } else { n = 3 * n + 1; }
        c += 1;
    }
    return c;
}
function main() { println(steps(3074457345618258605)); }""", "1\n")
    count = """function blanks(row: u8[], from: i64): i64 {
    let n = from;
    for (const p of 0..row.len()) {
        if (row[p] == 0) { n += 1; }
    }
    return n;
}
function main() {
    let row = [0 as u8; 20];
    println(blanks(row, i64.MAX));
}"""
    for length in (15, 16, 20):
        check(count.replace("; 20]", f"; {length}]"), f"{-(1 << 63) + length - 1}\n")
    check("""function fill(buf: u8[], start: i64, last: i64, step: i64) {
    let m = start;
    while (m <= last) { buf[m] = 1; m = m + step; }
}
function main() {
    let buf = [0 as u8; 2];
    fill(buf, 1, 1, i64.MAX);
    println(buf[1]);
}""", None)


def main():
    native = platform.machine().lower() in ("arm64", "aarch64")
    target = "macos-arm64" if native and sys.platform == "darwin" else "linux-arm64"
    runner = [] if native else ["qemu-aarch64"]
    if runner and not shutil.which(runner[0]):
        print("SKIP ARM64 execution requires qemu-aarch64 or an ARM64 host")
        return
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "loop.lm"
        binary = Path(tmp) / "loop"

        def check(text, expected, location=None):
            source.write_text(text)
            for release in (False, True):
                for wrap in (False, True):
                    flags = ["--release"] if release else []
                    if wrap:
                        flags.append("--no-overflow-checks")
                    cmd = [sys.argv[1], "build", "--target", target, *flags, source, "-o", binary]
                    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, timeout=10)
                    run = subprocess.run([*runner, binary], capture_output=True, text=True, timeout=10)
                    log = run.stdout + run.stderr
                    if wrap and expected is not None:
                        assert run.returncode == 0 and log == expected, (text, flags, run)
                    else:
                        trap = "index out of bounds" if wrap else "integer overflow"
                        assert run.returncode == 101 and trap in log, (text, flags, run)
                        if location and not wrap and not release:
                            assert f"loop.lm:{location}" in log, (text, flags, run)

        radix(check)
        arithmetic(check)


if __name__ == "__main__":
    main()
