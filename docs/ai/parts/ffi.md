# Luma FFI & Native Libraries Part (`docs/ai/parts/ffi.md`)

- Native libraries from C, Rust, or other languages live in `libs/` as `.so`, `.dll`, or `.a`.
- Declare native dependencies in `luma.toml` under `[dependencies.native]`.
- Bind foreign functions with `extern "C" fn ...;` and invoke them inside `unsafe { ... }`.
- Export Luma functions to C/Rust callers with `export "C" fn ...`.
