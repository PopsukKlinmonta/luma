"""Check Linux ARM64 ELF segment alignment for 4 KiB, 16 KiB, and 64 KiB page sizes.

After make and make bootstrap, run tests/cli/arm64_pages.py with Python 3.
On a native Linux ARM64 host, also execute the built binaries and compare output.
"""
import argparse
from pathlib import Path
import platform
import struct
import subprocess
import sys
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
    native_arm64 = sys.platform == "linux" and platform.machine().lower() in ("arm64", "aarch64")
    for name in ("hello", "collections_and_strings", "fs_os_demo"):
        source = EXAMPLES / (name + ".lm")
        expected = None
        if native_arm64:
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
                if native_arm64:
                    actual = subprocess.check_output([out], cwd=root, timeout=15)
                    assert actual == expected, (out, actual, expected)
    mode_note = "layout + native execution" if native_arm64 else "layout only"
    print(f"PASS ARM64 4/16/64 KiB page checks ({mode_note})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    parser.add_argument("--selfhost", type=Path, default=ROOT / "build/luma-selfhost")
    args = parser.parse_args()
    args.luma = args.luma.resolve()
    args.selfhost = args.selfhost.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        build(args, Path(tmp))


if __name__ == "__main__":
    main()
