"""Production fixtures available in the Python standard library."""
import gzip
import hashlib
import time
import zlib
from pathlib import Path

phrase_path = Path("fixture_phrase.bin")
if phrase_path.is_file():
    data = phrase_path.read_bytes()
else:
    data = (b"Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! " * 2048)[:65536]

start = time.monotonic_ns()
for _ in range(128):
    encoded = gzip.compress(data, compresslevel=6)
print("gz_enc", time.monotonic_ns() - start)
Path("encoded.gz").write_bytes(encoded)

start = time.monotonic_ns()
for _ in range(128):
    decoded = gzip.decompress(encoded)
print("gz_dec", time.monotonic_ns() - start)
Path("decoded").write_bytes(decoded)

for label, fname in (("text", "fixture_text.bin"), ("rand", "fixture_random.bin")):
    fpath = Path(fname)
    if fpath.is_file():
        fdata = fpath.read_bytes()
        start = time.monotonic_ns()
        for _ in range(128):
            fenc = gzip.compress(fdata, compresslevel=6)
        print(f"gz_{label}_enc", time.monotonic_ns() - start)
        Path(f"encoded_{label}.gz").write_bytes(fenc)
        start = time.monotonic_ns()
        for _ in range(128):
            fdec = gzip.decompress(fenc)
        print(f"gz_{label}_dec", time.monotonic_ns() - start)
        Path(f"decoded_{label}").write_bytes(fdec)

start = time.monotonic_ns()
total = sum(zlib.crc32(data) for _ in range(4096))
print("crc32", time.monotonic_ns() - start, total)
start = time.monotonic_ns()
for _ in range(512):
    digest = hashlib.sha384(data).hexdigest()
print("sha384", time.monotonic_ns() - start, digest)
