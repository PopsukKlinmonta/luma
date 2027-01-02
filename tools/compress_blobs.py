#!/usr/bin/env python3
"""Lossless compressor for Luma's embedded runtime blobs: tools/huff_lz.py for the main
compiler, LZSS and Base91 for the .lm files of the self-hosted one.

Produces 100% bit-identical output when decoded at compile time by:
  - Main compiler: emit_lz_code() in compiler/common/arena.s
  - Selfhost compiler: emitLzB91() in compiler_selfhost/src/backend/*/prod_ext_blob.lm

After editing x86-64 prod_ext assembly, run this script with --x86-prod
using GNU binutils to rebuild the shared runtime for both compilers.
"""
import argparse
import base64
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import huff_lz

ALPH = [c for c in range(35, 127) if c != 92]  # 91 printable ASCII chars (no '"' or '\\')
assert len(ALPH) == 91


def lz_compress(raw: bytes) -> bytes:
    """Tag byte b:
      0x00..0x7F: literal run of (b + 1) bytes (1..128)
      0x80..0xFF: match with dist=((b&15)<<8)|lo (1..4095),
                  len=((b>>4)&7)+3 (3..9) or next_byte+10 (10..265) when lc==7.
    """
    n = len(raw)
    out = bytearray()
    lit = bytearray()
    heads: dict[bytes, list[int]] = {}
    i = 0
    while i < n:
        best_l = 0
        best_d = 0
        if i + 3 <= n:
            key = raw[i:i + 3]
            cands = heads.get(key)
            if cands:
                ml = min(265, n - i)
                for pos in reversed(cands):
                    d = i - pos
                    if d > 4095:
                        break
                    if best_l > 0 and raw[pos + best_l] != raw[i + best_l]:
                        continue
                    l = 3
                    while l < ml and raw[pos + l] == raw[i + l]:
                        l += 1
                    if l > best_l:
                        best_l = l
                        best_d = d
                        if l == ml:
                            break
            if cands is None:
                heads[key] = [i]
            else:
                cands.append(i)
                if len(cands) > 32:
                    del cands[0]
        if best_l >= 3:
            if lit:
                out.append(len(lit) - 1)
                out.extend(lit)
                lit.clear()
            if best_l <= 9:
                out.append(0x80 | ((best_l - 3) << 4) | (best_d >> 8))
                out.append(best_d & 0xFF)
            else:
                out.append(0x80 | (7 << 4) | (best_d >> 8))
                out.append(best_d & 0xFF)
                out.append(best_l - 10)
            for k in range(1, best_l):
                if i + k + 3 <= n:
                    k2 = raw[i + k:i + k + 3]
                    c2 = heads.get(k2)
                    if c2 is None:
                        heads[k2] = [i + k]
                    else:
                        c2.append(i + k)
                        if len(c2) > 32:
                            del c2[0]
            i += best_l
        else:
            lit.append(raw[i])
            if len(lit) == 128:
                out.append(127)
                out.extend(lit)
                lit.clear()
            i += 1
    if lit:
        out.append(len(lit) - 1)
        out.extend(lit)
    return bytes(out)


def lz_decompress(data: bytes) -> bytes:
    out = bytearray()
    p = 0
    m = len(data)
    while p < m:
        tag = data[p]
        p += 1
        if tag < 128:
            cnt = tag + 1
            out.extend(data[p:p + cnt])
            p += cnt
        else:
            lc = (tag >> 4) & 7
            dist = ((tag & 15) << 8) | data[p]
            p += 1
            if lc == 7:
                mlen = data[p] + 10
                p += 1
            else:
                mlen = lc + 3
            for _ in range(mlen):
                out.append(out[-dist])
    return bytes(out)


def b91_encode(data: bytes) -> str:
    out = []
    bits = 0
    nb = 0
    for byte in data:
        bits = (bits << 8) | byte
        nb += 8
        while nb >= 13:
            nb -= 13
            sym = (bits >> nb) & 8191
            bits &= (1 << nb) - 1
            out.append(chr(ALPH[sym // 91]))
            out.append(chr(ALPH[sym % 91]))
    if nb > 0:
        sym = (bits << (13 - nb)) & 8191
        out.append(chr(ALPH[sym // 91]))
        out.append(chr(ALPH[sym % 91]))
    return "".join(out)


def b91_lz_decode(enc: str, lz_len: int) -> bytes:
    bits = 0
    nb = 0
    ci = 0
    lz = bytearray()
    while len(lz) < lz_len:
        while nb < 8:
            c0 = ord(enc[ci])
            c1 = ord(enc[ci + 1])
            ci += 2
            d0 = (c0 - 35) if c0 < 92 else (c0 - 36)
            d1 = (c1 - 35) if c1 < 92 else (c1 - 36)
            bits = (bits << 13) | (d0 * 91 + d1)
            nb += 13
        nb -= 8
        lz.append((bits >> nb) & 255)
        bits &= (1 << nb) - 1
    return lz_decompress(bytes(lz))


def parse_inc_bytes(path: Path) -> bytes:
    buf = bytearray()
    for line in path.read_text().splitlines():
        s = re.sub(r"[#;].*", "", line).strip()
        if s.startswith(".byte"):
            for tok in s[5:].split(","):
                tok = tok.strip()
                if tok:
                    buf.append(int(tok, 0) & 0xFF)
        elif s.startswith(".long"):
            for tok in s[5:].split(","):
                tok = tok.strip()
                if tok:
                    buf.extend((int(tok, 0) & 0xFFFFFFFF).to_bytes(4, "little"))
        elif s.startswith(".quad"):
            for tok in s[5:].split(","):
                tok = tok.strip()
                if tok:
                    buf.extend((int(tok, 0) & 0xFFFFFFFFFFFFFFFF).to_bytes(8, "little"))
    return bytes(buf)


def _gnu_binutils_available() -> bool:
    if not all(shutil.which(t) for t in ("as", "readelf", "objcopy")):
        return False
    try:
        out = subprocess.check_output(["as", "--version"], text=True,
                                      stderr=subprocess.DEVNULL)
    except Exception:
        return False
    return "GNU assembler" in out or "GNU Binutils" in out


def build_x86_prod() -> bytes:
    """Assemble one relocation-free runtime for both x86-64 emitters."""
    src = ROOT / "compiler/backend/x86_64/prod_ext/entry.s"
    with tempfile.TemporaryDirectory() as tmp:
        obj = Path(tmp) / "prod.o"
        binary = Path(tmp) / "prod.bin"
        if _gnu_binutils_available():
            subprocess.run(["as", "--64", "-o", obj, src], cwd=ROOT, check=True)
            relocations = subprocess.check_output(["readelf", "-r", obj], text=True,
                                                  env={**os.environ, "LC_ALL": "C"})
            if "There are no relocations" not in relocations:
                raise SystemExit(f"Runtime requires relocations:\n{relocations}")
            subprocess.run(["objcopy", "-j", ".text", "-O", "binary", obj, binary], check=True)
            raw = binary.read_bytes()
        else:
            # macOS/LLVM hosts: assemble with clang's integrated assembler and
            # extract .text (raises when .text carries relocations).
            sys.path.insert(0, str(ROOT / "tools"))
            from asm_to_blob import extract_elf64_text
            subprocess.run(["clang", "-target", "x86_64-unknown-linux-gnu",
                            "-x", "assembler", "-c", "-I", str(ROOT),
                            str(src), "-o", str(obj)], check=True)
            raw = extract_elf64_text(str(obj))
    lines = [f"# Generated from pure x86_64 assembly entry.s ({len(raw)} bytes, 0 relocations)"]
    for off in range(0, len(raw), 16):
        lines.append("    .byte " + ", ".join(f"0x{b:02x}" for b in raw[off:off + 16]))
    (src.parents[1] / "prod_ext_blob.inc").write_text("\n".join(lines) + "\n")
    return raw


def build_arm64_prod() -> bytes:
    """Assemble one relocation-free ARM64 runtime for the self-hosted emitter."""
    src = ROOT / "compiler/backend/arm64/prod_ext/entry.s"
    with tempfile.TemporaryDirectory() as tmp:
        obj = Path(tmp) / "prod.o"
        sys.path.insert(0, str(ROOT / "tools"))
        from asm_to_blob import extract_elf64_text
        if shutil.which("clang"):
            cmd = ["clang", "-target", "aarch64-unknown-linux-gnu",
                   "-x", "assembler", "-c", "-I", str(ROOT),
                   "-march=armv8.2-a+crypto+crc+sha3", str(src), "-o", str(obj)]
        elif shutil.which("aarch64-linux-gnu-as"):
            cmd = ["aarch64-linux-gnu-as", "-I", str(ROOT),
                   "-march=armv8.2-a+crypto+crc+sha3", str(src), "-o", str(obj)]
        else:
            raise SystemExit("clang or aarch64-linux-gnu-as is required")
        subprocess.run(cmd, cwd=ROOT, check=True)
        raw = extract_elf64_text(str(obj))
    return raw


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--x86-prod", action="store_true",
                        help="rebuild only the x86-64 production blobs using GNU binutils")
    parser.add_argument("--arm64-prod", action="store_true",
                        help="rebuild only the ARM64 self-hosted production blob")
    args = parser.parse_args()
    prod_x86 = build_x86_prod() if args.x86_prod else None
    prod_arm64 = build_arm64_prod() if args.arm64_prod else None
    only_prod = args.x86_prod or args.arm64_prod
    # stdlib_ext and prod_ext are linked by section: see tools/build_ext_blobs.py.
    asm_blobs = [
        "compiler/backend/arm64/json_blob.inc",
        "compiler/backend/arm64/regex_blob.inc",
        "compiler/backend/arm64/simd_str_blob.inc",
        "compiler/backend/x86_64/json_blob.inc",
        "compiler/backend/x86_64/regex_blob.inc",
        "compiler/backend/x86_64/simd_str_blob.inc",
    ]
    tot_raw = 0
    tot_lz = 0
    for rel in asm_blobs:
        if only_prod:
            continue
        src = ROOT / rel
        raw = parse_inc_bytes(src)
        lz = huff_lz.pack(raw, "arm64" in rel)
        sha = hashlib.sha256(raw).hexdigest()[:16]
        dst = src.with_suffix(".lz.inc")
        huff_lz.write_inc(dst, lz, len(raw), f"sha256 {sha}")
        tot_raw += len(raw)
        tot_lz += len(lz)
        print(f"  {dst.relative_to(ROOT)}: {len(raw):6d}B -> {len(lz):6d}B ({len(lz)*100/len(raw):4.1f}%)  sha={sha}")
    if tot_raw:
        print(f"  ASM BLOBS TOTAL: {tot_raw:,}B -> {tot_lz:,}B (saves {tot_raw - tot_lz:,}B)")

    lm_blobs = [
        ("compiler_selfhost/src/backend/arm64/prod_ext_blob.lm", "emitProdExtA64"),
        ("compiler_selfhost/src/backend/x86_64/prod_ext_blob.lm", "emitProdExtX64"),
    ]
    for rel, fn_name in lm_blobs:
        if args.x86_prod and not args.arm64_prod and fn_name != "emitProdExtX64":
            continue
        if args.arm64_prod and not args.x86_prod and fn_name != "emitProdExtA64":
            continue
        src = ROOT / rel
        txt = src.read_text()
        if fn_name == "emitProdExtX64" and prod_x86 is not None:
            raw = prod_x86
        elif fn_name == "emitProdExtA64" and prod_arm64 is not None:
            raw = prod_arm64
        else:
            chunks = re.findall(r'emitB64Chunk\([^,]+,\s*[^,]+,\s*"([^"]+)"\)', txt)
            if not chunks:
                print(f"  SKIP {rel} (already compressed)")
                continue
            raw = b"".join(base64.b64decode(c) for c in chunks)
        lz = lz_compress(raw)
        enc = b91_encode(lz)
        assert b91_lz_decode(enc, len(lz)) == raw, f"b91 roundtrip failed for {rel}"
        sha = hashlib.sha256(raw).hexdigest()[:16]
        # Note: keep b91NextByte decoder strictly 32-bit safe (max bits in flight = 7 + 13 = 20 bits!)
        code = f"""// Generated LZSS+Base91 blob ({len(raw)} raw bytes -> {len(lz)} LZ bytes -> {len(enc)} chars, sha256={sha})
import {{ ST_CODE_LEN, MEM_CODE, emit8 }} from "../../common/defs.lm";

function b91NextByte(s: str, st: i64[]): i64 {{
    let bits = st[0];
    let nb = st[1];
    let ci = st[2];
    while (nb < 8) {{
        const c0 = s[ci] as i64;
        const c1 = s[ci + 1] as i64;
        ci = ci + 2;
        let d0 = c0 - 35; if (c0 > 92) {{ d0 = c0 - 36; }}
        let d1 = c1 - 35; if (c1 > 92) {{ d1 = c1 - 36; }}
        bits = (bits << 13) | (d0 * 91 + d1);
        nb = nb + 13;
    }}
    nb = nb - 8;
    const b = (bits >> nb) & 255;
    st[0] = bits & ((1 << nb) - 1);
    st[1] = nb;
    st[2] = ci;
    return b;
}}

function emitLzB91(ir: i64[], mem: u8[], s: str, lzLen: i64) {{
    let st: i64[4] = [0, 0, 0, 0];
    let p: i64 = 0;
    while (p < lzLen) {{
        const tag = b91NextByte(s, st); p = p + 1;
        if (tag < 128) {{
            const cnt = tag + 1;
            for (let k: i64 = 0; k < cnt; k = k + 1) {{
                emit8(ir, mem, b91NextByte(s, st)); p = p + 1;
            }}
        }} else {{
            const lc = (tag >> 4) & 7;
            const lo = b91NextByte(s, st); p = p + 1;
            const dist = ((tag & 15) << 8) | lo;
            let mlen = lc + 3;
            if (lc == 7) {{ mlen = b91NextByte(s, st) + 10; p = p + 1; }}
            for (let k: i64 = 0; k < mlen; k = k + 1) {{
                const cur = MEM_CODE() + ir[ST_CODE_LEN()];
                emit8(ir, mem, mem[cur - dist] as i64);
            }}
        }}
    }}
}}

export function {fn_name}(ir: i64[], mem: u8[]) {{
    emitLzB91(ir, mem, "{enc}", {len(lz)});
}}
"""
        src.write_text(code)
        print(f"  {rel}: {len(txt):6d}B -> {len(code):6d}B (raw={len(raw)}B, sha={sha})")


if __name__ == "__main__":
    main()
