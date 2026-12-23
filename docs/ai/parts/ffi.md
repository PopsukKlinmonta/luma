# Luma FFI (`docs/ai/parts/ffi.md`)

Implemented for Linux `x86_64` via relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`):

- Foreign functions: `extern "C" function name(a: T, ...): R;` (up to 16 scalar args, System V AMD64 ABI including stack args > 6 and narrow return sign/zero-extension). Must be called inside `unsafe { ... }`.
- Exported functions: `export "C" function name(...): R { ... }` (or `export function ...`) emits `STB_GLOBAL` symbols in `.symtab`.
- Raw typed memory access inside `unsafe { ... }`: `memRead`/`memWrite` (64-bit), `memRead8/16/32` (`u8`/`u16`/`u32`), and `memWrite8/16/32`.
- Link the emitted `.o` with `cc app.o -l<lib> -o app`.

Planned:
- Automatic native library linking via `[dependencies.native]` in `luma.toml`.
- Direct `.so` / `.dll` emission via `luma build --lib`.
