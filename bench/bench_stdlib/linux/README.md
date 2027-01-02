# Linux standard library and production benchmarks

Build Luma, choose one available CPU, and run from the repository root.
The runner refuses to overwrite an existing report.

```sh
make
taskset -c 8 python3 -B bench/bench_stdlib/run_linux.py \
  --rounds 5 --json build/stdlib-linux.json
```

Use `--suite stdlib` or `--suite production` to run one suite. For a
smaller offline comparison use `--only Luma GCC Rust Go Python`. C, C++
and Rust use the system OpenSSL and zlib development packages through
`pkg-config`. Rust needs GCC to build [the shared library bindings](libraries.c).
Swift uses Foundation and a [header for OpenSSL](swift.h) in place of
CommonCrypto. To measure Swift separately, add `--suite stdlib --only Swift`.
Keep separately collected results out of paired comparisons.
The runner looks up the other compilers and interpreters on `PATH`.
No network service or package download is part of either benchmark.

A warmup precedes the measured rounds. Each round rotates the order of
the programs and uses a new directory for each sample. The results include
compiler versions, build commands, affinity, raw times and medians in
milliseconds. Timing excludes compilation and process startup. A build
failure, runtime error or incorrect result makes the command exit with
status 1 after recording the other measurements. Inspect `failures`
before comparing times. Only complete sets of samples count toward medians.
Follow the [comparison rules](../../compare/README.md#rules-for-fair-comparisons)
before claiming a lead.

## Standard library

The [original workloads](../bench_stdlib_20langs.py) supply the inputs
and most programs. [Linux adapters](ports.py) replace Apple-specific
libraries and clocks. Lua runs the full iteration counts. GCC and Clang
compile the C driver separately. G++ compiles its C++ variant. Rust,
C and C++ call the same native library bindings for hashing and encoding.
These are library throughput measurements. The drivers have their own
clock, path and random number loops.

The runner checks final SHA-256, MD5 and HMAC digests, total encoding
lengths, path length sums and the count of nondecreasing timestamps.
The WyRand comparison requires the same seed and checksum for all five
million draws. Programs that use a different generator are omitted from
that comparison. Clock APIs vary, including CPU time in Lua. Some original
path tests start with a joined path. Treat these as implementation-specific
measurements. The runner reports configurations, so a second C compiler
or JavaScript runtime does not add another language.

## Production workloads

Each program reads three deterministic 64 KiB fixture files verified by SHA-256
before the first run: the repeated 63-byte phrase (`fixture_phrase.bin`),
synthetic mixed log/JSON text from a fixed seed (`fixture_text.bin`, zlib
level 6 compression ratio ~2.7:1), and pseudo-random bytes (`fixture_random.bin`,
incompressible). CRC32, ciphers and SHA-384 use `fixture_phrase.bin` and public
test vectors. No production keys are needed.

| Operation | Repetitions | Check outside timing |
| --- | ---: | --- |
| Gzip encode and decode (`phrase`, `text`, `random`) | 128 each | Python decodes each final stream for all three fixtures. Both decoded buffers must match all 65,536 original bytes. |
| IEEE CRC32 | 4,096 | Sum against Python zlib |
| AES-128-GCM | 1,024 | Digest of the final ciphertext and tag |
| ChaCha20-Poly1305 | 512 | Digest of the final ciphertext and tag |
| X25519 public key derivation | 1,000 | RFC 7748 public key |
| SHA-384 | 512 | Full digest against Python hashlib |

Encryption uses a counter in the last two nonce bytes. The ciphertext
checksums were cross-checked with OpenSSL and Node. Luma runs ChaCha in
its own process so a failure cannot invalidate the other measurements.
The report records each compressor's output sizes for all three fixtures in
`gzip_bytes` (`phrase`, `text`, `random`).

To keep all production drivers comparable:
- Every gzip driver whose library supports compression levels explicitly
  passes level 6 (Python, Node/Bun/Deno, Go, and the shared C/C++/Rust zlib
  binding); Luma uses fixed Huffman with no configurable level.
- All drivers perform zero untimed calls before each timed loop; the runner
  performs a full warmup round before the measured rounds.
- All drivers that measure AES-128-GCM set the key on every timed call
  (matching Luma's stateless `crypto.aes128GcmEncrypt` API).

Go uses the standard library and omits ChaCha. The JavaScript drivers omit
X25519, and Bun also omits ChaCha because the tested runtime lacks that
cipher. Python measures gzip, CRC32 and SHA-384. A missing metric has no
timing and does not count as a win.
