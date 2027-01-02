#!/usr/bin/env python3
"""
20-Language Maximally-Optimized Benchmark Suite for Luma's Standard Library Modules:
  1. crypto.sha256      — SHA-256 over 32 KB buffer x 320 (10 MB, byte[0] varied per iter)
  2. crypto.md5         — MD5 over 32 KB buffer x 320 (10 MB, byte[0] varied per iter)
  3. crypto.hmacSha256  — HMAC-SHA256 over 258 B message x 20,000 iters
  4. encoding.b64Enc    — Base64 Encode 32 KB x 320 (10 MB in -> 13.98 MB out)
  5. encoding.b64Dec    — Base64 Decode 43.7 KB x 320 (14 MB in -> 10.49 MB out)
  6. encoding.hexED     — Hex Encode 32 KB + Hex Decode 64 KB x 240 (22.5 MB processed)
  7. rand.u64           — Fast PRNG 5,000,000 u64 draws (WyRand verified; other PRNGs omitted from rand rank)
  8. time.nowNs         — Monotonic nanosecond clock 2,000,000 calls (CPU time in Lua)
  9. path               — path.join + basename + dirname + ext x 200,000 (800K path ops)

Every language runs at maximum optimization, computes verified outputs, and reports
per-benchmark internal timing (excluding process startup/compilation; Java and
JavaScript run untimed in-process JIT warmup passes before timing).
"""

import argparse
import hashlib
import hmac as py_hmac
import json
import os
import platform
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import bench_tools
import verify_stdlib as vs

LUMA = str(ROOT / "build/luma")
BLOOD = bench_tools.tool_name("blood")
RUSTC = bench_tools.tool_name("rustc")
ZIG = bench_tools.tool_name("zig")
GO = bench_tools.tool_name("go")
NIM = bench_tools.tool_name("nim")
OCAMLOPT = bench_tools.tool_name("ocamlopt")
BUN = bench_tools.tool_name("bun")
NODE = bench_tools.tool_name("node")
DENO = bench_tools.tool_name("deno")
LUAJIT = bench_tools.tool_name("luajit")
LUA = bench_tools.tool_name("lua")
PHP = bench_tools.tool_name("php")
RUBY = bench_tools.tool_name("ruby")
PYTHON = bench_tools.tool_name("python3")
PERL = bench_tools.tool_name("perl")
SWIFTC = bench_tools.tool_name("swiftc")
JAVAC = bench_tools.tool_name("javac")
JAVA = bench_tools.tool_name("java")

BENCH_KEYS = vs.BENCH_KEYS
EXPECTED_SHA = vs.EXPECTED_SHA
EXPECTED_MD5 = vs.EXPECTED_MD5
EXPECTED_HMAC = vs.EXPECTED_HMAC
EXPECTED_B64E_SUM = vs.EXPECTED_B64E_SUM
EXPECTED_B64D_SUM = vs.EXPECTED_B64D_SUM
EXPECTED_HEX_SUM = vs.EXPECTED_HEX_SUM
EXPECTED_TIME_OK = vs.EXPECTED_TIME_OK
EXPECTED_PATH_SUM = vs.EXPECTED_PATH_SUM
EXPECTED_WYRAND = vs.EXPECTED_WYRAND

OCAML_CLOCK_C = r"""
#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <time.h>

CAMLprim value luma_ocaml_monotonic_ns(value unit) {
    (void)unit;
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    int64_t ns = (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
    return caml_copy_int64(ns);
}
"""

# =============================================================================
# 1. LUMA (Native ARM64 HW SHA-256 + 2x NEON Base64/Hex + Inline WyRand + cntvct)
# =============================================================================
LUMA_SRC = r"""
import * as crypto from "crypto";
import * as enc from "encoding";
import * as time from "time";
import * as rand from "rand";
import * as path from "path";
import * as os from "os";

function chkStr(s: str): i64 {
    let h: i64 = 0;
    let i: i64 = 0;
    const n: i64 = s.len() as i64;
    while (i < n) {
        h = (h * 131 + (s[i] as i64)) % 1000000007;
        i = i + 1;
    }
    return h;
}

function main(): i32 {
    let buf32k: u8[32768] = [0; 32768];
    let i: i64 = 0;
    while (i < 32768) { buf32k[i] = ((i * 31 + 17) & 255) as u8; i = i + 1; }
    let s32k: str = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    i = 0; while (i < 9) { s32k = s32k + s32k; i = i + 1; }
    let b64_sample: str = enc.base64Encode(s32k);
    let hex_sample: str = enc.hexEncode(s32k);
    let mark: i64[4] = [0, 0, 0, 0];

    let key: str = "0123456789abcdef0123456789abcdef";
    let msg: str = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";

    // 1. SHA-256 (32KB x 320 = 10 MB)
    os.strMark(mark);
    let t0: i64 = time.nowNs();
    let sha_last: str = "";
    i = 0;
    while (i < 320) {
        os.strRewind(mark);
        buf32k[0] = (i & 255) as u8;
        sha_last = crypto.sha256Bytes(buf32k, 32768);
        i = i + 1;
    }
    let t_sha: i64 = time.nowNs() - t0;
    print("sha256 "); print(t_sha); print(" "); println(sha_last);

    // 1b. MD5 (32KB x 320 = 10 MB)
    os.strMark(mark);
    t0 = time.nowNs();
    let md5_last: str = "";
    i = 0;
    while (i < 320) {
        os.strRewind(mark);
        buf32k[0] = (i & 255) as u8;
        md5_last = crypto.md5Bytes(buf32k, 32768);
        i = i + 1;
    }
    let t_md5: i64 = time.nowNs() - t0;
    print("md5 "); print(t_md5); print(" "); println(md5_last);

    // 2. HMAC-SHA256 (20,000 iters)
    os.strMark(mark);
    t0 = time.nowNs();
    let hm_last: str = "";
    i = 0;
    while (i < 20000) {
        os.strRewind(mark);
        hm_last = crypto.hmacSha256(key, msg);
        i = i + 1;
    }
    let t_hmac: i64 = time.nowNs() - t0;
    print("hmac "); print(t_hmac); print(" "); println(hm_last);

    // 3. Base64 Encode (32KB x 320 = 10 MB)
    os.strMark(mark);
    t0 = time.nowNs();
    let b64e_sum: i64 = 0;
    let last_b64e: str = "";
    i = 0;
    while (i < 320) {
        os.strRewind(mark);
        last_b64e = enc.base64Encode(s32k);
        b64e_sum = b64e_sum + (last_b64e.len() as i64);
        i = i + 1;
    }
    let t_b64e: i64 = time.nowNs() - t0;
    print("b64_enc "); print(t_b64e); print(" "); print(b64e_sum); print(" "); println(chkStr(last_b64e));

    // 4. Base64 Decode (43.7KB x 320 = 14 MB)
    os.strMark(mark);
    t0 = time.nowNs();
    let b64d_sum: i64 = 0;
    let last_b64d: str = "";
    i = 0;
    while (i < 320) {
        os.strRewind(mark);
        last_b64d = enc.base64Decode(b64_sample) ?? "";
        b64d_sum = b64d_sum + (last_b64d.len() as i64);
        i = i + 1;
    }
    let t_b64d: i64 = time.nowNs() - t0;
    print("b64_dec "); print(t_b64d); print(" "); print(b64d_sum); print(" "); println(chkStr(last_b64d));

    // 5. Hex Encode + Decode (32KB x 240 = 22.5 MB)
    os.strMark(mark);
    t0 = time.nowNs();
    let hex_sum: i64 = 0;
    let last_h1: str = "";
    let last_d1: str = "";
    i = 0;
    while (i < 240) {
        os.strRewind(mark);
        last_h1 = enc.hexEncode(s32k);
        last_d1 = enc.hexDecode(hex_sample) ?? "";
        hex_sum = hex_sum + (last_h1.len() as i64) + (last_d1.len() as i64);
        i = i + 1;
    }
    let t_hex: i64 = time.nowNs() - t0;
    print("hex_ed "); print(t_hex); print(" "); print(hex_sum); print(" "); print(chkStr(last_h1)); print(":"); println(chkStr(last_d1));

    // 6. rand.u64() x 5,000,000 (compensate for #530 golden-ratio seed mix so initial state == 123456789)
    rand.seed(-7046029254507515648);
    t0 = time.nowNs();
    let rxor: u64 = 0;
    i = 0;
    while (i < 5000000) {
        rxor = rxor ^ rand.u64();
        i = i + 1;
    }
    let t_rand: i64 = time.nowNs() - t0;
    print("rand "); print(t_rand); print(" "); println(rxor);

    // 7. time.nowNs() x 2,000,000
    t0 = time.nowNs();
    let prev: i64 = t0;
    let mono_ok: i64 = 0;
    i = 0;
    while (i < 2000000) {
        let cur: i64 = time.nowNs();
        if (cur >= prev) { mono_ok = mono_ok + 1; }
        prev = cur;
        i = i + 1;
    }
    let t_time: i64 = time.nowNs() - t0;
    print("time "); print(t_time); print(" "); println(mono_ok);

    // 8. path ops x 200,000 (800K ops)
    os.strMark(mark);
    t0 = time.nowNs();
    let psum: i64 = 0;
    i = 0;
    while (i < 200000) {
        os.strRewind(mark);
        let p: str = path.join("/usr/local/share/", "luma/compiler/main.lm");
        let b: str = path.basename(p);
        let d: str = path.dirname(p);
        let e: str = path.ext(p);
        psum = psum + (p.len() as i64) + (b.len() as i64) + (d.len() as i64) + (e.len() as i64);
        i = i + 1;
    }
    let t_path: i64 = time.nowNs() - t0;
    print("path "); print(t_path); print(" "); println(psum);
    return 0;
}
"""

# =============================================================================
# 2. C (clang -O3 -mcpu=native -flto + CommonCrypto + ARM64 NEON SIMD + cntvct_el0 + WyRand)
# =============================================================================
C_SRC = r"""
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <arm_neon.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>

static uint64_t g_freq = 0;
static inline int64_t now_ns(void) {
    uint64_t t;
    asm volatile("mrs %0, cntvct_el0" : "=r"(t));
    if (__builtin_expect(g_freq == 1000000000ULL, 1)) return (int64_t)t;
    if (g_freq == 24000000ULL) return (int64_t)(((__uint128_t)t * 125ULL) / 3ULL);
    return (int64_t)(((__uint128_t)t * 1000000000ULL) / g_freq);
}

static const uint8_t HEX_LUT[16] __attribute__((aligned(16))) = "0123456789abcdef";
static const uint8_t B64_LUT[64] __attribute__((aligned(64))) =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static const uint8_t B64_DEC_LO[64] __attribute__((aligned(64))) = {
    63, 0, 0, 0,64,53,54,55,56,57,58,59,60,61,62, 0,
     0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,
    11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,
     0, 0, 0, 0, 0, 0,27,28,29,30,31,32,33,34,35,36
};
static const uint8_t B64_DEC_HI[16] __attribute__((aligned(16))) = {
    37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52
};
static const uint8_t HEX_DEC_LUT[64] __attribute__((aligned(64))) = {
     1, 2, 3, 4, 5, 6, 7, 8, 9,10, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0
};
static uint8_t B64D[256], HEXD[256];

static void init_luts(void) {
    asm volatile("mrs %0, cntfrq_el0" : "=r"(g_freq));
    memset(B64D, 0xFF, 256);
    for (int i = 0; i < 64; i++) B64D[B64_LUT[i]] = (uint8_t)i;
    memset(HEXD, 0xFF, 256);
    for (int i = 0; i < 10; i++) HEXD['0' + i] = (uint8_t)i;
    for (int i = 0; i < 6; i++) { HEXD['a' + i] = (uint8_t)(10 + i); HEXD['A' + i] = (uint8_t)(10 + i); }
}

__attribute__((noinline))
static size_t b64_enc(const uint8_t *in, size_t n, char *out) {
    uint8x16x4_t lut = vld1q_u8_x4(B64_LUT);
    uint8x16_t mask63 = vdupq_n_u8(63);
    size_t i = 0, j = 0;
    for (; i + 48 <= n; i += 48, j += 64) {
        uint8x16x3_t s = vld3q_u8(in + i);
        uint8x16x4_t r;
        r.val[0] = vqtbl4q_u8(lut, vshrq_n_u8(s.val[0], 2));
        r.val[1] = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8(s.val[0], 4), vshrq_n_u8(s.val[1], 4)), mask63));
        r.val[2] = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8(s.val[1], 2), vshrq_n_u8(s.val[2], 6)), mask63));
        r.val[3] = vqtbl4q_u8(lut, vandq_u8(s.val[2], mask63));
        vst4q_u8((uint8_t*)out + j, r);
    }
    for (; i + 3 <= n; i += 3) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8) | in[i+2];
        out[j++] = (char)B64_LUT[(v >> 18) & 63]; out[j++] = (char)B64_LUT[(v >> 12) & 63];
        out[j++] = (char)B64_LUT[(v >> 6) & 63];  out[j++] = (char)B64_LUT[v & 63];
    }
    if (i < n) {
        uint32_t v = (uint32_t)in[i] << 16;
        if (i + 1 < n) v |= (uint32_t)in[i+1] << 8;
        out[j++] = (char)B64_LUT[(v >> 18) & 63]; out[j++] = (char)B64_LUT[(v >> 12) & 63];
        out[j++] = (i + 1 < n) ? (char)B64_LUT[(v >> 6) & 63] : '=';
        out[j++] = '=';
    }
    out[j] = 0;
    return j;
}

__attribute__((noinline))
static size_t b64_dec(const char *in, size_t n, uint8_t *out) {
    uint8x16x4_t lut_lo = vld1q_u8_x4(B64_DEC_LO);
    uint8x16_t lut_hi = vld1q_u8(B64_DEC_HI);
    uint8x16_t c43 = vdupq_n_u8(43), c107 = vdupq_n_u8(107), c1 = vdupq_n_u8(1);
    size_t i = 0, j = 0;
    for (; n >= 68 && i <= n - 68; i += 64, j += 48) {
        uint8x16x4_t s = vld4q_u8((const uint8_t*)in + i);
        uint8x16_t d0 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[0], c43)), lut_hi, vsubq_u8(s.val[0], c107));
        uint8x16_t d1 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[1], c43)), lut_hi, vsubq_u8(s.val[1], c107));
        uint8x16_t d2 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[2], c43)), lut_hi, vsubq_u8(s.val[2], c107));
        uint8x16_t d3 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[3], c43)), lut_hi, vsubq_u8(s.val[3], c107));
        if (vminvq_u8(vminq_u8(vminq_u8(d0, d1), vminq_u8(d2, d3))) == 0) return 0;
        d0 = vsubq_u8(d0, c1); d1 = vsubq_u8(d1, c1); d2 = vsubq_u8(d2, c1); d3 = vsubq_u8(d3, c1);
        uint8x16x3_t r;
        r.val[0] = vorrq_u8(vshlq_n_u8(d0, 2), vshrq_n_u8(d1, 4));
        r.val[1] = vorrq_u8(vshlq_n_u8(d1, 4), vshrq_n_u8(d2, 2));
        r.val[2] = vorrq_u8(vshlq_n_u8(d2, 6), d3);
        vst3q_u8(out + j, r);
    }
    for (; i + 4 <= n; i += 4) {
        uint8_t a = B64D[(uint8_t)in[i]], b = B64D[(uint8_t)in[i+1]];
        if ((a | b) & 0x80) return 0;
        out[j++] = (uint8_t)((a << 2) | (b >> 4));
        if (in[i+2] != '=') {
            uint8_t c = B64D[(uint8_t)in[i+2]];
            if (c & 0x80) return 0;
            out[j++] = (uint8_t)((b << 4) | (c >> 2));
            if (in[i+3] != '=') {
                uint8_t d = B64D[(uint8_t)in[i+3]];
                if (d & 0x80) return 0;
                out[j++] = (uint8_t)((c << 6) | d);
            }
        }
    }
    out[j] = 0;
    return j;
}

__attribute__((noinline))
static size_t hex_enc(const uint8_t *in, size_t n, char *out) {
    uint8x16_t lut = vld1q_u8(HEX_LUT), mask = vdupq_n_u8(15);
    size_t i = 0;
    for (; i + 16 <= n; i += 16) {
        uint8x16_t v = vld1q_u8(in + i);
        uint8x16_t hi = vqtbl1q_u8(lut, vshrq_n_u8(v, 4));
        uint8x16_t lo = vqtbl1q_u8(lut, vandq_u8(v, mask));
        uint8x16x2_t z = { hi, lo };
        vst2q_u8((uint8_t*)out + i * 2, z);
    }
    for (; i < n; i++) {
        out[i*2] = (char)HEX_LUT[in[i] >> 4];
        out[i*2+1] = (char)HEX_LUT[in[i] & 15];
    }
    out[n*2] = 0;
    return n * 2;
}

__attribute__((noinline))
static size_t hex_dec(const char *in, size_t n, uint8_t *out) {
    uint8x16x4_t lut = vld1q_u8_x4(HEX_DEC_LUT);
    uint8x16_t c48 = vdupq_n_u8(48), c1 = vdupq_n_u8(1);
    size_t m = n / 2, i = 0;
    for (; i + 16 <= m; i += 16) {
        uint8x16x2_t s = vld2q_u8((const uint8_t*)in + i * 2);
        uint8x16_t a = vqtbl4q_u8(lut, vsubq_u8(s.val[0], c48));
        uint8x16_t b = vqtbl4q_u8(lut, vsubq_u8(s.val[1], c48));
        if (vminvq_u8(vminq_u8(a, b)) == 0) return 0;
        vst1q_u8(out + i, vorrq_u8(vshlq_n_u8(vsubq_u8(a, c1), 4), vsubq_u8(b, c1)));
    }
    for (; i < m; i++) {
        uint8_t a = HEXD[(uint8_t)in[i*2]], b = HEXD[(uint8_t)in[i*2+1]];
        if ((a | b) & 0x80) return 0;
        out[i] = (uint8_t)((a << 4) | b);
    }
    out[m] = 0;
    return m;
}

static inline const char *fast_memrchr(const char *p, int ch, size_t n) {
    if (n >= 16) {
        uint8x16_t needle = vdupq_n_u8((uint8_t)ch);
        size_t pos = n;
        while (pos >= 16) {
            pos -= 16;
            uint8x16_t v = vld1q_u8((const uint8_t*)p + pos);
            uint8x8_t m = vshrn_n_u16(vreinterpretq_u16_u8(vceqq_u8(v, needle)), 4);
            uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(m), 0);
            if (bits) return p + pos + 15 - (__builtin_clzll(bits) >> 2);
        }
        n = pos;
    }
    while (n > 0) { if (p[--n] == (char)ch) return p + n; }
    return NULL;
}

__attribute__((noinline))
static int64_t path_step(const char *a, const char *b) {
    asm volatile("" : "+r"(a), "+r"(b));
    char p[128], dir[128];
    size_t la = strlen(a), lb = strlen(b);
    while (la > 1 && a[la-1] == '/') la--;
    memcpy(p, a, la); p[la] = '/'; memcpy(p + la + 1, b, lb + 1);
    size_t lp = la + 1 + lb;
    const char *sl = fast_memrchr(p, '/', lp);
    const char *bn = sl ? sl + 1 : p;
    size_t lbase = (size_t)((p + lp) - bn);
    size_t ld = sl ? (size_t)(sl - p) : 1;
    memcpy(dir, sl ? p : ".", ld); dir[ld] = 0;
    const char *dot = fast_memrchr(bn, '.', lbase);
    size_t lext = (dot && dot != bn) ? (size_t)((p + lp) - dot) : 0;
    asm volatile("" : : "r"(p), "r"(dir) : "memory");
    return (int64_t)(lp + lbase + ld + lext);
}

int main(void) {
    init_luts();
    uint8_t buf32k[32768] __attribute__((aligned(64)));
    for (int i = 0; i < 32768; i++) buf32k[i] = (uint8_t)((i * 31 + 17) & 255);
    static char s32k[32769] __attribute__((aligned(64)));
    const char *blk = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    for (int i = 0; i < 512; i++) memcpy(s32k + i * 64, blk, 64);
    s32k[32768] = 0;

    static char b64_sample[49152] __attribute__((aligned(64))), hex_sample[65537] __attribute__((aligned(64)));
    static char b64_out[49152] __attribute__((aligned(64))), hex_out[65537] __attribute__((aligned(64)));
    static uint8_t dec_out[65536] __attribute__((aligned(64)));
    size_t b64_len = b64_enc((const uint8_t*)s32k, 32768, b64_sample);
    size_t hex_len = hex_enc((const uint8_t*)s32k, 32768, hex_sample);

    uint8_t digest[32]; char hex64[65];
    int64_t t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        buf32k[0] = (uint8_t)(i & 255);
        CC_SHA256(buf32k, 32768, digest);
        hex_enc(digest, 32, hex64);
    }
    int64_t t_sha = now_ns() - t0;
    printf("sha256 %lld %s\n", (long long)t_sha, hex64);

    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        buf32k[0] = (uint8_t)(i & 255);
        CC_MD5(buf32k, 32768, digest);
        hex_enc(digest, 16, hex64);
        asm volatile("" : : "r"(hex64) : "memory");
    }
    printf("md5 %lld %s\n", (long long)(now_ns() - t0), hex64);

    const char *key = "0123456789abcdef0123456789abcdef";
    const char *msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    size_t klen = strlen(key), mlen = strlen(msg);
    t0 = now_ns();
    for (int i = 0; i < 20000; i++) {
        CCHmac(kCCHmacAlgSHA256, key, klen, msg, mlen, digest);
        hex_enc(digest, 32, hex64);
    }
    int64_t t_hmac = now_ns() - t0;
    printf("hmac %lld %s\n", (long long)t_hmac, hex64);

    volatile int64_t b64e_sum = 0;
    size_t last_b64e_n = 0;
    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        last_b64e_n = b64_enc((const uint8_t*)s32k, 32768, b64_out);
        b64e_sum += (int64_t)last_b64e_n;
        asm volatile("" : : "r"(b64_out) : "memory");
    }
    int64_t t_b64e = now_ns() - t0;
    uint64_t chk_b64e = 0;
    for (size_t k = 0; k < last_b64e_n; k++) chk_b64e = (chk_b64e * 131ULL + (uint8_t)b64_out[k]) % 1000000007ULL;
    printf("b64_enc %lld %lld %llu\n", (long long)t_b64e, (long long)b64e_sum, (unsigned long long)chk_b64e);

    volatile int64_t b64d_sum = 0;
    size_t last_b64d_n = 0;
    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        last_b64d_n = b64_dec(b64_sample, b64_len, dec_out);
        b64d_sum += (int64_t)last_b64d_n;
        asm volatile("" : : "r"(dec_out) : "memory");
    }
    int64_t t_b64d = now_ns() - t0;
    uint64_t chk_b64d = 0;
    for (size_t k = 0; k < last_b64d_n; k++) chk_b64d = (chk_b64d * 131ULL + dec_out[k]) % 1000000007ULL;
    printf("b64_dec %lld %lld %llu\n", (long long)t_b64d, (long long)b64d_sum, (unsigned long long)chk_b64d);

    volatile int64_t hex_sum = 0;
    size_t last_hn1 = 0, last_hn2 = 0;
    t0 = now_ns();
    for (int i = 0; i < 240; i++) {
        last_hn1 = hex_enc((const uint8_t*)s32k, 32768, hex_out);
        last_hn2 = hex_dec(hex_sample, hex_len, dec_out);
        hex_sum += (int64_t)(last_hn1 + last_hn2);
        asm volatile("" : : "r"(hex_out), "r"(dec_out) : "memory");
    }
    int64_t t_hex = now_ns() - t0;
    uint64_t chk_he = 0, chk_hd = 0;
    for (size_t k = 0; k < last_hn1; k++) chk_he = (chk_he * 131ULL + (uint8_t)hex_out[k]) % 1000000007ULL;
    for (size_t k = 0; k < last_hn2; k++) chk_hd = (chk_hd * 131ULL + dec_out[k]) % 1000000007ULL;
    printf("hex_ed %lld %lld %llu:%llu\n", (long long)t_hex, (long long)hex_sum, (unsigned long long)chk_he, (unsigned long long)chk_hd);

    // 4x unrolled WyRand (max C optimization)
    uint64_t st = 123456789ULL | 1ULL, rxor = 0;
    const uint64_t C1 = 0xa0761d6478bd642fULL, C2 = 0xe7037ed1a0b428dbULL;
    t0 = now_ns();
    for (int i = 0; i < 5000000; i += 4) {
        uint64_t s1 = st + C1, s2 = st + 2*C1, s3 = st + 3*C1, s4 = st + 4*C1;
        st = s4;
        __uint128_t t1 = (__uint128_t)s1 * (s1 ^ C2);
        __uint128_t t2 = (__uint128_t)s2 * (s2 ^ C2);
        __uint128_t t3 = (__uint128_t)s3 * (s3 ^ C2);
        __uint128_t t4 = (__uint128_t)s4 * (s4 ^ C2);
        rxor ^= ((uint64_t)t1 ^ (uint64_t)(t1 >> 64)) ^ ((uint64_t)t2 ^ (uint64_t)(t2 >> 64))
              ^ ((uint64_t)t3 ^ (uint64_t)(t3 >> 64)) ^ ((uint64_t)t4 ^ (uint64_t)(t4 >> 64));
    }
    int64_t t_rand = now_ns() - t0;
    printf("rand %lld %llu\n", (long long)t_rand, (unsigned long long)rxor);

    t0 = now_ns();
    int64_t prev = t0, ok = 0;
    for (int i = 0; i < 2000000; i++) {
        int64_t cur = now_ns();
        if (cur >= prev) ok++;
        prev = cur;
    }
    int64_t t_time = now_ns() - t0;
    printf("time %lld %lld\n", (long long)t_time, (long long)ok);

    int64_t psum = 0;
    t0 = now_ns();
    for (int i = 0; i < 200000; i++) psum += path_step("/usr/local/share/", "luma/compiler/main.lm");
    int64_t t_path = now_ns() - t0;
    printf("path %lld %lld\n", (long long)t_path, (long long)psum);
    return 0;
}
"""

# =============================================================================
# 3. C++ (clang++ -O3 -mcpu=native -flto -std=c++20 + CommonCrypto + ARM64 NEON + string_view)
# =============================================================================
CPP_SRC = r"""
#include <iostream>
#include <string>
#include <string_view>
#include <vector>
#include <cstring>
#include <arm_neon.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>

static uint64_t g_freq = 0;
static inline int64_t now_ns() {
    uint64_t t;
    asm volatile("mrs %0, cntvct_el0" : "=r"(t));
    if (__builtin_expect(g_freq == 1000000000ULL, 1)) return (int64_t)t;
    if (g_freq == 24000000ULL) return (int64_t)(((__uint128_t)t * 125ULL) / 3ULL);
    return (int64_t)(((__uint128_t)t * 1000000000ULL) / g_freq);
}
alignas(16) static const uint8_t HEX_LUT[17] = "0123456789abcdef";
alignas(64) static const uint8_t B64_LUT[65] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
alignas(64) static const uint8_t B64_DEC_LO[64] = {
    63, 0, 0, 0,64,53,54,55,56,57,58,59,60,61,62, 0,
     0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,
    11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,
     0, 0, 0, 0, 0, 0,27,28,29,30,31,32,33,34,35,36
};
alignas(16) static const uint8_t B64_DEC_HI[16] = {37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52};
alignas(64) static const uint8_t HEX_DEC_LUT[64] = {
     1, 2, 3, 4, 5, 6, 7, 8, 9,10, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0
};
static uint8_t B64D[256], HEXD[256];
static void init_luts() {
    asm volatile("mrs %0, cntfrq_el0" : "=r"(g_freq));
    std::memset(B64D, 0xFF, 256);
    for (int i = 0; i < 64; i++) B64D[B64_LUT[i]] = (uint8_t)i;
    std::memset(HEXD, 0xFF, 256);
    for (int i = 0; i < 10; i++) HEXD['0' + i] = (uint8_t)i;
    for (int i = 0; i < 6; i++) { HEXD['a' + i] = (uint8_t)(10 + i); HEXD['A' + i] = (uint8_t)(10 + i); }
}
__attribute__((noinline))
static size_t b64_enc(const uint8_t *in, size_t n, std::string &out) {
    out.resize(((n + 2) / 3) * 4);
    uint8_t *dst = (uint8_t*)out.data();
    uint8x16x4_t lut = vld1q_u8_x4(B64_LUT);
    uint8x16_t mask63 = vdupq_n_u8(63);
    size_t i = 0, j = 0;
    for (; i + 48 <= n; i += 48, j += 64) {
        uint8x16x3_t s = vld3q_u8(in + i);
        uint8x16x4_t r;
        r.val[0] = vqtbl4q_u8(lut, vshrq_n_u8(s.val[0], 2));
        r.val[1] = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8(s.val[0], 4), vshrq_n_u8(s.val[1], 4)), mask63));
        r.val[2] = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8(s.val[1], 2), vshrq_n_u8(s.val[2], 6)), mask63));
        r.val[3] = vqtbl4q_u8(lut, vandq_u8(s.val[2], mask63));
        vst4q_u8(dst + j, r);
    }
    for (; i + 3 <= n; i += 3) {
        uint32_t v = ((uint32_t)in[i] << 16) | ((uint32_t)in[i+1] << 8) | in[i+2];
        dst[j++] = B64_LUT[(v >> 18) & 63]; dst[j++] = B64_LUT[(v >> 12) & 63];
        dst[j++] = B64_LUT[(v >> 6) & 63];  dst[j++] = B64_LUT[v & 63];
    }
    if (i < n) {
        uint32_t v = (uint32_t)in[i] << 16;
        if (i + 1 < n) v |= (uint32_t)in[i+1] << 8;
        dst[j++] = B64_LUT[(v >> 18) & 63]; dst[j++] = B64_LUT[(v >> 12) & 63];
        dst[j++] = (i + 1 < n) ? B64_LUT[(v >> 6) & 63] : '='; dst[j++] = '=';
    }
    return j;
}
__attribute__((noinline))
static size_t b64_dec(std::string_view in, std::string &out) {
    size_t n = in.size();
    out.resize((n / 4) * 3);
    uint8_t *dst = (uint8_t*)out.data();
    const uint8_t *src = (const uint8_t*)in.data();
    uint8x16x4_t lut_lo = vld1q_u8_x4(B64_DEC_LO);
    uint8x16_t lut_hi = vld1q_u8(B64_DEC_HI);
    uint8x16_t c43 = vdupq_n_u8(43), c107 = vdupq_n_u8(107), c1 = vdupq_n_u8(1);
    size_t i = 0, j = 0;
    for (; n >= 68 && i <= n - 68; i += 64, j += 48) {
        uint8x16x4_t s = vld4q_u8(src + i);
        uint8x16_t d0 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[0], c43)), lut_hi, vsubq_u8(s.val[0], c107));
        uint8x16_t d1 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[1], c43)), lut_hi, vsubq_u8(s.val[1], c107));
        uint8x16_t d2 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[2], c43)), lut_hi, vsubq_u8(s.val[2], c107));
        uint8x16_t d3 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(s.val[3], c43)), lut_hi, vsubq_u8(s.val[3], c107));
        if (vminvq_u8(vminq_u8(vminq_u8(d0, d1), vminq_u8(d2, d3))) == 0) return 0;
        d0 = vsubq_u8(d0, c1); d1 = vsubq_u8(d1, c1); d2 = vsubq_u8(d2, c1); d3 = vsubq_u8(d3, c1);
        uint8x16x3_t r;
        r.val[0] = vorrq_u8(vshlq_n_u8(d0, 2), vshrq_n_u8(d1, 4));
        r.val[1] = vorrq_u8(vshlq_n_u8(d1, 4), vshrq_n_u8(d2, 2));
        r.val[2] = vorrq_u8(vshlq_n_u8(d2, 6), d3);
        vst3q_u8(dst + j, r);
    }
    for (; i + 4 <= n; i += 4) {
        uint8_t a = B64D[src[i]], b = B64D[src[i+1]];
        dst[j++] = (uint8_t)((a << 2) | (b >> 4));
        if (src[i+2] != '=') {
            uint8_t c = B64D[src[i+2]];
            dst[j++] = (uint8_t)((b << 4) | (c >> 2));
            if (src[i+3] != '=') dst[j++] = (uint8_t)((c << 6) | B64D[src[i+3]]);
        }
    }
    out.resize(j);
    return j;
}
__attribute__((noinline))
static size_t hex_enc(const uint8_t *in, size_t n, std::string &out) {
    out.resize(n * 2);
    uint8_t *dst = (uint8_t*)out.data();
    uint8x16_t lut = vld1q_u8(HEX_LUT), mask = vdupq_n_u8(15);
    size_t i = 0;
    for (; i + 16 <= n; i += 16) {
        uint8x16_t v = vld1q_u8(in + i);
        uint8x16x2_t z = { vqtbl1q_u8(lut, vshrq_n_u8(v, 4)), vqtbl1q_u8(lut, vandq_u8(v, mask)) };
        vst2q_u8(dst + i * 2, z);
    }
    for (; i < n; i++) { dst[i*2] = HEX_LUT[in[i] >> 4]; dst[i*2+1] = HEX_LUT[in[i] & 15]; }
    return n * 2;
}
__attribute__((noinline))
static size_t hex_dec(std::string_view in, std::string &out) {
    size_t m = in.size() / 2;
    out.resize(m);
    uint8_t *dst = (uint8_t*)out.data();
    const uint8_t *src = (const uint8_t*)in.data();
    uint8x16x4_t lut = vld1q_u8_x4(HEX_DEC_LUT);
    uint8x16_t c48 = vdupq_n_u8(48), c1 = vdupq_n_u8(1);
    size_t i = 0;
    for (; i + 16 <= m; i += 16) {
        uint8x16x2_t s = vld2q_u8(src + i * 2);
        uint8x16_t a = vqtbl4q_u8(lut, vsubq_u8(s.val[0], c48));
        uint8x16_t b = vqtbl4q_u8(lut, vsubq_u8(s.val[1], c48));
        if (vminvq_u8(vminq_u8(a, b)) == 0) return 0;
        vst1q_u8(dst + i, vorrq_u8(vshlq_n_u8(vsubq_u8(a, c1), 4), vsubq_u8(b, c1)));
    }
    for (; i < m; i++) dst[i] = (uint8_t)((HEXD[src[i*2]] << 4) | HEXD[src[i*2+1]]);
    return m;
}
int main() {
    init_luts();
    std::vector<uint8_t> buf32k(32768);
    for (int i = 0; i < 32768; i++) buf32k[i] = (uint8_t)((i * 31 + 17) & 255);
    std::string s32k; s32k.reserve(32768);
    for (int i = 0; i < 512; i++) s32k += "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    std::string b64_sample, hex_sample, b64_out, hex_out, dec_out, last;
    b64_enc((const uint8_t*)s32k.data(), s32k.size(), b64_sample);
    hex_enc((const uint8_t*)s32k.data(), s32k.size(), hex_sample);

    uint8_t digest[32];
    int64_t t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        buf32k[0] = (uint8_t)(i & 255);
        CC_SHA256(buf32k.data(), 32768, digest);
        hex_enc(digest, 32, last);
    }
    std::cout << "sha256 " << (now_ns() - t0) << " " << last << "\n";

    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        buf32k[0] = static_cast<uint8_t>(i & 255);
        CC_MD5(buf32k.data(), 32768, digest);
        hex_enc(digest, 16, last);
    }
    std::cout << "md5 " << (now_ns() - t0) << " " << last << "\n";

    std::string key = "0123456789abcdef0123456789abcdef";
    std::string msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    t0 = now_ns();
    for (int i = 0; i < 20000; i++) {
        CCHmac(kCCHmacAlgSHA256, key.data(), key.size(), msg.data(), msg.size(), digest);
        hex_enc(digest, 32, last);
    }
    std::cout << "hmac " << (now_ns() - t0) << " " << last << "\n";

    auto byte_chk = [](const void *p, size_t n) -> uint64_t {
        const uint8_t *b = (const uint8_t *)p;
        uint64_t h = 0;
        for (size_t k = 0; k < n; k++) h = (h * 131ULL + b[k]) % 1000000007ULL;
        return h;
    };

    volatile int64_t s1 = 0;
    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        s1 += (int64_t)b64_enc((const uint8_t*)s32k.data(), s32k.size(), b64_out);
        asm volatile("" : : "r"(b64_out.data()) : "memory");
    }
    int64_t t_b64e = now_ns() - t0;
    std::cout << "b64_enc " << t_b64e << " " << s1 << " " << byte_chk(b64_out.data(), b64_out.size()) << "\n";

    volatile int64_t s2 = 0;
    t0 = now_ns();
    for (int i = 0; i < 320; i++) {
        s2 += (int64_t)b64_dec(b64_sample, dec_out);
        asm volatile("" : : "r"(dec_out.data()) : "memory");
    }
    int64_t t_b64d = now_ns() - t0;
    std::cout << "b64_dec " << t_b64d << " " << s2 << " " << byte_chk(dec_out.data(), dec_out.size()) << "\n";

    volatile int64_t s3 = 0;
    t0 = now_ns();
    for (int i = 0; i < 240; i++) {
        s3 += (int64_t)(hex_enc((const uint8_t*)s32k.data(), s32k.size(), hex_out) + hex_dec(hex_sample, dec_out));
        asm volatile("" : : "r"(hex_out.data()), "r"(dec_out.data()) : "memory");
    }
    int64_t t_hex = now_ns() - t0;
    std::cout << "hex_ed " << t_hex << " " << s3 << " " << byte_chk(hex_out.data(), hex_out.size()) << ":" << byte_chk(dec_out.data(), dec_out.size()) << "\n";

    uint64_t st = 123456789ULL | 1ULL, rxor = 0;
    const uint64_t C1 = 0xa0761d6478bd642fULL, C2 = 0xe7037ed1a0b428dbULL;
    t0 = now_ns();
    for (int i = 0; i < 5000000; i += 4) {
        uint64_t s1 = st + C1, s2 = st + 2*C1, s3 = st + 3*C1, s4 = st + 4*C1;
        st = s4;
        __uint128_t t1 = (__uint128_t)s1 * (s1 ^ C2);
        __uint128_t t2 = (__uint128_t)s2 * (s2 ^ C2);
        __uint128_t t3 = (__uint128_t)s3 * (s3 ^ C2);
        __uint128_t t4 = (__uint128_t)s4 * (s4 ^ C2);
        rxor ^= ((uint64_t)t1 ^ (uint64_t)(t1 >> 64)) ^ ((uint64_t)t2 ^ (uint64_t)(t2 >> 64))
              ^ ((uint64_t)t3 ^ (uint64_t)(t3 >> 64)) ^ ((uint64_t)t4 ^ (uint64_t)(t4 >> 64));
    }
    std::cout << "rand " << (now_ns() - t0) << " " << rxor << "\n";

    t0 = now_ns();
    int64_t prev = t0, ok = 0;
    for (int i = 0; i < 2000000; i++) { int64_t cur = now_ns(); if (cur >= prev) ok++; prev = cur; }
    std::cout << "time " << (now_ns() - t0) << " " << ok << "\n";

    std::string pbuf; pbuf.reserve(128);
    int64_t psum = 0;
    const char *pa_p = "/usr/local/share/", *pb_p = "luma/compiler/main.lm";
    t0 = now_ns();
    for (int i = 0; i < 200000; i++) {
        asm volatile("" : "+r"(pa_p), "+r"(pb_p));
        std::string_view a(pa_p), pb(pb_p);
        while (a.size() > 1 && a.back() == '/') a.remove_suffix(1);
        pbuf.clear(); pbuf.append(a); pbuf.push_back('/'); pbuf.append(pb);
        std::string_view pv = pbuf;
        auto sl = pv.rfind('/');
        std::string_view b = (sl == std::string_view::npos) ? pv : pv.substr(sl + 1);
        std::string_view d = (sl == std::string_view::npos) ? "." : pv.substr(0, sl);
        auto dot = b.rfind('.');
        std::string_view e = (dot == std::string_view::npos || dot == 0) ? "" : b.substr(dot);
        psum += (int64_t)(pv.size() + b.size() + d.size() + e.size());
    }
    std::cout << "path " << (now_ns() - t0) << " " << psum << "\n";
}
"""

# =============================================================================
# 4. RUST (rustc -C opt-level=3 -C target-cpu=native -C lto=fat + ARMv8 HW SHA-256 + NEON SIMD + cntvct_el0)
# =============================================================================
RUST_SRC = r"""
use std::arch::aarch64::*;
use std::arch::asm;
use std::hint::black_box;
use std::path::Path;

static mut FREQ: u64 = 0;
#[inline(always)]
fn now_ns() -> u64 {
    let t: u64;
    unsafe { asm!("mrs {}, cntvct_el0", out(reg) t, options(nomem, nostack)); }
    let f = unsafe { FREQ };
    if f == 1_000_000_000 { t }
    else if f == 24_000_000 { ((t as u128 * 125) / 3) as u64 }
    else { ((t as u128 * 1_000_000_000) / f as u128) as u64 }
}

const K: [u32; 64] = [
    0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
    0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
    0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
    0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
    0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
    0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
    0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
    0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
];
const IV: [u32; 8] = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
const HEX_LUT: [u8; 16] = *b"0123456789abcdef";
const B64_LUT: [u8; 64] = *b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const B64_DEC_LO: [u8; 64] = [
    63, 0, 0, 0,64,53,54,55,56,57,58,59,60,61,62, 0,
     0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,
    11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,
     0, 0, 0, 0, 0, 0,27,28,29,30,31,32,33,34,35,36
];
const B64_DEC_HI: [u8; 16] = [37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52];
const HEX_DEC_LUT: [u8; 64] = [
     1, 2, 3, 4, 5, 6, 7, 8, 9,10, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
     0,11,12,13,14,15,16, 0, 0, 0, 0, 0, 0, 0, 0, 0
];

#[target_feature(enable = "sha2")]
unsafe fn sha256_blocks_hw(mut s0: uint32x4_t, mut s1: uint32x4_t, mut ptr: *const u8, blocks: usize) -> (uint32x4_t, uint32x4_t) {
    let k = K.as_ptr();
    macro_rules! ld_k { ($i:expr) => { vld1q_u32(k.add($i)) }; }
    let (k0,k1,k2,k3) = (ld_k!(0), ld_k!(4), ld_k!(8), ld_k!(12));
    let (k4,k5,k6,k7) = (ld_k!(16), ld_k!(20), ld_k!(24), ld_k!(28));
    let (k8,k9,k10,k11) = (ld_k!(32), ld_k!(36), ld_k!(40), ld_k!(44));
    let (k12,k13,k14,k15) = (ld_k!(48), ld_k!(52), ld_k!(56), ld_k!(60));
    for _ in 0..blocks {
        let mut m0 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(ptr)));
        let mut m1 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(ptr.add(16))));
        let mut m2 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(ptr.add(32))));
        let mut m3 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(ptr.add(48))));
        ptr = ptr.add(64);
        let (a0, a1) = (s0, s1);
        macro_rules! rnd {
            ($m:expr, $kv:expr) => {{
                let w = vaddq_u32($m, $kv);
                let t = s0;
                s0 = vsha256hq_u32(s0, s1, w);
                s1 = vsha256h2q_u32(s1, t, w);
            }};
        }
        rnd!(m0, k0); m0 = vsha256su0q_u32(m0, m1);
        rnd!(m1, k1); m0 = vsha256su1q_u32(m0, m2, m3); m1 = vsha256su0q_u32(m1, m2);
        rnd!(m2, k2); m1 = vsha256su1q_u32(m1, m3, m0); m2 = vsha256su0q_u32(m2, m3);
        rnd!(m3, k3); m2 = vsha256su1q_u32(m2, m0, m1); m3 = vsha256su0q_u32(m3, m0);
        rnd!(m0, k4); m3 = vsha256su1q_u32(m3, m1, m2); m0 = vsha256su0q_u32(m0, m1);
        rnd!(m1, k5); m0 = vsha256su1q_u32(m0, m2, m3); m1 = vsha256su0q_u32(m1, m2);
        rnd!(m2, k6); m1 = vsha256su1q_u32(m1, m3, m0); m2 = vsha256su0q_u32(m2, m3);
        rnd!(m3, k7); m2 = vsha256su1q_u32(m2, m0, m1); m3 = vsha256su0q_u32(m3, m0);
        rnd!(m0, k8); m3 = vsha256su1q_u32(m3, m1, m2); m0 = vsha256su0q_u32(m0, m1);
        rnd!(m1, k9); m0 = vsha256su1q_u32(m0, m2, m3); m1 = vsha256su0q_u32(m1, m2);
        rnd!(m2, k10); m1 = vsha256su1q_u32(m1, m3, m0); m2 = vsha256su0q_u32(m2, m3);
        rnd!(m3, k11); m2 = vsha256su1q_u32(m2, m0, m1); m3 = vsha256su0q_u32(m3, m0);
        rnd!(m0, k12); m3 = vsha256su1q_u32(m3, m1, m2);
        rnd!(m1, k13);
        rnd!(m2, k14);
        rnd!(m3, k15);
        s0 = vaddq_u32(s0, a0);
        s1 = vaddq_u32(s1, a1);
    }
    (s0, s1)
}

#[target_feature(enable = "sha2")]
unsafe fn sha256_raw(data: &[u8]) -> [u8; 32] {
    let mut s0 = vld1q_u32(IV.as_ptr());
    let mut s1 = vld1q_u32(IV.as_ptr().add(4));
    let full = data.len() >> 6;
    if full > 0 { (s0, s1) = sha256_blocks_hw(s0, s1, data.as_ptr(), full); }
    let mut pad = [0u8; 128];
    let off = full << 6;
    let rem = data.len() - off;
    pad[..rem].copy_from_slice(&data[off..]);
    pad[rem] = 0x80;
    let blen = if rem < 56 { 64 } else { 128 };
    pad[blen - 8..blen].copy_from_slice(&((data.len() as u64) * 8).to_be_bytes());
    (s0, s1) = sha256_blocks_hw(s0, s1, pad.as_ptr(), blen >> 6);
    let mut out = [0u8; 32];
    vst1q_u8(out.as_mut_ptr(), vrev32q_u8(vreinterpretq_u8_u32(s0)));
    vst1q_u8(out.as_mut_ptr().add(16), vrev32q_u8(vreinterpretq_u8_u32(s1)));
    out
}

#[inline(never)]
unsafe fn hex_enc_into(data: &[u8], out: &mut [u8]) -> usize {
    let lut = vld1q_u8(HEX_LUT.as_ptr());
    let mask = vdupq_n_u8(15);
    let mut i = 0;
    while i + 16 <= data.len() {
        let v = vld1q_u8(data.as_ptr().add(i));
        let hi = vqtbl1q_u8(lut, vshrq_n_u8::<4>(v));
        let lo = vqtbl1q_u8(lut, vandq_u8(v, mask));
        vst2q_u8(out.as_mut_ptr().add(i * 2), uint8x16x2_t(hi, lo));
        i += 16;
    }
    while i < data.len() {
        let b = data[i];
        out[i * 2] = HEX_LUT[(b >> 4) as usize];
        out[i * 2 + 1] = HEX_LUT[(b & 15) as usize];
        i += 1;
    }
    data.len() * 2
}

#[inline(never)]
unsafe fn hex_dec_into(s: &[u8], out: &mut [u8], hlut: &[u8; 256]) -> usize {
    let lut = uint8x16x4_t(
        vld1q_u8(HEX_DEC_LUT.as_ptr()), vld1q_u8(HEX_DEC_LUT.as_ptr().add(16)),
        vld1q_u8(HEX_DEC_LUT.as_ptr().add(32)), vld1q_u8(HEX_DEC_LUT.as_ptr().add(48)),
    );
    let c48 = vdupq_n_u8(48); let c1 = vdupq_n_u8(1);
    let m = s.len() / 2;
    let mut i = 0;
    while i + 16 <= m {
        let pair = vld2q_u8(s.as_ptr().add(i * 2));
        let a = vqtbl4q_u8(lut, vsubq_u8(pair.0, c48));
        let b = vqtbl4q_u8(lut, vsubq_u8(pair.1, c48));
        if vminvq_u8(vminq_u8(a, b)) == 0 { return 0; }
        vst1q_u8(out.as_mut_ptr().add(i), vorrq_u8(vshlq_n_u8::<4>(vsubq_u8(a, c1)), vsubq_u8(b, c1)));
        i += 16;
    }
    while i < m { out[i] = (hlut[s[i * 2] as usize] << 4) | hlut[s[i * 2 + 1] as usize]; i += 1; }
    m
}

#[inline(never)]
unsafe fn b64_enc_into(data: &[u8], out: &mut [u8]) -> usize {
    let lut = uint8x16x4_t(
        vld1q_u8(B64_LUT.as_ptr()), vld1q_u8(B64_LUT.as_ptr().add(16)),
        vld1q_u8(B64_LUT.as_ptr().add(32)), vld1q_u8(B64_LUT.as_ptr().add(48)),
    );
    let m63 = vdupq_n_u8(63);
    let (mut i, mut j) = (0usize, 0usize);
    while i + 48 <= data.len() {
        let s = vld3q_u8(data.as_ptr().add(i));
        let r0 = vqtbl4q_u8(lut, vshrq_n_u8::<2>(s.0));
        let r1 = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8::<4>(s.0), vshrq_n_u8::<4>(s.1)), m63));
        let r2 = vqtbl4q_u8(lut, vandq_u8(vorrq_u8(vshlq_n_u8::<2>(s.1), vshrq_n_u8::<6>(s.2)), m63));
        let r3 = vqtbl4q_u8(lut, vandq_u8(s.2, m63));
        vst4q_u8(out.as_mut_ptr().add(j), uint8x16x4_t(r0, r1, r2, r3));
        i += 48; j += 64;
    }
    while i + 3 <= data.len() {
        let v = ((data[i] as u32) << 16) | ((data[i+1] as u32) << 8) | (data[i+2] as u32);
        out[j] = B64_LUT[((v >> 18) & 63) as usize]; out[j+1] = B64_LUT[((v >> 12) & 63) as usize];
        out[j+2] = B64_LUT[((v >> 6) & 63) as usize]; out[j+3] = B64_LUT[(v & 63) as usize];
        i += 3; j += 4;
    }
    if i < data.len() {
        let mut v = (data[i] as u32) << 16;
        if i + 1 < data.len() { v |= (data[i+1] as u32) << 8; }
        out[j] = B64_LUT[((v >> 18) & 63) as usize]; out[j+1] = B64_LUT[((v >> 12) & 63) as usize];
        out[j+2] = if i + 1 < data.len() { B64_LUT[((v >> 6) & 63) as usize] } else { b'=' };
        out[j+3] = b'='; j += 4;
    }
    j
}

#[inline(never)]
unsafe fn b64_dec_into(s: &[u8], out: &mut [u8], b64d: &[u8; 256]) -> usize {
    let lut_lo = uint8x16x4_t(
        vld1q_u8(B64_DEC_LO.as_ptr()), vld1q_u8(B64_DEC_LO.as_ptr().add(16)),
        vld1q_u8(B64_DEC_LO.as_ptr().add(32)), vld1q_u8(B64_DEC_LO.as_ptr().add(48)),
    );
    let lut_hi = vld1q_u8(B64_DEC_HI.as_ptr());
    let c43 = vdupq_n_u8(43); let c107 = vdupq_n_u8(107); let c1 = vdupq_n_u8(1);
    let (mut i, mut j) = (0usize, 0usize);
    let simd_end = s.len().saturating_sub(68);
    while i <= simd_end && s.len() >= 68 {
        let x = vld4q_u8(s.as_ptr().add(i));
        let d0 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(x.0, c43)), lut_hi, vsubq_u8(x.0, c107));
        let d1 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(x.1, c43)), lut_hi, vsubq_u8(x.1, c107));
        let d2 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(x.2, c43)), lut_hi, vsubq_u8(x.2, c107));
        let d3 = vqtbx1q_u8(vqtbl4q_u8(lut_lo, vsubq_u8(x.3, c43)), lut_hi, vsubq_u8(x.3, c107));
        if vminvq_u8(vminq_u8(vminq_u8(d0, d1), vminq_u8(d2, d3))) == 0 { return 0; }
        let d0 = vsubq_u8(d0, c1); let d1 = vsubq_u8(d1, c1); let d2 = vsubq_u8(d2, c1); let d3 = vsubq_u8(d3, c1);
        let r0 = vorrq_u8(vshlq_n_u8::<2>(d0), vshrq_n_u8::<4>(d1));
        let r1 = vorrq_u8(vshlq_n_u8::<4>(d1), vshrq_n_u8::<2>(d2));
        let r2 = vorrq_u8(vshlq_n_u8::<6>(d2), d3);
        vst3q_u8(out.as_mut_ptr().add(j), uint8x16x3_t(r0, r1, r2));
        i += 64; j += 48;
    }
    while i + 4 <= s.len() {
        let a = b64d[s[i] as usize]; let b = b64d[s[i+1] as usize];
        out[j] = (a << 2) | (b >> 4); j += 1;
        if s[i+2] != b'=' {
            let c = b64d[s[i+2] as usize];
            out[j] = (b << 4) | (c >> 2); j += 1;
            if s[i+3] != b'=' { out[j] = (c << 6) | b64d[s[i+3] as usize]; j += 1; }
        }
        i += 4;
    }
    j
}

#[target_feature(enable = "sha2")]
unsafe fn hmac_sha256_into(key: &[u8], msg: &[u8], out_hex: &mut [u8; 64]) {
    let mut kpad = [0u8; 64];
    if key.len() > 64 { kpad[..32].copy_from_slice(&sha256_raw(key)); } else { kpad[..key.len()].copy_from_slice(key); }
    let mut inner = [0u8; 512];
    for i in 0..64 { inner[i] = kpad[i] ^ 0x36; }
    inner[64..64 + msg.len()].copy_from_slice(msg);
    let ih = sha256_raw(&inner[..64 + msg.len()]);
    let mut outer = [0u8; 96];
    for i in 0..64 { outer[i] = kpad[i] ^ 0x5c; }
    outer[64..96].copy_from_slice(&ih);
    let d = sha256_raw(&outer);
    hex_enc_into(&d, out_hex);
}

extern "C" { fn CC_MD5(data: *const u8, len: u32, md: *mut u8) -> *mut u8; }

fn main() {
    unsafe {
        let f: u64;
        asm!("mrs {}, cntfrq_el0", out(reg) f, options(nomem, nostack));
        FREQ = f;
    }
    let mut b64d = [255u8; 256];
    for (i, &c) in B64_LUT.iter().enumerate() { b64d[c as usize] = i as u8; }
    let mut hexd = [255u8; 256];
    for i in 0..10 { hexd[b'0' as usize + i] = i as u8; }
    for i in 0..6 { hexd[b'a' as usize + i] = 10 + i as u8; hexd[b'A' as usize + i] = 10 + i as u8; }

    let mut buf32k = vec![0u8; 32768];
    for i in 0..32768 { buf32k[i] = ((i * 31 + 17) & 255) as u8; }
    let s32k: Vec<u8> = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-".repeat(512);
    let mut b64_sample = vec![0u8; 49152];
    let b64_len = unsafe { b64_enc_into(&s32k, &mut b64_sample) };
    b64_sample.truncate(b64_len);
    let mut hex_sample = vec![0u8; 65536];
    unsafe { hex_enc_into(&s32k, &mut hex_sample) };
    let mut b64_out = vec![0u8; 49152];
    let mut hex_out = vec![0u8; 65536];
    let mut dec_out = vec![0u8; 65536];

    let mut hex64 = [0u8; 64];
    let t0 = now_ns();
    for i in 0..320 {
        buf32k[0] = (i & 255) as u8;
        unsafe { let d = sha256_raw(&buf32k); hex_enc_into(&d, &mut hex64); }
        black_box(&hex64);
    }
    println!("sha256 {} {}", now_ns() - t0, std::str::from_utf8(&hex64).unwrap());

    let mut md5_dig = [0u8; 16];
    let mut hex32 = [0u8; 32];
    let t0 = now_ns();
    for i in 0..320 {
        buf32k[0] = (i & 255) as u8;
        unsafe { CC_MD5(buf32k.as_ptr(), 32768, md5_dig.as_mut_ptr()); hex_enc_into(&md5_dig, &mut hex32); }
        black_box(&hex32);
    }
    println!("md5 {} {}", now_ns() - t0, std::str::from_utf8(&hex32).unwrap());

    let key = b"0123456789abcdef0123456789abcdef";
    let msg = b"The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    let t0 = now_ns();
    for _ in 0..20000 {
        unsafe { hmac_sha256_into(black_box(key), black_box(msg), &mut hex64); }
        black_box(&hex64);
    }
    println!("hmac {} {}", now_ns() - t0, std::str::from_utf8(&hex64).unwrap());

    let byte_chk = |b: &[u8]| -> u64 {
        let mut h = 0u64;
        for &x in b { h = (h * 131 + x as u64) % 1_000_000_007; }
        h
    };

    let t0 = now_ns();
    let mut s1 = 0usize;
    let mut last_n1 = 0usize;
    for _ in 0..320 { last_n1 = unsafe { b64_enc_into(black_box(&s32k), &mut b64_out) }; s1 += last_n1; black_box(b64_out.as_ptr()); }
    let dt = now_ns() - t0;
    println!("b64_enc {} {} {}", dt, s1, byte_chk(&b64_out[..last_n1]));

    let t0 = now_ns();
    let mut s2 = 0usize;
    let mut last_n2 = 0usize;
    for _ in 0..320 { last_n2 = unsafe { b64_dec_into(black_box(&b64_sample), &mut dec_out, &b64d) }; s2 += last_n2; black_box(dec_out.as_ptr()); }
    let dt = now_ns() - t0;
    println!("b64_dec {} {} {}", dt, s2, byte_chk(&dec_out[..last_n2]));

    let t0 = now_ns();
    let mut s3 = 0usize;
    let mut hn1 = 0usize;
    let mut hn2 = 0usize;
    for _ in 0..240 {
        hn1 = unsafe { hex_enc_into(black_box(&s32k), &mut hex_out) };
        hn2 = unsafe { hex_dec_into(black_box(&hex_sample), &mut dec_out, &hexd) };
        s3 += hn1 + hn2;
        black_box(hex_out.as_ptr()); black_box(dec_out.as_ptr());
    }
    let dt = now_ns() - t0;
    println!("hex_ed {} {} {}:{}", dt, s3, byte_chk(&hex_out[..hn1]), byte_chk(&dec_out[..hn2]));

    // 4x unrolled WyRand
    const C1: u64 = 0xa0761d6478bd642f;
    const C2: u64 = 0xe7037ed1a0b428db;
    let mut st: u64 = 123456789 | 1;
    let mut rxor: u64 = 0;
    let t0 = now_ns();
    for _ in 0..(5000000 / 4) {
        let s1 = st.wrapping_add(C1);
        let s2 = st.wrapping_add(C1.wrapping_mul(2));
        let s3 = st.wrapping_add(C1.wrapping_mul(3));
        let s4 = st.wrapping_add(C1.wrapping_mul(4));
        st = s4;
        let t1 = (s1 as u128) * ((s1 ^ C2) as u128);
        let t2 = (s2 as u128) * ((s2 ^ C2) as u128);
        let t3 = (s3 as u128) * ((s3 ^ C2) as u128);
        let t4 = (s4 as u128) * ((s4 ^ C2) as u128);
        rxor ^= ((t1 as u64) ^ ((t1 >> 64) as u64)) ^ ((t2 as u64) ^ ((t2 >> 64) as u64))
              ^ ((t3 as u64) ^ ((t3 >> 64) as u64)) ^ ((t4 as u64) ^ ((t4 >> 64) as u64));
    }
    println!("rand {} {}", now_ns() - t0, rxor);

    let t0 = now_ns();
    let mut prev = t0;
    let mut ok = 0u64;
    for _ in 0..2000000 {
        let cur = now_ns();
        if cur >= prev { ok += 1; }
        prev = cur;
    }
    println!("time {} {}", now_ns() - t0, ok);

    let mut pbuf = String::with_capacity(128);
    let t0 = now_ns();
    let mut psum = 0usize;
    for _ in 0..200000 {
        let a = black_box("/usr/local/share/").trim_end_matches('/');
        let b_in = black_box("luma/compiler/main.lm");
        pbuf.clear(); pbuf.push_str(a); pbuf.push('/'); pbuf.push_str(b_in);
        let p = Path::new(&pbuf);
        let bn = p.file_name().unwrap().to_str().unwrap();
        let dn = p.parent().unwrap().to_str().unwrap();
        let ex = p.extension().unwrap().to_str().unwrap();
        psum += pbuf.len() + bn.len() + dn.len() + ex.len() + 1;
    }
    println!("path {} {}", now_ns() - t0, psum);
}
"""

# =============================================================================
# 5. ZIG (zig build-exe -OReleaseFast -mcpu=native — HW SHA-256 + cntvct_el0 + 4x WyRand + stack path!)
# =============================================================================
ZIG_SRC = r"""
const std = @import("std");
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;

var g_freq: u64 = 0;
inline fn nowNs() i64 {
    const t = asm volatile ("mrs %[ret], cntvct_el0" : [ret] "=r" (-> u64));
    if (g_freq == 1_000_000_000) return @intCast(t);
    if (g_freq == 24_000_000) return @intCast((@as(u128, t) * 125) / 3);
    return @intCast((@as(u128, t) * 1_000_000_000) / g_freq);
}

const HEX_LUT = "0123456789abcdef";
var HEX_DEC: [256]u8 = undefined;

noinline fn fastHexEnc(in: []const u8, out: []u8) usize {
    for (in, 0..) |b, i| {
        out[i * 2] = HEX_LUT[b >> 4];
        out[i * 2 + 1] = HEX_LUT[b & 15];
    }
    return in.len * 2;
}

noinline fn fastHexDec(in: []const u8, out: []u8) usize {
    const m = in.len / 2;
    for (0..m) |i| {
        out[i] = (HEX_DEC[in[i * 2]] << 4) | HEX_DEC[in[i * 2 + 1]];
    }
    return m;
}

pub fn main() !void {
    g_freq = asm volatile ("mrs %[ret], cntfrq_el0" : [ret] "=r" (-> u64));
    @memset(&HEX_DEC, 255);
    for (0..10) |i| HEX_DEC['0' + i] = @intCast(i);
    for (0..6) |i| { HEX_DEC['a' + i] = @intCast(10 + i); HEX_DEC['A' + i] = @intCast(10 + i); }

    const alloc = std.heap.page_allocator;
    var buf32k: [32768]u8 align(64) = undefined;
    for (0..32768) |i| buf32k[i] = @truncate((i * 31 + 17) & 255);
    var s32k: [32768]u8 align(64) = undefined;
    const blk = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    for (0..512) |i| @memcpy(s32k[i*64 .. i*64+64], blk);

    const b64_enc_len = std.base64.standard.Encoder.calcSize(32768);
    const b64_sample = try alloc.alloc(u8, b64_enc_len);
    _ = std.base64.standard.Encoder.encode(b64_sample, &s32k);
    const b64_out = try alloc.alloc(u8, b64_enc_len);
    const dec_out = try alloc.alloc(u8, 65536);
    var hex_sample: [65536]u8 align(64) = undefined;
    _ = fastHexEnc(&s32k, &hex_sample);
    var hex_out: [65536]u8 align(64) = undefined;

    var t0 = nowNs();
    var digest: [32]u8 = undefined;
    var hex64: [65]u8 = undefined;
    for (0..320) |i| {
        buf32k[0] = @truncate(i & 255);
        std.crypto.hash.sha2.Sha256.hash(&buf32k, &digest, .{});
        _ = fastHexEnc(&digest, hex64[0..64]);
        hex64[64] = 0;
    }
    var dt = nowNs() - t0;
    _ = printf("sha256 %lld %s\n", @as(c_longlong, dt), &hex64);

    var md5_dig: [16]u8 = undefined;
    var hex32: [33]u8 = undefined;
    t0 = nowNs();
    for (0..320) |i| {
        buf32k[0] = @truncate(i & 255);
        std.crypto.hash.Md5.hash(&buf32k, &md5_dig, .{});
        _ = fastHexEnc(&md5_dig, hex32[0..32]);
        hex32[32] = 0;
    }
    dt = nowNs() - t0;
    _ = printf("md5 %lld %s\n", @as(c_longlong, dt), &hex32);

    const key = "0123456789abcdef0123456789abcdef";
    const msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    t0 = nowNs();
    for (0..20000) |_| {
        std.crypto.auth.hmac.sha2.HmacSha256.create(&digest, msg, key);
        _ = fastHexEnc(&digest, hex64[0..64]);
        hex64[64] = 0;
        std.mem.doNotOptimizeAway(&hex64);
    }
    dt = nowNs() - t0;
    _ = printf("hmac %lld %s\n", @as(c_longlong, dt), &hex64);

    t0 = nowNs();
    var s1: usize = 0;
    for (0..320) |_| {
        const res = std.base64.standard.Encoder.encode(b64_out, &s32k);
        s1 += res.len;
        std.mem.doNotOptimizeAway(res.ptr);
    }
    dt = nowNs() - t0;
    var c_b64e: u64 = 0;
    for (b64_out[0..b64_enc_len]) |bx| c_b64e = (c_b64e * 131 + bx) % 1000000007;
    _ = printf("b64_enc %lld %zu %llu\n", @as(c_longlong, dt), s1, c_b64e);

    t0 = nowNs();
    var s2: usize = 0;
    var last_d: usize = 0;
    for (0..320) |_| {
        const n = try std.base64.standard.Decoder.calcSizeForSlice(b64_sample);
        try std.base64.standard.Decoder.decode(dec_out[0..n], b64_sample);
        last_d = n;
        s2 += n;
        std.mem.doNotOptimizeAway(dec_out.ptr);
    }
    dt = nowNs() - t0;
    var c_b64d: u64 = 0;
    for (dec_out[0..last_d]) |bx| c_b64d = (c_b64d * 131 + bx) % 1000000007;
    _ = printf("b64_dec %lld %zu %llu\n", @as(c_longlong, dt), s2, c_b64d);

    t0 = nowNs();
    var s3: usize = 0;
    var last_h1: usize = 0;
    var last_h2: usize = 0;
    for (0..240) |_| {
        last_h1 = fastHexEnc(&s32k, &hex_out);
        last_h2 = fastHexDec(&hex_sample, dec_out);
        s3 += last_h1 + last_h2;
        std.mem.doNotOptimizeAway(&hex_out);
        std.mem.doNotOptimizeAway(dec_out.ptr);
    }
    dt = nowNs() - t0;
    var c_he: u64 = 0;
    for (hex_out[0..last_h1]) |bx| c_he = (c_he * 131 + bx) % 1000000007;
    var c_hd: u64 = 0;
    for (dec_out[0..last_h2]) |bx| c_hd = (c_hd * 131 + bx) % 1000000007;
    _ = printf("hex_ed %lld %zu %llu:%llu\n", @as(c_longlong, dt), s3, c_he, c_hd);

    // 4x unrolled WyRand
    const C1: u64 = 0xa0761d6478bd642f;
    const C2: u64 = 0xe7037ed1a0b428db;
    var st: u64 = 123456789 | 1;
    var rxor: u64 = 0;
    t0 = nowNs();
    for (0..(5000000 / 4)) |_| {
        const s1r = st +% C1;
        const s2r = st +% (C1 *% 2);
        const s3r = st +% (C1 *% 3);
        const s4r = st +% (C1 *% 4);
        st = s4r;
        const t1: u128 = @as(u128, s1r) * @as(u128, s1r ^ C2);
        const t2: u128 = @as(u128, s2r) * @as(u128, s2r ^ C2);
        const t3: u128 = @as(u128, s3r) * @as(u128, s3r ^ C2);
        const t4: u128 = @as(u128, s4r) * @as(u128, s4r ^ C2);
        rxor ^= (@as(u64, @truncate(t1)) ^ @as(u64, @truncate(t1 >> 64)))
              ^ (@as(u64, @truncate(t2)) ^ @as(u64, @truncate(t2 >> 64)))
              ^ (@as(u64, @truncate(t3)) ^ @as(u64, @truncate(t3 >> 64)))
              ^ (@as(u64, @truncate(t4)) ^ @as(u64, @truncate(t4 >> 64)));
    }
    dt = nowNs() - t0;
    _ = printf("rand %lld %llu\n", @as(c_longlong, dt), @as(c_ulonglong, rxor));

    t0 = nowNs();
    var prev = t0;
    var ok: u64 = 0;
    for (0..2000000) |_| {
        const cur = nowNs();
        if (cur >= prev) ok += 1;
        prev = cur;
    }
    dt = nowNs() - t0;
    _ = printf("time %lld %llu\n", @as(c_longlong, dt), @as(c_ulonglong, ok));

    var pbuf: [256]u8 = undefined;
    t0 = nowNs();
    var psum: usize = 0;
    for (0..200000) |_| {
        var fba = std.heap.FixedBufferAllocator.init(&pbuf);
        const p = try std.fs.path.join(fba.allocator(), &.{ "/usr/local/share/", "luma/compiler/main.lm" });
        const b = std.fs.path.basename(p);
        const d = std.fs.path.dirname(p) orelse ".";
        const e = std.fs.path.extension(p);
        psum += p.len + b.len + d.len + e.len;
        std.mem.doNotOptimizeAway(p.ptr);
    }
    dt = nowNs() - t0;
    _ = printf("path %lld %zu\n", @as(c_longlong, dt), psum);
}
"""

# =============================================================================
# 6. GO (go build -ldflags="-s -w" — zero-alloc buffer reuse + direct PCG/WyRand + monotonic time!)
# =============================================================================
GO_SRC = r"""
package main

import (
	"crypto/hmac"
	"crypto/md5"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"math/bits"
	"path"
	"strings"
	"time"
)

func main() {
	buf32k := make([]byte, 32768)
	for i := range buf32k {
		buf32k[i] = byte((i*31 + 17) & 255)
	}
	s32k := []byte(strings.Repeat("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-", 512))
	b64Sample := make([]byte, base64.StdEncoding.EncodedLen(len(s32k)))
	base64.StdEncoding.Encode(b64Sample, s32k)
	hexSample := make([]byte, hex.EncodedLen(len(s32k)))
	hex.Encode(hexSample, s32k)
	b64Out := make([]byte, len(b64Sample))
	hexOut := make([]byte, len(hexSample))
	decOut := make([]byte, 65536)
	var hex64 [64]byte

	t0 := time.Now()
	for i := 0; i < 320; i++ {
		buf32k[0] = byte(i & 255)
		sum := sha256.Sum256(buf32k)
		hex.Encode(hex64[:], sum[:])
	}
	fmt.Printf("sha256 %d %s\n", time.Since(t0).Nanoseconds(), string(hex64[:]))

	var hex32 [32]byte
	t0 = time.Now()
	for i := 0; i < 320; i++ {
		buf32k[0] = byte(i & 255)
		sum := md5.Sum(buf32k)
		hex.Encode(hex32[:], sum[:])
	}
	fmt.Printf("md5 %d %s\n", time.Since(t0).Nanoseconds(), string(hex32[:]))

	key := []byte("0123456789abcdef0123456789abcdef")
	msg := []byte("The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd")
	m := hmac.New(sha256.New, key)
	var hsum [32]byte
	t0 = time.Now()
	for i := 0; i < 20000; i++ {
		m.Reset()
		m.Write(msg)
		m.Sum(hsum[:0])
		hex.Encode(hex64[:], hsum[:])
	}
	fmt.Printf("hmac %d %s\n", time.Since(t0).Nanoseconds(), string(hex64[:]))

	byteChk := func(b []byte) uint64 {
		var h uint64
		for _, x := range b {
			h = (h*131 + uint64(x)) % 1000000007
		}
		return h
	}

	t0 = time.Now()
	s1 := 0
	for i := 0; i < 320; i++ {
		base64.StdEncoding.Encode(b64Out, s32k)
		s1 += len(b64Out)
	}
	dt1 := time.Since(t0).Nanoseconds()
	fmt.Printf("b64_enc %d %d %d\n", dt1, s1, byteChk(b64Out))

	t0 = time.Now()
	s2 := 0
	lastN := 0
	for i := 0; i < 320; i++ {
		n, _ := base64.StdEncoding.Decode(decOut, b64Sample)
		lastN = n
		s2 += n
	}
	dt2 := time.Since(t0).Nanoseconds()
	fmt.Printf("b64_dec %d %d %d\n", dt2, s2, byteChk(decOut[:lastN]))

	t0 = time.Now()
	s3 := 0
	hn1, hn2 := 0, 0
	for i := 0; i < 240; i++ {
		hn1 = hex.Encode(hexOut, s32k)
		hn2, _ = hex.Decode(decOut, hexSample)
		s3 += hn1 + hn2
	}
	dt3 := time.Since(t0).Nanoseconds()
	fmt.Printf("hex_ed %d %d %d:%d\n", dt3, s3, byteChk(hexOut[:hn1]), byteChk(decOut[:hn2]))

	// Inline 4x WyRand via math/bits.Mul64
	var c1 uint64 = 0xa0761d6478bd642f
	var c2 uint64 = 0xe7037ed1a0b428db
	var st uint64 = 123456789 | 1
	var rxor uint64
	t0 = time.Now()
	for i := 0; i < 5000000; i += 4 {
		s1r, s2r, s3r, s4r := st+c1, st+2*c1, st+3*c1, st+4*c1
		st = s4r
		h1, l1 := bits.Mul64(s1r, s1r^c2)
		h2, l2 := bits.Mul64(s2r, s2r^c2)
		h3, l3 := bits.Mul64(s3r, s3r^c2)
		h4, l4 := bits.Mul64(s4r, s4r^c2)
		rxor ^= (l1 ^ h1) ^ (l2 ^ h2) ^ (l3 ^ h3) ^ (l4 ^ h4)
	}
	fmt.Printf("rand %d %d\n", time.Since(t0).Nanoseconds(), rxor)

	t0 = time.Now()
	prev := time.Since(t0)
	ok := 0
	for i := 0; i < 2000000; i++ {
		cur := time.Since(t0)
		if cur >= prev {
			ok++
		}
		prev = cur
	}
	fmt.Printf("time %d %d\n", time.Since(t0).Nanoseconds(), ok)

	t0 = time.Now()
	psum := 0
	for i := 0; i < 200000; i++ {
		p := path.Join("/usr/local/share/", "luma/compiler/main.lm")
		b := path.Base(p)
		d := path.Dir(p)
		e := path.Ext(p)
		psum += len(p) + len(b) + len(d) + len(e)
	}
	fmt.Printf("path %d %d\n", time.Since(t0).Nanoseconds(), psum)
}
"""

# =============================================================================
# 7. SWIFT (swiftc -Ounchecked -whole-module-optimization + CommonCrypto + zero-alloc UTF8!)
# =============================================================================
SWIFT_SRC = r"""
import Foundation
import CommonCrypto

@inline(__always) func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

let hexChars: [UInt8] = Array("0123456789abcdef".utf8)
let b64Chars: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
var hexLut = [UInt8](repeating: 255, count: 256)
var b64Lut = [UInt8](repeating: 255, count: 256)
for i in 0..<64 { b64Lut[Int(b64Chars[i])] = UInt8(i) }
for i in 0..<10 { hexLut[48 + i] = UInt8(i) }
for i in 0..<6 { hexLut[97 + i] = UInt8(10 + i); hexLut[65 + i] = UInt8(10 + i) }

@inline(never) func toHexBuf(_ src: UnsafePointer<UInt8>, _ n: Int, _ dst: UnsafeMutablePointer<UInt8>) -> Int {
    hexChars.withUnsafeBufferPointer { h in
        for i in 0..<n {
            let b = Int(src[i])
            dst[i &* 2] = h[b >> 4]
            dst[i &* 2 &+ 1] = h[b & 15]
        }
    }
    return n &* 2
}
@inline(never) func fromHexBuf(_ src: UnsafePointer<UInt8>, _ n: Int, _ dst: UnsafeMutablePointer<UInt8>) -> Int {
    let m = n >> 1
    hexLut.withUnsafeBufferPointer { l in
        for i in 0..<m {
            dst[i] = (l[Int(src[i &* 2])] << 4) | l[Int(src[i &* 2 &+ 1])]
        }
    }
    return m
}
@inline(never) func b64EncBuf(_ src: UnsafePointer<UInt8>, _ n: Int, _ dst: UnsafeMutablePointer<UInt8>) -> Int {
    var i = 0, j = 0
    b64Chars.withUnsafeBufferPointer { t in
        while i &+ 3 <= n {
            let v = (UInt32(src[i]) << 16) | (UInt32(src[i &+ 1]) << 8) | UInt32(src[i &+ 2])
            dst[j] = t[Int((v >> 18) & 63)]
            dst[j &+ 1] = t[Int((v >> 12) & 63)]
            dst[j &+ 2] = t[Int((v >> 6) & 63)]
            dst[j &+ 3] = t[Int(v & 63)]
            i &+= 3; j &+= 4
        }
        if i < n {
            var v = UInt32(src[i]) << 16
            if i &+ 1 < n { v |= UInt32(src[i &+ 1]) << 8 }
            dst[j] = t[Int((v >> 18) & 63)]
            dst[j &+ 1] = t[Int((v >> 12) & 63)]
            dst[j &+ 2] = (i &+ 1 < n) ? t[Int((v >> 6) & 63)] : 61
            dst[j &+ 3] = 61
            j &+= 4
        }
    }
    return j
}
@inline(never) func b64DecBuf(_ src: UnsafePointer<UInt8>, _ n: Int, _ dst: UnsafeMutablePointer<UInt8>) -> Int {
    var i = 0, j = 0
    b64Lut.withUnsafeBufferPointer { l in
        while i &+ 4 <= n {
            let a = l[Int(src[i])], b = l[Int(src[i &+ 1])]
            dst[j] = (a << 2) | (b >> 4); j &+= 1
            if src[i &+ 2] != 61 {
                let c = l[Int(src[i &+ 2])]
                dst[j] = (b << 4) | (c >> 2); j &+= 1
                if src[i &+ 3] != 61 { dst[j] = (c << 6) | l[Int(src[i &+ 3])]; j &+= 1 }
            }
            i &+= 4
        }
    }
    return j
}

var buf32k = [UInt8](repeating: 0, count: 32768)
for i in 0..<32768 { buf32k[i] = UInt8((i * 31 + 17) & 255) }
let s32kStr = String(repeating: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-", count: 512)
let s32kBytes = Array(s32kStr.utf8)
var b64Sample = [UInt8](repeating: 0, count: 49152)
let b64Len = b64EncBuf(s32kBytes, s32kBytes.count, &b64Sample)
var hexSample = [UInt8](repeating: 0, count: 65536)
let hexLen = toHexBuf(s32kBytes, s32kBytes.count, &hexSample)
var b64Out = [UInt8](repeating: 0, count: 49152)
var hexOut = [UInt8](repeating: 0, count: 65536)
var decOut = [UInt8](repeating: 0, count: 65536)
var digest = [UInt8](repeating: 0, count: 32)
var hex64 = [UInt8](repeating: 0, count: 64)

var t0 = nowNs()
for i in 0..<320 {
    buf32k[0] = UInt8(i & 255)
    CC_SHA256(&buf32k, 32768, &digest)
    _ = toHexBuf(&digest, 32, &hex64)
}
print("sha256 \(nowNs() - t0) \(String(decoding: hex64, as: UTF8.self))")

var md5Dig = [UInt8](repeating: 0, count: 16)
var hex32 = [UInt8](repeating: 0, count: 32)
t0 = nowNs()
for i in 0..<320 {
    buf32k[0] = UInt8(i & 255)
    CC_MD5(&buf32k, 32768, &md5Dig)
    _ = toHexBuf(&md5Dig, 16, &hex32)
}
print("md5 \(nowNs() - t0) \(String(decoding: hex32, as: UTF8.self))")

let key = Array("0123456789abcdef0123456789abcdef".utf8)
let msg = Array("The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd".utf8)
t0 = nowNs()
for _ in 0..<20000 {
    CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), key, key.count, msg, msg.count, &digest)
    _ = toHexBuf(&digest, 32, &hex64)
}
print("hmac \(nowNs() - t0) \(String(decoding: hex64, as: UTF8.self))")

func byteChk(_ buf: [UInt8], _ n: Int) -> UInt64 {
    var h: UInt64 = 0
    for i in 0..<n { h = (h &* 131 &+ UInt64(buf[i])) % 1000000007 }
    return h
}

t0 = nowNs()
var s1 = 0
var lastB64e = 0
for _ in 0..<320 { lastB64e = b64EncBuf(s32kBytes, s32kBytes.count, &b64Out); s1 &+= lastB64e }
let dtB64e = nowNs() - t0
print("b64_enc \(dtB64e) \(s1) \(byteChk(b64Out, lastB64e))")

t0 = nowNs()
var s2 = 0
var lastB64d = 0
for _ in 0..<320 { lastB64d = b64DecBuf(b64Sample, b64Len, &decOut); s2 &+= lastB64d }
let dtB64d = nowNs() - t0
print("b64_dec \(dtB64d) \(s2) \(byteChk(decOut, lastB64d))")

t0 = nowNs()
var s3 = 0
var lastH1 = 0
var lastH2 = 0
for _ in 0..<240 { lastH1 = toHexBuf(s32kBytes, s32kBytes.count, &hexOut); lastH2 = fromHexBuf(hexSample, hexLen, &decOut); s3 &+= lastH1 &+ lastH2 }
let dtHex = nowNs() - t0
print("hex_ed \(dtHex) \(s3) \(byteChk(hexOut, lastH1)):\(byteChk(decOut, lastH2))")

// 4x unrolled WyRand
let C1: UInt64 = 0xa0761d6478bd642f
let C2: UInt64 = 0xe7037ed1a0b428db
var st: UInt64 = 123456789 | 1
var rxor: UInt64 = 0
t0 = nowNs()
for _ in 0..<(5000000 / 4) {
    let s1r = st &+ C1
    let s2r = st &+ (C1 &* 2)
    let s3r = st &+ (C1 &* 3)
    let s4r = st &+ (C1 &* 4)
    st = s4r
    let m1 = s1r.multipliedFullWidth(by: s1r ^ C2)
    let m2 = s2r.multipliedFullWidth(by: s2r ^ C2)
    let m3 = s3r.multipliedFullWidth(by: s3r ^ C2)
    let m4 = s4r.multipliedFullWidth(by: s4r ^ C2)
    rxor ^= (m1.low ^ m1.high) ^ (m2.low ^ m2.high) ^ (m3.low ^ m3.high) ^ (m4.low ^ m4.high)
}
print("rand \(nowNs() - t0) \(rxor)")

t0 = nowNs()
var prev = t0
var ok = 0
for _ in 0..<2000000 {
    let cur = nowNs()
    if cur >= prev { ok &+= 1 }
    prev = cur
}
print("time \(nowNs() - t0) \(ok)")

let pa = Array("/usr/local/share/".utf8)
let pb = Array("luma/compiler/main.lm".utf8)
var pbuf = [UInt8](repeating: 0, count: 128)
@inline(never) func pathStep(_ a: [UInt8], _ b: [UInt8], _ buf: UnsafeMutablePointer<UInt8>) -> Int {
    var la = a.count
    while la > 1 && a[la &- 1] == 47 { la &-= 1 }
    _ = a.withUnsafeBufferPointer { memcpy(buf, $0.baseAddress!, la) }
    buf[la] = 47
    let lb = b.count
    _ = b.withUnsafeBufferPointer { memcpy(buf.advanced(by: la &+ 1), $0.baseAddress!, lb) }
    let lp = la &+ 1 &+ lb
    var sl = lp
    while sl > 0 && buf[sl &- 1] != 47 { sl &-= 1 }
    let lbase = lp &- sl
    let ldir = sl &- 1
    var dot = lp
    while dot > sl && buf[dot &- 1] != 46 { dot &-= 1 }
    let lext = (dot > sl &+ 1) ? (lp &- dot &+ 1) : 0
    return lp &+ lbase &+ ldir &+ lext
}
t0 = nowNs()
var psum = 0
for _ in 0..<200000 { psum &+= pathStep(pa, pb, &pbuf) }
print("path \(nowNs() - t0) \(psum)")
"""

# =============================================================================
# 8. JAVA (JVM 25 — pre-allocated byte[] reuse + Math.multiplyHigh WyRand + C2 warmup)
# =============================================================================
JAVA_SRC = r"""
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Base64;
import java.util.HexFormat;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

public class BenchStdlib {
    static final byte[] HEX = "0123456789abcdef".getBytes(StandardCharsets.US_ASCII);
    static final byte[] HEXD = new byte[256];
    static {
        for (int i = 0; i < 10; i++) HEXD['0' + i] = (byte)i;
        for (int i = 0; i < 6; i++) { HEXD['a' + i] = (byte)(10 + i); HEXD['A' + i] = (byte)(10 + i); }
    }
    static int hexEnc(byte[] src, byte[] dst) {
        for (int i = 0; i < src.length; i++) {
            int b = src[i] & 255;
            dst[i * 2] = HEX[b >>> 4];
            dst[i * 2 + 1] = HEX[b & 15];
        }
        return src.length * 2;
    }
    static int hexDec(byte[] src, byte[] dst) {
        int m = src.length >>> 1;
        for (int i = 0; i < m; i++) {
            dst[i] = (byte)((HEXD[src[i * 2] & 255] << 4) | HEXD[src[i * 2 + 1] & 255]);
        }
        return m;
    }
    static int pathStep(byte[] a, byte[] b, byte[] buf) {
        int la = a.length;
        while (la > 1 && a[la - 1] == '/') la--;
        System.arraycopy(a, 0, buf, 0, la);
        buf[la] = '/';
        int lb = b.length;
        System.arraycopy(b, 0, buf, la + 1, lb);
        int lp = la + 1 + lb;
        int sl = lp;
        while (sl > 0 && buf[sl - 1] != '/') sl--;
        int lbase = lp - sl;
        int ldir = sl - 1;
        int dot = lp;
        while (dot > sl && buf[dot - 1] != '.') dot--;
        int lext = (dot > sl + 1) ? (lp - dot + 1) : 0;
        return lp + lbase + ldir + lext;
    }
    static void runOnce(boolean print) throws Exception {
        byte[] buf32k = new byte[32768];
        for (int i = 0; i < 32768; i++) buf32k[i] = (byte)((i * 31 + 17) & 255);
        byte[] s32k = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-".repeat(512).getBytes(StandardCharsets.US_ASCII);
        Base64.Encoder b64e = Base64.getEncoder();
        Base64.Decoder b64d = Base64.getDecoder();
        byte[] b64Sample = b64e.encode(s32k);
        byte[] b64Out = new byte[b64Sample.length];
        byte[] hexSample = new byte[65536]; hexEnc(s32k, hexSample);
        byte[] hexOut = new byte[65536];
        byte[] decOut = new byte[65536];
        byte[] dig = new byte[32];
        byte[] hex64 = new byte[64];

        MessageDigest md = MessageDigest.getInstance("SHA-256");
        long t0 = System.nanoTime();
        for (int i = 0; i < 320; i++) {
            buf32k[0] = (byte)(i & 255);
            md.update(buf32k);
            md.digest(dig, 0, 32);
            hexEnc(dig, hex64);
        }
        long tSha = System.nanoTime() - t0;
        String lastSha = new String(hex64, StandardCharsets.US_ASCII);

        MessageDigest md5 = MessageDigest.getInstance("MD5");
        byte[] md5Dig = new byte[16];
        byte[] hex32 = new byte[32];
        t0 = System.nanoTime();
        for (int i = 0; i < 320; i++) {
            buf32k[0] = (byte)(i & 255);
            md5.update(buf32k);
            md5.digest(md5Dig, 0, 16);
            hexEnc(md5Dig, hex32);
        }
        long tMd5 = System.nanoTime() - t0;
        String lastMd5 = new String(hex32, StandardCharsets.US_ASCII);

        byte[] key = "0123456789abcdef0123456789abcdef".getBytes(StandardCharsets.US_ASCII);
        byte[] msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd".getBytes(StandardCharsets.US_ASCII);
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        t0 = System.nanoTime();
        for (int i = 0; i < 20000; i++) {
            mac.update(msg);
            mac.doFinal(dig, 0);
            hexEnc(dig, hex64);
        }
        long tHmac = System.nanoTime() - t0;
        String lastHmac = new String(hex64, StandardCharsets.US_ASCII);

        t0 = System.nanoTime();
        long s1 = 0;
        int lastB64e = 0;
        for (int i = 0; i < 320; i++) { lastB64e = b64e.encode(s32k, b64Out); s1 += lastB64e; }
        long tB64e = System.nanoTime() - t0;
        long cB64e = 0;
        for (int i = 0; i < lastB64e; i++) cB64e = (cB64e * 131L + (b64Out[i] & 0xff)) % 1000000007L;

        t0 = System.nanoTime();
        long s2 = 0;
        int lastB64d = 0;
        for (int i = 0; i < 320; i++) { lastB64d = b64d.decode(b64Sample, decOut); s2 += lastB64d; }
        long tB64d = System.nanoTime() - t0;
        long cB64d = 0;
        for (int i = 0; i < lastB64d; i++) cB64d = (cB64d * 131L + (decOut[i] & 0xff)) % 1000000007L;

        t0 = System.nanoTime();
        long s3 = 0;
        int lastH1 = 0, lastH2 = 0;
        for (int i = 0; i < 240; i++) { lastH1 = hexEnc(s32k, hexOut); lastH2 = hexDec(hexSample, decOut); s3 += lastH1 + lastH2; }
        long tHex = System.nanoTime() - t0;
        long cHe = 0, cHd = 0;
        for (int i = 0; i < lastH1; i++) cHe = (cHe * 131L + (hexOut[i] & 0xff)) % 1000000007L;
        for (int i = 0; i < lastH2; i++) cHd = (cHd * 131L + (decOut[i] & 0xff)) % 1000000007L;

        // 4x unrolled WyRand using Math.unsignedMultiplyHigh (C2 compiles to mul + umulh!)
        long C1 = 0xa0761d6478bd642fL, C2 = 0xe7037ed1a0b428dbL;
        long st = 123456789L | 1L, rxor = 0;
        t0 = System.nanoTime();
        for (int i = 0; i < 5000000; i += 4) {
            long s1r = st + C1, s2r = st + 2*C1, s3r = st + 3*C1, s4r = st + 4*C1;
            st = s4r;
            long a1 = s1r ^ C2, a2 = s2r ^ C2, a3 = s3r ^ C2, a4 = s4r ^ C2;
            rxor ^= (s1r * a1 ^ Math.unsignedMultiplyHigh(s1r, a1))
                  ^ (s2r * a2 ^ Math.unsignedMultiplyHigh(s2r, a2))
                  ^ (s3r * a3 ^ Math.unsignedMultiplyHigh(s3r, a3))
                  ^ (s4r * a4 ^ Math.unsignedMultiplyHigh(s4r, a4));
        }
        long tRand = System.nanoTime() - t0;

        t0 = System.nanoTime();
        long prev = t0, ok = 0;
        for (int i = 0; i < 2000000; i++) {
            long cur = System.nanoTime();
            if (cur >= prev) ok++;
            prev = cur;
        }
        long tTime = System.nanoTime() - t0;

        byte[] pa = "/usr/local/share/".getBytes(StandardCharsets.US_ASCII);
        byte[] pb = "luma/compiler/main.lm".getBytes(StandardCharsets.US_ASCII);
        byte[] pbuf = new byte[128];
        t0 = System.nanoTime();
        long psum = 0;
        for (int i = 0; i < 200000; i++) psum += pathStep(pa, pb, pbuf);
        long tPath = System.nanoTime() - t0;

        if (print) {
            System.out.println("sha256 " + tSha + " " + lastSha);
            System.out.println("md5 " + tMd5 + " " + lastMd5);
            System.out.println("hmac " + tHmac + " " + lastHmac);
            System.out.println("b64_enc " + tB64e + " " + s1 + " " + cB64e);
            System.out.println("b64_dec " + tB64d + " " + s2 + " " + cB64d);
            System.out.println("hex_ed " + tHex + " " + s3 + " " + cHe + ":" + cHd);
            System.out.println("rand " + tRand + " " + Long.toUnsignedString(rxor));
            System.out.println("time " + tTime + " " + ok);
            System.out.println("path " + tPath + " " + psum);
        }
    }
    public static void main(String[] args) throws Exception {
        for (int w = 0; w < 3; w++) runOnce(false); // full C2 JIT warmup
        runOnce(true);
    }
}
"""

# =============================================================================
# 9. NIM (nim c -d:release -d:danger --opt:speed --passC:-mcpu=native --passC:-flto + CommonCrypto + WyRand + cntvct)
# =============================================================================
NIM_SRC = r'''
{.emit: """
#include <CommonCrypto/CommonDigest.h>
#include <CommonCrypto/CommonHMAC.h>
#include <arm_neon.h>
static uint64_t nim_freq = 0;
static inline int64_t nim_now_ns(void) {
    uint64_t t;
    asm volatile("mrs %0, cntvct_el0" : "=r"(t));
    if (__builtin_expect(nim_freq == 1000000000ULL, 1)) return (int64_t)t;
    if (nim_freq == 24000000ULL) return (int64_t)(((__uint128_t)t * 125ULL) / 3ULL);
    return (int64_t)(((__uint128_t)t * 1000000000ULL) / nim_freq);
}
static inline void nim_init_freq(void) { asm volatile("mrs %0, cntfrq_el0" : "=r"(nim_freq)); }
static inline uint64_t nim_wyrand_loop(void) {
    uint64_t st = 123456789ULL | 1ULL, rxor = 0;
    const uint64_t C1 = 0xa0761d6478bd642fULL, C2 = 0xe7037ed1a0b428dbULL;
    for (int i = 0; i < 5000000; i += 4) {
        uint64_t s1 = st + C1, s2 = st + 2*C1, s3 = st + 3*C1, s4 = st + 4*C1; st = s4;
        __uint128_t t1 = (__uint128_t)s1 * (s1 ^ C2), t2 = (__uint128_t)s2 * (s2 ^ C2);
        __uint128_t t3 = (__uint128_t)s3 * (s3 ^ C2), t4 = (__uint128_t)s4 * (s4 ^ C2);
        rxor ^= ((uint64_t)t1 ^ (uint64_t)(t1 >> 64)) ^ ((uint64_t)t2 ^ (uint64_t)(t2 >> 64))
              ^ ((uint64_t)t3 ^ (uint64_t)(t3 >> 64)) ^ ((uint64_t)t4 ^ (uint64_t)(t4 >> 64));
    }
    return rxor;
}
""".}

import std/[strutils]

proc nimInitFreq() {.importc: "nim_init_freq", nodecl.}
proc nowNs(): int64 {.importc: "nim_now_ns", nodecl.}
proc ccSha256(data: pointer, len: uint32, md: pointer): pointer {.importc: "CC_SHA256", header: "<CommonCrypto/CommonDigest.h>".}
proc ccMd5(data: pointer, len: uint32, md: pointer): pointer {.importc: "CC_MD5", header: "<CommonCrypto/CommonDigest.h>".}
proc ccHmac(alg: uint32, key: pointer, klen: csize_t, data: pointer, dlen: csize_t, macOut: pointer) {.importc: "CCHmac", header: "<CommonCrypto/CommonHMAC.h>".}
proc nimWyrandLoop(): uint64 {.importc: "nim_wyrand_loop", nodecl.}

const H = "0123456789abcdef"
const B64T = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
var B64D: array[256, uint8]
var HEXD: array[256, uint8]

proc hexEncBuf(src: ptr UncheckedArray[uint8], n: int, dst: ptr UncheckedArray[uint8]): int {.noinline.} =
  for i in 0..<n:
    let b = src[i]
    dst[i*2] = uint8(H[int(b shr 4)])
    dst[i*2+1] = uint8(H[int(b and 15)])
  n * 2

proc hexDecBuf(src: ptr UncheckedArray[uint8], n: int, dst: ptr UncheckedArray[uint8]): int {.noinline.} =
  let m = n shr 1
  for i in 0..<m: dst[i] = (HEXD[int(src[i*2])] shl 4) or HEXD[int(src[i*2+1])]
  m

proc b64EncBuf(src: ptr UncheckedArray[uint8], n: int, dst: ptr UncheckedArray[uint8]): int {.noinline.} =
  var i = 0; var j = 0
  while i + 3 <= n:
    let v = (uint32(src[i]) shl 16) or (uint32(src[i+1]) shl 8) or uint32(src[i+2])
    dst[j] = uint8(B64T[int((v shr 18) and 63)])
    dst[j+1] = uint8(B64T[int((v shr 12) and 63)])
    dst[j+2] = uint8(B64T[int((v shr 6) and 63)])
    dst[j+3] = uint8(B64T[int(v and 63)])
    i += 3; j += 4
  if i < n:
    var v = uint32(src[i]) shl 16
    if i + 1 < n: v = v or (uint32(src[i+1]) shl 8)
    dst[j] = uint8(B64T[int((v shr 18) and 63)])
    dst[j+1] = uint8(B64T[int((v shr 12) and 63)])
    dst[j+2] = if i + 1 < n: uint8(B64T[int((v shr 6) and 63)]) else: uint8('=')
    dst[j+3] = uint8('=')
    j += 4
  j

proc b64DecBuf(src: ptr UncheckedArray[uint8], n: int, dst: ptr UncheckedArray[uint8]): int {.noinline.} =
  var i = 0; var j = 0
  while i + 4 <= n:
    let a = B64D[int(src[i])]; let b = B64D[int(src[i+1])]
    dst[j] = (a shl 2) or (b shr 4); inc j
    if src[i+2] != uint8('='):
      let c = B64D[int(src[i+2])]
      dst[j] = (b shl 4) or (c shr 2); inc j
      if src[i+3] != uint8('='): dst[j] = (c shl 6) or B64D[int(src[i+3])]; inc j
    i += 4
  j

proc pathStep(a, b: string, buf: var array[128, uint8]): int {.noinline.} =
  var pa = cast[ptr UncheckedArray[uint8]](unsafeAddr a[0])
  var pb = cast[ptr UncheckedArray[uint8]](unsafeAddr b[0])
  var la = a.len
  var lb = b.len
  {.emit: "asm volatile(\"\" : \"+r\"(`pa`), \"+r\"(`pb`), \"+r\"(`la`), \"+r\"(`lb`) : : \"memory\");".}
  while la > 1 and pa[la - 1] == uint8('/'): dec la
  copyMem(addr buf[0], pa, la)
  buf[la] = uint8('/')
  copyMem(addr buf[la + 1], pb, lb)
  let lp = la + 1 + lb
  var sl = lp
  while sl > 0 and buf[sl - 1] != uint8('/'): dec sl
  let lbase = lp - sl
  let ldir = sl - 1
  var dot = lp
  while dot > sl and buf[dot - 1] != uint8('.'): dec dot
  let lext = if dot > sl + 1: lp - dot + 1 else: 0
  {.emit: "asm volatile(\"\" : : \"r\"(`buf`) : \"memory\");".}
  lp + lbase + ldir + lext

proc main() =
  nimInitFreq()
  for i in 0..<256: B64D[i] = 255; HEXD[i] = 255
  for i in 0..<64: B64D[int(B64T[i])] = uint8(i)
  for i in 0..<10: HEXD[48 + i] = uint8(i)
  for i in 0..<6: HEXD[97 + i] = uint8(10 + i); HEXD[65 + i] = uint8(10 + i)

  var buf32k: array[32768, uint8]
  for i in 0..<32768: buf32k[i] = uint8((i * 31 + 17) and 255)
  let s32kStr = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-".repeat(512)
  let s32k = cast[ptr UncheckedArray[uint8]](unsafeAddr s32kStr[0])
  var b64Sample, b64Out: array[49152, uint8]
  var hexSample, hexOut, decOut: array[65536, uint8]
  let b64Len = b64EncBuf(s32k, 32768, cast[ptr UncheckedArray[uint8]](addr b64Sample[0]))
  let hexLen = hexEncBuf(s32k, 32768, cast[ptr UncheckedArray[uint8]](addr hexSample[0]))
  var dig: array[32, uint8]
  var hex64 = newString(64)

  var t0 = nowNs()
  for i in 0..<320:
    buf32k[0] = uint8(i and 255)
    discard ccSha256(addr buf32k[0], 32768'u32, addr dig[0])
    discard hexEncBuf(cast[ptr UncheckedArray[uint8]](addr dig[0]), 32, cast[ptr UncheckedArray[uint8]](addr hex64[0]))
  echo "sha256 ", nowNs() - t0, " ", hex64

  var hex32 = newString(32)
  t0 = nowNs()
  for i in 0..<320:
    buf32k[0] = uint8(i and 255)
    discard ccMd5(addr buf32k[0], 32768'u32, addr dig[0])
    discard hexEncBuf(cast[ptr UncheckedArray[uint8]](addr dig[0]), 16, cast[ptr UncheckedArray[uint8]](addr hex32[0]))
  echo "md5 ", nowNs() - t0, " ", hex32

  let key = "0123456789abcdef0123456789abcdef"
  let msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
  t0 = nowNs()
  for i in 0..<20000:
    ccHmac(2'u32, unsafeAddr key[0], csize_t(key.len), unsafeAddr msg[0], csize_t(msg.len), addr dig[0])
    discard hexEncBuf(cast[ptr UncheckedArray[uint8]](addr dig[0]), 32, cast[ptr UncheckedArray[uint8]](addr hex64[0]))
  echo "hmac ", nowNs() - t0, " ", hex64

  proc byteChk(buf: openArray[uint8], n: int): uint64 =
    var h = 0'u64
    for k in 0..<n: h = (h * 131'u64 + uint64(buf[k])) mod 1000000007'u64
    result = h

  t0 = nowNs(); var s1 = 0; var lastN1 = 0
  for i in 0..<320: lastN1 = b64EncBuf(s32k, 32768, cast[ptr UncheckedArray[uint8]](addr b64Out[0])); s1 += lastN1
  let dtB64e = nowNs() - t0
  echo "b64_enc ", dtB64e, " ", s1, " ", byteChk(b64Out, lastN1)

  t0 = nowNs(); var s2 = 0; var lastN2 = 0
  for i in 0..<320: lastN2 = b64DecBuf(cast[ptr UncheckedArray[uint8]](addr b64Sample[0]), b64Len, cast[ptr UncheckedArray[uint8]](addr decOut[0])); s2 += lastN2
  let dtB64d = nowNs() - t0
  echo "b64_dec ", dtB64d, " ", s2, " ", byteChk(decOut, lastN2)

  t0 = nowNs(); var s3 = 0; var lastH1 = 0; var lastH2 = 0
  for i in 0..<240:
    lastH1 = hexEncBuf(s32k, 32768, cast[ptr UncheckedArray[uint8]](addr hexOut[0]))
    lastH2 = hexDecBuf(cast[ptr UncheckedArray[uint8]](addr hexSample[0]), hexLen, cast[ptr UncheckedArray[uint8]](addr decOut[0]))
    s3 += lastH1 + lastH2
  let dtHex = nowNs() - t0
  echo "hex_ed ", dtHex, " ", s3, " ", byteChk(hexOut, lastH1), ":", byteChk(decOut, lastH2)

  t0 = nowNs()
  let rxor = nimWyrandLoop()
  echo "rand ", nowNs() - t0, " ", rxor

  t0 = nowNs(); var prev = t0; var ok = 0
  for i in 0..<2000000:
    let cur = nowNs()
    if cur >= prev: inc ok
    prev = cur
  echo "time ", nowNs() - t0, " ", ok

  var pbuf: array[128, uint8]
  let pa = "/usr/local/share/"; let pb = "luma/compiler/main.lm"
  t0 = nowNs(); var psum = 0
  for i in 0..<200000: psum += pathStep(pa, pb, pbuf)
  echo "path ", nowNs() - t0, " ", psum

main()
'''

# =============================================================================
# 10. OCAML (ocamlopt -O3 + monotonic clock stub)
# =============================================================================
OCAML_SRC = r"""
external now_ns : unit -> int64 = "luma_ocaml_monotonic_ns"
let k = [|
  0x428a2f98l;0x71374491l;0xb5c0fbcfl;0xe9b5dba5l;0x3956c25bl;0x59f111f1l;0x923f82a4l;0xab1c5ed5l;
  0xd807aa98l;0x12835b01l;0x243185bel;0x550c7dc3l;0x72be5d74l;0x80deb1fel;0x9bdc06a7l;0xc19bf174l;
  0xe49b69c1l;0xefbe4786l;0x0fc19dc6l;0x240ca1ccl;0x2de92c6fl;0x4a7484aal;0x5cb0a9dcl;0x76f988dal;
  0x983e5152l;0xa831c66dl;0xb00327c8l;0xbf597fc7l;0xc6e00bf3l;0xd5a79147l;0x06ca6351l;0x14292967l;
  0x27b70a85l;0x2e1b2138l;0x4d2c6dfcl;0x53380d13l;0x650a7354l;0x766a0abbl;0x81c2c92el;0x92722c85l;
  0xa2bfe8a1l;0xa81a664bl;0xc24b8b70l;0xc76c51a3l;0xd192e819l;0xd6990624l;0xf40e3585l;0x106aa070l;
  0x19a4c116l;0x1e376c08l;0x2748774cl;0x34b0bcb5l;0x391c0cb3l;0x4ed8aa4al;0x5b9cca4fl;0x682e6ff3l;
  0x748f82eel;0x78a5636fl;0x84c87814l;0x8cc70208l;0x90befffal;0xa4506cebl;0xbef9a3f7l;0xc67178f2l
|]
let[@inline] rotr x n = Int32.logor (Int32.shift_right_logical x n) (Int32.shift_left x (32 - n))
let w = Array.make 64 0l
let sha_block st b off =
  for i = 0 to 15 do
    let p = off + i*4 in
    w.(i) <- Int32.logor (Int32.shift_left (Int32.of_int (Char.code (Bytes.unsafe_get b p))) 24)
      (Int32.logor (Int32.shift_left (Int32.of_int (Char.code (Bytes.unsafe_get b (p+1)))) 16)
        (Int32.logor (Int32.shift_left (Int32.of_int (Char.code (Bytes.unsafe_get b (p+2)))) 8)
          (Int32.of_int (Char.code (Bytes.unsafe_get b (p+3))))))
  done;
  for i = 16 to 63 do
    let x = w.(i-15) and y = w.(i-2) in
    let s0 = Int32.logxor (rotr x 7) (Int32.logxor (rotr x 18) (Int32.shift_right_logical x 3)) in
    let s1 = Int32.logxor (rotr y 17) (Int32.logxor (rotr y 19) (Int32.shift_right_logical y 10)) in
    w.(i) <- Int32.add (Int32.add w.(i-16) s0) (Int32.add w.(i-7) s1)
  done;
  let a = ref st.(0) and b = ref st.(1) and c = ref st.(2) and d = ref st.(3)
  and e = ref st.(4) and f = ref st.(5) and g = ref st.(6) and h = ref st.(7) in
  for i = 0 to 63 do
    let s1 = Int32.logxor (rotr !e 6) (Int32.logxor (rotr !e 11) (rotr !e 25)) in
    let ch = Int32.logxor (Int32.logand !e !f) (Int32.logand (Int32.lognot !e) !g) in
    let t1 = Int32.add !h (Int32.add s1 (Int32.add ch (Int32.add k.(i) w.(i)))) in
    let s0 = Int32.logxor (rotr !a 2) (Int32.logxor (rotr !a 13) (rotr !a 22)) in
    let maj = Int32.logxor (Int32.logand !a !b) (Int32.logxor (Int32.logand !a !c) (Int32.logand !b !c)) in
    let t2 = Int32.add s0 maj in
    h := !g; g := !f; f := !e; e := Int32.add !d t1; d := !c; c := !b; b := !a; a := Int32.add t1 t2
  done;
  st.(0)<-Int32.add st.(0) !a; st.(1)<-Int32.add st.(1) !b; st.(2)<-Int32.add st.(2) !c; st.(3)<-Int32.add st.(3) !d;
  st.(4)<-Int32.add st.(4) !e; st.(5)<-Int32.add st.(5) !f; st.(6)<-Int32.add st.(6) !g; st.(7)<-Int32.add st.(7) !h

let sha256_raw b =
  let st = [|0x6a09e667l;0xbb67ae85l;0x3c6ef372l;0xa54ff53al;0x510e527fl;0x9b05688cl;0x1f83d9abl;0x5be0cd19l|] in
  let n = Bytes.length b in
  let off = ref 0 in
  while !off + 64 <= n do sha_block st b !off; off := !off + 64 done;
  let rem = n - !off in
  let blen = if rem < 56 then 64 else 128 in
  let pad = Bytes.make blen '\000' in
  Bytes.blit b !off pad 0 rem;
  Bytes.set pad rem '\x80';
  let bits = Int64.mul (Int64.of_int n) 8L in
  for i = 0 to 7 do Bytes.set pad (blen - 1 - i) (Char.chr (Int64.to_int (Int64.logand (Int64.shift_right_logical bits (i*8)) 255L))) done;
  sha_block st pad 0;
  if blen = 128 then sha_block st pad 64;
  let out = Bytes.create 32 in
  for i = 0 to 7 do
    let v = st.(i) in
    Bytes.set out (i*4) (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 24) 255l)));
    Bytes.set out (i*4+1) (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 16) 255l)));
    Bytes.set out (i*4+2) (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v 8) 255l)));
    Bytes.set out (i*4+3) (Char.chr (Int32.to_int (Int32.logand v 255l)))
  done;
  out

let hex_tbl = "0123456789abcdef"
let hex_enc b =
  let n = Bytes.length b in
  let out = Bytes.create (n * 2) in
  for i = 0 to n - 1 do
    let c = Char.code (Bytes.unsafe_get b i) in
    Bytes.unsafe_set out (i*2) (String.unsafe_get hex_tbl (c lsr 4));
    Bytes.unsafe_set out (i*2+1) (String.unsafe_get hex_tbl (c land 15))
  done;
  Bytes.unsafe_to_string out

let b64_tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
let b64d = Array.make 256 255
let hexd = Array.make 256 255
let () =
  for i = 0 to 63 do b64d.(Char.code b64_tbl.[i]) <- i done;
  for i = 0 to 9 do hexd.(Char.code '0' + i) <- i done;
  for i = 0 to 5 do hexd.(Char.code 'a' + i) <- 10 + i; hexd.(Char.code 'A' + i) <- 10 + i done

let b64_enc s =
  let n = Bytes.length s in
  let out = Bytes.create (((n + 2) / 3) * 4) in
  let i = ref 0 and j = ref 0 in
  while !i + 3 <= n do
    let v = (Char.code (Bytes.unsafe_get s !i) lsl 16) lor (Char.code (Bytes.unsafe_get s (!i+1)) lsl 8) lor Char.code (Bytes.unsafe_get s (!i+2)) in
    Bytes.unsafe_set out !j b64_tbl.[(v lsr 18) land 63];
    Bytes.unsafe_set out (!j+1) b64_tbl.[(v lsr 12) land 63];
    Bytes.unsafe_set out (!j+2) b64_tbl.[(v lsr 6) land 63];
    Bytes.unsafe_set out (!j+3) b64_tbl.[v land 63];
    i := !i + 3; j := !j + 4
  done;
  if !i < n then begin
    let v = (Char.code (Bytes.unsafe_get s !i) lsl 16) lor (if !i+1 < n then Char.code (Bytes.unsafe_get s (!i+1)) lsl 8 else 0) in
    Bytes.unsafe_set out !j b64_tbl.[(v lsr 18) land 63];
    Bytes.unsafe_set out (!j+1) b64_tbl.[(v lsr 12) land 63];
    Bytes.unsafe_set out (!j+2) (if !i+1 < n then b64_tbl.[(v lsr 6) land 63] else '=');
    Bytes.unsafe_set out (!j+3) '='
  end;
  Bytes.unsafe_to_string out

let b64_dec s =
  let n = String.length s in
  let pad = if n > 0 && s.[n-1] = '=' then (if n > 1 && s.[n-2] = '=' then 2 else 1) else 0 in
  let out = Bytes.create ((n / 4) * 3 - pad) in
  let i = ref 0 and j = ref 0 in
  while !i + 4 <= n do
    let a = b64d.(Char.code (String.unsafe_get s !i))
    and b = b64d.(Char.code (String.unsafe_get s (!i+1))) in
    Bytes.unsafe_set out !j (Char.chr (((a lsl 2) lor (b lsr 4)) land 255)); incr j;
    if String.unsafe_get s (!i+2) <> '=' then begin
      let c = b64d.(Char.code (String.unsafe_get s (!i+2))) in
      Bytes.unsafe_set out !j (Char.chr (((b lsl 4) lor (c lsr 2)) land 255)); incr j;
      if String.unsafe_get s (!i+3) <> '=' then begin
        let d = b64d.(Char.code (String.unsafe_get s (!i+3))) in
        Bytes.unsafe_set out !j (Char.chr (((c lsl 6) lor d) land 255)); incr j
      end
    end;
    i := !i + 4
  done;
  out

let hex_dec s =
  let m = String.length s / 2 in
  let out = Bytes.create m in
  for i = 0 to m - 1 do
    Bytes.unsafe_set out i (Char.chr ((hexd.(Char.code (String.unsafe_get s (i*2))) lsl 4) lor hexd.(Char.code (String.unsafe_get s (i*2+1)))))
  done;
  out

let hmac_sha256 key msg =
  let kpad = Bytes.make 64 '\000' in
  Bytes.blit_string key 0 kpad 0 (String.length key);
  let inner = Bytes.create (64 + String.length msg) in
  for i = 0 to 63 do Bytes.unsafe_set inner i (Char.chr (Char.code (Bytes.unsafe_get kpad i) lxor 0x36)) done;
  Bytes.blit_string msg 0 inner 64 (String.length msg);
  let ih = sha256_raw inner in
  let outer = Bytes.create 96 in
  for i = 0 to 63 do Bytes.unsafe_set outer i (Char.chr (Char.code (Bytes.unsafe_get kpad i) lxor 0x5c)) done;
  Bytes.blit ih 0 outer 64 32;
  hex_enc (sha256_raw outer)

let () =
  let buf32k = Bytes.init 32768 (fun i -> Char.chr ((i * 31 + 17) land 255)) in
  let blk = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-" in
  let s32k = Bytes.create 32768 in
  for i = 0 to 511 do Bytes.blit_string blk 0 s32k (i*64) 64 done;
  let b64s = b64_enc s32k and hexs = hex_enc s32k in

  let t0 = now_ns () in
  let last = ref "" in
  for i = 0 to 319 do Bytes.set buf32k 0 (Char.chr (i land 255)); last := hex_enc (sha256_raw buf32k) done;
  Printf.printf "sha256 %Ld %s\n" (Int64.sub (now_ns ()) t0) !last;

  let t0 = now_ns () in
  for i = 0 to 319 do Bytes.set buf32k 0 (Char.chr (i land 255)); last := Digest.to_hex (Digest.bytes buf32k) done;
  Printf.printf "md5 %Ld %s\n" (Int64.sub (now_ns ()) t0) !last;

  let key = "0123456789abcdef0123456789abcdef" in
  let msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd" in
  let t0 = now_ns () in
  for _ = 1 to 20000 do last := hmac_sha256 key msg done;
  Printf.printf "hmac %Ld %s\n" (Int64.sub (now_ns ()) t0) !last;

  let byte_chk_str s =
    let h = ref 0 in
    for i = 0 to String.length s - 1 do
      h := (!h * 131 + Char.code (String.unsafe_get s i)) mod 1000000007
    done;
    !h in
  let byte_chk_bytes b =
    let h = ref 0 in
    for i = 0 to Bytes.length b - 1 do
      h := (!h * 131 + Char.code (Bytes.unsafe_get b i)) mod 1000000007
    done;
    !h in

  let t0 = now_ns () and s1 = ref 0 and last_b64e = ref "" in
  for _ = 1 to 320 do let r = b64_enc s32k in last_b64e := r; s1 := !s1 + String.length r done;
  let dt1 = Int64.sub (now_ns ()) t0 in
  Printf.printf "b64_enc %Ld %d %d\n" dt1 !s1 (byte_chk_str !last_b64e);

  let t0 = now_ns () and s2 = ref 0 and last_b64d = ref Bytes.empty in
  for _ = 1 to 320 do let r = b64_dec b64s in last_b64d := r; s2 := !s2 + Bytes.length r done;
  let dt2 = Int64.sub (now_ns ()) t0 in
  Printf.printf "b64_dec %Ld %d %d\n" dt2 !s2 (byte_chk_bytes !last_b64d);

  let t0 = now_ns () and s3 = ref 0 and last_he = ref "" and last_hd = ref Bytes.empty in
  for _ = 1 to 240 do
    let he = hex_enc s32k and hd = hex_dec hexs in
    last_he := he; last_hd := hd;
    s3 := !s3 + String.length he + Bytes.length hd
  done;
  let dt3 = Int64.sub (now_ns ()) t0 in
  Printf.printf "hex_ed %Ld %d %d:%d\n" dt3 !s3 (byte_chk_str !last_he) (byte_chk_bytes !last_hd);

  let rng = Random.State.make [|123456789|] in
  let t0 = now_ns () and rxor = ref 0L in
  for _ = 1 to 5000000 do rxor := Int64.logxor !rxor (Random.State.bits64 rng) done;
  Printf.printf "rand %Ld %Lu\n" (Int64.sub (now_ns ()) t0) !rxor;

  let t0 = now_ns () in
  let prev = ref t0 and ok = ref 0 in
  for _ = 1 to 2000000 do let c = now_ns () in if c >= !prev then incr ok; prev := c done;
  Printf.printf "time %Ld %d\n" (Int64.sub (now_ns ()) t0) !ok;

  let t0 = now_ns () and psum = ref 0 in
  for _ = 1 to 200000 do
    let p = Filename.concat "/usr/local/share" "luma/compiler/main.lm" in
    let b = Filename.basename p and d = Filename.dirname p and e = Filename.extension p in
    psum := !psum + String.length p + String.length b + String.length d + String.length e
  done;
  Printf.printf "path %Ld %d\n" (Int64.sub (now_ns ()) t0) !psum
"""

# =============================================================================
# 11. BLOOD (blood build --opt 3 --lto full)
# =============================================================================
BLOOD_SRC = r"""namespace bench_stdlib

priv fn rotr32(x: u32, n: u32) -> u32 { (x >> n) | (x << (32u32 - n)) }

priv fn sha256_block(mut st: Vec<u32>, data: Vec<u8>, off: u64, k: Vec<u32>, mut w: Vec<u32>) {
    let i: u64 = 0u64
    while i < 16u64 {
        let p: u64 = off + i * 4u64
        w[i] = ((data[p].to_u32()) << 24u32) | ((data[p+1u64].to_u32()) << 16u32) | ((data[p+2u64].to_u32()) << 8u32) | (data[p+3u64].to_u32())
        i = i + 1u64
    }
    while i < 64u64 {
        let x: u32 = w[i - 15u64]
        let y: u32 = w[i - 2u64]
        let s0: u32 = rotr32(x, 7u32) ^ rotr32(x, 18u32) ^ (x >> 3u32)
        let s1: u32 = rotr32(y, 17u32) ^ rotr32(y, 19u32) ^ (y >> 10u32)
        w[i] = w[i - 16u64].wrapping_add(s0).wrapping_add(w[i - 7u64]).wrapping_add(s1)
        i = i + 1u64
    }
    let a: u32 = st[0u64]; let b: u32 = st[1u64]; let c: u32 = st[2u64]; let d: u32 = st[3u64]
    let e: u32 = st[4u64]; let f: u32 = st[5u64]; let g: u32 = st[6u64]; let h: u32 = st[7u64]
    let r: u64 = 0u64
    while r < 64u64 {
        let s1: u32 = rotr32(e, 6u32) ^ rotr32(e, 11u32) ^ rotr32(e, 25u32)
        let ch: u32 = (e & f) ^ ((e ^ 0xffffffffu32) & g)
        let t1: u32 = h.wrapping_add(s1).wrapping_add(ch).wrapping_add(k[r]).wrapping_add(w[r])
        let s0: u32 = rotr32(a, 2u32) ^ rotr32(a, 13u32) ^ rotr32(a, 22u32)
        let maj: u32 = (a & b) ^ (a & c) ^ (b & c)
        let t2: u32 = s0.wrapping_add(maj)
        h = g; g = f; f = e; e = d.wrapping_add(t1); d = c; c = b; b = a; a = t1.wrapping_add(t2)
        r = r + 1u64
    }
    st[0u64] = st[0u64].wrapping_add(a); st[1u64] = st[1u64].wrapping_add(b)
    st[2u64] = st[2u64].wrapping_add(c); st[3u64] = st[3u64].wrapping_add(d)
    st[4u64] = st[4u64].wrapping_add(e); st[5u64] = st[5u64].wrapping_add(f)
    st[6u64] = st[6u64].wrapping_add(g); st[7u64] = st[7u64].wrapping_add(h)
}

priv fn sha256_raw(data: Vec<u8>, k: Vec<u32>, mut w: Vec<u32>, mut pad: Vec<u8>) -> Vec<u8> {
    let st: Vec<u32> = Vec.filled<u32>(8u64, 0u32)
    st[0u64]=0x6a09e667u32; st[1u64]=0xbb67ae85u32; st[2u64]=0x3c6ef372u32; st[3u64]=0xa54ff53au32
    st[4u64]=0x510e527fu32; st[5u64]=0x9b05688cu32; st[6u64]=0x1f83d9abu32; st[7u64]=0x5be0cd19u32
    let n: u64 = data.len()
    let off: u64 = 0u64
    while off + 64u64 <= n {
        sha256_block(mut st, data, off, k, mut w)
        off = off + 64u64
    }
    let rem: u64 = n - off
    let blen: u64 = if rem < 56u64 { 64u64 } else { 128u64 }
    let z: u64 = 0u64
    while z < blen { pad[z] = 0u8; z = z + 1u64 }
    let j: u64 = 0u64
    while j < rem { pad[j] = data[off + j]; j = j + 1u64 }
    pad[rem] = 128u8
    let bits: u64 = n * 8u64
    let b: u64 = 0u64
    while b < 8u64 { pad[blen - 1u64 - b] = ((bits >> (b * 8u64)) & 255u64).to_u8(); b = b + 1u64 }
    sha256_block(mut st, pad, 0u64, k, mut w)
    if blen == 128u64 { sha256_block(mut st, pad, 64u64, k, mut w) }
    let out: Vec<u8> = Vec.filled<u8>(32u64, 0u8)
    let q: u64 = 0u64
    while q < 8u64 {
        let v: u32 = st[q]
        out[q*4u64] = ((v >> 24u32) & 255u32).to_u8()
        out[q*4u64+1u64] = ((v >> 16u32) & 255u32).to_u8()
        out[q*4u64+2u64] = ((v >> 8u32) & 255u32).to_u8()
        out[q*4u64+3u64] = (v & 255u32).to_u8()
        q = q + 1u64
    }
    out
}

priv fn emit_s(s: str) needs { std.sys.Stdio } fails { std.sys.IoError } {
    std.sys.Stdio.write_out(std.bytes.of_str(s))?
}

priv fn emit_i64(v: i64) needs { std.sys.Stdio } fails { std.sys.IoError } {
    emit_s("${v}")?
}


priv fn md5_rotl(x: u32, n: u32) -> u32 { (x << n) | (x >> (32u32 - n)) }

priv fn md5_raw(data: Vec<u8>, mk: Vec<u32>, ms: Vec<u32>, mut pad: Vec<u8>) -> Vec<u8> {
    let n: u64 = data.len()
    let a0: u32 = 0x67452301u32
    let b0: u32 = 0xefcdab89u32
    let c0: u32 = 0x98badcfeu32
    let d0: u32 = 0x10325476u32
    let m: Vec<u32> = Vec.filled<u32>(16u64, 0u32)
    let full: u64 = n & 0xffffffffffffffc0u64
    let off: u64 = 0u64
    while off < full {
        let j: u64 = 0u64
        while j < 16u64 {
            let pp: u64 = off + j * 4u64
            m[j] = data[pp].to_u32() | (data[pp+1u64].to_u32() << 8u32) | (data[pp+2u64].to_u32() << 16u32) | (data[pp+3u64].to_u32() << 24u32)
            j = j + 1u64
        }
        let a: u32 = a0; let b: u32 = b0; let c: u32 = c0; let d: u32 = d0
        let r: u64 = 0u64
        while r < 64u64 {
            let f: u32 = 0u32
            let g: u64 = 0u64
            if r < 16u64 { f = (b & c) | ((b ^ 0xffffffffu32) & d); g = r }
            else if r < 32u64 { f = (d & b) | ((d ^ 0xffffffffu32) & c); g = (5u64 * r + 1u64) & 15u64 }
            else if r < 48u64 { f = b ^ c ^ d; g = (3u64 * r + 5u64) & 15u64 }
            else { f = c ^ (b | (d ^ 0xffffffffu32)); g = (7u64 * r) & 15u64 }
            let tmp: u32 = d
            d = c; c = b
            b = b.wrapping_add(md5_rotl(a.wrapping_add(f).wrapping_add(mk[r]).wrapping_add(m[g]), ms[r]))
            a = tmp
            r = r + 1u64
        }
        a0 = a0.wrapping_add(a); b0 = b0.wrapping_add(b); c0 = c0.wrapping_add(c); d0 = d0.wrapping_add(d)
        off = off + 64u64
    }
    let rem: u64 = n - full
    let zi: u64 = 0u64
    while zi < 128u64 { pad[zi] = 0u8; zi = zi + 1u64 }
    zi = 0u64
    while zi < rem { pad[zi] = data[full + zi]; zi = zi + 1u64 }
    pad[rem] = 0x80u8
    let pblks: u64 = if rem < 56u64 { 1u64 } else { 2u64 }
    let loff: u64 = pblks * 64u64 - 8u64
    let blen: u64 = n * 8u64
    zi = 0u64
    while zi < 8u64 { pad[loff + zi] = ((blen >> (zi * 8u64)) & 255u64).to_u8(); zi = zi + 1u64 }
    let pb: u64 = 0u64
    while pb < pblks {
        let boff: u64 = pb * 64u64
        let j: u64 = 0u64
        while j < 16u64 {
            let pp: u64 = boff + j * 4u64
            m[j] = pad[pp].to_u32() | (pad[pp+1u64].to_u32() << 8u32) | (pad[pp+2u64].to_u32() << 16u32) | (pad[pp+3u64].to_u32() << 24u32)
            j = j + 1u64
        }
        let a: u32 = a0; let b: u32 = b0; let c: u32 = c0; let d: u32 = d0
        let r: u64 = 0u64
        while r < 64u64 {
            let f: u32 = 0u32
            let g: u64 = 0u64
            if r < 16u64 { f = (b & c) | ((b ^ 0xffffffffu32) & d); g = r }
            else if r < 32u64 { f = (d & b) | ((d ^ 0xffffffffu32) & c); g = (5u64 * r + 1u64) & 15u64 }
            else if r < 48u64 { f = b ^ c ^ d; g = (3u64 * r + 5u64) & 15u64 }
            else { f = c ^ (b | (d ^ 0xffffffffu32)); g = (7u64 * r) & 15u64 }
            let tmp: u32 = d
            d = c; c = b
            b = b.wrapping_add(md5_rotl(a.wrapping_add(f).wrapping_add(mk[r]).wrapping_add(m[g]), ms[r]))
            a = tmp
            r = r + 1u64
        }
        a0 = a0.wrapping_add(a); b0 = b0.wrapping_add(b); c0 = c0.wrapping_add(c); d0 = d0.wrapping_add(d)
        pb = pb + 1u64
    }
    let out: Vec<u8> = Vec.filled<u8>(16u64, 0u8)
    let hs: Vec<u32> = Vec.filled<u32>(4u64, 0u32)
    hs[0u64] = a0; hs[1u64] = b0; hs[2u64] = c0; hs[3u64] = d0
    let oi: u64 = 0u64
    while oi < 4u64 {
        let v: u32 = hs[oi]
        out[oi*4u64] = (v & 255u32).to_u8()
        out[oi*4u64+1u64] = ((v >> 8u32) & 255u32).to_u8()
        out[oi*4u64+2u64] = ((v >> 16u32) & 255u32).to_u8()
        out[oi*4u64+3u64] = ((v >> 24u32) & 255u32).to_u8()
        oi = oi + 1u64
    }
    out
}

pub fn main() needs { std.sys.Host } fails { std.sys.IoError } {
    let k: Vec<u32> = Vec.filled<u32>(64u64, 0u32)
    k[0u64]=0x428a2f98u32;k[1u64]=0x71374491u32;k[2u64]=0xb5c0fbcfu32;k[3u64]=0xe9b5dba5u32
    k[4u64]=0x3956c25bu32;k[5u64]=0x59f111f1u32;k[6u64]=0x923f82a4u32;k[7u64]=0xab1c5ed5u32
    k[8u64]=0xd807aa98u32;k[9u64]=0x12835b01u32;k[10u64]=0x243185beu32;k[11u64]=0x550c7dc3u32
    k[12u64]=0x72be5d74u32;k[13u64]=0x80deb1feu32;k[14u64]=0x9bdc06a7u32;k[15u64]=0xc19bf174u32
    k[16u64]=0xe49b69c1u32;k[17u64]=0xefbe4786u32;k[18u64]=0x0fc19dc6u32;k[19u64]=0x240ca1ccu32
    k[20u64]=0x2de92c6fu32;k[21u64]=0x4a7484aau32;k[22u64]=0x5cb0a9dcu32;k[23u64]=0x76f988dau32
    k[24u64]=0x983e5152u32;k[25u64]=0xa831c66du32;k[26u64]=0xb00327c8u32;k[27u64]=0xbf597fc7u32
    k[28u64]=0xc6e00bf3u32;k[29u64]=0xd5a79147u32;k[30u64]=0x06ca6351u32;k[31u64]=0x14292967u32
    k[32u64]=0x27b70a85u32;k[33u64]=0x2e1b2138u32;k[34u64]=0x4d2c6dfcu32;k[35u64]=0x53380d13u32
    k[36u64]=0x650a7354u32;k[37u64]=0x766a0abbu32;k[38u64]=0x81c2c92eu32;k[39u64]=0x92722c85u32
    k[40u64]=0xa2bfe8a1u32;k[41u64]=0xa81a664bu32;k[42u64]=0xc24b8b70u32;k[43u64]=0xc76c51a3u32
    k[44u64]=0xd192e819u32;k[45u64]=0xd6990624u32;k[46u64]=0xf40e3585u32;k[47u64]=0x106aa070u32
    k[48u64]=0x19a4c116u32;k[49u64]=0x1e376c08u32;k[50u64]=0x2748774cu32;k[51u64]=0x34b0bcb5u32
    k[52u64]=0x391c0cb3u32;k[53u64]=0x4ed8aa4au32;k[54u64]=0x5b9cca4fu32;k[55u64]=0x682e6ff3u32
    k[56u64]=0x748f82eeu32;k[57u64]=0x78a5636fu32;k[58u64]=0x84c87814u32;k[59u64]=0x8cc70208u32
    k[60u64]=0x90befffau32;k[61u64]=0xa4506cebu32;k[62u64]=0xbef9a3f7u32;k[63u64]=0xc67178f2u32

    let w: Vec<u32> = Vec.filled<u32>(64u64, 0u32)
    let pad: Vec<u8> = Vec.filled<u8>(128u64, 0u8)
    let buf32k: Vec<u8> = Vec.filled<u8>(32768u64, 0u8)
    let i: u64 = 0u64
    while i < 32768u64 { buf32k[i] = ((i * 31u64 + 17u64) & 255u64).to_u8(); i = i + 1u64 }

    let htbl: Vec<u8> = std.bytes.of_str("0123456789abcdef")
    let b64t: Vec<u8> = std.bytes.of_str("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    let b64d: Vec<u8> = Vec.filled<u8>(256u64, 255u8)
    let hexd: Vec<u8> = Vec.filled<u8>(256u64, 255u8)
    i = 0u64; while i < 64u64 { b64d[b64t[i].to_u64()] = i.to_u8(); i = i + 1u64 }
    i = 0u64; while i < 10u64 { hexd[48u64 + i] = i.to_u8(); i = i + 1u64 }
    i = 0u64; while i < 6u64 { hexd[97u64 + i] = (10u64 + i).to_u8(); hexd[65u64 + i] = (10u64 + i).to_u8(); i = i + 1u64 }

    let blk: Vec<u8> = std.bytes.of_str("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-")
    let s32k: Vec<u8> = Vec.filled<u8>(32768u64, 0u8)
    i = 0u64; while i < 32768u64 { s32k[i] = blk[i & 63u64]; i = i + 1u64 }

    // 1. SHA-256
    let t0: i64 = std.perf.now_ns().to_i64()
    let last_d: Vec<u8> = Vec.filled<u8>(32u64, 0u8)
    let it: u64 = 0u64
    while it < 320u64 {
        buf32k[0u64] = (it & 255u64).to_u8()
        last_d = sha256_raw(buf32k, k, mut w, mut pad)
        it = it + 1u64
    }
    let t_sha: i64 = std.perf.now_ns().to_i64() - t0
    let hex_d: Vec<u8> = Vec.filled<u8>(64u64, 0u8)
    i = 0u64
    while i < 32u64 {
        hex_d[i*2u64] = htbl[(last_d[i] >> 4u8).to_u64()]
        hex_d[i*2u64+1u64] = htbl[(last_d[i] & 15u8).to_u64()]
        i = i + 1u64
    }
    emit_s("sha256 ")?; emit_i64(t_sha)?; emit_s(" ")?; std.sys.Stdio.write_out(hex_d.view_of())?; emit_s("\n")?

    let mk: Vec<u32> = Vec.filled<u32>(64u64, 0u32)
    mk[0u64]=3614090360u32; mk[1u64]=3905402710u32; mk[2u64]=606105819u32; mk[3u64]=3250441966u32; mk[4u64]=4118548399u32; mk[5u64]=1200080426u32; mk[6u64]=2821735955u32; mk[7u64]=4249261313u32; mk[8u64]=1770035416u32; mk[9u64]=2336552879u32; mk[10u64]=4294925233u32; mk[11u64]=2304563134u32; mk[12u64]=1804603682u32; mk[13u64]=4254626195u32; mk[14u64]=2792965006u32; mk[15u64]=1236535329u32; mk[16u64]=4129170786u32; mk[17u64]=3225465664u32; mk[18u64]=643717713u32; mk[19u64]=3921069994u32; mk[20u64]=3593408605u32; mk[21u64]=38016083u32; mk[22u64]=3634488961u32; mk[23u64]=3889429448u32; mk[24u64]=568446438u32; mk[25u64]=3275163606u32; mk[26u64]=4107603335u32; mk[27u64]=1163531501u32; mk[28u64]=2850285829u32; mk[29u64]=4243563512u32; mk[30u64]=1735328473u32; mk[31u64]=2368359562u32; mk[32u64]=4294588738u32; mk[33u64]=2272392833u32; mk[34u64]=1839030562u32; mk[35u64]=4259657740u32; mk[36u64]=2763975236u32; mk[37u64]=1272893353u32; mk[38u64]=4139469664u32; mk[39u64]=3200236656u32; mk[40u64]=681279174u32; mk[41u64]=3936430074u32; mk[42u64]=3572445317u32; mk[43u64]=76029189u32; mk[44u64]=3654602809u32; mk[45u64]=3873151461u32; mk[46u64]=530742520u32; mk[47u64]=3299628645u32; mk[48u64]=4096336452u32; mk[49u64]=1126891415u32; mk[50u64]=2878612391u32; mk[51u64]=4237533241u32; mk[52u64]=1700485571u32; mk[53u64]=2399980690u32; mk[54u64]=4293915773u32; mk[55u64]=2240044497u32; mk[56u64]=1873313359u32; mk[57u64]=4264355552u32; mk[58u64]=2734768916u32; mk[59u64]=1309151649u32; mk[60u64]=4149444226u32; mk[61u64]=3174756917u32; mk[62u64]=718787259u32; mk[63u64]=3951481745u32
    let ms: Vec<u32> = Vec.filled<u32>(64u64, 0u32)
    ms[0u64]=7u32; ms[1u64]=12u32; ms[2u64]=17u32; ms[3u64]=22u32; ms[4u64]=7u32; ms[5u64]=12u32; ms[6u64]=17u32; ms[7u64]=22u32; ms[8u64]=7u32; ms[9u64]=12u32; ms[10u64]=17u32; ms[11u64]=22u32; ms[12u64]=7u32; ms[13u64]=12u32; ms[14u64]=17u32; ms[15u64]=22u32; ms[16u64]=5u32; ms[17u64]=9u32; ms[18u64]=14u32; ms[19u64]=20u32; ms[20u64]=5u32; ms[21u64]=9u32; ms[22u64]=14u32; ms[23u64]=20u32; ms[24u64]=5u32; ms[25u64]=9u32; ms[26u64]=14u32; ms[27u64]=20u32; ms[28u64]=5u32; ms[29u64]=9u32; ms[30u64]=14u32; ms[31u64]=20u32; ms[32u64]=4u32; ms[33u64]=11u32; ms[34u64]=16u32; ms[35u64]=23u32; ms[36u64]=4u32; ms[37u64]=11u32; ms[38u64]=16u32; ms[39u64]=23u32; ms[40u64]=4u32; ms[41u64]=11u32; ms[42u64]=16u32; ms[43u64]=23u32; ms[44u64]=4u32; ms[45u64]=11u32; ms[46u64]=16u32; ms[47u64]=23u32; ms[48u64]=6u32; ms[49u64]=10u32; ms[50u64]=15u32; ms[51u64]=21u32; ms[52u64]=6u32; ms[53u64]=10u32; ms[54u64]=15u32; ms[55u64]=21u32; ms[56u64]=6u32; ms[57u64]=10u32; ms[58u64]=15u32; ms[59u64]=21u32; ms[60u64]=6u32; ms[61u64]=10u32; ms[62u64]=15u32; ms[63u64]=21u32
    t0 = std.perf.now_ns().to_i64()
    let last_m: Vec<u8> = Vec.filled<u8>(16u64, 0u8)
    it = 0u64
    while it < 320u64 {
        buf32k[0u64] = (it & 255u64).to_u8()
        last_m = md5_raw(buf32k, mk, ms, mut pad)
        it = it + 1u64
    }
    let t_md5: i64 = std.perf.now_ns().to_i64() - t0
    let hex_m: Vec<u8> = Vec.filled<u8>(32u64, 0u8)
    i = 0u64
    while i < 16u64 {
        hex_m[i*2u64] = htbl[(last_m[i] >> 4u8).to_u64()]
        hex_m[i*2u64+1u64] = htbl[(last_m[i] & 15u8).to_u64()]
        i = i + 1u64
    }
    emit_s("md5 ")?; emit_i64(t_md5)?; emit_s(" ")?; std.sys.Stdio.write_out(hex_m.view_of())?; emit_s("\n")?

    // 2. HMAC-SHA256
    let key: Vec<u8> = std.bytes.of_str("0123456789abcdef0123456789abcdef")
    let msg: Vec<u8> = std.bytes.of_str("The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd")
    let inner: Vec<u8> = Vec.filled<u8>(64u64 + msg.len(), 0u8)
    let outer: Vec<u8> = Vec.filled<u8>(96u64, 0u8)
    t0 = std.perf.now_ns().to_i64()
    it = 0u64
    while it < 20000u64 {
        i = 0u64
        while i < 64u64 {
            let kb: u8 = if i < key.len() { key[i] } else { 0u8 }
            inner[i] = kb ^ 0x36u8
            outer[i] = kb ^ 0x5cu8
            i = i + 1u64
        }
        i = 0u64; while i < msg.len() { inner[64u64 + i] = msg[i]; i = i + 1u64 }
        let ih: Vec<u8> = sha256_raw(inner, k, mut w, mut pad)
        i = 0u64; while i < 32u64 { outer[64u64 + i] = ih[i]; i = i + 1u64 }
        last_d = sha256_raw(outer, k, mut w, mut pad)
        it = it + 1u64
    }
    let t_hmac: i64 = std.perf.now_ns().to_i64() - t0
    i = 0u64
    while i < 32u64 {
        hex_d[i*2u64] = htbl[(last_d[i] >> 4u8).to_u64()]
        hex_d[i*2u64+1u64] = htbl[(last_d[i] & 15u8).to_u64()]
        i = i + 1u64
    }
    emit_s("hmac ")?; emit_i64(t_hmac)?; emit_s(" ")?; std.sys.Stdio.write_out(hex_d.view_of())?; emit_s("\n")?

    // 3. Base64 Encode
    let b64_out: Vec<u8> = Vec.filled<u8>(43692u64, 0u8)
    t0 = std.perf.now_ns().to_i64()
    let s1: i64 = 0
    it = 0u64
    while it < 320u64 {
        let p: u64 = 0u64; let q: u64 = 0u64
        while p + 3u64 <= 32768u64 {
            let v: u32 = ((s32k[p].to_u32()) << 16u32) | ((s32k[p+1u64].to_u32()) << 8u32) | (s32k[p+2u64].to_u32())
            b64_out[q] = b64t[((v >> 18u32) & 63u32).to_u64()]
            b64_out[q+1u64] = b64t[((v >> 12u32) & 63u32).to_u64()]
            b64_out[q+2u64] = b64t[((v >> 6u32) & 63u32).to_u64()]
            b64_out[q+3u64] = b64t[(v & 63u32).to_u64()]
            p = p + 3u64; q = q + 4u64
        }
        let v2: u32 = ((s32k[32766u64].to_u32()) << 16u32) | ((s32k[32767u64].to_u32()) << 8u32)
        b64_out[q] = b64t[((v2 >> 18u32) & 63u32).to_u64()]
        b64_out[q+1u64] = b64t[((v2 >> 12u32) & 63u32).to_u64()]
        b64_out[q+2u64] = b64t[((v2 >> 6u32) & 63u32).to_u64()]
        b64_out[q+3u64] = 61u8
        s1 = s1 + (q + 4u64).to_i64()
        it = it + 1u64
    }
    let t_b64e: i64 = std.perf.now_ns().to_i64() - t0
    let c_b64e: i64 = 0
    let ci: u64 = 0u64
    while ci < 43692u64 { c_b64e = (c_b64e * 131 + b64_out[ci].to_i64()) % 1000000007; ci = ci + 1u64 }
    emit_s("b64_enc ")?; emit_i64(t_b64e)?; emit_s(" ")?; emit_i64(s1)?; emit_s(" ")?; emit_i64(c_b64e)?; emit_s("\n")?

    // 4. Base64 Decode
    let dec_out: Vec<u8> = Vec.filled<u8>(32768u64, 0u8)
    t0 = std.perf.now_ns().to_i64()
    let s2: i64 = 0
    it = 0u64
    while it < 320u64 {
        let p: u64 = 0u64; let q: u64 = 0u64
        while p < 43688u64 {
            let a: u8 = b64d[b64_out[p].to_u64()]; let b: u8 = b64d[b64_out[p+1u64].to_u64()]
            let c: u8 = b64d[b64_out[p+2u64].to_u64()]; let d: u8 = b64d[b64_out[p+3u64].to_u64()]
            dec_out[q] = (a << 2u8) | (b >> 4u8)
            dec_out[q+1u64] = (b << 4u8) | (c >> 2u8)
            dec_out[q+2u64] = (c << 6u8) | d
            p = p + 4u64; q = q + 3u64
        }
        let a2: u8 = b64d[b64_out[43688u64].to_u64()]; let b2: u8 = b64d[b64_out[43689u64].to_u64()]; let c2: u8 = b64d[b64_out[43690u64].to_u64()]
        dec_out[q] = (a2 << 2u8) | (b2 >> 4u8)
        dec_out[q+1u64] = (b2 << 4u8) | (c2 >> 2u8)
        s2 = s2 + (q + 2u64).to_i64()
        it = it + 1u64
    }
    let t_b64d: i64 = std.perf.now_ns().to_i64() - t0
    let c_b64d: i64 = 0
    ci = 0u64
    while ci < 32768u64 { c_b64d = (c_b64d * 131 + dec_out[ci].to_i64()) % 1000000007; ci = ci + 1u64 }
    emit_s("b64_dec ")?; emit_i64(t_b64d)?; emit_s(" ")?; emit_i64(s2)?; emit_s(" ")?; emit_i64(c_b64d)?; emit_s("\n")?

    // 5. Hex Encode + Decode
    let hex_out: Vec<u8> = Vec.filled<u8>(65536u64, 0u8)
    t0 = std.perf.now_ns().to_i64()
    let s3: i64 = 0
    it = 0u64
    while it < 240u64 {
        let hlen: u64 = 0u64
        i = 0u64
        while i < 32768u64 {
            let b: u8 = s32k[i]
            hex_out[hlen] = htbl[(b >> 4u8).to_u64()]
            hex_out[hlen+1u64] = htbl[(b & 15u8).to_u64()]
            hlen = hlen + 2u64
            i = i + 1u64
        }
        let dlen: u64 = 0u64
        i = 0u64
        while i < 32768u64 {
            dec_out[dlen] = (hexd[hex_out[i*2u64].to_u64()] << 4u8) | hexd[hex_out[i*2u64+1u64].to_u64()]
            dlen = dlen + 1u64
            i = i + 1u64
        }
        s3 = s3 + (hlen + dlen).to_i64()
        it = it + 1u64
    }
    let t_hex: i64 = std.perf.now_ns().to_i64() - t0
    let c_he: i64 = 0
    ci = 0u64
    while ci < 65536u64 { c_he = (c_he * 131 + hex_out[ci].to_i64()) % 1000000007; ci = ci + 1u64 }
    let c_hd: i64 = 0
    ci = 0u64
    while ci < 32768u64 { c_hd = (c_hd * 131 + dec_out[ci].to_i64()) % 1000000007; ci = ci + 1u64 }
    emit_s("hex_ed ")?; emit_i64(t_hex)?; emit_s(" ")?; emit_i64(s3)?; emit_s(" ")?; emit_i64(c_he)?; emit_s(":")?; emit_i64(c_hd)?; emit_s("\n")?

    // 6. PRNG (4x unrolled SplitMix/WyRand-style 64-bit)
    let c1: u64 = 0x9e3779b97f4a7c15u64
    let m1: u64 = 0xbf58476d1ce4e5b9u64
    let m2: u64 = 0x94d049bb133111ebu64
    let st: u64 = 123456789u64
    let rxor: u64 = 0u64
    t0 = std.perf.now_ns().to_i64()
    it = 0u64
    while it < 5000000u64 {
        let s1r: u64 = st.wrapping_add(c1)
        let s2r: u64 = st.wrapping_add(c1.wrapping_mul(2u64))
        let s3r: u64 = st.wrapping_add(c1.wrapping_mul(3u64))
        let s4r: u64 = st.wrapping_add(c1.wrapping_mul(4u64))
        st = s4r
        let z1: u64 = (s1r ^ (s1r >> 30u64)).wrapping_mul(m1); let r1: u64 = (z1 ^ (z1 >> 27u64)).wrapping_mul(m2); let o1: u64 = r1 ^ (r1 >> 31u64)
        let z2: u64 = (s2r ^ (s2r >> 30u64)).wrapping_mul(m1); let r2: u64 = (z2 ^ (z2 >> 27u64)).wrapping_mul(m2); let o2: u64 = r2 ^ (r2 >> 31u64)
        let z3: u64 = (s3r ^ (s3r >> 30u64)).wrapping_mul(m1); let r3: u64 = (z3 ^ (z3 >> 27u64)).wrapping_mul(m2); let o3: u64 = r3 ^ (r3 >> 31u64)
        let z4: u64 = (s4r ^ (s4r >> 30u64)).wrapping_mul(m1); let r4: u64 = (z4 ^ (z4 >> 27u64)).wrapping_mul(m2); let o4: u64 = r4 ^ (r4 >> 31u64)
        rxor = rxor ^ o1 ^ o2 ^ o3 ^ o4
        it = it + 4u64
    }
    let t_rand: i64 = std.perf.now_ns().to_i64() - t0
    emit_s("rand ${t_rand} ${rxor}\n")?

    // 7. Monotonic clock
    t0 = std.perf.now_ns().to_i64()
    let prev: i64 = t0; let ok: i64 = 0
    it = 0u64
    while it < 2000000u64 {
        let cur: i64 = std.perf.now_ns().to_i64()
        if cur >= prev { ok = ok + 1 }
        prev = cur
        it = it + 1u64
    }
    let t_time: i64 = std.perf.now_ns().to_i64() - t0
    emit_s("time ")?; emit_i64(t_time)?; emit_s(" ")?; emit_i64(ok)?; emit_s("\n")?

    // 8. Path ops
    let pa: Vec<u8> = std.bytes.of_str("/usr/local/share/")
    let pb: Vec<u8> = std.bytes.of_str("luma/compiler/main.lm")
    let pbuf: Vec<u8> = Vec.filled<u8>(64u64, 0u8)
    t0 = std.perf.now_ns().to_i64()
    let psum: i64 = 0
    it = 0u64
    while it < 200000u64 {
        let la: u64 = pa.len()
        while la > 1u64 && pa[la - 1u64] == 47u8 { la = la - 1u64 }
        let k0: u64 = 0u64; while k0 < la { pbuf[k0] = pa[k0]; k0 = k0 + 1u64 }
        pbuf[la] = 47u8
        let lb: u64 = pb.len()
        let k1: u64 = 0u64; while k1 < lb { pbuf[la + 1u64 + k1] = pb[k1]; k1 = k1 + 1u64 }
        let lp: u64 = la + 1u64 + lb
        let sl: u64 = lp
        while sl > 0u64 && pbuf[sl - 1u64] != 47u8 { sl = sl - 1u64 }
        let lbase: u64 = lp - sl
        let ldir: u64 = sl - 1u64
        let dot: u64 = lp
        while dot > sl && pbuf[dot - 1u64] != 46u8 { dot = dot - 1u64 }
        let lext: u64 = if dot > sl + 1u64 { lp - dot + 1u64 } else { 0u64 }
        psum = psum + (lp + lbase + ldir + lext).to_i64()
        it = it + 1u64
    }
    let t_path: i64 = std.perf.now_ns().to_i64() - t0
    emit_s("path ")?; emit_i64(t_path)?; emit_s(" ")?; emit_i64(psum)?; emit_s("\n")?
}
"""

# =============================================================================
# 12/13/14. BUN / NODE.JS / DENO (JS with node:crypto, Buffer, node:path, hrtime)
# =============================================================================
JS_SRC = r"""
import crypto from "node:crypto";
import path from "node:path";

const isBun = typeof Bun !== "undefined";
const nowNs = isBun ? () => Bun.nanoseconds() : () => Number(process.hrtime.bigint());

function runOnce(doPrint) {
    const buf32k = Buffer.allocUnsafe(32768);
    for (let i = 0; i < 32768; i++) buf32k[i] = (i * 31 + 17) & 255;
    const s32k = Buffer.from("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-".repeat(512));
    const b64Sample = s32k.toString("base64");
    const hexSample = s32k.toString("hex");
    const decBuf = Buffer.allocUnsafe(65536);

    let t0 = nowNs();
    let lastSha = "";
    for (let i = 0; i < 320; i++) {
        buf32k[0] = i & 255;
        lastSha = crypto.createHash("sha256").update(buf32k).digest("hex");
    }
    const tSha = Math.round(nowNs() - t0);

    t0 = nowNs();
    let lastMd5 = "";
    for (let i = 0; i < 320; i++) {
        buf32k[0] = i & 255;
        lastMd5 = crypto.createHash("md5").update(buf32k).digest("hex");
    }
    const tMd5 = Math.round(nowNs() - t0);

    const key = Buffer.from("0123456789abcdef0123456789abcdef");
    const msg = Buffer.from("The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd");
    t0 = nowNs();
    let lastHmac = "";
    for (let i = 0; i < 20000; i++) lastHmac = crypto.createHmac("sha256", key).update(msg).digest("hex");
    const tHmac = Math.round(nowNs() - t0);

    const byteChk = (b, n) => {
        let h = 0;
        for (let k = 0; k < n; k++) h = (h * 131 + b[k]) % 1000000007;
        return h;
    };

    t0 = nowNs();
    let s1 = 0, lastB64 = "";
    for (let i = 0; i < 320; i++) { lastB64 = s32k.toString("base64"); s1 += lastB64.length; }
    const tB64e = Math.round(nowNs() - t0);
    const cB64e = byteChk(Buffer.from(lastB64, "ascii"), lastB64.length);

    t0 = nowNs();
    let s2 = 0, lastB64dN = 0;
    for (let i = 0; i < 320; i++) { lastB64dN = decBuf.write(b64Sample, 0, "base64"); s2 += lastB64dN; }
    const tB64d = Math.round(nowNs() - t0);
    const cB64d = byteChk(decBuf, lastB64dN);

    t0 = nowNs();
    let s3 = 0, lastHex = "", lastHexdN = 0;
    for (let i = 0; i < 240; i++) { lastHex = s32k.toString("hex"); lastHexdN = decBuf.write(hexSample, 0, "hex"); s3 += lastHex.length + lastHexdN; }
    const tHex = Math.round(nowNs() - t0);
    const cHe = byteChk(Buffer.from(lastHex, "ascii"), lastHex.length);
    const cHd = byteChk(decBuf, lastHexdN);

    // Fast inline 32-bit xorshift/mul PRNG (max V8/JSC JIT speed)
    let st = 123456789 | 0, rxor = 0;
    t0 = nowNs();
    for (let i = 0; i < 5000000; i++) {
        st ^= st << 13; st ^= st >>> 17; st ^= st << 5;
        rxor ^= Math.imul(st, 0x9e3779b1);
    }
    const tRand = Math.round(nowNs() - t0);

    t0 = nowNs();
    let prev = t0, ok = 0;
    for (let i = 0; i < 2000000; i++) {
        const cur = nowNs();
        if (cur >= prev) ok++;
        prev = cur;
    }
    const tTime = Math.round(nowNs() - t0);

    t0 = nowNs();
    let psum = 0;
    for (let i = 0; i < 200000; i++) {
        const p = path.posix.join("/usr/local/share/", "luma/compiler/main.lm");
        const b = path.posix.basename(p);
        const d = path.posix.dirname(p);
        const e = path.posix.extname(p);
        psum += p.length + b.length + d.length + e.length;
    }
    const tPath = Math.round(nowNs() - t0);

    if (doPrint) {
        console.log(`sha256 ${tSha} ${lastSha}`);
        console.log(`md5 ${tMd5} ${lastMd5}`);
        console.log(`hmac ${tHmac} ${lastHmac}`);
        console.log(`b64_enc ${tB64e} ${s1} ${cB64e}`);
        console.log(`b64_dec ${tB64d} ${s2} ${cB64d}`);
        console.log(`hex_ed ${tHex} ${s3} ${cHe}:${cHd}`);
        console.log(`rand ${tRand} ${rxor >>> 0}`);
        console.log(`time ${tTime} ${ok}`);
        console.log(`path ${tPath} ${psum}`);
    }
}
runOnce(false);
runOnce(true);
"""

# =============================================================================
# 15. LUAJIT (luajit 2.1 with FFI + bit)
# =============================================================================
LUAJIT_SRC = r"""
local ffi = require("ffi")
local bit = require("bit")
local band, bor, bxor, rshift, lshift, ror, bnot = bit.band, bit.bor, bit.bxor, bit.rshift, bit.lshift, bit.ror, bit.bnot
ffi.cdef[[
typedef struct { long tv_sec; long tv_nsec; } timespec_t;
int clock_gettime(int clk_id, timespec_t *tp);
uint8_t *CC_SHA256(const void *data, uint32_t len, uint8_t *md);
uint8_t *CC_MD5(const void *data, uint32_t len, uint8_t *md);
void CCHmac(uint32_t algorithm, const void *key, size_t keyLength, const void *data, size_t dataLength, void *macOut);
]]
local ts = ffi.new("timespec_t")
local function now_ns()
    ffi.C.clock_gettime(6, ts) -- CLOCK_MONOTONIC on macOS
    return tonumber(ts.tv_sec) * 1e9 + tonumber(ts.tv_nsec)
end

local HTBL = ffi.cast("const uint8_t*", "0123456789abcdef")
local B64T = ffi.cast("const uint8_t*", "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
local B64D = ffi.new("uint8_t[256]"); ffi.fill(B64D, 256, 255)
for i = 0, 63 do B64D[B64T[i]] = i end
local HEXD = ffi.new("uint8_t[256]"); ffi.fill(HEXD, 256, 255)
for i = 0, 9 do HEXD[48+i] = i end
for i = 0, 5 do HEXD[97+i] = 10+i; HEXD[65+i] = 10+i end

local function to_hex(src, n, dst)
    for i = 0, n-1 do local b = src[i]; dst[i*2]=HTBL[rshift(b,4)]; dst[i*2+1]=HTBL[band(b,15)] end
end
local function from_hex(src, n, dst)
    local m = rshift(n, 1)
    for i = 0, m-1 do dst[i] = bor(lshift(HEXD[src[i*2]], 4), HEXD[src[i*2+1]]) end
    return m
end
local function b64_enc(src, n, dst)
    local i, j = 0, 0
    while i + 3 <= n do
        local v = bor(lshift(src[i],16), lshift(src[i+1],8), src[i+2])
        dst[j]=B64T[band(rshift(v,18),63)]; dst[j+1]=B64T[band(rshift(v,12),63)]
        dst[j+2]=B64T[band(rshift(v,6),63)]; dst[j+3]=B64T[band(v,63)]
        i=i+3; j=j+4
    end
    if i < n then
        local v = lshift(src[i],16) + (i+1<n and lshift(src[i+1],8) or 0)
        dst[j]=B64T[band(rshift(v,18),63)]; dst[j+1]=B64T[band(rshift(v,12),63)]
        dst[j+2]=i+1<n and B64T[band(rshift(v,6),63)] or 61; dst[j+3]=61; j=j+4
    end
    return j
end
local function b64_dec(src, n, dst)
    local i, j = 0, 0
    while i + 4 <= n do
        local a, b = B64D[src[i]], B64D[src[i+1]]
        dst[j] = bor(lshift(a,2), rshift(b,4)); j=j+1
        if src[i+2] ~= 61 then
            local c = B64D[src[i+2]]
            dst[j] = bor(lshift(b,4), rshift(c,2)); j=j+1
            if src[i+3] ~= 61 then dst[j] = bor(lshift(c,6), B64D[src[i+3]]); j=j+1 end
        end
        i = i + 4
    end
    return j
end

local buf32k = ffi.new("uint8_t[32768]")
for i = 0, 32767 do buf32k[i] = band(i*31 + 17, 255) end
local s32k_str = string.rep("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-", 512)
local s32k = ffi.new("uint8_t[32768]"); ffi.copy(s32k, s32k_str, 32768)
local b64_out = ffi.new("uint8_t[49152]"); local b64_len = b64_enc(s32k, 32768, b64_out)
local b64_sample = ffi.new("uint8_t[49152]"); ffi.copy(b64_sample, b64_out, b64_len)
local hex_out = ffi.new("uint8_t[65536]"); to_hex(s32k, 32768, hex_out)
local hex_sample = ffi.new("uint8_t[65536]"); ffi.copy(hex_sample, hex_out, 65536)
local dec_out = ffi.new("uint8_t[65536]")
local dig = ffi.new("uint8_t[32]"); local hex64 = ffi.new("uint8_t[64]")

local t0 = now_ns()
for i = 0, 319 do buf32k[0] = band(i, 255); ffi.C.CC_SHA256(buf32k, 32768, dig); to_hex(dig, 32, hex64) end
print(string.format("sha256 %.0f %s", now_ns() - t0, ffi.string(hex64, 64)))

t0 = now_ns()
for i = 0, 319 do buf32k[0] = band(i, 255); ffi.C.CC_MD5(buf32k, 32768, dig); to_hex(dig, 16, hex64) end
print(string.format("md5 %.0f %s", now_ns() - t0, ffi.string(hex64, 32)))

local key_s = "0123456789abcdef0123456789abcdef"
local msg_s = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
local key_b = ffi.cast("const uint8_t*", key_s)
local msg_b = ffi.cast("const uint8_t*", msg_s)
t0 = now_ns()
for i = 1, 20000 do
    ffi.C.CCHmac(2, key_b, #key_s, msg_b, #msg_s, dig)
    to_hex(dig, 32, hex64)
end
print(string.format("hmac %.0f %s", now_ns() - t0, ffi.string(hex64, 64)))

local function byte_chk_ptr(buf, n)
    local h = 0
    for k = 0, n - 1 do h = (h * 131 + buf[k]) % 1000000007 end
    return h
end

t0 = now_ns(); local s1, last_n1 = 0, 0
for i = 1, 320 do last_n1 = b64_enc(s32k, 32768, b64_out); s1 = s1 + last_n1 end
local dt1 = now_ns() - t0
print(string.format("b64_enc %.0f %d %.0f", dt1, s1, byte_chk_ptr(b64_out, last_n1)))

t0 = now_ns(); local s2, last_n2 = 0, 0
for i = 1, 320 do last_n2 = b64_dec(b64_sample, b64_len, dec_out); s2 = s2 + last_n2 end
local dt2 = now_ns() - t0
print(string.format("b64_dec %.0f %d %.0f", dt2, s2, byte_chk_ptr(dec_out, last_n2)))

t0 = now_ns(); local s3, last_h2 = 0, 0
for i = 1, 240 do to_hex(s32k, 32768, hex_out); last_h2 = from_hex(hex_sample, 65536, dec_out); s3 = s3 + 65536 + last_h2 end
local dt3 = now_ns() - t0
print(string.format("hex_ed %.0f %d %.0f:%.0f", dt3, s3, byte_chk_ptr(hex_out, 65536), byte_chk_ptr(dec_out, last_h2)))

local st, rxor = 123456789, 0
t0 = now_ns()
for i = 1, 5000000 do
    st = bxor(st, lshift(st, 13))
    st = bxor(st, rshift(st, 17))
    st = bxor(st, lshift(st, 5))
    rxor = bxor(rxor, st)
end
print(string.format("rand %.0f %u", now_ns() - t0, rxor))

t0 = now_ns(); local prev, ok = t0, 0
for i = 1, 2000000 do local c = now_ns(); if c >= prev then ok = ok + 1 end; prev = c end
print(string.format("time %.0f %d", now_ns() - t0, ok))

t0 = now_ns(); local psum = 0
local pa, pb = "/usr/local/share/", "luma/compiler/main.lm"
for i = 1, 200000 do
    local p = pa:gsub("/+$", "") .. "/" .. pb
    local d, b = p:match("^(.*)/([^/]+)$")
    local e = b:match("(%.[^%.]+)$") or ""
    psum = psum + #p + #b + #d + #e
end
print(string.format("path %.0f %d", now_ns() - t0, psum))
"""

# =============================================================================
# 16. LUA 5.4 (pure Lua with 64-bit native integers & bitwise ops; full iteration counts)
# =============================================================================
LUA_SRC = r"""
local K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
}
local function sha256_raw(s)
    local n = #s
    local pad = s .. "\x80" .. string.rep("\0", (55 - n) % 64) .. string.pack(">I8", n * 8)
    local h1,h2,h3,h4,h5,h6,h7,h8 = 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
    local W = {}
    for off = 1, #pad, 64 do
        for i = 1, 16 do W[i] = string.unpack(">I4", pad, off + (i-1)*4) end
        for i = 17, 64 do
            local x, y = W[i-15], W[i-2]
            local s0 = (((x >> 7) | (x << 25)) ~ ((x >> 18) | (x << 14)) ~ (x >> 3)) & 0xffffffff
            local s1 = (((y >> 17) | (y << 15)) ~ ((y >> 19) | (y << 13)) ~ (y >> 10)) & 0xffffffff
            W[i] = (W[i-16] + s0 + W[i-7] + s1) & 0xffffffff
        end
        local a,b,c,d,e,f,g,h = h1,h2,h3,h4,h5,h6,h7,h8
        for i = 1, 64 do
            local s1 = (((e >> 6) | (e << 26)) ~ ((e >> 11) | (e << 21)) ~ ((e >> 25) | (e << 7))) & 0xffffffff
            local ch = ((e & f) ~ ((~e) & g)) & 0xffffffff
            local t1 = (h + s1 + ch + K[i] + W[i]) & 0xffffffff
            local s0 = (((a >> 2) | (a << 30)) ~ ((a >> 13) | (a << 19)) ~ ((a >> 22) | (a << 10))) & 0xffffffff
            local maj = ((a & b) ~ (a & c) ~ (b & c)) & 0xffffffff
            local t2 = (s0 + maj) & 0xffffffff
            h=g; g=f; f=e; e=(d+t1)&0xffffffff; d=c; c=b; b=a; a=(t1+t2)&0xffffffff
        end
        h1=(h1+a)&0xffffffff; h2=(h2+b)&0xffffffff; h3=(h3+c)&0xffffffff; h4=(h4+d)&0xffffffff
        h5=(h5+e)&0xffffffff; h6=(h6+f)&0xffffffff; h7=(h7+g)&0xffffffff; h8=(h8+h)&0xffffffff
    end
    return string.pack(">I4I4I4I4I4I4I4I4", h1,h2,h3,h4,h5,h6,h7,h8)
end
local function to_hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function from_hex(s) return (s:gsub("..", function(cc) return string.char(tonumber(cc, 16)) end)) end
local b64c = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local b64d = {}
for i = 1, 64 do b64d[b64c:byte(i)] = i - 1 end
local function b64_enc(s)
    local t, n = {}, #s
    local k = 1
    for i = 1, n - 2, 3 do
        local a, b, c = s:byte(i, i+2)
        local v = (a << 16) | (b << 8) | c
        t[k] = string.char(b64c:byte(((v>>18)&63)+1), b64c:byte(((v>>12)&63)+1), b64c:byte(((v>>6)&63)+1), b64c:byte((v&63)+1))
        k = k + 1
    end
    local r = n % 3
    if r == 2 then
        local a, b = s:byte(n-1, n); local v = (a << 16) | (b << 8)
        t[k] = string.char(b64c:byte(((v>>18)&63)+1), b64c:byte(((v>>12)&63)+1), b64c:byte(((v>>6)&63)+1), 61)
    elseif r == 1 then
        local a = s:byte(n); local v = a << 16
        t[k] = string.char(b64c:byte(((v>>18)&63)+1), b64c:byte(((v>>12)&63)+1), 61, 61)
    end
    return table.concat(t)
end
local function b64_dec(s)
    local t, n, k = {}, #s, 1
    for i = 1, n, 4 do
        local a,b,c,d = s:byte(i, i+3)
        a, b = b64d[a], b64d[b]
        if c == 61 then t[k] = string.char((a<<2)|(b>>4))
        elseif d == 61 then c = b64d[c]; t[k] = string.char((a<<2)|(b>>4), ((b<<4)|(c>>2))&255)
        else c, d = b64d[c], b64d[d]; t[k] = string.char((a<<2)|(b>>4), ((b<<4)|(c>>2))&255, ((c<<6)|d)&255) end
        k = k + 1
    end
    return table.concat(t)
end

-- Pure Lua 5.4: runs full iteration counts (no extrapolation)
local buf_t = {}
for i = 0, 32767 do buf_t[i+1] = string.char((i*31 + 17) & 255) end
local buf_rest = table.concat(buf_t, "", 2)
local s32k = string.rep("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-", 512)
local b64s = b64_enc(s32k)
local hexs = to_hex(s32k)

local function byte_chk_str(s)
    local h = 0
    for k = 1, #s do h = (h * 131 + s:byte(k)) % 1000000007 end
    return h
end

local t0 = os.clock()
local last = ""
for i = 0, 319 do last = to_hex(sha256_raw(string.char(i & 255) .. buf_rest)) end
print(string.format("sha256 %.0f %s", (os.clock() - t0) * 1e9, last))

local MK = {0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501,0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821,0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8,0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a,0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70,0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665,0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1,0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391}
local MS = {7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21}
local function md5_raw(msg)
    local n = #msg; local bl = n * 8
    msg = msg .. "\128" .. string.rep("\0", (55 - n) % 64) .. string.pack("<I8", bl)
    local a0,b0,c0,d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
    for pos = 1, #msg, 64 do
        local m = {string.unpack("<I4I4I4I4I4I4I4I4I4I4I4I4I4I4I4I4", msg, pos)}
        local a,b,c,d = a0,b0,c0,d0
        for r = 0, 63 do
            local f, g
            if r < 16 then f = (b & c) | ((~b & 0xffffffff) & d); g = r
            elseif r < 32 then f = (d & b) | ((~d & 0xffffffff) & c); g = (5*r + 1) & 15
            elseif r < 48 then f = b ~ c ~ d; g = (3*r + 5) & 15
            else f = c ~ (b | (~d & 0xffffffff)); g = (7*r) & 15 end
            local x = (a + f + MK[r+1] + m[g+1]) & 0xffffffff
            local sh = MS[r+1]
            x = ((x << sh) | (x >> (32 - sh))) & 0xffffffff
            a, b, c, d = d, (b + x) & 0xffffffff, b, c
        end
        a0=(a0+a)&0xffffffff; b0=(b0+b)&0xffffffff; c0=(c0+c)&0xffffffff; d0=(d0+d)&0xffffffff
    end
    return string.pack("<I4I4I4I4", a0, b0, c0, d0)
end
t0 = os.clock()
for i = 0, 319 do last = to_hex(md5_raw(string.char(i & 255) .. buf_rest)) end
print(string.format("md5 %.0f %s", (os.clock() - t0) * 1e9, last))

local key = "0123456789abcdef0123456789abcdef" .. string.rep("\0", 32)
local msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
local ipad_t, opad_t = {}, {}
for i = 1, 64 do local b = key:byte(i); ipad_t[i]=string.char(b ~ 0x36); opad_t[i]=string.char(b ~ 0x5c) end
local ipad, opad = table.concat(ipad_t), table.concat(opad_t)
t0 = os.clock()
for i = 1, 20000 do last = to_hex(sha256_raw(opad .. sha256_raw(ipad .. msg))) end
print(string.format("hmac %.0f %s", (os.clock() - t0) * 1e9, last))

t0 = os.clock(); local s1, last_b64e = 0, ""
for i = 1, 320 do last_b64e = b64_enc(s32k); s1 = s1 + #last_b64e end
local dt1 = (os.clock() - t0) * 1e9
print(string.format("b64_enc %.0f %d %d", dt1, s1, byte_chk_str(last_b64e)))

t0 = os.clock(); local s2, last_b64d = 0, ""
for i = 1, 320 do last_b64d = b64_dec(b64s); s2 = s2 + #last_b64d end
local dt2 = (os.clock() - t0) * 1e9
print(string.format("b64_dec %.0f %d %d", dt2, s2, byte_chk_str(last_b64d)))

t0 = os.clock(); local s3, last_he, last_hd = 0, "", ""
for i = 1, 240 do last_he = to_hex(s32k); last_hd = from_hex(hexs); s3 = s3 + #last_he + #last_hd end
local dt3 = (os.clock() - t0) * 1e9
print(string.format("hex_ed %.0f %d %d:%d", dt3, s3, byte_chk_str(last_he), byte_chk_str(last_hd)))

math.randomseed(123456789)
local rxor = 0
t0 = os.clock()
for i = 1, 5000000 do rxor = rxor ~ math.random(0, 0x7fffffff) end
print(string.format("rand %.0f %d", (os.clock() - t0) * 1e9, rxor))

t0 = os.clock(); local prev, ok = t0, 0
for i = 1, 2000000 do local c = os.clock(); if c >= prev then ok = ok + 1 end; prev = c end
print(string.format("time %.0f %d", (os.clock() - t0) * 1e9, ok))

t0 = os.clock(); local psum = 0
local pa, pb = "/usr/local/share/", "luma/compiler/main.lm"
for i = 1, 200000 do
    local p = pa:gsub("/+$", "") .. "/" .. pb
    local d, b = p:match("^(.*)/([^/]+)$")
    local e = b:match("(%.[^%.]+)$") or ""
    psum = psum + #p + #b + #d + #e
end
print(string.format("path %.0f %d", (os.clock() - t0) * 1e9, psum))
"""

# =============================================================================
# 17. PHP (php 8.x — C-backed hash, hash_hmac, base64, bin2hex/hex2bin, hrtime)
# =============================================================================
PHP_SRC = r"""<?php
$buf = "";
for ($i = 0; $i < 32768; $i++) $buf .= chr(($i * 31 + 17) & 255);
$s32k = str_repeat("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-", 512);
$b64s = base64_encode($s32k);
$hexs = bin2hex($s32k);

$t0 = hrtime(true);
$last = "";
for ($i = 0; $i < 320; $i++) {
    $buf[0] = chr($i & 255);
    $last = hash("sha256", $buf);
}
echo "sha256 " . (hrtime(true) - $t0) . " " . $last . "\n";

$t0 = hrtime(true);
for ($i = 0; $i < 320; $i++) { $buf[0] = chr($i & 255); $last = md5($buf); }
echo "md5 " . (hrtime(true) - $t0) . " " . $last . "\n";

$key = "0123456789abcdef0123456789abcdef";
$msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
$t0 = hrtime(true);
for ($i = 0; $i < 20000; $i++) $last = hash_hmac("sha256", $msg, $key);
echo "hmac " . (hrtime(true) - $t0) . " " . $last . "\n";

function byte_chk_str($s) {
    $h = 0; $n = strlen($s);
    for ($k = 0; $k < $n; $k++) $h = ($h * 131 + ord($s[$k])) % 1000000007;
    return $h;
}

$t0 = hrtime(true); $s1 = 0; $last_b64e = "";
for ($i = 0; $i < 320; $i++) { $last_b64e = base64_encode($s32k); $s1 += strlen($last_b64e); }
$dt1 = hrtime(true) - $t0;
echo "b64_enc " . $dt1 . " " . $s1 . " " . byte_chk_str($last_b64e) . "\n";

$t0 = hrtime(true); $s2 = 0; $last_b64d = "";
for ($i = 0; $i < 320; $i++) { $last_b64d = base64_decode($b64s, true); $s2 += strlen($last_b64d); }
$dt2 = hrtime(true) - $t0;
echo "b64_dec " . $dt2 . " " . $s2 . " " . byte_chk_str($last_b64d) . "\n";

$t0 = hrtime(true); $s3 = 0; $last_he = ""; $last_hd = "";
for ($i = 0; $i < 240; $i++) { $last_he = bin2hex($s32k); $last_hd = hex2bin($hexs); $s3 += strlen($last_he) + strlen($last_hd); }
$dt3 = hrtime(true) - $t0;
echo "hex_ed " . $dt3 . " " . $s3 . " " . byte_chk_str($last_he) . ":" . byte_chk_str($last_hd) . "\n";

mt_srand(123456789);
$rxor = 0;
$t0 = hrtime(true);
for ($i = 0; $i < 5000000; $i++) $rxor ^= mt_rand();
echo "rand " . (hrtime(true) - $t0) . " " . $rxor . "\n";

$t0 = hrtime(true); $prev = $t0; $ok = 0;
for ($i = 0; $i < 2000000; $i++) { $c = hrtime(true); if ($c >= $prev) $ok++; $prev = $c; }
echo "time " . (hrtime(true) - $t0) . " " . $ok . "\n";

$t0 = hrtime(true); $psum = 0;
for ($i = 0; $i < 200000; $i++) {
    $p = rtrim("/usr/local/share/", "/") . "/luma/compiler/main.lm";
    $b = basename($p);
    $d = dirname($p);
    $e = "." . pathinfo($p, PATHINFO_EXTENSION);
    $psum += strlen($p) + strlen($b) + strlen($d) + strlen($e);
}
echo "path " . (hrtime(true) - $t0) . " " . $psum . "\n";
"""

# =============================================================================
# 18. RUBY (ruby 4.0 — OpenSSL/Digest, Base64, unpack1/pack, Random, Process.clock_gettime, File)
# =============================================================================
RUBY_SRC = r"""
require "digest"
require "openssl"
require "base64"

def now_ns; Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond); end

buf = (0...32768).map { |i| ((i * 31 + 17) & 255).chr }.join
s32k = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-" * 512
b64s = Base64.strict_encode64(s32k)
hexs = s32k.unpack1("H*")

t0 = now_ns
last = ""
320.times { |i| buf.setbyte(0, i & 255); last = Digest::SHA256.hexdigest(buf) }
puts "sha256 #{now_ns - t0} #{last}"

t0 = now_ns
320.times { |i| buf.setbyte(0, i & 255); last = Digest::MD5.hexdigest(buf) }
puts "md5 #{now_ns - t0} #{last}"

key = "0123456789abcdef0123456789abcdef"
msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
t0 = now_ns
20000.times { last = OpenSSL::HMAC.hexdigest("SHA256", key, msg) }
puts "hmac #{now_ns - t0} #{last}"

def byte_chk(s)
  h = 0
  s.each_byte { |b| h = (h * 131 + b) % 1000000007 }
  h
end

t0 = now_ns; s1 = 0; last_b64e = ""
320.times { last_b64e = Base64.strict_encode64(s32k); s1 += last_b64e.bytesize }
dt1 = now_ns - t0
puts "b64_enc #{dt1} #{s1} #{byte_chk(last_b64e)}"

t0 = now_ns; s2 = 0; last_b64d = ""
320.times { last_b64d = Base64.strict_decode64(b64s); s2 += last_b64d.bytesize }
dt2 = now_ns - t0
puts "b64_dec #{dt2} #{s2} #{byte_chk(last_b64d)}"

t0 = now_ns; s3 = 0; last_he = ""; last_hd = ""
240.times { last_he = s32k.unpack1("H*"); last_hd = [hexs].pack("H*"); s3 += last_he.bytesize + last_hd.bytesize }
dt3 = now_ns - t0
puts "hex_ed #{dt3} #{s3} #{byte_chk(last_he)}:#{byte_chk(last_hd)}"

rng = Random.new(123456789)
rxor = 0
t0 = now_ns
5000000.times { rxor ^= rng.rand(1 << 64) }
puts "rand #{now_ns - t0} #{rxor}"

t0 = now_ns; prev = t0; ok = 0
2000000.times { c = now_ns; ok += 1 if c >= prev; prev = c }
puts "time #{now_ns - t0} #{ok}"

t0 = now_ns; psum = 0
200000.times do
  p = File.join("/usr/local/share/", "luma/compiler/main.lm")
  b = File.basename(p)
  d = File.dirname(p)
  e = File.extname(p)
  psum += p.bytesize + b.bytesize + d.bytesize + e.bytesize
end
puts "path #{now_ns - t0} #{psum}"
"""

# =============================================================================
# 19. PYTHON 3 (C OpenSSL hashlib + hmac.digest + binascii + time.monotonic_ns + posixpath)
# =============================================================================
PYTHON_SRC = r"""
import binascii, hashlib, hmac, posixpath, random, time

buf = bytearray(((i * 31 + 17) & 255) for i in range(32768))
s32k = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-" * 512
b64s = binascii.b2a_base64(s32k, newline=False)
hexs = binascii.hexlify(s32k)

sha256 = hashlib.sha256
t0 = time.monotonic_ns()
last = ""
for i in range(320):
    buf[0] = i & 255
    last = sha256(buf).hexdigest()
print(f"sha256 {time.monotonic_ns() - t0} {last}")

md5 = hashlib.md5
t0 = time.monotonic_ns()
for i in range(320):
    buf[0] = i & 255
    last = md5(buf).hexdigest()
print(f"md5 {time.monotonic_ns() - t0} {last}")

key = b"0123456789abcdef0123456789abcdef"
msg = b"The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
hmac_digest = hmac.digest
t0 = time.monotonic_ns()
for _ in range(20000):
    last = hmac_digest(key, msg, "sha256").hex()
print(f"hmac {time.monotonic_ns() - t0} {last}")

def _byte_chk(b):
    h = 0
    for x in b:
        h = (h * 131 + x) % 1000000007
    return h

b2a, a2b = binascii.b2a_base64, binascii.a2b_base64
t0 = time.monotonic_ns()
s1 = 0
last_b64e = b""
for _ in range(320):
    last_b64e = b2a(s32k, newline=False)
    s1 += len(last_b64e)
dt1 = time.monotonic_ns() - t0
print(f"b64_enc {dt1} {s1} {_byte_chk(last_b64e)}")

t0 = time.monotonic_ns()
s2 = 0
last_b64d = b""
for _ in range(320):
    last_b64d = a2b(b64s)
    s2 += len(last_b64d)
dt2 = time.monotonic_ns() - t0
print(f"b64_dec {dt2} {s2} {_byte_chk(last_b64d)}")

hexl, unhexl = binascii.hexlify, binascii.unhexlify
t0 = time.monotonic_ns()
s3 = 0
last_he = b""
last_hd = b""
for _ in range(240):
    last_he = hexl(s32k)
    last_hd = unhexl(hexs)
    s3 += len(last_he) + len(last_hd)
dt3 = time.monotonic_ns() - t0
print(f"hex_ed {dt3} {s3} {_byte_chk(last_he)}:{_byte_chk(last_hd)}")

rng = random.Random(123456789)
getrandbits = rng.getrandbits
rxor = 0
t0 = time.monotonic_ns()
for _ in range(5000000):
    rxor ^= getrandbits(64)
print(f"rand {time.monotonic_ns() - t0} {rxor}")

mns = time.monotonic_ns
t0 = mns(); prev = t0; ok = 0
for _ in range(2000000):
    c = mns()
    if c >= prev: ok += 1
    prev = c
print(f"time {mns() - t0} {ok}")

join, base, dirn, splitext = posixpath.join, posixpath.basename, posixpath.dirname, posixpath.splitext
t0 = time.monotonic_ns(); psum = 0
for _ in range(200000):
    p = join("/usr/local/share/", "luma/compiler/main.lm")
    b = base(p); d = dirn(p); e = splitext(p)[1]
    psum += len(p) + len(b) + len(d) + len(e)
print(f"path {time.monotonic_ns() - t0} {psum}")
"""

# =============================================================================
# 20. PERL (Digest::SHA, MIME::Base64, unpack/pack, Time::HiRes, File::Basename)
# =============================================================================
PERL_SRC = r"""
use strict;
use warnings;
use Digest::SHA qw(sha256_hex hmac_sha256_hex);
use Digest::MD5 qw(md5_hex);
use MIME::Base64 qw(encode_base64 decode_base64);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use File::Basename qw(basename dirname);

sub now_ns { int(clock_gettime(CLOCK_MONOTONIC) * 1e9) }

my $buf = pack("C*", map { ($_ * 31 + 17) & 255 } 0..32767);
my $s32k = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-" x 512;
my $b64s = encode_base64($s32k, "");
my $hexs = unpack("H*", $s32k);

my $t0 = now_ns();
my $last = "";
for my $i (0..319) {
    substr($buf, 0, 1, chr($i & 255));
    $last = sha256_hex($buf);
}
print "sha256 " . (now_ns() - $t0) . " $last\n";

$t0 = now_ns();
for (my $i = 0; $i < 320; $i++) { substr($buf, 0, 1) = chr($i & 255); $last = md5_hex($buf); }
print "md5 " . (now_ns() - $t0) . " $last\n";

my $key = "0123456789abcdef0123456789abcdef";
my $msg = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
$t0 = now_ns();
for (1..20000) { $last = hmac_sha256_hex($msg, $key); }
print "hmac " . (now_ns() - $t0) . " $last\n";

sub byte_chk {
    my ($s) = @_;
    my $h = 0;
    for my $b (unpack("C*", $s)) { $h = ($h * 131 + $b) % 1000000007; }
    return $h;
}

$t0 = now_ns(); my $s1 = 0; my $last_b64e = "";
for (1..320) { $last_b64e = encode_base64($s32k, ""); $s1 += length($last_b64e); }
my $dt1 = now_ns() - $t0;
print "b64_enc $dt1 $s1 " . byte_chk($last_b64e) . "\n";

$t0 = now_ns(); my $s2 = 0; my $last_b64d = "";
for (1..320) { $last_b64d = decode_base64($b64s); $s2 += length($last_b64d); }
my $dt2 = now_ns() - $t0;
print "b64_dec $dt2 $s2 " . byte_chk($last_b64d) . "\n";

$t0 = now_ns(); my $s3 = 0; my ($last_he, $last_hd) = ("", "");
for (1..240) { $last_he = unpack("H*", $s32k); $last_hd = pack("H*", $hexs); $s3 += length($last_he) + length($last_hd); }
my $dt3 = now_ns() - $t0;
print "hex_ed $dt3 $s3 " . byte_chk($last_he) . ":" . byte_chk($last_hd) . "\n";

srand(123456789);
my $rxor = 0;
$t0 = now_ns();
for (1..5000000) { $rxor ^= int(rand(2147483647)); }
print "rand " . (now_ns() - $t0) . " $rxor\n";

$t0 = now_ns(); my ($prev, $ok) = ($t0, 0);
for (1..2000000) { my $c = now_ns(); $ok++ if $c >= $prev; $prev = $c; }
print "time " . (now_ns() - $t0) . " $ok\n";

$t0 = now_ns(); my $psum = 0;
my ($pa, $pb) = ("/usr/local/share/", "luma/compiler/main.lm");
for (1..200000) {
    my $p = $pa; $p =~ s{/+$}{}; $p .= "/" . $pb;
    my $b = basename($p);
    my $d = dirname($p);
    my ($e) = ($b =~ /(\.[^.]+)$/); $e //= "";
    $psum += length($p) + length($b) + length($d) + length($e);
}
print "path " . (now_ns() - $t0) . " $psum\n";
"""


def parse_and_verify(lang, output, *, require_content_checksums=False):
    expected = dict(vs.STANDARD_EXPECTED)
    is_wyrand = vs.is_wyrand_lang(lang)
    if not is_wyrand:
        expected["rand"] = None
    values = vs.checked_times(
        output,
        expected,
        content_checksums=vs.STDLIB_CONTENT_CHECKSUMS,
        require_content_checksums=require_content_checksums,
    )
    if not is_wyrand:
        values.pop("rand", None)
    return values


def run_bench(name, cmd, runs=3, timeout=60):
    # Equal-time P-core DVFS warmup (~600ms, at least 1 run) for every target
    import time as _t
    wt0 = _t.monotonic()
    while True:
        wp = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        if wp.returncode != 0:
            raise RuntimeError(f"[{name}] warmup failed rc={wp.returncode}\nSTDOUT:\n{wp.stdout}\nSTDERR:\n{wp.stderr}")
        if _t.monotonic() - wt0 >= 0.60:
            break
    samples = {}
    for _ in range(runs):
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        if p.returncode != 0:
            raise RuntimeError(f"[{name}] failed rc={p.returncode}\nSTDOUT:\n{p.stdout}\nSTDERR:\n{p.stderr}")
        vals = parse_and_verify(name, p.stdout, require_content_checksums=True)
        for k, v in vals.items():
            samples.setdefault(k, []).append(v)
    med = {k: round(statistics.median(v), 3) for k, v in samples.items()}
    rand_s = f"{med['rand']:7.2f}" if "rand" in med else "    n/a"
    print(
        f"[OK] {name:<12} | sha={med['sha256']:6.2f} md5={med['md5']:6.2f} hmac={med['hmac']:7.2f} "
        f"b64e={med['b64_enc']:6.2f} b64d={med['b64_dec']:6.2f} hex={med['hex_ed']:6.2f} "
        f"rand={rand_s} time={med['time']:7.2f} path={med['path']:7.2f} ms",
        flush=True,
    )
    return med, samples


def main(argv=None):
    parser = argparse.ArgumentParser(description="20-language standard library benchmark suite")
    parser.add_argument("--output", type=Path, default=None, help="New JSON file to write results to (refuses existing file unless --overwrite)")
    parser.add_argument("--overwrite", action="store_true", help="Allow overwriting --output if it exists")
    args = parser.parse_args(argv)
    if args.output is not None and args.output.exists() and not args.overwrite:
        parser.error(f"{args.output} already exists; choose a new path or pass --overwrite")

    results = {}
    raw_samples = {}
    failures = {}
    skipped = {}
    versions = {}

    with tempfile.TemporaryDirectory(prefix="luma_stdlib20_") as td:
        tmp = Path(td)
        print(f"Benchmark temp dir: {tmp}")
        print(f"Expected SHA-256:   {EXPECTED_SHA}")
        print(f"Expected MD5:       {EXPECTED_MD5}")
        print(f"Expected HMAC:      {EXPECTED_HMAC}\n")

        # Write sources into temp dir
        (tmp / "bench.lm").write_text(LUMA_SRC)
        (tmp / "bench.c").write_text(C_SRC)
        (tmp / "bench.cpp").write_text(CPP_SRC)
        (tmp / "bench.rs").write_text(RUST_SRC)
        (tmp / "bench.zig").write_text(ZIG_SRC)
        (tmp / "bench.go").write_text(GO_SRC)
        (tmp / "bench.swift").write_text(SWIFT_SRC)
        (tmp / "BenchStdlib.java").write_text(JAVA_SRC)
        (tmp / "bench.nim").write_text(NIM_SRC)
        (tmp / "ocaml_clock.c").write_text(OCAML_CLOCK_C)
        (tmp / "bench.ml").write_text(OCAML_SRC)
        bdir = tmp / "blood_proj"
        bdir.mkdir()
        (bdir / "package.blood").write_text('Package {\n    name: "bench_stdlib"\n    version: "0.1.0"\n    entry: "bench_stdlib.main"\n}\n')
        (bdir / "main.blood").write_text(BLOOD_SRC)
        (tmp / "bench.mjs").write_text(JS_SRC)
        (tmp / "bench_jit.lua").write_text(LUAJIT_SRC)
        (tmp / "bench.lua").write_text(LUA_SRC)
        (tmp / "bench.php").write_text(PHP_SRC)
        (tmp / "bench.rb").write_text(RUBY_SRC)
        (tmp / "bench.py").write_text(PYTHON_SRC)
        (tmp / "bench.pl").write_text(PERL_SRC)

        # Plain language names (no hardcoded version numbers); uniform odd sample count
        SAMPLE_RUNS = 3
        cpu_flag = "-march=native" if platform.machine().lower() in ("x86_64", "amd64") else "-mcpu=native"
        specs = [
            ("Luma",    LUMA,     [LUMA, "build", "--release", str(tmp / "bench.lm"), "-o", str(tmp / "bench_luma")], None, [str(tmp / "bench_luma")], SAMPLE_RUNS),
            ("C",       "clang",  ["clang", "-O3", cpu_flag, "-flto", str(tmp / "bench.c"), "-o", str(tmp / "bench_c")], None, [str(tmp / "bench_c")], SAMPLE_RUNS),
            ("C++",     "clang++",["clang++", "-O3", cpu_flag, "-flto", "-std=c++20", str(tmp / "bench.cpp"), "-o", str(tmp / "bench_cpp")], None, [str(tmp / "bench_cpp")], SAMPLE_RUNS),
            ("Rust",    RUSTC,    [RUSTC, "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "lto=fat", "-C", "codegen-units=1", str(tmp / "bench.rs"), "-o", str(tmp / "bench_rust")], None, [str(tmp / "bench_rust")], SAMPLE_RUNS),
            ("Zig",     ZIG,      [ZIG, "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(tmp / "bench.zig"), f"-femit-bin={tmp / 'bench_zig'}"], None, [str(tmp / "bench_zig")], SAMPLE_RUNS),
            ("Go",      GO,       [GO, "build", "-ldflags=-s -w", "-o", str(tmp / "bench_go"), str(tmp / "bench.go")], None, [str(tmp / "bench_go")], SAMPLE_RUNS),
            ("Swift",   SWIFTC,   [SWIFTC, "-Ounchecked", "-whole-module-optimization", str(tmp / "bench.swift"), "-o", str(tmp / "bench_swift")], None, [str(tmp / "bench_swift")], SAMPLE_RUNS),
            ("Java",    JAVAC,    [JAVAC, str(tmp / "BenchStdlib.java")], None, [JAVA, "-cp", str(tmp), "BenchStdlib"], SAMPLE_RUNS),
            ("Nim",     NIM,      [NIM, "c", "-d:release", "-d:danger", "--opt:speed", f"--passC:{cpu_flag}", "--passC:-flto", "--passL:-flto", "--hints:off", "--warnings:off", f"--nimcache:{tmp / 'nc'}", f"-o:{tmp / 'bench_nim'}", str(tmp / "bench.nim")], None, [str(tmp / "bench_nim")], SAMPLE_RUNS),
            ("OCaml",   OCAMLOPT, [OCAMLOPT, "-O3", str(tmp / "ocaml_clock.c"), str(tmp / "bench.ml"), "-o", str(tmp / "bench_ocaml")], None, [str(tmp / "bench_ocaml")], SAMPLE_RUNS),
            ("Blood",   BLOOD,    [BLOOD, "build", "--release", "--opt", "3", "--lto", "full", "-o", str(tmp / "bench_blood")], str(bdir), [str(tmp / "bench_blood")], SAMPLE_RUNS),
            ("Bun",     BUN,      None, None, [BUN, str(tmp / "bench.mjs")], SAMPLE_RUNS),
            ("Node.js", NODE,     None, None, [NODE, str(tmp / "bench.mjs")], SAMPLE_RUNS),
            ("Deno",    DENO,     None, None, [DENO, "run", "--allow-all", str(tmp / "bench.mjs")], SAMPLE_RUNS),
            ("LuaJIT",  LUAJIT,   None, None, [LUAJIT, str(tmp / "bench_jit.lua")], SAMPLE_RUNS),
            ("Lua",     LUA,      None, None, [LUA, str(tmp / "bench.lua")], SAMPLE_RUNS),
            ("PHP",     PHP,      None, None, [PHP, "-dopcache.enable_cli=1", "-dopcache.jit=tracing", "-dopcache.jit_buffer_size=64M", str(tmp / "bench.php")], SAMPLE_RUNS),
            ("Ruby",    RUBY,     None, None, [RUBY, "--yjit", str(tmp / "bench.rb")], SAMPLE_RUNS),
            ("Python",  PYTHON,   None, None, [PYTHON, str(tmp / "bench.py")], SAMPLE_RUNS),
            ("Perl",    PERL,     None, None, [PERL, str(tmp / "bench.pl")], SAMPLE_RUNS),
        ]

        targets = []
        for name, tool, build_cmd, build_cwd, run_cmd, runs in specs:
            if not bench_tools.tool_available(tool):
                skipped[name] = f"missing {tool}"
                print(f"[SKIP] {name:<12} missing tool `{tool}`", flush=True)
                continue
            if name == "Java" and not bench_tools.tool_available(JAVA):
                skipped[name] = f"missing {JAVA}"
                print(f"[SKIP] {name:<12} missing tool `{JAVA}`", flush=True)
                continue
            versions[name] = bench_tools.probe_version(JAVA if name == "Java" else tool, name)
            if build_cmd is not None:
                try:
                    r = subprocess.run(build_cmd, cwd=build_cwd, capture_output=True, text=True, timeout=180)
                    if r.returncode != 0:
                        msg = (r.stderr or r.stdout or f"exit {r.returncode}").strip()
                        print(f"[ERR] {name} build failed: {msg[:500]}", flush=True)
                        failures[name] = {"stage": "build", "command": build_cmd, "error": msg[:1000]}
                        continue
                except (OSError, subprocess.SubprocessError) as e:
                    print(f"[ERR] {name} build failed: {e}", flush=True)
                    failures[name] = {"stage": "build", "command": build_cmd, "error": str(e)}
                    continue
            targets.append((name, run_cmd, runs))

        for name, cmd, runs in targets:
            try:
                med, samples = run_bench(name, cmd, runs=runs)
                results[name] = med
                raw_samples[name] = samples
            except Exception as e:
                print(f"[ERR] {name}: {e}", flush=True)
                failures[name] = {"stage": "run", "command": cmd, "error": str(e)[:1000]}

    # Compute display rankings (only rank languages that have a value for each key; non-WyRand omitted from rand)
    langs = list(results.keys())
    ranks = {l: {} for l in langs}
    for k in BENCH_KEYS:
        present = [l for l in langs if k in results[l]]
        ordered = sorted(present, key=lambda l: results[l][k])
        for idx, l in enumerate(ordered, 1):
            ranks[l][k] = idx
    summary = []
    for l in langs:
        present_keys = [k for k in BENCH_KEYS if k in ranks[l]]
        avg_r = sum(ranks[l][k] for k in present_keys) / len(present_keys) if present_keys else 999.0
        total_ms = sum(results[l][k] for k in present_keys)
        summary.append((avg_r, total_ms, l))
    summary.sort()

    print("\n" + "=" * 115)
    print(f"20-LANGUAGE NEW STDLIB MODULES RANKING ({len(langs)} languages verified)")
    print("=" * 115)
    print(f"{'Rank':<5} {'Language':<14} {'AvgRk':>6} {'TotalMs':>9} | {'SHA256':>7} {'MD5':>7} {'HMAC':>7} {'B64Enc':>7} {'B64Dec':>7} {'HexED':>7} {'Rand':>7} {'Time':>7} {'Path':>7}")
    print("-" * 115)
    for pos, (avg_r, tot, l) in enumerate(summary, 1):
        r = results[l]
        rk = ranks[l]
        rand_cell = f"#{rk['rand']:<2}{r['rand']:4.1f}" if "rand" in r else "    n/a"
        print(
            f"#{pos:<4} {l:<14} {avg_r:6.2f} {tot:9.2f} | "
            f"#{rk['sha256']:<2}{r['sha256']:4.1f} #{rk['md5']:<2}{r['md5']:4.1f} #{rk['hmac']:<2}{r['hmac']:4.1f} "
            f"#{rk['b64_enc']:<2}{r['b64_enc']:4.1f} #{rk['b64_dec']:<2}{r['b64_dec']:4.1f} #{rk['hex_ed']:<2}{r['hex_ed']:4.1f} "
            f"{rand_cell} #{rk['time']:<2}{r['time']:4.1f} #{rk['path']:<2}{r['path']:4.1f}"
        )

    payload = {
        "host": bench_tools.host_info(),
        "luma_commit": bench_tools.git_commit(ROOT),
        "versions": versions,
        "results_ms": results,
        "samples_ms": raw_samples,
        "skipped": skipped,
        "failures": failures,
        "expected": {
            "sha256": EXPECTED_SHA,
            "md5": EXPECTED_MD5,
            "hmac": EXPECTED_HMAC,
            "b64_enc": EXPECTED_B64E_SUM,
            "b64_dec": EXPECTED_B64D_SUM,
            "hex_ed": EXPECTED_HEX_SUM,
            "rand_wyrand": EXPECTED_WYRAND,
            "time": EXPECTED_TIME_OK,
            "path": EXPECTED_PATH_SUM,
            "content_checksums": vs.STDLIB_CONTENT_CHECKSUMS,
        },
    }
    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(payload, indent=2) + "\n")
        print(f"\nSaved -> {args.output}")
    else:
        print("\nNote: pass --output PATH to write JSON results (tracked results_stdlib_20langs.json left unchanged).")

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
