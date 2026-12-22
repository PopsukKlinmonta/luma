# Luma FFI (`docs/ai/parts/ffi.md`)

> **Not implemented in v0.1.0.** The syntax below is the planned design. Do not generate it for v0.1.0 code: `extern "C"` currently fails with `E0002`.

Planned:
- Native libraries (C, Rust, or other languages) in `libs/` as `.so`, `.dll`, or `.a`.
- Declared in `luma.toml` under `[dependencies.native]`.
- Foreign functions bound with `extern "C" fn name(...): T;` and called only inside `unsafe { ... }`.
- Luma functions exported with `export "C" fn ...` and built with `luma build --lib`.
