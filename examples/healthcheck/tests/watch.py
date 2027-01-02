"""Linux watch mode, including live reload, shutdown and process resources."""

import json
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time

from service import available_targets, exercise as exercise_service

MAIN = Path(__file__).resolve().parents[1] / "src/main.lm"


def update(path, text):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text)
    tmp.replace(path)


def event(proc):
    assert select.select([proc.stdout], [], [], 5)[0], "no report within five seconds"
    line = proc.stdout.readline()
    assert line, ("watch exited", proc.poll())
    return json.loads(line)


def expect_cycle(proc, name, failed, *, line=None, previous=None):
    # Reload errors and the report from the last good config form one cycle.
    # A slow reader can have several complete cycles queued before an update.
    expected = (name, failed, line)
    deadline = time.monotonic() + 5
    while True:
        row = event(proc)
        error_line = None
        if "error" in row:
            error_line = row["line"]
            row = event(proc)
        assert len(row["checks"]) == 1, row
        current = (row["checks"][0]["name"], row["failed"], error_line)
        if current == expected:
            return current
        assert current == previous, (current, expected, previous)
        assert time.monotonic() < deadline, ("no change", previous, expected)


def exercise(root, cmd):
    config = root / "checks.conf"
    stop = root / "stop"
    state = root / "state"
    run = [*cmd, "--json", "--stop-file", stop, "--watch-ms", "20", config]
    stop.unlink(missing_ok=True)
    state.write_text("ok")
    update(config, "broken")
    initial = subprocess.run(run, capture_output=True, timeout=5)
    assert initial.returncode == 2 and json.loads(initial.stdout)["line"] == 1
    update(config, "one ready ok state")
    with subprocess.Popen(run, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            ready = expect_cycle(proc, "one", 0)
            update(config, "two ready ok state\ninvalid")
            invalid = expect_cycle(proc, "one", 0, line=2, previous=ready)
            config.unlink()
            missing = expect_cycle(proc, "one", 0, line=0, previous=invalid)
            update(config, "new ready changed state")
            changed = expect_cycle(proc, "new", 1, previous=missing)
            update(state, "changed")
            expect_cycle(proc, "new", 0, previous=changed)
            stop.touch()
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()

    # Reject --timeout-ms <= --window-ms for heartbeat configs (#393).
    state.write_text("7")
    update(config, "job heartbeat 1 state")
    stop.unlink()
    invalid_timing = subprocess.run([*run, "--window-ms", "60000", "--timeout-ms", "100"],
                                    capture_output=True, text=True, timeout=5)
    assert invalid_timing.returncode == 2, invalid_timing
    err_msg = json.loads(invalid_timing.stdout)["error"]
    assert "--window-ms" in err_msg and "--timeout-ms" in err_msg, err_msg

    # A cycle stalled past its deadline reports deadline_exceeded. A stop
    # during a long sampling window must cancel it without a partial line.
    deadline_run = [*cmd, "--json", "--stop-file", stop, "--watch-ms", "1",
                    "--window-ms", "250", "--timeout-ms", "500", config]
    with subprocess.Popen(deadline_run, stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            assert event(proc)["checks"][0]["status"] == "insufficient_progress"
            time.sleep(0.08)
            proc.send_signal(signal.SIGSTOP)
            try:
                time.sleep(0.6)
            finally:
                proc.send_signal(signal.SIGCONT)
            assert event(proc)["checks"][0]["status"] == "deadline_exceeded"
            stop.touch()
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.send_signal(signal.SIGCONT)
                proc.kill()
    stop.unlink()
    with subprocess.Popen([*run, "--window-ms", "60000"], stdout=subprocess.PIPE) as proc:
        try:
            time.sleep(0.2)
            stop.touch()
            output, _ = proc.communicate(timeout=3)
            assert proc.returncode == 0 and output == b"", output
        finally:
            if proc.poll() is None:
                proc.kill()

    stop.unlink()
    update(config, "".join(f"p{i} ready 7 state\n" for i in range(48)))
    with subprocess.Popen([*cmd, "--watch-ms", "1", "--stop-file", stop, "--state-dir", root,
                           "--json", config],
                          stdout=subprocess.PIPE) as proc:
        try:
            info = Path(f"/proc/{proc.pid}")
            rss = []
            fds = []
            for i in range(400):
                row = json.loads(proc.stdout.readline())
                assert row["failed"] == 0 and len(row["checks"]) == 48
                if i >= 30 and i % 10 == 0:
                    rss.append(int((info / "smaps_rollup").read_text().split("Rss:")[1].split()[0]))
                    fds.append(len(list((info / "fd").iterdir())))
            stop.touch()
            proc.communicate(timeout=3)
            assert proc.returncode == 0
            summary = json.loads((root / "health.json").read_bytes())
            assert summary["total"] == 48 and summary["failed"] == 0, summary
            assert max(rss) - min(rss) < 4096, rss
            assert max(fds) - min(fds) <= 2, fds
            print(cmd[0], "watch RSS KiB", min(rss), max(rss), "open files", min(fds), max(fds))
        finally:
            if proc.poll() is None:
                proc.kill()


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for target, runner in available_targets():
        exe = root / target
        subprocess.run([sys.argv[1], "build", "--release", "--target", target, MAIN, "-o", exe],
                       check=True, stdout=subprocess.DEVNULL)
        exercise(root, [*runner, exe])
        exercise_service(sys.argv[1], target, runner)
