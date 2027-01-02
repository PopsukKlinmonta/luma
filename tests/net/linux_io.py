"""Check Linux x86-64 stream I/O and bounded TCP receive polling."""

from pathlib import Path
import errno
import os
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile


def build(cc, root, *flags):
    exe = root / "receiver"
    subprocess.run([cc, "build", "--release", "--single-core", root / "receiver.lm",
                    *flags, "-o", exe], check=True, stdout=subprocess.DEVNULL, timeout=15)
    return exe


def check_write_offsets(cc, root):
    if not shutil.which("qemu-aarch64"):
        return
    src = root / "write_bounds.lm"
    out = root / "write_bounds"
    for order in ("LE", "BE"):
        src.write_text('import * as net from "net";\n'
                       'function main() { let buf: u8[8] = [0; 8]; '
                       f'net.writeU16{order}(buf, -1, 1); }}\n')
        for flags in ([], ["--release"]):
            subprocess.run([cc, "build", "--target", "linux-arm64", *flags, src, "-o", out],
                           check=True, stdout=subprocess.DEVNULL, timeout=15)
            run = subprocess.run(["qemu-aarch64", out], cwd=root, capture_output=True,
                                 text=True, timeout=5)
            assert run.returncode == 101 and "index -1, length 8" in run.stderr, (order, flags, run)


def check_equal_ranges(cc, root):
    (root / "receiver.lm").write_text('''import * as net from "net";
function main() {
    let data: u8[263] = [0; 263];
    assert(net.eqBytes(data, 0, 263, 0));
    assert(!net.eqBytes(data, -1, 0, 1));
    assert(!net.eqBytes(data, 0, -1, 1));
    assert(!net.eqBytes(data, 0, 0, -1));
    assert(!net.eqBytes(data, 248, 0, 16));
    assert(!net.eqBytes(data, 0, 248, 16));
    data[0] = 1;
    for (const n of 1..130) {
        const end = 263 - n;
        assert(net.eqBytes(data, 1, 2, n));
        // Ignore differences immediately before and after the ranges.
        data[n + 1] = 2;
        assert(net.eqBytes(data, 1, end, n));
        data[n + 1] = 0;
        for (const i of 0..n) {
            data[end + i] = 255;
            assert(!net.eqBytes(data, 1, end, n));
            data[1 + i] = 255;
            assert(net.eqBytes(data, 1, end, n));
            data[1 + i] = 0;
            data[end + i] = 0;
        }
    }
}
''')
    subprocess.run([build(cc, root)], check=True, timeout=5)


def check_receives(cc, root, attempts):
    with socket.socket() as listener, socket.socket(type=socket.SOCK_DGRAM) as udp:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        udp.bind(("127.0.0.1", 0))
        with socket.create_connection(listener.getsockname(), timeout=5) as client:
            peer, _ = listener.accept()
            with peer:
                fd = peer.fileno()
                src = root / "receiver.lm"
                src.write_text(f'''import * as net from "net";
function length(fd: i64, limit: i64): i64 {{
    const part = net.recv(fd, limit);
    const n = part.len();
    return n;
}}
function main() {{
    const fd = {fd};
    const kept = net.recv(fd, 2);
    net.recv(fd, 1);
    assert(length(fd, 4) == 1);
    assert(length(fd, 65536) == 1);
    assert(strEq(kept, "ab"));
    assert(strEq(net.udpRecv({udp.fileno()}, 8), "ok"));
    println("waiting");
    assert(strEq(net.recv(fd, 16), "z"));
    assert(length(fd, 4) == 0);
    assert(net.recv(-1, 8).len() == 0);
    println("done");
}}
''')
                exe = build(cc, root, "--tcp-spin", str(attempts))
                client.sendall(b"ab!c\0def")
                udp.sendto(b"ok", udp.getsockname())
                with subprocess.Popen([exe], stdout=subprocess.PIPE,
                                      pass_fds=(fd, udp.fileno())) as proc:
                    try:
                        if not select.select([proc.stdout], [], [], 5)[0] or proc.stdout.readline() != b"waiting\n":
                            raise AssertionError("queued data or embedded NUL handling failed")
                        # With no data queued the bounded probes must give way to a blocking read.
                        if select.select([proc.stdout], [], [], 0.05)[0]:
                            raise AssertionError("empty receive returned before the client sent data")
                        client.sendall(b"z")
                        client.shutdown(socket.SHUT_WR)
                        out, _ = proc.communicate(timeout=5)
                        if proc.returncode or out != b"done\n":
                            raise AssertionError((attempts, proc.returncode, out))
                    finally:
                        if proc.poll() is None:
                            proc.kill()


def check_lengths(cc, root):
    # Preserve message boundaries so every short read has a known length.
    tx, rx = socket.socketpair(type=socket.SOCK_SEQPACKET)
    with tx, rx:
        fd = rx.fileno()
        sizes = [*range(1, 130), 255, 256, 257, 4094, 4095, 4096, 4097]
        packets = []
        for size in sizes:
            packets.append(b'x' * size)
            for offset in {0, size // 2, size - 1}:
                packets.append(b'x' * offset + b'\0' + b'x' * (size - offset - 1))
        # Exercise every NUL position in two full blocks of high-bit bytes.
        # A later NUL in an earlier SIMD lane must not hide the first one.
        for offset in range(128):
            packet = bytearray(b'\xff' * 129)
            packet[offset] = packet[(offset // 16 + 1) * 16] = 0
            packets.append(packet)
        for limit in (1, 15, 16, 17, 63, 64, 65, 128, 129, 4095, 4096, 4097):
            (root / "receiver.lm").write_text(f'''import * as net from "net";
function length(fd: i64, limit: i64): i64 {{
    const part = net.recv(fd, limit);
    const n = part.len();
    return n;
}}
function main() {{
    let i = 0;
    while (i < {len(packets)}) {{
        println(length({fd}, {limit}));
        i += 1;
    }}
}}
''')
            exe = build(cc, root)
            tx.settimeout(5)
            with subprocess.Popen([exe], stdout=subprocess.PIPE, pass_fds=(fd,)) as proc:
                try:
                    for data in packets:
                        tx.sendall(data)
                    out, _ = proc.communicate(timeout=5)
                    assert proc.returncode == 0
                    assert list(map(int, out.splitlines())) == [
                        len(data[:limit].split(b'\0')[0]) for data in packets
                    ], limit
                finally:
                    if proc.poll() is None:
                        proc.kill()


def check_direct_lengths(cc, root):
    # No string escapes. Check argument order, stack restoration inside an
    # expression, short reads, and the ring fallback for large/invalid limits.
    tx, rx = socket.socketpair(type=socket.SOCK_SEQPACKET)
    with tx, rx:
        fd = rx.fileno()
        (root / "receiver.lm").write_text(f'''import * as net from "net";
function descriptor(): i64 {{ println("fd"); return {fd}; }}
function size(): i64 {{ println("size"); return 17; }}
function main() {{
    assert(5 + net.recv(descriptor(), size()).len() == 21);
    assert(net.recv({fd}, 4).len() == 1);
    assert(net.recv({fd}, 63).len() == 62);
    assert(net.recv({fd}, 64).len() == 31);
    assert(net.recv({fd}, 129).len() == 127);
    const data = net.recv({fd}, 4096);
    const n = data.len();
    assert(n == 4096);
    assert(net.recv({fd}, 4096).len() == 2);
    assert(net.recv({fd}, 4097).len() == 4097);
    // Nonpositive limits return empty without consuming the next packet (#735).
    assert(net.recv({fd}, 0).len() == 0);
    assert(net.recv({fd}, -1).len() == 0);
    assert(net.recv({fd}, 2) == "ab");
    assert(net.recv({fd}, 2) == "cd");
    const saved = net.recv({fd}, 4);
    const count = saved.len();
    assert(net.recv({fd}, 32).len() == 0);
    assert(count == 4 && saved == "live");
    println("ok");
}}
''')
        for flags in ([], ["--tcp-spin", "3"], ["--tcp-spin", "auto"]):
            exe = build(cc, root, *flags)
            for packet in (b"x" * 16 + b"\0", b"Q", b"x" * 62 + b"\0",
                           b"x" * 31 + b"\0\0" + b"x" * 31, b"x" * 127 + b"\0z",
                           b"x" * 4096, b"ab\0c",
                           b"z" * 4097, b"ab", b"cd", b"live", b"\0z"):
                tx.sendall(packet)
            out = subprocess.check_output([exe], pass_fds=(fd,), timeout=5)
            assert out == b"fd\nsize\nok\n", out


def check_budget(cc, root):
    # Nonblocking descriptors force every retry and make the final read
    # return immediately. The UDP descriptor must skip all probes.
    with socket.socket() as listener, socket.socket(type=socket.SOCK_DGRAM) as udp:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        udp.bind(("127.0.0.1", 0))
        with socket.create_connection(listener.getsockname(), timeout=5):
            peer, _ = listener.accept()
            with peer:
                peer.setblocking(False)
                udp.setblocking(False)
                fd, datagram = peer.fileno(), udp.fileno()
                (root / "receiver.lm").write_text(f'''import * as net from "net";
function main() {{
    net.recv({fd}, 4);
    assert(net.recv({fd}, 8).len() == 0);
    assert(net.udpRecv({datagram}, 8).len() == 0);
}}
''')
                log = root / "syscalls"
                for budget in (0, 3, 128):
                    exe = build(cc, root, "--tcp-spin", str(budget))
                    subprocess.run(["strace", "-qq", "-e", "trace=read,recvfrom", "-o", log, exe],
                                   pass_fds=(fd, datagram), check=True, timeout=10)
                    calls = log.read_text()
                    assert calls.count(f"recvfrom({fd},") == 2 * budget
                    assert calls.count("MSG_DONTWAIT") == 2 * budget
                    assert calls.count(f"read({fd},") == 2
                    assert calls.count(f"read({datagram},") == 1


                # After a long gap auto must try once, then fall back to
                # read. Keep these calls far outside the burst window.
                (root / "receiver.lm").write_text(f'''import * as net from "net";
import * as os from "os";
function main() {{
    for (const i of 0..4) {{
        os.sleepMs(3);
        assert(net.recv({fd}, 8).len() == 0);
        assert(net.udpRecv({datagram}, 8).len() == 0);
    }}
}}
''')
                exe = build(cc, root, "--tcp-spin", "auto")
                subprocess.run(["strace", "-qq", "-e", "trace=read,recvfrom", "-o", log, exe],
                               pass_fds=(fd, datagram), check=True, timeout=10)
                calls = log.read_text()
                assert calls.count("MSG_DONTWAIT") == calls.count(f"recvfrom({fd},") == 4
                assert calls.count(f"read({fd},") == calls.count(f"read({datagram},") == 4


def check_backoff(cc, root):
    # Replay the actual monotonic clock values. The tracer and scheduler
    # can change the intervals between reads, so a fixed count is flaky.
    tx, rx = socket.socketpair()
    with tx, rx:
        rx.setblocking(False)
        fd = rx.fileno()
        (root / "receiver.lm").write_text(f'''import * as net from "net";
function main() {{
    for (const i of 0..256) {{
        assert(net.recv({fd}, 16).len() == 0);
    }}
}}
''')
        exe = build(cc, root, "--tcp-spin", "auto")
        log = root / "backoff"
        subprocess.run(["strace", "-qq", "-e", "trace=read,recvfrom,clock_gettime",
                        "-o", log, exe], pass_fds=(fd,), check=True, timeout=10)
        last = None
        exhausted = False
        reads = probes = 0
        now = None
        for line in log.read_text().splitlines():
            if line.startswith(f"recvfrom({fd},"):
                probes += 1
            elif line.startswith("clock_gettime(CLOCK_MONOTONIC,"):
                stamp = re.search(r"tv_sec=(\d+), tv_nsec=(\d+)", line)
                assert stamp and now is None and probes == 1, line
                now = (int(stamp[1]) * 1_000_000_000 + int(stamp[2])) & ~1
            elif line.startswith(f"read({fd},"):
                assert now is not None
                elapsed = now - last if last is not None else 64000
                burst = not exhausted and elapsed < 64000
                assert probes == (48 if burst else 1), (elapsed, exhausted, probes)
                if not exhausted or elapsed >= 256000:
                    last, exhausted = now, burst
                reads += 1
                probes = 0
                now = None
        assert reads == 256 and probes == 0, (reads, probes)


def check_auto(cc, root):
    # Exercise all receive paths in a burst and after the sender pauses.
    # A pipe also checks the ENOTSOCK fallback and its original byte limit.
    rx, tx = socket.socketpair()
    pipe, writer = os.pipe()
    with rx, tx, os.fdopen(pipe, "rb"), os.fdopen(writer, "wb", buffering=0) as out:
        fd = rx.fileno()
        (root / "receiver.lm").write_text(f'''import * as net from "net";
function length(fd: i64, limit: i64): i64 {{
    const part = net.recv(fd, limit);
    const n = part.len();
    return n;
}}
function main() {{
    assert(net.recv({pipe}, 2) == "ab");
    assert(net.recv({pipe}, 2) == "cd");
    assert(net.recv(-1, 4) == "");
    for (const i of 0..256) {{
        net.recv({fd}, 1);
        assert(length({fd}, 1) == 1);
        assert(net.recv({fd}, 1) == "z");
        assert(net.send({fd}, "y") == 1);
    }}
    assert(length({fd}, 256) == 0);
}}
''')
        exe = build(cc, root, "--tcp-spin", "auto")
        out.write(b"abcd")
        tx.settimeout(4)
        with subprocess.Popen([exe], pass_fds=(fd, pipe)) as proc:
            try:
                rx.close()
                for i in range(256):
                    if i == 128:
                        assert not select.select([tx], [], [], 0.02)[0]
                    tx.sendall(b"xyz")
                    assert tx.recv(1) == b"y"
                tx.shutdown(socket.SHUT_WR)
                assert proc.wait(timeout=5) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()


def check_coalescing(cc, root, trace):
    # The first two clients close immediately. The next two must see
    # the header before they can supply the body or the next request.
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(5)
        port = listener.getsockname()[1]
        (root / "receiver.lm").write_text(f'''import * as net from "net";
function main() {{
    const a = net.tcpConnect("127.0.0.1", {port});
    const body = "body";
    net.send(a, "header");
    net.send(a, body);
    net.close(a);
    const b = net.tcpConnect("127.0.0.1", {port});
    net.send(b, "header");
    net.send(b, "body");
    net.close(b);
    const c = net.tcpConnect("127.0.0.1", {port});
    net.send(c, "header");
    net.send(c, net.recv(c, 1));
    net.close(c);
    const d = net.tcpConnect("127.0.0.1", {port});
    net.send(d, "header");
    net.send(d, body);
    assert(net.recv(d, 1) == "x");
    net.close(d);
    const e = net.tcpConnect("127.0.0.1", {port});
    const f = net.tcpConnect("127.0.0.1", {port});
    net.send(e, "header");
    net.send(f, "body");
    net.close(f);
    net.close(e);
}}
''')
        exe = build(cc, root)
        log = root / "sends"
        cmd = ["strace", "-qq", "-e", "trace=sendto", "-o", log, exe] if trace else [exe]
        with subprocess.Popen(cmd) as proc:
            try:
                for i, expected in enumerate([b"headerbody", b"headerbody", b"x", b"headerbody",
                                              b"header", b"body"]):
                    peer, _ = listener.accept()
                    with peer, peer.makefile("rb") as stream:
                        peer.settimeout(5)
                        if i == 2:
                            assert stream.read(6) == b"header"
                            peer.sendall(b"x")
                        assert stream.read(len(expected)) == expected
                        if i == 3:
                            peer.sendall(b"x")
                        assert stream.read() == b""
                assert proc.wait(timeout=5) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
        if trace:
            calls = [line for line in log.read_text().splitlines() if line.startswith("sendto(")]
            assert ["MSG_MORE" in line for line in calls] == [
                True, True, True, True, False, True, False, False, False, True
            ], calls


def check_branch_close(cc, root, trace):
    # Only the last sends in the two response arms reach the shared close.
    # A loop and a nested conditional each need a reply before they can exit.
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(5)
        port = listener.getsockname()[1]
        (root / "receiver.lm").write_text(f'''import * as net from "net";
function main() {{
    for (const i of 0..2) {{
        const fd = net.tcpConnect("127.0.0.1", {port});
        if (net.recv(fd, 1) == "a") {{
            net.send(fd, "header");
            net.send(fd, "body");
        }} else {{
            net.send(fd, "other");
        }}
        net.close(fd);
    }}
    const fd = net.tcpConnect("127.0.0.1", {port});
    if (fd >= 0) {{
        while (net.recv(fd, 1) == "y") {{
            net.send(fd, "loop");
        }}
        if (net.recv(fd, 1) == "y") {{
            net.send(fd, "nested");
        }}
        assert(net.recv(fd, 1) == "x");
        net.send(fd, "end");
    }}
    net.close(fd);
    const a = net.tcpConnect("127.0.0.1", {port});
    const b = net.tcpConnect("127.0.0.1", {port});
    if (b >= 0) {{ net.send(a, "different"); }}
    net.close(b);
    assert(net.recv(a, 1) == "x");
    net.close(a);
}}
''')
        exe = build(cc, root)
        log = root / "branches"
        cmd = ["strace", "-qq", "-e", "trace=sendto", "-o", log, exe] if trace else [exe]
        with subprocess.Popen(cmd) as proc:
            try:
                for request, reply in [(b"a", b"headerbody"), (b"b", b"other")]:
                    peer, _ = listener.accept()
                    with peer:
                        peer.settimeout(5)
                        peer.sendall(request)
                        with peer.makefile("rb") as stream:
                            assert stream.read() == reply
                peer, _ = listener.accept()
                with peer, peer.makefile("rb") as stream:
                    peer.settimeout(5)
                    peer.sendall(b"y")
                    assert stream.read(4) == b"loop"
                    peer.sendall(b"ny")
                    assert stream.read(6) == b"nested"
                    peer.sendall(b"x")
                    assert stream.read() == b"end"
                left, _ = listener.accept()
                with left, left.makefile("rb") as stream:
                    left.settimeout(5)
                    right, _ = listener.accept()
                    with right:
                        right.settimeout(5)
                        assert right.recv(1) == b""
                    assert stream.read(9) == b"different"
                    left.sendall(b"x")
                    assert stream.read() == b""
                assert proc.wait(timeout=5) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
        if trace:
            calls = [line for line in log.read_text().splitlines() if line.startswith("sendto(")]
            assert ["MSG_MORE" in line for line in calls] == [
                True, True, True, False, False, True, False
            ], calls


def check_send(cc, root):
    # Constrain the kernel buffer so a nonblocking send makes some progress
    # and then hits EAGAIN. Check both the returned count and the actual bytes
    # for both runtime strings (os.argStr) and string literals.
    payload = b"abcdefghijk0123456789" * 3000 + b"end"
    payload_text = payload.decode("ascii")
    for source in ("arg", "literal"):
        for mode in ("partial", "complete", "closed"):
            tx, rx = socket.socketpair()
            with tx, rx:
                fd = tx.fileno()
                if source == "arg":
                    (root / "receiver.lm").write_text(f'''import * as net from "net";
import * as os from "os";
function main() {{
    const message = os.argStr(1);
    println(net.send({fd}, message));
}}
''')
                    cmd = [build(cc, root), payload]
                else:
                    (root / "receiver.lm").write_text(f'''import * as net from "net";
function main() {{
    println(net.send({fd}, "{payload_text}"));
}}
''')
                    cmd = [build(cc, root)]
                if mode == "partial":
                    tx.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4096)
                    tx.setblocking(False)
                elif mode == "closed":
                    rx.close()
                if mode == "complete":
                    rx.settimeout(5)
                    with subprocess.Popen(cmd, pass_fds=(fd,), stdout=subprocess.PIPE) as proc:
                        tx.close()
                        try:
                            with rx.makefile("rb") as stream:
                                assert stream.read() == payload
                            out, _ = proc.communicate(timeout=5)
                            assert proc.returncode == 0 and int(out) == len(payload)
                        finally:
                            if proc.poll() is None:
                                proc.kill()
                    continue
                sent = int(subprocess.check_output(cmd, pass_fds=(fd,), timeout=5))
                if mode == "closed":
                    assert sent == -errno.EPIPE
                    continue
                assert 0 < sent < len(payload)
                tx.shutdown(socket.SHUT_WR)
                rx.settimeout(5)
                with rx.makefile("rb") as stream:
                    assert stream.read() == payload[:sent]


def main():
    args = sys.argv[1:]
    require_tools = "--require-tools" in args
    positional = [a for a in args if a != "--require-tools"]
    cc = Path(positional[0]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "receiver.lm"
        source.write_text('import * as net from "net";\nfunction main() { println(net.recv(-1, 1)); }\n')
        plain = build(cc, root).read_bytes()
        assert build(cc, root, "--tcp-spin", "0").read_bytes() == plain
        assert build(cc, root, "--tcp-spin", "64").read_bytes() != plain
        for value in ("", "-1", "+1", "129", "32x", "4294967297", "a", "AUTO", "auto1"):
            p = subprocess.run([cc, "check", source, "--tcp-spin", value],
                               capture_output=True, timeout=10)
            assert p.returncode == 2 and b"--tcp-spin" in p.stderr, (value, p)
        p = subprocess.run([cc, "check", source, "--tcp-spin"], capture_output=True, timeout=10)
        assert p.returncode == 2 and b"needs a value" in p.stderr, p
        for flags in (["--target", "windows-x86_64"], ["--target", "linux-arm64"],
                      ["--target", "macos-x86_64"], ["--lib"], ["-lm"], ["--obj"]):
            for command in ("check", "build"):
                p = subprocess.run([cc, command, source, "--tcp-spin", "1", *flags],
                                   cwd=root, capture_output=True, timeout=10)
                assert p.returncode == 1 and b"--tcp-spin" in p.stderr, (flags, p)
        for attempts in (0, 1, 64, 128, "auto"):
            check_receives(cc, root, attempts)
        check_equal_ranges(cc, root)
        check_write_offsets(cc, root)
        check_lengths(cc, root)
        check_direct_lengths(cc, root)
        check_auto(cc, root)
        check_send(cc, root)
        trace = bool(shutil.which("strace")) and subprocess.run(
            ["strace", "-qq", "-e", "none", "true"], capture_output=True, timeout=5).returncode == 0
        if not trace:
            if require_tools:
                raise AssertionError("linux_io.py: strace missing or blocked (--require-tools)")
            print("SKIP linux_io check_budget, check_backoff and MSG_MORE comparisons "
                  "(check_coalescing, check_branch_close): strace missing or blocked")
        check_coalescing(cc, root, trace)
        check_branch_close(cc, root, trace)
        if trace:
            check_budget(cc, root)
            check_backoff(cc, root)


if __name__ == "__main__":
    main()
