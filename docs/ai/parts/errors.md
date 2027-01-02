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
| `E0001` | Lexer | Unexpected character, unterminated string or invalid integer literal | Close quotes, check digits and separators, and keep integer literals within 64 bits |
| `E0002` | Parser | Unexpected token / missing delimiter (`;`, `)`, `}`) | Insert expected token |
| `E0101` | Memory Safety | Unsafe operation, `extern "C"` call, or `unsafe const`/`let` used in safe context | Wrap in `unsafe { ... }` or use safe `const`/`let` |
| `E0201` | Mutability | Assignment to `const` binding or `readonly T[]` slice, or passing `const` array as `T[]` | Change `const` to `let`, or parameter to `readonly T[]` |
| `E0202` | Scope | Duplicate variable or function name in same scope, or an imported name that clashes in the importing file | Rename binding or remove duplicate; `import { f as g }` |
| `E0203` | Control Flow | `break` or `continue` used outside a loop | Move inside a `for`/`while` loop or use `return` |
| `E0204` | Handle lifetime | A sync operation reuses a freed handle or immutable alias | Release the handle once, after its last use |
| `E0205` | Vector borrow | A mutable vector argument overlaps a slice of the same binding | Finish the mutation before passing the slice, or use another buffer |
| `E0301` | Resolution | Undeclared variable | Declare with `const` or `let` before use |
| `E0302` | Resolution | Undeclared function | Define `function <name>(...)` or fix typo |
| `E0303` | Call | Wrong number of arguments to function | Supply every required argument. Direct Luma calls can omit trailing defaults. |
| `E0304` | Call | An external function exceeds the argument limit | Use at most 16 scalar arguments for `extern "C"` |
| `E0305` | Modules | Cannot open an import or resolve a local package | Check the source path, dependency name and library entry. File paths start at the importer. Package paths start at the declaring manifest. |
| `E0306` | Modules | Imported function does not exist in that file, or is not `export function` | Fix the name or add `export` to the definition |
| `E0401` | Types | Type mismatch: assignment, operator operands of different types, call argument, return, invalid cast, negating an unsigned value, `str` comparison, array element/length/slice argument mismatch | Make types match or convert with `as` |
| `E0402` | Types | Integer literal does not fit the expected type (e.g. `const a: u8 = 300;`) | Use a wider type; check `T.MIN` / `T.MAX` |
| `E0403` | Bounds | Constant array index outside `0..length-1` | Use a valid index |
| `E0404` | Exhaustiveness | `switch` on an enum or `Result<T, E>` omits one or more variants without a `default:` arm | Add `case` arms for every missing variant (`ok`/`err` for `Result`), or add `default:` |
| `E0501` | Target | Unsupported target, operation or value width. The smaller backends identify the first unavailable expression. | Check the selected target and use a supported operation or a backend with the required width. |
| `E0502` | Version | Project `luma_version` or `@luma("...")` requires newer compiler | Upgrade Luma or lower minimum version |

## Runtime Errors
Checked automatically in every build. The program prints one line to stderr and exits with code **101**:

```
error: integer overflow at main.lm:12:15
error: division by zero at main.lm:4:14
error: shift amount out of range at main.lm:7:20
error: index out of bounds (index 5, length 3) at main.lm:9:13
error: panic: assertion failed at main.lm:15:5
error: panic: <message> at main.lm:16:5
```

With `--release` the checks stay on, but each function shares one error path, so the message names the function and its definition line instead of the exact call/expression line (including for failed `assert` and `panic`):

```
error: integer overflow in function 'grow' (defined at main.lm:3)
error: index out of bounds (index 5, length 3) in function 'get' (defined at main.lm:8)
error: panic: assertion failed in function 'check' (defined at main.lm:14)
error: panic: <message> in function 'fail' (defined at main.lm:19)
```

Use `+%` / `-%` / `*%` for intentional wrapping and `+|` / `-|` / `*|` for saturating arithmetic.

## Crashes
If a program still crashes (for example a bad `memRead` address inside `unsafe`), `luma file.lm` / `luma run` prints `error: program terminated by signal N (NAME: ...)` and exits with `128 + N`:

| Signal | Exit code | Typical cause |
| :--- | :--- | :--- |
| `SIGSEGV` (11) | 139 | invalid `memRead`/`memWrite` address or stack overflow |
