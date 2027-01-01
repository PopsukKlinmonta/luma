"""Exercise discovery, status and diagnostics through the command-line runner."""

from pathlib import Path
import subprocess
import sys
import tempfile


def check(compiler):
    diagnostics = Path(__file__).resolve().parents[1] / "diagnostics"
    for case, name in (("params", "needsValue"), ("generic", "anyType")):
        for command in ("check", "test"):
            result = subprocess.run([compiler, command, diagnostics / f"test_{case}_fail.lm"],
                                    text=True, capture_output=True, timeout=10)
            log = result.stdout + result.stderr
            assert result.returncode == 1 and name in log and "E0002" in log, log

    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "suite.lm"
        for count, fail in ((257, 1), (1000, 0)):
            lines = ["function test_prefix(n: u32) {}"]
            for i in range(count):
                test = f"@test function t{i}" if i % 2 == 0 else f"function test_{i}"
                body = "assert(false);" if fail and i == count - 1 else ""
                lines.append(f"{test}() {{ {body} }}")
            source.write_text("\n".join(lines) + "\n")
            result = subprocess.run([compiler, "test", source], cwd=tmp, text=True,
                                    capture_output=True, timeout=120)
            log = result.stdout
            assert result.returncode == fail, (log[-500:], result.stderr[-500:])
            assert f"running {count} tests" in log, log[:200]
            assert f"{count - fail} passed; {fail} failed" in log, log[-200:]
            assert "test_prefix" not in log
            assert ("t256 ..." if fail else "test_999 ...") in log, log[-200:]


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
