#!/usr/bin/env python3
"""Compile a freestanding Luma component and audit its relocatable object."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import NamedTuple


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EXAMPLE = ROOT / "examples/linux_component/component.lm"
COMMON = (
    "-std=gnu11 -O2 -Werror -ffreestanding -nostdinc -fno-pic -fno-PIE "
    "-fno-stack-protector -fno-strict-aliasing -fno-asynchronous-unwind-tables "
    "-fno-unwind-tables"
)
CLANG_FLAGS = ["-fno-vectorize", "-fno-slp-vectorize"]


class Target(NamedTuple):
    triple: str
    machine: int
    bits: int
    order: str
    flags: str
    format: str = "ELF"


# Each profile picks one ABI from arch/*/Makefile. A real kernel gets its flags
# from Kbuild.
X86 = "-mno-sse -mno-sse2 -mno-mmx -mno-avx -mno-3dnow -mno-sse4a"
ARM = "-march=armv7-a -marm -mabi=aapcs-linux -msoft-float -mno-unaligned-access"
RV = "-mcmodel=medany -mno-relax -mno-save-restore"
MIPS = "-G0 -mno-abicalls -msoft-float"
PPC = "-msoft-float -mno-altivec -mno-vsx -mno-mma"
CLANG_TARGETS = {
    "x86_64": Target("x86_64-linux-gnu", 62, 64, "little",
                     X86 + " -march=x86-64 -mno-80387 -mno-red-zone -mcmodel=kernel -mstack-alignment=8"),
    "i386": Target("i386-linux-gnu", 3, 32, "little",
                   X86 + " -march=i686 -msoft-float -mregparm=3 -freg-struct-return -mstack-alignment=4"),
    "arm": Target("arm-linux-gnueabi", 40, 32, "little", ARM),
    "armeb": Target("armeb-linux-gnueabi", 40, 32, "big", ARM),
    "aarch64": Target("aarch64-linux-gnu", 183, 64, "little", "-mgeneral-regs-only"),
    "aarch64_be": Target("aarch64_be-linux-gnu", 183, 64, "big", "-mgeneral-regs-only"),
    "riscv32": Target("riscv32-linux-gnu", 243, 32, "little", RV + " -march=rv32ima -mabi=ilp32"),
    "riscv64": Target("riscv64-linux-gnu", 243, 64, "little", RV + " -march=rv64ima -mabi=lp64"),
    "loongarch32": Target("loongarch32-linux-gnusf", 258, 32, "little",
                          "-march=la32v1.0 -mabi=ilp32s -msoft-float -mno-relax"),
    "loongarch64": Target("loongarch64-linux-gnusf", 258, 64, "little",
                          "-march=loongarch64 -mabi=lp64s -msoft-float -mno-relax"),
    "mips": Target("mips-linux-gnu", 8, 32, "big", MIPS + " -march=mips32r2 -mabi=32"),
    "mipsel": Target("mipsel-linux-gnu", 8, 32, "little", MIPS + " -march=mips32r2 -mabi=32"),
    "mips64": Target("mips64-linux-gnuabi64", 8, 64, "big", MIPS + " -march=mips64r2 -mabi=64"),
    "mips64el": Target("mips64el-linux-gnuabi64", 8, 64, "little",
                       MIPS + " -march=mips64r2 -mabi=64"),
    "ppc": Target("powerpc-linux-gnu", 20, 32, "big", PPC + " -mcpu=powerpc"),
    "ppc64": Target("powerpc64-linux-gnu", 21, 64, "big", PPC + " -mcpu=power8 -mabi=elfv2"),
    "ppc64le": Target("powerpc64le-linux-gnu", 21, 64, "little",
                      PPC + " -mcpu=power8 -mabi=elfv2"),
    "s390x": Target("s390x-linux-gnu", 22, 64, "big", "-march=z10 -mpacked-stack -mbackchain -msoft-float"),
    "hexagon": Target("hexagon-linux-musl", 164, 32, "little",
                      "-mv68 -G0 -fno-short-enums -mlong-calls -ffixed-r19"),
    "sparc": Target("sparc-linux-gnu", 2, 32, "big", "-mcpu=v8 -mno-fpu"),
    "sparc64": Target("sparc64-linux-gnu", 43, 64, "big", "-mcpu=ultrasparc -mcmodel=medlow -mno-fpu"),
    "windows-i386": Target("i386-pc-windows-msvc", 0x14C, 32, "little", X86, format="COFF"),
    "windows-x86_64": Target("x86_64-pc-windows-msvc", 0x8664, 64, "little", X86, format="COFF"),
    "windows-arm": Target("armv7-pc-windows-msvc", 0x1C4, 32, "little", "-mfpu=none", format="COFF"),
    "windows-arm64": Target("aarch64-pc-windows-msvc", 0xAA64, 64, "little",
                            "-mgeneral-regs-only", format="COFF"),
    "macos-x86_64": Target("x86_64-apple-macos11", 0x1000007, 64, "little", X86, format="Mach-O"),
    "macos-arm64": Target("arm64-apple-macos11", 0x100000C, 64, "little",
                          "-mgeneral-regs-only", format="Mach-O"),
    "wasm32": Target("wasm32-unknown-unknown", 0, 32, "little", "-mno-simd128", format="Wasm"),
    "wasm64": Target("wasm64-unknown-unknown", 0, 64, "little", "-mno-simd128", format="Wasm"),
}

# kernel.org's nolibc toolchains, selected by the Linux architecture name.
GCC_TARGETS = {
    "alpha": Target("alpha-linux", 0x9026, 64, "little",
                    "-mcpu=ev56 -mtune=ev6 -mno-fp-regs -ffixed-8 -Wa,-mev6"),
    "arc": Target("arc-linux", 195, 32, "little",
                  "-mcpu=hs38 -mmedium-calls -mswape -mno-unaligned-access -mno-sdata"),
    "csky": Target("csky-linux", 252, 32, "little",
                   "-mcpu=ck810 -Wa,-mcpu=ck810 -msoft-float -mdiv -mno-stack-size -mlittle-endian"),
    "m68k": Target("m68k-linux", 4, 32, "big", "-m68040 -ffixed-a2 -msoft-float"),
    "microblaze": Target("microblaze-linux", 189, 32, "big", "-mcpu=v7.10.d -mbig-endian"),
    "nios2": Target("nios2-linux", 113, 32, "little", "-march=r1 -mno-hw-mul -mno-hw-div"),
    "openrisc": Target("or1k-linux", 92, 32, "big", "-msfimm -mshftimm -msoft-mul -msoft-div"),
    "parisc": Target("hppa-linux", 15, 32, "big",
                     "-march=1.1 -mno-space-regs -mfast-indirect-calls -mdisable-fpregs -mlong-calls"),
    "sh": Target("sh4-linux", 42, 32, "little", "-m4-nofpu -ml -mno-fdpic"),
    "xtensa": Target("xtensa-linux", 94, 32, "big",
                     "-mlongcalls -mtext-section-literals -mforce-no-pic -mabi=call0"),
}
TARGETS = {**CLANG_TARGETS, **GCC_TARGETS}


def audit(path, target, export=None, imports=()):
    with path.open("rb") as obj:
        header = obj.read(20)
    if target.format != "ELF":
        # Check the file type and CPU rather than accepting a host object.
        if target.format == "Wasm":
            # Clang stores memory width in the target_features custom section.
            data = path.read_bytes()
            valid = (header[:8] == b"\0asm\x01\0\0\0" and b"\x07linking" in data and
                     b"\x0ftarget_features" in data and (b"+\x08memory64" in data) == (target.bits == 64))
        elif target.format == "COFF":
            valid = (len(header) == 20 and int.from_bytes(header[:2], "little") == target.machine
                     and header[16:18] == b"\0\0")  # No PE optional header
        else:
            valid = (header[:4] == b"\xcf\xfa\xed\xfe" and
                     int.from_bytes(header[4:8], "little") == target.machine and
                     int.from_bytes(header[12:16], "little") == 1)  # MH_OBJECT
        if not valid:
            raise ValueError(f"expected a {target.triple} {target.format} object")
        return
    order = target.order
    if (header[:4] != b"\x7fELF" or len(header) != 20 or
            header[4] != target.bits // 32 or header[5] != (1 if order == "little" else 2) or
            int.from_bytes(header[16:18], order) != 1 or
            int.from_bytes(header[18:20], order) != target.machine):
        raise ValueError(f"expected a {target.bits}-bit {order}-endian {target.triple} ELF object")
    if export is None:
        return
    env = dict(os.environ, LC_ALL="C")
    symbols = subprocess.check_output(["readelf", "-Ws", path], text=True, env=env)
    undefined, functions = set(), set()
    for row in symbols.splitlines():
        fields = row.split()
        if len(fields) < 8 or not fields[0].endswith(":"):
            continue
        if fields[-2] == "UND":
            undefined.add(fields[-1])
        elif fields[3:5] == ["FUNC", "GLOBAL"]:
            functions.add(fields[-1])
    if target.machine == 21:
        undefined.discard(".TOC.")  # PowerPC64 linker-defined table of contents
    if functions != {export} or undefined != set(imports):
        raise ValueError(f"{path.name}: unexpected exports {functions} or imports {undefined}")
    if imports:
        relocations = subprocess.check_output(["readelf", "-Wr", path], text=True, env=env)
        if not set(imports).issubset(relocations.split()):
            raise ValueError(f"{path.name}: missing callback relocation")


def build(args, directory, source, arrays, name):
    target = TARGETS[name]
    if name in GCC_TARGETS:
        prefix = args.gcc_directory / target.triple / "bin" / target.triple
        cc = [f"{prefix}-gcc", "-fno-tree-vectorize"]
    else:
        cc = [args.clang, "--target=" + target.triple, *CLANG_FLAGS]
    cc.extend(COMMON.split() + target.flags.split())
    obj = directory / (name + ".o")
    subprocess.run([*cc, "-c", source, "-o", obj], check=True)
    if args.source:
        audit(obj, target)
    else:
        audit(obj, target, "accountBytes", ("recordTotal",))
    if arrays:
        slots = directory / (name + "-arrays.o")
        subprocess.run([*cc, "-c", arrays, "-o", slots], check=True)
        audit(slots, target, "slotValue")
    if args.output:
        shutil.copyfile(obj, args.output)
    print(f"PASS {name} {target.format}{target.bits} {target.order}-endian object")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", default=ROOT / "build/luma")
    parser.add_argument("--clang", default="clang")
    parser.add_argument("--gcc-directory", type=Path,
                        help="also check GCC targets in a kernel.org gcc-*-nolibc directory")
    parser.add_argument("--list", action="store_true", help="show the target profiles and test coverage")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--target", action="append", choices=TARGETS, help="repeat to select profiles")
    selection.add_argument("--triple", help="build for a custom Clang target without a profile audit")
    parser.add_argument("--cflag", action="append", default=[], help="repeat --cflag=-... with --triple")
    parser.add_argument("--source", type=Path, help="build your own .lm file for one profile")
    parser.add_argument("-o", "--output", type=Path, help="save the relocatable object")
    args = parser.parse_args()
    if args.list:
        for name, profile in TARGETS.items():
            compiler = "GCC" if name in GCC_TARGETS else "Clang"
            print(f"{name:16} {profile.triple:26} {compiler:7} {profile.format:7} object")
        return 0
    if args.cflag and not args.triple:
        parser.error("--cflag requires --triple")
    if args.triple and not args.output:
        parser.error("--triple requires -o")
    if args.source and not args.output:
        parser.error("--source requires -o")
    if args.output and not args.triple and len(args.target or []) != 1:
        parser.error("-o requires exactly one --target")
    source_path = args.source or EXAMPLE
    if args.output and (args.output.resolve() == source_path.resolve() or
                        (args.output.exists() and args.output.samefile(source_path))):
        parser.error("input and output paths must differ")
    defaults = TARGETS if args.gcc_directory else CLANG_TARGETS
    names = args.target or list(defaults)
    if not args.gcc_directory and any(name in GCC_TARGETS for name in names):
        parser.error("GCC profiles require --gcc-directory")
    with tempfile.TemporaryDirectory(prefix="luma-kernel-") as temp:
        directory = Path(temp)
        source = directory / "component.c"
        subprocess.run([args.luma, "build", "--target", "linux-kernel-c", "--release",
                        args.source or EXAMPLE, "-o", source], check=True)
        if args.triple:
            obj = directory / "custom.o"
            subprocess.run([args.clang, "--target=" + args.triple, *COMMON.split(), *CLANG_FLAGS, *args.cflag,
                            "-c", source, "-o", obj], check=True)
            shutil.copyfile(obj, args.output)
            print(f"Built {args.output} for {args.triple} without a profile audit")
            return 0
        # Keep user-supplied sources and saved component objects independent
        # of the extra test fixture.
        arrays = None
        if not args.output:
            arrays = directory / "arrays.c"
            subprocess.run([args.luma, "build", "--target", "linux-kernel-c", "--release",
                            HERE / "arrays.lm", "-o", arrays], check=True)
        failed = []
        for name in names:
            try:
                build(args, directory, source, arrays, name)
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                failed.append(name)
                print(f"FAIL {name} {error}", file=sys.stderr)
        print(f"{len(names) - len(failed)} passed, {len(failed)} failed")
        return int(bool(failed))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
