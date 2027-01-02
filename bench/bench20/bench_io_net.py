#!/usr/bin/env python3
"""
20-Language Benchmark Suite: READFILE, WRITEFILE, NETWORK (TCP Echo), and Fixed HTTP Reply (Keep-Alive).
Includes Luma, Blood (https://github.com/anomalyco/blood), C, C++, Rust, Zig, Nim, OCaml, Go, Swift, Java,
Bun, Node.js, Deno, LuaJIT, PHP 8.5 JIT, Lua 5.5, Ruby 4.0 YJIT, Python 3.15, and Perl 5.34.
Note: in HTTP mode each server reads 35 request bytes and writes a fixed 100-byte reply without parsing HTTP.
"""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
import platform
import select
import shutil
import signal
import socket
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
RUSTC = bench_tools.tool_name("rustc")
ZIG = bench_tools.tool_name("zig")
NIM = bench_tools.tool_name("nim")
OCAMLOPT = bench_tools.tool_name("ocamlopt")
GO = bench_tools.tool_name("go")
BUN = bench_tools.tool_name("bun")
NODE = bench_tools.tool_name("node")
DENO = bench_tools.tool_name("deno")
LUAJIT = bench_tools.tool_name("luajit")
PHP = bench_tools.tool_name("php")
LUA = bench_tools.tool_name("lua")
RUBY = bench_tools.tool_name("ruby")
PYTHON = bench_tools.tool_name("python3")
PERL = bench_tools.tool_name("perl")

IO_SIZE = 4096
IO_COUNT = 1000
NET_COUNT = 5000

# Single compiled C TCP_NODELAY benchmark client used identically for ALL 20 language servers!
C_CLIENT_SRC = r"""
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
    int port = atoi(argv[1]);
    int count = atoi(argv[2]);
    int is_tcp = strcmp(argv[3], "tcp") == 0;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 1;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) return 2;

    const char *req = is_tcp ? "PING" : "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
    const char *exp = is_tcp
        ? "PING"
        : "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
    size_t qlen = strlen(req);
    size_t elen = strlen(exp);
    char buf[256];

    double t0 = now_ms();
    for (int i = 0; i < count; i++) {
        size_t sent = 0;
        while (sent < qlen) {
            ssize_t n = write(fd, req + sent, qlen - sent);
            if (n <= 0) return 3;
            sent += (size_t)n;
        }
        size_t got = 0;
        while (got < elen) {
            ssize_t n = read(fd, buf + got, elen - got);
            if (n <= 0) return 4;
            got += (size_t)n;
        }
        if (memcmp(buf, exp, elen) != 0) return 5;
    }
    double dt = now_ms() - t0;
    close(fd);
    printf("%.3f\n", dt);
    return 0;
}
"""

# ---------------------------------------------------------------------------
# READFILE & WRITEFILE benchmark sources (all 20 languages!)
# CLI: <bin> <read|write> <count>
# Prints "ready", waits for "go\n" on stdin, executes <count> ops on 4096B file, prints checksum.
# Expected checksum:
#   read:  count * (4096 + 65 + 65 + 65) = count * 4291
#   write: count * 4096
# ---------------------------------------------------------------------------

IO_SOURCES = {
    "Luma-Selfhost": r"""function parseI(s: str): i64 {
    let v: i64 = 0;
    const n = s.len() as i64;
    for (let i: i64 = 0; i < n; i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}
function main() {
    const mode = os.argStr(1);
    const count = parseI(os.argStr(2));
    let buf: u8[4096] = [65; 4096];
    let total: i64 = 0;
    println("ready");
    const _ = fs.readLine();
    if (mode == "read") {
        for (let i: i64 = 0; i < count; i = i + 1) {
            const n = fs.readBytes("in.dat", buf);
            total = total + n + (buf[0] as i64) + (buf[2048] as i64) + (buf[4095] as i64);
        }
    } else {
        for (let i: i64 = 0; i < count; i = i + 1) {
            total = total + fs.writeBytes("out.dat", buf, 4096);
        }
    }
    println(total);
}
""",
    "Luma": r"""import * as fs from "fs";
import * as os from "os";
function parseI(s: str): i64 {
    try { return i64.parse(s)?; } catch (e) { panic(e); }
    return 0;
}
function main() {
    const mode = os.argStr(1);
    const count = parseI(os.argStr(2));
    let buf: u8[4096] = [65; 4096];
    let total: i64 = 0;
    println("ready");
    const _ = fs.readLine() ?? "";
    if (mode == "read") {
        for (const i of 0..count) {
            const n = fs.readBytes("in.dat", buf);
            total += n + (buf[0] as i64) + (buf[2048] as i64) + (buf[4095] as i64);
        }
    } else {
        for (const i of 0..count) {
            total += fs.writeBytes("out.dat", buf, 4096);
        }
    }
    println(total);
}
""",
    "Blood": r"""namespace io_bench

pub fn main() needs { std.sys.Host } fails { std.sys.IoError, std.Malformed, std.Overflow } {
    let args = std.os.args()
    let mode = args[0]
    let count = std.num.parse_i64(args[1])?
    let payload: Vec<u8> = Vec.filled<u8>(4096u64, 65u8)
    let buf: std.bytes.Bytes = std.bytes.Bytes.with_capacity(4096u64)
    let total: i64 = 0
    std.sys.Stdio.write_out(b"ready\n")?
    let line: std.bytes.Bytes = std.bytes.Bytes.new()
    let _ = std.sys.Stdio.read_in(mut line)?
    if mode == "read" {
        let i: i64 = 0
        while i < count {
            buf.clear()
            std.sys.Fs.read_into("in.dat", mut buf)?
            let v = buf.view_of()
            total = total + v.len().to_i64() + v[0u64].to_i64() + v[2048u64].to_i64() + v[4095u64].to_i64()
            i = i + 1
        }
    } else {
        let i: i64 = 0
        while i < count {
            let fd = std.sys.Fs.open("out.dat", std.sys.OpenHow.Truncate)?
            defer { let _ = (try std.sys.Fs.close(move fd)).ok(); }
            std.sys.Fs.write_all(fd, payload.view_of())?
            total = total + 4096
            i = i + 1
        }
    }
    let out = "$total\n"
    std.sys.Stdio.write_out(std.bytes.of_str(out))?
}
""",
    "C": r"""#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
    int is_read = strcmp(argv[1], "read") == 0;
    int count = atoi(argv[2]);
    unsigned char buf[4096];
    memset(buf, 65, 4096);
    puts("ready"); fflush(stdout);
    char line[16]; if (!fgets(line, sizeof line, stdin)) return 1;
    int64_t total = 0;
    if (is_read) {
        for (int i = 0; i < count; i++) {
            int fd = open("in.dat", O_RDONLY);
            ssize_t n = read(fd, buf, 4096);
            close(fd);
            total += n + buf[0] + buf[2048] + buf[4095];
        }
    } else {
        for (int i = 0; i < count; i++) {
            int fd = open("out.dat", O_WRONLY | O_CREAT | O_TRUNC, 0644);
            ssize_t n = write(fd, buf, 4096);
            close(fd);
            total += n;
        }
    }
    printf("%lld\n", (long long)total);
    return 0;
}
""",
    "C++": r"""#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>
int main(int argc, char **argv) {
    bool is_read = std::strcmp(argv[1], "read") == 0;
    int count = std::atoi(argv[2]);
    unsigned char buf[4096];
    std::memset(buf, 65, 4096);
    std::puts("ready"); std::fflush(stdout);
    char line[16]; if (!std::fgets(line, sizeof line, stdin)) return 1;
    int64_t total = 0;
    if (is_read) {
        for (int i = 0; i < count; i++) {
            int fd = open("in.dat", O_RDONLY);
            ssize_t n = read(fd, buf, 4096);
            close(fd);
            total += n + buf[0] + buf[2048] + buf[4095];
        }
    } else {
        for (int i = 0; i < count; i++) {
            int fd = open("out.dat", O_WRONLY | O_CREAT | O_TRUNC, 0644);
            ssize_t n = write(fd, buf, 4096);
            close(fd);
            total += n;
        }
    }
    std::printf("%lld\n", (long long)total);
    return 0;
}
""",
    "Rust": r"""use std::fs::{File, OpenOptions};
use std::io::{self, Read, Write};
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let is_read = args[1] == "read";
    let count: i64 = args[2].parse().unwrap();
    let mut buf = [65u8; 4096];
    println!("ready"); io::stdout().flush().unwrap();
    let mut line = String::new(); io::stdin().read_line(&mut line).unwrap();
    let mut total: i64 = 0;
    if is_read {
        for _ in 0..count {
            let mut f = File::open("in.dat").unwrap();
            let n = f.read(&mut buf).unwrap();
            total += n as i64 + buf[0] as i64 + buf[2048] as i64 + buf[4095] as i64;
        }
    } else {
        for _ in 0..count {
            let mut f = OpenOptions::new().write(true).create(true).truncate(true).open("out.dat").unwrap();
            f.write_all(&buf).unwrap();
            total += 4096;
        }
    }
    println!("{}", total);
}
""",
    "Zig": r"""extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn read(fd: c_int, buf: *anyopaque, count: usize) isize;
extern "c" fn write(fd: c_int, buf: *const anyopaque, count: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn fflush(s: ?*anyopaque) c_int;
extern "c" fn atoi(s: [*:0]const u8) c_int;

pub export fn main(argc: c_int, argv: [*][*:0]u8) c_int {
    _ = argc;
    const is_read = argv[1][0] == 'r';
    const count: i64 = @intCast(atoi(argv[2]));
    var buf: [4096]u8 = @splat(65);
    _ = printf("ready\n"); _ = fflush(null);
    var lb: [16]u8 = undefined;
    _ = read(0, &lb, 16);
    var total: i64 = 0;
    var i: i64 = 0;
    if (is_read) {
        while (i < count) : (i += 1) {
            const fd = open("in.dat", 0);
            const n = read(fd, &buf, 4096);
            _ = close(fd);
            total += @as(i64, @intCast(n)) + buf[0] + buf[2048] + buf[4095];
        }
    } else {
        while (i < count) : (i += 1) {
            const fd = open("out.dat", 0x601, @as(c_int, 0o644));
            const n = write(fd, &buf, 4096);
            _ = close(fd);
            total += @intCast(n);
        }
    }
    _ = printf("%lld\n", @as(c_longlong, total));
    return 0;
}
""",
    "Nim": r"""import std/[os, strutils, posix]
let isRead = paramStr(1) == "read"
let count = parseInt(paramStr(2))
var buf: array[4096, uint8]
for i in 0 ..< 4096: buf[i] = 65
echo "ready"; flushFile(stdout)
discard stdin.readLine()
var total: int64 = 0
if isRead:
  for i in 0 ..< count:
    let fd = open("in.dat", O_RDONLY)
    let n = read(fd, addr buf[0], 4096)
    discard close(fd)
    total += int64(n) + int64(buf[0]) + int64(buf[2048]) + int64(buf[4095])
else:
  for i in 0 ..< count:
    let fd = open("out.dat", O_WRONLY or O_CREAT or O_TRUNC, 0o644)
    let n = write(fd, addr buf[0], 4096)
    discard close(fd)
    total += int64(n)
echo total
""",
    "OCaml": r"""let () =
  let is_read = Sys.argv.(1) = "read" in
  let count = int_of_string Sys.argv.(2) in
  let buf = Bytes.make 4096 'A' in
  Printf.printf "ready\n%!";
  ignore (input_line stdin);
  let total = ref 0 in
  if is_read then begin
    for _ = 1 to count do
      let fd = Unix.openfile "in.dat" [Unix.O_RDONLY] 0 in
      let n = Unix.read fd buf 0 4096 in
      Unix.close fd;
      total := !total + n + Char.code (Bytes.unsafe_get buf 0) + Char.code (Bytes.unsafe_get buf 2048) + Char.code (Bytes.unsafe_get buf 4095)
    done
  end else begin
    for _ = 1 to count do
      let fd = Unix.openfile "out.dat" [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o644 in
      let n = Unix.write fd buf 0 4096 in
      Unix.close fd;
      total := !total + n
    done
  end;
  Printf.printf "%d\n" !total
""",
    "Go": r"""package main
import ("bufio"; "fmt"; "os"; "strconv"; "syscall")
func main() {
    isRead := os.Args[1] == "read"
    count, _ := strconv.Atoi(os.Args[2])
    buf := make([]byte, 4096)
    for i := range buf { buf[i] = 65 }
    fmt.Println("ready")
    bufio.NewReader(os.Stdin).ReadString('\n')
    var total int64 = 0
    if isRead {
        for i := 0; i < count; i++ {
            fd, _ := syscall.Open("in.dat", syscall.O_RDONLY, 0)
            n, _ := syscall.Read(fd, buf)
            syscall.Close(fd)
            total += int64(n) + int64(buf[0]) + int64(buf[2048]) + int64(buf[4095])
        }
    } else {
        for i := 0; i < count; i++ {
            fd, _ := syscall.Open("out.dat", syscall.O_WRONLY|syscall.O_CREAT|syscall.O_TRUNC, 0644)
            n, _ := syscall.Write(fd, buf)
            syscall.Close(fd)
            total += int64(n)
        }
    }
    fmt.Println(total)
}
""",
    "Swift": r"""import Darwin
let isRead = CommandLine.arguments[1] == "read"
let count = Int(CommandLine.arguments[2])!
var buf = [UInt8](repeating: 65, count: 4096)
print("ready"); fflush(stdout)
_ = readLine()
var total: Int64 = 0
if isRead {
    for _ in 0..<count {
        let fd = open("in.dat", O_RDONLY)
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, 4096) }
        close(fd)
        total += Int64(n) + Int64(buf[0]) + Int64(buf[2048]) + Int64(buf[4095])
    }
} else {
    for _ in 0..<count {
        let fd = open("out.dat", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        let n = buf.withUnsafeBytes { write(fd, $0.baseAddress, 4096) }
        close(fd)
        total += Int64(n)
    }
}
print(total)
""",
    "Java": r"""import java.io.*;
import java.nio.file.*;
public class IoBench {
    public static void main(String[] args) throws Exception {
        boolean isRead = args[0].equals("read");
        int count = Integer.parseInt(args[1]);
        byte[] buf = new byte[4096];
        java.util.Arrays.fill(buf, (byte)65);
        System.out.println("ready"); System.out.flush();
        new BufferedReader(new InputStreamReader(System.in)).readLine();
        long total = 0;
        if (isRead) {
            for (int i = 0; i < count; i++) {
                try (FileInputStream fis = new FileInputStream("in.dat")) {
                    int n = fis.read(buf);
                    total += n + (buf[0] & 255) + (buf[2048] & 255) + (buf[4095] & 255);
                }
            }
        } else {
            for (int i = 0; i < count; i++) {
                try (FileOutputStream fos = new FileOutputStream("out.dat")) {
                    fos.write(buf);
                    total += 4096;
                }
            }
        }
        System.out.println(total);
    }
}
""",
    "Bun": r"""const fs = require("node:fs");
const isRead = process.argv[2] === "read";
const count = parseInt(process.argv[3], 10);
const buf = Buffer.alloc(4096, 65);
fs.writeSync(1, "ready\n");
fs.readSync(0, Buffer.alloc(16), 0, 16, null);
let total = 0;
if (isRead) {
    for (let i = 0; i < count; i++) {
        const fd = fs.openSync("in.dat", "r");
        const n = fs.readSync(fd, buf, 0, 4096, 0);
        fs.closeSync(fd);
        total += n + buf[0] + buf[2048] + buf[4095];
    }
} else {
    for (let i = 0; i < count; i++) {
        const fd = fs.openSync("out.dat", "w");
        const n = fs.writeSync(fd, buf, 0, 4096);
        fs.closeSync(fd);
        total += n;
    }
}
fs.writeSync(1, total + "\n");
""",
    "Node.js": None,  # same as Bun
    "Deno": r"""import fs from "node:fs";
import process from "node:process";
const isRead = process.argv[2] === "read";
const count = parseInt(process.argv[3], 10);
const buf = new Uint8Array(4096).fill(65);
fs.writeSync(1, "ready\n");
fs.readSync(0, new Uint8Array(16), 0, 16, null);
let total = 0;
if (isRead) {
    for (let i = 0; i < count; i++) {
        const fd = fs.openSync("in.dat", "r");
        const n = fs.readSync(fd, buf, 0, 4096, 0);
        fs.closeSync(fd);
        total += n + buf[0] + buf[2048] + buf[4095];
    }
} else {
    for (let i = 0; i < count; i++) {
        const fd = fs.openSync("out.dat", "w");
        const n = fs.writeSync(fd, buf, 0, 4096);
        fs.closeSync(fd);
        total += n;
    }
}
fs.writeSync(1, total + "\n");
""",
    "LuaJIT": r"""local ffi = require("ffi")
ffi.cdef[[
int open(const char *path, int oflag, ...);
long read(int fd, void *buf, size_t n);
long write(int fd, const void *buf, size_t n);
int close(int fd);
]]
local C = ffi.C
local isRead = arg[1] == "read"
local count = tonumber(arg[2])
local buf = ffi.new("uint8_t[4096]")
ffi.fill(buf, 4096, 65)
io.write("ready\n"); io.flush()
io.read("*l")
local total = 0
if isRead then
    for i = 1, count do
        local fd = C.open("in.dat", 0)
        local n = tonumber(C.read(fd, buf, 4096))
        C.close(fd)
        total = total + n + buf[0] + buf[2048] + buf[4095]
    end
else
    for i = 1, count do
        local fd = C.open("out.dat", 0x601, ffi.new("int", 420))
        local n = tonumber(C.write(fd, buf, 4096))
        C.close(fd)
        total = total + n
    end
end
io.write(string.format("%.0f\n", total))
""",
    "PHP": r"""<?php
$isRead = $argv[1] === "read";
$count = (int)$argv[2];
$payload = str_repeat("A", 4096);
echo "ready\n"; flush();
fgets(STDIN);
$total = 0;
if ($isRead) {
    for ($i = 0; $i < $count; $i++) {
        $d = file_get_contents("in.dat");
        $total += strlen($d) + ord($d[0]) + ord($d[2048]) + ord($d[4095]);
    }
} else {
    for ($i = 0; $i < $count; $i++) {
        $total += file_put_contents("out.dat", $payload);
    }
}
echo $total . "\n";
""",
    "Lua": r"""local sbyte = string.byte
local isRead = arg[1] == "read"
local count = tonumber(arg[2])
local payload = string.rep("A", 4096)
io.write("ready\n"); io.flush()
io.read("*l")
local total = 0
if isRead then
    for i = 1, count do
        local f = io.open("in.dat", "rb")
        local d = f:read("*a")
        f:close()
        total = total + #d + sbyte(d, 1) + sbyte(d, 2049) + sbyte(d, 4096)
    end
else
    for i = 1, count do
        local f = assert(io.open("out.dat", "wb"))
        assert(f:write(payload))
        f:close()
        total = total + 4096
    end
end
io.write(total, "\n")
""",
    "Ruby": r"""$stdout.sync = true
is_read = ARGV[0] == "read"
count = ARGV[1].to_i
payload = "A" * 4096
puts "ready"
$stdin.gets
total = 0
if is_read
  count.times do
    d = File.binread("in.dat")
    total += d.bytesize + d.getbyte(0) + d.getbyte(2048) + d.getbyte(4095)
  end
else
  count.times do
    total += File.binwrite("out.dat", payload)
  end
end
puts total
""",
    "Python3": r"""import os, sys
is_read = sys.argv[1] == "read"
count = int(sys.argv[2])
payload = b"A" * 4096
print("ready", flush=True)
sys.stdin.readline()
total = 0
if is_read:
    for _ in range(count):
        fd = os.open("in.dat", os.O_RDONLY)
        d = os.read(fd, 4096)
        os.close(fd)
        total += len(d) + d[0] + d[2048] + d[4095]
else:
    for _ in range(count):
        fd = os.open("out.dat", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
        total += os.write(fd, payload)
        os.close(fd)
print(total)
""",
    "Perl": r"""use strict; use warnings; $| = 1;
my $is_read = $ARGV[0] eq "read";
my $count = int($ARGV[1]);
my $payload = "A" x 4096;
print "ready\n";
my $go = <STDIN>;
my $total = 0;
if ($is_read) {
    for (1..$count) {
        open my $fh, '<:raw', 'in.dat' or die $!;
        my $buf; my $n = sysread($fh, $buf, 4096);
        close $fh;
        $total += $n + ord(substr($buf,0,1)) + ord(substr($buf,2048,1)) + ord(substr($buf,4095,1));
    }
} else {
    for (1..$count) {
        open my $fh, '>:raw', 'out.dat' or die $!;
        $total += syswrite($fh, $payload, 4096);
        close $fh;
    }
}
print "$total\n";
""",
}
IO_SOURCES["Node.js"] = IO_SOURCES["Bun"]

# ---------------------------------------------------------------------------
# NETWORK (TCP Echo) & Fixed HTTP Reply (Keep-Alive) sources (all 20 languages!)
# CLI: <bin> <port> <count> <tcp|http>
# Prints "ready\n", accepts 1 client, serves <count> keep-alive exchanges
# (4-byte echo in tcp mode, or fixed 100-byte HTTP reply after 35 bytes without
# parsing HTTP in http mode), then closes cleanly.
# ---------------------------------------------------------------------------

NET_SOURCES = {
    "Luma": r"""import * as net from "net";
import * as os from "os";
function parseI(s: str): i64 {
    try { return i64.parse(s)?; } catch (e) { panic(e); }
    return 0;
}
function main() {
    const port = parseI(os.argStr(1));
    const count = parseI(os.argStr(2));
    const isTcp = os.argStr(3) == "tcp";
    const srv = net.tcpListen("127.0.0.1", port);
    assert(srv >= 0);
    println("ready");
    const fd = net.tcpAccept(srv);
    net.close(srv);
    assert(fd >= 0);
    let rx: u8[64] = [0; 64];
    let rx1: u8[1] = [0; 1];
    let rx4: u8[4] = [0; 4];
    let rx35: u8[35] = [0; 35];
    const respStr = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
    let resp: u8[100] = [0; 100];
    for (let k = 0; k < 100; k++) { resp[k] = respStr[k]; }
    if (isTcp) {
        for (let i = 0; i < count; i++) {
            let g = net.recvBytes(fd, rx4);
            if (g <= 0) { panic("eof"); }
            while (g < 4) {
                const n = net.recvBytes(fd, rx1);
                if (n <= 0) { panic("eof"); }
                rx4[g] = rx1[0];
                g += 1;
            }
            net.sendBytes(fd, rx4, 4);
        }
    } else {
        for (let i = 0; i < count; i++) {
            let g = net.recvBytes(fd, rx35);
            if (g <= 0) { panic("eof"); }
            while (g < 35) {
                const n = net.recvBytes(fd, rx1);
                if (n <= 0) { panic("eof"); }
                g += n;
            }
            net.sendBytes(fd, resp, 100);
        }
    }
    net.recvBytes(fd, rx);
    net.close(fd);
}
""",
    "Luma-Selfhost": r"""function parseI(s: str): i64 {
    let v: i64 = 0;
    const n = s.len() as i64;
    for (let i: i64 = 0; i < n; i = i + 1) {
        v = v * 10 + ((s[i] as i64) - 48);
    }
    return v;
}
function main() {
    const port = parseI(os.argStr(1));
    const count = parseI(os.argStr(2));
    const mode = os.argStr(3);
    const srv = net.tcpListen("127.0.0.1", port);
    println("ready");
    const fd = net.tcpAccept(srv);
    net.close(srv);
    let rx1: u8[1] = [0; 1];
    let rx4: u8[4] = [0; 4];
    let rx35: u8[35] = [0; 35];
    const respStr = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
    let resp: u8[100] = [0; 100];
    for (let k: i64 = 0; k < 100; k = k + 1) { resp[k] = respStr[k]; }
    if (mode == "tcp") {
        for (let i: i64 = 0; i < count; i = i + 1) {
            let g = net.recvBytes(fd, rx4);
            if (g <= 0) { os.exit(2); }
            while (g < 4) {
                const n = net.recvBytes(fd, rx1);
                if (n <= 0) { os.exit(2); }
                rx4[g] = rx1[0];
                g = g + 1;
            }
            net.sendBytes(fd, rx4, 4);
        }
    } else {
        for (let i: i64 = 0; i < count; i = i + 1) {
            let g = net.recvBytes(fd, rx35);
            if (g <= 0) { os.exit(2); }
            while (g < 35) {
                const n = net.recvBytes(fd, rx1);
                if (n <= 0) { os.exit(2); }
                g = g + n;
            }
            net.sendBytes(fd, resp, 100);
        }
    }
    net.recvBytes(fd, rx4);
    net.close(fd);
}
""",
    "Blood": r"""namespace net_bench

priv fn recv_exact(fd: std.os.Fd, need: u64, mut buf: std.bytes.Bytes) needs { std.sys.Net } fails { std.sys.IoError } {
    buf.clear()
    while buf.len() < need {
        let n = std.sys.Net.recv_upto(fd, mut buf, need - buf.len())?
        if n == 0u64 { break }
    }
}

pub fn main() needs { std.sys.Host } fails { std.sys.IoError, std.Malformed, std.Overflow } {
    let args = std.os.args()
    let port = std.num.parse_u64(args[0])?.to_u16()
    let count = std.num.parse_i64(args[1])?
    let is_tcp = args[2] == "tcp"
    let srv = std.sys.Net.listen(std.sys.SocketAddr.localhost(port), std.sys.ListenOptions { backlog: 128 })?
    let fd = {
        defer { let _ = (try std.sys.Net.close(move srv)).ok(); }
        std.sys.Stdio.write_out(b"ready\n")?
        std.sys.Net.accept(srv)?
    }
    defer { let _ = (try std.sys.Net.close(move fd)).ok(); }
    let rx: std.bytes.Bytes = std.bytes.Bytes.with_capacity(256u64)
    let resp = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n"
    let i: i64 = 0
    if is_tcp {
        while i < count {
            recv_exact(fd, 4u64, mut rx)?
            std.sys.Net.send(fd, rx.view_of())?
            i = i + 1
        }
    } else {
        while i < count {
            recv_exact(fd, 35u64, mut rx)?
            std.sys.Net.send(fd, resp)?
            i = i + 1
        }
    }
    rx.clear()
    let _ = std.sys.Net.recv(fd, mut rx)?
}
""",
    "C": r"""#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
int main(int argc, char **argv) {
    int port = atoi(argv[1]), count = atoi(argv[2]), is_tcp = strcmp(argv[3], "tcp") == 0;
    int srv = socket(AF_INET, SOCK_STREAM, 0); int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    setsockopt(srv, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in sa = {0}; sa.sin_family = AF_INET; sa.sin_port = htons(port); sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(srv, (struct sockaddr*)&sa, sizeof(sa)) < 0 || listen(srv, 128) < 0) return 1;
    puts("ready"); fflush(stdout);
    int fd = accept(srv, NULL, NULL); close(srv);
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    if (is_tcp) {
        char buf[4];
        for (int i = 0; i < count; i++) {
            int g = 0; while (g < 4) { ssize_t n = read(fd, buf+g, 4-g); if (n<=0) return 2; g += n; }
            if (write(fd, buf, 4) != 4) return 3;
        }
    } else {
        const char *resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
        size_t rlen = strlen(resp); char buf[64];
        for (int i = 0; i < count; i++) {
            int rem = 35; while (rem > 0) { ssize_t n = read(fd, buf, rem); if (n<=0) return 2; rem -= n; }
            if (write(fd, resp, rlen) != (ssize_t)rlen) return 3;
        }
    }
    char eof; read(fd, &eof, 1); close(fd); return 0;
}
""",
    "C++": None,  # compiled with clang++
    "Rust": r"""use std::io::{Read, Write};
use std::net::TcpListener;
fn main() {
    let args: Vec<String> = std::env::args().collect();
    let port = &args[1];
    let count: usize = args[2].parse().unwrap();
    let is_tcp = args[3] == "tcp";
    let srv = TcpListener::bind(format!("127.0.0.1:{}", port)).unwrap();
    println!("ready"); std::io::stdout().flush().unwrap();
    let (mut s, _) = srv.accept().unwrap();
    drop(srv);
    s.set_nodelay(true).unwrap();
    if is_tcp {
        let mut buf = [0u8; 4];
        for _ in 0..count { s.read_exact(&mut buf).unwrap(); s.write_all(&buf).unwrap(); }
    } else {
        let resp = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
        let mut buf = [0u8; 35];
        for _ in 0..count { s.read_exact(&mut buf).unwrap(); s.write_all(resp).unwrap(); }
    }
    let mut eof = [0u8; 1]; let _ = s.read(&mut eof);
}
""",
    "Zig": r"""extern "c" fn socket(domain: c_int, stype: c_int, proto: c_int) c_int;
extern "c" fn setsockopt(fd: c_int, level: c_int, opt: c_int, val: *const anyopaque, len: u32) c_int;
extern "c" fn bind(fd: c_int, addr: *const anyopaque, len: u32) c_int;
extern "c" fn listen(fd: c_int, backlog: c_int) c_int;
extern "c" fn accept(fd: c_int, addr: ?*anyopaque, len: ?*u32) c_int;
extern "c" fn read(fd: c_int, buf: *anyopaque, count: usize) isize;
extern "c" fn write(fd: c_int, buf: *const anyopaque, count: usize) isize;
extern "c" fn close(fd: c_int) c_int;
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn fflush(s: ?*anyopaque) c_int;
extern "c" fn atoi(s: [*:0]const u8) c_int;

pub export fn main(argc: c_int, argv: [*][*:0]u8) c_int {
    _ = argc;
    const port: u16 = @intCast(atoi(argv[1]));
    const count: i32 = atoi(argv[2]);
    const is_tcp = argv[3][0] == 't';
    const srv = socket(2, 1, 0);
    const one: c_int = 1;
    _ = setsockopt(srv, 0xFFFF, 4, &one, 4);
    _ = setsockopt(srv, 6, 1, &one, 4);
    var sa: [16]u8 = @splat(0);
    sa[0] = 16; sa[1] = 2;
    sa[2] = @intCast(port >> 8); sa[3] = @intCast(port & 255);
    sa[4] = 127; sa[7] = 1;
    _ = bind(srv, &sa, 16);
    _ = listen(srv, 128);
    _ = printf("ready\n"); _ = fflush(null);
    const fd = accept(srv, null, null);
    _ = close(srv);
    _ = setsockopt(fd, 6, 1, &one, 4);
    const resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
    var buf: [64]u8 = undefined;
    var i: i32 = 0;
    if (is_tcp) {
        while (i < count) : (i += 1) {
            var g: usize = 0;
            while (g < 4) { const n = read(fd, &buf[g], 4 - g); if (n <= 0) return 2; g += @intCast(n); }
            _ = write(fd, &buf, 4);
        }
    } else {
        while (i < count) : (i += 1) {
            var g: usize = 0;
            while (g < 35) { const n = read(fd, &buf[g], 35 - g); if (n <= 0) return 2; g += @intCast(n); }
            _ = write(fd, resp.ptr, resp.len);
        }
    }
    _ = read(fd, &buf, 1);
    _ = close(fd);
    return 0;
}
""",
    "Nim": r"""import std/[os, strutils, net, nativesockets]
let port = Port(parseInt(paramStr(1)))
let count = parseInt(paramStr(2))
let isTcp = paramStr(3) == "tcp"
let srv = newSocket()
srv.setSockOpt(OptReuseAddr, true)
srv.bindAddr(port, "127.0.0.1")
srv.listen()
echo "ready"; flushFile(stdout)
var cli = newSocket()
srv.accept(cli)
srv.close()
cli.setSockOpt(OptNoDelay, true, level = 6)
let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n"
var buf: array[64, char]
if isTcp:
  for i in 0 ..< count:
    var g = 0
    while g < 4:
      let n = cli.recv(addr buf[g], 4 - g)
      if n <= 0: quit(2)
      g += n
    discard cli.send(addr buf[0], 4)
else:
  for i in 0 ..< count:
    var g = 0
    while g < 35:
      let n = cli.recv(addr buf[g], 35 - g)
      if n <= 0: quit(2)
      g += n
    discard cli.send(unsafeAddr resp[0], resp.len)
discard cli.recv(addr buf[0], 1)
cli.close()
""",
    "OCaml": r"""let () =
  let port = int_of_string Sys.argv.(1) in
  let count = int_of_string Sys.argv.(2) in
  let is_tcp = Sys.argv.(3) = "tcp" in
  let srv = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt srv Unix.SO_REUSEADDR true;
  Unix.bind srv (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
  Unix.listen srv 128;
  Printf.printf "ready\n%!";
  let (fd, _) = Unix.accept srv in
  Unix.close srv;
  Unix.setsockopt fd Unix.TCP_NODELAY true;
  let resp = Bytes.of_string "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n" in
  let rlen = Bytes.length resp in
  let buf = Bytes.create 64 in
  if is_tcp then begin
    for _ = 1 to count do
      let g = ref 0 in
      while !g < 4 do
        let n = Unix.read fd buf !g (4 - !g) in
        if n <= 0 then exit 2;
        g := !g + n
      done;
      ignore (Unix.write fd buf 0 4)
    done
  end else begin
    for _ = 1 to count do
      let g = ref 0 in
      while !g < 35 do
        let n = Unix.read fd buf !g (35 - !g) in
        if n <= 0 then exit 2;
        g := !g + n
      done;
      ignore (Unix.write fd resp 0 rlen)
    done
  end;
  ignore (Unix.read fd buf 0 1);
  Unix.close fd
""",
    "Go": r"""package main
import ("fmt"; "io"; "net"; "os"; "strconv")
func main() {
    port := os.Args[1]
    count, _ := strconv.Atoi(os.Args[2])
    isTcp := os.Args[3] == "tcp"
    ln, _ := net.Listen("tcp", "127.0.0.1:"+port)
    fmt.Println("ready")
    c, _ := ln.Accept()
    ln.Close()
    c.(*net.TCPConn).SetNoDelay(true)
    resp := []byte("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n")
    if isTcp {
        buf := make([]byte, 4)
        for i := 0; i < count; i++ {
            if _, err := io.ReadFull(c, buf); err != nil { os.Exit(2) }
            c.Write(buf)
        }
    } else {
        buf := make([]byte, 35)
        for i := 0; i < count; i++ {
            if _, err := io.ReadFull(c, buf); err != nil { os.Exit(2) }
            c.Write(resp)
        }
    }
    var eof [1]byte; c.Read(eof[:]); c.Close()
}
""",
    "Swift": r"""import Darwin
let port = UInt16(CommandLine.arguments[1])!
let count = Int(CommandLine.arguments[2])!
let isTcp = CommandLine.arguments[3] == "tcp"
let srv = socket(AF_INET, SOCK_STREAM, 0)
var one: Int32 = 1
setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
var sa = sockaddr_in()
sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
sa.sin_family = sa_family_t(AF_INET)
sa.sin_port = port.bigEndian
sa.sin_addr = in_addr(s_addr: UInt32(0x7f000001).bigEndian)
withUnsafePointer(to: &sa) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(srv, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
}
listen(srv, 128)
print("ready"); fflush(stdout)
let fd = accept(srv, nil, nil)
close(srv)
setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
let resp = Array("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n".utf8)
var buf = [UInt8](repeating: 0, count: 64)
if isTcp {
    for _ in 0..<count {
        var g = 0
        while g < 4 { let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + g, 4 - g) }; if n <= 0 { exit(2) }; g += n }
        _ = buf.withUnsafeBytes { write(fd, $0.baseAddress!, 4) }
    }
} else {
    for _ in 0..<count {
        var g = 0
        while g < 35 { let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + g, 35 - g) }; if n <= 0 { exit(2) }; g += n }
        _ = resp.withUnsafeBytes { write(fd, $0.baseAddress!, resp.count) }
    }
}
_ = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress!, 1) }
close(fd)
""",
    "Java": r"""import java.io.*;
import java.net.*;
public class NetBench {
    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        int count = Integer.parseInt(args[1]);
        boolean isTcp = args[2].equals("tcp");
        ServerSocket srv = new ServerSocket();
        srv.setReuseAddress(true);
        srv.bind(new InetSocketAddress("127.0.0.1", port));
        System.out.println("ready"); System.out.flush();
        Socket s = srv.accept(); srv.close();
        s.setTcpNoDelay(true);
        InputStream in = s.getInputStream();
        OutputStream out = s.getOutputStream();
        byte[] resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n".getBytes();
        if (isTcp) {
            byte[] buf = new byte[4];
            for (int i = 0; i < count; i++) {
                int g = 0; while (g < 4) { int n = in.read(buf, g, 4 - g); if (n <= 0) return; g += n; }
                out.write(buf);
            }
        } else {
            byte[] buf = new byte[35];
            for (int i = 0; i < count; i++) {
                int g = 0; while (g < 35) { int n = in.read(buf, g, 35 - g); if (n <= 0) return; g += n; }
                out.write(resp);
            }
        }
        in.read(); s.close();
    }
}
""",
    "Bun": r"""const net = require("node:net");
const port = parseInt(process.argv[2], 10);
const count = parseInt(process.argv[3], 10);
const isTcp = process.argv[4] === "tcp";
const need = isTcp ? 4 : 35;
const resp = Buffer.from("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n");
const srv = net.createServer((sock) => {
    sock.setNoDelay(true);
    srv.close();
    let done = 0;
    let buf = Buffer.alloc(0);
    sock.on("data", (chunk) => {
        buf = buf.length === 0 ? chunk : Buffer.concat([buf, chunk]);
        while (buf.length >= need && done < count) {
            const req = buf.subarray(0, need);
            buf = buf.subarray(need);
            sock.write(isTcp ? req : resp);
            done++;
        }
    });
    sock.on("end", () => { sock.end(); process.exit(0); });
    sock.on("close", () => { process.exit(0); });
});
srv.listen(port, "127.0.0.1", () => { process.stdout.write("ready\n"); });
""",
    "Node.js": None,  # same as Bun
    "Deno": r"""import net from "node:net";
import process from "node:process";
const port = parseInt(process.argv[2], 10);
const count = parseInt(process.argv[3], 10);
const isTcp = process.argv[4] === "tcp";
const need = isTcp ? 4 : 35;
const resp = new TextEncoder().encode("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n");
const srv = net.createServer((sock) => {
    sock.setNoDelay(true);
    srv.close();
    let done = 0;
    let buf = new Uint8Array(0);
    sock.on("data", (chunk) => {
        if (buf.length === 0) {
            buf = chunk;
        } else {
            const merged = new Uint8Array(buf.length + chunk.length);
            merged.set(buf, 0);
            merged.set(chunk, buf.length);
            buf = merged;
        }
        while (buf.length >= need && done < count) {
            const req = buf.subarray(0, need);
            buf = buf.subarray(need);
            sock.write(isTcp ? req : resp);
            done++;
        }
    });
    sock.on("end", () => { sock.end(); process.exit(0); });
    sock.on("close", () => { process.exit(0); });
});
srv.listen(port, "127.0.0.1", () => { process.stdout.write("ready\n"); });
""",
    "LuaJIT": r"""local ffi = require("ffi")
local bit = require("bit")
ffi.cdef[[
int socket(int d, int t, int p);
int setsockopt(int fd, int lvl, int opt, const void *v, unsigned int len);
int bind(int fd, const void *sa, unsigned int len);
int listen(int fd, int bl);
int accept(int fd, void *sa, unsigned int *len);
long read(int fd, void *buf, size_t n);
long write(int fd, const void *buf, size_t n);
int close(int fd);
]]
local C = ffi.C
local port = tonumber(arg[1])
local count = tonumber(arg[2])
local isTcp = arg[3] == "tcp"
local srv = C.socket(2, 1, 0)
local one = ffi.new("int[1]", 1)
C.setsockopt(srv, 0xFFFF, 4, one, 4)
local sa = ffi.new("uint8_t[16]")
sa[0] = 16; sa[1] = 2
sa[2] = bit.rshift(port, 8); sa[3] = bit.band(port, 255)
sa[4] = 127; sa[7] = 1
C.bind(srv, sa, 16)
C.listen(srv, 128)
io.write("ready\n"); io.flush()
local fd = C.accept(srv, nil, nil)
C.close(srv)
C.setsockopt(fd, 6, 1, one, 4)
local resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n"
local rlen = #resp
local buf = ffi.new("uint8_t[64]")
if isTcp then
    for i = 1, count do
        local g = 0
        while g < 4 do
            local n = tonumber(C.read(fd, buf + g, 4 - g))
            if n <= 0 then os.exit(2) end
            g = g + n
        end
        C.write(fd, buf, 4)
    end
else
    for i = 1, count do
        local g = 0
        while g < 35 do
            local n = tonumber(C.read(fd, buf + g, 35 - g))
            if n <= 0 then os.exit(2) end
            g = g + n
        end
        C.write(fd, resp, rlen)
    end
end
C.read(fd, buf, 1)
C.close(fd)
""",
    "PHP": r"""<?php
$port = (int)$argv[1]; $count = (int)$argv[2]; $isTcp = $argv[3] === "tcp";
$srv = socket_create(AF_INET, SOCK_STREAM, SOL_TCP);
socket_set_option($srv, SOL_SOCKET, SO_REUSEADDR, 1);
socket_bind($srv, "127.0.0.1", $port);
socket_listen($srv, 128);
echo "ready\n"; flush();
$fd = socket_accept($srv); socket_close($srv);
socket_set_option($fd, SOL_TCP, TCP_NODELAY, 1);
$resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
$rlen = strlen($resp);
if ($isTcp) {
    for ($i = 0; $i < $count; $i++) {
        $d = "";
        while (strlen($d) < 4) {
            $c = socket_read($fd, 4 - strlen($d));
            if ($c === false || $c === "") exit(2);
            $d .= $c;
        }
        socket_write($fd, $d, 4);
    }
} else {
    for ($i = 0; $i < $count; $i++) {
        $g = 0;
        while ($g < 35) {
            $c = socket_read($fd, 35 - $g);
            if ($c === false || $c === "") exit(2);
            $g += strlen($c);
        }
        socket_write($fd, $resp, $rlen);
    }
}
socket_read($fd, 1); socket_close($fd);
""",
    "Lua": None,  # Pure Lua 5.5 has no built-in socket stdlib without luarocks -> mark N/A cleanly
    "Ruby": r"""require 'socket'
$stdout.sync = true
port = ARGV[0].to_i; count = ARGV[1].to_i; is_tcp = ARGV[2] == "tcp"
srv = TCPServer.new("127.0.0.1", port)
puts "ready"
fd = srv.accept; srv.close
fd.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n"
if is_tcp
  count.times do
    d = fd.read(4)
    exit(2) if d.nil? || d.bytesize < 4
    fd.write(d)
  end
else
  count.times do
    d = fd.read(35)
    exit(2) if d.nil? || d.bytesize < 35
    fd.write(resp)
  end
end
fd.read(1); fd.close
""",
    "Python3": r"""import socket, sys
port = int(sys.argv[1]); count = int(sys.argv[2]); is_tcp = sys.argv[3] == "tcp"
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", port)); srv.listen(128)
print("ready", flush=True)
fd, _ = srv.accept(); srv.close()
fd.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
resp = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n"
if is_tcp:
    for _ in range(count):
        d = b""
        while len(d) < 4:
            c = fd.recv(4 - len(d))
            if not c: sys.exit(2)
            d += c
        fd.sendall(d)
else:
    for _ in range(count):
        g = 0
        while g < 35:
            c = fd.recv(35 - g)
            if not c: sys.exit(2)
            g += len(c)
        fd.sendall(resp)
fd.recv(1); fd.close()
""",
    "Perl": r"""use strict; use warnings; use IO::Socket::INET; use Socket qw(IPPROTO_TCP TCP_NODELAY);
$| = 1;
my ($port, $count, $mode) = @ARGV;
my $is_tcp = $mode eq "tcp";
my $srv = IO::Socket::INET->new(LocalAddr=>'127.0.0.1', LocalPort=>$port, Proto=>'tcp', Listen=>128, ReuseAddr=>1) or die $!;
print "ready\n";
my $fd = $srv->accept(); close $srv;
setsockopt($fd, IPPROTO_TCP, TCP_NODELAY, 1);
my $resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";
my $rlen = length($resp);
if ($is_tcp) {
    for (1..$count) {
        my $buf = "";
        while (length($buf) < 4) {
            my $p;
            my $n = sysread($fd, $p, 4 - length($buf));
            exit(2) if !$n;
            $buf .= $p;
        }
        syswrite($fd, $buf, 4);
    }
} else {
    for (1..$count) {
        my $g = 0;
        while ($g < 35) {
            my $p;
            my $n = sysread($fd, $p, 35 - $g);
            exit(2) if !$n;
            $g += $n;
        }
        syswrite($fd, $resp, $rlen);
    }
}
my $eof; sysread($fd, $eof, 1); close $fd;
""",
}
NET_SOURCES["C++"] = NET_SOURCES["C"]
NET_SOURCES["Node.js"] = NET_SOURCES["Bun"]


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def build_prog(name, kind, src_text, ldir, blood_env):
    """Compile (if compiled) and return run_cmd prefix."""
    ext_map = {
        "Luma": "lm", "Luma-Selfhost": "lm", "Blood": "blood", "C": "c", "C++": "cpp", "Rust": "rs", "Zig": "zig",
        "Nim": "nim", "OCaml": "ml", "Go": "go", "Swift": "swift", "Java": "java",
        "Bun": "js", "Node.js": "js", "Deno": "mjs", "LuaJIT": "lua", "PHP": "php",
        "Lua": "lua", "Ruby": "rb", "Python3": "py", "Perl": "pl",
    }
    ext = ext_map[name]
    sdir = ldir / kind
    sdir.mkdir(parents=True, exist_ok=True)
    bin_p = sdir / "app"

    if name == "Blood":
        pkg = "io_bench" if kind == "io" else "net_bench"
        (sdir / "package.blood").write_text(f'Package {{\n    name: "{pkg}"\n    version: "0.1.0"\n    entry: "{pkg}.main"\n}}\n')
        src_p = sdir / "main.blood"
        src_p.write_text(src_text)
        subprocess.run([BLOOD, "build", "--release", "--opt", "3", "--lto", "full", "-o", str(bin_p)], cwd=sdir, env=blood_env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=120)
        return [str(bin_p)]

    if name == "Java":
        cls = "IoBench" if kind == "io" else "NetBench"
        src_p = sdir / f"{cls}.java"
        src_p.write_text(src_text)
        subprocess.run(["javac", "-d", str(sdir), str(src_p)], check=True, timeout=30)
        return ["java", "-server", "-cp", str(sdir), cls]

    src_p = sdir / f"Prog.{ext}"
    src_p.write_text(src_text)

    if name == "Luma":
        subprocess.run([LUMA, "build", "--release", "--single-core", str(src_p), "-o", str(bin_p)], check=True, stdout=subprocess.DEVNULL, timeout=30)
        return [str(bin_p)]
    if name == "Luma-Selfhost":
        subprocess.run([SELFHOST, "build", str(src_p), "-o", str(bin_p)], check=True, stdout=subprocess.DEVNULL, timeout=30)
        return [str(bin_p)]
    if name == "C":
        subprocess.run(["clang", "-O3", "-mcpu=native", "-flto", str(src_p), "-o", str(bin_p)], check=True, timeout=30)
        return [str(bin_p)]
    if name == "C++":
        subprocess.run(["clang++", "-O3", "-mcpu=native", "-flto", "-std=c++20", str(src_p), "-o", str(bin_p)], check=True, timeout=30)
        return [str(bin_p)]
    if name == "Rust":
        subprocess.run([RUSTC, "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "lto=fat", "-C", "codegen-units=1", str(src_p), "-o", str(bin_p)], check=True, timeout=60)
        return [str(bin_p)]
    if name == "Zig":
        subprocess.run([ZIG, "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(src_p), f"-femit-bin={bin_p}"], check=True, timeout=60)
        return [str(bin_p)]
    if name == "Nim":
        subprocess.run([NIM, "c", "-d:release", "--opt:speed", "--hints:off", "--warnings:off", "--passC:-O3 -mcpu=native -flto", "--passL:-flto", f"--nimcache:{sdir/'nc'}", f"-o:{bin_p}", str(src_p)], check=True, timeout=60)
        return [str(bin_p)]
    if name == "OCaml":
        subprocess.run([OCAMLOPT, "-O3", "-I", "+unix", "unix.cmxa", "-o", str(bin_p), str(src_p)], check=True, timeout=30)
        return [str(bin_p)]
    if name == "Go":
        subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(bin_p), str(src_p)], check=True, timeout=30)
        return [str(bin_p)]
    if name == "Swift":
        subprocess.run(["swiftc", "-O", "-whole-module-optimization", str(src_p), "-o", str(bin_p)], check=True, timeout=60)
        return [str(bin_p)]
    if name == "Bun":
        return [BUN, "run", str(src_p)]
    if name == "Node.js":
        return [NODE, str(src_p)]
    if name == "Deno":
        return [DENO, "run", "--allow-read", "--allow-write", "--allow-net", str(src_p)]
    if name == "LuaJIT":
        return [LUAJIT, str(src_p)]
    if name == "PHP":
        return [PHP, "-d", "opcache.enable_cli=1", "-d", "opcache.jit=1255", "-d", "opcache.jit_buffer_size=64M", str(src_p)]
    if name == "Lua":
        return [LUA, str(src_p)]
    if name == "Ruby":
        return [RUBY, "--yjit", str(src_p)]
    if name == "Python3":
        return [PYTHON, "-O", str(src_p)]
    if name == "Perl":
        return [PERL, str(src_p)]
    raise ValueError(name)


VALID_LANGS = [
    "Luma", "Luma-Selfhost", "Blood", "C", "C++", "Rust", "Zig", "Nim", "OCaml", "Go", "Swift",
    "Java", "Bun", "Node.js", "Deno", "LuaJIT", "PHP", "Lua", "Ruby", "Python3", "Perl",
]


@contextmanager
def managed_process(cmd, cwd):
    """Run a child in its own process group and kill the group on exit."""
    with subprocess.Popen(
        cmd,
        cwd=cwd,
        start_new_session=True,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    ) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.wait(timeout=5)


def stop_and_read_stderr(proc):
    """Ensure the process group is stopped before draining stderr."""
    if proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    try:
        _, err = proc.communicate(timeout=3)
    except subprocess.TimeoutExpired:
        return ""
    return err[:200]


def read_line_timeout(proc, timeout=15.0):
    if not select.select([proc.stdout], [], [], timeout)[0]:
        err = stop_and_read_stderr(proc)
        raise TimeoutError(f"timed out waiting for output; stderr={err!r}")
    line = proc.stdout.readline()
    if line == "":
        err = stop_and_read_stderr(proc)
        raise RuntimeError(f"early exit rc={proc.returncode} stderr={err!r}")
    return line.strip()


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

    blood_env = os.environ.copy()
    blood_env["BLOOD_CPU"] = "native"
    results = {}
    failed = False
    expected_data = b"A" * IO_SIZE
    exp_read = str(IO_COUNT * (4096 + 65 + 65 + 65))
    exp_write = str(IO_COUNT * 4096)

    with tempfile.TemporaryDirectory(prefix="luma_ionet20_") as td:
        tdp = Path(td)
        (tdp / "in.dat").write_bytes(expected_data)
        # Compile C network client
        (tdp / "cli.c").write_text(C_CLIENT_SRC)
        cli_bin = tdp / "cli"
        subprocess.run(["clang", "-O3", "-mcpu=native", "-flto", str(tdp / "cli.c"), "-o", str(cli_bin)], check=True)
        # Brief P-core & APFS dentry warmup so the first language in the list is never penalized by cold boost ramp-up
        _w = 0
        for _ in range(300):
            _w += len((tdp / "in.dat").read_bytes())

        print(f"=== 20-Language READFILE / WRITEFILE ({IO_SIZE}B x {IO_COUNT}) + TCP / Fixed HTTP ({NET_COUNT} reqs) ===", flush=True)
        for name in VALID_LANGS:
            if name not in selected_set:
                continue
            ldir = tdp / name.replace("+", "p").replace(".", "_")
            ldir.mkdir(parents=True, exist_ok=True)
            entry = {"name": name, "read_ms": None, "write_ms": None, "tcp_ms": None, "tcp_rps": None, "http_ms": None, "http_rps": None}
            print(f"[{name:<8}] ...", flush=True)

            # 1. File I/O (READFILE + WRITEFILE)
            try:
                io_cmd = build_prog(name, "io", IO_SOURCES[name], ldir, blood_env)
                for mode, exp, key in [("read", exp_read, "read_ms"), ("write", exp_write, "write_ms")]:
                    ts = []
                    for r in range(5):
                        if mode == "write":
                            (tdp / "out.dat").unlink(missing_ok=True)
                        with managed_process(io_cmd + [mode, str(IO_COUNT)], cwd=tdp) as p:
                            ready = read_line_timeout(p)
                            if ready != "ready":
                                err = stop_and_read_stderr(p)
                                raise RuntimeError(f"{name}/{mode} ready={ready!r} err={err!r}")
                            t0 = time.perf_counter()
                            p.stdin.write("go\n")
                            p.stdin.flush()
                            ans = read_line_timeout(p)
                            dt = (time.perf_counter() - t0) * 1000.0
                            p.wait(timeout=10)
                            if p.returncode != 0 or ans != exp:
                                err = stop_and_read_stderr(p)
                                raise RuntimeError(f"{name}/{mode} rc={p.returncode} ans={ans!r}!={exp!r} err={err!r}")
                        if mode == "write":
                            out_file = tdp / "out.dat"
                            if not out_file.exists() or out_file.read_bytes() != expected_data:
                                raise RuntimeError(f"{name}/write out.dat content mismatch")
                        if r >= 1:
                            ts.append(dt)
                    entry[key] = round(statistics.median(ts), 2)
            except Exception as e:
                print(f"  IO ERR {name}: {e}", flush=True)
                entry["io_error"] = str(e)
                failed = True

            # 2. Network (TCP Echo + Fixed HTTP Keep-Alive)
            if NET_SOURCES[name] is not None:
                try:
                    net_cmd = build_prog(name, "net", NET_SOURCES[name], ldir, blood_env)
                    for mode in ("tcp", "http"):
                        ts = []
                        for r in range(4):
                            port = free_port()
                            with managed_process(net_cmd + [str(port), str(NET_COUNT), mode], cwd=tdp) as sp:
                                ready = read_line_timeout(sp)
                                if ready != "ready":
                                    err = stop_and_read_stderr(sp)
                                    raise RuntimeError(f"{name}/{mode} ready={ready!r} err={err!r}")
                                cp = subprocess.run([str(cli_bin), str(port), str(NET_COUNT), mode], capture_output=True, text=True, timeout=20)
                                if cp.returncode != 0:
                                    err = stop_and_read_stderr(sp)
                                    raise RuntimeError(f"{name}/{mode} cli rc={cp.returncode} srv_err={err!r}")
                                if sp.wait(timeout=5) != 0:
                                    err = stop_and_read_stderr(sp)
                                    raise RuntimeError(f"{name}/{mode} srv rc={sp.returncode} srv_err={err!r}")
                            if r >= 1:
                                ts.append(float(cp.stdout.strip()))
                        med = statistics.median(ts)
                        entry[f"{mode}_ms"] = round(med, 2)
                        entry[f"{mode}_rps"] = int(round(NET_COUNT / (med / 1000.0)))
                except Exception as e:
                    print(f"  NET ERR {name}: {e}", flush=True)
                    entry["net_error"] = str(e)
                    failed = True

            print(f"  -> read={entry['read_ms']}ms  write={entry['write_ms']}ms  tcp={entry['tcp_ms']}ms ({entry['tcp_rps']} rps)  http={entry['http_ms']}ms ({entry['http_rps']} rps)", flush=True)
            results[name] = entry

        out_path.parent.mkdir(parents=True, exist_ok=True)
        report = {
            "revision": _git_revision(),
            "platform": platform.platform(),
            "date": datetime.now(timezone.utc).isoformat(),
            "results": results,
        }
        out_path.write_text(json.dumps(report, indent=2) + "\n")
        print(f"\nSaved I/O & Net results to {out_path}")

    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
