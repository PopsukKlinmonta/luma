"""Check Linux ARM64 ELF layout and optionally boot the same files on three kernels.

After make and make bootstrap, run tests/cli/arm64_pages.py with Python 3.
For the boot test add --busybox /path/to/static-arm64-busybox and
--kernels Image-4k Image-16k Image-64k. It needs cpio and qemu-system-aarch64.
Add --hosts /path/to/arm64-luma /path/to/arm64-luma-selfhost to check
that each ARM64 compiler can also build and run hello on every kernel.

Kernel images are standard Linux arm64 defconfig builds compiled with
CONFIG_ARM64_4K_PAGES, CONFIG_ARM64_16K_PAGES, and CONFIG_ARM64_64K_PAGES
respectively (plus CONFIG_BLK_DEV_INITRD and CONFIG_SERIAL_AMBA_PL011), and
busybox is a statically linked linux-arm64 binary (e.g. from Debian/Ubuntu
busybox-static:arm64 or upstream busybox defconfig + CONFIG_STATIC=y).
"""
import argparse
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "examples/scripts"
PAGES = (4096, 16384, 65536)


def check_layout(binary, needs_bss):
    data = binary.read_bytes()
    assert data[:6] == b"\x7fELF\x02\x01" and struct.unpack_from("<H", data, 18)[0] == 183, binary
    phoff, = struct.unpack_from("<Q", data, 32)
    size, count = struct.unpack_from("<HH", data, 54)
    assert count == (2 if needs_bss else 1), (binary, count)
    end = 0
    for index in range(count):
        kind, flags, offset, addr, _, filesz, memsz, align = struct.unpack_from(
            "<IIQQQQQQ", data, phoff + index * size)
        assert kind == 1 and flags == (5 if index == 0 else 6), (binary, index)
        assert align == max(PAGES) and offset == 0, (binary, index, align, offset)
        for page in PAGES:
            assert addr % page == 0 and addr >= end, (binary, page, index, addr, end)
        if index == 0:
            assert filesz == memsz == len(data), binary
        else:
            assert filesz == 0 and memsz > 0, binary
        end = addr + memsz


def build(args, root):
    (root / "programs").mkdir()
    (root / "expected").mkdir()
    runner = shutil.which("qemu-aarch64")
    for name in ("hello", "collections_and_strings", "fs_os_demo"):
        source = EXAMPLES / (name + ".lm")
        # Compare ARM64 output against the native example, including all file operations.
        expected = subprocess.check_output([args.luma, source], cwd=root, timeout=15)
        for tag, compiler in (("asm", args.luma), ("self", args.selfhost)):
            if tag == "self" and name != "hello":
                continue
            for mode, options in (("debug", []), ("release", ["--release"])):
                out = root / "programs" / f"{name}-{tag}-{mode}"
                subprocess.run([compiler, "build", "--target", "linux-arm64", *options, source, "-o", out],
                               check=True, timeout=15, stdout=subprocess.DEVNULL)
                check_layout(out, tag == "self" or name != "hello")
                (root / "expected" / out.name).write_bytes(expected)
                if runner:
                    actual = subprocess.check_output([runner, out], cwd=root, timeout=15)
                    assert actual == expected, (out, actual, expected)


INIT = """#!/bin/sh
set -e
export PATH=/bin
busybox mount -t proc proc /proc
busybox mount -t devtmpfs devtmpfs /dev
busybox grep -m1 KernelPageSize /proc/self/smaps
for exe in /programs/*; do
    echo "Running $exe"
    "$exe" > /actual
    busybox cmp "/expected/${exe##*/}" /actual
done
if [ -d /hosts ]; then
    for compiler in /hosts/*; do
        echo "Building with $compiler"
        "$compiler" build --release /hello.lm -o /hello
        /hello > /actual
        busybox cmp /expected/hello-asm-release /actual
    done
fi
echo ARM64_OK
busybox poweroff -f
"""


def boot(args, root):
    for name in ("bin", "dev", "proc", "tmp"):
        (root / name).mkdir()
    shutil.copy(args.busybox, root / "bin/busybox")
    (root / "bin/sh").symlink_to("busybox")
    if args.hosts:
        (root / "hosts").mkdir()
        shutil.copy(EXAMPLES / "hello.lm", root)
        for i, compiler in enumerate(args.hosts):
            shutil.copy(compiler, root / "hosts" / str(i))
    (root / "init").write_text(INIT)
    (root / "init").chmod(0o755)
    files = "".join(f"{p.relative_to(root)}\n" for p in sorted(root.rglob("*")))
    initrd = root / "initrd"
    with initrd.open("wb") as image:
        subprocess.run(["cpio", "-o", "-H", "newc", "--owner=0:0"], cwd=root,
                       input=files.encode(), stdout=image, check=True)
    for kernel, page in zip(args.kernels, PAGES):
        log = subprocess.check_output([
            "qemu-system-aarch64", "-M", "virt", "-cpu", "max", "-m", "2048",
            "-kernel", kernel, "-initrd", initrd, "-append",
            "console=ttyAMA0 rdinit=/init loglevel=3 panic=1", "-nic", "none",
            "-nographic", "-no-reboot"], timeout=90, text=True)
        size = re.search(r"KernelPageSize:\s+(\d+) kB", log)
        assert size and int(size[1]) * 1024 == page and "ARM64_OK" in log.splitlines(), log
        print(f"PASS {kernel} ({page // 1024} KiB pages)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    parser.add_argument("--selfhost", type=Path, default=ROOT / "build/luma-selfhost")
    parser.add_argument("--kernels", type=Path, nargs=3)
    parser.add_argument("--busybox", type=Path)
    parser.add_argument("--hosts", type=Path, nargs=2)
    args = parser.parse_args()
    if bool(args.kernels) != bool(args.busybox) or (args.hosts and not args.kernels):
        parser.error("boot tests require --kernels and --busybox together")
    args.luma = args.luma.resolve()
    args.selfhost = args.selfhost.resolve()
    if args.kernels:
        args.kernels = [k.resolve() for k in args.kernels]
        args.busybox = args.busybox.resolve()
    if args.hosts:
        args.hosts = [h.resolve() for h in args.hosts]
    with tempfile.TemporaryDirectory() as tmp:
        build(args, Path(tmp))
        if args.kernels:
            boot(args, Path(tmp))
        else:
            print("SKIP ARM64 4/16/64 KiB kernel boot test (pass --kernels and --busybox to run)")


if __name__ == "__main__":
    main()
