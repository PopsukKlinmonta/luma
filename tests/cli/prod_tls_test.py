#!/usr/bin/env python3
"""End-to-end regression suite for Phase 2 (match/trait/async), Phase 3 (crypto/gzip/DNS/IPv6),
and Phase 4 (9-version builtin SSL/TLS/DTLS + OpenSSL interop)."""

import gzip
import hashlib
import hmac
import os
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LUMA = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build", "luma")


# --- Pure-Python reference AEAD & HKDF helpers (zero external dependencies) ---

_AES_SBOX = (
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
)
_AES_RCON = (0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36)


def _xtime(a: int) -> int:
    return ((a << 1) ^ 0x1b) & 0xff if a & 0x80 else (a << 1)


def _aes_expand(key: bytes) -> list[bytes]:
    nk = len(key) // 4
    nr = nk + 6
    w = [list(key[i:i + 4]) for i in range(0, len(key), 4)]
    for i in range(nk, 4 * (nr + 1)):
        t = w[i - 1][:]
        if i % nk == 0:
            t = [_AES_SBOX[t[1]] ^ _AES_RCON[i // nk - 1], _AES_SBOX[t[2]], _AES_SBOX[t[3]], _AES_SBOX[t[0]]]
        elif nk > 6 and i % nk == 4:
            t = [_AES_SBOX[b] for b in t]
        w.append([w[i - nk][j] ^ t[j] for j in range(4)])
    return [bytes(sum(w[r * 4:r * 4 + 4], [])) for r in range(nr + 1)]


def _aes_enc_block(rk: list[bytes], blk: bytes) -> bytes:
    s = [blk[i] ^ rk[0][i] for i in range(16)]
    for r in range(1, len(rk) - 1):
        s = [_AES_SBOX[b] for b in s]
        s = [s[0], s[5], s[10], s[15], s[4], s[9], s[14], s[3],
             s[8], s[13], s[2], s[7], s[12], s[1], s[6], s[11]]
        out = [0] * 16
        for c in range(0, 16, 4):
            a0, a1, a2, a3 = s[c], s[c + 1], s[c + 2], s[c + 3]
            t = a0 ^ a1 ^ a2 ^ a3
            out[c] = a0 ^ t ^ _xtime(a0 ^ a1)
            out[c + 1] = a1 ^ t ^ _xtime(a1 ^ a2)
            out[c + 2] = a2 ^ t ^ _xtime(a2 ^ a3)
            out[c + 3] = a3 ^ t ^ _xtime(a3 ^ a0)
        s = [out[i] ^ rk[r][i] for i in range(16)]
    s = [_AES_SBOX[b] for b in s]
    s = [s[0], s[5], s[10], s[15], s[4], s[9], s[14], s[3],
         s[8], s[13], s[2], s[7], s[12], s[1], s[6], s[11]]
    return bytes(s[i] ^ rk[-1][i] for i in range(16))


def _ghash_mul(x: int, y: int) -> int:
    z = 0
    v = y
    for i in range(127, -1, -1):
        if (x >> i) & 1:
            z ^= v
        v = ((v >> 1) ^ (0xe1 << 120)) if (v & 1) else (v >> 1)
    return z


def ref_aes_gcm_enc(key: bytes, iv: bytes, aad: bytes, pt: bytes) -> bytes:
    rk = _aes_expand(key)
    h = int.from_bytes(_aes_enc_block(rk, bytes(16)), "big")
    s0 = _aes_enc_block(rk, iv + b"\x00\x00\x00\x01")
    ct = bytearray()
    ctr = 2
    for off in range(0, len(pt), 16):
        ks = _aes_enc_block(rk, iv + struct.pack(">I", ctr))
        ctr += 1
        blk = pt[off:off + 16]
        ct.extend(blk[i] ^ ks[i] for i in range(len(blk)))
    y = 0
    for data in (aad, bytes(ct)):
        for off in range(0, len(data), 16):
            chunk = data[off:off + 16].ljust(16, b"\x00")
            y = _ghash_mul(y ^ int.from_bytes(chunk, "big"), h)
    y = _ghash_mul(y ^ (((len(aad) * 8) << 64) | (len(ct) * 8)), h)
    tag = bytes(y.to_bytes(16, "big")[i] ^ s0[i] for i in range(16))
    return bytes(ct) + tag


def _rotl32(v: int, c: int) -> int:
    return ((v << c) & 0xffffffff) | (v >> (32 - c))


def _chacha_block(key: bytes, counter: int, nonce: bytes) -> bytes:
    st = list(struct.unpack("<4I8I1I3I", b"expand 32-byte k" + key + struct.pack("<I", counter) + nonce))
    w = st[:]
    for _ in range(10):
        for a, b, c, d in ((0, 4, 8, 12), (1, 5, 9, 13), (2, 6, 10, 14), (3, 7, 11, 15),
                           (0, 5, 10, 15), (1, 6, 11, 12), (2, 7, 8, 13), (3, 4, 9, 14)):
            w[a] = (w[a] + w[b]) & 0xffffffff
            w[d] = _rotl32(w[d] ^ w[a], 16)
            w[c] = (w[c] + w[d]) & 0xffffffff
            w[b] = _rotl32(w[b] ^ w[c], 12)
            w[a] = (w[a] + w[b]) & 0xffffffff
            w[d] = _rotl32(w[d] ^ w[a], 8)
            w[c] = (w[c] + w[d]) & 0xffffffff
            w[b] = _rotl32(w[b] ^ w[c], 7)
    return struct.pack("<16I", *((w[i] + st[i]) & 0xffffffff for i in range(16)))


def _poly1305_mac(key32: bytes, msg: bytes) -> bytes:
    r = int.from_bytes(key32[:16], "little") & 0x0ffffffc0ffffffc0ffffffc0fffffff
    s = int.from_bytes(key32[16:32], "little")
    p = (1 << 130) - 5
    acc = 0
    for i in range(0, len(msg), 16):
        blk = msg[i:i + 16]
        acc = ((acc + int.from_bytes(blk + b"\x01", "little")) * r) % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, "little")


def ref_chacha20_poly1305_enc(key: bytes, nonce: bytes, aad: bytes, pt: bytes) -> bytes:
    otk = _chacha_block(key, 0, nonce)[:32]
    ct = bytearray()
    ctr = 1
    for off in range(0, len(pt), 64):
        ks = _chacha_block(key, ctr, nonce)
        ctr += 1
        blk = pt[off:off + 64]
        ct.extend(blk[i] ^ ks[i] for i in range(len(blk)))
    pad1 = b"\x00" * ((16 - len(aad) % 16) % 16)
    pad2 = b"\x00" * ((16 - len(ct) % 16) % 16)
    mac_in = aad + pad1 + bytes(ct) + pad2 + struct.pack("<QQ", len(aad), len(ct))
    return bytes(ct) + _poly1305_mac(otk, mac_in)


def ref_hkdf_extract_hex(salt: bytes, ikm: bytes) -> str:
    if not salt:
        salt = bytes(32)
    return hmac.new(salt, ikm, hashlib.sha256).hexdigest()


def ref_hkdf_expand_hex(prk_hex: str, info: bytes, length: int) -> str:
    prk = bytes.fromhex(prk_hex)
    out = bytearray()
    t = b""
    counter = 1
    while len(out) < length:
        t = hmac.new(prk, t + info + bytes([counter]), hashlib.sha256).digest()
        out.extend(t)
        counter += 1
    return bytes(out[:length]).hex()


def find_free_port(family=socket.AF_INET, socktype=socket.SOCK_STREAM, host="127.0.0.1") -> int:
    with socket.socket(family, socktype) as s:
        s.bind((host, 0))
        return s.getsockname()[1]


def build_and_run(td: str, name: str, src: str, args=None, *, flags=()) -> str:
    lm = os.path.join(td, f"{name}.lm")
    exe = os.path.join(td, f"{name}.bin")
    with open(lm, "w", encoding="utf-8") as f:
        f.write(src)
    subprocess.check_call([LUMA, "build", *flags, lm, "-o", exe], stdout=subprocess.DEVNULL)
    r = subprocess.run([exe] + (args or []), capture_output=True, text=True, timeout=20)
    assert r.returncode == 0, f"{name} rc={r.returncode}: {r.stdout} {r.stderr}"
    return r.stdout


def test_core_language(td: str):
    out = build_and_run(td, "core_lang", """
import * as time from "time";

trait Area {
    function area(self): i64;
}

struct Rect { w: i64; h: i64; }
impl Area for Rect {
    function area(self): i64 { return self.w * self.h; }
}

function measure<T: Area>(x: T): i64 {
    return x.area();
}

async function work(v: i64): i64 {
    time.sleepUs(10000);
    return match (v) {
        1 => 10,
        2 => 20,
        _ => v * 3
    };
}

function main(): i64 {
    const r = Rect { w: 7, h: 6 };
    const f1 = work(2);
    const f2 = work(9);
    let match = r.w == 7;
    let async = 0;
    let await = 0;
    if (match) { match = true; }
    const sum = measure(r) + (await f1) + (await f2) + async + await;
    println(sum);
    return 0;
}
""")
    assert out.strip() == "89", f"core_lang mismatch: {out!r}"
    print("[PASS] Phase 2: match + trait/impl + <T: Trait> + async/await")


def test_phase3_stdlib(td: str):
    gz_file = os.path.join(td, "sample.gz")
    out = build_and_run(td, "p3_stdlib", f"""
import * as crypto from "crypto";
import * as gzip from "gzip";
import * as net from "net";
import * as fs from "fs";

function hexBytes(buf: u8[], n: i64): str {{
    let sb = StringBuilder.new();
    const h = "0123456789abcdef";
    for (let i: i64 = 0; i < n; i = i + 1) {{
        const b = buf[i] as i64;
        sb.appendByte(h[(b >> 4) & 15]);
        sb.appendByte(h[b & 15]);
    }}
    return sb.toString();
}}

function main(): i64 {{
    println(crypto.sha1("abc"));
    println(crypto.sha384("abc"));
    let k16: u8[16] = [0; 16];
    let iv: u8[12] = [0; 12];
    let empty = Vec<u8>.new();
    let z16: u8[16] = [0; 16];
    let out1: u8[32] = [0; 32];
    let out2: u8[64] = [0; 64];
    const n1 = crypto.aes128GcmEncrypt(k16, iv, empty, empty, out1);
    const n2 = crypto.aes128GcmEncrypt(k16, iv, empty, z16, out2);
    println(hexBytes(out1, n1));
    println(hexBytes(out2, n2));

    let aPriv: u8[32] = [
        0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a
    ];
    let aPub: u8[32] = [0; 32];
    crypto.x25519Public(aPriv, aPub);
    println(hexBytes(aPub, 32));

    let msg: u8[9] = [49, 50, 51, 52, 53, 54, 55, 56, 57];
    println(gzip.crc32(msg));
    let gz: u8[128] = [0; 128];
    const gn = gzip.compress(msg, gz);
    fs.writeBytes("{gz_file}", gz, gn);
    println(net.resolve("localhost"));
    println(net.resolve6("localhost"));
    return 0;
}}
""")
    lines = out.strip().splitlines()
    assert lines[0] == "a9993e364706816aba3e25717850c26c9cd0d89d", lines
    assert lines[1] == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7", lines
    assert lines[2] == "58e2fccefa7e3061367f1d57a4e7455a", lines
    assert lines[3] == "0388dace60b6a392f328c2b971b2fe78ab6e47d42cec13bdf53a67b21257bddf", lines
    assert lines[4] == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", lines
    assert lines[5] == "3421780262", lines
    assert lines[6] == "127.0.0.1" and lines[7] == "::1", lines
    assert gzip.decompress(open(gz_file, "rb").read()) == b"123456789"
    print("[PASS] Phase 3: SHA-1/384, NIST AES-GCM TC1/TC2, RFC 7748 X25519, HW CRC32, GZIP interop, DNS/IPv6")


def test_crypto_kats(td: str):
    """Issue #236: Known Answer Tests for all 14 previously untested crypto functions,
    long multi-block AES-GCM (4-block & 8-block) and ChaCha20-Poly1305 (256B & 512B),
    and tamper rejection semantics."""
    long_key = "k" * 200
    aes_lengths = [0, 1, 15, 16, 17, 48, 63, 64, 65, 127, 128, 129, 192, 255, 256, 257, 384, 511, 512, 513, 600]
    chacha_lengths = [0, 1, 15, 16, 17, 63, 64, 65, 255, 256, 257, 511, 512, 513, 768, 1023]
    k16 = bytes((i * 7 + 3) & 255 for i in range(16))
    k32 = bytes((i * 11 + 5) & 255 for i in range(32))
    iv = bytes((i * 13 + 1) & 255 for i in range(12))
    aad = bytes((i * 5 + 2) & 255 for i in range(20))

    exp_aes128 = [zlib.crc32(ref_aes_gcm_enc(k16, iv, aad, bytes((j * 19 + n) & 255 for j in range(n))))
                  for n in aes_lengths]
    exp_aes256 = [zlib.crc32(ref_aes_gcm_enc(k32, iv, aad, bytes((j * 19 + n) & 255 for j in range(n))))
                  for n in aes_lengths]
    exp_chacha = [zlib.crc32(ref_chacha20_poly1305_enc(k32, iv, aad, bytes((j * 19 + n) & 255 for j in range(n))))
                  for n in chacha_lengths]

    exp_sha512_empty = hashlib.sha512(b"").hexdigest()
    exp_sha512_abc = hashlib.sha512(b"abc").hexdigest()
    exp_hmac384_empty = hmac.new(b"Jefe", b"", hashlib.sha384).hexdigest()
    exp_hmac384_long = hmac.new(long_key.encode(), b"what do ya want for nothing?", hashlib.sha384).hexdigest()
    exp_hmac512_empty = hmac.new(b"Jefe", b"", hashlib.sha512).hexdigest()
    exp_hmac512_long = hmac.new(long_key.encode(), b"what do ya want for nothing?", hashlib.sha512).hexdigest()
    exp_hkdf_prk_empty = ref_hkdf_extract_hex(b"", b"input-key-material")
    exp_hkdf_prk = ref_hkdf_extract_hex(b"salt-value", b"input-key-material")
    exp_hkdf_okm = ref_hkdf_expand_hex(exp_hkdf_prk, b"context-info", 42)
    exp_hkdf_okm_empty_info = ref_hkdf_expand_hex(exp_hkdf_prk_empty, b"", 64)

    aes_lens_luma = ", ".join(str(x) for x in aes_lengths)
    cc_lens_luma = ", ".join(str(x) for x in chacha_lengths)

    src = f"""
import * as crypto from "crypto";
import * as gzip from "gzip";

function hexBytes(buf: u8[], n: i64): str {{
    let sb = StringBuilder.new();
    const h = "0123456789abcdef";
    for (let i: i64 = 0; i < n; i = i + 1) {{
        const b = buf[i] as i64;
        sb.appendByte(h[(b >> 4) & 15]);
        sb.appendByte(h[b & 15]);
    }}
    return sb.toString();
}}

function main(): i64 {{
    // 1. Hashes, HMAC-384/512, HKDF-Extract/Expand
    const longKey = "{"k" * 200}";
    println(crypto.sha512(""));
    println(crypto.sha512("abc"));
    println(crypto.hmacSha384("Jefe", ""));
    println(crypto.hmacSha384(longKey, "what do ya want for nothing?"));
    println(crypto.hmacSha512("Jefe", ""));
    println(crypto.hmacSha512(longKey, "what do ya want for nothing?"));
    const prkEmpty = crypto.hkdfExtract("", "input-key-material");
    const prk = crypto.hkdfExtract("salt-value", "input-key-material");
    println(prkEmpty);
    println(prk);
    println(crypto.hkdfExpand(prk, "context-info", 42));
    println(crypto.hkdfExpand(prkEmpty, "", 64));

    // 2. X25519 RFC 7748 shared secret + low-order point rejection
    let aPriv: u8[32] = [
        0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a
    ];
    let bPriv: u8[32] = [
        0x5d,0xab,0x08,0x7e,0x62,0x4a,0x8a,0x4b,0x79,0xe1,0x7f,0x8b,0x83,0x80,0x0e,0xe6,
        0x6f,0x3b,0xb1,0x29,0x26,0x18,0xb6,0xfd,0x1c,0x2f,0x8b,0x27,0xff,0x88,0xe0,0xeb
    ];
    let aPub: u8[32] = [0; 32];
    let bPub: u8[32] = [0; 32];
    let shA: u8[32] = [0; 32];
    let shB: u8[32] = [0; 32];
    let zeroPt: u8[32] = [0; 32];
    let shLow: u8[32] = [0; 32];
    assert(crypto.x25519Public(aPriv, aPub) == 32);
    assert(crypto.x25519Public(bPriv, bPub) == 32);
    assert(crypto.x25519Shared(aPriv, bPub, shA) == 32);
    assert(crypto.x25519Shared(bPriv, aPub, shB) == 32);
    println(hexBytes(shA, 32));
    println(hexBytes(shB, 32));
    println(crypto.x25519Shared(aPriv, zeroPt, shLow));

    // 3. Ed25519 RFC 8032 tests 1..3 + 1-bit tamper rejection
    let s1: u8[32] = [
        0x9d,0x61,0xb1,0x9d,0xef,0xfd,0x5a,0x60,0xba,0x84,0x4a,0xf4,0x92,0xec,0x2c,0xc4,
        0x44,0x49,0xc5,0x69,0x7b,0x32,0x69,0x19,0x70,0x3b,0xac,0x03,0x1c,0xae,0x7f,0x60
    ];
    let s2: u8[32] = [
        0x4c,0xcd,0x08,0x9b,0x28,0xff,0x96,0xda,0x9d,0xb6,0xc3,0x46,0xec,0x11,0x4e,0x0f,
        0x5b,0x8a,0x31,0x9f,0x35,0xab,0xa6,0x24,0xda,0x8c,0xf6,0xed,0x4f,0xb8,0xa6,0xfb
    ];
    let s3: u8[32] = [
        0xc5,0xaa,0x8d,0xf4,0x3f,0x9f,0x83,0x7b,0xed,0xb7,0x44,0x2f,0x31,0xdc,0xb7,0xb1,
        0x66,0xd3,0x85,0x35,0x07,0x6f,0x09,0x4b,0x85,0xce,0x3a,0x2e,0x0b,0x44,0x58,0xf7
    ];
    let pub: u8[32] = [0; 32];
    let sig: u8[64] = [0; 64];
    let m1 = Vec<u8>.new();
    let m2: u8[1] = [0x72];
    let m3: u8[2] = [0xaf, 0x82];

    assert(crypto.ed25519Public(s1, pub) == 32);
    assert(crypto.ed25519Sign(s1, m1, sig) == 64);
    assert(crypto.ed25519Verify(pub, m1, sig));
    println(hexBytes(pub, 32));
    println(hexBytes(sig, 64));
    sig[0] = sig[0] ^ 1;
    assert(!crypto.ed25519Verify(pub, m1, sig));

    assert(crypto.ed25519Public(s2, pub) == 32);
    assert(crypto.ed25519Sign(s2, m2, sig) == 64);
    assert(crypto.ed25519Verify(pub, m2, sig));
    println(hexBytes(pub, 32));
    println(hexBytes(sig, 64));
    m2[0] = m2[0] ^ 1;
    assert(!crypto.ed25519Verify(pub, m2, sig));

    assert(crypto.ed25519Public(s3, pub) == 32);
    assert(crypto.ed25519Sign(s3, m3, sig) == 64);
    assert(crypto.ed25519Verify(pub, m3, sig));
    println(hexBytes(pub, 32));
    println(hexBytes(sig, 64));
    sig[63] = sig[63] ^ 1;
    assert(!crypto.ed25519Verify(pub, m3, sig));

    // 4. P-256 ECDH RFC 5903 Section 8.1
    let dA: u8[32] = [
        0xc8,0x8f,0x01,0xf5,0x10,0xd9,0xac,0x3f,0x70,0xa2,0x92,0xda,0xa2,0x31,0x6d,0xe5,
        0x44,0xe9,0xaa,0xb8,0xaf,0xe8,0x40,0x49,0xc6,0x2a,0x9c,0x57,0x86,0x2d,0x14,0x33
    ];
    let dB: u8[32] = [
        0xc6,0xef,0x9c,0x5d,0x78,0xae,0x01,0x2a,0x01,0x11,0x64,0xac,0xb3,0x97,0xce,0x20,
        0x88,0x68,0x5d,0x8f,0x06,0xbf,0x9b,0xe0,0xb2,0x83,0xab,0x46,0x47,0x6b,0xee,0x53
    ];
    let qA: u8[65] = [0; 65];
    let qB: u8[65] = [0; 65];
    let pShA: u8[32] = [0; 32];
    let pShB: u8[32] = [0; 32];
    assert(crypto.p256Public(dA, qA) == 65);
    assert(crypto.p256Public(dB, qB) == 65);
    assert(crypto.p256Shared(dA, qB, pShA) == 32);
    assert(crypto.p256Shared(dB, qA, pShB) == 32);
    println(hexBytes(qA, 65));
    println(hexBytes(qB, 65));
    println(hexBytes(pShA, 32));
    println(hexBytes(pShB, 32));

    // 5. AES-128-GCM, AES-256-GCM (multi-block 0..600) & ChaCha20-Poly1305 (0..1023)
    let k16: u8[16] = [0; 16];
    let k32: u8[32] = [0; 32];
    let iv: u8[12] = [0; 12];
    let aad: u8[20] = [0; 20];
    for (let i = 0; i < 16; i += 1) {{ k16[i] = ((i * 7 + 3) & 255) as u8; }}
    for (let i = 0; i < 32; i += 1) {{ k32[i] = ((i * 11 + 5) & 255) as u8; }}
    for (let i = 0; i < 12; i += 1) {{ iv[i] = ((i * 13 + 1) & 255) as u8; }}
    for (let i = 0; i < 20; i += 1) {{ aad[i] = ((i * 5 + 2) & 255) as u8; }}

    let aesLens: i64[{len(aes_lengths)}] = [{aes_lens_luma}];
    for (const idx of 0..{len(aes_lengths)}) {{
        const n = aesLens[idx];
        let pt = Vec<u8>.new();
        for (let j = 0; j < n; j += 1) {{ pt.push(((j * 19 + n) & 255) as u8); }}
        let s128 = Vec<u8>.zeroed(n + 16);
        let s256 = Vec<u8>.zeroed(n + 16);
        let d128 = Vec<u8>.zeroed(n);
        let d256 = Vec<u8>.zeroed(n);
        assert(crypto.aes128GcmEncrypt(k16, iv, aad, pt, s128) == n + 16);
        assert(crypto.aes128GcmDecrypt(k16, iv, aad, s128, d128) == n);
        assert(crypto.aes256GcmEncrypt(k32, iv, aad, pt, s256) == n + 16);
        assert(crypto.aes256GcmDecrypt(k32, iv, aad, s256, d256) == n);
        for (let j = 0; j < n; j += 1) {{
            assert(d128[j] == pt[j]);
            assert(d256[j] == pt[j]);
        }}
        println(gzip.crc32(s128));
        println(gzip.crc32(s256));
    }}

    // Full 0..600 AES-GCM roundtrip sweep
    for (let n = 0; n <= 600; n += 1) {{
        let pt = Vec<u8>.new();
        for (let j = 0; j < n; j += 1) {{ pt.push(((j * 3 + n) & 255) as u8); }}
        let sealed = Vec<u8>.zeroed(n + 16);
        let back = Vec<u8>.zeroed(n);
        assert(crypto.aes128GcmEncrypt(k16, iv, aad, pt, sealed) == n + 16);
        assert(crypto.aes128GcmDecrypt(k16, iv, aad, sealed, back) == n);
        assert(crypto.aes256GcmEncrypt(k32, iv, aad, pt, sealed) == n + 16);
        assert(crypto.aes256GcmDecrypt(k32, iv, aad, sealed, back) == n);
    }}

    let ccLens: i64[{len(chacha_lengths)}] = [{cc_lens_luma}];
    for (const idx of 0..{len(chacha_lengths)}) {{
        const n = ccLens[idx];
        let pt = Vec<u8>.new();
        for (let j = 0; j < n; j += 1) {{ pt.push(((j * 19 + n) & 255) as u8); }}
        let sc = Vec<u8>.zeroed(n + 16);
        let dc = Vec<u8>.zeroed(n);
        assert(crypto.chacha20Poly1305Encrypt(k32, iv, aad, pt, sc) == n + 16);
        assert(crypto.chacha20Poly1305Decrypt(k32, iv, aad, sc, dc) == n);
        for (let j = 0; j < n; j += 1) {{ assert(dc[j] == pt[j]); }}
        println(gzip.crc32(sc));
    }}

    // 6. Tamper rejection (tag, ciphertext, AAD) and output buffer behavior
    let msg300: u8[300] = [9; 300];
    for (let alg = 0; alg < 3; alg += 1) {{
        for (let mode = 0; mode < 3; mode += 1) {{
            let sealed: u8[316] = [0; 316];
            let back: u8[300] = [77; 300];
            let aad2: u8[20] = [0; 20];
            for (let i = 0; i < 20; i += 1) {{ aad2[i] = aad[i]; }}
            if (alg == 0) {{ assert(crypto.aes128GcmEncrypt(k16, iv, aad2, msg300, sealed) == 316); }}
            else if (alg == 1) {{ assert(crypto.aes256GcmEncrypt(k32, iv, aad2, msg300, sealed) == 316); }}
            else {{ assert(crypto.chacha20Poly1305Encrypt(k32, iv, aad2, msg300, sealed) == 316); }}

            if (mode == 0) {{ sealed[310] = sealed[310] ^ 1; }}       // flip tag bit
            else if (mode == 1) {{ sealed[10] = sealed[10] ^ 1; }}   // flip ciphertext bit
            else {{ aad2[5] = aad2[5] ^ 1; }}                         // flip AAD bit

            let r = 0;
            if (alg == 0) {{ r = crypto.aes128GcmDecrypt(k16, iv, aad2, sealed, back); }}
            else if (alg == 1) {{ r = crypto.aes256GcmDecrypt(k32, iv, aad2, sealed, back); }}
            else {{ r = crypto.chacha20Poly1305Decrypt(k32, iv, aad2, sealed, back); }}
            assert(r == -1);
            // Issue #850: failed AES-GCM and ChaCha20-Poly1305 decrypts both zero the output buffer.
            for (let i = 0; i < 300; i += 1) {{ assert(back[i] == 0); }}
        }}
    }}
    println("KATS_OK");
    return 0;
}}
"""
    for flags in ([], ["--release", "--single-core"]):
        out = build_and_run(td, "crypto_kats", src, flags=flags)
        lines = out.strip().splitlines()
        pos = 0
        assert lines[pos] == exp_sha512_empty; pos += 1
        assert lines[pos] == exp_sha512_abc; pos += 1
        assert lines[pos] == exp_hmac384_empty; pos += 1
        assert lines[pos] == exp_hmac384_long; pos += 1
        assert lines[pos] == exp_hmac512_empty; pos += 1
        assert lines[pos] == exp_hmac512_long; pos += 1
        assert lines[pos] == exp_hkdf_prk_empty; pos += 1
        assert lines[pos] == exp_hkdf_prk; pos += 1
        assert lines[pos] == exp_hkdf_okm; pos += 1
        assert lines[pos] == exp_hkdf_okm_empty_info; pos += 1
        # X25519
        exp_x25519 = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
        assert lines[pos] == exp_x25519 and lines[pos + 1] == exp_x25519, lines[pos:pos + 2]
        assert lines[pos + 2] == "-1", lines[pos + 2]
        pos += 3
        # Ed25519 RFC 8032 tests 1..3
        assert lines[pos] == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"; pos += 1
        assert lines[pos] == "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"; pos += 1
        assert lines[pos] == "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"; pos += 1
        assert lines[pos] == "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"; pos += 1
        assert lines[pos] == "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"; pos += 1
        assert lines[pos] == "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"; pos += 1
        # P-256 RFC 5903
        assert lines[pos] == "04dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c37725811805271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3"; pos += 1
        assert lines[pos] == "04d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf6356fbf3ca366cc23e8157854c13c58d6aac23f046ada30f8353e74f33039872ab"; pos += 1
        exp_p256_sh = "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de"
        assert lines[pos] == exp_p256_sh and lines[pos + 1] == exp_p256_sh; pos += 2
        # AES-128-GCM & AES-256-GCM CRCs
        for idx, n in enumerate(aes_lengths):
            assert int(lines[pos]) == exp_aes128[idx], (flags, "aes128", n, lines[pos], exp_aes128[idx])
            assert int(lines[pos + 1]) == exp_aes256[idx], (flags, "aes256", n, lines[pos + 1], exp_aes256[idx])
            pos += 2
        # ChaCha20-Poly1305 CRCs
        for idx, n in enumerate(chacha_lengths):
            assert int(lines[pos]) == exp_chacha[idx], (flags, "chacha", n, lines[pos], exp_chacha[idx])
            pos += 1
        assert lines[pos] == "KATS_OK", lines[pos:]
    print("[PASS] Phase 3 KATs: SHA-512, HMAC-384/512, HKDF, X25519, Ed25519, P-256, multi-block AES-GCM & ChaCha20-Poly1305")


def test_chacha_blocks(td: str):
    # Independent Node/OpenSSL chacha20-poly1305 output for this 65-byte
    # message. The first 64 bytes and final byte take different XOR paths.
    sealed = bytes.fromhex(
        "18b94032a9e3a0d61b68566aa34e4028e8a0e1e6f5b84d4bf4e1e60936286b43"
        "52292a4ef5cb1a7ab5a8720f48232e13ab91c46dea686ff9351370440da864f202"
        "2ccbe3b886762618e1a90a504d9c0331"
    )
    src = """
import * as crypto from "crypto";
function main() {
    let key: u8[32] = [0; 32];
    let iv: u8[12] = [0; 12];
    let aad: u8[3] = [1, 2, 3];
    let msg: u8[65] = [0; 65];
    let sealed: u8[81] = [0; 81];
    let plain: u8[65] = [0; 65];
    for (let i = 0; i < 32; i += 1) { key[i] = i as u8; }
    for (let i = 0; i < 65; i += 1) { msg[i] = i as u8; }
    const n = crypto.chacha20Poly1305Encrypt(key, iv, aad, msg, sealed);
    println(n);
    for (let i = 0; i < n; i += 1) { println(sealed[i] as i64); }
    const m = crypto.chacha20Poly1305Decrypt(key, iv, aad, sealed, plain);
    println(m);
    for (let i = 0; i < m; i += 1) { println(plain[i] as i64); }
}
"""
    for flags in ([], ["--release", "--single-core"]):
        out = build_and_run(td, "chacha_blocks", src, flags=flags)
        assert list(map(int, out.splitlines())) == [81, *sealed, 65, *range(65)], out
    print("[PASS] ChaCha20-Poly1305 full block and tail match OpenSSL")


def test_crc32_lengths(td: str):
    # Include empty, scalar, SIMD and merge boundaries plus every byte tail.
    src = """
import * as gzip from "gzip";
function main() {
    let buf = Vec<u8>.new();
    for (let i = 0; i <= 513; i += 1) {
        println(gzip.crc32(buf));
        buf.push(((i * 17 + 5) & 255) as u8);
    }
}
"""
    data = bytes((i * 17 + 5) & 255 for i in range(513))
    expected = [zlib.crc32(data[:n]) for n in range(514)]
    for flags in ([], ["--release", "--single-core"]):
        out = build_and_run(td, "crc32_lengths", src, flags=flags)
        assert list(map(int, out.splitlines())) == expected, out
    if sys.platform == "linux" and os.uname().machine == "x86_64" and shutil.which("qemu-x86_64"):
        # Exercise the portable paths on hosts that normally use AVX2.
        for cpu in ("qemu64", "Westmere"):
            cmd = ["qemu-x86_64", "-cpu", cpu, os.path.join(td, "crc32_lengths.bin")]
            out = subprocess.check_output(cmd, text=True, timeout=10)
            assert list(map(int, out.splitlines())) == expected, (cpu, out)
    print("[PASS] CRC32 lengths 0 through 513 match zlib")


def test_gzip_and_ipv6(td: str):
    """Issue #553: gzip.decompress/inflate/deflate (stored, fixed, dynamic, truncated, two-member)
    and IPv6 tcpListen6/tcpConnect6/udpBind6/udpSendTo6/udpRecvFrom6 over ::1."""
    # Generate stored (level 0), fixed (tiny), and dynamic (large structured) raw deflate & gzip streams
    plain_stored = b"STORED-BLOCK-0123456789" * 4
    c_stored = zlib.compressobj(level=0, wbits=-15)
    raw_stored = c_stored.compress(plain_stored) + c_stored.flush()

    plain_fixed = b"hello fixed huffman"
    c_fixed = zlib.compressobj(level=6, wbits=-15)
    raw_fixed = c_fixed.compress(plain_fixed) + c_fixed.flush()

    plain_dyn = (b"The quick brown fox jumps over the lazy dog 0123456789! " * 55)
    c_dyn = zlib.compressobj(level=9, wbits=-15)
    raw_dyn = c_dyn.compress(plain_dyn) + c_dyn.flush()
    cut_dyn = raw_dyn[: max(4, len(raw_dyn) // 2)]

    gz_two = gzip.compress(b"hello ") + gzip.compress(b"world!\n")

    def write_bin(name: str, data: bytes) -> str:
        p = os.path.join(td, name)
        with open(p, "wb") as f:
            f.write(data)
        return p

    p_stored = write_bin("stored.raw", raw_stored)
    p_fixed = write_bin("fixed.raw", raw_fixed)
    p_dyn = write_bin("dyn.raw", raw_dyn)
    p_cut = write_bin("cut.raw", cut_dyn)
    p_two = write_bin("two.gz", gz_two)
    p_luma_gz = os.path.join(td, "luma_out.gz")
    p_luma_raw = os.path.join(td, "luma_out.raw")

    def luma_bytes_lit(b: bytes) -> str:
        return ", ".join(str(x) for x in b)

    src = f"""
import * as gzip from "gzip";
import * as fs from "fs";

function takeBytes(src: readonly u8[], n: i64): Vec<u8> {{
    let v = Vec<u8>.new();
    for (let i = 0; i < n; i += 1) {{
        v.push(src[i]);
    }}
    return v;
}}

function main(): i64 {{
    let out: u8[8192] = [0; 8192];

    let rawStored: u8[{len(raw_stored)}] = [{luma_bytes_lit(raw_stored)}];
    const nStored = gzip.inflate(rawStored, out);
    assert(nStored == {len(plain_stored)});
    const vStored = takeBytes(out, nStored);
    println(gzip.crc32(vStored));

    let rawFixed: u8[{len(raw_fixed)}] = [{luma_bytes_lit(raw_fixed)}];
    const nFixed = gzip.inflate(rawFixed, out);
    assert(nFixed == {len(plain_fixed)});
    const vFixed = takeBytes(out, nFixed);
    println(gzip.crc32(vFixed));

    let rawDyn: u8[{len(raw_dyn)}] = [{luma_bytes_lit(raw_dyn)}];
    const nDyn = gzip.inflate(rawDyn, out);
    assert(nDyn == {len(plain_dyn)});
    const vDyn = takeBytes(out, nDyn);
    println(gzip.crc32(vDyn));

    // Truncated deflate stream must return an error (< 0)
    let rawCut: u8[{len(cut_dyn)}] = [{luma_bytes_lit(cut_dyn)}];
    const nCut = gzip.inflate(rawCut, out);
    assert(nCut < 0);
    println(nCut);

    // Two-member gzip stream must concatenate both members
    let gzTwo: u8[{len(gz_two)}] = [{luma_bytes_lit(gz_two)}];
    const nTwo = gzip.decompress(gzTwo, out);
    assert(nTwo == 13);
    const vTwo = takeBytes(out, nTwo);
    println(gzip.crc32(vTwo));

    // Roundtrip compress/decompress & deflate/inflate on 3000-byte repetitive payload
    let big: u8[3000] = [0; 3000];
    for (let i = 0; i < 3000; i += 1) {{
        big[i] = (65 + ((i * 7 + (i / 31)) % 26)) as u8;
    }}
    let compGz: u8[4096] = [0; 4096];
    let compRaw: u8[4096] = [0; 4096];
    let back: u8[4096] = [0; 4096];
    const gzLen = gzip.compress(big, compGz);
    assert(gzLen > 18 && gzLen < 3000);
    fs.writeBytes("{p_luma_gz}", compGz, gzLen);
    const vCompGz = takeBytes(compGz, gzLen);
    const decGz = gzip.decompress(vCompGz, back);
    assert(decGz == 3000);
    for (let i = 0; i < 3000; i += 1) {{ assert(back[i] == big[i]); }}

    const rawLen = gzip.deflate(big, compRaw);
    assert(rawLen > 0 && rawLen < 3000);
    fs.writeBytes("{p_luma_raw}", compRaw, rawLen);
    const vCompRaw = takeBytes(compRaw, rawLen);
    const decRaw = gzip.inflate(vCompRaw, back);
    assert(decRaw == 3000);
    for (let i = 0; i < 3000; i += 1) {{ assert(back[i] == big[i]); }}

    println("GZIP_OK");
    return 0;
}}
"""
    for flags in ([], ["--release", "--single-core"]):
        out = build_and_run(td, "gzip_full", src, flags=flags)
        lines = out.strip().splitlines()
        assert int(lines[0]) == zlib.crc32(plain_stored), lines
        assert int(lines[1]) == zlib.crc32(plain_fixed), lines
        assert int(lines[2]) == zlib.crc32(plain_dyn), lines
        assert int(lines[3]) < 0, lines
        assert int(lines[4]) == zlib.crc32(b"hello world!\n"), lines
        assert lines[5] == "GZIP_OK", lines
        expected_big = bytes(65 + ((i * 7 + (i // 31)) % 26) for i in range(3000))
        assert gzip.decompress(open(p_luma_gz, "rb").read()) == expected_big
        assert zlib.decompress(open(p_luma_raw, "rb").read(), -15) == expected_big
    print("[PASS] Phase 3 GZIP/DEFLATE: stored/fixed/dynamic/truncated/two-member & roundtrip")

    # IPv6 loopback test: tcpListen6, tcpConnect6, udpBind6, udpSendTo6, udpRecvFrom6
    try:
        tcp6_port = find_free_port(socket.AF_INET6, socket.SOCK_STREAM, "::1")
        udp6_a = find_free_port(socket.AF_INET6, socket.SOCK_DGRAM, "::1")
        udp6_b = find_free_port(socket.AF_INET6, socket.SOCK_DGRAM, "::1")
    except OSError as exc:
        print(f"SKIP IPv6 socket tests: ::1 unavailable ({exc})")
        return

    ipv6_src = f"""
import * as net from "net";

function main(): i64 {{
    // 1. IPv6 UDP loopback via udpBind6 / udpSendTo6 / udpRecvFrom6
    const u1 = net.udpBind6("::1", {udp6_a});
    const u2 = net.udpBind6("::1", {udp6_b});
    assert(u1 >= 0 && u2 >= 0);
    let msg: u8[7] = [73, 80, 118, 54, 85, 68, 80]; // "IPv6UDP"
    assert(net.udpSendTo6(u1, msg, 7, "::1", {udp6_b}) == 7);
    let rbuf: u8[32] = [0; 32];
    const rn = net.udpRecvFrom6(u2, rbuf);
    assert(rn == 7);
    for (let i = 0; i < 7; i += 1) {{ assert(rbuf[i] == msg[i]); }}
    net.close(u1);
    net.close(u2);

    // 2. IPv6 TCP loopback via tcpListen6 / tcpConnect6 / tcpAccept
    const srv = net.tcpListen6("::1", {tcp6_port});
    assert(srv >= 0);
    const cli = net.tcpConnect6("::1", {tcp6_port});
    assert(cli >= 0);
    const acc = net.tcpAccept(srv);
    assert(acc >= 0);
    assert(net.send(cli, "HELLO_V6") == 8);
    assert(net.recv(acc, 64) == "HELLO_V6");
    assert(net.send(acc, "ACK_V6") == 6);
    assert(net.recv(cli, 64) == "ACK_V6");
    net.close(acc);
    net.close(cli);
    net.close(srv);
    println("IPV6_OK");
    return 0;
}}
"""
    out = build_and_run(td, "ipv6_loopback", ipv6_src)
    assert out.strip() == "IPV6_OK", out
    print("[PASS] Phase 3 IPv6: tcpListen6, tcpConnect6, udpBind6, udpSendTo6, udpRecvFrom6")


def _terminate_proc(proc: subprocess.Popen | None) -> None:
    if proc is None:
        return
    if proc.poll() is None:
        proc.kill()
        proc.wait()
    for pipe in (proc.stdin, proc.stdout, proc.stderr):
        if pipe is not None:
            try:
                pipe.close()
            except OSError:
                pass


def _wait_listening(proc: subprocess.Popen, label: str, timeout: float = 5.0) -> str:
    """Block until server prints LISTENING (or fail immediately on LISTEN_ERR / EOF / timeout)."""
    assert proc.stdout is not None
    if os.name != "nt":
        ready, _, _ = select.select([proc.stdout], [], [], timeout)
        assert ready, f"{label}: server did not print LISTENING within {timeout}s"
    line = proc.stdout.readline()
    assert line.strip() == "LISTENING", f"{label}: server did not listen: {line!r}"
    return line


def test_phase4_tls_9versions(td: str):
    srv_lm = os.path.join(td, "tls_srv.lm")
    cli_lm = os.path.join(td, "tls_cli.lm")
    srv_bin = os.path.join(td, "tls_srv")
    cli_bin = os.path.join(td, "tls_cli")
    open(srv_lm, "w", encoding="utf-8").write("""
import * as tls from "tls";
import * as os from "os";
function main(): i64 {
    const mode = os.argStr(1);
    const ver = os.argStr(2);
    let port = 0;
    try { port = i64.parse(os.argStr(3))?; } catch (e) { return 3; }
    let v: i64 = 0x0304;
    if (ver == "1.2") { v = 0x0303; }
    else if (ver == "1.1") { v = 0x0302; }
    else if (ver == "1.0") { v = 0x0301; }
    else if (ver == "ssl3") { v = 0x0300; }
    else if (ver == "ssl2") { v = 0x0002; }
    else if (ver == "d1.3") { v = 0xFEFC; }
    else if (ver == "d1.2") { v = 0xFEFD; }
    else if (ver == "d1.0") { v = 0xFEFF; }
    let srv: i64 = -1;
    if (mode == "default") { srv = tls.listen("127.0.0.1", port, "", ""); }
    else if (mode == "dtls") { srv = tls.dtlsListen("127.0.0.1", port, "", "", v, v); }
    else { srv = tls.listenVersion("127.0.0.1", port, "", "", v, v); }
    if (srv < 0) { println("LISTEN_ERR"); return 2; }
    println("LISTENING");
    let c: i64 = -1;
    if (mode == "dtls") { c = tls.dtlsAccept(srv); }
    else { c = tls.accept(srv); }
    if (c < 0) { println("ACCEPT_ERR"); tls.close(srv); return 1; }
    const msg = tls.recv(c, 256);
    tls.send(c, "PONG");
    print(tls.protocolVersion(c)); print(":"); println(msg);
    tls.close(c); tls.close(srv);
    return 0;
}
""")
    open(cli_lm, "w", encoding="utf-8").write("""
import * as tls from "tls";
import * as os from "os";
function main(): i64 {
    const mode = os.argStr(1);
    const ver = os.argStr(2);
    const host = os.argStr(3);
    let port = 0;
    try { port = i64.parse(os.argStr(4))?; } catch (e) { return 3; }
    let v: i64 = 0x0304;
    if (ver == "1.2") { v = 0x0303; }
    else if (ver == "1.1") { v = 0x0302; }
    else if (ver == "1.0") { v = 0x0301; }
    else if (ver == "ssl3") { v = 0x0300; }
    else if (ver == "ssl2") { v = 0x0002; }
    else if (ver == "d1.3") { v = 0xFEFC; }
    else if (ver == "d1.2") { v = 0xFEFD; }
    else if (ver == "d1.0") { v = 0xFEFF; }
    let c: i64 = -1;
    if (mode == "default") { c = tls.connect(host, port); }
    else if (mode == "dtls") { c = tls.dtlsConnect(host, port, v, v); }
    else { c = tls.connectVersion(host, port, v, v); }
    if (c < 0) { println("CONNECT_ERR"); return 1; }
    tls.send(c, "PING");
    const rep = tls.recv(c, 256);
    print(tls.protocolVersion(c)); print(":"); println(rep);
    tls.close(c);
    return 0;
}
""")
    subprocess.check_call([LUMA, "build", srv_lm, "-o", srv_bin], stdout=subprocess.DEVNULL)
    subprocess.check_call([LUMA, "build", cli_lm, "-o", cli_bin], stdout=subprocess.DEVNULL)

    cases = [
        ("default", "1.3", "default", "1.3", "127.0.0.1", 0x0304),
        ("default", "1.3", "default", "1.3", "localhost", 0x0304),  # Issue #553: tls.connect with host name
        ("tcp", "1.3", "tcp", "1.3", "127.0.0.1", 0x0304),
        ("tcp", "1.2", "tcp", "1.2", "127.0.0.1", 0x0303),
        ("tcp", "1.1", "tcp", "1.1", "127.0.0.1", 0x0302),
        ("tcp", "1.0", "tcp", "1.0", "127.0.0.1", 0x0301),
        ("tcp", "ssl3", "tcp", "ssl3", "127.0.0.1", 0x0300),
        ("tcp", "ssl2", "tcp", "ssl2", "127.0.0.1", 0x0002),
        ("dtls", "d1.3", "dtls", "d1.3", "127.0.0.1", 0xFEFC),
        ("dtls", "d1.2", "dtls", "d1.2", "127.0.0.1", 0xFEFD),
        ("dtls", "d1.0", "dtls", "d1.0", "127.0.0.1", 0xFEFF),
    ]
    for sm, sv, cm, cv, host, exp_v in cases:
        p = find_free_port(socktype=socket.SOCK_DGRAM if sm == "dtls" else socket.SOCK_STREAM)
        ps = subprocess.Popen([srv_bin, sm, sv, str(p)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        pc = None
        try:
            _wait_listening(ps, f"{sm}/{sv}")
            pc = subprocess.Popen([cli_bin, cm, cv, host, str(p)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            co, _ = pc.communicate(timeout=4)
            so, _ = ps.communicate(timeout=3)
            assert ps.returncode == 0 and pc.returncode == 0, (sm, sv, host, so, co)
            assert so.strip() == f"{exp_v}:PING" and co.strip() == f"{exp_v}:PONG", (sm, sv, host, so, co)
        finally:
            _terminate_proc(pc)
            _terminate_proc(ps)

    # Issue #319: Security boundary — default tls.listen MUST listen, explicitly reject
    # TLS 1.0, TLS 1.1, SSL 3.0 and SSL 2.0 with ACCEPT_ERR, and still accept TLS 1.2.
    for legacy_ver in ("1.0", "1.1", "ssl3", "ssl2"):
        p = find_free_port()
        ps = subprocess.Popen([srv_bin, "default", "1.3", str(p)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        pc = None
        try:
            _wait_listening(ps, f"reject-{legacy_ver}")
            pc = subprocess.Popen([cli_bin, "tcp", legacy_ver, "127.0.0.1", str(p)],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            co, _ = pc.communicate(timeout=4)
            so, _ = ps.communicate(timeout=3)
            assert ps.returncode == 1 and so.strip() == "ACCEPT_ERR", (legacy_ver, ps.returncode, so)
            assert pc.returncode != 0, (legacy_ver, pc.returncode, co)
        finally:
            _terminate_proc(pc)
            _terminate_proc(ps)

        # Verify default server still accepts TLS 1.2 cleanly after each legacy rejection
        p2 = find_free_port()
        ps2 = subprocess.Popen([srv_bin, "default", "1.3", str(p2)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        pc2 = None
        try:
            _wait_listening(ps2, f"accept-1.2-after-{legacy_ver}")
            pc2 = subprocess.Popen([cli_bin, "tcp", "1.2", "127.0.0.1", str(p2)],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            co2, _ = pc2.communicate(timeout=4)
            so2, _ = ps2.communicate(timeout=3)
            assert ps2.returncode == 0 and pc2.returncode == 0, (legacy_ver, so2, co2)
            assert so2.strip() == f"{0x0303}:PING" and co2.strip() == f"{0x0303}:PONG", (so2, co2)
        finally:
            _terminate_proc(pc2)
            _terminate_proc(ps2)

    print("[PASS] Phase 4: All 9 SSL/TLS/DTLS versions + strict TLS 1.2+ security default + hostname connect")

    if shutil.which("openssl"):
        for sm, sv, flag in [("tcp", "1.3", "-tls1_3"), ("tcp", "1.2", "-tls1_2"), ("dtls", "d1.2", "-dtls1_2")]:
            p = find_free_port(socktype=socket.SOCK_DGRAM if sm == "dtls" else socket.SOCK_STREAM)
            ps = subprocess.Popen([srv_bin, sm, sv, str(p)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            pc = None
            try:
                _wait_listening(ps, f"openssl-{flag}")
                pc = subprocess.Popen(
                    ["openssl", "s_client", "-connect", f"127.0.0.1:{p}", flag, "-quiet"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                )
                co, ce = pc.communicate(input="OSSL_OK\n", timeout=4)
                so, _ = ps.communicate(timeout=3)
                assert ps.returncode == 0 and "OSSL_OK" in so and "PONG" in co, (flag, so, co, ce)
            finally:
                _terminate_proc(pc)
                _terminate_proc(ps)
        print("[PASS] Phase 4: OpenSSL CLI interop (TLS 1.3, TLS 1.2, DTLS 1.2)")


def main():
    with tempfile.TemporaryDirectory() as td:
        test_core_language(td)
        test_phase3_stdlib(td)
        test_crypto_kats(td)
        test_chacha_blocks(td)
        test_crc32_lengths(td)
        test_gzip_and_ipv6(td)
        test_phase4_tls_9versions(td)


if __name__ == "__main__":
    main()
