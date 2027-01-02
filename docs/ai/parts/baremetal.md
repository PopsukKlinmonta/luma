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
- Full Luma support (functions, loops, arrays, slices, integer & float ops, strings, heap collections `Vec<T>`/`Map<K, V>`/`Set<T>`/`StringBuilder` backed by `BootServices->AllocatePool`/`FreePool` with auto-drop, `memRead`/`memWrite`, inline `asm`, plus x86 `inb`/`outb` on `uefi`, and pure stdlib modules `math`, `json`, `regex`, `path`, `encoding`, `crypto` hashing/HMAC, and `rand` PRNG — hosted OS/network/CSPRNG builtins reject cleanly with `E0501`). `print`/`println` write UTF-8 converted to UTF-16LE via `SystemTable->ConOut->OutputString` (expanding `\n` to `\r\n`); characters above U+FFFF print as `?`, and the display of other characters depends on the firmware font. Runtime traps and `panic("...")` print the error and unwind cleanly returning `EFI_ABORTED` (or shut down via `RuntimeServices->ResetSystem` after `exitBootServices`).
- Built-in `"uefi"` module (`import * as uefi from "uefi";` — UEFI targets only, `E0501` elsewhere; identical 61-function API on both `uefi` and `uefi-arm64`):
  - **System & Firmware Info**: `uefi.arch(): str` (`"x86_64"` or `"aarch64"`), `uefi.vendor(): str`, `uefi.specMajor(): i64`, `uefi.specMinor(): i64`, `uefi.firmwareRev(): i64`, `uefi.memoryBytes(): i64` (total RAM known to the firmware via `GetMemoryMap`, including runtime services code/data and ACPI NVS memory), `uefi.setWatchdog(seconds): bool` (`BootServices->SetWatchdogTimer`; `0` disables the 5-minute boot watchdog), plus `unsafe { uefi.systemTable() }`, `unsafe { uefi.imageHandle() }`, and `unsafe { uefi.configTable(guidLo, guidHi): i64 }` (scans `SystemTable->ConfigurationTable` for ACPI RSDP, SMBIOS, DTB, etc.).
  - **Console, Keyboard, Timer & Power**: `uefi.clear()`, `uefi.setColor(fg, bg)`, `uefi.setCursor(col, row)`, `uefi.enableCursor(visible)`, `uefi.consoleCols(): i64`, `uefi.consoleRows(): i64` (`ConOut->QueryMode`), `uefi.readKey(): i64` (non-blocking: Unicode char, `0x10000 | scanCode`, or `-1`), `uefi.waitKey(): i64` (`WaitForEvent` + `ReadKeyStroke`; returns `-1` on console error), `uefi.sleepMs(ms)`, `uefi.reboot()`, `uefi.shutdown()`.
  - **ESP Filesystem & Boot/Chainload**: `uefi.fileExists(path): bool`, `uefi.fileSize(path): i64`, `uefi.readFile(path): str?`, `uefi.writeFile(path, content): bool` (truncates/overwrites), `uefi.removeFile(path): bool`, `uefi.mkdir(path): bool`, `uefi.listDir(path): Vec<str>` (UTF-8 decoded directory entries, skipping `.` and `..`), `uefi.readFileBytes(path, buf: u8[]): i64` (reads at most `buf.len()` bytes; check `fileSize` when `n == buf.len()` because more bytes may remain), `uefi.readFileBytesAt(path, offset: i64, buf: u8[]): i64` (chunked read starting at byte `offset`), `uefi.writeFileBytes(path, buf: readonly u8[], len: i64): i64` (`/` normalized to `\` on all ESP paths), `uefi.cmdline(): str` (UTF-8 decoded `LoadedImage->LoadOptions`), `uefi.bootImage(path, cmdline): i64` (appends `MEDIA_FILEPATH_DP` to booted device path, calls `LoadImage`, attaches UTF-16LE `LoadOptions`, runs `StartImage` — boots child `.efi` apps and Linux `CONFIG_EFI_STUB` kernels).
  - **GOP Graphics & Mode Switching**: `uefi.gopWidth(): i64`, `uefi.gopHeight(): i64`, `uefi.gopStride(): i64`, `uefi.gopPixelFormat(): i64` (`-1` if no GOP), `uefi.gopSize(): i64`, `uefi.gopModeCount(): i64`, `uefi.gopMode(): i64`, `uefi.gopModeWidth(mode): i64`, `uefi.gopModeHeight(mode): i64`, `uefi.gopSetMode(mode): bool`, safe `uefi.gopFillRect(x, y, w, h, rgb)` (`0x00RRGGBB` via `gop->Blt`, clipped to screen bounds), and `unsafe { uefi.gopFramebuffer(): i64 }`.
  - **NVRAM Variables & Secure Boot (`RuntimeServices`)**: `uefi.getVar(name): str?`, `uefi.setVar(name, value): bool`, `uefi.deleteVar(name): bool` (persistent `NV|BS|RT` variables under Luma's vendor GUID; empty string round-trips as `""` rather than deleting), `uefi.secureBoot(): bool` (reads `EFI_GLOBAL_VARIABLE_GUID` `"SecureBoot"`).
  - **Kernel Handover & Protocols (`unsafe`-gated, `E0101`)**: `uefi.allocatePages(pages): i64`, `uefi.freePages(addr, pages)`, `uefi.exitBootServices(): i64` (fetches memory map + retries `ExitBootServices`), `uefi.exitBootServicesMap(out: i64[]): i64` (like `exitBootServices`, writing `[mapPtr, mapSize, descSize, descVer]` into `out` (len >= 4) and keeping the map buffer resident on success), `uefi.locateProtocol(guidLo, guidHi): i64`, `uefi.configTable(guidLo, guidHi): i64`. After `exitBootServices`/`exitBootServicesMap` succeeds, Boot Services (console, GOP, ESP FS, `bootImage`, page alloc, heap growth) are unavailable: `print`/`println` become no-ops, `Vec` drops skip `FreePool`, and traps/panics/heap growth shut down via `RuntimeServices->ResetSystem`; only `RuntimeServices` (`shutdown`, `reboot`, `time*`, NVRAM), `memRead*`/`memWrite*`, inline `asm`, and x86 `inb`/`outb` remain valid.
  - **RTC Clock (`RuntimeServices->GetTime`)**: `uefi.time(out: i64[]): bool` (atomic read of `[year, month, day, hour, minute, second]` into `out` of length >= 6), plus per-field getters `uefi.timeYear()`, `uefi.timeMonth()`, `uefi.timeDay()`, `uefi.timeHour()`, `uefi.timeMinute()`, `uefi.timeSecond()` (each calls `GetTime` separately).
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

## ARM Cortex-M3 in QEMU

Use `--target arm-cortex-m` or its legacy alias `--target pico`. **Do not flash
this output to a Raspberry Pi Pico or Pico 2.** The UF2 family ID describes
the container. The generated code uses ARMv7-M instructions, an emulated
Stellaris UART and a reset vector for a flat image at address zero. The
RP2040 has Cortex-M0+ cores. Both the RP2040 and RP2350 need board-specific
boot code and peripheral initialization.

- Output format: Position-independent ARMv7-M Thumb-2 machine code with 64-byte Cortex-M vector table (`MSP = 0x20010000`, `Reset_Handler | 1`), packaged into spec-compliant 512-byte **Microsoft UF2** firmware blocks (RP2040 family ID `0xE48BFF56`, flash base `0x10000000`).
- Supports functions, recursion, loops, fixed arrays/slices with bounds checks, `memRead8/16/32` & `memWrite8/16/32` MMIO, UART0 `print`/`println` (`0x4000C000`), and inline Thumb-2 `asm("nop; dsb; isb; wfi; cpsid i; cpsie i; bkpt")`.
- Example project & build:
  ```bash
  luma new my_pico --template embedded && cd my_pico && luma build
  # Extract the 256-byte payload from each block for QEMU.
  python3 -c 'import sys; b = sys.stdin.buffer.read(); sys.stdout.buffer.write(b"".join(b[i+32:i+288] for i in range(0, len(b), 512)))' <build/debug/my_pico.uf2 >my_pico.bin
  # Stop QEMU with Ctrl+C after the greeting.
  qemu-system-arm -M lm3s6965evb -display none -serial stdio -kernel my_pico.bin
  ```

## 32-bit x86 (`--target linux-x86` / `windows-x86`) & ARM32 (`--target linux-arm32`)
- `linux-x86` (`x86`, `i386`): Native static Linux ELF32 (`EM_386 = 3`, `int 0x80` syscalls, verified live on `qemu-i386`).
- `windows-x86` (`win32`, `windows-i386`): Standalone 32-bit Windows PE32 Console `.exe` (`Machine = 0x014C`, `PE32 = 0x010B`, `ImageBase = 0x00400000`, 32-bit `kernel32.dll` IAT, >4 KB stack guard probe).
- `linux-arm32` (`arm32`, `armv7`): Native static ARMv7-A A32 Linux ELF32 (`EM_ARM = 40`, `EF_ARM_EABI_VER5 = 0x05000000`, `svc #0`, universal software `divmod`, verified live on `qemu-arm`).

## ESP32-S3 components

The full compiler emits freestanding GNU C for ESP-IDF. The
[ESP32-S3 benchmark](../../../bench/esp32s3/) has a complete project.
To generate just the Luma component, run the following from the repository root.

```sh
build/luma build --target esp32s3-c --release bench/esp32s3/main/audio.lm -o audio.c
```

Compile `audio.c` with the ESP32-S3 toolchain and call its exported function
from the application. ESP-IDF provides startup, drivers and the runtime. The
component uses the [portable subset](../../../tools/kernel/#what-luma-compiles)
with scalar integer and boolean interfaces. Signed 8-bit and 16-bit saturating
addition, subtraction and multiplication use Xtensa CLAMPS on the S3. Host
tests use the portable implementation. The direct `xtensa` and `esp32`
firmware targets still report `E0501`.
