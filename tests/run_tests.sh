#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
TMP="$ROOT/tests/.tmp"

# Group filter options (#383): run one or more groups via --only/--group/-g or LUMA_TEST_FILTER.
TEST_GROUPS=(
    core
    mbr
    kernel_ffi
    uefi
    arm64_freebsd_ts
    net_stdlib_fs_os_ffi
    riscv_targets_32bit
    selfhost
    sync_fp
)
TEST_FILTER="${LUMA_TEST_FILTER:-${ONLY:-}}"
LIST_GROUPS=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --only|--group|-g)
            [ "$#" -ge 2 ] || { echo "error: $1 requires a group name or substring" >&2; exit 2; }
            TEST_FILTER="$2"
            shift 2
            ;;
        --only=*|--group=*)
            TEST_FILTER="${1#*=}"
            shift
            ;;
        --list|--list-groups)
            LIST_GROUPS=1
            shift
            ;;
        -h|--help)
            printf "Usage: %s [--only <pattern> | --group <pattern> | -g <pattern> | --list]\n" "$0"
            printf "Groups: %s\n" "${TEST_GROUPS[*]}"
            exit 0
            ;;
        *)
            echo "error: unknown option '$1' (try --help)" >&2
            exit 2
            ;;
    esac
done
if [ "$LIST_GROUPS" -eq 1 ]; then
    printf "%s\n" "${TEST_GROUPS[@]}"
    exit 0
fi

should_run_group() {
    local grp="$1"
    if [ -z "$TEST_FILTER" ]; then
        return 0
    fi
    local gl fl
    gl="$(printf '%s' "$grp" | tr '[:upper:]' '[:lower:]')"
    fl="$(printf '%s' "$TEST_FILTER" | tr '[:upper:]' '[:lower:]')"
    [[ "$gl" == *"$fl"* ]]
}

if [ -n "$TEST_FILTER" ]; then
    matched=0
    for group in "${TEST_GROUPS[@]}"; do
        if should_run_group "$group"; then
            matched=1
            break
        fi
    done
    if [ "$matched" -eq 0 ]; then
        echo "error: no test group matches '$TEST_FILTER' (use --list-groups)" >&2
        exit 2
    fi
fi

rm -rf "$TMP"
mkdir -p "$TMP"

PASS=0
FAIL=0

ok()   { printf "  [PASS] %s\n" "$1"; PASS=$((PASS + 1)); }
fail() { printf "  [FAIL] %s\n" "$1"; FAIL=$((FAIL + 1)); }
skip() { printf "  [SKIP] %s\n" "$1"; }

# Run a command and verify BOTH exit status 0 and exact stdout match (#258).
run_eq() {
    local expected="$1"
    shift
    local out=""
    out="$("$@")" || return 1
    [ "$out" = "$expected" ]
}
run_eq_cmd() {
    local -a cmd1=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
        cmd1+=("$1")
        shift
    done
    shift
    local out1="" out2=""
    out1="$("${cmd1[@]}")" || return 1
    out2="$("$@")" || return 1
    [ "$out1" = "$out2" ]
}

REQUIRE_TOOLS_ARGS=()
if [ "${CI:-}" = "true" ] || [ "${LUMA_REQUIRE_TOOLS:-0}" = "1" ]; then
    REQUIRE_TOOLS_ARGS=(--require-tools)
fi

printf "Running Luma compiler tests\n\n"
SECONDS=0

if should_run_group "core"; then
# 1. Compiler binary must be static with no dynamic dependencies
if readelf -d "$LUMA" 2>&1 | grep -q "There is no dynamic section"; then
    ok "Linux compiler has no dynamic dependencies"
else
    fail "Compiler binary has unexpected dynamic dependencies"
fi

# 2. Version & multi-core detection (version must come from the VERSION file)
VER_OUT="$("$LUMA" --version)"
VER_FILE="$(tr -d '[:space:]' < "$ROOT/VERSION")"
if echo "$VER_OUT" | grep -qE "^luma $VER_FILE \(([0-9a-f]{7} )?[0-9]{4}-[0-9]{2}-[0-9]{2}\)$"; then
    ok "luma --version matches VERSION ($VER_FILE)"
else
    fail "luma --version unexpected output: $VER_OUT (VERSION=$VER_FILE)"
fi
VV_OUT="$("$LUMA" -vV)"
if echo "$VV_OUT" | grep -q "^edition: " && echo "$VV_OUT" | grep -q "^cpus: [1-9]" \
    && "$LUMA" version | grep -q "^luma version $VER_FILE "; then
    ok "luma -vV and luma version report edition, host and CPU count"
else
    fail "luma -vV / luma version unexpected output: $VV_OUT"
fi
NOARG_RC=0; "$LUMA" >/dev/null 2>&1 || NOARG_RC=$?
HELP_RC=0; HELP_OUT="$("$LUMA" help build)" || HELP_RC=$?
if [ "$NOARG_RC" -eq 2 ] && [ "$HELP_RC" -eq 0 ] && echo "$HELP_OUT" | grep -q "^Usage: luma build"; then
    ok "luma shows build help and exits with status 2 when run without arguments"
else
    fail "CLI usage handling (no-arg rc=$NOARG_RC, help rc=$HELP_RC)"
fi
HELLO="$ROOT/examples/scripts/hello.lm"
CLI_BAD=""
for args in "--bogus" "--release --single-core" "--target nope" "-o" "$HELLO"; do
    RC=0; "$LUMA" build "$HELLO" "$args" -o "$TMP/cli_bad" >/dev/null 2>&1 || RC=$?
    [ "$RC" -eq 2 ] || CLI_BAD="$CLI_BAD [$args]=rc$RC"
done
RC=0; "$LUMA" build "$HELLO" -o >/dev/null 2>&1 || RC=$?
[ "$RC" -eq 2 ] || CLI_BAD="$CLI_BAD [trailing -o]=rc$RC"
if [ -z "$CLI_BAD" ] && "$LUMA" build --release --single-core "$HELLO" -o "$TMP/cli_ok" >/dev/null; then
    ok "CLI rejects unknown flags, missing values, unknown targets and a second input file"
else
    fail "CLI flag validation:$CLI_BAD"
fi

if python3 "$ROOT/tests/cli/busy_output.py" "$LUMA"; then
    ok "A rebuild retries a briefly busy executable and preserves a running program"
else
    fail "Rebuilding a busy executable"
fi
if python3 "$ROOT/tests/regressions/rebuild_after_run.py" "$LUMA"; then
    ok "A rebuilt program runs while another process holds the old file"
else
    fail "Running a rebuilt program"
fi
if python3 "$ROOT/tests/cli/bytes_ops.py" "$LUMA"; then
    ok "Byte operations and SHA-1 are right at every length"
else
    fail "Byte operations or SHA-1"
fi
if python3 "$ROOT/tests/cli/entry_guard.py" "$LUMA"; then
    ok "Recursive base cases are right for every comparison and type"
else
    fail "Recursive base cases"
fi
if python3 "$ROOT/tests/regressions/saved_registers.py" "$LUMA"; then
    ok "Functions keep the register values of their callers"
else
    fail "Register values lost across a call"
fi
if python3 "$ROOT/tests/regressions/boot_sector.py" "$LUMA"; then
    ok "A boot sector prints every line"
else
    fail "Boot sector output"
fi
if python3 "$ROOT/tests/regressions/no_crash.py" "$LUMA"; then
    ok "The compiler never crashes on any target"
else
    fail "Compiler crash on some target"
fi
if python3 "$ROOT/tests/regressions/hidden_calls.py" "$LUMA"; then
    ok "Registers survive string joins and comparisons"
else
    fail "Registers are lost in string joins or comparisons"
fi
if python3 "$ROOT/tests/regressions/new_project.py" "$LUMA"; then
    ok "New projects run on this computer"
else
    fail "New projects do not run on this computer"
fi
if python3 "$ROOT/tests/cli/if_divide.py" "$LUMA"; then
    ok "Divisions in a branch-free if"
else
    fail "Divisions in a branch-free if"
fi
if python3 "$ROOT/tests/regressions/loop_memory.py" "$LUMA"; then
    ok "Loops reuse string memory and keep strings that leave"
else
    fail "Loops keep memory or lose strings"
fi
if python3 "$ROOT/tests/regressions/cross_constants.py" "$LUMA"; then
    ok "Composed loop constants"
else
    fail "Composed loop constants are wrong"
fi
if python3 "$ROOT/tests/regressions/guard_pages.py" "$LUMA"; then
    ok "Library routines stay inside their buffers"
else
    fail "A library routine reads or writes past a buffer"
fi
if python3 "$ROOT/tests/regressions/same_bytes.py" "$LUMA"; then
    ok "Every build gives the same bytes twice"
else
    fail "Every build gives the same bytes twice"
fi
if python3 "$ROOT/tools/pack_texts.py" --check; then
    ok "Packed texts match compiler/texts"
else
    fail "Packed texts match compiler/texts"
fi
if python3 "$ROOT/tests/regressions/translator.py" "$LUMA"; then
    ok "ARM64 translation keeps every statement"
else
    fail "ARM64 translation keeps every statement"
fi

if python3 "$ROOT/tests/regressions/c_calls.py" "$LUMA"; then
    ok "calls between C and Luma (x86-64 System V)"
else
    fail "calls between C and Luma (x86-64 System V)"
fi

if python3 "$ROOT/tests/regressions/cortex_m.py" "$LUMA"; then
    ok "addresses and strings on Cortex-M"
else
    fail "addresses and strings on Cortex-M"
fi

if python3 "$ROOT/tests/regressions/many_files.py" "$LUMA"; then
    ok "programs with hundreds of source files"
else
    fail "programs with hundreds of source files"
fi

if python3 "$ROOT/tests/regressions/libc_digests.py" "$LUMA"; then
    ok "C library digests on each level of x86-64 processor"
else
    fail "C library digests on each level of x86-64 processor"
fi
if python3 "$ROOT/tests/regressions/cpu_features.py" "$LUMA"; then
    ok "Crypto on ARM64 processors without crypto instructions"
else
    fail "Crypto needs instructions that some ARM64 processors lack"
fi
if python3 "$ROOT/tests/cli/digest_lengths.py" "$LUMA"; then
    ok "SHA-1 and Base64 of every length"
else
    fail "SHA-1 or Base64 is wrong for some length"
fi
if python3 "$ROOT/tests/regressions/limits.py" "$LUMA"; then
    ok "Very large and very deep programs run or give a named error"
else
    fail "Very large and very deep programs"
fi
if python3 "$ROOT/tests/fuzz/hostile.py" "$LUMA" --count 2000; then
    ok "Damaged source files never crash or hang the compiler"
else
    fail "Damaged source files crash or hang the compiler"
fi
if python3 "$ROOT/tests/fuzz/programs.py" "$LUMA" --count 400; then
    ok "Random programs give the calculated results in every build mode"
else
    fail "Random programs give wrong results"
fi
if python3 "$ROOT/tests/cli/ext_isolation.py" "$LUMA"; then
    ok "Every crypto, encoding, time, path and network extension works on its own"
else
    fail "Extension operations linked on their own"
fi

# 3. Direct script mode (Python/Node style) — hello.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/hello.lm")"
if echo "$OUT" | grep -q "Hello from Luma" && echo "$OUT" | grep -q "Answer = 42"; then
    ok "luma hello.lm prints the expected output"
else
    fail "Direct script execution mismatch: $OUT"
fi

# 4. Recursion, while loops, arithmetic, functions — fib.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/fib.lm")"
if echo "$OUT" | grep -q "fib(10) = 55" && echo "$OUT" | grep -q "sum(1..100) = 5050"; then
    ok "fib.lm computes Fibonacci numbers and a running sum"
else
    fail "fib.lm mismatch: $OUT"
fi

# 5. Safe + explicit unsafe block + @singleCore — safety_demo.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/safety_demo.lm")"
if echo "$OUT" | grep -q "Safe computation result = 42" && echo "$OUT" | grep -q "4096"; then
    ok "safety_demo.lm runs with an unsafe block and @singleCore"
else
    fail "safety_demo.lm mismatch: $OUT"
fi

# 5b. For loops: safe range `..` / `..=`, classic TS `for`, `++`, `+=`, nested, `break`/`continue`
OUT="$("$LUMA" "$ROOT/examples/scripts/loops.lm")"
if echo "$OUT" | grep -q "sum(0..10) = 45" \
   && echo "$OUT" | grep -q "sumOdd(1..=9) = 25" \
   && echo "$OUT" | grep -q "nested(3x4) = 12" \
   && echo "$OUT" | grep -q "evensSkip4 = 16"; then
    ok "Range and counting loops support nesting, break and continue"
else
    fail "loops.lm mismatch:\n$OUT"
fi

# 5c. A project split into files: `luma run` from the project directory
rm -rf "$TMP/modules_proj"
cp -r "$ROOT/examples/modules" "$TMP/modules_proj"
OUT="$(cd "$TMP/modules_proj" && "$LUMA" run 2>&1 | tr '\n' ' ')"
if [ "$OUT" = "false true 93 13 9 " ]; then
    ok "Module imports work across nested directories"
else
    fail "examples/modules mismatch: [$OUT]"
fi

# 6. CLI --single-core opt-out
OUT="$("$LUMA" build --single-core "$ROOT/examples/scripts/hello.lm" -o "$TMP/hello_sc")"
SIZE="$(stat -c%s "$TMP/hello_sc")"
RUN_OUT="$("$TMP/hello_sc")"
if echo "$OUT" | grep -q "single-core mode" && echo "$RUN_OUT" | grep -q "Answer = 42" && [ "$SIZE" -lt 1024 ]; then
    ok "--single-core builds an ELF64 executable ($SIZE bytes)"
else
    fail "CLI --single-core build failed (size=$SIZE, out=$OUT, run=$RUN_OUT)"
fi

if python3 "$ROOT/tests/cli/ascii_ranges.py" "$LUMA"; then
    ok "Equivalent ASCII ranges keep vectorization and short-circuit semantics"
else
    fail "x86-64 ASCII range checks"
fi

RC=0
ERR_BORROW="$("$LUMA" check "$ROOT/tests/diagnostics/vec_borrow_fail.lm" 2>&1)" || RC=$?
if [ "$RC" -eq 1 ] && [ "$(grep -cF 'error[E0205]:' <<< "$ERR_BORROW")" -eq 4 ] &&
        grep -Fq "defined at: $ROOT/tests/diagnostics/vec_borrow_fail.lm:11:22" <<< "$ERR_BORROW"; then
    ok "A mutable Vec and a slice of the same binding cannot overlap in a call"
else
    fail "Expected four conflicting vector borrows and the parameter declaration: $ERR_BORROW"
fi

if python3 "$ROOT/tests/cli/defer.py" "$LUMA"; then
    ok "Lexical defer on fallthrough, return, loop exits and error propagation"
else
    fail "Deferred cleanup execution or diagnostics"
fi

if python3 "$ROOT/tests/cli/catch_stack.py" "$LUMA"; then
    ok "Nested catches discard pending operands and handle more than 64 error sites"
else
    fail "Catch stack or error branch targets"
fi

if python3 "$ROOT/tests/cli/stdlib_ext.py" "$LUMA"; then
    ok "Standard library hashes, HMAC and byte counts"
else
    fail "Standard library extensions"
fi

if sh "$ROOT/tests/libc_ext/all.sh" "$LUMA"; then
    ok "C library builtins: native, linked, TLS, threads, leaks and libc comparison"
else
    fail "C library builtins"
fi

if as -64 -I "$ROOT" -o "$TMP/rand_initial.o" "$ROOT/tests/cli/rand_initial.s" &&
   ld -nostdlib -static -z noexecstack -o "$TMP/rand_initial" "$TMP/rand_initial.o" &&
   "$TMP/rand_initial"; then
    ok "Auto-seeded x86-64 random reductions preserve their initial accumulator"
else
    fail "Auto-seeded x86-64 random reduction"
fi

if python3 -B "$ROOT/tests/cli/default_arguments.py" "$LUMA"; then
    ok "Default arguments on direct calls, imported functions and methods"
else
    fail "Default arguments"
fi

if python3 "$ROOT/tests/cli/riscv_args.py" "$LUMA"; then
    ok "RISC-V 64 register and stack arguments, including split slices"
else
    fail "RISC-V 64 stack arguments"
fi

if python3 "$ROOT/tests/cli/bench_memory.py"; then
    ok "Benchmark measurements survive missing process memory statistics"
else
    fail "Benchmark memory sampling"
fi

# 7. Cargo-style workflow: luma new, luma build, luma build --release, luma run, luma check
if python3 -B "$ROOT/tests/cli/output_failure.py" "$LUMA"; then
    ok "Failed builds preserve existing files and remove incomplete output"
else
    fail "Build output cleanup"
fi
if python3 -B "$ROOT/tests/cli/arm64_overflow.py" "$LUMA"; then
    ok "ARM64 loop overflow and wrapping behavior"
else
    fail "ARM64 loop overflow or wrapping behavior"
fi
if python3 "$ROOT/tests/cli/build_safety.py" "$LUMA"; then
    ok "build and new preserve existing projects, source files and output aliases"
else
    fail "build output or project creation safety check failed"
fi
if python3 "$ROOT/tests/cli/manifest.py" "$LUMA"; then
    ok "luma.toml manifest errors, warnings, cross-target names and incomplete luma new"
else
    fail "luma.toml manifest validation"
fi
if python3 "$ROOT/tests/cli/packages.py" "$LUMA"; then
    ok "local package installation, scoped imports and manifest protection"
else
    fail "local package workflow"
fi
if python3 "$ROOT/tests/cli/git_packages.py" "$LUMA"; then
    ok "pinned Git packages, locked and offline restores"
else
    fail "Git package workflow"
fi
if python3 "$ROOT/tests/cli/http_template.py" "$LUMA"; then
    ok "Create a local HTTP project offline with a pinned dependency"
else
    fail "HTTP project template"
fi
if python3 "$ROOT/tests/cli/targets.py" "$LUMA" "${REQUIRE_TOOLS_ARGS[@]}"; then
    ok "native linking, library output and test targets"
else
    fail "native linking or target selection"
fi
(
    cd "$TMP"
    "$LUMA" new demo_app >/dev/null
    cd demo_app
    [ -f luma.toml ] && [ -f src/main.lm ] && [ -d libs ] && [ -d tests ] && [ -d build/debug ] && [ -d build/release ]
    "$LUMA" check >/dev/null
    "$LUMA" build >/dev/null
    "$LUMA" build --release >/dev/null
    [ -x build/debug/demo_app ] && [ -x build/release/demo_app ]
    DBG_OUT="$(./build/debug/demo_app)"
    RUN_OUT="$("$LUMA" run)"
    echo "$DBG_OUT" | grep -q "42"
    echo "$RUN_OUT" | grep -q "Hello from Luma!"
) && ok "Cargo-style workflow (new / check / build / build --release / run)" \
  || fail "Cargo-style workflow failed"

# 8. Memory Safety: immutable binding rejection + rich diagnostic fields
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/immut_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0201\]" \
   && echo "$ERR_OUT" | grep -q "caused by:" \
   && echo "$ERR_OUT" | grep -q "defined at:" \
   && echo "$ERR_OUT" | grep -q "used by: function 'main'" \
   && echo "$ERR_OUT" | grep -q "help / what you can do:"; then
    ok "E0201 identifies the reassignment of a constant"
else
    fail "Safety E0201 diagnostic missing required fields:\n$ERR_OUT"
fi

# 9. Memory Safety: unsafe operation outside unsafe block (E0101)
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/unsafe_op_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0101\]" && echo "$ERR_OUT" | grep -q "memory-safe by default"; then
    ok "E0101 rejects memWrite outside an unsafe block"
else
    fail "Safety E0101 (memWrite) failed:\n$ERR_OUT"
fi

# 10. Memory Safety: unsafe let accessed outside unsafe block (E0101)
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/unsafe_var_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0101\]" && echo "$ERR_OUT" | grep -q "defined at:"; then
    ok "E0101 points to the declaration of an unsafe binding"
else
    fail "Safety E0101 (unsafe let) failed:\n$ERR_OUT"
fi

# 11. Type mismatch, undeclared var, arity diagnostics
ERR_OUT="$("$LUMA" check "$ROOT/tests/diagnostics/type_and_undef_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0401\]" \
   && echo "$ERR_OUT" | grep -q "error\[E0301\]" \
   && echo "$ERR_OUT" | grep -q "error\[E0303\]"; then
    ok "Diagnostics E0401 (type), E0301 (undeclared var), E0303 (arity)"
else
    fail "Diagnostics check failed:\n$ERR_OUT"
fi

RC=0
ERR_RETURN="$("$LUMA" check "$ROOT/tests/cli/bare_return_fail.lm" 2>&1)" || RC=$?
if [ "$RC" -eq 1 ] && [ "$(grep -cF 'error[E0401]:' <<< "$ERR_RETURN")" -eq 7 ] &&
        [ "$(grep -cF 'error[' <<< "$ERR_RETURN")" -eq 7 ]; then
    ok "Bare returns require void functions and consistent lambda results"
else
    fail "Unexpected bare return diagnostics: $ERR_RETURN"
fi

# 11b. Safe range for-loop immutability (E0201) & break-outside-loop (E0203)
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/for_immut_fail.lm" 2>&1 || true)"
ERR_BRK="$("$LUMA" check "$ROOT/tests/diagnostics/break_outside_loop_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0201\]" && echo "$ERR_BRK" | grep -q "error\[E0203\]"; then
    ok "For-loop safety E0201 (immutable range var) & E0203 (break outside loop)"
else
    fail "For-loop safety checks failed:\n$ERR_OUT\n$ERR_BRK"
fi

# 11c. Compiler version enforcement (@luma("9.9.9") & luma.toml luma_version -> E0502)
ERR_VER="$("$LUMA" check "$ROOT/tests/diagnostics/version_too_new_fail.lm" 2>&1 || true)"
mkdir -p "$TMP/ver_proj/src"
printf '[package]\nname = "vtest"\nversion = "0.1.0"\nedition = "2026"\nluma_version = "9.9.9"\n' > "$TMP/ver_proj/luma.toml"
printf 'function main() { println(1); }\n' > "$TMP/ver_proj/src/main.lm"
ERR_TOML="$(cd "$TMP/ver_proj" && "$LUMA" build 2>&1 || true)"
if echo "$ERR_VER" | grep -q "error\[E0502\]" && echo "$ERR_TOML" | grep -q "error\[E0502\]"; then
    ok "Compiler version enforcement E0502 (@luma directive & luma.toml luma_version)"
else
    fail "Version enforcement failed:\n$ERR_VER\n$ERR_TOML"
fi

RC=0
ERR_LEN="$("$LUMA" check "$ROOT/tests/diagnostics/optional_length_fail.lm" 2>&1)" || RC=$?
if [ "$RC" -eq 1 ] && echo "$ERR_LEN" | grep -Fq "error[E0401]: cannot call .len() on a possible null string"; then
    ok "Reassigning an optional string invalidates the earlier null check"
else
    fail "Expected an optional string diagnostic after reassignment: $ERR_LEN"
fi

if python3 "$ROOT/tests/cli/editions.py"; then
    ok "Project editions follow compiler releases and preserve 2026 manifests"
else
    fail "Project edition defaults and compatibility"
fi

# 11d. Output must be identical with default multi-core and --single-core
for SRC in "$ROOT"/tests/run/*.lm "$ROOT"/tests/regressions/*.lm; do
    NAME="$(basename "$SRC" .lm)"
    EXPECTED="$(cat "${SRC%.lm}.out")"
    MC_RC=0; MC_OUT="$("$LUMA" "$SRC" 2>&1)" || MC_RC=$?
    SC_RC=0; SC_OUT="$("$LUMA" "$SRC" --single-core 2>&1)" || SC_RC=$?
    if [ "$MC_RC" -eq 0 ] && [ "$SC_RC" -eq 0 ] && [ "$MC_OUT" = "$EXPECTED" ] && [ "$SC_OUT" = "$EXPECTED" ]; then
        ok "run/$NAME matches expected output in both modes"
    else
        fail "run/$NAME mismatch (mc rc=$MC_RC, sc rc=$SC_RC) expected=[$EXPECTED] multi=[$MC_OUT] single=[$SC_OUT]"
    fi
done

# Deep tail-call frame reuse (#475): verify release on host and debug+release on linux-arm64.
if "$LUMA" build --release "$ROOT/tests/run/issue_475.lm" -o "$TMP/issue_475_rel" >/dev/null &&
    "$TMP/issue_475_rel" | cmp - "$ROOT/tests/run/issue_475.out"; then
    ok "Deep tail-call frame reuse passes in release mode on host (#475)"
else
    fail "Deep tail-call frame reuse failed in release mode on host (#475)"
fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    TC475_OK=1
    for prof in "" "--release"; do
        "$LUMA" build $prof --target linux-arm64 "$ROOT/tests/run/issue_475.lm" -o "$TMP/issue_475_a64" >/dev/null || TC475_OK=0
        qemu-aarch64 "$TMP/issue_475_a64" | cmp - "$ROOT/tests/run/issue_475.out" || TC475_OK=0
    done
    if [ "$TC475_OK" -eq 1 ]; then
        ok "Deep tail-call frame reuse passes in debug and release on linux-arm64 (#475)"
    else
        fail "Deep tail-call frame reuse failed on linux-arm64 (#475)"
    fi
fi

# Parallel worker stack size regression (#770): full compiler on Linux x86_64 must hold >4 MiB.
if [ "$(uname -s)" = "Linux" ] && [ "$(uname -m)" = "x86_64" ]; then
    cat > "$TMP/par_deep_stack_x64.lm" <<'EOF'
function depth(n: i64): i64 {
    if (n == 0) { return 0; }
    return depth(n - 1) * 1 + 1;
}
function main() {
    let total = 0;
    for (const i of 0..200) {
        total += depth(260000);
    }
    println(total);
}
EOF
    PAR770_OK=1
    for prof in "" "--release"; do
        "$LUMA" build $prof "$TMP/par_deep_stack_x64.lm" -o "$TMP/par_deep_stack_x64" >/dev/null || PAR770_OK=0
        run_eq "52000000" "$TMP/par_deep_stack_x64" || PAR770_OK=0
    done
    if [ "$PAR770_OK" -eq 1 ]; then
        ok "Parallel worker stack holds >4 MiB (depth 260000) in debug and release on Linux x86_64 (#770)"
    else
        fail "Parallel worker stack >4 MiB test failed on Linux x86_64 (#770)"
    fi
fi

# Collection edge cases (#771): verify struct vectors and linux-arm64 QEMU execution.
cat > "$TMP/coll_struct_edge.lm" <<'EOF'
struct Pair { x: i64, y: i64 }
function main() {
    let p: Vec<Pair> = Vec.new();
    p.push(Pair { x: 1, y: 2 });
    p.push(Pair { x: 3, y: 4 });
    p.push(Pair { x: 5, y: 6 });
    const q = p.slice(1, 3);
    const r = p.toReversed();
    const t = p.concat(q);
    const c = p.slice(-9, 99);
    const revEmpty = p.slice(2, 1);
    const pastEmpty = p.slice(7, 9);
    println(toString(q[0].y) + " " + toString(r[0].x) + " " + toString(t.len()) + " " + toString(t[4].y) + " " + toString(c.len()) + " " + toString(revEmpty.len()) + " " + toString(pastEmpty.len()));
}
EOF
COLL771_OK=1
for prof in "" "--release"; do
    "$LUMA" build $prof "$ROOT/tests/run/issue_771_coll_edge.lm" -o "$TMP/coll771_host" >/dev/null || COLL771_OK=0
    "$TMP/coll771_host" | cmp - "$ROOT/tests/run/issue_771_coll_edge.out" || COLL771_OK=0
    "$LUMA" build $prof "$TMP/coll_struct_edge.lm" -o "$TMP/coll771_struct_host" >/dev/null || COLL771_OK=0
    run_eq "4 5 5 6 3 0 0" "$TMP/coll771_struct_host" || COLL771_OK=0
done
if [ "$COLL771_OK" -eq 1 ]; then
    ok "Collection edge cases (scalar, str, struct Vec) pass in debug and release on host (#771)"
else
    fail "Collection edge cases failed on host (#771)"
fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    COLL771_A64_OK=1
    for prof in "" "--release"; do
        "$LUMA" build $prof --target linux-arm64 "$ROOT/tests/run/issue_771_coll_edge.lm" -o "$TMP/coll771_a64" >/dev/null || COLL771_A64_OK=0
        qemu-aarch64 "$TMP/coll771_a64" | cmp - "$ROOT/tests/run/issue_771_coll_edge.out" || COLL771_A64_OK=0
        "$LUMA" build $prof --target linux-arm64 "$TMP/coll_struct_edge.lm" -o "$TMP/coll771_struct_a64" >/dev/null || COLL771_A64_OK=0
        run_eq "4 5 5 6 3 0 0" qemu-aarch64 "$TMP/coll771_struct_a64" || COLL771_A64_OK=0
    done
    if [ "$COLL771_A64_OK" -eq 1 ]; then
        ok "Collection edge cases (scalar, str, struct Vec) pass in debug and release on linux-arm64 (#771)"
    else
        fail "Collection edge cases failed on linux-arm64 (#771)"
    fi
fi

for spec in "linux-x86|qemu-i386" "linux-arm32|qemu-arm" "riscv32|qemu-riscv32" "riscv64|qemu-riscv64"; do
    IFS='|' read -r target runner <<< "$spec"
    if ! command -v "$runner" >/dev/null 2>&1; then continue; fi
    if "$LUMA" build --target "$target" "$ROOT/tests/run/unsigned_math.lm" -o "$TMP/unsigned_$target" >/dev/null &&
        "$runner" "$TMP/unsigned_$target" | cmp - "$ROOT/tests/run/unsigned_math.out"; then
        ok "$target unsigned arithmetic and decimal output"
    else
        fail "$target unsigned arithmetic and decimal output"
    fi
done

# 11e. Runtime errors stop the program with a message and a non-zero exit code
for SRC in "$ROOT"/tests/runtime/*.lm; do
    NAME="$(basename "$SRC" .lm)"
    WANT_ERR="$(sed -n 's|^// expect-error: ||p' "$SRC")"
    WANT_SIG="$(sed -n 's|^// expect-signal: ||p' "$SRC")"
    WANT_REL="$(sed -n 's|^// expect-release: ||p' "$SRC")"
    RT_RC=0; RT_OUT="$(cd "$ROOT/tests/runtime" && "$LUMA" "$NAME.lm" 2>&1)" || RT_RC=$?
    if [ -n "$WANT_ERR" ] && [ "$RT_RC" -eq 101 ] && echo "$RT_OUT" | grep -qF "$WANT_ERR"; then
        ok "runtime/$NAME: stops with '$WANT_ERR' (exit 101)"
    elif [ -n "$WANT_SIG" ] && [ "$RT_RC" -gt 128 ] && echo "$RT_OUT" | grep -qF "$WANT_SIG"; then
        ok "runtime/$NAME: crash reported as $WANT_SIG (exit $RT_RC)"
    else
        fail "runtime/$NAME unexpected result (rc=$RT_RC, out=$RT_OUT)"
    fi
    if [ -n "$WANT_ERR" ]; then
        SC_RC=0; SC_OUT="$(cd "$ROOT/tests/runtime" && "$LUMA" "$NAME.lm" --single-core 2>&1)" || SC_RC=$?
        if [ "$SC_RC" -eq 101 ] && echo "$SC_OUT" | grep -qF "$WANT_ERR"; then
            ok "runtime/$NAME --single-core: stops with '$WANT_ERR' (exit 101)"
        else
            fail "runtime/$NAME --single-core unexpected result (rc=$SC_RC, out=$SC_OUT)"
        fi
    fi
    if [ -n "$WANT_REL" ]; then
        REL_RC=0
        (cd "$ROOT/tests/runtime" && "$LUMA" build --release -o "$TMP/rel_$NAME" "$NAME.lm" >/dev/null)
        REL_OUT="$("$TMP/rel_$NAME" 2>&1)" || REL_RC=$?
        if [ "$REL_RC" -eq 101 ] && echo "$REL_OUT" | grep -qF "$WANT_REL"; then
            ok "runtime/$NAME --release: stops with '$WANT_REL' (exit 101)"
        else
            fail "runtime/$NAME --release unexpected result (rc=$REL_RC, out=$REL_OUT)"
        fi
    fi
done

# The qemu64 CPU has SSE2 without AVX. Exercise the same generated code
# on that CPU even when the host takes the AVX2 path.
if command -v qemu-x86_64 >/dev/null 2>&1; then
    "$LUMA" build --release "$ROOT/tests/run/vec_sum.lm" -o "$TMP/vec_sum" >/dev/null
    rc=0
    msg="$(qemu-x86_64 -cpu qemu64 "$TMP/rel_overflow_sum_prefix" 2>&1)" || rc=$?
    if qemu-x86_64 -cpu qemu64 "$TMP/vec_sum" | cmp - "$ROOT/tests/run/vec_sum.out" \
       && [[ "$rc" == 101 && "$msg" == *"integer overflow"* ]]; then
        ok "Checked vector sums and intermediate overflow without AVX2"
    else
        fail "Checked vector sums on qemu64 (overflow rc=$rc, message=$msg)"
    fi
fi

if python3 -B "$ROOT/tests/cli/optimizer_tables.py" "$LUMA"; then
    ok "Operator precedence across optimizer table sizes"
else
    fail "Operator precedence or optimizer table sizing"
fi

if python3 -B "$ROOT/tests/cli/checked_loops.py" "$LUMA"; then
    ok "Constant remainders, checked overflow and vector reuse"
else
    fail "Constant remainders or vector storage"
fi

rc=0
math_errors="$("$LUMA" check "$ROOT/tests/diagnostics/math_fail.lm" 2>&1)" || rc=$?
if [[ "$rc" == 1 && "$math_errors" == *"error[E0401]"* && "$math_errors" == *"error[E0303]"* ]]; then
    ok "math builtins reject incorrect argument types and arity"
else
    fail "unexpected math diagnostics ($rc): $math_errors"
fi

# Missing target capabilities must issue a located diagnostic before writing an executable.
for target in windows-x86 windows-arm32 linux-x86 linux-arm32 riscv32 riscv64; do
    sources=(diagnostics/unsupported_list_dir run/string_lifetime)
    if [[ "$target" != riscv64 ]]; then
        sources+=(run/float_struct)
    fi
    for src in "${sources[@]}"; do
        rc=0
        msg="$("$LUMA" build --target "$target" "$ROOT/tests/$src.lm" -o "$TMP/unsupported" 2>&1)" || rc=$?
        if [[ "$rc" == 1 && "$msg" == *"error[E0501]"* && "$msg" == *"$target"* && "$msg" == *"$src.lm:"* && ! -e "$TMP/unsupported" ]]; then
            ok "$target rejects $src with a located E0501"
        else
            fail "$target unsupported call ($src, rc=$rc): $msg"
        fi
    done
done

if command -v qemu-aarch64 >/dev/null; then
    if python3 "$ROOT/tools/run_regressions.py" --luma "$LUMA" --target linux-arm64 --runner qemu-aarch64; then
        ok "desktop runtime regressions on qemu-aarch64"
    else
        fail "desktop runtime regressions failed on qemu-aarch64"
    fi
fi

# 11e2. Imports: missing file (E0305), private / unknown / clashing names (E0306, E0202),
# errors inside an imported file point into that file, imported files hold no statements
ERR_IMP="$("$LUMA" check "$ROOT/tests/diagnostics/import_errors_fail.lm" 2>&1 || true)"
ERR_MISS="$("$LUMA" check "$ROOT/tests/diagnostics/import_missing_fail.lm" 2>&1 || true)"
ERR_SCR="$("$LUMA" check "$ROOT/tests/diagnostics/import_script_fail.lm" 2>&1 || true)"
if echo "$ERR_IMP" | grep -q "error\[E0306\]: imported function is not exported" \
   && echo "$ERR_IMP" | grep -q "error\[E0306\]: imported function does not exist" \
   && echo "$ERR_IMP" | grep -q "error\[E0202\]: imported name is already taken" \
   && echo "$ERR_IMP" | grep -q "lib/shapes.lm:10:14" \
   && echo "$ERR_MISS" | grep -q "error\[E0305\]" \
   && echo "$ERR_MISS" | grep -q "lib/no_such_file.lm" \
   && echo "$ERR_SCR" | grep -q "lib/script.lm:5:1"; then
    ok "Import diagnostics E0305 (missing file), E0306 (private/unknown name), E0202 (name clash)"
else
    fail "Import diagnostics failed:\n$ERR_IMP\n$ERR_MISS\n$ERR_SCR"
fi

# 11f. E0304 (more than 6 params), E0401 (str comparison), integer type errors
ERR_NP="$("$LUMA" check "$ROOT/tests/diagnostics/too_many_params_fail.lm" 2>&1 || true)"
ERR_STR="$("$LUMA" check "$ROOT/tests/diagnostics/str_compare_fail.lm" 2>&1 || true)"
if echo "$ERR_NP" | grep -q "error\[E0304\]" && echo "$ERR_STR" | grep -q "error\[E0401\]"; then
    ok "Diagnostics E0304 (parameter limit) and E0401 (str comparison)"
else
    fail "Parameter-limit / str-comparison diagnostics failed: $ERR_NP $ERR_STR"
fi
ERR_INT="$("$LUMA" check "$ROOT/tests/diagnostics/int_type_errors_fail.lm" 2>&1 || true)"
if echo "$ERR_INT" | grep -q "error\[E0402\]: integer literal does not fit" \
   && echo "$ERR_INT" | grep -q "mismatched operand types" \
   && echo "$ERR_INT" | grep -q "cannot negate an unsigned value" \
   && echo "$ERR_INT" | grep -q "invalid cast"; then
    ok "Integer type diagnostics (E0402 literal range, mixed types, unsigned negation, invalid cast)"
else
    fail "Integer type diagnostics failed: $ERR_INT"
fi

# 11g. Array diagnostics
ERR_ARR="$("$LUMA" check "$ROOT/tests/diagnostics/array_errors_fail.lm" 2>&1 || true)"
if echo "$ERR_ARR" | grep -q "error\[E0403\]: array index is out of bounds" \
   && echo "$ERR_ARR" | grep -q "cannot modify elements through a read-only slice" \
   && echo "$ERR_ARR" | grep -q "array element type mismatch" \
   && echo "$ERR_ARR" | grep -q "array literal length does not match" \
   && echo "$ERR_ARR" | grep -q "this value cannot be indexed" \
   && echo "$ERR_ARR" | grep -q "cannot pass an immutable array"; then
    ok "Array diagnostics (E0403 constant index, read-only slice, element type, length, indexing, mut slice)"
else
    fail "Array diagnostics failed: $ERR_ARR"
fi
# Include the contributor regressions in every core run.
for check in arm64_math_blob_test epics_63_69_test expr_parser_errors \
             issue_428_arena_layout issue_429_opcodes issue_449_ports issue_507_bench_kernels; do
    if python3 -B "$ROOT/tests/cli/$check.py" "$LUMA"; then
        ok "$check"
    else
        fail "$check"
    fi
done
fi # group: core

if should_run_group "mbr"; then
# 12. 16-bit Real Mode 512-byte MBR boot sector build, signature, and QEMU boot test
"$LUMA" build --target mbr "$ROOT/examples/mbr_boot/src/main.lm" -o "$TMP/mbr.bin" >/dev/null
MBR_SIZE="$(stat -c%s "$TMP/mbr.bin")"
MBR_SIG="$(od -An -tx1 -j 510 -N 2 "$TMP/mbr.bin" | tr -d ' \n')"
if [ "$MBR_SIZE" -eq 512 ] && [ "$MBR_SIG" = "55aa" ]; then
    ok "16-bit MBR build emits exact 512 bytes with 0x55 0xAA boot signature"
else
    fail "MBR image invalid (size=$MBR_SIZE, sig=$MBR_SIG)"
fi

if command -v qemu-system-x86_64 >/dev/null 2>&1; then
    rm -f "$TMP/qemu_ser.txt"
    timeout 8s qemu-system-x86_64 -display none -serial "file:$TMP/qemu_ser.txt" -drive "format=raw,file=$TMP/mbr.bin,if=ide" -boot c >/dev/null 2>&1 || true
    QEMU_OUT="$(cat "$TMP/qemu_ser.txt" 2>/dev/null || true)"
    if echo "$QEMU_OUT" | grep -q "LUMA_MBR_BOOT_OK"; then
        ok "QEMU x86_64 booted 512-byte MBR and printed LUMA_MBR_BOOT_OK"
    else
        fail "QEMU MBR boot did not produce expected banner (got: $QEMU_OUT)"
    fi
fi

if LUMA="$LUMA" python3 -B "$ROOT/examples/linux_component/test_check_object.py"; then
    ok "Linux accounting object satisfies the ABI checks and invalid fixtures fail"
else
    fail "Linux accounting component object"
fi

if python3 "$ROOT/tests/cli/esp32s3.py" "$LUMA"; then
    ok "ESP32-S3 components check signed saturation and preserve portable arithmetic"
else
    fail "ESP32-S3 C target"
fi
if python3 "$ROOT/tests/cli/issue_467_esp32s3_bench.py" "$LUMA"; then
    ok "ESP32-S3 host benchmark build, summarize() check and race film smoke test"
else
    fail "ESP32-S3 benchmark and race film check"
fi

if LUMA="$LUMA" python3 -B "$ROOT/tests/cli/kernel_c.py" \
   && LUMA="$LUMA" python3 -B "$ROOT/tests/cli/kernel_expressions.py" \
   && LUMA="$LUMA" python3 -B "$ROOT/tests/cli/kernel_arrays.py"; then
    ok "Portable kernel component, C ABI, checked arithmetic, arrays and slices"
else
    fail "Portable kernel component"
fi

fi # group: mbr

if should_run_group "kernel_ffi"; then
# 13. Relocatable ELF64 .o (--target linux-kernel & --obj) and C FFI (extern "C" / export "C")
"$LUMA" build --target linux-kernel "$ROOT/examples/mini_os/src/main.lm" -o "$TMP/mini_os.o" >/dev/null
if readelf -h "$TMP/mini_os.o" | grep -q "REL (Relocatable file)" \
   && readelf -S "$TMP/mini_os.o" | grep -q ".note.GNU-stack" \
   && ! objdump -d "$TMP/mini_os.o" | grep -qw "syscall"; then
    ok "linux-kernel emits an ELF64 object without system calls"
else
    fail "linux-kernel ELF64 .o validation failed"
fi

if command -v qemu-system-x86_64 >/dev/null 2>&1; then
    if make -s -C "$ROOT/examples/mini_os" test LUMA="$LUMA" BUILD="$TMP/mini"; then
        ok "Freestanding Luma kernel checks pages and drives VGA with timer interrupts in QEMU"
    else
        fail "Freestanding kernel boot"
    fi
fi

(
    cd "$TMP"
    "$LUMA" new demo_kern --template kernel >/dev/null
    cd demo_kern
    "$LUMA" build >/dev/null
    "$LUMA" build --release >/dev/null
    [ -f build/debug/demo_kern.o ] && [ -f build/release/demo_kern.o ]
) && ok "Kernel project workflow (luma new --template kernel / build / build --release -> .o)" \
  || fail "Kernel project workflow failed"

cat > "$TMP/kern_print_fail.lm" <<'EOF'
@target("linux-kernel")
function main() { println("nope"); }
EOF
ERR_KP="$("$LUMA" build "$TMP/kern_print_fail.lm" -o "$TMP/kp.o" 2>&1 || true)"
if echo "$ERR_KP" | grep -q "error\[E0501\]"; then
    ok "linux-kernel rejects userspace print/println with E0501"
else
    fail "Expected E0501 for print in linux-kernel target (got: $ERR_KP)"
fi

cat > "$TMP/ffi_safety_fail.lm" <<'EOF'
extern "C" function c_ping(x: i64): i64;
function main() {
    const a = c_ping(1);
    memWrite32(a, 0);
    const b = memRead32(a);
    println(b);
}
EOF
ERR_FS="$("$LUMA" check "$TMP/ffi_safety_fail.lm" 2>&1 || true)"
FS_CNT="$(echo "$ERR_FS" | grep -c "error\[E0101\]" || true)"
if [ "$FS_CNT" -ge 3 ]; then
    ok "Safety E0101 rejects extern \"C\" calls and memRead32/memWrite32 outside unsafe { }"
else
    fail "Expected >=3 E0101 errors for extern/mem32 outside unsafe (got $FS_CNT):\n$ERR_FS"
fi

cat > "$TMP/ffi_static_fail.lm" <<'EOF'
extern "C" function puts(s: str): i32;
function main() { unsafe { puts("hi"); } }
EOF
ERR_ST="$("$LUMA" build "$TMP/ffi_static_fail.lm" -o "$TMP/st_bin" 2>&1 || true)"
if echo "$ERR_ST" | grep -q "error\[E0501\]"; then
    ok "Static ELF64 build rejects extern \"C\" with E0501 hint to use --obj"
else
    fail "Expected E0501 for extern \"C\" in static build (got: $ERR_ST)"
fi

if command -v cc >/dev/null 2>&1; then
    # Issue #42. Observe the incoming stack before a C prologue can change it.
    cat > "$TMP/ffi_alignment.S" <<'EOF'
.text
.globl probe
.globl probe7
.globl probe1
probe1:
    cmpq $20, %rdi
    jne 1f
    jmp probe
probe7:
    cmpq $7, 8(%rsp)
    jne 1f
probe:
    leaq 8(%rsp), %rax
    andl $15, %eax
    jnz 1f
    movl $20, %eax
    ret
1:  movq $-1, %rax
    ret
.section .note.GNU-stack,"",@progbits
EOF
    cat > "$TMP/ffi_alignment.lm" <<'EOF'
extern "C" function probe(): i64;
extern "C" function probe1(a: i64): i64;
extern "C" function probe7(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64): i64;
struct Box { value: i64 }
function nested(): i64 { unsafe { return probe(); } }
function two(a: i64, b: i64): i64 { return a + b; }
function seven(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64): i64 {
    return nested() + g - 7;
}
function main() {
    let box = Box { value: 0 };
    let boxes = Vec<Box>.new();
    boxes.push(Box { value: 0 });
    const v = nested();
    println(two(1, v) - 1);
    println(two(nested(), 0));
    println(two(0, nested()));
    println(1 < nested());
    box.value = nested();
    println(box.value);
    boxes[0].value = nested();
    println(boxes[0].value);
    boxes[0].value += nested();
    println(boxes[0].value);
    println(two(1, seven(1,2,3,4,5,6,7)));
    unsafe {
        println(two(2, probe()));
        println(two(3, probe7(1,2,3,4,5,6,7)));
        println(probe1(probe7(1,2,3,4,5,6,7)));
    }
}
EOF
    for opt in "" "--release"; do
        "$LUMA" build --obj $opt "$TMP/ffi_alignment.lm" -o "$TMP/ffi_alignment.o" >/dev/null
        cc "$TMP/ffi_alignment.o" "$TMP/ffi_alignment.S" -o "$TMP/ffi_alignment"
        if run_eq "$(printf '20\n20\n20\ntrue\n20\n20\n40\n21\n22\n23\n20')" "$TMP/ffi_alignment"; then
            ok "SysV nested calls and stack arguments $opt"
        else
            fail "SysV nested call stack alignment $opt"
        fi
    done

    cat > "$TMP/ffi_roundtrip.lm" <<'EOF'
extern "C" function sum9(
    a1: i64, a2: i64, a3: i64, a4: i64, a5: i64, a6: i64,
    a7: i64, a8: i64, a9: i64,
): i64;
extern "C" function neg32(): i32;
extern "C" function hi8(): u8;
extern "C" function c_puts(s: str): i32;
extern "C" function malloc(n: usize): i64;
extern "C" function free(p: i64);

export "C" function lumaMulAdd(a: i64, b: i64, c: i64): i64 {
    return a * b + c;
}

function main() {
    let s = 0;
    let n: i32 = 0;
    let u: u8 = 0;
    let m32: u32 = 0;
    let m16: u16 = 0;
    let m8: u8 = 0;
    unsafe {
        c_puts("C_FFI_OK");
        // Nested C calls inside >6-arg call verify 16-byte stack alignment throughout
        s = sum9(1, neg32(), 3, 4, 5, 6, hi8(), 8, 9);
        n = neg32();
        u = hi8();
        const buf = malloc(16);
        memWrite32(buf, 0xCAFEBABE);
        memWrite16(buf + 4, 0x1234);
        memWrite8(buf + 6, 0xAB);
        m32 = memRead32(buf);
        m16 = memRead16(buf + 4);
        m8 = memRead8(buf + 6);
        free(buf);
    }
    println(s);
    println(n);
    println(u);
    println(m32);
    println(m16);
    println(m8);
}
EOF
    cat > "$TMP/ffi_helper.c" <<'EOF'
#include <stdio.h>
#include <stdint.h>
extern int64_t lumaMulAdd(int64_t a, int64_t b, int64_t c);
int64_t sum9(int64_t a1, int64_t a2, int64_t a3, int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8, int64_t a9) {
    return a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9 + lumaMulAdd(10, 10, 0);
}
int32_t neg32(void) { return -42; }
uint8_t hi8(void) { return 250; }
int32_t c_puts(const char *s) { int r = puts(s); fflush(stdout); return r; }
EOF
    "$LUMA" build --obj "$TMP/ffi_roundtrip.lm" -o "$TMP/ffi_roundtrip.o" >/dev/null
    cc -Wall -Wextra -Werror "$TMP/ffi_roundtrip.o" "$TMP/ffi_helper.c" -o "$TMP/ffi_bin"
    FFI_OUT="$("$TMP/ffi_bin")"
    # sum9 = 1 + (-42) + 3 + 4 + 5 + 6 + 250 + 8 + 9 + 100 = 344
    FFI_EXP="$(printf 'C_FFI_OK\n344\n-42\n250\n3405691582\n4660\n171')"
    if [ "$FFI_OUT" = "$FFI_EXP" ]; then
        ok "C FFI roundtrip (9-arg stack ABI, export callback, str, narrow returns, mem8/16/32)"
    else
        fail "C FFI roundtrip mismatch: got=[$FFI_OUT] expected=[$FFI_EXP]"
    fi

    # Freestanding linux-kernel overflow traps with ud2 (SIGILL = 132) and zero syscalls
    cat > "$TMP/kern_trap.lm" <<'EOF'
@target("linux-kernel")
export "C" function addU8(a: u8, b: u8): u8 { return a + b; }
EOF
    cat > "$TMP/kern_caller.c" <<'EOF'
#include <stdint.h>
extern uint8_t addU8(uint8_t a, uint8_t b);
int main(void) { return (int)addU8(250, 10); }
EOF
    "$LUMA" build --target linux-kernel "$TMP/kern_trap.lm" -o "$TMP/kern_trap.o" >/dev/null
    cc "$TMP/kern_trap.o" "$TMP/kern_caller.c" -o "$TMP/kern_trap_bin"
    KT_RC=0; bash -c '"$1" >/dev/null 2>&1' _ "$TMP/kern_trap_bin" 2>/dev/null || KT_RC=$?
    if [ "$KT_RC" -eq 132 ]; then
        ok "linux-kernel freestanding overflow traps with ud2 (SIGILL, exit 132)"
    else
        fail "Expected exit 132 (SIGILL) from kernel ud2 trap (got $KT_RC)"
    fi
fi
fi # group: kernel_ffi

if should_run_group "uefi"; then
# 14. UEFI x86_64 PE32+ (.efi) build, header validation, project template, and QEMU + OVMF boot tests
"$LUMA" build --target uefi "$ROOT/examples/uefi_hello/src/main.lm" -o "$TMP/uefi_hello.efi" >/dev/null
EFI_SIZE="$(stat -c%s "$TMP/uefi_hello.efi")"
EFI_MZ="$(od -An -tx2 -j 0 -N 2 "$TMP/uefi_hello.efi" | tr -d ' \n')"
EFI_PE="$(od -An -tx4 -j 64 -N 4 "$TMP/uefi_hello.efi" | tr -d ' \n')"
EFI_MACH="$(od -An -tx2 -j 68 -N 2 "$TMP/uefi_hello.efi" | tr -d ' \n')"
EFI_MAGIC="$(od -An -tx2 -j 88 -N 2 "$TMP/uefi_hello.efi" | tr -d ' \n')"
EFI_SUBSYS="$(od -An -tx2 -j 156 -N 2 "$TMP/uefi_hello.efi" | tr -d ' \n')"
if [ $((EFI_SIZE % 512)) -eq 0 ] && [ "$EFI_MZ" = "5a4d" ] && [ "$EFI_PE" = "00004550" ] \
   && [ "$EFI_MACH" = "8664" ] && [ "$EFI_MAGIC" = "020b" ] && [ "$EFI_SUBSYS" = "000a" ]; then
    ok "UEFI PE32+ build emits valid x86_64 EFI application (${EFI_SIZE} bytes)"
else
    fail "UEFI PE32+ header invalid (size=$EFI_SIZE mz=$EFI_MZ pe=$EFI_PE mach=$EFI_MACH magic=$EFI_MAGIC subsys=$EFI_SUBSYS)"
fi

(
    cd "$TMP"
    "$LUMA" new demo_uefi --template uefi >/dev/null
    cd demo_uefi
    "$LUMA" build >/dev/null
    "$LUMA" build --release >/dev/null
    [ -f build/debug/demo_uefi.efi ] && [ -f build/release/demo_uefi.efi ]
) && ok "UEFI project workflow (luma new --template uefi / build / build --release -> .efi)" \
  || fail "UEFI project workflow failed"

OVMF_CODE=""
OVMF_VARS=""
for pair in \
    "/usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd" \
    "/usr/share/edk2-ovmf/x64/OVMF_CODE.4m.fd:/usr/share/edk2-ovmf/x64/OVMF_VARS.4m.fd" \
    "/usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd" \
    "/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd" \
    "/usr/share/edk2/x64/OVMF_CODE.fd:/usr/share/edk2/x64/OVMF_VARS.fd"; do
    c="${pair%%:*}"
    v="${pair##*:}"
    if [ -r "$c" ] && [ -r "$v" ]; then
        OVMF_CODE="$c"
        OVMF_VARS="$v"
        break
    fi
done

AAVMF_CODE=""
AAVMF_VARS=""
for pair in \
    "/usr/share/edk2/aarch64/QEMU_EFI.fd:/usr/share/edk2/aarch64/QEMU_VARS.fd" \
    "/usr/share/edk2/aarch64/QEMU_EFI-silent-pflash.raw:/usr/share/edk2/aarch64/vars-template-pflash.raw" \
    "/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd:/usr/share/AAVMF/AAVMF_VARS.fd" \
    "/usr/share/AAVMF/AAVMF_CODE.fd:/usr/share/AAVMF/AAVMF_VARS.fd" \
    "/usr/share/qemu-efi-aarch64/QEMU_EFI.fd:"; do
    c="${pair%%:*}"
    v="${pair##*:}"
    if [ -r "$c" ] && { [ -z "$v" ] || [ -r "$v" ]; }; then
        AAVMF_CODE="$c"
        AAVMF_VARS="$v"
        break
    fi
done

# Single QEMU UEFI runner module used by all UEFI tiers (#383).
# Defines the x86_64 and AArch64 QEMU command lines in one place and retries
# once on a pre-boot firmware stall in every UEFI test.
cat > "$TMP/uefi_qemu.py" <<'PYEOF'
import os
import pty
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time
import tty

ANSI_RE = re.compile(r"\x1b\[[0-9;=?]*[A-Za-z]")
# Match only EDK2/OVMF pre-boot banner, terminal escapes, or empty output,
# never guest output.
PREBOOT_STALL_RE = re.compile(
    r"^(?:UEFI firmware \(version [^\r\n]+\)\r?\n)?(?:\x1b\[[0-9;=?]*[A-Za-z]|\s)*$"
)


def is_firmware_stall(text: str) -> bool:
    return bool(PREBOOT_STALL_RE.match(text))


def build_qemu_cmd(
    arch: str,
    fw_code: str,
    fw_vars: str = "",
    *,
    esp_dir: str = "",
    disk_img: str = "",
    serial_arg: str = "stdio",
    ramfb: bool = False,
    no_reboot: bool = False,
    snapshot_vars: bool = True,
    cpu: str = "",
    x64_cpu_max: bool = False,
) -> list[str]:
    display_args = ["-display", "none"] if (ramfb or no_reboot) else ["-nographic"]
    common = [*display_args, "-monitor", "none", "-serial", serial_arg]
    if no_reboot:
        common.append("-no-reboot")
    if arch == "x64":
        cmd = ["qemu-system-x86_64", "-machine", "q35", "-m", "256M", *common]
        if os.access("/dev/kvm", os.R_OK | os.W_OK):
            cmd.insert(1, "-enable-kvm")
        elif x64_cpu_max:
            cmd[1:1] = ["-cpu", "max"]
        if ramfb:
            cmd += ["-device", "ramfb"]
        cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={fw_code}"]
        if fw_vars:
            snap = ",snapshot=on" if snapshot_vars else ""
            cmd += ["-drive", f"if=pflash,format=raw{snap},file={fw_vars}"]
    elif arch == "a64":
        a64_cpu = cpu or "cortex-a57"
        cmd = ["qemu-system-aarch64", "-machine", "virt", "-cpu", a64_cpu, "-m", "256M", *common]
        if ramfb:
            cmd += ["-device", "ramfb"]
        if os.path.getsize(fw_code) == 67108864:
            cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={fw_code}"]
            if fw_vars:
                snap = ",snapshot=on" if snapshot_vars else ""
                cmd += ["-drive", f"if=pflash,format=raw{snap},file={fw_vars}"]
        else:
            cmd += ["-bios", fw_code]
    else:
        raise ValueError(f"unknown UEFI arch: {arch}")
    if disk_img:
        cmd += ["-drive", f"file={disk_img},format=raw,if=virtio"]
    elif esp_dir:
        cmd += ["-drive", f"format=raw,file=fat:rw:{esp_dir}"]
    cmd += ["-net", "none"]
    return cmd


def run_batch(
    arch: str,
    fw_code: str,
    fw_vars: str = "",
    *,
    esp_dir: str = "",
    disk_img: str = "",
    ramfb: bool = False,
    no_reboot: bool = False,
    snapshot_vars: bool = True,
    cpu: str = "",
    x64_cpu_max: bool = False,
    timeout: float = 45.0,
    label: str = "uefi",
) -> tuple[int, str, str]:
    cmd = build_qemu_cmd(
        arch, fw_code, fw_vars,
        esp_dir=esp_dir, disk_img=disk_img, serial_arg="stdio",
        ramfb=ramfb, no_reboot=no_reboot, snapshot_vars=snapshot_vars,
        cpu=cpu, x64_cpu_max=x64_cpu_max,
    )
    for attempt in (1, 2):
        try:
            res = subprocess.run(
                cmd, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout,
            )
            out = res.stdout.decode("latin1").replace("\r", "")
            err = res.stderr.decode("latin1", errors="replace")
            if attempt == 1 and res.returncode != 0 and is_firmware_stall(out):
                sys.stderr.write(f"UEFI firmware stalled before booting {label}; retrying once\n")
                continue
            return res.returncode, out, err
        except subprocess.TimeoutExpired as exc:
            out = (exc.stdout or b"").decode("latin1").replace("\r", "")
            err = (exc.stderr or b"").decode("latin1", errors="replace")
            if attempt == 1 and is_firmware_stall(out):
                sys.stderr.write(f"UEFI firmware stalled before booting {label}; retrying once\n")
                continue
            return -1, out, err
    return -1, "", ""


def run_pty(
    arch: str,
    fw_code: str,
    fw_vars: str,
    esp_dir: str,
    *,
    trigger_text: str,
    done_text: str,
    send_bytes: bytes,
    timeout: float = 45.0,
    label: str = "uefi",
) -> tuple[int, str]:
    cmd = build_qemu_cmd(arch, fw_code, fw_vars, esp_dir=esp_dir, serial_arg="stdio")
    for attempt in (1, 2):
        mfd, sfd = pty.openpty()
        tty.setraw(sfd)
        with tempfile.TemporaryFile() as errf:
            p = subprocess.Popen(cmd, stdin=sfd, stdout=sfd, stderr=errf)
            os.close(sfd)
            buf, last_send, t0, timed_out = b"", 0.0, time.time(), True
            while time.time() - t0 < timeout:
                r, _, _ = select.select([mfd], [], [], 0.1)
                if r:
                    try:
                        c = os.read(mfd, 4096)
                        if not c:
                            break
                        buf += c
                    except OSError:
                        break
                clean = ANSI_RE.sub("", buf.decode("latin1").replace("\r", ""))
                if trigger_text in clean and done_text not in clean and (time.time() - last_send) >= 0.5:
                    os.write(mfd, send_bytes)
                    last_send = time.time()
                if p.poll() is not None:
                    timed_out = False
                    break
            try:
                rc = p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
                rc = p.wait()
            os.close(mfd)
            errf.seek(0)
            err_txt = errf.read().decode("latin1", errors="replace")
        raw = buf.decode("latin1")
        if attempt == 1 and (timed_out or rc != 0) and is_firmware_stall(raw):
            sys.stderr.write(f"UEFI firmware stalled before booting {label}; retrying once\n")
            continue
        if rc != 0 and err_txt:
            sys.stderr.write(f"QEMU stderr ({label}): {err_txt[-400:]}\n")
        return rc, ANSI_RE.sub("", raw.replace("\r", ""))
    return -1, ""


def run_wait(
    arch: str,
    fw_code: str,
    fw_vars: str,
    efi: str,
    log_path: str,
    wait_pat: str,
    extra_files: list[str],
    timeout: float = 30.0,
) -> int:
    esp = tempfile.mkdtemp(prefix=f"uefi_{arch}_esp_")
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        boot_name = "BOOTX64.EFI" if arch == "x64" else "BOOTAA64.EFI"
        shutil.copy2(efi, f"{esp}/EFI/BOOT/{boot_name}")
        for extra in extra_files:
            shutil.copy2(extra, f"{esp}/EFI/BOOT/")
        pat = re.compile(wait_pat.replace("[[:space:]]", r"\s").encode("latin1"))
        cmd = build_qemu_cmd(arch, fw_code, fw_vars, esp_dir=esp, serial_arg=f"file:{log_path}")
        for attempt in (1, 2):
            open(log_path, "wb").close()
            err_path = f"{log_path}.stderr"
            with open(err_path, "wb") as errf:
                p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=errf)
                t0 = time.time()
                timed_out = True
                while time.time() - t0 < timeout:
                    try:
                        data = open(log_path, "rb").read()
                    except OSError:
                        data = b""
                    if pat.search(data) or p.poll() is not None:
                        timed_out = False
                        break
                    time.sleep(0.1)
                if p.poll() is None:
                    p.kill()
                rc = p.wait()
            raw = open(log_path, "rb").read().decode("latin1")
            if attempt == 1 and (timed_out or rc != 0) and is_firmware_stall(raw):
                sys.stderr.write(f"UEFI firmware stalled before booting {os.path.basename(efi)}; retrying once\n")
                shutil.move(log_path, f"{log_path}.first")
                shutil.move(err_path, f"{err_path}.first")
                continue
            return 0
    finally:
        shutil.rmtree(esp, ignore_errors=True)
    return 0


if __name__ == "__main__":
    # CLI mode: uefi_qemu.py wait <x64|a64> <fw_code> <fw_vars> <efi> <log> <wait_pat> [extra...]
    mode, arch, fw_code, fw_vars, efi, log_path, wait_pat = sys.argv[1:8]
    assert mode == "wait", mode
    sys.exit(run_wait(arch, fw_code, fw_vars, efi, log_path, wait_pat, sys.argv[8:]))
PYEOF

write_uefi_app_src() {
    local out_file="$1"
    local extra_stmt="$2"
    local done_marker="$3"
    cat > "$out_file" <<EOF
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function sort(xs: i64[]) {
    for (const i of 1..xs.len()) {
        const key = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > key) {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = key;
    }
}
function main() {
    println(fib(10));
    let sum = 0;
    for (const i of 1..=100) { sum += i; }
    println(sum);
    let xs = [5, 3, 8, 1, 9, 2];
    sort(xs);
    for (const v of xs) { print(v); print(","); }
    println("");
    println(i64.MIN);
    println(u64.MAX);
    println(3.14159);
    println(true);
    println(false);
    const n: i64 = 42;
    println("uefi_str=" + n.toString());
    let v = Vec<i64>.new();
    for (const i of 0..20) { v.push(i * 3); }
    println(v.len());
    println(v[19]);
    let sb = StringBuilder.new();
    sb.append("sb:");
    sb.appendInt(77);
    println(sb.toString());
    let m = Map<str, i64>.new();
    m.set("k", 99);
    println(m.get("k") ?? -1);
    let s = Set<i64>.new();
    s.add(123);
    println(s.has(123));
    const parts = "x,y,z".split(",");
    println(parts.len());
    ${extra_stmt}
    // >128 bytes to exercise UTF-16LE chunk flushing in __rt_uefi_write
    println("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_CHUNK_OK");
    println("${done_marker}");
}
EOF
}

run_uefi_qemu() {
    local efi="$1"
    local log="$2"
    local wait_pat="$3"
    shift 3
    python3 "$TMP/uefi_qemu.py" wait x64 "$OVMF_CODE" "$OVMF_VARS" "$efi" "$log" "$wait_pat" "$@"
}

if command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ]; then
    run_uefi_qemu "$TMP/uefi_hello.efi" "$TMP/uefi_hello.log" "RAM:\s+[0-9]+ MB"
    UEFI_HELLO_OUT="$(tr -d '\r' < "$TMP/uefi_hello.log")"
    if echo "$UEFI_HELLO_OUT" | grep -aqF "Hello UEFI from Luma!" \
       && echo "$UEFI_HELLO_OUT" | grep -aqE "Arch:[[:space:]]+x86_64" \
       && echo "$UEFI_HELLO_OUT" | grep -aqE "Firmware:[[:space:]]+[^[:space:]]" \
       && echo "$UEFI_HELLO_OUT" | grep -aqE "UEFI:[[:space:]]+2\." \
       && echo "$UEFI_HELLO_OUT" | grep -aqE "RAM:[[:space:]]+[0-9]+ MB"; then
        ok "QEMU + OVMF booted uefi_hello.efi and reported x86_64, firmware, UEFI rev, and RAM"
    else
        fail "QEMU + OVMF uefi_hello boot failed (out=$(echo "$UEFI_HELLO_OUT" | tr '\n' ' ' | tail -c 200))"
    fi

    write_uefi_app_src "$TMP/uefi_app.lm" "" "UEFI_APP_DONE"
    "$LUMA" build --target uefi "$TMP/uefi_app.lm" -o "$TMP/uefi_app.efi" >/dev/null
    run_uefi_qemu "$TMP/uefi_app.efi" "$TMP/uefi_app.log" "UEFI_APP_DONE"
    UEFI_OUT="$(tr -d '\r' < "$TMP/uefi_app.log")"
    if echo "$UEFI_OUT" | grep -aqF "55" \
       && echo "$UEFI_OUT" | grep -aqF "5050" \
       && echo "$UEFI_OUT" | grep -aqF "1,2,3,5,8,9," \
       && echo "$UEFI_OUT" | grep -aqF -- "-9223372036854775808" \
       && echo "$UEFI_OUT" | grep -aqF "18446744073709551615" \
       && echo "$UEFI_OUT" | grep -aqF "3.14159" \
       && echo "$UEFI_OUT" | grep -aqF "true" \
       && echo "$UEFI_OUT" | grep -aqF "false" \
       && echo "$UEFI_OUT" | grep -aqF "uefi_str=42" \
       && echo "$UEFI_OUT" | grep -aqF "57" \
       && echo "$UEFI_OUT" | grep -aqF "sb:77" \
       && echo "$UEFI_OUT" | grep -aqF "99" \
       && echo "$UEFI_OUT" | grep -aqF "_CHUNK_OK" \
       && echo "$UEFI_OUT" | grep -aqF "UEFI_APP_DONE"; then
        ok "QEMU + OVMF ran full Luma app (slices, f64, str, Vec, Map, Set, StringBuilder, split)"
    else
        fail "QEMU + OVMF full Luma app output mismatch"
    fi

    cat > "$TMP/uefi_trap.lm" <<'EOF'
function overflowIt(x: u8): u8 { return x + 10; }
function main() {
    const a: u8 = 250;
    println(overflowIt(a));
}
EOF
    "$LUMA" build --target uefi "$TMP/uefi_trap.lm" -o "$TMP/uefi_trap.efi" >/dev/null
    run_uefi_qemu "$TMP/uefi_trap.efi" "$TMP/uefi_trap.log" "Aborted"
    if grep -aqF "error: integer overflow at" "$TMP/uefi_trap.log" \
       && grep -aqF "Aborted" "$TMP/uefi_trap.log"; then
        ok "QEMU + OVMF UEFI runtime trap prints error and returns EFI_ABORTED cleanly"
    else
        fail "QEMU + OVMF UEFI runtime trap failed"
    fi
fi

# 14b. UEFI AArch64 PE32+ (.efi) build, header validation, project workflow, and QEMU + EDK2 boot tests
"$LUMA" build --target uefi-arm64 "$ROOT/examples/uefi_hello/src/main.lm" -o "$TMP/uefi_hello_arm64.efi" >/dev/null
"$LUMA" build --target uefi-aarch64 "$ROOT/examples/uefi_hello/src/main.lm" -o "$TMP/uefi_hello_aarch64.efi" >/dev/null
EFI64_SIZE="$(stat -c%s "$TMP/uefi_hello_arm64.efi")"
EFI64_MZ="$(od -An -tx2 -j 0 -N 2 "$TMP/uefi_hello_arm64.efi" | tr -d ' \n')"
EFI64_PE="$(od -An -tx4 -j 64 -N 4 "$TMP/uefi_hello_arm64.efi" | tr -d ' \n')"
EFI64_MACH="$(od -An -tx2 -j 68 -N 2 "$TMP/uefi_hello_arm64.efi" | tr -d ' \n')"
EFI64_MAGIC="$(od -An -tx2 -j 88 -N 2 "$TMP/uefi_hello_arm64.efi" | tr -d ' \n')"
EFI64_SUBSYS="$(od -An -tx2 -j 156 -N 2 "$TMP/uefi_hello_arm64.efi" | tr -d ' \n')"
if [ $((EFI64_SIZE % 512)) -eq 0 ] && [ "$EFI64_MZ" = "5a4d" ] && [ "$EFI64_PE" = "00004550" ] \
   && [ "$EFI64_MACH" = "aa64" ] && [ "$EFI64_MAGIC" = "020b" ] && [ "$EFI64_SUBSYS" = "000a" ] \
   && cmp -s "$TMP/uefi_hello_arm64.efi" "$TMP/uefi_hello_aarch64.efi"; then
    ok "UEFI AArch64 PE32+ build emits valid ARM64 EFI application (${EFI64_SIZE} bytes)"
else
    fail "UEFI AArch64 PE32+ header invalid (size=$EFI64_SIZE mz=$EFI64_MZ pe=$EFI64_PE mach=$EFI64_MACH magic=$EFI64_MAGIC subsys=$EFI64_SUBSYS)"
fi

(
    cd "$TMP"
    "$LUMA" new demo_uefi_a64 --template uefi >/dev/null
    cd demo_uefi_a64
    "$LUMA" build --target uefi-arm64 >/dev/null
    "$LUMA" build --release --target uefi-arm64 >/dev/null
    [ -f build/debug/demo_uefi_a64.efi ] && [ -f build/release/demo_uefi_a64.efi ] \
        && [ "$(od -An -tx2 -j 68 -N 2 build/debug/demo_uefi_a64.efi | tr -d ' \n')" = "aa64" ]
) && ok "UEFI AArch64 project workflow (--target uefi-arm64 debug & release -> ARM64 .efi)" \
  || fail "UEFI AArch64 project workflow failed"

# Freestanding & uefi module sema checks:
# - reject fs/os and x86 port I/O on uefi-arm64 (E0501)
# - reject "uefi" module on non-UEFI target (E0501)
# - reject uefi.systemTable() outside unsafe (E0101)
printf 'import { exists } from "fs";\nfunction main() { println(exists("/")); }\n' > "$TMP/uefi_a64_fs.lm"
printf 'function main() { unsafe { const b = inb(0x60); println(b); } }\n' > "$TMP/uefi_a64_port.lm"
printf 'import * as uefi from "uefi";\nfunction main() { println(uefi.arch()); }\n' > "$TMP/uefi_nonuefi.lm"
printf 'import * as uefi from "uefi";\nfunction main() { println(uefi.systemTable()); }\n' > "$TMP/uefi_unsafe.lm"
printf 'import * as uefi from "uefi";\nfunction main() { println(uefi.firmwareRev()); unsafe { println(uefi.systemTable()); println(uefi.imageHandle()); } }\n' > "$TMP/uefi_raw_ok.lm"
UEFI_A64_FS_OUT="$("$LUMA" check --target uefi-arm64 "$TMP/uefi_a64_fs.lm" 2>&1 || true)"
UEFI_A64_PORT_OUT="$("$LUMA" check --target uefi-arm64 "$TMP/uefi_a64_port.lm" 2>&1 || true)"
UEFI_NONUEFI_OUT="$("$LUMA" check --target x86_64 "$TMP/uefi_nonuefi.lm" 2>&1 || true)"
UEFI_UNSAFE_OUT="$("$LUMA" check --target uefi-arm64 "$TMP/uefi_unsafe.lm" 2>&1 || true)"
if echo "$UEFI_A64_FS_OUT" | grep -q "error\[E0501\]" \
   && echo "$UEFI_A64_PORT_OUT" | grep -q "error\[E0501\]" \
   && echo "$UEFI_NONUEFI_OUT" | grep -q "error\[E0501\]" \
   && echo "$UEFI_UNSAFE_OUT" | grep -q "error\[E0101\]" \
   && "$LUMA" build --target uefi "$TMP/uefi_raw_ok.lm" -o "$TMP/uefi_raw_x64.efi" >/dev/null \
   && "$LUMA" build --target uefi-arm64 "$TMP/uefi_raw_ok.lm" -o "$TMP/uefi_raw_a64.efi" >/dev/null; then
    ok "UEFI sema enforces E0501 (fs/os, inb/outb, non-UEFI 'uefi' import) & E0101 (unsafe systemTable)"
else
    fail "UEFI AArch64 freestanding sema check failed"
fi

run_uefi_arm64_qemu() {
    local efi="$1"
    local log="$2"
    local wait_pat="$3"
    shift 3
    python3 "$TMP/uefi_qemu.py" wait a64 "$AAVMF_CODE" "$AAVMF_VARS" "$efi" "$log" "$wait_pat" "$@"
}

if command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ]; then
    run_uefi_arm64_qemu "$TMP/uefi_hello_arm64.efi" "$TMP/uefi_a64_hello.log" "RAM:\s+[0-9]+ MB"
    UEFI64_HELLO_OUT="$(tr -d '\r' < "$TMP/uefi_a64_hello.log")"
    if echo "$UEFI64_HELLO_OUT" | grep -aqF "Hello UEFI from Luma!" \
       && echo "$UEFI64_HELLO_OUT" | grep -aqE "Arch:[[:space:]]+aarch64" \
       && echo "$UEFI64_HELLO_OUT" | grep -aqE "Firmware:[[:space:]]+[^[:space:]]" \
       && echo "$UEFI64_HELLO_OUT" | grep -aqE "UEFI:[[:space:]]+2\." \
       && echo "$UEFI64_HELLO_OUT" | grep -aqE "RAM:[[:space:]]+[0-9]+ MB"; then
        ok "QEMU AArch64 + EDK2 booted uefi_hello_arm64.efi and reported aarch64, firmware, UEFI rev, and RAM"
    else
        fail "QEMU AArch64 + EDK2 uefi_hello_arm64 boot failed (out=$(echo "$UEFI64_HELLO_OUT" | tr '\n' ' ' | tail -c 200))"
    fi

    write_uefi_app_src "$TMP/uefi_a64_app.lm" 'unsafe { asm("nop; dsb sy; isb"); }' "UEFI_ARM64_APP_DONE"
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_a64_app.lm" -o "$TMP/uefi_a64_app.efi" >/dev/null
    run_uefi_arm64_qemu "$TMP/uefi_a64_app.efi" "$TMP/uefi_a64_app.log" "UEFI_ARM64_APP_DONE"
    UEFI64_OUT="$(tr -d '\r' < "$TMP/uefi_a64_app.log")"
    if echo "$UEFI64_OUT" | grep -aqF "55" \
       && echo "$UEFI64_OUT" | grep -aqF "5050" \
       && echo "$UEFI64_OUT" | grep -aqF "1,2,3,5,8,9," \
       && echo "$UEFI64_OUT" | grep -aqF -- "-9223372036854775808" \
       && echo "$UEFI64_OUT" | grep -aqF "18446744073709551615" \
       && echo "$UEFI64_OUT" | grep -aqF "3.14159" \
       && echo "$UEFI64_OUT" | grep -aqF "true" \
       && echo "$UEFI64_OUT" | grep -aqF "false" \
       && echo "$UEFI64_OUT" | grep -aqF "uefi_str=42" \
       && echo "$UEFI64_OUT" | grep -aqF "57" \
       && echo "$UEFI64_OUT" | grep -aqF "sb:77" \
       && echo "$UEFI64_OUT" | grep -aqF "99" \
       && echo "$UEFI64_OUT" | grep -aqF "_CHUNK_OK" \
       && echo "$UEFI64_OUT" | grep -aqF "UEFI_ARM64_APP_DONE"; then
        ok "QEMU AArch64 + EDK2 ran full Luma app (slices, f64, str, Vec, Map, Set, StringBuilder, split, asm)"
    else
        fail "QEMU AArch64 + EDK2 full Luma app output mismatch"
    fi

    cat > "$TMP/uefi_a64_trap.lm" <<'EOF'
function overflowIt(x: u8): u8 { return x + 10; }
function main() {
    const a: u8 = 250;
    println(overflowIt(a));
}
EOF
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_a64_trap.lm" -o "$TMP/uefi_a64_trap.efi" >/dev/null

    cat > "$TMP/uefi_a64_panic.lm" <<'EOF'
function failNow() { panic("uefi arm64 boom"); }
function main() { failNow(); }
EOF
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_a64_panic.lm" -o "$TMP/uefi_a64_panic.efi" >/dev/null

    # Inspect each StartImage result directly. The boot manager's diagnostic
    # text depends on the firmware build and can describe a different image.
    cat > "$TMP/uefi_a64_abort.lm" <<'EOF'
import * as uefi from "uefi";
function main() {
    println("ABORT_TEST_START");
    const trap = uefi.bootImage("/EFI/BOOT/uefi_a64_trap.efi", "");
    print("TRAP_STATUS="); println(trap as u64);
    const status = uefi.bootImage("/EFI/BOOT/uefi_a64_panic.efi", "");
    print("PANIC_STATUS="); println(status as u64);
    uefi.shutdown();
}
EOF
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_a64_abort.lm" -o "$TMP/uefi_a64_abort.efi" >/dev/null
    ABORT_LOG="$TMP/uefi_a64_abort.log"
    run_uefi_arm64_qemu "$TMP/uefi_a64_abort.efi" "$ABORT_LOG" "PANIC_STATUS=[0-9]+\s" \
        "$TMP/uefi_a64_trap.efi" "$TMP/uefi_a64_panic.efi"
    EFI_ABORTED=9223372036854775829  # EFIERR(21) = 0x8000000000000015
    ABORT_OUT="$(tr -d '\r' < "$ABORT_LOG")"
    # CI extracts one line per failure. Include the actual status or boot error.
    ABORT_DIAG="$(cat "$ABORT_LOG" "$ABORT_LOG.stderr" | LC_ALL=C tr -cs '[:print:]' ' ' | tail -c 500)"
    if grep -aqF "error: integer overflow at" <<< "$ABORT_OUT" &&
       grep -axqF "TRAP_STATUS=$EFI_ABORTED" <<< "$ABORT_OUT"; then
        ok "QEMU AArch64 + EDK2 UEFI runtime trap prints error and returns EFI_ABORTED cleanly"
    else
        fail "QEMU AArch64 + EDK2 UEFI runtime trap failed: $ABORT_DIAG"
    fi
    if grep -axqF "error: panic: uefi arm64 boom at $TMP/uefi_a64_panic.lm:1:22" <<< "$ABORT_OUT" &&
       grep -axqF "PANIC_STATUS=$EFI_ABORTED" <<< "$ABORT_OUT"; then
        ok "QEMU AArch64 + EDK2 UEFI panic(\"msg\") prints error and returns EFI_ABORTED cleanly"
    else
        fail "QEMU AArch64 + EDK2 UEFI panic failed: $ABORT_DIAG"
    fi
fi

# 14c. UEFI Tier 2 interactive console, keyboard input, sleepMs, and shutdown (x86_64 + AArch64)
if command -v python3 >/dev/null 2>&1 \
   && command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ] \
   && command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ]; then
    cat > "$TMP/uefi_t2.lm" <<'EOF'
import * as uefi from "uefi";

function main() {
    uefi.clear();
    uefi.enableCursor(false);
    uefi.setColor(10, 0);
    uefi.setCursor(0, 0);
    println("TIER2_START");
    print("READKEY="); println(uefi.readKey());
    uefi.sleepMs(20);
    println("WAITKEY_READY");
    print("WAITKEY="); println(uefi.waitKey());
    uefi.enableCursor(true);
    uefi.setColor(7, 0);
    println("SHUTTING_DOWN");
    uefi.shutdown();
}
EOF
    "$LUMA" build --target uefi "$TMP/uefi_t2.lm" -o "$TMP/uefi_t2_x64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_t2.lm" -o "$TMP/uefi_t2_a64.efi" >/dev/null
    if python3 - "$TMP" "$TMP/uefi_t2_x64.efi" "$TMP/uefi_t2_a64.efi" "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, sys, tempfile

tmp_dir, x64_efi, a64_efi, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:8]
sys.path.insert(0, tmp_dir)
import uefi_qemu

def run_one(arch, efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        fw_c, fw_v = (ovmf_c, ovmf_v) if arch == "x64" else (aavmf_c, aavmf_v)
        rc, txt = uefi_qemu.run_pty(
            arch, fw_c, fw_v, esp,
            trigger_text="WAITKEY_READY", done_text="WAITKEY=113",
            send_bytes=b"q", timeout=45.0, label=f"tier2_{arch}",
        )
        assert rc == 0, f"{arch} did not power off cleanly: rc={rc} out={txt[-300:]!r}"
        for pat in ("TIER2_START", "READKEY=-1", "WAITKEY=113", "SHUTTING_DOWN"):
            assert pat in txt, f"{arch} missing {pat} in {txt[-300:]!r}"
    finally:
        shutil.rmtree(esp, ignore_errors=True)

run_one("x64", x64_efi)
run_one("a64", a64_efi)
PYEOF
    then
        ok "QEMU x86_64 + AArch64 UEFI console, readKey/waitKey, sleepMs, and clean shutdown (rc=0)"
    else
        fail "QEMU UEFI Tier 2 interactive/shutdown test failed"
    fi
fi

# 14d. UEFI Tier 3 ESP filesystem, cmdline, and image chainloading (x86_64 + AArch64)
if command -v python3 >/dev/null 2>&1 \
   && command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ] \
   && command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ]; then
    cat > "$TMP/uefi_t3_child.lm" <<'EOF'
import * as uefi from "uefi";

function main() {
    println("CHILD_CMD=" + uefi.cmdline());
    println("CHILD_CFG=" + (uefi.readFile("/boot.cfg") ?? "ERR"));
    const empty = uefi.readFile("/empty.txt") ?? "ERR_EMPTY";
    print("CHILD_EMPTY="); println(empty.len());
    const big = uefi.readFile("/big.txt") ?? "ERR_BIG";
    print("CHILD_BIG="); println(big.len());
}
EOF
    cat > "$TMP/uefi_t3_parent.lm" <<'EOF'
import * as uefi from "uefi";

function main() {
    print("EX_OK="); println(uefi.fileExists("/boot.cfg"));
    print("EX_NO="); println(uefi.fileExists("/missing.txt"));
    print("SZ_CFG="); println(uefi.fileSize("/boot.cfg"));
    print("SZ_BIG="); println(uefi.fileSize("/big.txt"));
    println("READ_OK=" + (uefi.readFile("/boot.cfg") ?? "ERR"));
    println("READ_NO=" + (uefi.readFile("/missing.txt") ?? "NONE"));
    const st = uefi.bootImage("/EFI/BOOT/child.efi", "root=/dev/vda2 initrd=\\initrd.img quiet");
    print("CHAIN_OK="); println(st);
    const bad = uefi.bootImage("/EFI/BOOT/nope.efi", "");
    print("CHAIN_BAD="); println(bad != 0);
    uefi.shutdown();
}
EOF
    "$LUMA" build --target uefi "$TMP/uefi_t3_child.lm" -o "$TMP/uefi_t3_child_x64.efi" >/dev/null
    "$LUMA" build --target uefi "$TMP/uefi_t3_parent.lm" -o "$TMP/uefi_t3_parent_x64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_t3_child.lm" -o "$TMP/uefi_t3_child_a64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_t3_parent.lm" -o "$TMP/uefi_t3_parent_a64.efi" >/dev/null
    if python3 - "$TMP" "$TMP/uefi_t3_parent_x64.efi" "$TMP/uefi_t3_child_x64.efi" \
                 "$TMP/uefi_t3_parent_a64.efi" "$TMP/uefi_t3_child_a64.efi" \
                 "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, sys, tempfile

tmp_dir, px64, cx64, pa64, ca64, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:10]
sys.path.insert(0, tmp_dir)
import uefi_qemu

def run_one(arch, parent_efi, child_efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(parent_efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        shutil.copy(child_efi, f"{esp}/EFI/BOOT/child.efi")
        open(f"{esp}/boot.cfg", "wb").write(b"hello-uefi-fs")
        open(f"{esp}/empty.txt", "wb").write(b"")
        open(f"{esp}/big.txt", "wb").write(b"A" * 5000)
        fw_c, fw_v = (ovmf_c, ovmf_v) if arch == "x64" else (aavmf_c, aavmf_v)
        rc, txt, err = uefi_qemu.run_batch(arch, fw_c, fw_v, esp_dir=esp, label=f"tier3_{arch}")
        assert rc == 0, f"{arch} rc={rc} stderr={err[-200:]!r}"
        for pat in (
            "EX_OK=true", "EX_NO=false", "SZ_CFG=13", "SZ_BIG=5000",
            "READ_OK=hello-uefi-fs", "READ_NO=NONE",
            "CHILD_CMD=root=/dev/vda2 initrd=\\initrd.img quiet",
            "CHILD_CFG=hello-uefi-fs", "CHILD_EMPTY=0", "CHILD_BIG=5000",
            "CHAIN_OK=0", "CHAIN_BAD=true",
        ):
            assert pat in txt, f"{arch} missing {pat} in:\n{txt}"
    finally:
        shutil.rmtree(esp, ignore_errors=True)

run_one("x64", px64, cx64)
run_one("a64", pa64, ca64)
PYEOF
    then
        ok "QEMU x86_64 + AArch64 UEFI ESP filesystem (fileExists/fileSize/readFile), cmdline, and bootImage chainload"
    else
        fail "QEMU UEFI Tier 3 filesystem/chainload test failed"
    fi
fi

# 14e. UEFI Tier 4 GOP graphics, page allocator, locateProtocol, RTC clock, and ExitBootServices (x86_64 + AArch64)
T4_E0101_OK=1
for expr in \
    'const _ = uefi.gopFramebuffer();' \
    'const _ = uefi.allocatePages(1);' \
    'uefi.freePages(0, 1);' \
    'const _ = uefi.exitBootServices();' \
    'const _ = uefi.locateProtocol(0, 0);'; do
    printf 'import * as uefi from "uefi";\nfunction main() { %s }\n' "$expr" > "$TMP/uefi_t4_unsafe.lm"
    ERR_T4="$("$LUMA" check --target uefi "$TMP/uefi_t4_unsafe.lm" 2>&1 || true)"
    if ! echo "$ERR_T4" | grep -q "error\[E0101\]"; then
        T4_E0101_OK=0
    fi
done
if [ "$T4_E0101_OK" -eq 1 ]; then
    ok "UEFI Tier 4 unsafe operations enforce E0101 outside unsafe (gopFramebuffer/allocatePages/freePages/exitBootServices/locateProtocol)"
else
    fail "UEFI Tier 4 E0101 unsafe gating check failed"
fi

if command -v python3 >/dev/null 2>&1 \
   && command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ] \
   && command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ]; then
    cat > "$TMP/uefi_t4.lm" <<'EOF'
import * as uefi from "uefi";

function main() {
    const w = uefi.gopWidth();
    const h = uefi.gopHeight();
    const stride = uefi.gopStride();
    const fmt = uefi.gopPixelFormat();
    const sz = uefi.gopSize();
    let fb: i64 = 0;
    unsafe { fb = uefi.gopFramebuffer(); }
    print("GOP_OK="); println(w > 0 && h > 0 && stride >= w && fmt >= 0 && sz > 0 && fb != 0);

    uefi.gopFillRect(0, 0, 16, 16, 0x112233);
    let px: i64 = 0;
    unsafe { px = memRead32(fb) as i64; }
    print("GOP_PX="); println(px);

    let pg: i64 = 0;
    let rd: i64 = 0;
    unsafe {
        pg = uefi.allocatePages(4);
        memWrite(pg, 0x123456789ABCDEF);
        rd = memRead(pg);
        uefi.freePages(pg, 4);
    }
    print("PG_OK="); println(pg != 0 && (pg & 4095) == 0 && rd == 0x123456789ABCDEF);

    let gopPtr: i64 = 0;
    unsafe { gopPtr = uefi.locateProtocol(0x4A3823DC9042A9DE, 0x6A5180D0DE7AFB96); }
    print("LOC_OK="); println(gopPtr != 0);

    const yr = uefi.timeYear();
    const mo = uefi.timeMonth();
    const dy = uefi.timeDay();
    const hr = uefi.timeHour();
    const mi = uefi.timeMinute();
    const sc = uefi.timeSecond();
    print("RTC_OK="); println(yr >= 2024 && mo >= 1 && mo <= 12 && dy >= 1 && dy <= 31 && hr >= 0 && hr <= 23 && mi >= 0 && mi <= 59 && sc >= 0 && sc <= 59);

    let ebs: i64 = -1;
    unsafe { ebs = uefi.exitBootServices(); }
    if (ebs != 0) {
        println("EBS_FAIL");
        return;
    }
    uefi.shutdown();
}
EOF
    "$LUMA" build --target uefi "$TMP/uefi_t4.lm" -o "$TMP/uefi_t4_x64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_t4.lm" -o "$TMP/uefi_t4_a64.efi" >/dev/null
    if python3 - "$TMP" "$TMP/uefi_t4_x64.efi" "$TMP/uefi_t4_a64.efi" "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, sys, tempfile

tmp_dir, x64_efi, a64_efi, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:8]
sys.path.insert(0, tmp_dir)
import uefi_qemu

def run_one(arch, efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        fw_c, fw_v = (ovmf_c, ovmf_v) if arch == "x64" else (aavmf_c, aavmf_v)
        rc, txt, err = uefi_qemu.run_batch(
            arch, fw_c, fw_v, esp_dir=esp, ramfb=True, no_reboot=True, label=f"tier4_{arch}",
        )
        assert rc == 0, f"{arch} rc={rc} out={txt} stderr={err[-200:]!r}"
        assert "EBS_FAIL" not in txt, f"{arch} exitBootServices failed"
        for pat in ("GOP_OK=true", "GOP_PX=1122867", "PG_OK=true", "LOC_OK=true", "RTC_OK=true"):
            assert pat in txt, f"{arch} missing {pat} in:\n{txt}"
    finally:
        shutil.rmtree(esp, ignore_errors=True)

run_one("x64", x64_efi)
run_one("a64", a64_efi)
PYEOF
    then
        ok "QEMU x86_64 + AArch64 UEFI GOP (ramfb + gopFillRect pixel check), pages, locateProtocol, RTC, and ExitBootServices"
    else
        fail "QEMU UEFI Tier 4 GOP/pages/RTC/ExitBootServices test failed"
    fi
fi

# 14f. UEFI Tier 5 ESP write/dir/binary, GOP modes, console geometry, watchdog, NVRAM vars, configTable, freestanding guards, and pure stdlib (x86_64 + AArch64)
T5_GUARD_OK=1
for tgt in uefi uefi-arm64; do
    printf 'import * as uefi from "uefi";\nfunction main() { const _ = uefi.configTable(0, 0); }\n' > "$TMP/uefi_t5_unsafe.lm"
    ERR_T5="$("$LUMA" check --target "$tgt" "$TMP/uefi_t5_unsafe.lm" 2>&1 || true)"
    if ! echo "$ERR_T5" | grep -q "error\[E0101\]"; then
        T5_GUARD_OK=0
    fi
    for snippet in \
        'import net from "net"; function main() { const _ = net.tcpListen(8080); }' \
        'import net from "net"; function main() { const _ = net.epollCreate(); }' \
        'import net from "net"; function main() { const _ = net.shutdown(0, 2); }' \
        'import os from "os"; function main() { const _ = os.kill(1, 9); }' \
        'import os from "os"; function main() { const _ = os.platform(); }' \
        'import os from "os"; function main() { const _ = os.arch(); }' \
        'import os from "os"; function main() { const _ = os.tempDir(); }' \
        'import rand from "rand"; function main() { const _ = rand.secureU64(); }'; do
        printf '%s\n' "$snippet" > "$TMP/uefi_t5_hosted.lm"
        ERR_H="$("$LUMA" check --target "$tgt" "$TMP/uefi_t5_hosted.lm" 2>&1 || true)"
        if ! echo "$ERR_H" | grep -q "error\[E0501\]"; then
            T5_GUARD_OK=0
        fi
    done
done
for expr in \
    'const _ = uefi.writeFile("/a", "b");' \
    'const _ = uefi.listDir("/");' \
    'const _ = uefi.getVar("k");' \
    'const _ = uefi.setWatchdog(0);' \
    'const _ = uefi.gopSetMode(0);' \
    'const _ = uefi.consoleCols();'; do
    printf 'import * as uefi from "uefi";\nfunction main() { %s }\n' "$expr" > "$TMP/uefi_t5_nonuefi.lm"
    ERR_NU="$("$LUMA" check --target x86_64 "$TMP/uefi_t5_nonuefi.lm" 2>&1 || true)"
    if ! echo "$ERR_NU" | grep -q "error\[E0501\]"; then
        T5_GUARD_OK=0
    fi
done
if [ "$T5_GUARD_OK" -eq 1 ]; then
    ok "UEFI Tier 5 freestanding E0501/E0101 guards enforce across uefi, uefi-arm64, and hosted x86_64"
else
    fail "UEFI Tier 5 freestanding E0501/E0101 guard check failed"
fi

# Native x86_64 SHA-256 / HMAC-SHA256 / MD5 stack alignment regression check
cat > "$TMP/sha_align.lm" <<'EOF'
import crypto from "crypto";
function main() {
    println(crypto.sha256("luma-uefi"));
    println(crypto.hmacSha256("key", "luma-uefi"));
    println(crypto.md5("luma-uefi"));
}
EOF
"$LUMA" build "$TMP/sha_align.lm" -o "$TMP/sha_align" >/dev/null
SHA_OUT="$("$TMP/sha_align")"
if echo "$SHA_OUT" | grep -qF "6908ea464973b93d4f1923ff16be9949cbebdf25933a3b2915a38f7019005a43" \
   && echo "$SHA_OUT" | grep -qF "af19d491f20bd548a627d1a5e18f20bb839ae6fd2501261f624841821e477019" \
   && echo "$SHA_OUT" | grep -qF "fb55f526fc98542c9445890635190044"; then
    ok "Native x86_64 crypto.sha256 / hmacSha256 / md5 stack alignment & digests verified"
else
    fail "Native x86_64 crypto.sha256 / hmacSha256 / md5 regression check failed"
fi

if command -v python3 >/dev/null 2>&1 \
   && command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ] \
   && command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ] \
   && command -v mkfs.vfat >/dev/null 2>&1 && command -v mcopy >/dev/null 2>&1 && command -v mmd >/dev/null 2>&1 && command -v mtype >/dev/null 2>&1; then
    cat > "$TMP/uefi_t5.lm" <<'EOF'
import * as uefi from "uefi";
import rand from "rand";
import crypto from "crypto";
import encoding from "encoding";
import json from "json";
import regex from "regex";
import path from "path";
import math from "math";
import os from "os";

function failUefi(msg: str) {
    println("T5_FAIL:" + msg);
    uefi.shutdown();
}

function chk(cond: bool, msg: str) {
    if (!cond) { failUefi(msg); }
}

function main() {
    // Console geometry & watchdog
    const cols = uefi.consoleCols();
    const rows = uefi.consoleRows();
    chk(cols >= 40 && rows >= 15, "con_geom");
    chk(uefi.setWatchdog(0), "wdog_0");
    chk(!uefi.setWatchdog(-1), "wdog_neg");
    println("T5_CON_WDOG=OK");

    // GOP mode enumeration & switching
    const gmc = uefi.gopModeCount();
    const cur = uefi.gopMode();
    chk(gmc >= 1 && cur >= 0 && cur < gmc, "gop_cnt");
    chk(uefi.gopModeWidth(cur) == uefi.gopWidth() && uefi.gopModeHeight(cur) == uefi.gopHeight(), "gop_cur_dims");
    chk(uefi.gopModeWidth(-1) == 0 && uefi.gopModeHeight(gmc + 5) == 0 && !uefi.gopSetMode(-1), "gop_oob");
    if (gmc > 1) {
        let nextM: i64 = 0;
        if (cur == 0) { nextM = 1; }
        const ew = uefi.gopModeWidth(nextM);
        const eh = uefi.gopModeHeight(nextM);
        chk(uefi.gopSetMode(nextM), "gop_set");
        chk(uefi.gopMode() == nextM && uefi.gopWidth() == ew && uefi.gopHeight() == eh, "gop_switched");
    }
    uefi.gopFillRect(0, 0, 8, 8, 0x00224466);
    println("T5_GOP_MODES=OK");

    // ESP mkdir, writeFile, truncate overwrite, empty write, binary bytes, listDir, removeFile
    chk(uefi.mkdir("/t5dir"), "mkdir");
    chk(uefi.writeFile("/t5dir/a.txt", "longer-initial-content"), "write_long");
    chk(uefi.fileSize("/t5dir/a.txt") == 22, "size_long");
    chk(uefi.writeFile("/t5dir/a.txt", "short"), "write_short");
    chk(uefi.fileSize("/t5dir/a.txt") == 5, "size_short");
    const aTxt = uefi.readFile("/t5dir/a.txt");
    chk(aTxt != null && aTxt == "short", "read_short");
    chk(uefi.writeFile("/t5dir/e.txt", ""), "write_empty");
    chk(uefi.fileSize("/t5dir/e.txt") == 0, "size_empty");
    const wbuf: u8[6] = [0xDE, 0x00, 0xAD, 0xFF, 0x00, 0x42];
    chk(uefi.writeFileBytes("/t5dir/b.bin", wbuf, 6) == 6, "write_bytes");
    let rbuf: u8[8] = [0, 0, 0, 0, 0, 0, 0, 0];
    chk(uefi.readFileBytes("/t5dir/b.bin", rbuf) == 6, "read_bytes");
    chk(rbuf[0] == 0xDE && rbuf[1] == 0x00 && rbuf[3] == 0xFF && rbuf[5] == 0x42, "bytes_match");
    chk(uefi.readFileBytes("/t5dir/nope.bin", rbuf) == -1, "read_bytes_miss");
    const entries = uefi.listDir("/t5dir");
    let foundA = false;
    let foundB = false;
    let foundDot = false;
    for (let i: i64 = 0; i < entries.len(); i++) {
        const name = entries[i];
        if (name == "a.txt") { foundA = true; }
        if (name == "b.bin") { foundB = true; }
        if (name == "." || name == "..") { foundDot = true; }
    }
    chk(foundA && foundB && !foundDot, "list_dir");
    chk(uefi.removeFile("/t5dir/e.txt") && !uefi.fileExists("/t5dir/e.txt"), "remove_file");
    println("T5_ESP_RW=OK");

    // NVRAM variables & Secure Boot
    chk(!uefi.secureBoot(), "secboot_false");
    chk(uefi.getVar("LumaT5") == null, "var_init_null");
    chk(uefi.setVar("LumaT5", "val-1"), "var_set");
    const v1 = uefi.getVar("LumaT5");
    chk(v1 != null && v1 == "val-1", "var_get");
    chk(uefi.setVar("LumaT5", ""), "var_set_empty");
    const v2 = uefi.getVar("LumaT5");
    chk(v2 != null && v2 == "", "var_get_empty");
    chk(uefi.deleteVar("LumaT5") && uefi.getVar("LumaT5") == null, "var_del");
    chk(uefi.setVar("LumaT5Persist", "REBOOT_OK"), "var_persist_set");
    println("T5_NVRAM=OK");

    // Configuration table (ACPI 2.0 RSDP / SMBIOS)
    let acpi: i64 = 0;
    let smbios: i64 = 0;
    let z: i64 = 1;
    unsafe {
        acpi = uefi.configTable(0x11D3E4F18868E871, -0x7E77C3387FFFDD44);
        smbios = uefi.configTable(0x11D32D88EB9D2D31, 0x4DC13F279000169A);
        z = uefi.configTable(0, 0);
    }
    chk(z == 0 && (acpi != 0 || smbios != 0), "cfg_table");
    if (acpi != 0) {
        let m0: u8 = 0; let m1: u8 = 0; let m2: u8 = 0;
        unsafe {
            m0 = memRead8(acpi + 0);
            m1 = memRead8(acpi + 1);
            m2 = memRead8(acpi + 2);
        }
        chk(m0 == 82 && m1 == 83 && m2 == 68, "acpi_rsdp_magic");
    }
    println("T5_CFGTAB=OK");

    // Pure stdlib on UEFI (rand.seed/i64, Vec.sum, crypto.sha256, encoding, json, regex, path, math, strMark)
    rand.seed(77);
    const r1 = rand.u64();
    const r2 = rand.i64();
    rand.seed(77);
    chk(rand.u64() == r1 && rand.i64() == r2, "rand_det");
    let nums = Vec<i64>.new();
    for (let i: i64 = 1; i <= 50; i++) { nums.push(i); }
    chk(nums.sum() == 1275, "vec_sum");
    chk(crypto.sha256("luma-uefi") == "6908ea464973b93d4f1923ff16be9949cbebdf25933a3b2915a38f7019005a43", "sha256");
    chk(encoding.base64Encode("Luma") == "THVtYQ==", "b64");
    const jv = json.getInt("{\"k\":99}", "k");
    chk(jv != null && jv == 99, "json");
    chk(regex.test("^[a-z]+$", "uefi") && path.join("/a", "b") == "/a/b" && math.sqrt(81.0) == 9.0, "re_path_math");
    let mark: i64[2] = [0, 0];
    os.strMark(mark);
    const tmpStr = "a" + "b";
    chk(tmpStr == "ab", "str_mark");
    os.strRewind(mark);
    println("T5_STDLIB=OK");
    uefi.shutdown();
}
EOF
    cat > "$TMP/uefi_t5_boot2.lm" <<'EOF'
import * as uefi from "uefi";
function main() {
    const v = uefi.getVar("LumaT5Persist");
    if (v != null && v == "REBOOT_OK") {
        println("T5_BOOT2_NVRAM=OK");
        const _ = uefi.deleteVar("LumaT5Persist");
    } else {
        println("T5_BOOT2_NVRAM=FAIL");
    }
    uefi.shutdown();
}
EOF
    "$LUMA" build --target uefi --release "$TMP/uefi_t5.lm" -o "$TMP/uefi_t5_x64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 --release "$TMP/uefi_t5.lm" -o "$TMP/uefi_t5_a64.efi" >/dev/null
    "$LUMA" build --target uefi "$TMP/uefi_t5_boot2.lm" -o "$TMP/uefi_t5_b2_x64.efi" >/dev/null
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_t5_boot2.lm" -o "$TMP/uefi_t5_b2_a64.efi" >/dev/null
    if python3 - "$TMP" "$TMP/uefi_t5_x64.efi" "$TMP/uefi_t5_a64.efi" "$TMP/uefi_t5_b2_x64.efi" "$TMP/uefi_t5_b2_a64.efi" "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, subprocess, sys, tempfile

tmp_dir, x64_efi, a64_efi, x64_b2, a64_b2, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:10]
sys.path.insert(0, tmp_dir)
import uefi_qemu

def run_qemu(arch, img, vars_fd, boot_tag):
    fw_c = ovmf_c if arch == "x64" else aavmf_c
    rc, out, _ = uefi_qemu.run_batch(
        arch, fw_c, vars_fd,
        disk_img=img, ramfb=(arch == "a64"), no_reboot=True,
        snapshot_vars=False, cpu=("cortex-a72" if arch == "a64" else ""),
        x64_cpu_max=True, label=f"tier5_{arch}_{boot_tag}",
    )
    return rc, out

def test_arch(arch, efi1, efi2):
    d = tempfile.mkdtemp()
    try:
        img = f"{d}/esp.img"
        boot_rel = "EFI/BOOT/BOOTX64.EFI" if arch == "x64" else "EFI/BOOT/BOOTAA64.EFI"
        subprocess.run(["dd", "if=/dev/zero", f"of={img}", "bs=1M", "count=16"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["mkfs.vfat", "-F", "16", "-n", "LUMAT5", img], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["mmd", "-i", img, "::/EFI", "::/EFI/BOOT"], check=True)
        subprocess.run(["mcopy", "-i", img, efi1, f"::/{boot_rel}"], check=True)
        vars_src = ovmf_v if arch == "x64" else aavmf_v
        vars_fd = ""
        if vars_src and os.path.exists(vars_src):
            vars_fd = f"{d}/vars.fd"
            shutil.copy2(vars_src, vars_fd)

        rc1, out1 = run_qemu(arch, img, vars_fd, "boot1")
        assert rc1 == 0, f"{arch} boot1 rc={rc1}\n{out1}"
        assert "T5_FAIL:" not in out1, f"{arch} failed:\n{out1}"
        for pat in ("T5_CON_WDOG=OK", "T5_GOP_MODES=OK", "T5_ESP_RW=OK", "T5_NVRAM=OK", "T5_CFGTAB=OK", "T5_STDLIB=OK"):
            assert pat in out1, f"{arch} missing {pat} in:\n{out1}"

        # Host-side FAT verification
        a_out = subprocess.run(["mtype", "-i", img, "::/t5dir/a.txt"], capture_output=True, text=True, check=True).stdout
        assert a_out == "short", f"{arch} FAT a.txt={a_out!r}"
        b_out = subprocess.run(["mtype", "-i", img, "::/t5dir/b.bin"], capture_output=True, check=True).stdout
        assert b_out == bytes([0xDE, 0x00, 0xAD, 0xFF, 0x00, 0x42]), f"{arch} FAT b.bin={b_out!r}"
        assert subprocess.run(["mtype", "-i", img, "::/t5dir/e.txt"], capture_output=True).returncode != 0

        # Boot #2 NVRAM cold-reboot persistence check
        if vars_fd:
            subprocess.run(["mcopy", "-o", "-i", img, efi2, f"::/{boot_rel}"], check=True)
            rc2, out2 = run_qemu(arch, img, vars_fd, "boot2")
            assert rc2 == 0 and "T5_BOOT2_NVRAM=OK" in out2, f"{arch} boot2 NVRAM persist failed:\n{out2}"
    finally:
        shutil.rmtree(d, ignore_errors=True)

test_arch("x64", x64_efi, x64_b2)
test_arch("a64", a64_efi, a64_b2)
PYEOF
    then
        ok "QEMU x86_64 + AArch64 UEFI Tier 5 ESP R/W/dir/binary, GOP modes, console geom, watchdog, NVRAM persistence, configTable & stdlib"
    else
        fail "QEMU UEFI Tier 5 comprehensive test failed"
    fi
else
    MISSING_T5=""
    for tool in python3 qemu-system-x86_64 qemu-system-aarch64 mkfs.vfat mcopy mmd mtype; do
        command -v "$tool" >/dev/null 2>&1 || MISSING_T5="${MISSING_T5:+$MISSING_T5, }$tool"
    done
    [ -n "$OVMF_CODE" ] || MISSING_T5="${MISSING_T5:+$MISSING_T5, }OVMF_CODE"
    [ -n "$AAVMF_CODE" ] || MISSING_T5="${MISSING_T5:+$MISSING_T5, }AAVMF_CODE"
    if [ "${CI:-}" = "true" ] || [ "${LUMA_REQUIRE_TOOLS:-0}" = "1" ]; then
        fail "UEFI Tier 5 boot test missing required tools in CI: $MISSING_T5"
    else
        skip "UEFI Tier 5 boot test (missing: $MISSING_T5)"
    fi
fi
fi # group: uefi

if should_run_group "arm64_freebsd_ts"; then
# 15. ARM64 (linux-arm64 ELF64) & macOS signed Mach-O 64-bit (macos-arm64, macos-x86_64)
"$LUMA" build --target linux-arm64 "$ROOT/examples/scripts/sort.lm" -o "$TMP/sort_a64" >/dev/null
if readelf -h "$TMP/sort_a64" | grep -q "AArch64"; then
    ok "linux-arm64 emits valid static AArch64 ELF64 ($(stat -c%s "$TMP/sort_a64") bytes)"
else
    fail "linux-arm64 ELF64 header invalid"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    A64_SORT_OK=1
    for EX in "$ROOT/examples/scripts/hello.lm" "$ROOT/examples/scripts/fib.lm" "$ROOT/examples/scripts/loops.lm" "$ROOT/examples/scripts/sort.lm" "$ROOT/examples/modules/src/main.lm"; do
        B="$TMP/a64_$(basename "$EX" .lm)"
        "$LUMA" build --target linux-arm64 "$EX" -o "$B" >/dev/null
        if ! run_eq_cmd qemu-aarch64 "$B" -- "$LUMA" "$EX"; then
            A64_SORT_OK=0
        fi
    done
    if [ "$A64_SORT_OK" -eq 1 ]; then
        ok "qemu-aarch64 ran hello, fib, loops, sort, and multi-file modules with identical output to x86_64"
    else
        fail "qemu-aarch64 example output mismatch"
    fi

    for mode in debug release; do
        flags=()
        if [ "$mode" = release ]; then flags=(--release); fi
        case_path="$ROOT/tests/run/arm64/vec_sum_inclusive"
        if "$LUMA" build --target linux-arm64 "${flags[@]}" "$case_path.lm" -o "$TMP/a64_sum" >/dev/null &&
           qemu-aarch64 "$TMP/a64_sum" | cmp - "$case_path.out"; then
            ok "ARM64 inclusive vector sum at i64.MAX ($mode)"
        else
            fail "ARM64 inclusive vector sum at i64.MAX ($mode)"
        fi
    done

    # Verify ARM64 runtime traps (debug + --release + multi-file module path)
    "$LUMA" build --target linux-arm64 "$ROOT/tests/runtime/import_trap.lm" -o "$TMP/a64_itrap" >/dev/null
    "$LUMA" build --release --target linux-arm64 "$ROOT/tests/runtime/import_trap.lm" -o "$TMP/a64_itrap_rel" >/dev/null
    RC1=0; O1="$(qemu-aarch64 "$TMP/a64_itrap" 2>&1)" || RC1=$?
    RC2=0; O2="$(qemu-aarch64 "$TMP/a64_itrap_rel" 2>&1)" || RC2=$?
    if [ "$RC1" -eq 101 ] && echo "$O1" | grep -qF "integer overflow at" && echo "$O1" | grep -qF "grow.lm:5:18" \
       && [ "$RC2" -eq 101 ] && echo "$O2" | grep -qF "in function 'grow'"; then
        ok "qemu-aarch64 multi-file overflow trap (debug + --release, exit 101)"
    else
        fail "qemu-aarch64 trap mismatch: rc1=$RC1 [$O1] rc2=$RC2 [$O2]"
    fi
fi

"$LUMA" build --target macos-arm64 "$ROOT/examples/scripts/sort.lm" -o "$TMP/sort_mac_arm64" >/dev/null
"$LUMA" build --target macos-x86_64 "$ROOT/examples/scripts/sort.lm" -o "$TMP/sort_mac_x64" >/dev/null
if command -v python3 >/dev/null 2>&1 && python3 - "$TMP/sort_mac_arm64" "$TMP/sort_mac_x64" <<'PYEOF'
import hashlib, struct, sys

for path, exp_cpu, exp_page in [(sys.argv[1], 0x0100000C, 0x4000), (sys.argv[2], 0x01000007, 0x1000)]:
    data = open(path, "rb").read()
    magic, cpu, sub, ftype, ncmds, sizeofcmds, flags, _ = struct.unpack_from("<IIIIIIII", data, 0)
    assert magic == 0xFEEDFACF and cpu == exp_cpu and ftype == 2 and ncmds == 11 and flags == 0x00200085
    off = 32; sig_off = sig_sz = None
    for _ in range(ncmds):
        cmd, sz = struct.unpack_from("<II", data, off)
        if cmd == 0x1D:
            sig_off, sig_sz = struct.unpack_from("<II", data, off + 8)
        off += sz
    assert sig_off is not None and sig_off + sig_sz == len(data)
    sb_magic, sb_len, sb_cnt, _, blob_off = struct.unpack_from(">IIIII", data, sig_off)
    assert sb_magic == 0xFADE0CC0 and sb_len == sig_sz and sb_cnt == 1 and blob_off == 20
    cd = sig_off + 20
    cd_magic, _, ver, cflags, hash_off, _, _, n_slots, cl = struct.unpack_from(">IIIIIIIII", data, cd)
    assert cd_magic == 0xFADE0C02 and ver == 0x20400 and cflags == 0x20002 and cl == sig_off
    for s in range(n_slots):
        p0 = s * 4096; p1 = min(p0 + 4096, sig_off)
        assert data[cd + hash_off + s*32 : cd + hash_off + (s+1)*32] == hashlib.sha256(data[p0:p1]).digest()
PYEOF
then
    ok "macos-arm64 ($(stat -c%s "$TMP/sort_mac_arm64") B) and macos-x86_64 ($(stat -c%s "$TMP/sort_mac_x64") B) signed Mach-O 64-bit + SHA-256 verified"
else
    fail "Mach-O 64-bit / SHA-256 signature validation failed"
fi

# 15b. FreeBSD ELF64 targets (freebsd-x86_64 / freebsd-arm64 + full stdlib)
cat > "$TMP/freebsd_full.lm" <<'EOF'
import fs from "fs";
import os from "os";
import net from "net";
import sync from "sync";
import crypto from "crypto";
import time from "time";
import rand from "rand";
import path from "path";

function worker(x: i64): i64 { return x + 1; }
function main() {
    println(os.platform());
    println(os.arch());
    println(os.cpuCount());
    println(os.pid());
    println(os.cwd());
    const _a = os.arg(0);
    const _e = os.env("PATH");
    const _fk = os.fork();
    const _mk = fs.mkdir("/tmp/luma_fbsd_test");
    const _isd = fs.isDir("/tmp/luma_fbsd_test");
    const _ls = fs.listDir("/tmp");
    const _wf = fs.writeFile("/tmp/luma_fbsd_test/a", "hi");
    const _rf = fs.readFile("/tmp/luma_fbsd_test/a");
    const _rl = fs.readLine();
    let buf: u8[32] = [0; 32];
    const _rb = fs.readBytes("/tmp/luma_fbsd_test/a", buf);
    const _wb = fs.writeBytes("/tmp/luma_fbsd_test/a", buf, 2);
    const _ep = net.epollCreate();
    const _wr = net.waitReadable(0, 1);
    const _ub = net.udpBind(0);
    let peer: u8[32] = [0; 32];
    let lens: i64[2] = [0, 0];
    const _urb = net.udpRecvBatch(_ub, buf, peer, lens, 16);
    const _usb = net.udpSendBatch(_ub, buf, peer, lens, 1, 16);
    const _t = sync.spawn(worker, 41);
    const _j = sync.join(_t);
    println(crypto.sha256("abc"));
    println(time.nowNs());
    println(rand.secureU64());
    println(path.join("/tmp", "a"));
}
EOF
"$LUMA" build --target freebsd-x86_64 "$TMP/freebsd_full.lm" -o "$TMP/fbsd_x64" >/dev/null
"$LUMA" build --target freebsd-arm64 "$TMP/freebsd_full.lm" -o "$TMP/fbsd_a64" >/dev/null
"$LUMA" build --target freebsd "$ROOT/examples/scripts/hello.lm" -o "$TMP/fbsd_alias_x64" >/dev/null
"$LUMA" build --target freebsd-aarch64 "$ROOT/examples/scripts/hello.lm" -o "$TMP/fbsd_alias_a64" >/dev/null
if command -v python3 >/dev/null 2>&1 && python3 - "$TMP/fbsd_x64" "$TMP/fbsd_a64" "$TMP/fbsd_alias_x64" "$TMP/fbsd_alias_a64" <<'PYEOF'
import struct, sys

for path, exp_mach in [(sys.argv[1], 62), (sys.argv[2], 183), (sys.argv[3], 62), (sys.argv[4], 183)]:
    data = open(path, "rb").read()
    assert data[:4] == b"\x7fELF", path
    assert data[4] == 2 and data[5] == 1 and data[6] == 1, path
    assert data[7] == 9, f"{path}: expected EI_OSABI=9 (FreeBSD), got {data[7]}"
    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    assert e_type == 2 and e_machine == exp_mach, (path, e_type, e_machine)
assert b"freebsd\x00" in open(sys.argv[1], "rb").read()
assert b"freebsd\x00" in open(sys.argv[2], "rb").read()
PYEOF
then
    ok "freebsd-x86_64 ($(stat -c%s "$TMP/fbsd_x64") B) and freebsd-arm64 ($(stat -c%s "$TMP/fbsd_a64") B) ELF64 (EI_OSABI=9) + full stdlib verified"
else
    fail "FreeBSD ELF64 target validation failed"
fi

# 16. TypeScript syntax features: `function` + `fn` alias, `const`/`let`, `let mut` migration diagnostic, mutable `for (let i of ...)`
cat > "$TMP/ts_syntax.lm" <<'EOF'
fn aliasAdd(a: i64, b: i64): i64 { return a + b; }
function sumRo(xs: readonly i64[]): i64 {
    let s = 0;
    for (const v of xs) { s += v; }
    return s;
}
function bumpFirst(xs: i64[]) { xs[0] += 10; }
function main() {
    const a: i64[3] = [1, 2, 3];
    let b: i64[3] = [1, 2, 3];
    bumpFirst(b);
    let mut = 5;
    mut += 2;
    let jumps = 0;
    for (let i of 0..6) {
        jumps += 1;
        i += 1;
    }
    println(aliasAdd(sumRo(a), sumRo(b)) + mut + jumps);
}
EOF
TS_OUT="$("$LUMA" "$TMP/ts_syntax.lm")"
cat > "$TMP/old_mut_fail.lm" <<'EOF'
function main() { let mut x = 1; println(x); }
EOF
ERR_OLD_MUT="$("$LUMA" check "$TMP/old_mut_fail.lm" 2>&1 || true)"
if [ "$TS_OUT" = "32" ] && echo "$ERR_OLD_MUT" | grep -q "error\[E0002\]: 'let mut' is no longer used"; then
    ok "TypeScript syntax (function/fn alias, const/let, T[N]/T[]/readonly T[], let mut migration error)"
else
    fail "TypeScript syntax test failed (out=[$TS_OUT], err=[$ERR_OLD_MUT])"
fi
fi # group: arm64_freebsd_ts

if should_run_group "net_stdlib_fs_os_ffi"; then
# 17. Built-in "net" module (TCP/UDP/HTTP, `import * as net`, `import { ... } from "net"`, `strEq`)
if python3 -B "$ROOT/tests/net/windows_targets.py" "$LUMA"; then
    ok "Windows API diagnostics, WinSock imports and ARM64 helper calls"
else
    fail "Windows API diagnostics, WinSock imports and ARM64 helper calls"
fi
if python3 "$ROOT/tests/net/native_link.py" "$LUMA"; then
    ok "Hosted Linux socket calls with native dependencies and direct object linking"
else
    fail "Linux socket calls with native linking"
fi
if python3 "$ROOT/tests/net/linux_io.py" "$LUMA" "${REQUIRE_TOOLS_ARGS[@]}"; then
    ok "TCP receive polling, blocking fallback, partial sends and closed peers"
else
    fail "Linux socket I/O or --tcp-spin validation failed"
fi
NET_EXP="$(printf 'PING_TCP_LUMA\ntrue\nPONG_TCP_LUMA\ntrue\nHELLO_UDP_LUMA\ntrue\n40')"
NET_X64_OUT="$("$LUMA" "$ROOT/examples/net_tcp_udp_test.lm")"
if [ "$NET_X64_OUT" = "$NET_EXP" ]; then
    ok "net module TCP + UDP loopback + strEq on x86_64"
else
    fail "net_tcp_udp_test.lm x86_64 mismatch: [$NET_X64_OUT]"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$ROOT/examples/net_tcp_udp_test.lm" -o "$TMP/net_a64" >/dev/null
    NET_A64_OUT="$(qemu-aarch64 "$TMP/net_a64")"
    if [ "$NET_A64_OUT" = "$NET_EXP" ]; then
        ok "net module TCP + UDP loopback + strEq on qemu-aarch64 ($(stat -c%s "$TMP/net_a64") bytes)"
    else
        fail "net_tcp_udp_test.lm qemu-aarch64 mismatch: [$NET_A64_OUT]"
    fi
fi

# Live HTTP/1.1 request/response roundtrip using `import * as net from "net"` (single-request test)
cat > "$TMP/http_loopback.lm" <<'EOF'
import * as net from "net";

function main() {
    const srv = net.tcpListen("127.0.0.1", 18925);
    const cli = net.tcpConnect("127.0.0.1", 18925);
    const conn = net.tcpAccept(srv);
    net.send(cli, "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n");
    const req = net.recv(conn, 4096);
    const resp = "HTTP/1.1 200 OK\r\nContent-Length: 36\r\n\r\nHello from Luma Native HTTP Server!\n";
    net.send(conn, resp);
    const got = net.recv(cli, 4096);
    println(strEq(got, resp));
    net.close(cli);
    net.close(conn);
    net.close(srv);
}
EOF
HTTP_OUT="$("$LUMA" "$TMP/http_loopback.lm")"
if [ "$HTTP_OUT" = "true" ]; then
    ok "HTTP/1.1 loopback roundtrip via 'import * as net from \"net\"'"
else
    fail "HTTP/1.1 loopback test mismatch: [$HTTP_OUT]"
fi

# Verify examples/net_http_server.lm compiles for x86_64, linux-arm64, macos-arm64, and macos-x86_64
"$LUMA" build "$ROOT/examples/net_http_server.lm" -o "$TMP/http_x64" >/dev/null
"$LUMA" build --target macos-arm64 "$ROOT/examples/net_http_server.lm" -o "$TMP/http_mac_a64" >/dev/null
"$LUMA" build --target macos-x86_64 "$ROOT/examples/net_http_server.lm" -o "$TMP/http_mac_x64" >/dev/null
if command -v python3 >/dev/null 2>&1 && python3 - "$TMP/http_mac_a64" "$TMP/http_mac_x64" <<'PYEOF'
import hashlib, struct, sys
for path, exp_cpu in [(sys.argv[1], 0x0100000C), (sys.argv[2], 0x01000007)]:
    data = open(path, "rb").read()
    magic, cpu, _, ftype, ncmds, sizeofcmds, flags, _ = struct.unpack_from("<IIIIIIII", data, 0)
    assert magic == 0xFEEDFACF and cpu == exp_cpu and ftype == 2 and ncmds == 12 and sizeofcmds == 672
    off = 32; sig_off = sig_sz = None; has_data = False
    for _ in range(ncmds):
        cmd, sz = struct.unpack_from("<II", data, off)
        if cmd == 0x19 and data[off+8:off+14] == b"__DATA":
            has_data = True
        elif cmd == 0x1D:
            sig_off, sig_sz = struct.unpack_from("<II", data, off + 8)
        off += sz
    assert has_data and sig_off + sig_sz == len(data)
    cd = sig_off + 20
    _, _, _, _, hash_off, _, _, n_slots, cl = struct.unpack_from(">IIIIIIIII", data, cd)
    assert cl == sig_off
    for s in range(n_slots):
        p0 = s * 4096; p1 = min(p0 + 4096, sig_off)
        assert data[cd + hash_off + s*32 : cd + hash_off + (s+1)*32] == hashlib.sha256(data[p0:p1]).digest()
PYEOF
then
    ok "net_http_server.lm builds for x86_64 ($(stat -c%s "$TMP/http_x64") B), macos-arm64 & macos-x86_64 (__DATA + SHA-256)"
else
    fail "net_http_server.lm Mach-O __DATA / SHA-256 verification failed"
fi

# Net error checks: freestanding kernel rejects net with E0501; unimported tcpListen fails with E0302
cat > "$TMP/net_kern_fail.lm" <<'EOF'
@target("linux-kernel")
import * as net from "net";
function main() { const fd = net.tcpListen(8080); net.close(fd); }
EOF
ERR_NK="$("$LUMA" build "$TMP/net_kern_fail.lm" -o "$TMP/nk.o" 2>&1 || true)"
cat > "$TMP/net_unimp_fail.lm" <<'EOF'
function main() { println(tcpListen(8080)); }
EOF
ERR_NU="$("$LUMA" check "$TMP/net_unimp_fail.lm" 2>&1 || true)"
if echo "$ERR_NK" | grep -q "error\[E0501\]" && echo "$ERR_NU" | grep -q "error\[E0302\]"; then
    ok "net module diagnostics (E0501 on linux-kernel, E0302 when unimported)"
else
    fail "net diagnostics mismatch: nk=[$ERR_NK] nu=[$ERR_NU]"
fi

if python3 "$ROOT/tests/cli/loop_shapes.py" "$LUMA"; then
    ok "x86-64 trial division and decimal loop spellings"
else
    fail "x86-64 loop selection or runtime semantics"
fi

# --no-overflow-checks opt-out: default traps overflow (exit 101); --no-overflow-checks wraps
# arithmetic while keeping array bounds checks and division-by-zero checks ON (x86_64 + arm64)
cat > "$TMP/no_ovf_wrap.lm" <<'EOF'
function main() {
    let a: u8 = 200;
    let b: u8 = 100;
    let c: u8 = a + b;
    println(c);
    let m: i64 = i64.MAX;
    let n: i64 = m + 1;
    println(n);
    let xs = Vec<i64>.new();
    let ys = Vec<u64>.new();
    xs.push(i64.MAX);
    ys.push(u64.MAX);
    for (const i of 0..64) {
        xs.push(1);
        ys.push(1);
    }
    println(xs.sum());
    println(ys.sum());
}
EOF
NO_OVF_DEF_RC=0
"$LUMA" "$TMP/no_ovf_wrap.lm" >/dev/null 2>&1 || NO_OVF_DEF_RC=$?
"$LUMA" build --release --no-overflow-checks "$TMP/no_ovf_wrap.lm" -o "$TMP/no_ovf_x64" >/dev/null
NO_OVF_X64_OUT="$("$TMP/no_ovf_x64")"
NO_OVF_EXP="$(printf '44\n-9223372036854775808\n-9223372036854775745\n63')"
# Bounds check in fused do-while MUST still trap even with --release --no-overflow-checks
"$LUMA" build --release --no-overflow-checks "$ROOT/tests/runtime/index_dowhile.lm" -o "$TMP/dw_no_ovf" >/dev/null
DW_RC=0
"$TMP/dw_no_ovf" >/dev/null 2>&1 || DW_RC=$?
if [ "$NO_OVF_DEF_RC" -eq 101 ] && [ "$NO_OVF_X64_OUT" = "$NO_OVF_EXP" ] && [ "$DW_RC" -eq 101 ]; then
    ok "--no-overflow-checks wraps overflow on x86_64 while default & bounds checks trap (exit 101)"
else
    fail "--no-overflow-checks x86_64 mismatch: def_rc=$NO_OVF_DEF_RC out=[$NO_OVF_X64_OUT] dw_rc=$DW_RC"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 --no-overflow-checks "$TMP/no_ovf_wrap.lm" -o "$TMP/no_ovf_a64" >/dev/null
    NO_OVF_A64_OUT="$(qemu-aarch64 "$TMP/no_ovf_a64")"
    "$LUMA" build --target linux-arm64 --no-overflow-checks "$ROOT/tests/runtime/index_dowhile.lm" -o "$TMP/dw_a64" >/dev/null
    DW_A64_RC=0
    qemu-aarch64 "$TMP/dw_a64" >/dev/null 2>&1 || DW_A64_RC=$?
    if [ "$NO_OVF_A64_OUT" = "$NO_OVF_EXP" ] && [ "$DW_A64_RC" -eq 101 ]; then
        ok "--no-overflow-checks wraps overflow on qemu-aarch64 while bounds checks still trap (exit 101)"
    else
        fail "--no-overflow-checks arm64 mismatch: out=[$NO_OVF_A64_OUT] dw_rc=$DW_A64_RC"
    fi

    for fixture in run/floats regressions/float_across_calls; do
        for profile in "" "--release"; do
            if "$LUMA" build $profile --target linux-arm64 "$ROOT/tests/$fixture.lm" -o "$TMP/floats_a64" >/dev/null &&
                run_eq "$(cat "$ROOT/tests/$fixture.out")" qemu-aarch64 "$TMP/floats_a64"; then
                ok "$fixture (${profile:-debug}) matches expected output on qemu-aarch64"
            else
                fail "$fixture (${profile:-debug}) mismatch on qemu-aarch64"
            fi
        done
    done

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/enums_switch.lm" -o "$TMP/enums_a64" >/dev/null
    if run_eq "$(cat "$ROOT/tests/run/enums_switch.out")" qemu-aarch64 "$TMP/enums_a64"; then
        ok "ARM64 enums, tagged unions and switch statements"
    else
        fail "enum + tagged union + switch suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/structs.lm" -o "$TMP/structs_a64" >/dev/null
    if run_eq "$(cat "$ROOT/tests/run/structs.out")" qemu-aarch64 "$TMP/structs_a64"; then
        ok "ARM64 structs, packed fields and nested aggregates"
    else
        fail "struct + @packed + nested aggregate suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/optionals_result.lm" -o "$TMP/opt_res_a64" >/dev/null
    if run_eq "$(cat "$ROOT/tests/run/optionals_result.out")" qemu-aarch64 "$TMP/opt_res_a64"; then
        ok "ARM64 optional values, type narrowing and error propagation"
    else
        fail "optionals_result suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/strings_mut_struct.lm" -o "$TMP/str_mut_a64" >/dev/null
    if run_eq "$(cat "$ROOT/tests/run/strings_mut_struct.out")" qemu-aarch64 "$TMP/str_mut_a64"; then
        ok "ARM64 UTF-8 strings, numeric conversions and mutable struct parameters"
    else
        fail "strings_mut_struct suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/vec_sb.lm" -o "$TMP/vec_sb_a64" >/dev/null
    if run_eq "$(cat "$ROOT/tests/run/vec_sb.out")" qemu-aarch64 "$TMP/vec_sb_a64"; then
        ok "ARM64 vector and string operations with automatic cleanup"
    else
        fail "vec_sb suite mismatch on qemu-aarch64"
    fi
fi

# Float diagnostics: reject int+float mix, float modulo, and bitwise not on float
FLT_ERR_OK=1
for snippet in \
    'function main() { const x = 1 + 2.5; println(x); }' \
    'function main() { const x = 1.5 % 2.0; println(x); }' \
    'function main() { const x = ~1.5; println(x); }'; do
    printf '%s\n' "$snippet" > "$TMP/flt_bad.lm"
    if "$LUMA" check "$TMP/flt_bad.lm" >/dev/null 2>&1; then
        FLT_ERR_OK=0
    fi
done
if [ "$FLT_ERR_OK" -eq 1 ]; then
    ok "Float diagnostics reject int+float mix, float modulo, and bitwise not (E0401)"
else
    fail "Float diagnostics missed invalid float expression"
fi

# Enum & switch diagnostics: E0404 non-exhaustive switch, wrong payload arity, immutable binding, unknown variant
ENUM_ERR_OK=1
printf 'enum C { A, B, C }\nfunction main() { const x = C.A; switch (x) { case C.A: println(1); } }\n' > "$TMP/enum_exh.lm"
EXH_OUT="$("$LUMA" check "$TMP/enum_exh.lm" 2>&1 || true)"
echo "$EXH_OUT" | grep -q "error\[E0404\]" || ENUM_ERR_OK=0

for snippet in \
    'enum S { Cir(f64) } function main() { const s = S.Cir(1.0, 2.0); }' \
    'enum S { Cir(f64) } function main() { const s = S.Cir(1.0); switch (s) { case S.Cir(a, b): println(a); } }' \
    'enum S { Cir(f64) } function main() { const s = S.Cir(1.0); switch (s) { case S.Cir(r): r = 2.0; } }' \
    'enum A { X } enum B { Y } function main() { const a = A.X; switch (a) { case B.Y: println(1); default: {} } }'; do
    printf '%s\n' "$snippet" > "$TMP/enum_bad.lm"
    if "$LUMA" check "$TMP/enum_bad.lm" >/dev/null 2>&1; then
        ENUM_ERR_OK=0
    fi
done
if [ "$ENUM_ERR_OK" -eq 1 ]; then
    ok "Enum/switch diagnostics enforce exhaustiveness (E0404), payload arity, immutability, and enum match"
else
    fail "Enum/switch diagnostics missed an invalid enum/switch case"
fi

# Struct diagnostics: const/param field immutability (E0201), missing/unknown/duplicate fields
STRUCT_ERR_OK=1
printf 'struct P { x: i64, y: i64 }\nfunction main() { const p = P { x: 1, y: 2 }; p.x = 3; }\n' > "$TMP/st_immut.lm"
ST_IMM_OUT="$("$LUMA" check "$TMP/st_immut.lm" 2>&1 || true)"
echo "$ST_IMM_OUT" | grep -q "error\[E0201\]" || STRUCT_ERR_OK=0

for snippet in \
    'struct P { x: i64, y: i64 } function f(p: P) { p.x = 1; }' \
    'struct P { x: i64, y: i64 } function main() { const p = P { x: 1 }; }' \
    'struct P { x: i64, y: i64 } function main() { const p = P { x: 1, z: 2 }; }' \
    'struct P { x: i64, y: i64 } function main() { const p = P { x: 1, x: 2, y: 3 }; }' \
    'struct P { x: i64 } function main() { const p = P { x: 1 }; println(p.z); }'; do
    printf '%s\n' "$snippet" > "$TMP/st_bad.lm"
    if "$LUMA" check "$TMP/st_bad.lm" >/dev/null 2>&1; then
        STRUCT_ERR_OK=0
    fi
done
if [ "$STRUCT_ERR_OK" -eq 1 ]; then
    ok "Struct diagnostics enforce const/param immutability (E0201) and missing/unknown/duplicate fields"
else
    fail "Struct diagnostics missed an invalid struct program"
fi

# Runtime panic("msg") across x86_64 (multi-core/single-core/release), qemu-aarch64, UEFI, and linux-kernel (ud2)
cat > "$TMP/panic_rt.lm" <<'EOF'
function main() {
    panic("fatal invariant broken");
}
EOF
PANIC_X64_RC=0
PANIC_X64_OUT="$("$LUMA" "$TMP/panic_rt.lm" 2>&1)" || PANIC_X64_RC=$?
PANIC_X64S_RC=0
PANIC_X64S_OUT="$("$LUMA" --single-core "$TMP/panic_rt.lm" 2>&1)" || PANIC_X64S_RC=$?
"$LUMA" build --release "$TMP/panic_rt.lm" -o "$TMP/panic_rel" >/dev/null
PANIC_REL_RC=0
PANIC_REL_OUT="$("$TMP/panic_rel" 2>&1)" || PANIC_REL_RC=$?
if [ "$PANIC_X64_RC" -eq 101 ] && [ "$PANIC_X64S_RC" -eq 101 ] && [ "$PANIC_REL_RC" -eq 101 ] \
   && echo "$PANIC_X64_OUT" | grep -q "error: panic: fatal invariant broken" \
   && echo "$PANIC_REL_OUT" | grep -q "error: panic: fatal invariant broken"; then
    ok "panic(\"msg\") prints stderr message and exits 101 on x86_64 (default, --single-core, --release)"
else
    fail "panic x86_64 mismatch: rc=$PANIC_X64_RC/$PANIC_X64S_RC/$PANIC_REL_RC out=[$PANIC_X64_OUT]"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/panic_rt.lm" -o "$TMP/panic_a64" >/dev/null
    PANIC_A64_RC=0
    PANIC_A64_OUT="$(qemu-aarch64 "$TMP/panic_a64" 2>&1)" || PANIC_A64_RC=$?
    if [ "$PANIC_A64_RC" -eq 101 ] && echo "$PANIC_A64_OUT" | grep -q "error: panic: fatal invariant broken"; then
        ok "panic(\"msg\") prints stderr message and exits 101 on qemu-aarch64"
    else
        fail "panic arm64 mismatch: rc=$PANIC_A64_RC out=[$PANIC_A64_OUT]"
    fi
fi

cat > "$TMP/panic_uefi.lm" <<'EOF'
@target("uefi")
function main() { panic("uefi boom"); }
EOF
cat > "$TMP/panic_kern.lm" <<'EOF'
@target("linux-kernel")
export function kpanic(): i64 { panic("kern boom"); return 0; }
EOF
"$LUMA" build "$TMP/panic_uefi.lm" -o "$TMP/panic_uefi.efi" >/dev/null
"$LUMA" build "$TMP/panic_kern.lm" -o "$TMP/panic_kern.o" >/dev/null
if [ -s "$TMP/panic_uefi.efi" ] && objdump -d "$TMP/panic_kern.o" | grep -q "ud2"; then
    ok "panic(\"msg\") compiles cleanly for UEFI (.efi) and emits ud2 on linux-kernel"
else
    fail "panic UEFI/kernel check failed"
fi

# Optionals, narrowing, ??, Result, ?, try/catch, panic diagnostics
OPT_ERR_OK=1
printf 'function f(): Result<i64, i64> { return ok(1); }\nfunction main() { const r = f(); switch (r) { case ok(v): println(v); } }\n' > "$TMP/res_exh.lm"
RES_EXH_OUT="$("$LUMA" check "$TMP/res_exh.lm" 2>&1 || true)"
echo "$RES_EXH_OUT" | grep -q "error\[E0404\]" || OPT_ERR_OK=0

for snippet in \
    'function main() { const p: i64? = 10; println(p + 1); }' \
    'function main() { const x = null; }' \
    'function main() { let p: i64? = 10; if (p != null) { p = null; println(p + 1); } }' \
    'function main() { println(10 ?? 20); }' \
    'function main() { const a: i64? = 1; println(a ?? "bad"); }' \
    'function f(): Result<i64, i64> { return ok(1); } function main() { const x = f()?; println(x); }' \
    'function f(): Result<i64, i64> { return err(1); } function g(): Result<i64, str> { const x = f()?; return ok(x); } function main() {}' \
    'function main() { try { println(1); } catch (e) { println(e); } }' \
    'function a(): Result<i64, i64> { return ok(1); } function b(): Result<i64, str> { return ok(2); } function main() { try { const x = a()?; const y = b()?; println(x + y); } catch (e) { println(1); } }' \
    'function main() { panic(123); }'; do
    printf '%s\n' "$snippet" > "$TMP/opt_bad.lm"
    if "$LUMA" check "$TMP/opt_bad.lm" >/dev/null 2>&1; then
        OPT_ERR_OK=0
    fi
done
if [ "$OPT_ERR_OK" -eq 1 ]; then
    ok "Optional/Result/try/panic diagnostics enforce narrowing, null annotation, ??, E0404, and ?"
else
    fail "Optional/Result/try/panic diagnostics missed an invalid program"
fi

# String OOB runtime traps (s[i] & s.slice(a, b)) on x86_64 and qemu-aarch64
STR_OOB_OK=1
for snippet in \
    'function main() { const s = "abc"; println(s[3]); }' \
    'function main() { const s = "abc"; println(s[-1]); }' \
    'function main() { const s = "abc"; println(s.slice(2, 1)); }' \
    'function main() { const s = "abc"; println(s.slice(0, 4)); }'; do
    printf '%s\n' "$snippet" > "$TMP/str_oob.lm"
    RC_X=0
    OUT_X="$("$LUMA" "$TMP/str_oob.lm" 2>&1)" || RC_X=$?
    if [ "$RC_X" -ne 101 ] || ! echo "$OUT_X" | grep -q "index out of bounds"; then
        STR_OOB_OK=0
    fi
    if command -v qemu-aarch64 >/dev/null 2>&1; then
        "$LUMA" build --target linux-arm64 "$TMP/str_oob.lm" -o "$TMP/str_oob_a64" >/dev/null
        RC_A=0
        OUT_A="$(qemu-aarch64 "$TMP/str_oob_a64" 2>&1)" || RC_A=$?
        if [ "$RC_A" -ne 101 ] || ! echo "$OUT_A" | grep -q "index out of bounds"; then
            STR_OOB_OK=0
        fi
    fi
done
if [ "$STR_OOB_OK" -eq 1 ]; then
    ok "String indexing s[i] and s.slice(a, b) trap out-of-bounds (exit 101) on x86_64 and qemu-aarch64"
else
    fail "String OOB runtime trap failed on x86_64 or qemu-aarch64"
fi

# String & mut struct param diagnostics
STR_ERR_OK=1
for snippet in \
    'function main() { let s = "abc"; s[0] = 65; }' \
    'struct P { x: i64 } function f(mut p: P) { p.x = 1; } function main() { const p = P { x: 0 }; f(p); }' \
    'struct P { x: i64 } function f(mut p: P) { p.x = 1; } function main() { f(P { x: 0 }); }' \
    'struct P { x: i64 } function g(mut p: P) { p.x = 1; } function f(p: P) { g(p); } function main() {}' \
    'function f(mut x: i64) { x = 1; } function main() {}' \
    'function main() { const x = "abc".noSuchMethod(); println(x); }' \
    'function main() { const r = i64.parse(42); }'; do
    printf '%s\n' "$snippet" > "$TMP/str_bad.lm"
    if "$LUMA" check "$TMP/str_bad.lm" >/dev/null 2>&1; then
        STR_ERR_OK=0
    fi
done
if [ "$STR_ERR_OK" -eq 1 ]; then
    ok "String & mut struct diagnostics enforce immutability (E0201), mut struct-only, unknown method, and parse types"
else
    fail "String & mut struct diagnostics missed an invalid program"
fi

# Built-in "fs" and "os" modules on x86_64, qemu-aarch64, macOS, and Windows x86_64 PE32+ (.exe)
if bash "$ROOT/tests/fs/run.sh" "$LUMA"; then
    ok "x86_64 file overwrites, retained strings and I/O errors"
else
    fail "x86_64 file overwrites, retained strings or I/O errors"
fi

cat > "$TMP/fs_os_suite.lm" <<'EOF'
import * as fs from "fs";
import * as os from "os";
import { exists } from "fs";

function roundtrip(path: str, text: str): Result<str, i64> {
    const n = fs.writeFile(path, text)?;
    println("wrote:" + n.toString());
    const content = fs.readFile(path)?;
    return ok(content);
}

function main() {
    const p = "/tmp/luma_test_fs_os_rt.txt";
    println(exists(p));
    try {
        const got = roundtrip(p, "Luma FS+OS\nline2")?;
        println(got);
        println(fs.exists(p));
        const _ = fs.remove(p)?;
        println(fs.exists(p));
    } catch (e) {
        println("err:" + e.toString());
    }
    switch (fs.readFile("/tmp/luma_missing_file_987654.txt")) {
        case ok(_): { println("bad"); }
        case err(e): { println("enoent:" + (e > 0).toString()); }
    }
    println("argc:" + os.argc().toString());
    println("arg1:" + (os.arg(1) ?? "none"));
    println("arg2:" + (os.arg(2) ?? "none"));
    println("arg9:" + (os.arg(9) ?? "none"));
    println("env:" + (os.env("LUMA_FSOS_ENV") ?? "none"));
    println("env0:" + (os.env("LUMA_NO_SUCH_VAR_ZZ") ?? "none"));
    const t1 = os.nowMs();
    const t2 = os.nowMs();
    println("ms:" + (t1 > 1700000000000 && t2 >= t1).toString());
    if ((os.arg(1) ?? "") == "quit") {
        os.exit(42);
    }
}
EOF
FS_EXP="$(printf 'false\nwrote:16\nLuma FS+OS\nline2\ntrue\nfalse\nenoent:true\nargc:3\narg1:one\narg2:two\narg9:none\nenv:okval\nenv0:none\nms:true')"
rm -f /tmp/luma_test_fs_os_rt.txt
"$LUMA" build "$TMP/fs_os_suite.lm" -o "$TMP/fs_os_x64" >/dev/null
FS_X64_OUT="$(LUMA_FSOS_ENV=okval "$TMP/fs_os_x64" one two)"
FS_X64_EX=0
"$TMP/fs_os_x64" quit >/dev/null || FS_X64_EX=$?
if [ "$FS_X64_OUT" = "$FS_EXP" ] && [ "$FS_X64_EX" -eq 42 ]; then
    ok "File operations, command-line arguments and environment variables on x86_64"
else
    fail "fs & os x86_64 mismatch: rc=$FS_X64_EX out=[$FS_X64_OUT]"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    rm -f /tmp/luma_test_fs_os_rt.txt
    "$LUMA" build --target linux-arm64 "$TMP/fs_os_suite.lm" -o "$TMP/fs_os_a64" >/dev/null
    FS_A64_OUT="$(LUMA_FSOS_ENV=okval qemu-aarch64 "$TMP/fs_os_a64" one two)"
    FS_A64_EX=0
    qemu-aarch64 "$TMP/fs_os_a64" quit >/dev/null || FS_A64_EX=$?
    if [ "$FS_A64_OUT" = "$FS_EXP" ] && [ "$FS_A64_EX" -eq 42 ]; then
        ok "File and process operations on ARM64 under QEMU"
    else
        fail "fs & os arm64 mismatch: rc=$FS_A64_EX out=[$FS_A64_OUT]"
    fi
fi

# Extended fs (directories/stat/rename/listDir) & os (pid/sleepMs/cwd/chdir/exec/execOutput) across x86_64, ARM64, macOS, Windows PE32+
cat > "$TMP/fs_os_ext.lm" <<'EOF'
import * as fs from "fs";
import * as os from "os";

function main() {
    const base = "/tmp/luma_test_fsos_ext_dir";
    const _0 = fs.remove(base + "/renamed.txt");
    const _1 = fs.remove(base + "/b.txt");
    const _2 = fs.rmdir(base + "/sub");
    const _3 = fs.rmdir(base);

    try {
        fs.mkdir(base)?;
        fs.mkdir(base + "/sub")?;
        println("isdir:" + fs.isDir(base).toString() + ":" + fs.isFile(base).toString());
        fs.writeFile(base + "/a.txt", "hello world!")?;
        fs.writeFile(base + "/b.txt", "second")?;
        println("isfile:" + fs.isFile(base + "/a.txt").toString() + ":" + fs.isDir(base + "/a.txt").toString());
        const sz = fs.fileSize(base + "/a.txt")?;
        println("fsize:" + sz.toString());
        fs.rename(base + "/a.txt", base + "/renamed.txt")?;
        println("ren:" + fs.exists(base + "/a.txt").toString() + ":" + fs.exists(base + "/renamed.txt").toString());
        const entries = fs.listDir(base);
        let mask = 0;
        for (const e of entries) {
            if (e == "sub") { mask |= 1; }
            if (e == "b.txt") { mask |= 2; }
            if (e == "renamed.txt") { mask |= 4; }
        }
        println("list:" + entries.len().toString() + ":" + mask.toString());
        const orig = os.cwd();
        os.chdir(base)?;
        println("cwd:" + os.cwd().endsWith("luma_test_fsos_ext_dir").toString());
        os.chdir(orig)?;
        fs.remove(base + "/renamed.txt")?;
        fs.remove(base + "/b.txt")?;
        fs.rmdir(base + "/sub")?;
        fs.rmdir(base)?;
        println("clean:" + (!fs.exists(base)).toString());
    } catch (e) {
        println("err:" + e.toString());
    }
    switch (fs.fileSize("/tmp/luma_no_such_size_987")) {
        case ok(_): { println("bad"); }
        case err(e): { println("nofile:" + (e > 0).toString()); }
    }
    println("pid:" + (os.pid() > 0).toString());
    const t0 = os.nowMs();
    os.sleepMs(20);
    println("sleep:" + ((os.nowMs() - t0) >= 15).toString());
    println("exec:" + os.exec("true").toString() + ":" + os.exec("exit 7").toString());
    try {
        const out = os.execOutput("printf '%s' \"$LUMA_EXEC_ENV\"")?;
        println("cap:" + out);
    } catch (e) {
        println("caperr:" + e.toString());
    }
    switch (os.execOutput("exit 42")) {
        case ok(_): { println("bad"); }
        case err(rc): { println("caprc:" + rc.toString()); }
    }
}
EOF
FSE_EXP="$(printf 'isdir:true:false\nisfile:true:false\nfsize:12\nren:false:true\nlist:3:7\ncwd:true\nclean:true\nnofile:true\npid:true\nsleep:true\nexec:0:7\ncap:env_ok_99\ncaprc:42')"
"$LUMA" build "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_x64" >/dev/null
FSE_X64_OUT="$(LUMA_EXEC_ENV=env_ok_99 "$TMP/fs_os_ext_x64")"
if [ "$FSE_X64_OUT" = "$FSE_EXP" ]; then
    ok "Directory operations, file metadata and child processes on x86_64"
else
    fail "extended fs & os x86_64 mismatch: out=[$FSE_X64_OUT]"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_a64" >/dev/null
    FSE_A64_OUT="$(LUMA_EXEC_ENV=env_ok_99 qemu-aarch64 "$TMP/fs_os_ext_a64")"
    if [ "$FSE_A64_OUT" = "$FSE_EXP" ]; then
        ok "Directory operations, file metadata and child processes on ARM64 under QEMU"
    else
        fail "extended fs & os arm64 mismatch: out=[$FSE_A64_OUT]"
    fi
fi

"$LUMA" build --target macos-arm64 "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_mac_a64" >/dev/null
"$LUMA" build --target macos-x86_64 "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_mac_x64" >/dev/null
"$LUMA" build --target windows-x86_64 "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_win.exe" >/dev/null
if python3 - "$TMP/fs_os_ext_win.exe" "$TMP/fs_os_ext_mac_a64" "$TMP/fs_os_ext_mac_x64" <<'PY'
import struct, sys
win_p, mac_a64, mac_x64 = sys.argv[1:4]
assert struct.unpack_from("<II", open(mac_a64, "rb").read(8), 0) == (0xFEEDFACF, 0x0100000C)
assert struct.unpack_from("<II", open(mac_x64, "rb").read(8), 0) == (0xFEEDFACF, 0x01000007)
data = open(win_p, "rb").read()
pe_off = struct.unpack_from("<I", data, 0x3C)[0]
opt = pe_off + 24
opt_sz = struct.unpack_from("<H", data, pe_off + 20)[0]
nsec = struct.unpack_from("<H", data, pe_off + 6)[0]
imp_rva, _ = struct.unpack_from("<II", data, opt + 112 + 8)
secs = []
soff = opt + opt_sz
for i in range(nsec):
    vsz, va, rsz, ra = struct.unpack_from("<IIII", data, soff + 8)
    secs.append((vsz, va, rsz, ra)); soff += 40
def r2o(rva):
    for vsz, va, rsz, ra in secs:
        if va <= rva < va + max(vsz, rsz): return ra + (rva - va)
    raise AssertionError(hex(rva))
orig_ft, _, _, _, ft = struct.unpack_from("<IIIII", data, r2o(imp_rva))
slots = {}
i = 0
while True:
    iv = struct.unpack_from("<Q", data, r2o(orig_ft) + i * 8)[0]
    if iv == 0: break
    end = data.index(b"\0", r2o(iv) + 2)
    slots[ft + i * 8] = data[r2o(iv) + 2:end].decode()
    i += 1
tva, tra, tvsz = secs[0][1], secs[0][3], secs[0][0]
code = data[tra:tra + tvsz]
called = set()
for j in range(len(code) - 5):
    if code[j] == 0xFF and code[j+1] == 0x15:
        tgt = tva + j + 6 + struct.unpack_from("<i", code, j + 2)[0]
        if tgt in slots: called.add(slots[tgt])
need = {
    "CreateDirectoryW", "RemoveDirectoryW", "MoveFileExW", "FindFirstFileW", "FindNextFileW", "FindClose",
    "GetCurrentProcessId", "Sleep", "GetCurrentDirectoryW", "SetCurrentDirectoryW",
    "CreateProcessW", "WaitForSingleObject", "GetExitCodeProcess", "CreatePipe", "SetHandleInformation"
}
missing = need - called
assert not missing, f"missing Win64 IAT calls: {sorted(missing)}"
PY
then
    ok "File and process APIs compile for macOS and Windows with the expected imports"
else
    fail "extended fs & os macOS/Windows cross-build verification failed"
fi

# Freestanding target rejects fs/os with E0501
cat > "$TMP/fs_kern_fail.lm" <<'EOF'
@target("linux-kernel")
import * as fs from "fs";
export function kmain(): i64 { if (fs.exists("/x")) { return 1; } return 0; }
EOF
ERR_FK="$("$LUMA" check "$TMP/fs_kern_fail.lm" 2>&1 || true)"
if echo "$ERR_FK" | grep -q "error\[E0501\]"; then
    ok "fs & os modules rejected on freestanding linux-kernel target (E0501)"
else
    fail "fs freestanding diagnostic missing: $ERR_FK"
fi

# Windows x86_64 PE32+ (.exe) build + full PE32+ / kernel32.dll IAT / RIP-relative call verification
"$LUMA" build --target windows-x86_64 "$ROOT/examples/scripts/hello.lm" -o "$TMP/hello.exe" >/dev/null
"$LUMA" build --target windows-x86_64 "$TMP/fs_os_suite.lm" -o "$TMP/fs_os.exe" >/dev/null
"$LUMA" build --target windows-x86_64 "$ROOT/tests/run/vec_sb.lm" -o "$TMP/vec_sb.exe" >/dev/null
"$LUMA" build --target macos-arm64 "$TMP/fs_os_suite.lm" -o "$TMP/fs_os_mac_a64" >/dev/null
"$LUMA" build --target macos-x86_64 "$TMP/fs_os_suite.lm" -o "$TMP/fs_os_mac_x64" >/dev/null
"$LUMA" build --target windows-x86_64 "$ROOT/tests/run/arm64_loop_near_misses.lm" -o "$TMP/clock.exe" >/dev/null
if python3 - "$TMP/hello.exe" "$TMP/fs_os.exe" "$TMP/vec_sb.exe" "$TMP/clock.exe" <<'PY'
import struct, sys
expected = [
    "ExitProcess", "GetStdHandle", "WriteFile", "CreateFileA", "ReadFile",
    "CloseHandle", "GetFileSize", "GetFileAttributesA", "DeleteFileA",
    "GetCommandLineA", "GetEnvironmentVariableA", "GetSystemTimeAsFileTime", "GetLastError",
    "VirtualAlloc", "VirtualFree"
]
for idx, path in enumerate(sys.argv[1:]):
    data = open(path, "rb").read()
    assert data[:2] == b"MZ"
    pe_off = struct.unpack_from("<I", data, 0x3C)[0]
    assert data[pe_off:pe_off+4] == b"PE\0\0"
    mach, nsec, _, _, _, opt_sz, _ = struct.unpack_from("<HHIIIHH", data, pe_off + 4)
    assert mach == 0x8664 and nsec == 4 and opt_sz == 240
    opt = pe_off + 24
    magic = struct.unpack_from("<H", data, opt)[0]
    entry = struct.unpack_from("<I", data, opt + 16)[0]
    subsys = struct.unpack_from("<H", data, opt + 68)[0]
    assert magic == 0x020B and entry == 0x1000 and subsys == 3
    imp_rva, imp_sz = struct.unpack_from("<II", data, opt + 112 + 8)
    iat_rva, iat_sz = struct.unpack_from("<II", data, opt + 112 + 96)
    secs = []
    soff = opt + opt_sz
    for i in range(nsec):
        name = data[soff:soff+8].rstrip(b"\0").decode()
        vsz, va, rsz, ra = struct.unpack_from("<IIII", data, soff + 8)
        secs.append((name, vsz, va, rsz, ra))
        soff += 40
    assert [s[0] for s in secs] == [".text", ".data", ".idata", ".reloc"]
    _, id_size, id_rva, id_raw_size, id_raw = secs[2]
    _, _, reloc_rva, reloc_size, reloc_raw = secs[3]
    assert 0 < id_size <= id_raw_size and id_raw_size == (id_size + 511) & -512
    assert reloc_rva == id_rva + ((id_size + 4095) & -4096)
    assert reloc_raw == id_raw + id_raw_size and len(data) == reloc_raw + reloc_size
    def r2o(rva):
        for _, vsz, va, rsz, ra in secs:
            if va <= rva < va + max(vsz, rsz): return ra + (rva - va)
        raise AssertionError(hex(rva))
    idt = r2o(imp_rva)
    orig_ft, _, _, name_rva, ft = struct.unpack_from("<IIIII", data, idt)
    assert ft == iat_rva and data[r2o(name_rva):].startswith(b"kernel32.dll\0")
    slots = {}
    wide = ["GetCommandLineW", "WideCharToMultiByte", "MultiByteToWideChar",
            "CreateFileW", "GetFileAttributesW", "DeleteFileW"]
    extra = [(47, "GetEnvironmentVariableW"), (49, "SetConsoleOutputCP")]
    timers = [(50, "QueryPerformanceCounter"), (51, "QueryPerformanceFrequency")]
    for i, fn in [*enumerate(expected), *enumerate(wide, 30), *extra, *timers]:
        iv = struct.unpack_from("<Q", data, r2o(orig_ft) + i * 8)[0]
        assert iv == struct.unpack_from("<Q", data, r2o(ft) + i * 8)[0]
        assert data[r2o(iv) + 2:].startswith(fn.encode() + b"\0")
        slots[iat_rva + i * 8] = fn
    _, tva, _, tra = secs[0][1:5]
    code = data[tra:tra + secs[0][1]]
    called = set()
    for i in range(len(code) - 5):
        if code[i] == 0xFF and code[i+1] == 0x15:
            tgt = tva + i + 6 + struct.unpack_from("<i", code, i + 2)[0]
            if tgt in slots: called.add(slots[tgt])
    assert "ExitProcess" in called and "WriteFile" in called
    if idx == 1:
        # Returned strings grow past the initial slab through the platform allocator.
        unused = {"GetCommandLineA", "CreateFileA", "GetFileAttributesA", "DeleteFileA", "GetEnvironmentVariableA"}
        assert called == (set(expected) - unused) | set(wide) | {name for _, name in extra}, f"unexpected fs/os kernel32 IAT calls: {sorted(called)}"
    elif idx == 3:
        assert {name for _, name in timers} <= called, f"missing Win64 performance counter calls: {sorted(called)}"
    elif idx == 2:
        assert "VirtualAlloc" in called and "VirtualFree" in called, f"missing VirtualAlloc/VirtualFree: {sorted(called)}"
PY
then
    WIN_SZ="$(stat -c%s "$TMP/hello.exe")"
    ok "Windows x64 executable ($WIN_SZ bytes) imports the expected kernel32 functions"
else
    fail "windows-x86_64 PE32+ verification failed"
fi

if python3 "$ROOT/tests/ffi/check_windows.py" "$LUMA"; then
    ok "Win64 DLL imports, multiple import pages, ABI diagnostics and unsafe calls"
else
    fail "Win64 foreign function regression"
fi

# v0.4.2 C/Rust FFI: System V xmm0..xmm7 float ABI, export "C" callbacks, addrOf, fnPtr, .bss in .o, and one-command -l linking
if command -v cc >/dev/null 2>&1; then
    cat > "$TMP/ffi042.c" <<'EOF'
#include <stdint.h>
typedef struct { int64_t x, y, w, h; } Rect;
double c_mix_args(int64_t a, double x, int64_t b, double y, float z,
                  int64_t c, int64_t d, int64_t e, int64_t f, int64_t g) {
    return (double)(a + b + c + d + e + f + g) + x * 2.0 + y + (double)z;
}
void c_mutate_rect(Rect *r, int64_t dx, int64_t dy) { r->x += dx; r->y += dy; r->w *= 2; }
void c_inc_i64(int64_t *p, int64_t delta) { *p += delta; }
double c_run_cb(double (*cb)(int64_t, double, double), int64_t n) {
    double s = 0.0;
    for (int64_t i = 1; i <= n; i++) s += cb(i, 0.25, 2.0);
    return s;
}
EOF
    cc -c "$TMP/ffi042.c" -o "$TMP/ffi042.o"
    cat > "$TMP/ffi042.lm" <<'EOF'
extern "C" function sqrt(x: f64): f64;
extern "C" function pow(a: f64, b: f64): f64;
extern "C" function c_mix_args(a: i64, x: f64, b: i64, y: f64, z: f32,
                               c: i64, d: i64, e: i64, f: i64, g: i64): f64;
extern "C" function c_mutate_rect(r: ptr, dx: i64, dy: i64): void;
extern "C" function c_inc_i64(p: ptr, delta: i64): void;
extern "C" function c_run_cb(cb: ptr, n: i64): f64;

struct Rect { x: i64, y: i64, w: i64, h: i64 }

export "C" function onFrame(frame: i64, dt: f64, scale: f64): f64 {
    return (frame as f64) * dt * scale;
}

function main() {
    let r = Rect { x: 10, y: 20, w: 100, h: 50 };
    let val: i64 = 37;
    let arr: i64[3] = [10, 20, 30];
    unsafe {
        println("libm:" + sqrt(81.0).toString() + "," + pow(2.0, 5.0).toString());
        println("mix:" + c_mix_args(1, 1.5, 2, 0.5, 0.25 as f32, 3, 4, 5, 6, 7).toString());
        c_mutate_rect(addrOf(r), 5, -10);
        c_inc_i64(addrOf(val), 5);
        c_inc_i64(addrOf(arr[1]), 22);
        println("cb:" + c_run_cb(fnPtr(onFrame), 4).toString());
    }
    println("rect:" + r.x.toString() + "," + r.y.toString() + "," + r.w.toString() + "," + r.h.toString());
    println("val:" + val.toString() + ",arr1:" + arr[1].toString());
}
EOF
    "$LUMA" build "$TMP/ffi042.lm" --link "$TMP/ffi042.o" -lm -o "$TMP/ffi042_bin" >/dev/null
    FFI042_OUT="$("$TMP/ffi042_bin")"
    FFI042_EXP="$(printf 'libm:9,32\nmix:31.75\ncb:5\nrect:15,10,200,50\nval:42,arr1:42')"
    "$LUMA" build "$ROOT/examples/scripts/ffi_math.lm" -lm -o "$TMP/ffi_math_bin" >/dev/null
    "$LUMA" check "$ROOT/examples/gui_sdl2/src/main.lm" >/dev/null
    if [ "$FFI042_OUT" = "$FFI042_EXP" ] && "$TMP/ffi_math_bin" | grep -q "hypot(3, 4) = 5"; then
        ok "C interop supports floating-point arguments, callbacks, pointers and native linking"
    else
        fail "v0.4.2 C FFI mismatch: got=[$FFI042_OUT]"
    fi
fi

# addrOf & fnPtr runtime parity on x86_64 and qemu-aarch64 + unsafe gate diagnostics
cat > "$TMP/addr_fn_rt.lm" <<'EOF'
struct Pair { a: i64, b: i64 }
function dummy(): i64 { return 1; }
function main() {
    let p = Pair { a: 11, b: 22 };
    let x: i64 = 55;
    let arr: i64[2] = [100, 200];
    unsafe {
        memWrite(addrOf(p.b), 99);
        memWrite(addrOf(x), 77);
        memWrite(addrOf(arr[1]), 333);
        println((fnPtr(dummy) != 0).toString());
    }
    println(p.a.toString() + "," + p.b.toString() + "," + x.toString() + "," + arr[1].toString());
}
EOF
AF_EXP="$(printf 'true\n11,99,77,333')"
AF_X64="$("$LUMA" "$TMP/addr_fn_rt.lm")"
AF_OK=1
[ "$AF_X64" = "$AF_EXP" ] || AF_OK=0
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/addr_fn_rt.lm" -o "$TMP/addr_fn_a64" >/dev/null
    run_eq "$AF_EXP" qemu-aarch64 "$TMP/addr_fn_a64" || AF_OK=0
fi
for snippet in \
    'function main() { let x = 1; const p = addrOf(x); println(p); }' \
    'function f() {} function main() { const p = fnPtr(f); println(p); }' \
    'function main() { unsafe { const p = addrOf(123); println(p); } }' \
    'function main() { unsafe { const p = fnPtr(noSuchFn); println(p); } }'; do
    printf '%s\n' "$snippet" > "$TMP/af_bad.lm"
    if "$LUMA" check "$TMP/af_bad.lm" >/dev/null 2>&1; then
        AF_OK=0
    fi
done
if [ "$AF_OK" -eq 1 ]; then
    ok "addrOf & fnPtr pass on x86_64 and qemu-aarch64 with E0101 unsafe gating and lvalue checks"
else
    fail "addrOf / fnPtr test failed: x64=[$AF_X64]"
fi

# v0.5.0 Vec<T>, StringBuilder, str.split, fs.readLine: OOB traps, immutability, & stdin line reading
cat > "$TMP/readline_rt.lm" <<'EOF'
import * as fs from "fs";
function main() {
    while (true) {
        const line = fs.readLine();
        if (line == null) { break; }
        println("L:" + line);
    }
    println("EOF");
}
EOF
RL_EXP="$(printf 'L:alpha\nL:beta\nL:gamma\nEOF')"
RL_X64="$(printf 'alpha\r\nbeta\ngamma' | "$LUMA" "$TMP/readline_rt.lm")"
RL_OK=1
[ "$RL_X64" = "$RL_EXP" ] || RL_OK=0
# Boundary check: empty line, exact 255B fast stack line, 256B SB spill line, and >4096B refill line with CRLF
RL_255="$(python3 -c 'print("a"*255, end="")')"
RL_256="$(python3 -c 'print("b"*256, end="")')"
RL_5000="$(python3 -c 'print("c"*5000, end="")')"
RL_LONG_EXP="$(printf 'L:\nL:%s\nL:%s\nL:%s\nEOF' "$RL_255" "$RL_256" "$RL_5000")"
RL_LONG_X64="$(printf '\n%s\r\n%s\r\n%s' "$RL_255" "$RL_256" "$RL_5000" | "$LUMA" "$TMP/readline_rt.lm")"
[ "$RL_LONG_X64" = "$RL_LONG_EXP" ] || RL_OK=0
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/readline_rt.lm" -o "$TMP/readline_a64" >/dev/null
    RL_A64="$(printf 'alpha\r\nbeta\ngamma' | qemu-aarch64 "$TMP/readline_a64")"
    [ "$RL_A64" = "$RL_EXP" ] || RL_OK=0
    RL_LONG_A64="$(printf '\n%s\r\n%s\r\n%s' "$RL_255" "$RL_256" "$RL_5000" | qemu-aarch64 "$TMP/readline_a64")"
    [ "$RL_LONG_A64" = "$RL_LONG_EXP" ] || RL_OK=0
fi
"$LUMA" build --target macos-arm64 "$TMP/readline_rt.lm" -o "$TMP/readline_mac_a64" >/dev/null
"$LUMA" build --target macos-x86_64 "$TMP/readline_rt.lm" -o "$TMP/readline_mac_x64" >/dev/null
"$LUMA" build --target windows-x86_64 "$TMP/readline_rt.lm" -o "$TMP/readline_win.exe" >/dev/null
if [ "$RL_OK" -eq 1 ]; then
    ok "Linux fs.readLine() handles CRLF, long lines and EOF; macOS and Windows builds succeeded"
else
    fail "Linux fs.readLine() mismatch: x64=[$RL_X64] arm64=[${RL_A64:-not run}]"
fi

if python3 - "$TMP/readline_mac_a64" <<'PYEOF'
# Both Darwin read error (carry set) and EOF (zero bytes) must
# reach the same pending-line check, even when cross-compiling.
from pathlib import Path
import struct, sys

data = Path(sys.argv[1]).read_bytes()
# XNU read (3) and read_nocancel (396) have the same carry/EOF contract.
calls = {struct.pack("<II", 0xd2800010 | (n << 5), 0xd4001001) for n in (3, 396)}
matches = [i for i in range(0, len(data) - 7, 4) if data[i:i + 8] in calls]
assert len(matches) == 1, f"expected one Darwin ARM64 stdin read, found {matches}"
read = matches[0]
def target(offset, condition):
    word, = struct.unpack_from("<I", data, offset)
    assert word & 0xff00001f == 0x54000000 | condition
    imm = (word >> 5) & 0x7ffff
    return offset + 4 * ((imm ^ 0x40000) - 0x40000)

# Darwin reports positive errno with carry set. Normalize it, retry EINTR,
# then send EOF and all other errors to the pending-line check.
assert target(read + 8, 3) == read + 16  # b.lo skips negation on success
assert struct.unpack_from("<II", data, read + 12) == (0xcb0003e0, 0xb100101f)
assert target(read + 20, 0) == read - 12  # b.eq refill
assert struct.unpack_from("<I", data, read + 24)[0] == 0xf100001f  # cmp x0, #0
eof = target(read + 28, 13)  # b.le
assert read + 28 < eof < len(data)
assert struct.unpack_from("<I", data, eof)[0] & 0xff00001f == 0xb5000014  # cbnz x20, finish
PYEOF
then
    ok "macOS ARM64 fs.readLine() branches to the pending-line check on error and EOF"
else
    fail "macOS ARM64 fs.readLine() error/EOF code generation"
fi

cat > "$TMP/vec_oob.lm" <<'EOF'
function main() {
    let xs = Vec<i64>.new();
    xs.push(10);
    println(xs[1]);
}
EOF
VOOB_OK=1
RC_VX=0; OUT_VX="$("$LUMA" "$TMP/vec_oob.lm" 2>&1)" || RC_VX=$?
if [ "$RC_VX" -ne 101 ] || ! echo "$OUT_VX" | grep -q "index out of bounds"; then VOOB_OK=0; fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/vec_oob.lm" -o "$TMP/vec_oob_a64" >/dev/null
    RC_VA=0; OUT_VA="$(qemu-aarch64 "$TMP/vec_oob_a64" 2>&1)" || RC_VA=$?
    if [ "$RC_VA" -ne 101 ] || ! echo "$OUT_VA" | grep -q "index out of bounds"; then VOOB_OK=0; fi
fi
for snippet in \
    'function main() { const xs = Vec<i64>.new(); xs.push(1); }' \
    'function main() { const xs = Vec<i64>.new(); xs.clear(); }' \
    'function main() { const xs = Vec<i64>.new(); const p = xs.pop(); }' \
    'function main() { const sb = StringBuilder.new(); sb.append("x"); }' \
    'function main() { const xs = Vec<i64>.new(); xs[0] = 1; }' \
    'function f(mut xs: Vec<i64>) { xs.push(1); } function main() { const xs = Vec<i64>.new(); f(xs); }'; do
    printf '%s\n' "$snippet" > "$TMP/vec_bad.lm"
    if "$LUMA" check "$TMP/vec_bad.lm" >/dev/null 2>&1; then VOOB_OK=0; fi
done
if [ "$VOOB_OK" -eq 1 ]; then
    ok "Vec<T> bounds trap (exit 101, x86_64 + qemu-aarch64) & const immutability diagnostics (E0201)"
else
    fail "Vec<T> OOB trap or immutability check failed"
fi

# v0.5.0 Tooling: `luma test` (@test / test_* / assert), `luma fmt` (--check / --stdin / idempotent), [dependencies.native]
cat > "$TMP/unit_suite.lm" <<'EOF'
function mul2(x: i64): i64 { return x * 2; }

@test
function passesBasic() {
    assert(mul2(21) == 42);
}

function test_vec_growth() {
    let v = Vec<i64>.new();
    for (const i of 0..100) { v.push(i); }
    assert(v.len() == 100 && v[99] == 99, "vec mismatch");
}
EOF
cat > "$TMP/unit_fail_suite.lm" <<'EOF'
@test
function firstFails() { assert(1 == 2, "boom"); }
@test
function secondStillRuns() { assert(2 + 2 == 4); }
EOF
UT_PASS_OUT="$("$LUMA" test "$TMP/unit_suite.lm")"
UT_FAIL_RC=0
UT_FAIL_OUT="$("$LUMA" test "$TMP/unit_fail_suite.lm" 2>&1)" || UT_FAIL_RC=$?
if echo "$UT_PASS_OUT" | grep -q "test result: ok. 2 passed; 0 failed" \
   && [ "$UT_FAIL_RC" -eq 1 ] \
   && echo "$UT_FAIL_OUT" | grep -q "test secondStillRuns ... ok" \
   && echo "$UT_FAIL_OUT" | grep -q "test result: FAILED. 1 passed; 1 failed"; then
    ok "luma test runs each @test and test_* function in a separate process"
else
    fail "luma test mismatch: pass=[$UT_PASS_OUT] fail_rc=$UT_FAIL_RC fail=[$UT_FAIL_OUT]"
fi

# An empty directory is valid. An incomplete file list must never look empty.
python3 - "$LUMA" "$TMP" <<'PY' && ok "luma test reports oversized file lists" || fail "luma test directory enumeration"
import pathlib, subprocess, sys, tempfile
with tempfile.TemporaryDirectory(dir=sys.argv[2]) as root:
    cmd = [sys.argv[1], "test", root]
    assert subprocess.run(cmd, capture_output=True).returncode == 0
    for i in range(320):
        (pathlib.Path(root) / (str(i) + "x" * 205 + ".lm")).touch()
    result = subprocess.run(cmd, capture_output=True, text=True)
    assert result.returncode == 1 and "cannot enumerate test files" in result.stderr, result
PY

# Issue #128: luma test must run files with >256 tests without silently skipping later tests
python3 - "$LUMA" "$TMP" <<'PY' && ok "luma test runs more than 256 tests without silent truncation (257 failing + 1000 passing)" || fail "luma test >256 tests check failed"
import subprocess, sys, os
luma, tmp = sys.argv[1], sys.argv[2]
f257 = os.path.join(tmp, "many257.lm")
with open(f257, "w") as f:
    for i in range(257):
        cond = "1 == 2" if i == 256 else "1 == 1"
        if i % 2 == 0:
            f.write(f"@test\nfunction t{i}() {{ assert({cond}); }}\n")
        else:
            f.write(f"function test_fn_{i}() {{ assert({cond}); }}\n")
r1 = subprocess.run([luma, "test", f257], capture_output=True, text=True)
assert r1.returncode == 1, f"expected rc=1, got {r1.returncode}"
assert "running 257 tests" in r1.stdout, r1.stdout[:200]
assert "test t256 ... FAILED" in r1.stdout, r1.stdout[-300:]
assert "test result: FAILED. 256 passed; 1 failed" in r1.stdout, r1.stdout[-300:]

f1000 = os.path.join(tmp, "many1000.lm")
with open(f1000, "w") as f:
    for i in range(1000):
        f.write(f"@test\nfunction t{i}() {{ assert(1 == 1); }}\n")
r2 = subprocess.run([luma, "test", f1000], capture_output=True, text=True)
assert r2.returncode == 0, f"expected rc=0, got {r2.returncode}: {r2.stderr}"
assert "running 1000 tests" in r2.stdout, r2.stdout[:200]
assert "test result: ok. 1000 passed; 0 failed" in r2.stdout, r2.stdout[-300:]
PY

cat > "$TMP/fmt_raw.lm" <<'EOF'
// top comment
function   add( a : i64 ,b:i64 ) : i64{
let x=a + b ; // side comment
x&=15;x|=8;x^=4;x<<=2;x>>=1; // x<<=2
println("x|=8; x>>=1;");
    if(x==42){
        /* multi
           block */
for(const i of 0..=3){
x+=i;
}
    }
    return x;
}
EOF
FMT_EXP="$(cat <<'EOF'
// top comment
function add(a: i64, b: i64): i64 {
    let x = a + b; // side comment
    x &= 15; x |= 8; x ^= 4; x <<= 2; x >>= 1; // x<<=2
    println("x|=8; x>>=1;");
    if (x == 42) {
        /* multi
           block */
        for (const i of 0..=3) {
            x += i;
        }
    }
    return x;
}
EOF
)"
FMT_RC1=0; "$LUMA" fmt --check "$TMP/fmt_raw.lm" >/dev/null 2>&1 || FMT_RC1=$?
"$LUMA" fmt "$TMP/fmt_raw.lm"
FMT_RC2=0; "$LUMA" fmt --check "$TMP/fmt_raw.lm" >/dev/null 2>&1 || FMT_RC2=$?
FMT_STDIN="$(printf 'function f(x:i64):i64{\nreturn x;\n}\n' | "$LUMA" fmt --stdin)"
if [ "$FMT_RC1" -eq 1 ] && [ "$FMT_RC2" -eq 0 ] \
   && [ "$(cat "$TMP/fmt_raw.lm")" = "$FMT_EXP" ] \
   && "$LUMA" check "$TMP/fmt_raw.lm" >/dev/null \
   && [ "$FMT_STDIN" = "$(printf 'function f(x: i64): i64 {\n    return x;\n}')" ]; then
    ok "luma fmt preserves compound assignments, strings and comments, supports --check & --stdin, and is idempotent"
else
    fail "luma fmt failed: rc1=$FMT_RC1 rc2=$FMT_RC2 got=[$(cat "$TMP/fmt_raw.lm")] stdin=[$FMT_STDIN]"
fi

cat > "$TMP/fmt_block.lm" <<'EOF'
/* start
  */ function main(){
/* more
 */ println("/* }  ");/* again
   a=b+1; {
 */ }
function f(){}
EOF
cat > "$TMP/fmt_block.expected" <<'EOF'
/* start
  */ function main() {
    /* more
 */ println("/* }  "); /* again
   a=b+1; {
 */ }
function f() {}
EOF
if "$LUMA" fmt "$TMP/fmt_block.lm" \
   && cmp -s "$TMP/fmt_block.expected" "$TMP/fmt_block.lm" \
   && "$LUMA" check "$TMP/fmt_block.lm" >/dev/null \
   && "$LUMA" fmt --check "$TMP/fmt_block.lm"; then
    ok "luma fmt resumes code and comment scanning after multiline comments"
else
    fail "luma fmt after multiline comments"
fi

# Mode flags apply to every path, even when they follow an input file.
printf 'let a=1;\n' > "$TMP/fmt_a.lm"
printf 'let b=2;\n' > "$TMP/fmt_b.lm"
cp "$TMP/fmt_a.lm" "$TMP/fmt_a.orig"
cp "$TMP/fmt_b.lm" "$TMP/fmt_b.orig"
rc=0
"$LUMA" fmt "$TMP/fmt_a.lm" --check "$TMP/fmt_b.lm" 2>"$TMP/fmt.err" || rc=$?
if [ "$rc" -eq 1 ] && grep -qF "needs formatting: $TMP/fmt_a.lm" "$TMP/fmt.err" \
   && grep -qF "needs formatting: $TMP/fmt_b.lm" "$TMP/fmt.err" \
   && cmp -s "$TMP/fmt_a.orig" "$TMP/fmt_a.lm" && cmp -s "$TMP/fmt_b.orig" "$TMP/fmt_b.lm"; then
    ok "luma fmt --check reports all changed files without writing them"
else
    fail "luma fmt --check with interleaved file arguments"
fi
if "$LUMA" fmt "$TMP/fmt_a.lm" "$TMP/fmt_b.lm" --stdout > "$TMP/fmt.out" \
   && printf 'let a = 1;\nlet b = 2;\n' | cmp -s - "$TMP/fmt.out" \
   && cmp -s "$TMP/fmt_a.orig" "$TMP/fmt_a.lm" && cmp -s "$TMP/fmt_b.orig" "$TMP/fmt_b.lm"; then
    ok "luma fmt --stdout prints files in order without modifying them"
else
    fail "luma fmt with trailing --stdout"
fi
for flags in "--bogus" "--stdin" "--check --stdout" "--stdin --check"; do
    cp "$TMP/fmt_a.orig" "$TMP/fmt_a.lm"
    read -ra opts <<< "$flags"
    rc=0
    "$LUMA" fmt "$TMP/fmt_a.lm" "${opts[@]}" </dev/null >"$TMP/fmt.out" 2>"$TMP/fmt.err" || rc=$?
    if [ "$rc" -eq 2 ] && [ ! -s "$TMP/fmt.out" ] && [ -s "$TMP/fmt.err" ] \
       && cmp -s "$TMP/fmt_a.orig" "$TMP/fmt_a.lm"; then
        ok "luma fmt rejects FILE $flags before modifying the file"
    else
        fail "luma fmt FILE $flags (rc=$rc)"
    fi
done

mkdir -p "$TMP/fmt_project"
printf '[package]\nname = "fmt_project"\n' > "$TMP/fmt_project/luma.toml"
rc=0
(cd "$TMP/fmt_project" && timeout 2 "$LUMA" fmt --check) 2>"$TMP/fmt.err" || rc=$?
if [ "$rc" -eq 1 ] && [ "$(grep -cF 'src/main.lm' "$TMP/fmt.err")" -eq 1 ]; then
    ok "luma fmt reports a missing project source once and exits"
else
    fail "luma fmt with missing src/main.lm (rc=$rc)"
fi

if python3 - "$LUMA" "$TMP" <<'PY'
from pathlib import Path
import subprocess
import sys

def fmt(*args, **kwargs):
    kwargs.setdefault("stdout", subprocess.PIPE)
    return subprocess.run([sys.argv[1], "fmt", *args], stderr=subprocess.PIPE, timeout=kwargs.pop("timeout", 5), **kwargs)

# Exercise the real stdin boundary with sparse files. Avoid materializing
# hundreds of MiB in Python or piping a full-size output back into the test.
limit = 256 * 1024 * 1024
path = Path(sys.argv[2]) / "fmt_expand.lm"
for size in (limit - 1, limit, limit + 1):
    with path.open("w+b") as stream:
        stream.write(b"//")
        stream.truncate(size)
        stream.seek(0)
        result = fmt("--stdin", stdin=stream, stdout=subprocess.DEVNULL, timeout=20)
        if size < limit:
            assert result.returncode == 0, result.stderr
        else:
            assert result.returncode == 1 and b"too large" in result.stderr

source = b"//" + b"x" * (8 * 1024 * 1024)
path.write_bytes(source)
assert fmt("--stdin", input=source).stdout == source + b"\n"
file_ok = fmt(path, "--stdout")
assert file_ok.returncode == 0 and file_ok.stdout == source + b"\n"
assert fmt(path).returncode == 0 and path.read_bytes() == source + b"\n"
assert fmt("--check", path).returncode == 0
subprocess.run([sys.argv[1], "check", path], check=True, stdout=subprocess.DEVNULL, timeout=5)
assert fmt(path.parent, "--check").returncode == 1
# Four spaces per nesting level. The first exceeds the 256 MiB
# write-back limit and the second also exceeds the 384 MiB output buffer.
for depth, error in ((12000, b"source too large"), (15000, b"output too large")):
    original = b"{\n" * depth
    path.write_bytes(original)
    expanded = fmt(path, timeout=20)
    assert expanded.returncode == 1 and error in expanded.stderr, expanded.stderr
    assert path.read_bytes() == original
with open("/dev/null", "wb") as unreadable:
    bad = fmt("--stdin", stdin=unreadable)
    assert bad.returncode == 1 and not bad.stdout and b"stdin" in bad.stderr
path.write_bytes(b"let a=1;\n")
with open("/dev/full", "wb") as full:
    for args in (["--stdin"], ["--stdout", path]):
        bad = fmt(*args, input=b"let a=1;\n", stdout=full)
        assert bad.returncode == 1 and b"stdout" in bad.stderr
PY
then
    ok "luma fmt rejects truncated input, output overflow and failed stream I/O"
else
    fail "luma fmt stream and size checks"
fi

if command -v cc >/dev/null 2>&1; then
    rm -rf "$TMP/nat_proj" && mkdir -p "$TMP/nat_proj/src"
    cat > "$TMP/nat_proj/luma.toml" <<'EOF'
[package]
name = "nat_proj"
version = "0.1.0"
edition = "2026"
luma_version = "0.4.0"

[build]
target = "x86_64"

[dependencies.native]
libs = ["m"]
paths = ["./libs"]
EOF
    cat > "$TMP/nat_proj/src/main.lm" <<'EOF'
extern "C" function sqrt(x: f64): f64;
function main() { unsafe { println("nat:" + sqrt(169.0).toString()); } }
EOF
    NAT_OUT="$(cd "$TMP/nat_proj" && "$LUMA" build >/dev/null && ./build/debug/nat_proj && "$LUMA" run)"
    if [ "$NAT_OUT" = "$(printf 'nat:13\nnat:13')" ]; then
        ok "luma.toml [dependencies.native] automatically links libs & paths on luma build and luma run"
    else
        fail "luma.toml [dependencies.native] mismatch: [$NAT_OUT]"
    fi
fi

# Evaluate an addrOf index once and retain checks in the index expression.
for target in windows-x86 windows-arm32; do
    "$LUMA" build --target "$target" tests/run/addr_of.lm -o "$TMP/addr_$target.exe" >/dev/null
done
for target in riscv32 riscv64 linux-x86 linux-arm32; do
    case "$target" in
        linux-x86) runner=qemu-i386; trap_message="runtime error" ;;
        linux-arm32) runner=qemu-arm; trap_message="runtime error" ;;
        *) runner="qemu-$target"; trap_message="index out of bounds" ;;
    esac
    if ! command -v "$runner" >/dev/null 2>&1; then continue; fi
    "$LUMA" build --target "$target" tests/run/addr_of.lm -o "$TMP/addr_$target" >/dev/null
    "$LUMA" build --target "$target" tests/runtime/index_address.lm -o "$TMP/addr_trap_$target" >/dev/null
    rc=0
    msg="$("$runner" "$TMP/addr_trap_$target" 2>&1)" || rc=$?
    if "$runner" "$TMP/addr_$target" | cmp - tests/run/addr_of.out \
       && [[ "$rc" == 101 && "$msg" == *"$trap_message"* ]]; then
        ok "$target addrOf on elements, slices, strings and fields"
    else
        fail "$target addrOf (index trap rc=$rc, message=$msg)"
    fi
done
fi # group: net_stdlib_fs_os_ffi

if should_run_group "riscv_targets_32bit"; then
# Native RISC-V 64 (RV64IMFD) Linux ELF64 backend
"$LUMA" build examples/scripts/hello.lm --target riscv64 -o "$TMP/rv_hello" >/dev/null
RV_HDR="$(readelf -h "$TMP/rv_hello" 2>&1 || true)"
if echo "$RV_HDR" | grep -q "RISC-V" && [ "$(stat -c%s "$TMP/rv_hello")" -lt 1024 ]; then
    ok "riscv64 backend emits compact static RISC-V ELF64 ($(stat -c%s "$TMP/rv_hello") bytes)"
else
    fail "riscv64 ELF64 header check failed: $RV_HDR"
fi

if command -v qemu-riscv64 >/dev/null 2>&1; then
    RV_PARITY_OK=1
    for f in examples/scripts/hello.lm examples/scripts/fib.lm examples/scripts/loops.lm examples/scripts/sort.lm \
             tests/run/arrays.lm tests/run/int_types.lm tests/run/u64_u8_ops.lm tests/run/structs.lm tests/run/mut_struct_fields.lm \
             tests/run/enums_switch.lm tests/run/optionals_result.lm tests/run/floats.lm \
             tests/run/imports.lm tests/run/tail_calls.lm tests/run/short_circuit.lm tests/run/math.lm; do
        base="$(basename "$f" .lm)"
        "$LUMA" build "$f" --target riscv64 -o "$TMP/rv_$base" >/dev/null
        "$LUMA" "$f" > "$TMP/rv_${base}.x86.out"
        qemu-riscv64 "$TMP/rv_$base" > "$TMP/rv_${base}.rv.out"
        if ! diff -q "$TMP/rv_${base}.x86.out" "$TMP/rv_${base}.rv.out" >/dev/null; then
            RV_PARITY_OK=0
            echo "  riscv64 mismatch on $f" >&2
        fi
    done
    if [ "$RV_PARITY_OK" -eq 1 ]; then
        ok "riscv64 matches x86_64 output across 16 programs on qemu-riscv64 (arrays, ints, floats, structs, enums, Result, modules)"
    else
        fail "riscv64 parity failed on one or more programs"
    fi

    RV_TRAPS_OK=1
    for tf in tests/runtime/div_zero.lm tests/runtime/index_dowhile.lm tests/runtime/overflow_i64.lm tests/runtime/overflow_u8.lm tests/runtime/shift_range.lm; do
        tb="$(basename "$tf" .lm)"
        "$LUMA" build "$tf" --target riscv64 -o "$TMP/rv_$tb" >/dev/null
        RC_RV=0
        OUT_RV="$(qemu-riscv64 "$TMP/rv_$tb" 2>&1)" || RC_RV=$?
        if [ "$RC_RV" -ne 101 ] || ! echo "$OUT_RV" | grep -q "error:"; then
            RV_TRAPS_OK=0
            echo "  riscv64 trap failed on $tf (rc=$RC_RV out=$OUT_RV)" >&2
        fi
    done
    "$LUMA" build tests/runtime/overflow_i64.lm --target riscv64 --no-overflow-checks -o "$TMP/rv_ovf_off" >/dev/null
    if ! run_eq "-9223372036854775806" qemu-riscv64 "$TMP/rv_ovf_off"; then
        RV_TRAPS_OK=0
    fi
    if [ "$RV_TRAPS_OK" -eq 1 ]; then
        ok "riscv64 runtime traps (div0, bounds, overflow, shift -> exit 101) and --no-overflow-checks work on qemu-riscv64"
    else
        fail "riscv64 runtime trap check failed"
    fi
fi

# x86 bare-metal port I/O: inb(port: u16): u8 & outb(port: u16, val: u8)
cat > "$TMP/portio_kern.lm" <<'EOF'
@target("linux-kernel")
export function serialProbe(port: u16, ch: u8): u8 {
    unsafe {
        outb(port, ch);
        return inb(port);
    }
}
EOF
cat > "$TMP/portio_unsafe_fail.lm" <<'EOF'
function main() { const v = inb(0x3F8); println(v); }
EOF
cat > "$TMP/portio_nonx86.lm" <<'EOF'
function main() { unsafe { outb(0x3F8, 65); println(inb(0x3F8)); } }
EOF
"$LUMA" build "$TMP/portio_kern.lm" --target linux-kernel -o "$TMP/portio_kern.o" >/dev/null
PORTIO_ASM="$(objdump -d "$TMP/portio_kern.o")"
PORTIO_SAFE_ERR="$("$LUMA" check "$TMP/portio_unsafe_fail.lm" 2>&1 || true)"
PORTIO_RV_ERR="$("$LUMA" build "$TMP/portio_nonx86.lm" --target riscv64 -o "$TMP/portio_rv" 2>&1 || true)"
PORTIO_A64_ERR="$("$LUMA" build "$TMP/portio_nonx86.lm" --target linux-arm64 -o "$TMP/portio_a64" 2>&1 || true)"
if echo "$PORTIO_ASM" | grep -q "out    %al,(%dx)" \
   && echo "$PORTIO_ASM" | grep -q "in     (%dx),%al" \
   && echo "$PORTIO_SAFE_ERR" | grep -q "error\[E0101\]" \
   && echo "$PORTIO_RV_ERR" | grep -q "error\[E0501\]" \
   && echo "$PORTIO_A64_ERR" | grep -q "error\[E0501\]"; then
    ok "x86 inb/outb emits hardware in/out instructions on linux-kernel, enforces E0101 outside unsafe, and rejects non-x86 targets (E0501)"
else
    fail "x86 inb/outb verification failed"
fi

# Map<K, V> & Set<T> const immutability diagnostics (E0201) + macOS/Windows cross-builds
MAP_ERR_OK=1
for snippet in \
    'function main() { const m = Map<str, i64>.new(); m.set("a", 1); }' \
    'function main() { const s = Set<i64>.new(); s.add(1); }' \
    'function main() { const m = Map<i64, i64>.new(); m.remove(1); }' \
    'function main() { const m = Map<i64, i64>.new(); println(m[0]); }'; do
    printf '%s\n' "$snippet" > "$TMP/map_bad.lm"
    if "$LUMA" check "$TMP/map_bad.lm" >/dev/null 2>&1; then
        MAP_ERR_OK=0
    fi
done
"$LUMA" build tests/run/map_set_str.lm --target macos-arm64 -o "$TMP/ms_maca64" >/dev/null
"$LUMA" build tests/run/map_set_str.lm --target windows-x86_64 -o "$TMP/ms_win.exe" >/dev/null
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 tests/run/map_set_str.lm -o "$TMP/ms_a64" >/dev/null
    if run_eq "$(cat tests/run/map_set_str.out)" qemu-aarch64 "$TMP/ms_a64"; then
        ok "ARM64 maps, sets, string methods and automatic cleanup"
    else
        fail "Map/Set/str suite mismatch on qemu-aarch64"
    fi
fi
if [ "$MAP_ERR_OK" -eq 1 ] && [ -s "$TMP/ms_maca64" ] && [ -s "$TMP/ms_win.exe" ]; then
    ok "Map<K, V> & Set<T> enforce E0201 immutability / non-indexability and cross-compile to macOS ARM64 & Windows PE32+"
else
    fail "Map/Set diagnostics or cross-compile failed"
fi

if python3 "$ROOT/tests/ffi/narrow_parameters.py" "$LUMA"; then
    ok "C callers pass narrow arguments through registers and the stack"
else
    fail "Narrow System V arguments to exported Luma functions"
fi

if python3 "$ROOT/tests/ffi/visibility.py" "$LUMA"; then
    ok "Luma module exports cannot replace libc functions in native links"
else
    fail "ELF symbol visibility"
fi

# Native shared library emission: luma build --lib (.so) verified live from Python ctypes
if command -v cc >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    cat > "$TMP/shared_lib.lm" <<'EOF'
export "C" function addMul(a: i64, b: i64, c: i64): i64 { return (a + b) * c; }
export "C" function hypotSq(x: f64, y: f64): f64 { return x * x + y * y; }
export "C" function greetLen(s: str): i64 { return s.trim().toUpper().len(); }
EOF
    "$LUMA" build --lib "$TMP/shared_lib.lm" -o "$TMP/libluma_test.so" >/dev/null
    if python3 - "$TMP/libluma_test.so" <<'PY'
import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
lib.addMul.argtypes = [ctypes.c_int64, ctypes.c_int64, ctypes.c_int64]; lib.addMul.restype = ctypes.c_int64
lib.hypotSq.argtypes = [ctypes.c_double, ctypes.c_double]; lib.hypotSq.restype = ctypes.c_double
lib.greetLen.argtypes = [ctypes.c_char_p]; lib.greetLen.restype = ctypes.c_int64
assert lib.addMul(3, 4, 10) == 70
assert abs(lib.hypotSq(3.0, 4.0) - 25.0) < 1e-9
assert lib.greetLen(b"  hello luma  ") == 10
PY
    then
        ok "luma build --lib emits native shared library (.so) callable from Python ctypes (int, f64, str)"
    else
        fail "luma build --lib (.so) ctypes verification failed"
    fi
fi

if [[ $(uname -sm) == "Linux x86_64" ]] && command -v cc >/dev/null 2>&1; then
    if "$LUMA" build --obj --single-core --release "$ROOT/tests/ffi/str_len.lm" -o "$TMP/str_len.o" >/dev/null &&
       cc -O3 "$ROOT/tests/ffi/str_len.c" "$TMP/str_len.o" -o "$TMP/str_len" &&
       timeout 15 "$TMP/str_len"; then
        ok "str.len() stops at the first NUL before a guard page at every alignment"
    else
        fail "str.len() with a guard page"
    fi

    # Overwrite every caller-saved register used by the x86-64 allocator.
    if "$LUMA" build --obj --single-core --release "$ROOT/tests/ffi/pressure.lm" -o "$TMP/pressure.o" >/dev/null &&
       cc -O3 "$ROOT/tests/ffi/pressure.c" "$TMP/pressure.o" -o "$TMP/pressure" &&
       timeout 15 "$TMP/pressure"; then
        ok "Register pressure and volatile registers across native calls"
    else
        fail "Live values must survive a native call"
    fi

    if python3 -B "$ROOT/tools/bindings/test_portable.py" --luma "$LUMA"; then
        ok "Borrowed buffers and callbacks in portable and native objects"
    else
        fail "Portable C ABI and callbacks"
    fi
fi

# Exercise actual C and Rust callers and keep a returned string across slab refills.
if command -v cc >/dev/null 2>&1; then
    "$LUMA" build --release --lib "$ROOT/tests/ffi/bridge.lm" -o "$TMP/libbridge.so" >/dev/null
    if cc -O2 -pthread "$ROOT/tests/ffi/caller.c" -L"$TMP" -lbridge -o "$TMP/ffi_c" &&
       LD_LIBRARY_PATH="$TMP${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" timeout 15 "$TMP/ffi_c"; then
        ok "C calls Luma f32/f64 functions and retains strings across concurrent allocations"
    else
        fail "C shared library caller"
    fi
    if command -v rustc >/dev/null 2>&1; then
        if rustc --edition 2021 -O "$ROOT/tests/ffi/caller.rs" -L "native=$TMP" -o "$TMP/ffi_rust" &&
           LD_LIBRARY_PATH="$TMP${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" timeout 15 "$TMP/ffi_rust"; then
            ok "Rust calls Luma f32/f64 functions and retains a CStr across allocations"
        else
            fail "Rust shared library caller"
        fi
    fi
fi

# Inline assembly: unsafe { asm("..."); } across x86_64, linux-kernel, ARM64, RISC-V 64
cat > "$TMP/kasm.lm" <<'EOF'
@target("linux-kernel")
export function haltCpu() { unsafe { asm("cli; hlt; mfence; .byte 0x90"); } }
EOF
cat > "$TMP/asm_x64.lm" <<'EOF'
function main() { unsafe { asm("nop; pause; mfence; .byte 0x90"); } println("ASM_OK"); }
EOF
cat > "$TMP/asm_a64.lm" <<'EOF'
function main() { unsafe { asm("nop; dmb sy; isb; .byte 0x1F; .byte 0x20; .byte 0x03; .byte 0xD5; .inst 0xD503201F"); } println("ASM_OK"); }
EOF
cat > "$TMP/asm_rv.lm" <<'EOF'
function main() { unsafe { asm("nop; fence; .byte 0x13; .byte 0x00; .byte 0x00; .byte 0x00; .inst 0x00000013"); } println("ASM_OK"); }
EOF
printf 'function main() { asm("nop"); }\n' > "$TMP/asm_safe.lm"
printf 'function main() { unsafe { asm("bad_insn_xyz"); } }\n' > "$TMP/asm_bad.lm"
"$LUMA" build "$TMP/kasm.lm" --target linux-kernel -o "$TMP/kasm.o" >/dev/null
KASM_D="$(objdump -d "$TMP/kasm.o")"
ASM_OK=1
echo "$KASM_D" | grep -q "cli" || ASM_OK=0
echo "$KASM_D" | grep -q "hlt" || ASM_OK=0
echo "$KASM_D" | grep -q "mfence" || ASM_OK=0
run_eq "ASM_OK" "$LUMA" "$TMP/asm_x64.lm" || ASM_OK=0
("$LUMA" check "$TMP/asm_safe.lm" 2>&1 || true) | grep -q "error\[E0101\]" || ASM_OK=0
("$LUMA" build "$TMP/asm_bad.lm" -o "$TMP/asm_bad" 2>&1 || true) | grep -q "error\[E0501\]" || ASM_OK=0
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build "$TMP/asm_a64.lm" --target linux-arm64 -o "$TMP/asm_a64_bin" >/dev/null
    run_eq "ASM_OK" qemu-aarch64 "$TMP/asm_a64_bin" || ASM_OK=0
fi
if command -v qemu-riscv64 >/dev/null 2>&1; then
    "$LUMA" build "$TMP/asm_rv.lm" --target riscv64 -o "$TMP/asm_rv_bin" >/dev/null
    run_eq "ASM_OK" qemu-riscv64 "$TMP/asm_rv_bin" || ASM_OK=0
fi
if [ "$ASM_OK" -eq 1 ]; then
    ok "inline asm(\"...\") emits native instructions on x86_64/linux-kernel/ARM64/RISC-V 64 and enforces E0101/E0501"
else
    fail "inline asm(\"...\") verification failed"
fi

# Windows WinSock2 ws2_32.dll IAT verification for "net" module
"$LUMA" build examples/net_http_server.lm --target windows-x86_64 -o "$TMP/http_win.exe" >/dev/null
"$LUMA" build examples/net_tcp_udp_test.lm --target windows-x86_64 -o "$TMP/tcpudp_win.exe" >/dev/null
if python3 - "$TMP/http_win.exe" "$TMP/tcpudp_win.exe" <<'PY'
import struct, sys
def dlls(p):
    d = open(p, "rb").read()
    pe = struct.unpack_from("<I", d, 0x3C)[0]
    ns = struct.unpack_from("<H", d, pe + 6)[0]
    os = struct.unpack_from("<H", d, pe + 20)[0]
    irva = struct.unpack_from("<I", d, pe + 24 + 120)[0]
    secs = [struct.unpack_from("<IIII", d, pe + 24 + os + i*40 + 8)[1:] for i in range(ns)]
    def r2o(r):
        for va, rs, ra in secs:
            if va <= r < va + rs: return ra + (r - va)
        raise ValueError(r)
    def cs(r):
        o = r2o(r); return d[o:d.index(0, o)].decode()
    res, off = {}, r2o(irva)
    while True:
        _, _, _, nr, ia = struct.unpack_from("<IIIII", d, off)
        if not nr: break
        fns, io = [], r2o(ia)
        while True:
            e = struct.unpack_from("<Q", d, io)[0]
            if not e: break
            fns.append(cs(e + 2)); io += 8
        res[cs(nr)] = fns; off += 20
    return res
for p in sys.argv[1:]:
    m = dlls(p)
    assert list(m.keys()) == ["kernel32.dll", "ws2_32.dll"]
    assert len(m["ws2_32.dll"]) == 13 and "WSAPoll" in m["ws2_32.dll"]
PY
then
    ok "The Windows x64 network example imports 13 Winsock functions"
else
    fail "windows-x86_64 WinSock2 IAT verification failed"
fi

# RISC-V 32 (RV32IM static Linux ELF32) verified live on qemu-riscv32
if command -v qemu-riscv32 >/dev/null 2>&1; then
    RV32_OK=1
    for ex in examples/scripts/hello.lm examples/scripts/fib.lm examples/scripts/loops.lm tests/run/nested_structs.lm; do
        eb="$(basename "$ex" .lm)"
        "$LUMA" build --target riscv32 "$ex" -o "$TMP/rv32_${eb}" >/dev/null
        readelf -h "$TMP/rv32_${eb}" | grep -q "ELF32" || RV32_OK=0
        readelf -h "$TMP/rv32_${eb}" | grep -q "RISC-V" || RV32_OK=0
        run_eq_cmd qemu-riscv32 "$TMP/rv32_${eb}" -- "$LUMA" "$ex" || RV32_OK=0
    done
    cat > "$TMP/rv32_full.lm" <<'EOF'
function sort4(xs: i32[]) {
    for (const i of 1..xs.len()) {
        const key = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > key) { xs[j + 1] = xs[j]; j -= 1; }
        xs[j + 1] = key;
    }
}
function main() {
    let a: i32[4] = [9, 2, 7, 4];
    sort4(a);
    for (const x of a) { println(x); }
    unsafe { asm("nop; fence"); }
    println(100 / 7);
    println(100 % 7);
    println(true);
    println(false);
}
EOF
    "$LUMA" build --target riscv32 "$TMP/rv32_full.lm" -o "$TMP/rv32_full" >/dev/null
    RV32_EXP="$(printf '2\n4\n7\n9\n14\n2\ntrue\nfalse')"
    run_eq "$RV32_EXP" qemu-riscv32 "$TMP/rv32_full" || RV32_OK=0

    # Verify RV32 runtime traps (div0, index OOB, i32 overflow) exit 101
    for tsrc in \
        'function main() { const a: i32 = 10; const b: i32 = 0; println(a / b); }' \
        'function main() { let a: i32[2] = [1, 2]; const i: i32 = 5; println(a[i]); }' \
        'function main() { const x: i32 = 2147483647; const y: i32 = 1; println(x + y); }'; do
        printf '%s\n' "$tsrc" > "$TMP/rv32_trap.lm"
        "$LUMA" build --target riscv32 "$TMP/rv32_trap.lm" -o "$TMP/rv32_trap" >/dev/null
        TRC=0
        qemu-riscv32 "$TMP/rv32_trap" >/dev/null 2>&1 || TRC=$?
        [ "$TRC" -eq 101 ] || RV32_OK=0
    done
    if [ "$RV32_OK" -eq 1 ]; then
        ok "RISC-V 32 runs the examples and traps division by zero, invalid indices and overflow"
    else
        fail "riscv32 qemu-riscv32 verification failed"
    fi
fi

# Cortex-M3 UF2 demo for QEMU. A UF2 header alone does not make this a Pico port.
CM_OK=1
"$LUMA" targets list >"$TMP/cm_targets.txt"
grep -q 'arm-cortex-m.*Cortex-M3.*lm3s6965evb' "$TMP/cm_targets.txt" || CM_OK=0
echo 'println(1);' >"$TMP/xtensa_test.lm"
for chip in esp32 xtensa; do
    if "$LUMA" build --target "$chip" "$TMP/xtensa_test.lm" -o "$TMP/$chip.bin" >"$TMP/$chip.log" 2>&1; then
        CM_OK=0
    fi
    grep -q 'error\[E0501\].*Xtensa' "$TMP/$chip.log" || CM_OK=0
    [ ! -e "$TMP/$chip.bin" ] || CM_OK=0
done
(cd "$TMP" && "$LUMA" new pico_proj --template embedded >/dev/null && cd pico_proj && "$LUMA" build >/dev/null)
[ -s "$TMP/pico_proj/build/debug/pico_proj.uf2" ] || CM_OK=0
cat > "$TMP/cm_test.lm" <<'EOF'
@target("arm-cortex-m")
@singleCore
function fib(n: i32): i32 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function main() {
    println("CM_START");
    println(fib(10));
    println(-42);
    println(100 / 7);
    println(100 % 7);
    let a: i32[4] = [3, 1, 4, 2];
    let s: i32 = 0;
    for (const x of a) { s += x; }
    println(s);
    println(true);
    println(false);
    unsafe {
        asm("nop; dsb; isb");
        memWrite32(0x4000C000, 33);
        memWrite32(0x4000C000, 10);
    }
    println("CM_OK");
}
EOF
"$LUMA" build --target pico "$TMP/cm_test.lm" -o "$TMP/cm_test.uf2" >/dev/null
"$LUMA" build examples/embedded/src/main.lm -o "$TMP/emb_ex.uf2" >/dev/null
python3 - "$TMP/cm_test.uf2" "$TMP/cm_test.bin" "$TMP/pico_proj/build/debug/pico_proj.uf2" "$TMP/emb_ex.uf2" "$TMP/emb_ex.bin" <<'PY' || CM_OK=0
import struct, sys
def check_uf2(path, out_bin=None):
    d = open(path, "rb").read()
    assert len(d) > 0 and len(d) % 512 == 0
    n = len(d) // 512
    raw = bytearray()
    for i in range(n):
        b = d[i*512:(i+1)*512]
        m0, m1, fl, addr, psz, bno, nb, fam = struct.unpack("<8I", b[:32])
        mend, = struct.unpack("<I", b[508:512])
        assert m0 == 0x0A324655 and m1 == 0x9E5D5157 and mend == 0x0AB16F30
        assert fl == 0x2000 and fam == 0xE48BFF56
        assert addr == 0x10000000 + i * 256 and psz == 256 and bno == i and nb == n
        raw.extend(b[32:32+psz])
    if out_bin:
        open(out_bin, "wb").write(raw)
check_uf2(sys.argv[1], sys.argv[2])
check_uf2(sys.argv[3])
check_uf2(sys.argv[4], sys.argv[5])
PY
if command -v qemu-system-arm >/dev/null 2>&1; then
    timeout 5 qemu-system-arm -M lm3s6965evb -display none -serial file:"$TMP/cm_uart.txt" -kernel "$TMP/cm_test.bin" >/dev/null 2>&1 || true
    CM_EXP="$(printf 'CM_START\n55\n-42\n14\n2\n10\ntrue\nfalse\n!\nCM_OK')"
    CM_GOT="$(tr -d '\r' < "$TMP/cm_uart.txt" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
    [ "$CM_GOT" = "$CM_EXP" ] || CM_OK=0
    timeout 5 qemu-system-arm -M lm3s6965evb -display none -serial file:"$TMP/emb_uart.txt" -kernel "$TMP/emb_ex.bin" >/dev/null 2>&1 || true
    EMB_EXP="$(printf 'Luma ARM Cortex-M Firmware\nfib(10) = 55\nOK')"
    EMB_GOT="$(tr -d '\r' < "$TMP/emb_uart.txt" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
    [ "$EMB_GOT" = "$EMB_EXP" ] || CM_OK=0
fi
if [ "$CM_OK" -eq 1 ]; then
    ok "The Cortex-M example boots under QEMU and writes to the serial port"
else
    fail "arm-cortex-m / pico UF2 or QEMU Cortex-M3 boot verification failed"
fi

# v0.7.0: fs.readBytes/writeBytes/writeExec + os.argStr + 32-bit linux-x86 / windows-x86 / linux-arm32
V07_IO_OK=1
cat > "$TMP/v07_io.lm" <<'EOF'
import * as fs from "fs";
import * as os from "os";
struct Pair { a: i32; b: i32; }
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function sort_u8(arr: u8[]) {
    for (const i of 0..arr.len()) {
        for (const j of (i + 1)..arr.len()) {
            if (arr[j] < arr[i]) {
                const t = arr[i]; arr[i] = arr[j]; arr[j] = t;
            }
        }
    }
}
function main() {
    println(fib(10));
    println(-100 / 7);
    println(-100 % 7);
    let xs: u8[4] = [40, 10, 30, 20];
    sort_u8(xs);
    let s = 0;
    for (const v of xs) { s = s * 100 + (v as i64); }
    println(s);
    const p = Pair { a: 7, b: 35 };
    println(p.a + p.b);
    const a1 = os.argStr(1);
    println(os.argc());
    println(a1[0]);
    let out: u8[5] = [0x7F, 69, 0, 70, 255];
    println(fs.writeExec(a1, out, 5));
    let inp: u8[8] = [0; 8];
    println(fs.readBytes(a1, inp));
    println((inp[0] as i64) + (inp[2] as i64) + (inp[4] as i64));
}
EOF
cat > "$TMP/v07_io_const_fail.lm" <<'EOF'
import * as fs from "fs";
function main() { const b: u8[4] = [0; 4]; const _ = fs.readBytes("x", b); }
EOF
if "$LUMA" check "$TMP/v07_io_const_fail.lm" 2>"$TMP/v07_e201.err"; then
    V07_IO_OK=0
else
    grep -q "E0201" "$TMP/v07_e201.err" || V07_IO_OK=0
fi
V07_EXP="$(printf '55\n-14\n-2\n10203040\n42\n2\n47\n5\n5\n382')"
for spec in "x86_64|" "linux-arm64|qemu-aarch64" "linux-arm32|qemu-arm" "linux-x86|qemu-i386" "riscv64|qemu-riscv64" "riscv32|qemu-riscv32"; do
    IFS='|' read -r tgt emu <<< "$spec"
    if [ -n "$emu" ] && ! command -v "$emu" >/dev/null 2>&1; then continue; fi
    "$LUMA" build --target "$tgt" "$TMP/v07_io.lm" -o "$TMP/v07_$tgt" >/dev/null || V07_IO_OK=0
    if [ -n "$emu" ]; then
        GOT="$("$emu" "$TMP/v07_$tgt" "$TMP/v07_$tgt.bin" 2>/dev/null)" || V07_IO_OK=0
    else
        GOT="$("$TMP/v07_$tgt" "$TMP/v07_$tgt.bin" 2>/dev/null)" || V07_IO_OK=0
    fi
    [ "$GOT" = "$V07_EXP" ] || V07_IO_OK=0
    [ -x "$TMP/v07_$tgt.bin" ] || V07_IO_OK=0
done
if [ "$V07_IO_OK" -eq 1 ]; then
    ok "Binary file operations and os.argStr work on six Linux architectures"
else
    fail "v0.7.0 binary I/O or 32-bit linux-x86/linux-arm32 live verification failed"
fi

if python3 -B "$ROOT/tests/cli/string_affixes.py" "$LUMA"; then
    ok "String prefixes and suffixes match Python across Linux targets"
else
    fail "Prefix and suffix comparisons"
fi

if python3 -B "$ROOT/tests/cli/array_returns.py" "$LUMA"; then
    ok "Fixed arrays return by value on x86-64 and ARM64 with checked bounds"
else
    fail "Fixed-array returns"
fi

if python3 -B "$ROOT/tests/cli/large_frames.py" "$LUMA"; then
    ok "x86-64 and ARM64 frame layout handles more than 256 locals"
else
    fail "x86-64 and ARM64 frame layout for large functions"
fi

if python3 -B "$ROOT/tests/cli/arm64_conditions.py"; then
    ok "ARM64 compiler selects the correct x86 runtime and Linux packaging code"
else
    fail "ARM64 assembly conditions"
fi

if python3 -B "$ROOT/tests/cli/arm64_strings.py" "$LUMA"; then
    ok "ARM64 string hash overflow, wrapping and index checks"
else
    fail "ARM64 string optimizations"
fi

if python3 -B "$ROOT/tests/cli/file_results.py" "$LUMA"; then
    ok "Strings, filesystem operations and Result handling on Linux and PE32 targets"
else
    fail "Strings, filesystem operations and Result handling"
fi

# The i64 overflow fixture used to require an unsupported-target diagnostic.
# Now it must build on every 32-bit target and trap before the sum cancels.
for target in linux-x86 linux-arm32 riscv32 windows-x86 windows-arm32; do
    case "$target" in
        linux-x86) runner=qemu-i386 ;;
        linux-arm32) runner=qemu-arm ;;
        riscv32) runner=qemu-riscv32 ;;
        *) runner="" ;;
    esac
    result="builds"
    for opt in "" --release; do
        if ! "$LUMA" build --target "$target" $opt "$ROOT/tests/runtime/overflow_parallel_prefix.lm" -o "$TMP/prefix-$target" >/dev/null; then
            result=failed
            break
        fi
        if [[ -n "$runner" ]] && command -v "$runner" >/dev/null; then
            rc=0
            "$runner" "$TMP/prefix-$target" >/dev/null 2>&1 || rc=$?
            if [[ $rc != 101 ]]; then result=failed; break; fi
            result="traps on"
        fi
    done
    if [[ $result == failed ]]; then
        fail "$target overflow_parallel_prefix $opt"
    else
        ok "$target $result overflow_parallel_prefix in debug and release"
    fi
done

# v0.7.0+: 32-bit runtime safety traps on qemu-i386, qemu-arm, and qemu-riscv32 (exit 101)
TR32_OK=1
for tsrc in \
    'function main() { println(1 >> 64); }' \
    'function main() { println(1 << 64); }' \
    'function main() { const x: i32 = 1; println(x << 32); }' \
    'function main() { let a: i32[3] = [1, 2, 3]; let i = 5; println(a[i]); }' \
    'function main() { let x = 10; let y = 0; println(x / y); }' \
    'function main() { let x: i32 = 2147483640; let y: i32 = 20; println(x + y); }' \
    'function main() { let a: i64 = 5000000000; println(a * a); }'; do
    printf '%s\n' "$tsrc" > "$TMP/tr32.lm"
    for spec in "linux-x86|qemu-i386" "linux-arm32|qemu-arm" "riscv32|qemu-riscv32"; do
        IFS='|' read -r tgt emu <<< "$spec"
        if ! command -v "$emu" >/dev/null 2>&1; then continue; fi
        "$LUMA" build --target "$tgt" "$TMP/tr32.lm" -o "$TMP/tr32_$tgt" >/dev/null || TR32_OK=0
        RC=0; "$emu" "$TMP/tr32_$tgt" >/dev/null 2>&1 || RC=$?
        [ "$RC" -eq 101 ] || TR32_OK=0
    done
done
if [ "$TR32_OK" -eq 1 ]; then
    ok "32-bit Linux on x86, ARM and RISC-V exits with status 101 on bounds and arithmetic errors"
else
    fail "32-bit runtime trap check failed"
fi

# v0.7.0: windows-x86 PE32 (.exe) + >4KB stack probe + sys_win64.s host shim check
WIN32_OK=1
cat > "$TMP/w32_big.lm" <<'EOF'
import * as fs from "fs";
import * as os from "os";
function main() {
    let big: u8[8192] = [0; 8192];
    big[0] = 42;
    const w = fs.writeExec(os.argStr(1), big, 8192);
    println(w);
}
EOF
"$LUMA" build --target windows-x86 "$TMP/w32_big.lm" -o "$TMP/w32_big.exe" >/dev/null || WIN32_OK=0
python3 - "$TMP/w32_big.exe" <<'PY' || WIN32_OK=0
import struct, sys
pe = open(sys.argv[1], "rb").read()
assert pe[:2] == b"MZ" and pe[0x40:0x44] == b"PE\0\0"
mach, nsec, _, _, _, opt_sz, chars = struct.unpack_from("<HHIIIHH", pe, 0x44)
assert mach == 0x014C and nsec == 4 and opt_sz == 224 and chars == 0x0102
assert struct.unpack_from("<H", pe, 0x58)[0] == 0x010B
assert struct.unpack_from("<I", pe, 0x74)[0] == 0x00400000
assert struct.unpack_from("<H", pe, 0x9E)[0] == 0x8140
reloc_rva, reloc_sz = struct.unpack_from("<II", pe, 0xE0)
assert reloc_rva != 0 and reloc_sz > 0
assert [pe[0x138 + i * 40 : 0x138 + i * 40 + 8].rstrip(b"\0") for i in range(nsec)] == [b".text", b".data", b".idata", b".reloc"]
assert b"kernel32.dll\0" in pe and b"CreateFileA\0" in pe and b"GetCommandLineA\0" in pe and b"GetSystemTimeAsFileTime\0" in pe
assert bytes.fromhex("3d00100000761081ec00100000850424") in pe
PY
if command -v as >/dev/null 2>&1; then
    as -64 -I . --defsym HOST_WIN64=1 -o "$TMP/sys_win64.o" compiler/common/sys_win64.s 2>/dev/null || WIN32_OK=0
fi
if [ "$WIN32_OK" -eq 1 ]; then
    ok "Windows x86 executables use PE32, import kernel32 and probe large stack frames"
else
    fail "windows-x86 PE32 or sys_win64.s check failed"
fi

# v0.8.0: Windows ARM64 (PE32+ 0xAA64) and Windows ARM32 (PE32 0x01C4 Thumb-2 + live qemu-arm)
WINARM_OK=1
cat > "$TMP/winarm_full.lm" <<'EOF'
import * as fs from "fs";
import * as os from "os";
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function sort4(xs: i64[]) {
    for (const i of 1..xs.len()) {
        const k = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > k) { xs[j + 1] = xs[j]; j -= 1; }
        xs[j + 1] = k;
    }
}
function main() {
    let big: u8[8192] = [0; 8192];
    big[8191] = 17;
    let a = [40, 10, 30, 20];
    sort4(a);
    const ans = (fib(10) + a[0] + (big[8191] as i64) + (100 / 4)) & 255;
    const label = "cat-กล่อง";
    if (!label.startsWith("cat-") || !label.endsWith("กล่อง")) { os.exit(51); }
    if (label.startsWith("cats") || label.endsWith("cat-กล่องx")) { os.exit(52); }
    if (!label.startsWith("") || !label.endsWith("")) { os.exit(53); }
    const big1: i64 = 5000000000;
    const big2: i64 = 3000000000;
    if (big1 + big2 != 8000000000) { os.exit(54); }
    if (os.nowMs() != 1761242011256) { os.exit(55); }
    let small: i32 = -500;
    let high: i64 = i64.MAX;
    let low: i64 = i64.MIN;
    let top: u64 = u64.MAX;
    if (big1 + small != 4999999500 || small + big1 != 4999999500) { os.exit(56); }
    if (high +| 1 != high || low -| 1 != low) { os.exit(57); }
    if (low *| 2 != low || low *| -2 != high) { os.exit(58); }
    if (top *| 3 != top || top +| 1 != top || (top -| top) -| 1 != 0) { os.exit(59); }
    const copy = a;
    if (copy[3] != 40) { os.exit(60); }
    let byte: u8 = 250;
    let half: i16 = -30000;
    let word: i32 = i32.MIN;
    if (byte +| 10 != 255 || byte -| 255 != 0) { os.exit(61); }
    if (half *| 2 != i16.MIN || half *| -2 != i16.MAX) { os.exit(62); }
    if (word -| 1 != i32.MIN || word *| -1 != i32.MAX) { os.exit(63); }
    // 55 + 10 + 17 + 25 = 107
    if (os.argc() > 999) {
        fs.mkdir("unused");
        const _ = fs.writeExec("unused", big, 16);
        const _2 = os.exec("echo hi");
    }
    os.exit(ans);
}
EOF
"$LUMA" build --target windows-arm64 "$TMP/winarm_full.lm" -o "$TMP/winarm64.exe" >/dev/null || WINARM_OK=0
"$LUMA" build --target windows-arm32 "$TMP/winarm_full.lm" -o "$TMP/winarm32.exe" >/dev/null || WINARM_OK=0
python3 - "$TMP/winarm64.exe" "$TMP/winarm32.exe" "$TMP/winarm32_live.elf" <<'PY' || WINARM_OK=0
import struct, sys

# Verify Windows ARM64 PE32+ (0xAA64)
pe64 = open(sys.argv[1], "rb").read()
assert pe64[:2] == b"MZ" and pe64[0x40:0x44] == b"PE\0\0"
assert struct.unpack_from("<H", pe64, 0x44)[0] == 0xAA64
assert struct.unpack_from("<H", pe64, 0x58)[0] == 0x020B
assert struct.unpack_from("<Q", pe64, 0xA0)[0] >= 0x400000
for sym in [b"kernel32.dll\0", b"ExitProcess\0", b"CreateFileA\0", b"CreateDirectoryA\0", b"SetCurrentDirectoryA\0", b"CreateProcessA\0"]:
    assert sym in pe64, f"win-arm64 missing {sym}"

# Verify Windows ARM32 PE32 (0x01C4 ARMNT Thumb-2) + build ELF32 wrapper for live qemu-arm exec
pe32 = open(sys.argv[2], "rb").read()
assert pe32[:2] == b"MZ" and pe32[0x40:0x44] == b"PE\0\0"
mach32, nsec, _, _, _, opt_sz32, chars32 = struct.unpack_from("<HHIIIHH", pe32, 0x44)
assert mach32 == 0x01C4 and nsec == 4 and opt_sz32 == 224 and chars32 == 0x0102
assert struct.unpack_from("<H", pe32, 0x58)[0] == 0x010B
assert struct.unpack_from("<H", pe32, 0x9E)[0] == 0x8140
reloc32_rva, reloc32_sz = struct.unpack_from("<II", pe32, 0xE0)
assert reloc32_rva != 0 and reloc32_sz > 0
assert struct.unpack_from("<I", pe32, 0xA0)[0] >= 0x400000
for sym in [b"kernel32.dll\0", b"ExitProcess\0", b"CreateFileA\0", b"CreateDirectoryA\0", b"SetCurrentDirectoryA\0", b"CreateProcessA\0", b"GetSystemTimeAsFileTime\0"]:
    assert sym in pe32, f"win-arm32 missing {sym}"

# Wrap .text + fake ExitProcess + GetCommandLineA stubs in ELF32 ARM Thumb for live qemu-arm execution
sh_off = 0x138
secs = {}
for i in range(nsec):
    s = sh_off + i * 40
    name = pe32[s:s+8].rstrip(b"\0").decode()
    secs[name] = struct.unpack_from("<IIII", pe32, s + 8)
assert ".reloc" in secs, secs
t_vsz, t_rva, t_rsz, t_ptr = secs[".text"]
i_vsz, i_rva, i_rsz, i_ptr = secs[".idata"]
d_vsz, d_rva, d_rsz, d_ptr = secs[".data"]
base = 0x00400000
end_rva = max(t_rva + t_rsz, d_rva + max(d_vsz, d_rsz), i_rva + max(i_vsz, i_rsz)) + 0x1000
img = bytearray(end_rva)
img[t_rva : t_rva + t_rsz] = pe32[t_ptr : t_ptr + t_rsz]
# Stub 0 (ExitProcess): mov.w r7, #248; svc #0
s0 = i_rva + 0x600
img[s0 : s0 + 8] = struct.pack("<HHHH", 0xF04F, 0x07F8, 0xDF00, 0xBF00)
# Stub 1 (GetCommandLineA -> returns ptr to "p\0"): movw r0, lo; movt r0, hi; bx lr
s1 = i_rva + 0x620
cmd_va = base + i_rva + 0x640
img[i_rva + 0x640 : i_rva + 0x642] = b"p\0"
lo, hi = cmd_va & 0xFFFF, (cmd_va >> 16) & 0xFFFF
img[s1 : s1 + 12] = struct.pack("<HHHHHH",
    0xF240 | (((lo >> 11) & 1) << 10) | ((lo >> 12) & 15), (((lo >> 8) & 7) << 12) | (lo & 255),
    0xF2C0 | (((hi >> 11) & 1) << 10) | ((hi >> 12) & 15), (((hi >> 8) & 7) << 12) | (hi & 255),
    0x4770, 0xBF00)
# Stub 2 (GetSystemTimeAsFileTime(r0=FILETIME*) -> writes 1761242011256 ms = FILETIME 0x01dc4445_f1b02f80)
def movw(reg, imm16):
    return (0xF240 | (((imm16 >> 11) & 1) << 10) | ((imm16 >> 12) & 15),
            (((imm16 >> 8) & 7) << 12) | (reg << 8) | (imm16 & 255))
def movt(reg, imm16):
    return (0xF2C0 | (((imm16 >> 11) & 1) << 10) | ((imm16 >> 12) & 15),
            (((imm16 >> 8) & 7) << 12) | (reg << 8) | (imm16 & 255))
s2 = i_rva + 0x660
img[s2 : s2 + 24] = struct.pack("<HHHHHHHHHHHH",
    *movw(1, 0x2F80), *movt(1, 0xF1B0), *movw(2, 0x4445), *movt(2, 0x01DC),
    0x6001, 0x6042, 0x4770, 0xBF00)
struct.pack_into("<I", img, i_rva + 0 * 4, (base + s0) | 1)
struct.pack_into("<I", img, i_rva + 9 * 4, (base + s1) | 1)
struct.pack_into("<I", img, i_rva + 11 * 4, (base + s2) | 1)
ehdr = struct.pack("<4sBBBB8xHHIIIIIHHHHHH",
    b"\x7fELF", 1, 1, 1, 0, 2, 40, 1, (base + t_rva) | 1, 52, 0, 0x05000000, 52, 32, 1, 0, 0, 0)
phdr = struct.pack("<IIIIIIII", 1, 0, base, base, len(img), len(img), 7, 4096)
img[0:52] = ehdr
img[52:84] = phdr
open(sys.argv[3], "wb").write(img)
PY
if command -v qemu-arm >/dev/null 2>&1; then
    chmod +x "$TMP/winarm32_live.elf"
    WARC=0; qemu-arm "$TMP/winarm32_live.elf" >/dev/null 2>&1 || WARC=$?
    [ "$WARC" -eq 107 ] || WINARM_OK=0
fi
if [ "$WINARM_OK" -eq 1 ]; then
    ok "Windows ARM64 and ARM32 executables use the expected PE formats"
else
    fail "windows-arm64 / windows-arm32 verification failed"
fi
fi # group: riscv_targets_32bit

if should_run_group "selfhost"; then
# v0.8.0: Self-hosted Luma compiler cross-compiled to all 12 native host platforms + LIVE bootstrap + Stage-2
SH_OK=1
LUMA="$LUMA" DIST="$TMP/dist" bash tools/build_dist_compilers.sh >/dev/null || SH_OK=0
# A different temporary source path must leave all 12 host images identical.
mkdir -p "$TMP/another build"
TMPDIR="$TMP/another build" LUMA="$LUMA" DIST="$TMP/dist-again" \
    bash tools/build_dist_compilers.sh >/dev/null || SH_OK=0
diff -qr "$TMP/dist" "$TMP/dist-again" || SH_OK=0
python3 - "$TMP/dist" "$TMP" "$ROOT" <<'PY' || SH_OK=0
import subprocess, os, sys, struct, hashlib
dist, tmp, root = sys.argv[1], sys.argv[2], sys.argv[3]
prog = """
struct Pair { a: i64; b: i64; }
function sort(xs: i64[]) {
    const n = xs.len();
    for (let i = 1; i < n; i++) {
        const k = xs[i];
        let j = i - 1;
        while (j >= 0 && xs[j] > k) { xs[j + 1] = xs[j]; j = j - 1; }
        xs[j + 1] = k;
    }
}
function fib(n: i64): i64 {
    if (n <= 1) { return n; }
    return fib(n - 1) + fib(n - 2);
}
function main() {
    println("boot_ok");
    println(((12345 *% 1103515245 +% 12345) & 2147483647) -% 1);
    println(fib(10));
    let arr = [30, 10, 40, 20];
    sort(arr);
    let p = Pair { a: arr[0], b: arr[3] };
    println(p.a + p.b);
    println(true);
}
"""
src = os.path.join(tmp, "sh_app.lm"); open(src, "w").write(prog)
bad = os.path.join(tmp, "sh_bad.lm"); open(bad, "w").write("function main() { const x = 1; x = 2; }\n")
oob = os.path.join(tmp, "sh_oob.lm"); open(oob, "w").write("function main() { let a = [1, 2]; let i = 5; println(a[i]); }\n")
exp = "boot_ok\n1406932605\n55\n50\ntrue\n"
for fname, emu, label in [
    ("luma-linux-x86_64", None, "linux-x86_64"),
    ("luma-linux-arm64",  "qemu-aarch64", "linux-arm64"),
    ("luma-linux-arm32",  "qemu-arm",     "linux-arm32"),
    ("luma-linux-x86",    "qemu-i386",    "linux-x86"),
    ("luma-linux-riscv64","qemu-riscv64", "linux-riscv64"),
    ("luma-linux-riscv32","qemu-riscv32", "linux-riscv32"),
]:
    p = os.path.join(dist, fname)
    assert os.path.isfile(p), f"missing dist binary: {p}"
    if emu and subprocess.run(["which", emu], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        continue
    pfx = ([emu, p] if emu else [p])
    rv = subprocess.run(pfx + ["--version"], capture_output=True, text=True)
    assert rv.returncode == 0 and label in rv.stdout, f"{label} version: rc={rv.returncode} out={rv.stdout!r} err={rv.stderr!r}"
    rc = subprocess.run(pfx + ["check", bad], capture_output=True, text=True)
    assert rc.returncode != 0 and "E0201" in rc.stdout, f"{label} bad: rc={rc.returncode} out={rc.stdout!r} err={rc.stderr!r}"
    out_app = os.path.join(tmp, f"sh_out_{label}")
    rb = subprocess.run(pfx + ["build", src, "-o", out_app], capture_output=True, text=True)
    assert rb.returncode == 0, f"{label} build: rc={rb.returncode} out={rb.stdout!r} err={rb.stderr!r}"
    rr = subprocess.run(([emu, out_app] if emu else [out_app]), capture_output=True, text=True)
    assert rr.returncode == 0 and rr.stdout == exp, f"{label}: rc={rr.returncode} got {rr.stdout!r} err={rr.stderr!r}"
    out_oob = os.path.join(tmp, f"sh_oob_{label}")
    subprocess.run(pfx + ["build", oob, "-o", out_oob], check=True, stdout=subprocess.DEVNULL)
    roob = subprocess.run(([emu, out_oob] if emu else [out_oob]), capture_output=True)
    assert roob.returncode == 101, f"{label} oob rc={roob.returncode}"

# Direct run + luma new + cross-builds + Stage-2 bootstrap via luma-linux-x86_64
sh = os.path.join(dist, "luma-linux-x86_64")
dr = subprocess.run([sh, src], cwd=tmp, capture_output=True, text=True)
assert dr.returncode == 0 and dr.stdout == exp, f"direct run: rc={dr.returncode} out={dr.stdout!r} err={dr.stderr!r}"
pnew = os.path.join(tmp, "sh_proj")
if os.path.exists(pnew):
    import shutil; shutil.rmtree(pnew)
subprocess.run([sh, "new", "sh_proj"], cwd=tmp, check=True, stdout=subprocess.DEVNULL)
rproj = subprocess.run([sh, "run"], cwd=pnew, capture_output=True, text=True)
assert rproj.returncode == 0 and "Hello from sh_proj!" in rproj.stdout, f"sh_proj run: rc={rproj.returncode} out={rproj.stdout!r} err={rproj.stderr!r}"

# Issue #199: self-hosted ARM64/macOS-ARM64 StringBuilder grows past 4095 bytes
sb_src = os.path.join(tmp, "sh_sb_grow.lm")
open(sb_src, "w").write("""
function check_len(n: i64) {
    let sb = StringBuilder.new();
    for (let i: i64 = 0; i < n; i = i + 1) {
        sb.appendByte((65 + i % 26) as u8);
    }
    sb.append("END");
    const s = sb.toString();
    assert(sb.len() == n + 3);
    assert(s.len() == n + 3);
    assert(s[0] == 65);
    assert(s[n - 1] == (65 + (n - 1) % 26) as u8);
    assert(s[n] == 69 && s[n + 1] == 78 && s[n + 2] == 68);
}
function main() {
    check_len(1);
    check_len(4095);
    check_len(4096);
    check_len(9000);
    check_len(100000);
    println("sb_ok");
}
""")
if subprocess.run(["which", "qemu-aarch64"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
    sb_a64 = os.path.join(tmp, "sh_sb_a64")
    subprocess.run([sh, "build", "--target", "linux-arm64", sb_src, "-o", sb_a64], check=True, stdout=subprocess.DEVNULL)
    ra64 = subprocess.run(["qemu-aarch64", sb_a64], capture_output=True, text=True)
    assert ra64.returncode == 0 and ra64.stdout == "sb_ok\n", f"selfhost linux-arm64 SB: {ra64}"
for sb_flags in ([], ["--release"]):
    sb_mac = os.path.join(tmp, "sh_sb_macos_arm64")
    subprocess.run([sh, "build", "--target", "macos-arm64", *sb_flags, sb_src, "-o", sb_mac], check=True, stdout=subprocess.DEVNULL)
    raw_mac = open(sb_mac, "rb").read()
    assert raw_mac[:4] == b"\xcf\xfa\xed\xfe", "macos-arm64 SB not Mach-O"
    assert struct.pack("<I", 0xAB020040) in raw_mac, "macos-arm64 SB missing growArmPacked"
    mac_words = [struct.unpack_from("<I", raw_mac, i)[0] for i in range(0, len(raw_mac) - 3, 4)]
    assert any((w & 0xFFE0FC1F) == 0x38207803 for w in mac_words), "macos-arm64 SB missing strb w3"
    assert not any((w & 0xFFE0FC1F) == 0x38206800 for w in mac_words), "macos-arm64 SB still truncates"

# Stage-1 -> Stage-2 (stage2_minic.lm) -> Stage-3 native execution!
st2 = os.path.join(tmp, "luma_stage2")
st3_src = os.path.join(tmp, "stage3.lm")
st3 = os.path.join(tmp, "luma_stage3")
open(st3_src, "w").write('function main() { println("STAGE3_OK"); println(6 * 7 + 58); }\n')
subprocess.run([sh, "build", os.path.join(root, "tests/selfhost/stage2_minic.lm"), "-o", st2], check=True, stdout=subprocess.DEVNULL)
r2 = subprocess.run([st2, st3_src, st3], capture_output=True, text=True)
assert r2.returncode == 0 and "STAGE2_OK" in r2.stdout, f"stage2: rc={r2.returncode} out={r2.stdout!r} err={r2.stderr!r}"
r3 = subprocess.run([st3], capture_output=True, text=True)
assert r3.returncode == 0 and r3.stdout == "STAGE3_OK\n100\n", f"stage3: rc={r3.returncode} out={r3.stdout!r} err={r3.stderr!r}"

# Cross-build macOS ARM64 (verify full 4KB SHA-256 CodeDirectory + __LINKEDIT), windows-arm64 (0xAA64), windows-arm32 (0x01C4)
ma = os.path.join(tmp, "sh_ma")
subprocess.run([sh, "build", "--target", "macos-arm64", src, "-o", ma], check=True, stdout=subprocess.DEVNULL)
raw = open(ma, "rb").read()
assert b"__LINKEDIT" in raw, "macos-arm64 missing __LINKEDIT"
cs = raw.rindex(b"\xfa\xde\x0c\xc0"); cd = cs + 20
h_off, _, _, n_slots, code_limit = struct.unpack_from(">IIIII", raw, cd + 16)
p_sz = 1 << raw[cd + 39]
for s in range(n_slots):
    po = s * p_sz
    assert raw[cd + h_off + s*32 : cd + h_off + (s+1)*32] == hashlib.sha256(raw[po : po + min(p_sz, code_limit - po)]).digest(), f"macos-arm64 sig slot {s}"

for tgt, mach in [("windows-arm64", 0xAA64), ("windows-arm32", 0x01C4)]:
    pe_out = os.path.join(tmp, f"sh_{tgt}.exe")
    subprocess.run([sh, "build", "--target", tgt, src, "-o", pe_out], check=True, stdout=subprocess.DEVNULL)
    b = open(pe_out, "rb").read()
    assert b[:2] == b"MZ" and struct.unpack_from("<H", b, 0x44)[0] == mach, f"{tgt} PE header mismatch"

# Verify all 6 non-Linux prebuilt native host compiler binaries in build/dist/
for fname, chk in [
    ("luma-macos-arm64", lambda b: struct.unpack_from("<II", b, 0) == (0xFEEDFACF, 0x0100000C) and b"\xfa\xde\x0c\xc0" in b),
    ("luma-macos-x86_64", lambda b: struct.unpack_from("<II", b, 0) == (0xFEEDFACF, 0x01000007)),
    ("luma-windows-x86_64.exe", lambda b: b[:2]==b"MZ" and struct.unpack_from("<H", b, 0x44)[0]==0x8664),
    ("luma-windows-x86.exe", lambda b: b[:2]==b"MZ" and struct.unpack_from("<H", b, 0x44)[0]==0x014C),
    ("luma-windows-arm64.exe", lambda b: b[:2]==b"MZ" and struct.unpack_from("<H", b, 0x44)[0]==0xAA64),
    ("luma-windows-arm32.exe", lambda b: b[:2]==b"MZ" and struct.unpack_from("<H", b, 0x44)[0]==0x01C4),
]:
    assert chk(open(os.path.join(dist, fname), "rb").read()), f"host binary check failed: {fname}"
PY
if [ "$SH_OK" -eq 1 ] && python3 -B tests/cli/selfhost_test.py --luma "$LUMA" --dist "$TMP/dist" &&
        python3 -B tests/cli/selfhost_arm64.py "$TMP/dist"; then
    ok "The self-hosted compiler builds for 12 platforms and reproduces itself on Linux"
else
    fail "self-hosted compiler 12-platform dist/bootstrap verification failed"
fi

BOOTSTRAP="$TMP/dist/luma-linux-x86_64"
dns_args=()
if command -v qemu-aarch64 >/dev/null 2>&1; then
    dns_args+=(--qemu qemu-aarch64)
fi
for compiler in "$LUMA" "$BOOTSTRAP"; do
    if python3 -B "$ROOT/tests/cli/dns_resolver.py" "$compiler" "${dns_args[@]}"; then
        ok "Configured DNS, fallback and retries ($(basename "$compiler"))"
    elif [ "$?" -eq 77 ]; then
        skip "Configured DNS requires private network and mount namespaces"
        break
    else
        fail "Configured DNS ($(basename "$compiler"))"
    fi
done
if timeout 45s python3 tests/fs/loop_strings.py "$LUMA" "$BOOTSTRAP"; then
    ok "String loops bound temporary memory and retain the last live value"
else
    fail "String loop lifetime or memory growth"
fi
if LUMA="$BOOTSTRAP" DIST="$TMP/selfhost-dist" bash tools/build_dist_compilers.sh >/dev/null &&
        python3 -B tests/cli/selfhost_hosts.py --dist "$TMP/selfhost-dist"; then
    ok "Luma builds all 12 host images and runs the compact Linux compilers under QEMU"
    for pair in "linux-x86:qemu-i386" "linux-arm32:qemu-arm"; do
        arch="${pair%%:*}"
        emu="${pair##*:}"
        if command -v "$emu" >/dev/null 2>&1; then
            if python3 -B "$ROOT/tests/cli/selfhost_limits.py" --mode compact --runner "$emu" "$TMP/selfhost-dist/luma-$arch"; then
                ok "Compact selfhost limits verified for luma-$arch under $emu"
            else
                fail "Compact selfhost limits failed for luma-$arch under $emu"
            fi
        else
            skip "Compact selfhost limits for luma-$arch ($emu not found)"
        fi
    done
else
    fail "Cross-compilation with the self-hosted compiler"
fi
if python3 tests/cli/arm64_pages.py --luma "$LUMA" --selfhost "$BOOTSTRAP"; then
    ok "Both compilers separate Linux ARM64 ELF segments for 4, 16 and 64 KiB pages"
else
    fail "Linux ARM64 ELF segment alignment or generated output"
fi
if python3 tools/bootstrap.py --seed "$LUMA" --output "$TMP/verified" &&
        python3 tools/bootstrap.py --seed "$BOOTSTRAP" --output "$TMP/rebuilt" &&
        cmp "$TMP/verified" "$TMP/rebuilt" &&
        python3 tests/cli/selfhost_release.py "$TMP/rebuilt"; then
    ok "Linux x86-64 bootstrap converges from both seeds and passes debug and release tests"
else
    fail "Linux x86-64 compiler bootstrap or generated program mismatch"
fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    if python3 tools/bootstrap.py --seed "$TMP/verified" --host linux-arm64 --output "$TMP/verified-arm64"; then
        ok "Linux ARM64 compiler reproduces itself under QEMU"
    else
        fail "Linux ARM64 compiler bootstrap"
    fi
fi
for suite in selfhost_builtins selfhost_limits; do
    if python3 -B "$ROOT/tests/cli/$suite.py" "$BOOTSTRAP"; then
        ok "Bootstrap compiler: $suite"
    else
        fail "Bootstrap compiler: $suite"
    fi
done
if python3 -B "$ROOT/tests/cli/selfhost_p2_test.py" "$BOOTSTRAP" --full "$LUMA"; then
    ok "Bootstrap compiler: selfhost_p2_test"
else
    fail "Bootstrap compiler: selfhost_p2_test"
fi
SH_SLICE_ARGS=()
if command -v qemu-aarch64 >/dev/null 2>&1; then
    SH_SLICE_ARGS=(--qemu qemu-aarch64)
    if python3 -B "$ROOT/tests/cli/selfhost_arm64_pairs.py" "$TMP/rebuilt" --qemu qemu-aarch64; then
        ok "Self-hosted Linux ARM64 programs match expected output in both profiles"
    else
        fail "Self-hosted Linux ARM64 program output"
    fi
    if python3 -B "$ROOT/tests/cli/selfhost_listen.py" "$BOOTSTRAP"; then
        ok "Bootstrap ARM64 listeners bind the requested address and close failed sockets"
    else
        fail "Bootstrap ARM64 listener creation or error handling"
    fi
fi
if python3 -B "$ROOT/tests/cli/selfhost_runtime.py" "$TMP/rebuilt" --full "$LUMA" "${SH_SLICE_ARGS[@]}"; then
    ok "Self-hosted runtime traps match the full compiler"
else
    fail "Self-hosted runtime traps"
fi
if python3 -B "$ROOT/tests/cli/format_write.py" "$LUMA" &&
        python3 -B "$ROOT/tests/cli/format_write.py" "$TMP/rebuilt"; then
    ok "Both formatters preserve the original on failed writes and follow symlinks"
else
    fail "Formatter write-back"
fi
if python3 -B "$ROOT/tests/cli/build_safety.py" --selfhost "$TMP/rebuilt"; then
    ok "Self-hosted new, init and run preserve existing files"
else
    fail "Self-hosted new, init and run preserve existing files"
fi
if python3 -B "$ROOT/tests/cli/selfhost_diagnostics.py" "$TMP/rebuilt" --full "$LUMA"; then
    ok "Self-hosted diagnostic and safety error codes match the full compiler"
else
    fail "Self-hosted diagnostic and safety errors"
fi
if python3 -B "$ROOT/tests/sync/request_lifetime.py" "$TMP/rebuilt" --selfhost; then
    ok "Self-hosted Linux threads, synchronization, request lifetimes and allocation recovery"
else
    fail "Self-hosted Linux synchronization"
fi
if python3 -B "$ROOT/tests/cli/selfhost_libraries.py" "$TMP/rebuilt"; then
    ok "Self-hosted native examples, files, processes and sockets"
else
    fail "Self-hosted Linux libraries"
fi
if python3 -B "$ROOT/tests/fs/streams.py" "$TMP/rebuilt" &&
        python3 -B "$ROOT/tests/cli/selfhost_editor.py" "$TMP/rebuilt" --full "$LUMA"; then
    ok "Self-hosted Linux byte streams, native formatter and companion language server"
else
    fail "Self-hosted Linux stream or editor commands"
fi
if python3 -B "$ROOT/tests/cli/selfhost_slices.py" "$BOOTSTRAP" --full "$LUMA" "${SH_SLICE_ARGS[@]}"; then
    ok "Array lengths and forwarded slice arguments agree across compilers"
else
    fail "Bootstrap slice parameters and array lengths"
fi

# Verify print (no newline) + all string escapes + full example suite + Windows PE32+ static IAT/BSS integrity
if python3 tools/run_examples.py --luma "$LUMA" >/dev/null 2>&1; then
    ok "All examples build and the runnable examples produce the expected output"
else
    fail "tools/run_examples.py failed"
fi

WIN_PE_OK=1
python3 - "$LUMA" "$TMP" <<'PY' || WIN_PE_OK=0
import os, re, struct, subprocess, sys
luma, tmp = sys.argv[1], sys.argv[2]
for ex in [
    "examples/scripts/print_and_escapes.lm",
    "examples/scripts/collections_and_strings.lm",
    "examples/scripts/fs_os_demo.lm",
    "examples/scripts/net_http_loopback.lm",
    "examples/net_tcp_udp_test.lm",
    "examples/web_gui_counter/main.lm",
]:
    exe = os.path.join(tmp, "pe_verify.exe")
    subprocess.run([luma, "build", "--target", "windows-x86_64", ex, "-o", exe], check=True, stdout=subprocess.DEVNULL)
    data = open(exe, "rb").read()
    pe_off = struct.unpack_from("<I", data, 0x3C)[0]
    opt = pe_off + 24
    opt_sz = struct.unpack_from("<H", data, pe_off + 20)[0]
    nsec = struct.unpack_from("<H", data, pe_off + 6)[0]
    imp_rva, _ = struct.unpack_from("<II", data, opt + 112 + 8)
    secs = {}
    for i in range(nsec):
        off = opt + opt_sz + i * 40
        name = data[off:off+8].rstrip(b"\x00").decode()
        vsz, va, rsz, rptr = struct.unpack_from("<IIII", data, off+8)
        secs[name] = (va, vsz, rptr, rsz)
    def rva_to_off(rva):
        for _, (va, vsz, rptr, rsz) in secs.items():
            if va <= rva < va + max(vsz, rsz):
                return rptr + (rva - va)
        return None
    iat = set()
    imp_off = rva_to_off(imp_rva)
    idx = 0
    while True:
        oft, _, _, name_rva, ft = struct.unpack_from("<IIIII", data, imp_off + idx*20)
        if oft == 0 and name_rva == 0 and ft == 0:
            break
        j = 0
        while True:
            ent, = struct.unpack_from("<Q", data, rva_to_off(ft) + j*8)
            if ent == 0:
                break
            iat.add(ft + j*8)
            j += 1
        idx += 1
    va, vsz, rptr, _ = secs[".text"]
    tbin = os.path.join(tmp, "pe_verify_text.bin")
    open(tbin, "wb").write(data[rptr:rptr+vsz])
    dis = subprocess.check_output(
        ["objdump", "-D", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", "--adjust-vma=0x1000", tbin],
        text=True,
    )
    for ln in dis.splitlines():
        if "call   QWORD PTR [rip" in ln:
            m = re.search(r"#\s*0x([0-9a-f]+)", ln)
            assert m and int(m.group(1), 16) in iat, f"invalid IAT call in {ex}: {ln}"
        assert "48 8d 05 00 00 00 00" not in ln and "4c 8d 05 00 00 00 00" not in ln, f"unpatched RIP lea in {ex}: {ln}"
PY
if [ "$WIN_PE_OK" -eq 1 ]; then
    ok "Windows x64 examples reference valid import and data addresses"
else
    fail "Windows x86_64 PE32+ static IAT/BSS verification failed"
fi
fi # group: selfhost

if should_run_group "sync_fp"; then
# v0.9 Concurrency ("sync": OS threads, Atomics, futex Mutex, bounded MPMC Channel)
SYNC_OK=1
SYNC_OUT="build failed"
SYNC_EXP="$(printf 'atomic=80000,ret=80000\ncas=20000\nmutex=40000\nchan=125500,closed_send=false')"
"$LUMA" build --release tests/sync/sync_conc.lm -o "$TMP/sync_conc" >/dev/null 2>&1 || SYNC_OK=0
if [ "$SYNC_OK" -eq 1 ]; then
    SYNC_OUT="$(timeout -k 2s 30s "$TMP/sync_conc" 2>&1 | head -c 1024)" || SYNC_OK=0
    [ "$SYNC_OUT" = "$SYNC_EXP" ] || SYNC_OK=0
fi
# Freestanding linux-kernel must reject "sync" with E0501
"$LUMA" check --target linux-kernel tests/sync/sync_conc.lm >"$TMP/sync_kern.err" 2>&1 && SYNC_OK=0
grep -q "E0501" "$TMP/sync_kern.err" || SYNC_OK=0
if [ "$SYNC_OK" -eq 1 ]; then
    ok "Concurrency module \"sync\" (OS threads, Atomics, futex Mutex, bounded MPMC Channel) passes stress test & E0501 check"
else
    fail "Concurrency module \"sync\" test failed: $SYNC_OUT"
fi

# v0.9 Non-blocking epoll networking (128 simultaneous concurrent clients)
if python3 tests/net/epoll_http.py "$LUMA"; then
    ok "Linux x86_64 HTTP event loop serves 128 clients alongside a stalled peer"
else
    fail "Linux x86_64 HTTP event loop"
fi
if python3 -B tests/net/http_workers.py "$LUMA"; then
    ok "Linux x86_64 fork results and pipelined HTTP worker examples"
else
    fail "Linux x86_64 fork and HTTP workers"
fi
if python3 tests/net/epoll_test.py "$LUMA" >/dev/null 2>&1; then
    ok "Non-blocking epoll TCP server handles 128 concurrent clients cleanly"
else
    fail "Non-blocking epoll networking test failed"
fi

if timeout 120s python3 -B tests/fs/streams.py "$LUMA"; then
    ok "Persistent streams, buffered I/O, partial writes and bounded file copies"
else
    fail "Persistent byte streams"
fi
if timeout 45s python3 tests/fs/stream_scope.py "$LUMA"; then
    ok "Stream loops reuse temporary strings and preserve earlier allocations"
else
    fail "Stream string lifetimes"
fi
if timeout 120s python3 tests/fs/string_arena.py "$LUMA"; then
    ok "Flat, nested and helper loops reclaim request strings"
else
    fail "Request string lifetimes"
fi

if timeout 45s python3 -B tests/sync/request_lifetime.py "$LUMA"; then
    ok "Concurrent workers retain request data and release sockets and stacks"
else
    fail "Concurrent request lifetimes"
fi

# v0.10 Linux ARM64 "sync" concurrency & epoll parity (verified under qemu-aarch64)
if command -v qemu-aarch64 >/dev/null 2>&1; then
    A64_SYNC_OK=1
    A64_SYNC_OUT="build failed"
    "$LUMA" build --release --target linux-arm64 tests/sync/sync_conc.lm -o "$TMP/sync_a64" >/dev/null 2>&1 || A64_SYNC_OK=0
    if [ "$A64_SYNC_OK" -eq 1 ]; then
        A64_SYNC_OUT="$(timeout -k 2s 30s qemu-aarch64 "$TMP/sync_a64" 2>&1 | head -c 1024)" || A64_SYNC_OK=0
        [ "$A64_SYNC_OUT" = "$SYNC_EXP" ] || A64_SYNC_OK=0
    fi
    if [ "$A64_SYNC_OK" -eq 1 ]; then
        ok "Linux ARM64 concurrency \"sync\" (OS threads, LL/SC atomics, futex Mutex, MPMC Channel) passes on qemu-aarch64"
    else
        fail "Linux ARM64 concurrency \"sync\" test failed: $A64_SYNC_OUT"
    fi
    if python3 tests/net/epoll_http.py "$LUMA" --target linux-arm64 --runner qemu-aarch64; then
        ok "Linux ARM64 HTTP event loop serves 128 clients alongside a stalled peer"
    else
        fail "Linux ARM64 HTTP event loop"
    fi
    if python3 -B tests/net/http_workers.py "$LUMA" --target linux-arm64 --runner qemu-aarch64; then
        ok "Linux ARM64 fork results and pipelined HTTP worker examples"
    else
        fail "Linux ARM64 fork and HTTP workers"
    fi
    if python3 tests/net/epoll_test.py "$LUMA" --target linux-arm64 --runner qemu-aarch64 >/dev/null 2>&1; then
        ok "Linux ARM64 non-blocking epoll TCP server handles 128 concurrent clients on qemu-aarch64"
    else
        fail "Linux ARM64 non-blocking epoll networking test failed"
    fi
fi

if python3 tests/net/readable.py "$LUMA"; then
    ok "Socket readiness, HTTP header deadline and graceful shutdown"
else
    fail "Socket readiness and HTTP timeouts"
fi
if command -v qemu-aarch64 >/dev/null 2>&1; then
    if python3 tests/net/readable.py "$LUMA" --target linux-arm64 --runner qemu-aarch64; then
        ok "ARM64 socket readiness and HTTP shutdown"
    else
        fail "ARM64 socket readiness and HTTP timeouts"
    fi
fi

# Full compiler CLI tests
if python3 "$ROOT/tests/cli/script_args.py" "$LUMA"; then
    ok "Direct scripts and luma run preserve program arguments"
else
    fail "Script argument forwarding"
fi

if python3 "$ROOT/tests/cli/scripts.py" "$LUMA"; then
    ok "Loopback HTTP and access log scripts"
else
    fail "Standalone scripts"
fi

if python3 "$ROOT/examples/healthcheck/tests/integration.py" --luma "$LUMA"; then
    ok "Healthcheck in all four build modes"
else
    fail "Healthcheck project"
fi

if timeout 60s python3 "$ROOT/examples/healthcheck/tests/watch.py" "$LUMA"; then
    ok "Healthcheck watch reloads, cancels and bounds resource use"
else
    fail "Healthcheck watch mode"
fi

if timeout 45s python3 "$ROOT/examples/healthcheck/tests/endpoint.py" "$LUMA"; then
    ok "Healthcheck publishes fresh summaries over loopback HTTP"
else
    fail "Healthcheck HTTP endpoint"
fi

if python3 "$ROOT/examples/logwatch/tests/integration.py" --luma "$LUMA"; then
    ok "Logwatch error budgets, invalid records and bounded stream memory"
else
    fail "Logwatch project"
fi
if (cd "$ROOT/examples/logwatch" && "$LUMA" test >/dev/null); then
    ok "Logwatch unit tests (examples/logwatch/tests/basic.lm)"
else
    fail "Logwatch unit tests"
fi

for test in lsp_test lsp_completion_test; do
    if timeout 30s python3 -B "$ROOT/tests/cli/$test.py" "$LUMA"; then
        ok "luma lsp: $test"
    else
        fail "luma lsp: $test"
    fi
done

if timeout 60s python3 -B "$ROOT/tests/cli/prod_tls_test.py" "$LUMA"; then
    ok "Phase 2/3/4: match, trait/impl, async/await, crypto/gzip/DNS/IPv6, 9-version SSL/TLS/DTLS + OpenSSL interop"
else
    fail "prod_tls_test"
fi

if timeout 60s python3 -B "$ROOT/tests/cli/compiler_unlimited_test.py" "$LUMA"; then
    ok "Full compiler stress tests (16 f64 params, split slices, 10k fns, >1MiB ARM64, >10MiB src)"
else
    fail "compiler_unlimited_test"
fi

if timeout 60s python3 -B "$ROOT/tests/cli/regex_parity.py" "$LUMA"; then
    ok "Fixed-seed differential regex parity against Python re"
else
    fail "regex_parity"
fi

if timeout 60s python3 -B "$ROOT/tests/cli/generics_p2.py" "$LUMA"; then
    ok "Generic trait bounds (E0405), 130+ bounded generics, arity/inference and null/ok/err"
else
    fail "generics_p2"
fi

if timeout 60s python3 -B "$ROOT/tests/cli/arm64_loop_shapes.py" "$LUMA"; then
    ok "ARM64 fast loop instruction selection, near-miss parity and --no-overflow-checks random sums"
else
    fail "arm64_loop_shapes"
fi

if timeout 60s python3 -B "$ROOT/tests/cli/frontend_p2_test.py" "$LUMA"; then
    ok "Frontend, sema and diagnostic P2 regressions (frontend_p2_test)"
else
    fail "frontend_p2_test"
fi

# Issue #250: Fail if any tests/cli/*.py script is not referenced by a test runner or CI workflow.
if python3 - "$ROOT" <<'PYEOF'
import sys
from pathlib import Path

root = Path(sys.argv[1])
runners = [
    root / "tests/run_tests.sh",
    root / "tools/run_regressions.py",
    root / "Makefile",
    *(root / "tests/cli").glob("*.sh"),
    *(root / ".github/workflows").glob("*.yml"),
]
haystack = "\n".join(p.read_text(errors="replace") for p in runners if p.exists())
orphans = [p.name for p in sorted((root / "tests/cli").glob("*.py")) if p.stem not in haystack]
if orphans:
    print("Orphaned tests/cli scripts with no runner:", ", ".join(orphans), file=sys.stderr)
    sys.exit(1)
PYEOF
then
    ok "All tests/cli/*.py scripts are wired to a test runner or CI workflow"
else
    fail "tests/cli completeness check found orphaned script(s)"
fi

# Functional programming compile-time memory safety & formatter checks
FP_OK=1
cat << 'EOF' > "$TMP/fp_mut_cap.lm"
function main(): i64 { let x = 1; const f = (y: i64) => { x = y; return x; }; return f(2); }
EOF
"$LUMA" check "$TMP/fp_mut_cap.lm" >"$TMP/fp_mut_cap.err" 2>&1 && FP_OK=0
grep -q "E0201" "$TMP/fp_mut_cap.err" || FP_OK=0

cat << 'EOF' > "$TMP/fp_vec_cap.lm"
function main(): i64 { let v: Vec<i64> = Vec<i64>.new(); v.push(1); const f = (i: i64) => v[i]; return f(0); }
EOF
"$LUMA" check "$TMP/fp_vec_cap.lm" >"$TMP/fp_vec_cap.err" 2>&1 && FP_OK=0
grep -q "E0401" "$TMP/fp_vec_cap.err" || FP_OK=0

cat << 'EOF' > "$TMP/fp_slice_cap.lm"
function bad(xs: readonly i64[]): (i64) => i64 { return (i) => xs[i]; }
function main(): i64 { return 0; }
EOF
"$LUMA" check "$TMP/fp_slice_cap.lm" >"$TMP/fp_slice_cap.err" 2>&1 && FP_OK=0
grep -q "E0401" "$TMP/fp_slice_cap.err" || FP_OK=0

cat << 'EOF' > "$TMP/fp_arity.lm"
function main(): i64 { const f = (x: i64) => x + 1; return f(1, 2); }
EOF
"$LUMA" check "$TMP/fp_arity.lm" >"$TMP/fp_arity.err" 2>&1 && FP_OK=0
grep -q "E0303" "$TMP/fp_arity.err" || FP_OK=0

cat << 'EOF' > "$TMP/fp_unsafe_cap.lm"
function main(): i64 { unsafe let s = 7; const f = () => s; return f(); }
EOF
"$LUMA" check "$TMP/fp_unsafe_cap.lm" >"$TMP/fp_unsafe_cap.err" 2>&1 && FP_OK=0
grep -q "E0101" "$TMP/fp_unsafe_cap.err" || FP_OK=0

FP_FMT="$(printf 'const f=(x:i64)=>x+2;const y=5|>f;\n' | "$LUMA" fmt --stdin 2>&1)" || FP_OK=0
[ "$FP_FMT" = 'const f = (x: i64) => x + 2; const y = 5 |> f;' ] || FP_OK=0

if [ "$FP_OK" -eq 1 ]; then
    ok "Functional programming safety checks (E0201 mut-capture, E0401 Vec/slice capture, E0303 arity, E0101 unsafe capture, luma fmt => & |>)"
else
    fail "Functional programming safety/formatter check failed (fmt=$FP_FMT)"
fi
fi # group: sync_fp

printf "\nSummary: %d passed, %d failed in %ds\n" "$PASS" "$FAIL" "$SECONDS"
[ "$FAIL" -eq 0 ]
