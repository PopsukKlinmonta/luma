"""Keep earlier build output intact on short writes and remove partial files."""
from pathlib import Path
import resource
import signal
import stat
import subprocess
import sys
import tempfile


def limit_output():
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (64, 64))


def check(compiler, work):
    source = work / "main.lm"
    source.write_text('function main() { println("new"); }\n')
    output = work / "app"
    for release in ([], ["--release"]):
        command = [*compiler, "build", *release, source, "-o", output]
        for existing in (False, True):
            if existing:
                output.write_bytes(b"earlier program")
                output.chmod(0o750)
            before = set(work.iterdir())
            result = subprocess.run(command, capture_output=True, timeout=15, cwd=work,
                                    preexec_fn=limit_output)
            assert result.returncode == 1, result
            assert b"failed to write output binary file" in result.stderr, result
            assert set(work.iterdir()) == before
            if existing:
                assert output.read_bytes() == b"earlier program"
                assert stat.S_IMODE(output.stat().st_mode) == 0o750
        subprocess.run(command, check=True, cwd=work, stdout=subprocess.DEVNULL, timeout=15)
        assert output.stat().st_size > 64
        assert stat.S_IMODE(output.stat().st_mode) == 0o750
        output.unlink()

    device = Path("/dev/null")
    original = device.stat()
    subprocess.run([*compiler, "build", source, "-o", device], check=True, cwd=work,
                   stdout=subprocess.DEVNULL, timeout=15)
    assert stat.S_ISCHR(device.stat().st_mode) and original.st_ino == device.stat().st_ino

    if sys.platform in ("darwin", "freebsd"):
        for cmd in ("run", "test"):
            if cmd == "test":
                source.write_text("function test_output() { assert(true); }\n")
            with subprocess.Popen([*compiler, cmd, source], cwd=work, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, preexec_fn=limit_output) as proc:
                stdout, stderr = proc.communicate(timeout=15)
                assert proc.returncode != 0, (cmd, stdout, stderr)
                assert not Path(f"/tmp/luma_run_{proc.pid}").exists()


if __name__ == "__main__":
    args = sys.argv[1:]
    args[-1] = Path(args[-1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        check(args, Path(tmp))
    print("PASS build output preservation and partial file cleanup")
