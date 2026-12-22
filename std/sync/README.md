# `std/sync` — Default Multi-Core Concurrency Layer

Luma enables multi-core compilation and target execution by default.
On multi-core OS/SMP targets, `std/sync` provides lock-free atomics, thread spawning via raw OS syscalls (e.g., Linux `clone` + `futex`), and safe message channels.

Opt out cleanly anytime with `@single_core` in source or `--single-core` on the CLI — `std/sync` is omitted completely on single-core MCUs, MBR boot sectors, and freestanding early-boot code.
