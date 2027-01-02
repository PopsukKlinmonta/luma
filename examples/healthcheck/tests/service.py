"""Linux service lifecycle tests. Use --systemd to exercise temporary user units."""

import argparse
import contextlib
import errno
import fcntl
import json
import os
from pathlib import Path
import platform
import select
import shlex
import shutil
import signal
import subprocess
import tempfile
import threading
import time

PROJECT = Path(__file__).resolve().parents[1]
UNIT = (PROJECT / "healthcheck.service").read_text().splitlines()
STOP = next(line for line in UNIT if line.startswith("ExecStop="))
TIMEOUT = next(line for line in UNIT if line.startswith("TimeoutStopSec="))


def blocked(root, command, systemd, file_stall):
    """Block inside open() on a leased inode, or write() to a pipe with no consumer."""
    stop = root / "stop"
    stop.unlink(missing_ok=True)
    config = root / "config"
    status = root / "state"
    report = root / "health.json"
    status.write_text("ok")
    config.write_text("".join(f"check{i} ready ok state\n" for i in range(128)))
    command = [*command, "--json", "--watch-ms", "100", "--stop-file", stop,
               "--state-dir", root, config]
    option = STOP.replace("%t/luma-healthcheck", str(root))
    unit = f"luma-stop-{root.name}-{int(file_stall)}.service"
    if systemd:
        command = ["systemd-run", "--user", "--collect", "--wait", "--quiet", "--pipe",
                   "--unit", unit, "--property", option, "--property", TIMEOUT, *command]
    with contextlib.ExitStack() as stack:
        breaking = threading.Event()
        if file_stall:
            # Only this temporary inode is leased. Keep the lease until the
            # child is gone. A lease-break signal proves the open actually blocked.
            old = signal.signal(signal.SIGIO, lambda *_: breaking.set())
            stack.callback(signal.signal, signal.SIGIO, old)
            locked = stack.enter_context(status.open("r+"))
            try:
                fcntl.fcntl(locked, fcntl.F_SETLEASE, fcntl.F_WRLCK)
            except OSError as exc:
                if exc.errno not in (errno.ENOTSUP, errno.EINVAL, errno.EPERM):
                    raise
                print("SKIP blocked open, filesystem lacks write leases", exc)
                return
        read_fd, log_fd = os.pipe()
        stack.callback(os.close, read_fd)
        stack.callback(os.close, log_fd)
        fcntl.fcntl(log_fd, fcntl.F_SETPIPE_SZ, 4096)
        proc = stack.enter_context(subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log_fd))
        try:
            if file_stall:
                assert breaking.wait(5), "the watcher did not try to read the leased file"
            else:
                assert select.select([read_fd], [], [], 5)[0], "no report"
                time.sleep(.1)
                assert not select.select([], [log_fd], [], 0)[1]
            assert proc.poll() is None and not report.exists()
            start = time.monotonic()
            if systemd:
                subprocess.run(["systemctl", "--user", "stop", unit], check=True, timeout=5)
                assert proc.wait(timeout=3) == 0
            else:
                # Run the unit's stop command verbatim. Emulate the SIGTERM
                # systemd sends to remaining processes when ExecStop returns.
                args = shlex.split(STOP.removeprefix("ExecStop="))
                assert args[-2:] == ["%t/luma-healthcheck", "$MAINPID"]
                subprocess.run([*args[:-2], root, str(proc.pid)], timeout=3, check=True)
                assert stop.exists() and proc.poll() is None
                proc.terminate()
                assert proc.wait(timeout=3) == -signal.SIGTERM
            elapsed = time.monotonic() - start
            assert stop.exists() and elapsed < 3, elapsed
            assert not report.exists()
            print("PASS blocked", "file" if file_stall else "log", f"{elapsed:.3f}s")
        finally:
            if proc.poll() is None:
                if systemd:
                    subprocess.run(["systemctl", "--user", "stop", unit], timeout=8)
                if proc.poll() is None:
                    proc.kill()


def trial(root, command, expected):
    stop = root / "stop"
    stop.unlink(missing_ok=True)
    report = root / "health.json"
    report.unlink(missing_ok=True)
    with subprocess.Popen([*command, "--watch-ms", "100", "--json", "--stop-file", stop,
                           "--state-dir", root, root / "current/checks.conf"],
                          stdout=subprocess.DEVNULL) as proc:
        try:
            deadline = time.monotonic() + 5
            while not report.exists():
                assert proc.poll() is None and time.monotonic() < deadline, "no fresh summary"
                time.sleep(.01)
            row = json.loads(report.read_text())
            assert row["total"] == expected
            stop.touch()
            assert proc.wait(timeout=3) == 0
            return row["failed"] == 0
        finally:
            if proc.poll() is None:
                proc.kill()


def upgrades(root, runner, before, after):
    # Each release owns its config and executable. One atomic symlink switch
    # installs the pair while the service is stopped.
    for folder, source, text in (
        ("old", before, "app ready ok state\n"),
        ("new", after, "app ready ok state\nsize min-bytes 1 state\n"),
        ("bad", after, "app ready wrong state\n"),
        ("invalid", after, "malformed"),
    ):
        release = root / folder
        release.mkdir()
        shutil.copy2(source, release / "watch")
        (release / "checks.conf").write_text(text)
        (release / "state").write_text("ok")
    current = root / "current"

    def install(name):
        release = root / name
        result = subprocess.run([*runner, release / "watch", "--check", release / "checks.conf"],
                                capture_output=True, timeout=5)
        if result.returncode == 2:
            return False
        result.check_returncode()
        pending = root / "next"
        pending.symlink_to(name)
        pending.replace(current)
        return True

    cmd = [*runner, current / "watch"]
    assert install("old") and trial(root, cmd, 1)
    assert install("new") and trial(root, cmd, 2)
    assert not install("invalid") and current.resolve() == root / "new"
    assert trial(root, cmd, 2)
    assert install("bad") and not trial(root, cmd, 1)
    assert install("new") and trial(root, cmd, 2)
    assert install("old") and trial(root, cmd, 1)
    assert (current / "watch").samefile(root / "old/watch")
    print("PASS upgrade, invalid staging, failed health check, rollback")


TARGETS = (
    ("x86_64", "qemu-x86_64"),
    ("linux-arm64", "qemu-aarch64"),
    ("riscv64", "qemu-riscv64"),
)
HOST_TARGETS = {
    "x86_64": "x86_64",
    "amd64": "x86_64",
    "aarch64": "linux-arm64",
    "arm64": "linux-arm64",
    "riscv64": "riscv64",
}


def host_target():
    return HOST_TARGETS.get(platform.machine().lower())


def runner_for(target):
    if target == host_target():
        return []
    tool = dict(TARGETS).get(target)
    if tool and (runner := shutil.which(tool)):
        return [runner]
    return None


def available_targets(targets=("x86_64", "linux-arm64", "riscv64")):
    host = host_target()
    ordered = [t for t in targets if t == host] + [t for t in targets if t != host]
    for target in ordered:
        runner = runner_for(target)
        if runner is not None:
            yield target, runner


def exercise(luma, target, runner, previous=None, systemd=False):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        print("Testing", target, "systemd" if systemd else "direct")
        for name, compiler, flags in (("before", previous or luma, ["--release"] if previous else []),
                                      ("after", luma, ["--release"])):
            result = subprocess.run(
                [compiler, "build", "--target", target, *flags, PROJECT / "src/main.lm", "-o", root / name],
                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30,
            )
            if (previous and name == "before" and target == "riscv64"
                    and result.returncode == 1 and b"E0501" in result.stderr):
                print("Previous compiler lacks RISC-V 64 operations. Testing debug to release.")
                return exercise(luma, target, runner, systemd=systemd)
            if result.returncode:
                raise RuntimeError(result.stderr.decode(errors="replace"))
        for file_stall in (False, True):
            blocked(root, [*runner, root / "after"], systemd, file_stall)
        upgrades(root, runner, root / "before", root / "after")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("luma")
    parser.add_argument("--previous", help="previous full compiler for the old release")
    parser.add_argument("--systemd", action="store_true", help="run temporary units under systemd --user")
    args = parser.parse_args()
    for arch, runner in available_targets():
        exercise(args.luma, arch, runner, args.previous, args.systemd)
