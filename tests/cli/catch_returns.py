#!/usr/bin/env python3
"""No benchmark or test program returns a dummy value after a catch block that only panics.

When a try block only returns and its catch block only calls panic, nothing after them can run. A return
there is dead code that suggests the function can end another way. Check every Luma program under bench/
and tests/, including the programs embedded in Python scripts.

Usage: catch_returns.py
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEAD = re.compile(r"try\s*\{\s*return\b[^;]*;\s*\}\s*catch\s*\(\s*\w+\s*\)\s*\{\s*panic\([^;]*\);\s*\}\s*return\b[^;]*;")


def main():
    found = []
    for folder in ("bench", "tests"):
        for path in sorted((ROOT / folder).rglob("*")):
            if path.suffix not in (".lm", ".py") or not path.is_file():
                continue
            text = path.read_text(errors="replace")
            for m in DEAD.finditer(text):
                line = text.count("\n", 0, m.end()) + 1
                found.append(f"{path.relative_to(ROOT)}:{line}: return after a catch block that only panics")
    print("\n".join(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
