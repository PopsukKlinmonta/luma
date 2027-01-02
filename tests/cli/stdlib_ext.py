"""Compare generated Linux programs with standard-library reference results."""

import hashlib
import hmac
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check_program(compiler, root, name, source, expected):
    path = root / f"{name}.lm"
    path.write_text(source, encoding="utf-8")
    targets = [("x86_64", [])]
    if shutil.which("qemu-aarch64"):
        targets.append(("linux-arm64", ["qemu-aarch64"]))
    for target, runner in targets:
        binary = root / target
        for flags in ([], ["--release"]):
            cmd = [compiler, "build", "--target", target, *flags, path, "-o", binary]
            subprocess.run(cmd, check=True, timeout=30, stdout=subprocess.DEVNULL)
            result = subprocess.run([*runner, binary], capture_output=True, timeout=10)
            label = f"{name} {target} {flags}"
            if result.returncode:
                raise AssertionError(f"{label}: exit {result.returncode}: {result.stderr!r}")
            actual = result.stdout.decode().splitlines()
            for i, (got, want) in enumerate(zip(actual, expected)):
                if got != want:
                    raise AssertionError(f"{label} output {i}: {got!r}, expected {want!r}")
            if len(actual) != len(expected):
                raise AssertionError(f"{label}: {len(actual)} lines, expected {len(expected)}")
            print(f"PASS {label}: {len(expected)} results")


def hashes(compiler, root):
    lines = [
        'import * as crypto from "crypto";',
        'function second(n: i64, value: str): str { return value; }',
        'function main() {',
        # The first argument is still on the stack during the nested call.
        '    println(second(1, crypto.sha256("abc")));',
    ]
    expected = [hashlib.sha256(b"abc").hexdigest()]
    for size in (0, 1, 3, 55, 56, 63, 64, 65, 119, 120, 128, 193):
        text = ("abcdef0123456789" * 13)[:size]
        for algorithm in ("sha256", "md5"):
            lines.append(f"    println(crypto.{algorithm}({json.dumps(text)}));")
            expected.append(hashlib.new(algorithm, text.encode()).hexdigest())
    for key, text in (("", ""), ("key", "abc"), ("k" * 65, "x" * 56), ("key", "y" * 130)):
        lines.append(f"    println(crypto.hmacSha256({json.dumps(key)}, {json.dumps(text)}));")
        expected.append(hmac.new(key.encode(), text.encode(), hashlib.sha256).hexdigest())
    lines.append("}")
    check_program(compiler, root, "hashes", "\n".join(lines), expected)


def byte_counts(compiler, root):
    lines = ['import * as crypto from "crypto";', 'function main() {',
             '    let buf: u8[4] = [97, 0, 98, 255];']
    expected = []
    for count in (-1, 0, 2, 4, 5):
        data = b"a\x00b\xff"[:max(0, count)]
        for algorithm in ("md5", "sha256"):
            lines.append(f"    println(crypto.{algorithm}Bytes(buf, {count}));")
            expected.append(hashlib.new(algorithm, data).hexdigest())
    lines += ['    println(crypto.randomBytes(buf, -1));', '    println(buf[0]);', '}']
    check_program(compiler, root, "byte_counts", "\n".join(lines), expected + ["0", "97"])


def buffer_arguments(compiler, root):
    source = root / "buffers.lm"
    for body, code in (
        ("const a: u8[4] = [0; 4]; crypto.randomBytes(a, 1);", "E0201"),
        ("const v = Vec<u8>.new(); crypto.randomBytes(v, 1);", "E0201"),
        ("crypto.randomBytes(Vec<u8>.new(), 1);", "E0401"),
        ("println(crypto.sha256Bytes(Vec<u8>.new(), 1));", "E0401"),
        ("println(crypto.md5Bytes(Vec<u8>.new(), 1));", "E0401"),
    ):
        source.write_text('import * as crypto from "crypto";\nfunction main() { ' + body + ' }\n')
        result = subprocess.run([compiler, "check", source], capture_output=True, text=True, timeout=10)
        if result.returncode != 1 or f"error[{code}]" not in result.stderr:
            raise AssertionError(f"{body}: expected {code}, got {result}")

    check_program(compiler, root, "buffers", """import * as crypto from "crypto";
function digest(src: readonly u8[]): str { return crypto.sha256Bytes(src, src.len()); }
function fill(dst: u8[]): i64 { return crypto.randomBytes(dst, 0); }
function main() {
    const a: u8[3] = [97, 98, 99];
    println(digest(a));
    let v = Vec<u8>.new();
    v.push(97);
    println(fill(v));
    println(crypto.md5Bytes(v, 2));
}
""", [hashlib.sha256(b"abc").hexdigest(), "0", hashlib.md5(b"a").hexdigest()])


def rand_and_json_arm64_regressions(compiler, root):
    # #221: original seeded Vec-copy while loop (plus string cmp/index loops) must produce exact u64 outputs on ARM64 in debug & release
    # #618: json.minify >4KiB string must survive strAlloc call without clobbering v28/v29 on ARM64
    src = """import * as rand from "rand";
import * as json from "json";

function tick(x: i64): i64 {
    if (x > 1000000) { println("far"); }
    return x + 1;
}

function kept(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}

function plain(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick(i);
    }
    return acc;
}

function keptStrCmp(s: str): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        if (s == "match") { acc = acc ^ 1; }
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}

function plainStrCmp(s: str): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        if (s == "match") { acc = acc ^ 1; }
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick(i);
    }
    return acc;
}

function main() {
    let v = Vec<i64>.new();
    v.push(5);
    rand.seed(11);
    println(kept(v));
    println(rand.u64());
    rand.seed(11);
    println(plain(v));
    println(rand.u64());

    rand.seed(11);
    const sc1 = keptStrCmp("match");
    const sc2 = rand.u64();
    rand.seed(11);
    const sp1 = plainStrCmp("match");
    const sp2 = rand.u64();
    println(sc1 == sp1 && sc2 == sp2);

    const big = "{ \\"k\\" : \\"" + "a".repeat(5000) + "\\" , \\"n\\" : 7 }";
    const m = json.minify(big);
    println(m.len());
    println(m.startsWith("{\\"k\\":\\"aaa"));
    println(m.endsWith("\\",\\"n\\":7}"));
}
"""
    expected = [
        "8544959615708199009",
        "13302066023818725800",
        "8544959615708199009",
        "13302066023818725800",
        "true",
        "5014",
        "true",
        "true",
    ]
    check_program(compiler, root, "rand_json_regressions", src, expected)


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        hashes(compiler, root)
        byte_counts(compiler, root)
        buffer_arguments(compiler, root)
        rand_and_json_arm64_regressions(compiler, root)


if __name__ == "__main__":
    main()
