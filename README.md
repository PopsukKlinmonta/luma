# luma ![WIP](https://img.shields.io/badge/status-WIP-yellow)

> **Work In Progress** — Luma is in early development (`v0.2.3`, edition `2026`). Syntax, compiler internals, and backends will change. Many features described in the design docs are not implemented yet; see [Current Status](#current-status-v023) and the [roadmap](docs/architecture/roadmap.md).

Empowering humans and machines to build small, fast, and clear software.

Luma is a low-level systems programming language with TypeScript-inspired syntax. Its compiler is written in x86_64 assembly (built with GNU `as` and `ld`, no C, Rust, or libc).

```ts
function insertionSort(xs: i64[]) {
    for (const i of 1..xs.len()) {
        const key = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > key) {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
    }
}

function main() {
    let data = [5, 3, 8, 1, 9, 2];
    insertionSort(data);
    for (const v of data) { println(v); }
    println(u8.MAX);   // 255
}
```

## Design Goals

- **Assembly compiler**: written in x86_64 assembly, emitting machine code and binary formats directly.
- **Readable syntax**: TypeScript-style (`function`, `const`/`let`, `T[N]`, `T[]`, `readonly T[]`), intended to be straightforward for both humans and LLMs.
- **Safe by default**: `const` is immutable and `let` is mutable (both memory-safe); integer overflow, division by zero and out-of-bounds indexing stop the program with a located error; raw memory and hardware access require explicit `unsafe`.
- **Two CLI workflows**: run a file directly (`luma file.lm`) or use a Cargo-style project (`luma new`, `build`, `run`, `check`).
- **Multi-core by default**: pure loops and recursions are parallelized automatically on multi-core hosts; opt out with `--single-core` or `@singleCore`.
- **Small, freestanding output**: native Linux `x86_64`/`arm64` ELF64, signed macOS `arm64`/`x86_64` Mach-O, relocatable ELF64 `.o` (`--obj` / `--target linux-kernel`), `x86_64` UEFI PE32+ (`.efi`), and 512-byte MBR boot sectors today; ARM Cortex-M, RISC-V, and Xtensa are planned.
- **Detailed diagnostics**: file, line, column, source highlight, cause, declaration site, enclosing function, and a suggested fix.

## Current Status (v0.2.3)

### Working

| Area | What exists |
| :--- | :--- |
| Comments | `// line`, `/* block */` (not nestable) |
| Types | `i8` `i16` `i32` `i64` `u8` `u16` `u32` `u64` (plus `isize`/`usize`), `bool`, `str` literals, fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`. Type inference with `const`/`let`, `T.MIN` / `T.MAX`, `as` casts, lossless implicit widening. |
| Operators | `+ - * / %`, wrapping `+% -% *%`, saturating `+\| -\| *\|`, bitwise `& \| ^ ~ << >>`, comparisons, `&& \|\|` (short-circuit), `!`, all compound assignments (`+= ... >>=`), `++ --` |
| Arrays | literals `[1, 2, 3]` and `[0; 100]`, indexing, element assignment, `.len()`, `for (const v of xs)`, passing to functions as slices (`readonly T[]` or `T[]`) |
| Functions | `function` (`fn` alias accepted), typed params (6 argument registers, a slice uses 2) and scalar return types, recursion, `unsafe function`, implicit `main` for top-level scripts |
| Modules | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, namespace `import * as ns from ...;`, built-in `"net"` module (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`) |
| Control flow | `if / else if / else`, `while`, C-style `for`, `for (const i of a..b)` and `a..=b`, `for (const v of xs)`, `break`, `continue`, `return` |
| Safety | `const` (immutable) and `let` (mutable), `readonly T[]` slices, `unsafe { }` / `unsafe const` / `unsafe let` / `unsafe function` gates; runtime checks for overflow, division by zero, shift range and array bounds |
| Builtins | `print`, `println`, `strEq(a, b)`, `xs.len()`, `memRead`/`memWrite` (8/16/32/64, `unsafe`) |
| Errors | compile-time diagnostics `E0001`–`E0502`; runtime errors print `error: <what> at file:line:col` and exit with 101 |
| Targets | Linux `x86_64` & `linux-arm64` ELF64, signed macOS `macos-arm64` & `macos-x86_64` Mach-O, relocatable ELF64 `.o` (`--obj` / `--target linux-kernel`), `x86_64` UEFI PE32+ (`.efi`), 16-bit real-mode 512-byte MBR (`print`/`println` of string literals only) |
| FFI | `extern "C" function` (up to 16 scalar args, System V ABI, `unsafe` gated), `export "C" function` (`STB_GLOBAL`), `memRead8/16/32` & `memWrite8/16/32`, link `.o` with `cc`/`ld` |
| Optimizer | register allocation, constant folding/propagation, strength reduction, constant div/mod via multiply, tail-recursion elimination, automatic parallelization of pure `for .. of` reductions and pure binary recursion |
| Tooling | `luma new/build/run/check`, `luma.toml` with `edition` and `luma_version`, `@luma("x.y.z")` minimum-version check; version comes from [VERSION](VERSION) |

### Not implemented yet

- Floats, `char`, structs, enums, `switch`, `null` / `T?`, `Result` / `?` / `try`-`catch` (planned for v0.3)
- String operations (comparison, concatenation, parsing), dynamic arrays, returning arrays, nested arrays
- Ownership/borrowing beyond slices (see [docs/architecture/memory-safety.md](docs/architecture/memory-safety.md))
- Automatic native library linking via `luma.toml` (`[dependencies.native]`), `.so`/`.dll` emission (`luma build --lib`)
- Generics, closures, formatter, test runner, LSP, packages
- ARM Cortex-M (RP2040), RISC-V, and Xtensa backends (plus UEFI AArch64)

## Performance

Measured on an AMD Ryzen 9 5950X (16 cores / 32 threads) with an integer benchmark (prime counting, recursive Fibonacci, Collatz, GCD sums, modular exponentiation), all outputs verified identical:

| Build | Median runtime | Notes |
| :--- | ---: | :--- |
| Luma (default, multi-core) | ~28 ms | uses several cores, overflow checks on |
| Luma `--single-core` | ~47 ms | single thread, overflow checks on |
| C `gcc -O3` | ~47 ms | single thread, no overflow checks |
| Rust `-O3` (release) | ~52 ms | single thread, no overflow checks |
| C `gcc -O0` | ~116 ms | single thread |
| Rust debug | ~196 ms | single thread, overflow checks on |
| Python 3 | ~2600 ms | |

Single-threaded, Luma with every overflow check on is level with `gcc -O3` (46.9 ms vs 47.4 ms median, within run-to-run noise) and about 10% faster than Rust `-O3`; the multi-core number comes from automatic parallelization. Checks are only left out where the compiler can prove they never fail, and error paths are kept out of the hot code. The `--release` binary is 4.5 KB (2.7 KB with `--single-core`) and compiles in under 1 ms.

## Usage

```bash
# Build the compiler (requires GNU as and ld)
make

# Run a single file directly
./build/luma examples/scripts/hello.lm

# Create and run a project
./build/luma new hello_app
cd hello_app && ../build/luma run

# Build the 512-byte MBR boot sector and UEFI .efi examples
make mbr-demo
make uefi-demo

# Run tests and benchmarks
make test
make bench
```

## Layout

- `compiler/` — compiler implementation (frontend, sema, diagnostics, optimizer, backends, CLI).
- `std/` — placeholders for the planned standard library (`core`, `sync`, `ffi`, `targets`).
- `docs/` — `human/` (guides, website, playground), `ai/` (LLM reference), `architecture/` (design).
- `templates/` — templates for `luma new` (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`). `app`, `lib`, `mbr`, `uefi`, and `kernel` build today.
- `examples/` — scripts and bare-metal examples.
- `tests/`, `bench/`, `tools/` — test suite, benchmarks, and QEMU helper scripts.

The version is defined in [VERSION](VERSION).
