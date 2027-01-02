#!/usr/bin/env python3
"""
20-Language + Luma-Selfhost Benchmark Suite (Compute, Build, Check, Bug-Fix Loop, Startup).
Includes Blood (https://github.com/anomalyco/blood), LuaJIT, Nim, OCaml, and Luma's pure-Luma native ARM64 selfhost compiler.
Note: compiler safety flags and sort-array element widths vary across languages.
"""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
import platform
import select
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
sys.path.insert(0, str(ROOT / "bench/race"))
sys.path.insert(0, str(ROOT / "bench/bench17"))
import bench_tools
import build as rb
import kernels
import run_bench17 as b17

LUMA = str(ROOT / "build/luma")
SELFHOST = str(ROOT / "build/dist/luma-macos-arm64")
BLOOD = bench_tools.tool_name("blood")
NIM = bench_tools.tool_name("nim")
OCAMLOPT = bench_tools.tool_name("ocamlopt")
OCAMLC = bench_tools.tool_name("ocamlc")
LUAJIT = bench_tools.tool_name("luajit")
KERNEL_NAMES = [fn.__name__ for fn in kernels.TESTS]

# ---------------------------------------------------------------------------
# Additional language sources: Blood, Nim, OCaml, LuaJIT
# ---------------------------------------------------------------------------

BLOOD_SRC = r"""namespace race

priv fn load_file(name: str) -> Vec<u8> needs { std.sys.Fs } fails { std.sys.IoError } {
    std.sys.Fs.read(name)?
}

priv fn fib(n: i64) -> i64 {
    if n < 2 { return n }
    fib(n - 1) + fib(n - 2)
}

priv fn partition(mut a: Vec<i64>, left: i64, right: i64) {
    if left < right {
        let pivot: i64 = a[right.to_u64()]
        let p: i64 = left
        let i: i64 = left
        while i < right {
            let iu: u64 = i.to_u64()
            if a[iu] < pivot {
                let pu: u64 = p.to_u64()
                let tmp: i64 = a[iu]
                a[iu] = a[pu]
                a[pu] = tmp
                p = p + 1
            }
            i = i + 1
        }
        let pu: u64 = p.to_u64()
        let ru: u64 = right.to_u64()
        let last: i64 = a[pu]
        a[pu] = pivot
        a[ru] = last
        partition(mut a, left, p - 1)
        partition(mut a, p + 1, right)
    }
}

priv fn nest(seed: i64) -> i64 {
    let s: i64 = seed
    let i: i64 = 0
    while i < 1024 {
        let j: i64 = 0
        while j < 1024 {
            s = (s * 33 + (i ^ j)) & 16777215
            j = j + 1
        }
        i = i + 1
    }
    s
}

priv fn recursion(seed: i64) -> i64 {
    fib(29 + (seed & 1))
}

priv fn primes(seed: i64) -> i64 {
    let s: i64 = 0
    let x: i64 = 2
    let lim: i64 = 60000 + seed
    while x < lim {
        let d: i64 = 2
        while d * d <= x {
            if x % d == 0 { break }
            d = d + 1
        }
        if d * d > x { s = s + x }
        x = x + 1
    }
    s
}

priv fn arithmetic(seed: i64) -> i64 {
    let s: i64 = seed
    let i: i64 = 0
    while i < 650000 {
        s = (s * 197 + i) % 1000003
        s = s ^ (s >> 6)
        i = i + 1
    }
    s
}

priv fn matrix(seed: i64) -> i64 {
    let a: Vec<f64> = Vec.filled<f64>(9216u64, 0.0)
    let b: Vec<f64> = Vec.filled<f64>(9216u64, 0.0)
    let t: i64 = 0
    while t < 9216 {
        let tu: u64 = t.to_u64()
        a[tu] = ((t * 3 + seed) % 41).to_f64()
        b[tu] = ((t * 7 + seed) % 53).to_f64()
        t = t + 1
    }
    let total: f64 = 0.0
    let i: u64 = 0u64
    while i < 96u64 {
        let j: u64 = 0u64
        while j < 96u64 {
            let dot: f64 = 0.0
            let k: u64 = 0u64
            while k < 96u64 {
                dot = dot + a[i * 96u64 + k] * b[k * 96u64 + j]
                k = k + 1u64
            }
            total = total + dot
            j = j + 1u64
        }
        i = i + 1u64
    }
    total.to_i64()
}

priv fn quick(seed: i64) -> i64 {
    let a: Vec<i64> = Vec.filled<i64>(32768u64, 0)
    let state: i64 = seed
    let i: u64 = 0u64
    while i < 32768u64 {
        state = (state * 25173 + 13849) & 65535
        a[i] = state
        i = i + 1u64
    }
    partition(mut a, 0, 32767)
    let checksum: i64 = 0
    let j: u64 = 0u64
    while j < 32768u64 {
        checksum = (checksum * 31 + a[j]) & 16777215
        j = j + 1u64
    }
    checksum
}

priv fn radix(seed: i64) -> i64 {
    let a: Vec<i64> = Vec.filled<i64>(32768u64, 0)
    let b: Vec<i64> = Vec.filled<i64>(32768u64, 0)
    let state: i64 = seed
    let r: i64 = 0
    while r < 8 {
        let i: u64 = 0u64
        while i < 32768u64 {
            state = (state * 25173 + 13849) & 65535
            a[i] = state
            i = i + 1u64
        }
        let low: Vec<i64> = Vec.filled<i64>(256u64, 0)
        let high: Vec<i64> = Vec.filled<i64>(256u64, 0)
        let j: u64 = 0u64
        while j < 32768u64 {
            let item: i64 = a[j]
            let lo: u64 = (item & 255).to_u64()
            let hi: u64 = (item >> 8).to_u64()
            low[lo] = low[lo] + 1
            high[hi] = high[hi] + 1
            j = j + 1u64
        }
        let k: u64 = 1u64
        while k < 256u64 {
            low[k] = low[k] + low[k - 1u64]
            high[k] = high[k] + high[k - 1u64]
            k = k + 1u64
        }
        let m: u64 = 0u64
        while m < 32768u64 {
            let x: i64 = a[32767u64 - m]
            let u: u64 = (x & 255).to_u64()
            low[u] = low[u] - 1
            b[low[u].to_u64()] = x
            m = m + 1u64
        }
        let n: u64 = 0u64
        while n < 32768u64 {
            let y: i64 = b[32767u64 - n]
            let v: u64 = (y >> 8).to_u64()
            high[v] = high[v] - 1
            a[high[v].to_u64()] = y
            n = n + 1u64
        }
        let z: u64 = 0u64
        while z < 32768u64 {
            state = (state * 31 + a[z]) & 65535
            z = z + 1u64
        }
        r = r + 1
    }
    state
}

priv fn strings(seed: i64) -> i64 needs { std.sys.Fs } fails { std.sys.IoError } {
    let text: Vec<u8> = load_file("text.dat")?
    let s: i64 = seed
    let r: i64 = 0
    while r < 16 {
        let i: u64 = 0u64
        while i < 49152u64 {
            let c: i64 = text[i].to_i64()
            if c >= 65 && c <= 90 { c = c + 32 }
            s = (s * 31 + c) & 16777215
            i = i + 1u64
        }
        r = r + 1
    }
    s
}

priv fn numbers(seed: i64) -> i64 needs { std.sys.Fs } fails { std.sys.IoError } {
    let text: Vec<u8> = load_file("numbers.json")?
    let s: i64 = seed
    let value: i64 = 0
    let r: i64 = 0
    while r < 16 {
        let i: u64 = 1u64
        while i < 48001u64 {
            let c: i64 = text[i].to_i64()
            if c == 44 || c == 93 {
                s = (s * 31 + value) & 16777215
                value = 0
            } else {
                value = value * 10 + c - 48
            }
            i = i + 1u64
        }
        r = r + 1
    }
    s
}

priv fn growing(seed: i64) -> i64 {
    let data: Vec<i64> = Vec.new<i64>()
    let i: i64 = 0
    while i < 262144 {
        data.push((i + seed) & 65535)
        i = i + 1
    }
    let s: i64 = seed
    let j: u64 = 0u64
    while j < 262144u64 {
        s = (s * 31 + data[j]) & 16777215
        j = j + 1u64
    }
    s
}

priv fn files(seed: i64) -> i64 needs { std.sys.Fs } fails { std.sys.IoError } {
    let s: i64 = seed
    let i: i64 = 0
    while i < 64 {
        let text: Vec<u8> = load_file("block.dat")?
        let idx: u64 = ((i * 1009 + seed) & 32767).to_u64()
        s = s + text[idx].to_i64()
        i = i + 1
    }
    s
}

priv fn emit_i64(v: i64) needs { std.sys.Stdio } fails { std.sys.IoError } {
    let line = "$v\n"
    std.sys.Stdio.write_out(std.bytes.of_str(line))?
}

pub fn main() needs { std.sys.Host } fails { std.sys.IoError } {
    let off: i64 = std.os.args().len().to_i64()
    emit_i64(0)?
    let s: i64 = 1
    while s <= 14 { emit_i64(nest(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(recursion(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(primes(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(arithmetic(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(matrix(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(quick(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(radix(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(strings(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(numbers(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(growing(s + off))?; s = s + 1 }
    s = 1; while s <= 14 { emit_i64(files(s + off))?; s = s + 1 }
}
"""

BLOOD_TINY = r"""namespace tiny
pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
    std.sys.Stdio.write_out(b"42\n")?
}
"""

NIM_SRC = r"""import std/os

proc loadBytes(name: string): string =
  readFile(name)

proc fib(n: int64): int64 =
  if n < 2: return n
  fib(n - 1) + fib(n - 2)

proc partition(a: var openArray[int64], left, right: int64) =
  if left < right:
    let pivot = a[right]
    var p = left
    for i in left ..< right:
      if a[i] < pivot:
        let tmp = a[i]; a[i] = a[p]; a[p] = tmp
        inc p
    let last = a[p]; a[p] = pivot; a[right] = last
    partition(a, left, p - 1)
    partition(a, p + 1, right)

proc nest(seed: int64): int64 =
  var s = seed
  for i in 0'i64 ..< 1024:
    for j in 0'i64 ..< 1024:
      s = (s * 33 + (i xor j)) and 16777215
  s

proc recursion(seed: int64): int64 = fib(29 + (seed and 1))

proc primes(seed: int64): int64 =
  var s = 0'i64
  for x in 2'i64 ..< (60000 + seed):
    var d = 2'i64
    while d * d <= x:
      if (x mod d) == 0: break
      inc d
    if d * d > x: s += x
  s

proc arithmetic(seed: int64): int64 =
  var s = seed
  for i in 0'i64 ..< 650000:
    s = (s * 197 + i) mod 1000003
    s = s xor (s shr 6)
  s

proc matrix(seed: int64): int64 =
  var a: array[9216, float64]
  var b: array[9216, float64]
  for t in 0'i64 ..< 9216:
    a[t] = float64((t * 3 + seed) mod 41)
    b[t] = float64((t * 7 + seed) mod 53)
  var total = 0.0
  for i in 0 ..< 96:
    for j in 0 ..< 96:
      var dot = 0.0
      for k in 0 ..< 96:
        dot += a[i * 96 + k] * b[k * 96 + j]
      total += dot
  int64(total)

proc quick(seed: int64): int64 =
  var a: array[32768, int64]
  var state = seed
  for i in 0 ..< 32768:
    state = (state * 25173 + 13849) and 65535
    a[i] = state
  partition(a, 0, 32767)
  var checksum = 0'i64
  for j in 0 ..< 32768: checksum = (checksum * 31 + a[j]) and 16777215
  checksum

proc radix(seed: int64): int64 =
  var a, b: array[32768, int64]
  var state = seed
  for r in 0 ..< 8:
    for i in 0 ..< 32768:
      state = (state * 25173 + 13849) and 65535
      a[i] = state
    var low, high: array[256, int64]
    for j in 0 ..< 32768:
      let item = a[j]
      inc low[item and 255]
      inc high[item shr 8]
    for k in 1 ..< 256:
      low[k] += low[k - 1]
      high[k] += high[k - 1]
    for m in 0 ..< 32768:
      let x = a[32767 - m]
      let u = x and 255
      dec low[u]
      b[low[u]] = x
    for n in 0 ..< 32768:
      let y = b[32767 - n]
      let v = y shr 8
      dec high[v]
      a[high[v]] = y
    for z in 0 ..< 32768: state = (state * 31 + a[z]) and 65535
  state

proc strings(seed: int64): int64 =
  let text = loadBytes("text.dat")
  var s = seed
  for r in 0 ..< 16:
    for i in 0 ..< 49152:
      var c = int64(ord(text[i]))
      if c >= 65 and c <= 90: c += 32
      s = (s * 31 + c) and 16777215
  s

proc numbers(seed: int64): int64 =
  let text = loadBytes("numbers.json")
  var s = seed
  var value = 0'i64
  for r in 0 ..< 16:
    for i in 1 ..< 48001:
      let c = int64(ord(text[i]))
      if c == 44 or c == 93:
        s = (s * 31 + value) and 16777215
        value = 0
      else:
        value = value * 10 + c - 48
  s

proc growing(seed: int64): int64 =
  var data: seq[int64] = @[]
  for i in 0'i64 ..< 262144: data.add((i + seed) and 65535)
  var s = seed
  for j in 0 ..< 262144: s = (s * 31 + data[j]) and 16777215
  s

proc files(seed: int64): int64 =
  var s = seed
  for i in 0'i64 ..< 64:
    let text = loadBytes("block.dat")
    s += int64(ord(text[(i * 1009 + seed) and 32767]))
  s

proc main() =
  let off = int64(paramCount())
  stdout.writeLine(0); flushFile(stdout)
  let fns = [nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files]
  for fn in fns:
    for s in 1'i64 .. 14'i64:
      stdout.writeLine(fn(s + off)); flushFile(stdout)

main()
"""

OCAML_SRC = r"""let load_bytes name =
  let ic = open_in_bin name in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  s

let rec fib n = if n < 2 then n else fib (n - 1) + fib (n - 2)

let rec partition (a : int array) left right =
  if left < right then begin
    let pivot = Array.unsafe_get a right in
    let p = ref left in
    for i = left to right - 1 do
      let ai = Array.unsafe_get a i in
      if ai < pivot then begin
        let pv = !p in
        Array.unsafe_set a i (Array.unsafe_get a pv);
        Array.unsafe_set a pv ai;
        p := pv + 1
      end
    done;
    let pv = !p in
    let last = Array.unsafe_get a pv in
    Array.unsafe_set a pv pivot;
    Array.unsafe_set a right last;
    partition a left (pv - 1);
    partition a (pv + 1) right
  end

let nest seed =
  let s = ref seed in
  for i = 0 to 1023 do
    for j = 0 to 1023 do
      s := ((!s * 33) + (i lxor j)) land 16777215
    done
  done;
  !s

let recursion seed = fib (29 + (seed land 1))

let primes seed =
  let s = ref 0 in
  for x = 2 to 59999 + seed do
    let d = ref 2 in
    let composite = ref false in
    while !d * !d <= x && not !composite do
      if x mod !d = 0 then composite := true else incr d
    done;
    if not !composite then s := !s + x
  done;
  !s

let arithmetic seed =
  let s = ref seed in
  for i = 0 to 649999 do
    let v = ((!s * 197) + i) mod 1000003 in
    s := v lxor (v asr 6)
  done;
  !s

let matrix seed =
  let a = Array.make 9216 0.0 in
  let b = Array.make 9216 0.0 in
  for t = 0 to 9215 do
    Array.unsafe_set a t (float_of_int ((t * 3 + seed) mod 41));
    Array.unsafe_set b t (float_of_int ((t * 7 + seed) mod 53))
  done;
  let total = ref 0.0 in
  for i = 0 to 95 do
    for j = 0 to 95 do
      let dot = ref 0.0 in
      for k = 0 to 95 do
        dot := !dot +. Array.unsafe_get a (i * 96 + k) *. Array.unsafe_get b (k * 96 + j)
      done;
      total := !total +. !dot
    done
  done;
  int_of_float !total

let quick seed =
  let a = Array.make 32768 0 in
  let state = ref seed in
  for i = 0 to 32767 do
    state := ((!state * 25173) + 13849) land 65535;
    Array.unsafe_set a i !state
  done;
  partition a 0 32767;
  let checksum = ref 0 in
  for j = 0 to 32767 do
    checksum := ((!checksum * 31) + Array.unsafe_get a j) land 16777215
  done;
  !checksum

let radix seed =
  let a = Array.make 32768 0 in
  let b = Array.make 32768 0 in
  let state = ref seed in
  for _r = 0 to 7 do
    for i = 0 to 32767 do
      state := ((!state * 25173) + 13849) land 65535;
      Array.unsafe_set a i !state
    done;
    let low = Array.make 256 0 in
    let high = Array.make 256 0 in
    for j = 0 to 32767 do
      let item = Array.unsafe_get a j in
      let lo = item land 255 and hi = item lsr 8 in
      Array.unsafe_set low lo (Array.unsafe_get low lo + 1);
      Array.unsafe_set high hi (Array.unsafe_get high hi + 1)
    done;
    for k = 1 to 255 do
      Array.unsafe_set low k (Array.unsafe_get low k + Array.unsafe_get low (k - 1));
      Array.unsafe_set high k (Array.unsafe_get high k + Array.unsafe_get high (k - 1))
    done;
    for m = 0 to 32767 do
      let x = Array.unsafe_get a (32767 - m) in
      let u = x land 255 in
      let pos = Array.unsafe_get low u - 1 in
      Array.unsafe_set low u pos;
      Array.unsafe_set b pos x
    done;
    for n = 0 to 32767 do
      let y = Array.unsafe_get b (32767 - n) in
      let v = y lsr 8 in
      let idx = Array.unsafe_get high v - 1 in
      Array.unsafe_set high v idx;
      Array.unsafe_set a idx y
    done;
    for z = 0 to 32767 do
      state := ((!state * 31) + Array.unsafe_get a z) land 65535
    done
  done;
  !state

let strings seed =
  let text = load_bytes "text.dat" in
  let s = ref seed in
  for _r = 0 to 15 do
    for i = 0 to 49151 do
      let c = Char.code (String.unsafe_get text i) in
      let c = if c >= 65 && c <= 90 then c + 32 else c in
      s := ((!s * 31) + c) land 16777215
    done
  done;
  !s

let numbers seed =
  let text = load_bytes "numbers.json" in
  let s = ref seed in
  let value = ref 0 in
  for _r = 0 to 15 do
    for i = 1 to 48000 do
      let c = Char.code (String.unsafe_get text i) in
      if c = 44 || c = 93 then begin
        s := ((!s * 31) + !value) land 16777215;
        value := 0
      end else
        value := (!value * 10) + c - 48
    done
  done;
  !s

let growing seed =
  let cap = ref 16 in
  let len = ref 0 in
  let arr = ref (Array.make !cap 0) in
  for i = 0 to 262143 do
    if !len = !cap then begin
      let nc = !cap * 2 in
      let na = Array.make nc 0 in
      Array.blit !arr 0 na 0 !len;
      arr := na; cap := nc
    end;
    Array.unsafe_set !arr !len ((i + seed) land 65535);
    incr len
  done;
  let a = !arr in
  let s = ref seed in
  for j = 0 to 262143 do
    s := ((!s * 31) + Array.unsafe_get a j) land 16777215
  done;
  !s

let files seed =
  let s = ref seed in
  for i = 0 to 63 do
    let text = load_bytes "block.dat" in
    s := !s + Char.code (String.unsafe_get text ((i * 1009 + seed) land 32767))
  done;
  !s

let () =
  let off = Array.length Sys.argv - 1 in
  Printf.printf "0\n%!";
  let fns = [| nest; recursion; primes; arithmetic; matrix; quick; radix; strings; numbers; growing; files |] in
  Array.iter (fun fn ->
    for s = 1 to 14 do
      Printf.printf "%d\n%!" (fn (s + off))
    done
  ) fns
"""

LUAJIT_SRC = r"""local bit = require("bit")
local band, bxor, rshift = bit.band, bit.bxor, bit.rshift
local sbyte = string.byte
local ffi = require("ffi")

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
            s = band(s * 33 + bxor(i, j), 16777215)
        end
    end
    return s
end
local function recursion(seed) return fib(29 + band(seed, 1)) end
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
        s = bxor(s, rshift(s, 6))
    end
    return s
end
local function matrix(seed)
    local a = ffi.new("double[9216]")
    local b = ffi.new("double[9216]")
    for t = 0, 9215 do
        a[t] = (t * 3 + seed) % 41
        b[t] = (t * 7 + seed) % 53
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
    return math.floor(total)
end
local function quick(seed)
    local a = ffi.new("int32_t[32768]")
    local state = seed
    for i = 0, 32767 do
        state = band(state * 25173 + 13849, 65535)
        a[i] = state
    end
    partition(a, 0, 32767)
    local checksum = 0
    for j = 0, 32767 do checksum = band(checksum * 31 + a[j], 16777215) end
    return checksum
end
local function radix(seed)
    local a = ffi.new("int32_t[32768]")
    local b = ffi.new("int32_t[32768]")
    local low = ffi.new("int32_t[256]")
    local high = ffi.new("int32_t[256]")
    local state = seed
    for r = 1, 8 do
        for i = 0, 32767 do
            state = band(state * 25173 + 13849, 65535)
            a[i] = state
        end
        ffi.fill(low, 256 * 4)
        ffi.fill(high, 256 * 4)
        for j = 0, 32767 do
            local item = a[j]
            local lo = band(item, 255)
            local hi = rshift(item, 8)
            low[lo] = low[lo] + 1
            high[hi] = high[hi] + 1
        end
        for k = 1, 255 do
            low[k] = low[k] + low[k - 1]
            high[k] = high[k] + high[k - 1]
        end
        for m = 0, 32767 do
            local x = a[32767 - m]
            local u = band(x, 255)
            local pos = low[u] - 1
            low[u] = pos
            b[pos] = x
        end
        for n = 0, 32767 do
            local y = b[32767 - n]
            local v = rshift(y, 8)
            local idx = high[v] - 1
            high[v] = idx
            a[idx] = y
        end
        for z = 0, 32767 do state = band(state * 31 + a[z], 65535) end
    end
    return state
end
local function strings(seed)
    local text = load_bytes("text.dat")
    local ptr = ffi.cast("const uint8_t*", text)
    local s = seed
    for r = 1, 16 do
        for i = 0, 49151 do
            local c = ptr[i]
            if c >= 65 and c <= 90 then c = c + 32 end
            s = band(s * 31 + c, 16777215)
        end
    end
    return s
end
local function numbers(seed)
    local text = load_bytes("numbers.json")
    local ptr = ffi.cast("const uint8_t*", text)
    local s = seed
    local value = 0
    for r = 1, 16 do
        for i = 1, 48000 do
            local c = ptr[i]
            if c == 44 or c == 93 then
                s = band(s * 31 + value, 16777215)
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
    for i = 0, 262143 do data[i + 1] = band(i + seed, 65535) end
    local s = seed
    for j = 1, 262144 do s = band(s * 31 + data[j], 16777215) end
    return s
end
local function files(seed)
    local s = seed
    for i = 0, 63 do
        local text = load_bytes("block.dat")
        s = s + sbyte(text, band(i * 1009 + seed, 32767) + 1)
    end
    return s
end
io.write("0\n"); io.flush()
local fns = {nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files}
for _, fn in ipairs(fns) do
    for s = 1, 14 do
        io.write(string.format("%.0f\n", fn(s))); io.flush()
    end
end
"""

def _read_batch_status(proc, expected, timeout=15.0):
    deadline = time.monotonic() + timeout
    while True:
        rem = deadline - time.monotonic()
        if rem <= 0:
            raise TimeoutError(f"selfhost batch check timed out waiting for {expected}")
        ready, _, _ = select.select([proc.stdout], [], [], rem)
        if not ready:
            raise TimeoutError(f"selfhost batch check timed out waiting for {expected}")
        line = proc.stdout.readline()
        if line == "":
            rc = proc.wait(timeout=5)
            raise RuntimeError(
                f"selfhost batch check exited early with code {rc} while waiting for {expected}"
            )
        stripped = line.strip()
        if stripped == expected:
            return
        if stripped in ("OK", "ERR"):
            raise RuntimeError(
                f"selfhost batch check returned {stripped!r}, expected {expected!r}"
            )


def run_selfhost_bench(tdp, ref_vals):
    """Benchmark native ARM64 compiler_selfhost on Build, Check (9 reps, 2 warm), Batch Check, Startup (9 reps, 2 warm), and ALL 11 Compute Kernels."""
    sdir = tdp / "LumaSelfhost"
    sdir.mkdir(exist_ok=True)
    src = sdir / "RaceSH.lm"
    bad = sdir / "BadSH.lm"
    tiny = sdir / "TinySH.lm"
    bin_p = sdir / "app"
    tbin_p = sdir / "tiny_app"
    full_src = rb.source("lm")
    src.write_text(full_src)
    bad.write_text(full_src.replace("return checksum;", "let _bad: i64 = \"err\"; return checksum;", 1))
    tiny.write_text(rb.source("lm", tiny=True))

    # Build time & binary size
    build_ms = b17.measure_cmd([SELFHOST, "build", str(src), "-o", str(bin_p)], reps=9, warm=2)
    subprocess.run([SELFHOST, "build", str(tiny), "-o", str(tbin_p)], check=True, stdout=subprocess.DEVNULL)
    startup_ms = b17.measure_cmd([str(tbin_p)], reps=9, warm=2)
    check_ms = b17.measure_cmd([SELFHOST, "check", str(src)], reps=9, warm=2)

    # CLI bug-fix loop (1 warmup + 10 timed cycles)
    cyc = []
    for i in range(11):
        t0 = time.perf_counter()
        pb = subprocess.run([SELFHOST, "check", str(bad)], capture_output=True, text=True)
        if pb.returncode == 0:
            raise RuntimeError("selfhost checker accepted bad edit")
        pg = subprocess.run([SELFHOST, "check", str(src)], capture_output=True, text=True)
        if pg.returncode != 0:
            raise RuntimeError(f"selfhost fix check failed: {pg.stderr[:200]}")
        if i >= 1:
            cyc.append((time.perf_counter() - t0) * 1000.0)
    fix_cycle_ms = statistics.median(cyc)

    # Batch check bug-fix loop (5 warmup + 20 timed cycles)
    bp = subprocess.Popen(
        [SELFHOST, "check", "--batch"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    b_cyc = []
    try:
        for i in range(25):
            t0 = time.perf_counter()
            try:
                bp.stdin.write(f"{bad}\n")
                bp.stdin.flush()
            except BrokenPipeError as exc:
                rc = bp.wait(timeout=5)
                raise RuntimeError(
                    f"selfhost batch check exited early with code {rc} before bad check"
                ) from exc
            _read_batch_status(bp, "ERR")
            try:
                bp.stdin.write(f"{src}\n")
                bp.stdin.flush()
            except BrokenPipeError as exc:
                rc = bp.wait(timeout=5)
                raise RuntimeError(
                    f"selfhost batch check exited early with code {rc} before ok check"
                ) from exc
            _read_batch_status(bp, "OK")
            if i >= 5:
                b_cyc.append((time.perf_counter() - t0) * 1000.0)
        bp.stdin.close()
        if bp.wait(timeout=5) != 0:
            raise RuntimeError(f"selfhost batch check exited with code {bp.returncode}")
    finally:
        if bp.poll() is None:
            bp.kill()
            bp.wait(timeout=5)
    batch_fix_ms = statistics.median(b_cyc)

    # Run ALL 11 compiled compute kernels and verify bit-for-bit against reference!
    t_map, v_map, r_err = b17.run_race_stream([str(bin_p)], cwd=tdp, warm=5, samples=9, timeout_total=30)
    if r_err is not None:
        print(f"  SELFHOST RUN ERR: {r_err}", flush=True)
    k_times = {}
    ok = (r_err is None) and bool(v_map) and bool(ref_vals)
    for k in KERNEL_NAMES:
        if t_map and k in t_map:
            k_times[k] = round(t_map[k], 4)
            if not ref_vals or k not in ref_vals or not v_map or k not in v_map or v_map[k] != ref_vals[k]:
                ok = False
                if ref_vals and k in ref_vals and v_map and k in v_map:
                    print(f"  SELFHOST MISMATCH {k}: {v_map.get(k)[:2]} != {ref_vals[k][:2]}")
        else:
            ok = False
            k_times[k] = None
    out = {
        "name": "Luma-Selfhost",
        "compiled": True,
        "build_ms": round(build_ms, 2),
        "bin_bytes": bin_p.stat().st_size,
        "startup_ms": round(startup_ms, 2),
        "check_ms": round(check_ms, 2),
        "fix_cycle_ms": round(fix_cycle_ms, 2),
        "batch_fix_cycle_ms": round(batch_fix_ms, 3),
        "kernels": k_times,
        "verified": ok,
    }
    if r_err is not None:
        out["error"] = f"run: {r_err}"
    return out


@contextmanager
def compute_cases():
    """Create shared inputs and language commands for the benchmark runners."""
    native_cpu = "-march=native" if platform.machine().lower() in ("x86_64", "amd64", "i686") else "-mcpu=native"
    with tempfile.TemporaryDirectory(prefix="luma_bench20_") as td:
        tdp = Path(td)
        cwd0 = os.getcwd()
        try:
            os.chdir(tdp)
            kernels.inputs()
        finally:
            os.chdir(cwd0)

        blood_env = os.environ.copy()
        blood_env["BLOOD_CPU"] = "native"

        def make_bad(src, kind):
            if kind == "lm":
                return src.replace("return checksum;", "let _bad: i64 = \"err\"; return checksum;", 1)
            if kind == "blood":
                return src.replace("checksum\n}", "let _bad: i64 = \"err\"\n    checksum\n}", 1)
            if kind in ("c", "cpp"):
                return src.replace("return checksum;", "int64_t _bad = unknown_sym_xyz; return checksum;", 1)
            if kind == "rs":
                return src.replace("return checksum;", "let _bad: i64 = \"err\"; return checksum;", 1)
            if kind == "zig":
                return src.replace("return checksum;", "return checksum + ;", 1)
            if kind == "nim":
                return src.replace("  checksum\n", "  let _bad: int64 = \"err\"\n  checksum\n", 1)
            if kind == "ml":
                return src.replace("  !checksum\n", "  let _bad : int = \"err\" in !checksum\n", 1)
            if kind == "go":
                return src.replace("return checksum", "var _bad int = \"err\"; _ = _bad; return checksum", 1)
            if kind == "swift":
                return src.replace("return checksum", "let _bad: Int = \"err\"; return checksum", 1)
            if kind == "java":
                return src.replace("return checksum;", "int _bad = \"err\"; return checksum;", 1)
            if kind in ("js", "deno"):
                return src.replace("return checksum;", "return checksum + ;", 1)
            if kind == "php":
                return src.replace("return $checksum;", "return $checksum + ;", 1)
            if kind == "rb":
                return src.replace("checksum\nend", "checksum +\nend", 1)
            if kind == "py":
                return src.replace("return checksum", "return checksum +", 1)
            if kind in ("lua", "luajit"):
                return src.replace("return checksum", "return checksum +", 1)
            if kind == "pl":
                return src.replace("return $checksum;", "return $checksum + ;", 1)
            if kind == "tcl":
                return src.replace("return $checksum", "return $checksum {", 1)
            return src + "\nSYNTAX_ERR(\n"

        # 20 distinct languages (safety flags and sort-array element widths vary by language)
        langs = [
            {
                "name": "Luma", "ext": "lm", "kind": "lm", "compiled": True,
                "src": rb.source("lm"), "tiny": rb.source("lm", tiny=True),
                "build": lambda d, s, o: [LUMA, "build", "--release", "--single-core", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [LUMA, "check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Blood", "ext": "blood", "kind": "blood", "compiled": True, "env": blood_env,
                "src": BLOOD_SRC, "tiny": BLOOD_TINY,
                "build": lambda d, s, o: [BLOOD, "build", "--release", "--opt", "3", "--lto", "full", "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [BLOOD, "check"],
                "warm": 5, "samples": 9,
            },
            {
                "name": "C", "ext": "c", "kind": "c", "compiled": True,
                "src": rb.source("c"), "tiny": rb.source("c", tiny=True),
                "build": lambda d, s, o: ["clang", "-O3", native_cpu, "-flto", str(s), "-o", str(o), "-lm"],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["clang", "-fsyntax-only", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "C++", "ext": "cpp", "kind": "cpp", "compiled": True,
                "src": b17.CPP_SRC, "tiny": '#include <cstdio>\nint main(){ std::printf("42\\n"); return 0; }\n',
                "build": lambda d, s, o: ["clang++", "-O3", native_cpu, "-flto", "-std=c++20", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["clang++", "-std=c++20", "-fsyntax-only", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Rust", "ext": "rs", "kind": "rs", "compiled": True,
                "src": rb.source("rs"), "tiny": rb.source("rs", tiny=True),
                "build": lambda d, s, o: [b17.RUSTC, "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "lto=fat", "-C", "codegen-units=1", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [b17.RUSTC, "--emit=metadata", "-o", str(d / "chk.rmeta"), str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Zig", "ext": "zig", "kind": "zig", "compiled": True,
                "src": b17.ZIG_SRC, "tiny": b17.ZIG_TINY,
                "build": lambda d, s, o: [b17.ZIG, "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(s), f"-femit-bin={o}"],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [b17.ZIG, "ast-check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Nim", "ext": "nim", "kind": "nim", "compiled": True,
                "src": NIM_SRC, "tiny": "echo 42\n",
                "build": lambda d, s, o: [NIM, "c", "-d:release", "--opt:speed", "--hints:off", "--warnings:off", f"--passC:-O3 {native_cpu} -flto", "--passL:-flto", f"--nimcache:{d/'nc'}", f"-o:{o}", str(s)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [NIM, "check", "--hints:off", "--warnings:off", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "OCaml", "ext": "ml", "kind": "ml", "compiled": True,
                "src": OCAML_SRC, "tiny": 'let () = Printf.printf "42\\n"\n',
                "build": lambda d, s, o: [OCAMLOPT, "-O3", "-o", str(o), str(s)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [OCAMLC, "-c", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Go", "ext": "go", "kind": "go", "compiled": True,
                "src": rb.source("go"), "tiny": rb.source("go", tiny=True),
                "build": lambda d, s, o: [b17.GO, "build", "-ldflags=-s -w", "-o", str(o), str(s)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [b17.GO, "build", "-o", "/dev/null", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Swift", "ext": "swift", "kind": "swift", "compiled": True,
                "src": b17.SWIFT_SRC, "tiny": "print(42)\n",
                "build": lambda d, s, o: ["swiftc", "-O", "-whole-module-optimization", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["swiftc", "-typecheck", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Java", "ext": "java", "kind": "java", "compiled": True,
                "src": rb.source("java"), "tiny": rb.source("java", tiny=True),
                "build": lambda d, s, o: ["javac", "-d", str(d), str(s)],
                "run":   lambda d, s, o: ["java", "-server", "-cp", str(d), "Race"],
                "check": lambda d, s: ["javac", "-d", str(d / "chk"), str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Bun", "ext": "js", "kind": "js", "compiled": False,
                "src": rb.source("js"), "tiny": rb.source("js", tiny=True),
                "build": None,
                "run":   lambda d, s, o: [b17.BUN, "run", str(s)],
                "check": lambda d, s: [b17.BUN, "build", str(s), "--outfile", str(d / "chk.js")],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Node.js", "ext": "js", "kind": "js", "compiled": False,
                "src": rb.source("js"), "tiny": rb.source("js", tiny=True),
                "build": None,
                "run":   lambda d, s, o: [b17.NODE, str(s)],
                "check": lambda d, s: [b17.NODE, "--check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Deno", "ext": "mjs", "kind": "deno", "compiled": False,
                "src": b17.DENO_JS_SRC, "tiny": "console.log(42);\n",
                "build": None,
                "run":   lambda d, s, o: [b17.DENO, "run", "--allow-read", str(s)],
                "check": lambda d, s: [b17.DENO, "check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "LuaJIT", "ext": "lua", "kind": "luajit", "compiled": False,
                "src": LUAJIT_SRC, "tiny": "print(42)\n",
                "build": None,
                "run":   lambda d, s, o: [LUAJIT, str(s)],
                "check": lambda d, s: [LUAJIT, "-bl", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "PHP", "ext": "php", "kind": "php", "compiled": False,
                "src": b17.PHP_SRC, "tiny": "<?php echo \"42\\n\";\n",
                "build": None,
                "run":   lambda d, s, o: [b17.PHP, "-d", "opcache.enable_cli=1", "-d", "opcache.jit=1255", "-d", "opcache.jit_buffer_size=64M", str(s), "4"],
                "check": lambda d, s: [b17.PHP, "-l", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Lua", "ext": "lua", "kind": "lua", "compiled": False,
                "src": b17.LUA_SRC, "tiny": "print(42)\n",
                "build": None,
                "run":   lambda d, s, o: [b17.LUA, str(s), "4"],
                "check": lambda d, s: [b17.LUAC, "-p", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Ruby", "ext": "rb", "kind": "rb", "compiled": False,
                "src": b17.RUBY_SRC, "tiny": "puts 42\n",
                "build": None,
                "run":   lambda d, s, o: [b17.RUBY, "--yjit", str(s), "4"],
                "check": lambda d, s: [b17.RUBY, "-c", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Python3", "ext": "py", "kind": "py", "compiled": False,
                "src": b17.py_src(4), "tiny": "print(42)\n",
                "build": None,
                "run":   lambda d, s, o: [b17.PYTHON, "-O", str(s)],
                "check": lambda d, s: [b17.PYTHON, "-m", "py_compile", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Perl", "ext": "pl", "kind": "pl", "compiled": False,
                "src": b17.PERL_SRC, "tiny": 'print "42\\n";\n',
                "build": None,
                "run":   lambda d, s, o: [b17.PERL, str(s), "4"],
                "check": lambda d, s: [b17.PERL, "-c", str(s)],
                "warm": 1, "samples": 3,
            },
        ]

        yield tdp, langs, make_bad


VALID_LANGS = [
    "Luma", "Blood", "C", "C++", "Rust", "Zig", "Nim", "OCaml", "Go", "Swift",
    "Java", "Bun", "Node.js", "Deno", "LuaJIT", "PHP", "Lua", "Ruby", "Python3",
    "Perl", "Luma-Selfhost",
]


def _git_revision():
    if (ROOT / ".git").exists() and shutil.which("git"):
        r = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout.strip()
    return "unknown"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", help="comma-separated language names to benchmark")
    parser.add_argument("--output", type=Path, required=True, help="new JSON output file")
    args = parser.parse_args(argv)

    out_path = args.output.resolve()
    if out_path.exists():
        parser.error(f"output file already exists: {out_path}")

    if args.only is not None:
        selected = [s.strip() for s in args.only.split(",")]
        unknown = [n for n in selected if n not in VALID_LANGS]
        if unknown or not selected:
            parser.error(
                f"unknown language(s): {', '.join(unknown)}; valid: {', '.join(VALID_LANGS)}"
            )
        if len(set(selected)) != len(selected):
            parser.error("duplicate language in --only")
        selected_set = set(selected)
    else:
        selected_set = set(VALID_LANGS)

    failed = False
    with compute_cases() as (tdp, langs, make_bad):
        results = {}
        ref_vals = None
        cwd0 = os.getcwd()
        try:
            os.chdir(tdp)
            py_ref_vals = {
                fn.__name__: [str(fn(s)) for s in range(1, 15)]
                for fn in kernels.TESTS
            }
        finally:
            os.chdir(cwd0)

        out_path.parent.mkdir(parents=True, exist_ok=True)
        report = {
            "revision": _git_revision(),
            "platform": platform.platform(),
            "date": datetime.now(timezone.utc).isoformat(),
            "results": results,
        }

        def save_results():
            out_path.write_text(json.dumps(report, indent=2) + "\n")

        selected_langs = [spec for spec in langs if spec["name"] in selected_set]

        # Report missing tools up front before measurements begin.
        missing_tools = {}
        for spec in selected_langs:
            dummy = tdp / "_probe"
            primary_cmd = (
                spec["build"](dummy, dummy / f"Race.{spec['ext']}", dummy / "app")
                if spec["build"]
                else spec["run"](dummy, dummy / f"Race.{spec['ext']}", dummy / "app")
            )
            if not bench_tools.tool_available(primary_cmd[0]):
                missing_tools[spec["name"]] = primary_cmd[0]
        if missing_tools:
            for lname, tool in missing_tools.items():
                print(f"[SKIP    ] {lname}: missing tool `{tool}`", flush=True)

        print("=== 20-Language + Blood + Luma-Selfhost Benchmark (Compute, Build, Check, Fix Loop) ===", flush=True)

        for spec in selected_langs:
            name = spec["name"]
            if name in missing_tools:
                results[name] = {
                    "name": name,
                    "compiled": spec["compiled"],
                    "kernels": {},
                    "verified": False,
                    "skipped": f"missing {missing_tools[name]}",
                }
                failed = True
                save_results()
                continue
            ldir = tdp / name.replace("+", "p").replace(".", "_")
            ldir.mkdir(parents=True, exist_ok=True)
            (ldir / "chk").mkdir(exist_ok=True)
            env = spec.get("env")

            if name == "Blood":
                (ldir / "package.blood").write_text('Package {\n    name: "race"\n    version: "0.1.0"\n    entry: "race.main"\n}\n')
                src = ldir / "main.blood"
                tdir = ldir / "tiny_pkg"
                tdir.mkdir(exist_ok=True)
                (tdir / "package.blood").write_text('Package {\n    name: "tiny"\n    version: "0.1.0"\n    entry: "tiny.main"\n}\n')
                tiny_src = tdir / "main.blood"
            else:
                src = ldir / f"Race.{spec['ext']}"
                tiny_src = ldir / f"Tiny.{spec['ext']}"
            bin_path = ldir / "app"
            tiny_bin = ldir / "tiny_app"
            src.write_text(spec["src"])
            tiny_src.write_text(spec["tiny"])
            if name == "Java":
                tiny_src.write_text(spec["tiny"].replace("class Race", "class Tiny"))

            entry = {"name": name, "compiled": spec["compiled"], "kernels": {}, "verified": False}
            print(f"[{name:<8}] running...", flush=True)

            # 1. Build & binary size
            if spec["build"]:
                slow_comp = name in ("Zig", "Rust", "Swift", "Blood", "Nim")
                reps_b = 2 if slow_comp else 5
                warm_b = 0 if slow_comp else 1
                try:
                    bcwd = ldir if name == "Blood" else None
                    # For Nim, clean nimcache before timed build to measure real cold build!
                    if name == "Nim":
                        b_ts = []
                        for bi in range(2):
                            nc = ldir / "nc"
                            if nc.exists():
                                shutil.rmtree(nc)
                            t0 = time.perf_counter()
                            subprocess.run(spec["build"](ldir, src, bin_path), check=True, capture_output=True, timeout=120)
                            b_ts.append((time.perf_counter() - t0) * 1000.0)
                        b_ms = statistics.median(b_ts)
                    else:
                        b_ms = b17.measure_cmd(spec["build"](ldir, src, bin_path), reps=reps_b, warm=warm_b, cwd=bcwd, timeout=120, env=env)
                    entry["build_ms"] = round(b_ms, 2)
                    entry["bin_bytes"] = (ldir / "Race.class").stat().st_size if name == "Java" else bin_path.stat().st_size
                    if name == "Java":
                        subprocess.run(["javac", "-d", str(ldir), str(tiny_src)], check=True, timeout=30)
                    elif name == "Blood":
                        subprocess.run(spec["build"](tdir, tiny_src, tiny_bin), cwd=tdir, env=env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
                    else:
                        subprocess.run(spec["build"](ldir, tiny_src, tiny_bin), check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
                except Exception as e:
                    print(f"  BUILD ERR {name}: {e}", flush=True)
                    entry["error"] = f"build: {e}"
                    results[name] = entry
                    failed = True
                    save_results()
                    continue
            else:
                entry["build_ms"] = None
                entry["bin_bytes"] = None

            # 2. Startup
            try:
                if name == "Java":
                    t_cmd = ["java", "-cp", str(ldir), "Tiny"]
                elif spec["compiled"]:
                    t_cmd = [str(tiny_bin)]
                else:
                    t_cmd = [c.replace(str(src), str(tiny_src)) for c in spec["run"](ldir, src, bin_path) if c not in ("4", "3", "2")]
                entry["startup_ms"] = round(b17.measure_cmd(t_cmd, reps=9, warm=2, timeout=15), 2)
            except Exception as e:
                print(f"  STARTUP ERR {name}: {e}", flush=True)
                entry["startup_ms"] = None
                failed = True

            # 3. Check & Bug-Fix Loop
            try:
                chk_cmd = spec["check"](ldir, src)
                ccwd = ldir if name == "Blood" else None
                slow_chk = name in ("Rust", "Swift", "Java", "Go", "Deno", "Blood", "Nim")
                entry["check_ms"] = round(b17.measure_cmd(chk_cmd, reps=4 if slow_chk else 9, warm=1 if slow_chk else 2, cwd=ccwd, timeout=45, env=env), 2)
                bad_text = make_bad(spec["src"], spec["kind"])
                good_text = spec["src"]
                cycles = 3 if slow_chk else 8
                cyc_times = []
                for c_i in range(cycles + 1):
                    t0 = time.perf_counter()
                    src.write_text(bad_text)
                    pb = subprocess.run(chk_cmd, capture_output=True, text=True, cwd=ccwd, timeout=45, env=env)
                    src.write_text(good_text)
                    pg = subprocess.run(chk_cmd, capture_output=True, text=True, cwd=ccwd, timeout=45, env=env)
                    dt = (time.perf_counter() - t0) * 1000.0
                    if pb.returncode == 0:
                        raise RuntimeError(f"bad edit was accepted by checker for {name}")
                    if pg.returncode != 0:
                        raise RuntimeError(f"fix check failed: {pg.stderr[:200]}")
                    if c_i >= 1:
                        cyc_times.append(dt)
                entry["fix_cycle_ms"] = round(statistics.median(cyc_times), 2)
            except Exception as e:
                print(f"  CHECK ERR {name}: {e}", flush=True)
                entry["check_ms"] = None
                entry["fix_cycle_ms"] = None
                failed = True
                src.write_text(spec["src"])

            if name == "Luma":
                try:
                    lsp_med, _ = b17.measure_luma_lsp_loop(spec["src"], make_bad(spec["src"], "lm"), str(src), cycles=10)
                    entry["lsp_fix_cycle_ms"] = round(lsp_med, 3)
                except Exception as e:
                    print(f"  LSP ERR: {e}", flush=True)
                    failed = True

            # 4. Runtime 11 kernels
            t_map, v_map, r_err = b17.run_race_stream(
                spec["run"](ldir, src, bin_path), cwd=tdp, warm=spec["warm"], samples=spec["samples"],
                timeout_total=90 if not spec["compiled"] else 45,
            )
            if r_err:
                print(f"  RUN ERR {name}: {r_err}", flush=True)
                entry["error"] = f"run: {r_err}"
                failed = True
                if not t_map:
                    results[name] = entry
                    save_results()
                    continue
            if name == "C" and r_err is None and v_map and len(v_map) == len(KERNEL_NAMES):
                ref_vals = v_map

            expected_reps = spec["warm"] + spec["samples"]
            active_ref = py_ref_vals
            all_ok = (r_err is None) and bool(v_map)
            for k in KERNEL_NAMES:
                if t_map and k in t_map:
                    entry["kernels"][k] = round(t_map[k], 4)
                    if not v_map or k not in v_map or k not in active_ref or len(v_map[k]) < expected_reps:
                        all_ok = False
                    elif v_map[k][:expected_reps] != active_ref[k][:expected_reps]:
                        all_ok = False
                        print(f"  MISMATCH {name}/{k}: {v_map[k][:2]} != {active_ref[k][:2]}", flush=True)
                    elif ref_vals and k in ref_vals:
                        n_cmp = min(len(v_map[k]), len(ref_vals[k]))
                        if v_map[k][:n_cmp] != ref_vals[k][:n_cmp]:
                            all_ok = False
                            print(f"  C-REF MISMATCH {name}/{k}: {v_map[k][:2]} != {ref_vals[k][:2]}", flush=True)
                else:
                    all_ok = False
                    entry["kernels"][k] = None
            entry["verified"] = all_ok
            if not all_ok:
                failed = True
            tot = sum(v for v in entry["kernels"].values() if v is not None)
            print(f"  -> sum11={tot:8.2f}ms  build={entry['build_ms']}ms  check={entry['check_ms']}ms  fix={entry['fix_cycle_ms']}ms  ok={all_ok}", flush=True)
            results[name] = entry
            save_results()

        # Cross-check Luma & Blood against C ref_vals when both succeeded (already verified vs Python ref)
        for pre in ("Luma", "Blood"):
            if ref_vals and pre in results and not results[pre].get("error") and not results[pre].get("skipped"):
                bpath = tdp / pre / "app"
                if bpath.is_file():
                    _, pv, perr = b17.run_race_stream([str(bpath)], cwd=tdp, warm=5, samples=9, timeout_total=30)
                    if perr is not None or not pv:
                        results[pre]["verified"] = False
                        if perr is not None:
                            print(f"  POST-VERIFY ERR {pre}: {perr}", flush=True)
                            results[pre]["error"] = f"post-verify: {perr}"
                        failed = True
                    else:
                        results[pre]["verified"] = results[pre]["verified"] and all(
                            k in pv and k in ref_vals and pv[k] == ref_vals[k] for k in KERNEL_NAMES
                        )
                        if not results[pre]["verified"]:
                            failed = True
                            for k in KERNEL_NAMES:
                                if k not in pv or pv[k] != ref_vals[k]:
                                    print(f"  POST-VERIFY MISMATCH {pre}/{k}: {pv.get(k, [])[:2]} != {ref_vals[k][:2]}")

        # Benchmark Luma Selfhost Native ARM64 Compiler (ALL 11 kernels!)
        if "Luma-Selfhost" in selected_set:
            print("[Luma-SH ] running native ARM64 selfhost compiler benchmark (11 kernels)...", flush=True)
            if not bench_tools.tool_available(SELFHOST):
                print(f"[SKIP    ] Luma-Selfhost: missing tool `{SELFHOST}`", flush=True)
                results["Luma-Selfhost"] = {
                    "name": "Luma-Selfhost",
                    "compiled": True,
                    "kernels": {},
                    "verified": False,
                    "skipped": f"missing {SELFHOST}",
                }
                failed = True
            else:
                try:
                    sh_res = run_selfhost_bench(tdp, py_ref_vals)
                    results["Luma-Selfhost"] = sh_res
                    if not sh_res.get("verified"):
                        failed = True
                    sh_tot = sum(v for v in sh_res["kernels"].values() if v is not None)
                    print(f"  -> selfhost build={sh_res['build_ms']}ms  check={sh_res['check_ms']}ms  fix={sh_res['fix_cycle_ms']}ms  batch_fix={sh_res['batch_fix_cycle_ms']}ms  sum11={sh_tot:.2f}ms  ok={sh_res['verified']}", flush=True)
                except Exception as e:
                    print(f"  SELFHOST ERR: {e}", flush=True)
                    results["Luma-Selfhost"] = {
                        "name": "Luma-Selfhost",
                        "compiled": True,
                        "kernels": {},
                        "verified": False,
                        "error": str(e),
                    }
                    failed = True

        save_results()
        print(f"\nSaved compute+dev results to {out_path}")

        # Print ranked summary (including Luma-Selfhost across all 11 kernels!)
        print("\n=== 20-LANGUAGE + LUMA-SELFHOST RUNTIME RANKING (sum of 11 kernels, ms) ===")
        ranked = sorted(
            results.values(),
            key=lambda x: (len([v for v in x["kernels"].values() if v is not None]) < 11,
                           sum(v for v in x["kernels"].values() if v is not None) if x["kernels"] else 1e18)
        )
        for idx, r in enumerate(ranked, 1):
            tot = sum(v for v in r["kernels"].values() if v is not None)
            print(f"{idx:2d}. {r['name']:<14}  total={tot:9.3f} ms  build={str(r.get('build_ms')):>8} ms  check={str(r.get('check_ms')):>7} ms  fix={str(r.get('fix_cycle_ms')):>7} ms  ok={r['verified']}")

    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
