#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG="${1:-$ROOT/build/mbr_boot.bin}"
if [ ! -f "$IMG" ]; then
    make -C "$ROOT" mbr-demo
fi
echo "Booting $IMG in QEMU (Ctrl-A then X to quit)..."
exec qemu-system-x86_64 -nographic -serial mon:stdio -drive "format=raw,file=$IMG,if=ide" -boot c
