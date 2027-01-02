#!/usr/bin/env python3
"""Run paired, verified Linux comparisons. See linux/README.md for coverage."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import resource
import shlex
import shutil
import statistics
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'bench'))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import bench_stdlib_20langs as std
import verify_stdlib as vs
from linux import ports

SRC = Path(__file__).resolve().parent / 'linux'
FIXTURES = vs.make_gzip_fixtures()
FIXTURE_DIGESTS = vs.fixture_digests(FIXTURES)
DATA = FIXTURES['phrase']
# Public RFC 7748 vector, followed by SHA-256 of each final ciphertext + tag
# checked independently with Node and OpenSSL using production.lm's counters.
PUBLIC = bytes.fromhex('8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a')
SEALED = {
    'aes_gcm': 'cfc7318ab2b39bfcd0edec418ccb4c1507b0bf5de902826d4360b6fdf04901b1',
    'chacha': '5b84b412a95c52640111a64dbf8be188f793c36e133267bdc92312516a9d69ea',
}
STANDARD = dict(vs.STANDARD_EXPECTED)
PRODUCTION = {
    'gz_enc': '', 'gz_dec': '', 'crc32': zlib.crc32(DATA) * 4096,
    'aes_gcm': '', 'chacha': '', 'x25519': '', 'sha384': hashlib.sha384(DATA).hexdigest(),
}
EXTRA_GZIP_KEYS = ('gz_text_enc', 'gz_text_dec', 'gz_rand_enc', 'gz_rand_dec')
WYRAND = {'Luma', 'GCC', 'Clang', 'Rust', 'Go', 'Java', 'Zig', 'G++', 'Nim', 'Swift'}
IMPLEMENTATIONS = (
    'Luma', 'GCC', 'Clang', 'G++', 'Rust', 'Go', 'Java', 'Node', 'Bun', 'Deno',
    'Python', 'Ruby', 'Perl', 'PHP', 'Zig', 'OCaml', 'Lua', 'LuaJIT', 'Nim',
    'Blood', 'Swift',
)
NATIVE_IMPLS = ('GCC', 'Clang', 'G++', 'Rust', 'Nim', 'LuaJIT', 'Swift')


def run(cmd, cwd):
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors='replace', timeout=120)
    if p.returncode:
        raise RuntimeError(f'exit {p.returncode} {p.stderr[-480:]}')
    return p.stdout


def checked_times(output, expected, *, content_checksums=None, require_content_checksums=False):
    return vs.checked_times(
        output,
        expected,
        content_checksums=content_checksums,
        require_content_checksums=require_content_checksums,
    )


def _setup_fixtures(work):
    paths = {}
    for label, content in FIXTURES.items():
        path = work / f'fixture_{label}.bin'
        path.write_bytes(content)
        got = hashlib.sha256(path.read_bytes()).hexdigest()
        if got != FIXTURE_DIGESTS[label]:
            raise RuntimeError(f'fixture {label} hash mismatch: {got} != {FIXTURE_DIGESTS[label]}')
        paths[label] = path
    return paths


def sample(name, suite, cmd, work, sizes, fixture_paths=None):
    # Fresh output directories prevent a failed write reusing another sample's bytes.
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        folder = Path(tmp)
        if suite == 'production' and fixture_paths:
            for label, src_path in fixture_paths.items():
                os.symlink(src_path, folder / f'fixture_{label}.bin')
        output = run(cmd, folder)
        if suite == 'stdlib':
            expected = dict(STANDARD)
            if name not in WYRAND:
                expected['rand'] = None
            values = checked_times(
                output,
                expected,
                content_checksums=vs.STDLIB_CONTENT_CHECKSUMS,
                require_content_checksums=True,
            )
            if name not in WYRAND:
                del values['rand']
            return values

        expected = dict(PRODUCTION)
        if name in ('Go', 'Luma', 'Bun'):
            del expected['chacha']
        if name in ('Node', 'Bun', 'Deno'):
            del expected['x25519']
        if name == 'Python':
            expected = {k: expected[k] for k in ('gz_enc', 'gz_dec', 'crc32', 'sha384')}
        if name == 'Luma-ChaCha':
            expected = {'chacha': ''}
        if name != 'Luma-ChaCha':
            for k in EXTRA_GZIP_KEYS:
                expected[k] = ''

        values = checked_times(output, expected)
        if 'gz_enc' in values:
            encoded = (folder / 'encoded.gz').read_bytes()
            if gzip.decompress(encoded) != DATA or (folder / 'decoded').read_bytes() != DATA:
                raise ValueError('gzip output mismatch')
            sizes[name] = len(encoded)
        for short_label, fix_label in (('text', 'text'), ('rand', 'random')):
            if f'gz_{short_label}_enc' in values:
                encoded_f = (folder / f'encoded_{short_label}.gz').read_bytes()
                if gzip.decompress(encoded_f) != FIXTURES[fix_label] or (folder / f'decoded_{short_label}').read_bytes() != FIXTURES[fix_label]:
                    raise ValueError(f'gzip {fix_label} output mismatch')
                sizes[f'{name}:{fix_label}'] = len(encoded_f)
        if 'x25519' in values and (folder / 'x25519').read_bytes() != PUBLIC:
            raise ValueError('X25519 output mismatch')
        for case, digest in SEALED.items():
            if case in values:
                sealed = (folder / case).read_bytes()
                if len(sealed) != len(DATA) + 16 or hashlib.sha256(sealed).hexdigest() != digest:
                    raise ValueError(f'{case} ciphertext/tag mismatch')
        return values


def _probe_version(exe, name):
    flag = {'Go': 'version', 'Luma': '-V', 'Zig': 'version', 'OCaml': '-version',
            'Java': '-version', 'Lua': '-v', 'LuaJIT': '-v'}.get(name, '--version')
    try:
        p = subprocess.run([exe, flag], capture_output=True, text=True, errors='replace', timeout=15)
        lines = (p.stdout + '\n' + p.stderr).strip().splitlines()
        return lines[0].strip() if lines and lines[0].strip() else 'unknown'
    except (OSError, subprocess.SubprocessError):
        return 'unknown'


def prepare(args, work, report):
    jobs = {}
    suites = ['stdlib', 'production'] if args.suite == 'both' else [args.suite]

    def register(name, suite, cmd, builds=()):
        if suite not in suites or (args.only and name.split('-')[0] not in args.only):
            return
        key = name + '/' + suite
        try:
            for command in builds:
                report['builds'].append(shlex.join(command))
                run(command, work)
            if not shutil.which(cmd[0]):
                raise FileNotFoundError(cmd[0])
            jobs[name, suite] = cmd
        except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
            report['failures'][key] = str(error)

    def write(filename, source):
        (work / filename).write_text(source)
        return str(work / filename)

    def binary(name):
        return str(work / name)

    def native(name, builds):
        cmd = [binary(name)]
        register(name, suites[0], cmd + [suites[0]], builds)
        if len(suites) == 2:
            if (name, suites[0]) in jobs:
                register(name, suites[1], cmd + [suites[1]])
            elif (name + '/' + suites[0]) in report['failures']:
                report['failures'][name + '/' + suites[1]] = report['failures'][name + '/' + suites[0]]

    luma = [str(args.luma.resolve()), 'build', '--release', '--single-core']
    register('Luma', 'stdlib', [binary('standard')],
             [[*luma, write('standard.lm', std.LUMA_SRC), '-o', binary('standard')]])
    register('Luma', 'production', [binary('production')],
             [[*luma, str(SRC / 'production.lm'), '-o', binary('production')]])
    # Run ChaCha separately so a failure cannot hide unrelated measurements.
    if ('Luma', 'production') in jobs:
        register('Luma-ChaCha', 'production', [binary('production'), 'chacha'])

    for name, exe in [('Luma', str(args.luma.resolve())), ('GCC', 'gcc'), ('Clang', 'clang'), ('G++', 'g++'),
                      ('Rust', 'rustc'), ('Go', 'go'), ('Java', 'java'), ('Node', 'node'),
                      ('Bun', 'bun'), ('Deno', 'deno'), ('Python', sys.executable),
                      ('Ruby', 'ruby'), ('Perl', 'perl'), ('PHP', 'php'), ('Zig', 'zig'),
                      ('OCaml', 'ocamlopt'), ('Lua', 'lua'), ('LuaJIT', 'luajit'),
                      ('Nim', 'nim'), ('Blood', 'blood'), ('Swift', 'swiftc')]:
        if args.only and name not in args.only:
            continue
        if not shutil.which(exe):
            continue
        report['versions'][name] = _probe_version(exe, name)

    native_for_suites = NATIVE_IMPLS if 'stdlib' in suites else ('GCC', 'Clang', 'G++', 'Rust')
    selected_native = [n for n in native_for_suites if not args.only or n in args.only]
    if selected_native:
        try:
            def pkg(flag):
                return run(['pkg-config', flag, 'libcrypto', 'zlib'], work).strip()

            flags = shlex.split(pkg('--cflags'))
            libs = shlex.split(pkg('--libs'))
            libdirs = [s for s in libs if s.startswith('-L')]
            report['versions']['OpenSSL, zlib'] = pkg('--modversion').splitlines()
            libcrypto = run(['pkg-config', '--variable=libdir', 'libcrypto'], work).strip()
            register('LuaJIT', 'stdlib', ['luajit', write('jit.lua', ports.luajit(
                std.LUAJIT_SRC, str(Path(libcrypto) / 'libcrypto.so')))])
            register('Swift', 'stdlib', [binary('swift-std')],
                     [['swiftc', '-O', '-whole-module-optimization', *flags,
                       '-import-objc-header', str(SRC / 'swift.h'),
                       write('standard.swift', ports.swift(std.SWIFT_SRC)),
                       *libdirs, '-lcrypto', '-o', binary('swift-std')]])
            register('Nim', 'stdlib', [binary('nim-std')],
                     [['nim', 'c', '-d:release', '--opt:speed', '--passC:-march=native',
                       '--passC:' + ' '.join(flags), '--passL:' + ' '.join(libs),
                       '--nimcache:cache', '-o:nim-std', write('standard.nim', ports.nim(std.NIM_SRC))]])
            c = str(SRC / 'driver.c')
            source = str(SRC / 'libraries.c')
            for name, cc in [('GCC', 'gcc'), ('Clang', 'clang')]:
                native(name, [[cc, '-O3', '-march=native', *flags, c, source, *libs, '-o', binary(name)]])
            native('G++', [
                ['gcc', '-O3', '-march=native', *flags, '-c', source, '-o', 'bindings.o'],
                ['g++', '-O3', '-march=native', '-std=c++20', '-x', 'c++', c,
                 '-x', 'none', 'bindings.o', *libs, '-o', binary('G++')],
            ])
            native('Rust', [
                ['gcc', '-O3', '-march=native', *flags, '-c', source, '-o', 'libraries.o'],
                ['rustc', '--edition=2021', '-C', 'opt-level=3', '-C', 'target-cpu=native',
                 '-C', 'lto=fat', '-C', 'link-arg=libraries.o', *libdirs,
                 '-C', 'link-arg=-lcrypto', '-C', 'link-arg=-lz',
                 str(SRC / 'driver.rs'), '-o', binary('Rust')],
            ])
        except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
            report['failures']['native build dependencies'] = str(error)
            for name in selected_native:
                impl_suites = suites if name in ('GCC', 'Clang', 'G++', 'Rust') else [s for s in suites if s == 'stdlib']
                for suite in impl_suites:
                    report['failures'].setdefault(f'{name}/{suite}', str(error))

    for suite, src in [('stdlib', write('standard.go', std.GO_SRC)),
                       ('production', str(SRC / 'production.go'))]:
        exe = binary('go-' + suite)
        register('Go', suite, [exe], [['go', 'build', '-o', exe, src]])

    js = write('standard.mjs', std.JS_SRC)
    for name, command in [('Node', ['node']), ('Bun', ['bun']), ('Deno', ['deno', 'run', '--cached-only'])]:
        register(name, 'stdlib', command + [js])
        permissions = ['--allow-write=.', '--allow-read=.'] if name == 'Deno' else []
        register(name, 'production', command + permissions + [str(SRC / 'production.mjs')])
    register('Python', 'production', [sys.executable, str(SRC / 'production.py')])
    for name, command, ext, source in [
        ('Python', [sys.executable], 'py', std.PYTHON_SRC),
        ('PHP', ['php'], 'php', std.PHP_SRC),
        ('Ruby', ['ruby', '--yjit'], 'rb', std.RUBY_SRC),
        ('Perl', ['perl'], 'pl', std.PERL_SRC),
        ('Lua', ['lua'], 'lua', ports.lua(std.LUA_SRC)),
    ]:
        register(name, 'stdlib', command + [write('standard.' + ext, source)])
    register('Java', 'stdlib', ['java', '-cp', str(work), 'BenchStdlib'],
             [['javac', write('BenchStdlib.java', std.JAVA_SRC)]])
    register('OCaml', 'stdlib', [binary('ocaml')],
             [['ocamlopt', '-O3', write('ocaml_clock.c', std.OCAML_CLOCK_C),
               write('standard.ml', std.OCAML_SRC), '-o', binary('ocaml')]])
    register('Zig', 'stdlib', [binary('zig-test')],
             [['zig', 'build-exe', '-OReleaseFast', '-mcpu=native', '-lc',
               write('standard.zig', ports.zig(std.ZIG_SRC)), '-femit-bin=' + binary('zig-test')]])
    if not args.only or 'Blood' in args.only:
        write('package.blood', 'Package {\n    name: "bench_stdlib"\n    version: "0.1.0"\n'
              '    entry: "bench_stdlib.main"\n}\n')
        write('main.blood', std.BLOOD_SRC)
        register('Blood', 'stdlib', [binary('blood-std')],
                 [['blood', 'build', '--release', '--opt', '3', '--lto', 'full', '-o', binary('blood-std')]])
    if args.only:
        for req in args.only:
            has_job = any(name.split('-')[0] == req for name, _ in jobs)
            has_failure = any(key.startswith(req + '/') or key.startswith(req + '-') for key in report['failures'])
            if not has_job and not has_failure:
                report['failures'][f'{req}/{args.suite}'] = f'{req} has no {args.suite} benchmark'
    return jobs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--json', type=Path, required=True, help='New results file')
    parser.add_argument('--luma', type=Path, default=ROOT / 'build/luma')
    parser.add_argument('--suite', choices=['stdlib', 'production', 'both'], default='both')
    parser.add_argument('--rounds', type=int, default=5)
    parser.add_argument('--only', nargs='+', choices=IMPLEMENTATIONS, help='Select implementations by name')
    args = parser.parse_args()
    if args.rounds < 1 or args.json.exists():
        parser.error('Use a new result file and a positive number of rounds')
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    cpuinfo = Path('/proc/cpuinfo')
    cpu_name = next((line.split(':', 1)[1].strip() for line in cpuinfo.read_text().splitlines()
                     if line.startswith(('model name', 'Hardware'))), platform.machine()) if cpuinfo.is_file() else platform.machine()
    affinity = sorted(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else []
    report = dict(system=platform.platform(), affinity=affinity,
                  cpu=cpu_name,
                  command=shlex.join(sys.argv), versions={}, builds=[], gzip_bytes={},
                  fixture_digests=dict(FIXTURE_DIGESTS), failures={},
                  samples_ms={'stdlib': {}, 'production': {}}, medians_ms={})
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        fixture_paths = _setup_fixtures(work)
        jobs = prepare(args, work, report)
        if not jobs:
            parser.error(f"No runnable jobs {report['failures']}")
        print('Prepared', ', '.join(f'{n}/{s}' for n, s in jobs), flush=True)
        names = list(jobs)
        random.Random(1337).shuffle(names)
        for i in range(args.rounds + 1):
            print('Warmup' if i == 0 else f'Round {i}', flush=True)
            for name, suite in names:
                key = name + '/' + suite
                if key in report['failures']:
                    continue
                try:
                    values = sample(name, suite, jobs[name, suite], work, report['gzip_bytes'], fixture_paths)
                except (RuntimeError, ValueError, OSError, EOFError, zlib.error, subprocess.TimeoutExpired) as error:
                    report['failures'][key] = str(error)
                    print(key, error, flush=True)
                    continue
                if i:
                    report['samples_ms'][suite].setdefault(name, []).append(values)
            names = names[1:] + names[:1]

    for suite, samples in report['samples_ms'].items():
        medians = report['medians_ms'][suite] = {}
        for name, rows in samples.items():
            if len(rows) != args.rounds:
                continue
            if name == 'Luma-ChaCha':
                name = 'Luma'
            result = medians.setdefault(name, {})
            result.update({key: statistics.median(row[key] for row in rows) for key in rows[0]})
        for name in sorted(medians):
            print(suite, name, {k: round(v, 3) for k, v in medians[name].items()})
    with args.json.open('x') as out:
        json.dump(report, out, indent=2)
        out.write('\n')
    if report['failures']:
        print('Incomplete comparisons', json.dumps(report['failures']))
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
