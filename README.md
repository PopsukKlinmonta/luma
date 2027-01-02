# The Luma programming language

[Get started](https://luma-lang.org/learn/get-started/) · [Language tour](https://luma-lang.org/learn/tour/) · [Reference](docs/ai/) · [Releases](https://github.com/luma-lang/luma/releases)

Luma is a systems programming language with TypeScript-style syntax.
You can run a single file, build a native application for Linux, FreeBSD,
macOS or Windows, or write [firmware](docs/ai/parts/baremetal.md). This repository
contains the compiler, standard library, formatter and language server.

## Try Luma

[Install Luma](tools/toolchain/) and save this program as `total.lm`.

```ts
const scores = [12, 8, 15, 4];
let total = 0;
for (const score of scores) {
    total += score;
}
println(total);
```

Run `luma total.lm`. It prints `39`. For a project with a manifest and
tests, run `luma new hello`, then `cd hello` and `luma run`.

[Luma 0.13.0](docs/releases/v0.13.0.md) adds slice arguments for parts of
a vector, bulk vector operations and stronger checks for collection moves.
See the [ownership guide](docs/ai/parts/safety.md#collection-moves-and-borrows)
before upgrading.
New projects use [Edition 2027](docs/ai/parts/cli.md#project-editions).
Existing Edition 2026 projects keep their manifests.

## Built for people and AI

The [lessons](docs/human/learn/) cover language basics and walk through
a few projects. You can also explore a [health monitor](examples/healthcheck/),
a [desktop chat client](examples/chat/) or a [small kernel](examples/mini_os/).

If you use a coding assistant, share the [Luma guide](https://luma-lang.org/llms.txt)
or the [full reference](https://luma-lang.org/llms-full.txt). Run
`luma check total.lm` to check the example without executing it.
[See how to read a compiler error](https://luma-lang.org/#clear).

## Build from source

On Linux x86-64, install Make and GNU binutils. On FreeBSD amd64, install
`gmake` (base `cc` and `ld` are used automatically). On macOS, install the
Xcode Command Line Tools. On Windows x64, use the MSYS2 UCRT64 shell
with Make, binutils and GCC. Linux ARM64 also needs Python 3 and
`x86_64-linux-gnu-as`.

```sh
git clone https://github.com/luma-lang/luma.git
cd luma
make
./build/luma examples/scripts/hello.lm
```

The [main compiler](compiler/) supports the full language. The
[compiler written in Luma](compiler_selfhost/) supports a smaller
subset. On Linux x86-64, run `make bootstrap` to build and verify
`build/luma-selfhost`. Later builds use that compiler to compile newer
Luma sources. Use `make dist-compilers` to cross-compile all 12 host images.

## Calling Luma from C and Rust

The [bindings guide](tools/bindings/) shows how to pass a byte buffer,
fill a record and call back into Luma. The full compiler can build native
Linux x86-64 objects or emit a portable component for a C toolchain.
The examples run on Linux x86-64, ARM64 and RISC-V 64.

## Getting help

See the [command reference](docs/ai/parts/cli.md), [package catalog](https://github.com/luma-lang/library)
and [VS Code extension](https://github.com/luma-lang/luma-vscode).
For a bug report, [open an issue](https://github.com/luma-lang/luma/issues/new/choose)
with a small example, your operating system, the command you ran and
the output of `luma -vV`. For a possible security issue, follow the
[security policy](.github/SECURITY.md) before sharing details.

## Contributing

The [contributor guide](.github/CONTRIBUTING.md) explains where to put
regression tests, how to check a patch and which
[contribution terms](docs/licensing.md#contributing-code) apply.
Please follow the [code of conduct](.github/CODE_OF_CONDUCT.md).

## Performance

The [ESP32-S3 audio benchmark](bench/esp32s3/) compares 16-bit saturation
in Luma, portable C and hand-tuned Xtensa code on the same board.

The [Linux 0.11.0 measurements](bench/compare/linux-2027-01-01/verified/)
cover both compilers on x86-64 and ARM64, including compiler rebuilds,
generated programs, file I/O, memory use and HTTP throughput.
The [self-hosting comparison](bench/compare/linux-2027-01-01/selfhost/)
times Luma and TinyCC rebuilding themselves and compares generated
programs on the same eleven workloads.
The [x86-64 runtime comparison](bench/compare/linux-2027-01-01/assembly/runtime/)
measures compiler latency, temporary and retained strings, TCP reads and
HTTP throughput with repeated and changing headers.

The [benchmark guide](bench/compare/) explains how to run matched C,
Rust and Luma workloads and check their output. See the latest
[access log](bench/compare/logs/#checked-byte-loops-on-x86-64),
[sort](bench/compare/sort/#slice-checks-in-the-verification-loop) and
[HTTP](bench/compare/service/results.md#copying-strings-into-response-buffers)
measurements for timings and raw samples. The [Calx and Blood
comparison](bench/compare/calx/) covers builds, numeric code, binary search
and log parsing. [Earlier results](bench/results.md) include measurements
on Apple Silicon. See the [multi-language benchmarks](bench/bench20/)
for scripts and raw results.

## License

The combined compiler is available under [GPL-3.0-or-later](LICENSE).
The [standard library](std/), runtime and generated starter code use
the [MIT license](LICENSES/MIT.txt). You can use Luma to build and sell
proprietary software. See [NOTICE](NOTICE) for existing MIT rights,
exceptions and distribution requirements.

[NOTICE](NOTICE) and [AUTHORS.md](AUTHORS.md) list the 2026–2027 copyrights.
[LICENSES/MIT.txt](LICENSES/MIT.txt) preserves the original 2026 notices.
See [attribution and origin](ADDITIONAL_TERMS.md) and
[use of the Luma name and logo](TRADEMARK.md).
