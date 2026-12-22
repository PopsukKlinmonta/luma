# Memory Safety in Luma

Every variable in Luma is **memory-safe and immutable by default**:

```ts
let num = 1;      // Safe and immutable
let mut x = 1;    // Safe and mutable
x = x + 1;        // OK
```

If you accidentally mutate `num`, Luma stops compilation with a clear, actionable diagnostic showing the exact line, where `num` was defined, which function used it, and how to fix it.

## Opting into `unsafe`
When talking directly to hardware registers, VGA video memory, kernel pointers, or C/Rust `.so`/`.dll` libraries, opt in explicitly:

```ts
fn write_hardware(addr: i64, val: i64) {
    unsafe {
        memWrite(addr, val);
    }
}
```

You can also mark variables explicitly as `unsafe let` when storing raw addresses:
```ts
unsafe let vga = 0xB8000;
unsafe {
    memWrite(vga, 0x0F48);
}
```
Attempting to touch `vga` or call `memRead`/`memWrite` outside `unsafe { ... }` is rejected immediately at compile time.
