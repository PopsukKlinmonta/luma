# Luma FFI (`docs/ai/parts/ffi.md`)

Implemented for Linux `x86_64` via relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`), CLI linking (`-l<lib>` / `-L<dir>` / `--link <file>`), and declarative `[dependencies.native]` in `luma.toml`:

- Foreign functions: `extern "C" function name(a: T, ...): R;` (up to 16 mixed int/float System V AMD64 ABI args in `rdi..r9`, `xmm0..xmm7`, and stack overflow, `al = xmm_count`, `xmm0` float return, narrow integer sign/zero extension). Must be called inside `unsafe { ... }`.
- Exported C callbacks: `export "C" function name(...): R { ... }` receives `f32`/`f64` params in `xmm0..xmm7`, returns floats in `xmm0`, and emits `STB_GLOBAL` symbols in `.symtab`.
- Raw pointers & callbacks inside `unsafe { ... }`: `addrOf(lvalue): ptr` (locals, structs, struct fields, array elements), `fnPtr(funcName): ptr` (defined Luma functions), `memRead`/`memWrite` (64-bit), `memRead8/16/32` / `memWrite8/16/32`, and x86 port I/O `inb(port: u16): u8` / `outb(port: u16, val: u8)`.
- Full `.bss` section relocation support in ELF64 `.o`, so strings (`+`, `.toString()`), `Vec<T>`, `StringBuilder`, `"fs"`, and `"os"` work seamlessly inside linked native binaries.
- Declarative native dependencies in `luma.toml` (auto-linked on both `luma build` and `luma run`):
  ```toml
  [dependencies.native]
  libs = ["SDL2", "m"]
  paths = ["./libs"]
  ```
- One-command CLI native linking:
  ```bash
  luma build examples/scripts/ffi_math.lm -lm -o math_demo
  luma build examples/gui_sdl2/src/main.lm -lSDL2 -o luma_gui
  luma build app.lm -L./libs --link helper.o -lmyrustlib -o app
  ```

Planned:
- Direct `.so` / `.dll` emission via `luma build --lib`.
