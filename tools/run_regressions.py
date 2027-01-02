#!/usr/bin/env python3
"""Run the same optimizer and runtime cases on each desktop OS."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SUFFIX = ".exe" if os.name == "nt" else ""
PROGRAMS = ("string_lifetime", "string_scan", "reduction_order", "float_struct", "math",
            "large_fixed_arrays", "radix_sort", "net_strings", "slice_fold", "mask_width",
            "index_updates", "range_folds", "checked_loops", "ascii_case", "vec_append",
            "vec_sum", "vec_slice_args", "opt_edge_cases", "str_reclaim", "optional_length",
            "borrowed_containers", "rand_reduction", "unsigned_math", "short_circuit",
            "expression_calls", "float_expressions", "contextual_names", "inline_alias",
            "template_strings", "struct_methods", "generics", "generics_cross_file", "functional",
            "vec_opt_agg", "memory_intrinsics", "frame_copy", "shift_assign", "frame_operands",
            "signed_constants", "mut_struct_fields", "nested_structs", "early_continue",
            "string_mutation", "string_rewind", "slice_range_guards", "str_range_copy",
            "str_range_equal", "trial_division", "ifconv2", "remainder_loop", "mul_bound",
            "u64_u8_ops", "loop_ranges", "par_stress", "loop_opt_matchers",
            "arm64_f64_peel", "arm64_fast_paths", "arm64_loop_near_misses",
            "vec_sum_inclusive", "int_types", "issue_636")
TRAPS = ("string_rebind", "overflow_parallel_prefix", "overflow_mod_prefix",
         "index_mask_large", "index_mask_mut", "overflow_mask", "overflow_nested_range",
         "index_scatter", "index_counter", "index_dot", "index_reverse", "index_wide_store",
          "overflow_counter", "overflow_fold", "overflow_fold_add", "overflow_rand_sum",
         "index_local_string", "index_string_range", "index_string_alias",
         "index_string_rewind", "index_string_saved_len", "index_byte_continue", "overflow_spilled_count",
         "index_slice_offset", "index_slice_inclusive", "index_slice_other", "index_slice_counter",
         "index_str_range_copy", "index_str_range_end", "index_str_range_equal",
         "index_vec_rhs", "index_vec_slice", "overflow_shift_product", "overflow_decimal", "overflow_adjusted_rhs",
         "index_vec_sum", "index_vec_store", "overflow_vec_sum", "overflow_vec_sum32", "overflow_vec_append",
         "overflow_sum_i64", "overflow_sum_prefix", "overflow_sum_tail",
         "overflow_sum_u64", "overflow_sum_short_u64",
         "overflow_horner_elem", "overflow_delim_dec",
         "overflow_signed_dec_add", "overflow_signed_dec_sub", "overflow_signed_dec_mul",
         "overflow_dowhile_entry", "index_mem_alias", "index_mem_copy", "index_mem_value",
         "overflow_mem_add", "overflow_mem_address", "overflow_mem_value", "shift_assign_range",
         "index_str_hash_oob", "index_vec_horner_oob", "index_slice_horner_oob", "index_cond_swap_oob",
         "index_zerofill", "overflow_fib93",
         "overflow_frame_product", "overflow_wide_multiplier", "shift_multiplier_range",
         "inline_argument", "inline_order", "overflow_collatz_u8", "overflow_neg_literal")


def check_new_project(luma, root):
    def run(cwd, *cmd):
        return subprocess.check_output(cmd, cwd=cwd, text=True, encoding="utf-8", timeout=30)

    run(root, luma, "new", "demo")
    project = root / "demo"
    expected = "Hello from Luma!\n42\n"
    run(project, luma, "check")
    for profile in ("debug", "release"):
        flags = ["--release"] if profile == "release" else []
        run(project, luma, "build", *flags)
        exe = project / "build" / profile / ("demo" + SUFFIX)
        if run(project, exe) != expected:
            raise SystemExit(f"New {profile} executable failed: {exe}")
    if run(project, luma, "run") != expected:
        raise SystemExit("luma run failed in a new project")
    tests = run(project, luma, "test")
    if "test_basic ... ok" not in tests or "1 passed; 0 failed" not in tests:
        raise SystemExit(f"luma test missed the generated test: {tests!r}")
    run(project, luma, "build", "src/main.lm")
    standalone = project / ("a.exe" if SUFFIX else "a.out")
    if run(project, standalone) != expected:
        raise SystemExit("Standalone build failed")


def check_formatter(luma, root):
    # A writer closing its pipe is normal EOF on both Windows and Unix.
    # Pure CRLF inputs preserve CRLF (#579); mixed CRLF/LF inputs normalize to LF.
    raw = b"let x=1;x<<=2;x|=3;\r\n"
    expected = b"let x = 1; x <<= 2; x |= 3;\r\n"
    if subprocess.check_output([luma, "fmt", "--stdin"], input=raw, timeout=15) != expected:
        raise SystemExit("Piped formatter input failed")
    mixed = b"let x=1;\r\nx<<=2;x|=3;\n"
    mixed_expected = b"let x = 1;\nx <<= 2; x |= 3;\n"
    if subprocess.check_output([luma, "fmt", "--stdin"], input=mixed, timeout=15) != mixed_expected:
        raise SystemExit("Mixed CRLF/LF formatter normalization failed")
    path = root / "format input.lm"
    path.write_bytes(raw)
    output = subprocess.check_output([luma, "fmt", path, "--stdout"], timeout=15)
    if output != expected or path.read_bytes() != raw:
        raise SystemExit("Trailing --stdout produced wrong output or rewrote its input")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    parser.add_argument("--target")
    parser.add_argument("--runner", help="Optional wrapper command for running compiled binaries")
    args = parser.parse_args()
    build = [str(args.luma.resolve()), "build"]
    if args.target:
        build.extend(["--target", args.target])
    runner = [args.runner] if args.runner else []
    passed = 0
    with tempfile.TemporaryDirectory(prefix="luma_regressions_") as tmp:
        if not args.target and not args.runner:
            if sys.platform in ("win32", "darwin"):
                subprocess.run([sys.executable, ROOT / "tests/cli/build_safety.py", build[0]],
                               check=True, timeout=90)
                passed += 1
                print("PASS build output aliases")
                subprocess.run([sys.executable, ROOT / "tests/cli/packages.py", build[0]],
                               check=True, timeout=90)
                passed += 1
                print("PASS local package workflow")
                subprocess.run([sys.executable, ROOT / "tests/cli/git_packages.py", build[0]],
                               check=True, timeout=120)
                passed += 1
                print("PASS Git package workflow")
                for test in ("lsp_test", "lsp_completion_test", "script_args", "scripts", "http_template",
                             "defer", "default_arguments", "array_returns"):
                    subprocess.run([sys.executable, "-B", ROOT / f"tests/cli/{test}.py", build[0]],
                                   check=True, timeout=60)
                    passed += 1
                    print("PASS", test)
                if sys.platform == "darwin":
                    for test in ("prod_tls_test", "large_frames", "optimizer_tables",
                                 "checked_loops", "stdlib_ext", "arm64_loop_shapes"):
                        subprocess.run([sys.executable, "-B", ROOT / f"tests/cli/{test}.py", build[0]],
                                       check=True, timeout=120)
                        passed += 1
                        print("PASS", test)
                subprocess.run([sys.executable, ROOT / "tests/net/readable.py", build[0]],
                               check=True, timeout=60)
                passed += 1
                for project in ("healthcheck", "logwatch"):
                    subprocess.run([sys.executable, ROOT / f"examples/{project}/tests/integration.py",
                                    "--luma", build[0]], check=True, timeout=120)
                    passed += 1
            check_new_project(build[0], Path(tmp))
            passed += 1
            print("PASS new project, native builds, run and test discovery")
            subprocess.run([sys.executable, ROOT / "tests/cli/manifest.py", build[0]],
                           check=True, timeout=90)
            passed += 1
            print("PASS luma.toml manifest errors, warnings, cross-target names and incomplete luma new")
            check_formatter(build[0], Path(tmp))
            passed += 1
            print("PASS formatter pipes and read-only output")

        if sys.platform == "darwin" and args.target in (None, "macos-x86_64", "macos-arm64"):
            subprocess.run([sys.executable, "-B", ROOT / "tests/net/http_workers.py",
                            build[0], *build[2:]], check=True, timeout=60)
            passed += 1
            print("PASS fork parent and child results")

        if args.target == "macos-x86_64":
            subprocess.run([sys.executable, ROOT / "tests/net/readable.py", build[0],
                            "--target", args.target], check=True, timeout=60)
            passed += 1

        # A final partial line must be returned once, followed by EOF.
        source = Path(tmp) / "stdin.lm"
        source.write_text('import * as fs from "fs";\n'
                          'while (true) { const line = fs.readLine(); '
                          'if (line == null) { break; } println(line); }\n'
                          'println("done");\n', encoding="utf-8")
        reader = Path(tmp) / ("stdin" + SUFFIX)
        subprocess.run([*build, source, "-o", reader], cwd=tmp, check=True,
                       stdout=subprocess.DEVNULL, timeout=30)
        for data in (b"", b"\n", b"one\r\nlast", b"two\n", b"x" * 5000):
            output = subprocess.check_output([*runner, reader], input=data, cwd=tmp, timeout=15)
            assert output.splitlines() == [*data.splitlines(), b"done"], output[:100]
        print("PASS stdin EOF and final partial lines")
        passed += 1

        if args.target == "windows-x86_64" or (not args.target and SUFFIX == ".exe"):
            for flags in ([], ["--release"]):
                exe = Path(tmp) / "windows.exe"
                subprocess.run([*build, *flags, ROOT / "tests/ffi/windows.lm", "-o", exe],
                               check=True, stdout=subprocess.DEVNULL, timeout=30)
                output = subprocess.check_output([*runner, exe], cwd=tmp, text=True, timeout=30)
                if output != "Windows ABI OK\n":
                    raise SystemExit(f"Windows ABI failed: {output!r}")
                passed += 1
                subprocess.run([*build, *flags, ROOT / "tests/fs/unicode_paths.lm", "-o", exe],
                               check=True, stdout=subprocess.DEVNULL, timeout=30)
                output = subprocess.check_output([*runner, exe], cwd=tmp, timeout=30)
                if output.splitlines() != [b"ok"]:
                    raise SystemExit(f"Windows Unicode filesystem failed: {output!r}")
                passed += 1
            print("PASS Windows DLL imports, mixed scalar calls and Unicode filesystem paths")

        # Exercise quoted UTF-8 paths through the compiler, module loader and
        # output writer. Keep the executable suffix of the machine running it.
        project = Path(tmp) / "ลูมา Ω 😀"
        project.mkdir()
        (project / "ค่า.lm").write_text("export function value(): i64 { return 42; }\n",
                                         encoding="utf-8")
        src = project / "main file.lm"
        src.write_text('import { value } from "./ค่า.lm";\n'
                       'function main() { println(value()); }\n', encoding="utf-8")
        exe = project / ("hello 😀" + SUFFIX)
        subprocess.run([*build, str(src), "-o", str(exe)], check=True,
                       stdout=subprocess.DEVNULL, timeout=30)
        output = subprocess.check_output([*runner, str(exe)], cwd=project, timeout=30)
        if output.replace(b"\r\n", b"\n") != b"42\n":
            raise SystemExit(f"Unicode project failed: {output!r}")
        passed += 1
        print("PASS Unicode and space-containing project paths")

        # Linux also runs these in tests/fs/run.sh with POSIX-specific checks.
        if args.target in ("windows-x86_64", "macos-x86_64") or (not args.target and SUFFIX):
            fixtures = ROOT / "tests" / "fs"
            (Path(tmp) / "large").write_bytes(b"a" * 61440)
            (Path(tmp) / "second").write_bytes(b"b" * 61440)
            expected = (fixtures / "file_io.out").read_text(encoding="utf-8")
            for name, want in (("file_io", expected), ("local_reads", "")):
                exe = Path(tmp) / (name + SUFFIX)
                subprocess.run([*build, "--release", fixtures / (name + ".lm"), "-o", exe],
                               check=True, stdout=subprocess.DEVNULL, timeout=30)
                output = subprocess.check_output([*runner, exe], cwd=tmp, text=True,
                                                 encoding="utf-8", timeout=60)
                if output != want:
                    raise SystemExit(f"FAILED {name}: expected {want!r}, got {output!r}")
                passed += 1
                print(f"PASS {name}")

        for name in PROGRAMS + TRAPS:
            trap = name in TRAPS
            # Explicit arena marks and encoding calls belong to the full compiler.
            folder = "runtime" if trap else "run"
            if name in ("string_rewind", "index_string_rewind"):
                folder = "fs/rewind"
            elif name == "vec_sum_inclusive":
                folder = "run/arm64"
            src = ROOT / "tests" / folder / (name + ".lm")
            for release in (False, True):
                flags = ["--release"] if release else []
                for mode in ([], ["--single-core"]):
                    exe = Path(tmp) / (str(passed) + SUFFIX)
                    # Match the basenames in the source location assertions on every OS.
                    cmd = [*build, *flags, *mode, src.name, "-o", str(exe)]
                    subprocess.run(cmd, cwd=src.parent, check=True, stdout=subprocess.DEVNULL, timeout=30)
                    proc = subprocess.run([*runner, str(exe)], cwd=tmp, capture_output=True,
                                          text=True, encoding="utf-8", timeout=30)
                    if trap:
                        prefix = "// expect-release: " if release else "// expect-error: "
                        expected = next(s[len(prefix):] for s in src.read_text().splitlines()
                                        if s.startswith(prefix))
                        ok = proc.returncode == 101 and expected in proc.stdout + proc.stderr
                    else:
                        expected = src.with_suffix(".out").read_text(encoding="utf-8")
                        ok = proc.returncode == 0 and expected == proc.stdout and not proc.stderr
                    if not ok:
                        raise SystemExit(f"FAILED {cmd!r}\nexpected {expected!r}\n"
                                         f"got {proc.returncode} {proc.stdout!r} {proc.stderr!r}")
                    passed += 1
            print(f"PASS {name} (debug and release, default and single-core)")
    print(f"{passed} native runtime checks passed for {args.target or 'host'}")


if __name__ == "__main__":
    main()
