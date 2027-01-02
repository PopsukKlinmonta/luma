"""Build with the full Linux compiler and run the generated programs on Windows ARM64."""

from pathlib import Path
import subprocess
import sys
import tempfile

from file_results import DELAY_SOURCE, build, run_delay

TARGET = "windows-arm64"
WRITE_SOURCE = """import * as fs from "fs";
function main() {
    try {
        println(fs.writeFile("sample", "hello world")?);
        println(fs.writeFile("empty", "")?);
    } catch (e) { println(-e); }
    switch (fs.writeFile("missing/sample", "x")) {
        case ok(n): { println(n); }
        case err(e): { println(e > 0); }
    }
}
"""


def prepare(compiler, directory):
    for name, source in (("delay", DELAY_SOURCE), ("write", WRITE_SOURCE)):
        work = directory / name
        work.mkdir(parents=True, exist_ok=True)
        build(compiler, work, TARGET, directory.name == "release", source)


def run(directory):
    run_delay(directory / "delay" / "test.exe", TARGET)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        (work / "empty").write_bytes(b"truncate this")
        output = subprocess.check_output([directory / "write" / "test.exe"], cwd=work, timeout=10)
        if output.splitlines() != [b"11", b"0", b"true"]:
            raise AssertionError((directory, output))
        if (work / "sample").read_bytes() != b"hello world" or (work / "empty").read_bytes():
            raise AssertionError((directory, "unexpected file contents"))


if __name__ == "__main__":
    for profile in ("debug", "release"):
        if len(sys.argv) == 4 and sys.argv[1] == "build":
            prepare(Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve() / profile)
        elif len(sys.argv) == 3 and sys.argv[1] == "run":
            run(Path(sys.argv[2]).resolve() / profile)
        else:
            sys.exit("expected build COMPILER DIRECTORY or run DIRECTORY")
