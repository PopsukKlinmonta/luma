#!/usr/bin/env python3
"""Permanent regression tests for UEFI x86_64 and AArch64 hardening fixes.

Covers:
  - CLI defaults (#575) & luma test host fallback (#603)
  - Post-ExitBootServices runtime safety (#76) & exitBootServicesMap (#202)
  - WaitKey error handling (#727), GOP clipping (#533), GOP cache (#825), atomic time (#643)
  - bootImage UnloadImage cleanup on LoadImage/cmdline failure (#548, #724)
  - UTF-8 / surrogate / long LFN paths & cmdline (#173, #642, #802)
  - String arena reuse & OOM null return (#174), readFileBytesAt (#725), Flush errors (#646)
  - Float callee-saved registers & stack alignment (#213, #215, #641, #726)
  - ARM64 rand loop purity (#221) & json.minify reload (#618)
  - Console >U+FFFF replacement (#824) & memoryBytes (#812)
  - uefi_hello keypress shutdown (#324) & uefi_selftest auto/rerun/failure checks (#325)
"""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
import uefi_qemu  # noqa: E402


def build_efi(compiler: Path, tmp: Path, name: str, target: str, source: str) -> Path:
    src = tmp / f"{name}.lm"
    out = tmp / f"{name}_{target}.efi"
    src.write_text(source, encoding="utf-8")
    res = subprocess.run(
        [str(compiler), "build", "--target", target, str(src), "-o", str(out)],
        capture_output=True, text=True, timeout=30,
    )
    if res.returncode != 0:
        raise AssertionError(f"build failed ({name}, {target}):\n{res.stdout}\n{res.stderr}")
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
# 2. Core runtime, GOP, RTC, WaitKey, UTF-8/LFN FS, Flush, Arena, Stdlib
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

function main() {
    uefi.setWatchdog(0);

    // #213, #215, #641, #726: f64 values live across UEFI calls & float print
    const f1: f64 = 3.1415926535;
    const f2: f64 = 2.7182818284;
    const f3: f64 = 1.4142135623;
    const f4: f64 = 9876.54321;

    // #533: GOP clipping + edge/offscreen/i64.MAX + #825 GOP cache & mode switch
    const gw = uefi.gopWidth();
    const gh = uefi.gopHeight();
    uefi.gopFillRect(-10, -10, 20, 20, 0x00112233);
    uefi.gopFillRect(gw - 4, gh - 4, 20, 20, 0x00445566);
    uefi.gopFillRect(gw + 10, gh + 10, 10, 10, 0x00778899);
    uefi.gopFillRect(0, 0, 4, 9223372036854775807, 0x00AABBCC);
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
    print("GOP_CLIP_CACHE="); println(modeCacheOk);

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

    // #221 (rand loop with string concat) & #618 (json.minify >4KiB string)
    rand.seed(7);
    let rAcc: i64 = 0;
    for (let i: i64 = 0; i < 10; i++) {
        const r = rand.u64();
        const s = "k" + i.toString();
        if (s.len() > 0 && (r & 1) == 0) { rAcc += 1; }
    }
    const bigJson = "{ \"k\" : \"" + "z".repeat(5000) + "\" , \"n\" : 42 }";
    const minJ = json.minify(bigJson);
    const jsonOk = minJ.len() == 5015 && minJ.startsWith("{\"k\":\"zzz") && minJ.endsWith("\",\"n\":42}");
    print("RAND_JSON_OK="); println(rAcc >= 0 && jsonOk);

    println("CORE_ALL_DONE");
    uefi.shutdown();
}
'''


def make_core_src(arch: str) -> str:
    if arch == "a64":
        return (
            CORE_COMMON_SRC
            .replace("__HOOK_OPEN_INSTALL__", "memWrite(pg + 8, fnPtr(fake_open));")
            .replace("__HOOK_OV_INSTALL__", "memWrite(sfs + 8, fnPtr(fake_open_vol));")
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
        "GOP_CLIP_CACHE=true",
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
        "RAND_JSON_OK=true",
        "CORE_ALL_DONE",
    ):
        if needle not in txt:
            raise AssertionError(f"core_runtime_and_fs ({arch}): missing {needle!r} (rc={rc}, err={err[:200]!r}):\n{txt[-1200:]}")
    if rc != 0:
        raise AssertionError(f"core_runtime_and_fs ({arch}): expected rc=0, got {rc}")
    print(f"PASS core_runtime_and_fs ({arch})")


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

PARENT_BOOT_X64 = r'''
import * as uefi from "uefi";
function w4(a: i64, b0: i64, b1: i64, b2: i64, b3: i64) {
    unsafe { memWrite8(a+0, b0); memWrite8(a+1, b1); memWrite8(a+2, b2); memWrite8(a+3, b3); }
}
function main() {
    uefi.setWatchdog(0);
    const stOk = uefi.bootImage("/child.efi", "é ไ 😀");
    print("BOOT_OK="); println(stOk == 0);

    // #724: real LoadImage thunk that loads image then returns EFI_SECURITY_VIOLATION
    let bs: i64 = 0;
    let origLoad: i64 = 0;
    let thunk: i64 = 0;
    unsafe {
        bs = memRead(uefi.systemTable() + 96);
        origLoad = memRead(bs + 0xC8);
        thunk = uefi.allocatePages(1);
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
    }
    let svCnt: i64 = 0;
    for (let i: i64 = 0; i < 10; i++) {
        if (uefi.bootImage("/child.efi", "x") == -9223372036854775782) { svCnt += 1; }
    }
    unsafe { memWrite(bs + 0xC8, origLoad); uefi.freePages(thunk, 1); }
    print("SV_10="); println(svCnt);

    // #548: 80 MiB cmdline -> 160 MiB UTF-16 fails AllocatePool -> child NOT run, non-zero return
    const big = "0123456789abcdef".repeat(5242880);
    const stOom = uefi.bootImage("/child.efi", big);
    print("OOM_NZ="); println(stOom != 0);
    print("MISS_NZ="); println(uefi.bootImage("/missing_child.efi", "") != 0);
    println("BOOT_DONE");
    uefi.shutdown();
}
'''

PARENT_BOOT_A64 = r'''
import * as uefi from "uefi";

function fake_load_sv(bp: i64, ph: i64, dp: i64, sb: i64, ss: i64, outH: i64): i64 {
    unsafe { memWrite(outH, 0x12345678); }
    return -9223372036854775782; // EFI_SECURITY_VIOLATION
}
function fake_unload_chk(h: i64): i64 {
    if (h == 0x12345678) { println("UNLOADED_SV=true"); }
    return 0;
}

function main() {
    uefi.setWatchdog(0);
    const stOk = uefi.bootImage("/child.efi", "é ไ 😀");
    print("BOOT_OK="); println(stOk == 0);

    let svOk = false;
    unsafe {
        const bs = memRead(uefi.systemTable() + 96);
        const origLoad = memRead(bs + 0xC8);
        const origUnload = memRead(bs + 0xE0);
        memWrite(bs + 0xC8, fnPtr(fake_load_sv));
        memWrite(bs + 0xE0, fnPtr(fake_unload_chk));
        svOk = uefi.bootImage("/child.efi", "x") == -9223372036854775782;
        memWrite(bs + 0xC8, origLoad);
        memWrite(bs + 0xE0, origUnload);
    }
    print("SV_OK="); println(svOk);

    // #548: 80 MiB cmdline -> 160 MiB UTF-16 fails AllocatePool -> child NOT run, non-zero return
    const big = "0123456789abcdef".repeat(5242880);
    const stOom = uefi.bootImage("/child.efi", big);
    print("OOM_NZ="); println(stOom != 0);
    print("MISS_NZ="); println(uefi.bootImage("/missing_child.efi", "") != 0);
    println("BOOT_DONE");
    uefi.shutdown();
}
'''


def test_boot_image_cleanup(compiler: Path, tmp: Path, arch: str, target: str) -> None:
    child_efi = build_efi(compiler, tmp, "boot_child", target, CHILD_BOOT_SRC)
    parent_src = PARENT_BOOT_X64 if arch == "x64" else PARENT_BOOT_A64
    parent_efi = build_efi(compiler, tmp, "boot_parent", target, parent_src)
    rc, raw, err = uefi_qemu.run_efi(
        arch, str(parent_efi),
        files={"/child.efi": child_efi.read_bytes()},
        mem="256M", timeout=45.0,
    )
    txt = clean_out(raw)
    want = ["CHILD_RAN:EQ=true", "BOOT_OK=true", "OOM_NZ=true", "MISS_NZ=true", "BOOT_DONE"]
    want.append("SV_10=10" if arch == "x64" else "UNLOADED_SV=true")
    for w in want:
        if w not in txt:
            raise AssertionError(f"boot_image_cleanup ({arch}): missing {w!r} (rc={rc}):\n{txt[-800:]}")
    if txt.count("CHILD_RAN:") != 1:
        raise AssertionError(f"boot_image_cleanup ({arch}): child ran {txt.count('CHILD_RAN:')} times (expected 1):\n{txt}")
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
# 5. #202 exitBootServicesMap + #76 post-EBS println/Vec drop/panic ResetSystem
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
    puts_raw("EBS_MAP_OK st="); putint_raw(st);
    puts_raw(" st2="); putint_raw(st2);
    puts_raw(" rem="); putint_raw(sz % dsz);
    puts_raw(" dsz="); putint_raw(dsz);
    puts_raw(" ver="); putint_raw(dver);
    puts_raw(" conv="); putint_raw(conv);
    putc_raw(10);

    // Post-EBS panic must shut down cleanly via RuntimeServices->ResetSystem (#76).
    panic("post-ebs-shutdown");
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
    src = EBS_TEMPLATE.replace("__SERIAL_HELPERS__", X64_SERIAL if arch == "x64" else A64_SERIAL)
    efi = build_efi(compiler, tmp, "ebs_map", target, src)
    rc, raw, _ = uefi_qemu.run_efi(arch, str(efi), timeout=35.0)
    txt = clean_out(raw)
    if (
        "SHORT=-1" not in txt
        or "REFUSED=true" not in txt
        or "EBS_MAP_OK st=0 st2=-1 rem=0 " not in txt
        or "THIS_MUST_BE_NOOP" in txt
        or rc != 0
    ):
        raise AssertionError(f"exit_boot_services ({arch}): rc={rc}:\n{txt[-800:]}")
    line = [ln.strip() for ln in txt.splitlines() if "EBS_MAP_OK" in ln][0]
    conv = int(line.split("conv=")[1].split()[0])
    assert conv >= 1, f"expected conv >= 1 in {line!r}"
    print(f"PASS exit_boot_services_and_post_ebs ({arch}: {line})")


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
        for arch, target in (("x64", "uefi"), ("a64", "uefi-arm64")):
            test_core_runtime_and_fs(compiler, tmp, arch, target)
            test_boot_image_cleanup(compiler, tmp, arch, target)
            test_readfile_oom_null(compiler, tmp, arch, target)
            test_exit_boot_services_and_post_ebs(compiler, tmp, arch, target)
            test_examples_hello_and_selftest(compiler, tmp, arch, target)

    print("PASS uefi_hardening: all x86_64 and AArch64 UEFI hardening regressions passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
