# Linux compute and development loop

[compute.py](compute.py) runs the [multi-language programs](bench_compute_dev.py)
and the Luma self-hosted compiler on Linux x86-64 or ARM64. Use Python 3.11
or newer. Build both compilers first, put the other tools on `PATH` and
choose an available logical CPU on a quiet machine.

```sh
make
make bootstrap
taskset -c 6 python3 -B bench/bench20/compute.py \
    --rounds 3 --launches 1 --output build/compute.json
```

Choose a new output file each time. For a smaller comparison add
`--only Luma,Luma-Selfhost,C,C++,Rust`. On an exported tree without Git
metadata, supply `--revision` with the source revision. C and C++ use GCC
and G++. [Blood](../compare/calx/BLOOD.md) needs Clang and LLD. Missing
tools yield a skipped entry. Each result includes the commands with
`{root}` for the checkout and `{work}` for that entrant's temporary directory.

## What the measurements cover

* **Compute.** Each launch runs eleven [kernels](../race/kernels.py)
  with fourteen seeds each. The runner checks every answer against the
  Python reference, including all five warmups per kernel. Both Luma
  compilers use the same source with `fs.readBytes` and exact lengths
  for the three input files because the x86-64 self-host lacks `fs.readFile`.
  The [Linux timer](../race/measure.py) timestamps each checksum write.
  `kernel_samples_ms` retains nine timed samples per kernel per launch.
  `sum_ms` adds their per-kernel medians. Different machines, toolchains
  and input sizes can change the ordering.
* **Build and size.** A warmup precedes the requested number of builds.
  Trailing blank lines change between builds. Toolchain caches stay warm.
  Size covers the resulting program or Java class, excluding separately
  installed runtimes and shared libraries. Interpreters have no build row.
* **Startup.** Launch a separate tiny program that must print 42. This
  includes process creation and output. The first launch warms the cache.
* **Development loop.** Each checker must accept the valid program, reject
  an edit and then accept the restored file. `fix_cycle_ms` includes both
  file writes and both command invocations. Some entrants check syntax,
  others type-check or compile. These operations provide different guarantees.

Use only verified compute rows. Inspect errors and missing fields before
comparing other metrics. Save machine details and tool versions with the
report and follow the [comparison rules](../compare/README.md#rules-for-fair-comparisons)
before claiming a repeatable lead.

## Compare assembly compiler revisions

On pull requests into `main`, Linux CI builds the first parent of the
test merge and runs [compare_main.py](compare_main.py) on one logical CPU.
Both compilers see the same source, including the HTTP example and its
imports. To repeat the check, build the candidate here and pass a separately
built baseline. Choose a new output file.

```sh
make
python3 -B bench/bench20/compare_main.py --ci \
    --baseline ../luma-base/build/luma --output build/assembly.json
```

CI shuffles the compiler order over 60 pairs per command after three
warmups. Before timing, it runs `check` on every case with each compiler.
If the candidate rejects a case, the step fails immediately. If only the
baseline compiler rejects a case (for example, when a pull request uses a
new syntax form or builtin in `std/http` or an example), that case is
marked not comparable and skipped across all compilers; if the compute
program itself is skipped, the kernel launch comparison is skipped too.
For comparable cases it verifies stable binaries for each compiler, then
alternates launch order over 12 pairs and checks all 154 answers on every
launch. Each kernel contributes one median per launch. The summary totals
those medians within each launch so that all paired changes compare like
runs.

A warning means the median paired increase exceeded 10% in both halves
of the run and at least 75% of pairs slowed down. Check `assembly.json`
in the `linux-comparisons` artifact and repeat on a quiet machine. Timing
warnings are advisory. Incorrect results and unstable binaries fail CI.
