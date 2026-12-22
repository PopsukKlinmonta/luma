# Luma Syntax Part (`docs/ai/parts/syntax.md`)

## Variables
```ts
let a = 10;              // immutable i64 (safe by default)
let b: i64 = 20;         // explicit type annotation
let mut c = 0;           // mutable i64
const LIMIT = 100;       // immutable constant
let msg = "Hello Luma";  // string literal (str)
let ok = true;           // boolean (bool)
```

## Functions
```ts
fn fib(n: i64): i64 {
    if (n <= 1) {
        return n;
    }
    return fib(n - 1) + fib(n - 2);
}

fn main() {
    println(fib(10));
}
```

## Top-Level Script Support
In single-file scripts (`luma file.lm`), top-level statements without `fn main()` are automatically wrapped in an implicit `main()` entry point:
```ts
let x = 21 * 2;
println(x);
```

## Loops (`for`, `while`, `break`, `continue`)
```ts
// 1. Safe range loop (immutable counter `i` by default)
for (let i of 0..10) {        // 0..9 (exclusive)
    if (i == 5) { continue; }
    println(i);
}

for (let i of 1..=5) {        // 1..5 (inclusive)
    println(i);
}

// 2. Classic TypeScript `for` loop with `+=` / `++` / `--`
for (let mut i = 0; i < 10; i += 2) {
    if (i == 8) { break; }
    println(i);
}
```

## Directives
- `@luma("0.1.0")` — Enforce minimum Luma compiler version (`E0502` if compiler is older).
- `@single_core` — Disable default multi-core mode for this module.
- `@target("x86_64")` — Target Linux x86_64 ELF64 (default).
- `@target("mbr")` — Target 512-byte 16-bit x86 real-mode Master Boot Record.

## Builtins
- `print(expr)` — Writes `str` or `i64` to stdout (or BIOS teletype on `mbr`).
- `println(expr)` — Writes `str` or `i64` followed by newline (`\n` on Linux, `\r\n` on `mbr`).
- `mem_read(addr)` — **Unsafe**: reads 64-bit value at raw address `addr`.
- `mem_write(addr, val)` — **Unsafe**: writes 64-bit `val` to raw address `addr`.
