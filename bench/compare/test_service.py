"""Exercise quote service benchmark setup and input validation."""

import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import unittest

from service import run as service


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
            for bad in ("invalid", "-1", "0", "5x", "2147483648", "9" * 50):
                fails("request count", "0", bad)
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
