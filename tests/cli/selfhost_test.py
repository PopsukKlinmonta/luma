#!/usr/bin/env python3
"""Compare the native self-hosted compiler with the full compiler on this machine."""
import argparse
import os
import platform
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SUFFIX = ".exe" if os.name == "nt" else ""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dist", type=Path, help="reuse the results of make dist-compilers")
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    args = parser.parse_args()
    luma = args.luma.resolve()
    system = {"linux": "linux", "darwin": "macos", "win32": "windows"}.get(sys.platform)
    machine = platform.machine().lower()
    arch = {"aarch64": "arm64", "amd64": "x86_64"}.get(machine, machine)
    if not system or arch not in ("arm64", "x86_64"):
        parser.error(f"unsupported compiler host: {sys.platform}/{machine}")
    host = f"{system}-{arch}"

    with tempfile.TemporaryDirectory() as td:
        tdp = Path(td)
        dist = args.dist.resolve() if args.dist else tdp / "dist"
        if not args.dist:
            subprocess.run(["bash", "tools/build_dist_compilers.sh"], cwd=ROOT,
                           env=dict(os.environ, LUMA=luma.as_posix(), DIST=dist.as_posix()),
                           check=True, timeout=90, stdout=subprocess.DEVNULL)
        selfhost = dist / ("luma-" + host + SUFFIX)
        version = (ROOT / "VERSION").read_text().strip()
        v = subprocess.check_output([selfhost, "--version"], text=True, timeout=10).strip()
        assert v == f"luma {version} ({host}, native self-hosted)", v
        print(f"[PASS] selfhost --version: {v}")

        if host == "linux-x86_64":
            import resource

            # Catch both a wrong Vec stride and a retry with the 512 MiB
            # arena. The compiler sources should fit the medium tier.
            def limit_address_space():
                _, hard = resource.getrlimit(resource.RLIMIT_AS)
                limit = 128 * 1024 * 1024
                if hard != resource.RLIM_INFINITY:
                    limit = min(limit, hard)
                resource.setrlimit(resource.RLIMIT_AS, (limit, hard))

            sample = tdp / "arena.lm"
            sample.write_text("function main() { println(42); }")
            result = subprocess.run([selfhost, sample], cwd=tdp, capture_output=True,
                                    timeout=15, preexec_fn=limit_address_space)
            assert (result.returncode, result.stdout) == (0, b"42\n"), result
            rebuilt = tdp / "rebuilt"
            subprocess.run([selfhost, "build", "--release", "main.lm", "-o", rebuilt],
                           cwd=ROOT / "compiler_selfhost/src", check=True, timeout=30,
                           preexec_fn=limit_address_space, stdout=subprocess.DEVNULL)
            assert subprocess.check_output([rebuilt, "--version"], text=True, timeout=10).strip() == v
            print("[PASS] direct execution and self-build within 128 MiB of virtual address space")

        # 1. Compute program: recursion (fib), nested loops (nest), primes, arithmetic, arrays, structs, bitwise
        prog_ok = r"""
struct Pair {
    a: i64,
    b: i64,
}

function fib(n: i64): i64 {
    if (n < 2) { return n; }
    return fib(n - 1) + fib(n - 2);
}

function nest(seed: i64): i64 {
    let s = seed;
    for (let i: i64 = 0; i < 256; i = i + 1) {
        for (let j: i64 = 0; j < 256; j = j + 1) {
            s = (s * 33 + (i ^ j)) & 16777215;
        }
    }
    return s;
}

function countPrimes(lim: i64): i64 {
    let s: i64 = 0;
    for (let x: i64 = 2; x < lim; x = x + 1) {
        let d: i64 = 2;
        while (d * d <= x) {
            if (x % d == 0) { break; }
            d = d + 1;
        }
        if (d * d > x) { s = s + x; }
    }
    return s;
}

function sumArr(): i64 {
    let arr: i64[16] = [0; 16];
    for (let i: i64 = 0; i < 16; i = i + 1) {
        arr[i] = i * 3 + 1;
    }
    let acc: i64 = 0;
    for (let i: i64 = 0; i < 16; i = i + 1) {
        acc = acc + arr[i];
    }
    return acc;
}

function main() {
    let p = Pair { a: 17, b: 25 };
    println(p.a + p.b);
    println(fib(20));
    println(nest(1));
    println(countPrimes(1000));
    println(sumArr());
}
"""
        prog_bad = prog_ok + "\nfunction broken(): i64 { let x: i64 = \"not_an_int\"; return x; }\n"
        src_ok = tdp / "ok.lm"
        src_bad = tdp / "bad.lm"
        src_ok.write_text(prog_ok)
        src_bad.write_text(prog_bad)

        # 2. Cold check (valid + invalid)
        r_ok = subprocess.run([selfhost, "check", src_ok], capture_output=True, text=True, timeout=15)
        assert r_ok.returncode == 0 and "OK:" in r_ok.stdout, (r_ok.returncode, r_ok.stdout, r_ok.stderr)
        r_bad = subprocess.run([selfhost, "check", src_bad], capture_output=True, text=True, timeout=15)
        assert r_bad.returncode == 1 and "error[E0401]" in r_bad.stdout, r_bad
        print("[PASS] selfhost check (valid + type-error rejection)")

        # 3. Bounded persistent --batch check
        cycles = 20
        t0 = time.perf_counter()
        batch = subprocess.run([selfhost, "check", "--batch"], input="bad.lm\nok.lm\n" * cycles,
                               cwd=tdp, capture_output=True, text=True, check=True, timeout=20)
        batch_cycle_ms = (time.perf_counter() - t0) * 1000 / cycles
        statuses = [line for line in batch.stdout.splitlines() if line in ("OK", "ERR")]
        assert statuses == ["ERR", "OK"] * cycles, batch
        assert batch.stdout.count("error[E0401]") == cycles, batch
        print(f"[PASS] selfhost check --batch ({cycles} error+fix cycles: {batch_cycle_ms:.3f} ms/cycle)")

        # 4. Build with selfhost vs full build/luma and compare outputs
        sh_bin = tdp / ("app_selfhost" + SUFFIX)
        asm_bin = tdp / ("app_asm" + SUFFIX)
        subprocess.run([selfhost, "build", src_ok, "-o", sh_bin], check=True,
                       stdout=subprocess.DEVNULL, timeout=15)
        subprocess.run([luma, "build", "--release", "--single-core", src_ok, "-o", asm_bin],
                       check=True, stdout=subprocess.DEVNULL, timeout=15)
        out_sh = subprocess.check_output([sh_bin], text=True, timeout=5)
        out_asm = subprocess.check_output([asm_bin], text=True, timeout=5)
        assert out_sh == out_asm == "42\n6765\n10977281\n76127\n376\n", (out_sh, out_asm)
        print(f"[PASS] {host}: both programs printed {out_sh.splitlines()}")

        # 5. UTF-8 BOM at byte 0 builds cleanly in both compilers (#689)
        src_bom = tdp / "bom.lm"
        src_bom.write_bytes(b"\xef\xbb\xbf" + b"function main() { println(7); }\n")
        sh_bom = tdp / ("bom_sh" + SUFFIX)
        asm_bom = tdp / ("bom_asm" + SUFFIX)
        subprocess.run([selfhost, "build", src_bom, "-o", sh_bom], check=True,
                       stdout=subprocess.DEVNULL, timeout=15)
        subprocess.run([luma, "build", src_bom, "-o", asm_bom], check=True,
                       stdout=subprocess.DEVNULL, timeout=15)
        assert subprocess.check_output([sh_bom], text=True, timeout=5) == "7\n"
        assert subprocess.check_output([asm_bom], text=True, timeout=5) == "7\n"
        print("[PASS] #689 UTF-8 BOM source builds cleanly in both compilers")


if __name__ == "__main__":
    main()
