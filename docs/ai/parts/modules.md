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

## Rules
- Functions are private to their file. Mark a function `export function` to let other files import it.
- `import { a, b as c } from "path";` makes `a` and `c` callable in the importing file only. Imports are not re-exported.
- Paths are relative to the importing file's directory (`"./x"`, `"../x"`, `"lib/x"`), or absolute (`"/opt/lib/x.lm"`). `.lm` is added when missing.
- Each file is loaded once, however many files import it and by whichever path. Import cycles are allowed.
- Two files may each have a private function with the same name. In one file, a function and an imported name must not clash (`E0202`); use `as` to rename.
- Only the main file may have top-level statements (its implicit `main`). An imported file holds imports, functions and directives.
- `main` is always taken from the main file.
- Directives in any file (`@singleCore`, `@luma("x.y.z")`, ...) apply to the whole program.
- `from` is only special inside an import; it stays a normal name elsewhere. `import` is a keyword.

## Built-in modules and namespace imports
Namespace imports work for built-in `"math"`, `"fs"`, `"os"`, `"net"` and `"uefi"` (and `"std/..."` / `"luma/..."` aliases) as well as local modules:
```ts
import * as math from "math";
import * as fs from "fs";
import * as os from "os";
import * as net from "net";
// or named imports:
import { readFile, writeFile, exists, remove, readLine } from "fs";
import { tcpListen, tcpAccept, tcpConnect, send, recv, close, udpBind, udpSendTo, udpRecv } from "net";
```
- `"math"` provides `sqrt(x)` and `abs(x)` for `f32` or `f64` on x86_64, ARM64 and RISC-V 64. The return type matches the argument. A negative square root produces NaN. Cast integers explicitly. Named imports and the `std/math` and `luma/math` aliases work.
- `"fs"` (zero libc across hosted targets): `readFile(path): Result<str, i64>`, `writeFile(path, data): Result<i64, i64>`, `readBytes(path, buf: u8[]): i64`, `writeBytes(path, buf: readonly u8[], len: i64): i64`, `writeExec(path, buf: readonly u8[], len: i64): i64` (0755 mode on POSIX), `exists(path): bool`, `remove(path): Result<i64, i64>`, `readLine(): str?` (reads one line from stdin stripping CR/LF, returns `null` on EOF), `mkdir(path): Result<i64, i64>`, `rmdir(path): Result<i64, i64>`, `isDir(path): bool`, `isFile(path): bool`, `fileSize(path): Result<i64, i64>`, `rename(from, to): Result<i64, i64>`, `listDir(path): Vec<str>`.
- `"os"` (zero libc across hosted targets): `argc(): i64`, `arg(i: i64): str?`, `argStr(i: i64): str` (returns `""` if out of range), `env(name: str): str?`, `nowMs(): i64`, `exit(code: i64): void`, `pid(): i64`, `sleepMs(ms: i64): void`, `cwd(): str`, `chdir(path: str): Result<i64, i64>`, `exec(cmd: str): i64`, `execOutput(cmd: str): Result<str, i64>`.
- `"net"` (zero libc on Linux x86_64/ARM64, macOS ARM64/x86_64, Windows x86_64 WinSock2): `tcpListen(port)` / `tcpListen(ip, port)` -> `i64`, `tcpAccept(srvFd)` -> `i64`, `tcpConnect(ip, port)` -> `i64`, `send(fd, data: str)` -> `i64`, `recv(fd, maxBytes)` -> `str`, `close(fd)` -> `i64`, `udpBind(port)` / `udpBind(ip, port)` -> `i64`, `udpSendTo(fd, ip, port, msg)` -> `i64`, `udpRecv(fd, maxBytes)` -> `str`.

## Errors
| Code | When |
| :--- | :--- |
| `E0305` | The imported file cannot be read. The message shows the resolved path. |
| `E0306` | The imported file has no function with that name, or the function is not `export function` (`defined at:` points to it). |
| `E0202` | An imported name clashes with a function or another import in the same file. |
| `E0002` | A top-level statement in an imported file, or a malformed `import`. |

Compile errors and runtime errors name the file they happen in, e.g. `error: integer overflow at lib/math.lm:5:18`, or with `--release`, `... in function 'grow' (defined at lib/math.lm:3)`.
