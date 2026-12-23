# Luma Bare-Metal, MBR, OS, UEFI, RISC-V & Embedded Part (`docs/ai/parts/baremetal.md`)

## 16-bit MBR Boot Sector (`--target mbr` or `@target("mbr")`)
- Origin: `0x7C00` (16-bit real mode, `CS=DS=ES=SS=0x0000`, `SP=0x7C00`).
- Output size: **Exact 512 bytes**, ending in `0x55 0xAA`.
- Builtin `println("...")` emits BIOS `int 0x10` teletype output (`AH=0x0E`).
- Only `print`/`println` of string literals is supported on this target.
- Example build:
  ```bash
  luma build --target mbr examples/mbr_boot/src/main.lm -o boot.bin
  qemu-system-x86_64 -drive format=raw,file=boot.bin
  ```

## UEFI x86_64 & AArch64 Applications (`--target uefi`, `--target uefi-arm64` / `uefi-aarch64`)
- Output format: Position-independent PE32+ `.efi` (`Machine = 0x8664` AMD64 or `0xAA64` ARM64, `Subsystem = 10` EFI Application, `.text` RX + `.data` RW + `.reloc`).
- Entry ABI: MS x64 ABI (`uefi`) or AAPCS64 (`uefi-arm64`) `efi_main(ImageHandle, SystemTable)`; bridges to Luma `main()` (`void` returns `EFI_SUCCESS`, integer return becomes `EFI_STATUS`).
- Full Luma support (functions, loops, arrays, slices, integer & float ops, strings, heap collections `Vec<T>`/`Map<K, V>`/`Set<T>`/`StringBuilder` backed by `BootServices->AllocatePool`/`FreePool` with auto-drop, `memRead`/`memWrite`, inline `asm`, plus x86 `inb`/`outb` on `uefi`). `print`/`println` write UTF-8 converted to UTF-16LE via `SystemTable->ConOut->OutputString` (expanding `\n` to `\r\n`). Runtime traps and `panic("...")` print the error and unwind cleanly returning `EFI_ABORTED`.
- Built-in `"uefi"` module (`import * as uefi from "uefi";` — UEFI targets only, `E0501` elsewhere; identical API on both `uefi` and `uefi-arm64`):
  - **System & Firmware Info**: `uefi.arch(): str` (`"x86_64"` or `"aarch64"`), `uefi.vendor(): str`, `uefi.specMajor(): i64`, `uefi.specMinor(): i64`, `uefi.firmwareRev(): i64`, `uefi.memoryBytes(): i64` (usable RAM via `GetMemoryMap`), plus `unsafe { uefi.systemTable() }` and `unsafe { uefi.imageHandle() }`.
  - **Console, Keyboard, Timer & Power**: `uefi.clear()`, `uefi.setColor(fg, bg)`, `uefi.setCursor(col, row)`, `uefi.enableCursor(visible)`, `uefi.readKey(): i64` (non-blocking: Unicode char, `0x10000 | scanCode`, or `-1`), `uefi.waitKey(): i64` (`WaitForEvent` + `ReadKeyStroke`), `uefi.sleepMs(ms)`, `uefi.reboot()`, `uefi.shutdown()`.
  - **ESP Filesystem & Boot/Chainload**: `uefi.fileExists(path): bool`, `uefi.fileSize(path): i64`, `uefi.readFile(path): str?` (allocated via `BootServices->AllocatePool`; `/` normalized to `\`), `uefi.cmdline(): str` (UTF-8 decoded `LoadedImage->LoadOptions`), `uefi.bootImage(path, cmdline): i64` (appends `MEDIA_FILEPATH_DP` to booted device path, calls `LoadImage`, attaches UTF-16LE `LoadOptions`, runs `StartImage` — boots child `.efi` apps and Linux `CONFIG_EFI_STUB` kernels).
  - **GOP Graphics**: `uefi.gopWidth(): i64`, `uefi.gopHeight(): i64`, `uefi.gopStride(): i64`, `uefi.gopPixelFormat(): i64` (`-1` if no GOP), `uefi.gopSize(): i64`, safe `uefi.gopFillRect(x, y, w, h, rgb)` (`0x00RRGGBB` via `gop->Blt`), and `unsafe { uefi.gopFramebuffer(): i64 }`.
  - **Kernel Handover & Protocols (`unsafe`-gated, `E0101`)**: `uefi.allocatePages(pages): i64`, `uefi.freePages(addr, pages)`, `uefi.exitBootServices(): i64` (fetches memory map + retries `ExitBootServices`), `uefi.locateProtocol(guidLo, guidHi): i64`.
  - **RTC Clock (`RuntimeServices->GetTime`)**: `uefi.timeYear()`, `uefi.timeMonth()`, `uefi.timeDay()`, `uefi.timeHour()`, `uefi.timeMinute()`, `uefi.timeSecond()`.
- Example builds & QEMU boot (`tools/run_uefi_qemu.sh` auto-detects x86_64 vs AArch64 from the PE header):
  ```bash
  luma build --target uefi examples/uefi_hello/src/main.lm -o app.efi
  ./tools/run_uefi_qemu.sh app.efi

  luma build --target uefi-arm64 examples/uefi_hello/src/main.lm -o app_arm64.efi
  ./tools/run_uefi_qemu.sh app_arm64.efi
  ```

## Linux Kernel & Bare-Metal x86_64 (`--target linux-kernel`)
- Output format: Freestanding relocatable ELF64 `.o` with System V C ABI and zero hidden runtime/syscalls.
- Hardware primitives inside `unsafe { ... }`: `memRead`/`memWrite` (8/16/32/64-bit MMIO), direct x86 port I/O `inb(port: u16): u8` / `outb(port: u16, val: u8)`, and inline assembly `asm("cli; hlt; mfence; .byte 0x90")`.
- Runtime traps and `panic("...")` emit `ud2`.

## RISC-V 64 (`--target riscv64`) & RISC-V 32 (`--target riscv32`)
- `riscv64`: Native static RV64IMFD Linux ELF64 (`e_machine = EM_RISCV = 243`, `e_flags = 4`). Full core language support (fixed integers, IEEE-754 `f32`/`f64`, arrays/slices, structs, tagged-union enums, optionals/Result, `switch`, `try`/`catch`, modules, inline `asm("nop; fence; wfi; ebreak")`, runtime safety traps exit 101).
- `riscv32`: Native static RV32IM Linux ELF32 (`ELFCLASS32`, `EM_RISCV = 243`, `e_flags = 0`). Supports functions, recursion, loops, arrays/slices, `switch`, `memRead8/16/32` / `memWrite8/16/32`, inline `asm("nop; fence; wfi; ebreak")`, and runtime traps (exit 101), verified live under `qemu-riscv32`.
- Example builds & QEMU runs:
  ```bash
  luma build --target riscv64 examples/scripts/hello.lm -o hello_rv64 && qemu-riscv64 ./hello_rv64
  luma build --target riscv32 examples/scripts/hello.lm -o hello_rv32 && qemu-riscv32 ./hello_rv32
  ```

## ARM Cortex-M / Raspberry Pi Pico (`--target arm-cortex-m` or `--target pico`)
- Output format: Position-independent ARMv7-M Thumb-2 machine code with 64-byte Cortex-M vector table (`MSP = 0x20010000`, `Reset_Handler | 1`), packaged into spec-compliant 512-byte **Microsoft UF2** firmware blocks (RP2040 family ID `0xE48BFF56`, flash base `0x10000000`).
- Supports functions, recursion, loops, fixed arrays/slices with bounds checks, `memRead8/16/32` & `memWrite8/16/32` MMIO, UART0 `print`/`println` (`0x4000C000`), and inline Thumb-2 `asm("nop; dsb; isb; wfi; cpsid i; cpsie i; bkpt")`.
- Example project & build:
  ```bash
  luma new my_pico --template embedded && cd my_pico && luma build
  # -> build/debug/my_pico.uf2 (boots live on qemu-system-arm -M lm3s6965evb)
  ```

## 32-bit x86 (`--target linux-x86` / `windows-x86`) & ARM32 (`--target linux-arm32`)
- `linux-x86` (`x86`, `i386`): Native static Linux ELF32 (`EM_386 = 3`, `int 0x80` syscalls, verified live on `qemu-i386`).
- `windows-x86` (`win32`, `windows-i386`): Standalone 32-bit Windows PE32 Console `.exe` (`Machine = 0x014C`, `PE32 = 0x010B`, `ImageBase = 0x00400000`, 32-bit `kernel32.dll` IAT, >4 KB stack guard probe).
- `linux-arm32` (`arm32`, `armv7`): Native static ARMv7-A A32 Linux ELF32 (`EM_ARM = 40`, `EF_ARM_EABI_VER5 = 0x05000000`, `svc #0`, universal software `divmod`, verified live on `qemu-arm`).

## Planned MCU Targets
- `xtensa`: ESP32 classic.
