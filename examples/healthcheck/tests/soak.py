"""Paced Linux Healthcheck load test. Emit one JSON record per sample window."""

import argparse
from contextlib import contextmanager
import http.client
import json
import math
from pathlib import Path
import select
import signal
import socket
import subprocess
import tempfile
import time

from service import host_target, runner_for

PROJECT = Path(__file__).resolve().parents[1]


def binaries(luma, folder, target):
    prefix = runner_for(target)
    if prefix is None:
        raise RuntimeError(f"no runner available for target {target}")
    for name, source in (("watch", PROJECT / "src/main.lm"),
                         ("http", PROJECT.parent / "http_epoll/main.lm")):
        exe = folder / name
        subprocess.run([luma, "build", "--target", target, "--release", source, "-o", exe],
                       check=True, stdout=subprocess.DEVNULL, timeout=30)
        yield [*prefix, exe]


def resources(proc):
    if proc.poll() is not None:
        raise RuntimeError(f"{proc.args} exited with code {proc.returncode}")
    info = Path(f"/proc/{proc.pid}")
    rss = int((info / "smaps_rollup").read_text().split("Rss:")[1].split()[0])
    return {"rss_kib": rss, "fds": len(list((info / "fd").iterdir()))}


@contextmanager
def running(directory, watcher, server):
    config = directory / "checks.conf"
    stop = directory / "stop"
    status = directory / "health.json"
    stop.unlink(missing_ok=True)
    status.unlink(missing_ok=True)
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        addr = probe.getsockname()
    with subprocess.Popen([*watcher, "--watch-ms", "250", "--stop-file", stop,
                           "--state-dir", directory, "--json", config],
                          stdout=subprocess.DEVNULL) as worker:
        try:
            deadline = time.monotonic() + 5
            while not status.exists():
                if time.monotonic() > deadline or worker.poll() is not None:
                    raise RuntimeError("watcher did not publish a report")
                time.sleep(.01)
            with subprocess.Popen([*server, str(addr[1]), "--state-dir", directory,
                                   "--max-age-ms", "3000"], stdout=subprocess.PIPE) as reader:
                try:
                    if not select.select([reader.stdout], [], [], 5)[0] or not (
                            reader.stdout.readline().startswith(b"Listening")):
                        raise RuntimeError("HTTP reader did not start")
                    yield addr, worker, reader
                finally:
                    if reader.poll() is None:
                        reader.terminate()
                        try:
                            reader.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            reader.kill()
                            raise
        finally:
            stop.touch()
            try:
                if worker.wait(timeout=3) != 0:
                    raise RuntimeError(f"watcher exited with code {worker.returncode}")
            except subprocess.TimeoutExpired:
                worker.kill()
                raise


def sample(addr, worker, reader, duration, hz):
    # Sample resources with one idle persistent connection at both ends.
    conn = http.client.HTTPConnection(*addr, timeout=3)
    latencies = []
    connections = 0
    try:
        start = time.monotonic()
        while time.monotonic() - start < duration:
            if len(latencies) % 10 == 0:
                conn.close()
            before = time.monotonic()
            if conn.sock is None:
                connections += 1
            conn.request("GET", "/health", headers={"Connection": "keep-alive"})
            response = conn.getresponse()
            data = response.read()
            elapsed = time.monotonic() - before
            body = json.loads(data)
            if (response.status != 200 or body.get("failed") != 0 or body.get("total") != 2
                    or not isinstance(body.get("at_ms"), int)):
                raise RuntimeError((response.status, data))
            latencies.append(elapsed * 1e6)
            if len(latencies) == 1:
                initial = {"watcher": resources(worker), "reader": resources(reader)}
            # Never burst to make up missed deadlines.
            delay = min(before + 1 / hz, start + duration) - time.monotonic()
            if delay > 0:
                time.sleep(delay)
        seconds = time.monotonic() - start
        latencies.sort()
        return {"requests": len(latencies), "connections": connections,
                "seconds": round(seconds, 3), "requests_per_s": round(len(latencies) / seconds, 3),
                "p99_us": round(latencies[math.ceil(.99 * len(latencies)) - 1], 1),
                "first": initial, "last": {"watcher": resources(worker), "reader": resources(reader)}}
    finally:
        conn.close()


def exercise(args):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        watcher, server = binaries(args.luma, root, args.target)
        (root / "state").write_text("ready\n")
        (root / "checks.conf").write_text("app ready ready state\nfile min-bytes 1 state\n")
        requests = connections = restarts = 0
        remaining = args.seconds
        started = time.monotonic()
        while remaining:
            with running(root, watcher, server) as (addr, worker, reader):
                left = min(remaining, args.restart)
                while left:
                    seconds = min(args.window, left)
                    row = sample(addr, worker, reader, seconds, args.hz)
                    requests += row["requests"]
                    connections += row["connections"]
                    left -= seconds
                    remaining -= seconds
                    print(json.dumps(dict(row, target=args.target, restarts=restarts,
                                          active_seconds=args.seconds - remaining)), flush=True)
            if remaining:
                restarts += 1
        print(json.dumps({"complete": True, "target": args.target, "requests": requests,
                          "connections": connections, "restarts": restarts,
                          "wall_seconds": round(time.monotonic() - started, 3)}), flush=True)


def stop(signum, frame):
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    host = host_target()
    default_target = host if host in ("x86_64", "linux-arm64") else "x86_64"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma")
    parser.add_argument("--target", choices=["x86_64", "linux-arm64"], default=default_target)
    parser.add_argument("--seconds", type=int, default=10, help="total active load time")
    parser.add_argument("--window", type=int, default=60, help="seconds per record")
    parser.add_argument("--restart", type=int, default=3600, help="seconds between restarts")
    parser.add_argument("--hz", type=int, default=10, help="maximum request rate")
    args = parser.parse_args()
    if not (1 <= args.window <= 600 and 1 <= args.hz <= 100 and args.restart >= 1
            and args.seconds >= 1):
        parser.error("use positive times, a window of at most 600 s and a rate of 1 to 100 Hz")
    signal.signal(signal.SIGTERM, stop)
    exercise(args)
