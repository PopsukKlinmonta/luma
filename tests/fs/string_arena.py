"""Measure retained request strings independently of process RSS on Linux."""

from pathlib import Path
import platform
import subprocess
import sys
import tempfile

SOURCE = """
import * as fs from "fs";

function request(i: i64): str {
    return "request-" + i.toString();
}

function requestLength(i: i64): i64 {
    const text = request(i);
    return text.len();
}

function main() {
    let total = 0;
    WORKLOAD
}
"""
DIRECT = """
    for (const i of START..END) {
        const text = "request-" + i.toString();
        total += text.len();
    }
"""
BATCHED = """
    let start = 0;
    while (start < 10000000) {
        BEFORE
        LOOP
        AFTER
        start += 100000;
        println(total);
        if (fs.readLine() == null) { return; }
    }
"""
# A one-byte arena allocation takes one aligned slot. Test only addresses
# of live strings, without accessing freed memory or relying on an ELF layout.
# Keep this probe separate since unsafe blocks limit the escape analysis.
BEFORE = 'const first = "a".toUpper();'
AFTER = """
    const next = "b".toUpper();
    unsafe { println(addrOf(next[0]) - addrOf(first[0])); }
"""


def run(luma, root, target, mode):
    loop = DIRECT
    if mode == "scalar":
        loop = "for (const i of START..END) { total += requestLength(i); }"
    flat = mode == "flat"
    probe = mode == "cursor"
    if flat:
        body = loop.replace("START", "0").replace("END", "1000000")
        body += "println(total); if (fs.readLine() == null) { return; }"
    else:
        body = BATCHED.replace("LOOP", loop.replace("START", "start").replace("END", "start+100000"))
        body = body.replace("BEFORE", BEFORE if probe else "").replace("AFTER", AFTER if probe else "")
    src = root / "requests.lm"
    src.write_text(SOURCE.replace("WORKLOAD", body))
    exe = root / "requests"
    subprocess.run([luma, "build", "--target", target, "--single-core", "--release",
                    src, "-o", exe], check=True, stdout=subprocess.DEVNULL)
    samples = []
    expected_stride = 8 if target == "linux-arm64" else 16
    with subprocess.Popen([exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            for batch in range(1, 2 if flat else 101):
                if probe:
                    stride = int(proc.stdout.readline())
                    assert stride == expected_stride, (target, batch, stride)
                checksum = int(proc.stdout.readline())
                expected = 13888890 if flat else 1288890 + (batch - 1) * 1400000
                if batch > 10:
                    expected += (batch - 10) * 100000
                assert checksum == expected, (target, mode, batch, checksum, expected)
                info = Path(f"/proc/{proc.pid}/smaps_rollup").read_text()
                samples.append(int(info.split("Rss:")[1].split()[0]))
                if batch == 10:
                    assert checksum == 13888890
                proc.stdin.write(b"1\n")
                proc.stdin.flush()
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    # Ignore initial startup, allow normal fluctuations in resident pages.
    if not flat:
        assert checksum == 148888890
        assert max(samples[2:]) - min(samples[2:]) < 4096, (target, mode, samples)
    print(target, mode, checksum, f"RSS {min(samples)}..{max(samples)} KiB")


target = "linux-arm64" if platform.machine().lower() in ("aarch64", "arm64") else "x86_64"
with tempfile.TemporaryDirectory() as tmp:
    for mode in ("flat", "nested", "cursor", "scalar"):
        run(sys.argv[1], Path(tmp), target, mode)
