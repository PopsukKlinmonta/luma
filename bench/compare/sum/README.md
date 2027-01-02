# Checked integer vector sums

Run on Linux x86-64 with AVX2, GCC, Rust and Python 3. From the repository root, select an available logical CPU and leave its sibling idle.

```sh
make
python3 -B bench/compare/sum/run.py --cpu 4 --rounds 40 --clang clang --json build/sums.json
```

Omit `--clang` to run without Clang. Add `--baseline /path/to/older/luma` to time a second compiler on the same Luma source. Both compilers need `Vec<i64>.sum()`. The runner prints minimum and median batch times. The JSON also records the compiler versions, commands, executable sizes and each sample in nanoseconds.

## Reading the results

Each batch fills a vector of alternating negative and positive values, sets the last element to zero and repeatedly sums the vector. The first element alternates between zero and one on each pass. A batch makes `floor(16777216 / length)` passes and prints the total. Python checks the exact output of every run, including two warmups. Each pair of rounds uses a shuffled program order followed by its reverse. Set `--seed` to change the shuffle.

- **Fixed** builds a separate executable for each length and factor. Optimizers can simplify the four-element case down to a loop over the changing first element.
- **Runtime** builds once and passes the length and factor as command-line arguments. The magnitude at index `i` is `factor ^ (i & 255)`. This keeps the data varied and makes small sums depend on the input.

Compare programs within a row. Times include process startup, allocation, initialization and output. Because Luma builds a static executable with no dynamic loader while the default GCC, Clang and Rust builds link shared libraries dynamically, `run.py` also builds a minimal one-line startup program per compiler, times it in the same shuffled rounds as a `startup` row, and records those samples under `results["startup"]` in the JSON output so the fixed startup cost can be compared directly against sub-millisecond gaps between rows. C allocates the array at its final size. Rust and Luma append to a vector. These measurements include the cost of building the input, especially for the 262,144-element case.

Before timing, `run.py` builds and runs both ordered and guarded unit tests for `sum.rs` (`rustc --test`) and `sum.c` (`-DTEST_SUM`) to verify empty/tail handling, wide-value fallback in the second 64-element block, and overflow traps.

Luma uses `--release --single-core`. C uses `-O3 -march=native` and Rust uses optimization level 3, native CPU features, checked arithmetic and one code generation unit. The ordered C and Rust loops check each signed addition. Their guarded variants use AVX2 to sum blocks of 64 when every value fits in 32 signed bits. With at most 2³⁰ values, every prefix of the accepted blocks fits in 64 bits. Starting with the first unproven block, both variants return to checked additions in order. The wide input exercises this fallback immediately.

## Results on a Ryzen 9 5950X

These medians are milliseconds per batch on Linux x86-64, logical CPU 10,
over 40 rounds with seed 203937. Lower is faster. The two Luma columns
compare the same source before and after the compiler change. For GCC
16.2, Clang 23.1 and Rust 1.100.1 each cell shows the faster median of
the ordered and guarded implementations. The machine also ran a low-rate
service test.

Note on process startup: this earlier Ryzen 9 5950X run predates the
`startup` row in `run.py`, so per-compiler startup medians are shown as
`n/a` below until re-measured on that host. Running `run.py` today prints
and records the measured `startup` medians for Luma, GCC, Clang and Rust
above the fixed and runtime rows.

| Input | Length | Factor | Luma 2f80d52 | Luma 8fff5aa | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| startup | — | — | n/a | n/a | n/a | n/a | n/a |
| fixed | 4 | 173 | 8.832 | 7.806 | 2.456 | 2.426 | 3.863 |
| fixed | 1,024 | 173 | 3.266 | 2.266 | 3.094 | 2.736 | 3.053 |
| fixed | 8,193 | 173 | 3.206 | 2.441 | 3.024 | 2.875 | 3.118 |
| fixed | 8,193 | 5,827 | 3.169 | 2.504 | 3.086 | 2.925 | 3.193 |
| fixed | 8,192 | 8,888,888,888 | 4.993 | 4.995 | 5.554 | 5.186 | 5.448 |
| fixed | 262,144 | 173 | 4.295 | 3.825 | 4.012 | 3.996 | 4.378 |
| runtime | 4 | 173 | 8.766 | 7.856 | 7.013 | 6.999 | 7.396 |
| runtime | 1,024 | 173 | 3.348 | 2.342 | 3.139 | 2.820 | 3.051 |
| runtime | 8,193 | 173 | 3.118 | 2.510 | 3.058 | 2.884 | 3.107 |
| runtime | 8,193 | 5,827 | 3.236 | 2.627 | 3.088 | 2.990 | 3.198 |
| runtime | 8,192 | 8,888,888,888 | 4.996 | 4.994 | 5.306 | 5.323 | 5.605 |
| runtime | 262,144 | 173 | 4.438 | 3.962 | 4.299 | 4.057 | 4.558 |

The four-element batches took about 10–12% less time with the new compiler.
Both C compilers and Rust still finished those batches sooner. All ten
larger cases had a lower median in the new Luma build than in the tested
C and Rust builds. Wide integers sent Luma to the ordered loop and took
about the same time as before. The results cover just these workloads.

Each single-call Luma program grew by 239 bytes. Larger programs can
save space because every checked sum shares the same SIMD code.
