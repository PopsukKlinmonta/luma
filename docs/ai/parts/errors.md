# Luma Diagnostic Error Codes (`docs/ai/parts/errors.md`)

Every Luma compiler error prints:
1. `error[EXXXX]: <summary>`
2. `  --> <file>:<line>:<col>`
3. Exact source line + caret highlight (`^^^`)
4. `  caused by: <root cause>`
5. `  defined at:` / `  used by:` symbol provenance (when relevant)
6. `  help / what you can do: <actionable fix>`

## Code Table
| Code | Category | Meaning | Fix |
| :--- | :--- | :--- | :--- |
| `E0001` | Lexer | Unexpected character or unterminated string | Fix syntax or close quotes `"` |
| `E0002` | Parser | Unexpected token / missing delimiter (`;`, `)`, `}`) | Insert expected token |
| `E0101` | Memory Safety | Unsafe operation or `unsafe let` used in safe context | Wrap in `unsafe { ... }` or use safe `let` |
| `E0201` | Mutability | Assignment to immutable `let` or `const` binding | Change declaration to `let mut <name> = ...` |
| `E0202` | Scope | Duplicate variable or function name in same scope | Rename binding or remove duplicate |
| `E0203` | Control Flow | `break` or `continue` used outside a loop | Move inside a `for`/`while` loop or use `return` |
| `E0301` | Resolution | Undeclared variable | Declare with `let <name> = ...` before use |
| `E0302` | Resolution | Undeclared function | Define `fn <name>(...)` or fix typo |
| `E0303` | Call | Wrong number of arguments to function | Match parameter count of target function |
| `E0304` | Call | Function declares more than 6 parameters | Use 6 or fewer parameters |
| `E0401` | Types | Type mismatch in assignment, operator, call, return, range bound, or comparison of `str` values | Align expression type (`i64`, `bool`); do not compare `str` |
| `E0501` | Target | Unsupported target or feature unavailable on target | Select supported target (`x86_64`, `mbr`) |
| `E0502` | Version | Project `luma_version` or `@luma("...")` requires newer compiler | Upgrade Luma or lower minimum version |

## Runtime Failures
There is no runtime error handling yet. If a compiled program crashes, `luma file.lm` / `luma run` prints `error: program terminated by signal N (NAME: ...)` and exits with `128 + N`:

| Signal | Exit code | Typical cause |
| :--- | :--- | :--- |
| `SIGFPE` (8) | 136 | integer division or modulo by zero |
| `SIGSEGV` (11) | 139 | invalid `mem_read`/`mem_write` address or stack overflow |
