#!/usr/bin/env python3
"""SHA1 and EVP_EncodeBlock of the C library builtins on x86-64 Linux.

Every block ends right before an unmapped page, so a read past its end is found too.

Usage: libc_digests.py COMPILER [LENGTHS]
"""
import base64
import hashlib
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

import guard_pages

SOURCE = '''function main() { unsafe {
    asm("SETUP");
    const size: i64 = 65536; const all: i64 = START; const end = all + size; const out = malloc(400000); let x: i64 = 12345; let h: i64 = 7;
    for (let i: i64 = 0; i < size; i += 1) { x = x * 48271 % 2147483647; memWrite8(all + i, x % 256); }
    for (let k: i64 = 0; k < LENGTHS + 3; k += 1) {
        let n: i64 = k; if (k >= LENGTHS) { n = 65534 + k - LENGTHS; }
        SHA1(end - n, n as u64, out);
        for (let i: i64 = 0; i < 20; i += 1) { h = h *% 1099511628211 +% memRead8(out + i) as i64; }
        const m = EVP_EncodeBlock(out, end - n, n as i32) as i64;
        if (memRead8(out + m) != 0) { println("no end"); }
        for (let i: i64 = 0; i < m; i += 1) { h = h *% 1099511628211 +% memRead8(out + i) as i64; }
        if (k % 64 == 0 || k >= LENGTHS) { println(h); }
    }
} }
'''


def model(lengths):
    x, data, h, lines = 12345, bytearray(), 7, []
    for _ in range(guard_pages.SIZE):
        x = x * 48271 % 2147483647
        data.append(x % 256)
    for k in range(lengths + 3):
        n = k if k < lengths else 65534 + k - lengths
        part = bytes(data[len(data) - n:])
        for c in hashlib.sha1(part).digest() + base64.b64encode(part):
            h = (h * 1099511628211 + c) & (1 << 64) - 1
        if k % 64 == 0 or k >= lengths:
            lines.append(str(h - (1 << 64) if h >> 63 else h))
    return lines


def main():
    luma, lengths = str(Path(sys.argv[1]).resolve()), int((sys.argv[2:] or [1024])[0])
    native = platform.system() == "Linux" and platform.machine() == "x86_64"
    if not native:
        print("libc_digests: SKIP (needs x86-64 Linux)")
        return 0
    with tempfile.TemporaryDirectory() as tmp:
        Path(tmp, "t.lm").write_text(SOURCE.replace("LENGTHS", str(lengths)).replace("START", str(guard_pages.BASES[0]))
                                      .replace("SETUP", guard_pages.setup("x86_64")))
        p = subprocess.run([luma, "build", "t.lm", "-o", "t", "--target", "x86_64"], cwd=tmp, capture_output=True, text=True, timeout=60)
        if p.returncode:
            print((p.stdout + p.stderr)[:2000])
            return 1
        p = subprocess.run(["./t"], cwd=tmp, capture_output=True, text=True, timeout=300)
        want = model(lengths)
        got = p.stdout.split("\n")[:-1]
        if p.returncode or got != want:
            first = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
            print(f"libc_digests: FAIL on this processor: exit {p.returncode}, first difference at line {first} {p.stderr[-300:]}")
            return 1
    print(f"libc_digests: PASS ({lengths + 3} lengths on this processor)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
