# Boot a Luma kernel in QEMU

This x86-64 example boots from a small BIOS disk image, writes
`Luma kernel ready` to the VGA screen and serial port and animates a yellow spinner
with timer interrupts. It runs without a host OS. The compiler's
`linux-kernel` target supplies a freestanding object file. No Linux
source or Linux module is involved.

On Linux x86-64, install GNU Make, GNU binutils, Python 3 and
`qemu-system-x86_64`. From the repository root, run

```sh
make
make -C examples/mini_os test
make -C examples/mini_os run
```

Close the QEMU window to exit. On a machine without a graphical display,
run `make -C examples/mini_os serial` and press Ctrl+A then X to quit.
The test boots ten images without a window. On a regular boot it checks
the BIOS memory map, the serial line, the character and color of each
VGA cell in the banner, visible cyan pixels, a reused page, an advancing
clock and all four spinner frames. The other nine images exercise the
failure paths described below.

## Follow the boot process

1. The BIOS loads [boot.s](boot.s) at `0x7c00`. Its first 512 bytes end
   in the boot signature `55 aa`. A disk read error prints `E`.
2. The stub reads 16 sectors into `0x7e00`. [image.ld](image.ld) checks
   that all loaded sections fit there. In real mode the stub asks the BIOS
   for the [E820 memory map](https://uefi.org/specs/ACPI/6.6/15_System_Address_Map_Interfaces.html).
   It stores up to 128 records at `0x5100`. Each record holds an eight-byte
   base, an eight-byte length, a four-byte type and four bytes of attributes.
   For a 20-byte reply it supplies the default attributes of 1. The count
   at `0x5008` stays zero if the map is missing or exceeds this limit.
3. Page tables at `0x1000`, `0x2000` and `0x3000` map the first 2 MiB
   to the same physical addresses. The stub enters 64-bit mode, sets the
   stack pointer to `0x70000`, clears BSS and installs 256 interrupt gates
   at `0x4000`. Interrupts stay disabled while Luma's `main` runs.
4. [pages.lm](src/pages.lm) manages sixteen 4 KiB frames from `0x40000`
   through `0x4ffff` using one bitmap. Before writing a frame, `poolUsable`
   requires a single enabled type 1 range covering the entire pool. Any
   overlapping reservation takes precedence, regardless of record order.
   The boot test fills the pool, checks
   exhaustion, rejects invalid and duplicate frees, then checks that a
   reused page is zeroed without changing its neighbors. It reserves a
   page for the clock and stores its address at `0x5000`.
5. [main.lm](src/main.lm) remaps the interrupt controllers, unmasks only
   IRQ0 and configures the interval timer for about 20 ticks a second.
   It writes each ASCII character to COM1 and to a two-byte text cell at
   `0xb8000`. The low byte holds the character and the high byte its color.
6. Once `main` returns, the boot stub enables interrupts and waits with
   `hlt`. Vector 32 saves the volatile integer registers and calls Luma's
   `onTick`. The handler increments the clock, updates the second text
   row every four ticks and acknowledges the interrupt. The stub returns
   with `iretq`.

## Read a failure on COM1

If the memory check fails, Luma prints `page pool unavailable`. The stub
prints `!` and halts whenever the clock page is missing. Six tests supply
bad maps: an empty map, a map with frame 8 reserved after or before a
usable range, a range with ACPI attribute bit 3 set, a disabled usable
range, and a usable range that ends inside the pool. The non-empty
tests read a marker back from frame 8 to check it survived.

CPU exceptions on vectors 0 through 31 call `onFault` and halt. The
serial line gives the vector, error code and saved instruction pointer
(`rip`). The stub supplies zero for exceptions without a hardware error
code. Page faults also include the offending address (`cr2`). Other
unexpected interrupts print `!` and halt.

After `make -C examples/mini_os test`, replay the page fault with

```sh
qemu-system-x86_64 -snapshot -drive format=raw,if=ide,file=examples/mini_os/build/test-PF.img \
    -boot c -no-reboot -display none -nic none -serial mon:stdio
```

Look for vector `0x0e` and `cr2=0x0000000000200000`. The test reads the
first byte beyond the 2 MiB identity mapping. Other images execute an
invalid instruction (`test-UD.img`) or load an invalid segment selector
(`test-GP.img`). The latter reports error code `0x18`. [boot_test.py](boot_test.py)
checks the instruction bytes at the reported `rip` for all three faults.

## Try a change

Change `0x0b00` in `main.lm` to `0x0a00` and run the test. The serial
check still passes. The cell assertion in [boot_test.py](boot_test.py)
fails because it expects 11 in each high byte and now reads 10. Run the
windowed example to see green text, then restore `0x0b00` and retest.

Use this image only in an emulator. It assumes a BIOS with extended disk
reads and a VGA adapter. The BIOS map guards only the fixed pool. The
bootstrap still assumes low memory for its tables, stack and image.
The kernel keeps its initial page tables and has no alternate exception
stack. Only the idle loop can be interrupted by the timer. To
schedule other code, first handle full CPU context, stack ownership and
floating-point state. The example has no scheduler or userspace.
