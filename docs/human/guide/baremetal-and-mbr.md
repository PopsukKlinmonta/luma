# Boot sectors, firmware and kernels

A BIOS boot sector has to fit in 512 bytes, including its boot signature. The `mbr` target builds the entire sector from a Luma file. Other targets produce UEFI applications, kernel objects and Cortex-M firmware.

## Build a BIOS boot sector

```ts
@target("mbr")
@singleCore

function main() {
    println("Luma MBR booted!");
    println("Running in 16-bit real mode.");
}
```

Save the example as `boot.lm` and compile it from the repository root.

```bash
./build/luma build --target mbr boot.lm -o boot.bin
ls -l boot.bin   # 512 bytes
```

Boot the image in QEMU.

```bash
qemu-system-x86_64 -drive format=raw,file=boot.bin
```

## Building a Bootable UEFI Application (`.efi` — x86_64 & AArch64)

```ts
@target("uefi")
@singleCore

import * as uefi from "uefi";

function main() {
    uefi.setWatchdog(0);
    println("Hello UEFI from Luma!");
    print("Arch: "); println(uefi.arch());
    print("Firmware: "); println(uefi.vendor());
    print("UEFI: "); print(uefi.specMajor()); print("."); println(uefi.specMinor());
    print("RAM: "); print(uefi.memoryBytes() / (1024 * 1024)); println(" MB");
    println("Press any key to shut down...");
    uefi.waitKey();
    uefi.shutdown();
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

Unlike the print-only 16-bit MBR target, `--target uefi` and `--target uefi-arm64` (`uefi-aarch64`) run full Luma programs — functions, loops, arrays, slices, integer & `f64` arithmetic, strings, heap collections (`Vec<T>`, `Map<K, V>`, `Set<T>`, `StringBuilder`, `str.split` backed by `BootServices->AllocatePool`/`FreePool`), pure stdlib modules (`math`, `json`, `regex`, `path`, `encoding`, `crypto` hashing/HMAC, `rand` PRNG), overflow/bounds checks, `panic`, `memRead`/`memWrite`, and inline `asm`. `print`/`println` write through `SystemTable->ConOut->OutputString` (converting UTF-8 to UTF-16LE and expanding `\n` to `\r\n`). Characters above U+FFFF print as `?`, and the display of other characters depends on the firmware font. Runtime traps print the error and return `EFI_ABORTED` cleanly (or shut down via `RuntimeServices->ResetSystem` after `exitBootServices`).

The built-in `"uefi"` module (`import * as uefi from "uefi";`) provides 61 bootloader & firmware functions identically on both `x86_64` and `AArch64`:

| Category | Functions |
| --- | --- |
| System info | `arch()`, `vendor()`, `specMajor()`, `specMinor()`, `firmwareRev()`, `memoryBytes()` (total RAM known to the firmware, including runtime services and ACPI NVS), `setWatchdog(seconds)` |
| Console & input | `clear()`, `setColor(fg, bg)`, `setCursor(col, row)`, `enableCursor(visible)`, `consoleCols()`, `consoleRows()`, `readKey()`, `waitKey()` (`-1` on console error) |
| Timer & power | `sleepMs(ms)`, `reboot()`, `shutdown()` |
| ESP filesystem & boot | `fileExists(path)`, `fileSize(path)`, `readFile(path)` (`str?`), `writeFile(path, content)`, `removeFile(path)`, `mkdir(path)`, `listDir(path)` (`Vec<str>`), `readFileBytes(path, buf)`, `readFileBytesAt(path, offset, buf)`, `writeFileBytes(path, buf, len)`, `cmdline()`, `bootImage(path, cmdline)` |
| GOP graphics | `gopWidth()`, `gopHeight()`, `gopStride()`, `gopPixelFormat()`, `gopSize()`, `gopModeCount()`, `gopMode()`, `gopModeWidth(mode)`, `gopModeHeight(mode)`, `gopSetMode(mode)`, `gopFillRect(x, y, w, h, rgb)` |
| NVRAM & Secure Boot | `getVar(name)` (`str?`), `setVar(name, value)`, `deleteVar(name)`, `secureBoot()` |
| RTC clock | `time(out)` (atomic 6-field read), `timeYear()`, `timeMonth()`, `timeDay()`, `timeHour()`, `timeMinute()`, `timeSecond()` |
| Low-level (`unsafe`) | `systemTable()`, `imageHandle()`, `configTable(guidLo, guidHi)`, `gopFramebuffer()`, `allocatePages(pages)`, `freePages(addr, pages)`, `exitBootServices()`, `exitBootServicesMap(out)`, `locateProtocol(guidLo, guidHi)` |

Note: `readFileBytes(path, buf)` reads at most `buf.len()` bytes; compare against `fileSize(path)` or loop with `readFileBytesAt(path, offset, buf)` for larger files. After `exitBootServices()` or `exitBootServicesMap(out)` succeeds, Boot Services (console, GOP, ESP FS, page allocation, heap growth) are unavailable; only Runtime Services (`shutdown`, `reboot`, `time*`, NVRAM), `memRead*`/`memWrite*`, inline `asm`, and x86 `inb`/`outb` remain valid.

Or scaffold a project directly:
```bash
./build/luma new my_bootloader --template mbr
./build/luma new my_uefi --template uefi
./build/luma new my_kernel --template kernel
./build/luma new my_pico --template embedded
```

The kernel template defaults to a native x86-64 object. For a component
that needs to run on several Linux architectures, export a function with
`export "C"` and let Kbuild compile it for the selected kernel. From the
repository root, try the [accounting example](../../../examples/linux_component/).

```sh
./build/luma build --target linux-kernel-c examples/linux_component/component.lm -o component.c
```

The [cross-compilation guide](../../../tools/kernel/) covers the supported
language features, compiler flags and tests. The embedded template builds
RP2040 firmware.
