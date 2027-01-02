"""Exercise slice argument validation and the lengths passed to callees."""

import argparse
import subprocess
import tempfile
from pathlib import Path


VALID = """import * as fs from "fs";
function main() {
    const src: u8[2] = [65, 66,];
    let dst: u8[2] = [0; 2];
    forward(((src)), dst);
    println(fs.writeBytes("bytes", dst, 9));
    let nums = [add(1, 2), add(3, 4),];
    println(total(nums));
    let narrow = [value(); 2];
    println(first(narrow));
    let x: i32 = 2 as i32;
    let y: i16 = 4 as i16;
    let sum = [x + x; 2];
    let product = [x * 3; 2];
    let bits = [(1 + x) << 1; 2];
    let mixed = [y | x; 2];
    let unary = [-x; 2];
    println(first(sum) + first(product) + first(bits) + first(mixed) + first(unary));
}
function value(): i32 { return 9 as i32; }
function first(a: readonly i32[]): i32 { return a[0]; }
function add(a: i64, b: i64): i64 { return a + b; }
function total(a: readonly i64[]): i64 { return a[0] + a[1] + a.len(); }
function size(a: readonly u8[]): i64 { return a.len(); }
function forward(a: readonly u8[], b: u8[]) {
    copy(a, add(size(a), 0), b);
}
function copy(a: readonly u8[], n: i64, b: u8[]) {
    println(n);
    b[0] = a[0];
    b[1] = a[1];
}
"""


def invalid_cases(full):
    sink = 'import * as fs from "fs"; function fill(a: u8[]) { fs.readBytes("in", a); }'
    for body, code in (
        ("let a = 1; fill(a);", "E0401"),
        ("let a: i64[2] = [0; 2]; fill(a);", "E0401"),
        ("const a: u8[2] = [0; 2]; fill(a);", "E0201"),
        ("let a: u8[2] = [0; 2]; fill(a[0]);", "E0401"),
        ("let a: u8[2] = [0; 2]; fill(a.len());", "E0401"),
        ("fill(missing);", "E0301"),
        ("let a: u8[0] = [0; 0];", "E0002"),
        ("let a: u8[16777216] = [0; 1];", "E0002"),
    ):
        yield sink + "function main() {" + body + "}", code
    for literal in ("[1]", "[1,]", "[1, 2, 3]", "[1; 1]", "[1; 3]", "[1; 0]", "[1; 65536]"):
        # The full parser rejects invalid repeat counts before comparing lengths.
        code = "E0002" if full and literal in ("[1; 0]", "[1; 65536]") else "E0401"
        yield "function main() { let a: u8[2] = " + literal + "; }", code
    for ty, code in (("readonly u8", "E0201"), ("i64", "E0401")):
        yield sink + f"function pass(a: {ty}[]) {{ fill(a); }} function main() {{}}", code
    yield "function f(a: i64[]) {} function main() { let a: i32[2] = [0; 2]; f(a); }", "E0401"
    yield "function f(a: i64[]) {} function main() { let x = 2 as i32; let a = [x + x; 2]; f(a); }", "E0401"
    yield "function main() { let x = 2 as i32; let y = 3 as u32; let a = [x + y; 2]; }", "E0401"
    yield "function main() { let x = 1 as u8; let a = [256 + x; 2]; }", "E0402"
    yield "function f(a: u8[2]) {} function main() {}", "E0401"


def late_slice(n, arg):
    params = "".join(f"x{i}: i64, " for i in range(n))
    return (f"function last({params}a: readonly u8[]) {{ println(a.len()); }}"
            f"function main() {{ let b: u8[2] = [0; 2]; last({'1, ' * n}{arg}); }}")


def test(compiler, root, target, runner):
    src, exe = root / "case.lm", root / "app"

    def compile_case(source, error=None):
        src.write_text(source)
        exe.unlink(missing_ok=True)
        for mode in ("check", "build"):
            cmd = [compiler, mode, "--target", target, src]
            if mode == "build":
                cmd.extend(["-o", exe])
            result = subprocess.run(cmd, cwd=root, timeout=10, capture_output=True, text=True)
            if error:
                assert result.returncode == 1 and not exe.exists(), (source, result)
                assert f"error[{error}]" in result.stdout + result.stderr, (source, result)
            else:
                assert result.returncode == 0, result

    def execute(expected):
        output = subprocess.check_output([*runner, exe], cwd=root, timeout=5)
        assert output.splitlines() == expected, (target, output)

    compile_case(VALID)
    execute([b"2", b"2", b"12", b"9", b"20"])
    assert (root / "bytes").read_bytes() == b"AB"
    (root / "bytes").unlink()
    for source, error in invalid_cases(target == "x86_64"):
        compile_case(source, error)
    for n in (30, 64):
        compile_case(late_slice(n, "1"), "E0401")
        compile_case(late_slice(n, "b"))
        execute([b"2"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--full", type=Path)
    parser.add_argument("--qemu", help="also run Linux ARM64 output with qemu-aarch64")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if args.full:
            test(args.full.resolve(), work, "x86_64", [])
        test(args.compiler.resolve(), work, "linux-x86_64", [])
        if args.qemu:
            test(args.compiler.resolve(), work, "linux-arm64", [args.qemu])
