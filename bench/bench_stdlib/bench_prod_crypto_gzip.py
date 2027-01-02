#!/usr/bin/env python3
"""
Production Crypto + GZIP + CRC32 Benchmark across installed languages on macOS ARM64:
  - GZIP Compress (phrase)   (64 KiB x 128  =   8 MiB) + compressed byte size
  - GZIP Decompress (phrase) (64 KiB x 128  =   8 MiB)
  - GZIP Compress (text)     (64 KiB x 128  =   8 MiB) + compressed byte size
  - GZIP Decompress (text)   (64 KiB x 128  =   8 MiB)
  - CRC32                    (64 KiB x 4096 = 256 MiB)
  - AES-128-GCM Enc          (64 KiB x 1024 =  64 MiB)
  - ChaCha20-Poly1305        (64 KiB x 512  =  32 MiB)
  - X25519 public-key derivation (1,000 ops)
  - SHA-384                  (64 KiB x 512  =  32 MiB)

Every language is built with maximum optimization flags and verified for exact output
against Python reference digests, decoded streams, CRC32 sums, and RFC 7748 X25519 vectors.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import math
import os
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "bench"))
sys.path.insert(0, str(HERE))
import bench_tools
import verify_stdlib as vs

LUMA = str(ROOT / "build" / "luma")
CLANG = bench_tools.tool_name("clang")
CLANGXX = bench_tools.tool_name("clang++")
RUSTC = bench_tools.tool_name("rustc")
ZIG = bench_tools.tool_name("zig")
GO = bench_tools.tool_name("go")
SWIFTC = bench_tools.tool_name("swiftc")
JAVAC = bench_tools.tool_name("javac")
JAVA = bench_tools.tool_name("java")
BUN = bench_tools.tool_name("bun")
NODE = bench_tools.tool_name("node")
DENO = bench_tools.tool_name("deno")
PHP = bench_tools.tool_name("php")
RUBY = bench_tools.tool_name("ruby")
PYTHON = bench_tools.tool_name("python3")

OUT_JSON = HERE / "results_prod_crypto_gzip.json"

METRICS = ["gz_enc", "gz_dec", "gz_text_enc", "gz_text_dec", "crc32", "aes_gcm", "chacha", "x25519", "sha384"]
LABELS = {
    "gz_enc": "GZIP Enc (phrase)",
    "gz_dec": "GZIP Dec (phrase)",
    "gz_text_enc": "GZIP Enc (text)",
    "gz_text_dec": "GZIP Dec (text)",
    "crc32": "CRC32",
    "aes_gcm": "AES-GCM",
    "chacha": "ChaCha20",
    "x25519": "X25519",
    "sha384": "SHA-384",
}

GZIP_LEVELS = {
    "Luma": "fixed Huffman (single fast mode)",
    "C": "zlib default (level 6)",
    "C (zlib -1)": "zlib level 1 (fast)",
    "C++": "zlib default (level 6)",
    "Go": "compress/gzip default (level 6)",
    "Swift": "zlib default (level 6)",
    "Java": "java.util.zip default (level 6)",
    "Bun": "zlib default (level 6)",
    "Node.js": "zlib default (level 6)",
    "Deno": "zlib default (level 6)",
    "PHP": "zlib default (level 6)",
    "Ruby": "zlib default (level 6)",
    "Python": "zlib default (level 9 via gzip.compress)",
}

FIXTURES = vs.make_gzip_fixtures()
PHRASE_DATA = FIXTURES["phrase"]
TEXT_DATA = FIXTURES["text"]
REF = vs.prod_reference_values(PHRASE_DATA)


def write_fixtures(folder: Path) -> None:
    (folder / "phrase.bin").write_bytes(PHRASE_DATA)
    (folder / "text.bin").write_bytes(TEXT_DATA)


def run_cmd(cmd, cwd=None, env=None, timeout=120):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)


def parse_kv(stdout: str) -> tuple[dict[str, float], dict[str, str]]:
    """Parse timing metrics (`metric=ms`) and verification fields (`field=value`)."""
    times: dict[str, float] = {}
    meta: dict[str, str] = {}
    for raw in stdout.strip().splitlines():
        if "=" not in raw:
            continue
        k, v = raw.strip().split("=", 1)
        if k in METRICS:
            if k in times:
                raise ValueError(f"duplicate metric {k!r}")
            val = float(v)
            if not math.isfinite(val) or val <= 0.0:
                raise ValueError(f"invalid timing for {k!r}: {v!r}")
            times[k] = val
        else:
            meta[k] = v
    return times, meta


def verify_run_outputs(name: str, run_dir: Path, times: dict[str, float], meta: dict[str, str]) -> dict[str, int]:
    """Verify every reported kernel's actual output bytes/digests/sums against Python reference."""
    if not times:
        raise ValueError(f"[{name}] no metrics reported")
    sizes: dict[str, int] = {}

    if "gz_enc" in times or "gz_dec" in times:
        enc_path = run_dir / "encoded.gz"
        dec_path = run_dir / "decoded.bin"
        if not enc_path.is_file() or not dec_path.is_file():
            raise ValueError(f"[{name}] missing encoded.gz or decoded.bin")
        enc_bytes = enc_path.read_bytes()
        if gzip.decompress(enc_bytes) != PHRASE_DATA:
            raise ValueError(f"[{name}] encoded.gz does not decompress to phrase fixture")
        if dec_path.read_bytes() != PHRASE_DATA:
            raise ValueError(f"[{name}] decoded.bin mismatch (partial or corrupt inflate)")
        sizes["gz_bytes"] = len(enc_bytes)

    if "gz_text_enc" in times or "gz_text_dec" in times:
        enc_path = run_dir / "encoded_text.gz"
        dec_path = run_dir / "decoded_text.bin"
        if not enc_path.is_file() or not dec_path.is_file():
            raise ValueError(f"[{name}] missing encoded_text.gz or decoded_text.bin")
        enc_bytes = enc_path.read_bytes()
        if gzip.decompress(enc_bytes) != TEXT_DATA:
            raise ValueError(f"[{name}] encoded_text.gz does not decompress to text fixture")
        if dec_path.read_bytes() != TEXT_DATA:
            raise ValueError(f"[{name}] decoded_text.bin mismatch (partial or corrupt inflate)")
        sizes["gz_text_bytes"] = len(enc_bytes)

    if "crc32" in times:
        got_crc = meta.get("crc32_sum")
        if got_crc is None or int(got_crc) != REF["crc32_sum"]:
            raise ValueError(f"[{name}] crc32_sum mismatch: got {got_crc!r}, expected {REF['crc32_sum']}")

    if "aes_gcm" in times:
        p = run_dir / "aes_gcm.bin"
        if not p.is_file():
            raise ValueError(f"[{name}] missing aes_gcm.bin")
        blob = p.read_bytes()
        digest = hashlib.sha256(blob).hexdigest()
        if len(blob) != len(PHRASE_DATA) + 16 or digest != REF["aes_gcm_sha256"]:
            raise ValueError(f"[{name}] aes_gcm ciphertext/tag mismatch: len={len(blob)} sha256={digest}")

    if "chacha" in times:
        p = run_dir / "chacha.bin"
        if not p.is_file():
            raise ValueError(f"[{name}] missing chacha.bin")
        blob = p.read_bytes()
        digest = hashlib.sha256(blob).hexdigest()
        if len(blob) != len(PHRASE_DATA) + 16 or digest != REF["chacha_sha256"]:
            raise ValueError(f"[{name}] chacha ciphertext/tag mismatch: len={len(blob)} sha256={digest}")

    if "x25519" in times:
        got_pub = meta.get("x25519_hex")
        if got_pub is None and (run_dir / "x25519.bin").is_file():
            got_pub = (run_dir / "x25519.bin").read_bytes().hex()
        if got_pub != REF["x25519_hex"]:
            raise ValueError(f"[{name}] x25519 public key mismatch: got {got_pub!r}, expected {REF['x25519_hex']!r}")

    if "sha384" in times:
        got_sha = meta.get("sha384_hex")
        if got_sha != REF["sha384_hex"]:
            raise ValueError(f"[{name}] sha384 mismatch: got {got_sha!r}, expected {REF['sha384_hex']!r}")

    return sizes


def _exec_and_verify(name: str, cmd: list[str], work_root: Path, timeout: int = 120):
    with tempfile.TemporaryDirectory(dir=work_root) as rdir:
        run_dir = Path(rdir)
        write_fixtures(run_dir)
        r = run_cmd(cmd, cwd=str(run_dir), timeout=timeout)
        if r.returncode != 0:
            raise RuntimeError(f"[{name}] command {cmd} exited {r.returncode}:\n{r.stderr or r.stdout}")
        times, meta = parse_kv(r.stdout)
        sizes = verify_run_outputs(name, run_dir, times, meta)
        return times, sizes


def bench_luma(td: Path):
    src = td / "bench.lm"
    exe = td / "bench_luma"
    if not exe.is_file():
        src.write_text(r'''
import * as crypto from "crypto";
import * as fs from "fs";
import * as gzip from "gzip";
import * as time from "time";

function main(): i64 {
    const N: i64 = 65536;
    let data = Vec<u8>.zeroed(N);
    let textData = Vec<u8>.zeroed(N);
    if (fs.readBytes("phrase.bin", data) != N) { return 2; }
    if (fs.readBytes("text.bin", textData) != N) { return 3; }

    let gz = Vec<u8>.zeroed(N + 8192);
    let dec = Vec<u8>.zeroed(N + 4096);
    let enc = Vec<u8>.zeroed(N + 64);
    let sb = StringBuilder.new();
    for (let i: i64 = 0; i < N; i = i + 1) {
        sb.appendByte(data[i]);
    }
    const dataStr = sb.toString();

    // 1. GZIP Compress + Decompress (phrase)
    let gzLen: i64 = gzip.compress(data, gz);
    let t0 = time.nowNs();
    let acc: i64 = 0;
    for (let i: i64 = 0; i < 128; i = i + 1) {
        gzLen = gzip.compress(data, gz);
        acc = acc + gzLen;
    }
    let t1 = time.nowNs();
    println("gz_enc=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("encoded.gz", gz, gzLen);

    let gzTrim = Vec<u8>.new();
    for (let i: i64 = 0; i < gzLen; i = i + 1) { gzTrim.push(gz[i]); }
    let dLen: i64 = gzip.decompress(gzTrim, dec);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 128; i = i + 1) {
        dLen = gzip.decompress(gzTrim, dec);
        acc = acc + dLen;
    }
    t1 = time.nowNs();
    println("gz_dec=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("decoded.bin", dec, dLen);

    // 2. GZIP Compress + Decompress (ordinary text)
    let tgzLen: i64 = gzip.compress(textData, gz);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 128; i = i + 1) {
        tgzLen = gzip.compress(textData, gz);
        acc = acc + tgzLen;
    }
    t1 = time.nowNs();
    println("gz_text_enc=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("encoded_text.gz", gz, tgzLen);

    let tgzTrim = Vec<u8>.new();
    for (let i: i64 = 0; i < tgzLen; i = i + 1) { tgzTrim.push(gz[i]); }
    let tdLen: i64 = gzip.decompress(tgzTrim, dec);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 128; i = i + 1) {
        tdLen = gzip.decompress(tgzTrim, dec);
        acc = acc + tdLen;
    }
    t1 = time.nowNs();
    println("gz_text_dec=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("decoded_text.bin", dec, tdLen);

    // 3. CRC32 (256 MiB)
    acc = acc + gzip.crc32(data);
    let crcSum: i64 = 0;
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 4096; i = i + 1) {
        crcSum = crcSum + gzip.crc32(data);
    }
    t1 = time.nowNs();
    println("crc32=" + ((t1 - t0) as f64 / 1000000.0).toString());
    println("crc32_sum=" + crcSum.toString());

    // 4. AES-128-GCM Encrypt (64 MiB) with counter nonce iv[10..11] = i
    let key16: u8[16] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16];
    let key32: u8[32] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32];
    let iv12: u8[12] = [0; 12];
    let empty = Vec<u8>.new();
    let encLen: i64 = crypto.aes128GcmEncrypt(key16, iv12, empty, data, enc);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 1024; i = i + 1) {
        iv12[10] = ((i >> 8) & 255) as u8;
        iv12[11] = (i & 255) as u8;
        encLen = crypto.aes128GcmEncrypt(key16, iv12, empty, data, enc);
        acc = acc + encLen;
    }
    t1 = time.nowNs();
    println("aes_gcm=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("aes_gcm.bin", enc, encLen);

    // 5. ChaCha20-Poly1305 Encrypt (32 MiB) with counter nonce iv[10..11] = i
    iv12[10] = 0; iv12[11] = 0;
    encLen = crypto.chacha20Poly1305Encrypt(key32, iv12, empty, data, enc);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 512; i = i + 1) {
        iv12[10] = ((i >> 8) & 255) as u8;
        iv12[11] = (i & 255) as u8;
        encLen = crypto.chacha20Poly1305Encrypt(key32, iv12, empty, data, enc);
        acc = acc + encLen;
    }
    t1 = time.nowNs();
    println("chacha=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("chacha.bin", enc, encLen);

    // 6. X25519 public-key derivation (1,000 ops)
    let priv: u8[32] = [0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a];
    let pubk: u8[32] = [0; 32];
    crypto.x25519Public(priv, pubk);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 1000; i = i + 1) {
        crypto.x25519Public(priv, pubk);
        acc = acc + (pubk[0] as i64);
    }
    t1 = time.nowNs();
    println("x25519=" + ((t1 - t0) as f64 / 1000000.0).toString());
    fs.writeBytes("x25519.bin", pubk, 32);

    // 7. SHA-384 (32 MiB)
    let h = crypto.sha384(dataStr);
    acc = acc + (h.len() as i64);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 512; i = i + 1) {
        h = crypto.sha384(dataStr);
        acc = acc + (h[0] as i64);
    }
    t1 = time.nowNs();
    println("sha384=" + ((t1 - t0) as f64 / 1000000.0).toString());
    println("sha384_hex=" + h);

    if (acc == 0) { println("z"); }
    return 0;
}
''')
        r = run_cmd([LUMA, "build", "--release", str(src), "-o", str(exe)])
        if r.returncode != 0:
            raise RuntimeError(f"luma build failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Luma", [str(exe)], td)


def bench_c_like(td: Path, compiler: str, ext: str, name: str, gz_level: int | None = None):
    level_expr = "Z_DEFAULT_COMPRESSION" if gz_level is None else str(int(gz_level))
    src = td / f"bench_{name}.{ext}"
    exe = td / f"bench_{name}"
    if not exe.is_file():
        code = r'''
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <zlib.h>
#include <openssl/evp.h>
#include <openssl/sha.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static void check(int ok, const char *msg) {
    if (!ok) { fprintf(stderr, "check failed: %s\n", msg); exit(2); }
}

static void read_exact(const char *path, uint8_t *buf, size_t n) {
    FILE *f = fopen(path, "rb");
    check(f != NULL, path);
    check(fread(buf, 1, n, f) == n, "fread");
    fclose(f);
}

static void write_exact(const char *path, const void *buf, size_t n) {
    FILE *f = fopen(path, "wb");
    check(f != NULL, path);
    check(fwrite(buf, 1, n, f) == n, "fwrite");
    check(fclose(f) == 0, "fclose");
}

static size_t gz_compress_buf(const uint8_t *in, size_t inlen, uint8_t *out, size_t outcap) {
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    check(deflateInit2(&strm, __GZ_LEVEL__, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY) == Z_OK, "deflateInit2");
    strm.next_in = (Bytef*)in;
    strm.avail_in = (uInt)inlen;
    strm.next_out = (Bytef*)out;
    strm.avail_out = (uInt)outcap;
    check(deflate(&strm, Z_FINISH) == Z_STREAM_END, "deflate");
    size_t n = strm.total_out;
    check(deflateEnd(&strm) == Z_OK, "deflateEnd");
    return n;
}

static size_t gz_decompress_buf(const uint8_t *in, size_t inlen, uint8_t *out, size_t outcap) {
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    check(inflateInit2(&strm, 15 + 16) == Z_OK, "inflateInit2");
    strm.next_in = (Bytef*)in;
    strm.avail_in = (uInt)inlen;
    strm.next_out = (Bytef*)out;
    strm.avail_out = (uInt)outcap;
    int rc = inflate(&strm, Z_FINISH);
    size_t n = strm.total_out;
    inflateEnd(&strm);
    if (rc != Z_STREAM_END) return n;
    return n;
}

int main(void) {
    const size_t N = 65536;
    uint8_t *data = (uint8_t*)malloc(N);
    uint8_t *text_data = (uint8_t*)malloc(N);
    uint8_t *gz = (uint8_t*)malloc(N + 8192);
    uint8_t *dec = (uint8_t*)malloc(N + 4096);
    uint8_t *enc = (uint8_t*)malloc(N + 64);
    read_exact("phrase.bin", data, N);
    read_exact("text.bin", text_data, N);

    volatile uint64_t acc = 0;
    size_t gzlen = gz_compress_buf(data, N, gz, N + 8192);
    double t0 = now_ms();
    for (int i = 0; i < 128; i++) gzlen = gz_compress_buf(data, N, gz, N + 8192), acc += gzlen;
    printf("gz_enc=%.3f\n", now_ms() - t0);
    write_exact("encoded.gz", gz, gzlen);

    size_t dlen = gz_decompress_buf(gz, gzlen, dec, N + 4096);
    t0 = now_ms();
    for (int i = 0; i < 128; i++) dlen = gz_decompress_buf(gz, gzlen, dec, N + 4096), acc += dlen;
    printf("gz_dec=%.3f\n", now_ms() - t0);
    write_exact("decoded.bin", dec, dlen);

    size_t tgzlen = gz_compress_buf(text_data, N, gz, N + 8192);
    t0 = now_ms();
    for (int i = 0; i < 128; i++) tgzlen = gz_compress_buf(text_data, N, gz, N + 8192), acc += tgzlen;
    printf("gz_text_enc=%.3f\n", now_ms() - t0);
    write_exact("encoded_text.gz", gz, tgzlen);

    size_t tdlen = gz_decompress_buf(gz, tgzlen, dec, N + 4096);
    t0 = now_ms();
    for (int i = 0; i < 128; i++) tdlen = gz_decompress_buf(gz, tgzlen, dec, N + 4096), acc += tdlen;
    printf("gz_text_dec=%.3f\n", now_ms() - t0);
    write_exact("decoded_text.bin", dec, tdlen);

    acc += crc32(0L, data, (uInt)N);
    uint64_t crc_sum = 0;
    t0 = now_ms();
    for (int i = 0; i < 4096; i++) crc_sum += crc32(0L, data, (uInt)N);
    printf("crc32=%.3f\n", now_ms() - t0);
    printf("crc32_sum=%llu\n", (unsigned long long)crc_sum);

    uint8_t key16[16] = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
    uint8_t key32[32] = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
    uint8_t iv12[12] = {0};
    int outl = 0, tmpl = 0;

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    check(ctx != NULL, "ctx");
    check(EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), NULL, key16, iv12) == 1, "aes init");
    check(EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N) == 1, "aes upd");
    check(EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl) == 1, "aes fin");
    check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, enc + outl + tmpl) == 1, "aes tag");
    t0 = now_ms();
    for (int i = 0; i < 1024; i++) {
        iv12[10] = (uint8_t)((i >> 8) & 255);
        iv12[11] = (uint8_t)(i & 255);
        check(EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), NULL, key16, iv12) == 1, "aes init");
        check(EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N) == 1, "aes upd");
        check(EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl) == 1, "aes fin");
        check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, enc + outl + tmpl) == 1, "aes tag");
        acc += enc[outl + tmpl];
    }
    printf("aes_gcm=%.3f\n", now_ms() - t0);
    write_exact("aes_gcm.bin", enc, (size_t)(outl + tmpl + 16));

    memset(iv12, 0, sizeof(iv12));
    check(EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, key32, iv12) == 1, "cc init");
    check(EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N) == 1, "cc upd");
    check(EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl) == 1, "cc fin");
    check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, enc + outl + tmpl) == 1, "cc tag");
    t0 = now_ms();
    for (int i = 0; i < 512; i++) {
        iv12[10] = (uint8_t)((i >> 8) & 255);
        iv12[11] = (uint8_t)(i & 255);
        check(EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, key32, iv12) == 1, "cc init");
        check(EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N) == 1, "cc upd");
        check(EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl) == 1, "cc fin");
        check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, enc + outl + tmpl) == 1, "cc tag");
        acc += enc[outl + tmpl];
    }
    printf("chacha=%.3f\n", now_ms() - t0);
    write_exact("chacha.bin", enc, (size_t)(outl + tmpl + 16));
    EVP_CIPHER_CTX_free(ctx);

    uint8_t priv[32] = {0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a};
    uint8_t pub[32]; size_t publen = 32;
    EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv, 32);
    check(pk != NULL && EVP_PKEY_get_raw_public_key(pk, pub, &publen) == 1 && publen == 32, "x25519");
    EVP_PKEY_free(pk);
    t0 = now_ms();
    for (int i = 0; i < 1000; i++) {
        pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv, 32);
        publen = 32;
        check(pk != NULL && EVP_PKEY_get_raw_public_key(pk, pub, &publen) == 1 && publen == 32, "x25519");
        EVP_PKEY_free(pk);
        acc += pub[0];
    }
    printf("x25519=%.3f\n", now_ms() - t0);
    write_exact("x25519.bin", pub, 32);

    uint8_t dig[48];
    SHA384(data, N, dig);
    t0 = now_ms();
    for (int i = 0; i < 512; i++) {
        SHA384(data, N, dig);
        acc += dig[0];
    }
    printf("sha384=%.3f\n", now_ms() - t0);
    printf("sha384_hex=");
    for (int i = 0; i < 48; i++) printf("%02x", dig[i]);
    printf("\n");

    if (acc == 0) puts("z");
    return 0;
}
'''.replace("__GZ_LEVEL__", level_expr)
        src.write_text(code)
        ssl_prefix = bench_tools.find_openssl_prefix()
        cmd = [compiler, "-O3", "-flto", "-mcpu=native"]
        if ssl_prefix:
            cmd += [f"-I{ssl_prefix}/include", f"-L{ssl_prefix}/lib"]
        cmd += [str(src), "-lcrypto", "-lz", "-o", str(exe)]
        r = run_cmd(cmd)
        if r.returncode != 0:
            raise RuntimeError(f"{name} build failed: {r.stderr or r.stdout}")
    return _exec_and_verify(name, [str(exe)], td)


def bench_go(td: Path):
    gdir = td / "gobench"
    exe = gdir / "gobench"
    if not exe.is_file():
        gdir.mkdir(exist_ok=True)
        (gdir / "go.mod").write_text("module gobench\ngo 1.22\n")
        (gdir / "main.go").write_text(r'''
package main

import (
	"bytes"
	"compress/gzip"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/sha512"
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"time"
)

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func runGzip(prefix string, src []byte, encName, decName string) {
	var gzBuf bytes.Buffer
	comp := func() []byte {
		gzBuf.Reset()
		w := gzip.NewWriter(&gzBuf)
		_, err := w.Write(src)
		must(err)
		must(w.Close())
		return gzBuf.Bytes()
	}
	gzBytes := append([]byte(nil), comp()...)
	t0 := time.Now()
	var acc uint64
	for i := 0; i < 128; i++ {
		acc += uint64(len(comp()))
	}
	fmt.Printf("%s_enc=%.3f\n", prefix, float64(time.Since(t0).Nanoseconds())/1e6)
	must(os.WriteFile(encName, gzBytes, 0600))

	out := make([]byte, len(src)+1)
	decomp := func() int {
		r, err := gzip.NewReader(bytes.NewReader(gzBytes))
		must(err)
		n, err := io.ReadFull(r, out)
		if n != len(src) || err != io.ErrUnexpectedEOF {
			panic("bad decompress length")
		}
		must(r.Close())
		return n
	}
	acc += uint64(decomp())
	t0 = time.Now()
	for i := 0; i < 128; i++ {
		acc += uint64(decomp())
	}
	fmt.Printf("%s_dec=%.3f\n", prefix, float64(time.Since(t0).Nanoseconds())/1e6)
	must(os.WriteFile(decName, out[:len(src)], 0600))
	if acc == 0 { fmt.Println("z") }
}

func main() {
	data, err := os.ReadFile("phrase.bin")
	must(err)
	textData, err := os.ReadFile("text.bin")
	must(err)

	runGzip("gz", data, "encoded.gz", "decoded.bin")
	runGzip("gz_text", textData, "encoded_text.gz", "decoded_text.bin")

	var acc uint64
	acc += uint64(crc32.ChecksumIEEE(data))
	var crcSum uint64
	t0 := time.Now()
	for i := 0; i < 4096; i++ {
		crcSum += uint64(crc32.ChecksumIEEE(data))
	}
	fmt.Printf("crc32=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)
	fmt.Printf("crc32_sum=%d\n", crcSum)

	key16 := []byte{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16}
	iv12 := make([]byte, 12)
	blk, err := aes.NewCipher(key16)
	must(err)
	gcm, err := cipher.NewGCM(blk)
	must(err)
	dst := make([]byte, 0, len(data)+32)
	dst = gcm.Seal(dst[:0], iv12, data, nil)
	t0 = time.Now()
	for i := 0; i < 1024; i++ {
		binary.BigEndian.PutUint16(iv12[10:], uint16(i))
		dst = gcm.Seal(dst[:0], iv12, data, nil)
		acc += uint64(dst[len(dst)-1])
	}
	fmt.Printf("aes_gcm=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)
	must(os.WriteFile("aes_gcm.bin", dst, 0600))

	priv := []byte{0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
		0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a}
	curve := ecdh.X25519()
	k, err := curve.NewPrivateKey(priv)
	must(err)
	pub := k.PublicKey().Bytes()
	t0 = time.Now()
	for i := 0; i < 1000; i++ {
		k, err = curve.NewPrivateKey(priv)
		must(err)
		pub = k.PublicKey().Bytes()
		acc += uint64(pub[0])
	}
	fmt.Printf("x25519=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)
	must(os.WriteFile("x25519.bin", pub, 0600))

	h := sha512.Sum384(data)
	acc += uint64(h[0])
	t0 = time.Now()
	for i := 0; i < 512; i++ {
		h = sha512.Sum384(data)
		acc += uint64(h[0])
	}
	fmt.Printf("sha384=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)
	fmt.Printf("sha384_hex=%x\n", h)
	if acc == 0 { fmt.Println("z") }
}
''')
        r = run_cmd([GO, "build", "-o", str(exe), "."], cwd=str(gdir))
        if r.returncode != 0:
            raise RuntimeError(f"go build failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Go", [str(exe)], td)


def bench_zig(td: Path):
    src = td / "bench.zig"
    exe = td / "bench_zig"
    if not exe.is_file():
        src.write_text(r'''
const std = @import("std");
const crypto = std.crypto;
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;

var g_freq: u64 = 0;
inline fn nowNs() i64 {
    const t = asm volatile ("mrs %[ret], cntvct_el0" : [ret] "=r" (-> u64));
    return @intCast((@as(u128, t) * 1_000_000_000) / g_freq);
}

pub fn main() !void {
    g_freq = asm volatile ("mrs %[ret], cntfrq_el0" : [ret] "=r" (-> u64));
    const N: usize = 65536;
    var data: [N]u8 = undefined;
    {
        const f = try std.fs.cwd().openFile("phrase.bin", .{});
        defer f.close();
        _ = try f.readAll(&data);
    }
    var enc: [N + 16]u8 = undefined;
    var acc: u64 = 0;

    // CRC32 (256 MiB)
    acc +%= std.hash.Crc32.hash(&data);
    var crc_sum: u64 = 0;
    var t0 = nowNs();
    for (0..4096) |_| crc_sum +%= std.hash.Crc32.hash(&data);
    const crc_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    // AES-128-GCM (64 MiB)
    const key16 = [16]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
    var iv12 = [12]u8{0,0,0,0,0,0,0,0,0,0,0,0};
    var tag: [16]u8 = undefined;
    crypto.aead.aes_gcm.Aes128Gcm.encrypt(enc[0..N], &tag, &data, "", iv12, key16);
    t0 = nowNs();
    for (0..1024) |i| {
        iv12[10] = @intCast((i >> 8) & 255);
        iv12[11] = @intCast(i & 255);
        crypto.aead.aes_gcm.Aes128Gcm.encrypt(enc[0..N], &tag, &data, "", iv12, key16);
        acc +%= tag[0];
    }
    const aes_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;
    @memcpy(enc[N .. N + 16], &tag);
    try std.fs.cwd().writeFile(.{ .sub_path = "aes_gcm.bin", .data = &enc });

    // ChaCha20-Poly1305 (32 MiB)
    const key32 = [32]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
    iv12 = [12]u8{0,0,0,0,0,0,0,0,0,0,0,0};
    crypto.aead.chacha_poly.ChaCha20Poly1305.encrypt(enc[0..N], &tag, &data, "", iv12, key32);
    t0 = nowNs();
    for (0..512) |i| {
        iv12[10] = @intCast((i >> 8) & 255);
        iv12[11] = @intCast(i & 255);
        crypto.aead.chacha_poly.ChaCha20Poly1305.encrypt(enc[0..N], &tag, &data, "", iv12, key32);
        acc +%= tag[0];
    }
    const chacha_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;
    @memcpy(enc[N .. N + 16], &tag);
    try std.fs.cwd().writeFile(.{ .sub_path = "chacha.bin", .data = &enc });

    // X25519 (1000 ops)
    const priv = [32]u8{0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a};
    var pubk = try crypto.dh.X25519.recoverPublicKey(priv);
    acc +%= pubk[0];
    t0 = nowNs();
    for (0..1000) |_| {
        pubk = try crypto.dh.X25519.recoverPublicKey(priv);
        acc +%= pubk[0];
    }
    const x25519_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;
    try std.fs.cwd().writeFile(.{ .sub_path = "x25519.bin", .data = &pubk });

    // SHA-384 (32 MiB)
    var dig: [48]u8 = undefined;
    crypto.hash.sha2.Sha384.hash(&data, &dig, .{});
    t0 = nowNs();
    for (0..512) |_| {
        crypto.hash.sha2.Sha384.hash(&data, &dig, .{});
        acc +%= dig[0];
    }
    const sha_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    _ = printf("crc32=%.3f\ncrc32_sum=%llu\naes_gcm=%.3f\nchacha=%.3f\nx25519=%.3f\nsha384=%.3f\nsha384_hex=",
               crc_ms, crc_sum, aes_ms, chacha_ms, x25519_ms, sha_ms);
    for (dig) |b| _ = printf("%02x", @as(c_uint, b));
    _ = printf("\n");
    if (acc == 0) _ = printf("z\n");
}
''')
        r = run_cmd([ZIG, "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(src), f"-femit-bin={exe}"])
        if r.returncode != 0:
            raise RuntimeError(f"zig build failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Zig", [str(exe)], td)


def bench_swift(td: Path):
    src = td / "bench.swift"
    exe = td / "bench_swift"
    if not exe.is_file():
        src.write_text(r'''
import Foundation
import CryptoKit
import zlib

func nowMs() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1e6
}

let N = 65536
let data = try! Data(contentsOf: URL(fileURLWithPath: "phrase.bin"))
let textData = try! Data(contentsOf: URL(fileURLWithPath: "text.bin"))
var acc: UInt64 = 0

func gzComp(_ input: Data) -> Data {
    var strm = z_stream()
    deflateInit2_(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    var out = Data(count: N + 8192)
    let outLen: Int = input.withUnsafeBytes { ib in
        out.withUnsafeMutableBytes { ob in
            strm.next_in = UnsafeMutablePointer<Bytef>(mutating: ib.bindMemory(to: Bytef.self).baseAddress)
            strm.avail_in = uInt(input.count)
            strm.next_out = ob.bindMemory(to: Bytef.self).baseAddress
            strm.avail_out = uInt(N + 8192)
            deflate(&strm, Z_FINISH)
            return Int(strm.total_out)
        }
    }
    deflateEnd(&strm)
    out.count = outLen
    return out
}

func gzDecomp(_ input: Data) -> Data {
    var strm = z_stream()
    inflateInit2_(&strm, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    var out = Data(count: N + 4096)
    let outLen: Int = input.withUnsafeBytes { ib in
        out.withUnsafeMutableBytes { ob in
            strm.next_in = UnsafeMutablePointer<Bytef>(mutating: ib.bindMemory(to: Bytef.self).baseAddress)
            strm.avail_in = uInt(input.count)
            strm.next_out = ob.bindMemory(to: Bytef.self).baseAddress
            strm.avail_out = uInt(N + 4096)
            inflate(&strm, Z_FINISH)
            return Int(strm.total_out)
        }
    }
    inflateEnd(&strm)
    out.count = outLen
    return out
}

var gz = gzComp(data)
var t0 = nowMs()
for _ in 0..<128 { gz = gzComp(data); acc &+= UInt64(gz.count) }
print(String(format: "gz_enc=%.3f", nowMs() - t0))
try! gz.write(to: URL(fileURLWithPath: "encoded.gz"))

var dec = gzDecomp(gz)
t0 = nowMs()
for _ in 0..<128 { dec = gzDecomp(gz); acc &+= UInt64(dec.count) }
print(String(format: "gz_dec=%.3f", nowMs() - t0))
try! dec.write(to: URL(fileURLWithPath: "decoded.bin"))

var tgz = gzComp(textData)
t0 = nowMs()
for _ in 0..<128 { tgz = gzComp(textData); acc &+= UInt64(tgz.count) }
print(String(format: "gz_text_enc=%.3f", nowMs() - t0))
try! tgz.write(to: URL(fileURLWithPath: "encoded_text.gz"))

var tdec = gzDecomp(tgz)
t0 = nowMs()
for _ in 0..<128 { tdec = gzDecomp(tgz); acc &+= UInt64(tdec.count) }
print(String(format: "gz_text_dec=%.3f", nowMs() - t0))
try! tdec.write(to: URL(fileURLWithPath: "decoded_text.bin"))

data.withUnsafeBytes { ib in
    let p = ib.bindMemory(to: Bytef.self).baseAddress
    acc &+= UInt64(crc32(0, p, uInt(N)))
    var crcSum: UInt64 = 0
    t0 = nowMs()
    for _ in 0..<4096 { crcSum &+= UInt64(crc32(0, p, uInt(N))) }
    print(String(format: "crc32=%.3f", nowMs() - t0))
    print("crc32_sum=\(crcSum)")
}

let key16 = SymmetricKey(data: Data([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]))
let key32 = SymmetricKey(data: Data([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32]))
var iv = [UInt8](repeating: 0, count: 12)

var lastAes = try! AES.GCM.seal(data, using: key16, nonce: try! AES.GCM.Nonce(data: iv))
t0 = nowMs()
for i in 0..<1024 {
    iv[10] = UInt8((i >> 8) & 255); iv[11] = UInt8(i & 255)
    lastAes = try! AES.GCM.seal(data, using: key16, nonce: try! AES.GCM.Nonce(data: iv))
    acc &+= UInt64(lastAes.tag.first ?? 0)
}
print(String(format: "aes_gcm=%.3f", nowMs() - t0))
var aesBlob = Data()
aesBlob.append(lastAes.ciphertext)
aesBlob.append(lastAes.tag)
try! aesBlob.write(to: URL(fileURLWithPath: "aes_gcm.bin"))

iv = [UInt8](repeating: 0, count: 12)
var lastCc = try! ChaChaPoly.seal(data, using: key32, nonce: try! ChaChaPoly.Nonce(data: iv))
t0 = nowMs()
for i in 0..<512 {
    iv[10] = UInt8((i >> 8) & 255); iv[11] = UInt8(i & 255)
    lastCc = try! ChaChaPoly.seal(data, using: key32, nonce: try! ChaChaPoly.Nonce(data: iv))
    acc &+= UInt64(lastCc.tag.first ?? 0)
}
print(String(format: "chacha=%.3f", nowMs() - t0))
var ccBlob = Data()
ccBlob.append(lastCc.ciphertext)
ccBlob.append(lastCc.tag)
try! ccBlob.write(to: URL(fileURLWithPath: "chacha.bin"))

let priv = Data([0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                 0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a])
var pubRaw = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: priv).publicKey.rawRepresentation
t0 = nowMs()
for _ in 0..<1000 {
    let k = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: priv)
    pubRaw = k.publicKey.rawRepresentation
    acc &+= UInt64(pubRaw.first ?? 0)
}
print(String(format: "x25519=%.3f", nowMs() - t0))
try! pubRaw.write(to: URL(fileURLWithPath: "x25519.bin"))

var lastSha = SHA384.hash(data: data)
t0 = nowMs()
for _ in 0..<512 {
    lastSha = SHA384.hash(data: data)
    acc &+= UInt64(lastSha.withUnsafeBytes { $0[0] })
}
print(String(format: "sha384=%.3f", nowMs() - t0))
let shaHex = lastSha.map { String(format: "%02x", $0) }.joined()
print("sha384_hex=\(shaHex)")
if acc == 0 { print("z") }
''')
        r = run_cmd([SWIFTC, "-Ounchecked", str(src), "-lz", "-o", str(exe)])
        if r.returncode != 0:
            raise RuntimeError(f"swift build failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Swift", [str(exe)], td)


def bench_java(td: Path):
    jdir = td / "javabench"
    cls = jdir / "Bench.class"
    if not cls.is_file():
        jdir.mkdir(exist_ok=True)
        (jdir / "Bench.java").write_text(r'''
import java.io.*;
import java.math.BigInteger;
import java.nio.file.*;
import java.security.*;
import java.security.spec.*;
import java.util.zip.*;
import javax.crypto.*;
import javax.crypto.spec.*;

public class Bench {
    static void runGzip(String prefix, byte[] data, String encFile, String decFile) throws Exception {
        final int N = data.length;
        long acc = 0;
        ByteArrayOutputStream baos = new ByteArrayOutputStream(N);
        byte[] gz = null;
        for (int w = 0; w < 8; w++) {
            baos.reset();
            try (GZIPOutputStream gzos = new GZIPOutputStream(baos)) { gzos.write(data); }
            gz = baos.toByteArray();
        }
        long t0 = System.nanoTime();
        for (int i = 0; i < 128; i++) {
            baos.reset();
            try (GZIPOutputStream gzos = new GZIPOutputStream(baos)) { gzos.write(data); }
            acc += baos.size();
        }
        System.out.printf("%s_enc=%.3f%n", prefix, (System.nanoTime() - t0) / 1e6);
        gz = baos.toByteArray();
        Files.write(Path.of(encFile), gz);

        byte[] out = new byte[N];
        for (int w = 0; w < 8; w++) {
            try (GZIPInputStream gzis = new GZIPInputStream(new ByteArrayInputStream(gz))) {
                int off = 0; while (off < N) { int r = gzis.read(out, off, N - off); if (r < 0) break; off += r; }
            }
        }
        t0 = System.nanoTime();
        for (int i = 0; i < 128; i++) {
            try (GZIPInputStream gzis = new GZIPInputStream(new ByteArrayInputStream(gz))) {
                int off = 0; while (off < N) { int r = gzis.read(out, off, N - off); if (r < 0) break; off += r; }
                acc += off;
            }
        }
        System.out.printf("%s_dec=%.3f%n", prefix, (System.nanoTime() - t0) / 1e6);
        Files.write(Path.of(decFile), out);
        if (acc == 0) System.out.println("z");
    }

    public static void main(String[] args) throws Exception {
        byte[] data = Files.readAllBytes(Path.of("phrase.bin"));
        byte[] textData = Files.readAllBytes(Path.of("text.bin"));
        final int N = data.length;
        long acc = 0;

        runGzip("gz", data, "encoded.gz", "decoded.bin");
        runGzip("gz_text", textData, "encoded_text.gz", "decoded_text.bin");

        // CRC32
        CRC32 crc = new CRC32();
        for (int w = 0; w < 64; w++) { crc.reset(); crc.update(data); acc += crc.getValue(); }
        long crcSum = 0;
        long t0 = System.nanoTime();
        for (int i = 0; i < 4096; i++) { crc.reset(); crc.update(data); crcSum += crc.getValue(); }
        System.out.printf("crc32=%.3f%n", (System.nanoTime() - t0) / 1e6);
        System.out.printf("crc32_sum=%d%n", crcSum);

        // AES-128-GCM with shared counter nonce iv[10..11] = i
        byte[] key16 = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
        byte[] iv12 = new byte[12];
        SecretKeySpec sk16 = new SecretKeySpec(key16, "AES");
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        byte[] enc = new byte[N + 16];
        for (int w = 0; w < 32; w++) {
            iv12[8] = 1; iv12[10] = (byte)((w >> 8) & 255); iv12[11] = (byte)(w & 255);
            aes.init(Cipher.ENCRYPT_MODE, sk16, new GCMParameterSpec(128, iv12));
            acc += aes.doFinal(data, 0, N, enc, 0);
        }
        iv12 = new byte[12];
        int lastLen = 0;
        t0 = System.nanoTime();
        for (int i = 0; i < 1024; i++) {
            iv12[10] = (byte)((i >> 8) & 255); iv12[11] = (byte)(i & 255);
            aes.init(Cipher.ENCRYPT_MODE, sk16, new GCMParameterSpec(128, iv12));
            lastLen = aes.doFinal(data, 0, N, enc, 0);
            acc += lastLen;
        }
        System.out.printf("aes_gcm=%.3f%n", (System.nanoTime() - t0) / 1e6);
        Files.write(Path.of("aes_gcm.bin"), java.util.Arrays.copyOf(enc, lastLen));

        // ChaCha20-Poly1305 with shared counter nonce iv[10..11] = i
        byte[] key32 = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
        SecretKeySpec sk32 = new SecretKeySpec(key32, "ChaCha20");
        Cipher cc = Cipher.getInstance("ChaCha20-Poly1305");
        for (int w = 0; w < 16; w++) {
            iv12[8] = 1; iv12[10] = (byte)((w >> 8) & 255); iv12[11] = (byte)(w & 255);
            cc.init(Cipher.ENCRYPT_MODE, sk32, new IvParameterSpec(iv12));
            acc += cc.doFinal(data, 0, N, enc, 0);
        }
        iv12 = new byte[12];
        t0 = System.nanoTime();
        for (int i = 0; i < 512; i++) {
            iv12[10] = (byte)((i >> 8) & 255); iv12[11] = (byte)(i & 255);
            cc.init(Cipher.ENCRYPT_MODE, sk32, new IvParameterSpec(iv12));
            lastLen = cc.doFinal(data, 0, N, enc, 0);
            acc += lastLen;
        }
        System.out.printf("chacha=%.3f%n", (System.nanoTime() - t0) / 1e6);
        Files.write(Path.of("chacha.bin"), java.util.Arrays.copyOf(enc, lastLen));

        // X25519 scalar multiplication with RFC 7748 private key and basepoint 9
        byte[] priv = {
            (byte)0x77,0x07,0x6d,0x0a,0x73,0x18,(byte)0xa5,0x7d,0x3c,0x16,(byte)0xc1,0x72,0x51,(byte)0xb2,0x66,0x45,
            (byte)0xdf,0x4c,0x2f,(byte)0x87,(byte)0xeb,(byte)0xc0,(byte)0x99,0x2a,(byte)0xb1,0x77,(byte)0xfb,(byte)0xa5,0x1d,(byte)0xb9,0x2c,0x2a
        };
        KeyFactory kf = KeyFactory.getInstance("X25519");
        PrivateKey privKey = kf.generatePrivate(new XECPrivateKeySpec(NamedParameterSpec.X25519, priv));
        PublicKey basePub = kf.generatePublic(new XECPublicKeySpec(NamedParameterSpec.X25519, BigInteger.valueOf(9)));
        KeyAgreement ka = KeyAgreement.getInstance("X25519");
        byte[] pub = null;
        for (int w = 0; w < 32; w++) {
            ka.init(privKey); ka.doPhase(basePub, true); pub = ka.generateSecret();
        }
        t0 = System.nanoTime();
        for (int i = 0; i < 1000; i++) {
            ka.init(privKey); ka.doPhase(basePub, true); pub = ka.generateSecret();
            acc += pub[0];
        }
        System.out.printf("x25519=%.3f%n", (System.nanoTime() - t0) / 1e6);
        Files.write(Path.of("x25519.bin"), pub);

        // SHA-384
        MessageDigest md = MessageDigest.getInstance("SHA-384");
        byte[] dig = null;
        for (int w = 0; w < 32; w++) acc += md.digest(data)[0];
        t0 = System.nanoTime();
        for (int i = 0; i < 512; i++) { dig = md.digest(data); acc += dig[0]; }
        System.out.printf("sha384=%.3f%n", (System.nanoTime() - t0) / 1e6);
        StringBuilder sb = new StringBuilder();
        for (byte b : dig) sb.append(String.format("%02x", b & 0xff));
        System.out.println("sha384_hex=" + sb.toString());
        if (acc == 0) System.out.println("z");
    }
}
''')
        r = run_cmd([JAVAC, "Bench.java"], cwd=str(jdir))
        if r.returncode != 0:
            raise RuntimeError(f"javac failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Java", [JAVA, "-cp", str(jdir), "Bench"], td)


JS_BENCH = r'''
import crypto from "node:crypto";
import zlib from "node:zlib";
import { readFileSync, writeFileSync } from "node:fs";

const data = readFileSync("phrase.bin");
const textData = readFileSync("text.bin");
let acc = 0;

// GZIP phrase
let gz = zlib.gzipSync(data);
let t0 = performance.now();
for (let i = 0; i < 128; i++) { gz = zlib.gzipSync(data); acc += gz.length; }
console.log(`gz_enc=${(performance.now() - t0).toFixed(3)}`);
writeFileSync("encoded.gz", gz);

let dec = zlib.gunzipSync(gz);
t0 = performance.now();
for (let i = 0; i < 128; i++) { dec = zlib.gunzipSync(gz); acc += dec.length; }
console.log(`gz_dec=${(performance.now() - t0).toFixed(3)}`);
writeFileSync("decoded.bin", dec);

// GZIP ordinary text
let tgz = zlib.gzipSync(textData);
t0 = performance.now();
for (let i = 0; i < 128; i++) { tgz = zlib.gzipSync(textData); acc += tgz.length; }
console.log(`gz_text_enc=${(performance.now() - t0).toFixed(3)}`);
writeFileSync("encoded_text.gz", tgz);

let tdec = zlib.gunzipSync(tgz);
t0 = performance.now();
for (let i = 0; i < 128; i++) { tdec = zlib.gunzipSync(tgz); acc += tdec.length; }
console.log(`gz_text_dec=${(performance.now() - t0).toFixed(3)}`);
writeFileSync("decoded_text.bin", tdec);

// CRC32
const crcFn = typeof zlib.crc32 === "function"
  ? (b) => zlib.crc32(b)
  : (typeof globalThis.Bun !== "undefined" && Bun.hash?.crc32 ? (b) => Bun.hash.crc32(b) : null);
if (crcFn) {
  acc += crcFn(data);
  let crcSum = 0n;
  t0 = performance.now();
  for (let i = 0; i < 4096; i++) crcSum += BigInt(crcFn(data) >>> 0);
  console.log(`crc32=${(performance.now() - t0).toFixed(3)}`);
  console.log(`crc32_sum=${crcSum.toString()}`);
}

// AES-128-GCM with shared counter nonce iv[10..11] = i
const key16 = Buffer.from([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]);
const key32 = Buffer.from([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32]);
const iv12 = Buffer.alloc(12);
{
  const c = crypto.createCipheriv("aes-128-gcm", key16, iv12);
  c.update(data); c.final(); acc += c.getAuthTag()[0];
}
let lastAes;
t0 = performance.now();
for (let i = 0; i < 1024; i++) {
  iv12.writeUInt16BE(i, 10);
  const c = crypto.createCipheriv("aes-128-gcm", key16, iv12);
  const ct = c.update(data);
  const fin = c.final();
  const tag = c.getAuthTag();
  lastAes = [ct, fin, tag];
  acc += tag[0];
}
console.log(`aes_gcm=${(performance.now() - t0).toFixed(3)}`);
writeFileSync("aes_gcm.bin", Buffer.concat(lastAes));

// ChaCha20-Poly1305 (skipped on runtimes without chacha20-poly1305)
try {
  iv12.fill(0);
  const c0 = crypto.createCipheriv("chacha20-poly1305", key32, iv12, { authTagLength: 16 });
  c0.update(data); c0.final(); acc += c0.getAuthTag()[0];
  let lastCc;
  t0 = performance.now();
  for (let i = 0; i < 512; i++) {
    iv12.writeUInt16BE(i, 10);
    const c = crypto.createCipheriv("chacha20-poly1305", key32, iv12, { authTagLength: 16 });
    const ct = c.update(data);
    const fin = c.final();
    const tag = c.getAuthTag();
    lastCc = [ct, fin, tag];
    acc += tag[0];
  }
  console.log(`chacha=${(performance.now() - t0).toFixed(3)}`);
  writeFileSync("chacha.bin", Buffer.concat(lastCc));
} catch {}

// X25519 with RFC 7748 private key (PKCS8 DER prefix + 32-byte scalar)
try {
  const pkcs8 = Buffer.from(
    "302e020100300506032b656e0422042077076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a",
    "hex"
  );
  const privKey = crypto.createPrivateKey({ key: pkcs8, format: "der", type: "pkcs8" });
  let pubDer = crypto.createPublicKey(privKey).export({ type: "spki", format: "der" });
  t0 = performance.now();
  for (let i = 0; i < 1000; i++) {
    const pk = crypto.createPrivateKey({ key: pkcs8, format: "der", type: "pkcs8" });
    pubDer = crypto.createPublicKey(pk).export({ type: "spki", format: "der" });
    acc += pubDer[pubDer.length - 1];
  }
  console.log(`x25519=${(performance.now() - t0).toFixed(3)}`);
  writeFileSync("x25519.bin", pubDer.subarray(pubDer.length - 32));
} catch {}

// SHA-384
let shaHex = crypto.createHash("sha384").update(data).digest("hex");
t0 = performance.now();
for (let i = 0; i < 512; i++) {
  shaHex = crypto.createHash("sha384").update(data).digest("hex");
  acc += shaHex.charCodeAt(0);
}
console.log(`sha384=${(performance.now() - t0).toFixed(3)}`);
console.log(`sha384_hex=${shaHex}`);
if (acc === 0) console.log("z");
'''


def bench_js(td: Path, cmd: list[str], name: str):
    src = td / f"bench_{name}.mjs"
    if not src.is_file():
        src.write_text(JS_BENCH)
    return _exec_and_verify(name, cmd + [str(src)], td)


def bench_python(td: Path):
    src = td / "bench.py"
    if not src.is_file():
        src.write_text(r'''
import gzip, hashlib, time, zlib
from pathlib import Path

data = Path("phrase.bin").read_bytes()
text_data = Path("text.bin").read_bytes()
acc = 0

gz = gzip.compress(data)
t0 = time.perf_counter()
for _ in range(128):
    gz = gzip.compress(data)
    acc += len(gz)
print(f"gz_enc={(time.perf_counter() - t0)*1000:.3f}")
Path("encoded.gz").write_bytes(gz)

dec = gzip.decompress(gz)
t0 = time.perf_counter()
for _ in range(128):
    dec = gzip.decompress(gz)
    acc += len(dec)
print(f"gz_dec={(time.perf_counter() - t0)*1000:.3f}")
Path("decoded.bin").write_bytes(dec)

tgz = gzip.compress(text_data)
t0 = time.perf_counter()
for _ in range(128):
    tgz = gzip.compress(text_data)
    acc += len(tgz)
print(f"gz_text_enc={(time.perf_counter() - t0)*1000:.3f}")
Path("encoded_text.gz").write_bytes(tgz)

tdec = gzip.decompress(tgz)
t0 = time.perf_counter()
for _ in range(128):
    tdec = gzip.decompress(tgz)
    acc += len(tdec)
print(f"gz_text_dec={(time.perf_counter() - t0)*1000:.3f}")
Path("decoded_text.bin").write_bytes(tdec)

acc += zlib.crc32(data)
crc_sum = 0
t0 = time.perf_counter()
for _ in range(4096):
    crc_sum += zlib.crc32(data)
print(f"crc32={(time.perf_counter() - t0)*1000:.3f}")
print(f"crc32_sum={crc_sum}")

sha_hex = hashlib.sha384(data).hexdigest()
t0 = time.perf_counter()
for _ in range(512):
    sha_hex = hashlib.sha384(data).hexdigest()
    acc += ord(sha_hex[0])
print(f"sha384={(time.perf_counter() - t0)*1000:.3f}")
print(f"sha384_hex={sha_hex}")
if acc == 0: print("z")
''')
    return _exec_and_verify("Python", [PYTHON, str(src)], td)


def bench_php(td: Path):
    src = td / "bench.php"
    if not src.is_file():
        src.write_text(r'''<?php
$data = file_get_contents("phrase.bin");
$textData = file_get_contents("text.bin");
$acc = 0;

$gz = gzencode($data);
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $gz = gzencode($data); $acc += strlen($gz); }
printf("gz_enc=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("encoded.gz", $gz);

$dec = gzdecode($gz);
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $dec = gzdecode($gz); $acc += strlen($dec); }
printf("gz_dec=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("decoded.bin", $dec);

$tgz = gzencode($textData);
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $tgz = gzencode($textData); $acc += strlen($tgz); }
printf("gz_text_enc=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("encoded_text.gz", $tgz);

$tdec = gzdecode($tgz);
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $tdec = gzdecode($tgz); $acc += strlen($tdec); }
printf("gz_text_dec=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("decoded_text.bin", $tdec);

$acc += crc32($data);
$crcSum = 0;
$t0 = hrtime(true);
for ($i = 0; $i < 4096; $i++) { $crcSum += (crc32($data) & 0xffffffff); }
printf("crc32=%.3f\n", (hrtime(true) - $t0) / 1e6);
printf("crc32_sum=%d\n", $crcSum);

$key16 = pack("C*", 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16);
$key32 = pack("C*", 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32);
$ivPrefix = str_repeat("\0", 10);
$tag = "";
openssl_encrypt($data, "aes-128-gcm", $key16, OPENSSL_RAW_DATA, $ivPrefix . "\0\0", $tag);
$lastCt = "";
$t0 = hrtime(true);
for ($i = 0; $i < 1024; $i++) {
    $iv = $ivPrefix . pack("n", $i);
    $lastCt = openssl_encrypt($data, "aes-128-gcm", $key16, OPENSSL_RAW_DATA, $iv, $tag);
    $acc += ord($tag[0]);
}
printf("aes_gcm=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("aes_gcm.bin", $lastCt . $tag);

openssl_encrypt($data, "chacha20-poly1305", $key32, OPENSSL_RAW_DATA, $ivPrefix . "\0\0", $tag);
$t0 = hrtime(true);
for ($i = 0; $i < 512; $i++) {
    $iv = $ivPrefix . pack("n", $i);
    $lastCt = openssl_encrypt($data, "chacha20-poly1305", $key32, OPENSSL_RAW_DATA, $iv, $tag);
    $acc += ord($tag[0]);
}
printf("chacha=%.3f\n", (hrtime(true) - $t0) / 1e6);
file_put_contents("chacha.bin", $lastCt . $tag);

$shaHex = hash("sha384", $data);
$t0 = hrtime(true);
for ($i = 0; $i < 512; $i++) { $shaHex = hash("sha384", $data); $acc += ord($shaHex[0]); }
printf("sha384=%.3f\n", (hrtime(true) - $t0) / 1e6);
printf("sha384_hex=%s\n", $shaHex);
if ($acc === 0) echo "z\n";
''')
    return _exec_and_verify("PHP", [PHP, "-d", "opcache.enable_cli=1", "-d", "opcache.jit=tracing", str(src)], td)


def bench_ruby(td: Path):
    src = td / "bench.rb"
    if not src.is_file():
        src.write_text(r'''
require "openssl"
require "zlib"

data = File.binread("phrase.bin")
text_data = File.binread("text.bin")
acc = 0

gz = Zlib.gzip(data)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { gz = Zlib.gzip(data); acc += gz.bytesize }
printf("gz_enc=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("encoded.gz", gz)

dec = Zlib.gunzip(gz)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { dec = Zlib.gunzip(gz); acc += dec.bytesize }
printf("gz_dec=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("decoded.bin", dec)

tgz = Zlib.gzip(text_data)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { tgz = Zlib.gzip(text_data); acc += tgz.bytesize }
printf("gz_text_enc=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("encoded_text.gz", tgz)

tdec = Zlib.gunzip(tgz)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { tdec = Zlib.gunzip(tgz); acc += tdec.bytesize }
printf("gz_text_dec=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("decoded_text.bin", tdec)

acc += Zlib.crc32(data)
crc_sum = 0
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
4096.times { crc_sum += Zlib.crc32(data) }
printf("crc32=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
puts "crc32_sum=#{crc_sum}"

key16 = (1..16).to_a.pack("C*")
key32 = (1..32).to_a.pack("C*")
iv_prefix = "\0" * 10

c = OpenSSL::Cipher.new("aes-128-gcm")
last_blob = nil
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
1024.times do |i|
  c.encrypt; c.key = key16; c.iv = iv_prefix + [i].pack("n")
  ct = c.update(data) + c.final
  tag = c.auth_tag
  last_blob = ct + tag
  acc += tag.getbyte(0)
end
printf("aes_gcm=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("aes_gcm.bin", last_blob)

c2 = OpenSSL::Cipher.new("chacha20-poly1305")
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
512.times do |i|
  c2.encrypt; c2.key = key32; c2.iv = iv_prefix + [i].pack("n")
  ct = c2.update(data) + c2.final
  tag = c2.auth_tag
  last_blob = ct + tag
  acc += tag.getbyte(0)
end
printf("chacha=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
File.binwrite("chacha.bin", last_blob)

sha_hex = OpenSSL::Digest::SHA384.hexdigest(data)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
512.times { sha_hex = OpenSSL::Digest::SHA384.hexdigest(data); acc += sha_hex.getbyte(0) }
printf("sha384=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
puts "sha384_hex=#{sha_hex}"
puts "z" if acc == 0
''')
    return _exec_and_verify("Ruby", [RUBY, "--yjit", str(src)], td)


def bench_rust(td: Path):
    src = td / "bench.rs"
    exe = td / "bench_rust"
    if not exe.is_file():
        src.write_text(r'''
use std::fs;
use std::time::Instant;

#[link(name = "crypto")]
extern "C" {
    fn EVP_CIPHER_CTX_new() -> *mut std::ffi::c_void;
    fn EVP_CIPHER_CTX_free(ctx: *mut std::ffi::c_void);
    fn EVP_aes_128_gcm() -> *const std::ffi::c_void;
    fn EVP_chacha20_poly1305() -> *const std::ffi::c_void;
    fn EVP_EncryptInit_ex(ctx: *mut std::ffi::c_void, c: *const std::ffi::c_void, e: *const std::ffi::c_void, k: *const u8, iv: *const u8) -> i32;
    fn EVP_EncryptUpdate(ctx: *mut std::ffi::c_void, out: *mut u8, outl: *mut i32, inp: *const u8, inl: i32) -> i32;
    fn EVP_EncryptFinal_ex(ctx: *mut std::ffi::c_void, out: *mut u8, outl: *mut i32) -> i32;
    fn EVP_CIPHER_CTX_ctrl(ctx: *mut std::ffi::c_void, typ: i32, arg: i32, ptr: *mut u8) -> i32;
    fn EVP_PKEY_new_raw_private_key(typ: i32, e: *const std::ffi::c_void, k: *const u8, len: usize) -> *mut std::ffi::c_void;
    fn EVP_PKEY_get_raw_public_key(pk: *const std::ffi::c_void, pubk: *mut u8, len: *mut usize) -> i32;
    fn EVP_PKEY_free(pk: *mut std::ffi::c_void);
    fn SHA384(d: *const u8, n: usize, md: *mut u8) -> *mut u8;
}

#[link(name = "z")]
extern "C" {
    fn crc32(crc: u64, buf: *const u8, len: u32) -> u64;
}

fn main() {
    let data = fs::read("phrase.bin").expect("phrase.bin");
    let n = data.len();
    let mut enc = vec![0u8; n + 16];
    let mut acc: u64 = 0;

    unsafe {
        acc = acc.wrapping_add(crc32(0, data.as_ptr(), n as u32));
        let mut crc_sum: u64 = 0;
        let t0 = Instant::now();
        for _ in 0..4096 { crc_sum += crc32(0, data.as_ptr(), n as u32); }
        println!("crc32={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        println!("crc32_sum={}", crc_sum);

        let key16: [u8; 16] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16];
        let key32: [u8; 32] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32];
        let mut iv12: [u8; 12] = [0; 12];
        let mut outl = 0i32;
        let mut tmpl = 0i32;

        let ctx = EVP_CIPHER_CTX_new();
        assert!(!ctx.is_null());
        assert_eq!(EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), std::ptr::null(), key16.as_ptr(), iv12.as_ptr()), 1);
        assert_eq!(EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), n as i32), 1);
        assert_eq!(EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl), 1);
        assert_eq!(EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, enc.as_mut_ptr().add((outl + tmpl) as usize)), 1);
        let t0 = Instant::now();
        for i in 0..1024usize {
            iv12[10] = ((i >> 8) & 255) as u8;
            iv12[11] = (i & 255) as u8;
            assert_eq!(EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), std::ptr::null(), key16.as_ptr(), iv12.as_ptr()), 1);
            assert_eq!(EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), n as i32), 1);
            assert_eq!(EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl), 1);
            assert_eq!(EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, enc.as_mut_ptr().add((outl + tmpl) as usize)), 1);
            acc = acc.wrapping_add(enc[(outl + tmpl) as usize] as u64);
        }
        println!("aes_gcm={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        fs::write("aes_gcm.bin", &enc[..(outl + tmpl + 16) as usize]).unwrap();

        iv12 = [0; 12];
        assert_eq!(EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), std::ptr::null(), key32.as_ptr(), iv12.as_ptr()), 1);
        assert_eq!(EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), n as i32), 1);
        assert_eq!(EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl), 1);
        assert_eq!(EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, enc.as_mut_ptr().add((outl + tmpl) as usize)), 1);
        let t0 = Instant::now();
        for i in 0..512usize {
            iv12[10] = ((i >> 8) & 255) as u8;
            iv12[11] = (i & 255) as u8;
            assert_eq!(EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), std::ptr::null(), key32.as_ptr(), iv12.as_ptr()), 1);
            assert_eq!(EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), n as i32), 1);
            assert_eq!(EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl), 1);
            assert_eq!(EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, enc.as_mut_ptr().add((outl + tmpl) as usize)), 1);
            acc = acc.wrapping_add(enc[(outl + tmpl) as usize] as u64);
        }
        println!("chacha={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        fs::write("chacha.bin", &enc[..(outl + tmpl + 16) as usize]).unwrap();
        EVP_CIPHER_CTX_free(ctx);

        let privk: [u8; 32] = [0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                               0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a];
        let mut pubk = [0u8; 32];
        let mut plen = 32usize;
        let t0 = Instant::now();
        for _ in 0..1000 {
            let pk = EVP_PKEY_new_raw_private_key(1034, std::ptr::null(), privk.as_ptr(), 32);
            assert!(!pk.is_null());
            plen = 32;
            assert_eq!(EVP_PKEY_get_raw_public_key(pk, pubk.as_mut_ptr(), &mut plen), 1);
            EVP_PKEY_free(pk);
            acc = acc.wrapping_add(pubk[0] as u64);
        }
        println!("x25519={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        fs::write("x25519.bin", &pubk).unwrap();

        let mut dig = [0u8; 48];
        SHA384(data.as_ptr(), n, dig.as_mut_ptr());
        let t0 = Instant::now();
        for _ in 0..512 { SHA384(data.as_ptr(), n, dig.as_mut_ptr()); acc = acc.wrapping_add(dig[0] as u64); }
        println!("sha384={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        print!("sha384_hex=");
        for b in dig { print!("{:02x}", b); }
        println!();
    }
    if acc == 0 { println!("z"); }
}
''')
        ssl_prefix = bench_tools.find_openssl_prefix()
        cmd = [RUSTC, "-C", "opt-level=3", "-C", "lto=fat", "-C", "target-cpu=native"]
        if ssl_prefix:
            cmd += ["-L", f"{ssl_prefix}/lib"]
        cmd += [str(src), "-o", str(exe)]
        r = run_cmd(cmd)
        if r.returncode != 0:
            raise RuntimeError(f"rust build failed: {r.stderr or r.stdout}")
    return _exec_and_verify("Rust", [str(exe)], td)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Verified production crypto, GZIP, and CRC32 benchmark suite")
    parser.add_argument("--rounds", type=int, default=3, help="Number of verified repeats per language (default: 3)")
    parser.add_argument("--output", type=Path, default=None, help="New JSON output path (refuses existing file unless --overwrite)")
    parser.add_argument("--overwrite", action="store_true", help="Allow overwriting --output if it exists")
    args = parser.parse_args(argv)
    if args.rounds < 1:
        parser.error("rounds must be positive")
    if args.output is not None and args.output.exists() and not args.overwrite:
        parser.error(f"{args.output} already exists; choose a new path or pass --overwrite")

    results = {}
    samples_ms = {}
    gzip_bytes = {}
    gzip_text_bytes = {}
    versions = {}
    skipped = {}
    failures = {}

    with tempfile.TemporaryDirectory(prefix="luma_prod_bench_") as tmp_s:
        td = Path(tmp_s)
        runners = [
            ("Luma",        LUMA,    lambda: bench_luma(td)),
            ("C",           CLANG,   lambda: bench_c_like(td, CLANG, "c", "c", gz_level=None)),
            ("C (zlib -1)", CLANG,   lambda: bench_c_like(td, CLANG, "c", "c_z1", gz_level=1)),
            ("C++",         CLANGXX, lambda: bench_c_like(td, CLANGXX, "cpp", "cpp", gz_level=None)),
            ("Rust",        RUSTC,   lambda: bench_rust(td)),
            ("Zig",         ZIG,     lambda: bench_zig(td)),
            ("Go",          GO,      lambda: bench_go(td)),
            ("Swift",       SWIFTC,  lambda: bench_swift(td)),
            ("Java",        JAVAC,   lambda: bench_java(td)),
            ("Bun",         BUN,     lambda: bench_js(td, [BUN, "run"], "bun")),
            ("Node.js",     NODE,    lambda: bench_js(td, [NODE], "node")),
            ("Deno",        DENO,    lambda: bench_js(td, [DENO, "run", "--allow-read", "--allow-write"], "deno")),
            ("PHP",         PHP,     lambda: bench_php(td)),
            ("Ruby",        RUBY,    lambda: bench_ruby(td)),
            ("Python",      PYTHON,  lambda: bench_python(td)),
        ]
        for name, tool, fn in runners:
            if not bench_tools.tool_available(tool) or (name == "Java" and not bench_tools.tool_available(JAVA)):
                skipped[name] = f"missing {tool}"
                print(f"[SKIP] {name:14s} missing tool `{tool}`", flush=True)
                continue
            ver_exe = JAVA if name == "Java" else tool
            versions[name] = bench_tools.probe_version(ver_exe, name.split()[0])
            print(f"[{name:14s}] running ({args.rounds} verified runs)...", flush=True)
            lang_runs = []
            lang_sizes = {}
            failed_err = None
            for r_i in range(args.rounds):
                try:
                    res_times, res_sizes = fn()
                    lang_runs.append(res_times)
                    lang_sizes.update(res_sizes)
                except Exception as e:
                    failed_err = f"run {r_i + 1}/{args.rounds}: {e}"
                    print(f"  ERROR ({name}): {failed_err}", flush=True)
                    break
            if failed_err is not None:
                # Drop all times of a language if any repeat fails
                failures[name] = {"command": tool, "error": failed_err}
                continue
            all_keys = list(lang_runs[0].keys())
            per_k = {k: [run[k] for run in lang_runs] for k in all_keys}
            med = {k: round(statistics.median(v), 3) for k, v in per_k.items()}
            results[name] = med
            samples_ms[name] = per_k
            if "gz_bytes" in lang_sizes:
                gzip_bytes[name] = lang_sizes["gz_bytes"]
            if "gz_text_bytes" in lang_sizes:
                gzip_text_bytes[name] = lang_sizes["gz_text_bytes"]
            parts = " ".join(f"{k}={med[k]:6.2f}" if k in med else f"{k}=   N/A" for k in METRICS)
            sz_note = f" | gz={gzip_bytes.get(name, '-')}B text_gz={gzip_text_bytes.get(name, '-')}B" if name in gzip_bytes else ""
            print(f"  -> {parts}{sz_note}", flush=True)

    payload = {
        "host": bench_tools.host_info(),
        "luma_commit": bench_tools.git_commit(ROOT),
        "versions": versions,
        "rounds": args.rounds,
        "fixture_sha256": vs.fixture_digests({"phrase": PHRASE_DATA, "text": TEXT_DATA}),
        "gzip_levels": {k: GZIP_LEVELS[k] for k in results if k in GZIP_LEVELS},
        "gzip_bytes": gzip_bytes,
        "gzip_text_bytes": gzip_text_bytes,
        "results_ms": results,
        "samples_ms": samples_ms,
        "skipped": skipped,
        "failures": failures,
    }
    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(payload, indent=2) + "\n")
        print(f"\nSaved -> {args.output}")
    else:
        print("\nNote: pass --output PATH to write JSON results (tracked results_prod_crypto_gzip.json left unchanged).")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
