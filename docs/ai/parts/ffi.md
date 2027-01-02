# Luma FFI (`docs/ai/parts/ffi.md`)

## Headers and native libraries

Luma cannot import a C header. Match each exported symbol’s argument and return types in an external declaration. For a macro or a `static inline` function, include the header in a C file and expose a wrapper with an external symbol. Keep calls inside `unsafe` and check pointer lifetimes and ownership against the native API.

On Linux x86-64, `memcpy`, `socket`, `epoll_wait`, `getaddrinfo`, `SSL_read` and about 70 other C functions are built in: call them inside `unsafe` with no declaration. See [C library builtins](../../libc_builtins.md).

The optional [header tool](../../../tools/bindings/) uses Clang to draft Linux x86-64 declarations by default. Use `--portable linux-arm64` for an ARM64 component. Review each declaration before calling native code.

On Linux x86_64, compile the wrapper with `cc -c bridge.c -o bridge.o` and link it with `luma build native.lm --link bridge.o -o from_c`. Other languages can expose the same C ABI. See the [working C, Rust and Python examples](https://luma-lang.org/learn/libraries/).

On Linux x86-64, programs using the built-in `net` module can link native
libraries with `[dependencies.native]`, `--link` or `-l`. A hosted `--obj`
file uses the same Linux socket calls. Freestanding kernel objects cannot
use these calls.

## Portable components

The full compiler's `linux-kernel-c` target emits freestanding GNU C.
Compile it with the target C compiler and link the object into a C or
Rust application. Use scalar integers and booleans at the boundary. Keep
arrays and slices inside Luma. This path excludes floats, strings,
collections, struct values and the hosted runtime. For a C pointer
parameter or result, give `--portable` an integer-signature wrapper:
the component emitter represents `ptr` as an integer in generated C.

The [packet example](../../../tests/ffi/packet/) takes two borrowed addresses
and their byte counts. Inside `unsafe`, `fnPtr(adjust)` supplies the address of
a defined Luma function. Both callers invoke that callback synchronously
with the same C signature. The caller owns the output record and verifies
its field offsets. See the [build and test commands](../../../tools/bindings/#portable-components)
for Linux x86-64, ARM64 and RISC-V 64, and link checks for macOS and Windows.

## Who releases a native buffer?

Agree on the owner before passing an address across the C ABI. The compiler
does not infer the lifetime of a foreign pointer or the allocator behind it.

| Where the data comes from | What the caller does |
| --- | --- |
| A Luma local, array or string | Pass a borrowed address and length only for the duration of the call. The native side must copy data it keeps. |
| A C function that allocates a buffer | Copy the bytes into owned storage if needed, then call the release function specified by that library exactly once, including on parse errors. |
| A Rust library returning an owned buffer | Have the library export a C ABI release function. Use that function with the original pointer and metadata. Never guess the capacity or allocator. |
| A view into a database row or GLib message | Copy needed bytes before advancing, clearing the result or leaving the callback. Release the owner according to the library contract. |
| Data retained by a worker | Give the worker an owned copy or a documented shared reference. Join it or wait for its completion callback before releasing the last owner. |

Check for failure before reading an out-parameter. Verify lengths before
indexing and use a byte buffer for data containing NUL. Keep cleanup in a
wrapper around the fallible operation so an early return cannot skip it.
The [chat writer](../../../examples/chat/live/src/writer.lm) copies data
into reference-counted GLib buffers and frees each reference on completion.

## Windows x64

Use `extern "kernel32.dll" function GetCurrentProcessId(): u32;` and call
`GetCurrentProcessId()` inside `unsafe { ... }`. The full compiler emits PE32+
imports by name for `windows-x86_64`. Use the DLL filename and exact export
name. Unqualified `extern` or `extern "C"` can also use the compiler's existing
kernel32 imports. The Microsoft x64 ABI supports up to 16 fixed scalar arguments,
with positional integer or XMM register slots, 32 bytes of shadow space and
remaining arguments on the stack. See [Windows APIs](https://github.com/luma-lang/luma/blob/main/docs/human/guide/ffi.md#calling-windows-apis)
for types, buffers and limitations.

## Linux x86_64

Use `export function` to share a function between Luma files. When the
compiler links an executable or a shared library, these names stay local
to the object. A package can define `close` without replacing the system
function. Use `export "C" function` for symbols that native code needs
to call. Direct `--obj` and `--target linux-kernel` output also keeps
plain exports from the entry file global for assembly callers.

Implemented for Linux `x86_64` via relocatable ELF64 `.o` output (`luma build --obj` / `-c` or `--target linux-kernel`), native shared library emission (`luma build --lib` -> `.so`), CLI linking (`-l<lib>` / `-L<dir>` / `--link <file>`), and declarative `[dependencies.native]` in `luma.toml`:

- Foreign functions: `extern "C" function name(a: T, ...): R;` (up to 16 mixed int/float System V AMD64 ABI args in `rdi..r9`, `xmm0..xmm7`, and stack overflow, `al = xmm_count`, `xmm0` float return, narrow integer sign/zero extension). Must be called inside `unsafe { ... }`.
- Exported C functions & callbacks: `export "C" function name(...): R { ... }` uses separate integer and floating-point register sequences. The first eight scalar float arguments use `xmm0..xmm7`. Additional floats and integers that overflow their registers share stack slots in argument order. Floating-point results use `xmm0`. Exported symbols are `STB_GLOBAL` in `.symtab`.
- Native shared libraries (`.so`): `luma build --lib mylib.lm -o libmylib.so` compiles to a relocatable `.o` and links a shared library exporting all `export "C"` functions directly callable from C, Python `ctypes`, or Rust.
- Raw pointers, inline assembly & callbacks inside `unsafe { ... }`: `addrOf(lvalue): ptr` (locals, structs, struct fields, array elements), `fnPtr(funcName): ptr` (defined Luma functions), `asm("...")`, `memRead`/`memWrite` (8/16/32/64-bit), and x86 port I/O `inb(port: u16): u8` / `outb(port: u16, val: u8)`.
- Full `.bss` section relocation support in ELF64 `.o`, so strings (`+`, `.toString()`, `.trim()`, `.replace()`), `Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder`, `"fs"`, and `"os"` work seamlessly inside linked native binaries and shared libraries.
- Declarative native dependencies in `luma.toml` (auto-linked on both `luma build` and `luma run`):
  ```toml
  [dependencies.native]
  libs = ["SDL2", "m"]
  paths = ["./libs"]
  ```
- One-command CLI native linking & shared libraries:
  ```bash
  luma build --lib mylib.lm -o libmylib.so
  luma build examples/scripts/ffi_math.lm -lm -o math_demo
  luma build examples/gui_sdl2/src/main.lm -lSDL2 -o luma_gui
  luma build app.lm -L./libs --link helper.o -lmyrustlib -o app
  ```

## Runtime errors, panics, and output ordering

The hosted Luma runtime writes output and terminates directly via OS syscalls,
even when linked into a C, Rust, or Python host using libc.

- **Process termination (exit code 101):** Runtime traps (such as integer
  overflow, array/slice bounds failure, or division by zero) and `panic()`
  inside an `export "C"` function print an error message and terminate the
  entire host process immediately with `exit_group(101)` (on Linux).
- **Skipped C cleanup and lost buffers:** Because `exit_group` bypasses libc
  teardown, registered C `atexit()` handlers (and Python `atexit` callbacks
  under `ctypes`) do not run, and any unflushed C `stdio` buffers are lost.
- **Output ordering across pipes/files:** Luma `println` writes immediately via
  a syscall, whereas C `stdout` is block-buffered when redirected to a pipe or
  file. Lines printed by Luma can therefore appear before earlier C `printf` or
  `puts` output unless the host flushes first.

Validate arguments on the host side before calling an exported Luma function
that can trap, and call `fflush(stdout)` in C (or `sys.stdout.flush()` in
Python) before invoking an exported Luma function that writes to stdout:

```c
puts("host started");
fflush(stdout);                // ensure host output precedes Luma output and survives a trap
int sum = total(a, b);         // traps in total() exit the process with code 101, skipping atexit()
```

## Tested callers

[The shared library example](../../../tests/ffi/bridge.lm) exposes math,
string and path operations to [C](../../../tests/ffi/caller.c) and
[Rust](../../../tests/ffi/caller.rs). Pass a valid NUL-terminated input
and keep its bytes stable for the call. The C example reuses an input
buffer between calls. A result that points into that buffer, such as a
basename, is valid only while the caller keeps those bytes intact.

Treat strings allocated by the library as read-only. Never free them,
construct an owning Rust `CString` from them, or use them after unloading
the library. Run `make test` on Linux x86_64 with `cc` and `rustc` in
PATH to exercise both callers.
