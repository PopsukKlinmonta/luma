"""Check ARM64 bootstrap TCP listeners using only ephemeral loopback ports."""

import argparse
import errno
import platform
import socket
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


def check_error_paths(image, darwin):
    def syscall(number):
        reg = 16 if darwin else 8
        words = [0xD2800000 | (number << 5) | reg, 0xD4001001 if darwin else 0xD4000001]
        if darwin:
            words.append(0xDA803400)  # cneg x0, x0, cs
        seq = struct.pack(f"<{len(words)}I", *words)
        start = image.index(seq)
        return start, start + len(seq)

    def failure(number):
        _, end = syscall(number)
        cmp_zero, branch = struct.unpack_from("<II", image, end)
        assert cmp_zero == 0xF100001F and branch & 0xFF00001F == 0x5400000B, number
        return end + 4 + ((branch >> 5) & 0x7FFFF) * 4  # forward b.lt

    close, after = syscall(399 if darwin else 57)
    assert failure(97 if darwin else 198) == after + 4  # no fd to close
    assert failure(104 if darwin else 200) == failure(106 if darwin else 201) == close - 8
    assert struct.unpack_from("<II", image, close - 8) == (0xAA0003F4, 0xAA1303E0)  # save errno, pass fd
    assert struct.unpack_from("<I", image, after)[0] == 0xAA1403E0  # restore errno


def test(compiler, runner, root):
    source = root / "listen.lm"
    binary = root / "listen"
    native = "macos-arm64" if sys.platform == "darwin" else "linux-arm64"

    def build(target, body, reject=False):
        source.write_text('import * as net from "net";\nfunction main() {\n' + body + "\n}\n")
        binary.unlink(missing_ok=True)
        result = subprocess.run([compiler, "build", "--target", target, source, "-o", binary],
                                cwd=root, capture_output=True, timeout=10)
        if reject:
            assert result.returncode and b"E0401" in result.stdout and not binary.exists(), result
        else:
            assert result.returncode == 0, result

    def run():
        return list(map(int, subprocess.check_output([*runner, binary], cwd=root, timeout=5).splitlines()))

    with socket.socket() as occupied:
        occupied.bind(("127.0.0.1", 0))
        occupied.listen(1)
        port = occupied.getsockname()[1]
        # A successful socket before and after the failures must reuse the same fd.
        build(native, f'''
    const ip = "127.0.0.1";
    const first = net.tcpListen(ip, 0);
    println(first);
    println(net.close(first));
    for (let i = 0; i < 8; i = i + 1) {{
        println(net.tcpListen(ip, {port}));
    }}
    const last = net.tcpListen(ip, 0);
    println(last);
    println(net.close(last));''')
        values = run()
        assert values[0] >= 0 and values == [values[0], 0] + [-errno.EADDRINUSE] * 8 + [values[0], 0], values

        if native == "linux-arm64":
            # Linux routes all of 127/8 to lo. The same port is free on 127.0.0.2.
            build(native, f'''const fd = net.tcpListen("127.0.0.2", {port});
    println(fd);
    println(net.close(fd));''')
            fd, rc = run()
            assert fd >= 0 and rc == 0, (fd, rc)

    invalid = ("", "127.0.0", "127..0.1", "127.0.0.256", "127.0.0.0001", "127.0.0.1x", "127.0.0.1.")
    build(native, "\n".join(f'println(net.tcpListen("{ip}", 0));' for ip in invalid))
    assert run() == [-errno.EINVAL] * len(invalid)

    # Out-of-range ports (> 65535 or negative) must fail with -EINVAL without truncating (#426).
    build(native, '''
    println(net.tcpListen("127.0.0.1", 65536));
    println(net.tcpListen("127.0.0.1", 113747));
    println(net.tcpListen("127.0.0.1", 0 - 1));
    const ok = net.tcpListen("127.0.0.1", 0);
    println(ok);
    println(net.close(ok));''')
    vals = run()
    assert len(vals) == 5 and vals[:3] == [-errno.EINVAL] * 3 and vals[3] >= 0 and vals[4] == 0, vals

    for args in ("0, 1", '"127.0.0.1"', '"127.0.0.1", "0"', '"127.0.0.1", 0, 0'):
        build(native, f'println(net.tcpListen({args}));', reject=True)

    # The single-port form binds INADDR_ANY. Only inspect its generated code.
    # Also verify the upper-bit port range check (lsr x10, x1, #16; cbz x10, +12; mov x0, #-22; ret)
    # is present on both linux-arm64 and macos-arm64 (#426).
    port_check = struct.pack("<4I", 0xD350FC2A, 0xB400006A, 0x928002A0, 0xD65F03C0)
    for target in ("linux-arm64", "macos-arm64"):
        build(target, "println(net.tcpListen(0));")
        img = binary.read_bytes()
        check_error_paths(img, target == "macos-arm64")
        assert port_check in img, f"missing upper-bit port check for {target}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    emulate = sys.platform == "linux" and platform.machine() not in ("aarch64", "arm64")
    parser.add_argument("--qemu", default="qemu-aarch64" if emulate else None)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        test(args.compiler.resolve(), [args.qemu] if args.qemu else [], Path(tmp))
    print("selfhost ARM64 listener checks passed")
