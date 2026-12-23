# Luma AI/LLM Documentation Index

> Compact, exact reference for LLMs and coding agents. Describes v0.2.3 as implemented.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-shaped (`let`, `let mut`, `fn name(a: i64): i64 { ... }`, `if (...)`, `for (let i of 0..n)`), Rust-style mutability and operator precedence.
- **Naming**: `camelCase` functions and variables.
- **Compiler**: x86_64 assembly (`build/luma`), no C/Rust/libc.
- **Types**: `i8`–`i64`, `u8`–`u64`, `bool`, `str` (literals), fixed arrays `[T; N]`, slice parameters `[T]` / `mut [T]`. No floats, structs or enums yet.
- **Safety**: immutable by default; overflow, division by zero, bad shifts and out-of-bounds indexing stop the program with a located error (exit 101). `memRead`/`memWrite`, `unsafe let` and `unsafe fn` calls require `unsafe { ... }`.
- **Concurrency**: pure `for .. of` reductions and pure binary recursion are parallelized automatically; opt out with `@singleCore` or `--single-core`. Output is identical either way.
- **Targets that work**: `x86_64` (Linux ELF64), `linux-arm64` (AArch64 Linux ELF64), `macos-arm64` / `macos-x86_64` (ad-hoc signed Mach-O 64-bit), `obj` / `linux-kernel` (relocatable ELF64 `.o`), `uefi` (x86_64 PE32+ `.efi`), `mbr` (512-byte boot sector). Others report `E0501`.
- **Modules**: one per file; `export fn` + `import { f, g as h } from "./file.lm";`. See [parts/modules.md](parts/modules.md).
- **Not available yet**: floats, structs, enums, `match`, `T?`, `Result`/`try`, string operations, dynamic arrays, FFI, packages.

## Reference Parts
- [skills.md](skills.md): rules for writing and debugging Luma.
- [grammar.ebnf](grammar.ebnf): formal grammar.
- [parts/syntax.md](parts/syntax.md): types, operators, arrays, functions, control flow, directives, builtins.
- [parts/modules.md](parts/modules.md): `export fn`, `import`, path rules, per-file privacy.
- [parts/safety.md](parts/safety.md): safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md): MBR target and planned bare-metal targets.
- [parts/ffi.md](parts/ffi.md): planned FFI design (not implemented).
- [parts/cli.md](parts/cli.md): `luma file.lm` and `luma new/build/run/check`.
- [parts/errors.md](parts/errors.md): compile-time error codes and runtime errors.
