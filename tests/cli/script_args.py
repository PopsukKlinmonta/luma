"""Check the compiler/program argument boundary on each native host."""
from pathlib import Path
import subprocess
import sys
import tempfile


PROGRAM = '''import * as os from "os";

function main() {
    const n = os.argc();
    println(n);
    for (const i of 0..n) {
        const arg = os.arg(i) ?? "<missing>";
        if (arg != os.argStr(i)) { os.exit(3); }
        println(arg);
    }
    if ((os.arg(n) ?? "<end>") != "<end>" || os.argStr(n) != "") { os.exit(4); }
}
'''


def main():
    luma = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="luma args ") as temp:
        root = Path(temp)
        source = "two words.lm"
        (root / source).write_text(PROGRAM, encoding="utf-8")

        def check(command, args, *, cwd=root, name=source):
            out = subprocess.check_output([luma, *command, *args], cwd=cwd, timeout=15)
            lines = out.decode("utf-8").splitlines()
            if name is None:
                assert lines[1].replace("\\", "/").endswith("src/main.lm"), lines
                name = lines[1]
            assert lines == [str(len(args) + 1), name, *args], lines

        values = ["8080", "two words", "", "a\tb", "ไทย😀", 'a"b', 'c\\"d',
                  "path with spaces\\", "one\\\\two", "--release", "--", "-o", "end", ""]
        check([source], [])
        check([source], values)
        check([source, "--single-core"], ["--json", "file name", "-j", "2"])
        check(["run", "--release", source, "--"], ["--target", "a.lm", *values])
        check([source, "--"], ["-ltest", "-o", "", "--help"])
        check([source], [str(n) for n in range(200)])
        if sys.platform.startswith("linux"):
            check(["run", source, "-lm", "--"], values)

        for cmd in ("build", "check"):
            proc = subprocess.run([luma, cmd, source, "8080"], cwd=root, timeout=15,
                                  capture_output=True)
            assert proc.returncode in (1, 2), (cmd, proc.returncode, proc.stdout, proc.stderr)
            assert b"8080" in proc.stdout + proc.stderr, (cmd, proc.returncode, proc.stdout, proc.stderr)

        subprocess.run([luma, "new", "demo"], cwd=root, timeout=15, check=True,
                       stdout=subprocess.DEVNULL)
        project = root / "demo"
        (project / "src/main.lm").write_text(PROGRAM, encoding="utf-8")
        check(["run", "--"], values, cwd=project, name=None)
        (root / source).write_text('import * as os from "os"; os.exit(19);\n')
        assert subprocess.run([luma, source, "a"], cwd=root, timeout=15).returncode == 19


if __name__ == "__main__":
    main()
