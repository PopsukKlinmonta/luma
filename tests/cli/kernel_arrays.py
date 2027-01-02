"""Run portable kernel arrays and internal slice calls through host C compilers."""

import os
from pathlib import Path
import resource
import shlex
import shutil
import signal
import subprocess as sp
import sys
import tempfile


SOURCE = """
extern "C" function nextValue(): i64;
extern "C" function nextIndex(): i64;

export "C" function sequence(): i64 {
    unsafe {
        let xs: i64[3] = [nextValue(), nextValue(), nextValue()];
        const repeated: i64[3] = [nextValue(); 3];
        xs[nextIndex()] += nextValue();
        return xs[0] * 10000 + xs[nextIndex()] * 1000 + xs[2] * 100
             + repeated[0] * 10 + repeated[2];
    }
}

export "C" function localBuffer(writeAt: i64, readAt: i64, value: i16): i64 {
    let data: i16[3] = [11, 22, 33];
    data[writeAt] = value;
    return (data[readAt] as i64) + data.len();
}

function update(bytes: u8[], index: i64, value: u8) {
    bytes[index] = value;
}
function lookup(xs: readonly i64[], index: i64): i64 {
    return xs[index] + xs.len();
}
function forward(w: i64, xs: readonly i64[], bytes: u8[], r: i64): i64 {
    update(bytes, w, 255);
    return lookup(xs, r) + bytes.len();
}

export "C" function sliceBuffer(writeAt: i64, readAt: i64): i64 {
    let bytes: u8[4] = [7; 4];
    const xs: i64[5] = [10, 20, 30, 40, 50];
    let total = forward(writeAt, xs, bytes, readAt);
    for (const i of 0..bytes.len()) {
        total += (bytes[i] as i64) * (i + 1);
    }
    return total;
}
"""

DRIVER = """
#include <stdint.h>
#include <stdlib.h>

static int64_t calls, indexOrder;
int64_t nextValue(void) { return ++calls; }
int64_t nextIndex(void) { indexOrder = 10 * indexOrder + calls; return 1; }
int64_t sequence(void);
int64_t localBuffer(int64_t, int64_t, int16_t);
int64_t sliceBuffer(int64_t, int64_t);

#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)
int main(int argc, char **argv) {
    if (argc == 3) {
        int64_t index = strtoll(argv[2], 0, 10);
        switch (argv[1][0]) {
        case 'r': localBuffer(0, index, 1); break;
        case 'w': localBuffer(index, 0, 1); break;
        case 'R': sliceBuffer(0, index); break;
        case 'W': sliceBuffer(index, 0); break;
        default: return 1;
        }
        return 0;
    }
    /* xs = [1, 2 + 5, 3], repeated = [4, 4, 4]. Each index runs once. */
    CHECK(sequence() == 17344);
    CHECK(calls == 5 && indexOrder == 45);
    CHECK(localBuffer(0, 0, INT16_MIN) == INT16_MIN + 3);
    CHECK(localBuffer(2, 2, INT16_MAX) == INT16_MAX + 3);
    CHECK(localBuffer(0, 2, 0) == 33 + 3);
    CHECK(localBuffer(2, 1, 0) == 22 + 3);
    /* The weighted sum checks both the write position and untouched bytes. */
    CHECK(sliceBuffer(0, 4) == 50 + 5 + 4 + 255 + 7 * (2 + 3 + 4));
    CHECK(sliceBuffer(3, 0) == 10 + 5 + 4 + 7 * (1 + 2 + 3) + 255 * 4);
    return 0;
}
"""


def main():
    default = Path(__file__).resolve().parents[2] / "build/luma"
    luma = Path(sys.argv[1] if len(sys.argv) > 1 else os.environ.get("LUMA", default)).resolve()
    compilers = [[cc] for cc in ("gcc", "clang") if shutil.which(cc)]
    if "CC" in os.environ or not compilers:
        compilers = [shlex.split(os.environ.get("CC", "cc"))]
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        (path / "buffers.lm").write_text(SOURCE)
        (path / "probe.c").write_text(DRIVER)
        target = ["--target", "linux-kernel-c", "buffers.lm"]
        sp.run([luma, "check", *target], cwd=tmp, check=True, stdout=sp.DEVNULL, timeout=10)
        for flags, opt in [([], "-O0"), (["--release"], "-O2")]:
            sp.run([luma, "build", *flags, *target, "-o", "buffers.c"],
                   cwd=tmp, check=True, stdout=sp.DEVNULL, timeout=10)
            for cc in compilers:
                sp.run([*cc, opt, "-std=gnu11", "-ffreestanding", "-Wall", "-Wextra", "-Werror",
                        "buffers.c", "probe.c", "-o", "probe"], cwd=tmp, check=True, timeout=20)
                sp.run(["./probe"], cwd=tmp, check=True, timeout=5)
                # A large i64 index must be checked before any 32-bit truncation.
                for case, length in [("r", 3), ("w", 3), ("R", 5), ("W", 4)]:
                    for index in [-1, length, 1 << 32]:
                        rc = sp.run(["./probe", case, str(index)], cwd=tmp, timeout=5).returncode
                        assert rc in {-signal.SIGILL, -signal.SIGTRAP}, (cc, flags, case, index, rc)


if __name__ == "__main__":
    main()
