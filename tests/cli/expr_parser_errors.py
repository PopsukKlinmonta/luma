#!/usr/bin/env python3
"""Table-driven coverage of every expression parser error title in the full compiler (#704)."""

import pathlib
import re
import subprocess
import sys
import tempfile

LUMA = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"

FIRST_ERR_RE = re.compile(r"^error\[(E\d{4})\]: (.+)$")
FIRST_LOC_RE = re.compile(r"^\s*-->\s+(.+):(\d+):(\d+)$")

# (name, source, expected_code, expected_title, expected_line, expected_col)
CASES = [
    (
        "pipe_missing_left",
        "function main() { const x = |> println; }\n",
        "E0002",
        "expected an expression",
        1,
        29,
    ),
    (
        "arr_empty",
        "function main() { const a = []; }\n",
        "E0002",
        "array literals need at least one element",
        1,
        29,
    ),
    (
        "arr_len_ident",
        "const N = 3;\nfunction main() { const a = [7; N]; }\n",
        "E0002",
        "expected an array length between 1 and 65535",
        2,
        33,
    ),
    (
        "arr_len_zero",
        "function main() { const a = [7; 0]; }\n",
        "E0002",
        "expected an array length between 1 and 65535",
        1,
        33,
    ),
    (
        "arr_len_huge",
        "function main() { const a = [7; 65536]; }\n",
        "E0002",
        "expected an array length between 1 and 65535",
        1,
        33,
    ),
    (
        "exp_expr",
        "function main() { println(1 + ); }\n",
        "E0002",
        "expected an expression",
        1,
        31,
    ),
    (
        "prop_bad_int",
        'function main() { const s = "a"; println(s.5); }\n',
        "E0002",
        "unknown property",
        1,
        44,
    ),
    (
        "prop_bad_gstruct",
        "struct Box<T> { x: T }\nfunction main() { println(Box<i64>.FOO); }\n",
        "E0002",
        "unknown property",
        2,
        36,
    ),
    (
        "exp_lparen_vec",
        "function main() { let v = Vec<i64>.new; }\n",
        "E0002",
        "expected '('",
        1,
        39,
    ),
    (
        "exp_rparen_paren",
        "function main() { println((1 + 2); }\n",
        "E0002",
        "expected ')'",
        1,
        34,
    ),
    (
        "exp_rparen_call",
        "function main() { println(1, 2; }\n",
        "E0002",
        "expected ')'",
        1,
        31,
    ),
    (
        "exp_lbrace_gstruct",
        "struct Box<T> { x: T }\nfunction main() { const b = Box<i64> 1; }\n",
        "E0002",
        "expected '{'",
        2,
        38,
    ),
    (
        "exp_rbrace_struct",
        "struct P { x: i64 }\nfunction main() { const p = P { x: 1 ; }\n",
        "E0002",
        "expected '}'",
        2,
        38,
    ),
    (
        "exp_rbrack_arr",
        "function main() { const a = [1, 2; }\n",
        "E0002",
        "expected ']'",
        1,
        34,
    ),
    (
        "exp_rbrack_idx",
        "function main() { const a = [1]; println(a[0); }\n",
        "E0002",
        "expected ']'",
        1,
        45,
    ),
    (
        "exp_rbrack_pf_idx",
        "function main() { const a = [1]; println((a)[0); }\n",
        "E0002",
        "expected ']'",
        1,
        47,
    ),
    (
        "exp_colon_struct",
        "struct P { x: i64 }\nfunction main() { const p = P { x 1 }; }\n",
        "E0002",
        "expected ':' before type annotation",
        2,
        35,
    ),
    (
        "exp_ident_vec",
        "function main() { let v = Vec<i64>.5; }\n",
        "E0002",
        "expected an identifier",
        1,
        36,
    ),
    (
        "exp_ident_pf_dot",
        'function main() { const s = "a"; println((s).5); }\n',
        "E0002",
        "expected an identifier",
        1,
        46,
    ),
    (
        "exp_ident_lam",
        "function main() { const f = (1) => 2; }\n",
        "E0002",
        "expected an identifier",
        1,
        30,
    ),
    (
        "exp_dot_vec",
        "function main() { let v = Vec<i64> new(); }\n",
        "E0002",
        "expected '.' after Vec<T>",
        1,
        36,
    ),
    (
        "exp_comma_map",
        "function main() { let m = Map<i64 i64>.new(); }\n",
        "E0002",
        "expected ',' between Result ok and error types",
        1,
        35,
    ),
    (
        "exp_gt_set",
        "function main() { let s = Set<i64 .new(); }\n",
        "E0002",
        "expected '>' to close Result<T, E>",
        1,
        35,
    ),
    (
        "ctor_bad",
        "function main() { let v = Vec<i64>.banana(); }\n",
        "E0302",
        "unknown constructor method on collection",
        1,
        36,
    ),
    (
        "ctor_zeroed_map",
        "function main() { let m = Map<i64, i64>.zeroed(3); }\n",
        "E0302",
        "unknown constructor method on collection",
        1,
        41,
    ),
    (
        "lam_maxp",
        "function main() { const f = (a: i64, b: i64, c: i64, d: i64, e: i64) => a; }\n",
        "E0002",
        "closure can have at most 4 parameters",
        1,
        62,
    ),
    (
        "gstruct_tsize",
        "struct Box<T> { x: T }\nfunction f<T>(v: T): i64 { return Box<T>.SIZE; }\n",
        "E0002",
        "cannot read SIZE of a generic struct with a type parameter",
        2,
        35,
    ),
    (
        "pipe_arity_vec",
        "function main() { let v = 1 |> Vec<i64>.new(); }\n",
        "E0303",
        "wrong number of arguments in function call",
        1,
        32,
    ),
    (
        "pipe_arity_parse",
        'function main() { let n = "1" |> i64.parse("2"); }\n',
        "E0303",
        "wrong number of arguments in function call",
        1,
        34,
    ),
    # Diagnostics originally in expr.inc and moved to sema by #561
    (
        "sema_limit_prop",
        "function main() { println(i32.BIG); }\n",
        "E0302",
        "expected MIN or MAX after an integer type name",
        1,
        31,
    ),
    (
        "sema_enum_var",
        "enum E { A, B }\nfunction main() { const e = E.C; }\n",
        "E0302",
        "unknown variant on enum",
        2,
        31,
    ),
]


def first_diagnostic(output):
    code = title = None
    line = col = None
    for raw in output.splitlines():
        if code is None:
            m = FIRST_ERR_RE.match(raw)
            if m:
                code, title = m.group(1), m.group(2)
        elif line is None:
            m = FIRST_LOC_RE.match(raw)
            if m:
                line, col = int(m.group(2)), int(m.group(3))
                break
    return code, title, line, col


def main():
    with tempfile.TemporaryDirectory(prefix="luma_expr_errs_") as tmp:
        tmp_dir = pathlib.Path(tmp)
        for name, src, exp_code, exp_title, exp_line, exp_col in CASES:
            p = tmp_dir / f"{name}.lm"
            p.write_text(src, encoding="utf-8")
            r = subprocess.run(
                [LUMA, "check", str(p)],
                capture_output=True,
                text=True,
                timeout=15,
            )
            assert r.returncode == 1, f"{name}: expected rc=1, got {r.returncode}"
            combined = r.stdout + r.stderr
            got = first_diagnostic(combined)
            exp = (exp_code, exp_title, exp_line, exp_col)
            assert got == exp, f"{name}: expected {exp!r}, got {got!r}\n{combined}"
    print(f"PASS expr_parser_errors ({len(CASES)} cases, {len({c[3] for c in CASES})} distinct titles)")


if __name__ == "__main__":
    main()
