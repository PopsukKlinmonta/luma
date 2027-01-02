"""Measure net.recv(...).len() over a local stream with a checked byte total."""

import argparse
import json
from pathlib import Path
import os
import socket
import statistics
import subprocess
import tempfile
import time

from persistent import HERE, SEED, orders, pinned, require_linux, versions

SOURCE = '''import * as net from "net";
function main() {{
    let total = 0;
    while (true) {{
        const n = net.recv(0, {limit}).len();
        if (n == 0) {{ break; }}
        total += n;
    }}
    println(total);
}}
'''


def sample(exe, cpu, data):
    tx, rx = socket.socketpair()
    with tx, rx:
        tx.settimeout(10)
        start = time.perf_counter_ns()
        with subprocess.Popen(pinned(exe, cpu), stdin=rx, stdout=subprocess.PIPE) as proc:
            try:
                rx.close()
                tx.sendall(data)
                tx.shutdown(socket.SHUT_WR)
                out, _ = proc.communicate(timeout=10)
                elapsed = time.perf_counter_ns() - start
                if proc.returncode or out != f"{len(data)}\n".encode():
                    raise RuntimeError(f"{exe} returned {proc.returncode} with {out!r}")
            finally:
                if proc.poll() is None:
                    proc.kill()
        return elapsed / 1e6


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=HERE.parents[2] / "build/luma")
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=40)
    parser.add_argument("--cpu", type=int, required=True)
    parser.add_argument("--client-cpu", type=int, required=True)
    parser.add_argument("--json", type=Path, metavar="FILE")
    args = parser.parse_args()
    require_linux(parser, "recv_length.py")
    if args.rounds < 1 or args.cpu == args.client_cpu or not {args.cpu, args.client_cpu} <= os.sched_getaffinity(0):
        parser.error("choose a positive round count and two distinct available CPUs")
    compilers = {"Before": args.baseline.resolve(), "Luma": args.luma.resolve()}
    info = versions(args, include_rust=False)
    print(info, flush=True)
    os.sched_setaffinity(0, {args.client_cpu})
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for limit in (4, 64, 1024):
            data = b"x" * (32768 * limit)
            (work / "direct.lm").write_text(SOURCE.format(limit=limit))
            results = {name: [] for name in compilers}
            sizes = {}
            for name, cc in compilers.items():
                subprocess.run([cc, "build", "--release", "--single-core", "direct.lm", "-o", name],
                               cwd=work, check=True, stdout=subprocess.DEVNULL)
                sizes[name] = (work / name).stat().st_size
            for index, order in enumerate(orders(compilers, args.rounds + 2)):
                for slot, name in enumerate(order, 1):
                    elapsed = sample(work / name, args.cpu, data)
                    if index >= 2:
                        results[name].append(elapsed)
                        rows.append(dict(limit=limit, round=index - 1, slot=slot,
                                         compiler=name, bytes=sizes[name], elapsed_ms=elapsed))
            for name, times in results.items():
                print(f"{limit:4} {name:6} {sizes[name]} bytes, "
                      f"min {min(times):.3f} ms, median {statistics.median(times):.3f} ms")
    if args.json:
        report = dict(options=vars(args), info=info, seed=SEED, warmup=2, samples=rows)
        args.json.write_text(json.dumps(report, default=str, indent=2) + "\n")


if __name__ == "__main__":
    main()
