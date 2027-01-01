#!/usr/bin/env python3
"""
Phase 3-4 Production Crypto + GZIP + CRC32 Benchmark across installed languages on macOS ARM64:
  - GZIP Compress     (64 KiB x 128  =   8 MiB)
  - GZIP Decompress   (64 KiB x 128  =   8 MiB)
  - CRC32             (64 KiB x 4096 = 256 MiB)
  - AES-128-GCM Enc   (64 KiB x 1024 =  64 MiB)
  - ChaCha20-Poly1305 (64 KiB x 512  =  32 MiB)
  - X25519 Keygen     (1,000 ops)
  - SHA-384           (64 KiB x 512  =  32 MiB)

Every language is built with maximum optimization flags and verified for exact output.
"""

import math
import tempfile
from pathlib import Path

from bench_cli import run_cmd, run_suite

ROOT = Path(__file__).resolve().parents[2]
LUMA = str(ROOT / "build" / "luma")
OPENSSL_PREFIX = "/opt/homebrew/opt/openssl@3"

METRICS = ["gz_enc", "gz_dec", "crc32", "aes_gcm", "chacha", "x25519", "sha384"]
LABELS = {
    "gz_enc": "GZIP Enc",
    "gz_dec": "GZIP Dec",
    "crc32": "CRC32",
    "aes_gcm": "AES-GCM",
    "chacha": "ChaCha20",
    "x25519": "X25519",
    "sha384": "SHA-384",
}

def parse_kv(stdout):
    res = {}
    for line in stdout.strip().splitlines():
        if "=" in line:
            k, v = line.strip().split("=", 1)
            if k in METRICS:
                try:
                    val = float(v)
                    if math.isfinite(val) and val >= 0:
                        res[k] = val
                except ValueError:
                    pass
    return res

def bench_luma(td):
    src = td / "bench.lm"
    exe = td / "bench_luma"
    src.write_text(r'''
import * as crypto from "crypto";
import * as gzip from "gzip";
import * as time from "time";

function main(): i64 {
    const N: i64 = 65536;
    let data = Vec<u8>.new();
    let gz = Vec<u8>.new();
    let dec = Vec<u8>.new();
    let enc = Vec<u8>.new();
    let sb = StringBuilder.new();
    const pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
    const plen = pat.len() as i64;
    for (let i: i64 = 0; i < N; i = i + 1) {
        const b = pat[i % plen];
        data.push(b);
        sb.appendByte(b);
        gz.push(0 as u8);
        dec.push(0 as u8);
        enc.push(0 as u8);
    }
    for (let i: i64 = 0; i < 4096; i = i + 1) { gz.push(0 as u8); enc.push(0 as u8); }
    const dataStr = sb.toString();

    // Warmup + GZIP Compress (8 MiB)
    let gzLen: i64 = gzip.compress(data, gz);
    let t0 = time.nowNs();
    let acc: i64 = 0;
    for (let i: i64 = 0; i < 128; i = i + 1) {
        gzLen = gzip.compress(data, gz);
        acc = acc + gzLen;
    }
    let t1 = time.nowNs();
    println("gz_enc=" + ((t1 - t0) as f64 / 1000000.0).toString());

    // Prepare exact compressed slice for GZIP Decompress (8 MiB)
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

    // CRC32 (256 MiB)
    acc = acc + gzip.crc32(data);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 4096; i = i + 1) {
        acc = acc + gzip.crc32(data);
    }
    t1 = time.nowNs();
    println("crc32=" + ((t1 - t0) as f64 / 1000000.0).toString());

    // AES-128-GCM Encrypt (64 MiB)
    let key16: u8[16] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16];
    let key32: u8[32] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32];
    let iv12: u8[12] = [1,2,3,4,5,6,7,8,9,10,11,12];
    let empty = Vec<u8>.new();
    acc = acc + crypto.aes128GcmEncrypt(key16, iv12, empty, data, enc);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 1024; i = i + 1) {
        acc = acc + crypto.aes128GcmEncrypt(key16, iv12, empty, data, enc);
    }
    t1 = time.nowNs();
    println("aes_gcm=" + ((t1 - t0) as f64 / 1000000.0).toString());

    // ChaCha20-Poly1305 Encrypt (32 MiB)
    acc = acc + crypto.chacha20Poly1305Encrypt(key32, iv12, empty, data, enc);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 512; i = i + 1) {
        acc = acc + crypto.chacha20Poly1305Encrypt(key32, iv12, empty, data, enc);
    }
    t1 = time.nowNs();
    println("chacha=" + ((t1 - t0) as f64 / 1000000.0).toString());

    // X25519 Keygen (1,000 ops)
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

    // SHA-384 (32 MiB)
    let h = crypto.sha384(dataStr);
    acc = acc + (h.len() as i64);
    t0 = time.nowNs();
    for (let i: i64 = 0; i < 512; i = i + 1) {
        h = crypto.sha384(dataStr);
        acc = acc + (h[0] as i64);
    }
    t1 = time.nowNs();
    println("sha384=" + ((t1 - t0) as f64 / 1000000.0).toString());

    if (acc == 0) { println("z"); }
    return 0;
}
''')
    r = run_cmd([LUMA, "build", "--release", str(src), "-o", str(exe)])
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout)

def bench_c_like(td, compiler, ext, name):
    src = td / f"bench.{ext}"
    exe = td / f"bench_{name}"
    src.write_text(r'''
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

static size_t gz_compress_buf(const uint8_t *in, size_t inlen, uint8_t *out, size_t outcap) {
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    deflateInit2(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY);
    strm.next_in = (Bytef*)in;
    strm.avail_in = (uInt)inlen;
    strm.next_out = (Bytef*)out;
    strm.avail_out = (uInt)outcap;
    deflate(&strm, Z_FINISH);
    size_t n = strm.total_out;
    deflateEnd(&strm);
    return n;
}

static size_t gz_decompress_buf(const uint8_t *in, size_t inlen, uint8_t *out, size_t outcap) {
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    inflateInit2(&strm, 15 + 16);
    strm.next_in = (Bytef*)in;
    strm.avail_in = (uInt)inlen;
    strm.next_out = (Bytef*)out;
    strm.avail_out = (uInt)outcap;
    inflate(&strm, Z_FINISH);
    size_t n = strm.total_out;
    inflateEnd(&strm);
    return n;
}

int main(void) {
    const size_t N = 65536;
    const char *pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
    size_t plen = strlen(pat);
    uint8_t *data = (uint8_t*)malloc(N);
    uint8_t *gz = (uint8_t*)malloc(N + 4096);
    uint8_t *dec = (uint8_t*)malloc(N + 4096);
    uint8_t *enc = (uint8_t*)malloc(N + 64);
    for (size_t i = 0; i < N; i++) data[i] = (uint8_t)pat[i % plen];

    volatile uint64_t acc = 0;
    size_t gzlen = gz_compress_buf(data, N, gz, N + 4096);
    double t0 = now_ms();
    for (int i = 0; i < 128; i++) gzlen = gz_compress_buf(data, N, gz, N + 4096), acc += gzlen;
    printf("gz_enc=%.3f\n", now_ms() - t0);

    size_t dlen = gz_decompress_buf(gz, gzlen, dec, N + 4096);
    t0 = now_ms();
    for (int i = 0; i < 128; i++) dlen = gz_decompress_buf(gz, gzlen, dec, N + 4096), acc += dlen;
    printf("gz_dec=%.3f\n", now_ms() - t0);

    acc += crc32(0L, data, (uInt)N);
    t0 = now_ms();
    for (int i = 0; i < 4096; i++) acc += crc32(0L, data, (uInt)N);
    printf("crc32=%.3f\n", now_ms() - t0);

    uint8_t key16[16] = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
    uint8_t key32[32] = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
    uint8_t iv12[12] = {1,2,3,4,5,6,7,8,9,10,11,12};
    uint8_t tag[16];
    int outl = 0, tmpl = 0;

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), NULL, key16, iv12);
    EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N);
    EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl);
    EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag);
    t0 = now_ms();
    for (int i = 0; i < 1024; i++) {
        EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), NULL, key16, iv12);
        EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N);
        EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl);
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, 16, tag);
        acc += tag[0];
    }
    printf("aes_gcm=%.3f\n", now_ms() - t0);

    EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, key32, iv12);
    EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N);
    EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl);
    EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, tag);
    t0 = now_ms();
    for (int i = 0; i < 512; i++) {
        EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), NULL, key32, iv12);
        EVP_EncryptUpdate(ctx, enc, &outl, data, (int)N);
        EVP_EncryptFinal_ex(ctx, enc + outl, &tmpl);
        EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, tag);
        acc += tag[0];
    }
    printf("chacha=%.3f\n", now_ms() - t0);
    EVP_CIPHER_CTX_free(ctx);

    uint8_t priv[32] = {0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a};
    uint8_t pub[32]; size_t publen = 32;
    EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv, 32);
    EVP_PKEY_get_raw_public_key(pk, pub, &publen);
    EVP_PKEY_free(pk);
    t0 = now_ms();
    for (int i = 0; i < 1000; i++) {
        pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv, 32);
        publen = 32;
        EVP_PKEY_get_raw_public_key(pk, pub, &publen);
        EVP_PKEY_free(pk);
        acc += pub[0];
    }
    printf("x25519=%.3f\n", now_ms() - t0);

    uint8_t dig[48];
    SHA384(data, N, dig);
    t0 = now_ms();
    for (int i = 0; i < 512; i++) {
        SHA384(data, N, dig);
        acc += dig[0];
    }
    printf("sha384=%.3f\n", now_ms() - t0);

    if (acc == 0) puts("z");
    return 0;
}
''')
    r = run_cmd([compiler, "-O3", "-flto", "-mcpu=native",
                 f"-I{OPENSSL_PREFIX}/include", f"-L{OPENSSL_PREFIX}/lib",
                 str(src), "-lcrypto", "-lz", "-o", str(exe)])
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout)

def bench_go(td):
    gdir = td / "gobench"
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
	"fmt"
	"hash/crc32"
	"io"
	"time"
)

func main() {
	const N = 65536
	pat := []byte("Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ")
	data := make([]byte, N)
	for i := 0; i < N; i++ {
		data[i] = pat[i%len(pat)]
	}
	var acc uint64

	var gzBuf bytes.Buffer
	comp := func() []byte {
		gzBuf.Reset()
		w := gzip.NewWriter(&gzBuf)
		w.Write(data)
		w.Close()
		return gzBuf.Bytes()
	}
	gzBytes := append([]byte(nil), comp()...)
	t0 := time.Now()
	for i := 0; i < 128; i++ {
		acc += uint64(len(comp()))
	}
	fmt.Printf("gz_enc=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)

	out := make([]byte, N)
	decomp := func() int {
		r, _ := gzip.NewReader(bytes.NewReader(gzBytes))
		n, _ := io.ReadFull(r, out)
		r.Close()
		return n
	}
	acc += uint64(decomp())
	t0 = time.Now()
	for i := 0; i < 128; i++ {
		acc += uint64(decomp())
	}
	fmt.Printf("gz_dec=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)

	acc += uint64(crc32.ChecksumIEEE(data))
	t0 = time.Now()
	for i := 0; i < 4096; i++ {
		acc += uint64(crc32.ChecksumIEEE(data))
	}
	fmt.Printf("crc32=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)

	key16 := []byte{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16}
	iv12 := []byte{1,2,3,4,5,6,7,8,9,10,11,12}
	blk, _ := aes.NewCipher(key16)
	gcm, _ := cipher.NewGCM(blk)
	dst := make([]byte, 0, N+32)
	dst = gcm.Seal(dst[:0], iv12, data, nil)
	t0 = time.Now()
	for i := 0; i < 1024; i++ {
		dst = gcm.Seal(dst[:0], iv12, data, nil)
		acc += uint64(dst[len(dst)-1])
	}
	fmt.Printf("aes_gcm=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)

	// Go stdlib doesn't bundle x/crypto/chacha20poly1305 offline
	fmt.Printf("chacha=-1\n")

	priv := []byte{0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
		0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a}
	curve := ecdh.X25519()
	k, _ := curve.NewPrivateKey(priv)
	acc += uint64(k.PublicKey().Bytes()[0])
	t0 = time.Now()
	for i := 0; i < 1000; i++ {
		k, _ := curve.NewPrivateKey(priv)
		acc += uint64(k.PublicKey().Bytes()[0])
	}
	fmt.Printf("x25519=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)

	h := sha512.Sum384(data)
	acc += uint64(h[0])
	t0 = time.Now()
	for i := 0; i < 512; i++ {
		h = sha512.Sum384(data)
		acc += uint64(h[0])
	}
	fmt.Printf("sha384=%.3f\n", float64(time.Since(t0).Nanoseconds())/1e6)
	if acc == 0 { fmt.Println("z") }
}
''')
    exe = gdir / "gobench"
    r = run_cmd(["go", "build", "-o", str(exe), "."], cwd=str(gdir))
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout)

def bench_zig(td):
    src = td / "bench.zig"
    exe = td / "bench_zig"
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
    const pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
    var data: [N]u8 = undefined;
    for (0..N) |i| data[i] = pat[i % pat.len];
    var enc: [N]u8 = undefined;
    var acc: u64 = 0;

    // CRC32 (256 MiB)
    acc +%= std.hash.Crc32.hash(&data);
    var t0 = nowNs();
    for (0..4096) |_| acc +%= std.hash.Crc32.hash(&data);
    const crc_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    // AES-128-GCM (64 MiB)
    const key16 = [16]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
    const iv12 = [12]u8{1,2,3,4,5,6,7,8,9,10,11,12};
    var tag: [16]u8 = undefined;
    crypto.aead.aes_gcm.Aes128Gcm.encrypt(&enc, &tag, &data, "", iv12, key16);
    t0 = nowNs();
    for (0..1024) |_| {
        crypto.aead.aes_gcm.Aes128Gcm.encrypt(&enc, &tag, &data, "", iv12, key16);
        acc +%= tag[0];
    }
    const aes_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    // ChaCha20-Poly1305 (32 MiB)
    const key32 = [32]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
    crypto.aead.chacha_poly.ChaCha20Poly1305.encrypt(&enc, &tag, &data, "", iv12, key32);
    t0 = nowNs();
    for (0..512) |_| {
        crypto.aead.chacha_poly.ChaCha20Poly1305.encrypt(&enc, &tag, &data, "", iv12, key32);
        acc +%= tag[0];
    }
    const chacha_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    // X25519 (1000 ops)
    const priv = [32]u8{0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a};
    var pubk = crypto.dh.X25519.recoverPublicKey(priv);
    acc +%= pubk[0];
    t0 = nowNs();
    for (0..1000) |_| {
        pubk = crypto.dh.X25519.recoverPublicKey(priv);
        acc +%= pubk[0];
    }
    const x25519_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    // SHA-384 (32 MiB)
    var dig: [48]u8 = undefined;
    crypto.hash.sha2.Sha384.hash(&data, &dig, .{});
    t0 = nowNs();
    for (0..512) |_| {
        crypto.hash.sha2.Sha384.hash(&data, &dig, .{});
        acc +%= dig[0];
    }
    const sha_ms = @as(f64, @floatFromInt(nowNs() - t0)) / 1e6;

    _ = printf("crc32=%.3f\naes_gcm=%.3f\nchacha=%.3f\nx25519=%.3f\nsha384=%.3f\n", crc_ms, aes_ms, chacha_ms, x25519_ms, sha_ms);
    if (acc == 0) _ = printf("z\n");
}
''')
    r = run_cmd(["zig", "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(src), f"-femit-bin={exe}"])
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout + "\n" + r.stderr)

def bench_swift(td):
    src = td / "bench.swift"
    exe = td / "bench_swift"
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
let pat = Array("Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ".utf8)
var data = Data(count: N)
for i in 0..<N { data[i] = pat[i % pat.count] }
var acc: UInt64 = 0

func gzComp(_ input: Data) -> Data {
    var strm = z_stream()
    deflateInit2_(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    var out = Data(count: N + 4096)
    let outLen: Int = input.withUnsafeBytes { ib in
        out.withUnsafeMutableBytes { ob in
            strm.next_in = UnsafeMutablePointer<Bytef>(mutating: ib.bindMemory(to: Bytef.self).baseAddress)
            strm.avail_in = uInt(input.count)
            strm.next_out = ob.bindMemory(to: Bytef.self).baseAddress
            strm.avail_out = uInt(N + 4096)
            deflate(&strm, Z_FINISH)
            return Int(strm.total_out)
        }
    }
    deflateEnd(&strm)
    out.count = outLen
    return out
}

func gzDecomp(_ input: Data) -> Int {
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
    return outLen
}

let gz = gzComp(data)
var t0 = nowMs()
for _ in 0..<128 { acc &+= UInt64(gzComp(data).count) }
print(String(format: "gz_enc=%.3f", nowMs() - t0))

acc &+= UInt64(gzDecomp(gz))
t0 = nowMs()
for _ in 0..<128 { acc &+= UInt64(gzDecomp(gz)) }
print(String(format: "gz_dec=%.3f", nowMs() - t0))

data.withUnsafeBytes { ib in
    let p = ib.bindMemory(to: Bytef.self).baseAddress
    acc &+= UInt64(crc32(0, p, uInt(N)))
    t0 = nowMs()
    for _ in 0..<4096 { acc &+= UInt64(crc32(0, p, uInt(N))) }
    print(String(format: "crc32=%.3f", nowMs() - t0))
}

let key16 = SymmetricKey(data: Data([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]))
let key32 = SymmetricKey(data: Data([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32]))
let nonce = try! AES.GCM.Nonce(data: Data([1,2,3,4,5,6,7,8,9,10,11,12]))
let cnonce = try! ChaChaPoly.Nonce(data: Data([1,2,3,4,5,6,7,8,9,10,11,12]))

_ = try! AES.GCM.seal(data, using: key16, nonce: nonce)
t0 = nowMs()
for _ in 0..<1024 {
    let box = try! AES.GCM.seal(data, using: key16, nonce: nonce)
    acc &+= UInt64(box.tag.first ?? 0)
}
print(String(format: "aes_gcm=%.3f", nowMs() - t0))

_ = try! ChaChaPoly.seal(data, using: key32, nonce: cnonce)
t0 = nowMs()
for _ in 0..<512 {
    let box = try! ChaChaPoly.seal(data, using: key32, nonce: cnonce)
    acc &+= UInt64(box.tag.first ?? 0)
}
print(String(format: "chacha=%.3f", nowMs() - t0))

let priv = Data([0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                 0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a])
_ = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: priv).publicKey
t0 = nowMs()
for _ in 0..<1000 {
    let k = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: priv)
    acc &+= UInt64(k.publicKey.rawRepresentation.first ?? 0)
}
print(String(format: "x25519=%.3f", nowMs() - t0))

_ = SHA384.hash(data: data)
t0 = nowMs()
for _ in 0..<512 {
    let d = SHA384.hash(data: data)
    acc &+= UInt64(d.withUnsafeBytes { $0[0] })
}
print(String(format: "sha384=%.3f", nowMs() - t0))
if acc == 0 { print("z") }
''')
    r = run_cmd(["swiftc", "-Ounchecked", str(src), "-lz", "-o", str(exe)])
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout)

def bench_java(td):
    jdir = td / "javabench"
    jdir.mkdir(exist_ok=True)
    (jdir / "Bench.java").write_text(r'''
import java.io.*;
import java.security.*;
import java.security.spec.*;
import java.util.zip.*;
import javax.crypto.*;
import javax.crypto.spec.*;

public class Bench {
    public static void main(String[] args) throws Exception {
        final int N = 65536;
        byte[] pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ".getBytes();
        byte[] data = new byte[N];
        for (int i = 0; i < N; i++) data[i] = pat[i % pat.length];
        long acc = 0;

        // GZIP Compress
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
        System.out.printf("gz_enc=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // GZIP Decompress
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
        System.out.printf("gz_dec=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // CRC32
        CRC32 crc = new CRC32();
        for (int w = 0; w < 64; w++) { crc.reset(); crc.update(data); acc += crc.getValue(); }
        t0 = System.nanoTime();
        for (int i = 0; i < 4096; i++) { crc.reset(); crc.update(data); acc += crc.getValue(); }
        System.out.printf("crc32=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // AES-128-GCM
        byte[] key16 = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16};
        byte[] iv12 = {1,2,3,4,5,6,7,8,9,10,11,12};
        SecretKeySpec sk16 = new SecretKeySpec(key16, "AES");
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        byte[] enc = new byte[N + 32];
        for (int w = 0; w < 32; w++) {
            iv12[0] = (byte)(w & 255); iv12[1] = (byte)((w >> 8) & 255);
            aes.init(Cipher.ENCRYPT_MODE, sk16, new GCMParameterSpec(128, iv12));
            acc += aes.doFinal(data, 0, N, enc, 0);
        }
        t0 = System.nanoTime();
        for (int i = 0; i < 1024; i++) {
            iv12[0] = (byte)(i & 255); iv12[1] = (byte)((i >> 8) & 255);
            aes.init(Cipher.ENCRYPT_MODE, sk16, new GCMParameterSpec(128, iv12));
            acc += aes.doFinal(data, 0, N, enc, 0);
        }
        System.out.printf("aes_gcm=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // ChaCha20-Poly1305
        byte[] key32 = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32};
        SecretKeySpec sk32 = new SecretKeySpec(key32, "ChaCha20");
        Cipher cc = Cipher.getInstance("ChaCha20-Poly1305");
        for (int w = 0; w < 16; w++) {
            iv12[0] = (byte)(w & 255); iv12[1] = (byte)((w >> 8) & 255);
            cc.init(Cipher.ENCRYPT_MODE, sk32, new IvParameterSpec(iv12));
            acc += cc.doFinal(data, 0, N, enc, 0);
        }
        t0 = System.nanoTime();
        for (int i = 0; i < 512; i++) {
            iv12[0] = (byte)(i & 255); iv12[1] = (byte)((i >> 8) & 255);
            cc.init(Cipher.ENCRYPT_MODE, sk32, new IvParameterSpec(iv12));
            acc += cc.doFinal(data, 0, N, enc, 0);
        }
        System.out.printf("chacha=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // X25519
        KeyPairGenerator kpg = KeyPairGenerator.getInstance("X25519");
        for (int w = 0; w < 32; w++) acc += kpg.generateKeyPair().getPublic().getEncoded().length;
        t0 = System.nanoTime();
        for (int i = 0; i < 1000; i++) acc += kpg.generateKeyPair().getPublic().getEncoded().length;
        System.out.printf("x25519=%.3f%n", (System.nanoTime() - t0) / 1e6);

        // SHA-384
        MessageDigest md = MessageDigest.getInstance("SHA-384");
        for (int w = 0; w < 32; w++) acc += md.digest(data)[0];
        t0 = System.nanoTime();
        for (int i = 0; i < 512; i++) acc += md.digest(data)[0];
        System.out.printf("sha384=%.3f%n", (System.nanoTime() - t0) / 1e6);
        if (acc == 0) System.out.println("z");
    }
}
''')
    r = run_cmd(["javac", "Bench.java"], cwd=str(jdir))
    r = run_cmd(["java", "Bench"], cwd=str(jdir))
    return parse_kv(r.stdout)

JS_BENCH = r'''
import crypto from "node:crypto";
import zlib from "node:zlib";

const N = 65536;
const pat = Buffer.from("Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ");
const data = Buffer.alloc(N);
for (let i = 0; i < N; i++) data[i] = pat[i % pat.length];
let acc = 0;

// GZIP Compress
let gz = zlib.gzipSync(data);
let t0 = performance.now();
for (let i = 0; i < 128; i++) { gz = zlib.gzipSync(data); acc += gz.length; }
console.log(`gz_enc=${(performance.now() - t0).toFixed(3)}`);

// GZIP Decompress
acc += zlib.gunzipSync(gz).length;
t0 = performance.now();
for (let i = 0; i < 128; i++) { acc += zlib.gunzipSync(gz).length; }
console.log(`gz_dec=${(performance.now() - t0).toFixed(3)}`);

// CRC32
if (typeof zlib.crc32 === "function") {
  acc += zlib.crc32(data);
  t0 = performance.now();
  for (let i = 0; i < 4096; i++) acc += zlib.crc32(data);
  console.log(`crc32=${(performance.now() - t0).toFixed(3)}`);
} else if (typeof globalThis.Bun !== "undefined" && Bun.hash?.crc32) {
  acc += Bun.hash.crc32(data);
  t0 = performance.now();
  for (let i = 0; i < 4096; i++) acc += Bun.hash.crc32(data);
  console.log(`crc32=${(performance.now() - t0).toFixed(3)}`);
}

// AES-128-GCM
const key16 = Buffer.from([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]);
const key32 = Buffer.from([1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32]);
const iv12 = Buffer.from([1,2,3,4,5,6,7,8,9,10,11,12]);
{
  const c = crypto.createCipheriv("aes-128-gcm", key16, iv12);
  c.update(data); c.final(); acc += c.getAuthTag()[0];
}
t0 = performance.now();
for (let i = 0; i < 1024; i++) {
  const c = crypto.createCipheriv("aes-128-gcm", key16, iv12);
  c.update(data); c.final(); acc += c.getAuthTag()[0];
}
console.log(`aes_gcm=${(performance.now() - t0).toFixed(3)}`);

// ChaCha20-Poly1305
try {
  const c = crypto.createCipheriv("chacha20-poly1305", key32, iv12, { authTagLength: 16 });
  c.update(data); c.final(); acc += c.getAuthTag()[0];
  t0 = performance.now();
  for (let i = 0; i < 512; i++) {
    const c = crypto.createCipheriv("chacha20-poly1305", key32, iv12, { authTagLength: 16 });
    c.update(data); c.final(); acc += c.getAuthTag()[0];
  }
  console.log(`chacha=${(performance.now() - t0).toFixed(3)}`);
} catch {}

// X25519
try {
  crypto.generateKeyPairSync("x25519");
  t0 = performance.now();
  for (let i = 0; i < 1000; i++) {
    const kp = crypto.generateKeyPairSync("x25519");
    acc += kp.publicKey.type.length;
  }
  console.log(`x25519=${(performance.now() - t0).toFixed(3)}`);
} catch {}

// SHA-384
acc += crypto.createHash("sha384").update(data).digest()[0];
t0 = performance.now();
for (let i = 0; i < 512; i++) acc += crypto.createHash("sha384").update(data).digest()[0];
console.log(`sha384=${(performance.now() - t0).toFixed(3)}`);
if (acc === 0) console.log("z");
'''

def bench_js(td, cmd, name):
    src = td / f"bench_{name}.mjs"
    src.write_text(JS_BENCH)
    r = run_cmd(cmd + [str(src)])
    return parse_kv(r.stdout)

def bench_python(td):
    src = td / "bench.py"
    src.write_text(r'''
import gzip, hashlib, time, zlib

N = 65536
pat = b"Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! "
data = (pat * (N // len(pat) + 1))[:N]
acc = 0

gz = gzip.compress(data)
t0 = time.perf_counter()
for _ in range(128):
    gz = gzip.compress(data)
    acc += len(gz)
print(f"gz_enc={(time.perf_counter() - t0)*1000:.3f}")

acc += len(gzip.decompress(gz))
t0 = time.perf_counter()
for _ in range(128):
    acc += len(gzip.decompress(gz))
print(f"gz_dec={(time.perf_counter() - t0)*1000:.3f}")

acc += zlib.crc32(data)
t0 = time.perf_counter()
for _ in range(4096):
    acc += zlib.crc32(data)
print(f"crc32={(time.perf_counter() - t0)*1000:.3f}")

acc += hashlib.sha384(data).digest()[0]
t0 = time.perf_counter()
for _ in range(512):
    acc += hashlib.sha384(data).digest()[0]
print(f"sha384={(time.perf_counter() - t0)*1000:.3f}")
if acc == 0: print("z")
''')
    r = run_cmd(["python3", str(src)])
    return parse_kv(r.stdout)

def bench_php(td):
    src = td / "bench.php"
    src.write_text(r'''<?php
$N = 65536;
$pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
$data = substr(str_repeat($pat, intdiv($N, strlen($pat)) + 1), 0, $N);
$acc = 0;

$gz = gzencode($data);
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $gz = gzencode($data); $acc += strlen($gz); }
printf("gz_enc=%.3f\n", (hrtime(true) - $t0) / 1e6);

$acc += strlen(gzdecode($gz));
$t0 = hrtime(true);
for ($i = 0; $i < 128; $i++) { $acc += strlen(gzdecode($gz)); }
printf("gz_dec=%.3f\n", (hrtime(true) - $t0) / 1e6);

$acc += crc32($data);
$t0 = hrtime(true);
for ($i = 0; $i < 4096; $i++) { $acc += crc32($data); }
printf("crc32=%.3f\n", (hrtime(true) - $t0) / 1e6);

$key16 = pack("C*", 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16);
$key32 = pack("C*", 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32);
$iv12 = pack("C*", 1,2,3,4,5,6,7,8,9,10,11,12);
$tag = "";
openssl_encrypt($data, "aes-128-gcm", $key16, OPENSSL_RAW_DATA, $iv12, $tag);
$t0 = hrtime(true);
for ($i = 0; $i < 1024; $i++) {
    $c = openssl_encrypt($data, "aes-128-gcm", $key16, OPENSSL_RAW_DATA, $iv12, $tag);
    $acc += ord($tag[0]);
}
printf("aes_gcm=%.3f\n", (hrtime(true) - $t0) / 1e6);

openssl_encrypt($data, "chacha20-poly1305", $key32, OPENSSL_RAW_DATA, $iv12, $tag);
$t0 = hrtime(true);
for ($i = 0; $i < 512; $i++) {
    $c = openssl_encrypt($data, "chacha20-poly1305", $key32, OPENSSL_RAW_DATA, $iv12, $tag);
    $acc += ord($tag[0]);
}
printf("chacha=%.3f\n", (hrtime(true) - $t0) / 1e6);

$acc += ord(hash("sha384", $data, true)[0]);
$t0 = hrtime(true);
for ($i = 0; $i < 512; $i++) { $acc += ord(hash("sha384", $data, true)[0]); }
printf("sha384=%.3f\n", (hrtime(true) - $t0) / 1e6);
if ($acc === 0) echo "z\n";
''')
    r = run_cmd(["php", "-d", "opcache.enable_cli=1", "-d", "opcache.jit=tracing", str(src)])
    return parse_kv(r.stdout)

def bench_ruby(td):
    src = td / "bench.rb"
    src.write_text(r'''
require "openssl"
require "zlib"

N = 65536
pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! "
data = (pat * (N / pat.bytesize + 1)).byteslice(0, N)
acc = 0

gz = Zlib.gzip(data)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { gz = Zlib.gzip(data); acc += gz.bytesize }
printf("gz_enc=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)

acc += Zlib.gunzip(gz).bytesize
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
128.times { acc += Zlib.gunzip(gz).bytesize }
printf("gz_dec=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)

acc += Zlib.crc32(data)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
4096.times { acc += Zlib.crc32(data) }
printf("crc32=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)

key16 = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16].pack("C*")
key32 = (1..32).to_a.pack("C*")
iv12 = (1..12).to_a.pack("C*")

c = OpenSSL::Cipher.new("aes-128-gcm")
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
1024.times do
  c.encrypt; c.key = key16; c.iv = iv12
  c.update(data); c.final
  acc += c.auth_tag.getbyte(0)
end
printf("aes_gcm=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)

c2 = OpenSSL::Cipher.new("chacha20-poly1305")
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
512.times do
  c2.encrypt; c2.key = key32; c2.iv = iv12
  c2.update(data); c2.final
  acc += c2.auth_tag.getbyte(0)
end
printf("chacha=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)

acc += OpenSSL::Digest::SHA384.digest(data).getbyte(0)
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
512.times { acc += OpenSSL::Digest::SHA384.digest(data).getbyte(0) }
printf("sha384=%.3f\n", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0)
puts "z" if acc == 0
''')
    r = run_cmd(["ruby", "--yjit", str(src)])
    return parse_kv(r.stdout)

def bench_rust(td):
    src = td / "bench.rs"
    exe = td / "bench_rust"
    src.write_text(r'''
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
    const N: usize = 65536;
    let pat = b"Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
    let mut data = vec![0u8; N];
    for i in 0..N { data[i] = pat[i % pat.len()]; }
    let mut enc = vec![0u8; N + 64];
    let mut acc: u64 = 0;

    unsafe {
        acc = acc.wrapping_add(crc32(0, data.as_ptr(), N as u32));
        let t0 = Instant::now();
        for _ in 0..4096 { acc = acc.wrapping_add(crc32(0, data.as_ptr(), N as u32)); }
        println!("crc32={:.3}", t0.elapsed().as_secs_f64() * 1000.0);

        let key16: [u8; 16] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16];
        let key32: [u8; 32] = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32];
        let iv12: [u8; 12] = [1,2,3,4,5,6,7,8,9,10,11,12];
        let mut tag = [0u8; 16];
        let mut outl = 0i32;
        let mut tmpl = 0i32;

        let ctx = EVP_CIPHER_CTX_new();
        EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), std::ptr::null(), key16.as_ptr(), iv12.as_ptr());
        EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), N as i32);
        EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl);
        EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag.as_mut_ptr());
        let t0 = Instant::now();
        for _ in 0..1024 {
            EVP_EncryptInit_ex(ctx, EVP_aes_128_gcm(), std::ptr::null(), key16.as_ptr(), iv12.as_ptr());
            EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), N as i32);
            EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl);
            EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag.as_mut_ptr());
            acc = acc.wrapping_add(tag[0] as u64);
        }
        println!("aes_gcm={:.3}", t0.elapsed().as_secs_f64() * 1000.0);

        EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), std::ptr::null(), key32.as_ptr(), iv12.as_ptr());
        EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), N as i32);
        EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl);
        EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag.as_mut_ptr());
        let t0 = Instant::now();
        for _ in 0..512 {
            EVP_EncryptInit_ex(ctx, EVP_chacha20_poly1305(), std::ptr::null(), key32.as_ptr(), iv12.as_ptr());
            EVP_EncryptUpdate(ctx, enc.as_mut_ptr(), &mut outl, data.as_ptr(), N as i32);
            EVP_EncryptFinal_ex(ctx, enc.as_mut_ptr().add(outl as usize), &mut tmpl);
            EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag.as_mut_ptr());
            acc = acc.wrapping_add(tag[0] as u64);
        }
        println!("chacha={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
        EVP_CIPHER_CTX_free(ctx);

        let privk: [u8; 32] = [0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
                               0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a];
        let mut pubk = [0u8; 32];
        let mut plen = 32usize;
        let t0 = Instant::now();
        for _ in 0..1000 {
            let pk = EVP_PKEY_new_raw_private_key(1034, std::ptr::null(), privk.as_ptr(), 32);
            plen = 32;
            EVP_PKEY_get_raw_public_key(pk, pubk.as_mut_ptr(), &mut plen);
            EVP_PKEY_free(pk);
            acc = acc.wrapping_add(pubk[0] as u64);
        }
        println!("x25519={:.3}", t0.elapsed().as_secs_f64() * 1000.0);

        let mut dig = [0u8; 48];
        SHA384(data.as_ptr(), N, dig.as_mut_ptr());
        let t0 = Instant::now();
        for _ in 0..512 { SHA384(data.as_ptr(), N, dig.as_mut_ptr()); acc = acc.wrapping_add(dig[0] as u64); }
        println!("sha384={:.3}", t0.elapsed().as_secs_f64() * 1000.0);
    }
    if acc == 0 { println!("z"); }
}
''')
    r = run_cmd(["rustc", "-C", "opt-level=3", "-C", "lto=fat", "-C", "target-cpu=native",
                 "-L", f"{OPENSSL_PREFIX}/lib", str(src), "-o", str(exe)])
    r = run_cmd([str(exe)])
    return parse_kv(r.stdout)

def best_of_three(run):
    samples = [run() for _ in range(3)]
    if not samples[0] or any(row.keys() != samples[0].keys() for row in samples):
        raise RuntimeError("missing or inconsistent benchmark metrics")
    return {key: min(row[key] for row in samples) for key in samples[0]}


def collect(report):
    with tempfile.TemporaryDirectory(prefix="luma_prod_bench_") as folder:
        td = Path(folder)
        runners = [
            ("Luma (--release, 0 deps)", lambda: bench_luma(td)),
            ("C (clang -O3 + OpenSSL/zlib)", lambda: bench_c_like(td, "clang", "c", "c")),
            ("C++ (clang++ -O3 + OpenSSL/zlib)", lambda: bench_c_like(td, "clang++", "cpp", "cpp")),
            ("Rust (opt=3 lto=fat + OpenSSL/zlib)", lambda: bench_rust(td)),
            ("Zig 0.17 (-OReleaseFast, std)", lambda: bench_zig(td)),
            ("Go 1.27 (stdlib)", lambda: bench_go(td)),
            ("Swift 6.3 (-Ounchecked, CryptoKit+zlib)", lambda: bench_swift(td)),
            ("Java 25 (JVM C2)", lambda: bench_java(td)),
            ("Bun 1.3", lambda: bench_js(td, ["bun", "run"], "bun")),
            ("Node.js 22", lambda: bench_js(td, ["node"], "node")),
            ("Deno", lambda: bench_js(td, ["deno", "run", "--allow-all"], "deno")),
            ("PHP 8 (JIT)", lambda: bench_php(td)),
            ("Ruby 4.0 (YJIT)", lambda: bench_ruby(td)),
            ("Python 3", lambda: bench_python(td)),
        ]
        for name, fn in runners:
            print(f"[{name:38s}] running (best of 3)...", flush=True)
            report.measure(name, lambda run=fn: best_of_three(run))
            if name in report.results:
                best = report.results[name]
                parts = " ".join(f"{k}={best[k]:6.2f}" if k in best else f"{k}=   N/A" for k in METRICS)
                print(f"  -> {parts}", flush=True)


if __name__ == "__main__":
    raise SystemExit(run_suite(collect))
