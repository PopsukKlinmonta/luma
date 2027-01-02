// Linux bindings for the three CommonCrypto calls in the Swift workload.
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdio.h>
#include <stdlib.h>

#define bench_check(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #expr); \
        ERR_print_errors_fp(stderr); \
        fflush(stderr); \
        abort(); \
    } \
} while (0)

static inline void bench_sha256(const unsigned char *data, size_t size, unsigned char *out) {
    bench_check(SHA256(data, size, out) != NULL);
}

static inline void bench_md5(const unsigned char *data, size_t size, unsigned char *out) {
    bench_check(EVP_Digest(data, size, out, NULL, EVP_md5(), NULL));
}

static inline void bench_hmac(const unsigned char *key, int key_size,
                              const unsigned char *msg, size_t size, unsigned char *out) {
    bench_check(HMAC(EVP_sha256(), key, key_size, msg, size, out, NULL) != NULL);
}
