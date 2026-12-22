# luma ![WIP](https://img.shields.io/badge/status-WIP-yellow)

> **Work In Progress (WIP)** — Luma is in early development (`v0.1.0`, edition `2026`). Language syntax, compiler internals, and target backends are still evolving.

Empowering humans and machines to build small, fast, and clear software.

Luma is a low-level, memory-safe-by-default systems programming language with TypeScript-inspired syntax and a pure x86_64 assembly compiler (built with GNU `as` and `ld`, no C/Rust/libc runtime).

## Design Goals

- **Pure-ASM compiler**: Written in x86_64 assembly with direct machine-code and binary emission.
- **Readable syntax**: TypeScript-like syntax intended to be straightforward for both humans and LLMs.
- **Memory-safe by default**: Bindings like `let num = 1;` are safe and immutable by default; raw memory or hardware operations require explicit `unsafe` opt-in (`unsafe { ... }`, `unsafe let`, `unsafe fn`).
- **Two CLI workflows**:
  - Direct file execution: `luma file.lm` compiles in memory and runs immediately.
  - Project workflow: `luma new`, `luma build [--release]`, `luma run`, `luma check`.
- **Multi-core by default**: Parallel compilation and automatic parallel execution for pure loops/recursions on multi-core hosts, with opt-out via `--single-core` or `@single_core`.
- **Small freestanding output**: Targets native Linux `x86_64` ELF64 and 512-byte 16-bit Real Mode MBR boot sectors today, with UEFI, Linux kernel, ARM Cortex-M (Pi Pico), RISC-V (ESP32-C3/RP2350), and Xtensa (ESP32) planned.
- **Native FFI**: Designed to link against and export C-ABI `.so`, `.dll`, and `.a` libraries.
- **Detailed diagnostics**: Reports file, line, column, source highlight, root cause, declaration site, enclosing function, and suggested fixes.
- **Dual documentation**: Human guides/site/playground in [docs/human/](docs/human/) and structured LLM references in [docs/ai/](docs/ai/).

## Current Status (v0.1.0 — WIP)

Working:
- Pure x86_64 ASM compiler (`as` + `ld`, static binary, zero libc)
- Direct script execution (`luma file.lm`) and Cargo-style project commands (`new`, `build`, `run`, `check`)
- Immutable-by-default bindings, `let mut`, explicit `unsafe` gates, type/arity/scope/version checks
- Functions, recursion, `if/else`, `while`, classic `for`, range `for .. of` (`..` / `..=`), `break`, `continue`
- Register allocator, constant folding/propagation, strength reduction, magic-number constant div/mod, tail-recursion elimination, and work-stealing multi-core execution
- Native `x86_64` ELF64 and bootable 512-byte 16-bit MBR output

Planned:
- Structs, arrays/slices, multi-file imports
- Native `.so`/`.dll`/`.a` FFI linking
- UEFI PE32+, Linux kernel freestanding ELF `.o`, ARM Cortex-M, RISC-V, and Xtensa backends

## Usage

```bash
# Build compiler (requires GNU as and ld)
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

- `compiler/` — Assembly compiler implementation (frontend, sema, diagnostics, optimizer, backends, CLI).
- `std/` — Freestanding `core`, `sync`, `ffi`, and `targets`.
- `docs/` — `human/` (guides, website, playground), `ai/` (`README.md`, `skills.md`, `grammar.ebnf`, `parts/`), and `architecture/`.
- `templates/` — Templates for `luma new` (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`).
- `examples/` — Single-file scripts and bare-metal examples.
- `tests/`, `bench/`, `tools/` — Test suite, benchmarks, and QEMU helper scripts.
