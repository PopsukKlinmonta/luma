"""Shared tool discovery, version detection, and environment helpers for bench/ runners."""

from __future__ import annotations

import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

VERSION_FLAGS: dict[str, list[str]] = {
    "Luma": ["-V"],
    "Luma-Selfhost": ["-V"],
    "Go": ["version"],
    "Zig": ["version"],
    "OCaml": ["-version"],
    "Java": ["-version"],
    "Lua": ["-v"],
    "LuaJIT": ["-v"],
    "Swift": ["--version"],
    "Tcl": [],  # handled via info patchlevel
}


def find_tool(name: str, env_var: str | None = None) -> str | None:
    """Find an executable via optional env var override or PATH."""
    candidates = []
    if env_var:
        candidates.append(env_var)
    candidates.append(f"LUMA_BENCH_{name.upper().replace('+', 'P').replace('-', '_')}")
    for var in candidates:
        override = os.environ.get(var)
        if override:
            found = shutil.which(override)
            if found:
                return found
            if Path(override).is_file() and os.access(override, os.X_OK):
                return override
            return None
    return shutil.which(name)


def tool_name(name: str, env_var: str | None = None) -> str:
    """Return an env override if configured, otherwise the plain tool name for PATH lookup."""
    if env_var and os.environ.get(env_var):
        return os.environ[env_var]
    auto_var = f"LUMA_BENCH_{name.upper().replace('+', 'P').replace('-', '_')}"
    if os.environ.get(auto_var):
        return os.environ[auto_var]
    return name


def tool_available(cmd_or_exe: str | Path) -> bool:
    """Return True if the executable exists (either as path or on PATH)."""
    s = str(cmd_or_exe)
    if os.sep in s:
        p = Path(s)
        return p.is_file() and os.access(p, os.X_OK)
    return shutil.which(s) is not None


def probe_version(exe: str | Path, label: str = "", timeout: float = 15.0) -> str:
    """Query a tool's first version line; return 'unknown' on any failure or timeout."""
    s = str(exe)
    if not tool_available(s):
        return "unknown"
    try:
        if label == "Tcl" or Path(s).name == "tclsh":
            p = subprocess.run(
                [s],
                input="puts [info patchlevel]\n",
                capture_output=True,
                text=True,
                timeout=timeout,
            )
            lines = (p.stdout + "\n" + p.stderr).strip().splitlines()
            return f"tcl {lines[0].strip()}" if lines and lines[0].strip() else "unknown"
        flags = VERSION_FLAGS.get(label, ["--version"])
        p = subprocess.run([s, *flags], capture_output=True, text=True, timeout=timeout)
        combined = (p.stdout or "") + "\n" + (p.stderr or "")
        for line in combined.splitlines():
            line = line.strip()
            if line:
                return line
        return "unknown"
    except (OSError, subprocess.SubprocessError, ValueError):
        return "unknown"


def git_commit(repo_dir: str | Path, short: bool = False) -> str:
    """Return the git commit SHA for repo_dir, or 'unknown' if unavailable."""
    try:
        args = ["git", "rev-parse", "--short", "HEAD"] if short else ["git", "rev-parse", "HEAD"]
        p = subprocess.run(args, cwd=str(repo_dir), capture_output=True, text=True, timeout=10)
        if p.returncode == 0 and p.stdout.strip():
            return p.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return "unknown"


def host_info() -> dict[str, object]:
    """Return basic host metadata for benchmark JSON reports."""
    return {
        "platform": platform.platform(),
        "machine": platform.machine(),
        "python": platform.python_version(),
        "cpu_count": os.cpu_count(),
    }


def find_openssl_prefix() -> str | None:
    """Discover OpenSSL prefix via env var, pkg-config, or brew (no hardcoded home paths)."""
    env_val = os.environ.get("OPENSSL_PREFIX") or os.environ.get("OPENSSL_ROOT_DIR")
    if env_val and Path(env_val).is_dir():
        return env_val
    if shutil.which("pkg-config"):
        try:
            p = subprocess.run(
                ["pkg-config", "--variable=prefix", "openssl"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if p.returncode == 0 and p.stdout.strip() and Path(p.stdout.strip()).is_dir():
                return p.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            pass
    if shutil.which("brew"):
        try:
            p = subprocess.run(
                ["brew", "--prefix", "openssl@3"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if p.returncode == 0 and p.stdout.strip() and Path(p.stdout.strip()).is_dir():
                return p.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            pass
    for candidate in ("/opt/homebrew/opt/openssl@3", "/usr/local/opt/openssl@3", "/usr"):
        if (Path(candidate) / "include/openssl/evp.h").is_file():
            return candidate
    return None
