#!/usr/bin/env python3
"""Regression tests for the 6 MiB (6,291,456-byte) struct size limit (GHSA-7g6c-48wj-j6r8).

Verifies that structs and generic struct instances exceeding 6,291,456 bytes fail
cleanly with an error at the overflowing field rather than truncating their 32-bit
size, and that structs at or just below the limit compile with accurate .SIZE values.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SUFFIX = ".exe" if os.name == "nt" else ""
ERR_MSG = "struct size exceeds the maximum of 6291456 bytes (6 MiB)"


def chain(n: int) -> str:
    lines = ["struct L0 { a: i64, b: i64 }"]
    for i in range(1, n + 1):
        lines.append(f"struct L{i} {{ a: L{i - 1}, b: L{i - 1} }}")
    return "\n".join(lines) + "\n"


def run_cmd(cmd, cwd):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8", timeout=30)


def expect_fail(luma: str, tmp: Path, name: str, src: str, line_hint: str):
    path = tmp / f"{name}.lm"
    path.write_text(src, encoding="utf-8")
    for mode, extra in (("check", ["check", str(path)]),
                        ("build", ["build", str(path), "-o", str(tmp / (name + SUFFIX))]),
                        ("release", ["build", "--release", str(path), "-o", str(tmp / (name + "_rel" + SUFFIX))])):
        r = run_cmd([luma, *extra], tmp)
        out = r.stdout + r.stderr
        if r.returncode != 1 or ERR_MSG not in out:
            raise SystemExit(f"{name} ({mode}): expected rc=1 with {ERR_MSG!r}, got rc={r.returncode}:\n{out}")
        err_count = sum(1 for line in out.splitlines() if line.startswith("error["))
        if err_count != 1:
            raise SystemExit(f"{name} ({mode}): expected 1 error, got {err_count}:\n{out}")
        if line_hint not in out:
            raise SystemExit(f"{name} ({mode}): expected diagnostic to mention {line_hint!r}:\n{out}")


def main():
    if len(sys.argv) < 2:
        raise SystemExit("Usage: struct_size_limit.py COMPILER")
    luma = str(Path(sys.argv[1]).resolve())
    base18 = chain(18)  # L18.SIZE = 4,194,304 (4 MiB); L17.SIZE = 2,097,152 (2 MiB)

    with tempfile.TemporaryDirectory(prefix="luma_struct_size_") as td:
        tmp = Path(td)

        # 1. Original 4 GiB doubling chain (L0..L28 + Big) must fail at L19 field `b`.
        big_src = (
            chain(28)
            + "struct Big { a: L28, tail: i64, end: i64 }\n"
            + 'function main(): i64 { print(L28.SIZE); print("\\n"); print(Big.SIZE); print("\\n"); return 0; }\n'
        )
        expect_fail(luma, tmp, "big_chain", big_src, "struct L19 { a: L18, b: L18 }")

        # 2. One byte over 6 MiB (regular, @packed, and via alignment padding).
        expect_fail(
            luma, tmp, "over_1byte",
            base18 + "struct Over1 { a: L18, b: L17, c: u8 }\nfunction main(): i64 { return 0; }\n",
            "struct Over1 { a: L18, b: L17, c: u8 }",
        )
        expect_fail(
            luma, tmp, "packed_over_1byte",
            base18 + "@packed struct PackedOver { a: L18, b: L17, c: u8 }\nfunction main(): i64 { return 0; }\n",
            "struct PackedOver { a: L18, b: L17, c: u8 }",
        )
        expect_fail(
            luma, tmp, "pad_over",
            base18 + "struct PadOver { a: u8, b: L18, c: L17 }\nfunction main(): i64 { return 0; }\n",
            "struct PadOver { a: u8, b: L18, c: L17 }",
        )

        # 3. Generic struct instances exceeding 6 MiB (wrapped, 1 byte over, param, nested).
        expect_fail(
            luma, tmp, "generic_pair",
            base18 + "struct Pair<T> { a: T, b: T }\nstruct Wrap { p: Pair<L18> }\nfunction main(): i64 { return 0; }\n",
            "struct Pair<T> { a: T, b: T }",
        )
        expect_fail(
            luma, tmp, "generic_over_1byte",
            base18 + "struct Triple<A, B, C> { a: A, b: B, c: C }\nstruct W { t: Triple<L18, L17, u8> }\nfunction main(): i64 { return 0; }\n",
            "struct Triple<A, B, C> { a: A, b: B, c: C }",
        )
        expect_fail(
            luma, tmp, "generic_param",
            base18 + "struct Pair<T> { a: T, b: T }\nfunction f(p: Pair<L18>): i64 { return 0; }\nfunction main(): i64 { return 0; }\n",
            "struct Pair<T> { a: T, b: T }",
        )
        expect_fail(
            luma, tmp, "generic_nested",
            base18 + "struct Pair<T> { a: T, b: T }\nstruct W { p: Pair<Pair<L17>> }\nfunction main(): i64 { return 0; }\n",
            "struct Pair<T> { a: T, b: T }",
        )
        expect_fail(
            luma, tmp, "generic_opt_over",
            base18 + "struct MaxExact { a: L18, b: L17 }\nstruct OptBox<T> { x: T? }\nstruct W { o: OptBox<MaxExact> }\nfunction main(): i64 { return 0; }\n",
            "struct OptBox<T> { x: T? }",
        )
        expect_fail(
            luma, tmp, "generic_packed_over",
            base18 + "@packed struct P3<A, B, C> { a: A, b: B, c: C }\nstruct W { p: P3<L18, L17, u8> }\nfunction main(): i64 { return 0; }\n",
            "@packed struct P3<A, B, C> { a: A, b: B, c: C }",
        )
        expect_fail(
            luma, tmp, "generic_pad_over",
            base18 + "struct Pad3<A, B, C> { a: A, b: B, c: C }\nstruct W { p: Pad3<u8, L18, L17> }\nfunction main(): i64 { return 0; }\n",
            "struct Pad3<A, B, C> { a: A, b: B, c: C }",
        )
        expect_fail(
            luma, tmp, "generic_lit_over",
            base18 + "struct Pair<T> { a: T, b: T }\nfunction f(x: L18): i64 { const p = Pair<L18> { a: x, b: x }; return 0; }\nfunction main(): i64 { return 0; }\n",
            "struct Pair<T> { a: T, b: T }",
        )

        # 3b. Invalid generic struct field types (void, fixed arrays, slices) must be rejected
        # and cannot reset the byte offset to bypass the 6 MiB struct size limit.
        void_bypass_path = tmp / "generic_void_bypass.lm"
        void_bypass_path.write_text(
            base18
            + "struct Hack<A, B, C> { a: A, b: B, c: C }\n"
            + "struct W { h: Hack<L18, void, L18> }\n"
            + "function main(): i64 { return 0; }\n",
            encoding="utf-8",
        )
        vr = run_cmd([luma, "check", str(void_bypass_path)], tmp)
        vout = vr.stdout + vr.stderr
        if vr.returncode != 1 or "struct field must be" not in vout or ERR_MSG not in vout:
            raise SystemExit(f"generic_void_bypass: expected invalid-field + size-limit errors, got rc={vr.returncode}:\n{vout}")

        arr_generic_path = tmp / "generic_array_field.lm"
        arr_generic_path.write_text(
            "struct Box<T> { a: T }\nstruct W { x: Box<i64[65535]> }\nfunction main(): i64 { return 0; }\n",
            encoding="utf-8",
        )
        ar = run_cmd([luma, "check", str(arr_generic_path)], tmp)
        aout = ar.stdout + ar.stderr
        if ar.returncode != 1 or "struct field must be" not in aout:
            raise SystemExit(f"generic_array_field: expected invalid-field error, got rc={ar.returncode}:\n{aout}")

        # 4. Inline methods, optional/Result aggregate fields, and trailing fields after overflow.
        expect_fail(
            luma, tmp, "inline_method",
            base18 + "struct M { a: L18, b: L18\nfunction get(self): i64 { return 0; } }\nfunction main(): i64 { return 0; }\n",
            "struct M { a: L18, b: L18",
        )
        expect_fail(
            luma, tmp, "opt_over",
            base18 + "struct MaxExact { a: L18, b: L17 }\nstruct OptOver { x: MaxExact? }\nfunction main(): i64 { return 0; }\n",
            "struct OptOver { x: MaxExact? }",
        )
        expect_fail(
            luma, tmp, "res_over",
            base18 + "struct MaxExact { a: L18, b: L17 }\nstruct ResOver { x: Result<MaxExact, i64> }\nfunction main(): i64 { return 0; }\n",
            "struct ResOver { x: Result<MaxExact, i64> }",
        )
        expect_fail(
            luma, tmp, "trailing_fields",
            base18 + "struct Extra { a: L18, b: L18, c: i64, d: i64 }\nfunction main(): i64 { return 0; }\n",
            "struct Extra { a: L18, b: L18, c: i64, d: i64 }",
        )

        # 5. Structs at and just below the 6 MiB limit compile and report exact .SIZE.
        ok_src = (
            base18
            + "struct MaxExact { a: L18, b: L17 }\n"
            + "struct JustBelow {\n"
            + "    a: L18, b: L16, c: L15, d: L14, e: L13, f: L12,\n"
            + "    g: L11, h: L10, i: L9, j: L8, k: L7, l: L6,\n"
            + "    m: L5, n: L4, o: L3, p: L2, q: L1, r: L0, s: i64\n"
            + "}\n"
            + "@packed struct PackedExact { a: L18, b: L17 }\n"
            + "@packed struct PackedBelow {\n"
            + "    a: L18, b: L16, c: L15, d: L14, e: L13, f: L12,\n"
            + "    g: L11, h: L10, i: L9, j: L8, k: L7, l: L6,\n"
            + "    m: L5, n: L4, o: L3, p: L2, q: L1, r: L0, s: i64, t: u32, u: u16, v: u8\n"
            + "}\n"
            + "struct Pair<A, B> { a: A, b: B }\n"
            + "struct GenericMax { p: Pair<L18, L17> }\n"
            + "function main(): i64 {\n"
            + "    println(L18.SIZE);\n"
            + "    println(MaxExact.SIZE);\n"
            + "    println(JustBelow.SIZE);\n"
            + "    println(PackedExact.SIZE);\n"
            + "    println(PackedBelow.SIZE);\n"
            + "    println(GenericMax.SIZE);\n"
            + "    return 0;\n"
            + "}\n"
        )
        ok_path = tmp / "boundary_ok.lm"
        ok_path.write_text(ok_src, encoding="utf-8")
        want = "4194304\n6291456\n6291448\n6291456\n6291455\n6291456\n"

        chk = run_cmd([luma, "check", str(ok_path)], tmp)
        if chk.returncode != 0:
            raise SystemExit(f"boundary_ok check failed (rc={chk.returncode}):\n{chk.stdout}{chk.stderr}")

        for profile, flags in (("debug", []), ("release", ["--release"])):
            exe = tmp / f"boundary_{profile}{SUFFIX}"
            bld = run_cmd([luma, "build", *flags, str(ok_path), "-o", str(exe)], tmp)
            if bld.returncode != 0:
                raise SystemExit(f"boundary_ok build {profile} failed:\n{bld.stdout}{bld.stderr}")
            run = run_cmd([str(exe)], tmp)
            got = run.stdout.replace("\r\n", "\n")
            if run.returncode != 0 or got != want:
                raise SystemExit(f"boundary_ok run {profile}: rc={run.returncode}, got={got!r}, want={want!r}")

    print("struct_size_limit: all checks passed")


if __name__ == "__main__":
    main()
