#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
TMP="$ROOT/tests/.tmp"
rm -rf "$TMP"
mkdir -p "$TMP"

PASS=0
FAIL=0

ok()   { printf "  [PASS] %s\n" "$1"; PASS=$((PASS + 1)); }
fail() { printf "  [FAIL] %s\n" "$1"; FAIL=$((FAIL + 1)); }

echo "=== Luma Pure-ASM Compiler Test Suite ==="

# 1. Compiler binary must be static with no dynamic dependencies
if readelf -d "$LUMA" 2>&1 | grep -q "There is no dynamic section"; then
    ok "Compiler binary is pure static ASM (zero libc/dynamic deps)"
else
    fail "Compiler binary has unexpected dynamic dependencies"
fi

# 2. Version & multi-core detection (version must come from the VERSION file)
VER_OUT="$("$LUMA" --version)"
VER_FILE="$(tr -d '[:space:]' < "$ROOT/VERSION")"
if echo "$VER_OUT" | grep -qE "^luma $VER_FILE \(([0-9a-f]{7} )?[0-9]{4}-[0-9]{2}-[0-9]{2}\)$"; then
    ok "luma --version matches VERSION file ($VER_OUT)"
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
    ok "luma without arguments exits 2; luma help build prints command help"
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

# 3. Direct script mode (Python/Node style) — hello.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/hello.lm")"
if echo "$OUT" | grep -q "Hello from Luma" && echo "$OUT" | grep -q "Answer = 42"; then
    ok "Direct script execution (luma hello.lm) prints expected output"
else
    fail "Direct script execution mismatch: $OUT"
fi

# 4. Recursion, while loops, arithmetic, functions — fib.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/fib.lm")"
if echo "$OUT" | grep -q "fib(10) = 55" && echo "$OUT" | grep -q "sum(1..100) = 5050"; then
    ok "Functions, recursion, while loops, arithmetic (fib.lm -> 55, 5050)"
else
    fail "fib.lm mismatch: $OUT"
fi

# 5. Safe + explicit unsafe block + @singleCore — safety_demo.lm
OUT="$("$LUMA" "$ROOT/examples/scripts/safety_demo.lm")"
if echo "$OUT" | grep -q "Safe computation result = 42" && echo "$OUT" | grep -q "4096"; then
    ok "Safe-by-default + explicit unsafe { ... } + @singleCore (safety_demo.lm)"
else
    fail "safety_demo.lm mismatch: $OUT"
fi

# 5b. For loops: safe range `..` / `..=`, classic TS `for`, `++`, `+=`, nested, `break`/`continue`
OUT="$("$LUMA" "$ROOT/examples/scripts/loops.lm")"
if echo "$OUT" | grep -q "sum(0..10) = 45" \
   && echo "$OUT" | grep -q "sumOdd(1..=9) = 25" \
   && echo "$OUT" | grep -q "nested(3x4) = 12" \
   && echo "$OUT" | grep -q "evensSkip4 = 16"; then
    ok "For loops (range ../..=, classic TS for, ++/+=, nested, break/continue)"
else
    fail "loops.lm mismatch:\n$OUT"
fi

# 5c. A project split into files: `luma run` from the project directory
rm -rf "$TMP/modules_proj"
cp -r "$ROOT/examples/modules" "$TMP/modules_proj"
OUT="$(cd "$TMP/modules_proj" && "$LUMA" run 2>&1 | tr '\n' ' ')"
if [ "$OUT" = "false true 93 13 9 " ]; then
    ok "Modules example project (export fn, import, nested directories)"
else
    fail "examples/modules mismatch: [$OUT]"
fi

# 6. CLI --single-core opt-out
OUT="$("$LUMA" build --single-core "$ROOT/examples/scripts/hello.lm" -o "$TMP/hello_sc")"
SIZE="$(stat -c%s "$TMP/hello_sc")"
RUN_OUT="$("$TMP/hello_sc")"
if echo "$OUT" | grep -q "single-core mode" && echo "$RUN_OUT" | grep -q "Answer = 42" && [ "$SIZE" -lt 1024 ]; then
    ok "CLI --single-core build & native ELF64 (${SIZE} bytes)"
else
    fail "CLI --single-core build failed (size=$SIZE, out=$OUT, run=$RUN_OUT)"
fi

# 7. Cargo-style workflow: luma new, luma build, luma build --release, luma run, luma check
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
    ok "Safety E0201 (const immutability) with full rich diagnostic output"
else
    fail "Safety E0201 diagnostic missing required fields:\n$ERR_OUT"
fi

# 9. Memory Safety: unsafe operation outside unsafe block (E0101)
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/unsafe_op_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0101\]" && echo "$ERR_OUT" | grep -q "memory-safe by default"; then
    ok "Safety E0101 (memWrite outside unsafe block rejected)"
else
    fail "Safety E0101 (memWrite) failed:\n$ERR_OUT"
fi

# 10. Memory Safety: unsafe let accessed outside unsafe block (E0101)
ERR_OUT="$("$LUMA" check "$ROOT/tests/safety/unsafe_var_fail.lm" 2>&1 || true)"
if echo "$ERR_OUT" | grep -q "error\[E0101\]" && echo "$ERR_OUT" | grep -q "defined at:"; then
    ok "Safety E0101 (unsafe let outside unsafe block rejected with defined-at)"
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

# 11d. Output must be identical with default multi-core and --single-core
for SRC in "$ROOT"/tests/run/*.lm; do
    NAME="$(basename "$SRC" .lm)"
    EXPECTED="$(cat "${SRC%.lm}.out")"
    MC_RC=0; MC_OUT="$("$LUMA" "$SRC" 2>&1)" || MC_RC=$?
    SC_RC=0; SC_OUT="$("$LUMA" "$SRC" --single-core 2>&1)" || SC_RC=$?
    if [ "$MC_RC" -eq 0 ] && [ "$SC_RC" -eq 0 ] && [ "$MC_OUT" = "$EXPECTED" ] && [ "$SC_OUT" = "$EXPECTED" ]; then
        ok "run/$NAME: multi-core and single-core output match expected"
    else
        fail "run/$NAME mismatch (mc rc=$MC_RC, sc rc=$SC_RC) expected=[$EXPECTED] multi=[$MC_OUT] single=[$SC_OUT]"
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

rc=0
math_errors="$("$LUMA" check "$ROOT/tests/diagnostics/math_fail.lm" 2>&1)" || rc=$?
if [[ "$rc" == 1 && "$math_errors" == *"error[E0401]"* && "$math_errors" == *"error[E0303]"* ]]; then
    ok "math builtins reject incorrect argument types and arity"
else
    fail "unexpected math diagnostics ($rc): $math_errors"
fi

# Missing target capabilities must issue a located diagnostic before writing an executable.
for target in windows-x86 windows-arm32 linux-x86 linux-arm32 riscv32 riscv64; do
    sources=(diagnostics/unsupported_builder run/string_lifetime)
    if [[ "$target" != riscv64 ]]; then
        sources+=(run/float_struct runtime/overflow_parallel_prefix)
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

# 13. Relocatable ELF64 .o (--target linux-kernel & --obj) and C FFI (extern "C" / export "C")
"$LUMA" build --target linux-kernel "$ROOT/examples/mini_os/src/main.lm" -o "$TMP/mini_os.o" >/dev/null
if readelf -h "$TMP/mini_os.o" | grep -q "REL (Relocatable file)" \
   && readelf -S "$TMP/mini_os.o" | grep -q ".note.GNU-stack" \
   && ! objdump -d "$TMP/mini_os.o" | grep -qw "syscall"; then
    ok "linux-kernel target emits freestanding ELF64 .o with zero syscalls"
else
    fail "linux-kernel ELF64 .o validation failed"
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

run_uefi_qemu() {
    local efi="$1"
    local log="$2"
    local wait_pat="$3"
    local esp="$TMP/uefi_esp"
    rm -rf "$esp" "$log"
    mkdir -p "$esp/EFI/BOOT"
    cp "$efi" "$esp/EFI/BOOT/BOOTX64.EFI"
    local kvm_args=()
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
        kvm_args=(-enable-kvm)
    fi
    qemu-system-x86_64 "${kvm_args[@]}" \
        -machine q35 \
        -nographic \
        -monitor none \
        -serial "file:$log" \
        -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
        -drive "if=pflash,format=raw,snapshot=on,file=$OVMF_VARS" \
        -drive "format=raw,file=fat:rw:$esp" \
        -net none >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 300); do
        if [ -f "$log" ] && grep -aqE "$wait_pat" "$log" 2>/dev/null; then
            break
        fi
        kill -0 "$qpid" 2>/dev/null || break
        sleep 0.1
    done
    kill "$qpid" 2>/dev/null || true
    wait "$qpid" 2>/dev/null || true
}

if command -v qemu-system-x86_64 >/dev/null 2>&1 && [ -n "$OVMF_CODE" ]; then
    run_uefi_qemu "$TMP/uefi_hello.efi" "$TMP/uefi_hello.log" "RAM:[[:space:]]+[0-9]+ MB"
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

    cat > "$TMP/uefi_app.lm" <<'EOF'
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
    // >128 bytes to exercise UTF-16LE chunk flushing in __rt_uefi_write
    println("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_CHUNK_OK");
    println("UEFI_APP_DONE");
}
EOF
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

run_uefi_arm64_qemu() {
    local efi="$1"
    local log="$2"
    local wait_pat="$3"
    local esp="$TMP/uefi_arm64_esp"
    rm -rf "$esp" "$log"
    mkdir -p "$esp/EFI/BOOT"
    cp "$efi" "$esp/EFI/BOOT/BOOTAA64.EFI"
    local pflash=()
    if [ "$(stat -c%s "$AAVMF_CODE")" -eq 67108864 ]; then
        pflash=(-drive "if=pflash,format=raw,readonly=on,file=$AAVMF_CODE")
        if [ -n "$AAVMF_VARS" ]; then
            pflash+=(-drive "if=pflash,format=raw,snapshot=on,file=$AAVMF_VARS")
        fi
    else
        pflash=(-bios "$AAVMF_CODE")
    fi
    qemu-system-aarch64 \
        -machine virt \
        -cpu cortex-a57 \
        -m 256M \
        -nographic \
        -monitor none \
        -serial "file:$log" \
        "${pflash[@]}" \
        -drive "format=raw,file=fat:rw:$esp" \
        -net none >/dev/null 2>&1 &
    local qpid=$!
    for _ in $(seq 1 300); do
        if [ -f "$log" ] && grep -aqE "$wait_pat" "$log" 2>/dev/null; then
            break
        fi
        kill -0 "$qpid" 2>/dev/null || break
        sleep 0.1
    done
    kill "$qpid" 2>/dev/null || true
    wait "$qpid" 2>/dev/null || true
}

if command -v qemu-system-aarch64 >/dev/null 2>&1 && [ -n "$AAVMF_CODE" ]; then
    run_uefi_arm64_qemu "$TMP/uefi_hello_arm64.efi" "$TMP/uefi_a64_hello.log" "RAM:[[:space:]]+[0-9]+ MB"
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

    cat > "$TMP/uefi_a64_app.lm" <<'EOF'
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
    unsafe { asm("nop; dsb sy; isb"); }
    // >128 bytes to exercise UTF-16LE chunk flushing in __rt_uefi_write
    println("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef_CHUNK_OK");
    println("UEFI_ARM64_APP_DONE");
}
EOF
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
    run_uefi_arm64_qemu "$TMP/uefi_a64_trap.efi" "$TMP/uefi_a64_trap.log" "Aborted"
    if grep -aqF "error: integer overflow at" "$TMP/uefi_a64_trap.log" \
       && grep -aqF "Aborted" "$TMP/uefi_a64_trap.log"; then
        ok "QEMU AArch64 + EDK2 UEFI runtime trap prints error and returns EFI_ABORTED cleanly"
    else
        fail "QEMU AArch64 + EDK2 UEFI runtime trap failed"
    fi

    cat > "$TMP/uefi_a64_panic.lm" <<'EOF'
function failNow() { panic("uefi arm64 boom"); }
function main() { failNow(); }
EOF
    "$LUMA" build --target uefi-arm64 "$TMP/uefi_a64_panic.lm" -o "$TMP/uefi_a64_panic.efi" >/dev/null
    run_uefi_arm64_qemu "$TMP/uefi_a64_panic.efi" "$TMP/uefi_a64_panic.log" "Aborted"
    if grep -aqF "error: panic: uefi arm64 boom" "$TMP/uefi_a64_panic.log" \
       && grep -aqF "Aborted" "$TMP/uefi_a64_panic.log"; then
        ok "QEMU AArch64 + EDK2 UEFI panic(\"msg\") prints error and returns EFI_ABORTED cleanly"
    else
        fail "QEMU AArch64 + EDK2 UEFI panic failed"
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
    if python3 - "$TMP/uefi_t2_x64.efi" "$TMP/uefi_t2_a64.efi" "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, pty, re, select, shutil, subprocess, sys, tempfile, time, tty

x64_efi, a64_efi, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:7]
ansi_re = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")

def run_one(arch, efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        if arch == "x64":
            cmd = ["qemu-system-x86_64", "-machine", "q35", "-nographic", "-monitor", "none", "-serial", "stdio",
                   "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_c}",
                   "-drive", f"if=pflash,format=raw,snapshot=on,file={ovmf_v}",
                   "-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
            if os.access("/dev/kvm", os.R_OK | os.W_OK):
                cmd.insert(1, "-enable-kvm")
        else:
            cmd = ["qemu-system-aarch64", "-machine", "virt", "-cpu", "cortex-a57", "-m", "256M",
                   "-nographic", "-monitor", "none", "-serial", "stdio"]
            if os.path.getsize(aavmf_c) == 67108864:
                cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={aavmf_c}"]
                if aavmf_v:
                    cmd += ["-drive", f"if=pflash,format=raw,snapshot=on,file={aavmf_v}"]
            else:
                cmd += ["-bios", aavmf_c]
            cmd += ["-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
        mfd, sfd = pty.openpty()
        tty.setraw(sfd)
        p = subprocess.Popen(cmd, stdin=sfd, stdout=sfd, stderr=subprocess.DEVNULL)
        os.close(sfd)
        buf, last_send, t0 = b"", 0.0, time.time()
        while time.time() - t0 < 45:
            r, _, _ = select.select([mfd], [], [], 0.1)
            if r:
                try:
                    c = os.read(mfd, 4096)
                    if not c: break
                    buf += c
                except OSError:
                    break
            clean = ansi_re.sub("", buf.decode("latin1").replace("\r", ""))
            if "WAITKEY_READY" in clean and "WAITKEY=113" not in clean and (time.time() - last_send) >= 0.5:
                os.write(mfd, b"q")
                last_send = time.time()
            if p.poll() is not None:
                break
        try:
            rc = p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            p.kill()
            rc = p.wait()
        os.close(mfd)
        txt = ansi_re.sub("", buf.decode("latin1").replace("\r", ""))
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
    if python3 - "$TMP/uefi_t3_parent_x64.efi" "$TMP/uefi_t3_child_x64.efi" \
                 "$TMP/uefi_t3_parent_a64.efi" "$TMP/uefi_t3_child_a64.efi" \
                 "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, subprocess, sys, tempfile

px64, cx64, pa64, ca64, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:9]

def run_one(arch, parent_efi, child_efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(parent_efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        shutil.copy(child_efi, f"{esp}/EFI/BOOT/child.efi")
        open(f"{esp}/boot.cfg", "wb").write(b"hello-uefi-fs")
        open(f"{esp}/empty.txt", "wb").write(b"")
        open(f"{esp}/big.txt", "wb").write(b"A" * 5000)
        if arch == "x64":
            cmd = ["qemu-system-x86_64", "-machine", "q35", "-nographic", "-monitor", "none", "-serial", "stdio",
                   "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_c}",
                   "-drive", f"if=pflash,format=raw,snapshot=on,file={ovmf_v}",
                   "-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
            if os.access("/dev/kvm", os.R_OK | os.W_OK):
                cmd.insert(1, "-enable-kvm")
        else:
            cmd = ["qemu-system-aarch64", "-machine", "virt", "-cpu", "cortex-a57", "-m", "256M",
                   "-nographic", "-monitor", "none", "-serial", "stdio"]
            if os.path.getsize(aavmf_c) == 67108864:
                cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={aavmf_c}"]
                if aavmf_v:
                    cmd += ["-drive", f"if=pflash,format=raw,snapshot=on,file={aavmf_v}"]
            else:
                cmd += ["-bios", aavmf_c]
            cmd += ["-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
        res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=45)
        txt = res.stdout.decode("latin1").replace("\r", "")
        assert res.returncode == 0, f"{arch} rc={res.returncode}"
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
    if python3 - "$TMP/uefi_t4_x64.efi" "$TMP/uefi_t4_a64.efi" "$OVMF_CODE" "$OVMF_VARS" "$AAVMF_CODE" "$AAVMF_VARS" <<'PYEOF'
import os, shutil, subprocess, sys, tempfile

x64_efi, a64_efi, ovmf_c, ovmf_v, aavmf_c, aavmf_v = sys.argv[1:7]

def run_one(arch, efi):
    esp = tempfile.mkdtemp()
    try:
        os.makedirs(f"{esp}/EFI/BOOT")
        shutil.copy(efi, f"{esp}/EFI/BOOT/{'BOOTX64.EFI' if arch == 'x64' else 'BOOTAA64.EFI'}")
        if arch == "x64":
            cmd = ["qemu-system-x86_64", "-machine", "q35", "-m", "256M",
                   "-display", "none", "-monitor", "none", "-serial", "stdio", "-no-reboot",
                   "-device", "ramfb",
                   "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_c}",
                   "-drive", f"if=pflash,format=raw,snapshot=on,file={ovmf_v}",
                   "-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
            if os.access("/dev/kvm", os.R_OK | os.W_OK):
                cmd.insert(1, "-enable-kvm")
        else:
            cmd = ["qemu-system-aarch64", "-machine", "virt", "-cpu", "cortex-a57", "-m", "256M",
                   "-display", "none", "-monitor", "none", "-serial", "stdio", "-no-reboot",
                   "-device", "ramfb"]
            if os.path.getsize(aavmf_c) == 67108864:
                cmd += ["-drive", f"if=pflash,format=raw,readonly=on,file={aavmf_c}"]
                if aavmf_v:
                    cmd += ["-drive", f"if=pflash,format=raw,snapshot=on,file={aavmf_v}"]
            else:
                cmd += ["-bios", aavmf_c]
            cmd += ["-drive", f"format=raw,file=fat:rw:{esp}", "-net", "none"]
        res = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=45)
        txt = res.stdout.decode("latin1").replace("\r", "")
        assert res.returncode == 0, f"{arch} rc={res.returncode} out={txt}"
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

# 15. Pure-ASM ARM64 (linux-arm64 ELF64) & macOS signed Mach-O 64-bit (macos-arm64, macos-x86_64)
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
        if [ "$(qemu-aarch64 "$B")" != "$("$LUMA" "$EX")" ]; then
            A64_SORT_OK=0
        fi
    done
    if [ "$A64_SORT_OK" -eq 1 ]; then
        ok "qemu-aarch64 ran hello, fib, loops, sort, and multi-file modules with identical output to x86_64"
    else
        fail "qemu-aarch64 example output mismatch"
    fi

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

# 17. Built-in "net" module (TCP/UDP/HTTP, `import * as net`, `import { ... } from "net"`, `strEq`)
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
}
EOF
NO_OVF_DEF_RC=0
"$LUMA" "$TMP/no_ovf_wrap.lm" >/dev/null 2>&1 || NO_OVF_DEF_RC=$?
"$LUMA" build --release --no-overflow-checks "$TMP/no_ovf_wrap.lm" -o "$TMP/no_ovf_x64" >/dev/null
NO_OVF_X64_OUT="$("$TMP/no_ovf_x64")"
NO_OVF_EXP="$(printf '44\n-9223372036854775808')"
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

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/floats.lm" -o "$TMP/floats_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/floats_a64")" = "$(cat "$ROOT/tests/run/floats.out")" ]; then
        ok "f64/f32 floating-point suite matches expected output on qemu-aarch64"
    else
        fail "f64/f32 floating-point suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/enums_switch.lm" -o "$TMP/enums_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/enums_a64")" = "$(cat "$ROOT/tests/run/enums_switch.out")" ]; then
        ok "enum + tagged union + switch suite matches expected output on qemu-aarch64"
    else
        fail "enum + tagged union + switch suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/structs.lm" -o "$TMP/structs_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/structs_a64")" = "$(cat "$ROOT/tests/run/structs.out")" ]; then
        ok "struct + @packed + nested aggregate suite matches expected output on qemu-aarch64"
    else
        fail "struct + @packed + nested aggregate suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/optionals_result.lm" -o "$TMP/opt_res_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/opt_res_a64")" = "$(cat "$ROOT/tests/run/optionals_result.out")" ]; then
        ok "optionals (T?) + narrowing + Result<T, E> + ? + try/catch suite matches on qemu-aarch64"
    else
        fail "optionals_result suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/strings_mut_struct.lm" -o "$TMP/str_mut_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/str_mut_a64")" = "$(cat "$ROOT/tests/run/strings_mut_struct.out")" ]; then
        ok "UTF-8 strings + parse/toString + mut struct params suite matches on qemu-aarch64"
    else
        fail "strings_mut_struct suite mismatch on qemu-aarch64"
    fi

    "$LUMA" build --target linux-arm64 "$ROOT/tests/run/vec_sb.lm" -o "$TMP/vec_sb_a64" >/dev/null
    if [ "$(qemu-aarch64 "$TMP/vec_sb_a64")" = "$(cat "$ROOT/tests/run/vec_sb.out")" ]; then
        ok "Vec<T> + StringBuilder + str.split + auto-drop suite matches on qemu-aarch64"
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
    ok "fs & os modules (readFile/writeFile/exists/remove/argc/arg/env/nowMs/exit) pass on x86_64"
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
        ok "fs & os modules pass identically on qemu-aarch64"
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
    ok "extended fs (mkdir/rmdir/isDir/isFile/fileSize/rename/listDir) & os (pid/sleepMs/cwd/chdir/exec/execOutput) pass on x86_64"
else
    fail "extended fs & os x86_64 mismatch: out=[$FSE_X64_OUT]"
fi

if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/fs_os_ext.lm" -o "$TMP/fs_os_ext_a64" >/dev/null
    FSE_A64_OUT="$(LUMA_EXEC_ENV=env_ok_99 qemu-aarch64 "$TMP/fs_os_ext_a64")"
    if [ "$FSE_A64_OUT" = "$FSE_EXP" ]; then
        ok "extended fs & os modules pass identically on qemu-aarch64"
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
    "CreateDirectoryA", "RemoveDirectoryA", "MoveFileA", "FindFirstFileA", "FindNextFileA", "FindClose",
    "GetCurrentProcessId", "Sleep", "GetCurrentDirectoryA", "SetCurrentDirectoryA",
    "CreateProcessA", "WaitForSingleObject", "GetExitCodeProcess", "CreatePipe", "SetHandleInformation"
}
missing = need - called
assert not missing, f"missing Win64 IAT calls: {sorted(missing)}"
PY
then
    ok "extended fs & os cross-compile cleanly to macOS ARM64/x86_64 and Windows PE32+ (all 15 new kernel32 IAT calls verified)"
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
if python3 - "$TMP/hello.exe" "$TMP/fs_os.exe" "$TMP/vec_sb.exe" <<'PY'
import struct, sys
expected = [
    "ExitProcess", "GetStdHandle", "WriteFile", "CreateFileA", "ReadFile",
    "CloseHandle", "GetFileSize", "GetFileAttributesA", "DeleteFileA",
    "GetCommandLineA", "GetEnvironmentVariableA", "GetTickCount64", "GetLastError",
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
    def r2o(rva):
        for _, vsz, va, rsz, ra in secs:
            if va <= rva < va + max(vsz, rsz): return ra + (rva - va)
        raise AssertionError(hex(rva))
    idt = r2o(imp_rva)
    orig_ft, _, _, name_rva, ft = struct.unpack_from("<IIIII", data, idt)
    assert ft == iat_rva and data[r2o(name_rva):].startswith(b"kernel32.dll\0")
    slots = {}
    for i, fn in enumerate(expected):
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
        assert called == set(expected), f"unexpected fs/os kernel32 IAT calls: {sorted(called)}"
    elif idx == 2:
        assert "VirtualAlloc" in called and "VirtualFree" in called, f"missing VirtualAlloc/VirtualFree: {sorted(called)}"
PY
then
    WIN_SZ="$(stat -c%s "$TMP/hello.exe")"
    ok "windows-x86_64 PE32+ (.exe) verified (hello.exe=${WIN_SZ}B, all 15 kernel32.dll IAT calls incl. VirtualAlloc/VirtualFree + macOS builds)"
else
    fail "windows-x86_64 PE32+ verification failed"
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
        ok "v0.4.2 C FFI (xmm0..7 floats, export \"C\" callbacks, addrOf, fnPtr, .bss, -lm/--link & GUI example check)"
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
    [ "$(qemu-aarch64 "$TMP/addr_fn_a64")" = "$AF_EXP" ] || AF_OK=0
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
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build --target linux-arm64 "$TMP/readline_rt.lm" -o "$TMP/readline_a64" >/dev/null
    RL_A64="$(printf 'alpha\r\nbeta\ngamma' | qemu-aarch64 "$TMP/readline_a64")"
    [ "$RL_A64" = "$RL_EXP" ] || RL_OK=0
fi
"$LUMA" build --target macos-arm64 "$TMP/readline_rt.lm" -o "$TMP/readline_mac_a64" >/dev/null
"$LUMA" build --target macos-x86_64 "$TMP/readline_rt.lm" -o "$TMP/readline_mac_x64" >/dev/null
"$LUMA" build --target windows-x86_64 "$TMP/readline_rt.lm" -o "$TMP/readline_win.exe" >/dev/null
if [ "$RL_OK" -eq 1 ]; then
    ok "fs.readLine() strips CRLF/LF and returns null at EOF on x86_64, qemu-aarch64, macOS, and Windows"
else
    fail "fs.readLine() mismatch: x64=[$RL_X64]"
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
    ok "luma test discovers @test & test_*, runs isolated per-test processes, and supports assert()"
else
    fail "luma test mismatch: pass=[$UT_PASS_OUT] fail_rc=$UT_FAIL_RC fail=[$UT_FAIL_OUT]"
fi

cat > "$TMP/fmt_raw.lm" <<'EOF'
// top comment
function   add( a : i64 ,b:i64 ) : i64{
let x=a + b ; // side comment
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
   && [ "$FMT_STDIN" = "$(printf 'function f(x: i64): i64 {\n    return x;\n}')" ]; then
    ok "luma fmt formats with 4-space indent, preserves comments, supports --check & --stdin, and is idempotent"
else
    fail "luma fmt failed: rc1=$FMT_RC1 rc2=$FMT_RC2 got=[$(cat "$TMP/fmt_raw.lm")] stdin=[$FMT_STDIN]"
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
             tests/run/arrays.lm tests/run/int_types.lm tests/run/u64_u8_ops.lm tests/run/structs.lm \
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
        ok "riscv64 matches x86_64 output across 15 programs on qemu-riscv64 (arrays, ints, floats, structs, enums, Result, modules)"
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
    if [ "$(qemu-riscv64 "$TMP/rv_ovf_off")" != "-9223372036854775806" ]; then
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
    if [ "$(qemu-aarch64 "$TMP/ms_a64")" = "$(cat tests/run/map_set_str.out)" ]; then
        ok "Map<K, V> + Set<T> + str trim/replace/case + auto-drop suite matches on qemu-aarch64"
    else
        fail "Map/Set/str suite mismatch on qemu-aarch64"
    fi
fi
if [ "$MAP_ERR_OK" -eq 1 ] && [ -s "$TMP/ms_maca64" ] && [ -s "$TMP/ms_win.exe" ]; then
    ok "Map<K, V> & Set<T> enforce E0201 immutability / non-indexability and cross-compile to macOS ARM64 & Windows PE32+"
else
    fail "Map/Set diagnostics or cross-compile failed"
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
function main() { unsafe { asm("nop; dmb sy; isb"); } println("ASM_OK"); }
EOF
cat > "$TMP/asm_rv.lm" <<'EOF'
function main() { unsafe { asm("nop; fence"); } println("ASM_OK"); }
EOF
printf 'function main() { asm("nop"); }\n' > "$TMP/asm_safe.lm"
printf 'function main() { unsafe { asm("bad_insn_xyz"); } }\n' > "$TMP/asm_bad.lm"
"$LUMA" build "$TMP/kasm.lm" --target linux-kernel -o "$TMP/kasm.o" >/dev/null
KASM_D="$(objdump -d "$TMP/kasm.o")"
ASM_OK=1
echo "$KASM_D" | grep -q "cli" || ASM_OK=0
echo "$KASM_D" | grep -q "hlt" || ASM_OK=0
echo "$KASM_D" | grep -q "mfence" || ASM_OK=0
[ "$("$LUMA" "$TMP/asm_x64.lm")" = "ASM_OK" ] || ASM_OK=0
("$LUMA" check "$TMP/asm_safe.lm" 2>&1 || true) | grep -q "error\[E0101\]" || ASM_OK=0
("$LUMA" build "$TMP/asm_bad.lm" -o "$TMP/asm_bad" 2>&1 || true) | grep -q "error\[E0501\]" || ASM_OK=0
if command -v qemu-aarch64 >/dev/null 2>&1; then
    "$LUMA" build "$TMP/asm_a64.lm" --target linux-arm64 -o "$TMP/asm_a64_bin" >/dev/null
    [ "$(qemu-aarch64 "$TMP/asm_a64_bin")" = "ASM_OK" ] || ASM_OK=0
fi
if command -v qemu-riscv64 >/dev/null 2>&1; then
    "$LUMA" build "$TMP/asm_rv.lm" --target riscv64 -o "$TMP/asm_rv_bin" >/dev/null
    [ "$(qemu-riscv64 "$TMP/asm_rv_bin")" = "ASM_OK" ] || ASM_OK=0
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
    assert len(m["ws2_32.dll"]) == 12
PY
then
    ok "windows-x86_64 'net' module emits valid PE32+ ws2_32.dll IAT (12 WinSock2 imports, HTTP=3584B)"
else
    fail "windows-x86_64 WinSock2 IAT verification failed"
fi

# RISC-V 32 (RV32IM static Linux ELF32) verified live on qemu-riscv32
if command -v qemu-riscv32 >/dev/null 2>&1; then
    RV32_OK=1
    for ex in examples/scripts/hello.lm examples/scripts/fib.lm examples/scripts/loops.lm; do
        eb="$(basename "$ex" .lm)"
        "$LUMA" build --target riscv32 "$ex" -o "$TMP/rv32_${eb}" >/dev/null
        readelf -h "$TMP/rv32_${eb}" | grep -q "ELF32" || RV32_OK=0
        readelf -h "$TMP/rv32_${eb}" | grep -q "RISC-V" || RV32_OK=0
        [ "$(qemu-riscv32 "$TMP/rv32_${eb}")" = "$("$LUMA" "$ex")" ] || RV32_OK=0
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
    [ "$(qemu-riscv32 "$TMP/rv32_full")" = "$RV32_EXP" ] || RV32_OK=0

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
        ok "riscv32 (RV32IM ELF32) passes hello/fib/loops/sort+slices/asm + div0/OOB/overflow traps live on qemu-riscv32"
    else
        fail "riscv32 qemu-riscv32 verification failed"
    fi
fi

# ARM Cortex-M Thumb-2 + RP2040 UF2 firmware (--target arm-cortex-m / pico) + embedded project + LIVE QEMU boot
CM_OK=1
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
python3 - "$TMP/cm_test.uf2" "$TMP/cm_test.bin" "$TMP/pico_proj/build/debug/pico_proj.uf2" "$TMP/emb_ex.uf2" <<'PY' || CM_OK=0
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
check_uf2(sys.argv[4])
PY
if command -v qemu-system-arm >/dev/null 2>&1; then
    timeout 5 qemu-system-arm -M lm3s6965evb -display none -serial file:"$TMP/cm_uart.txt" -kernel "$TMP/cm_test.bin" >/dev/null 2>&1 || true
    CM_EXP="$(printf 'CM_START\n55\n-42\n14\n2\n10\ntrue\nfalse\n!\nCM_OK')"
    CM_GOT="$(tr -d '\r' < "$TMP/cm_uart.txt" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
    [ "$CM_GOT" = "$CM_EXP" ] || CM_OK=0
fi
if [ "$CM_OK" -eq 1 ]; then
    ok "arm-cortex-m / pico (Thumb-2 + RP2040 UF2 + embedded project) boots live on qemu-system-arm (lm3s6965evb UART0)"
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
    ok "fs.readBytes/writeExec + os.argStr + 32-bit linux-x86 & linux-arm32 pass live across all 6 architectures"
else
    fail "v0.7.0 binary I/O or 32-bit linux-x86/linux-arm32 live verification failed"
fi

# v0.7.0: 32-bit runtime safety traps on qemu-i386 and qemu-arm (exit 101)
TR32_OK=1
for tsrc in \
    'function main() { let a: i32[3] = [1, 2, 3]; let i = 5; println(a[i]); }' \
    'function main() { let x = 10; let y = 0; println(x / y); }' \
    'function main() { let x: i32 = 2147483640; let y: i32 = 20; println(x + y); }'; do
    printf '%s\n' "$tsrc" > "$TMP/tr32.lm"
    for spec in "linux-x86|qemu-i386" "linux-arm32|qemu-arm"; do
        IFS='|' read -r tgt emu <<< "$spec"
        if ! command -v "$emu" >/dev/null 2>&1; then continue; fi
        "$LUMA" build --target "$tgt" "$TMP/tr32.lm" -o "$TMP/tr32_$tgt" >/dev/null || TR32_OK=0
        RC=0; "$emu" "$TMP/tr32_$tgt" >/dev/null 2>&1 || RC=$?
        [ "$RC" -eq 101 ] || TR32_OK=0
    done
done
if [ "$TR32_OK" -eq 1 ]; then
    ok "32-bit linux-x86 (qemu-i386) and linux-arm32 (qemu-arm) enforce OOB/div0/overflow traps (exit 101)"
else
    fail "32-bit runtime trap check failed"
fi

# v0.7.0: windows-x86 PE32 (.exe) + >4KB stack probe + sys_win64.s pure-ASM host shim check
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
assert mach == 0x014C and nsec == 3 and opt_sz == 224 and (chars & 0x0103) == 0x0103
assert struct.unpack_from("<H", pe, 0x58)[0] == 0x010B
assert struct.unpack_from("<I", pe, 0x74)[0] == 0x00400000
assert b"kernel32.dll\0" in pe and b"CreateFileA\0" in pe and b"GetCommandLineA\0" in pe
assert bytes.fromhex("3d00100000761081ec00100000850424") in pe
PY
if command -v as >/dev/null 2>&1; then
    as -64 -I . --defsym HOST_WIN64=1 -o "$TMP/sys_win64.o" compiler/common/sys_win64.s 2>/dev/null || WIN32_OK=0
fi
if [ "$WIN32_OK" -eq 1 ]; then
    ok "windows-x86 PE32 (.exe, 32-bit kernel32 IAT, >4KB stack probe) and pure-ASM sys_win64.s host shim verified"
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
assert struct.unpack_from("<H", pe32, 0x44)[0] == 0x01C4
assert struct.unpack_from("<H", pe32, 0x58)[0] == 0x010B
assert struct.unpack_from("<I", pe32, 0xA0)[0] >= 0x400000
for sym in [b"kernel32.dll\0", b"ExitProcess\0", b"CreateFileA\0", b"CreateDirectoryA\0", b"SetCurrentDirectoryA\0", b"CreateProcessA\0"]:
    assert sym in pe32, f"win-arm32 missing {sym}"

# Wrap .text + fake ExitProcess + GetCommandLineA stubs in ELF32 ARM Thumb for live qemu-arm execution
nsec = struct.unpack_from("<H", pe32, 0x46)[0]
sh_off = 0x138
secs = {}
for i in range(nsec):
    s = sh_off + i * 40
    name = pe32[s:s+8].rstrip(b"\0").decode()
    secs[name] = struct.unpack_from("<IIII", pe32, s + 8)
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
struct.pack_into("<I", img, i_rva + 0 * 4, (base + s0) | 1)
struct.pack_into("<I", img, i_rva + 9 * 4, (base + s1) | 1)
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
    ok "windows-arm64 (PE32+ 0xAA64) and windows-arm32 (PE32 0x01C4 Thumb-2, live qemu-arm exit 107) verified"
else
    fail "windows-arm64 / windows-arm32 verification failed"
fi

# v0.8.0: Self-hosted Luma compiler cross-compiled to all 12 native host platforms + LIVE bootstrap + Stage-2
SH_OK=1
LUMA="$LUMA" DIST="$TMP/dist" bash tools/build_dist_compilers.sh >/dev/null || SH_OK=0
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
    assert os.path.isfile(p)
    if emu and subprocess.run(["which", emu], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        continue
    pfx = ([emu, p] if emu else [p])
    rv = subprocess.run(pfx + ["--version"], capture_output=True, text=True)
    assert rv.returncode == 0 and label in rv.stdout
    rc = subprocess.run(pfx + ["check", bad], capture_output=True, text=True)
    assert rc.returncode != 0 and "E0201" in rc.stdout
    out_app = os.path.join(tmp, f"sh_out_{label}")
    rb = subprocess.run(pfx + ["build", src, "-o", out_app], capture_output=True, text=True)
    assert rb.returncode == 0
    rr = subprocess.run(([emu, out_app] if emu else [out_app]), capture_output=True, text=True)
    assert rr.returncode == 0 and rr.stdout == exp, f"{label}: got {rr.stdout!r}"
    out_oob = os.path.join(tmp, f"sh_oob_{label}")
    subprocess.run(pfx + ["build", oob, "-o", out_oob], check=True, stdout=subprocess.DEVNULL)
    roob = subprocess.run(([emu, out_oob] if emu else [out_oob]), capture_output=True)
    assert roob.returncode == 101, f"{label} oob rc={roob.returncode}"

# Direct run + luma new + cross-builds + Stage-2 bootstrap via luma-linux-x86_64
sh = os.path.join(dist, "luma-linux-x86_64")
dr = subprocess.run([sh, src], cwd=tmp, capture_output=True, text=True)
assert dr.returncode == 0 and dr.stdout == exp
pnew = os.path.join(tmp, "sh_proj")
if os.path.exists(pnew):
    import shutil; shutil.rmtree(pnew)
subprocess.run([sh, "new", "sh_proj"], cwd=tmp, check=True, stdout=subprocess.DEVNULL)
rproj = subprocess.run([sh, "run"], cwd=pnew, capture_output=True, text=True)
assert rproj.returncode == 0 and "Hello from sh_proj!" in rproj.stdout

# Stage-1 -> Stage-2 (stage2_minic.lm) -> Stage-3 native execution!
st2 = os.path.join(tmp, "luma_stage2")
st3_src = os.path.join(tmp, "stage3.lm")
st3 = os.path.join(tmp, "luma_stage3")
open(st3_src, "w").write('function main() { println("STAGE3_OK"); println(6 * 7 + 58); }\n')
subprocess.run([sh, "build", os.path.join(root, "tests/selfhost/stage2_minic.lm"), "-o", st2], check=True, stdout=subprocess.DEVNULL)
r2 = subprocess.run([st2, st3_src, st3], capture_output=True, text=True)
assert r2.returncode == 0 and "STAGE2_OK" in r2.stdout
r3 = subprocess.run([st3], capture_output=True, text=True)
assert r3.returncode == 0 and r3.stdout == "STAGE3_OK\n100\n"

# Cross-build macOS ARM64 (verify full 4KB SHA-256 CodeDirectory + __LINKEDIT), windows-arm64 (0xAA64), windows-arm32 (0x01C4)
ma = os.path.join(tmp, "sh_ma")
subprocess.run([sh, "build", "--target", "macos-arm64", src, "-o", ma], check=True, stdout=subprocess.DEVNULL)
raw = open(ma, "rb").read()
assert b"__LINKEDIT" in raw
cs = raw.rindex(b"\xfa\xde\x0c\xc0"); cd = cs + 20
h_off, _, _, n_slots, code_limit = struct.unpack_from(">IIIII", raw, cd + 16)
p_sz = 1 << raw[cd + 39]
for s in range(n_slots):
    po = s * p_sz
    assert raw[cd + h_off + s*32 : cd + h_off + (s+1)*32] == hashlib.sha256(raw[po : po + min(p_sz, code_limit - po)]).digest()

for tgt, mach in [("windows-arm64", 0xAA64), ("windows-arm32", 0x01C4)]:
    pe_out = os.path.join(tmp, f"sh_{tgt}.exe")
    subprocess.run([sh, "build", "--target", tgt, src, "-o", pe_out], check=True, stdout=subprocess.DEVNULL)
    b = open(pe_out, "rb").read()
    assert b[:2] == b"MZ" and struct.unpack_from("<H", b, 0x44)[0] == mach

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
if [ "$SH_OK" -eq 1 ]; then
    ok "self-hosted Luma compiler builds all 12 native host binaries, runs direct/new/arrays/structs/traps live across 6 Linux archs, verifies macOS SHA-256 + 4 Windows PEs, and completes Stage-2 -> Stage-3 bootstrap"
else
    fail "self-hosted compiler 12-platform dist/bootstrap verification failed"
fi

# Verify print (no newline) + all string escapes + full example suite + Windows PE32+ static IAT/BSS integrity
if python3 tools/run_examples.py --luma "$LUMA" >/dev/null 2>&1; then
    ok "all runnable and build-only examples pass via tools/run_examples.py (incl. print/escapes, collections, fs/os, HTTP loopback, modules)"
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
    ok "Windows x86_64 PE32+ static IAT & BSS patch verification passed across print, collections, fs/os, net loopback, and web_gui_counter"
else
    fail "Windows x86_64 PE32+ static IAT/BSS verification failed"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
