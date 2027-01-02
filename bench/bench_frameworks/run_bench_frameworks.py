#!/usr/bin/env python3
"""
Comprehensive Web Framework Benchmark:
  Lumora (Luma Native ARM64: 1-core & 4-core) vs ElysiaJS (Bun), Hono (Bun & Deno),
  Bun.serve, Fastify (Node 22), Express (Node 22), Go Fiber, Go Gin, Go net/http, Rust Axum.

4 Identical Endpoints (HTTP/1.1 Keep-Alive, 64 concurrent clients, 4 kqueue C threads):
  1. GET  /              -> 200 "Hello, World!" (text/plain)
  2. GET  /json          -> 200 {"message":"Hello, World!"} (application/json)
  3. GET  /api/users/42  -> 200 {"id":42,"username":"user42","email":"user42@example.com"}
  4. POST /api/users     -> 201 {"id":3,"username":"alice","email":"alice@example.com"}
Plus: Startup Latency (ms), Steady-State RSS Memory (MB), p50/p99 latency (us), and Pipelined GET /json (depth=16).
"""

import argparse
import json
import os
import random
import re
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench"))
import bench_tools

LUMA = str(ROOT / "build/luma")
FW_DIR = Path("/tmp/fw_bench")
LOAD_BIN = str(FW_DIR / "load_http")
BUN = bench_tools.tool_name("bun")
NODE = bench_tools.tool_name("node")
DENO = bench_tools.tool_name("deno")
GO = bench_tools.tool_name("go")
CARGO = bench_tools.tool_name("cargo")
CC = bench_tools.tool_name("clang", env_var="CC")

CONNS = 64
THREADS = 4
WARM_MS = 600
DUR_MS = 2000

ENDPOINTS = [
    ("plaintext", "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", "Hello, World!"),
    ("json",      "GET /json HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", '"Hello, World!"'),
    ("param",     "GET /api/users/42 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", '"user42"'),
    ("post_json",
     'POST /api/users HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 48\r\nConnection: keep-alive\r\n\r\n{"username":"alice","email":"alice@example.com"}',
     '"alice"'),
]

# Verify Content-Length of POST body matches exact byte length!
_post_body = '{"username":"alice","email":"alice@example.com"}'
assert len(_post_body) == 48

LUMORA_SRC = r"""import * as os from "os";
import { lumora, json, jsonObj, envInt } from "lumora";

function main() {
    let app = lumora();
    const port = envInt("PORT", 3000);
    const workers = envInt("WORKERS", 1);
    app.workers(workers);
    app.http3(false);
    app.use(json());

    app.get("/", (req, res) => {
        res.text("Hello, World!");
    });
    app.get("/json", (req, res) => {
        res.json(`{"message":"Hello, World!"}`);
    });
    app.get("/api/users/:id", (req, res) => {
        const id = req.params.int("id") ?? 0;
        res.json(jsonObj()
            .int("id", id)
            .str("username", `user${id}`)
            .str("email", `user${id}@example.com`)
            .build());
    });
    app.post("/api/users", (req, res) => {
        const u = req.body.str("username") ?? "";
        const e = req.body.str("email") ?? "";
        res.status(201).json(jsonObj()
            .int("id", 3)
            .str("username", u)
            .str("email", e)
            .build());
    });

    app.listen(port, () => {});
}
"""

ELYSIA_SRC = r"""import { Elysia } from 'elysia';
const port = Number(process.argv[2]);
new Elysia()
    .get('/', () => 'Hello, World!')
    .get('/json', () => ({ message: 'Hello, World!' }))
    .get('/api/users/:id', ({ params }) => {
        const id = Number(params.id);
        return { id, username: `user${id}`, email: `user${id}@example.com` };
    })
    .post('/api/users', ({ body, set }: any) => {
        set.status = 201;
        return { id: 3, username: body.username, email: body.email };
    })
    .listen({ hostname: '127.0.0.1', port });
"""

HONO_BUN_SRC = r"""import { Hono } from 'hono';
const port = Number(process.argv[2]);
const app = new Hono();
app.get('/', (c) => c.text('Hello, World!'));
app.get('/json', (c) => c.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (c) => {
    const id = Number(c.req.param('id'));
    return c.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', async (c) => {
    const body = await c.req.json();
    return c.json({ id: 3, username: body.username, email: body.email }, 201);
});
Bun.serve({ hostname: '127.0.0.1', port, fetch: app.fetch });
"""

BUN_RAW_SRC = r"""const port = Number(process.argv[2]);
Bun.serve({
    hostname: '127.0.0.1',
    port,
    routes: {
        '/': new Response('Hello, World!'),
        '/json': Response.json({ message: 'Hello, World!' }),
        '/api/users/:id': (req) => {
            const id = Number(req.params.id);
            return Response.json({ id, username: `user${id}`, email: `user${id}@example.com` });
        },
        '/api/users': {
            POST: async (req) => {
                const body: any = await req.json();
                return Response.json({ id: 3, username: body.username, email: body.email }, { status: 201 });
            },
        },
    },
});
"""

HONO_DENO_SRC = r"""import { Hono } from 'file:///tmp/fw_bench/js/node_modules/hono/dist/index.js';
const port = Number(Deno.args[0]);
const app = new Hono();
app.get('/', (c: any) => c.text('Hello, World!'));
app.get('/json', (c: any) => c.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (c: any) => {
    const id = Number(c.req.param('id'));
    return c.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', async (c: any) => {
    const body = await c.req.json();
    return c.json({ id: 3, username: body.username, email: body.email }, 201);
});
Deno.serve({ hostname: '127.0.0.1', port, onListen: () => {} }, app.fetch);
"""

FASTIFY_SRC = r"""const Fastify = require('fastify');
const port = Number(process.argv[2]);
const app = Fastify({ logger: false });
app.get('/', async () => 'Hello, World!');
app.get('/json', async () => ({ message: 'Hello, World!' }));
app.get('/api/users/:id', async (req) => {
    const id = Number(req.params.id);
    return { id, username: `user${id}`, email: `user${id}@example.com` };
});
app.post('/api/users', async (req, reply) => {
    const { username, email } = req.body;
    reply.code(201);
    return { id: 3, username, email };
});
app.listen({ host: '127.0.0.1', port });
"""

EXPRESS_SRC = r"""const express = require('express');
const port = Number(process.argv[2]);
const app = express();
app.disable('x-powered-by');
app.disable('etag');
app.use(express.json());
app.get('/', (req, res) => res.type('text/plain').send('Hello, World!'));
app.get('/json', (req, res) => res.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (req, res) => {
    const id = Number(req.params.id);
    res.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', (req, res) => {
    const { username, email } = req.body;
    res.status(201).json({ id: 3, username, email });
});
app.listen(port, '127.0.0.1');
"""

GO_FIBER_SRC = r"""package main
import (
	"fmt"
	"os"
	"strconv"
	"github.com/gofiber/fiber/v2"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	port := os.Args[1]
	app := fiber.New(fiber.Config{DisableStartupMessage: true})
	app.Get("/", func(c *fiber.Ctx) error { return c.SendString("Hello, World!") })
	app.Get("/json", func(c *fiber.Ctx) error { return c.JSON(fiber.Map{"message": "Hello, World!"}) })
	app.Get("/api/users/:id", func(c *fiber.Ctx) error {
		id, _ := strconv.Atoi(c.Params("id"))
		return c.JSON(UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	app.Post("/api/users", func(c *fiber.Ctx) error {
		var req CreateReq
		if err := c.BodyParser(&req); err != nil { return c.SendStatus(400) }
		return c.Status(201).JSON(UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = app.Listen("127.0.0.1:" + port)
}
"""

GO_GIN_SRC = r"""package main
import (
	"fmt"
	"net/http"
	"os"
	"strconv"
	"github.com/gin-gonic/gin"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.GET("/", func(c *gin.Context) { c.String(http.StatusOK, "Hello, World!") })
	r.GET("/json", func(c *gin.Context) { c.JSON(http.StatusOK, gin.H{"message": "Hello, World!"}) })
	r.GET("/api/users/:id", func(c *gin.Context) {
		id, _ := strconv.Atoi(c.Param("id"))
		c.JSON(http.StatusOK, UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	r.POST("/api/users", func(c *gin.Context) {
		var req CreateReq
		if err := c.ShouldBindJSON(&req); err != nil { c.Status(400); return }
		c.JSON(http.StatusCreated, UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = r.Run("127.0.0.1:" + os.Args[1])
}
"""

GO_STD_SRC = r"""package main
import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"strconv"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("Hello, World!"))
	})
	mux.HandleFunc("GET /json", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"message":"Hello, World!"}`))
	})
	mux.HandleFunc("GET /api/users/{id}", func(w http.ResponseWriter, r *http.Request) {
		id, _ := strconv.Atoi(r.PathValue("id"))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	mux.HandleFunc("POST /api/users", func(w http.ResponseWriter, r *http.Request) {
		var req CreateReq
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil { w.WriteHeader(400); return }
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(201)
		_ = json.NewEncoder(w).Encode(UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = http.ListenAndServe("127.0.0.1:"+os.Args[1], mux)
}
"""


def pick_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def pgid_rss_mb(pid):
    """Return total RSS in MiB for process group `pid`, or None if unavailable."""
    try:
        out = subprocess.check_output(
            ["ps", "-o", "rss=", "-g", str(pid)], text=True, stderr=subprocess.DEVNULL
        )
        vals = [int(x) for x in out.split() if x.isdigit()]
        if not vals:
            return None
        return round(sum(vals) / 1024.0, 2)
    except Exception:
        return None


def kill_proc(proc):
    """Terminate the entire process group (pgid == proc.pid) even if parent exited or children ignore SIGTERM."""
    pgid = proc.pid
    try:
        os.killpg(pgid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        proc.wait(timeout=2)
    except Exception:
        pass
    # Always follow up with SIGKILL on the process group so orphaned or SIGTERM-ignoring workers exit.
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    if proc.poll() is None:
        try:
            proc.wait(timeout=1)
        except Exception:
            pass


def wait_ready(port, proc, timeout=10.0):
    t0 = time.perf_counter()
    deadline = t0 + timeout
    while time.perf_counter() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(f"Server exited early with rc={proc.returncode}")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2) as s:
                s.sendall(b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
                data = s.recv(512)
                if b"Hello, World!" in data:
                    return (time.perf_counter() - t0) * 1000.0
        except OSError:
            time.sleep(0.002)
    raise RuntimeError(f"Timeout waiting for server on port {port}")


def pgid_cpu_seconds(pid):
    """Return total user+sys CPU seconds of the server process group from ps."""
    try:
        out = subprocess.check_output(
            ["ps", "-o", "time=", "-g", str(pid)], text=True, stderr=subprocess.DEVNULL
        )
        total = 0.0
        found = False
        for tok in out.splitlines():
            tok = tok.strip()
            if not tok:
                continue
            found = True
            # Formats: MM:SS.cc or HH:MM:SS or DD-HH:MM:SS
            days = 0
            if "-" in tok:
                d_s, tok = tok.split("-", 1)
                days = int(d_s)
            parts = tok.split(":")
            if len(parts) == 2:
                total += days * 86400 + int(parts[0]) * 60 + float(parts[1])
            elif len(parts) == 3:
                total += days * 86400 + int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
        return round(total, 4) if found else None
    except Exception:
        return None


def _build_load_http(work: Path) -> Path:
    load_bin = work / "load_http"
    src = HERE / "load_http.c"
    cc = CC if bench_tools.tool_available(CC) else "cc"
    subprocess.run([cc, "-O2", "-pthread", "-o", str(load_bin), str(src)], check=True, timeout=60)
    return load_bin


def build_all(work: Path = FW_DIR, lumora_path: Path | None = None):
    """Prepare directories and build all available framework servers in `work`."""
    work.mkdir(parents=True, exist_ok=True)
    built = {}
    skipped = {}

    # 0. Compile kqueue load generator from repository source
    load_bin = _build_load_http(work)
    built["load_http"] = load_bin

    # 1. Lumora native build
    if bench_tools.tool_available(LUMA):
        luma_dir = work / "lumora_app"
        (luma_dir / "src").mkdir(parents=True, exist_ok=True)
        (luma_dir / "luma.toml").write_text(
            '[package]\nname = "lumora_bench"\nversion = "0.1.0"\nedition = "2026"\nluma_version = "0.12.0"\n\n'
            '[dependencies]\n' + ("" if lumora_path else 'lumora = { version = "0.0.1" }\n')
        )
        (luma_dir / "src/main.lm").write_text(LUMORA_SRC)
        lumora_bin = work / "lumora_bin"
        lumora_bin.unlink(missing_ok=True)
        try:
            install_cmd = [LUMA, "install", "--path", str(lumora_path)] if lumora_path else [LUMA, "install"]
            subprocess.run(install_cmd, cwd=luma_dir, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=120)
            subprocess.run(
                [LUMA, "build", "--release", "--single-core", "-o", str(lumora_bin)],
                cwd=luma_dir, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=120,
            )
            built["lumora"] = lumora_bin
        except subprocess.CalledProcessError as e:
            skipped["Lumora"] = f"build failed: {(e.stderr or str(e)).strip()[:200]}"
    else:
        skipped["Lumora"] = f"missing {LUMA}"

    # 2. JS/TS server scripts
    js = work / "js"
    js.mkdir(parents=True, exist_ok=True)
    (js / "elysia.ts").write_text(ELYSIA_SRC)
    (js / "hono_bun.ts").write_text(HONO_BUN_SRC)
    (js / "bun_raw.ts").write_text(BUN_RAW_SRC)
    (js / "hono_deno.ts").write_text(
        HONO_DENO_SRC.replace("file:///tmp/fw_bench/js/", js.as_uri() + "/")
    )
    (js / "fastify.cjs").write_text(FASTIFY_SRC)
    (js / "express.cjs").write_text(EXPRESS_SRC)

    # 3. Go Fiber, Go Gin, Go net/http
    if bench_tools.tool_available(GO):
        go_std = work / "go_std"
        go_std.mkdir(parents=True, exist_ok=True)
        (go_std / "main.go").write_text(GO_STD_SRC)
        if not (go_std / "go.mod").is_file():
            (go_std / "go.mod").write_text("module bench_go_std\n\ngo 1.22\n")
        subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(work / "go_std_bin"), "main.go"],
                       cwd=go_std, check=True, timeout=120)
        built["go_std"] = work / "go_std_bin"

        for key, folder, src_text, bin_name in (
            ("go_fiber", "go_fiber", GO_FIBER_SRC, "go_fiber_bin"),
            ("go_gin", "go_gin", GO_GIN_SRC, "go_gin_bin"),
        ):
            gdir = work / folder
            gdir.mkdir(parents=True, exist_ok=True)
            (gdir / "main.go").write_text(src_text)
            if not (gdir / "go.mod").is_file():
                skipped[key] = f"missing {gdir / 'go.mod'} (see bench/bench_frameworks/README.md for setup)"
                continue
            try:
                subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(work / bin_name), "."],
                               cwd=gdir, check=True, stderr=subprocess.PIPE, text=True, timeout=120)
                built[key] = work / bin_name
            except subprocess.CalledProcessError as e:
                skipped[key] = f"go build failed: {(e.stderr or str(e)).strip()[:200]}"
    else:
        for key in ("go_std", "go_fiber", "go_gin"):
            skipped[key] = f"missing {GO}"

    # 4. Rust Axum (compiled from bench/bench_frameworks/linux/axum)
    axum_src_dir = HERE / "linux/axum"
    if bench_tools.tool_available(CARGO) and (axum_src_dir / "Cargo.toml").is_file():
        axum_dir = work / "rust_axum"
        (axum_dir / "src").mkdir(parents=True, exist_ok=True)
        for rel in ("Cargo.toml", "src/main.rs"):
            (axum_dir / rel).write_bytes((axum_src_dir / rel).read_bytes())
        try:
            subprocess.run([CARGO, "build", "--release"], cwd=axum_dir, check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=300)
            axum_bin = axum_dir / "target/release/luma-bench-axum"
            if axum_bin.is_file():
                built["axum"] = axum_bin
            else:
                skipped["Rust Axum (Tokio)"] = f"binary not found at {axum_bin}"
        except subprocess.CalledProcessError as e:
            skipped["Rust Axum (Tokio)"] = f"cargo build failed: {(e.stderr or str(e)).strip()[:200]}"
    else:
        skipped["Rust Axum (Tokio)"] = f"missing {CARGO}"

    return built, skipped


def _warmup_and_time_starts(cmd, env, start_runs=5):
    """Do one untimed launch after build (eliminates macOS first-launch cost), then time `start_runs` starts."""
    # Untimed warmup launch
    wport = pick_port()
    wcmd, wenv = cmd(wport)
    full_env = os.environ.copy()
    full_env.update(env)
    full_env.update(wenv)
    proc = subprocess.Popen(wcmd, env=full_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        wait_ready(wport, proc)
    finally:
        kill_proc(proc)
        time.sleep(0.05)

    samples = []
    for _ in range(start_runs):
        port = pick_port()
        scmd, senv = cmd(port)
        run_env = os.environ.copy()
        run_env.update(env)
        run_env.update(senv)
        proc = subprocess.Popen(scmd, env=run_env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            samples.append(round(wait_ready(port, proc), 2))
        finally:
            kill_proc(proc)
            time.sleep(0.03)
    return samples


def _collect_versions(lumora_path: Path | None = None):
    versions = {
        "Luma": bench_tools.probe_version(LUMA, "Luma"),
        "Bun": bench_tools.probe_version(BUN, "Bun"),
        "Node": bench_tools.probe_version(NODE, "Node"),
        "Deno": bench_tools.probe_version(DENO, "Deno"),
        "Go": bench_tools.probe_version(GO, "Go"),
        "Cargo": bench_tools.probe_version(CARGO, "Cargo"),
        "Rust": bench_tools.probe_version("rustc", "Rust"),
    }
    commits = {
        "luma_commit": bench_tools.git_commit(ROOT),
        "lumora_commit": bench_tools.git_commit(lumora_path) if lumora_path else "unknown",
    }
    return versions, commits


def run_suite(
    work: Path = FW_DIR,
    lumora_path: Path | None = None,
    rounds: int = 5,
    start_runs: int = 5,
    workers: int = 1,
    output: Path | None = None,
):
    built, skipped = build_all(work=work, lumora_path=lumora_path)
    load_bin = str(built["load_http"])

    # Prepare request payload files
    req_files = {}
    for name, payload, exp in ENDPOINTS:
        p = work / f"req_{name}.txt"
        p.write_bytes(payload.encode())
        status = "201" if payload.startswith("POST ") else "200"
        req_files[name] = (str(p), exp, status)

    js = work / "js"
    nm = js / "node_modules"

    candidates = [
        ("Lumora (Luma 1c)",   1, built.get("lumora"), lambda port: ([str(built["lumora"])], {"PORT": str(port), "WORKERS": "1"}), skipped.get("Lumora", "not built")),
        ("Lumora (Luma 4c)",   4, built.get("lumora"), lambda port: ([str(built["lumora"])], {"PORT": str(port), "WORKERS": "4"}), skipped.get("Lumora", "not built")),
        ("ElysiaJS (Bun)",     1, bench_tools.tool_available(BUN) and (nm / "elysia").is_dir(), lambda port: ([BUN, str(js / "elysia.ts"), str(port)], {}), "missing bun or js/node_modules/elysia"),
        ("Hono (Bun)",         1, bench_tools.tool_available(BUN) and (nm / "hono").is_dir(),   lambda port: ([BUN, str(js / "hono_bun.ts"), str(port)], {}), "missing bun or js/node_modules/hono"),
        ("Bun.serve (Raw)",    1, bench_tools.tool_available(BUN),                              lambda port: ([BUN, str(js / "bun_raw.ts"), str(port)], {}), "missing bun"),
        ("Hono (Deno)",        1, bench_tools.tool_available(DENO) and (nm / "hono").is_dir(),  lambda port: ([DENO, "run", "--allow-net=127.0.0.1", "--allow-read", str(js / "hono_deno.ts"), str(port)], {}), "missing deno or js/node_modules/hono"),
        ("Fastify (Node)",     1, bench_tools.tool_available(NODE) and (nm / "fastify").is_dir(), lambda port: ([NODE, str(js / "fastify.cjs"), str(port)], {"NODE_ENV": "production"}), "missing node or js/node_modules/fastify"),
        ("Express (Node)",     1, bench_tools.tool_available(NODE) and (nm / "express").is_dir(), lambda port: ([NODE, str(js / "express.cjs"), str(port)], {"NODE_ENV": "production"}), "missing node or js/node_modules/express"),
        ("Go Fiber",           workers, built.get("go_fiber"), lambda port: ([str(built["go_fiber"]), str(port)], {"GOMAXPROCS": str(workers)}), skipped.get("go_fiber", "not built")),
        ("Go Gin",             workers, built.get("go_gin"),   lambda port: ([str(built["go_gin"]), str(port)], {"GOMAXPROCS": str(workers)}), skipped.get("go_gin", "not built")),
        ("Go net/http",        workers, built.get("go_std"),   lambda port: ([str(built["go_std"]), str(port)], {"GOMAXPROCS": str(workers)}), skipped.get("go_std", "not built")),
        ("Rust Axum (Tokio)",  workers, built.get("axum"),     lambda port: ([str(built["axum"]), str(port)], {"WORKERS": str(workers)}), skipped.get("Rust Axum (Tokio)", "not built")),
    ]

    frameworks = []
    skipped_list = {}
    for fw_name, fw_workers, ok_ready, make_cmd, reason in candidates:
        if ok_ready:
            frameworks.append((fw_name, fw_workers, make_cmd))
        else:
            why = reason or skipped.get(fw_name, "unavailable")
            skipped_list[fw_name] = why
            print(f"  [SKIP] {fw_name:20s}: {why}", flush=True)

    print(
        f"=== Web Framework Benchmark ({len(frameworks)} frameworks, {rounds} shuffled rounds, "
        f"{start_runs} timed starts, {CONNS} conns, {THREADS} kqueue threads, {DUR_MS}ms/endpoint) ===",
        flush=True,
    )

    versions, commits = _collect_versions(lumora_path)
    ep_keys = [ep for ep, _, _ in ENDPOINTS] + ["json_p16"]

    # Warm up and measure startup times (no server timed on first launch after build)
    start_samples_by_fw = {}
    per_fw_rounds = {fw_name: [] for fw_name, _, _ in frameworks}
    per_fw_errors = {}
    run_order = []

    def _build_report(final=False):
        rows = []
        failures = dict(per_fw_errors)
        for fw_name, fw_workers, _ in frameworks:
            if fw_name in failures:
                continue
            fw_samples = per_fw_rounds[fw_name]
            if not fw_samples:
                if final:
                    failures[fw_name] = f"0/{rounds} completed rounds"
                continue
            if final and len(fw_samples) != rounds:
                failures[fw_name] = f"only {len(fw_samples)}/{rounds} completed rounds"
                continue
            s_times = start_samples_by_fw.get(fw_name, [])
            ep_summary = {}
            for k in ep_keys:
                k_rows = [s["endpoints"][k] for s in fw_samples]
                p50_vals = [r["p50_us"] for r in k_rows if r.get("p50_us") is not None]
                p99_vals = [r["p99_us"] for r in k_rows if r.get("p99_us") is not None]
                ep_summary[k] = {
                    "ok": int(statistics.median(r["ok"] for r in k_rows)),
                    "err": sum(r["err"] for r in k_rows),
                    "rps": round(statistics.median(r["rps"] for r in k_rows), 1),
                    "rps_samples": [r["rps"] for r in k_rows],
                    "p50_us": int(statistics.median(p50_vals)) if p50_vals else None,
                    "p99_us": int(statistics.median(p99_vals)) if p99_vals else None,
                }
            rss_vals = [s["rss_mb"] for s in fw_samples if s["rss_mb"] is not None]
            cpu_vals = [s["cpu_seconds"] for s in fw_samples if s["cpu_seconds"] is not None]
            rows.append({
                "name": fw_name,
                "workers": fw_workers,
                "startup_ms": round(statistics.median(s_times), 2) if s_times else None,
                "startup_samples_ms": s_times,
                "rss_mb": round(statistics.median(rss_vals), 2) if rss_vals else None,
                "cpu_seconds": round(statistics.median(cpu_vals), 4) if cpu_vals else None,
                "cpu_samples_seconds": cpu_vals,
                "endpoints": ep_summary,
            })
        return {
            "host": bench_tools.host_info(),
            "versions": versions,
            **commits,
            "settings": {
                "rounds": rounds,
                "start_runs": start_runs,
                "connections": CONNS,
                "threads": THREADS,
                "warm_ms": WARM_MS,
                "dur_ms": DUR_MS,
                "default_workers": workers,
            },
            "run_order": run_order,
            "skipped": skipped_list,
            "failures": failures,
            "frameworks": rows,
        }

    def _save_report(final=False):
        if output is not None:
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_text(json.dumps(_build_report(final=final), indent=2) + "\n")

    for fw_name, _, make_cmd in frameworks:
        try:
            start_samples_by_fw[fw_name] = _warmup_and_time_starts(make_cmd, {}, start_runs=start_runs)
        except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as e:
            start_samples_by_fw[fw_name] = []
            per_fw_errors[fw_name] = f"startup failed: {e}"
            print(f"  [ERR ] {fw_name} startup failed: {e}", flush=True)
            _save_report(final=False)

    rng = random.Random(2027)

    for r_idx in range(rounds):
        order = rng.sample(frameworks, len(frameworks))
        run_order.append([fw_name for fw_name, _, _ in order])
        print(f"\n--- Round {r_idx + 1}/{rounds} ---", flush=True)
        for fw_name, fw_workers, make_cmd in order:
            if fw_name in per_fw_errors:
                continue
            port = pick_port()
            cmd, extra_env = make_cmd(port)
            env = os.environ.copy()
            env.update(extra_env)
            proc = None
            try:
                proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                wait_ready(port, proc)
                ep_res = {}
                for ep_name, _, _ in ENDPOINTS:
                    rf, exp, status = req_files[ep_name]
                    cp = subprocess.run(
                        [load_bin, str(port), str(THREADS), str(CONNS), "1", str(WARM_MS), str(DUR_MS), rf, exp, status],
                        capture_output=True, text=True, timeout=15 + (WARM_MS + DUR_MS) / 1000.0,
                    )
                    data = json.loads(cp.stdout.strip()) if cp.stdout.strip() else {"ok": 0, "err": 1, "rps": 0.0, "p50_us": None, "p99_us": None}
                    if cp.returncode != 0 or data.get("err", 0) > 0 or data.get("ok", 0) == 0:
                        raise RuntimeError(f"{ep_name} failed (rc={cp.returncode}): {cp.stdout.strip()} {cp.stderr.strip()}")
                    ep_res[ep_name] = data

                rf, exp, status = req_files["json"]
                cp16 = subprocess.run(
                    [load_bin, str(port), str(THREADS), str(CONNS), "16", str(WARM_MS), str(DUR_MS), rf, exp, status],
                    capture_output=True, text=True, timeout=15 + (WARM_MS + DUR_MS) / 1000.0,
                )
                data16 = json.loads(cp16.stdout.strip()) if cp16.stdout.strip() else {"ok": 0, "err": 1, "rps": 0.0, "p50_us": None, "p99_us": None}
                if cp16.returncode != 0 or data16.get("err", 0) > 0 or data16.get("ok", 0) == 0:
                    raise RuntimeError(f"json_p16 failed (rc={cp16.returncode}): {cp16.stdout.strip()} {cp16.stderr.strip()}")
                ep_res["json_p16"] = data16

                rss_mb = pgid_rss_mb(proc.pid)
                cpu_s = pgid_cpu_seconds(proc.pid)
                per_fw_rounds[fw_name].append({"rss_mb": rss_mb, "cpu_seconds": cpu_s, "endpoints": ep_res})
                rss_txt = f"{rss_mb:5.1f}MB" if rss_mb is not None else "  N/A  "
                print(
                    f"  {fw_name:20s} | rss={rss_txt} | cpu={cpu_s}s | "
                    f"txt={ep_res['plaintext']['rps']:8.0f} | json={ep_res['json']['rps']:8.0f} | "
                    f"param={ep_res['param']['rps']:8.0f} | post={ep_res['post_json']['rps']:8.0f} | "
                    f"p16={ep_res['json_p16']['rps']:9.0f}",
                    flush=True,
                )
            except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as e:
                per_fw_errors[fw_name] = str(e)
                print(f"  [ERR ] {fw_name:20s}: {e}", flush=True)
            finally:
                if proc is not None:
                    kill_proc(proc)
                _save_report(final=False)
                time.sleep(0.1)

    report = _build_report(final=True)
    if output is not None:
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, indent=2) + "\n")
        print(f"\nSaved results to {output}")
    else:
        print("\nNote: pass --output PATH to write JSON results (tracked results_frameworks.json left unchanged).")

    return 1 if report["failures"] else 0


def main():
    parser = argparse.ArgumentParser(description="Run macOS HTTP web framework benchmark suite")
    parser.add_argument("--work", type=Path, default=FW_DIR, help="Work directory for built servers and dependencies")
    parser.add_argument("--lumora", type=Path, default=None, help="Path to local lumora package checkout")
    parser.add_argument("--rounds", type=int, default=5, help="Number of shuffled rounds per endpoint (default: 5)")
    parser.add_argument("--start-runs", type=int, default=5, help="Number of timed cold starts after warmup (default: 5)")
    parser.add_argument("--workers", type=int, default=1, help="Worker/GOMAXPROCS limit for multi-core frameworks (default: 1)")
    parser.add_argument("--output", type=Path, default=None, help="Output JSON path (must not already exist unless --overwrite)")
    parser.add_argument("--overwrite", action="store_true", help="Allow overwriting --output if it exists")
    args = parser.parse_args()
    if args.rounds < 1 or args.start_runs < 1 or args.workers < 1:
        parser.error("rounds, start-runs, and workers must be positive")
    if args.output is not None and args.output.exists() and not args.overwrite:
        parser.error(f"{args.output} already exists; choose a new path or pass --overwrite")
    return run_suite(
        work=args.work.resolve(),
        lumora_path=args.lumora.resolve() if args.lumora else None,
        rounds=args.rounds,
        start_runs=args.start_runs,
        workers=args.workers,
        output=args.output.resolve() if args.output else None,
    )


if __name__ == "__main__":
    sys.exit(main())
