# Luma FFI (`docs/ai/parts/ffi.md`)

Implemented for Linux `x86_64` via relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`), native shared library emission (`luma build --lib` -> `.so`), CLI linking (`-l<lib>` / `-L<dir>` / `--link <file>`), and declarative `[dependencies.native]` in `luma.toml`:

- Foreign functions: `extern "C" function name(a: T, ...): R;` (up to 16 mixed int/float System V AMD64 ABI args in `rdi..r9`, `xmm0..xmm7`, and stack overflow, `al = xmm_count`, `xmm0` float return, narrow integer sign/zero extension). Must be called inside `unsafe { ... }`.
- Exported C functions & callbacks: `export "C" function name(...): R { ... }` receives `f32`/`f64` params in `xmm0..xmm7`, returns floats in `xmm0`, and emits `STB_GLOBAL` symbols in `.symtab`.
- Native shared libraries (`.so`): `luma build --lib mylib.lm -o libmylib.so` compiles to a relocatable `.o` and links a shared library exporting all `export "C"` functions directly callable from C, Python `ctypes`, or Rust.
- Raw pointers, inline assembly & callbacks inside `unsafe { ... }`: `addrOf(lvalue): ptr` (locals, structs, struct fields, array elements), `fnPtr(funcName): ptr` (defined Luma functions), `asm("...")`, `memRead`/`memWrite` (8/16/32/64-bit), and x86 port I/O `inb(port: u16): u8` / `outb(port: u16, val: u8)`.
- Full `.bss` section relocation support in ELF64 `.o`, so strings (`+`, `.toString()`, `.trim()`, `.replace()`), `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder`, `"fs"`, and `"os"` work seamlessly inside linked native binaries and shared libraries.
- Declarative native dependencies in `luma.toml` (auto-linked on both `luma build` and `luma run`):
  ```toml
  [dependencies.native]
  libs = ["SDL2", "m"]
  paths = ["./libs"]
  ```
- One-command CLI native linking & shared libraries:
  ```bash
  luma build --lib mylib.lm -o libmylib.so
  luma build examples/scripts/ffi_math.lm -lm -o math_demo
  luma build examples/gui_sdl2/src/main.lm -lSDL2 -o luma_gui
  luma build app.lm -L./libs --link helper.o -lmyrustlib -o app
  ```

## Tested callers

[The shared library example](../../../tests/ffi/bridge.lm) exposes hardware math and a string conversion to [C](../../../tests/ffi/caller.c) and [Rust](../../../tests/ffi/caller.rs). Pass a valid NUL-terminated input. Treat the returned pointer as read-only and owned by the loaded library. Never free it, construct an owning Rust `CString` from it, or use it after unloading the library. Run `make test` on Linux x86_64 with `cc` and `rustc` in PATH to exercise both callers.
