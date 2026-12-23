# Luma Syntax Reference (`docs/ai/parts/syntax.md`)

Status: v0.2.3. Everything on this page compiles today unless marked **Not supported**.

## Naming
`camelCase` for functions and variables, `PascalCase` for types (when structs/enums arrive).

## Comments
```ts
// line comment
/* block comment */      // block comments do not nest
```

## Types
| Type | Range / notes |
| :--- | :--- |
| `i8` `i16` `i32` `i64` | signed integers; `isize` = `i64` |
| `u8` `u16` `u32` `u64` | unsigned integers; `usize` = `u64` |
| `bool` | `true` / `false` (prints as `true` / `false`) |
| `str` | string literals only (escapes `\n \r \t \0 \" \\`); can be printed and stored in arrays |
| `T[N]` | fixed-size array of `N` elements (1..65535), stored inline |
| `readonly T[]`, `T[]` | slices (pointer + length); function parameters only (`readonly T[]` is read-only, `T[]` is mutable) |
| `void` | no return value |

- Integer literals: decimal `1_000_000` or hex `0xFF_FF`. **Not supported:** binary `0b...` and octal `0o...` (`E0002`).
- `const x = 1;` / `let x = 1;` infers `i64`. Integer literals adapt to the expected type and are range checked: `const a: u8 = 300;` is `E0402`.
- Smaller types widen implicitly only when no value can be lost (`u8` → `i16`, `i32` → `i64`). Signed → unsigned and narrowing need `as`.
- Limits: `i8.MIN`, `i32.MAX`, `u64.MAX`, ...
- **Not supported:** floats, `char`, structs, enums, tuples, `null`, string comparison or concatenation.

## Variables
```ts
const a = 10;                // immutable i64 (safe)
const b: u8 = 200;           // explicit type (immutable)
let c = 0;                   // mutable i64 (safe)
unsafe const addr = 0xB8000; // immutable, only usable inside unsafe { }
unsafe let ptr = 0xB8000;    // mutable, only usable inside unsafe { }
```

## Operators (precedence low → high, same as Rust)
| Level | Operators |
| :--- | :--- |
| logical | `\|\|`, then `&&` (short-circuit) |
| comparison | `== !=`, then `< <= > >=` (unsigned compare for unsigned types) |
| bitwise | `\|`, then `^`, then `&` |
| shift | `<< >>` (`>>` is arithmetic for signed, logical for unsigned) |
| additive | `+ -`, wrapping `+% -%`, saturating `+\| -\|` |
| multiplicative | `* / %`, wrapping `*%`, saturating `*\|` |
| cast | `x as u8` (truncates / sign-converts explicitly) |
| unary | `-x`, `!x`, `~x` |

- Assignment: `= += -= *= /= %= &= \|= ^= <<= >>=`, `x++`, `x--` (statements, not expressions).
- Integer overflow, division by zero and shifting by `>= bit width` stop the program (see Errors).
- Both operands of a binary operator must have the same type after literal adaptation and lossless widening; otherwise `E0401` with a hint to use `as`.

## Arrays and slices
```ts
const xs = [5, 3, 8];             // i64[3]
let buf: u8[4] = [0; 4];          // mutable fixed array with repeated value
buf[0] = 255;
buf[1] += 1;
println(xs.len());                // 3
for (const v of xs) { println(v); }

function sum(xs: readonly i64[]): i64 { ... } // read-only slice parameter
function sort(xs: i64[]) { ... }              // mutable slice parameter; caller passes a `let` array
```
- Every index is bounds checked; a constant out-of-range index is a compile error (`E0403`).
- Assigning one array variable to another copies the elements.
- **Not supported:** returning arrays, slice variables (`const s = xs[1..3]`), nested arrays, dynamic arrays.

## Functions
```ts
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
```
- `function` is the primary keyword (`fn` is also accepted as a transition alias).
- At most 6 argument registers for Luma functions (a slice uses two, `E0304` otherwise); `extern "C"` declarations support up to 16 scalar System V arguments.
- `unsafe function` and `extern "C" function` may only be called inside `unsafe { }`.
- Functions are private to their file; `export function` lets other files `import` them (see [modules.md](modules.md)), and `export "C" function` / `export function` emits `STB_GLOBAL` symbols when building `.o` with `--obj` or `--target linux-kernel`.
- **Not supported:** default parameters, closures, generics.

## Top-Level Scripts
Top-level statements without `function main()` are wrapped in an implicit `main()`.

## Control Flow
```ts
if (x > 0) { ... } else if (x == 0) { ... } else { ... }
while (n > 1) { ... }
for (const i of 0..10) { ... }     // 0..9, `i` is immutable (`let i` for mutable)
for (const i of 1..=5) { ... }     // inclusive
for (const v of xs) { ... }        // array or slice elements
for (let i = 0; i < 10; i += 2) { ... }
```
`break` and `continue` work in all loops. **Not supported:** `switch`, `do-while`, labeled `break`.

## Directives
- `@luma("0.2.0")`: minimum compiler version (`E0502` if older).
- `@singleCore`: disable automatic parallelization (`@single_core` still accepted).
- `@target("x86_64")` (default) / `@target("linux-arm64")` / `@target("macos-arm64")` / `@target("macos-x86_64")` / `@target("obj")` / `@target("linux-kernel")` (freestanding `.o`) / `@target("uefi")` (x86_64 PE32+ `.efi`) / `@target("mbr")` (print-only 512-byte boot sector).

## Builtins
- `print(x)`, `println(x)`: integers, `bool`, `str`.
- `strEq(a, b)`: compares two `str` values by content (`bool`).
- Built-in `"net"` module (`import * as net from "net"` or named `import { ... } from "net"`): `tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`.
- `memRead(addr)`, `memWrite(addr, val)`: **unsafe** 64-bit raw memory access.
- `memRead8/16/32(addr)`, `memWrite8/16/32(addr, val)`: **unsafe** 8/16/32-bit raw memory access (`memRead8/16/32` return `u8`/`u16`/`u32`).

## Error Handling
- Compile-time errors: see `errors.md`.
- Runtime errors (overflow, division by zero, bad shift, out-of-bounds index) print `error: <what> at file:line:col` to stderr and exit with code 101.
- **Not supported yet:** `Result`, `?`, `try/catch`, `T?` (planned for v0.3).
