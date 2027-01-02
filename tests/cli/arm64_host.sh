#!/usr/bin/env bash
# On Linux x86-64, run the ARM64 compiler and exercise both embedded x86 runtimes.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The Makefile generates host-specific includes under build/gen.
cp -R "$root"/{Makefile,VERSION,compiler,tools} "$tmp/"
cd "$tmp"
# Long conditional branches must not intercept local numeric jumps.
python3 -B - <<'PYTHON'
from tools.x64_to_arm64 import Translator

code = Translator("linux", {}, {}).translate_lines([
    "cmp rax, 0", "je 1f", "jne external_fn", "1:", "ret",
])
assert code.count("\n1:") == 1 and "b.eq 1f" in code, code
PYTHON
make -j4 HOST_ARCH=aarch64 AS="clang -c --target=aarch64-linux-gnu" LD=ld.lld
compiler=(qemu-aarch64 ./build/luma)
for template in app lib http; do
    project="sample_$template"
    "${compiler[@]}" new "$project" --template "$template"
    grep -Fx 'target = "linux-arm64"' "$project/luma.toml"
    # The HTTP template imports an external package. Keep this check offline.
    if [[ $template == http ]]; then continue; fi
    (cd "$project" && qemu-aarch64 ../build/luma build)
    python3 - "$project/build/debug/$project" <<'PYTHON'
from pathlib import Path
import sys

image = Path(sys.argv[1]).read_bytes()
assert image[:4] == b"\x7fELF" and int.from_bytes(image[18:20], "little") == 183
PYTHON
done
python3 "$root/tests/cli/host_parity.py" --write reference.json "$root/build/luma"
python3 "$root/tests/cli/host_parity.py" --compare reference.json "${compiler[@]}"
python3 "$root/tests/cli/arm64_runtime.py" ./build/luma
python3 "$root/tests/cli/busy_output.py" "${compiler[@]}"
python3 "$root/tests/cli/output_failure.py" "${compiler[@]}"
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
if "${compiler[@]}" package 2>error.log; then
    echo "ARM64 host claimed to create an archive" >&2
    exit 1
fi
grep -F 'requires the full Linux x86-64 compiler' error.log
