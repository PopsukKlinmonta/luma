"""Check warning thresholds, CI summary output, and benchmark runner invariants."""

from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from compare_main import ci_summary, measure, paired_times, slowdown
import bench_compute_dev
import bench_memory_all
import compute
import linux_io_memory

BENCH17_DIR = str(Path(__file__).resolve().parents[1] / "bench17")
if BENCH17_DIR not in sys.path:
    sys.path.insert(0, BENCH17_DIR)
import run_bench17


class PerformanceWarnings(unittest.TestCase):
    def test_repeated_slowdown(self):
        base = [100, 200] * 6
        self.assertEqual(slowdown(base, [115, 230] * 6), (15, True))
        self.assertEqual(slowdown(base, [110, 220] * 6), (10, False))
        self.assertEqual(slowdown(base, [80, 160] * 6), (-20, False))

    def test_noise(self):
        base = [100] * 12
        for samples in ([100] * 11 + [900], [125] * 6 + [100] * 6,
                        ([125] * 4 + [95] * 2) * 2):
            self.assertFalse(slowdown(base, samples)[1])
        with self.assertRaises(ValueError):
            slowdown(base, [110] * 11)

    def test_zero_baseline(self):
        self.assertEqual(slowdown([0, 1] * 6, [2, 2] * 6), (None, False))
        self.assertEqual(slowdown([0] * 12, [0] * 12), (None, False))
        self.assertEqual(slowdown([1] * 12, [0] * 12), (-100, False))
        with self.assertRaises(ValueError):
            slowdown([0, 1], [1])

    def test_each_launch_counts_once(self):
        n = measure.SAMPLES
        row = {"timings_ms": {"hello-check": [7, 8]},
               "kernels_ms": {"a": [900] + [1] * (n - 1) + [2] * n,
                              "b": [3] * n + [4] * n}}
        self.assertEqual(paired_times(row), {"hello-check": [7, 8], "All kernels": [4, 6],
                                             "a": [1, 2], "b": [3, 4]})


class CiSummaryTests(unittest.TestCase):
    def test_ci_summary_fixed_report(self):
        n = measure.SAMPLES
        report = {
            "rounds": 4,
            "launches": 2,
            "answers": [1, 2, 3],
            "results": {
                "baseline": {
                    "timings_ms": {
                        "hello-check": [10.0, 10.0, 10.0, 10.0],
                        "hello-build": [20.0, 20.0, 20.0, 20.0],
                    },
                    "kernels_ms": {"nest": [2.0] * n + [2.0] * n},
                    "programs": {"hello": {"bytes": 12345}},
                },
                "candidate": {
                    "timings_ms": {
                        "hello-check": [12.0, 12.0, 12.0, 12.0],
                        "hello-build": [19.0, 19.0, 19.0, 19.0],
                    },
                    "kernels_ms": {"nest": [2.0] * n + [2.0] * n},
                    "programs": {"hello": {"bytes": 12300}},
                },
            },
        }
        expected_table = "\n".join([
            "### Assembly compiler performance on Linux x86-64",
            "",
            "4 pairs per command and 2 pairs of launches. All 3 answers matched on each launch.",
            "",
            "| Workload | Base median (ms) | PR median (ms) | Median paired change |",
            "| --- | ---: | ---: | ---: |",
            "| **hello-check** | 10.0000 | 12.0000 | +20.0% |",
            "| hello-build | 20.0000 | 19.0000 | -5.0% |",
            "| All kernels | 2.0000 | 2.0000 | +0.0% |",
            "| nest | 2.0000 | 2.0000 | +0.0% |",
            "",
            "Bold rows were over 10% slower in both halves by median paired change "
            "and slower in at least 75% of pairs. Confirm on a quiet CPU.",
            "",
            "| Release executable | Base bytes | PR bytes |",
            "| --- | ---: | ---: |",
            "| hello | 12345 | 12300 |",
            "",
        ])
        with tempfile.TemporaryDirectory() as tmp:
            summary_file = Path(tmp) / "summary.md"
            buf = io.StringIO()
            with mock.patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(summary_file)}):
                with redirect_stdout(buf):
                    ci_summary(report)
            self.assertEqual(summary_file.read_text(), expected_table)
            out = buf.getvalue()
            self.assertIn(
                "::warning title=Assembly compiler performance::hello-check took 20.0% "
                "longer in paired runs.",
                out,
            )
            self.assertIn(expected_table, out)


class BenchmarkInvariantsTests(unittest.TestCase):
    def test_recursion_seed_median_matches_all_languages(self):
        def fib_calls(n):
            a, b = 1, 1
            for _ in range(n - 1):
                a, b = b, a + b + 1
            return b

        expected_median = fib_calls(29)
        with bench_compute_dev.compute_cases() as (_tdp, langs, _make_bad):
            by_name = {spec["name"]: spec for spec in langs}
            for name, spec in by_name.items():
                seeds = list(range(spec["warm"] + 1, spec["warm"] + spec["samples"] + 1))
                med = statistics.median(fib_calls(29 + (s & 1)) for s in seeds)
                self.assertEqual(med, expected_median, f"{name} seeds={seeds}")
            perl = by_name["Perl"]
            self.assertEqual(
                list(range(perl["warm"] + 1, perl["warm"] + perl["samples"] + 1)),
                [2, 3, 4],
            )
            self.assertEqual(perl["run"](Path("."), Path("Race.pl"), Path("app"))[-1], "4")
            # Tcl uses the same warm=1, samples=3 -> seeds [2, 3, 4] in run_bench17.verify_sources
            tcl_seeds = [2, 3, 4]
            self.assertEqual(
                statistics.median(fib_calls(29 + (s & 1)) for s in tcl_seeds),
                expected_median,
            )

    def test_linux_patches_checked(self):
        for name in ("Zig", "LuaJIT", "Swift"):
            for kind in ("io", "net"):
                patched = linux_io_memory.linux_source(name, kind)
                self.assertTrue(patched)

        orig = linux_io_memory.io.NET_SOURCES["Zig"]
        old = "_ = bind(srv, &sa, 16);"
        try:
            linux_io_memory.io.NET_SOURCES["Zig"] = orig.replace(
                old, "_ = bind(srv, &sa, @sizeOf(@TypeOf(sa)));"
            )
            with self.assertRaises(ValueError) as cm:
                linux_io_memory.linux_source("Zig", "net")
            self.assertIn(old, str(cm.exception))
        finally:
            linux_io_memory.io.NET_SOURCES["Zig"] = orig

        with self.assertRaises(ValueError) as cm:
            compute._replace_checked("hello", "missing_target", "new", "Luma/compute")
        self.assertIn("missing_target", str(cm.exception))

    def test_make_deno_src_fails_on_unmatched_header(self):
        self.assertIn('import fs from "node:fs";', run_bench17.make_deno_src())
        with self.assertRaises(ValueError):
            run_bench17.make_deno_src('const fs = require("fs");\n')

    def test_run_race_stream_reports_nonzero_exit_and_early_eof(self):
        full = "echo 0; for i in $(seq 154); do echo \"$i 1000\"; done; "
        part = "echo 0; for i in $(seq 14); do echo \"$i 1000\"; done; echo 'kernel 2 failed' >&2; exit 4"

        times_ok, _, err_ok = run_bench17.run_race_stream(
            ["sh", "-c", full], ".", warm=5, samples=9, max_attempts=1
        )
        self.assertIsNone(err_ok)
        self.assertEqual(len(times_ok), 11)

        times_rc, _, err_rc = run_bench17.run_race_stream(
            ["sh", "-c", full + "exit 3"], ".", warm=5, samples=9, max_attempts=1
        )
        self.assertEqual(len(times_rc), 11)
        self.assertIsNotNone(err_rc)
        self.assertIn("exit rc=3", err_rc)

        times_eof, _, err_eof = run_bench17.run_race_stream(
            ["sh", "-c", part], ".", warm=5, samples=9, max_attempts=1
        )
        self.assertEqual(len(times_eof), 1)
        self.assertIsNotNone(err_eof)
        self.assertIn("EOF at recursion[0]", err_eof)
        self.assertIn("kernel 2 failed", err_eof)

    def test_lsp_loop_timeout_and_stderr(self):
        orig_luma = run_bench17.LUMA
        try:
            with tempfile.TemporaryDirectory() as tmp:
                silent = Path(tmp) / "silent"
                silent.write_text("#!/bin/sh\nexec sleep 20\n")
                silent.chmod(0o755)
                run_bench17.LUMA = str(silent)
                with self.assertRaises(TimeoutError):
                    run_bench17.measure_luma_lsp_loop("", "", "/a.lm", timeout=0.5)

                crash = Path(tmp) / "crash"
                crash.write_text("#!/bin/sh\necho 'boom from lsp' >&2\nexit 2\n")
                crash.chmod(0o755)
                run_bench17.LUMA = str(crash)
                with self.assertRaises(RuntimeError) as cm:
                    run_bench17.measure_luma_lsp_loop("", "", "/a.lm", timeout=2.0)
                self.assertIn("boom from lsp", str(cm.exception))
        finally:
            run_bench17.LUMA = orig_luma

    def test_batch_status_early_exit_and_wrong_answer(self):
        p_exit = subprocess.Popen(
            ["sh", "-c", "exit 3"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
        )
        try:
            with self.assertRaises(RuntimeError) as cm:
                bench_compute_dev._read_batch_status(p_exit, "ERR", timeout=2.0)
            self.assertIn("code 3", str(cm.exception))
        finally:
            p_exit.wait(timeout=5)
            p_exit.stdout.close()

        p_ok = subprocess.Popen(
            ["sh", "-c", "echo OK"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True
        )
        try:
            with self.assertRaises(RuntimeError) as cm:
                bench_compute_dev._read_batch_status(p_ok, "ERR", timeout=2.0)
            self.assertIn("'OK'", str(cm.exception))
        finally:
            p_ok.wait(timeout=5)
            p_ok.stdout.close()

    def test_parse_time_memory_errors_on_missing_lines(self):
        rss, fp = bench_memory_all.parse_time_memory(
            " 12345  maximum resident set size\n 67890  peak memory footprint\n"
        )
        self.assertEqual((rss, fp), (12345, 67890))
        with self.assertRaises(RuntimeError) as cm:
            bench_memory_all.parse_time_memory(" 67890  peak memory footprint\n")
        self.assertIn("maximum resident set size", str(cm.exception))
        with self.assertRaises(RuntimeError) as cm:
            bench_memory_all.parse_time_memory(" 12345  maximum resident set size\n")
        self.assertIn("peak memory footprint", str(cm.exception))

    def test_linux_tool_info_error_recorded_without_aborting(self):
        args = mock.Mock(suites=[], only=["Perl", "Lua"], seed=1, rounds=1, cc="gcc")
        report = {"results": {}}

        def fake_tool_info(name, _args):
            if name == "Perl":
                raise subprocess.TimeoutExpired(["perl", "-e", "print $^V"], 10)
            raise OSError(8, "Exec format error")

        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(linux_io_memory, "tool_info", side_effect=fake_tool_info):
                with redirect_stdout(io.StringIO()):
                    linux_io_memory.benchmark(Path(tmp), args, report)

        self.assertIn("version", report["results"]["Perl"]["errors"])
        self.assertIn("version", report["results"]["Lua"]["errors"])


if __name__ == "__main__":
    unittest.main()
