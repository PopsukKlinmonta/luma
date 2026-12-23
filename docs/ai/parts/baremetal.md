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

## Freestanding Targets Roadmap
- `uefi`: PE32+ `.efi` binary with MS x64 ABI (`EFI_SYSTEM_TABLE`).
- `linux-kernel`: Relocatable freestanding ELF `.o` with C ABI and zero runtime.
- `arm-cortex-m`: Raspberry Pi Pico (RP2040) Thumb-2 flat binary / UF2.
- `riscv32` / `riscv64`: ESP32-C3/C6, RP2350, satellites, and SoCs.
- `xtensa`: ESP32 classic.
