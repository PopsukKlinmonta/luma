"""Check that luma build and luma new preserve existing files."""

import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def check_new(compiler, root, failures, selfhost=False):
    def invoke(cwd, *args):
        return subprocess.run([compiler, *args], cwd=cwd, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, errors="replace", timeout=15)

    def snapshot():
        return {p.relative_to(root): p.read_bytes() if p.is_file() else None
                for p in root.rglob("*")}

    def reject(*args):
        before = snapshot()
        result = invoke(root, "new", *args)
        changed = before != snapshot()
        if (changed or result.returncode == 0 or not result.stdout.strip()
                or "created luma project" in result.stdout.lower()):
            failures.append(f"new {' '.join(args)}: exit {result.returncode}, "
                            f"tree changed: {changed}\n{result.stdout}")

    demo = root / "demo"
    invoke(root, "new", "demo").check_returncode()
    for path in demo.rglob("*"):
        if path.is_file():
            marker = b"//" if path.suffix == ".lm" else b"#"
            path.write_bytes(path.read_bytes() + b"\n" + marker + b" user edits\n")
    assert (demo / "luma.toml").is_file() and (demo / "src/main.lm").is_file()
    reject("demo")
    (root / "file").write_bytes(b"keep me")
    reject("file")
    (root / "existing").mkdir()
    reject("existing")
    reject("missing/child")
    reject("flag", "--bogus")
    reject("unknown", "--template", "bogus")
    reject("incomplete", "--template")
    reject("first", "second")
    reject("too-long-" + "x" * 232)

    if selfhost:
        for name in ["luma.toml", "src/main.lm", "src"]:
            folder = root / ("init-" + name.replace("/", "-"))
            target = folder / name
            target.parent.mkdir(parents=True)
            target.write_bytes(b"preserve these bytes\x00")
            before = snapshot()
            result = invoke(folder, "init")
            if result.returncode != 1 or before != snapshot():
                failures.append(f"init over {name}: exit {result.returncode}\n{result.stdout}")
        fresh = root / "fresh"
        fresh.mkdir()
        invoke(fresh, "init").check_returncode()
        run_path = fresh / (".luma_tmp_run.exe" if os.name == "nt" else ".luma_tmp_run")
        run_path.write_bytes(b"existing run file")
        result = invoke(fresh, "run", "src/main.lm")
        assert result.returncode == 1 and run_path.read_bytes() == b"existing run file", result
        assert (fresh / "src/main.lm").is_file() and (fresh / "luma.toml").is_file()
        return

    (root / "nested").mkdir()
    lib = root / "nested" / "demo_lib"
    result = invoke(root, "new", "nested/demo_lib", "--template", "lib")
    manifest = lib / "luma.toml"
    source = lib / "src/main.lm"
    if (result.returncode or not manifest.is_file() or not source.is_file()
            or 'name = "demo_lib"' not in manifest.read_text().splitlines()
            or 'export "C" function lumaAdd(' not in source.read_text()):
        failures.append(f"Invalid nested library project: {result.stdout}")
    if lib.is_dir():
        result = invoke(lib, "build")
        if result.returncode:
            failures.append(f"Nested library build failed: {result.stdout}")


def check_module_sizes(compiler, root, failures):
    # Verify >8 MiB single-file and multi-module sources compile and format cleanly
    # under the unlocked 256 MiB source arena.
    chunk = 8 * 1024 * 1024
    header = b'import { answer } from "./helper.lm";\nprintln(answer());\n//'
    module = b'export function answer(): i64 { return 42; }\n'
    main = root / "main.lm"
    helper = root / "helper.lm"
    # Ensure main.lm itself exceeds 8 MiB (8,388,608 bytes) before fmt runs.
    main.write_bytes(header + b"x" * (chunk - len(header) + 1024))
    helper.write_bytes(module)
    if main.stat().st_size <= chunk:
        failures.append(f"size check setup bug: main.lm is {main.stat().st_size} bytes (<= {chunk})")
        return
    for command in ("check", "fmt", "check"):
        result = subprocess.run([compiler, command, main.name], cwd=root,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, errors="replace", timeout=15)
        if result.returncode != 0:
            failures.append(f"{command} {main.name} (>8 MiB): exit {result.returncode}\n{result.stdout}")
            return
    if not main.read_bytes().endswith(b"\n"):
        failures.append("fmt >8 MiB main.lm: output did not end with newline")
    if helper.read_bytes() != module:
        failures.append("fmt >8 MiB main.lm: unexpectedly modified helper.lm")
    helper.write_bytes(module + b"//" + b"x" * (chunk - len(module) + 1024))
    result = subprocess.run([compiler, "check", main.name], cwd=root,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, errors="replace", timeout=15)
    if result.returncode != 0:
        failures.append(f"check {main.name} (>16 MiB multi-module): exit {result.returncode}\n{result.stdout}")


def check_windows_locked_replace(compiler, root, failures):
    # Native Windows regression for sys_rename error return width:
    # Hold a writable destination open with read/write sharing but without
    # FILE_SHARE_DELETE so sys_replace_mode succeeds and MoveFileExW fails.
    import ctypes
    from ctypes import wintypes

    GENERIC_READ = 0x80000000
    GENERIC_WRITE = 0x40000000
    FILE_SHARE_READ = 0x00000001
    FILE_SHARE_WRITE = 0x00000002
    OPEN_EXISTING = 3
    FILE_ATTRIBUTE_NORMAL = 0x00000080
    INVALID_HANDLE_VALUE = wintypes.HANDLE(-1).value

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    create_file = kernel32.CreateFileW
    create_file.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.LPVOID,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    create_file.restype = wintypes.HANDLE
    close_handle = kernel32.CloseHandle
    close_handle.argtypes = [wintypes.HANDLE]
    close_handle.restype = wintypes.BOOL

    main = root / "main.lm"
    out = root / "locked.exe"
    old_binary = b"\x00\xffold binary"
    main.write_bytes(b'function main() { println("replaced ok"); }\n')
    out.write_bytes(old_binary)

    handle = create_file(
        str(out),
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        None,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        None,
    )
    if not handle or handle == INVALID_HANDLE_VALUE:
        err = ctypes.get_last_error()
        failures.append(f"locked replace setup: CreateFileW failed with Win32 error {err}")
        return

    try:
        result = subprocess.run(
            [compiler, "build", main.name, "-o", out.name],
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=15,
        )
        log = result.stdout.decode(errors="replace")
        leftover = sorted(p.name for p in root.iterdir() if p.name not in (main.name, out.name))
        preserved = out.is_file() and out.read_bytes() == old_binary
        if (result.returncode != 1
                or "failed to write output binary file" not in log.lower()
                or not preserved
                or leftover):
            failures.append(
                f"locked Windows replace: exit {result.returncode}, "
                f"preserved={preserved}, leftover={leftover}\n{log}"
            )
    finally:
        if not close_handle(handle):
            err = ctypes.get_last_error()
            failures.append(f"locked replace teardown: CloseHandle failed with Win32 error {err}")

    after = subprocess.run(
        [compiler, "build", main.name, "-o", out.name],
        cwd=root,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        timeout=15,
    )
    after_log = after.stdout.decode(errors="replace")
    after_leftover = sorted(p.name for p in root.iterdir() if p.name not in (main.name, out.name))
    if (after.returncode != 0
            or not out.is_file()
            or out.read_bytes() in (b"", old_binary)
            or after_leftover):
        failures.append(
            f"unlocked Windows replace: exit {after.returncode}, "
            f"leftover={after_leftover}\n{after_log}"
        )
        return

    run_out = subprocess.run(
        [str(out)],
        cwd=root,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=15,
    )
    if run_out.returncode != 0 or run_out.stdout != "replaced ok\n":
        failures.append(
            f"unlocked Windows replace executable: exit {run_out.returncode}, "
            f"stdout={run_out.stdout!r}"
        )


def run(luma):
    compiler = str(Path(luma).resolve())
    default = "a.exe" if os.name == "nt" else "a.out"
    failures = []

    def check(output, *flags, project=False, imported=False, link=None, implicit=False, replace=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main = root / ("src/main.lm" if project else "main.lm")
            inputs = {main: b'function main() { println(42); }\n'}
            if project:
                main.parent.mkdir()
                inputs[root / "luma.toml"] = b'[package]\nname = "demo"\n'
            if imported:
                inputs[main] = b'import { answer } from "./helper";\nprintln(answer());\n'
                inputs[root / output] = b'export function answer(): i64 { return 42; }\n'
            for path, data in inputs.items():
                path.write_bytes(data)

            out = root / output
            if link:
                try:
                    link(main, out)
                except (NotImplementedError, OSError) as error:
                    print(f"SKIP {output}: {error}")
                    return
                inputs[out] = inputs[main]
            old_binary = b"\x00\xffold binary"
            if replace:
                out.write_bytes(old_binary)

            args = ["build", *flags]
            if not project:
                args.append(main.name)
            if not implicit:
                args.extend(["-o", output])
            result = subprocess.run([compiler, *args], cwd=root, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=15)
            log = result.stdout.decode(errors="replace").replace("\\", "/")
            changed = [str(p.relative_to(root)) for p, data in inputs.items()
                       if not p.is_file() or p.read_bytes() != data]
            if replace:
                ok = (result.returncode == 0 and out.is_file()
                      and out.read_bytes() not in (b"", old_binary))
            else:
                ok = result.returncode == 1 and "overwrite" in log.lower() and output in log
            if changed or not ok:
                failures.append(f"{' '.join(args)}: exit {result.returncode}, changed {changed}\n{log}")

    check("main.lm")
    check("./main.lm")
    check("helper.lm", imported=True)
    check("hardlink", link=os.link)
    check("symlink", link=os.symlink)
    check("luma.toml", project=True)
    check("src/main.lm", project=True)
    check("main.lm", "--obj")
    check(default, link=os.link, implicit=True)
    check("a.exe", "--target", "windows-x86_64", link=os.link, implicit=True)
    if sys.platform == "linux" and platform.machine() in ("x86_64", "amd64") and shutil.which("cc"):
        check("main.lm", "-lm")
    check(default, replace=True)
    with tempfile.TemporaryDirectory() as tmp:
        check_new(compiler, Path(tmp), failures)
    with tempfile.TemporaryDirectory() as tmp:
        check_module_sizes(compiler, Path(tmp), failures)
    if sys.platform == "win32":
        with tempfile.TemporaryDirectory() as tmp:
            check_windows_locked_replace(compiler, Path(tmp), failures)
    if failures:
        raise AssertionError("\n".join(failures))


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--selfhost":
        failures = []
        with tempfile.TemporaryDirectory() as tmp:
            check_new(Path(sys.argv[2]).resolve(), Path(tmp), failures, selfhost=True)
        if failures:
            raise AssertionError("\n".join(failures))
        sys.exit(0)
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} LUMA")
    run(sys.argv[1])
