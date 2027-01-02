"""Release, native, LTO and profile-guided builds for matched comparisons."""
import os
from pathlib import Path
import random
import shlex
import shutil
import statistics
import subprocess


def c_compiler(value=None, name="CC"):
    """Split a C compiler command (e.g. 'gcc -O2' or 'ccache gcc') and verify it exists."""
    raw = os.environ.get("CC", "gcc") if value is None else value
    parts = shlex.split(raw, posix=(os.name != "nt"))
    if os.name == "nt":
        parts = [arg[1:-1] if len(arg) >= 2 and arg[0] == arg[-1] == '"' else arg for arg in parts]
    if not parts:
        raise SystemExit(f"{name} is empty")
    if shutil.which(parts[0]) is None:
        raise SystemExit(f"{name} compiler not found: {parts[0]!r} (from {name}={raw!r})")
    return parts


def _compiler_prefix(cmd):
    if len(cmd) >= 2 and cmd[1] == "build":
        return [cmd[0]]
    prefix = []
    for token in cmd:
        if token.startswith("-"):
            break
        prefix.append(token)
    return prefix or [cmd[0]]


def compiler_version(cmd, flag="--version"):
    """Return the first line of version output for a compiler command (skipping flags)."""
    return subprocess.check_output([*_compiler_prefix(cmd), flag], text=True).splitlines()[0]


def find_profdata(ext, cmd):
    """Find the llvm-profdata matching either rustc or a specific Clang compiler."""
    exe_suffix = ".exe" if os.name == "nt" else ""
    tool_name = "llvm-profdata" + exe_suffix
    prefix = _compiler_prefix(cmd)
    compiler = prefix[-1]

    if ext == "rs":
        try:
            sysroot = subprocess.check_output([compiler, "--print", "sysroot"], text=True).strip()
            info = subprocess.check_output([compiler, "-vV"], text=True)
            host = next((line.split(":", 1)[1].strip()
                         for line in info.splitlines() if line.startswith("host:")), "")
            if sysroot and host:
                candidate = Path(sysroot) / "lib" / "rustlib" / host / "bin" / tool_name
                if candidate.is_file():
                    return str(candidate)
        except (OSError, subprocess.CalledProcessError):
            pass
        return shutil.which("llvm-profdata")

    try:
        out = subprocess.check_output(
            [compiler, "--print-prog-name=llvm-profdata"], text=True
        ).strip()
        if out:
            if Path(out).is_file():
                return out
            resolved = shutil.which(out)
            if resolved:
                return resolved
    except (OSError, subprocess.CalledProcessError):
        pass

    compiler_path = shutil.which(compiler)
    if compiler_path:
        sibling = Path(compiler_path).resolve().parent / tool_name
        if sibling.is_file():
            return str(sibling)
        stem = Path(compiler_path).stem
        if stem.startswith("clang-"):
            versioned = shutil.which("llvm-profdata-" + stem.split("-", 1)[1])
            if versioned:
                return versioned

    return shutil.which("llvm-profdata")


def require_profdata(ext, cmd, label):
    tool = find_profdata(ext, cmd)
    if not tool:
        hint = "install rustup component llvm-tools or add llvm-profdata to PATH" if ext == "rs" else "add llvm-profdata to PATH"
        raise SystemExit(f"PGO requires llvm-profdata for {label} ({hint})")
    return tool


def profiles(args):
    compilers = {"c": c_compiler(os.environ.get("CC", "gcc"), "CC")}
    if args.clang:
        compilers["clang"] = c_compiler(args.clang, "--clang")
    rust = ["rustc", "-C", "opt-level=3"]
    if getattr(args, "pgo", False):
        require_profdata("rs", rust, "rustc")
        for label, cc in compilers.items():
            version = compiler_version(cc)
            if "clang" in version.lower():
                require_profdata("c", cc, f"{label} ({' '.join(cc)}: {version})")

    yield "lm", "lm", [str(args.luma.resolve()), "build", "--release", "--single-core"]
    for label, cc in compilers.items():
        yield "c", label, [*cc, "-O3"]
        if args.tuned:
            yield "c", label + "_native", [*cc, "-O3", "-march=native"]
            yield "c", label + "_lto", [*cc, "-O3", "-march=native", "-flto"]
    yield "rs", "rs", rust
    if args.tuned:
        native = rust + ["-C", "target-cpu=native"]
        yield "rs", "rs_native", native
        yield "rs", "rs_lto", native + ["-C", "lto=fat", "-C", "codegen-units=1"]


def compile_binary(cmd, src, path):
    subprocess.run([*cmd, str(src), "-o", str(path)], check=True, stdout=subprocess.DEVNULL)


def profile(cmd, source, binary, ext, version, train):
    """Train a native LTO build with the supplied workload on independent inputs."""
    directory = binary.with_name(binary.stem + "_profile")
    directory.mkdir()
    llvm = ext == "rs" or "clang" in version.lower()
    merged = directory / "merged.profdata"
    if ext == "rs":
        generate = ["-C", f"profile-generate={directory}"]
        use = ["-C", f"profile-use={merged}"]
    elif llvm:
        generate = [f"-fprofile-instr-generate={directory}/train-%p.profraw"]
        use = [f"-fprofile-instr-use={merged}", "-Werror=profile-instr-out-of-date"]
    else:
        generate = [f"-fprofile-generate={directory}"]
        use = [f"-fprofile-use={directory}", "-Werror=missing-profile"]

    profdata = require_profdata(ext, cmd, f"{cmd[0]} ({version})") if llvm else None
    compile_binary(cmd + generate, source, binary)
    training = train(binary)
    if llvm:
        try:
            subprocess.run([profdata, "merge", *directory.glob("*.profraw"),
                            "-o", merged], check=True)
        except subprocess.CalledProcessError as exc:
            compiler_name = " ".join(_compiler_prefix(cmd))
            raise SystemExit(
                f"llvm-profdata merge failed for {compiler_name} ({version}) using {profdata} "
                f"(exit status {exc.returncode})"
            ) from exc
    compile_binary(cmd + use, source, binary)
    return {"training_seed": training, "bytes": binary.stat().st_size, "samples_ms": [],
            "flags": [flag.replace(str(directory), "<profile>") for flag in cmd + use]}


def paired_bootstrap(changes, rng=None, resamples=10000):
    """Return (median, lo, hi) for a 95% paired bootstrap interval."""
    if rng is None:
        rng = random.Random(27)
    n = len(changes)
    samples = sorted(statistics.median(rng.choices(changes, k=n)) for _ in range(resamples))
    lo = samples[resamples * 25 // 1000]
    hi = samples[resamples * 975 // 1000 - 1]
    return statistics.median(changes), lo, hi


def compare(programs, baseline=None):
    """Pair the current build with competitors and an optional older Luma."""
    def best(language):
        builds = (exe for exe, row in programs.items()
                  if row["language"] == language and exe != baseline)
        return min(builds, key=lambda exe: statistics.median(programs[exe]["samples_ms"]))

    pairs = []
    luma = best("lm")
    times = programs[luma]["samples_ms"]
    others = [best("c"), best("rs")]
    if baseline is not None:
        others.append(baseline)
    for other in others:
        changes = [100 * (a / b - 1) for a, b in zip(times, programs[other]["samples_ms"])]
        mid, lo, hi = paired_bootstrap(changes)
        print(f"{luma.stem} time vs {other.stem} {mid:+.2f}% "
              f"(paired 95% interval {lo:+.2f}% to {hi:+.2f}%)")
        pairs.append({"luma": luma.stem, "other": other.stem,
                      "median_time_change_pct": mid, "interval95_pct": [lo, hi]})
    return pairs
