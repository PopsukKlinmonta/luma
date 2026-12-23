#include <inttypes.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int get_num_cpus(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return (n > 0 && n <= 128) ? (int)n : 1;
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
    for (int t = 1; t < nthreads; t++) pthread_create(&tids[t], NULL, sum_worker, &ctx);
    sum_worker(&ctx);
    for (int t = 1; t < nthreads; t++) pthread_join(tids[t], NULL);
    return atomic_load(&ctx.total);
}

static int64_t fib_seq(int64_t n) {
    if (n <= 1) return n;
    return fib_seq(n - 1) + fib_seq(n - 2);
}

struct fib_arg {
    int64_t n;
    int depth;
    int64_t res;
};

static void *fib_worker(void *arg) {
    struct fib_arg *fa = (struct fib_arg *)arg;
    if (fa->n <= 22 || fa->depth <= 0) {
        fa->res = fib_seq(fa->n);
        return NULL;
    }
    struct fib_arg left = {fa->n - 1, fa->depth - 1, 0};
    struct fib_arg right = {fa->n - 2, fa->depth - 1, 0};
    pthread_t tid;
    pthread_create(&tid, NULL, fib_worker, &left);
    fib_worker(&right);
    pthread_join(tid, NULL);
    fa->res = left.res + right.res;
    return NULL;
}

static int64_t fib_par(int64_t n) {
    struct fib_arg root = {n, 5, 0};
    fib_worker(&root);
    return root.res;
}

int main(void) {
    int64_t r1 = run_parallel(2, 200000, 1024, 0);
    int64_t r2 = fib_par(34);
    int64_t r3 = run_parallel(1, 200000, 1024, 1);
    int64_t r4 = run_parallel(1, 600, 4, 2);
    int64_t r5 = run_parallel(1, 300000, 2048, 3) % 1000000007;

    printf("primes(200000): %" PRId64 "\n", r1);
    printf("fib(34): %" PRId64 "\n", r2);
    printf("collatz(200000): %" PRId64 "\n", r3);
    printf("gcd_sum(600): %" PRId64 "\n", r4);
    printf("mod_pow(300000): %" PRId64 "\n", r5);
    printf("checksum: %" PRId64 "\n", r1 + r2 + r3 + r4 + r5);
    return 0;
}
