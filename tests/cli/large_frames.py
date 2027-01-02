"""Check stack slots on both sides of the register allocation limit."""

from pathlib import Path
import platform
import subprocess
import sys
import tempfile


def host_target():
    arch = platform.machine().lower()
    is_arm64 = arch in ("arm64", "aarch64")
    is_x86_64 = arch in ("x86_64", "amd64")
    if sys.platform == "linux":
        return "linux-arm64" if is_arm64 else ("x86_64" if is_x86_64 else None)
    if sys.platform == "darwin":
        return "macos-arm64" if is_arm64 else ("macos-x86_64" if is_x86_64 else None)
    if sys.platform == "win32":
        return "windows-arm64" if is_arm64 else ("windows-x86_64" if is_x86_64 else None)
    return None


def check(compiler):
    native = host_target()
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
            app = root / ("app.exe" if target.startswith("windows-") else "app")
            for flags in ([], ["--release"]):
                command = [compiler, "build", "--target", target, "--single-core",
                           *flags, source, "-o", app]
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                expected = app.read_bytes()
                subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
                if app.read_bytes() != expected:
                    raise AssertionError(f"inconsistent {target} output with {flags}")
                if target == native:
                    result = subprocess.check_output([app], timeout=10)
                    if result != f"{sum(range(513)) + 256 + 512}\n".encode():
                        raise AssertionError(result)

        # x86-64 tracks at most 4096 variables for register allocation and
        # range analysis. Cross the limit, then shrink and regrow the set.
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
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", "x86_64", *flags,
                            source, "-o", root / "app"], check=True, stdout=subprocess.DEVNULL)
            if native == "x86_64":
                result = subprocess.check_output([root / "app"], timeout=10)
                if result != b"4116\n":
                    raise AssertionError(result)

        # Depth 257 must not wrap onto the register reserved for depth 1.
        source.write_text(
            "function nested(): i64 {\n    let score = 0;\n"
            + "".join(f"for (const i{i} of {i}..{i+1}) {{\n" for i in range(257))
            + "score += i0 + i256;\n" + "}\n" * 257
            + "return score;\n}\nfunction main() { println(nested()); }\n"
        )
        for flags in ([], ["--release"]):
            subprocess.run([compiler, "build", "--target", "x86_64", "--single-core", *flags,
                            source, "-o", root / "app"], check=True, stdout=subprocess.DEVNULL)
            if native == "x86_64":
                result = subprocess.check_output([root / "app"], timeout=10)
                if result != b"256\n":
                    raise AssertionError(result)


if __name__ == "__main__":
    check(sys.argv[1])
