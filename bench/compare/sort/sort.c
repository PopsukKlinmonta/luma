#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

static void insertion_sort(int64_t *xs, int64_t len) {
    for (int64_t i = 1; i < len; i++) {
        int64_t key = xs[i];
        int64_t j = i - 1;
        while (j >= 0 && xs[j] > key) {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
    }
}

static void quick_sort(int64_t *xs, int64_t lo, int64_t hi) {
    if (lo >= hi) return;
    int64_t pivot = xs[lo + (hi - lo) / 2];
    int64_t i = lo - 1;
    int64_t j = hi + 1;
    for (;;) {
        do { i += 1; } while (xs[i] < pivot);
        do { j -= 1; } while (xs[j] > pivot);
        if (i >= j) break;
        int64_t tmp = xs[i];
        xs[i] = xs[j];
        xs[j] = tmp;
    }
    quick_sort(xs, lo, j);
    quick_sort(xs, j + 1, hi);
}

static bool is_sorted(const int64_t *xs, int64_t len) {
    for (int64_t i = 1; i < len; i++) {
        if (xs[i - 1] > xs[i]) return false;
    }
    return true;
}

static uint64_t array_sum_wrap(const int64_t *xs, int64_t len) {
    uint64_t s = 0;
    for (int64_t i = 0; i < len; i++) s += (uint64_t)xs[i];
    return s;
}

static uint64_t array_xor(const int64_t *xs, int64_t len) {
    uint64_t x = 0;
    for (int64_t i = 0; i < len; i++) x ^= (uint64_t)xs[i];
    return x;
}

static bool verify_cases(void) {
    bool ok = true;

    int64_t small[10] = {5, 3, 8, 1, 9, 2, 7, 4, 6, 0};
    uint64_t s1 = array_sum_wrap(small, 10), x1 = array_xor(small, 10);
    insertion_sort(small, 10);
    if (!is_sorted(small, 10) || array_sum_wrap(small, 10) != s1 || array_xor(small, 10) != x1 || small[0] != 0 || small[9] != 9)
        ok = false;

    int64_t edge[10] = {0, -1, 1, INT64_MAX, INT64_MIN, -42, 42, -1000000, 1000000, 0};
    uint64_t s2 = array_sum_wrap(edge, 10), x2 = array_xor(edge, 10);
    quick_sort(edge, 0, 9);
    if (!is_sorted(edge, 10) || array_sum_wrap(edge, 10) != s2 || array_xor(edge, 10) != x2 || edge[0] != INT64_MIN || edge[9] != INT64_MAX)
        ok = false;

    int64_t rev[2000];
    for (int64_t i = 0; i < 2000; i++) rev[i] = 2000 - i;
    uint64_t s3 = array_sum_wrap(rev, 2000), x3 = array_xor(rev, 2000);
    quick_sort(rev, 0, 1999);
    if (!is_sorted(rev, 2000) || array_sum_wrap(rev, 2000) != s3 || array_xor(rev, 2000) != x3 || rev[0] != 1 || rev[1999] != 2000)
        ok = false;

    quick_sort(rev, 0, 1999);
    if (!is_sorted(rev, 2000) || rev[0] != 1 || rev[1999] != 2000)
        ok = false;

    int64_t dup[2000];
    for (int64_t i = 0; i < 2000; i++) dup[i] = 777;
    quick_sort(dup, 0, 1999);
    if (!is_sorted(dup, 2000) || dup[0] != 777 || dup[1999] != 777)
        ok = false;

    return ok;
}

int main(void) {
    bool edge_ok = verify_cases();
    int64_t arr[10000];
    int64_t seed = 123456789;
    uint64_t checksum = 0;
    bool all_sorted = edge_ok;

    for (int round = 0; round < 40; round++) {
        uint64_t sum_before = 0, xor_before = 0;
        for (int64_t i = 0; i < 10000; i++) {
            seed = (seed * 1103515245 + 12345) % 2147483648LL;
            int64_t val = (seed % 2000001) - 1000000;
            arr[i] = val;
            sum_before += (uint64_t)val;
            xor_before ^= (uint64_t)val;
        }
        quick_sort(arr, 0, 9999);
        if (!is_sorted(arr, 10000) || array_sum_wrap(arr, 10000) != sum_before || array_xor(arr, 10000) != xor_before)
            all_sorted = false;
        checksum += (uint64_t)arr[0] + (uint64_t)arr[5000] + (uint64_t)arr[9999];
    }

    printf("edge_cases_ok: %s\n", edge_ok ? "true" : "false");
    printf("all_sorted_ok: %s\n", all_sorted ? "true" : "false");
    printf("checksum: %" PRId64 "\n", (int64_t)checksum);
    return (edge_ok && all_sorted) ? 0 : 1;
}
