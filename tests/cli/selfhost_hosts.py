#!/usr/bin/env python3
"""Check compiler images built by tools/build_dist_compilers.sh with a self-hosted seed."""
import argparse
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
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

CALLS_LM_RESULT = '''import * as fs from "fs";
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
    try {
        println(fs.mkdir("scratch")?);
        println(fs.exists("scratch"));
        println(os.chdir("scratch")?);
        let buf: u8[4] = [42; 4];
        println(fs.writeBytes("tmp", buf, 4));
        println(fs.readBytes("tmp", buf));
        println(fs.remove("tmp")?);
        println(fs.exists("tmp"));
    } catch (e) {
        panic("io");
    }
    println(os.exec("exit 42"));
}
'''

CALLS_EXPECTED = [
    b"4", b"true", b"4", b"two words", b"", b'escaped"quote', b"0",
    b"0", b"true", b"0", b"4", b"4", b"0", b"false", b"42",
]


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


def exercise(dist, name, prefix):
    windows = name.startswith("windows-")
    ext = ".exe" if windows else ""
    compiler = dist / ("luma-" + name + ext)
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        assert run(work, prefix, compiler, "-V") == [f"luma {VERSION} ({name}, native self-hosted)".encode()]
        (work / "bad.lm").write_text("function main() { const x = 1; x = 2; }")
        (work / "answer.lm").write_text("function answer(): i64 { return 42; }")
        (work / "hello world.lm").write_text("function main() { println(answer()); }")
        (work / "calls.lm").write_text(CALLS_LM_RESULT if name == "linux-x86_64" else CALLS_LM)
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
        print(f"[PASS] {name} checks, batch, multi-file build, argv, files and child status")
        if windows and name.endswith("64"):
            bootstrap_windows(work, compiler, prefix, name.split("-")[1])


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
    for system, arches in (("linux", tuple(LINUX_ELF)), ("macos", ("arm64", "x86_64"))):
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
        mach = platform.machine().lower()
        arch = "arm64" if mach in ("arm64", "aarch64") else ("x86_64" if mach in ("x86_64", "amd64") else None)
        if arch:
            exercise(dist, "linux-" + arch, [])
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
        exercise(dist, "windows-" + machine, [])
        if machine == "x86_64":
            exercise(dist, "windows-x86", [])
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
                exercise(dist, "windows-arm32", [])
            else:
                print("[SKIP] This Windows ARM64 host cannot execute ARM32 images")
    elif args.wine:
        exercise(dist, "windows-x86_64", [args.wine])


if __name__ == "__main__":
    main()
