# HTTP framework benchmark

For Linux x86-64 (with CPU pinning via `taskset` and the Go load generator), see [linux/README.md](linux/README.md).

## Running on macOS

Build Luma first (`make`) and optionally clone [Lumora](https://github.com/luma-lang/lumora) next to the Luma checkout (`../lumora`). Prepare a scratch work directory with the pinned JS and Go framework dependencies:

```sh
work=$(mktemp -d)
mkdir -p "$work/js" "$work/go_fiber" "$work/go_gin"
(
    cd "$work/js" || exit 1
    npm init -y
    npm install --no-audit --no-fund --ignore-scripts --save-exact \
        elysia@1.4.34 express@5.3.0 fastify@5.12.10 hono@4.13.28
)
(
    cd "$work/go_fiber" || exit 1
    go mod init bench_go_fiber
    go get github.com/gofiber/fiber/v2@v2.52.16
)
(
    cd "$work/go_gin" || exit 1
    go mod init bench_go_gin
    go get github.com/gin-gonic/gin@v1.13.0
)
python3 bench/bench_frameworks/run_bench_frameworks.py \
    --work "$work" --lumora ../lumora --rounds 5 --start-runs 5 --workers 1 \
    --output "$work/results_frameworks.json"
```

`run_bench_frameworks.py` compiles `load_http.c` and `linux/axum` automatically, runs `luma install` for Lumora, prints `[SKIP]` for any missing optional runtime or dependency, performs an untimed warmup launch before timing five starts per server, shuffles five rounds across all frameworks, records per-round throughput, worker limits, process-group CPU time, tool versions, and commits, and exits nonzero if any endpoint reports errors.
