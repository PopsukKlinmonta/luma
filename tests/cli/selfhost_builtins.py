"""Check bootstrap I/O diagnostics, byte counts and buffer boundaries."""

import argparse
import platform
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


CALLS = (
    "fs.readLine()",
    'net.tcpListen("127.0.0.1", 0)',
    "net.tcpAccept(3)",
    "net.recvBytes(3, buf)",
    "net.sendBytes(3, buf, 1)",
    'net.send(3, "ok")',
    "net.close(3)",
)


def program(body):
    return f'''import * as fs from "fs";
import * as net from "net";
function main() {{
    let buf: u8[8] = [0; 8];
    {body}
}}
'''


def test(compiler, runner, work):
    source = work / "calls.lm"
    version = subprocess.check_output([compiler, "--version"], timeout=10, text=True).strip()
    assert version.endswith(", native self-hosted)"), version
    host = version.split("(", 1)[1].split(",", 1)[0]
    binary = work / ("calls.exe" if host.startswith("windows-") else "calls")

    def compile_case(target, mode, error=None, line=None, release=False):
        binary.unlink(missing_ok=True)
        cmd = [compiler, mode, "--target", target]
        if release:
            cmd.append("--release")
        cmd.append(source)
        if mode == "build":
            cmd.extend(["-o", binary])
        result = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=10)
        log = result.stdout + result.stderr
        if error:
            code, message = error
            if (result.returncode != 1 or binary.exists() or log.count("error[") != 1
                    or f"error[{code}]" not in log or message not in log
                    or (line is not None and f"--> line {line}" not in log)):
                raise AssertionError((target, mode, error, line, release, result))
        elif result.returncode or (mode == "build" and not binary.is_file()):
            raise AssertionError((target, mode, release, result))

    # An unused helper consumes space in the same arena as the program.
    # Only file I/O should pull in openat, and only tcpListen needs socket.
    openat = struct.pack("<II", 0xD2800708, 0xD4000001)
    socket_call = struct.pack("<II", 0xD28018C8, 0xD4000001)
    for expr, opens, listens in (("42", False, False), ('fs.readBytes("input", buf)', True, False),
                                 ("fs.readLine()", False, False), (CALLS[1], False, True)):
        source.write_text(program(f"println({expr});"))
        compile_case("linux-arm64", "build")
        image = binary.read_bytes()
        assert (openat in image) == opens and (socket_call in image) == listens, expr

    for call in CALLS:
        source.write_text(program(f"println({call});"))
        for target in ("linux-x86_64", "windows-arm64", "linux-arm32", "riscv64"):
            if target == "linux-x86_64" and call.startswith("net."):
                compile_case(target, "check")
                compile_case(target, "build")
                continue
            if call == "fs.readLine()":
                compile_case(target, "check")
                compile_case(target, "build")
                if target == "linux-x86_64" and host.startswith("linux-") and (host == target or shutil.which("qemu-x86_64")):
                    prefix = [] if host == target else ["qemu-x86_64"]
                    assert subprocess.check_output([*prefix, binary], input=b"hello\n", timeout=5) == b"hello\n"
                continue
            for mode in ("check", "build"):
                compile_case(target, mode, ("E0501", call.split("(")[0]))

    source.write_text(program("println(net.unknown());"))
    compile_case("linux-x86_64", "check", ("E0302", "unknown module function"))
    for call in ('fs.readBytes("input", buf)', 'fs.writeBytes("out", buf, 2)', 'fs.writeExec("out", buf, 2)'):
        source.write_text(program(f"println({call});"))
        for mode in ("check", "build"):
            compile_case("mbr", mode, ("E0501", "file I/O"))
            for target in ("windows-arm64", "windows-x86", "windows-arm32", "windows-x86_64", "linux-x86_64"):
                compile_case(target, mode)

    for call in ("os.argc()", "os.argStr(1)"):
        source.write_text('import * as os from "os";\n' + program(f"println({call});"))
        compile_case("mbr", "check", ("E0501", "command-line arguments"))
        for target in ("windows-arm64", "windows-x86_64", "windows-x86", "windows-arm32", "linux-arm64"):
            compile_case(target, "check")
            compile_case(target, "build")

    # Extended runtime builtins (crypto, gzip, tls, net.resolve) only exist on
    # Linux/macOS 64-bit targets; legacy sync only exists on 64-bit x86/ARM64.
    prod_unsupported = (
        "linux-x86", "linux-arm32", "windows-x86", "windows-x86_64", "windows-arm64",
        "windows-arm32", "riscv64", "riscv32", "mbr",
    )
    prod_supported = ("x86_64", "linux-arm64", "macos-x86_64", "macos-arm64")
    for src, call_line, fragment in (
        ('''import * as crypto from "crypto";
function main() {
    let key = Vec<u8>.zeroed(32);
    let msg = Vec<u8>.zeroed(4);
    let sig = Vec<u8>.zeroed(64);
    key[0] = 2;
    sig[0] = 9;
    if (crypto.ed25519Verify(key, msg, sig)) { println("accepted"); } else { println("rejected"); }
}
''', 8, "crypto"),
        ('''import * as crypto from "crypto";
function main() {
    println(crypto.sha512("abc"));
}
''', 3, "crypto"),
        ('''import * as gzip from "gzip";
function main() {
    let data: u8[3] = [97, 98, 99];
    println(gzip.crc32(data));
}
''', 4, "gzip"),
        ('''import * as tls from "tls";
function main() {
    println(tls.connect("example.com", 443));
}
''', 3, "tls"),
        ('''import * as net from "net";
function main() {
    println(net.resolve("localhost"));
}
''', 3, "net.resolve"),
    ):
        source.write_text(src)
        for target in prod_unsupported:
            for mode in ("check", "build"):
                compile_case(target, mode, ("E0501", fragment), line=call_line)
            if target in ("linux-x86", "windows-x86_64", "windows-arm64"):
                compile_case(target, "build", ("E0501", fragment), line=call_line, release=True)
        for target in prod_supported:
            compile_case(target, "build")

    source.write_text('''import * as sync from "sync";
function main() {
    println(sync.mutexCreate());
}
''')
    for target in ("linux-x86", "linux-arm32", "windows-x86", "windows-arm32", "riscv64", "riscv32", "mbr"):
        for mode in ("check", "build"):
            compile_case(target, mode, ("E0501", "sync"), line=3)
        if target in ("linux-x86", "linux-arm32", "windows-x86"):
            compile_case(target, "build", ("E0501", "sync"), line=3, release=True)
    for target in (*prod_supported, "windows-x86_64", "windows-arm64"):
        compile_case(target, "build")

    for body, code, message in (
        ('fs.readBytes("input", missing);', "E0301", "undeclared"),
        ('let i = 1; fs.writeBytes("out", i, 1);', "E0401", "array or slice"),
        ('let v: i64[4] = [0; 4]; net.sendBytes(3, v, 1);', "E0401", "array or slice"),
        ('const v: u8[4] = [0; 4]; fs.readBytes("input", v);', "E0201", "mutable"),
        ('const v: u8[4] = [0; 4]; net.recvBytes(3, v);', "E0201", "mutable"),
        ('fs.writeExec("out", buf, "bad");', "E0401", "length"),
        ('fs.writeBytes "out", buf, 1);', "E0002", "expected '('"),
        ('fs.writeBytes("out", buf);', "E0401", "length"),
        ('fs.readBytes(1, buf);', "E0401", "path"),
        ('net.sendBytes("bad", buf, 1);', "E0401", "descriptor"),
    ):
        source.write_text(program(body))
        for mode in ("check", "build"):
            compile_case("linux-arm64", mode, (code, message))

    source.write_text('''import * as fs from "fs";
function read(b: readonly u8[]) { fs.readBytes("input", b); }
function main() {}
''')
    compile_case("linux-x86_64", "check", ("E0201", "mutable"))

    source.write_text('''import * as fs from "fs";
function write(buf: readonly u8[], n: i64) {
    println(fs.writeBytes("empty", buf, -1));
    println(fs.writeBytes("short", buf, 3));
    println(fs.writeExec("bounded", buf, n));
}
function main() {
    let buf: u8[8] = [0; 8];
    buf[0] = 65;
    buf[2] = 66;
    write(buf, 9);
    println(fs.readBytes("short", buf));
    println(fs.readBytes("missing", buf) < 0);
    println(fs.readBytes(".", buf) < 0);
}
''')
    if host.startswith("windows-"):
        systems = [("windows-x86_64", [])]
    elif host.startswith("macos-"):
        systems = [(host, [])]
        if host == "macos-arm64":
            systems.append(("macos-x86_64", []))
    else:
        x64 = [] if host == "linux-x86_64" else ["qemu-x86_64"]
        systems = [("linux-x86_64", x64), ("linux-arm64", runner), ("linux-arm32", ["qemu-arm"]),
                   ("linux-x86", ["qemu-i386"]), ("riscv32", ["qemu-riscv32"]), ("riscv64", ["qemu-riscv64"])]
    for target, prefix in systems:
        if prefix and not shutil.which(prefix[0]):
            continue
        compile_case(target, "build")
        result = subprocess.check_output([*prefix, binary], cwd=work, timeout=10)
        assert result.splitlines() == [b"0", b"3", b"8", b"3", b"true", b"true"], (target, result)
        for name, want in (("empty", b""), ("short", b"A\0B"), ("bounded", b"A\0B" + bytes(5))):
            assert (work / name).read_bytes() == want, (target, name)
            (work / name).unlink()

    if host == "linux-x86_64":
        # Reuse ordinary files only for same-size writes. Exercise both
        # replacement paths and make sure errors never look like byte counts.
        source.write_text(program('''buf[0] = 65;
    println(fs.writeBytes("replace", buf, 3));
    println(fs.writeBytes(".", buf, 3));'''))
        compile_case(host, "build")
        dest = work / "replace"
        for size in (0, 1, 3, 12):
            dest.write_bytes(b"x" * size)
            output = subprocess.check_output([binary], cwd=work, timeout=10)
            assert output.splitlines() == [b"3", b"-1"], output
            assert dest.read_bytes() == b"A\0\0"
        if shutil.which("strace"):
            # Check EINTR handling and a zero-progress write on a file with
            # an old suffix. The latter must fail and discard the old bytes.
            for inject, result, want in (("error=EINTR", b"3", b"A\0\0"), ("retval=0", b"-1", b"")):
                dest.write_bytes(b"old")
                trace = work / "replace.trace"
                output = subprocess.check_output(
                    ["strace", "-o", trace, "-e", "trace=write,openat,ftruncate", "-e",
                     f"inject=write:{inject}:when=1", binary], cwd=work, timeout=10)
                log = trace.read_text()
                assert "INJECTED" in log and "O_TRUNC" not in log, log
                assert output.splitlines() == [result, b"-1"], output
                assert dest.read_bytes() == want
                assert ("ftruncate(" in log) == (want == b""), log

    source.write_text('''import * as os from "os";
function main() {
    println(os.argc());
    println(os.argStr(1));
    const missing = os.argStr(2);
    println(missing.len());
}
''')
    for target, prefix in systems:
        if prefix and not shutil.which(prefix[0]):
            continue
        compile_case(target, "build")
        result = subprocess.check_output([*prefix, binary, "two words"], cwd=work, timeout=10)
        assert result.splitlines() == [b"2", b"two words", b"0"], (target, result)

    # Confirm supported 64-bit POSIX targets keep their expected crypto/gzip output.
    source.write_text('''import * as crypto from "crypto";
import * as gzip from "gzip";
function main() {
    let key = Vec<u8>.zeroed(32);
    let msg = Vec<u8>.zeroed(4);
    let sig = Vec<u8>.zeroed(64);
    key[0] = 2;
    sig[0] = 9;
    if (crypto.ed25519Verify(key, msg, sig)) { println("accepted"); } else { println("rejected"); }
    println(crypto.sha512("abc"));
    let data: u8[3] = [97, 98, 99];
    println(gzip.crc32(data));
}
''')
    sha512_abc = (
        b"ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
        b"2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
    )
    for target, prefix in systems:
        if target not in ("linux-x86_64", "linux-arm64", "macos-x86_64", "macos-arm64"):
            continue
        if prefix and not shutil.which(prefix[0]):
            continue
        compile_case(target, "build")
        result = subprocess.check_output([*prefix, binary], cwd=work, timeout=10)
        assert result.splitlines() == [b"rejected", sha512_abc, b"891568578"], (target, result)

    # 64-bit backends must not sign-extend or truncate the low 32 bits.
    values = [127, 128, -128, -129, 2**31 - 1, 2**31, 2**32 - 1, 2**32, 2**32 + 2048,
              -12345678912345678, 2**63 - 1, -(2**63)]
    source.write_text(program("\n".join(f"println({n:_});" for n in values) + """
    println(0x0000_0001_0000_0000);
    println((1 << 62) *% 4);
    println((1 << 62) +% (1 << 62));
    let n = 7;
    println(n & 9223372036854775807);
    println(fs.writeBytes("wide", buf, 4294967296));"""))
    for target, prefix in systems:
        if not target.endswith("64") or (prefix and not shutil.which(prefix[0])):
            continue
        compile_case(target, "build")
        result = subprocess.check_output([*prefix, binary], cwd=work, timeout=10)
        assert list(map(int, result.splitlines())) == [*values, 2**32, 0, -(2**63), 7, 8], (target, result)
        assert (work / "wide").read_bytes() == bytes(8)
        (work / "wide").unlink()
    source.write_text(program("println(4294967296);"))
    for target in ("linux-x86", "linux-arm32", "riscv32"):
        compile_case(target, "check", ("E0501", "integer"))
    for literal in ("18446744073709551616", "0x10000000000000000"):
        source.write_text(program(f"println({literal});"))
        compile_case("linux-x86_64", "check", ("E0001", "integer literal"))

    source.write_text(program("\n".join(f"println({call});" for call in CALLS)))
    for target in ("macos-arm64", "linux-arm64"):
        compile_case(target, "check")
        compile_case(target, "build")
        if target == "macos-arm64":
            # Darwin reports positive errno with carry set. Check the emitted
            # stdin read even on a Linux runner without access to XNU.
            data = binary.read_bytes()
            read = struct.pack("<III", 0xd2800022, 0xd2803190, 0xd4001001)
            offset = data.index(read) + len(read)
            assert struct.unpack_from("<I", data, offset)[0] == 0xda803400  # cneg x0, x0, cs

    if sys.platform == "win32" and host == "windows-x86_64":
        from file_results import check_open_file
        import msvcrt
        counter = work / "counter"
        counter.write_bytes(b"42")
        source.write_text(program('println(fs.readBytes("counter", buf));'))
        compile_case(host, "build")
        check_open_file(binary, counter, 0x10000, "2\n")        # DELETE
        check_open_file(binary, counter, 0x40000000, "-1\n")   # GENERIC_WRITE
        with counter.open("rb") as locked:
            msvcrt.locking(locked.fileno(), msvcrt.LK_NBLCK, 2)
            result = subprocess.check_output([binary], cwd=work, timeout=5)
            assert result.strip() == b"-1", result
    if host.startswith("windows-") or host == "macos-x86_64":
        return
    if runner and not shutil.which(runner[0]):
        print(f"SKIP Linux ARM64 execution: {runner[0]} unavailable")
        return
    native = "macos-arm64" if host == "macos-arm64" else "linux-arm64"
    if native == "linux-arm64" and shutil.which("strace"):
        # A successful write of zero bytes cannot advance a non-empty write.
        # Inject it once: a retry would incorrectly report three bytes written.
        source.write_text(program('println(fs.writeBytes("stalled", buf, 3));'))
        compile_case(native, "build")
        trace = work / "write.trace"
        output = subprocess.check_output(
            ["strace", "-o", trace, "-e", "trace=write", "-e",
             "inject=write:retval=0:when=1", *runner, binary], cwd=work, timeout=10)
        assert "INJECTED" in trace.read_text() and output == b"-1\n", (trace.read_text(), output)
        assert (work / "stalled").read_bytes() == b""

    # A write-only stdin returns an error. Do not count errno as bytes read.
    source.write_text(program('println(fs.readLine() ?? ""); println(net.close(-1));'))
    compile_case(native, "build")
    with (work / "write-only").open("wb") as sink:
        output = subprocess.check_output([*runner, binary], stdin=sink, timeout=5)
    assert output.splitlines() == [b"", b"-9"], output

    # readLine returns the text without the line terminator. Exercise real I/O without opening a port.
    peer, child = socket.socketpair()
    with peer, child:
        fd = child.fileno()
        source.write_text(program(f'''println(fs.readLine() ?? "");
    println(fs.readLine() ?? "");
    println(fs.readLine() ?? "");
    const n = net.recvBytes({fd}, buf);
    println(net.sendBytes({fd}, buf, -1));
    println(net.sendBytes({fd}, buf, n));
    println(net.send({fd}, "ok"));
    println(net.close({fd}));'''))
        compile_case(native, "build")
        peer.sendall(b"A\0B")
        peer.shutdown(socket.SHUT_WR)
        result = subprocess.run([*runner, binary], input=b"abc\nxy", capture_output=True,
                                pass_fds=(fd,), check=True, timeout=10)
        child.close()
        peer.settimeout(3)
        with peer.makefile("rb") as stream:
            reply = stream.read()
        if result.stdout != b"abc\nxy\n\n0\n3\n2\n0\n" or reply != b"A\0Bok":
            raise AssertionError((result, reply))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    emulate = sys.platform == "linux" and platform.machine() not in ("aarch64", "arm64")
    parser.add_argument("--qemu", default="qemu-aarch64" if emulate else None)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        test(args.compiler.resolve(), [args.qemu] if args.qemu else [], Path(tmp))
    print("selfhost builtin target diagnostics passed")
