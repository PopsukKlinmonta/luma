# Building Luma with Luma

Run these commands from the repository root on Linux x86-64.

```sh
make bootstrap
./build/luma-selfhost -V
./build/luma-selfhost build --release examples/scripts/hello.lm -o build/hello
./build/hello
```

The first build uses the full compiler from `make` and needs Make, GNU
binutils and Python 3. Later builds use `build/luma-selfhost` as their
starting compiler. After editing the compiler sources, run `make bootstrap`
again. The previous executable stays in place if verification fails.

To start from an existing Luma executable, supply its path. This path also
works in a clean checkout without building the assembly compiler.

```sh
make bootstrap BOOTSTRAP_SEED=/path/to/luma
make selfhost-parity
```

The Linux x86-64 release of 0.10.12 predates `Vec.zeroed` and has a smaller
parser arena. For that release, the bootstrap tool builds a temporary
Linux x86-64 compiler with fixed arenas and explicit vector initialization.
This keeps calls within the older six-word argument limit. That stage
omits unused emitters and rejects several extensions the compiler sources
do not need, including match expressions, pipelines, lambdas and generic
specialization. It skips optional instruction selection and temporary
string optimizations to fit the legacy parser. The bridge and earlier
self-hosted seeds without descriptor I/O build stage 1 with the editor
commands disabled. Stages 2 and 3 always use the complete sources for
the host. All temporary sources live in an isolated directory. To start
over with the current full compiler, run
`make bootstrap BOOTSTRAP_SEED=build/luma`.

## What bootstrap checks

1. The starting compiler builds stage 1 from the checkout.
2. Stage 1 builds stage 2 with `--release`. Stage 2 builds stage 3 from
   the same sources with the same flags.
3. The tool compares stages 2 and 3 byte for byte, verifies the compiler
   version and host, then checks, builds and runs the hello example with stage 3.
4. It installs stage 3 as `build/luma-selfhost` with an atomic rename.

This checks that the compiler can reproduce itself. Language support and
program behavior need separate tests. The full compiler in `build/luma`
remains the default for ordinary projects.

## Editor commands on Linux x86-64

The self-hosted compiler formats Luma source in-process. It accepts
`fmt FILE...` to update files in place, `--check` to report every changed
file and exit 1, `--stdout` to print the formatted files in order, or
`--stdin` to read and write a pipe. Without explicit files it uses
`src/main.lm` in a project with a `luma.toml`. It checks all flags before
writing and rejects inputs of 256 MiB or larger. Formatting preserves the
contents of multiline templates, including spaces and line endings.
`fmt --help` and `lsp --help` also accept `-h` and work without a companion.

```sh
build/luma-selfhost fmt --check src/main.lm
build/luma-selfhost fmt --stdin < src/main.lm
build/luma-selfhost lsp
```

Only `lsp` needs the full compiler. Install it as `luma` in the same
trusted directory as `luma-selfhost`. A normal `make` followed by
`make bootstrap` provides this layout. The launcher resolves the running
executable via `/proc/self/exe` and replaces the process with the sibling
compiler's language server over stdio. It uses a fixed argument list and
does not search the project directory or `PATH`. Missing or self-referential
companions produce an error on stderr. Checking, building and formatting
remain available without a companion.

The Linux x86-64 backend supports `fs.openRead`, `fs.openWrite`,
`fs.openAppend`, `fs.read`, `fs.write` and `fs.close`. Unsafe inline
assembly supports `nop`, `pause`, `mfence` and `.byte 0xNN` on this target.
Run `python3 tools/selfhost_editor.py` with GNU as after changing the stream
templates in `compiler/backend/x86_64/modules/rt_str_collections.inc` or
the launcher in `src/entry/lsp_linux.s`. The generated Luma files are
checked in so normal bootstraps from Luma do not need an assembler.

## Current language coverage

Linux x86-64 and ARM64 pass all 101 paired programs in `tests/run`
in both debug and release. The default suite discovers every `.out`
fixture. Use `make selfhost-parity` to run those checks separately.

On Linux x86-64, the compiler checks and builds all 17 native examples
in [the example runner](../tools/run_examples.py). Tests run the 11
runnable examples, including a TCP/UDP variant with local test ports.
Additional tests cover file and directory operations, process output,
HTTP requests split across reads and Healthcheck in watch mode.

The x86-64 and ARM64 Linux backends check arithmetic overflow, division
by zero, shifts and indexing in both profiles. Debug messages include the
file, line and column. Release messages name the function and its definition.
Bounds messages include the failing index and length, including for grouped
stores, byte copies and strided dot products. An invalid destination traps
before a call on the right-hand side can have side effects. Explicit wrapping
operators retain their wrapping behavior. A failed assertion evaluates its
optional message only on failure.

The [runtime tests](../tests/cli/selfhost_runtime.py) check 235 debug and
release cases, including panics. With the full compiler available they
compare stdout, stderr and exit status 101 on both Linux targets. They
also check 132 mixed expressions against the [operator precedence rules](../docs/ai/parts/syntax.md#operators-precedence-low--high-same-as-rust).
The [diagnostic tests](../tests/cli/selfhost_diagnostics.py) compare
the first error code, message, file, line and column on 19 invalid programs
in both `check` and release builds. They also test nested imports, borrowed
vector arguments, file changes in batch mode and nearby valid programs.
Compact hosts and some other diagnostics still report only a line number.

The [ARM64 runner](../tests/cli/selfhost_arm64_pairs.py) tests both
profiles and identifies regressions by fixture name. To test the compiler
itself under QEMU on a Linux x86-64 machine, run

```sh
python3 tools/bootstrap.py --seed build/luma-selfhost --host linux-arm64 --output build/luma-arm64
python3 tests/cli/selfhost_arm64_pairs.py build/luma-arm64 --compiler-runner qemu-aarch64
```

These tests cover generic records and functions, captured callbacks,
vectors of records, optional values, results, maps, sets, JSON, regular
expressions and socket operations. They exercise a subset of the language.
For example, generic declarations and closures support at most three
type parameters and three arguments respectively. Generic callback
inference currently handles unary signatures of the form `(T) => U`.
On Linux x86-64 and Linux ARM64, `Map<K, V>` and `Set<K>` accept `str`,
`bool`, and all integer types (`i8`..`i64`, `u8`..`u64`) as keys, and
`Map<K, V>` additionally accepts `f32` and `f64` as values; `Map.get(k)`
returns an optional `V?` that can be stored, compared with `null`, or
unwrapped with `??`. Struct fields of type `str?` (8 bytes, nullable
pointer), `Struct?` (16 bytes, flag plus pointer to a boxed payload),
and closure fields such as `(i64) => i64` (8 bytes, single pointer) have
a different size and layout than in the full compiler (16 bytes for
`str?` and closures, and `8 + Struct.SIZE` bytes inline for `Struct?`),
which is visible through `StructName.SIZE` and `addrOf`. Passing the
output checks does not establish equivalent diagnostics, memory usage or
support on other targets.

Relative and absolute file imports accept paths with or without the `.lm` suffix. The loader
keeps track of module boundaries so different files can use a private
helper with the same name. Named function imports can use `as`. File and
process calls also accept namespace aliases such as
`import * as files from "fs";` and `import * as system from "std/os";`.
Named imports such as `import { argc as count } from "os";` use the same
operations as qualified calls. Bindings belong to the importing module.

On Linux x86-64, the bootstrap handles high-bit `u64` literals, logical
right shifts, unsigned comparisons and printing, integer saturation,
decimal exponents and the math functions exercised by `math_full`.

On Linux x86-64 and ARM64, `f32` arithmetic rounds after each operation.
Float literals adapt to `f32` in a typed context, including pipeline
arguments. In a `match`, the first explicit case determines the result
type. The fallback is evaluated only if no case matches, even when it
appears first. Use `as` to convert a typed value between `f32` and `f64`.
Arrays, slices, vectors and record fields store each `f32` in four bytes.
Both backends handle NaN and
signed zero in comparisons. The shared math helpers and text formatter
receive values widened to `f64`. Math functions that preserve precision
convert their result back to the argument type.

Explicit `unsafe` code can use `addrOf` on locals and
supported indexed values and can read or write 8, 16, 32 or 64 bits.
An address may point one element past a slice. Accessing the element
itself still requires an in-range index. Narrow arrays with a different
stride in the bootstrap and full compiler cannot expose raw addresses.

On Linux and macOS x86-64, `StringBuilder` supports `append`, `appendInt`,
`appendByte` and independent `toString()` snapshots. Template strings can
include expressions and nested templates. ASCII case
conversion preserves non-ASCII bytes. The runtime generally retains allocated
snapshots, boxed values and converted strings for the process lifetime.
On Linux x86-64, macOS x86-64, and Linux ARM64, both debug and release builds
can reclaim temporary strings and non-escaping closure environments per loop
iteration in `for` and `while` loops when all heap references stay local to
the iteration (including loops with ASCII case conversion or scalar-argument
helper calls). The final iteration stays live on x86-64. For example,
Healthcheck can run repeated probes and keep the status file up to date
without retaining every earlier report. Escaping strings or closures (stored
in outer variables, returned, or pushed to containers), calls with mutable
slice arguments or callbacks, and Windows / 32-bit / RISC-V / macOS ARM64
targets do not reclaim per iteration and can grow over time.

Integer vectors support mutable parameters, including nested pushes that
grow the backing buffer. Word-vector sums check each addition in source
order. A reversed sum walks the buffer backward without a temporary copy.

The standalone x86-64 compiler embeds selected runtime routines from
`compiler/backend/x86_64` and map, file, process and socket routines in
`compiler_selfhost/src/backend/x86_64`. After changing those routines, regenerate
`src/backend/x86_64/numeric_blob.lm` from the repository root with
`python3 tools/selfhost_numeric.py` and Clang. The generator checks that
the assembled code has no relocations. Normal bootstrap builds use the
checked-in source and need no runtime code generator.

After editing assembly in the x86-64 or ARM64 `prod_ext` directory, run
`python3 tools/compress_blobs.py --x86-prod --arm-prod` to regenerate the
self-hosted runtimes. Run `python3 tools/build_ext_blobs.py` to update
the full compiler’s runtime sections.

The ARM64 and cross-platform host runtime generators are
`python3 tools/selfhost_arm64.py` and `python3 tools/selfhost_hosts.py`.
Run them after editing the corresponding assembly sources in
`src/backend/arm64` or `src/backend/host`. The ARM64 backend emits
only the helpers the program needs.

## Building host images for 0.12 development

On Linux x86-64, build the verified compiler, then use it to produce
all 12 host images in a separate directory.

```sh
make bootstrap
LUMA=build/luma-selfhost DIST=build/selfhost-dist bash tools/build_dist_compilers.sh
python3 tests/cli/selfhost_hosts.py --dist build/selfhost-dist
```

The host test checks executable formats and Windows imports. With QEMU
installed on Linux it also exercises the x86, ARM32 and RISC-V compilers
on programs with multiple files, command-line arguments and file I/O.
Run the same test on Windows with the images from Linux to exercise the
local architecture. The x64 and ARM64 tests also rebuild the compiler
twice and compare each generation with the cross-built image.

Compact images use smaller, fixed buffers. They do not load relative file
imports and report `E0501` instead of ignoring them. Build them with the Luma
seed for `check --batch`. The assembly seed lacks the required line reader on
these targets, so those images diagnose the unsupported command.
Building a host image does not establish that it can rebuild itself or
run the complete language suite.

## Testing and benchmarks

- `make test` compares Linux x86-64 bootstraps from two starting compilers,
  runs every paired example in debug and release modes, and checks
  Linux ARM64 self-compilation when `qemu-aarch64` is installed.
- `make selfhost-parity` rebuilds the compiler and checks output, runtime
  errors, diagnostics, libraries, descriptor I/O and formatting on Linux
  x86-64. When `build/luma` is available, it also compares formatted output,
  runtime stdout and diagnostic codes with the full compiler and runs
  the language server protocol suites. With `qemu-aarch64` installed, it also checks
  generated Linux ARM64 programs.
- [0.12 development measurements](../bench/compare/linux-2027-01-01/development/)
  compare two CPU cores, track the size of ARM64 programs and include
  results for all eleven compute workloads.
- [Compiler rebuild measurements](../bench/compare/linux-2027-01-01/selfhost/)
  compare Luma and TinyCC building their own compilers. The same report
  measures programs generated by several compilers on shared workloads.
- `make dist-compilers` cross-compiles 12 host images using the full
  compiler. A cross-build alone does not verify native self-compilation.
- `make && make bootstrap && python3 bench/selfhost.py --rounds 40`
  compares compiler check time, compiler build time and the execution
  time of [the math benchmark](../bench/compare/math/math.lm).
  Add `--sort` to also measure [sorting](../bench/compare/sort/sort.lm).
  The sort program must pass its edge cases and verify the sorted output
  and checksum before its timings count.
  Add `--previous /path/to/older-selfhost` to measure a third compiler
  that can build these sources. The runner checks the output of each
  program, randomizes the order within each round and reports medians
  after two warmups.

Direct self tail calls in functions with scalar parameters and return types
(and no local vectors or `try` blocks) reuse the current frame in both debug
and release builds across all targets. On x86-64, `--release` keeps up to
eight locals in registers in functions without calls and in functions that
call others only at the end. The compiler saves live values before a call and
can reuse the current frame for direct tail recursion. Small recursive
procedures can pass locals directly in registers when argument moves preserve
every input. Slice reads and writes still check bounds. Consecutive stores to
a slice can share a single range check, and a later access can reuse a
previous check until the index or length changes or control flow joins.

The compiler can substitute a constant final argument when every caller
agrees, the function leaves that argument unchanged and no code takes
the function as a value. Division by a
positive constant can use shifts or multiplication. Signed division rounds
toward zero, including on negative inputs. The regression tests compare
both build profiles with integer results computed independently in Python.

In counted loops that halve positive even integers, the compiler can
count trailing zero bits and perform several exact divisions with one
shift. This requires a pure update of the same local on both paths and a
separate counter. The signed loop guard runs before each bit scan.

Release builds can reduce a word slice with SSE2 for an explicit wrapping
sum or a bitwise XOR. The reduction reads two elements per iteration
and handles an odd final element separately. Checked vector sums retain
their original order. Comparisons of indexed words can use a memory
operand after a bounds check. Recursive procedures with an immediate
return guard can test that guard before saving registers for the call.

ARM64 and x86-64 release builds share constant propagation. Both can
check the spans of fixed-array dot products before the loop and preserve
the order of floating-point operations. ARM64 keeps the accumulator in
a floating-point register and performs separate multiplies and adds.
If either span fails its check, the original loop runs so the first
failing operation still reports its error. The ARM64 backend can also
keep array addresses in saved registers across calls while changes to
the array elements remain visible through aliases.

On Linux x86-64, a counted loop that fills a new vector can reserve
capacity up front.
See the [Linux benchmark results](../bench/compare/linux-2027-01-01/verified/)
for timings of compiler rebuilds and the programs they generate.

### Explicit workers on Linux

On Linux x86-64 and ARM64, `sync.spawn` accepts a named function taking
one `i64` and returning `i64`. Share a handle while the worker runs and
call `sync.join` before freeing it. Workers have separate allocation
cursors. Their temporary strings expire at thread exit or join. Never
pass an address into a worker's private arena back as an integer.
The tests cover atomics, mutexes, bounded channels, cancellation, worker
traps, repeated requests and recovery from an allocation failure.

Both targets reuse the full compiler's Linux synchronization routines.
After changing those routines, run `make`, then regenerate the x86-64 and
ARM64 helpers with `python3 tools/selfhost_numeric.py` and
`python3 tools/selfhost_arm64.py`. The latter uses the freshly built full
compiler to emit the ARM64 Linux synchronization helper.

### Async functions and 32-bit integer limits

- **Async functions**: On Linux x86-64 and Linux ARM64, calling an `async`
  function with zero or one scalar argument and a scalar or `void` return
  type spawns an OS thread via `sync.spawn` and waits for it on `await`
  via `sync.join`. Direct `await fn(...)` runs inline on all targets.
  Detached or stored async tasks on macOS, Windows, 32-bit, or RISC-V
  targets (or with multiple arguments or aggregate return types) report
  `E0501` instead of executing sequentially or deadlocking.
- **32-bit targets (`linux-x86`, `linux-arm32`, `riscv32`, `windows-x86`,
  `windows-arm32`)**: Machine words are 32 bits wide. The self-hosted
  compiler rejects `u64` and implicit `u32` to `i64` widening with `E0501`,
  and traps on signed 32-bit overflow in non-wrapping `i64` arithmetic
  rather than silently wrapping. `u32` division, remainder, right shift,
  comparisons, and `print`/`println` use unsigned 32-bit operations.

### macOS and Windows host checks

On Apple Silicon, run `make bootstrap BOOTSTRAP_SEED=/path/to/luma-macos-arm64`.
The macOS CI job rebuilds both Mac images from a Linux cross-build, compares
the output byte for byte and runs a program compiled with stage 3. It runs
Intel executables through Rosetta. On Windows ARM64, the host test asks
Windows whether it can run ARM32 code. On a compatible machine run
`python tests/cli/selfhost_hosts.py --dist compilers --windows-arch arm32`
to require execution of the ARM32 compiler and its output.

After building both compilers, run
`python3 -B bench/race/compare_compilers.py --output build/comparison.json`.
The runner checks 154 answers against Python on every launch. It compares
whole programs including startup and output. The default comparison runs
both Luma compilers and Clang. Add `--rust --go` to include Rust and Go.
After one warmup per program, each takes every position in the running
order twice, giving six measured launches by default or ten with all five
programs. The JSON records compiler versions, Luma binary digests, build
flags, CPU, revision, output sizes and all measured timings.
