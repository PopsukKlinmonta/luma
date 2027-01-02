"""Run the standalone scripts through the full host compiler."""
from pathlib import Path
import socket
import subprocess
import sys
import time

SCRIPTS = Path(__file__).resolve().parents[2] / "examples/scripts"
SERVER = "http_server.lm"
LUMA = Path(sys.argv[1]).resolve()


def request(flags, chunks, status, body, length):
    # Reserve a loopback port and release it immediately before the bind.
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        address = probe.getsockname()
    cmd = [LUMA, SERVER, *flags, str(address[1]), "--once"]
    with subprocess.Popen(cmd, cwd=SCRIPTS, stdout=subprocess.PIPE) as proc:
        try:
            deadline = time.monotonic() + 10
            while True:
                try:
                    client = socket.create_connection(address, timeout=3)
                    break
                except ConnectionRefusedError:
                    if proc.poll() is not None or time.monotonic() >= deadline:
                        raise
                    time.sleep(0.02)
            with client:
                for chunk in chunks:
                    client.sendall(chunk)
                    if len(chunks) > 1:
                        time.sleep(0.02)
                data = b"".join(iter(lambda: client.recv(4096), b""))
            output, _ = proc.communicate(timeout=5)
            assert proc.returncode == 0, (proc.returncode, output)
        finally:
            if proc.poll() is None:
                proc.kill()
    headers, received = data.split(b"\r\n\r\n", 1)
    assert headers.startswith(b"HTTP/1.1 " + status + b" "), data
    assert b"Content-Length: " + str(length).encode() in headers.split(b"\r\n"), data
    assert received == body, data


for args in (["0"], ["65536"], ["bad"], ["8080", "unexpected"],
             ["8080", "--timeout-ms", "0"], ["8080", "--timeout-ms", "2147483648"],
             ["8080", "--stop-file"], ["8080", "--once", "--once"]):
    result = subprocess.run([LUMA, SERVER, *args], cwd=SCRIPTS, capture_output=True, timeout=10)
    assert result.returncode == 2, result
for options in ([], ["--single-core"], ["--release"], ["--release", "--single-core"]):
    request(options, [b"GET /hea", b"lth HTTP/1.1\r\nHost: localhost\r\n\r", b"\n"],
            b"200", b'{"ok":true}\n', 12)
    log = b'127.0.0.1 - - [01/Jan/2026:00:00:00 +0000] "GET /?secret HTTP/1.1" '
    sample = (log + b"204 0\r\n" + log + b'403 1 "-" "test"\n' + log + b"500 7\n"
              + b"broken\n" + log + b"4x1 2\n" + log + b"301 0")
    output = subprocess.check_output([LUMA, "access_log.lm", *options], cwd=SCRIPTS,
                                     input=sample, timeout=10)
    assert output.splitlines() == [b"1xx 0", b"2xx 1", b"3xx 1", b"4xx 1", b"5xx 1",
                                  b"unparsed 2"], output
request([], [b"HEAD / HTTP/1.0\r\n\r\n"], b"200", b"", 12)
request([], [b"GET /missing HTTP/1.0\r\n\r\n"], b"404", b"{}\n", 3)
request([], [b"PUT / HTTP/1.0\r\n\r\n"], b"405", b"{}\n", 3)
request([], [b"PUT / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 65536\r\n\r\n" + b"a" * 65536],
        b"405", b"{}\n", 3)
request([], [b"invalid\r\n\r\n"], b"400", b"{}\n", 3)
request([], [b"x" * 8192], b"431", b"{}\n", 3)
request([], [b"GET / HTTP/1.1\r\nHost: localhost\r\nX-Pad: " + b"x" * 20480 + b"\r\n\r\n"],
        b"431", b"{}\n", 3)
request([], [b"GET /health HTTP/1.1\r\nHost: a\0b\r\n\r\n"], b"400", b"{}\n", 3)
