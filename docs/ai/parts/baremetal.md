# Luma Bare-Metal, MBR, OS, UEFI & Embedded Part (`docs/ai/parts/baremetal.md`)

## 16-bit MBR Boot Sector (`--target mbr` or `@target("mbr")`)
- Origin: `0x7C00` (16-bit real mode, `CS=DS=ES=SS=0x0000`, `SP=0x7C00`).
- Output size: **Exact 512 bytes**, ending in `0x55 0xAA`.
- Builtin `println("...")` emits BIOS `int 0x10` teletype output (`AH=0x0E`).
- Only `print`/`println` of string literals is supported on this target. Variables, integer printing, arrays and loops are not.
- Example build:
  ```bash
  luma build --target mbr examples/mbr_boot/src/main.lm -o boot.bin
  qemu-system-x86_64 -drive format=raw,file=boot.bin
  ```

## UEFI x86_64 Application (`--target uefi` or `@target("uefi")`)
- Output format: Position-independent PE32+ `.efi` (`Subsystem = 10` EFI Application, `.text` RX + `.data` RW + `.reloc`).
- Entry ABI: MS x64 ABI `efi_main(ImageHandle, SystemTable)`; bridges to Luma `main()` (`void` returns `EFI_SUCCESS`, integer return becomes `EFI_STATUS`).
- Full x86_64 Luma support (functions, loops, arrays, slices, integer ops, `memRead`/`memWrite`). `print`/`println` write UTF-8 converted to UTF-16LE via `SystemTable->ConOut->OutputString` (expanding `\n` to `\r\n`). Runtime traps print the error and unwind cleanly returning `EFI_ABORTED`.
- Example build & QEMU + OVMF boot:
  ```bash
  luma build --target uefi examples/uefi_hello/src/main.lm -o app.efi
  ./tools/run_uefi_qemu.sh app.efi
  ```

## Freestanding Targets Roadmap
- `linux-kernel`: Relocatable freestanding ELF `.o` with C ABI and zero runtime.
- `arm-cortex-m`: Raspberry Pi Pico (RP2040) Thumb-2 flat binary / UF2.
- `riscv32` / `riscv64`: ESP32-C3/C6, RP2350, satellites, and SoCs.
- `xtensa`: ESP32 classic.
