// Included in the same correctness and timing harness as quick_sort.
#include <stdint.h>
#include <string.h>

static void radix_sort(int64_t *xs, int64_t *scratch, int n) {
    int64_t low = xs[0], high = xs[0];
    for (int i = 1; i < n; ++i) {
        if (xs[i] < low) low = xs[i];
        if (xs[i] > high) high = xs[i];
    }
    uint64_t span = (uint64_t)high - (uint64_t)low;
    int64_t *src = xs, *dst = scratch;
    for (int shift = 0; shift < 64 && (span >> shift); shift += 8) {
        size_t counts[256] = {0}, offset = 0;
        for (int i = 0; i < n; ++i)
            ++counts[(((uint64_t)src[i] - (uint64_t)low) >> shift) & 255];
        for (int i = 0; i < 256; ++i) {
            size_t count = counts[i];
            counts[i] = offset;
            offset += count;
        }
        for (int i = 0; i < n; ++i) {
            size_t digit = (((uint64_t)src[i] - (uint64_t)low) >> shift) & 255;
            dst[counts[digit]++] = src[i];
        }
        int64_t *tmp = src;
        src = dst;
        dst = tmp;
    }
    if (src != xs) memcpy(xs, src, n * sizeof(*xs));
}
