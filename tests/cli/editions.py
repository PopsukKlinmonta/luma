"""Exercise both sides of the 0.11 edition change without editing the checkout."""
from pathlib import Path
import os
import platform
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def run(cwd, *args):
    return subprocess.check_output(args, cwd=cwd, text=True, timeout=30)


def check_manifest(project, version, edition):
    lines = (project / "luma.toml").read_text().splitlines()
    assert f'edition = "{edition}"' in lines, lines
    assert f'luma_version = "{version}"' in lines, lines


def check_release(root, version, edition, with_selfhost=True):
    (root / "VERSION").write_text(version + "\n")
    # Keep the date fixed even when the compiler version changes.
    env = dict(os.environ, SOURCE_DATE_EPOCH="1767225600")
    for key in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL", "LUMA_VERSION", "LUMA_EDITION"):
        env.pop(key, None)
    subprocess.run(["make", "-s", "-j2"], cwd=root, env=env, check=True, timeout=90)
    full = root / "build/luma"
    verbose = run(root, full, "-vV").splitlines()
    assert f"edition: {edition}" in verbose and f"release: {version}" in verbose, verbose

    work = root / version
    work.mkdir()
    for template in ("app", "lib", "http", "mbr", "kernel", "uefi", "embedded"):
        run(work, full, "new", template, "--template", template)
        check_manifest(work / template, version, edition)

    compilers = [full]
    if with_selfhost:
        bootstrap = root / "build/bootstrap"
        run(root, full, "build", "--release", "--single-core", "compiler_selfhost/src/main.lm",
            "-o", bootstrap)
        assert run(root, bootstrap, "--version").startswith(f"luma {version} (")
        assert run(root, bootstrap, "--help").startswith(f"luma {version} (")
        run(work, bootstrap, "new", "demo")
        check_manifest(work / "demo", version, edition)
        init = work / "init"
        init.mkdir()
        run(init, bootstrap, "init")
        check_manifest(init, version, edition)
        compilers.append(bootstrap)
    else:
        run(work, full, "new", "demo")
        check_manifest(work / "demo", version, edition)
        init = work / "init"
        init.mkdir()
        run(init, full, "init")
        check_manifest(init, version, edition)

    # Reuse the original 2026 project after upgrading the compilers.
    old = root / "0.10.12/demo"
    manifest = old / "luma.toml"
    before = manifest.read_bytes()
    expected_hello = "Hello from demo!\n" if with_selfhost else "Hello from Luma!\n42\n"
    for compiler in compilers:
        run(old, compiler, "check")
        run(old, compiler, "build", "-o", "hello")
        assert run(old, "./hello") == expected_hello
        assert manifest.read_bytes() == before
    print(f"PASS Luma {version}, edition {edition}")


if __name__ == "__main__":
    with_selfhost = sys.platform == "linux" and platform.machine().lower() in ("x86_64", "amd64")
    if not with_selfhost:
        print(f"SKIP selfhost edition checks on {sys.platform}/{platform.machine()}: "
              "persistent file streams require linux-x86_64")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        shutil.copy(ROOT / "Makefile", root)
        (root / "tools").mkdir()
        for helper in ("host_info.sh", "x64_to_arm64.py", "darwin-asm.awk"):
            src_helper = ROOT / "tools" / helper
            if src_helper.exists():
                shutil.copy(src_helper, root / "tools")
        shutil.copytree(ROOT / "compiler", root / "compiler")
        shutil.copytree(ROOT / "compiler_selfhost/src", root / "compiler_selfhost/src",
                        ignore=shutil.ignore_patterns("build_info.lm"))
        check_release(root, "0.10.12", "2026", with_selfhost=with_selfhost)
        check_release(root, "0.11.0", "2027", with_selfhost=with_selfhost)
        check_release(root, "0.12.0", "2027", with_selfhost=with_selfhost)
        check_release(root, "0.13.0", "2027", with_selfhost=with_selfhost)
