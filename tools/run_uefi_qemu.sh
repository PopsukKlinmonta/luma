#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DISPLAY_ARGS=(-serial stdio)
EFI=""
for arg in "$@"; do
    case "$arg" in
        --nographic|-n)
            DISPLAY_ARGS=(-nographic -serial mon:stdio)
            ;;
        *)
            EFI="$arg"
            ;;
    esac
done
EFI="${EFI:-$ROOT/build/uefi_hello.efi}"
if [ ! -f "$EFI" ]; then
    make -C "$ROOT" uefi-demo
fi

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

if [ -z "$OVMF_CODE" ]; then
    echo "error: OVMF firmware (OVMF_CODE*.fd / OVMF_VARS*.fd) not found" >&2
    exit 1
fi

ESP="$(mktemp -d)"
trap 'rm -rf "$ESP"' EXIT
mkdir -p "$ESP/EFI/BOOT"
cp "$EFI" "$ESP/EFI/BOOT/BOOTX64.EFI"

KVM_ARGS=()
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    KVM_ARGS=(-enable-kvm)
fi

echo "Booting $EFI in QEMU + OVMF (close window to quit; pass --nographic for headless)..."
qemu-system-x86_64 "${KVM_ARGS[@]}" \
    -machine q35 \
    "${DISPLAY_ARGS[@]}" \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
    -drive "if=pflash,format=raw,snapshot=on,file=$OVMF_VARS" \
    -drive "format=raw,file=fat:rw:$ESP" \
    -net none
