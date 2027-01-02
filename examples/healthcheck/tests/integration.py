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

    # UTF-8 BOM at the start of a config must be skipped (#486).
    conf.write_bytes(b"\xef\xbb\xbfweb ready ready state file\n")
    assert report() == {"checks": [{"name": "web", "kind": "ready", "status": "ok"}], "failed": 0}
    conf.write_bytes(b"\xef\xbb\xbf# BOM comment\nweb ready ready state file\n")
    assert report("--check") == {"valid": True, "count": 1}

    # Validate all rules before accessing the (nonexistent) service file.
    conf.write_bytes(b"web ready ok missing\nweb min-bytes 1 missing\n")
    assert report(code=2) == {"error": "duplicate check name", "line": 2}
    for invalid in (b"", b"# no checks\n", b"job ready ok", b"job bad 1 missing",
                    b'job" ready ok missing', b"job heartbeat 0 counter", b"job ready ok path\x00x",
                    b"job max-bytes 9223372036854775808 log", b"#" * 16385):
        conf.write_bytes(invalid)
        assert "error" in report(code=2)

    # Restore a valid config before testing CLI option errors so an option bug
    # cannot silently fall through to a config error with the same exit code.
    conf.write_bytes(b"web min-bytes 0 state file\n")
    for args, expected in (
        ([], "missing config path, see --help"),
        (["--window-ms"], "window must be 1 to 60000 ms"),
        (["--bad-option"], "unknown option"),
        ([relative, relative], "expected one config path"),
    ):
        assert json.loads(invoke("--json", *args, code=2))["error"] == expected
    for invalid in ("-1", "0", "60001", "1s"):
        assert report("--window-ms", invalid, code=2)["error"] == "window must be 1 to 60000 ms"

    for args, expected in (
        (["--watch-ms", "0"], "interval must be 1 to 86400000 ms"),
        (["--watch-ms", "86400001"], "interval must be 1 to 86400000 ms"),
        (["--timeout-ms", "5"], "stop file and timeout require --watch-ms"),
        (["--state-dir", "reports"], "state directory requires --watch-ms"),
        (["--watch-ms", "5", "--state-dir", ""], "expected state directory"),
        (["--watch-ms", "5", "--state-dir", "reports", "--stop-file", "reports/health.json"],
         "health.json is reserved for the status file"),
        (["--watch-ms", "5", "--state-dir", "reports/", "--stop-file", "reports/health.json"],
         "health.json is reserved for the status file"),
        (["--watch-ms", "5", "--state-dir", "./reports", "--stop-file", "reports/health.json"],
         "health.json is reserved for the status file"),
        (["--watch-ms", "5", "--state-dir", "reports/", "--stop-file", "./reports/health.json"],
         "health.json is reserved for the status file"),
        (["--watch-ms", "5", "--stop-file", relative], "stop file cannot match config path"),
        (["--watch-ms", "5", "--stop-file", "./" + relative], "stop file cannot match config path"),
        (["--stop-file", "stop"], "stop file and timeout require --watch-ms"),
        (["--watch-ms", "5", "--check"], "cannot combine --check and --watch-ms"),
        (["--watch-ms", "5", "--timeout-ms", "-1"], "timeout must be 1 to 86400000 ms"),
        (["--watch-ms", "5", "--timeout-ms", "86400001"], "timeout must be 1 to 86400000 ms"),
        (["--watch-ms", "5", "--stop-file", ""], "expected stop file path"),
    ):
        assert report(*args, code=2)["error"] == expected

    # Reject --timeout-ms <= --window-ms for configs with heartbeats (#393),
    # while still accepting the same timeout for configs without heartbeats.
    hb_conf = folder / "hb.conf"
    hb_conf.write_bytes(b"web ready ready state file\njob heartbeat 1 worker.count\n")
    for args in (
        ("--watch-ms", "900", "--timeout-ms", "400"),
        ("--watch-ms", "900", "--window-ms", "400", "--timeout-ms", "400"),
    ):
        err_msg = json.loads(invoke("--json", *args, str(hb_conf.relative_to(root)), code=2))["error"]
        assert "--window-ms" in err_msg and "--timeout-ms" in err_msg, err_msg
    no_hb_stop = root / "no_hb_stop"
    no_hb_stop.unlink(missing_ok=True)
    with subprocess.Popen(
        [*command, "--json", "--watch-ms", "900", "--timeout-ms", "400",
         "--stop-file", str(no_hb_stop), relative],
        cwd=root, stdout=subprocess.PIPE, text=True,
    ) as proc:
        try:
            line = proc.stdout.readline()
            assert line and json.loads(line)["failed"] == 0, line
            no_hb_stop.touch()
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()

    # Guard against overwriting a config named health.json with trailing slashes (#394).
    rep = root / "rep"
    rep.mkdir(exist_ok=True)
    reserved_conf = rep / "health.json"
    reserved_body = b"web ready ready state file\n"
    reserved_conf.write_bytes(reserved_body)
    assert json.loads(invoke("--json", "--watch-ms", "300", "--state-dir", "rep/",
                             "rep/health.json", code=2))["error"] == "health.json is reserved for the status file"
    assert reserved_conf.read_bytes() == reserved_body

    # Watcher must still publish when a leftover .health-PID.tmp directory exists (#395).
    if os.name != "nt":
        staging_dir = root / "staging_test"
        staging_dir.mkdir(exist_ok=True)
        staging_stop = staging_dir / "stop"
        staging_stop.unlink(missing_ok=True)
        staging_status = staging_dir / "health.json"
        staging_status.unlink(missing_ok=True)
        def create_leftover():
            (staging_dir / f".health-{os.getpid()}.tmp").mkdir(exist_ok=True)
        with subprocess.Popen(
            [*command, "--json", "--watch-ms", "20", "--stop-file", str(staging_stop),
             "--state-dir", str(staging_dir), relative],
            cwd=root, stdout=subprocess.DEVNULL, preexec_fn=create_leftover,
        ) as proc:
            try:
                deadline = time.monotonic() + 5
                while not staging_status.exists():
                    assert proc.poll() is None and time.monotonic() < deadline, "did not publish health.json"
                    time.sleep(0.01)
                summary = json.loads(staging_status.read_bytes())
                assert summary["total"] == 1 and summary["failed"] == 0, summary
                staging_stop.touch()
                assert proc.wait(timeout=5) == 0
                leftovers = [p.name for p in staging_dir.glob(".health-*.tmp")]
                assert leftovers == [f".health-{proc.pid}.tmp"], leftovers
            finally:
                if proc.poll() is None:
                    proc.kill()
                leftover = staging_dir / f".health-{proc.pid}.tmp"
                if leftover.exists():
                    leftover.rmdir()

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
