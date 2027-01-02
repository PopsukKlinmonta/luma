#!/usr/bin/env python3
"""Regression tests for frontend, sema, and diagnostic P2 issues,
including table-driven coverage of all enum/struct declaration errors (#559)."""

import json
import os
import pathlib
import subprocess
import sys
import tempfile

LUMA = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"


def run_luma(args, cwd=None):
    return subprocess.run([LUMA] + args, capture_output=True, text=True, cwd=cwd)


def test_559_enum_struct_decl_errors(tmp):
    """Table-driven coverage of all 8 enum/struct declaration error messages across all 9+ sites."""
    cases = [
        # (name, source, expected_msg, expected_loc, expected_err_count)
        (
            "dup_enum_type",
            "enum A { X }\nenum A { Y }\n",
            "duplicate type name",
            ":2:6",
            1,
        ),
        (
            "dup_struct_type",
            "struct S { x: i64 }\nstruct S { y: i64 }\n",
            "duplicate type name",
            ":2:8",
            1,
        ),
        (
            "dup_enum_vs_struct",
            "struct T { x: i64 }\nenum T { A }\n",
            "duplicate type name",
            ":2:6",
            1,
        ),
        (
            "dup_enum_variant",
            "enum Color { Red, Green, Red }\n",
            "duplicate enum variant name",
            ":1:26",
            1,
        ),
        (
            "dup_struct_field",
            "struct Pair { a: i64, a: i64 }\n",
            "duplicate field name in struct",
            ":1:23",
            1,
        ),
        (
            "empty_enum",
            "enum Empty { }\n",
            "enum must declare at least one variant",
            ":1:14",
            1,
        ),
        (
            "empty_struct",
            "struct Empty { }\n",
            "struct must declare at least one field",
            ":1:16",
            1,
        ),
        (
            "empty_struct_with_method",
            "struct Empty { function f(self): i64 { return 1; } }\n",
            "struct must declare at least one field",
            ":1:52",
            1,
        ),
        (
            "enum_bad_payload_type",
            "enum Bad { A(void) }\n",
            "enum payload field must be a scalar type",
            ":1:14",
            1,
        ),
        (
            "enum_too_many_payload_fields",
            "enum Big { Five(i64, i64, i64, i64, i64) }\n",
            "enum variant can have at most 4 payload fields",
            ":1:12",
            1,
        ),
        (
            "struct_bad_field_type",
            "struct Bad { x: void }\n",
            "struct field must be a scalar, enum, or previously declared struct type",
            ":1:14",
            1,
        ),
        (
            "struct_self_recursive",
            "struct Node { next: Node }\n",
            "struct field must be a scalar, enum, or previously declared struct type",
            ":1:15",
            1,
        ),
    ]
    for name, src, msg, loc, count in cases:
        p = os.path.join(tmp, f"t559_{name}.lm")
        pathlib.Path(p).write_text(src)
        r = run_luma(["check", p])
        got_count = r.stderr.count("error[")
        assert r.returncode != 0, f"{name}: expected failure"
        assert msg in r.stderr, f"{name}: missing {msg!r} in:\n{r.stderr}"
        assert loc in r.stderr, f"{name}: missing location {loc!r} in:\n{r.stderr}"
        assert got_count == count, f"{name}: expected {count} errors, got {got_count}:\n{r.stderr}"


def test_543_no_cascade_and_defined_at(tmp):
    p = os.path.join(tmp, "cascade.lm")
    pathlib.Path(p).write_text(
        "struct Point { x: i64 }\n"
        "struct Point { a: i64, b: i64, c: i64 }\n"
        "enum Color { Red, Green, Red, Blue }\n"
        "function main() { println(1); }\n"
    )
    r = run_luma(["check", p])
    assert r.stderr.count("error[") == 2, r.stderr
    assert r.stderr.count("defined at:") == 2, r.stderr
    assert "missing punctuation" not in r.stderr
    assert "scalar types" not in r.stderr

    p2 = os.path.join(tmp, "order.lm")
    pathlib.Path(p2).write_text("struct Order { id: Number, count: i64 }\n")
    r2 = run_luma(["check", p2])
    assert r2.stderr.count("error[") == 1, r2.stderr


def test_300_caret_alignment(tmp):
    for n in (9, 10, 100, 1000):
        p = os.path.join(tmp, f"line{n}.lm")
        lines = [f"// {i}" for i in range(1, n)] + ["let total = 1 + missing;"]
        pathlib.Path(p).write_text("\n".join(lines) + "\n")
        r = run_luma(["check", p])
        out = r.stderr.splitlines()
        top_idx = next(i for i, l in enumerate(out) if f" {n} |" in l)
        top_line, code_line, caret_line = out[top_idx - 1], out[top_idx], out[top_idx + 1]
        assert top_line.index("|") == code_line.index("|") == caret_line.index("|"), (top_line, code_line, caret_line)
        assert code_line.index("missing") == caret_line.index("^"), (code_line, caret_line)

    # Tabs and Thai UTF-8 text
    p_tab = os.path.join(tmp, "tab.lm")
    pathlib.Path(p_tab).write_text("\t\tlet x = missing;\n")
    r = run_luma(["check", p_tab])
    out = r.stderr.splitlines()
    code_line = next(l for l in out if "1 |" in l)
    caret_line = next(l for l in out if "^^^" in l)
    assert code_line.index("missing") == caret_line.index("^")

    p_th = os.path.join(tmp, "thai.lm")
    pathlib.Path(p_th).write_text('const a = "กขค"; println(missing);\n')
    r = run_luma(["check", p_th])
    out = r.stderr.splitlines()
    code_line = next(l for l in out if "1 |" in l)
    caret_line = next(l for l in out if "^^^" in l)
    assert code_line.index("missing") == caret_line.index("^")


def test_540_541_542_lexer(tmp):
    # #540: empty float exponents rejected, valid exponents accepted
    for lit in ("1e", "1E+", "2.5e-", "1e_"):
        p = os.path.join(tmp, "exp_bad.lm")
        pathlib.Path(p).write_text(f"function main() {{ const a = {lit}; }}\n")
        r = run_luma(["check", p])
        assert r.returncode != 0 and "E0001" in r.stderr, (lit, r.stderr)
    p = os.path.join(tmp, "exp_ok.lm")
    pathlib.Path(p).write_text("function main() { const a = 2.5e-4; const b = 1e10; const c = 1E+3; println(c > 0.0); }\n")
    r = run_luma(["run", p])
    assert r.returncode == 0 and r.stdout.strip() == "true", r.stderr

    # #541: backslash before newline in string preserves line numbers
    p = os.path.join(tmp, "esc_nl.lm")
    pathlib.Path(p).write_text('function main() {\n    const s = "one\\\ntwo\\\nthree";\n    println(s);\n    println(missing);\n}\n')
    r = run_luma(["check", p])
    assert ":6:13" in r.stderr, r.stderr

    # #542: unclosed template points to opening backtick; 17 nested templates names limit 16
    p = os.path.join(tmp, "unclosed_tpl.lm")
    pathlib.Path(p).write_text('function main() {\n    let who = "bob";\n      let msg = `hi ${who}\n    println(msg);\n}\n')
    r = run_luma(["check", p])
    assert r.returncode != 0 and ":3:17" in r.stderr and "backtick" in r.stderr, r.stderr

    p = os.path.join(tmp, "nested17.lm")
    s = "1"
    for _ in range(17):
        s = "`${" + s + "}`"
    pathlib.Path(p).write_text(f"function main() {{ println({s}); }}\n")
    r = run_luma(["check", p])
    assert r.returncode != 0 and "E0001" in r.stderr and "16" in r.stderr, r.stderr


def test_558_module_size_limit(tmp):
    big = os.path.join(tmp, "big.lm")
    with open(big, "wb") as f:
        f.truncate(256 * 1024 * 1024)
    main = os.path.join(tmp, "use_big.lm")
    pathlib.Path(main).write_text('import { x } from "./big.lm";\nprintln(1);\n')
    r = run_luma(["check", main])
    assert r.returncode != 0 and "256 MiB" in r.stderr, r.stderr

    miss = os.path.join(tmp, "use_miss.lm")
    pathlib.Path(miss).write_text('import { x } from "./does_not_exist.lm";\nprintln(1);\n')
    r = run_luma(["check", miss])
    assert r.returncode != 0 and "E0305" in r.stderr and "cannot find the imported file" in r.stderr, r.stderr


def test_192_193_194_203_283(tmp):
    # #192: directives
    for name, src in [
        ("tset.lm", "@tset\nfunction f() {}\n"),
        ("packd.lm", "@packd\nstruct P { a: u8, b: i64 }\n"),
        ("sc.lm", "@singlecore\nprintln(1);\n"),
        ("mbrr.lm", '@target("mbrr")\nprintln(1);\n'),
        ("tnoval.lm", "@target\nprintln(1);\n"),
        ("lumaplus.lm", "@luma(+)\nprintln(1);\n"),
    ]:
        p = os.path.join(tmp, name)
        pathlib.Path(p).write_text(src)
        r = run_luma(["check", p])
        assert r.returncode != 0 and r.stderr.count("error[") == 1, (name, r.stderr)

    # #193: trait impl signature
    p = os.path.join(tmp, "trait_sig.lm")
    pathlib.Path(p).write_text(
        "trait Scale { function scale(self, by: i64): i64; }\n"
        "struct Box { n: i64 }\n"
        'impl Scale for Box { function scale(self): str { return "none"; } }\n'
    )
    r = run_luma(["check", p])
    assert r.returncode != 0 and "E0405" in r.stderr, r.stderr

    # #194: 200 bounded generic functions
    p = os.path.join(tmp, "b200.lm")
    lines = ["trait Size { function size(self): i64; }", "struct S { n: i64 }"]
    lines += [f"function f{i}<T: Size>(v: T): i64 {{ return 1; }}" for i in range(200)]
    lines += ["println(f199(S { n: 1 }));"]
    pathlib.Path(p).write_text("\n".join(lines) + "\n")
    r = run_luma(["check", p])
    assert r.returncode != 0 and "E0405" in r.stderr, r.stderr

    # #203: private generic structs in two files
    pathlib.Path(os.path.join(tmp, "l203.lm")).write_text(
        "struct Cell<T> { item: T, n: i64 }\n"
        "export function left(): i64 { const c = Cell<i64> { item: 1, n: 2 }; return c.n; }\n"
    )
    pathlib.Path(os.path.join(tmp, "r203.lm")).write_text(
        "struct Cell<T> { item: T, n: u8 }\n"
        "export function right(): i64 { let c = Cell<i64> { item: 1, n: 255 }; c.n += 1; return c.n as i64; }\n"
    )
    m = os.path.join(tmp, "m203.lm")
    pathlib.Path(m).write_text('import { left } from "./l203.lm";\nimport { right } from "./r203.lm";\nprintln(left());\nprintln(right());\n')
    r = run_luma(["run", m])
    assert r.returncode == 101 and "2\n" in r.stdout and "integer overflow" in r.stderr, (r.returncode, r.stdout, r.stderr)

    # #283: private structs & enums with same name in two files
    pathlib.Path(os.path.join(tmp, "q283.lm")).write_text(
        "struct Node { value: i64 }\nenum Kind { A }\n"
        "export function queueTop(): i64 { const n = Node { value: 1 }; return n.value; }\n"
    )
    pathlib.Path(os.path.join(tmp, "t283.lm")).write_text(
        "struct Node { left: i64, right: i64 }\nenum Kind { B }\n"
        "export function treeSum(): i64 { const n = Node { left: 0, right: 2 }; return n.left + n.right; }\n"
    )
    m = os.path.join(tmp, "m283.lm")
    pathlib.Path(m).write_text('import { queueTop } from "./q283.lm";\nimport { treeSum } from "./t283.lm";\nfunction main() { println(queueTop() + treeSum()); }\n')
    r = run_luma(["run", m])
    assert r.returncode == 0 and r.stdout.strip() == "3", (r.returncode, r.stdout, r.stderr)


def test_528_196_561_195_545_546_544(tmp):
    # #528
    p = os.path.join(tmp, "negmin.lm")
    pathlib.Path(p).write_text("function main() { const n: i64 = -(-9223372036854775808); println(n); }\n")
    r = run_luma(["run", p])
    assert r.returncode == 101 and "integer overflow" in r.stderr

    # #196
    for idx, src in enumerate([
        "function main() { let v = Vec<i64>.banana(); }\n",
        "function main() { let m: Map<str, i64> = Map.build(); }\n",
        "function main() { let s = StringBuilder.zeroed(); }\n",
        "function main() { let m = Map<i64, i64>.zeroed(3); }\n",
        "function main() { let s = Set<i64>.zeroed(3); }\n",
        "function main() { let m: Map<i64, i64> = Map.zeroed(3); }\n",
    ]):
        p = os.path.join(tmp, f"ctor{idx}.lm")
        pathlib.Path(p).write_text(src)
        assert run_luma(["check", p]).returncode != 0

    # #561 + #195 + #545 + #546 + #544
    pathlib.Path(os.path.join(tmp, "lib_all.lm")).write_text(
        "export function dbl(a: i64): i64 { return a * 2; }\n"
        "export function len(): i64 { return 5; }\n"
    )
    p = os.path.join(tmp, "all_expr.lm")
    pathlib.Path(p).write_text("""import * as lib from "./lib_all.lm";
struct Point { x: i64; y: i64; }
enum Mode { Fast, Slow }
struct Counter { base: i64; function plus(self, n: i64): i64 { return self.base + n; } }
struct Page { counter: Counter; }
struct Ring { used: i64; function len(self): i64 { return self.used; } }
struct Person { name: str }
function half(n: i64): Result<i64, str> { if (n % 2 != 0) { return err("odd"); } return ok(n / 2); }
function quarter(n: i64): Result<i64, str> { const h = n |> half()?; return h |> half(); }
function apply(v: i64, f: (i64) => i64): i64 { return f(v); }
function word(): str { return "abc"; }
function main() {
    const ptr = Point { x: 3, y: 4 };
    const Set = Point { x: 5, y: 6 };
    println(ptr.x);
    println(Set.y);
    const r = Ring { used: 7 };
    println(r.len());
    println(lib.len());
    println(6 |> lib.dbl);
    println(apply(4, lib.dbl));
    const page = Page { counter: Counter { base: 10 } };
    println(5 |> page.counter.plus());
    switch (quarter(12)) { case ok(v): println(v); case err(e): println(e); }
    let words = Vec<str>.new();
    words.push("hey");
    const per = Person { name: "abc" };
    println(words[0][1]);
    println(per.name[1]);
    println(word()[1]);
}
""")
    r = run_luma(["run", p])
    assert r.returncode == 0 and r.stdout.splitlines() == [
        "3", "6", "7", "5", "12", "8", "15", "3", "101", "98", "98"
    ], (r.returncode, r.stdout, r.stderr)


def test_200_206_targets(tmp):
    # #200: epoll/setNonBlocking on macos-x86_64
    p = os.path.join(tmp, "ep.lm")
    pathlib.Path(p).write_text('import * as net from "net";\nfunction main() { println(net.epollCreate()); }\n')
    r = run_luma(["check", p, "--target", "macos-x86_64"])
    assert r.returncode != 0 and "E0501" in r.stderr, r.stderr

    # #206: inb across all 23 targets (10 x86 accepted, 13 non-x86 rejected with E0501)
    p_inb = os.path.join(tmp, "inb.lm")
    pathlib.Path(p_inb).write_text("function main() { unsafe { const b = inb(0x60); } }\n")
    x86_targets = {
        "x86_64", "mbr", "uefi", "linux-kernel", "obj", "macos-x86_64",
        "windows-x86_64", "linux-x86", "windows-x86", "freebsd-x86_64",
    }
    non_x86_targets = {
        "arm-cortex-m", "riscv32", "riscv64", "xtensa", "macos-arm64",
        "linux-arm64", "linux-arm32", "uefi-arm64", "windows-arm64",
        "windows-arm32", "linux-kernel-c", "freebsd-arm64", "esp32s3-c",
    }
    for t in x86_targets:
        r = run_luma(["check", p_inb, "--target", t])
        assert r.returncode == 0, (t, r.stderr)
    for t in non_x86_targets:
        r = run_luma(["check", p_inb, "--target", t])
        assert r.returncode != 0 and "E0501" in r.stderr, (t, r.stderr)


def test_100_lsp_broken_import(tmp):
    shape = pathlib.Path(tmp) / "shape100.lm"
    app = pathlib.Path(tmp) / "app100.lm"
    shape.write_text('export function area(w: i64, h: i64): i64 { return "wide"; }\n')
    app.write_text('import { area } from "./shape100";\nprintln(area(2, 3));\n')
    proc = subprocess.Popen([LUMA, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        def send(msg):
            b = json.dumps(msg).encode()
            proc.stdin.write(f"Content-Length: {len(b)}\r\n\r\n".encode() + b)
            proc.stdin.flush()

        def recv():
            hdr = b""
            while not hdr.endswith(b"\r\n\r\n"):
                hdr += proc.stdout.read(1)
            n = int([l for l in hdr.decode().splitlines() if l.lower().startswith("content-length:")][0].split(":")[1])
            return json.loads(proc.stdout.read(n))

        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        recv()
        send({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {
            "textDocument": {"uri": app.as_uri(), "languageId": "luma", "version": 1, "text": app.read_text()}
        }})
        diags = recv()["params"]["diagnostics"]
        assert len(diags) == 1 and "shape100.lm" in diags[0]["message"], diags

        # Syntax error in unopened imported file
        shape.write_text("export function area( {\n")
        send({"jsonrpc": "2.0", "method": "textDocument/didSave", "params": {"textDocument": {"uri": app.as_uri()}}})
        diags2 = recv()["params"]["diagnostics"]
        assert len(diags2) == 1 and "shape100.lm" in diags2[0]["message"], diags2

        # Fixed on disk -> empty diagnostics on didSave
        shape.write_text("export function area(w: i64, h: i64): i64 { return w * h; }\n")
        send({"jsonrpc": "2.0", "method": "textDocument/didSave", "params": {"textDocument": {"uri": app.as_uri()}}})
        diags3 = recv()["params"]["diagnostics"]
        assert diags3 == [], diags3
    finally:
        proc.terminate()
        proc.wait()


def main():
    with tempfile.TemporaryDirectory() as tmp:
        test_559_enum_struct_decl_errors(tmp)
        test_543_no_cascade_and_defined_at(tmp)
        test_300_caret_alignment(tmp)
        test_540_541_542_lexer(tmp)
        test_558_module_size_limit(tmp)
        test_192_193_194_203_283(tmp)
        test_528_196_561_195_545_546_544(tmp)
        test_200_206_targets(tmp)
        test_100_lsp_broken_import(tmp)
    print("PASS frontend_p2_test (all 22 P2 issues verified)")


if __name__ == "__main__":
    main()
