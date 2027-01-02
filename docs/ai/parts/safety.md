# Luma Memory Safety Part (`docs/ai/parts/safety.md`)

| Pattern | Allowed in safe code? | Diagnostic if violated |
| :--- | :---: | :--- |
| `const x = 1;` | Yes | — |
| `x = 2;` (on `const x`) | **No** | `E0201` (immutable binding) |
| `let x = 1; x = 2;` | Yes | — |
| `xs[0] = 1;` (on `readonly T[]` or `const` array) | **No** | `E0201` (read-only slice / immutable array) |
| `unsafe const p = 0xB8000;` / `unsafe let p = ...;` | Yes (marks `p` unsafe) | Reading/writing `p` outside `unsafe { }` triggers `E0101` |
| `memRead(addr)` / `memWrite(addr, v)` (8/16/32/64) | **No** | `E0101` (requires `unsafe { ... }`) |
| Calling `unsafe function foo()` or `extern "C" function` | **No** | `E0101` (requires `unsafe { ... }`) |
| `unsafe { memWrite(p, 42); }` | Yes | — |

Runtime checks (ON by default in debug and `--release`, exit 101): integer overflow, array/slice bounds, division by zero, and oversized shift. Passing `--no-overflow-checks` opts out of integer overflow traps (arithmetic wraps), while array bounds, division-by-zero and shift checks remain active.

For `Vec<i64>` and `Vec<u64>`, `.sum()` starts at zero and checks additions
from left to right. An empty vector returns zero. Summing `i64.MAX`, `1`
and `-1` in that order traps at the second element, even though the final
mathematical total would fit. The diagnostic points to the `.sum()` call
in debug builds.

On x86-64, the compiler can sum a block of 64 values together when it
can prove that every intermediate sum fits. It resumes ordered addition
at the start of the first block that fails this check. This also applies
when the CPU lacks AVX2. Applications need no CPU-specific build flags.

Rule of thumb for LLMs: Prefer `const` and `readonly T[]` unless mutation is needed; keep all application logic safe and isolate raw address/MMIO/FFI calls inside minimal `unsafe { ... }` blocks.

The runtime can reuse temporary string storage after each iteration of a single-threaded loop when the compiler can prove that every temporary stays inside the loop. This applies to x86_64 and to eligible `while` loops on Linux and macOS ARM64. Allocated strings that escape the loop stay valid until exit.

Owned collection buffers have separate lifetimes. Reuse builders and avoid repeated conversions in long-running loops. Network receive buffers can be overwritten by later calls. Copy their contents before retaining them.

Passing a vector to a slice parameter borrows its current storage. The full
compiler reports `E0205` for `grow(v, v)` when `grow` takes `mut dst: Vec<i64>`
and `src: readonly i64[]`. Replacing or growing `dst` could invalidate `src`.
This check covers either argument order and both slice types. It also catches
`consume(v, append(v))` when `append` takes a mutable vector. Compute `append(v)`
in a separate statement first so `consume` receives the updated slice.

Repeated read-only arguments are allowed. The check tracks direct uses of one
binding, checks both sides of `&&` and `||` conservatively, and does not infer
aliases across function boundaries.

## Sync handles

Give a mutex, atomic or channel one owner. Stop the workers and join
them before freeing a handle they share. Closing a channel stops new
sends. Receivers can still drain queued values before the owner frees it.

When a local `const` comes from `sync.atomicNew`, `sync.mutexNew` or
`sync.chanNew`, a standalone free invalidates its immutable aliases.
A later sync operation on that path reports `E0204` at the argument and
points back to the constructor. See the [accepted cases](../../../tests/sync/handle_lifetime.lm)
and [diagnostic examples](../../../tests/diagnostics/sync_lifetime_fail.lm).

The check follows releases out of nested blocks. After an `if` chain,
it treats a handle as freed only when every arm, including a final
`else`, frees the same handle. Each arm can use a different alias.
A release on only some paths or inside a loop does not establish that
the handle is freed afterward.

The caller must still coordinate lifetimes across loop iterations,
function calls and threads. The check cannot prove ownership for mutable
bindings or computed or stored integers. See also
[buffer ownership at the C ABI](ffi.md#who-releases-a-native-buffer).

## Collection moves and borrows

In the full compiler, assigning a local vector to another binding moves
ownership. For example, after `const saved = values;`, use `saved.len()`.
Reading the moved value through `values` can produce `E0206`, even when
the move only happens on one path through a switch.

To read part of a vector without transferring ownership, declare a
parameter such as `values: readonly i64[]` and pass `scores[1..4]` directly
to the function. The slice starts at index 1 and excludes index 4. An
`i64[]` parameter allows the callee to change the original elements.
Avoid overlapping arguments when one can write to the shared data.

If an asynchronous call borrows a local, await the task before changing
that local or assigning another task to the same handle. For a task
returning a vector, bind the awaited result before indexing it.
