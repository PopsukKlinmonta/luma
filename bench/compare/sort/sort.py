#!/usr/bin/env python3
import sys

sys.setrecursionlimit(20000)

MASK64 = (1 << 64) - 1
I64_MAX = (1 << 63) - 1
I64_MIN = -(1 << 63)


def to_i64(v: int) -> int:
    v &= MASK64
    return v - (1 << 64) if v >= (1 << 63) else v


def insertion_sort(xs: list[int]) -> None:
    for i in range(1, len(xs)):
        key = xs[i]
        j = i - 1
        while j >= 0 and xs[j] > key:
            xs[j + 1] = xs[j]
            j -= 1
        xs[j + 1] = key


def quick_sort(xs: list[int], lo: int, hi: int) -> None:
    if lo >= hi:
        return
    pivot = xs[lo + (hi - lo) // 2]
    i = lo - 1
    j = hi + 1
    while True:
        i += 1
        while xs[i] < pivot:
            i += 1
        j -= 1
        while xs[j] > pivot:
            j -= 1
        if i >= j:
            break
        xs[i], xs[j] = xs[j], xs[i]
    quick_sort(xs, lo, j)
    quick_sort(xs, j + 1, hi)


def is_sorted(xs: list[int]) -> bool:
    for i in range(1, len(xs)):
        if xs[i - 1] > xs[i]:
            return False
    return True


def array_sum_wrap(xs: list[int]) -> int:
    s = 0
    for v in xs:
        s = to_i64(s + v)
    return s


def array_xor(xs: list[int]) -> int:
    x = 0
    for v in xs:
        x ^= v
    return x


def verify_cases() -> bool:
    ok = True

    small = [5, 3, 8, 1, 9, 2, 7, 4, 6, 0]
    s1, x1 = array_sum_wrap(small), array_xor(small)
    insertion_sort(small)
    if not is_sorted(small) or array_sum_wrap(small) != s1 or array_xor(small) != x1 or small[0] != 0 or small[9] != 9:
        ok = False

    edge = [0, -1, 1, I64_MAX, I64_MIN, -42, 42, -1000000, 1000000, 0]
    s2, x2 = array_sum_wrap(edge), array_xor(edge)
    quick_sort(edge, 0, 9)
    if not is_sorted(edge) or array_sum_wrap(edge) != s2 or array_xor(edge) != x2 or edge[0] != I64_MIN or edge[9] != I64_MAX:
        ok = False

    rev = [2000 - i for i in range(2000)]
    s3, x3 = array_sum_wrap(rev), array_xor(rev)
    quick_sort(rev, 0, 1999)
    if not is_sorted(rev) or array_sum_wrap(rev) != s3 or array_xor(rev) != x3 or rev[0] != 1 or rev[1999] != 2000:
        ok = False

    quick_sort(rev, 0, 1999)
    if not is_sorted(rev) or rev[0] != 1 or rev[1999] != 2000:
        ok = False

    dup = [777] * 2000
    quick_sort(dup, 0, 1999)
    if not is_sorted(dup) or dup[0] != 777 or dup[1999] != 777:
        ok = False

    return ok


def main() -> None:
    edge_ok = verify_cases()
    arr = [0] * 10000
    seed = 123456789
    checksum = 0
    all_sorted = edge_ok

    for _round in range(40):
        sum_before = 0
        xor_before = 0
        for i in range(10000):
            seed = (seed * 1103515245 + 12345) % 2147483648
            val = (seed % 2000001) - 1000000
            arr[i] = val
            sum_before = to_i64(sum_before + val)
            xor_before ^= val
        quick_sort(arr, 0, 9999)
        if not is_sorted(arr) or array_sum_wrap(arr) != sum_before or array_xor(arr) != xor_before:
            all_sorted = False
        checksum = to_i64(checksum + arr[0] + arr[5000] + arr[9999])

    print(f"edge_cases_ok: {'true' if edge_ok else 'false'}")
    print(f"all_sorted_ok: {'true' if all_sorted else 'false'}")
    print(f"checksum: {checksum}")
    if not edge_ok or not all_sorted:
        sys.exit(1)


if __name__ == "__main__":
    main()
