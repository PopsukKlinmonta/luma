"""Check files, Result handling and text operations in Linux and Windows programs."""

import os
from pathlib import Path
import platform
import struct
import shutil
import subprocess
import sys
import tempfile
import time

LINUX = {
    "linux-x86": "qemu-i386",
    "linux-arm32": "qemu-arm",
    "riscv32": "qemu-riscv32",
    "riscv64": "qemu-riscv64",
}
WINDOWS = ("windows-x86", "windows-arm32")

SOURCE = r'''
import * as fs from "fs";
import * as os from "os";

struct Info { size: i64, marker: i64 }
enum Problem { Unknown, Write(i64, i64) }

function failed(): Result<i64, Problem> {
    return err(Problem.Write(17, 42));
}

function describe(path: str): Result<Info, i64> {
    const n = fs.fileSize(path)?;
    return ok(Info { size: n, marker: 19 });
}

function show(path: str) {
    switch (describe(path)) {
        case ok(info): { println(info.size); println(info.marker); }
        case err(e): { println(-e); }
    }
}

function mark(path: str): str { println(path); return path; }
function fail(): Result<i64, i64> { return err(47); }

function main() {
    if (os.pid() > 0 && os.pid() == os.pid()) { println(1); }
    if (fs.isFile("a b") && !fs.isDir("a b")) { println(2); }
    if (fs.isDir(".") && !fs.isFile(".")) { println(3); }
    if (!fs.exists("absent") && !fs.isDir("absent") && !fs.isFile("absent")) { println(4); }
    show("a b");
    show("absent");
    switch (fs.fileSize(mark("a b"))) {
        case err(e): { println(-e); }
        case ok(n): { println(n); }
    }
    try {
        fs.mkdir("stage")?;
        println(fs.writeFile("stage/out", "hello é\0ignored")?);
        show("stage/out");
        fs.rename(mark("stage/out"), mark("moved"))?;
        if (!fs.exists("stage/out") && fs.isFile("moved")) { println(5); }
        os.chdir("stage")?;
        println(fs.writeFile("empty", "")?);
        show("empty");
        fs.remove("empty")?;
        os.chdir("..")?;
        fs.rmdir("stage")?;
        switch (fs.rmdir("stage")) {
            case ok(_): { println(999); }
            case err(e): { if (e > 0) { println(6); } }
        }
        try {
            println(1 + fs.writeFile("absent/out", "x")?);
        } catch (e) { if (e > 0) { println(7); } }
        println(1 + fail()?);
    } catch (outer) { println(outer); }
    switch (fs.remove("missing")) {
        case ok(_): { println(999); }
        case err(e): { println(-e); }
    }
    switch (11) {
        case 9: { println(999); }
        case 11: { println(8); }
        default: { println(999); }
    }
    switch (23) {
        case 1: { println(999); }
        default: { println(9); }
    }
    try {
        // MANY
        println(2 + fail()?);
    } catch (last) { println(last); }
    try { println(failed()?); } catch (problem) {
        switch (problem) {
            case Problem.Unknown: { println(999); }
            case Problem.Write(a, b): { println(a); println(b); }
        }
    }
    // PLATFORM
}
'''
EXPECTED = """1
2
3
4
5
19
-2
a b
5
8
8
19
stage/out
moved
5
0
0
19
6
7
47
-2
8
9
47
17
42
"""

UNIX_CASES = '''
    if (fs.isFile("link") && fs.isDir("directory")) { println(10); }
    if (!fs.isFile("broken") && !fs.isDir("broken")) { println(11); }
    if (!fs.isFile("fifo") && !fs.isDir("fifo")) { println(12); }
    show("link");
    show("limit");
    show("big");
    show("huge");
    try { println(fs.writeFile("/dev/full", "payload")?); }
    catch (e) { println(-e); }
'''


def prepare(root, target):
    (root / "a b").write_bytes(b"hello")
    platform = ""
    expected = EXPECTED
    if target in LINUX:
        platform = UNIX_CASES
        (root / "link").symlink_to("a b")
        (root / "directory").symlink_to(".")
        (root / "broken").symlink_to("absent")
        os.mkfifo(root / "fifo")
        for name, length in [("limit", 2**31 - 1), ("big", 2**31), ("huge", 2**32 + 5)]:
            with (root / name).open("wb") as f:
                f.truncate(length)
        expected += "10\n11\n12\n5\n19\n2147483647\n19\n"
        expected += "2147483648\n19\n4294967301\n19\n"
        expected += "-28\n"
    # The error jump after 530 successful calls must still reach this catch.
    many = '        fs.fileSize("a b")?;\n' * 530
    return SOURCE.replace("// PLATFORM", platform).replace("// MANY", many), expected


def build(luma, root, target, release, source):
    src = root / "test.lm"
    src.write_text(source, encoding="utf-8")
    exe = root / ("test.exe" if target.startswith("windows-") else "test")
    args = [luma, "build", "--target", target]
    if release:
        args.append("--release")
    subprocess.run([*args, src, "-o", exe], check=True, timeout=15, stdout=subprocess.DEVNULL)
    return exe


def check_windows_clock(luma, root, wine=None):
    # Include the largest fixed import table too. Adding a longer symbol
    # must not spill past .idata into the next PE section.
    host = "windows-arm64" if platform.machine().lower() in ("arm64", "aarch64") else "windows-x86_64"
    for target in ("windows-x86_64", "windows-arm64"):
        work = root / ("clock-" + target)
        work.mkdir()
        for network in (False, True) if target == "windows-x86_64" else (False,):
            source = 'import * as os from "os";\n'
            if network:
                source += 'import * as net from "net";\n'
            source += 'function main() { println(os.nowMs());'
            if network:
                source += ' if (os.argc() > 8) { net.close(3); }'
            source += ' }\n'
            for release in (False, True):
                exe = build(luma, work, target, release, source)
                data = exe.read_bytes()
                section = data.index(b".idata\0")
                used, _, size, pos = struct.unpack_from("<4I", data, section + 8)
                assert used <= size
                imports = data[pos:pos + size]
                assert b"GetSystemTimeAsFileTime\0" in imports
                if network:
                    assert b"ws2_32.dll\0" in imports.lower()
                    assert b"WSAStartup\0" in imports
                if wine and target == "windows-x86_64":
                    cmd = [wine, exe]
                elif sys.platform == "win32" and target == host:
                    cmd = [exe]
                else:
                    continue
                before = time.time_ns() // 1000000
                stamp = int(subprocess.check_output(cmd, cwd=work, timeout=30))
                after = time.time_ns() // 1000000
                assert before - 1000 <= stamp <= after + 1000, (target, before, stamp, after)


def check_windows_sharing(luma, root):
    # Hold the access needed for a rename throughout the read, without relying
    # on a race between the reader and a publisher replacing the file.
    source = r"""
import * as fs from "fs";
function main() {
    let buf: u8[8] = [0; 8];
    const n = fs.readBytes("counter", buf);
    println(n);
    if (n == 2) { println(buf[0] as i64); println(buf[1] as i64); }
    // WIDE
}
"""
    wide = r"""
    try { println(fs.readFile("counter")?); } catch (e) { println(-e); }
    try { println(fs.fileSize("counter")?); } catch (e) { println(-e); }
"""
    work = root / "sharing"
    work.mkdir()
    counter = work / "counter"
    counter.write_bytes(b"42")
    for target in (*WINDOWS, "windows-x86_64", "windows-arm64"):
        full = target.endswith("64")
        for release in (False, True):
            exe = build(luma, work, target, release, source.replace("// WIDE", wide if full else ""))
            if sys.platform == "win32" and target in ("windows-x86", "windows-x86_64"):
                # A handle requesting DELETE permits reads. An in-place writer
                # still conflicts with the reader's sharing mode (error 32).
                check_open_file(exe, counter, 0x10000, "2\n52\n50\n" + ("42\n2\n" if full else ""))
                check_open_file(exe, counter, 0x40000000, "-1\n" + ("-32\n-32\n" if full else ""))


def check_open_file(exe, path, access, expected):
    import ctypes
    from ctypes import wintypes as win

    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    create = kernel.CreateFileW
    create.argtypes = [win.LPCWSTR, win.DWORD, win.DWORD, win.LPVOID, win.DWORD, win.DWORD, win.HANDLE]
    create.restype = win.HANDLE
    close = kernel.CloseHandle
    close.argtypes = [win.HANDLE]
    close.restype = win.BOOL
    handle = create(str(path), access, 7, None, 3, 0x80, None)
    if handle == win.HANDLE(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        actual = subprocess.check_output([exe], cwd=path.parent, timeout=10, text=True)
        assert actual == expected, (access, actual, expected)
    finally:
        close(handle)


def check_short_write(luma, work, target, runner):
    # Set a file limit in the child so the first write can only transfer half
    # of its input. The retry must surface EFBIG and leave the prefix intact.
    import resource
    import signal

    def limit_file():
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (1024, 1024))

    src = r"""import * as fs from "fs";
function main() {
    try { println(fs.writeFile("limited", "DATA")?); }
    catch (e) { println(-e); }
}
""".replace("DATA", "x" * 2048)
    exe = build(luma, work, target, True, src)
    output = subprocess.check_output([runner, exe], cwd=work, timeout=10, preexec_fn=limit_file)
    if output != b"-27\n" or (work / "limited").read_bytes() != b"x" * 1024:
        raise AssertionError((target, "file size limit", output))


def check_text(luma, work, target, release, runner, live):
    source = Path(__file__).with_name("portable_text.lm").read_text(encoding="utf-8")
    exe = build(luma, work, target, release, source)
    if not live:
        return
    cmd = [runner, exe] if runner else [exe]
    output = subprocess.check_output(cmd, cwd=work, timeout=15, encoding="utf-8")
    expected = ("true\n7\n0-21474836482147483647\n180000\nAAAA\néx\n1\n"
                "falsetrue\n18890\nabc-123\nretained\n9\n")
    if output != expected:
        raise AssertionError((target, release, "text", expected, output))
    for bounds in ("-1, 1", "0, 2", "1, 0"):
        source = 'function main() { const s = "a"; println(s.slice(' + bounds + ')); }'
        build(luma, work, target, release, source)
        result = subprocess.run(cmd, cwd=work, timeout=10, capture_output=True)
        if result.returncode != 101:
            raise AssertionError((target, release, bounds, result))


def check_riscv64_storage(luma, work, runner):
    # Keep the outer builder and vector live while allocating over 100 MiB
    # across iterations. The 16 MiB guest limit requires temporary cleanup.
    source = """
function main() {
    let sum = 0;
    let output = StringBuilder.new();
    let nums = Vec<i64>.new();
    for (const i of 0..200) {
        let x = StringBuilder.new();
        let v = Vec<i64>.new();
        let names = Set<str>.new();
        for (const j of 0..32768) {
            x.appendByte(65);
            v.push(j);
        }
        for (const j of 0..64) { names.add(j.toString()); }
        const big = x.toString();
        sum += big.len() + v[32767] + names.len();
        output.appendByte(66);
        nums.push(i);
        if (i == 100) { continue; }
        if (i == 199) { break; }
    }
    println(sum);
    println(output.len());
    const text = output.toString();
    println(text[199]);
    println(nums[100]);
}
"""
    exhaust = """
function main() {
    let s = "x";
    for (const i of 0..25) { s = s + s; }
    println(s.len());
}
"""
    slices = """
import * as fs from "fs";
function modify(data: u8[], used: i64[]) {
    assert(data.len() == 2);
    assert(used.len() == 512);
    data[1] = 77;
    used[1] = 19;
}
function check(data: readonly u8[]) {
    assert(data.len() == 2);
    assert(data[1] == 77);
}
function borrowed(data: Vec<u8>) { check(data); }
function main() {
    let data = Vec<u8>.new();
    let other = 42;
    let used: i64[512] = [0; 512];
    data.push(65);
    data.push(0);
    modify(data, used);
    check(data);
    borrowed(data);
    assert(used[1] == 19);
    assert(other == 42);
    assert(fs.writeBytes("vector", data, 2) == 2);
    data[1] = 0;
    assert(fs.readBytes("vector", data) == 2);
    check(data);
    println("PASS");
}
"""
    for program, expected in (
        (source, (0, b"13119800\n200\n66\n100\n", b"")),
        (exhaust, (101, b"", b"error: allocation failed\n")),
        (slices, (0, b"PASS\n", b"")),
    ):
        exe = build(luma, work, "riscv64", True, program)
        # QEMU inherits the host stack limit, which can exceed the entire
        # guest budget on CI. Reserve a fixed stack within that budget.
        result = subprocess.run([runner, "-s", "1M", "-R", "16M", exe], cwd=work,
                                capture_output=True, timeout=20)
        if (result.returncode, result.stdout, result.stderr) != expected:
            raise AssertionError(("riscv64 storage", result))


DELAY_SOURCE = """import * as os from "os";
function main() {
    os.sleepMs(-1);
    os.sleepMs(-5);
    os.sleepMs(0);
    os.sleepMs(40);
    println(7);
}
"""


def check_delay(luma, work, target, runner, live):
    exe = build(luma, work, target, True, DELAY_SOURCE)
    if live:
        run_delay(exe, target, runner)


def run_delay(exe, target, runner=None):
    cmd = [runner, exe] if runner else [exe]
    start = time.monotonic()
    output = subprocess.check_output(cmd, timeout=5, cwd=exe.parent)
    elapsed = time.monotonic() - start
    # Win32 Sleep can finish one scheduler tick before the requested delay.
    if output.strip() != b"7" or elapsed < 0.020:
        raise AssertionError((target, "sleepMs", elapsed, output))


def check_64bit_time_and_math(luma, work, target, runner, live):
    source = r"""import * as os from "os";

struct Counter { total: i64, mask: u64 }
enum Event { None, Tick(i64) }

function sum6(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64): i64 {
    if (a == 0) { println(b); }
    return a + b + c + d + e + f;
}

function checked_add(a: i64, b: i64): Result<i64, i64> {
    if (a < 0) { return err(-9000000000); }
    return ok(a + b);
}

function main() {
    const t0 = os.nowMs();
    os.sleepMs(25);
    const t1 = os.nowMs();
    println(t0);
    println(t0 > 1700000000000);
    println(t1 >= t0 + 10);
    println(t1 - t0 < 5000);

    // Deadlines and rollover past 2^32
    const edge: i64 = 4294967295;
    const deadline: i64 = edge + 100;
    println(deadline);
    println(deadline - edge);

    // 64-bit signed & unsigned arithmetic, division, shifts, wrapping
    const a: i64 = 5000000000;
    const b: i64 = -3000000000;
    println(a + b);
    println(a * 1000);
    println(a / 3);
    println(b / 3);
    println(a % 7);
    println(1 << 40);
    println((-100000000000) >> 35);
    const ua: u64 = 18000000000000000000;
    println(ua / 1000000000);
    println(ua % 1000000007);
    println(i64.MAX +% 1);
    println(u64.MAX +% 1);
    println(sum6(10000000000, 20000000000, 30000000000, 40000000000, 50000000000, 60000000000));

    // Narrow operands must be extended in either position and take two
    // parameter slots when the callee expects a 64-bit integer.
    let narrow: i32 = -500;
    let positive: u32 = 4000000000;
    const widened: i64 = narrow;
    println(widened);
    println(a + narrow);
    println(narrow + a);
    println(sum6(narrow, positive, narrow, 1, 2, 3));
    let source = [5000000000, -7000000000];
    const copy = source;
    source[0] = 0;
    println(copy[0]);
    println(copy[1]);
    let low: i64 = i64.MIN;
    let high: i64 = i64.MAX;
    let seven: u64 = 7;
    let three: u64 = 3;
    let top: u64 = u64.MAX;
    println(seven +| three);
    println(seven -| three);
    println(seven *| three);
    println(top +| three);
    println(three -| seven);
    println(top *| three);
    println(high +| 1);
    println(low -| 1);
    println(low *| -2);
    println(low *| 2);
    println(low *| 1);
    // 64-bit switch, for-range, struct, enum, Result, formatting
    switch (deadline - 99) {
        case 4294967296: { println("hit4g"); }
        default: { println("miss"); }
    }
    let acc: i64 = 0;
    for (const x of 5000000000..5000000004) { acc = acc + x; }
    println(acc);
    let c = Counter { total: -7000000000, mask: 15000000000000000000 };
    c.total += 1000000000;
    println(c.total);
    println(c.mask);
    const ev = Event.Tick(-888888888888);
    switch (ev) {
        case Event.Tick(v): { println(v); }
        default: { println(0); }
    }
    switch (checked_add(5000000000, 6000000000)) {
        case ok(v): { println(v); }
        case err(e): { println(e); }
    }
    switch (checked_add(-1, 1)) {
        case ok(v): { println(v); }
        case err(e): { println(e); }
    }
    let sb = StringBuilder.new();
    sb.appendInt(-9876543210123);
    sb.append(",");
    const um: u64 = u64.MAX;
    sb.append(um.toString());
    println(sb.toString());
}
"""
    expected = (
        "true\ntrue\ntrue\n"
        "4294967395\n100\n"
        "2000000000\n5000000000000\n1666666666\n-1000000000\n2\n"
        "1099511627776\n-3\n"
        "18000000000\n882\n"
        "-9223372036854775808\n0\n"
        "210000000000\n"
        "-500\n4999999500\n4999999500\n3999999006\n"
        "5000000000\n-7000000000\n"
        "10\n4\n21\n18446744073709551615\n0\n18446744073709551615\n"
        "9223372036854775807\n-9223372036854775808\n"
        "9223372036854775807\n-9223372036854775808\n-9223372036854775808\n"
        "hit4g\n"
        "20000000006\n"
        "-6000000000\n15000000000000000000\n"
        "-888888888888\n"
        "11000000000\n-9000000000\n"
        "-9876543210123,18446744073709551615\n"
    )
    for release in (False, True):
        exe = build(luma, work, target, release, source)
        if target in WINDOWS:
            assert b"GetSystemTimeAsFileTime\0" in exe.read_bytes(), (target, "missing GetSystemTimeAsFileTime")
        if live:
            cmd = [runner, exe] if runner else [exe]
            before = time.time_ns() // 1000000
            output = subprocess.check_output(cmd, cwd=work, timeout=15, encoding="utf-8")
            after = time.time_ns() // 1000000
            stamp, output = output.split("\n", 1)
            assert before - 1000 <= int(stamp) <= after + 1000, (target, before, stamp, after)
            if output != expected:
                raise AssertionError((target, release, "64bit", expected, output))
    if live:
        traps = [
            "function main() { let a: i64 = i64.MAX; println(a + 1); }",
            "function main() { let a: u64 = u64.MAX; println(a + 1); }",
            "function main() { let a: i64 = 5000000000; println(a * a); }",
            "function main() { let a: i64 = i64.MIN; let b: i64 = -1; println(a / b); }",
            "function main() { let a: i64 = 5000000000; let z: i64 = 0; println(a / z); }",
            "function main() { let a: i64 = 1; let s: i64 = 64; println(a << s); }",
        ]
        for trap_src in traps:
            exe = build(luma, work, target, False, trap_src)
            cmd = [runner, exe] if runner else [exe]
            result = subprocess.run(cmd, cwd=work, timeout=10, capture_output=True)
            if result.returncode != 101:
                raise AssertionError((target, "64bit trap", trap_src, result))


def check_narrow_saturation(luma, work, target, runner, live):
    # Exercise both signed endpoints, unsigned underflow and ordinary
    # arithmetic. Function arguments keep the operands dynamic in release.
    functions, calls, expected = [], [], []
    for bits in (8, 16, 32):
        for signed in (False, True):
            ty = ("i" if signed else "u") + str(bits)
            low = -(1 << (bits - 1)) if signed else 0
            high = (1 << (bits - int(signed))) - 1
            functions.append(f"function sat_{ty}(a: {ty}, b: {ty}) {{ "
                             "println(a +| b); println(a -| b); println(a *| b); }")
            values = [low, low + 1, 2, 10, high - 5, high]
            for a in values:
                for b in values:
                    calls.append(f"sat_{ty}({a}, {b});")
                    expected.extend(str(max(low, min(high, n))) for n in (a + b, a - b, a * b))
    source = "\n".join([*functions, "function main() {", *calls, "}"])
    for release in (False, True):
        exe = build(luma, work, target, release, source)
        if live:
            cmd = [runner, exe] if runner else [exe]
            output = subprocess.check_output(cmd, cwd=work, timeout=15, text=True).splitlines()
            assert len(output) == len(expected), (target, release, len(output))
            for i, (actual, want) in enumerate(zip(output, expected)):
                assert actual == want, (target, release, calls[i // 3], i % 3, actual, want)


def check_unsupported(luma, work, target):
    if target == "riscv64":
        return
    programs = {
        "copy": "function main() { let x = StringBuilder.new(); let y = x; println(y.len()); }",
        "reassign": """
function replace(mut x: StringBuilder) { let y = StringBuilder.new(); y.append("Z"); x = y; }
function main() { let x = StringBuilder.new(); replace(x); println(x.toString()); }
""",
        "return": """
function make(): StringBuilder { let x = StringBuilder.new(); x.append("a"); return x; }
function main() { println(make().toString()); }
""",
    }
    for name, program in programs.items():
        source = work / f"{name}.lm"
        source.write_text(program, encoding="utf-8")
        result = subprocess.run([luma, "build", "--target", target, source, "-o", work / "unsupported"],
                                capture_output=True, timeout=10)
        if result.returncode != 1 or b"E0501" not in result.stderr + result.stdout:
            raise AssertionError((target, name, result))


def exercise(luma, root):
    check_windows_clock(luma, root)
    check_windows_sharing(luma, root)
    windows = sys.platform == "win32"
    targets = ["windows-x86"] if windows else [*LINUX, *WINDOWS]
    for target in targets:
        runner = LINUX.get(target)
        live = windows or (runner and shutil.which(runner))
        for release in (False, True):
            work = root / f"{target}-{release}"
            work.mkdir()
            check_text(luma, work, target, release, runner, live)
            source, expected = prepare(work, target)
            exe = build(luma, work, target, release, source)
            if not live:
                continue
            cmd = [runner, exe] if runner else [exe]
            output = subprocess.check_output(cmd, cwd=work, timeout=15, encoding="utf-8")
            if output != expected:
                raise AssertionError((target, release, expected, output))
            if (work / "moved").read_bytes() != "hello é".encode() or (work / "stage").exists():
                raise AssertionError((target, release, "unexpected contents after rename"))
        if live and runner:
            check_short_write(luma, work, target, runner)
            if target == "riscv64":
                check_riscv64_storage(luma, work, runner)
        check_delay(luma, work, target, runner, live)
        check_64bit_time_and_math(luma, work, target, runner, live)
        check_narrow_saturation(luma, work, target, runner, live)
        check_unsupported(luma, work, target)
        print(f"{target} debug and release: {'passed' if live else 'built only'}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(sys.argv[1]).resolve(), Path(directory))
