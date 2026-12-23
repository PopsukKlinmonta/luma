#!/usr/bin/env python3
"""Multi-core Python math benchmark using multiprocessing (bypassing the GIL)."""

import multiprocessing as mp
import os

MOD_VAL = 1000000007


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
    step = max(1, (hi - lo + 1 + parts - 1) // parts)
    out = []
    cur = lo
    while cur <= hi:
        out.append((cur, min(hi, cur + step - 1)))
        cur += step
    return out


def main() -> None:
    workers = os.cpu_count() or 1
    # Use fork on Linux for minimal startup overhead
    ctx = mp.get_context("fork")
    with ctx.Pool(workers) as pool:
        r1 = sum(pool.map(primes_chunk, split_ranges(2, 200000, workers * 4)))
        # Split fib(34) = fib(30)*5 + fib(29)*3 ... simpler: expand 4 levels -> 16 leaves
        leaves = [34]
        for _ in range(4):
            nxt = []
            for x in leaves:
                nxt.extend([x - 1, x - 2])
            leaves = nxt
        r2 = sum(pool.map(fib, leaves))
        r3 = sum(pool.map(collatz_chunk, split_ranges(1, 200000, workers * 4)))
        r4 = sum(pool.map(gcd_chunk, [(a, b, 600) for a, b in split_ranges(1, 600, workers * 2)]))
        r5 = sum(pool.map(mod_pow_chunk, split_ranges(1, 300000, workers * 4))) % MOD_VAL

    print(f"primes(200000): {r1}")
    print(f"fib(34): {r2}")
    print(f"collatz(200000): {r3}")
    print(f"gcd_sum(600): {r4}")
    print(f"mod_pow(300000): {r5}")
    print(f"checksum: {r1 + r2 + r3 + r4 + r5}")


if __name__ == "__main__":
    main()
