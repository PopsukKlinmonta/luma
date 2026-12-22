# Luma Compiler & Language Architecture

## 1. Pure-Assembly Compiler Pipeline

Luma's compiler (`compiler/`) is written **100% in assembly** with zero C, Rust, or libc dependencies. It emits machine code and executable container formats directly in memory without shelling out to external assemblers or linkers.

```text
Source (.lm)
  │
  ▼  compiler/frontend/lexer.s       Single-pass zero-copy lexer (32-byte tokens in mmap arena)
  ▼  compiler/frontend/parser.s      Recursive-descent + Pratt expression parser (64-byte flat AST nodes)
  ▼  compiler/sema/sema.s            Type inference, default memory-safety & unsafe boundary verifier
  ▼  compiler/diag/diagnostics.s     Rich diagnostics (file:line:col, snippet, caused by, used by, help)
  ▼  compiler/ir/opt.s               Fast constant folding & dead-branch elimination
  ▼  compiler/backend/<arch>/        Direct machine-code emitter (x86_64, x86_16 MBR, ARM, RISC-V, Xtensa)
  ▼  compiler/backend/formats/       Direct binary container writer (ELF64, 512B flat MBR, PE32+ UEFI, UF2, .so/.dll)
  │
  ▼  Output binary (or immediate in-memory execution via memfd_create + execveat)
```

## 2. Multi-Core by Default

- **Host compiler**: Queries the OS affinity mask (`sched_getaffinity`) at startup and runs parallel worker threads via Linux `clone` (`CLONE_VM | CLONE_THREAD`) by default. Pass `--single-core` or `-j 1` to force single-threaded compilation.
- **Target programs**: Multi-core scheduling (`std/sync`) is enabled by default on SMP targets. Programs can opt out explicitly via `@single_core` at the top of a file or `--single-core` on the CLI. Single-core MCUs and early boot targets (like `mbr`) default cleanly to single-core execution with zero threading overhead.

## 3. Universal Targets & Tiny Binaries

Because Luma emits machine code directly and strips every unused helper (no mandatory runtime, no libc, no GC):

| Target Flag | Architecture | Output Format | Status |
| :--- | :--- | :--- | :--- |
| `--target x86_64` | x86_64 (Linux) | Minimal ELF64 (`~200-600 B`) | Working (v0.1) |
| `--target mbr` | x86 16-bit Real Mode | Exact 512-byte flat binary (`0x7C00`, `0xAA55`) | Working (v0.1) |
| `--target uefi` | x86_64 / AArch64 | PE32+ `.efi` (MS ABI) | Architectural target |
| `--target linux-kernel` | x86_64 / ARM64 / RISC-V | Freestanding relocatable ELF `.o` | Architectural target |
| `--target arm-cortex-m` | ARM Thumb-2 (RP2040 / Pi Pico) | Flat bin / ELF32 / UF2 | Architectural target |
| `--target riscv32` | RV32IMC (ESP32-C3/C6, RP2350) | Flat bin / ELF32 | Architectural target |
| `--target riscv64` | RV64GC (SoCs, aerospace/satellites) | Flat bin / ELF64 | Architectural target |
| `--target xtensa` | Xtensa LX6/LX7 (ESP32) | Flat bin / ELF32 | Architectural target |

## 4. Linux Kernel Readiness Roadmap

To serve alongside C and Rust inside the Linux kernel:
1. **Zero implicit runtime**: Freestanding mode (`std/core` only) emits zero syscalls, zero allocator assumptions, and zero unwinding tables.
2. **Exact memory layout**: `#[repr(C)]` / `@packed` / `@align(N)` layout guarantees matching C kernel headers.
3. **Predictable C ABI**: Direct `extern "C"` linkage with kernel symbols and clean error-code propagation (`Result<T, Errno>` without exceptions).
4. **Explicit `unsafe` auditing**: All MMIO, raw pointer dereferences, inline ASM, and FFI kernel calls are lexically confined to `unsafe { ... }` blocks.
