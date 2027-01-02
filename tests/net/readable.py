"""Socket readiness, slow HTTP headers, disconnects and graceful shutdown."""

import argparse
from pathlib import Path
import select
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "examples/scripts/http_server.lm"


def connect(proc, address):
    deadline = time.monotonic() + 10
    while True:
        try:
            return socket.create_connection(address, timeout=4)
        except ConnectionRefusedError:
            if proc.poll() is not None or time.monotonic() >= deadline:
                raise
            time.sleep(0.02)


def serve(command, cwd):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        address = probe.getsockname()
    stop = cwd / "stop"
    cmd = [*command, str(address[1]), "--timeout-ms", "750", "--stop-file", stop.name]
    with subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE) as proc:
        try:
            with connect(proc, address) as slow:
                start = time.monotonic()
                fragments = [
                    b"GET / HTTP/1.1\r\n",
                    b"Host: localhost\r\n",
                    b"X-A: 1\r\n",
                    b"X-B: 2\r\n",
                    b"X-C: 3\r\n",
                ]
                reply = b""
                sent = 0
                for frag in fragments:
                    try:
                        slow.sendall(frag)
                    except OSError:
                        break
                    sent += 1
                    ready, _, _ = select.select([slow], [], [], 0.45)
                    if ready:
                        reply = slow.recv(1024)
                        break
                if not reply:
                    reply = slow.recv(1024)
                assert reply.startswith(b"HTTP/1.1 408 "), reply
                assert time.monotonic() - start >= 0.65
                assert sent < len(fragments), (
                    f"header deadline reset per fragment: sent all {sent} fragments before 408"
                )
            # An incomplete request followed by EOF must release the server.
            with connect(proc, address) as early:
                early.sendall(b"GET /")
            with connect(proc, address) as good:
                good.sendall(b"GET /health HTTP/1.1\r\nHost: localhost\r\n\r")
                time.sleep(0.05)
                stop.touch()
                good.sendall(b"\n")
                reply = b"".join(iter(lambda: good.recv(1024), b""))
                assert reply.startswith(b"HTTP/1.1 200 ") and reply.endswith(b'{"ok":true}\n'), reply
            proc.communicate(timeout=4)
            assert proc.returncode == 0, proc.returncode
        finally:
            if proc.poll() is None:
                proc.kill()
            stop.unlink(missing_ok=True)


def check_bytes(build, runner, cwd):
    for mode in ([], ["--release"]):
        exe = cwd / ("bytes" + str(len(mode)) + ".exe")
        subprocess.run([*build, *mode, ROOT / "tests/net/recv_bytes.lm", "-o", exe],
                       check=True, stdout=subprocess.DEVNULL, timeout=15)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(10)
            cmd = [*runner, exe, str(listener.getsockname()[1])]
            with subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE) as proc:
                try:
                    peer, _ = listener.accept()
                    with peer:
                        peer.settimeout(10)
                        peer.sendall(b"Z")
                        assert peer.recv(1) == b"Y"
                        peer.sendall(b"a\0\xffde")
                        peer.shutdown(socket.SHUT_WR)
                        out, _ = proc.communicate(timeout=10)
                    assert proc.returncode == 0 and out.strip() == b"ok", out
                finally:
                    if proc.poll() is None:
                        proc.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma", type=Path)
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    luma = args.luma.resolve()
    build = [luma, "build"]
    if args.target:
        build.extend(["--target", args.target])
    with tempfile.TemporaryDirectory() as tmp:
        cwd = Path(tmp)
        exe = cwd / "server.exe"
        runner = [args.runner] if args.runner else []
        cmd = [*runner, exe]
        check_bytes(build, runner, cwd)
        source = cwd / "wait.lm"
        for path in (ROOT / "tests/run/socket_wait.lm", SERVER):
            subprocess.run([*build, "--release", path, "-o", exe], check=True, stdout=subprocess.DEVNULL, timeout=12)
            if path != SERVER:
                assert subprocess.check_output(cmd, cwd=cwd, timeout=10).strip() == b"ok"
            else:
                serve(cmd, cwd)
        invalid = ROOT / "tests/diagnostics/socket_wait_fail.lm"
        result = subprocess.run([luma, "check", invalid], timeout=10, capture_output=True)
        assert result.returncode == 1 and b"E0401" in result.stderr, result
        for declaration, code in [
            ("const b: u8[4] = [0; 4];", b"E0201"),
            ("const b = Vec<u8>.new();", b"E0201"),
            ("let b: i64[4] = [0; 4];", b"E0401"),
        ]:
            source.write_text('import * as net from "net";\n' + declaration + ' net.recvBytes(0, b);\n')
            result = subprocess.run([luma, "check", source], timeout=10, capture_output=True)
            assert result.returncode == 1 and code in result.stderr, result
        source.write_text('import * as net from "net";\n'
                          'function read(b: readonly u8[]) { net.recvBytes(0, b); }\n')
        result = subprocess.run([luma, "check", source], timeout=10, capture_output=True)
        assert result.returncode == 1 and b"E0401" in result.stderr, result
        for call in ("net.waitReadable(0, 10)", "let b: u8[4] = [0; 4]; net.recvBytes(0, b)"):
            source.write_text(f'import * as net from "net";\n{call};\n')
            result = subprocess.run([luma, "check", "--target", "windows-arm64", source],
                                    timeout=10, capture_output=True)
            assert result.returncode == 1 and b"E0501" in result.stderr, result


if __name__ == "__main__":
    main()
