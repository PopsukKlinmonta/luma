"""Compare generated programs with standard-library reference results and test built-in diagnostics."""

import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import platform
import select
import shutil
import subprocess
import sys
import tempfile
import time


_SKIPPED_ARM64 = False


def host_targets():
    global _SKIPPED_ARM64
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        if mach in ("arm64", "aarch64"):
            return [("macos-arm64", [])]
        return [("macos-x86_64", [])]
    if sys.platform == "win32":
        return [("windows-arm64" if mach in ("arm64", "aarch64") else "windows-x86_64", [])]
    if mach in ("arm64", "aarch64"):
        return [("linux-arm64", [])]
    targets = [("x86_64", [])]
    if shutil.which("qemu-aarch64"):
        targets.append(("linux-arm64", ["qemu-aarch64"]))
    elif not _SKIPPED_ARM64:
        print("SKIP stdlib_ext linux-arm64: qemu-aarch64 not found")
        _SKIPPED_ARM64 = True
    return targets


def check_program(compiler, root, name, source, expected):
    path = root / f"{name}.lm"
    path.write_text(source, encoding="utf-8")
    for target, runner in host_targets():
        binary = root / f"{name}_{target}"
        for flags in ([], ["--release"]):
            cmd = [compiler, "build", "--target", target, *flags, path, "-o", binary]
            subprocess.run(cmd, check=True, timeout=30, stdout=subprocess.DEVNULL)
            result = subprocess.run([*runner, binary], capture_output=True, timeout=15)
            label = f"{name} {target} {flags}"
            if result.returncode:
                raise AssertionError(f"{label}: exit {result.returncode}: {result.stderr!r}")
            actual = result.stdout.decode().splitlines()
            if expected is not None:
                for i, (got, want) in enumerate(zip(actual, expected)):
                    if got != want:
                        raise AssertionError(f"{label} output {i}: {got!r}, expected {want!r}")
                if len(actual) != len(expected):
                    raise AssertionError(f"{label}: {len(actual)} lines, expected {len(expected)}")
            print(f"PASS {label}: {len(actual)} results")


def hashes(compiler, root):
    lines = [
        'import * as crypto from "crypto";',
        'function second(n: i64, value: str): str { return value; }',
        'function main() {',
        # The first argument is still on the stack during the nested call.
        '    println(second(1, crypto.sha256("abc")));',
    ]
    expected = [hashlib.sha256(b"abc").hexdigest()]
    for size in (0, 1, 3, 55, 56, 63, 64, 65, 119, 120, 128, 193):
        text = ("abcdef0123456789" * 13)[:size]
        for algorithm in ("sha256", "md5"):
            lines.append(f"    println(crypto.{algorithm}({json.dumps(text)}));")
            expected.append(hashlib.new(algorithm, text.encode()).hexdigest())
    for key, text in (("", ""), ("key", "abc"), ("k" * 65, "x" * 56), ("key", "y" * 130)):
        lines.append(f"    println(crypto.hmacSha256({json.dumps(key)}, {json.dumps(text)}));")
        expected.append(hmac.new(key.encode(), text.encode(), hashlib.sha256).hexdigest())
    lines.append("}")
    check_program(compiler, root, "hashes", "\n".join(lines), expected)


def byte_counts(compiler, root):
    lines = ['import * as crypto from "crypto";', 'function main() {',
             '    let buf: u8[4] = [97, 0, 98, 255];']
    expected = []
    for count in (-1, 0, 2, 4, 5):
        data = b"a\x00b\xff"[:max(0, count)]
        for algorithm in ("md5", "sha256"):
            lines.append(f"    println(crypto.{algorithm}Bytes(buf, {count}));")
            expected.append(hashlib.new(algorithm, data).hexdigest())
    lines += ['    println(crypto.randomBytes(buf, -1));', '    println(buf[0]);', '}']
    check_program(compiler, root, "byte_counts", "\n".join(lines), expected + ["0", "97"])


def buffer_arguments(compiler, root):
    source = root / "buffers.lm"
    for body, code in (
        ("const a: u8[4] = [0; 4]; crypto.randomBytes(a, 1);", "E0201"),
        ("const v = Vec<u8>.new(); crypto.randomBytes(v, 1);", "E0201"),
        ("crypto.randomBytes(Vec<u8>.new(), 1);", "E0401"),
        ("println(crypto.sha256Bytes(Vec<u8>.new(), 1));", "E0401"),
        ("println(crypto.md5Bytes(Vec<u8>.new(), 1));", "E0401"),
    ):
        source.write_text('import * as crypto from "crypto";\nfunction main() { ' + body + ' }\n')
        result = subprocess.run([compiler, "check", source], capture_output=True, text=True, timeout=10)
        if result.returncode != 1 or f"error[{code}]" not in result.stderr:
            raise AssertionError(f"{body}: expected {code}, got {result}")

    check_program(compiler, root, "buffers", """import * as crypto from "crypto";
function digest(src: readonly u8[]): str { return crypto.sha256Bytes(src, src.len()); }
function fill(dst: u8[]): i64 { return crypto.randomBytes(dst, 0); }
function main() {
    const a: u8[3] = [97, 98, 99];
    println(digest(a));
    let v = Vec<u8>.new();
    v.push(97);
    println(fill(v));
    println(crypto.md5Bytes(v, 2));
}
""", [hashlib.sha256(b"abc").hexdigest(), "0", hashlib.md5(b"a").hexdigest()])


def encoding_paths_and_time(compiler, root):
    """Issue #252: base64Decode/hexDecode SIMD + bad chars at every position,
    path table (empty, trailing/repeated slashes, dotfiles, '..'), and unixMs/unixSec."""
    # Build base64 & hex vectors for lengths 0..200 and compare against Python
    b64_good = base64.b64encode(bytes(range(48, 102))).decode()  # 72 chars (> ARM64 68 & x86 24)
    hex_good = bytes(range(0x10, 0x24)).hex()                    # 40 chars (> 32 SIMD threshold)
    bad_b64 = [b64_good[:i] + "!" + b64_good[i + 1:] for i in range(len(b64_good))]
    bad_b64 += ["A", "AB", "ABC", "THVt!Q==", "====="]
    bad_hex = [hex_good[:i] + "g" + hex_good[i + 1:] for i in range(len(hex_good))]
    bad_hex += ["a", "abc", "zz", "0g", "g0"]

    path_cases = [
        # (op, args, expected)
        ("basename", [""], ""),
        ("basename", ["a"], "a"),
        ("basename", ["/a"], "a"),
        ("basename", ["/a/b"], "b"),
        ("basename", ["/a/b/"], "b"),
        ("basename", ["/a/b///"], "b"),
        ("basename", ["a//b"], "b"),
        ("basename", [".rc"], ".rc"),
        ("basename", ["/a/.gitignore"], ".gitignore"),
        ("basename", ["/a/b/.."], ".."),
        ("basename", [".."], ".."),
        ("dirname", [""], "."),
        ("dirname", ["a"], "."),
        ("dirname", ["/"], "/"),
        ("dirname", ["/a"], "/"),
        ("dirname", ["/a/"], "/"),
        ("dirname", ["/a/b"], "/a"),
        ("dirname", ["/a/b/"], "/a"),
        ("dirname", ["/a/b///"], "/a"),
        ("dirname", ["a/b/.."], "a/b"),
        ("dirname", [".."], "."),
        ("dirname", [".rc"], "."),
        ("dirname", ["/a/.rc"], "/a"),
        ("ext", [""], ""),
        ("ext", ["a"], ""),
        ("ext", [".rc"], ""),
        ("ext", ["/a/.rc"], ""),
        ("ext", ["a.txt"], ".txt"),
        ("ext", ["/a/b/file.tar.gz"], ".gz"),
        ("ext", ["a.b/c"], ""),
        ("ext", [".."], ""),
        ("ext", ["/a/b/.."], ""),
        ("join", ["", ""], ""),
        ("join", ["", "b"], "b"),
        ("join", ["a", ""], "a"),
        ("join", ["a", "b"], "a/b"),
        ("join", ["a/", "b"], "a/b"),
        ("join", ["a///", "b"], "a/b"),
        ("join", ["/", "b"], "/b"),
        ("join", ["/a", "/b"], "/b"),
        ("join", ["/a/b", ".."], "/a/b/.."),
        ("join", ["a", ".rc"], "a/.rc"),
    ]

    lines = [
        'import * as enc from "encoding";',
        'import * as path from "path";',
        'import * as time from "time";',
        'function main() {',
        '    let text = "";',
        '    let bad = 0;',
        '    for (let n = 0; n <= 200; n += 1) {',
        '        const b = enc.base64Decode(enc.base64Encode(text));',
        '        if (b == null || b != text) { bad += 1; }',
        '        const h = enc.hexDecode(enc.hexEncode(text));',
        '        if (h == null || h != text) { bad += 1; }',
        '        if (n < 200) { text = text + ((n % 10)).toString(); }',
        '    }',
        '    println(bad);',
        '    println(enc.base64Encode(text));',
        '    println(enc.hexEncode(text));',
    ]
    full_200 = "".join(str(n % 10) for n in range(200))
    expected = [
        "0",
        base64.b64encode(full_200.encode()).decode(),
        full_200.encode().hex(),
    ]
    # Exercise every single entry of the base64 (64 symbols, >=68 chars) and hex
    # (0-9, a-f, A-F, >=32 chars) SIMD decode lookup tables.
    b64_all = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/ABCDEFGH"
    b64_all_hex = base64.b64decode(b64_all).hex()
    lines.append(f'    println(enc.hexEncode(enc.base64Decode({json.dumps(b64_all)}) ?? ""));')
    expected.append(b64_all_hex)
    hex_lower_all = "0123456789abcdef" * 4  # 64 chars (> 32 SIMD threshold)
    hex_upper_all = "0123456789ABCDEF" * 4  # 64 chars (> 32 SIMD threshold)
    lines.append(f'    println(enc.hexEncode(enc.hexDecode({json.dumps(hex_lower_all)}) ?? ""));')
    expected.append(hex_lower_all)
    lines.append(f'    println(enc.hexEncode(enc.hexDecode({json.dumps(hex_upper_all)}) ?? ""));')
    expected.append(hex_lower_all)
    # Also test uppercase + lowercase hex decoding of >= 32 bytes
    upper_hex = bytes(range(65, 113)).hex().upper()  # 48 bytes -> 96 hex chars
    lines.append(f'    println(enc.hexDecode({json.dumps(upper_hex)}) ?? "ERR");')
    expected.append(bytes(range(65, 113)).decode())

    # Reject bad base64 / hex characters at every index
    lines.append("    let badReject = 0;")
    for s in bad_b64:
        lines.append(f"    if (enc.base64Decode({json.dumps(s)}) != null) {{ badReject += 1; }}")
    for s in bad_hex:
        lines.append(f"    if (enc.hexDecode({json.dumps(s)}) != null) {{ badReject += 1; }}")
    lines.append("    println(badReject);")
    expected.append("0")

    for op, args, want in path_cases:
        arg_str = ", ".join(json.dumps(a) for a in args)
        lines.append(f"    println(path.{op}({arg_str}));")
        expected.append(want)

    lines += [
        "    println(time.unixSec());",
        "    println(time.unixMs());",
        "}",
    ]
    path = root / "enc_path_time.lm"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    for target, runner in host_targets():
        binary = root / f"enc_path_time_{target}"
        for flags in ([], ["--release"]):
            cmd = [compiler, "build", "--target", target, *flags, path, "-o", binary]
            subprocess.run(cmd, check=True, timeout=30, stdout=subprocess.DEVNULL)
            before_sec = int(time.time())
            result = subprocess.run([*runner, binary], capture_output=True, text=True, timeout=15)
            after_sec = int(time.time())
            assert result.returncode == 0, (target, flags, result.stderr)
            got = result.stdout.splitlines()
            assert len(got) == len(expected) + 2, (target, flags, len(got), len(expected) + 2)
            for i, want in enumerate(expected):
                assert got[i] == want, (target, flags, i, got[i], want)
            u_sec = int(got[-2])
            u_ms = int(got[-1])
            assert before_sec - 2 <= u_sec <= after_sec + 2, (before_sec, u_sec, after_sec)
            assert (before_sec - 2) * 1000 <= u_ms <= (after_sec + 2) * 1000, (before_sec, u_ms, after_sec)
            assert abs(u_ms // 1000 - u_sec) <= 1, (u_sec, u_ms)
            print(f"PASS enc_path_time {target} {flags}: {len(expected) + 2} results")


def random_bytes_and_secure_u64(compiler, root):
    """Issue #253: exercise crypto.randomBytes (>256B + clamping + tail intact) and rand.secureU64."""
    src = """import * as crypto from "crypto";
import * as rand from "rand";

function main() {
    let a: u8[1000] = [7; 1000];
    let b: u8[1000] = [7; 1000];
    println(crypto.randomBytes(a, 600));
    println(crypto.randomBytes(b, 2000));
    let same = 0;
    let zero = 0;
    let sevens = 0;
    for (const i of 0..600) {
        if (a[i] == b[i]) { same += 1; }
        if (a[i] == 0) { zero += 1; }
        if (a[i] == 7) { sevens += 1; }
    }
    println(same < 60 && zero < 60 && sevens < 60);
    let kept = 0;
    for (const i of 600..1000) {
        if (a[i] == 7) { kept += 1; }
    }
    println(kept);
    const x = rand.secureU64();
    const y = rand.secureU64();
    println(x != y);
}
"""
    check_program(compiler, root, "random_bytes", src, ["600", "1000", "true", "400", "true"])


def builtin_negative_args(compiler, root):
    """Issue #569: table-driven arity, type, mutability, unsafe and target checks across
    builtins_net.inc, builtins_stdlib_ext.inc and builtins_uefi.inc."""
    src = root / "neg_bi.lm"

    def run_check(code_text, target=None):
        src.write_text(code_text, encoding="utf-8")
        cmd = [compiler, "check"]
        if target:
            cmd += ["--target", target]
        cmd.append(src)
        return subprocess.run(cmd, capture_output=True, text=True, timeout=10)

    def assert_ok(label, code_text, target=None):
        r = run_check(code_text, target)
        assert r.returncode == 0, f"{label} expected OK on {target}: {r.stderr}"

    def assert_err(label, code_text, err_code, target=None):
        r = run_check(code_text, target)
        assert r.returncode != 0 and f"error[{err_code}]" in r.stderr, (
            f"{label} expected {err_code} on {target}, got rc={r.returncode} stderr={r.stderr!r}"
        )

    # Common declarations used inside helper functions so readonly slices & mut buffers exist
    net_prelude = (
        'import * as net from "net";\n'
        'import * as sync from "sync";\n'
        'import * as crypto from "crypto";\n'
        'import * as gzip from "gzip";\n'
        'import * as tls from "tls";\n'
        'import * as encoding from "encoding";\n'
        'import * as path from "path";\n'
        'import * as time from "time";\n'
        'import * as rand from "rand";\n'
        'import * as os from "os";\n'
        'import * as uuid from "uuid";\n'
        'import * as bytes from "bytes";\n'
        'import * as bits from "bits";\n'
        'function worker(x: i64) {}\n'
        'function check(ro8: readonly u8[], mu8: u8[], ro64: readonly i64[], mu64: i64[]) {\n'
        '    let s = "x"; let n: i64 = 1;\n'
        '    let b8: u8[64] = [0; 64]; let b8b: u8[64] = [0; 64]; const cb8: u8[64] = [0; 64];\n'
        '    let b64: i64[8] = [0; 8]; const cb64: i64[8] = [0; 8];\n'
    )
    net_epilogue = '}\nfunction main() {}\n'

    # Typed arg samples: kind -> (valid_expr, wrong_type_expr)
    # kind: 's'=str, 'i'=i64, 'r8'=ro u8[], 'm8'=mut u8[], 'r64'=ro i64[], 'm64'=mut i64[], 'b'=bool, 'fn'=worker
    samples = {
        "s": ("s", "n"),
        "i": ("n", "s"),
        "r8": ("ro8", "n"),
        "m8": ("b8", "ro8"),
        "m8b": ("b8b", "ro8"),
        "r64": ("ro64", "n"),
        "m64": ("b64", "ro64"),
        "b": ("true", "s"),
        "fn": ("worker", "n"),
    }

    # (call_name, arg_kinds, valid_target, invalid_target)
    hosted_specs = [
        # builtins_net.inc
        ("net.tcpListen", ["s", "i"], "x86_64", "uefi"),
        ("net.tcpListenReuse", ["s", "i"], "x86_64", "uefi"),
        ("net.tcpAccept", ["i"], "x86_64", "uefi"),
        ("net.tcpConnect", ["s", "i"], "x86_64", "uefi"),
        ("net.send", ["i", "s"], "x86_64", "uefi"),
        ("net.sendBytes", ["i", "r8", "i"], "x86_64", "uefi"),
        ("net.copyBytes", ["m8", "i", "r8", "i"], "x86_64", "uefi"),
        ("net.findHeaderEnd", ["r8", "i", "i"], "x86_64", "uefi"),
        ("net.readU32BE", ["r8", "i"], "x86_64", "uefi"),
        ("net.writeU32BE", ["m8", "i", "i"], "x86_64", "uefi"),
        ("net.readU64BE", ["r8", "i"], "x86_64", "uefi"),
        ("net.writeU64BE", ["m8", "i", "i"], "x86_64", "uefi"),
        ("net.eqBytes", ["r8", "i", "i", "i"], "x86_64", "uefi"),
        ("net.recv", ["i", "i"], "x86_64", "uefi"),
        ("net.recvBytes", ["i", "m8"], "x86_64", "windows-arm64"),
        ("net.close", ["i"], "x86_64", "uefi"),
        ("net.udpBind", ["s", "i"], "x86_64", "uefi"),
        ("net.udpSendTo", ["i", "s", "i", "s"], "x86_64", "uefi"),
        ("net.udpRecv", ["i", "i"], "x86_64", "uefi"),
        ("net.udpRecvFrom", ["i", "m8", "m8b"], "x86_64", "uefi"),
        ("net.udpSendToBytes", ["i", "r8", "i", "r8"], "x86_64", "uefi"),
        ("net.udpRecvBatch", ["i", "m8", "m8b", "m64", "i"], "x86_64", "uefi"),
        ("net.udpSendBatch", ["i", "r8", "r8", "r64", "i", "i"], "x86_64", "uefi"),
        ("net.waitReadable", ["i", "i"], "x86_64", "windows-arm64"),
        ("net.setNonBlocking", ["i"], "x86_64", "uefi"),
        ("net.epollCreate", [], "x86_64", "windows-x86_64"),
        ("net.epollAdd", ["i", "i", "i"], "x86_64", "macos-x86_64"),
        ("net.epollMod", ["i", "i", "i"], "x86_64", "windows-x86_64"),
        ("net.epollDel", ["i", "i"], "x86_64", "windows-x86_64"),
        ("net.epollWait", ["i", "m64", "i"], "x86_64", "windows-x86_64"),
        ("net.peerIpv4", ["i"], "x86_64", "uefi"),
        ("net.shutdown", ["i", "i"], "x86_64", "uefi"),
        # sync.* in builtins_net.inc
        ("sync.mutexNew", [], "x86_64", "uefi"),
        ("sync.mutexLock", ["i"], "x86_64", "uefi"),
        ("sync.mutexUnlock", ["i"], "x86_64", "uefi"),
        ("sync.mutexFree", ["i"], "x86_64", "uefi"),
        ("sync.atomicNew", ["i"], "x86_64", "uefi"),
        ("sync.atomicLoad", ["i"], "x86_64", "uefi"),
        ("sync.atomicStore", ["i", "i"], "x86_64", "uefi"),
        ("sync.atomicAdd", ["i", "i"], "x86_64", "uefi"),
        ("sync.atomicCas", ["i", "i", "i"], "x86_64", "uefi"),
        ("sync.atomicFree", ["i"], "x86_64", "uefi"),
        ("sync.chanNew", ["i"], "x86_64", "uefi"),
        ("sync.chanSend", ["i", "i"], "x86_64", "uefi"),
        ("sync.chanRecv", ["i"], "x86_64", "uefi"),
        ("sync.chanClose", ["i"], "x86_64", "uefi"),
        ("sync.chanFree", ["i"], "x86_64", "uefi"),
        ("sync.join", ["i"], "x86_64", "uefi"),
        # builtins_stdlib_ext.inc: hashes, AEAD, ECC, gzip, DNS/IPv6, TLS, uuid, bytes, bits, time, encoding, path, rand
        ("crypto.sha1", ["s"], "x86_64", "mbr"),
        ("crypto.sha384", ["s"], "x86_64", "mbr"),
        ("crypto.sha512", ["s"], "x86_64", "mbr"),
        ("crypto.hmacSha384", ["s", "s"], "x86_64", "mbr"),
        ("crypto.hmacSha512", ["s", "s"], "x86_64", "mbr"),
        ("crypto.hkdfExtract", ["s", "s"], "x86_64", "mbr"),
        ("crypto.hkdfExpand", ["s", "s", "i"], "x86_64", "mbr"),
        ("crypto.aes128GcmEncrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.aes128GcmDecrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.aes256GcmEncrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.aes256GcmDecrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.chacha20Poly1305Encrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.chacha20Poly1305Decrypt", ["r8", "r8", "r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.x25519Public", ["r8", "m8"], "x86_64", "mbr"),
        ("crypto.x25519Shared", ["r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.ed25519Public", ["r8", "m8"], "x86_64", "mbr"),
        ("crypto.ed25519Sign", ["r8", "r8", "m8"], "x86_64", "mbr"),
        ("crypto.ed25519Verify", ["r8", "r8", "r8"], "x86_64", "mbr"),
        ("crypto.p256Public", ["r8", "m8"], "x86_64", "mbr"),
        ("crypto.p256Shared", ["r8", "r8", "m8"], "x86_64", "mbr"),
        ("gzip.compress", ["r8", "m8"], "x86_64", "mbr"),
        ("gzip.decompress", ["r8", "m8"], "x86_64", "mbr"),
        ("gzip.deflate", ["r8", "m8"], "x86_64", "mbr"),
        ("gzip.inflate", ["r8", "m8"], "x86_64", "mbr"),
        ("gzip.crc32", ["r8"], "x86_64", "mbr"),
        ("net.resolve", ["s"], "x86_64", "uefi"),
        ("net.resolve6", ["s"], "x86_64", "uefi"),
        ("net.tcpListen6", ["s", "i"], "x86_64", "uefi"),
        ("net.tcpConnect6", ["s", "i"], "x86_64", "uefi"),
        ("net.udpBind6", ["s", "i"], "x86_64", "uefi"),
        ("net.udpSendTo6", ["i", "r8", "i", "s", "i"], "x86_64", "uefi"),
        ("net.udpRecvFrom6", ["i", "m8"], "x86_64", "uefi"),
        ("tls.connect", ["s", "i"], "x86_64", "uefi"),
        ("tls.connectVersion", ["s", "i", "i", "i"], "x86_64", "uefi"),
        ("tls.listen", ["s", "i", "s", "s"], "x86_64", "uefi"),
        ("tls.listenVersion", ["s", "i", "s", "s", "i", "i"], "x86_64", "uefi"),
        ("tls.accept", ["i"], "x86_64", "uefi"),
        ("tls.send", ["i", "s"], "x86_64", "uefi"),
        ("tls.sendBytes", ["i", "r8", "i"], "x86_64", "uefi"),
        ("tls.recv", ["i", "i"], "x86_64", "uefi"),
        ("tls.recvBytes", ["i", "m8"], "x86_64", "uefi"),
        ("tls.protocolVersion", ["i"], "x86_64", "uefi"),
        ("tls.close", ["i"], "x86_64", "uefi"),
        ("tls.dtlsConnect", ["s", "i", "i", "i"], "x86_64", "mbr"),
        ("tls.dtlsListen", ["s", "i", "s", "s", "i", "i"], "x86_64", "mbr"),
        ("tls.dtlsAccept", ["i"], "x86_64", "mbr"),
        ("tls.wrapFd", ["i", "i", "s", "s", "i", "i"], "x86_64", "mbr"),
        ("encoding.base64Decode", ["s"], "x86_64", "mbr"),
        ("encoding.hexDecode", ["s"], "x86_64", "mbr"),
        ("path.join", ["s", "s"], "x86_64", "mbr"),
        ("time.unixSec", [], "x86_64", "mbr"),
        ("time.unixMs", [], "x86_64", "mbr"),
        ("time.sleepUs", ["i"], "x86_64", "mbr"),
        ("rand.range", ["i", "i"], "x86_64", "mbr"),
        ("rand.secureU64", [], "x86_64", "uefi"),
        ("os.tempDir", [], "x86_64", "uefi"),
        ("bytes.copy", ["m8", "r8", "i"], "x86_64", "mbr"),
        ("bytes.fill", ["m8", "i", "i"], "x86_64", "mbr"),
        ("bytes.compare", ["r8", "r8"], "x86_64", "mbr"),
        ("bytes.equal", ["r8", "r8"], "x86_64", "mbr"),
        ("bytes.findByte", ["r8", "i", "i"], "x86_64", "mbr"),
        ("bits.popcount", ["i"], "x86_64", "mbr"),
        ("bits.rotl", ["i", "i"], "x86_64", "mbr"),
        ("uuid.toBytes", ["s", "m8"], "x86_64", "mbr"),
        ("uuid.fromBytes", ["r8"], "x86_64", "mbr"),
    ]

    # 1. Batch all valid calls into a single fast check!
    valid_lines = []
    for name, kinds, _, _ in hosted_specs:
        args = ", ".join(samples[k][0] for k in kinds)
        valid_lines.append(f"    {name}({args});")
    assert_ok("all_hosted_valid", net_prelude + "\n".join(valid_lines) + "\n" + net_epilogue, "x86_64")

    # 2. For every spec: test wrong arity, wrong type per position, and invalid target
    for name, kinds, ok_tgt, bad_tgt in hosted_specs:
        valid_args = [samples[k][0] for k in kinds]
        # Arity check: too few args (or 1 extra arg if 0-arity)
        if kinds:
            # tcpListen/tcpListenReuse/udpBind accept 1 or 2 args, so use 0 args for arity error
            bad_arity = "" if len(kinds) <= 2 else ", ".join(valid_args[:-1])
        else:
            bad_arity = "1"
        assert_err(f"{name}/arity", net_prelude + f"    {name}({bad_arity});\n" + net_epilogue, "E0303", ok_tgt)

        # Wrong type in each argument position
        for idx, k in enumerate(kinds):
            mut_args = list(valid_args)
            mut_args[idx] = samples[k][1]
            call = f"    {name}({', '.join(mut_args)});\n"
            assert_err(f"{name}/arg{idx}", net_prelude + call + net_epilogue, "E0401", ok_tgt)

        # Target guard check
        call = f"    {name}({', '.join(valid_args)});\n"
        assert_err(f"{name}/target({bad_tgt})", net_prelude + call + net_epilogue, "E0501", bad_tgt)

    # 3. Const destination E0201 checks on FLAG_MUT handlers
    assert_err("epollWait/const", net_prelude + "    net.epollWait(1, cb64, 0);\n" + net_epilogue, "E0201", "x86_64")
    assert_err("recvBytes/const", net_prelude + "    net.recvBytes(1, cb8);\n" + net_epilogue, "E0201", "x86_64")
    assert_err("randomBytes/const", net_prelude + "    crypto.randomBytes(cb8, 4);\n" + net_epilogue, "E0201", "x86_64")

    # 4. builtins_uefi.inc: valid call, arity, wrong type per pos, unsafe guard, host E0501
    uefi_prelude = (
        'import * as uefi from "uefi";\n'
        'function check(ro8: readonly u8[], mu8: u8[]) {\n'
        '    let s = "x"; let n: i64 = 1; let b8: u8[16] = [0; 16]; const cb8: u8[16] = [0; 16];\n'
    )
    uefi_epilogue = '}\nfunction main() {}\n'
    uefi_specs = [
        ("uefi.arch", [], False),
        ("uefi.vendor", [], False),
        ("uefi.specMajor", [], False),
        ("uefi.specMinor", [], False),
        ("uefi.firmwareRev", [], False),
        ("uefi.memoryBytes", [], False),
        ("uefi.systemTable", [], True),
        ("uefi.imageHandle", [], True),
        ("uefi.clear", [], False),
        ("uefi.reboot", [], False),
        ("uefi.shutdown", [], False),
        ("uefi.sleepMs", ["i"], False),
        ("uefi.enableCursor", ["b"], False),
        ("uefi.setColor", ["i", "i"], False),
        ("uefi.setCursor", ["i", "i"], False),
        ("uefi.fileExists", ["s"], False),
        ("uefi.fileSize", ["s"], False),
        ("uefi.readFile", ["s"], False),
        ("uefi.bootImage", ["s", "s"], False),
        ("uefi.gopFillRect", ["i", "i", "i", "i", "i"], False),
        ("uefi.allocatePages", ["i"], True),
        ("uefi.freePages", ["i", "i"], True),
        ("uefi.locateProtocol", ["i", "i"], True),
        ("uefi.configTable", ["i", "i"], True),
        ("uefi.secureBoot", [], False),
        ("uefi.gopSetMode", ["i"], False),
        ("uefi.setWatchdog", ["i"], False),
        ("uefi.gopModeWidth", ["i"], False),
        ("uefi.gopModeHeight", ["i"], False),
        ("uefi.writeFile", ["s", "s"], False),
        ("uefi.setVar", ["s", "s"], False),
        ("uefi.listDir", ["s"], False),
        ("uefi.readFileBytes", ["s", "m8"], False),
        ("uefi.writeFileBytes", ["s", "r8", "i"], False),
    ]
    valid_uefi = []
    for name, kinds, need_unsafe in uefi_specs:
        args = ", ".join(samples[k][0] for k in kinds)
        stmt = f"unsafe {{ {name}({args}); }}" if need_unsafe else f"{name}({args});"
        valid_uefi.append(f"    {stmt}")
    assert_ok("all_uefi_valid", uefi_prelude + "\n".join(valid_uefi) + "\n" + uefi_epilogue, "uefi")

    for name, kinds, need_unsafe in uefi_specs:
        valid_args = [samples[k][0] for k in kinds]
        wrap = (lambda c: f"    unsafe {{ {c}; }}\n") if need_unsafe else (lambda c: f"    {c};\n")
        bad_arity = ", ".join(valid_args[:-1]) if kinds else "1"
        assert_err(f"{name}/arity", uefi_prelude + wrap(f"{name}({bad_arity})") + uefi_epilogue, "E0303", "uefi")
        for idx, k in enumerate(kinds):
            mut_args = list(valid_args)
            mut_args[idx] = samples[k][1]
            assert_err(f"{name}/arg{idx}", uefi_prelude + wrap(f"{name}({', '.join(mut_args)})") + uefi_epilogue,
                       "E0401", "uefi")
        if need_unsafe:
            assert_err(f"{name}/unsafe", uefi_prelude + f"    {name}({', '.join(valid_args)});\n" + uefi_epilogue,
                       "E0101", "uefi")
        assert_err(f"{name}/hosted", uefi_prelude + wrap(f"{name}({', '.join(valid_args)})") + uefi_epilogue,
                   "E0501", "x86_64")

    assert_err("uefi.readFileBytes/const", uefi_prelude + "    uefi.readFileBytes(s, cb8);\n" + uefi_epilogue,
               "E0201", "uefi")
    print(f"PASS builtin_negative_args: {len(hosted_specs)} hosted + {len(uefi_specs)} UEFI built-ins verified")


def rand_and_json_arm64_regressions(compiler, root):
    # #221: original seeded Vec-copy while loop (plus string cmp/index loops) must produce exact u64 outputs on ARM64 in debug & release
    # #618: json.minify >4KiB string must survive strAlloc call without clobbering v28/v29 on ARM64
    src = """import * as rand from "rand";
import * as json from "json";

function tick(x: i64): i64 {
    if (x > 1000000) { println("far"); }
    return x + 1;
}

function kept(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}

function plain(src: Vec<i64>): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        let copy = src;
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick(i);
    }
    return acc;
}

function keptStrCmp(s: str): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        if (s == "match") { acc = acc ^ 1; }
        acc = (acc *% 1000003) ^ rand.u64();
        i = i + 1;
    }
    return acc;
}

function plainStrCmp(s: str): u64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < 8) {
        if (s == "match") { acc = acc ^ 1; }
        acc = (acc *% 1000003) ^ rand.u64();
        i = tick(i);
    }
    return acc;
}

function main() {
    let v = Vec<i64>.new();
    v.push(5);
    rand.seed(11);
    println(kept(v));
    println(rand.u64());
    rand.seed(11);
    println(plain(v));
    println(rand.u64());

    rand.seed(11);
    const sc1 = keptStrCmp("match");
    const sc2 = rand.u64();
    rand.seed(11);
    const sp1 = plainStrCmp("match");
    const sp2 = rand.u64();
    println(sc1 == sp1 && sc2 == sp2);

    const big = "{ \\"k\\" : \\"" + "a".repeat(5000) + "\\" , \\"n\\" : 7 }";
    const m = json.minify(big);
    println(m.len());
    println(m.startsWith("{\\"k\\":\\"aaa"));
    println(m.endsWith("\\",\\"n\\":7}"));
}
"""
    expected = [
        "65039989783426148",
        "175829831813760788",
        "65039989783426148",
        "175829831813760788",
        "true",
        "5014",
        "true",
        "true",
    ]
    check_program(compiler, root, "rand_json_regressions", src, expected)


def rand_multithread_regression(compiler, root):
    """Issue #116: concurrent threads calling rand.u64() in a while loop must not
    receive identical sequences, while single-threaded rand.seed() stays deterministic."""
    src = """import * as sync from "sync";
import * as rand from "rand";

function fold(n: i64): i64 {
    let acc: u64 = 0;
    let i = 0;
    while (i < n) { acc = acc ^ rand.u64(); i = i + 1; }
    return (acc >> 1) as i64;
}

function main() {
    let same = 0;
    let round = 0;
    while (round < 10) {
        rand.seed(round + 900);
        const a = sync.spawn(fold, 100000);
        const b = sync.spawn(fold, 100000);
        const x = sync.join(a);
        const y = sync.join(b);
        if (x == y) { same = same + 1; }
        round = round + 1;
    }
    println(same);
    rand.seed(42);
    const s1 = rand.u64();
    const s2 = rand.u64();
    rand.seed(42);
    const t1 = rand.u64();
    const t2 = rand.u64();
    println(s1 == t1 && s2 == t2 && s1 != s2);
}
"""
    check_program(compiler, root, "rand_mt_116", src, ["0", "true"])


def stdout_write_all_regression(compiler, root):
    """Issue #172: stdout print/println retries EAGAIN on non-blocking pipes and
    exits non-zero when writing to /dev/full."""
    if os.name == "nt":
        return
    import fcntl

    src = """function main() {
    let s = "0123456789abcde\\n";
    for (let i = 0; i < 14; i += 1) { s = s + s; }
    println("first");
    println(s);
    println("last");
}
"""
    path = root / "lines_172.lm"
    path.write_text(src, encoding="utf-8")
    expected = b"first\n" + (b"0123456789abcde\n" * (1 << 14)) + b"\nlast\n"
    has_dev_full = Path("/dev/full").exists()
    for target, runner in host_targets():
        binary = root / f"lines_172_{target}"
        for flags in ([], ["--release"]):
            cmd = [compiler, "build", "--target", target, *flags, path, "-o", binary]
            subprocess.run(cmd, check=True, timeout=30, stdout=subprocess.DEVNULL)
            r_fd, w_fd = os.pipe()
            try:
                fl = fcntl.fcntl(w_fd, fcntl.F_GETFL)
                fcntl.fcntl(w_fd, fcntl.F_SETFL, fl | os.O_NONBLOCK)
                proc = subprocess.Popen([*runner, binary], stdout=w_fd, stderr=subprocess.PIPE)
                os.close(w_fd)
                w_fd = -1
                time.sleep(0.15)
                chunks = []
                while True:
                    ready, _, _ = select.select([r_fd], [], [], 10)
                    assert ready, (target, flags, "timed out reading non-blocking pipe")
                    chunk = os.read(r_fd, 65536)
                    if not chunk:
                        break
                    chunks.append(chunk)
                _, err = proc.communicate(timeout=15)
                got = b"".join(chunks)
                assert proc.returncode == 0, (target, flags, proc.returncode, err)
                assert got == expected, (target, flags, len(got), len(expected))
            finally:
                os.close(r_fd)
                if w_fd >= 0:
                    os.close(w_fd)
            if has_dev_full:
                with open("/dev/full", "wb") as full:
                    res = subprocess.run([*runner, binary], stdout=full, stderr=subprocess.PIPE, timeout=15)
                assert res.returncode != 0, (target, flags, "expected non-zero exit on /dev/full")
            print(f"PASS stdout_write_all {target} {flags}")


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        hashes(compiler, root)
        byte_counts(compiler, root)
        buffer_arguments(compiler, root)
        encoding_paths_and_time(compiler, root)
        random_bytes_and_secure_u64(compiler, root)
        builtin_negative_args(compiler, root)
        rand_and_json_arm64_regressions(compiler, root)
        rand_multithread_regression(compiler, root)
        stdout_write_all_regression(compiler, root)


if __name__ == "__main__":
    main()
