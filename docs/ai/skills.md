# Luma Agent Skills (`skills.md`)

Use this guide whenever writing, compiling, or debugging Luma (`.lm`) code.

## 1. Choosing the Right Workflow
- **Quick script / prototype**: Write a single `.lm` file and execute directly:
  ```bash
  luma script.lm
  ```
- **Serious project / multi-file / native libs**: Use Cargo-style project mode:
  ```bash
  luma new my_project [--template app|lib|mbr|uefi|kernel|embedded]
  luma build [--release] [--target x86_64|mbr] [--single-core]
  luma run
  luma check
  ```

## 2. Writing Valid, Idiomatic Luma
1. Always start bindings as immutable (`let x = 1;`). Only add `mut` (`let mut x = 1;`) when reassignment is actually needed.
2. Never put `mem_read`, `mem_write`, `port_in`, `port_out`, `unsafe let` accesses, or `extern` FFI calls outside an `unsafe { ... }` block.
3. Keep `unsafe { ... }` blocks as small as possible and wrap them inside safe functions.
4. Annotate function parameters and return types explicitly:
   ```ts
   fn sum(a: i64, b: i64): i64 {
       return a + b;
   }
   ```
5. Use `@single_core` when writing deterministic single-core code (e.g., boot sectors, single-core MCUs, or simple sequential tools).
6. Use `@target("mbr")` when writing a 16-bit 512-byte Master Boot Record sector.
7. Prefer `println(...)` and `print(...)` — both accept string literals (`str`) and integer expressions (`i64`).

## 3. Debugging Compiler Diagnostics
Luma's compiler errors are structured for fast automated repair:
- Read the `error[EXXXX]` code and `--> file:line:col`.
- Read `caused by:` for the exact rule violated.
- Read `defined at:` / `used by:` to locate the symbol declaration and enclosing function.
- Apply the fix suggested under `help:`.
- Re-run `luma check <file.lm>` before building.
