#!/usr/bin/env python3
"""Unit tests for bench/make_results.py."""

import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

BENCH_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(BENCH_DIR))

import make_results as mr


def copy_bench_inputs(dst: Path):
    for rel in [
        "macos-run.json",
        "bench20/results_compute_dev.json",
        "bench20/results_io_net.json",
        "bench20/results_memory_22langs.json",
        "bench20/results_compiler_quick.txt",
        "bench_stdlib/results_stdlib_20langs.json",
        "bench_stdlib/results_prod_crypto_gzip.json",
        "bench_frameworks/results_frameworks.json",
    ]:
        src = BENCH_DIR / rel
        out = dst / rel
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, out)


def update_digests(root: Path, meta: dict):
    for rel in meta["inputs"]:
        meta["inputs"][rel] = hashlib.sha256((root / rel).read_bytes()).hexdigest()
    (root / "macos-run.json").write_text(json.dumps(meta, indent=2))


class TestMakeResults(unittest.TestCase):
    def test_ranks_ties_missing_and_higher_is_better(self):
        # Lower is better, with tie and None
        r_low = mr.ranks({"A": 10.0, "B": 10.0, "C": 20.0, "D": None})
        self.assertEqual(r_low, {"A": 1, "B": 1, "C": 3})

        # Higher is better, with tie and None
        r_high = mr.ranks({"A": 100, "B": 200, "C": 200, "D": None}, higher_is_better=True)
        self.assertEqual(r_high, {"B": 1, "C": 1, "A": 3})

    def test_formatting_helpers(self):
        self.assertIsNone(mr.fmt_ms(None))
        self.assertEqual(mr.fmt_ms(1.234), "1.23")
        self.assertEqual(mr.fmt_ms(123.45), "123.5")
        self.assertEqual(mr.fmt_ms(1234.6), "1,235")

        self.assertIsNone(mr.fmt_metric(None))
        self.assertEqual(mr.fmt_metric(0.542), "0.542")
        self.assertEqual(mr.fmt_metric(11.29), "11.29")
        self.assertEqual(mr.fmt_metric(123.45), "123.5")
        self.assertEqual(mr.fmt_metric(1234.5), "1,234.5")

        self.assertEqual(mr.fmt_bytes(512), "512 B")
        self.assertEqual(mr.fmt_bytes(2048), "2.0 KB")
        self.assertEqual(mr.fmt_bytes(2 * 1024 * 1024), "2.0 MB")

        self.assertIsNone(mr.fmt_rps(None))
        self.assertEqual(mr.fmt_rps(72733.4), "72,733")
        self.assertEqual(mr.cell(None), "—")
        self.assertEqual(mr.cell("1.23", 1), "`1.23` (#1)")
        self.assertEqual(mr.ms_cell(None), "—")
        self.assertEqual(mr.ms_cell(12.34), "`12.34 ms`")

    def test_check_matches_checked_in_results(self):
        proc = subprocess.run(
            [sys.executable, str(BENCH_DIR / "make_results.py"), "--check"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)

    def test_http_lead_and_missing_values_issue_431(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            copy_bench_inputs(root)
            io_path = root / "bench20/results_io_net.json"
            comp_path = root / "bench20/results_compute_dev.json"
            ionet = json.loads(io_path.read_text())
            comp = json.loads(comp_path.read_text())

            ionet["Luma"]["http_rps"] = 150000
            ionet["C"]["http_rps"] = 120000
            comp["Go"]["check_ms"] = None
            first_kernel = next(iter(comp["Go"]["kernels"]))
            comp["Go"]["kernels"][first_kernel] = None
            ionet["Go"]["tcp_rps"] = None
            ionet["Go"]["http_rps"] = None
            io_path.write_text(json.dumps(ionet))
            comp_path.write_text(json.dumps(comp))

            meta = json.loads((root / "macos-run.json").read_text())
            update_digests(root, meta)

            doc = mr.render(root)
            self.assertIn("so Luma was 25.0% faster than C.", doc)
            self.assertNotIn("None ms", doc)
            self.assertIn("| Go | — | `42.44 ms` | — | `123.5 ms` | `10.34 ms` | — | — |", doc)

            # Missing Luma HTTP rate stops with clear message naming Luma and HTTP
            ionet["Luma"]["http_rps"] = None
            io_path.write_text(json.dumps(ionet))
            update_digests(root, meta)
            with self.assertRaises(SystemExit) as cm:
                mr.render(root)
            msg = str(cm.exception)
            self.assertIn("Luma", msg)
            self.assertIn("HTTP", msg)

    def test_unverified_language_rejected_issue_432(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            copy_bench_inputs(root)
            comp_path = root / "bench20/results_compute_dev.json"
            comp = json.loads(comp_path.read_text())
            comp["Rust"]["verified"] = False
            comp_path.write_text(json.dumps(comp))

            meta = json.loads((root / "macos-run.json").read_text())
            update_digests(root, meta)

            with self.assertRaises(SystemExit) as cm:
                mr.render(root)
            self.assertIn("Rust", str(cm.exception))

    def test_new_run_metadata_and_framework_errors_issue_338(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            copy_bench_inputs(root)
            fw_path = root / "bench_frameworks/results_frameworks.json"
            rows = json.loads(fw_path.read_text())
            for ep in rows[0]["endpoints"].values():
                ep["err"] = 7
            fw_path.write_text(json.dumps(rows))

            meta = json.loads((root / "macos-run.json").read_text())
            meta.update(full="0.12.0", selfhost="0.12.0", base="f4ced2d", changes="none")
            meta.pop("notes", None)
            update_digests(root, meta)

            doc = mr.render(root)
            self.assertNotIn("local ARM64 changes", doc)
            self.assertNotIn("older [self-hosted", doc)
            self.assertNotIn("zero errors", doc)
            self.assertIn(rows[0]["name"], doc)


if __name__ == "__main__":
    unittest.main()
