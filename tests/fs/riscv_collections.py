"""Verify RISC-V 64 Vec, StringBuilder and Set buffers are reclaimed on scope exit and growth."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

VEC_HELPER = """
function work(i: i64): i64 {
    let v: Vec<i64> = Vec<i64>.new();
    for (const j of 0..ITEMS) { v.push(j + i); }
    return v.len();
}
function main() {
    let sum: i64 = 0;
    for (const i of 0..CALLS) { sum += work(i); }
    println(sum);
}
"""

VEC_LOOP = """
function main() {
    let sum: i64 = 0;
    for (const i of 0..20000) {
        let v: Vec<i64> = Vec<i64>.new();
        for (const j of 0..4000) { v.push(j); }
        sum += v.len();
    }
    println(sum);
}
"""

SB_HELPER = """
function build(i: i64): i64 {
    let sb = StringBuilder.new();
    for (const j of 0..200) { sb.append("abcdefghij"); }
    return sb.len();
}
function main() {
    let sum: i64 = 0;
    for (const i of 0..CALLS) { sum += build(i); }
    println(sum);
}
"""

SET_HELPER = """
function fill_set(i: i64): i64 {
    let s = Set<i64>.new();
    for (const j of 0..256) { s.add(i + j); }
    return s.len();
}
function main() {
    let sum: i64 = 0;
    for (const i of 0..CALLS) { sum += fill_set(i); }
    println(sum);
}
"""

OWNERSHIP = """
struct Pair { a: i64, b: i64, c: i64, d: i64 }
struct BigErr { a: i64, b: i64, c: i64, d: i64, e: i64, f: i64 }

function make_vec(base: i64, n: i64): Vec<i64> {
    let v = Vec<i64>.new();
    for (const j of 0..n) { v.push(base + j); }
    return v;
}

function make_sb(prefix: str): StringBuilder {
    let sb = StringBuilder.new();
    sb.append(prefix);
    for (const j of 0..100) { sb.append("ab"); }
    return sb;
}

function maybe_fail(flag: bool): Result<Vec<i64>, str> {
    let v = Vec<i64>.new();
    for (const j of 0..400) { v.push(j + 1); }
    if (flag) { return err("fail"); }
    return ok(v);
}

function fail_with_vec(): Result<i64, Vec<i64>> {
    let v = Vec<i64>.new();
    for (const j of 0..400) { v.push(j + 5); }
    return err(v);
}

function make_big_res(flag: bool, k: i64): Result<Vec<i64>, BigErr> {
    if (flag) {
        return err(BigErr { a: k, b: k + 1, c: k + 2, d: k + 3, e: k + 4, f: k + 5 });
    }
    let v = Vec<i64>.new();
    for (const j of 0..400) { v.push(k + j); }
    return ok(v);
}

function peek_borrowed_res(r: Result<Vec<i64>, str>): i64 {
    try {
        return r?.len();
    } catch (e) {
        return -1;
    }
    return 0;
}

function make_sb_str(k: i64): str {
    let sb = StringBuilder.new();
    sb.append("tag_");
    sb.appendInt(k);
    for (const j of 0..40) { sb.append("xy"); }
    return sb.toString();
}

function warm_cache() {
    let big = Vec<i64>.new();
    for (const i of 0..20000) { big.push(i); }
}

function push_self_agg() {
    warm_cache();
    let v = Vec<Pair>.new();
    v.push(Pair { a: 11, b: 22, c: 33, d: 44 });
    for (const i of 0..200) { v.push(v[0]); }
    assert(v.len() == 201);
    assert(v[200].a == 11 && v[200].d == 44);
}

function split_keep(): str {
    let parts = "one,two,three".split(",");
    parts.push("four");
    assert(parts.len() == 4);
    assert(parts[3] == "four");
    return parts[1];
}

function main() {
    push_self_agg();
    let total: i64 = 0;
    for (const i of 0..2000) {
        let v = make_vec(i, 400);
        assert(v[0] == i);
        assert(v[399] == i + 399);
        v = v;
        assert(v.len() == 400);
        let moved = v;
        assert(v.len() == 0);
        assert(moved.len() == 400);
        let sb = make_sb("k:");
        assert(sb.len() == 202);
        {
            let scoped = Vec<i64>.new();
            for (const j of 0..200) { scoped.push(j); }
            total += scoped.len();
        }
        total += make_vec(i, 100).len();
        try {
            let tmp = Vec<i64>.new();
            for (const j of 0..200) { tmp.push(j); }
            const got = maybe_fail(i % 2 == 0)?;
            assert(got.len() == 400);
            assert(got[399] == 400);
        } catch (e) {
            assert(e == "fail");
        }
        try {
            const x = fail_with_vec()?;
            total += x;
        } catch (ev) {
            assert(ev.len() == 400);
            assert(ev[0] == 5);
        }
        if (i == 1500) { continue; }
        if (i == 1999) { break; }
    }
    assert(total == 600000);
    assert(split_keep() == "two");
    let parts_total: i64 = 0;
    for (const i of 0..2000) {
        let p = "a,b,c,d,e".split(",");
        parts_total += p.len();
    }
    assert(parts_total == 10000);
    // Result<Collection> temporary/wildcard/unwrapped/catch(_) cleanup
    let res_len_sum: i64 = 0;
    for (const i of 0..3000) {
        try {
            res_len_sum += maybe_fail(false)?.len();
        } catch (e) {}
        try {
            const x = fail_with_vec()?;
            res_len_sum += x;
        } catch (_) {}
        switch (maybe_fail(false)) {
            case ok(_): {}
            case err(_): {}
        }
        let unused_r = maybe_fail(i % 2 == 0);
        let big_r = make_big_res(i % 3 == 0, i);
        big_r = big_r;
        big_r = make_big_res(i % 2 == 0, i);
        switch (big_r) {
            case ok(v): { assert(v.len() == 400 && v[0] == i); }
            case err(b): { assert(b.a == i && b.f == i + 5); }
        }
    }
    assert(res_len_sum == 1200000);
    // Borrowed Result<Vec, str> read via ? without moving/freeing caller's Vec
    let bv = make_vec(10, 100);
    let br: Result<Vec<i64>, str> = ok(bv);
    assert(peek_borrowed_res(br) == 100);
    assert(peek_borrowed_res(br) == 100);
    // StringBuilder.toString() survives after sb drops and subsequent SB churn
    let kept = make_sb_str(77);
    for (const i of 0..500) {
        let sb = StringBuilder.new();
        for (const j of 0..40) { sb.append("ZZZZ"); }
    }
    assert(kept.startsWith("tag_77xyxy"));
    assert(kept.len() == 86);
    println("PASS");
}
"""

REJECT_BYREF_SWITCH = """
function inspect(r: Result<Vec<i64>, str>): i64 {
    switch (r) {
        case ok(v): { return v.len(); }
        case err(e): { return -1; }
    }
    return 0;
}
function main() {
    let v = Vec<i64>.new();
    let r: Result<Vec<i64>, str> = ok(v);
    println(inspect(r));
}
"""

REJECT_BYREF_TRY = """
function steal(r: Result<Vec<i64>, str>): Result<i64, str> {
    let v = r?;
    return ok(v.len());
}
function main() {
    let v = Vec<i64>.new();
    let r: Result<Vec<i64>, str> = ok(v);
    let _ = steal(r);
}
"""


def build_rv64(luma, root, name, source, release=False):
    src = root / f"{name}.lm"
    exe = root / name
    src.write_text(source)
    cmd = [luma, "build", "--target", "riscv64"]
    if release:
        cmd.append("--release")
    cmd += [str(src), "-o", str(exe)]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
    return exe


def run_measured(cmd):
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    _, status, rusage = os.wait4(proc.pid, 0)
    out = proc.stdout.read()
    err = proc.stderr.read()
    proc.stdout.close()
    proc.stderr.close()
    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
        raise AssertionError((cmd, status, out, err))
    # Linux reports ru_maxrss in KiB; macOS in bytes.
    max_kib = rusage.ru_maxrss // 1024 if sys.platform == "darwin" else rusage.ru_maxrss
    return out.decode().strip(), max_kib


def main():
    luma = sys.argv[1]
    runner = shutil.which("qemu-riscv64")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        rv_2000 = build_rv64(luma, root, "rv_2000",
                             VEC_HELPER.replace("ITEMS", "1000").replace("CALLS", "2000"))
        rv_8000 = build_rv64(luma, root, "rv_8000",
                             VEC_HELPER.replace("ITEMS", "1000").replace("CALLS", "8000"))
        rv_full = build_rv64(luma, root, "rv_full",
                             VEC_HELPER.replace("ITEMS", "4000").replace("CALLS", "20000"))
        rv_loop = build_rv64(luma, root, "rv_loop", VEC_LOOP)
        sb_2000 = build_rv64(luma, root, "sb_2000", SB_HELPER.replace("CALLS", "2000"))
        sb_60000 = build_rv64(luma, root, "sb_60000", SB_HELPER.replace("CALLS", "60000"))
        set_2000 = build_rv64(luma, root, "set_2000", SET_HELPER.replace("CALLS", "2000"))
        set_8000 = build_rv64(luma, root, "set_8000", SET_HELPER.replace("CALLS", "8000"))
        own_dbg = build_rv64(luma, root, "own_dbg", OWNERSHIP, release=False)
        own_rel = build_rv64(luma, root, "own_rel", OWNERSHIP, release=True)
        for name, src in (("rej_sw", REJECT_BYREF_SWITCH), ("rej_try", REJECT_BYREF_TRY)):
            p = root / f"{name}.lm"
            p.write_text(src)
            r = subprocess.run([luma, "build", "--target", "riscv64", str(p), "-o", str(root / name)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
            assert r.returncode != 0 and b"E0501" in r.stderr, (name, r.returncode, r.stderr)

        if not runner:
            print("riscv64 build-only OK (qemu-riscv64 not installed)")
            return

        # Keep guest virtual address space bounded well below 300 MiB.
        qcmd = [runner, "-s", "1M", "-R", "64M"]

        out_2k, rss_2k = run_measured([*qcmd, str(rv_2000)])
        assert out_2k == "2000000", out_2k
        out_8k, rss_8k = run_measured([*qcmd, str(rv_8000)])
        assert out_8k == "8000000", out_8k
        assert rss_8k - rss_2k < 8192, (rss_2k, rss_8k)

        out_full, rss_full = run_measured([*qcmd, str(rv_full)])
        assert out_full == "80000000", out_full
        out_loop, rss_loop = run_measured([*qcmd, str(rv_loop)])
        assert out_loop == "80000000", out_loop

        out_sb2k, rss_sb2k = run_measured([*qcmd, str(sb_2000)])
        assert out_sb2k == "4000000", out_sb2k
        out_sb60k, rss_sb60k = run_measured([*qcmd, str(sb_60000)])
        assert out_sb60k == "120000000", out_sb60k
        assert rss_sb60k - rss_sb2k < 8192, (rss_sb2k, rss_sb60k)

        out_set2k, rss_set2k = run_measured([*qcmd, str(set_2000)])
        assert out_set2k == "512000", out_set2k
        out_set8k, rss_set8k = run_measured([*qcmd, str(set_8000)])
        assert out_set8k == "2048000", out_set8k
        assert rss_set8k - rss_set2k < 8192, (rss_set2k, rss_set8k)

        out_dbg, _ = run_measured([*qcmd, str(own_dbg)])
        assert out_dbg == "PASS", out_dbg
        out_rel, _ = run_measured([*qcmd, str(own_rel)])
        assert out_rel == "PASS", out_rel

        print(f"riscv64 collections OK (Vec 2k={rss_2k}KiB 8k={rss_8k}KiB full={rss_full}KiB "
              f"loop={rss_loop}KiB SB 2k={rss_sb2k}KiB 60k={rss_sb60k}KiB "
              f"Set 2k={rss_set2k}KiB 8k={rss_set8k}KiB)")


if __name__ == "__main__":
    main()
