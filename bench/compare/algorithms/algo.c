#include <stdint.h>
#include <stdio.h>
#include <string.h>

static int64_t sieve_round(uint8_t *comp, int64_t limit) {
    for (int64_t i = 0; i <= limit; i++) {
        comp[i] = 0;
    }
    int64_t p = 2;
    while (p * p <= limit) {
        if (comp[p] == 0) {
            int64_t m = p * p;
            while (m <= limit) {
                comp[m] = 1;
                m += p;
            }
        }
        p += 1;
    }
    int64_t count = 0;
    for (int64_t i = 2; i <= limit; i++) {
        if (comp[i] == 0) {
            count += 1;
        }
    }
    return count;
}

static int64_t bench_sieve(int64_t rounds) {
    uint8_t comp[60001];
    int64_t total = 0;
    for (int64_t r = 0; r < rounds; r++) {
        total += sieve_round(comp, 60000);
    }
    return total;
}

static int64_t bsearch_arr(const int64_t *xs, int64_t len, int64_t target) {
    int64_t lo = 0;
    int64_t hi = len - 1;
    while (lo <= hi) {
        int64_t mid = lo + (hi - lo) / 2;
        int64_t v = xs[mid];
        if (v == target) {
            return mid;
        }
        if (v < target) {
            lo = mid + 1;
        } else {
            hi = mid - 1;
        }
    }
    return -1;
}

static int64_t bench_bsearch(int64_t queries) {
    int64_t sorted[16384];
    for (int64_t i = 0; i < 16384; i++) {
        sorted[i] = i * 3 + 7;
    }
    uint64_t seed = 987654321ULL;
    int64_t sum_idx = 0;
    for (int64_t q = 0; q < queries; q++) {
        seed = (seed * 1103515245ULL + 12345ULL) & 0x7FFFFFFFULL;
        int64_t target = (int64_t)(seed % 50000ULL);
        int64_t idx = bsearch_arr(sorted, 16384, target);
        if (idx >= 0) {
            sum_idx += idx;
        }
    }
    return sum_idx;
}

static int64_t bench_splitmix(int64_t iters) {
    uint64_t state = 0x123456789ABCDEF0ULL;
    uint64_t acc = 0;
    for (int64_t i = 0; i < iters; i++) {
        state += 0x9E3779B97F4A7C15ULL;
        uint64_t z = state;
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
        z = z ^ (z >> 31);
        acc ^= z;
    }
    return (int64_t)(acc & 0x7FFFFFFFULL);
}

static int64_t matmul_once(const int64_t *a, const int64_t *b, int64_t *c, int64_t n) {
    int64_t total_cells = n * n;
    for (int64_t idx = 0; idx < total_cells; idx++) {
        c[idx] = 0;
    }
    for (int64_t i = 0; i < n; i++) {
        int64_t row_off = i * n;
        for (int64_t k = 0; k < n; k++) {
            uint64_t aik = (uint64_t)a[row_off + k];
            int64_t b_off = k * n;
            for (int64_t j = 0; j < n; j++) {
                c[row_off + j] = (int64_t)((uint64_t)c[row_off + j] + aik * (uint64_t)b[b_off + j]);
            }
        }
    }
    uint64_t trace = 0;
    for (int64_t i = 0; i < n; i++) {
        trace += (uint64_t)c[i * n + i];
    }
    return (int64_t)((trace + (uint64_t)c[0] + (uint64_t)c[total_cells - 1]) & 0x7FFFFFFFULL);
}

static int64_t bench_matmul(int64_t rounds) {
    const int64_t n = 64;
    int64_t a[4096], b[4096], c[4096];
    for (int64_t i = 0; i < n; i++) {
        for (int64_t j = 0; j < n; j++) {
            a[i * n + j] = ((i * 7 + j * 13 + 5) % 97) - 48;
            b[i * n + j] = ((i * 11 + j * 3 + 17) % 89) - 44;
        }
    }
    uint64_t total = 0;
    for (int64_t r = 0; r < rounds; r++) {
        total = (total + (uint64_t)matmul_once(a, b, c, n)) & 0x7FFFFFFFULL;
        a[r] = (int64_t)((uint64_t)a[r] + 1ULL);
    }
    return (int64_t)total;
}

int main(void) {
    int64_t r1 = bench_sieve(20);
    int64_t r2 = bench_bsearch(400000);
    int64_t r3 = bench_splitmix(4000000);
    int64_t r4 = bench_matmul(6);
    int64_t checksum = (int64_t)(((uint64_t)r1 + (uint64_t)r2 + (uint64_t)r3 + (uint64_t)r4) & 0x7FFFFFFFULL);

    printf("sieve(20x60k): %lld\n", (long long)r1);
    printf("bsearch(400k): %lld\n", (long long)r2);
    printf("splitmix(4M): %lld\n", (long long)r3);
    printf("matmul(6x64x64): %lld\n", (long long)r4);
    printf("checksum: %lld\n", (long long)checksum);
    return 0;
}
