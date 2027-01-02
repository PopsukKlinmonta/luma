#!/usr/bin/env python3
"""Verify all self-hosted IR OP_* opcodes have unique numeric values and docs."""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
DEFS = ROOT / "compiler_selfhost/src/common/defs.lm"
INLINE = ROOT / "compiler_selfhost/src/common/inline.lm"

OP_RE = re.compile(r"^export function (OP_[A-Z0-9_]+)\(\): i64\s*\{\s*return (\d+);\s*\}(.*)$")


def main() -> None:
    seen: dict[int, tuple[str, Path, int]] = {}
    count = 0
    for path in (DEFS, INLINE):
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            m = OP_RE.match(line)
            if not m:
                continue
            name, raw_num, tail = m.groups()
            num = int(raw_num)
            if num in seen:
                prev_name, prev_path, prev_line = seen[num]
                raise AssertionError(
                    f"duplicate opcode {num}: {name} ({path.name}:{lineno}) "
                    f"conflicts with {prev_name} ({prev_path.name}:{prev_line})"
                )
            seen[num] = (name, path, lineno)
            count += 1
            if path == DEFS:
                assert "//" in tail, f"{name} in defs.lm:{lineno} is missing an operand/stack comment"
    assert count >= 105, f"expected >= 105 opcodes, found {count}"
    print(f"PASS issue_429_opcodes: {count} unique OP_* opcodes verified")


if __name__ == "__main__":
    main()
