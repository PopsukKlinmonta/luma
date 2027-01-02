# Static JSON over HTTP/1.1

This Linux x86-64 benchmark compares the [Luma epoll example](../../../../examples/http_epoll/)
with [two Elysia routes](server.ts) running on Bun. Both listen on
127.0.0.1 and return the same 12 bytes of JSON, including a final newline.
It measures loopback throughput for static GETs. There is no TLS,
authentication, database access or application work per request.

The default example is `http_epoll`. Use [`--example http_fast`](http_fast.md)
to compare the worker example and Elysia on `/json` with a 27-byte body.
The request and reply sizes differ between the two benchmarks.

## Run it

Use a machine with glibc, Python 3.9+, npm, `taskset` and a C compiler
with pthreads. The npm lockfile pins Elysia and the Linux x64 Bun binary.
Start in the repository root and choose separate cores for the servers
and the client. The first run uses eight connections with a single
request outstanding on each.

```sh
make
cd bench/compare/http/elysia
npm ci --ignore-scripts
python3 run.py --server-cpus 4 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 8 --depth 1 --warm-ms 250 --ms 1000 --json /tmp/eight.json
python3 run.py --server-cpus 4 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 64 --depth 16 32 64 --warm-ms 250 --ms 1000 --json /tmp/single.json
python3 run.py --server-cpus 0 1 2 3 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 64 --depth 16 --warm-ms 250 --ms 1000 --json /tmp/four.json
python3 run.py --server-cpus 0 1 2 3 4 5 6 7 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 128 --depth 1 16 --warm-ms 250 --ms 1000 --json /tmp/multi.json
```

Each server CPU runs one process on its own port. Clients connect to
ports round-robin. A server with four workers here uses four listeners.
The driver starts up to one thread per client CPU. It sends one batch per
connection and waits for that entire batch before sending another.
`--depth 1` disables pipelining on the client. `--depth 32` allows 32
outstanding requests **per connection**. Depth can range from 1 to 64.

## Requests and replies

All requests are 65 bytes. Use `--headers` to select one workload or
leave it at `all` to run all four.

| Workload | What changes between requests |
| --- | --- |
| `same` | Each GET requests `/health` with `Host: localhost`. |
| `vary` | The Host value changes on every request to `/health`. |
| `routes` | GETs alternate between `/health` and `/`. A six-byte field on `/` keeps the request length constant. |
| `fields` | Host and X-Request-ID values change length on every GET. HTTP/1.1 keeps the connection open without an explicit Connection field. |

Luma checks each candidate against up to two validated GETs from the same
connection. This can help when a client polls two routes. `load.c` prebuilds
eight batches so `fields` cycles through eight distinct Host widths even at
depth 1, forcing a fresh parse on every request. After
three full parses in one read, the current epoll example skips further
comparisons for the rest of that read.
The Luma example accepts a small HTTP subset. Elysia uses static
`Response` objects. Bun adds Date and ETag, while Luma sends an explicit
keep-alive header. In these runs the complete replies were 146 bytes
for Elysia and 107 bytes for Luma. Both the server and the client process
those extra bytes.

[The client](load.c) checks the HTTP/1.1 status, Content-Length,
Content-Type and all body bytes, including responses split across reads.
A bad reply, disconnect or timeout fails the run. The timed interval
starts at a common barrier after warmup. It ends when the last client
has verified its outstanding replies. Startup and TCP connection setup
are outside the interval. The JSON output includes the order, counts,
elapsed seconds, versions and CPU assignments for each comparison.

## Local measurements

The tables give median and minimum requests per second over [six rounds](measurements.csv)
on a Ryzen 9 5950X running Linux x86-64. Each round starts fresh
processes, warms up for 250 ms and measures for one second. The first
server alternates each round. The full Luma 0.10.11 compiler built the
[example at 2ee9340](https://github.com/luma-lang/luma/tree/2ee9340/examples/http_epoll)
with `--release --single-core` and all safety checks enabled.
Elysia 1.4.34 ran on Bun 1.5.0. GCC 16.2 built the client with
`-O3 -pthread`. CPU assignments match the commands above.

One worker with eight clients and no pipelining handled 136,547 repeated
GETs per second on Luma and 127,998 on Elysia. With 64 clients and 32
requests per batch, the medians rose to 2.59 million and 1.90 million.
Changing field lengths reversed the result at that depth. Elysia served
2.01 million requests per second and Luma served 1.14 million.

### Repeated GET

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 136,547 / 135,554 | 127,998 / 126,999 |
| 1 | 64 | 16 | 1,575,205 / 1,529,200 | 1,321,908 / 1,315,676 |
| 1 | 64 | 32 | 2,586,453 / 2,571,541 | 1,895,256 / 1,887,883 |
| 1 | 64 | 64 | 3,884,019 / 3,852,033 | 2,486,980 / 2,360,586 |
| 4 | 64 | 16 | 6,249,821 / 6,228,257 | 5,098,899 / 4,963,754 |
| 8 | 128 | 1 | 1,064,919 / 1,010,290 | 995,466 / 958,733 |
| 8 | 128 | 16 | 12,148,412 / 11,820,103 | 9,472,852 / 9,281,181 |

### Changing Host

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 135,646 / 133,400 | 128,171 / 124,141 |
| 1 | 64 | 16 | 1,507,136 / 1,472,400 | 1,323,177 / 1,321,369 |
| 1 | 64 | 32 | 2,416,806 / 2,368,670 | 1,894,324 / 1,870,417 |
| 1 | 64 | 64 | 3,507,610 / 3,432,781 | 2,428,610 / 2,300,946 |
| 4 | 64 | 16 | 5,889,803 / 5,776,610 | 5,116,150 / 4,955,334 |
| 8 | 128 | 1 | 1,057,125 / 1,029,012 | 1,007,111 / 975,010 |
| 8 | 128 | 16 | 11,693,187 / 11,361,514 | 9,519,173 / 9,273,281 |

### Alternating routes

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 136,532 / 135,100 | 126,745 / 122,223 |
| 1 | 64 | 16 | 1,443,254 / 1,440,415 | 1,309,581 / 1,303,892 |
| 1 | 64 | 32 | 2,357,644 / 2,327,203 | 1,882,409 / 1,796,327 |
| 1 | 64 | 64 | 3,534,349 / 3,523,169 | 2,455,686 / 2,426,456 |
| 4 | 64 | 16 | 5,670,606 / 5,459,454 | 5,102,944 / 5,062,297 |
| 8 | 128 | 1 | 1,073,776 / 967,134 | 1,009,723 / 979,131 |
| 8 | 128 | 16 | 10,810,675 / 10,380,363 | 9,355,763 / 9,023,654 |

### Changing field lengths

> **Note on historical depth-1 rows:** The two depth-1 rows below (1 worker / 8
> clients and 8 workers / 128 clients) were recorded with an earlier 2-batch
> `load.c` that alternated only two requests at depth 1, which `http_epoll`'s
> 2-entry connection cache recognized without re-parsing. `load.c` now prebuilds
> 8 batches so depth 1 forces a fresh parse on every request; re-run `run.py`
> on Linux x86-64 to replace those two historical rows.

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 136,580 / 133,465 | 128,386 / 127,496 |
| 1 | 64 | 16 | 915,911 / 913,880 | 1,362,076 / 1,344,615 |
| 1 | 64 | 32 | 1,144,704 / 1,104,063 | 2,008,974 / 1,915,862 |
| 1 | 64 | 64 | 1,340,716 / 1,321,181 | 2,656,010 / 2,626,855 |
| 4 | 64 | 16 | 3,594,526 / 3,578,419 | 5,287,533 / 5,193,938 |
| 8 | 128 | 1 | 1,065,937 / 1,003,522 | 1,010,353 / 949,715 |
| 8 | 128 | 16 | 6,862,095 / 6,725,834 | 10,049,862 / 9,770,460 |
