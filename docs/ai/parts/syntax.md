# Luma Syntax Reference (`docs/ai/parts/syntax.md`)

Status: v0.8.0. Everything on this page compiles today unless marked **Not supported**.

## Naming
`camelCase` for functions and variables, `PascalCase` for types (`struct` and `enum`).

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
| `f32` `f64` | IEEE-754 floating-point (x86_64 SSE2, ARM64 FP, RV64FD); float literals default to `f64` and adapt to `f32` |
| `bool` | `true` / `false` (prints as `true` / `false`) |
| `str` | immutable UTF-8 NUL-terminated string; supports `.len()`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>`, `.trim()`, `.replace(from, to)`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`, `.toString()` |
| `Vec<T>` | owned heap-backed growable array (`Vec<T>.new()`, `.push()`, `.pop(): T?`, `.len()`, `.cap()`, `.isEmpty()`, `.clear()`, bounds-checked `v[i]`/`v[i] = x`, `for (const x of v)`, slice coercion to `readonly T[]`/`T[]`, deterministic zero-GC auto-drop at scope exit) |
| `Map<K, V>` | owned zero-GC hash map (`Map<K, V>.new()` or inferred `Map.new()`, `.set(k, v)`, `.get(k): V?`, `.has(k)`, `.remove(k)`, `.len()`, `.isEmpty()`, `.clear()`, `mut m: Map<K, V>` params, deterministic auto-drop) |
| `Set<T>` | owned zero-GC hash set (`Set<T>.new()` or inferred `Set.new()`, `.add(v): bool`, `.has(v)`, `.remove(v)`, `.len()`, `.isEmpty()`, `.clear()`, `mut s: Set<T>` params, deterministic auto-drop) |
| `StringBuilder` | owned mutable UTF-8 string builder (`StringBuilder.new()`, `.append(s)`, `.appendByte(b)`, `.appendInt(n)`, `.len()`, `.isEmpty()`, `.clear()`, `.toString()`, deterministic auto-drop) |
| `struct` | value-typed record with C-ABI alignment (or `@packed`), `StructName.SIZE`, nested structs & enums, mutable `mut p: StructName` parameters |
| `enum` | unit enum (64-bit tag, supports `==`/`!=`) or data-carrying tagged union (up to 4 scalar fields per variant) |
| `T?` | optional scalar (`i8`..`f64`, `bool`, `str`, `ptr`); holds either a value of type `T` or `null` (16 bytes `[hasVal, val]`) |
| `Result<T, E>` | built-in tagged union of `ok(T)` or `err(E)` (supports scalar, optional, `struct`, and `enum` payloads) |
| `T[N]` | fixed-size array of `N` elements (1..65535) of scalars/floats, stored inline |
| `readonly T[]`, `T[]` | slices (pointer + length); function parameters only (`readonly T[]` is read-only, `T[]` is mutable) |
| `void` | no return value |

- Integer literals: decimal `1_000_000` or hex `0xFF_FF`. Float literals: `3.14`, `1_000.5`, `2.5e-4`. **Not supported:** binary `0b...` and octal `0o...` (`E0002`).
- `const x = 1;` infers `i64`; `const f = 1.5;` infers `f64`. Numeric literals adapt to the expected type and integer literals are range checked (`E0402`).
- Smaller integer types widen implicitly only when no value can be lost (`u8` → `i16`, `i32` → `i64`). Int ↔ float, `f32` ↔ `f64`, signed → unsigned, and narrowing need explicit `as`.
- Limits, sizes & parsing: `i8.MIN`, `i32.MAX`, `u64.MAX`, `f32.MAX`, `f64.MIN`, `StructName.SIZE`, `i64.parse(s): Result<i64, str>` (works on all integer types `i8`..`u64`), `x.toString()` / `toString(x)`.
- **Not supported:** `char`, tuples.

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
| coalescing | `??` (short-circuit nullish coalescing; unwraps `T?` to `T` or chains `T? ?? T?`) |
| logical | `\|\|`, then `&&` (short-circuit; narrows `T?` on the right-hand side) |
| comparison | `== !=` (also `T? == null` / `T? != null`), then `< <= > >=` (unsigned compare for unsigned types) |
| bitwise | `\|`, then `^`, then `&` |
| shift | `<< >>` (`>>` is arithmetic for signed, logical for unsigned) |
| additive | `+ -`, wrapping `+% -%`, saturating `+\| -\|` |
| multiplicative | `* / %`, wrapping `*%`, saturating `*\|` |
| cast | `x as u8` (truncates / sign-converts explicitly) |
| unary | `-x`, `!x`, `~x` |
| postfix | `.field`, `?` (`Result<T, E>` unwrap / propagate) |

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
- **Not supported:** returning fixed arrays, slice variables (`const s = xs[1..3]`), nested fixed arrays. For growable dynamic lists that can be returned from functions, use `Vec<T>` (`let v = Vec<i64>.new();`).

## Structs and Enums
```ts
struct Point { x: f64, y: f64 }

@packed
struct Header { ver: u8, flags: u8, len: u16, seq: u32 }

enum Shape {
    Point,
    Circle(f64),
    Rect(f64, f64),
}

function area(s: Shape): f64 {
    switch (s) {
        case Shape.Point: return 0.0;
        case Shape.Circle(r): return 3.14159 * r * r;
        case Shape.Rect(w, h): return w * h;
    }
    return 0.0;
}
```
- Struct literals require every declared field (in any order): `const p = Point { y: 4.0, x: 3.0 };`.
- Field mutation (`p.x += 1.0;`, `box.origin.x = 2.0;`) requires the root struct variable to be declared with `let` or a `mut` struct parameter (`function movePt(mut p: Point, dx: f64)` — caller must pass a `let` struct or mutable field, enforced with `E0201`).
- Structs and tagged-union enums use value semantics (copied on assignment, passed by read-only reference unless `mut`, returned via hidden `sret` pointer; max 5 user params on `sret` functions).
- `switch` arms never fall through (an optional trailing `break;` is accepted). Enum and `Result` switches require all variants to be covered unless a `default:` arm is present (`E0404`); both qualified (`Shape.Circle(r)`) and shorthand (`Circle(r)`) patterns and `_` wildcards work.

## Optionals (`T?`), `Result<T, E>`, `?`, `try`/`catch`, and `panic`
```ts
function find(xs: readonly i64[], target: i64): i64? {
    for (const i of 0..xs.len()) {
        if (xs[i] == target) { return i; }
    }
    return null;
}

function describe(port: u16?): u16 {
    if (port == null) { return 80; }
    return port + 1;                   // narrowed to u16 after guard
}

enum ParseError { Empty, BadDigit(i64) }

function parseNum(n: i64): Result<i64, ParseError> {
    if (n == 0) { return err(ParseError.Empty); }
    if (n < 0) { return err(ParseError.BadDigit(0 - n)); }
    return ok(n * 10);
}

function loadTwo(a: i64, b: i64): Result<i64, ParseError> {
    const x = parseNum(a)?;            // propagates err to caller
    const y = parseNum(b)?;
    return ok(x + y);
}

function demo() {
    const p: u16? = null;
    println(p ?? 8080);                // 8080 (short-circuit fallback)
    try {
        const v = loadTwo(3, -5)?;
        println(v);
    } catch (e) {                      // zero-cost jump from `?`; `_` ignores error
        switch (e) {
            case ParseError.Empty: println("empty");
            case ParseError.BadDigit(d): println(d);
        }
    }
}
```
- **No implicit `null`**: only `T?` may hold `null` (and `const x = null;` requires a type annotation like `const x: i64? = null;`).
- **Control-flow narrowing**: `if (p != null)`, `if (p == null) { ... } else { ... }`, early-exit guards (`if (p == null) { return / break / continue / panic(...); }`), `while (p != null)`, and compound `&&` / `||` conditions (`a != null && b != null`, `a == null || b == null`) automatically narrow optional variables to `T`. Reassigning a mutable `let` optional un-narrows it until checked again.
- **`try { ... } catch (e) { ... }`** is pure zero-cost syntax over `Result<T, E>` + `?` (no hidden exceptions or stack unwinding; works on freestanding/kernel targets). All `?` inside one `try` block must share the same error type `E`, which becomes the type of `e`. Inside a `Result`-returning function without an enclosing `try`, `?` returns `err(e)` directly from the function.
- **`panic("msg")`**: prints `error: panic: <msg>` to stderr and exits with code 101 on hosted targets (writes to `ConOut` and aborts on UEFI; emits `ud2` on `linux-kernel`).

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
switch (val) { case 0: ... case 1: { ... } default: ... }
while (n > 1) { ... }
for (const i of 0..10) { ... }     // 0..9, `i` is immutable (`let i` for mutable)
for (const i of 1..=5) { ... }     // inclusive
for (const v of xs) { ... }        // array or slice elements
for (let i = 0; i < 10; i += 2) { ... }
```
`break` and `continue` work in all loops. **Not supported:** `do-while`, labeled `break`.

## Directives
- `@luma("0.8.0")`: minimum compiler version (`E0502` if older).
- `@packed`: pack struct fields with 1-byte alignment (placed immediately before `struct`).
- `@test`: mark a zero-argument function as a unit test discovered and executed by `luma test`.
- `@singleCore`: disable automatic parallelization (`@single_core` still accepted).
- `@target("x86_64")` (default) / `@target("linux-arm64")` / `@target("linux-arm32")` (`arm32`/`armv7`) / `@target("linux-x86")` (`x86`/`i386`) / `@target("riscv64")` / `@target("riscv32")` / `@target("arm-cortex-m")` (`pico`) / `@target("macos-arm64")` / `@target("macos-x86_64")` / `@target("windows-x86_64")` / `@target("windows-x86")` (`win32`) / `@target("obj")` / `@target("linux-kernel")` / `@target("uefi")` / `@target("mbr")`.

## Builtins
- After `import * as math from "math";`, `math.sqrt(9.0)` returns `3.0` and `math.abs(-2.5)` returns `2.5`. Both preserve the precision of a single `f32` or `f64` argument.
- `print(x)` (no trailing newline), `println(x)` (with `\n`): integers, `f32`/`f64`, `bool`, `str`. String escapes supported: `\n`, `\r`, `\t`, `\0`, `\"`, `\\`, `\'`, `\b`, `\f`, `\v`, `\e`, and `\xNN` (2-digit hex byte).
- `toString(x)` / `x.toString()`: converts integers, `f32`/`f64`, `bool`, `StringBuilder`, or `str` to `str`.
- `T.parse(s)` (`i8`..`u64`): parses decimal integer string to `Result<T, str>` (checks sign, digits, and type bounds).
- `strEq(a, b)` (or `a == b` / `a != b`): compares two `str` values by content (`bool`).
- `ok(v)`, `err(e)`: construct `Result<T, E>` values (typed from context: `return`, typed `const`/`let`, or assignment).
- `assert(cond: bool [, msg: str])`: panics (exit 101) if `cond` is false; used inside `@test` functions and runtime checks.
- `panic(msg: str)`: prints `error: panic: <msg>` to stderr and exits 101 (`ud2` on `linux-kernel`).
- Built-in `"fs"` module (`import * as fs from "fs"`): `readFile(path): Result<str, i64>`, `writeFile(path, data): Result<i64, i64>`, `exists(path): bool`, `remove(path): Result<i64, i64>`, `readLine(): str?`, `mkdir(path): Result<i64, i64>`, `rmdir(path): Result<i64, i64>`, `isDir(path): bool`, `isFile(path): bool`, `fileSize(path): Result<i64, i64>`, `rename(from, to): Result<i64, i64>`, `listDir(path): Vec<str>` (zero libc; Linux x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64).
- Built-in `"os"` module (`import * as os from "os"`): `argc(): i64`, `arg(i: i64): str?`, `env(name: str): str?`, `nowMs(): i64`, `exit(code: i64): void`, `pid(): i64`, `sleepMs(ms: i64): void`, `cwd(): str`, `chdir(path: str): Result<i64, i64>`, `exec(cmd: str): i64`, `execOutput(cmd: str): Result<str, i64>`.
- Built-in `"net"` module (`import * as net from "net"` or named `import { ... } from "net"`): `tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `close`, `udpBind`, `udpSendTo`, `udpRecv`.
- `memRead(addr)`, `memWrite(addr, val)`: **unsafe** 64-bit raw memory access.
- `memRead8/16/32(addr)`, `memWrite8/16/32(addr, val)`: **unsafe** 8/16/32-bit raw memory access (`memRead8/16/32` return `u8`/`u16`/`u32`).
- `inb(port: u16): u8`, `outb(port: u16, val: u8): void`: **unsafe** x86 hardware port I/O (`in al, dx` / `out dx, al`; rejected on non-x86 targets with `E0501`).
- `asm(insns: str): void`: **unsafe** native inline assembly (`;` or newline-separated mnemonics and `.byte 0xNN` across x86_64/`linux-kernel`, ARM64, RISC-V 64/32, and ARM Cortex-M).
- `addrOf(lvalue): ptr`, `fnPtr(funcName): ptr`: **unsafe** raw memory/function pointer intrinsics for C/Rust/GUI FFI.

## Error Handling
- Recoverable errors: `T?` + `null` + narrowing + `??`, and `Result<T, E>` + `ok`/`err` + exhaustive `switch` + `?` + zero-cost `try { ... } catch (e) { ... }`.
- Unrecoverable invariants: `panic("msg")` (exits 101 with `error: panic: <msg>`).
- Compile-time errors: see `errors.md`.
- Runtime safety traps (overflow, division by zero, bad shift, out-of-bounds index) print `error: <what> at file:line:col` to stderr and exit with code 101.
