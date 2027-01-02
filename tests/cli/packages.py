"""Exercise editable path dependencies with the full compiler on each desktop host."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def test_packages(compiler, root):
    def invoke(cwd, *args, error=None):
        proc = subprocess.run([compiler, *args], cwd=cwd, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, encoding="utf-8", timeout=20)
        if error is None:
            assert proc.returncode == 0, (args, proc.stdout)
        else:
            assert proc.returncode in (1, 2) and error in proc.stdout, (args, proc.stdout)
        return proc.stdout.strip()

    app = root / "viewer"
    library = root / "geometry"
    manifest = app / "luma.toml"
    source = app / "src/main.lm"
    child = library / "luma.toml"
    invoke(root, "new", app.name)
    invoke(root, "new", library.name, "--template", "lib")
    assert '[lib]\nentry = "src/main.lm"' in child.read_text()
    assert "install --path" in invoke(root, "help", "install")
    invoke(root, "install", "--path", "geometry", error="luma.toml")
    invoke(app, "install", "geometry@1.0", error="Usage")
    original = manifest.read_bytes()
    for bad in ["../missing", ".", "", "../bad\npath", '../bad"path']:
        invoke(app, "install", "--path", bad, error="error")
        assert manifest.read_bytes() == original
    temp = app / ".luma.toml.tmp"
    temp.write_text("preserve me")
    invoke(app, "install", "--path", "../geometry", error="cannot update")
    assert temp.read_text() == "preserve me" and manifest.read_bytes() == original
    temp.unlink()
    hardlink = root / "luma_hardlink.toml"
    os.link(manifest, hardlink)
    try:
        invoke(app, "install", "--path", "../geometry", error="cannot update manifest")
        assert manifest.read_bytes() == original and hardlink.read_bytes() == original
    finally:
        hardlink.unlink()
    shadow = app / "src/geometry.lm"
    shadow.write_text("// local module")
    invoke(app, "install", "--path", "../geometry", error="ambiguous")
    assert manifest.read_bytes() == original
    shadow.unlink()

    invoke(app, "install", "--path", "../geometry")
    installed = manifest.read_bytes()
    assert installed.startswith(original) and b'geometry = { path = "../geometry" }' in installed
    invoke(app, "install", "--path", "../geometry")
    assert manifest.read_bytes() == installed and not temp.exists()
    source.write_text('import { lumaAdd } from "geometry";\nprintln(lumaAdd(20, 22));\n')
    invoke(app, "check")
    invoke(app, "build", "--release")
    assert invoke(app, "run") == "42"
    assert invoke(root, "viewer/src/main.lm") == "42"
    assert invoke(root, "run", str(source)) == "42"
    for dest in [child, library / "src/main.lm"]:
        data = dest.read_bytes()
        invoke(app, "build", "-o", str(dest), error="overwrite")
        assert dest.read_bytes() == data
    if os.name != "nt":
        alias = app / "alias"
        alias.symlink_to(child)
        invoke(app, "build", "-o", str(alias), error="overwrite")

    # Give the application and library different bindings for the same name.
    # Only an explicit import of the wrapper should expose the child's function.
    inner = root / "support files"
    inner.mkdir()
    (inner / "luma.toml").write_text('[package]\nname="units"\n[lib]\nentry="u.lm"\n')
    unit = inner / "u.lm"
    unit.write_text("export function factor(): i64 { return 7; }\n")
    invoke(library, "install", "--path", "../support files")
    child.write_text(child.read_text().replace('entry = "src/main.lm"', 'entry = "src/area.lm"'))
    area = library / "src/area.lm"
    area.write_text('import { height } from "./helper";\n'
                    'export function area(w: i64): i64 { return w * height(); }\n')
    (library / "src/helper.lm").write_text('import { factor } from "units";\n'
                                           'export function height(): i64 { return factor(); }\n')
    source.write_text('import * as geo from "geometry";\nprintln(geo.area(6));\n')
    assert invoke(app, "run", "--release", "--single-core") == "42"
    unit.write_text("export function factor(): i64 { return 8; }\n")
    assert invoke(app, "run") == "48"
    (app / "tests/basic.lm").write_text('import { area } from "geometry";\n'
                                         '@test\nfunction test_area() { assert(area(6) == 48); }\n')
    assert "1 passed" in invoke(app, "test")
    extra = app / "tests" / "second test.lm"
    extra.write_text("@test\nfunction test_second() { assert(3 + 4 == 7); }\n")
    assert "2 passed" in invoke(app, "test")
    assert "2 passed" in invoke(app, "test", "tests")
    extra.unlink()
    source.write_text('import { factor } from "units";\nprintln(factor());\n')
    invoke(app, "check", error="E0305")
    invoke(root, "new", "units", "--template", "lib")
    (root / "units/src/main.lm").write_text('export function factor(): i64 { return 2; }\n')
    manifest.write_bytes(installed + b'\n# preserve the native table\r\n[dependencies.native]\r\nlibs = []')
    invoke(app, "install", "--path", "../units")
    assert manifest.read_bytes().count(b"[dependencies]") == 1
    assert manifest.read_bytes().endswith(b'[dependencies.native]\r\nlibs = []')
    source.write_text('import { factor } from "units";\nimport { area } from "geometry";\n'
                      'println(area(6) + factor());\n')
    assert invoke(app, "run") == "50"

    # Both modules bind the same namespace, with an import-free module
    # between them in load order. Each must resolve its own dependency.
    helper = library / "src/helper.lm"
    original_source = source.read_text()
    original_helper = helper.read_text()
    helper.write_text('import * as units from "units";\n'
                      'export function height(): i64 { return units.factor(); }\n')
    source.write_text('import * as units from "units";\nimport { area } from "geometry";\n'
                      'println(area(6) + units.factor());\n')
    assert invoke(app, "run", "--release") == "50"
    source.write_text(original_source)
    helper.write_text(original_helper)

    invoke(app, "install", "--path", "../support files", error="already in use")
    shadow.write_text("export function area(n: i64): i64 { return n; }\n")
    invoke(app, "check", error="ambiguous import")
    source.write_text('import { area } from "./geometry";\nprintln(area(6));\n')
    assert invoke(app, "run") == "6"
    shadow.unlink()

    source.write_text('import { area } from "shape";\nprintln(area(6));\n')
    manifest.write_bytes(original + b'  [dependencies] # local\r\n shape={path="../geometry"} # alias\r\n')
    assert invoke(app, "run") == "48"
    for line, error in [
        ('shape={path="../geometry"}', "duplicate"),
        ('math={path="../geometry"}', "reserved"),
        ('oops="1.2.3"', "invalid manifest"),
        ('oops={git="example"}', "invalid manifest"),
        ('oops={path=""}', "invalid manifest"),
        ('oops={path="x"} trailing', "invalid manifest"),
        ('oops={path="x"', "invalid manifest"),
        ('[dependencies]', "duplicate"),
    ]:
        good = manifest.read_bytes()
        manifest.write_bytes(good + line.encode())
        invoke(app, "check", error=error)
        manifest.write_bytes(good)
    good_child = child.read_bytes()
    child.write_text('[package]\nluma_version = "99.0.0"\n')
    invoke(app, "check", error="newer compiler")
    child.write_bytes(good_child)
    area.unlink()
    invoke(app, "check", error="area.lm")
    manifest.write_bytes(original)
    invoke(app, "install", "--path", "../geometry", error="cannot read library entry")
    assert manifest.read_bytes() == original
    full = original + b"#" * (4094 - len(original))
    manifest.write_bytes(full)
    invoke(app, "install", "--path", "../units", error="4094")
    assert manifest.read_bytes() == full
    manifest.write_bytes(original + b"[dependencies]")
    invoke(app, "install", "--path", "../units")
    invoke(app, "install", "--path", "../units")
    assert manifest.read_bytes().count(b"units =") == 1

    # Dependency resolution is local to the importing package. The app
    # and its library can use the same bare name for different modules.
    for name, probe in (("json", 'api.validate("[]")'), ("regex", 'api.test("x", "x")')):
        consumer = root / f"use_{name}"
        adapter = root / f"read_{name}"
        package = root / name
        invoke(root, "new", consumer.name)
        for folder in (adapter, package):
            invoke(root, "new", folder.name, "--template", "lib")
        entry = package / "src/main.lm"
        entry.write_text("export function answer(): i64 { return 42; }\n")
        invoke(adapter, "install", "--path", f"../{name}")
        (adapter / "src/main.lm").write_text(
            f'import {{ answer }} from "{name}";\n'
            'export function readAnswer(): i64 { return answer(); }\n')
        invoke(consumer, "install", "--path", f"../{adapter.name}")
        main = consumer / "src/main.lm"
        main.write_text(f'import * as api from "{name}";\n'
                        f'import {{ readAnswer }} from "{adapter.name}";\n'
                        f'println({probe});\nprintln(readAnswer());\n')
        assert invoke(consumer, "run") == "true\n42"

        invoke(consumer, "install", "--path", f"../{name}")
        for prefix in ("std", "luma"):
            main.write_text(f'import * as api from "{prefix}/{name}";\n'
                            f'import {{ answer }} from "{name}";\n'
                            f'println({probe});\nprintln(answer());\n')
            assert invoke(consumer, "run") == "true\n42"
            assert invoke(root, str(main)) == "true\n42"

        # A broken declaration must fail even when the built-in could
        # satisfy the same call.
        main.write_text(f'import * as api from "{name}";\nprintln({probe});\n')
        entry.unlink()
        invoke(consumer, "check", error="E0305")

    # Regression #550: a relative entry path traversing outside cwd (../loose/tool.lm
    # or ../../loose/tool.lm) must not inherit the current folder's luma.toml.
    geo550 = root / "geo550"
    proj550 = root / "proj550"
    loose = root / "loose"
    broken550 = root / "broken550"
    loose.mkdir()
    broken550.mkdir()
    invoke(root, "new", geo550.name, "--template", "lib")
    invoke(root, "new", proj550.name)
    invoke(proj550, "install", "--path", "../geo550")
    (proj550 / "src/main.lm").write_text('import { lumaAdd } from "geo550";\nprintln(lumaAdd(20, 22));\n')
    (loose / "tool.lm").write_text('import { lumaAdd } from "geo550";\nprintln(lumaAdd(1, 2));\n')
    (loose / "peer.lm").write_text('export function value(): i64 { return 2; }\n')
    (loose / "plain.lm").write_text('import { value } from "peer";\nprintln(value());\n')
    (broken550 / "luma.toml").write_text("[package\nbroken\n")
    invoke(proj550, "check", "../loose/tool.lm", error="E0305")
    invoke(proj550, "check", str(loose / "tool.lm"), error="E0305")
    invoke(proj550 / "src", "check", "../../loose/tool.lm", error="E0305")
    assert invoke(broken550, "run", "../loose/plain.lm") == "2"
    assert invoke(proj550 / "src", "run", "../src/main.lm") == "42"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="luma_packages_") as directory:
        test_packages(str(Path(sys.argv[1]).resolve()), Path(directory))
