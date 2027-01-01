#!/usr/bin/env python3
"""End-to-end LSP 3.17 JSON-RPC stdio integration test for `luma lsp`."""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def send_msg(proc: subprocess.Popen, payload: dict, *, ensure_ascii=True) -> None:
    body = json.dumps(payload, ensure_ascii=ensure_ascii).encode("utf-8")
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    assert proc.stdin is not None
    proc.stdin.write(header + body)
    proc.stdin.flush()


def recv_msg(proc: subprocess.Popen) -> dict:
    assert proc.stdout is not None
    content_length = None
    while True:
        line = proc.stdout.readline()
        if not line:
            raise EOFError("LSP server closed stdout unexpectedly")
        line_s = line.decode("ascii").strip()
        if not line_s:
            break
        if line_s.lower().startswith("content-length:"):
            content_length = int(line_s.split(":", 1)[1].strip())
    assert content_length is not None, "Missing Content-Length header"
    body = b""
    while len(body) < content_length:
        chunk = proc.stdout.read(content_length - len(body))
        if not chunk:
            raise EOFError("Truncated LSP body")
        body += chunk
    return json.loads(body.decode("utf-8"))


def check_documents(proc, root):
    def request(method, uri, position=None, *, line=0, include=True):
        params = {"textDocument": {"uri": uri}}
        if position is not None:
            params["position"] = {"line": line, "character": position}
        if method == "references":
            params["context"] = {"includeDeclaration": include}
        if method == "formatting":
            params["options"] = {"tabSize": 4, "insertSpaces": True}
        send_msg(proc, {"jsonrpc": "2.0", "id": 20, "method": "textDocument/" + method,
                        "params": params})
        response = recv_msg(proc)
        assert response["id"] == 20, response
        return response["result"]

    def update(method, uri, text=None, *, raw=False):
        doc = {"uri": uri}
        params = {"textDocument": doc}
        if method == "didOpen":
            doc.update(languageId="luma", version=1, text=text)
        elif method == "didChange":
            doc["version"] = 2
            params["contentChanges"] = text if isinstance(text, list) else [{"text": text}]
        elif text is not None:
            params["text"] = text
        send_msg(proc, {"jsonrpc": "2.0", "method": "textDocument/" + method,
                        "params": params}, ensure_ascii=not raw)
        message = recv_msg(proc)
        assert message["method"] == "textDocument/publishDiagnostics", message
        assert message["params"]["uri"] == uri, message
        return message["params"]["diagnostics"]

    def units(text):
        return len(text.encode("utf-16-le")) // 2

    def location(uri, line, start, length):
        return {"uri": uri, "range": {"start": {"line": line, "character": start},
                                      "end": {"line": line, "character": start + length}}}

    a = (root / "alpha.lm").as_uri()
    b = (root / "bravo.lm").as_uri()
    unknown = (root / "unknown.lm").as_uri()
    alpha = "function alpha() { println(1); }"
    bravo = "function bravo() { println(2); }"
    assert not update("didOpen", a, alpha)
    assert not update("didOpen", b, bravo)
    assert "alpha" in request("formatting", a)[0]["newText"]
    assert [s["name"] for s in request("documentSymbol", b)] == ["bravo"]
    assert "alpha" in request("hover", a, 10)["contents"]["value"]
    assert request("formatting", unknown) == []
    assert request("hover", unknown, 10) is None
    assert request("references", unknown, 10) is None
    assert request("documentSymbol", unknown) == []
    assert request("completion", unknown, 0) == []
    assert not update("didSave", b, bravo.replace("bravo", "saved"))
    assert not update("didChange", a, alpha.replace("alpha", "changed"))
    assert not update("didSave", b)
    assert "saved" in request("formatting", b)[0]["newText"]
    assert "changed" in request("formatting", a)[0]["newText"]
    assert not update("didClose", b)
    assert request("formatting", b) == []
    assert "changed" in request("formatting", a)[0]["newText"]
    changes = [{"text": 'println("} ] {");'}, {"text": alpha}]
    assert not update("didChange", a, changes)
    assert "alpha" in request("formatting", a)[0]["newText"]
    partial = [{"range": {"start": {"line": 0, "character": 0},
                          "end": {"line": 0, "character": 0}}, "text": bravo}]
    assert not update("didChange", a, partial)
    assert request("formatting", a) == []
    assert not update("didOpen", a, alpha)
    assert request("formatting", a + "a" * 2048) == []
    assert "alpha" in request("formatting", a)[0]["newText"]
    assert not update("didChange", a, alpha + "\ud800")
    assert request("formatting", a) == []

    # JSON-escaped control bytes must survive a format-on-save edit. Form
    # feeds take two input bytes each and can expand to six in the reply.
    for payload in ("\f\x01\x1b\b", "\f" * 180_000):
        text = 'function main(){println("' + payload + '");}'
        assert not update("didOpen", a, text)
        edit, = request("formatting", a)
        assert '"' + payload + '"' in edit["newText"]
        assert not update("didClose", a)

    # A range ending before the first CR leaves part of the original file
    # behind when the editor applies the replacement.
    assert not update("didOpen", a, 'function main() {\r    println("é");\r}')
    edit, = request("formatting", a)
    assert edit["range"]["end"] == {"line": 2, "character": 1}, edit
    assert "println" in request("hover", a, 5, line=1)["contents"]["value"]
    assert not update("didClose", a)

    # Token identity survives slot reuse, assignments and nested shadowing.
    text = """function power(x: i64): i64 {
    let y = x;
    if (true) { const x = y; println(x); }
    y = y + x;
    return x + y;
}
function main() { let x = 13; println(power(x)); }
"""
    assert not update("didOpen", a, text)
    param = [location(a, line, col, 1) for line, col in [(0, 15), (1, 12), (3, 12), (4, 11)]]
    assert request("references", a, 15) == param
    assert request("references", a, 12, line=3, include=False) == param[1:]
    assert request("definition", a, 12, line=3) == param[0]
    assert request("references", a, 37, line=2) == [location(a, 2, 22, 1), location(a, 2, 37, 1)]
    assert request("references", a, 4, line=3) == [
        location(a, line, col, 1) for line, col in [(1, 8), (2, 26), (3, 4), (3, 8), (4, 15)]
    ]
    assert request("references", a, 39, line=6) == [location(a, 0, 9, 5), location(a, 6, 38, 5)]
    assert request("references", a, 10, line=6, include=False) == []
    assert request("references", a, 26, line=6) is None  # integer literal
    assert request("references", a, 31, line=6) is None  # builtin
    field = """struct Box { x: i64 }
function main() { const x = 3; const box = Box { x: x }; println(box.x + x); }
"""
    assert not update("didChange", a, field)
    assert request("references", a, 69, line=1) is None
    assert request("references", a, 24, line=1) == [location(a, 1, col, 1) for col in (24, 52, 73)]
    # Indexed reads, writes and len() resolve their receiver directly.
    indexed = """function adjust(xs: i64[]) {
    xs[0] = xs[1] + xs.len();
}
"""
    assert not update("didChange", a, indexed)
    uses = [location(a, 1, col, 2) for col in (4, 12, 20)]
    param = location(a, 0, 16, 2)
    assert request("references", a, 16) == [param, *uses]
    assert request("references", a, 4, line=1, include=False) == uses
    assert request("definition", a, 20, line=1) == param
    closure = "function add(n: i64): (i64) => i64 { return (x) => x + n; }"
    assert not update("didChange", a, closure)
    assert request("references", a, closure.index("n:")) == [
        location(a, 0, closure.index("n:"), 1), location(a, 0, closure.index("n;"), 1)
    ]
    # Specializations retain the source declaration and its parameter tokens.
    generic = """function identity<T>(v: T): T { return v; }
println(identity(1));
println(identity(true));
"""
    assert not update("didChange", a, generic)
    identity = [location(a, line, col, 8) for line, col in [(0, 9), (1, 8), (2, 8)]]
    assert request("references", a, 9) == identity
    assert request("references", a, 8, line=2, include=False) == identity[1:]
    assert request("definition", a, 8, line=1) == identity[0]
    assert request("references", a, 21) == [location(a, 0, col, 1) for col in (21, 39)]
    assert update("didChange", a, "println(missing);")
    assert request("references", a, 9) is None
    assert not update("didClose", a)

    # A location repeats the entire URI. Oversized lists must leave the
    # JSON-RPC stream usable for the next request.
    large = "file:///" + "a" * 1700 + ".lm"
    assert not update("didOpen", large, "const x = 3;\n" + "println(x);\n" * 1900)
    assert request("references", large, 6) is None
    assert request("definition", large, 8, line=2) == location(large, 0, 6, 1)
    assert not update("didClose", large)

    # The helper does not exist on disk yet. Its first save and its unsaved
    # edits place the definition on different lines. Closing it restores disk.
    folder = root / "library #ภาษา %"
    folder.mkdir()
    helper = folder / "lib+.lm"
    h = helper.as_uri().replace("%2B", "+")
    caller = (folder / "main.lm").as_uri()
    body = "export function shared(): i64 { return 42; }\n"
    imports = 'import { shared } from "./lib+";\nprintln(shared());\n'
    assert not update("didOpen", h, body)
    assert not update("didOpen", caller, imports)
    helper.write_text(body)
    for padding in ["\n", "\n\n"]:
        assert not update("didChange", h, padding + body)
        definition = request("definition", caller, 9, line=1)
        assert definition["uri"] == h, definition
        assert definition["range"]["start"]["line"] == len(padding), definition
        assert request("references", caller, 9, line=1) == [
            location(caller, 0, 9, 6), location(caller, 1, 8, 6), definition
        ]
        assert request("documentSymbol", definition["uri"])[0]["name"] == "shared"
    os.link(helper, folder / "alias.lm")
    assert not update("didChange", caller, imports.replace("lib+", "alias"))
    definition = request("definition", caller, 9, line=1)
    assert definition["uri"] == h and definition["range"]["start"]["line"] == 2, definition
    assert not update("didChange", caller, imports)
    bad = body.replace("return", 'const x: i64 = "bad"; return')
    errors = update("didChange", h, bad)
    assert any(error["code"] == "E0401" for error in errors), errors
    assert not update("didSave", caller), "imported diagnostics belong to the helper"
    assert not update("didClose", h)
    definition = request("definition", caller, 9, line=1)
    assert definition["uri"] == helper.as_uri(), definition
    assert definition["range"]["start"]["line"] == 0, definition
    # Aliases and namespace calls refer to the target declaration, even
    # when another import exports the same spelling. Ignore strings and comments.
    (folder / "other.lm").write_text(body)
    aliases = """import { shared as run } from "./lib+";
import * as lib from "./lib+";
import * as other from "./other";
println(run());
println(lib.shared());
println(other.shared());
println("run"); // shared
"""
    assert not update("didChange", caller, aliases)
    uses = [location(caller, line, col, length) for line, col, length in
            [(0, 9, 6), (0, 19, 3), (3, 8, 3), (4, 12, 6)]]
    assert request("references", caller, 20) == uses + [definition]
    assert request("references", caller, 9, line=3, include=False) == uses
    assert request("references", caller, 13, line=4) == uses + [definition]
    assert request("definition", caller, 9, line=3) == definition
    assert request("references", caller, 14, line=5, include=False) == [location(caller, 5, 14, 6)]
    assert request("references", caller, 10, line=6) is None
    assert not update("didClose", caller)

    # Both JSON spellings must represent the same UTF-8 text. The emoji takes
    # two UTF-16 units and four bytes. The combining accent is a separate unit.
    prefix = '/* ภาษาไทย é e\u0301 😀 */ '
    text = prefix + 'function compute(): i64 { return 42; } function main() { println(compute()); }'
    for raw in [False, True]:
        assert not update("didOpen", a, text, raw=raw)
        cursor = units(text[:text.rindex("compute")]) + 1
        hover = request("hover", a, cursor)
        assert "compute" in hover["contents"]["value"], hover
        loc = request("definition", a, cursor)
        syms = request("documentSymbol", a)
        assert loc["uri"] == a and loc["range"] == syms[0]["selectionRange"], (loc, syms)
        start = units(prefix + "function ")
        assert loc["range"] == {"start": {"line": 0, "character": start},
                                "end": {"line": 0, "character": start + 7}}, loc
        assert request("references", a, cursor) == [loc, location(a, 0, cursor - 1, 7)]
        edit = request("formatting", a)[0]
        assert prefix.strip() in edit["newText"], edit
        assert edit["range"]["end"] == {"line": 0, "character": units(text)}, edit
        dot = prefix + 'const s = "hello"; println(s.len());'
        update("didChange", a, dot, raw=raw)
        labels = {item["label"] for item in request("completion", a, units(dot[:dot.index("len")]))}
        assert {"len", "trim", "split"}.issubset(labels), labels
        assert labels.isdisjoint({"push", "pop", "map"}), labels
        bad = prefix + "println(missing);"
        errors = update("didChange", a, bad, raw=raw)
        start = units(prefix + "println(")
        assert errors[0]["range"]["start"]["character"] == start, errors
        assert errors[0]["range"]["end"]["character"] == start + 7, errors
        assert not update("didChange", a, "// first line\r\n" + text, raw=raw)
        assert "compute" in request("hover", a, cursor, line=1)["contents"]["value"]
        assert not update("didClose", a)


def main() -> None:
    luma = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"

    # Check `luma help lsp`
    help_out = subprocess.check_output([luma, "help", "lsp"], text=True, timeout=10)
    assert "Usage: luma lsp" in help_out, f"unexpected help output: {help_out!r}"

    with tempfile.TemporaryDirectory(prefix="luma_lsp_") as tmp:
        tmp_path = Path(tmp)
        helper_file = tmp_path / "helper.lm"
        helper_prefix = "/* ไทย 😀 */ export function "
        helper_file.write_text(
            helper_prefix + "helperDouble(n: i64): i64 {\n"
            "    return n * 2;\n"
            "}\n",
            encoding="utf-8",
        )
        main_file = tmp_path / "main.lm"
        main_uri = main_file.as_uri()

        proc = subprocess.Popen(
            [luma, "lsp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            # 1. initialize
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"processId": None, "rootUri": tmp_path.as_uri(), "capabilities": {}},
            })
            resp = recv_msg(proc)
            assert resp["id"] == 1
            caps = resp["result"]["capabilities"]
            assert caps["textDocumentSync"] == 1
            assert caps["positionEncoding"] == "utf-16"
            assert caps["hoverProvider"] is True
            assert caps["definitionProvider"] is True
            assert caps["referencesProvider"] is True
            assert caps["documentFormattingProvider"] is True
            assert caps["documentSymbolProvider"] is True
            assert "." in caps["completionProvider"]["triggerCharacters"]
            assert resp["result"]["serverInfo"]["name"] == "luma-lsp"

            # 2. initialized
            send_msg(proc, {"jsonrpc": "2.0", "method": "initialized", "params": {}})

            # 3. didOpen with deliberate type error & immutability error
            bad_src = (
                "function main() {\n"
                "    const x: i64 = \"wrong\";\n"
                "    x = 5;\n"
                "}\n"
            )
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didOpen",
                "params": {
                    "textDocument": {
                        "uri": main_uri,
                        "languageId": "luma",
                        "version": 1,
                        "text": bad_src,
                    }
                },
            })
            diag_msg = recv_msg(proc)
            assert diag_msg["method"] == "textDocument/publishDiagnostics"
            assert diag_msg["params"]["uri"] == main_uri
            diags = diag_msg["params"]["diagnostics"]
            assert len(diags) >= 2, f"expected >=2 diagnostics, got {diags}"
            codes = {d["code"] for d in diags}
            assert "E0401" in codes and "E0201" in codes, f"unexpected codes: {codes}"
            assert diags[0]["range"]["start"]["line"] == 1

            # 4. didChange fixing the code (with imports, structs, enums, Vec<Point>, Point?)
            good_src = (
                "import { helperDouble } from \"./helper\";\n"
                "struct Point {\n"
                "    x: i64;\n"
                "    y: i64;\n"
                "}\n"
                "enum Color {\n"
                "    Red,\n"
                "    Green,\n"
                "    Blue\n"
                "}\n"
                "function addPt(a: Point, b: Point): Point {\n"
                "    return Point { x: a.x + b.x, y: a.y + b.y };\n"
                "}\n"
                "function main() {\n"
                "    let pts = Vec<Point>.new();\n"
                "    pts.push(Point { x: 1, y: 2 });\n"
                "    const p = addPt(pts[0], Point { x: 3, y: 4 });\n"
                "    const d = helperDouble(p.x);\n"
                "    const c = Color.Red;\n"
                "    let   ugly=d+1;\n"
                "    println(ugly);\n"
                "}\n"
            )
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didChange",
                "params": {
                    "textDocument": {"uri": main_uri, "version": 2},
                    "contentChanges": [{"text": good_src}],
                },
            })
            diag_msg2 = recv_msg(proc)
            assert diag_msg2["method"] == "textDocument/publishDiagnostics"
            assert diag_msg2["params"]["diagnostics"] == [], f"expected 0 diags, got {diag_msg2}"

            # 5. Hover on function call `addPt` (line 16, col 15)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 15}},
            })
            hov = recv_msg(proc)
            assert hov["id"] == 2
            val = hov["result"]["contents"]["value"]
            assert "function addPt(a: Point, b: Point): Point" in val, f"bad fn hover: {val!r}"

            # Hover on struct `Point` (line 10, col 19)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 10, "character": 19}},
            })
            hov_st = recv_msg(proc)
            val_st = hov_st["result"]["contents"]["value"]
            assert "struct Point" in val_st and "x: i64;" in val_st, f"bad struct hover: {val_st!r}"

            # Hover on local var `pts` (line 15, col 5)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 15, "character": 5}},
            })
            hov_var = recv_msg(proc)
            val_var = hov_var["result"]["contents"]["value"]
            assert "let pts: Vec<Point>" in val_var, f"bad var hover: {val_var!r}"

            # Hover on enum `Color` (line 18, col 15)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 18, "character": 15}},
            })
            hov_en = recv_msg(proc)
            val_en = hov_en["result"]["contents"]["value"]
            assert "enum Color" in val_en and "Red" in val_en, f"bad enum hover: {val_en!r}"

            # 6. Go-to-definition: local fn `addPt` (line 16, col 15 -> line 10)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 6,
                "method": "textDocument/definition",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 15}},
            })
            def_fn = recv_msg(proc)
            assert def_fn["result"]["uri"] == main_uri
            assert def_fn["result"]["range"]["start"]["line"] == 10, f"bad def line: {def_fn}"

            # Go-to-definition: cross-file imported fn `helperDouble` (line 17, col 16 -> helper.lm line 0!)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 7,
                "method": "textDocument/definition",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 17, "character": 16}},
            })
            def_ext = recv_msg(proc)
            assert def_ext["result"]["uri"].endswith("/helper.lm"), f"bad cross-file uri: {def_ext}"
            assert def_ext["result"]["range"]["start"] == {
                "line": 0, "character": len(helper_prefix.encode("utf-16-le")) // 2,
            }, def_ext

            # 7. documentSymbol
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 8,
                "method": "textDocument/documentSymbol",
                "params": {"textDocument": {"uri": main_uri}},
            })
            syms = recv_msg(proc)["result"]
            sym_names = {s["name"]: s["kind"] for s in syms}
            assert sym_names.get("addPt") == 12
            assert sym_names.get("main") == 12
            assert sym_names.get("Point") == 23
            assert sym_names.get("Color") == 10

            # 8. Completion: general + dot-triggered (`pts.` on line 15, col 8)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 9,
                "method": "textDocument/completion",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 19, "character": 4}},
            })
            comp = recv_msg(proc)["result"]
            comp_labels = {c["label"] for c in comp}
            assert {"addPt", "Point", "Color", "println", "Vec"}.issubset(comp_labels)

            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 10,
                "method": "textDocument/completion",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 15, "character": 8}},
            })
            dot_comp = recv_msg(proc)["result"]
            dot_labels = {c["label"] for c in dot_comp}
            assert {"push", "pop", "map", "filter"}.issubset(dot_labels), f"bad dot comp: {dot_labels}"
            assert dot_labels.isdisjoint({"x", "y", "trim", "unwrapOr"}), dot_labels

            # 9. Formatting
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": "fmt-1",
                "method": "textDocument/formatting",
                "params": {"textDocument": {"uri": main_uri}, "options": {"tabSize": 4, "insertSpaces": True}},
            })
            fmt_resp = recv_msg(proc)
            assert fmt_resp["id"] == "fmt-1"
            edits = fmt_resp["result"]
            assert len(edits) == 1
            assert "let ugly = d + 1;" in edits[0]["newText"], f"not formatted: {edits[0]['newText']!r}"

            # 10. Unknown method returns -32601
            send_msg(proc, {"jsonrpc": "2.0", "id": 11, "method": "luma/unknownMethod", "params": {}})
            unk = recv_msg(proc)
            assert unk["id"] == 11 and unk["error"]["code"] == -32601

            # Open documents use their own manifest, even when the editor runs
            # outside the workspace. Edits to the manifest must invalidate it.
            package = tmp_path / "lib"
            package.mkdir()
            (package / "luma.toml").write_text('[lib]\nentry = "api.lm"\n')
            (package / "api.lm").write_text("export function compute(): i64 { return 1; }\n")
            for version, name in [(3, "lib"), (4, "missing"), (5, "lib")]:
                (tmp_path / "luma.toml").write_text(
                    f'[dependencies]\ncalc = {{ path = "{name}" }}\n')
                send_msg(proc, {
                    "jsonrpc": "2.0", "method": "textDocument/didChange",
                    "params": {
                        "textDocument": {"uri": main_uri, "version": version},
                        "contentChanges": [{"text": 'import { compute } from "calc";\nprintln(compute());'}],
                    },
                })
                problems = recv_msg(proc)["params"]["diagnostics"]
                assert bool(problems) == (name == "missing"), problems

            # 11. didClose clears diagnostics
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didClose",
                "params": {"textDocument": {"uri": main_uri}},
            })
            close_diag = recv_msg(proc)
            assert close_diag["method"] == "textDocument/publishDiagnostics"
            assert close_diag["params"]["diagnostics"] == []

            check_documents(proc, tmp_path)

            # 12. shutdown + exit
            send_msg(proc, {"jsonrpc": "2.0", "id": 99, "method": "shutdown", "params": None})
            sh_resp = recv_msg(proc)
            assert sh_resp["id"] == 99 and sh_resp["result"] is None
            send_msg(proc, {"jsonrpc": "2.0", "method": "exit"})
            rc = proc.wait(timeout=5)
            assert rc == 0, f"expected exit code 0 after shutdown+exit, got {rc}"
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    print("PASS LSP protocol, open documents and UTF-16 positions")


if __name__ == "__main__":
    main()
