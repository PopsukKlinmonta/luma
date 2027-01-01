"""Exercise the assembly conditions used to build the ARM64 host compiler."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from x64_to_arm64 import Preprocessor, Translator


def expand(source, darwin=0, windows=0, arm64=0):
    pp = Preprocessor(".", "darwin" if darwin else "linux")
    pp.consts.update(HOST_DARWIN=darwin, HOST_WIN64=windows, HOST_ARM64=arm64)
    return pp._process_lines(source.splitlines(), "test.s")


class HostConditions(unittest.TestCase):
    def test_host_instructions_aligned_after_embedded_bytes(self):
        for host, text, data in (
            ("linux", ".text", ".section .rodata"),
            ("darwin", ".section __TEXT,__text,regular,pure_instructions", ".section __TEXT,__const"),
        ):
            with self.subTest(host=host):
                lines = [text, ".byte 0, 1, 2, 6, 7", data, ".byte 1", text, "resume:", "ret"]
                result = Translator(host, {}, {}).translate_lines(lines)
                self.assertIn(f"{text}\n    .p2align 2\nresume:", result)

    def test_statement_after_macro_invocation(self):
        source = r""".macro emit value
mov r8d, \value
call encode
.endm
1: emit 0; jmp done"""
        self.assertEqual([line.strip() for line in expand(source)],
                         ["1:", "mov r8d, 0", "call encode", "jmp done"])

    def test_x86_runtime_macros(self):
        source = r""".macro read_file is_mac
.if !\is_mac
mov r9d, r15d
.elseif \is_mac != 0
mov eax, 3
.endif
.endm
read_file 0
read_file 1"""
        self.assertEqual(expand(source), ["mov r9d, r15d", "mov eax, 3"])

    def test_package_selection(self):
        source = """.if (HOST_DARWIN == 0) && (HOST_WIN64 == 0) && (HOST_ARM64 == 0)
linux
.elseif HOST_DARWIN || HOST_WIN64 || HOST_ARM64
other
.endif"""
        self.assertEqual(expand(source), ["linux"])
        self.assertEqual(expand(source, darwin=1), ["other"])
        self.assertEqual(expand(source, windows=1), ["other"])
        self.assertEqual(expand(source, arm64=1), ["other"])

    def test_only_active_conditions_must_resolve(self):
        self.assertEqual(expand(".if 0\n.if UNKNOWN\n.endif\n.endif"), [])
        self.assertEqual(expand(".if 1\nok\n.elseif UNKNOWN\n.endif"), ["ok"])
        with self.assertRaisesRegex(ValueError, "test.s:1:.*UNKNOWN"):
            expand(".if UNKNOWN\n.endif")
        with self.assertRaisesRegex(ValueError, "test.s:2:.*UNKNOWN"):
            expand(".if 0\n.elseif UNKNOWN\n.endif")


if __name__ == "__main__":
    unittest.main()
