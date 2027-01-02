"""Check stack slots on both sides of the register allocation limit."""

from pathlib import Path
import platform
import subprocess
import sys
import tempfile


def host_target():
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        return "macos-arm64" if mach in ("arm64", "aarch64") else "macos-x86_64"
    if sys.platform == "win32":
        return "windows-arm64" if mach in ("arm64", "aarch64") else "windows-x86_64"
    if mach in ("arm64", "aarch64"):
        return "linux-arm64"
    return "x86_64"


def check(compiler):
    host = host_target()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "locals.lm"
        # Keep the early and late locals live at once. The array needs
        # a different stack slot and belongs to a later frame layout pass.
        source.write_text(
            "function main() {\n"
            + "".join(f"    let v{i} = {i};\n" for i in range(513))
            + "    let pair = [v256, v512];\n"
            + "    let items: Vec<i64> = Vec.new();\n"
            + "    items.push(pair[1]);\n"
            + "    let total = pair[0] + items[0];\n"
            + "".join(f"    total = total + v{i};\n" for i in range(513))
            + "    println(total);\n}\n"
        )
        for target in ("x86_64", "linux-arm64", "macos-arm64", "windows-arm64",
                       "macos-x86_64", "windows-x86_64"):
            ext = ".exe" if target.startswith("windows") else ""
            exe = root / f"app_{target}{ext}"
            for flags in ([], ["--release"]):
                command = [compiler, "build", "--target", target, "--single-core",
                           *flags, source, "-o", exe]
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                expected = exe.read_bytes()
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                if exe.read_bytes() != expected:
                    raise AssertionError(f"inconsistent {target} output with {flags}")
                if target == host:
                    result = subprocess.check_output([exe], timeout=10).replace(b"\r\n", b"\n")
                    if result != f"{sum(range(513)) + 256 + 512}\n".encode():
                        raise AssertionError((target, flags, result))

        # Cross the 4096-variable tracking threshold, then shrink and regrow the set.
        def with_locals(name, count):
            return (
                f"function {name}(seed: i64): i64 {{\n"
                + "".join(f"    let v{i} = seed + {i};\n" for i in range(count))
                + f"    let pair = [v0, v{count - 1}];\n"
                + "    return pair[0] + pair[1];\n}\n"
            )

        source.write_text(
            with_locals("wide", 4100)
            + "function tiny(): i64 { return 3; }\n"
            + with_locals("narrow", 9)
            + "function main() { println(wide(1) + tiny() + narrow(2)); }\n"
        )
        ext = ".exe" if host.startswith("windows") else ""
        exe = root / f"wide_{host}{ext}"
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", host, "--single-core", *flags,
                            source, "-o", exe], check=True, stdout=subprocess.DEVNULL)
            result = subprocess.check_output([exe], timeout=15).replace(b"\r\n", b"\n")
            if result != b"4116\n":
                raise AssertionError((host, flags, result))

        # Depth 257 must not wrap onto the register reserved for depth 1.
        source.write_text(
            "function nested(): i64 {\n    let score = 0;\n"
            + "".join(f"for (const i{i} of {i}..{i+1}) {{\n" for i in range(257))
            + "score += i0 + i256;\n" + "}\n" * 257
            + "return score;\n}\nfunction main() { println(nested()); }\n"
        )
        exe = root / f"nested_{host}{ext}"
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", host, "--single-core", *flags,
                            source, "-o", exe], check=True, stdout=subprocess.DEVNULL)
            result = subprocess.check_output([exe], timeout=15).replace(b"\r\n", b"\n")
            if result != b"256\n":
                raise AssertionError((host, flags, result))
        print(f"PASS large_frames ({host})")


if __name__ == "__main__":
    check(sys.argv[1])
