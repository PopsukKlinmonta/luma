"""Compare Linux runtime checks in the assembly and self-hosted compilers."""

import argparse
from itertools import product
import operator
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RUNTIME = ROOT / "tests/runtime"
KINDS = (b"integer overflow", b"division by zero", b"shift amount out of range",
         b"index out of bounds")


def execute(compiler, source, work, flags):
    binary = work / "checked"
    binary.unlink(missing_ok=True)
    subprocess.run([compiler, "build", *flags, source.name, "-o", binary],
                   cwd=source.parent, stdout=subprocess.DEVNULL, check=True, timeout=20)
    return subprocess.run([binary], cwd=work,
                          stdin=subprocess.DEVNULL, capture_output=True, timeout=10)


def mixed_operators(full, compiler, work):
    # Use parameters to exercise runtime operations as well as literal folding
    # in the shared operator_precedence fixture. Inputs keep all divisors
    # positive and all shift counts in range.
    ops = {"|": (1, operator.or_), "^": (2, operator.xor), "&": (3, operator.and_),
           "<<": (4, operator.lshift), ">>": (4, operator.rshift),
           "+": (5, operator.add), "-": (5, operator.sub),
           "*": (6, operator.mul), "/": (6, operator.floordiv), "%": (6, operator.mod)}
    relations = {"<": operator.lt, "<=": operator.le, ">": operator.gt, ">=": operator.ge}
    expressions = []
    answers = []
    a, b, c = 22, 5, 2
    for left, right in product(ops, repeat=2):
        p, f = ops[left]
        q, g = ops[right]
        expressions.append(f"a {left} b {right} c")
        answers.append(g(f(a, b), c) if p >= q else f(a, g(b, c)))
    for left, eq, right in product(relations, ("==", "!="), relations):
        expressions.append(f"a {left} b {eq} c {right} c")
        same = relations[left](a, b) == relations[right](c, c)
        answers.append(same if eq == "==" else not same)

    source = work / "operators.lm"
    source.write_text("function test(a: i64, b: i64, c: i64) {\n" +
                      "".join(f"    println({expr});\n" for expr in expressions) +
                      f"}}\nfunction main() {{ test({a}, {b}, {c}); }}\n")
    expected = [str(v).lower().encode() for v in answers]
    for tool in ([full, compiler] if full else [compiler]):
        for flags in ([], ["--release"]):
            result = execute(tool, source, work, flags)
            assert result.returncode == 0 and not result.stderr, result
            for expr, actual, want in zip(expressions, result.stdout.splitlines(), expected, strict=True):
                assert actual == want, (tool, flags, expr, actual, want)
    print(f"Checked {len(expressions)} mixed operator expressions in debug and release")


def fixtures(full, compiler, work):
    count = 0
    for source in sorted(RUNTIME.glob("*.lm")):
        cases = re.findall(rb"^// expect-(error|release): (.+)$", source.read_bytes(), re.M)
        for profile, expected in cases:
            flags = ["--release"] if profile == b"release" else []
            reference = execute(full, source, work, flags) if full else None
            if reference:
                assert reference.returncode == 101 and expected in reference.stderr, (source, flags, reference)
            result = execute(compiler, source, work, flags)
            assert result.returncode == 101 and expected in result.stderr, (source, flags, result)
            if reference:
                assert result.stdout == reference.stdout, (source, flags, reference, result)
                assert result.stderr == reference.stderr, (source, flags, reference, result)
            count += 1
    assert count
    print(f"Matched runtime diagnostics and status for {count} debug/release cases")


def indexed_stores(compiler, work):
    source = work / "store.lm"
    for ty in ("u8", "i16", "u32", "i64"):
        for index, expected in (("i64.MIN", -9223372036854775808), ("1", 1), ("4294967296", 4294967296)):
            source.write_text(f"function value(): {ty} {{ println(42); return 7; }}\n"
                              f"function main() {{ let a: {ty}[1] = [3]; let i = {index}; a[i] = value(); }}\n")
            for flags in ([], ["--release"]):
                result = execute(compiler, source, work, flags)
                detail = f"index out of bounds (index {expected}, length 1)".encode()
                assert result.returncode == 101 and detail in result.stderr, (ty, index, flags, result)
                assert not result.stdout, (ty, index, flags, result)
    # A register-to-register slice copy still checks its destination first.
    # Exercise both invalid indices, a bad source alone, and valid reads.
    for ty in ("u8", "i64"):
        for left, right, expected in ((3, -2, (3, 1)), (0, -2, (-2, 2)), (0, 1, None)):
            source.write_text(f"""
function assign(a: {ty}[], b: {ty}[], i: i64, j: i64) {{ a[i] = b[j]; }}
function main() {{
    let a: {ty}[1] = [4];
    let b: {ty}[2] = [6, 8];
    assign(a, b, {left}, {right});
    println(a[0]);
}}
""")
            for flags in ([], ["--release"]):
                result = execute(compiler, source, work, flags)
                if expected is None:
                    assert (result.returncode, result.stdout) == (0, b"8\n"), (ty, flags, result)
                else:
                    detail = "index out of bounds (index %d, length %d)" % expected
                    assert result.returncode == 101 and detail.encode() in result.stderr, (ty, flags, result)
                    assert not result.stdout
    print("Checked store destinations before side effects for four element widths on native")


def locations(compiler, work):
    source = work / "location.lm"
    # The release inliner substitutes the checked constant index into relay.
    source.write_text(
        "function second(a: readonly i64[]): i64 { return a[1]; }\n"
        "function relay(a: readonly i64[]): i64 { return second(a); }\n"
        "function main() { let a = [5]; println(relay(a)); }\n")
    for flags, suffix in (([], "at location.lm:1:50"),
                          (["--release"], "in function 'second' (defined at location.lm:1)")):
        result = execute(compiler, source, work, flags)
        expected = f"error: index out of bounds (index 1, length 1) {suffix}\n".encode()
        assert (result.returncode, result.stderr) == (101, expected), (flags, result)
    # A large source forces an arena retry. Match the reference's line
    # and column saturation without carrying either into the error kind.
    source.write_text("\n" * 131074 + "function bad(n: i64) { let a = [1];\n" +
                      " " * 4100 + "println(a[n]); }\nfunction main() { bad(-1); }\n")
    for flags, suffix in (([], "at location.lm:131071:4095"),
                          (["--release"], "in function 'bad' (defined at location.lm:131071)")):
        result = execute(compiler, source, work, flags)
        expected = f"error: index out of bounds (index -1, length 1) {suffix}\n".encode()
        assert (result.returncode, result.stderr) == (101, expected), (flags, result)


def integers(compiler, work):
    source = work / "boundary.lm"
    checks = []
    for sign in ("i", "u"):
        for width in (8, 16, 32, 64):
            ty = f"{sign}{width}"
            checks.extend([
                (f"let x = {ty}.MAX; x += 1;", KINDS[0]),
                (f"let x = {ty}.MIN; x -= 1;", KINDS[0]),
                (f"let x = {ty}.MAX; println(x * 3);", KINDS[0]),
                (f"let x = {ty}.MAX; println(x << {width});", KINDS[2]),
                (f"let x = {ty}.MAX; let n = -1; println(x >> n);", KINDS[2]),
                (f"let x = {ty}.MAX; assert(x +% 1 == {ty}.MIN); "
                 f"assert({ty}.MIN -% 1 == x); assert(x *% x == 1);", None),
            ])
            if sign == "i":
                checks.append((f"let x = {ty}.MIN; println(-x);", KINDS[0]))
                checks.append((f"let x = {ty}.MIN; println(x / -1);", KINDS[0]))
    checks += [
        ("let a = [i64.MAX; 4]; a[1] += 1;", KINDS[0]),
        ("let x = 4611686018427387904; println(x * 3 -% x);", KINDS[0]),
        ("let x = u64.MAX; let y: u64 = 2; println(x * y);", KINDS[0]),
        ("let x = u64.MAX; x /= 3; assert(x == 6148914691236517205);", None),
        ("let x = u64.MAX; x %= 10; assert(x == 5);", None),
        ("let x: u8 = 255; assert((x << 1) == 254);", None),
        ("let x: u8 = 1; x >>= 8;", KINDS[2]),
        ("let x = i8.MIN; println(x + -(1));", KINDS[0]),
        ("let x = i8.MIN; assert(x +% -(1) == 127);", None),
        ("let x = u8.MAX; assert(x +% (-(-1)) == 0);", None),
        ("println(18446744073709551615 + 1);", KINDS[0]),
        ("println(1 + 18446744073709551615);", KINDS[0]),
    ]
    for body, expected in checks:
        source.write_text("function main() { " + body + " }\n")
        for flags in ([], ["--release"]):
            result = execute(compiler, source, work, flags)
            if expected:
                assert result.returncode == 101 and expected in result.stderr, (body, flags, result)
            else:
                assert result.returncode == 0 and not result.stderr, (body, flags, result)
    print(f"Passed {len(checks)} boundary cases in debug and release on native")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--full", type=Path, help="also compare exact stdout and stderr with the full compiler")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        mixed_operators(args.full and args.full.resolve(), args.compiler.resolve(), Path(tmp))
        fixtures(args.full and args.full.resolve(), args.compiler.resolve(), Path(tmp))
        locations(args.compiler.resolve(), Path(tmp))
        indexed_stores(args.compiler.resolve(), Path(tmp))
        integers(args.compiler.resolve(), Path(tmp))
