#!/usr/bin/env python3
"""Run the bench20 memory, file and persistent socket workloads on Linux.

Use --only Luma,Luma-Selfhost,C,Rust for a subset. One full warmup precedes
randomized rounds. Compilation is recorded separately for the churn source.
Linux wait4 peak RSS includes pre-exec pages and reports the largest child,
not the sum of workers or the macOS physical footprint. Tiny RSS differences
near the launcher's floor are inconclusive. See linux_io_memory.md.
"""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import random
import select
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time

import bench_io_net as io
import bench_memory_all as mem

HERE = Path(__file__).resolve().parent
DATA = b"A" * io.IO_SIZE
CHURN = f"{mem.EXPECTED_CHURN_TOTAL}\n{mem.EXPECTED_CHURN_LAST}\n".encode()
MODES = {'io': ('read', 'write'), 'net': ('tcp', 'http'), 'memory': ('min', 'churn')}
SOURCES = {'io': io.IO_SOURCES, 'net': io.NET_SOURCES}

# Darwin and Linux differ in open flags, libc module, and sockaddr_in layout.
LINUX_PATCHES = {
    ('Zig', 'io'): [
        ('0x601', hex(os.O_WRONLY | os.O_CREAT | os.O_TRUNC)),
    ],
    ('LuaJIT', 'io'): [
        ('0x601', hex(os.O_WRONLY | os.O_CREAT | os.O_TRUNC)),
    ],
    ('Zig', 'net'): [
        ('0xFFFF, 4,', '1, 2,'),
        ('sa[0] = 16; sa[1] = 2', 'sa[0] = 2; sa[1] = 0'),
        ('_ = bind(srv, &sa, 16);', 'if (bind(srv, &sa, 16) != 0) return 1;'),
    ],
    ('LuaJIT', 'net'): [
        ('0xFFFF, 4,', '1, 2,'),
        ('sa[0] = 16; sa[1] = 2', 'sa[0] = 2; sa[1] = 0'),
        ('C.bind(srv, sa, 16)', 'assert(C.bind(srv, sa, 16) == 0)'),
    ],
    ('Swift', 'io'): [
        ('import Darwin', 'import Glibc'),
    ],
    ('Swift', 'net'): [
        ('import Darwin', 'import Glibc'),
        ('sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)', ''),
        ('SOCK_STREAM, 0', 'Int32(SOCK_STREAM.rawValue), 0'),
        ('fd, IPPROTO_TCP,', 'fd, Int32(IPPROTO_TCP),'),
        ('withUnsafePointer(to: &sa)', 'let bound = withUnsafePointer(to: &sa)'),
        ('listen(srv, 128)', 'if bound != 0 || listen(srv, 128) != 0 { exit(1) }'),
    ],
}


@contextmanager
def process(command, cwd):
    # Keep the compiler's children and any benchmark servers inside this group.
    with subprocess.Popen(command, cwd=cwd, start_new_session=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
        try:
            yield child
        finally:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            if child.poll() is None:
                child.wait()


def run(cmd, cwd, timeout=120):
    with process(cmd, cwd) as p:
        out, err = p.communicate(timeout=timeout)
        if p.returncode:
            diagnostics = (out + err).decode(errors='replace').strip()
            raise RuntimeError(f"{Path(cmd[0]).name} exited {p.returncode}: "
                               f"{diagnostics[:600]}")
        return out, err


def measure(cmd, root, phase, expected=None, cwd=None):
    out, err = run([root / 'rss', *cmd], cwd or root)
    if expected is not None and out != expected:
        raise ValueError(f"{phase} got {out[:100]!r}, expected {expected!r}")
    _, ms, rss = err.splitlines()[-1].split()
    return {phase + '_ms': float(ms), phase + '_rss_kib': int(rss)}


def apply_patches(src, patches, label):
    for old, new in patches:
        if old not in src:
            raise ValueError(f"{label} Linux patch failed: missing {old!r}")
        src = src.replace(old, new)
    return src


def linux_source(name, kind):
    if kind in ('min', 'churn'):
        return mem.SOURCES['Luma' if name == 'Luma-Selfhost' else name][kind + '_src']
    src = SOURCES[kind]['Python3' if name == 'Python' else name]
    patches = LINUX_PATCHES.get((name, kind))
    if patches:
        src = apply_patches(src, patches, f"{name}/{kind}")
    return src


def prepare(name, kind, root, args, row):
    spec = mem.SOURCES[name]
    work = root / name / kind
    work.mkdir(parents=True)
    stem = {'io': 'IoBench', 'net': 'NetBench', 'min': 'MinApp', 'churn': 'ChurnApp'}[kind]
    src = work / (stem + Path(spec['min_file']).suffix)
    binary = work / 'app'
    if name == 'Blood':
        src = work / 'main.blood'
        package = {'io': 'io_bench', 'net': 'net_bench'}.get(kind, stem.lower())
        (work / 'package.blood').write_text(
            f'Package {{\n name: "{package}"\n version: "0.1.0"\n entry: "{package}.main"\n}}\n')
    src.write_text(linux_source(name, kind))

    def printable(cmd):
        return [s.replace(str(root), '$WORK').replace(str(mem.ROOT), '$ROOT') for s in cmd]

    if not spec['compiled']:
        command = spec['run'](str(src))
        if name == 'Deno' and kind in ('io', 'net'):
            command[2:2] = (['--allow-read=.', '--allow-write=.'] if kind == 'io'
                            else ['--allow-net=127.0.0.1'])
        row['commands'][kind] = printable(command)
        return command

    cmd = spec['build'](str(src), str(binary), str(work))
    if name in ('Luma', 'Luma-Selfhost'):
        compiler = args.luma if name == 'Luma' else args.selfhost
        cmd = [str(compiler), 'build', '--release', str(src), '-o', str(binary)]
        if name == 'Luma':
            cmd.insert(3, '--single-core')
    elif name in ('C', 'C++'):
        cmd[0] = args.cc if name == 'C' else args.cxx
        if platform.machine() == 'x86_64':
            cmd[cmd.index('-mcpu=native')] = '-march=native'
    elif name == 'Blood':
        cmd[0] = 'blood'
    elif name == 'OCaml' and kind in ('io', 'net'):
        cmd[1:1] = ['-I', '+unix', 'unix.cmxa']
    elif name == 'Nim':
        cmd.insert(2, f'--nimcache:{work}/nc')
    elif name == 'Swift' and kind in ('io', 'net'):
        cmd[1:2] = ['-O', '-whole-module-optimization']
    row['commands'][kind] = printable(cmd)
    if kind == 'churn':
        row['compiler'] = measure(cmd, root, 'build', cwd=work)
        artifact = src.with_suffix('.class') if name == 'Java' else binary
        row['compiler']['bin_bytes'] = artifact.stat().st_size
    else:
        run(cmd, work)
    return ['java', '-cp', str(work), stem] if name == 'Java' else [str(binary)]


def tool_info(name, args):
    spec = mem.SOURCES[name]
    default = spec['build']('src', 'out', '.')[0] if spec['compiled'] else spec['run']('src')[0]
    tool = {'Luma': str(args.luma), 'Luma-Selfhost': str(args.selfhost), 'Blood': 'blood',
            'C': args.cc, 'C++': args.cxx}.get(name, default)
    if not shutil.which(tool):
        return None
    flags = {'Go': ['version'], 'Zig': ['version'], 'Luma': ['-V'], 'Luma-Selfhost': ['-V'],
             'Perl': ['-e', 'print $^V'], 'Tcl': [], 'OCaml': ['-version'],
             'Lua': ['-v'], 'LuaJIT': ['-v']}.get(name, ['--version'])
    with process([tool, *flags], None) as p:
        out, err = p.communicate(
            input=b'puts [info patchlevel]\n' if name == 'Tcl' else b'',
            timeout=10,
        )
    text = (out or err).decode(errors='replace').strip()
    return text.splitlines()[0] if text and not p.returncode else 'unknown version'


def readline(p):
    if not select.select([p.stdout], [], [], 15)[0]:
        raise TimeoutError('waiting for benchmark output')
    line = p.stdout.readline()
    if not line:
        err = p.communicate(timeout=3)[1]
        raise RuntimeError(f"early exit {p.returncode} {err[:200]!r}")
    return line.strip()


def exchange(cmd, root, mode, args):
    network = mode in ('tcp', 'http')
    if network:
        port = str(io.free_port())
        params = [port, str(args.requests), mode]
    else:
        params = [mode, str(args.files)]
        if mode == 'write':
            (root / 'out.dat').unlink(missing_ok=True)
    with process(cmd + params, root) as p:
        if readline(p) != b'ready':
            raise ValueError('missing ready message')
        if network:
            output, _ = run([root / 'client', *params], root, timeout=30)
            dt = float(output)
        else:
            start = time.perf_counter_ns()
            p.stdin.write(b'go\n')
            p.stdin.flush()
            total = readline(p)
            dt = (time.perf_counter_ns() - start) / 1e6
            expected = args.files * (len(DATA) + (3 * DATA[0] if mode == 'read' else 0))
            if total != str(expected).encode():
                raise ValueError(f"checksum {total!r}, expected {expected}")
        if p.wait(timeout=5) != 0:
            raise RuntimeError(f"server exited {p.returncode} {p.stderr.read()[:200]!r}")
    if mode == 'write' and (root / 'out.dat').read_bytes() != DATA:
        raise ValueError('incorrect final file')
    result = {mode + '_ms': dt}
    if network:
        result[mode + '_rps'] = args.requests * 1000 / dt
    return result


def sample(kind, cmd, root, args):
    if kind in ('min', 'churn'):
        return measure(cmd, root, kind, CHURN if kind == 'churn' else b'hello_42\n')
    return exchange(cmd, root, kind, args)


def benchmark(root, args, report):
    if 'memory' in args.suites:
        run([args.cc, '-O2', str(HERE / 'linux_rss.c'), '-o', 'rss'], root)
    if 'io' in args.suites:
        (root / 'in.dat').write_bytes(DATA)
    if 'net' in args.suites:
        (root / 'client.c').write_text(io.C_CLIENT_SRC)
        run([args.cc, '-O3', 'client.c', '-o', 'client'], root)
    tasks = {}
    rng = random.Random(args.seed)
    for name in args.only:
        row = report['results'][name] = {'samples': {}, 'errors': {}, 'skipped': {}, 'commands': {}}
        try:
            row['version'] = tool_info(name, args)
        except (OSError, subprocess.TimeoutExpired) as error:
            row['version'] = None
            row['errors']['version'] = str(error).replace(str(root), '$WORK')
            print(f'  {name} version: {error}', flush=True)
            continue
        if row['version'] is None:
            row['skipped']['all'] = 'toolchain unavailable'
            print(f'Skipping {name} (toolchain unavailable)', flush=True)
            continue
        print(f'Preparing {name}', flush=True)
        for kind in args.suites:
            if kind in SOURCES and not SOURCES[kind].get('Python3' if name == 'Python' else name):
                row['skipped'][kind] = 'no source in bench20'
                continue
            try:
                modes = MODES[kind]
                if kind == 'memory':
                    for mode in modes:
                        tasks[name, mode] = prepare(name, mode, root, args, row)
                else:
                    cmd = prepare(name, kind, root, args, row)
                    for mode in modes:
                        tasks[name, mode] = cmd
            except (RuntimeError, OSError, subprocess.TimeoutExpired, ValueError) as error:
                row['errors'][kind] = str(error).replace(str(root), '$WORK')
                print(f'  {kind}: {error}', flush=True)
    for i in range(args.rounds + 1):
        print(f'Round {i} of {args.rounds} (0 is warmup)', flush=True)
        order = list(tasks)
        rng.shuffle(order)
        for name, kind in order:
            row = report['results'][name]
            try:
                values = sample(kind, tasks[name, kind], root, args)
                if i > 0:
                    for key, value in values.items():
                        row['samples'].setdefault(key, []).append(value)
            except (RuntimeError, OSError, subprocess.TimeoutExpired, ValueError) as error:
                row['errors'][kind] = str(error).replace(str(root), '$WORK')
                print(f'  {name} {kind}: {error}', flush=True)
                del tasks[name, kind]
    for name, row in report['results'].items():
        row['median'] = {k: statistics.median(samples) for k, samples in row['samples'].items()
                         if len(samples) == args.rounds}
        if 'churn_ms' not in row['median']:
            row.pop('compiler', None)
        print(name, {k: round(v, 3) for k, v in sorted(row['median'].items())})


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--rounds', type=int, default=5)
    p.add_argument('--seed', type=int, default=91827)
    p.add_argument('--files', type=int, default=io.IO_COUNT)
    p.add_argument('--requests', type=int, default=io.NET_COUNT)
    p.add_argument('--json', '--output', type=Path, required=True)
    p.add_argument('--only', default=','.join(mem.SOURCES))
    p.add_argument('--suites', default='memory,io,net')
    p.add_argument('--luma', type=Path, default=mem.ROOT / 'build/luma')
    p.add_argument('--selfhost', type=Path, default=mem.ROOT / 'build/luma-selfhost')
    p.add_argument('--cc', default='gcc')
    p.add_argument('--cxx', default='g++')
    args = p.parse_args()
    args.luma, args.selfhost = args.luma.resolve(), args.selfhost.resolve()
    args.suites = args.suites.split(',')
    args.only = ['Python' if n == 'Python3' else n for n in args.only.split(',')]
    if sys.platform != 'linux' or min(args.rounds, args.files, args.requests) < 1:
        p.error('requires Linux and positive sample counts')
    if set(args.only) - mem.SOURCES.keys() or set(args.suites) - MODES.keys():
        p.error('unknown language or suite')
    if len(set(args.only)) != len(args.only) or len(set(args.suites)) != len(args.suites):
        p.error('duplicate language or suite')
    if args.json.exists():
        p.error('choose a new output file')
    report = dict(system=platform.system(), arch=platform.machine(), kernel=platform.release(),
                  affinity=sorted(os.sched_getaffinity(0)), page_bytes=os.sysconf('SC_PAGE_SIZE'),
                  args={k: v for k, v in vars(args).items() if not isinstance(v, Path)}, results={})
    if (mem.ROOT / '.git').exists() and shutil.which('git'):
        report['revision'] = subprocess.check_output(['git', 'rev-parse', 'HEAD'],
                                                     cwd=mem.ROOT, text=True).strip()
    with tempfile.TemporaryDirectory(prefix='luma-io-') as tmp:
        benchmark(Path(tmp), args, report)
    args.json.parent.mkdir(parents=True, exist_ok=True)
    with args.json.open('x') as f:
        json.dump(report, f, indent=2, default=str)
        f.write('\n')
    rows = report['results'].values()
    return int(any(r['errors'] for r in rows) or not any(r['median'] for r in rows))


if __name__ == '__main__':
    raise SystemExit(main())
