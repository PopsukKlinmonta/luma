#!/usr/bin/env python3
"""Verify self-hosted compiler arena layout has no overlapping tables and fits each tier."""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
DEFS = ROOT / "compiler_selfhost/src/common/defs.lm"


def parse_tier_helper(text: str, name: str) -> dict[int, int]:
    m = re.search(rf"export function {name}\(tier: i64\): i64 \{{(.*?)\n\}}", text, re.S)
    assert m, f"missing {name} in {DEFS}"
    body = m.group(1)
    vals = {}
    for tier, pat in (
        (1, r"if \(tier == 1\) \{ return (\d+); \}"),
        (2, r"if \(tier == 2\) \{ return (\d+); \}"),
        (3, r"if \(tier != 0\) \{ return (\d+); \}"),
        (0, r"\n    return (\d+);"),
    ):
        tm = re.search(pat, body)
        assert tm, f"missing tier {tier} in {name}"
        vals[tier] = int(tm.group(1))
    return vals


def main() -> None:
    text = DEFS.read_text(encoding="utf-8")
    src_max = parse_tier_helper(text, "tierSrcMax")
    mem_cap = parse_tier_helper(text, "tierMemCap")
    ir_cap = parse_tier_helper(text, "tierIrCap")

    m = re.search(r"export function initArenaLayout\(ir: i64\[\], isLarge: i64\) \{(.*?)\n\}", text, re.S)
    assert m, "missing initArenaLayout"
    body = m.group(1)

    # Split into branches for tiers 1, 2, 3, 0
    branches = re.split(r"\b(?:if|else if|else)\b", body)
    tier_blocks = {
        1: next(b for b in branches if "isLarge == 1" in b),
        2: next(b for b in branches if "isLarge == 2" in b),
        3: next(b for b in branches if "isLarge != 0" in b),
        0: branches[-1],
    }

    tok_base = 96
    for tier in (0, 1, 2, 3):
        blk = tier_blocks[tier]
        def grab(slot: int) -> int:
            sm = re.search(rf"ir\[{slot}\]\s*=\s*(\d+);", blk)
            assert sm, f"tier {tier}: missing ir[{slot}]"
            return int(sm.group(1))

        mem_ro = grab(61)
        ro_max = grab(64)
        tok_max = grab(74)
        fn_max = grab(75)
        sym_max = grab(76)
        struct_max = grab(77)
        field_max = grab(78)
        pat_max = grab(79)
        lbl_max = grab(80)
        ir_max = grab(81)
        vs_m = re.search(r"vsWords\s*=\s*(\d+);", blk)
        assert vs_m, f"tier {tier}: missing vsWords"
        vs_words = int(vs_m.group(1))
        lbl_words = 1 if tier == 0 else 2
        guard = 4 if tier == 0 else 32

        # Check byte arena
        assert src_max[tier] <= mem_ro, f"tier {tier}: SRC_MAX exceeds MEM_RO"
        assert mem_ro + ro_max <= mem_cap[tier], f"tier {tier}: rodata exceeds memCap"

        # Compute table starts exactly as initArenaLayout does and verify invariants
        cur = tok_base + tok_max * 4 + guard
        fn_base = cur; cur += fn_max * 6 + guard
        sym_base = cur; cur += sym_max * 8 + guard
        struct_base = cur; cur += struct_max * 4 + guard
        field_base = cur; cur += field_max * 4 + guard
        pat_base = cur; cur += pat_max * 4 + guard
        lbl_base = cur; cur += lbl_max * lbl_words + guard
        ir_base = cur; cur += ir_max * 3 + guard
        vs_base = cur; cur += vs_words + guard
        hs_base = cur

        assert hs_base + 128 <= ir_cap[tier], (
            f"tier {tier}: HS_BASE={hs_base} leaves < 128 words in irCap={ir_cap[tier]}"
        )
        # locations.lm & defs.lm trap suffix reuse invariants
        assert tok_base + ir_max + pat_max <= fn_base, (
            f"tier {tier}: TOK arena too small for IR_MAX + PAT_MAX trap suffixes"
        )
        assert pat_max * 4 >= ir_max, (
            f"tier {tier}: PAT arena too small for IR_MAX location staging"
        )
        assert lbl_base - pat_base >= struct_max + 40, (
            f"tier {tier}: PAT/LBL gap too small for resultTable"
        )

    print("PASS issue_428_arena_layout: all 4 self-hosted arena tiers verified overlap-free")


if __name__ == "__main__":
    main()
