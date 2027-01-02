# API and package lookup

Run `luma examples/learn/find.lm waitReadable` from the repository root.
Use quotes for a phrase such as `"local libraries"`. Each hit includes the
relative file and line number. The search covers this page, the
[built-in JSON, regex, string and vector guide](builtins.md) (`docs/human/learn/builtins.md`),
and the full [compiler references](../../ai/README.md) in this checkout. It works offline.

## Choosing an API

| Task | API | Details |
| --- | --- | --- |
| Read command-line arguments | `os.argc()`, `os.argStr(i)` | Index 0 names the program. [CLI](../../ai/parts/cli.md) |
| Parse a counter | `i64.parse(text)` | Handle both `ok` and `err`. [Example](../../../examples/learn/report/src/main.lm) |
| Read JSON, match log lines or sort a vector | `std/json`, `std/regex`, `times.sort()` | [Built-in JSON, regex, string and vector methods](builtins.md) in the 0.10.12 development compiler |
| Integer division and remainder (modulo) | `17 / 8` gives `2`, `17 % 8` gives `1` | Check for a zero divisor first. [Boxes](../../../examples/learn/boxes/src/packing.lm) |
| Grow a list | `Vec<i64>.new()`, `.push(n)`, `.len()` | Pass a `readonly i64[]` for inspection. [Types](../../ai/parts/syntax.md) |
| Read a short text file | `fs.readFile(path)` | Check the result. Use `fs.readBytes` for embedded zero bytes. [Files](../../ai/parts/modules.md#file-io-on-x86_64) |
| Wait on a connection | `net.waitReadable(fd, timeoutMs)` | Returns 1 when ready, 0 on timeout, or a negative error. [Networking](../../ai/parts/modules.md) |
| Use a C library | `extern "C"`, `unsafe` | Check the ABI, ownership and link flags. [Native calls](../../ai/parts/ffi.md) |
| Build a kernel object | `luma build --target linux-kernel` | Linux x86-64. A bootable image also needs startup code and a linker script. [Boot guide](../../../examples/mini_os/README.md) |

## Choosing a package

Use `luma install NAME` inside a project for a catalog package. Git and
network access are needed on first install. Follow the linked package's
native dependency instructions. The application declares link flags.

| Import | Purpose | Requirements and example |
| --- | --- | --- |
| [pace](../../../examples/learn/pace/src/main.lm) | Classify worker progress | Local lesson package. From `examples/learn/report`, use `luma install --path ../pace`. |
| [json](https://github.com/luma-lang/library/tree/main/data/json) | Read typed fields and quote strings | Luma source. [Chat events](../../../examples/chat/live/src/messages.lm) |
| [http](../../../std/http/README.md) | Handle requests on loopback | Luma 0.10.11 or later. No native library. [Local server](../../ai/parts/modules.md#local-http-servers) |
| [httpclient](https://github.com/luma-lang/library/tree/main/network/httpclient) | Fetch an HTTP or HTTPS response | Linux x86-64 with libsoup 3 and a GIO TLS backend. |
| [postgresql](https://github.com/luma-lang/library/tree/main/database/postgresql) | Run parameterized queries and transactions | Linux x86-64 with libpq. [Migration](https://github.com/luma-lang/library/tree/main/examples/postgres-migration) |
| [orm](https://github.com/luma-lang/library/tree/main/database/orm) | Map typed records to PostgreSQL tables | Same requirements as `postgresql`. Python 3.11 or later generates the models. [Task CLI](https://github.com/luma-lang/library/tree/main/examples/orm-tasks) |
| [sqlite](https://github.com/luma-lang/library/tree/main/database/sqlite) | Bind parameters and read rows | Linux x86-64 with a C linker and SQLite 3. [Healthcheck history](../../../examples/healthcheck/history/) |
| [websocket](https://github.com/luma-lang/library/tree/main/network/websocket) | Exchange messages in a GLib event loop | Linux x86-64 with GLib and libsoup 3. [Live chat](../../../examples/chat/live/) |

Commit `luma.toml` and `luma.lock` for pinned Git packages. Run
`luma install --locked` to restore a checkout. Editable path dependencies
need the library source at the declared path. [Package resolution](../../ai/parts/modules.md#git-dependencies)
explains why a locked restore rejects editable dependencies.

## When something fails

| Symptom | First check |
| --- | --- |
| `E0201` | Check whether you assigned to a `const` or wrote through a read-only slice. |
| `E0305` | Check the import relative to its file, the package path relative to its manifest and the installed checkout. |
| `E0306` | Check the spelling and the `export` on the library function. |
| `E0501` | Check the selected target and its supported operations. |
| Exit 101 | Rerun a debug build. Read the location of the trap and inspect values before the failing operation. |
| Missing native library | Check the OS and architecture, development headers, linker search paths and `[dependencies.native]` in the application. |

See the [diagnostic table](../../ai/parts/errors.md) and the
[debugging exercises](projects.md) for examples.
