"""A bootstrap limit must not hang the checker or replace an existing output."""

import argparse
import subprocess
import tempfile
from pathlib import Path


def arrays(n):
    return "".join(f"let a{i} = [1,2,3,4,5,6,7,8,9,10];" for i in range(n))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--runner", help="optional emulator/runner prefix (e.g. qemu-i386, qemu-arm)")
    parser.add_argument("--mode", choices=("auto", "large", "compact"), default="auto",
                        help="host arena size mode (default: auto-detect via probe)")
    args = parser.parse_args()
    cmd_prefix = ([args.runner] if args.runner else []) + [str(args.compiler.resolve())]

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, output = root / "large.lm", root / "app"
        output.write_bytes(b"unchanged")

        if args.mode == "auto":
            # 64-bit host compilers allocate expanded dynamic arenas (8M tokens / 160 MiB)
            # for large projects & full self-hosting; 32-bit hosts use compact 64 KB stack arenas.
            src.write_text("function main() { let n = 0;" + "n += 1;" * 1600 + "println(n); }")
            probe = subprocess.run([*cmd_prefix, "check", "--target", "linux-x86_64", src],
                                   cwd=root, text=True, capture_output=True, timeout=15)
            large = probe.returncode == 0
        else:
            large = args.mode == "large"

        def reject(area, code, target="linux-x86_64", *, declarations=False, build_only=False):
            src.write_text(code + "function main() {}" if declarations else "function main() {" + code + "}")
            for mode in (["build"] if build_only else ["check", "build"]):
                result = subprocess.run([*cmd_prefix, mode, "--target", target, src, "-o", output],
                                        cwd=root, text=True, capture_output=True, timeout=45)
                log = result.stdout + result.stderr
                assert result.returncode == 1 and "error[E0501]" in log and area in log, (area, result)
                assert output.read_bytes() == b"unchanged", (area, mode)

        for init in ("Vec<i64>.new()", "StringBuilder.new()"):
            reject("owned vectors in scope", "".join(f"let v{i} = {init};" for i in range(15)))
        if large:
            reject("tokens", "let n = 0;" + "n+=1;" * 2000100 + "println(n);")
        else:
            reject("tokens", "let n = 0;" + "n += 1;" * 1600 + "println(n);")
        good = root / "small.lm"
        good.write_text("function main() { println(42); }")
        batch = subprocess.run([*cmd_prefix, "check", "--batch"], cwd=root, text=True,
                               input="large.lm\nsmall.lm\n", capture_output=True, check=True, timeout=15)
        assert [s for s in batch.stdout.splitlines() if s in ("OK", "ERR")] == ["ERR", "OK"], batch
        empty = root / "empty.lm"
        empty.write_text("")
        for n in (63, 64):
            run = subprocess.run([*cmd_prefix, "check", good, *([empty] * n)], cwd=root, text=True,
                                 capture_output=True, timeout=10)
            assert run.returncode == int(n == 64), run
            if n == 64:
                assert "E0501" in run.stdout and "input files" in run.stdout, run

        if large:
            reject("string data", 'println("' + "x" * 33554100 + '");')
            reject("stack slots", "let values: i64[1100000] = [0; 1100000];")
            reject("structs", "".join(f"struct S{i}{{n:i64;}}" for i in range(8193)), declarations=True)
            reject("fields", "struct S{" + "".join(f"f{i}:i64;" for i in range(32769)) + "}", declarations=True)
            reject("boot sector", 'println("' + "x" * 505 + '");', "mbr", build_only=True)
        else:
            reject("string data", 'println("' + "x" * 8250 + '");')
            reject("symbols", "".join(f"let x{i} = 1;" for i in range(381)))
            reject("stack slots", "let values: i64[800000] = [0; 800000];")
            reject("functions", "".join(f"function f{i}() {{}}" for i in range(381)), declarations=True)
            reject("structs", "".join(f"struct S{i} {{ n: i64; }}" for i in range(61)), declarations=True)
            reject("fields", "struct S {" + "".join(f"f{i}: i64;" for i in range(251)) + "}", declarations=True)
            reject("labels", "println(" + "false || " * 525 + "true);")
            reject("instructions", arrays(170))
            reject("patches", "println(1);" * 1050, build_only=True)
            reject("machine code", "let n = 1;" + "n += n;" * 1400, "riscv64", build_only=True)
            reject("output", arrays(150), "macos-arm64", build_only=True)
            reject("boot sector", 'println("' + "x" * 505 + '");', "mbr", build_only=True)
            reject("expression", "println(" + "1 + (" * 150 + "2" + ")" * 150 + ");",
                   "linux-arm64", build_only=True)

        print(f"PASS selfhost_limits ({'large' if large else 'compact'})")


if __name__ == "__main__":
    main()
