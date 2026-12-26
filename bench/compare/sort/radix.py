"""Run both algorithms with the original input generator and verification."""
import argparse
import os
from pathlib import Path
import random
import statistics
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SUFFIX = ".exe" if os.name == "nt" else ""
EXPECTED = b"edge_cases_ok: true\nall_sorted_ok: true\nchecksum: 89674\n"
# Add scratch storage once, outside the measured program's 40-round loop.
EDITS = {
    "lm": ("let arr = [0; 10000];", "let scratch = [0; 10000];",
           "quickSort(arr, 0, arr.len() - 1);", "if (!radixSortI64(arr, scratch)) { return; }"),
    "c": ("int64_t arr[10000];", "int64_t scratch[10000];",
          "quick_sort(arr, 0, 9999);", "radix_sort(arr, scratch, 10000);"),
    "rs": ("let mut arr = [0i64; 10_000];", "let mut scratch = [0i64; 10_000];",
           "quick_sort(&mut arr, 0, 9999);", "radix_sort(&mut arr, &mut scratch);"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-n", type=int, default=40)
    parser.add_argument("--luma", type=Path, default=ROOT / "build" / ("luma" + SUFFIX))
    args = parser.parse_args()
    if args.n < 1:
        parser.error("use at least one round")
    compilers = {
        "lm": [str(args.luma), "build", "--release", "--single-core"],
        "c": [os.environ.get("CC", "gcc"), "-O3"],
        "rs": ["rustc", "-O"],
    }
    with tempfile.TemporaryDirectory() as tmp:
        results = {}
        for ext, cmd in compilers.items():
            original = HERE / f"sort.{ext}"
            source = original.read_text(encoding="utf8")
            decl, scratch, call, replacement = EDITS[ext]
            if source.count(decl) != 1 or source.count(call) != 1:
                raise RuntimeError(f"Update the radix harness for {original}")
            impl = ROOT / "std/core/sort.lm" if ext == "lm" else HERE / f"radix.{ext}"
            variant = Path(tmp) / f"variant.{ext}"
            variant.write_text(impl.read_text(encoding="utf8") + "\n" +
                               source.replace(decl, decl + "\n    " + scratch)
                               .replace(call, replacement), encoding="utf8")
            cases = [("quick", original, [])]
            if ext == "lm":
                cases.append(("adaptive", variant, []))
            else:
                wide = ["-DDIGIT_BITS=11"] if ext == "c" else ["--cfg", "wide"]
                cases.extend([("radix8", variant, []), ("radix11", variant, wide)])
            for name, src, flags in cases:
                exe = Path(tmp) / f"{name}_{ext}{SUFFIX}"
                subprocess.run([*cmd, *flags, str(src), "-o", str(exe)], check=True,
                               stdout=subprocess.DEVNULL)
                results[exe] = []
        order = list(results)
        rng = random.Random(72)
        for r in range(args.n + 1):
            rng.shuffle(order)
            for exe in order:
                start = time.perf_counter_ns()
                out = subprocess.check_output([exe], timeout=30)
                elapsed = (time.perf_counter_ns() - start) / 1e6
                if out.replace(b"\r\n", b"\n") != EXPECTED:
                    raise RuntimeError(f"{exe.name} produced {out!r}")
                if r:
                    results[exe].append(elapsed)
        for exe, times in results.items():
            print(f"{exe.stem:12} median {statistics.median(times):7.3f} ms  "
                  f"min {min(times):7.3f} ms  {exe.stat().st_size:8} B")


if __name__ == "__main__":
    main()
