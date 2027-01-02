"""Test the ESP32-S3 component ABI and instruction selection without a board."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check(luma):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        src = root / "clip.lm"
        output = root / "a.c"
        src.write_text('function main() { println(1); }\n')
        for cmd in ("check", "build"):
            r = subprocess.run([luma, cmd, "--target", "esp32s3-c", src], cwd=root,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            assert r.returncode == 1 and b"E0501" in r.stdout, r.stdout
            assert not output.exists()

        cases = [
            ("i8", "int8_t", range(-128, 128)),
            ("i16", "int16_t", [-32768, -32767, -1, 0, 1, 2, 32766, 32767]),
            ("u16", "uint16_t", [0, 1, 2, 65534, 65535]),
            ("i32", "int32_t", [-2147483648, -1, 0, 1, 2147483647]),
        ]
        functions, decls, tests = [], [], []
        for ty, ctype, values in cases:
            args = ", ".join(map(str, values))
            lo, hi = min(values), max(values)
            tests.append(f"""{{
    const int64_t values[] = {{{args}}};
    for (int i=0; i<{len(values)}; ++i) for (int j=0; j<{len(values)}; ++j) {{
        int64_t a = values[i], b = values[j], x;""")
            for op, name in zip("+-*", ["add", "sub", "mul"]):
                fn = f"op_{name}_{ty}"
                functions.append(
                    f'export "C" function {fn}(x: {ty}, y: {ty}): {ty} {{ return x {op}| y; }}'
                )
                decls.append(f"extern {ctype} {fn}({ctype}, {ctype});")
                tests.append(f"""        x = a {op} b;
        if ({fn}(a, b) != (x < {lo}LL ? {lo}LL : x > {hi}LL ? {hi}LL : x)) return 1;""")
            tests.append("    }\n}")
        src.write_text("\n".join(functions) + "\n")
        caller = root / "caller.c"
        caller.write_text("\n".join(["#include <stdint.h>", *decls, "int main(void) {",
                                     *tests, "return 0; }"]))
        gcc = shutil.which("xtensa-esp32s3-elf-gcc")
        if not gcc:
            if "--require-xtensa" in sys.argv[2:]:
                raise AssertionError("xtensa-esp32s3-elf-gcc not found (--require-xtensa)")
            print("SKIP esp32s3 CLAMPS assembly check: xtensa-esp32s3-elf-gcc not found")
        for flags in ([], ["--release"]):
            subprocess.run([luma, "build", *flags, "--target", "esp32s3-c", src], cwd=root,
                           check=True, stdout=subprocess.DEVNULL)
            # Only i8 and i16 may use the optimized path. Exercise the fallback on the host.
            assert output.read_text().count("return lm_tmp_s3_sat(") == 6
            binary = root / "check"
            subprocess.run(["cc", "-O3", "-Wall", "-Werror", output, caller, "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=5)
            if gcc:
                asm = root / "clip.s"
                subprocess.run([gcc, "-O3", "-Wall", "-Werror", "-S", output, "-o", asm], check=True)
                assert asm.read_text().count("clamps ") == 6
                subprocess.run([gcc, "-c", asm, "-o", root / "clip.o"], check=True)


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
