# Luma FFI (`docs/ai/parts/ffi.md`)

Implemented for Linux `x86_64` via relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`) and one-command native linking (`-l<lib>` / `-L<dir>` / `--link <file>`):

- Foreign functions: `extern "C" function name(a: T, ...): R;` (up to 16 mixed int/float System V AMD64 ABI args in `rdi..r9`, `xmm0..xmm7`, and stack overflow, `al = xmm_count`, `xmm0` float return, narrow integer sign/zero extension). Must be called inside `unsafe { ... }`.
- Exported C callbacks: `export "C" function name(...): R { ... }` receives `f32`/`f64` params in `xmm0..xmm7`, returns floats in `xmm0`, and emits `STB_GLOBAL` symbols in `.symtab`.
- Raw pointers & callbacks inside `unsafe { ... }`: `addrOf(lvalue): ptr` (locals, structs, struct fields, array elements), `fnPtr(funcName): ptr` (defined Luma functions), `memRead`/`memWrite` (64-bit), and `memRead8/16/32` / `memWrite8/16/32`.
- Full `.bss` section relocation support in ELF64 `.o`, so v0.4 strings (`+`, `.toString()`), `"fs"`, and `"os"` work seamlessly inside linked native binaries.
- One-command native linking:
  ```bash
  luma build examples/scripts/ffi_math.lm -lm -o math_demo
  luma build examples/gui_sdl2/src/main.lm -lSDL2 -o luma_gui
  luma build app.lm -L./libs --link helper.o -lmyrustlib -o app
  ```

Planned:
- Declarative `[dependencies.native]` in `luma.toml`.
- Direct `.so` / `.dll` emission via `luma build --lib`.
