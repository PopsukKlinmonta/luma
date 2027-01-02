#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

NOGRAPHIC=0
EFI=""
for arg in "$@"; do
    case "$arg" in
        --nographic|-n)
            NOGRAPHIC=1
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

# Detect architecture from PE32+ COFF Machine field (offset e_lfanew + 4)
PE_OFF="$(od -An -tu4 -j 60 -N 4 "$EFI" | tr -d ' \n')"
PE_MACH="$(od -An -tx2 -j $((PE_OFF + 4)) -N 2 "$EFI" | tr -d ' \n')"

ESP="$(mktemp -d)"
trap 'rm -rf "$ESP"' EXIT
mkdir -p "$ESP/EFI/BOOT"

if [ "$PE_MACH" = "aa64" ]; then
    FW_CODE=""
    FW_VARS=""
    for pair in \
        "/usr/share/edk2/aarch64/QEMU_EFI.fd:/usr/share/edk2/aarch64/QEMU_VARS.fd" \
        "/usr/share/edk2/aarch64/QEMU_EFI-silent-pflash.raw:/usr/share/edk2/aarch64/vars-template-pflash.raw" \
        "/usr/share/AAVMF/AAVMF_CODE.fd:/usr/share/AAVMF/AAVMF_VARS.fd" \
        "/usr/share/qemu-efi-aarch64/QEMU_EFI.fd:"; do
        c="${pair%%:*}"
        v="${pair##*:}"
        if [ -r "$c" ] && { [ -z "$v" ] || [ -r "$v" ]; }; then
            FW_CODE="$c"
            FW_VARS="$v"
            break
        fi
    done
    if [ -z "$FW_CODE" ]; then
        echo "error: AArch64 EDK2/AAVMF firmware (QEMU_EFI.fd / AAVMF_CODE.fd) not found" >&2
        exit 1
    fi

    cp "$EFI" "$ESP/EFI/BOOT/BOOTAA64.EFI"
    if [ "$NOGRAPHIC" -eq 1 ]; then
        DISPLAY_ARGS=(-nographic -device ramfb -serial mon:stdio)
    else
        DISPLAY_ARGS=(-device ramfb -serial stdio)
    fi
    PFLASH_ARGS=(-drive "if=pflash,format=raw,readonly=on,file=$FW_CODE")
    if [ -n "$FW_VARS" ]; then
        PFLASH_ARGS+=(-drive "if=pflash,format=raw,snapshot=on,file=$FW_VARS")
    fi

    echo "Booting $EFI (AArch64) in QEMU + EDK2 (close window to quit; pass --nographic for headless)..."
    qemu-system-aarch64 \
        -machine virt \
        -cpu cortex-a57 \
        -m 256M \
        "${DISPLAY_ARGS[@]}" \
        "${PFLASH_ARGS[@]}" \
        -drive "format=raw,file=fat:rw:$ESP" \
        -net none
else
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

    cp "$EFI" "$ESP/EFI/BOOT/BOOTX64.EFI"
    if [ "$NOGRAPHIC" -eq 1 ]; then
        DISPLAY_ARGS=(-nographic -serial mon:stdio)
    else
        DISPLAY_ARGS=(-serial stdio)
    fi
    KVM_ARGS=()
    if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
        KVM_ARGS=(-enable-kvm)
    else
        KVM_ARGS=(-cpu max)
    fi

    echo "Booting $EFI (x86_64) in QEMU + OVMF (close window to quit; pass --nographic for headless)..."
    qemu-system-x86_64 "${KVM_ARGS[@]}" \
        -machine q35 \
        "${DISPLAY_ARGS[@]}" \
        -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
        -drive "if=pflash,format=raw,snapshot=on,file=$OVMF_VARS" \
        -drive "format=raw,file=fat:rw:$ESP" \
        -net none
fi
