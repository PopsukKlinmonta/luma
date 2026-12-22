# `std/core` — Freestanding Zero-Runtime Core

`std/core` has zero OS dependencies and zero allocator assumptions. It is available on every target: Linux `x86_64`, 16-bit MBR, UEFI, Linux kernel modules, Raspberry Pi Pico (RP2040), ESP32, RISC-V, and aerospace/satellite controllers.

Includes:
- Scalar primitives (`i8`..`i64`, `u8`..`u64`, `bool`, `str`, `void`, `ptr`)
- Explicit `unsafe` hardware primitives (`mem_read`, `mem_write`, planned `port_in`, `port_out`, `asm`)
- Zero-cost bounds & result primitives
