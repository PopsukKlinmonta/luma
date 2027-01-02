# Measuring Luma performance

Run these commands from the repository root on Linux x86_64. The full suite also needs GCC, Rust, Go and Python 3. Use a quiet machine and record CPU affinity, compiler versions and flags.

```sh
make
make test
make bench
python3 bench/compare/run_all.py -n 7 --http-reqs 5000
python3 bench/compare/logs/run.py -n 40
python3 bench/compare/files/run.py --clang clang --rounds 11
python3 bench/compare/processing/run.py --rounds 45 --cc gcc --checked-rust
python3 -B bench/compare/sum/run.py --clang clang --rounds 40 --json build/sums.json
```

## Results to reproduce

The [Calx and Blood comparison](calx/) measures single-core application
builds, integer arithmetic, binary search and two log parsers. Run
`python3 -B bench/compare/calx/check.py` to check the bundled results and
the current Luma binary against the same inputs without installing the
other compilers.

- [Checked loops](loops/) ran faster on both measured seeds than the 12 tested C and Rust builds.
- [Checked vector sums](sum/) compare fixed and runtime inputs with ordered and AVX2 implementations in C and Rust. The comparison needs Linux x86-64 with AVX2.
- [Access logs](logs/) took about 31% less time after the branch optimization. GCC still processed the same logs faster.
- [Adaptive sorting](sort/) and [matching renderers](render/) still show gaps. Compare the same algorithm in every language.
- [Dynamic HTTP](service/results.md) checks parsed requests, runtime data and serialized replies over a shared transport. Fixed replies measure a different workload.

## Run the matched suite

On Linux x86-64 the following command checks nested loops, integer GCD,
both orders of an ASCII range test, quicksort, adaptive and fixed radix
sorts, and HTTP with one and eight connections. It needs GCC, Rust and
Python 3. The optional `--clang` adds a second C compiler for loops and
sorting. Save each run in a new directory.

```sh
python3 bench/compare/run_all.py --only matched -n 40 --http-reqs 5000 --clang clang --results build/comparisons
python3 bench/compare/render/run.py --luma ./build/luma -n 40 --json build/comparisons/render.json
```

The [loop runner](loops/run.py) checks each output against Python before
collecting paired samples. Each child reads the input and waits for a start
signal. Timing includes the signal and the output line. The ASCII tests
process the same bytes 32 times and carry the result between passes.
Use `--seed 5827` for another input. For loops and sorting, `--tuned`
adds native CPU and LTO builds and `--pgo` also trains separate profiles.
See the [tool requirements](sort/README.md#comparing-tuned-builds).

HTTP uses GCC and Rust at optimization level 3. Each gets a Linux
`MSG_MORE` variant as well as the original server, with one worker and a
shared listener pool. Both use the same byte checks. These fixed replies
measure socket overhead. They exclude TLS, parsing and application work.
The [rendering runner](render/) checks every pixel, and includes separate
arithmetic tests. CI stores a short run of all four reports for inspection.
CI fails on wrong results. Use a quiet machine and longer runs for timing.

## Rules for fair comparisons

Our [performance goal](../../TODO.md#performance-and-binary-size) applies to each workload. Use these rules for new claims. Existing measurements cover only the programs, flags and machines listed with them.

1. **Define the work first.** Choose the primary metric, inputs, precision, resource limits and timing boundaries before tuning. Match cores, workers, concurrency and warmup. Separate single-core and multicore results. For a service, measure throughput at the same p99 latency and error limits. Report CPU and memory use.
2. **Give every language the same improvements.** Port source optimizations in all directions, including algorithms, data layout, buffer reuse, batching and SIMD. Tune each port and keep faster alternatives. If a port is missing, flag the comparison as incomplete. Never weaken a competitor or hard-code benchmark answers.
3. **Isolate compiler changes.** Build unchanged Luma source with the old and new compilers. For cross-language compiler comparisons, match algorithms. Run per-pixel and scanline rendering as separate cases. For applications, let each language use its fastest correct approach with the same user-visible behavior. Measure complete HTTP requests separately from fixed socket replies.
4. **Tune the builds.** Keep Luma's safety checks on in `--release`. Start with GCC and Clang `-O3` and `rustc -C opt-level=3`. Report portable builds separately from tuned builds. Try native CPU flags, link-time optimization and profile-guided optimization where available. Use separate training and evaluation data. Keep the faster baseline if extra flags hurt. Document unavailable tools and differences in overflow, bounds and floating-point behavior.
5. **Verify and repeat.** Check results against an independent reference, including edge cases and inputs held back from tuning. Reject incorrect results and undefined behavior. Rotate execution order in paired rounds. Publish sources, commands, versions, hardware, raw samples, medians and uncertainty. The [paired HTTP test](http/paired.py) shows how to estimate a 95% interval for the median difference.
6. **Count wins per workload.** Compare checked Luma with the fastest valid C build and the fastest valid Rust build for that case. Confirm the lead over both on fresh runs. If either 95% interval for the paired difference includes zero, the lead is unproven. Publish losses, ties and missing results alongside wins. Reopen the comparison when a faster implementation appears.

## What the measurements cover

- The math, sorting and systems programs use matching inputs. Every measured run must match the complete output in the workload’s `expected.txt`, including the first Luma build. Verify any fixture change with an independent implementation. Compare single-core rows first. The threaded implementations differ in when they start and reuse threads.
- The HTTP benchmark runs fixed-response servers on loopback with one and eight client connections. Luma, C and Rust each have a single-worker configuration and a shared-listener pool capped at eight workers by CPU affinity. The harness verifies the thread count, warms each server with 200 requests, rotates the server order, checks the exact response and reports medians across rounds. The reported p99 is the median of each round's p99. This test excludes TLS, keep-alive and request parsing.
- The [Elysia comparison](http/elysia/) runs two static JSON routes on persistent sockets. Compare individual requests with batches, then change the Host header or alternate routes.
- The log benchmark measures a complete CLI invocation including process startup, a warmed file read, integer parsing, aggregation and output. It generates 750, 3,000 and 6,000 records and independently checks all three totals for every run. It shuffles program order with a fixed seed. It accepts `--luma PATH` and the `CC` environment variable. It can run separately on Windows and macOS with the full compiler, Rust and a C compiler installed.
- The [file benchmark](files/README.md) times warm reads, same-size replacements and new files separately. Pass `--clang clang --pgo` to test GCC, Clang and Rust with native, LTO and profile-guided builds. The tests include aligned reads and in-place overwrites. `read-helper-text` moves the length and byte checks into a function.
- The [processing benchmark](processing/README.md) measures growing vectors, scanning signed integers and folding ASCII before hashing. It checks each result independently and can compare two Luma compilers, optimized Rust, checked Rust and C in shuffled order.

## Checked x86_64 loops and recursion

On a Ryzen 9 5950X running Linux, each program ran once to warm up and
40 more times in shuffled order on CPU 4. Times include process launch.
The table gives median / minimum milliseconds. All outputs matched byte
for byte. Luma used `--release --single-core`, GCC 16.2 used `-O3` and
Rust 1.99.1 used `-C opt-level=3`.

| Program | Luma 5a6e6f3 | Luma after | C | Rust |
| --- | ---: | ---: | ---: | ---: |
| Integer math | 46.41 / 46.17 | 38.66 / 38.40 | 46.73 / 46.39 | 51.25 / 50.85 |
| Algorithms | 18.22 / 17.96 | 18.16 / 17.92 | 26.83 / 26.36 | 27.44 / 26.84 |
| Quicksort | 16.93 / 16.77 | 16.93 / 16.84 | 17.32 / 17.22 | 16.59 / 16.25 |

Integer math includes recursive Fibonacci. For pure additive recurrences
with two constant decrements, the compiler now evaluates up to 12 results
above the base case at compile time. It stops before any overflowing sum.
This reduces the number of runtime calls, so the timing measures the
complete computation and cannot be used to estimate the cost of one call.
The compiler also uses unsigned 32-bit division when both operands fit
and keeps signed 64-bit division for other inputs.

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
quicksort with stable integer radix sort. The [sort runner](sort/) shuffles ten
binaries each round. They share the original quicksort edge cases, input
generator and output checks. Only the main 40 sorts of 10,000 integers
switch algorithms. Each radix implementation reuses 80,000 bytes of
scratch space. C and Rust include the same adaptive algorithm alongside fixed 8-bit
and 11-bit digits. The measurements below predate those adaptive ports.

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

For four-byte TCP echoes, fixed HTTP keep-alive, or a fresh-connection
comparison with one process per CPU, see [the Linux networking runners](http/README.md).
They support a baseline compiler, tuned Rust and Luma controls, exact reply
checks and server CPU measurements.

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
