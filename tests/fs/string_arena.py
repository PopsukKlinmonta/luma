"""Measure retained request strings independently of process RSS on Linux."""

from pathlib import Path
import shutil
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
TRIM = """
    for (const i of START..END) {
        const text = s.trimStart();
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


def run(luma, root, target, runner, mode):
    loop = DIRECT
    if mode == "scalar":
        loop = "for (const i of START..END) { total += requestLength(i); }"
    elif mode == "trim":
        loop = TRIM
    flat = mode in ("flat", "trim", "for_of")
    probe = mode == "cursor"
    if flat:
        if mode == "for_of":
            prefix = (
                "    let warm = Vec<i64>.new();\n"
                "    for (const k of 0..10) { warm.push(k); }\n"
                "    let items = Vec<i64>.new();\n"
                "    for (const k of 0..1000) { items.push(k); }\n"
            )
            warmup = (
                "    for (const a of warm) {\n"
                "        for (const b of items) { total += requestLength(a * 1000 + b); }\n"
                "    }\n"
            )
            rest = (
                "    for (const a of items) {\n"
                "        if (a < 10) { continue; }\n"
                "        for (const b of items) { total += requestLength(a * 1000 + b); }\n"
                "    }\n"
            )
        else:
            prefix = '    const s = "  word  ";\n' if mode == "trim" else ""
            warmup = loop.replace("START", "0").replace("END", "10000")
            rest = loop.replace("START", "10000").replace("END", "1000000")
        body = (
            prefix
            + warmup
            + "println(total); if (fs.readLine() == null) { return; }\n"
            + rest
            + "println(total); if (fs.readLine() == null) { return; }"
        )
    else:
        body = BATCHED.replace("LOOP", loop.replace("START", "start").replace("END", "start+100000"))
        body = body.replace("BEFORE", BEFORE if probe else "").replace("AFTER", AFTER if probe else "")
    src = root / "requests.lm"
    src.write_text(SOURCE.replace("WORKLOAD", body))
    exe = root / "requests"
    subprocess.run([luma, "build", "--target", target, "--single-core", "--release",
                    src, "-o", exe], check=True, stdout=subprocess.DEVNULL)
    samples = []
    with subprocess.Popen([*runner, exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            for batch in range(1, 3 if flat else 101):
                if probe:
                    stride = int(proc.stdout.readline())
                    assert stride == (8 if runner else 16), (target, batch, stride)
                checksum = int(proc.stdout.readline())
                if flat:
                    if mode == "trim":
                        expected = 60000 if batch == 1 else 6000000
                    else:
                        expected = 118890 if batch == 1 else 13888890
                else:
                    expected = 1288890 + (batch - 1) * 1400000
                    if batch > 10:
                        expected += (batch - 10) * 100000
                assert checksum == expected, (target, mode, batch, checksum, expected)
                info = Path(f"/proc/{proc.pid}/smaps_rollup").read_text()
                samples.append(int(info.split("Rss:")[1].split()[0]))
                if not flat and batch == 10:
                    assert checksum == 13888890
                proc.stdin.write(b"1\n")
                proc.stdin.flush()
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    # Ignore emulator startup, allow normal fluctuations in resident pages.
    if flat:
        assert checksum == (6000000 if mode == "trim" else 13888890)
        assert samples[1] - samples[0] < 4096, (target, mode, samples)
    else:
        assert checksum == 148888890
        assert max(samples[2:]) - min(samples[2:]) < 4096, (target, mode, samples)
    print(target, mode, checksum, f"RSS {min(samples)}..{max(samples)} KiB")


with tempfile.TemporaryDirectory() as tmp:
    for mode in ("flat", "trim", "nested", "cursor", "scalar", "for_of"):
        run(sys.argv[1], Path(tmp), "x86_64", [], mode)
        if shutil.which("qemu-aarch64"):
            run(sys.argv[1], Path(tmp), "linux-arm64", ["qemu-aarch64"], mode)
