"""Stress independent receive buffers and bounded worker lifetimes on Linux."""

from contextlib import contextmanager, ExitStack
from pathlib import Path
import platform
import resource
import select
import socket
import subprocess
import sys
import tempfile

SOURCE = Path(__file__).with_suffix(".lm")
MIB = 1024 * 1024


def expect(proc, expected):
    assert select.select([proc.stdout], [], [], 10)[0], ("timeout", expected)
    line = proc.stdout.readline().strip()
    assert line == expected, (expected, line, proc.poll())


def resume(proc):
    proc.stdin.write(b"\n")
    proc.stdin.flush()


@contextmanager
def child(args, allowance):
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            expect(proc, b"ready")
            root = Path(f"/proc/{proc.pid}")
            if allowance:
                # Set the ceiling after exec.
                status = (root / "status").read_text()
                size = int(status.split("VmSize:")[1].split()[0]) * 1024
                soft, hard = resource.prlimit(proc.pid, resource.RLIMIT_AS)
                limit = size + allowance
                if soft != resource.RLIM_INFINITY:
                    limit = min(limit, soft)
                resource.prlimit(proc.pid, resource.RLIMIT_AS, (limit, hard))
            yield proc, root
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()


def request_batch(listener, proc, batch):
    with ExitStack() as sockets:
        peers = []
        for i in range(4):
            peer = sockets.enter_context(listener.accept()[0])
            peer.settimeout(5)
            key = (4 * batch + i) & 255
            peer.sendall(bytes([key]))
            peers.append((peer, key))
        for peer, key in peers:
            assert peer.recv(1) == b"+"
        if batch == 33:
            # All workers have partial frames and all peers remain open.
            resume(proc)
        elif batch == 32:
            for peer, _ in peers:
                peer.shutdown(socket.SHUT_WR)
        else:
            ring = bytes(range(256)) * 2
            for peer, key in peers:
                frames = b"".join(ring[start:start+256] * 16 for start in range(key, key + 24))
                peer.sendall(frames[1:])
        for peer, key in peers:
            reply = b"".join(iter(lambda: peer.recv(256), b""))
            assert reply == (str(key).encode() if batch < 32 else b""), (batch, key, reply)
    expect(proc, b"joined")


def exercise(exe):
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(5)
        address = str(listener.getsockname()[1])
        with child([exe, address], 16 * MIB) as (proc, root):
            samples = []
            initial_handles = len(list((root / "fd").iterdir()))
            resume(proc)
            for batch in range(34):
                request_batch(listener, proc, batch)
                # Take quiescent samples after all four joins, before the next batch.
                info = (root / "smaps_rollup").read_text()
                rss_kib = int(info.split("Rss:")[1].split()[0])
                fds = len(list((root / "fd").iterdir()))
                samples.append((rss_kib, fds))
                resume(proc)
            expect(proc, b"done")
    rss, handles = zip(*samples[4:])
    assert all(n == initial_handles for _, n in samples), samples
    assert max(rss) - min(rss) < 4096, samples
    print("native", "post-join RSS KiB", min(rss), max(rss), "open files", handles[0])


def check_diagnostics(compiler):
    invalid = SOURCE.parents[1] / "diagnostics/sync_lifetime_fail.lm"
    check = subprocess.run([compiler, "check", invalid], text=True, capture_output=True, timeout=10)
    locations = [("8:21", 4), ("15:20", 12), ("22:36", 19), ("35:28", 28),
                 ("49:20", 39), ("66:20", 53), ("67:21", 54)]
    errors = check.stderr.split("error[E0204]")[1:]
    assert check.returncode == 1 and len(errors) == len(locations), check
    for error, (use, owner) in zip(errors, locations):
        assert f"sync_lifetime_fail.lm:{use}" in error, error
        assert f"sync_lifetime_fail.lm:{owner}:11" in error, error


def main():
    compiler = Path(sys.argv[1]).resolve()
    selfhost = "--selfhost" in sys.argv
    if not selfhost:
        check_diagnostics(compiler)
    with tempfile.TemporaryDirectory() as tmp:
        target = "linux-arm64" if platform.machine().lower() in {"aarch64", "arm64"} else "x86_64"
        if selfhost:
            # Explicit workers must remain functional with the automatic
            # parallelizer disabled. Compare the exact aggregate results.
            for flags in ([], ["--release", "--single-core"]):
                exe = Path(tmp) / "sync"
                subprocess.run([compiler, "build", "--target", target, *flags,
                                SOURCE.with_name("sync_conc.lm"), "-o", exe], check=True, timeout=15)
                actual = subprocess.check_output([exe], timeout=20)
                assert actual == (b"atomic=80000,ret=80000\ncas=20000\nmutex=40000\n"
                                  b"chan=125500,closed_send=false\n"), (target, actual)
                crash = Path(tmp) / "worker.lm"
                crash.write_text('''import * as sync from "sync";
function fail(n: i64): i64 { return 42 / n; }
function main() { println(sync.join(sync.spawn(fail, 0))); }
''')
                subprocess.run([compiler, "build", "--target", target, *flags, crash,
                                "-o", exe], check=True, timeout=15)
                failure = subprocess.run([exe], capture_output=True, timeout=5)
                assert failure.returncode == 101 and b"division by zero" in failure.stderr + failure.stdout, failure
        valid = Path(tmp) / f"handles-{target}"
        subprocess.run([compiler, "build", "--target", target, SOURCE.with_name("handle_lifetime.lm"),
                        "-o", valid], check=True, timeout=15)
        assert subprocess.check_output([valid], timeout=10) == b"ok\n"
        lines = Path(tmp) / f"lines-{target}"
        subprocess.run([compiler, "build", "--release", "--target", target,
                        SOURCE.with_name("line_buffer.lm"), "-o", lines], check=True, timeout=15)
        output = subprocess.check_output([lines], input=b"apple\npeach\n", timeout=10)
        assert output == b"ok\n", (target, output)
        strings = Path(tmp) / f"strings-{target}"
        # Explicit workers must preserve each other's strings in --single-core builds.
        subprocess.run([compiler, "build", "--release", "--single-core", "--target", target,
                        SOURCE.with_name("string_alloc.lm"), "-o", strings], check=True, timeout=15)
        output = subprocess.check_output([strings], timeout=10)
        assert output == b"32768 independent strings\n", (target, output)
        print(target, output.decode().strip())
        exe = Path(tmp) / f"worker-{target}"
        subprocess.run([compiler, "build", "--release", "--target", target, SOURCE, "-o", exe],
                       check=True, timeout=15)
        exercise(exe)
        with child([exe, "limit"], 5 * MIB // 2) as (proc, _):
            resume(proc)
            expect(proc, b"recovered")
        print("native spawn failed under memory pressure and recovered after join")


if __name__ == "__main__":
    main()
