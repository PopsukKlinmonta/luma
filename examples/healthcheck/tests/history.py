"""Test migrations, lock handling, failed writes and retention on Linux x86-64."""

from contextlib import closing
import json
import os
from pathlib import Path
import resource
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time

PROJECT = Path(__file__).resolve().parents[1]


def no_file_growth():
    # Only the child has a zero-byte file quota. SQLite must receive the
    # failed write rather than the kernel terminating the test process.
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))


def exercise(root, exe):
    db = root / "history.db"
    state = root / "health.json"
    stop = root / "stop"

    def snapshot(at):
        tmp = root / "pending"
        tmp.write_text(json.dumps(dict(at_ms=at, total=2, failed=at % 2),
                                  separators=(",", ":")) + "\n")
        tmp.replace(state)

    def run(*args, code=0, quota=False):
        result = subprocess.run([exe, root, db, *args], capture_output=True, text=True, timeout=5,
                                preexec_fn=no_file_growth if quota else None)
        assert result.returncode == code, result
        return result.stdout

    def rows():
        with closing(sqlite3.connect(db)) as conn:
            assert conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            return conn.execute("SELECT * FROM health_samples ORDER BY at_ms").fetchall()

    run(code=1)
    assert not db.exists()
    snapshot(1)
    for options in (["--keep", "0"], ["--keep", "1000001"], ["--poll-ms", "-1"],
                    ["--stop-file", stop], ["--unknown"]):
        run(*options, code=2)
    # Failure during initial migration cannot leave a partial schema.
    with closing(sqlite3.connect(db)) as conn:
        conn.execute("CREATE TABLE health_samples(bad_column INTEGER)")
        run(code=1)
        assert conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall() == [
            ("health_samples",)
        ]
        conn.execute("DROP TABLE health_samples")
    for i in range(1, 6):
        snapshot(i)
        run("--keep", "3")
    run("--keep", "3")
    baseline = [(3, 2, 1), (4, 2, 0), (5, 2, 1)]
    assert rows() == baseline
    snapshot(6)
    with closing(sqlite3.connect(db)) as conn:
        conn.execute("BEGIN IMMEDIATE")
        assert "SQLite error 5" in run(code=1)
        conn.rollback()
        conn.execute("UPDATE health_schema SET version=2")
        conn.commit()
        run(code=1)
        assert conn.execute("SELECT version FROM health_schema").fetchone() == (2,)
        conn.execute("UPDATE health_schema SET version=1")
        conn.execute("CREATE TRIGGER prevent_delete BEFORE DELETE ON health_samples "
                     "BEGIN SELECT RAISE(ABORT, 'retention failed'); END")
        conn.commit()
        run("--keep", "3", code=1)
        assert rows() == baseline
        conn.execute("DROP TRIGGER prevent_delete")
    assert "SQLite error" in run("--keep", "3", code=1, quota=True)
    assert rows() == baseline
    # Unlock a busy database without restarting the collector.
    with closing(sqlite3.connect(db)) as conn:
        conn.execute("BEGIN IMMEDIATE")
        with subprocess.Popen([exe, root, db, "--poll-ms", "5", "--keep", "2", "--stop-file", stop],
                              stdout=subprocess.PIPE, text=True) as proc:
            try:
                assert proc.stdout.readline().strip() == "SQLite error 5"
                conn.rollback()
                assert proc.stdout.readline().strip() == "History sampling resumed"
                assert rows() == [(5, 2, 1), (6, 2, 0)]
                snapshot(7)
                for _ in range(100):
                    if rows()[-1][0] == 7:
                        break
                    time.sleep(0.01)
                stop.touch()
                assert proc.wait(timeout=3) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
    assert rows() == [(6, 2, 0), (7, 2, 1)]


def check_memory(exe, count=2000, keep=64):
    # Poll through at least 2000 snapshots and check RSS and open FDs stay flat (#396).
    mem_parent = "/dev/shm" if Path("/dev/shm").is_dir() and os.access("/dev/shm", os.W_OK) else None
    with tempfile.TemporaryDirectory(dir=mem_parent) as tmp:
        root = Path(tmp)
        db = root / "memory.db"
        state = root / "health.json"
        stop = root / "stop"

        def write_snapshot(at):
            pending = root / "pending"
            pending.write_text(json.dumps(dict(at_ms=at, total=2, failed=at % 2),
                                          separators=(",", ":")) + "\n")
            pending.replace(state)

        write_snapshot(1)
        with subprocess.Popen(
            [exe, root, db, "--poll-ms", "1", "--keep", str(keep), "--stop-file", stop],
            stdout=subprocess.DEVNULL,
        ) as proc:
            conn = None
            try:
                info = Path(f"/proc/{proc.pid}")
                rss = []
                fds = []

                def latest():
                    nonlocal conn
                    if not db.exists():
                        return 0
                    try:
                        if conn is None:
                            conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True,
                                                   timeout=5.0, isolation_level=None)
                        row = conn.execute("SELECT MAX(at_ms) FROM health_samples").fetchone()
                        return row[0] if row and row[0] is not None else 0
                    except sqlite3.OperationalError:
                        return 0

                for i in range(1, count + 1):
                    if i > 1:
                        write_snapshot(i)
                    deadline = time.monotonic() + 5
                    while True:
                        assert proc.poll() is None, f"history sampler exited early: {proc.returncode}"
                        if latest() >= i:
                            break
                        assert time.monotonic() < deadline, f"timed out waiting for snapshot {i}"
                        time.sleep(0.0005)
                    if i >= 50 and i % 50 == 0:
                        rss.append(int((info / "smaps_rollup").read_text().split("Rss:")[1].split()[0]))
                        fds.append(len(list((info / "fd").iterdir())))
                stop.touch()
                assert proc.wait(timeout=5) == 0
                assert rss and max(rss) - min(rss) < 4096, rss
                assert fds and max(fds) - min(fds) <= 2, fds
                print("PASS SQLite history memory", count, "snapshots RSS KiB",
                      min(rss), max(rss), "open files", min(fds), max(fds))
            finally:
                if conn is not None:
                    conn.close()
                if proc.poll() is None:
                    proc.kill()
        with closing(sqlite3.connect(db)) as verify_conn:
            assert verify_conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            stored, first_at, last_at = verify_conn.execute(
                "SELECT COUNT(*), MIN(at_ms), MAX(at_ms) FROM health_samples"
            ).fetchone()
            assert (stored, first_at, last_at) == (keep, count - keep + 1, count), (stored, first_at, last_at)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    compiler = Path(sys.argv[1]).resolve()
    shutil.copytree(PROJECT / "src", root / "src")
    history = root / "history"
    shutil.copytree(PROJECT / "history", history, ignore=shutil.ignore_patterns("build", ".luma"))
    original = (history / "luma.lock").read_bytes()
    for flags in (["--locked"], ["--offline", "--locked"]):
        subprocess.run([compiler, "install", *flags], cwd=history, check=True, timeout=45)
    assert original == (history / "luma.lock").read_bytes()
    for mode in ("debug", "release"):
        flags = [] if mode == "debug" else ["--release"]
        subprocess.run([compiler, "build", *flags], cwd=history, check=True, timeout=15)
        folder = root / mode
        folder.mkdir()
        exe = history / "build" / mode / "health-history"
        exercise(folder, exe)
        print("PASS SQLite history", mode)
        if mode == "release":
            check_memory(exe)
