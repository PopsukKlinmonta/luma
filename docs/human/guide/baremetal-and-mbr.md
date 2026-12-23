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

## Building a Bootable UEFI Application (`.efi` — x86_64 & AArch64)

```ts
@target("uefi")
@singleCore

import * as uefi from "uefi";

function main() {
    println("Hello UEFI from Luma!");
    print("Arch: "); println(uefi.arch());
    print("Firmware: "); println(uefi.vendor());
    print("UEFI: "); print(uefi.specMajor()); print("."); println(uefi.specMinor());
    print("RAM: "); print(uefi.memoryBytes() / (1024 * 1024)); println(" MB");
    while (true) {}
}
```

Compile and boot in QEMU (`tools/run_uefi_qemu.sh` auto-detects x86_64 vs AArch64 from the PE32+ header):
```bash
# x86_64 UEFI (QEMU + OVMF)
./build/luma build --target uefi examples/uefi_hello/src/main.lm -o uefi_hello.efi
./tools/run_uefi_qemu.sh uefi_hello.efi

# AArch64 UEFI (QEMU virt + EDK2/AAVMF)
./build/luma build --target uefi-arm64 examples/uefi_hello/src/main.lm -o uefi_hello_arm64.efi
./tools/run_uefi_qemu.sh uefi_hello_arm64.efi
```

Unlike the print-only 16-bit MBR target, `--target uefi` and `--target uefi-arm64` (`uefi-aarch64`) run full Luma programs — functions, loops, arrays, slices, integer & `f64` arithmetic, strings, heap collections (`Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder`, `str.split` backed by `BootServices->AllocatePool`/`FreePool`), overflow/bounds checks, `panic`, `memRead`/`memWrite`, and inline `asm`. `print`/`println` write through `SystemTable->ConOut->OutputString` (converting UTF-8 to UTF-16LE and expanding `\n` to `\r\n`), and runtime traps print the error and return `EFI_ABORTED` cleanly.

The built-in `"uefi"` module (`import * as uefi from "uefi";`) provides full bootloader & firmware capabilities identically on both `x86_64` and `AArch64`:

| Category | Functions |
| --- | --- |
| System info | `arch()`, `vendor()`, `specMajor()`, `specMinor()`, `firmwareRev()`, `memoryBytes()` |
| Console & input | `clear()`, `setColor(fg, bg)`, `setCursor(col, row)`, `enableCursor(visible)`, `readKey()`, `waitKey()` |
| Timer & power | `sleepMs(ms)`, `reboot()`, `shutdown()` |
| ESP filesystem & boot | `fileExists(path)`, `fileSize(path)`, `readFile(path)` (`str?`), `cmdline()`, `bootImage(path, cmdline)` |
| GOP graphics | `gopWidth()`, `gopHeight()`, `gopStride()`, `gopPixelFormat()`, `gopSize()`, `gopFillRect(x, y, w, h, rgb)` |
| RTC clock | `timeYear()`, `timeMonth()`, `timeDay()`, `timeHour()`, `timeMinute()`, `timeSecond()` |
| Low-level (`unsafe`) | `systemTable()`, `imageHandle()`, `gopFramebuffer()`, `allocatePages(pages)`, `freePages(addr, pages)`, `exitBootServices()`, `locateProtocol(guidLo, guidHi)` |

Or scaffold a project directly:
```bash
./build/luma new my_bootloader --template mbr
./build/luma new my_uefi --template uefi
./build/luma new my_kernel --template kernel
./build/luma new my_pico --template embedded
```

> The `kernel` template builds freestanding ELF64 `.o` objects (`--target linux-kernel`) today. The `embedded` template is a scaffold for planned MCU targets (ARM Cortex-M / RISC-V / Xtensa) and reports `E0501`.
