#!/usr/bin/env python3
"""End-to-end regression suite for Phase 2 (match/trait/async), Phase 3 (crypto/gzip/DNS/IPv6),
and Phase 4 (9-version builtin SSL/TLS/DTLS + OpenSSL interop)."""

import gzip
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LUMA = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build", "luma")


def build_and_run(td: str, name: str, src: str, args=None, *, flags=()) -> str:
    lm = os.path.join(td, f"{name}.lm")
    exe = os.path.join(td, f"{name}.bin")
    open(lm, "w").write(src)
    subprocess.check_call([LUMA, "build", *flags, lm, "-o", exe], stdout=subprocess.DEVNULL)
    r = subprocess.run([exe] + (args or []), capture_output=True, text=True, timeout=10)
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


def test_phase4_tls_9versions(td: str):
    port = 19510
    srv_lm = os.path.join(td, "tls_srv.lm")
    cli_lm = os.path.join(td, "tls_cli.lm")
    srv_bin = os.path.join(td, "tls_srv")
    cli_bin = os.path.join(td, "tls_cli")
    open(srv_lm, "w").write(f"""
import * as tls from "tls";
import * as os from "os";
function main(): i64 {{
    const mode = os.argStr(1);
    const ver = os.argStr(2);
    let v: i64 = 0x0304;
    if (ver == "1.2") {{ v = 0x0303; }}
    else if (ver == "1.1") {{ v = 0x0302; }}
    else if (ver == "1.0") {{ v = 0x0301; }}
    else if (ver == "ssl3") {{ v = 0x0300; }}
    else if (ver == "ssl2") {{ v = 0x0002; }}
    else if (ver == "d1.3") {{ v = 0xFEFC; }}
    else if (ver == "d1.2") {{ v = 0xFEFD; }}
    else if (ver == "d1.0") {{ v = 0xFEFF; }}
    let srv: i64 = -1;
    let c: i64 = -1;
    if (mode == "default") {{ srv = tls.listen("127.0.0.1", {port}, "", ""); c = tls.accept(srv); }}
    else if (mode == "dtls") {{ srv = tls.dtlsListen("127.0.0.1", {port}, "", "", v, v); c = tls.dtlsAccept(srv); }}
    else {{ srv = tls.listenVersion("127.0.0.1", {port}, "", "", v, v); c = tls.accept(srv); }}
    if (c < 0) {{ println("ERR"); tls.close(srv); return 1; }}
    if (tls.accept(c) != -1 || tls.dtlsAccept(c) != -1) {{ println("BAD_ACCEPT"); tls.close(c); tls.close(srv); return 2; }}
    const msg = tls.recv(c, 256);
    tls.send(c, "PONG");
    print(tls.protocolVersion(c)); print(":"); println(msg);
    tls.close(c); tls.close(srv);
    return 0;
}}
""")
    open(cli_lm, "w").write(f"""
import * as tls from "tls";
import * as os from "os";
function main(): i64 {{
    const mode = os.argStr(1);
    const ver = os.argStr(2);
    let v: i64 = 0x0304;
    if (ver == "1.2") {{ v = 0x0303; }}
    else if (ver == "1.1") {{ v = 0x0302; }}
    else if (ver == "1.0") {{ v = 0x0301; }}
    else if (ver == "ssl3") {{ v = 0x0300; }}
    else if (ver == "ssl2") {{ v = 0x0002; }}
    else if (ver == "d1.3") {{ v = 0xFEFC; }}
    else if (ver == "d1.2") {{ v = 0xFEFD; }}
    else if (ver == "d1.0") {{ v = 0xFEFF; }}
    let c: i64 = -1;
    if (mode == "default") {{ c = tls.connect("127.0.0.1", {port}); }}
    else if (mode == "dtls") {{ c = tls.dtlsConnect("127.0.0.1", {port}, v, v); }}
    else {{ c = tls.connectVersion("127.0.0.1", {port}, v, v); }}
    if (c < 0) {{ println("ERR"); return 1; }}
    if (tls.accept(c) != -1 || tls.dtlsAccept(c) != -1) {{ println("BAD_ACCEPT"); tls.close(c); return 2; }}
    tls.send(c, "PING");
    const rep = tls.recv(c, 256);
    print(tls.protocolVersion(c)); print(":"); println(rep);
    tls.close(c);
    return 0;
}}
""")
    subprocess.check_call([LUMA, "build", srv_lm, "-o", srv_bin], stdout=subprocess.DEVNULL)
    subprocess.check_call([LUMA, "build", cli_lm, "-o", cli_bin], stdout=subprocess.DEVNULL)

    cases = [
        ("default", "1.3", "default", "1.3", 0x0304),
        ("tcp", "1.3", "tcp", "1.3", 0x0304),
        ("tcp", "1.2", "tcp", "1.2", 0x0303),
        ("tcp", "1.1", "tcp", "1.1", 0x0302),
        ("tcp", "1.0", "tcp", "1.0", 0x0301),
        ("tcp", "ssl3", "tcp", "ssl3", 0x0300),
        ("tcp", "ssl2", "tcp", "ssl2", 0x0002),
        ("dtls", "d1.3", "dtls", "d1.3", 0xFEFC),
        ("dtls", "d1.2", "dtls", "d1.2", 0xFEFD),
        ("dtls", "d1.0", "dtls", "d1.0", 0xFEFF),
    ]
    for sm, sv, cm, cv, exp_v in cases:
        ps = subprocess.Popen([srv_bin, sm, sv], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        time.sleep(0.05)
        pc = subprocess.Popen([cli_bin, cm, cv], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        co, _ = pc.communicate(timeout=3)
        so, _ = ps.communicate(timeout=2)
        assert ps.returncode == 0 and pc.returncode == 0, (sm, sv, so, co)
        assert so.strip() == f"{exp_v}:PING" and co.strip() == f"{exp_v}:PONG", (sm, sv, so, co)

    # Security boundary: default tls.listen must reject legacy TLS 1.0
    ps = subprocess.Popen([srv_bin, "default", "1.3"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    time.sleep(0.05)
    pc = subprocess.Popen([cli_bin, "tcp", "1.0"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    co, _ = pc.communicate(timeout=3)
    so, _ = ps.communicate(timeout=2)
    assert ps.returncode != 0 and pc.returncode != 0, (so, co)
    print("[PASS] Phase 4: All 9 SSL/TLS/DTLS versions + strict TLS 1.2+ security default")

    if shutil.which("openssl"):
        for sm, sv, flag in [("tcp", "1.3", "-tls1_3"), ("tcp", "1.2", "-tls1_2"), ("dtls", "d1.2", "-dtls1_2")]:
            ps = subprocess.Popen([srv_bin, sm, sv], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            time.sleep(0.08)
            pc = subprocess.Popen(
                ["openssl", "s_client", "-connect", f"127.0.0.1:{port}", flag, "-quiet"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            co, ce = pc.communicate(input="OSSL_OK\n", timeout=4)
            so, _ = ps.communicate(timeout=2)
            assert ps.returncode == 0 and "OSSL_OK" in so and "PONG" in co, (flag, so, co, ce)
        print("[PASS] Phase 4: OpenSSL CLI interop (TLS 1.3, TLS 1.2, DTLS 1.2)")


def test_tls_handle_kinds(td: str):
    # GHSA-pc35-v4hg-2rpw: listener handles must be rejected by connection operations
    # (never reading plaintext UDP packets or sending to a listening socket), and
    # accept/dtlsAccept must reject connection handles and mismatched listener kinds.
    tcp_port = 19512
    dtls_port = 19522
    tcpkind_src = f"""
import * as tls from "tls";
function main() {{
    const l = tls.listen("127.0.0.1", {tcp_port}, "", "");
    println(l);
    println(tls.send(200, "abc"));
    println(tls.recv(l, 10).len());
    println(tls.send(l, "abc"));
    println("end");
    tls.close(l);
}}
"""
    for flags in ([], ["--release", "--single-core"]):
        out = build_and_run(td, "tls_tcpkind", tcpkind_src, flags=flags)
        assert out == "1\n-1\n0\n-1\nend\n", (flags, out)

    for i, flags in enumerate(([], ["--release", "--single-core"])):
        dp = dtls_port + i
        tp = tcp_port + i
        kinds_lm = os.path.join(td, f"tls_kinds_{i}.lm")
        kinds_bin = os.path.join(td, f"tls_kinds_{i}")
        open(kinds_lm, "w").write(f"""
import * as tls from "tls";
import * as fs from "fs";
function main(): i64 {{
    const l = tls.listen("127.0.0.1", {tp}, "", "");
    const dl = tls.dtlsListen("127.0.0.1", {dp}, "", "", 0xFEFD, 0xFEFD);
    if (l < 0 || dl < 0) {{ println("LISTEN_ERR"); return 1; }}
    println("ready");
    const _ = fs.readLine();

    let buf: u8[16] = [65; 16];
    let out: u8[16] = [0; 16];
    if (tls.recv(dl, 100).len() != 0) {{ println("DTLS_RECV_LEAK"); return 2; }}
    if (tls.recv(dl, 100).len() != tls.recv(200, 100).len()) {{ println("DTLS_RECV_DIFF"); return 3; }}
    if (tls.recvBytes(dl, out) != tls.recvBytes(200, out)) {{ println("DTLS_RECVB_DIFF"); return 4; }}
    if (tls.send(dl, "abc") != tls.send(200, "abc")) {{ println("DTLS_SEND_DIFF"); return 5; }}
    if (tls.sendBytes(dl, buf, 4) != tls.sendBytes(200, buf, 4)) {{ println("DTLS_SENDB_DIFF"); return 6; }}
    if (tls.protocolVersion(dl) != -1 || tls.protocolVersion(dl) != tls.protocolVersion(200)) {{ println("DTLS_VER_DIFF"); return 7; }}

    if (tls.recv(l, 100).len() != tls.recv(200, 100).len()) {{ println("TCP_RECV_DIFF"); return 8; }}
    if (tls.recvBytes(l, out) != tls.recvBytes(200, out)) {{ println("TCP_RECVB_DIFF"); return 9; }}
    if (tls.send(l, "abc") != tls.send(200, "abc")) {{ println("TCP_SEND_DIFF"); return 10; }}
    if (tls.sendBytes(l, buf, 4) != tls.sendBytes(200, buf, 4)) {{ println("TCP_SENDB_DIFF"); return 11; }}
    if (tls.protocolVersion(l) != -1 || tls.protocolVersion(l) != tls.protocolVersion(200)) {{ println("TCP_VER_DIFF"); return 12; }}

    if (tls.dtlsAccept(l) != -1 || tls.accept(dl) != -1) {{ println("CROSS_ACCEPT"); return 13; }}
    if (tls.close(l) != 0 || tls.close(dl) != 0) {{ println("CLOSE_ERR"); return 14; }}
    if (tls.close(l) != -1 || tls.close(dl) != -1 || tls.close(200) != -1) {{ println("RECLOSE_ERR"); return 15; }}

    // Boundary handles (signed/unsigned extremes and table edges) + stale closed handles
    const imin: i64 = -9223372036854775807 - 1;
    const imax: i64 = 9223372036854775807;
    let bad: i64[9] = [imin, -1, 0, l, dl, 255, 256, 1000000, imax];
    for (let k = 0; k < 9; k += 1) {{
        const h = bad[k];
        if (tls.send(h, "x") != -1 || tls.sendBytes(h, buf, 4) != -1) {{ println("BAD_SEND"); return 16; }}
        if (tls.recv(h, 16).len() != 0 || tls.recvBytes(h, out) != -1) {{ println("BAD_RECV"); return 17; }}
        if (tls.protocolVersion(h) != -1 || tls.accept(h) != -1 || tls.dtlsAccept(h) != -1) {{ println("BAD_OP"); return 18; }}
        if (tls.close(h) != -1) {{ println("BAD_CLOSE"); return 19; }}
    }}

    // Reusing closed TCP listener slot 1 as DTLS listener must enforce new kind
    const dl2 = tls.dtlsListen("127.0.0.1", {dp + 20}, "", "", 0xFEFD, 0xFEFD);
    if (dl2 != 1 || tls.accept(dl2) != -1 || tls.send(dl2, "x") != -1 || tls.recv(dl2, 16).len() != 0) {{
        println("REUSE_ERR");
        return 20;
    }}
    if (tls.close(dl2) != 0 || tls.close(dl2) != -1) {{ println("REUSE_CLOSE"); return 21; }}
    println("OK");
    return 0;
}}
""")
        subprocess.check_call([LUMA, "build", *flags, kinds_lm, "-o", kinds_bin], stdout=subprocess.DEVNULL)
        p = subprocess.Popen(
            [kinds_bin],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        ready = p.stdout.readline()
        assert ready.strip() == "ready", (flags, ready)
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.sendto(bytes([23, 254, 253, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5]) + b"clear", ("127.0.0.1", dp))
        s.close()
        out, err = p.communicate(input="\n", timeout=10)
        assert p.returncode == 0 and out.strip() == "OK", (flags, p.returncode, out, err)
    print("[PASS] Phase 4: TLS/DTLS handle kind validation (listener vs connection isolation)")


def main():
    with tempfile.TemporaryDirectory() as td:
        test_core_language(td)
        test_phase3_stdlib(td)
        test_chacha_blocks(td)
        test_crc32_lengths(td)
        test_phase4_tls_9versions(td)
        test_tls_handle_kinds(td)


if __name__ == "__main__":
    main()
