#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <inttypes.h>
#include <pthread.h>
#ifdef __linux__
#include <sched.h>
#include <sys/syscall.h>
#endif
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const int64_t FIB_SEQ_CUTOFF = 25;
static const int64_t GCD_CHUNK = 1;

static int get_num_cpus(void) {
    long n = 0;
#ifdef __linux__
#ifdef CPU_COUNT
    cpu_set_t set;
    CPU_ZERO(&set);
    if (sched_getaffinity(0, sizeof(set), &set) == 0) {
        n = CPU_COUNT(&set);
    }
#elif defined(SYS_sched_getaffinity)
    unsigned long mask[16] = {0};
    long bytes = syscall(SYS_sched_getaffinity, 0, sizeof(mask), mask);
    if (bytes > 0) {
        long words = bytes / (long)sizeof(mask[0]);
        if (words > (long)(sizeof(mask) / sizeof(mask[0]))) {
            words = (long)(sizeof(mask) / sizeof(mask[0]));
        }
        for (long i = 0; i < words; i++) {
            n += __builtin_popcountl(mask[i]);
        }
    }
#endif
#endif
    if (n <= 0) {
        n = sysconf(_SC_NPROCESSORS_ONLN);
    }
    if (n <= 0) return 1;
    if (n > 128) return 128;
    return (int)n;
}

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

static int64_t gcd(int64_t a, int64_t b) {
    while (b != 0) {
        int64_t t = a % b;
        a = b;
        b = t;
    }
    return a;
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

struct sum_ctx {
    _Atomic int64_t next;
    _Atomic int64_t total;
    int64_t end_incl;
    int64_t chunk;
    int mode; // 0=primes, 1=collatz, 2=gcd, 3=mod_pow
};

static void *sum_worker(void *arg) {
    struct sum_ctx *ctx = (struct sum_ctx *)arg;
    const int64_t mod_val = 1000000007;
    int64_t local = 0;
    for (;;) {
        int64_t lo = atomic_fetch_add_explicit(&ctx->next, ctx->chunk, memory_order_relaxed);
        if (lo > ctx->end_incl) break;
        int64_t hi = lo + ctx->chunk - 1;
        if (hi > ctx->end_incl) hi = ctx->end_incl;
        if (ctx->mode == 0) {
            for (int64_t n = lo; n <= hi; n++) {
                if (is_prime(n) == 1) local += 1;
            }
        } else if (ctx->mode == 1) {
            for (int64_t i = lo; i <= hi; i++) local += collatz_steps(i);
        } else if (ctx->mode == 2) {
            for (int64_t i = lo; i <= hi; i++) {
                for (int64_t j = 1; j <= ctx->end_incl; j++) local += gcd(i, j);
            }
        } else {
            for (int64_t i = lo; i <= hi; i++) {
                local = (local + mod_pow(i + 2, i + 10, mod_val)) % mod_val;
            }
        }
    }
    atomic_fetch_add_explicit(&ctx->total, local, memory_order_relaxed);
    return NULL;
}

static int64_t run_parallel(int64_t start, int64_t end_incl, int64_t chunk, int mode) {
    int nthreads = get_num_cpus();
    struct sum_ctx ctx;
    atomic_init(&ctx.next, start);
    atomic_init(&ctx.total, 0);
    ctx.end_incl = end_incl;
    ctx.chunk = chunk;
    ctx.mode = mode;

    pthread_t tids[128];
    int started = 0;
    int warned = 0;
    for (int t = 1; t < nthreads; t++) {
        int rc = pthread_create(&tids[started], NULL, sum_worker, &ctx);
        if (rc == 0) {
            started++;
        } else if (!warned) {
            fprintf(stderr, "warning: pthread_create failed (%s); running with %d thread(s)\n",
                    strerror(rc), started + 1);
            warned = 1;
        }
    }
    sum_worker(&ctx);
    for (int t = 0; t < started; t++) pthread_join(tids[t], NULL);
    return atomic_load(&ctx.total);
}

static int64_t fib_seq(int64_t n) {
    if (n <= 1) return n;
    return fib_seq(n - 1) + fib_seq(n - 2);
}

struct fib_arg {
    int64_t n;
    int64_t res;
};

static _Atomic int g_fib_warned = 0;

static void *fib_worker(void *arg) {
    struct fib_arg *fa = (struct fib_arg *)arg;
    if (fa->n <= FIB_SEQ_CUTOFF) {
        fa->res = fib_seq(fa->n);
        return NULL;
    }
    struct fib_arg left = {fa->n - 1, 0};
    struct fib_arg right = {fa->n - 2, 0};
    pthread_t tid;
    int rc = pthread_create(&tid, NULL, fib_worker, &left);
    if (rc == 0) {
        fib_worker(&right);
        pthread_join(tid, NULL);
    } else {
        if (atomic_exchange_explicit(&g_fib_warned, 1, memory_order_relaxed) == 0) {
            fprintf(stderr, "warning: pthread_create failed in fib (%s); falling back to current thread\n",
                    strerror(rc));
        }
        fib_worker(&left);
        fib_worker(&right);
    }
    fa->res = left.res + right.res;
    return NULL;
}

static int64_t fib_par(int64_t n) {
    struct fib_arg root = {n, 0};
    fib_worker(&root);
    return root.res;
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

    int64_t r1 = run_parallel(2, primes_limit, 1024, 0);
    int64_t r2 = fib_par(fib_n);
    int64_t r3 = run_parallel(1, collatz_limit, 1024, 1);
    int64_t r4 = run_parallel(1, gcd_n, GCD_CHUNK, 2);
    int64_t r5 = run_parallel(1, mod_pow_count, 2048, 3) % 1000000007;

    printf("primes(%" PRId64 "): %" PRId64 "\n", primes_limit, r1);
    printf("fib(%" PRId64 "): %" PRId64 "\n", fib_n, r2);
    printf("collatz(%" PRId64 "): %" PRId64 "\n", collatz_limit, r3);
    printf("gcd_sum(%" PRId64 "): %" PRId64 "\n", gcd_n, r4);
    printf("mod_pow(%" PRId64 "): %" PRId64 "\n", mod_pow_count, r5);
    printf("checksum: %" PRId64 "\n", r1 + r2 + r3 + r4 + r5);
    return 0;
}
