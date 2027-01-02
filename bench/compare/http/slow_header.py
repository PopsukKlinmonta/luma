"""Latency of loopback health checks while one client pauses mid-header."""

import argparse
from contextlib import ExitStack
import json
import math
import os
from pathlib import Path
import selectors
import socket
import statistics
import subprocess
import tempfile
import time

from persistent import orders, pinned, require_linux, reserve_ports, run_server, versions

ROOT = Path(__file__).resolve().parents[3]
SOURCES = {"serial": "scripts/http_server.lm", "epoll": "http_epoll/main.lm"}
HEADER = b"GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
REPLY = (b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\n"
         b'Content-Length: 12\r\n\r\n{"ok":true}\n')


def batch(address, clients, pause):
    with ExitStack() as stack:
        poll = stack.enter_context(selectors.DefaultSelector())
        slow = stack.enter_context(socket.create_connection(address, timeout=3))
        slow.sendall(HEADER if pause else HEADER + b"\r\n")
        resume = time.monotonic() + pause if pause else None
        poll.register(slow, selectors.EVENT_READ, (None, bytearray()))
        for _ in range(clients):
            start = time.monotonic()
            peer = stack.enter_context(socket.create_connection(address, timeout=3))
            peer.sendall(HEADER + b"\r\n")
            poll.register(peer, selectors.EVENT_READ, (start, bytearray()))
        timings = []
        deadline = (resume or time.monotonic()) + 4
        while poll.get_map():
            now = time.monotonic()
            if now > deadline:
                raise TimeoutError("incomplete batch")
            if resume and now >= resume:
                slow.sendall(b"\r\n")
                resume = None
            for key, _ in poll.select((resume or deadline) - now):
                start, data = key.data
                block = key.fileobj.recv(512)
                if block:
                    data += block
                    continue
                if data != REPLY:
                    raise RuntimeError(f"unexpected reply {data!r}")
                if start is not None:
                    timings.append(1000 * (time.monotonic() - start))
                poll.unregister(key.fileobj)
        if len(timings) != clients:
            raise RuntimeError("incomplete replies")
        return sorted(timings)[math.ceil(0.99 * clients) - 1]


def sample(exe, args):
    port, = reserve_ports(1)
    address = ("127.0.0.1", port)
    with run_server([*pinned(exe, args.cpu), str(port)], port, probe=(HEADER + b"\r\n", REPLY)):
        return batch(address, args.clients, args.pause_ms / 1000)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    parser.add_argument("--cpu", type=int, required=True)
    parser.add_argument("--client-cpu", type=int, required=True)
    parser.add_argument("--clients", type=int, default=128)
    parser.add_argument("--pause-ms", type=int, default=100)
    parser.add_argument("--rounds", type=int, default=40)
    parser.add_argument("--json", type=Path)
    args = parser.parse_args()
    require_linux(parser, "slow_header.py")
    if not (0 < args.clients <= 256 and 0 <= args.pause_ms <= 1000 and args.rounds > 0):
        parser.error("use 1–256 clients, 0–1000 ms and a positive round count")
    if args.cpu == args.client_cpu or not {args.cpu, args.client_cpu} <= os.sched_getaffinity(0):
        parser.error("choose two distinct available CPUs")
    info = versions(args, include_rust=False)
    print(info, flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        for name, path in SOURCES.items():
            subprocess.run([args.luma, "build", "--single-core", "--release",
                            ROOT / "examples" / path, "-o", Path(tmp) / name], check=True)
        os.sched_setaffinity(0, {args.client_cpu})
        results = {name: [] for name in SOURCES}
        for order in orders(SOURCES, args.rounds):
            for name in order:
                results[name].append(sample(Path(tmp) / name, args))
        for name, values in results.items():
            print(f"{name} median p99 {statistics.median(values):.3f} ms")
        if args.json:
            args.json.write_text(json.dumps({"options": vars(args), "info": info, "p99_ms": results},
                                             default=str, indent=2) + "\n")


if __name__ == "__main__":
    main()
