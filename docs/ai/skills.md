# Luma Agent Skills (`skills.md`)

Use this guide whenever writing, compiling, or debugging Luma (`.lm`) code.

## 1. Choosing the Right Workflow
- **Quick script / prototype**: Write a single `.lm` file and execute directly:
  ```bash
  luma script.lm
  ```
- **Project**: Use Cargo-style project mode:
  ```bash
  luma new my_project [--template app|lib|mbr]
  luma build [--release] [--target x86_64|mbr] [--single-core]
  luma run
  luma check
  ```
  The `uefi`, `kernel`, and `embedded` templates are scaffolds for planned targets and do not build yet.

## 2. Writing Valid, Idiomatic Luma
1. Always start bindings as immutable (`let x = 1;`). Only add `mut` (`let mut x = 1;`) when reassignment is actually needed.
2. Never put `mem_read`, `mem_write`, `unsafe let` accesses, or `unsafe fn` calls outside an `unsafe { ... }` block.
3. Keep `unsafe { ... }` blocks as small as possible and wrap them inside safe functions.
4. Annotate function parameters and return types explicitly, and use at most 6 parameters:
   ```ts
   fn sum(a: i64, b: i64): i64 {
       return a + b;
   }
   ```
5. Use `@single_core` when writing deterministic single-core code (e.g., boot sectors, single-core MCUs, or simple sequential tools).
6. Use `@target("mbr")` when writing a 16-bit 512-byte Master Boot Record sector.
7. `print(...)` / `println(...)` accept string literals (`str`) and integer expressions.
8. Do not compare or concatenate `str` values, and do not use bitwise operators, `%=`, `match`, arrays, structs, `extern`, or `export "C"`: none of these exist in v0.1.0.
9. `&&` and `||` short-circuit, so `b != 0 && a / b > 1` is safe.

## 3. Debugging Compiler Diagnostics
Luma's compiler errors are structured for fast automated repair:
- Read the `error[EXXXX]` code and `--> file:line:col`.
- Read `caused by:` for the exact rule violated.
- Read `defined at:` / `used by:` to locate the symbol declaration and enclosing function.
- Apply the fix suggested under `help / what you can do:`.
- Re-run `luma check <file.lm>` before building.
- A runtime crash prints `error: program terminated by signal N (...)` and exits with `128 + N` (e.g. 136 for division by zero).
