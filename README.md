# luma ![WIP](https://img.shields.io/badge/status-WIP-yellow)

> **Work In Progress** — Luma is in early development (`v0.8.0`, edition `2026`). Syntax, compiler internals, and backends will change. Many features described in the design docs are not implemented yet; see [Current Status](#current-status-v080) and the [roadmap](docs/architecture/roadmap.md).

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
- **Two CLI workflows**: run a file directly (`luma file.lm`) or use a Cargo-style project (`luma new`, `build`, `run`, `check`, `test`, `fmt`).
- **Multi-core by default**: pure loops and recursions are parallelized automatically on multi-core hosts; opt out with `--single-core` or `@singleCore`.
- **Small, freestanding output**: native Linux `x86_64`/`arm64`/`arm32`/`x86`/`riscv64`/`riscv32` ELF, signed macOS `arm64`/`x86_64` Mach-O, standalone Windows `windows-x86_64`/`windows-arm64` PE32+ and `windows-x86`/`windows-arm32` (ARMNT Thumb-2) PE32 (`.exe` with `kernel32.dll` + `ws2_32.dll` IAT), native shared libraries (`--lib` -> `.so`), relocatable ELF64 `.o` (`--obj` / `--target linux-kernel`), `x86_64` & `AArch64` UEFI PE32+ (`.efi` with full `"uefi"` GOP/FS/Memory/Timer/ACPI runtime), ARM Cortex-M Thumb-2 UF2 firmware (`arm-cortex-m`/`pico`), 512-byte MBR boot sectors, and 12 standalone zero-dependency native self-hosted host compiler binaries (`make dist-compilers` -> `build/dist/`, zero C/libc/Docker/Rosetta) today; Xtensa is planned.
- **Detailed diagnostics**: file, line, column, source highlight, cause, declaration site, enclosing function, and a suggested fix.

## Current Status (v0.8.0)

### Working

| Area | What exists |
| :--- | :--- |
| Comments | `// line`, `/* block */` (not nestable) |
| Types | `i8` `i16` `i32` `i64` `u8` `u16` `u32` `u64` (plus `isize`/`usize`), `f32` `f64` (IEEE-754 SSE2 / ARM64 FP / RV64FD), `bool`, immutable UTF-8 `str` (`.len()`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>`, `.trim()`, `.replace(from, to)`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`), owned heap-backed `Vec<T>`, `Map<K, V>`, `Set<T>`, & `StringBuilder` with zero-GC deterministic auto-drop (`mmap`/`munmap` on Linux/macOS, `VirtualAlloc`/`VirtualFree` on Windows), `struct` (`@packed` & C-ABI layout, `T.SIZE`, nested aggregates, `mut p: Struct` parameters), `enum` (unit + data-carrying tagged unions), optionals `T?` + `null` with TypeScript-style control-flow narrowing, built-in `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`. Type inference with `const`/`let`, `T.MIN` / `T.MAX`, `T.parse(s): Result<T, str>`, `.toString()` / `toString(x)`, `as` casts, lossless implicit integer widening. |
| Operators | `+ - * / %` (float `+ - * /`, string `+`), wrapping `+% -% *%`, saturating `+\| -\| *\|`, bitwise `& \| ^ ~ << >>`, comparisons (NaN-safe float, string `==`/`!=`, unit-enum `==`/`!=`, optional `== null` / `!= null`), `&& \|\|` (short-circuit), `!`, nullish coalescing `??` (short-circuit & chainable), postfix `?` propagation, all compound assignments (`+= ... >>=`), `++ --` |
| Arrays & Collections | Fixed arrays (`[1, 2, 3]`, `[0; 100]`), owned dynamic `Vec<T>` (`Vec<T>.new()`, `.push()`, `.pop(): T?`, `.len()`, `.cap()`, `.isEmpty()`, `.clear()`, bounds-checked `v[i]`/`v[i] = x`, `for (const x of v)`, slice coercion to `readonly T[]`/`T[]`, return-by-move, `mut v: Vec<T>`), owned hash `Map<K, V>` (`new`, `set`, `get(): V?`, `has`, `remove`, `len`, `isEmpty`, `clear`, `mut m`), owned hash `Set<T>` (`new`, `add`, `has`, `remove`, `len`, `isEmpty`, `clear`, `mut s`), owned `StringBuilder` (`.append()`, `.appendByte()`, `.appendInt()`, `.toString()`), zero-GC deterministic auto-drop |
| Structs & Enums | `struct Name { field: Type, ... }`, `@packed struct`, out-of-order struct literals, chained `.field` reads & compound mutations, mutable struct parameters (`function f(mut p: Point)` — enforced mutable at call site), unit & tagged-union `enum Name { A, B(T0, T1) }`, value copy semantics, aggregate parameters & `sret` return values |
| Optionals & Results | explicit `T?` + `null` (no implicit null), narrowing in `if`/`else`/`while`/`&&`/`\|\|` and early-exit guards (`return`/`break`/`continue`/`panic`), short-circuit `??`, built-in `Result<T, E>` with `ok(v)` / `err(e)`, exhaustive `switch` (`case ok(v):` / `case err(e):`), postfix `?` propagation, zero-cost `try { ... } catch (e) { ... }` (no exceptions/unwinding), `assert(cond [, msg])`, `panic("msg")` |
| Functions | `function` (`fn` alias accepted), typed params (6 argument registers, a slice uses 2, `mut` params by mutable ref) and scalar/struct/enum/optional/Result/`Vec`/`Map`/`Set`/`StringBuilder` return types, recursion, `unsafe function`, `@test` unit tests, implicit `main` for top-level scripts |
| Modules | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, namespace `import * as ns from ...;`, built-in zero-libc `"fs"` (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`, `mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`), `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`, `pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`), `"net"` (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv` — Linux, macOS, & Windows WinSock2 `ws2_32.dll`), and freestanding `"uefi"` (console, key input, GOP framebuffer, file/volume I/O, memory map, ACPI/SMBIOS, ExitBootServices, timers, power/reset) |
| Control flow | `if / else if / else`, `switch` (scalars, bools, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }`, `while`, C-style `for`, `for (const i of a..b)` and `a..=b`, `for (const v of xs)` (arrays, slices, `Vec<T>`), `break`, `continue`, `return` |
| Safety | `const` (immutable) and `let` (mutable), `readonly T[]` slices, `mut` param enforcement (`E0201`), `unsafe { }` / `unsafe const` / `unsafe let` / `unsafe function` gates; runtime checks for overflow (ON by default, opt-out via `--no-overflow-checks`), division by zero, shift range and array/`Vec`/string bounds; deterministic zero-GC auto-drop for heap allocations |
| Builtins | `print`, `println` (ints, floats, bool, str), `toString(x)`, `strEq(a, b)`, `.len()`, `ok(v)`, `err(e)`, `assert(cond [, msg])`, `panic("msg")`, `memRead`/`memWrite` (8/16/32/64, `unsafe`), x86 `inb`/`outb` (`unsafe`), inline `asm("...")` (`unsafe`, x86_64/kernel/ARM64/RISC-V/Cortex-M), `addrOf(x)` & `fnPtr(f)` (`unsafe`) |
| Errors | compile-time diagnostics `E0001`–`E0502` (including `E0404` non-exhaustive enum/`Result` `switch`); runtime errors, `assert`, and `panic("msg")` print to stderr and exit with 101 |
| Targets | Linux `x86_64`, `linux-arm64`, `riscv64` (RV64IMFD) ELF64 & 32-bit `linux-x86` (i386), `linux-arm32` (ARMv7-A EABI5), `riscv32` (RV32IM) ELF32, signed macOS `macos-arm64` & `macos-x86_64` Mach-O, Windows `windows-x86_64` & `windows-arm64` (`0xAA64`) PE32+ & 32-bit `windows-x86` & `windows-arm32` (ARMNT `0x01C4` Thumb-2) PE32 (`.exe` with `kernel32.dll` + optional `ws2_32.dll` IAT), native shared libraries (`--lib` -> `.so`), relocatable ELF64 `.o` (`--obj` / `--target linux-kernel`), `x86_64` & `AArch64` UEFI PE32+ (`.efi`, `uefi` / `uefi-arm64`), ARM Cortex-M Thumb-2 UF2 firmware (`arm-cortex-m` / `pico`), 16-bit real-mode 512-byte MBR |
| Native Hosts | Pure-ASM compiler builds natively on Linux x86_64 (`sys.s`), macOS (`sys_darwin.s`), and Windows x64 (`sys_win64.s`, `-lkernel32` only, zero C/libc); plus self-hosted compiler (`compiler_selfhost/`) cross-compiled via `make dist-compilers` into 12 standalone zero-dependency native host compiler binaries (`build/dist/`: Linux x86_64/ARM64/ARM32/x86/RISC-V 64/32, macOS ARM64/x86_64, Windows x64/x86/ARM64/ARM32 — zero C, zero libc, zero Docker, zero Rosetta) |
| FFI & GUI | `extern "C" function` (up to 16 mixed int/float System V args in `rdi..r9` + `xmm0..xmm7` + stack, `xmm0` float return, `unsafe` gated), `export "C" function` (full `xmm0..xmm7` callback ABI + `STB_GLOBAL`), `luma build --lib` (`.so` shared libraries callable from C/Python/Rust), `addrOf(x)` & `fnPtr(f)` (`unsafe`), `.bss` relocations in `.o`, CLI linking (`-lSDL2 -lm --link helper.o`) and declarative `[dependencies.native]` in `luma.toml` |
| Optimizer | register allocation (leaf + call-free non-leaf), constant folding/propagation, strength reduction, constant div/mod via multiply, tail-recursion & do-while fusion, persistent lock-free work-stealing pool for pure `for .. of` reductions, binary recursion, divide-and-conquer slice recursion, and multi-worker `net.tcpAccept` loops |
| Tooling | `luma new/build/run/check`, `luma test` (`@test`/`test_*` isolated unit test runner), `luma fmt` (pure-ASM comment-preserving formatter with `--check`/`--stdout`/`--stdin`), `luma.toml` (`edition`, `luma_version`, `[dependencies.native]`), `@luma("x.y.z")`; [VS Code extension (`luma-vscode`)](https://github.com/blueskychan-dev/luma-vscode) v0.8.0 with Format on Save, Run Tests & Build Shared Library; version comes from [VERSION](VERSION) |

### Not implemented yet

- `char`, returning fixed arrays, nested fixed arrays
- Ownership/borrowing beyond slices, `mut` params, and `Vec`/`Map`/`Set`/`StringBuilder` auto-drop (see [docs/architecture/memory-safety.md](docs/architecture/memory-safety.md))
- User-defined generics, closures, threads/channels/atomics API, remote package registry, full LSP server
- Xtensa (ESP32) and PowerPC backends

## Performance

Measured on an AMD Ryzen 9 5950X (16 cores / 32 threads, Linux x86_64) against GCC 16.2, Rust 1.99.1, Go 1.27.4, and Python 3.14.10 using `python3 bench/compare/run_all.py -n 7 --http-reqs 5000` (all outputs verified identical):

| Benchmark | Luma (default, ovf ON) | Luma (`--no-overflow-checks`) | C (`gcc -O3`) | Rust (`-O3`) | Go | Python 3 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Math, multi-core (median) | **7.13 ms** (auto-MT) | **6.87 ms** (auto-MT) | 23.72 ms (pthreads) | 27.59 ms (threads) | 14.61 ms (goroutines) | 335.07 ms |
| Math, single-core (median) | 48.35 ms (`--single-core`) | **46.35 ms** (`--single-core`) | 47.77 ms | 52.69 ms | 76.23 ms | 2637.63 ms |
| Sorting 40 × 10k `i64` (median) | **10.87 ms** (auto-MT) / 17.85 ms (1C) | **10.86 ms** (auto-MT) / 17.59 ms (1C) | 17.57 ms | 17.02 ms | 19.32 ms | 571.61 ms |
| Systems algorithms (1C median) | **19.54 ms** (bounds + ovf ON) | **18.92 ms** (bounds ON) | 26.82 ms | 28.03 ms (21.30 ms `+ovf`) | 34.74 ms | 2375.95 ms |
| HTTP/1.1 loopback (8 conns) | **97,002 req/s** (308 KB RSS) | — | 53,932 req/s | 57,375 req/s | 78,364 req/s (goroutines) | 43,649 req/s |

Overflow, array bounds, division-by-zero and shift-range checks are ON by default in both debug and `--release` builds (exit 101 on violation); `--no-overflow-checks` explicitly opts out of integer overflow traps while keeping bounds, division and shift checks active. Binaries compile in under 1 ms (2.4–7.3 KB, 256 KB peak RSS). Full tables and safety matrix are published at [luma.mindhas403.dev/benchmarks/](https://luma.mindhas403.dev/benchmarks/).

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
make uefi-arm64-demo

# Build all 12 native host compiler binaries (64-bit & 32-bit Linux/macOS/Windows) into build/dist/
make dist-compilers

# Run tests and benchmarks
make test
make bench
```

## Layout

- `compiler/` — pure-ASM compiler implementation (frontend, sema, diagnostics, optimizer, 18+ target backends, Linux/macOS/Win64 host shims, CLI).
- `compiler_selfhost/` — standalone self-hosted Luma compiler cross-compiled into zero-dependency native host binaries for all 12 platforms (`make dist-compilers`).
- `std/` — placeholders for the planned standard library (`core`, `sync`, `ffi`, `targets`).
- `docs/` — `human/` (guides, website, playground), `ai/` (LLM reference), `architecture/` (design).
- `templates/` — templates for `luma new` (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`). All 6 templates build today.
- `examples/` — scripts and bare-metal examples.
- `tests/`, `bench/`, `tools/` — test suite, benchmarks, and QEMU helper scripts.

The version is defined in [VERSION](VERSION).
