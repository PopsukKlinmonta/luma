#!/usr/bin/env python3
"""Integration test: event-driven non-blocking epoll TCP server in Luma handling 128 concurrent clients."""

import concurrent.futures
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SERVER_SRC = """\
import * as net from "net";
import * as os from "os";

function main() {
    let port = 0;
    let u1Port = 0;
    let u2Port = 0;
    try {
        port = i64.parse(os.argStr(1))?;
        u1Port = i64.parse(os.argStr(2))?;
        u2Port = i64.parse(os.argStr(3))?;
    } catch (e) {
        os.exit(3);
    }
    const srv = net.tcpListen("127.0.0.1", port);
    if (srv < 0) {
        os.exit(2);
    }
    net.setNonBlocking(srv);
    const ep = net.epollCreate();
    let events: i64[64] = [0; 64];

    // An idle UDP socket is writable only. Exercise IN | OUT, remove OUT,
    // then restore OUT with edge triggering and delete it while writable.
    const udp = net.udpBind("127.0.0.1", 0);
    assert(udp >= 0);
    assert(net.epollAdd(ep, udp, 5) == 0);
    assert(net.epollWait(ep, events, 500) == 1 && events[0] == udp);
    assert(net.epollMod(ep, udp, 1) == 0);
    assert(net.epollWait(ep, events, 0) == 0);
    assert(net.epollMod(ep, udp, 2147483652) == 0);
    assert(net.epollWait(ep, events, 500) == 1 && events[0] == udp);
    assert(net.epollMod(ep, udp, 4) == 0);
    assert(net.epollDel(ep, udp) == 0);
    assert(net.epollWait(ep, events, 0) == 0);
    assert(net.epollDel(-1, udp) < 0);
    net.close(udp);

    // #527: a UDP socket that is both readable and writable (mask 5) must appear once;
    // two such sockets must yield count 2 with two distinct descriptors.
    const u1 = net.udpBind("127.0.0.1", u1Port);
    const u2 = net.udpBind("127.0.0.1", u2Port);
    assert(u1 >= 0 && u2 >= 0);
    assert(net.epollAdd(ep, u1, 5) == 0);
    net.udpSendTo(u1, "127.0.0.1", u1Port, "hi");
    assert(net.waitReadable(u1, 500) > 0);
    assert(net.epollWait(ep, events, 500) == 1 && events[0] == u1);
    assert(net.epollAdd(ep, u2, 5) == 0);
    net.udpSendTo(u2, "127.0.0.1", u2Port, "yo");
    assert(net.waitReadable(u2, 500) > 0);
    const n2 = net.epollWait(ep, events, 500);
    assert(n2 == 2 && events[0] != events[1]);
    assert((events[0] == u1 && events[1] == u2) || (events[0] == u2 && events[1] == u1));
    assert(net.epollDel(ep, u1) == 0);
    assert(net.epollDel(ep, u2) == 0);
    net.close(u1);
    net.close(u2);

    net.epollAdd(ep, srv, 1);
    let served = 0;
    while (served < 128) {
        const n = net.epollWait(ep, events, 5000);
        if (n <= 0) {
            break;
        }
        for (let i of 0..n) {
            const fd = events[i];
            if (fd == srv) {
                while (true) {
                    const cli = net.tcpAccept(srv);
                    if (cli < 0) {
                        break;
                    }
                    net.setNonBlocking(cli);
                    net.epollAdd(ep, cli, 1);
                }
            } else {
                const msg = net.recv(fd, 1024);
                if (msg.len() == 0) {
                    net.epollDel(ep, fd);
                    net.close(fd);
                } else {
                    net.send(fd, `ECHO:${msg}`);
                    net.epollDel(ep, fd);
                    net.close(fd);
                    served += 1;
                }
            }
        }
    }
    net.close(ep);
    net.close(srv);
    println(`served=${served}`);
}
"""


def find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def client_call(port: int, idx: int) -> None:
    payload = f"client-{idx}".encode()
    expected = f"ECHO:client-{idx}".encode()
    for _ in range(30):
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
                s.sendall(payload)
                got = b""
                while len(got) < len(expected):
                    chunk = s.recv(1024)
                    if not chunk:
                        break
                    got += chunk
                assert got == expected, f"client {idx}: expected {expected!r}, got {got!r}"
                return
        except ConnectionRefusedError:
            time.sleep(0.02)
    raise AssertionError(f"client {idx}: could not connect to port {port}")


def main() -> None:
    luma = "./build/luma"
    target = None
    runner = None
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        if args[i] == "--target" and i + 1 < len(args):
            target = args[i + 1]
            i += 2
        elif args[i] == "--runner" and i + 1 < len(args):
            runner = args[i + 1]
            i += 2
        else:
            luma = args[i]
            i += 1
    with tempfile.TemporaryDirectory(prefix="luma_epoll_") as tmp:
        src = Path(tmp) / "server.lm"
        exe = Path(tmp) / "server"
        src.write_text(SERVER_SRC, encoding="utf-8")
        build_cmd = [luma, "build", "--release"]
        if target:
            build_cmd += ["--target", target]
        build_cmd += [str(src), "-o", str(exe)]
        subprocess.run(build_cmd, check=True, stdout=subprocess.DEVNULL)
        port = find_free_port()
        u1_port = find_free_port()
        u2_port = find_free_port()
        while u2_port == u1_port:
            u2_port = find_free_port()
        run_cmd = ([runner] if runner else []) + [str(exe), str(port), str(u1_port), str(u2_port)]
        proc = subprocess.Popen(run_cmd,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            with concurrent.futures.ThreadPoolExecutor(max_workers=32) as pool:
                futs = [pool.submit(client_call, port, i) for i in range(128)]
                for f in futs:
                    f.result()
            out, err = proc.communicate(timeout=15)
            assert proc.returncode == 0, f"server rc={proc.returncode}, err={err!r}"
            assert out.strip() == "served=128", f"unexpected server output: {out!r}"
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
    label = target or "host"
    print(f"PASS epoll non-blocking server ({label}) handled 128 concurrent clients cleanly!")


if __name__ == "__main__":
    main()
