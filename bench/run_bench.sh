#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
TMP="$ROOT/build/bench_tmp"
mkdir -p "$TMP"

echo "=== Luma Compile-Speed & Binary-Size Benchmark ==="
printf "Compiler binary size (pure ASM, zero libc): %s bytes\n" "$(stat -c%s "$LUMA")"

# Measure 50 full compiles from source -> ELF64
START_NS=$(date +%s%N)
for i in $(seq 1 50); do
    "$LUMA" build "$ROOT/examples/scripts/fib.lm" -o "$TMP/fib_bin" >/dev/null
done
END_NS=$(date +%s%N)
AVG_US=$(( (END_NS - START_NS) / 50 / 1000 ))

"$LUMA" build "$ROOT/examples/scripts/hello.lm" -o "$TMP/hello_bin" >/dev/null
"$LUMA" build --target mbr "$ROOT/examples/mbr_boot/src/main.lm" -o "$TMP/mbr.bin" >/dev/null

printf "Average compile time (fib.lm -> native ELF64): ~%s microseconds (~%.2f ms)\n" "$AVG_US" "$(awk "BEGIN{print $AVG_US/1000}")"
printf "Output ELF64 size (hello.lm): %s bytes\n" "$(stat -c%s "$TMP/hello_bin")"
printf "Output ELF64 size (fib.lm):   %s bytes\n" "$(stat -c%s "$TMP/fib_bin")"
printf "Output MBR size (mbr_boot):   %s bytes (exact 1 sector)\n" "$(stat -c%s "$TMP/mbr.bin")"

rm -rf "$TMP"
