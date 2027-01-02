#!/usr/bin/env python3
"""Addresses, strings, and >4-word AAPCS calls on Cortex-M.

addrOf of an element ignored the index and a field stopped the compiler. The length of a string was 0,
s[i] always trapped, == compared addresses and + added them.
Calls with more than four argument words lost stack arguments or popped into r4..r7/pc/bkpt.
A message about an unsupported operation also has to name the target that was asked for.

Usage: cortex_m.py LUMA        runs the programs when qemu-system-arm is installed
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
    println(s.len()); println("".len()); println(last("xyz"));
    const t = "abcde";
    println(s == "abcdef"); println(s == t); println(t != s); println(same("", "")); println(same("x", ""));
    println("END");
}
"""
WANT = "10 10 21 32 43 12 3 77 5 101 6 0 122 true false true true false END".split()
_MANY_PARAMS = ", ".join(f"p{i}: i32" for i in range(260))
_MANY_ARGS = ", ".join(str(i + 1) for i in range(260))
CALLS_PROGRAM = f"""
function noise() {{
    let p: i32 = 111; let q: i32 = 222; let r: i32 = 333;
    let t: i32 = 444; let u: i32 = 555; let v: i32 = 666;
}}
function five(a: i32, b: i32, c: i32, d: i32, e: i32): i32 {{
    return a * 1000 + b * 100 + c * 10 + d + e * 10000;
}}
function work(x: i32): i32 {{
    let u: i32 = x + 11; let v: i32 = x + 22; let w: i32 = x + 33;
    return five(u, v, w, x, 7);
}}
function six(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32): i32 {{
    return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6;
}}
function seven(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32): i32 {{
    return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7;
}}
function eight(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32): i32 {{
    return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + h * 8;
}}
function nine(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32): i32 {{
    return a + b + c + d + e + f + g + h + i * 100;
}}
function ten(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32): i32 {{
    return a + b + c + d + e + f + g + h + i * 10 + j * 1000;
}}
function many260({_MANY_PARAMS}): i32 {{
    return p0 + p3 + p4 + p33 + p34 + p63 + p255 + p256 + p259;
}}
function show_slice(a: i32, b: i32, c: i32, s: i32[]): i32 {{
    return a + b + c + (s.len() as i32) * 100 + s[0] * 10 + s[1];
}}
function show_slice_fwd(a: i32, b: i32, c: i32, s: i32[]): i32 {{
    return show_slice(a, b, c, s);
}}
function show_slice_stack(a: i32, b: i32, c: i32, d: i32, s: i32[]): i32 {{
    return a + b + c + d + (s.len() as i32) * 100 + s[1];
}}
function main() {{
    let k: i32 = 41;
    let w: i32[2] = [3, 7];
    noise();
    println(five(1, 2, 3, 4, 5));
    let z: i32 = 0;
    for (const i of 0..2) {{ z = work(i as i32); println(z); }}
    println(five(1, 2, 3, 4, five(0, 0, 0, 9, 0)));
    noise();
    println(six(1, 2, 3, 4, 5, 6));
    noise();
    println(seven(1, 2, 3, 4, 5, 6, 7));
    noise();
    println(eight(1, 2, 3, 4, 5, 6, 7, 8));
    println(k);
    noise();
    println(nine(1, 2, 3, 4, 5, 6, 7, 8, 9));
    println(k);
    noise();
    println(ten(1, 2, 3, 4, 5, 6, 7, 8, 9, 10));
    println(k);
    noise();
    println(many260({_MANY_ARGS}));
    println(k);
    noise();
    println(show_slice(1, 2, 3, w));
    noise();
    println(show_slice_fwd(1, 2, 3, w));
    noise();
    println(show_slice_stack(1, 2, 3, 4, w));
    println(k);
    println("END");
}}
"""
SLICE_TRAP_PROGRAM = """
function noise() {
    let p: i32 = 111; let q: i32 = 222; let r: i32 = 333;
    let t: i32 = 444; let u: i32 = 555; let v: i32 = 666;
}
function access(a: i32, b: i32, c: i32, s: i32[]): i32 { return s[2]; }
function main() {
    let w: i32[2] = [3, 7];
    noise();
    println(access(1, 2, 3, w));
    println("END");
}
"""
FIELD = "struct P { x: i32; y: i32; }\nfunction main() { let p = P { x: 1, y: 2 }; unsafe { println(addrOf(p.y)); } }\n"


def build(d, name, source, target=None, release=False):
    (d / f"{name}.lm").write_text(source)
    cmd = [LUMA, "build", d / f"{name}.lm", "-o", d / name]
    if target:
        cmd += ["--target", target]
    if release:
        cmd += ["--release"]
    return subprocess.run(cmd, capture_output=True, text=True, timeout=30)


def uf2_to_raw(uf2):
    raw = bytearray()
    for i in range(0, len(uf2), 512):
        raw += uf2[i + 32:i + 32 + struct.unpack_from("<I", uf2, i + 16)[0]]
    return bytes(raw)


def decode_bl_target(raw, off):
    hw1, hw2 = struct.unpack_from("<HH", raw, off)
    if (hw1 & 0xF800) != 0xF000 or (hw2 & 0xD000) != 0xD000:
        return None
    s = (hw1 >> 10) & 1
    imm10 = hw1 & 0x3FF
    j1 = (hw2 >> 13) & 1
    j2 = (hw2 >> 11) & 1
    imm11 = hw2 & 0x7FF
    i1 = (~(j1 ^ s)) & 1
    i2 = (~(j2 ^ s)) & 1
    rel = (s << 24) | (i1 << 23) | (i2 << 22) | (imm10 << 12) | (imm11 << 1)
    if s:
        rel -= 1 << 25
    return off + 4 + rel


def verify_caller_pops(raw):
    """Verify no user function emits bkpt or pops into any register outside r0..r3 (except epilogue)."""
    main_off = decode_bl_target(raw, 0x40)
    if main_off is None:
        return "Reset_Handler at 0x40 did not start with bl main"
    off = 0x4C
    prev = 0
    saw_arg_pop = False
    while off + 2 <= len(raw):
        hw1 = struct.unpack_from("<H", raw, off)[0]
        if (hw1 & 0xF800) in (0xE800, 0xF000, 0xF800):
            hw2 = struct.unpack_from("<H", raw, off + 2)[0] if off + 4 <= len(raw) else 0
            if hw1 == 0xE8BD or (hw1 == 0xF85D and (hw2 & 0x0FFF) == 0x0B04):
                return f"caller emitted 32-bit pop 0x{hw1:04x} 0x{hw2:04x} at 0x{off:x}"
            prev = hw1
            off += 4
            continue
        if (hw1 & 0xFF00) == 0xBE00:
            return f"unexpected bkpt 0x{hw1:04x} in caller at 0x{off:x}"
        if (hw1 & 0xFE00) == 0xBC00:
            if hw1 == 0xBD80 and prev == 0x46BD:
                if off >= main_off:
                    break
                prev = hw1
                off += 2
                continue
            if (hw1 & 0x01F0) != 0:
                return f"caller emitted pop outside r0..r3: 0x{hw1:04x} at 0x{off:x}"
            if hw1 == 0xBC0F:
                saw_arg_pop = True
        prev = hw1
        off += 2
    else:
        return "did not find main epilogue"
    if not saw_arg_pop:
        return "expected pop {r0, r1, r2, r3} in caller"
    return None


def run_qemu(d, name, raw, stop_tokens=("END",)):
    raw_path = d / f"{name}.bin"
    uart_path = d / f"{name}.uart"
    raw_path.write_bytes(raw)
    q = subprocess.Popen(["qemu-system-arm", "-M", "lm3s6965evb", "-display", "none", "-serial",
                          f"file:{uart_path}", "-kernel", raw_path], stderr=subprocess.DEVNULL)
    got, end = [], time.time() + 20
    while time.time() < end and not any(tok in got for tok in stop_tokens):
        time.sleep(0.05)
        got = uart_path.read_text().split() if uart_path.exists() else []
    q.kill()
    q.wait()
    return got


def main():
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        p = build(d, "field", FIELD, "arm-cortex-m")
        if p.returncode != 1 or "error[" not in p.stderr + p.stdout or "riscv" in p.stderr + p.stdout:
            return f"field: exit {p.returncode}: {p.stderr}{p.stdout}"
        p = build(d, "join", 'function main() { const s = "a"; const t = "b"; println(s + t); }\n', "arm-cortex-m")
        if p.returncode != 1 or "caused by: arm-cortex-m" not in p.stderr + p.stdout:
            return f"join: exit {p.returncode}: {p.stderr}{p.stdout}"
        for target in ("linux-x86", "riscv32", "linux-arm32"):
            p = build(d, "call", 'import { v4 } from "uuid";\nfunction main() { println(v4()); }\n', target)
            if p.returncode == 1 and "caused by: " in p.stderr and "unavailable on the selected" in p.stderr \
                    and f"caused by: {target}" not in p.stderr:
                return f"{target} is not named in: {p.stderr}"
        p = build(d, "elements", PROGRAM, "arm-cortex-m")
        if p.returncode:
            return f"elements: {p.stderr}{p.stdout}"
        raw = uf2_to_raw((d / "elements").read_bytes())

        p = build(d, "calls_cm", CALLS_PROGRAM, "arm-cortex-m")
        if p.returncode:
            return f"calls_cm: {p.stderr}{p.stdout}"
        calls_raw = uf2_to_raw((d / "calls_cm").read_bytes())
        err = verify_caller_pops(calls_raw)
        if err:
            return f"calls_cm machine code check: {err}"

        p = build(d, "calls_cm_rel", CALLS_PROGRAM, "arm-cortex-m", release=True)
        if p.returncode:
            return f"calls_cm_rel: {p.stderr}{p.stdout}"
        calls_rel_raw = uf2_to_raw((d / "calls_cm_rel").read_bytes())
        err = verify_caller_pops(calls_rel_raw)
        if err:
            return f"calls_cm_rel machine code check: {err}"

        p = build(d, "calls_pico", CALLS_PROGRAM, "pico")
        if p.returncode:
            return f"calls_pico: {p.stderr}{p.stdout}"
        calls_pico_raw = uf2_to_raw((d / "calls_pico").read_bytes())
        err = verify_caller_pops(calls_pico_raw)
        if err:
            return f"calls_pico machine code check: {err}"

        p = build(d, "slice_trap_cm", SLICE_TRAP_PROGRAM, "arm-cortex-m")
        if p.returncode:
            return f"slice_trap_cm: {p.stderr}{p.stdout}"
        slice_trap_raw = uf2_to_raw((d / "slice_trap_cm").read_bytes())

        p = build(d, "calls_host", CALLS_PROGRAM)
        if p.returncode:
            return f"calls_host: {p.stderr}{p.stdout}"
        host_run = subprocess.run([d / "calls_host"], capture_output=True, text=True, timeout=30)
        if host_run.returncode:
            return f"calls_host run failed: {host_run.stderr}"
        want_calls = host_run.stdout.split()

        if not shutil.which("qemu-system-arm"):
            print("PASS Cortex-M addresses, strings, and >4-word calls (built & verified, not run: no qemu-system-arm)")
            return 0
        got = run_qemu(d, "elements", raw)
        if got != WANT:
            return f"elements: got {got}, expected {WANT}"
        for name, bin_raw in (("calls_cm", calls_raw), ("calls_cm_rel", calls_rel_raw), ("calls_pico", calls_pico_raw)):
            got_calls = run_qemu(d, name, bin_raw)
            if got_calls != want_calls:
                return f"{name}: got {got_calls}, expected {want_calls}"
        got_trap = run_qemu(d, "slice_trap_cm", slice_trap_raw, stop_tokens=("trap", "END"))
        if "trap" not in got_trap or "END" in got_trap:
            return f"slice_trap_cm: expected runtime trap, got {got_trap}"
    print("PASS Cortex-M addresses, strings, and >4-word calls")
    return 0


sys.exit(main())
