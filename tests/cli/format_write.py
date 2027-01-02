"""Verify formatter write-back, including short writes and symlink destinations."""
import argparse
import os
from pathlib import Path
import resource
import signal
import stat
import subprocess
import tempfile

RAW = b"function main(){\nprintln(42);\n}\n"
FORMATTED = b"function main() {\n    println(42);\n}\n"


def limit_output():
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (len(RAW), len(RAW)))


def exercise(compiler, root, fill):
    folder = root / "with spaces"
    folder.mkdir()
    path = folder / "original.lm"
    path.write_bytes(RAW)
    path.chmod(0o600)
    relative = root / "relative.lm"
    relative.symlink_to(path.relative_to(root))
    absolute = root / "absolute.lm"
    absolute.symlink_to(relative)
    if fill:
        # Only used with an isolated tiny tmpfs. Bound allocation independently.
        fs = os.statvfs(root)
        assert 0 < fs.f_blocks * fs.f_frsize <= 1024 * 1024
        with (root / "padding").open("wb") as f:
            os.posix_fallocate(f.fileno(), 0, fs.f_bavail * fs.f_frsize)
        assert os.statvfs(root).f_bavail == 0
    names = set(root.rglob("*"))
    for src in (path, relative, absolute):
        result = subprocess.run([*compiler, "fmt", src], cwd=root, capture_output=True,
                                timeout=15, preexec_fn=None if fill else limit_output)
        assert result.returncode == 1, (src, result)
        assert b"could not write formatted source" in result.stderr, result
        assert path.read_bytes() == RAW and set(root.rglob("*")) == names
    if fill:
        (root / "padding").unlink()
        names.remove(root / "padding")

    for mode in (0o600, 0o640, 0o755):
        path.write_bytes(RAW)
        path.chmod(mode)
        result = subprocess.run([*compiler, "fmt", absolute], cwd=root, timeout=15,
                                capture_output=True, umask=0o077)
        assert result.returncode == 0, result
        assert path.read_bytes() == FORMATTED, path.read_bytes()
        assert relative.is_symlink() and absolute.is_symlink()
        assert stat.S_IMODE(path.stat().st_mode) == mode
        assert set(root.rglob("*")) == names
        previous = path.stat().st_ino
        subprocess.run([*compiler, "fmt", relative], cwd=root, timeout=15, check=True)
        assert path.stat().st_ino == previous, "unchanged source was replaced"


def check_linux_template(root):
    # Execute the Linux template with both host configurations. argv[1] is
    # the destination. Exit with the byte count or 255 for a refused write.
    harness = """
.intel_syntax noprefix
.include "compiler/common/defs.inc"
.text
.global _start
_start:
    mov rdi, [rsp + 16]
    lea rsi, [rip + data]
    mov edx, 3
    mov eax, 3
.include "compiler/backend/x86_64/modules/replace_linux.inc"
    mov edi, eax
    mov eax, SYS_EXIT
    syscall
data: .ascii "new"
"""
    obj = root / "template.o"
    program = root / "template"
    original = root / "original.lm"
    for win64 in (0, 1):
        subprocess.run(["as", "--64", "--defsym", "LUMA_VER_MAJOR=0", "--defsym",
                        f"HOST_WIN64={win64}", "-o", obj], input=harness, text=True,
                       cwd=Path(__file__).resolve().parents[2], check=True)
        subprocess.run(["ld", "-o", program, obj], check=True)
        for sep in (":", "\\"):
            link = root / f"model{sep}v1.lm"
            sibling = root / f"model{sep}original.lm"
            link.symlink_to(original.name)
            original.write_bytes(b"old")
            sibling.write_bytes(b"keep")
            result = subprocess.run([program, link.name], cwd=root, timeout=5)
            assert result.returncode == 3, (win64, link, result)
            assert original.read_bytes() == b"new" and link.is_symlink(), (win64, link)
            assert sibling.read_bytes() == b"keep", (win64, sibling)
            link.unlink()
        # Opening the running program for writing must fail with ETXTBSY.
        before = program.read_bytes()
        result = subprocess.run([program, program.name], cwd=root, timeout=5)
        assert result.returncode == 255 and program.read_bytes() == before, win64


def check_replace(compiler, root):
    src = root / "replace.lm"
    src.write_text("""import * as fs from "fs";
function main() {
    let data: u8[3] = [65, 0, 66];
    println(fs.replaceBytes("missing", data, 2));
    println(fs.replaceBytes("source", data, -1));
    println(fs.replaceBytes("source", data, 4));
    println(fs.replaceBytes("result", data, 3));
}
""")
    source = root / "source"
    result = root / "result"
    program = root / "program"
    for flags in ([], ["--release"]):
        source.write_bytes(b"original")
        result.write_bytes(b"old")
        subprocess.run([*compiler, "build", "--target", "x86_64", *flags, src,
                        "-o", program], cwd=root, check=True, timeout=30, capture_output=True)
        assert subprocess.check_output([program], cwd=root, timeout=10) == b"-1\n-1\n-1\n3\n"
        assert source.read_bytes() == b"original" and not (root / "missing").exists()
        assert result.read_bytes() == b"A\x00B"
    program.unlink()
    failed = subprocess.run([*compiler, "build", "--target", "linux-arm64", src, "-o", program],
                            cwd=root, capture_output=True, timeout=30)
    assert failed.returncode == 1 and b"E0501" in failed.stdout + failed.stderr
    assert not program.exists()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tiny-tmpfs", type=Path, help="isolated tmpfs of at most 1 MiB")
    parser.add_argument("compiler", nargs="+")
    args = parser.parse_args()
    args.compiler[-1] = Path(args.compiler[-1]).resolve()
    with tempfile.TemporaryDirectory(dir=args.tiny_tmpfs) as tmp:
        exercise(args.compiler, Path(tmp), args.tiny_tmpfs is not None)
        if args.tiny_tmpfs is None and os.uname().sysname == "Linux" and os.uname().machine == "x86_64":
            check_replace(args.compiler, Path(tmp))
            check_linux_template(Path(tmp))
    print("PASS formatter write-back, failed writes, permissions and symlinks")
