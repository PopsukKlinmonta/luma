"""DTLS record reader drops datagrams whose record length exceeds the datagram."""

import argparse
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import time


SERVER_SRC = """import * as tls from "tls";
import * as fs from "fs";
import * as os from "os";
function parseI64(s: str): i64 {
    let v: i64 = 0;
    for (let i: i64 = 0; i < (s.len() as i64); i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}
function main(): i64 {
    const port = parseI64(os.argStr(1));
    const ver = parseI64(os.argStr(2));
    const readyPath = os.argStr(3);
    const accPath = os.argStr(4);
    const srv = tls.dtlsListen("127.0.0.1", port, "", "", ver, ver);
    if (srv < 0) { println("LISTEN_ERR"); return 1; }
    fs.writeFile(readyPath, "1");
    const c = tls.dtlsAccept(srv);
    if (c < 0) { println("ACCEPT_ERR"); tls.close(srv); return 1; }
    fs.writeFile(accPath, "1");
    const guard = "x".repeat(200);
    let buf: u8[8000] = [0; 8000];
    const n = tls.recvBytes(c, buf);
    print("N="); println(n);
    println(guard == "x".repeat(200));
    tls.send(c, "PONG");
    tls.close(c);
    tls.close(srv);
    return 0;
}
"""

CLIENT_SRC = """import * as tls from "tls";
import * as fs from "fs";
import * as os from "os";
function parseI64(s: str): i64 {
    let v: i64 = 0;
    for (let i: i64 = 0; i < (s.len() as i64); i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}
function main(): i64 {
    const port = parseI64(os.argStr(1));
    const ver = parseI64(os.argStr(2));
    const goPath = os.argStr(3);
    const sendOversized = parseI64(os.argStr(4));
    const c = tls.dtlsConnect("127.0.0.1", port, ver, ver);
    if (c < 0) { println("CONN_ERR"); return 1; }
    while (!fs.exists(goPath)) { os.sleepMs(10); }
    if (sendOversized != 0) {
        let big: u8[5000] = [65; 5000];
        tls.sendBytes(c, big, 5000);
        os.sleepMs(50);
    }
    tls.send(c, "VALID_MSG");
    const rep = tls.recv(c, 64);
    println("REP:" + rep);
    tls.close(c);
    return 0;
}
"""


def free_udp_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_file(path: Path, proc: subprocess.Popen, timeout: float = 30.0) -> None:
    deadline = time.monotonic() + timeout
    while not path.exists():
        if proc.poll() is not None:
            out, err = proc.communicate()
            raise AssertionError(f"process exited early ({proc.returncode}): {out!r} {err!r}")
        if time.monotonic() >= deadline:
            raise TimeoutError(f"timed out waiting for {path}")
        time.sleep(0.01)


def dtls_hdr(rtype: int, ver: int, epoch: int, seq: int, rec_len: int) -> bytes:
    return struct.pack("!BHH", rtype, ver, epoch) + seq.to_bytes(6, "big") + struct.pack("!H", rec_len)


def run_case(srv_cmd, cli_cmd, tmp: Path, tag: str, ver: int, send_oversized: bool) -> None:
    port = free_udp_port()
    ready = tmp / f"{tag}_ready"
    accepted = tmp / f"{tag}_accepted"
    go = tmp / f"{tag}_go"
    addr = ("127.0.0.1", port)

    ps = subprocess.Popen([*srv_cmd, str(port), str(ver), str(ready), str(accepted)],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    pc = None
    try:
        wait_file(ready, ps)
        time.sleep(0.03)

        # Pre-handshake (plaintext) malformed datagrams from an unrelated UDP peer:
        # must be dropped without out-of-bounds read or latching peer_sa.
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as att:
            att.sendto(b"", addr)                                                      # 0-byte UDP datagram
            att.sendto(b"\x16\xfe\xfd\x00\x00", addr)                                  # < 13B
            att.sendto(dtls_hdr(0x16, ver, 0, 0, 1), addr)                             # 13B claiming 1B body
            att.sendto(dtls_hdr(0x16, ver, 0, 1, 200) + b"\x01\x00\x00\x00", addr)     # claims 200B, has 4B
            att.sendto(dtls_hdr(0x16, ver, 0, 2, 65535) + b"ABCD", addr)               # claims 65535B, has 4B
        time.sleep(0.05)

        pc = subprocess.Popen([*cli_cmd, str(port), str(ver), str(go), "1" if send_oversized else "0"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        wait_file(accepted, ps)
        time.sleep(0.05)

        # Post-handshake (encrypted) malformed datagrams: must all be ignored.
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as att:
            att.sendto(b"", addr)                                                      # 0-byte UDP datagram
            att.sendto(b"\x17\xfe\xfd\x00", addr)                                      # < 13B
            att.sendto(dtls_hdr(0x17, ver, 1, 90, 1), addr)                            # 13B claiming 1B body
            att.sendto(dtls_hdr(0x17, ver, 1, 91, 200) + b"ABCD", addr)                # claims 200B, has 4B
            att.sendto(dtls_hdr(0x17, ver, 1, 92, 3948) + (b"A" * 3947), addr)         # 3960B claiming 3948B (off-by-one at udp_buf cap)
            att.sendto(dtls_hdr(0x17, ver, 1, 96, 4068) + (b"B" * 4067), addr)         # 4080B datagram exceeding 3960B udp_buf (must truncate+drop safely without OOB write)
            att.sendto(dtls_hdr(0x17, ver, 1, 93, 65535) + b"WXYZ", addr)              # claims 65535B, has 4B
            if ver == 0xFEFC:
                # Multi-record datagrams: valid 14B CCS followed by trailing 1..12 bytes
                # or a truncated 2nd record at pos=14 (must not overread or clobber peer_sa).
                ccs = dtls_hdr(0x14, ver, 0, 0, 1) + b"\x01"
                att.sendto(ccs + b"\x17", addr)                                        # 1 trailing byte
                att.sendto(ccs + b"\x17\xfe\xfc\x00\x01\x02\x03\x04\x05\x06\x07\x08", addr)  # 12 trailing bytes
                att.sendto(ccs + dtls_hdr(0x17, ver, 1, 94, 200) + b"EFGH", addr)      # truncated 2nd record
                att.sendto(ccs + dtls_hdr(0x17, ver, 1, 95, 65535) + b"IJKL", addr)    # 0xFFFF 2nd record
        time.sleep(0.05)

        # Signal legitimate client to send (optional oversized 5000B record +) valid message.
        go.write_text("1", encoding="utf-8")

        co, ce = pc.communicate(timeout=30)
        so, se = ps.communicate(timeout=30)
        assert ps.returncode == 0 and pc.returncode == 0, (tag, ps.returncode, pc.returncode, so, se, co, ce)
        assert so.strip() == "N=9\ntrue", (tag, so, se)
        assert co.strip() == "REP:PONG", (tag, co, ce)
    finally:
        if ps.poll() is None:
            ps.kill()
        if pc is not None and pc.poll() is None:
            pc.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()

    build = [str(args.luma.resolve()), "build"]
    if args.target:
        build.extend(["--target", args.target])
    runner = [args.runner] if args.runner else []

    with tempfile.TemporaryDirectory(prefix="luma_dtls_bounds_") as td:
        tmp = Path(td)
        srv_lm = tmp / "dtls_srv.lm"
        cli_lm = tmp / "dtls_cli.lm"
        srv_bin = tmp / "dtls_srv"
        cli_bin = tmp / "dtls_cli"
        srv_lm.write_text(SERVER_SRC, encoding="utf-8")
        cli_lm.write_text(CLIENT_SRC, encoding="utf-8")
        subprocess.run([*build, str(srv_lm), "-o", str(srv_bin)], check=True, stdout=subprocess.DEVNULL, timeout=30)
        subprocess.run([*build, str(cli_lm), "-o", str(cli_bin)], check=True, stdout=subprocess.DEVNULL, timeout=30)

        srv_cmd = [*runner, str(srv_bin)]
        cli_cmd = [*runner, str(cli_bin)]
        run_case(srv_cmd, cli_cmd, tmp, "dtls12_forged", 0xFEFD, False)
        run_case(srv_cmd, cli_cmd, tmp, "dtls12_oversized", 0xFEFD, True)
        run_case(srv_cmd, cli_cmd, tmp, "dtls13_multirec", 0xFEFC, False)
        run_case(srv_cmd, cli_cmd, tmp, "dtls10_forged", 0xFEFF, False)

        srv_rel = tmp / "dtls_srv_rel"
        cli_rel = tmp / "dtls_cli_rel"
        subprocess.run([*build, "--release", str(srv_lm), "-o", str(srv_rel)], check=True, stdout=subprocess.DEVNULL, timeout=30)
        subprocess.run([*build, "--release", str(cli_lm), "-o", str(cli_rel)], check=True, stdout=subprocess.DEVNULL, timeout=30)
        run_case([*runner, str(srv_rel)], [*runner, str(cli_rel)], tmp, "dtls12_oversized_rel", 0xFEFD, True)
    print(f"PASS DTLS record length bounds ({args.target or 'host'})")


if __name__ == "__main__":
    main()
