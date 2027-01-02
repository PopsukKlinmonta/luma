"""Regression checks for benchmark failures, independent of the timings."""

from contextlib import redirect_stdout
from io import StringIO
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import run_all
from service import run as service


def fake_compile(cmd):
    Path(cmd[cmd.index("-o") + 1]).touch()
    return 0.0


class OutputTests(unittest.TestCase):
    def test_first_build_and_each_sample(self):
        for workload, run in (("math", run_all.run_math_bench), ("sort", run_all.run_sort_bench),
                              ("algorithms", run_all.run_algo_bench)):
            expected = (run_all.ROOT / workload / "expected.txt").read_text()
            bad = expected.replace("checksum:", "wrong:")
            if workload == "sort":
                bad = expected.replace("all_sorted_ok: true", "all_sorted_ok: false")
            for samples in ((bad, bad), (expected, bad)):
                with self.subTest(workload=workload, samples=samples), tempfile.TemporaryDirectory() as tmp:
                    results = [(0.001, 0, sample, "") for sample in samples]
                    with (
                        patch.object(run_all, "TMP", Path(tmp)),
                        patch.object(run_all, "compile_cmd", fake_compile),
                        patch.object(run_all, "run_measured", side_effect=results),
                        redirect_stdout(StringIO()),
                    ):
                        with self.assertRaises(SystemExit) as err:
                            run(2)
                    message = str(err.exception)
                    self.assertIn("FAILED Luma", message)
                    self.assertIn(f"Expected:\n{expected.strip()}\nGot:\n{bad.strip()}", message)


@unittest.skipUnless(sys.platform == "linux", "quote service runs on Linux")
class ServiceTests(unittest.TestCase):
    def test_server_exits_before_port(self):
        with self.assertRaisesRegex(RuntimeError, "false did not start"):
            with service.server(Path(shutil.which("false")), min(os.sched_getaffinity(0)), 1, 1, 1):
                self.fail("unexpected port")

    def test_handler_clock_diagnostics(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            exe = work / "clock"
            subprocess.run(["gcc", "-D_POSIX_C_SOURCE=200809L", "handler_clock.c", "handler.c", "-o", exe],
                           cwd=service.HERE, check=True)

            def fails(step, *counts):
                result = subprocess.run([exe, *counts], cwd=work, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 1)
                self.assertIn(step, result.stderr)

            fails("argument")
            fails("request count", "0", "invalid")
            fails("opening catalog", "0", "2")
            (work / "catalog").write_bytes(b"short")
            fails("reading catalog", "0", "2")
            rng = random.Random(123)
            catalog = service.catalog_file(work, rng)
            fails("opening cases", "0", "2")
            service.workload(work, catalog, rng, 2)
            fails("end of cases", "0", "1")
            fails("request frame", "0", "3")
            cases = work / "cases"
            cases.write_bytes(cases.read_bytes()[:-1])
            fails("response frame", "0", "2")


if __name__ == "__main__":
    unittest.main()
