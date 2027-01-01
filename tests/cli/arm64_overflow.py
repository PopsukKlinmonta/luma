"""Compare checked and unchecked ARM64 loop execution in both profiles."""

from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


TESTS = Path(__file__).resolve().parents[1]


def radix(check):
    hist = (TESTS / "runtime/hist_max.lm").read_text()
    scatter = (TESTS / "runtime/scatter_min.lm").read_text()
    for k in (2, 3):
        case = hist.replace("highBytes[2]", f"highBytes[{k}]")
        check(case, "6\n-9223372036854775808\n", location="10:9")
        case = case.replace("highBytes[", "lowBytes[", 1).replace("256 + 3", "256 + k")
        case = case.replace("println(lowBytes[3])", f"println(lowBytes[{k}])")
        check(case, "-9223372036854775808\n1\n", location="9:9")
    check(scatter, None, location="10:9")
    # A high index outside the second table must not mask low overflow.
    case = hist.replace("highBytes[2] =", "lowBytes[3] =").replace("k * 256 + 3", "65539")
    check(case, None, location="9:9")


def main():
    native = platform.machine().lower() in ("arm64", "aarch64")
    target = "macos-arm64" if native and sys.platform == "darwin" else "linux-arm64"
    runner = [] if native else ["qemu-aarch64"]
    if runner and not shutil.which(runner[0]):
        print("SKIP ARM64 execution requires qemu-aarch64 or an ARM64 host")
        return
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "loop.lm"
        binary = Path(tmp) / "loop"

        def check(text, expected, location=None):
            source.write_text(text)
            for release in (False, True):
                for wrap in (False, True):
                    flags = ["--release"] if release else []
                    if wrap:
                        flags.append("--no-overflow-checks")
                    cmd = [sys.argv[1], "build", "--target", target, *flags, source, "-o", binary]
                    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, timeout=10)
                    run = subprocess.run([*runner, binary], capture_output=True, text=True, timeout=10)
                    log = run.stdout + run.stderr
                    if wrap and expected is not None:
                        assert run.returncode == 0 and log == expected, (text, flags, run)
                    else:
                        trap = "index out of bounds" if wrap else "integer overflow"
                        assert run.returncode == 101 and trap in log, (text, flags, run)
                        if location and not wrap and not release:
                            assert f"loop.lm:{location}" in log, (text, flags, run)

        radix(check)


if __name__ == "__main__":
    main()
