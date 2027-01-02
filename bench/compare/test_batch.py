"""Exercise the benchmark watchdog on either side of the ready handshake."""

from pathlib import Path
import sys
import tempfile
import unittest

import batch


class WatchdogTests(unittest.TestCase):
    def sample(self, script, timeout=10):
        with tempfile.TemporaryDirectory() as tmp:
            return batch.timed_run(Path(tmp), [sys.executable, "-u", "-c", script], 42,
                                   timeout=timeout)

    def test_timeout(self):
        for prefix in ("", "print('ready'); input(); "):
            with self.subTest(prefix=prefix):
                with self.assertRaisesRegex(TimeoutError, "timeout after 0.25 seconds"):
                    self.sample(prefix + "import time; time.sleep(30)", timeout=0.25)

    def test_bad_result(self):
        with self.assertRaisesRegex(RuntimeError, "expected 42, got b'41'"):
            self.sample("print('ready'); input(); print(41)")

    def test_child_failure(self):
        for prefix in ("", "print('ready'); input(); "):
            with self.subTest(prefix=prefix):
                with self.assertRaisesRegex(RuntimeError, "exit 7"):
                    self.sample(prefix + "raise SystemExit(7)")

    def test_completed_sample(self):
        self.assertGreater(self.sample("print('ready'); input(); print(42)"), 0)


if __name__ == "__main__":
    unittest.main()
