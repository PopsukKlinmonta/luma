# Luma AI/LLM Documentation Index

> Compact, exact reference for LLMs and coding agents. Describes v0.1.0 as implemented.

## Core Invariants
- **File extension**: `.lm`
- **Syntax family**: TypeScript-inspired (`let`, `let mut`, `fn name(a: i64): i64 { ... }`, `if (...)`, `while (...)`, `for (let i of 0..n)`).
- **Compiler**: x86_64 assembly (`build/luma`), no C/Rust/libc.
- **Types**: effectively `i64`, `bool`, `str` (literals only), `ptr`, `void`. No floats, arrays, or structs yet.
- **Memory safety**: bindings are immutable by default; mutation requires `let mut`. `mem_read`/`mem_write`, `unsafe let` bindings, and `unsafe fn` calls require `unsafe { ... }`.
- **Concurrency**: pure `for .. of` reductions and pure binary recursion are parallelized automatically. Opt out with `@single_core` or `--single-core`. Output is identical either way.
- **Targets that work**: `x86_64` (Linux ELF64), `mbr` (512-byte boot sector). Other target names are accepted but report `E0501`.
- **Not available yet**: FFI (`extern`, `export "C"`), modules, bitwise operators, `match`, runtime error handling.

## Reference Parts
- [skills.md](skills.md) — rules for writing and debugging Luma.
- [grammar.ebnf](grammar.ebnf) — formal grammar.
- [parts/syntax.md](parts/syntax.md) — types, operators, functions, control flow, directives, builtins.
- [parts/safety.md](parts/safety.md) — safe-by-default rules and `unsafe` boundaries.
- [parts/baremetal.md](parts/baremetal.md) — MBR target and planned bare-metal targets.
- [parts/ffi.md](parts/ffi.md) — planned FFI design (not implemented).
- [parts/cli.md](parts/cli.md) — `luma file.lm` and `luma new/build/run/check`.
- [parts/errors.md](parts/errors.md) — error codes and fixes.
