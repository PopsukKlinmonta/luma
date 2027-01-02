"""Portable runtime and codegen regression checks for FreeBSD and shared runtime fixes.

Covers #142, #163, #175, #381, #527, #599, #653, #656, and #715.

Usage:
  python3 tests/cli/freebsd_regressions.py <luma>
      Run native runtime regressions on the current host plus cross-target
      codegen checks (guarded by available host tools).
  python3 tests/cli/freebsd_regressions.py <luma> --runtime-only [--target T] [--runner R]
      Run only the executable runtime regressions for target T.
  python3 tests/cli/freebsd_regressions.py <luma> --compile-dir DIR --target T
      Cross-compile standalone runtime test executables into DIR for target T.
  python3 tests/cli/freebsd_regressions.py --run-dir DIR --target T [--runner R]
      Execute pre-compiled runtime test executables from DIR.
"""
import argparse
import os
from pathlib import Path
import platform
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]

ALL_TARGETS = (
    "x86_64", "mbr", "uefi", "uefi-arm64", "esp32s3-c", "linux-kernel-c",
    "linux-kernel", "obj", "macos-x86_64", "macos-arm64", "freebsd-x86_64",
    "freebsd-arm64", "linux-arm64", "linux-arm32", "windows-x86_64",
    "windows-arm64", "windows-arm32", "linux-x86", "windows-x86",
    "arm-cortex-m", "riscv32", "riscv64", "xtensa",
)

STREAM_TARGETS = {"x86_64", "obj", "freebsd-x86_64"}
FORK_TARGETS = {
    "x86_64", "obj", "linux-arm64",
    "macos-x86_64", "macos-arm64",
    "freebsd-x86_64", "freebsd-arm64",
}

DESKTOP_TARGETS = (
    "x86_64", "linux-arm64",
    "macos-x86_64", "macos-arm64",
    "freebsd-x86_64", "freebsd-arm64",
    "windows-x86_64", "windows-arm64",
)

EPOLL_TARGETS = {
    "x86_64", "linux-arm64", "macos-arm64", "freebsd-x86_64", "freebsd-arm64",
}


def detect_host_target():
    sysname = platform.system().lower()
    mach = platform.machine().lower()
    is_arm64 = mach in ("arm64", "aarch64")
    is_x64 = mach in ("x86_64", "amd64")
    if sysname == "linux":
        if is_x64:
            return "x86_64"
        if is_arm64:
            return "linux-arm64"
    elif sysname == "darwin":
        if is_arm64:
            return "macos-arm64"
        if is_x64:
            return "macos-x86_64"
    elif sysname == "freebsd":
        if is_x64:
            return "freebsd-x86_64"
        if is_arm64:
            return "freebsd-arm64"
    elif sysname == "windows":
        if is_arm64:
            return "windows-arm64"
        if is_x64:
            return "windows-x86_64"
    return None


def is_windows_target(target):
    return target.startswith("windows-")


def is_posix_target(target):
    return not is_windows_target(target)


def exe_suffix(target):
    return ".exe" if is_windows_target(target) else ""


def pick_free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def run_luma(cc, subcmd, source, target, output=None, release=False):
    cmd = [cc, subcmd, "--target", target]
    if release:
        cmd.append("--release")
    cmd.append(str(source))
    if output is not None:
        cmd += ["-o", str(output)]
    return subprocess.run(cmd, capture_output=True, text=True, timeout=30)


def build(cc, source, output, target="x86_64", release=False):
    return run_luma(cc, "build", source, target, output=output, release=release)


def has_gnu_x64_objdump():
    objdump = shutil.which("objdump")
    if not objdump:
        return False
    try:
        r = subprocess.run([objdump, "--help"], capture_output=True, text=True, timeout=5)
        return "-b," in r.stdout or "--target=" in r.stdout
    except OSError:
        return False


def disassemble_x64_binary(path):
    if not has_gnu_x64_objdump():
        return None
    r = subprocess.run(
        ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", str(path)],
        capture_output=True, text=True, timeout=15,
    )
    if r.returncode != 0:
        return None
    return r.stdout


def disassemble_object(obj_path):
    for cmd in (
        ["objdump", "-d", "-r", "-M", "intel", str(obj_path)],
        ["llvm-objdump", "-d", "-r", "--x86-asm-syntax=intel", str(obj_path)],
    ):
        if shutil.which(cmd[0]):
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            if r.returncode == 0:
                return r.stdout
    return None


def assemble_x64_host_object(src_rel, out_obj, cwd):
    """Assemble an x86-64 compiler .s file with GNU as or awk+cc (FreeBSD/macOS)."""
    as_bin = shutil.which("as")
    if as_bin and platform.system().lower() == "linux" and platform.machine().lower() in ("x86_64", "amd64"):
        r = subprocess.run(
            [as_bin, "-64", "-I", ".", "-o", str(out_obj), src_rel],
            cwd=cwd, capture_output=True, text=True, timeout=15,
        )
        assert r.returncode == 0, r.stderr
        return True
    cc_bin = shutil.which("cc") or shutil.which("clang")
    awk_bin = shutil.which("awk")
    if cc_bin and awk_bin and platform.machine().lower() in ("x86_64", "amd64") and platform.system().lower() in ("freebsd", "darwin"):
        pre = Path(out_obj).with_suffix(".pre.s")
        with open(pre, "w", encoding="utf-8") as fh:
            r1 = subprocess.run(
                [awk_bin, "-f", str(ROOT / "tools/darwin-asm.awk"), src_rel],
                cwd=cwd, stdout=fh, stderr=subprocess.PIPE, text=True, timeout=15,
            )
            assert r1.returncode == 0, r1.stderr
        r2 = subprocess.run(
            [cc_bin, "-x", "assembler", "-c", "-I", ".", "-o", str(out_obj), str(pre)],
            cwd=cwd, capture_output=True, text=True, timeout=15,
        )
        assert r2.returncode == 0, r2.stderr
        return True
    return False


# --- Runtime test sources ---

READLINE_SRC = '''import * as fs from "fs";

function main() {
    let count: i64 = 0;
    let chars: i64 = 0;
    while (true) {
        const line = fs.readLine();
        if (line == null) { break; }
        const s: str = line;
        count = count + 1;
        chars = chars + s.len();
        if (count <= 10) {
            println(`L${count}:${s.len()}`);
        }
    }
    // Repeated EOF calls must continue returning null.
    assert(fs.readLine() == null);
    assert(fs.readLine() == null);
    assert(fs.readLine() == null);
    println(`total=${count} chars=${chars}`);
}
'''

VEC_SRC = '''import * as os from "os";

function dirtyAndCheck(sz: i64): i64 {
    {
        let dirty: Vec<i64> = Vec.new();
        let i: i64 = 0;
        while (i < sz) {
            dirty.push(0x123456789ABCDEF);
            i = i + 1;
        }
        assert(dirty.len() == sz);
    }
    let z = Vec<i64>.zeroed(sz);
    let bad: i64 = 0;
    let i: i64 = 0;
    while (i < sz) {
        if (z[i] != 0) { bad = bad + 1; }
        i = i + 1;
    }
    return bad;
}

function oneRound(x: i64): i64 {
    let v: Vec<i64> = Vec.new();
    v.push(x);
    return v[0];
}

function main() {
    const mode = os.arg(1) ?? "1000";
    let rounds: i64 = 1000;
    if (mode == "100000") { rounds = 100000; }
    // Cover small slab classes (64..2048B) and page-sized (>= 4096B) blocks.
    let bad: i64 = 0;
    bad = bad + dirtyAndCheck(8);
    bad = bad + dirtyAndCheck(16);
    bad = bad + dirtyAndCheck(64);
    bad = bad + dirtyAndCheck(200);
    bad = bad + dirtyAndCheck(512);
    assert(bad == 0);
    let total: i64 = 0;
    let i: i64 = 0;
    while (i < rounds) {
        total = total + oneRound(i);
        i = i + 1;
    }
    println(`rounds=${rounds} total=${total} zeroed_bad=${bad}`);
}
'''

UDP_BATCH_SRC = '''import * as net from "net";
import * as os from "os";

function parsePort(s: str): i64 {
    let v: i64 = 0;
    for (const i of 0..s.len()) {
        v = v * 10 + (s[i] as i64) - 48;
    }
    return v;
}

function sendReadonly(fd: i64, bufs: readonly u8[], peers: readonly u8[], lens: readonly i64[]): i64 {
    const n = net.udpSendBatch(fd, bufs, peers, lens, 2, 64);
    assert(lens[0] == 200);
    assert(lens[1] == -3);
    return n;
}

function main() {
    const port = parsePort(os.arg(1) ?? "28723");
    const fd = net.udpBind("127.0.0.1", port);
    assert(fd >= 0);
    let bufs: u8[256] = [0; 256];
    let peers: u8[64] = [0; 64];
    let rlens: i64[4] = [0; 4];

    // Blocking socket with 0 packets waiting must return negative at once (#142).
    const empty = net.udpRecvBatch(fd, bufs, peers, rlens, 64);
    assert(empty < 0);

    // Blocking socket with 1 waiting packet and 4-slot lens returns 1 (#142).
    assert(net.udpSendTo(fd, "127.0.0.1", port, "hello") == 5);
    os.sleepMs(25);
    const got = net.udpRecvBatch(fd, bufs, peers, rlens, 64);
    assert(got == 1);
    assert(rlens[0] == 5);
    assert(bufs[0] == 104 && bufs[4] == 111);

    // Reuse the OS-native sockaddr_in returned in peers[0..15] for udpSendBatch (#656).
    for (const i of 0..16) {
        peers[16 + i] = peers[i];
    }
    const slens: i64[2] = [200, -3];
    const sent = sendReadonly(fd, bufs, peers, slens);
    assert(sent >= 1);
    assert(slens[0] == 200 && slens[1] == -3);
    net.close(fd);
    println("udp_batch_ok");
}
'''

EPOLL_KQUEUE_SRC = '''import * as net from "net";
import * as os from "os";

function parsePort(s: str): i64 {
    let v: i64 = 0;
    for (const i of 0..s.len()) {
        v = v * 10 + (s[i] as i64) - 48;
    }
    return v;
}

function main() {
    const p1 = parsePort(os.arg(1) ?? "28725");
    const p2 = parsePort(os.arg(2) ?? "28726");
    const ep = net.epollCreate();
    assert(ep >= 0);

    const fd1 = net.udpBind("127.0.0.1", p1);
    assert(fd1 >= 0);
    assert(net.udpSendTo(fd1, "127.0.0.1", p1, "ping") == 4);
    os.sleepMs(20);
    assert(net.epollAdd(ep, fd1, 5) == 0);
    let out: i64[8] = [0; 8];
    const n1 = net.epollWait(ep, out, 100);
    assert(n1 == 1 && out[0] == fd1);

    const fd2 = net.udpBind("127.0.0.1", p2);
    assert(fd2 >= 0);
    assert(net.udpSendTo(fd2, "127.0.0.1", p2, "pong") == 4);
    os.sleepMs(20);
    assert(net.epollAdd(ep, fd2, 5) == 0);
    const n2 = net.epollWait(ep, out, 100);
    assert(n2 == 2 && out[0] != out[1]);
    assert((out[0] == fd1 && out[1] == fd2) || (out[0] == fd2 && out[1] == fd1));

    // Drop write interest on fd1 via epollMod and drain its packet (#653 EV_DELETE check).
    assert(net.epollMod(ep, fd1, 1) == 0);
    let sink: u8[32] = [0; 32];
    let peer: u8[16] = [0; 16];
    assert(net.udpRecvFrom(fd1, sink, peer) == 4);
    const n3 = net.epollWait(ep, out, 100);
    assert(n3 == 1 && out[0] == fd2);

    assert(net.epollDel(ep, fd2) == 0);
    assert(net.epollDel(ep, fd1) == 0);
    assert(net.epollWait(ep, out, 10) == 0);

    net.close(fd1);
    net.close(fd2);
    net.close(ep);
    println("epoll_kqueue_ok");
}
'''

FS_EXEC_POSIX_SRC = '''import * as fs from "fs";
import * as os from "os";

function main() {
    const dir = os.arg(1) ?? "";
    const fileA = os.arg(2) ?? "";
    const fileB = os.arg(3) ?? "";
    assert(fs.isDir(dir));
    assert(!fs.isFile(dir));
    assert(fs.isFile(fileA));
    assert(!fs.isDir(fileA));
    switch (fs.fileSize(fileA)) {
        case ok(sz): { assert(sz == 5); }
        case err(e): { assert(false); }
    }
    switch (fs.fileSize(fileB)) {
        case ok(sz): { assert(sz == 7); }
        case err(e): { assert(false); }
    }
    const entries = fs.listDir(dir);
    assert(entries.len() == 3);
    for (const i of 0..entries.len()) {
        println(`ENT:${entries[i]}`);
    }
    assert(os.exec("true") == 0);
    assert(os.exec("exit 9") == 9);
    switch (os.execOutput("printf ok381")) {
        case ok(s): { assert(s == "ok381"); println(`OUT:${s}`); }
        case err(e): { assert(false); }
    }
}
'''

FS_STAT_WIN_SRC = '''import * as fs from "fs";
import * as os from "os";

function main() {
    const dir = os.arg(1) ?? "";
    const fileA = os.arg(2) ?? "";
    const fileB = os.arg(3) ?? "";
    assert(fs.isDir(dir));
    assert(!fs.isFile(dir));
    assert(fs.isFile(fileA));
    assert(!fs.isDir(fileA));
    switch (fs.fileSize(fileA)) {
        case ok(sz): { assert(sz == 5); }
        case err(e): { assert(false); }
    }
    switch (fs.fileSize(fileB)) {
        case ok(sz): { assert(sz == 7); }
        case err(e): { assert(false); }
    }
    const entries = fs.listDir(dir);
    assert(entries.len() == 3);
    for (const i of 0..entries.len()) {
        println(`ENT:${entries[i]}`);
    }
    println("OUT:ok381");
}
'''


def compile_runtime_binaries(cc, out_dir, target):
    """Compile all runtime test binaries for `target` into `out_dir`."""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    suf = exe_suffix(target)
    specs = [
        ("t_readline", READLINE_SRC, False),
        ("t_vec", VEC_SRC, True),
        ("t_fs_exec", FS_STAT_WIN_SRC if is_windows_target(target) else FS_EXEC_POSIX_SRC, False),
    ]
    if is_posix_target(target):
        specs.append(("t_udp_batch", UDP_BATCH_SRC, False))
    if target in EPOLL_TARGETS:
        specs.append(("t_epoll_kqueue", EPOLL_KQUEUE_SRC, False))
    for name, src_text, rel in specs:
        lm = out_dir / f"{name}.lm"
        exe = out_dir / f"{name}{suf}"
        lm.write_text(src_text, encoding="utf-8")
        res = build(cc, lm, exe, target=target, release=rel)
        assert res.returncode == 0, f"failed to build {name} for {target}:\n{res.stderr}"


def trace_syscall_count(cmd, syscall_name, stdin_bytes=None):
    """Return syscall count via strace (Linux) or truss (FreeBSD), or None if unavailable."""
    sysname = platform.system().lower()
    if sysname == "linux" and shutil.which("strace"):
        r = subprocess.run(
            ["strace", "-c", "-e", f"trace={syscall_name}", *cmd],
            input=stdin_bytes, capture_output=True, timeout=60,
        )
        assert r.returncode == 0, r.stderr.decode(errors="replace")
        m = re.search(rf"^\s*[\d.]+\s+[\d.]+\s+\d+\s+(\d+)\s+(?:\d+\s+)?{syscall_name}\s*$",
                      r.stderr.decode(errors="replace"), re.M)
        return int(m.group(1)) if m else 0
    if sysname == "freebsd" and shutil.which("truss"):
        r = subprocess.run(
            ["truss", "-c", *cmd],
            input=stdin_bytes, capture_output=True, timeout=60,
        )
        assert r.returncode == 0, r.stderr.decode(errors="replace")
        m = re.search(rf"^{syscall_name}\s+[\d.]+\s+(\d+)\s+\d+\s*$",
                      r.stderr.decode(errors="replace"), re.M)
        return int(m.group(1)) if m else 0
    return None


def run_runtime_suite(cc, tmp, target, runner=None, prebuilt_dir=None):
    """Execute runtime regressions for `target` (using prebuilt binaries if supplied)."""
    prefix = [runner] if runner else []
    suf = exe_suffix(target)
    bin_dir = Path(prebuilt_dir) if prebuilt_dir else (tmp / f"rt_{target}")
    if prebuilt_dir is None:
        compile_runtime_binaries(cc, bin_dir, target)

    # 1. #163 buffered fs.readLine: edge lengths, CRLF, EOF, repeated EOF, 80k lines
    rl_bin = bin_dir / f"t_readline{suf}"
    edge_payload = (
        b"\n"
        + b"a" * 255 + b"\r\n"
        + b"b" * 256 + b"\n"
        + b"c" * 4095 + b"\r\n"
        + b"d" * 4096 + b"\n"
        + b"e" * 4097 + b"\r\n"
        + b"f" * 8192 + b"\n"
        + b"tail_no_nl"
    )
    r = subprocess.run([*prefix, str(rl_bin)], input=edge_payload, capture_output=True, timeout=30)
    assert r.returncode == 0, (target, r.returncode, r.stdout, r.stderr)
    out = r.stdout.decode("utf-8").replace("\r\n", "\n")
    expected_edge = (
        "L1:0\nL2:255\nL3:256\nL4:4095\nL5:4096\nL6:4097\nL7:8192\nL8:10\n"
        "total=8 chars=21001\n"
    )
    assert out == expected_edge, (target, out, expected_edge)

    r_empty = subprocess.run([*prefix, str(rl_bin)], input=b"", capture_output=True, timeout=30)
    assert r_empty.returncode == 0, (target, r_empty.returncode, r_empty.stdout, r_empty.stderr)
    assert r_empty.stdout.decode("utf-8").replace("\r\n", "\n") == "total=0 chars=0\n"

    big_payload = (b"01234567890123456789012345678\n") * 80000
    r_big = subprocess.run([*prefix, str(rl_bin)], input=big_payload, capture_output=True, timeout=60)
    assert r_big.returncode == 0, (target, r_big.returncode, r_big.stdout, r_big.stderr)
    assert "total=80000 chars=2320000\n" in r_big.stdout.decode("utf-8").replace("\r\n", "\n")

    if not prefix:
        reads = trace_syscall_count([str(rl_bin)], "read", stdin_bytes=big_payload)
        if reads is not None:
            assert reads < 1000, f"{target}: expected buffered readLine (<1000 reads), got {reads}"

    # Concurrent line_buffer.lm when building locally on POSIX targets
    if prebuilt_dir is None and is_posix_target(target) and cc:
        lb_exe = bin_dir / f"t_line_buffer{suf}"
        res = build(cc, ROOT / "tests/sync/line_buffer.lm", lb_exe, target=target)
        assert res.returncode == 0, res.stderr
        r_lb = subprocess.run([*prefix, str(lb_exe)], input=b"apple\npeach\n", capture_output=True, timeout=30)
        assert r_lb.returncode == 0 and r_lb.stdout.decode().strip() == "ok", \
            (target, r_lb.returncode, r_lb.stdout, r_lb.stderr)

    # 2. #175 Vec reuse cache / slabs + Vec.zeroed across small & page-sized blocks
    vec_bin = bin_dir / f"t_vec{suf}"
    for rounds, want_total in (("1000", "499500"), ("100000", "4999950000")):
        t0 = time.monotonic()
        rv = subprocess.run([*prefix, str(vec_bin), rounds], capture_output=True, text=True, timeout=60)
        dt = time.monotonic() - t0
        assert rv.returncode == 0, (target, rounds, rv.returncode, rv.stdout, rv.stderr)
        line = rv.stdout.replace("\r\n", "\n").strip()
        assert line == f"rounds={rounds} total={want_total} zeroed_bad=0", (target, line)
        if not prefix and rounds == "100000":
            assert dt < 5.0, f"{target}: 100k short-lived Vec rounds unexpectedly slow ({dt:.2f}s)"

    if not prefix:
        m1 = trace_syscall_count([str(vec_bin), "1000"], "mmap")
        m2 = trace_syscall_count([str(vec_bin), "100000"], "mmap")
        if m1 is not None and m2 is not None:
            assert m1 == m2 and m1 <= 10, f"{target}: mmap count grew with rounds ({m1} vs {m2})"

    # 3. #142, #656 UDP batch (POSIX) & #527, #653 epoll/kqueue dedup + EV_DELETE
    if is_posix_target(target):
        udp_bin = bin_dir / f"t_udp_batch{suf}"
        port = str(pick_free_udp_port())
        ru = subprocess.run([*prefix, str(udp_bin), port], capture_output=True, text=True, timeout=30)
        assert ru.returncode == 0 and ru.stdout.strip() == "udp_batch_ok", \
            (target, ru.returncode, ru.stdout, ru.stderr)

    if target in EPOLL_TARGETS:
        ep_bin = bin_dir / f"t_epoll_kqueue{suf}"
        p1 = str(pick_free_udp_port())
        p2 = str(pick_free_udp_port())
        while p2 == p1:
            p2 = str(pick_free_udp_port())
        re_p = subprocess.run([*prefix, str(ep_bin), p1, p2], capture_output=True, text=True, timeout=30)
        assert re_p.returncode == 0 and re_p.stdout.strip() == "epoll_kqueue_ok", \
            (target, re_p.returncode, re_p.stdout, re_p.stderr)

    # 4. #381 controlled directory fixture (stat, listDir) + os.exec / os.execOutput
    fix = tmp / f"fixture_{target}"
    fix.mkdir(exist_ok=True)
    file_a = fix / "a.txt"
    file_b = fix / "b.txt"
    sub_dir = fix / "sub"
    file_a.write_bytes(b"alpha")
    file_b.write_bytes(b"beta123")
    sub_dir.mkdir(exist_ok=True)

    fe_bin = bin_dir / f"t_fs_exec{suf}"
    rf = subprocess.run(
        [*prefix, str(fe_bin), str(fix), str(file_a), str(file_b)],
        capture_output=True, text=True, timeout=30,
    )
    assert rf.returncode == 0, (target, rf.returncode, rf.stdout, rf.stderr)
    lines = [ln.strip() for ln in rf.stdout.replace("\r\n", "\n").splitlines() if ln.strip()]
    entries = sorted(ln[4:] for ln in lines if ln.startswith("ENT:"))
    assert entries == ["a.txt", "b.txt", "sub"], (target, entries, lines)
    assert "OUT:ok381" in lines, (target, lines)
    print(f"PASS {target} fs fixture: entries={entries} OUT:ok381")


def check_381_eintr_runtime(cc, tmp):
    """Runtime EINTR interruption test for BOTH read and wait4 in os.exec/os.execOutput (#381)."""
    if platform.system().lower() != "linux" or platform.machine().lower() not in ("x86_64", "amd64"):
        return
    cc_bin = shutil.which("cc") or shutil.which("clang")
    if cc_bin:
        lm = tmp / "exec_eintr.lm"
        lm.write_text('''import * as os from "os";

export function run_exec_wait(): i64 {
    return os.exec("sleep 0.12; exit 7");
}

export function run_exec_read(): i64 {
    switch (os.execOutput("printf part1; sleep 0.10; printf part2")) {
        case ok(s): {
            if (s == "part1part2") { return 1; }
            return -2;
        }
        case err(e): { return -100 - e; }
    }
}
''', encoding="utf-8")
        obj = tmp / "exec_eintr.o"
        res = build(cc, lm, obj, target="obj")
        assert res.returncode == 0, res.stderr
        driver = tmp / "eintr_driver.c"
        driver.write_text('''#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/time.h>

extern int64_t run_exec_wait(void);
extern int64_t run_exec_read(void);

static volatile sig_atomic_t hits = 0;
static void on_alarm(int sig) { (void)sig; hits++; }

int main(void) {
    struct sigaction sa = {0};
    sa.sa_handler = on_alarm;
    sa.sa_flags = 0; // Explicitly omit SA_RESTART so read() and wait4() return EINTR.
    if (sigaction(SIGALRM, &sa, NULL) != 0) return 10;

    struct itimerval it = {{0, 5000}, {0, 5000}};
    if (setitimer(ITIMER_REAL, &it, NULL) != 0) return 11;

    hits = 0;
    int64_t rc = run_exec_wait();
    int wait_hits = hits;

    hits = 0;
    int64_t ok = run_exec_read();
    int read_hits = hits;

    struct itimerval stop = {{0, 0}, {0, 0}};
    setitimer(ITIMER_REAL, &stop, NULL);

    printf("wait_rc=%lld wait_hits=%d read_ok=%lld read_hits=%d\\n",
           (long long)rc, wait_hits, (long long)ok, read_hits);
    if (rc != 7 || wait_hits < 5) return 1;
    if (ok != 1 || read_hits < 5) return 2;
    return 0;
}
''', encoding="utf-8")
        exe = tmp / "eintr_driver"
        subprocess.run([cc_bin, "-no-pie", str(driver), str(obj), "-o", str(exe)], check=True, timeout=20)
        r = subprocess.run([str(exe)], capture_output=True, text=True, timeout=15)
        assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)

    # Also run deterministic strace EINTR injection when strace is available (e.g. Linux CI).
    if shutil.which("strace"):
        src = tmp / "exec_strace.lm"
        src.write_text('''import * as os from "os";
function main() {
    assert(os.exec("exit 7") == 7);
    switch (os.execOutput("printf ok_eintr")) {
        case ok(s): { assert(s == "ok_eintr"); println(s); }
        case err(e): { assert(false); }
    }
}
''', encoding="utf-8")
        exe = tmp / "exec_strace"
        res = build(cc, src, exe, target="x86_64")
        assert res.returncode == 0, res.stderr
        for sc in ("read", "wait4"):
            r = subprocess.run(
                ["strace", "-e", f"trace={sc}", "-e", f"inject={sc}:error=EINTR:when=1", str(exe)],
                capture_output=True, text=True, timeout=15,
            )
            assert r.returncode == 0 and r.stdout.strip() == "ok_eintr", (sc, r.stdout, r.stderr)
            assert "EINTR" in r.stderr, (sc, r.stderr)


# --- Cross-target & static codegen checks ---

def check_142_656_static(cc, tmp):
    """#142 & #656 static verification for FreeBSD x86_64 and FreeBSD ARM64."""
    src = tmp / "udp_batch_static.lm"
    src.write_text('''import * as net from "net";
function main() {
    const fd = net.udpBind("127.0.0.1", 0);
    let bufs: u8[128] = [0; 128];
    let peers: u8[32] = [0; 32];
    let rlens: i64[2] = [0, 0];
    const slens: i64[2] = [200, -3];
    const r = net.udpRecvBatch(fd, bufs, peers, rlens, 64);
    const s = net.udpSendBatch(fd, bufs, peers, slens, 2, 64);
    println(r + s);
}
''', encoding="utf-8")

    # FreeBSD x86_64
    x64 = tmp / "udp_fbsd_x64"
    res = build(cc, src, x64, target="freebsd-x86_64")
    assert res.returncode == 0, res.stderr
    dis = disassemble_x64_binary(x64)
    if dis is not None:
        assert re.search(r"mov\s+r10d,0x80\n(?:[^\n]*\n){0,6}[^\n]*mov\s+eax,0x1d\n[^\n]*syscall", dis), \
            "freebsd-x86_64 udpRecvBatch missing MSG_DONTWAIT (0x80) before SYS_recvfrom (0x1d)"
        sendto_m = re.search(r"mov\s+eax,0x85\n[^\n]*syscall\n((?:[^\n]*\n){1,12})", dis)
        assert sendto_m, "freebsd-x86_64 udpSendBatch SYS_sendto (0x85) not found"
        assert "[r15+rcx*8]" not in sendto_m.group(1), \
            f"freebsd-x86_64 udpSendBatch writes back into lens array:\n{sendto_m.group(0)}"

    # FreeBSD ARM64 (pure word inspection, portable to every host)
    a64 = tmp / "udp_fbsd_a64"
    res = build(cc, src, a64, target="freebsd-arm64")
    assert res.returncode == 0, res.stderr
    raw = a64.read_bytes()
    words = [struct.unpack_from("<I", raw, i)[0] for i in range(0, len(raw) - 3, 4)]
    assert any(
        words[i] == 0xD2801003 and 0xD28003A8 in words[i:i + 8]
        for i in range(len(words))
    ), "freebsd-arm64 udpRecvBatch missing mov x3, #0x80 before SYS_recvfrom (29)"
    assert any(
        words[i] == 0xB500005A and words[i + 1] == 0xF8397AC0
        for i in range(len(words) - 1)
    ), "freebsd-arm64 udpSendBatch missing cbnz x26 guard before str to lens"
    # Verify negative and >stride clamping on FreeBSD ARM64 send path
    assert any(
        words[i:i + 5] == [0xF8797AC2, 0xF100005F, 0x9A9FA042, 0xEB18005F, 0x9A983042]
        for i in range(len(words) - 4)
    ), "freebsd-arm64 udpSendBatch missing negative/stride length clamp sequence"


def check_527_653_static(cc, tmp):
    """#527 & #653: unified ARM64 kqueue, full machine-word comment audit, and emitted code checks."""
    inc = (ROOT / "compiler/backend/arm64/modules/rt_net_epoll_simd.inc").read_text(encoding="utf-8")
    assert ".Lne_a64_kqueue:" in inc, "ARM64 kqueue helper must be unified as .Lne_a64_kqueue"
    assert ".Lne_a64_macos:" not in inc and ".Lne_a64_fbsd:" not in inc, \
        "Separate macOS/FreeBSD ARM64 kqueue copies should be removed"

    # Check ALL forms of constant machine words (.long, WORD_PAIR, mov edi, a64_word_*) have comments.
    in_checked = None
    uncommented = []
    for lineno, line in enumerate(inc.splitlines(), 1):
        for name in (".Lne_a64_kqueue:", "a64_emit_net_copy_bytes:", "a64_emit_net_find_hdr:"):
            if line.startswith(name):
                in_checked = name
        if in_checked and re.match(r"^(a64_emit_|\.Lnub_a64_)", line) and not line.startswith(in_checked):
            in_checked = None
        if in_checked:
            code, _, comment = line.partition("#")
            if re.search(r"0x[0-9A-Fa-f]{7,8}\b", code):
                if not comment.strip():
                    uncommented.append((lineno, in_checked, line.strip()))
    assert not uncommented, f"Uncommented ARM64 machine words: {uncommented[:5]}"

    src = tmp / "epoll_static.lm"
    src.write_text('''import * as net from "net";
function main() {
    const ep = net.epollCreate();
    const fd = net.udpBind("127.0.0.1", 0);
    let out: i64[4] = [0; 4];
    const _a = net.epollAdd(ep, fd, 5);
    const _m = net.epollMod(ep, fd, 1);
    const n = net.epollWait(ep, out, 0);
    const _d = net.epollDel(ep, fd);
    println(n);
}
''', encoding="utf-8")

    for tgt, sys_word, stride_word in (
        ("freebsd-arm64", 0xD2804608, 0x8B09196A),  # mov x8, #560 ; add x10, x11, x9, lsl #6 (64B)
        ("macos-arm64",   0xD2802D70, 0x8B09156A),  # mov x16, #363 ; add x10, x11, x9, lsl #5 (32B)
    ):
        out = tmp / f"ep_{tgt}"
        res = build(cc, src, out, target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)
        raw = out.read_bytes()
        words = [struct.unpack_from("<I", raw, i)[0] for i in range(0, len(raw) - 3, 4)]
        assert sys_word in words, f"{tgt}: missing SYS_kevent immediate word {hex(sys_word)}"
        assert stride_word in words, f"{tgt}: missing kevent stride word {hex(stride_word)}"
        assert 0x52800049 in words and 0xBA420800 in words, \
            f"{tgt}: missing EV_DELETE (mov w9, #2) or ENOENT ignore (ccmn x0, #2)"
        assert any(
            words[i] == 0xF86D7A8E and words[i + 1] == 0xEB0A01DF
            for i in range(len(words) - 1)
        ), f"{tgt}: missing epollWait outFds dedup scan loop"

    res_x64 = build(cc, src, tmp / "ep_freebsd-x86_64", target="freebsd-x86_64")
    assert res_x64.returncode == 0, res_x64.stderr


def check_599_static(tmp):
    """#599: FreeBSD host main.o has zero raw syscall instructions and calls sys_sleep_ns."""
    ver_inc = ROOT / "build/gen/version.inc"
    if not ver_inc.exists():
        return
    fdir = tmp / "fbsd_host_check"
    (fdir / "build/gen").mkdir(parents=True)
    os.symlink(ROOT / "compiler", fdir / "compiler")
    ver = ver_inc.read_text(encoding="utf-8")
    ver = re.sub(r"(\.equ\s+HOST_FREEBSD,\s*)\d+", r"\g<1>1", ver)
    ver = re.sub(r"(\.equ\s+HOST_DARWIN,\s*)\d+", r"\g<1>0", ver)
    ver = re.sub(r"(\.equ\s+HOST_WIN64,\s*)\d+", r"\g<1>0", ver)
    (fdir / "build/gen/version.inc").write_text(ver, encoding="utf-8")

    main_o = fdir / "main.o"
    sys_o = fdir / "sys_freebsd.o"
    if not assemble_x64_host_object("compiler/entry/main.s", main_o, fdir):
        return
    assert assemble_x64_host_object("compiler/common/sys_freebsd.s", sys_o, fdir)

    main_dis = disassemble_object(main_o)
    sys_dis = disassemble_object(sys_o)
    if main_dis is None or sys_dis is None:
        return
    assert not re.search(r"\bsyscall\b", main_dis), \
        "FreeBSD host main.o must not contain raw syscall instructions"
    assert "sys_sleep_ns" in main_dis, "FreeBSD host main.o must call sys_sleep_ns for build retry"
    assert re.search(r"<_?sys_sleep_ns>:", sys_dis), "sys_freebsd.o missing sys_sleep_ns"
    m = re.search(r"<_?sys_sleep_ns>:(.*?)(?:\n\n|\Z)", sys_dis, re.S)
    assert m and ("0xf0" in m.group(1) or "240" in m.group(1)) and "syscall" in m.group(1), \
        f"sys_sleep_ns does not invoke FreeBSD nanosleep (240 / 0xf0):\n{m.group(0) if m else ''}"


def extract_diag_targets(stderr_text, title_needle):
    """Extract canonical target names from the diagnostic block matching title_needle."""
    blocks = re.split(r"(?=^error\[)", stderr_text, flags=re.M)
    matched = [b for b in blocks if title_needle in b]
    assert matched, f"diagnostic matching {title_needle!r} not found in:\n{stderr_text}"
    mentioned = set()
    for block in matched:
        relevant = [
            ln for ln in block.splitlines()
            if "caused by:" in ln or "help / what you can do:" in ln
        ]
        joined = "\n".join(relevant)
        for tgt in ALL_TARGETS:
            if re.search(rf"(?<![A-Za-z0-9_-]){re.escape(tgt)}(?![A-Za-z0-9_-])", joined):
                mentioned.add(tgt)
    return mentioned


def check_715_static(cc, tmp):
    """#715: full 23-target check/build matrix for file streams & os.fork + safe temp file obj run."""
    stream_matrix_src = tmp / "stream_715_matrix.lm"
    stream_matrix_src.write_text('''import * as fs from "fs";
function main() {
    const fd = fs.openRead("x");
    const _c = fs.close(fd);
}
''', encoding="utf-8")

    fork_src = tmp / "fork_715.lm"
    fork_src.write_text('''import * as os from "os";
function main() {
    const pid = os.fork();
    println(pid);
}
''', encoding="utf-8")

    # Full 23-target matrix for both `check` and `build`, checking exact diagnostic target sets
    for label, src, expected_ok, title_needle in (
        ("stream", stream_matrix_src, STREAM_TARGETS, "persistent file streams are unavailable"),
        ("fork", fork_src, FORK_TARGETS, "os.fork() is unavailable"),
    ):
        check_ok = set()
        build_ok = set()
        for tgt in ALL_TARGETS:
            rc = run_luma(cc, "check", src, tgt)
            ext = ".o" if tgt == "obj" else exe_suffix(tgt)
            rb = run_luma(cc, "build", src, tgt, output=tmp / f"{label}_{tgt}{ext}")
            if rc.returncode == 0:
                check_ok.add(tgt)
            else:
                got_targets = extract_diag_targets(rc.stderr, title_needle)
                assert got_targets == expected_ok, \
                    (label, tgt, "check diag mismatch:", got_targets, expected_ok, rc.stderr)
            if rb.returncode == 0:
                build_ok.add(tgt)
            else:
                got_targets = extract_diag_targets(rb.stderr, title_needle)
                assert got_targets == expected_ok, \
                    (label, tgt, "build diag mismatch:", got_targets, expected_ok, rb.stderr)
        assert check_ok == expected_ok, (label, "check_ok", check_ok, expected_ok)
        assert build_ok == expected_ok, (label, "build_ok", build_ok, expected_ok)

    # Link & run --target obj on Linux x86_64 using a unique path inside tmp (never fixed /tmp/...)
    if platform.system().lower() == "linux" and platform.machine().lower() in ("x86_64", "amd64"):
        cc_bin = shutil.which("cc") or shutil.which("clang")
        if cc_bin:
            stream_obj_src = tmp / "stream_715_obj.lm"
            stream_obj_src.write_text('''import * as fs from "fs";
import * as os from "os";
function main() {
    const p = os.arg(1) ?? "";
    const w = fs.openWrite(p);
    assert(w >= 0);
    const data: u8[4] = [65, 66, 67, 68];
    assert(fs.write(w, data, 0, 4) == 4);
    assert(fs.close(w) == 0);
    const r = fs.openRead(p);
    assert(r >= 0);
    let buf: u8[4] = [0; 4];
    assert(fs.read(r, buf, 0, 4) == 4);
    assert(fs.close(r) == 0);
    const _rm = fs.remove(p);
    println(buf[0] + buf[3]);
}
''', encoding="utf-8")
            obj_file = tmp / "stream_715_run.o"
            res = build(cc, stream_obj_src, obj_file, target="obj")
            assert res.returncode == 0, res.stderr
            exe = tmp / "stream_obj_bin"
            subprocess.run([cc_bin, "-no-pie", str(obj_file), "-o", str(exe)], check=True, timeout=20)
            unique_file = tmp / "stream_715_unique.bin"
            out = subprocess.check_output([str(exe), str(unique_file)], text=True, timeout=15).strip()
            assert out == "133", f"Expected 133 from --target obj stream binary, got {out!r}"
            assert not unique_file.exists()


def check_163_175_static(cc, tmp):
    """Cross-build #163 and #175 for all 8 desktop targets and check buffered/cached codegen."""
    rl_src = tmp / "rl_static.lm"
    rl_src.write_text(READLINE_SRC, encoding="utf-8")
    vec_src = tmp / "vec_static.lm"
    vec_src.write_text(VEC_SRC, encoding="utf-8")

    for tgt in DESKTOP_TARGETS:
        suf = exe_suffix(tgt)
        rl_out = tmp / f"rl_{tgt}{suf}"
        vec_out = tmp / f"vec_{tgt}{suf}"
        r1 = build(cc, rl_src, rl_out, target=tgt)
        assert r1.returncode == 0, (tgt, r1.stderr)
        r2 = build(cc, vec_src, vec_out, target=tgt, release=True)
        assert r2.returncode == 0, (tgt, r2.stderr)

        if tgt in ("macos-x86_64", "freebsd-x86_64", "windows-x86_64"):
            dis = disassemble_x64_binary(rl_out)
            if dis is not None:
                assert "0x1000" in dis, f"{tgt}: fs.readLine missing 4096-byte (0x1000) read"
            raw_v = vec_out.read_bytes()
            assert raw_v.count(b"\xf0\x41\x0f\xba\x28\x00") >= 2, \
                f"{tgt}: Vec grow/free missing reuse cache spinlock (lock bts)"
        elif tgt in ("macos-arm64", "freebsd-arm64", "windows-arm64"):
            raw_r = rl_out.read_bytes()
            words_r = [struct.unpack_from("<I", raw_r, i)[0] for i in range(0, len(raw_r) - 3, 4)]
            assert 0xD2820002 in words_r, f"{tgt}: fs.readLine missing mov x2, #4096 (0xD2820002)"
            if tgt == "windows-arm64":
                raw_v = vec_out.read_bytes()
                words_v = [struct.unpack_from("<I", raw_v, i)[0] for i in range(0, len(raw_v) - 3, 4)]
                assert 0xD2880001 in words_v and 0xF140043F in words_v, \
                    "windows-arm64 Vec missing 16 KiB slab page / 4096B threshold"
                # Verify Windows ARM64 listDir passes x2 = #8 (sizeof(str)) before HELPER_VEC_PUSH
                ld_src = tmp / "ld_wa64.lm"
                ld_src.write_text(FS_STAT_WIN_SRC, encoding="utf-8")
                ld_out = tmp / "ld_wa64.exe"
                r3 = build(cc, ld_src, ld_out, target="windows-arm64")
                assert r3.returncode == 0, r3.stderr
                raw_l = ld_out.read_bytes()
                words_l = [struct.unpack_from("<I", raw_l, i)[0] for i in range(0, len(raw_l) - 3, 4)]
                assert any(
                    words_l[i] == 0xF940B7E1 and words_l[i + 1] == 0xD2800102
                    for i in range(len(words_l) - 1)
                ), "windows-arm64 HELPER_FS_LIST_DIR missing mov x2, #8 before HELPER_VEC_PUSH"


def check_381_static(cc, tmp):
    """#381: unified x86_64 stat/listDir/exec macros + EINTR retry on Linux, macOS, and FreeBSD."""
    fs_os = (ROOT / "compiler/backend/x86_64/modules/rt_fs_os.inc").read_text(encoding="utf-8")
    fbsd = (ROOT / "compiler/backend/x86_64/modules/rt_freebsd.inc").read_text(encoding="utf-8")
    for macro in (".macro X64_FS_STAT", ".macro X64_FS_LIST_DIR", ".macro X64_OS_EXEC"):
        assert macro in fs_os, f"Missing unified macro {macro}"
    for old_lbl in (".Lfbsd_fs_stat_start:", ".Lfbsd_fs_ld_start:", ".Lfbsd_os_exec_start:"):
        assert old_lbl not in fbsd, f"Duplicate FreeBSD helper {old_lbl} still in rt_freebsd.inc"

    src = tmp / "fe_static.lm"
    src.write_text(FS_EXEC_POSIX_SRC, encoding="utf-8")
    for tgt in ("x86_64", "macos-x86_64", "freebsd-x86_64"):
        out = tmp / f"fe_{tgt}"
        res = build(cc, src, out, target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)

    lin_dis = disassemble_x64_binary(tmp / "fe_x86_64")
    if lin_dis is not None:
        eintr_lin = re.findall(r"syscall\n[^\n]*cmp\s+rax,0xfffffffffffffffc", lin_dis)
        assert len(eintr_lin) >= 2, f"Linux os.exec missing EINTR retry on read/wait4: {eintr_lin}"

    mac_dis = disassemble_x64_binary(tmp / "fe_macos-x86_64")
    if mac_dis is not None:
        for sysno in ("0x2000003", "0x2000007"):
            assert re.search(rf"mov\s+eax,{sysno}\n[^\n]*syscall\n[^\n]*jae[^\n]*\n[^\n]*cmp\s+eax,0x4", mac_dis), \
                f"macOS os.exec missing EINTR retry after syscall {sysno}"

    fbsd_dis = disassemble_x64_binary(tmp / "fe_freebsd-x86_64")
    if fbsd_dis is not None:
        for sysno in ("0x3", "0x7"):
            assert re.search(rf"mov\s+eax,{sysno}\n[^\n]*syscall\n[^\n]*jae[^\n]*\n[^\n]*cmp\s+eax,0x4", fbsd_dis), \
                f"FreeBSD os.exec missing EINTR retry after syscall {sysno}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", nargs="?", help="Path to luma compiler executable")
    parser.add_argument("--target", help="Target for runtime checks (defaults to detected host target)")
    parser.add_argument("--runner", help="Optional emulator/runner (e.g. qemu-aarch64 or wine)")
    parser.add_argument("--runtime-only", action="store_true", help="Run only executable runtime checks")
    parser.add_argument("--compile-dir", type=Path, help="Cross-compile runtime binaries into this directory")
    parser.add_argument("--run-dir", type=Path, help="Execute pre-compiled runtime binaries from this directory")
    args = parser.parse_args()

    target = args.target or detect_host_target()
    cc = str(Path(args.compiler).resolve()) if args.compiler else None

    if args.compile_dir:
        assert cc and target, "--compile-dir requires compiler and --target"
        compile_runtime_binaries(cc, args.compile_dir, target)
        print(f"Compiled runtime regression binaries for {target} into {args.compile_dir}")
        return

    with tempfile.TemporaryDirectory(prefix="luma-freebsd-reg-") as td:
        tmp = Path(td)
        if args.run_dir:
            assert target, "--run-dir requires --target or a recognized host"
            run_runtime_suite(None, tmp, target, runner=args.runner, prebuilt_dir=args.run_dir)
            print(f"Prebuilt runtime regressions passed for {target}.")
            return

        assert cc, "compiler path is required unless --run-dir is used"
        if args.runtime_only:
            assert target, "could not detect host target; specify --target"
            run_runtime_suite(cc, tmp, target, runner=args.runner)
            if not args.runner and target == "x86_64":
                check_381_eintr_runtime(cc, tmp)
            print(f"Runtime regressions passed for {target}.")
            return

        # Full mode: native runtime checks on this host + portable cross-target static checks
        if target:
            run_runtime_suite(cc, tmp, target, runner=args.runner)
            if not args.runner and target == "x86_64":
                check_381_eintr_runtime(cc, tmp)
                if shutil.which("qemu-aarch64"):
                    run_runtime_suite(cc, tmp, "linux-arm64", runner="qemu-aarch64")

        check_142_656_static(cc, tmp)
        check_527_653_static(cc, tmp)
        check_599_static(tmp)
        check_715_static(cc, tmp)
        check_163_175_static(cc, tmp)
        check_381_static(cc, tmp)

    print("All FreeBSD & shared runtime regression checks (#142 #163 #175 #381 #527 #599 #653 #656 #715) passed.")


if __name__ == "__main__":
    main()
