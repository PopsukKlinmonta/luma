#!/usr/bin/env python3
"""Cross-platform example compiler & runtime verifier (Linux, macOS, Windows).

Compiles every runnable Luma example using the full pure-ASM compiler (checking
`luma check`, `luma build` + executing the built native binary, and direct
`luma <file.lm>` run mode), and verifies exact expected stdout + exit code 0.
Also build-verifies interactive/bare-metal examples so they never regress.
"""

import argparse
import os
import platform
import subprocess
import sys
import tempfile


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IS_WIN = platform.system() == "Windows"


def norm_lines(raw: bytes) -> str:
    return raw.decode("utf-8", errors="replace").replace("\r\n", "\n")


RUNNABLE_EXAMPLES = [
    (
        "examples/scripts/hello.lm",
        "Hello from Luma (pure-ASM compiler)!\nAnswer = 42\n",
    ),
    (
        "examples/scripts/fib.lm",
        "fib(10) = 55\nsum(1..100) = 5050\n",
    ),
    (
        "examples/scripts/loops.lm",
        "sum(0..10) = 45\nsumOdd(1..=9) = 25\nnested(3x4) = 12\nevensSkip4 = 16\n",
    ),
    (
        "examples/scripts/safety_demo.lm",
        "Safe computation result = 42\nUnsafe address inspected inside unsafe block = 4096\n",
    ),
    (
        "examples/scripts/sort.lm",
        "0 1 2 3 4 5 6 7 8 9 \ntrue\nfalse\ntrue\nmin = 16\nmax = 99992\n",
    ),
    (
        "examples/scripts/print_and_escapes.lm",
        'Hello, Luma!\ncol1\tcol2\tcol3\nquote=" backslash=\\ hex=ABC\nesc_len=4\nmix: 42 true 3.5\n',
    ),
    (
        "examples/scripts/collections_and_strings.lm",
        "\n".join([
            "dist2=25",
            "areas=42,25",
            "clean=hello, LUMA world!",
            "flags=true:true",
            "joined=ONE-TWO-THREE",
            "vec_sum=55 len=5",
            "map=35 has_bob=true",
            "set_len=2",
            "div_ok=42",
            "div_err=division by zero",
        ]) + "\n",
    ),
    (
        "examples/scripts/fs_os_demo.lm",
        "\n".join([
            "isdir=true",
            "read=hello luma fs size=13",
            "list=3:7",
            "cleaned=true",
            "pid_ok=true",
            "cwd_ok=true",
            "sleep_ok=true",
            "exec_rc=0",
            "exec_out=LUMA_EXEC_OK",
        ]) + "\n",
    ),
    (
        "examples/scripts/net_http_loopback.lm",
        "inc_ok=true\nhtml_ok=true\ncount=1\n",
    ),
    (
        "examples/net_tcp_udp_test.lm",
        "PING_TCP_LUMA\ntrue\nPONG_TCP_LUMA\ntrue\nHELLO_UDP_LUMA\ntrue\n40\n",
    ),
    (
        "examples/modules/src/main.lm",
        "false\ntrue\n93\n13\n9\n",
    ),
]

BUILD_ONLY_EXAMPLES = [
    ("examples/web_gui_counter/main.lm", None),
    ("examples/net_http_server.lm", None),
    ("examples/mbr_boot/src/main.lm", "mbr"),
    ("examples/uefi_hello/src/main.lm", "uefi"),
    ("examples/uefi_hello/src/main.lm", "uefi-arm64"),
]


def run_cmd(cmd, cwd=None, timeout=30):
    proc = subprocess.run(
        cmd,
        cwd=cwd or ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )
    return proc.returncode, proc.stdout, proc.stderr


def fail_msg(msg: str):
    print(msg, flush=True)
    if os.environ.get("GITHUB_ACTIONS") == "true":
        one_line = " | ".join(line.strip() for line in msg.splitlines() if line.strip())
        print(f"::error::{one_line}", flush=True)


def main():
    ap = argparse.ArgumentParser(description="Compile and run Luma examples with the full compiler.")
    default_luma = os.path.join(ROOT, "build", "luma.exe" if IS_WIN else "luma")
    ap.add_argument("--luma", default=default_luma, help="Path to full luma compiler binary")
    ap.add_argument("--target", default=None, help="Optional --target override for luma build")
    ap.add_argument("--skip-direct", action="store_true", help="Skip direct `luma <file.lm>` run check")
    args = ap.parse_args()

    luma = os.path.abspath(args.luma)
    if not os.path.isfile(luma):
        fail_msg(f"[FAIL] compiler not found: {luma}")
        sys.exit(1)

    rc, out, err = run_cmd([luma, "--version"])
    if rc != 0:
        fail_msg(f"[FAIL] --version rc={rc} err={err.decode(errors='replace')}")
        sys.exit(1)
    print(f"Compiler: {norm_lines(out).strip()} ({platform.system()} {platform.machine()})", flush=True)

    passed = 0
    failed = 0

    with tempfile.TemporaryDirectory(prefix="luma_examples_") as tmpdir:
        for idx, (rel_path, expected) in enumerate(RUNNABLE_EXAMPLES):
            src = os.path.join(ROOT, rel_path)
            exe_ext = ".exe" if IS_WIN else ""
            out_bin = os.path.join(tmpdir, f"ex_{idx}{exe_ext}")

            # 1. luma check
            rc, co, ce = run_cmd([luma, "check", src])
            if rc != 0:
                fail_msg(f"[FAIL] check {rel_path}: rc={rc} stdout={norm_lines(co)!r} stderr={norm_lines(ce)!r}")
                failed += 1
                continue

            # 2. luma build -> execute native binary
            build_cmd = [luma, "build"]
            if args.target:
                build_cmd += ["--target", args.target]
            build_cmd += [src, "-o", out_bin]
            rc, bo, be = run_cmd(build_cmd)
            if rc != 0:
                fail_msg(f"[FAIL] build {rel_path}: rc={rc} stdout={norm_lines(bo)!r} stderr={norm_lines(be)!r}")
                failed += 1
                continue

            rc, ro, re_ = run_cmd([out_bin], cwd=tmpdir)
            got = norm_lines(ro)
            if rc != 0 or got != expected:
                fail_msg(
                    f"[FAIL] run {rel_path}: rc={rc:#x} ({rc}) "
                    f"expected={expected!r} got={got!r} stderr={norm_lines(re_)!r}"
                )
                failed += 1
                continue

            # 3. Direct run mode: `luma <file.lm>` (when no --target override)
            if not args.skip_direct and not args.target:
                rc, do, de = run_cmd([luma, src], cwd=tmpdir)
                dgot = norm_lines(do)
                if rc != 0 or dgot != expected:
                    fail_msg(
                        f"[FAIL] direct {rel_path}: rc={rc:#x} ({rc}) "
                        f"expected={expected!r} got={dgot!r} stderr={norm_lines(de)!r}"
                    )
                    failed += 1
                    continue

            size = os.path.getsize(out_bin)
            print(f"[PASS] {rel_path} ({size} bytes)", flush=True)
            passed += 1

        # 4. Build-verify interactive & bare-metal examples
        for idx, (rel_path, target) in enumerate(BUILD_ONLY_EXAMPLES):
            src = os.path.join(ROOT, rel_path)
            ext = ".bin" if target == "mbr" else (".efi" if target and target.startswith("uefi") else (".exe" if IS_WIN else ""))
            out_bin = os.path.join(tmpdir, f"build_only_{idx}{ext}")
            cmd = [luma, "build"]
            t = target or args.target
            if t:
                cmd += ["--target", t]
            cmd += [src, "-o", out_bin]
            rc, bo, be = run_cmd(cmd)
            if rc != 0 or not os.path.isfile(out_bin):
                fail_msg(f"[FAIL] build-only {rel_path} (target={t or 'host'}): rc={rc} stderr={norm_lines(be)!r}")
                failed += 1
                continue
            size = os.path.getsize(out_bin)
            if target == "mbr" and size != 512:
                fail_msg(f"[FAIL] MBR size expected 512, got {size}")
                failed += 1
                continue
            print(f"[PASS] build {rel_path} (target={t or 'host'}, {size} bytes)", flush=True)
            passed += 1

    print(f"\nExamples summary: {passed} passed, {failed} failed", flush=True)
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()
