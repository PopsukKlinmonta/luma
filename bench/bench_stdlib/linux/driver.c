#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifdef __cplusplus
#include <chrono>
#include <string_view>
extern "C" {
#endif
void init_standard(void), check_encoding(void), check_hex(void);
void init_production(void), finish_production(void), save_cipher(const char *);
void gz_enc(unsigned), gz_dec(unsigned), gz_text_enc(unsigned), gz_text_dec(unsigned);
void gz_rand_enc(unsigned), gz_rand_dec(unsigned), aes_gcm(unsigned), chacha(unsigned);
void sha256(unsigned), md5(unsigned), hmac_sha(unsigned), sha384(unsigned), x25519(unsigned);
uint64_t b64_enc(void), b64_dec(void), hex_ed(void), crc_sum(void);
uint64_t b64_enc_chk(void), b64_dec_chk(void), hex_enc_chk(void), hex_dec_chk(void);
const char *hash_result(void);
#ifdef __cplusplus
}
#endif

static uint64_t now(void) {
#ifdef __cplusplus
    using namespace std::chrono;
    return duration_cast<nanoseconds>(steady_clock::now().time_since_epoch()).count();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
#endif
}

static void measure(const char *name, unsigned count, void (*op)(unsigned), int hash) {
    uint64_t start = now();
    for (unsigned i = 0; i < count; ++i) op(i);
    uint64_t elapsed = now() - start;
    printf("%s %" PRIu64 " %s\n", name, elapsed, hash ? hash_result() : "");
}

static void sum(const char *name, unsigned count, uint64_t (*op)(void)) {
    uint64_t total = 0, start = now();
    for (unsigned i = 0; i < count; ++i) total += op();
    printf("%s %" PRIu64 " %" PRIu64 "\n", name, now()-start, total);
}

__attribute__((noinline))
static uint64_t path_step(void) {
    const char *a = "/usr/local/share/", *b = "luma/compiler/main.lm";
    __asm__ volatile("" : "+r"(a), "+r"(b));
    char path[128];
    size_t left = strlen(a), right = strlen(b);
    while (left > 1 && a[left-1] == '/') left--;
    memcpy(path, a, left);
    path[left] = '/';
    memcpy(path+left+1, b, right+1);
    size_t len = left + 1 + right;
#ifdef __cplusplus
    std::string_view joined(path, len);
    size_t sep = joined.rfind('/');
    auto base = joined.substr(sep+1);
    auto ext = base.rfind('.');
    return len + base.size() + sep + (ext == base.npos ? 0 : base.size()-ext);
#else
    const char *slash = memrchr(path, '/', len);
    const char *dot = strrchr(slash+1, '.');
    return len + strlen(slash+1) + (slash-path) + (dot ? strlen(dot) : 0);
#endif
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "production")) {
        init_production();
        measure("gz_enc", 128, gz_enc, 0);
        measure("gz_dec", 128, gz_dec, 0);
        measure("gz_text_enc", 128, gz_text_enc, 0);
        measure("gz_text_dec", 128, gz_text_dec, 0);
        measure("gz_rand_enc", 128, gz_rand_enc, 0);
        measure("gz_rand_dec", 128, gz_rand_dec, 0);
        sum("crc32", 4096, crc_sum);
        measure("aes_gcm", 1024, aes_gcm, 0);
        save_cipher("aes_gcm");
        measure("chacha", 512, chacha, 0);
        save_cipher("chacha");
        measure("x25519", 1000, x25519, 0);
        measure("sha384", 512, sha384, 1);
        finish_production();
        return 0;
    }

    init_standard();
    measure("sha256", 320, sha256, 1);
    measure("md5", 320, md5, 1);
    measure("hmac", 20000, hmac_sha, 1);
    {
        uint64_t total = 0, t0 = now();
        for (unsigned i = 0; i < 320; ++i) total += b64_enc();
        uint64_t dt = now() - t0;
        printf("b64_enc %" PRIu64 " %" PRIu64 " %" PRIu64 "\n", dt, total, b64_enc_chk());
    }
    {
        uint64_t total = 0, t0 = now();
        for (unsigned i = 0; i < 320; ++i) total += b64_dec();
        uint64_t dt = now() - t0;
        printf("b64_dec %" PRIu64 " %" PRIu64 " %" PRIu64 "\n", dt, total, b64_dec_chk());
    }
    check_encoding();
    {
        uint64_t total = 0, t0 = now();
        for (unsigned i = 0; i < 240; ++i) total += hex_ed();
        uint64_t dt = now() - t0;
        printf("hex_ed %" PRIu64 " %" PRIu64 " %" PRIu64 ":%" PRIu64 "\n", dt, total, hex_enc_chk(), hex_dec_chk());
    }
    check_hex();

    uint64_t state = 123456789, result = 0;
    uint64_t start = now();
    for (int i = 0; i < 5000000; i += 4) {
        for (int j = 0; j < 4; ++j) {
            state += UINT64_C(0xa0761d6478bd642f);
            __uint128_t p = (__uint128_t)state * (state ^ UINT64_C(0xe7037ed1a0b428db));
            result ^= (uint64_t)p ^ (uint64_t)(p >> 64);
        }
    }
    printf("rand %" PRIu64 " %" PRIu64 "\n", now()-start, result);
    start = now();
    uint64_t prev = start, ok = 0;
    for (int i = 0; i < 2000000; i++) {
        uint64_t cur = now();
        ok += cur >= prev;
        prev = cur;
    }
    printf("time %" PRIu64 " %" PRIu64 "\n", now()-start, ok);
    sum("path", 200000, path_step);
}
