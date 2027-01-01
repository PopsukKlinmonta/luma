"""Common command execution and reporting for the standalone macOS suites."""
import argparse
import json
from pathlib import Path
import subprocess
import sys


def run_cmd(cmd, cwd=None, env=None, timeout=120):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True,
                          errors="replace", timeout=timeout, check=True)


class Report:
    def __init__(self):
        self.results = {}
        self.failures = {}
        self.skipped = {}

    def measure(self, name, benchmark):
        """Publish a language only after every build and sample has succeeded."""
        try:
            self.results[name] = benchmark()
            return
        except FileNotFoundError as exc:
            self.skipped[name] = str(exc.filename)
            print(f"[SKIP] {name} needs {exc.filename}", file=sys.stderr)
            return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            stderr = exc.stderr or ""
            if isinstance(stderr, bytes):
                stderr = stderr.decode(errors="replace")
            error = dict(command=exc.cmd, stderr=stderr,
                         returncode=getattr(exc, "returncode", None), error=str(exc))
        except (AssertionError, RuntimeError, ValueError, OSError) as exc:
            error = dict(error=str(exc))
        self.failures[name] = error
        print(f"[FAIL] {name} {error}", file=sys.stderr)


def run_suite(collect, argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, help="write a new JSON report")
    output = parser.parse_args(argv).output
    if output and output.exists():
        parser.error(f"refusing to overwrite {output}")
    report = Report()
    extra = collect(report)
    if output:
        data = dict(results_ms=report.results, failures=report.failures, skipped=report.skipped)
        data.update(extra or {})
        with output.open("x", encoding="utf-8") as stream:
            json.dump(data, stream, indent=2, allow_nan=False)
            stream.write("\n")
        print(f"Saved {output}")
    return int(bool(report.failures))
