#!/usr/bin/env python3
"""Build a Luma compiler with Luma, verify two generations, then install locally."""
import argparse
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
HOSTS = {"linux-x86_64": (0, "x86_64"), "linux-arm64": (1, "linux-arm64"),
         "macos-arm64": (6, "macos-arm64"), "macos-x86_64": (7, "macos-x86_64")}


def local_host():
    system = {"darwin": "macos", "linux": "linux"}.get(sys.platform, sys.platform)
    arch = {"aarch64": "arm64", "amd64": "x86_64"}.get(platform.machine().lower(), platform.machine().lower())
    return f"{system}-{arch}"


def legacy_source(src, dest):
    """The 0.10.12 release predates Vec.zeroed and has a 131072-token arena."""
    shutil.copytree(src, dest)
    config = dest / "host_target.lm"
    # The legacy compiler passes at most six words. Use the fixed-arena
    # driver for the bridge since the tiered path passes up to nine words.
    host = config.read_text()
    helpers, marker, _ = host.partition("function hostLoadTier(")
    if not marker or "export function hostDefaultTarget(" not in helpers:
        raise SystemExit("Unrecognized host layout for 0.10.12")
    config.write_text('''import * as fs from "fs";
import { runDriverWithArenas } from "./entry/driver.lm";

''' + helpers[helpers.index("export function hostDefaultTarget("):] + '''export function hostRun() {
    let ir = Vec<i64>.new();
    let mem = Vec<u8>.new();
    let out = Vec<u8>.new();
    for (let i = 0; i < 67108864; i += 1) { ir.push(0); }
    for (let i = 0; i < 167772160; i += 1) { mem.push(0); out.push(0); }
    runDriverWithArenas(ir, mem, out);
}
''')
    # Only this disposable seed needs to fit the legacy parser. It only
    # emits x86-64. Stages 2 and 3 compile the unmodified full source set.
    driver = dest / "entry/driver.lm"
    before, start, rest = driver.read_text().partition("export function parseDriverCli64(")
    _, end, fixed = rest.partition("export function runDriverWithArenas(")
    if not start or not end:
        raise SystemExit("Unrecognized driver layout for 0.10.12")
    text, modules = re.subn(r'^import .* from "../backend/(?:arm32|arm64|riscv)/codegen.lm";\n'
                            r'|^import .* from "../backend/arm32/win_arm32.lm";\n',
                            "", before + end + fixed, flags=re.M)
    text, calls = re.subn(r"codegen(?:A64|A32|WA32|Riscv)\(ir, mem(?:, release)?\);", "os.exit(1);", text)
    if (modules, calls) != (3, 4):
        raise SystemExit("Unrecognized backend list for 0.10.12")
    # The bridge only builds stage 1. Keep project scaffolding and help
    # text out of the 0.10.12 token arena, retaining input protection.
    for start, end in (("function writeStrToBuf(", "function parseTomlTarget("),
                       ("function printHelp(", "function resetCompilerState("),
                       ("export function runCliFastPath(", "export function runDriverWithArenas(")):
        before, marker, rest = text.partition(start)
        _, after, rest = rest.partition(end)
        if not marker or not after:
            raise SystemExit(f"Unrecognized legacy driver section {start}")
        text = before + end + rest
    text = text.replace("    runCliFastPath();", "")
    # The legacy token arena also needs the 32-bit and boot-sector emitters
    # omitted. These share a source file with the 64-bit emitter.
    x86 = dest / "backend/x86_64/codegen.lm"
    body, marker, _ = x86.read_text().partition("function x32CallHelper(")
    text, calls = re.subn(r"codegen(?:X32|MBR)\(ir, mem\);", "os.exit(1);", text)
    if not marker or calls != 2 or "codegenX64, codegenX32, codegenMBR" not in text:
        raise SystemExit("Unrecognized x86 backend layout for 0.10.12")
    # The release inliner produces OP_IDX_CONST, which only directIndex
    # can lower. Skip that producer together with its consumer.
    x86.write_text(body)
    (dest / "common/inline.lm").write_text("""
export function inlineConstants(ir: i64[]) {}
export function OP_IDX_CONST(): i64 { return 90; }
""")
    # Skip optional instruction patterns in the bridge. The ordinary lowering
    # still checks every arithmetic operation and array access. Keep the
    # signatures from the sources so changes to the calling convention
    # apply to the seed as well.
    for filename, first in (("opt_arrays.lm", "fixedIndex"), ("opt.lm", "repeatedStep")):
        path = x86.with_name(filename)
        body, marker, rest = path.read_text().partition(f"export function {first}(")
        if not marker:
            raise SystemExit(f"Unrecognized optimizer layout in {filename}")
        patterns = marker + rest
        for match in re.finditer(r"^export function (\w+)\([^\n]+?\)(: (?:bool|i64))? \{", patterns, re.M):
            name, result = match.groups()
            if name == "localImmediate":
                body += match.group() + patterns[match.end():].split("\n}", 1)[0] + "\n}\n"
            elif result:
                fallback = "false" if result == ": bool" else "0"
                body += match.group() + " return " + fallback + "; }\n"
            elif name == "markPositiveLoop":
                body += match.group() + "}\n"
            else:
                raise SystemExit(f"Unknown seed optimization {name}")
        path.write_text(body)
    # The bridge needs the file table to resolve imports. Only the trap
    # location formatter exceeds the seed's six argument words.
    locations = dest / "common/locations.lm"
    loader, marker, _ = locations.read_text().partition("function checkedOp(")
    if not marker or "export function importedModule(" not in loader:
        raise SystemExit("Unrecognized location helper layout for 0.10.12")
    locations.write_text(loader + """
export function locate(ir: i64[], token: i64) {}
export function prepareLocations(ir: i64[], mem: u8[], release: bool) {}
""")
    # The first seed can also use ordinary string allocation in loops.
    x86.with_name("text_scope.lm").write_text("""
export function reusableText(ir: i64[], p: i64, end: i64): bool { return false; }
export function textCursor(ir: i64[], mem: u8[], slots: i64, rewind: bool) {}
""")
    # The bridge only builds the compiler core. Its frontend rejects
    # stream calls and inline assembly, so it needs no stream emitter.
    x86.with_name("streams.lm").write_text(
        "export function emitStream(ir: i64[], mem: u8[], op: i64) {}\n"
        "export function emitReplace(ir: i64[], mem: u8[]) {}\n")
    formats = dest / "backend/formats/emitters.lm"
    elf, marker, _ = formats.read_text().partition("function emitELF32(")
    if not marker or "function emitELF64(" not in elf:
        raise SystemExit("Unrecognized binary format layout for 0.10.12")
    formats.write_text(elf.replace("function emitELF64(", "export function emitBinaryFormat("))
    # The compiler sources use none of these extensions. Keep their
    # entry points so an accidental use fails explicitly in the bridge.
    frontend = dest / "frontend/frontend.lm"
    code = frontend.read_text()
    for name in ("parseStream", "parseInlineBytes", "popVector", "cloneVector",
                 "parseMatchArm", "matchArmType", "pipelineCall",
                 "registerTemplate", "typeArguments", "specialize", "functionType",
                 "namedValue", "callValue", "captureList",
                 "parseLambda", "functionalCall", "parseLibrary", "parseSocket", "parseSync",
                 "mapMethod", "inferArguments", "specializeRecord", "specializeFunction",
                 "vectorBuiltin", "chainedValue", "parseNumeric", "parseIntegerResult",
                 "scanEnum", "enumLiteral", "enumCase", "recordLiteral", "resultCase", "unwrapResult"):
        code, count = re.subn(
            rf"^(function {name}\([^\n]+\): i64 \{{)\n.*?^\}}",
            r'\1\n    compilerLimit(ir, "unsupported in legacy seed"); return TY_VOID();\n}',
            code, flags=re.M | re.S,
        )
        if count != 1:
            raise SystemExit(f"Unrecognized legacy frontend function {name}")
    frontend.write_text(code)
    driver.write_text(text.replace("codegenX64, codegenX32, codegenMBR", "codegenX64"))


def without_editor(config):
    """Drop Linux x86-64 editor imports and dispatch from a host configuration."""
    text, count = re.subn(r"^.*runEditor.*\n", "", config, flags=re.M)
    if count != 2:
        raise SystemExit("Unrecognized editor host configuration")
    return text


def supports_editor(seed, work):
    """Older seeds can build the compiler core without the editor commands."""
    source = work / "editor-probe.lm"
    source.write_text('import * as fs from "fs"; function main() { '
                      'let b: u8[1] = [0]; fs.read(0, b, 0, 1); fs.replaceBytes("unused", b, 0); unsafe { asm(".byte 0x90"); } }')
    return subprocess.run([seed, "check", source], cwd=work, timeout=10,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def bootstrap(seed, output, host):
    native = local_host()
    runner = []
    if host != native:
        if native == "linux-x86_64" and host == "linux-arm64":
            runner = ["qemu-aarch64"]
        elif native == "macos-arm64" and host == "macos-x86_64":
            runner = ["arch", "-x86_64"]
        else:
            raise SystemExit(f"Cannot run {host} on {native}")
    tid, target = HOSTS[host]
    version = (ROOT / "VERSION").read_text().strip()
    seed_version = subprocess.check_output([seed, "-V"], timeout=10, text=True).strip()
    print(f"Seed {seed_version}", flush=True)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".bootstrap-") as scratch:
        work = Path(scratch).resolve()
        src = work / "src"
        shutil.copytree(ROOT / "compiler_selfhost/src", src)
        config = src / "host_target.lm"
        text = config.read_text()
        # Other functions return zero on success, including the check command.
        for name, old, value in (("hostDefaultTarget", "0", str(tid)),
                                 ("hostTargetName", '"linux-x86_64"', f'"{host}"')):
            pattern = rf'(export function {name}\(\): \w+\s*\{{\s*return ){re.escape(old)};'
            text, count = re.subn(pattern, rf'\g<1>{value};', text)
            if count != 1:
                raise SystemExit(f"Expected one {name} definition in {config}")
        if host != "linux-x86_64":
            text = without_editor(text)
        config.write_text(text)
        first = src
        if seed_version.startswith("luma 0.10.12 (") and "native self-hosted" not in seed_version:
            if host != "linux-x86_64":
                raise SystemExit("The legacy bootstrap is supported on Linux x86-64")
            first = work / "legacy"
            legacy_source(src, first)

        def build(compiler, stage, sources, prefix):
            binary = work / stage
            start = time.perf_counter()
            subprocess.run([*prefix, compiler, "build", "--release", "--single-core", "--target",
                            target, "main.lm", "-o", binary], cwd=sources, check=True, timeout=90)
            print(f"{stage} built in {(time.perf_counter() - start) * 1000:.1f} ms", flush=True)
            return binary

        # The compact 0.10.12 bridge only builds the stage 1 compiler core.
        if first != src:
            seed = build(seed, "bridge", first, [])
        # Earlier self-hosted seeds do not support descriptor I/O or
        # inline assembly. They can compile the compiler core first.
        stage1 = src
        if first != src or (host == "linux-x86_64" and not supports_editor(seed, work)):
            stage1 = work / "core"
            shutil.copytree(src, stage1)
            (stage1 / "host_target.lm").write_text(without_editor(text))
        one = build(seed, "stage1", stage1, [])
        two = build(one, "stage2", src, runner)
        three = build(two, "stage3", src, runner)
        if two.read_bytes() != three.read_bytes():
            raise SystemExit("Stage 2 and stage 3 differ. Previous compiler preserved.")
        actual = subprocess.check_output([*runner, three, "-V"], cwd=work, timeout=10, text=True).strip()
        if actual != f"luma {version} ({host}, native self-hosted)":
            raise SystemExit(f"Unexpected bootstrap version or host: {actual}")
        hello = work / "hello"
        example = ROOT / "examples/scripts/hello.lm"
        subprocess.run([*runner, three, "check", example], cwd=work, check=True, timeout=30)
        subprocess.run([*runner, three, "build", "--release", example,
                        "-o", hello], cwd=work, check=True, timeout=30)
        if subprocess.check_output([*runner, hello], cwd=work, timeout=10) != b"Hello from Luma!\nAnswer = 42\n":
            raise SystemExit("Stage 3 compiled an incorrect hello program")
        os.replace(three, output)
        print(f"Verified byte-identical stages 2 and 3 for {host}. Installed {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--host", choices=HOSTS, default=local_host())
    args = parser.parse_args()
    if args.host not in HOSTS:
        parser.error(f"Unsupported bootstrap host {args.host}")
    bootstrap(args.seed.resolve(), args.output.absolute(), args.host)
