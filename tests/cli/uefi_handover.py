"""Verify guest shutdown and observable progress past ExitBootServices."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading


LUMA, X64_CODE, X64_VARS, ARM_CODE, ARM_VARS = sys.argv[1:]
# The guest writes a progress marker to a reserved page. Check it through
# QMP after shutdown so an early return, firmware reset or exception fails.
SOURCE = """
import * as uefi from "uefi";

function handover(): i64 {
    let v = Vec<i64>.new();
    v.push(7);
    let status = -1;
    unsafe { status = uefi.exitBootServices(); }
    if (status != 0) { panic("EBS_FAIL"); }
    println("UNEXPECTED_OUTPUT");
    return v[0] + v.len();
}

function main() {
    let page = 0;
    unsafe {
        page = uefi.allocatePages(1);
        memWrite(page, 0);
    }
    print("MARKER_PAGE="); println(page);
    const result = handover();
    if (result != 8) { panic("unexpected result"); }
    unsafe { memWrite(page, 42); }
    ACTION
}
"""
ACTIONS = {
    "normal": "uefi.shutdown();",
    "return": "",
    "panic": 'panic("HALT");',
    "bounds": "let a: i64[2] = [1, 2]; println(a[result]);",
    "grow": "let after = Vec<i64>.new(); after.push(7);",
}


def boot(target, action, release):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        esp = root / "esp"
        boot_dir = esp / "EFI/BOOT"
        boot_dir.mkdir(parents=True)
        log = root / "serial"
        src = root / "main.lm"
        body = ACTIONS[action]
        if action in ("panic", "bounds", "grow"):
            body += "\n    unsafe { memWrite(page, 99); }"
        src.write_text(SOURCE.replace("ACTION", body))
        if target == "uefi":
            cmd = ["qemu-system-x86_64", "-machine", "q35"]
            if os.access("/dev/kvm", os.R_OK | os.W_OK):
                cmd.append("-enable-kvm")
            code, nvram, name = X64_CODE, X64_VARS, "BOOTX64.EFI"
        else:
            cmd = ["qemu-system-aarch64", "-machine", "virt", "-cpu", "cortex-a57"]
            code, nvram, name = ARM_CODE, ARM_VARS, "BOOTAA64.EFI"
        args = ["--release"] if release else []
        subprocess.run([LUMA, "build", "--target", target, *args, src, "-o", boot_dir / name],
                       check=True, timeout=15, stdout=subprocess.DEVNULL)
        if target == "uefi-arm64" and os.path.getsize(code) != 67108864:
            cmd += ["-bios", code]
        else:
            cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}"]
            if nvram:
                cmd += ["-drive", f"if=pflash,format=raw,snapshot=on,file={nvram}"]
        cmd += ["-m", "256M", "-display", "none", "-monitor", "none", "-qmp", "stdio",
                "-serial", f"file:{log}", "-device", "ramfb", "-no-reboot", "-no-shutdown",
                "-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
            timer = threading.Timer(55, proc.kill)
            timer.start()
            try:
                def send(command, **options):
                    print(json.dumps({"execute": command, "arguments": options}), file=proc.stdin, flush=True)

                def wait_for(key, value=None):
                    for line in proc.stdout:
                        reply = json.loads(line)
                        assert "error" not in reply, reply
                        if key in reply and (value is None or reply[key] == value):
                            return reply
                    raise AssertionError((target, action, release, log.read_bytes()[-400:]))

                wait_for("QMP")
                send("qmp_capabilities")
                wait_for("return")
                event = wait_for("event", "SHUTDOWN")
                assert event["data"]["reason"] == "guest-shutdown", event
                text = log.read_bytes()
                match = re.search(rb"MARKER_PAGE=([0-9]+)", text)
                assert match and b"UNEXPECTED_OUTPUT" not in text and b"EBS_FAIL" not in text, text[-400:]
                addr = int(match[1])
                send("human-monitor-command", **{"command-line": f"xp /1gx {addr:#x}"})
                word = wait_for("return")["return"].split()[-1]
                assert int(word, 16) == 42, (target, action, release, word)
                print("PASS", target, action, "release" if release else "debug", flush=True)
            finally:
                timer.cancel()
                if proc.poll() is None:
                    proc.kill()


if __name__ == "__main__":
    with ThreadPoolExecutor(max_workers=4) as workers:
        runs = [workers.submit(boot, target, case, release)
                for case in ACTIONS for target in ("uefi", "uefi-arm64") for release in (False, True)]
        for run in runs:
            run.result()
