"""Fixed arrays return by value on the full hosted 64-bit backends."""

from pathlib import Path
import platform
import subprocess
import sys
import tempfile


PROGRAM = Path(__file__).with_suffix(".lm")
PAIR = "function pair(): i64[2] { return [1, 2]; }\n"
UNSUPPORTED = "unsupported array or slice return type"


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
        source = Path(tmp) / "test.lm"

        def output_path(target):
            return Path(tmp) / ("app.exe" if target.startswith("windows-") else "app")

        def build(path, target, *flags, error=None):
            app = output_path(target)
            result = subprocess.run(
                [compiler, "build", "--target", target, *flags, path, "-o", app],
                capture_output=True, text=True, timeout=15,
            )
            if error is None:
                if result.returncode != 0:
                    raise AssertionError((target, flags, result.stderr))
            elif result.returncode != 1 or error not in result.stderr:
                raise AssertionError((target, path.read_text(), error, result.stderr))
            return app

        source.write_text(PAIR + "const v = pair(); const i = v.len(); println(v[i]);\n")
        for target in ("x86_64", "linux-arm64", "macos-x86_64", "macos-arm64",
                       "windows-x86_64", "windows-arm64", "freebsd-x86_64", "freebsd-arm64", "obj"):
            for flags in ([], ["--release"]):
                app = build(PROGRAM, target, *flags)
                if target != native:
                    continue
                output = subprocess.check_output([app], timeout=10)
                if output != b"array returns ok\n":
                    raise AssertionError((target, flags, output))

                app = build(source, target, *flags)
                result = subprocess.run([app], capture_output=True, timeout=10)
                if result.returncode != 101 or b"index out of bounds" not in result.stderr:
                    raise AssertionError((target, flags, result))

        for target in ("riscv64", "linux-arm32", "linux-x86", "arm-cortex-m", "uefi-arm64"):
            build(source, target, error=UNSUPPORTED)

        cases = (
            ("function bad(x: bool): i64[2] { defer println(1); if (x) { return pair(); } }", "every path"),
            ("function bad(): i64[2] { defer println(1); return [1]; }", "array literal length"),
            ("function bad(): i64[2] { defer { return pair(); } }", "Invalid defer statement"),
            ("function bad(): i64[2] { defer println(1); return; }", "return expression type"),
            ("function bad(): i64[3] { return pair(); }", "return expression type"),
            ("function bad(): u8[2] { const x = [1, 2]; return x; }", "return expression type"),
            ("function bad(): i64[2] { return [1]; }", "array literal length"),
            ("function bad(): u8[1] { return [256]; }", "error[E0402]"),
            ("function bad(): i64[2] { return; }", "return expression type"),
            ("function bad(x: bool): i64[2] { if (x) { return pair(); } }", "every path"),
            ("function bad(x: i64): i64[2] { switch (x) { case 1: return pair(); } }", "every path"),
            ("function bad(): i64[] { return pair(); }", UNSUPPORTED),
            ("function main(): i64[2] { return pair(); }", UNSUPPORTED),
            ('extern "C" function bad(): i64[2];', UNSUPPORTED),
            ('export "C" function bad(): i64[2] { return pair(); }', UNSUPPORTED),
            ("async function bad(): i64[2] { return pair(); }", UNSUPPORTED),
            ("const f = pair;", UNSUPPORTED),
            ("const f = () => pair();", UNSUPPORTED),
            ("function id<T>(x: T): T { return x; } const a = id(pair());", "array parameters"),
            ("function bad<T>(x: T): T[2] { return [x, x]; }", "requires a concrete element type"),
            ("const a = pair(); println(a[2]);", "error[E0403]"),
        )
        for code, error in cases:
            source.write_text(PAIR + code + "\n")
            build(source, "x86_64", error=error)


if __name__ == "__main__":
    check(sys.argv[1])
