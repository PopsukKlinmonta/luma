"""Boot disposable QEMU images and check the normal and fatal paths."""

from contextlib import contextmanager
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time

BANNER = b"Luma kernel ready"


def command(proc, name, **args):
    message = {"execute": name, "arguments": args}
    proc.stdin.write(json.dumps(message) + "\n")
    proc.stdin.flush()
    while True:
        reply = json.loads(proc.stdout.readline())
        if "event" not in reply:
            assert "return" in reply, reply
            return


def check_clock(proc, root):
    data = root / "memory"

    def read(address, size):
        command(proc, "pmemsave", val=address, size=size, filename=str(data))
        return data.read_bytes()

    count = int.from_bytes(read(0x5008, 8), "little")
    assert 1 <= count <= 128
    ranges = list(struct.iter_unpack("<QQII", read(0x5100, 24 * count)))
    covering = False
    for start, size, kind, flags in ranges:
        end = start + size
        if size and flags & 1 and start < 0x50000 and end > 0x40000:
            assert kind == 1 and not flags & 8, ranges
            if start <= 0x40000 and end >= 0x50000:
                covering = True
    assert covering, ranges
    assert int.from_bytes(read(0x5000, 8), "little") == 0x40000
    # The allocator checked reuse of frame 8, then gave frame 0 to the timer.
    assert read(0x48000, 4096) == bytes(4096)
    frames = b"|/-\\"
    seen = set()
    last = 0
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        # Sample on both sides of the VGA read in case IRQ0 fires during it.
        ticks = int.from_bytes(read(0x40000, 8), "little")
        assert ticks >= last
        last = ticks
        cell = read(0xb80a0, 2)
        if ticks and ticks == int.from_bytes(read(0x40000, 8), "little"):
            expected = frames[(ticks >> 2) & 3]
            if cell == bytes([expected, 14]):
                seen.add(expected)
                if len(seen) == len(frames):
                    return
        time.sleep(0.03)
    raise AssertionError(("timer stalled or incorrect VGA frames", last, seen))


@contextmanager
def boot(qemu, image, root, lines=1):
    serial = root / (Path(image).name + ".serial")
    with subprocess.Popen([qemu, "-snapshot", "-drive", f"format=raw,if=ide,file={image}",
                           "-boot", "c", "-no-reboot", "-display", "none", "-nic", "none",
                           "-serial", f"file:{serial}", "-qmp", "stdio"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        try:
            assert "QMP" in json.loads(proc.stdout.readline())
            command(proc, "qmp_capabilities")
            deadline = time.monotonic() + 10
            while proc.poll() is None and time.monotonic() < deadline:
                output = serial.read_bytes() if serial.exists() else b""
                if output.endswith(b"!") or output.count(b"\n") >= lines:
                    break
                time.sleep(0.05)
            else:
                raise AssertionError((image, proc.poll(), serial.read_bytes() if serial.exists() else None))
            yield proc, serial
            command(proc, "quit")
            assert proc.wait(timeout=3) == 0
        finally:
            if proc.poll() is None:
                proc.kill()


def check(qemu, image, root):
    cells = root / "cells"
    screen = root / "screen.ppm"
    with boot(qemu, image, root) as (proc, serial):
        assert serial.read_bytes() == BANNER + b"\r\n", serial.read_bytes()
        command(proc, "pmemsave", val=0xb8000, size=len(BANNER) * 2, filename=str(cells))
        assert cells.read_bytes() == b"".join(bytes([ch, 11]) for ch in BANNER)
        command(proc, "screendump", filename=str(screen))
        fmt, geometry, depth, pixels = screen.read_bytes().split(b"\n", 3)
        width, height = map(int, geometry.split())
        assert fmt == b"P6" and depth == b"255" and len(pixels) == width * height * 3
        # The bright cyan message occupies the first of 25 text rows.
        row = pixels[:width * (height // 25) * 3]
        assert any(g > r and b > r for r, g, b in zip(row[::3], row[1::3], row[2::3]))
        check_clock(proc, root)
        assert serial.read_bytes() == BANNER + b"\r\n", serial.read_bytes()


def check_rejected(qemu, image, root, reserved):
    with boot(qemu, image, root, lines=2) as (proc, serial):
        assert serial.read_bytes() == b"page pool unavailable\r\n!", serial.read_bytes()
        memory = root / "memory"
        command(proc, "pmemsave", val=0x5000, size=8, filename=str(memory))
        assert memory.read_bytes() == bytes(8)
        if reserved:
            command(proc, "pmemsave", val=0x48000, size=8, filename=str(memory))
            assert int.from_bytes(memory.read_bytes(), "little") == 0x1234


def check_fault(qemu, image, root, vector, code, opcode, cr2=None):
    with boot(qemu, image, root, lines=2) as (_, serial):
        output = serial.read_bytes()
        prefix = BANNER + f"\r\nfault vector=0x{vector:02x} code=0x{code:016x} rip=0x".encode()
        suffix = b"" if cr2 is None else f" cr2=0x{cr2:016x}".encode()
        assert output.startswith(prefix), output
        rip = int(output[len(prefix):len(prefix) + 16], 16)
        assert output == prefix + f"{rip:016x}".encode() + suffix + b"\r\n", output
        assert 0x7e00 <= rip < 0x9e00, output
        assert Path(image).read_bytes().startswith(bytes.fromhex(opcode), rip - 0x7c00), output


if __name__ == "__main__":
    if not __debug__:
        sys.exit("The boot tests require Python assertions")
    qemu, image, *tests = sys.argv[1:]
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        check(qemu, image, root)
        if tests:
            empty, reserved, reserved_first, attr_bit3, disabled, partial, ud, gp, pf = tests
            check_rejected(qemu, empty, root, False)
            check_rejected(qemu, reserved, root, True)
            check_rejected(qemu, reserved_first, root, True)
            check_rejected(qemu, attr_bit3, root, True)
            check_rejected(qemu, disabled, root, True)
            check_rejected(qemu, partial, root, True)
            check_fault(qemu, ud, root, 6, 0, "0f 0b")
            check_fault(qemu, gp, root, 13, 0x18, "8e c0")
            check_fault(qemu, pf, root, 14, 0, "48 8b 04 25 00 00 20 00", 0x200000)
