#!/usr/bin/env python3
"""Checked quote-service handlers over an identical Linux loopback transport."""

import argparse
import contextlib
import csv
import json
import math
import os
from pathlib import Path
import platform
import random
import select
import shutil
import socket
import statistics
import struct
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROWS = 8192
TRANSPORT = "one shared C poll loop, TCP_NODELAY, HTTP/1.1 keep-alive, pipeline depth 1"


def resolve_tool(parser, flag, value):
    if "/" in value or (os.altsep and os.altsep in value):
        path = Path(value).resolve()
        if not path.is_file() or not os.access(path, os.X_OK):
            parser.error(f"{flag}: executable not found: {value}")
        return str(path)
    found = shutil.which(value)
    if not found:
        parser.error(f"{flag}: executable not found on PATH: {value}")
    return os.path.abspath(found)


def build(args, directory):
    rust = [args.rustc, "--edition=2021", "-C", "opt-level=3", "-C", "codegen-units=1"]
    c = ["-O3", "-std=c11", "-Wall", "-Wextra"]
    if not args.portable:
        c += ["-march=native"]
        rust += ["-C", "target-cpu=native"]
    commands = {
        "transport.o": [args.gcc, *c, "-D_POSIX_C_SOURCE=200809L", "-c", "transport.c"],
        "client": [*rust, "client.rs"],
        "luma.o": [args.luma, "build", "--release", "--single-core", "--obj", "handler.lm"],
        "gcc.o": [args.gcc, *c, "-c", "handler.c"],
        "clang.o": [args.clang, *c, "-Wno-unused-command-line-argument", "-c", "handler.c"],
        "rust.a": [*rust, "-C", "panic=abort", "--crate-type=staticlib", "handler.rs"],
    }
    if args.handler_only:
        commands["transport.o"][-1] = "handler_clock.c"
        del commands["client"]
    handlers = ["luma.o", "gcc.o", "clang.o", "rust.a"]
    if args.baseline_luma:
        commands["before.o"] = [args.baseline_luma, *commands["luma.o"][1:]]
        handlers.append("before.o")
    if args.smoke:
        for name, options in [("release.o", ["--release"]), ("debug.o", []),
                              ("debug_sc.o", ["--single-core"])]:
            commands[name] = [args.luma, "build", *options, "--obj", "handler.lm"]
            handlers.append(name)
    for name, cmd in commands.items():
        subprocess.run([*cmd, "-o", directory / name], cwd=HERE, check=True, stdout=subprocess.DEVNULL)
    programs = {}
    for artifact in handlers:
        exe = directory / Path(artifact).stem
        subprocess.run([args.gcc, "-Wl,--gc-sections", directory / "transport.o",
                        directory / artifact, "-ldl", "-lpthread", "-lm", "-o", exe], check=True)
        programs[exe.name] = exe
    return programs, commands


def catalog_file(directory, rng):
    catalog = [(rng.randint(1, 999999), rng.randrange(200)) for _ in range(ROWS)]
    catalog[0] = (1, 0)
    catalog[-1] = (999999, 99)
    (directory / "catalog").write_bytes(b"".join(struct.pack("<qq", *item) for item in catalog))
    return catalog


def request(sku, qty, serial):
    return (f"GET /v1/quote/{sku}?qty={qty} HTTP/1.1\r\nHost: localhost\r\n"
            f"Accept: application/json\r\nX-Request-ID: {serial}\r\n\r\n").encode()


def response(status, record):
    body = json.dumps(record, separators=(",", ":")).encode() + b"\n"
    return (f"HTTP/1.1 {status}\r\nContent-Type: application/json\r\n"
            f"Connection: keep-alive\r\nContent-Length: {len(body)}\r\n\r\n").encode() + body


def quote(catalog, sku, qty, serial):
    frame = request(sku, qty, serial)
    if sku > len(catalog):
        return frame, response("404 Not Found", {"error": "unknown sku"})
    price, stock = catalog[sku - 1]
    return frame, response("200 OK", dict(request_id=serial, sku=sku, quantity=qty,
                                           unit_cents=price, total_cents=price * qty,
                                           stock=stock, available=qty <= stock))


def workload(directory, catalog, rng, count):
    with (directory / "cases").open("wb") as output:
        for serial in range(1, count + 1):
            sku = rng.randint(1, ROWS)
            if rng.randrange(20) == 0:
                sku += ROWS
            for data in quote(catalog, sku, rng.randint(1, 99), serial):
                output.write(struct.pack("<H", len(data)))
                output.write(data)


def pinned(cpus, *cmd):
    return ["taskset", "-c", ",".join(map(str, cpus)), *map(str, cmd)]


@contextlib.contextmanager
def server(exe, cpu, clients, warm, each):
    command = pinned([cpu], exe, exe.parent / "catalog", clients, warm, each)
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        try:
            if not select.select([proc.stdout], [], [], 5)[0]:
                raise RuntimeError(f"{exe.name} did not start")
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError(f"{exe.name} did not start")
            port = int(line)
            if len(list(Path(f"/proc/{proc.pid}/task").iterdir())) != 1:
                raise RuntimeError(f"{exe.name} must run with one worker")
            yield proc, port
        finally:
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)


def totals(proc, expected):
    output, _ = proc.communicate(timeout=5)
    if proc.returncode != 0:
        raise RuntimeError(f"server exited with {proc.returncode}")
    count, cpu, rss = map(int, output.split())
    if count != expected or cpu <= 0 or rss <= 0:
        raise RuntimeError(f"unexpected server totals {output}")
    return cpu, rss


def receive(peer, expected):
    actual = bytearray()
    while len(actual) < len(expected):
        part = peer.recv(len(expected) - len(actual))
        if not part:
            break
        actual.extend(part)
    if actual != expected:
        raise RuntimeError(f"response mismatch\n{actual!r}\n{expected!r}")


def verify(exe, cpu, catalog):
    good = request(1, 1, 1)
    bad = response("400 Bad Request", {"error": "bad request"})
    cases = [quote(catalog, 1, 1, 1), quote(catalog, ROWS, 99, 999999999),
             quote(catalog, ROWS + 1, 2, 91), quote(catalog, 412, 3, 17)]
    cases += [(frame, bad) for frame in [
        good.replace(b"GET", b"POST"), good.replace(b"/quote/", b"/other/"),
        good.replace(b"HTTP/1.1", b"HTTP/1.0"), good.replace(b"Host:", b"Test:"),
        good.replace(b"application/json", b"text/plain"), good.replace(b"ID: 1", b"ID: "),
        request("", 1, 1), request("1X", 3, 1), request(0, 3, 2), request(1, 0, 2),
        request(2, 100, 1), request(1, 1, 1000000000), request(1, 1, "5x"),
    ]]
    # Hold one incomplete header while a second client exchanges a full request.
    with server(exe, cpu, 2, 0, len(cases)) as (proc, port):
        addr = ("127.0.0.1", port)
        with socket.create_connection(addr, 3) as first, socket.create_connection(addr, 3) as second:
            for index, (frame, expected) in enumerate(cases):
                split = len(frame) - 1 if index % 2 == 0 else 6
                first.sendall(frame[:split])
                other, reply = cases[-1 - index]
                second.sendall(other)
                receive(second, reply)
                first.sendall(frame[split:])
                receive(first, expected)
            for peer in (first, second):
                peer.shutdown(socket.SHUT_WR)
                if peer.recv(1):
                    raise RuntimeError("unexpected trailing bytes")
        totals(proc, 2 * len(cases))


def measure(exe, args, clients):
    if args.handler_only:
        command = pinned([args.cpu], exe, args.warmup, args.requests)
        elapsed = int(subprocess.check_output(command, cwd=exe.parent, timeout=30))
        return dict(requests=args.requests, elapsed_ns=elapsed,
                    rps=args.requests * 1e9 / elapsed, ns_per_call=elapsed / args.requests)
    each = args.requests // clients
    with server(exe, args.cpu, clients, args.warmup, each) as (proc, port):
        cmd = pinned(args.client_cpus, exe.parent / "client", port, clients,
                     args.warmup, exe.parent / "cases")
        output = subprocess.check_output(cmd, text=True, timeout=90)
        count, elapsed, p50, p95, p99 = map(int, output.split())
        if count != args.requests or elapsed <= 0 or not 0 < p50 <= p95 <= p99:
            raise RuntimeError(f"unexpected client totals {output}")
        cpu, rss = totals(proc, count + args.warmup * clients)
        return dict(requests=count, elapsed_ns=elapsed, rps=count * 1e9 / elapsed,
                    p50_us=p50 / 1e3, p95_us=p95 / 1e3, p99_us=p99 / 1e3,
                    server_cpu_ns=cpu, cpu_ns_per_request=cpu / count, peak_rss_kib=rss)


def paired(luma, other):
    changes = [100 * (a["rps"] / b["rps"] - 1) for a, b in zip(luma, other)]
    rng = random.Random(27)
    boot = sorted(statistics.median(rng.choices(changes, k=len(changes))) for _ in range(10000))
    return dict(median_pct=statistics.median(changes), interval95_pct=[boot[250], boot[9749]],
                rounds_ahead=sum(delta > 0 for delta in changes))


def options():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="verify every compiler at 1 and 8 clients")
    parser.add_argument("--handler-only", action="store_true",
                        help="time verified handler calls without sockets or client processes")
    parser.add_argument("--luma", default=str(HERE.parents[2] / "build/luma"))
    parser.add_argument("--baseline-luma", help="also run a previous Luma compiler in each round")
    parser.add_argument("--gcc", default=os.environ.get("GCC", "gcc"))
    parser.add_argument("--clang", default=os.environ.get("CLANG", "clang"))
    parser.add_argument("--rustc", default=os.environ.get("RUSTC", "rustc"))
    parser.add_argument("--clients", type=int, nargs="+", choices=(1, 8), default=[1, 8])
    parser.add_argument("--requests", type=int, default=16384, help="total timed requests per sample")
    parser.add_argument("--warmup", type=int, default=128, help="warmups per client")
    parser.add_argument("--rounds", type=int, default=40)
    parser.add_argument("--seed", type=int, default=712)
    parser.add_argument("--portable", action="store_true", help="omit native CPU options from C and Rust")
    parser.add_argument("--budget-us", type=float, default=250, help="p99 latency budget for each round")
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--client-cpus", type=int, nargs="+")
    parser.add_argument("--json", type=Path)
    parser.add_argument("--csv", type=Path, help="write one row per sample in execution order")
    args = parser.parse_args()
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        parser.error("requires Linux x86-64")
    allowed = sorted(os.sched_getaffinity(0))
    if args.cpu is None:
        args.cpu = allowed[0]
    if args.client_cpus is None:
        args.client_cpus = [cpu for cpu in allowed if cpu != args.cpu][:8] or [args.cpu]
    if not set([args.cpu, *args.client_cpus]).issubset(allowed):
        parser.error(f"available CPUs are {allowed}")
    if args.smoke:
        args.clients, args.rounds, args.warmup, args.requests = [1, 8], 1, 2, 64
    if not math.isfinite(args.budget_us) or args.budget_us <= 0:
        parser.error("p99 budget must be positive and finite")
    if len(args.clients) != len(set(args.clients)):
        parser.error("provide each client count once")
    if not 1 <= args.requests <= 1000000 or (
            not args.handler_only and any(args.requests % n for n in args.clients)):
        parser.error("requests must be in 1..1000000 and divisible by every client count")
    if not 1 <= args.warmup <= 10000 or args.rounds < 1:
        parser.error("use 1..10000 warmups per client and at least one round")
    args.luma = resolve_tool(parser, "--luma", args.luma)
    if args.baseline_luma:
        args.baseline_luma = resolve_tool(parser, "--baseline-luma", args.baseline_luma)
    args.gcc = resolve_tool(parser, "--gcc", args.gcc)
    args.clang = resolve_tool(parser, "--clang", args.clang)
    args.rustc = resolve_tool(parser, "--rustc", args.rustc)
    return args


def main():
    args = options()
    transport = "direct calls without sockets" if args.handler_only else TRANSPORT
    print(f"Quote service over {transport}")
    print(f"Handler CPU {args.cpu}" if args.handler_only else
          f"Server CPU {args.cpu}, client CPUs {args.client_cpus}")
    print("Portable builds" if args.portable else "Native CPU flags for C and Rust")
    if not args.smoke and not args.handler_only:
        print(f"Budget per round: p99 <= {args.budget_us:g} us, zero errors")
    if not args.handler_only and args.cpu in args.client_cpus:
        print("Warning: client and server share a logical CPU")
    tools = ["luma", "gcc", "clang", "rustc"]
    if args.baseline_luma:
        tools.append("baseline_luma")
    versions = {name: subprocess.check_output([str(getattr(args, name)), "--version"],
                                              text=True).splitlines()[0]
                for name in tools}
    print(*versions.values(), sep="\n")
    with tempfile.TemporaryDirectory(prefix="luma-quote-") as tmp:
        directory = Path(tmp)
        programs, flags = build(args, directory)
        if args.smoke:
            print("Smoke builds include checked Luma debug and release, with and without --single-core")
        if not args.handler_only:
            catalog = catalog_file(directory, random.Random(args.seed))
            for exe in programs.values():
                verify(exe, args.cpu, catalog)
            print("PASS fragmented requests, concurrent clients, invalid fields and exact 200/400/404 replies")
        report = dict(transport=transport, options=vars(args), versions=versions, flags=flags,
                      platform=platform.platform(), samples=[], medians={}, min_elapsed_ns={}, paired={})
        for clients in ([0] if args.handler_only else args.clients):
            rng = random.Random(args.seed + clients)
            order = list(programs)
            samples = {name: [] for name in order}
            for index in range(args.rounds):
                if index % len(order) == 0:
                    rng.shuffle(order)
                seed = rng.getrandbits(32)
                data = random.Random(seed)
                catalog = catalog_file(directory, data)
                workload(directory, catalog, data, args.requests + max(1, clients) * args.warmup)
                for name in order:
                    sample = measure(programs[name], args, clients)
                    samples[name].append(sample)
                    report["samples"].append(dict(clients=clients, round=index, seed=seed,
                                                  build=name, **sample))
                order = order[1:] + order[:1]
            if args.handler_only:
                print(f"PASS verified {args.requests} timed calls per build per round")
            else:
                print(f"PASS verified {args.requests} timed replies per build per round at concurrency {clients}")
            if args.smoke:
                continue
            if args.handler_only:
                print("Build      min ns/call   median ns/call")
            else:
                print("Build     requests/s    min ms    med ms   p50 us   p95 us   p99 us    CPU ns/req    peak KiB   over budget")
            summary = report["medians"][clients] = {}
            fastest = report["min_elapsed_ns"][clients] = {}
            for name, rows in samples.items():
                m = summary[name] = {key: statistics.median(row[key] for row in rows) for key in rows[0]}
                fastest[name] = min(row["elapsed_ns"] for row in rows)
                if args.handler_only:
                    print(f"{name:8} {fastest[name]/args.requests:13.2f} {m['ns_per_call']:16.2f}")
                    continue
                misses = sum(row["p99_us"] > args.budget_us for row in rows)
                print(f"{name:8} {m['rps']:11,.0f} {fastest[name]/1e6:9.2f} {m['elapsed_ns']/1e6:9.2f} "
                      f"{m['p50_us']:8.2f} {m['p95_us']:8.2f} "
                      f"{m['p99_us']:8.2f} {m['cpu_ns_per_request']:13,.0f} {m['peak_rss_kib']:11,.0f}   "
                      f"{misses}/{args.rounds}")
            if args.rounds >= 4:
                report["paired"][clients] = {}
                for name in samples:
                    if name == "luma":
                        continue
                    delta = paired(samples["luma"], samples[name])
                    report["paired"][clients][name] = delta
                    lo, hi = delta["interval95_pct"]
                    print(f"Luma vs {name} paired rate {delta['median_pct']:+.2f}%, "
                          f"95% interval [{lo:+.2f}%, {hi:+.2f}%]")
        if args.csv:
            with args.csv.open("w", newline="") as output:
                writer = csv.DictWriter(output, fieldnames=report["samples"][0], lineterminator="\n")
                writer.writeheader()
                writer.writerows(report["samples"])
        if args.json:
            args.json.write_text(json.dumps(report, indent=2, default=str) + "\n")


if __name__ == "__main__":
    main()
