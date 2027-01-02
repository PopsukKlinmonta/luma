#!/usr/bin/env python3
"""Addresses and strings on Cortex-M.

addrOf of an element ignored the index and a field stopped the compiler. The length of a string was 0,
s[i] always trapped, == compared addresses and + added them.
A message about an unsupported operation also has to name the target that was asked for.

Usage: cortex_m.py LUMA        runs the program when qemu-system-arm is installed
"""
import shutil, struct, subprocess, sys, tempfile, time
from pathlib import Path

LUMA = Path(sys.argv[1]).resolve()
PROGRAM = """
function last(t: str): u8 { return t[t.len() - 1]; }
function same(a: str, b: str): bool { return a == b; }
function main() {
    let a: i32[4] = [10, 20, 30, 40];
    let b: u8[5] = [1, 2, 3, 4, 5];
    const s = "abcdef";
    unsafe {
        println(memRead32(addrOf(a[0])));
        for (let i: i32 = 0; i < 4; i += 1) { memWrite32(addrOf(a[i]), a[i] + i); }
        println(a[0]); println(a[1]); println(a[2]); println(a[3]);
        println(addrOf(a[3]) - addrOf(a));
        memWrite8(addrOf(b[3]), 77);
        println(b[2]); println(b[3]); println(b[4]);
        println(memRead8(addrOf(s[4])));
    }
    println(s.len()); println("".len()); println("abc".len()); println(last("xyz"));
    const t = "abcde";
    println(s == "abcdef"); println(s == t); println(t != s); println(same("", "")); println(same("x", ""));
    println("END");
}
"""
WANT = "10 10 21 32 43 12 3 77 5 101 6 0 3 122 true false true true false END".split()
FIELD = "struct P { x: i32; y: i32; }\nfunction main() { let p = P { x: 1, y: 2 }; unsafe { println(addrOf(p.y)); } }\n"
UNSUPPORTED = {
    "switch": "function main() { let n: i32 = 2; let r: i32 = 0; switch (n) { case 1: r = 10; case 2: r = 20; default: r = 99; } println(r); }\n",
    "struct": "struct P { x: i32; y: i32; }\nfunction main() { let p: P = P { x: 7, y: 8 }; println(p.y); }\n",
    "enum_switch": "enum Color { Red, Green }\nfunction main() { let c = Color.Red; let r: i32 = 0; switch (c) { case Color.Red: r = 1; case Color.Green: r = 2; } println(r); }\n",
    "optional": "function main() { let o: i32? = null; println(o ?? 7); }\n",
    "result": "function f(): Result<i32, i32> { return ok(1); }\nfunction main() { const r = f(); }\n",
    "closure": "function main() { let f = (v: i32): i32 => v + 1; println(f(2)); }\n",
    "f64": "function main() { let d: f64 = 1.5; println((d * 2.0) as i32); }\n",
    "f32": "function main() { let d: f32 = 1.5; println(1); }\n",
    "f64_cast": "function main() { let x: i32 = 1; let d: f64 = x as f64; }\n",
    "i64_wide": "function main() { let x: i64 = 5000000000; println(x); }\n",
    "str_join": 'function main() { const s = "a"; const t = "b"; println(s + t); }\n',
    "str_pluseq": 'function main() { let s: str = "a"; s += "b"; println(s); }\n',
    "toString": 'function main() { let k: i32 = 42; println(k.toString()); }\n',
    "template": 'function main() { let k: i32 = 42; println(`k=${k}`); }\n',
    "sat_add": "function main() { println(1 +| 2); }\n",
    "sat_sub": "function main() { println(1 -| 2); }\n",
    "sat_mul": "function main() { println(1 *| 2); }\n",
    "vec": "function main() { let v = Vec<i32>.new(); v.push(1); println(v.len()); }\n",
    "five_args": "function f(a: i32, b: i32, c: i32, d: i32, e: i32): i32 { return e; }\nfunction main() { println(f(1, 2, 3, 4, 5)); }\n",
    "match_expr": "function main() { let x: i32 = 2; let y = match (x) { 1 => 10, _ => 20 }; println(y); }\n",
    "unit_enum": "enum Color { Red, Green }\nfunction main() { let c = Color.Red; println(c == Color.Red); }\n",
    "try_catch": "function f(): Result<i32, i32> { return err(1); }\nfunction main() { try { let x = f()?; } catch (e) { println(e); } }\n",
    "assert_msg_unsup": "function main() { let k: i32 = 1; assert(false, k.toString()); }\n",
    "mut_param": "struct P { x: i32; }\nfunction inc(mut p: P) { p.x += 1; }\nfunction main() { let a = P { x: 1 }; inc(a); }\n",
    "async_fn": "async function f(): i32 { return 1; }\nfunction main() { let x = await f(); println(x); }\n",
    "for_each_vec": "function main() { let v = Vec<i32>.new(); for (let x of v) { println(x); } }\n",
    "extern_called": 'extern "C" function foo(x: i32): i32;\nfunction main() { unsafe { println(foo(1)); } }\n',
    "two_slices_plus_one": "function f(a: readonly i32[], b: readonly i32[], c: i32): i32 { return c; }\nfunction main() { let x: i32[2] = [1, 2]; println(f(x, x, 3)); }\n",
    "opt_narrow": "function main() { let o: i32? = 5; if (o != null) { println(o); } }\n",
}


def build(d, name, source, target, *extra):
    (d / f"{name}.lm").write_text(source)
    return subprocess.run([LUMA, "build", d / f"{name}.lm", "-o", d / name, "--target", target, *extra],
                          capture_output=True, text=True, timeout=30)


def check_src(d, name, source, target):
    (d / f"{name}.lm").write_text(source)
    return subprocess.run([LUMA, "check", d / f"{name}.lm", "--target", target],
                          capture_output=True, text=True, timeout=30)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        p = build(d, "field", FIELD, "arm-cortex-m")
        if p.returncode != 1 or "error[E0501]" not in p.stderr + p.stdout or "riscv" in p.stderr + p.stdout:
            return f"field: exit {p.returncode}: {p.stderr}{p.stdout}"
        if (d / "field").exists():
            return "field: output file was created on E0501"
        for name, src in UNSUPPORTED.items():
            for target in ("arm-cortex-m", "pico"):
                for extra in ((), ("--release",)):
                    out_name = f"{name}_{target}_{len(extra)}"
                    p = build(d, out_name, src, target, *extra)
                    msg = p.stderr + p.stdout
                    if p.returncode != 1 or "error[E0501]" not in msg or "caused by: arm-cortex-m" not in msg \
                            or f"{out_name}.lm:" not in msg or (d / out_name).exists():
                        return f"{name} ({target}, {extra}) build: exit {p.returncode} exists={(d / out_name).exists()}: {msg}"
                c = check_src(d, f"{name}_{target}_chk", src, target)
                cmsg = c.stderr + c.stdout
                if c.returncode != 1 or "error[E0501]" not in cmsg or "caused by: arm-cortex-m" not in cmsg:
                    return f"{name} ({target}) check: exit {c.returncode}: {cmsg}"
        # Defer must also be rejected with E0501 and no output file in both build and check.
        defer_src = "function main() { defer { println(1); } println(2); }\n"
        p = build(d, "defer_bld", defer_src, "arm-cortex-m")
        if p.returncode != 1 or "error[E0501]" not in p.stderr + p.stdout or (d / "defer_bld").exists():
            return f"defer build: exit {p.returncode}: {p.stderr}{p.stdout}"
        c = check_src(d, "defer_chk", defer_src, "arm-cortex-m")
        if c.returncode != 1 or "error[E0501]" not in c.stderr + c.stdout:
            return f"defer check: exit {c.returncode}: {c.stderr}{c.stdout}"
        # Library check without main must still validate unsupported features and accept valid helpers.
        c = check_src(d, "lib_bad", "export function bad(x: f64): f64 { return x; }\n", "arm-cortex-m")
        if c.returncode != 1 or "error[E0501]" not in c.stderr + c.stdout:
            return f"lib_bad check: exit {c.returncode}: {c.stderr}{c.stdout}"
        c = check_src(d, "lib_ok", "export function add(a: i32, b: i32): i32 { return a + b; }\n", "arm-cortex-m")
        if c.returncode != 0:
            return f"lib_ok check: exit {c.returncode}: {c.stderr}{c.stdout}"
        # Large fixed-size array whose length bits overlap TY_FUTURE_FLAG (8192 << 16) must stay valid.
        arr_big = "function main() { let b: u8[8192] = [0; 8192]; b[8191] = 42; println(b[8191]); }\n"
        c = check_src(d, "arr_8192", arr_big, "arm-cortex-m")
        if c.returncode != 0:
            return f"arr_8192 check: exit {c.returncode}: {c.stderr}{c.stdout}"
        p = build(d, "arr_8192", arr_big, "arm-cortex-m")
        if p.returncode != 0:
            return f"arr_8192 build: exit {p.returncode}: {p.stderr}{p.stdout}"
        # @target("arm-cortex-m") inside source must also trigger Cortex-M validation in `luma check`.
        (d / "at_target.lm").write_text('@target("arm-cortex-m")\nfunction main() { println(1 +| 2); }\n')
        c = subprocess.run([LUMA, "check", d / "at_target.lm"], capture_output=True, text=True, timeout=30)
        if c.returncode != 1 or "error[E0501]" not in c.stderr + c.stdout:
            return f"at_target check: exit {c.returncode}: {c.stderr}{c.stdout}"
        for target in ("linux-x86", "riscv32", "linux-arm32"):
            p = build(d, "call", 'import { v4 } from "uuid";\nfunction main() { println(v4()); }\n', target)
            if p.returncode == 1 and "caused by: " in p.stderr and "unavailable on the selected" in p.stderr \
                    and f"caused by: {target}" not in p.stderr:
                return f"{target} is not named in: {p.stderr}"
        c = check_src(d, "elements", PROGRAM, "arm-cortex-m")
        if c.returncode != 0:
            return f"elements check: {c.stderr}{c.stdout}"
        p = build(d, "elements", PROGRAM, "arm-cortex-m")
        if p.returncode:
            return f"elements: {p.stderr}{p.stdout}"
        uf2, raw = (d / "elements").read_bytes(), b""
        for i in range(0, len(uf2), 512):
            raw += uf2[i + 32:i + 32 + struct.unpack_from("<I", uf2, i + 16)[0]]
        (d / "raw").write_bytes(raw)
        if not shutil.which("qemu-system-arm"):
            print("PASS Cortex-M addresses and strings (built, not run: no qemu-system-arm)")
            return 0
        q = subprocess.Popen(["qemu-system-arm", "-M", "lm3s6965evb", "-display", "none", "-serial",
                              f"file:{d / 'uart'}", "-kernel", d / "raw"], stderr=subprocess.DEVNULL)
        got, end = [], time.time() + 20
        while time.time() < end and "END" not in got:
            time.sleep(0.05)
            got = (d / "uart").read_text().split() if (d / "uart").exists() else []
        q.kill()
        q.wait()
        if got != WANT:
            return f"got {got}, expected {WANT}"
    print("PASS Cortex-M addresses and strings")
    return 0


sys.exit(main())
