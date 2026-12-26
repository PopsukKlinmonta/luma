# Luma Roadmap

Planned language features and milestones. Syntax follows TypeScript: `function` (`fn` alias kept during transition), `const` (immutable) and `let` (mutable) with type inference, `T[N]`/`T[]`/`readonly T[]`, `unsafe const`/`unsafe let`, `unsafe function`, `unsafe { }`, and `switch` in v0.3.

> [!NOTE]
> Corrections: `1.0` is a float (`f64`), not `long`. In C/Java `long` is a 64-bit integer, which is Luma's `i64`. `null` isn't a `bool`; it means "no value" and is only allowed on `?` types.

## Current development work

- Checked parallel sums replay uncertain cases in source order. Unsupported calls in the smaller backends now produce located diagnostics.
- The x86_64 and ARM64 backends retain allocated strings and cache one length per eligible invocation. The x86_64 backend also keeps arithmetic in XMM registers and constructs some structs directly at their destination.
- The Windows x64 compiler uses wide paths. The macOS build handles LLVM assembler label differences. CI checks native desktop runtime output and traps. The self-hosted compiler has separate coverage.
- The comparison suite measures matched HTTP workers and a checked CSV summary. Track single-core performance and peak memory separately from parallel throughput.

### Remaining work

| Area | Next acceptance check |
| --- | --- |
| Memory and ownership | Reclaim temporary strings without breaking aliases. Measure memory during a sustained server run and check retained network values. |
| Code generation | Compare inlining, loop-invariant code motion, SIMD, register allocation and profile-guided optimization against checked scalar baselines. Include sorting and floating-point workloads. |
| Hosts and interoperability | Bring the native ARM64 compiler to full example parity. Test Windows x64 ABI calls, DLLs, Unicode runtime paths, macOS dylibs and complete 64-bit arithmetic on 32-bit targets. |
| Parallelism and networking | Match worker lifetimes across languages. Add portable pools, cancellation and backpressure. Exercise IOCP and kqueue with partial reads and disconnects. |
| Language and libraries | Specify ownership, generics, user methods, deferred cleanup and concurrency primitives. Test JSON, streaming I/O and HTTP parsing on malformed input. |
| Developer tools | Test debugger metadata, language-server diagnostics and reproducible dependency resolution on each desktop OS. |

## 1. What the code would look like

```ts
// --- Type inference: no need to write types ---
const name = "Luma";        // str (UTF-8)
const count = 42;           // i64 (default integer)
const ratio = 1.5;          // f64 (default float)
const ok = true;            // bool, prints "true"
let port: u16? = null;      // optional: null is only allowed on `?` types

// --- Explicit widths when you want them ---
const small: u8 = 200;
const delta: i32 = -5;
const pi: f32 = 3.14;

// --- Limits ---
println(i16.MAX);           // 32767
println(i32.MAX);           // 2147483647
println(i64.MIN);           // -9223372036854775808
println(u8.MAX);            // 255

// --- Overflow is never silent ---
const a: u8 = 250;
const b = a + 10;           // runtime error: integer overflow at file.lm:23:11
const c = a +% 10;          // 4   (explicit wrapping)
const d = a +| 10;          // 255 (explicit saturating)

// --- Conversions ---
const n = i32.parse("123")?;  // Result<i32, ParseError>
const s = n.toString();       // "123"
const w: i64 = n;             // widening: implicit, always safe
const t = i16.from(n)?;       // narrowing: checked, returns Result
const u = n as u8;            // explicit truncation: allowed, but visible

// --- Arrays with bounds checks ---
let xs = [5, 3, 8, 1];      // i64[4]
xs[2] = 9;
xs[10] = 1;                 // compile error (constant index), runtime error otherwise
for (const v of xs) { println(v); }
println(xs.len());

// --- Structs, enums with data, switch ---
struct Point { x: f64, y: f64 }

enum Shape {
    Circle(f64),
    Rect(f64, f64),
}

function area(s: Shape): f64 {
    switch (s) {
        case Circle(r): return 3.14159 * r * r;
        case Rect(w, h): return w * h;
    }
}

// --- Null safety with TypeScript-style narrowing ---
function describe(p: u16?) {
    if (p != null) {
        println(p + 1);     // p is u16 here
    }
    println(p + 1);         // compile error: p may be null
}

// --- Errors: Result + `?`, with try/catch as syntax ---
enum ParseError { Empty, BadDigit(i64) }

function parsePort(text: str): Result<u16, ParseError> {
    if (text.len() == 0) { return err(ParseError.Empty); }
    const n = u16.parse(text)?;   // `?` returns the error to the caller
    return ok(n);
}

function main() {
    try {
        const p = parsePort("8080")?; // inside try, `?` jumps to catch
        println(p);
    } catch (e) {
        switch (e) {
            case Empty: println("empty input");
            case BadDigit(i): println("bad digit at", i);
        }
    }
}
```

`try { } catch (e) { }` is only syntax on top of `Result`. There are no hidden exceptions, no stack unwinding and no runtime cost, so it still works for kernels and microcontrollers.

## 2. Status (as of v0.8.0)

| Area | Item | Today | Planned |
| :--- | :--- | :--- | :--- |
| **Types** | `i8`–`u64` with real widths | ✅ v0.2.0 | — |
| | `f32`, `f64` (SSE2 + ARM64 FP + RV64FD) | ✅ v0.3.0 / v0.5.0 | — |
| | `isize`, `usize` | ✅ v0.2.0 (aliases of `i64` / `u64`) | — |
| | `T.MIN` / `T.MAX` / `Struct.SIZE` | ✅ v0.2.0 / v0.3.0 | — |
| | Fixed arrays, slice parameters | ✅ v0.2.0 | — |
| | Owned `Vec<T>`, `Map<K, V>`, `Set<T>`, & `StringBuilder` + zero-libc heap allocator + auto-drop | ✅ v0.5.0 / v0.6.0 | — |
| | Structs (C-ABI + `@packed` + nested + `mut` params) | ✅ v0.3.0 / v0.4.0 | — |
| | UTF-8 strings (`len`, `==`, `+`, `s[i]`, `slice`, `split`, `trim`, `replace`, `toUpper`/`toLower`, `startsWith`/`endsWith`/`contains`/`indexOf`) | ✅ v0.4.0–v0.6.0 | — |
| | Enums with data + exhaustive `switch` | ✅ v0.3.0 | — |
| | No implicit null (`T?` + narrowing + `??`) | ✅ v0.3.1 | — |
| | `Result<T, E>`, `?`, `try/catch`, `assert`, `panic("msg")` | ✅ v0.3.1 / v0.5.0 | — |
| | `const` immutable / `let` mutable | ✅ | — |
| **Safety** | Bounds checking (arrays, `Vec<T>`, & strings) | ✅ v0.2.0 / v0.5.0 | — |
| | Overflow trap + `+%` / `+\|` | ✅ v0.2.0, cheaper checks in v0.2.1 | — |
| | `unsafe` boundary | ✅ (`unsafe {}`, `unsafe const`/`let`, `unsafe function`, `asm`, `addrOf`, `fnPtr`, x86 `inb`/`outb`) | — |
| | C / Rust FFI & native linking | ✅ v0.4.0–v0.6.0 (`xmm0..7`, `export "C"`, `luma build --lib` `.so`, `addrOf`, `fnPtr`, `-l`/`-L`/`--link`, `[dependencies.native]`) | Windows `.dll` in v0.7 |
| **Std lib** | Zero-libc heap allocator, `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder` | ✅ v0.5.0 / v0.6.0 (Linux/macOS/Windows) | — |
| | Built-in `"fs"` module (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`, `mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`) | ✅ v0.4.0–v0.8 (Linux/macOS/Windows) | — |
| | Parse / format (`T.parse(s)`, `.toString()`, `toString(x)`) | ✅ v0.4.0 | format strings in v0.8 |
| | Built-in `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`, `pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`) & `"net"` modules (incl. Windows WinSock2 `ws2_32.dll`) | ✅ v0.4.0–v0.8 (Linux/macOS/Windows) | — |
| | Hardware square root and absolute value | `math.sqrt`, `math.abs` on x86_64, ARM64 and RISC-V 64 | Extend the math library |
| | Threads, channels, atomics | Automatic parallel loops on Linux x86_64 | Planned |
| **Tooling** | Modules / imports | ✅ v0.2.3: `export function`, `import { f as g } from "./file.lm";`, `"fs"`/`"os"`/`"net"` | — |
| | Build system + VS Code extension | ✅ `luma new/build/run/check/test/fmt` + [`luma-vscode`](https://github.com/blueskychan-dev/luma-vscode) v0.8.0 | remote registry v0.9 |
| | Formatter (`luma fmt`) | ✅ v0.5.0 (`--check`, `--stdout`, `--stdin`, Format on Save in VS Code) | — |
| | Test runner (`luma test`) | ✅ v0.5.0 (`@test` / `test_*`, isolated per-test execution, `assert()`) | — |
| | LSP | VS Code live `luma check`, hover, completions, `luma fmt` & `luma test` | full LSP planned |
| | Readable errors | ✅ compile time and runtime (file:line:col; function name with `--release`) | — |
| **Performance** | Single-core speed vs `gcc -O3` / Rust `-O3` | [Measured results by workload](../../README.md#performance) | — |
| **Targets** | Linux x86_64/ARM64/RISC-V 64 ELF64 & 32-bit x86/ARM32/RISC-V 32 ELF32, signed macOS ARM64/x86_64 Mach-O, Windows x86_64 & ARM64 (`0xAA64`) PE32+ & 32-bit x86 & ARM32 (`0x01C4` Thumb-2) PE32 (`.exe`), ARM Cortex-M Thumb-2 UF2 (`arm-cortex-m`/`pico`), UEFI x86_64 & AArch64 PE32+ (`.efi` + `"uefi"` runtime), 16-bit MBR, `linux-kernel` `.o`, `.so` (`--lib`) | ✅ | — |
| **Native Hosts** | Pure-ASM host builds on Linux x86_64, macOS, & Windows x64 (`sys_win64.s`) + upgraded self-hosted compiler (`compiler_selfhost/`) for all 12 64-bit & 32-bit host platforms (`make dist-compilers`, zero C/libc/Docker/Rosetta) | ✅ v0.8.0 | — |
| | Xtensa, PowerPC, more | ❌ | see section 4 |

## 3. Milestones

```mermaid
flowchart LR
    A["v0.2 Types & Arrays (done)"] --> M["v0.2.3 Modules (done)"]
    M --> B["v0.3 Data, Optionals & Errors (done)"]
    B --> C["v0.4 Strings, Windows, fs/os, FFI & VS Code (done)"]
    C --> D["v0.5 Vec, StringBuilder, fmt, test & RISC-V 64 (done)"]
    D --> E["v0.6 Map/Set, --lib, Inline ASM & MCUs (done)"]
    E --> F["v0.7 32-bit Targets, Win64 Host & Self-Hosted Compilers (done)"]
    F --> G["v0.8 Windows ARM64/ARM32, UEFI Runtime, Extended fs/os & 12 Zero-Dep Native Hosts (done)"]
    G --> H["v0.9 Concurrency, Generics & LSP"]
```

| Version | Scope |
| :--- | :--- |
| **v0.2 Types & arrays** ✅ released | real `i8`–`u64`, `isize`/`usize`, `MIN`/`MAX`, `as` casts, overflow traps + `+%`/`+\|`, fixed arrays with bounds checks, slices, `for (let v of xs)`, bitwise ops, `%=`, `true`/`false` printing, runtime errors with file:line, camelCase builtins |
| **v0.2.1 Faster checks** ✅ released | error paths moved out of the hot code, checks the compiler can prove safe are dropped (e.g. `n - 1` after `if (n <= 1) return`), cheaper `x * c` checks, rotated loops, 16-byte aligned functions and loop bodies, shared per-function error paths with `--release` |
| **v0.2.2 Single-core speed** ✅ released | single-core benchmark level with `gcc -O3` and ahead of Rust `-O3` with every check still on: value ranges for mutable variables and across loops, one-compare `x * c` checks, branchless if/else selects, one level of inlining for binary recursion, base cases answered before the prologue, register argument passing, dead last-iteration assignments skipped |
| **v0.2.3 Modules** ✅ released | one module per file, `export function`, `import { a, b as c } from "./file.lm";`, private functions per file, each file loaded once (cycles allowed), compile and runtime errors name the file they come from |
| **v0.3.0 Core data & types** ✅ released | native `f32`/`f64` (x86_64 SSE2 + ARM64 FP, NaN-safe comparisons, casts, decimal/scientific formatting), `struct` (natural C-ABI layout, `@packed`, `Struct.SIZE`, nested structs & enums, field compound ops), `enum` (unit + data-carrying tagged unions, value semantics, `sret` aggregate returns), exhaustive `switch` (`E0404`) with payload destructuring |
| **v0.3.1 Optionals & error syntax** ✅ released | `T?` + `null` with TypeScript-style control-flow narrowing (`if`/`else`/`while`/`&&`/`||`, early-exit guards, un-narrowing on reassign), short-circuit & chainable `??`, built-in `Result<T, E>` (`ok`/`err`, exhaustive `switch` with `E0404`), postfix `?` propagation, zero-cost `try { ... } catch (e) { ... }` (no exceptions/unwinding), `panic("msg")` (x86_64, ARM64, UEFI, kernel `ud2`) |
| **v0.4.0 Strings, Windows, I/O, FFI & IDE** ✅ released | UTF-8 `str` (`len`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `slice`, `startsWith`/`endsWith`/`contains`/`indexOf: i64?`), `.toString()` / `toString(x)`, `T.parse(s): Result<T, str>`, `mut p: Struct` parameters, standalone `windows-x86_64` PE32+ `.exe` with `kernel32.dll` IAT, zero-libc `"fs"` & `"os"` modules (Linux x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64), System V `xmm0..7` float FFI & `export "C"` callbacks, `addrOf`/`fnPtr`, `.bss` in `.o`, one-command `-l`/`-L`/`--link` linking (plus SDL2 GUI example), and [VS Code extension (`luma-vscode`)](https://github.com/blueskychan-dev/luma-vscode) |
| **v0.5.0 Dynamic collections, tooling & RISC-V 64** ✅ released | zero-libc dynamic heap allocator (`mmap`/`munmap`, `VirtualAlloc`/`VirtualFree`), owned `Vec<T>` & `StringBuilder` with deterministic zero-GC auto-drop, `str.split(delim): Vec<str>`, `fs.readLine(): str?`, `luma test` (`@test` / `test_*` isolated unit test runner + `assert()`), `luma fmt` (pure-ASM comment-preserving formatter with `--check`/`--stdout`/`--stdin`), declarative `[dependencies.native]` in `luma.toml`, native RISC-V 64 (`riscv64`, RV64IMFD static Linux ELF64) backend, x86 `inb`/`outb` hardware port I/O, and [`luma-vscode`](https://github.com/blueskychan-dev/luma-vscode) v0.5.0 (Format on Save + Run Tests) |
| **v0.6.0 Map/Set, `--lib`, inline ASM & MCUs** ✅ released | zero-GC owned `Map<K, V>` and `Set<T>` with deterministic auto-drop, `str` ergonomics (`.trim()`, `.replace()`, `.toUpper()`, `.toLower()`), native shared library emission (`luma build --lib` -> `.so`), inline `unsafe { asm("..."); }` across x86_64/kernel/ARM64/RISC-V/Cortex-M, Windows WinSock2 (`ws2_32.dll` IAT for `"net"`), native RISC-V 32 (`riscv32`, RV32IM static ELF32), native ARM Cortex-M Thumb-2 + RP2040 UF2 (`arm-cortex-m` / `pico`, verified live on QEMU Cortex-M3 UART0), and [`luma-vscode`](https://github.com/blueskychan-dev/luma-vscode) v0.6.0 |
| **v0.7.0 32-bit targets, Win64 host & all-platform native compilers** ✅ released | binary I/O (`fs.readBytes`, `fs.writeBytes`, `fs.writeExec`, `os.argStr`) + Windows >4 KB stack probes across all backends; native 32-bit x86 Linux (`linux-x86` ELF32, verified live on `qemu-i386`) and 32-bit Windows (`windows-x86` PE32 `.exe` with 32-bit `kernel32.dll` IAT); native 32-bit ARMv7-A Linux (`linux-arm32` ELF32 EABI5, verified live on `qemu-arm`); pure-ASM Windows x64 host shim (`compiler/common/sys_win64.s`, `-lkernel32` only, zero C/libc); self-hosted multi-target Luma compiler (`compiler_selfhost/`) cross-compiled via `make dist-compilers` into standalone native compiler binaries for all 10 64-bit & 32-bit Linux/macOS/Windows hosts (`build/dist/`, 128–347 KB each, verified live across all 6 QEMU/native architectures + cryptographic SHA-256 macOS signing); and [`luma-vscode`](https://github.com/blueskychan-dev/luma-vscode) v0.7.0 |
| **v0.8.0 Windows ARM64/ARM32, UEFI runtime, extended `fs`/`os` & 12 zero-dep native hosts** ✅ released | native Windows ARM64 (`windows-arm64`, PE32+ `0xAA64`, 30 `kernel32.dll` imports, >4 KB stack guard probe) and Windows ARM32 (`windows-arm32`, PE32 `0x01C4` ARMNT 100% Thumb-2, hardware `sdiv`/`mls`, verified live on `qemu-arm`); full `"uefi"` bootloader/runtime APIs for `uefi` x86_64 and `uefi-arm64` (console, GOP framebuffer, FS/volume I/O, memory map, ACPI/SMBIOS, ExitBootServices, timers); extended `"fs"` (`mkdir`, `rmdir`, `isDir`, `isFile`, `fileSize`, `rename`, `listDir`) and `"os"` (`pid`, `sleepMs`, `cwd`, `chdir`, `exec`, `execOutput`); upgraded self-hosted compiler (`compiler_selfhost/`) with 56 KB/64 KB buffers, direct `luma <file.lm>` / `luma run` / `luma new` / `luma build` (`luma.toml`), multi-file builds, bounds-checked arrays/slices, structs, `switch`, `as` casts, strings, `windows-arm64`/`windows-arm32` codegen, Stage-2 -> Stage-3 native bootstrap verification, and all **12** standalone zero-dependency native host binaries (`build/dist/`, zero C/libc/Docker/Rosetta); Docker wrapper removed; and [`luma-vscode`](https://github.com/blueskychan-dev/luma-vscode) v0.8.0 |
| **v0.9 Concurrency, generics & LSP** | explicit threads/channels/atomics, user-defined generics, closures, remote package registry, full LSP server, Xtensa (ESP32) |

> [!WARNING]
> Everything has to be written in x86_64 assembly. Floats (SSE codegen), generics for `Vec<T>`/`Result<T, E>`, ownership checking and an LSP server are each large pieces of assembly work. This roadmap covers many months of work, not days.

## 4. Target architectures

The full optimizing compiler stays written in x86_64 assembly (`build/luma`) and builds natively on Linux x86_64, macOS, and Windows x64, while `compiler_selfhost/` cross-compiles directly into **12** standalone zero-dependency native host compilers (`build/dist/`, zero C/libc/Docker/Rosetta) covering Linux (x86_64, ARM64, ARM32, x86, RISC-V 64/32), macOS (Apple Silicon ARM64, Intel x86_64), and Windows (x64, x86, ARM64, ARM32). Other architectures are output targets: the front end, type checker and safety checks are shared, and each target gets its own instruction encoder, calling convention and binary format writer.

| Target | Word size | Output | Priority |
| :--- | :--- | :--- | :--- |
| x86_64 Linux | 64 | ELF64 (exec & `.o`) | ✅ done |
| x86_64 Linux kernel | 64 | ELF64 `.o` (`linux-kernel`) | ✅ done |
| AArch64 (ARM64) Linux | 64 | ELF64 (`linux-arm64`) | ✅ done |
| macOS ARM64 & x86_64 | 64 | Signed Mach-O 64-bit | ✅ done |
| Windows x86_64 | 64 | PE32+ Console (`.exe`, `kernel32.dll` + `ws2_32.dll` IAT) | ✅ done |
| Windows ARM64 (`windows-arm64`) | 64 | PE32+ Console (`0xAA64`, `.exe`, `kernel32.dll` IAT) | ✅ done |
| Windows ARM32 (`windows-arm32` / `armnt`) | 32 | PE32 Console (`0x01C4`, 100% Thumb-2 `.exe`, `kernel32.dll` IAT) | ✅ done |
| x86 16-bit real mode | 16 | 512-byte MBR | ✅ done |
| x86 32-bit Linux (`linux-x86` / `i386`) | 32 | ELF32 (`EM_386=3`) | ✅ done |
| Windows x86 32-bit (`windows-x86` / `win32`) | 32 | PE32 Console (`.exe`, 32-bit `kernel32.dll` IAT) | ✅ done |
| ARM 32-bit Linux (`linux-arm32` / `armv7`) | 32 | ELF32 (`EM_ARM=40`, EABI5) | ✅ done |
| ARM Cortex-M (Thumb-2 / RP2040) | 32 | RP2040 UF2 (`arm-cortex-m` / `pico`) | ✅ done |
| RISC-V 64 (RV64IMFD Linux) | 64 | ELF64 (`riscv64`) | ✅ done |
| RISC-V 32 (RV32IM Linux) | 32 | ELF32 (`riscv32`) | ✅ done |
| PowerPC (PPC32, PPC64 big-endian and `ppc64le`) | 32 / 64 | ELF | medium |
| Xtensa (ESP32) | 32 | ESP image | medium |
| MIPS (32 / 64) | 32 / 64 | ELF | later |
| LoongArch64 | 64 | ELF | later |
| s390x | 64 | ELF | later |
| UEFI x86_64 | 64 | PE32+ (`.efi`) | ✅ done |
| UEFI AArch64 | 64 | PE32+ (`.efi`, `uefi-arm64`) | ✅ done |
| WebAssembly | 32 | `.wasm` | later |

Needed first, in this order:

1. A target description in the compiler (pointer size, endianness, registers, calling convention) instead of x86_64 constants spread through codegen.
2. 32-bit integer and pointer support, so `isize`/`usize` follow the target and `i64` is split into register pairs on 32-bit targets.
3. Big-endian support for memory access and data layout (PowerPC, s390x, MIPS).
4. One new backend at a time, each with the same `tests/run` programs passing (under QEMU user mode or system mode).

## 5. How the reference languages are used

I don't need to clone the repositories. I know these languages' designs and will borrow from:

| From | What |
| :--- | :--- |
| TypeScript | syntax (`function`, `const`/`let`, `T[N]`/`T[]`/`readonly T[]`, `switch`), `T?` + narrowing, `try/catch` look, `camelCase` |
| Rust | enums with data, `Option`/`Result`, `?`, `unsafe` |
| Zig | `+%` wrapping and `+\|` saturating ops, trap-on-overflow, freestanding std split |
| Go | one official tool for build/test/fmt |
| Odin / C | simple memory layout, C ABI for FFI |
| Swift | `i32.MAX`-style limits, safe integer conversions |

## 6. Decisions (confirmed)

| Topic | Decision |
| :--- | :--- |
| Default integer for `const x = 1` / `let x = 1` | `i64` |
| Errors | `Result` + `?` + `try/catch` syntax, no hidden exceptions |
| Naming | `camelCase` functions and variables, `PascalCase` types. Builtins and examples were renamed in v0.2.0 (`memRead`, `memWrite`, `@singleCore`). |
| Overflow | always traps; `+%` wraps and `+\|` saturates on purpose |
