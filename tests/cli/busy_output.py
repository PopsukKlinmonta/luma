"""Rebuild a Linux executable while its previous process is exiting."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def check(compiler, work):
    source = work / "next.lm"
    source.write_text('println("new build");\n')
    output = work / "sleep"
    shutil.copyfile(shutil.which("sleep"), output)
    output.chmod(0o755)
    original = output.read_bytes()
    command = [*compiler, "build", source, "-o", output]

    with subprocess.Popen([output, "30"]) as holder:
        try:
            # A running program must stay intact. The compiler must give up.
            result = subprocess.run(command, capture_output=True, timeout=5)
            assert result.returncode == 1, result
            assert b"failed to write output binary file" in result.stderr, result
            assert output.read_bytes() == original

            # This time release the executable during the retry window.
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as build:
                time.sleep(0.03)
                holder.terminate()
                holder.wait(timeout=5)
                out, err = build.communicate(timeout=5)
                assert build.returncode == 0, (out, err)
        finally:
            if holder.poll() is None:
                holder.kill()
    assert subprocess.check_output([output], timeout=5) == b"new build\n"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(sys.argv[1:], Path(tmp))
