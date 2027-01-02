"""Rebuild a Linux executable while its previous process is exiting."""
import errno
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def _allows_write_while_running(path: Path) -> bool:
    """Return True if the kernel lets us open a running executable for writing."""
    try:
        fd = os.open(str(path), os.O_WRONLY)
    except OSError as exc:
        if exc.errno == errno.ETXTBSY:
            return False
        raise
    os.close(fd)
    return True


def _measure_build_seconds(compiler, source: Path, probe_out: Path) -> float:
    """Warm up and measure a normal build so slow hosts still hit the retry window."""
    cmd = [*compiler, "build", source, "-o", probe_out]
    if compiler[0] == "qemu-aarch64":
        cmd.extend(["--target", "x86_64"])
    subprocess.run(cmd, check=True, capture_output=True, timeout=30)
    t0 = time.monotonic()
    subprocess.run(cmd, check=True, capture_output=True, timeout=30)
    return time.monotonic() - t0


def check(compiler, work):
    source = work / "next.lm"
    source.write_text('println("new build");\n')
    output = work / "sleep"
    shutil.copyfile(shutil.which("sleep"), output)
    output.chmod(0o755)
    original = output.read_bytes()
    command = [*compiler, "build", source, "-o", output]
    if compiler[0] == "qemu-aarch64":
        command.extend(["--target", "x86_64"])

    with subprocess.Popen([output, "30"]) as holder:
        try:
            # Under Rosetta (e.g. amd64 container on Apple Silicon), the kernel
            # executes /run/rosetta/rosetta and allows opening the guest binary
            # for writing without ETXTBSY (#766).
            if _allows_write_while_running(output):
                print(
                    "SKIP: busy_output: kernel permits writing to a running "
                    "executable (no ETXTBSY, e.g. Rosetta)",
                    flush=True,
                )
                return

            baseline = _measure_build_seconds(compiler, source, work / "probe_bin")
            # Release after a normal build would reach open() plus 30ms (3 retry
            # steps of 10ms, well inside the 200ms retry window in main.s).
            release_delay = baseline + 0.03
            wait_timeout = max(5.0, baseline * 3.0 + 5.0)

            # A running program must stay intact. The compiler must give up.
            result = subprocess.run(command, capture_output=True, timeout=wait_timeout)
            assert result.returncode == 1, result
            assert b"failed to write output binary file" in result.stderr, result
            assert output.read_bytes() == original

            # This time release the executable during the retry window.
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as build:
                time.sleep(release_delay)
                holder.terminate()
                holder.wait(timeout=5)
                out, err = build.communicate(timeout=wait_timeout)
                assert build.returncode == 0, (out, err)
        finally:
            if holder.poll() is None:
                holder.kill()
                holder.wait(timeout=5)
    assert subprocess.check_output([output], timeout=5) == b"new build\n"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(sys.argv[1:], Path(tmp))
