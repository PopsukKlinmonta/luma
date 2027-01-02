#!/usr/bin/env python3
"""Issue #256: Fixed-seed differential regex parity test against Python's `re` module."""

import json
from pathlib import Path
import platform
import random
import re
import shutil
import subprocess
import sys
import tempfile


def host_targets():
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        return [("macos-arm64" if mach in ("arm64", "aarch64") else "macos-x86_64", [])]
    if sys.platform == "win32":
        return [("windows-arm64" if mach in ("arm64", "aarch64") else "windows-x86_64", [])]
    if mach in ("arm64", "aarch64"):
        return [("linux-arm64", [])]
    targets = [("x86_64", [])]
    if shutil.which("qemu-aarch64"):
        targets.append(("linux-arm64", ["qemu-aarch64"]))
    else:
        print("SKIP regex_parity linux-arm64: qemu-aarch64 not found")
    return targets


def build_cases():
    rng = random.Random(20260401)
    alphabet = "abc0123456789_- "
    patterns = [
        "ab",
        "ERR_[0-9]+",
        "user_[a-z]+",
        "[0-9]{4}-[0-9]{2}-[0-9]{2}",
        "ERROR|WARN|FATAL",
        "(foo|bar)[0-9]+",
        "a.*?b.*c",
        "a+b+",
        "[a-c]+[0-9]+",
        "x+",
        "^ab",
        "99$",
    ]
    cases = []
    # Fixed edge texts + deterministic pseudo-random texts of lengths 0..700
    fixed_texts = [
        "",
        "ab",
        "a1b2b3c4c",
        "no match here",
        "<" + "x" * 300 + ">",
        "ERR_42 user_abc 2026-04-05 ERROR foo12 bar99",
    ]
    for pat in patterns:
        for txt in fixed_texts:
            cases.append((pat, txt))

    tokens = [
        "ab", "abc", "ERR_7", "ERR_9001", "user_ann", "user_bob",
        "2026-01-02", "2027-12-31", "ERROR", "WARN", "FATAL",
        "foo12", "bar99", "a1b2b3c4c", "aabbb", "xxx", " ", "-", "_",
    ]
    for length_bucket in (1, 15, 64, 130, 320, 680):
        for pat in patterns:
            buf = []
            while sum(len(t) for t in buf) < length_bucket:
                if rng.random() < 0.45:
                    buf.append(rng.choice(tokens))
                else:
                    buf.append("".join(rng.choice(alphabet) for _ in range(rng.randint(1, 8))))
            txt = "".join(buf)[:length_bucket]
            cases.append((pat, txt))
    return cases


def main():
    compiler = Path(sys.argv[1]).resolve()
    cases = build_cases()
    lines = [
        'import * as regex from "regex";',
        'function runCase(pat: str, txt: str) {',
        '    println(regex.test(pat, txt));',
        '    println(regex.find(pat, txt) ?? "NONE");',
        '    const c = regex.count(pat, txt);',
        '    assert(c == regex.findAll(pat, txt).len());',
        '    println(c);',
        '    println(regex.replace(pat, txt, "#"));',
        '    println(regex.replaceAll(pat, txt, "#"));',
        '}',
        'function main() {',
    ]
    expected = []
    for pat, txt in cases:
        m = re.search(pat, txt)
        all_spans = [mm.group(0) for mm in re.finditer(pat, txt)]
        want_test = "true" if m else "false"
        want_find = m.group(0) if m else "NONE"
        want_count = str(len(all_spans))
        want_rep = re.sub(pat, "#", txt, count=1)
        want_repall = re.sub(pat, "#", txt)
        p_lit, t_lit = json.dumps(pat), json.dumps(txt)
        lines.append(f"    runCase({p_lit}, {t_lit});")
        expected.extend([want_test, want_find, want_count, want_rep, want_repall])
    lines.append("}")
    src_text = "\n".join(lines) + "\n"

    with tempfile.TemporaryDirectory(prefix="luma_regex_parity_") as tmp:
        root = Path(tmp)
        src = root / "parity.lm"
        src.write_text(src_text, encoding="utf-8")
        for target, runner in host_targets():
            exe = root / f"parity_{target}"
            for flags in ([], ["--release"]):
                subprocess.run([compiler, "build", "--target", target, *flags, src, "-o", exe],
                               check=True, stdout=subprocess.DEVNULL, timeout=45)
                res = subprocess.run([*runner, exe], capture_output=True, text=True, timeout=20)
                assert res.returncode == 0, (target, flags, res.stderr)
                got = res.stdout.splitlines()
                assert len(got) == len(expected), (target, flags, len(got), len(expected))
                for idx, (g, w) in enumerate(zip(got, expected)):
                    if g != w:
                        case_idx = idx // 5
                        field = ("test", "find", "count", "replace", "replaceAll")[idx % 5]
                        raise AssertionError(
                            f"{target} {flags} case {case_idx} {cases[case_idx]!r} "
                            f"{field}: got {g!r}, expected {w!r}"
                        )
            print(f"PASS regex_parity {target}: {len(cases)} pattern/text cases matched Python re")


if __name__ == "__main__":
    main()
