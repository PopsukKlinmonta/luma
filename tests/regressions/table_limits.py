#!/usr/bin/env python3
"""Regression tests for compiler token, AST node, and string pool table limits (GHSA-vxww-ccc3-4qgg).

Verifies that programs exceeding TOK_MAX (16,777,216), NODE_MAX (16,777,216), or
STR_POOL_CAP (128 MiB) — whether in the lexer, mangled method tokens, implicit main
synthesis, semantic token synthesis, AST node allocation, or decoded string pool
allocation — exit cleanly with status 1 and an error naming the limit instead of
writing out of bounds.

Usage: table_limits.py COMPILER
"""
import subprocess
import sys
import tempfile
from pathlib import Path


def run_check(luma, path):
    return subprocess.run(
        [str(luma), "check", str(path)],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=60,
    )


def write_repeated_stmts(f, stmt, count):
    block = stmt * 50 + "\n"
    full, rem = divmod(count, 50)
    for _ in range(full):
        f.write(block)
    if rem:
        f.write(stmt * rem + "\n")


def expect_pass(luma, path, label):
    r = run_check(luma, path)
    path.unlink(missing_ok=True)
    if r.returncode != 0:
        raise SystemExit(
            f"FAIL {label}: expected exit 0, got {r.returncode}\n"
            f"stdout={r.stdout[:300]!r}\nstderr={r.stderr[:300]!r}"
        )


def expect_limit(luma, path, label, needle):
    r = run_check(luma, path)
    path.unlink(missing_ok=True)
    out = r.stdout + r.stderr
    if r.returncode != 1 or "too large for one build" not in out or needle not in out:
        raise SystemExit(
            f"FAIL {label}: expected exit 1 with {needle!r}, got {r.returncode}\n"
            f"output={out[:300]!r}"
        )


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} COMPILER")
    luma = Path(sys.argv[1]).resolve()

    with tempfile.TemporaryDirectory(prefix="luma_table_limits_") as td:
        tmp = Path(td)

        # 1. Below token and node limits (4,100,000 assignments ~= 16.4M tokens)
        p = tmp / "tok_below.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("function main(): i64 { let a = 0;\n")
            write_repeated_stmts(f, "a=1;", 4_100_000)
            f.write("return a; }\n")
        expect_pass(luma, p, "4.1M assignments below token limit")

        # 2. Above token limit in lexer emit_tok (4,300,000 assignments ~= 17.2M tokens)
        p = tmp / "tok_above.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("function main(): i64 { let a = 0;\n")
            write_repeated_stmts(f, "a=1;", 4_300_000)
            f.write("return a; }\n")
        expect_limit(luma, p, "4.3M assignments above token limit", "16,777,216 tokens")

        # 3. Above AST node limit in node_alloc (5,200,000 a++; ~= 15.6M tokens, >20M nodes)
        p = tmp / "nodes_above.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("function main(): i64 { let a = 0;\n")
            write_repeated_stmts(f, "a++;", 5_200_000)
            f.write("return a; }\n")
        expect_limit(luma, p, "5.2M increments above node limit", "syntax nodes")

        # 4. Above token limit in parser_make_mangled_tok (lexed < TOK_MAX, + 50k method tokens > TOK_MAX)
        p = tmp / "mangled_tok_above.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("struct S { x: i64 }\nimpl S {\n")
            for i in range(50_000):
                f.write(f"function m{i}(self): i64 {{ return 0; }}\n")
            f.write("}\nfunction main(): i64 { let a = 0;\n")
            write_repeated_stmts(f, "a=1;", 4_043_900)
            f.write("return a; }\n")
        expect_limit(luma, p, "parser_make_mangled_tok past TOK_MAX", "16,777,216 tokens")

        # 5. Above token limit in parser_finish implicit main (exact 16,777,216 lexed tokens + 1 main)
        p = tmp / "implicit_main_tok_above.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("let a = 0;\n")
            write_repeated_stmts(f, "a=1;", 4_194_302)
            f.write("a;\n")
        expect_limit(luma, p, "parser_finish implicit main past TOK_MAX", "16,777,216 tokens")

        # 6. Above token limit in sema_synth_tok (exact 16,777,216 lexed tokens + .map synthetic tokens)
        p = tmp / "sema_synth_tok_above.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write("function main(): i64 { let a = 0; let xs = [1]; let ys = xs.map((x: i64): i64 => x + 1);\n")
            write_repeated_stmts(f, "a=1;", 4_194_293)
            f.write("return a; }\n")
        expect_limit(luma, p, "sema_synth_tok past TOK_MAX", "16,777,216 tokens")

        # 7. Below string pool limit (100 MiB of string literals < 128 MiB STR_POOL_CAP)
        chunk = '"' + ("A" * (1024 * 1024)) + '"'
        p = tmp / "strpool_below.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write('function main(): i64 {\nlet s = "";\n')
            for _ in range(100):
                f.write(f"s = {chunk};\n")
            f.write("return 0;\n}\n")
        expect_pass(luma, p, "100 MiB strings below string pool limit")

        # 8. Above string pool limit in str_pool_alloc via string literals (140 MiB > 128 MiB)
        p = tmp / "strpool_above_lits.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write('function main(): i64 {\nlet s = "";\n')
            for _ in range(140):
                f.write(f"s = {chunk};\n")
            f.write("return 0;\n}\n")
        expect_limit(luma, p, "140 MiB strings above string pool limit", "128 MiB string pool")

        # 9. Above string pool limit in str_pool_alloc via mangled struct method names (small source)
        sname = "S" + "a" * 65535
        p = tmp / "strpool_above_mangled.lm"
        with p.open("w", encoding="utf-8") as f:
            f.write(f"struct {sname} {{ x: i64 }}\nimpl {sname} {{\n")
            for i in range(2_500):
                f.write(f"function m{i}(self): i64 {{ return 0; }}\n")
            f.write("}\nfunction main(): i64 { return 0; }\n")
        expect_limit(luma, p, "mangled method names above string pool limit", "128 MiB string pool")

    print("table_limits: 9 of 9 cases passed")


if __name__ == "__main__":
    main()
