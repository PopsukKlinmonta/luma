# Luma Memory Safety Model

Luma aims to enforce memory safety at compile time with no garbage collector and no runtime overhead.

> **Implementation status (v0.2.3):** Rules 1 and 2 are implemented (`const` immutable bindings, `let` mutable bindings, `readonly T[]` slices, and the `unsafe` gate for `memRead`/`memWrite` (8/16/32/64), `unsafe const`/`let`, `unsafe function`, and `extern "C" function`). Arrays are always bounds checked, and integer overflow, division by zero and out-of-range shifts stop the program. Slices exist only as function parameters (`readonly T[]` read-only, `T[]` writable, and a `let` array is required to pass `T[]`), so a slice can never outlive the array it points to. Port I/O, inline assembly, pointers, heap allocation and the rest of rule 3 are design only.

## Core Rules

### 1. Memory-Safe Bindings (`const` vs `let`)
```ts
const num = 1;     // Safe, immutable i64 — cannot be reassigned or mutated
let cnt = 0;       // Safe, mutable i64 — memory-safe with overflow/bounds checks
```
Reassigning a `const` binding or mutating a `readonly T[]` slice produces a detailed compile-time error (`E0201`).

### 2. Explicit `unsafe` Opt-In
Low-level hardware and raw-memory operations are **forbidden in safe code** and require explicit opt-in via either:
- An `unsafe { ... }` block
- An `unsafe const` or `unsafe let` binding (which can only be read/written inside `unsafe { ... }`)
- An `unsafe function` declaration (which can only be called inside `unsafe { ... }`)

Operations requiring `unsafe` (implemented: `memRead`/`memWrite` 8/16/32/64, `unsafe const`/`let` access, `unsafe function` calls, `extern "C"` calls; the rest are planned):
- Raw memory reads and writes (`memRead(addr)`, `memWrite(addr, val)`)
- Hardware port I/O (`portIn`, `portOut`) and MMIO registers
- Inline assembly (`asm("...")`)
- Calling foreign C/Rust functions declared `extern "C"`
- Dereferencing raw pointers (`ptr<T>`) or accessing `unsafe const`/`unsafe let` variables

Attempting any of these outside `unsafe { ... }` triggers `E0101` with exact source line, root cause, declaration site, usage site, and fix instructions.

### 3. Compile-Time Ownership (Design, Not Implemented)
The planned ownership model favors **single-pass lexical regions and second-class references** to keep checking fast:
- **Single owner per value**: Moving a heap/buffer handle invalidates the previous binding immediately in a single linear pass.
- **Lexical borrows (`ref T`, `mut ref T`)**: References cannot escape the lexical scope of their owner, eliminating complex lifetime annotations while preventing dangling pointers and data races across default multi-core tasks.
- **Bounds-checked slices**: Indexing safe arrays/slices checks bounds statically where provable, or inserts minimal inline bounds checks; bare-metal hot loops can opt out explicitly inside `unsafe { ... }`.
- **Thread safety for default multi-core**: Only immutable (`const`) values or explicit synchronized types (`std/sync`) may be shared across parallel tasks; unsynchronized mutable sharing is rejected at compile time.

## Automatic Parallelization (Implemented)
Today the compiler only parallelizes code it can prove safe: a `for .. of` loop whose body calls only pure functions (no `unsafe`, `print`, or memory builtins) and updates a single outer accumulator with `acc += expr` or `acc = (acc + expr) % C`, and pure binary recursion of the form `return f(a) + f(b)`. Functions that run repeatedly (called from a loop or from recursion) are not parallelized. Output is identical with or without `--single-core`.
