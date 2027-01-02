"""Check prefix and suffix comparisons against Python on the desktop backends."""

from itertools import product
import json
from pathlib import Path
import platform
import random
import shutil
import subprocess
import sys
import tempfile

LINUX = {
    "x86_64": None,
    "linux-x86": "qemu-i386",
    "linux-arm64": "qemu-aarch64",
    "linux-arm32": "qemu-arm",
    "riscv32": "qemu-riscv32",
    "riscv64": "qemu-riscv64",
}

MACOS = {
    "macos-arm64": None,
    "macos-x86_64": None,
}

WINDOWS = {
    "windows-x86_64": None,
    "windows-x86": None,
}


def host_targets():
    machine = platform.machine().lower()
    if sys.platform == "win32":
        targets = dict(WINDOWS)
        if machine in ("arm64", "aarch64"):
            targets["windows-arm64"] = None
        return targets, set(targets)
    if sys.platform == "darwin":
        runnable = set()
        if machine in ("arm64", "aarch64"):
            runnable.add("macos-arm64")
            probe = subprocess.run(["/usr/bin/arch", "-x86_64", "/usr/bin/true"],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if probe.returncode == 0:
                runnable.add("macos-x86_64")
        elif machine in ("x86_64", "amd64"):
            runnable.add("macos-x86_64")
        return dict(MACOS), runnable
    linux = dict(LINUX)
    if machine in ("arm64", "aarch64"):
        linux["x86_64"] = "qemu-x86_64"
        linux["linux-arm64"] = None
    targets = {
        **linux,
        "windows-x86_64": None,
        "windows-x86": None,
        "windows-arm32": None,
    }
    runnable = {t for t, runner in linux.items() if runner is None or shutil.which(runner)}
    return targets, runnable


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
    targets, runnable = host_targets()
    ran = set()
    built_only = set()
    src = root / "strings.lm"
    for methods in (["startsWith"], ["endsWith"], ["startsWith", "endsWith"]):
        for start in range(0, len(cases), 96):
            source, expected = program(cases[start:start + 96], methods)
            src.write_text(source, encoding="utf-8")
            for target, runner in targets.items():
                exe = root / (target + ".exe" if target.startswith("windows-") else target)
                for mode in ([], ["--release"]):
                    subprocess.run([luma, "build", "--target", target, *mode, src, "-o", exe],
                                   check=True, timeout=10, stdout=subprocess.DEVNULL)
                    if target not in runnable:
                        built_only.add(target)
                        continue
                    cmd = [runner, exe] if runner else [exe]
                    result = subprocess.check_output(cmd, timeout=10, encoding="utf-8")
                    ran.add(target)
                    if result != expected:
                        raise AssertionError((target, mode, methods, start, expected, result))
    assert ran, f"no runnable targets on {sys.platform}/{platform.machine()}"
    summary = f"PASS {len(cases)} string pairs, each method alone and together on {', '.join(sorted(ran))}"
    if built_only:
        summary += f" (built only: {', '.join(sorted(built_only))})"
    print(summary)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(sys.argv[1]).resolve(), Path(directory))
