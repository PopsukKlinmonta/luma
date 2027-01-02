# Luma Syntax Reference (`docs/ai/parts/syntax.md`)

Examples on this page target Luma 0.12.0. Unsupported features are marked **Not supported**.

## Naming
`camelCase` for functions and variables, `PascalCase` for types (`struct` and `enum`).

`match`, `async` and `await` are contextual keywords. You can use them as names
in expressions such as `match - 2` and `await[0]`. If a function named `await`
is in scope, `await(task)` calls it. Use `await task` to await the result.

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
| `str` | immutable UTF-8 NUL-terminated string; supports `.len()`, `==`/`!=`, `+`, bounds-checked `s[i]: u8`, `.slice(a, b)`, `.split(delim): Vec<str>` (an empty delimiter `""` splits into single UTF-8 codepoint strings), `.trim()`, `.replace(from, to)`, `.toUpper()`, `.toLower()`, `.startsWith()`, `.endsWith()`, `.contains()`, `.indexOf(): i64?`, `.toString()` |
| `Vec<T>` | owned heap-backed growable array (`Vec<T>.new()`, `.push()`, `.pop(): T?`, `.len()`, `.cap()`, `.isEmpty()`, `.clear()`, bounds-checked `v[i]`/`v[i] = x`, `for (const x of v)`, slice coercion to `readonly T[]`/`T[]`, automatic cleanup at scope exit) |
| `Map<K, V>` | owned hash map (`Map<K, V>.new()` or inferred `Map.new()`, `.set(k, v)`, `.get(k): V?`, `.has(k)`, `.remove(k)`, `.len()`, `.isEmpty()`, `.clear()`, `mut m: Map<K, V>` params, deterministic auto-drop) |
| `Set<T>` | owned hash set (`Set<T>.new()` or inferred `Set.new()`, `.add(v): bool`, `.has(v)`, `.remove(v)`, `.len()`, `.isEmpty()`, `.clear()`, `mut s: Set<T>` params, deterministic auto-drop) |
| `StringBuilder` | owned mutable UTF-8 string builder (`StringBuilder.new()`, `.append(s)`, `.appendByte(b)`, `.appendInt(n)`, `.len()`, `.isEmpty()`, `.clear()`, `.toString()`, deterministic auto-drop) |
| `struct` | value-typed record with C-ABI alignment (or `@packed`), `StructName.SIZE`, nested structs & enums, mutable `mut p: StructName` parameters |
| `enum` | unit enum (64-bit tag, supports `==`/`!=`) or data-carrying tagged union (up to 4 scalar fields per variant) |
| `T?` | optional scalar (`i8`..`f64`, `bool`, `str`, `ptr`); holds either a value of type `T` or `null` (16 bytes `[hasVal, val]`) |
| `Result<T, E>` | built-in tagged union of `ok(T)` or `err(E)` (supports scalar, optional, `struct`, and `enum` payloads) |
| `T[N]` | fixed-size array of `N` elements (1..65535) of scalars/floats, stored inline |
| `readonly T[]`, `T[]` | slices (pointer + length); function parameters only (`readonly T[]` is read-only, `T[]` is mutable) |
| `void` | no return value |

- Integer literals can be decimal (`1_000_000`) or hexadecimal (`0xFF_FF`). A leading zero alone keeps a number decimal.
- In 0.12.0 both compilers also accept binary (`const mask: u8 = 0b1010_0001;`) and octal (`0o755`). You can capitalize the prefix (`0B`, `0O`) and put a single underscore between digits. Each prefix must be followed by at least one digit. Invalid digits, misplaced separators in binary or octal, and values above `u64.MAX` produce `E0001`.
- Examples of float literals include `3.14`, `1_000.5` and `2.5e-4`.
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
| pipeline | `\|>` (left-associative, so `x ?? y \|> f` calls `f(x ?? y)`) |
| coalescing | `??` (short-circuit nullish coalescing; unwraps `T?` to `T` or chains `T? ?? T?`) |
| logical | `\|\|`, then `&&` (short-circuit; narrows `T?` on the right-hand side) |
| comparison | `== !=` (also `T? == null` / `T? != null`), then `< <= > >=` (unsigned compare for unsigned types) |
| bitwise | `\|`, then `^`, then `&` |
| shift | `<< >>` (`>>` is arithmetic for signed, logical for unsigned) |
| additive | `+ -`, wrapping `+% -%`, saturating `+\| -\|` |
| multiplicative | `* / %`, wrapping `*%`, saturating `*\|` |
| cast | `x as u8` (truncates / sign-converts integers; float-to-int saturates) |
| unary | `-x`, `!x`, `~x` |
| postfix | `.field`, `?` (`Result<T, E>` unwrap / propagate) |

- Assignment: `= += -= *= /= %= &= \|= ^= <<= >>=`, `x++`, `x--` (statements, not expressions).
- Integer overflow, division by zero and shifting by `>= bit width` stop the program (see Errors).
- Float-to-integer casts (`f32`/`f64` `as` integer) truncate toward zero and saturate consistently across targets: `NaN` converts to `0`, and out-of-range values (including `+Inf` / `-Inf`) clamp to the target integer type's `MIN` or `MAX`.
- Both operands of a binary operator must have the same type after literal adaptation and lossless widening; otherwise `E0401` with a hint to use `as`.

## Arrays and slices
```ts
const xs = [5, 3, 8];             // i64[3]
let buf: u8[4] = [0; 4];          // mutable fixed array with repeated value
buf[0] = 255;
buf[1] += 1;
println(xs.len());                // 3
for (const v of xs) { println(v); }

function pair(n: i64): i64[2] { return [n, n + 1]; }
let result = pair(41);
println(result[1]);               // 42

function sum(xs: readonly i64[]): i64 { ... } // read-only slice parameter
function sort(xs: i64[]) { ... }              // mutable slice parameter; caller passes a `let` array
```
- A constant out-of-range index is a compile error (`E0403`). Dynamic accesses retain a runtime check unless the compiler proves the index is in range. On x86-64, fixed `i64` arrays can use an index register directly for reads, writes and counter updates.
- The full compiler supports fixed-array returns on hosted x86-64 and ARM64 targets. In a named synchronous Luma function, declare a concrete type such as `i64[2]` and return a matching local array, array literal or function result on every path. Assignment and return copy the elements into independent storage. Bind a call result before indexing it or passing it as a slice.
- Array returns are unavailable for `main`, `@test` functions, C ABI functions, closures and indirect calls. Array parameters still use slices, and a function cannot return a borrowed slice.
- **Not supported:** slice variables (`const s = xs[1..3]`), nested fixed arrays. For growable dynamic lists that can be returned from functions, use `Vec<T>` (`let v = Vec<i64>.new();`).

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
- `switch` arms never fall through. A `break;` anywhere inside a `switch` arm (outside a nested loop) exits the `switch` statement rather than an enclosing loop, while `continue;` continues the enclosing loop. Enum and `Result` switches require all variants to be covered unless a `default:` arm is present (`E0404`); both qualified (`Shape.Circle(r)`) and shorthand (`Circle(r)`) patterns and `_` wildcards work.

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
- **Control-flow narrowing**: `if (p != null)`, `if (p == null) { ... } else { ... }`, early-exit guards (`if (p == null) { return / break / continue / panic(...); }`), `while (p != null)`, and compound `&&` / `||` conditions (`a != null && b != null`, `a == null || b == null`) automatically narrow optional variables to `T`. For a `str?` parameter, `if (s != null) { println(s.len()); }` prints its byte length. Reassigning a mutable `let` optional un-narrows it until checked again.
- **`try { ... } catch (e) { ... }`** is pure syntax for `Result<T, E>` + `?` (no hidden exceptions or stack unwinding; works on freestanding/kernel targets). All `?` inside one `try` block must share the same error type `E`, which becomes the type of `e`. Inside a `Result`-returning function without an enclosing `try`, `?` returns `err(e)` directly from the function.
- **`panic("msg")`**: prints `error: panic: <msg>` to stderr and exits with code 101 on hosted targets (writes to `ConOut` and aborts on UEFI; emits `ud2` on `linux-kernel`).

## Functions

A bare `return;` is valid in a `void` function. In a block lambda, all
returns must agree on whether the lambda produces a value.

```ts
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}

function score(base: i64, factor: i64 = 2, extra: i64 = 3): i64 {
    return base * factor + extra;
}
println(score(10));        // 23
println(score(10, 4));     // 43
println(score(10, 4, 9));  // 49
```
- `function` is the primary keyword (`fn` is also accepted as a transition alias).
- Function call arguments are evaluated from left to right on all targets.
- The full compiler uses registers and stack slots for Luma arguments on Linux x86-64, ARM64 and RISC-V 64. A slice uses two words for its address and length. The `extern "C"` declaration limit is 16 scalar System V arguments.
- `unsafe function` and `extern "C" function` may only be called inside `unsafe { }`.
- Functions are private to their file. Use `export function` for [Luma imports](modules.md) and `export "C" function` for a [native symbol](ffi.md#linux-x86_64). Plain exports in the entry file also remain global in direct `--obj` and `--target linux-kernel` output.
- In the full compiler, direct calls to Luma functions and methods can omit trailing arguments with defaults. This also works across Luma imports. Put all required parameters first. A call through a function value still needs every argument.
- Defaults must be literals of the declared type. Use integers, floating-point numbers, strings, `true` or `false`. Numbers may have a leading minus. An optional parameter can default to `null` or a matching value. Passing `null` explicitly overrides a non-null default.
- Defaults are unavailable on `mut` parameters, generic functions and C ABI declarations. The compiler checks types and integer ranges even when the function is never called.
- **Supported in v0.12.0**
  - **Aggregate collections & optionals (x86_64 & ARM64):** `Vec<Struct>`, `Vec<Enum>`, `Vec<(T) => R>`, `Vec<T?>`, `Vec<Result<T, E>>` (with `v[i].field = ...`, `v.push()`, `v.pop(): T?`, `for (const p of v)`, and combinators `.map`/`.filter`/`.reduce`/`.find`); aggregate optionals `Struct?`, `Enum?`, `((T) => R)?` with narrowing, `??`, `.unwrapOr()`, `.map()`, and struct fields (`pos: Point?`). Nested owned heap containers (`Vec<Vec<T>>`) and direct self-recursive struct optionals (`struct Node { next: Node?; }`) are rejected at compile time.
  - **Functional programming & generic closures (x86_64 & ARM64):**
    - First-class function/closure types `(T1, T2) => R`, `() => R`, nested `(i64) => (i64) => i64`, optional `((i64) => i64)?`, and generic closure signatures `function applyTo<T, U>(v: T, f: (T) => U): U` / `function compose<A, B, C>(f: (A) => B, g: (B) => C): (A) => C`.
    - Arrow lambdas `(x) => x * 2` and block bodies `(x: i64): i64 => { ... }` with bidirectional parameter and return type inference, plus first-class named function values (`apply(5, double)`).
    - **Safe by-value capturing closures:** captured outer variables are snapshotted into an immutable heap environment (never dangling on return/currying; automatically reclaimed per iteration for non-escaping closures inside loops). Mutating a captured variable is rejected with `E0201`, and capturing owned containers (`Vec`/`Map`/`Set`/`StringBuilder`) or borrowed slices/arrays is rejected with `E0401` to prevent UAF/double-free.
    - **Pipe operator `|>`:** `x |> f |> g`, `x |> add(10)`, and `x |> (v) => v * 3` (left-associative).
    - **Chainable combinators:** `.map`, `.filter`, `.reduce`/`.fold`, `.forEach`, `.any`, `.all`, `.find` on `Vec<T>`, slices, and fixed arrays, plus `T?.map` and `T?.unwrapOr` on optionals.
  - **Template / format strings:** `` `hello ${name}, sum=${a + b}` `` (nested templates, expressions, `\${` / `` \` `` escapes, and custom struct `toString(self): str`).
  - **Struct methods & `impl` blocks:** inline `function m(self, ...)` / `function m(mut self, ...)` inside `struct Name { ... }`, standalone `impl Name { ... }`, and static associated methods `Name.make(...)`. Calling a `mut self` method on a `const` struct fails with `E0201`. Only plain (non-generic) structs can have methods or `impl` blocks; **Not supported:** methods on `enum`s, methods or `impl` blocks on generic structs, and generic methods (`function m<T>(...)`).
  - **Monomorphized generics:** generic functions `function maxOf<T>(a: T, b: T): T` (explicit `maxOf<i64>(a, b)` or inferred `maxOf(a, b)`) and generic structs `struct Pair<A, B> { first: A, second: B }` (including nested `Box<Pair<i64, str>>`).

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

### Deferred cleanup

In the full compiler on hosted x86_64 and ARM64 targets, `defer` schedules a
call or block when execution reaches it. Each block runs its cleanups in
reverse order when it ends, including on `return`, `break`, `continue` and
error propagation with `?`. A jump to `catch` only leaves the scopes inside
the matching `try`.

```ts
function example(): i64 {
    let n = 1;
    defer println(n);
    defer { n += 10; }
    n = 2;
    return n;                    // prints 12 and returns 2
}
```

Names must be in scope at the `defer` statement. The call and its arguments
are evaluated during cleanup, after the return value has been computed.
Normal move semantics apply, so a returned owned vector has already moved
out of its local slot. A cleanup body must fall through and cannot contain
`return`, `break`, `continue`, `?` or another `defer`. Panics, traps and process
termination skip cleanup.

## Directives
- `@luma("0.11.0")`: minimum compiler version (`E0502` if older).
- `@packed`: pack struct fields with 1-byte alignment (placed immediately before `struct`).
- `@test`: mark a zero-argument function as a unit test discovered and executed by `luma test`.
- `@singleCore`: disable automatic parallelization (`@single_core` still accepted).
- `@target("x86_64")` (default) / `@target("linux-arm64")` / `@target("linux-arm32")` (`arm32`/`armv7`) / `@target("linux-x86")` (`x86`/`i386`) / `@target("freebsd-x86_64")` (`freebsd`) / `@target("freebsd-arm64")` / `@target("riscv64")` / `@target("riscv32")` / `@target("arm-cortex-m")` (`pico`) / `@target("macos-arm64")` / `@target("macos-x86_64")` / `@target("windows-x86_64")` / `@target("windows-x86")` (`win32`) / `@target("obj")` / `@target("linux-kernel")` / `@target("uefi")` / `@target("mbr")`.

## Builtins
- After `import * as math from "math";`, `"math"` provides pure-Assembly `sqrt`/`abs`/`floor`/`ceil`/`round`/`trunc`/`min`/`max`/`isNaN`/`isInf`/`fmod`/`sin`/`cos`/`tan`/`asin`/`acos`/`atan`/`atan2`/`exp`/`ln`/`log2`/`log10`/`pow`/`pi`/`e` (zero external APIs on x86_64 & ARM64). Precision-preserving functions keep the argument's `f32` or `f64` type.
- `print(x)` (no trailing newline), `println(x)` (with `\n`): integers, `f32`/`f64`, `bool`, `str`. Both positive and negative floating-point zero (`0.0` and `-0.0`) print as `0`. String escapes supported: `\n`, `\r`, `\t`, `\0`, `\"`, `\\`, `\'`, `\b`, `\f`, `\v`, `\e`, and `\xNN` (2-digit hex byte).
- `toString(x)` / `x.toString()`: converts integers, `f32`/`f64`, `bool`, `StringBuilder`, or `str` to `str` (both `0.0` and `-0.0` format as `"0"`, including in template strings).
- `T.parse(s)` (`i8`..`u64`): parses decimal integer string to `Result<T, str>` (checks sign, digits, and type bounds).
- `strEq(a, b)` (or `a == b` / `a != b`): compares two `str` values by content (`bool`).
- `ok(v)`, `err(e)`: construct `Result<T, E>` values (typed from context: `return`, typed `const`/`let`, or assignment).
- `assert(cond: bool [, msg: str])`: panics (exit 101) if `cond` is false; used inside `@test` functions and runtime checks.
- `panic(msg: str)`: prints `error: panic: <msg>` to stderr and exits 101 (`ud2` on `linux-kernel`).
- Built-in `"fs"` module (`import * as fs from "fs"`): `readFile(path): Result<str, i64>`, `writeFile(path, data): Result<i64, i64>`, `exists(path): bool`, `remove(path): Result<i64, i64>`, `readLine(): str?`, `mkdir(path): Result<i64, i64>`, `rmdir(path): Result<i64, i64>`, `isDir(path): bool`, `isFile(path): bool`, `fileSize(path): Result<i64, i64>`, `rename(from, to): Result<i64, i64>`, `listDir(path): Vec<str>` (Linux x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64).
- Built-in `"os"` module (`import * as os from "os"`): `argc(): i64`, `arg(i: i64): str?`, `env(name: str): str?`, `nowMs(): i64`, `exit(code: i64): void`, `pid(): i64`, `sleepMs(ms: i64): void`, `cwd(): str`, `chdir(path: str): Result<i64, i64>`, `exec(cmd: str): i64`, `execOutput(cmd: str): Result<str, i64>`, `tempDir(): str` (checks `TMPDIR` then falls back to `/tmp` on POSIX, or `TMP` → `TEMP` → `USERPROFILE` → `C:\Windows\Temp` on Windows, with trailing separators stripped).
- Built-in `"net"` module (`import * as net from "net"` or named `import { ... } from "net"`): `tcpListen`, `tcpAccept`, `tcpConnect`, `send`, `recv`, `recvBytes`, `waitReadable`, `close`, `udpBind`, `udpSendTo`, `udpRecv`, plus nonblocking event loop APIs on Linux x86_64 and ARM64 `setNonBlocking(fd)`, `epollCreate()`, `epollAdd(ep, fd, events)`, `epollMod(ep, fd, events)`, `epollDel(ep, fd)`, `epollWait(ep, outFds: i64[], timeoutMs)`.
- Built-in `"sync"` module (`import * as sync from "sync"` or named `import { ... } from "sync"`, Linux, macOS, and Windows x86_64/ARM64): `spawn(workerFn, arg): i64` (compile-time checked `(i64) -> i64` OS thread), `join(handle): i64`, `atomicNew(init)` / `atomicLoad` / `atomicStore` / `atomicAdd` / `atomicCas` / `atomicFree`, `mutexNew()` / `mutexLock` / `mutexUnlock` / `mutexFree`, bounded MPMC `chanNew(cap)` / `chanSend(ch, val): bool` / `chanRecv(ch): i64?` / `chanClose(ch)` / `chanFree(ch)`.
- `memRead(addr)`, `memWrite(addr, val)`: **unsafe** 64-bit raw memory access.
- `memRead8/16/32(addr)`, `memWrite8/16/32(addr, val)`: **unsafe** 8/16/32-bit raw memory access (`memRead8/16/32` return `u8`/`u16`/`u32`).
- `inb(port: u16): u8`, `outb(port: u16, val: u8): void`: **unsafe** x86 hardware port I/O (`in al, dx` / `out dx, al`; rejected on non-x86 targets with `E0501`).
- `asm(insns: str): void`: **unsafe** native inline assembly (`;` or newline-separated mnemonics and `.byte 0xNN` across x86_64/`linux-kernel`, ARM64, RISC-V 64/32, and ARM Cortex-M). Inline assembly (including `.byte` sequences) must preserve the target's callee-saved and frame/stack registers (`rbx`, `rbp`, `rsp`, `r12`–`r15` on x86-64; `x19`–`x29`, `x30`/`lr`, `sp` on ARM64; `s0`–`s11`, `sp`, `ra` on RISC-V; `r4`–`r11`, `sp`, `lr` on ARM Cortex-M); the built-in `cpuid` mnemonic preserves `rbx` automatically.
- `addrOf(lvalue): ptr`, `fnPtr(funcName): ptr`: **unsafe** raw memory/function pointer intrinsics for C/Rust/GUI FFI.

## Error Handling
- Recoverable errors: `T?` + `null` + narrowing + `??`, and `Result<T, E>` + `ok`/`err` + exhaustive `switch` + `?` + zero-cost `try { ... } catch (e) { ... }`.
- Unrecoverable invariants: `panic("msg")` (exits 101 with `error: panic: <msg>`).
- Compile-time errors: see `errors.md`.
- Runtime safety traps (overflow, division by zero, bad shift, out-of-bounds index) print `error: <what> at file:line:col` to stderr and exit with code 101.
