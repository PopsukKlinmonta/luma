# Luma Memory Safety Model

Luma checks mutability and unsafe access at compile time. Checked builds also enforce integer overflow, division, shifts and bounds at runtime. A general borrow checker remains under development.

## Storage lifetimes

The x86_64 and ARM64 backends represent a string as a pointer to NUL-terminated bytes. Indexes and lengths count bytes. Each function that indexes strings or reads a length in a loop can cache up to two pointers and their lengths in its own frame. A pointer not in either slot causes a fresh scan and demotes the previous most-recent entry to the second slot. Every subscript still checks its index. Alternating three or more different strings can evict entries on every access.

An immutable string returned by concatenation, conversion or a case transform may escape through a return value, a struct or a collection. The runtime reserves the first slab in BSS and grows with fresh allocations of at least 64 KiB. Storage that may still have live references remains allocated until process exit and can grow under sustained allocation. Capacity overflow or failed slab allocation causes a fatal machine trap. Collection buffers have separate automatic cleanup. Appending an integer directly to a builder avoids creating a temporary string.

On hosted x86_64 and on Linux and macOS ARM64, eligible single-threaded
`while`, C-style `for` and range loops each save a position in the string
arena. The compiler checks whether a string can outlive an iteration,
including strings created inside helper calls. When an iteration ends,
the runtime can reuse those bytes and release any extra slabs. Rewinding
also clears the function's cached string length. Inner loops leave the
outer iteration's live strings intact. The allocator can keep released
pages for reuse, so resident memory can exceed live string storage.

Returning a string, capturing it in an escaping closure or storing it in
an outer collection can keep the loop from qualifying. Calls across
unsafe or mutable boundaries and programs with possible concurrent
access also limit reclamation. These checks do not bound the memory of
arbitrary programs. See the [request loop test](../../tests/fs/string_arena.py)
for a separate check of retained bytes and resident memory.

On hosted x86_64 targets, a loop-local `const text = fs.readFile(path)?` can
use a private byte vector when the code only reads its length, indexes its
bytes, or passes it directly to `fs.writeFile` as data. Each eligible read
site owns a separate vector in each function invocation. Refilling invalidates
the cached string length, and function exit frees the vector. Returning,
copying or storing the string, passing it to an arbitrary function, or taking
its address keeps the usual process-lifetime storage. A repeated write of an
immutable string can cache its length until the declaration runs again.

Network receive buffers are reusable scratch space. Copy a received value before retaining it across receives. The compiler disables the length cache for programs using receive or TCP accept. Foreign code and unsafe memory operations must preserve string immutability.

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

The following operations require an unsafe context.
- Raw memory reads and writes (`memRead(addr)`, `memWrite(addr, val)`)
- Hardware port I/O (`inb`, `outb`) and MMIO registers
- Inline assembly (`asm("...")`)
- Calling foreign C/Rust functions declared `extern "C"`
- Accessing `unsafe const`/`unsafe let` variables

Attempting any of these outside `unsafe { ... }` triggers `E0101` with exact source line, root cause, declaration site, usage site, and fix instructions.

### 3. Compile-Time Ownership (Design, Not Implemented)
The planned ownership model favors **single-pass lexical regions and second-class references** to keep checking fast:
- **Single owner per value**: Moving a heap/buffer handle invalidates the previous binding immediately in a single linear pass.
- **Lexical borrows (`ref T`, `mut ref T`)**: References cannot escape the lexical scope of their owner, eliminating complex lifetime annotations while preventing dangling pointers and data races across default multi-core tasks.
- **Bounds-checked slices**: Indexing safe arrays/slices checks bounds statically where provable, or inserts minimal inline bounds checks; bare-metal hot loops can opt out explicitly inside `unsafe { ... }`.
- **Thread safety for default multi-core**: Only immutable (`const`) values or explicit synchronized types (`std/sync`) may be shared across parallel tasks; unsynchronized mutable sharing is rejected at compile time.

## Automatic parallelization

Linux x86_64 recognizes eligible integer reductions, recursive calls, divide-and-conquer slice operations and server accept loops. The optimizer propagates known side effects through the call graph until purity flags stabilize.

Checked signed addition can overflow at an intermediate iteration even if the final sum fits. Conversely, a chunk that starts from zero can overflow when the original loop would succeed. A worker marks ambiguous reductions for ordered replay. Negative terms, a nonzero starting value, unsafe modular additions and chunk or merge overflow trigger the sequential path. Replay starts from the original accumulator and applies the ordinary checks in source order. Use `--single-core` to compare behavior.
