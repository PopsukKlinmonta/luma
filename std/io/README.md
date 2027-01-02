# Streaming byte I/O

Use persistent file handles to process files incrementally. Both the full
compiler and the standalone self-hosted compiler support the six built-in
`fs` handle functions (`fs.openRead`, `fs.openWrite`, `fs.openAppend`,
`fs.read`, `fs.write`, `fs.close`) for **Linux x86_64**; other targets
report `E0501`. The buffered helpers in [stream.lm](stream.lm) currently
require the full compiler (the self-hosted compiler rejects `stream.lm`
helper calls such as `Reader.read` with `E0401`).

The built-in `fs` operations need no package or native library. Import
[stream.lm](stream.lm) by its relative path for buffered readers/writers,
`readExact`, `writeAll` and `copy`. This module is source in the repository,
not an installed `"io"` package.

## Copy a large file

From the repository root:

```sh
./build/luma examples/scripts/stream_copy.lm input.bin output.bin
```

The [example](../../examples/scripts/stream_copy.lm) uses a reusable 16 KiB
array, preserves every byte (including NUL), and closes both files on
success or failure. Source and destination must be different files:
opening the destination truncates it, including when it aliases the source
through a symlink or hard link.

## Persistent handles

```ts
import * as fs from "fs";
```

| Operation | Result |
| --- | --- |
| `fs.openRead(path: str): i64` | Open an existing file for reading. |
| `fs.openWrite(path: str): i64` | Create or truncate a file for writing. |
| `fs.openAppend(path: str): i64` | Create or open for writing; each write appends. |
| `fs.read(fd: i64, data: u8[], offset: i64, count: i64): i64` | Read up to `count` bytes into the buffer starting at `offset`. |
| `fs.write(fd: i64, data: readonly u8[], offset: i64, count: i64): i64` | Write up to `count` bytes from the buffer starting at `offset`. |
| `fs.close(fd: i64): i64` | Release a handle; zero means success. |

Open returns a nonnegative descriptor or negative Linux errno. New files
use mode `0644`, subject to the process umask. Descriptors are close-on-exec.
Read/write advance the file position and return a byte count or negative
errno. A short read or write is valid. Only a zero read with a nonzero
requested count indicates EOF. Interrupted open/read/write calls retry
`EINTR`; nonblocking `EAGAIN` is returned to the caller without spinning.

Buffers must be named byte arrays, slices or pre-sized `Vec<u8>` variables.
Reading requires mutable storage and does not change a vector's length.
`offset` is a **buffer index**, not a file offset. Negative or out-of-range
ranges return `-22` (`EINVAL`) before I/O. Valid empty ranges return zero
without checking the descriptor. No trailing NUL is added.

Close every successfully opened descriptor once, even after an I/O error.
Do not retry `close` after an error: Linux may already have released the
descriptor. Closing does not flush a `Writer`'s application buffer or
guarantee durable storage. Standard descriptors and pipes can also be
used; normal Linux signal behavior, including `SIGPIPE`, applies.

## Buffered helpers

These helpers return `Result<i64, i64>` with **positive** errno on failure,
so callers can propagate errors with `?`.

| Helper | Behavior |
| --- | --- |
| `readExact(fd, data: u8[], count)` | Fill the first `count` bytes; premature EOF is `err(61)` (`ENODATA`). |
| `writeAll(fd, data: readonly u8[], count)` | Write the first `count` bytes, handling short writes. |
| `writeAllFrom(fd, data: readonly u8[], offset, count)` | Write `count` bytes starting at `offset`, handling short writes. |
| `copy(input, output, buffer: u8[])` | Copy until EOF on blocking descriptors with bounded storage; return total bytes copied. |
| `reader(fd)` | Create a `Reader` with an empty buffer position. |
| `Reader.read(buffer: u8[], output: u8[])` | Refill if needed, then return up to one buffered chunk. |
| `writer(fd)` | Create a `Writer` with zero pending bytes (`used == 0`, `accepted == 0`). |
| `Writer.write(buffer: u8[], data: readonly u8[])` | Accept all of `data`, flushing when more space is needed; records `accepted` on error. |
| `Writer.writeRange(buffer: u8[], data: readonly u8[], offset, count)` | Accept `count` bytes starting at `offset`; records `accepted` on error. |
| `Writer.flush(buffer: u8[])` | Drain pending bytes and return the number written. |

Keep the same nonempty scratch buffer with each reader/writer, separate
from the input/output arrays. Do not copy active reader/writer state,
modify its fields or perform other I/O on the descriptor while buffered
bytes remain. These objects borrow handles: they neither close nor flush
automatically. Flush a writer explicitly and check its result before
closing the descriptor, including after the final short chunk.

For example, from a source file at the repository root:

```ts
import { reader } from "./std/io/stream.lm";

function countBytes(fd: i64): Result<i64, i64> {
    let input = reader(fd);
    let scratch: u8[4096] = [0; 4096];
    let chunk: u8[64] = [0; 64];
    let total = 0;
    while (true) {
        const n = input.read(scratch, chunk)?;
        if (n == 0) { return ok(total); }
        // Only chunk[0..n] contains bytes from this read.
        total += n;
    }
}
```

An error may follow partial progress: `readExact` may fill a prefix and
`writeAll`/`writeAllFrom`/`copy` may have written a prefix. None of these
operations rolls back prior I/O. A zero-progress write becomes `err(5)`
(`EIO`) rather than an infinite loop. An empty copy/scratch buffer is
`err(22)`; an empty reader destination returns `ok(0)` without reading.

### Continuing after `EAGAIN` on nonblocking descriptors

- **`Writer.write` / `Writer.writeRange` / `Writer.flush`**: A failed
  `Writer.flush` retains only the unwritten suffix in `buffer[0..w.used]`,
  so retrying `flush` after the descriptor becomes writable does not
  duplicate bytes. A failed `Writer.write` or `Writer.writeRange` records
  the prefix length already accepted from the slice in `w.accepted`. After
  `EAGAIN` (11), drain pending bytes with `w.flush(scratch)` first, then
  continue from `sent + w.accepted` with `w.writeRange` (or call `flush`
  first and pass at most `scratch.len() - w.used` bytes per call):

```ts
import { writer } from "./std/io/stream.lm";

function writeNonblocking(fd: i64, data: readonly u8[]): Result<i64, i64> {
    let scratch: u8[4096] = [0; 4096];
    let w = writer(fd);
    let sent = 0;
    while (sent < data.len()) {
        switch (w.writeRange(scratch, data, sent, data.len() - sent)) {
            case ok(n): { sent += n; }
            case err(code): {
                sent += w.accepted;
                if (code != 11) { return err(code); }
                // Wait until fd is writable, then flush buffered bytes.
                while (w.used > 0) {
                    switch (w.flush(scratch)) {
                        case ok(_): {}
                        case err(fc): {
                            if (fc != 11) { return err(fc); }
                            // Wait until fd is writable again.
                        }
                    }
                }
            }
        }
    }
    while (w.used > 0) {
        switch (w.flush(scratch)) {
            case ok(_): {}
            case err(fc): {
                if (fc != 11) { return err(fc); }
                // Wait until fd is writable again.
            }
        }
    }
    return ok(sent);
}
```

- **`writeAll` / `writeAllFrom`**: `writeAll` and `writeAllFrom` return
  only the error code on failure, not the number of bytes written before the
  error. For nonblocking descriptors, call `fs.write(fd, data, offset, count)`
  directly — it already accepts a starting `offset` and returns the exact
  byte count written — or use `Writer` above. Use `writeAllFrom` when you
  already know the starting offset in `data`.
- **`copy`**: `copy` is intended for blocking descriptors and cannot be
  continued after an error because it does not report how many bytes were
  written before failure.

The [tests](../../tests/fs/streams.py) exercise debug and release builds,
binary data, short reads, nonblocking partial writes and flush retries,
error paths, descriptor flags and a 64 MiB copy under a 32 MiB address-space
limit. Run them with:

```sh
python3 -B tests/fs/streams.py ./build/luma
```
