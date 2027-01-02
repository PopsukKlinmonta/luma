#!/usr/bin/env python3
"""Table-driven sema test for every builtin in builtins_net.inc,
builtins_stdlib_ext.inc, and builtins_uefi.inc (#569).

Verifies for every builtin:
  - accepted call(s) on valid target(s)
  - wrong arity -> E0303
  - wrong type in every argument position -> E0401
  - const destination array/Vec on every mutable buffer parameter -> E0201
  - unsafe-gated UEFI builtins outside unsafe { ... } -> E0101
  - target gating (hosted, epoll, uefi-only, pure-on-uefi) -> E0501 / accepted
"""

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import os
from pathlib import Path
import subprocess
import sys
import tempfile


# Argument kind specs: (valid_expr, wrong_type_expr, const_exprs_for_E0201)
ARG_KINDS = {
    "i64":     ("1",      '"bad"',  ()),
    "str":     ('"ok"',   "123",    ()),
    "bool":    ("true",   '"bad"',  ()),
    "int":     ("1",      '"bad"',  ()),
    "worker":  ("worker", "123",    ()),
    "ro_u8":   ("c_u8",   "m_i64",  ()),
    "ro_i64":  ("c_i64",  "m_u8",   ()),
    "mut_u8":  ("m_u8",   "m_i64",  ("c_u8", "cv_u8")),
    "mut_i64": ("m_i64",  "m_u8",   ("c_i64", "cv_i64")),
}

ALL_MODULES = (
    "net", "sync", "os", "crypto", "gzip", "tls", "uuid",
    "bits", "bytes", "encoding", "time", "rand", "path", "uefi",
)


@dataclass(frozen=True)
class BuiltinSpec:
    mod: str
    name: str
    args: tuple
    # target_rule: "hosted", "epoll", "pure", "uefi"
    target_rule: str
    unsafe: bool = False
    alt_args: tuple = ()  # optional second valid signature (e.g. tcpListen)


SPECS = [
    # --- net (builtins_net.inc + builtins_stdlib_ext.inc) ---
    BuiltinSpec("net", "tcpListen",      ("i64",), "hosted", alt_args=("str", "i64")),
    BuiltinSpec("net", "tcpListenReuse", ("i64",), "hosted", alt_args=("str", "i64")),
    BuiltinSpec("net", "udpBind",        ("i64",), "hosted", alt_args=("str", "i64")),
    BuiltinSpec("net", "tcpAccept",      ("i64",), "hosted"),
    BuiltinSpec("net", "tcpConnect",     ("str", "i64"), "hosted"),
    BuiltinSpec("net", "send",           ("i64", "str"), "hosted"),
    BuiltinSpec("net", "sendBytes",      ("i64", "ro_u8", "i64"), "hosted"),
    BuiltinSpec("net", "copyBytes",      ("mut_u8", "i64", "ro_u8", "i64"), "hosted"),
    BuiltinSpec("net", "findHeaderEnd",  ("ro_u8", "i64", "i64"), "hosted"),
    BuiltinSpec("net", "readU32BE",      ("ro_u8", "i64"), "hosted"),
    BuiltinSpec("net", "writeU32BE",     ("mut_u8", "i64", "i64"), "hosted"),
    BuiltinSpec("net", "readU64BE",      ("ro_u8", "i64"), "hosted"),
    BuiltinSpec("net", "writeU64BE",     ("mut_u8", "i64", "i64"), "hosted"),
    BuiltinSpec("net", "eqBytes",        ("ro_u8", "i64", "i64", "i64"), "hosted"),
    BuiltinSpec("net", "recv",           ("i64", "i64"), "hosted"),
    BuiltinSpec("net", "recvBytes",      ("i64", "mut_u8"), "hosted"),
    BuiltinSpec("net", "close",          ("i64",), "hosted"),
    BuiltinSpec("net", "udpSendTo",      ("i64", "str", "i64", "str"), "hosted"),
    BuiltinSpec("net", "udpRecv",        ("i64", "i64"), "hosted"),
    BuiltinSpec("net", "udpRecvFrom",    ("i64", "mut_u8", "mut_u8"), "hosted"),
    BuiltinSpec("net", "udpSendToBytes", ("i64", "ro_u8", "i64", "ro_u8"), "hosted"),
    BuiltinSpec("net", "udpRecvBatch",   ("i64", "mut_u8", "mut_u8", "mut_i64", "i64"), "hosted"),
    BuiltinSpec("net", "udpSendBatch",   ("i64", "ro_u8", "ro_u8", "ro_i64", "i64", "i64"), "hosted"),
    BuiltinSpec("net", "waitReadable",   ("i64", "i64"), "hosted"),
    BuiltinSpec("net", "setNonBlocking", ("i64",), "hosted"),
    BuiltinSpec("net", "epollCreate",    (), "epoll"),
    BuiltinSpec("net", "epollAdd",       ("i64", "i64", "i64"), "epoll"),
    BuiltinSpec("net", "epollMod",       ("i64", "i64", "i64"), "epoll"),
    BuiltinSpec("net", "epollDel",       ("i64", "i64"), "epoll"),
    BuiltinSpec("net", "epollWait",      ("i64", "mut_i64", "i64"), "epoll"),
    BuiltinSpec("net", "peerIpv4",       ("i64",), "hosted"),
    BuiltinSpec("net", "shutdown",       ("i64", "i64"), "hosted"),
    BuiltinSpec("net", "resolve",        ("str",), "hosted"),
    BuiltinSpec("net", "resolve6",       ("str",), "hosted"),
    BuiltinSpec("net", "tcpListen6",     ("str", "i64"), "hosted"),
    BuiltinSpec("net", "tcpConnect6",    ("str", "i64"), "hosted"),
    BuiltinSpec("net", "udpBind6",       ("str", "i64"), "hosted"),
    BuiltinSpec("net", "udpSendTo6",     ("i64", "ro_u8", "i64", "str", "i64"), "hosted"),
    BuiltinSpec("net", "udpRecvFrom6",   ("i64", "mut_u8"), "hosted"),

    # --- sync (builtins_net.inc) ---
    BuiltinSpec("sync", "spawn",       ("worker", "i64"), "hosted"),
    BuiltinSpec("sync", "join",        ("i64",), "hosted"),
    BuiltinSpec("sync", "atomicNew",   ("i64",), "hosted"),
    BuiltinSpec("sync", "atomicLoad",  ("i64",), "hosted"),
    BuiltinSpec("sync", "atomicStore", ("i64", "i64"), "hosted"),
    BuiltinSpec("sync", "atomicAdd",   ("i64", "i64"), "hosted"),
    BuiltinSpec("sync", "atomicCas",   ("i64", "i64", "i64"), "hosted"),
    BuiltinSpec("sync", "atomicFree",  ("i64",), "hosted"),
    BuiltinSpec("sync", "mutexNew",    (), "hosted"),
    BuiltinSpec("sync", "mutexLock",   ("i64",), "hosted"),
    BuiltinSpec("sync", "mutexUnlock", ("i64",), "hosted"),
    BuiltinSpec("sync", "mutexFree",   ("i64",), "hosted"),
    BuiltinSpec("sync", "chanNew",     ("i64",), "hosted"),
    BuiltinSpec("sync", "chanSend",    ("i64", "i64"), "hosted"),
    BuiltinSpec("sync", "chanRecv",    ("i64",), "hosted"),
    BuiltinSpec("sync", "chanClose",   ("i64",), "hosted"),
    BuiltinSpec("sync", "chanFree",    ("i64",), "hosted"),

    # --- os subset handled in builtins_stdlib_ext.inc / builtins_net.inc ---
    BuiltinSpec("os", "platform", (), "hosted"),
    BuiltinSpec("os", "arch",     (), "hosted"),
    BuiltinSpec("os", "tempDir",  (), "hosted"),
    BuiltinSpec("os", "kill",     ("i64", "i64"), "hosted"),

    # --- crypto (builtins_stdlib_ext.inc) ---
    BuiltinSpec("crypto", "sha256",               ("str",), "pure"),
    BuiltinSpec("crypto", "sha256Bytes",          ("ro_u8", "i64"), "pure"),
    BuiltinSpec("crypto", "hmacSha256",           ("str", "str"), "pure"),
    BuiltinSpec("crypto", "randomBytes",          ("mut_u8", "i64"), "hosted"),
    BuiltinSpec("crypto", "md5",                  ("str",), "pure"),
    BuiltinSpec("crypto", "md5Bytes",             ("ro_u8", "i64"), "pure"),
    BuiltinSpec("crypto", "sha1",                 ("str",), "pure"),
    BuiltinSpec("crypto", "sha384",               ("str",), "pure"),
    BuiltinSpec("crypto", "sha512",               ("str",), "pure"),
    BuiltinSpec("crypto", "hmacSha384",           ("str", "str"), "pure"),
    BuiltinSpec("crypto", "hmacSha512",           ("str", "str"), "pure"),
    BuiltinSpec("crypto", "hkdfExtract",          ("str", "str"), "pure"),
    BuiltinSpec("crypto", "hkdfExpand",           ("str", "str", "i64"), "pure"),
    BuiltinSpec("crypto", "aes128GcmEncrypt",     ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes128GcmDecrypt",     ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes256GcmEncrypt",     ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes256GcmDecrypt",     ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "chacha20Poly1305Encrypt", ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "chacha20Poly1305Decrypt", ("ro_u8", "ro_u8", "ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "x25519Public",         ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "x25519Shared",         ("ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "ed25519Public",        ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "ed25519Sign",          ("ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "ed25519Verify",        ("ro_u8", "ro_u8", "ro_u8"), "pure"),
    BuiltinSpec("crypto", "p256Public",           ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "p256Shared",           ("ro_u8", "ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "sha3_256",             ("str",), "pure"),
    BuiltinSpec("crypto", "sha3_512",             ("str",), "pure"),
    BuiltinSpec("crypto", "blake2b",              ("str",), "pure"),
    BuiltinSpec("crypto", "pbkdf2Sha256",         ("str", "str", "i64", "i64"), "pure"),
    BuiltinSpec("crypto", "hmacSha1",             ("str", "str"), "pure"),
    BuiltinSpec("crypto", "hmacMd5",              ("str", "str"), "pure"),
    BuiltinSpec("crypto", "aes128CtrXor",         ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes256CtrXor",         ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes128CbcEncrypt",     ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes128CbcDecrypt",     ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes256CbcEncrypt",     ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),
    BuiltinSpec("crypto", "aes256CbcDecrypt",     ("ro_u8", "ro_u8", "ro_u8", "i64", "mut_u8"), "pure"),

    # --- gzip (builtins_stdlib_ext.inc) ---
    BuiltinSpec("gzip", "compress",   ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("gzip", "decompress", ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("gzip", "deflate",    ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("gzip", "inflate",    ("ro_u8", "mut_u8"), "pure"),
    BuiltinSpec("gzip", "crc32",      ("ro_u8",), "pure"),

    # --- tls (builtins_stdlib_ext.inc, hosted) ---
    BuiltinSpec("tls", "connect",         ("str", "i64"), "hosted"),
    BuiltinSpec("tls", "connectVersion",  ("str", "i64", "i64", "i64"), "hosted"),
    BuiltinSpec("tls", "listen",          ("str", "i64", "str", "str"), "hosted"),
    BuiltinSpec("tls", "listenVersion",   ("str", "i64", "str", "str", "i64", "i64"), "hosted"),
    BuiltinSpec("tls", "accept",          ("i64",), "hosted"),
    BuiltinSpec("tls", "send",            ("i64", "str"), "hosted"),
    BuiltinSpec("tls", "sendBytes",       ("i64", "ro_u8", "i64"), "hosted"),
    BuiltinSpec("tls", "recv",            ("i64", "i64"), "hosted"),
    BuiltinSpec("tls", "recvBytes",       ("i64", "mut_u8"), "hosted"),
    BuiltinSpec("tls", "protocolVersion", ("i64",), "hosted"),
    BuiltinSpec("tls", "close",           ("i64",), "hosted"),
    BuiltinSpec("tls", "dtlsConnect",     ("str", "i64", "i64", "i64"), "hosted"),
    BuiltinSpec("tls", "dtlsListen",      ("str", "i64", "str", "str", "i64", "i64"), "hosted"),
    BuiltinSpec("tls", "dtlsAccept",      ("i64",), "hosted"),
    BuiltinSpec("tls", "wrapFd",          ("i64", "i64", "str", "str", "i64", "i64"), "hosted"),

    # --- uuid (builtins_stdlib_ext.inc) ---
    BuiltinSpec("uuid", "v4",        (), "hosted"),
    BuiltinSpec("uuid", "v7",        (), "hosted"),
    BuiltinSpec("uuid", "nil",       (), "pure"),
    BuiltinSpec("uuid", "isValid",   ("str",), "pure"),
    BuiltinSpec("uuid", "version",   ("str",), "pure"),
    BuiltinSpec("uuid", "variant",   ("str",), "pure"),
    BuiltinSpec("uuid", "v3",        ("str", "str"), "pure"),
    BuiltinSpec("uuid", "v5",        ("str", "str"), "pure"),
    BuiltinSpec("uuid", "toBytes",   ("str", "mut_u8"), "pure"),
    BuiltinSpec("uuid", "fromBytes", ("ro_u8",), "pure"),

    # --- bits (builtins_stdlib_ext.inc) ---
    BuiltinSpec("bits", "popcount",   ("int",), "pure"),
    BuiltinSpec("bits", "clz",        ("int",), "pure"),
    BuiltinSpec("bits", "ctz",        ("int",), "pure"),
    BuiltinSpec("bits", "width",      ("int",), "pure"),
    BuiltinSpec("bits", "rotl",       ("int", "int"), "pure"),
    BuiltinSpec("bits", "rotr",       ("int", "int"), "pure"),
    BuiltinSpec("bits", "bswap",      ("int",), "pure"),
    BuiltinSpec("bits", "bitReverse", ("int",), "pure"),
    BuiltinSpec("bits", "isPow2",     ("int",), "pure"),

    # --- bytes (builtins_stdlib_ext.inc) ---
    BuiltinSpec("bytes", "copy",     ("mut_u8", "ro_u8", "i64"), "pure"),
    BuiltinSpec("bytes", "fill",     ("mut_u8", "i64", "i64"), "pure"),
    BuiltinSpec("bytes", "compare",  ("ro_u8", "ro_u8"), "pure"),
    BuiltinSpec("bytes", "equal",    ("ro_u8", "ro_u8"), "pure"),
    BuiltinSpec("bytes", "findByte", ("ro_u8", "i64", "i64"), "pure"),

    # --- encoding (builtins_stdlib_ext.inc) ---
    BuiltinSpec("encoding", "base64Encode",    ("str",), "pure"),
    BuiltinSpec("encoding", "base64Decode",    ("str",), "pure"),
    BuiltinSpec("encoding", "hexEncode",       ("str",), "pure"),
    BuiltinSpec("encoding", "hexDecode",       ("str",), "pure"),
    BuiltinSpec("encoding", "base64UrlEncode", ("str",), "pure"),
    BuiltinSpec("encoding", "base64UrlDecode", ("str",), "pure"),
    BuiltinSpec("encoding", "base32Encode",    ("str",), "pure"),
    BuiltinSpec("encoding", "base32Decode",    ("str",), "pure"),
    BuiltinSpec("encoding", "urlEncode",       ("str",), "pure"),
    BuiltinSpec("encoding", "urlDecode",       ("str",), "pure"),

    # --- time (builtins_stdlib_ext.inc + hosted clock) ---
    BuiltinSpec("time", "nowNs",         (), "hosted"),
    BuiltinSpec("time", "unixMs",        (), "hosted"),
    BuiltinSpec("time", "unixSec",       (), "hosted"),
    BuiltinSpec("time", "sleepUs",       ("i64",), "hosted"),
    BuiltinSpec("time", "iso8601",       ("i64",), "pure"),
    BuiltinSpec("time", "year",          ("i64",), "pure"),
    BuiltinSpec("time", "month",         ("i64",), "pure"),
    BuiltinSpec("time", "day",           ("i64",), "pure"),
    BuiltinSpec("time", "hour",          ("i64",), "pure"),
    BuiltinSpec("time", "minute",        ("i64",), "pure"),
    BuiltinSpec("time", "second",        ("i64",), "pure"),
    BuiltinSpec("time", "weekday",       ("i64",), "pure"),
    BuiltinSpec("time", "yearDay",       ("i64",), "pure"),
    BuiltinSpec("time", "daysFromCivil", ("i64", "i64", "i64"), "pure"),

    # --- rand (builtins_stdlib_ext.inc) ---
    BuiltinSpec("rand", "seed",      ("i64",), "pure"),
    BuiltinSpec("rand", "u64",       (), "pure"),
    BuiltinSpec("rand", "i64",       (), "pure"),
    BuiltinSpec("rand", "range",     ("i64", "i64"), "pure"),
    BuiltinSpec("rand", "f64",       (), "pure"),
    BuiltinSpec("rand", "secureU64", (), "hosted"),

    # --- path (builtins_stdlib_ext.inc) ---
    BuiltinSpec("path", "join",     ("str", "str"), "pure"),
    BuiltinSpec("path", "basename", ("str",), "pure"),
    BuiltinSpec("path", "dirname",  ("str",), "pure"),
    BuiltinSpec("path", "ext",      ("str",), "pure"),

    # --- uefi (all 61 builtins in builtins_uefi.inc) ---
    BuiltinSpec("uefi", "arch",                (), "uefi"),
    BuiltinSpec("uefi", "vendor",              (), "uefi"),
    BuiltinSpec("uefi", "specMajor",           (), "uefi"),
    BuiltinSpec("uefi", "specMinor",           (), "uefi"),
    BuiltinSpec("uefi", "firmwareRev",         (), "uefi"),
    BuiltinSpec("uefi", "memoryBytes",         (), "uefi"),
    BuiltinSpec("uefi", "systemTable",         (), "uefi", unsafe=True),
    BuiltinSpec("uefi", "imageHandle",         (), "uefi", unsafe=True),
    BuiltinSpec("uefi", "clear",               (), "uefi"),
    BuiltinSpec("uefi", "setColor",            ("i64", "i64"), "uefi"),
    BuiltinSpec("uefi", "setCursor",           ("i64", "i64"), "uefi"),
    BuiltinSpec("uefi", "enableCursor",        ("bool",), "uefi"),
    BuiltinSpec("uefi", "readKey",             (), "uefi"),
    BuiltinSpec("uefi", "waitKey",             (), "uefi"),
    BuiltinSpec("uefi", "sleepMs",             ("i64",), "uefi"),
    BuiltinSpec("uefi", "reboot",              (), "uefi"),
    BuiltinSpec("uefi", "shutdown",            (), "uefi"),
    BuiltinSpec("uefi", "fileExists",          ("str",), "uefi"),
    BuiltinSpec("uefi", "fileSize",            ("str",), "uefi"),
    BuiltinSpec("uefi", "readFile",            ("str",), "uefi"),
    BuiltinSpec("uefi", "cmdline",             (), "uefi"),
    BuiltinSpec("uefi", "bootImage",           ("str", "str"), "uefi"),
    BuiltinSpec("uefi", "gopWidth",            (), "uefi"),
    BuiltinSpec("uefi", "gopHeight",           (), "uefi"),
    BuiltinSpec("uefi", "gopStride",           (), "uefi"),
    BuiltinSpec("uefi", "gopPixelFormat",      (), "uefi"),
    BuiltinSpec("uefi", "gopFramebuffer",      (), "uefi", unsafe=True),
    BuiltinSpec("uefi", "gopSize",             (), "uefi"),
    BuiltinSpec("uefi", "gopFillRect",         ("i64", "i64", "i64", "i64", "i64"), "uefi"),
    BuiltinSpec("uefi", "allocatePages",       ("i64",), "uefi", unsafe=True),
    BuiltinSpec("uefi", "freePages",           ("i64", "i64"), "uefi", unsafe=True),
    BuiltinSpec("uefi", "exitBootServices",    (), "uefi", unsafe=True),
    BuiltinSpec("uefi", "exitBootServicesMap", ("mut_i64",), "uefi", unsafe=True),
    BuiltinSpec("uefi", "locateProtocol",      ("i64", "i64"), "uefi", unsafe=True),
    BuiltinSpec("uefi", "timeYear",            (), "uefi"),
    BuiltinSpec("uefi", "timeMonth",           (), "uefi"),
    BuiltinSpec("uefi", "timeDay",             (), "uefi"),
    BuiltinSpec("uefi", "timeHour",            (), "uefi"),
    BuiltinSpec("uefi", "timeMinute",          (), "uefi"),
    BuiltinSpec("uefi", "timeSecond",          (), "uefi"),
    BuiltinSpec("uefi", "time",                ("mut_i64",), "uefi"),
    BuiltinSpec("uefi", "writeFile",           ("str", "str"), "uefi"),
    BuiltinSpec("uefi", "removeFile",          ("str",), "uefi"),
    BuiltinSpec("uefi", "mkdir",               ("str",), "uefi"),
    BuiltinSpec("uefi", "listDir",             ("str",), "uefi"),
    BuiltinSpec("uefi", "readFileBytes",       ("str", "mut_u8"), "uefi"),
    BuiltinSpec("uefi", "readFileBytesAt",     ("str", "i64", "mut_u8"), "uefi"),
    BuiltinSpec("uefi", "writeFileBytes",      ("str", "ro_u8", "i64"), "uefi"),
    BuiltinSpec("uefi", "consoleCols",         (), "uefi"),
    BuiltinSpec("uefi", "consoleRows",         (), "uefi"),
    BuiltinSpec("uefi", "gopModeCount",        (), "uefi"),
    BuiltinSpec("uefi", "gopMode",             (), "uefi"),
    BuiltinSpec("uefi", "gopModeWidth",        ("i64",), "uefi"),
    BuiltinSpec("uefi", "gopModeHeight",       ("i64",), "uefi"),
    BuiltinSpec("uefi", "gopSetMode",          ("i64",), "uefi"),
    BuiltinSpec("uefi", "getVar",              ("str",), "uefi"),
    BuiltinSpec("uefi", "setVar",              ("str", "str"), "uefi"),
    BuiltinSpec("uefi", "deleteVar",           ("str",), "uefi"),
    BuiltinSpec("uefi", "secureBoot",          (), "uefi"),
    BuiltinSpec("uefi", "configTable",         ("i64", "i64"), "uefi", unsafe=True),
    BuiltinSpec("uefi", "setWatchdog",         ("i64",), "uefi"),
]


def wrap_program(mods, body_lines):
    lines = [f'import * as {m} from "{m}";' for m in mods]
    lines += [
        "function worker(x: i64): i64 { return x; }",
        "function main() {",
        "    let m_u8: u8[64] = [0; 64];",
        "    let m_u8_2: u8[64] = [0; 64];",
        "    const c_u8: u8[64] = [0; 64];",
        "    const cv_u8 = Vec<u8>.new();",
        "    let m_i64: i64[8] = [0; 8];",
        "    let m_i64_2: i64[8] = [0; 8];",
        "    const c_i64: i64[8] = [0; 8];",
        "    const cv_i64 = Vec<i64>.new();",
    ]
    for b in body_lines:
        lines.append("    " + b)
    lines.append("}")
    return "\n".join(lines) + "\n"


def valid_args_for(arg_kinds):
    # Use distinct mutable buffers when a builtin takes multiple mutable buffers
    # of the same type so the Epic #63 borrow checker accepts the call (#886).
    seen_mut = {}
    out = []
    for k in arg_kinds:
        if k in ("mut_u8", "mut_i64"):
            n = seen_mut.get(k, 0)
            seen_mut[k] = n + 1
            out.append(ARG_KINDS[k][0] if n == 0 else f"{ARG_KINDS[k][0]}_{n + 1}")
        else:
            out.append(ARG_KINDS[k][0])
    return out


def fmt_call(spec, arg_exprs, wrap_unsafe=True):
    call = f"{spec.mod}.{spec.name}({', '.join(arg_exprs)});"
    if spec.unsafe and wrap_unsafe:
        return f"unsafe {{ {call} }}"
    return call


def run_check(compiler, tmpdir, idx, target, source, expect_code, label, forbid_substr=None):
    src_path = tmpdir / f"c_{idx}.lm"
    src_path.write_text(source, encoding="utf-8")
    res = subprocess.run(
        [str(compiler), "check", "--target", target, str(src_path)],
        capture_output=True, text=True, timeout=15,
    )
    out = res.stdout + res.stderr
    if expect_code is None:
        if res.returncode != 0:
            return f"FAIL [{label}] ({target}): expected OK, got rc={res.returncode}:\n{out}"
        return None
    if res.returncode == 0 or f"error[{expect_code}]" not in out:
        return f"FAIL [{label}] ({target}): expected error[{expect_code}], got rc={res.returncode}:\n{out}"
    if forbid_substr and forbid_substr in out:
        return f"FAIL [{label}] ({target}): output unexpectedly contains {forbid_substr!r}:\n{out}"
    return None


def main():
    compiler = Path(sys.argv[1]).resolve()
    uefi_count = sum(1 for s in SPECS if s.mod == "uefi")
    assert uefi_count == 61, f"Expected 61 uefi specs, got {uefi_count}"

    cases = []  # (target, source, expect_code, label, forbid_substr)

    # 1. Batch accepted calls: hosted + pure on x86_64
    hosted_mods = [m for m in ALL_MODULES if m != "uefi"]
    hosted_lines = []
    for s in SPECS:
        if s.target_rule != "uefi":
            hosted_lines.append(fmt_call(s, valid_args_for(s.args)))
            if s.alt_args:
                hosted_lines.append(fmt_call(s, valid_args_for(s.alt_args)))
    cases.append(("x86_64", wrap_program(hosted_mods, hosted_lines), None, "all hosted+pure accepted on x86_64", None))

    # 2. Batch accepted calls: all 61 uefi + all pure builtins on uefi and uefi-arm64
    uefi_mods = sorted({s.mod for s in SPECS if s.target_rule in ("uefi", "pure")})
    uefi_lines = []
    for s in SPECS:
        if s.target_rule in ("uefi", "pure"):
            uefi_lines.append(fmt_call(s, valid_args_for(s.args)))
    uefi_ok_src = wrap_program(uefi_mods, uefi_lines)
    cases.append(("uefi",       uefi_ok_src, None, "all uefi+pure accepted on uefi", None))
    cases.append(("uefi-arm64", uefi_ok_src, None, "all uefi+pure accepted on uefi-arm64", None))

    # 3. Per-builtin negative checks: arity, every arg type, const dest, unsafe, target
    for s in SPECS:
        ok_target = "uefi" if s.target_rule == "uefi" else "x86_64"
        valid = valid_args_for(s.args)

        # 3a. Arity check (E0303): too few args, or 1 arg for 0-arg builtins
        bad_arity = ["1"] if len(s.args) == 0 else valid[:-1]
        cases.append((
            ok_target,
            wrap_program((s.mod,), [fmt_call(s, bad_arity)]),
            "E0303",
            f"{s.mod}.{s.name} arity",
            None,
        ))
        if s.alt_args:
            # Too many args for variadic 1..2 builtins
            too_many = valid_args_for(s.alt_args) + ["1"]
            cases.append((
                ok_target,
                wrap_program((s.mod,), [fmt_call(s, too_many)]),
                "E0303",
                f"{s.mod}.{s.name} too many args",
                None,
            ))

        # 3b. Wrong type in every argument position (E0401)
        for i, k in enumerate(s.args):
            wrong = list(valid)
            wrong[i] = ARG_KINDS[k][1]
            forbid = "fnPtr" if (s.mod == "sync" and s.name == "spawn" and i == 0) else None
            cases.append((
                ok_target,
                wrap_program((s.mod,), [fmt_call(s, wrong)]),
                "E0401",
                f"{s.mod}.{s.name} arg{i} wrong type ({k})",
                forbid,
            ))
        if s.alt_args:
            valid2 = [ARG_KINDS[k][0] for k in s.alt_args]
            for i, k in enumerate(s.alt_args):
                wrong = list(valid2)
                wrong[i] = ARG_KINDS[k][1]
                cases.append((
                    ok_target,
                    wrap_program((s.mod,), [fmt_call(s, wrong)]),
                    "E0401",
                    f"{s.mod}.{s.name} alt arg{i} wrong type ({k})",
                    None,
                ))

        # 3c. Const destination buffer (E0201) for every mut_u8 / mut_i64 argument
        for i, k in enumerate(s.args):
            for cexpr in ARG_KINDS[k][2]:
                bad_mut = list(valid)
                bad_mut[i] = cexpr
                cases.append((
                    ok_target,
                    wrap_program((s.mod,), [fmt_call(s, bad_mut)]),
                    "E0201",
                    f"{s.mod}.{s.name} arg{i} const dest ({cexpr})",
                    None,
                ))

        # 3d. Unsafe requirement (E0101)
        if s.unsafe:
            cases.append((
                ok_target,
                wrap_program((s.mod,), [fmt_call(s, valid, wrap_unsafe=False)]),
                "E0101",
                f"{s.mod}.{s.name} outside unsafe",
                None,
            ))

        # 3e. Target gating (E0501)
        valid_src = wrap_program((s.mod,), [fmt_call(s, valid)])
        if s.target_rule == "uefi":
            cases.append(("x86_64", valid_src, "E0501", f"{s.mod}.{s.name} rejected on x86_64", None))
        elif s.target_rule == "epoll":
            for bad_t in ("windows-x86_64", "macos-x86_64", "uefi", "mbr"):
                cases.append((bad_t, valid_src, "E0501", f"{s.mod}.{s.name} rejected on {bad_t}", None))
        elif s.target_rule == "hosted":
            cases.append(("uefi", valid_src, "E0501", f"{s.mod}.{s.name} rejected on uefi", None))
            cases.append(("mbr",  valid_src, "E0501", f"{s.mod}.{s.name} rejected on mbr", None))

    # Extra explicit checks from #569
    cases.append((
        "arm-cortex-m",
        wrap_program(("tls",), ['tls.close(1);']),
        "E0501",
        "tls.close rejected on arm-cortex-m",
        None,
    ))
    cases.append((
        "x86_64",
        wrap_program(("sync",), ['sync.spawn(123, 0);']),
        "E0401",
        "sync.spawn(123, 0) reports E0401 without fnPtr",
        "fnPtr",
    ))

    failures = []
    workers = min(8, os.cpu_count() or 4)
    with tempfile.TemporaryDirectory() as td:
        tmpdir = Path(td)
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futs = [
                pool.submit(run_check, compiler, tmpdir, idx, t, src, code, lbl, forb)
                for idx, (t, src, code, lbl, forb) in enumerate(cases)
            ]
            for f in futs:
                err = f.result()
                if err:
                    failures.append(err)

    if failures:
        print(f"FAILED {len(failures)} / {len(cases)} builtin sema checks:")
        for err in failures[:20]:
            print(err)
        sys.exit(1)

    print(f"PASS builtins_sema: {len(SPECS)} builtins, {len(cases)} sema checks passed")


if __name__ == "__main__":
    main()
