# Luma Memory Safety Part (`docs/ai/parts/safety.md`)

| Pattern | Allowed in safe code? | Diagnostic if violated |
| :--- | :---: | :--- |
| `let x = 1;` | Yes | — |
| `x = 2;` (on `let x`) | **No** | `E0201` (immutable binding) |
| `let mut x = 1; x = 2;` | Yes | — |
| `unsafe let p = 0xB8000;` (declared) | Yes (marks `p` unsafe) | Reading/writing `p` outside `unsafe { }` triggers `E0101` |
| `mem_read(addr)` / `mem_write(addr, v)` | **No** | `E0101` (requires `unsafe { ... }`) |
| Calling `unsafe fn foo()` | **No** | `E0101` (requires `unsafe { ... }`) |
| `unsafe { mem_write(p, 42); }` | Yes | — |

Rule of thumb for LLMs: Keep all application logic safe; isolate raw address/MMIO/FFI calls inside minimal `unsafe { ... }` blocks.
