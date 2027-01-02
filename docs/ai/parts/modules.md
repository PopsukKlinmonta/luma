# Luma Modules and Imports (`docs/ai/parts/modules.md`)

Every `.lm` file is a module. A program is the file passed to the compiler plus every file it imports.

## Exporting and importing
```ts
// lib/math.lm
export function gcd(a: i64, b: i64): i64 {
    let x = a;
    let y = b;
    while (y != 0) {
        const t = x % y;
        x = y;
        y = t;
    }
    return x;
}

function helper(x: i64): i64 {      // private: only lib/math.lm can call it
    return x * 2;
}
```

```ts
// main.lm
import { gcd } from "./lib/math.lm";
import { gcd as greatestCommon } from "./lib/math";   // `.lm` may be left out

println(gcd(84, 36));
println(greatestCommon(10, 4));
```

## Dependency sources and local libraries

Luma supports four dependency source forms in `luma.toml`: editable local `path` directories, editable local registry `version` folders, catalog releases (`luma install <name>[@X.Y.Z]`), and pinned `git` repositories.

With the full compiler, `luma install --path ../geometry` in an app records the following entry in its `luma.toml`.

```toml
[dependencies]
geometry = { path = "../geometry" }
```

The path is relative to the declaring manifest. An absolute path also works. The key is the import name and can be an alias. Use ASCII letters, digits, hyphens or underscores. Built-in names are reserved. The library’s `[lib]` table can set `entry = "src/area.lm"`. The default is `src/main.lm`. Import an exported function with `import { area } from "geometry";`.

### Local registry version dependencies

A manifest can also declare a dependency with an exact version string:

```toml
[dependencies]
shapes = { version = "1.2.3" }
```

The compiler resolves `{ version = "X.Y.Z" }` to a local registry directory on disk: `$LUMA_HOME/registry/<name>-<X.Y.Z>`, or `~/.luma/registry/<name>-<X.Y.Z>` when `LUMA_HOME` is unset (on Windows when `HOME` is also unset, `%USERPROFILE%/.luma/registry/<name>-<X.Y.Z>`). Versions must be exact `X.Y.Z` triples without leading zeros; version ranges are not supported.

Because this folder is an editable local directory rather than an immutable remote release, `luma.lock` does not record or verify its contents. `luma install` prints a note (`note: <name> (<X.Y.Z>) is read from the local registry and is not locked`) for each version dependency, and `luma install --locked` stops with `E0305` just as it does for editable `path` dependencies.

Each library resolves its own dependencies. Relative imports in its source stay relative to the importing file. If `geometry.lm` also exists beside the importer, use `"./geometry"` for the file and a different dependency key for the library. Undeclared names retain file lookup. For explicit files and editor buffers, lookup starts at the entry file’s directory and searches parent directories along its path.

Use one declaration per line. The compiler accepts manifests up to 4094 bytes. A compilation can load up to 255 manifests with up to 2048 dependency declarations in total. Only the application’s `[dependencies.native]` supplies native link flags. Builds, checks and editor requests never fetch missing code.

## Packages named json or regex

A bare `"json"` or `"regex"` import uses the dependency in the importing
package's `luma.toml` when one is declared. Otherwise it uses the built-in
module. Each package resolves its own imports, so a library can use an
installed JSON package while its caller uses the built-in parser.

Use `"std/json"` and `"std/regex"` to select the built-ins explicitly.
The aliases `"luma/json"` and `"luma/regex"` work too. A missing dependency
produces an import error. Fix its path or restore the locked packages
with `luma install --locked`.

## Git dependencies

The full compiler uses Git on `PATH`. Inside a project, run `luma install sqlite` to get the default release or `luma install sqlite@0.2.0` for an exact version. Luma reads `catalog/sqlite.toml` from the main branch of [luma-lang/library](https://github.com/luma-lang/library/tree/main/catalog) and checks the package name and version against the selected library's manifest.

The [chat project](../../../examples/chat/live/luma.toml) shows how to combine three packages from different subdirectories of the same repository. It pins `json@0.2.0`, `sqlite@0.3.0` and `websocket@0.1.0`. JSON uses Luma alone. The application declares the native SQLite, GTK, GLib and libsoup libraries under `[dependencies.native]`.

Catalog names use up to 127 ASCII letters, digits, underscores or hyphens and cannot start with a hyphen. Versions have three decimal components without leading zeros. There are no version ranges.

To use another repository, choose one of `--tag TAG`, `--branch BRANCH` or `--rev COMMIT`. Tags and branches use separate Git namespaces. Supply a short name such as `v1.0.0` or `release/1.x` using up to 255 ASCII letters, digits, dots, slashes, hyphens or underscores. For `--rev`, give a full 40-character lowercase commit ID. Add `--subdir` for a library below the repository root. This command selects the same source as `sqlite@0.2.0`.

```sh
luma install --git https://github.com/luma-lang/library.git --rev 0d2638d980882664dd64733ca8ceaef738aecb2c --subdir database/sqlite
```

Luma resolves each name, tag or branch once and records the commit. To update, repeat the add command or choose another version. Luma can replace a pin when the package name, URL and subdirectory match. The update preserves comments and other fields. A conflicting source requires a deliberate manifest edit.

The installer reads the package name and checks its entry file. It adds a declaration like this one to the application's `luma.toml`.

```toml
[dependencies]
sqlite = { git = "https://github.com/luma-lang/library.git", rev = "0d2638d980882664dd64733ca8ceaef738aecb2c", subdir = "database/sqlite" }
```

Use an HTTPS URL or a local `file:///` URL. Keep credentials out of manifests and use Git's credential manager for private repositories. Omit `subdir` for a repository with a root package. Subdirectories accept up to 160 ASCII letters, digits, slashes, underscores, hyphens and dots. Components cannot begin with a dot. Use forward slashes. Git packages must use relative entry paths and pin their own dependencies over HTTPS.

Commit `luma.toml` and `luma.lock`. Ignore the `.luma/` directory, which holds a checkout for each commit. Use a trusted project directory and review dependencies before running library code. Luma does not run package build scripts or inherit native link flags from a dependency.

- `luma install` resolves the project's dependencies and writes a lockfile with each Git source, commit and selected subdirectory, including transitive dependencies. It never checks the catalog or follows moving Git refs.
- `luma install --locked` requires a matching lockfile. It restores missing checkouts and rejects editable path and local registry version dependencies (`E0305`). The lockfile records Git sources in manifest traversal order. After reordering dependencies regenerate it with `luma install`.
- `luma install --locked --offline` verifies an existing project cache without fetching. Git must still be available. Adding a package by name, tag or branch requires a lookup and cannot use `--offline`. A modified checkout fails verification. Move that checkout aside and restore it with `luma install --locked`.
- Ordinary compilation reads installed sources directly. In CI run `luma install --locked` before building. The lock covers Luma source packages. The application supplies any system libraries separately.

## Rules
- Functions are private to their file. Mark a function `export function` to let other files import it.
- `import { a, b as c } from "path";` makes `a` and `c` callable in the importing file only. Imports are not re-exported.
- Paths are relative to the importing file's directory (`"./x"`, `"../x"`, `"lib/x"`), or absolute (`"/opt/lib/x.lm"`). `.lm` is added when missing.
- Each file is loaded once, however many files import it and by whichever path. Import cycles are allowed.
- Two files may each have a private function with the same name. In one file, a function and an imported name must not clash (`E0202`); use `as` to rename.
- Only the main file may have top-level statements (its implicit `main`).
- `main` is always taken from the main file.
- Directives in any file (`@singleCore`, `@luma("x.y.z")`, ...) apply to the whole program.
- `from` is only special inside an import; it stays a normal name elsewhere. `import` is a keyword.

## Local HTTP servers

Run `luma install http` in a project and [write a handler](../../../std/http/README.md#local-handlers).
The `http` package exports `serve`, `text`, `json`, `notFound` and `withStatus`.
Version 0.2.0 adds `header(req, name)` for request headers and
`withHeader(response, name, value)` for response headers. It passes OPTIONS
requests to the handler, so check the method before changing state.
Pass the handler directly to `serve(port, (req) => { ... })` for parameter
type inference. Route on `req.method` and `req.path`. Read the raw query without
the leading `?` from `req.query` and UTF-8 POST text from `req.body`.
`json` takes a serialized JSON string. The server listens on `127.0.0.1`
and handles one connection at a time. Use the built-in `net` module for
direct socket access.

## Built-in modules and namespace imports
Namespace imports work for built-in `"math"`, `"fs"`, `"os"`, `"net"`, `"sync"`, `"path"` and `"uefi"` (and `"std/..."` / `"luma/..."` aliases) as well as local modules:
```ts
import * as math from "math";
import * as fs from "fs";
import * as os from "os";
import * as net from "net";
import * as sync from "sync";
import * as path from "path";
// or named imports:
import { readFile, writeFile, exists, remove, readLine } from "fs";
import { tcpListen, tcpAccept, tcpConnect, send, recv, recvBytes, waitReadable, close, udpBind, udpSendTo, udpRecv, setNonBlocking, epollCreate, epollAdd, epollMod, epollDel, epollWait } from "net";
import { spawn, join, atomicNew, atomicAdd, mutexNew, mutexLock, mutexUnlock, chanNew, chanSend, chanRecv, chanClose } from "sync";
import { join, basename, dirname, ext } from "path";
```
- `"math"` provides `sqrt(x)`, `abs(x)`, `floor(x)`, `ceil(x)`, `round(x)`, `trunc(x)`, `min(a, b)`, `max(a, b)`, `isNaN(x): bool`, `isInf(x): bool`, `fmod(x, y)`, `sin(x)`, `cos(x)`, `tan(x)`, `asin(x)`, `acos(x)`, `atan(x)`, `atan2(y, x)`, `exp(x)`, `ln(x)`, `log2(x)`, `log10(x)`, `pow(x, y)`, `pi(): f64`, and `e(): f64` (pure Assembly, zero external APIs on x86_64 and ARM64 across Linux, macOS, and Windows; `sqrt`/`abs` also on RISC-V 64). Precision-preserving functions keep `f32`/`f64`; cast integers explicitly. Named imports and the `std/math` and `luma/math` aliases work.
- `"fs"`: `readFile(path): Result<str, i64>`, `writeFile(path, data): Result<i64, i64>`, `readBytes(path, buf: u8[]): i64`, `writeBytes(path, buf: readonly u8[], len: i64): i64`, `writeExec(path, buf: readonly u8[], len: i64): i64` (0755 mode on POSIX), `exists(path): bool`, `remove(path): Result<i64, i64>`, `readLine(): str?` (reads one line from stdin stripping CR/LF, returns `null` on EOF; the returned text ends at the first zero byte, and the rest of that line is dropped), `mkdir(path): Result<i64, i64>`, `rmdir(path): Result<i64, i64>`, `isDir(path): bool`, `isFile(path): bool`, `fileSize(path): Result<i64, i64>`, `rename(from, to): Result<i64, i64>`, `listDir(path): Vec<str>` (returns an empty `Vec<str>` on error such as a missing path, non-directory, or permission failure, which is indistinguishable from an empty directory).
- `"os"`: `argc(): i64`, `arg(i: i64): str?`, `argStr(i: i64): str` (returns `""` if out of range), `env(name: str): str?`, `nowMs(): i64`, `exit(code: i64): void`, `pid(): i64`, `sleepMs(ms: i64): void`, `cwd(): str` (returns `""` on error, including when the path exceeds platform buffer limits), `chdir(path: str): Result<i64, i64>`, `exec(cmd: str): i64`, `execOutput(cmd: str): Result<str, i64>`.
  The full compiler also provides `os.strAlloc(size: i64): i64` on x86-64 and ARM64.
  It returns an address in the string arena. A zero size requests one byte.
  Negative sizes and sizes above `i64.MAX - 15` trigger a bounds error before
  the allocator rounds the size up to a multiple of 16.
- `"net"` (Linux x86_64/ARM64, FreeBSD x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64 WinSock2): `tcpListen(port)` / `tcpListen(ip, port)` -> `i64`, `tcpAccept(srvFd)` -> `i64`, `tcpConnect(ip, port)` -> `i64`, `send(fd, data: str)` -> `i64`, `recv(fd, maxBytes)` -> `str`, `recvBytes(fd, buf: u8[])` -> `i64`, `waitReadable(fd, timeoutMs)` -> `i64`, `close(fd)` -> `i64`, `udpBind(port)` / `udpBind(ip, port)` -> `i64`, `udpSendTo(fd, ip, port, msg)` -> `i64`, `udpRecv(fd, maxBytes)` -> `str`. On Linux (x86_64/ARM64), FreeBSD (via `kqueue`), and macOS (via `kqueue`), also provides non-blocking `epoll*` event loop APIs: `setNonBlocking(fd): i64`, `epollCreate(): i64`, `epollAdd(ep, fd, events): i64`, `epollMod(ep, fd, events): i64`, `epollDel(ep, fd): i64`, `epollWait(ep, outFds: i64[], timeoutMs): i64`.
- `"sync"` (Linux, FreeBSD, macOS, and Windows x86_64/ARM64): `spawn(workerFn, arg: i64): i64` (compile-time checked `(i64) -> i64` OS thread; returns `0` if thread creation fails; every non-zero handle must be joined with `join(handle)` to reclaim thread resources), `join(handle: i64): i64`, `atomicNew(init: i64): i64`, `atomicLoad(a): i64`, `atomicStore(a, val)`, `atomicAdd(a, delta): i64`, `atomicCas(a, expected, desired): bool`, `atomicFree(a)`, `mutexNew(): i64`, `mutexLock(m)`, `mutexUnlock(m)`, `mutexFree(m)`, `chanNew(cap: i64): i64`, `chanSend(ch, val): bool`, `chanRecv(ch): i64?`, `chanClose(ch)`, `chanFree(ch)`.
- `"path"`: `join(a: str, b: str): str`, `basename(p: str): str`, `dirname(p: str): str`, `ext(p: str): str`. Operations follow Node `path.posix` semantics: `dirname` strips trailing slashes and returns everything before the last remaining `/` (or `"."` if none, `"/"` for root), preserving internal repeated slashes rather than collapsing them as POSIX `dirname` does (for example, `path.dirname("a//b")` -> `"a/"`, `path.dirname("a///b")` -> `"a//"`, `path.dirname("/usr//lib")` -> `"/usr/"`, `path.dirname("///a")` -> `"//"`). `basename` strips trailing slashes and returns the final component; `ext` returns the suffix from the last `.` in the basename (excluding leading `.` dotfiles and `".."`); `join(a, b)` joins two POSIX segments with `"/"` (returning `b` when `b` starts with `"/"` or `a` is empty, returning `a` when `b` is empty, and stripping redundant trailing slashes from `a`).

On `main`, `os.fork(): i64` creates a child process on Linux, macOS, and
FreeBSD for x86_64 and ARM64 (targets `x86_64`, `obj`, `linux-arm64`,
`macos-x86_64`, `macos-arm64`, `freebsd-x86_64`, and `freebsd-arm64`).
The parent gets the child's process ID and the child gets zero. A negative
result means the call failed and no child was created. Fork before starting
threads. Other targets report `E0501`.
The [HTTP worker example](../../../examples/http_fast/main.lm) opens a
single listener before forking so the workers can share it.

On Linux x86_64, the compiler can set `MSG_MORE` on the final two
`net.send` calls before `net.close` when all three use the same immutable
TCP descriptor. The second send must be a standalone statement with a
literal or variable payload. The last send can also end an `if` or `else`
block when the next statement after the conditional closes the socket.
This allows Linux to coalesce the output.
Always check for errors or short writes when delivery matters.

The native Unix runtimes resolve A and AAAA records using up to three
IPv4 or IPv6 nameservers from the first 4096 bytes of `/etc/resolv.conf`.
Each lookup rereads the file. An explicit ARM64 `LUMA_DNS_SERVER` IPv4
address with an optional port takes precedence. A lookup returns an empty
string if no usable resolver is configured. There is no built-in public
resolver. Timeouts, SERVFAIL and REFUSED advance to the next server,
with up to three attempts in total. NXDOMAIN stops the lookup. Literal IP
addresses and localhost are handled locally. Search suffixes and `ndots`
are unsupported.

`net.recvBytes(fd, buf)` reads once into a mutable byte array, slice or
pre-sized `Vec<u8>`. It returns the number of bytes copied, including any
zero bytes. Use only the bytes at indices 0 through count − 1.
A short read is normal. For TCP, zero means EOF if the buffer was nonempty.
An empty buffer always returns zero without reading. Errors, including
a nonblocking socket with no data, return a negative number. The
`--tcp-spin` setting applies only to `net.recv`.

`net.waitReadable(fd, timeoutMs): i64` waits for a socket or listener.
It returns 1 when a read or accept can proceed, 0 on timeout and a
negative value on failure. A peer close can also signal readiness.
A zero timeout checks immediately. Valid timeouts are 0..2147483647 ms.
The call leaves the blocking mode unchanged. Use one reader per socket
or a nonblocking socket, since another reader can consume the data.

`net.recv` can return a short read. Accumulate fragments until a complete
message arrives. The returned string ends at the first NUL; EOF and
errors produce an empty string. On Linux x86_64, the full compiler can
use a temporary stack buffer for `net.recv(fd, limit).len()` when the
limit is 1 through 4096. The length still stops at the first NUL, even
if the call read more bytes. The full compiler's optional
[`--tcp-spin N` or `--tcp-spin auto`](cli.md) setting changes how a standalone Linux x86_64
program waits for TCP data. It does not set a timeout or combine reads.

The Linux [epoll example](../../../examples/http_epoll/) accepts one
request at a time by default. Run
`luma examples/http_epoll/main.lm 8080 --pipeline` to read several HTTP/1.1
GETs per event. Each header is limited to 2048 bytes. This option belongs
to the example, serves static JSON only and excludes `--state-dir`.

## Text on 32-bit and RISC-V targets

These targets support string concatenation, `trim()`, `slice(start, end)` and
`StringBuilder`. Slice offsets count UTF-8 bytes. A negative start, reversed
range or end past the byte length stops the program with exit code 101.

```ts
function main() {
    let name = StringBuilder.new();
    name.append("worker-");
    name.appendInt(7);
    const saved = name.toString();
    name.clear();
    println(saved);  // worker-7
}
```

Use a local builder and pass it to a function as `mut buf: StringBuilder`.
On the 32-bit targets, copying or returning a builder or reassigning a
borrowed builder produces `E0501`. Return `buf.toString()` to keep the
text after the function returns. The snapshot keeps its contents when
you reuse the builder. On RISC-V 64, assigning a local builder to another
variable moves its contents and leaves the source empty. For a
long-running process, test the actual loop and its memory use. A string
that escapes a loop can retain storage until the program exits.

The five 32-bit targets support full 64-bit `i64`/`u64` values, `os.sleepMs(ms)`,
and full-width 64-bit `os.nowMs()` Unix timestamps (milliseconds since 1970 on
every target: `clock_gettime64` on 32-bit Linux with 32-bit `clock_gettime`
fallback on x86/ARM32, and `GetSystemTimeAsFileTime` on Windows).

## Files on 32-bit and RISC-V targets

Linux x86, ARM32, RISC-V 32 and RISC-V 64 and Windows x86 and ARM32
support `fs.exists`, `fs.isFile`, `fs.isDir`, `fs.fileSize`, `fs.writeFile`,
`fs.rename`, `fs.remove`, `fs.mkdir`, `fs.rmdir`, `os.pid` and `os.chdir`.
Here is how to report the size of a file in the current directory.

```ts
import * as fs from "fs";

function main() {
    switch (fs.fileSize("notes.txt")) {
        case ok(bytes): { println(bytes); }
        case err(code): { println(code); }
    }
}
```

The path predicates return false if the lookup fails. Use `fileSize` when
you need the error code. All 32-bit and RISC-V targets return the full signed
64-bit size (on 32-bit Windows, sizes of 2^63 or larger return `err(534)`,
`ERROR_ARITHMETIC_OVERFLOW`).
The 32-bit Windows targets use the system ANSI code page for paths.

`writeFile` returns the number of bytes written up to the first NUL.
It can leave a partial file on failure. Use `writeBytes` for binary data.
The [runtime tests](../../../tests/cli/file_results.py) cover a short write,
a missing path and a file larger than 4 GiB.

## Windows file sharing

When a worker publishes a counter or configuration file, write a temporary
file, close it, then replace the destination. A reader with an open handle
can finish reading the previous version. The next open sees the replacement.

On Windows, `fs.readBytes` permits other handles to read or rename the file.
The same applies to `fs.readFile` and `fs.fileSize` on Windows x64 and ARM64.
These reads still conflict with a writer that has the file open for in-place
updates. Always check the read result. Separate calls to `fs.fileSize` and
`fs.readBytes` can observe different versions.

## File I/O on x86_64

For incremental binary I/O, use persistent handles:
`fs.openRead(path)`, `fs.openWrite(path)` (create/truncate),
`fs.openAppend(path)`, `fs.read(fd, buf, offset, count)`,
`fs.write(fd, buf, offset, count)` and `fs.close(fd)`. The full compiler
supports these six built-in `fs` handle functions on `x86_64`, `obj`, and
`freebsd-x86_64`; the standalone self-hosted compiler also supports them on
Linux `x86_64`. Other targets report `E0501`. These return a nonnegative
handle/count or negative errno. Read/write advance the file position;
`offset` indexes the byte buffer. Reads need mutable storage.
Invalid ranges return `-22`, and valid empty ranges perform no I/O.
Close each handle once, including on error paths.

The [streaming module](../../../std/io/README.md) supplies buffered
`Reader`/`Writer` helpers, `readExact`, `writeAll` and `copy`, using
caller-owned buffers and `Result` errors. Import its source by relative
path. The [copy example](../../../examples/scripts/stream_copy.lm) moves
large files with 16 KiB of reusable storage. While both the full compiler
(on `x86_64`, `obj`, and `freebsd-x86_64`) and the standalone self-hosted
compiler (on Linux `x86_64`) support the six built-in `fs` handle functions,
the buffered helpers in `std/io/stream.lm` currently require the full
compiler.

`readFile` accepts regular files up to 65,280 bytes. Text uses Luma's
NUL-terminated string representation. For larger files or embedded zero bytes,
pass a pre-sized `Vec<u8>` or mutable byte array to `readBytes` and check
the returned count. `readBytes` reads up to the buffer length and returns a
negative value on failure. `writeBytes` clamps the requested length to the
available bytes.

On Linux, `writeFile`, `writeBytes` and `writeExec` overwrite a same-sized
regular file in place. They still write all requested bytes and preserve the
inode. A different size replaces the old contents, including for empty output.
The operations are buffered and non-atomic: readers may see a partial update.
Check the result before using the file. A successful write does not guarantee
that the data has reached permanent storage.

## Errors
| Code | When |
| :--- | :--- |
| `E0305` | The imported file cannot be read. The message shows the resolved path. |
| `E0306` | The imported file has no function with that name, or the function is not `export function` (`defined at:` points to it). |
| `E0202` | An imported name clashes with a function or another import in the same file. |
| `E0002` | A top-level statement in an imported file, or a malformed `import`. |

Compile errors and runtime errors name the file they happen in, e.g. `error: integer overflow at lib/math.lm:5:18`, or with `--release`, `... in function 'grow' (defined at lib/math.lm:3)`.
