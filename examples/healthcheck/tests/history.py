"""Test migrations, lock handling, failed writes and retention on Linux x86-64."""

from contextlib import closing
import json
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


def exercise(root, exe, *, soak=False):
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
    if not soak:
        return

    # Wait for each commit before publishing the next snapshot. Counting
    # writes alone misses snapshots the sampler never saw.
    stop.unlink()
    rss = []
    with subprocess.Popen([exe, root, db, "--poll-ms", "1", "--keep", "2000",
                           "--stop-file", stop], stdout=subprocess.DEVNULL) as proc:
        try:
            memory = Path(f"/proc/{proc.pid}/smaps_rollup")
            with closing(sqlite3.connect(db, timeout=2)) as conn:
                for at in range(8, 2008):
                    snapshot(at)
                    deadline = time.monotonic() + 3
                    while conn.execute("SELECT max(at_ms) FROM health_samples").fetchone() != (at,):
                        assert proc.poll() is None and time.monotonic() < deadline, at
                        time.sleep(0.001)
                    if at % 100 == 7:
                        rss.append(int(memory.read_text().split("Rss:")[1].split()[0]))
            stop.touch()
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    assert rows() == [(at, 2, at % 2) for at in range(8, 2008)]
    assert max(rss) - min(rss) < 4096, rss
    print("PASS 2000 SQLite snapshots, RSS KiB", min(rss), max(rss))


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
        writer = history / "build" / mode / "health-history"
        exercise(folder, writer, soak=mode == "release")
        print("PASS SQLite history", mode)
        if mode == "release":
            subprocess.run([sys.executable, PROJECT / "tests/full_disk.py", writer],
                           check=True, timeout=20)
