#!/usr/bin/env python3
"""Reproduce the Strings, HTTP, and TCP measurements in this directory.

Builds each supplied Luma compiler against the same source program with
`--release --single-core`, runs shuffled paired rounds after warmups, checks
complete outputs, and writes JSON with the same schema as `samples/*.json`.
"""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import random
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
sys.path.insert(0, str(ROOT / "bench/compare"))
from profiles import c_compiler
RSS_C = ROOT / "bench/bench20/linux_rss.c"
LOAD_C = ROOT / "bench/compare/http/elysia/load.c"
HTTP_FAST = ROOT / "examples/http_fast/main.lm"
RETAINED_LM = HERE / "retained.lm"
READER_LM = HERE / "reader.lm"

N_CHURN = 200_000
EXPECTED_CHURN = (
    f"{sum(30 + len(str(i)) for i in range(N_CHURN))}\n"
    f"item_{N_CHURN - 1}_payload_0123456789abcdef\n"
).encode()
EXPECTED_RETAINED = b"0\n100000\n199999\n"

CHURN_SRC = f"""function main() {{
    let total: i64 = 0;
    let last = "";
    for (let i: i64 = 0; i < {N_CHURN}; i = i + 1) {{
        let s = "item_" + i.toString() + "_payload_0123456789abcdef";
        last = s;
        total = total + (s.len() as i64);
    }}
    println(total);
    println(last);
}}
"""

HTTP_CASES = {
    "same-64": (0, 64),
    "vary-64": (1, 64),
    "fields-64": (3, 64),
    "same-1": (0, 1),
}


def pin_cmd(cpus, cmd):
    if cpus is None:
        return [str(c) for c in cmd]
    if shutil.which("taskset") is None:
        raise RuntimeError("taskset is required when CPU pinning is requested")
    return ["taskset", "-c", str(cpus), *[str(c) for c in cmd]]


def collect_compilers(args):
    compilers = {}
    if args.release:
        compilers["release"] = Path(args.release).resolve()
    if args.base:
        compilers["base"] = Path(args.base).resolve()
    compilers["next"] = Path(args.next).resolve()
    for name, path in compilers.items():
        if not path.is_file():
            raise SystemExit(f"compiler '{name}' not found: {path}")
    return compilers


def compile_luma(compiler, source, out_bin):
    subprocess.run(
        [str(compiler), "build", "--release", "--single-core", str(source), "-o", str(out_bin)],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    return out_bin.stat().st_size


def run_strings(args):
    compilers = collect_compilers(args)
    rng = random.Random(args.seed)
    cc = c_compiler(os.environ.get("CC", "cc"), "CC")
    result = {}

    with tempfile.TemporaryDirectory(prefix="luma-strings-") as td:
        tmp = Path(td)
        rss_bin = tmp / "linux_rss"
        subprocess.run([*cc, "-O2", str(RSS_C), "-o", str(rss_bin)], check=True)
        churn_lm = tmp / "churn.lm"
        churn_lm.write_text(CHURN_SRC, encoding="utf-8")

        workloads = [
            ("churn", churn_lm, EXPECTED_CHURN),
            ("retained", RETAINED_LM, EXPECTED_RETAINED),
        ]
        for wname, src, expected in workloads:
            bins = {}
            sizes = {}
            for label, comp in compilers.items():
                out_bin = tmp / f"{wname}_{label}"
                sizes[label] = compile_luma(comp, src, out_bin)
                bins[label] = out_bin

            run_ms = {label: [] for label in compilers}
            run_rss_kib = {label: [] for label in compilers}
            labels = list(compilers.keys())

            def run_once(label):
                cmd = pin_cmd(args.cpu, [rss_bin, bins[label]])
                proc = subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                if proc.stdout != expected:
                    raise RuntimeError(
                        f"{wname}/{label} output mismatch: got {proc.stdout[:120]!r}, expected {expected!r}"
                    )
                _, ms_s, rss_s = proc.stderr.decode().splitlines()[-1].split()
                rss_val = int(rss_s)
                if sys.platform == "darwin":
                    rss_val = rss_val // 1024
                return float(ms_s), rss_val

            for _ in range(args.warmups):
                for label in labels:
                    run_once(label)

            for _ in range(args.rounds):
                order = list(labels)
                rng.shuffle(order)
                for label in order:
                    ms, rss = run_once(label)
                    run_ms[label].append(ms)
                    run_rss_kib[label].append(rss)

            result[wname] = {
                "bytes": sizes,
                "run_ms": run_ms,
                "run_rss_kib": run_rss_kib,
            }

    Path(args.output).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


@contextmanager
def http_server(binary, cpu):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        address = probe.getsockname()
    port = str(address[1])
    cmd = pin_cmd(cpu, [binary, port, "1"])
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 10.0
        while True:
            if proc.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError(f"http_fast failed to start on port {port}")
            try:
                with socket.create_connection(address, timeout=1.0):
                    break
            except OSError:
                time.sleep(0.01)
        yield port
        if proc.poll() is not None:
            raise RuntimeError("http_fast exited during measurement")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def run_http(args):
    compilers = collect_compilers(args)
    rng = random.Random(args.seed)
    cc = c_compiler(os.environ.get("CC", "cc"), "CC")
    cases = args.cases

    with tempfile.TemporaryDirectory(prefix="luma-http-") as td:
        tmp = Path(td)
        load_bin = tmp / "load"
        subprocess.run([*cc, "-DHTTP_FAST", "-O3", "-pthread", str(LOAD_C), "-o", str(load_bin)], check=True)

        bins = {}
        sizes = {}
        for label, comp in compilers.items():
            out_bin = tmp / f"http_fast_{label}"
            sizes[label] = compile_luma(comp, HTTP_FAST, out_bin)
            bins[label] = out_bin

        replies_per_second = {case: {label: [] for label in compilers} for case in cases}
        labels = list(compilers.keys())

        for case in cases:
            pat_idx, depth = HTTP_CASES[case]
            for _ in range(args.rounds):
                order = list(labels)
                rng.shuffle(order)
                for label in order:
                    with http_server(bins[label], args.server_cpu) as port:
                        cmd = pin_cmd(
                            args.client_cpus,
                            [
                                load_bin,
                                str(args.threads),
                                str(args.clients),
                                str(depth),
                                str(args.warm_ms),
                                str(args.ms),
                                str(pat_idx),
                                port,
                            ],
                        )
                        out = subprocess.check_output(
                            cmd, timeout=15 + (args.warm_ms + args.ms) / 1000.0, text=True
                        )
                    count_s, sec_s = out.split()
                    replies_per_second[case][label].append(int(count_s) / float(sec_s))

    result = {"bytes": sizes, "replies_per_second": replies_per_second}
    Path(args.output).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def tcp_round(reader_bin, total_bytes, limit, receiver_cpu, sender_cpu):
    chunk = b"x" * (1024 * 1024)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    addr = srv.getsockname()

    sender = socket.create_connection(addr)
    receiver, _ = srv.accept()
    srv.close()

    r_fd = receiver.fileno()
    os.set_inheritable(r_fd, True)
    cmd = pin_cmd(receiver_cpu, [reader_bin, str(r_fd), str(total_bytes), str(limit)])

    proc = subprocess.Popen(
        cmd,
        pass_fds=(r_fd,),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    receiver.close()

    send_err = []

    def send_all():
        try:
            if sender_cpu is not None and hasattr(os, "sched_setaffinity"):
                os.sched_setaffinity(0, {int(sender_cpu)})
            rem = total_bytes
            while rem > 0:
                n = len(chunk) if rem >= len(chunk) else rem
                sender.sendall(chunk if n == len(chunk) else chunk[:n])
                rem -= n
            sender.shutdown(socket.SHUT_WR)
        except Exception as exc:
            send_err.append(exc)

    reaped = False
    try:
        ready = proc.stdout.readline()
        if ready.strip() != b"ready":
            err_out = proc.stderr.read().decode(errors="replace")
            raise RuntimeError(f"reader did not signal ready: got {ready!r}, stderr={err_out!r}")

        t0 = time.perf_counter()
        writer = threading.Thread(target=send_all, daemon=True)
        writer.start()
        count_line = proc.stdout.readline()
        wall_ms = (time.perf_counter() - t0) * 1000.0
        writer.join(timeout=30)
        if send_err:
            raise send_err[0]
        _, status, rusage = os.wait4(proc.pid, 0)
        reaped = True
        proc.returncode = os.waitstatus_to_exitcode(status)
        if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
            err_out = proc.stderr.read().decode(errors="replace")
            raise RuntimeError(f"reader failed with status {status}: {err_out}")
        got = int(count_line.strip())
        if got != total_bytes:
            raise RuntimeError(f"reader printed {got} bytes, expected {total_bytes}")
        cpu_ms = (rusage.ru_utime + rusage.ru_stime) * 1000.0
        return cpu_ms, wall_ms
    finally:
        sender.close()
        if not reaped and proc.poll() is None:
            proc.kill()
            proc.wait()


def run_tcp(args):
    compilers = collect_compilers(args)
    rng = random.Random(args.seed)

    with tempfile.TemporaryDirectory(prefix="luma-tcp-") as td:
        tmp = Path(td)
        bins = {}
        sizes = {}
        for label, comp in compilers.items():
            out_bin = tmp / f"reader_{label}"
            sizes[label] = compile_luma(comp, READER_LM, out_bin)
            bins[label] = out_bin

        result = {"bytes": sizes}
        labels = list(compilers.keys())

        for size_mib in args.sizes:
            total_bytes = size_mib * 1024 * 1024
            size_key = f"{size_mib}_MiB"
            result[size_key] = {}
            for limit in args.limits:
                cpu_ms = {label: [] for label in compilers}
                wall_ms = {label: [] for label in compilers}

                for _ in range(args.warmups):
                    for label in labels:
                        tcp_round(bins[label], total_bytes, limit, args.receiver_cpu, args.sender_cpu)

                for _ in range(args.rounds):
                    order = list(labels)
                    rng.shuffle(order)
                    for label in order:
                        c_ms, w_ms = tcp_round(
                            bins[label], total_bytes, limit, args.receiver_cpu, args.sender_cpu
                        )
                        cpu_ms[label].append(c_ms)
                        wall_ms[label].append(w_ms)

                result[size_key][str(limit)] = {"cpu_ms": cpu_ms, "wall_ms": wall_ms}

    Path(args.output).write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="suite", required=True)

    def add_common(p):
        p.add_argument("--next", default=str(ROOT / "build/luma"), help="Path to patched Luma compiler")
        p.add_argument("--base", default=None, help="Path to baseline (main) Luma compiler")
        p.add_argument("--release", default=None, help="Path to previous release Luma compiler")
        p.add_argument("--rounds", type=int, default=40)
        p.add_argument("--seed", type=int, default=7331)
        p.add_argument("--output", required=True)

    p_str = sub.add_parser("strings", help="Measure churn and retained string workloads")
    add_common(p_str)
    p_str.add_argument("--warmups", type=int, default=2)
    p_str.add_argument("--cpu", default=None, help="Pin execution with taskset -c CPU")

    p_http = sub.add_parser("http", help="Measure http_fast replies/s with load.c")
    add_common(p_http)
    p_http.add_argument("--server-cpu", default=None, help="Pin server with taskset -c CPU")
    p_http.add_argument("--client-cpus", default=None, help="Pin load client with taskset -c CPUS")
    p_http.add_argument("--threads", type=int, default=4)
    p_http.add_argument("--clients", type=int, default=64)
    p_http.add_argument("--warm-ms", type=int, default=120)
    p_http.add_argument("--ms", type=int, default=350)
    p_http.add_argument("--cases", nargs="+", choices=list(HTTP_CASES), default=list(HTTP_CASES))

    p_tcp = sub.add_parser("tcp", help="Measure loopback TCP recv length with reader.lm")
    add_common(p_tcp)
    p_tcp.add_argument("--warmups", type=int, default=2)
    p_tcp.add_argument("--sizes", type=int, nargs="+", default=[128, 256], help="Transfer sizes in MiB")
    p_tcp.add_argument("--limits", type=int, nargs="+", default=[1024, 2048, 4096], help="net.recv read limits")
    p_tcp.add_argument("--receiver-cpu", default=None, help="Pin receiver with taskset -c CPU")
    p_tcp.add_argument("--sender-cpu", default=None, help="Pin sender thread to CPU")

    args = parser.parse_args()
    if args.suite == "strings":
        run_strings(args)
    elif args.suite == "http":
        run_http(args)
    else:
        run_tcp(args)


if __name__ == "__main__":
    main()
