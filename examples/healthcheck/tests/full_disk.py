"""Give the history sampler its own 64 KiB filesystem and force ENOSPC."""

import errno
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile


def exercise(writer, mount):
    db = mount / "history.db"
    state = mount / "health.json"

    def sample(at, expected):
        # Truncate and reuse the same amount of space on each update.
        state.write_text(f'{{"at_ms":{at},"total":1,"failed":0}}\n')
        result = subprocess.run([writer, mount, db, "--keep", "1"],
                                capture_output=True, text=True, timeout=5)
        assert result.returncode == expected, result
        if expected:
            assert "SQLite error" in result.stdout, result

    def verify(expected):
        conn = sqlite3.connect(db)
        try:
            assert conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            assert conn.execute("SELECT at_ms FROM health_samples").fetchall() == [(expected,)]
        finally:
            conn.close()

    sample(1, 0)
    verify(1)
    filler = mount / "filler"
    try:
        filler.write_bytes(bytes(128 * 1024))
    except OSError as exc:
        assert exc.errno == errno.ENOSPC, exc
    else:
        raise AssertionError("expected the test mount to fill")
    assert os.statvfs(mount).f_bavail == 0
    sample(2, 1)
    verify(1)
    filler.unlink()
    sample(2, 0)
    verify(2)
    print("PASS full disk, rollback and retry")


if __name__ == "__main__":
    args = sys.argv[1:]
    require = False
    if "--require" in args:
        require = True
        args = [arg for arg in args if arg != "--require"]
    if len(args) == 1:
        if not shutil.which("unshare"):
            msg = "SKIP full disk: unshare command not found"
            if require:
                raise SystemExit(msg)
            print(msg)
            raise SystemExit(0)
        probe = subprocess.run(
            ["unshare", "--user", "--map-root-user", "--mount", "true"],
            capture_output=True, text=True,
        )
        if probe.returncode != 0:
            reason = (probe.stderr or probe.stdout).strip() or f"exit {probe.returncode}"
            msg = f"SKIP full disk: user/mount namespaces unavailable ({reason})"
            if require:
                raise SystemExit(msg)
            print(msg)
            raise SystemExit(0)
        with tempfile.TemporaryDirectory() as tmp:
            # Only mount inside a disposable, unprivileged namespace.
            subprocess.run(["unshare", "--user", "--map-root-user", "--mount",
                            "--propagation", "private", "sh", "-ec",
                            'mount -t tmpfs -o size=64k tmpfs "$1" && exec "$2" "$3" "$4" "$1"',
                            "test", tmp, sys.executable, __file__, args[0]], check=True)
    elif len(args) == 2 and not require:
        exercise(args[0], Path(args[1]))
    else:
        raise SystemExit("usage: full_disk.py [--require] PATH_TO_HEALTH_HISTORY")
