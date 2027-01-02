#!/usr/bin/env python3
"""Verify ARM64 production runtime operations preserve caller f64 registers (d8..d19).

Regression test for GHSA-6pc4-63qm-h78q:
1. Exact encrypt/decrypt repro holding 4.5 across ChaCha20-Poly1305 and adding 0.25 -> 4.75.
2. RFC 8439 Section 2.8.2 ChaCha20-Poly1305 test vector + 65B, 300B, 600B paths.
3. Every production runtime operation (ops 0..95) called with 12 live f64 locals (d8..d19,
   covering all AAPCS64 d8..d15 and Luma extended d16..d19 callee-saved FP registers),
   including a live TLS 1.3 handshake/send/recv roundtrip.

Usage: prod_ext_fp_regs.py LUMA [--target TARGET] [--runner CMD...]
"""
import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path

RFC8439_TAG_CT_HEX = (
    "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6"
    "3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36"
    "92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
    "3ff4def08e4b7a9de576d26586cec64b6116"
    "1ae10b594f09e26a7e902ecbd0600691"
)

REPRO_ENC_SRC = """
import * as crypto from "crypto";

function run(start: f64): i64 {
    let key: u8[32] = [0; 32];
    let iv: u8[12] = [0; 12];
    let aad: u8[1] = [0; 1];
    let msg: u8[5] = [0; 5];
    let sealed: u8[21] = [0; 21];
    let total = start;
    total += 0.5;
    const n = crypto.chacha20Poly1305Encrypt(key, iv, aad, msg, sealed);
    total += 0.25;
    println(n);
    println(total);
    return 0;
}

function main() {
    run(4.0);
}
"""

REPRO_DEC_SRC = """
import * as crypto from "crypto";

function run(start: f64): i64 {
    let key: u8[32] = [0; 32];
    let iv: u8[12] = [0; 12];
    let aad: u8[1] = [0; 1];
    let msg: u8[5] = [0; 5];
    let sealed: u8[21] = [0; 21];
    let out: u8[5] = [0; 5];
    crypto.chacha20Poly1305Encrypt(key, iv, aad, msg, sealed);
    let total = start;
    total += 0.5;
    const n = crypto.chacha20Poly1305Decrypt(key, iv, aad, sealed, out);
    total += 0.25;
    println(n);
    println(total);
    return 0;
}

function main() {
    run(4.0);
}
"""

ALL_OPS_SRC = r"""
import * as crypto from "crypto";
import * as gzip from "gzip";
import * as net from "net";
import * as tls from "tls";
import * as uuid from "uuid";
import * as bytes from "bytes";
import * as bits from "bits";
import * as time from "time";
import * as encoding from "encoding";
import * as os from "os";

function hexBytes(buf: u8[], n: i64): str {
    let sb = StringBuilder.new();
    const h = "0123456789abcdef";
    for (let i: i64 = 0; i < n; i += 1) {
        const b = buf[i] as i64;
        sb.appendByte(h[(b >> 4) & 15]);
        sb.appendByte(h[b & 15]);
    }
    return sb.toString();
}

function checkFloats(name: str, s: f64,
                     f0: f64, f1: f64, f2: f64, f3: f64,
                     f4: f64, f5: f64, f6: f64, f7: f64,
                     f8: f64, f9: f64, f10: f64, f11: f64): i64 {
    let bad: i64 = 0;
    if (f0  != s + 1.125)  { bad += 1; }
    if (f1  != s + 2.25)   { bad += 1; }
    if (f2  != s + 3.375)  { bad += 1; }
    if (f3  != s + 4.5)    { bad += 1; }
    if (f4  != s + 5.625)  { bad += 1; }
    if (f5  != s + 6.75)   { bad += 1; }
    if (f6  != s + 7.875)  { bad += 1; }
    if (f7  != s + 8.125)  { bad += 1; }
    if (f8  != s + 9.25)   { bad += 1; }
    if (f9  != s + 10.375) { bad += 1; }
    if (f10 != s + 11.5)   { bad += 1; }
    if (f11 != s + 12.625) { bad += 1; }
    if (bad > 0) {
        println("CLOBBER " + name);
        return 1;
    }
    return 0;
}

// RFC 8439 Section 2.8.2 test vector + multi-size ChaCha20-Poly1305 paths (5B, 65B, 300B, 600B)
function testChaChaVectors(s: f64): i64 {
    let f0 = s + 1.125; let f1 = s + 2.25;  let f2 = s + 3.375; let f3 = s + 4.5;
    let f4 = s + 5.625; let f5 = s + 6.75;  let f6 = s + 7.875; let f7 = s + 8.125;
    let f8 = s + 9.25;  let f9 = s + 10.375; let f10 = s + 11.5; let f11 = s + 12.625;

    let key: u8[32] = [
        0x80,0x81,0x82,0x83,0x84,0x85,0x86,0x87,0x88,0x89,0x8a,0x8b,0x8c,0x8d,0x8e,0x8f,
        0x90,0x91,0x92,0x93,0x94,0x95,0x96,0x97,0x98,0x99,0x9a,0x9b,0x9c,0x9d,0x9e,0x9f
    ];
    let iv: u8[12] = [
        0x07,0x00,0x00,0x00,0x40,0x41,0x42,0x43,0x44,0x45,0x46,0x47
    ];
    let aad: u8[12] = [
        0x50,0x51,0x52,0x53,0xc0,0xc1,0xc2,0xc3,0xc4,0xc5,0xc6,0xc7
    ];
    const ptStr = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
    let pt: u8[114] = [0; 114];
    for (let i = 0; i < 114; i += 1) { pt[i] = ptStr[i]; }
    let sealed: u8[130] = [0; 130];
    let plain: u8[114] = [0; 114];

    const en = crypto.chacha20Poly1305Encrypt(key, iv, aad, pt, sealed);
    let err = checkFloats("chacha_rfc_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (en != 130) { println("BAD_EN"); err += 1; }
    println("RFC8439:" + hexBytes(sealed, 130));

    const dn = crypto.chacha20Poly1305Decrypt(key, iv, aad, sealed, plain);
    err += checkFloats("chacha_rfc_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (dn != 114) { println("BAD_DN"); err += 1; }
    for (let i = 0; i < 114; i += 1) {
        if (plain[i] != pt[i]) { println("BAD_PT"); err += 1; break; }
    }

    // Exercise 4-block NEON (300B) and stitched ChaCha20+Poly1305 (600B >= 512B) paths
    let m300: u8[300] = [0; 300];
    let c300: u8[316] = [0; 316];
    let p300: u8[300] = [0; 300];
    for (let i = 0; i < 300; i += 1) { m300[i] = ((i * 13 + 7) & 255) as u8; }
    const n300 = crypto.chacha20Poly1305Encrypt(key, iv, aad, m300, c300);
    err += checkFloats("chacha_300_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const d300 = crypto.chacha20Poly1305Decrypt(key, iv, aad, c300, p300);
    err += checkFloats("chacha_300_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (n300 != 316 || d300 != 300 || !bytes.equal(m300, p300)) { println("BAD_300"); err += 1; }

    let m600: u8[600] = [0; 600];
    let c600: u8[616] = [0; 616];
    let p600: u8[600] = [0; 600];
    for (let i = 0; i < 600; i += 1) { m600[i] = ((i * 29 + 3) & 255) as u8; }
    const n600 = crypto.chacha20Poly1305Encrypt(key, iv, aad, m600, c600);
    err += checkFloats("chacha_600_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const d600 = crypto.chacha20Poly1305Decrypt(key, iv, aad, c600, p600);
    err += checkFloats("chacha_600_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (n600 != 616 || d600 != 600 || !bytes.equal(m600, p600)) { println("BAD_600"); err += 1; }

    // Boundary payload sizes (0B, 1B, 63B, 64B, 65B, 255B, 256B, 512B) + invalid auth tag path
    const bSizes: i64[8] = [0, 1, 63, 64, 65, 255, 256, 512];
    for (let bi = 0; bi < 8; bi += 1) {
        const sz = bSizes[bi];
        let bp = Vec<u8>.new();
        let bc = Vec<u8>.new();
        let bo = Vec<u8>.new();
        for (let i = 0; i < sz; i += 1) { bp.push(((i * 17 + sz) & 255) as u8); }
        for (let i = 0; i < sz + 16; i += 1) { bc.push(0); }
        for (let i = 0; i < sz; i += 1) { bo.push(0); }
        const ben = crypto.chacha20Poly1305Encrypt(key, iv, aad, bp, bc);
        err += checkFloats("chacha_bnd_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        const bdn = crypto.chacha20Poly1305Decrypt(key, iv, aad, bc, bo);
        err += checkFloats("chacha_bnd_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        if (ben != sz + 16 || bdn != sz) { println("BAD_BND"); err += 1; }
        bc[sz + 15] = (bc[sz + 15] ^ 0x01) as u8;
        const bbad = crypto.chacha20Poly1305Decrypt(key, iv, aad, bc, bo);
        err += checkFloats("chacha_bnd_badtag", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        if (bbad != -1) { println("BAD_TAG_ACCEPT"); err += 1; }
    }
    return err;
}

// Ops 0..19: hashes, KDFs, AEAD, ECC
function testCryptoOps(s: f64): i64 {
    let f0 = s + 1.125; let f1 = s + 2.25;  let f2 = s + 3.375; let f3 = s + 4.5;
    let f4 = s + 5.625; let f5 = s + 6.75;  let f6 = s + 7.875; let f7 = s + 8.125;
    let f8 = s + 9.25;  let f9 = s + 10.375; let f10 = s + 11.5; let f11 = s + 12.625;
    let err: i64 = 0;

    crypto.sha1("abc");
    err += checkFloats("op0_sha1", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.sha384("abc");
    err += checkFloats("op1_sha384", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.sha512("abc");
    err += checkFloats("op2_sha512", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.hmacSha384("key", "msg");
    err += checkFloats("op3_hmac384", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.hmacSha512("key", "msg");
    err += checkFloats("op4_hmac512", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const prk = crypto.hkdfExtract("salt", "ikm");
    err += checkFloats("op5_hkdfExt", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.hkdfExpand(prk, "info", 32);
    err += checkFloats("op6_hkdfExp", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    let k16: u8[16] = [1; 16];
    let k32: u8[32] = [2; 32];
    let iv12: u8[12] = [3; 12];
    let iv16: u8[16] = [4; 16];
    let aad: u8[8] = [5; 8];
    let msg: u8[256] = [6; 256];
    let ct: u8[288] = [0; 288];
    let pt: u8[288] = [0; 288];

    crypto.aes128GcmEncrypt(k16, iv12, aad, msg, ct);
    err += checkFloats("op7_aes128gcm_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    let ct272: u8[272] = [0; 272];
    bytes.copy(ct272, ct, 272);
    crypto.aes128GcmDecrypt(k16, iv12, aad, ct272, pt);
    err += checkFloats("op8_aes128gcm_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    crypto.aes256GcmEncrypt(k32, iv12, aad, msg, ct);
    err += checkFloats("op9_aes256gcm_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.copy(ct272, ct, 272);
    crypto.aes256GcmDecrypt(k32, iv12, aad, ct272, pt);
    err += checkFloats("op10_aes256gcm_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    crypto.chacha20Poly1305Encrypt(k32, iv12, aad, msg, ct);
    err += checkFloats("op11_chacha_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.copy(ct272, ct, 272);
    crypto.chacha20Poly1305Decrypt(k32, iv12, aad, ct272, pt);
    err += checkFloats("op12_chacha_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    let pub1: u8[32] = [0; 32];
    let sh1: u8[32] = [0; 32];
    crypto.x25519Public(k32, pub1);
    err += checkFloats("op13_x25519_pub", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.x25519Shared(k32, pub1, sh1);
    err += checkFloats("op14_x25519_sh", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    let edpub: u8[32] = [0; 32];
    let edsig: u8[64] = [0; 64];
    crypto.ed25519Public(k32, edpub);
    err += checkFloats("op15_ed_pub", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.ed25519Sign(k32, aad, edsig);
    err += checkFloats("op16_ed_sign", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.ed25519Verify(edpub, aad, edsig);
    err += checkFloats("op17_ed_ver", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    let p256pub: u8[65] = [0; 65];
    let p256sh: u8[32] = [0; 32];
    crypto.p256Public(k32, p256pub);
    err += checkFloats("op18_p256_pub", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.p256Shared(k32, p256pub, p256sh);
    err += checkFloats("op19_p256_sh", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    // Ops 57..68: sha3, blake2b, pbkdf2, hmac-sha1/md5, aes ctr/cbc
    crypto.sha3_256("abc");
    err += checkFloats("op57_sha3_256", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.sha3_512("abc");
    err += checkFloats("op58_sha3_512", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.blake2b("abc");
    err += checkFloats("op59_blake2b", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.pbkdf2Sha256("pass", "salt", 10, 32);
    err += checkFloats("op60_pbkdf2", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.hmacSha1("key", "msg");
    err += checkFloats("op61_hmacSha1", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.hmacMd5("key", "msg");
    err += checkFloats("op62_hmacMd5", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    crypto.aes128CtrXor(k16, iv16, msg, 256, ct);
    err += checkFloats("op63_aes128ctr", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.aes256CtrXor(k32, iv16, msg, 256, ct);
    err += checkFloats("op64_aes256ctr", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const cn1 = crypto.aes128CbcEncrypt(k16, iv16, msg, 32, ct);
    err += checkFloats("op65_aes128cbc_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.aes128CbcDecrypt(k16, iv16, ct, cn1, pt);
    err += checkFloats("op66_aes128cbc_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const cn2 = crypto.aes256CbcEncrypt(k32, iv16, msg, 32, ct);
    err += checkFloats("op67_aes256cbc_enc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    crypto.aes256CbcDecrypt(k32, iv16, ct, cn2, pt);
    err += checkFloats("op68_aes256cbc_dec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    return err;
}

// Ops 20..24 (gzip), 47..56 (uuid), 69..95 (bytes, bits, time, encoding)
function testUtilityOps(s: f64): i64 {
    let f0 = s + 1.125; let f1 = s + 2.25;  let f2 = s + 3.375; let f3 = s + 4.5;
    let f4 = s + 5.625; let f5 = s + 6.75;  let f6 = s + 7.875; let f7 = s + 8.125;
    let f8 = s + 9.25;  let f9 = s + 10.375; let f10 = s + 11.5; let f11 = s + 12.625;
    let err: i64 = 0;

    let raw: u8[64] = [65; 64];
    let gz: u8[128] = [0; 128];
    let back: u8[128] = [0; 128];
    const gn = gzip.compress(raw, gz);
    err += checkFloats("op20_gz_comp", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    let gzSlice = Vec<u8>.new();
    for (let i = 0; i < gn; i += 1) { gzSlice.push(gz[i]); }
    gzip.decompress(gzSlice, back);
    err += checkFloats("op21_gz_decomp", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const dn = gzip.deflate(raw, gz);
    err += checkFloats("op22_gz_defl", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    let dfSlice = Vec<u8>.new();
    for (let i = 0; i < dn; i += 1) { dfSlice.push(gz[i]); }
    gzip.inflate(dfSlice, back);
    err += checkFloats("op23_gz_infl", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    gzip.crc32(raw);
    err += checkFloats("op24_gz_crc32", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    const u4 = uuid.v4();
    err += checkFloats("op47_uuid_v4", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.v7();
    err += checkFloats("op48_uuid_v7", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const unil = uuid.nil();
    err += checkFloats("op49_uuid_nil", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.isValid(u4);
    err += checkFloats("op50_uuid_valid", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.version(u4);
    err += checkFloats("op51_uuid_ver", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.variant(u4);
    err += checkFloats("op52_uuid_var", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.v3(unil, "example.com");
    err += checkFloats("op53_uuid_v3", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.v5(unil, "example.com");
    err += checkFloats("op54_uuid_v5", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    let ub: u8[16] = [0; 16];
    uuid.toBytes(u4, ub);
    err += checkFloats("op55_uuid_to", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    uuid.fromBytes(ub);
    err += checkFloats("op56_uuid_from", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    let b1: u8[64] = [0; 64];
    let b2: u8[64] = [0; 64];
    bytes.copy(b1, raw, 64);
    err += checkFloats("op69_bytes_copy", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.fill(b2, 65, 64);
    err += checkFloats("op70_bytes_fill", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.compare(b1, b2);
    err += checkFloats("op71_bytes_cmp", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.equal(b1, b2);
    err += checkFloats("op72_bytes_eq", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bytes.findByte(b1, 65, 64);
    err += checkFloats("op73_bytes_find", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    const v: u64 = 0x123456789abcdef0;
    bits.popcount(v);
    err += checkFloats("op74_popcnt", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.clz(v);
    err += checkFloats("op75_clz", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.ctz(v);
    err += checkFloats("op76_ctz", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.width(v);
    err += checkFloats("op77_width", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.rotl(v, 7);
    err += checkFloats("op78_rotl", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.rotr(v, 7);
    err += checkFloats("op79_rotr", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.bswap(v);
    err += checkFloats("op80_bswap", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.bitReverse(v);
    err += checkFloats("op81_bitrev", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    bits.isPow2(v);
    err += checkFloats("op82_ispow2", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    const ts: i64 = 1700000000;
    time.iso8601(ts);
    err += checkFloats("op83_iso", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.year(ts);
    err += checkFloats("op84_year", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.month(ts);
    err += checkFloats("op85_month", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.day(ts);
    err += checkFloats("op86_day", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.hour(ts);
    err += checkFloats("op87_hour", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.minute(ts);
    err += checkFloats("op88_min", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.second(ts);
    err += checkFloats("op89_sec", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.weekday(ts);
    err += checkFloats("op90_wday", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.yearDay(ts);
    err += checkFloats("op91_yday", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    time.daysFromCivil(2027, 1, 2);
    err += checkFloats("op92_civil", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    encoding.base64UrlEncode("hello world");
    err += checkFloats("op93_b64u", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    encoding.base32Encode("hello world");
    err += checkFloats("op94_b32", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    encoding.urlEncode("hello world!");
    err += checkFloats("op95_url", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    return err;
}

// Ops 25..46: DNS, IPv6, TLS/DTLS (both real sockets and non-blocking error paths)
function testNetTlsOps(s: f64): i64 {
    let f0 = s + 1.125; let f1 = s + 2.25;  let f2 = s + 3.375; let f3 = s + 4.5;
    let f4 = s + 5.625; let f5 = s + 6.75;  let f6 = s + 7.875; let f7 = s + 8.125;
    let f8 = s + 9.25;  let f9 = s + 10.375; let f10 = s + 11.5; let f11 = s + 12.625;
    let err: i64 = 0;

    net.resolve("localhost");
    err += checkFloats("op25_res", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    net.resolve6("localhost");
    err += checkFloats("op26_res6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    const l6 = net.tcpListen6("::1", 0);
    err += checkFloats("op27_listen6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (l6 >= 0) { net.close(l6); }
    const c6 = net.tcpConnect6("::1", 1);
    err += checkFloats("op28_conn6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (c6 >= 0) { net.close(c6); }

    const u6 = net.udpBind6("::1", 0);
    err += checkFloats("op29_udp6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    let pkt: u8[8] = [1, 2, 3, 4, 5, 6, 7, 8];
    net.udpSendTo6(-1, pkt, 8, "::1", 1);
    err += checkFloats("op30_usend6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    net.udpRecvFrom6(-1, pkt);
    err += checkFloats("op31_urecv6", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (u6 >= 0) { net.close(u6); }

    const tc = tls.connect("127.0.0.1", 1);
    err += checkFloats("op32_tconn", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (tc >= 0) { tls.close(tc); }
    const tcv = tls.connectVersion("127.0.0.1", 1, 0x0304, 0x0304);
    err += checkFloats("op33_tconnv", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (tcv >= 0) { tls.close(tcv); }

    const tl = tls.listen("127.0.0.1", 0, "", "");
    err += checkFloats("op34_tlist", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (tl >= 0) { tls.close(tl); }
    const tlv = tls.listenVersion("127.0.0.1", 0, "", "", 0x0304, 0x0304);
    err += checkFloats("op35_tlistv", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (tlv >= 0) { tls.close(tlv); }

    tls.accept(-1);
    err += checkFloats("op36_tacc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.send(-1, "hi");
    err += checkFloats("op37_tsend", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.sendBytes(-1, pkt, 8);
    err += checkFloats("op38_tsendb", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.recv(-1, 16);
    err += checkFloats("op39_trecv", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.recvBytes(-1, pkt);
    err += checkFloats("op40_trecvb", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.protocolVersion(-1);
    err += checkFloats("op41_tver", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.close(-1);
    err += checkFloats("op42_tclose", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);

    const dc = tls.dtlsConnect("", 0, 0xFEFC, 0xFEFC);
    err += checkFloats("op43_dconn", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (dc >= 0) { tls.close(dc); }
    const dl = tls.dtlsListen("127.0.0.1", 0, "", "", 0xFEFC, 0xFEFC);
    err += checkFloats("op44_dlist", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (dl >= 0) { tls.close(dl); }
    tls.dtlsAccept(-1);
    err += checkFloats("op45_dacc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.wrapFd(-1, 0, "127.0.0.1", "", 0x0304, 0x0304);
    err += checkFloats("op46_twrap", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    return err;
}

// Live TLS 1.3 record encrypt/decrypt (exercises tls_record.s AEAD paths with d8..d19 live)
function testLiveTls(s: f64): i64 {
    let f0 = s + 1.125; let f1 = s + 2.25;  let f2 = s + 3.375; let f3 = s + 4.5;
    let f4 = s + 5.625; let f5 = s + 6.75;  let f6 = s + 7.875; let f7 = s + 8.125;
    let f8 = s + 9.25;  let f9 = s + 10.375; let f10 = s + 11.5; let f11 = s + 12.625;
    let err: i64 = 0;

    let port: i64 = 19640 + (os.pid() % 500);
    let srv: i64 = -1;
    for (let k = 0; k < 20; k += 1) {
        srv = tls.listen("127.0.0.1", port + k, "", "");
        if (srv >= 0) { port = port + k; break; }
    }
    err += checkFloats("tls_live_listen", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (srv < 0) { println("TLS_LISTEN_FAIL"); return err + 1; }

    const pid = os.fork();
    if (pid == 0) {
        tls.close(srv);
        const c = tls.connect("127.0.0.1", port);
        if (c < 0) { os.exit(2); }
        let ce = checkFloats("tls_cli_conn", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        tls.send(c, "HELLO_TLS13");
        ce += checkFloats("tls_cli_send", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        const rep = tls.recv(c, 64);
        ce += checkFloats("tls_cli_recv", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        const ver = tls.protocolVersion(c);
        ce += checkFloats("tls_cli_ver", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        if (rep == "WORLD_TLS13" && ver == 0x0304 && ce == 0) {
            tls.send(c, "CLIENT_OK");
        } else {
            tls.send(c, "CLIENT_BAD");
        }
        tls.close(c);
        ce += checkFloats("tls_cli_close", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
        if (rep != "WORLD_TLS13" || ver != 0x0304 || ce != 0) { os.exit(3); }
        os.exit(0);
    }

    const sc = tls.accept(srv);
    err += checkFloats("tls_srv_acc", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    if (sc < 0) { tls.close(srv); return err + 1; }
    const req = tls.recv(sc, 64);
    err += checkFloats("tls_srv_recv", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.send(sc, "WORLD_TLS13");
    err += checkFloats("tls_srv_send", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    const ack = tls.recv(sc, 64);
    err += checkFloats("tls_srv_ack", s, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11);
    tls.close(sc);
    tls.close(srv);
    if (req != "HELLO_TLS13" || ack != "CLIENT_OK") { println("TLS_LIVE_BAD"); err += 1; }
    return err;
}

function main(): i64 {
    let err: i64 = 0;
    err += testChaChaVectors(100.0);
    err += testCryptoOps(200.0);
    err += testUtilityOps(300.0);
    err += testNetTlsOps(400.0);
    err += testLiveTls(500.0);
    if (err != 0) {
        println("FAIL");
        return 1;
    }
    println("ALL_96_OPS_OK");
    return 0;
}
"""


def run_case(luma, target, runner, td, name, src, expected_lines, flags):
    lm = Path(td, f"{name}.lm")
    exe = Path(td, f"{name}_{len(flags)}")
    lm.write_text(src, encoding="utf-8")
    cmd = [luma, "build", *flags, str(lm), "-o", str(exe)]
    if target:
        cmd.extend(["--target", target])
    b = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if b.returncode != 0:
        sys.exit(f"prod_ext_fp_regs: compile failed ({name}, {flags}):\n{b.stdout}{b.stderr}")
    r = subprocess.run([*runner, str(exe)], capture_output=True, text=True, timeout=60)
    lines = r.stdout.splitlines()
    if r.returncode != 0 or lines != expected_lines:
        sys.exit(
            f"prod_ext_fp_regs: FAIL ({name}, target={target or 'host'}, flags={flags})\n"
            f"  rc={r.returncode}\n  expected={expected_lines!r}\n  got={lines!r}\n  stderr={r.stderr!r}"
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", help="Path to luma compiler binary")
    parser.add_argument("--target", help="Cross-compilation target")
    parser.add_argument("--runner", nargs=argparse.REMAINDER, default=[],
                        help="Optional runner command prefix (e.g. qemu-aarch64)")
    args = parser.parse_args()
    luma = str(Path(args.luma).resolve())

    with tempfile.TemporaryDirectory(prefix="luma-prod-fp-") as td:
        for flags in ([], ["--release"]):
            run_case(luma, args.target, args.runner, td, "repro_enc", REPRO_ENC_SRC, ["21", "4.75"], flags)
            run_case(luma, args.target, args.runner, td, "repro_dec", REPRO_DEC_SRC, ["5", "4.75"], flags)
            run_case(
                luma, args.target, args.runner, td, "all_ops", ALL_OPS_SRC,
                [f"RFC8439:{RFC8439_TAG_CT_HEX}", "ALL_96_OPS_OK"], flags,
            )
    print(f"prod_ext_fp_regs: PASS (enc/dec repro, RFC 8439 vectors, all 96 ops + TLS 1.3 with d8..d19 live, debug and release, target={args.target or 'host'})")


if __name__ == "__main__":
    main()
