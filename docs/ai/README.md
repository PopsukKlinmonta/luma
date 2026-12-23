# Luma AI/LLM Documentation Index

> Compact, exact reference for LLMs and coding agents. Describes v0.5.0 as implemented.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-style (`const` immutable, `let` mutable, `function name(a: i64): i64 { ... }` — `fn` also accepted as a transition alias, `if (...)`, `for (const i of 0..n)`).
- **Naming**: `camelCase` functions and variables, `PascalCase` types.
- **Compiler**: x86_64 assembly (`build/luma`), no C/Rust/libc.
- **Types**: `i8`–`i64`, `u8`–`u64`, `f32`, `f64`, `bool`, immutable UTF-8 `str` (`.len()`, `==`/`!=`, `+`, `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`), owned heap-backed `Vec<T>` (`Vec<T>.new()`, `.push()`, `.pop(): T?`, `.len()`, `.cap()`, `.isEmpty()`, `.clear()`, bounds-checked `v[i]`/`v[i] = x`, `for (const x of v)`, slice coercion, deterministic zero-GC auto-drop), owned `StringBuilder` (`StringBuilder.new()`, `.append()`, `.appendByte()`, `.appendInt()`, `.len()`, `.isEmpty()`, `.clear()`, `.toString()`), `struct` (natural C-ABI or `@packed`, `T.SIZE`, nested aggregates, `mut p: Struct` parameters), `enum` (unit + data-carrying tagged unions), optionals `T?` + `null` with control-flow narrowing and `??`, built-in `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`, `T.parse(s): Result<T, str>`, `.toString()` / `toString(x)`.
- **Control flow**: `if`/`else`, `switch` (scalars, `bool`, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }` (zero-cost syntax over `Result` + `?`), `while`, `for`, `break`, `continue`, `return`, `panic("msg")`, `assert(cond [, msg])`.
- **Safety**: `const` bindings, `readonly T[]` slices, and `str` are immutable; overflow, division by zero, bad shifts and out-of-bounds array/`Vec`/string indexing stop the program with a located error (exit 101). `Vec<T>` and `StringBuilder` free their backing `mmap`/`VirtualAlloc` memory deterministically at scope exit (zero GC, zero leaks). `memRead`/`memWrite` (8/16/32/64), x86 `inb`/`outb`, `addrOf(x)`, `fnPtr(f)`, `unsafe const`/`unsafe let`, `unsafe function`, and `extern "C" function` calls require `unsafe { ... }`.
- **Concurrency**: pure `for .. of` reductions and pure binary recursion are parallelized automatically; opt out with `@singleCore` or `--single-core`. Output is identical either way.
- **Targets that work**: `x86_64` (Linux ELF64), `linux-arm64` (AArch64 Linux ELF64), `riscv64` (RV64IMFD static Linux ELF64), `macos-arm64` / `macos-x86_64` (ad-hoc signed Mach-O 64-bit), `windows-x86_64` (Windows PE32+ `.exe` with `kernel32.dll` IAT), `obj` / `linux-kernel` (relocatable ELF64 `.o` with `.bss` & C ABI floats), `uefi` (x86_64 PE32+ `.efi`), `mbr` (512-byte boot sector). Others report `E0501`.
- **Modules**: one per file; `export function`, `import { f, g as h } from "./file.lm";`, `import * as ns from ...;`, plus built-in zero-libc `"fs"` (`readFile`, `writeFile`, `exists`, `remove`, `readLine`), `"os"` (`argc`, `arg`, `env`, `nowMs`, `exit`), and `"net"` (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`). See [parts/modules.md](parts/modules.md).
- **FFI & Native Linking**: `extern "C"` (16 int/float System V args in `rdi..r9` + `xmm0..xmm7` + stack, `xmm0` float return), `export "C"` callbacks, `addrOf(x)`, `fnPtr(f)`, CLI flags `-l<lib>` / `-L<dir>` / `--link <file.o>`, and declarative `[dependencies.native]` (`libs = [...]`, `paths = [...]`) in `luma.toml`.
- **Tooling**: `luma test [file.lm]` (`@test` & `test_*` isolated runner with `assert()`), `luma fmt [--check | --stdout | --stdin] [file.lm...]` (pure-ASM comment-preserving formatter), plus [VS Code extension (`luma-vscode`)](https://github.com/blueskychan-dev/luma-vscode).
- **Not available yet**: `char`, `Map`/`Set`, user-defined generics, closures, remote package registry, direct `.so`/`.dll` emission (`--lib`).

## Reference Parts
- [skills.md](skills.md): rules for writing and debugging Luma.
- [grammar.ebnf](grammar.ebnf): formal grammar.
- [parts/syntax.md](parts/syntax.md): types, operators, `Vec<T>`, `StringBuilder`, arrays, slices, functions, control flow, directives, builtins.
- [parts/modules.md](parts/modules.md): `export function`, `import`, built-in `"fs"`/`"os"`/`"net"`, path rules, per-file privacy.
- [parts/safety.md](parts/safety.md): safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md): MBR, UEFI, `linux-kernel`, `riscv64`, x86 `inb`/`outb`, and planned MCU targets.
- [parts/ffi.md](parts/ffi.md): `extern "C"`, `export "C"` callbacks, `addrOf`/`fnPtr`, `-l`/`-L` linking, and `[dependencies.native]`.
- [parts/cli.md](parts/cli.md): `luma file.lm`, `luma new/build/run/check/test/fmt`.
- [parts/errors.md](parts/errors.md): compile-time error codes and runtime errors.
