"""Check the logwatch command in debug, release and single-core builds."""

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


PROJECT = Path(__file__).resolve().parents[1]


def exercise(command):
    def invoke(data, *args, code=0):
        proc = subprocess.run([*command, *args], input=data, capture_output=True, timeout=15)
        assert proc.returncode == code, (args, proc.returncode, proc.stdout, proc.stderr)
        return proc.stdout.decode().splitlines()

    def report(data, *args, code=0):
        line, = invoke(data, "--json", *args, code=code)
        return json.loads(line)

    assert "--limit-ms" in invoke(b"", "--help")[0]
    for args in (["--bad"], ["--limit-ms"], ["--limit-ms", "1.0"], ["--limit-ms", "-1"],
                 ["--budget-bps"], ["--budget-bps", "10001"], ["--budget-bps", "+1"]):
        assert "--limit-ms" in invoke(b"", *args, code=2)[0]
        assert "error" in report(b"", *args, code=2)

    sample = (PROJECT / "sample.txt").read_bytes()
    assert invoke(sample, code=1) == [
        "fail  2 bad requests out of 5  allowed=0  budget_bps=100",
        "5xx=1  slow=2  limit_ms=500  max_ms=1201",
    ]
    assert report(sample, code=1) == {
        "result": "fail", "requests": 5, "errors": 1, "slow": 2, "bad": 2, "allowed": 0,
        "limit_ms": 500, "budget_bps": 100, "max_ms": 1201, "invalid": 0, "first_invalid_line": 0,
    }
    assert report(sample, "--budget-bps", "4000")["result"] == "pass"
    assert report(sample, "--budget-bps", "3999", code=1)["allowed"] == 1
    assert report(sample, "--limit-ms", "1201", code=1)["slow"] == 0
    assert report(b"499 0.000\r\n200 0.000", "--limit-ms", "0")["requests"] == 2
    assert report(b"500 0.001", "--limit-ms", "0", "--budget-bps", "10000")["bad"] == 1
    assert report(b"", code=2)["result"] == "invalid"

    # A malformed line takes precedence over a failed budget. Consume the
    # whole line even when the next record starts in a new stdin buffer.
    data = b"500 1.000\r\nsecret\n\n" + b"x" * 65536 + b"\r\n200 0.031"
    bad = report(data, code=2)
    assert bad["result"] == "invalid" and bad["invalid"] == 3 and bad["first_invalid_line"] == 2
    assert bad["requests"] == 2 and bad["bad"] == 1 and "secret" not in str(bad)
    assert report(b"200 0.003\n" + b"x" * 4097, code=2)["invalid"] == 1

    # Check exact rounding with counts larger than the basis point divisor.
    rows = b"200 0.500\n" * 9900 + b"500 0.501\n" * 100
    assert report(rows)["allowed"] == 100
    assert report(rows[10:], code=1)["allowed"] == 99


def stress(exe):
    # Linux native only. Retaining a copy of the input would exceed the cap.
    import resource

    def cap_memory():
        resource.setrlimit(resource.RLIMIT_AS, (8 * 1024 * 1024, 8 * 1024 * 1024))

    output = subprocess.check_output(
        [exe, "--json"], input=b"200 0.013\n" * 1_000_000, timeout=30, preexec_fn=cap_memory,
    )
    assert json.loads(output)["requests"] == 1_000_000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=PROJECT.parents[1] / "build" / "luma")
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    compiler = [args.luma.resolve(), "build"]
    if args.target:
        compiler += ["--target", args.target]
    windows = args.target.startswith("windows") if args.target else os.name == "nt"
    with tempfile.TemporaryDirectory() as tmp:
        if not args.target and not args.runner:
            project_copy = Path(tmp) / "project"
            shutil.copytree(PROJECT, project_copy, ignore=shutil.ignore_patterns("build", ".luma"))
            unit = subprocess.run(
                [args.luma.resolve(), "test"],
                cwd=project_copy, capture_output=True, text=True, timeout=30,
            )
            assert unit.returncode == 0 and "4 passed" in unit.stdout, (unit.returncode, unit.stdout, unit.stderr)
            print("PASS logwatch unit tests")
        for index, flags in enumerate(([], ["--single-core"], ["--release"], ["--release", "--single-core"])):
            exe = Path(tmp) / (f"logwatch{index}" + (".exe" if windows else ""))
            subprocess.run([*compiler, *flags, PROJECT / "src/main.lm", "-o", exe],
                           cwd=tmp, check=True, timeout=30, stdout=subprocess.DEVNULL)
            exercise(([args.runner] if args.runner else []) + [exe])
            if not args.runner and not args.target and platform.system() == "Linux" and platform.machine() == "x86_64":
                stress(exe)
            print("PASS logwatch", args.target or "native", *flags)


if __name__ == "__main__":
    main()
