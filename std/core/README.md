# `std/core` — Freestanding Zero-Runtime Core

`std/core` has zero OS dependencies and zero allocator assumptions. It is available on every target: Linux `x86_64`, 16-bit MBR, UEFI, Linux kernel modules, Raspberry Pi Pico (RP2040), ESP32, RISC-V, and aerospace/satellite controllers.

Includes:
- Scalar primitives (`i8`..`i64`, `u8`..`u64`, `bool`, `str`, `void`, `ptr`)
- Explicit `unsafe` hardware primitives (`memRead`, `memWrite`, planned `port_in`, `port_out`, `asm`)
- Zero-cost bounds & result primitives
- Integer math helpers in `./math` (`abs`, `clamp`)

## Integer math helpers

Import `abs` and `clamp` from `./math` using the relative path from your
source file:

- `abs(x: i64): i64` — absolute value of a signed 64-bit integer.
- `clamp(v: i64, lo: i64, hi: i64): i64` — clamps `v` to the inclusive range `[lo, hi]`.

```lm
import { abs, clamp } from "./std/core/math";

function main() {
    println(abs(-7));
    println(clamp(12, 0, 10));
}
```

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

The sort is stable. It uses insertion sort below 64 elements and skips
the radix passes on already ordered data. Most inputs use a 256-entry
counter table (2 KiB) and up to eight byte passes. At 4,096 elements or
more, when the distance between the minimum and maximum exceeds 65,535,
the sort can use 11-bit digits and up to six passes. For keys that
fit a 21-bit interval, it can count both digits in one scan. It checks
every key against the interval before writing to either array and
falls back to a full range scan if the estimate misses an outlier.
Allow up to 24 KiB of stack for counters in addition to the caller's
reusable scratch space. Use a target with full 64-bit integer support.
