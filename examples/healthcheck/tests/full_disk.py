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
    if len(sys.argv) == 2:
        with tempfile.TemporaryDirectory() as tmp:
            # Only mount inside a disposable, unprivileged namespace.
            for tool in ("unshare", "mount"):
                if not shutil.which(tool):
                    print(f"SKIP full disk ({tool} unavailable)")
                    sys.exit(0)
            namespace = ["unshare", "--user", "--map-root-user", "--mount",
                         "--propagation", "private"]
            probe = subprocess.run([*namespace, "true"], capture_output=True, text=True)
            if probe.returncode:
                print("SKIP full disk (user and mount namespaces unavailable):", probe.stderr.strip())
                sys.exit(0)
            subprocess.run([*namespace, "sh", "-ec",
                            'mount -t tmpfs -o size=64k tmpfs "$1" && exec "$2" "$3" "$4" "$1"',
                            "test", tmp, sys.executable, __file__, sys.argv[1]], check=True)
    elif len(sys.argv) == 3:
        exercise(sys.argv[1], Path(sys.argv[2]))
    else:
        raise SystemExit("usage: full_disk.py PATH_TO_HEALTH_HISTORY")
