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
    # #221: rand.u64() loop with string concat & owned Vec must not use the pure-loop fast path
    # #618: json.minify >4KiB string must survive strAlloc call without clobbering v28/v29 on ARM64
    src = """import * as rand from "rand";
import * as json from "json";
function main() {
    rand.seed(42);
    let out = Vec<str>.new();
    for (let i: i64 = 0; i < 6; i++) {
        const r = rand.u64();
        out.push("v" + i.toString() + ":" + ((r & 1) as i64).toString());
    }
    println(out.len());
    println(out[0]);
    println(out[5]);
    const big = "{ \\"k\\" : \\"" + "a".repeat(5000) + "\\" , \\"n\\" : 7 }";
    const m = json.minify(big);
    println(m.len());
    println(m.startsWith("{\\"k\\":\\"aaa"));
    println(m.endsWith("\\",\\"n\\":7}"));
}
"""
    # Compute expected output from x86_64 reference or deterministic values
    # Verify exact consistency between x86_64 and linux-arm64 (debug & release)
    p = root / "rand_json_ref.lm"
    p.write_text(src, encoding="utf-8")
    ref_bin = root / "rand_json_ref"
    subprocess.run([compiler, "build", "--target", "x86_64", p, "-o", ref_bin], check=True, timeout=30, stdout=subprocess.DEVNULL)
    ref_out = subprocess.run([ref_bin], capture_output=True, text=True, check=True, timeout=10).stdout.splitlines()
    assert ref_out[0] == "6" and ref_out[3] == "5014" and ref_out[4] == "true" and ref_out[5] == "true", f"unexpected ref: {ref_out}"
    check_program(compiler, root, "rand_json_regressions", src, ref_out)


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
