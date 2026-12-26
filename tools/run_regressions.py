#!/usr/bin/env python3
"""Run the same optimizer and runtime cases on each desktop OS and under QEMU."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SUFFIX = ".exe" if os.name == "nt" else ""
PROGRAMS = ("string_lifetime", "string_scan", "reduction_order", "float_struct", "math",
            "radix_sort", "net_strings", "slice_fold", "mask_width")
TRAPS = ("string_rebind", "overflow_parallel_prefix", "overflow_mod_prefix",
         "index_mask_large", "index_mask_mut", "overflow_mask", "overflow_nested_range",
         "index_scatter")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    parser.add_argument("--target")
    parser.add_argument("--runner", help="Emulator for a cross-compiled target")
    args = parser.parse_args()
    build = [str(args.luma.resolve()), "build"]
    if args.target:
        build.extend(["--target", args.target])
    runner = [args.runner] if args.runner else []
    passed = 0
    with tempfile.TemporaryDirectory(prefix="luma_regressions_") as tmp:
        # Exercise quoted UTF-8 paths through the compiler, module loader and
        # output writer. Keep the executable suffix of the machine running it.
        project = Path(tmp) / "ลูมา Ω 😀"
        project.mkdir()
        (project / "ค่า.lm").write_text("export function value(): i64 { return 42; }\n",
                                         encoding="utf-8")
        src = project / "main file.lm"
        src.write_text('import { value } from "./ค่า.lm";\n'
                       'function main() { println(value()); }\n', encoding="utf-8")
        exe = project / ("hello 😀" + SUFFIX)
        subprocess.run([*build, str(src), "-o", str(exe)], check=True,
                       stdout=subprocess.DEVNULL, timeout=30)
        output = subprocess.check_output([*runner, str(exe)], cwd=project, timeout=30)
        if output.replace(b"\r\n", b"\n") != b"42\n":
            raise SystemExit(f"Unicode project failed: {output!r}")
        passed += 1
        print("PASS Unicode and space-containing project paths")

        for name in PROGRAMS + TRAPS:
            trap = name in TRAPS
            src = ROOT / "tests" / ("runtime" if trap else "run") / (name + ".lm")
            for release in (False, True):
                flags = ["--release"] if release else []
                for mode in ([], ["--single-core"]):
                    exe = Path(tmp) / (str(passed) + SUFFIX)
                    cmd = [*build, *flags, *mode, str(src), "-o", str(exe)]
                    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, timeout=30)
                    proc = subprocess.run([*runner, str(exe)], cwd=tmp, capture_output=True,
                                          text=True, encoding="utf-8", timeout=30)
                    if trap:
                        prefix = "// expect-release: " if release else "// expect-error: "
                        expected = next(s[len(prefix):] for s in src.read_text().splitlines()
                                        if s.startswith(prefix))
                        ok = proc.returncode == 101 and expected in proc.stdout + proc.stderr
                    else:
                        expected = src.with_suffix(".out").read_text()
                        ok = proc.returncode == 0 and expected == proc.stdout and not proc.stderr
                    if not ok:
                        raise SystemExit(f"FAILED {cmd!r}\nexpected {expected!r}\n"
                                         f"got {proc.returncode} {proc.stdout!r} {proc.stderr!r}")
                    passed += 1
            print(f"PASS {name} (debug and release, default and single-core)")
    print(f"{passed} native runtime checks passed for {args.target or 'host'}")


if __name__ == "__main__":
    main()
