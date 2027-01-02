"""Verify ARM64 fixed-array bounds-check elimination for const vs let range counters."""

from pathlib import Path
import platform
import shutil
import struct
import subprocess
import sys
import tempfile


def count_bhs(path):
    """Count ARM64 `b.hs` instructions in executable code of a Mach-O or ELF binary."""
    data = Path(path).read_bytes()
    code_chunks = []
    if data[:4] == b"\x7fELF":
        e_entry, e_phoff = struct.unpack_from("<QQ", data, 24)
        e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
        for i in range(e_phnum):
            off = e_phoff + i * e_phentsize
            p_type, p_flags, p_offset, p_vaddr, _, p_filesz = struct.unpack_from("<IIQQQQ", data, off)
            if p_type == 1 and (p_flags & 1):  # PT_LOAD & PF_X
                start = p_offset
                if p_vaddr <= e_entry < p_vaddr + p_filesz:
                    start = p_offset + (e_entry - p_vaddr)
                code_chunks.append(data[start:p_offset + p_filesz])
    elif data[:4] == b"\xcf\xfa\xed\xfe":  # MH_MAGIC_64
        ncmds, = struct.unpack_from("<I", data, 16)
        off = 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", data, off)
            if cmd == 0x19:  # LC_SEGMENT_64
                nsects, = struct.unpack_from("<I", data, off + 64)
                so = off + 72
                for _ in range(nsects):
                    sectname = data[so:so + 16].rstrip(b"\x00")
                    if sectname == b"__text":
                        size, = struct.unpack_from("<Q", data, so + 40)
                        foff, = struct.unpack_from("<I", data, so + 48)
                        code_chunks.append(data[foff:foff + size])
                    so += 80
            off += cmdsize
    else:
        raise AssertionError(f"unsupported binary format: {data[:4]!r}")

    count = 0
    for code in code_chunks:
        for j in range(0, len(code) - 3, 4):
            word, = struct.unpack_from("<I", code, j)
            if (word & 0xFF00001F) == 0x54000002:  # b.hs
                count += 1
    return count


def main():
    luma = sys.argv[1]
    native = platform.machine() in ("arm64", "aarch64")
    exec_target = "macos-arm64" if native and sys.platform == "darwin" else "linux-arm64"
    runner = [] if native else ["qemu-aarch64"]
    can_run = native or shutil.which(runner[0]) is not None

    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "range_bce.lm"
        build_seq = 0

        def build_and_check(source, *, expected=None, error=None, expect_bhs=None, targets=None):
            nonlocal build_seq
            src.write_text(source, encoding="utf-8")
            for target in (targets or (exec_target,)):
                for flags in ([], ["--release"]):
                    build_seq += 1
                    exe = Path(tmp) / f"range_bce_{build_seq}"
                    subprocess.run(
                        [luma, "build", "--target", target, *flags, src, "-o", exe],
                        check=True, stdout=subprocess.DEVNULL, timeout=20,
                    )
                    if expect_bhs is not None:
                        bhs = count_bhs(exe)
                        if expect_bhs == 0:
                            assert bhs == 0, f"{target} {flags}: expected 0 b.hs, got {bhs}"
                        else:
                            assert bhs >= expect_bhs, f"{target} {flags}: expected >={expect_bhs} b.hs, got {bhs}"
                    if can_run and target == exec_target:
                        result = subprocess.run([*runner, exe], text=True, capture_output=True, timeout=30)
                        if error is not None:
                            assert result.returncode == 101 and error in result.stderr, (target, flags, result)
                            assert not result.stdout, (target, flags, result)
                        else:
                            assert result.returncode == 0 and not result.stderr, (target, flags, result)
                            assert result.stdout.splitlines() == expected, (target, flags, result.stdout, expected)

        # 1. Exact advisory repro (store via_x5) and direct store (zero and reg)
        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    for (let k of 0..2) {
        k = k + 9;
        data[k] = 1;
        println(k);
    }
    println(data[0]);
}
""", error="index out of bounds (index 9, length 4)", expect_bhs=1, targets=("macos-arm64", "linux-arm64"))

        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    let v = 99;
    for (let k of 0..2) {
        k = k + 9;
        data[k] = v;
    }
    println(data[0]);
}
""", error="index out of bounds (index 9, length 4)", expect_bhs=1)

        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    for (let k of 0..2) {
        k = k + 9;
        data[k] = 0;
    }
    println(data[0]);
}
""", error="index out of bounds (index 9, length 4)", expect_bhs=1)

        # 2. Read, K - i, i - K, inclusive, and dynamic-end (>4095) constant range
        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    let s = 0;
    for (let k of 0..2) {
        k = k + 9;
        s += data[k];
    }
    println(s);
}
""", error="index out of bounds (index 9, length 4)", expect_bhs=1)

        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    for (let k of 0..4) {
        k = k + 5;
        data[3 - k] = 1;
    }
    println(data[0]);
}
""", error="index out of bounds (index -2, length 4)", expect_bhs=1)

        build_and_check("""function main() {
    let data: i64[4] = [7, 7, 7, 7];
    for (let k of 1..=3) {
        k = k + 5;
        data[k - 1] = 1;
    }
    println(data[0]);
}
""", error="index out of bounds (index 5, length 4)", expect_bhs=1)

        build_and_check("""function main() {
    let data: u8[5000] = [1; 5000];
    for (let k of 0..5000) {
        k = k + 5000;
        data[k] = 2;
    }
    println(data[0]);
}
""", error="index out of bounds (index 5000, length 5000)", expect_bhs=1, targets=("macos-arm64", "linux-arm64"))

        # 3. Immutable `for (const i of 0..N)` still eliminates bounds checks (small & >4095)
        build_and_check("""function work(): i64 {
    let data: i64[8] = [1, 2, 3, 4, 5, 6, 7, 8];
    let s = 0;
    for (const i of 0..8) {
        s = s + data[i] + data[7 - i];
        data[i] = s;
    }
    for (const j of 1..8) {
        s = s + data[j - 1];
    }
    return s;
}
function main() {
    println(work());
}
""", expected=["564"], expect_bhs=0, targets=("macos-arm64", "linux-arm64"))

        build_and_check("""function work_big(): i64 {
    let data: u8[5000] = [1; 5000];
    let s = 0;
    for (const i of 0..5000) {
        s = s + (data[i] as i64) + (data[4999 - i] as i64);
        data[i] = 2;
    }
    for (const j of 1..5000) {
        s = s + (data[j - 1] as i64);
    }
    return s;
}
function main() {
    println(work_big());
}
""", expected=["22498"], expect_bhs=0, targets=("macos-arm64", "linux-arm64"))

        # 4. Nested const outer + let inner (distinct and shadowed names): inner `let` must be checked
        build_and_check("""function main() {
    let data: i64[4] = [1, 2, 3, 4];
    for (const i of 0..4) {
        for (let j of 0..4) {
            j = j + 6;
            data[j] = data[i];
        }
    }
    println(data[0]);
}
""", error="index out of bounds (index 6, length 4)", expect_bhs=1)

        build_and_check("""function main() {
    let data: i64[4] = [1, 2, 3, 4];
    for (const i of 0..4) {
        let v = data[i];
        for (let i of 0..4) {
            i += 6;
            data[i] = v;
        }
    }
    println(data[0]);
}
""", error="index out of bounds (index 6, length 4)", expect_bhs=1)

        # 5. Negative reassignment via compound update
        build_and_check("""function main() {
    let data: i64[4] = [1, 2, 3, 4];
    for (let k of 0..4) {
        k -= 5;
        data[k] = 1;
    }
    println(data[0]);
}
""", error="index out of bounds (index -5, length 4)", expect_bhs=1)

        # 6. Signed subtraction overflow in K - i and i - K must NOT prove in-bounds
        build_and_check("""function main() {
    let data: i64[4] = [1, 2, 3, 4];
    for (const i of 0..=1) {
        if (i == 0) {
            println(data[-9223372036854775808 - i]);
        }
    }
}
""", error="index out of bounds (index -9223372036854775808, length 4)", expect_bhs=1, targets=("macos-arm64", "linux-arm64"))

        build_and_check("""function main() {
    let data: i64[4] = [1, 2, 3, 4];
    for (const i of -2..=0) {
        if (i == 0) {
            println(data[i - 9223372036854775807]);
        }
    }
}
""", error="index out of bounds (index -9223372036854775807, length 4)", expect_bhs=1, targets=("macos-arm64", "linux-arm64"))

        # 7. Specialized range optimizers must not miscompile `for (let i of ...)` mutating `i`
        build_and_check("""function f(arr: i64[]): i64 {
    let seen = 0;
    for (let i of 0..4) {
        i = (i * 31 + arr[i]) & 65535;
    }
    return seen;
}
function main() {
    let arr: i64[4] = [10, 20, 30, 40];
    println(f(arr));
}
""", expected=["0"])

        build_and_check("""function f(comp: u8[]): i64 {
    for (let i of 0..4) {
        if (comp[i] == 0) {
            i = i + 1;
        }
    }
    return 0;
}
function main() {
    let comp: u8[3] = [0, 0, 0];
    println(f(comp));
}
""", expected=["0"])

        # 8. >8 nested `const` range loops keep BCE sound without stack underflow
        build_and_check("""function deep(): i64 {
    let data: i64[2] = [10, 20];
    let s = 0;
    for (const a of 0..2) {
        for (const b of 0..1) {
            for (const c of 0..1) {
                for (const d of 0..1) {
                    for (const e of 0..1) {
                        for (const f of 0..1) {
                            for (const g of 0..1) {
                                for (const h of 0..1) {
                                    for (const z of 0..2) {
                                        s = s + data[z];
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        s = s + data[a];
    }
    return s;
}
function main() {
    println(deep());
}
""", expected=["90"])


if __name__ == "__main__":
    main()
