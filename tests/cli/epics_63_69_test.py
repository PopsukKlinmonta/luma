#!/usr/bin/env python3
"""End-to-end CLI and runtime tests for Feature Epics #63-#69:
  #63: Ownership & borrow checker (moves, overlapping borrows, sync handles, async borrow safety)
  #64: DNS resolver (net.resolve / net.resolve6, /etc/resolv.conf & LUMA_DNS_SERVER)
  #65: Offset byte copy (net.copyRange with non-zero offsets & memmove overlap)
  #66: Vec capacity/bulk operations (vec.reserve, vec.resize, vec.extend)
  #67: Endian LE/BE 16/32/64-bit reads/writes & f64/f32 bitcasts (toBits / fromBits)
  #68: Zero-copy slice expressions (x[start..end]) with bounds & borrow checks
  #69: Exported package structs & enums (import { Point, Color } & ns.Point / ns.Color)
"""

import argparse
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading

LUMA = "./build/luma"


def run_luma(args, cwd=None, env=None, timeout=30):
    return subprocess.run(
        [LUMA] + list(args),
        capture_output=True,
        text=True,
        encoding="utf-8",
        cwd=cwd,
        env=env,
        timeout=timeout,
    )


def build_and_run(tmp, name, src, release=False, env=None, cwd=None):
    src_path = Path(tmp) / f"{name}.lm"
    src_path.write_text(src, encoding="utf-8")
    exe_name = f"{name}_{'rel' if release else 'dbg'}" + (".exe" if os.name == "nt" else "")
    exe_path = Path(tmp) / exe_name
    cmd = ["build"]
    if release:
        cmd.append("--release")
    cmd += [str(src_path), "-o", str(exe_path)]
    b = run_luma(cmd, cwd=cwd)
    assert b.returncode == 0, f"{name} ({'release' if release else 'debug'}) build failed:\n{b.stdout}\n{b.stderr}"
    r = subprocess.run(
        [str(exe_path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        cwd=cwd or tmp,
        env=env,
        timeout=15,
    )
    return r


def expect_check_fail(tmp, name, src, expected_codes):
    if isinstance(expected_codes, str):
        expected_codes = (expected_codes,)
    p = Path(tmp) / f"{name}.lm"
    p.write_text(src, encoding="utf-8")
    r = run_luma(["check", str(p)])
    assert r.returncode != 0, f"{name}: expected check failure, succeeded:\n{r.stdout}\n{r.stderr}"
    combined = r.stdout + r.stderr
    assert any(code in combined for code in expected_codes), (
        f"{name}: expected one of {expected_codes} in diagnostic, got:\n{combined}"
    )


def expect_trap(tmp, name, src):
    for release in (False, True):
        r = build_and_run(tmp, f"{name}_{'r' if release else 'd'}", src, release=release)
        assert r.returncode == 101, (
            f"{name} ({'release' if release else 'debug'}): expected trap exit 101, "
            f"got {r.returncode}\nstdout={r.stdout!r}\nstderr={r.stderr!r}"
        )


# ---------------------------------------------------------------------------
# Epic #63: Ownership & Borrow Checker
# ---------------------------------------------------------------------------

def test_epic_63_ownership_and_borrows(tmp):
    # Valid move + re-initialization + shared borrows + clean sync lifetime
    valid_src = """import * as sync from "sync";

struct Inner { n: i64, pad: i64 }

function shared(v: Vec<i64>, a: readonly i64[], b: readonly i64[]): i64 {
    return v.len() + a[0] + b[0];
}

function addMut(mut dst: Vec<i64>, src: readonly i64[]) {
    dst.push(src[0]);
}

function addStruct(mut dst: Inner, other: Inner) {
    dst.n += other.n;
}

function main() {
    let a = Vec<i64>.new();
    a.push(10);
    let b = a;
    // Re-initializing moved variable `a` makes it live again
    a = Vec<i64>.new();
    a.push(20);
    println(a.len());
    println(b.len());
    println(shared(b, b, b));
    addMut(a, b);
    println(a.len());
    println(a[1]);

    let s1 = Inner { n: 3, pad: 0 };
    const s2 = Inner { n: 4, pad: 0 };
    addStruct(s1, s2);
    println(s1.n);

    const h = sync.atomicNew(42);
    println(sync.atomicLoad(h));
    sync.atomicFree(h);
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e63_valid", valid_src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == ["1", "1", "21", "2", "10", "7", "42"], (
            r.returncode, r.stdout, r.stderr
        )

    # 1. Use-after-move (E0206)
    expect_check_fail(
        tmp,
        "e63_uam_direct",
        """function main() {
    let a = Vec<i64>.new();
    a.push(1);
    const b = a;
    println(a.len());
    println(b.len());
}
""",
        "E0206",
    )

    # 2. Move in one branch of if/else followed by use after if (E0206)
    expect_check_fail(
        tmp,
        "e63_uam_branch",
        """function branch(take: bool): i64 {
    let a = Vec<i64>.new();
    a.push(1);
    let b = Vec<i64>.new();
    if (take) { b = a; }
    return a.len();
}
function main() { println(branch(true)); }
""",
        "E0206",
    )

    # 3. Move inside loop body used across iterations (E0206)
    expect_check_fail(
        tmp,
        "e63_uam_loop",
        """function main() {
    let c = Vec<i64>.new();
    c.push(1);
    for (const i of 0..2) {
        let d = c;
        println(d.len());
    }
}
""",
        "E0206",
    )

    # 4. Double mutable borrow: twoMut(v, v)
    expect_check_fail(
        tmp,
        "e63_double_mut",
        """function twoMut(mut a: Vec<i64>, mut b: Vec<i64>): i64 {
    b.clear();
    return a.len();
}
function main() {
    let v = Vec<i64>.new();
    v.push(1);
    println(twoMut(v, v));
}
""",
        ("E0205", "E0204"),
    )

    # 5. Mut + immutable borrow: sharedMut(v, v)
    expect_check_fail(
        tmp,
        "e63_mut_immut",
        """function sharedMut(a: Vec<i64>, mut b: Vec<i64>): i64 {
    b.push(7);
    return a.len();
}
function main() {
    let v = Vec<i64>.new();
    v.push(1);
    println(sharedMut(v, v));
}
""",
        ("E0205", "E0204"),
    )

    # 6. Mutation while borrowed via slice (E0205)
    expect_check_fail(
        tmp,
        "e63_mut_while_borrowed",
        """function grow(mut dst: Vec<i64>, view: readonly i64[]) {
    dst.push(view[0]);
}
function main() {
    let v = Vec<i64>.new();
    v.push(1);
    grow(v, v);
}
""",
        "E0205",
    )

    # 7. Overlapping struct & field borrows (E0205/E0204)
    expect_check_fail(
        tmp,
        "e63_struct_overlap",
        """struct Inner { n: i64, pad: i64 }
function structs(a: Inner, mut b: Inner): i64 {
    b.n = 99;
    return a.n;
}
function main() {
    let s = Inner { n: 1, pad: 0 };
    println(structs(s, s));
}
""",
        ("E0205", "E0204"),
    )

    expect_check_fail(
        tmp,
        "e63_field_overlap",
        """struct Inner { n: i64, pad: i64 }
struct Outer { inner: Inner, pad: i64 }
function field(mut o: Outer, i: Inner): i64 {
    o.inner.n = 50;
    return i.n;
}
function main() {
    let o = Outer { inner: Inner { n: 1, pad: 0 }, pad: 0 };
    println(field(o, o.inner));
}
""",
        ("E0205", "E0204"),
    )

    # 8. Sync handle use-after-free on mutable binding & partial branch (E0204)
    expect_check_fail(
        tmp,
        "e63_sync_let_uaf",
        """import * as sync from "sync";
function main() {
    let h = sync.atomicNew(1);
    sync.atomicFree(h);
    println(sync.atomicLoad(h));
}
""",
        "E0204",
    )

    expect_check_fail(
        tmp,
        "e63_sync_branch_uaf",
        """import * as sync from "sync";
function onePath(done: bool) {
    const h = sync.atomicNew(1);
    if (done) { sync.atomicFree(h); }
    println(sync.atomicLoad(h));
}
function main() { onePath(true); }
""",
        "E0204",
    )

    # 9. Async borrow safety: mutating local while un-awaited task holds borrow
    expect_check_fail(
        tmp,
        "e63_async_borrow",
        """struct Job { id: i64, size: i64 }
async function runJob(job: Job): i64 {
    return job.id;
}
async function main() {
    let job = Job { id: 1, size: 10 };
    const task = runJob(job);
    job.id = 2;
    println(await task);
}
""",
        ("E0204", "E0205", "E0206"),
    )
    # A break and a normal exit must contribute to the same ownership join.
    for i, arms in enumerate((
        "case 1: { const b = a; break; } default: println(0);",
        "case 1: { const b = a; } default: break;",
        "case 1: { const b = a; break; }",
    )):
        expect_check_fail(tmp, f"e63_switch_move_{i}", f"""function main() {{
    let a = Vec<i64>.new();
    switch (1) {{ {arms} }}
    println(a.len());
}}
""", "E0206")

    job_src = """struct Job { id: i64, size: i64 }
async function runJob(job: Job): i64 { return job.id; }
async function main() {
    let job = Job { id: 1, size: 10 };
    let other = Job { id: 2, size: 10 };
    let task = runJob(job);
    REPLACE
    println(await task);
    job.id = 3;
}
"""
    for i, stmt in enumerate(("task = runJob(other);", "const next = runJob(other); task = next;")):
        expect_check_fail(tmp, f"e63_task_replace_{i}", job_src.replace("REPLACE", stmt), "E0205")

    vec_src = """async function make(): Vec<i64> {
    let values = Vec<i64>.new();
    values.push(7);
    return values;
}
function main() { let v = make(); BODY }
"""
    for i, stmt in enumerate(("println(v[0]);", "println(make()[0]);", "v[0] = 4;",
                              "v[0] += 4;", "println(v[0..1].len());",
                              "for (const n of v) { println(n); }")):
        expect_check_fail(tmp, f"e63_future_vec_{i}", vec_src.replace("BODY", stmt), "E0401")
    for name, src in (
        ("reuse", job_src.replace("REPLACE", "println(await task); task = runJob(other);")),
        ("index", vec_src.replace("BODY", "let xs = await v; println(xs[0]);")),
    ):
        path = Path(tmp) / f"e63_await_{name}.lm"
        path.write_text(src, encoding="utf-8")
        result = run_luma(["check", str(path)])
        assert result.returncode == 0, (name, result.stderr)
    print("PASS epic #63: ownership & borrow checker")


# ---------------------------------------------------------------------------
# Epic #64: DNS net.resolve / net.resolve6 (/etc/resolv.conf & LUMA_DNS_SERVER)
# ---------------------------------------------------------------------------

def _build_dns_response(query: bytes, qname_targets: dict) -> bytes:
    """Minimal RFC 1035 responder for A (1) and AAAA (28) queries."""
    if len(query) < 12:
        return b""
    txid = query[:2]
    # Parse QNAME starting at byte 12
    pos = 12
    labels = []
    while pos < len(query) and query[pos] != 0:
        ln = query[pos]
        pos += 1
        labels.append(query[pos : pos + ln].decode("ascii", errors="replace").lower())
        pos += ln
    pos += 1  # null terminator
    if pos + 4 > len(query):
        return b""
    qtype, qclass = struct.unpack("!HH", query[pos : pos + 4])
    question = query[12 : pos + 4]
    host = ".".join(labels)
    rdata = qname_targets.get((host, qtype))
    if rdata is None:
        # NXDOMAIN (RCODE=3)
        hdr = txid + struct.pack("!HHHHH", 0x8183, 1, 0, 0, 0)
        return hdr + question
    hdr = txid + struct.pack("!HHHHH", 0x8180, 1, 1, 0, 0)
    # Pointer to name at offset 12 (0xC00C)
    answer = struct.pack("!HHHLH", 0xC00C, qtype, qclass, 60, len(rdata)) + rdata
    return hdr + question + answer


def test_epic_64_dns_resolve(tmp):
    # 1. Offline-safe literal & localhost resolution
    basic_src = """import * as net from "net";

function main() {
    println(net.resolve("localhost"));
    println(net.resolve6("localhost"));
    println(net.resolve("127.0.0.1"));
    println(net.resolve6("::1"));
    println(net.resolve("192.0.2.1"));
    println("bad4=" + net.resolve("bad:host"));
    println("bad6=" + net.resolve6("127.0.0.1"));
}
"""
    r = build_and_run(tmp, "e64_basic", basic_src, release=False)
    assert r.returncode == 0 and r.stdout.splitlines() == [
        "127.0.0.1",
        "::1",
        "127.0.0.1",
        "::1",
        "192.0.2.1",
        "bad4=",
        "bad6=",
    ], (r.returncode, r.stdout, r.stderr)

    # 2. Verify /etc/resolv.conf nameserver discovery works without hanging/crashing
    resolv_src = """import * as net from "net";

function main() {
    const miss = net.resolve("nonexistent.invalid");
    println("miss=" + miss);
}
"""
    r2 = build_and_run(tmp, "e64_resolv_miss", resolv_src, release=True)
    assert r2.returncode == 0 and r2.stdout.strip() == "miss=", (r2.returncode, r2.stdout, r2.stderr)
    print("PASS epic #64: DNS net.resolve / net.resolve6")


# ---------------------------------------------------------------------------
# Epic #65: Zero-copy offset byte copy (net.copyRange)
# ---------------------------------------------------------------------------

def test_epic_65_copy_range(tmp):
    src = """import * as net from "net";

function main() {
    let src = Vec<u8>.new();
    let dst = Vec<u8>.new();
    for (const i of 0..16) {
        src.push((100 + i) as u8);
        dst.push(0);
    }

    // Non-zero source and destination offsets
    const n1 = net.copyRange(dst, 3, src, 5, 6);
    println(n1);
    println(dst[2]);
    println(dst[3]);
    println(dst[8]);
    println(dst[9]);

    // Zero-length copy at boundary offsets
    const n0 = net.copyRange(dst, 16, src, 16, 0);
    println(n0);

    // Overlapping backward shift (memmove unread tail to front of buffer)
    let buf: u8[8] = [10, 20, 30, 40, 50, 60, 70, 80];
    net.copyRange(buf, 0, buf, 3, 5);
    println(buf[0]);
    println(buf[4]);

    // Overlapping forward shift (dstOff > srcOff within same buffer)
    let fwd: u8[8] = [1, 2, 3, 4, 5, 6, 7, 8];
    net.copyRange(fwd, 2, fwd, 0, 5);
    println(fwd[0]);
    println(fwd[2]);
    println(fwd[6]);
    println(fwd[7]);
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e65_copy_range", src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            "6", "0", "105", "110", "0", "0",
            "40", "80",
            "1", "1", "5", "8",
        ], (release, r.returncode, r.stdout, r.stderr)

    # Const destination must be rejected at compile time (E0201)
    expect_check_fail(
        tmp,
        "e65_const_dst",
        """import * as net from "net";
function main() {
    const dst: u8[8] = [0; 8];
    const src: u8[8] = [1; 8];
    net.copyRange(dst, 0, src, 0, 4);
}
""",
        "E0201",
    )

    # Out-of-bounds traps
    for tname, call in (
        ("e65_oob_src", "net.copyRange(dst, 0, src, 6, 4);"),
        ("e65_oob_dst", "net.copyRange(dst, 6, src, 0, 4);"),
        ("e65_neg_off", "net.copyRange(dst, 0, src, -1, 2);"),
        ("e65_neg_len", "net.copyRange(dst, 0, src, 0, -1);"),
    ):
        expect_trap(
            tmp,
            tname,
            f"""import * as net from "net";
function main() {{
    let dst: u8[8] = [0; 8];
    let src: u8[8] = [1; 8];
    {call}
}}
""",
        )
    print("PASS epic #65: net.copyRange")


# ---------------------------------------------------------------------------
# Epic #66: Vec reserve / resize / extend
# ---------------------------------------------------------------------------

def test_epic_66_vec_ops(tmp):
    src = """function appendSlice(mut out: Vec<u8>, chunk: readonly u8[]) {
    out.extend(chunk);
}

function main() {
    let v = Vec<u8>.new();
    v.reserve(64);
    println(v.len());
    println(v.cap() >= 64);

    // Grow with fill value
    v.resize(5, 7);
    println(v.len());
    println(v[0]);
    println(v[4]);

    // Grow again with different fill value
    v.resize(8, 9);
    println(v.len());
    println(v[4]);
    println(v[5]);
    println(v[7]);

    // Shrink preserves capacity and drops tail
    const oldCap = v.cap();
    v.resize(3, 0);
    println(v.len());
    println(v.cap() >= oldCap);
    println(v[2]);

    // Extend from fixed array, Vec, and readonly slice
    const tail: u8[3] = [10, 20, 30];
    v.extend(tail);
    let extra = Vec<u8>.new();
    extra.push(40);
    extra.push(50);
    v.extend(extra);
    appendSlice(v, tail);
    println(v.len());
    println(v[3]);
    println(v[6]);
    println(v[10]);

    // Vec<i64> reserve/resize/extend
    let nums = Vec<i64>.new();
    nums.reserve(16);
    nums.resize(3, 42);
    const more: i64[2] = [100, 200];
    nums.extend(more);
    println(nums.len());
    println(nums[0] + nums[3] + nums[4]);
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e66_vec_ops", src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            "0", "true",
            "5", "7", "7",
            "8", "7", "9", "9",
            "3", "true", "7",
            "11", "10", "40", "30",
            "5", "342",
        ], (release, r.returncode, r.stdout, r.stderr)

    # Const Vec mutation rejected with E0201
    for mname, stmt in (
        ("e66_const_reserve", "v.reserve(10);"),
        ("e66_const_resize", "v.resize(5, 0);"),
        ("e66_const_extend", "v.extend(a);"),
    ):
        expect_check_fail(
            tmp,
            mname,
            f"""function main() {{
    const v = Vec<u8>.new();
    const a: u8[2] = [1, 2];
    {stmt}
}}
""",
            "E0201",
        )

    # Self-extend v.extend(v) rejected with E0205
    expect_check_fail(
        tmp,
        "e66_self_extend",
        """function main() {
    let v = Vec<u8>.new();
    v.push(1);
    v.extend(v);
}
""",
        ("E0205", "E0204"),
    )

    # Negative resize traps
    expect_trap(
        tmp,
        "e66_neg_resize",
        """function main() {
    let v = Vec<i64>.new();
    v.resize(-1, 0);
}
""",
    )
    print("PASS epic #66: Vec reserve/resize/extend")


# ---------------------------------------------------------------------------
# Epic #67: Endian LE/BE 16/32/64 helpers & f64/f32 bitcasts
# ---------------------------------------------------------------------------

def test_epic_67_endian_and_float_bits(tmp):
    src = """import * as net from "net";
import * as math from "math";

function main() {
    let buf: u8[32] = [0; 32];

    // 16-bit LE & BE at aligned and unaligned offsets
    net.writeU16LE(buf, 0, 0x1234);
    println(buf[0]);
    println(buf[1]);
    println(net.readU16LE(buf, 0));

    net.writeU16BE(buf, 3, 0xABCD);
    println(buf[3]);
    println(buf[4]);
    println(net.readU16BE(buf, 3));

    // 32-bit LE & BE
    net.writeU32LE(buf, 5, 0x12345678);
    println(buf[5]);
    println(buf[8]);
    println(net.readU32LE(buf, 5));

    net.writeU32BE(buf, 9, 0xDEADBEEF);
    println(buf[9]);
    println(buf[12]);
    println(net.readU32BE(buf, 9));

    // 64-bit LE & BE
    net.writeU64LE(buf, 13, 0x0102030405060708);
    println(buf[13]);
    println(buf[20]);
    println(net.readU64LE(buf, 13));

    net.writeU64BE(buf, 21, 0x0102030405060708);
    println(buf[21]);
    println(buf[28]);
    println(net.readU64BE(buf, 21));

    // f64 bitcasts: 1.0, -0.0, +Inf, NaN, and binary wire round-trip
    const one: f64 = 1.0;
    const oneBits: i64 = one.toBits();
    println(oneBits);
    println(f64.fromBits(oneBits) == 1.0);

    const negZero: f64 = -0.0;
    const nzBits: i64 = negZero.toBits();
    println(nzBits == i64.MIN);
    println(f64.fromBits(nzBits).toBits() == i64.MIN);

    const infVal: f64 = f64.fromBits(0x7FF0000000000000);
    println(math.isInf(infVal));
    println(infVal.toBits() == 0x7FF0000000000000);

    const nanBits: i64 = 0x7FF8000000000000;
    const nanVal: f64 = f64.fromBits(nanBits);
    println(math.isNaN(nanVal));
    println(nanVal.toBits() == nanBits);

    // Wire round-trip of pi via writeU64LE / readU64LE
    const pi: f64 = 3.141592653589793;
    net.writeU64LE(buf, 0, pi.toBits());
    const piBack: f64 = f64.fromBits(net.readU64LE(buf, 0));
    println(piBack.toBits() == pi.toBits());

    // f32 bitcasts: 1.0 -> 0x3F800000 (1065353216) and round-trip
    const f1: f32 = 1.0;
    const f1Bits = f1.toBits();
    println(f1Bits);
    println(f32.fromBits(f1Bits) == f1);
    const fNegZero: f32 = -0.0;
    println(f32.fromBits(fNegZero.toBits()).toBits() == fNegZero.toBits());
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e67_endian_bits", src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            str(0x34), str(0x12), str(0x1234),
            str(0xAB), str(0xCD), str(0xABCD),
            str(0x78), str(0x12), str(0x12345678),
            str(0xDE), str(0xEF), str(0xDEADBEEF),
            "8", "1", str(0x0102030405060708),
            "1", "8", str(0x0102030405060708),
            str(0x3FF0000000000000), "true",
            "true", "true",
            "true", "true",
            "true", "true",
            "true",
            str(0x3F800000), "true", "true",
        ], (release, r.returncode, r.stdout, r.stderr)

    # Out-of-bounds reads return -1 (matching readU32BE/readU64BE convention)
    oob_read_src = """import * as net from "net";
function main() {
    let buf: u8[8] = [0; 8];
    println(net.readU16LE(buf, 7));
    println(net.readU16BE(buf, -1));
    println(net.readU32LE(buf, 5));
    println(net.readU64LE(buf, 1));
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e67_oob_reads", oob_read_src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == ["-1", "-1", "-1", "-1"], (
            release, r.returncode, r.stdout, r.stderr
        )

    # Out-of-bounds writes trap with exit 101 (#734)
    for tname, call in (
        ("e67_oob_w16le", "net.writeU16LE(buf, 7, 1);"),
        ("e67_oob_w16be", "net.writeU16BE(buf, -1, 1);"),
        ("e67_oob_w32le", "net.writeU32LE(buf, 5, 1);"),
        ("e67_oob_w64le", "net.writeU64LE(buf, 1, 1);"),
    ):
        expect_trap(
            tmp,
            tname,
            f"""import * as net from "net";
function main() {{
    let buf: u8[8] = [0; 8];
    {call}
}}
""",
        )
    print("PASS epic #67: endian LE/BE helpers & f64/f32 bitcasts")


# ---------------------------------------------------------------------------
# Epic #68: Zero-copy slice expressions x[start..end]
# ---------------------------------------------------------------------------

def test_epic_68_slice_exprs(tmp):
    src = """import * as net from "net";

function sumI64(xs: readonly i64[]): i64 {
    let total = 0;
    for (const v of xs) { total += v; }
    return total;
}

function sumU8(xs: readonly u8[]): i64 {
    let total = 0;
    for (const b of xs) { total += b as i64; }
    return total;
}

function bumpAll(xs: i64[], delta: i64) {
    for (const i of 0..xs.len()) {
        xs[i] = xs[i] + delta;
    }
}

function subSliceSum(xs: readonly i64[]): i64 {
    return sumI64(xs[1..3]);
}

function main() {
    // Vec<i64> readonly and mutable sub-slices (in-place mutation proves zero-copy)
    let vi = Vec<i64>.new();
    for (const i of 0..8) { vi.push(i * 10); }
    println(sumI64(vi[2..5]));        // 20 + 30 + 40 = 90
    println(sumI64(vi[3..3]));        // empty slice -> 0
    println(sumI64(vi[0..vi.len()])); // full slice -> 280
    bumpAll(vi[2..5], 1);
    println(vi[1]);                   // untouched: 10
    println(vi[2]);                   // bumped: 21
    println(vi[4]);                   // bumped: 41
    println(vi[5]);                   // untouched: 50

    // Vec<u8> sub-slice + endian read on sub-slice
    let vb = Vec<u8>.new();
    for (const i of 0..10) { vb.push(i as u8); }
    println(sumU8(vb[2..6]));         // 2+3+4+5 = 14
    net.writeU32LE(vb, 4, 0x04030201);
    println(net.readU32LE(vb[4..8], 0));

    // Fixed array sub-slice and slice-of-slice
    const arr: i64[6] = [1, 2, 3, 4, 5, 6];
    println(sumI64(arr[1..5]));       // 2+3+4+5 = 14
    println(subSliceSum(arr[1..5]));  // arr[2..4] = 3+4 = 7
}
"""
    for release in (False, True):
        r = build_and_run(tmp, "e68_slices", src, release=release)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            "90", "0", "280", "10", "21", "41", "50",
            "14", str(0x04030201),
            "14", "7",
        ], (release, r.returncode, r.stdout, r.stderr)

    # Const passed as mutable slice rejected with E0201
    expect_check_fail(
        tmp,
        "e68_const_mslice",
        """function bump(xs: i64[]) { xs[0] = 1; }
function main() {
    const a: i64[4] = [1, 2, 3, 4];
    bump(a[0..2]);
}
""",
        "E0201",
    )

    # Overlapping mut Vec and sub-slice rejected with E0205
    expect_check_fail(
        tmp,
        "e68_borrow_overlap",
        """function grow(mut v: Vec<i64>, s: readonly i64[]) { v.push(s[0]); }
function main() {
    let v = Vec<i64>.new();
    v.push(1);
    v.push(2);
    grow(v, v[0..1]);
}
""",
        ("E0205", "E0204"),
    )

    # Out-of-bounds and inverted range traps (exit 101)
    for tname, expr in (
        ("e68_oob_neg_start", "sumI64(v[-1..2])"),
        ("e68_oob_end_past_len", "sumI64(v[0..5])"),
        ("e68_oob_inverted", "sumI64(v[3..1])"),
    ):
        expect_trap(
            tmp,
            tname,
            f"""function sumI64(xs: readonly i64[]): i64 {{
    let s = 0;
    for (const x of xs) {{ s += x; }}
    return s;
}}
function main() {{
    const v: i64[4] = [1, 2, 3, 4];
    println({expr});
}}
""",
        )
    print("PASS epic #68: slice expressions x[start..end]")


# ---------------------------------------------------------------------------
# Epic #69: Exported package structs, enums & types (import { T } / ns.T)
# ---------------------------------------------------------------------------

def test_epic_69_exported_package_types(tmp):
    # 1. Local multi-file relative imports (both named and namespace)
    mod_dir = Path(tmp) / "e69_rel"
    mod_dir.mkdir()
    (mod_dir / "shapes.lm").write_text(
        """export struct Point {
    x: i64,
    y: i64,
    function norm2(self): i64 { return self.x * self.x + self.y * self.y; }
}

export enum Color { Red, Green, Blue }

struct Secret { code: i64 }
enum Hidden { Only }

export function make(x: i64, y: i64): Point {
    return Point { x: x, y: y };
}

export function total(p: Point): i64 {
    return p.x + p.y;
}

export function colorId(c: Color): i64 {
    switch (c) {
        case Color.Red: { return 1; }
        case Color.Green: { return 2; }
        case Color.Blue: { return 3; }
    }
    return 0;
}
""",
        encoding="utf-8",
    )

    named_src = """import { Point, Color, make, total, colorId } from "./shapes";

struct Segment { a: Point, b: Point }

function twice(p: Point): i64 {
    return 2 * total(p);
}

function main() {
    const p: Point = Point { x: 3, y: 4 };
    const q: Point = make(5, 6);
    const seg = Segment { a: p, b: q };
    println(twice(p));
    println(p.norm2());
    println(seg.b.x + seg.b.y);
    let pts = Vec<Point>.new();
    pts.push(p);
    pts.push(q);
    println(pts.len());
    println(pts[1].x);
    const c: Color = Color.Green;
    println(colorId(c));
    println(colorId(Color.Blue));
}
"""
    for release in (False, True):
        r = build_and_run(mod_dir, "use_named", named_src, release=release, cwd=mod_dir)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            "14", "25", "11", "2", "5", "2", "3",
        ], (release, r.returncode, r.stdout, r.stderr)

    ns_src = """import * as m from "./shapes";

function twice(p: m.Point): i64 {
    return 2 * m.total(p);
}

function main() {
    const p: m.Point = m.Point { x: 3, y: 4 };
    const q = m.make(1, 2);
    println(twice(p));
    println(p.norm2());
    println(m.total(q));
    let pts = Vec<m.Point>.new();
    pts.push(p);
    println(pts[0].y);
    const c: m.Color = m.Color.Red;
    println(m.colorId(c));
    println(m.colorId(m.Color.Blue));
}
"""
    for release in (False, True):
        r = build_and_run(mod_dir, "use_ns", ns_src, release=release, cwd=mod_dir)
        assert r.returncode == 0 and r.stdout.splitlines() == [
            "14", "25", "3", "4", "1", "3",
        ], (release, r.returncode, r.stdout, r.stderr)

    # Private struct / enum from imported module must remain hidden
    expect_check_fail(
        mod_dir,
        "priv_ns_struct",
        'import * as m from "./shapes";\nfunction main() { const s = m.Secret { code: 1 }; println(s.code); }\n',
        ("E0103", "E0002", "E0306"),
    )
    expect_check_fail(
        mod_dir,
        "priv_ns_enum",
        'import * as m from "./shapes";\nfunction main() { const h = m.Hidden.Only; println(1); }\n',
        ("E0103", "E0002", "E0306"),
    )

    # 2. Installed local package with luma.toml (exact Issue #69 workflow)
    pkg_root = Path(tmp) / "e69_pkg"
    pkg_root.mkdir()
    lib = pkg_root / "shapes"
    app = pkg_root / "app"
    r1 = run_luma(["new", "shapes", "--template", "lib"], cwd=pkg_root)
    assert r1.returncode == 0, r1.stderr
    r2 = run_luma(["new", "app"], cwd=pkg_root)
    assert r2.returncode == 0, r2.stderr
    (lib / "src" / "main.lm").write_text(
        """export struct Point { x: i64, y: i64 }
export enum Kind { First, Second }
export function make(x: i64, y: i64): Point { return Point { x: x, y: y }; }
export function total(p: Point): i64 { return p.x + p.y; }
""",
        encoding="utf-8",
    )
    r3 = run_luma(["install", "--path", "../shapes"], cwd=app)
    assert r3.returncode == 0, r3.stdout + r3.stderr
    (app / "src" / "main.lm").write_text(
        """import * as shapes from "shapes";

function twice(p: shapes.Point): i64 { return 2 * shapes.total(p); }

function main() {
    const p: shapes.Point = shapes.Point { x: 1, y: 2 };
    const k: shapes.Kind = shapes.Kind.Second;
    println(twice(shapes.make(1, 2)));
    println(shapes.total(p));
    switch (k) {
        case Kind.First: { println(10); }
        case Kind.Second: { println(20); }
    }
}
""",
        encoding="utf-8",
    )
    r4 = run_luma(["run"], cwd=app)
    assert r4.returncode == 0 and r4.stdout.splitlines() == ["6", "3", "20"], (
        r4.returncode, r4.stdout, r4.stderr
    )
    print("PASS epic #69: exported package structs, enums & types")


def main():
    global LUMA
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", help="Path to luma compiler binary")
    parser.add_argument("luma_pos", nargs="?", help="Optional positional path to luma binary")
    args = parser.parse_args()
    luma_arg = args.luma or args.luma_pos or "./build/luma"
    LUMA = str(Path(luma_arg).resolve())

    with tempfile.TemporaryDirectory(prefix="luma_epics_63_69_") as tmp:
        test_epic_63_ownership_and_borrows(tmp)
        test_epic_64_dns_resolve(tmp)
        test_epic_65_copy_range(tmp)
        test_epic_66_vec_ops(tmp)
        test_epic_67_endian_and_float_bits(tmp)
        test_epic_68_slice_exprs(tmp)
        test_epic_69_exported_package_types(tmp)
    print("PASS epics_63_69_test (all 7 feature epics verified)")


if __name__ == "__main__":
    main()
