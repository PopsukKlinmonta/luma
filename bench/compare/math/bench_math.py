#!/usr/bin/env python3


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


def bench_primes(limit: int) -> int:
    count = 0
    for n in range(2, limit + 1):
        if is_prime(n) == 1:
            count += 1
    return count


def fib(n: int) -> int:
    if n <= 1:
        return n
    return fib(n - 1) + fib(n - 2)


def collatz_steps(start: int) -> int:
    n = start
    steps = 0
    while n > 1:
        if n % 2 == 0:
            n = n // 2
        else:
            n = 3 * n + 1
        steps += 1
    return steps


def bench_collatz(limit: int) -> int:
    total = 0
    for i in range(1, limit + 1):
        total += collatz_steps(i)
    return total


def gcd(a: int, b: int) -> int:
    while b != 0:
        a, b = b, a % b
    return a


def bench_gcd(n: int) -> int:
    total = 0
    for i in range(1, n + 1):
        for j in range(1, n + 1):
            total += gcd(i, j)
    return total


def mod_pow(base_in: int, exp_in: int, mod_val: int) -> int:
    result = 1
    base = base_in % mod_val
    exp = exp_in
    while exp > 0:
        if exp % 2 == 1:
            result = (result * base) % mod_val
        base = (base * base) % mod_val
        exp = exp // 2
    return result


def bench_mod_pow(count: int) -> int:
    mod_val = 1000000007
    total = 0
    for i in range(1, count + 1):
        total = (total + mod_pow(i + 2, i + 10, mod_val)) % mod_val
    return total


def main() -> None:
    r1 = bench_primes(200000)
    r2 = fib(34)
    r3 = bench_collatz(200000)
    r4 = bench_gcd(600)
    r5 = bench_mod_pow(300000)

    print(f"primes(200000): {r1}")
    print(f"fib(34): {r2}")
    print(f"collatz(200000): {r3}")
    print(f"gcd_sum(600): {r4}")
    print(f"mod_pow(300000): {r5}")
    print(f"checksum: {r1 + r2 + r3 + r4 + r5}")


if __name__ == "__main__":
    main()
