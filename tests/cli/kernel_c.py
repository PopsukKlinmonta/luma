"""Test portable component builds, symbol visibility and failed output handling."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
LUMA = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ.get("LUMA", ROOT / "build/luma")).resolve()
KERNEL = ("--target", "linux-kernel-c")
CC = (*shlex.split(os.environ.get("CC", "cc")), "-std=gnu11", "-ffreestanding", "-O2", "-Wall", "-Wextra", "-Werror")


def run(*cmd, error=None):
    result = subprocess.run(cmd, cwd=work, capture_output=True, text=True, timeout=15)
    if error is not None:
        assert result.returncode == 1 and error in result.stderr, (cmd, result)
    elif result.returncode:
        raise AssertionError((cmd, result))
    return result.stdout


with tempfile.TemporaryDirectory() as folder:
    work = Path(folder)
    # The explicit target overrides the example's native x86-64 directive.
    example = ROOT / "examples/linux_component/component.lm"
    run(LUMA, "build", *KERNEL, "--release", example)
    output = work / "a.c"
    assert output.is_file() and not os.access(output, os.X_OK)
    run(*CC, "-nostdinc", "-c", output, "-o", "component.o")
    assert run("nm", "-u", "component.o").split() == ["U", "recordTotal"]
    (work / "main.c").write_text("int probe(void);\nint main(void) { return probe(); }\n")
    run(*CC, "main.c", ROOT / "tools/kernel/probe.c", "component.o", "-o", "test")
    run("./test")
    run(LUMA, "build", *KERNEL, "--lib", example, error="E0501")

    (work / "helper.lm").write_text("""
export function close(x: i64): i64 { return x * 2; }
export "C" function api(x: i64): i64 { return close(x); }
""")
    source = work / "app.lm"
    source.write_text("""
@target("linux-kernel-c")
import { close } from "./helper";
extern "C" function bound(): i64;
export function doWork(n: i64): i64 {
    let m = 0;
    for (let i = 0; i < n; i += 1) {
        if (i == 1) { continue; } else if (i == 5) { break; }
        m += i;
    }
    while (m < 10) { m += 1; }
    unsafe { for (const j of 0..bound()) { m += j; } }
    for (const j of u64.MAX..=u64.MAX) { m += 1; continue; }
    return close(m);
}
export "C" function fallback(n: i64): i64 {
    if (n == 1) { return 15; }
}
""")
    run(LUMA, "build", source)
    run(*CC, "-c", output, "-o", "app.o")
    names = {line.split()[-1] for line in run("nm", "-g", "--defined-only", "app.o").splitlines()}
    assert names == {"api", "doWork", "fallback"}, names
    (work / "call.c").write_text("""
typedef __INT64_TYPE__ i64;
i64 doWork(i64);
i64 fallback(i64);
static int calls;
i64 bound(void) { ++calls; return 4; }
int main(void) {
    return doWork(10) != 34 || calls != 1 || fallback(0) != 0 || fallback(1) != 15;
}
""")
    run(*CC, "app.o", "call.c", "-o", "test")
    run("./test")

    # Public names can coincide with the generated C identifiers. At -O0
    # the compiler can emit a separate symbol for every private helper.
    source.write_text("""
export "C" function lm_f1(n: i64): i64 { return helper(n); }
function helper(n: i64): i64 { return n + 1; }
export "C" function lm_tmp_addr(n: i64): i64 { unsafe { return memRead(n); } }
export "C" function lm_tmp_div(n: i64): i64 { return 48 / n; }
""")
    run(LUMA, "build", *KERNEL, source)
    run(*CC, "-O0", "-c", output, "-o", "names.o")
    names = {row.split()[-1] for row in run("nm", "-g", "--defined-only", "names.o").splitlines()}
    assert names == {"lm_f1", "lm_tmp_addr", "lm_tmp_div"}, names

    saved = output.read_bytes()
    for code in (
        'function main() { println(1); }',
        'function main() { unsafe { asm("nop"); } }',
        'function f(x: f64): f64 { return x; }',
        'export "C" function get(xs: readonly i64[]): i64 { return xs[0]; }',
        'export function get(xs: readonly i64[]): i64 { return xs[0]; }',
        'extern "C" function set(xs: u8[]);',
        'function main() { const s = "hosted"; }',
        'function f(p: i64) { unsafe { if (memWrite(p, 1)) { return; } } }',
        'function f(p: i64) { unsafe { const x = memWrite(p, 1); } }',
        'function f(p: i64) { unsafe { memRead(memWrite(p, 1)); } }',
    ):
        source.write_text(code + "\n")
        for command in ("check", "build"):
            # The front end diagnoses a void condition before kernel lowering.
            code_id = "E0401" if "if (memWrite(" in code else "E0501"
            run(LUMA, command, *KERNEL, source, error=code_id)
            assert output.read_bytes() == saved

    for code, error in (
        ('function f(): i64 { return fnPtr(f); }', "E0101"),
        ('function f(): i64 { unsafe { return fnPtr(missing); } }', "E0302"),
        ('extern "C" function other(); function f(): i64 { unsafe { return fnPtr(other); } }',
         "E0401"),
    ):
        source.write_text(code + "\n")
        for command in ("check", "build"):
            run(LUMA, command, *KERNEL, source, error=error)
            assert output.read_bytes() == saved

    run(LUMA, "new", "portable", "--template", "kernel")
    work = work / "portable"
    run(LUMA, "build", *KERNEL)
    assert (work / "build/debug/portable.c").is_file()
    run(LUMA, "build")
    assert (work / "build/debug/portable.o").read_bytes()[:4] == b"\x7fELF"
