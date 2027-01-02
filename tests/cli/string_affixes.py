"""Check prefix and suffix comparisons against Python on the desktop backends."""

from itertools import product
import json
from pathlib import Path
import platform
import random
import subprocess
import sys
import tempfile

BUILD_TARGETS = (
    "x86_64",
    "linux-x86",
    "linux-arm64",
    "linux-arm32",
    "riscv32",
    "riscv64",
    "windows-x86",
    "windows-arm32",
)


def native_targets():
    machine = platform.machine().lower()
    arm64 = machine in ("arm64", "aarch64")
    if sys.platform == "win32":
        return ("windows-arm64",) if arm64 else ("windows-x86",)
    if sys.platform == "darwin":
        return ("macos-arm64",) if arm64 else ("macos-x86_64",)
    if sys.platform == "linux":
        if arm64:
            return ("linux-arm64",)
        if machine in ("x86_64", "amd64"):
            return ("x86_64",)
        if machine in ("i386", "i686"):
            return ("linux-x86",)
        if machine in ("arm", "armv7l"):
            return ("linux-arm32",)
        if machine == "riscv64":
            return ("riscv64",)
        if machine == "riscv32":
            return ("riscv32",)
    return ()


def pairs():
    yield from product(("", "a", "A", "abc", "abcd", "cab", "-", "--", "é", "e\u0301",
                        "สวัสดี", "ดี", "สวั", "台北", "台", "🍏"), repeat=2)
    rng = random.Random(42)
    for _ in range(24):
        text = "".join(rng.choices("a bกຊ世台ёé✅😇", k=rng.randrange(1, 31)))
        cut = rng.randrange(len(text) + 1)
        for pattern in (text[:cut], text[cut:], text[cut:] + "x", "y" + text[:cut]):
            yield text, pattern
    yield "🍏" * 1024, "🍏" * 511
    yield "🍏" * 511, "🍏" * 1024


def program(batch, methods):
    lines = ['function trace(s: str): str { println(s); return s; }',
             'function compare(a: str, b: str) {']
    for name in methods:
        lines.append(f'    if (a.{name}(b)) {{ println(1); }} else {{ println(0); }}')
    lines += ['}', 'function main() {']
    expected = []
    for text, pattern in batch:
        a, b = (json.dumps(x, ensure_ascii=False) for x in (text, pattern))
        lines.append(f'    compare({a}, {b});')
        for name in methods:
            expected.append(str(int(getattr(text, name.lower())(pattern))))
    # Both operands must run once, receiver first, even on an early mismatch.
    for name in methods:
        lines.append(f'    if (trace("a-b").{name}(trace("b"))) {{ println(1); }} else {{ println(0); }}')
        expected.extend(("a-b", "b", "1" if name == "endsWith" else "0"))
    return "\n".join(lines + ["}", ""]), "\n".join(expected) + "\n"


def exercise(luma, root):
    cases = list(pairs())
    runnable = set(native_targets())
    targets = tuple(runnable) if sys.platform == "win32" else tuple(dict.fromkeys((*runnable, *BUILD_TARGETS)))
    ran = set()
    src = root / "strings.lm"
    for methods in (["startsWith"], ["endsWith"], ["startsWith", "endsWith"]):
        for start in range(0, len(cases), 96):
            source, expected = program(cases[start:start + 96], methods)
            src.write_text(source, encoding="utf-8")
            for target in targets:
                exe = root / (target + ".exe" if target.startswith("windows-") else target)
                for mode in ([], ["--release"]):
                    subprocess.run([luma, "build", "--target", target, *mode, src, "-o", exe],
                                   check=True, timeout=10, stdout=subprocess.DEVNULL)
                    if target not in runnable:
                        continue
                    result = subprocess.check_output([exe], timeout=10, encoding="utf-8")
                    ran.add(target)
                    if result != expected:
                        raise AssertionError((target, mode, methods, start, expected, result))
    print(f"PASS {len(cases)} string pairs, each method alone and together on {', '.join(sorted(ran))}")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(sys.argv[1]).resolve(), Path(directory))
