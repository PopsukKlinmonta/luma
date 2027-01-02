#!/usr/bin/env python3
"""Verify Linux stdlib benchmark ports fail loudly when expected patterns change (#449)."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench/bench_stdlib"))

import bench_stdlib_20langs as bench
from linux import ports


def assert_mismatch(fn, mutated, missing_text, *extra):
    try:
        fn(mutated, *extra)
    except ValueError as exc:
        msg = str(exc)
        assert missing_text in msg, f"error {msg!r} did not name missing pattern {missing_text!r}"
        return
    raise AssertionError(f"{fn.__name__} silently accepted missing pattern {missing_text!r}")


def main() -> None:
    # 1. All five current sources pass without error.
    ports.zig(bench.ZIG_SRC)
    ports.luajit(bench.LUAJIT_SRC, "libcrypto.so")
    ports.nim(bench.NIM_SRC)
    ports.lua(bench.LUA_SRC)
    ports.swift(bench.SWIFT_SRC)

    # 2. Mutating a pattern in each of the five sources raises ValueError naming the missing text.
    assert_mismatch(
        ports.zig,
        bench.ZIG_SRC.replace("cntfrq_el0", "cntfrq_el1"),
        "cntfrq_el0",
    )
    assert_mismatch(
        ports.zig,
        bench.ZIG_SRC.replace("var g_freq:", "var g_hz:"),
        "var g_freq:",
    )
    assert_mismatch(
        ports.luajit,
        bench.LUAJIT_SRC.replace("-- CLOCK_MONOTONIC on macOS", "-- monotonic"),
        "clock_gettime(6, ts) -- CLOCK_MONOTONIC on macOS",
        "libcrypto.so",
    )
    assert_mismatch(
        ports.nim,
        bench.NIM_SRC.replace("CC_SHA256", "XX_SHA256"),
        "CC_SHA256",
    )
    assert_mismatch(
        ports.lua,
        bench.LUA_SRC.replace("0, 319 do last = to_hex(sha256_raw(", "0,319 do last = to_hex(sha256_raw("),
        "for i = 0, 319 do last = to_hex(sha256_raw(",
    )
    assert_mismatch(
        ports.swift,
        bench.SWIFT_SRC.replace("import CommonCrypto", "import Crypto"),
        "import CommonCrypto",
    )

    print("PASS issue_449_ports: all 5 current sources pass and pattern mismatches fail loudly")


if __name__ == "__main__":
    main()
