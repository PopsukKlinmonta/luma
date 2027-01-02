#!/usr/bin/env python3
"""Multi-core Python math benchmark using multiprocessing (bypassing the GIL)."""

import multiprocessing as mp
import os
import sys

MOD_VAL = 1000000007
FIB_SEQ_CUTOFF = 25


def is_prime(n: int) -> int:
    if n < 2:
        return 0
    if n == 2:
        return 1
    if n % 2 == 0:
        return 0
    d = 3
    while d * d <= n:
        if n % d == 0:
            return 0
        d += 2
    return 1


def primes_chunk(rng: tuple[int, int]) -> int:
    lo, hi = rng
    count = 0
    for n in range(lo, hi + 1):
        if is_prime(n) == 1:
            count += 1
    return count


def fib(n: int) -> int:
    if n <= 1:
        return n
    return fib(n - 1) + fib(n - 2)


def collatz_chunk(rng: tuple[int, int]) -> int:
    lo, hi = rng
    total = 0
    for start in range(lo, hi + 1):
        n = start
        steps = 0
        while n > 1:
            if n % 2 == 0:
                n //= 2
            else:
                n = 3 * n + 1
            steps += 1
        total += steps
    return total


def gcd_chunk(args: tuple[int, int, int]) -> int:
    lo, hi, n = args
    total = 0
    for i in range(lo, hi + 1):
        for j in range(1, n + 1):
            a, b = i, j
            while b != 0:
                a, b = b, a % b
            total += a
    return total


def mod_pow_chunk(rng: tuple[int, int]) -> int:
    lo, hi = rng
    total = 0
    for i in range(lo, hi + 1):
        result = 1
        base = (i + 2) % MOD_VAL
        exp = i + 10
        while exp > 0:
            if exp & 1:
                result = (result * base) % MOD_VAL
            base = (base * base) % MOD_VAL
            exp >>= 1
        total = (total + result) % MOD_VAL
    return total


def split_ranges(lo: int, hi: int, parts: int) -> list[tuple[int, int]]:
    if hi < lo:
        return []
    step = max(1, (hi - lo + 1 + parts - 1) // parts)
    out = []
    cur = lo
    while cur <= hi:
        out.append((cur, min(hi, cur + step - 1)))
        cur += step
    return out


def split_fib(n: int) -> list[int]:
    if n <= FIB_SEQ_CUTOFF:
        return [n]
    return split_fib(n - 1) + split_fib(n - 2)


def available_cpus() -> int:
    if hasattr(os, "sched_getaffinity"):
        try:
            n = len(os.sched_getaffinity(0))
            if n > 0:
                return n
        except OSError:
            pass
    return os.cpu_count() or 1


def parse_arg(idx: int, fallback: int) -> int:
    if len(sys.argv) <= idx:
        return fallback
    try:
        return int(sys.argv[idx])
    except ValueError:
        return fallback


def main() -> None:
    primes_limit = parse_arg(1, 200000)
    fib_n = parse_arg(2, 34)
    collatz_limit = parse_arg(3, 200000)
    gcd_n = parse_arg(4, 600)
    mod_pow_count = parse_arg(5, 300000)

    workers = available_cpus()
    ctx = mp.get_context("fork") if "fork" in mp.get_all_start_methods() else mp.get_context()
    with ctx.Pool(workers) as pool:
        r1 = sum(pool.map(primes_chunk, split_ranges(2, primes_limit, workers * 4)))
        r2 = sum(pool.map(fib, split_fib(fib_n)))
        r3 = sum(pool.map(collatz_chunk, split_ranges(1, collatz_limit, workers * 4)))
        r4 = sum(pool.map(gcd_chunk, [(a, b, gcd_n) for a, b in split_ranges(1, gcd_n, workers * 2)]))
        r5 = sum(pool.map(mod_pow_chunk, split_ranges(1, mod_pow_count, workers * 4))) % MOD_VAL

    print(f"primes({primes_limit}): {r1}")
    print(f"fib({fib_n}): {r2}")
    print(f"collatz({collatz_limit}): {r3}")
    print(f"gcd_sum({gcd_n}): {r4}")
    print(f"mod_pow({mod_pow_count}): {r5}")
    print(f"checksum: {r1 + r2 + r3 + r4 + r5}")


if __name__ == "__main__":
    main()
