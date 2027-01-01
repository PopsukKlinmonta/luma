"""Build healthcheck into a temporary directory and exercise its CLI."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


PROJECT = Path(__file__).resolve().parents[1]


def exercise(command, root):
    folder = root / "service files"
    folder.mkdir(exist_ok=True)
    conf = folder / "checks.conf"
    state = folder / "state file"
    count = folder / "worker.count"
    relative = str(conf.relative_to(root))

    def invoke(*args, code=0):
        result = subprocess.run([*command, *args], cwd=root, capture_output=True,
                                text=True, timeout=15)
        assert result.returncode == code, (args, result)
        return result.stdout

    def report(*args, code=0):
        return json.loads(invoke("--json", *args, relative, code=code))

    assert "--window-ms" in invoke("--help")
    assert report_config(command, root)["count"] == 4
    state.write_bytes(b"ready\r\n")
    conf.write_bytes(b"# One service\r\n\nweb\tready  ready  state file\r\n"
                     b"floor min-bytes 7 state file\nlimit max-bytes 7 state file")
    assert report("--check") == {"valid": True, "count": 3}
    assert invoke(relative).splitlines()[-1] == "0 of 3 failed"
    assert report() == {"checks": [
        {"name": "web", "kind": "ready", "status": "ok"},
        {"name": "floor", "kind": "min-bytes", "status": "ok", "observed": 7, "threshold": 7},
        {"name": "limit", "kind": "max-bytes", "status": "ok", "observed": 7, "threshold": 7},
    ], "failed": 0}

    # Validate all rules before accessing the (nonexistent) service file.
    conf.write_bytes(b"web ready ok missing\nweb min-bytes 1 missing\n")
    assert report(code=2) == {"error": "duplicate check name", "line": 2}
    for invalid in (b"", b"# no checks\n", b"job ready ok", b"job bad 1 missing",
                    b'job" ready ok missing', b"job heartbeat 0 counter", b"job ready ok path\x00x",
                    b"job max-bytes 9223372036854775808 log", b"#" * 16385):
        conf.write_bytes(invalid)
        assert "error" in report(code=2)
    for args in ([], ["--window-ms"], ["--bad-option"], [relative, relative]):
        assert "error" in json.loads(invoke("--json", *args, code=2))
    for invalid in ("-1", "0", "60001", "1s"):
        assert "error" in report("--window-ms", invalid, code=2)

    for args in (["--watch-ms", "0"], ["--watch-ms", "86400001"], ["--timeout-ms", "5"],
                 ["--state-dir", "reports"], ["--watch-ms", "5", "--state-dir", ""],
                 ["--watch-ms", "5", "--state-dir", "reports", "--stop-file", "reports/health.json"],
                 ["--watch-ms", "5", "--state-dir", "reports/", "--stop-file", "reports/health.json"],
                 ["--watch-ms", "5", "--state-dir", "./reports", "--stop-file", "reports/health.json"],
                 ["--watch-ms", "5", "--state-dir", "reports", "--stop-file", "./reports//./health.json"],
                 ["--watch-ms", "5", "--stop-file", "./" + relative],
                 ["--stop-file", "stop"], ["--watch-ms", "5", "--check"],
                 ["--watch-ms", "5", "--timeout-ms", "-1"], ["--watch-ms", "5", "--stop-file", ""]):
        assert "error" in report(*args, code=2)

    reports = root / "reports"
    reports.mkdir(exist_ok=True)
    reserved = reports / "health.json"
    original = b"web min-bytes 1 health.json\n"
    reserved.write_bytes(original)
    for directory in ("reports/", "./reports", "reports/./", "reports//"):
        result = invoke("--json", "--watch-ms", "5", "--state-dir", directory,
                        "reports/health.json", code=2)
        assert "reserved" in json.loads(result)["error"]
        assert reserved.read_bytes() == original
    reserved.unlink()

    state.write_bytes(b"not-ready")
    count.write_bytes(b"0")
    conf.write_bytes(b"web ready ready state file\njob heartbeat 1 worker.count\n"
                     b"dump min-bytes 10 state file\nqueue max-bytes 8 state file\n"
                     b"absent ready yes unknown\nfolder min-bytes 1 .\n")
    failures = report("--window-ms", "1", code=1)
    assert failures["failed"] == 6
    assert [c["status"] for c in failures["checks"]] == [
        "not_ready", "insufficient_progress", "below_minimum", "above_maximum",
        "missing_or_not_file", "missing_or_not_file",
    ]
    conf.write_bytes(b"web ready ready state file\n")
    for data, expected in [(b"ready\x00x", "embedded_nul"), (b"ready" + b" " * 124, "too_large")]:
        state.write_bytes(data)
        assert report(code=1)["checks"][0]["status"] == expected
    rules = [f"job{i} heartbeat 1 worker.count\n" for i in range(129)]
    conf.write_bytes("".join(rules).encode())
    assert report("--check", code=2)["line"] == 129
    conf.write_bytes("".join(rules[:128]).encode())
    assert report("--check")["count"] == 128
    conf.write_bytes(rules[0].encode())
    count.write_bytes(b"-1\n")
    assert report("--window-ms", "1", code=1)["checks"][0]["status"] == "invalid_counter"

    # Give the writer a full second on busy runners. Record scheduling gaps
    # so a stalled writer can be distinguished from an early wakeup.
    count.write_bytes(b"0")
    started = last_write = time.monotonic()
    max_gap = 0.0
    with subprocess.Popen([*command, "--json", "--window-ms", "1000", relative],
                          cwd=root, stdout=subprocess.PIPE, text=True) as proc:
        deadline = started + 15
        tick = 0
        while proc.poll() is None:
            if time.monotonic() > deadline:
                proc.kill()
                raise TimeoutError("heartbeat check did not finish")
            tick += 1
            pending = folder / "pending"
            pending.write_bytes(str(tick).encode())
            try:
                pending.replace(count)
                now = time.monotonic()
                max_gap = max(max_gap, now - last_write)
                last_write = now
            except PermissionError:
                # Windows can hold the old file open during a read.
                if os.name != "nt":
                    raise
            time.sleep(0.01)
        output = proc.communicate()[0]
        ended = time.monotonic()
        max_gap = max(max_gap, ended - last_write)
        details = f"{output.strip()} elapsed={ended - started:.3f}s max_write_gap={max_gap:.3f}s"
        assert proc.returncode == 0, details
        assert json.loads(output)["checks"][0]["observed"] >= 1, details


def report_config(command, root):
    shutil.copyfile(PROJECT / "sample.conf", root / "sample.conf")
    output = subprocess.check_output([*command, "--json", "--check", "sample.conf"],
                                     cwd=root, timeout=15)
    return json.loads(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=PROJECT.parents[1] / "build" / "luma")
    parser.add_argument("--binary", type=Path, help="exercise a prebuilt executable on this host")
    parser.add_argument("--target")
    parser.add_argument("--runner")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        if args.binary:
            if args.target:
                parser.error("--target selects a build target and cannot be used with --binary")
            exercise(([args.runner] if args.runner else []) + [args.binary.resolve()], root)
            print("PASS healthcheck", args.binary)
            return
        compiler = [args.luma.resolve(), "build"]
        if args.target:
            compiler.extend(["--target", args.target])
        windows = args.target.startswith("windows") if args.target else os.name == "nt"
        for index, flags in enumerate(([], ["--single-core"], ["--release"],
                                       ["--release", "--single-core"])):
            exe = root / (f"healthcheck{index}" + (".exe" if windows else ""))
            subprocess.run([*compiler, *flags, PROJECT / "src/main.lm", "-o", exe],
                           cwd=root, check=True, timeout=30, stdout=subprocess.DEVNULL)
            exercise(([args.runner] if args.runner else []) + [exe], root)
            print("PASS healthcheck", args.target or "native", *flags)


if __name__ == "__main__":
    main()
