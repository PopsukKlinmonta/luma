#!/usr/bin/env python3
"""Regression test for TLS/DTLS server certificate and private key validation (GHSA-7p6j-3xgj-8h33)."""

import argparse
import base64
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]

HARNESS_SRC = r"""
import * as fs from "fs";
import * as net from "net";
import * as os from "os";
import * as tls from "tls";

function parseInt(s: str): i64 {
    let v: i64 = 0;
    for (let i: i64 = 0; i < s.len(); i += 1) {
        const c = (s[i] as i64) - 48;
        if (c >= 0 && c <= 9) { v = v * 10 + c; }
    }
    return v;
}

function readOrEmpty(path: str): str {
    if (path == "-") { return ""; }
    let buf: u8[8192] = [0; 8192];
    const n = fs.readBytes(path, buf);
    if (n < 0) { os.exit(9); }
    let sb = StringBuilder.new();
    for (let i: i64 = 0; i < n; i += 1) {
        sb.appendByte(buf[i]);
    }
    return sb.toString();
}

function main(): i64 {
    const mode = os.argStr(1);
    const port = parseInt(os.argStr(2));
    const cert = readOrEmpty(os.argStr(3));
    const key = readOrEmpty(os.argStr(4));

    if (mode == "listen") {
        const s = tls.listen("127.0.0.1", port, cert, key);
        println(s);
        if (s >= 0) { tls.close(s); }
        return 0;
    }
    if (mode == "listen_ver") {
        const s = tls.listenVersion("127.0.0.1", port, cert, key, 0x0303, 0x0304);
        println(s);
        if (s >= 0) { tls.close(s); }
        return 0;
    }
    if (mode == "dtls") {
        const s = tls.dtlsListen("127.0.0.1", port, cert, key, 0xFEFD, 0xFEFC);
        println(s);
        if (s >= 0) { tls.close(s); }
        return 0;
    }
    if (mode == "wrapfd") {
        const c = tls.wrapFd(-1, 1, cert, key, 0x0303, 0x0304);
        println(c);
        if (c >= 0) { tls.close(c); }
        return 0;
    }
    if (mode == "leak") {
        for (let i: i64 = 0; i < 300; i += 1) {
            const bad = tls.listen("127.0.0.1", port, cert, "");
            if (bad >= 0) { println("BAD_OK"); return 1; }
        }
        const ok = tls.listen("127.0.0.1", port, cert, key);
        println(ok);
        if (ok >= 0) { tls.close(ok); }
        return 0;
    }
    if (mode == "wrapfd_keep_fd") {
        const lfd = net.tcpListen("127.0.0.1", 0);
        if (lfd < 0) { println("LFD_FAIL"); return 2; }
        for (let i: i64 = 0; i < 300; i += 1) {
            const bad = tls.wrapFd(lfd, 1, cert, "", 0x0303, 0x0304);
            if (bad >= 0) { println("BAD_OK"); return 3; }
        }
        const rc = net.close(lfd);
        println(rc);
        return 0;
    }
    if (mode == "serve_tls") {
        const s = tls.listen("127.0.0.1", port, cert, key);
        if (s < 0) { println("LISTEN_FAIL"); return 2; }
        println("READY");
        const c = tls.accept(s);
        if (c < 0) { println("ACCEPT_FAIL"); tls.close(s); return 3; }
        const msg = tls.recv(c, 64);
        tls.send(c, "OK_TLS\n");
        println(msg);
        tls.close(c);
        tls.close(s);
        return 0;
    }
    if (mode == "serve_dtls") {
        const s = tls.dtlsListen("127.0.0.1", port, cert, key, 0xFEFD, 0xFEFD);
        if (s < 0) { println("LISTEN_FAIL"); return 2; }
        println("READY");
        const c = tls.dtlsAccept(s);
        if (c < 0) { println("ACCEPT_FAIL"); tls.close(s); return 3; }
        const msg = tls.recv(c, 64);
        tls.send(c, "OK_DTLS\n");
        println(msg);
        tls.close(c);
        tls.close(s);
        return 0;
    }
    if (mode == "serve_wrapfd") {
        const lfd = net.tcpListen("127.0.0.1", port);
        if (lfd < 0) { println("TCP_FAIL"); return 2; }
        println("READY");
        const cfd = net.tcpAccept(lfd);
        if (cfd < 0) { println("TCP_ACC_FAIL"); net.close(lfd); return 3; }
        const c = tls.wrapFd(cfd, 1, cert, key, 0x0303, 0x0304);
        if (c < 0) { println("WRAP_FAIL"); net.close(cfd); net.close(lfd); return 4; }
        const msg = tls.recv(c, 64);
        tls.send(c, "OK_WRAP\n");
        println(msg);
        tls.close(c);
        net.close(cfd);
        net.close(lfd);
        return 0;
    }
    return 99;
}
"""


def free_port(kind=socket.SOCK_STREAM):
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def gen_cert(td: Path, name: str, keyargs, subj="/CN=localhost", extra=()):
    cert = td / f"{name}.crt"
    key = td / f"{name}.key"
    subprocess.check_call(
        ["openssl", "req", "-x509", "-nodes", *keyargs, "-subj", subj, "-days", "30",
         "-keyout", str(key), "-out", str(cert), *extra],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return str(cert), str(key)


def der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    if n < 0x100:
        return bytes([0x81, n])
    return bytes([0x82, (n >> 8) & 0xFF, n & 0xFF])


def der_tlv(tag: int, val: bytes) -> bytes:
    return bytes([tag]) + der_len(len(val)) + val


def pem_wrap(label: str, der: bytes) -> str:
    b64 = base64.b64encode(der).decode()
    lines = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return f"-----BEGIN {label}-----\n" + "\n".join(lines) + f"\n-----END {label}-----\n"


def build_ed25519_cert(pub32: bytes, *, spki_unused: int = 0, sig_tlv: bytes | None = None,
                       tbs_extra: bytes = b"", ver_tlv: bytes | None = None,
                       serial_tlv: bytes | None = None, target_len: int | None = None) -> bytes:
    if ver_tlv is None:
        ver_tlv = der_tlv(0xA0, der_tlv(0x02, bytes([2])))
    if serial_tlv is None:
        serial_tlv = der_tlv(0x02, bytes([1]))
    alg = der_tlv(0x30, bytes([0x06, 0x03, 0x2b, 0x65, 0x70]))
    name = der_tlv(0x30, der_tlv(0x31, der_tlv(0x30, bytes([0x06, 0x03, 0x55, 0x04, 0x03, 0x0c, 0x04]) + b"test")))
    val = der_tlv(0x30, bytes([0x17, 0x0d]) + b"250101000000Z" + bytes([0x17, 0x0d]) + b"350101000000Z")
    spki = der_tlv(0x30, alg + der_tlv(0x03, bytes([spki_unused]) + pub32))
    if sig_tlv is None:
        sig_tlv = der_tlv(0x03, bytes([0]) + b"\x00" * 64)
    if target_len is not None:
        base_tbs = ver_tlv + serial_tlv + alg + name + val + name + spki
        for pad in range(0, 1100):
            ext = der_tlv(0xA3, der_tlv(0x30, der_tlv(0x30, bytes([0x06, 0x03, 0x55, 0x1d, 0x0e]) + der_tlv(0x04, b"A" * pad))))
            full = der_tlv(0x30, der_tlv(0x30, base_tbs + ext) + alg + sig_tlv)
            if len(full) == target_len:
                return full
        raise RuntimeError(f"cannot build cert of exact len {target_len}")
    return der_tlv(0x30, der_tlv(0x30, ver_tlv + serial_tlv + alg + name + val + name + spki + tbs_extra) + alg + sig_tlv)


def build_ed25519_pkcs8(seed32: bytes, pub32: bytes, target_len: int) -> bytes:
    v = der_tlv(0x02, bytes([1]))
    alg = der_tlv(0x30, bytes([0x06, 0x03, 0x2b, 0x65, 0x70]))
    priv = der_tlv(0x04, der_tlv(0x04, seed32))
    pub = der_tlv(0x81, bytes([0]) + pub32)
    for pad in range(0, 200):
        attr = der_tlv(0xA0, der_tlv(0x30, b"B" * pad))
        full = der_tlv(0x30, v + alg + priv + attr + pub)
        if len(full) == target_len:
            return full
    raise RuntimeError(f"cannot build pkcs8 of exact len {target_len}")


def make_v2_pkcs8(v1_key_pem: str, pub32: bytes) -> str:
    lines = [l.strip() for l in v1_key_pem.splitlines() if l.strip() and not l.startswith("-----")]
    der = base64.b64decode("".join(lines))
    assert der[:5] == bytes([0x30, 0x2e, 0x02, 0x01, 0x00])
    inner = bytes([0x02, 0x01, 0x01]) + der[5:] + bytes([0x81, 0x21, 0x00]) + pub32
    v2 = bytes([0x30, len(inner)]) + inner
    return f"-----BEGIN PRIVATE KEY-----\n{base64.b64encode(v2).decode()}\n-----END PRIVATE KEY-----\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", nargs="?", default=str(ROOT / "build" / "luma"))
    parser.add_argument("--target")
    parser.add_argument("--release", action="store_true")
    parser.add_argument("--runner", nargs="*", default=[])
    args = parser.parse_args()

    if not shutil.which("openssl"):
        print("SKIP tls_cert_validation (openssl not found)")
        return

    build_cmd = [args.compiler, "build"]
    if args.release:
        build_cmd.append("--release")
    if args.target:
        build_cmd.extend(["--target", args.target])
    runner = list(args.runner)
    if not runner and sys.platform == "darwin" and args.target == "macos-x86_64":
        runner = ["arch", "-x86_64"]

    with tempfile.TemporaryDirectory(prefix="luma_tls_cert_") as tmp:
        td = Path(tmp)
        ed_cert, ed_key = gen_cert(td, "ed1", ["-newkey", "ed25519"], "/CN=localhost")
        ed2_cert, ed2_key = gen_cert(td, "ed2", ["-newkey", "ed25519"], "/CN=other")
        rsa_cert, rsa_key = gen_cert(td, "rsa", ["-newkey", "rsa:2048"], "/CN=localhost")
        p256_cert, p256_key = gen_cert(
            td, "p256", ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1"], "/CN=localhost"
        )
        # Certificate over 1024-byte DER limit (>1189 bytes)
        big_san = ",".join(f"DNS:host{i}.example.invalid" for i in range(45))
        big_cert, big_key = gen_cert(
            td, "big", ["-newkey", "ed25519"], "/CN=bigcert",
            ["-addext", f"subjectAltName={big_san}"],
        )
        big_der = base64.b64decode(
            "".join(l for l in Path(big_cert).read_text().splitlines() if not l.startswith("-----"))
        )
        assert len(big_der) > 1024

        ed_cert_txt = Path(ed_cert).read_text()
        ed_key_txt = Path(ed_key).read_text()
        ed_cert_der = base64.b64decode(
            "".join(l for l in ed_cert_txt.splitlines() if not l.startswith("-----"))
        )
        ed_key_der = base64.b64decode(
            "".join(l for l in ed_key_txt.splitlines() if not l.startswith("-----"))
        )
        ed_seed32 = ed_key_der[-32:]
        pub_pem = subprocess.check_output(["openssl", "x509", "-in", ed_cert, "-pubkey", "-noout"], text=True)
        pub32 = base64.b64decode("".join(l for l in pub_pem.splitlines() if not l.startswith("-----")))[-32:]

        def write_pem(name: str, text: str) -> str:
            p = td / name
            p.write_text(text)
            return str(p)

        v2_good_key = write_pem("v2_good.key", make_v2_pkcs8(ed_key_txt, pub32))
        v2_bad_key = write_pem("v2_bad.key", make_v2_pkcs8(ed_key_txt, bytes([pub32[0] ^ 1]) + pub32[1:]))
        blank_cert = write_pem("blank.crt", "\n\n" + ed_cert_txt)
        blank_key = write_pem("blank.key", "\n" + ed_key_txt)
        text_cert = write_pem("text.crt", "Bag Attributes\nSubject: CN=localhost\n\n" + ed_cert_txt)
        text_key = write_pem("text.key", "Comment: key file\n" + ed_key_txt)
        crlf_cert = write_pem("crlf.crt", ed_cert_txt.replace("\n", "\r\n"))
        crlf_key = write_pem("crlf.key", ed_key_txt.replace("\n", "\r\n"))
        combined_pem = write_pem("combined.pem", ed_cert_txt + "\n" + ed_key_txt)
        noend_cert = write_pem("noend.crt", ed_cert_txt.split("-----END CERTIFICATE-----")[0])
        noend_key = write_pem("noend.key", ed_key_txt.split("-----END PRIVATE KEY-----")[0])
        wrongend_cert = write_pem(
            "wrongend.crt", ed_cert_txt.replace("-----END CERTIFICATE-----", "-----END PRIVATE KEY-----")
        )
        prefix_begin_cert = write_pem("prefix_begin.crt", "foo" + ed_cert_txt)
        suffix_begin_cert = write_pem(
            "suffix_begin.crt", ed_cert_txt.replace("-----BEGIN CERTIFICATE-----", "-----BEGIN CERTIFICATE-----extra")
        )
        badb64_cert = write_pem("badb64.crt", "-----BEGIN CERTIFICATE-----\nAB==\n-----END CERTIFICATE-----\n")
        only_nl = write_pem("only_nl.pem", "\n")
        cert_1024 = write_pem("cert_1024.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, target_len=1024)))
        cert_1025 = write_pem("cert_1025.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, target_len=1025)))
        key_128 = write_pem("key_128.key", pem_wrap("PRIVATE KEY", build_ed25519_pkcs8(ed_seed32, pub32, 128)))
        key_129 = write_pem("key_129.key", pem_wrap("PRIVATE KEY", build_ed25519_pkcs8(ed_seed32, pub32, 129)))
        v1_cert = write_pem("v1.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, ver_tlv=b"")))
        der_indef_cert = write_pem("der_indef.crt", pem_wrap("CERTIFICATE", b"\x30\x80" + ed_cert_der[4:] + b"\x00\x00"))
        der_noncanon_cert = write_pem("der_noncanon.crt", pem_wrap("CERTIFICATE", b"\x30\x81\x05\x02\x01\x00\x02\x01\x00"))
        trailing_cert = write_pem("trailing.crt", pem_wrap("CERTIFICATE", ed_cert_der + b"\x00"))
        spki_unused_cert = write_pem("spki_unused.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, spki_unused=7)))
        sig_empty_cert = write_pem("sig_empty.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, sig_tlv=b"\x03\x00")))
        sig_bad_unused_cert = write_pem("sig_bad_unused.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, sig_tlv=b"\x03\x02\x08\x00")))
        tbs_garbage_cert = write_pem("tbs_garbage.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, tbs_extra=b"\xff\xff\xff")))
        tbs_bad_ver_cert = write_pem("tbs_bad_ver.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, ver_tlv=b"\xa0\x00")))
        tbs_empty_ser_cert = write_pem("tbs_empty_ser.crt", pem_wrap("CERTIFICATE", build_ed25519_cert(pub32, serial_tlv=b"\x02\x00")))

        lm = td / "harness.lm"
        exe = td / "harness"
        lm.write_text(HARNESS_SRC)
        subprocess.check_call([*build_cmd, str(lm), "-o", str(exe)], stdout=subprocess.DEVNULL)

        def run_case(mode: str, port: int, cert: str, key: str, timeout: int = 10) -> int:
            r = subprocess.run([*runner, str(exe), mode, str(port), cert, key],
                               capture_output=True, text=True, timeout=timeout)
            assert r.returncode == 0, (mode, cert, key, r.returncode, r.stdout, r.stderr)
            return int(r.stdout.strip())

        # First invocation allows for macOS Gatekeeper warmup on newly built Mach-O.
        assert run_case("listen", 0, "-", "-", timeout=25) >= 0

        bad_pairs = [
            ("rsa", rsa_cert, rsa_key),
            ("p256", p256_cert, p256_key),
            ("noend_cert", noend_cert, ed_key),
            ("noend_key", ed_cert, noend_key),
            ("wrongend_cert", wrongend_cert, ed_key),
            ("prefix_begin", prefix_begin_cert, ed_key),
            ("suffix_begin", suffix_begin_cert, ed_key),
            ("mismatch_key", ed_cert, ed2_key),
            ("cert_no_key", ed_cert, "-"),
            ("key_no_cert", "-", ed_key),
            ("big_cert", big_cert, big_key),
            ("cert_1025", cert_1025, ed_key),
            ("key_129", ed_cert, key_129),
            ("v2_bad_pub", ed_cert, v2_bad_key),
            ("bad_b64", badb64_cert, ed_key),
            ("only_nl", only_nl, only_nl),
            ("der_indef", der_indef_cert, ed_key),
            ("der_noncanon", der_noncanon_cert, ed_key),
            ("trailing_outer", trailing_cert, ed_key),
            ("spki_unused", spki_unused_cert, ed_key),
            ("sig_empty", sig_empty_cert, ed_key),
            ("sig_bad_unused", sig_bad_unused_cert, ed_key),
            ("tbs_garbage", tbs_garbage_cert, ed_key),
            ("tbs_bad_ver", tbs_bad_ver_cert, ed_key),
            ("tbs_empty_ser", tbs_empty_ser_cert, ed_key),
        ]
        for bname, bc, bk in bad_pairs:
            for mode in ("listen", "listen_ver", "dtls", "wrapfd"):
                val = run_case(mode, 0, bc, bk)
                assert val < 0, f"{mode} {bname}: expected < 0, got {val}"

        good_pairs = [
            ("builtin", "-", "-"),
            ("ed25519", ed_cert, ed_key),
            ("blank_lines", blank_cert, blank_key),
            ("leading_text", text_cert, text_key),
            ("crlf", crlf_cert, crlf_key),
            ("combined_pem", combined_pem, combined_pem),
            ("v2_good_pub", ed_cert, v2_good_key),
            ("cert_1024", cert_1024, ed_key),
            ("key_128", ed_cert, key_128),
            ("v1_cert", v1_cert, ed_key),
        ]
        for gname, gc, gk in good_pairs:
            for mode in ("listen", "listen_ver", "dtls"):
                val = run_case(mode, 0, gc, gk)
                assert val >= 0, f"{mode} {gname}: expected >= 0, got {val}"

        # Failed listens must close their socket and release the handle slot.
        assert run_case("leak", free_port(), ed_cert, ed_key) >= 0
        # Failed wrapFd in server mode must free slots without closing the caller's fd.
        assert run_case("wrapfd_keep_fd", 0, ed_cert, ed_key) == 0

        def check_handshake(serve_mode: str, sock_kind, cert: str, key: str,
                            cli_flags, expected_cn: str, expected_reply: str):
            port = free_port(sock_kind)
            srv = subprocess.Popen([*runner, str(exe), serve_mode, str(port), cert, key],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            ready = srv.stdout.readline().strip()
            assert ready == "READY", (serve_mode, ready, srv.stderr.read())
            cli = subprocess.Popen(
                ["openssl", "s_client", "-connect", f"127.0.0.1:{port}", "-ign_eof", *cli_flags],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            co, ce = cli.communicate(input="HELLO\n", timeout=8)
            so, se = srv.communicate(timeout=5)
            assert srv.returncode == 0, (serve_mode, srv.returncode, so, se, co, ce)
            assert "HELLO" in so, (serve_mode, so)
            assert expected_cn in co, f"{serve_mode}: expected {expected_cn} in:\n{co[:600]}"
            assert expected_reply in co, f"{serve_mode}: expected {expected_reply} in:\n{co[-400:]}"

        check_handshake("serve_tls", socket.SOCK_STREAM, "-", "-", ["-tls1_3"], "CN=luma", "OK_TLS")
        check_handshake("serve_tls", socket.SOCK_STREAM, ed_cert, ed_key, ["-tls1_3"], "CN=localhost", "OK_TLS")
        check_handshake("serve_tls", socket.SOCK_STREAM, blank_cert, blank_key, ["-tls1_3"], "CN=localhost", "OK_TLS")
        check_handshake("serve_tls", socket.SOCK_STREAM, text_cert, text_key, ["-tls1_3"], "CN=localhost", "OK_TLS")
        check_handshake("serve_dtls", socket.SOCK_DGRAM, blank_cert, blank_key, ["-dtls1_2"], "CN=localhost", "OK_DTLS")
        check_handshake("serve_wrapfd", socket.SOCK_STREAM, text_cert, text_key, ["-tls1_3"], "CN=localhost", "OK_WRAP")

    print("PASS tls certificate and key validation")


if __name__ == "__main__":
    main()
