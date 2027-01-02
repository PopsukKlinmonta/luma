// Define N and K to specialize the fixed workload, or pass length and factor at run time.
#include <inttypes.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef GUARDED
#include <immintrin.h>
#endif

static inline int64_t add(int64_t a, int64_t b) {
    int64_t out;
    if (__builtin_add_overflow(a, b, &out))
        exit(101);
    return out;
}

static int64_t sum(const int64_t *p, size_t n) {
    int64_t result = 0;
#ifdef GUARDED
    if (n >= 128 && n <= (1ULL << 30)) {
        // A 32-bit signed value plus 2^31 fits in 32 unsigned bits.
        // This range and the length bound prove every accepted prefix fits.
        const __m256i bias = _mm256_set1_epi64x(1LL << 31);
        const __m256i high = _mm256_set1_epi64x(-4294967296LL);
        __m256i accepted = _mm256_setzero_si256();
        while (n >= 64) {
            __m256i block = _mm256_setzero_si256();
            __m256i bits = _mm256_setzero_si256();
#pragma GCC unroll 16
            for (int i = 0; i < 64; i += 4) {
                __m256i x = _mm256_loadu_si256((const __m256i *)(p + i));
                block = _mm256_add_epi64(block, x);
                bits = _mm256_or_si256(bits, _mm256_add_epi64(x, bias));
            }
            if (!_mm256_testz_si256(bits, high))
                break;
            accepted = _mm256_add_epi64(accepted, block);
            p += 64;
            n -= 64;
        }
        __m128i halves = _mm_add_epi64(_mm256_castsi256_si128(accepted),
                                       _mm256_extracti128_si256(accepted, 1));
        result = _mm_cvtsi128_si64(halves) + _mm_extract_epi64(halves, 1);
    }
#endif
    // Restart at the first unproven block and preserve addition order.
    for (size_t i = 0; i < n; ++i)
        result = add(result, p[i]);
    return result;
}

#ifdef TEST_SUM
static int64_t ordered_ref(const int64_t *p, size_t n) {
    int64_t result = 0;
    for (size_t i = 0; i < n; ++i)
        result = add(result, p[i]);
    return result;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s <wide_and_tail|overflow_before_cancellation|underflow_in_tail>\n",
                argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "wide_and_tail") == 0) {
        if (sum(NULL, 0) != 0) {
            fprintf(stderr, "sum(empty) != 0\n");
            return 1;
        }
        int64_t values[193];
        for (size_t i = 0; i < 193; ++i)
            values[i] = (int64_t)INT32_MIN;
        values[37] = INT32_MAX;
        values[97] = 8888888888LL;
        values[192] = -8888888888LL;
        int64_t got = sum(values, 193);
        int64_t want = ordered_ref(values, 193);
        if (got != want) {
            fprintf(stderr, "wide_and_tail mismatch: got %" PRId64 ", want %" PRId64 "\n",
                    got, want);
            return 1;
        }
        return 0;
    }
    if (strcmp(argv[1], "overflow_before_cancellation") == 0) {
        int64_t values[192] = {0};
        values[63] = 1;
        values[64] = INT64_MAX;
        values[65] = -1;
        volatile int64_t r = sum(values, 192);
        (void)r;
        fprintf(stderr, "expected overflow in overflow_before_cancellation\n");
        return 0;
    }
    if (strcmp(argv[1], "underflow_in_tail") == 0) {
        int64_t values[129] = {0};
        values[127] = -1;
        values[128] = INT64_MIN;
        volatile int64_t r = sum(values, 129);
        (void)r;
        fprintf(stderr, "expected overflow in underflow_in_tail\n");
        return 0;
    }
    fprintf(stderr, "unknown test case: %s\n", argv[1]);
    return 2;
}
#else
int main(int argc, char **argv) {
#ifdef N
    const size_t n = N;
#else
    if (argc != 3) return 2;
    const size_t n = strtoul(argv[1], NULL, 10);
    const int64_t k = strtoll(argv[2], NULL, 10);
    if (n < 2 || n > (1 << 24) || k < 1 || k > 10000000000LL) return 2;
#endif
    int64_t *values = malloc(n * sizeof(*values));
    if (!values) return 1;
    for (size_t i = 0; i < n; ++i) {
#ifdef N
        const int64_t value = K;
#else
        const int64_t value = k ^ (int64_t)(i & 255);
#endif
        values[i] = ((int64_t)(i & 1) * 2 - 1) * value;
    }
    values[n - 1] = 0;
    int64_t total = 0;
    for (size_t i = 0; i < 16 * 1024 * 1024 / n; ++i) {
        values[0] = i & 1;
        total = add(total, sum(values, n));
    }
    printf("%" PRId64 "\n", total);
    free(values);
    return 0;
}
#endif
