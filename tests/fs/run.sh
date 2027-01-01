#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
luma="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

if [[ ${2:-} == --wine ]]; then
    "$luma" build --release --target windows-x86_64 "$src/file_io.lm" -o io.exe
    wine ./io.exe > actual
else
    "$luma" build --release "$src/file_io.lm" -o io
    for f in binary text; do
        printf 'old contents' > "$f.target"
        ln "$f.target" "$f.original"
        ln -s "$f.target" "$f"
    done
    ./io > actual
    for f in binary text; do
        [[ -L $f && $f -ef $f.original ]]
    done
    [[ -x program ]]
fi

diff -u "$src/file_io.out" actual
printf 'é!' | cmp - text
printf 'é!\0Z' | cmp - binary
cmp binary program

head -c 61440 /dev/zero | tr '\0' a > large
head -c 61440 /dev/zero | tr '\0' b > second
if [[ ${2:-} == --wine ]]; then
    "$luma" build --release --target windows-x86_64 "$src/local_reads.lm" -o reads.exe
    wine ./reads.exe
    exit 0
fi
"$luma" build --release "$src/local_reads.lm" -o local_reads
# Over 170 MiB pass through the loops, with at most two local strings live.
(ulimit -c 0; ulimit -v 16384; ./local_reads)

"$luma" build --release "$src/errors.lm" -o errors
./errors missing read
./errors . write
if [[ -c /dev/full ]]; then ./errors /dev/full write; fi
./errors . read
: > empty
./errors empty empty
if command -v qemu-aarch64 >/dev/null; then
    for mode in debug release; do
        flags=()
        if [[ $mode == release ]]; then flags+=(--release); fi
        "$luma" build --target linux-arm64 "${flags[@]}" "$src/errors.lm" -o arm-errors
        qemu-aarch64 ./arm-errors / directory
        qemu-aarch64 ./arm-errors missing read
        qemu-aarch64 ./arm-errors empty empty
    done
fi

# Force a short write followed by EFBIG. A previous suffix must not survive.
for file in short-text short-bytes short-exec; do printf WXYZ > "$file"; done
python3 - <<'PY'
import os
import resource
import signal
signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
resource.setrlimit(resource.RLIMIT_FSIZE, (2, 2))
os.execv("./errors", ["./errors", "short-text", "partial"])
PY
printf fa | cmp - short-text
printf '\1\1' | cmp - short-bytes
cmp short-bytes short-exec
