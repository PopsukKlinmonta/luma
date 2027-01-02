# File reads and writes

Run from the repository root with Python 3.9+, `rustc` and a built Luma compiler:

```sh
python3 bench/compare/files/run.py --rounds 11 --json files.json
python3 bench/compare/run_all.py --only files -n 5
```

On Linux, `--cpu 2` pins the process and its children to CPU 2. Choose a CPU
available on your system. Set `TMPDIR` to a directory on the filesystem you
want to measure. Add `--baseline /path/to/older/luma` to compile the same
source with an earlier compiler. `--sizes` takes byte counts, and `--cases`
selects operations.

## What is timed

Each program runs single-threaded. By default the harness builds Luma with `--release --single-core`
and Rust with `-C opt-level=3 -C target-cpu=native`. It generates
the input once, runs one warmup per case, and shuffles the order of the
programs each round. Each child signals readiness after setup. The clock
starts when the harness sends `go` and stops when it receives the result.
The median is the elapsed time per batch divided by its operation count.
This includes one exchange over pipes per batch. Small batches are noisier.

Every iteration opens the file, transfers the data and closes the handle.
Read tests check the byte count and sample the first, middle and last bytes.
The harness verifies the accumulated result and compares the entire final
output of each write batch, including every file created. The default batch
targets 32 MiB, capped at 16,384 reads, 1,024 overwrites or 256 creations.

| Case | Luma | Rust comparisons |
| --- | --- | --- |
| `read-text` | `fs.readFile` + `.len()` and byte indexing | `fs::read_to_string` and `File::read_to_string` into a cleared, reusable `String` |
| `read-helper-text` | Same as `read-text`, passing the string to a helper for the length and byte checks | Same Rust programs as `read-text`, which already use a helper |
| `read-bytes` | `fs.readBytes` into a pre-sized `Vec<u8>` | `File::read_exact` into a reusable buffer and `fs::read` into an owned vector |
| `write-text` | `fs.writeFile` alternating two strings | `fs::write` and `OpenOptions` with a size check and `write_all` |
| `write-bytes` | `fs.writeBytes` alternating the first byte | The same two Rust write strategies |
| `create-bytes` | `fs.writeBytes` to distinct, absent paths | `fs::write` to the same absent paths |

The ratio divides the fastest competing median by the best Luma median. A ratio above
1 means Luma took less time. Same-size writes start with an existing file.
Rust's `fs::write` truncates it on each open; the in-place control and Linux
x86_64 Luma keep the allocation. The difference can dominate on some filesystems.

Text fixtures contain printable ASCII without embedded NULs. Rust validates
UTF-8; Luma scans for the first NUL. The harness skips text cases beyond
`fs.readFile`'s 65,280-byte limit. Binary fixtures include arbitrary bytes.
These tests use the OS page cache and do not call `fsync`. They do not
measure cold storage latency or crash durability.

## Matched C and Rust builds

On Linux, add `--matched` for a POSIX C build with `$CC` (default GCC).
Add `--clang clang` to test both C compilers. The comparison uses
`-O3` and Rust `-C opt-level=3`. The optional `--tuned` flag adds native
CPU and native LTO builds. With `--pgo` each compiler also trains a
native LTO build on a different seed using 16,381-byte files. This needs
a compatible `llvm-profdata` matching each LLVM-based compiler (Clang
and `rustc`, e.g. the `llvm-tools` rustup component) and support for linking
with LTO. Luma keeps
its release checks. The JSON output includes build flags and samples.

```sh
for seed in 173 5827; do
  TMPDIR=/tmp python3 bench/compare/files/run.py --cpu 10 --seed "$seed" \
    --clang clang --pgo --sizes 32768 --mib 2 --rounds 40 --json "files-$seed.json"
done
```

The C program uses a reusable buffer aligned to 64 bytes. It tries both
truncation and in-place updates for existing files. Rust also tries
aligned reads. For the ASCII tests, all three languages get a byte
buffer with space for one extra byte. Luma uses `fs.readBytes` for
this control. The C and Rust controls use a single read when the first
call returns the expected length. Luma checks for EOF again.
These byte operations skip the UTF-8 validation in Rust's string APIs.
They apply to the generated ASCII files. Use the string results when
the caller needs a string.

### Warm 32 KiB files

These are median µs per operation on an AMD Ryzen 9 5950X, CPU 10,
Linux 7.4.0, tmpfs. Each of the 40 [recorded rounds](samples.csv)
contains 64 operations per variant. The CSV stores nanoseconds per batch.
Luma 0.10.12 at `a23d9f0` ran alongside GCC 16.2.0, Clang 23.1.7 and
Rust 1.100.1. The table shows the fastest median per toolchain and
lists Luma's extra byte-buffer variant separately. The two text rows
repeat the same byte-buffer controls. Only the Luma string code changes.

The last column pairs the best Luma variant with the fastest alternative.
Both choices use the overall median and stay fixed across rounds.
It reports the median percentage change in time with a 95% bootstrap
interval from 10,000 paired resamples. Negative means less time for
Luma. The intervals describe these runs and exclude uncertainty in
choosing a build.

| Seed | Operation | Luma | Luma buffer | GCC | Clang | Rust | Fastest alternative | Paired change in Luma time (95% interval) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | --- | ---: |
| 173 | read-text | 4.559 | 4.044 | 4.032 | 4.028 | 3.779 | Rust-lto-pgo-aligned | +6.66% (+5.92, +7.94) |
| 173 | read-helper-text | 4.506 | 3.979 | 3.957 | 3.943 | 3.716 | Rust-lto-pgo-aligned | +7.23% (+6.74, +8.06) |
| 173 | read-bytes | 3.613 | — | 3.741 | 3.755 | 3.665 | Rust-lto-pgo-aligned | -1.90% (-2.44, -1.30) |
| 173 | write-text | 4.808 | — | 4.955 | 4.944 | 4.991 | Clang-native-in-place | -3.02% (-3.70, -2.34) |
| 173 | write-bytes | 4.774 | — | 4.923 | 4.929 | 4.906 | Rust-lto-pgo-in-place | -2.74% (-3.98, -1.32) |
| 173 | create-bytes | 14.129 | — | 14.087 | 13.980 | 14.291 | Clang-lto-pgo | +1.06% (+0.36, +5.70) |
| 5827 | read-text | 4.543 | 4.038 | 4.018 | 4.022 | 3.750 | Rust-lto-pgo-aligned | +7.43% (+6.49, +8.11) |
| 5827 | read-helper-text | 4.513 | 4.024 | 3.964 | 3.966 | 3.738 | Rust-lto-pgo-aligned | +8.09% (+6.74, +8.71) |
| 5827 | read-bytes | 3.645 | — | 3.781 | 3.786 | 3.691 | Rust-lto-pgo | -1.06% (-1.94, -0.69) |
| 5827 | write-text | 4.837 | — | 4.973 | 4.979 | 4.972 | Rust-lto-pgo-in-place | -2.97% (-3.66, -2.29) |
| 5827 | write-bytes | 4.862 | — | 4.964 | 4.970 | 4.975 | C-lto-pgo-in-place | -3.05% (-3.93, -1.83) |
| 5827 | create-bytes | 14.111 | — | 14.066 | 13.972 | 14.320 | Clang-lto-pgo | +0.44% (+0.01, +3.71) |

Luma took about 1–2% less time on binary reads and 3% less on same-size
overwrites. Rust led both ASCII read tests. Clang led file creation by a
small margin. The first C run used an ordinary allocation that landed
16 bytes into a page. An isolated repeat took about 11 µs per binary
read at that offset and 3.4 µs with a 64-byte boundary. The table uses
the aligned implementation throughout. The filesystem, allocator and
hardware all matter for this comparison.

## Passing text to a helper

On Linux x86_64, a loop-local `const` read can reuse its buffer when a
direct helper only reads the string's length and bytes. Returning the
string, storing it or exposing its address still requires independent
storage. Run the same inline and helper checks with:

```sh
python3 bench/compare/files/run.py --baseline /path/to/older/luma \
  --cpu 2 --rounds 45 --sizes 32768 --mib 2 \
  --cases read-text read-helper-text read-bytes --json files.json
```

Intel Xeon (Sapphire Rapids) VM, Linux 6.12, ext4, CPU 2, Rust 1.101.0.
Each entry is the median **milliseconds for 64 reads of 32 KiB** across
45 rounds. Multiply the harness's µs/op by 64 and divide by 1,000.

| Case | Luma `cce0948` (ms) | Luma `6f8f402` (ms) | Rust owned (ms) | Rust reused (ms) |
| --- | ---: | ---: | ---: | ---: |
| Inline text checks | 0.2627 | 0.2616 | 0.2968 | 0.3132 |
| Text checks in helper | 1.1032 | 0.2736 | 0.3068 | 0.3160 |
| Reused byte buffer | 0.1984 | 0.1967 | 0.2477 | 0.1958 |

The helper case took 75% less time and 73% less in a second 45-round run.
Inline text and binary reads changed by less than 1% in the first run;
the repeat took 3.6% and 0.4% longer respectively.

## Linux x86_64 buffer alignment

Linux x86_64 vector payloads now start 64 bytes into the mapping. The
padding costs 48 bytes of usable capacity per mapping and can make a
near-page-sized buffer grow sooner. It keeps the first byte of a file
read aligned to a cache line on the Ryzen 9 5950X used here.

These are warm tmpfs medians in microseconds per operation on CPU 4,
with 40 timed rounds and Rust 1.99.1. The Rust column shows the fastest
Rust implementation for each row. File alignment, CPU and filesystem
can all change these results.

| Operation | Payload | Luma defe998 | Luma aligned | Rust |
| --- | ---: | ---: | ---: | ---: |
| Read text | 4 KiB | 3.590 | 2.726 | 3.553 |
| Read bytes | 4 KiB | 3.250 | 2.371 | 2.512 |
| Read text | 60 KiB | 19.524 | 5.356 | 6.638 |
| Read bytes | 60 KiB | 18.651 | 4.540 | 4.607 |
| Read bytes | 1 MiB | 287.519 | 51.162 | 79.998 |

To repeat the comparison, build commit `defe998` separately and run
`python3 bench/compare/files/run.py --cpu 4 --rounds 40 --baseline /path/to/old/luma --cases read-text read-bytes write-bytes`.

## Linux x86_64 measurements

Local test on an Intel Xeon (Sapphire Rapids) VPS, Linux 6.12, ext4, CPU 2,
Rust 1.101.0. Each timing is the median in **microseconds per operation (µs/op)**
across 11 timed rounds. **Lower is faster.** Each batch targeted 32 MiB,
subject to the caps above. The last column shows the lowest Rust median,
including the in-place and reusable-buffer variants.

| Case | Size | Luma `381da59` (µs/op) | Luma `10fc1f1` (µs/op) | Fastest Rust (µs/op) |
| --- | ---: | ---: | ---: | ---: |
| Read text | 64 B | 2.426 | 2.000 | 2.675 |
| Read bytes | 64 B | 1.817 | 1.870 | 1.903 |
| Replace text | 64 B | 186.812 | 2.402 | 2.629 |
| Replace bytes | 64 B | 163.960 | 2.475 | 2.578 |
| Create | 64 B | 11.092 | 10.777 | 10.893 |
| Read text | 4 KiB | 3.773 | 2.146 | 2.843 |
| Read bytes | 4 KiB | 1.956 | 1.835 | 1.958 |
| Replace text | 4 KiB | 167.741 | 2.382 | 2.567 |
| Replace bytes | 4 KiB | 164.842 | 2.502 | 2.724 |
| Create | 4 KiB | 12.901 | 13.932 | 12.511 |
| Read text | 60 KiB | 34.354 | 6.498 | 7.610 |
| Read bytes | 60 KiB | 4.601 | 4.632 | 4.427 |
| Replace text | 60 KiB | 352.165 | 6.799 | 7.042 |
| Replace bytes | 60 KiB | 311.008 | 6.782 | 6.628 |
| Create | 60 KiB | 37.628 | 38.749 | 36.473 |
| Read bytes | 1 MiB | 81.768 | 88.027 | 88.690 |
| Replace bytes | 1 MiB | 1732.476 | 137.855 | 140.896 |
| Create | 1 MiB | 518.196 | 520.688 | 512.874 |

Luma recorded lower medians in 13 of these 18 cases. A second run with
`--rounds 9 --mib 64 --sizes 1024 16384 32768 262144 4194304` gave lower
medians in 17 of 21 cases. Text reads led at all six tested sizes. New-file
creation was mixed: checking an open descriptor's size adds work for an
empty file. Small differences can reverse between runs on a shared VPS.

For example, 4 KiB text replacement took 172.361 µs using `std::fs::write`
and 2.567 µs with the in-place Rust implementation. Most of the gain over
the previous Luma version came from preserving the file allocation.
