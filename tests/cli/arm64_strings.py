"""Exercise ARM64 string optimizations and compare with byte-level results."""

from pathlib import Path
import platform
import subprocess
import sys
import tempfile


def fold(text, seed):
    for byte in text.encode():
        seed = (seed * 3 + (byte + 32 if 65 <= byte <= 90 else byte)) & 127
    return seed


def check_hash(check):
    source = """function fold(text: str, seed: i64, first: i64, last: i64): i64 {
    let value = seed;
    for (const i of first..last) {
        let c = text[i] as i64;
        if (c >= 65 && c <= 90) { c += 32; }
        value = (value * 3 + c) & 127;
    }
    return value;
}
function main() {
"""

    def program(calls):
        return source + "".join(f"    println(fold({call}));\n" for call in calls) + "}\n"

    calls, expected = [], []
    for text in ("", "A", "AZ", "ABC", "@AZ[", "éAกz", "abcDEF123"):
        for seed in (0, -1, 2**31, -(2**40), (2**63 - 1 - 255) // 3):
            calls.append(f'"{text}", {seed}, 0, {len(text.encode())}')
            expected.append(str(fold(text, seed)))
    check(program(calls), expected, opcode="204540bc")

    # An invalid first index precedes overflow, which precedes a later
    # out-of-bounds access. The failing index can be greater than len.
    check(program(['"A", i64.MAX, 3, 4']), error="index 3, length 1")
    check(program(['"A", i64.MAX, -1, 0']), error="index -1, length 1")
    check(program(['"A", 7, 0, 2']), error="index 1, length 1")
    mul = program(['"ABCD", i64.MIN, 0, 4'])
    add = program(['"A", 3074457345618258602, 0, 2'])
    check(mul, error="integer overflow", column=24)
    check(add, error="integer overflow", column=28)
    check(mul.replace(" + c", " +% c"), error="integer overflow", column=24)
    check(add.replace(" * 3", " *% 3"), error="integer overflow", column=29)
    inputs = program(['"A", i64.MAX, 0, 0', '"ABCD", i64.MIN, 0, 4',
                      '"A", 3074457345618258602, 0, 1'])
    expected = [str(2**63 - 1), str(fold("ABCD", -(2**63))), "95"]
    check(inputs.replace(" * 3 + c", " *% 3 +% c"), expected)
    check(inputs, expected, unchecked=True)

    # The inner loop can overwrite x16. A constant used by the outer
    # loop must not be reused from that register across the scan.
    check("""function nested(text: str, seed: i64): i64 {
    let result = seed;
    for (const r of 0..25) {
        for (const i of 0..text.len()) {
            let c = text[i] as i64;
            if (c >= 65 && c <= 90) { c += 32; }
            result = (result * 17 + c) & 65535;
        }
        result += 65537;
    }
    return result;
}
function main() { println(nested("ABCD", 7)); }
""", ["114170"])


def check_byte_buffers(check):
    def folded(data, start, stop, a, b, offset, seed):
        source = f"""function fold(seed: i64): i64 {{
    let text: u8[{len(data)}] = {data};
    let result = seed;
    for (const i of {start}..{stop}) {{
        let c = text[i] as i64;
        if (c >= {a} && c <= {b}) {{ c += {offset}; }}
        result = (result * 17 + c) & 65535;
    }}
    return result;
}}
function main() {{ println(fold({seed})); }}
"""
        return source

    # Include all bytes, embedded NULs, unaligned starts and each tail length.
    data = [0] + list(range(256)) + [90, 91, 65]
    for a, b, offset in [(65, 90, 32), (0, 238, 17), (190, 240, 1000)]:
        for stop in range(257, 261):
            value = -1
            for byte in data[1:stop]:
                value = (value * 17 + byte + (offset if a <= byte <= b else 0)) & 65535
            check(folded(data, 1, stop, a, b, offset, -1), [str(value)],
                  opcode="204540bc" if b + offset <= 255 else "204540b8")

    check(folded([97, 65], 1, 1, 65, 90, 32, "i64.MAX"), [str(2**63 - 1)])
    check(folded([97, 65], 0, 2, 65, 90, 32, "i64.MAX"), error="integer overflow")
    check(folded([97, 65], 0, 3, 65, 90, 32, 0), error="index 2, length 2")

    def scan(data, initial=0, separator=44, *, start=1, end=None, value="n"):
        decl = f'str = "{data}"' if isinstance(data, str) else f"u8[{len(data)}] = {data}"
        if end is None:
            end = len(data)
        return f"""function scan(initial: i64) {{
    let text: {decl};
    let s = 1;
    let n = initial;
    for (const i of {start}..{end}) {{
        let c = text[i] as i64;
        if (c == {separator} || c == 93) {{ s = (s * 31 + {value}) & 255; {value} = 0; }}
        else {{ {value} = {value} * 10 + c - 48; }}
    }}
    println(s);
    println(n);
}}
function main() {{ scan({initial}); }}
"""

    for initial in (-1, 0, 2**59 - 1, 2**59):
        check(scan([0, 57], initial), ["1", str(initial * 10 + 9)], opcode="22154038")
    check(scan([0, 49, 50, 44, 53, 93, 0, 255], 0), ["58", "-273"], opcode="22154038")
    # A digit separator must take priority over decimal accumulation.
    for data in ([0, 49, 50, 49], "x121"):
        check(scan(data, separator=50), ["32", "1"])
    limit = (2**63 - 1) // 10
    for initial, byte, column in [("i64.MAX", 57, 22), (limit, 57, 27), (-limit, 0, 31)]:
        check(scan([0, byte], initial), error="integer overflow", line=8, column=column)

    # The byte temporary is reinitialized on every iteration. It cannot
    # double as the decimal accumulator across iterations.
    for data in ([0, 49, 44], "x1,"):
        check(scan(data, value="c"), ["75", "0"])

    check(scan("1,", start=0), ["32", "0"], opcode="22154038")
    check(scan("1,", start=4, end=4), ["1", "0"])
    check(scan("1,", start=4, end=5), error="index 4, length 2")
    check(scan("1,", start=-1), error="index -1, length 2")
    for text in ("1,", "12", "1x"):
        check(scan(text, start=0, end=5), error="index 2, length 2", line=6, column=17)
    check(scan("1,", "i64.MAX", start=0, end=5), error="integer overflow", line=8, column=22)


def main():
    native = platform.machine().lower() in ("arm64", "aarch64") and sys.platform in ("linux", "darwin")
    if not native:
        print("SKIP ARM64 execution requires a native ARM64 host")
        return
    target = "macos-arm64" if sys.platform == "darwin" else "linux-arm64"
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "strings.lm"
        binary = Path(tmp) / "strings"

        def check(source, expected=None, *, error=None, line=6, column=None, unchecked=False, opcode=None):
            path.write_text(source, encoding="utf-8")
            for flags in ([], ["--release"]):
                cmd = [sys.argv[1], "build", "--target", target, *flags, path, "-o", binary]
                if unchecked:
                    cmd.append("--no-overflow-checks")
                subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, timeout=20)
                if opcode:
                    # Post-indexed loads identify the SIMD, wide and decimal loops.
                    assert bytes.fromhex(opcode) in binary.read_bytes(), f"missing load {opcode}"
                result = subprocess.run([binary], text=True, capture_output=True, timeout=10)
                if error:
                    assert result.returncode == 101 and error in result.stderr, result
                    if column and not flags:
                        assert f"strings.lm:{line}:{column}" in result.stderr, result
                else:
                    assert result.returncode == 0, result
                    assert result.stdout.splitlines() == expected, (result.stdout, expected)

        check_hash(check)
        check_byte_buffers(check)


if __name__ == "__main__":
    main()
