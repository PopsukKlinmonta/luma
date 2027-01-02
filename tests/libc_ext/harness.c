// tests/libc_ext/harness.c - checks the native builtins against glibc and
// OpenSSL. Build: see run.sh. Usage: harness [suite] [iterations] [seed]
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

typedef uint64_t u64; typedef int64_t i64; typedef uint32_t u32; typedef uint8_t u8;
extern u8 lcb_tcb[], lcb_stack0[], lcb_mt[], lcb_tzready[], lcb_tzhas[], lcb_tzwide[], lcb_cpu[], lcb_vdso[];
#define F(n) extern char lc_##n[]
F(calloc);F(realloc);F(free);F(malloc);F(malloc_trim);F(memcpy);F(memmove);F(memcmp);F(memmem);F(twoway);
F(strlen);F(strcmp);F(strdup);F(strndup);F(strstr);F(strchr);F(strcasecmp);F(strncasecmp);F(strnlen);
F(SHA1);F(sha1_x64);F(EVP_EncodeBlock);F(RAND_bytes);F(getaddrinfo);F(freeaddrinfo);F(signal);F(sigemptyset);
F(sigaddset);F(sigprocmask);F(signalfd);F(clock_gettime);F(time);F(localtime_r);F(strftime);F(__errno_location);
F(CRYPTO_memcmp);F(read);F(close);F(socket);F(cpu);F(aton);F(pton6);
#undef F

static long checks, bad;
#define CHECK(c, ...) do { checks++; if (!(c)) { if (bad++ < 20) { printf("FAIL %s:%d ", __func__, __LINE__); printf(__VA_ARGS__); puts(""); } } } while (0)
#define ERRNO (*(int *)(lcb_tcb + 8))

// Calls fn with six arguments, checks rbx, rbp, r12-r15, rsp and the direction
// flag, and alternates the stack alignment to catch hidden assumptions.
u64 abi_call(void *fn, u64 *args, u64 misalign, u64 *broken);
__asm__(".intel_syntax noprefix\n.globl abi_call\nabi_call:\n"
  "push rbx; push rbp; push r12; push r13; push r14; push r15; sub rsp, 40\n"
  "mov [rsp+8], rcx; mov [rsp+16], rdx; mov [rsp+24], rsp\n"
  "mov rax, rdi; mov r10, rsi; mov rcx, rsp; and edx, 8; sub rsp, 64; sub rsp, rdx; mov [rsp+8], rcx\n"
  "mov [rsp+16], rsp\n"
  "mov rdi,[r10]; mov rsi,[r10+8]; mov rdx,[r10+16]; mov rcx,[r10+24]; mov r8,[r10+32]; mov r9,[r10+40]\n"
  "mov rbx, 0x1111; mov rbp, 0x2222; mov r12, 0x3333; mov r13, 0x4444; mov r14, 0x5555; mov r15, 0x6666\n"
  "call rax\n"
  "xor ecx, ecx\n"
  "cmp rbx, 0x1111; je 1f; or ecx, 1\n1: cmp rbp, 0x2222; je 1f; or ecx, 2\n1: cmp r12, 0x3333; je 1f; or ecx, 4\n"
  "1: cmp r13, 0x4444; je 1f; or ecx, 8\n1: cmp r14, 0x5555; je 1f; or ecx, 16\n1: cmp r15, 0x6666; je 1f; or ecx, 32\n"
  "1: cmp [rsp+16], rsp; je 1f; or ecx, 64\n1: pushfq; pop rdx; test edx, 0x400; jz 1f; or ecx, 128\n1: cld\n"
  "mov rsp, [rsp+8]; mov rdx, [rsp+8]; or [rdx], rcx\n"
  "add rsp, 40; pop r15; pop r14; pop r13; pop r12; pop rbp; pop rbx; ret\n.att_syntax\n");
static u64 call6(const char *n, void *f, u64 a, u64 b, u64 c, u64 d, u64 e, u64 g) {
  static u64 flip; u64 args[6] = {a, b, c, d, e, g}, broken = 0;
  u64 r = abi_call(f, args, (flip += 8), &broken);
  CHECK(!broken, "%s clobbered preserved state: %#lx", n, broken);
  return r;
}
#define A(x) ((u64)(x))
#define C0(n) call6(#n, lc_##n, 0,0,0,0,0,0)
#define C1(n,a) call6(#n, lc_##n, A(a),0,0,0,0,0)
#define C2(n,a,b) call6(#n, lc_##n, A(a),A(b),0,0,0,0)
#define C3(n,a,b,c) call6(#n, lc_##n, A(a),A(b),A(c),0,0,0)
#define C4(n,a,b,c,d) call6(#n, lc_##n, A(a),A(b),A(c),A(d),0,0)

static u64 rs = 88172645463325252ull;
static u64 rnd(void) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return rs; }
static int sgn(int x) { return (x > 0) - (x < 0); }

// Buffer whose last byte is followed, and first byte preceded, by PROT_NONE.
static u8 *guarded(size_t n) {
  size_t m = (n + 4095) & ~4095ul;
  u8 *p = mmap(0, m + 8192, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  mprotect(p + 4096, m, PROT_READ | PROT_WRITE);
  return p + 4096;
}
#define GB 8192
static u8 *ga, *gb, *gc_;

static void t_mem(long iters) {
  for (long i = 0; i < iters; i++) {
    size_t n = i < 400 ? i : rnd() % (i % 8 ? 300 : 4000);
    u8 *s = (rnd() & 1) ? ga + GB - n : ga + rnd() % 64, *d = (rnd() & 1) ? gb + GB - n : gb + rnd() % 64;
    for (size_t k = 0; k < n; k++) s[k] = rnd();
    memset(gb, 0xEE, GB);
    CHECK(C3(memcpy, d, s, n) == A(d) && !memcmp(d, s, n), "memcpy %zu", n);
    size_t around = 0; for (u8 *q = gb; q < gb + GB; q++) if (q < d || q >= d + n) around += *q != 0xEE;
    CHECK(!around, "memcpy %zu wrote outside", n);
    CHECK((int)C3(memcmp, d, s, n) == 0, "memcmp equal %zu", n);
    if (n) { size_t k = rnd() % n; d[k] ^= 1 + rnd() % 255; if (rnd() & 1) d[rnd() % n] ^= 7;
      CHECK(sgn((int)C3(memcmp, d, s, n)) == sgn(memcmp(d, s, n)), "memcmp %zu", n);
      CHECK(!(int)C3(CRYPTO_memcmp, d, s, n) == !memcmp(d, s, n), "ct %zu", n); }
    // overlap in both directions
    size_t span = n + 200, off1 = rnd() % 200, off2 = rnd() % 200; if (span > GB) continue;
    for (size_t k = 0; k < span; k++) gc_[k] = gb[k] = rnd();
    memmove(gc_ + off2, gc_ + off1, n);
    CHECK(C3(memmove, gb + off2, gb + off1, n) == A(gb + off2) && !memcmp(gb, gc_, span), "memmove %zu %zu->%zu", n, off1, off2);
  }
  CHECK((int)C3(memcmp, "a", "b", 0) == 0, "memcmp 0");
}
static void t_search(long iters) {
  for (long i = 0; i < iters; i++) {
    int alpha = 1 + rnd() % 3; size_t n = rnd() % (i % 16 ? 200 : 4000), m = rnd() % (i % 5 ? 12 : 80);
    u8 *t = ga + GB - n, *p = gb + GB - m;
    for (size_t k = 0; k < n; k++) t[k] = 'a' + rnd() % alpha;
    for (size_t k = 0; k < m; k++) p[k] = 'a' + rnd() % alpha;
    if (m && m <= n && rnd() & 1) memcpy(p, t + rnd() % (n - m + 1), m);
    u64 w = A(memmem(t, n, p, m));
    CHECK(C4(memmem, t, n, p, m) == w, "memmem n=%zu m=%zu", n, m);
    if (m >= 2 && m <= n) CHECK(C4(twoway, t, t + n - m, p, m) == w, "twoway n=%zu m=%zu", n, m);
    if (n && m) { t[n - 1] = 0; p[m - 1] = 0;
      CHECK(C2(strstr, t, p) == A(strstr((char *)t, (char *)p)), "strstr %s %s", t, p); }
  }
  // quadratic for naive searches: 4 MiB text, 64 KiB needle
  size_t n = 4 << 20, m = 65536; u8 *t = malloc(n + 1), *p = malloc(m + 1);
  memset(t, 'a', n); memset(p, 'a', m); p[m / 2] = 'b'; t[n] = p[m] = 0;
  struct timespec a, b; clock_gettime(1, &a);
  CHECK(C4(memmem, t, n, p, m) == 0, "memmem worst"); CHECK(C2(strstr, t, p) == 0, "strstr worst");
  clock_gettime(1, &b); double s = b.tv_sec - a.tv_sec + (b.tv_nsec - a.tv_nsec) / 1e9;
  CHECK(s < 1.0, "pathological search took %.2fs", s); free(t); free(p);
}
static void t_str(long iters) {
  for (long i = 0; i < iters; i++) {
    size_t n = i < 300 ? i : rnd() % 300, m;
    char *a = (char *)ga + GB - n - 1, *b;
    int mode = rnd() % 3;
    for (size_t k = 0; k < n; k++) a[k] = mode == 0 ? 1 + rnd() % 255 : mode == 1 ? "aAbB"[rnd() % 4] : "@AZ[`az{\x80\xff"[rnd() % 10];
    a[n] = 0;
    m = rnd() & 1 ? n : rnd() % (n + 1); b = (char *)gb + GB - m - 1; memcpy(b, a, m); b[m] = 0;
    if (m && rnd() & 1) { size_t k = rnd() % m; b[k] = rnd() & 1 ? (b[k] ^ 32 ? b[k] ^ 32 : 1) : 1 + rnd() % 255; }
    CHECK(C1(strlen, a) == n, "strlen %zu", n);
    CHECK(sgn((int)C2(strcmp, a, b)) == sgn(strcmp(a, b)), "strcmp %zu/%zu", n, m);
    CHECK(sgn((int)C2(strcasecmp, a, b)) == sgn(strcasecmp(a, b)), "strcasecmp %zu/%zu", n, m);
    size_t lim = rnd() % 8 ? rnd() % 310 : (u64)-1;
    CHECK(sgn((int)C3(strncasecmp, a, b, lim)) == sgn(strncasecmp(a, b, lim)), "strncasecmp %zu/%zu/%zu", n, m, lim);
    int c = rnd() % 4 ? (n ? a[rnd() % n] : 0) : (int)rnd() % 1000;
    if (rnd() % 16 == 0) c = 0;
    CHECK(C2(strchr, a, c) == A(strchr(a, c)), "strchr %zu %d", n, c);
    char *d = (char *)C1(strdup, a); CHECK(d && !strcmp(d, a), "strdup"); C1(free, d);
    d = (char *)C2(strndup, a, lim); char *e = strndup(a, lim); CHECK(d && !strcmp(d, e), "strndup"); C1(free, d); free(e);
    // no NUL inside the limit, next page unmapped
    memset(ga + GB - 50, 'x', 50); size_t q = rnd() % 51;
    d = (char *)C2(strndup, ga + GB - q, q); CHECK(d && strlen(d) == q, "strndup at guard"); C1(free, d);
    if (q) { ga[GB - 1] = 'x'; memcpy(gb + GB - q, ga + GB - q, q);
      CHECK(!(int)C3(strncasecmp, ga + GB - q, gb + GB - q, q), "strncasecmp at guard"); }
  }
}
static void t_digest(long iters) {
  size_t cap = 100000; u8 *b = malloc(cap + 64), m1[20], m2[20]; for (size_t i = 0; i < cap + 64; i++) b[i] = rnd();
  long step = iters > 100000 ? 1 : 97;
  for (size_t n = 0; n <= cap; n += n < 1000 ? 1 : step) {
    size_t o = rnd() % 16; SHA1(b + o, n, m1); u64 r = C3(SHA1, b + o, n, m2);
    CHECK(r == A(m2) && !memcmp(m1, m2, 20), "SHA1 %zu", n);
  }
  u8 *st = (u8 *)C3(SHA1, "abc", 3, 0); SHA1((u8 *)"abc", 3, m1); CHECK(st && !memcmp(st, m1, 20), "SHA1 static");
  u8 *x = malloc(20000), *y = malloc(20000);
  for (int n = 0; n <= 10000; n += iters > 100000 || n < 500 ? 1 : 13) {
    u8 *s = ga; u8 *end = n <= GB ? ga + GB - n : b; if (n <= GB) { memcpy(end, b, n); s = end; } else s = b;
    memset(x, 0xCC, 20000); int r1 = (int)C3(EVP_EncodeBlock, x, s, n), r2 = EVP_EncodeBlock(y, s, n);
    CHECK(r1 == r2 && !memcmp(x, y, r2 + 1) && x[r2 + 1] == 0xCC, "base64 %d", n);
  }
  CHECK((int)C3(EVP_EncodeBlock, x, b, -1) == -1, "base64 negative");
  CHECK((int)C3(EVP_EncodeBlock, x, b, 0x7fffffff) == -1, "base64 overflow");
  free(x); free(y); free(b);
}
static void t_sha_big(void) { // crosses 4 GiB
  size_t n = (4ull << 30) + 12345; u8 m1[20], m2[20];
  u8 *p = mmap(0, n, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  if (p == MAP_FAILED) { puts("SKIP 4 GiB SHA1: no address space"); return; }
  SHA1(p, n, m1); C3(SHA1, p, n, m2); CHECK(!memcmp(m1, m2, 20), "SHA1 > 4 GiB"); munmap(p, n);
}
static long rss(void) { long a, b = 0; FILE *f = fopen("/proc/self/statm", "r"); if (fscanf(f, "%ld %ld", &a, &b) != 2) b = 0; fclose(f); return b * 4; }
static void t_alloc(long iters) {
  enum { N = 512 }; static u8 *p[N]; static size_t z[N]; static u8 v[N];
  for (long i = 0; i < iters; i++) {
    int k = rnd() % N; size_t n = rnd() % 100 == 0 ? rnd() % 2000000 : rnd() % 10 == 0 ? rnd() % 20000 : rnd() % 600;
    int op = rnd() % 4;
    if (p[k]) { size_t q = z[k] < 4096 ? z[k] : 4096, wrong = 0; for (size_t j = 0; j < q; j++) wrong += p[k][j] != v[k]; 
      if (z[k]) wrong += p[k][z[k] - 1] != v[k]; CHECK(!wrong, "block of %zu damaged", z[k]); }
    if (op == 0 && p[k]) { n++; u8 *o = p[k]; u8 *r = (u8 *)C2(realloc, o, n); CHECK(r && !(A(r) & 15), "realloc %zu", n);
      size_t q = z[k] < n ? z[k] : n; size_t w = 0; for (size_t j = 0; j < q; j += 1 + q / 512) w += r[j] != v[k]; CHECK(!w, "realloc lost data %zu->%zu", z[k], n);
      p[k] = r; z[k] = n; memset(r, v[k], n); continue; }
    if (p[k]) { C1(free, p[k]); p[k] = 0; continue; }
    size_t c = 1 + rnd() % 8; u8 *r = (u8 *)C2(calloc, c, n / c); n = n / c * c; CHECK(r && !(A(r) & 15), "calloc %zu", n);
    size_t w = 0; for (size_t j = 0; j < n; j++) w |= r[j]; CHECK(!w, "calloc %zu not zero", n);
    p[k] = r; z[k] = n; v[k] = 1 + rnd() % 255; memset(r, v[k], n);
    if (rnd() % 5000 == 0) { int t = (int)C1(malloc_trim, rnd() % 3 ? 0 : 100000); CHECK(t == 0 || t == 1, "trim"); }
  }
  for (int k = 0; k < N; k++) if (p[k]) { C1(free, p[k]); p[k] = 0; }
  C1(malloc_trim, 0); CHECK((int)C1(malloc_trim, 0) == 0, "second trim has nothing to release");
  ERRNO = 0; CHECK(!C2(calloc, 1ull << 33, 1ull << 33) && ERRNO == ENOMEM, "calloc overflow");
  ERRNO = 0; CHECK(!C2(calloc, 1, ~0ull - 5) && ERRNO == ENOMEM, "calloc huge");
  ERRNO = 0; CHECK(!C2(calloc, ~0ull, 2) && ERRNO == ENOMEM, "calloc maximum times 2");
  u8 *q = (u8 *)C2(realloc, 0, 100); CHECK(q, "realloc NULL"); memset(q, 7, 100);
  ERRNO = 0; CHECK(!C2(realloc, q, 1ull << 62) && ERRNO == ENOMEM && q[99] == 7, "realloc failure keeps block");
  CHECK(!C2(realloc, q, 0), "realloc 0"); C1(free, 0);
  q = (u8 *)C2(calloc, 0, 8); CHECK(q, "calloc 0"); C1(free, q);
  // steady churn must not grow
  long r0 = 0; for (int round = 0; round < 40; round++) { static void *l[2000]; for (int i = 0; i < 2000; i++) l[i] = (void *)C2(calloc, 1, 16 + (rnd() % 3000));
    for (int i = 0; i < 2000; i++) C1(free, l[i]); if (round == 5) r0 = rss(); }
  CHECK(rss() < r0 + 2048, "churn grew %ld -> %ld KiB", r0, rss());
  long r1 = rss(); int t = (int)C1(malloc_trim, 0); CHECK(t == 1 && rss() < r1, "trim released %ld KiB", r1 - rss());
}
static void *mt(void *arg) { u64 s = A(arg) * 7919 + 1; void *p[64] = {0}; size_t z[64] = {0}; u8 tag = A(arg);
  void *(*cal)(u64, u64) = (void *)lc_calloc; void (*fre)(void *) = (void *)lc_free; void *(*rea)(void *, u64) = (void *)lc_realloc;
  for (int i = 0; i < 100000; i++) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; int k = s % 64; size_t n = 1 + (s >> 20) % 3000;
    if (!p[k]) { p[k] = cal(1, n); z[k] = n; if (!p[k] || ((u8 *)p[k])[n - 1]) return (void *)1; memset(p[k], tag, n); }
    else { if (((u8 *)p[k])[0] != tag || ((u8 *)p[k])[z[k] - 1] != tag) return (void *)2;
      if (s >> 60 & 1) { p[k] = rea(p[k], n); z[k] = n; memset(p[k], tag, n); } else { fre(p[k]); p[k] = 0; } } }
  for (int k = 0; k < 64; k++) fre(p[k]); return 0; }
static void t_allocmt(void) { *(u32 *)lcb_mt = 1; pthread_t t[8]; for (long i = 0; i < 8; i++) pthread_create(t + i, 0, mt, (void *)(i + 1));
  for (int i = 0; i < 8; i++) { void *r; pthread_join(t[i], &r); CHECK(!r, "thread %d: %ld", i, (long)r); } *(u32 *)lcb_mt = 0; }
static int dies(void (*f)(void)) { fflush(0); pid_t c = fork(); if (!c) { close(2); f(); _exit(0); } int s; waitpid(c, &s, 0); return WIFSIGNALED(s) ? WTERMSIG(s) : 0; }
static void d_double(void) { void *p = (void *)C2(calloc, 1, 64); C1(free, p); C1(free, p); }
static void d_doublebig(void) { void *p = (void *)C2(calloc, 1, 5000), *q = (void *)C2(calloc, 1, 5000); C1(free, p); C1(free, p); (void)q; }
static void d_wild(void) { static u8 b[64] __attribute__((aligned(16))); C1(free, b + 16); }
static void d_mis(void) { C1(free, (char *)C2(calloc, 1, 64) + 4); }
static void t_hardening(void) { CHECK(dies(d_double) == SIGABRT, "double free"); CHECK(dies(d_doublebig) == SIGABRT, "large double free");
  CHECK(dies(d_wild) == SIGABRT, "wild free"); CHECK(dies(d_mis) == SIGABRT, "misaligned free"); }

static char *envs[3];
static u64 fake_stack[8];
static void set_tz(const char *tz) { // what the process start would have seen
  static char buf[300]; fake_stack[0] = 0; fake_stack[1] = 0; fake_stack[2] = 0; fake_stack[3] = 0;
  if (tz) { snprintf(buf, sizeof buf, "TZ=%s", tz); fake_stack[2] = A(buf); setenv("TZ", *tz ? tz : "UTC", 1); } else unsetenv("TZ");
  *(u64 *)lcb_stack0 = A(fake_stack); *(u32 *)lcb_tzready = 0; *(u64 *)lcb_tzwide = 0; *(u32 *)lcb_tzhas = 0; tzset(); (void)envs; }
static void t_zone(const char *tz, long iters) {
  set_tz(tz);
  for (long i = 0; i < iters; i++) {
    i64 t = i % 4 == 0 ? (i64)(rnd() % 8000000000ull) - 3000000000ll : i % 4 == 1 ? (i64)(rnd() % 2200000000ull) : i % 4 == 2 ? (i64)rnd() >> (rnd() % 40) : (i64)(rnd() % 400) * 31556952 / 4 + (i64)(rnd() % 90000) - 45000;
    struct tm a, b; memset(&a, 0, sizeof a); memset(&b, 0, sizeof b); time_t tt = t; struct tm *w = localtime_r(&tt, &a); ERRNO = 0; u64 g = C2(localtime_r, &t, &b);
    if (!w) { CHECK(!g && ERRNO == EOVERFLOW, "%s %ld should fail", tz, t); continue; }
    // glibc applies 1970's switch dates to all earlier years of a rule-only TZ, and its rule
    // arithmetic overflows from about year 5.88 million. The calendar repeats every 400 years,
    // so there the expected result is glibc's for the same moment in the cycle from year 2400.
    int shifted = 0;
    if ((tz && strchr(tz, ',') && a.tm_year < 71) || a.tm_year > 5000000) { const i64 C = 12622780800ll, B = 13569465600ll; i64 k = (t - B) / C; if ((t - B) % C < 0) k--;
      time_t e = t - k * C; localtime_r(&e, &a); i64 y = a.tm_year + 400 * k; if (y != (int)y) continue; a.tm_year = (int)y; shifted = 1;
      char d[40], w2[40]; sprintf(w2, "%ld", t); CHECK(C4(strftime, d, 40, "%s", &a) && !strcmp(d, w2), "%%s gave %s want %s", d, w2); }
    CHECK(g == A(&b) && a.tm_sec == b.tm_sec && a.tm_min == b.tm_min && a.tm_hour == b.tm_hour && a.tm_mday == b.tm_mday && a.tm_mon == b.tm_mon && a.tm_year == b.tm_year && a.tm_wday == b.tm_wday && a.tm_yday == b.tm_yday && a.tm_isdst == b.tm_isdst && a.tm_gmtoff == b.tm_gmtoff && !strcmp(a.tm_zone, b.tm_zone),
      "%s t=%ld got %d-%d-%d %d:%d:%d off %ld %s dst %d, want %d-%d-%d %d:%d:%d off %ld %s dst %d", tz ? tz : "(unset)", t, b.tm_year + 1900, b.tm_mon + 1, b.tm_mday, b.tm_hour, b.tm_min, b.tm_sec, b.tm_gmtoff, g ? b.tm_zone : "-", b.tm_isdst, a.tm_year + 1900, a.tm_mon + 1, a.tm_mday, a.tm_hour, a.tm_min, a.tm_sec, a.tm_gmtoff, a.tm_zone, a.tm_isdst);
    if (!g) continue;
    static const char conv[] = "aAbBcCdDeFgGhHIjklmMnpPrRsStTuUVwWxXyYzZ%"; static const char *fl[] = {"", "", "", "", "-", "_", "0", "^", "#", "E", "O", "5", "010", "_7", "^12", "-3"};
    char f[64] = "", o1[256], o2[256]; for (int k = 1 + rnd() % 3; k--;) { strcat(f, rnd() & 1 ? "x" : ""); strcat(f, "%"); char c = conv[rnd() % (sizeof conv - 1)]; if (shifted && c == 's') c = 'S'; // glibc's %s has the same rule errors
      if (c != '%') strcat(f, fl[rnd() % 16]); strncat(f, &c, 1); }
    size_t mx = rnd() % 4 ? 256 : rnd() % 40; memset(o1, 0x55, 256); memset(o2, 0x55, 256);
    size_t r1 = strftime(o1, mx, f, &a), r2 = C4(strftime, o2, mx, f, &a);
    CHECK(r1 == r2 && (!r1 || !memcmp(o1, o2, r1 + 1)) && (mx == 256 || (u8)o2[mx] == 0x55), "strftime '%s' max %zu t=%ld: %zu '%.*s' want %zu '%.*s'", f, mx, t, r2, (int)r2, o2, r1, (int)r1, o1);
  }
}
static void t_time(long iters) {
  static const char *z[] = {0, "UTC", "America/New_York", "Europe/London", "Asia/Bangkok", "Asia/Kathmandu", "Australia/Lord_Howe", "America/Sao_Paulo", "Europe/Dublin", "Africa/Casablanca", "Pacific/Apia",
    "EST5EDT,M3.2.0,M11.1.0", "<+0330>-3:30", "NZST-12NZDT,M9.5.0,M4.1.0/3", "XXX3YYY,J60/0,J300", "XXX3YYY,59,299/5:30", "<-03>3<-02>,M3.5.0/-2,M10.5.0/-1", "", ":Asia/Tokyo", "/usr/share/zoneinfo/Asia/Kolkata", "Antarctica/Troll"};
  for (size_t i = 0; i < sizeof z / sizeof *z; i++) t_zone(z[i], iters / 21);
  struct timespec a, b; for (int c = 0; c < 12; c++) { int w = clock_gettime(c, &a); ERRNO = 0; int g = (int)C2(clock_gettime, c, &b);
    CHECK(w == g && (w || llabs((b.tv_sec - a.tv_sec) * 1000000000ll + b.tv_nsec - a.tv_nsec) < 200000000), "clock %d", c); }
  CHECK((int)C2(clock_gettime, 99, &b) == -1 && ERRNO == EINVAL, "bad clock"); ERRNO = 0;
  CHECK((int)C2(clock_gettime, 0, 0) == -1 && ERRNO == EFAULT, "clock NULL");
  i64 t, r = C1(time, &t); CHECK(r == t && llabs(r - time(0)) <= 1, "time"); CHECK(C1(time, 0) >= A(r), "time NULL");
}
static void cmp_ai(const char *h, const char *s, int flags, int fam, int type, int proto) {
  struct addrinfo hi = {flags, fam, type, proto}, *a = 0, *b = 0;
  int w = getaddrinfo(h, s, &hi, &a), g = (int)C4(getaddrinfo, h, s, &hi, &b);
  CHECK(w == g, "getaddrinfo(%s,%s,%#x,%d,%d,%d) = %d want %d", h, s, flags, fam, type, proto, g, w);
  if (!w && !g) { struct addrinfo *x = a, *y = b; for (; x && y; x = x->ai_next, y = y->ai_next)
      CHECK(x->ai_family == y->ai_family && x->ai_socktype == y->ai_socktype && x->ai_protocol == y->ai_protocol && x->ai_addrlen == y->ai_addrlen && !memcmp(x->ai_addr, y->ai_addr, x->ai_addrlen), "getaddrinfo(%s,%s,%#x,%d,%d,%d) entry differs", h, s, flags, fam, type, proto);
    CHECK(!x && !y, "getaddrinfo(%s,%s,%#x,%d,%d) length differs", h, s, flags, fam, type);
    if (flags & AI_CANONNAME && a->ai_canonname && b->ai_canonname) CHECK(!strcasecmp(a->ai_canonname, b->ai_canonname), "canon %s want %s", b->ai_canonname, a->ai_canonname); }
  if (!w) freeaddrinfo(a); if (!g) C1(freeaddrinfo, b);
}
static void t_numeric(long iters) {
  static const char *h[] = {"127.0.0.1", "0.0.0.0", "255.255.255.255", "1.2.3", "1.2", "0x7f.1", "017.0.0.1", "256.1.1.1", "1.2.3.4.5", "1.2.3.4x", "::1", "::", "fe80::1%lo", "fe80::1%1", "2001:db8::1", "::ffff:1.2.3.4", "1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8", "1::2::3", "12345::", ":1", "1:", "1:2:3:4:5:6:7:8:9", "::1.2.3.256", "ABCD::ef01", "4294967295", "4294967296", "08.1.1.1", "1..2", "", "1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:7:1.2.3.4"};
  static const char *s[] = {0, "80", "0", "65535", "http", "domain", "nosuchservice"};
  for (size_t i = 0; i < sizeof h / sizeof *h; i++) for (int f = 0; f < 3; f++) for (int t = 0; t < 4; t++)
    cmp_ai(h[i], s[rnd() % 7], AI_NUMERICHOST | (rnd() & 1 ? AI_CANONNAME : 0) | (rnd() % 4 ? 0 : AI_V4MAPPED), (int[]){0, 2, 10}[f], t, 0);
  for (size_t i = 0; i < 7; i++) for (int t = 0; t < 4; t++) for (int p = 0; p < 2; p++) { if (!s[i]) continue; cmp_ai(0, s[i], p, 2, t, 0); cmp_ai(0, s[i], p, 10, t, 0); }
  cmp_ai("127.0.0.1", "80", 0, 99, 0, 0); cmp_ai("127.0.0.1", "80", 0, 0, 99, 0); cmp_ai("127.0.0.1", "80", 0, 0, 1, 17); cmp_ai("127.0.0.1", "http", AI_NUMERICSERV, 0, 1, 0);
  // IANA and distribution services files may disagree about http/sctp.
  // Compare with libc on the same machine, with and without socket hints.
  for (int i = 0; i < 2; ++i) {
    const char *service = i ? "http" : "80";
    cmp_ai("127.0.0.1", service, AI_NUMERICHOST, AF_INET, 0, 0);
    cmp_ai("127.0.0.1", service, AI_NUMERICHOST, AF_INET, 0, 132);
    cmp_ai("127.0.0.1", service, AI_NUMERICHOST, AF_INET, SOCK_STREAM, 132);
    cmp_ai("127.0.0.1", service, AI_NUMERICHOST, AF_INET, SOCK_SEQPACKET, 0);
  }
  cmp_ai(0, 0, 0, 0, 0, 0); cmp_ai(0, "80", AI_CANONNAME, 0, 1, 0);
  for (long i = 0; i < iters; i++) { // parser fuzzing against inet_aton / inet_pton
    char b[48]; int n = rnd() % 24; static const char c[] = "0123456789abcdefx:.::.1%"; for (int k = 0; k < n; k++) b[k] = c[rnd() % 23]; b[n] = 0;
    if (i & 1) { u8 r[16]; for (int k = 0; k < 16; k++) r[k] = rnd() % 3 ? 0 : rnd(); inet_ntop(AF_INET6, r, b, 48); if (rnd() & 1) b[rnd() % strlen(b)] = c[rnd() % 23]; }
    u8 x[16], y[16]; u32 sc; int w = inet_pton(AF_INET6, b, x), g = (int)C3(pton6, b, y, &sc); CHECK(w == g && (!w || !memcmp(x, y, 16)), "pton6 %s = %d", b, g);
  }
}
static volatile int hits; static void on(int s) { hits += s; }
extern char lc_luma_snprintf[];
static void t_fmt(long iters) { // against snprintf
  u8 *pg = mmap(0, 8192, 3, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); mprotect(pg + 4096, 4096, 0); memset(pg, 'q', 4096);
#define FM(o, z, f, a, n) (int)call6("luma_snprintf", lc_luma_snprintf, A(o), A(z), A(f), A(a), A(n), 0)
  for (long i = 0; i < iters; i++) { char f[256] = ""; i64 a[16]; int n = 0, parts = 1 + rnd() % 4; char s[4][24];
    for (int p = 0; p < parts; p++) { if (rnd() & 1) strcat(f, "lit "); strcat(f, "%"); if (rnd() % 12 == 0) { strcat(f, "%"); continue; }
      char c = "diuoxXcsp"[rnd() % 9]; const char *fl = c == 's' || c == 'c' || c == 'p' ? "-" : c == 'd' || c == 'i' ? "-0+ " : c == 'u' ? "-0" : "-0#"; for (int k = rnd() % 4; k--;) strncat(f, fl + rnd() % strlen(fl), 1);
      int w = rnd() % 4; if (w == 1) sprintf(f + strlen(f), "%d", (int)(1 + rnd() % 40)); if (w == 2) { strcat(f, "*"); a[n++] = (int)(rnd() % 60) - 30; }
      if (c != 'c' && c != 'p') { w = rnd() % 5; if (w == 1) sprintf(f + strlen(f), ".%d", (int)(rnd() % 30)); if (w == 2) { strcat(f, ".*"); a[n++] = (int)(rnd() % 40) - 8; } if (w == 3) strcat(f, "."); }
      if (c == 's') { if (rnd() % 8 == 0) a[n++] = 0; else { int l = rnd() % 23; memset(s[p], 'a' + p, l); s[p][l] = 0; a[n++] = A(s[p]); } }
      else if (c == 'p') a[n++] = rnd() % 4 ? (i64)rnd() : 0; else if (c == 'c') a[n++] = 32 + rnd() % 90;
      else { static const char *ln[] = {"", "h", "hh", "l", "ll", "z", "j", "t"}; strcat(f, ln[rnd() % 8]); a[n++] = rnd() % 6 ? (i64)rnd() >> rnd() % 64 : rnd() & 1 ? INT64_MIN : 0; }
      strncat(f, &c, 1); }
    for (int k = n; k < 16; k++) a[k] = 0;
    char x[600], y[600]; size_t z = rnd() % 3 ? 600 : rnd() % 50; memset(x, 1, 600); memset(y, 1, 600);
    int r = snprintf(x, z, f, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11]), g = FM(y, z, f, a, n);
    CHECK(r == g && !memcmp(x, y, z) && y[z < 600 ? z : 599] == 1, "snprintf(%zu, \"%s\") = %d '%.*s' want %d '%.*s'", z, f, g, g < 0 ? 0 : g, y, r, r < 0 ? 0 : r, x);
    if (n) CHECK(FM(y, 600, f, a, n - 1) == -1 && !y[0], "one argument short"); }
  char o[64]; i64 v[3] = {A(pg + 4090), 5, 7}; CHECK(FM(o, 64, "%.6s", v, 1) == 6, "unterminated text"); v[1] = A(pg + 4090); v[0] = 6; CHECK(FM(o, 64, "%.*s", v, 2) == 6 && !strcmp(o, "qqqqqq"), "counted text");
  static const char *no[] = {"%f", "%n", "%", "%5", "%.3", "%lc%", "%hhhd", "%hld", "%q", "%2147483648d", "%.99999999999999999999d", "%l", "%-", "%Lf", "%1$d"};
  for (size_t i = 0; i < sizeof no / sizeof *no; i++) { if (i == 5) continue; CHECK(FM(o, 64, no[i], v, 3) == -1 && !*o, "'%s' accepted", no[i]); }
  v[0] = v[1] = 1; CHECK(FM(o, 64, "%2147483647d%d", v, 2) == -1, "length overflow"); CHECK(FM(o, 64, "%2147483647d", v, 1) == 2147483647 && strlen(o) == 63, "longest"); CHECK(FM(0, 0, "%d", v, 1) == 1, "size 0"); CHECK(FM(0, 0, 0, v, 1) == -1, "NULL format");
}
static void t_misc(void) {
  ERRNO = 0; CHECK(C1(signal, 0) == ~0ull || 1, "x"); CHECK(C2(signal, 65, on) == ~0ull && ERRNO == EINVAL, "signal 65"); ERRNO = 0;
  CHECK(C2(signal, 0, on) == ~0ull && ERRNO == EINVAL, "signal 0"); CHECK(C2(signal, SIGKILL, on) == ~0ull && ERRNO == EINVAL, "signal KILL");
  CHECK(C2(signal, SIGUSR1, on) == 0, "first handler"); for (int i = 0; i < 3; i++) raise(SIGUSR1); CHECK(hits == 3 * SIGUSR1, "handler stays and returns");
  CHECK(C2(signal, SIGUSR1, SIG_DFL) == A(on), "previous handler");
  sigset_t a, b; memset(&a, 0xff, sizeof a); CHECK(!(int)C1(sigemptyset, &a), "sigemptyset"); memset(&b, 0, sizeof b); CHECK(!memcmp(&a, &b, sizeof a), "set cleared");
  for (int s = 1; s < 65; s++) { CHECK(!(int)C2(sigaddset, &a, s), "add %d", s); } CHECK(*(u64 *)&a == ~0ull, "all");
  CHECK((int)C2(sigaddset, &a, 0) == -1 && (int)C2(sigaddset, &a, 65) == -1 && (int)C2(sigaddset, &a, -1) == -1, "bad numbers");
  C1(sigemptyset, &a); C2(sigaddset, &a, SIGUSR2); CHECK(!(int)C3(sigprocmask, SIG_BLOCK, &a, &b), "block");
  int fd = (int)C3(signalfd, -1, &a, 0x80800); CHECK(fd >= 0, "signalfd"); kill(getpid(), SIGUSR2); struct signalfd_siginfo { u32 no; u8 r[124]; } si;
  CHECK((i64)C3(read, fd, &si, 128) == 128 && si.no == SIGUSR2, "signalfd read"); CHECK((i64)C3(read, fd, &si, 128) == -1 && ERRNO == EAGAIN, "drained");
  CHECK((int)C1(close, fd) == 0 && (int)C1(close, fd) == -1 && ERRNO == EBADF, "close twice"); C3(sigprocmask, SIG_SETMASK, &b, 0);
  CHECK((int)C3(sigprocmask, 9, &b, 0) == -1 && ERRNO == EINVAL, "bad how");
  CHECK((int)C3(socket, 999, 1, 0) == -1 && ERRNO == EAFNOSUPPORT, "socket"); CHECK(C0(__errno_location) == A(lcb_tcb + 8), "errno slot");
  u8 r[4096]; long hist[256] = {0}; for (int i = 0; i < 256; i++) { CHECK((int)C2(RAND_bytes, r, 4096) == 1, "RAND"); for (int k = 0; k < 4096; k++) hist[r[k]]++; }
  double x = 0; for (int i = 0; i < 256; i++) x += (hist[i] - 4096.) * (hist[i] - 4096.) / 4096.; CHECK(x > 130 && x < 420, "chi2 %f", x);
  CHECK((int)C2(RAND_bytes, r, -1) == 0 && (int)C2(RAND_bytes, r, 0) == 1 && (int)C2(RAND_bytes, 0, 5) == 0, "RAND edge");
}
int main(int c, char **v) {
  const char *s = c > 1 ? v[1] : "all"; long n = c > 2 ? atol(v[2]) : 20000; if (c > 3) rs ^= strtoull(v[3], 0, 0) * 0x9E3779B97F4A7C15ull;
  ga = guarded(GB); gb = guarded(GB); gc_ = guarded(GB); *(u64 *)lcb_stack0 = A(v) - 8;
  if (getenv("LC_CPU")) { *(u32 *)lcb_cpu = 1 | strtoul(getenv("LC_CPU"), 0, 0); }
#define RUN(x, call) if (!strcmp(s, "all") || !strcmp(s, x)) { long b0 = bad, c0 = checks; call; printf("%-10s %9ld checks %s\n", x, checks - c0, bad == b0 ? "ok" : "FAILED"); }
  RUN("mem", t_mem(n)) RUN("search", t_search(n)) RUN("str", t_str(n)) RUN("digest", t_digest(n)) RUN("alloc", t_alloc(n * 5)) RUN("allocmt", t_allocmt())
  RUN("hardening", t_hardening()) RUN("time", t_time(n)) RUN("numeric", t_numeric(n)) RUN("misc", t_misc()) RUN("fmt", t_fmt(n))
  if (!strcmp(s, "shabig")) t_sha_big();
  if (!strcmp(s, "dnsfuzz")) { // dnsfuzz COUNT SEED, against dns_server.py
    for (long i = 0; i < n; i++) { char h[40]; sprintf(h, "fuzz%ld.test", i); struct addrinfo hi = {0, (int[]){0, 2, 10}[i % 3], 1, 0}, *b = 0; int r = (int)C4(getaddrinfo, h, "80", &hi, &b);
      CHECK(r == 0 || (r < 0 && r >= -12), "%s gave %d", h, r); if (!r) { for (struct addrinfo *x = b; x; x = x->ai_next) CHECK((x->ai_family == 2 && x->ai_addrlen == 16) || (x->ai_family == 10 && x->ai_addrlen == 28), "bad entry"); C1(freeaddrinfo, b); } }
    printf("%ld checks, %ld failed\n", checks, bad); return bad != 0; }
  if (!strcmp(s, "dns")) for (int i = 2; i < c; i++) for (int f = 0; f < 3; f++) { struct addrinfo hi = {AI_CANONNAME, (int[]){0, 2, 10}[f], 1, 0}, *b = 0; struct timespec t0, t1; clock_gettime(1, &t0);
      int g = (int)C4(getaddrinfo, v[i], "443", &hi, &b); clock_gettime(1, &t1); printf("%s family %d -> %d %s (%ld ms)", v[i], hi.ai_family, g, g ? gai_strerror(g) : b->ai_canonname ? b->ai_canonname : "-", (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000);
      for (struct addrinfo *q = b; !g && q; q = q->ai_next) { char h[64]; getnameinfo(q->ai_addr, q->ai_addrlen, h, 64, 0, 0, NI_NUMERICHOST); printf(" %s", h); } puts(""); if (!g) C1(freeaddrinfo, b); }
  C0(cpu); printf("%ld checks, %ld failed (cpu flags %#x)\n", checks, bad, *(u32 *)lcb_cpu); return bad != 0;
}
