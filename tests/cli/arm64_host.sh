#!/usr/bin/env bash
# On Linux x86-64, run the ARM64 compiler and exercise both embedded x86 runtimes.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The Makefile generates host-specific includes under build/gen.
cp -R "$root"/{Makefile,VERSION,compiler,tools} "$tmp/"
cd "$tmp"
make -j4 HOST_ARCH=aarch64 AS="clang -c --target=aarch64-linux-gnu" LD=ld.lld
compiler=(qemu-aarch64 ./build/luma)
python3 "$root/tests/cli/arm64_runtime.py" ./build/luma
python3 "$root/tests/cli/busy_output.py" "${compiler[@]}"
python3 "$root/tests/cli/format_write.py" "${compiler[@]}"
printf 'sample file' > sample
cat > read.lm <<'LM'
import * as fs from "fs";
function main() {
    try { println(fs.readFile("sample")?); } catch (e) { println(e); }
}
LM
cat > write.lm <<'LM'
import * as fs from "fs";
function main() {
    switch (fs.writeFile("missing/out", "x")) {
        case ok(n): { println(0); }
        case err(code): { println(code); }
    }
}
LM
for spec in "x86_64 read" "linux-x86 write"; do
    read -r target name <<< "$spec"
    "$root/build/luma" build --target "$target" --release --single-core "$name.lm" -o reference
    "${compiler[@]}" build --target "$target" --release --single-core "$name.lm" -o "$name"
    cmp reference "$name"
done
test "$(./read)" = 'sample file'
test "$(qemu-i386 ./write)" = 2
# The ARM64 host must preserve the embedded x86 templates and their
# relative branches. Test mutable strings separately from stable ranges.
for name in str_range_copy str_range_equal string_mutation; do
    cp "$root/tests/run/$name.lm" .
    flags=(build --target x86_64 --release --single-core "$name.lm")
    "$root/build/luma" "${flags[@]}" -o reference
    "${compiler[@]}" "${flags[@]}" -o "$name"
    cmp reference "$name"
    "./$name" > actual
    cmp "$root/tests/run/$name.out" actual
done
# Compare constant affine loops, unsigned casts, debug & release builds across
# x86_64, macos-x86_64, linux-arm64, linux-x86, riscv32, riscv64, and mbr (#82).
cat > affine.lm <<'LM'
function main() {
    let s: i64 = 7;
    for (const i of 0..10) { s = (s * 5 + 3) & 511; }
    println(s);
    let t: i64 = 1;
    for (const i of 0..33) { t = (t * 9 + 5) & 2047; }
    println(t);
}
LM
cat > casts.lm <<'LM'
function main() {
    let i: i64 = 0;
    let total: i64 = 0;
    while (i < 5) {
        const b = (i * 100) as u8;
        const w = (i * 30000) as u16;
        total = total + (b as i64) + (w as i64);
        i = i + 1;
    }
    println(total);
}
LM
for prog in affine casts; do
    for target in x86_64 macos-x86_64 linux-arm64 linux-x86 riscv32 riscv64; do
        for mode in "" "--release"; do
            flags=(build --target "$target" --single-core)
            if [ -n "$mode" ]; then flags+=("$mode"); fi
            flags+=("$prog.lm")
            "$root/build/luma" "${flags[@]}" -o reference
            "${compiler[@]}" "${flags[@]}" -o out_bin
            cmp reference out_bin
            if [ "$prog" = affine ] && [ "$target" = x86_64 ]; then
                test "$(./out_bin)" = "$(printf '265\n1070')"
            elif [ "$prog" = affine ] && [ "$target" = linux-arm64 ]; then
                test "$(qemu-aarch64 ./out_bin)" = "$(printf '265\n1070')"
            elif [ "$prog" = casts ] && [ "$target" = x86_64 ]; then
                test "$(./out_bin)" = "169416"
            fi
        done
    done
done
cat > boot.lm <<'LM'
function main() {
    println("one");
    println("two");
}
LM
for mode in "" "--release"; do
    flags=(build --target mbr --single-core)
    if [ -n "$mode" ]; then flags+=("$mode"); fi
    flags+=(boot.lm)
    "$root/build/luma" "${flags[@]}" -o mbr_ref.bin
    "${compiler[@]}" "${flags[@]}" -o mbr_arm.bin
    cmp mbr_ref.bin mbr_arm.bin
done
# Compare representative tests/run programs across x86_64 and linux-arm64 in
# both debug and release modes (#82).
for name in affine_range arrays enums_switch floats int_types loops optionals_result structs unsigned_math vec_sb; do
    cp "$root/tests/run/$name.lm" .
    for target in x86_64 linux-arm64; do
        for mode in "" "--release"; do
            flags=(build --target "$target" --single-core)
            if [ -n "$mode" ]; then flags+=("$mode"); fi
            flags+=("$name.lm")
            "$root/build/luma" "${flags[@]}" -o reference
            "${compiler[@]}" "${flags[@]}" -o out_bin
            cmp reference out_bin
        done
    done
done
# Compare constant affine loops, unsigned casts, debug & release builds across
# x86_64, linux-arm64, linux-x86, riscv32, and mbr (#82).
cat > parity.lm <<'LM'
function affineSum(n: i64): i64 {
    let acc = 0;
    for (let i = 0; i < n; i += 1) {
        acc += i * 3 + 7;
    }
    return acc;
}
function ucast(x: i32): u64 {
    const a: u8 = (x & 255) as u8;
    const b: u16 = (x & 65535) as u16;
    const c: u32 = x as u32;
    return (a as u64) + (b as u64) + (c as u64);
}
function main() {
    println(affineSum(100));
    println(ucast(70000));
}
LM
for target in x86_64 linux-arm64 linux-x86 riscv32; do
    for mode in "" "--release"; do
        flags=(build --target "$target" --single-core)
        if [ -n "$mode" ]; then flags+=("$mode"); fi
        flags+=(parity.lm)
        "$root/build/luma" "${flags[@]}" -o reference
        "${compiler[@]}" "${flags[@]}" -o out_bin
        cmp reference out_bin
    done
done
cat > mbr_check.lm <<'LM'
function main() {
    println("A");
    println("B");
}
LM
"$root/build/luma" build --target mbr --single-core mbr_check.lm -o mbr_ref.bin
"${compiler[@]}" build --target mbr --single-core mbr_check.lm -o mbr_arm.bin
cmp mbr_ref.bin mbr_arm.bin
if "${compiler[@]}" package 2>error.log; then
    echo "ARM64 host claimed to create an archive" >&2
    exit 1
fi
grep -F 'requires the full Linux x86-64 compiler' error.log
