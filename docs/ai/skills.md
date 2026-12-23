# Luma Agent Skills (`skills.md`)

Use this guide whenever writing, compiling, or debugging Luma (`.lm`) code.

## 1. Choosing the Right Workflow
- **Quick script / prototype**: Write a single `.lm` file and execute directly:
  ```bash
  luma script.lm
  ```
- **Project**: Use Cargo-style project mode:
  ```bash
  luma new my_project [--template app|lib|mbr|uefi]
  luma build [--release] [--target x86_64|mbr|uefi] [--single-core]
  luma run
  luma check
  ```
  The `kernel` and `embedded` templates are scaffolds for planned targets and do not build yet.

## 2. Writing Valid, Idiomatic Luma
1. Always start bindings as immutable (`let x = 1;`). Only add `mut` (`let mut x = 1;`) when reassignment is actually needed.
2. Never put `memRead`, `memWrite`, `unsafe let` accesses, or `unsafe fn` calls outside an `unsafe { ... }` block.
3. Keep `unsafe { ... }` blocks as small as possible and wrap them inside safe functions.
4. Annotate function parameters and return types explicitly. Functions get at most 6 argument registers and a slice parameter uses two:
   ```ts
   fn sum(xs: [i64]): i64 {
       let mut total = 0;
       for (let v of xs) { total += v; }
       return total;
   }
   ```
5. Use `@singleCore` when writing deterministic single-core code (e.g., boot sectors, single-core MCUs, or simple sequential tools).
6. Use `@target("mbr")` when writing a 16-bit 512-byte Master Boot Record sector.
7. `print(...)` / `println(...)` accept integers, `bool` and `str`, not arrays.
8. Name functions and variables in `camelCase`.
9. Pick the narrowest integer type that fits the data (`u8` for bytes). Overflow stops the program; use `+%` to wrap or `+|` to saturate on purpose. Convert between types with `as`.
10. Pass arrays to functions as slices: `[T]` to read, `mut [T]` to modify (the caller's array must be `let mut`). Functions cannot return arrays yet.
11. Not available in v0.2.3: floats, structs, enums, `match`, `null`/`T?`, `Result`/`try`, string comparison or concatenation, dynamic arrays, `extern`, packages.
12. `&&` and `||` short-circuit, so `b != 0 && a / b > 1` is safe.
13. Split large programs into files. Mark shared functions `export fn` and import them with `import { f, g as h } from "./lib/file.lm";` (paths are relative to the importing file). Only the main file may have top-level statements; keep helpers private unless another file needs them. See [parts/modules.md](parts/modules.md).

## 3. Debugging Compiler Diagnostics
Luma's compiler errors are structured for fast automated repair:
- Read the `error[EXXXX]` code and `--> file:line:col`.
- Read `caused by:` for the exact rule violated.
- Read `defined at:` / `used by:` to locate the symbol declaration and enclosing function.
- Apply the fix suggested under `help / what you can do:`.
- Re-run `luma check <file.lm>` before building.
- Runtime errors print `error: <what> at file:line:col` and exit with 101; jump to that location.
- A crash inside `unsafe` code prints `error: program terminated by signal N (...)` and exits with `128 + N`.
