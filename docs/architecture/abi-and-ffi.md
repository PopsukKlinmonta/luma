# Luma ABI, Native Libraries (.so / .dll / .a), and FFI

> **Partially implemented.** `extern "C" function` (up to 16 scalar System V args, `unsafe` gated), `export "C" function` (`STB_GLOBAL`), and relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`) work today and link directly with `cc`/`ld` against C libraries. `[dependencies.native]` in `luma.toml` and `luma build --lib` (`.so`/`.dll`) are still planned.

The goal is for Luma to both **consume** and **build** native libraries interoperable with C, Rust, Zig, and OS kernels.

## 1. Consuming Native Libraries (C / Rust `.so`, `.dll`, `.a`)

Place external shared or static libraries in your project's `libs/` directory (or link system libraries via `luma.toml`):

```toml
[package]
name = "sensor_app"
version = "0.1.0"

[dependencies.native]
fastmath = { path = "libs/libfastmath.so", abi = "C" }
crypto_rs = { path = "libs/libcrypto_rs.so", abi = "C" }
```

Declare foreign signatures with `extern "C"` and invoke them inside `unsafe { ... }` (because foreign C/Rust binaries cannot be statically verified by Luma's safe checker):

```ts
extern "C" function fastCrc32(ptr: u64, len: u64): u64;

function computeChecksum(addr: u64, size: u64): u64 {
    unsafe {
        return fastCrc32(addr, size);
    }
}
```

## 2. Exporting Luma Libraries as `.so` / `.dll`

Mark public ABI functions with `export "C"`:

```ts
export "C" function lumaAdd(a: i64, b: i64): i64 {
    return a + b;
}
```

Build as a shared library:
```bash
luma build --lib --release   # emits build/release/lib<name>.so (Linux) or <name>.dll (Windows)
```

## 3. Calling Convention Guarantees
- **Linux / BSD / macOS / System V x86_64**: System V AMD64 ABI (`rdi, rsi, rdx, rcx, r8, r9`, return in `rax`).
- **Windows / UEFI x86_64**: Microsoft x64 ABI (`rcx, rdx, r8, r9`, 32-byte shadow space, return in `rax`).
- **ARM / RISC-V**: AAPCS32 / AAPCS64 and RISC-V psABI.
