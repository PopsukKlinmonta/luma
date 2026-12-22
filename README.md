# luma ![WIP](https://img.shields.io/badge/status-WIP-yellow)

> **Work In Progress** — Luma is in early development (`v0.1.0`, edition `2026`). Syntax, compiler internals, and backends will change. Many features described in the design docs are not implemented yet; see [Current Status](#current-status-v010).

Empowering humans and machines to build small, fast, and clear software.

Luma is a low-level systems programming language with TypeScript-inspired syntax. Its compiler is written in x86_64 assembly (built with GNU `as` and `ld`, no C, Rust, or libc).

## Design Goals

- **Assembly compiler**: written in x86_64 assembly, emitting machine code and binary formats directly.
- **Readable syntax**: TypeScript-like, intended to be straightforward for both humans and LLMs.
- **Memory-safe by default**: bindings are immutable unless declared `let mut`; raw memory and hardware access require explicit `unsafe`.
- **Two CLI workflows**: run a file directly (`luma file.lm`) or use a Cargo-style project (`luma new`, `build`, `run`, `check`).
- **Multi-core by default**: pure loops and recursions are parallelized automatically on multi-core hosts; opt out with `--single-core` or `@single_core`.
- **Small, freestanding output**: native ELF64 and 512-byte MBR boot sectors today; UEFI, Linux kernel, ARM Cortex-M, RISC-V, and Xtensa are planned.
- **Detailed diagnostics**: file, line, column, source highlight, cause, declaration site, enclosing function, and a suggested fix.

## Current Status (v0.1.0)

### Working

| Area | What exists |
| :--- | :--- |
| Comments | `// line`, `/* block */` (not nestable) |
| Types | `i64`, `bool`, `str` (literals only, printable), `ptr`, `void`. `i8`–`i32` and `u8`–`u64` are accepted but currently behave as `i64`. |
| Operators | `+ - * / %`, `== != < <= > >=`, `&& \|\|` (short-circuit), `!`, unary `-`, `= += -= *= /= ++ --` |
| Functions | typed params (max 6) and return types, recursion, `unsafe fn`, implicit `main` for top-level scripts |
| Control flow | `if / else if / else`, `while`, C-style `for`, `for (let i of a..b)` and `a..=b`, `break`, `continue`, `return` |
| Safety | immutable-by-default bindings, `let mut`, `unsafe { }` / `unsafe let` / `unsafe fn` gates for `mem_read`/`mem_write` |
| Errors | compile-time diagnostics with codes `E0001`–`E0502`; runtime crashes are reported with the signal and exit code `128 + signal` |
| Targets | Linux `x86_64` ELF64, 16-bit real-mode 512-byte MBR (`print`/`println` of string literals only) |
| Optimizer | register allocation, constant folding/propagation, strength reduction, constant div/mod via multiply, tail-recursion elimination, automatic parallelization of pure `for .. of` reductions and pure binary recursion |
| Tooling | `luma new/build/run/check`, `luma.toml` with `edition` and `luma_version`, `@luma("x.y.z")` minimum-version check |

### Not implemented yet

- Floats, `char`, arrays/slices, structs, enums, string operations (comparison, concatenation)
- Bitwise operators (`& | ^ << >> ~`), `%=`, `match`/`switch`
- Runtime error handling (`Result`/`Option`, panics), overflow checks (integers wrap)
- Ownership/borrowing (described in [docs/architecture/memory-safety.md](docs/architecture/memory-safety.md) as a design)
- FFI: `extern "C"`, `export "C"`, linking `.so`/`.dll`/`.a`, `luma build --lib`
- Modules/imports, generics, closures
- UEFI, Linux kernel, ARM, RISC-V, and Xtensa backends
- `--release` currently produces the same code as a debug build
- Parallel compilation (the compiler runs its stages sequentially)

## Performance

Measured on an AMD Ryzen 9 5950X (16 cores / 32 threads) with an integer benchmark (prime counting, recursive Fibonacci, Collatz, GCD sums, modular exponentiation), all outputs verified identical:

| Build | Median runtime | Notes |
| :--- | ---: | :--- |
| Luma (default, multi-core) | ~37 ms | uses several cores |
| C `gcc -O3` | ~48 ms | single thread |
| Luma `--single-core` | ~83 ms | single thread |
| C `gcc -O0` | ~119 ms | single thread |
| Python 3 | ~2600 ms | |

Single-threaded, Luma is currently about 1.7x slower than `gcc -O3` and about 1.4x faster than `gcc -O0`. The multi-core number comes from automatic parallelization, not from faster single-thread code. Compile time for this benchmark is under 1 ms.

## Usage

```bash
# Build the compiler (requires GNU as and ld)
make

# Run a single file directly
./build/luma examples/scripts/hello.lm

# Create and run a project
./build/luma new hello_app
cd hello_app && ../build/luma run

# Build the 512-byte MBR boot sector example
make mbr-demo

# Run tests and benchmarks
make test
make bench
```

## Layout

- `compiler/` — compiler implementation (frontend, sema, diagnostics, optimizer, backends, CLI).
- `std/` — placeholders for the planned standard library (`core`, `sync`, `ffi`, `targets`).
- `docs/` — `human/` (guides, website, playground), `ai/` (LLM reference), `architecture/` (design).
- `templates/` — templates for `luma new` (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`). Only `app`, `lib`, and `mbr` build today.
- `examples/` — scripts and bare-metal examples.
- `tests/`, `bench/`, `tools/` — test suite, benchmarks, and QEMU helper scripts.

The version is defined in [VERSION](VERSION).
