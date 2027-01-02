"""Equivalent ASCII bounds should select the same x86-64 vector loop."""

import subprocess as sp
import sys
import tempfile
from pathlib import Path


HASH = """
import * as fs from "fs";
function load(): str {
    try { return fs.readFile("data")?; } catch (e) { panic("read failed"); }
}
function hash(text: str, seed: i64): i64 {
    let s = seed;
    for (const i of 0..261) {
        let c = (text[i] as i64);
        if (CONDITION) { c += 32; }
        s = (((s * 31) + c) & 16777215);
    }
    return s;
}
println(hash(load(), 7));
"""

GUARDS = """
function side(): i64 { println("called"); return 80; }
function check(x: i64, y: i64) {
    if ((90 >= x) && (65 <= y)) { println("mixed"); }
    if ((x <= 90) && (side() >= 65)) { println("side"); }
    if ((x <= 90) && (x >= 91)) { println("empty"); }
    if ((65 <= x) && (66 > x)) { println("exact"); }
    if ((x > 2147483647) && (x <= 2147483649)) { println("high"); }
    if ((x < -2147483648) && (x >= -2147483650)) { println("low"); }
}
check(65, 0);
check(91, 70);
check(2147483648, 0);
check(-2147483649, 70);
"""


def main():
    luma = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        binary = folder / "app"

        def run(source, flags):
            (folder / "test.lm").write_text(source)
            sp.run([luma, "build", *flags, "test.lm", "-o", "app"], cwd=tmp,
                   stdout=sp.DEVNULL, check=True)
            return sp.check_output([binary], cwd=tmp, timeout=5)

        # Include every non-NUL byte, both boundaries, adjacent bytes and a scalar tail.
        data = bytes(range(1, 256)) + b"@AZ[a!"
        (folder / "data").write_bytes(data)
        value = 7
        for byte in data.lower():
            value = (value * 31 + byte) & 16777215
        for condition in [
            "(c >= 65) && (c <= 90)", "(c <= 90) && (c >= 65)",
            "(65 <= c) && (90 >= c)", "(91 > c) && (64 < c)",
            "(c < 91) && (65 <= c)", "(c > 64) && (90 >= c)",
        ]:
            result = run(HASH.replace("CONDITION", condition), ["--release", "--single-core"])
            assert result == f"{value}\n".encode(), (condition, result, value)
            # PMADDWD combines adjacent terms in the SSE2 polynomial hash.
            assert b"\x66\x0f\xf5" in binary.read_bytes(), condition
        for flags in [[], ["--release"], ["--release", "--single-core"]]:
            output = run(GUARDS, flags)
            assert output == b"called\nside\nexact\nhigh\nmixed\ncalled\nside\nlow\n", output


if __name__ == "__main__":
    main()
