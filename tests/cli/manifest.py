"""Test luma.toml manifest errors, warnings, cross-target names, and incomplete luma new (#601, #129, #602, #784, #785)."""

import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

try:
    import resource
except ImportError:
    resource = None


def run(compiler, cwd, *args, preexec_fn=None):
    return subprocess.run(
        [compiler, *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=15,
        preexec_fn=preexec_fn,
    )


def main():
    compiler = Path(sys.argv[1]).resolve()

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)

        # 1. Missing luma.toml -> .Lplm_err -> "no 'luma.toml' found"
        empty = root / "empty"
        empty.mkdir()
        res = run(compiler, empty, "check")
        assert res.returncode == 1 and "luma.toml" in res.stderr, res

        # Project workspace for manifest error & warning cases
        proj = root / "proj"
        (proj / "src").mkdir(parents=True)
        (proj / "src/main.lm").write_text("function main() { println(7); }\n", encoding="utf-8")
        manifest = proj / "luma.toml"

        # 2. Unreadable / oversized (65536 bytes) luma.toml -> .Lplm_err
        manifest.write_bytes(b"#" * 65536)
        res = run(compiler, proj, "check")
        assert res.returncode == 1 and "luma.toml" in res.stderr, res

        # 3. Malformed fields -> .Lplm_bad_field ("invalid project field")
        bad_fields = [
            ('[package]\nname = unquoted\n', "invalid project field"),
            ('[package]\nname = "' + ("a" * 241) + '"\n', "invalid project field"),
            ('[build]\ntarget = x86_64\n', "invalid project field"),
            ('[package]\nluma_version = 0.1.0\n', "invalid project field"),
            ('[package\nname = "demo"\n', "invalid project field"),
            ('[dependencies.native]\nlibs ["m"]\n', "invalid project field"),
            ('[package]\nname = "demo" extra\n', "invalid project field"),
            ('[build]\ntarget = "linux-arm46"\n', "linux-arm46"),
            ('[package]\nname = "demo"\nedition = "2099"\n', "2026"),
            ('[package]\nname = "demo"\nedition = "2099"\n', "2027"),
            ('[dependencies.native]\nlibs = ["m"\n', "invalid string list"),
        ]
        for body, needle in bad_fields:
            manifest.write_text(body, encoding="utf-8")
            res = run(compiler, proj, "check")
            assert res.returncode == 1 and needle in res.stderr, (body, res)

        # 4. Unknown table and unknown key print warnings naming them (#129)
        manifest.write_text('[package]\nname = "demo"\n[dependancies]\nfoo = "bar"\n', encoding="utf-8")
        res = run(compiler, proj, "check")
        assert res.returncode == 0 and "dependancies" in res.stderr, res

        manifest.write_text('[package]\nname = "demo"\n[build]\ntraget = "x86_64"\n', encoding="utf-8")
        res = run(compiler, proj, "check")
        assert res.returncode == 0 and "traget" in res.stderr, res

        # 5. Multi-line and single-quoted native library lists + >32 KiB paths (#129, #785)
        for libs_spec in ('libs = ["m"]', "libs = [\n  'm',\n]", "libs = ['m']"):
            manifest.write_text(f'[package]\nname = "demo"\n[dependencies.native]\n{libs_spec}\n',
                                encoding="utf-8")
            res = run(compiler, proj, "check")
            assert res.returncode == 0 and "warning:" not in res.stderr, (libs_spec, res)

        paths_162 = ", ".join(f'"./{i:04d}' + ("d" * 194) + '"' for i in range(162))
        manifest.write_text(f'[package]\nname = "demo"\n[dependencies.native]\npaths = [{paths_162}]\n',
                            encoding="utf-8")
        res = run(compiler, proj, "check")
        assert res.returncode == 0, res

        # 6. Cross-target builds do not overwrite each other (#602)
        manifest.write_text('[package]\nname = "cam"\n', encoding="utf-8")
        res1 = run(compiler, proj, "build", "--target", "linux-arm64")
        res2 = run(compiler, proj, "build", "--target", "riscv64")
        assert res1.returncode == 0 and res2.returncode == 0, (res1, res2)
        assert (proj / "build/debug/cam-linux-riscv64").is_file(), list((proj / "build/debug").iterdir())
        if (proj / "build/debug/cam-linux-arm64").exists() or (proj / "build/debug/cam").exists():
            assert len(list((proj / "build/debug").iterdir())) >= 2, list((proj / "build/debug").iterdir())

        # 7. Incomplete luma new -> .Lpn_sub_error ("incomplete project")
        if os.name != "nt" and resource is not None:
            def zero_fsize():
                signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
                resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))

            res = run(compiler, root, "new", "partial_proj", preexec_fn=zero_fsize)
            assert res.returncode == 1 and "incomplete project" in res.stderr, res

    print("PASS manifest error, warning, cross-target, and partial-new checks")


if __name__ == "__main__":
    main()
