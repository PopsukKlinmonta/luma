#!/usr/bin/env python3
"""Regression tests for GHSA-4595-mhxg-gfc2:
DTLS handshake fragment reassembly, message_seq ordering, flight retransmission,
duplicate/out-of-order tolerance, and bounded no-peer timeout."""

import concurrent.futures
import os
import platform
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LUMA = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build", "luma")


class UdpFaultRelay:
    """UDP relay that drops, duplicates, or reorders a single datagram by index."""

    def __init__(self, target_port: int, mode: str = "pass", target_idx: int = -1):
        self.target_port = target_port
        self.mode = mode  # "pass", "drop", "dup", "reorder"
        self.target_idx = target_idx
        self.sock_c = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock_c.bind(("127.0.0.1", 0))
        self.listen_port = self.sock_c.getsockname()[1]
        self.sock_s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock_s.bind(("127.0.0.1", 0))
        self.stop_ev = threading.Event()
        self.client_addr = None
        self.log = []
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self.thread.start()

    def stop(self):
        self.stop_ev.set()
        self.thread.join(timeout=2)
        self.sock_c.close()
        self.sock_s.close()

    def _run(self):
        idx = 0
        held = None
        while not self.stop_ev.is_set():
            r, _, _ = select.select([self.sock_c, self.sock_s], [], [], 0.03)
            for s in r:
                try:
                    data, addr = s.recvfrom(65535)
                except OSError:
                    continue
                if s is self.sock_c:
                    self.client_addr = addr
                    d = "c2s"
                    dst_sock = self.sock_s
                    dst_addr = ("127.0.0.1", self.target_port)
                else:
                    if self.client_addr is None:
                        continue
                    d = "s2c"
                    dst_sock = self.sock_c
                    dst_addr = self.client_addr

                ct = data[0] if data else 0
                cur = idx
                idx += 1
                self.log.append((d, cur, len(data), ct))

                if held is not None and held[0] is dst_sock:
                    dst_sock.sendto(data, dst_addr)
                    held[0].sendto(held[2], held[1])
                    held = None
                    continue

                if cur == self.target_idx:
                    if self.mode == "drop":
                        continue
                    elif self.mode == "dup":
                        dst_sock.sendto(data, dst_addr)
                        dst_sock.sendto(data, dst_addr)
                    elif self.mode == "reorder":
                        held = (dst_sock, dst_addr, data)
                    else:
                        dst_sock.sendto(data, dst_addr)
                else:
                    dst_sock.sendto(data, dst_addr)
        if held is not None:
            try:
                held[0].sendto(held[2], held[1])
            except OSError:
                pass


def free_udp_port() -> int:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def hs_indices(log):
    idxs = []
    for _, idx, _, ct in log:
        if ct in (0x17, 0x15):
            break
        idxs.append(idx)
    return idxs


def build_bins(td: str, label: str, flags=()):
    cli_lm = os.path.join(td, f"dtls_cli_{label}.lm")
    srv_lm = os.path.join(td, f"dtls_srv_{label}.lm")
    cli_bin = os.path.join(td, f"dtls_cli_{label}")
    srv_bin = os.path.join(td, f"dtls_srv_{label}")

    open(cli_lm, "w").write("""
import * as tls from "tls";
import * as os from "os";

function parseInt(s: str): i64 {
    let v: i64 = 0;
    for (let i: i64 = 0; i < s.len(); i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}

function main(): i64 {
    const cmd = os.argStr(1);
    if (cmd == "warmup") { return 0; }
    const port = parseInt(cmd);
    const ver = os.argStr(2);
    const mode = os.argStr(3);
    let v: i64 = 0xFEFD;
    if (ver == "d1.3") { v = 0xFEFC; }
    else if (ver == "d1.0") { v = 0xFEFF; }
    println("START");
    const c = tls.dtlsConnect("127.0.0.1", port, v, v);
    if (c < 0) { println("connect failed"); os.exit(1); }
    if (mode == "echo") {
        tls.send(c, "PING");
        const rep = tls.recv(c, 256);
        print("ver="); print(tls.protocolVersion(c)); print(" rep="); println(rep);
    } else {
        print("version "); println(tls.protocolVersion(c));
    }
    tls.close(c);
    return 0;
}
""")
    open(srv_lm, "w").write("""
import * as tls from "tls";
import * as os from "os";

function parseInt(s: str): i64 {
    let v: i64 = 0;
    for (let i: i64 = 0; i < s.len(); i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}

function main(): i64 {
    const cmd = os.argStr(1);
    if (cmd == "warmup") { return 0; }
    const port = parseInt(cmd);
    const ver = os.argStr(2);
    const mode = os.argStr(3);
    let v: i64 = 0xFEFD;
    if (ver == "d1.3") { v = 0xFEFC; }
    else if (ver == "d1.0") { v = 0xFEFF; }
    const srv = tls.dtlsListen("127.0.0.1", port, "", "", v, v);
    if (srv < 0) { println("listen failed"); os.exit(2); }
    println("READY");
    const c = tls.dtlsAccept(srv);
    if (c < 0) { println("accept failed"); tls.close(srv); os.exit(1); }
    if (mode == "echo") {
        const msg = tls.recv(c, 256);
        tls.send(c, "PONG");
        print("ver="); print(tls.protocolVersion(c)); print(" msg="); println(msg);
    } else {
        print("accepted "); println(tls.protocolVersion(c));
    }
    tls.close(c);
    tls.close(srv);
    return 0;
}
""")
    subprocess.check_call([LUMA, "build", *flags, cli_lm, "-o", cli_bin], stdout=subprocess.DEVNULL)
    subprocess.check_call([LUMA, "build", *flags, srv_lm, "-o", srv_bin], stdout=subprocess.DEVNULL)
    subprocess.check_call([cli_bin, "warmup"], timeout=25)
    subprocess.check_call([srv_bin, "warmup"], timeout=25)
    return cli_bin, srv_bin


def run_openssl_server(cli_bin, cert, key, extra_args=(), mode="pass", idx=-1):
    srv_port = free_udp_port()
    ps = subprocess.Popen(
        ["openssl", "s_server", "-accept", f"127.0.0.1:{srv_port}",
         "-key", key, "-cert", cert, "-dtls1_2", *extra_args],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        line = ps.stdout.readline()
        if "ACCEPT" in line or not line:
            break
    if ps.poll() is not None:
        _, srv_err = ps.communicate(timeout=2)
        raise AssertionError(f"openssl s_server {extra_args} exited early (rc={ps.returncode}): stderr={srv_err!r}")
    relay = None
    try:
        if mode != "pass" or idx >= 0:
            relay = UdpFaultRelay(srv_port, mode, idx)
            relay.start()
            port = relay.listen_port
        else:
            port = srv_port
        r = subprocess.run([cli_bin, str(port), "d1.2", "hs"], capture_output=True, text=True, timeout=15)
        if not (r.returncode == 0 and "version 65277" in r.stdout):
            ps.terminate()
            try:
                _, srv_err = ps.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                ps.kill()
                _, srv_err = ps.communicate(timeout=2)
            raise AssertionError(
                f"openssl s_server {extra_args} {mode}#{idx} failed: rc={r.returncode} "
                f"out={r.stdout!r} err={r.stderr!r} srv_err={srv_err!r}"
            )
        return relay.log if relay else []
    finally:
        if relay:
            relay.stop()
        ps.terminate()
        try:
            ps.wait(timeout=2)
        except subprocess.TimeoutExpired:
            ps.kill()


def run_openssl_client(srv_bin, mode="pass", idx=-1):
    srv_port = free_udp_port()
    ps = subprocess.Popen([srv_bin, str(srv_port), "d1.2", "echo"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    ready = ps.stdout.readline()
    assert "READY" in ready, f"srv failed to start: {ready!r}"
    relay = UdpFaultRelay(srv_port, mode, idx)
    relay.start()
    try:
        pc = subprocess.Popen(
            ["openssl", "s_client", "-connect", f"127.0.0.1:{relay.listen_port}", "-dtls1_2", "-quiet"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        co, ce = pc.communicate(input="HELLO\n", timeout=15)
        so, se = ps.communicate(timeout=15)
        assert ps.returncode == 0 and "HELLO" in so and "PONG" in co, (
            f"openssl s_client {mode}#{idx} failed: srv={so!r} cli={co!r} se={se!r} ce={ce!r}"
        )
        return relay.log
    finally:
        relay.stop()
        if ps.poll() is None:
            ps.kill()


def run_luma_pair(srv_bin, cli_bin, ver, mode="pass", idx=-1):
    srv_port = free_udp_port()
    ps = subprocess.Popen([srv_bin, str(srv_port), ver, "echo"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    ready = ps.stdout.readline()
    assert "READY" in ready, f"srv failed to start: {ready!r}"
    relay = UdpFaultRelay(srv_port, mode, idx)
    relay.start()
    try:
        pc = subprocess.Popen([cli_bin, str(relay.listen_port), ver, "echo"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        co, ce = pc.communicate(timeout=15)
        so, se = ps.communicate(timeout=15)
        assert ps.returncode == 0 and pc.returncode == 0 and "PING" in so and "PONG" in co, (
            f"luma-pair {ver} {mode}#{idx} failed: srv={so!r} cli={co!r} se={se!r} ce={ce!r}"
        )
        return relay.log
    finally:
        relay.stop()
        if ps.poll() is None:
            ps.kill()


def test_no_peer_timeout(cli_bin, srv_bin):
    def check_client():
        sink = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sink.bind(("127.0.0.1", 0))
        sink_port = sink.getsockname()[1]
        p = subprocess.Popen([cli_bin, str(sink_port), "d1.2", "hs"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert "START" in p.stdout.readline()
        t0 = time.monotonic()
        out, _ = p.communicate(timeout=15)
        dt = time.monotonic() - t0
        sink.close()
        assert p.returncode != 0 and "connect failed" in out, (p.returncode, out)
        assert 4.0 <= dt <= 12.0, f"dtlsConnect no-peer timeout out of documented range: {dt:.2f}s"

    def check_server():
        srv_port = free_udp_port()
        p = subprocess.Popen([srv_bin, str(srv_port), "d1.2", "hs"],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert "READY" in p.stdout.readline()
        t0 = time.monotonic()
        out, _ = p.communicate(timeout=15)
        dt = time.monotonic() - t0
        assert p.returncode != 0 and "accept failed" in out, (p.returncode, out)
        assert 4.0 <= dt <= 12.0, f"dtlsAccept no-peer timeout out of documented range: {dt:.2f}s"

    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        futs = [pool.submit(check_client), pool.submit(check_server)]
        for f in futs:
            f.result()


def make_dtls_record(rtype: int, ver: int, epoch: int, seq: int, payload: bytes) -> bytes:
    return struct.pack("!BHH", rtype, ver, epoch) + seq.to_bytes(6, "big") + struct.pack("!H", len(payload)) + payload


def make_hs_frag(hs_type: int, mlen: int, mseq: int, foff: int, flen: int, data: bytes) -> bytes:
    return (
        bytes([hs_type])
        + mlen.to_bytes(3, "big")
        + mseq.to_bytes(2, "big")
        + foff.to_bytes(3, "big")
        + flen.to_bytes(3, "big")
        + data
    )


def test_adversarial_dtls(srv_bin, cli_bin):
    """Adversarial edge-case security tests: 0-byte/short UDP, empty-frag slot pinning,
    3-way overlapping out-of-order reassembly + conflicting mlen, corrupted ciphertext
    discard, OOB/huge mlen, repeated-fragment miscount, slow-loris 1-byte flood, and HVR caps."""
    # A. 0-byte UDP datagram sent to server BEFORE real client connects (must not abort or latch peer_sa)
    srv_port = free_udp_port()
    ps = subprocess.Popen([srv_bin, str(srv_port), "d1.2", "echo"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert "READY" in ps.stdout.readline()
    try:
        atk = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        atk.bind(("127.0.0.1", 0))
        atk.sendto(b"", ("127.0.0.1", srv_port))
        atk.sendto(b"\x16\xfe\xfd", ("127.0.0.1", srv_port))
        time.sleep(0.03)
        atk.close()
        pc = subprocess.Popen([cli_bin, str(srv_port), "d1.2", "echo"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        co, ce = pc.communicate(timeout=12)
        so, se = ps.communicate(timeout=12)
        assert pc.returncode == 0 and ps.returncode == 0 and "PING" in so and "PONG" in co, (
            f"0-byte/short pre-latch failed: srv={so!r} cli={co!r}"
        )
    finally:
        if ps.poll() is None:
            ps.kill()

    # B. Relay injects 0-byte UDP, empty-frag slot pin (mlen=5000, flen=0), 3-way overlapping OOO frags +
    #    mid-flight conflicting mlen + OOB frag_off, and 5 corrupted epoch-1 ciphertexts -> MUST still succeed!
    srv_port = free_udp_port()
    ps = subprocess.Popen([srv_bin, str(srv_port), "d1.2", "echo"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    assert "READY" in ps.stdout.readline()
    sc = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sc.bind(("127.0.0.1", 0))
    ss = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    ss.bind(("127.0.0.1", 0))
    stop = threading.Event()
    cli_addr = [None]
    state = {"pre": False, "ep1": False, "seq": 100}

    def relay():
        while not stop.is_set():
            r, _, _ = select.select([sc, ss], [], [], 0.03)
            for s in r:
                data, addr = s.recvfrom(65535)
                if s is sc:
                    cli_addr[0] = addr
                    ss.sendto(data, ("127.0.0.1", srv_port))
                else:
                    if cli_addr[0] is None:
                        continue
                    if not state["pre"]:
                        state["pre"] = True
                        sc.sendto(b"", cli_addr[0])  # 0-byte datagram
                        pin = make_hs_frag(99, 5000, 0, 0, 0, b"")
                        sc.sendto(make_dtls_record(0x16, 0xFEFD, 0, state["seq"], pin), cli_addr[0])
                        state["seq"] += 1
                    if not state["ep1"] and len(data) >= 13 and data[3] == 0 and data[4] == 1:
                        state["ep1"] = True
                        for k in range(5):
                            bad = bytearray(data)
                            bad[-1] ^= (k + 1)
                            sc.sendto(bytes(bad), cli_addr[0])
                    if len(data) >= 25 and data[0] == 0x16 and data[3] == 0 and data[4] == 0:
                        ver = struct.unpack("!H", data[1:3])[0]
                        rlen = struct.unpack("!H", data[11:13])[0]
                        if 13 + rlen == len(data) and rlen >= 12:
                            b = data[13:]
                            ht = b[0]
                            mlen = int.from_bytes(b[1:4], "big")
                            mseq = int.from_bytes(b[4:6], "big")
                            foff = int.from_bytes(b[6:9], "big")
                            flen = int.from_bytes(b[9:12], "big")
                            if foff == 0 and flen == mlen and 12 + flen == len(b) and mlen >= 30:
                                msg = b[12:]
                                p1, p2 = mlen // 3, (2 * mlen) // 3
                                frags = [
                                    (p2, msg[p2:mlen]),
                                    (max(0, p1 - 5), msg[max(0, p1 - 5):min(mlen, p2 + 5)]),
                                    (max(0, p1 - 5), msg[max(0, p1 - 5):min(mlen, p2 + 5)]),
                                    (0, msg[0:min(mlen, p1 + 5)]),
                                ]
                                bad1 = make_hs_frag(ht, mlen + 500, mseq, 0, 10, b"X" * 10)
                                bad2 = make_hs_frag(ht, mlen, mseq, mlen - 2, 10, b"Y" * 10)
                                for i_f, (off, chunk) in enumerate(frags):
                                    hf = make_hs_frag(ht, mlen, mseq, off, len(chunk), chunk)
                                    sc.sendto(make_dtls_record(0x16, ver, 0, state["seq"], hf), cli_addr[0])
                                    state["seq"] += 1
                                    if i_f == 0:
                                        sc.sendto(make_dtls_record(0x16, ver, 0, state["seq"], bad1), cli_addr[0])
                                        state["seq"] += 1
                                        sc.sendto(make_dtls_record(0x16, ver, 0, state["seq"], bad2), cli_addr[0])
                                        state["seq"] += 1
                                continue
                    sc.sendto(data, cli_addr[0])

    t = threading.Thread(target=relay, daemon=True)
    t.start()
    try:
        pc = subprocess.Popen([cli_bin, str(sc.getsockname()[1]), "d1.2", "echo"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        co, ce = pc.communicate(timeout=12)
        so, se = ps.communicate(timeout=12)
        assert pc.returncode == 0 and ps.returncode == 0 and "PING" in so and "PONG" in co, (
            f"adversarial relay failed: srv={so!r} cli={co!r}"
        )
    finally:
        stop.set(); t.join(1); sc.close(); ss.close()
        if ps.poll() is None:
            ps.kill()

    # C. Malicious server floods (must exit cleanly with rc=1, never crash or hang)
    attacks = [
        ("conflicting_mlen", lambda s, a: [
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 0, make_hs_frag(2, 64, 0, 0, 16, b"A" * 16)), a),
            *[s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 1 + i, make_hs_frag(2, 5000, 0, 16, 200, b"B" * 200)), a) for i in range(70)],
        ]),
        ("huge_mlen_oob", lambda s, a: [
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 0, make_hs_frag(2, 0xFFFFFF, 0, 0, 10, b"A" * 10)), a),
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 1, make_hs_frag(2, 8193, 0, 0, 10, b"A" * 10)), a),
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 2, make_hs_frag(2, 100, 0, 90, 20, b"A" * 20)), a),
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 3, make_hs_frag(2, 100, 0xFFFF, 0, 10, b"A" * 10)), a),
            *[s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 4 + i, make_hs_frag(2, 100, 9, 0, 10, b"A" * 10)), a) for i in range(70)],
        ]),
        ("repeated_frag_miscount", lambda s, a: [
            *[s.sendto(make_dtls_record(0x16, 0xFEFD, 0, i, make_hs_frag(2, 60, 0, 0, 20, b"Z" * 20)), a) for i in range(70)],
        ]),
        ("garbage_flood_100", lambda s, a: [
            *[s.sendto(b"\x16\xfe\xfd\x00\x05\x00\x00\x00\x00\x00" + bytes([i % 256]) + b"\x00\x10" + b"\xff" * 16, a) for i in range(100)],
        ]),
        ("slowloris_1byte_frags", lambda s, a: [
            *[s.sendto(make_dtls_record(0x16, 0xFEFD, 0, i, make_hs_frag(2, 8192, 0, i, 1, b"Q")), a) for i in range(200)],
        ]),
        ("truncated_hvr", lambda s, a: [
            s.sendto(make_dtls_record(0x16, 0xFEFD, 0, 0, make_hs_frag(3, 3, 0, 0, 3, b"\xfe\xfd\x20")), a),
        ]),
        ("infinite_hvr_cap", lambda s, a: [
            *[s.sendto(make_dtls_record(0x16, 0xFEFD, 0, i, make_hs_frag(3, 7, i, 0, 7, b"\xfe\xfd\x04ABCD")), a) for i in range(10)],
        ]),
    ]
    for name, fn in attacks:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("127.0.0.1", 0))
        sock.settimeout(3.0)
        pc = subprocess.Popen([cli_bin, str(sock.getsockname()[1]), "d1.2", "hs"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        t0 = time.monotonic()
        try:
            _, addr = sock.recvfrom(65535)
            fn(sock, addr)
            co, _ = pc.communicate(timeout=10)
            dt = time.monotonic() - t0
            assert pc.returncode == 1 and "connect failed" in co and dt < 3.0, (
                f"attack {name} failed: rc={pc.returncode} dt={dt:.2f}s out={co!r}"
            )
        finally:
            if pc.poll() is None:
                pc.kill()
            sock.close()


def run_parallel(tasks):
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        futs = [pool.submit(fn, *args) for fn, args in tasks]
        for f in futs:
            f.result()


def main():
    has_openssl = shutil.which("openssl") is not None
    with tempfile.TemporaryDirectory() as td:
        cert = os.path.join(td, "cert.pem")
        key = os.path.join(td, "key.pem")
        if has_openssl:
            subprocess.check_call([
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", key, "-out", cert, "-subj", "/CN=test", "-days", "30"
            ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        # Native debug + release builds
        cli_dbg, srv_dbg = build_bins(td, "dbg")
        cli_rel, srv_rel = build_bins(td, "rel", ("--release",))

        # 1. Luma <-> Luma DTLS 1.2, DTLS 1.0, DTLS 1.3: drop & duplicate every handshake datagram
        luma_tasks = []
        for ver in ("d1.2", "d1.0", "d1.3"):
            base_log = run_luma_pair(srv_dbg, cli_dbg, ver, "pass", 999)
            for idx in hs_indices(base_log):
                luma_tasks.append((run_luma_pair, (srv_dbg, cli_dbg, ver, "drop", idx)))
                luma_tasks.append((run_luma_pair, (srv_dbg, cli_dbg, ver, "dup", idx)))
        luma_tasks.append((run_luma_pair, (srv_rel, cli_rel, "d1.2", "drop", 0)))
        luma_tasks.append((run_luma_pair, (srv_rel, cli_rel, "d1.2", "dup", 3)))
        run_parallel(luma_tasks)
        print("[PASS] Luma <-> Luma DTLS 1.2/1.0/1.3 drop & duplicate recovery")

        # 2. OpenSSL interop: default MTU, -mtu 300, drop/dup/reorder as client & server
        if has_openssl:
            for cli in (cli_dbg, cli_rel):
                run_openssl_server(cli, cert, key, ())
                run_openssl_server(cli, cert, key, ("-mtu", "300"))
            base_log = run_openssl_server(cli_dbg, cert, key, (), "pass", 999)
            mtu_log = run_openssl_server(cli_dbg, cert, key, ("-mtu", "300"), "pass", 999)
            cli_log = run_openssl_client(srv_dbg, "pass", 999)
            ossl_tasks = []
            for idx in hs_indices(base_log):
                ossl_tasks.append((run_openssl_server, (cli_dbg, cert, key, (), "drop", idx)))
                ossl_tasks.append((run_openssl_server, (cli_dbg, cert, key, (), "dup", idx)))
            for idx in hs_indices(mtu_log)[:-1]:
                ossl_tasks.append((run_openssl_server, (cli_dbg, cert, key, ("-mtu", "300"), "reorder", idx)))
            c_idxs = hs_indices(cli_log)
            for idx in c_idxs:
                ossl_tasks.append((run_openssl_client, (srv_dbg, "drop", idx)))
            # Duplicate every handshake datagram except the final Server Finished
            # (OpenSSL s_client CLI waits on socket instead of reading stdin when
            # its final Finished is duplicated; Luma<->Luma tests that case above).
            for idx in c_idxs[:-1]:
                ossl_tasks.append((run_openssl_client, (srv_dbg, "dup", idx)))
            run_parallel(ossl_tasks)
            print("[PASS] OpenSSL DTLS 1.2 interop (default MTU, -mtu 300, drop, dup, reorder)")

        # 3. No-peer bounded timeout (~7.75s) for both dtlsConnect and dtlsAccept
        test_no_peer_timeout(cli_dbg, srv_dbg)
        print("[PASS] DTLS no-peer bounded timeout (dtlsConnect & dtlsAccept)")

        # 4. Adversarial DTLS security & edge-case tests
        test_adversarial_dtls(srv_dbg, cli_dbg)
        test_adversarial_dtls(srv_rel, cli_rel)
        print("[PASS] DTLS adversarial reassembly, 0-byte UDP, flood & HVR edge cases")

        # 5. On macOS ARM64 with Rosetta, also smoke-test macos-x86_64 backend
        if sys.platform == "darwin" and platform.machine() == "arm64":
            cli_x64, srv_x64 = build_bins(td, "x64", ("--target", "macos-x86_64"))
            run_luma_pair(srv_x64, cli_x64, "d1.2", "drop", 0)
            run_luma_pair(srv_x64, cli_x64, "d1.2", "dup", 3)
            test_adversarial_dtls(srv_x64, cli_x64)
            if has_openssl:
                run_openssl_server(cli_x64, cert, key, ())
                run_openssl_server(cli_x64, cert, key, ("-mtu", "300"))
                run_openssl_server(cli_x64, cert, key, (), "drop", 3)
                run_openssl_client(srv_x64, "drop", 3)
            print("[PASS] macOS x86_64 (Rosetta) DTLS interop, recovery & adversarial tests")


if __name__ == "__main__":
    main()
