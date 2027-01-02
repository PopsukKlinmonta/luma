"""Regression checks for FreeBSD target, host, and shared x86-64/ARM64 runtime fixes."""
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CC = str(Path(sys.argv[1]).resolve())


def build(source, output, target="x86_64", release=False):
    cmd = [CC, "build", "--target", target]
    if release:
        cmd.append("--release")
    cmd += [str(source), "-o", str(output)]
    return subprocess.run(cmd, capture_output=True, text=True, timeout=30)


def check_142_656(tmp):
    """#142 (MSG_DONTWAIT on FreeBSD udpRecvBatch) & #656 (udpSendBatch readonly lens)."""
    src = tmp / "udp_batch.lm"
    src.write_text("""import * as net from "net";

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
""")
    # FreeBSD x86_64: verify MSG_DONTWAIT (r10d=0x80) before SYS_recvfrom(29)
    # and no store into [r15 + rcx*8] on SYS_sendto(133) path.
    x64 = tmp / "udp_fbsd_x64"
    res = build(src, x64, target="freebsd-x86_64")
    assert res.returncode == 0, res.stderr
    dis = subprocess.check_output(
        ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", str(x64)],
        text=True,
    )
    assert re.search(r"mov\s+r10d,0x80\n(?:[^\n]*\n){0,6}[^\n]*mov\s+eax,0x1d\n[^\n]*syscall", dis), \
        "freebsd-x86_64 udpRecvBatch missing MSG_DONTWAIT (0x80) before SYS_recvfrom (0x1d)"
    sendto_m = re.search(r"mov\s+eax,0x85\n[^\n]*syscall\n((?:[^\n]*\n){1,12})", dis)
    assert sendto_m, "freebsd-x86_64 udpSendBatch SYS_sendto (0x85) not found"
    assert "[r15+rcx*8]" not in sendto_m.group(1), \
        f"freebsd-x86_64 udpSendBatch writes back into lens array:\n{sendto_m.group(0)}"

    # FreeBSD ARM64: verify mov x3, #0x80 (0xD2801003) and cbnz x26 skipping str x0, [x22, x25, lsl #3]
    a64 = tmp / "udp_fbsd_a64"
    res = build(src, a64, target="freebsd-arm64")
    assert res.returncode == 0, res.stderr
    raw = a64.read_bytes()
    words = [struct.unpack_from("<I", raw, i)[0] for i in range(0, len(raw) - 3, 4)]
    # 0xD2801003 = mov x3, #0x80; 0xD28003A8 = mov x8, #29 (FreeBSD recvfrom)
    found_dontwait = any(
        words[i] == 0xD2801003 and 0xD28003A8 in words[i:i + 8]
        for i in range(len(words))
    )
    assert found_dontwait, "freebsd-arm64 udpRecvBatch missing mov x3, #0x80 before recvfrom"
    # 0xB500005A = cbnz x26, .+8 right before 0xF8397AC0 = str x0, [x22, x25, lsl #3]
    found_skip_store = any(
        words[i] == 0xB500005A and words[i + 1] == 0xF8397AC0
        for i in range(len(words) - 1)
    )
    assert found_skip_store, "freebsd-arm64 udpSendBatch missing cbnz x26 guard before str to lens"


def check_527_653(tmp):
    """#527 (kqueue epollWait dedup) & #653 (unified ARM64 kqueue + commented encodings)."""
    inc = (ROOT / "compiler/backend/arm64/modules/rt_net_epoll_simd.inc").read_text()
    assert ".Lne_a64_kqueue:" in inc, "ARM64 kqueue helper must be unified as .Lne_a64_kqueue"
    assert ".Lne_a64_macos:" not in inc and ".Lne_a64_fbsd:" not in inc, \
        "Separate macOS/FreeBSD ARM64 kqueue copies should be removed"

    # Check zero uncommented constant machine words in .Lne_a64_kqueue, copyBytes, findHeaderEnd
    in_checked = False
    uncommented = []
    for lineno, line in enumerate(inc.splitlines(), 1):
        if any(tok in line for tok in (
            ".Lne_a64_kqueue:", "a64_emit_net_copy_bytes:", "a64_emit_net_find_hdr:"
        )):
            in_checked = True
        elif re.match(r"^(a64_emit_|\.L[a-z0-9_]+_end:|\.Lnub_a64_)", line):
            if not line.startswith(".Lne_a64_kqueue:"):
                in_checked = False
        if in_checked:
            code, _, comment = line.partition("#")
            if re.search(r"mov\s+edi,\s*0x[0-9A-Fa-f]{7,8}\b", code) and not comment.strip():
                uncommented.append((lineno, line.strip()))
    assert not uncommented, f"Uncommented ARM64 machine words: {uncommented[:5]}"

    # Compile epoll test for freebsd-x86_64, freebsd-arm64, macos-arm64
    src = tmp / "epoll_check.lm"
    src.write_text("""import * as net from "net";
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
""")
    for tgt in ("freebsd-x86_64", "freebsd-arm64", "macos-arm64"):
        out = tmp / f"ep_{tgt}"
        res = build(src, out, target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)


def check_599(tmp):
    """#599: FreeBSD host main.o has zero raw syscall instructions and calls sys_sleep_ns."""
    fdir = tmp / "fbsd_host_check"
    (fdir / "build/gen").mkdir(parents=True)
    os.symlink(ROOT / "compiler", fdir / "compiler")
    ver = (ROOT / "build/gen/version.inc").read_text()
    ver = re.sub(r"(\.equ\s+HOST_FREEBSD,\s*)\d+", r"\g<1>1", ver)
    (fdir / "build/gen/version.inc").write_text(ver)

    main_o = fdir / "main.o"
    sys_o = fdir / "sys_freebsd.o"
    subprocess.run(
        ["as", "-64", "-I", ".", "-o", str(main_o), "compiler/entry/main.s"],
        cwd=fdir, check=True,
    )
    subprocess.run(
        ["as", "-64", "-I", ".", "-o", str(sys_o), "compiler/common/sys_freebsd.s"],
        cwd=fdir, check=True,
    )
    main_dis = subprocess.check_output(["objdump", "-d", "-r", "-M", "intel", str(main_o)], text=True)
    assert "\tsyscall" not in main_dis, "FreeBSD host main.o must not contain raw syscall instructions"
    assert "sys_sleep_ns" in main_dis, "FreeBSD host main.o must call sys_sleep_ns for build retry"

    sys_dis = subprocess.check_output(["objdump", "-d", "-M", "intel", str(sys_o)], text=True)
    assert "<sys_sleep_ns>:" in sys_dis, "sys_freebsd.o missing sys_sleep_ns"
    # Verify FreeBSD SYS_nanosleep (240 = 0xf0) appears inside sys_sleep_ns
    m = re.search(r"<sys_sleep_ns>:(.*?)(?:\n\n|\Z)", sys_dis, re.S)
    assert m and "0xf0" in m.group(1) and "syscall" in m.group(1), \
        f"sys_sleep_ns does not invoke FreeBSD nanosleep (0xf0):\n{m.group(0) if m else ''}"


def check_715(tmp):
    """#715: file streams and os.fork target sets, error messages, and --target obj."""
    stream_src = tmp / "stream_715.lm"
    stream_src.write_text("""import * as fs from "fs";
function main() {
    const p = "/tmp/luma_715_obj_test.bin";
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
""")
    # Supported file stream targets must build; unsupported targets must list them
    for tgt in ("x86_64", "obj", "freebsd-x86_64"):
        ext = ".o" if tgt == "obj" else ""
        res = build(stream_src, tmp / f"stream_{tgt}{ext}", target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)

    # Link & run --target obj if cc is present
    if shutil.which("cc"):
        exe = tmp / "stream_obj_bin"
        subprocess.run(["cc", "-no-pie", str(tmp / "stream_obj.o"), "-o", str(exe)], check=True)
        out = subprocess.check_output([str(exe)], text=True).strip()
        assert out == "133", f"Expected 133 from --target obj stream binary, got {out!r}"

    # Unsupported target diagnostics must name x86_64, obj, and freebsd-x86_64
    for bad_tgt in ("linux-arm64", "macos-x86_64", "freebsd-arm64", "windows-x86_64", "uefi"):
        bad = build(stream_src, tmp / f"stream_{bad_tgt}", target=bad_tgt)
        assert bad.returncode != 0, f"expected stream failure on {bad_tgt}"
        assert "freebsd-x86_64" in bad.stderr and "obj" in bad.stderr, (bad_tgt, bad.stderr)

    # os.fork supported targets & diagnostic
    fork_src = tmp / "fork_715.lm"
    fork_src.write_text("""import * as os from "os";
function main() {
    const pid = os.fork();
    if (pid == 0) { os.exit(0); }
    println(pid);
}
""")
    for tgt in ("x86_64", "obj", "linux-arm64", "macos-x86_64", "macos-arm64",
                "freebsd-x86_64", "freebsd-arm64"):
        res = build(fork_src, tmp / f"fork_{tgt}", target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)
    bad_fork = build(fork_src, tmp / "fork_win.exe", target="windows-x86_64")
    assert bad_fork.returncode != 0
    for expected in ("freebsd-x86_64", "freebsd-arm64", "obj"):
        assert expected in bad_fork.stderr, (expected, bad_fork.stderr)


def check_163(tmp):
    """#163: 4 KiB buffered fs.readLine across Linux/macOS/FreeBSD/Windows x86_64 & ARM64."""
    src = tmp / "rl_163.lm"
    src.write_text("""import * as fs from "fs";
function main() {
    let n: i64 = 0;
    while (true) {
        const line = fs.readLine();
        if (line == null) { break; }
        const s: str = line;
        println(s.len());
        n = n + 1;
    }
    println(n);
}
""")
    targets = (
        "x86_64", "linux-arm64", "macos-x86_64", "macos-arm64",
        "freebsd-x86_64", "freebsd-arm64", "windows-x86_64", "windows-arm64",
    )
    for tgt in targets:
        res = build(src, tmp / f"rl_{tgt}", target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)

    # Run edge lengths (0, 255, 256, 4095, 4096, 4097, 8192 + LF/CRLF + trailing no-LF)
    payload = (
        b"\n"
        + b"a" * 255 + b"\r\n"
        + b"b" * 256 + b"\n"
        + b"c" * 4095 + b"\r\n"
        + b"d" * 4096 + b"\n"
        + b"e" * 4097 + b"\r\n"
        + b"f" * 8192 + b"\n"
        + b"tail"
    )
    expected = "0\n255\n256\n4095\n4096\n4097\n8192\n4\n8\n"
    r = subprocess.run([str(tmp / "rl_x86_64")], input=payload, capture_output=True, check=True)
    assert r.stdout.decode() == expected, r.stdout.decode()
    if shutil.which("qemu-aarch64"):
        r2 = subprocess.run(
            ["qemu-aarch64", str(tmp / "rl_linux-arm64")],
            input=payload, capture_output=True, check=True,
        )
        assert r2.stdout.decode() == expected, r2.stdout.decode()

    # Disassembly check: macos/freebsd/windows x86_64 read 0x1000 (4096) bytes per syscall/ReadFile
    for tgt in ("macos-x86_64", "freebsd-x86_64", "windows-x86_64"):
        dis = subprocess.check_output(
            ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", str(tmp / f"rl_{tgt}")],
            text=True,
        )
        assert "0x1000" in dis, f"{tgt} fs.readLine missing 4096-byte (0x1000) buffered read"


def check_175(tmp):
    """#175: short-lived Vec reuse cache + Vec.zeroed zeroing across non-Linux targets."""
    src = tmp / "vec_175.lm"
    src.write_text("""function dirty(): i64 {
    let v: Vec<i64> = Vec.new();
    let i: i64 = 0;
    while (i < 64) { v.push(0x11223344556677); i = i + 1; }
    return v.len();
}
function checkZero(): i64 {
    let z = Vec<i64>.zeroed(64);
    let bad: i64 = 0;
    let i: i64 = 0;
    while (i < 64) {
        if (z[i] != 0) { bad = bad + 1; }
        i = i + 1;
    }
    return bad;
}
function main() {
    assert(dirty() == 64);
    const bad = checkZero();
    assert(bad == 0);
    println(bad);
}
""")
    for tgt in ("x86_64", "linux-arm64", "macos-x86_64", "macos-arm64",
                "freebsd-x86_64", "freebsd-arm64", "windows-x86_64", "windows-arm64"):
        res = build(src, tmp / f"vec_{tgt}", target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)

    out = subprocess.check_output([str(tmp / "vec_x86_64")], text=True).strip()
    assert out == "0", out
    if shutil.which("qemu-aarch64"):
        out2 = subprocess.check_output(["qemu-aarch64", str(tmp / "vec_linux-arm64")], text=True).strip()
        assert out2 == "0", out2

    # Verify x86_64 macOS/FreeBSD/Windows binaries emit the spinlock cache (lock bts dword ptr [r8], 0)
    # in both vec_grow and vec_free.
    for tgt in ("macos-x86_64", "freebsd-x86_64", "windows-x86_64"):
        raw = (tmp / f"vec_{tgt}").read_bytes()
        assert raw.count(b"\xf0\x41\x0f\xba\x28\x00") >= 2, \
            f"{tgt} Vec helpers missing reuse cache spinlock in grow/free"


def check_381(tmp):
    """#381: unified x86_64 stat/listDir/exec macros + EINTR retry on Linux/macOS/FreeBSD."""
    fs_os = (ROOT / "compiler/backend/x86_64/modules/rt_fs_os.inc").read_text()
    fbsd = (ROOT / "compiler/backend/x86_64/modules/rt_freebsd.inc").read_text()
    for macro in (".macro X64_FS_STAT", ".macro X64_FS_LIST_DIR", ".macro X64_OS_EXEC"):
        assert macro in fs_os, f"Missing unified macro {macro}"
    for old_lbl in (".Lfbsd_fs_stat_start:", ".Lfbsd_fs_ld_start:", ".Lfbsd_os_exec_start:"):
        assert old_lbl not in fbsd, f"Duplicate FreeBSD helper {old_lbl} still in rt_freebsd.inc"

    src = tmp / "fs_exec_381.lm"
    src.write_text("""import * as fs from "fs";
import * as os from "os";
function main() {
    assert(fs.isDir("/tmp"));
    const entries = fs.listDir("/tmp");
    assert(entries.len() >= 0);
    assert(os.exec("true") == 0);
    assert(os.exec("exit 9") == 9);
    switch (os.execOutput("printf ok381")) {
        case ok(s): { assert(s == "ok381"); println(s); }
        case err(e): { assert(false); }
    }
}
""")
    for tgt in ("x86_64", "macos-x86_64", "freebsd-x86_64"):
        res = build(src, tmp / f"fe_{tgt}", target=tgt)
        assert res.returncode == 0, (tgt, res.stderr)

    out = subprocess.check_output([str(tmp / "fe_x86_64")], text=True).strip()
    assert out == "ok381", out

    # Verify Linux x86_64 exec retries EINTR (-4 = 0xfffffffffffffffc) on both read and wait4
    lin_dis = subprocess.check_output(
        ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", str(tmp / "fe_x86_64")],
        text=True,
    )
    eintr_lin = re.findall(r"syscall\n[^\n]*cmp\s+rax,0xfffffffffffffffc", lin_dis)
    assert len(eintr_lin) >= 2, f"Linux os.exec missing EINTR retry on read/wait4: {eintr_lin}"

    # Verify macOS x86_64 exec retries EINTR (4) on both read (0x2000003) and wait4 (0x2000007)
    mac_dis = subprocess.check_output(
        ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", str(tmp / "fe_macos-x86_64")],
        text=True,
    )
    for sysno in ("0x2000003", "0x2000007"):
        assert re.search(rf"mov\s+eax,{sysno}\n[^\n]*syscall\n[^\n]*jae[^\n]*\n[^\n]*cmp\s+eax,0x4", mac_dis), \
            f"macOS os.exec missing EINTR retry after syscall {sysno}"


def main():
    with tempfile.TemporaryDirectory(prefix="luma-freebsd-reg-") as td:
        tmp = Path(td)
        check_142_656(tmp)
        check_527_653(tmp)
        check_599(tmp)
        check_715(tmp)
        check_163(tmp)
        check_175(tmp)
        check_381(tmp)
    print("All FreeBSD regression checks (#142 #163 #175 #381 #527 #599 #653 #656 #715) passed.")


if __name__ == "__main__":
    main()
