#!/usr/bin/env python3
"""Permanent regression tests for UEFI x86_64 and AArch64 hardening fixes.

Covers:
  - CLI defaults (#575) & luma test host fallback (#603)
  - Post-ExitBootServices runtime safety (#76: panic & normal return) & exitBootServicesMap (#202)
  - WaitKey error handling (#727), GOP clipping pixel readback (#533), GOP cache (#825), atomic time (#643)
  - bootImage UnloadImage cleanup on LoadImage/cmdline failure (#548, #724)
  - UTF-8 / surrogate / long LFN paths & cmdline (#173, #642, #802)
  - String arena reuse & OOM null return (#174), readFileBytesAt (#725), Flush errors (#646)
  - Direct-caller float/SIMD callee-saved registers (#641, #726) & nested-arg stack alignment (#213, #215)
  - ARM64 rand Vec-copy loop purity (#221, debug & release) & json.minify reload (#618)
  - Console >U+FFFF replacement (#824) & memoryBytes (#812)
  - uefi_hello keypress shutdown (#324) & uefi_selftest auto/rerun/failure checks (#325)
"""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
import uefi_qemu  # noqa: E402


# ---------------------------------------------------------------------------
# Helpers for verified machine-code stubs embedded in .text via asm(".byte ...")
# ---------------------------------------------------------------------------
def asm_bytes(raw: bytes) -> str:
    return ";".join(f".byte 0x{b:02X}" for b in raw)


# Magic markers (8-byte little-endian tags) placed immediately before .text stubs
TAG_UC6_BYTES = b"LUMAUC61"
TAG_UC6_VAL = int.from_bytes(TAG_UC6_BYTES, "little")
TAG_DC_BYTES = b"LUMADRC1"
TAG_DC_VAL = int.from_bytes(TAG_DC_BYTES, "little")
TAG_IC_BYTES = b"LUMAICC1"
TAG_IC_VAL = int.from_bytes(TAG_IC_BYTES, "little")

# x86_64: uefi_call6_x64(rdi=ctx) -> rax
# ctx: [0]=fn, [8]=rcx, [16]=rdx, [24]=r8, [32]=r9, [40]=[rsp+32], [48]=[rsp+40]
UC6_X64_BYTES = bytes([
    0x55, 0x48, 0x89, 0xE5, 0x48, 0x83, 0xE4, 0xF0, 0x48, 0x83, 0xEC, 0x30,
    0x48, 0x8B, 0x47, 0x28, 0x48, 0x89, 0x44, 0x24, 0x20, 0x48, 0x8B, 0x47,
    0x30, 0x48, 0x89, 0x44, 0x24, 0x28, 0x48, 0x8B, 0x4F, 0x08, 0x48, 0x8B,
    0x57, 0x10, 0x4C, 0x8B, 0x47, 0x18, 0x4C, 0x8B, 0x4F, 0x20, 0x48, 0x8B,
    0x07, 0xFF, 0xD0, 0x48, 0x89, 0xEC, 0x5D, 0xC3,
])

# x86_64: direct_call_x64(rdi=ctx) -> rax
# ctx: [0]=entryAddr, [8]=childHandle, [16]=sysTab, [24]=seedBuf(160B), [32]=outBuf(160B)
# Saves caller xmm6..15, seeds xmm6..15 from seedBuf, calls entryAddr(rcx, rdx),
# stores post-return xmm6..15 into outBuf, restores caller xmm6..15, returns EFI_STATUS.
DC_X64_BYTES = bytes([
    0x55, 0x48, 0x89, 0xE5, 0x53, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41,
    0x57, 0x48, 0x83, 0xEC, 0x18, 0x48, 0x89, 0x7D, 0xD0, 0x48, 0x83, 0xE4,
    0xF0, 0x48, 0x81, 0xEC, 0xC0, 0x00, 0x00, 0x00, 0x0F, 0x11, 0x74, 0x24,
    0x20, 0x0F, 0x11, 0x7C, 0x24, 0x30, 0x44, 0x0F, 0x11, 0x44, 0x24, 0x40,
    0x44, 0x0F, 0x11, 0x4C, 0x24, 0x50, 0x44, 0x0F, 0x11, 0x54, 0x24, 0x60,
    0x44, 0x0F, 0x11, 0x5C, 0x24, 0x70, 0x44, 0x0F, 0x11, 0xA4, 0x24, 0x80,
    0x00, 0x00, 0x00, 0x44, 0x0F, 0x11, 0xAC, 0x24, 0x90, 0x00, 0x00, 0x00,
    0x44, 0x0F, 0x11, 0xB4, 0x24, 0xA0, 0x00, 0x00, 0x00, 0x44, 0x0F, 0x11,
    0xBC, 0x24, 0xB0, 0x00, 0x00, 0x00, 0x48, 0x8B, 0x47, 0x18, 0x0F, 0x10,
    0x30, 0x0F, 0x10, 0x78, 0x10, 0x44, 0x0F, 0x10, 0x40, 0x20, 0x44, 0x0F,
    0x10, 0x48, 0x30, 0x44, 0x0F, 0x10, 0x50, 0x40, 0x44, 0x0F, 0x10, 0x58,
    0x50, 0x44, 0x0F, 0x10, 0x60, 0x60, 0x44, 0x0F, 0x10, 0x68, 0x70, 0x44,
    0x0F, 0x10, 0xB0, 0x80, 0x00, 0x00, 0x00, 0x44, 0x0F, 0x10, 0xB8, 0x90,
    0x00, 0x00, 0x00, 0x48, 0x8B, 0x4F, 0x08, 0x48, 0x8B, 0x57, 0x10, 0x48,
    0x8B, 0x07, 0xFF, 0xD0, 0x49, 0x89, 0xC4, 0x48, 0x8B, 0x7D, 0xD0, 0x48,
    0x8B, 0x4F, 0x20, 0x0F, 0x11, 0x31, 0x0F, 0x11, 0x79, 0x10, 0x44, 0x0F,
    0x11, 0x41, 0x20, 0x44, 0x0F, 0x11, 0x49, 0x30, 0x44, 0x0F, 0x11, 0x51,
    0x40, 0x44, 0x0F, 0x11, 0x59, 0x50, 0x44, 0x0F, 0x11, 0x61, 0x60, 0x44,
    0x0F, 0x11, 0x69, 0x70, 0x44, 0x0F, 0x11, 0xB1, 0x80, 0x00, 0x00, 0x00,
    0x44, 0x0F, 0x11, 0xB9, 0x90, 0x00, 0x00, 0x00, 0x0F, 0x10, 0x74, 0x24,
    0x20, 0x0F, 0x10, 0x7C, 0x24, 0x30, 0x44, 0x0F, 0x10, 0x44, 0x24, 0x40,
    0x44, 0x0F, 0x10, 0x4C, 0x24, 0x50, 0x44, 0x0F, 0x10, 0x54, 0x24, 0x60,
    0x44, 0x0F, 0x10, 0x5C, 0x24, 0x70, 0x44, 0x0F, 0x10, 0xA4, 0x24, 0x80,
    0x00, 0x00, 0x00, 0x44, 0x0F, 0x10, 0xAC, 0x24, 0x90, 0x00, 0x00, 0x00,
    0x44, 0x0F, 0x10, 0xB4, 0x24, 0xA0, 0x00, 0x00, 0x00, 0x44, 0x0F, 0x10,
    0xBC, 0x24, 0xB0, 0x00, 0x00, 0x00, 0x4C, 0x89, 0xE0, 0x48, 0x8D, 0x65,
    0xD8, 0x41, 0x5F, 0x41, 0x5E, 0x41, 0x5D, 0x41, 0x5C, 0x5B, 0x5D, 0xC3,
])

# AArch64: uefi_call6_a64(x0=ctx) -> x0
UC6_A64_BYTES = bytes([
    0xFD, 0x7B, 0xBF, 0xA9, 0xFD, 0x03, 0x00, 0x91, 0xE9, 0x03, 0x00, 0xAA,
    0x28, 0x01, 0x40, 0xF9, 0x20, 0x05, 0x40, 0xF9, 0x21, 0x09, 0x40, 0xF9,
    0x22, 0x0D, 0x40, 0xF9, 0x23, 0x11, 0x40, 0xF9, 0x24, 0x15, 0x40, 0xF9,
    0x25, 0x19, 0x40, 0xF9, 0x00, 0x01, 0x3F, 0xD6, 0xFD, 0x7B, 0xC1, 0xA8,
    0xC0, 0x03, 0x5F, 0xD6,
])

# AArch64: direct_call_a64(x0=ctx) -> x0
# ctx: [0]=entryAddr, [8]=childHandle, [16]=sysTab, [24]=seedBuf(64B), [32]=outBuf(64B)
DC_A64_BYTES = bytes([
    0xFD, 0x7B, 0xB9, 0xA9, 0xFD, 0x03, 0x00, 0x91, 0xF3, 0x53, 0x01, 0xA9,
    0xE8, 0x27, 0x02, 0x6D, 0xEA, 0x2F, 0x03, 0x6D, 0xEC, 0x37, 0x04, 0x6D,
    0xEE, 0x3F, 0x05, 0x6D, 0xE0, 0x33, 0x00, 0xF9, 0xF3, 0x03, 0x00, 0xAA,
    0x69, 0x0E, 0x40, 0xF9, 0x28, 0x25, 0x40, 0x6D, 0x2A, 0x2D, 0x41, 0x6D,
    0x2C, 0x35, 0x42, 0x6D, 0x2E, 0x3D, 0x43, 0x6D, 0x68, 0x02, 0x40, 0xF9,
    0x60, 0x06, 0x40, 0xF9, 0x61, 0x0A, 0x40, 0xF9, 0x00, 0x01, 0x3F, 0xD6,
    0xF3, 0x33, 0x40, 0xF9, 0x69, 0x12, 0x40, 0xF9, 0x28, 0x25, 0x00, 0x6D,
    0x2A, 0x2D, 0x01, 0x6D, 0x2C, 0x35, 0x02, 0x6D, 0x2E, 0x3D, 0x03, 0x6D,
    0xEE, 0x3F, 0x45, 0x6D, 0xEC, 0x37, 0x44, 0x6D, 0xEA, 0x2F, 0x43, 0x6D,
    0xE8, 0x27, 0x42, 0x6D, 0xF3, 0x53, 0x41, 0xA9, 0xFD, 0x7B, 0xC7, 0xA8,
    0xC0, 0x03, 0x5F, 0xD6,
])

# AArch64: icache_flush_page(x0=&addr) cleans D-cache and invalidates I-cache for 4096 bytes
ICACHE_A64_BYTES = bytes([
    0x00, 0x00, 0x40, 0xF9, 0x01, 0x04, 0x40, 0x91, 0x20, 0x7B, 0x0B, 0xD5,
    0x00, 0x80, 0x00, 0x91, 0x1F, 0x00, 0x01, 0xEB, 0xA3, 0xFF, 0xFF, 0x54,
    0x9F, 0x3B, 0x03, 0xD5, 0x20, 0x04, 0x40, 0xD1, 0x20, 0x75, 0x0B, 0xD5,
    0x00, 0x80, 0x00, 0x91, 0x1F, 0x00, 0x01, 0xEB, 0xA3, 0xFF, 0xFF, 0x54,
    0x9F, 0x3B, 0x03, 0xD5, 0xDF, 0x3F, 0x03, 0xD5, 0xC0, 0x03, 0x5F, 0xD6,
])

# Clobber all callee-saved SIMD/FP registers in direct-caller child images
CLOBBER_XMM_X64_BYTES = bytes([
    0x66, 0x0F, 0x76, 0xF6, 0x66, 0x0F, 0x76, 0xFF, 0x66, 0x45, 0x0F, 0x76,
    0xC0, 0x66, 0x45, 0x0F, 0x76, 0xC9, 0x66, 0x45, 0x0F, 0x76, 0xD2, 0x66,
    0x45, 0x0F, 0x76, 0xDB, 0x66, 0x45, 0x0F, 0x76, 0xE4, 0x66, 0x45, 0x0F,
    0x76, 0xED, 0x66, 0x45, 0x0F, 0x76, 0xF6, 0x66, 0x45, 0x0F, 0x76, 0xFF,
])
CLOBBER_D_A64_BYTES = bytes([
    0x08, 0x10, 0x6E, 0x1E, 0x09, 0x10, 0x60, 0x1E, 0x0A, 0x10, 0x61, 0x1E,
    0x0B, 0x10, 0x62, 0x1E, 0x0C, 0x90, 0x62, 0x1E, 0x0D, 0x10, 0x63, 0x1E,
    0x0E, 0x90, 0x63, 0x1E, 0x0F, 0x10, 0x64, 0x1E,
])


def build_efi(
    compiler: Path,
    tmp: Path,
    name: str,
    target: str,
    source: str,
    extra_flags: list[str] | None = None,
) -> Path:
    src = tmp / f"{name}.lm"
    out = tmp / f"{name}_{target}.efi"
    src.write_text(source, encoding="utf-8")
    cmd = [str(compiler), "build", "--target", target, *(extra_flags or []), str(src), "-o", str(out)]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if res.returncode != 0:
        raise AssertionError(f"build failed ({name}, {target}, {extra_flags}):\n{res.stdout}\n{res.stderr}")
    return out


def make_fat_img(
    tmp: Path,
    arch: str,
    name: str,
    efi_path: Path,
    *,
    files: dict[str, bytes] | None = None,
    dirs: list[str] | None = None,
    size_mb: int = 36,
) -> Path:
    img = tmp / f"{name}_{arch}.img"
    with open(img, "wb") as f:
        f.truncate(size_mb * 1024 * 1024)
    subprocess.run(["mkfs.vfat", "-F", "32", str(img)], check=True, capture_output=True)
    subprocess.run(["mmd", "-i", str(img), "::/EFI", "::/EFI/BOOT"], check=True)
    boot_name = "BOOTX64.EFI" if arch == "x64" else "BOOTAA64.EFI"
    subprocess.run(["mcopy", "-i", str(img), str(efi_path), f"::/EFI/BOOT/{boot_name}"], check=True)
    for d in (dirs or []):
        subprocess.run(["mmd", "-i", str(img), "::/" + d.lstrip("/")], check=True)
    for rel, data in (files or {}).items():
        fp = tmp / f"fat_{name}_{arch}_{rel.lstrip('/').replace('/', '_')}"
        fp.write_bytes(data)
        subprocess.run(["mcopy", "-i", str(img), str(fp), "::/" + rel.lstrip("/")], check=True)
    return img


def clean_out(raw: str) -> str:
    return uefi_qemu.ANSI_RE.sub("", raw).replace("\r", "")


# ---------------------------------------------------------------------------
# 1. CLI defaults (#575) and `luma test` host fallback (#603)
# ---------------------------------------------------------------------------
def test_cli_defaults_and_fallback(compiler: Path, tmp: Path) -> None:
    d = tmp / "cli_defaults"
    d.mkdir()
    uefi_src = d / "u.lm"
    uefi_src.write_text('import * as uefi from "uefi";\nfunction main() { println(uefi.arch()); }\n')
    mbr_src = d / "m.lm"
    mbr_src.write_text('function main() { println("HI"); }\n')

    # --target uefi -> a.efi (x86_64 PE32+)
    subprocess.run([str(compiler), "build", "--target", "uefi", str(uefi_src)], cwd=d, check=True, capture_output=True)
    a_efi = d / "a.efi"
    assert a_efi.exists() and a_efi.read_bytes()[:2] == b"MZ", "#575: expected a.efi for --target uefi"
    assert not (d / "a.out").exists(), "#575: unexpected a.out for --target uefi"
    a_efi.unlink()

    # --target uefi-arm64 -> a.efi (ARM64 PE32+)
    subprocess.run([str(compiler), "build", "--target", "uefi-arm64", str(uefi_src)], cwd=d, check=True, capture_output=True)
    assert a_efi.exists() and a_efi.read_bytes()[68:70] == b"\x64\xaa", "#575: expected ARM64 a.efi"
    a_efi.unlink()

    # --target mbr -> a.bin (512 bytes ending in 55 AA)
    subprocess.run([str(compiler), "build", "--target", "mbr", str(mbr_src)], cwd=d, check=True, capture_output=True)
    a_bin = d / "a.bin"
    raw = a_bin.read_bytes()
    assert len(raw) == 512 and raw[-2:] == b"\x55\xaa", "#575: expected 512-byte a.bin for --target mbr"

    # #603: `luma new --template uefi` -> `luma test` falls back to host, `luma run` still fails E0501
    proj = d / "uefi_proj"
    subprocess.run([str(compiler), "new", "uefi_proj", "--template", "uefi"], cwd=d, check=True, capture_output=True)
    t_res = subprocess.run([str(compiler), "test"], cwd=proj, capture_output=True, text=True, timeout=30)
    t_out = t_res.stdout + t_res.stderr
    assert t_res.returncode == 0 and "note: running tests on host target" in t_out and "1 passed; 0 failed" in t_out, \
        f"#603 luma test failed:\n{t_out}"
    r_res = subprocess.run([str(compiler), "run"], cwd=proj, capture_output=True, text=True, timeout=30)
    r_out = r_res.stdout + r_res.stderr
    assert r_res.returncode != 0 and "E0501" in r_out, f"#603 luma run should fail E0501:\n{r_out}"
    print("PASS cli_defaults_and_fallback (#575, #603)")


# ---------------------------------------------------------------------------
# 2. Core runtime, GOP pixel clipping, RTC, WaitKey, Nested-arg alignment,
#    UTF-8/LFN FS, Flush, Arena, RNG Vec-copy (#221) & json.minify (#618)
# ---------------------------------------------------------------------------
CORE_COMMON_SRC = r'''
import * as uefi from "uefi";
import * as crypto from "crypto";
import * as rand from "rand";
import * as json from "json";
import * as os from "os";

function fake_dev_err(): i64 {
    return -9223372036854775801; // EFI_DEVICE_ERROR
}
function fake_not_ready(): i64 {
    return -9223372036854775802; // EFI_NOT_READY
}
function fake_write_ok(self: i64, szPtr: i64, buf: i64): i64 { return 0; }
function fake_close_ok(self: i64): i64 { return 0; }
function fake_del_ok(self: i64): i64 { return 0; }
function fake_open(self: i64, outHandle: i64, name: i64, mode: i64, attrs: i64): i64 {
    unsafe { memWrite(outHandle, self + 128); }
    return 0;
}
function fake_open_vol(self: i64, outRoot: i64): i64 {
    unsafe {
        const pg = uefi.allocatePages(1);
        __HOOK_OPEN_INSTALL__
        memWrite(pg + 16, fnPtr(fake_close_ok));
        memWrite(pg + 128 + 16, fnPtr(fake_close_ok));
        memWrite(pg + 128 + 24, fnPtr(fake_del_ok));
        memWrite(pg + 128 + 40, fnPtr(fake_write_ok));
        memWrite(pg + 128 + 80, fnPtr(fake_dev_err));
        memWrite(outRoot, pg);
    }
    return 0;
}

function gop_enc(fmt: i64, rgb: i64): i64 {
    if (fmt == 1) { return rgb & 0x00FFFFFF; }
    if (fmt == 0) {
        return ((rgb & 0xFF) << 16) | (rgb & 0x00FF00) | ((rgb >> 16) & 0xFF);
    }
    return -1;
}

function gop_px(fb: i64, stride: i64, x: i64, y: i64): i64 {
    let v: i64 = 0;
    unsafe { v = memRead32(fb + (y * stride + x) * 4) as i64; }
    return v & 0x00FFFFFF;
}

// #213: nested 2nd/3rd/4th arguments exercising timeHour(), allocatePages(1), locateProtocol()
function chk_nested_tpt(tag: i64, hr1: i64, pg: i64, hr2: i64): i64 {
    if (tag != 7 || hr1 < 0 || hr1 > 23 || hr2 < 0 || hr2 > 23 || pg == 0) { return 0; }
    unsafe { uefi.freePages(pg, 1); }
    return 1;
}
function chk_nested_ptp(tag: i64, pg1: i64, hr: i64, pg2: i64): i64 {
    if (tag != 9 || hr < 0 || hr > 23 || pg1 == 0 || pg2 == 0) { return 0; }
    unsafe {
        uefi.freePages(pg1, 1);
        uefi.freePages(pg2, 1);
    }
    return 1;
}
function chk_nested_proto(tag: i64, proto: i64, hr: i64): i64 {
    if (tag != 11 || proto == 0 || hr < 0 || hr > 23) { return 0; }
    return 1;
}

// #221: original seeded Vec-copy while loop (kept vs plain)
function tick_221(x: i64): i64 {
    if (x > 1000000) { println("far"); }
    return x + 1;
}
function kept_221(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}
function plain_221(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick_221(i);
    }
    return acc;
}

__ALIGN_HOOK_HELPERS__

function main() {
    uefi.setWatchdog(0);

    // #215: f64 values live across UEFI calls & float print
    const f1: f64 = 3.1415926535;
    const f2: f64 = 2.7182818284;
    const f3: f64 = 1.4142135623;
    const f4: f64 = 9876.54321;

    // #533: GOP clipping pixel readback BEFORE mode switching (and before printing!) + #825 GOP cache
    const gw = uefi.gopWidth();
    const gh = uefi.gopHeight();
    const gstr = uefi.gopStride();
    const gfmt = uefi.gopPixelFormat();
    let gfb: i64 = 0;
    unsafe { gfb = uefi.gopFramebuffer(); }

    const cBg = gop_enc(gfmt, 0x00102030);
    const cTL = gop_enc(gfmt, 0x00112233);
    const cBR = gop_enc(gfmt, 0x00445566);
    const cTall = gop_enc(gfmt, 0x00AABBCC);
    const cWide = gop_enc(gfmt, 0x00336699);

    let clipPxOk = gw >= 64 && gh >= 64 && gstr >= gw && gfb != 0 && cBg >= 0;
    if (clipPxOk) {
        // Clear full screen to background
        uefi.gopFillRect(0, 0, gw, gh, 0x00102030);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, 0, 0) == cBg &&
                   gop_px(gfb, gstr, gw - 1, gh - 1) == cBg;

        // Top-left partially off-screen: (-10, -10, 20, 20) -> visible [0..10, 0..10)
        uefi.gopFillRect(-10, -10, 20, 20, 0x00112233);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, 0, 0) == cTL &&
                   gop_px(gfb, gstr, 9, 9) == cTL &&
                   gop_px(gfb, gstr, 10, 5) == cBg &&
                   gop_px(gfb, gstr, 5, 10) == cBg;

        // Bottom-right partially off-screen: (gw - 4, gh - 4, 20, 20) -> visible [gw-4..gw, gh-4..gh)
        uefi.gopFillRect(gw - 4, gh - 4, 20, 20, 0x00445566);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, gw - 4, gh - 4) == cBR &&
                   gop_px(gfb, gstr, gw - 1, gh - 1) == cBR &&
                   gop_px(gfb, gstr, gw - 5, gh - 1) == cBg &&
                   gop_px(gfb, gstr, gw - 1, gh - 5) == cBg;

        // Oversized height (i64.MAX): (20, 0, 4, i64.MAX) -> visible [20..24, 0..gh)
        uefi.gopFillRect(20, 0, 4, 9223372036854775807, 0x00AABBCC);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, 20, 0) == cTall &&
                   gop_px(gfb, gstr, 23, gh - 1) == cTall &&
                   gop_px(gfb, gstr, 19, 0) == cBg &&
                   gop_px(gfb, gstr, 24, gh - 1) == cBg;

        // Oversized width crossing both left & right edges: (-12, 30, gw + 40, 4) -> visible [0..gw, 30..34)
        uefi.gopFillRect(-12, 30, gw + 40, 4, 0x00336699);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, 0, 30) == cWide &&
                   gop_px(gfb, gstr, gw - 1, 33) == cWide &&
                   gop_px(gfb, gstr, 0, 29) == cBg &&
                   gop_px(gfb, gstr, gw - 1, 34) == cBg;

        // Fully off-screen & empty cases must leave all visible pixels and neighbors untouched
        uefi.gopFillRect(gw + 10, gh + 10, 10, 10, 0x00778899);
        uefi.gopFillRect(-20, -20, 10, 10, 0x00778899);
        uefi.gopFillRect(-5, 0, 5, 10, 0x00778899);
        uefi.gopFillRect(gw, 0, 10, 10, 0x00778899);
        uefi.gopFillRect(0, gh, 10, 10, 0x00778899);
        uefi.gopFillRect(10, 10, 0, 10, 0x00778899);
        uefi.gopFillRect(10, 10, 10, -5, 0x00778899);
        clipPxOk = clipPxOk &&
                   gop_px(gfb, gstr, 0, 0) == cTL &&
                   gop_px(gfb, gstr, 10, 5) == cBg &&
                   gop_px(gfb, gstr, gw - 1, gh - 1) == cBR &&
                   gop_px(gfb, gstr, 20, 0) == cTall &&
                   gop_px(gfb, gstr, 0, 30) == cWide &&
                   gop_px(gfb, gstr, 0, 29) == cBg;
    }

    const mcnt = uefi.gopModeCount();
    const origMode = uefi.gopMode();
    let modeCacheOk = gw > 0 && gh > 0;
    if (mcnt > 1) {
        let alt: i64 = 0;
        if (origMode == 0) { alt = 1; }
        const aw = uefi.gopModeWidth(alt);
        const ah = uefi.gopModeHeight(alt);
        modeCacheOk = modeCacheOk && uefi.gopSetMode(alt) &&
                      uefi.gopWidth() == aw && uefi.gopHeight() == ah &&
                      uefi.gopSetMode(origMode) && uefi.gopWidth() == gw;
    }
    print("GOP_CLIP_PX="); println(clipPxOk);
    print("GOP_CLIP_CACHE="); println(clipPxOk && modeCacheOk);

    // #213: exercise timeHour(), allocatePages(1), locateProtocol() as nested 2nd/3rd/4th arguments
    // with firmware-entry 16-byte stack alignment check on x86_64
    let nestedAlignOk = false;
    __ALIGN_HOOK_RUN__
    print("NESTED_ALIGN_OK="); println(nestedAlignOk);

    // #643: atomic uefi.time(out) + short buffer rejection
    let t: i64[6] = [0, 0, 0, 0, 0, 0];
    let tShort: i64[5] = [0, 0, 0, 0, 0];
    const tOk = uefi.time(t) && !uefi.time(tShort) &&
                t[0] >= 2020 && t[1] >= 1 && t[1] <= 12 &&
                t[2] >= 1 && t[2] <= 31 && t[3] >= 0 && t[3] <= 23 &&
                t[4] >= 0 && t[4] <= 59 && t[5] >= 0 && t[5] <= 59;
    print("TIME_OK="); println(tOk);

    // Verify f64 values survived GOP + time + watchdog calls + float println
    const fsum = f1 + f2 + f3 + f4;
    print("F64_OK="); println(fsum > 9883.81 && fsum < 9883.82);
    print("F64_VAL="); println(f1);

    // #812: total firmware RAM >= 128 MB on 256M VM
    print("MEM_OK="); println(uefi.memoryBytes() >= 128 * 1024 * 1024);

    // #824: >U+FFFF prints '?' and following text stays intact
    println("smile 😀 after");

    // #727: waitKey returns -1 on EFI_DEVICE_ERROR and on null WaitForKey
    let wkErr: i64 = 0;
    let wkNullEv: i64 = 0;
    unsafe {
        const st = uefi.systemTable();
        const origConIn = memRead(st + 48);
        const fakeIn = uefi.allocatePages(1);
        memWrite(fakeIn + 0, fnPtr(fake_dev_err));   // Reset
        memWrite(fakeIn + 8, fnPtr(fake_dev_err));   // ReadKeyStroke -> EFI_DEVICE_ERROR
        memWrite(fakeIn + 16, 0);                    // WaitForKey = null
        memWrite(st + 48, fakeIn);
        wkErr = uefi.waitKey();
        memWrite(fakeIn + 8, fnPtr(fake_not_ready)); // ReadKeyStroke -> EFI_NOT_READY, WaitForKey=0
        wkNullEv = uefi.waitKey();
        memWrite(st + 48, origConIn);
        uefi.freePages(fakeIn, 1);
    }
    print("WAITKEY_ERR="); println(wkErr == -1 && wkNullEv == -1);

    // #173, #642, #802: UTF-8, surrogate emoji, 254-char ASCII, 200-Thai-char filenames
    const n254 = "/" + "b".repeat(250) + ".txt";
    const n200th = "/" + "ก".repeat(200) + ".txt";
    const utfOk = uefi.writeFile("/café.txt", "coffee") &&
                  uefi.writeFile("/ไทย.log", "thai") &&
                  uefi.writeFile("/😀.txt", "smile") &&
                  uefi.writeFile(n254, "long254") &&
                  uefi.writeFile(n200th, "thai200") &&
                  (uefi.readFile("/café.txt") ?? "") == "coffee" &&
                  (uefi.readFile("/ไทย.log") ?? "") == "thai" &&
                  (uefi.readFile("/😀.txt") ?? "") == "smile" &&
                  (uefi.readFile(n254) ?? "") == "long254" &&
                  (uefi.readFile(n200th) ?? "") == "thai200" &&
                  uefi.fileSize(n254) == 7 &&
                  uefi.fileSize(n200th) == 7;
    const names = uefi.listDir("/");
    let foundEmoji = false;
    let found200 = false;
    let allExist = true;
    for (let i: i64 = 0; i < names.len(); i++) {
        const nm = names[i];
        if (!uefi.fileExists("/" + nm)) { allExist = false; }
        if (nm == "😀.txt") { foundEmoji = true; }
        if (nm.len() == 604) { found200 = true; }
    }
    const rmUtf = uefi.removeFile("/café.txt") && uefi.removeFile("/ไทย.log") &&
                  uefi.removeFile("/😀.txt") && uefi.removeFile(n254) &&
                  uefi.removeFile(n200th);
    print("UTF_LFN_OK="); println(utfOk && foundEmoji && found200 && allExist && rmUtf);

    // #725: readFileBytesAt chunked 128 KiB read (>64K fixed-array limit) + SHA-256 + edge cases
    let big = Vec<u8>.new();
    let chunk: u8[4096] = [0; 4096];
    let off: i64 = 0;
    let chunkOk = true;
    while (off < 131072) {
        const n = uefi.readFileBytesAt("/chunk128k.bin", off, chunk);
        if (n != 4096) { chunkOk = false; break; }
        for (let j: i64 = 0; j < n; j++) { big.push(chunk[j]); }
        off += n;
    }
    const eofN = uefi.readFileBytesAt("/chunk128k.bin", 131072, chunk);
    const negN = uefi.readFileBytesAt("/chunk128k.bin", -1, chunk);
    const sha = crypto.sha256Bytes(big, 131072);
    print("READ_AT_OK="); println(chunkOk && eofN == 0 && negN == -1);
    print("READ_AT_SHA="); println(sha);

    // #646: UEFI File->Flush error returns false / -1
    let wf = true;
    let wb: i64 = 99;
    const fdata: u8[4] = [65, 66, 67, 68];
    unsafe {
        const sfs = uefi.locateProtocol(0x11D26459964E5B22, 0x3B7269C9A000398E);
        const origOpenVol = memRead(sfs + 8);
        __HOOK_OV_INSTALL__
        wf = uefi.writeFile("/flush_err.txt", "hi");
        wb = uefi.writeFileBytes("/flush_err.bin", fdata, 4);
        memWrite(sfs + 8, origOpenVol);
    }
    print("FLUSH_ERR_OK="); println(!wf && wb == -1);

    // #174: String arena reuse across readFile/cmdline/getVar
    uefi.setVar("ArenaKey", "arena-val");
    let arenaOk = true;
    let mark: i64[4] = [0, 0, 0, 0];
    for (let i: i64 = 0; i < 300; i++) {
        os.strMark(mark);
        const s = uefi.readFile("/arena16k.txt");
        if (s == null || s.len() != 16384) { arenaOk = false; break; }
        os.strRewind(mark);
    }
    for (let i: i64 = 0; i < 300; i++) {
        os.strMark(mark);
        const c = uefi.cmdline();
        const v = uefi.getVar("ArenaKey");
        if (v == null || v != "arena-val" || c.len() < 0) { arenaOk = false; break; }
        os.strRewind(mark);
    }
    uefi.deleteVar("ArenaKey");
    print("ARENA_REUSE_OK="); println(arenaOk);

    // #221 (original seeded Vec-copy while loop comparing both full u64 outputs) & #618 (json.minify >4KiB)
    let rv = Vec<i64>.new();
    rv.push(5);
    rand.seed(11);
    const rk1 = kept_221(rv);
    const rk2 = rand.u64();
    rand.seed(11);
    const rp1 = plain_221(rv);
    const rp2 = rand.u64();
    const randOk = rk1 == 8544959615708199009 && rk2 == 13302066023818725800 &&
                   rp1 == 8544959615708199009 && rp2 == 13302066023818725800;
    const bigJson = "{ \"k\" : \"" + "z".repeat(5000) + "\" , \"n\" : 42 }";
    const minJ = json.minify(bigJson);
    const jsonOk = minJ.len() == 5015 && minJ.startsWith("{\"k\":\"zzz") && minJ.endsWith("\",\"n\":42}");
    print("RAND_221="); print(rk1); print(":"); println(rk2);
    print("RAND_JSON_OK="); println(randOk && jsonOk);

    println("CORE_ALL_DONE");
    uefi.shutdown();
}
'''

X64_ALIGN_HELPERS = r'''
function write_align_hook_x64(dst: i64, state: i64, origFn: i64) {
    // movabs r10, state; inc qword [r10]; mov rax, rsp; and eax, 15; cmp eax, 8;
    // je +4; inc qword [r10+8]; movabs rax, origFn; jmp rax
    unsafe {
        memWrite8(dst + 0, 0x49); memWrite8(dst + 1, 0xBA); memWrite(dst + 2, state);
        memWrite8(dst + 10, 0x49); memWrite8(dst + 11, 0xFF); memWrite8(dst + 12, 0x02);
        memWrite8(dst + 13, 0x48); memWrite8(dst + 14, 0x89); memWrite8(dst + 15, 0xE0);
        memWrite8(dst + 16, 0x83); memWrite8(dst + 17, 0xE0); memWrite8(dst + 18, 0x0F);
        memWrite8(dst + 19, 0x83); memWrite8(dst + 20, 0xF8); memWrite8(dst + 21, 0x08);
        memWrite8(dst + 22, 0x74); memWrite8(dst + 23, 0x04);
        memWrite8(dst + 24, 0x49); memWrite8(dst + 25, 0xFF); memWrite8(dst + 26, 0x42); memWrite8(dst + 27, 0x08);
        memWrite8(dst + 28, 0x48); memWrite8(dst + 29, 0xB8); memWrite(dst + 30, origFn);
        memWrite8(dst + 38, 0xFF); memWrite8(dst + 39, 0xE0);
    }
}
'''

X64_ALIGN_RUN = r'''
    unsafe {
        const st = uefi.systemTable();
        const rt = memRead(st + 0x58);
        const bs = memRead(st + 0x60);
        const origGetTime = memRead(rt + 0x18);
        const origAllocPg = memRead(bs + 0x28);
        const origLocProto = memRead(bs + 0x140);
        const hpg = uefi.allocatePages(1);
        const stGt = hpg + 256;
        const stAp = hpg + 272;
        const stLp = hpg + 288;
        memWrite(stGt + 0, 0); memWrite(stGt + 8, 0);
        memWrite(stAp + 0, 0); memWrite(stAp + 8, 0);
        memWrite(stLp + 0, 0); memWrite(stLp + 8, 0);
        write_align_hook_x64(hpg + 0, stGt, origGetTime);
        write_align_hook_x64(hpg + 64, stAp, origAllocPg);
        write_align_hook_x64(hpg + 128, stLp, origLocProto);
        memWrite(rt + 0x18, hpg + 0);
        memWrite(bs + 0x28, hpg + 64);
        memWrite(bs + 0x140, hpg + 128);
        const n1 = chk_nested_tpt(7, uefi.timeHour(), uefi.allocatePages(1), uefi.timeHour());
        const n2 = chk_nested_ptp(9, uefi.allocatePages(1), uefi.timeHour(), uefi.allocatePages(1));
        const n3 = chk_nested_proto(11, uefi.locateProtocol(0x11D26459964E5B22, 0x3B7269C9A000398E), uefi.timeHour());
        memWrite(rt + 0x18, origGetTime);
        memWrite(bs + 0x28, origAllocPg);
        memWrite(bs + 0x140, origLocProto);
        const gtCalls = memRead(stGt + 0);
        const gtBad = memRead(stGt + 8);
        const apCalls = memRead(stAp + 0);
        const apBad = memRead(stAp + 8);
        const lpCalls = memRead(stLp + 0);
        const lpBad = memRead(stLp + 8);
        uefi.freePages(hpg, 1);
        nestedAlignOk = n1 == 1 && n2 == 1 && n3 == 1 &&
                        gtCalls >= 4 && apCalls >= 3 && lpCalls >= 1 &&
                        gtBad == 0 && apBad == 0 && lpBad == 0;
    }
'''

A64_ALIGN_RUN = r'''
    unsafe {
        const n1 = chk_nested_tpt(7, uefi.timeHour(), uefi.allocatePages(1), uefi.timeHour());
        const n2 = chk_nested_ptp(9, uefi.allocatePages(1), uefi.timeHour(), uefi.allocatePages(1));
        const n3 = chk_nested_proto(11, uefi.locateProtocol(0x11D26459964E5B22, 0x3B7269C9A000398E), uefi.timeHour());
        nestedAlignOk = n1 == 1 && n2 == 1 && n3 == 1;
    }
'''


def make_core_src(arch: str) -> str:
    if arch == "a64":
        return (
            CORE_COMMON_SRC
            .replace("__HOOK_OPEN_INSTALL__", "memWrite(pg + 8, fnPtr(fake_open));")
            .replace("__HOOK_OV_INSTALL__", "memWrite(sfs + 8, fnPtr(fake_open_vol));")
            .replace("__ALIGN_HOOK_HELPERS__", "")
            .replace("__ALIGN_HOOK_RUN__", A64_ALIGN_RUN)
        )
    # x86_64 needs MS x64 -> SysV 2-arg shims (mov rdi,rcx; mov rsi,rdx; mov rax,fn; jmp rax)
    open_shim = """const sh2 = pg + 512;
        memWrite8(sh2+0, 0x48); memWrite8(sh2+1, 0x89); memWrite8(sh2+2, 0xCF);
        memWrite8(sh2+3, 0x48); memWrite8(sh2+4, 0x89); memWrite8(sh2+5, 0xD6);
        memWrite8(sh2+6, 0x48); memWrite8(sh2+7, 0xB8); memWrite(sh2+8, fnPtr(fake_open));
        memWrite8(sh2+16, 0xFF); memWrite8(sh2+17, 0xE0);
        memWrite(pg + 8, sh2);"""
    ov_shim = """const sh1 = uefi.allocatePages(1);
        memWrite8(sh1+0, 0x48); memWrite8(sh1+1, 0x89); memWrite8(sh1+2, 0xCF);
        memWrite8(sh1+3, 0x48); memWrite8(sh1+4, 0x89); memWrite8(sh1+5, 0xD6);
        memWrite8(sh1+6, 0x48); memWrite8(sh1+7, 0xB8); memWrite(sh1+8, fnPtr(fake_open_vol));
        memWrite8(sh1+16, 0xFF); memWrite8(sh1+17, 0xE0);
        memWrite(sfs + 8, sh1);"""
    return (
        CORE_COMMON_SRC
        .replace("__HOOK_OPEN_INSTALL__", open_shim)
        .replace("__HOOK_OV_INSTALL__", ov_shim)
        .replace("__ALIGN_HOOK_HELPERS__", X64_ALIGN_HELPERS)
        .replace("__ALIGN_HOOK_RUN__", X64_ALIGN_RUN)
    )


def test_core_runtime_and_fs(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    chunk_data = bytes((i * 37 + (i >> 8) * 13) & 0xFF for i in range(131072))
    want_sha = hashlib.sha256(chunk_data).hexdigest()
    arena_data = b"A" * 16384
    efi = build_efi(compiler, tmp, "core_hardening", target, make_core_src(arch))
    img = make_fat_img(
        tmp, arch, "core_hardening", efi,
        files={"/chunk128k.bin": chunk_data, "/arena16k.txt": arena_data},
        size_mb=40,
    )
    rc, raw, err = uefi_qemu.run_fat_image(arch, str(img), ramfb=True, snapshot_vars=True, timeout=60.0)
    txt = clean_out(raw)
    for needle in (
        "GOP_CLIP_PX=true",
        "GOP_CLIP_CACHE=true",
        "NESTED_ALIGN_OK=true",
        "TIME_OK=true",
        "F64_OK=true",
        "F64_VAL=3.14159",
        "MEM_OK=true",
        "smile ? after",
        "WAITKEY_ERR=true",
        "UTF_LFN_OK=true",
        "READ_AT_OK=true",
        f"READ_AT_SHA={want_sha}",
        "FLUSH_ERR_OK=true",
        "ARENA_REUSE_OK=true",
        "RAND_221=8544959615708199009:13302066023818725800",
        "RAND_JSON_OK=true",
        "CORE_ALL_DONE",
    ):
        if needle not in txt:
            raise AssertionError(f"core_runtime_and_fs ({arch}): missing {needle!r} (rc={rc}, err={err[:200]!r}):\n{txt[-1200:]}")
    if rc != 0:
        raise AssertionError(f"core_runtime_and_fs ({arch}): expected rc=0, got {rc}")
    print(f"PASS core_runtime_and_fs ({arch})")


# ---------------------------------------------------------------------------
# 2b. #221 ARM64 UEFI RNG Vec-copy loop in both debug and --release
# ---------------------------------------------------------------------------
RAND_221_UEFI_SRC = r'''
import * as uefi from "uefi";
import * as rand from "rand";

function tick(x: i64): i64 {
    if (x > 1000000) { println("far"); }
    return x + 1;
}

function kept(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}

function plain(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick(i);
    }
    return acc;
}

function main() {
    uefi.setWatchdog(0);
    let v = Vec<i64>.new();
    v.push(5);
    rand.seed(11);
    print("K1="); println(kept(v));
    print("K2="); println(rand.u64());
    rand.seed(11);
    print("P1="); println(plain(v));
    print("P2="); println(rand.u64());
    println("RAND221_DONE");
    uefi.shutdown();
}
'''


def test_arm64_rand_vec_copy_debug_and_release(compiler: Path, tmp: Path) -> None:
    for mode, flags in (("debug", []), ("release", ["--release"])):
        efi = build_efi(compiler, tmp, f"rand221_{mode}", "uefi-arm64", RAND_221_UEFI_SRC, extra_flags=flags)
        rc, raw, _ = uefi_qemu.run_efi("a64", str(efi), timeout=35.0)
        txt = clean_out(raw)
        for needle in (
            "K1=8544959615708199009",
            "K2=13302066023818725800",
            "P1=8544959615708199009",
            "P2=13302066023818725800",
            "RAND221_DONE",
        ):
            if needle not in txt:
                raise AssertionError(f"arm64_rand_vec_copy ({mode}): missing {needle!r} (rc={rc}):\n{txt[-800:]}")
        if rc != 0:
            raise AssertionError(f"arm64_rand_vec_copy ({mode}): expected rc=0, got {rc}")
    print("PASS arm64_rand_vec_copy (debug & release, #221)")


# ---------------------------------------------------------------------------
# 2c. #641 / #726 Direct EFI entry caller verifying d8..d15 & XMM6..15
#     across normal return, panic, and bounds failure (debug & release)
# ---------------------------------------------------------------------------
def make_reg_child_src(arch: str, kind: str) -> str:
    clobber = asm_bytes(CLOBBER_XMM_X64_BYTES if arch == "x64" else CLOBBER_D_A64_BYTES)
    if arch == "x64":
        work = (
            'const j = json.minify("{ \\"name\\" : \\"a long enough text for the vector path\\" , \\"n\\" : [ 1 , 2 , 3 ] }");\n'
            '    if (j.len() == 0) { println("empty"); }\n'
            f'    unsafe {{ asm("{clobber}"); }}\n'
        )
        imports = 'import * as uefi from "uefi";\nimport * as json from "json";\n'
    else:
        imports = 'import * as uefi from "uefi";\n'
        work = (
            'let a0: f64 = 1.1; let a1: f64 = 2.2; let a2: f64 = 3.3; let a3: f64 = 4.4;\n'
            '    let a4: f64 = 5.5; let a5: f64 = 6.6; let a6: f64 = 7.7; let a7: f64 = 8.8;\n'
            '    for (let i: i64 = 0; i < 3; i++) {\n'
            '        a0 = a0 * 1.5 + a1; a1 = a1 + 0.25; a2 = a2 * 1.25 + a3; a3 = a3 + 0.5;\n'
            '        a4 = a4 * 1.5 + a5; a5 = a5 + 0.25; a6 = a6 * 1.25 + a7; a7 = a7 + 0.5;\n'
            '        print("");\n'
            '    }\n'
            '    const total = a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7;\n'
            '    if (total < 0.0) { println("neg"); }\n'
            f'    unsafe {{ asm("{clobber}"); }}\n'
        )

    if kind == "norm":
        return f'''{imports}
function trigger() {{
    {work}
}}

function main() {{
    trigger();
    unsafe {{ asm("{clobber}"); }}
}}
'''
    if kind == "panic":
        tail = '    panic("direct-caller-panic");\n'
    else:
        tail = (
            '    let arr: i64[2] = [11, 22];\n'
            '    const bad = uefi.specMajor() + 10;\n'
            '    println(arr[bad]);\n'
        )

    return f'''{imports}
function trigger() {{
    {work}
{tail}}}

function main() {{
    trigger();
}}
'''


def make_direct_caller_parent_src(arch: str) -> str:
    uc6_asm = asm_bytes(TAG_UC6_BYTES + (UC6_X64_BYTES if arch == "x64" else UC6_A64_BYTES))
    dc_asm = asm_bytes(TAG_DC_BYTES + (DC_X64_BYTES if arch == "x64" else DC_A64_BYTES))
    step = 1 if arch == "x64" else 4
    n_words = 20 if arch == "x64" else 8
    return f'''
import * as uefi from "uefi";

function dummy_call(): i64 {{ return 0; }}

function holder_uc6() {{
    unsafe {{ asm("{uc6_asm}"); }}
}}

function holder_dc() {{
    unsafe {{ asm("{dc_asm}"); }}
}}

function find_stub(base: i64, tag: i64): i64 {{
    let off: i64 = 0;
    while (off < 256) {{
        let v: i64 = 0;
        unsafe {{ v = memRead(base + off); }}
        if (v == tag) {{ return base + off + 8; }}
        off += {step};
    }}
    return 0;
}}

function run_one(
    path: str,
    expectStatus: i64,
    uc6Addr: i64,
    dcAddr: i64,
    bs: i64,
    st: i64,
    imgh: i64
): bool {{
    const sz = uefi.fileSize(path);
    if (sz <= 0) {{ return false; }}
    const pages = (sz + 4095) / 4096;
    let buf: i64 = 0;
    unsafe {{ buf = uefi.allocatePages(pages); }}
    if (buf == 0) {{ return false; }}

    let chunk: u8[4096] = [0; 4096];
    let off: i64 = 0;
    while (off < sz) {{
        const n = uefi.readFileBytesAt(path, off, chunk);
        if (n <= 0) {{ break; }}
        unsafe {{
            for (let j: i64 = 0; j < n; j++) {{
                memWrite8(buf + off + j, chunk[j] as i64);
            }}
        }}
        off += n;
    }}
    if (off != sz) {{
        unsafe {{ uefi.freePages(buf, pages); }}
        return false;
    }}

    let uc6: () => i64 = dummy_call;
    let dc: () => i64 = dummy_call;
    let ctx: i64[8] = [0, 0, 0, 0, 0, 0, 0, 0];
    let childH: i64[1] = [0];
    let childLI: i64[1] = [0];
    let guid: i64[2] = [0x11D295625B1B31A1, 0x3B7269C9A0003F8E]; // EFI_LOADED_IMAGE_PROTOCOL_GUID
    let seedBuf: i64[{n_words}] = [0; {n_words}];
    let outBuf: i64[{n_words}] = [0; {n_words}];
    for (let i: i64 = 0; i < {n_words}; i++) {{
        seedBuf[i] = 0x1122334455667700 + i * 0x0101010101010101;
        outBuf[i] = 0;
    }}

    let stLoad: i64 = -1;
    let stProto: i64 = -1;
    let stEntry: i64 = -1;
    let stUnload: i64 = -1;
    unsafe {{
        memWrite(addrOf(uc6), uc6Addr);
        memWrite(addrOf(uc6) + 8, addrOf(ctx));
        memWrite(addrOf(dc), dcAddr);
        memWrite(addrOf(dc) + 8, addrOf(ctx));

        // BootServices->LoadImage(0, imgh, NULL, buf, sz, &childH)
        ctx[0] = memRead(bs + 0xC8);
        ctx[1] = 0;
        ctx[2] = imgh;
        ctx[3] = 0;
        ctx[4] = buf;
        ctx[5] = sz;
        ctx[6] = addrOf(childH);
        stLoad = uc6();
        uefi.freePages(buf, pages);
        if (stLoad != 0 || childH[0] == 0) {{ return false; }}

        // BootServices->HandleProtocol(childH, &LOADED_IMAGE_GUID, &childLI)
        ctx[0] = memRead(bs + 0x98);
        ctx[1] = childH[0];
        ctx[2] = addrOf(guid);
        ctx[3] = addrOf(childLI);
        ctx[4] = 0;
        ctx[5] = 0;
        ctx[6] = 0;
        stProto = uc6();
        if (stProto != 0 || childLI[0] == 0) {{ return false; }}

        const imgBase = memRead(childLI[0] + 0x40);
        const peOff = memRead32(imgBase + 0x3C) as i64;
        const entryRva = memRead32(imgBase + peOff + 0x28) as i64;
        const entryAddr = imgBase + entryRva;

        // Direct EFI entry call (bypassing StartImage) with seeded XMM6..15 / d8..15
        ctx[0] = entryAddr;
        ctx[1] = childH[0];
        ctx[2] = st;
        ctx[3] = addrOf(seedBuf);
        ctx[4] = addrOf(outBuf);
        stEntry = dc();

        // BootServices->UnloadImage(childH)
        ctx[0] = memRead(bs + 0xE0);
        ctx[1] = childH[0];
        ctx[2] = 0;
        ctx[3] = 0;
        ctx[4] = 0;
        ctx[5] = 0;
        ctx[6] = 0;
        stUnload = uc6();
    }}

    if (stEntry != expectStatus || stUnload != 0) {{ return false; }}
    for (let i: i64 = 0; i < {n_words}; i++) {{
        if (outBuf[i] != seedBuf[i]) {{ return false; }}
    }}
    return true;
}}

function main() {{
    uefi.setWatchdog(0);
    let uc6Addr: i64 = 0;
    let dcAddr: i64 = 0;
    let st: i64 = 0;
    let bs: i64 = 0;
    let imgh: i64 = 0;
    unsafe {{
        uc6Addr = find_stub(fnPtr(holder_uc6), {TAG_UC6_VAL});
        dcAddr = find_stub(fnPtr(holder_dc), {TAG_DC_VAL});
        st = uefi.systemTable();
        bs = memRead(st + 0x60);
        imgh = uefi.imageHandle();
    }}
    const efiAborted: i64 = -9223372036854775787; // 0x8000000000000015
    const okStubs = uc6Addr != 0 && dcAddr != 0;
    const nd = okStubs && run_one("/c_norm_dbg.efi", 0, uc6Addr, dcAddr, bs, st, imgh);
    const pd = okStubs && run_one("/c_panic_dbg.efi", efiAborted, uc6Addr, dcAddr, bs, st, imgh);
    const bd = okStubs && run_one("/c_bounds_dbg.efi", efiAborted, uc6Addr, dcAddr, bs, st, imgh);
    const nr = okStubs && run_one("/c_norm_rel.efi", 0, uc6Addr, dcAddr, bs, st, imgh);
    const pr = okStubs && run_one("/c_panic_rel.efi", efiAborted, uc6Addr, dcAddr, bs, st, imgh);
    const br = okStubs && run_one("/c_bounds_rel.efi", efiAborted, uc6Addr, dcAddr, bs, st, imgh);
    print("REG_NORM_DBG="); println(nd);
    print("REG_PANIC_DBG="); println(pd);
    print("REG_BOUNDS_DBG="); println(bd);
    print("REG_NORM_REL="); println(nr);
    print("REG_PANIC_REL="); println(pr);
    print("REG_BOUNDS_REL="); println(br);
    println("DIRECT_REGS_DONE");
    uefi.shutdown();
}}
'''


def test_direct_caller_reg_preservation(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    files: dict[str, bytes] = {}
    for kind in ("norm", "panic", "bounds"):
        child_src = make_reg_child_src(arch, kind)
        for mode, flags in (("dbg", []), ("rel", ["--release"])):
            efi = build_efi(compiler, tmp, f"reg_{kind}_{mode}", target, child_src, extra_flags=flags)
            files[f"/c_{kind}_{mode}.efi"] = efi.read_bytes()
    parent_efi = build_efi(compiler, tmp, "reg_parent", target, make_direct_caller_parent_src(arch))
    rc, raw, _ = uefi_qemu.run_efi(arch, str(parent_efi), files=files, timeout=45.0)
    txt = clean_out(raw)
    for needle in (
        "REG_NORM_DBG=true",
        "REG_PANIC_DBG=true",
        "REG_BOUNDS_DBG=true",
        "REG_NORM_REL=true",
        "REG_PANIC_REL=true",
        "REG_BOUNDS_REL=true",
        "DIRECT_REGS_DONE",
    ):
        if needle not in txt:
            raise AssertionError(f"direct_caller_reg_preservation ({arch}): missing {needle!r} (rc={rc}):\n{txt[-1000:]}")
    if rc != 0:
        raise AssertionError(f"direct_caller_reg_preservation ({arch}): expected rc=0, got {rc}")
    print(f"PASS direct_caller_reg_preservation ({arch}, debug & release, #641/#726)")


# ---------------------------------------------------------------------------
# 3. bootImage UTF-8 LoadOptions (#173), UnloadImage cleanup (#548, #724)
# ---------------------------------------------------------------------------
CHILD_BOOT_SRC = r'''
import * as uefi from "uefi";
function main() {
    const cmd = uefi.cmdline();
    print("CHILD_RAN:");
    print("EQ="); println(cmd == "é ไ 😀");
}
'''

PARENT_BOOT_X64 = f'''
import * as uefi from "uefi";

function dummy_call(): i64 {{ return 0; }}
function holder_uc6() {{
    unsafe {{ asm("{asm_bytes(TAG_UC6_BYTES + UC6_X64_BYTES)}"); }}
}}
function find_stub(base: i64, tag: i64): i64 {{
    let off: i64 = 0;
    while (off < 256) {{
        let v: i64 = 0;
        unsafe {{ v = memRead(base + off); }}
        if (v == tag) {{ return base + off + 8; }}
        off += 1;
    }}
    return 0;
}}
function w4(a: i64, b0: i64, b1: i64, b2: i64, b3: i64) {{
    unsafe {{ memWrite8(a+0, b0); memWrite8(a+1, b1); memWrite8(a+2, b2); memWrite8(a+3, b3); }}
}}
function main() {{
    uefi.setWatchdog(0);
    const stOk = uefi.bootImage("/child.efi", "é ไ 😀");
    print("BOOT_OK="); println(stOk == 0);

    // #724: real LoadImage thunk that loads image then returns EFI_SECURITY_VIOLATION
    let bs: i64 = 0;
    let origLoad: i64 = 0;
    let codePg: i64 = 0;
    let uc6: () => i64 = dummy_call;
    let ctx: i64[8] = [0, 0, 0, 0, 0, 0, 0, 0];
    let pgOut: i64[1] = [0];
    unsafe {{
        bs = memRead(uefi.systemTable() + 96);
        origLoad = memRead(bs + 0xC8);
        const uc6Addr = find_stub(fnPtr(holder_uc6), {TAG_UC6_VAL});
        memWrite(addrOf(uc6), uc6Addr);
        memWrite(addrOf(uc6) + 8, addrOf(ctx));
        // AllocatePages(AllocateAnyPages=0, EfiLoaderCode=1, 1, &pgOut)
        ctx[0] = memRead(bs + 0x28);
        ctx[1] = 0; ctx[2] = 1; ctx[3] = 1; ctx[4] = addrOf(pgOut);
        uc6();
        codePg = pgOut[0];
        const thunk = codePg;
        w4(thunk + 0,  0x48, 0x83, 0xEC, 0x38);
        w4(thunk + 4,  0x48, 0x8B, 0x44, 0x24);
        w4(thunk + 8,  0x60, 0x48, 0x89, 0x44);
        w4(thunk + 12, 0x24, 0x20, 0x48, 0x8B);
        w4(thunk + 16, 0x44, 0x24, 0x68, 0x48);
        w4(thunk + 20, 0x89, 0x44, 0x24, 0x28);
        memWrite8(thunk + 24, 0x48); memWrite8(thunk + 25, 0xB8);
        memWrite(thunk + 26, origLoad);
        memWrite8(thunk + 34, 0xFF); memWrite8(thunk + 35, 0xD0);
        memWrite8(thunk + 36, 0x48); memWrite8(thunk + 37, 0xB8);
        memWrite(thunk + 38, -9223372036854775782);
        w4(thunk + 46, 0x48, 0x83, 0xC4, 0x38);
        memWrite8(thunk + 50, 0xC3);
        memWrite(bs + 0xC8, thunk);
    }}
    let svCnt: i64 = 0;
    for (let i: i64 = 0; i < 10; i++) {{
        if (uefi.bootImage("/child.efi", "x") == -9223372036854775782) {{ svCnt += 1; }}
    }}
    unsafe {{ memWrite(bs + 0xC8, origLoad); }}
    print("SV_10="); println(svCnt);

    // #548: deterministic AllocatePool failure on LoadOptions (12345B -> 24692B UTF-16LE)
    // Verifies bootImage returns EFI_OUT_OF_RESOURCES, calls UnloadImage, and does NOT run child.
    const cmd12k = "a".repeat(12345);
    let stOom: i64 = 0;
    let oomHits: i64 = 0;
    let unloadHits: i64 = 0;
    unsafe {{
        const origAlloc = memRead(bs + 0x40);
        const origUnload = memRead(bs + 0xE0);
        const state = codePg + 512;
        memWrite(state + 0, origAlloc);
        memWrite(state + 8, 24692); // (12345 + 1) * 2
        memWrite(state + 16, 0);
        memWrite(state + 24, origUnload);
        memWrite(state + 32, 0);

        // alloc_hook_x64 at codePg + 128 (34B)
        const ah = codePg + 128;
        memWrite8(ah + 0, 0x49); memWrite8(ah + 1, 0xBA); memWrite(ah + 2, state);
        w4(ah + 10, 0x49, 0x3B, 0x52, 0x08);
        w4(ah + 14, 0x75, 0x0F, 0x49, 0xFF);
        w4(ah + 18, 0x42, 0x10, 0x48, 0xB8);
        memWrite(ah + 22, -9223372036854775799); // EFI_OUT_OF_RESOURCES
        w4(ah + 30, 0xC3, 0x41, 0xFF, 0x22);

        // unload_hook_x64 at codePg + 192 (18B)
        const uh = codePg + 192;
        memWrite8(uh + 0, 0x49); memWrite8(uh + 1, 0xBA); memWrite(uh + 2, state);
        w4(uh + 10, 0x49, 0xFF, 0x42, 0x20);
        w4(uh + 14, 0x41, 0xFF, 0x62, 0x18);

        memWrite(bs + 0x40, ah);
        memWrite(bs + 0xE0, uh);
        stOom = uefi.bootImage("/child.efi", cmd12k);
        memWrite(bs + 0x40, origAlloc);
        memWrite(bs + 0xE0, origUnload);
        oomHits = memRead(state + 16);
        unloadHits = memRead(state + 32);
        uefi.freePages(codePg, 1);
    }}
    print("OOM_NZ="); println(stOom == -9223372036854775799);
    print("OOM_CLEANUP="); println(oomHits == 1 && unloadHits == 1);
    print("MISS_NZ="); println(uefi.bootImage("/missing_child.efi", "") != 0);
    println("BOOT_DONE");
    uefi.shutdown();
}}
'''

PARENT_BOOT_A64 = f'''
import * as uefi from "uefi";

function dummy_call(): i64 {{ return 0; }}
function holder_uc6() {{
    unsafe {{ asm("{asm_bytes(TAG_UC6_BYTES + UC6_A64_BYTES)}"); }}
}}
function holder_ic() {{
    unsafe {{ asm("{asm_bytes(TAG_IC_BYTES + ICACHE_A64_BYTES)}"); }}
}}
function find_stub(base: i64, tag: i64): i64 {{
    let off: i64 = 0;
    while (off < 256) {{
        let v: i64 = 0;
        unsafe {{ v = memRead(base + off); }}
        if (v == tag) {{ return base + off + 8; }}
        off += 4;
    }}
    return 0;
}}
function fake_load_sv(bp: i64, ph: i64, dp: i64, sb: i64, ss: i64, outH: i64): i64 {{
    unsafe {{ memWrite(outH, 0x12345678); }}
    return -9223372036854775782; // EFI_SECURITY_VIOLATION
}}
function fake_unload_chk(h: i64): i64 {{
    if (h == 0x12345678) {{ println("UNLOADED_SV=true"); }}
    return 0;
}}

function main() {{
    uefi.setWatchdog(0);
    const stOk = uefi.bootImage("/child.efi", "é ไ 😀");
    print("BOOT_OK="); println(stOk == 0);

    let svOk = false;
    unsafe {{
        const bs = memRead(uefi.systemTable() + 96);
        const origLoad = memRead(bs + 0xC8);
        const origUnload = memRead(bs + 0xE0);
        memWrite(bs + 0xC8, fnPtr(fake_load_sv));
        memWrite(bs + 0xE0, fnPtr(fake_unload_chk));
        svOk = uefi.bootImage("/child.efi", "x") == -9223372036854775782;
        memWrite(bs + 0xC8, origLoad);
        memWrite(bs + 0xE0, origUnload);
    }}
    print("SV_OK="); println(svOk);

    // #548: deterministic AllocatePool failure on LoadOptions (12345B -> 24692B UTF-16LE)
    // Uses EfiLoaderCode + icache clean, avoiding firmware-dependent 80 MiB heap pressure.
    const cmd12k = "a".repeat(12345);
    let stOom: i64 = 0;
    let oomHits: i64 = 0;
    let unloadHits: i64 = 0;
    let uc6: () => i64 = dummy_call;
    let ic: () => i64 = dummy_call;
    let ctx: i64[8] = [0, 0, 0, 0, 0, 0, 0, 0];
    let pgOut: i64[1] = [0];
    unsafe {{
        const bs = memRead(uefi.systemTable() + 96);
        const origAlloc = memRead(bs + 0x40);
        const origUnload = memRead(bs + 0xE0);
        const uc6Addr = find_stub(fnPtr(holder_uc6), {TAG_UC6_VAL});
        const icAddr = find_stub(fnPtr(holder_ic), {TAG_IC_VAL});
        memWrite(addrOf(uc6), uc6Addr);
        memWrite(addrOf(uc6) + 8, addrOf(ctx));
        memWrite(addrOf(ic), icAddr);
        memWrite(addrOf(ic) + 8, addrOf(pgOut));

        // AllocatePages(AllocateAnyPages=0, EfiLoaderCode=1, 1, &pgOut)
        ctx[0] = memRead(bs + 0x28);
        ctx[1] = 0; ctx[2] = 1; ctx[3] = 1; ctx[4] = addrOf(pgOut);
        uc6();
        const codePg = pgOut[0];
        const state = codePg + 512;
        memWrite(state + 0, origAlloc);
        memWrite(state + 8, 24692); // (12345 + 1) * 2
        memWrite(state + 16, 0);
        memWrite(state + 24, origUnload);
        memWrite(state + 32, 0);

        // alloc_hook_a64 at codePg + 0 (12 insns + 8B state ptr)
        const ah = codePg + 0;
        memWrite32(ah + 0,  0x58000189); // ldr x9, .+48
        memWrite32(ah + 4,  0xF940052A); // ldr x10, [x9, #8]
        memWrite32(ah + 8,  0xEB0A003F); // cmp x1, x10
        memWrite32(ah + 12, 0x540000E1); // b.ne .+28
        memWrite32(ah + 16, 0xF940092A); // ldr x10, [x9, #16]
        memWrite32(ah + 20, 0x9100054A); // add x10, x10, #1
        memWrite32(ah + 24, 0xF900092A); // str x10, [x9, #16]
        memWrite32(ah + 28, 0xD2800120); // mov x0, #9
        memWrite32(ah + 32, 0xF2F00000); // movk x0, #0x8000, lsl #48
        memWrite32(ah + 36, 0xD65F03C0); // ret
        memWrite32(ah + 40, 0xF9400130); // ldr x16, [x9, #0]
        memWrite32(ah + 44, 0xD61F0200); // br x16
        memWrite(ah + 48, state);

        // unload_hook_a64 at codePg + 64 (6 insns + 8B state ptr)
        const uh = codePg + 64;
        memWrite32(uh + 0,  0x580000C9); // ldr x9, .+24
        memWrite32(uh + 4,  0xF940112A); // ldr x10, [x9, #32]
        memWrite32(uh + 8,  0x9100054A); // add x10, x10, #1
        memWrite32(uh + 12, 0xF900112A); // str x10, [x9, #32]
        memWrite32(uh + 16, 0xF9400D30); // ldr x16, [x9, #24]
        memWrite32(uh + 20, 0xD61F0200); // br x16
        memWrite(uh + 24, state);

        ic(); // clean D-cache & invalidate I-cache for codePg
        memWrite(bs + 0x40, ah);
        memWrite(bs + 0xE0, uh);
        stOom = uefi.bootImage("/child.efi", cmd12k);
        memWrite(bs + 0x40, origAlloc);
        memWrite(bs + 0xE0, origUnload);
        oomHits = memRead(state + 16);
        unloadHits = memRead(state + 32);
        uefi.freePages(codePg, 1);
    }}
    print("OOM_NZ="); println(stOom == -9223372036854775799);
    print("OOM_CLEANUP="); println(oomHits == 1 && unloadHits == 1);
    print("MISS_NZ="); println(uefi.bootImage("/missing_child.efi", "") != 0);
    println("BOOT_DONE");
    uefi.shutdown();
}}
'''


def test_boot_image_cleanup(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    child_efi = build_efi(compiler, tmp, "boot_child", target, CHILD_BOOT_SRC)
    parent_src = PARENT_BOOT_X64 if arch == "x64" else PARENT_BOOT_A64
    parent_efi = build_efi(compiler, tmp, "boot_parent", target, parent_src)
    rc, raw, _ = uefi_qemu.run_efi(
        arch, str(parent_efi),
        files={"/child.efi": child_efi.read_bytes()},
        mem="256M", timeout=45.0,
    )
    txt = clean_out(raw)
    want = ["CHILD_RAN:EQ=true", "BOOT_OK=true", "OOM_NZ=true", "OOM_CLEANUP=true", "MISS_NZ=true", "BOOT_DONE"]
    if arch == "x64":
        want.append("SV_10=10")
    else:
        want.extend(["UNLOADED_SV=true", "SV_OK=true"])
    for w in want:
        if w not in txt:
            raise AssertionError(f"boot_image_cleanup ({arch}): missing {w!r} (rc={rc}):\n{txt[-800:]}")
    if txt.count("CHILD_RAN:") != 1:
        raise AssertionError(f"boot_image_cleanup ({arch}): child ran {txt.count('CHILD_RAN:')} times (expected 1):\n{txt}")
    if rc != 0:
        raise AssertionError(f"boot_image_cleanup ({arch}): expected rc=0 after shutdown, got {rc}:\n{txt[-800:]}")
    print(f"PASS boot_image_cleanup ({arch})")


# ---------------------------------------------------------------------------
# 4. #174 oversized readFile returns null without trapping
# ---------------------------------------------------------------------------
OOM_READ_SRC = r'''
import * as uefi from "uefi";
function main() {
    uefi.setWatchdog(0);
    const sz = uefi.fileSize("/big.bin");
    const r = uefi.readFile("/big.bin");
    print("OOM_SZ="); println(sz);
    print("OOM_NULL="); println(r == null);
    uefi.shutdown();
}
'''


def test_readfile_oom_null(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    efi = build_efi(compiler, tmp, "oom_read", target, OOM_READ_SRC)
    if arch == "x64":
        mem, file_mb, img_mb = "96M", 64, 72
    else:
        mem, file_mb, img_mb = "160M", 150, 160
    big_path = tmp / f"big_{arch}.bin"
    with open(big_path, "wb") as f:
        f.truncate(file_mb * 1024 * 1024)
    img = tmp / f"oom_{arch}.img"
    with open(img, "wb") as f:
        f.truncate(img_mb * 1024 * 1024)
    subprocess.run(["mkfs.vfat", "-F", "32", str(img)], check=True, capture_output=True)
    subprocess.run(["mmd", "-i", str(img), "::/EFI", "::/EFI/BOOT"], check=True)
    boot_name = "BOOTX64.EFI" if arch == "x64" else "BOOTAA64.EFI"
    subprocess.run(["mcopy", "-i", str(img), str(efi), f"::/EFI/BOOT/{boot_name}"], check=True)
    subprocess.run(["mcopy", "-i", str(img), str(big_path), "::/big.bin"], check=True)
    big_path.unlink()

    rc, raw, _ = uefi_qemu.run_fat_image(arch, str(img), ramfb=False, snapshot_vars=True, mem=mem, timeout=45.0)
    txt = clean_out(raw)
    img.unlink()
    if f"OOM_SZ={file_mb * 1024 * 1024}" not in txt or "OOM_NULL=true" not in txt or rc != 0:
        raise AssertionError(f"readfile_oom_null ({arch}): failed rc={rc}:\n{txt[-800:]}")
    print(f"PASS readfile_oom_null ({arch})")


# ---------------------------------------------------------------------------
# 5. #202 exitBootServicesMap + #76 post-EBS println/Vec drop/panic & normal return
# ---------------------------------------------------------------------------
EBS_TEMPLATE = r'''
import * as uefi from "uefi";

function fake_ebs_fail(a: i64, b: i64): i64 {
    return -9223372036854775806; // EFI_INVALID_PARAMETER
}

__SERIAL_HELPERS__

function puts_raw(s: str) {
    for (let i: i64 = 0; i < s.len(); i++) { putc_raw(s[i] as i64); }
}
function putint_raw(v: i64) {
    let n = v;
    if (n < 0) { putc_raw(45); n = -n; }
    if (n == 0) { putc_raw(48); return; }
    let buf: i64[24] = [0; 24];
    let k: i64 = 0;
    while (n > 0) { buf[k] = 48 + (n % 10); n = n / 10; k += 1; }
    while (k > 0) { k -= 1; putc_raw(buf[k]); }
}

function exit_and_drop_vec(m: i64[]): i64 {
    let v = Vec<i64>.new();
    v.push(11);
    v.push(22);
    let st: i64 = -1;
    unsafe { st = uefi.exitBootServicesMap(m); }
    // Returning here auto-drops `v`; post-EBS drop must skip FreePool (#76).
    return st;
}

function main() {
    uefi.setWatchdog(0);
    let shortM: i64[3] = [0, 0, 0];
    let rShort: i64 = 0;
    unsafe { rShort = uefi.exitBootServicesMap(shortM); }
    print("SHORT="); println(rShort);

    let m: i64[4] = [0, 0, 0, 0];
    let rRefused: i64 = 0;
    unsafe {
        const bs = memRead(uefi.systemTable() + 96);
        const origEbs = memRead(bs + 0xE8);
        memWrite(bs + 0xE8, fnPtr(fake_ebs_fail));
        rRefused = uefi.exitBootServicesMap(m);
        memWrite(bs + 0xE8, origEbs);
    }
    print("REFUSED="); println(rRefused != 0);

    const st = exit_and_drop_vec(m);
    let st2: i64 = 0;
    unsafe { st2 = uefi.exitBootServicesMap(m); }

    // Post-EBS println must be a safe no-op (#76).
    println("THIS_MUST_BE_NOOP");

    const ptr = m[0];
    const sz = m[1];
    const dsz = m[2];
    const dver = m[3];
    let conv: i64 = 0;
    if (st == 0 && dsz > 0 && (sz % dsz) == 0) {
        let off: i64 = 0;
        while (off < sz) {
            let ty: i64 = 0;
            unsafe { ty = memRead32(ptr + off) as i64; }
            if (ty == 7) { conv += 1; }
            off += dsz;
        }
    }
    puts_raw("__EBS_TAG__ st="); putint_raw(st);
    puts_raw(" st2="); putint_raw(st2);
    puts_raw(" rem="); putint_raw(sz % dsz);
    puts_raw(" dsz="); putint_raw(dsz);
    puts_raw(" ver="); putint_raw(dver);
    puts_raw(" conv="); putint_raw(conv);
    putc_raw(10);

    __EBS_FINISH__
}
'''

X64_SERIAL = r'''
function putc_raw(c: i64) {
    unsafe {
        while ((inb(0x3FD) & 0x20) == 0) {}
        outb(0x3F8, c as u8);
    }
}
'''

A64_SERIAL = r'''
function putc_raw(c: i64) {
    unsafe {
        memWrite8(0x09000000, c);
    }
}
'''


def test_exit_boot_services_and_post_ebs(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    serial = X64_SERIAL if arch == "x64" else A64_SERIAL
    cases = (
        ("panic", "EBS_MAP_OK", 'panic("post-ebs-shutdown");'),
        ("normal_return", "EBS_RET_OK", "// Fall through main() after ExitBootServices -> ResetSystem(Shutdown) (#76)."),
    )
    for case_name, tag, finish in cases:
        src = (
            EBS_TEMPLATE
            .replace("__SERIAL_HELPERS__", serial)
            .replace("__EBS_TAG__", tag)
            .replace("__EBS_FINISH__", finish)
        )
        efi = build_efi(compiler, tmp, f"ebs_{case_name}", target, src)
        rc, raw, _ = uefi_qemu.run_efi(arch, str(efi), timeout=35.0)
        txt = clean_out(raw)
        if (
            "SHORT=-1" not in txt
            or "REFUSED=true" not in txt
            or f"{tag} st=0 st2=-1 rem=0 " not in txt
            or "THIS_MUST_BE_NOOP" in txt
            or rc != 0
        ):
            raise AssertionError(f"exit_boot_services ({arch}, {case_name}): rc={rc}:\n{txt[-800:]}")
        line = [ln.strip() for ln in txt.splitlines() if tag in ln][0]
        conv = int(line.split("conv=")[1].split()[0])
        assert conv >= 1, f"expected conv >= 1 in {line!r}"
        print(f"PASS exit_boot_services_and_post_ebs ({arch}, {case_name}: {line})")


# ---------------------------------------------------------------------------
# 6. #324 uefi_hello keypress shutdown & #325 uefi_selftest auto/rerun/fail
# ---------------------------------------------------------------------------
def test_examples_hello_and_selftest(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    # #324: uefi_hello prints RAM line and powers off on keypress
    hello_src = (ROOT / "examples" / "uefi_hello" / "src" / "main.lm").read_text(encoding="utf-8")
    hello_efi = build_efi(compiler, tmp, "uefi_hello_ex", target, hello_src)
    sent = [False]

    def on_hello(clean: str, mfd: int) -> None:
        if not sent[0] and "Press any key to shut down..." in clean:
            sent[0] = True
            os.write(mfd, b"x")

    rc, raw, _ = uefi_qemu.run_efi(arch, str(hello_efi), use_pty=True, on_output=on_hello, timeout=35.0)
    txt = clean_out(raw)
    if rc != 0 or "RAM:" not in txt or "Press any key to shut down..." not in txt or not sent[0]:
        raise AssertionError(f"#324 uefi_hello ({arch}) failed rc={rc} sent={sent[0]}:\n{txt[-600:]}")

    # #325a: uefi_selftest with stale /luma_st leftover + /luma_selftest_auto powers off cleanly
    st_src = (ROOT / "examples" / "uefi_selftest" / "src" / "main.lm").read_text(encoding="utf-8")
    st_efi = build_efi(compiler, tmp, "uefi_selftest_ex", target, st_src)
    img = make_fat_img(
        tmp, arch, "selftest_auto", st_efi,
        dirs=["/luma_st"],
        files={"/luma_st/stale.txt": b"leftover", "/luma_selftest_auto": b"1"},
        size_mb=36,
    )
    rc, raw, _ = uefi_qemu.run_fat_image(arch, str(img), ramfb=True, snapshot_vars=True, timeout=45.0)
    txt = clean_out(raw)
    if rc != 0 or "ALL UEFI CHECKS PASSED" not in txt or "[FAIL]" in txt:
        raise AssertionError(f"#325 selftest auto+rerun ({arch}) failed rc={rc}:\n{txt[-1200:]}")

    # #325b: mutated selftest (forced NVRAM failure + wrong GOP color) fails BOTH lines cleanly
    bad_src = st_src.replace(
        "uefi.gopFillRect(0, 0, 8, 8, 0x00123456);",
        "uefi.gopFillRect(0, 0, 8, 8, 0x00FF0000);",
    ).replace(
        'const nvInit = uefi.getVar("LumaSelfTest") == null;',
        'uefi.setVar("LumaSelfTest", "old");\n    const nvInit = uefi.getVar("LumaSelfTest") == null;',
    )
    bad_efi = build_efi(compiler, tmp, "uefi_selftest_bad", target, bad_src)
    bad_img = make_fat_img(
        tmp, arch, "selftest_bad", bad_efi,
        files={"/luma_selftest_auto": b"1"},
        size_mb=36,
    )
    rc, raw, _ = uefi_qemu.run_fat_image(arch, str(bad_img), ramfb=True, snapshot_vars=True, timeout=45.0)
    txt = clean_out(raw)
    gop_lines = [l for l in txt.splitlines() if "GOP modes, Blt & framebuffer" in l]
    nv_lines = [l for l in txt.splitlines() if "NVRAM variables & Secure Boot" in l]
    if rc != 0 or not gop_lines or "[FAIL]" not in gop_lines[0]:
        raise AssertionError(f"#325 wrong GOP color should FAIL ({arch}): {gop_lines!r}\n{txt[-1000:]}")
    if not nv_lines or "[FAIL]" not in nv_lines[0] or "OK" in nv_lines[0]:
        raise AssertionError(f"#325 forced NVRAM fail must say FAIL without OK ({arch}): {nv_lines!r}\n{txt[-1000:]}")
    print(f"PASS examples_hello_and_selftest ({arch})")


def test_x64_nested_align_release(compiler: Path, tmp: Path) -> None:
    src = f'''
import * as uefi from "uefi";

function chk_nested_tpt(tag: i64, hr1: i64, pg: i64, hr2: i64): i64 {{
    if (tag != 7 || hr1 < 0 || hr1 > 23 || hr2 < 0 || hr2 > 23 || pg == 0) {{ return 0; }}
    unsafe {{ uefi.freePages(pg, 1); }}
    return 1;
}}
function chk_nested_ptp(tag: i64, pg1: i64, hr: i64, pg2: i64): i64 {{
    if (tag != 9 || hr < 0 || hr > 23 || pg1 == 0 || pg2 == 0) {{ return 0; }}
    unsafe {{ uefi.freePages(pg1, 1); uefi.freePages(pg2, 1); }}
    return 1;
}}
function chk_nested_proto(tag: i64, proto: i64, hr: i64): i64 {{
    if (tag != 11 || proto == 0 || hr < 0 || hr > 23) {{ return 0; }}
    return 1;
}}
{X64_ALIGN_HELPERS}
function main() {{
    uefi.setWatchdog(0);
    let nestedAlignOk = false;
{X64_ALIGN_RUN}
    print("NESTED_ALIGN_REL_OK="); println(nestedAlignOk);
    uefi.shutdown();
}}
'''
    efi = build_efi(compiler, tmp, "nested_align_rel", "uefi", src, extra_flags=["--release"])
    rc, raw, _ = uefi_qemu.run_efi("x64", str(efi), timeout=35.0)
    txt = clean_out(raw)
    if "NESTED_ALIGN_REL_OK=true" not in txt or rc != 0:
        raise AssertionError(f"x64_nested_align_release failed (rc={rc}):\n{txt[-800:]}")
    print("PASS x64_nested_align (release, #213)")


def main() -> int:
    compiler = Path(sys.argv[1]).resolve()
    missing = uefi_qemu.missing_tools(["x64", "a64"], need_fat_tools=True)
    if missing:
        msg = f"UEFI hardening tests skipped (missing: {', '.join(missing)})"
        if os.environ.get("CI") == "true":
            sys.stderr.write(f"FAIL: {msg}\n")
            return 1
        print(f"SKIP: {msg}")
        return 0

    with tempfile.TemporaryDirectory(prefix="luma_uefi_hard_") as td:
        tmp = Path(td)
        test_cli_defaults_and_fallback(compiler, tmp)
        test_arm64_rand_vec_copy_debug_and_release(compiler, tmp)
        test_x64_nested_align_release(compiler, tmp)
        for arch, target in (("x64", "uefi"), ("a64", "uefi-arm64")):
            test_core_runtime_and_fs(compiler, tmp, arch, target)
            test_direct_caller_reg_preservation(compiler, tmp, arch, target)
            test_boot_image_cleanup(compiler, tmp, arch, target)
            test_readfile_oom_null(compiler, tmp, arch, target)
            test_exit_boot_services_and_post_ebs(compiler, tmp, arch, target)
            test_examples_hello_and_selftest(compiler, tmp, arch, target)

    print("PASS uefi_hardening: all x86_64 and AArch64 UEFI hardening regressions passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
