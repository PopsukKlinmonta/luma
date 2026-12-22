# Luma Roadmap

Planned language features and milestones. Existing decisions that stay: `let` with type inference, `let mut`, `unsafe let`, `unsafe fn`, `unsafe { }`.

> [!NOTE]
> Corrections: `1.0` is a float (`f64`), not `long`. In C/Java `long` is a 64-bit integer, which is Luma's `i64`. `null` isn't a `bool`; it means "no value" and is only allowed on `?` types.

## 1. What the code would look like

```ts
// --- Type inference: no need to write types ---
let name = "Luma";          // str (UTF-8)
let count = 42;             // i64 (default integer)
let ratio = 1.5;            // f64 (default float)
let ok = true;              // bool, prints "true"
let port: u16? = null;      // optional: null is only allowed on `?` types

// --- Explicit widths when you want them ---
let small: u8 = 200;
let delta: i32 = -5;
let pi: f32 = 3.14;

// --- Limits ---
println(i16.MAX);           // 32767
println(i32.MAX);           // 2147483647
println(i64.MIN);           // -9223372036854775808
println(u8.MAX);            // 255

// --- Overflow is never silent ---
let a: u8 = 250;
let b = a + 10;             // runtime error: integer overflow at file.lm:23:11
let c = a +% 10;            // 4   (explicit wrapping)
let d = a +| 10;            // 255 (explicit saturating)

// --- Conversions ---
let n = i32.parse("123")?;  // Result<i32, ParseError>
let s = n.toString();       // "123"
let w: i64 = n;             // widening: implicit, always safe
let t = i16.from(n)?;       // narrowing: checked, returns Result
let u = n as u8;            // explicit truncation: allowed, but visible

// --- Arrays with bounds checks ---
let mut xs = [5, 3, 8, 1];  // [i64; 4]
xs[2] = 9;
xs[10] = 1;                 // compile error (constant index), runtime error otherwise
for (let v of xs) { println(v); }
println(xs.len());

// --- Structs, enums with data, match ---
struct Point { x: f64, y: f64 }

enum Shape {
    Circle(f64),
    Rect(f64, f64),
}

fn area(s: Shape): f64 {
    match (s) {
        Circle(r) => 3.14159 * r * r,
        Rect(w, h) => w * h,
    }
}

// --- Null safety with TypeScript-style narrowing ---
fn describe(p: u16?) {
    if (p != null) {
        println(p + 1);     // p is u16 here
    }
    println(p + 1);         // compile error: p may be null
}

// --- Errors: Result + `?`, with try/catch as syntax ---
enum ParseError { Empty, BadDigit(i64) }

fn parsePort(text: str): Result<u16, ParseError> {
    if (text.len() == 0) { return err(ParseError.Empty); }
    let n = u16.parse(text)?;   // `?` returns the error to the caller
    return ok(n);
}

fn main() {
    try {
        let p = parsePort("8080")?;   // inside try, `?` jumps to catch
        println(p);
    } catch (e) {
        match (e) {
            Empty => println("empty input"),
            BadDigit(i) => println("bad digit at", i),
        }
    }
}
```

`try { } catch (e) { }` is only syntax on top of `Result`. There are no hidden exceptions, no stack unwinding and no runtime cost, so it still works for kernels and microcontrollers.

## 2. Status (as of v0.2.0)

| Area | Item | Today | Planned |
| :--- | :--- | :--- | :--- |
| **Types** | `i8`–`u64` with real widths | ✅ v0.2.0 | — |
| | `f32`, `f64` | ❌ | v0.3 |
| | `isize`, `usize` | ✅ v0.2.0 (aliases of `i64` / `u64`) | — |
| | `T.MIN` / `T.MAX` | ✅ v0.2.0 | — |
| | Fixed arrays, slice parameters | ✅ v0.2.0 | — |
| | Structs | ❌ | v0.3 |
| | UTF-8 strings + slices | literals only | v0.4 |
| | Enums with data + `match` | ❌ | v0.3 |
| | No implicit null (`T?`) | no null at all | v0.3 |
| | `Result<T, E>`, `?`, `try/catch` | ❌ | v0.3 |
| | Immutable by default | ✅ | — |
| **Safety** | Bounds checking | ✅ v0.2.0 | — |
| | Overflow trap + `+%` / `+\|` | ✅ v0.2.0 | — |
| | `unsafe` boundary | ✅ (`unsafe {}`, `unsafe let`, `unsafe fn`) | inline asm, port I/O in v0.6 |
| | C FFI | ❌ | v0.6 |
| **Std lib** | Vec / Map / Set | ❌ | v0.4–v0.5 |
| | Files, stdin/stdout/stderr, paths | stdout print only | v0.4 |
| | Parse / split / format / builder | ❌ | v0.4 |
| | Args, env, exit codes, time | exit code only | v0.4 |
| | Threads, channels, atomics | automatic parallel loops only | v0.5 |
| **Tooling** | Build system + package manager | `luma new/build/run/check`, no packages | packages v0.5 |
| | Formatter (`luma fmt`) | ❌ | v0.5 |
| | Test runner (`luma test`) | ❌ | v0.5 |
| | LSP | ❌ | v0.5 |
| | Readable errors | ✅ compile time and runtime (file:line:col) | — |

## 3. Milestones

```mermaid
flowchart LR
    A["v0.2 Types and Arrays (done)"] --> B["v0.3 Floats, Structs, Enums, Errors"]
    B --> C["v0.4 Strings, Memory, I/O"]
    C --> D["v0.5 Tooling and Collections"]
    D --> E["v0.6 FFI and Targets"]
```

| Version | Scope |
| :--- | :--- |
| **v0.2 Types & arrays** ✅ released | real `i8`–`u64`, `isize`/`usize`, `MIN`/`MAX`, `as` casts, overflow traps + `+%`/`+\|`, fixed arrays with bounds checks, slices, `for (let v of xs)`, bitwise ops, `%=`, `true`/`false` printing, runtime errors with file:line, camelCase builtins |
| **v0.3 Data & errors** | `f32`/`f64`, structs, enums with data, `match`, `T?` + `null` + narrowing, `Result`, `?`, `try/catch`, `panic("msg")` |
| **v0.4 Strings, memory, I/O** | UTF-8 `str` slices, `String` builder, `parse`/`toString`/format, allocator + ownership rules, files, stdin, args, env, time |
| **v0.5 Tooling & collections** | modules/imports, `luma test`, `luma fmt`, `Vec`/`Map`/`Set`, threads/channels/atomics, packages in `luma.toml`, LSP |
| **v0.6 FFI & targets** | `extern "C"`, `export "C"`, `.so`/`.a`, inline asm, UEFI, ARM Cortex-M, RISC-V, Xtensa, Linux kernel module |

> [!WARNING]
> Everything has to be written in x86_64 assembly. Floats (SSE codegen), generics for `Vec<T>`/`Result<T, E>`, ownership checking and an LSP server are each large pieces of assembly work. This roadmap covers many months of work, not days.

## 4. How the reference languages are used

I don't need to clone the repositories. I know these languages' designs and will borrow from:

| From | What |
| :--- | :--- |
| TypeScript | syntax shape, `T?` + narrowing, `try/catch` look, `camelCase` |
| Rust | enums with data, `match`, `Option`/`Result`, `?`, `unsafe` |
| Zig | `+%` wrapping and `+\|` saturating ops, trap-on-overflow, freestanding std split |
| Go | one official tool for build/test/fmt |
| Odin / C | simple memory layout, C ABI for FFI |
| Swift | `i32.MAX`-style limits, safe integer conversions |

## 5. Decisions (confirmed)

| Topic | Decision |
| :--- | :--- |
| Default integer for `let x = 1` | `i64` |
| Errors | `Result` + `?` + `try/catch` syntax, no hidden exceptions |
| Naming | `camelCase` functions and variables, `PascalCase` types. Builtins and examples were renamed in v0.2.0 (`memRead`, `memWrite`, `@singleCore`). |
| Overflow | always traps; `+%` wraps and `+\|` saturates on purpose |
