"""Compare static HTTP/1.1 GETs on Luma and Elysia with the same loopback client."""

import argparse
from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parents[1]))
from persistent import pinned, require_linux, reserve_ports, run_server
from profiles import c_compiler, compiler_version
BUN = HERE / "node_modules/@oven/bun-linux-x64/bin/bun"
PATTERNS = ["same", "vary", "routes", "fields"]


def options():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server-cpus", type=int, nargs="+", required=True)
    parser.add_argument("--client-cpus", type=int, nargs="+", required=True)
    parser.add_argument("--clients", type=int, default=64)
    parser.add_argument("--depth", type=int, nargs="+", default=[1, 16, 32])
    parser.add_argument("--example", choices=["http_epoll", "http_fast"], default="http_epoll")
    parser.add_argument("--headers", choices=[*PATTERNS, "all"], default="all")
    parser.add_argument("--rounds", type=int, default=6)
    parser.add_argument("--warm-ms", type=int, default=500)
    parser.add_argument("--ms", type=int, default=2000)
    parser.add_argument("--json", type=Path)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    args = parser.parse_args()
    require_linux(parser, "elysia/run.py")
    cpus = args.server_cpus + args.client_cpus
    if len(set(cpus)) != len(cpus) or not set(cpus) <= os.sched_getaffinity(0):
        parser.error("choose distinct, available CPUs")
    if not len(args.server_cpus) <= args.clients <= 256:
        parser.error("choose at least one client per server, up to 256 clients")
    if any(not 1 <= d <= 64 for d in args.depth):
        parser.error("depth must be between 1 and 64")
    if not 1 <= args.rounds or not all(1 <= ms <= 3600000 for ms in (args.warm_ms, args.ms)):
        parser.error("use at least one round and 1–3600000 ms per phase")
    if args.example == "http_fast" and args.headers == "routes":
        parser.error("http_fast serves different bodies on /json and /, so routes requires http_epoll")
    if not BUN.is_file():
        parser.error(f"run npm ci --ignore-scripts in {HERE}")
    return args


@contextmanager
def servers(name, binary, cpus, example):
    ports = [str(p) for p in reserve_ports(len(cpus))]
    with ExitStack() as stack:
        processes = []
        for cpu, port in zip(cpus, ports):
            if name == "luma":
                cmd = [binary, port, "--pipeline" if example == "http_epoll" else "1"]
            else:
                cmd = [BUN, HERE / "server.ts", port, example]
            proc = stack.enter_context(run_server([*pinned(cmd[0], cpu), *cmd[1:]], port))
            processes.append(proc)
        yield ports
        if any(p.poll() is not None for p in processes):
            raise RuntimeError(f"{name} exited during the sample")


def measure(args, tmp, name, depth, headers):
    client_mask = ",".join(map(str, args.client_cpus))
    threads = min(args.clients, len(args.client_cpus))
    with servers(name, tmp / "server", args.server_cpus, args.example) as ports:
        cmd = ["taskset", "-c", client_mask, tmp / "load", str(threads), str(args.clients),
               str(depth), str(args.warm_ms), str(args.ms), str(PATTERNS.index(headers)), *ports]
        count, seconds = subprocess.check_output(
            cmd, timeout=10 + (args.warm_ms + args.ms) / 1000, text=True
        ).split()
    return dict(server=name, requests=int(count), seconds=float(seconds),
                rps=int(count) / float(seconds))


def main():
    args = options()
    cc = c_compiler(os.environ.get("CC", "cc"), "CC")
    versions = {
        "luma": subprocess.check_output([args.luma, "-V"], text=True).strip(),
        "bun": subprocess.check_output([BUN, "--version"], text=True).strip(),
        "elysia": json.loads((HERE / "node_modules/elysia/package.json").read_text())["version"],
        "cc": compiler_version(cc),
        "system": platform.platform(),
        "cpu": next(line.split(":", 1)[1].strip() for line in Path("/proc/cpuinfo").read_text().splitlines()
                    if line.startswith("model name")),
    }
    print(versions, flush=True)
    samples = []
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        subprocess.run([args.luma, "build", "--release", "--single-core",
                        ROOT / "examples" / args.example / "main.lm", "-o", tmp / "server"], check=True)
        flags = ["-DHTTP_FAST"] if args.example == "http_fast" else []
        subprocess.run([*cc, *flags, "-O3", "-Wall", "-Wextra", "-Werror", "-pthread",
                        HERE / "load.c", "-o", tmp / "load"], check=True)
        modes = PATTERNS if args.headers == "all" else [args.headers]
        if args.example == "http_fast":
            modes = [mode for mode in modes if mode != "routes"]
        for depth in args.depth:
            for headers in modes:
                rates = {"luma": [], "elysia": []}
                for i in range(args.rounds):
                    for name in (reversed(rates) if i % 2 else rates):
                        sample = measure(args, tmp, name, depth, headers)
                        rates[name].append(sample["rps"])
                        samples.append(dict(round=i + 1, depth=depth, headers=headers, **sample))
                        print(f"{depth:2} {headers} {i+1} {name:6} {sample['rps']:,.0f} req/s", flush=True)
                for name, values in rates.items():
                    print(f"depth {depth} {headers} {name} median {statistics.median(values):,.0f} "
                          f"min {min(values):,.0f} max {max(values):,.0f} req/s", flush=True)
    if args.json:
        result = {"versions": versions, "options": vars(args), "samples": samples}
        args.json.write_text(json.dumps(result, default=str, indent=2) + "\n")


if __name__ == "__main__":
    main()
