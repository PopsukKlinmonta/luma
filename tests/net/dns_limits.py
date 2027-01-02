#!/usr/bin/env python3
"""Regression test for DNS host name length and label limits (GHSA-qw77-9wj3-9f9x)."""

import argparse
from pathlib import Path
import platform
import subprocess
import sys
import tempfile


def make_dotted(total_len: int, label_len: int = 40) -> str:
    parts = []
    rem = total_len
    ch = ord("a")
    while rem > 0:
        if parts:
            rem -= 1
        n = min(label_len, rem)
        parts.append(chr(ch) * n)
        rem -= n
        ch = ord("a") + ((ch - ord("a") + 1) % 26)
    s = ".".join(parts)
    assert len(s) == total_len
    return s


def build_source() -> str:
    h253 = "a" * 63 + "." + "b" * 63 + "." + "c" * 63 + "." + "d" * 61
    h254_dot = h253 + "."
    h254 = "a" * 63 + "." + "b" * 63 + "." + "c" * 63 + "." + "d" * 62
    h255_dot = h254 + "."
    h256 = make_dotted(256, 40)
    h600 = make_dotted(600, 40)
    h1201 = make_dotted(1201, 40)
    h1500 = make_dotted(1500, 40)
    h5000 = make_dotted(5000, 40)
    h_single64 = "x" * 64
    h_single256 = "z" * 256
    h_single10000 = "q" * 10000
    h_labels128 = "a." * 127 + "a"
    h_labels126_aa = "a." * 126 + "aa"
    h_prefix_bypass = "example.com." + "x" * 64

    return f'''
import * as net from "net";
import * as tls from "tls";

function main(): i64 {{
    let canaryA: i64 = 0x1122334455667788;
    let canaryB: i64 = 0x5566778899AABBCC;
    const rejected: str[20] = [
        "{h254}",
        "{h255_dot}",
        "{h256}",
        "{h600}",
        "{h1201}",
        "{h1500}",
        "{h5000}",
        "{h_single64}",
        "{h_single256}",
        "{h_single10000}",
        "{h_labels128}",
        "{h_labels126_aa}",
        "{h_prefix_bypass}",
        "",
        ".",
        "..",
        ".example.com",
        "a..b",
        "a..",
        "example.com.."
    ];
    for (let i: i64 = 0; i < 20; i = i + 1) {{
        const r4 = net.resolve(rejected[i]);
        if (r4.len() != 0) {{ println("FAIL r4"); println(i); return 1; }}
        const r6 = net.resolve6(rejected[i]);
        if (r6.len() != 0) {{ println("FAIL r6"); println(i); return 2; }}
    }}

    // Callers sharing the DNS query builder must also reject overlong names cleanly.
    if (net.tcpConnect6("{h1500}", 443) != -1) {{ println("FAIL tcpConnect6"); return 3; }}
    let buf: u8[4] = [1, 2, 3, 4];
    if (net.udpSendTo6(-1, buf, 4, "{h1500}", 53) != -1) {{ println("FAIL udpSendTo6"); return 4; }}
    if (tls.connect("{h1500}", 443) != -1) {{ println("FAIL tls.connect"); return 5; }}
    if (tls.connectVersion("{h1500}", 443, 0x0303, 0x0304) != -1) {{ println("FAIL tls.connectVersion"); return 11; }}
    if (tls.dtlsConnect("{h1500}", 443, 0xFEFD, 0xFEFD) != -1) {{ println("FAIL tls.dtlsConnect"); return 12; }}

    // Fast paths remain unaffected.
    if (net.resolve("localhost") != "127.0.0.1") {{ println("FAIL localhost4"); return 6; }}
    if (net.resolve6("localhost") != "::1") {{ println("FAIL localhost6"); return 7; }}
    if (net.resolve("127.0.0.1") != "127.0.0.1") {{ println("FAIL ip4"); return 8; }}
    if (net.resolve6("::1") != "::1") {{ println("FAIL ip6"); return 9; }}

    // Boundary valid lengths (253 chars and 253 chars + trailing dot) must not crash.
    const valid253 = "{h253}";
    const valid254Dot = "{h254_dot}";
    if (valid253.len() != 253 || valid254Dot.len() != 254) {{ return 10; }}
    let _a = net.resolve(valid253);
    let _b = net.resolve(valid254Dot);
    if (canaryA != 0x1122334455667788 || canaryB != 0x5566778899AABBCC) {{
        println("FAIL canary");
        return 13;
    }}
    println("ok");
    return 0;
}}
'''


def verify_wire_linux(exe: Path, expect_qname: bytes) -> None:
    """When running natively on Linux with ptrace allowed, verify exact 271-byte DNS query."""
    if sys.platform != "linux":
        return
    machine = platform.machine()
    if machine not in ("x86_64", "aarch64"):
        return
    import ctypes
    import os
    import signal

    try:
        libc = ctypes.CDLL(None)
        ptrace = libc.ptrace
    except (OSError, AttributeError):
        return
    ptrace.restype = ctypes.c_long
    ptrace.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p]

    PTRACE_TRACEME = 0
    PTRACE_PEEKDATA = 2
    PTRACE_GETREGS = 12
    PTRACE_SYSCALL = 24
    PTRACE_GETREGSET = 0x4204
    NT_PRSTATUS = 1

    if machine == "x86_64":
        class Regs(ctypes.Structure):
            _fields_ = [
                ("r15", ctypes.c_uint64), ("r14", ctypes.c_uint64),
                ("r13", ctypes.c_uint64), ("r12", ctypes.c_uint64),
                ("rbp", ctypes.c_uint64), ("rbx", ctypes.c_uint64),
                ("r11", ctypes.c_uint64), ("r10", ctypes.c_uint64),
                ("r9", ctypes.c_uint64), ("r8", ctypes.c_uint64),
                ("rax", ctypes.c_uint64), ("rcx", ctypes.c_uint64),
                ("rdx", ctypes.c_uint64), ("rsi", ctypes.c_uint64),
                ("rdi", ctypes.c_uint64), ("orig_rax", ctypes.c_uint64),
                ("rip", ctypes.c_uint64), ("cs", ctypes.c_uint64),
                ("eflags", ctypes.c_uint64), ("rsp", ctypes.c_uint64),
                ("ss", ctypes.c_uint64), ("fs_base", ctypes.c_uint64),
                ("gs_base", ctypes.c_uint64), ("ds", ctypes.c_uint64),
                ("es", ctypes.c_uint64), ("fs", ctypes.c_uint64),
                ("gs", ctypes.c_uint64),
            ]
        SYS_SENDTO = 44
    else:
        class Regs(ctypes.Structure):
            _fields_ = [
                ("regs", ctypes.c_uint64 * 31),
                ("sp", ctypes.c_uint64),
                ("pc", ctypes.c_uint64),
                ("pstate", ctypes.c_uint64),
            ]
        class Iovec(ctypes.Structure):
            _fields_ = [("iov_base", ctypes.c_void_p), ("iov_len", ctypes.c_size_t)]
        SYS_SENDTO = 206

    pid = os.fork()
    if pid == 0:
        devnull = os.open(os.devnull, os.O_WRONLY)
        os.dup2(devnull, 1)
        os.close(devnull)
        if ptrace(PTRACE_TRACEME, 0, None, None) != 0:
            os._exit(99)
        os.execv(str(exe), [str(exe)])
        os._exit(127)

    child_alive = True
    packets = []
    saw_syscall = False
    try:
        _, status = os.waitpid(pid, 0)
        if os.WIFEXITED(status) or os.WIFSIGNALED(status):
            child_alive = False
            return  # ptrace restricted by sandbox/YAMA or early exit

        in_sys = False
        pending_sig = 0
        regs = Regs()
        iov = Iovec(ctypes.addressof(regs), ctypes.sizeof(regs)) if machine == "aarch64" else None

        while True:
            if ptrace(PTRACE_SYSCALL, pid, None, ctypes.c_void_p(pending_sig)) != 0:
                break
            pending_sig = 0
            _, status = os.waitpid(pid, 0)
            if os.WIFEXITED(status) or os.WIFSIGNALED(status):
                child_alive = False
                break
            if not os.WIFSTOPPED(status):
                continue
            stop_sig = os.WSTOPSIG(status)
            if stop_sig != signal.SIGTRAP:
                pending_sig = stop_sig
                continue
            if machine == "x86_64":
                if ptrace(PTRACE_GETREGS, pid, None, ctypes.byref(regs)) != 0:
                    continue
                sysno, addr, length = regs.orig_rax, regs.rsi, regs.rdx
            else:
                if ptrace(PTRACE_GETREGSET, pid, ctypes.c_void_p(NT_PRSTATUS), ctypes.byref(iov)) != 0:
                    continue
                sysno, addr, length = regs.regs[8], regs.regs[1], regs.regs[2]
            saw_syscall = True
            if not in_sys:
                if sysno == SYS_SENDTO:
                    buf = bytearray()
                    for off in range(0, length, 8):
                        w = ptrace(PTRACE_PEEKDATA, pid, ctypes.c_void_p(addr + off), None) & 0xFFFFFFFFFFFFFFFF
                        buf.extend(w.to_bytes(8, "little"))
                    packets.append(bytes(buf[:length]))
                in_sys = True
            else:
                in_sys = False
    finally:
        if child_alive:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
            try:
                os.waitpid(pid, 0)
            except OSError:
                pass

    if not saw_syscall:
        return  # ptrace syscall stops unavailable (e.g. restricted container/translator)

    # Only the 2 valid 253-char names (with and without trailing dot) should emit a DNS query;
    # all 20 invalid/overlong names and callers must be rejected before sendto().
    expected_tail = expect_qname + b"\x00\x01\x00\x01"
    assert len(packets) == 2, f"expected 2 sendto packets (valid 253B + trailing-dot 254B), got {len(packets)}"
    for pkt in packets:
        assert len(pkt) == 271, f"expected 271-byte DNS packet, got {len(pkt)}"
        assert pkt[2:12] == b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00", pkt[:12].hex()
        assert pkt[12:] == expected_tail, "253-byte QNAME was not sent unchanged"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()

    luma = args.luma.resolve()
    build = [str(luma), "build"]
    if args.target:
        build.extend(["--target", args.target])
    runner = [args.runner] if args.runner else []

    expect_qname = (
        bytes([63]) + b"a" * 63
        + bytes([63]) + b"b" * 63
        + bytes([63]) + b"c" * 63
        + bytes([61]) + b"d" * 61
        + b"\x00"
    )

    with tempfile.TemporaryDirectory(prefix="luma_dns_limits_") as tmp:
        cwd = Path(tmp)
        src = cwd / "dns_limits.lm"
        src.write_text(build_source(), encoding="utf-8")

        for mode_name, flags in (("debug", []), ("release", ["--release"])):
            exe = cwd / f"dns_limits_{mode_name}"
            subprocess.run([*build, *flags, str(src), "-o", str(exe)],
                           check=True, stdout=subprocess.DEVNULL, timeout=30)
            proc = subprocess.run([*runner, str(exe)], cwd=cwd,
                                  capture_output=True, text=True, timeout=20)
            assert proc.returncode == 0 and proc.stdout.strip() == "ok", (
                f"{mode_name} failed: rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}"
            )
            if not args.target and not runner:
                verify_wire_linux(exe, expect_qname)


if __name__ == "__main__":
    main()
