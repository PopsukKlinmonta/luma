# Compiler latency, string allocation and networking on Linux x86-64

On 1 January 2027 we compared the assembly compilers from [v0.11.0](https://github.com/luma-lang/luma/releases/tag/v0.11.0),
[main at b30bd4b](https://github.com/luma-lang/luma/commit/b30bd4b) and
[the patch at 96d4002](https://github.com/luma-lang/luma/commit/96d40026ebfbf6d4611da2585686337116ce1e68).
The machine ran Linux 7.4.0 on a Ryzen 9 5950X. Several suites ran concurrently on different CPUs.
All three compilers used the same source for each comparison.

Times are in milliseconds. Each pair of times gives the minimum and median.
The change column gives the median of the percentage changes within each round relative to main.
This can differ from comparing the two medians. Intervals use the 2.5th and 97.5th percentiles
of 10,000 bootstrap resamples of the paired changes with Python seed 7331.
The runtime samples label the three builds `release`, `base` and `next`.

## Compiler

The parser handles casts, coalescing and pipelines in the existing operator loop.
The [compiler comparison](samples/compiler.json) used CPU 5, three warmups and
180 shuffled rounds for each command. The three programs built by main and the patch
were byte-identical. The compiler shrank from 1,087,824 to 1,087,680 bytes.

| Command | v0.11.0 | Main | Patch | Change |
| --- | ---: | ---: | ---: | ---: |
| Hello check | 0.274 / 0.288 | 0.234 / 0.249 | 0.231 / 0.245 | −1.9% |
| Hello build | 0.434 / 0.450 | 0.303 / 0.318 | 0.301 / 0.312 | −1.4% |
| HTTP check | 1.420 / 1.472 | 0.996 / 1.026 | 0.960 / 0.995 | −3.0% |
| HTTP build | 2.492 / 2.565 | 2.055 / 2.117 | 2.016 / 2.083 | −1.7% |
| Eleven kernels check | 0.414 / 0.430 | 0.336 / 0.349 | 0.327 / 0.341 | −2.0% |
| Eleven kernels build | 0.781 / 0.810 | 0.543 / 0.566 | 0.526 / 0.560 | −1.4% |

All 154 answers matched on each of 40 launches per compiler. The [math suite](samples/math.json)
on CPU 12 also matched in all four modes with checksum `337164071`.
Its release executable stayed at 5,425 bytes. Hello stayed at 403 bytes.

From the checkout of the patch, build the other two revisions separately and set
`MAIN` and `RELEASE` to the paths to their compilers. Use a fresh output path.

```sh
make
taskset -c 5 python3 -B bench/bench20/compare_main.py --ci --baseline "$MAIN" \
  --previous "$RELEASE" --rounds 180 --launches 40 --output compiler.json
```

## Strings

The x86-64 runtime writes decimal digits directly into the string arena.
A signed value with up to fourteen decimal digits fits in a single 16-byte block.
Concatenation copies short strings using overlapping loads within the source.

The [string measurements](samples/strings.json) used CPU 9 and `--release --single-core`.
Each program ran twice to warm up, then 40 times in shuffled order. The
[Linux helper](../../../../bench20/linux_rss.c) measured elapsed time and peak RSS.
Every run checked the complete program output.

| Workload | v0.11.0 | Main | Patch | Change |
| --- | ---: | ---: | ---: | ---: |
| Create 200,000 temporary strings | 17.03 / 17.80 | 17.19 / 18.02 | 7.30 / 8.11 | −54.7% |
| Keep 200,000 decimal strings | 5.43 / 5.82 | 5.54 / 5.93 | 3.61 / 3.97 | −34.0% |

Peak RSS for the [retained strings](retained.lm) fell from 7,680 to 4,608 KiB in every round.
The [temporary string workload](../../../../bench20/linux_io_memory.py) stayed near the launcher's
measurement floor. Its executable grew from 2,867 to 2,955 bytes. The retained case grew from
2,249 to 2,255 bytes.

```sh
python3 -B bench/compare/linux-2027-01-01/assembly/runtime/run.py strings \
  --next build/luma --base "$MAIN" --release "$RELEASE" \
  --cpu 9 --warmups 2 --rounds 40 --output strings.json
```

## HTTP

The [HTTP samples](samples/http.json) use the unchanged `http_fast` example with
`--release --single-core` on CPU 3. The [load client](../../../http/elysia/load.c)
built with `-DHTTP_FAST -O3 -pthread` checked status, framing and body on each reply.
Four threads on CPUs 4, 6, 8 and 15 shared 64 persistent sockets. Each of 40 shuffled
rounds used 120 ms of warmup and 350 ms of measurement per server.

| GET /json | Pipeline depth | Main replies/s | Patch replies/s | Paired change and 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Same headers | 64 | 5,306,678 | 7,006,254 | +32.0% [+30.7%, +35.7%] |
| Alternating Host | 64 | 5,653,577 | 5,698,593 | +0.1% [−0.8%, +1.6%] |
| Different header layouts | 64 | 5,870,922 | 5,861,737 | +0.9% [−2.5%, +2.1%] |
| Same headers | 1 | 124,855 | 127,290 | +2.9% [+1.1%, +4.9%] |

The largest gain comes from comparing identical byte ranges in 16-byte blocks with SSE2.
Changing the headers removed the clear advantage at depth 64. The release compiler produced
5,243,985 replies/s for identical headers at depth 64. The patch grew the server from
14,727 to 14,871 bytes. The separate sequential bench20 TCP/HTTP server was byte-identical
across all three builds.

```sh
python3 -B bench/compare/linux-2027-01-01/assembly/runtime/run.py http \
  --next build/luma --base "$MAIN" --release "$RELEASE" \
  --server-cpu 3 --client-cpus 4,6,8,15 --threads 4 --clients 64 \
  --warm-ms 120 --ms 350 --rounds 40 --output http.json
```

## TCP

When only the length of a received string is needed, the Linux x86-64 backend
now checks 64 bytes at a time for a NUL. This preserves the first NUL position
and the result of a short read. Literal limits below 64 keep the original code.
The [reader](reader.lm) with a variable limit grew from 3,562 to 3,631 bytes.

The [TCP samples](samples/tcp.json) used a loopback sender on CPU 10 and a receiver
on CPU 7. The sender wrote 1 MiB blocks of `x` after the receiver signalled readiness.
The receiver used `net.recv(fd, limit).len()` and checked the complete byte count.
CPU time includes user and system time for the receiver process. Wall time runs
from the first send until the receiver prints the count. Each limit used two
warmups and 40 shuffled rounds. The 128 MiB run overlapped with other benchmarks.
We repeated the test with 256 MiB after the other suites finished.

| Transfer | Read limit | Receiver CPU change and 95% interval | Wall time change and 95% interval |
| --- | ---: | ---: | ---: |
| 128 MiB | 1 KiB | −3.7% [−5.4%, −2.1%] | −2.8% [−4.9%, −1.8%] |
| 128 MiB | 2 KiB | −3.9% [−6.6%, +0.1%] | −2.7% [−6.0%, +1.6%] |
| 128 MiB | 4 KiB | −3.8% [−5.5%, +1.7%] | −0.6% [−4.7%, +9.9%] |
| 256 MiB | 1 KiB | −1.9% [−2.5%, −1.4%] | −1.5% [−2.0%, −1.0%] |
| 256 MiB | 2 KiB | −5.9% [−7.7%, +0.4%] | −4.2% [−7.8%, +3.1%] |
| 256 MiB | 4 KiB | −5.6% [−7.8%, −1.1%] | −6.3% [−14.8%, +0.4%] |

The 1 KiB limit showed a repeatable reduction in CPU and wall time. Results at
larger limits varied. For example, with 128 MiB and 4 KiB reads, the separate
wall time medians rose from 47.48 to 55.22 ms despite a nearly flat paired change.
The larger transfer gave the opposite result. These tests measure a continuous
stream and do not establish a latency improvement for short requests.

```sh
python3 -B bench/compare/linux-2027-01-01/assembly/runtime/run.py tcp \
  --next build/luma --base "$MAIN" --release "$RELEASE" \
  --receiver-cpu 7 --sender-cpu 10 --sizes 128 256 --limits 1024 2048 4096 \
  --warmups 2 --rounds 40 --output tcp.json
```
