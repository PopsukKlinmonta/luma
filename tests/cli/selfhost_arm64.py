"""Exercise ARM64 emission on native Linux bootstrap hosts."""

from pathlib import Path
import platform
import struct
import subprocess
import sys
import tempfile


PROGRAM = """function main() {
    let value = 2147483647;
    println(value & 2147483647);
    println(-65537);
    println(100000 * 100000);
    println(1 << 40);
    println(((1 << 62) *% 4) == 0);
    println(((1 << 62) +% (1 << 62)) < 0);
    println(((1 << 63) -% 1) > 0);
}
"""
EXPECTED = b"2147483647\n-65537\n10000000000\n1099511627776\ntrue\ntrue\ntrue\n"
TESTS = Path(__file__).resolve().parents[1]
# Exercise the helpers that generate cursor guards on compact hosts too.
STRIDED = """function dot(row: i64, col: i64): i64 {
    let a = [0.0; 8];
    let b = [0.0; 128];
    for (const i of 0..8) { a[i] = (i + 1) as f64; }
    for (const i of 0..128) { b[i] = (i + 1) as f64; }
    let sum = 0.0;
    for (const k of 0..4) { sum += a[row * 4 + k] * b[k * 32 + col]; }
    return sum as i64;
}
function main() { println(dot(1, 31)); }
"""


def check_indexing(compiler, work):
    # Exercise a call below a live value, constant slice accessors, and
    # both sides of the 12-bit scaled load/store immediate limit.
    source = work / "index.lm"
    binary = work / "index"
    prefix = """function second(a: i64[]): i64 { return a[1]; }
function byteAt(a: u8[]): u8 { return a[1]; }
function index(): i64 { return 3; }
function write(a: i64[], n: i64, v: i64) { a[n] = v; }
function read(a: i64[], n: i64): i64 { return a[n]; }
function combine(a: i64[], b: u8[]): i64 { return second(a) + byteAt(b); }
function main() {
    let a: i64[4097] = [0; 4097];
    let b: u8[2] = [0; 2];
    a[1] = 41;
    b[1] = 255;
    a[index()] = 1 + second(a);
    a[4095] = read(a, 3);
    a[4096] = a[4095] + second(a);
    println(combine(a, b));
    println(a[4095]);
    println(a[4096]);
"""
    for extra in ("", "let tiny: i64[1] = [0; 1]; println(combine(tiny, b));",
                  "let tiny: u8[1] = [0; 1]; println(combine(a, tiny));",
                  "write(a, -1, 17);", "println(read(a, 4097));"):
        source.write_text(prefix + extra + "}\n")
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", *flags, "--target", "linux-arm64", source, "-o", binary],
                           check=True, timeout=15, stdout=subprocess.DEVNULL)
            result = subprocess.run([binary], capture_output=True, timeout=10)
            assert result.returncode == (101 if extra else 0), (extra, flags, result)
            assert result.stdout.splitlines()[:3] == [b"296", b"42", b"83"], (extra, flags, result)


def check_arithmetic(compiler, work):
    source = work / "checked.lm"
    binary = work / "checked"
    helpers = """function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function unsignedFib(n: u64): u64 {
    if (n <= 1) { return n; }
    return unsignedFib(n - 1) + unsignedFib(n - 2);
}
function product(a: i64, b: i64, c: i64): i64 { return a * b + c; }
function add(a: i64, b: i64, c: i64): i64 { return a *% b + c; }
function byteShift(x: u8, k: i64): u8 { return x ^ (x >> k); }
function append(mut bytes: Vec<u8>) {
    bytes[0] = 42;
    bytes.push(255);
}
"""
    success = """
    let words = [0; 2];
    unsafe {
        assert(addrOf(words[2]) - addrOf(words) == 16);
        memWrite16(addrOf(words[0]), 65535);
        memWrite32(addrOf(words[1]), 4294967295);
        assert(memRead16(addrOf(words[0])) == 65535);
        assert(memRead32(addrOf(words[1])) == 4294967295);
    }
    let bytes = Vec<u8>.zeroed(514);
    append(bytes);
    assert(bytes[0] == 42 && bytes[514] == 255);
    // Snapshots escaping a loop must survive reuse of the string arena.
    let saved = Vec<str>.new();
    let builder = StringBuilder.new();
    for (let i = 0; i < 3; i += 1) {
        builder.appendByte((65 + i) as u8);
        saved.push(builder.toString());
    }
    assert(saved[0] == "A" && saved[1] == "AB" && saved[2] == "ABC");
    let i = 0;
    let total = 0;
    while (i < 120) {
        i += 1;
        const t = "n" + i.toString();
        if (i % 2 == 0) { continue; }
        total += t.len();
    }
    assert(total == 185);
    assert(byteShift(255, 7) == 254);
    assert(i64.MIN % -1 == 0);
    assert(u64.MAX / 3 == 6148914691236517205);
    assert(fib(92) == 7540113804746346429);
"""
    overflow = b"integer overflow"
    shift = b"shift amount out of range"
    for flags in ([], ["--release"]):
        def run(src):
            subprocess.run([compiler, "build", *flags, "--target", "linux-arm64", src, "-o", binary],
                           check=True, timeout=15, stdout=subprocess.DEVNULL)
            return subprocess.run([binary], capture_output=True, timeout=10)

        for case in ("int_types", "unsigned_math", "u64_u8_ops", "rand_reduction", "ascii_case",
                     "vec_sum", "vec_append"):
            src = TESTS / "run" / (case + ".lm")
            result = run(src)
            assert result.returncode == 0 and result.stdout == src.with_suffix(".out").read_bytes(), (src, flags, result)

        # Both stages of a multiply-add can trap even if one stage wraps.
        for body, error in (
            (success, b""),
            ("println(product(4611686018427387904, 2, -1));", overflow),
            ("println(add(i64.MAX, 1, 1));", overflow),
            ("println(fib(93));", overflow),
            ("println(unsignedFib(u64.MAX));", overflow),
            ("let x: i8 = -128; println(-x);", overflow),
            ("let x: i16 = -32768; println(x / -1);", overflow),
            ("let x: u32 = 65536; x *= x;", overflow),
            ("let x: u64 = u64.MAX; x *= 2;", overflow),
            ("println(byteShift(1, 8));", shift),
            ("println(byteShift(1, -1));", shift),
            ("let xs = [0; 2]; unsafe { println(addrOf(xs[3])); }", b"index out of bounds"),
        ):
            source.write_text(helpers + "function main() {" + body + "}\n")
            result = run(source)
            assert result.returncode == (101 if error else 0) and error in result.stderr, (body, flags, result)


def check(dist, work):
    mach = platform.machine().lower()
    is_arm64 = sys.platform == "linux" and mach in ("aarch64", "arm64")
    arch = "arm64" if mach in ("aarch64", "arm64") else "x86_64"
    compiler = dist / f"luma-linux-{arch}"
    if is_arm64:
        check_indexing(compiler, work)
        check_arithmetic(compiler, work)
    source = work / "wide.lm"
    source.write_text(PROGRAM)
    dot = work / "dot.lm"
    dot.write_text(STRIDED)
    for target in ("linux-arm64", "macos-arm64", "windows-arm64"):
        binary = work / f"{arch}-{target}"
        subprocess.run([compiler, "build", "--target", target, source, "-o", binary],
                       check=True, timeout=15, stdout=subprocess.DEVNULL)
        data = binary.read_bytes()
        if target == "linux-arm64":
            assert data[:4] == b"\x7fELF" and struct.unpack_from("<H", data, 18)[0] == 183, (arch, target, data[:20])
            if is_arm64:
                output = subprocess.check_output([binary], timeout=10)
                assert output == EXPECTED, (arch, output)
        elif target == "macos-arm64":
            assert struct.unpack_from("<II", data) == (0xFEEDFACF, 0x0100000C), (arch, target, data[:8])
        else:
            offset, = struct.unpack_from("<I", data, 60)
            assert data[:2] == b"MZ" and data[offset:offset + 6] == b"PE\0\0\x64\xaa", (arch, target, data[:2], data[offset:offset + 6])
    binary = work / f"{arch}-dot"
    subprocess.run([compiler, "build", "--release", "--target", "linux-arm64", dot, "-o", binary],
                   check=True, timeout=15, stdout=subprocess.DEVNULL)
    if is_arm64:
        output = subprocess.check_output([binary], timeout=10)
        assert output == b"2240\n", (arch, output)
    for case in ("selfhost/arm64_loops", "run/contextual_names", "run/expression_calls"):
        src = TESTS / (case + ".lm")
        binary = work / f"{arch}-{src.stem}"
        subprocess.run([compiler, "build", "--target", "linux-arm64", src, "-o", binary],
                       check=True, timeout=15, stdout=subprocess.DEVNULL)
        if is_arm64:
            output = subprocess.check_output([binary], timeout=10)
            assert output == src.with_suffix(".out").read_bytes(), (arch, case, output)
    print(f"PASS linux-{arch} bootstrap built all three ARM64 targets")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
