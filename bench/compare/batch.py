"""Shared build flags and ready/go protocol for single-threaded comparisons."""

import os
from pathlib import Path
import subprocess
import threading
import time


EXE = ".exe" if os.name == "nt" else ""
LUMA = Path(__file__).resolve().parents[2] / "build" / ("luma" + EXE)


def build(args, directory, source):
    programs = {}
    for name, compiler in (("Luma", args.luma), ("Before", args.baseline)):
        if compiler:
            binary = directory / (name + EXE)
            subprocess.run([compiler.resolve(), "build", "--release", "--single-core",
                            source.with_suffix(".lm"), "-o", binary], check=True)
            programs[name] = binary
    programs["Rust"] = directory / ("Rust" + EXE)
    subprocess.run(["rustc", "-C", "opt-level=3", "-C", "target-cpu=native",
                    source.with_suffix(".rs"), "-o", programs["Rust"]], check=True)
    return programs


TIMEOUT_S = 60


def pin_cpu(parser, cpu):
    if not hasattr(os, "sched_getaffinity") or not hasattr(os, "sched_setaffinity"):
        parser.error("CPU pinning requires Linux (sched_getaffinity/sched_setaffinity)")
    allowed = os.sched_getaffinity(0)
    if cpu not in allowed:
        parser.error(f"CPU {cpu} is unavailable")
    os.sched_setaffinity(0, {cpu})


def timed_run(directory, cmd, expected, timeout=TIMEOUT_S):
    with subprocess.Popen(cmd, cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        timed_out = threading.Event()

        def on_timeout():
            timed_out.set()
            child.kill()

        timer = threading.Timer(timeout, on_timeout)
        timer.start()
        try:
            ready = child.stdout.readline().strip()
            if timed_out.is_set():
                raise TimeoutError(f"{cmd}: timeout after {timeout}s")
            if ready != b"ready":
                raise RuntimeError(f"{cmd}: setup failed")
            start = time.perf_counter_ns()
            try:
                child.stdin.write(b"go\n")
                child.stdin.flush()
            except BrokenPipeError:
                if timed_out.is_set():
                    raise TimeoutError(f"{cmd}: timeout after {timeout}s") from None
                raise
            result = child.stdout.readline().strip()
            elapsed = time.perf_counter_ns() - start
            rc = child.wait()
            if timed_out.is_set():
                raise TimeoutError(f"{cmd}: timeout after {timeout}s")
            if rc or result != str(expected).encode():
                raise RuntimeError(f"{cmd}: expected {expected}, got {result!r} (exit {child.returncode})")
            return elapsed
        finally:
            timer.cancel()
            if child.poll() is None:
                child.kill()
