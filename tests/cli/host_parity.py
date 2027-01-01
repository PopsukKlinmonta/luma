#!/usr/bin/env python3
"""Compare target files and unsupported-program diagnostics across compiler hosts."""
import argparse
import concurrent.futures
import hashlib
import itertools
import json
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "tests/cli/host_parity"
REQUIRED = {"affine": {"x86_64", "macos-x86_64"}, "casts": {"riscv32"}, "boot": {"mbr"}}


def compile_case(compiler, case):
    source, target, mode = case
    key = f"{source.relative_to(ROOT)} {target} {mode}"
    flags = ["--obj"] if target == "obj" else ["--target", target]
    if mode == "release":
        flags.append("--release")
    with tempfile.TemporaryDirectory() as tmp:
        output = Path(tmp) / "program"
        cmd = [*compiler, "build", *flags, "--single-core", source.name, "-o", output]
        result = subprocess.run(cmd, cwd=source.parent, capture_output=True, timeout=30)
        if result.returncode == 0 and output.is_file() and output.stat().st_size:
            return key, hashlib.sha256(output.read_bytes()).hexdigest()
        error = (result.stderr + result.stdout).decode(errors="replace")
        codes = re.findall(r"error\[(E\d+)\]", error)
        required = source.parent == FIXTURES and target in REQUIRED.get(source.stem, ())
        if result.returncode == 1 and codes and not required and not output.exists():
            return key, ",".join(codes)
        raise RuntimeError(f"{key} exited {result.returncode}: {error[:300]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--write", type=Path)
    action.add_argument("--compare", type=Path)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("compiler", nargs="+")
    args = parser.parse_args()
    compiler = [*args.compiler[:-1], str(Path(args.compiler[-1]).resolve())]
    listing = subprocess.check_output([*compiler, "targets", "list"], text=True)
    targets = [line.split()[0] for line in listing.splitlines()[1:] if line.strip()]
    sources = sorted(p for d in (ROOT / "tests/run", ROOT / "tests/runtime", FIXTURES)
                     for p in d.glob("*.lm"))
    if len(set(targets)) < 22 or not set.union(*REQUIRED.values()).issubset(targets):
        raise SystemExit("Missing host parity targets")
    if any(FIXTURES / f"{name}.lm" not in sources for name in REQUIRED):
        raise SystemExit("Missing required fixtures")
    cases = itertools.product(sources, targets, ("debug", "release"))
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results = dict(pool.map(lambda case: compile_case(compiler, case), cases))
    builds = sum(bool(re.fullmatch("[0-9a-f]{64}", v)) for v in results.values())
    print(f"Host parity: {len(results)} cases, {builds} files, {len(results)-builds} diagnostics")
    if args.write:
        args.write.write_text(json.dumps(results, sort_keys=True, indent=1) + "\n")
    else:
        expected = json.loads(args.compare.read_text())
        differences = sorted(k for k in results.keys() | expected.keys()
                             if results.get(k) != expected.get(k))
        if differences:
            for key in differences[:25]:
                print(f"{key}: {expected.get(key)} != {results.get(key)}")
            raise SystemExit(f"{len(differences)} host parity failures")


if __name__ == "__main__":
    main()
