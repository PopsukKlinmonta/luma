"""Run every tests/run pair in debug and release on native ARM64."""

import argparse
from collections import defaultdict
from pathlib import Path
import platform
import re
import struct
import subprocess
import tempfile

RUN = Path(__file__).resolve().parents[1] / "run"

# Pin successes by name so a newly supported program cannot hide a regression.
# Add newly passing fixtures here after verifying both profiles.
REQUIRED = frozenset("""
addr_of affine_range arrays ascii_case binrec binrec_base borrowed_containers bounded_mod
byte_store checked_loops contextual_names div_empty_range divmod_pair early_continue enums_switch
expression_calls float_expressions float_struct floats frame_copy frame_operands functional generics
guard_assignment guard_chains ifconv ifconv2 imports index_updates inline_alias
inplace_ops int_types int_widening integer_bases json_full large_fixed_arrays leaf_three_slices
loop_literal_cases loop_ranges loop_sink loops map_set_str mask_width math math_full
memory_intrinsics mul_bound mul_const_range mut_struct_fields nested_result nested_structs
net_strings operator_precedence opt_edge_cases optional_length optionals_result packed_sum par_deep_stack
par_leaf_regs par_mod_reduce par_nested par_stress radix_sort rand_reduction range_facts
range_folds reduction_order regex_full register_pressure remainder_loop shift_assign
shift_guard short_circuit signed_constants signed_division slice_fold slice_range_guards
socket_wait sort str_length_fold str_range_copy str_range_equal str_reclaim
string_lifetime string_mutation string_records string_scan strings_mut_struct
struct_methods structs tail_calls template_strings trial_division ts_builtins u64_u8_ops
unsigned_math vec_append vec_opt_agg vec_sb vec_sequence vec_slice_args vec_sum
""".split())


def run_pair(compiler, runner, work, source, expected, flags, target="linux-arm64"):
    binary = work / "program"
    binary.unlink(missing_ok=True)
    build = subprocess.run([*compiler, "build", *flags, "--target", target, source, "-o", binary],
                           cwd=work, stdin=subprocess.DEVNULL, capture_output=True, timeout=20)
    if build.returncode:
        log = (build.stdout + build.stderr).decode(errors="replace")
        diagnostic = re.search(r"^error\[E\d+\]: (.+)$", log, re.M)
        if build.returncode == 1 and diagnostic and not binary.exists():
            return diagnostic.group(0)
        raise AssertionError(f"compiler exited {build.returncode} {log[:400]}")

    result = subprocess.run([*runner, binary], cwd=work, stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=10)
    if result.returncode or result.stdout != expected:
        raise AssertionError(f"exit {result.returncode}, stdout {result.stdout[:200]!r}, "
                             f"expected {expected[:200]!r}, stderr {result.stderr[:200]!r}")
    return None


def check_strided_dot(compiler, runner, work, target="linux-arm64"):
    source, binary = work / "dot.lm", work / "dot"
    # Separate fmul and fadd followed by the countdown. Pin selection on
    # both ARM64 backends, including when the test host can run only one.
    ordered = struct.pack("<III", 0x1E610800, 0x1E602842, 0xF1000442)
    other_target = "linux-arm64" if target == "macos-arm64" else "macos-arm64"

    def dot(step, args, *, count=4, first="row * 4 + k", reverse=False):
        left, right = f"a[{first}]", f"b[k * {step} + col]"
        if reverse:
            left, right = right, left
        return f"""
function dot(row: i64, col: i64): i64 {{
    let a = [1.0; 8];
    let b = [0.0; {4 * step}];
    b[{step - 1}] = 9007199254740992.0;
    b[{2 * step - 1}] = 1.0;
    b[{3 * step - 1}] = -9007199254740992.0;
    b[{4 * step - 1}] = 5.0;
    let sum = 0.0;
    for (const k of 0..{count}) {{ sum += {left} * {right}; }}
    return sum as i64;
}}
function main() {{ println(dot({args})); }}
"""

    def run(program, expected, *, eligible=True, error=b"", other=False):
        source.write_text(program)
        for flags in ([], ["--release"]):
            build_target = other_target if other else target
            subprocess.run([*compiler, "build", *flags, "--target", build_target, source, "-o", binary],
                           cwd=work, stdout=subprocess.DEVNULL, check=True, timeout=20)
            assert (ordered in binary.read_bytes()) == (eligible and bool(flags)), (flags, program)
            if not other:
                r = subprocess.run([*runner, binary], cwd=work, capture_output=True, timeout=10)
                assert r.returncode == (101 if error else 0), (r, program)
                assert r.stdout == expected and error in r.stderr, (r, program)

    # Cancellation makes reassociation visible. Strides 31 and 32 fall
    # on either side of the signed post-index displacement limit.
    for step in (1, 3, 31, 32, 8193):
        run(dot(step, f"1, {step - 1}", reverse=step == 32), b"5\n")
    run(dot(32, "1, 31"), b"5\n", other=True)
    # (2^27 + 1)^2 rounds down by one as a double. A fused multiply-add
    # would retain that one. A wrong first row would read a zero.
    rounding = dot(3, "1, 2", count=2).replace("[1.0; 8]", "[0.0; 8]")
    rounding = rounding.replace("9007199254740992.0", "134217729.0")
    run(rounding.replace("let sum = 0.0;", "a[4] = 134217729.0; let sum = -18014398777917440.0;"), b"0\n")
    run(dot(3, "-1, -1", count=0), b"0\n", eligible=False)
    run(dot(3, "1, 2", first="k * 4 + k"), b"", eligible=False, error=b"index out of bounds")
    # The last load may fail even with an in-range first load. Both spans
    # must fall back to the ordinary loop, including for negative offsets.
    for args in ("-1, 0", "1, -1", "2, 0", "1, 3"):
        run(dot(3, args), b"", error=b"index out of bounds")
    run(dot(3, "i64.MAX, -1"), b"", error=b"integer overflow")


def check_frame_access(compiler, runner, work, target="linux-arm64"):
    source = work / "frame.lm"
    # Force spills beyond a large array. A borrowed scalar must remain in
    # memory even when its address and the array address live in registers.
    fields = range(16)
    for size in (490, 16385):
        body = [f"let a = [0; {size}];", *(f"let x{i} = {i};" for i in fields),
                "for (const k of 0..4) {", f"a[{size - 1}] = k;",
                *(f"x{i} += a[{size - 1}];" for i in fields),
                "unsafe { memWrite(addrOf(x0), k); }", "}",
                *(f"println(x{i});" for i in fields)]
        source.write_text("function main() {\n" + "\n".join(body) + "\n}")
        expected = "".join(f"{i + 6 if i else 3}\n" for i in fields).encode()
        for flags in ([], ["--release"]):
            assert run_pair(compiler, runner, work, source, expected, flags, target=target) is None


def check(compiler, runner, work, target="linux-arm64"):
    check_strided_dot(compiler, runner, work, target=target)
    check_frame_access(compiler, runner, work, target=target)
    fixtures = {p.stem: p for p in sorted(RUN.glob("*.out"))}
    failures = [f"{name} missing expected output" for name in sorted(REQUIRED - fixtures.keys())]
    unsupported = defaultdict(list)
    passed = set()
    for name, output in fixtures.items():
        source = output.with_suffix(".lm")
        if not source.is_file():
            failures.append(f"{name} missing source")
            continue
        expected = output.read_bytes()
        rejected = {}
        for profile, flags in (("debug", []), ("release", ["--release"])):
            try:
                reason = run_pair(compiler, runner, work, source, expected, flags, target=target)
            except (AssertionError, subprocess.TimeoutExpired) as exc:
                failures.append(f"{name} {profile} {exc}")
                break
            if reason:
                rejected[profile] = reason
        else:
            if not rejected:
                passed.add(name)
            elif name in REQUIRED or len(rejected) != 2:
                failures.append(f"{name} " + ", ".join(f"{p} {why}" for p, why in rejected.items()))
            else:
                unsupported[" / ".join(dict.fromkeys(rejected.values()))].append(name)

    print(f"{target} matched {len(passed)}/{len(fixtures)} pairs in both debug and release")
    if passed - REQUIRED:
        print("Newly supported", ", ".join(sorted(passed - REQUIRED)))
    for reason, names in sorted(unsupported.items()):
        print(f"Unsupported ({len(names)}) {reason} — {', '.join(names)}")
    if failures:
        raise SystemExit("\n".join(f"FAIL {failure}" for failure in failures))


if __name__ == "__main__":
    default_target = "macos-arm64" if platform.system() == "Darwin" else "linux-arm64"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--target", default=default_target, choices=("linux-arm64", "macos-arm64"),
                        help="ARM64 target to build and run")
    parser.add_argument("--runner", help="optional wrapper command for generated ARM64 programs")
    args = parser.parse_args()
    native = platform.machine().lower() in ("aarch64", "arm64") and (
        (args.target == "linux-arm64" and platform.system() == "Linux")
        or (args.target == "macos-arm64" and platform.system() == "Darwin")
    )
    if not args.runner and not native:
        print(f"SKIP {args.target} execution requires a native {args.target} host")
        raise SystemExit(0)
    command = [args.compiler.resolve()]
    with tempfile.TemporaryDirectory() as tmp:
        check(command, [args.runner] if args.runner else [], Path(tmp), target=args.target)
