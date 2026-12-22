# Bare-Metal, MBR, UEFI, OS Kernels & Embedded

Luma emits tiny, freestanding machine code with zero runtime bloat — making it suitable for 512-byte Master Boot Records, OS kernels, UEFI firmware, Raspberry Pi Pico, ESP32, and aerospace/satellite controllers.

## Building a Bootable 512-Byte MBR Boot Sector

```ts
@target("mbr")
@single_core

fn main() {
    println("Luma MBR booted!");
    println("Pure ASM -> 512-byte 16-bit Real Mode.");
}
```

Compile it:
```bash
./build/luma build --target mbr examples/mbr_boot/src/main.lm -o boot.bin
ls -l boot.bin   # 512 bytes
```

Boot it in QEMU:
```bash
qemu-system-x86_64 -drive format=raw,file=boot.bin
```

Or scaffold a project directly:
```bash
./build/luma new my_bootloader --template mbr
./build/luma new my_kernel --template kernel
./build/luma new my_uefi --template uefi
./build/luma new my_pico --template embedded
```

> The `kernel`, `uefi`, and `embedded` templates are scaffolds for planned targets. They are created but do not build yet in v0.1.0 (the compiler reports `E0501`).
