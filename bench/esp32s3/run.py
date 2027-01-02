"""Load the benchmark into ESP32-S3 RAM and summarize the device's cycle counts."""

import argparse
from pathlib import Path
import statistics
import subprocess
import sys
import time

import serial


def capture(port, image):
    subprocess.run(
        [sys.executable, "-m", "esptool", "--chip", "esp32s3", "--port", port,
         "--before", "usb_reset", "--no-stub", "load_ram", str(image)],
        check=True, timeout=60, stdout=subprocess.DEVNULL,
    )
    # Signal a connected terminal with DTR and leave reset (RTS) inactive.
    with serial.Serial(port=None, baudrate=115200, timeout=0.25) as device:
        device.dtr = True
        device.rts = False
        device.port = port
        device.open()
        deadline = time.monotonic() + 15
        buffer = bytearray()
        while time.monotonic() < deadline:
            buffer.extend(device.read(1024))
            if b"MISMATCH" in buffer:
                idx = buffer.find(b"MISMATCH")
                line_deadline = min(deadline, time.monotonic() + 1.0)
                while b"\n" not in buffer[idx:] and time.monotonic() < line_deadline:
                    chunk = device.read(1024)
                    if chunk:
                        buffer.extend(chunk)
                line_end = buffer.find(b"\n", idx)
                line_bytes = buffer[idx:] if line_end < 0 else buffer[idx:line_end]
                detail = line_bytes.decode("utf-8", errors="replace").strip()
                raise RuntimeError(f"device correctness check failed: {detail}")
            if b"LUMA_S3_OK" in buffer:
                start = buffer.find(b"LUMA_S3 samples=")
                if start < 0:
                    raise RuntimeError("missing benchmark header")
                return bytes(buffer[start:buffer.index(b"LUMA_S3_OK")]).decode().splitlines()
    if buffer:
        tail = bytes(buffer[-2048:]).decode("utf-8", errors="replace").strip()
        if tail:
            raise TimeoutError(
                f"no complete benchmark on the USB Serial/JTAG console; device output:\n{tail}"
            )
    raise TimeoutError("no complete benchmark on the USB Serial/JTAG console")


def summarize(lines):
    fields = dict(item.split("=") for item in lines[0].split()[1:])
    size, trials = int(fields["samples"]), int(fields["trials"])
    if size != 2048 or trials != 35:
        raise ValueError("unexpected workload")
    if fields.get("checksum") != "500000":
        raise ValueError("unexpected signal checksum")
    medians = {}
    for line in lines[1:]:
        record, name, *values = line.split()
        if record != "cycles" or len(values) != trials or name in medians:
            raise ValueError("invalid timing record")
        medians[name] = statistics.median(map(int, values)) / size
    if set(medians) != {"luma_s3", "luma_portable", "c_clamp", "c_overflow", "c_asm"}:
        raise ValueError("missing comparison")
    print(*lines, sep="\n")
    print("LUMA_S3_OK")
    for name, cycles in medians.items():
        print(f"{name:16s} {cycles:8.3f} median cycles/sample")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", required=True, help="ESP32-S3 USB Serial/JTAG port")
    parser.add_argument("image", type=Path, help="RAM-only luma_s3.bin from this project")
    args = parser.parse_args()
    summarize(capture(args.port, args.image.resolve(strict=True)))
