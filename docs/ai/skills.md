# Luma Agent Skills (`skills.md`)

Use this guide whenever writing, compiling, or debugging Luma (`.lm`) code.

## 1. Choosing the Right Workflow
- **Quick script / prototype**: Write a single `.lm` file and execute directly:
  ```bash
  luma script.lm
  ```
- **Project**: Use Cargo-style project mode:
  ```bash
  luma new my_project [--template app|lib|mbr|uefi|kernel]
  luma build [--release] [--no-overflow-checks] [--target x86_64|linux-arm64|macos-arm64|macos-x86_64|windows-x86_64|obj|linux-kernel|uefi|mbr] [--single-core] [-l<lib>] [-L<dir>] [--link <file>]
  luma run
  luma check
  ```
  The `embedded` template is a scaffold for planned MCU targets and does not build yet.

## 2. Writing Valid, Idiomatic Luma
1. Prefer `const x = 1;` for values that do not change; use `let x = 1;` when reassignment is needed. Do not write `let mut` (Luma uses TypeScript mutability).
2. Never put `memRead`/`memWrite` (8/16/32/64), `addrOf(x)`, `fnPtr(f)`, `unsafe const`/`unsafe let` accesses, `unsafe function` calls, or `extern "C" function` calls outside an `unsafe { ... }` block.
3. Keep `unsafe { ... }` blocks as small as possible and wrap them inside safe functions.
4. Annotate function parameters and return types explicitly using `function` (`fn` is accepted as an alias). Functions get at most 6 argument registers and a slice parameter uses two:
   ```ts
   function sum(xs: readonly i64[]): i64 {
       let total = 0;
       for (const v of xs) { total += v; }
       return total;
   }
   ```
5. Use `@singleCore` when writing deterministic single-core code (e.g., boot sectors, single-core MCUs, or simple sequential tools).
6. Use `@target("mbr")` when writing a 16-bit 512-byte Master Boot Record sector.
7. `print(...)` / `println(...)` accept integers, `f32`/`f64`, `bool`, and `str`, not arrays or structs.
8. Name functions and variables in `camelCase` and `struct`/`enum` types in `PascalCase`.
9. Pick the narrowest integer type that fits the data (`u8` for bytes). Overflow checks are ON by default and stop the program (exit 101); use `+%` to wrap, `+|` to saturate, or `--no-overflow-checks` to opt out globally (bounds/div0/shift checks stay ON). Convert between types with `as`.
10. Pass arrays to functions as slices: `readonly T[]` to read, `T[]` to modify (the caller's array must be declared with `let`). Fixed arrays are typed `T[N]`. Functions cannot return arrays yet.
11. Use `T?` + `null` for optional scalar values (narrowed automatically by `if (p != null)`, `if (p == null) { return ...; }`, `&&`/`||`, or unwrapped with `??`), `Result<T, E>` with `ok(v)` / `err(e)`, postfix `?`, exhaustive `switch`, and zero-cost `try { ... } catch (e) { ... }` for recoverable errors, and `panic("msg")` for unrecoverable invariants (exits 101).
12. Use UTF-8 string operations (`s.len()`, `s == t`, `s + t`, `s[i]`, `s.slice(a, b)`, `s.startsWith()`, `s.endsWith()`, `s.contains()`, `s.indexOf(): i64?`), `.toString()` / `toString(x)`, `T.parse(s): Result<T, str>`, `mut p: Struct` parameters for in-place struct mutation, and built-in `"fs"` / `"os"` / `"net"` modules. Not available in v0.4.0: `char`, dynamic arrays (`Vec`/`Map`), user-defined generics, closures, packages.
13. `&&` and `||` short-circuit, so `b != 0 && a / b > 1` and `p != null && p > 0` are safe.
14. Split large programs into files. Mark shared functions `export function` and import them with `import { f, g as h } from "./lib/file.lm";` (paths are relative to the importing file). Only the main file may have top-level statements; keep helpers private unless another file needs them. See [parts/modules.md](parts/modules.md).

## 3. Debugging Compiler Diagnostics
Luma's compiler errors are structured for fast automated repair:
- Read the `error[EXXXX]` code and `--> file:line:col`.
- Read `caused by:` for the exact rule violated.
- Read `defined at:` / `used by:` to locate the symbol declaration and enclosing function.
- Apply the fix suggested under `help / what you can do:`.
- Re-run `luma check <file.lm>` before building.
- Runtime errors print `error: <what> at file:line:col` and exit with 101; jump to that location.
- A crash inside `unsafe` code prints `error: program terminated by signal N (...)` and exits with `128 + N`.
