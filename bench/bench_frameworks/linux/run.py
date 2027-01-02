#!/usr/bin/env python3
"""Measure the same five framework workloads on loopback with checked responses."""
import argparse
import http.client
import json
import os
from pathlib import Path
import platform
import random
import statistics
import subprocess as sp
import sys
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(ROOT / "bench"))
import bench_tools
import run_bench_frameworks as suite

# Each server chooses its own JSON whitespace and key order. Check the parsed
# result once per route and require the identical payload on every timed reply.
BODIES = {
    "plaintext": b"Hello, World!",
    "json": {"message": "Hello, World!"},
    "param": {"id": 42, "username": "user42", "email": "user42@example.com"},
    "post_json": {"id": 3, "username": "alice", "email": "alice@example.com"},
}


def build(work, lumora):
    def run(*cmd, cwd=work):
        sp.run(cmd, cwd=cwd, check=True, timeout=300)

    run("go", "build", "-o", "load", HERE / "load.go")
    project = work / "app"
    (project / "src").mkdir(exist_ok=True, parents=True)
    (project / "luma.toml").write_text(
        '[package]\nname = "lumora_bench"\nversion = "0.1.0"\nedition = "2027"\n'
        'luma_version = "0.11.0"\n\n[dependencies]\n')
    (project / "src/main.lm").write_text(suite.LUMORA_SRC.replace(
        'app.listen(port,', 'app.listenOn("127.0.0.1", port,'))
    run(suite.LUMA, "install", "--path", lumora, cwd=project)
    run(suite.LUMA, "build", "--release", "--single-core", "-o", work / "lumora", cwd=project)
    servers = {"Lumora": [work / "lumora"], "Lumora-4c": [work / "lumora"]}
    js = work / "js"
    for name, src, cmd, filename in (
        ("Elysia", suite.ELYSIA_SRC, ["bun"], "elysia.ts"),
        ("Hono-Bun", suite.HONO_BUN_SRC, ["bun"], "hono_bun.ts"),
        ("Bun.serve", suite.BUN_RAW_SRC, ["bun"], "bun_raw.ts"),
        ("Hono-Deno", suite.HONO_DENO_SRC, ["deno", "run", "--allow-net=127.0.0.1",
          "--allow-read", "--no-config"], "hono_deno.ts"),
        ("Express", suite.EXPRESS_SRC, ["node"], "express.cjs"),
        ("Fastify", suite.FASTIFY_SRC, ["node"], "fastify.cjs"),
    ):
        path = js / filename
        path.write_text(src.replace("file:///tmp/fw_bench/js/", js.as_uri() + "/"))
        servers[name] = [*cmd, path]
    for name, src in (("std", suite.GO_STD_SRC), ("fiber", suite.GO_FIBER_SRC),
                      ("gin", suite.GO_GIN_SRC)):
        go = work / "go"
        (go / (name + ".go")).write_text(src)
        run("go", "build", "-o", name, name + ".go", cwd=go)
        servers["Go-" + name] = [go / name]
    axum = work / "axum"
    axum.mkdir(exist_ok=True)
    (axum / "src").mkdir(exist_ok=True)
    for path in ("src/main.rs", "Cargo.toml"):
        (axum / path).write_bytes((HERE / "axum" / path).read_bytes())
    run("cargo", "build", "--release", cwd=axum)
    servers["Axum"] = [axum / "target/release/luma-bench-axum"]
    return servers


def check(port, name, request):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
    try:
        method, path, _ = request.splitlines()[0].split()
        body = request.partition("\r\n\r\n")[2]
        headers = {"Content-Type": "application/json"} if body else {}
        conn.request(method, path, body=body or None, headers=headers)
        response = conn.getresponse()
        data = response.read()
        expected = 201 if method == "POST" else 200
        value = data if name == "plaintext" else json.loads(data)
        if response.status != expected or value != BODIES[name]:
            raise ValueError(f"{name} returned {response.status} with {data[:150]!r}")
        return expected, data
    finally:
        conn.close()


def _stderr_tail(stderr, max_lines=5):
    if not stderr:
        return ""
    if isinstance(stderr, bytes):
        stderr = stderr.decode("utf-8", errors="replace")
    lines = [line for line in stderr.strip().splitlines() if line.strip()]
    return "\n".join(lines[-max_lines:])


class ClientError(sp.CalledProcessError):
    """CalledProcessError that includes the tail of stderr in its string representation."""

    def __str__(self):
        base = super().__str__()
        tail = _stderr_tail(self.stderr)
        return f"{base}: {tail}" if tail else base


def measure(args, name, cmd):
    work = args.work
    port = suite.pick_port()
    cpus = args.server_cpus if name == "Lumora-4c" else args.server_cpus[:1]
    env = dict(os.environ, PORT=str(port), WORKERS=str(len(cpus)), GOMAXPROCS=str(len(cpus)),
               NODE_ENV="production", DENO_NO_UPDATE_CHECK="1")
    server = ["taskset", "-c", ",".join(cpus), *cmd]
    if not name.startswith("Lumora"):
        server.append(str(port))
    start = time.perf_counter()
    proc = sp.Popen(server, env=env, cwd=work, stdout=sp.DEVNULL, start_new_session=True)
    try:
        suite.wait_ready(port, proc)
        result = {"startup_ms": (time.perf_counter() - start) * 1000, "endpoints": {}}
        for key, request, _ in suite.ENDPOINTS:
            status, body = check(port, key, request)
            (work / "request").write_bytes(request.encode())
            (work / "body").write_bytes(body)
            for depth in ([1, 16] if key == "json" else [1]):
                label = key if depth == 1 else "json_p16"
                try:
                    out = sp.check_output([
                        "taskset", "-c", ",".join(args.client_cpus), "./load", str(port),
                        str(args.connections), str(depth), str(args.warm_ms), str(args.ms),
                        "request", str(status), "body"], cwd=work, stderr=sp.PIPE,
                        timeout=12+(args.ms+args.warm_ms)/1000,
                        env=dict(os.environ, GOMAXPROCS=str(len(args.client_cpus))))
                except sp.CalledProcessError as exc:
                    raise ClientError(
                        exc.returncode, exc.cmd, output=exc.output, stderr=exc.stderr
                    ) from exc
                result["endpoints"][label] = json.loads(out)
        result["rss_mib"] = suite.pgid_rss_mb(proc.pid)
        return result
    finally:
        suite.kill_proc(proc)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--work", type=Path, required=True, help="prepared dependency directory")
    p.add_argument("--lumora", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--server-cpus", nargs=4, required=True)
    p.add_argument("--client-cpus", nargs="+", required=True)
    p.add_argument("--connections", type=int, default=64)
    p.add_argument("--warm-ms", type=int, default=300)
    p.add_argument("--ms", type=int, default=1000)
    p.add_argument("--rounds", type=int, default=3)
    args = p.parse_args()
    if args.output.exists() or min(args.connections, args.warm_ms, args.ms, args.rounds) < 1:
        p.error("Choose a new output file and positive counts.")
    cpus = args.server_cpus + args.client_cpus
    if len(set(cpus)) != len(cpus) or not set(map(int, cpus)) <= os.sched_getaffinity(0):
        p.error("Choose distinct available CPU IDs.")
    args.work = args.work.resolve()
    lumora_dir = args.lumora.resolve()
    apps = build(args.work, lumora_dir)
    versions = {
        "Luma": bench_tools.probe_version(suite.LUMA, "Luma"),
        "Bun": bench_tools.probe_version("bun", "Bun"),
        "Node": bench_tools.probe_version("node", "Node"),
        "Deno": bench_tools.probe_version("deno", "Deno"),
        "Go": bench_tools.probe_version("go", "Go"),
        "Rust": bench_tools.probe_version("rustc", "Rust"),
        "Cargo": bench_tools.probe_version("cargo", "Cargo"),
    }
    report = {
        "system": platform.platform(),
        "luma_commit": bench_tools.git_commit(ROOT),
        "lumora_commit": bench_tools.git_commit(lumora_dir),
        "versions": versions,
        "settings": vars(args),
        "results": {},
    }
    rng = random.Random(2027)
    for i in range(args.rounds):
        for name in rng.sample(sorted(apps), len(apps)):
            row = report["results"].setdefault(name, {"samples": []})
            if "error" in row:
                continue
            try:
                sample = measure(args, name, apps[name])
                row["samples"].append(sample)
                print(i+1, name, {k: round(v["rps"]) for k,v in sample["endpoints"].items()}, flush=True)
                if len(row["samples"]) == args.rounds:
                    row["median_rps"] = {k: statistics.median(r["endpoints"][k]["rps"]
                        for r in row["samples"]) for k in sample["endpoints"]}
            except (ValueError, OSError, RuntimeError, sp.SubprocessError, http.client.HTTPException) as exc:
                msg = str(exc)
                if isinstance(exc, sp.SubprocessError) and not isinstance(exc, ClientError):
                    tail = _stderr_tail(getattr(exc, "stderr", None))
                    if tail:
                        msg = f"{msg}: {tail}"
                row["error"] = msg
                print(name, msg, flush=True)
            args.output.write_text(json.dumps(report, indent=2, default=str)+"\n")
    return int(any("error" in row for row in report["results"].values()))


if __name__ == "__main__":
    sys.exit(main())
