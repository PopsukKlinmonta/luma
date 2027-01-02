"""Linux clock and library bindings for the existing macOS workload sources."""


def _replace_exact(src, old, new, count=1):
    found = src.count(old)
    if found != count:
        raise ValueError(f"port pattern mismatch (expected {count}, found {found}): {old!r}")
    return src.replace(old, new)


def _drop_lines_containing(src, needle, count=1):
    lines = src.splitlines()
    kept = [line for line in lines if needle not in line]
    removed = len(lines) - len(kept)
    if removed != count:
        raise ValueError(f"port line pattern mismatch (expected {count}, found {removed}): {needle!r}")
    return '\n'.join(kept)


def _require_exact(src, needle, count=1):
    found = src.count(needle)
    if found != count:
        raise ValueError(f"port required pattern mismatch (expected {count}, found {found}): {needle!r}")


def _replace_span(src, start_marker, stop_marker, replacement, start_count=1, stop_count=1):
    _require_exact(src, start_marker, count=start_count)
    _require_exact(src, stop_marker, count=stop_count)
    start = src.index(start_marker)
    stop = src.index(stop_marker)
    if start >= stop:
        raise ValueError(f"port marker order mismatch: {start_marker!r} after {stop_marker!r}")
    return src[:start] + replacement + src[stop:]


def zig(src):
    src = _replace_span(src, 'var g_freq:', 'const HEX_LUT', '''inline fn nowNs() i64 {
    const stamp = std.os.linux.clock_gettime;
    var ts: std.os.linux.timespec = undefined;
    if (stamp(.MONOTONIC, &ts) != 0) unreachable;
    return ts.sec * 1_000_000_000 + ts.nsec;
}

''')
    return _drop_lines_containing(src, 'cntfrq_el0', count=1)


def luajit(src, libcrypto):
    src = _replace_span(src, 'uint8_t *CC_SHA256', 'local ts =', '''
uint8_t *SHA256(const void *, size_t, uint8_t *);
uint8_t *MD5(const void *, size_t, uint8_t *);
const void *EVP_sha256(void);
uint8_t *HMAC(const void *, const void *, int, const void *, size_t, void *, unsigned *);
]]
local crypto = ffi.load("''' + libcrypto + '''")
''')
    src = _replace_exact(src, 'clock_gettime(6, ts) -- CLOCK_MONOTONIC on macOS', 'clock_gettime(1, ts)')
    src = _replace_exact(src, 'ffi.C.CC_SHA256', 'crypto.SHA256')
    src = _replace_exact(src, 'ffi.C.CC_MD5', 'crypto.MD5')
    src = _replace_exact(src, 'ffi.C.CCHmac(2, key_b, #key_s, msg_b, #msg_s, dig)',
                         'crypto.HMAC(crypto.EVP_sha256(), key_b, #key_s, msg_b, #msg_s, dig, nil)')
    return src


def nim(src):
    src = _replace_span(src, '#include <CommonCrypto', 'static inline uint64_t nim_wyrand_loop', '''
#include <time.h>
#include <openssl/hmac.h>
#include <openssl/md5.h>
#include <openssl/sha.h>
static inline int64_t nim_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000000000LL + ts.tv_nsec;
}
static void nim_hmac(unsigned ignored, const void *k, size_t kn,
                     const void *m, size_t mn, void *out) {
    HMAC(EVP_sha256(), k, kn, m, mn, out, NULL);
}
''', start_count=2)
    src = _drop_lines_containing(src, 'nimInitFreq', count=2)
    src = _replace_exact(src, 'CC_SHA256', 'SHA256')
    src = _replace_exact(src, 'CC_MD5', 'MD5')
    src = _replace_exact(src, 'header: "<CommonCrypto/CommonDigest.h>"', 'nodecl', count=2)
    src = _replace_exact(src, 'importc: "CCHmac", header: "<CommonCrypto/CommonHMAC.h>"',
                         'importc: "nim_hmac", nodecl')
    return src


def lua(src):
    """Lua source runs full iteration counts directly; verify expected loops remain intact."""
    _require_exact(src, 'for i = 0, 319 do last = to_hex(sha256_raw(')
    _require_exact(src, 'for i = 0, 319 do last = to_hex(md5_raw(')
    _require_exact(src, 'for i = 1, 20000 do last = to_hex(sha256_raw(')
    _require_exact(src, 'for i = 1, 320 do last_b64e = b64_enc(s32k)')
    _require_exact(src, 'for i = 1, 320 do last_b64d = b64_dec(b64s)')
    _require_exact(src, 'for i = 1, 240 do last_he = to_hex(s32k)')
    return src


def swift(src):
    src = _replace_exact(src, 'import CommonCrypto', '')
    src = _replace_exact(src, 'CC_SHA256(', 'bench_sha256(')
    src = _replace_exact(src, 'CC_MD5(', 'bench_md5(')
    src = _replace_exact(src, 'CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA256), key, key.count,',
                         'bench_hmac(key, Int32(key.count),')
    return src
