# Luma Syntax Reference (`docs/ai/parts/syntax.md`)

Status: v0.1.0. Everything on this page compiles today unless marked **Not supported**.

## Comments
```ts
// line comment
/* block comment */      // block comments do not nest
```

## Types
| Type | Notes |
| :--- | :--- |
| `i64` | the only real integer type; wraps on overflow |
| `i8 i16 i32 u8 u16 u32 u64` | accepted names, currently behave exactly like `i64` |
| `bool` | `true` / `false`; `println` prints `1` / `0` |
| `str` | string literals only (escapes `\n \r \t \0 \" \\`); can only be passed to `print`/`println` |
| `ptr` | alias of a 64-bit address, used with `unsafe` |
| `void` | no return value |

**Not supported:** floats, `char`, arrays, slices, structs, enums, tuples, string comparison or concatenation (`"a" == "a"` is error `E0401`).

## Variables
```ts
let a = 10;              // immutable (default)
let b: i64 = 20;         // explicit type annotation
let mut c = 0;           // mutable
const LIMIT = 100;       // immutable constant
let msg = "Hello Luma";  // str
let ok = true;           // bool
unsafe let addr = 0xB8000; // only readable inside unsafe { }
```

## Operators
| Kind | Operators |
| :--- | :--- |
| Arithmetic | `+ - * / %` (integer; `/` and `%` truncate toward zero; divide by zero crashes with SIGFPE) |
| Comparison | `== != < <= > >=` (result is `bool`) |
| Logical | `&& \|\|` (short-circuit), `!` |
| Unary | `-x`, `!x` |
| Assignment | `= += -= *= /=`, `x++`, `x--` (statements only, not expressions) |

**Not supported:** `%=`, bitwise `& | ^ << >> ~`, ternary `?:`.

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
- At most **6 parameters** (error `E0304` otherwise).
- `unsafe fn` may only be called inside `unsafe { }`.
- `export fn` is parsed but has no effect yet.
- **Not supported:** `extern`, default parameters, closures, generics, modules/imports.

## Top-Level Scripts
Top-level statements without `fn main()` are wrapped in an implicit `main()`:
```ts
let x = 21 * 2;
println(x);
```

## Control Flow
```ts
if (x > 0) { ... } else if (x == 0) { ... } else { ... }

while (n > 1) { ... }

for (let i of 0..10) { ... }    // 0..9, `i` is immutable
for (let i of 1..=5) { ... }    // 1..5 inclusive

for (let mut i = 0; i < 10; i += 2) {
    if (i == 8) { break; }
    if (i == 2) { continue; }   // continue runs the step `i += 2`
}
```
**Not supported:** `match`/`switch`, `do-while`, labeled `break`.

## Directives
- `@luma("0.1.0")` — minimum compiler version (`E0502` if the compiler is older).
- `@single_core` — disable automatic parallelization for this file.
- `@target("x86_64")` — Linux x86_64 ELF64 (default).
- `@target("mbr")` — 512-byte 16-bit real-mode boot sector (only `print`/`println` of string literals are compiled).

## Builtins
- `print(expr)`, `println(expr)` — write a `str` or integer to stdout.
- `mem_read(addr)` — **unsafe**: read 64 bits at `addr`.
- `mem_write(addr, val)` — **unsafe**: write 64 bits to `addr`.

## Error Handling
- Compile-time errors only (see `errors.md`).
- **Not supported:** `Result`/`Option`, `try`/`catch`, panics, overflow checks. A runtime crash is reported as `error: program terminated by signal N` with exit code `128 + N`.
