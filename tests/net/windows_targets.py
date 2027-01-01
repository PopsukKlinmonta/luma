"""Cross-check Windows runtime diagnostics and code without executing the PEs."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


# Keep every call in its own executable. A supported call must not mask a
# missing WinSock import on another path.
WIN_SOCK = (
    "net.tcpListen(0)", 'net.tcpListen("127.0.0.1", 0)', "net.tcpListenReuse(0)",
    "net.tcpAccept(1)", 'net.tcpConnect("127.0.0.1", 80)', 'net.send(1, "hi")',
    "net.sendBytes(1, buf, 4)", "net.recv(1, 4)", "net.recvBytes(1, buf)",
    "net.close(1)", "net.udpBind(0)", 'net.udpBind("127.0.0.1", 0)',
    'net.udpSendTo(1, "127.0.0.1", 80, "hi")', "net.udpRecv(1, 8)",
    "net.waitReadable(1, 50)",
)
UNSUPPORTED = (
    "os.kill(os.pid(), 0)", "net.shutdown(1, 1)", "net.setNonBlocking(1)",
    "net.epollCreate()", "net.epollAdd(1, 2, 1)", "net.epollMod(1, 2, 1)",
    "net.epollDel(1, 2)", "net.epollWait(1, lens, 10)",
    "net.udpRecvFrom(1, buf, peer)", "net.udpSendToBytes(1, buf, 4, peer)",
    "net.udpRecvBatch(1, buf, peer, lens, 16)", "net.udpSendBatch(1, buf, peer, lens, 1, 16)",
    'net.resolve("example.test")', 'net.resolve6("example.test")',
    'net.tcpListen6("::1", 0)', 'net.tcpConnect6("::1", 80)', 'net.udpBind6("::1", 0)',
    'net.udpSendTo6(1, buf, 4, "::1", 80)', 'net.udpRecvFrom6(1, buf)',
)
CONTROLS = ("os.pid()", "net.readU32BE(buf, 0)", "net.copyBytes(buf, 0, peer, 4)")


def inspect_pe(data, target, call):
    pe, = struct.unpack_from("<I", data, 60)
    assert data[pe:pe + 4] == b"PE\0\0"
    machine, sections = struct.unpack_from("<HH", data, pe + 4)
    assert machine == (0xAA64 if target == "windows-arm64" else 0x8664)
    optional, = struct.unpack_from("<H", data, pe + 20)
    table = pe + 24 + optional
    for entry in range(table, table + 40 * sections, 40):
        if data[entry:entry + 8].rstrip(b"\0") == b".text":
            length, rva, size, offset = struct.unpack_from("<IIII", data, entry + 8)
            code = data[offset:offset + min(length, size)]
            assert code
            if machine == 0xAA64:
                entry_rva, = struct.unpack_from("<I", data, pe + 24 + 16)
                # Match svc with any immediate, at instruction boundaries.
                for pos in range(0, len(code) - 3, 4):
                    word, = struct.unpack_from("<I", code, pos)
                    # A missing helper used to become BL to process entry.
                    if word >> 26 == 0b100101:
                        delta = ((word & 0x03ffffff) ^ 0x02000000) - 0x02000000
                        assert rva + pos + 4 * delta != entry_rva, (target, call, pos)
                    assert word & 0xffe0001f != 0xd4000001, (target, call, pos)
            else:
                # These small, fixed examples have no 0f05 immediate operands.
                assert b"\x0f\x05" not in code, (target, call)
                if call in WIN_SOCK:
                    assert b"ws2_32.dll" in data.lower(), call
            return
    raise AssertionError("no .text section")


# Build each example separately so another call cannot pull in a missing helper.
ARM_RUNTIME = (
    ('', 'const s = "abcabc"; println(s.contains("ca"));'),
    ('', 'const s = "abcabc"; println(s.indexOf("ca") ?? -1);'),
    ('', 'const s = "abcabc"; println(s.lastIndexOf("a") ?? -1);'),
    ('', 'println("abc".repeat(3));'),
    ('', 'println("abc".padStart(5, "x"));'),
    ('', 'println("abc".padEnd(5, "x"));'),
    ('', 'println("abc".startsWith("ab"));'),
    ('', 'let v = Vec<i64>.new(); v.push(2); v.push(1); v.sort(); println(v[0]);'),
    ('', 'let v = Vec<i64>.new(); v.push(2); v.push(1); v.reverse(); println(v[0]);'),
    ('sync', 'const a = sync.atomicNew(3); println(sync.atomicLoad(a)); sync.atomicFree(a);'),
    ('math', 'println(math.cos(0.5));'),
    ('math', 'println(math.pow(2.0, 3.0));'),
    ('math', 'println(math.sqrt(4.0));'),
    ('math', 'println(math.floor(1.1));'),
    ('json', 'println(json.validate("[]"));'),
    ('regex', 'println(regex.test("a", "abc"));'),
    ('os', 'println(os.nowMs());'),
    ('fs', 'const entries = fs.listDir("."); println(entries.len());'),
)
ARM_UNAVAILABLE = (
    ('os', 'println(os.cpuCount());'),
    ('crypto', 'println(crypto.sha256("abc"));'),
    ('encoding', 'println(encoding.hexEncode("abc"));'),
    ('time', 'println(time.nowNs());'),
    ('rand', 'println(rand.u64());'),
    ('path', 'println(path.basename("a/b"));'),
    ('gzip', 'let src: u8[3] = [1, 2, 3]; println(gzip.crc32(src));'),
)


def check_call(compiler, src, out, call, target, deny):
    for cmd in (["check"], ["build", "-o", out], ["build", "--release", "-o", out]):
        out.write_bytes(b"previous")
        result = subprocess.run([compiler, *cmd, "--target", target, src],
                                capture_output=True, timeout=10)
        if deny:
            assert result.returncode == 1 and b"E0501" in result.stderr, (call, target, result)
            assert out.read_bytes() == b"previous", (call, target)
        else:
            assert result.returncode == 0, (call, target, result)
            if cmd[0] == "build":
                inspect_pe(out.read_bytes(), target, call)


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "call.lm", Path(tmp) / "out.exe"
        for call in UNSUPPORTED + WIN_SOCK + CONTROLS:
            src.write_text(f'''import * as os from "os";
import * as net from "net";
function main() {{
    let buf: u8[32] = [0; 32];
    let peer: u8[32] = [0; 32];
    let lens: i64[2] = [0, 0];
    println({call});
}}
''')
            # Check the signature independently of platform availability.
            subprocess.run([compiler, "check", "--target", "x86_64", src],
                           stdout=subprocess.DEVNULL, check=True, timeout=10)
            for target in ("windows-arm64", "windows-x86_64"):
                deny = call in UNSUPPORTED or (target == "windows-arm64" and call in WIN_SOCK)
                check_call(compiler, src, out, call, target, deny)
        for module, body in ARM_RUNTIME + ARM_UNAVAILABLE:
            use = f'import * as {module} from "{module}";\n' if module else ''
            src.write_text(use + f'function main() {{ {body} }}\n')
            subprocess.run([compiler, "check", "--target", "x86_64", src],
                           stdout=subprocess.DEVNULL, check=True, timeout=10)
            check_call(compiler, src, out, body, "windows-arm64",
                       (module, body) in ARM_UNAVAILABLE)


if __name__ == "__main__":
    main()
