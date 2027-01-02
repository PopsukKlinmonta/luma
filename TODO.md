# Luma development checklist

Start with [seven tested lessons](docs/human/learn/) or try the [local health endpoint](examples/healthcheck/README.md#serve-a-health-report). Follow the [service load test](examples/healthcheck/tests/soak.py) and the [matched performance comparisons](bench/compare/) to see what still needs measurement.

See the [Luma 0.13.0 release notes](docs/releases/v0.13.0.md) for the changes in this tree. Open boxes include partial work. The milestones suggest an order for the remaining changes.

| Proposed milestone | What a programmer should be able to do |
| --- | --- |
| 0.10.10 (done) | Run the same workload in flat and nested loops without retaining temporary strings. |
| 0.10.11 (done) | Link a package that defines `close` without overriding the system function. |
| 0.10.12 (done) | Recover from errors in loops and return borrowed containers by value on x86-64 and ARM64. |
| 0.11.0 (done) | Build and test Healthcheck with bounded memory in Linux watch mode. |
| 0.12.0 (done) | Use literal defaults, fixed-array returns and deferred cleanup in the full compiler. Build ESP32-S3 components. |
| 0.13.0 | Borrow slices of vectors, grow vectors in bulk and check collection moves. |
| Follow-up | Choose native libraries per target in one project and extend self-hosted compiler coverage. |
| Follow-up | Use packaged HTTP, TLS, WebSocket, JSON and database libraries together. |
| 0.14.0 | Install a desktop chat client and recover a session after losing connectivity. |
| Kernel work in parallel | Boot Linux with a tested Luma component and boot a separate Luma kernel in QEMU. |

## Start coding today

From a Linux checkout with the [build tools](docs/human/guide/getting-started.md) installed, try the existing Healthcheck project.

```sh
make
export PATH="$PWD/build:$PATH"
cd examples/healthcheck
luma test
luma run -- --check sample.conf
```

The three tests should pass and the last command should print `valid config, 4 checks`. For a first change, add a test for a heartbeat counter that stays at 7. Check that [progress](examples/healthcheck/src/rules.lm) returns a delta of zero and that a minimum of one reports `insufficient_progress`. Follow the [worked exercise](examples/healthcheck/README.md#exercise-a-stalled-worker), then try the [stalled worker demo](examples/healthcheck/README.md).

## Core language development in 0.12.0 and beyond

- [x] Accept [binary and octal literals](tests/run/integer_bases.lm) in both compilers and check separators, ranges and invalid digits.
- [x] Type-check [trailing literal defaults](tests/cli/default_arguments.py) at declaration time and expand omitted arguments in direct Luma calls.
- [x] Return [fixed arrays by value](tests/cli/array_returns.py) and run [deferred cleanup](tests/cli/defer.py) on hosted x86-64 and ARM64. Check early exits, error propagation and returned values.
- [x] Reject an explicit empty return from a function with a declared result in the full compiler.
- [x] Pass [RISC-V 64 arguments](tests/cli/riscv_args.py) in registers and on the stack, including a slice split between them.
- [x] Use Linux [socket helpers with native libraries](tests/net/native_link.py) in hosted x86-64 object builds.
- [x] Resolve editor references by declaration in the current file and its imports.
- [ ] Extend self-hosted and cross-target coverage for defaults, cleanup and aggregate returns. Compare diagnostics with the full compiler.
- [ ] Specify borrowed slice lifetimes before permitting slice returns. Test nested arrays, nested owned vectors, tuple destructuring and recursive types.
- [ ] Check trait implementations and generic bounds against method signatures, including mismatched return types and missing methods.
- [ ] Define Unicode scalar literals and escapes, UTF-8 iteration and the distinction between byte and character indexing.
- [ ] Add workspace references, rename with collision checks, debugger source locations and stepping tests.

## Embedded development

- [x] Generate an ESP-IDF component with `--target esp32s3-c`. Use signed saturating instructions for 8-bit and 16-bit arithmetic and keep the portable fallback testable on a host.
- [x] Run the [ESP32-S3 benchmark](bench/esp32s3/#results-on-the-esp32-s3) in RAM. With verified outputs, saturated audio processing matched hand-tuned C at 26.001 cycles per sample and used 18.75% fewer cycles than C with explicit limits.
- [ ] Expand the S3 benchmark to include contiguous buffers, filtering and integer reductions. Report cycles, code size and peak stack use alongside the fastest correct baseline.
- [ ] Add ESP-IDF bindings for timers, GPIO and serial I/O. Track standalone Xtensa code generation separately from the component target.
- [ ] Identify the Pico model before testing real hardware. Implement board-specific startup, memory layout and peripherals. Keep the Cortex-M3 QEMU demo separate.

## Memory and ownership

- [x] [Compare flat and batched loops in CI](tests/fs/string_arena.py). One million request IDs sum to 13,888,890 bytes. The longer run checks 100 batches, allocation positions and resident memory separately.
- [x] Reclaim temporary strings in eligible nested loops and helper calls. [Lifetime tests](tests/run/str_reclaim.lm) cover strings returned to the caller, captured by closures or stored in structs and collections. Linux runs the tests on x86-64 and on ARM64 under QEMU.
- [x] Diagnose reuse of a freed [sync handle](docs/ai/parts/safety.md#sync-handles) through an immutable alias, including after a nested block or an `if` chain whose branches all free the handle.
- [ ] Define ownership transfer, borrowing and cleanup on error paths. Reject dangling slices, double frees and invalid cross-thread references. Follow the [C and Rust buffer ownership guide](docs/ai/parts/ffi.md#who-releases-a-native-buffer) for native calls.
- [ ] Test per-thread arenas. [Request lifetime tests](tests/sync/request_lifetime.py) already cover retained responses, concurrent clients, cancellation, worker shutdown, allocation failure and process memory limits. The string arena is still shared.
- [ ] Expose allocation counts, live bytes, cached bytes and high-water marks. Try `luma run --memory-stats` and `luma test --check-leaks` as opt-in interfaces. Include OS handles in leak checks. [Sample running Linux processes](tools/memory/) for RSS, peak RSS, file descriptors and threads.

## A Linux service

Build on [Healthcheck](examples/healthcheck/) and [Logwatch](examples/logwatch/). Keep their one-shot commands usable from scripts. Start on Linux x86-64 and run the same service tests on ARM64.

- [x] Add [watch mode](examples/healthcheck/README.md#watch-a-worker-on-linux) with sequential scheduling, cooperative deadlines, stop-file cancellation and config reload. [Test](examples/healthcheck/tests/watch.py) that a malformed replacement leaves the previous config active.
- [x] Bound shutdown for the Healthcheck systemd user service. [Exercise a blocked file open and a stalled log consumer](examples/healthcheck/tests/service.py) on Linux x86-64 and emulated ARM64. The service manager enforces the deadline.
- [x] Add a [local health endpoint and structured reports](examples/healthcheck/tests/endpoint.py). Test slow clients, partial reads, disconnections, log rotation and a worker that stops making progress.
- [x] Sample [history in SQLite](examples/healthcheck/history/). Test [schema initialization, rollback, retention limits and database locks](examples/healthcheck/tests/history.py) and [full disks](examples/healthcheck/tests/full_disk.py). Keep a file-only configuration.
- [x] Ship a [systemd user service](examples/healthcheck/healthcheck.service), unprivileged installation instructions and a sample configuration.
- [ ] Finish a [24-hour load test](examples/healthcheck/tests/soak.py) and publish throughput, p99 latency, memory and open file counts before and after restarts and reconnects. [Upgrade and rollback tests](examples/healthcheck/tests/service.py) are automated.

## A Discord client in Luma

Use a desktop chat client to find the gaps in Luma's GUI, networking and storage support. Develop the interface against synthetic messages and a local server so contributors can run it without a Discord account.

- [x] Build a [Linux desktop window](examples/chat/README.md) with workspace and channel navigation, local history, a composer and keyboard shortcuts. Exercise Thai, Japanese and emoji in the GTK self-test.
- [ ] Test input methods, scaling, keyboard-only operation and screen-reader navigation on a real desktop.
- [x] Connect [two GTK clients](examples/chat/live/) to a local WebSocket server. Test offline startup, sending, reconnects, draft preservation and bounded replay.
- [x] [Save chat messages in SQLite](examples/chat/live/#save-messages-across-restarts) and retry unconfirmed sends by ID. [Tests](examples/chat/live/tests/peers.py) cover a lost receipt, a locked database and replay after restart.
- [x] [Edit and delete messages in a saved room](examples/chat/live/), page through history and count unread messages. Cap history and queues for slow clients. Run writes on a [worker](examples/chat/live/src/writer.lm). The server restores its cache before listening.
- [x] [Map Discord features to API permissions and account types](examples/chat/discord.md). The local room has its own protocol. It never signs in to Discord.
- [ ] Implement supported Discord flows with revocable authorization, OS credential storage, rate-limit handling, heartbeat and session resume. Test revoked access and keep secrets out of logs. Keep bot credentials on a service controlled by the operator.
- [ ] Test the [Linux launchers](examples/chat/desktop/) on a real desktop and package for Windows and macOS. Add notifications, attachments and full-history search. Search currently covers the displayed page or channel. Evaluate audio, video and screen sharing separately with permission and device-loss tests. Keep the [feature matrix](examples/chat/discord.md) current.

## Linux kernel and standalone OS

The native `linux-kernel` target emits an x86-64 ELF object. The portable `linux-kernel-c` target emits freestanding GNU C so Kbuild can select the architecture and ABI.

- [x] [Cross-compile the accounting component](tools/kernel/) for all 21 architecture directories in Linux 6.12.80. Verify the object and C callback on 32-bit and 64-bit systems in both byte orders.
- [x] Check [local arrays and internal slice parameters](tools/kernel/arrays.lm) on the portable target. Test reads, writes and bounds traps in [debug and release](tests/cli/kernel_arrays.py). Build the array component with 25 Linux configurations across all 21 architecture directories.
- [x] Boot [12 portable guest configurations](examples/linux_component/) in QEMU. Verify checked array accesses and C callbacks at boot and during three module load and unload cycles.
- [ ] Extend the portable target to structs. Test layout and alignment on each ABI. Add guest tests for architectures that currently have only build or user-mode checks.

- [ ] Extend the [accounting object audit](examples/linux_component/check_object.py) to unwinding, absolute stack alignment and call chains. It checks stack paths, red-zone use, saved registers, relocations and callback alignment for this example. Diagnose unsupported operations at compile time. Test explicit allocator, logging and panic hooks.
- [x] [Build an external module with Kbuild](examples/linux_component/Kbuild). Check layouts and a callback through a thin C adapter, then load, exercise and unload the module three times in a disposable QEMU guest.
- [x] [Boot Linux 6.12.80 with a built-in Luma component](examples/linux_component/) and run its checks through userspace under QEMU. The example records the source hash, configuration, compiler flags and C glue.
- [x] [Boot a standalone Luma kernel](examples/mini_os/README.md) from a BIOS image. Test serial output, VGA text cells and rendered pixels in QEMU. Document the boot stub, linker script and a first exercise.
- [x] Handle timer interrupts in Luma and [test a fixed page pool](examples/mini_os/src/pages.lm). Check the ticking clock and VGA spinner in QEMU.
- [ ] Save full task contexts and test scheduling, userspace, files and a shell in stages. The [standalone kernel](examples/mini_os/) now checks its page pool against the BIOS memory map and reports invalid instructions, protection faults and page faults.

## Compiler and platform support

The [CLI reference](docs/ai/parts/cli.md) lists available commands. Some proposed workflows below still need implementation.

- [x] Test [fresh Debian and Alpine images](tests/cli/libc-images/) and diagnose incompatible native dependencies. The [Linux linker tests](tests/cli/libc.py) cover standalone builds, dynamic and static linking with each libc and an explicit sysroot. [CLI tests](tests/cli/targets.py) check missing tools.
- [x] Make the same Linux ARM64 executable run on kernels with 4, 16 and 64 KiB pages. Keep code and writable data on separate pages in both the [assembly compiler](compiler/backend/formats/elf64.s) and the [self-hosted compiler](compiler_selfhost/src/backend/formats/emitters.lm). Match each compiler's generated data addresses to its ELF layout.
- [x] [Boot Linux ARM64 under QEMU](tests/cli/arm64_pages.py) with each page size and verify the running kernel's page size. Run the same debug and release binaries on all three kernels and check output and exit status. Cover [hello](examples/scripts/hello.lm) from both compilers and the [collections](examples/scripts/collections_and_strings.lm) and [filesystem](examples/scripts/fs_os_demo.lm) examples from the assembly compiler. All eight binaries passed on each kernel.
- [x] [Cross-build Healthcheck](examples/healthcheck/README.md#cross-build-the-command) for seven 64-bit Linux, Windows and macOS targets. Check executable headers separately from runtime tests.
- [x] Run the [Healthcheck CLI](examples/healthcheck/tests/integration.py) in four build modes on emulated Linux RISC-V 64. Check [watcher memory, reloads](examples/healthcheck/tests/watch.py), [blocked I/O and rollback](examples/healthcheck/tests/service.py).
- [x] Compare the first error code, message and source location in `check` and `build --release` on all 19 [diagnostic and safety fixtures](tests/cli/selfhost_diagnostics.py). Reject script imports, unguarded optional strings, ordered string comparisons and unsupported versions.
- [x] Compare checked arithmetic, shifts, division and indexing in [debug and release](tests/cli/selfhost_runtime.py) on Linux x86-64 and emulated ARM64. Check all 17 [native examples](tests/cli/selfhost_libraries.py) on Linux x86-64.
- [x] Match all 101 [Linux ARM64 output fixtures](tests/cli/selfhost_arm64_pairs.py) in debug and release. Test both the Linux x86-64 cross-compiler and the ARM64 compiler itself.
- [x] Build all 12 host images with a Luma-built seed. [Exercise compact Linux compilers](tests/cli/selfhost_hosts.py) on x86, ARM32 and both RISC-V targets with QEMU.
- [x] Check the index and length for Linux x86-64 [bounds failures](tests/cli/selfhost_runtime.py), including negative indices and invalid destinations with an observable right-hand side.
- [x] Compare 235 [runtime diagnostics](tests/cli/selfhost_runtime.py) on Linux x86-64 and ARM64. Check debug source locations, release function names and index details on grouped operations.
- [x] Exercise [single-precision arithmetic and storage](tests/run/float_struct.lm) and [long-running workers](tests/sync/request_lifetime.py) on both Linux backends. Check cancellation, buffered input, socket cleanup and allocation failures.
- [x] Rebuild both macOS compiler images from a Luma seed on Apple Silicon, using Rosetta for the Intel image. Check the resulting binaries byte for byte.
- [x] Support [formatting on Linux x86-64](tests/cli/selfhost_editor.py) in Luma and launch the sibling full compiler for the language server.
- [ ] Match follow-up diagnostics and suggestions on invalid programs. Extend source metadata to compact compiler hosts and other targets. Test the language server independently of the full compiler and port the editor commands to other hosts.
- [ ] Run the [Windows ARM32 compiler and its output](tests/cli/selfhost_hosts.py) on a compatible host. Keep the assembly compiler as the release default while command coverage, diagnostics and language support differ.
- [ ] Bring Healthcheck to Linux and Windows x86 and ARM32 and Linux RISC-V 32. Full 64-bit `i64`/`u64`, `os.nowMs()`, `os.sleepMs()`, [file operations, error propagation](tests/cli/file_results.py) and [text processing](tests/cli/portable_text.lm) work on these targets. Remaining work is verifying parsing, collections and watcher execution on all five targets. [Multi-target builds](docs/ai/parts/cli.md) can now select all 12 platforms. The default set stays at six.
- [x] Test [C and Rust callbacks and borrowed buffers](tools/bindings/#portable-components) with portable Linux x86-64, ARM64 and RISC-V 64 components. Check field offsets and link desktop targets.
- [ ] Run Windows DLL and macOS dynamic library tests on native hosts. Extend calling convention and ownership tests beyond borrowed buffers.
- [ ] Test [threads and synchronization](std/sync/README.md) on x86-64 and ARM64 Windows and macOS hosts. Extend support to 32-bit targets. Add portable network polling and test cancellation, bounded queues and backpressure with epoll, kqueue and IOCP. Track the self-hosted compiler separately.
- [ ] Add debug symbols, source-level stepping, stack traces, package-aware diagnostics and reliable rename and navigation in the language server. Test across files, Unicode text and multiple open editor buffers. [VS Code 0.8.1](https://github.com/luma-lang/luma-vscode/pull/1) adds starter templates, file icons and completions for namespace aliases.
- [ ] Prioritize language features demonstrated by real programs. Track deferred cleanup, trait bounds, fixed-array returns, nested arrays and character handling in the [language roadmap](docs/architecture/roadmap.md). Evaluate Android, iOS and WebAssembly after measuring current platform coverage.
- [x] [Download a verified compiler](tools/toolchain/) on request. The [fresh image tests](tests/cli/libc-images/) run the Linux x86-64 release before and after installing a C toolchain. [`luma package`](docs/ai/parts/cli.md#package-a-desktop-executable) can archive Healthcheck and the Linux chat executable. The full Linux compiler has `luma targets list`, `luma build --all-targets` with [project lists](docs/ai/parts/cli.md) and independent `--libc` and `--static` options.

## Packages and tools

Keep language semantics, low-level platform primitives and the build tools in this repository. Put reusable integrations in [luma-lang/library](https://github.com/luma-lang/library). Keep application-specific behavior in the applications.

- [x] Publish [WebSocket 0.1.0](https://github.com/luma-lang/library/tree/e142f500edae9f49f1f0f0dae68c16903830435d/network/websocket) with a loopback listener and a TLS client. Test certificate trust, fragmented messages, malformed input and text limits.
- [x] Publish [WebSocket 0.2.0](https://github.com/luma-lang/library/tree/843bfd709baf43c5d38115bc789ce0d6ad8ff8aa/network/websocket) and verify binary messages, subprotocols, limits and close details in a loopback relay with a TLS upstream.
- [x] Publish [HTTP 0.2.0](https://github.com/luma-lang/library/tree/cff73056cc31e60ccb99e900d81484305c3407d6/network/http) with request and response headers and OPTIONS support. Test browser preflight requests.
- [x] Add request headers to [HTTP client 0.3.0](https://github.com/luma-lang/library/tree/92c3a98b0069925cc9988deb6a8e36f376a57ce0/network/httpclient). Check case-insensitive replacement and the 16 KiB limit.
- [x] Publish [JSON 0.2.0](https://github.com/luma-lang/library/tree/e4ade825583187cc38477a3aa58921419c2c8893/data/json) with typed lookups, Unicode strings and caller-owned byte buffers.
- [x] Add Linux x86_64 [persistent file streams and buffered byte I/O](std/io/README.md). Verify binary data, bounded-memory copying, short reads, partial writes and flush retries in debug and release builds.
- [ ] Extend the [local HTTP server](std/http/README.md#local-handlers), port streaming I/O to other desktop targets and publish streaming I/O and TLS packages. Test total deadlines and slow receivers. The [HTTP client](https://github.com/luma-lang/library/tree/92c3a98b0069925cc9988deb6a8e36f376a57ce0/network/httpclient) supports bounded GET requests, total deadlines, socket timeouts, cancellation, typed errors and certificate trust.
- [x] Extend [SQLite 0.2.0](https://github.com/luma-lang/library/tree/0d2638d980882664dd64733ca8ceaef738aecb2c/database/sqlite) with bound parameters, writes and transactions.
- [x] Read bounded [SQLite 0.3.0](https://github.com/luma-lang/library/tree/1b74b58c9c5bbb6df5ba9a41d64af38fa2ff0e65/database/sqlite) results with integer, text and NULL checks.
- [x] Install [orm 0.1.0](https://github.com/luma-lang/library/tree/52e79ec284ebd7d4d027c00fc1c7e586a06c5601/database/orm) for typed PostgreSQL models. The integration tests create, read, update and delete tasks. [PostgreSQL](https://github.com/luma-lang/library/tree/20b55d41ecf92d57ef26ba5214c722487b773cfd/database/postgresql) includes bound parameters, transactions and a repeatable migration.
- [ ] Package GUI and accessibility bindings, a Discord API adapter and test helpers. Include a minimal working consumer, native requirements, tested platforms and a versioned release for each package.
- [ ] Extend the existing [catalog and lockfile workflow](docs/ai/parts/modules.md#git-dependencies) with native dependencies by target, integrity checks, explicit updates, registry publishing and script dependencies. Test fresh, locked and offline builds. Keep builds and editor requests free of implicit downloads.

## Performance and binary size

**Keep optimizing Luma until it beats the fastest verified C and Rust implementations on every benchmark and real application we test, with safety checks enabled.** Track each workload, platform and core count separately. Keep losses, ties and missing comparisons open. Follow the [rules for fair comparisons](bench/compare/README.md#rules-for-fair-comparisons) before claiming a win.

When a source change speeds up a Luma program, apply the same technique to C and Rust and tune each implementation. Retain faster alternatives in every language. For compiler changes, measure the same Luma source before and after the change.

- [x] Fix the x86-64 ChaCha20-Poly1305 crash, accelerate CRC32 and same-size file writes, and reclaim temporary strings in eligible loops. See the [January Linux measurements](bench/compare/linux-2027-01-01/verified/).
- [x] Match the assembly compiler on [mixed operators](tests/run/operator_precedence.lm). Check both compilers against independently calculated results for 132 expressions in debug and release.
- [ ] Close the remaining gap between the two compilers’ generated programs. Profile nested loops, prime testing and radix sort on x86-64, then test the same inputs on ARM64. Keep the full output and safety checks in both modes. Repeat the 1,000-write batch on a quiet ext4 filesystem to check whether the self-hosted median stays below 4.50 ms.
- [ ] Compare checked Luma against GCC and Clang at `-O3` and Rust at `-C opt-level=3`. Also test native CPU tuning, link-time optimization and profile-guided optimization where supported. The [loop](bench/compare/loops/) and [warm file I/O](bench/compare/files/#matched-c-and-rust-builds) studies each cover two seeds and 13 builds. Extend tuned builds and fresh-input repeats to each remaining workload.
- [x] Port the [adaptive radix sort](bench/compare/sort/) to C and Rust with the same sampling, combined histograms and fallback. Exercise outliers and different sizes alongside the 8-bit and 11-bit variants. The tuned comparisons still show a Luma deficit.
- [ ] Track end-to-end performance alongside microbenchmarks. Extend the [log processor](bench/compare/logs/), [file I/O](bench/compare/files/) and [dynamic HTTP](bench/compare/service/) comparisons. Publish all results and a reproducible case for each gap. Profile the bottleneck, improve Luma and rerun all three languages.
- [x] [Compare static GETs with Elysia on Bun](bench/compare/http/elysia/). Test eight clients without pipelining, change the Host header, alternate routes and vary field lengths. Record single-worker and multiworker results separately.
- [x] [Reduce repeated header scans](https://github.com/luma-lang/luma/pull/20) in the epoll example. The `fields` workload varies header lengths on each request. [Tests](tests/net/epoll_http.py) cover malformed and fragmented requests on Linux x86-64 and ARM64.
- [x] Run [the matched suite](bench/compare/README.md#run-the-matched-suite) with one command. Verify nested loops, integer math, both ASCII orders, fixed and adaptive radix sorts and HTTP with one and eight clients. Keep single-worker and multiworker measurements separate.
- [ ] Measure TCP write coalescing, keep-alive, request parsing and TLS separately. Track throughput, CPU, p50 and p99 latency, peak and steady-state memory, startup, compile time and stripped binary size. Include hardware, tools, flags and run counts.
- [ ] Evaluate inlining, SIMD, loop optimization, fewer system calls and profile-guided optimization against checked baselines. Measure dead-code elimination, shared constants and separate debug information before adding speed and size profiles. Keep safety checks and test observable behavior in every mode.

### Single-core compiler work

Keep safety checks enabled. Build the same source with the old and new compilers, then compare generated instructions, median runtime and executable size.

- [x] [Compare per-pixel and scanline renderers](bench/compare/render/) in CI. Verify every framebuffer byte, the final generator value and the prime count. Save timings, flags, versions and overflow settings as CI artifacts.
- [ ] Track integer ranges through branches and loops. Remove an overflow check only when every possible input is safe. Test values at both limits and paths where only an intermediate result overflows.
- [x] Combine [linear congruential generator](bench/compare/render/) steps when only the final state escapes. Keep the first checked operation and test runtime counts, including zero and partial groups.
- [x] Reuse integer division for adjacent quotient and remainder operations and improve trial division. [Exercise signed and unsigned values](tests/run/signed_division.lm), zero divisors and the minimum signed value divided by `-1` on x86-64 and ARM64.
- [x] Load scalar arguments directly and reuse registers for locals after the final call in a loop. Inspect the scanline and per-pixel renderers and [check live values across calls](tests/ffi/pressure.c). The per-pixel renderer still trails C and Rust.

## Learning Luma

- [x] Follow [tested lessons](docs/human/learn/) from a script through modules, tests, error handling, collections, memory lifetimes and an installed package. Each lesson includes an exercise and solution.
- [x] [Debug a service, GTK client and standalone kernel](docs/human/learn/projects.md). Reproduce each failure and run the working checkpoint. Compare language choices with C, Rust, Python and C#.
- [ ] Ask a new contributor to build a project, fix a bug and submit a tested change using only the guide. The [searchable reference](docs/human/learn/reference.md) covers local API lookup, packages, platform requirements and troubleshooting. [CI runs the examples](examples/learn/check.py).
