"""Compare Linux TCP coalescing with one pinned server and eight clients."""
import argparse
import os
from pathlib import Path
import random
from statistics import median
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from persistent import pinned, require_linux, reserve_ports, run_server
from profiles import c_compiler, paired_bootstrap

LUMA = HERE.parents[2] / "build/luma"


def measure(server, port, client, cpu):
    def run_client(count):
        proc = subprocess.run([client, str(port), str(count), "8"],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=15)
        result = proc.stdout.strip()
        if proc.returncode != 0:
            raise RuntimeError(f"client failed (exit {proc.returncode}): {result}")
        fields = dict(field.split("=", 1) for field in result.split() if "=" in field)
        if int(fields.get("ok", -1)) != count or int(fields.get("errs", 1)):
            raise RuntimeError(f"client reported errors: {result}")
        return float(fields["rps"]), float(fields["p99_us"])

    cmd = [*pinned(server, cpu), str(port), "1"]
    with run_server(cmd, port) as proc:
        run_client(400)
        if len(list(Path(f"/proc/{proc.pid}/task").iterdir())) != 1:
            raise RuntimeError(f"{server} must have exactly one worker")
        return run_client(5000)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu", type=int, required=True, help="server CPU")
    parser.add_argument("-n", type=int, default=40, help="paired rounds")
    args = parser.parse_args()
    require_linux(parser, "paired.py")
    cpus = os.sched_getaffinity(0)
    if args.cpu not in cpus or len(cpus) < 2 or args.n < 1:
        parser.error("select an available CPU, at least one client CPU and positive rounds")
    os.sched_setaffinity(0, cpus - {args.cpu})
    rng = random.Random(27)
    samples = {"Luma": [], "C": []}
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        client = work / "client"
        cc = [*c_compiler(), "-O3", "-pthread"]
        subprocess.run([*cc, HERE / "client.c", "-o", client], check=True)
        subprocess.run([*cc, "-DCOALESCE_CLOSE", HERE / "server.c", "-o", work / "C"],
                       check=True)
        subprocess.run([LUMA, "build", "--release", "--single-core", HERE / "server.lm",
                        "-o", work / "Luma"], check=True, stdout=subprocess.DEVNULL)
        # Reuse a bounded set of ports so long runs do not exhaust the
        # host TIME_WAIT table. Both servers see the same port each round.
        ports = reserve_ports(min(args.n, 3))
        orders = [("C", "Luma") if i % 2 else ("Luma", "C") for i in range(args.n)]
        rng.shuffle(orders)
        for i, order in enumerate(orders):
            port = ports[i % len(ports)]
            for name in order:
                samples[name].append(measure(work / name, port, client, args.cpu))
        for name, pairs in samples.items():
            rps, p99 = zip(*pairs)
            print(f"{name:5} {median(rps):,.0f} req/s, median p99 {median(p99):.1f} us, "
                  f"{(work / name).stat().st_size:,} bytes")
    rounds = list(zip(samples["Luma"], samples["C"]))
    wins = sum(a[0] > b[0] for a, b in rounds)
    ratios = [100 * (a[0] / b[0] - 1) for a, b in rounds]
    mid, lo, hi = paired_bootstrap(ratios, rng=rng)
    print(f"Luma ahead in {wins}/{args.n} rounds, median paired difference "
          f"{mid:+.2f}%, bootstrap 95% interval [{lo:+.2f}%, {hi:+.2f}%]")


if __name__ == "__main__":
    main()
