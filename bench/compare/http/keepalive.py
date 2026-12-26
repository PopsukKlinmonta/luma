"""Compare checked single-worker builds on fixed HTTP/1.1 keep-alive exchanges."""

import argparse
import contextlib
import json
import os
from pathlib import Path
import random
import socket
import statistics
import subprocess
import tempfile
import time

SUFFIX = ".exe" if os.name == "nt" else ""
ROOT = Path(__file__).resolve().parents[3]
REQUEST = b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"


@contextlib.contextmanager
def server(exe, port, cpu):
    proc = subprocess.Popen([exe])
    try:
        if cpu is not None:
            os.sched_setaffinity(proc.pid, {cpu})
        deadline = time.monotonic() + 5
        while True:
            try:
                conn = socket.create_connection(("127.0.0.1", port), timeout=5)
                break
            except OSError:
                if proc.poll() is not None or time.monotonic() >= deadline:
                    raise
                time.sleep(0.01)
        with conn:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            yield conn
        if proc.wait(timeout=5):
            raise RuntimeError(f"{exe} failed")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def exchange(conn, expected, count):
    start = time.perf_counter()
    for _ in range(count):
        conn.sendall(REQUEST)
        data = conn.recv(len(expected))
        while len(data) < len(expected):
            part = conn.recv(len(expected) - len(data))
            if not part:
                raise RuntimeError("truncated response")
            data += part
        if data != expected:
            raise RuntimeError("wrong response")
    return count / (time.perf_counter() - start)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--cpu", type=int, help="pin each server to this CPU on Linux")
    parser.add_argument("-n", type=int, default=40)
    parser.add_argument("--requests", type=int, default=1000)
    args = parser.parse_args()
    if args.cpu is not None and not hasattr(os, "sched_setaffinity"):
        parser.error("CPU pinning requires sched_setaffinity")
    if min(args.n, args.requests) < 1:
        parser.error("rounds and requests must be positive")
    compilers = {"current": args.luma}
    if args.baseline:
        compilers["baseline"] = args.baseline
    rng = random.Random(19)
    for size in (11, 16384):
        response = (f"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                    f"Content-Length: {size}\r\nConnection: keep-alive\r\n\r\n" + "x" * size)
        expected = response.encode("ascii")
        with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
            connections = {}
            for label, compiler in compilers.items():
                with socket.socket() as sock:
                    sock.bind(("127.0.0.1", 0))
                    port = sock.getsockname()[1]
                src = Path(tmp) / "server.lm"
                exe = Path(tmp) / (label + SUFFIX)
                # Only the fixed client request is supported. Accumulate short TCP reads.
                src.write_text(f'''import * as net from "net";
function main() {{
    const srv = net.tcpListen("127.0.0.1", {port});
    if (srv < 0) {{ return; }}
    const fd = net.tcpAccept(srv);
    const response = {json.dumps(response)};
    while (true) {{
        let remaining = {len(REQUEST)};
        while (remaining > 0) {{
            const part = net.recv(fd, remaining);
            const n = part.len();
            if (n == 0) {{ return; }}
            remaining -= n;
        }}
        if (net.send(fd, response) != {len(expected)}) {{ return; }}
    }}
}}
''', encoding="utf8")
                subprocess.run([compiler, "build", "--release", "--single-core", src, "-o", exe],
                               check=True, stdout=subprocess.DEVNULL)
                conn = stack.enter_context(server(exe, port, args.cpu))
                exchange(conn, expected, 200)
                connections[label] = conn
            samples = {k: [] for k in connections}
            order = list(connections)
            for _ in range(args.n):
                rng.shuffle(order)
                for label in order:
                    samples[label].append(exchange(connections[label], expected, args.requests))
            for label, values in samples.items():
                print(f"{size:5} B  {label:9}  median {statistics.median(values):,.0f} req/s  "
                      f"min {min(values):,.0f} req/s", flush=True)


if __name__ == "__main__":
    main()
