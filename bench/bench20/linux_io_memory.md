# Linux memory, file and socket benchmarks

[linux_io_memory.py](linux_io_memory.py) uses the programs from the historical
[allocation](bench_memory_all.py) and [I/O](bench_io_net.py) suites.
The allocation suite has 22 entries including both Luma compilers. Tcl has
no file or socket example, and Lua has no socket example. Missing compilers
and missing examples appear in `skipped`. No previous scores fill those gaps.

Build both compilers and pick an available processor on a quiet Linux host.
The example below pins the client, server and compiler to the same logical
CPU. Keep that choice consistent for every entrant. GCC is needed for the
memory monitor and the shared network client. Other toolchains are optional.

```sh
make
make bootstrap
taskset -c 7 python3 -B bench/bench20/linux_io_memory.py \
    --rounds 5 --json build/linux-io-memory.json
```

Each invocation needs a new output path. For a short correctness check,
add `--only Luma,Luma-Selfhost,C,Rust --rounds 1 --files 20 --requests 100`
in place of `--rounds 5`. Select one or more groups with `--suites memory,io,net`.
Choose the test filesystem with `TMPDIR` and report whether it is memory-backed.
The file test measures warm reads and writes without a durability barrier.

## Reading the report

- **Memory.** Fresh processes print `hello_42` or build 200,000 strings.
  The runner checks the length sum and last string. Both Luma compilers
  build the same string-concatenation churn source on both x86-64 and ARM64.
  [The launcher](linux_rss.c) times the child
  from fork to exit and reads peak RSS in KiB from Linux `wait4`.
  This avoids attributing the Python driver's resident memory to each
  program. A small pre-exec footprint remains, so treat differences near
  the minimal program's RSS with caution. For a multi-process build, RSS
  covers the largest process including waited-for descendants. It does
  not sum concurrent workers. The macOS footprint metric differs.
- **Compiler.** The runner records one build of the string workload after
  compiling the minimal program. Build time, peak RSS and output bytes
  are single observations. A Java class file excludes the JVM. Build caches,
  linking and language runtimes vary, so use repeated matched builds for
  compiler speed comparisons.
- **File I/O.** Each process signals readiness, then opens, reads or writes
  and closes a 4,096-byte file 1,000 times. The timer covers the start
  signal through the checksum line. The runner checks the checksum and
  compares the entire final output file.
- **Network.** A single C client sends 5,000 sequential requests over
  one persistent loopback connection and checks every response. The
  TCP server echoes four bytes. The HTTP server sends a fixed reply.
  These runs exclude connection setup, TLS, routing and JSON parsing.
  Both Luma compilers use the same byte-buffer socket servers on x86-64
  and ARM64.

The runner discards one complete warmup and shuffles the remaining tasks
with a recorded seed each round. The report preserves each sample and
reports a median only for complete series. Failed builds and incorrect
results appear in `errors` and cause a nonzero exit. A missing toolchain
alone only causes a nonzero exit if no workloads run.

For cross-language claims, follow the [comparison rules](../compare/README.md#rules-for-fair-comparisons).
A single run on one host is a starting point for a repeat measurement.
