# Luma CLI Reference (`docs/ai/parts/cli.md`)

## Direct Script Mode (Python/Node style)
```bash
luma <file.lm>                       # Compile in memory and run immediately
luma <file.lm> --single-core         # Run with single-core mode forced
```

## Project Mode (Cargo style)
```bash
luma new <name>                      # Create default app project
luma new <name> --template mbr       # Create 512-byte MBR project
luma new <name> --template kernel    # Create freestanding OS/kernel project
luma new <name> --template uefi      # Create UEFI project
luma new <name> --template lib       # Create library / FFI project
luma new <name> --template embedded  # Create Pi Pico / ESP32 template
luma build [--release] [--target T] [--single-core] [-o OUT] [FILE]
luma run   [--release] [--single-core] [FILE]
luma check [FILE]                    # Type & memory-safety check only
```

## Info
```bash
luma --version | -V                  # luma 0.2.1 (195ec7c 2026-12-23): version, commit, build date
luma -vV | luma version -v           # adds full commit hash, edition, host and CPU count
luma version                         # luma version 0.2.1 (195ec7c 2026-12-23) linux/x86_64
luma help [COMMAND]                  # short help, or help for one command (same as COMMAND --help)
```

`luma` with no arguments prints the help to stderr and exits with code 2.

- Only the `app`, `lib` and `mbr` templates build today. `kernel`, `uefi` and `embedded` create files but `luma build` reports `E0501`.
- `--release` keeps every overflow, bounds and division check but makes smaller binaries: runtime errors name the function (`in function 'f' (defined at file.lm:3)`) instead of the exact `file:line:col`.
- `luma.toml` keys read by the compiler: `target` and `luma_version`. `multicore` is written by `luma new` but ignored; use `@singleCore` or `--single-core`.
