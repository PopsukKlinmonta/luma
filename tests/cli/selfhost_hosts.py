#!/usr/bin/env python3
"""Check compiler images built by tools/build_dist_compilers.sh with a self-hosted seed."""
import argparse
import os
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LINUX = {"x86": "i386", "arm32": "arm", "riscv32": "riscv32", "riscv64": "riscv64"}
LINUX_ELF = {
    "x86": (1, 3),
    "arm32": (1, 40),
    "riscv32": (1, 243),
    "riscv64": (2, 243),
    "arm64": (2, 183),
    "x86_64": (2, 62),
}
WINDOWS = {"x86_64": 0x8664, "x86": 0x14C, "arm64": 0xAA64, "arm32": 0x1C4}
VERSION = (ROOT / "VERSION").read_text().strip()

CALLS_LM = '''import * as fs from "fs";
import * as os from "os";
import * as files from "std/fs";
import { argc as count, argStr } from "std/os";
function main() {
    println(count());
    println(files.exists(argStr(0)));
    println(os.argc());
    println(os.argStr(1));
    println(os.argStr(2));
    println(os.argStr(3));
    println(os.argStr(4).len());
    println(fs.mkdir("scratch"));
    println(fs.exists("scratch"));
    println(os.chdir("scratch"));
    let buf: u8[4] = [42; 4];
    println(fs.writeBytes("tmp", buf, 4));
    println(fs.readBytes("tmp", buf));
    println(fs.remove("tmp"));
    println(fs.exists("tmp"));
    println(os.exec("exit 42"));
}
'''

CALLS_EXPECTED = [
    b"4", b"true", b"4", b"two words", b"", b'escaped"quote', b"0",
    b"0", b"true", b"0", b"4", b"4", b"0", b"false", b"42",
]

# Regression for #763: 32-bit hosts must preserve u32.MAX and 16+ digit f64 literals
# when cross-compiling for a 64-bit target, matching a 64-bit host image.
CONSTS_LM = '''function main() {
    println(u32.MAX as i64);
    println(3.141592653589793 == 3.141592653);
    println(123456789012.0 as i64);
}
'''

CONSTS_EXPECTED = [b"4294967295", b"false", b"123456789012"]

# Freestanding ARMv7 Thumb-2 kernel32 stand-ins using Linux ARM EABI syscalls so
# Linux CI can execute the self-hosted windows-arm32 runtime helper (windows_arm32.S)
# under qemu-arm even when Windows ARM64 runners lack ARM32 guest support (#420).
_WIN_ARM32_SHIM_C = r'''
typedef unsigned int u32;
typedef int i32;

static inline i32 sys1(i32 nr, i32 a0) {
    register i32 r0 __asm__("r0") = a0;
    register i32 r7 __asm__("r7") = nr;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r7) : "memory");
    return r0;
}

static inline i32 sys2(i32 nr, i32 a0, i32 a1) {
    register i32 r0 __asm__("r0") = a0;
    register i32 r1 __asm__("r1") = a1;
    register i32 r7 __asm__("r7") = nr;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r7) : "memory");
    return r0;
}

static inline i32 sys3(i32 nr, i32 a0, i32 a1, i32 a2) {
    register i32 r0 __asm__("r0") = a0;
    register i32 r1 __asm__("r1") = a1;
    register i32 r2 __asm__("r2") = a2;
    register i32 r7 __asm__("r7") = nr;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r7) : "memory");
    return r0;
}

static inline i32 sys4(i32 nr, i32 a0, i32 a1, i32 a2, i32 a3) {
    register i32 r0 __asm__("r0") = a0;
    register i32 r1 __asm__("r1") = a1;
    register i32 r2 __asm__("r2") = a2;
    register i32 r3 __asm__("r3") = a3;
    register i32 r7 __asm__("r7") = nr;
    __asm__ volatile("svc #0" : "+r"(r0) : "r"(r1), "r"(r2), "r"(r3), "r"(r7) : "memory");
    return r0;
}

static inline i32 sys6(i32 nr, i32 a0, i32 a1, i32 a2, i32 a3, i32 a4, i32 a5) {
    register i32 r0 __asm__("r0") = a0;
    register i32 r1 __asm__("r1") = a1;
    register i32 r2 __asm__("r2") = a2;
    register i32 r3 __asm__("r3") = a3;
    register i32 r4 __asm__("r4") = a4;
    register i32 r5 __asm__("r5") = a5;
    register i32 r7 __asm__("r7") = nr;
    __asm__ volatile("svc #0"
        : "+r"(r0)
        : "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5), "r"(r7)
        : "memory");
    return r0;
}

/* Keep globals initialized to non-zero so they reside in .data (not stripped .bss). */
static volatile i32 g_child_pid = -1;
static volatile u32 g_last_exit = 0xFFFFFFFFu;

extern const char *g_cmdline;

static void k32_ExitProcess(u32 code) {
    sys1(248, (i32)code);
    for (;;) {}
}

static i32 k32_GetStdHandle(i32 n) {
    if (n == -10) return 0;
    if (n == -11) return 1;
    if (n == -12) return 2;
    return -1;
}

static i32 k32_WriteFile(i32 h, const void *buf, u32 n, u32 *written, void *ov) {
    (void)ov;
    i32 r = sys3(4, h, (i32)buf, (i32)n);
    if (r < 0) return 0;
    if (written) *written = (u32)r;
    return 1;
}

static i32 k32_CreateFileA(const char *path, u32 access, u32 share, void *sec,
                           u32 disp, u32 flags, void *tmpl) {
    (void)access; (void)share; (void)sec; (void)flags; (void)tmpl;
    i32 oflags = (disp == 2) ? 0x241 : 0; /* CREATE_ALWAYS -> O_WRONLY|O_CREAT|O_TRUNC */
    i32 fd = sys3(5, (i32)path, oflags, 0644);
    return (fd < 0) ? -1 : fd;
}

static i32 k32_ReadFile(i32 h, void *buf, u32 n, u32 *got, void *ov) {
    (void)ov;
    i32 r = sys3(3, h, (i32)buf, (i32)n);
    if (r < 0) return 0;
    if (got) *got = (u32)r;
    return 1;
}

static i32 k32_CloseHandle(i32 h) {
    if ((u32)h >= 0x10000u) return 1;
    return sys1(6, h) == 0 ? 1 : 0;
}

static u32 k32_GetLastError(void) { return 0; }

static const char *k32_GetCommandLineA(void) { return g_cmdline; }

static u32 k32_GetFileAttributesA(const char *path) {
    return sys2(33, (i32)path, 0) == 0 ? 0x80u : 0xFFFFFFFFu;
}

static i32 k32_CreateDirectoryA(const char *path, void *sec) {
    (void)sec;
    return sys2(39, (i32)path, 0755) == 0 ? 1 : 0;
}

static i32 k32_DeleteFileA(const char *path) {
    return sys1(10, (i32)path) == 0 ? 1 : 0;
}

static i32 k32_SetCurrentDirectoryA(const char *path) {
    return sys1(12, (i32)path) == 0 ? 1 : 0;
}

static i32 k32_CreateProcessA(const char *app, char *cmdline, void *pa, void *ta,
                              i32 inherit, u32 cflags, void *env, const char *cwd,
                              const u32 *si, u32 *pi) {
    (void)app; (void)pa; (void)ta; (void)inherit; (void)cflags; (void)env; (void)cwd;
    if (!si || si[0] != 68 || !pi || !cmdline) return 0;
    const char *prefix = "C:\\Windows\\System32\\cmd.exe /D /C ";
    u32 i = 0;
    while (prefix[i]) {
        if (cmdline[i] != prefix[i]) return 0;
        i++;
    }
    const char *subcmd = cmdline + i;
    i32 pid = sys1(2, 0); /* fork */
    if (pid < 0) return 0;
    if (pid == 0) {
        const char *argv[4];
        const char *envp[1];
        argv[0] = "/bin/sh";
        argv[1] = "-c";
        argv[2] = subcmd;
        argv[3] = 0;
        envp[0] = 0;
        sys3(11, (i32)argv[0], (i32)argv, (i32)envp);
        sys1(1, 127);
        for (;;) {}
    }
    g_child_pid = pid;
    pi[0] = 0x10001u;
    pi[1] = 0x10002u;
    pi[2] = (u32)pid;
    pi[3] = 1u;
    return 1;
}

static u32 k32_WaitForSingleObject(i32 h, u32 ms) {
    (void)ms;
    if ((u32)h != 0x10001u || g_child_pid <= 0) return 0xFFFFFFFFu;
    i32 status = 0;
    i32 r;
    do {
        r = sys4(114, g_child_pid, (i32)&status, 0, 0);
    } while (r == -4);
    g_child_pid = -1;
    if (r < 0) return 0xFFFFFFFFu;
    if (status & 0x7F) g_last_exit = 128u + (u32)(status & 0x7F);
    else g_last_exit = (u32)((status >> 8) & 0xFF);
    return 0;
}

static i32 k32_GetExitCodeProcess(i32 h, u32 *out) {
    if ((u32)h != 0x10001u || !out) return 0;
    *out = g_last_exit;
    return 1;
}

static void *k32_VirtualAlloc(void *addr, u32 size, u32 type, u32 prot) {
    (void)addr; (void)type; (void)prot;
    u32 sz = (size + 4095u) & ~4095u;
    if (sz == 0) sz = 4096u;
    i32 p = sys6(192, 0, (i32)sz, 3, 0x22, -1, 0);
    if ((u32)p >= 0xFFFFF000u) return (void *)0;
    return (void *)p;
}

static i32 k32_VirtualFree(void *addr, u32 size, u32 type) {
    (void)addr; (void)size; (void)type;
    return 1;
}

static u32 k32_GetSystemDirectoryA(char *buf, u32 size) {
    const char *sysdir = "C:\\Windows\\System32";
    u32 n = 19;
    if (!buf || size <= n) return 0;
    for (u32 i = 0; i <= n; i++) buf[i] = sysdir[i];
    return n;
}

__attribute__((section(".k32table"), used))
const void *const k32_table[18] = {
    (const void *)k32_ExitProcess,
    (const void *)k32_GetStdHandle,
    (const void *)k32_WriteFile,
    (const void *)k32_CreateFileA,
    (const void *)k32_ReadFile,
    (const void *)k32_CloseHandle,
    (const void *)k32_GetLastError,
    (const void *)k32_GetCommandLineA,
    (const void *)k32_GetFileAttributesA,
    (const void *)k32_CreateDirectoryA,
    (const void *)k32_DeleteFileA,
    (const void *)k32_SetCurrentDirectoryA,
    (const void *)k32_CreateProcessA,
    (const void *)k32_WaitForSingleObject,
    (const void *)k32_GetExitCodeProcess,
    (const void *)k32_VirtualAlloc,
    (const void *)k32_VirtualFree,
    (const void *)k32_GetSystemDirectoryA,
};

__attribute__((section(".k32cmd"), used))
const char *g_cmdline = (const char *)0x1u;
'''


def check_pe(path, arch):
    """Check the actual loader tables, including import names and the Thumb entry bit."""
    image = path.read_bytes()

    def word(offset):
        return struct.unpack_from("<I", image, offset)[0]

    def string(offset):
        return image[offset:image.index(0, offset)].decode("ascii")

    header = word(0x3C)
    assert image[:2] == b"MZ" and image[header:header+4] == b"PE\0\0", path
    machine, sections = struct.unpack_from("<HH", image, header + 4)
    assert (machine, sections) == (WINDOWS[arch], 3 if arch in ("arm64", "x86_64") else 2), path
    opt = header + 24
    size = struct.unpack_from("<H", image, header + 20)[0]
    width = 8 if arch.endswith("64") else 4
    assert word(opt + 16) == (4097 if arch == "arm32" else 4096), path
    section = opt + size + 40
    assert string(section) == ".idata", path
    rva, length, offset = struct.unpack_from("<III", image, section + 12)
    assert offset + length <= len(image) and word(section + 8) >= 0x50000, path

    def at(address):
        assert rva <= address < rva + length, (path, address)
        return offset + address - rva

    directory = opt + (112 if width == 8 else 96)
    if arch in ("arm64", "x86_64"):
        # Both 64-bit Windows targets enable ASLR (DYNAMIC_BASE | HIGH_ENTROPY_VA) and emit .reloc (#335).
        flags = struct.unpack_from("<H", image, header + 22)[0]
        dll_flags = struct.unpack_from("<H", image, opt + 70)[0]
        assert not flags & 1 and (dll_flags & 0x60) == 0x60, path  # relocations present, HIGH_ENTROPY_VA | DYNAMIC_BASE
        assert (word(opt + 32), word(opt + 36)) == (4096, 512), path
        reloc = section + 40
        assert string(reloc) == ".reloc", path
        page, raw_size, raw = struct.unpack_from("<III", image, reloc + 12)
        assert page == rva + word(section + 8) and word(opt + 56) == page + 4096, path
        assert (word(directory + 40), word(directory + 44)) == (page, 12), path
        assert raw == offset + length and raw + raw_size == len(image), path
        assert struct.unpack_from("<III", image, raw) == (4096, 12, 0), path
    desc = at(word(directory + 8))
    assert string(at(word(desc + 12))).lower() == "kernel32.dll", path
    assert image[desc + 20:desc + 40] == bytes(20), path
    functions, iat = at(word(desc)), at(word(desc + 16))
    imports = []
    while word(functions):
        assert word(iat) == word(functions), path
        imports.append(string(at(word(functions)) + 2))
        functions += width
        iat += width
    assert imports == [
        "ExitProcess", "GetStdHandle", "WriteFile", "CreateFileA", "ReadFile", "CloseHandle",
        "GetLastError", "GetCommandLineA", "GetFileAttributesA", "CreateDirectoryA", "DeleteFileA",
        "SetCurrentDirectoryA", "CreateProcessA", "WaitForSingleObject", "GetExitCodeProcess",
        "VirtualAlloc", "VirtualFree", "GetSystemDirectoryA",
    ], (path, imports)


def run(cwd, prefix, binary, *args, status=0, stdin=b""):
    result = subprocess.run([*prefix, binary, *args], cwd=cwd, input=stdin, capture_output=True, timeout=60)
    assert result.returncode == status, result
    return result.stdout.splitlines()


def bootstrap_windows(work, compiler, prefix, arch):
    """Rebuild twice from the same host configuration, checking the cross-built compiler too."""
    name = f"windows-{arch}"
    tid = 8 if arch == "x86_64" else 10
    src = work / "src"
    shutil.copytree(ROOT / "compiler_selfhost/src", src)
    host = src / "host_target.lm"
    text = host.read_text().replace("return 0;", f"return {tid};", 1)
    text = "".join(line for line in text.splitlines(keepends=True) if "runEditor" not in line)
    host.write_text(text.replace('return "linux-x86_64";', f'return "{name}";'), newline="\n")
    current = compiler
    for stage in (2, 3):
        output = f"stage{stage}.exe"
        run(src, prefix, current, "build", "--release", "--single-core", "--target", name,
            "main.lm", "-o", output)
        current = src / output
        assert current.read_bytes() == compiler.read_bytes(), (name, stage)
    assert run(src, prefix, current, "-V") == run(src, prefix, compiler, "-V")
    print(f"[PASS] {name} byte-identical compiler stages 1, 2 and 3")


def native_64_target(windows_arch=None):
    """Return (luma_target, exe_suffix) for a 64-bit binary runnable on the current host."""
    mach = (windows_arch or platform.machine()).lower()
    is_arm64 = mach in ("arm64", "aarch64")
    if sys.platform == "linux":
        return ("linux-arm64" if is_arm64 else "linux-x86_64", "")
    if sys.platform == "darwin":
        return ("macos-arm64" if is_arm64 else "macos-x86_64", "")
    if sys.platform == "win32":
        return ("windows-arm64" if is_arm64 else "windows-x86_64", ".exe")
    return ("linux-x86_64", "")


def exercise(dist, name, prefix, target64=None, ext64=None):
    windows = name.startswith("windows-")
    ext = ".exe" if windows else ""
    compiler = dist / ("luma-" + name + ext)
    if target64 is None or ext64 is None:
        target64, ext64 = native_64_target()
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        assert run(work, prefix, compiler, "-V") == [f"luma {VERSION} ({name}, native self-hosted)".encode()]
        (work / "bad.lm").write_text("function main() { const x = 1; x = 2; }")
        (work / "answer.lm").write_text("function answer(): i64 { return 42; }")
        (work / "hello world.lm").write_text("function main() { println(answer()); }")
        (work / "calls.lm").write_text(CALLS_LM)
        (work / "consts.lm").write_text(CONSTS_LM)
        error = run(work, prefix, compiler, "check", "bad.lm", status=1)
        assert b"E0201" in b" ".join(error), (name, error)
        batch = run(work, prefix, compiler, "check", "--batch", stdin=b"calls.lm\r\nbad.lm\ncalls.lm")
        assert [x for x in batch if x in (b"OK", b"ERR")] == [b"OK", b"ERR", b"OK"], (name, batch)
        hello = work / ("hello world" + ext)
        run(work, prefix, compiler, "build", "answer.lm", "hello world.lm", "-o", hello.name)
        assert run(work, prefix, hello) == [b"42"], name
        calls = work / ("calls" + ext)
        run(work, prefix, compiler, "build", "--release", "calls.lm", "-o", calls.name)
        result = run(work, prefix, calls, "two words", "", 'escaped"quote')
        assert result == CALLS_EXPECTED, (name, result)
        assert not (work / "scratch/tmp").exists()
        # Cross-compile consts.lm to the host's native 64-bit target and compare with
        # the 64-bit host compiler image (#763: u32.MAX & 16+ digit f64 literals).
        consts = work / ("consts" + ext64)
        run(work, prefix, compiler, "build", "--target", target64, "consts.lm", "-o", consts.name)
        if sys.platform != "win32":
            consts.chmod(0o755)
        consts_out = run(work, [], consts)
        assert consts_out == CONSTS_EXPECTED, (name, target64, consts_out)
        ref_compiler = dist / ("luma-" + target64 + ext64)
        if name != target64 and ref_compiler.is_file():
            ref_bin = work / ("consts_ref" + ext64)
            run(work, [], ref_compiler, "build", "--target", target64, "consts.lm", "-o", ref_bin.name)
            ref_out = run(work, [], ref_bin)
            assert consts_out == ref_out == CONSTS_EXPECTED, (name, target64, consts_out, ref_out)
        print(f"[PASS] {name} checks, batch, multi-file build, argv, files, child status and 64-bit constants")
        if windows and name.endswith("64"):
            bootstrap_windows(work, compiler, prefix, name.split("-")[1])


def exercise_windows_arm32_qemu(dist):
    """Build calls.lm for windows-arm32 and run it under qemu-arm with kernel32 stand-ins (#420)."""
    qemu = shutil.which("qemu-arm")
    clang = shutil.which("clang")
    lld = shutil.which("ld.lld")
    if not (qemu and clang and lld):
        missing = [n for n, p in (("qemu-arm", qemu), ("clang", clang), ("ld.lld", lld)) if not p]
        if os.environ.get("LUMA_REQUIRE_TOOLS") == "1":
            raise AssertionError(f"windows-arm32 qemu helper test missing required tools: {missing}")
        print(f"[SKIP] windows-arm32 qemu helper test unavailable (missing: {', '.join(missing)})")
        return

    mach = platform.machine().lower()
    host_arch = "arm64" if mach in ("arm64", "aarch64") else "x86_64"
    compiler = dist / f"luma-linux-{host_arch}"
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        (work / "calls.lm").write_text(CALLS_LM)
        calls_pe = work / "calls.exe"
        run(work, [], compiler, "build", "--release", "--target", "windows-arm32",
            "calls.lm", "-o", calls_pe.name)

        pe = calls_pe.read_bytes()
        header = struct.unpack_from("<I", pe, 0x3C)[0]
        assert pe[:2] == b"MZ" and pe[header:header + 4] == b"PE\0\0"
        machine, nsec = struct.unpack_from("<HH", pe, header + 4)
        assert machine == WINDOWS["arm32"], hex(machine)
        opt = header + 24
        opt_size = struct.unpack_from("<H", pe, header + 20)[0]
        entry_rva = struct.unpack_from("<I", pe, opt + 16)[0]
        base = struct.unpack_from("<I", pe, opt + 28)[0]
        assert entry_rva == 4097 and base == 0x00400000, (entry_rva, hex(base))

        secs = {}
        sh_off = opt + opt_size
        for i in range(nsec):
            s = sh_off + i * 40
            name = pe[s:s + 8].rstrip(b"\0").decode("ascii")
            secs[name] = struct.unpack_from("<IIII", pe, s + 8)
        t_vsz, t_rva, t_rsz, t_ptr = secs[".text"]
        i_vsz, i_rva, i_rsz, i_ptr = secs[".idata"]
        stub_rva = (max(t_rva + max(t_vsz, t_rsz), i_rva + max(i_vsz, i_rsz)) + 0xFFF) & ~0xFFF
        stub_va = base + stub_rva

        shim_c = work / "k32_shim.c"
        shim_o = work / "k32_shim.o"
        shim_ld = work / "k32_shim.ld"
        shim_bin_path = work / "k32_shim.bin"
        shim_c.write_text(_WIN_ARM32_SHIM_C)
        shim_ld.write_text(f"""SECTIONS {{
    . = {stub_va:#x};
    .k32table : {{ KEEP(*(.k32table)) }}
    .k32cmd   : {{ KEEP(*(.k32cmd)) }}
    .text     : {{ *(.text .text.*) }}
    .rodata   : {{ *(.rodata .rodata.*) }}
    .data     : {{ *(.data .data.*) }}
    .bss      : {{ *(.bss .bss.* COMMON) }}
}}
""")
        subprocess.run([
            clang, "--target=armv7a-linux-gnueabihf", "-mthumb", "-O2",
            "-nostdlib", "-ffreestanding", "-fno-builtin", "-fno-stack-protector",
            "-c", str(shim_c), "-o", str(shim_o),
        ], check=True, timeout=30)
        subprocess.run([
            lld, "-T", str(shim_ld), "--oformat=binary", str(shim_o), "-o", str(shim_bin_path),
        ], check=True, timeout=30)

        shim_bin = shim_bin_path.read_bytes()
        assert len(shim_bin) >= 76, len(shim_bin)
        iat_ptrs = struct.unpack_from("<18I", shim_bin, 0)
        assert all((ptr & 1) == 1 for ptr in iat_ptrs), iat_ptrs

        cmd_bytes = b'calls.exe "two words" "" escaped\\"quote\0'
        cmd_rva = (stub_rva + len(shim_bin) + 0x100) & ~0xF
        img_len = (cmd_rva + len(cmd_bytes) + 0x1000) & ~0xFFF
        img = bytearray(img_len)
        img[t_rva:t_rva + t_rsz] = pe[t_ptr:t_ptr + t_rsz]
        img[stub_rva:stub_rva + len(shim_bin)] = shim_bin
        img[cmd_rva:cmd_rva + len(cmd_bytes)] = cmd_bytes
        struct.pack_into("<I", img, stub_rva + 72, base + cmd_rva)
        img[i_rva:i_rva + 72] = shim_bin[:72]

        ehdr = struct.pack(
            "<4sBBBB8xHHIIIIIHHHHHH",
            b"\x7fELF", 1, 1, 1, 0, 2, 40, 1, base + entry_rva,
            52, 0, 0x05000000, 52, 32, 1, 0, 0, 0,
        )
        phdr = struct.pack("<IIIIIIII", 1, 0, base, base, len(img), len(img), 7, 4096)
        img[0:52] = ehdr
        img[52:84] = phdr

        elf_path = work / "calls_win_arm32.elf"
        elf_path.write_bytes(img)
        elf_path.chmod(0o755)
        result = run(work, [qemu], elf_path)
        assert result == CALLS_EXPECTED, ("windows-arm32-qemu", result)
        assert (work / "scratch").is_dir() and not (work / "scratch/tmp").exists()
        print("[PASS] windows-arm32 runtime helper (argv, files, dirs, exec) under qemu-arm")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--wine", help="also execute the Windows x64 compiler via this Wine executable")
    parser.add_argument("--windows-arch", choices=("arm64", "arm32", "x86_64", "x86"),
                        help="select the OS architecture when the Python runtime is emulated")
    args = parser.parse_args()
    if args.windows_arch and sys.platform != "win32":
        parser.error("--windows-arch requires Windows")
    dist = args.dist.resolve()
    for system, arches in (("linux", (*LINUX, "arm64", "x86_64")), ("macos", ("arm64", "x86_64"))):
        for arch in arches:
            path = dist / f"luma-{system}-{arch}"
            with path.open("rb") as stream:
                header = stream.read(20)
            if system == "linux":
                assert len(header) == 20 and header[:4] == b"\x7fELF", path
                assert (header[4], struct.unpack_from("<H", header, 18)[0]) == LINUX_ELF[arch], path
            else:
                cpu = 0x0100000C if arch == "arm64" else 0x01000007
                assert len(header) >= 8 and struct.unpack_from("<II", header, 0) == (0xFEEDFACF, cpu), path
    for arch in WINDOWS:
        check_pe(dist / f"luma-windows-{arch}.exe", arch)
    print("[PASS] 12 host images and kernel32-only PE imports")
    if sys.platform == "linux":
        for arch, qemu in LINUX.items():
            command = "qemu-" + qemu
            if not shutil.which(command):
                print(f"[SKIP] {command} unavailable")
                continue
            exercise(dist, "linux-" + arch, [command])
        exercise_windows_arm32_qemu(dist)
    if sys.platform == "darwin":
        mach = platform.machine().lower()
        if mach in ("arm64", "aarch64"):
            exercise(dist, "macos-arm64", [])
            # Also exercise macos-x86_64 when Rosetta 2 is available on Apple Silicon.
            probe = subprocess.run([dist / "luma-macos-x86_64", "--version"],
                                   capture_output=True, timeout=10)
            if probe.returncode == 0:
                exercise(dist, "macos-x86_64", [])
            else:
                print("[SKIP] macos-x86_64 image cannot execute on this host (Rosetta unavailable)")
        else:
            exercise(dist, "macos-x86_64", [])
    if sys.platform == "win32":
        machine = args.windows_arch or platform.machine().lower()
        if machine in ("arm", "armv7l"):
            machine = "arm32"
        if machine == "amd64":
            machine = "x86_64"
        if machine not in WINDOWS:
            parser.error(f"Unknown Windows architecture {machine}")
        target64, ext64 = native_64_target(machine)
        exercise(dist, "windows-" + machine, [], target64, ext64)
        if machine == "x86_64":
            exercise(dist, "windows-x86", [], target64, ext64)
        if machine == "arm64":
            # Windows 11 ARM64 images differ in their ARM32 guest support.
            # Never classify a broken compiler image as an unsupported host.
            import ctypes
            supported = ctypes.c_int()
            probe = ctypes.WinDLL("kernel32").IsWow64GuestMachineSupported
            probe.argtypes = [ctypes.c_ushort, ctypes.POINTER(ctypes.c_int)]
            probe.restype = ctypes.c_long
            status = probe(WINDOWS["arm32"], ctypes.byref(supported))
            if status < 0:
                raise OSError(f"ARM32 support probe failed with HRESULT {status:#x}")
            if supported.value:
                exercise(dist, "windows-arm32", [], target64, ext64)
            else:
                print("[SKIP] This Windows ARM64 host cannot execute ARM32 images")
    elif args.wine:
        exercise(dist, "windows-x86_64", [args.wine])


if __name__ == "__main__":
    main()
