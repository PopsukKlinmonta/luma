# Measuring Luma against C and Rust

Run these commands from the repository root on Linux x86_64. The full suite also needs GCC, Rust, Go and Python 3. Use a quiet machine and record CPU affinity, compiler versions and flags.

```sh
make
make test
make bench
python3 bench/compare/run_all.py -n 7 --http-reqs 5000
python3 bench/compare/logs/run.py -n 40
```

## What the measurements cover

- The math, sorting and systems programs use matching inputs and compare outputs. Compare single-core rows first. The threaded implementations differ in when they start and reuse threads.
- The HTTP benchmark runs fixed-response servers on loopback with one and eight client connections. Luma, C and Rust each have a single-worker configuration and a shared-listener pool capped at eight workers by CPU affinity. The harness verifies the thread count, warms each server with 200 requests, rotates the server order, checks the exact response and reports medians across rounds. The reported p99 is the median of each round's p99. This test excludes TLS, keep-alive and request parsing.
- The log benchmark measures a complete CLI invocation including process startup, a warmed file read, integer parsing, aggregation and output. It generates 750, 3,000 and 6,000 records and independently checks all three totals for every run. It shuffles program order with a fixed seed. It accepts `--luma PATH` and the `CC` environment variable. It can run separately on Windows and macOS with the full compiler, Rust and a C compiler installed.

## Local comparison with 9bfbd8d

These results are from a Ryzen 9 5950X with 32 logical CPUs running Linux x86_64. Each row uses one warmup and 40 timed runs per binary, in shuffled order. Times are wall-clock milliseconds including launch. All four builds of `math/math.lm` produced identical output and checksum `337164071`. Overflow checking was enabled throughout.

| Build | Before median / min | After median / min | Bytes before → after |
| --- | ---: | ---: | ---: |
| Debug, default | 6.946 / 4.221 | 7.101 / 4.202 | 4,794 → 5,178 |
| Debug, single core | 48.803 / 47.078 | 48.657 / 46.825 | 2,479 → 2,479 |
| Release, default | 6.720 / 4.263 | 6.392 / 4.248 | 4,899 → 5,331 |
| Release, single core | 48.424 / 46.185 | 48.469 / 47.481 | 2,584 → 2,584 |

The extra parallel code records cases where a reduction needs to run in source order. Single-core performance stayed close to baseline. The release hello program stayed at 413 bytes. The compiler grew from 1,082,472 to 1,090,336 bytes.

Two additional local probes used release, single-core builds. Counting the letter `a` in a 32 KiB argument of repeated `abcde` dropped from 461.818 to 0.324 ms, with minima of 450.092 and 0.254 ms. The executable grew from 1,189 to 1,253 bytes. The first access scans the string. Subsequent accesses to the same pointer in that function reuse its length.

A separate 320 × 180 ray tracer with 2 × 2 sampling and three bounces went from 216.319 to 137.778 ms, with minima of 207.693 and 134.367 ms. Its executable shrank from 25,545 to 22,687 bytes. GCC with `-O3 -ffp-contract=off` took 52.091 ms (minimum 50.594 ms). Every PPM matched the C reference byte for byte. These two local probes are outside the checked-in suite.

HTTP varied between two seven-round runs at 5,000 requests per mode. With eight workers and eight connections Luma measured 100,051 and 83,030 req/s, C measured 99,765 and 98,599 and Rust measured 97,776 and 83,255. The second run checked live thread counts. These measurements do not establish a consistent HTTP lead.

## Single-core radix sort

Run `python3 bench/compare/sort/radix.py -n 40` to compare the original
quicksort with stable integer radix sort. The script shuffles eight
binaries each round. They share the original quicksort edge cases, input
generator and output checks. Only the main 40 sorts of 10,000 integers
switch algorithms. Each radix implementation reuses 80,000 bytes of
scratch space. The C and Rust rows include both the original 8-bit
digits and tuned 11-bit digits.

Luma samples the first 128 keys of unsorted arrays with at least 4,096
elements. For a sampled span of 17 to 21 bits, it tries an aligned
21-bit interval. The first scan checks every key and builds both
histograms (11 + 10 bits, 24 KiB on the stack). Any outlier triggers a
full min/max scan before either array is changed. The general path uses
8-bit or 11-bit digits according to array size and span.

On a Ryzen 9 5950X running Linux x86_64, the following command ran 80
shuffled rounds after warmup. Times include startup, input generation,
sorting and verification. The fastest two medians differed by 1.3%.

```sh
taskset -c 4 python3 bench/compare/sort/radix.py -n 80
```

| 40 × 10,000 signed keys | Median | Minimum | Executable |
| --- | ---: | ---: | ---: |
| Luma adaptive | 3.486 ms | 3.306 ms | 8,366 B |
| GCC -O3, 11-bit | 3.655 ms | 3.509 ms | 20,216 B |
| Rust -O, 11-bit | 3.531 ms | 2.821 ms | 523,088 B |

### Measuring the final TCP send on Linux

Run `python3 bench/compare/run_all.py --only http -n 40 --http-reqs 5000`.
The C server now has a second single-worker configuration built with
`-DCOALESCE_CLOSE`. It passes `MSG_MORE` when sending the response so
Linux can combine the last payload with the TCP FIN. Luma selects this
flag automatically on Linux x86_64 for a direct send immediately followed
by closing the same immutable TCP descriptor. Keep-alive exchanges
and nested sends retain ordinary send behavior.

For the closer comparison on Linux x86_64, pin each single worker to
one CPU and use the other eight CPUs for the load generator. Adjust
the CPU list to suit the machine.

```sh
taskset -c 1-9 python3 bench/compare/http/paired.py --cpu 4 -n 80
```

The runner balances launch order, uses the same loopback port for both
servers in each round and rotates through three ports. Each sample
includes 400 warmup requests followed by 5,000 fresh connections. The
client verifies the entire response and EOF. Both servers coalesce
the response with FIN and read up to 1,024 bytes of request data.

| One worker, eight clients | Median requests/s | Median p99 | Executable |
| --- | ---: | ---: | ---: |
| Luma | 95,361 | 187.0 µs | 906 B |
| GCC -O3 with MSG_MORE | 95,978 | 182.9 µs | 16,576 B |

On the same Ryzen host Luma finished ahead in 41 of 80 rounds. The
median of the paired differences was +0.21% for Luma, with a bootstrap
95% interval of −1.15% to +1.32%. This is a statistical tie. The
paired statistic compares each round before taking the median, so its
sign can differ from the difference between the two overall medians.

On Linux x86_64 a discarded `net.recv` with a literal limit of 1 to
4,096 bytes uses temporary stack space. This server needs no 320 KiB
receive ring. Reads whose results are used retain the shared buffer.

### Earlier local results after 402da37

The Ryzen 9 5950X Linux x86_64 machine ran the checked release builds
in shuffled order over 40 rounds. Sorting ran on CPU 4 with one warmup.
Times include startup, data generation, verification and printing.

| Sort of 40 × 10,000 integers | Luma | GCC -O3 | Rust -O |
| --- | ---: | ---: | ---: |
| Quicksort | 18.888 ms | 19.139 ms | 18.354 ms |
| 8-bit radix | See earlier run below | 5.647 ms | 5.248 ms |
| 11-bit radix | 4.756 ms | 3.797 ms | 3.691 ms |

A separate single-worker HTTP run pinned each server to CPU 4 and
used eight clients on other cores. Each round included 400 warmup
requests followed by 5,000 verified fresh connections. The table shows
median requests per second. The general HTTP runner also exercises one
client and multi-worker servers and does not pin each server separately.

| Luma 402da37 | Luma with final-send optimization | C | C with MSG_MORE | Rust |
| ---: | ---: | ---: | ---: | ---: |
| 59,274 | 93,706 | 60,120 | 94,054 | 57,697 |

The two coalescing configurations were close. Luma finished ahead
of tuned C in 19 of the 40 paired rounds.

## HTTP keep-alive

Run `python3 bench/compare/http/keepalive.py -n 40` to time a single
checked Luma worker with 11-byte and 16 KiB static bodies. Use
`--baseline /path/to/older/luma` to build both versions and shuffle
their order each round. On Linux, `--cpu 4` pins the servers to CPU 4.
Run the client on a separate core when comparing results.

Each server accepts one persistent connection. The client warms it
with 200 exchanges and verifies every response, including headers.
The server receives exactly the fixed request length before sending
a reply. This isolates static response transmission. It excludes
connection setup, pipelining, general request parsing and TLS.

### Earlier single-core measurements at 402da37

On the Linux x86_64 Ryzen 9 5950X, 40 shuffled rounds produced the
following medians. All Luma builds used release mode with overflow
and bounds checks enabled. The radix run used CPU 4. The keep-alive
client used CPU 6, with the server on CPU 4 and 1,000 requests per
round. The baseline compiler predates the x86_64 send changes.

| Sort of 40 × 10,000 integers | Luma | GCC -O3 | Rust -O |
| --- | ---: | ---: | ---: |
| Original quicksort | 19.326 ms | 18.882 ms | 18.094 ms |
| Radix with scratch | 7.245 ms | 5.592 ms | 5.180 ms |

| HTTP workload | Before req/s | After req/s |
| --- | ---: | ---: |
| Keep-alive, 11 B | 64,364 | 65,129 |
| Keep-alive, 16 KiB | 38,673 | 54,071 |
| Fresh connections, 11 B, one client | 16,640 | 16,608 |
| Fresh connections, 11 B, eight clients | 59,310 | 60,076 |

The fresh-connection runs used the existing HTTP client with 2,000
requests per round, one worker on CPU 4 and separate client CPUs.
C and Rust measured 16,551 and 16,476 req/s with one client and
60,213 and 57,735 with eight. Small differences varied across rounds.
