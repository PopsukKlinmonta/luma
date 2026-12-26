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
- **Multi-core by default**: the Linux x86_64 backend parallelizes eligible reductions and recursion. Opt out with `--single-core` or `@singleCore`.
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
| Modules | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, namespace `import * as ns from ...;`, built-in `"math"` (`sqrt`, `abs` on `f32` and `f64`), zero-libc `"fs"` (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`, `mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`), `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`, `pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`), `"net"` (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv` — Linux, macOS, & Windows WinSock2 `ws2_32.dll`), and freestanding `"uefi"` (console, key input, GOP framebuffer, file/volume I/O, memory map, ACPI/SMBIOS, ExitBootServices, timers, power/reset) |
| Control flow | `if / else if / else`, `switch` (scalars, bools, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }`, `while`, C-style `for`, `for (const i of a..b)` and `a..=b`, `for (const v of xs)` (arrays, slices, `Vec<T>`), `break`, `continue`, `return` |
| Safety | `const` (immutable) and `let` (mutable), `readonly T[]` slices, `mut` param enforcement (`E0201`), `unsafe { }` / `unsafe const` / `unsafe let` / `unsafe function` gates; runtime checks for overflow (ON by default, opt-out via `--no-overflow-checks`), division by zero, shift range and array/`Vec`/string bounds; deterministic auto-drop for owned collection buffers |
| Builtins | `print`, `println` (ints, floats, bool, str), `toString(x)`, `strEq(a, b)`, `.len()`, `ok(v)`, `err(e)`, `assert(cond [, msg])`, `panic("msg")`, `memRead`/`memWrite` (8/16/32/64, `unsafe`), x86 `inb`/`outb` (`unsafe`), inline `asm("...")` (`unsafe`, x86_64/kernel/ARM64/RISC-V/Cortex-M), `addrOf(x)` & `fnPtr(f)` (`unsafe`) |
| Errors | compile-time diagnostics `E0001`–`E0502` (including `E0404` non-exhaustive enum/`Result` `switch`); runtime errors, `assert`, and `panic("msg")` print to stderr and exit with 101 |
| Targets | Linux `x86_64`, `linux-arm64`, `riscv64` (RV64IMFD) ELF64 & 32-bit `linux-x86` (i386), `linux-arm32` (ARMv7-A EABI5), `riscv32` (RV32IM) ELF32, signed macOS `macos-arm64` & `macos-x86_64` Mach-O, Windows `windows-x86_64` & `windows-arm64` (`0xAA64`) PE32+ & 32-bit `windows-x86` & `windows-arm32` (ARMNT `0x01C4` Thumb-2) PE32 (`.exe` with `kernel32.dll` + optional `ws2_32.dll` IAT), native shared libraries (`--lib` -> `.so`), relocatable ELF64 `.o` (`--obj` / `--target linux-kernel`), `x86_64` & `AArch64` UEFI PE32+ (`.efi`, `uefi` / `uefi-arm64`), ARM Cortex-M Thumb-2 UF2 firmware (`arm-cortex-m` / `pico`), 16-bit real-mode 512-byte MBR |
| Native Hosts | The full compiler runs on Linux x86_64, Windows x64 and macOS x86_64. Apple Silicon uses Rosetta for the compiler and defaults to native ARM64 output. The 12 self-hosted binaries implement a smaller language subset. |
| FFI & GUI | `extern "C" function` (up to 16 mixed int/float System V args in `rdi..r9` + `xmm0..xmm7` + stack, `xmm0` float return, `unsafe` gated), `export "C" function` (full `xmm0..xmm7` callback ABI + `STB_GLOBAL`), `luma build --lib` (`.so` shared libraries callable from C/Python/Rust), `addrOf(x)` & `fnPtr(f)` (`unsafe`), `.bss` relocations in `.o`, CLI linking (`-lSDL2 -lm --link helper.o`) and declarative `[dependencies.native]` in `luma.toml` |
| Optimizer | x86_64 scalar floating-point expression trees and direct construction of fresh structs, register allocation (leaf + call-free non-leaf), constant folding/propagation, strength reduction, constant div/mod via multiply, tail-recursion & do-while fusion, Linux x86_64 work-stealing pool for pure `for .. of` reductions, binary recursion, divide-and-conquer slice recursion, and multi-worker `net.tcpAccept` loops |
| Tooling | `luma new/build/run/check`, `luma test` (`@test`/`test_*` isolated unit test runner), `luma fmt` (pure-ASM comment-preserving formatter with `--check`/`--stdout`/`--stdin`), `luma.toml` (`edition`, `luma_version`, `[dependencies.native]`), `@luma("x.y.z")`; [VS Code extension (`luma-vscode`)](https://github.com/blueskychan-dev/luma-vscode) v0.8.0 with Format on Save, Run Tests & Build Shared Library; version comes from [VERSION](VERSION) |

### Choosing a target

All 11 non-interactive examples passed on native Linux x86_64 and emulated Linux ARM64 with the full compiler. The desktop CI jobs also compile five interactive or firmware examples. Run `make test` on Windows x64 or macOS to check examples and compare debug, release, default and single-core behavior. The full Windows x64 compiler accepts Unicode input, import and output paths. Some filesystem calls in generated Windows programs still use ANSI APIs.

The 32-bit backends use word-sized arithmetic and have limited library coverage. They report `E0501` for unsupported float expressions, values wider than one word and unavailable calls. The RISC-V 64 backend supports hardware floats and a subset of the standard library. The self-hosted compiler currently builds 5 of the 11 runnable examples. Use the full compiler for the complete frontend and optimizer.

On x86_64 and ARM64, immutable strings created by the string allocator remain valid until exit. This prevents old strings and map keys from changing when the allocator fills. Memory usage grows with allocations. Reuse a `StringBuilder` and limit conversions to `str` in long-lived processes. [Storage and concurrency details](docs/architecture/memory-safety.md).

### Not implemented yet

- `char`, returning fixed arrays, nested fixed arrays
- Ownership/borrowing beyond slices, `mut` params, and `Vec`/`Map`/`Set`/`StringBuilder` auto-drop (see [docs/architecture/memory-safety.md](docs/architecture/memory-safety.md))
- User-defined generics, closures, threads/channels/atomics API, remote package registry, full LSP server
- Xtensa (ESP32) and PowerPC backends

## Performance

These medians come from one AMD Ryzen 9 5950X (16 cores, 32 threads) running Linux x86_64. The command was `python3 bench/compare/run_all.py -n 7 --http-reqs 5000`. The suite checks output and uses GCC 16.2, Rust 1.99.1, Go 1.27.4 and Python 3.14.10. Python uses fewer samples on the slow workloads.

| Workload | Luma checked | Luma overflow off | GCC -O3 | Rust -O3 | Go | Python 3 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Integer math, one core | 47.38 ms | 47.33 ms | 47.74 ms | 52.25 ms | 75.76 ms | 2583.29 ms |
| Integer math, multi-core | 4.97 ms | 5.07 ms | 22.50 ms | 23.71 ms | 15.36 ms | 352.59 ms |
| Sorting 40 × 10k integers, one core | 18.27 ms | 18.20 ms | 18.17 ms | 17.86 ms | 20.56 ms | 579.85 ms |
| Systems algorithms, one core | 18.74 ms | 18.90 ms | 27.54 ms | 27.76 ms | 35.07 ms | 2421.16 ms |
| HTTP, 8 connections, 1 worker (req/s) | 52,590 | — | 53,546 | 53,642 | 37,822 | 40,559 |
| HTTP, 8 connections, 8 workers (req/s) | 83,030 | — | 98,599 | 83,255 | — | — |

The checked Luma builds keep overflow and bounds checks enabled. The optimized C and Rust baselines use their default overflow behavior. Rust with overflow checking took 21.67 ms on the systems workload. The multi-core math implementations differ in how they create and reuse threads. Luma's parallel sort took 11.35 ms. The HTTP rows use a separate seven-round rerun with live worker count verification. The comparison uses a fixed response over loopback and includes a fresh TCP connection for every request. Small differences between runs can reverse the order.

For a portable CLI comparison, run `python3 bench/compare/logs/run.py -n 40`. On this machine the 60,000-byte log summary took 0.353 ms in Luma, 0.502 ms in C and 0.676 ms in Rust. Times include startup, file I/O, parsing and output. See [benchmark methodology and tradeoffs](bench/compare/README.md).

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
