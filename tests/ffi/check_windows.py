"""Check Windows imports and diagnostics on a Linux build host without Wine."""

from pathlib import Path
import struct
import subprocess
import sys
import tempfile


def imports(data):
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    opt = pe + 24
    directory, size = struct.unpack_from("<II", data, opt + 120)
    iat, iat_size = struct.unpack_from("<II", data, opt + 208)
    section = opt + 240 + 2 * 40
    vsize, base, raw_size, offset = struct.unpack_from("<IIII", data, section + 8)
    reloc = struct.unpack_from("<I", data, section + 40 + 12)[0]
    assert base == iat and vsize <= raw_size and base + vsize <= reloc
    alignment = struct.unpack_from("<I", data, opt + 32)[0]
    assert reloc == base + (vsize + alignment - 1) // alignment * alignment

    def pos(rva):
        assert base <= rva < base + vsize
        return offset + rva - base

    def string(rva):
        start = pos(rva)
        return data[start:data.index(b"\0", start)].decode("ascii")

    names = {}
    for desc in range(directory, directory + size - 20, 20):
        lookup, _, _, dll, thunk = struct.unpack_from("<IIIII", data, pos(desc))
        functions = names.setdefault(string(dll), [])
        while True:
            assert iat <= thunk < iat + iat_size
            name = struct.unpack_from("<Q", data, pos(thunk))[0]
            assert name == struct.unpack_from("<Q", data, pos(lookup))[0]
            if not name:
                break
            functions.append(string(name + 2))
            lookup += 8
            thunk += 8
    end = pos(directory + size - 20)
    assert data[end:end + 20] == bytes(20)
    return names


def main():
    luma = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "test.lm"
        exe = src.with_suffix(".exe")

        def build(path):
            subprocess.run([luma, "build", "--target", "windows-x86_64", path, "-o", exe],
                           check=True, stdout=subprocess.DEVNULL, timeout=15)
            return imports(exe.read_bytes())

        api = build(Path(__file__).resolve().parents[2] / "examples/scripts/windows_api.lm")
        assert "GetProcessId" in api["kernel32.dll"]
        names = build(Path(__file__).with_name("windows.lm"))
        assert set(names) == {"kernel32.dll", "msvcrt.dll"}
        assert names["kernel32.dll"].count("GetCurrentProcessId") == 1
        assert "MultiByteToWideChar" in names["kernel32.dll"]
        assert "lstrlenW" in names["kernel32.dll"]
        assert names["msvcrt.dll"] == ["ldexp", "abs"]

        project = Path(tmp) / "demo"
        subprocess.run([luma, "new", "demo"], check=True, cwd=tmp,
                       stdout=subprocess.DEVNULL, timeout=15)
        (project / "src/main.lm").write_text('@target("windows-x86_64")\nprintln(42);\n')
        subprocess.run([luma, "build"], check=True, cwd=project,
                       stdout=subprocess.DEVNULL, timeout=15)
        assert (project / "build/debug/demo-windows-x86_64.exe").read_bytes().startswith(b"MZ")

        symbols = [f"ApiFunction_{i}" for i in range(160)]
        declarations = [f'extern "sample.dll" function {name}(): void;' for name in symbols]
        calls = [f"{name}();" for name in symbols]
        src.write_text("\n".join([*declarations, "function main() { unsafe {", *calls, "} }"]))
        assert build(src)["sample.dll"] == symbols

        cases = [
            ('extern "kernel32.dll" function Sleep(ms: u32);', "Sleep(0);", "E0101"),
            ('extern "../sample.dll" function f();', "", "invalid extern library name"),
            ('extern "sample.dll" function f(x: i64[]);', "", "scalar arguments"),
            ('extern "sample.dll" function f(' + ", ".join(f"x{i}: i32" for i in range(17))
             + ");", "", "16 scalar arguments"),
        ]
        for declaration, body, expected in cases:
            src.write_text(f"{declaration}\nfunction main() {{ {body} }}\n")
            result = subprocess.run([luma, "check", "--target", "windows-x86_64", src],
                                    capture_output=True, text=True, timeout=15)
            assert result.returncode == 1 and expected in result.stderr, result

        src.write_text('@target("windows-x86_64")\nextern "sample.dll" function f();\n')
        result = subprocess.run([luma, "check", "--target", "linux-arm64", src],
                                capture_output=True, text=True, timeout=15)
        assert result.returncode == 1 and "requires windows-x86_64" in result.stderr, result

        src.write_text('extern "C" function MissingDllName();\n'
                       'function main() { unsafe { MissingDllName(); } }\n')
        result = subprocess.run([luma, "build", "--target", "windows-x86_64", src, "-o", exe],
                                capture_output=True, text=True, timeout=15)
        assert result.returncode == 1 and "MissingDllName" in result.stderr, result


if __name__ == "__main__":
    main()
