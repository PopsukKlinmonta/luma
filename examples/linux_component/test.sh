#!/usr/bin/env bash
# Build in a disposable directory. The module is loaded only inside QEMU.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
luma=$(realpath "${LUMA:-$here/../../build/luma}")
archive=$(realpath "${1:?pass the path to linux-6.12.80.tar.xz}")
digest=c92591d896e79ecddbc3319136f0c2f855e832b397de7593f013ad7590a43e53
[[ $(sha256sum < "$archive" | cut -d ' ' -f1) == "$digest" ]] || {
    echo 'Expected the upstream linux-6.12.80.tar.xz archive' >&2
    exit 1
}
arch=${ARCH:-x86_64}
target=${TARGET:-linux-kernel-c}
cross=${CROSS_COMPILE:-}
work=$(mktemp -d)
boot_log_out=${BOOT_LOG:-}
if [[ -n $boot_log_out && $boot_log_out != /* ]]; then
    boot_log_out="$PWD/$boot_log_out"
fi
cleanup() {
    if [[ -n $boot_log_out && -f $work/boot.log ]]; then
        mkdir -p "$(dirname "$boot_log_out")"
        cp "$work/boot.log" "$boot_log_out"
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
config="$work/guest.config"
case "$arch" in
    i386|mips|mipsel|riscv32) sed '/^CONFIG_64BIT=/d' "$here/guest.config" > "$config" ;;
    *) cp "$here/guest.config" "$config" ;;
esac
init_flags=()
case "$arch" in
    x86_64)
        target=${TARGET:-linux-kernel}
        qemu=(qemu-system-x86_64)
        image=arch/x86/boot/bzImage
        console=ttyS0 ;;
    i386)
        cross=${cross:-i686-linux-gnu-}
        qemu=(qemu-system-i386)
        image=arch/x86/boot/bzImage
        console=ttyS0
        init_flags=(-m32) ;;
    arm|armeb)
        cross=${cross:-arm-linux-gnueabi-}
        qemu=(qemu-system-arm -machine virt -cpu cortex-a15)
        image=arch/arm/boot/zImage
        console=ttyAMA0
        init_flags=(-march=armv7-a -marm -mfloat-abi=soft)
        if [[ $arch == armeb ]]; then
            # Kbuild selects BE8 from the ARMv7 config. PID 1 needs the
            # same byte order and instruction encoding as the guest.
            arch=arm
            echo CONFIG_CPU_BIG_ENDIAN=y >> "$config"
            init_flags+=(-mbig-endian "-Wl,--be8")
        fi ;;
    arm64)
        cross=${cross:-aarch64-linux-gnu-}
        qemu=(qemu-system-aarch64 -machine virt -cpu cortex-a57)
        image=arch/arm64/boot/Image
        console=ttyAMA0 ;;
    loongarch)
        cross=${cross:-loongarch64-linux-gnu-}
        qemu=(qemu-system-loongarch64 -machine virt)
        image=arch/loongarch/boot/vmlinux.elf
        console=ttyS0
        # The virt board reboots through a system controller.
        printf 'CONFIG_POWER_RESET=y\nCONFIG_POWER_RESET_SYSCON=y\n' >> "$config"
        init_flags=(-mabi=lp64s) ;;
    mips|mipsel)
        cross=${cross:-$arch-linux-gnu-}
        qemu=("qemu-system-$arch" -machine malta -cpu 24Kf)
        image=vmlinux
        console=ttyS0
        printf '%s\n' CONFIG_MIPS_MALTA=y CONFIG_CPU_MIPS32_R2=y \
            CONFIG_POWER_RESET=y CONFIG_POWER_RESET_SYSCON=y >> "$config"
        init_flags=(-march=mips32r2 -mabi=32)
        if [[ $arch == mipsel ]]; then
            arch=mips
            echo CONFIG_CPU_LITTLE_ENDIAN=y >> "$config"
            init_flags+=(-EL)
        else
            echo CONFIG_CPU_BIG_ENDIAN=y >> "$config"
            init_flags+=(-EB)
        fi ;;
    powerpc)
        cross=${cross:-powerpc64-linux-gnu-}
        qemu=(qemu-system-ppc64 -machine pseries)
        image=vmlinux
        console=hvc0
        printf '%s\n' CONFIG_PPC64=y CONFIG_PPC_BOOK3S_64=y CONFIG_PPC_PSERIES=y \
            CONFIG_HVC_CONSOLE=y CONFIG_PPC_OF_BOOT_TRAMPOLINE=y >> "$config"
        init_flags=(-m64 -mbig-endian -mno-vsx) ;;
    s390)
        cross=${cross:-s390x-linux-gnu-}
        qemu=(qemu-system-s390x -machine s390-ccw-virtio)
        image=arch/s390/boot/bzImage
        console=ttysclp0
        init_flags=(-m64) ;;
    riscv|riscv32)
        image=arch/riscv/boot/Image
        console=ttyS0
        if [[ $arch == riscv32 ]]; then
            arch=riscv
            cross=${cross:-riscv32-linux-gnu-}
            qemu=(qemu-system-riscv32 -machine virt)
            echo CONFIG_NONPORTABLE=y >> "$config"
            echo CONFIG_ARCH_RV32I=y >> "$config"
            init_flags=(-march=rv32imac_zicsr_zifencei -mabi=ilp32)
        else
            cross=${cross:-riscv64-linux-gnu-}
            qemu=(qemu-system-riscv64 -machine virt)
            init_flags=(-march=rv64imac_zicsr_zifencei -mabi=lp64)
        fi ;;
    *) echo "Unsupported guest architecture: $arch" >&2; exit 2 ;;
esac
if [[ $arch != x86_64 && $target == linux-kernel ]]; then
    echo 'Use TARGET=linux-kernel-c for cross-builds' >&2
    exit 2
fi
for tool in "${qemu[0]}" "${cross}gcc"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Missing required tool: $tool" >&2
        exit 2
    fi
done

cd "$work"
tar -xf "$archive"
kernel="$work/linux-6.12.80"
case "$target" in
    linux-kernel)
        "$luma" build --target linux-kernel --release "$here/component.lm" -o component.o
        python3 "$here/check_object.py" component.o
        mv component.o component.o_shipped
        components=(component.o_shipped) ;;
    linux-kernel-c)
        "$luma" build --target linux-kernel-c --release "$here/component.lm" -o component.c
        "$luma" build --target linux-kernel-c --release "$here/../../tools/kernel/arrays.lm" -o arrays.c
        components=(component.c arrays.c) ;;
    *) echo 'Expected TARGET=linux-kernel or TARGET=linux-kernel-c' >&2; exit 1 ;;
esac
mkdir module "$kernel/drivers/luma"
for dest in module "$kernel/drivers/luma"; do
    cp "$here/adapter.c" "$dest/"
    cp "$here/Kbuild" "$dest/Makefile"
    cp "${components[@]}" "$dest/"
done
printf '\nobj-y += luma/\n' >> "$kernel/drivers/Makefile"
build=(make -C "$kernel" ARCH="$arch" CROSS_COMPILE="$cross" -j"${JOBS:-4}")
"${build[@]}" KCONFIG_ALLCONFIG="$config" allnoconfig
"${build[@]}" "${image##*/}" modules
if [[ $arch != x86_64 ]]; then
    "${build[@]}" headers_install INSTALL_HDR_PATH="$work/uapi"
    init_flags+=(-I"$work/uapi/include")
fi
"${build[@]}" M="$work/module" modules
"${cross}gcc" "${init_flags[@]}" -I"$kernel/tools/include/nolibc" -nostdlib -static -fno-stack-protector -fno-pie -Os \
    -Wl,-z,noexecstack -o init "$here/init.c"
cat >list <<'LIST'
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
file /init init 755 0 0
file /luma_account.ko module/luma_account.ko 644 0 0
LIST
"$kernel/usr/gen_init_cpio" list >ramfs
timeout 60s "${qemu[@]}" -accel "${ACCEL:-tcg}" -no-reboot -display none \
    -monitor none -nic none -serial stdio -m 256M -kernel "$kernel/$image" \
    -initrd ramfs -append "console=$console panic=1" | tr -d '\r' | tee boot.log
grep -Fxq 'luma: built-in verified 4608 bytes' boot.log
test "$(grep -Fxc 'luma: module verified 4608 bytes' boot.log)" -eq 3
test "$(grep -Fxc 'luma: module unloaded' boot.log)" -eq 3
grep -Fxq 'luma: userspace verified three module cycles' boot.log
if [[ $target == linux-kernel-c ]]; then
    test "$(grep -Fxc 'luma: checked all four array slots' boot.log)" -eq 4
fi
if grep -Eq 'Kernel panic|BUG:|WARNING:|Oops:' boot.log; then exit 1; fi
