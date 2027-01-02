"""A loop can reuse temporary strings without touching earlier slabs."""
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

src = Path(__file__).with_suffix(".lm")


def check(tmp, target):
    exe = Path(tmp) / "stream"
    subprocess.run([sys.argv[1], "build", "--release", "--target", target,
                    src, "-o", exe], check=True, stdout=subprocess.DEVNULL)
    # Keep one large string before the mark. Each long line and its copy
    # then need two more slabs. Include continue, break and EOF without LF.
    data = b"a" * 400000 + b"\n"
    rows = [b"", b"123", b"x" * 410000, b"y"] * 24
    with subprocess.Popen([exe], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc:
        proc.stdin.write(data)
        samples = []
        for i in range(0, len(rows), 4):
            proc.stdin.write(b"\n".join(rows[i:i+4]) + b"\n")
            proc.stdin.flush()
            status = Path(f"/proc/{proc.pid}/status").read_text()
            samples.append(int(status.split("VmRSS:")[1].split()[0]))
        output, _ = proc.communicate(b"last", timeout=15)
        assert proc.returncode == 0, proc.returncode
    total = sum(len(row) + 1 for row in rows if row) + 5
    assert output.splitlines() == [str(total).encode(), b"400000", b"97", b"keep 1"], output
    # Ignore initial startup and tolerate several MiB of runtime noise.
    assert max(samples[4:]) - min(samples[4:]) < 8192, samples


target = "linux-arm64" if platform.machine().lower() in ("aarch64", "arm64") else "x86_64"
with tempfile.TemporaryDirectory() as tmp:
    check(tmp, target)
