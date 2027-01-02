#!/usr/bin/env python3
"""
22-Language Memory & Compiler Footprint Benchmark Suite on macOS Apple Silicon.
Measures peak physical memory footprint (`peak memory footprint`) and `maximum resident set size`
via `/usr/bin/time -l`, plus wall time, across ALL languages installed on this machine.
Compiler memory reports `maximum resident set size` (which covers waited-for child processes,
showing the largest single process rather than the sum of concurrent workers).
"""

import argparse
from datetime import datetime, timezone
import json
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
import bench_tools

LUMA = str(ROOT / "build/luma")
SELFHOST = str(ROOT / "build/dist/luma-macos-arm64")
BLOOD = bench_tools.tool_name("blood")

N_CHURN = 200_000
# Expected total for i in 0..199999: len("item_" + str(i) + "_payload_0123456789abcdef")
# prefix(5) + suffix(25) = 30 + digits(i)
EXPECTED_CHURN_TOTAL = sum(30 + len(str(i)) for i in range(N_CHURN))
EXPECTED_CHURN_LAST = f"item_{N_CHURN - 1}_payload_0123456789abcdef"


def parse_time_memory(stderr):
    """Parse maximum resident set size and peak memory footprint from `/usr/bin/time -l` stderr."""
    m_rss = re.search(r"(\d+)\s+maximum resident set size", stderr)
    if not m_rss:
        raise RuntimeError("missing 'maximum resident set size' line in /usr/bin/time -l output")
    m_fp = re.search(r"(\d+)\s+peak memory footprint", stderr)
    if not m_fp:
        raise RuntimeError("missing 'peak memory footprint' line in /usr/bin/time -l output")
    return int(m_rss.group(1)), int(m_fp.group(1))


def measure_cmd(cmd, cwd=None, runs=3, warmup=True, timeout=60):
    """Run command under /usr/bin/time -l and return median (ms, rss_bytes, footprint_bytes, stdout)."""
    if warmup:
        r0 = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        if r0.returncode != 0:
            raise RuntimeError(f"cmd failed ({r0.returncode}): {cmd}\n{r0.stderr}\n{r0.stdout}")
    times, rsses, fps = [], [], []
    last_out = ""
    for _ in range(runs):
        t0 = time.perf_counter()
        r = subprocess.run(["/usr/bin/time", "-l", *cmd], cwd=cwd, capture_output=True, text=True, timeout=timeout)
        dt = (time.perf_counter() - t0) * 1000.0
        if r.returncode != 0:
            raise RuntimeError(f"cmd failed ({r.returncode}): {cmd}\n{r.stderr}\n{r.stdout}")
        last_out = r.stdout.strip()
        rss, fp = parse_time_memory(r.stderr)
        times.append(dt)
        rsses.append(rss)
        fps.append(fp)
    return (
        round(statistics.median(times), 2),
        int(statistics.median(rsses)),
        int(statistics.median(fps)),
        last_out,
    )


def build_and_measure_compiler(cmd, cwd=None, runs=3):
    """Measure compiler peak RSS, peak footprint, and build time (no warmup skipped for accurate cold/warm median)."""
    ms, rss, fp, _ = measure_cmd(cmd, cwd=cwd, runs=runs, warmup=False, timeout=120)
    return ms, rss, fp


# ---------------------------------------------------------------------------
# Workload 1: Minimal runtime ("hello_42")
# Workload 2: String allocation churn (200K iters, outer last + length sum)
# ---------------------------------------------------------------------------

SOURCES = {
    "Luma": {
        "compiled": True,
        "min_file": "min.lm",
        "min_src": 'function main() { println("hello_42"); }\n',
        "churn_file": "churn.lm",
        "churn_src": f"""function main() {{
    let total: i64 = 0;
    let last = "";
    for (let i: i64 = 0; i < {N_CHURN}; i = i + 1) {{
        let s = "item_" + i.toString() + "_payload_0123456789abcdef";
        last = s;
        total = total + (s.len() as i64);
    }}
    println(total);
    println(last);
}}
""",
        "build": lambda src, out, cwd: [LUMA, "build", "--release", src, "-o", out],
    },
    "Luma-Selfhost": {
        "compiled": True,
        "min_file": "min_sh.lm",
        "min_src": 'function main() { println("hello_42"); }\n',
        "churn_file": "churn_sh.lm",
        "churn_src": f"""function appendInt(sb: u8[], start: i64, v: i64): i64 {{
    let pos = start;
    if (v == 0) {{ sb[pos] = 48; return pos + 1; }}
    let tmp: u8[24] = [0; 24];
    let n: i64 = 0;
    let x = v;
    while (x > 0) {{
        tmp[n] = (48 + (x % 10)) as u8;
        x = x / 10;
        n = n + 1;
    }}
    for (let k: i64 = n - 1; k >= 0; k = k - 1) {{
        sb[pos] = tmp[k];
        pos = pos + 1;
    }}
    return pos;
}}
function main() {{
    let total: i64 = 0;
    let lastBuf: u8[64] = [0; 64];
    let lastLen: i64 = 0;
    for (let i: i64 = 0; i < {N_CHURN}; i = i + 1) {{
        let sb = StringBuilder.new();
        let p: str = "item_";
        for (let a: i64 = 0; a < 5; a = a + 1) {{ sb.appendByte(p[a]); }}
        let d: u8[24] = [0; 24];
        let dn = appendInt(d, 0, i);
        for (let b: i64 = 0; b < dn; b = b + 1) {{ sb.appendByte(d[b]); }}
        let q: str = "_payload_0123456789abcdef";
        for (let c: i64 = 0; c < 25; c = c + 1) {{ sb.appendByte(q[c]); }}
        let s = sb.toString();
        let sl = s.len() as i64;
        total = total + sl;
        if (i == {N_CHURN - 1}) {{
            lastLen = sl;
            for (let k: i64 = 0; k < sl; k = k + 1) {{ lastBuf[k] = s[k]; }}
        }}
    }}
    println(total);
    let outSb = StringBuilder.new();
    for (let k: i64 = 0; k < lastLen; k = k + 1) {{ outSb.appendByte(lastBuf[k]); }}
    println(outSb.toString());
}}
""",
        "build": lambda src, out, cwd: [SELFHOST, "build", "--release", src, "-o", out],
    },
    "C": {
        "compiled": True,
        "min_file": "min.c",
        "min_src": '#include <stdio.h>\nint main(void){ puts("hello_42"); return 0; }\n',
        "churn_file": "churn.c",
        "churn_src": f"""#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) {{
    long long total = 0;
    char *last = NULL;
    for (int i = 0; i < {N_CHURN}; i++) {{
        char *s = (char*)malloc(64);
        int n = snprintf(s, 64, "item_%d_payload_0123456789abcdef", i);
        free(last);
        last = s;
        total += n;
    }}
    printf("%lld\\n%s\\n", total, last);
    free(last);
    return 0;
}}
""",
        "build": lambda src, out, cwd: ["clang", "-O3", "-flto", "-mcpu=native", src, "-o", out],
    },
    "C++": {
        "compiled": True,
        "min_file": "min.cpp",
        "min_src": '#include <cstdio>\nint main(){ std::puts("hello_42"); return 0; }\n',
        "churn_file": "churn.cpp",
        "churn_src": f"""#include <cstdio>
#include <string>
int main() {{
    long long total = 0;
    std::string last;
    for (int i = 0; i < {N_CHURN}; i++) {{
        std::string s = "item_" + std::to_string(i) + "_payload_0123456789abcdef";
        total += (long long)s.size();
        last = std::move(s);
    }}
    std::printf("%lld\\n%s\\n", total, last.c_str());
    return 0;
}}
""",
        "build": lambda src, out, cwd: ["clang++", "-O3", "-flto", "-mcpu=native", "-std=c++20", src, "-o", out],
    },
    "Rust": {
        "compiled": True,
        "min_file": "min.rs",
        "min_src": 'fn main() { println!("hello_42"); }\n',
        "churn_file": "churn.rs",
        "churn_src": f"""fn main() {{
    let mut total: i64 = 0;
    let mut last = String::new();
    for i in 0..{N_CHURN}i64 {{
        let s = format!("item_{{}}_payload_0123456789abcdef", i);
        total += s.len() as i64;
        last = s;
    }}
    println!("{{}}\\n{{}}", total, last);
}}
""",
        "build": lambda src, out, cwd: ["rustc", "-C", "opt-level=3", "-C", "lto=fat", "-C", "target-cpu=native", src, "-o", out],
    },
    "Zig": {
        "compiled": True,
        "min_file": "min.zig",
        "min_src": 'extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;\npub fn main() void { _ = printf("hello_42\\n"); }\n',
        "churn_file": "churn.zig",
        "churn_src": f"""extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn snprintf(buf: [*]u8, n: usize, fmt: [*:0]const u8, ...) c_int;
extern "c" fn malloc(n: usize) ?[*]u8;
extern "c" fn free(p: ?[*]u8) void;
pub fn main() void {{
    var total: i64 = 0;
    var last: ?[*]u8 = null;
    var i: c_int = 0;
    while (i < {N_CHURN}) : (i += 1) {{
        const s = malloc(64) orelse unreachable;
        const n = snprintf(s, 64, "item_%d_payload_0123456789abcdef", i);
        if (last) |p| free(p);
        last = s;
        total += @as(i64, n);
    }}
    _ = printf("%lld\\n%s\\n", @as(c_longlong, total), @as([*:0]const u8, @ptrCast(last.?)));
    if (last) |p| free(p);
}}
""",
        "build": lambda src, out, cwd: ["zig", "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", src, f"-femit-bin={out}"],
    },
    "Go": {
        "compiled": True,
        "min_file": "min.go",
        "min_src": 'package main\nimport "fmt"\nfunc main() { fmt.Println("hello_42") }\n',
        "churn_file": "churn.go",
        "churn_src": f"""package main
import (
    "fmt"
    "strconv"
)
func main() {{
    var total int64
    last := ""
    for i := 0; i < {N_CHURN}; i++ {{
        s := "item_" + strconv.Itoa(i) + "_payload_0123456789abcdef"
        total += int64(len(s))
        last = s
    }}
    fmt.Printf("%d\\n%s\\n", total, last)
}}
""",
        "build": lambda src, out, cwd: ["go", "build", "-ldflags=-s -w", "-o", out, src],
    },
    "Swift": {
        "compiled": True,
        "min_file": "min.swift",
        "min_src": 'print("hello_42")\n',
        "churn_file": "churn.swift",
        "churn_src": f"""var total: Int64 = 0
var last = ""
for i in 0..<{N_CHURN} {{
    let s = "item_\\(i)_payload_0123456789abcdef"
    total += Int64(s.utf8.count)
    last = s
}}
print(total)
print(last)
""",
        "build": lambda src, out, cwd: ["swiftc", "-Ounchecked", src, "-o", out],
    },
    "Nim": {
        "compiled": True,
        "min_file": "min.nim",
        "min_src": 'echo "hello_42"\n',
        "churn_file": "churn.nim",
        "churn_src": f"""var total: int64 = 0
var last = ""
for i in 0 ..< {N_CHURN}:
  let s = "item_" & $i & "_payload_0123456789abcdef"
  total += s.len.int64
  last = s
echo total
echo last
""",
        "build": lambda src, out, cwd: [
            "nim", "c", "-d:danger", "--opt:speed", "--hints:off", "--warnings:off",
            "--passC:-O3", "--passC:-flto", "--passL:-flto", f"-o:{out}", src
        ],
    },
    "OCaml": {
        "compiled": True,
        "min_file": "min.ml",
        "min_src": 'print_endline "hello_42"\n',
        "churn_file": "churn.ml",
        "churn_src": f"""let () =
  let total = ref 0 in
  let last = ref "" in
  for i = 0 to {N_CHURN - 1} do
    let s = "item_" ^ string_of_int i ^ "_payload_0123456789abcdef" in
    total := !total + String.length s;
    last := s
  done;
  Printf.printf "%d\\n%s\\n" !total !last
""",
        "build": lambda src, out, cwd: ["ocamlopt", "-O3", src, "-o", out],
    },
    "Blood": {
        "compiled": True,
        "blood": True,
        "min_file": "main.blood",
        "min_src": 'namespace minapp\npub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {\n    std.sys.Stdio.write_out(b"hello_42\\n")?\n}\n',
        "churn_file": "main.blood",
        "churn_src": f"""namespace churnapp

priv fn push_i64(mut buf: Vec<u8>, v: i64) {{
    if v == 0 {{ buf.push(48u8); return }}
    let digits: Vec<u8> = Vec.new()
    let x: i64 = v
    while x > 0 {{
        digits.push((48 + (x % 10)).to_u8())
        x = x / 10
    }}
    let k: i64 = digits.len().to_i64() - 1
    while k >= 0 {{
        buf.push(digits[k.to_u64()])
        k = k - 1
    }}
}}

pub fn main() needs {{ std.sys.Stdio }} fails {{ std.sys.IoError }} {{
    let total: i64 = 0
    let last: Vec<u8> = Vec.new()
    let i: i64 = 0
    while i < {N_CHURN} {{
        let s: Vec<u8> = Vec.new()
        let p = b"item_"
        let a: u64 = 0u64
        while a < p.len() {{ s.push(p[a]); a = a + 1u64 }}
        push_i64(mut s, i)
        let q = b"_payload_0123456789abcdef"
        let b: u64 = 0u64
        while b < q.len() {{ s.push(q[b]); b = b + 1u64 }}
        total = total + s.len().to_i64()
        last = s
        i = i + 1
    }}
    let out: Vec<u8> = Vec.new()
    push_i64(mut out, total)
    out.push(10u8)
    let k: u64 = 0u64
    while k < last.len() {{ out.push(last[k]); k = k + 1u64 }}
    out.push(10u8)
    std.sys.Stdio.write_out(out.view_of())?
}}
""",
        "build": lambda src, out, cwd: [BLOOD, "build", "--release", "--opt", "3", "--lto", "full", "-o", out],
    },
    "Java": {
        "compiled": True,
        "java": True,
        "min_file": "MinApp.java",
        "min_src": 'public class MinApp { public static void main(String[] a) { System.out.println("hello_42"); } }\n',
        "churn_file": "ChurnApp.java",
        "churn_src": f"""public class ChurnApp {{
    public static void main(String[] a) {{
        long total = 0;
        String last = "";
        for (int i = 0; i < {N_CHURN}; i++) {{
            String s = "item_" + i + "_payload_0123456789abcdef";
            total += s.length();
            last = s;
        }}
        System.out.println(total);
        System.out.println(last);
    }}
}}
""",
        "build": lambda src, out, cwd: ["javac", src],
    },
    "LuaJIT": {
        "compiled": False,
        "min_file": "min.lua",
        "min_src": 'print("hello_42")\n',
        "churn_file": "churn.lua",
        "churn_src": f"""local total = 0
local last = ""
for i = 0, {N_CHURN - 1} do
    local s = "item_" .. i .. "_payload_0123456789abcdef"
    total = total + #s
    last = s
end
print(string.format("%.0f", total))
print(last)
""",
        "run": lambda src: ["luajit", src],
    },
    "Lua": {
        "compiled": False,
        "min_file": "min54.lua",
        "min_src": 'print("hello_42")\n',
        "churn_file": "churn54.lua",
        "churn_src": f"""local total = 0
local last = ""
for i = 0, {N_CHURN - 1} do
    local s = "item_" .. i .. "_payload_0123456789abcdef"
    total = total + #s
    last = s
end
print(total)
print(last)
""",
        "run": lambda src: ["lua", src],
    },
    "Perl": {
        "compiled": False,
        "min_file": "min.pl",
        "min_src": 'print "hello_42\\n";\n',
        "churn_file": "churn.pl",
        "churn_src": f"""use strict;
my $total = 0;
my $last = "";
for (my $i = 0; $i < {N_CHURN}; $i++) {{
    my $s = "item_${{i}}_payload_0123456789abcdef";
    $total += length($s);
    $last = $s;
}}
print "$total\\n$last\\n";
""",
        "run": lambda src: ["perl", src],
    },
    "Tcl": {
        "compiled": False,
        "min_file": "min.tcl",
        "min_src": 'puts "hello_42"\n',
        "churn_file": "churn.tcl",
        "churn_src": f"""set total 0
set last ""
for {{set i 0}} {{$i < {N_CHURN}}} {{incr i}} {{
    set s "item_${{i}}_payload_0123456789abcdef"
    incr total [string length $s]
    set last $s
}}
puts $total
puts $last
""",
        "run": lambda src: ["tclsh", src],
    },
    "Python": {
        "compiled": False,
        "min_file": "min.py",
        "min_src": 'print("hello_42")\n',
        "churn_file": "churn.py",
        "churn_src": f"""total = 0
last = ""
for i in range({N_CHURN}):
    s = f"item_{{i}}_payload_0123456789abcdef"
    total += len(s)
    last = s
print(total)
print(last)
""",
        "run": lambda src: ["python3", src],
    },
    "Ruby": {
        "compiled": False,
        "min_file": "min.rb",
        "min_src": 'puts "hello_42"\n',
        "churn_file": "churn.rb",
        "churn_src": f"""total = 0
last = ""
{N_CHURN}.times do |i|
  s = "item_#{{i}}_payload_0123456789abcdef"
  total += s.bytesize
  last = s
end
puts total
puts last
""",
        "run": lambda src: ["ruby", "--yjit", src],
    },
    "PHP": {
        "compiled": False,
        "min_file": "min.php",
        "min_src": '<?php echo "hello_42\\n";\n',
        "churn_file": "churn.php",
        "churn_src": f"""<?php
$total = 0;
$last = "";
for ($i = 0; $i < {N_CHURN}; $i++) {{
    $s = "item_" . $i . "_payload_0123456789abcdef";
    $total += strlen($s);
    $last = $s;
}}
echo "$total\\n$last\\n";
""",
        "run": lambda src: ["php", "-d", "opcache.enable_cli=1", "-d", "opcache.jit=1255", "-d", "opcache.jit_buffer_size=64M", src],
    },
    "Bun": {
        "compiled": False,
        "min_file": "min.js",
        "min_src": 'console.log("hello_42");\n',
        "churn_file": "churn.js",
        "churn_src": f"""let total = 0;
let last = "";
for (let i = 0; i < {N_CHURN}; i++) {{
    const s = `item_${{i}}_payload_0123456789abcdef`;
    total += s.length;
    last = s;
}}
console.log(total);
console.log(last);
""",
        "run": lambda src: ["bun", src],
    },
    "Node.js": {
        "compiled": False,
        "min_file": "min_node.js",
        "min_src": 'console.log("hello_42");\n',
        "churn_file": "churn_node.js",
        "churn_src": f"""let total = 0;
let last = "";
for (let i = 0; i < {N_CHURN}; i++) {{
    const s = `item_${{i}}_payload_0123456789abcdef`;
    total += s.length;
    last = s;
}}
console.log(total);
console.log(last);
""",
        "run": lambda src: ["node", src],
    },
    "Deno": {
        "compiled": False,
        "min_file": "min_deno.js",
        "min_src": 'console.log("hello_42");\n',
        "churn_file": "churn_deno.js",
        "churn_src": f"""let total = 0;
let last = "";
for (let i = 0; i < {N_CHURN}; i++) {{
    const s = `item_${{i}}_payload_0123456789abcdef`;
    total += s.length;
    last = s;
}}
console.log(total);
console.log(last);
""",
        "run": lambda src: ["deno", "run", src],
    },
}


def _git_revision():
    if (ROOT / ".git").exists() and shutil.which("git"):
        r = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout.strip()
    return "unknown"


def main(argv=None):
    valid_langs = list(SOURCES)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", help="comma-separated language names to benchmark")
    parser.add_argument("--output", type=Path, required=True, help="new JSON output file")
    args = parser.parse_args(argv)

    out_path = args.output.resolve()
    if out_path.exists():
        parser.error(f"output file already exists: {out_path}")

    if args.only is not None:
        selected = [s.strip() for s in args.only.split(",")]
        unknown = [n for n in selected if n not in SOURCES]
        if unknown or not selected:
            parser.error(
                f"unknown language(s): {', '.join(unknown)}; valid: {', '.join(valid_langs)}"
            )
        if len(set(selected)) != len(selected):
            parser.error("duplicate language in --only")
        selected_set = set(selected)
    else:
        selected_set = set(valid_langs)

    results = {}
    failed = False
    with tempfile.TemporaryDirectory(prefix="luma_mem22_") as td:
        tdp = Path(td)
        for name, spec in SOURCES.items():
            if name not in selected_set:
                continue
            print(f"[{name:13s}] benchmarking...", flush=True)
            ldir = tdp / name.replace("+", "p").replace(".", "_").replace("-", "_")
            ldir.mkdir(parents=True, exist_ok=True)
            if spec.get("blood"):
                min_dir = ldir / "min_pkg"
                churn_dir = ldir / "churn_pkg"
                min_dir.mkdir(exist_ok=True)
                churn_dir.mkdir(exist_ok=True)
                (min_dir / "package.blood").write_text('Package {\n    name: "minapp"\n    version: "0.1.0"\n    entry: "minapp.main"\n}\n')
                (churn_dir / "package.blood").write_text('Package {\n    name: "churnapp"\n    version: "0.1.0"\n    entry: "churnapp.main"\n}\n')
                min_src = min_dir / "main.blood"
                churn_src = churn_dir / "main.blood"
                min_cwd, churn_cwd = str(min_dir), str(churn_dir)
            else:
                min_src = ldir / spec["min_file"]
                churn_src = ldir / spec["churn_file"]
                min_cwd, churn_cwd = str(ldir), str(ldir)
            min_src.write_text(spec["min_src"])
            churn_src.write_text(spec["churn_src"])

            entry = {"name": name, "compiled": spec["compiled"]}
            # Check primary executable availability before running
            first_cmd = (
                spec["build"](str(min_src), str(ldir / "min_bin"), min_cwd)
                if spec["compiled"]
                else spec["run"](str(min_src))
            )
            if not bench_tools.tool_available(first_cmd[0]):
                print(f"  -> SKIPPED (missing {first_cmd[0]})", flush=True)
                entry["ok"] = False
                entry["skipped"] = f"missing {first_cmd[0]}"
                results[name] = entry
                failed = True
                continue
            try:
                if spec["compiled"]:
                    min_bin = str(ldir / "min_bin")
                    churn_bin = str(ldir / "churn_bin")
                    # Build minimal
                    subprocess.run(spec["build"](str(min_src), min_bin, min_cwd),
                                   cwd=min_cwd, check=True, capture_output=True, timeout=120)
                    # Build churn & measure compiler memory!
                    b_ms, b_rss, b_fp = build_and_measure_compiler(
                        spec["build"](str(churn_src), churn_bin, churn_cwd),
                        cwd=churn_cwd, runs=3 if name not in ("Zig", "Rust", "Blood") else 1
                    )
                    entry["build_ms"] = b_ms
                    entry["build_rss_kb"] = round(b_rss / 1024, 1)
                    entry["build_fp_kb"] = round(b_fp / 1024, 1)

                    if spec.get("java"):
                        min_cmd = ["java", "-cp", str(ldir), "MinApp"]
                        churn_cmd = ["java", "-cp", str(ldir), "ChurnApp"]
                        entry["bin_bytes"] = (ldir / "ChurnApp.class").stat().st_size
                    else:
                        min_cmd = [min_bin]
                        churn_cmd = [churn_bin]
                        entry["bin_bytes"] = Path(churn_bin).stat().st_size
                else:
                    min_cmd = spec["run"](str(min_src))
                    churn_cmd = spec["run"](str(churn_src))

                m_ms, m_rss, m_fp, m_out = measure_cmd(min_cmd, cwd=str(ldir), runs=3)
                assert m_out == "hello_42", f"{name} min mismatch: {m_out!r}"
                entry["min_ms"] = m_ms
                entry["min_rss_kb"] = round(m_rss / 1024, 1)
                entry["min_fp_kb"] = round(m_fp / 1024, 1)

                c_ms, c_rss, c_fp, c_out = measure_cmd(churn_cmd, cwd=str(ldir), runs=3)
                lines = c_out.splitlines()
                assert len(lines) >= 2 and lines[0] == str(EXPECTED_CHURN_TOTAL) and lines[1] == EXPECTED_CHURN_LAST, \
                    f"{name} churn mismatch: {lines!r}"
                entry["churn_ms"] = c_ms
                entry["churn_rss_kb"] = round(c_rss / 1024, 1)
                entry["churn_fp_kb"] = round(c_fp / 1024, 1)
                entry["ok"] = True
                bstr = f"build_rss={entry['build_rss_kb']:.0f}KB build_fp={entry['build_fp_kb']:.0f}KB ({entry['build_ms']:.1f}ms)" if spec["compiled"] else "interpreted/JIT"
                print(f"  -> min_fp={entry['min_fp_kb']:7.1f}KB  churn_fp={entry['churn_fp_kb']:7.1f}KB ({entry['churn_ms']:6.2f}ms)  {bstr}", flush=True)
            except Exception as e:
                print(f"  -> ERROR: {e}", flush=True)
                entry["ok"] = False
                entry["error"] = str(e)
                failed = True
            results[name] = entry

    out_path.parent.mkdir(parents=True, exist_ok=True)
    report = {
        "revision": _git_revision(),
        "platform": platform.platform(),
        "date": datetime.now(timezone.utc).isoformat(),
        "results": results,
    }
    out_path.write_text(json.dumps(report, indent=2) + "\n")
    print(f"\nSaved -> {out_path}")

    # Print ranked tables (Compiler RSS covers waited-for child processes; largest single process)
    ok_list = [v for v in results.values() if v.get("ok")]
    ok_list.sort(key=lambda x: (x["churn_fp_kb"], x["min_fp_kb"], x["churn_ms"]))
    print("\n=== RANKING BY RUNTIME PEAK MEMORY FOOTPRINT (String Churn 200K + Min Runtime) ===")
    print(f"{'Rank':>4} {'Language':<14} {'Churn FP':>10} {'Churn RSS':>10} {'Min FP':>10} {'Churn Time':>11} {'Compiler RSS':>12}")
    for idx, v in enumerate(ok_list, 1):
        crss = f"{v['build_rss_kb']/1024:.2f} MB" if v.get("compiled") else "—"
        print(f"{idx:>4} {v['name']:<14} {v['churn_fp_kb']:>8.1f}KB {v['churn_rss_kb']:>8.1f}KB {v['min_fp_kb']:>8.1f}KB {v['churn_ms']:>9.2f}ms {crss:>12}")

    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
