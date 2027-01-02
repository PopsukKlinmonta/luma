"""Persistent byte streams, bounded buffering, partial I/O and diagnostics."""
import fcntl
import os
from pathlib import Path
import resource
import select
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CC = str(Path(sys.argv[1]).resolve())
MODULE = ROOT / "std/io/stream.lm"


def build(source, output, release=False):
    flags = ["--release"] if release else []
    subprocess.run([CC, "build", *flags, str(source), "-o", str(output)],
                   check=True, stdout=subprocess.DEVNULL, timeout=20)


def limited_memory():
    resource.setrlimit(resource.RLIMIT_AS, (32 * 1024 * 1024,) * 2)


def line(proc):
    assert select.select([proc.stdout], [], [], 5)[0], "stream child stalled"
    return proc.stdout.readline()


def check_buffered_retry(tmp, release):
    read_fd, write_fd = os.pipe()
    os.set_blocking(write_fd, False)
    fcntl.fcntl(write_fd, fcntl.F_SETPIPE_SZ, 4096)
    capacity = fcntl.fcntl(write_fd, fcntl.F_GETPIPE_SZ)
    count = capacity * 2
    source = tmp / "retry.lm"
    source.write_text(f'''import * as fs from "fs";
import {{ writer }} from "{MODULE}";
function main() {{
    let buffer: u8[{count}] = [0; {count}];
    for (const i of 0..buffer.len()) {{ buffer[i] = (i % 251) as u8; }}
    let w = writer({write_fd});
    w.used = buffer.len();
    switch (w.flush(buffer)) {{
        case ok(n): {{ panic("expected partial write and EAGAIN"); }}
        case err(code): {{ assert(code == 11); }}
    }}
    assert(w.used == {capacity});
    for (const i of 0..w.used) {{ assert(buffer[i] == ((i + {capacity}) % 251) as u8); }}
    println("retry");
    let token: u8[1] = [0];
    assert(fs.read(0, token, 0, 1) == 1);
    switch (w.flush(buffer)) {{
        case ok(n): {{ assert(n == {capacity}); }}
        case err(code): {{ panic("retry failed"); }}
    }}
    assert(w.used == 0);
    assert(fs.close({write_fd}) == 0);
    println("done");
}}
''')
    exe = tmp / "retry"
    build(source, exe, release)
    try:
        with subprocess.Popen([exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              pass_fds=(write_fd,), bufsize=0) as proc:
            try:
                assert line(proc) == b"retry\n"
                first = os.read(read_fd, capacity)
                assert len(first) == capacity
                proc.stdin.write(b"!")
                assert line(proc) == b"done\n"
                second = os.read(read_fd, capacity)
                assert first + second == bytes(i % 251 for i in range(count))
                assert proc.wait(timeout=5) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
    finally:
        os.close(read_fd)
        os.close(write_fd)


def check_short_reads(tmp, release):
    source = tmp / "exact.lm"
    source.write_text(f'''import {{ readExact, writeAll }} from "{MODULE}";
function main() {{
    let data: u8[32769] = [0; 32769];
    switch (readExact(0, data, data.len())) {{
        case err(code): {{ panic("short read failed"); }}
        case ok(n): {{ assert(n == data.len()); }}
    }}
    switch (writeAll(1, data, data.len())) {{
        case err(code): {{ panic("writeAll failed"); }}
        case ok(n): {{ assert(n == data.len()); }}
    }}
}}
''')
    exe = tmp / "exact"
    build(source, exe, release)
    data = (bytes(range(256)) * 129)[:32769]
    # The input is larger than the pipe, so readExact must accumulate reads.
    result = subprocess.run([exe], input=data, capture_output=True, timeout=10, pipesize=4096)
    assert result.returncode == 0, result.stderr
    assert result.stdout == data


def check_writeall_short_write(tmp, release):
    """Verify writeAll and copy keep retrying after a partial write and return EAGAIN (#254)."""
    for mode in ("writeAll", "copy"):
        read_fd, write_fd = os.pipe()
        os.set_blocking(write_fd, False)
        fcntl.fcntl(write_fd, fcntl.F_SETPIPE_SZ, 4096)
        capacity = fcntl.fcntl(write_fd, fcntl.F_GETPIPE_SZ)
        count = capacity * 2
        src_file = tmp / f"short_{mode}.bin"
        payload = bytes((i * 37 + 11) & 255 for i in range(count))
        src_file.write_bytes(payload)
        source = tmp / f"short_{mode}.lm"
        if mode == "writeAll":
            source.write_text(f'''import {{ writeAll }} from "{MODULE}";
import * as os from "os";
function main() {{
    let data: u8[{count}] = [0; {count}];
    for (const i of 0..data.len()) {{ data[i] = ((i * 37 + 11) & 255) as u8; }}
    switch (writeAll({write_fd}, data, data.len())) {{
        case ok(n): {{ os.exit(0); }}
        case err(code): {{ os.exit(code); }}
    }}
}}
''')
        else:
            source.write_text(f'''import * as fs from "fs";
import {{ copy }} from "{MODULE}";
import * as os from "os";
function main() {{
    const fd = fs.openRead("{src_file}");
    assert(fd >= 0);
    let buf: u8[{count}] = [0; {count}];
    switch (copy(fd, {write_fd}, buf)) {{
        case ok(n): {{ fs.close(fd); os.exit(0); }}
        case err(code): {{ fs.close(fd); os.exit(code); }}
    }}
}}
''')
        exe = tmp / f"short_{mode}"
        build(source, exe, release)
        try:
            res = subprocess.run([exe], pass_fds=(write_fd,), capture_output=True, timeout=10)
            os.close(write_fd)
            write_fd = -1
            got = b"".join(iter(lambda: os.read(read_fd, 65536), b""))
            assert res.returncode == 11, (mode, res.returncode, len(got), res.stdout, res.stderr)
            assert len(got) == capacity and got == payload[:capacity], (mode, len(got), capacity)
        finally:
            os.close(read_fd)
            if write_fd >= 0:
                os.close(write_fd)


def check_descriptor(tmp):
    source = tmp / "descriptor.lm"
    source.write_text('''import * as fs from "fs";
function main() {
    const fd = fs.openRead("raw");
    assert(fd >= 0);
    println(fd);
    let token: u8[1] = [0];
    assert(fs.read(0, token, 0, 1) == 1);
    assert(fs.close(fd) == 0);
}
''')
    exe = tmp / "descriptor"
    build(source, exe)
    with subprocess.Popen([exe], cwd=tmp, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, bufsize=0) as proc:
        try:
            fd = int(line(proc))
            info = Path(f"/proc/{proc.pid}/fdinfo/{fd}").read_text()
            flags = int(info.split("flags:\t")[1].splitlines()[0], 8)
            assert flags & os.O_CLOEXEC
            proc.stdin.write(b"!")
            assert proc.wait(timeout=5) == 0
        finally:
            if proc.poll() is None:
                proc.kill()


def check_copy(tmp, release):
    exe = tmp / "copy"
    build(ROOT / "examples/scripts/stream_copy.lm", exe, release)
    src, dst = tmp / "large", tmp / "copied"
    block = bytes(range(256)) * 4096
    with src.open("wb") as out:
        for _ in range(64):
            out.write(block)
        out.write(b"\0tail\xff")
    result = subprocess.run([exe, src, dst], capture_output=True, timeout=20,
                            preexec_fn=limited_memory)
    assert result.returncode == 0, (result.stdout, result.stderr)
    assert src.stat().st_size == dst.stat().st_size
    with src.open("rb") as a, dst.open("rb") as b:
        while chunk := a.read(len(block)):
            assert chunk == b.read(len(chunk))
        assert b.read(1) == b""
    src.write_bytes(b"")
    subprocess.run([exe, src, dst], check=True, stdout=subprocess.DEVNULL, timeout=5)
    assert dst.read_bytes() == b""
    result = subprocess.run([exe, src, tmp / "missing-dir/out"], capture_output=True, timeout=5)
    assert result.returncode == 1 and b"open destination failed" in result.stdout
    src.write_bytes(b"data")
    result = subprocess.run([exe, src, src], capture_output=True, timeout=5)
    assert result.returncode == 2, (result.returncode, result.stdout, result.stderr)
    assert src.read_bytes() == b"data", "stream_copy clobbered source when src == dst"
    result = subprocess.run([exe, src, "/dev/full"], capture_output=True, timeout=5)
    assert result.returncode == 1 and b"copy failed: 28" in result.stdout


def check_diagnostics(tmp):
    source = tmp / "bad.lm"
    native = "native self-hosted" in subprocess.check_output([CC, "-V"], text=True, timeout=5)

    def reject(expected, *flags):
        result = subprocess.run([CC, "check", *flags, source], capture_output=True, text=True, timeout=5)
        # The self-hosted frontend currently reports compiler errors on stdout.
        errors = result.stdout + result.stderr if native else result.stderr
        assert result.returncode == 1 and expected in errors, (flags, result.returncode, errors)

    for body, expected in [
        ('const b: u8[2] = [0; 2]; fs.read(0, b, 0, 2);', "E0201"),
        ('const b = Vec<u8>.new(); fs.read(0, b, 0, 0);', "E0201"),
        ('let b: i64[2] = [0; 2]; fs.read(0, b, 0, 2);', "E0401"),
        ('let b: u8[2] = [0; 2]; fs.write(1, b, 0);', "E0303"),
        ('let b: u8[2] = [0; 2]; fs.read("bad", b, 0, 2);', "E0401"),
        ('fs.write(1, [1, 2], 0, 2);', "E0401"),
    ]:
        source.write_text('import * as fs from "fs"; function main() { ' + body + ' }')
        reject(expected)
    source.write_text('import * as fs from "fs"; '
                      'function f(b: readonly u8[]) { fs.read(0, b, 0, 1); }')
    reject("E0401")
    for call in ('fs.openRead("x")', 'fs.openWrite("x")', 'fs.openAppend("x")',
                 'fs.read(0, b, 0, 1)', 'fs.write(1, b, 0, 1)', 'fs.close(0)'):
        source.write_text('import * as fs from "fs"; function main() { let b: u8[1] = [0]; '
                          + call + '; }')
        for target in ("linux-arm64", "macos-x86_64", "windows-x86_64", "linux-kernel", "riscv64"):
            reject("E0501", "--target", target)


with tempfile.TemporaryDirectory(prefix="luma-streams-") as directory:
    tmp = Path(directory)
    for release in (False, True):
        exe = tmp / "streams"
        build(Path(__file__).with_suffix(".lm"), exe, release)
        # Reset append fixtures between debug and release.
        (tmp / "append").unlink(missing_ok=True)
        result = subprocess.run([exe], cwd=tmp, capture_output=True, timeout=10)
        assert result.returncode == 0, (result.stdout, result.stderr)
        assert result.stdout == b"streams ok\n"
        assert (tmp / "raw").read_bytes() == b"A\0B\n\xff"
        assert (tmp / "append").read_bytes() == b"\xffA\0B\n"
        assert (tmp / "buffered").read_bytes() == b"\xffA\0B\n" * 2
        assert (tmp / "vector").read_bytes() == b"A\0B\n\xff"
        assert (tmp / "grown").read_bytes() == b"A"
        assert (tmp / "truncate").read_bytes() == b""
        check_buffered_retry(tmp, release)
        check_short_reads(tmp, release)
        check_writeall_short_write(tmp, release)
        check_copy(tmp, release)
    check_descriptor(tmp)
    check_diagnostics(tmp)
print("PASS persistent streams, buffering, partial I/O, bounded copy and diagnostics")
