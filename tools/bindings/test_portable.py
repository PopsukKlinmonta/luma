"""Exercise a borrowed byte buffer and a callback through C and Rust callers."""

import argparse
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

from header import PORTABLE

ROOT = Path(__file__).resolve().parents[2]
PACKET = ROOT / "tests/ffi/packet"
# Linux probes return their status through exit(2), with no cross libc.
LINUX = {
    "x86_64": "call probe; mov %eax, %edi; mov $60, %eax; syscall",
    "linux-arm64": "bl probe; mov x8, #93; svc #0",
    "riscv64": "call probe; li a7, 93; ecall",
}
RUST = {
    "riscv64": "riscv64gc-unknown-linux-gnu",
    "macos-x86_64": "x86_64-apple-darwin",
    "macos-arm64": "aarch64-apple-darwin",
}


def run(*cmd):
    subprocess.run(cmd, check=True, timeout=30)


def check(args, work, target):
    triple = PORTABLE.get(target)
    cc = [args.clang, "--target=" + triple] if triple else [args.cc]
    cc.extend(["-std=gnu11", "-ffreestanding", "-Werror"])
    if target:
        # Cross probes link without a host C library.
        cc.append("-fno-stack-protector")
    caller = work / "caller.o"
    run(*cc, "-O2", "-c", PACKET / "caller.c", "-o", caller)
    callers = {"C": caller}
    rustc = args.rustc or (shutil.which("rustc") if not target else None)
    if rustc:
        rust = work / "rust.o"
        flags = ["--target", RUST.get(target, triple)] if target else []
        run(rustc, "--edition", "2021", "--crate-type", "lib", "--emit", "obj",
            "-C", "panic=abort", "-O", *flags, PACKET / "caller.rs", "-o", rust)
        callers["Rust"] = rust

    exe = work / "probe"
    if not target:
        main = work / "main.c"
        main.write_text("int probe(void); int main(void) { return probe(); }\n")
        link = [args.cc, main, "-o", exe]
    elif target in LINUX:
        instructions = LINUX[target]
        entry = work / "entry.s"
        entry.write_text(".text\n.global _start\n_start:\n" + instructions.replace("; ", "\n") + "\n")
        start = work / "entry.o"
        run(args.clang, "--target=" + triple, "-c", entry, "-o", start)
        link = ["ld.lld", "-static", "-e", "_start", start, "-o", exe]
    elif target.startswith("macos-"):
        link = ["ld64.lld", "-arch", target.split("-")[1], "-platform_version", "macos",
                "11.0", "11.0", "-e", "_probe", "-o", exe]
    else:
        link = ["lld-link", "/entry:probe", "/subsystem:console", "/nodefaultlib", f"/out:{exe}.exe"]

    native = not target and platform.system() == "Linux" and platform.machine() == "x86_64"
    for mode, opt in [([], "-O0"), (["--release"], "-O2")]:
        build = [args.luma, "build", *mode, PACKET / "packet.lm"]
        source = work / "bridge.c"
        obj = work / "portable.o"
        run(*build, "--target", "linux-kernel-c", "-o", source)
        run(*cc, opt, "-c", source, "-o", obj)
        objects = [obj]
        if native:
            obj = work / "native.o"
            run(*build, "--obj", "-o", obj)
            objects.append(obj)
        for bridge in objects:
            for caller in callers.values():
                run(*link, bridge, caller)
                if not target:
                    run(exe)
    action = "executed" if not target else "linked only"
    host = "native and portable x86_64" if native else "portable " + platform.machine()
    print(f"PASS {target or host} {', '.join(callers)} "
          f"buffers, layout and callback ({action}, debug and release)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", action="append", choices=PORTABLE,
                        help="cross-compile with Clang and LLD, repeat to test several targets")
    parser.add_argument("--cc", default="cc")
    parser.add_argument("--clang", default="clang")
    parser.add_argument("--luma", default=ROOT / "build/luma")
    parser.add_argument("--rustc", help="also build Rust callers with this compiler (auto on host)")
    args = parser.parse_args()
    for target in args.target or [None]:
        with tempfile.TemporaryDirectory() as tmp:
            check(args, Path(tmp), target)


if __name__ == "__main__":
    main()
