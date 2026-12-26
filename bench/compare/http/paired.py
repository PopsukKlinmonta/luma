"""Compare Linux TCP coalescing with one pinned server and eight clients."""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import random
import socket
from statistics import median
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
LUMA = HERE.parents[2] / "build/luma"


def measure(server, port, client, cpu):
    def run_client(count):
        result = subprocess.check_output([client, str(port), str(count), "8"],
                                         text=True, timeout=15)
        fields = dict(field.split("=") for field in result.split())
        if int(fields["ok"]) != count or int(fields["errs"]):
            raise RuntimeError(result)
        return float(fields["rps"]), float(fields["p99_us"])

    cmd = ["taskset", "-c", str(cpu), server, str(port), "1"]
    with subprocess.Popen(cmd, stdout=subprocess.DEVNULL) as proc:
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError(f"{server} exited during startup")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=1):
                        break
                except ConnectionRefusedError:
                    time.sleep(0.005)
            else:
                raise RuntimeError(f"{server} did not start")
            run_client(400)
            if len(list(Path(f"/proc/{proc.pid}/task").iterdir())) != 1:
                raise RuntimeError(f"{server} must have exactly one worker")
            return run_client(5000)
        finally:
            proc.terminate()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu", type=int, required=True, help="server CPU")
    parser.add_argument("-n", type=int, default=40, help="paired rounds")
    args = parser.parse_args()
    cpus = os.sched_getaffinity(0)
    if args.cpu not in cpus or len(cpus) < 2 or args.n < 1:
        parser.error("select an available CPU, at least one client CPU and positive rounds")
    os.sched_setaffinity(0, cpus - {args.cpu})
    rng = random.Random(27)
    samples = {"Luma": [], "C": []}
    source = (HERE / "server.lm").read_text()
    if source.count("18951") != 1:
        raise RuntimeError("Update the Luma port substitution")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        client = work / "client"
        cc = [os.environ.get("CC", "gcc"), "-O3", "-pthread"]
        subprocess.run([*cc, HERE / "client.c", "-o", client], check=True)
        subprocess.run([*cc, "-DCOALESCE_CLOSE", HERE / "server.c", "-o", work / "C"],
                       check=True)
        # Reuse a bounded set of ports so long runs do not exhaust the
        # host TIME_WAIT table. Both servers see the same port each round.
        with ExitStack() as stack:
            ports = []
            for _ in range(min(args.n, 3)):
                sock = stack.enter_context(socket.socket())
                sock.bind(("127.0.0.1", 0))
                ports.append(sock.getsockname()[1])
        orders = [("C", "Luma") if i % 2 else ("Luma", "C") for i in range(args.n)]
        rng.shuffle(orders)
        for i, order in enumerate(orders):
            port = ports[i % len(ports)]
            src = work / "server.lm"
            src.write_text(source.replace("18951", str(port)))
            subprocess.run([LUMA, "build", "--release", "--single-core", src,
                            "-o", work / "Luma"], check=True, stdout=subprocess.DEVNULL)
            for name in order:
                samples[name].append(measure(work / name, port, client, args.cpu))
        for name, pairs in samples.items():
            rps, p99 = zip(*pairs)
            print(f"{name:5} {median(rps):,.0f} req/s, median p99 {median(p99):.1f} us, "
                  f"{(work / name).stat().st_size:,} bytes")
    rounds = list(zip(samples["Luma"], samples["C"]))
    wins = sum(a[0] > b[0] for a, b in rounds)
    ratios = [100 * (a[0] / b[0] - 1) for a, b in rounds]
    bootstrap = sorted(median(rng.choices(ratios, k=args.n)) for _ in range(10000))
    print(f"Luma ahead in {wins}/{args.n} rounds, median paired difference "
          f"{median(ratios):+.2f}%, bootstrap 95% interval "
          f"[{bootstrap[250]:+.2f}%, {bootstrap[9749]:+.2f}%]")


if __name__ == "__main__":
    main()
