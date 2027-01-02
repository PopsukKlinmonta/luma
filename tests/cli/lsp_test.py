#!/usr/bin/env python3
"""End-to-end LSP 3.17 JSON-RPC stdio integration test for `luma lsp`."""

import json
import os
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path


HELPER_PREFIX = "/* ไทย 😀 */ export function "
HELPER_SRC = (
    HELPER_PREFIX + "helperDouble(n: i64): i64 {\n"
    "    return n * 2;\n"
    "}\n"
)

GOOD_SRC = (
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


def send_msg(proc: subprocess.Popen, payload: dict, *, ensure_ascii: bool = True) -> None:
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


def request(proc: subprocess.Popen, method: str, uri: str, position=None, *,
            line: int = 0, include: bool = True, req_id=20):
    params = {"textDocument": {"uri": uri}}
    if position is not None:
        params["position"] = {"line": line, "character": position}
    if method == "references":
        params["context"] = {"includeDeclaration": include}
    if method == "formatting":
        params["options"] = {"tabSize": 4, "insertSpaces": True}
    send_msg(proc, {"jsonrpc": "2.0", "id": req_id, "method": "textDocument/" + method,
                    "params": params})
    response = recv_msg(proc)
    assert response["id"] == req_id, response
    return response["result"]


def update(proc: subprocess.Popen, method: str, uri: str, text=None, *,
           version=None, raw: bool = False):
    doc = {"uri": uri}
    params = {"textDocument": doc}
    if method == "didOpen":
        doc.update(languageId="luma", version=1 if version is None else version, text=text)
    elif method == "didChange":
        doc["version"] = 2 if version is None else version
        params["contentChanges"] = text if isinstance(text, list) else [{"text": text}]
    elif text is not None:
        params["text"] = text
    send_msg(proc, {"jsonrpc": "2.0", "method": "textDocument/" + method,
                    "params": params}, ensure_ascii=not raw)
    message = recv_msg(proc)
    assert message["method"] == "textDocument/publishDiagnostics", message
    assert message["params"]["uri"] == uri, message
    return message["params"]["diagnostics"]


def units(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


def location(uri: str, line: int, start: int, length: int) -> dict:
    return {"uri": uri, "range": {"start": {"line": line, "character": start},
                                  "end": {"line": line, "character": start + length}}}


def start_server(luma: str, root: Path, stderr_file):
    proc = subprocess.Popen(
        [luma, "lsp"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=stderr_file,
    )
    send_msg(proc, {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {"processId": None, "rootUri": root.as_uri(), "capabilities": {}},
    })
    init_resp = recv_msg(proc)
    assert init_resp["id"] == 1, init_resp
    send_msg(proc, {"jsonrpc": "2.0", "method": "initialized", "params": {}})
    return proc, init_resp


def stop_server(proc: subprocess.Popen, *, clean: bool = True) -> None:
    try:
        if clean and proc.poll() is None:
            send_msg(proc, {"jsonrpc": "2.0", "id": 99, "method": "shutdown", "params": None})
            sh_resp = recv_msg(proc)
            assert sh_resp["id"] == 99 and sh_resp["result"] is None, sh_resp
            send_msg(proc, {"jsonrpc": "2.0", "method": "exit"})
            rc = proc.wait(timeout=5)
            assert rc == 0, f"expected exit code 0 after shutdown+exit, got {rc}"
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def check_help(luma: str) -> None:
    res = subprocess.run([luma, "help", "lsp"], capture_output=True, text=True, timeout=10)
    assert res.returncode == 0, f"help exited {res.returncode}: {res.stderr!r}"
    assert "Usage: luma lsp" in res.stdout, f"unexpected help output: {res.stdout!r}"


def check_initialize(proc: subprocess.Popen, root: Path, init_resp: dict) -> None:
    caps = init_resp["result"]["capabilities"]
    assert caps["textDocumentSync"] == 1
    assert caps["positionEncoding"] == "utf-16"
    assert caps["hoverProvider"] is True
    assert caps["definitionProvider"] is True
    assert caps["referencesProvider"] is True
    assert caps["documentFormattingProvider"] is True
    assert caps["documentSymbolProvider"] is True
    assert "." in caps["completionProvider"]["triggerCharacters"]
    assert init_resp["result"]["serverInfo"]["name"] == "luma-lsp"


def check_diagnostics(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "diagnostics.lm").as_uri()
    bad_src = (
        "function main() {\n"
        "    const x: i64 = \"wrong\";\n"
        "    x = 5;\n"
        "}\n"
    )
    diags = update(proc, "didOpen", uri, bad_src)
    assert len(diags) >= 2, f"expected >=2 diagnostics, got {diags}"
    codes = {d["code"] for d in diags}
    assert "E0401" in codes and "E0201" in codes, f"unexpected codes: {codes}"
    assert diags[0]["range"]["start"]["line"] == 1

    diags2 = update(proc, "didChange", uri, GOOD_SRC, version=2)
    assert diags2 == [], f"expected 0 diags, got {diags2}"

    assert update(proc, "didClose", uri) == []


def check_hover(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "hover.lm").as_uri()
    assert update(proc, "didOpen", uri, GOOD_SRC) == []

    # Hover on function call `addPt` (line 16, col 15)
    val = request(proc, "hover", uri, 15, line=16, req_id=2)["contents"]["value"]
    assert "function addPt(a: Point, b: Point): Point" in val, f"bad fn hover: {val!r}"

    # Hover on struct `Point` (line 10, col 19)
    val_st = request(proc, "hover", uri, 19, line=10, req_id=3)["contents"]["value"]
    assert "struct Point" in val_st and "x: i64;" in val_st, f"bad struct hover: {val_st!r}"

    # Hover on local var `pts` (line 15, col 5)
    val_var = request(proc, "hover", uri, 5, line=15, req_id=4)["contents"]["value"]
    assert "let pts: Vec<Point>" in val_var, f"bad var hover: {val_var!r}"

    # Hover on enum `Color` (line 18, col 15)
    val_en = request(proc, "hover", uri, 15, line=18, req_id=5)["contents"]["value"]
    assert "enum Color" in val_en and "Red" in val_en, f"bad enum hover: {val_en!r}"

    assert update(proc, "didClose", uri) == []


def check_definition(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "definition.lm").as_uri()
    assert update(proc, "didOpen", uri, GOOD_SRC) == []

    # Go-to-definition: local fn `addPt` (line 16, col 15 -> line 10)
    def_fn = request(proc, "definition", uri, 15, line=16, req_id=6)
    assert def_fn["uri"] == uri
    assert def_fn["range"]["start"]["line"] == 10, f"bad def line: {def_fn}"

    # Go-to-definition: cross-file imported fn `helperDouble` (line 17, col 16 -> helper.lm line 0!)
    def_ext = request(proc, "definition", uri, 16, line=17, req_id=7)
    assert def_ext["uri"].endswith("/helper.lm"), f"bad cross-file uri: {def_ext}"
    assert def_ext["range"]["start"] == {
        "line": 0, "character": units(HELPER_PREFIX),
    }, def_ext

    assert update(proc, "didClose", uri) == []


def check_document_symbols(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "symbols.lm").as_uri()
    assert update(proc, "didOpen", uri, GOOD_SRC) == []

    syms = request(proc, "documentSymbol", uri, req_id=8)
    sym_names = {s["name"]: s["kind"] for s in syms}
    assert sym_names.get("addPt") == 12
    assert sym_names.get("main") == 12
    assert sym_names.get("Point") == 23
    assert sym_names.get("Color") == 10

    assert update(proc, "didClose", uri) == []


def check_completion(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "completion.lm").as_uri()
    assert update(proc, "didOpen", uri, GOOD_SRC) == []

    comp = request(proc, "completion", uri, 4, line=19, req_id=9)
    comp_labels = {c["label"] for c in comp}
    assert {"addPt", "Point", "Color", "println", "Vec"}.issubset(comp_labels)

    dot_comp = request(proc, "completion", uri, 8, line=15, req_id=10)
    dot_labels = {c["label"] for c in dot_comp}
    assert {"push", "pop", "map", "filter"}.issubset(dot_labels), f"bad dot comp: {dot_labels}"
    assert dot_labels.isdisjoint({"x", "y", "trim", "unwrapOr"}), dot_labels

    assert update(proc, "didClose", uri) == []


def check_formatting(proc: subprocess.Popen, root: Path) -> None:
    uri = (root / "formatting.lm").as_uri()
    assert update(proc, "didOpen", uri, GOOD_SRC) == []

    edits = request(proc, "formatting", uri, req_id="fmt-1")
    assert len(edits) == 1
    assert "let ugly = d + 1;" in edits[0]["newText"], f"not formatted: {edits[0]['newText']!r}"

    assert update(proc, "didClose", uri) == []


def check_unknown_method(proc: subprocess.Popen, root: Path) -> None:
    send_msg(proc, {"jsonrpc": "2.0", "id": 11, "method": "luma/unknownMethod", "params": {}})
    unk = recv_msg(proc)
    assert unk["id"] == 11 and unk["error"]["code"] == -32601, unk


def check_manifest_invalidation(proc: subprocess.Popen, root: Path) -> None:
    # Open documents use their own manifest, even when the editor runs
    # outside the workspace. Edits to the manifest must invalidate it.
    pkg_root = root / "manifest_check"
    pkg_root.mkdir()
    uri = (pkg_root / "main.lm").as_uri()
    assert update(proc, "didOpen", uri, "function main() {}\n") == []

    package = pkg_root / "lib"
    package.mkdir()
    (package / "luma.toml").write_text('[lib]\nentry = "api.lm"\n')
    (package / "api.lm").write_text("export function compute(): i64 { return 1; }\n")
    for version, name in [(2, "lib"), (3, "missing"), (4, "lib")]:
        (pkg_root / "luma.toml").write_text(
            f'[dependencies]\ncalc = {{ path = "{name}" }}\n')
        problems = update(
            proc, "didChange", uri,
            'import { compute } from "calc";\nprintln(compute());',
            version=version,
        )
        assert bool(problems) == (name == "missing"), problems

    assert update(proc, "didClose", uri) == []


def check_documents(proc: subprocess.Popen, root: Path) -> None:
    a = (root / "alpha.lm").as_uri()
    b = (root / "bravo.lm").as_uri()
    unknown = (root / "unknown.lm").as_uri()
    alpha = "function alpha() { println(1); }"
    bravo = "function bravo() { println(2); }"
    assert not update(proc, "didOpen", a, alpha)
    assert not update(proc, "didOpen", b, bravo)
    assert "alpha" in request(proc, "formatting", a)[0]["newText"]
    assert [s["name"] for s in request(proc, "documentSymbol", b)] == ["bravo"]
    assert "alpha" in request(proc, "hover", a, 10)["contents"]["value"]
    assert request(proc, "formatting", unknown) == []
    assert request(proc, "hover", unknown, 10) is None
    assert request(proc, "references", unknown, 10) is None
    assert request(proc, "documentSymbol", unknown) == []
    assert request(proc, "completion", unknown, 0) == []
    assert not update(proc, "didSave", b, bravo.replace("bravo", "saved"))
    assert not update(proc, "didChange", a, alpha.replace("alpha", "changed"))
    assert not update(proc, "didSave", b)
    assert "saved" in request(proc, "formatting", b)[0]["newText"]
    assert "changed" in request(proc, "formatting", a)[0]["newText"]
    assert not update(proc, "didClose", b)
    assert request(proc, "formatting", b) == []
    assert "changed" in request(proc, "formatting", a)[0]["newText"]
    changes = [{"text": 'println("} ] {");'}, {"text": alpha}]
    assert not update(proc, "didChange", a, changes)
    assert "alpha" in request(proc, "formatting", a)[0]["newText"]
    partial = [{"range": {"start": {"line": 0, "character": 0},
                          "end": {"line": 0, "character": 0}}, "text": bravo}]
    assert not update(proc, "didChange", a, partial)
    assert request(proc, "formatting", a) == []
    assert not update(proc, "didOpen", a, alpha)
    assert request(proc, "formatting", a + "a" * 2048) == []
    assert "alpha" in request(proc, "formatting", a)[0]["newText"]
    assert not update(proc, "didChange", a, alpha + "\ud800")
    assert request(proc, "formatting", a) == []

    # A range ending before the first CR leaves part of the original file
    # behind when the editor applies the replacement.
    assert not update(proc, "didOpen", a, 'function main() {\r    println("é");\r}')
    edit, = request(proc, "formatting", a)
    assert edit["range"]["end"] == {"line": 2, "character": 1}, edit
    assert "println" in request(proc, "hover", a, 5, line=1)["contents"]["value"]
    assert not update(proc, "didClose", a)

    # Token identity survives slot reuse, assignments and nested shadowing.
    text = """function power(x: i64): i64 {
    let y = x;
    if (true) { const x = y; println(x); }
    y = y + x;
    return x + y;
}
function main() { let x = 13; println(power(x)); }
"""
    assert not update(proc, "didOpen", a, text)
    param = [location(a, line, col, 1) for line, col in [(0, 15), (1, 12), (3, 12), (4, 11)]]
    assert request(proc, "references", a, 15) == param
    assert request(proc, "references", a, 12, line=3, include=False) == param[1:]
    assert request(proc, "definition", a, 12, line=3) == param[0]
    assert request(proc, "references", a, 37, line=2) == [location(a, 2, 22, 1), location(a, 2, 37, 1)]
    assert request(proc, "references", a, 4, line=3) == [
        location(a, line, col, 1) for line, col in [(1, 8), (2, 26), (3, 4), (3, 8), (4, 15)]
    ]
    assert request(proc, "references", a, 39, line=6) == [location(a, 0, 9, 5), location(a, 6, 38, 5)]
    assert request(proc, "references", a, 10, line=6, include=False) == []
    assert request(proc, "references", a, 26, line=6) is None  # integer literal
    assert request(proc, "references", a, 31, line=6) is None  # builtin
    field = """struct Box { x: i64 }
function main() { const x = 3; const box = Box { x: x }; println(box.x + x); }
"""
    assert not update(proc, "didChange", a, field)
    assert request(proc, "references", a, 69, line=1) is None
    assert request(proc, "references", a, 24, line=1) == [location(a, 1, col, 1) for col in (24, 52, 73)]
    # Indexed reads, writes and len() resolve their receiver directly.
    indexed = """function adjust(xs: i64[]) {
    xs[0] = xs[1] + xs.len();
}
"""
    assert not update(proc, "didChange", a, indexed)
    uses = [location(a, 1, col, 2) for col in (4, 12, 20)]
    param = location(a, 0, 16, 2)
    assert request(proc, "references", a, 16) == [param, *uses]
    assert request(proc, "references", a, 4, line=1, include=False) == uses
    assert request(proc, "definition", a, 20, line=1) == param
    closure = "function add(n: i64): (i64) => i64 { return (x) => x + n; }"
    assert not update(proc, "didChange", a, closure)
    assert request(proc, "references", a, closure.index("n:")) == [
        location(a, 0, closure.index("n:"), 1), location(a, 0, closure.index("n;"), 1)
    ]
    # Specializations retain the source declaration and its parameter tokens.
    generic = """function identity<T>(v: T): T { return v; }
println(identity(1));
println(identity(true));
"""
    assert not update(proc, "didChange", a, generic)
    identity = [location(a, line, col, 8) for line, col in [(0, 9), (1, 8), (2, 8)]]
    assert request(proc, "references", a, 9) == identity
    assert request(proc, "references", a, 8, line=2, include=False) == identity[1:]
    assert request(proc, "definition", a, 8, line=1) == identity[0]
    assert request(proc, "references", a, 21) == [location(a, 0, col, 1) for col in (21, 39)]
    assert update(proc, "didChange", a, "println(missing);")
    assert request(proc, "references", a, 9) is None
    assert not update(proc, "didClose", a)

    # A location repeats the entire URI. Oversized lists must leave the
    # JSON-RPC stream usable for the next request.
    large = "file:///" + "a" * 1700 + ".lm"
    assert not update(proc, "didOpen", large, "const x = 3;\n" + "println(x);\n" * 700)
    assert request(proc, "references", large, 6) is None
    assert request(proc, "definition", large, 8, line=2) == location(large, 0, 6, 1)
    assert not update(proc, "didClose", large)

    # The helper does not exist on disk yet. Its first save and its unsaved
    # edits place the definition on different lines. Closing it restores disk.
    folder = root / "library #ภาษา %"
    folder.mkdir()
    helper = folder / "lib+.lm"
    h = helper.as_uri().replace("%2B", "+")
    caller = (folder / "main.lm").as_uri()
    body = "export function shared(): i64 { return 42; }\n"
    imports = 'import { shared } from "./lib+";\nprintln(shared());\n'
    assert not update(proc, "didOpen", h, body)
    assert not update(proc, "didOpen", caller, imports)
    helper.write_text(body)
    for padding in ["\n", "\n\n"]:
        assert not update(proc, "didChange", h, padding + body)
        definition = request(proc, "definition", caller, 9, line=1)
        assert definition["uri"] == h, definition
        assert definition["range"]["start"]["line"] == len(padding), definition
        assert request(proc, "references", caller, 9, line=1) == [
            location(caller, 0, 9, 6), location(caller, 1, 8, 6), definition
        ]
        assert request(proc, "documentSymbol", definition["uri"])[0]["name"] == "shared"
    os.link(helper, folder / "alias.lm")
    assert not update(proc, "didChange", caller, imports.replace("lib+", "alias"))
    definition = request(proc, "definition", caller, 9, line=1)
    assert definition["uri"] == h and definition["range"]["start"]["line"] == 2, definition
    assert not update(proc, "didChange", caller, imports)
    bad = body.replace("return", 'const x: i64 = "bad"; return')
    errors = update(proc, "didChange", h, bad)
    assert any(error["code"] == "E0401" for error in errors), errors
    assert not update(proc, "didSave", caller), "imported diagnostics belong to the helper"
    assert not update(proc, "didClose", h)
    definition = request(proc, "definition", caller, 9, line=1)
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
    assert not update(proc, "didChange", caller, aliases)
    uses = [location(caller, line, col, length) for line, col, length in
            [(0, 9, 6), (0, 19, 3), (3, 8, 3), (4, 12, 6)]]
    assert request(proc, "references", caller, 20) == uses + [definition]
    assert request(proc, "references", caller, 9, line=3, include=False) == uses
    assert request(proc, "references", caller, 13, line=4) == uses + [definition]
    assert request(proc, "definition", caller, 9, line=3) == definition
    assert request(proc, "references", caller, 14, line=5, include=False) == [location(caller, 5, 14, 6)]
    assert request(proc, "references", caller, 10, line=6) is None
    assert not update(proc, "didClose", caller)

    # Both JSON spellings must represent the same UTF-8 text. The emoji takes
    # two UTF-16 units and four bytes. The combining accent is a separate unit.
    prefix = '/* ภาษาไทย é e\u0301 😀 */ '
    text = prefix + 'function compute(): i64 { return 42; } function main() { println(compute()); }'
    for raw in [False, True]:
        assert not update(proc, "didOpen", a, text, raw=raw)
        cursor = units(text[:text.rindex("compute")]) + 1
        hover = request(proc, "hover", a, cursor)
        assert "compute" in hover["contents"]["value"], hover
        loc = request(proc, "definition", a, cursor)
        syms = request(proc, "documentSymbol", a)
        assert loc["uri"] == a and loc["range"] == syms[0]["selectionRange"], (loc, syms)
        start = units(prefix + "function ")
        assert loc["range"] == {"start": {"line": 0, "character": start},
                                "end": {"line": 0, "character": start + 7}}, loc
        assert request(proc, "references", a, cursor) == [loc, location(a, 0, cursor - 1, 7)]
        edit = request(proc, "formatting", a)[0]
        assert prefix.strip() in edit["newText"], edit
        assert edit["range"]["end"] == {"line": 0, "character": units(text)}, edit
        dot = prefix + 'const s = "hello"; println(s.len());'
        update(proc, "didChange", a, dot, raw=raw)
        labels = {item["label"] for item in request(proc, "completion", a, units(dot[:dot.index("len")]))}
        assert {"len", "trim", "split"}.issubset(labels), labels
        assert labels.isdisjoint({"push", "pop", "map"}), labels
        bad = prefix + "println(missing);"
        errors = update(proc, "didChange", a, bad, raw=raw)
        start = units(prefix + "println(")
        assert errors[0]["range"]["start"]["character"] == start, errors
        assert errors[0]["range"]["end"]["character"] == start + 7, errors
        assert not update(proc, "didChange", a, "// first line\r\n" + text, raw=raw)
        assert "compute" in request(proc, "hover", a, cursor, line=1)["contents"]["value"]
        assert not update(proc, "didClose", a)


def run_server_check(name: str, fn, luma: str, root: Path, *, pass_init: bool = False):
    with tempfile.TemporaryFile() as stderr_file:
        proc = None
        ok = False
        err_text = ""
        try:
            proc, init_resp = start_server(luma, root, stderr_file)
            if pass_init:
                fn(proc, root, init_resp)
            else:
                fn(proc, root)
            stop_server(proc, clean=True)
            ok = True
        except Exception:
            err_text = traceback.format_exc()
            if proc is not None:
                stop_server(proc, clean=False)
        stderr_file.flush()
        stderr_file.seek(0)
        stderr_output = stderr_file.read().decode("utf-8", errors="replace")
        return ok, err_text, stderr_output


def main() -> None:
    luma = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"
    failures = []

    try:
        check_help(luma)
        print("PASS help")
    except Exception:
        err = traceback.format_exc()
        print(f"FAIL help\n{err}", file=sys.stderr)
        failures.append(("help", err, ""))

    with tempfile.TemporaryDirectory(prefix="luma_lsp_") as tmp:
        tmp_path = Path(tmp)
        (tmp_path / "helper.lm").write_text(HELPER_SRC, encoding="utf-8")

        checks = [
            ("initialize", check_initialize, True),
            ("diagnostics", check_diagnostics, False),
            ("hover", check_hover, False),
            ("definition", check_definition, False),
            ("document_symbols", check_document_symbols, False),
            ("completion", check_completion, False),
            ("formatting", check_formatting, False),
            ("unknown_method", check_unknown_method, False),
            ("manifest_invalidation", check_manifest_invalidation, False),
            ("documents", check_documents, False),
        ]

        for name, fn, pass_init in checks:
            ok, err_text, stderr_output = run_server_check(
                name, fn, luma, tmp_path, pass_init=pass_init,
            )
            if ok:
                print(f"PASS {name}")
            else:
                print(f"FAIL {name}")
                print(err_text, end="", file=sys.stderr)
                if stderr_output:
                    print(f"--- server stderr ({name}) ---\n{stderr_output}", file=sys.stderr)
                else:
                    print(f"--- server stderr ({name}): <empty> ---", file=sys.stderr)
                failures.append((name, err_text, stderr_output))

    if failures:
        names = ", ".join(name for name, _, _ in failures)
        print(f"FAILED {len(failures)} LSP check(s): {names}", file=sys.stderr)
        sys.exit(1)

    print("PASS LSP protocol, open documents and UTF-16 positions")


if __name__ == "__main__":
    main()
