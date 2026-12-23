# Luma AI/LLM Documentation Index

> Compact, exact reference for LLMs and coding agents. Describes v0.7.0 as implemented.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-style (`const` immutable, `let` mutable, `function name(a: i64): i64 { ... }` — `fn` also accepted as a transition alias, `if (...)`, `for (const i of 0..n)`).
- **Naming**: `camelCase` functions and variables, `PascalCase` types.
- **Compiler**: x86_64 assembly (`build/luma`), no C/Rust/libc.
- **Types**: `i8`–`i64`, `u8`–`u64`, `f32`, `f64`, `bool`, immutable UTF-8 `str` (`.len()`, `==`/`!=`, `+`, `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>`, `.trim()`, `.replace(from, to)`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`), owned heap-backed `Vec<T>`, `Map<K, V>` (`new`, `set`, `get(): V?`, `has`, `remove`, `len`, `isEmpty`, `clear`), `Set<T>` (`new`, `add`, `has`, `remove`, `len`, `isEmpty`, `clear`), and `StringBuilder` (`new`, `append`, `appendByte`, `appendInt`, `len`, `isEmpty`, `clear`, `toString`) with deterministic zero-GC auto-drop, `struct` (natural C-ABI or `@packed`, `T.SIZE`, nested aggregates, `mut p: Struct` parameters), `enum` (unit + data-carrying tagged unions), optionals `T?` + `null` with control-flow narrowing and `??`, built-in `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`, `T.parse(s): Result<T, str>`, `.toString()` / `toString(x)`.
- **Control flow**: `if`/`else`, `switch` (scalars, `bool`, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }` (zero-cost syntax over `Result` + `?`), `while`, `for`, `break`, `continue`, `return`, `panic("msg")`, `assert(cond [, msg])`.
- **Safety**: `const` bindings, `readonly T[]` slices, and `str` are immutable; overflow, division by zero, bad shifts and out-of-bounds array/`Vec`/string indexing stop the program with a located error (exit 101). `Vec<T>`, `Map<K, V>`, `Set<T>`, and `StringBuilder` free their backing `mmap`/`VirtualAlloc` memory deterministically at scope exit (zero GC, zero leaks). `memRead`/`memWrite` (8/16/32/64), inline `asm("...")`, x86 `inb`/`outb`, `addrOf(x)`, `fnPtr(f)`, `unsafe const`/`unsafe let`, `unsafe function`, and `extern "C" function` calls require `unsafe { ... }`.
- **Concurrency**: pure `for .. of` reductions and pure binary recursion are parallelized automatically; opt out with `@singleCore` or `--single-core`. Output is identical either way.
- **Targets that work**: `x86_64` (Linux ELF64), `linux-arm64` (AArch64 Linux ELF64), `linux-arm32` / `arm32` / `armv7` (ARMv7-A Linux ELF32 EABI5), `linux-x86` / `x86` / `i386` (Linux i386 ELF32), `riscv64` (RV64IMFD static Linux ELF64), `riscv32` (RV32IM static Linux ELF32), `arm-cortex-m` / `pico` (ARMv7-M Thumb-2 RP2040 UF2 firmware), `macos-arm64` / `macos-x86_64` (ad-hoc signed Mach-O 64-bit), `windows-x86_64` (Windows PE32+ `.exe` with `kernel32.dll` + optional `ws2_32.dll` IAT), `windows-x86` / `win32` (Windows 32-bit PE32 `.exe` with 32-bit `kernel32.dll` IAT), `obj` / `linux-kernel` (relocatable ELF64 `.o` with `.bss` & C ABI floats), `--lib` (native `.so` shared libraries), `uefi` (x86_64 PE32+ `.efi`), `mbr` (512-byte boot sector). Others report `E0501`.
- **Native Hosts**: pure-ASM compiler builds natively on Linux x86_64 (`sys.s`), macOS (`sys_darwin.s`), and Windows x64 (`sys_win64.s`, `-lkernel32` only); plus `make dist-compilers` builds the self-hosted compiler (`compiler_selfhost/`) into standalone native compiler binaries for all 10 64-bit & 32-bit host platforms in `build/dist/`.
- **Modules**: one per file; `export function`, `import { f, g as h } from "./file.lm";`, `import * as ns from ...;`, plus built-in zero-libc `"fs"` (`readFile`, `writeFile`, `readBytes`, `writeBytes`, `writeExec`, `exists`, `remove`, `readLine`), `"os"` (`argc`, `arg`, `argStr`, `env`, `nowMs`, `exit`), and `"net"` (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv` — Linux, macOS, and Windows WinSock2). See [parts/modules.md](parts/modules.md).
- **FFI & Native Linking**: `extern "C"` (16 int/float System V args in `rdi..r9` + `xmm0..xmm7` + stack, `xmm0` float return), `export "C"` callbacks, `luma build --lib` (`.so` shared libraries), `addrOf(x)`, `fnPtr(f)`, CLI flags `-l<lib>` / `-L<dir>` / `--link <file.o>`, and declarative `[dependencies.native]` (`libs = [...]`, `paths = [...]`) in `luma.toml`.
- **Tooling**: `luma test [file.lm]` (`@test` & `test_*` isolated runner with `assert()`), `luma fmt [--check | --stdout | --stdin] [file.lm...]` (pure-ASM comment-preserving formatter), plus [VS Code extension (`luma-vscode`)](https://github.com/blueskychan-dev/luma-vscode) v0.7.0.
- **Not available yet**: `char`, user-defined generics, closures, explicit thread/channel API, remote package registry, Xtensa/ESP32 classic backend.

## Reference Parts
- [skills.md](skills.md): rules for writing and debugging Luma.
- [grammar.ebnf](grammar.ebnf): formal grammar.
- [parts/syntax.md](parts/syntax.md): types, operators, `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder`, arrays, slices, functions, control flow, directives, builtins.
- [parts/modules.md](parts/modules.md): `export function`, `import`, built-in `"fs"`/`"os"`/`"net"`, path rules, per-file privacy.
- [parts/safety.md](parts/safety.md): safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md): MBR, UEFI, `linux-kernel`, `riscv64`, `riscv32`, `arm-cortex-m`/`pico` UF2, inline `asm()`, x86 `inb`/`outb`.
- [parts/ffi.md](parts/ffi.md): `extern "C"`, `export "C"` callbacks, `luma build --lib` (`.so`), `addrOf`/`fnPtr`, `-l`/`-L` linking, and `[dependencies.native]`.
- [parts/cli.md](parts/cli.md): `luma file.lm`, `luma new/build/run/check/test/fmt`.
- [parts/errors.md](parts/errors.md): compile-time error codes and runtime errors.
