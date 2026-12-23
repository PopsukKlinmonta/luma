#!/usr/bin/env python3
MASK64 = (1 << 64) - 1


def sieve_round(comp: bytearray, limit: int) -> int:
    comp[: limit + 1] = b"\x00" * (limit + 1)
    p = 2
    while p * p <= limit:
        if comp[p] == 0:
            m = p * p
            while m <= limit:
                comp[m] = 1
                m += p
        p += 1
    return comp[2 : limit + 1].count(0)


def bench_sieve(rounds: int) -> int:
    comp = bytearray(60001)
    total = 0
    for _ in range(rounds):
        total += sieve_round(comp, 60000)
    return total


def bsearch(xs: list[int], target: int) -> int:
    lo = 0
    hi = len(xs) - 1
    while lo <= hi:
        mid = lo + (hi - lo) // 2
        v = xs[mid]
        if v == target:
            return mid
        if v < target:
            lo = mid + 1
        else:
            hi = mid - 1
    return -1


def bench_bsearch(queries: int) -> int:
    sorted_arr = [i * 3 + 7 for i in range(16384)]
    seed = 987654321
    sum_idx = 0
    for _ in range(queries):
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
        target = seed % 50000
        idx = bsearch(sorted_arr, target)
        if idx >= 0:
            sum_idx += idx
    return sum_idx


def bench_splitmix(iters: int) -> int:
    state = 0x123456789ABCDEF0
    acc = 0
    for _ in range(iters):
        state = (state + 0x9E3779B97F4A7C15) & MASK64
        z = state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
        z = z ^ (z >> 31)
        acc ^= z
    return acc & 0x7FFFFFFF


def matmul_once(a: list[int], b: list[int], c: list[int], n: int) -> int:
    total_cells = n * n
    for idx in range(total_cells):
        c[idx] = 0
    for i in range(n):
        row_off = i * n
        for k in range(n):
            aik = a[row_off + k]
            b_off = k * n
            for j in range(n):
                c[row_off + j] = (c[row_off + j] + aik * b[b_off + j]) & MASK64
    trace = 0
    for i in range(n):
        trace = (trace + c[i * n + i]) & MASK64
    return (trace + c[0] + c[total_cells - 1]) & 0x7FFFFFFF


def bench_matmul(rounds: int) -> int:
    n = 64
    a = [((i * 7 + j * 13 + 5) % 97) - 48 for i in range(n) for j in range(n)]
    b = [((i * 11 + j * 3 + 17) % 89) - 44 for i in range(n) for j in range(n)]
    c = [0] * (n * n)
    total = 0
    for r in range(rounds):
        total = (total + matmul_once(a, b, c, n)) & 0x7FFFFFFF
        a[r] += 1
    return total


def main() -> None:
    r1 = bench_sieve(20)
    r2 = bench_bsearch(400000)
    r3 = bench_splitmix(4000000)
    r4 = bench_matmul(6)
    checksum = (r1 + r2 + r3 + r4) & 0x7FFFFFFF

    print(f"sieve(20x60k): {r1}")
    print(f"bsearch(400k): {r2}")
    print(f"splitmix(4M): {r3}")
    print(f"matmul(6x64x64): {r4}")
    print(f"checksum: {checksum}")


if __name__ == "__main__":
    main()
