#!/usr/bin/env python3
"""Regression test for #507: verify hand-written benchmark kernels against kernels.py."""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench/bench17"))
import run_bench17 as b17


def test_deno_replacement_mismatch_fails():
    try:
        b17.make_deno_src('const fs = require("fs");\nconsole.log(0);\n')
    except ValueError:
        return
    raise AssertionError("make_deno_src did not fail when the JS header did not match")


def test_installed_languages_match_kernels():
    # Check the hand-written copies plus Python3 (fast seed-1 comparison).
    targets = ["C++", "Zig", "Swift", "Deno", "PHP", "Ruby", "Lua", "Perl", "Tcl", "Python3"]
    verified, skipped, failures = b17.verify_sources(only=targets)
    assert not failures, f"benchmark kernel mismatches: {failures}"
    assert "Python3" in verified, f"expected Python3 to be verified, got {verified} (skipped={skipped})"


def test_mutation_is_detected():
    bad_py = b17.py_src(1).replace("16777215", "16777214", 1)
    assert bad_py != b17.py_src(1)
    verified, _, failures = b17.verify_sources(
        only=["Python3"], sources_override={"Python3": bad_py}
    )
    assert not verified and failures, "mutated kernel source was not detected"


def main():
    test_deno_replacement_mismatch_fails()
    test_installed_languages_match_kernels()
    test_mutation_is_detected()
    print("PASS: issue_507_bench_kernels")


if __name__ == "__main__":
    main()
