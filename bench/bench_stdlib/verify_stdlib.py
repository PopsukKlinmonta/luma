"""Shared output verification for the macOS and Linux standard library benchmarks."""

from __future__ import annotations

import base64
import hashlib
import hmac as py_hmac
import math
import random
import zlib

BENCH_KEYS = ["sha256", "md5", "hmac", "b64_enc", "b64_dec", "hex_ed", "rand", "time", "path"]

_buf = bytearray(((i * 31 + 17) & 255) for i in range(32768))
_buf[0] = 319 & 255
_s32k = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+-" * 512
_b64_ref = base64.b64encode(_s32k)
_hex_ref = _s32k.hex().encode()
_key = b"0123456789abcdef0123456789abcdef"
_msg = (
    b"The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
    b"The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog. "
    b"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcd"
)

EXPECTED_SHA = hashlib.sha256(_buf).hexdigest()
EXPECTED_MD5 = hashlib.md5(_buf).hexdigest()
EXPECTED_HMAC = py_hmac.new(_key, _msg, hashlib.sha256).hexdigest()
EXPECTED_B64E_SUM = 43692 * 320
EXPECTED_B64D_SUM = 32768 * 320
EXPECTED_HEX_SUM = (65536 + 32768) * 240
EXPECTED_TIME_OK = 2000000
EXPECTED_PATH_SUM = (38 + 7 + 30 + 3) * 200000  # 15,600,000
# Seed 123456789, XOR of 5,000,000 WyRand u64 draws.
EXPECTED_WYRAND = 3889849997205173718


def byte_checksum(data: bytes) -> int:
    """Deterministic polynomial byte checksum mod 1_000_000_007 (fits in signed 53-bit int)."""
    h = 0
    for b in data:
        h = (h * 131 + b) % 1_000_000_007
    return h


EXPECTED_B64E_CHK = byte_checksum(_b64_ref)
EXPECTED_B64D_CHK = byte_checksum(_s32k)
EXPECTED_HEX_ENC_CHK = byte_checksum(_hex_ref)
EXPECTED_HEX_DEC_CHK = byte_checksum(_s32k)
EXPECTED_HEX_CHK = f"{EXPECTED_HEX_ENC_CHK}:{EXPECTED_HEX_DEC_CHK}"

STDLIB_CONTENT_CHECKSUMS = {
    "b64_enc": str(EXPECTED_B64E_CHK),
    "b64_dec": str(EXPECTED_B64D_CHK),
    "hex_ed": EXPECTED_HEX_CHK,
}

STANDARD_EXPECTED = {
    "sha256": EXPECTED_SHA,
    "md5": EXPECTED_MD5,
    "hmac": EXPECTED_HMAC,
    "b64_enc": EXPECTED_B64E_SUM,
    "b64_dec": EXPECTED_B64D_SUM,
    "hex_ed": EXPECTED_HEX_SUM,
    "rand": EXPECTED_WYRAND,
    "time": EXPECTED_TIME_OK,
    "path": EXPECTED_PATH_SUM,
}

WYRAND_LANGS = {
    "Luma", "C", "C++", "GCC", "Clang", "G++", "Rust", "Go", "Java", "Zig", "Nim", "Swift",
}
NON_WYRAND_LANGS = {
    "Blood", "OCaml", "Bun", "Node", "Node.js", "Deno", "LuaJIT", "Lua",
    "PHP", "Ruby", "Python", "Python3", "Perl",
}


def is_wyrand_lang(name: str) -> bool:
    """Return True if `name` uses the shared WyRand generator (or is a generic test label)."""
    base = name.split()[0] if name else ""
    if name in NON_WYRAND_LANGS or base in NON_WYRAND_LANGS:
        return False
    return True


def checked_times(
    output: str,
    expected: dict[str, object],
    *,
    content_checksums: dict[str, str] | None = None,
    require_content_checksums: bool = False,
) -> dict[str, float]:
    """Parse and strictly validate benchmark timing lines without using assert."""
    values: dict[str, float] = {}
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) < 2:
            raise ValueError(f"malformed timing line: {raw_line!r}")
        name, ns_str = parts[0], parts[1]
        if name in values:
            raise ValueError(f"duplicate timing row for {name!r}: {raw_line!r}")
        if name not in expected:
            raise ValueError(f"unexpected timing row {name!r}: {raw_line!r}")
        try:
            ns_val = float(ns_str)
        except ValueError as exc:
            raise ValueError(f"non-numeric timing for {name!r}: {ns_str!r}") from exc
        if not math.isfinite(ns_val) or ns_val <= 0.0:
            raise ValueError(f"invalid non-positive or non-finite timing for {name!r}: {ns_str!r}")

        exp_val = expected[name]
        rest = parts[2:]
        if content_checksums and name in content_checksums:
            if not rest:
                raise ValueError(f"{name} missing checksum output")
            primary = rest[0]
            if exp_val is not None and primary != str(exp_val):
                raise ValueError(f"{name} gave {primary!r}, expected {exp_val!r}")
            if len(rest) >= 2:
                got_chk = rest[1]
                if got_chk != content_checksums[name]:
                    raise ValueError(
                        f"{name} byte checksum mismatch: got {got_chk!r}, expected {content_checksums[name]!r}"
                    )
            elif require_content_checksums:
                raise ValueError(f"{name} missing output byte checksum")
        else:
            got = " ".join(rest)
            if exp_val is not None and got != str(exp_val):
                raise ValueError(f"{name} gave {got!r}, expected {exp_val!r}")
            if exp_val is None and name == "rand":
                # Even non-WyRand generators must emit an integer checksum
                if len(rest) != 1:
                    raise ValueError(f"rand gave invalid checksum: {rest!r}")
                try:
                    int(rest[0])
                except ValueError as exc:
                    raise ValueError(f"rand checksum is not an integer: {rest[0]!r}") from exc

        values[name] = ns_val / 1e6

    if values.keys() != expected.keys():
        missing = sorted(expected.keys() - values.keys())
        raise ValueError(f"missing outputs {missing}")
    return values


def make_gzip_fixtures() -> dict[str, bytes]:
    """Build deterministic 64 KiB fixtures for gzip benchmarks:
    - phrase: repeated 63-byte phrase (historical fixture)
    - text:   synthetic mixed log/JSON lines from fixed seed (zlib level 6 ratio < 10:1)
    - random: deterministic pseudo-random bytes (incompressible)
    """
    phrase = (b"Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! " * 2048)[:65536]

    rng_text = random.Random(20260101)
    methods = ("GET", "POST", "PUT", "DELETE", "PATCH")
    paths = ("/api/v1/users", "/api/v1/orders", "/api/v2/items", "/health", "/metrics", "/auth/token", "/search")
    agents = ("Mozilla/5.0", "curl/8.7.1", "Go-http-client/2.0", "python-httpx/0.27", "luma-client/0.12")
    statuses = (200, 201, 204, 304, 400, 401, 403, 404, 429, 500, 502, 503)
    chunks: list[bytes] = []
    total = 0
    seq = 0
    while total < 65536:
        seq += 1
        ip = f"{rng_text.randint(10, 223)}.{rng_text.randint(0, 255)}.{rng_text.randint(0, 255)}.{rng_text.randint(1, 254)}"
        req_id = f"{rng_text.getrandbits(64):016x}"
        lat_us = rng_text.randint(40, 98500)
        sz = rng_text.randint(64, 65535)
        tok = "".join(rng_text.choices("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_", k=18))
        line = (
            f"2026-01-{(seq % 28) + 1:02d}T{seq % 24:02d}:{(seq * 7) % 60:02d}:{(seq * 13) % 60:02d}.{rng_text.randint(0, 999):03d}Z "
            f"req={req_id} ip={ip} method={rng_text.choice(methods)} path={rng_text.choice(paths)}/{rng_text.randint(1, 99999)} "
            f"status={rng_text.choice(statuses)} bytes={sz} lat_us={lat_us} ua={rng_text.choice(agents)} tok={tok}\n"
        ).encode("ascii")
        chunks.append(line)
        total += len(line)
    text = b"".join(chunks)[:65536]

    rng_rand = random.Random(20270101)
    rand_bytes = rng_rand.randbytes(65536)

    return {"phrase": phrase, "text": text, "random": rand_bytes}


def fixture_digests(fixtures: dict[str, bytes]) -> dict[str, str]:
    return {k: hashlib.sha256(v).hexdigest() for k, v in fixtures.items()}


def prod_reference_values(phrase: bytes) -> dict[str, object]:
    """Reference outputs for the production crypto/CRC32/SHA-384/X25519 benchmarks."""
    return {
        "crc32_sum": zlib.crc32(phrase) * 4096,
        "sha384_hex": hashlib.sha384(phrase).hexdigest(),
        "x25519_hex": "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
        # SHA-256 of final ciphertext || 16-byte tag using counter nonce iv[10..11] = i
        # (i=1023 for AES-128-GCM, i=511 for ChaCha20-Poly1305)
        "aes_gcm_sha256": "cfc7318ab2b39bfcd0edec418ccb4c1507b0bf5de902826d4360b6fdf04901b1",
        "chacha_sha256": "5b84b412a95c52640111a64dbf8be188f793c36e133267bdc92312516a9d69ea",
    }

