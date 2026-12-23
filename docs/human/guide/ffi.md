# Using C, Rust & Native Libraries

Luma supports `extern "C" function` declarations, `export "C" function` definitions, and relocatable ELF64 `.o` emission (`luma build --obj` / `-c`, or `--target linux-kernel` for freestanding kernel objects).

## Calling C Libraries

Declare foreign C functions with `extern "C"` (up to 16 scalar System V AMD64 arguments) and call them inside `unsafe { ... }`:

```ts
extern "C" function puts(s: str): i32;

function main() {
    unsafe {
        puts("Hello from C!");
    }
}
```

Compile to `.o` and link with `cc` (or `gcc`/`clang`):

```bash
./build/luma build --obj app.lm -o app.o
cc app.o -o app
```

## Exporting Luma Functions to C

```ts
export "C" function lumaAdd(a: i64, b: i64): i64 {
    return a + b;
}
```

Compile with `--obj` (hosted Linux) or `--target linux-kernel` (freestanding, zero syscalls, `ud2` traps) and link the `.o` into your C project.

> Automatic `[dependencies.native]` resolution in `luma.toml` and direct `.so`/`.dll` emission (`luma build --lib`) are still planned.
