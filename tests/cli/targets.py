"""Exercise the Linux x86_64 driver's target and output-mode decisions."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile


def main():
    args = sys.argv[1:]
    require_tools = "--require-tools" in args
    positional = [a for a in args if a != "--require-tools"]
    compiler = Path(positional[0]).resolve()
    has_tar = bool(shutil.which("tar"))
    if not has_tar:
        if require_tools:
            raise AssertionError("targets.py: tar not found (--require-tools)")
        print("SKIP targets packaging: tar not found")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "app.lm"
        output = root / "out"
        source.write_text("function main() { println(42); }\n")
        (root / "tests.lm").write_text("@test\nfunction test_ok() { assert(true); }\n")

        def run(*args, status=0, error=""):
            result = subprocess.run([compiler, *args], cwd=root, capture_output=True,
                                    text=True, timeout=15)
            if result.returncode != status or error not in result.stderr:
                raise AssertionError(f"{args}: exit {result.returncode}, "
                                     f"stdout={result.stdout!r} stderr={result.stderr!r}")
            return result.stdout

        assert run("targets", "--help") == run("help", "targets")
        for args in ((), ("other",), ("list", "extra")):
            run("targets", *args, status=2, error="targets list")
        rows = run("targets", "list").splitlines()[1:]
        assert len({row.split()[0] for row in rows}) == 22
        assert {"x86_64", "windows-arm64", "freebsd-x86_64", "freebsd-arm64",
                "linux-kernel", "linux-kernel-c", "esp32s3-c", "uefi-arm64"} <= {
            row.split()[0] for row in rows}
        run("new", "portable")
        root = root / "portable"
        (root / "src/main.lm").write_text(source.read_text())
        for flags in (["--obj"], ["--lib"], ["--target", "x86_64"],
                      ["-o", "out"], ["src/main.lm"], ["-lm"]):
            run("build", "--all-targets", *flags, status=1, error="--all-targets")
        for mode, flags in (("debug", []), ("release", ["--release"])):
            folder = root / "build" / mode
            run("build", *flags, "--all-targets", "--single-core")
            assert len(list(folder.iterdir())) == 6, list(folder.iterdir())
            for name, target, ext in (
                ("linux-x86_64", "x86_64", ""), ("linux-arm64", "linux-arm64", ""),
                ("macos-x86_64", "macos-x86_64", ""), ("macos-arm64", "macos-arm64", ""),
                ("windows-x86_64", "windows-x86_64", ".exe"),
                ("windows-arm64", "windows-arm64", ".exe"),
            ):
                binary = folder / f"portable-{name}{ext}"
                run("build", "--target", target, *flags, "--single-core", "-o", output)
                assert binary.read_bytes() == output.read_bytes(), name
            assert subprocess.check_output([folder / "portable-linux-x86_64"]) == b"42\n"
        manifest = root / "luma.toml"
        initial = manifest.read_text()
        folder = root / "build" / "release"
        shutil.rmtree(folder)
        # Mix the original desktop targets and opt-in backends. Each file must
        # match the same source built with the ordinary single-target command.
        selected = {
            "x86_64": "linux-x86_64", "linux-x86": "linux-x86",
            "linux-arm32": "linux-arm32", "riscv32": "linux-riscv32",
            "riscv64": "linux-riscv64", "freebsd-x86_64": "freebsd-x86_64",
            "freebsd-arm64": "freebsd-arm64", "windows-x86": "windows-x86.exe",
            "windows-arm32": "windows-arm32.exe",
        }
        names = ", ".join(f'"{name}"' for name in selected)
        manifest.write_text(initial + f"targets = [{names}]\n")
        run("build", "--all-targets", "--release")
        assert {p.name for p in folder.iterdir()} == {f"portable-{s}" for s in selected.values()}
        if has_tar:
            run("package", "--all-targets")
            assert len(list(folder.glob("*.tar"))) == len(selected)
        for target, suffix in selected.items():
            binary = folder / f"portable-{suffix}"
            run("build", "--target", target, "--release", "-o", output)
            assert binary.read_bytes() == output.read_bytes(), target
            if has_tar:
                with tarfile.open(folder / f"{binary.name}.tar") as tar:
                    assert tar.getnames() == [binary.name]
                    assert tar.extractfile(binary.name).read() == binary.read_bytes()
        shutil.rmtree(folder)
        manifest.write_text(initial + '  targets = ["linux-arm64", "windows-x86_64", ] # CI\r\n')
        run("build", "--all-targets", "--release")
        assert {p.name for p in folder.iterdir()} == {
            "portable-linux-arm64", "portable-windows-x86_64.exe"}
        run("build", "--release")
        assert subprocess.check_output([folder / "portable"]) == b"42\n"
        assert run("package", "--help") == run("help", "package")
        for flags in (["-o", "out"], ["--lib"], ["--obj"], ["src/main.lm"]):
            run("package", *flags, status=1, error="luma package")
        if has_tar:
            # A fresh archive must contain only the requested executable.
            (folder / "local.env").write_text("ignored")
            run("package", "--all-targets")
            archives = sorted(folder.glob("*.tar"))
            assert len(archives) == 2, archives
            for archive in archives:
                with tarfile.open(archive) as tar:
                    assert tar.getnames() == [archive.stem]
                    item = tar.getmembers()[0]
                    assert item.isfile() and item.mode & 0o111 and item.mtime == 0
                    assert tar.extractfile(item).read() == archive.with_suffix("").read_bytes()
            run("package")
            archive = folder / "portable.tar"
            original_archive = archive.read_bytes()
            run("package")
            assert archive.read_bytes() == original_archive
            (folder / "portable").chmod(0o644)
            subprocess.run([compiler, "package"], cwd=root, check=True, timeout=15,
                           env=dict(os.environ, TAR_OPTIONS="--exclude=portable"))
            assert archive.read_bytes() == original_archive
            with tarfile.open(archive) as tar:
                assert tar.getmember("portable").mode == 0o755
            no_tar = subprocess.run([compiler, "package"], cwd=root, env=dict(os.environ, PATH=str(root)),
                                    capture_output=True, text=True, timeout=15)
            assert no_tar.returncode == 1 and "GNU tar" in no_tar.stderr, no_tar
            assert archive.read_bytes() == original_archive
            assert not list(folder.glob(".package-*"))
        for section in ("  [build]", "[ build ]"):
            shutil.rmtree(folder)
            manifest.write_text('[package]\nname="portable"\n' + section +
                                '\ntargets=["linux-arm64"]\n   [tool.other]\ntargets=["something-else"]\n')
            run("build", "--all-targets", "--release")
            assert [p.name for p in folder.iterdir()] == ["portable-linux-arm64"]
        for invalid in ("targets", "targets#comment"):
            manifest.write_text(initial + invalid + "\n")
            run("build", "--all-targets", status=1, error="[build] targets")
        manifest.write_text("""[ package ]
name="compact"
 [ build ] # CI
 target="windows-arm64"
 "targets"=['linux-arm64']
  [tool.other]
 targets=["other"]
""")
        run("build", "--all-targets", "--release")
        assert (folder / "compact-linux-arm64").is_file()
        run("build", "--release")
        assert (folder / "compact.exe").read_bytes()[:2] == b"MZ"
        manifest.write_text(initial.replace('name = "portable"', 'name = "../bad"'))
        run("package", status=1, error="portable name")
        assert not (root / "build/bad").exists()
        shutil.rmtree(folder)
        for invalid in ('[]', '["x86_64", "x86_64"]', '["bogus"]', '["linux-kernel"]',
                        '["linux-arm64" "windows-x86_64"]', '["x86_64"', '["x86_64"] 5',
                        '["x86_64"]\ntargets=["linux-arm64"]'):
            manifest.write_text(initial + 'targets = ' + invalid)
            run("build", "--release", "--all-targets", status=1, error="[build] targets")
            assert not folder.exists() or not list(folder.iterdir())
        manifest.write_text(initial)
        (root / "src/main.lm").write_text("function main() { missingName(); }")
        run("build", "--all-targets", status=1, error="missingName")
        root = root.parent

        # Check the resolved target before starting a test process.
        assert "1 passed" in run("test", "tests.lm")
        for target in ("windows-x86_64", "uefi", "obj"):
            assert not run("test", "tests.lm", "--target", target, status=1, error="cannot run")

        output.write_bytes(b"keep this output")
        for flags in (["--lib", "--obj"], ["-c", "--lib"], ["--lib", "--target", "obj"],
                      ["--lib", "--obj", "--target", "x86_64"]):
            run("build", source, *flags, "-o", output, status=2, error="--lib")
        for flags in (["--obj", "--target", "windows-x86_64"],
                      ["--target", "windows-x86_64", "--obj"]):
            run("build", source, *flags, "-o", output, status=2, error="--obj")
        original = source.read_bytes()
        for flags in (["-Wl,-o,app.lm"], ["-Wl,-z,now,-oapp.lm"],
                      ["-Wl,--output=app.lm"], ["--link", "-oapp.lm"]):
            run("build", source, "-o", output, *flags, status=2, error="linker")
            assert source.read_bytes() == original
        run("run", "--lib", source, status=2, error="--lib")
        run("test", "--lib", "tests.lm", status=2, error="--lib")
        for flags in (["--target", "windows-x86_64", "--lib"], ["--target", "linux-arm64", "-lm"]):
            run("build", source, *flags, "-o", output, status=1, error="native linking")
        run("build", source, *(["-lm"] * 4097), "--lib", "-o", output,
            status=2, error="too many native")
        assert output.read_bytes() == b"keep this output"

        for flags in (["--obj", "--target", "x86_64"], ["--target", "x86_64", "--obj"]):
            run("build", source, *flags, "-o", output)
            assert output.read_bytes()[16:18] == b"\x01\x00"  # ELF ET_REL

        for flags in (["--libc", "other"], ["--libc", "musl", "--libc", "glibc"],
                      ["--libc", "musl", "--obj"], ["--static", "--lib"],
                      ["--static", "--obj"], ["--sysroot="]):
            run("build", source, *flags, status=2)
        run("build", source, "--static", "-o", output)
        assert b"INTERP" not in subprocess.check_output(["readelf", "-l", output])
        assert subprocess.check_output([output]) == b"42\n"
        missing = subprocess.run([compiler, "build", source, "--libc", "musl", "-o", output],
                                 cwd=root, env=dict(os.environ, PATH=str(root)),
                                 capture_output=True, text=True, timeout=15)
        assert missing.returncode == 1 and "musl-gcc" in missing.stderr
        if not shutil.which("cc"):
            if require_tools:
                raise AssertionError("targets.py: cc not found (--require-tools)")
            print("SKIP targets native linking and library output: cc not found")
            return
        math = Path(__file__).resolve().parents[2] / "examples/scripts/ffi_math.lm"
        expected = "hypot(3, 4) = 5\nsqrt(144)   = 12\nsin^2+cos^2 = 1\n"
        for directive, flags in (("", ["--target", "x86_64"]), ('@target("x86_64")\n', [])):
            source.write_text(directive + math.read_text())
            run("build", source, *flags, "-lm", "-o", output)
            assert subprocess.check_output([output], cwd=root, text=True, timeout=15) == expected
            assert run("run", source, *flags, "-lm") == expected
            assert run(source, *flags, "-lm") == expected

        run("new", "libdemo", "--template", "lib")
        root = root / "libdemo"
        run("build")
        run("build", "--lib", "--target", "x86_64")
        assert (root / "build/debug/libdemo.so").read_bytes()[:4] == b"\x7fELF"
        assert subprocess.check_output([root / "build/debug/libdemo"], text=True, timeout=15) == "42\n"

        manifest = root / "luma.toml"
        template = manifest.read_text() + '\n[dependencies.native]\nlibs = '
        manifest.write_text(template + '["m"]\n')
        (root / "src/main.lm").write_text(math.read_text())
        assert run("run", "--target", "x86_64") == expected
        run("build", "--obj")
        assert (root / "build/debug/libdemo.o").read_bytes()[16:18] == b"\x01\x00"
        manifest.write_text(template + "[" + ", ".join(['"m"'] * 65) + "]\n")
        run("build")
        run("build", *(["-lm"] * (4096 - 65 + 1)), status=2, error="too many native")
        manifest.write_text(template + "[" + ", ".join(['"m"'] * 4097) + "]\n")
        run("build", status=1, error="too many native")


if __name__ == "__main__":
    main()
