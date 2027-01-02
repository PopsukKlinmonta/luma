"""Compare diagnostic and safety rejections and exercise nearby valid programs."""

import argparse
import os
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def compile_case(compiler, work, src, mode, expected=None, *, detailed=False):
    exe = work / "app"
    exe.unlink(missing_ok=True)
    flags = ["--release", "-o", exe] if mode == "build" else []
    result = subprocess.run([compiler, mode, src, *flags], cwd=work,
                            capture_output=True, text=True, timeout=10)
    if expected is not None:
        assert result.returncode == 0, (src, result)
        assert "error[" not in result.stdout + result.stderr, (src, result)
        if mode == "build":
            assert subprocess.check_output([exe], cwd=work, timeout=5) == expected, src
        return None
    assert result.returncode == 1 and not exe.exists(), (src, result)
    log = result.stdout + result.stderr
    error = re.search(r"^error\[(E\d{4})\]: (.+)$", log, re.M)
    assert error, (src, result)
    if not detailed:
        return error[1]
    # Require the first error's site, even when no full compiler is available.
    site = re.match(r"\n  --> (.+):([1-9]\d*):([1-9]\d*)\n", log[error.end():])
    assert site, (src, result)
    return error[1], error[2], Path(site[1]), int(site[2]), int(site[3])


def compare_fixtures(compiler, full, work):
    fixtures = [src for folder in ("diagnostics", "safety")
                for src in sorted((ROOT / "tests" / folder).glob("*_fail.lm"))]
    assert fixtures
    for src in fixtures:
        first = None
        for mode in ("check", "build"):
            actual = compile_case(compiler, work, src, mode, detailed=True)
            assert actual[2].is_file(), (src, actual)
            if first:
                assert first == actual, (src, mode, first, actual)
            first = actual
            if full:
                reference = compile_case(full, work, src, mode, detailed=True)
                assert actual == reference, (src, mode, reference, actual)
    print(f"Check and release rejected {len(fixtures)} negative fixtures" +
          (" with matching first error codes, messages and file locations" if full else ""))


def retry_diagnostics(compiler, work):
    # The first arena runs out of generic metadata inside a print argument.
    # No diagnostic from that abandoned parse should reach the caller.
    fixture = ROOT / "tests/run/functional.lm"
    src = work / "retry.lm"
    for mode in ("check", "build"):
        compile_case(compiler, work, fixture, mode, fixture.with_suffix(".out").read_bytes())
        src.write_text(fixture.read_text() + "\nfunction invalid() { println(println(12)); }\n")
        assert compile_case(compiler, work, src, mode) == "E0401"


def batch_sites(compiler, work):
    # The longer name pushes the file table into the usual string literal area.
    files = [work / "short.lm", work / ("x" * 210 + ".lm")]
    for src in files:
        src.write_text('const bad: i64 = "text";\n')
    requests = files + files[::-1]
    result = subprocess.run([compiler, "check", "--batch"], cwd=work, text=True,
                            input="".join(f"{src}\n" for src in requests),
                            capture_output=True, check=True, timeout=10)
    locations = [line for line in result.stdout.splitlines() if line.startswith("  --> ")]
    assert locations == [f"  --> {src}:1:7" for src in requests], result


def variants(compiler, work, full=False):
    src = work / "case.lm"

    def check(source, code=None, output=b"", *, site=None):
        src.write_text(source + "\n")
        for mode in ("check", "build"):
            actual = compile_case(compiler, work, src, mode, None if code else output,
                                  detailed=site is not None)
            if site:
                assert actual[2:] == site, (mode, source, site, actual)
                actual = actual[0]
            assert actual == code, (mode, source, code, actual)

    for literal in (
        "0b", "0B2", "0b_1", "0b1_", "0b1__0", "0b10z",
        "0o", "0O8", "0o_7", "0o7_", "0o7__1", "0o10x",
        "0x", "0x_", "0xFG", bin(1 << 64), oct(1 << 64), hex(1 << 64),
    ):
        check(f"println({literal});", "E0001", site=(src, 1, 9))
    check("const n: u8 = 0b1_0000_0000;", "E0402", site=(src, 1, 15))
    check("const n: u8 = 0o400;", "E0402", site=(src, 1, 15))

    for op in ("<", "<=", ">", ">=", "&&", "||"):
        check(f'const s = "cat"; println("dog" {op} s);', "E0401")
    check('const s = "dog"; println("dog" == s && s != "cat");', output=b"true\n")

    for body in (
        "println(s.len());",
        "if (s == null) { println(s.len()); }",
        "if (s != null) { s = null; println(s.len()); }",
        "if (s != null) { println(s.len()); } println(s.len());",
        "if (s != null || s.len() == 3) { return; }",
        "if (s != null && s.len() > 0 || true) { println(s.len()); }",
        "if (s != null) { let s: str? = null; println(s.len()); }",
    ):
        check(f'function main() {{ let s: str? = "abc"; {body} }}', "E0401")
    check("function main() { let s: str? = null; println(s.len()); }", "E0401")
    check("""
function size(s: str?, t: str?): i64 {
    if (null == s || t == null || s.len() == 0) { return 0; }
    return s.len() + t.len();
}
function main() {
    println(size(null, "x"));
    println(size("abc", "d"));
    let s: str? = "abc";
    if (null != (s) && s.len() == 3) { println(s.len()); }
    if (s == null) { return; } else { println(s.len()); }
    while (s != null) { println(s.len()); s = null; }
    println((s ?? "hi").len());
}""", output=b"0\n4\n3\n3\n3\n2\n")

    check("const x: f32 = 1.0 as f64;", "E0401")
    check("const x: f32 = 1.0 + 2.0;", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println(x + y);", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println(y < x);", "E0401")
    check("let x: f32 = 1.0; const y = 2.0; x += y;", "E0401")
    check("function f(x: f32) {} function main() { const y = 1.0; f(y); }", "E0401")
    check("function f(): f32 { return 1.0 as f64; } function main() {}", "E0401")
    check("const x: f32 = 1.0; const y = 2.0; println((x as f64) + y);", output=b"3\n")
    # Only untyped decimal literals can adapt to another float width.
    add = "function add(a: f32, b: f32): f32 { return a + b; }"
    for expr in ("(1.5 as f64) |> add(2.0)", "1.5 |> add(2.0 as f64)",
                 "(1.5 as f64) |> (x: f32) => x",
                 "match (1) { 1 => 1.0 as f32, _ => 2.0 as f64 }",
                 "match (1) { 1 => 1.0, _ => 2.0 as f32 }",
                 "match (1) { 1 => 1.0 as f32, _ => 2.0 + 3.0 }"):
        check(add + " function main() { println(" + expr + "); }", "E0401")
    check("println(1.5 |> (x: f32, y: f32) => x);", "E0303")
    for target in ("add", "add()", "add(2.0, 3.0)"):
        check(add + " function main() { println(1.5 |> " + target + "); }", "E0303")
    check('function label(x: f32, name: str): f32 { return x; } '
          'function main() { const v: f32 = 1.0; println(v |> label(v)); }', "E0401")
    check("println(1.5 |> (x) => x); println((1.5 as f32) |> (x) => x + 1.5);", output=b"1.5\n3\n")
    check("println(match (2) { 1 => 1.0 as f32, default => -1.5 });", output=b"-1.5\n")
    # The first explicit case fixes the result type, even if the fallback is earlier.
    for arms in ('2 => "str", _ => 1', '_ => 1, 2 => "str"',
                 '1 => "str", 2 => 1, _ => "other"', '1 => null, _ => "str"'):
        check(f"println(match (1) {{ {arms} }});", "E0401")
    for arms in ("1 => 1 as u8, _ => 300", "_ => -1, 1 => 1 as u8",
                 "1 => 1 as u8, 2 => 256, _ => 0"):
        check(f"println(match (2) {{ {arms} }});", "E0402")
    check("println(match (2) { _ => 255, 1 => 1 as u8 });", output=b"255\n")
    check("function pick(n: i64): i64? { const x: i64? = null; "
          "return match (n) { _ => 42, 1 => x, 2 => ((x)) }; } "
          "function main() { println(pick(1) ?? 7); println(pick(2) ?? 8); println(pick(3) ?? 9); }",
          output=b"7\n8\n42\n")
    check("function guarded(x: i64?, n: i64): i64 { if (x != null) { "
          "return match (n) { 1 => (x), _ => 0 }; } return -1; } "
          "function main() { println(guarded(10, 1)); }", output=b"10\n")
    check('println("hello" |> (x) => x); println(true |> (x) => x);', output=b"hello\ntrue\n")
    check('import { argc as count } from "os"; function scale(n: f32): f32 { return n; } '
          'function main() { const scale = (n: f32) => n + 1.0; '
          'const count = (n: f32, b: f32) => n + b; '
          'println(1.5 |> scale); println(1.5 |> count(1.25) |> scale); }', output=b"2.5\n3.75\n")
    check("function f(x: i64): i64 { return x; } function main() { println(true |> f); }", "E0401")
    check("println(true |> (x: i64) => x);", "E0401")
    check("function f(x: u8): u8 { return x; } function main() { println(256 |> f); }", "E0402")
    check('function f(x: i64, y: bool): i64 { return x; } function main() { println(1 |> f("true")); }', "E0401")
    check("const f = (x: i64) => x; println(1 |> f(2));", "E0303")

    check("const x: u8 = 256; println(x);", "E0402")
    check("const x: i8 = -129; println(x);", "E0402", site=(src, 1, 16))
    check("const x: i8 =\n (-129);", "E0402", site=(src, 2, 4))
    check("const x: u8 = 255; println(x);", output=b"255\n")
    check("let x: u8 = 1; x /= -1;", "E0402")
    check("let a: u8[2] = [8; 2]; a[0] += -1;", "E0402")
    check("let x: i8 = 16; let y: i64 = 1152921504606846976; x *= y;", "E0401")
    check("let x: u8 = 1; x >>= true;", "E0401")
    check("let x = i8.MAX; println(x + 18446744073709551615);", "E0402")
    check("let x: i8 = 18446744073709551615; println(x);", "E0402")
    check("let x: u8 = 255; x >>= 1; x &= 15; x ^= 5; x |= 32; println(x);", output=b"42\n")
    check("println(-(9223372036854775808));", output=b"-9223372036854775808\n")
    params = ", ".join(f"a{i}: i64" for i in range(17))
    check(f"function many({params}) {{}} function main() {{}}")

    vectors = """
function grow(mut a: Vec<i64>, b: readonly i64[]) { a.push(b.len()); }
function reset(b: readonly i64[], mut a: Vec<i64>) { a = Vec<i64>.new(); a.push(b.len()); }
function size(b: readonly i64[], n: i64) { println(b.len() + n); }
function push(mut a: Vec<i64>): i64 { a.push(0); return a.len(); }
function main() {
    let a = Vec<i64>.new();
    let b = Vec<i64>.new();
    b.push(5);
"""
    for call, column in (("grow(a, a);", 9), ("reset(a, a);", 7), ("size(a, 2 * push(a));", 6)):
        check(vectors + call + "}", "E0205", site=(src, vectors.count("\n") + 1, column))
    check(vectors + "grow(a, b); reset(b, a); size(a, 2 * push(b)); }", output=b"5\n")

    # Test individual functions so an earlier diagnostic cannot hide a later regression.
    sync = (ROOT / "tests/diagnostics/sync_lifetime_fail.lm").read_text()
    header, *functions, _ = re.split(r"(?=^function )", sync, flags=re.M)
    for function in functions:
        check(header + function + "function main() {}", "E0204")
    check(header + """function main() {
        const n = sync.atomicNew(0);
        if (true) { sync.atomicFree(n); } else { sync.atomicFree(n); }
    }""")

    version = (ROOT / "VERSION").read_text().strip()
    major, minor, patch = map(int, version.split("."))
    for requirement in (f"{major + 1}.0.0", f"v{major}.{minor + 1}", f">={major}.{minor}.{patch + 1}"):
        check(f'@luma("{requirement}")\nprintln(1);', "E0502")
    for requirement in (version, f">={major}.{minor}", "v0.0.0"):
        check(f'@luma("{requirement}") println(1);', output=b"1\n")
    check('// @luma("99.0")\nprintln("@luma");', output=b"@luma\n")

    module = work / "module.lm"
    module.unlink(missing_ok=True)
    entry = 'import { one } from "./module";\nprintln(one());'
    declaration = 'export function one(): i64 { return 1; }'
    check(entry, "E0305")
    module.write_text(declaration)
    check(entry, output=b"1\n")
    check('import { one as local } from "./module"; function local() {} function main() {}', "E0202")
    check('import { one as local } from "./module"; println(local());', output=b"1\n")
    for first in ("fs", "os", "math"):
        check(f'import * as io from "{first}";\nimport * as io from "fs";\nfunction main() {{}}',
              "E0202", site=(src, 2, 13))
    module.write_text('import * as io from "std/os";\nexport function count(): i64 { return io.argc(); }')
    check('import * as io from "fs"; import { count } from "./module"; '
          'function main() { println(io.exists("module.lm")); println(count()); }', output=b"true\n1\n")
    check('import * as files from "std/fs"; function main() { const files = "ok"; println(files.len()); }',
          output=b"2\n")
    check('import { argc as count, argStr } from "std/os"; import { exists } from "std/fs"; '
          'function main() { println(count()); println(exists(argStr(0))); }', output=b"1\ntrue\n")
    check('import * as argc from "std/os"; function main() { println(argc()); }', "E0302")
    check('import { argc as count, argc as count } from "os"; function main() {}',
          "E0202", site=(src, 1, 33))
    check('import { exists as count } from "fs";\nimport { argc as count } from "std/os"; function main() {}',
          "E0202", site=(src, 2, 18))
    check('import { missing as read } from "std/fs"; function main() {}', "E0306", site=(src, 1, 10))
    check('import { argc as count } from "os"; function main() { const count = () => 77; println(count()); }',
          output=b"77\n")
    # Locals take precedence over strEq, and the builtin takes precedence over imports.
    alias = 'import { argc as strEq } from "os"; '
    check(alias + 'function main() { println(strEq("a", "a")); }', output=b"true\n")
    check(alias + 'function main() { println(strEq()); }', "E0303")
    check(alias + 'function main() { println(strEq("a", 1)); }', "E0401")
    check(alias + 'function main() { const strEq = () => 3; println(strEq()); }', output=b"3\n")
    check('import { argc as await } from "std/os"; function main() { println(await()); println(await 3); }',
          output=b"1\n3\n")
    check('import { exists as await } from "std/fs"; function main() { println(await("case.lm")); }',
          output=b"true\n")
    check("function main() { println(await()); }", "E0302")
    for args in ('"x", "y",', '"x" "y"'):
        check(f'import {{ rename }} from "fs"; function main() {{ rename({args}); }}', "E0002")
    check('import { exit as stop } from "os"; function main() { const v: usize = 1; stop(v); }', "E0401")
    for library, name, wrong in (("os", "exit", '"abc"'), ("os", "exec", "11"), ("os", "chdir", "1"),
                                ("fs", "mkdir", "false"), ("fs", "remove", "1"), ("os", "argStr", "1 as u64")):
        call = f'import {{ {name} as run }} from "{library}"; function main() {{ if (false) {{ run('
        for args, code in ((wrong, "E0401"), ("", "E0303"), ("1, 2", "E0303")):
            check(call + args + "); } }", code)
    check('import * as io from "os"; function main() { if (false) { io.exit(9223372036854775808); } }',
          "E0402")
    check('import * as io from "os"; function main() { if (false) { io.exit(1 as u32); } }')
    # A namespace and a callable may share a name, in either declaration order.
    namespace, named = 'import * as io from "fs"; ', 'import { argc as io } from "os"; '
    for imports in (namespace + named, named + namespace):
        check(imports + 'function main() { println(io()); println(io.exists("module.lm")); }',
              output=b"1\ntrue\n")
    module.write_text('function count(): i64 { return 99; }\n' + declaration)
    check('import { one } from "./module"; function main() { println(count()); println(one()); } '
          'import { argc as count } from "std/os";', output=b"1\n1\n")
    module.write_text("println(2);\n" + declaration)
    check(entry, "E0002")
    module.write_text('import { two } from "./inner";\n' + declaration)
    inner = work / "inner.lm"
    inner.unlink(missing_ok=True)
    check(entry, "E0305", site=(module, 1, 21))
    inner.write_text('export function two(): i64 { return 2; }\nprintln(2);')
    check(entry, "E0002", site=(inner, 2, 1))
    inner.write_text(f'@luma("{major + 1}.0.0")\nexport function two(): i64 {{ return 2; }}')
    check(entry, "E0502", site=(inner, 1, 7))


def check_new_project(compiler, work):
    """Verify `luma new` validates directory/project names and extracts the final component."""
    root = work / "new_project_checks"
    root.mkdir()
    (root / "a").mkdir()
    (root / "existing").mkdir()
    (root / "keep_file").write_bytes(b"keep me")

    def snapshot():
        return {p.relative_to(root): p.read_bytes() if p.is_file() else None
                for p in root.rglob("*")}

    def reject(*args):
        before = snapshot()
        res = subprocess.run([compiler, "new", *args], cwd=root,
                             capture_output=True, text=True, timeout=15)
        after = snapshot()
        assert res.returncode != 0 and before == after, (args, res.returncode, res.stdout, res.stderr, before, after)
        assert "created luma project" not in (res.stdout + res.stderr).lower(), (args, res)

    bad_names = [
        "",
        'my"app',
        'a/my"app',
        "-bad",
        "--help",
        "a/-bad",
        "a/-bad///",
        "a\nb",
        "a\rb",
        "a\tb",
        "a\x7fb",
        "/",
        "///",
        ".",
        "..",
        "a/.",
        "a/.///",
        "a/..",
        "a/..///",
        "x" * 241,
        "a/" + "x" * 241,
        "x" * 497,
        "existing",
        "existing/",
        "keep_file",
        "keep_file/",
        "keep_file/child",
        "missing/child",
    ]
    if os.name != "nt":
        bad_names.extend(["my\\app", "a/my\\app"])
        os.symlink("missing_target", root / "dangling")
        bad_names.append("dangling")
        ro_dir = root / "ro_parent"
        ro_dir.mkdir()
        os.chmod(ro_dir, 0o555)
        bad_names.append("ro_parent/child")
    else:
        bad_names.extend(["\\", "C:", "C:\\", "C:/", "C:app"])

    try:
        reject()
        reject("first", "second")
        for name in bad_names:
            reject(name)
    finally:
        if os.name != "nt":
            os.chmod(root / "ro_parent", 0o755)

    def accept(arg, expected_rel, expected_name, run_proj=False):
        res = subprocess.run([compiler, "new", arg], cwd=root,
                             capture_output=True, text=True, timeout=15)
        assert res.returncode == 0, (arg, res.stdout, res.stderr)
        proj = root / expected_rel
        manifest = (proj / "luma.toml").read_text(encoding="utf-8")
        main_src = (proj / "src/main.lm").read_text(encoding="utf-8")
        assert f'name = "{expected_name}"' in manifest.splitlines(), (arg, manifest)
        assert f'println("Hello from {expected_name}!");' in main_src, (arg, main_src)
        chk = subprocess.run([compiler, "check", "src/main.lm"], cwd=proj,
                             capture_output=True, text=True, timeout=15)
        assert chk.returncode == 0, (arg, chk.stdout, chk.stderr)
        if run_proj:
            run_res = subprocess.run([compiler, "run"], cwd=proj,
                                     capture_output=True, text=True, timeout=30)
            assert run_res.returncode == 0 and run_res.stdout == f"Hello from {expected_name}!\n", (arg, run_res)

    accept("my_app", Path("my_app"), "my_app", run_proj=True)
    accept("./dot_rel", Path("dot_rel"), "dot_rel")
    accept("a/b", Path("a/b"), "b", run_proj=True)
    accept("a/trailing///", Path("a/trailing"), "trailing")
    accept("caf\u00e9", Path("caf\u00e9"), "caf\u00e9", run_proj=True)
    accept("my$app", Path("my$app"), "my$app")
    accept("x" * 240, Path("x" * 240), "x" * 240)
    abs_proj = root / "abs_proj"
    accept(str(abs_proj), Path("abs_proj"), "abs_proj")
    sub_cwd = root / "sub_cwd"
    sub_cwd.mkdir()
    sib_res = subprocess.run([compiler, "new", "../sib_proj"], cwd=sub_cwd,
                             capture_output=True, text=True, timeout=15)
    assert sib_res.returncode == 0, sib_res
    assert 'name = "sib_proj"' in (root / "sib_proj/luma.toml").read_text(encoding="utf-8").splitlines()
    if os.name == "nt":
        accept("a\\win_proj", Path("a/win_proj"), "win_proj")
        accept("a\\win_trail\\\\", Path("a/win_trail"), "win_trail")
    else:
        deep_parent = Path(*(["d" * 31] * 8))
        (root / deep_parent).mkdir(parents=True)
        deep_name = "p" * (496 - len(deep_parent.as_posix()) - 1)
        assert len(f"{deep_parent.as_posix()}/{deep_name}") == 496 and len(deep_name) <= 240
        accept(f"{deep_parent.as_posix()}/{deep_name}", deep_parent / deep_name, deep_name)

        # If chdir fails after mkdir (e.g., non-searchable umask), never write into CWD.
        umask_dir = root / "umask_check"
        umask_dir.mkdir()
        sentinel = b"sentinel manifest\n"
        (umask_dir / "luma.toml").write_bytes(sentinel)
        res = subprocess.run([compiler, "new", "unsearchable"], cwd=umask_dir,
                             umask=0o111, capture_output=True, text=True, timeout=15)
        if (umask_dir / "unsearchable").exists():
            os.chmod(umask_dir / "unsearchable", 0o755)
        assert res.returncode != 0, res
        assert (umask_dir / "luma.toml").read_bytes() == sentinel
        assert not (umask_dir / "src").exists()

        umask_empty = root / "umask_empty"
        umask_empty.mkdir()
        res_empty = subprocess.run([compiler, "new", "unsearchable2"], cwd=umask_empty,
                                   umask=0o111, capture_output=True, text=True, timeout=15)
        if (umask_empty / "unsearchable2").exists():
            os.chmod(umask_empty / "unsearchable2", 0o755)
        assert res_empty.returncode != 0, res_empty
        assert not (umask_empty / "luma.toml").exists()
        assert not (umask_empty / "src").exists()

    init_dir = root / "init_check"
    init_dir.mkdir()
    init_res = subprocess.run([compiler, "init"], cwd=init_dir,
                              capture_output=True, text=True, timeout=15)
    assert init_res.returncode == 0, init_res
    assert 'name = "luma_app"' in (init_dir / "luma.toml").read_text(encoding="utf-8").splitlines()
    chk_init = subprocess.run([compiler, "check", "src/main.lm"], cwd=init_dir,
                              capture_output=True, text=True, timeout=15)
    assert chk_init.returncode == 0, chk_init


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--full", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        if args.full:
            variants(args.full.resolve(), work, full=True)
        compare_fixtures(args.compiler.resolve(), args.full and args.full.resolve(), work)
        retry_diagnostics(args.compiler.resolve(), work)
        batch_sites(args.compiler.resolve(), work)
        variants(args.compiler.resolve(), work)
        check_new_project(args.compiler.resolve(), work)
