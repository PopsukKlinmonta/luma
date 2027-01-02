#!/usr/bin/env python3
"""Receiver-specific completion in analyzed and partially typed documents."""

import subprocess
import sys
import tempfile
from pathlib import Path

from lsp_test import recv_msg, send_msg


def main():
    compiler = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"
    with tempfile.TemporaryDirectory() as tmp, subprocess.Popen(
        [compiler, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE
    ) as proc:
        uri = (Path(tmp) / "main.lm").as_uri()
        send_msg(proc, {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                        "params": {"capabilities": {}}})
        assert recv_msg(proc)["id"] == 1

        def complete(source, expected, kind=2, incomplete=False, methods=""):
            before, after = source.split("|")
            send_msg(proc, {"jsonrpc": "2.0", "method": "textDocument/didOpen",
                            "params": {"textDocument": {"uri": uri, "version": 1,
                                       "languageId": "luma", "text": before + after}}})
            diagnostics = recv_msg(proc)["params"]["diagnostics"]
            if not incomplete:
                assert not diagnostics, diagnostics
            line = before.rsplit("\n", 1)[-1]
            position = {"line": before.count("\n"), "character": len(line.encode("utf-16-le")) // 2}
            send_msg(proc, {"jsonrpc": "2.0", "id": 2, "method": "textDocument/completion",
                            "params": {"textDocument": {"uri": uri}, "position": position}})
            items = recv_msg(proc)["result"]
            wanted = [(name, kind) for name in expected.split()]
            wanted.extend((name, 2) for name in methods.split())
            assert sorted((i["label"], i["kind"]) for i in items) == sorted(wanted), (source, items)
            send_msg(proc, {"jsonrpc": "2.0", "method": "textDocument/didClose",
                            "params": {"textDocument": {"uri": uri}}})
            assert recv_msg(proc)["params"]["diagnostics"] == []

        sockets = 'import * as sockets from "net";\nfunction main() { '
        network = ("tcpListen tcpListenReuse tcpAccept tcpConnect send sendBytes copyBytes copyRange findHeaderEnd "
                   "readU32BE writeU32BE readU64BE writeU64BE readU32LE writeU32LE readU64LE writeU64LE readU16LE writeU16LE readU16BE writeU16BE "
                   "eqBytes recv recvBytes close udpBind udpSendTo udpRecv udpRecvFrom udpSendToBytes udpRecvBatch udpSendBatch "
                   "waitReadable setNonBlocking epollCreate epollAdd epollMod epollDel epollWait peerIpv4 localPort shutdown "
                   "resolve resolve6 tcpListen6 tcpConnect6 udpBind6 udpSendTo6 udpRecvFrom6 udpSendToBytes6")
        complete(sockets + "sockets.| }", network, 3, incomplete=True)
        complete(sockets + "println(sockets.wa|itReadable(0, 1)); }", network, 3)
        complete(sockets + "const sockets = 1; sockets.| }", "toString", incomplete=True)
        complete(sockets + "other.sockets.| }", "", incomplete=True)
        complete('import { sqrt } from "math";\nfunction main() { sqrt.| }', "", incomplete=True)
        complete('import * as m from "math";\nfunction main() { m.| }', "sqrt abs floor ceil round trunc min max isNaN isInf fmod sin cos tan exp ln log2 log10 pow atan atan2 asin acos pi e", 3, incomplete=True)
        structs = "struct Car { wheels: i64 }\nstruct Fruit { apples: i64; pears: i64 }\n"
        start = structs + "function main() {\n    const item = Fruit { apples: 1, pears: 2 };\n"
        complete(start + "    println(item.|apples);\n}", "apples pears", 5)
        complete(start + '    println("🍎ภาษา"); println(item.|apples);\n}', "apples pears", 5)
        complete(start + "    println(item.ap|ples);\n}", "apples pears", 5)
        complete(start + "    item.|\n}", "apples pears", 5, incomplete=True)
        complete(start + "    missing.|\n}", "", incomplete=True)
        complete(start + "    println(item.wheels.|bad);\n}", "", incomplete=True)
        complete(start + "    const v: Missing = 1; v.|\n}", "", incomplete=True)
        complete(start + "    if (true) { let item = Car { wheels: 4 }; } item.|\n}",
                 "apples pears", 5, incomplete=True)
        complete(structs + "function f(item: Car) {}\nfunction main() { item.| }",
                 "", incomplete=True)
        complete(structs + "function f(item: Car) { println(item.|wheels); }", "wheels", 5)
        complete("struct Car { wheels: i64; function count(self): i64 { return self.wheels; } }\n"
                 "impl Car { function drive(self) {} function make() {} }\n"
                 "struct Other { x: i64; function unrelated(self) {} }\n"
                 "function check(c: Car) { println(c.|count()); }",
                 "wheels", 5, methods="count drive")
        collection = "len map filter reduce fold forEach any all find"
        vec_ro = ("cap isEmpty sum includes indexOf lastIndexOf join some every "
                  "toReversed concat slice flatMap findIndex " + collection)
        vector = "push pop clear sort reverse fill " + vec_ro
        complete("function main() { let v = Vec<i64>.new(); v.|push(1); }", vector)
        complete("function main() { let v = Vec<i64>.new(); v.| }", vector, incomplete=True)
        complete("function main() { const v = Vec<i64>.new(); println(v.|len()); }", vec_ro)
        complete("function main() { const v = Vec<i64>.new(); v.| }", vec_ro, incomplete=True)
        shadow = "function main() { const v = Vec<i64>.new(); if (true) { let v = 1; } "
        complete(shadow + "println(v.|len()); }", vec_ro)
        complete(shadow + "v.| }", vec_ro, incomplete=True)
        complete("function main() { let v = Vec<i64>.new(); if (true) { const v = 1; } v.| }",
                 vector, incomplete=True)
        complete("function main() { const n = 1; println(n.|toString()); }", "toString")
        for value in ("1", "true", "false", "1.5"):
            complete(f"function main() {{ const n = {value}; n.| }}", "toString", incomplete=True)
        complete("function main() { let a: i64[2] = [1, 2]; println(a.|len()); }", collection)
        complete("function f(a: readonly i64[]) { println(a.|len()); }", collection)
        complete("function f(x: i64?) { println(x.|unwrapOr(0)); }", "map unwrapOr")
        complete('function main() { const s = "apple"; println(s.|trim()); }',
                 "len slice indexOf lastIndexOf trim trimStart trimEnd split replace replaceAll "
                 "toUpper toLower toUpperCase toLowerCase repeat padStart padEnd charAt charCodeAt "
                 "contains includes startsWith endsWith toString")
        complete("function main() { let m = Map<str, i64>.new(); println(m.|len()); }",
                 "set get has remove len isEmpty clear")
        complete("function main() { let s = Set<i64>.new(); println(s.|len()); }",
                 "add has remove len isEmpty clear")
        complete("function main() { let b = StringBuilder.new(); println(b.|len()); }",
                 "append appendByte appendInt len isEmpty clear toString")
        send_msg(proc, {"jsonrpc": "2.0", "id": 3, "method": "shutdown", "params": None})
        assert recv_msg(proc)["id"] == 3
        send_msg(proc, {"jsonrpc": "2.0", "method": "exit", "params": {}})
        assert proc.wait(timeout=5) == 0
    print("PASS LSP receiver-specific completion")


if __name__ == "__main__":
    main()
