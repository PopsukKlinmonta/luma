"""Compare generated remainders to Python and exercise recycled Linux vectors."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def run(compiler, folder, flags, source, expected, runner=()):
    code = folder / "case.lm"
    exe = folder / "run"
    code.write_text(source)
    subprocess.run([compiler, "build", *flags, code, "-o", exe],
                   stdout=subprocess.DEVNULL, check=True, timeout=20)
    result = subprocess.run([*runner, exe], capture_output=True, timeout=10)
    if expected is None:
        assert result.returncode == 101 and b"integer overflow" in result.stderr, result
    else:
        assert result.returncode == 0 and result.stdout == expected, result


def residues():
    functions, calls, outputs = [], [], []
    for idx, (factor, divisor) in enumerate([
            (3, 7), (53, 65521), (211, 86028121), (511, 1024),
            (65537, 4294967297), (1, 1), (999983, 9223372036854775783)]):
        functions.append(f"""
function step{idx}(seed: i64): i64 {{
    let s = seed & 1048575;
    for (const i of 5..=105) {{
        s = (s * {factor} + i) % {divisor};
        s = (s ^ (s >> 3)) & 1048575;
    }}
    return s;
}}
""")
        for seed in (0, -1, 2, 1048574, 123456789):
            calls.append(f"println(step{idx}({seed}));")
            s = seed & 1048575
            for i in range(5, 106):
                s = (s * factor + i) % divisor
                s = (s ^ (s >> 3)) & 1048575
            outputs.append(f"{s}\n")
    return "".join(functions) + "function main() {\n" + "\n".join(calls) + "\n}", "".join(outputs).encode()


VECTORS = """
function fill(seed: i64) {
    let values = Vec<i64>.new();
    for (const i of 9..=65544) { values.push(i + seed); }
    assert(values.len() == 65536 && values[0] == 9 + seed && values[65535] == 65544 + seed);
    values.push(55);
    assert(values[65536] == 55);
}
function checkZeros(n: i64) {
    let bytes = Vec<u8>.zeroed(n);
    for (const i of 0..n) { assert(bytes[i] == 0); }
    bytes[0] = 91;
    bytes[n - 1] = 91;
    bytes.push(73);
    assert(bytes[n] == 73 && bytes[n - 1] == 91);
}
function main() {
    for (const j of 0..5) {
        fill(j);
        checkZeros(524288);
        checkZeros(262157);
        checkZeros(262157);
        checkZeros(524288);
    }
    let small = Vec<i16>.new();
    small.push(42);
    for (const i of 3..8200) { small.push(i as i16); }
    assert(small[0] == 42 && small[8197] == 8199);
    let empty = Vec<i64>.new();
    for (const i of 10..1) { empty.push(i); }
    assert(empty.len() == 0);
    println("ok");
}
"""


def recurrence(compiler, folder, flags, runner):
    # Include values on both sides of the unsigned fast-path guard,
    # a non-power-of-two divisor, a power of two and a high error bound.
    cases = [(31, 79, 1, 209), (17, 4096, 8, 209),
             (65535, 1000000007, 12, 209), (7, 97, 63, 209)]
    # Seed 1029 gives remainder 899 but state 1011 after xor. Stop
    # before, at and after the second checked trip permits fast entry.
    cases.extend((31, 1000, 3, n) for n in (1, 2, 3))
    for factor, divisor, shift, trips in cases:
        definition = f"""
function mix(seed: i64): i64 {{
    let state = seed;
    for (const i of 0..{trips}) {{
        state = (state * {factor} + i) % {divisor};
        state = state ^ (state >> {shift});
    }}
    return state;
}}
"""
        calls = []
        expected = []
        for seed in (0, -1, -9981, divisor - 1, divisor, divisor * 3, 1029):
            calls.append(f"println(mix({seed}));")
            state = seed
            for i in range(trips):
                x = state * factor + i
                state = (abs(x) % divisor) * (-1 if x < 0 else 1)
                state ^= state >> shift
            expected.append(f"{state}\n")
        source = definition + "function main() { " + " ".join(calls) + " }"
        run(compiler, folder, flags, source, "".join(expected).encode(), runner)
        run(compiler, folder, flags, definition +
            "function main() { println(mix(i64.MAX)); }", None, runner)


def check_seed_cost(compiler, folder):
    # #629. A shorter run keeps QEMU's trace small, while startup and
    # printing still account for well under 1% of the instruction count.
    trips = 20000
    counts = {}
    # Some QEMU builds lack a disassembler and dump a whole block as
    # one line. Force single-instruction blocks and trace each execution.
    help_text = subprocess.check_output(["qemu-aarch64", "-help"], timeout=10)
    step = "-one-insn-per-tb" if b"-one-insn-per-tb" in help_text else "-singlestep"
    trace = folder / "seed.trace"
    for seed in (12, 1000, 123456789, -5):
        source = f"""
function run(seed: i64): i64 {{
    let s = seed;
    for (const i of 0..{trips}) {{
        s = (s * 31 + i) % 1000;
        s = s ^ (s >> 3);
    }}
    return s;
}}
println(run({seed}));
"""
        state = seed
        for i in range(trips):
            x = state * 31 + i
            state = (abs(x) % 1000) * (-1 if x < 0 else 1)
            state ^= state >> 3
        run(compiler, folder, ["--release", "--target", "linux-arm64"],
            source, f"{state}\n".encode(),
            ["qemu-aarch64", step, "-d", "exec,nochain", "-D", trace])
        with trace.open("rb") as lines:
            counts[seed] = sum(line.startswith(b"Trace ") for line in lines)

    # The fast loop uses seven instructions per trip. Guard the absolute
    # budget as well, so falling back to division for every seed fails.
    assert min(counts.values()) >= 2 * trips, ("incomplete instruction trace", counts)
    assert max(counts.values()) * 100 <= min(counts.values()) * 105, counts
    assert max(counts.values()) * 100 <= 7 * trips * 105, counts
    print("PASS #629 ARM64 guest instructions by seed", counts)


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        if shutil.which("qemu-aarch64"):
            check_seed_cost(compiler, Path(tmp))
        for flags in ([], ["--release", "--single-core"]):
            recurrence(compiler, Path(tmp), flags, [])
            if shutil.which("qemu-aarch64"):
                recurrence(compiler, Path(tmp), [*flags, "--target", "linux-arm64"], ["qemu-aarch64"])
            run(compiler, Path(tmp), flags, *residues())
            run(compiler, Path(tmp), flags, VECTORS, b"ok\n")
            for x, factor, y in [("i64.MAX", 3, 1), ("i64.MAX / 3", 3, 5)]:
                run(compiler, Path(tmp), flags, f"""
function step(x: i64, y: i64): i64 {{ return (x * {factor} + y) % 97; }}
function main() {{ println(step({x}, {y})); }}
""", None)
            run(compiler, Path(tmp), flags, """
function step(x: i64, y: i64): i64 { return (x * 41 + y) % 17; }
function main() { println(step(-7, 3)); }
""", b"-12\n")
    print("PASS checked remainders, traps and recycled vector storage")


if __name__ == "__main__":
    main()
