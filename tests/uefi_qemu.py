#!/usr/bin/env python3
"""Shared QEMU + EDK2/OVMF UEFI test runner for x86_64 and AArch64.

Centralizes firmware discovery, QEMU command construction, FAT ESP setup,
interactive PTY driving, and single-retry handling for EDK2 pre-boot stalls.
"""

from __future__ import annotations

import argparse
import os
import pty
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time
import tty
from typing import Callable, Optional, Sequence

X64_FW_PAIRS = (
    ("/usr/share/edk2/x64/OVMF_CODE.4m.fd", "/usr/share/edk2/x64/OVMF_VARS.4m.fd"),
    ("/usr/share/edk2-ovmf/x64/OVMF_CODE.4m.fd", "/usr/share/edk2-ovmf/x64/OVMF_VARS.4m.fd"),
    ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd"),
    ("/usr/share/OVMF/OVMF_CODE.fd", "/usr/share/OVMF/OVMF_VARS.fd"),
    ("/usr/share/edk2/x64/OVMF_CODE.fd", "/usr/share/edk2/x64/OVMF_VARS.fd"),
)

A64_FW_PAIRS = (
    ("/usr/share/edk2/aarch64/QEMU_EFI.fd", "/usr/share/edk2/aarch64/QEMU_VARS.fd"),
    ("/usr/share/edk2/aarch64/QEMU_EFI-silent-pflash.raw", "/usr/share/edk2/aarch64/vars-template-pflash.raw"),
    ("/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
    ("/usr/share/AAVMF/AAVMF_CODE.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"),
    ("/usr/share/qemu-efi-aarch64/QEMU_EFI.fd", ""),
)

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# EDK2 can occasionally stall during console init before loading the boot image.
PREBOOT_STALL_RE = re.compile(
    rb"^(?:UEFI firmware \(version [^\r\n]+\)\r?\n)?(?:\x1b\[[0-9;?=]*[A-Za-z]|\s)*$"
)


def norm_arch(arch: str) -> str:
    if arch in ("x64", "x86_64", "uefi"):
        return "x64"
    if arch in ("a64", "arm64", "aarch64", "uefi-arm64", "uefi-aarch64"):
        return "a64"
    raise ValueError(f"unsupported UEFI arch: {arch}")


def boot_efi_rel(arch: str) -> str:
    return "EFI/BOOT/BOOTX64.EFI" if norm_arch(arch) == "x64" else "EFI/BOOT/BOOTAA64.EFI"


def find_firmware(arch: str) -> tuple[str, str]:
    arch = norm_arch(arch)
    pairs = X64_FW_PAIRS if arch == "x64" else A64_FW_PAIRS
    for code, vrs in pairs:
        if os.access(code, os.R_OK) and (not vrs or os.access(vrs, os.R_OK)):
            return code, vrs
    return "", ""


def missing_tools(archs: Sequence[str] = ("x64", "a64"), need_fat_tools: bool = False) -> list[str]:
    missing: list[str] = []
    for raw in archs:
        arch = norm_arch(raw)
        qemu = "qemu-system-x86_64" if arch == "x64" else "qemu-system-aarch64"
        if not shutil.which(qemu):
            missing.append(qemu)
        code, _ = find_firmware(arch)
        if not code:
            missing.append("OVMF_CODE" if arch == "x64" else "AAVMF_CODE")
    if need_fat_tools:
        for tool in ("mkfs.vfat", "mcopy", "mmd", "mtype"):
            if not shutil.which(tool):
                missing.append(tool)
    return missing


def build_qemu_cmd(
    arch: str,
    drive_spec: str,
    *,
    ramfb: bool = False,
    vars_path: str = "",
    snapshot_vars: bool = True,
    mem: str = "256M",
    extra_args: Optional[Sequence[str]] = None,
) -> list[str]:
    arch = norm_arch(arch)
    code, default_vars = find_firmware(arch)
    if not code:
        raise RuntimeError(f"UEFI firmware not found for {arch}")
    vpath = vars_path if vars_path else default_vars

    if arch == "x64":
        cmd = ["qemu-system-x86_64"]
        if os.access("/dev/kvm", os.R_OK | os.W_OK):
            cmd.append("-enable-kvm")
        else:
            cmd += ["-cpu", "max"]
        cmd += [
            "-machine", "q35",
            "-m", mem,
            "-display", "none",
            "-monitor", "none",
            "-serial", "stdio",
            "-no-reboot",
        ]
        if ramfb:
            cmd += ["-device", "ramfb"]
        cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}"]
        if vpath:
            snap = ",snapshot=on" if snapshot_vars else ""
            cmd += ["-drive", f"if=pflash,format=raw{snap},file={vpath}"]
        cmd += ["-drive", drive_spec, "-net", "none"]
    else:
        cmd = [
            "qemu-system-aarch64",
            "-machine", "virt",
            "-cpu", "cortex-a72",
            "-m", mem,
            "-display", "none",
            "-monitor", "none",
            "-serial", "stdio",
            "-no-reboot",
        ]
        if ramfb:
            cmd += ["-device", "ramfb"]
        if os.path.getsize(code) == 67108864:
            cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}"]
            if vpath:
                snap = ",snapshot=on" if snapshot_vars else ""
                cmd += ["-drive", f"if=pflash,format=raw{snap},file={vpath}"]
        else:
            cmd += ["-bios", code]
        cmd += ["-drive", drive_spec, "-net", "none"]

    if extra_args:
        cmd.extend(extra_args)
    return cmd


def is_preboot_stall(raw: bytes) -> bool:
    return bool(PREBOOT_STALL_RE.match(raw))


def prepare_esp_dir(
    arch: str,
    efi_path: str,
    *,
    boot_extras: Optional[Sequence[str]] = None,
    files: Optional[dict[str, bytes]] = None,
) -> str:
    esp = tempfile.mkdtemp(prefix="luma_uefi_esp_")
    os.makedirs(os.path.join(esp, "EFI", "BOOT"), exist_ok=True)
    shutil.copy2(efi_path, os.path.join(esp, boot_efi_rel(arch)))
    if boot_extras:
        for extra in boot_extras:
            shutil.copy2(extra, os.path.join(esp, "EFI", "BOOT", os.path.basename(extra)))
    if files:
        for rel, data in files.items():
            full = os.path.join(esp, rel.lstrip("/"))
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as f:
                f.write(data)
    return esp


def run_qemu(
    arch: str,
    drive_spec: str,
    *,
    wait_pattern: Optional[str] = None,
    timeout: float = 45.0,
    ramfb: bool = False,
    vars_path: str = "",
    snapshot_vars: bool = True,
    mem: str = "256M",
    extra_args: Optional[Sequence[str]] = None,
    use_pty: bool = False,
    on_output: Optional[Callable[[str, int], None]] = None,
    label: str = "",
) -> tuple[int, str, str]:
    """Run QEMU once, retrying once if EDK2 stalls before booting the image."""
    arch = norm_arch(arch)
    cmd = build_qemu_cmd(
        arch,
        drive_spec,
        ramfb=ramfb,
        vars_path=vars_path,
        snapshot_vars=snapshot_vars,
        mem=mem,
        extra_args=extra_args,
    )
    pat = re.compile(wait_pattern.encode("utf-8")) if wait_pattern else None
    last_rc = 1
    last_out = b""
    last_err = b""

    for attempt in (1, 2):
        if use_pty or on_output is not None:
            rc, raw, err = _run_pty_once(cmd, pat, timeout, on_output)
        else:
            rc, raw, err = _run_pipe_once(cmd, pat, timeout)

        timed_out = rc == -999
        if attempt == 1 and timed_out and is_preboot_stall(raw):
            tag = label or arch
            sys.stderr.write(f"EDK2 stalled before booting {tag}; retrying once\n")
            continue

        last_rc = 0 if (pat is not None and pat.search(raw)) else rc
        last_out = raw
        last_err = err
        break

    text = last_out.decode("latin1").replace("\r", "")
    err_text = last_err.decode("latin1", errors="replace")
    return last_rc, text, err_text


def _run_pipe_once(
    cmd: list[str],
    pat: Optional[re.Pattern[bytes]],
    timeout: float,
) -> tuple[int, bytes, bytes]:
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert proc.stdout is not None and proc.stderr is not None
    os.set_blocking(proc.stdout.fileno(), False)
    os.set_blocking(proc.stderr.fileno(), False)
    out = bytearray()
    err = bytearray()
    deadline = time.monotonic() + timeout
    matched = False
    timed_out = False

    while True:
        rem = deadline - time.monotonic()
        if rem <= 0:
            timed_out = True
            break
        rlist = [proc.stdout, proc.stderr]
        ready, _, _ = select.select(rlist, [], [], min(0.1, rem))
        got_eof_out = False
        for fd in ready:
            try:
                chunk = fd.read(8192)
            except BlockingIOError:
                chunk = b""
            if chunk:
                if fd is proc.stdout:
                    out.extend(chunk)
                else:
                    err.extend(chunk)
            elif fd is proc.stdout:
                got_eof_out = True
        if pat is not None and pat.search(out):
            matched = True
            break
        if proc.poll() is not None:
            # Drain remaining output
            for fd, dst in ((proc.stdout, out), (proc.stderr, err)):
                while True:
                    try:
                        chunk = fd.read(8192)
                    except BlockingIOError:
                        break
                    if not chunk:
                        break
                    dst.extend(chunk)
            break
        if got_eof_out and proc.poll() is not None:
            break

    if matched or timed_out:
        proc.kill()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
    else:
        proc.wait()

    proc.stdout.close()
    proc.stderr.close()
    rc = -999 if (timed_out and not matched) else (0 if matched else proc.returncode)
    return rc, bytes(out), bytes(err)


def _run_pty_once(
    cmd: list[str],
    pat: Optional[re.Pattern[bytes]],
    timeout: float,
    on_output: Optional[Callable[[str, int], None]],
) -> tuple[int, bytes, bytes]:
    mfd, sfd = pty.openpty()
    tty.setraw(sfd)
    err_r, err_w = os.pipe()
    os.set_blocking(err_r, False)
    proc = subprocess.Popen(cmd, stdin=sfd, stdout=sfd, stderr=err_w)
    os.close(sfd)
    os.close(err_w)

    out = bytearray()
    err = bytearray()
    deadline = time.monotonic() + timeout
    matched = False
    timed_out = False

    try:
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                timed_out = True
                break
            ready, _, _ = select.select([mfd, err_r], [], [], min(0.1, rem))
            if mfd in ready:
                try:
                    chunk = os.read(mfd, 4096)
                    if chunk:
                        out.extend(chunk)
                except OSError:
                    pass
            if err_r in ready:
                try:
                    chunk = os.read(err_r, 4096)
                    if chunk:
                        err.extend(chunk)
                except OSError:
                    pass
            if on_output is not None:
                clean = ANSI_RE.sub("", out.decode("latin1").replace("\r", ""))
                on_output(clean, mfd)
            if pat is not None and pat.search(out):
                matched = True
                break
            if proc.poll() is not None:
                # Drain any remaining bytes from PTY
                for _ in range(10):
                    r2, _, _ = select.select([mfd, err_r], [], [], 0.02)
                    if not r2:
                        break
                    for fd, dst in ((mfd, out), (err_r, err)):
                        if fd in r2:
                            try:
                                c = os.read(fd, 4096)
                                if c:
                                    dst.extend(c)
                            except OSError:
                                pass
                break
    finally:
        if matched or timed_out:
            proc.kill()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        os.close(mfd)
        os.close(err_r)

    rc = -999 if (timed_out and not matched) else (0 if matched else proc.returncode)
    return rc, bytes(out), bytes(err)


def run_efi(
    arch: str,
    efi_path: str,
    *,
    boot_extras: Optional[Sequence[str]] = None,
    files: Optional[dict[str, bytes]] = None,
    wait_pattern: Optional[str] = None,
    timeout: float = 45.0,
    ramfb: bool = False,
    vars_path: str = "",
    snapshot_vars: bool = True,
    mem: str = "256M",
    extra_args: Optional[Sequence[str]] = None,
    use_pty: bool = False,
    on_output: Optional[Callable[[str, int], None]] = None,
) -> tuple[int, str, str]:
    esp = prepare_esp_dir(arch, efi_path, boot_extras=boot_extras, files=files)
    try:
        return run_qemu(
            arch,
            f"format=raw,file=fat:rw:{esp}",
            wait_pattern=wait_pattern,
            timeout=timeout,
            ramfb=ramfb,
            vars_path=vars_path,
            snapshot_vars=snapshot_vars,
            mem=mem,
            extra_args=extra_args,
            use_pty=use_pty,
            on_output=on_output,
            label=os.path.basename(efi_path),
        )
    finally:
        shutil.rmtree(esp, ignore_errors=True)


def run_fat_image(
    arch: str,
    img_path: str,
    *,
    vars_path: str = "",
    snapshot_vars: bool = False,
    ramfb: bool = True,
    timeout: float = 45.0,
    mem: str = "256M",
    extra_args: Optional[Sequence[str]] = None,
) -> tuple[int, str, str]:
    return run_qemu(
        arch,
        f"file={img_path},format=raw,if=virtio",
        ramfb=ramfb,
        vars_path=vars_path,
        snapshot_vars=snapshot_vars,
        timeout=timeout,
        mem=mem,
        extra_args=extra_args,
        label=os.path.basename(img_path),
    )


def main() -> int:
    ap = argparse.ArgumentParser(description="Shared UEFI QEMU test runner")
    sub = ap.add_subparsers(dest="cmd", required=True)

    ck = sub.add_parser("check", help="Check required QEMU/firmware/FAT tools")
    ck.add_argument("--arch", action="append", default=[])
    ck.add_argument("--fat-tools", action="store_true")

    rn = sub.add_parser("run", help="Boot an EFI binary in QEMU and save serial log")
    rn.add_argument("--arch", required=True)
    rn.add_argument("--efi", required=True)
    rn.add_argument("--log", required=True)
    rn.add_argument("--wait", default=None)
    rn.add_argument("--timeout", type=float, default=35.0)
    rn.add_argument("--ramfb", action="store_true")
    rn.add_argument("--extra-boot", action="append", default=[])

    args = ap.parse_args()
    if args.cmd == "check":
        archs = args.arch or ["x64", "a64"]
        miss = missing_tools(archs, need_fat_tools=args.fat_tools)
        if miss:
            print(", ".join(miss))
            return 1
        return 0

    if args.cmd == "run":
        rc, text, err = run_efi(
            args.arch,
            args.efi,
            boot_extras=args.extra_boot,
            wait_pattern=args.wait,
            timeout=args.timeout,
            ramfb=args.ramfb,
        )
        with open(args.log, "w", encoding="latin1") as f:
            f.write(text)
        with open(args.log + ".stderr", "w", encoding="latin1") as f:
            f.write(err)
        return 0 if rc == 0 else 1

    return 2


if __name__ == "__main__":
    sys.exit(main())
