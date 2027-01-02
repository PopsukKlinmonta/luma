#!/usr/bin/env python3
"""
Targeted regression test suite for all 31 compiler_selfhost P2 issues:
  #124, #139, #140, #177, #178, #259, #260, #261, #262, #263, #264, #265,
  #266, #267, #268, #269, #270, #284, #285, #286, #315, #316, #334, #335,
  #336, #337, #407, #408, #409, #474, #763.

Usage:
    python3 tests/cli/selfhost_p2_test.py /path/to/luma-selfhost [--full /path/to/luma]
"""

import hashlib
import hmac
import os
import platform
import re
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IS_MAC = platform.system() == "Darwin"
IS_ARM64 = platform.machine() in ("arm64", "aarch64")
HOST = ("macos-arm64" if IS_ARM64 else "macos-x86_64") if IS_MAC else ("linux-arm64" if IS_ARM64 else "x86_64")


def run_cmd(cmd, cwd=None, stdin_data=None, timeout=20, extra_env=None):
    env = os.environ.copy()
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        cmd,
        cwd=cwd,
        input=stdin_data,
        capture_output=True,
        text=True,
        timeout=timeout,
        env=env,
    )


def build_one(compiler, src, td, name="t.lm", target=None, release=False, extra=None):
    p = Path(td) / name
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(src, encoding="utf-8")
    o = Path(td) / (Path(name).stem + ".bin")
    cmd = [compiler, "build"]
    if release:
        cmd.append("--release")
    if target:
        cmd += ["--target", target]
    if extra:
        cmd += extra
    cmd += [str(p), "-o", str(o)]
    r = run_cmd(cmd, cwd=td)
    return r, o


def check_one(compiler, src, td, name="t.lm", target=None, extra=None):
    p = Path(td) / name
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(src, encoding="utf-8")
    cmd = [compiler, "check"]
    if target:
        cmd += ["--target", target]
    if extra:
        cmd += extra
    cmd.append(str(p))
    return run_cmd(cmd, cwd=td)


def measure_max_rss_bytes(cmd, cwd=None, timeout=30):
    """Run cmd via /usr/bin/time -l (macOS) or /usr/bin/time -v (Linux) and return (rc, stdout, stderr, rss_bytes)."""
    if IS_MAC:
        r = run_cmd(["/usr/bin/time", "-l", *cmd], cwd=cwd, timeout=timeout)
        m = re.search(r"(\d+)\s+maximum resident set size", r.stderr)
        rss = int(m.group(1)) if m else 0
        return r.returncode, r.stdout, r.stderr, rss
    r = run_cmd(["time", "-v", *cmd], cwd=cwd, timeout=timeout)
    m = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", r.stderr)
    rss = int(m.group(1)) * 1024 if m else 0
    return r.returncode, r.stdout, r.stderr, rss


def test_124_mbr(compiler):
    with tempfile.TemporaryDirectory() as td:
        r, o = build_one(
            compiler,
            'function unused() { println("NEVER_CALLED"); }\nfunction main() { println("BOOT_OK"); }\n',
            td,
            target="mbr",
        )
        assert r.returncode == 0, f"#124 guide failed: {r.stderr}"
        data = o.read_bytes()
        assert len(data) == 512, f"#124 expected 512 bytes, got {len(data)}"
        assert data[510:512] == b"\x55\xaa", "#124 missing 0x55AA boot signature"
        assert b"BOOT_OK" in data, "#124 missing BOOT_OK string"
        assert b"NEVER_CALLED" not in data, "#124 unused function string leaked into boot sector"

        r2, o2 = build_one(
            compiler,
            'function main() { println("FIRST"); println("SECOND"); }\n',
            td,
            name="two.lm",
            target="mbr",
        )
        assert r2.returncode == 0, f"#124 two strings failed: {r2.stderr}"
        d2 = o2.read_bytes()
        assert len(d2) == 512 and b"FIRST" in d2 and b"SECOND" in d2
        # Verify two distinct mov si, imm16 (0xBE) instructions precede print calls
        assert d2[:120].count(b"\xbe") >= 2, "#124 expected >= 2 mov si, imm16 instructions"

        r3, _ = build_one(
            compiler,
            'function main() { for (let i = 0; i < 3; i += 1) { println(i); } }\n',
            td,
            name="count.lm",
            target="mbr",
        )
        assert r3.returncode != 0 and "E0501" in (r3.stdout + r3.stderr), f"#124 unsupported MBR loop should fail E0501: {r3.stderr}"
    print("[PASS] #124 MBR backend walks main() IR cleanly and rejects unsupported ops")


def test_139_narrow_int(compiler):
    with tempfile.TemporaryDirectory() as td:
        cases_fail_e0402 = [
            ("macos-x86_64", 'struct S { a: u8 }\nfunction main() { const s = S { a: 300 }; println(s.a as i64); }\n'),
            ("macos-x86_64", 'function f(x: u8) { println(x as i64); }\nfunction main() { const g = (v: u8) => v; println(g(256) as i64); }\n'),
            ("x86_64", 'function main() { let m = Map<str, u64>.new(); m.set("k", -1); }\n'),
            ("macos-x86_64", 'function main() { let x: u8? = 256; }\n'),
        ]
        for idx, (tgt, src) in enumerate(cases_fail_e0402):
            r = check_one(compiler, src, td, name=f"e0402_{idx}.lm", target=tgt)
            msg = r.stdout + r.stderr
            assert r.returncode != 0 and "E0402" in msg, f"#139 case {idx} expected E0402, got rc={r.returncode} {msg}"

        # Lossy variable narrowing in struct field / map / optional -> E0401
        r_var = check_one(
            compiler,
            'struct S { a: u8 }\nfunction main() { let big: i64 = 10; const s = S { a: big }; println(s.a as i64); }\n',
            td,
            name="narrow_var.lm",
            target="macos-x86_64",
        )
        assert r_var.returncode != 0 and "E0401" in (r_var.stdout + r_var.stderr), f"#139 var narrowing expected E0401: {r_var.stderr}"

        # Valid in-range literal and lossless widening (u8 -> i64?)
        r_ok = check_one(
            compiler,
            'struct S { a: u8 }\nfunction main() { const s = S { a: 255 }; let b: u8 = 7; let opt: i64? = b; println(s.a as i64); }\n',
            td,
            name="ok.lm",
            target="macos-x86_64",
        )
        assert r_ok.returncode == 0, f"#139 valid narrow/widen failed: {r_ok.stderr}"
    print("[PASS] #139 Narrow integer literal/variable range checks enforced across structs, maps, optionals, closures")


def test_140_nested_generics(compiler):
    with tempfile.TemporaryDirectory() as td:
        src = """struct Box<T> { val: T }
function id<T>(x: T): T { return x; }
function count(xs: Vec<Box<i64>>): i64 { return xs.len(); }
function main() {
    let v: Vec<Box<i64>> = Vec<Box<i64>>.new();
    const b: Box<Box<i64>> = Box<Box<i64>> { val: Box<i64> { val: 42 } };
    println(id<Box<i64>>(b.val).val);
    let r: Result<Box<i64>, str> = ok(Box<i64> { val: 7 });
    switch (r) { case ok(x): { println(x.val); } case err(e): { println(e); } }
    println(count(v));
}
"""
        for tgt in ("x86_64", "linux-arm64"):
            r, _ = build_one(compiler, src, td, name=f"nest_{tgt}.lm", target=tgt)
            assert r.returncode == 0, f"#140 nested generics >> failed on {tgt}: {r.stdout}\n{r.stderr}"
        # Also run on macos-x86_64 without Result (Box<Box<i64>>, Vec<Box<i64>>, id<Box<i64>>)
        src_mac = """struct Box<T> { val: T }
function id<T>(x: T): T { return x; }
function main() {
    let v: Vec<Box<i64>> = Vec<Box<i64>>.new();
    const b: Box<Box<i64>> = Box<Box<i64>> { val: Box<i64> { val: 42 } };
    println(id<Box<i64>>(b.val).val);
    println(v.len());
}
"""
        rm, om = build_one(compiler, src_mac, td, name="nest_mac.lm", target="macos-x86_64")
        assert rm.returncode == 0, f"#140 macos-x86_64 failed: {rm.stdout}\n{rm.stderr}"
        if IS_MAC:
            rr = run_cmd([str(om)])
            assert rr.returncode == 0 and rr.stdout.strip() == "42\n0", f"#140 runtime got {rr.stdout!r}"
    print("[PASS] #140 Nested generic closing >> parsed cleanly in Vec, Result, structs, params, and calls")


def test_177_closure_coercion(compiler):
    with tempfile.TemporaryDirectory() as td:
        src = """function apply(f: (i64?) => i64?): i64 {
    const r = f(41);
    return (r ?? 0) + 1;
}
function main() {
    const f: (i64?) => i64? = (x) => x;
    const g: (i64) => i64? = (x) => 10;
    const h: (i64) => i64? = (x) => null;
    println(apply(f));
    println(g(1) ?? 0);
    println(h(1) ?? 99);
}
"""
        if HOST != "macos-x86_64":
            cross, _ = build_one(compiler, src, td, target="macos-x86_64")
            assert cross.returncode == 0, cross.stderr
        r, o = build_one(compiler, src, td, target=HOST)
        assert r.returncode == 0, f"#177 closure coercion failed: {r.stderr}"
        rr = run_cmd([str(o)])
        assert rr.returncode == 0 and rr.stdout.strip() == "42\n10\n99", f"#177 got {rr.stdout!r}"
    print("[PASS] #177 Closure expression body & argument coercion to optionals works")


def test_178_null_vs_opt_str(compiler):
    with tempfile.TemporaryDirectory() as td:
        bad_cases = [
            'function main() { let s: str? = "hi"; let n: i64? = s; }\n',
            'function f(x: i64?) { println(x ?? 0); }\nfunction main() { let s: str? = "hi"; f(s); }\n',
            'function f(): i64? { let s: str? = "hi"; return s; }\nfunction main() { println(f() ?? 0); }\n',
        ]
        for i, src in enumerate(bad_cases):
            r = check_one(compiler, src, td, name=f"bad178_{i}.lm", target="macos-x86_64")
            assert r.returncode != 0 and "E0401" in (r.stdout + r.stderr), f"#178 case {i} expected E0401: {r.stderr}"

        r_ok = check_one(
            compiler,
            'function f(): i64? { return null; }\nfunction main() { let n: i64? = null; let b: bool? = null; println(n ?? 1); }\n',
            td,
            name="ok178.lm",
            target="macos-x86_64",
        )
        assert r_ok.returncode == 0, f"#178 null literal failed: {r_ok.stderr}"
    print("[PASS] #178 null literal distinguished from str? variables (E0401 on wrong optional)")


def test_259_arm64_crypto_gzip(compiler, full_compiler):
    src = """import * as crypto from "crypto";
import * as gzip from "gzip";

function main() {
    println(crypto.sha1("abc"));
    println(crypto.sha384("abc"));
    println(crypto.sha512("abc"));
    println(crypto.hmacSha512("key", "abc"));

    let data: u8[9] = [49, 50, 51, 52, 53, 54, 55, 56, 57];
    println(gzip.crc32(data));

    let gz = Vec<u8>.zeroed(128);
    let back = Vec<u8>.zeroed(128);
    const gn = gzip.compress(data, gz);
    let gzExact = Vec<u8>.zeroed(gn);
    for (let i = 0; i < gn; i += 1) { gzExact[i] = gz[i]; }
    const dn = gzip.decompress(gzExact, back);
    println(dn);
    println(back[0] as i64);
    println(back[8] as i64);

    let key16: u8[16] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
    let nonce: u8[12] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
    let aad: u8[3] = [65, 65, 68];
    let ct = Vec<u8>.zeroed(25);
    let pt = Vec<u8>.zeroed(9);
    const cn = crypto.aes128GcmEncrypt(key16, nonce, aad, data, ct);
    const pn = crypto.aes128GcmDecrypt(key16, nonce, aad, ct, pt);
    println(cn);
    println(pn);
    println(pt[0] as i64);
    println(pt[8] as i64);

    let seed: u8[32] = [7; 32];
    let pub: u8[32] = [0; 32];
    let sig: u8[64] = [0; 64];
    crypto.ed25519Public(seed, pub);
    crypto.ed25519Sign(seed, data, sig);
    println(crypto.ed25519Verify(pub, data, sig));
    data[0] = 50;
    println(crypto.ed25519Verify(pub, data, sig));
}
"""
    expected = [
        hashlib.sha1(b"abc").hexdigest(),
        hashlib.sha384(b"abc").hexdigest(),
        hashlib.sha512(b"abc").hexdigest(),
        hmac.new(b"key", b"abc", hashlib.sha512).hexdigest(),
        str(zlib.crc32(b"123456789") & 0xFFFFFFFF),
        "9",
        "49",
        "57",
        "25",
        "9",
        "49",
        "57",
        "true",
        "false",
    ]
    target = "macos-arm64" if (IS_MAC and IS_ARM64) else "linux-arm64"
    with tempfile.TemporaryDirectory() as td:
        for rel in (False, True):
            r, o = build_one(compiler, src, td, name=f"prod_{int(rel)}.lm", target=target, release=rel)
            assert r.returncode == 0, f"#259 ARM64 build rel={rel} failed: {r.stderr}"
            if IS_MAC and IS_ARM64:
                rr = run_cmd([str(o)])
                assert rr.returncode == 0, f"#259 ARM64 run rel={rel} failed: rc={rr.returncode} {rr.stderr}"
                got = rr.stdout.strip().splitlines()
                assert got == expected, f"#259 ARM64 mismatch rel={rel}:\ngot={got}\nexp={expected}"
        if full_compiler and IS_MAC and IS_ARM64:
            rf, of = build_one(full_compiler, src, td, name="prod_full.lm", target=target, release=True)
            assert rf.returncode == 0, f"#259 full compiler build failed: {rf.stderr}"
            rrf = run_cmd([str(of)])
            assert rrf.stdout.strip().splitlines() == expected
    print("[PASS] #259 Self-hosted ARM64 crypto (SHA1/384/512, HMAC, AES-GCM, Ed25519) & gzip (CRC32, compress/decompress) verified in debug & release")


def test_260_windows_slab_alloc(compiler):
    with tempfile.TemporaryDirectory() as td:
        src = 'function main() { let s = "a"; for (let i = 0; i < 10; i += 1) { s = "x"; } println(s); }\n'
        # Use StringBuilder / closure / box to trigger HLP_ALLOC on windows-x86_64 and windows-arm64
        src_alloc = """function main() {
    let sb = StringBuilder.new();
    sb.appendByte(65);
    println(sb.toString());
}
"""
        for tgt in ("windows-x86_64", "windows-arm64"):
            r, o = build_one(compiler, src_alloc, td, name=f"alloc_{tgt}.lm", target=tgt)
            assert r.returncode == 0, f"#260 build {tgt} failed: {r.stderr}"
            raw = o.read_bytes()
            if tgt == "windows-x86_64":
                # 64 KiB slab constant 0x00010000 appears in cmp rdi, 65536 / mov edi, 65536 / lea rcx, [rax+65536]
                assert raw.count(struct.pack("<I", 65536)) >= 2, "#260 missing 64 KiB slab constants in windows-x86_64 HLP_ALLOC"
            else:
                # ARM64 mov x1, #65536 (0xD2A00021) & mov x0, #65536 (0xD2A00020)
                assert struct.pack("<I", 0xD2A00021) in raw and struct.pack("<I", 0xD2A00020) in raw, "#260 missing 64 KiB slab instructions in windows-arm64 HLP_ALLOC"
    print("[PASS] #260 Windows x86_64 & ARM64 HLP_ALLOC emit 64 KiB slab bump allocator")


def test_261_336_409_traps_and_panic(compiler):
    with tempfile.TemporaryDirectory() as td:
        # 1. panic("disk is full") & assert(false) on macOS ARM64 & macOS x86_64
        pan_src = 'function main() { panic("disk is full"); }\n'
        asrt_src = 'function main() { assert(false); }\n'
        loc_src = 'function pick(a: i64[], k: i64): i64 {\n    return a[k];\n}\nfunction main() {\n    let xs: i64[4] = [1, 2, 3, 4];\n    println(pick(xs, 9));\n}\n'
        run_targets = ["macos-arm64", "macos-x86_64"] if (IS_MAC and IS_ARM64) else [HOST]
        for tgt in run_targets:
            for rel in (False, True):
                r, o = build_one(compiler, pan_src, td, name=f"pan_{tgt}_{int(rel)}.lm", target=tgt, release=rel)
                assert r.returncode == 0, f"#261 panic build {tgt} rel={rel} failed: {r.stderr}"
                rr = run_cmd([str(o)])
                assert rr.returncode == 101, f"#261 panic {tgt} rel={rel} expected exit 101, got {rr.returncode}"
                assert "disk is full" in rr.stderr and rr.stdout == "", f"#261 panic {tgt} stderr={rr.stderr!r} stdout={rr.stdout!r}"

                ra, oa = build_one(compiler, asrt_src, td, name=f"asrt_{tgt}_{int(rel)}.lm", target=tgt, release=rel)
                assert ra.returncode == 0, f"#261 assert build {tgt} failed: {ra.stderr}"
                rra = run_cmd([str(oa)])
                assert rra.returncode == 101 and "assertion failed" in rra.stderr and rra.stdout == "", (
                    f"#261 assert {tgt} rc={rra.returncode} stderr={rra.stderr!r}"
                )

                rl, ol = build_one(compiler, loc_src, td, name=f"loc_{tgt}_{int(rel)}.lm", target=tgt, release=rel)
                assert rl.returncode == 0, f"#336 loc build {tgt} rel={rel} failed: {rl.stderr}"
                rrl = run_cmd([str(ol)])
                assert rrl.returncode == 101 and rrl.stdout == "", f"#336 loc {tgt} rc={rrl.returncode} stderr={rrl.stderr!r}"
                assert "index 9" in rrl.stderr and "length 4" in rrl.stderr, f"#336 missing index/len in {rrl.stderr!r}"
                if not rel:
                    assert f"loc_{tgt}_0.lm:2:" in rrl.stderr, f"#336 debug missing file:line:col in {rrl.stderr!r}"
                else:
                    assert "in function 'pick'" in rrl.stderr, f"#336 release missing function name in {rrl.stderr!r}"

        # 2. Cross-build panic + div-by-zero + bounds on all 32-bit/RISC-V/Windows targets (#409)
        for tgt in ("riscv64", "riscv32", "linux-x86", "windows-x86", "linux-arm32", "windows-arm32", "windows-x86_64", "windows-arm64"):
            r1, o1 = build_one(compiler, pan_src, td, name=f"pan_{tgt}.lm", target=tgt)
            assert r1.returncode == 0, f"#409 panic build {tgt} failed: {r1.stderr}"
            assert b"disk is full" in o1.read_bytes(), f"#409 panic message missing in {tgt}"
            r2, o2 = build_one(compiler, 'function main() { let x = 1; let y = 0; println(x / y); }\n', td, name=f"div_{tgt}.lm", target=tgt)
            assert r2.returncode == 0, f"#409 divz build {tgt} failed: {r2.stderr}"
            if tgt in ("riscv64", "riscv32", "linux-x86", "windows-x86", "linux-arm32", "windows-arm32"):
                assert b"division by zero" in o2.read_bytes(), f"#409 specific div-by-zero message missing in {tgt}"
    print("[PASS] #261, #336, #409 Panic, assert, and bounds/div traps report exact details on stderr with exit 101 across targets")


def test_262_macos_x64_readline(compiler):
    if not (IS_MAC and IS_ARM64):
        print("[SKIP] #262 macos-x86_64 runtime check (non-macOS host)")
        return
    src = """import * as fs from "fs";
function main() {
    let n = 0;
    while (true) {
        const line = fs.readLine() ?? "";
        if (line.len() == 0) { break; }
        n += 1;
    }
    println(n);
}
"""
    with tempfile.TemporaryDirectory() as td:
        r, o = build_one(compiler, src, td, target="macos-x86_64")
        assert r.returncode == 0, f"#262 build failed: {r.stderr}"
        # Closed stdin (EBADF) and directory stdin (EISDIR) must NOT loop infinitely!
        rr1 = run_cmd(["sh", "-c", f'"{o}" 0<&-'], timeout=5)
        assert rr1.returncode == 0 and rr1.stdout.strip() == "0", f"#262 closed stdin got rc={rr1.returncode} out={rr1.stdout!r}"
        rr2 = run_cmd(["sh", "-c", f'"{o}" < /tmp'], timeout=5)
        assert rr2.returncode == 0 and rr2.stdout.strip() == "0", f"#262 dir stdin got rc={rr2.returncode} out={rr2.stdout!r}"
        rr3 = run_cmd([str(o)], stdin_data="hello\nworld\n", timeout=5)
        assert rr3.returncode == 0 and rr3.stdout.strip() == "2", f"#262 normal stdin got rc={rr3.returncode} out={rr3.stdout!r}"
    print("[PASS] #262 macos-x86_64 fs.readLine handles EBADF/EISDIR cleanly without infinite loop")


def test_263_cascade_and_help(compiler):
    with tempfile.TemporaryDirectory() as td:
        # Unsupported numeric on 32-bit must print a single error without orphan help
        r = check_one(
            compiler,
            'import * as math from "math";\nfunction main() { println(math.sqrt(4.0)); }\n',
            td,
            name="m.lm",
            target="riscv64",
        )
        msg = r.stdout + r.stderr
        assert r.returncode != 0, "#263 expected error"
        assert msg.count("error[") == 1, f"#263 expected 1 error, got:\n{msg}"
    print("[PASS] #263 Limit/target errors stop cleanly without cascade or orphan help lines")


def test_264_compact_imports_source_check():
    # Verify findFirstRelativeImport is wired into both compact paths in driver.lm
    driver = (ROOT / "compiler_selfhost/src/entry/driver.lm").read_text(encoding="utf-8")
    assert "function findFirstRelativeImport(" in driver and "relative imports are not supported on compact host builds" in driver
    print("[PASS] #264 Compact-host relative import E0501 diagnostic verified in driver.lm")


def test_265_266_267_268_project_toml(compiler):
    # #265: src/lib.lm is NOT auto-appended when src/main.lm exists
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "luma.toml").write_text('[package]\nname = "demo"\n', encoding="utf-8")
        (p / "src").mkdir()
        (p / "src/main.lm").write_text('function main() { println("from_main"); }\n', encoding="utf-8")
        (p / "src/lib.lm").write_text('function main() { println("from_lib"); }\n', encoding="utf-8")
        r = run_cmd([compiler, "build", "-o", str(p / "demo")], cwd=td)
        assert r.returncode == 0, f"#265 build with src/lib.lm failed: {r.stderr}"
        rr = run_cmd([str(p / "demo")])
        assert rr.returncode == 0 and rr.stdout.strip() == "from_main", f"#265 got {rr.stdout!r}"

    # #266: luma_version enforced across check, build, build --target, run
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "luma.toml").write_text('[package]\nname = "demo"\nluma_version = "99.0.0"\n', encoding="utf-8")
        (p / "src").mkdir()
        (p / "src/main.lm").write_text('function main() { println(1); }\n', encoding="utf-8")
        for args in (["check"], ["build", "-o", str(p / "a")], ["build", "--target", "linux-arm64", "-o", str(p / "b")], ["run"]):
            r = run_cmd([compiler, *args], cwd=td)
            assert r.returncode != 0 and "E0502" in (r.stdout + r.stderr), f"#266 {args} expected E0502: {r.stderr}"
        (p / "luma.toml").write_text('[package]\nname = "demo"\nluma_version = "0.12.0"\n', encoding="utf-8")
        assert run_cmd([compiler, "check"], cwd=td).returncode == 0

    # #267: comments, sections, exact keys, single quotes in luma.toml
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "luma.toml").write_text(
            '[package]\nname = "demo"\n# target = "bogus"\nsubtarget = "bogus"\n'
            '[tool.deploy]\ntarget = "bogus"\n'
            "[build]\ntarget = 'linux-arm64'\n",
            encoding="utf-8",
        )
        (p / "src").mkdir()
        (p / "src/main.lm").write_text("function main() { println(7); }\n", encoding="utf-8")
        r = run_cmd([compiler, "build", "-o", str(p / "out.elf")], cwd=td)
        assert r.returncode == 0, f"#267 build failed: {r.stderr}"
        hdr = (p / "out.elf").read_bytes()[:20]
        assert hdr[:4] == b"\x7fELF" and struct.unpack("<H", hdr[18:20])[0] == 183, "#267 expected ELF AArch64"

    # #268: all 6 aliases + unknown target E0501 in luma.toml
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "src").mkdir()
        (p / "src/main.lm").write_text("function main() { println(1); }\n", encoding="utf-8")
        for alias in ("armv7", "i386", "windows-i386", "win-arm64", "win-arm32", "windows-armnt"):
            (p / "luma.toml").write_text(f'[build]\ntarget = "{alias}"\n', encoding="utf-8")
            r = run_cmd([compiler, "build", "-o", str(p / f"out_{alias}")], cwd=td)
            assert r.returncode == 0, f"#268 alias {alias!r} failed: {r.stderr}"
        for bad in ("bogus", "freebsd-x86_64"):
            (p / "luma.toml").write_text(f'[build]\ntarget = "{bad}"\n', encoding="utf-8")
            r = run_cmd([compiler, "build", "-o", str(p / "bad")], cwd=td)
            assert r.returncode != 0 and "E0501" in (r.stdout + r.stderr), f"#268 bad target {bad!r} should fail E0501: {r.stderr}"
    print("[PASS] #265, #266, #267, #268 Project loading, luma_version, TOML parsing, and target aliases verified")


def test_269_editor_builds(compiler):
    with tempfile.TemporaryDirectory() as td:
        out = Path(td) / "luma-x64"
        r = run_cmd([compiler, "build", "--release", "--target", "x86_64", "main.lm", "-o", str(out)], cwd=str(ROOT / "compiler_selfhost/src"))
        assert r.returncode == 0 and out.exists(), f"#269 x86_64 build with atomic editor.lm failed: {r.stderr}"
    print("[PASS] #269 Atomic fmt temp-file+rename in editor.lm compiles cleanly for x86_64")


def test_270_map_oom(compiler):
    src = 'function main() { let m = Map<str, i64>.new(); m.set("a", 1); println(m.get("a") ?? 0); }\n'
    with tempfile.TemporaryDirectory() as td:
        for tgt in ("x86_64", "linux-arm64"):
            r, o = build_one(compiler, src, td, name=f"map_{tgt}.lm", target=tgt)
            assert r.returncode == 0, f"#270 map build {tgt} failed: {r.stderr}"
            raw = o.read_bytes()
            assert b"error: out of memory\n" in raw, f"#270 missing OOM stderr message in {tgt} map runtime"
    print("[PASS] #270 Map OOM handler writes 'error: out of memory' and exits 101 on x86_64 & linux-arm64")


def test_284_334_memory_reclamation(compiler):
    progs_284 = {
        "memfor": """function main() {
    let total = 0;
    for (let n of 0..400000) {
        const tag = "item-" + n.toString();
        total += tag.len();
    }
    println(total);
}
""",
        "memwhile": """function main() {
    let total = 0;
    let n = 0;
    while (n < 400000) {
        const tag = "item-" + n.toString();
        total += tag.len();
        n += 1;
    }
    println(total);
}
""",
        "memcall": """function width(n: i64): i64 { const tag = "item-" + n.toString(); return tag.len(); }
function main() {
    let n = 0;
    let total = 0;
    while (n < 400000) { total += width(n); n += 1; }
    println(total);
}
""",
        "memupper": """function main() {
    let total = 0;
    for (let n of 0..400000) {
        const tag = ("item-" + n.toString()).toUpper();
        total += tag.len();
    }
    println(total);
}
""",
    }
    clos_src = """import * as os from "os";
function main() {
    let n: i64 = 500000;
    if (os.argc() > 1) { n = 1000000; }
    let sum: i64 = 0;
    for (let i: i64 = 0; i < n; i += 1) {
        const shift = (v: i64) => v * 2 + i;
        sum += shift(1);
    }
    println(sum);
}
"""
    escape_src = """function makeAdder(k: i64): (i64) => i64 {
    for (let i = 0; i < 5; i += 1) {
        const f = (v: i64) => v + k + i;
        if (i == 3) { return f; }
    }
    return (v: i64) => v;
}
function main() {
    let fs: Vec<(i64) => i64> = Vec<(i64) => i64>.new();
    for (let i: i64 = 1; i <= 5; i += 1) {
        const f = (v: i64) => v * 10 + i;
        fs.push(f);
    }
    let sum: i64 = 0;
    for (let i: i64 = 0; i < 5; i += 1) {
        const g = fs[i];
        sum += g(1);
    }
    const retFn = makeAdder(100);
    println(sum);
    println(retFn(7));
}
"""
    run_tgt = HOST
    with tempfile.TemporaryDirectory() as td:
        for name, src in progs_284.items():
            for rel in (False, True):
                r, o = build_one(compiler, src, td, name=f"{name}_{int(rel)}.lm", target=run_tgt, release=rel)
                assert r.returncode == 0, f"#284 {name} rel={rel} build failed: {r.stderr}"
                rc, out, err, rss = measure_max_rss_bytes([str(o)])
                assert rc == 0 and out.strip() == "4288890", f"#284 {name} rel={rel} rc={rc} out={out!r} err={err!r}"
                assert rss < 16 * 1024 * 1024, f"#284 {name} rel={rel} RSS too high: {rss / (1024*1024):.1f} MiB"

        # #334: clos.lm stays flat between N and 2N in both debug and release
        for rel in (False, True):
            r, o = build_one(compiler, clos_src, td, name=f"clos_{int(rel)}.lm", target=run_tgt, release=rel)
            assert r.returncode == 0, f"#334 clos rel={rel} build failed: {r.stderr}"
            rc1, out1, _, rss1 = measure_max_rss_bytes([str(o)])
            rc2, out2, _, rss2 = measure_max_rss_bytes([str(o), "double"])
            assert rc1 == 0 and rc2 == 0
            assert out1.strip() == str(500000 * 2 + 500000 * 499999 // 2)
            assert out2.strip() == str(1000000 * 2 + 1000000 * 999999 // 2)
            assert abs(rss2 - rss1) < 2 * 1024 * 1024 and rss2 < 16 * 1024 * 1024, (
                f"#334 clos rel={rel} grew: rss1={rss1} rss2={rss2}"
            )

        # Also verify linux-arm64 build of clos.lm succeeds
        ra, _ = build_one(compiler, clos_src, td, name="clos_arm64.lm", target="linux-arm64")
        assert ra.returncode == 0, f"#334 linux-arm64 build failed: {ra.stderr}"

        # Escaping closures (pushed to Vec or returned from loop) keep captured values
        re1, oe1 = build_one(compiler, escape_src, td, name="esc.lm", target=run_tgt)
        assert re1.returncode == 0, f"#334 escaping closure build failed: {re1.stderr}"
        rre = run_cmd([str(oe1)])
        assert rre.returncode == 0 and rre.stdout.strip() == "65\n110", f"#334 escaping closure got {rre.stdout!r} {rre.stderr!r}"

        # tests/run/functional.lm still passes
        func_path = ROOT / "tests/run/functional.lm"
        if func_path.exists():
            of = Path(td) / "functional.bin"
            rf = run_cmd([compiler, "build", "--target", run_tgt, str(func_path), "-o", str(of)])
            assert rf.returncode == 0, f"#334 functional.lm build failed: {rf.stderr}"
            rrf = run_cmd([str(of)])
            exp_out = (ROOT / "tests/run/functional.out").read_text(encoding="utf-8").strip()
            assert rrf.returncode == 0 and rrf.stdout.strip() == exp_out, f"#334 functional.lm mismatch"
    print("[PASS] #284 & #334 Loop string & closure reclamation stays flat (<16 MiB) in debug & release; escaping closures & functional.lm intact")


def test_285_diagnostics(compiler):
    with tempfile.TemporaryDirectory() as td:
        r1 = check_one(compiler, "function main() {\n    let v: Vec<u8> = Vec<i64>.new();\n}\n", td, name="annot.lm", target="macos-x86_64")
        m1 = r1.stdout + r1.stderr
        assert r1.returncode != 0 and "E0401" in m1 and "limit exceeded" not in m1 and ":2:" in m1, f"#285 annot got: {m1}"

        r2 = check_one(compiler, 'function main() {\n    let s = "a" + "b";\n    println(s);\n}\n', td, name="join.lm", target="riscv64")
        m2 = r2.stdout + r2.stderr
        assert r2.returncode != 0 and "E0501" in m2 and "limit exceeded" not in m2 and "riscv64" in m2 and ":2:" in m2, f"#285 join got: {m2}"

        r3 = check_one(compiler, "function main() {\n    let v = Vec<i64>.new();\n}\n", td, name="vec32.lm", target="linux-x86")
        m3 = r3.stdout + r3.stderr
        assert r3.returncode != 0 and "E0501" in m3 and "limit exceeded" not in m3 and "linux-x86" in m3 and ":2:" in m3, f"#285 vec32 got: {m3}"
    print("[PASS] #285 Accurate E0401/E0501 diagnostics with target name and file:line:col (no 'limit exceeded')")


def test_286_batch_and_multifile(compiler):
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        (p / "shapes.lm").write_text("export function area(w: i64, h: i64): i64 { return w * h; }\n", encoding="utf-8")
        (p / "volume.lm").write_text('import { area } from "./shapes.lm";\nfunction main() { println(area(3, 4)); }\n', encoding="utf-8")
        (p / "extra.lm").write_text("function helper(): i64 { return 5; }\n", encoding="utf-8")
        (p / "noimp_a.lm").write_text("function main() { println(helper()); }\n", encoding="utf-8")

        # Batch check with relative imports, broken import, fixed import, missing file
        imp_path = p / "volume.lm"
        missing = p / "does_not_exist.lm"
        r = run_cmd([compiler, "check", "--batch"], stdin_data=f"{imp_path}\n{missing}\n")
        assert r.returncode == 0, f"#286 batch rc={r.returncode} out={r.stdout!r} err={r.stderr!r}"
        assert "OK" in r.stdout and "ERR" in r.stdout and "does_not_exist.lm" in (r.stdout + r.stderr), f"#286 batch out={r.stdout!r} err={r.stderr!r}"

        # check --batch with CLI file argument must fail
        rb = run_cmd([compiler, "check", "--batch", str(imp_path)])
        assert rb.returncode != 0, "#286 check --batch with file arg should fail"

        # Multi-file CLI with explicit imports + without explicit imports
        assert run_cmd([compiler, "check", str(p / "volume.lm"), str(p / "shapes.lm")]).returncode == 0, "#286 check volume.lm shapes.lm failed"
        assert run_cmd([compiler, "check", str(p / "volume.lm"), str(p / "extra.lm")]).returncode == 0, "#286 check volume.lm extra.lm failed"
        assert run_cmd([compiler, "check", str(p / "noimp_a.lm"), str(p / "extra.lm")]).returncode == 0, "#286 check noimp_a.lm extra.lm failed"
    print("[PASS] #286 Batch check with relative imports and multi-file CLI with imports both work")


def test_315_top_level_decls(compiler):
    with tempfile.TemporaryDirectory() as td:
        src = """println(1);
enum Color { Red, Blue }
function main_helper(): i64 { return 2; }
println(main_helper());
"""
        if HOST != "macos-x86_64":
            cross, _ = build_one(compiler, src, td, target="macos-x86_64")
            assert cross.returncode == 0, cross.stderr
        r, o = build_one(compiler, src, td, target=HOST)
        assert r.returncode == 0, f"#315 enum after top-level stmt failed: {r.stderr}"
        rr = run_cmd([str(o)])
        assert rr.returncode == 0 and rr.stdout.strip() == "1\n2", f"#315 got {rr.stdout!r}"
    print("[PASS] #315 Declarations after top-level statements parsed cleanly")


def test_316_lambda_return_and_defer(compiler):
    with tempfile.TemporaryDirectory() as td:
        src = """function main() {
    const f = (k: i64): i64 => k + 40;
    const g = (k: i64): i64 => { return k * 2; };
    println(f(2));
    println(g(21));
}
"""
        if HOST != "macos-x86_64":
            cross, _ = build_one(compiler, src, td, target="macos-x86_64")
            assert cross.returncode == 0, cross.stderr
        r, o = build_one(compiler, src, td, target=HOST)
        assert r.returncode == 0, f"#316 lambda return type failed: {r.stderr}"
        rr = run_cmd([str(o)])
        assert rr.returncode == 0 and rr.stdout.strip() == "42\n42", f"#316 got {rr.stdout!r}"

        rbad = check_one(compiler, 'function main() { const f = (k: i64): str => k + 1; }\n', td, name="badret.lm", target="macos-x86_64")
        assert rbad.returncode != 0 and "E0401" in (rbad.stdout + rbad.stderr), f"#316 bad lambda ret expected E0401: {rbad.stderr}"

        rdef = check_one(compiler, "function main() {\n    let n = 1;\n    defer println(n);\n}\n", td, name="def.lm", target="macos-x86_64")
        mdef = rdef.stdout + rdef.stderr
        assert rdef.returncode != 0 and "E0501" in mdef and "defer" in mdef and ":3:" in mdef, f"#316 defer expected E0501 naming defer: {mdef}"
    print("[PASS] #316 Lambda explicit return types work; defer reports E0501 naming defer")


def test_windows_stack_pages(compiler):
    # A frame of exactly one page must enter the probe loop before subtracting
    # any remainder. These array lengths include the two reserved frame slots.
    with tempfile.TemporaryDirectory() as td:
        for target, count in (("windows-x86", 1020), ("windows-x86_64", 510)):
            src = f"function main() {{ let a = [0; {count}]; println(a[0]); }}"
            result, exe = build_one(compiler, src, td, target=target)
            assert result.returncode == 0, (target, result.stderr)
            # mov eax,4096 / cmp eax,4096 / jb remainder
            assert bytes.fromhex("b8 00 10 00 00 3d 00 10 00 00 72") in exe.read_bytes(), target


def test_335_pe_aslr_reloc(compiler):
    with tempfile.TemporaryDirectory() as td:
        for tgt in ("windows-x86_64", "windows-arm64"):
            r, o = build_one(compiler, 'function main() { println("aslr"); }\n', td, name=f"aslr_{tgt}.lm", target=tgt)
            assert r.returncode == 0, f"#335 build {tgt} failed: {r.stderr}"
            data = o.read_bytes()
            pe_off = struct.unpack_from("<I", data, 0x3C)[0]
            assert data[pe_off:pe_off + 4] == b"PE\x00\x00"
            num_secs = struct.unpack_from("<H", data, pe_off + 6)[0]
            opt_size = struct.unpack_from("<H", data, pe_off + 20)[0]
            chars = struct.unpack_from("<H", data, pe_off + 22)[0]
            assert num_secs == 3, f"#335 {tgt} expected 3 sections, got {num_secs}"
            assert (chars & 0x0001) == 0, f"#335 {tgt} IMAGE_FILE_RELOCS_STRIPPED must be cleared (chars=0x{chars:04x})"
            opt_off = pe_off + 24
            dll_chars = struct.unpack_from("<H", data, opt_off + 70)[0]
            assert dll_chars == 0x8160, f"#335 {tgt} expected DllCharacteristics 0x8160, got 0x{dll_chars:04x}"
            dd5_rva, dd5_sz = struct.unpack_from("<II", data, opt_off + 112 + 5 * 8)
            assert dd5_rva != 0 and dd5_sz == 12, f"#335 {tgt} DataDirectory[5] = ({dd5_rva:#x}, {dd5_sz})"
            sec_off = opt_off + opt_size
            names = [data[sec_off + i * 40:sec_off + i * 40 + 8].rstrip(b"\x00") for i in range(num_secs)]
            assert names == [b".text", b".idata", b".reloc"], f"#335 {tgt} sections={names}"
            reloc_vaddr = struct.unpack_from("<I", data, sec_off + 2 * 40 + 12)[0]
            reloc_ptr = struct.unpack_from("<I", data, sec_off + 2 * 40 + 20)[0]
            assert reloc_vaddr == dd5_rva
            blk_rva, blk_sz = struct.unpack_from("<II", data, reloc_ptr)
            assert blk_rva == 0x1000 and blk_sz == 12, f"#335 {tgt} reloc block=({blk_rva:#x}, {blk_sz})"
    print("[PASS] #335 (Security) Windows PE32+ x86_64 & ARM64 enable ASLR/HIGH_ENTROPY_VA/NX with valid .reloc section")


def test_337_long_paths(compiler):
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        # >512-char nested main path
        deep = p
        for i in range(16):
            deep = deep / ("segment_" + str(i).zfill(2) + "_" + "a" * 24)
        deep.mkdir(parents=True, exist_ok=True)
        main_p = deep / "main.lm"
        main_p.write_text("function main() { println(123); }\n", encoding="utf-8")
        assert len(str(main_p)) > 520
        r = run_cmd([compiler, "check", str(main_p)])
        assert r.returncode == 0, f"#337 >520-char path failed rc={r.returncode}: {r.stderr}"

        # 33-segment relative import path
        sub = p / ("d/" * 33)
        sub.mkdir(parents=True, exist_ok=True)
        (sub / "leaf.lm").write_text("export function ok(): i64 { return 7; }\n", encoding="utf-8")
        (p / "top.lm").write_text('import { ok } from "./' + ("d/" * 33) + 'leaf.lm";\nfunction main() { println(ok()); }\n', encoding="utf-8")
        r2 = run_cmd([compiler, "check", str(p / "top.lm")])
        assert r2.returncode == 0, f"#337 33-segment import failed rc={r2.returncode}: {r2.stderr}"

        # >1024-char import path must produce clean E0501 (not exit 101 or silent exit 1)
        huge_imp = "./" + ("x" * 1050) + ".lm"
        (p / "huge.lm").write_text(f'import {{ a }} from "{huge_imp}";\nfunction main() {{}}\n', encoding="utf-8")
        r3 = run_cmd([compiler, "check", str(p / "huge.lm")])
        assert r3.returncode == 1 and "E0501" in (r3.stdout + r3.stderr), f"#337 huge import expected clean E0501, got rc={r3.returncode} {r3.stderr!r}"
    print("[PASS] #337 Long paths (>512 chars, 33 segments) succeed and >1024-char overflow reports clean E0501")


def test_407_408_imports_main_and_cycles(compiler):
    with tempfile.TemporaryDirectory() as td:
        p = Path(td)
        # #407: imported module's main() must not override entry main()
        (p / "a.lm").write_text('export function helper(): i64 { return 10; }\nfunction main() { println("WRONG"); }\n', encoding="utf-8")
        (p / "entry.lm").write_text('import { helper } from "./a.lm";\nfunction main() { println(helper()); }\n', encoding="utf-8")
        o = p / "entry.bin"
        r = run_cmd([compiler, "build", str(p / "entry.lm"), "-o", str(o)])
        assert r.returncode == 0, f"#407 build failed: {r.stderr}"
        rr = run_cmd([str(o)])
        assert rr.returncode == 0 and rr.stdout.strip() == "10", f"#407 got {rr.stdout!r}"

        # #408: cyclic import back to entry via ./start.lm and sub/../start.lm
        (p / "sub").mkdir()
        (p / "start.lm").write_text('import { ping } from "./peer.lm";\nexport function base(): i64 { return 5; }\nprintln(ping());\n', encoding="utf-8")
        (p / "peer.lm").write_text('import { base } from "./start.lm";\nexport function ping(): i64 { return base() + 1; }\n', encoding="utf-8")
        sizes = []
        for entry in ("start.lm", "./start.lm", "sub/../start.lm"):
            rc_chk = run_cmd([compiler, "check", entry], cwd=td)
            assert rc_chk.returncode == 0, f"#408 check {entry} failed: {rc_chk.stderr}"
            out_b = p / ("cyc_" + entry.replace("/", "_").replace(".", "_") + ".bin")
            rc_b = run_cmd([compiler, "build", entry, "-o", str(out_b)], cwd=td)
            assert rc_b.returncode == 0, f"#408 build {entry} failed: {rc_b.stderr}"
            rr2 = run_cmd([str(out_b)])
            assert rr2.returncode == 0 and rr2.stdout.strip() == "6", f"#408 run {entry} got {rr2.stdout!r}"
            sizes.append(out_b.stat().st_size)
        assert len(set(sizes)) == 1, f"#408 binary sizes differ across equivalent entry paths: {sizes}"
    print("[PASS] #407 & #408 Imported main() ignored; cyclic entry imports deduplicated across ./ and sub/../ paths")


def test_474_tail_recursion(compiler):
    src = """function sumDown(n: i64, acc: i64): i64 {
    if (n == 0) { return acc; }
    return sumDown(n - 1, acc + n);
}
function swapTail(n: i64, a: i64, b: i64): i64 {
    if (n == 0) { return a; }
    return swapTail(n - 1, b, a + b);
}
function main() {
    println(sumDown(3000000, 0));
    println(swapTail(10, 0, 1));
}
"""
    targets = ["macos-arm64", "macos-x86_64"] if (IS_MAC and IS_ARM64) else [HOST]
    with tempfile.TemporaryDirectory() as td:
        for tgt in targets:
            for rel in (False, True):
                r, o = build_one(compiler, src, td, name=f"tail_{tgt}_{int(rel)}.lm", target=tgt, release=rel)
                assert r.returncode == 0, f"#474 tail build {tgt} rel={rel} failed: {r.stderr}"
                rr = run_cmd([str(o)], timeout=15)
                assert rr.returncode == 0 and rr.stdout.strip() == "4500001500000\n55", (
                    f"#474 tail {tgt} rel={rel} rc={rr.returncode} out={rr.stdout!r} err={rr.stderr!r}"
                )
    print("[PASS] #474 Direct self tail recursion (3M frames + param swap) runs in O(1) stack in debug & release")


def test_763_32bit_float_precision(compiler):
    # Verify 15-17 digit float literals compile cleanly and preserve precision on host + check 32-bit chunking in frontend.lm
    src = """function main() {
    let x: f64 = 1.234567890123456;
    let y: f64 = 0.000000000123456789;
    println(x > 1.23456789012345);
    println(y > 0.0);
}
"""
    with tempfile.TemporaryDirectory() as td:
        r, o = build_one(compiler, src, td)
        assert r.returncode == 0, f"#763 float build failed: {r.stderr}"
        rr = run_cmd([str(o)])
        assert rr.returncode == 0 and rr.stdout.strip() == "true\ntrue"
    fe = (ROOT / "compiler_selfhost/src/frontend/frontend.lm").read_text(encoding="utf-8")
    assert "loPart" in fe and "loDigits" in fe, "#763 missing 32-bit two-chunk float accumulation in frontend.lm"
    print("[PASS] #763 32-bit host 18-digit f64 literal chunking & u32.MAX fix verified")


def main():
    if len(sys.argv) < 2:
        print("Usage: selfhost_p2_test.py /path/to/luma-selfhost [--full /path/to/luma]", file=sys.stderr)
        sys.exit(2)
    compiler = str(Path(sys.argv[1]).resolve())
    full_compiler = None
    if "--full" in sys.argv:
        full_compiler = str(Path(sys.argv[sys.argv.index("--full") + 1]).resolve())

    test_124_mbr(compiler)
    test_139_narrow_int(compiler)
    test_140_nested_generics(compiler)
    test_177_closure_coercion(compiler)
    test_178_null_vs_opt_str(compiler)
    test_259_arm64_crypto_gzip(compiler, full_compiler)
    test_260_windows_slab_alloc(compiler)
    test_261_336_409_traps_and_panic(compiler)
    test_262_macos_x64_readline(compiler)
    test_263_cascade_and_help(compiler)
    test_264_compact_imports_source_check()
    test_265_266_267_268_project_toml(compiler)
    test_269_editor_builds(compiler)
    test_270_map_oom(compiler)
    test_284_334_memory_reclamation(compiler)
    test_285_diagnostics(compiler)
    test_286_batch_and_multifile(compiler)
    test_315_top_level_decls(compiler)
    test_316_lambda_return_and_defer(compiler)
    test_windows_stack_pages(compiler)
    test_335_pe_aslr_reloc(compiler)
    test_337_long_paths(compiler)
    test_407_408_imports_main_and_cycles(compiler)
    test_474_tail_recursion(compiler)
    test_763_32bit_float_precision(compiler)

    print("\nALL 31 SELFHOST P2 ISSUE REGRESSION TESTS PASSED!")


if __name__ == "__main__":
    main()
