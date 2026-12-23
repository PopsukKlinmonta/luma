# Luma AI/LLM Documentation Index

> Compact, exact reference for LLMs and coding agents. Describes v0.3.1 as implemented.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-style (`const` immutable, `let` mutable, `function name(a: i64): i64 { ... }` — `fn` also accepted as a transition alias, `if (...)`, `for (const i of 0..n)`).
- **Naming**: `camelCase` functions and variables.
- **Compiler**: x86_64 assembly (`build/luma`), no C/Rust/libc.
- **Types**: `i8`–`i64`, `u8`–`u64`, `f32`, `f64`, `bool`, `str` (literals), `struct` (natural C-ABI or `@packed`, `T.SIZE`, nested aggregates), `enum` (unit + data-carrying tagged unions), optionals `T?` + `null` with control-flow narrowing and `??`, built-in `Result<T, E>` (`ok`/`err`), fixed arrays `T[N]`, slice parameters `readonly T[]` / `T[]`.
- **Control flow**: `if`/`else`, `switch` (scalars, `bool`, exhaustive enum & `Result` payload destructuring with `E0404`), `try { ... } catch (e) { ... }` (zero-cost syntax over `Result` + `?`), `while`, `for`, `break`, `continue`, `return`, `panic("msg")`.
- **Safety**: `const` bindings and `readonly T[]` slices are immutable; overflow, division by zero, bad shifts and out-of-bounds indexing stop the program with a located error (exit 101). `memRead`/`memWrite` (8/16/32/64), `unsafe const`/`unsafe let`, `unsafe function`, and `extern "C" function` calls require `unsafe { ... }`.
- **Concurrency**: pure `for .. of` reductions and pure binary recursion are parallelized automatically; opt out with `@singleCore` or `--single-core`. Output is identical either way.
- **Targets that work**: `x86_64` (Linux ELF64), `linux-arm64` (AArch64 Linux ELF64), `macos-arm64` / `macos-x86_64` (ad-hoc signed Mach-O 64-bit), `obj` / `linux-kernel` (relocatable ELF64 `.o`), `uefi` (x86_64 PE32+ `.efi`), `mbr` (512-byte boot sector). Others report `E0501`.
- **Modules**: one per file; `export function`, `import { f, g as h } from "./file.lm";`, `import * as ns from ...;`, plus built-in `"net"` TCP/UDP/HTTP module (`tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`) and `strEq(a, b)`. See [parts/modules.md](parts/modules.md).
- **Not available yet**: `char`, string slicing/concatenation, dynamic arrays, user-defined generics, closures, packages.

## Reference Parts
- [skills.md](skills.md): rules for writing and debugging Luma.
- [grammar.ebnf](grammar.ebnf): formal grammar.
- [parts/syntax.md](parts/syntax.md): types, operators, arrays, functions, control flow, directives, builtins.
- [parts/modules.md](parts/modules.md): `export function`, `import`, path rules, per-file privacy.
- [parts/safety.md](parts/safety.md): safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md): MBR target and planned bare-metal targets.
- [parts/ffi.md](parts/ffi.md): planned FFI design (not implemented).
- [parts/cli.md](parts/cli.md): `luma file.lm` and `luma new/build/run/check`.
- [parts/errors.md](parts/errors.md): compile-time error codes and runtime errors.
