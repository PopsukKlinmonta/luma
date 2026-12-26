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

Rule of thumb for LLMs: Prefer `const` and `readonly T[]` unless mutation is needed; keep all application logic safe and isolate raw address/MMIO/FFI calls inside minimal `unsafe { ... }` blocks.

On x86_64 and ARM64, strings created by the string allocator live until exit. Owned collection buffers have separate lifetimes. Reuse builders and avoid repeated conversions in long-running loops. Network receive buffers can be overwritten by later calls. Copy their contents before retaining them.
