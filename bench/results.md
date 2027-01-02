# Benchmark results on macOS

These [recorded measurements](macos-run.json) come from Apple M4 Max, 16 cores, Darwin 25.3.0.
The full compiler used Luma 0.11.0 based on `c3905cb` (ARM64 work recorded in 80082e7, before follow-up cache corrections).
The self-hosted rows used **0.10.12**, including the memory, I/O and build tables.
The standard library timings predate the subsequent cache corrections.
Use these as historical data. See also the [matched Linux workloads](compare/).

## Checked rebuild on Apple Silicon

A [separate run on a virtual Apple M1](compare/macos-2027-01-01/macos.json)
compared Luma 0.11.0 from the development tree with Apple Clang 17.
Both Luma compilers used `--release`. The [runner](https://github.com/luma-lang/luma/blob/edccbf4/bench/race/compare_compilers.py)
verified 154 answers against Python on every launch. Across six timed
launches after one warmup, median elapsed times were 142.885 ms for the full
compiler's output, 340.501 ms for self-hosted Luma's output and 188.268 ms
for Clang with `-O3`. These totals include all seeds, process startup,
file reads and output. The M4 Max tables below sum per-kernel medians
and use a different machine.

## Twenty languages

The [scripts and results](bench20/) cover one Apple Silicon machine running macOS.
The score averages seven ranks across compute, checking, the fix cycle, file reads
and writes, TCP and HTTP. The table lists release build time separately. Missing
measurements are excluded, so Lua, for example, has five scores.

The [fixed HTTP reply test](bench20/results_io_net.json) used one persistent
connection and the median of three rounds. Each server counts 35 received bytes
and writes a fixed 100-byte reply without parsing HTTP (no method, path, header,
or blank-line parsing). Luma recorded 72,733 responses per second and C recorded 72,085, so Luma was 0.9% faster than C.

### Compute, development tools, files and networking

**Safety settings and sort-array element widths:** Compiler safety checks and
array element widths in `quick` and `radix` vary by language.
- **Safety / optimization flags:** Luma (`--release`), C (`clang -O3 -flto`,
  unchecked), C++ (`clang++ -O3 -flto`, unchecked), Rust (`opt-level=3 lto=fat`,
  bounds checks kept), Zig (`-OReleaseFast`, safety checks disabled), Nim
  (`-d:release`, bounds and overflow checks kept; the standard library table
  below uses `-d:danger`), OCaml (`ocamlopt -O3`, uses `Array.unsafe_get` /
  `Array.unsafe_set`; `-O3` applies only with flambda), Go (bounds checks kept),
  Swift (`-O`, bounds and overflow checks kept; the standard library table below
  uses `-Ounchecked`), Blood (`--release --opt 3 --lto full`), Java (JVM bounds
  checks), and dynamic/JIT runtimes (Bun, Node.js, Deno, LuaJIT, PHP, Lua, Ruby,
  Python, Perl).
- **Sort-array element widths (`quick`, `radix`):** 32-bit integers (`int` /
  `Int32Array` / `int32_t`) in Java, Bun, Node.js, Deno, and LuaJIT; 64-bit
  integers in Luma, C, C++, Rust, Zig, Nim, OCaml, Go, Swift, and Blood; dynamic
  runtime numbers in PHP, Lua, Ruby, Python, and Perl.

| Rank | Language | Avg Rank ↓ | Compute (11 kernels) | Release Build | Check | Fix Cycle | File Read | File Write | TCP Echo | Fixed HTTP reply |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma (`0.11.0`) | `3.57` | `7.34` (#1) | `2.38` (#1) | `2.34` (#2) | `4.38` (#2) | `10.78` (#15) | `29.60` (#1) | `72,587` (#2) | `72,733` (#2) |
| 2 | LuaJIT | `4.86` | `16.67` (#15) | — | `3.13` (#3) | `5.49` (#3) | `7.92` (#1) | `31.71` (#5) | `71,788` (#6) | `77,280` (#1) |
| 3 | C (`clang -O3 -flto`) | `6.57` | `8.81` (#2) | `120.9` (#3) | `23.26` (#11) | `44.87` (#11) | `10.68` (#13) | `31.11` (#3) | `72,412` (#3) | `72,085` (#3) |
| 3 | Blood | `6.57` | `11.77` (#6) | `566.3` (#7) | `5.47` (#5) | `21.03` (#9) | `9.06` (#5) | `30.87` (#2) | `71,024` (#10) | `71,219` (#9) |
| 5 | Lua | `6.80` | `103.7` (#17) | — | `2.09` (#1) | `4.31` (#1) | `10.26` (#7) | `32.59` (#8) | — | — |
| 6 | Zig | `7.00` | `10.83` (#4) | `4,301` (#11) | `20.40` (#10) | `40.94` (#10) | `10.56` (#10) | `32.29` (#7) | `72,223` (#4) | `71,891` (#4) |
| 7 | C++ (`-O3 -flto`) | `8.57` | `10.87` (#5) | `301.5` (#6) | `215.1` (#18) | `436.0` (#18) | `10.52` (#9) | `31.21` (#4) | `72,954` (#1) | `71,890` (#5) |
| 8 | Rust (`lto=fat`) | `9.43` | `9.71` (#3) | `1,583` (#10) | `32.39` (#13) | `65.19` (#13) | `10.68` (#13) | `36.12` (#13) | `72,075` (#5) | `71,737` (#6) |
| 9 | OCaml | `10.00` | `14.33` (#12) | `131.3` (#4) | `11.36` (#9) | `18.23` (#8) | `10.58` (#12) | `33.28` (#11) | `71,491` (#8) | `71,145` (#10) |
| 10 | Bun | `10.57` | `13.29` (#11) | — | `5.57` (#6) | `10.97` (#5) | `8.85` (#4) | `38.32` (#14) | `62,589` (#17) | `64,089` (#17) |
| 11 | Python | `10.86` | `295.6` (#19) | — | `24.59` (#12) | `56.59` (#12) | `8.69` (#3) | `32.07` (#6) | `70,325` (#12) | `69,962` (#12) |
| 12 | Swift | `11.00` | `12.97` (#10) | `794.4` (#9) | `130.6` (#17) | `266.6` (#17) | `8.50` (#2) | `41.79` (#17) | `71,544` (#7) | `71,647` (#7) |
| 13 | Perl | `11.71` | `671.5` (#20) | — | `3.83` (#4) | `7.90` (#4) | `11.71` (#17) | `34.23` (#12) | `68,784` (#14) | `71,056` (#11) |
| 14 | Nim | `12.14` | `12.21` (#8) | `751.3` (#8) | `374.9` (#20) | `742.8` (#20) | `10.56` (#10) | `33.14` (#10) | `71,112` (#9) | `71,290` (#8) |
| 15 | Ruby | `12.57` | `204.3` (#18) | — | `5.62` (#7) | `11.58` (#6) | `12.37` (#18) | `33.12` (#9) | `65,850` (#15) | `66,772` (#15) |
| 16 | Go | `13.00` | `12.81` (#9) | `42.44` (#2) | `84.12` (#16) | `123.5` (#16) | `10.34` (#8) | `40.79` (#16) | `70,044` (#13) | `69,832` (#13) |
| 17 | Node.js | `14.29` | `15.67` (#13) | — | `34.79` (#14) | `75.77` (#15) | `9.31` (#6) | `51.80` (#20) | `55,359` (#18) | `69,728` (#14) |
| 18 | Deno | `15.14` | `15.78` (#14) | — | `7.65` (#8) | `14.80` (#7) | `28.08` (#20) | `50.86` (#19) | `53,305` (#19) | `53,112` (#19) |
| 18 | PHP | `15.14` | `95.86` (#16) | — | `36.16` (#15) | `72.98` (#14) | `18.21` (#19) | `39.78` (#15) | `70,817` (#11) | `66,739` (#16) |
| 20 | Java | `16.14` | `11.97` (#7) | `253.0` (#5) | `245.5` (#19) | `485.6` (#19) | `10.93` (#16) | `44.02` (#18) | `65,545` (#16) | `63,797` (#18) |

The Luma language server completed the same in-memory check and fix in
`0.21 ms`. The self-hosted compiler is
listed in its own section below.

## Standard library

On Apple Silicon, Luma ranked first in 5 of the nine tests; its average rank was 2.67. Its nine median times add up to 21.86 ms, compared with 27.89 ms for C and 29.92 ms for Rust. Node.js led MD5 (0.30 ms); C led Base64 encoding (0.15 ms); Rust led Base64 decoding (0.14 ms), hex encode/decode (0.10 ms).

The [runner](bench_stdlib/bench_stdlib_20langs.py) verifies SHA-256, MD5, HMAC,
Base64/hex output lengths and byte checksums, WyRand checksums, monotonic clock
counts, and path totals. Missing measurements are excluded from ranks and totals.

**Methodology and workload differences:**
- **Benchmark-authored code vs. standard libraries:** In **Path**, C, C++, Swift,
  Java, Nim, and Blood use a hand-written byte scanner over a reused buffer (Lua and
  LuaJIT use string patterns), whereas Luma, Zig, Go, JavaScript (Bun/Node.js/Deno),
  PHP, Ruby, Python, and OCaml call library path functions (Rust and Perl use library
  component helpers). In **Base64**, C, C++, Rust, Swift, Nim, OCaml, Blood, LuaJIT,
  and Lua use benchmark-authored encoders/decoders. In **Hex**, those same languages
  plus Zig and Java use benchmark-authored loops. In **SHA-256** and **HMAC**, Rust
  (with hardware SHA instructions), OCaml, Blood, and Lua use benchmark-authored
  implementations.
- **Clock sources (`time`):** C, C++, Rust, Zig, and Nim read the CPU counter register
  directly via inline assembly. The recorded OCaml run read the wall clock via
  `Unix.gettimeofday` (the source now uses a monotonic `clock_gettime` stub). Lua
  reads process CPU time via `os.clock`.
- **Recorded historical caveats:** In the recorded run below, Lua ran scaled iteration
  counts (`5/320` SHA-256 and MD5, `500/20,000` HMAC, `32/320` Base64, `12/240` hex)
  and extrapolated both time and totals; LuaJIT, Lua, and Perl started from an
  already-joined path string instead of joining two parts inside the loop; and the
  random number column mixed WyRand with other PRNGs without checking their output.
  The runner sources have been updated to run full counts in Lua, join paths inside
  the loop in all 20 languages, and exclude non-WyRand generators from the `rand` rank.

| Rank | Language | Avg Rank ↓ | Total (ms) | SHA-256 (10 MB) | MD5 (10 MB) | HMAC (20K) | B64 Enc (10 MB) | B64 Dec (14 MB) | Hex E+D (22.5 MB) | Rand (5M u64) | Time (2M ns) | Path (800K ops) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma (`--release`) | `2.67` | `21.86` | `3.069` (#1) | `11.29` (#5) | `2.804` (#1) | `0.542` (#5) | `0.793` (#5) | `0.796` (#4) | `0.932` (#1) | `0.595` (#1) | `1.039` (#1) |
| 2 | Rust (`opt=3 lto=fat` + NEON) | `4.56` | `29.92` | `3.656` (#14) | `11.47` (#6) | `3.162` (#2) | `0.395` (#2) | `0.658` (#1) | `0.697` (#1) | `1.031` (#2) | `0.920` (#4) | `7.933` (#9) |
| 3 | C (`clang -O3 -flto` + NEON) | `5.11` | `27.89` | `3.127` (#4) | `11.72` (#14) | `6.213` (#6) | `0.390` (#1) | `0.684` (#3) | `0.723` (#2) | `1.095` (#6) | `0.908` (#2) | `3.026` (#8) |
| 4 | C++ (`clang++ -O3 -flto` + NEON) | `6.56` | `28.36` | `3.290` (#9) | `11.88` (#17) | `6.529` (#8) | `0.425` (#3) | `0.666` (#2) | `0.783` (#3) | `1.093` (#5) | `0.924` (#5) | `2.773` (#7) |
| 4 | Zig (`-OReleaseFast`) | `6.56` | `32.86` | `3.106` (#3) | `11.58` (#8) | `3.321` (#4) | `3.360` (#15) | `2.685` (#12) | `5.038` (#7) | `1.077` (#3) | `0.909` (#3) | `1.788` (#4) |
| 6 | Nim (`-d:danger -flto`) | `7.33` | `35.41` | `3.087` (#2) | `11.58` (#8) | `6.643` (#9) | `2.435` (#9) | `2.691` (#13) | `5.142` (#9) | `1.133` (#7) | `0.945` (#6) | `1.757` (#3) |
| 7 | Swift (`-Ounchecked`) | `8.89` | `53.24` | `3.280` (#8) | `11.83` (#16) | `6.864` (#10) | `2.457` (#10) | `2.584` (#10) | `5.134` (#8) | `1.090` (#4) | `17.45` (#9) | `2.551` (#5) |
| 8 | Bun | `9.22` | `122.85` | `3.192` (#7) | `11.59` (#11) | `7.023` (#11) | `0.479` (#4) | `0.710` (#4) | `4.839` (#6) | `10.72` (#13) | `34.47` (#12) | `49.82` (#15) |
| 9 | Java (JVM C2) | `9.89` | `99.10` | `3.336` (#13) | `11.02` (#2) | `3.743` (#5) | `3.555` (#16) | `4.532` (#16) | `5.745` (#12) | `49.71` (#16) | `16.07` (#7) | `1.383` (#2) |
| 10 | Deno | `10.33` | `243.72` | `3.330` (#12) | `11.05` (#3) | `33.40` (#16) | `1.021` (#7) | `1.329` (#7) | `3.847` (#5) | `7.224` (#12) | `134.3` (#17) | `48.20` (#14) |
| 11 | Go | `10.44` | `78.16` | `3.324` (#11) | `11.55` (#7) | `3.298` (#3) | `3.063` (#14) | `3.160` (#14) | `7.863` (#13) | `1.752` (#9) | `24.44` (#11) | `19.70` (#12) |
| 12 | Node.js | `10.67` | `146.59` | `3.308` (#10) | `10.99` (#1) | `17.36` (#13) | `1.132` (#8) | `1.380` (#8) | `10.81` (#15) | `6.944` (#10) | `43.62` (#15) | `51.06` (#16) |
| 13 | LuaJIT (FFI) | `10.78` | `120.02` | `3.141` (#5) | `11.58` (#8) | `6.434` (#7) | `2.691` (#13) | `3.742` (#15) | `5.583` (#11) | `6.946` (#11) | `37.93` (#14) | `41.98` (#13) |
| 14 | Blood (`-O3 --lto full`) | `11.56` | `113.23` | `26.85` (#18) | `27.59` (#19) | `28.07` (#15) | `2.477` (#11) | `2.420` (#9) | `5.179` (#10) | `1.701` (#8) | `16.19` (#8) | `2.755` (#6) |
| 15 | PHP (OPcache JIT) | `11.89` | `131.73` | `24.82` (#17) | `11.64` (#13) | `27.00` (#14) | `0.689` (#6) | `0.917` (#6) | `10.95` (#16) | `19.61` (#15) | `22.33` (#10) | `13.76` (#10) |
| 16 | Python | `12.67` | `873.69` | `3.178` (#6) | `11.05` (#3) | `15.32` (#12) | `2.631` (#12) | `2.673` (#11) | `8.403` (#14) | `415.0` (#19) | `248.4` (#18) | `167.0` (#19) |
| 17 | OCaml (`-O3`) | `16.22` | `240.00` | `57.28` (#19) | `11.75` (#15) | `61.90` (#19) | `8.480` (#19) | `12.63` (#19) | `16.60` (#17) | `16.33` (#14) | `35.84` (#13) | `19.19` (#11) |
| 18 | Perl | `17.22` | `1,595.66` | `18.14` (#16) | `11.62` (#12) | `33.95` (#17) | `3.801` (#17) | `7.226` (#18) | `26.79` (#18) | `145.6` (#18) | `281.3` (#19) | `1,067.2` (#20) |
| 19 | Ruby (YJIT) | `17.67` | `1,152.81` | `4.130` (#15) | `12.81` (#18) | `51.24` (#18) | `5.096` (#18) | `4.793` (#17) | `48.56` (#19) | `807.7` (#20) | `81.50` (#16) | `137.0` (#18) |
| 20 | Lua | `19.33` | `5,747.44` | `1,019.5` (#20) | `416.0` (#20) | `1,122.6` (#20) | `606.8` (#20) | `373.6` (#20) | `1,617.7` (#20) | `93.14` (#17) | `441.2` (#20) | `56.90` (#17) |

### macOS x86-64 under Rosetta 2 (historical)

These historical x86-64 timings were reported under Rosetta 2 on macOS and were
not repeated in this run. The repository has no per-run samples for this
comparison. The last column divides C time by Luma time. The reported totals
differ from the sum of the rounded rows by 0.01 ms.

| Kernel | Luma x86_64 | C x86_64 (`clang -O3 -flto` + SSSE3 + CommonCrypto) | Speedup |
| --- | ---: | ---: | ---: |
| `crypto.sha256` (10 MB) | `24.84 ms` | `26.07 ms` | 1.05× faster |
| `crypto.md5` (10 MB) | `16.54 ms` | `18.89 ms` | 1.14× faster |
| `crypto.hmacSha256` (20K) | `25.01 ms` | `27.46 ms` | 1.10× faster |
| `encoding.base64Encode` (10 MB) | `1.06 ms` | `1.34 ms` | 1.26× faster |
| `encoding.base64Decode` (14 MB) | `1.72 ms` | `1.95 ms` | 1.13× faster |
| `encoding.hexEncode/Decode` (22.5 MB) | `1.74 ms` | `1.73 ms` | `0.99×` |
| `rand.u64` (5M draws) | `1.17 ms` | `1.42 ms` | 1.21× faster |
| `time.nowNs` (2M calls) | `14.19 ms` | `17.56 ms` | 1.24× faster |
| `path.*` (800K ops) | `4.33 ms` | `4.18 ms` | `0.97×` |
| Total (All 9 Kernels) | `90.61 ms` | `100.61 ms` | 1.11× (7 of 9 faster) |

## Memory and compiler footprint (22 languages)

Peak physical memory footprint (`/usr/bin/time -l`, `peak memory footprint`) and maximum resident set size for a 200,000-iteration string-churn workload and a minimal runtime; lower is better. Ranking uses the churn footprint first, then the minimum footprint and the churn time. Compiler build memory reports `/usr/bin/time -l`'s `maximum resident set size`, which covers the largest single process across the build including waited child processes (such as `clang`'s compiler backend, `ld`, `swift-frontend`, and Go's `link`) rather than the sum of processes running concurrently. Luma recorded `992.3 KB` on the churn workload (`16.90 ms`) and `992.3 KB` at minimum. Its compiler build peaked at `2.6 MB` RSS (`3.88 ms`). The self-hosted compiler's build peaked at `1.7 MB` RSS (`3.77 ms`).

**Program and sampling notes:** In the recorded macOS run, `Luma-Selfhost` built a byte-by-byte `StringBuilder` churn program (saving the last string only on the final iteration) with the default profile, whereas `Luma` used string concatenation with `--release` (the updated runner now passes `--release` to both Luma compilers). Blood also pushed bytes into a `Vec<u8>`; the remaining languages formatted or joined strings and updated `last` on every iteration. Compiler build memory and build time were measured once (1 build sample) for **Zig**, **Rust**, and **Blood**, and as the median of 3 build samples for all other compiled languages.

| Rank | Language | Churn FP | Min FP | Churn RSS | Churn Time | Compiler Build RSS | Build Time |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Luma | `992.3 KB` | `992.3 KB` | `1,312.0 KB` | `16.90 ms` | `2.6 MB` | `3.88 ms` |
| 2 | C | `992.3 KB` | `992.3 KB` | `1,344.0 KB` | `18.07 ms` | `51.1 MB` | `47.70 ms` |
| 3 | Self-hosted Luma (`0.10.12`) | `992.3 KB` | `992.3 KB` | `1,312.0 KB` | `68.82 ms` | `1.7 MB` | `3.77 ms` |
| 4 | Rust | `1,024.3 KB` | `1,040.3 KB` | `1,440.0 KB` | `10.88 ms` | `196.8 MB` | `1,333 ms` |
| 5 | Zig | `1,040.3 KB` | `1,040.3 KB` | `1,376.0 KB` | `16.29 ms` | `113.4 MB` | `86.62 ms` |
| 6 | C++ | `1,056.3 KB` | `992.3 KB` | `1,424.0 KB` | `11.60 ms` | `92.2 MB` | `212.4 ms` |
| 7 | Blood | `1,072.3 KB` | `1,024.3 KB` | `1,472.0 KB` | `13.36 ms` | `140.6 MB` | `591.5 ms` |
| 8 | Nim | `1,072.3 KB` | `1,040.3 KB` | `1,424.0 KB` | `8.22 ms` | `63.5 MB` | `325.5 ms` |
| 9 | Lua | `1,088.3 KB` | `1,040.3 KB` | `1,680.0 KB` | `32.18 ms` | `—` | — |
| 10 | Swift | `1,168.3 KB` | `1,088.3 KB` | `1,872.0 KB` | `22.87 ms` | `85.8 MB` | `184.9 ms` |
| 11 | LuaJIT | `1,552.3 KB` | `1,072.3 KB` | `2,192.0 KB` | `15.40 ms` | `—` | — |
| 12 | Perl | `1,664.3 KB` | `1,472.3 KB` | `3,808.0 KB` | `19.12 ms` | `—` | — |
| 13 | Tcl | `3,040.5 KB` | `3,024.5 KB` | `8,800.0 KB` | `95.80 ms` | `—` | — |
| 14 | OCaml | `3,632.3 KB` | `1,264.3 KB` | `4,400.0 KB` | `18.93 ms` | `47.4 MB` | `113.1 ms` |
| 15 | Python | `5,744.4 KB` | `5,728.4 KB` | `13,696.0 KB` | `45.16 ms` | `—` | — |
| 16 | Go | `8,016.5 KB` | `2,864.5 KB` | `9,376.0 KB` | `12.53 ms` | `26.9 MB` | `41.06 ms` |
| 17 | Ruby | `11,344.5 KB` | `10,896.5 KB` | `19,168.0 KB` | `46.21 ms` | `—` | — |
| 18 | PHP | `12,992.6 KB` | `12,864.6 KB` | `29,104.0 KB` | `47.12 ms` | `—` | — |
| 19 | Deno | `15,282.3 KB` | `9,889.4 KB` | `44,720.0 KB` | `16.92 ms` | `—` | — |
| 20 | Node.js | `21,442.8 KB` | `14,546.2 KB` | `46,224.0 KB` | `46.00 ms` | `—` | — |
| 21 | Bun | `26,992.7 KB` | `7,696.7 KB` | `47,792.0 KB` | `14.94 ms` | `—` | — |
| 22 | Java | `40,400.8 KB` | `22,336.8 KB` | `59,696.0 KB` | `38.89 ms` | `94.0 MB` | `200.0 ms` |

## Production crypto, GZIP and CRC32

Languages use their production crypto and compression stacks: OpenSSL and zlib
for C and C++, the Rust standard library and OpenSSL, CryptoKit and zlib for
Swift, and the language's own standard library elsewhere. Luma uses its
zero-dependency built-ins. Missing measurements are excluded, so a language that
skipped a test can rank above one that ran every test.

**GZIP compression levels and sizes:** Different implementations trade compression
ratio for speed, and each language decodes its own compressed stream. Compression
levels for the entries below: C (zlib level 6 (default)), Luma (fixed Huffman), Python (gzip.compress (level 9)), C++ (zlib level 6 (default)), Bun (zlib default), Ruby (zlib level 6 (default)), Go (compress/gzip default (level 6)), PHP (zlib level 6 (default)), Swift (zlib level 6 (default)), Node.js (zlib level 6 (default)), Deno (zlib level 6 (default)), Java (java.util.zip default (level 6)). The historical recorded timings
used only a 63-byte repeated phrase padded to 64 KiB (where Luma wrote `841 B` vs
`292 B` for zlib level 6 and `521 B` for zlib level 1). The updated runner also
benchmarks a non-repeated 64 KiB synthetic log/text fixture (zlib level 6 output
`23,935 B`, ~2.7:1 ratio) alongside a `C (zlib -1)` row and verifies every output
digest and decoded stream.

**X25519 key derivation:** In the recorded historical run below, **Java**, **Bun**,
**Node.js**, and **Deno** generated random X25519 key pairs on each iteration,
whereas **Luma**, **C**, **C++**, **Rust**, **Zig**, **Go**, and **Swift** derived
the public key from one fixed private key. The updated runner derives and verifies
the RFC 7748 test-vector public key from the same fixed private key across all
languages.

Luma led GZIP Enc, GZIP Dec, CRC32; C led AES-GCM; PHP led ChaCha20; Bun led X25519; Swift led SHA-384.

| Rank | Language | Avg Rank ↓ | Total (ms) | GZIP Size (phrase) | GZIP Enc | GZIP Dec | CRC32 | AES-GCM | ChaCha20 | X25519 | SHA-384 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | C | `2.57` | `73.15` | `292 B` | `12.13` (#4) | `1.011` (#2) | `5.895` (#3) | `5.998` (#1) | `14.69` (#2) | `15.85` (#4) | `17.57` (#2) |
| 2 | Luma | `3.43` | `53.95` | `841 B` | `0.544` (#1) | `0.526` (#1) | `3.387` (#1) | `7.045` (#6) | `17.07` (#7) | `7.401` (#2) | `17.98` (#6) |
| 3 | Python | `4.00` | `37.36` | `292 B` | `12.09` (#3) | `1.481` (#5) | `6.155` (#5) | — | — | — | `17.64` (#3) |
| 4 | C++ | `5.71` | `76.48` | `292 B` | `13.44` (#11) | `1.040` (#3) | `6.645` (#7) | `6.326` (#3) | `15.01` (#3) | `15.99` (#5) | `18.02` (#8) |
| 5 | Bun | `6.00` | `62.42` | `520 B` | `3.118` (#2) | `2.987` (#11) | `22.55` (#10) | `9.052` (#7) | — | `6.829` (#1) | `17.89` (#5) |
| 6 | Ruby | `6.33` | `64.93` | `292 B` | `12.45` (#5) | `2.544` (#9) | `5.859` (#2) | `10.73` (#9) | `15.25` (#4) | — | `18.10` (#9) |
| 7 | Rust | `7.00` | `65.26` | — | — | — | `7.510` (#9) | `7.042` (#5) | `16.11` (#5) | `16.48` (#6) | `18.12` (#10) |
| 7 | Go | `7.00` | `83.88` | `299 B` | `12.98` (#7) | `1.792` (#6) | `22.62` (#11) | `6.684` (#4) | — | `21.98` (#10) | `17.82` (#4) |
| 7 | PHP | `7.00` | `542.3` | `292 B` | `12.64` (#6) | `2.005` (#7) | `455.9` (#13) | `6.051` (#2) | `14.24` (#1) | — | `51.47` (#13) |
| 10 | Swift | `7.29` | `104.4` | `292 B` | `14.06` (#12) | `1.287` (#4) | `6.820` (#8) | `9.106` (#8) | `35.51` (#9) | `20.30` (#9) | `17.32` (#1) |
| 11 | Node.js | `7.86` | `85.73` | `292 B` | `13.00` (#8) | `2.908` (#10) | `6.282` (#6) | `10.98` (#10) | `16.63` (#6) | `17.91` (#8) | `18.01` (#7) |
| 12 | Deno | `9.00` | `672.6` | `292 B` | `13.11` (#9) | `3.344` (#12) | `5.914` (#4) | `547.1` (#13) | `23.92` (#8) | `10.39` (#3) | `68.86` (#14) |
| 13 | Java | `10.71` | `478.0` | `292 B` | `13.12` (#10) | `2.016` (#8) | `23.00` (#12) | `287.3` (#12) | `52.55` (#11) | `80.43` (#11) | `19.61` (#11) |
| 14 | Zig | `10.80` | `583.2` | — | — | — | `457.6` (#14) | `20.85` (#11) | `42.57` (#10) | `16.83` (#7) | `45.32` (#12) |

## Self-hosted compiler

This run used an older [self-hosted compiler](../compiler_selfhost/) before removal of its incorrect ARM64 optimizations. Its times cannot establish current performance. This comparison uses the same eleven compute kernels as the table above. The self-hosted compiler recorded `6.72 ms` against `7.34 ms` for the full compiler, and checked the source in `1.98 ms` against `2.34 ms`. Both produced `16.3 KB` executables.

| Compiler / Language | Compute (11 kernels) | Build | Check | Fix Cycle | File Read | TCP Echo | Fixed HTTP reply | Binary Size |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Luma (`build/luma`) | `7.34 ms` | `2.38 ms` | `2.34 ms` | `4.38 ms` | `10.78 ms` | `72,587` | `72,733` | `16.3 KB` |
| Self-hosted Luma (`0.10.12`) | `6.72 ms` | `2.44 ms` | `1.98 ms` | `3.66 ms` | `10.35 ms` | `72,758` | `77,432` | `16.3 KB` |
| C (`clang -O3 -flto`) | `8.81 ms` | `120.9 ms` | `23.26 ms` | `44.87 ms` | `10.68 ms` | `72,412` | `72,085` | `33.4 KB` |
| Zig (`-OReleaseFast`) | `10.83 ms` | `4,301 ms` | `20.40 ms` | `40.94 ms` | `10.56 ms` | `72,223` | `71,891` | `372.2 KB` |
| Rust (`opt=3 lto=fat`) | `9.71 ms` | `1,583 ms` | `32.39 ms` | `65.19 ms` | `10.68 ms` | `72,075` | `71,737` | `418.4 KB` |
| Swift | `12.97 ms` | `794.4 ms` | `130.6 ms` | `266.6 ms` | `8.50 ms` | `71,544` | `71,647` | `54.4 KB` |
| C++ (`clang++ -O3 -flto`) | `10.87 ms` | `301.5 ms` | `215.1 ms` | `436.0 ms` | `10.52 ms` | `72,954` | `71,890` | `35.2 KB` |
| Go | `12.81 ms` | `42.44 ms` | `84.12 ms` | `123.5 ms` | `10.34 ms` | `70,044` | `69,832` | `1.5 MB` |
| Blood (`--opt 3 --lto full`) | `11.77 ms` | `566.3 ms` | `5.47 ms` | `21.03 ms` | `9.06 ms` | `71,024` | `71,219` | `164.6 KB` |
| OCaml (`ocamlopt -O3`) | `14.33 ms` | `131.3 ms` | `11.36 ms` | `18.23 ms` | `10.58 ms` | `71,491` | `71,145` | `1012.9 KB` |
| Java | `11.97 ms` | `253.0 ms` | `245.5 ms` | `485.6 ms` | `10.93 ms` | `65,545` | `63,797` | `4.2 KB` (`.class`) |
| Nim | `12.21 ms` | `751.3 ms` | `374.9 ms` | `742.8 ms` | `10.56 ms` | `71,112` | `71,290` | `70.9 KB` |

## HTTP frameworks

The [HTTP/1.1 benchmark](bench_frameworks/results_frameworks.json) used 64
connections, 4 load-generator threads and 2 seconds per endpoint. Each request
rate is in responses per second. The last column measures JSON responses with a
pipeline depth of 16. The other columns use keep-alive with one request at a
time per connection. Every framework reported zero errors. Each number in this recorded run comes from a single 2-second run per endpoint in fixed order (not repeated or shuffled). `WORKERS` was set only for Lumora (1 worker for `Lumora (Luma 1c)` and 4 workers for `Lumora (Luma 4c)`); JavaScript runtimes ran single-process; Go servers (Fiber, Gin, net/http) and Rust Axum ran with their default multi-core concurrency (all available host cores, no `GOMAXPROCS` cap). The Cold Start column is omitted for this historical run because newly rebuilt binaries (Lumora 1c and Go) were timed on their first macOS launch without a warmup run.

Lumora (Luma 1c) recorded the highest rate on all five measurements and used the least resident memory (`1.81 MB`); Express (Node 22) used the most (`193.61 MB`).

| Framework | RSS Memory | `GET /` (Text) | `GET /json` | `GET /api/users/:id` | `POST /api/users` | Pipelined (d=16) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Lumora (Luma 1c) | `1.81 MB` | `273,655` | `290,735` | `278,566` | `267,538` | `3,713,480` |
| Lumora (Luma 4c) | `2.70 MB` | `227,908` | `223,241` | `224,353` | `229,640` | `3,531,136` |
| ElysiaJS (Bun) | `161.16 MB` | `229,930` | `222,267` | `206,660` | `136,630` | `43,557` |
| Hono (Bun) | `72.81 MB` | `220,969` | `195,298` | `169,572` | `130,946` | `41,856` |
| Bun.serve (Raw) | `45.88 MB` | `258,490` | `231,836` | `213,765` | `161,078` | `516,184` |
| Hono (Deno) | `57.56 MB` | `220,718` | `212,666` | `195,184` | `139,136` | `324,928` |
| Fastify (Node 22) | `89.98 MB` | `119,444` | `115,770` | `110,852` | `89,996` | `188,192` |
| Express (Node 22) | `193.61 MB` | `24,235` | `23,706` | `23,524` | `21,736` | `27,848` |
| Go Fiber (v2) | `24.61 MB` | `188,162` | `187,644` | `188,350` | `189,071` | `1,082,680` |
| Go Gin | `36.47 MB` | `180,560` | `175,994` | `176,450` | `176,107` | `420,548` |
| Go net/http | `27.12 MB` | `180,498` | `179,178` | `177,332` | `168,718` | `385,108` |
| Rust Axum (Tokio) | `6.52 MB` | `211,044` | `208,896` | `209,066` | `206,322` | `1,445,665` |

## Compiler latency and binary size (quick check)

`bench/desktop.py` builds the same hello and fib programs and reports the
compiler's own size, the produced binaries and 50 warm builds. Recorded output:

```text
Compiler size 1287240 B
scripts/hello.lm 16673 B
scripts/fib.lm 16673 B
50 builds, median 2.259 ms, min 2.022 ms
mbr_boot/src/main.lm 512 B
```

Build time and binary size for the compute program from the original run follow.
The self-hosted build used the default profile.

| Language | Build (ms) | Binary Size |
| --- | ---: | ---: |
| Luma (`0.11.0`) | `2.38` | `16.3 KB` |
| Self-hosted Luma (`0.10.12`) | `2.44` | `16.3 KB` |
| Go | `42.44` | `1.5 MB` |
| C (`clang -O3 -flto`) | `120.9` | `33.4 KB` |
| OCaml | `131.3` | `1012.9 KB` |
| Java | `253.0` | `4.2 KB` (`.class`) |
| C++ (`-O3 -flto`) | `301.5` | `35.2 KB` |
| Blood | `566.3` | `164.6 KB` |
| Nim | `751.3` | `70.9 KB` |
| Swift | `794.4` | `54.4 KB` |
| Rust (`lto=fat`) | `1,583` | `418.4 KB` |
| Zig | `4,301` | `372.2 KB` |

## Reproducing the suite

From the repository root (see [bench/bench_frameworks/README.md](bench_frameworks/README.md)
for pinned HTTP framework dependency setup):

```sh
make
make dist-compilers
build/luma -V
build/dist/luma-macos-arm64 -V
python3 bench/bench20/bench_compute_dev.py --output /tmp/compute_dev.json
python3 bench/bench20/bench_io_net.py --output /tmp/io_net.json
python3 bench/bench20/bench_memory_all.py --output /tmp/memory_22langs.json
python3 bench/bench_stdlib/bench_stdlib_20langs.py --output /tmp/stdlib.json
python3 bench/bench_stdlib/bench_prod_crypto_gzip.py --output /tmp/crypto.json
python3 bench/bench_frameworks/run_bench_frameworks.py --work /tmp/fw_bench --output /tmp/frameworks.json
python3 bench/desktop.py --luma build/luma > bench/bench20/results_compiler_quick.txt
```

Run each suite on an otherwise idle machine. Record the actual CPU, full compiler
base, local changes, both compiler versions, run notes, and input digests in
`bench/macos-run.json` before running `python3 bench/make_results.py`.
Rendering the checked-in results requires only Python and the recorded inputs.
