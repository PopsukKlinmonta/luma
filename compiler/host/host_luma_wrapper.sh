#!/usr/bin/env sh
# compiler/host/host_luma_wrapper.sh
# Cross-host Docker wrapper for Luma (fallback for non-Linux-x86_64 hosts).
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
ELF="$SCRIPT_DIR/luma.elf"
RUNNER_OBJ="$SCRIPT_DIR/obj/host_elf_runner.o"
DOCKER_IMAGE="${LUMA_DOCKER_IMAGE:-luma-toolchain:amd64}"
HOST_OS="$(uname -s)"
HOST_ARCH="$(uname -m)"
WORKDIR="$(pwd)"

IS_WIN=0
case "$HOST_OS" in
    MINGW*|MSYS*|CYGWIN*)
        IS_WIN=1
        export MSYS_NO_PATHCONV=1
        export MSYS2_ARG_CONV_EXCL='*'
        ;;
esac

if ! docker info >/dev/null 2>&1; then
    echo "error: Docker daemon is not running. Start Docker to run luma on ${HOST_OS}/${HOST_ARCH}." >&2
    exit 1
fi

to_docker_host_path() {
    if [ "$IS_WIN" -eq 1 ] && command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"
    else printf '%s' "$1"; fi
}

is_covered() {
    case "$1" in
        "$ROOT_DIR"|"$ROOT_DIR"/*|"$WORKDIR"|"$WORKDIR"/*|/tmp|/tmp/*|/private/tmp|/private/tmp/*) return 0 ;;
        *) return 1 ;;
    esac
}

find_host_cc() {
    for c in "${LUMA_HOST_CC:-}" cc clang gcc; do
        if [ -n "$c" ] && command -v "$c" >/dev/null 2>&1; then printf '%s' "$c"; return 0; fi
    done
    return 1
}

EXTRA_MOUNT_DIR=""
prev_was_o=0
for arg in "$@"; do
    cand=""
    if [ "$prev_was_o" -eq 1 ]; then prev_was_o=0; cand="$(dirname -- "$arg")"
    elif [ "$arg" = "-o" ]; then prev_was_o=1
    elif [ -e "$arg" ]; then cand="$(dirname -- "$arg")"; fi
    if [ -n "$cand" ] && [ -d "$cand" ]; then
        abs_dir="$(CDPATH= cd -- "$cand" && pwd)"
        if ! is_covered "$abs_dir"; then EXTRA_MOUNT_DIR="$abs_dir"; fi
    fi
done

ROOT_HOST="$(to_docker_host_path "$ROOT_DIR")"
WORK_HOST="$(to_docker_host_path "$WORKDIR")"
TMP_HOST="$(to_docker_host_path /tmp)"
EXTRA_HOST=""
if [ -n "$EXTRA_MOUNT_DIR" ]; then EXTRA_HOST="$(to_docker_host_path "$EXTRA_MOUNT_DIR")"; fi

run_docker() {
    case "$WORKDIR" in
        "$ROOT_DIR"|"$ROOT_DIR"/*|/tmp|/tmp/*)
            if [ -n "$EXTRA_MOUNT_DIR" ]; then
                docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$EXTRA_HOST:$EXTRA_MOUNT_DIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
            else
                docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
            fi ;;
        *)
            if [ -n "$EXTRA_MOUNT_DIR" ]; then
                docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$WORK_HOST:$WORKDIR" -v "$EXTRA_HOST:$EXTRA_MOUNT_DIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
            else
                docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$WORK_HOST:$WORKDIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
            fi ;;
    esac
}

package_for_host() {
    out_path="$1"
    TMP_ELF="$(mktemp /tmp/luma-elf.XXXXXX)"
    mv "$out_path" "$TMP_ELF"
    HOST_CC=""
    if HOST_CC="$(find_host_cc)" && [ -f "$RUNNER_OBJ" ]; then
        if [ "$HOST_OS" = "Darwin" ]; then
            if "$HOST_CC" -o "$out_path" "$RUNNER_OBJ" -Wl,-sectcreate,__DATA,__luma_elf,"$TMP_ELF"; then
                chmod +x "$out_path"; rm -f "$TMP_ELF"
                printf "Packaged -> %s (standalone macOS %s Mach-O binary)\n" "$out_path" "$HOST_ARCH"
                return 0
            fi
        fi
    fi
    mv "$TMP_ELF" "$out_path"
}

if [ "${1:-}" = "build" ] && [ "${LUMA_RAW_ELF:-0}" != "1" ]; then
    OUT_LOG="$(mktemp /tmp/luma-build-log.XXXXXX)"
    trap 'rm -f "$OUT_LOG"' EXIT
    RC=0
    run_docker "$@" >"$OUT_LOG" || RC=$?
    cat "$OUT_LOG"
    if [ "$RC" -ne 0 ]; then exit "$RC"; fi
    OUT_PATH="$(sed -n 's/^Compiled -> \(.*\) ([0-9]* bytes, .*)$/\1/p' "$OUT_LOG" | head -n 1)"
    if [ -n "$OUT_PATH" ] && [ -f "$OUT_PATH" ]; then
        MAGIC="$(od -An -tx1 -N 4 "$OUT_PATH" 2>/dev/null | tr -d ' \n')"
        if [ "$MAGIC" = "7f454c46" ]; then package_for_host "$OUT_PATH"; fi
    fi
    exit 0
fi

case "$WORKDIR" in
    "$ROOT_DIR"|"$ROOT_DIR"/*|/tmp|/tmp/*)
        if [ -n "$EXTRA_MOUNT_DIR" ]; then
            exec docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$EXTRA_HOST:$EXTRA_MOUNT_DIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
        else
            exec docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
        fi ;;
    *)
        if [ -n "$EXTRA_MOUNT_DIR" ]; then
            exec docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$WORK_HOST:$WORKDIR" -v "$EXTRA_HOST:$EXTRA_MOUNT_DIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
        else
            exec docker run --rm --platform linux/amd64 -v "$ROOT_HOST:$ROOT_DIR" -v "$TMP_HOST:/tmp" -v "$WORK_HOST:$WORKDIR" -w "$WORKDIR" "$DOCKER_IMAGE" "$ELF" "$@"
        fi ;;
esac
