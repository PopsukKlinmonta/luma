"""Linux single-worker loopback benchmark: TCP echo and fixed HTTP/1.1 keep-alive."""

import argparse
from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import platform
import random
import resource
import select
import socket
import statistics
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
WARMUP = 200
SEED = 19


def orders(labels, rounds):
    # Rotate a shuffled permutation so every label occupies each slot once per block.
    rng = random.Random(SEED)
    labels = list(labels)
    for i in range(rounds):
        shift = i % len(labels)
        if shift == 0:
            rng.shuffle(labels)
        yield labels[shift:] + labels[:shift]


def pinned(exe, cpu):
    return [exe] if cpu is None else ["taskset", "-c", str(cpu), exe]


def require_linux(parser, name="This benchmark"):
    if (platform.system() != "Linux" or not hasattr(os, "sched_getaffinity")
            or not hasattr(os, "sched_setaffinity")):
        parser.error(f"{name} requires Linux with CPU affinity support")


def versions(args, include_rust=True):
    info = {"system": platform.platform()}
    if include_rust:
        info["rust"] = subprocess.check_output(["rustc", "--version"], text=True).strip()
    for name, compiler in (("Luma", getattr(args, "luma", None)),
                           ("Before", getattr(args, "baseline", None))):
        if compiler:
            info[name] = subprocess.check_output([compiler.resolve(), "--version"], text=True).strip()
    return info


def reserve_ports(count=1):
    with ExitStack() as stack:
        sockets = [stack.enter_context(socket.socket()) for _ in range(count)]
        for sock in sockets:
            sock.bind(("127.0.0.1", 0))
        return [sock.getsockname()[1] for sock in sockets]


@contextmanager
def run_server(cmd, port=None, *, stdout=subprocess.DEVNULL, wait="connect",
               timeout=10, probe=None, cpu_pid=None, keep_conn=False, graceful=False):
    """Start a server process, wait until it is ready, and stop it cleanly on exit."""
    with subprocess.Popen(cmd, stdout=stdout) as proc:
        conn = None
        try:
            if cpu_pid is not None:
                os.sched_setaffinity(proc.pid, {cpu_pid})
            if wait == "ready":
                if not select.select([proc.stdout], [], [], timeout)[0] or proc.stdout.readline() != b"ready\n":
                    raise RuntimeError(f"{cmd} failed to listen on port {port}")
            elif wait == "connect":
                deadline = time.monotonic() + timeout
                while True:
                    if proc.poll() is not None:
                        raise RuntimeError(f"{cmd} exited during startup")
                    try:
                        conn = socket.create_connection(("127.0.0.1", int(port)), timeout=min(5, timeout))
                        break
                    except OSError:
                        if time.monotonic() >= deadline:
                            raise RuntimeError(f"{cmd} failed to start on port {port}")
                        time.sleep(0.005)
                if keep_conn:
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                else:
                    with conn:
                        if probe is not None:
                            request, expected = probe
                            conn.sendall(request)
                            with conn.makefile("rb") as stream:
                                if stream.read(len(expected) + 1) != expected:
                                    raise RuntimeError(f"{cmd} failed response or EOF check")
                    conn = None
            if keep_conn:
                with conn:
                    yield proc, conn
                conn = None
            else:
                yield proc
            if graceful and proc.wait(timeout=5):
                raise RuntimeError(f"{cmd} failed")
        finally:
            if conn is not None:
                conn.close()
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def sample(server, client, case, args, rust_spin):
    port = str(reserve_ports(1)[0])
    cmd = pinned(server, args.cpu) + [port, str(WARMUP + args.requests), case]
    if rust_spin is not None:
        cmd.append(str(rust_spin))
    with run_server(cmd, port, stdout=subprocess.PIPE, wait="ready", timeout=5) as proc:
        client_cmd = pinned(client, args.client_cpu) + [
            port, str(args.requests), case, str(WARMUP), "client", str(args.gap_us)
        ]
        elapsed, p99 = map(
            int,
            subprocess.check_output(
                client_cmd, timeout=60 + (args.requests + WARMUP) * args.gap_us / 1e6
            ).split(),
        )
        # The client has been reaped. Waiting for the server adds its full
        # lifetime CPU time to RUSAGE_CHILDREN, including warmup and startup.
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
        if proc.wait(timeout=5):
            raise RuntimeError(f"{server} failed")
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        cpu = after.ru_utime - before.ru_utime + after.ru_stime - before.ru_stime
        switches = after.ru_nvcsw - before.ru_nvcsw
        return elapsed, p99, cpu * 1e6 / (WARMUP + args.requests), switches


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=HERE.parents[2] / "build/luma")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--rounds", type=int, default=12)
    parser.add_argument("--requests", type=int, default=10000)
    parser.add_argument("--cpu", type=int, help="pin server to this CPU")
    parser.add_argument("--client-cpu", type=int)
    parser.add_argument("--auto", action="store_true", help="also run Luma with --tcp-spin auto")
    parser.add_argument("--baseline-auto", action="store_true",
                        help="also test --tcp-spin auto with the baseline compiler")
    parser.add_argument("--gap-us", type=int, default=0,
                        help="busy-wait on the client CPU between requests (0..1000 microseconds)")
    parser.add_argument("--spin", type=int, default=0,
                        help="Also compare Luma and Rust with up to N nonblocking probes per receive")
    parser.add_argument("--json", type=Path, metavar="FILE")
    args = parser.parse_args()
    require_linux(parser, "persistent.py")
    if not 1 <= args.requests <= 1000000 or args.rounds < 1 or not 0 <= args.spin <= 128:
        parser.error("use 1..1000000 requests, positive rounds and 0..128 probes")
    if not 0 <= args.gap_us <= 1000:
        parser.error("use a client gap of 0..1000 microseconds")
    if args.gap_us and (args.cpu is None or args.client_cpu is None):
        parser.error("pin both CPUs when using --gap-us")
    if args.baseline_auto and not args.baseline:
        parser.error("--baseline-auto requires --baseline")
    for cpu in (args.cpu, args.client_cpu):
        if cpu is not None and cpu not in os.sched_getaffinity(0):
            parser.error(f"CPU {cpu} is unavailable")
    if args.cpu is not None and args.cpu == args.client_cpu:
        parser.error("choose separate server and client CPUs")

    info = versions(args)
    print(info, flush=True)
    compilers = {"Luma": args.luma}
    if args.baseline:
        compilers["Before"] = args.baseline
    if args.spin:
        compilers["Luma-spin"] = args.luma
    if args.auto:
        compilers["Luma-auto"] = args.luma
    if args.baseline_auto:
        compilers["Before-auto"] = args.baseline
    samples = []
    with tempfile.TemporaryDirectory() as tmp:
        rust = Path(tmp) / "rust"
        subprocess.run(["rustc", "-O", "-C", "target-cpu=native", HERE / "persistent.rs",
                        "-o", rust], check=True, timeout=120)
        servers = {"Rust": (rust, 0)}
        if args.spin:
            servers["Rust-spin"] = (rust, args.spin)
        for label, compiler in compilers.items():
            exe = Path(tmp) / label
            flags = []
            if label == "Luma-spin":
                flags = ["--tcp-spin", str(args.spin)]
            elif label in ("Luma-auto", "Before-auto"):
                flags = ["--tcp-spin", "auto"]
            subprocess.run([compiler.resolve(), "build", "--release", "--single-core", *flags,
                            HERE / "persistent.lm", "-o", exe],
                           check=True, stdout=subprocess.DEVNULL, timeout=120)
            servers[label] = exe, None
        for case in ("tcp", "http"):
            results = {label: [] for label in servers}
            unit = "round trips/s" if case == "tcp" else "req/s"
            for i, order in enumerate(orders(servers, args.rounds), 1):
                for slot, label in enumerate(order, 1):
                    exe, rust_spin = servers[label]
                    ns, p99, cpu_us, switches = sample(exe, rust, case, args, rust_spin)
                    rate = args.requests * 1e9 / ns
                    results[label].append((rate, p99 / 1000, cpu_us))
                    samples.append(dict(case=case, round=i, slot=slot, server=label,
                                        responses=args.requests, elapsed_ns=ns, rate=rate,
                                        unit=unit, p99_ns=p99, server_cpu_us_per_exchange=cpu_us,
                                        server_voluntary_context_switches=switches))
            for label, values in results.items():
                rate, p99, cpu = map(statistics.median, zip(*values))
                print(f"{case:4} {label:9} median {rate:,.0f} {unit}, p99 {p99:.2f} us, "
                      f"server CPU {cpu:.2f} us/exchange", flush=True)
    if args.json:
        report = dict(options=vars(args), info=info, seed=SEED, warmup=WARMUP, samples=samples)
        args.json.write_text(json.dumps(report, default=str, indent=2) + "\n")


if __name__ == "__main__":
    main()
