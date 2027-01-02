#!/usr/bin/env python3
"""Freestanding linux-kernel objects reject hosted prod_ext builtins and emit no syscalls.

Regression test for GHSA-3x3r-34f3-4fcr:
- net.resolve, net.resolve6, IPv6 socket builtins, every tls.* builtin, and
  OS-backed uuid.v4 / uuid.v7 must be rejected with E0501 on freestanding targets.
- Pure crypto, gzip, bytes, bits, calendar time, encoding, uuid, json, regex,
  and string builtins must still build for linux-kernel with zero syscall
  instructions in the emitted object file.

Usage: kernel_hosted_builtins.py COMPILER
"""
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


HOSTED_CASES = [
    ("net.resolve", 'import * as net from "net";\nexport "C" function f(): i64 { return net.resolve("example.com").len(); }\n'),
    ("net.resolve6", 'import * as net from "net";\nexport "C" function f(): i64 { return net.resolve6("example.com").len(); }\n'),
    ("net.tcpListen6", 'import * as net from "net";\nexport "C" function f(): i64 { return net.tcpListen6("::1", 8080); }\n'),
    ("net.tcpConnect6", 'import * as net from "net";\nexport "C" function f(): i64 { return net.tcpConnect6("::1", 8080); }\n'),
    ("net.udpBind6", 'import * as net from "net";\nexport "C" function f(): i64 { return net.udpBind6("::1", 8080); }\n'),
    ("net.udpSendTo6", 'import * as net from "net";\nexport "C" function f(): i64 { let b: u8[4] = [0; 4]; return net.udpSendTo6(0, b, 4, "::1", 8080); }\n'),
    ("net.udpRecvFrom6", 'import * as net from "net";\nexport "C" function f(): i64 { let b: u8[4] = [0; 4]; return net.udpRecvFrom6(0, b); }\n'),
    ("tls.connect", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.connect("127.0.0.1", 443); }\n'),
    ("tls.connectVersion", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.connectVersion("127.0.0.1", 443, 12, 13); }\n'),
    ("tls.listen", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.listen("127.0.0.1", 443, "c", "k"); }\n'),
    ("tls.listenVersion", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.listenVersion("127.0.0.1", 443, "c", "k", 12, 13); }\n'),
    ("tls.accept", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.accept(0); }\n'),
    ("tls.send", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.send(0, "hi"); }\n'),
    ("tls.sendBytes", 'import * as tls from "tls";\nexport "C" function f(): i64 { let b: u8[4] = [0; 4]; return tls.sendBytes(0, b, 4); }\n'),
    ("tls.recv", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.recv(0, 16).len(); }\n'),
    ("tls.recvBytes", 'import * as tls from "tls";\nexport "C" function f(): i64 { let b: u8[4] = [0; 4]; return tls.recvBytes(0, b); }\n'),
    ("tls.protocolVersion", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.protocolVersion(0); }\n'),
    ("tls.close", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.close(0); }\n'),
    ("tls.dtlsConnect", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.dtlsConnect("127.0.0.1", 443, 12, 12); }\n'),
    ("tls.dtlsListen", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.dtlsListen("127.0.0.1", 443, "c", "k", 12, 12); }\n'),
    ("tls.dtlsAccept", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.dtlsAccept(0); }\n'),
    ("tls.wrapFd", 'import * as tls from "tls";\nexport "C" function f(): i64 { return tls.wrapFd(0, 0, "h", "", 12, 13); }\n'),
    ("uuid.v4", 'import * as uuid from "uuid";\nexport "C" function f(): i64 { return uuid.v4().len(); }\n'),
    ("uuid.v7", 'import * as uuid from "uuid";\nexport "C" function f(): i64 { return uuid.v7().len(); }\n'),
]

PURE_KERNEL_SRC = '''import * as crypto from "crypto";
import * as gzip from "gzip";
import * as uuid from "uuid";
import * as bytes from "bytes";
import * as bits from "bits";
import * as time from "time";
import * as encoding from "encoding";
import * as path from "path";
import * as rand from "rand";
import * as json from "json";
import * as regex from "regex";

export "C" function kernel_pure(x: u64): i64 {
    let k16: u8[16] = [7; 16];
    let k32: u8[32] = [9; 32];
    let n12: u8[12] = [3; 12];
    let n16: u8[16] = [5; 16];
    let aad: u8[20] = [1; 20];
    let msg: u8[64] = [65; 64];
    let out: u8[256] = [0; 256];
    let pub: u8[65] = [0; 65];
    let sig: u8[64] = [0; 64];

    let acc: i64 = 0;
    acc += crypto.sha1("abc").len();
    acc += crypto.sha256("abc").len();
    acc += crypto.sha256Bytes(msg, 64).len();
    acc += crypto.md5("abc").len();
    acc += crypto.md5Bytes(msg, 64).len();
    acc += crypto.hmacSha256("k", "m").len();
    acc += crypto.sha384("abc").len();
    acc += crypto.sha512("abc").len();
    acc += crypto.hmacSha384("k", "m").len();
    acc += crypto.hmacSha512("k", "m").len();
    acc += crypto.hkdfExtract("k", "s").len();
    acc += crypto.hkdfExpand("k", "i", 32).len();
    acc += crypto.aes128GcmEncrypt(k16, n12, aad, msg, out);
    acc += crypto.aes128GcmDecrypt(k16, n12, aad, msg, out);
    acc += crypto.aes256GcmEncrypt(k32, n12, aad, msg, out);
    acc += crypto.aes256GcmDecrypt(k32, n12, aad, msg, out);
    acc += crypto.chacha20Poly1305Encrypt(k32, n12, aad, msg, out);
    acc += crypto.chacha20Poly1305Decrypt(k32, n12, aad, msg, out);
    acc += crypto.x25519Public(k32, out);
    acc += crypto.x25519Shared(k32, k32, out);
    acc += crypto.ed25519Public(k32, out);
    acc += crypto.ed25519Sign(k32, msg, sig);
    if (crypto.ed25519Verify(k32, msg, sig)) { acc += 1; }
    acc += crypto.p256Public(k32, pub);
    acc += crypto.p256Shared(k32, pub, out);
    acc += gzip.compress(msg, out);
    acc += gzip.decompress(msg, out);
    acc += gzip.deflate(msg, out);
    acc += gzip.inflate(msg, out);
    acc += gzip.crc32(msg);
    acc += uuid.nil().len();
    if (uuid.isValid("6ba7b810-9dad-11d1-80b4-00c04fd430c8")) { acc += 1; }
    acc += uuid.version("6ba7b810-9dad-11d1-80b4-00c04fd430c8");
    acc += uuid.variant("6ba7b810-9dad-11d1-80b4-00c04fd430c8");
    acc += uuid.v3("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "example.com").len();
    acc += uuid.v5("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "example.com").len();
    acc += uuid.toBytes("6ba7b810-9dad-11d1-80b4-00c04fd430c8", out);
    acc += uuid.fromBytes(n16).len();
    acc += crypto.sha3_256("abc").len();
    acc += crypto.sha3_512("abc").len();
    acc += crypto.blake2b("abc").len();
    acc += crypto.pbkdf2Sha256("p", "s", 1, 32).len();
    acc += crypto.hmacSha1("k", "m").len();
    acc += crypto.hmacMd5("k", "m").len();
    acc += crypto.aes128CtrXor(k16, n16, msg, 64, out);
    acc += crypto.aes256CtrXor(k32, n16, msg, 64, out);
    acc += crypto.aes128CbcEncrypt(k16, n16, msg, 64, out);
    acc += crypto.aes128CbcDecrypt(k16, n16, msg, 64, out);
    acc += crypto.aes256CbcEncrypt(k32, n16, msg, 64, out);
    acc += crypto.aes256CbcDecrypt(k32, n16, msg, 64, out);
    acc += bytes.copy(out, msg, 32);
    acc += bytes.fill(out, 7, 32);
    acc += bytes.compare(msg, aad);
    if (bytes.equal(msg, aad)) { acc += 1; }
    acc += bytes.findByte(msg, 65, 0);
    acc += bits.popcount(x) + bits.clz(x) + bits.ctz(x) + bits.width(x);
    acc += bits.rotl(x, 3) as i64 + bits.rotr(x, 3) as i64;
    acc += bits.bswap(x) as i64 + bits.bitReverse(x) as i64;
    if (bits.isPow2(x)) { acc += 1; }
    acc += time.iso8601(1709210096).len();
    acc += time.year(1709210096) + time.month(1709210096) + time.day(1709210096);
    acc += time.hour(1709210096) + time.minute(1709210096) + time.second(1709210096);
    acc += time.weekday(1709210096) + time.yearDay(1709210096) + time.daysFromCivil(2024, 2, 29);
    acc += encoding.base64Encode("abc").len() + encoding.hexEncode("abc").len();
    acc += encoding.base64UrlEncode("abc").len() + encoding.base32Encode("abc").len() + encoding.urlEncode("a b").len();
    acc += path.join("a", "b").len() + path.basename("/a/b").len();
    rand.seed(42);
    acc += (rand.u64() as i64) + rand.range(0, 10);
    if (json.validate("{}")) { acc += 1; }
    if (regex.test("a+", "aaa")) { acc += 1; }
    const s = ("hi" + " there").toUpper().trim();
    acc += s.len();
    return acc;
}
'''


def verify_no_syscalls(obj_path: Path, label: str) -> None:
    data = obj_path.read_bytes()
    if data[:4] != b"\x7fELF" or struct.unpack_from("<H", data, 16)[0] != 1:
        sys.exit(f"kernel_hosted_builtins: {label} did not produce an ELF64 relocatable object")
    # xpe_syscall6 (test r15, r15; jnz +3; syscall; ret) must never appear
    if bytes([0x4D, 0x85, 0xFF, 0x75, 0x03, 0x0F, 0x05, 0xC3]) in data:
        sys.exit(f"kernel_hosted_builtins: {label} contains xpe_syscall6")
    # Linux mmap/mremap/munmap syscall stubs from HELPER_VEC_GROW/FREE must never appear
    for nr in (9, 11, 25):
        if bytes([0xB8, nr, 0x00, 0x00, 0x00, 0x0F, 0x05]) in data:
            sys.exit(f"kernel_hosted_builtins: {label} contains Linux syscall {nr}")
    objdump = shutil.which("objdump")
    if objdump:
        dis = subprocess.run([objdump, "-d", str(obj_path)], capture_output=True, text=True, check=True).stdout
        bad = [
            line for line in dis.splitlines()
            if "\tsyscall" in line or line.strip().endswith("syscall") or "int\t$0x80" in line or "int $0x80" in line
        ]
        if bad:
            sys.exit(f"kernel_hosted_builtins: {label} emitted syscall instructions:\n" + "\n".join(bad[:10]))
        # Guard against un-emitted helper offsets patching calls to offset 0x0 (first non-recursive fn)
        bad_call0 = [line for line in dis.splitlines() if "\tcallq\t0x0 " in line or "\tcall\t0x0 " in line]
        if bad_call0:
            sys.exit(f"kernel_hosted_builtins: {label} has unresolved call to 0x0:\n" + "\n".join(bad_call0[:10]))


def main() -> None:
    compiler = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory(prefix="luma-kern-hosted-") as td:
        tmp = Path(td)

        # 1. Advisory reproduction (net.resolve + tls.connect + tls.close)
        repro = tmp / "module.lm"
        repro.write_text(
            'import * as net from "net";\n'
            'import * as tls from "tls";\n'
            'export "C" function probe(): i64 {\n'
            '    const ip = net.resolve("example.com");\n'
            '    const c = tls.connect("127.0.0.1", 443);\n'
            '    tls.close(c);\n'
            '    return c + ip.len();\n'
            '}\n'
        )
        for flags in ([], ["--release"]):
            r = subprocess.run(
                [compiler, "build", str(repro), "--target", "linux-kernel", *flags, "-o", str(tmp / "module.o")],
                capture_output=True,
                text=True,
            )
            out = r.stdout + r.stderr
            if r.returncode == 0 or out.count("error[E0501]") < 3:
                sys.exit(f"kernel_hosted_builtins: repro {flags} expected >=3 E0501, got rc={r.returncode}\n{out}")

        # 2. Every hosted prod_ext builtin individually on linux-kernel
        for name, src in HOSTED_CASES:
            p = tmp / f"{name}.lm"
            p.write_text(src)
            r = subprocess.run(
                [compiler, "build", str(p), "--target", "linux-kernel", "-o", str(tmp / "bad.o")],
                capture_output=True,
                text=True,
            )
            out = r.stdout + r.stderr
            if r.returncode == 0 or "error[E0501]" not in out:
                sys.exit(f"kernel_hosted_builtins: {name} should fail with E0501 on linux-kernel, got rc={r.returncode}\n{out}")

        # Spot-check other freestanding targets (uefi, uefi-arm64, linux-kernel-c, esp32s3-c, mbr)
        for name in ("net.resolve", "tls.connect", "uuid.v4", "uuid.v7"):
            p = tmp / f"{name}.lm"
            for tgt, ext in (
                ("uefi", ".efi"),
                ("uefi-arm64", ".efi"),
                ("linux-kernel-c", ".c"),
                ("esp32s3-c", ".c"),
                ("mbr", ".bin"),
            ):
                r = subprocess.run(
                    [compiler, "build", str(p), "--target", tgt, "-o", str(tmp / f"bad{ext}")],
                    capture_output=True,
                    text=True,
                )
                out = r.stdout + r.stderr
                if r.returncode == 0 or "error[E0501]" not in out:
                    sys.exit(f"kernel_hosted_builtins: {name} should fail with E0501 on {tgt}, got rc={r.returncode}\n{out}")

        # print(f64) must also be rejected with E0501 on linux-kernel (not silently call offset 0x0)
        pf64 = tmp / "print_f64.lm"
        pf64.write_text('export "C" function f(): void { print(1.5); }\n')
        r = subprocess.run(
            [compiler, "build", str(pf64), "--target", "linux-kernel", "-o", str(tmp / "pf64.o")],
            capture_output=True,
            text=True,
        )
        out = r.stdout + r.stderr
        if r.returncode == 0 or "error[E0501]" not in out:
            sys.exit(f"kernel_hosted_builtins: print(1.5) should fail with E0501 on linux-kernel, got rc={r.returncode}\n{out}")

        # 3. Freestanding-safe crypto, gzip, and pure stdlib/prod_ext ops build cleanly with zero syscalls
        pure = tmp / "pure.lm"
        pure.write_text(PURE_KERNEL_SRC)
        for label, flags in (("debug", []), ("release", ["--release"])):
            obj = tmp / f"pure_{label}.o"
            r = subprocess.run(
                [compiler, "build", str(pure), "--target", "linux-kernel", *flags, "-o", str(obj)],
                capture_output=True,
                text=True,
            )
            if r.returncode != 0:
                sys.exit(f"kernel_hosted_builtins: pure {label} failed:\n{r.stdout}{r.stderr}")
            verify_no_syscalls(obj, f"pure-{label}")

        # Also check small isolated modules: crypto.sha1, gzip.compress, local toUpper/toLower, os.strMark/Rewind
        for name, src in (
            ("crypto.sha1", 'import * as crypto from "crypto";\nexport "C" function f(): i64 { return crypto.sha1("hello").len(); }\n'),
            ("gzip.compress", 'import * as gzip from "gzip";\nexport "C" function f(): i64 { let a: u8[4] = [1,2,3,4]; let b: u8[64] = [0; 64]; return gzip.compress(a, b); }\n'),
            ("local_case", 'export "C" function f(): i64 { const a = "hello".toUpper(); const b = "WORLD".toLower(); return a.len() + b.len(); }\n'),
            ("str_scope", 'import * as os from "os";\nexport "C" function f(): i64 { let m: i64[3] = [0; 3]; os.strMark(m); const s = "ab" + "cd"; const n = s.len(); os.strRewind(m); return n; }\n'),
        ):
            p = tmp / f"{name}.lm"
            p.write_text(src)
            for label, flags in (("debug", []), ("release", ["--release"])):
                obj = tmp / f"{name}_{label}.o"
                r = subprocess.run(
                    [compiler, "build", str(p), "--target", "linux-kernel", *flags, "-o", str(obj)],
                    capture_output=True,
                    text=True,
                )
                if r.returncode != 0:
                    sys.exit(f"kernel_hosted_builtins: {name} ({label}) failed:\n{r.stdout}{r.stderr}")
                verify_no_syscalls(obj, f"{name}-{label}")

    print("kernel_hosted_builtins: PASS")


if __name__ == "__main__":
    main()
