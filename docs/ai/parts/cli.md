# Luma CLI Reference (`docs/ai/parts/cli.md`)

## Run a script
```bash
luma <file.lm> [args...]             # Compile and run the file
luma <file.lm> --single-core         # Run with single-core mode forced
luma <file.lm> --no-overflow-checks  # Opt out of integer overflow traps (wrapping arithmetic)
```

The full compiler passes the source path as `os.argStr(0)`. The first
program argument is `os.argStr(1)`. Use `os.argc()` to count both the
source path and the arguments, or `os.arg(i)` to distinguish an empty
argument from a missing one.

After the filename, the first positional argument or unrecognized option
starts the program arguments. A recognized compiler flag like `--release`
still applies to the compiler until then. Put `--` before a flag you want
to pass through. For a project without a filename, use `luma run -- ARGS`.

```sh
luma hello.lm "two words" ""
luma run --release hello.lm -- --help
luma run -- 8080
```

## Local packages

The full compiler can add an editable path dependency to an existing project.

```bash
luma new geometry --template lib
luma new viewer
cd viewer
luma install --path ../geometry
```

The installer checks the manifest and entry file, then adds a local path under `[dependencies]` using the library’s package name. The same name and path are a no-op. A conflicting name is an error. Use `luma check` after adding an import to type-check it. Paths stay editable. Local installation never downloads packages or runs library code.

## Git packages

```sh
luma install NAME[@X.Y.Z]
luma install --git URL --tag TAG [--subdir DIR]
luma install --git URL --branch BRANCH [--subdir DIR]
luma install --git URL --rev FULL_COMMIT [--subdir DIR] [--offline]
luma install [--locked] [--offline]
```

Only the full compiler supports these commands. Use Git on PATH. For example, `luma install sqlite` selects the catalog default and `luma install sqlite@0.1.0` selects an exact version. Every Git source is pinned to a commit. Commit `luma.toml` and `luma.lock`, then restore with `luma install --locked`. Add `--offline` to require cached sources. See [Git dependencies](modules.md#git-dependencies) for source restrictions and updates.

## Project Mode (Cargo style)
```bash
luma new <name>                      # Create default app project
luma new <name> --template http      # Local HTTP server (full compiler on main)
luma new <name> --template mbr       # Create 512-byte MBR project
luma new <name> --template kernel    # Create freestanding OS/kernel project
luma new <name> --template uefi      # Create UEFI project
luma new <name> --template lib       # Create library / FFI project
luma new <name> --template embedded  # Create Cortex-M3 UART project for QEMU
luma targets list                    # List full compiler targets and file formats
luma package [--all-targets]         # archive one release executable per target
luma build --all-targets [--release] # Linux host, standalone desktop project
luma build [--release] [--libc glibc|musl] [--static] [--sysroot=DIR] [--no-overflow-checks] [--no-bounds-checks] [--fast] [--target T] [--lib | --obj | -c] [--single-core] [--tcp-spin N|auto] [-lLIB] [-LDIR] [--link FILE] [-o OUT] [FILE]
luma run   [--release] [--no-overflow-checks] [--no-bounds-checks] [--fast] [--single-core] [--tcp-spin N|auto] [FILE] [-- ARGS...]
luma check [FILE]                    # Type & memory-safety check only
luma test  [--single-core] [FILE]    # Discover & run @test / test_* functions in isolated processes
luma fmt   [--check | --stdout] [FILE...]  # Format files or the project's src/main.lm
luma fmt   --stdin                        # Read stdin and print formatted source
luma lsp                                  # Start built-in LSP 3.17 language server over JSON-RPC stdio
```

For Linux x86-64 native linking, `luma build --libc glibc` invokes
`cc` and requires a GNU linker supporting `--require-defined` and the
glibc version symbol. `--libc musl` invokes `musl-gcc` from PATH without
falling back to `cc`. Add `--static` to request static native archives.
`--sysroot=DIR` passes a library root to the native driver. Without
native inputs, the default build and `--static` use the standalone
backend. The options are for `build` only.

On x86-64 Alpine, `gcc -dumpmachine` should show a target ending in
`-linux-musl`. If `musl-gcc` is missing, use the native driver under
that name for one build. Run this from your project directory.

```sh
(
  set -eu
  gcc -dumpmachine | grep -q -- '-linux-musl$'
  tools=$(mktemp -d)
  trap 'rm -rf -- "$tools"' EXIT
  ln -s "$(command -v gcc)" "$tools/musl-gcc"
  PATH="$tools:$PATH" luma build --release --libc musl
)
```

If the linker reports an undefined `gnu_get_libc_version` on musl, check
whether the native dependencies require glibc. Rebuild those dependencies
for musl or target glibc. The [image tests](../../../tests/cli/libc-images/)
demonstrate both outcomes.

On the full Linux x86-64 compiler, `luma build --all-targets` builds the
current standalone project for Linux, macOS and Windows, each on x86-64
and ARM64. The compiler writes `build/debug/NAME-TARGET` or
`build/release/NAME-TARGET`, with `.exe` for Windows. Each build runs
in a separate process. An error stops the sequence and leaves earlier
outputs in place. Omit the source filename, native dependencies, `-o`,
`--lib`, `--obj` and `--target`. Cross-building does not run the program.

To choose the targets, add a single-line array to the existing `[build]`
section in `luma.toml`. Leave it out to build the six defaults.

```toml
[build]
target = "x86_64"
targets = ["linux-arm64", "riscv64", "windows-x86_64"]
```

Here, `luma build` uses the Linux x86-64 default. With `--all-targets`
it builds only for Linux ARM64, Linux RISC-V 64 and Windows x86-64
as selected in the list.

| System | Included by default | Available by request |
| --- | --- | --- |
| Linux | `x86_64`, `linux-arm64` | `linux-x86`, `linux-arm32`, `riscv32`, `riscv64` |
| Windows | `windows-x86_64`, `windows-arm64` | `windows-x86`, `windows-arm32` |
| macOS | `macos-x86_64`, `macos-arm64` | |
| FreeBSD | | `freebsd-x86_64`, `freebsd-arm64` |

The filenames for the two RISC-V targets end in `-linux-riscv32` and
`-linux-riscv64`. Check [runtime support](modules.md#text-on-32-bit-and-risc-v-targets)
before adding a platform. Empty lists, repeated targets, unsupported
platforms and malformed lists stop the build before the first output.
Earlier files stay in the build directory.

### Package a desktop executable

On a full Linux x86-64 host with GNU tar on `PATH`, run `luma package`
from a project directory. This builds a release executable, then creates
`build/release/NAME.tar`. Use `luma package --all-targets` for one
archive per selected standalone desktop target. Windows archives end
in `.exe.tar`. Each contains one executable with normalized owner and
timestamp. A failed archive step leaves the previous tar file intact.
On Linux ARM64, use `luma build --release` to produce the executable.
The compiler rejects `luma package` on that host before starting a build.

Install native dependencies on the destination separately. The archive
omits configuration, credentials, database files and other project files.
Use an ASCII project name containing letters, digits, underscores, dots
and hyphens, starting with a letter, digit or underscore. Project output
names are automatic. Omit input files, `-o`, `--lib` and `--obj`.

### Editor protocol

`luma lsp` uses full text synchronization and UTF-16 positions.
Send the same document URI on open, change, save, requests and close.
Formatting a closed or unknown URI returns no edits. Each JSON-RPC body
must be under 512 KiB. Open documents share 8 MiB for text, URIs and
record headers. The server skips documents that do not fit. Imports use
the open buffer when its file path matches the resolved import. Closing
that buffer restores the file on disk. Package manifests are read from disk.
After a dot, the server uses the receiver's type to suggest fields and methods.
Completion hides mutating methods on read-only collections. An incomplete
expression may have no suggestions if the type cannot be determined.

In 0.12.0, Find All References (`textDocument/references`) searches the
requested file and its transitive imports. It uses compiler bindings for
local variables, parameters and named functions. An imported function's
references include the import name, any alias and qualified calls. Set
`context.includeDeclaration` to include the original declaration. Locations
use the same UTF-16 ranges and open-buffer URIs as Go to Definition.

The search does not scan other files that import the requested file.
The server returns `null` for files with analysis errors, unresolved or
ambiguous names, compiler-generated declarations, unsupported symbols
such as fields, types and builtins, or a result larger than the response
buffer. A resolved name with no matching uses returns an empty list when
declarations are excluded.

`luma new` requires a new directory under an existing parent. For a nested
path such as `apps/demo`, the project name is `demo`. If creation stops
partway through, inspect the reported path before retrying.

`luma build` refuses to overwrite the main source, imported modules or the
current `luma.toml` and loaded dependency manifests, including through symbolic or hard links. Use `-o` to
choose the output. Native linking with `-l`, `-L`, `--link` or `--lib`
requires a Linux x86_64 host and target. The CLI and manifest share a limit
of 64 linker arguments. `--link` takes a file path. Linker response files
and extra output options in `-Wl,...` are rejected. `--obj` emits a
relocatable x86_64 ELF file without linking. `run` and `test` require a
target that can execute on the host.

When writing an executable directly on Linux x86-64 or ARM64, the full
compiler retries a busy destination up to 20 times at 10 ms intervals.
If a process still holds the executable, stop it or choose another path
with `-o`. The compiler leaves the running file in place.

For standalone Linux x86_64 TCP programs, `--tcp-spin N` lets `net.recv`
try up to N nonblocking reads before the usual blocking read. N is an
integer from 0 to 128. The default is 0. A nonzero value requires the
full compiler and excludes native linking. This can reduce wakeup latency
on a busy connection with a dedicated CPU. It costs extra CPU time when
data is not already queued. Compare both throughput and CPU use with the
default before enabling it. It leaves `net.udpRecv` and listening sockets
blocking and does not change socket flags.

With `--tcp-spin auto`, the first probe returns immediately if bytes
are queued. On `EAGAIN`, the runtime checks when that descriptor last
had an empty first probe. If the interval is below 64 µs, it tries up
to 47 more times. Otherwise it goes straight to the usual read.
When all 48 attempts find no data, the runtime suspends extra probes
for 256 µs from the start of that burst. The first probe still runs.
After the pause it waits for two closely spaced empty first probes
before retrying. This uses 32 KiB of zero-initialized storage for descriptors 0 through 4095.
A reused descriptor can inherit the previous timing hint. Higher
descriptors and clock failures use the usual read. A slow peer can
still block indefinitely. Use `net.waitReadable` for a deadline.

`luma fmt` edits files in place by default. `--check` reports files that need
formatting and exits 1 if any differ. `--stdout` prints the formatted files in
argument order. Both modes leave files unchanged, even when the flag follows
a filename. Combining modes or passing files with `--stdin` exits 2 before
processing any input. Each source file must be smaller than 2 MiB. If the
formatted result reaches this limit, in-place formatting leaves the source
unchanged. `--stdout` and `--stdin` can still print a larger result if it
fits the output buffer. Size and I/O errors return exit code 1.

On Linux and macOS, the full compiler formats a changed source file by writing
a temporary file in the same directory, checking the write and close, then
renaming it over the original. This requires write access to the directory.
The formatter follows symlinks and preserves mode bits. It refuses files with
multiple hard links. Replacement changes the inode and may affect ownership,
extended attributes and ACLs.

On Linux x86-64, both formatters use the same operation as
`fs.replaceBytes(path, bytes, count)`. It replaces an existing writable regular
file and returns the number of bytes written. Failure, including an invalid
count, returns `-1`.

The [HTTP template](../../human/guide/getting-started.md#start-a-local-http-server)
records a pinned Git dependency without fetching it. Run `luma install` inside
the project before `luma test` or `luma run`. The server listens on `127.0.0.1:8080`.

## Info
```bash
luma --version | -V                  # luma 0.13.0 (hash date): version, commit, build date
luma -vV | luma version -v           # adds full commit hash, edition, host and CPU count
luma version                         # luma version 0.13.0 (hash date) linux/x86_64
luma help [COMMAND]                  # short help, or help for one command (same as COMMAND --help)
```

`luma` with no arguments prints the help to stderr and exits with code 2.

- All 6 templates (`app`, `lib`, `mbr`, `uefi`, `kernel`, `embedded`) build today (`embedded` produces a [Cortex-M3 UART demo for QEMU](baremetal.md#arm-cortex-m3-in-qemu)).
- The development target [`esp32s3-c`](baremetal.md#esp32-s3-components) produces a GNU C component for ESP-IDF.
- Targets: `x86_64`, `linux-arm64`, `linux-arm32` (`arm32`/`armv7`), `linux-x86` (`x86`/`i386`), `freebsd-x86_64` (`freebsd-x64`/`freebsd`), `freebsd-arm64` (`freebsd-aarch64`), `riscv64`, `riscv32`, `arm-cortex-m` (`pico`), `macos-arm64`, `macos-x86_64`, `windows-x86_64`, `windows-x86` (`win32`), `windows-arm64`, `windows-arm32` (`windows-armnt`), `obj`, `linux-kernel`, `linux-kernel-c`, `uefi`, `uefi-arm64`, `mbr`.
- `linux-kernel` writes an x86-64 ELF object. `linux-kernel-c` writes freestanding GNU C for [Kbuild](../../../tools/kernel/). Use fixed local integer arrays and pass them to internal functions as `T[]` or `readonly T[]`. Exports and external functions take scalar arguments. Check [the example](../../../tools/kernel/arrays.lm) for a mutable and a read-only slice.
  The [QEMU test](../../../examples/linux_component/) checks all four slots at boot and during three module loads. Set `TARGET=linux-kernel-c` on x86-64 to include the array checks. Cross-builds use that target by default.
- `make dist-compilers` cross-compiles `compiler_selfhost/` into 12 standalone native compiler binaries in `build/dist/` (Linux x86_64/ARM64/ARM32/x86/RISC-V 64/32, macOS ARM64/x86_64, Windows x64/x86/ARM64/ARM32).
- `--lib` emits a native shared library (`.so`, default `libluma.so`) exporting `export "C"` symbols callable from C, Python (`ctypes`), or Rust.
- `--release` keeps every overflow, bounds and division check but makes smaller binaries: runtime errors name the function (`in function 'f' (defined at file.lm:3)`) instead of the exact `file:line:col`.
- `--no-overflow-checks` explicitly opts out of integer overflow traps (arithmetic wraps on overflow). Array/`Vec` bounds checks, division-by-zero checks and shift-range checks remain enabled.
- `--no-bounds-checks` disables array bounds checks on ARM64 targets (`linux-arm64`, `macos-arm64`, `windows-arm64`, `freebsd-arm64`) in the full compiler and prints a warning to stderr. Safe code loses its memory-safety guarantee with this flag; non-ARM64 targets reject it with `E0501`.
- `--fast` is shorthand for `--release --no-overflow-checks --no-bounds-checks` on ARM64 targets (`linux-arm64`, `macos-arm64`, `windows-arm64`, `freebsd-arm64`) in the full compiler. It prints the bounds-check warning to stderr and voids the memory-safety guarantee for safe code; non-ARM64 targets reject it with `E0501`.
- `luma.toml` keys include `target`, `luma_version`, `[lib] entry` and `[dependencies]`, plus `[dependencies.native]` (`libs = [...]`, `paths = [...]`, auto-linked during `luma build` and `luma run`).

## Project editions

`luma new` writes the default edition and the compiler version to
`luma.toml`. The self-hosted compiler also uses these defaults for
`luma init`. The release determines the edition, so rebuilding an older
compiler in a new calendar year keeps the same project defaults.

| Compiler | Default `edition` for new projects |
| --- | --- |
| 0.10.x | `"2026"` |
| 0.11.0 through 0.13.0 | `"2027"` |

Use `luma -vV` on the full compiler to see its default. Building or
checking an existing project leaves its manifest unchanged. Both
editions currently use the same language rules. The full compiler checks
`luma_version` separately as the minimum compiler version.

## Host differences

On x86_64, range checks can use either comparison order, including
literal-first bounds such as `65 <= c && 90 >= c`. The optimization requires
two integer literals and the same local `i64` on both sides of `&&`.
Calls and other expressions keep their short-circuit behavior.

The full Windows x64 compiler reads Unicode command lines and converts UTF-8 paths when opening imports and writing executables. Generated Windows x64 programs use UTF-8 paths in `fs`, `os.cwd` and `os.chdir`. Environment lookups and process creation still use ANSI APIs. The full macOS compiler runs as x86_64 and needs Rosetta on Apple Silicon.
## Self-hosted compiler

Run `make bootstrap BOOTSTRAP_SEED=/path/to/luma` on Linux x86-64 to
start with an existing compiler. Later runs of `make bootstrap` use the
verified `build/luma-selfhost`. Use `make selfhost-parity` to check
program output, diagnostics, runtime errors and libraries. See the
[bootstrap guide](../../../compiler_selfhost/) for coverage by host.

The self-hosted x86-64 and ARM64 backends enable optimizations with
`--release`; on 32-bit targets (`linux-x86`, `windows-x86`, `linux-arm32`,
`windows-arm32`), RISC-V (`riscv64`, `riscv32`), and `mbr`, `--release`
has no effect and the compiler prints a note. They accept `--single-core`
and `--no-overflow-checks` for compatibility. Integer overflow checks stay
enabled on Linux.
For Linux x86-64 and ARM64 programs, [runtime errors](errors.md#runtime-errors)
give the source location in debug builds and the function name and
definition in release builds. Bounds checks also report the index and length.
Use explicit wrapping operations such as `+%` when wraparound is intended.
On Linux x86-64 and ARM64, both compilers round `f32` arithmetic after
each operation and store `f32` array elements and record fields in four bytes.
