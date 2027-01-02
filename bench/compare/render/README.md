# Rendering and arithmetic on one core

Build Luma and run the checks from the repository root on Linux x86-64.
The runner also requires GCC, Clang, Rust with static library support and
Python 3.9 or later.

```sh
make
python3 bench/compare/render/run.py --luma ./build/luma -n 3
```

For local measurements pick a quiet CPU and save raw nanoseconds, compiler
versions, flags and overflow settings. Vary the generator inputs and the
upper bound on trial division to check another workload.

```sh
taskset -c 4 python3 bench/compare/render/run.py -n 40 --json portable.json
taskset -c 4 python3 bench/compare/render/run.py -n 40 --native --checked \
  --seed 2147483647 --steps 2000003 --limit 100019 --json native.json
```

[One C driver](driver.c) links separately with each [Luma](workloads.lm),
[C](workloads.c) and [Rust](workloads.rs) implementation. The two rendering
algorithms come from the project's TinyKernel comparison. This suite runs
as an ordinary Linux process and includes only the renderer routines from
that experiment. It requires no kernel image, third-party application code
or emulator. Luma uses a checked release object with raw pixel stores
inside `unsafe`. C uses GCC and Clang at `-O3`. Rust uses
`-C opt-level=3 -C panic=abort` with bounds checks. `--native` enables
native CPU tuning in C and Rust. `--checked` adds the C `-ftrapv` and Rust
`-C overflow-checks=yes` controls. Their overflow rules differ.

## What each column times

- **rays** tests each pixel against each visible face. **spans** finds the
  boundaries of three nested squares per face using Q31 fixed-point edges,
  then fills each row. Both process all 1,024 camera phases at 40 × 40.
  In `workloads.lm`, the Luma scanline version (`draw_spans`) is inlined by
  hand for speed rather than split into the small struct-returning helpers
  (`orient`, `bound`, `edge_at`, `fill_span`) used in `workloads.c` and
  `workloads.rs`.
  Python computes the reference with integer projection and verifies the
  recorded checksum of the first 256 frames. Each executable compares all
  1,638,400 bytes for each renderer and 32 guard bytes on both sides of
  every image. Camera setup, clearing and comparisons sit outside the timer.
- **generator** iterates a linear congruential generator. **jump** computes
  the same final state by composing affine updates. Each timing covers 16
  consecutive seeds modulo 2³¹, each advanced 2,000,000 steps by default.
  Python checks all results with a geometric series. A compiler may elide
  intermediate updates when only the final state is observable. Use the
  explicit jump implementations to compare that algorithm directly.
- **primes** tests every possible divisor until the first factor or the
  square root. **wheel** handles 2, 3, 5 and 7 separately and tries the
  remaining divisors of the form 6k ± 1. Its 32-bit products fit for the
  supported limits. Both counts must equal a Python sieve, which gives
  9,592 primes through 100,000.

The runner shuffles program order and drops one warmup. The shared driver
times each column separately with a monotonic clock. It checks every run
and exits on a mismatch. Short CI runs check correctness. Sub-microsecond
generator timings include call and clock overhead. Record repeated
measurements on a quiet host before drawing performance conclusions.

## Measured gaps on x86-64

The [40-round samples](samples.csv) cover both the default run on
logical CPU 7 and a separate `--native --checked` run on CPU 10. Both
used an AMD Ryzen 9 5950X, Linux, Luma `639359f`, GCC 16.2, Clang 23.1
and Rust 1.100.1. Each renderer produced all 1,638,400 expected bytes
and preserved its guards on every run. The table shows default-build
medians in milliseconds.

| Workload | Luma | GCC | Clang | Rust |
| --- | ---: | ---: | ---: | ---: |
| Per-pixel, 1,024 frames | 30.4179 | 16.3329 | 15.8385 | 4.3382 |
| Scanlines, 1,024 frames | 0.8194 | 0.6241 | 0.6790 | 0.6760 |
| Trial division | 1.2232 | 4.2889 | 3.7263 | 3.7120 |
| Wheel trial division | 1.4663 | 1.2047 | 1.2756 | 1.2717 |

The second table gives medians in milliseconds from the `--native --checked`
run on CPU 10 (`render-native` in [samples.csv](samples.csv)). Builds marked
`(checked)` stop on integer overflow (`Luma` always checks signed and unsigned
overflow; `GCC-trap` and `Clang-trap` add `-ftrapv` for signed traps;
`Rust-checked` adds `-C overflow-checks=yes`):

| Workload | Luma (checked) | GCC | Clang | Rust | GCC-trap (checked) | Clang-trap (checked) | Rust-checked (checked) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Per-pixel, 1,024 frames | 30.9983 | 16.4287 | 15.6796 | 5.6623 | 98.2304 | 17.7443 | 13.4492 |
| Scanlines, 1,024 frames | 0.8393 | 0.6216 | 0.6836 | 0.6688 | 1.2216 | 0.7379 | 0.7693 |
| Trial division | 1.2431 | 4.3020 | 3.7447 | 3.7636 | 6.1593 | 3.7596 | 3.7466 |
| Wheel trial division | 1.4958 | 1.2465 | 1.2787 | 1.2888 | 1.2538 | 1.2870 | 1.2949 |

The scanline algorithm improved all four results. The per-pixel gap
is especially large against Rust. GCC's wheel implementation also
edged out Luma's best prime count. The final-state generator can skip
intermediate values. All four jump implementations took about 0.4 µs
in this run, too short to rank reliably. The renderer study excludes
LTO and PGO. These are userspace timings. They cannot establish how
fast a kernel will run under KVM.
