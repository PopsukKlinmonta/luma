"""Literal defaults on direct calls, methods and imported Luma functions."""

from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def host_targets():
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        return [("macos-arm64" if mach in ("arm64", "aarch64") else "macos-x86_64", None)]
    if sys.platform == "win32":
        return [("windows-arm64" if mach in ("arm64", "aarch64") else "windows-x86_64", None)]
    if mach in ("arm64", "aarch64"):
        return [("linux-arm64", None)]
    return [("x86_64", None), ("linux-arm64", "qemu-aarch64")]


LIBRARY = """
export function score(base: i64, factor: i64 = 2, extra: i64 = 3): i64 {
    return base * factor + extra;
}
export function label(text: str = "Luma"): str { return text; }
"""

CALLS = """
import * as lib from "./library";
import { score as points } from "./library";

struct Counter {
    n: i64,
    function make(n: i64 = 7): Counter { return Counter { n: n }; }
    function add(mut self, step: i64 = 5) { self.n += step; }
    function read(self, scale: i64 = 2): i64 { return self.n * scale; }
}

function show(text: str = "ok", flag: bool = true, n: i8 = -128, value: f32 = -1.5) {
    println(text);
    println(flag);
    println(n);
    println(value);
}

function pick(a: i64? = null, b: i64? = 5): i64 {
    return (a ?? 9) + (b ?? 8);
}

function limits(low: i64 = -9223372036854775808, high: u64 = 18446744073709551615) {
    println(low);
    println(high);
}

function recurse(n: i64, weight: i64 = 1): i64 {
    if (n == 0) { return weight; }
    return weight + recurse(n - 1);
}

function main() {
    show();
    show("override", false);
    show("all", true, 42, 2.5);
    println(pick());
    println(pick(2));
    println(pick(3, null));
    println(pick() + pick());
    limits();
    println(recurse(5, 8));
    println(lib.score(10));
    println(lib.score(10, 4));
    println(points(10, 4, 9));
    println(10 |> points);
    println(lib.label());
    let counter = Counter.make();
    counter.add();
    println(counter.read());
    counter.add(3);
    println(counter.read(1));
}
"""

# Include defaults past the register limit, where arguments spill to the stack.
STACK_ARGS = """
function last(a: i64, b: i64 = 2, c: i64 = 3, d: i64 = 4, e: i64 = 5, f: i64 = 6,
              g: i64 = 7, h: i64 = 8, i: i64 = 9, j: i64 = 10): i64 {
    return a + g * 10 + h * 100 + i * 1000 + j * 10000;
}
function main() {
    println(last(1));
    println(last(1, 2, 3, 4, 5, 6, 7, 8, 5));
}
"""


def check(compiler):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "library.lm").write_text(LIBRARY)
        source = root / "main.lm"
        app = root / "app"

        def exercise(program, expected, targets):
            source.write_text(program)
            for target, emulator in targets:
                ext = ".exe" if target.startswith("windows") else ""
                exe = root / f"app_{target}{ext}"
                for flags in ([], ["--release"]):
                    subprocess.run([compiler, "build", "--target", target, *flags, source, "-o", exe],
                                   check=True, stdout=subprocess.DEVNULL, timeout=15)
                    if emulator and not shutil.which(emulator):
                        if not flags:
                            print(f"SKIP default_arguments {target}: {emulator} not found")
                        continue
                    command = [emulator, exe] if emulator else [exe]
                    output = subprocess.check_output(command, text=True, timeout=10)
                    if output.splitlines() != expected.split():
                        raise AssertionError((target, flags, output, expected))

        hosted = host_targets()
        exercise(CALLS, "ok true -128 -1.5 override false -128 -1.5 all true 42 2.5 "
                 "14 7 11 28 -9223372036854775808 18446744073709551615 "
                 "13 23 43 49 23 Luma 24 15", hosted)
        exercise(STACK_ARGS, "109871 105871", [*hosted, ("riscv64", "qemu-riscv64")])
        print(f"PASS default_arguments ({', '.join(t for t, _ in hosted)})")

        # Invalid declarations must fail even when no caller uses a default.
        cases = (
            ("function f(a: i64 = 1, b: i64) {}", "required parameter follows"),
            ("function f(a: i64, b: i64 = a) {}", "default must be a literal"),
            ("function f(a: i64 = 1 + 2) {}", "default must be a literal"),
            ("function f(a: i64 = +1) {}", "default must be a literal"),
            ('function f(a: str = "x".trim()) {}', "default must be a literal"),
            ("function f(a: bool = 1) {}", "default has the wrong type"),
            ("function f(a: i64 = null) {}", "default has the wrong type"),
            ("function f(a: i8 = -129) {}", "error[E0402]"),
            ("function f(a: u8? = 256) {}", "error[E0402]"),
            ("function f(mut a: i64 = 3) {}", "defaults are unavailable"),
            ("function f<T>(x: T, count: i64 = 1) {}", "defaults are unavailable"),
            ('extern "C" function f(x: i64 = 1): i64;', "defaults are unavailable"),
            ('export "C" function f(x: i64 = 1): i64 { return x; }', "defaults are unavailable"),
            ("function f(a: i64, b: i64 = 1) {} f();", "error[E0303]"),
            ("function f(a: i64 = 1) {} f(1, 2);", "error[E0303]"),
            ("function f(a: i64 = 1) {} const call = f; call();", "error[E0303]"),
        )
        for code, message in cases:
            source.write_text(code + "\n")
            result = subprocess.run([compiler, "check", source], capture_output=True,
                                    text=True, timeout=10)
            if result.returncode != 1 or message not in result.stderr:
                raise AssertionError((code, message, result))


if __name__ == "__main__":
    check(sys.argv[1])
