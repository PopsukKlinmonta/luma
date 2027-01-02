"""Check compute measurements when a child exits before procfs is sampled."""

import contextlib
import io
import os
import sys
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "bench/race"), str(ROOT / "bench/compare")]

import measure
import run_all


def main():
    for status, expected in [
        (b"Name:\tapp\xff\nVmHWM:\t  4096 kB\n", 4096),
        (b"State:\tZ (zombie)\n", None),
        (b"VmHWM: \n", None),
        (b"VmHWM: unknown kB\n", None),
        (b"VmHWM: 19 MB\n", None),
    ]:
        with patch.object(Path, "read_bytes", return_value=status):
            assert measure.peak_rss_kib(1) == expected
            assert run_all.read_vmhwm_kib(1) == expected
    for error in (FileNotFoundError, PermissionError, ProcessLookupError):
        with patch.object(Path, "read_bytes", side_effect=error):
            assert measure.peak_rss_kib(1) is None
            assert run_all.read_vmhwm_kib(1) is None

    # Failed GNU time measurements must return None (never 0) and warn once (#350).
    stderr = io.StringIO()
    with patch.object(run_all, "TIME_BIN", "/no/such/time"), \
            patch.object(run_all, "_WARNED_NO_GNU_TIME", False), \
            contextlib.redirect_stderr(stderr):
        assert run_all.measure_rss_kib([sys.executable, "-c", "pass"]) is None
    assert "GNU time" in stderr.getvalue(), stderr.getvalue()

    stderr = io.StringIO()
    fake_fail = type("Proc", (), {"returncode": 1, "stderr": "illegal option -- f"})()
    with patch.object(run_all, "TIME_BIN", sys.executable), \
            patch.object(run_all, "_WARNED_NO_GNU_TIME", False), \
            patch.object(run_all.subprocess, "run", return_value=fake_fail), \
            contextlib.redirect_stderr(stderr):
        assert run_all.measure_rss_kib([sys.executable, "-c", "pass"]) is None
    assert "GNU time" in stderr.getvalue(), stderr.getvalue()

    batches = [([[1, 3], [2, 4]], [42], []),
               ([[5, 7], [6, 8]], [42], [100]),
               ([[9, 11], [10, 12]], [42], [90])]
    with patch.object(measure, "measure_compute", side_effect=batches):
        samples, answers, peak = measure.measure_series("test", [])
        assert samples == [[1, 3, 5, 7, 9, 11], [2, 4, 6, 8, 10, 12]]
        assert answers == [42] and peak == [100]
    changed = [([[1]], [42], []), ([[2]], [43], [])]
    with patch.object(measure, "measure_compute", side_effect=changed):
        with TestCase().assertRaisesRegex(ValueError, "checksums changed"):
            measure.measure_series("test", [])

    count = measure.WARM + measure.SAMPLES
    cmd = [sys.executable, "-c", f"for i in range({count + 1}): print(i, flush=True)"]
    with patch.object(measure.kernels, "TESTS", ["test"]):
        for samples, expected in [([42, None], [42]), ([42, 68], [68]), ([None, None], [])]:
            stderr = io.StringIO()
            with patch.object(measure, "peak_rss_kib", side_effect=samples):
                with contextlib.redirect_stderr(stderr):
                    times, answers, memory = measure.measure_compute("test", cmd)
            assert len(times) == 1 and len(times[0]) == measure.SAMPLES
            assert answers == list(range(1, count + 1))
            assert memory == expected
            assert ("unavailable" in stderr.getvalue()) == (not expected)
        # Hold the reader at the warmup sample until all timed writes are queued.
        def delayed_sample(pid):
            os.waitid(os.P_PID, pid, os.WEXITED | os.WNOWAIT)
            return 42

        split = f"""import os, time
for i in range({count + 1}):
    os.write(1, str(i).encode())
    if i == {measure.WARM + 1}:
        time.sleep(.03)
    os.write(1, b'\\n')
"""
        with patch.object(measure, "peak_rss_kib", delayed_sample):
            times, answers, _ = measure.measure_compute("queued", [sys.executable, "-c", split])
        assert answers == list(range(1, count + 1))
        assert times[0][0] >= 25, times

        check = TestCase()
        for code in [
            "print(0)",
            f"import os; os.write(1, b''.join(b'%d\\n' % i for i in range({count + 1})))",
            f"for i in range({count + 1}): print('1_0' if i == 1 else i, flush=True)",
            cmd[2] + "\nprint(1)",
            cmd[2] + "\nprint(1, end='')",
            cmd[2] + "\nraise SystemExit(1)",
        ]:
            with check.assertRaises(ValueError, msg=code):
                measure.measure_compute("broken", [sys.executable, "-c", code])
        with patch.object(measure, "clock_offset", side_effect=[0, 1_000_000]):
            with check.assertRaisesRegex(ValueError, "clock"):
                measure.measure_compute("test", cmd)
        with patch.object(measure, "COMPUTE_TIMEOUT", .1):
            with check.assertRaises(TimeoutError):
                measure.measure_compute("slow", [sys.executable, "-c", "import time; time.sleep(5)"])


if __name__ == "__main__":
    main()
