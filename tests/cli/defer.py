"""Lexical cleanup on normal and nonlocal exits in the full compiler."""

from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def host_targets():
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        return [("macos-arm64" if mach in ("arm64", "aarch64") else "macos-x86_64", [])]
    if sys.platform == "win32":
        return [("windows-arm64" if mach in ("arm64", "aarch64") else "windows-x86_64", [])]
    if mach in ("arm64", "aarch64"):
        return [("linux-arm64", [])]
    return [("x86_64", []), ("linux-arm64", ["qemu-aarch64"])]


EXPECTED = (
    "5\n99\n103\n12\n3\n"
    "7\n6\n2\n6\n"
    "0\n1\n2\n50\n"
    "11\n12\nnormal\n0\n11\n12\n1\n11\n12\n2\nafter loop\nend\n"
    "42\n42\n"
    "forward\ntry\nouter\n10\n"
    "forward\ntry\n17\ncatch\nouter\n-1\nlast\n"
)


def main():
    compiler = sys.argv[1]
    source = Path(__file__).with_suffix(".lm")
    with tempfile.TemporaryDirectory() as tmp:
        for target, runner in host_targets():
            if runner and not shutil.which(runner[0]):
                print(f"SKIP defer {target}: {runner[0]} not found")
                continue
            ext = ".exe" if target.startswith("windows") else ""
            exe = Path(tmp) / f"{target}{ext}"
            for flags in ([], ["--release"]):
                subprocess.run([compiler, "build", "--target", target, *flags, source, "-o", exe],
                               check=True, timeout=15, stdout=subprocess.DEVNULL)
                got = subprocess.check_output([*runner, exe], text=True, timeout=10).replace("\r\n", "\n")
                assert got == EXPECTED, (target, flags, got)
            print(f"PASS defer {target}")

        invalid = Path(tmp) / "invalid.lm"
        for body, code in [
            ("defer { return; }", "E0002"),
            ("defer { break; }", "E0002"),
            ("defer { continue; }", "E0002"),
            ('defer { i64.parse("1")?; }', "E0002"),
            ("defer { defer println(1); }", "E0002"),
            ("let x = 3; defer x;", "E0002"),
            ("for (defer println(1); false; ) {}", "E0501"),
            ("defer println(x); let x = 3;", "E0301"),
            ("let x = 1; defer println(x); let x = 2;", "E0202"),
            ("let x: i64? = 6; if (x != null) { defer println(x + 1); x = null; }", "E0401"),
            ("let x: i64? = 6; if (x != null) { { x = null; } println(x + 1); }", "E0401"),
            ("let x: i64? = 6; if (x != null) { { defer { x = null; } } println(x + 1); }", "E0401"),
            ("let x: i64? = 6; if (x != null) { if (x == 6) { defer { x = null; } } "
             "else { println(x + 1); } println(x + 1); }", "E0401"),
            ("let x: i64? = 6; if (x != null) { if (x == 5) { println(x); } "
             "else { x = null; } defer println(x + 1); }", "E0401"),
            ("let x: i64? = 6; if (x == null) { return; } while (true) { "
             "if (x == 6) { defer { x = null; } break; } } println(x + 1);", "E0401"),
            ("let x: i64? = 6; if (x == null) { return; } let run = true; while (run) { "
             "if (x == 6) { run = false; x = null; continue; } } println(x + 1);", "E0401"),
            ("let x: i64? = 6; if (x == null) { return; } for (const i of 0..2) { "
             "defer { x = null; } println(x + 1); }", "E0401"),
            ("let x: i64? = 6; if (x == null) { return; } while (x > 0) { "
             "if (x == 6) { x = null; continue; } break; }", "E0401"),
            ("let x: i64? = 6; if (x == null) { return; } try { if (x == 6) { x = null; "
             'const y = i64.parse("bad")?; return; } } catch (e) { println(e); } println(x + 1);', "E0401"),
            ("let x: i64? = 6; if (x != null) { defer println(x + 1); defer { x = null; } }", "E0401"),
            ("let x: i64? = 6; if (x != null) { defer println(x + 1); "
             "if (x == 6) { x = null; return; } }", "E0401"),
            ("const h = sync.atomicNew(1); defer sync.atomicFree(h); sync.atomicFree(h);", "E0204"),
            ("const h = sync.atomicNew(1); { defer sync.atomicFree(h); } sync.atomicLoad(h);", "E0204"),
        ]:
            invalid.write_text('import * as sync from "sync";\nfunction main() { ' + body + ' }\n')
            result = subprocess.run([compiler, "check", invalid], text=True, timeout=10,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            assert result.returncode == 1 and f"error[{code}]" in result.stdout, (body, result)

        # An unsupported backend must never emit a cleanup as a plain block.
        invalid.write_text("function main() { defer println(1); }\n")
        output = Path(tmp) / "unsupported"
        result = subprocess.run([compiler, "build", "--target", "riscv64", invalid, "-o", output],
                                text=True, timeout=10, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        assert result.returncode == 1 and "Unsupported defer" in result.stdout, result
        assert not output.exists()


if __name__ == "__main__":
    main()
