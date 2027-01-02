"""Exercise net.resolve and net.resolve6 with offline Linux DNS servers."""

import argparse
import ipaddress
import os
import platform
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path

SOURCE = """import * as net from "net";
import * as os from "os";
function main() {
    println(net.resolve(os.argStr(1)));
    println(net.resolve6(os.argStr(2)));
}
"""

STUB = "127.0.0.53"
OTHER = "127.0.0.54"
TRAP = "1.1.1.1"
SILENT = "127.0.0.2"
NXDOMAIN = "127.0.0.3"
# The first three respond with SERVFAIL, REFUSED, SERVFAIL respectively.
RETRY = ("127.0.0.4", "127.0.0.5", "127.0.0.6")
ERRORS = {RETRY[0]: 2, RETRY[1]: 5, RETRY[2]: 2, NXDOMAIN: 3}
ANSWERS = ("192.0.2.42", "2001:db8::42")
HOST = "internal.test"
CONF = Path("resolv.conf")


def respond(server, change_config, drop):
    query, peer = server.recvfrom(512)
    address = server.getsockname()[0]
    qtype, qclass = struct.unpack("!HH", query[-4:])
    assert query[12:-4] == b"\x08internal\x04test\0" and qtype in (1, 28) and qclass == 1, query
    if address == SILENT or drop:
        return address, qtype
    if change_config and qtype == 1:
        # Ensure the next lookup in the same process sees the new configuration.
        CONF.write_text(change_config)
    rcode = ERRORS.get(address, 0)
    header = query[:2] + struct.pack("!5H", 0x8180 | rcode, 1, int(rcode == 0), 0, 0)
    answer = b""
    if not rcode:
        data = ipaddress.ip_address(ANSWERS[0] if qtype == 1 else ANSWERS[1]).packed
        answer = struct.pack("!HHHIH", 0xC00C, qtype, qclass, 60, len(data)) + data
    server.sendto(header + query[12:] + answer, peer)
    return address, qtype


def check(command, servers, config, route, expected=ANSWERS, hosts=(HOST, HOST), change_config=None,
          drop_first=False, override=None):
    CONF.write_text(config)
    case = config if len(config) < 256 else f"{len(config)} bytes ending in {config[-32:]}"
    queries = []
    output = bytearray()
    env = os.environ.copy()
    env.pop("LUMA_DNS_SERVER", None)
    if override:
        env["LUMA_DNS_SERVER"] = override
    with subprocess.Popen([*command, *hosts], stdout=subprocess.PIPE, env=env) as child:
        try:
            # Watch the probe as well as UDP so a missing query fails as soon as it exits.
            while True:
                ready, _, _ = select.select([*servers, child.stdout], [], [], 5)
                assert ready, ("DNS timeout", command, case, queries)
                for server in ready:
                    if server is child.stdout:
                        continue
                    queries.append(respond(server, change_config, drop_first and not queries))
                    assert queries == route[:len(queries)], (command, case, queries, route)
                if child.stdout in ready:
                    chunk = os.read(child.stdout.fileno(), 256)
                    if not chunk:
                        break
                    output.extend(chunk)
            child.wait(timeout=2)
            assert child.returncode == 0, (command, case, child.returncode)
        finally:
            if child.poll() is None:
                child.kill()
    assert queries == route, (command, case, queries, route)
    lines = output.decode().splitlines()
    actual = tuple(str(ipaddress.ip_address(s)) if s else "" for s in lines)
    assert actual == expected, (command, case, actual, expected)


def exercise(compiler, target, runner, servers, release):
    flags = ["--release"] if release else []
    Path("probe").unlink(missing_ok=True)
    subprocess.run([compiler, "build", "--target", target, *flags, "probe.lm", "-o", "probe"],
                   check=True, timeout=20)
    command = [*runner, "./probe"]

    def both(config, *addresses, expected=ANSWERS):
        route = [(address, qtype) for qtype in (1, 28) for address in addresses]
        check(command, servers, config, route, expected)

    stub = f"nameserver {STUB}\n"
    both(stub, STUB)
    if target == "linux-arm64":
        check(command, servers, stub, [(OTHER, 1), (OTHER, 28)], override=f"{OTHER}:53")
    check(command, servers, stub, [(STUB, 1), (OTHER, 28)], change_config=f"nameserver {OTHER}")
    malformed = (f"# nameserver {TRAP}\n;nameserver {TRAP}\nsearch example.test\n"
                 f"nameserverX {TRAP}\nnameserver {TRAP}bad\nnameserver 256.0.0.1\n"
                 "nameserver 0001.1.1.1\nnameserver 1.1.01.1\n"
                 f"nameserver {TRAP} extra\nnameserver\nnameserver ::bad::address\n")
    both(malformed + f" \tnameserver\t{OTHER}  # comment\r\n" + stub, OTHER)
    # Check a final line at EOF and a truncated token after an unreachable IPv6 server.
    last_line = f"\nnameserver {STUB}"
    boundary = "nameserver 2001:db8::53\n".ljust(4096 - len(last_line), "#") + last_line
    both(boundary, STUB)
    both(boundary + "9\n", expected=("", ""))
    both(malformed, expected=("", ""))
    both("", expected=("", ""))
    both(f"nameserver {NXDOMAIN}\n" + stub, NXDOMAIN, expected=("", ""))
    failures = [f"nameserver {address}\n" for address in RETRY]
    both("".join(failures[:2]) + malformed + stub, *RETRY[:2], STUB)
    both("".join(failures) + stub, *RETRY, expected=("", ""))
    both("nameserver 192.0.2.1\n" + stub, STUB)  # no route outside loopback
    if any(server.family == socket.AF_INET6 for server in servers):
        both(failures[0] + "nameserver ::1 ; comment\n" + stub, RETRY[0], "::1")
    check(command, servers, stub, [], hosts=ANSWERS)
    check(command, servers, stub, [], expected=("127.0.0.1", "::1"), hosts=("localhost", "LOCALHOST"))
    # Neither an oversized label nor a name over 255 wire bytes should be sent.
    check(command, servers, stub, [], expected=("", ""),
          hosts=("a" * 64 + ".test", ".".join(["b" * 63] * 4)))
    if not release:
        # A dropped datagram retries the same resolver if no alternate exists.
        check(command, servers, stub, [(STUB, 1), (STUB, 1)], hosts=(HOST, ANSWERS[1]), drop_first=True)
        check(command, servers, f"nameserver {SILENT}\n" + stub,
              [(SILENT, 1), (STUB, 1)], hosts=(HOST, ANSWERS[1]))


def run(args):
    with ExitStack() as stack:
        servers = []
        for address in (STUB, OTHER, TRAP, SILENT, *ERRORS, "::1"):
            family = socket.AF_INET6 if address == "::1" else socket.AF_INET
            try:
                server = stack.enter_context(socket.socket(family, socket.SOCK_DGRAM))
                server.bind((address, 53))
            except OSError:
                if family != socket.AF_INET6 or args.require:
                    raise
                print("SKIP IPv6 DNS transport (no IPv6 loopback)")
                continue
            servers.append(server)
        targets = [("linux-arm64" if platform.machine() in ("aarch64", "arm64") else "x86_64", [])]
        if args.qemu:
            targets.append(("linux-arm64", [args.qemu]))
        for target, runner in targets:
            for release in (False, True):
                exercise(args.compiler, target, runner, servers, release)
            print(f"PASS {target} configured DNS in debug and release")


def isolated(args):
    if sys.platform != "linux" or not all(shutil.which(tool) for tool in ("unshare", "ip", "mount")):
        reason = "requires Linux, unshare, ip and mount"
    else:
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / CONF).touch()
            (work / "probe.lm").write_text(SOURCE)
            # All mounts and addresses, including the trap, live only in the child namespaces.
            setup = """mount --bind resolv.conf /etc/resolv.conf
ip link set lo up
ip address add 1.1.1.1/32 dev lo
touch ready
exec "$@"
"""
            cmd = ["unshare", "-Urnm", "--propagation", "private", "--", "sh", "-ec", setup,
                   "dns", sys.executable, Path(__file__).resolve(), args.compiler.resolve(), "--inside"]
            if args.qemu:
                cmd.extend(["--qemu", args.qemu])
            if args.require:
                cmd.append("--require")
            result = subprocess.run(cmd, cwd=work)
            if (work / "ready").exists():
                return result.returncode
            reason = "private network and mount namespaces unavailable"
    if args.require:
        raise SystemExit(reason)
    print(f"SKIP configured DNS ({reason})")
    return 77


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--qemu", help="also run ARM64 output with qemu-aarch64")
    parser.add_argument("--require", action="store_true", help="fail on unavailable namespaces or IPv6")
    parser.add_argument("--inside", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if not args.inside:
        raise SystemExit(isolated(args))
    if not CONF.is_file() or CONF.is_symlink() or not CONF.samefile("/etc/resolv.conf"):
        raise SystemExit("missing private resolver configuration")
    if {name for _, name in socket.if_nameindex()} != {"lo"}:
        raise SystemExit("expected loopback-only network")
    run(args)
