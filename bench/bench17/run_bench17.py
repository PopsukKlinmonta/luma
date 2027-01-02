#!/usr/bin/env python3
"""
Shared benchmark sources and timing helpers for Apple Silicon (macOS ARM64).
Measures:
  1. Runtime execution speed across all 11 race kernels (verified identical checksums;
     5 warmup seeds dropped out of 14 for compiled/JIT languages, 1 warmup seed dropped
     out of 4 for interpreted languages)
  2. Repeated code checking (2 warmups dropped out of 9 runs, or 1 out of 4 for slow
     checkers) and bug-fix iteration loop speed (1 warmup cycle dropped + 8 or 3 timed
     cycles, plus persistent Luma LSP with 2 warmup cycles dropped + 10 timed cycles)
  3. Release build speed (1 warmup dropped out of 5 runs, or 0 dropped out of 2 for slow
     compilers), executable size, and process startup latency (print 42; 2 warmups
     dropped out of 9 runs)
"""

import argparse
import json
import os
import platform
import select
import signal
import statistics
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
sys.path.insert(0, str(ROOT / "bench/race"))
import bench_tools
import build as rb
import kernels

LUMA = str(ROOT / "build/luma")
RUSTC = bench_tools.tool_name("rustc")
ZIG = bench_tools.tool_name("zig")
GO = bench_tools.tool_name("go")
BUN = bench_tools.tool_name("bun")
NODE = bench_tools.tool_name("node")
DENO = bench_tools.tool_name("deno")
PHP = bench_tools.tool_name("php")
RUBY = bench_tools.tool_name("ruby")
PYTHON = bench_tools.tool_name("python3")
LUA = bench_tools.tool_name("lua")
LUAC = bench_tools.tool_name("luac")
PERL = bench_tools.tool_name("perl")
TCL = bench_tools.tool_name("tclsh")

KERNEL_NAMES = [fn.__name__ for fn in kernels.TESTS]

# ---------------------------------------------------------------------------
# Idiomatic sources for languages beyond bench/race/build.py
# ---------------------------------------------------------------------------

CPP_SRC = r"""#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

static std::vector<uint8_t> load(const char* name) {
    FILE* f = std::fopen(name, "rb");
    if (!f) std::abort();
    std::fseek(f, 0, SEEK_END);
    long n = std::ftell(f);
    std::rewind(f);
    std::vector<uint8_t> buf(static_cast<size_t>(n));
    if (std::fread(buf.data(), 1, static_cast<size_t>(n), f) != static_cast<size_t>(n)) std::abort();
    std::fclose(f);
    return buf;
}

static int64_t fib(int64_t n) {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}

static void partition(int64_t* a, int64_t left, int64_t right) {
    if (left < right) {
        int64_t pivot = a[right];
        int64_t p = left;
        for (int64_t i = left; i < right; ++i) {
            if (a[i] < pivot) {
                int64_t tmp = a[i];
                a[i] = a[p];
                a[p] = tmp;
                ++p;
            }
        }
        int64_t last = a[p];
        a[p] = pivot;
        a[right] = last;
        partition(a, left, p - 1);
        partition(a, p + 1, right);
    }
}

static int64_t nest(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 1024; ++i)
        for (int64_t j = 0; j < 1024; ++j)
            s = (s * 33 + (i ^ j)) & 16777215;
    return s;
}

static int64_t recursion(int64_t seed) {
    return fib(29 + (seed & 1));
}

static int64_t primes(int64_t seed) {
    int64_t s = 0;
    for (int64_t x = 2; x < 60000 + seed; ++x) {
        int64_t d = 2;
        while (d * d <= x) {
            if (x % d == 0) break;
            ++d;
        }
        if (d * d > x) s += x;
    }
    return s;
}

static int64_t arithmetic(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 650000; ++i) {
        s = (s * 197 + i) % 1000003;
        s = s ^ (s >> 6);
    }
    return s;
}

static int64_t matrix(int64_t seed) {
    double a[9216], b[9216];
    for (int64_t t = 0; t < 9216; ++t) {
        a[t] = static_cast<double>((t * 3 + seed) % 41);
        b[t] = static_cast<double>((t * 7 + seed) % 53);
    }
    double total = 0.0;
    for (int64_t i = 0; i < 96; ++i) {
        for (int64_t j = 0; j < 96; ++j) {
            double dot = 0.0;
            for (int64_t k = 0; k < 96; ++k)
                dot += a[i * 96 + k] * b[k * 96 + j];
            total += dot;
        }
    }
    return static_cast<int64_t>(total);
}

static int64_t quick(int64_t seed) {
    int64_t a[32768];
    int64_t state = seed;
    for (int64_t i = 0; i < 32768; ++i) {
        state = (state * 25173 + 13849) & 65535;
        a[i] = state;
    }
    partition(a, 0, 32767);
    int64_t checksum = 0;
    for (int64_t j = 0; j < 32768; ++j)
        checksum = (checksum * 31 + a[j]) & 16777215;
    return checksum;
}

static int64_t radix(int64_t seed) {
    int64_t a[32768], b[32768];
    int64_t state = seed;
    for (int64_t r = 0; r < 8; ++r) {
        for (int64_t i = 0; i < 32768; ++i) {
            state = (state * 25173 + 13849) & 65535;
            a[i] = state;
        }
        int64_t low[256] = {}, high[256] = {};
        for (int64_t j = 0; j < 32768; ++j) {
            int64_t item = a[j];
            low[item & 255] += 1;
            high[item >> 8] += 1;
        }
        for (int64_t k = 1; k < 256; ++k) {
            low[k] += low[k - 1];
            high[k] += high[k - 1];
        }
        for (int64_t m = 0; m < 32768; ++m) {
            int64_t x = a[32767 - m];
            int64_t u = x & 255;
            low[u] -= 1;
            b[low[u]] = x;
        }
        for (int64_t n = 0; n < 32768; ++n) {
            int64_t y = b[32767 - n];
            int64_t v = y >> 8;
            high[v] -= 1;
            a[high[v]] = y;
        }
        for (int64_t z = 0; z < 32768; ++z)
            state = (state * 31 + a[z]) & 65535;
    }
    return state;
}

static int64_t strings(int64_t seed) {
    auto text = load("text.dat");
    int64_t s = seed;
    for (int64_t r = 0; r < 16; ++r) {
        for (int64_t i = 0; i < 49152; ++i) {
            int64_t c = text[i];
            if (c >= 65 && c <= 90) c += 32;
            s = (s * 31 + c) & 16777215;
        }
    }
    return s;
}

static int64_t numbers(int64_t seed) {
    auto text = load("numbers.json");
    int64_t s = seed;
    int64_t value = 0;
    for (int64_t r = 0; r < 16; ++r) {
        for (int64_t i = 1; i < 48001; ++i) {
            int64_t c = text[i];
            if (c == 44 || c == 93) {
                s = (s * 31 + value) & 16777215;
                value = 0;
            } else {
                value = value * 10 + c - 48;
            }
        }
    }
    return s;
}

static int64_t growing(int64_t seed) {
    std::vector<int64_t> data;
    for (int64_t i = 0; i < 262144; ++i)
        data.push_back((i + seed) & 65535);
    int64_t s = seed;
    for (int64_t j = 0; j < 262144; ++j)
        s = (s * 31 + data[j]) & 16777215;
    return s;
}

static int64_t files(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 64; ++i) {
        auto text = load("block.dat");
        s += text[(i * 1009 + seed) & 32767];
    }
    return s;
}

int main(int argc, char** argv) {
    (void)argv;
    std::printf("0\n"); std::fflush(stdout);
    int64_t (*fns[])(int64_t) = {nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files};
    for (auto fn : fns) {
        for (int64_t s = 1; s <= 14; ++s) {
            std::printf("%lld\n", (long long)fn(s + argc - 1));
            std::fflush(stdout);
        }
    }
    return 0;
}
"""

ZIG_SRC = r"""const std = @import("std");
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fseek(stream: *anyopaque, offset: c_long, whence: c_int) c_int;
extern "c" fn ftell(stream: *anyopaque) c_long;
extern "c" fn rewind(stream: *anyopaque) void;
extern "c" fn fread(ptr: *anyopaque, size: usize, nmemb: usize, stream: *anyopaque) usize;
extern "c" fn fclose(stream: *anyopaque) c_int;
extern "c" fn malloc(size: usize) ?*anyopaque;
extern "c" fn free(ptr: *anyopaque) void;
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn fflush(stream: ?*anyopaque) c_int;

fn load(name: [*:0]const u8) []u8 {
    const f = fopen(name, "rb") orelse @panic("fopen");
    _ = fseek(f, 0, 2);
    const n: usize = @intCast(ftell(f));
    rewind(f);
    const raw = malloc(n) orelse @panic("malloc");
    const ptr: [*]u8 = @ptrCast(raw);
    if (fread(raw, 1, n, f) != n) @panic("fread");
    _ = fclose(f);
    return ptr[0..n];
}

fn fib(n: i64) i64 {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}

fn partition(a: []i64, left: i64, right: i64) void {
    if (left < right) {
        const pivot = a[@intCast(right)];
        var p = left;
        var i = left;
        while (i < right) : (i += 1) {
            if (a[@intCast(i)] < pivot) {
                const tmp = a[@intCast(i)];
                a[@intCast(i)] = a[@intCast(p)];
                a[@intCast(p)] = tmp;
                p += 1;
            }
        }
        const last = a[@intCast(p)];
        a[@intCast(p)] = pivot;
        a[@intCast(right)] = last;
        partition(a, left, p - 1);
        partition(a, p + 1, right);
    }
}

fn nest(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 1024) : (i += 1) {
        var j: i64 = 0;
        while (j < 1024) : (j += 1) {
            s = (s * 33 + (i ^ j)) & 16777215;
        }
    }
    return s;
}

fn recursion(seed: i64) i64 {
    return fib(29 + (seed & 1));
}

fn primes(seed: i64) i64 {
    var s: i64 = 0;
    var x: i64 = 2;
    while (x < 60000 + seed) : (x += 1) {
        var d: i64 = 2;
        while (d * d <= x) {
            if (@rem(x, d) == 0) break;
            d += 1;
        }
        if (d * d > x) s += x;
    }
    return s;
}

fn arithmetic(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 650000) : (i += 1) {
        s = @rem(s * 197 + i, 1000003);
        s = s ^ (s >> 6);
    }
    return s;
}

fn matrix(seed: i64) i64 {
    var a: [9216]f64 = undefined;
    var b: [9216]f64 = undefined;
    var t: usize = 0;
    while (t < 9216) : (t += 1) {
        const ti: i64 = @intCast(t);
        a[t] = @floatFromInt(@rem(ti * 3 + seed, 41));
        b[t] = @floatFromInt(@rem(ti * 7 + seed, 53));
    }
    var total: f64 = 0.0;
    var i: usize = 0;
    while (i < 96) : (i += 1) {
        var j: usize = 0;
        while (j < 96) : (j += 1) {
            var dot: f64 = 0.0;
            var k: usize = 0;
            while (k < 96) : (k += 1) {
                dot += a[i * 96 + k] * b[k * 96 + j];
            }
            total += dot;
        }
    }
    return @intFromFloat(total);
}

fn quick(seed: i64) i64 {
    var a: [32768]i64 = undefined;
    var state = seed;
    var i: usize = 0;
    while (i < 32768) : (i += 1) {
        state = (state * 25173 + 13849) & 65535;
        a[i] = state;
    }
    partition(&a, 0, 32767);
    var checksum: i64 = 0;
    for (a) |v| checksum = (checksum * 31 + v) & 16777215;
    return checksum;
}

fn radix(seed: i64) i64 {
    var a: [32768]i64 = undefined;
    var b: [32768]i64 = undefined;
    var state = seed;
    var r: usize = 0;
    while (r < 8) : (r += 1) {
        var i: usize = 0;
        while (i < 32768) : (i += 1) {
            state = (state * 25173 + 13849) & 65535;
            a[i] = state;
        }
        var low: [256]i64 = @splat(0);
        var high: [256]i64 = @splat(0);
        for (a) |item| {
            low[@intCast(item & 255)] += 1;
            high[@intCast(item >> 8)] += 1;
        }
        var k: usize = 1;
        while (k < 256) : (k += 1) {
            low[k] += low[k - 1];
            high[k] += high[k - 1];
        }
        var m: usize = 0;
        while (m < 32768) : (m += 1) {
            const x = a[32767 - m];
            const u: usize = @intCast(x & 255);
            low[u] -= 1;
            b[@intCast(low[u])] = x;
        }
        var n: usize = 0;
        while (n < 32768) : (n += 1) {
            const y = b[32767 - n];
            const v: usize = @intCast(y >> 8);
            high[v] -= 1;
            a[@intCast(high[v])] = y;
        }
        for (a) |v| state = (state * 31 + v) & 65535;
    }
    return state;
}

fn strings(seed: i64) i64 {
    const text = load("text.dat");
    defer free(text.ptr);
    var s = seed;
    var r: usize = 0;
    while (r < 16) : (r += 1) {
        var i: usize = 0;
        while (i < 49152) : (i += 1) {
            var ch: i64 = text[i];
            if (ch >= 65 and ch <= 90) ch += 32;
            s = (s * 31 + ch) & 16777215;
        }
    }
    return s;
}

fn numbers(seed: i64) i64 {
    const text = load("numbers.json");
    defer free(text.ptr);
    var s = seed;
    var value: i64 = 0;
    var r: usize = 0;
    while (r < 16) : (r += 1) {
        var i: usize = 1;
        while (i < 48001) : (i += 1) {
            const ch: i64 = text[i];
            if (ch == 44 or ch == 93) {
                s = (s * 31 + value) & 16777215;
                value = 0;
            } else {
                value = value * 10 + ch - 48;
            }
        }
    }
    return s;
}

fn growing(seed: i64) i64 {
    const alloc = std.heap.c_allocator;
    var data: std.ArrayList(i64) = .empty;
    defer data.deinit(alloc);
    var i: i64 = 0;
    while (i < 262144) : (i += 1) {
        data.append(alloc, (i + seed) & 65535) catch @panic("oom");
    }
    var s = seed;
    for (data.items) |v| s = (s * 31 + v) & 16777215;
    return s;
}

fn files(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 64) : (i += 1) {
        const text = load("block.dat");
        s += text[@intCast((i * 1009 + seed) & 32767)];
        free(text.ptr);
    }
    return s;
}

pub fn main() void {
    _ = printf("0\n");
    _ = fflush(null);
    const fns = [_]*const fn (i64) i64{ nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files };
    for (fns) |fn_ptr| {
        var s: i64 = 1;
        while (s <= 14) : (s += 1) {
            _ = printf("%lld\n", @as(c_longlong, fn_ptr(s)));
            _ = fflush(null);
        }
    }
}
"""

ZIG_TINY = r"""extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
pub fn main() void {
    _ = printf("42\n");
}
"""

SWIFT_SRC = r"""import Foundation

func load(_ name: String) -> [UInt8] {
    let data = try! Data(contentsOf: URL(fileURLWithPath: name))
    return [UInt8](data)
}

func fib(_ n: Int) -> Int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}

func partition(_ a: inout ContiguousArray<Int>, _ left: Int, _ right: Int) {
    if left < right {
        let pivot = a[right]
        var p = left
        for i in left..<right {
            if a[i] < pivot {
                let tmp = a[i]
                a[i] = a[p]
                a[p] = tmp
                p += 1
            }
        }
        let last = a[p]
        a[p] = pivot
        a[right] = last
        partition(&a, left, p - 1)
        partition(&a, p + 1, right)
    }
}

func nest(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<1024 {
        for j in 0..<1024 {
            s = (s * 33 + (i ^ j)) & 16777215
        }
    }
    return s
}

func recursion(_ seed: Int) -> Int {
    return fib(29 + (seed & 1))
}

func primes(_ seed: Int) -> Int {
    var s = 0
    for x in 2..<(60000 + seed) {
        var d = 2
        while d * d <= x {
            if x % d == 0 { break }
            d += 1
        }
        if d * d > x { s += x }
    }
    return s
}

func arithmetic(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<650000 {
        s = (s * 197 + i) % 1000003
        s = s ^ (s >> 6)
    }
    return s
}

func matrix(_ seed: Int) -> Int {
    var a = ContiguousArray<Double>(repeating: 0.0, count: 9216)
    var b = ContiguousArray<Double>(repeating: 0.0, count: 9216)
    for t in 0..<9216 {
        a[t] = Double((t * 3 + seed) % 41)
        b[t] = Double((t * 7 + seed) % 53)
    }
    var total = 0.0
    for i in 0..<96 {
        for j in 0..<96 {
            var dot = 0.0
            for k in 0..<96 {
                dot += a[i * 96 + k] * b[k * 96 + j]
            }
            total += dot
        }
    }
    return Int(total)
}

func quick(_ seed: Int) -> Int {
    var a = ContiguousArray<Int>(repeating: 0, count: 32768)
    var state = seed
    for i in 0..<32768 {
        state = (state * 25173 + 13849) & 65535
        a[i] = state
    }
    partition(&a, 0, 32767)
    var checksum = 0
    for j in 0..<32768 { checksum = (checksum * 31 + a[j]) & 16777215 }
    return checksum
}

func radix(_ seed: Int) -> Int {
    var a = ContiguousArray<Int>(repeating: 0, count: 32768)
    var b = ContiguousArray<Int>(repeating: 0, count: 32768)
    var state = seed
    for _ in 0..<8 {
        for i in 0..<32768 {
            state = (state * 25173 + 13849) & 65535
            a[i] = state
        }
        var low = ContiguousArray<Int>(repeating: 0, count: 256)
        var high = ContiguousArray<Int>(repeating: 0, count: 256)
        for j in 0..<32768 {
            let item = a[j]
            low[item & 255] += 1
            high[item >> 8] += 1
        }
        for k in 1..<256 {
            low[k] += low[k - 1]
            high[k] += high[k - 1]
        }
        for m in 0..<32768 {
            let x = a[32767 - m]
            let u = x & 255
            low[u] -= 1
            b[low[u]] = x
        }
        for n in 0..<32768 {
            let y = b[32767 - n]
            let v = y >> 8
            high[v] -= 1
            a[high[v]] = y
        }
        for z in 0..<32768 { state = (state * 31 + a[z]) & 65535 }
    }
    return state
}

func strings(_ seed: Int) -> Int {
    let text = load("text.dat")
    var s = seed
    for _ in 0..<16 {
        for i in 0..<49152 {
            var c = Int(text[i])
            if c >= 65 && c <= 90 { c += 32 }
            s = (s * 31 + c) & 16777215
        }
    }
    return s
}

func numbers(_ seed: Int) -> Int {
    let text = load("numbers.json")
    var s = seed
    var value = 0
    for _ in 0..<16 {
        for i in 1..<48001 {
            let c = Int(text[i])
            if c == 44 || c == 93 {
                s = (s * 31 + value) & 16777215
                value = 0
            } else {
                value = value * 10 + c - 48
            }
        }
    }
    return s
}

func growing(_ seed: Int) -> Int {
    var data = ContiguousArray<Int>()
    for i in 0..<262144 { data.append((i + seed) & 65535) }
    var s = seed
    for j in 0..<262144 { s = (s * 31 + data[j]) & 16777215 }
    return s
}

func files(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<64 {
        let text = load("block.dat")
        s += Int(text[(i * 1009 + seed) & 32767])
    }
    return s
}

let argcOff = CommandLine.arguments.count - 1
print(0); fflush(stdout)
let fns: [(Int) -> Int] = [nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files]
for fn in fns {
    for s in 1...14 {
        print(fn(s + argcOff)); fflush(stdout)
    }
}
"""

_JS_DENO_TARGET = 'const fs = require("node:fs");'
_JS_DENO_REPLACEMENT = 'import fs from "node:fs";\nimport process from "node:process";'


def make_deno_src(js_src=None):
    src = rb.source("js") if js_src is None else js_src
    if _JS_DENO_TARGET not in src:
        raise ValueError(
            f"Expected JS header {_JS_DENO_TARGET!r} not found when generating Deno source"
        )
    return src.replace(_JS_DENO_TARGET, _JS_DENO_REPLACEMENT, 1)


DENO_JS_SRC = make_deno_src()

PHP_SRC = r"""<?php
function load_bytes($name) {
    return file_get_contents($name);
}
function fib($n) {
    if ($n < 2) return $n;
    return fib($n - 1) + fib($n - 2);
}
function partition(&$a, $left, $right) {
    if ($left < $right) {
        $pivot = $a[$right];
        $p = $left;
        for ($i = $left; $i < $right; $i++) {
            if ($a[$i] < $pivot) {
                $tmp = $a[$i]; $a[$i] = $a[$p]; $a[$p] = $tmp;
                $p++;
            }
        }
        $last = $a[$p]; $a[$p] = $pivot; $a[$right] = $last;
        partition($a, $left, $p - 1);
        partition($a, $p + 1, $right);
    }
}
function nest($seed) {
    $s = $seed;
    for ($i = 0; $i < 1024; $i++)
        for ($j = 0; $j < 1024; $j++)
            $s = ($s * 33 + ($i ^ $j)) & 16777215;
    return $s;
}
function recursion($seed) { return fib(29 + ($seed & 1)); }
function primes($seed) {
    $s = 0;
    $lim = 60000 + $seed;
    for ($x = 2; $x < $lim; $x++) {
        $d = 2;
        while ($d * $d <= $x) {
            if ($x % $d === 0) break;
            $d++;
        }
        if ($d * $d > $x) $s += $x;
    }
    return $s;
}
function arithmetic($seed) {
    $s = $seed;
    for ($i = 0; $i < 650000; $i++) {
        $s = ($s * 197 + $i) % 1000003;
        $s = $s ^ ($s >> 6);
    }
    return $s;
}
function matrix($seed) {
    $a = array_fill(0, 9216, 0.0);
    $b = array_fill(0, 9216, 0.0);
    for ($t = 0; $t < 9216; $t++) {
        $a[$t] = (float)(($t * 3 + $seed) % 41);
        $b[$t] = (float)(($t * 7 + $seed) % 53);
    }
    $total = 0.0;
    for ($i = 0; $i < 96; $i++) {
        for ($j = 0; $j < 96; $j++) {
            $dot = 0.0;
            for ($k = 0; $k < 96; $k++)
                $dot += $a[$i * 96 + $k] * $b[$k * 96 + $j];
            $total += $dot;
        }
    }
    return (int)$total;
}
function quick($seed) {
    $a = array_fill(0, 32768, 0);
    $state = $seed;
    for ($i = 0; $i < 32768; $i++) {
        $state = ($state * 25173 + 13849) & 65535;
        $a[$i] = $state;
    }
    partition($a, 0, 32767);
    $checksum = 0;
    for ($j = 0; $j < 32768; $j++) $checksum = ($checksum * 31 + $a[$j]) & 16777215;
    return $checksum;
}
function radix($seed) {
    $a = array_fill(0, 32768, 0);
    $b = array_fill(0, 32768, 0);
    $state = $seed;
    for ($r = 0; $r < 8; $r++) {
        for ($i = 0; $i < 32768; $i++) {
            $state = ($state * 25173 + 13849) & 65535;
            $a[$i] = $state;
        }
        $low = array_fill(0, 256, 0);
        $high = array_fill(0, 256, 0);
        for ($j = 0; $j < 32768; $j++) {
            $item = $a[$j];
            $low[$item & 255]++;
            $high[$item >> 8]++;
        }
        for ($k = 1; $k < 256; $k++) {
            $low[$k] += $low[$k - 1];
            $high[$k] += $high[$k - 1];
        }
        for ($m = 0; $m < 32768; $m++) {
            $x = $a[32767 - $m];
            $u = $x & 255;
            $low[$u]--;
            $b[$low[$u]] = $x;
        }
        for ($n = 0; $n < 32768; $n++) {
            $y = $b[32767 - $n];
            $v = $y >> 8;
            $high[$v]--;
            $a[$high[$v]] = $y;
        }
        for ($z = 0; $z < 32768; $z++) $state = ($state * 31 + $a[$z]) & 65535;
    }
    return $state;
}
function strings($seed) {
    $text = load_bytes("text.dat");
    $s = $seed;
    for ($r = 0; $r < 16; $r++) {
        for ($i = 0; $i < 49152; $i++) {
            $c = ord($text[$i]);
            if ($c >= 65 && $c <= 90) $c += 32;
            $s = ($s * 31 + $c) & 16777215;
        }
    }
    return $s;
}
function numbers($seed) {
    $text = load_bytes("numbers.json");
    $s = $seed;
    $value = 0;
    for ($r = 0; $r < 16; $r++) {
        for ($i = 1; $i < 48001; $i++) {
            $c = ord($text[$i]);
            if ($c === 44 || $c === 93) {
                $s = ($s * 31 + $value) & 16777215;
                $value = 0;
            } else {
                $value = $value * 10 + $c - 48;
            }
        }
    }
    return $s;
}
function growing($seed) {
    $data = [];
    for ($i = 0; $i < 262144; $i++) $data[] = ($i + $seed) & 65535;
    $s = $seed;
    for ($j = 0; $j < 262144; $j++) $s = ($s * 31 + $data[$j]) & 16777215;
    return $s;
}
function files($seed) {
    $s = $seed;
    for ($i = 0; $i < 64; $i++) {
        $text = load_bytes("block.dat");
        $s += ord($text[($i * 1009 + $seed) & 32767]);
    }
    return $s;
}
$reps = (int)($argv[1] ?? 4);
echo "0\n"; flush();
$fns = ['nest','recursion','primes','arithmetic','matrix','quick','radix','strings','numbers','growing','files'];
foreach ($fns as $fn) {
    for ($s = 1; $s <= $reps; $s++) {
        echo $fn($s) . "\n"; flush();
    }
}
"""

RUBY_SRC = r"""$stdout.sync = true
def load_bytes(name); File.binread(name); end
def fib(n); return n if n < 2; fib(n - 1) + fib(n - 2); end
def partition(a, left, right)
  if left < right
    pivot = a[right]
    p = left
    i = left
    while i < right
      if a[i] < pivot
        tmp = a[i]; a[i] = a[p]; a[p] = tmp
        p += 1
      end
      i += 1
    end
    last = a[p]; a[p] = pivot; a[right] = last
    partition(a, left, p - 1)
    partition(a, p + 1, right)
  end
end
def nest(seed)
  s = seed; i = 0
  while i < 1024
    j = 0
    while j < 1024
      s = (s * 33 + (i ^ j)) & 16777215
      j += 1
    end
    i += 1
  end
  s
end
def recursion(seed); fib(29 + (seed & 1)); end
def primes(seed)
  s = 0; x = 2; lim = 60000 + seed
  while x < lim
    d = 2
    while d * d <= x
      break if x % d == 0
      d += 1
    end
    s += x if d * d > x
    x += 1
  end
  s
end
def arithmetic(seed)
  s = seed; i = 0
  while i < 650000
    s = (s * 197 + i) % 1000003
    s = s ^ (s >> 6)
    i += 1
  end
  s
end
def matrix(seed)
  a = Array.new(9216, 0.0); b = Array.new(9216, 0.0)
  t = 0
  while t < 9216
    a[t] = ((t * 3 + seed) % 41).to_f
    b[t] = ((t * 7 + seed) % 53).to_f
    t += 1
  end
  total = 0.0; i = 0
  while i < 96
    j = 0
    while j < 96
      dot = 0.0; k = 0
      while k < 96
        dot += a[i * 96 + k] * b[k * 96 + j]
        k += 1
      end
      total += dot; j += 1
    end
    i += 1
  end
  total.to_i
end
def quick(seed)
  a = Array.new(32768, 0); state = seed; i = 0
  while i < 32768
    state = (state * 25173 + 13849) & 65535
    a[i] = state; i += 1
  end
  partition(a, 0, 32767)
  checksum = 0; j = 0
  while j < 32768; checksum = (checksum * 31 + a[j]) & 16777215; j += 1; end
  checksum
end
def radix(seed)
  a = Array.new(32768, 0); b = Array.new(32768, 0); state = seed; r = 0
  while r < 8
    i = 0
    while i < 32768
      state = (state * 25173 + 13849) & 65535
      a[i] = state; i += 1
    end
    low = Array.new(256, 0); high = Array.new(256, 0); j = 0
    while j < 32768
      item = a[j]; low[item & 255] += 1; high[item >> 8] += 1; j += 1
    end
    k = 1
    while k < 256; low[k] += low[k - 1]; high[k] += high[k - 1]; k += 1; end
    m = 0
    while m < 32768
      x = a[32767 - m]; u = x & 255; low[u] -= 1; b[low[u]] = x; m += 1
    end
    n = 0
    while n < 32768
      y = b[32767 - n]; v = y >> 8; high[v] -= 1; a[high[v]] = y; n += 1
    end
    z = 0
    while z < 32768; state = (state * 31 + a[z]) & 65535; z += 1; end
    r += 1
  end
  state
end
def strings(seed)
  text = load_bytes("text.dat"); s = seed; r = 0
  while r < 16
    i = 0
    while i < 49152
      c = text.getbyte(i)
      c += 32 if c >= 65 && c <= 90
      s = (s * 31 + c) & 16777215
      i += 1
    end
    r += 1
  end
  s
end
def numbers(seed)
  text = load_bytes("numbers.json"); s = seed; value = 0; r = 0
  while r < 16
    i = 1
    while i < 48001
      c = text.getbyte(i)
      if c == 44 || c == 93
        s = (s * 31 + value) & 16777215; value = 0
      else
        value = value * 10 + c - 48
      end
      i += 1
    end
    r += 1
  end
  s
end
def growing(seed)
  data = []; i = 0
  while i < 262144; data << ((i + seed) & 65535); i += 1; end
  s = seed; j = 0
  while j < 262144; s = (s * 31 + data[j]) & 16777215; j += 1; end
  s
end
def files(seed)
  s = seed; i = 0
  while i < 64
    text = load_bytes("block.dat")
    s += text.getbyte((i * 1009 + seed) & 32767)
    i += 1
  end
  s
end
reps = (ARGV[0] || "4").to_i
puts 0
[:nest,:recursion,:primes,:arithmetic,:matrix,:quick,:radix,:strings,:numbers,:growing,:files].each do |m|
  (1..reps).each { |s| puts send(m, s) }
end
"""

LUA_SRC = r"""local sbyte = string.byte
local function load_bytes(name)
    local f = assert(io.open(name, "rb"))
    local d = f:read("*a")
    f:close()
    return d
end
local function fib(n)
    if n < 2 then return n end
    return fib(n - 1) + fib(n - 2)
end
local function partition(a, left, right)
    if left < right then
        local pivot = a[right]
        local p = left
        for i = left, right - 1 do
            if a[i] < pivot then
                local tmp = a[i]; a[i] = a[p]; a[p] = tmp
                p = p + 1
            end
        end
        local last = a[p]; a[p] = pivot; a[right] = last
        partition(a, left, p - 1)
        partition(a, p + 1, right)
    end
end
local function nest(seed)
    local s = seed
    for i = 0, 1023 do
        for j = 0, 1023 do
            s = (s * 33 + (i ~ j)) & 16777215
        end
    end
    return s
end
local function recursion(seed) return fib(29 + (seed & 1)) end
local function primes(seed)
    local s = 0
    for x = 2, 59999 + seed do
        local d = 2
        while d * d <= x do
            if x % d == 0 then break end
            d = d + 1
        end
        if d * d > x then s = s + x end
    end
    return s
end
local function arithmetic(seed)
    local s = seed
    for i = 0, 649999 do
        s = (s * 197 + i) % 1000003
        s = s ~ (s >> 6)
    end
    return s
end
local function matrix(seed)
    local a, b = {}, {}
    for t = 0, 9215 do
        a[t] = ((t * 3 + seed) % 41) * 1.0
        b[t] = ((t * 7 + seed) % 53) * 1.0
    end
    local total = 0.0
    for i = 0, 95 do
        for j = 0, 95 do
            local dot = 0.0
            for k = 0, 95 do
                dot = dot + a[i * 96 + k] * b[k * 96 + j]
            end
            total = total + dot
        end
    end
    return math.tointeger(total // 1)
end
local function quick(seed)
    local a = {}
    local state = seed
    for i = 0, 32767 do
        state = (state * 25173 + 13849) & 65535
        a[i] = state
    end
    partition(a, 0, 32767)
    local checksum = 0
    for j = 0, 32767 do checksum = (checksum * 31 + a[j]) & 16777215 end
    return checksum
end
local function radix(seed)
    local a, b = {}, {}
    local state = seed
    for r = 1, 8 do
        for i = 0, 32767 do
            state = (state * 25173 + 13849) & 65535
            a[i] = state
        end
        local low, high = {}, {}
        for k = 0, 255 do low[k] = 0; high[k] = 0 end
        for j = 0, 32767 do
            local item = a[j]
            local lo = item & 255
            local hi = item >> 8
            low[lo] = low[lo] + 1
            high[hi] = high[hi] + 1
        end
        for k = 1, 255 do
            low[k] = low[k] + low[k - 1]
            high[k] = high[k] + high[k - 1]
        end
        for m = 0, 32767 do
            local x = a[32767 - m]
            local u = x & 255
            local pos = low[u] - 1
            low[u] = pos
            b[pos] = x
        end
        for n = 0, 32767 do
            local y = b[32767 - n]
            local v = y >> 8
            local idx = high[v] - 1
            high[v] = idx
            a[idx] = y
        end
        for z = 0, 32767 do state = (state * 31 + a[z]) & 65535 end
    end
    return state
end
local function strings(seed)
    local text = load_bytes("text.dat")
    local s = seed
    for r = 1, 16 do
        for i = 1, 49152 do
            local c = sbyte(text, i)
            if c >= 65 and c <= 90 then c = c + 32 end
            s = (s * 31 + c) & 16777215
        end
    end
    return s
end
local function numbers(seed)
    local text = load_bytes("numbers.json")
    local s = seed
    local value = 0
    for r = 1, 16 do
        for i = 2, 48001 do
            local c = sbyte(text, i)
            if c == 44 or c == 93 then
                s = (s * 31 + value) & 16777215
                value = 0
            else
                value = value * 10 + c - 48
            end
        end
    end
    return s
end
local function growing(seed)
    local data = {}
    for i = 0, 262143 do data[i + 1] = (i + seed) & 65535 end
    local s = seed
    for j = 1, 262144 do s = (s * 31 + data[j]) & 16777215 end
    return s
end
local function files(seed)
    local s = seed
    for i = 0, 63 do
        local text = load_bytes("block.dat")
        s = s + sbyte(text, ((i * 1009 + seed) & 32767) + 1)
    end
    return s
end
local reps = tonumber(arg[1]) or 4
io.write("0\n"); io.flush()
local fns = {nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files}
for _, fn in ipairs(fns) do
    for s = 1, reps do
        io.write(tostring(fn(s)), "\n"); io.flush()
    end
end
"""

PERL_SRC = r"""use strict;
use warnings;
$| = 1;
sub load_bytes {
    open my $fh, '<:raw', $_[0] or die $!;
    local $/; my $d = <$fh>; close $fh; return $d;
}
sub fib {
    my ($n) = @_;
    return $n if $n < 2;
    return fib($n - 1) + fib($n - 2);
}
sub partition {
    use integer;
    my ($a, $left, $right) = @_;
    if ($left < $right) {
        my $pivot = $a->[$right];
        my $p = $left;
        for (my $i = $left; $i < $right; $i++) {
            if ($a->[$i] < $pivot) {
                my $tmp = $a->[$i]; $a->[$i] = $a->[$p]; $a->[$p] = $tmp;
                $p++;
            }
        }
        my $last = $a->[$p]; $a->[$p] = $pivot; $a->[$right] = $last;
        partition($a, $left, $p - 1);
        partition($a, $p + 1, $right);
    }
}
sub nest {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 1024; $i++) {
        for (my $j = 0; $j < 1024; $j++) {
            $s = ($s * 33 + ($i ^ $j)) & 16777215;
        }
    }
    return $s;
}
sub recursion { return fib(29 + ($_[0] & 1)); }
sub primes {
    use integer;
    my ($seed) = @_;
    my $s = 0; my $lim = 60000 + $seed;
    for (my $x = 2; $x < $lim; $x++) {
        my $d = 2;
        while ($d * $d <= $x) {
            last if ($x % $d) == 0;
            $d++;
        }
        $s += $x if $d * $d > $x;
    }
    return $s;
}
sub arithmetic {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 650000; $i++) {
        $s = ($s * 197 + $i) % 1000003;
        $s = $s ^ ($s >> 6);
    }
    return $s;
}
sub matrix {
    my ($seed) = @_;
    my (@a, @b);
    $#a = 9215; $#b = 9215;
    for (my $t = 0; $t < 9216; $t++) {
        $a[$t] = 0.0 + (($t * 3 + $seed) % 41);
        $b[$t] = 0.0 + (($t * 7 + $seed) % 53);
    }
    my $total = 0.0;
    for (my $i = 0; $i < 96; $i++) {
        for (my $j = 0; $j < 96; $j++) {
            my $dot = 0.0;
            for (my $k = 0; $k < 96; $k++) {
                $dot += $a[$i * 96 + $k] * $b[$k * 96 + $j];
            }
            $total += $dot;
        }
    }
    return int($total);
}
sub quick {
    use integer;
    my ($state) = @_;
    my @a; $#a = 32767;
    for (my $i = 0; $i < 32768; $i++) {
        $state = ($state * 25173 + 13849) & 65535;
        $a[$i] = $state;
    }
    partition(\@a, 0, 32767);
    my $checksum = 0;
    for (my $j = 0; $j < 32768; $j++) { $checksum = ($checksum * 31 + $a[$j]) & 16777215; }
    return $checksum;
}
sub radix {
    use integer;
    my ($state) = @_;
    my (@a, @b); $#a = 32767; $#b = 32767;
    for (my $r = 0; $r < 8; $r++) {
        for (my $i = 0; $i < 32768; $i++) {
            $state = ($state * 25173 + 13849) & 65535;
            $a[$i] = $state;
        }
        my @low = (0) x 256; my @high = (0) x 256;
        for (my $j = 0; $j < 32768; $j++) {
            my $item = $a[$j]; $low[$item & 255]++; $high[$item >> 8]++;
        }
        for (my $k = 1; $k < 256; $k++) { $low[$k] += $low[$k - 1]; $high[$k] += $high[$k - 1]; }
        for (my $m = 0; $m < 32768; $m++) {
            my $x = $a[32767 - $m]; my $u = $x & 255; $low[$u]--; $b[$low[$u]] = $x;
        }
        for (my $n = 0; $n < 32768; $n++) {
            my $y = $b[32767 - $n]; my $v = $y >> 8; $high[$v]--; $a[$high[$v]] = $y;
        }
        for (my $z = 0; $z < 32768; $z++) { $state = ($state * 31 + $a[$z]) & 65535; }
    }
    return $state;
}
sub strings {
    use integer;
    my ($s) = @_;
    my @text = unpack('C*', load_bytes("text.dat"));
    for (my $r = 0; $r < 16; $r++) {
        for (my $i = 0; $i < 49152; $i++) {
            my $c = $text[$i];
            $c += 32 if $c >= 65 && $c <= 90;
            $s = ($s * 31 + $c) & 16777215;
        }
    }
    return $s;
}
sub numbers {
    use integer;
    my ($s) = @_;
    my @text = unpack('C*', load_bytes("numbers.json"));
    my $value = 0;
    for (my $r = 0; $r < 16; $r++) {
        for (my $i = 1; $i < 48001; $i++) {
            my $c = $text[$i];
            if ($c == 44 || $c == 93) {
                $s = ($s * 31 + $value) & 16777215; $value = 0;
            } else {
                $value = $value * 10 + $c - 48;
            }
        }
    }
    return $s;
}
sub growing {
    use integer;
    my ($seed) = @_;
    my @data;
    for (my $i = 0; $i < 262144; $i++) { push @data, ($i + $seed) & 65535; }
    my $s = $seed;
    for (my $j = 0; $j < 262144; $j++) { $s = ($s * 31 + $data[$j]) & 16777215; }
    return $s;
}
sub files {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 64; $i++) {
        my $text = load_bytes("block.dat");
        $s += ord(substr($text, ($i * 1009 + $_[0]) & 32767, 1));
    }
    return $s;
}
my $reps = $ARGV[0] || 4;
print "0\n";
for my $fn (\&nest,\&recursion,\&primes,\&arithmetic,\&matrix,\&quick,\&radix,\&strings,\&numbers,\&growing,\&files) {
    for my $s (1..$reps) { print $fn->($s), "\n"; }
}
"""

TCL_SRC = r"""fconfigure stdout -buffering line
proc load_bytes {name} {
    set f [open $name rb]
    set d [read $f]
    close $f
    return $d
}
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
proc partition {aVar left right} {
    upvar 1 $aVar a
    if {$left < $right} {
        set pivot [lindex $a $right]
        set p $left
        for {set i $left} {$i < $right} {incr i} {
            set ai [lindex $a $i]
            if {$ai < $pivot} {
                lset a $i [lindex $a $p]
                lset a $p $ai
                incr p
            }
        }
        lset a $right [lindex $a $p]
        lset a $p $pivot
        partition a $left [expr {$p - 1}]
        partition a [expr {$p + 1}] $right
    }
}
proc nest {seed} {
    set s $seed
    for {set i 0} {$i < 1024} {incr i} {
        for {set j 0} {$j < 1024} {incr j} {
            set s [expr {($s * 33 + ($i ^ $j)) & 16777215}]
        }
    }
    return $s
}
proc recursion {seed} { return [fib [expr {29 + ($seed & 1)}]] }
proc primes {seed} {
    set s 0
    set lim [expr {60000 + $seed}]
    for {set x 2} {$x < $lim} {incr x} {
        set d 2
        while {$d * $d <= $x} {
            if {($x % $d) == 0} break
            incr d
        }
        if {$d * $d > $x} { incr s $x }
    }
    return $s
}
proc arithmetic {seed} {
    set s $seed
    for {set i 0} {$i < 650000} {incr i} {
        set s [expr {($s * 197 + $i) % 1000003}]
        set s [expr {$s ^ ($s >> 6)}]
    }
    return $s
}
proc matrix {seed} {
    set a [lrepeat 9216 0.0]; set b [lrepeat 9216 0.0]
    for {set t 0} {$t < 9216} {incr t} {
        lset a $t [expr {double(($t * 3 + $seed) % 41)}]
        lset b $t [expr {double(($t * 7 + $seed) % 53)}]
    }
    set total 0.0
    for {set i 0} {$i < 96} {incr i} {
        for {set j 0} {$j < 96} {incr j} {
            set dot 0.0
            for {set k 0} {$k < 96} {incr k} {
                set dot [expr {$dot + [lindex $a [expr {$i * 96 + $k}]] * [lindex $b [expr {$k * 96 + $j}]]}]
            }
            set total [expr {$total + $dot}]
        }
    }
    return [expr {wide($total)}]
}
proc quick {seed} {
    set a [lrepeat 32768 0]
    set state $seed
    for {set i 0} {$i < 32768} {incr i} {
        set state [expr {($state * 25173 + 13849) & 65535}]
        lset a $i $state
    }
    partition a 0 32767
    set checksum 0
    foreach v $a { set checksum [expr {($checksum * 31 + $v) & 16777215}] }
    return $checksum
}
proc radix {seed} {
    set a [lrepeat 32768 0]; set b [lrepeat 32768 0]
    set state $seed
    for {set r 0} {$r < 8} {incr r} {
        for {set i 0} {$i < 32768} {incr i} {
            set state [expr {($state * 25173 + 13849) & 65535}]
            lset a $i $state
        }
        set low [lrepeat 256 0]; set high [lrepeat 256 0]
        foreach item $a {
            set lo [expr {$item & 255}]; set hi [expr {$item >> 8}]
            lset low $lo [expr {[lindex $low $lo] + 1}]
            lset high $hi [expr {[lindex $high $hi] + 1}]
        }
        for {set k 1} {$k < 256} {incr k} {
            lset low $k [expr {[lindex $low $k] + [lindex $low [expr {$k - 1}]]}]
            lset high $k [expr {[lindex $high $k] + [lindex $high [expr {$k - 1}]]}]
        }
        for {set m 0} {$m < 32768} {incr m} {
            set x [lindex $a [expr {32767 - $m}]]
            set u [expr {$x & 255}]
            set pos [expr {[lindex $low $u] - 1}]
            lset low $u $pos
            lset b $pos $x
        }
        for {set n 0} {$n < 32768} {incr n} {
            set y [lindex $b [expr {32767 - $n}]]
            set v [expr {$y >> 8}]
            set idx [expr {[lindex $high $v] - 1}]
            lset high $v $idx
            lset a $idx $y
        }
        foreach v $a { set state [expr {($state * 31 + $v) & 65535}] }
    }
    return $state
}
proc strings {seed} {
    binary scan [load_bytes "text.dat"] cu* bytes
    set s $seed
    for {set r 0} {$r < 16} {incr r} {
        foreach c $bytes {
            if {$c >= 65 && $c <= 90} { incr c 32 }
            set s [expr {($s * 31 + $c) & 16777215}]
        }
    }
    return $s
}
proc numbers {seed} {
    binary scan [load_bytes "numbers.json"] cu* bytes
    set slice [lrange $bytes 1 48000]
    set s $seed; set value 0
    for {set r 0} {$r < 16} {incr r} {
        foreach c $slice {
            if {$c == 44 || $c == 93} {
                set s [expr {($s * 31 + $value) & 16777215}]
                set value 0
            } else {
                set value [expr {$value * 10 + $c - 48}]
            }
        }
    }
    return $s
}
proc growing {seed} {
    set data {}
    for {set i 0} {$i < 262144} {incr i} { lappend data [expr {($i + $seed) & 65535}] }
    set s $seed
    foreach v $data { set s [expr {($s * 31 + $v) & 16777215}] }
    return $s
}
proc files {seed} {
    set s $seed
    for {set i 0} {$i < 64} {incr i} {
        set d [load_bytes "block.dat"]
        set idx [expr {($i * 1009 + $seed) & 32767}]
        binary scan [string index $d $idx] cu b
        incr s $b
    }
    return $s
}
set reps [expr {$argc > 0 ? [lindex $argv 0] : 4}]
puts 0
foreach fn {nest recursion primes arithmetic matrix quick radix strings numbers growing files} {
    for {set s 1} {$s <= $reps} {incr s} { puts [$fn $s] }
}
"""

def py_src(reps=4):
    src = rb.source("py")
    target = f"range(1, {rb.WARM + rb.SAMPLES + 1})"
    if target not in src:
        raise ValueError(f"Expected {target!r} in bench/race/build.py Python source")
    return src.replace(target, f"range(1, {reps + 1})", 1)


def cpu_brand():
    """Return the system CPU brand string (sysctl on macOS, /proc/cpuinfo on Linux)."""
    if sys.platform == "darwin":
        try:
            p = subprocess.run(
                ["sysctl", "-n", "machdep.cpu.brand_string"],
                capture_output=True, text=True, timeout=5,
            )
            if p.returncode == 0 and p.stdout.strip():
                return p.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            pass
    elif Path("/proc/cpuinfo").is_file():
        try:
            for line in Path("/proc/cpuinfo").read_text(errors="replace").splitlines():
                if line.lower().startswith("model name") and ":" in line:
                    val = line.split(":", 1)[1].strip()
                    if val:
                        return val
        except OSError:
            pass
    return platform.processor() or platform.machine() or "unknown"

# ---------------------------------------------------------------------------
# Timing helpers
# ---------------------------------------------------------------------------

def measure_cmd(cmd, reps=7, warm=2, cwd=None, timeout=60, env=None):
    times = []
    for i in range(reps):
        t0 = time.perf_counter()
        p = subprocess.run(cmd, capture_output=True, text=True, cwd=cwd, timeout=timeout, env=env)
        dt = (time.perf_counter() - t0) * 1000.0
        if p.returncode != 0:
            raise RuntimeError(f"cmd failed {cmd}: rc={p.returncode} err={p.stderr.strip()[:300]}")
        if i >= warm:
            times.append(dt)
    return statistics.median(times)

def _kill_proc(proc):
    """Terminate a subprocess and its process group if started in a new session."""
    if proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
        try:
            proc.kill()
        except OSError:
            pass


def run_race_stream(cmd, cwd, warm, samples, timeout_total=90, max_attempts=5):
    total_reps = warm + samples
    collected_times = {name: [] for name in KERNEL_NAMES}
    final_vals = None

    for _attempt in range(max_attempts):
        try:
            proc = subprocess.Popen(
                cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=cwd,
                start_new_session=True,
            )
        except OSError as e:
            return None, None, str(e)

        res = [None]

        def worker():
            try:
                fd = proc.stdout.fileno()
                pending = bytearray()

                def read_line_with_state():
                    was_buffered = (b"\n" in pending) or bool(select.select([fd], [], [], 0)[0])
                    multi = False
                    while b"\n" not in pending:
                        chunk = os.read(fd, 4096)
                        if not chunk:
                            return None, was_buffered, False
                        pending.extend(chunk)
                        if pending.count(b"\n") > 1:
                            multi = True
                    idx = pending.index(b"\n")
                    line = bytes(pending[:idx])
                    del pending[:idx + 1]
                    if b"\n" in pending:
                        multi = True
                    return line, was_buffered, multi

                ready, _, _ = read_line_with_state()
                if ready is None:
                    err = proc.stderr.read().decode(errors="replace")
                    try:
                        proc.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        _kill_proc(proc)
                        proc.wait(timeout=2)
                    res[0] = (None, None, f"no ready rc={proc.returncode} err={err[:200]}", False)
                    return

                times_attempt = {}
                vals_map = {}
                prev_t1 = None
                in_stall = False
                need_retry = False

                for name in KERNEL_NAMES:
                    clean_ts = []
                    all_ts = []
                    vs = []
                    for s in range(total_reps):
                        t0 = time.perf_counter()
                        gap_ms = ((t0 - prev_t1) * 1000.0) if prev_t1 is not None else 0.0
                        line_b, was_buffered, multi = read_line_with_state()
                        t1 = time.perf_counter()
                        if line_b is None:
                            err = proc.stderr.read().decode(errors="replace")
                            try:
                                proc.wait(timeout=2)
                            except subprocess.TimeoutExpired:
                                _kill_proc(proc)
                                proc.wait(timeout=2)
                            res[0] = (times_attempt, vals_map, f"EOF at {name}[{s}] rc={proc.returncode} err={err[:200]}", False)
                            return
                        text = line_b.decode(errors="replace").strip()
                        parts = text.split()
                        self_timed = False
                        if len(parts) >= 2:
                            try:
                                dt = float(parts[1]) / 1e6
                                text = parts[0]
                                self_timed = True
                            except ValueError:
                                dt = (t1 - t0) * 1000.0
                        else:
                            dt = (t1 - t0) * 1000.0
                        prev_t1 = t1
                        vs.append(text)

                        if self_timed:
                            if s >= warm:
                                clean_ts.append(dt)
                                all_ts.append(dt)
                            continue

                        if gap_ms > 0.05:
                            in_stall = True
                        if not was_buffered:
                            if multi and dt > 0.03:
                                in_stall = True
                                tainted = True
                            else:
                                in_stall = False
                                tainted = False
                        else:
                            tainted = in_stall or (gap_ms > 0.05)

                        if s >= warm:
                            all_ts.append(dt)
                            if not tainted:
                                clean_ts.append(dt)

                    vals_map[name] = vs
                    if clean_ts:
                        times_attempt[name] = clean_ts
                    elif not in_stall and all_ts:
                        times_attempt[name] = all_ts
                    else:
                        times_attempt[name] = []
                        need_retry = True

                rc = proc.wait(timeout=5)
                if rc != 0:
                    err = proc.stderr.read().decode(errors="replace")
                    res[0] = (times_attempt, vals_map, f"exit rc={rc} err={err[:200]}", False)
                    return
                res[0] = (times_attempt, vals_map, None, need_retry)
            except Exception as e:
                res[0] = (None, None, str(e), False)

        timed_out = False
        th = threading.Thread(target=worker, daemon=True)
        try:
            th.start()
            th.join(timeout=timeout_total)
            if th.is_alive():
                timed_out = True
                _kill_proc(proc)
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
                th.join(timeout=2)
                return None, None, "TIMEOUT"
        finally:
            if proc.poll() is None:
                _kill_proc(proc)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            if not timed_out:
                th.join(timeout=1)
            for pipe in (proc.stdout, proc.stderr):
                if pipe is not None:
                    try:
                        pipe.close()
                    except OSError:
                        pass

        if res[0] is None:
            return None, None, "worker failed"
        times_attempt, vals_map, err, need_retry = res[0]
        if err is not None:
            if times_attempt:
                partial = {k: statistics.median(v) for k, v in times_attempt.items() if v}
                return partial or None, vals_map, err
            return None, vals_map, err

        final_vals = vals_map
        for k, ts in times_attempt.items():
            collected_times[k].extend(ts)

        if all(len(collected_times[k]) >= max(1, (samples + 1) // 2) for k in KERNEL_NAMES) and not need_retry:
            return {k: statistics.median(collected_times[k]) for k in KERNEL_NAMES}, final_vals, None

    if final_vals is not None and all(collected_times[k] for k in KERNEL_NAMES):
        return {k: statistics.median(collected_times[k]) for k in KERNEL_NAMES}, final_vals, None
    missing = [k for k in KERNEL_NAMES if not collected_times[k]]
    return None, final_vals, f"stalled/buffered pipe read on {', '.join(missing)}"


def measure_luma_lsp_loop(src_ok, src_bad, uri_path, cycles=10, timeout=8.0):
    """Measure persistent `luma lsp` edit -> diagnostic -> fix loop (exact IDE/agent workflow!)."""
    proc = subprocess.Popen(
        [LUMA, "lsp"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    stderr_chunks = []

    def drain_stderr():
        try:
            while True:
                chunk = proc.stderr.read(4096)
                if not chunk:
                    break
                stderr_chunks.append(chunk)
        except OSError:
            pass

    stderr_thread = threading.Thread(target=drain_stderr, daemon=True)
    stderr_thread.start()

    timed_out = [False]

    def on_timeout():
        timed_out[0] = True
        _kill_proc(proc)

    timer = threading.Timer(timeout, on_timeout)
    timer.daemon = True
    timer.start()

    def collect_stderr():
        try:
            proc.wait(timeout=1)
        except (subprocess.TimeoutExpired, OSError):
            pass
        stderr_thread.join(timeout=1)
        return b"".join(stderr_chunks).decode("utf-8", errors="replace").strip()

    def send(obj):
        body = json.dumps(obj).encode("utf-8")
        hdr = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
        try:
            proc.stdin.write(hdr + body)
            proc.stdin.flush()
        except (BrokenPipeError, OSError) as exc:
            err_text = collect_stderr()
            if timed_out[0]:
                raise TimeoutError(
                    f"LSP server timed out after {timeout}s during send; stderr={err_text}"
                ) from exc
            raise RuntimeError(
                f"LSP server exited during send (rc={proc.poll()}): {err_text or exc}"
            ) from exc

    def recv():
        clen = 0
        while True:
            line = proc.stdout.readline()
            if not line:
                err_text = collect_stderr()
                if timed_out[0]:
                    raise TimeoutError(
                        f"LSP server timed out after {timeout}s; stderr={err_text}"
                    )
                raise RuntimeError(
                    f"LSP server closed stdout unexpectedly (rc={proc.poll()}): {err_text}"
                )
            if line in (b"\r\n", b"\n"):
                break
            if line.lower().startswith(b"content-length:"):
                clen = int(line.split(b":", 1)[1].strip())
        if clen <= 0:
            err_text = collect_stderr()
            raise RuntimeError(
                f"LSP server sent invalid Content-Length={clen}; stderr={err_text}"
            )
        buf = bytearray()
        while len(buf) < clen:
            chunk = proc.stdout.read(clen - len(buf))
            if not chunk:
                err_text = collect_stderr()
                if timed_out[0]:
                    raise TimeoutError(
                        f"LSP server timed out after {timeout}s reading body; stderr={err_text}"
                    )
                raise RuntimeError(
                    f"LSP server closed stdout mid-message (rc={proc.poll()}): {err_text}"
                )
            buf.extend(chunk)
        return json.loads(buf.decode("utf-8"))

    try:
        uri = f"file://{uri_path}"
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}})
        _ = recv()
        send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        send({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {
            "textDocument": {"uri": uri, "languageId": "luma", "version": 1, "text": src_ok}
        }})
        d0 = recv()
        if len(d0["params"]["diagnostics"]) != 0:
            raise AssertionError(f"expected 0 diagnostics on didOpen, got {d0}")

        ver = 2
        # Warmup 2 cycles
        for i in range(2):
            send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
                "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_bad}]
            }})
            ver += 1
            db = recv()
            if len(db["params"]["diagnostics"]) == 0:
                raise AssertionError(f"expected diagnostics for bad edit in warmup {i}, got {db}")
            send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
                "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_ok}]
            }})
            ver += 1
            dg = recv()
            if len(dg["params"]["diagnostics"]) != 0:
                raise AssertionError(f"expected 0 diagnostics for good edit in warmup {i}, got {dg}")

        cycle_times = []
        for i in range(cycles):
            t0 = time.perf_counter()
            send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
                "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_bad}]
            }})
            ver += 1
            db = recv()
            if len(db["params"]["diagnostics"]) == 0:
                raise AssertionError(f"expected diagnostics for bad edit in cycle {i}, got {db}")
            send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
                "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_ok}]
            }})
            ver += 1
            dg = recv()
            if len(dg["params"]["diagnostics"]) != 0:
                raise AssertionError(f"expected 0 diagnostics for good edit in cycle {i}, got {dg}")
            cycle_times.append((time.perf_counter() - t0) * 1000.0)

        send({"jsonrpc": "2.0", "id": 2, "method": "shutdown", "params": None})
        _ = recv()
        send({"jsonrpc": "2.0", "method": "exit", "params": None})
        proc.wait(timeout=5)
        return statistics.median(cycle_times), sum(cycle_times)
    finally:
        timer.cancel()
        if proc.poll() is None:
            _kill_proc(proc)
        try:
            proc.wait(timeout=5)
        except (subprocess.TimeoutExpired, OSError):
            pass
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            if pipe is not None:
                try:
                    pipe.close()
                except OSError:
                    pass
        stderr_thread.join(timeout=1)


def verify_sources(only=None, sources_override=None):
    """Run one seed of every installed benchmark language and compare with kernels.py."""
    bench20_dir = str(ROOT / "bench/bench20")
    if bench20_dir not in sys.path:
        sys.path.insert(0, bench20_dir)
    import bench_compute_dev as suite

    overrides = dict(sources_override or {})
    selected = set(only) if only is not None else None
    verified = []
    skipped = []
    failures = []

    with suite.compute_cases() as (tdp, langs, _make_bad):
        specs = list(langs)
        if not any(s["name"] == "Tcl" for s in specs):
            specs.append({
                "name": "Tcl", "ext": "tcl", "kind": "tcl", "compiled": False,
                "src": TCL_SRC, "tiny": "puts 42\n", "build": None,
                "run": lambda d, s, o: [TCL, str(s), "4"],
                "check": lambda d, s: [TCL, str(d / "tcl_chk.tcl"), str(s)],
                "warm": 1, "samples": 3,
            })

        cwd0 = os.getcwd()
        try:
            os.chdir(tdp)
            ref_seed1 = {fn.__name__: str(fn(1)) for fn in kernels.TESTS}
        finally:
            os.chdir(cwd0)

        for spec in specs:
            name = spec["name"]
            if selected is not None and name not in selected:
                continue
            ldir = tdp / f"verify_{name.replace('+', 'p').replace('.', '_')}"
            ldir.mkdir(parents=True, exist_ok=True)
            if name == "Blood":
                (ldir / "package.blood").write_text(
                    'Package {\n    name: "race"\n    version: "0.1.0"\n    entry: "race.main"\n}\n'
                )
                src = ldir / "main.blood"
            else:
                src = ldir / f"Race.{spec['ext']}"
            bin_path = ldir / "app"

            build_cmd = spec["build"](ldir, src, bin_path) if spec["build"] else None
            run_cmd = list(spec["run"](ldir, src, bin_path))
            primary_tool = build_cmd[0] if build_cmd else run_cmd[0]
            if not bench_tools.tool_available(primary_tool):
                skipped.append((name, primary_tool))
                continue

            src_text = overrides.get(name)
            if src_text is None:
                src_text = py_src(1) if name == "Python3" else spec["src"]
            src.write_text(src_text)

            if name in ("PHP", "Ruby", "Lua", "Perl", "Tcl"):
                run_cmd = run_cmd[:-1] + ["1"]
                reps = 1
            elif name == "Python3":
                reps = 1
            else:
                reps = spec["warm"] + spec["samples"]

            try:
                if build_cmd is not None:
                    bcwd = ldir if name == "Blood" else None
                    subprocess.run(
                        build_cmd,
                        cwd=bcwd,
                        env=spec.get("env"),
                        check=True,
                        capture_output=True,
                        text=True,
                        timeout=120,
                    )
                _, vals, err = run_race_stream(
                    run_cmd, cwd=tdp, warm=0, samples=reps, timeout_total=90, max_attempts=1
                )
                if err is not None:
                    failures.append((name, f"run error: {err}"))
                    continue
                mismatches = []
                for k in KERNEL_NAMES:
                    got = vals.get(k, [None])[0] if vals else None
                    if got != ref_seed1[k]:
                        mismatches.append(f"{k}: got {got!r}, expected {ref_seed1[k]!r}")
                if mismatches:
                    failures.append((name, "; ".join(mismatches)))
                else:
                    verified.append(name)
            except Exception as exc:
                failures.append((name, str(exc)))

    return verified, skipped, failures


def main():
    parser = argparse.ArgumentParser(
        description="Shared sources and timing helpers for the compute benchmark suite."
    )
    parser.add_argument(
        "--verify",
        action="store_true",
        help="Run seed 1 of every installed benchmark language and compare against kernels.py",
    )
    parser.add_argument(
        "--only",
        help="Comma-separated language names (used with --verify)",
    )
    args, rest = parser.parse_known_args()
    if args.verify:
        if rest:
            parser.error(f"unrecognized arguments: {' '.join(rest)}")
        only = [s.strip() for s in args.only.split(",") if s.strip()] if args.only else None
        verified, skipped, failures = verify_sources(only=only)
        print(f"Verified ({len(verified)}): {', '.join(verified)}", flush=True)
        if skipped:
            print(
                f"Skipped ({len(skipped)}): "
                + ", ".join(f"{n} (missing {t})" for n, t in skipped),
                flush=True,
            )
        if failures:
            for name, msg in failures:
                print(f"FAIL {name}: {msg}", file=sys.stderr, flush=True)
            return 1
        return 0

    print(f"=== Running Compute Benchmark Suite on {cpu_brand()} ===", flush=True)
    bench20_dir = str(ROOT / "bench/bench20")
    if bench20_dir not in sys.path:
        sys.path.insert(0, bench20_dir)
    import bench_compute_dev
    delegated = list(rest)
    if args.only:
        delegated += ["--only", args.only]
    return bench_compute_dev.main(delegated)


if __name__ == "__main__":
    raise SystemExit(main())
