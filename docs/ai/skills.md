# Luma Agent Skills (`skills.md`)

Use this guide whenever writing, compiling, or debugging Luma (`.lm`) code.

## 1. Choosing the Right Workflow
- **Quick script / prototype**: Write a single `.lm` file and execute directly:
  ```bash
  luma script.lm
  ```
- **Project**: Use Cargo-style project mode:
  ```bash
  luma new my_project [--template app|lib|mbr|uefi|kernel|embedded]
  luma build [--release] [--no-overflow-checks] [--lib] [--target x86_64|linux-arm64|linux-arm32|linux-x86|riscv64|riscv32|arm-cortex-m|pico|macos-arm64|macos-x86_64|windows-x86_64|windows-x86|windows-arm64|windows-arm32|obj|linux-kernel|uefi|uefi-arm64|mbr] [--single-core] [-l<lib>] [-L<dir>] [--link <file>]
  luma run
  luma check
  luma test [file.lm]
  luma fmt [--check | --stdout | --stdin] [file.lm...]
  ```
  All 6 project templates (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`) build today (`embedded` emits RP2040 UF2 firmware).

## 2. Writing Valid, Idiomatic Luma
1. Prefer `const x = 1;` for values that do not change; use `let x = 1;` when reassignment or in-place mutation (`v.push(...)`, `m.set(...)`, `s.add(...)`, `sb.append(...)`, `p.x = ...`) is needed. Do not write `let mut` (Luma uses TypeScript mutability).
2. Never put `memRead`/`memWrite` (8/16/32/64), inline `asm("...")`, x86 `inb`/`outb`, `addrOf(x)`, `fnPtr(f)`, `unsafe const`/`unsafe let` accesses, `unsafe function` calls, or `extern "C" function` calls outside an `unsafe { ... }` block.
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
6. Use `@target("mbr")` for 16-bit 512-byte Master Boot Record sectors, `@target("uefi")` for PE32+ EFI apps, `@target("linux-kernel")` for freestanding `.o` modules (supports `inb`/`outb`, `asm`, & `memRead`/`memWrite`), `--target riscv64` / `--target riscv32` for static RISC-V Linux ELF64/ELF32 binaries, and `--target arm-cortex-m` (`pico`) for Thumb-2 UF2 firmware.
7. `print(...)` / `println(...)` accept integers, `f32`/`f64`, `bool`, and `str`, not arrays, `Vec`, or structs.
8. Name functions and variables in `camelCase` and `struct`/`enum` types in `PascalCase`.
9. Pick the narrowest integer type that fits the data (`u8` for bytes). Overflow checks are ON by default and stop the program (exit 101); use `+%` to wrap, `+|` to saturate, or `--no-overflow-checks` to opt out globally (bounds/div0/shift checks stay ON). Convert between types with `as`.
10. Use fixed arrays `T[N]` for stack buffers, `Vec<T>` (`let v = Vec<i64>.new();`) for dynamic lists, `Map<K, V>` (`let m = Map<str, i64>.new();`) for key-value maps, and `Set<T>` (`let s = Set<i64>.new();`) for unique sets. `Vec`, `Map`, `Set`, and `StringBuilder` free their backing memory automatically at scope exit (zero GC). Pass `mut v: Vec<T>` / `mut m: Map<K, V>` / `mut s: Set<T>` / `mut p: Struct` to mutate in place.
11. Use `T?` + `null` for optional scalar values (narrowed automatically by `if (p != null)`, `if (p == null) { return ...; }`, `&&`/`||`, or unwrapped with `??`), `Result<T, E>` with `ok(v)` / `err(e)`, postfix `?`, exhaustive `switch`, and zero-cost `try { ... } catch (e) { ... }` for recoverable errors, `assert(cond [, msg])` for tests/invariants, and `panic("msg")` for unrecoverable errors (exits 101).
12. Use UTF-8 string operations (`s.len()`, `s == t`, `s + t`, `s[i]`, `s.slice(a, b)`, `s.split(delim): Vec<str>`, `s.trim()`, `s.replace(from, to)`, `s.toUpper()`, `s.toLower()`, `s.startsWith()`, `s.endsWith()`, `s.contains()`, `s.indexOf(): i64?`), `StringBuilder`, `.toString()` / `toString(x)`, `T.parse(s): Result<T, str>`, `mut` parameters, and built-in `"fs"` (`readFile`/`writeFile`/`readBytes`/`writeBytes`/`writeExec`/`exists`/`remove`/`readLine`/`mkdir`/`rmdir`/`isDir`/`isFile`/`fileSize`/`rename`/`listDir`), `"os"` (`argc`/`arg`/`argStr`/`env`/`nowMs`/`exit`/`pid`/`sleepMs`/`cwd`/`chdir`/`exec`/`execOutput`), `"net"` (incl. Windows WinSock2), & `"uefi"` modules. Not available in v0.8.0: `char`, user-defined generics, closures, remote package registry.
13. Write unit tests with `@test function myCheck() { assert(...); }` (or `test_*` functions) and run `luma test` (each test runs in an isolated process). Format source code with `luma fmt`.
14. `&&` and `||` short-circuit, so `b != 0 && a / b > 1` and `p != null && p > 0` are safe.
15. Split large programs into files. Mark shared functions `export function` and import them with `import { f, g as h } from "./lib/file.lm";` (paths are relative to the importing file). Declare C/Rust library dependencies in `luma.toml` under `[dependencies.native]`. See [parts/modules.md](parts/modules.md).

For square roots and floating-point magnitudes, import `sqrt` and `abs` from `"math"`. Use `sqrt(n as f64)` for an integer. Check that your target is x86_64, ARM64 or RISC-V 64.

## 3. Debugging Compiler Diagnostics
Luma's compiler errors are structured for fast automated repair:
- Read the `error[EXXXX]` code and `--> file:line:col`.
- Read `caused by:` for the exact rule violated.
- Read `defined at:` / `used by:` to locate the symbol declaration and enclosing function.
- Apply the fix suggested under `help / what you can do:`.
- Re-run `luma check <file.lm>` before building.
- Runtime errors print `error: <what> at file:line:col` and exit with 101; jump to that location.
- A crash inside `unsafe` code prints `error: program terminated by signal N (...)` and exits with `128 + N`.
