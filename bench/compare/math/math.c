#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static int64_t is_prime(int64_t n) {
    if (n < 2) return 0;
    if (n == 2) return 1;
    if (n % 2 == 0) return 0;
    int64_t d = 3;
    while (d * d <= n) {
        if (n % d == 0) return 0;
        d += 2;
    }
    return 1;
}

static int64_t bench_primes(int64_t limit) {
    int64_t count = 0;
    for (int64_t n = 2; n <= limit; n++) {
        if (is_prime(n) == 1) count += 1;
    }
    return count;
}

static int64_t fib(int64_t n) {
    if (n <= 1) return n;
    return fib(n - 1) + fib(n - 2);
}

static int64_t collatz_steps(int64_t start) {
    int64_t n = start;
    int64_t steps = 0;
    while (n > 1) {
        if (n % 2 == 0) n = n / 2;
        else n = 3 * n + 1;
        steps += 1;
    }
    return steps;
}

static int64_t bench_collatz(int64_t limit) {
    int64_t total = 0;
    for (int64_t i = 1; i <= limit; i++) {
        total += collatz_steps(i);
    }
    return total;
}

static int64_t gcd(int64_t a, int64_t b) {
    while (b != 0) {
        int64_t t = a % b;
        a = b;
        b = t;
    }
    return a;
}

static int64_t bench_gcd(int64_t n) {
    int64_t total = 0;
    for (int64_t i = 1; i <= n; i++) {
        for (int64_t j = 1; j <= n; j++) {
            total += gcd(i, j);
        }
    }
    return total;
}

static int64_t mod_pow(int64_t base_in, int64_t exp_in, int64_t mod_val) {
    int64_t result = 1;
    int64_t base = base_in % mod_val;
    int64_t exp = exp_in;
    while (exp > 0) {
        if (exp % 2 == 1) result = (result * base) % mod_val;
        base = (base * base) % mod_val;
        exp = exp / 2;
    }
    return result;
}

static int64_t bench_mod_pow(int64_t count) {
    int64_t mod_val = 1000000007;
    int64_t total = 0;
    for (int64_t i = 1; i <= count; i++) {
        total = (total + mod_pow(i + 2, i + 10, mod_val)) % mod_val;
    }
    return total;
}

static int64_t parse_arg(int argc, char **argv, int idx, int64_t fallback) {
    if (argc <= idx) return fallback;
    char *end = NULL;
    long long v = strtoll(argv[idx], &end, 10);
    if (end == argv[idx] || *end != '\0') return fallback;
    return (int64_t)v;
}

int main(int argc, char **argv) {
    int64_t primes_limit = parse_arg(argc, argv, 1, 200000);
    int64_t fib_n = parse_arg(argc, argv, 2, 34);
    int64_t collatz_limit = parse_arg(argc, argv, 3, 200000);
    int64_t gcd_n = parse_arg(argc, argv, 4, 600);
    int64_t mod_pow_count = parse_arg(argc, argv, 5, 300000);

    int64_t r1 = bench_primes(primes_limit);
    int64_t r2 = fib(fib_n);
    int64_t r3 = bench_collatz(collatz_limit);
    int64_t r4 = bench_gcd(gcd_n);
    int64_t r5 = bench_mod_pow(mod_pow_count);

    printf("primes(%" PRId64 "): %" PRId64 "\n", primes_limit, r1);
    printf("fib(%" PRId64 "): %" PRId64 "\n", fib_n, r2);
    printf("collatz(%" PRId64 "): %" PRId64 "\n", collatz_limit, r3);
    printf("gcd_sum(%" PRId64 "): %" PRId64 "\n", gcd_n, r4);
    printf("mod_pow(%" PRId64 "): %" PRId64 "\n", mod_pow_count, r5);
    printf("checksum: %" PRId64 "\n", r1 + r2 + r3 + r4 + r5);
    return 0;
}
