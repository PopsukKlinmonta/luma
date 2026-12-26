#!/usr/bin/env bash
# Cross-compile the self-hosted Luma compiler into standalone zero-dep native host binaries for all 12 platforms.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
DIST="${DIST:-$ROOT/build/dist}"
mkdir -p "$DIST"

# Each build gets its own host defaults. Concurrent builds and interrupted
# processes must never change the tracked compiler sources.
src="$(mktemp -d "${TMPDIR:-/tmp}/luma-host.XXXXXXXX")"
trap 'rm -rf "$src"' EXIT
cp "$ROOT"/compiler_selfhost/src/*.lm "$src/"
HOST_FILE="$src/host_target.lm"

# Format: <build_target>|<host_default_id>|<host_name>|<output_filename>
PLATFORMS=(
    "x86_64|0|linux-x86_64|luma-linux-x86_64"
    "linux-arm64|1|linux-arm64|luma-linux-arm64"
    "linux-arm32|2|linux-arm32|luma-linux-arm32"
    "linux-x86|3|linux-x86|luma-linux-x86"
    "riscv64|4|linux-riscv64|luma-linux-riscv64"
    "riscv32|5|linux-riscv32|luma-linux-riscv32"
    "macos-arm64|6|macos-arm64|luma-macos-arm64"
    "macos-x86_64|7|macos-x86_64|luma-macos-x86_64"
    "windows-x86_64|8|windows-x86_64|luma-windows-x86_64.exe"
    "windows-x86|9|windows-x86|luma-windows-x86.exe"
    "windows-arm64|10|windows-arm64|luma-windows-arm64.exe"
    "windows-arm32|11|windows-arm32|luma-windows-arm32.exe"
)

for entry in "${PLATFORMS[@]}"; do
    IFS='|' read -r tgt tid hname outname <<< "$entry"
    cat > "$HOST_FILE" <<EOF
export function hostDefaultTarget(): i64 {
    return $tid;
}

export function hostTargetName(): str {
    return "$hname";
}
EOF
    "$LUMA" build --target "$tgt" "$src/main.lm" -o "$DIST/$outname"
done

echo "All 12 native host compiler binaries built in $DIST:"
ls -lh "$DIST"
