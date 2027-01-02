#!/usr/bin/env python3
"""A boot sector prints more than one line.

The print routine ended in a 32-bit return when the compiler was built on macOS, so the second line never
came. Verify the 512-byte boot sector layout, signature, and 16-bit return sequence.

Usage: boot_sector.py COMPILER
"""
import subprocess
import sys
import tempfile
from pathlib import Path


def main():
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="luma-boot-") as d:
        src, out = Path(d, "t.lm"), Path(d, "t.img")
        src.write_text('function main() { println("first"); println("second"); println("third"); }\n')
        r = subprocess.run([compiler, "build", str(src), "-o", str(out), "--target", "mbr"], capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"boot_sector: does not compile\n{r.stdout}{r.stderr}")
        image = out.read_bytes()
        if len(image) != 512 or image[510:] != b"\x55\xaa":
            sys.exit("boot_sector: not a boot sector")
        # out dx, al ; jmp to the start of the loop ; ret
        if b"\xee\xeb\xef\xc3" not in image:
            sys.exit("boot_sector: FAIL the print routine does not end in a 16-bit return")
        print("boot_sector: PASS")


if __name__ == "__main__":
    main()
