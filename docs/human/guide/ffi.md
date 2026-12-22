# Using C, Rust & Native Libraries (`.so` / `.dll` / `.a`)

> **Planned, not implemented in v0.2.2.** `extern "C"` and `luma.toml` native dependencies are not supported yet; the examples below show the intended design.

Luma projects include a `libs/` directory for native shared or static libraries built in C, Rust, or Luma itself.

1. Drop `libfoo.so` (Linux) or `foo.dll` (Windows) into `libs/`.
2. Reference it in `luma.toml`:
   ```toml
   [dependencies.native]
   foo = { path = "libs/libfoo.so", abi = "C" }
   ```
3. Declare its C ABI signature and call it inside an `unsafe { ... }` block:
   ```ts
   extern "C" fn foo_compute(x: i64): i64;

   fn safe_compute(x: i64): i64 {
       unsafe {
           return foo_compute(x);
       }
   }
   ```
