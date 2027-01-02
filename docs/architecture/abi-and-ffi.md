# Luma ABI, Native Libraries (.so / .dll / .a), and FFI

> **Status.** `extern "C" function` (up to 16 scalar System V args, `unsafe` gated), `export "C" function` (`STB_GLOBAL`), relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`), `[dependencies.native]` in `luma.toml`, and `luma build --lib` (`.so`) work today on Linux x86-64 and link directly with `cc`/`ld` against C libraries. `.dll` output is still planned.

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

## 2. Exporting Luma Libraries as `.so` (`.dll` planned)

Mark public ABI functions with `export "C"`:

```ts
export "C" function lumaAdd(a: i64, b: i64): i64 {
    return a + b;
}
```

Build as a shared library:
```bash
luma build --lib --release   # emits build/release/lib<name>.so on Linux x86-64 (.dll output is still planned)
```

## 3. Calling Convention Guarantees
- **Linux / BSD / macOS / System V x86_64**: System V AMD64 ABI (`rdi, rsi, rdx, rcx, r8, r9`, return in `rax`).
- **Windows / UEFI x86_64**: Microsoft x64 ABI (`rcx, rdx, r8, r9`, 32-byte shadow space, return in `rax`).
- **ARM / RISC-V**: AAPCS32 / AAPCS64 and RISC-V psABI.

Details of `export "C"` and `extern "C"` on x86-64 System V:

- A slice parameter (`T[]`) is two integer arguments, a pointer and a length. Each of them takes the
  next free integer register or stack slot, as in a C prototype `(T *p, int64_t n)`.
- `f32` and `f64` go to `xmm0`-`xmm7` and then to the stack, counted apart from the integers.
- C may leave anything in the upper bits of a narrow argument (`i8` to `u32`, `bool`). An exported
  function extends them itself before it uses them.
- `tests/regressions/c_calls.py` checks this against the system's C compiler with random signatures
  of up to 16 parameters, in both directions.

System calls:

- Linux and FreeBSD programs make system calls directly. ARM64 Linux has its own numbers and its own
  layouts (`epoll_event` is 16 bytes there and 12 on x86-64).
- macOS programs also make system calls directly (`svc #0x80`) and import nothing. Apple supports only
  `libSystem` as a stable interface, so a future macOS could break them. The reason is size: importing
  `libSystem` doubles the smallest program from 16,673 to about 33,000 bytes. The compiler itself
  links `libSystem`. No generated code reads or writes `x18`.
- On ARM64 Linux, SHA-1, SHA-2 and AES instructions are used after a check of `AT_HWCAP`. CRC32
  instructions are used without one: every ARMv8.1 processor has them, a few ARMv8.0 ones do not.
