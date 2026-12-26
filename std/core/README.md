# `std/core` — Freestanding Zero-Runtime Core

`std/core` has zero OS dependencies and zero allocator assumptions. It is available on every target: Linux `x86_64`, 16-bit MBR, UEFI, Linux kernel modules, Raspberry Pi Pico (RP2040), ESP32, RISC-V, and aerospace/satellite controllers.

Includes:
- Scalar primitives (`i8`..`i64`, `u8`..`u64`, `bool`, `str`, `void`, `ptr`)
- Explicit `unsafe` hardware primitives (`memRead`, `memWrite`, planned `port_in`, `port_out`, `asm`)
- Zero-cost bounds & result primitives

## Sorting signed integers

Import `radixSortI64` from `./sort` using the relative path from your
source file. Pass two distinct arrays. The scratch array must have at
least as many elements as the input. A shorter buffer returns `false`
without changing either array.

```lm
let xs = [5, -1, 5, 0];
let scratch = [0; 4];
println(radixSortI64(xs, scratch));
println(xs[0]);
```

The sort is stable and uses insertion sort below 64 elements. Larger
inputs need up to eight byte passes, a 256-entry count table on the
stack and the caller's reusable scratch space. The number of passes
depends on the distance between the smallest and largest values.
Use a target with full 64-bit integer support.
