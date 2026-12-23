# Bare-Metal, MBR, UEFI, OS Kernels & Embedded

Luma emits tiny, freestanding machine code with zero runtime bloat — making it suitable for 512-byte Master Boot Records, OS kernels, UEFI firmware, Raspberry Pi Pico, ESP32, and aerospace/satellite controllers.

## Building a Bootable 512-Byte MBR Boot Sector

```ts
@target("mbr")
@singleCore

function main() {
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

## Building a Bootable x86_64 UEFI Application (`.efi`)

```ts
@target("uefi")
@singleCore

function main() {
    println("Hello UEFI from Luma!");
    while (true) {}
}
```

Compile and boot in QEMU + OVMF:
```bash
./build/luma build --target uefi examples/uefi_hello/src/main.lm -o uefi_hello.efi
./tools/run_uefi_qemu.sh uefi_hello.efi
```

Unlike the print-only 16-bit MBR target, `--target uefi` runs full x86_64 Luma programs (functions, loops, arrays, slices, integer arithmetic, overflow/bounds checks, and `memRead`/`memWrite`). `print`/`println` write through `SystemTable->ConOut->OutputString` (converting UTF-8 to UTF-16LE and expanding `\n` to `\r\n`), and runtime traps print the error and return `EFI_ABORTED` cleanly.

Or scaffold a project directly:
```bash
./build/luma new my_bootloader --template mbr
./build/luma new my_uefi --template uefi
./build/luma new my_kernel --template kernel
./build/luma new my_pico --template embedded
```

> The `kernel` template builds freestanding ELF64 `.o` objects (`--target linux-kernel`) today. The `embedded` template is a scaffold for planned MCU targets (ARM Cortex-M / RISC-V / Xtensa) and reports `E0501`.
