# Luma CLI Reference (`docs/ai/parts/cli.md`)

## Direct Script Mode (Python/Node style)
```bash
luma <file.lm>                       # Compile in memory and run immediately
luma <file.lm> --single-core         # Run with single-core mode forced
luma <file.lm> --no-overflow-checks  # Opt out of integer overflow traps (wrapping arithmetic)
```

## Project Mode (Cargo style)
```bash
luma new <name>                      # Create default app project
luma new <name> --template mbr       # Create 512-byte MBR project
luma new <name> --template kernel    # Create freestanding OS/kernel project
luma new <name> --template uefi      # Create UEFI project
luma new <name> --template lib       # Create library / FFI project
luma new <name> --template embedded  # Create ARM Cortex-M / RP2040 UF2 project
luma build [--release] [--no-overflow-checks] [--lib] [--target T] [--obj|-c] [--single-core] [-lLIB] [-LDIR] [--link FILE] [-o OUT] [FILE]
luma run   [--release] [--no-overflow-checks] [--single-core] [FILE]
luma check [FILE]                    # Type & memory-safety check only
luma test  [--single-core] [FILE]    # Discover & run @test / test_* functions in isolated processes
luma fmt   [--check | --stdout | --stdin] [FILE...]  # Pure-ASM comment-preserving formatter
```

## Info
```bash
luma --version | -V                  # luma 0.8.0 (hash date): version, commit, build date
luma -vV | luma version -v           # adds full commit hash, edition, host and CPU count
luma version                         # luma version 0.8.0 (hash date) linux/x86_64
luma help [COMMAND]                  # short help, or help for one command (same as COMMAND --help)
```

`luma` with no arguments prints the help to stderr and exits with code 2.

- All 6 templates (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`) build today (`embedded` produces a RP2040 `.uf2` firmware image).
- Targets: `x86_64`, `linux-arm64`, `linux-arm32` (`arm32`/`armv7`), `linux-x86` (`x86`/`i386`), `riscv64`, `riscv32`, `arm-cortex-m` (`pico`), `macos-arm64`, `macos-x86_64`, `windows-x86_64`, `windows-x86` (`win32`), `windows-arm64`, `windows-arm32` (`windows-armnt`), `obj`, `linux-kernel`, `uefi`, `uefi-arm64`, `mbr`.
- `make dist-compilers` cross-compiles `compiler_selfhost/` into 12 standalone zero-dependency native compiler binaries in `build/dist/` (Linux x86_64/ARM64/ARM32/x86/RISC-V 64/32, macOS ARM64/x86_64, Windows x64/x86/ARM64/ARM32).
- `--lib` emits a native shared library (`.so`, default `libluma.so`) exporting `export "C"` symbols callable from C, Python (`ctypes`), or Rust.
- `--release` keeps every overflow, bounds and division check but makes smaller binaries: runtime errors name the function (`in function 'f' (defined at file.lm:3)`) instead of the exact `file:line:col`.
- `--no-overflow-checks` explicitly opts out of integer overflow traps (arithmetic wraps on overflow). Array/`Vec` bounds checks, division-by-zero checks and shift-range checks stay ON.
- `luma.toml` keys read by the compiler: `target`, `luma_version`, and `[dependencies.native]` (`libs = [...]`, `paths = [...]`, auto-linked during `luma build` and `luma run`).

## Host differences

The full Windows x64 compiler reads Unicode command lines and converts UTF-8 paths when opening imports and writing executables. Generated Windows programs still use ANSI APIs for some filesystem operations. The full macOS compiler runs as x86_64 and needs Rosetta on Apple Silicon. The self-hosted bootstrap binaries accept `--release`, `--single-core` and `--no-overflow-checks` for compatibility and ignore them. Use the full compiler to measure optimizer behavior.
