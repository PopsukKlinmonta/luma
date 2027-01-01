"""Exercise the Linux watcher and HTTP reader together on both CPUs."""

import http.client
import json
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

PROJECT = Path(__file__).resolve().parents[1]
REQUEST = b"GET /health HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive\r\n"


def replace(path, text):
    pending = path.with_suffix(".new")
    pending.write_text(text)
    pending.replace(path)


def response(conn):
    conn.request("GET", "/health", headers={"Connection": "keep-alive"})
    reply = conn.getresponse()
    assert reply.getheader("Cache-Control") == "no-store"
    assert reply.getheader("Content-Type") == "application/json"
    body = reply.read()
    assert len(body) == int(reply.getheader("Content-Length"))
    return reply.status, json.loads(body)


def wait_for(conn, status, failed):
    for _ in range(100):
        code, sample = response(conn)
        if code == status and sample.get("failed") == failed:
            assert set(sample) == {"at_ms", "total", "failed"}
            assert sample["total"] == 2
            return sample
        time.sleep(0.03)
    raise AssertionError((code, sample))


def exercise(root, watcher, server):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        addr = sock.getsockname()
    snap = root / "health.json"
    stop = root / "stop"
    config = root / "worker.conf"
    log = root / "private.log"
    log.write_text("ok")
    count = root / "worker.count"
    count.write_text("7")
    replace(config, "private min-bytes 1 private.log\nworker heartbeat 1 worker.count")
    failed = subprocess.run([*watcher, "--watch-ms", "100", "--window-ms", "1",
                             "--state-dir", root / "missing", config],
                            timeout=3, text=True, capture_output=True)
    assert failed.returncode == 1 and "cannot publish health.json" in failed.stdout, failed
    assert not snap.exists()
    with subprocess.Popen([*server, str(addr[1]), "--state-dir", root, "--max-age-ms", "800"],
                          stdout=subprocess.PIPE) as listener:
        try:
            assert listener.stdout.readline().startswith(b"Listening")
            conn = http.client.HTTPConnection(*addr, timeout=3)
            assert response(conn) == (503, {"error": "unavailable"})
            now = time.time_ns() // 1000000
            good = f'{{"at_ms":{now},"total":2,"failed":0}}\n'
            for raw in ("", "not JSON", good[:-1], good + "\x00", good + " " * 128,
                        good.replace(":2,", ":0,"), good.replace(":2,", ":129,"),
                        good.replace(":0}", ":3}"), good.replace(":0}", ":00}"),
                        good.replace(str(now), "9223372036854775808")):
                replace(snap, raw)
                assert response(conn) == (503, {"error": "unavailable"}), raw
            for at in (now - 10000, now + 60000):
                replace(snap, good.replace(str(now), str(at)))
                assert response(conn) == (503, {"error": "stale"})
            # Leave a partial request pending while the monitor samples.
            with socket.create_connection(addr, timeout=3) as slow:
                slow.sendall(REQUEST)
                with socket.create_connection(addr, timeout=3) as gone:
                    gone.sendall(REQUEST[:9])
                # Reuse the PID of a watcher that left a staging directory.
                restart = ["sh", "-ec", 'mkdir "$1/.health-$$.tmp" && shift && exec "$@"',
                           "restart", root]
                with subprocess.Popen([*restart, *watcher, "--watch-ms", "100", "--window-ms", "40",
                                       "--json", "--stop-file", stop, "--state-dir", root, config],
                                      stdout=subprocess.DEVNULL) as proc:
                    try:
                        # Counter stays at 7. Rotate the log out and back.
                        first = wait_for(conn, 503, 1)
                        slow.sendall(b"\r\n")
                        assert slow.recv(256).startswith(b"HTTP/1.1 503 ")
                        log.rename(root / "old.log")
                        wait_for(conn, 503, 2)
                        replace(log, "ok")
                        wait_for(conn, 503, 1)
                        replace(config, "private min-bytes 1 private.log\nworker ready 7 worker.count")
                        sample = wait_for(conn, 200, 0)
                        assert sample["at_ms"] > first["at_ms"]
                        # A malformed reload must leave the previous probes running.
                        replace(config, "broken")
                        for _ in range(40):
                            time.sleep(0.02)
                            code, after = response(conn)
                            assert code == 200, after
                            if after["at_ms"] > sample["at_ms"]:
                                break
                        assert after["at_ms"] > sample["at_ms"]
                        stop.touch()
                        assert proc.wait(timeout=3) == 0
                        # The old staging directory must still be empty.
                        (root / f".health-{proc.pid}.tmp").rmdir()
                        assert not list(root.glob(".health-*.tmp"))
                    finally:
                        if proc.poll() is None:
                            proc.kill()
            time.sleep(0.9)
            assert response(conn) == (503, {"error": "stale"})
            conn.close()
        finally:
            listener.terminate()
            listener.wait(timeout=3)


with tempfile.TemporaryDirectory() as tmp:
    for target in ("x86_64", "linux-arm64"):
        if target == "linux-arm64" and not shutil.which("qemu-aarch64"):
            continue
        runner = [] if target == "x86_64" else ["qemu-aarch64"]
        folder = Path(tmp) / target
        folder.mkdir()
        for name, src in [("watch", PROJECT / "src/main.lm"),
                          ("http", PROJECT.parent / "http_epoll/main.lm")]:
            subprocess.run([sys.argv[1], "build", "--release", "--target", target, src,
                            "-o", folder / name], check=True, stdout=subprocess.DEVNULL)
        exercise(folder, [*runner, folder / "watch"], [*runner, folder / "http"])
        print("PASS health endpoint", target)
