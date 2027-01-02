# `std/ffi` — Native Library Interoperability

Luma provides C-ABI interoperability through `extern "C"`, `export "C"`, `[dependencies.native]` in `luma.toml`, and `luma build --lib` (shared `.so` libraries on Linux x86-64).

See the FFI guide at [docs/human/guide/ffi.md](../../docs/human/guide/ffi.md) and the ABI design notes at [docs/architecture/abi-and-ffi.md](../../docs/architecture/abi-and-ffi.md).
