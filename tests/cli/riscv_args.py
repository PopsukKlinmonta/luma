"""RV64 register limits, stack arguments and two-word slice parameters."""

from pathlib import Path
import subprocess
import sys
import tempfile


def check(compiler):
    # Include an offset outside the signed 12-bit load displacement.
    counts = (6, 7, 8, 9, 10, 17, 270)
    functions = []
    calls = []
    for count in counts:
        params = ", ".join(f"x{i}: i64" for i in range(count))
        args = ", ".join(str(i + 1) for i in range(count))
        indices = sorted({0, 5, count // 2, count - 1, min(7, count - 1), min(8, count - 1)})
        terms = " + ".join(f"{i + 1} * x{i}" for i in indices)
        functions.append(f"function sum{count}({params}): i64 {{ return {terms}; }}")
        calls.append(f"    println(3 + sum{count}({args}));")

    # The slice pointer is in a7. Its length and the last scalar are on the stack.
    functions.append("""
function split(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64,
               xs: readonly i64[], last: i64): i64 {
    return g + xs[xs.len() - 1] + last;
}
""")
    calls += [
        "    const xs = [10, 20, 30];",
        "    let total = 0;",
        "    for (const i of 0..10000) {",
        "        total += split(1, 2, 3, 4, 5, 6, 7, xs, sum9(1, 2, 3, 4, 5, 6, 7, 8, 9));",
        "    }",
        "    println(total);",
    ]
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "args.lm"
        binary = Path(tmp) / "args"
        source.write_text("\n".join([*functions, "function main() {", *calls, "}"]))
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", "riscv64", *flags, source, "-o", binary],
                           check=True, stdout=subprocess.DEVNULL)
    print("PASS riscv_args (riscv64 debug and release builds)")


if __name__ == "__main__":
    check(sys.argv[1])
