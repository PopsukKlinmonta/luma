# Luma Memory Safety Model

Luma enforces **memory safety by default at compile time** with **zero garbage collector and zero runtime overhead**, keeping compilation fast even in a pure-ASM compiler.

## Core Rules

### 1. Safe & Immutable by Default
```ts
let num = 1;       // Safe, immutable i64 — cannot be reassigned or aliased mutably
let mut cnt = 0;   // Safe, mutable i64 — explicit opt-in to mutation
```
Reassigning a non-`mut` binding produces a detailed compile-time error (`E0201`).

### 2. Explicit `unsafe` Opt-In
Low-level hardware and raw-memory operations are **forbidden in safe code** and require explicit opt-in via either:
- An `unsafe { ... }` block
- An `unsafe let` binding (which can only be read/written inside `unsafe { ... }`)
- An `unsafe fn` declaration (which can only be called inside `unsafe { ... }`)

Operations requiring `unsafe`:
- Raw memory reads and writes (`mem_read(addr)`, `mem_write(addr, val)`)
- Hardware port I/O (`port_in`, `port_out`) and MMIO registers
- Inline assembly (`asm("...")`)
- Calling foreign C/Rust `.so`/`.dll` functions declared `extern`
- Dereferencing raw pointers (`ptr<T>`) or accessing `unsafe let` variables

Attempting any of these outside `unsafe { ... }` triggers `E0101` with exact source line, root cause, declaration site, usage site, and fix instructions.

### 3. Fast Compile-Time Ownership (Zero-Runtime Design)
Unlike heavy full-graph NLL borrow checkers that slow down compilation, Luma's ownership design favors **single-pass lexical regions and second-class references**:
- **Single owner per value**: Moving a heap/buffer handle invalidates the previous binding immediately in a single linear pass.
- **Lexical borrows (`ref T`, `mut ref T`)**: References cannot escape the lexical scope of their owner, eliminating complex lifetime annotations while preventing dangling pointers and data races across default multi-core tasks.
- **Bounds-checked slices**: Indexing safe arrays/slices checks bounds statically where provable, or inserts minimal inline bounds checks; bare-metal hot loops can opt out explicitly inside `unsafe { ... }`.
- **Thread safety for default multi-core**: Only immutable (`let`) values or explicit synchronized types (`std/sync`) may be shared across parallel tasks; unsynchronized mutable sharing is rejected at compile time.
