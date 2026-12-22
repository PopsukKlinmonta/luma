# Luma AI/LLM Documentation Index

> Token-efficient, exact reference for LLMs and autonomous coding agents.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-inspired (`let`, `let mut`, `fn name(a: i64): i64 { ... }`, `if (...)`, `while (...)`)
- **Compiler**: Pure x86_64 Assembly (`build/luma`), zero C/Rust/libc deps.
- **Memory safety**: **Safe and immutable by default.** Mutation requires `let mut`. Raw memory/hardware/FFI ops require `unsafe { ... }` or `unsafe let`.
- **Concurrency**: **Multi-core by default.** Opt out with `@single_core` in source or `--single-core` on CLI.
- **Targets**: `x86_64` (default Linux ELF64), `mbr` (512-byte 16-bit real mode boot sector), plus roadmap targets (`uefi`, `linux-kernel`, `arm-cortex-m`, `riscv32`, `riscv64`, `xtensa`).

## Modular Reference Parts (`docs/ai/parts/`)
- [skills.md](skills.md) — Agent rules, idioms, and workflow instructions.
- [grammar.ebnf](grammar.ebnf) — Exact formal grammar.
- [parts/syntax.md](parts/syntax.md) — Expressions, statements, functions, directives.
- [parts/safety.md](parts/safety.md) — Safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md) — MBR, OS, UEFI, Pi Pico, ESP32 targeting.
- [parts/ffi.md](parts/ffi.md) — Linking C/Rust `.so`/`.dll`/`.a` libraries.
- [parts/cli.md](parts/cli.md) — Direct script mode (`luma file.lm`) & Cargo project mode (`luma new/build/run/check`).
- [parts/errors.md](parts/errors.md) — Complete error code catalog (`E0001`–`E0599`) and exact fixes.
