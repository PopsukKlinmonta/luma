// Shared bindings for the C and Rust drivers. Both use system OpenSSL and zlib.
// Only public, synthetic benchmark fixtures are used here.
#include <errno.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define check(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #expr); \
        ERR_print_errors_fp(stderr); \
        fflush(stderr); \
        abort(); \
    } \
} while (0)

static void save(const char *name, const void *data, size_t len) {
    FILE *file = fopen(name, "wb");
    if (!file) {
        int err = errno;
        fprintf(stderr, "%s:%d: fopen(%s) failed: %s\n", __FILE__, __LINE__, name, strerror(err));
        fflush(stderr);
        abort();
    }
    if (fwrite(data, 1, len, file) != len) {
        int err = errno;
        fprintf(stderr, "%s:%d: fwrite(%s, %zu) failed: %s\n", __FILE__, __LINE__, name, len, strerror(err));
        fclose(file);
        fflush(stderr);
        abort();
    }
    if (fclose(file) != 0) {
        int err = errno;
        fprintf(stderr, "%s:%d: fclose(%s) failed: %s\n", __FILE__, __LINE__, name, strerror(err));
        fflush(stderr);
        abort();
    }
}

static const char digits[] = "0123456789abcdef";
static void hex(const uint8_t *src, size_t len, char *out) {
    for (size_t i = 0; i < len; ++i) {
        out[2*i] = digits[src[i] >> 4];
        out[2*i+1] = digits[src[i] & 15];
    }
    out[2*len] = 0;
}

enum { S = 32768, N = 65536 };
static uint8_t data[N], digest[64], plain[S], b64[44000], encoded[44000], decoded[N];
static char hex_data[N+1], hex_out[N+1], digest_str[129];
static uint8_t unhex[256];
static size_t b64_len;

void init_standard(void) {
    const char block[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-";
    for (size_t i = 0; i < S; ++i) {
        data[i] = (uint8_t)(i*31+17);
        plain[i] = block[i % 64];
    }
    for (unsigned i = 0; i < 16; ++i) unhex[(unsigned)digits[i]] = i;
    b64_len = EVP_EncodeBlock(b64, plain, S);
    hex(plain, S, hex_data);
}

void sha256(unsigned i) {
    data[0] = (uint8_t)i;
    check(SHA256(data, S, digest) != NULL);
    hex(digest, 32, digest_str);
}

void md5(unsigned i) {
    data[0] = (uint8_t)i;
    check(EVP_Digest(data, S, digest, NULL, EVP_md5(), NULL));
    hex(digest, 16, digest_str);
}

void hmac_sha(unsigned i) {
    (void)i;
    static const char key[] = "0123456789abcdef0123456789abcdef";
    static const uint8_t msg[] =
        "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
        "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd";
    check(HMAC(EVP_sha256(), key, sizeof(key)-1, msg, sizeof(msg)-1, digest, NULL) != NULL);
    hex(digest, 32, digest_str);
}

const char *hash_result(void) { return digest_str; }

uint64_t b64_enc(void) {
    return EVP_EncodeBlock(encoded, plain, S);
}

uint64_t b64_dec(void) {
    int len = EVP_DecodeBlock(decoded, b64, b64_len);
    check(len > 0);
    return len - (b64[b64_len - 1] == '=') - (b64[b64_len - 2] == '=');
}

uint64_t hex_ed(void) {
    hex(plain, S, hex_out);
    for (size_t i = 0; i < S; ++i) {
        decoded[i] = (unhex[(uint8_t)hex_data[2*i]] << 4) | unhex[(uint8_t)hex_data[2*i+1]];
    }
    return 3 * S;
}

static uint64_t byte_chk(const void *p, size_t n) {
    const uint8_t *b = (const uint8_t *)p;
    uint64_t h = 0;
    for (size_t i = 0; i < n; ++i) h = (h * 131ULL + b[i]) % 1000000007ULL;
    return h;
}

uint64_t b64_enc_chk(void) { return byte_chk(encoded, b64_len); }
uint64_t b64_dec_chk(void) { return byte_chk(decoded, S); }
uint64_t hex_enc_chk(void) { return byte_chk(hex_out, N); }
uint64_t hex_dec_chk(void) { return byte_chk(decoded, S); }

void check_encoding(void) {
    check(memcmp(b64, encoded, b64_len) == 0 && memcmp(plain, decoded, S) == 0);
}

void check_hex(void) {
    check(memcmp(hex_data, hex_out, N) == 0 && memcmp(plain, decoded, S) == 0);
}

static uint8_t text_data[N], rand_data[N];
static uint8_t gz[N+65536], gz_text[N+65536], gz_rand[N+65536];
static uint8_t dec_text[N], dec_rand[N];
static uint8_t out[N+4096], key[32], pub[32];
static unsigned gzlen, gz_text_len, gz_rand_len;
static EVP_CIPHER_CTX *ctx;

static void load_exact(const char *path, uint8_t *dst, size_t len) {
    FILE *file = fopen(path, "rb");
    if (!file) {
        int err = errno;
        fprintf(stderr, "%s:%d: fopen(%s) failed: %s\n", __FILE__, __LINE__, path, strerror(err));
        fflush(stderr);
        abort();
    }
    if (fread(dst, 1, len, file) != len) {
        const char *reason = ferror(file) ? strerror(errno) : "unexpected EOF";
        fprintf(stderr, "%s:%d: fread(%s, %zu) failed: %s\n", __FILE__, __LINE__, path, len, reason);
        fclose(file);
        fflush(stderr);
        abort();
    }
    if (fclose(file) != 0) {
        int err = errno;
        fprintf(stderr, "%s:%d: fclose(%s) failed: %s\n", __FILE__, __LINE__, path, strerror(err));
        fflush(stderr);
        abort();
    }
}

void init_production(void) {
    load_exact("fixture_phrase.bin", data, N);
    load_exact("fixture_text.bin", text_data, N);
    load_exact("fixture_random.bin", rand_data, N);
    for (unsigned i = 0; i < 32; ++i) key[i] = i+1;
    ctx = EVP_CIPHER_CTX_new();
    check(ctx != NULL);
}

static unsigned gz_enc_buf(const uint8_t *src, uint8_t *dst, size_t cap) {
    z_stream s = {0};
    check(deflateInit2(&s, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY) == Z_OK);
    s.next_in = (Bytef *)src; s.avail_in = N;
    s.next_out = dst; s.avail_out = (uInt)cap;
    check(deflate(&s, Z_FINISH) == Z_STREAM_END);
    unsigned len = (unsigned)s.total_out;
    check(deflateEnd(&s) == Z_OK);
    return len;
}

static void gz_dec_buf(const uint8_t *src, unsigned srclen, uint8_t *dst, size_t cap) {
    z_stream s = {0};
    check(inflateInit2(&s, 31) == Z_OK);
    s.next_in = (Bytef *)src; s.avail_in = srclen;
    s.next_out = dst; s.avail_out = (uInt)cap;
    check(inflate(&s, Z_FINISH) == Z_STREAM_END && s.total_out == N);
    check(inflateEnd(&s) == Z_OK);
}

void gz_enc(unsigned i) { (void)i; gzlen = gz_enc_buf(data, gz, sizeof(gz)); }
void gz_dec(unsigned i) { (void)i; gz_dec_buf(gz, gzlen, decoded, sizeof(decoded)); }
void gz_text_enc(unsigned i) { (void)i; gz_text_len = gz_enc_buf(text_data, gz_text, sizeof(gz_text)); }
void gz_text_dec(unsigned i) { (void)i; gz_dec_buf(gz_text, gz_text_len, dec_text, sizeof(dec_text)); }
void gz_rand_enc(unsigned i) { (void)i; gz_rand_len = gz_enc_buf(rand_data, gz_rand, sizeof(gz_rand)); }
void gz_rand_dec(unsigned i) { (void)i; gz_dec_buf(gz_rand, gz_rand_len, dec_rand, sizeof(dec_rand)); }

uint64_t crc_sum(void) { return crc32(0, data, N); }

static void seal(const EVP_CIPHER *cipher, unsigned i) {
    uint8_t iv[12] = {0};
    iv[10] = i >> 8; iv[11] = (uint8_t)i;
    int n, last;
    check(EVP_EncryptInit_ex(ctx, cipher, NULL, key, iv));
    check(EVP_EncryptUpdate(ctx, out, &n, data, N));
    check(EVP_EncryptFinal_ex(ctx, out+n, &last));
    check(n+last == N);
    check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, out+N));
}

void aes_gcm(unsigned i) { seal(EVP_aes_128_gcm(), i); }
void chacha(unsigned i) { seal(EVP_chacha20_poly1305(), i); }
void save_cipher(const char *name) { save(name, out, N+16); }

void x25519(unsigned i) {
    (void)i;
    static const uint8_t seed[] = {
        0x77,0x07,0x6d,0x0a,0x73,0x18,0xa5,0x7d,0x3c,0x16,0xc1,0x72,0x51,0xb2,0x66,0x45,
        0xdf,0x4c,0x2f,0x87,0xeb,0xc0,0x99,0x2a,0xb1,0x77,0xfb,0xa5,0x1d,0xb9,0x2c,0x2a
    };
    size_t len = sizeof(pub);
    EVP_PKEY *pk = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, seed, sizeof(seed));
    check(pk && EVP_PKEY_get_raw_public_key(pk, pub, &len) == 1 && len == sizeof(pub));
    EVP_PKEY_free(pk);
}

void sha384(unsigned i) {
    (void)i;
    check(SHA384(data, N, digest) != NULL);
    hex(digest, 48, digest_str);
}

void finish_production(void) {
    EVP_CIPHER_CTX_free(ctx);
    save("encoded.gz", gz, gzlen);
    save("decoded", decoded, N);
    save("encoded_text.gz", gz_text, gz_text_len);
    save("decoded_text", dec_text, N);
    save("encoded_rand.gz", gz_rand, gz_rand_len);
    save("decoded_rand", dec_rand, N);
    save("x25519", pub, sizeof(pub));
}
