# Healthcheck

Check whether a local worker is making progress, a service is ready, an export
contains data or a queue has grown too large. Run it once from cron or Task Scheduler, or use
[watch mode](#watch-a-worker-on-linux) to check a Linux service continuously. The checks read local files and run no external commands. On Linux you can also [serve a summary over HTTP](#serve-a-health-report) and [save history](history/).

## Build and try it

Use the full Luma compiler (0.10.10 or later). From this directory, run

```sh
luma test
luma build --release
./build/release/healthcheck --check sample.conf
```

On Windows the executable is `build\release\healthcheck.exe`. The sample
describes a web service and an import worker. The `--check` flag validates the
configuration without opening the service files.

For a self-contained demonstration on Linux or macOS, run these commands in
the same directory. The worker's counter stays at 7, so the command should
exit with code 1.

```sh
demo=$(mktemp -d)
cp sample.conf "$demo/"
mkdir "$demo/state"
printf 'ready\n' > "$demo/state/web.status"
printf '7\n' > "$demo/state/importer.count"
printf 'id\n' > "$demo/state/export.csv"
: > "$demo/state/pending jobs"
./build/release/healthcheck --window-ms 250 "$demo/sample.conf"
```

```text
web  ready  ok
importer  heartbeat  insufficient_progress  observed=0 threshold=1
last-export  min-bytes  ok  observed=3 threshold=1
backlog  max-bytes  ok  observed=0 threshold=1048576
1 of 4 failed
```

## Cross-build the command

On Linux x86-64, run the following from `examples/healthcheck` with the full
compiler on your PATH. Python 3 runs the build and checks the executable
format and CPU identifier.

```sh
python3 build_targets.py
./build/targets/linux-x86_64/healthcheck --check sample.conf
qemu-aarch64 ./build/targets/linux-arm64/healthcheck --check sample.conf
qemu-riscv64 ./build/targets/linux-riscv64/healthcheck --check sample.conf
```

The seven builds go into separate directories under `build/targets`. The Linux
x86-64 and RISC-V 64 compiler targets are `x86_64` and `riscv64`. The other names
match the target flags. Pass `--luma PATH` to choose a compiler or `--output DIR`
to change the destination. Each successful build replaces its previous
executable after the header check.

| OS | Output directories | How to test the one-shot command |
| --- | --- | --- |
| Linux | `linux-x86_64`, `linux-arm64`, `linux-riscv64` | Linux host or QEMU user mode |
| Windows | `windows-x86_64`, `windows-arm64` | Windows x64 and ARM64 runners |
| macOS | `macos-x86_64`, `macos-arm64` | Apple Silicon runner with Rosetta for x86-64 |

The build script checks headers without executing the programs.
The [ARM64 workflow](../../.github/workflows/arm64.yml) unpacks the
two release archives on separate hosts and runs the one-shot checks.
You can repeat them with `python tests/integration.py --binary PATH`
from this directory. Run
`python3 tests/integration.py --luma /path/to/luma` on a target host to
test one-shot checks in four build modes. The continuous watcher and
HTTP example are tested on Linux. The optional SQLite sampler has its
own Linux x86-64 build.

## Configure checks

Write one check per line in the form `name kind argument path`. Use spaces or
tabs between fields. Blank lines and lines beginning with `#` are ignored.
The path takes the rest of the line, so embedded spaces need no quotes.
Relative paths start in the directory containing the config. See
[sample.conf](sample.conf).

| Kind | Argument | Passes when |
| --- | --- | --- |
| `ready` | Expected token | The trimmed file contents match the token exactly. |
| `heartbeat` | Minimum increase, at least 1 | The second counter value exceeds the first by at least this amount. |
| `min-bytes` | Minimum size | The regular file is at least this many bytes long. |
| `max-bytes` | Maximum size | The regular file is at most this many bytes long. |

Choose a unique name per check. Names and readiness tokens use 1–64 ASCII
letters, digits, hyphens, underscores or dots. Counters and thresholds use
1–19 decimal digits in the range 0 through 9223372036854775807. A missing
file, an invalid counter or a counter reset fails the check. Configs hold
up to 128 checks in 16 KiB. Counter and readiness files hold up to 128 bytes
each. Embedded NUL bytes in these text files are rejected.

## Schedule it

```text
healthcheck [--json] [--check] [--window-ms N] CONFIG
```

All heartbeats share one wait of 1–60000 ms (default 1000). Without
heartbeats the program skips the wait. Pick a window longer than the normal
interval between updates. Have the worker increment a counter when it makes
progress, write the new value to a sibling temporary file, then rename it
over the old file. A static readiness marker can outlive its writer. Pair it
with a heartbeat if the process must also be alive.

In one-shot mode, use `--json` for one JSON object on stdout. Results include the name, kind and
status of every check. Numeric measurements also include `observed` and
`threshold`. The report omits paths and file contents. Exit codes are 0 for
success, 1 for failed checks, and 2 for invalid arguments or configuration.
A configuration error includes a line number, or 0 for file and usage errors.

Run against trusted local paths. A blocked filesystem can exceed the sampling
window, so set a separate timeout in your scheduler. The Windows runtime uses
ANSI paths for some filesystem operations. Use ASCII paths for portability.

## Watch a worker on Linux

Build with the full compiler from Luma 0.10.10 or later. In the demo above,
run the following command in the foreground.

```sh
./build/release/healthcheck --json --watch-ms 5000 --window-ms 1000 \
  --timeout-ms 4000 --stop-file "$demo/stop" "$demo/sample.conf"
```

The first check starts immediately. Each cycle prints a complete JSON report
on one line. Failed probes keep the watcher running. Change the counter
between observations to see the worker recover. Create the stop file to
cancel a pending wait and exit with code 0. Remove it before restarting.

- `--watch-ms` sets the time between starts in milliseconds, from 1 to
  86400000. Checks run sequentially. If a cycle runs long, the watcher skips
  missed starts. It never queues more work.
- `--timeout-ms` sets an optional budget per cycle in the same range. It
  includes config loading and the shared heartbeat window, so when a config
  contains a heartbeat check `--timeout-ms` must be greater than `--window-ms`.
  Late probes get `deadline_exceeded`. On Linux and macOS, `--timeout-ms` uses
  the system calendar clock (`os.nowMs`, because the monotonic `time.nowNs`
  builtin is not yet available on `riscv64`), so a calendar clock adjustment
  can fail or extend one cycle; the heartbeat sampling wait is always capped at
  `--window-ms` even if the clock steps backward before the wait. The stop file
  is checked at most 50 ms apart during
  sleeps. Both limits are cooperative. A blocked filesystem call or a full
  stdout pipe can still stall the process. Use the [systemd user service](#install-as-a-user-service)
  for a separate shutdown deadline.
- Write a new config to a sibling file, validate it with `--check`, then
  rename it over the current one. The watcher checks the file at each start.
  A missing or invalid replacement produces an error line followed by the
  report for the last valid config. An invalid initial config exits with
  code 2. A restart discards the saved copy.

## Serve a health report

On Linux, give the watcher a private directory and start the HTTP reader.
This example uses a single readiness check. Run it from `examples/healthcheck`
after building the watcher. Choose an unused port on the loopback interface.

```sh
demo=$(mktemp -d)
mkdir -m 700 "$demo/reports"
printf 'web ready ready status\n' > "$demo/checks.conf"
printf 'ready\n' > "$demo/status"
luma build --release ../http_epoll/main.lm -o "$demo/health-http"
./build/release/healthcheck --watch-ms 500 --state-dir "$demo/reports" \
  --stop-file "$demo/stop" "$demo/checks.conf" > "$demo/checks.log" &
watcher=$!
"$demo/health-http" 8080 --state-dir "$demo/reports" --max-age-ms 2000 &
listener=$!
sleep 1
curl -i http://127.0.0.1:8080/health
printf 'starting\n' > "$demo/status"
sleep 1
curl -i http://127.0.0.1:8080/health
```

Expect HTTP 200, then HTTP 503. Both responses include the publication time
in Unix milliseconds, the number of checks and the number that failed.
Only the watcher writes the detailed report to stdout. Every local user
who can connect to the port can see the counts.

```json
{"at_ms":1798547776683,"total":1,"failed":1}
```

Give one watcher exclusive use of the directory. Reserve `health.json` and
`.health-*.tmp` for the watcher. Keep config files, inputs and logs elsewhere.
The watcher stages the summary, then renames it over `health.json`. A forced
kill can leave a `.health-*.tmp` staging directory, which can be safely
deleted while no watcher runs. If it cannot publish, it exits with code 1.
Without `--state-dir` it writes only to stdout.

The [HTTP reader](../http_epoll/) checks the file on each request.
Missing or malformed data returns 503 with `{"error":"unavailable"}`.
A timestamp in the future or older than `--max-age-ms` returns 503 with
`{"error":"stale"}`. The default is 15000 ms. Allow time for the watch
interval and the slowest expected sample. A stopped watcher can still
appear healthy until the last successful summary expires.

Try [saving history in SQLite](history/) while the demo runs. To stop the
watcher, see a stale response and close the listener, run

```sh
touch "$demo/stop"
wait "$watcher"
sleep 3
curl -i http://127.0.0.1:8080/health
kill "$listener"
wait "$listener" || true
```

## Install as a user service

These commands use the default systemd user paths. Use paths you control.
The example config expects a file at `~/.config/luma-healthcheck/state/web.status`.

```sh
install -Dm755 build/release/healthcheck "$HOME/.local/bin/healthcheck"
install -Dm644 healthcheck.service "$HOME/.config/systemd/user/healthcheck.service"
mkdir -p "$HOME/.config/luma-healthcheck/state"
printf 'web ready ready state/web.status\n' > "$HOME/.config/luma-healthcheck/checks.conf"
printf 'ready\n' > "$HOME/.config/luma-healthcheck/state/web.status"
systemctl --user daemon-reload
systemctl --user enable --now healthcheck.service
journalctl --user -u healthcheck.service -f
```

Use `systemctl --user stop healthcheck.service` to request shutdown.
The unit creates the stop file and waits up to ten 50 ms intervals. If a
file open or log write is still blocked, systemd then sends SIGTERM. The
unit sets `TimeoutStopSec=5s` as a fallback. A kernel task stuck in
uninterruptible I/O can still take longer to exit. A forced stop can leave
a partial log line. Readers see only summaries published by atomic rename.
The user manager controls when the service runs, so logging out can stop it.

Stage the new executable and config together. Run the new executable with
`--check` against the staged config before stopping the service. Keep a copy
of the previous pair. After replacing both files, restart the watcher and
check for a fresh, healthy report. A valid config can still refer to an
unhealthy service. If the new release fails, stop it, restore both files
and start the previous version. Verify a fresh report again.

The watcher publishes to `%t/luma-healthcheck` under the user runtime directory.
You can add either companion service independently. For the HTTP reader, run

```sh
luma build --release ../http_epoll/main.lm -o build/release/health-http
install -Dm755 build/release/health-http "$HOME/.local/bin/health-http"
install -Dm644 healthcheck-http.service "$HOME/.config/systemd/user/healthcheck-http.service"
systemctl --user daemon-reload
systemctl --user enable --now healthcheck-http.service
curl -i http://127.0.0.1:8080/health
```

For [SQLite history](history/), install the native dependencies first.
The unit keeps up to 10000 samples in the user state directory, normally
`~/.local/state/luma-healthcheck/history.db`.

```sh
(cd history && luma install --locked && luma build --release)
install -Dm755 history/build/release/health-history "$HOME/.local/bin/health-history"
install -Dm644 healthcheck-history.service "$HOME/.config/systemd/user/healthcheck-history.service"
systemctl --user daemon-reload
systemctl --user enable --now healthcheck-history.service
```

Starting either companion starts the watcher. Stopping or restarting
the watcher propagates to the running companions. After a manual stop,
start the desired companions again.

## Exercise a stalled worker

Try this test in [tests/basic.lm](tests/basic.lm). Before running it, predict
the result when the worker is alive but the counter stays at 7.

```ts
@test
function stalledWorker() {
    switch (progress(7, 7)) {
        case ok(delta): {
            assert(delta == 0);
            assert(assess("heartbeat", 1, delta) == "insufficient_progress");
        }
        case err(_): assert(false);
    }
}
```

Run `luma test`. With this test, all four should pass. Change the second
7 to 8 and run the test again. The first assertion now fails because
[progress](src/rules.lm) subtracts the first sample from the second. Change
the expected delta to 1 and the expected status to `"ok"`. The worker now
meets the minimum.

In [checks.lm](src/checks.lm), follow the same value from `counter` to
`measure` and `assess`. A read error takes the `err` branch. A stalled
worker still returns a valid measurement. The watcher keeps only the
validated config bytes in a `StringBuilder` between iterations. The probe
list and the strings used to write each report belong to one cycle.

## Integration tests

From the repository root, run

```sh
python3 examples/healthcheck/tests/integration.py --luma build/luma
timeout 60s python3 examples/healthcheck/tests/watch.py build/luma
timeout 45s python3 examples/healthcheck/tests/endpoint.py build/luma
```

The one-shot tests build all four combinations of debug, release, default and
single-core execution inside a temporary directory. Add
`--target linux-arm64 --runner qemu-aarch64` to exercise the ARM64 build.
The Linux watch test checks reloads, cancellation, deadlines, resident memory and open file counts. It also runs on ARM64 and RISC-V 64 when their QEMU user-mode runners are installed. To check all four RISC-V 64 build modes, use the integration command with `--target riscv64 --runner qemu-riscv64`.

The watch test also runs [service lifecycle tests](tests/service.py).
They block a write to a full log pipe and use a Linux write lease to
stall a file open. The latter test prints a skip on filesystems without
leases. The default test runs the unit's stop command and sends SIGTERM
itself. To test with a real user manager, run the following from the repo
root. This creates disposable user units without installing the example.

```sh
python3 examples/healthcheck/tests/service.py build/luma --systemd
```

The upgrade test stages two executable/config pairs in a temporary
directory. It rejects malformed config, checks a valid but unhealthy
deployment and restores the previous release. The default builds use
debug and release mode. Add `--previous /path/to/older/luma` to test
release builds from two compiler versions.

The endpoint test covers partial requests, a disconnected client, stale
data, a stalled worker and log rotation. The following tests require
[SQLite development files](history/) and Linux x86-64. The first fetches
the locked package. The second uses an isolated 64 KiB tmpfs and requires
unprivileged user and mount namespaces.

```sh
timeout 120s python3 examples/healthcheck/tests/history.py build/luma
(cd examples/healthcheck/history && luma install --locked && luma build --release)
python3 examples/healthcheck/tests/full_disk.py examples/healthcheck/history/build/release/health-history
```

## Run a load test on Linux

The [soak test](tests/soak.py) starts a watcher and an HTTP reader on an
ephemeral loopback port. Try a short run before leaving it running for
24 hours. From the repo root, run

```sh
python3 examples/healthcheck/tests/soak.py build/luma --seconds 10 --restart 5
python3 examples/healthcheck/tests/soak.py build/luma --seconds 86400 > healthcheck.jsonl
python3 examples/healthcheck/tests/soak_report.py healthcheck.jsonl --seconds 86400 > report.md
```

The [reporter](tests/soak_report.py) checks the final record, active
duration, restart sequence and request counts before printing a report.
It shows the median and worst window p99. An exact p99 for the whole run
cannot be reconstructed from per-window percentiles.

Add `--target linux-arm64` to the load command to run both binaries under `qemu-aarch64`.
The default load is ten requests per second with a fresh connection
every ten requests. Both services restart hourly. Each one-minute record
includes throughput, the 99th percentile of request latency (including
connection setup), and resident memory and file descriptor counts at the
start and end of the window. Under QEMU the process counts include the
emulator. The driver retains only one window of samples. A bad response,
stale report or unexpected exit fails the run. Look for `"complete": true`
in the final record before reporting a complete run. The 24 hours exclude
restart time.
