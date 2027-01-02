#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Verify that ARM64 math_blob.s agrees with math_blob.inc and selfhost helper_blobs.lm (#630)."""

import base64
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from asm_to_blob import extract_elf64_text


def assemble_math_blob() -> bytes:
    src = ROOT / "compiler/backend/arm64/math_blob.s"
    with tempfile.TemporaryDirectory() as td:
        obj = Path(td) / "math_blob.o"
        subprocess.run(
            ["clang", "-target", "aarch64-linux-gnu", "-x", "assembler", "-c", str(src), "-o", str(obj)],
            check=True,
        )
        code = extract_elf64_text(str(obj))
    while len(code) % 4 != 0:
        code += b"\x1f\x20\x03\xd5"
    return code


def load_inc_blob() -> bytes:
    inc = (ROOT / "compiler/backend/arm64/math_blob.inc").read_text(encoding="utf-8")
    words = [int(w, 16) for w in re.findall(r"0x[0-9a-fA-F]+", inc)]
    return b"".join(struct.pack("<I", w) for w in words)


def load_selfhost_blob() -> bytes:
    lm = (ROOT / "compiler_selfhost/src/backend/arm64/helper_blobs.lm").read_text(encoding="utf-8")
    m = re.search(r"export function emitMathA64\([^)]*\)\s*\{([^}]*)\}", lm, re.S)
    assert m is not None, "emitMathA64 not found in helper_blobs.lm"
    chunks = re.findall(r'(?:armChunk|emitB64Chunk)\(ir,\s*mem,\s*"([^"]+)"\)', m.group(1))
    assert chunks, "no chunk calls found in emitMathA64"
    return base64.b64decode("".join(chunks))


def first_diff_word(a: bytes, b: bytes) -> str:
    n = min(len(a), len(b)) // 4
    for i in range(n):
        wa = struct.unpack_from("<I", a, i * 4)[0]
        wb = struct.unpack_from("<I", b, i * 4)[0]
        if wa != wb:
            return f"word {i} (byte {i * 4}): assembled=0x{wa:08x} vs stored=0x{wb:08x}"
    return f"length mismatch: assembled={len(a)}B vs stored={len(b)}B"


def main() -> int:
    assembled = assemble_math_blob()
    inc_blob = load_inc_blob()
    selfhost_blob = load_selfhost_blob()

    if assembled != inc_blob:
        raise AssertionError(
            f"compiler/backend/arm64/math_blob.inc disagrees with math_blob.s ({first_diff_word(assembled, inc_blob)})"
        )
    if assembled != selfhost_blob:
        raise AssertionError(
            f"compiler_selfhost/src/backend/arm64/helper_blobs.lm emitMathA64 disagrees with math_blob.s "
            f"({first_diff_word(assembled, selfhost_blob)})"
        )
    print(f"[PASS] ARM64 math_blob.s matches math_blob.inc and helper_blobs.lm ({len(assembled) // 4} words)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
