#!/usr/bin/env python3
"""Regenerate bench/results.md from the recorded benchmark JSON results.

Run every suite first (see "Reproducing the suite" in the output), then run
this script from the repository root:

    python3 bench/make_results.py
"""

import argparse
import hashlib
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BENCH20 = ROOT / "bench20"
STDLIB = ROOT / "bench_stdlib"
FRAMEWORKS = ROOT / "bench_frameworks"
QUICK_CHECK = BENCH20 / "results_compiler_quick.txt"
OUT = ROOT / "results.md"

COMPUTE_METRICS = [
    ("compute", "Compute (11 kernels)"),
    ("build", "Release Build"),
    ("check", "Check"),
    ("fix", "Fix Cycle"),
    ("read", "File Read"),
    ("write", "File Write"),
    ("tcp", "TCP Echo"),
    ("http", "Fixed HTTP reply"),
]
# The average rank covers every measurement except the release build.
AVERAGED = ["compute", "check", "fix", "read", "write", "tcp", "http"]

STDLIB_KEY_ORDER = ["sha256", "md5", "hmac", "b64_enc", "b64_dec", "hex_ed", "rand", "time", "path"]
STDLIB_HEADERS = {
    "sha256": "SHA-256 (10 MB)",
    "md5": "MD5 (10 MB)",
    "hmac": "HMAC (20K)",
    "b64_enc": "B64 Enc (10 MB)",
    "b64_dec": "B64 Dec (14 MB)",
    "hex_ed": "Hex E+D (22.5 MB)",
    "rand": "Rand (5M u64)",
    "time": "Time (2M ns)",
    "path": "Path (800K ops)",
}

# Plain display names with build flags only — no hardcoded tool version numbers.
LANG_DISPLAY_BASE = {
    "Blood": "Blood",
    "C": "C (`clang -O3 -flto`)",
    "C++": "C++ (`-O3 -flto`)",
    "Rust": "Rust (`lto=fat`)",
    "Zig": "Zig",
    "Nim": "Nim",
    "OCaml": "OCaml",
    "Go": "Go",
    "Swift": "Swift",
    "Java": "Java",
    "Bun": "Bun",
    "Node.js": "Node.js",
    "Deno": "Deno",
    "LuaJIT": "LuaJIT",
    "PHP": "PHP",
    "Lua": "Lua",
    "Ruby": "Ruby",
    "Python": "Python",
    "Python3": "Python",
    "Perl": "Perl",
}

STDLIB_FLAGS = {
    "Luma": "`--release`",
    "C": "`clang -O3 -flto` + NEON",
    "C++": "`clang++ -O3 -flto` + NEON",
    "Rust": "`opt=3 lto=fat` + NEON",
    "Swift": "`-Ounchecked`",
    "Zig": "`-OReleaseFast`",
    "Nim": "`-d:danger -flto`",
    "Java": "JVM C2",
    "LuaJIT": "FFI",
    "Blood": "`-O3 --lto full`",
    "PHP": "OPcache JIT",
    "OCaml": "`-O3`",
    "Ruby": "YJIT",
}

METRIC_NAMES = {
    "sha256": "SHA-256",
    "md5": "MD5",
    "hmac": "HMAC",
    "b64_enc": "Base64 encoding",
    "b64_dec": "Base64 decoding",
    "hex_ed": "hex encode/decode",
    "rand": "random draws",
    "time": "time",
    "path": "path",
}

CRYPTO_METRICS = ["gz_enc", "gz_dec", "crc32", "aes_gcm", "chacha", "x25519", "sha384"]
CRYPTO_TEXT_METRICS = ["gz_text_enc", "gz_text_dec"]
CRYPTO_HEADERS = {
    "gz_enc": "GZIP Enc",
    "gz_dec": "GZIP Dec",
    "gz_text_enc": "Text GZIP Enc",
    "gz_text_dec": "Text GZIP Dec",
    "crc32": "CRC32",
    "aes_gcm": "AES-GCM",
    "chacha": "ChaCha20",
    "x25519": "X25519",
    "sha384": "SHA-384",
}

# Compression levels per canonical language name (for gzip notes and tables).
GZIP_LEVEL_BY_LANG = {
    "Luma": "fixed Huffman",
    "C": "zlib level 6 (default)",
    "C (zlib -1)": "zlib level 1",
    "C++": "zlib level 6 (default)",
    "Go": "compress/gzip default (level 6)",
    "Swift": "zlib level 6 (default)",
    "Java": "java.util.zip default (level 6)",
    "Bun": "zlib default",
    "Node.js": "zlib level 6 (default)",
    "Deno": "zlib level 6 (default)",
    "PHP": "zlib level 6 (default)",
    "Ruby": "zlib level 6 (default)",
    "Python": "gzip.compress (level 9)",
}

# Measured phrase compressed sizes for the historical recorded run (which predated gzip_bytes in JSON).
LEGACY_PHRASE_GZIP_BYTES = {
    "Luma": 841,
    "C": 292,
    "C (zlib -1)": 521,
    "C++": 292,
    "Go": 299,
    "Swift": 292,
    "Java": 292,
    "Bun": 520,
    "Node.js": 292,
    "Deno": 292,
    "PHP": 292,
    "Ruby": 292,
    "Python": 292,
}

SELFHOST_KEYS = [
    ("Luma", "Luma (`build/luma`)"),
    ("Luma-Selfhost", None),
    ("C", "C (`clang -O3 -flto`)"),
    ("Zig", "Zig (`-OReleaseFast`)"),
    ("Rust", "Rust (`opt=3 lto=fat`)"),
    ("Swift", "Swift"),
    ("C++", "C++ (`clang++ -O3 -flto`)"),
    ("Go", "Go"),
    ("Blood", "Blood (`--opt 3 --lto full`)"),
    ("OCaml", "OCaml (`ocamlopt -O3`)"),
    ("Java", "Java"),
    ("Nim", "Nim"),
]


def load(name):
    return json.loads((ROOT / name).read_text())


def canonical_lang(raw_name):
    """Strip legacy parenthetical flags and embedded version numbers to a plain language name."""
    if raw_name == "C (zlib -1)":
        return "C (zlib -1)"
    base = raw_name.split("(", 1)[0].strip()
    base = re.sub(r"\s+\d+(?:\.\d+)*$", "", base).strip()
    aliases = {"Python3": "Python", "Node": "Node.js"}
    return aliases.get(base, base)


def short_version(ver_str):
    """Extract a concise major.minor version from a raw tool --version line, if available."""
    if not ver_str or ver_str == "unknown":
        return None
    m = re.search(r"\bv?(\d+\.\d+(?:\.\d+)?)\b", ver_str)
    return m.group(1) if m else None


def format_lang_with_version(raw_name, versions=None, flags_map=None):
    canon = canonical_lang(raw_name)
    ver = short_version((versions or {}).get(canon) or (versions or {}).get(raw_name))
    label = f"{canon} {ver}" if ver else canon
    flag = (flags_map or {}).get(canon)
    return f"{label} ({flag})" if flag else label


def fmt_ms(v):
    if v is None:
        return None
    if v >= 1000:
        return f"{v:,.0f}"
    if v >= 100:
        return f"{v:.1f}"
    return f"{v:.2f}"


def shown_ms(v):
    text = fmt_ms(v)
    return None if text is None else float(text.replace(",", ""))


def fmt_metric(v):
    if v is None:
        return None
    if v >= 1000:
        return f"{v:,.1f}"
    if v >= 100:
        return f"{v:.1f}"
    if v >= 10:
        return f"{v:.2f}"
    return f"{v:.3f}"


def shown_metric(v):
    text = fmt_metric(v)
    return None if text is None else float(text.replace(",", ""))


def fmt_bytes(size):
    if size >= 1024 * 1024:
        return f"{size / 1048576:.1f} MB"
    if size >= 1024:
        return f"{size / 1024:.1f} KB"
    return f"{size} B"


def fmt_rps(v):
    if v is None:
        return None
    return f"{int(round(v)):,}"


def ms_cell(v):
    text = fmt_ms(v)
    return cell(None if text is None else f"{text} ms")


def ranks(values, higher_is_better=False):
    present = {
        name: (-v if higher_is_better else v)
        for name, v in values.items()
        if v is not None
    }
    return {
        name: 1 + sum(1 for other in present.values() if other < key)
        for name, key in present.items()
    }


def cell(value, rank=None):
    if value is None:
        return "—"
    return f"`{value}`" + (f" (#{rank})" if rank else "")


def lang_display(name, meta, versions=None):
    if name == "Luma":
        return f"Luma (`{meta['full']}`)"
    if name == "Luma-Selfhost":
        return f"Self-hosted Luma (`{meta['selfhost']}`)"
    ver = short_version((versions or {}).get(canonical_lang(name)) or (versions or {}).get(name))
    base = LANG_DISPLAY_BASE.get(name, canonical_lang(name))
    if ver and "(" not in base:
        return f"{base} {ver}"
    return base


def build_compute_table(comp, ionet, meta, versions=None):
    langs = [name for name in comp if name != "Luma-Selfhost"]
    raw = {metric: {} for metric, _ in COMPUTE_METRICS}
    for name in langs:
        c = comp.get(name, {})
        io = ionet.get(name, {})
        kernels = c.get("kernels") or {}
        raw["compute"][name] = (
            sum(kernels.values()) if kernels and all(v is not None for v in kernels.values()) else None
        )
        raw["build"][name] = c.get("build_ms")
        raw["check"][name] = c.get("check_ms")
        raw["fix"][name] = c.get("fix_cycle_ms")
        raw["read"][name] = io.get("read_ms")
        raw["write"][name] = io.get("write_ms")
        raw["tcp"][name] = io.get("tcp_rps")
        raw["http"][name] = io.get("http_rps")

    values = {
        metric: {
            name: (int(v) if metric in ("tcp", "http") and v is not None else shown_ms(v))
            for name, v in raw_metric.items()
        }
        for metric, raw_metric in raw.items()
    }
    ranked = {}
    for metric, _ in COMPUTE_METRICS:
        ranked[metric] = ranks(values[metric], higher_is_better=metric in ("tcp", "http"))

    averages = {}
    for name in langs:
        got = [ranked[m][name] for m in AVERAGED if name in ranked[m]]
        averages[name] = round(sum(got) / len(got), 2) if got else None

    ordered = sorted(
        (name for name in langs if averages[name] is not None),
        key=lambda n: (averages[n], values["compute"].get(n) or float("inf"), n),
    )
    avg_ranks = ranks({n: averages[n] for n in ordered})

    lines = [
        "| Rank | Language | Avg Rank ↓ | " + " | ".join(header for _, header in COMPUTE_METRICS) + " |",
        "| ---: | --- | ---: | " + " | ".join("---:" for _ in COMPUTE_METRICS) + " |",
    ]
    for name in ordered:
        cells = []
        for metric, _ in COMPUTE_METRICS:
            value = raw[metric][name]
            if value is None:
                cells.append("—")
                continue
            text = fmt_rps(value) if metric in ("tcp", "http") else fmt_ms(value)
            rank = ranked[metric].get(name)
            cells.append(f"`{text}`" + (f" (#{rank})" if rank else ""))
        lines.append(
            f"| {avg_ranks[name]} | {lang_display(name, meta, versions)} | `{averages[name]:.2f}` | "
            + " | ".join(cells)
            + " |"
        )
    return "\n".join(lines), values, ranked, averages, ordered


def build_stdlib_table(results, versions=None):
    langs = list(results)
    shown = {m: {name: shown_metric(results[name].get(m)) for name in langs} for m in STDLIB_KEY_ORDER}
    ranked = {m: ranks(shown[m]) for m in STDLIB_KEY_ORDER}
    averages = {}
    for name in langs:
        got = [ranked[m][name] for m in STDLIB_KEY_ORDER if name in ranked[m]]
        averages[name] = round(sum(got) / len(got), 2) if got else None
    ordered = sorted(
        (n for n in langs if averages[n] is not None),
        key=lambda n: (averages[n], sum(v for v in results[n].values() if v is not None), n),
    )
    avg_ranks = ranks({n: averages[n] for n in ordered})

    lines = [
        "| Rank | Language | Avg Rank ↓ | Total (ms) | "
        + " | ".join(STDLIB_HEADERS[m] for m in STDLIB_KEY_ORDER)
        + " |",
        "| ---: | --- | ---: | ---: | " + " | ".join("---:" for _ in STDLIB_KEY_ORDER) + " |",
    ]
    for name in ordered:
        total = sum(v for v in results[name].values() if v is not None)
        cells = [cell(fmt_metric(results[name].get(m)), ranked[m].get(name)) for m in STDLIB_KEY_ORDER]
        disp = format_lang_with_version(name, versions=versions, flags_map=STDLIB_FLAGS)
        lines.append(
            f"| {avg_ranks[name]} | {disp} | `{averages[name]:.2f}` | "
            f"`{total:,.2f}` | " + " | ".join(cells) + " |"
        )
    return "\n".join(lines), ranked, averages, ordered


def stdlib_sentence(results, ranked, averages):
    luma = next((n for n in results if canonical_lang(n) == "Luma"), "Luma")
    c_key = next((n for n in results if canonical_lang(n) == "C"), None)
    rs_key = next((n for n in results if canonical_lang(n) == "Rust"), None)
    firsts = [m for m in STDLIB_KEY_ORDER if ranked[m].get(luma) == 1]
    seconds = [m for m in STDLIB_KEY_ORDER if ranked[m].get(luma) == 2]
    total = sum(v for v in results[luma].values() if v is not None)
    c_total = sum(v for v in results[c_key].values() if v is not None) if c_key else 0.0
    rust_total = sum(v for v in results[rs_key].values() if v is not None) if rs_key else 0.0
    losses = []
    for metric in STDLIB_KEY_ORDER:
        if ranked[metric].get(luma) == 1:
            continue
        present = [n for n in results if results[n].get(metric) is not None]
        if not present or results[luma].get(metric) is None:
            continue
        winner = min(present, key=lambda n: shown_metric(results[n][metric]))
        margin = results[luma][metric] - results[winner][metric]
        losses.append((winner, metric, margin))
    by_winner = {}
    for winner, metric, margin in losses:
        by_winner.setdefault(winner, []).append((metric, margin))
    loss_parts = []
    for winner, items in by_winner.items():
        pieces = ", ".join(f"{METRIC_NAMES[m]} ({margin:.2f} ms)" for m, margin in items)
        loss_parts.append(f"{canonical_lang(winner)} led {pieces}")
    losses_text = "; ".join(loss_parts) + "." if loss_parts else ""
    avg = averages[luma]
    sentence = (
        f"On Apple Silicon, Luma ranked first in {len(firsts)} of the nine tests"
        + (f" and second in {len(seconds)}" if seconds else "")
        + f"; its average rank was {avg:.2f}. Its nine median times add up to {total:.2f} ms, "
        f"compared with {c_total:.2f} ms for C and {rust_total:.2f} ms for Rust. "
        + losses_text
    )
    return sentence


def unpack_crypto_json(raw):
    """Support both legacy flat dict `{lang: metrics}` and structured dict with versions/gzip_bytes."""
    if isinstance(raw, dict) and "results_ms" in raw:
        return (
            raw["results_ms"],
            raw.get("versions") or {},
            raw.get("gzip_bytes") or {},
            raw.get("gzip_text_bytes") or {},
            raw.get("gzip_levels") or {},
        )
    return raw, {}, {}, {}, {}


def build_crypto_table(results, versions=None, gzip_bytes=None, gzip_text_bytes=None, gzip_levels=None):
    langs = list(results)
    has_text = any(
        results[n].get("gz_text_enc") is not None or results[n].get("gz_text_dec") is not None
        for n in langs
    )
    active_metrics = (
        ["gz_enc", "gz_dec", "gz_text_enc", "gz_text_dec", "crc32", "aes_gcm", "chacha", "x25519", "sha384"]
        if has_text
        else CRYPTO_METRICS
    )
    shown = {m: {name: shown_metric(results[name].get(m)) for name in langs} for m in active_metrics}
    ranked = {m: ranks(shown[m]) for m in active_metrics}
    averages = {}
    for name in langs:
        got = [ranked[m][name] for m in active_metrics if name in ranked[m]]
        averages[name] = round(sum(got) / len(got), 2) if got else None
    ordered = sorted(
        (n for n in langs if averages[n] is not None),
        key=lambda n: (averages[n], sum(v for v in results[n].values() if v is not None), n),
    )
    avg_ranks = ranks({n: averages[n] for n in ordered})

    size_cols = ["GZIP Size (phrase)", "GZIP Size (text)"] if has_text else ["GZIP Size (phrase)"]
    header_cols = (
        ["Rank", "Language", "Avg Rank ↓", "Total (ms)"]
        + size_cols
        + [CRYPTO_HEADERS[m] for m in active_metrics]
    )
    align_cols = ["---:", "---", "---:", "---:"] + ["---:" for _ in size_cols] + ["---:" for _ in active_metrics]
    lines = [
        "| " + " | ".join(header_cols) + " |",
        "| " + " | ".join(align_cols) + " |",
    ]
    for name in ordered:
        canon = canonical_lang(name)
        total = sum(v for k, v in results[name].items() if k in active_metrics and v is not None)
        gz_sz = (gzip_bytes or {}).get(name) or (gzip_bytes or {}).get(canon)
        if gz_sz is None and results[name].get("gz_enc") is not None:
            gz_sz = LEGACY_PHRASE_GZIP_BYTES.get(canon)
        sz_cells = [f"`{gz_sz:,} B`" if gz_sz is not None else "—"]
        if has_text:
            tsz = (gzip_text_bytes or {}).get(name) or (gzip_text_bytes or {}).get(canon)
            sz_cells.append(f"`{tsz:,} B`" if tsz is not None else "—")
        metric_cells = [cell(fmt_metric(results[name].get(m)), ranked[m].get(name)) for m in active_metrics]
        disp = format_lang_with_version(name, versions=versions)
        lines.append(
            f"| {avg_ranks[name]} | {disp} | `{averages[name]:.2f}` | `{fmt_ms(total)}` | "
            + " | ".join(sz_cells + metric_cells)
            + " |"
        )
    return "\n".join(lines), ranked, averages, ordered, active_metrics


def crypto_sentence(results, ranked, ordered, active_metrics):
    winners = {}
    for metric in active_metrics:
        present = [n for n in results if results[n].get(metric) is not None]
        if not present:
            continue
        winner = min(present, key=lambda n: shown_metric(results[n][metric]))
        winners[metric] = winner
    grouped = {}
    for metric, winner in winners.items():
        grouped.setdefault(winner, []).append(CRYPTO_HEADERS[metric])
    parts = []
    for winner, metrics in grouped.items():
        parts.append(f"{canonical_lang(winner)} led {', '.join(metrics)}")
    return "; ".join(parts) + "."


def build_memory_table(results, meta):
    ok = [name for name, v in results.items() if v.get("ok")]
    ordered = sorted(
        ok,
        key=lambda n: (results[n]["churn_fp_kb"], results[n]["min_fp_kb"], results[n]["churn_ms"], n),
    )

    def key(name):
        return (
            round(results[name]["churn_fp_kb"], 1),
            round(results[name]["min_fp_kb"], 1),
            round(results[name]["churn_ms"], 2),
        )

    keys = {name: key(name) for name in ordered}
    rank = {name: 1 + sum(1 for other in keys.values() if other < keys[name]) for name in ordered}

    lines = [
        "| Rank | Language | Churn FP | Min FP | Churn RSS | Churn Time | Compiler Build RSS | Build Time |",
        "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for name in ordered:
        v = results[name]
        # Publish build_rss_kb (maximum resident set size) so multi-process drivers
        # like clang, clang++, swiftc, and go include waited child compiler/linker processes.
        build_rss = fmt_bytes(v["build_rss_kb"] * 1024) if v.get("build_rss_kb") is not None else "—"
        build_time = f"`{fmt_ms(v['build_ms'])} ms`" if v.get("build_ms") is not None else "—"
        disp = f"Self-hosted Luma (`{meta['selfhost']}`)" if name == "Luma-Selfhost" else canonical_lang(name)
        lines.append(
            f"| {rank[name]} | {disp} | `{v['churn_fp_kb']:,.1f} KB` | "
            f"`{v['min_fp_kb']:,.1f} KB` | `{v['churn_rss_kb']:,.1f} KB` | "
            f"`{fmt_ms(v['churn_ms'])} ms` | `{build_rss}` | {build_time} |"
        )
    return "\n".join(lines), ordered


def build_selfhost_table(comp, ionet, meta, versions=None):
    present = [key for key, _ in SELFHOST_KEYS if key in comp and key in ionet]
    labels = dict(SELFHOST_KEYS)
    lines = [
        "| Compiler / Language | Compute (11 kernels) | Build | Check | Fix Cycle | "
        "File Read | TCP Echo | Fixed HTTP reply | Binary Size |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for key in present:
        c = comp[key]
        io = ionet[key]
        kernels = c.get("kernels") or {}
        compute = sum(kernels.values()) if kernels and all(v is not None for v in kernels.values()) else None
        size = c.get("bin_bytes")
        size_cell = f"`{fmt_bytes(size)}`" if size is not None else "—"
        if key == "Java" and size is not None:
            size_cell += " (`.class`)"
        label = f"Self-hosted Luma (`{meta['selfhost']}`)" if key == "Luma-Selfhost" else labels[key]
        ver = short_version((versions or {}).get(canonical_lang(key)))
        if ver and key not in ("Luma", "Luma-Selfhost") and "(" not in label:
            label = f"{label} {ver}"
        lines.append(
            f"| {label} | {ms_cell(compute)} | "
            f"{ms_cell(c.get('build_ms'))} | {ms_cell(c.get('check_ms'))} | "
            f"{ms_cell(c.get('fix_cycle_ms'))} | {ms_cell(io.get('read_ms'))} | "
            f"{cell(fmt_rps(io.get('tcp_rps')))} | {cell(fmt_rps(io.get('http_rps')))} | {size_cell} |"
        )
    return "\n".join(lines), present


def unpack_frameworks_json(raw):
    """Support both legacy list `[...]` and structured dict with versions/rounds/workers."""
    if isinstance(raw, dict) and "frameworks" in raw:
        return raw["frameworks"], raw.get("settings") or {}, raw.get("versions") or {}
    return raw, {}, {}


def build_framework_table(results):
    has_valid_cold_start = bool(results) and all(
        len(r.get("startup_samples_ms") or []) >= 5 for r in results
    )
    has_workers = any("workers" in r for r in results)

    cols = ["Framework", "RSS Memory"]
    aligns = ["---", "---:"]
    if has_workers:
        cols.append("Workers")
        aligns.append("---:")
    if has_valid_cold_start:
        cols.append("Cold Start")
        aligns.append("---:")
    cols += ["`GET /` (Text)", "`GET /json`", "`GET /api/users/:id`", "`POST /api/users`", "Pipelined (d=16)"]
    aligns += ["---:", "---:", "---:", "---:", "---:"]

    lines = [
        "| " + " | ".join(cols) + " |",
        "| " + " | ".join(aligns) + " |",
    ]
    for row in results:
        e = row["endpoints"]
        row_cells = [row["name"], f"`{row['rss_mb']:.2f} MB`"]
        if has_workers:
            row_cells.append(f"`{row.get('workers', '—')}`")
        if has_valid_cold_start:
            row_cells.append(f"`{row['startup_ms']:.2f} ms`")
        row_cells += [
            f"`{fmt_rps(e['plaintext']['rps'])}`",
            f"`{fmt_rps(e['json']['rps'])}`",
            f"`{fmt_rps(e['param']['rps'])}`",
            f"`{fmt_rps(e['post_json']['rps'])}`",
            f"`{fmt_rps(e['json_p16']['rps'])}`",
        ]
        lines.append("| " + " | ".join(row_cells) + " |")
    return "\n".join(lines), has_valid_cold_start


def framework_error_sentence(results):
    """Compute framework error summary strictly from recorded `err` counts."""
    failing = []
    for row in results:
        errs = sum(int(ep.get("err", 0)) for ep in (row.get("endpoints") or {}).values())
        if errs > 0:
            failing.append(f"{row['name']} ({errs} errors)")
    if not failing:
        return "Every framework reported zero errors."
    return "Errors were reported by: " + ", ".join(failing) + "."


def framework_sentence(results):
    endpoints = [
        ("plaintext", "`GET /`"),
        ("json", "`GET /json`"),
        ("param", "`GET /api/users/:id`"),
        ("post_json", "`POST /api/users`"),
        ("json_p16", "pipelined `GET /json`"),
    ]
    leaders = []
    for key, label in endpoints:
        best = max(results, key=lambda r: r["endpoints"][key]["rps"])
        leaders.append((best["name"], label))
    grouped = {}
    for name, label in leaders:
        grouped.setdefault(name, []).append(label)
    if len(grouped) == 1:
        lead = next(iter(grouped)) + " recorded the highest rate on all five measurements."
    else:
        lead = "; ".join(
            f"{name} led {', '.join(labels)}" for name, labels in grouped.items()
        ) + "."
    lightest = min(results, key=lambda r: r["rss_mb"])
    heaviest = max(results, key=lambda r: r["rss_mb"])
    if len(grouped) == 1 and lightest["name"] == next(iter(grouped)):
        return (
            lead[:-1]
            + f" and used the least resident memory (`{lightest['rss_mb']:.2f} MB`); "
            f"{heaviest['name']} used the most (`{heaviest['rss_mb']:.2f} MB`)."
        )
    return (
        lead + " "
        f"{lightest['name']} used the least resident memory "
        f"(`{lightest['rss_mb']:.2f} MB`) and {heaviest['name']} the most "
        f"(`{heaviest['rss_mb']:.2f} MB`)."
    )


def quick_check_section(comp, meta, versions=None, root=ROOT):
    quick_check = root / "bench20" / "results_compiler_quick.txt"
    text = quick_check.read_text().strip() if quick_check.exists() else "not recorded"
    compiled = [name for name, v in comp.items() if v.get("build_ms") is not None]
    compiled.sort(key=lambda n: comp[n]["build_ms"])
    lines = [
        "| Language | Build (ms) | Binary Size |",
        "| --- | ---: | ---: |",
    ]
    for name in compiled:
        v = comp[name]
        size = fmt_bytes(v["bin_bytes"]) if v.get("bin_bytes") is not None else None
        size_cell = f"`{size}`" if size is not None else "—"
        if name == "Java" and size is not None:
            size_cell += " (`.class`)"
        lines.append(
            f"| {lang_display(name, meta, versions)} | `{fmt_ms(v['build_ms'])}` | {size_cell} |"
        )
    return text, "\n".join(lines)


def render(root=ROOT):
    def load_from(name):
        return json.loads((root / name).read_text())

    meta = load_from("macos-run.json")
    for path, expected in meta["inputs"].items():
        if hashlib.sha256((root / path).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"{path} changed. Record the new run in bench/macos-run.json first.")

    comp = load_from("bench20/results_compute_dev.json")
    ionet = load_from("bench20/results_io_net.json")
    memory = load_from("bench20/results_memory_22langs.json")
    stdlib_raw = load_from("bench_stdlib/results_stdlib_20langs.json")
    stdlib = stdlib_raw["results_ms"]
    stdlib_versions = stdlib_raw.get("versions") or {}
    crypto_raw = load_from("bench_stdlib/results_prod_crypto_gzip.json")
    crypto, crypto_versions, gz_bytes, gz_text_bytes, gz_levels = unpack_crypto_json(crypto_raw)
    frameworks_raw = load_from("bench_frameworks/results_frameworks.json")
    frameworks, fw_settings, fw_versions = unpack_frameworks_json(frameworks_raw)

    unverified = [name for name, row in comp.items() if not row.get("verified")]
    if unverified:
        raise SystemExit(
            "Recorded compute runs failed verification: " + ", ".join(unverified)
        )

    all_versions = {**stdlib_versions, **crypto_versions, **fw_versions}

    compute_table, compute_values, compute_ranks, compute_avg, compute_order = build_compute_table(
        comp, ionet, meta, all_versions
    )
    stdlib_table, stdlib_ranks, stdlib_avg, _ = build_stdlib_table(stdlib, stdlib_versions)
    crypto_table, crypto_ranks, crypto_avg, crypto_order, crypto_active_metrics = build_crypto_table(
        crypto, crypto_versions, gz_bytes, gz_text_bytes, gz_levels
    )
    memory_table, memory_order = build_memory_table(memory, meta)
    selfhost_table, _ = build_selfhost_table(comp, ionet, meta, all_versions)
    framework_table, has_cold_start = build_framework_table(frameworks)
    quick_text, quick_table = quick_check_section(comp, meta, all_versions, root=root)

    luma_http = ionet.get("Luma", {}).get("http_rps")
    c_http = ionet.get("C", {}).get("http_rps")
    missing_http = [
        lang for lang, val in (("Luma", luma_http), ("C", c_http)) if val is None
    ]
    if missing_http:
        raise SystemExit(
            f"Missing HTTP rate (http_rps) for {', '.join(missing_http)}"
        )
    if min(luma_http, c_http) <= 0:
        raise SystemExit("HTTP rate (http_rps) for Luma and C must be positive")
    diff = abs(luma_http - c_http) / min(luma_http, c_http) * 100
    if diff < 0.1:
        http_compare = (
            f"Luma recorded {fmt_rps(luma_http)} responses per second and C recorded "
            f"{fmt_rps(c_http)}; the difference is less than 0.1%."
        )
    else:
        faster, slower = ("Luma", "C") if luma_http > c_http else ("C", "Luma")
        http_compare = (
            f"Luma recorded {fmt_rps(luma_http)} responses per second and C recorded "
            f"{fmt_rps(c_http)}, so {faster} was {diff:.1f}% faster than {slower}."
        )

    host, version, commit = meta["host"], meta["full"], meta["base"]

    changes_val = (meta.get("changes") or "").strip()
    if changes_val and changes_val.lower() != "none":
        full_compiler_line = f"The full compiler used Luma {version} based on `{commit}` ({changes_val})."
    else:
        full_compiler_line = f"The full compiler used Luma {version} based on `{commit}`."

    notes = meta.get("notes") or {}
    if isinstance(notes, list):
        intro_notes = "\n".join(notes)
        selfhost_note = ""
    else:
        intro_notes = notes.get("intro", "").strip()
        selfhost_note = notes.get("selfhost", "").strip()

    intro_extra = f"\n{intro_notes}" if intro_notes else ""

    stdlib_text = stdlib_sentence(stdlib, stdlib_ranks, stdlib_avg)
    crypto_text = crypto_sentence(crypto, crypto_ranks, crypto_order, crypto_active_metrics)
    framework_text = framework_sentence(frameworks)
    fw_err_text = framework_error_sentence(frameworks)

    luma_mem = memory["Luma"]
    selfhost_mem = memory.get("Luma-Selfhost", {})
    memory_text = (
        "Peak physical memory footprint (`/usr/bin/time -l`, `peak memory footprint`) and "
        "maximum resident set size for a 200,000-iteration string-churn workload and a minimal "
        "runtime; lower is better. Ranking uses the churn footprint first, then the minimum "
        "footprint and the churn time. "
        "Compiler build memory reports `/usr/bin/time -l`'s `maximum resident set size`, which "
        "covers the largest single process across the build including waited child processes "
        "(such as `clang`'s compiler backend, `ld`, `swift-frontend`, and Go's `link`) rather "
        "than the sum of processes running concurrently. "
        f"Luma recorded `{luma_mem['churn_fp_kb']:,.1f} KB` on the churn workload "
        f"(`{fmt_ms(luma_mem['churn_ms'])} ms`) and `{luma_mem['min_fp_kb']:,.1f} KB` at minimum. "
        f"Its compiler build peaked at `{fmt_bytes(luma_mem['build_rss_kb'] * 1024)}` RSS "
        f"(`{fmt_ms(luma_mem['build_ms'])} ms`)."
    )
    if selfhost_mem:
        memory_text += (
            f" The self-hosted compiler's build peaked at "
            f"`{fmt_bytes(selfhost_mem['build_rss_kb'] * 1024)}` RSS "
            f"(`{fmt_ms(selfhost_mem['build_ms'])} ms`)."
        )
    memory_text += (
        "\n\n**Program and sampling notes:** In the recorded macOS run, `Luma-Selfhost` "
        "built a byte-by-byte `StringBuilder` churn program (saving the last string only on "
        "the final iteration) with the default profile, whereas `Luma` used string "
        "concatenation with `--release` (the updated runner now passes `--release` to both "
        "Luma compilers). Blood also pushed bytes into a `Vec<u8>`; the remaining languages "
        "formatted or joined strings and updated `last` on every iteration. Compiler build "
        "memory and build time were measured once (1 build sample) for **Zig**, **Rust**, "
        "and **Blood**, and as the median of 3 build samples for all other compiled languages."
    )

    luma_c = comp["Luma"]
    sh_c = comp["Luma-Selfhost"]
    luma_k = sum(luma_c["kernels"].values())
    sh_k = sum(sh_c["kernels"].values())
    if sh_c["bin_bytes"] == luma_c["bin_bytes"]:
        size_text = f"Both produced `{fmt_bytes(sh_c['bin_bytes'])}` executables."
    else:
        size_text = (
            f"Binary sizes were `{fmt_bytes(sh_c['bin_bytes'])}` and "
            f"`{fmt_bytes(luma_c['bin_bytes'])}`."
        )
    selfhost_prefix = f"{selfhost_note} " if selfhost_note else ""
    selfhost_text = (
        f"{selfhost_prefix}"
        "This comparison uses the same eleven compute kernels as the table above. "
        f"The self-hosted compiler recorded `{fmt_ms(sh_k)} ms` against `{fmt_ms(luma_k)} ms` "
        f"for the full compiler, and checked the source in `{fmt_ms(sh_c['check_ms'])} ms` against "
        f"`{fmt_ms(luma_c['check_ms'])} ms`. " + size_text
    )

    # Compression level summary for every language with a gzip timing.
    gz_entries = [n for n in crypto_order if crypto[n].get("gz_enc") is not None]
    level_items = []
    for n in gz_entries:
        canon = canonical_lang(n)
        lvl = (gz_levels or {}).get(n) or (gz_levels or {}).get(canon) or GZIP_LEVEL_BY_LANG.get(canon, "default")
        level_items.append(f"{canon} ({lvl})")
    gzip_levels_text = ", ".join(level_items)

    # Framework run-count & core-limit note (#289, #342)
    fw_rounds = fw_settings.get("rounds", 1)
    if fw_rounds == 1:
        fw_methodology = (
            "Each number in this recorded run comes from a single 2-second run per endpoint in fixed order "
            "(not repeated or shuffled). `WORKERS` was set only for Lumora (1 worker for `Lumora (Luma 1c)` "
            "and 4 workers for `Lumora (Luma 4c)`); JavaScript runtimes ran single-process; Go servers "
            "(Fiber, Gin, net/http) and Rust Axum ran with their default multi-core concurrency (all available "
            "host cores, no `GOMAXPROCS` cap)."
        )
    else:
        fw_methodology = (
            f"Each number is the median of {fw_rounds} shuffled rounds (2 seconds per endpoint). "
            f"Per-server worker/core limits are shown in the `Workers` column."
        )
    if not has_cold_start:
        fw_methodology += (
            " The Cold Start column is omitted for this historical run because newly rebuilt binaries "
            "(Lumora 1c and Go) were timed on their first macOS launch without a warmup run."
        )

    doc = f"""# Benchmark results on macOS

These [recorded measurements](macos-run.json) come from {host}.
{full_compiler_line}
The self-hosted rows used **{meta['selfhost']}**, including the memory, I/O and build tables.{intro_extra}
Use these as historical data. See also the [matched Linux workloads](compare/).

## Checked rebuild on Apple Silicon

A [separate run on a virtual Apple M1](compare/macos-2027-01-01/macos.json)
compared Luma 0.11.0 from the development tree with Apple Clang 17.
Both Luma compilers used `--release`. The [runner](https://github.com/luma-lang/luma/blob/edccbf4/bench/race/compare_compilers.py)
verified 154 answers against Python on every launch. Across six timed
launches after one warmup, median elapsed times were 142.885 ms for the full
compiler's output, 340.501 ms for self-hosted Luma's output and 188.268 ms
for Clang with `-O3`. These totals include all seeds, process startup,
file reads and output. The M4 Max tables below sum per-kernel medians
and use a different machine.

## Twenty languages

The [scripts and results](bench20/) cover one Apple Silicon machine running macOS.
The score averages seven ranks across compute, checking, the fix cycle, file reads
and writes, TCP and HTTP. The table lists release build time separately. Missing
measurements are excluded, so Lua, for example, has five scores.

The [fixed HTTP reply test](bench20/results_io_net.json) used one persistent
connection and the median of three rounds. Each server counts 35 received bytes
and writes a fixed 100-byte reply without parsing HTTP (no method, path, header,
or blank-line parsing). {http_compare}

### Compute, development tools, files and networking

**Safety settings and sort-array element widths:** Compiler safety checks and
array element widths in `quick` and `radix` vary by language.
- **Safety / optimization flags:** Luma (`--release`), C (`clang -O3 -flto`,
  unchecked), C++ (`clang++ -O3 -flto`, unchecked), Rust (`opt-level=3 lto=fat`,
  bounds checks kept), Zig (`-OReleaseFast`, safety checks disabled), Nim
  (`-d:release`, bounds and overflow checks kept; the standard library table
  below uses `-d:danger`), OCaml (`ocamlopt -O3`, uses `Array.unsafe_get` /
  `Array.unsafe_set`; `-O3` applies only with flambda), Go (bounds checks kept),
  Swift (`-O`, bounds and overflow checks kept; the standard library table below
  uses `-Ounchecked`), Blood (`--release --opt 3 --lto full`), Java (JVM bounds
  checks), and dynamic/JIT runtimes (Bun, Node.js, Deno, LuaJIT, PHP, Lua, Ruby,
  Python, Perl).
- **Sort-array element widths (`quick`, `radix`):** 32-bit integers (`int` /
  `Int32Array` / `int32_t`) in Java, Bun, Node.js, Deno, and LuaJIT; 64-bit
  integers in Luma, C, C++, Rust, Zig, Nim, OCaml, Go, Swift, and Blood; dynamic
  runtime numbers in PHP, Lua, Ruby, Python, and Perl.

{compute_table}

The Luma language server completed the same in-memory check and fix in
{ms_cell(comp['Luma'].get('lsp_fix_cycle_ms'))}. The self-hosted compiler is
listed in its own section below.

## Standard library

{stdlib_text}

The [runner](bench_stdlib/bench_stdlib_20langs.py) verifies SHA-256, MD5, HMAC,
Base64/hex output lengths and byte checksums, WyRand checksums, monotonic clock
counts, and path totals. Missing measurements are excluded from ranks and totals.

**Methodology and workload differences:**
- **Benchmark-authored code vs. standard libraries:** In **Path**, C, C++, Swift,
  Java, Nim, and Blood use a hand-written byte scanner over a reused buffer (Lua and
  LuaJIT use string patterns), whereas Luma, Zig, Go, JavaScript (Bun/Node.js/Deno),
  PHP, Ruby, Python, and OCaml call library path functions (Rust and Perl use library
  component helpers). In **Base64**, C, C++, Rust, Swift, Nim, OCaml, Blood, LuaJIT,
  and Lua use benchmark-authored encoders/decoders. In **Hex**, those same languages
  plus Zig and Java use benchmark-authored loops. In **SHA-256** and **HMAC**, Rust
  (with hardware SHA instructions), OCaml, Blood, and Lua use benchmark-authored
  implementations.
- **Clock sources (`time`):** C, C++, Rust, Zig, and Nim read the CPU counter register
  directly via inline assembly. The recorded OCaml run read the wall clock via
  `Unix.gettimeofday` (the source now uses a monotonic `clock_gettime` stub). Lua
  reads process CPU time via `os.clock`.
- **Recorded historical caveats:** In the recorded run below, Lua ran scaled iteration
  counts (`5/320` SHA-256 and MD5, `500/20,000` HMAC, `32/320` Base64, `12/240` hex)
  and extrapolated both time and totals; LuaJIT, Lua, and Perl started from an
  already-joined path string instead of joining two parts inside the loop; and the
  random number column mixed WyRand with other PRNGs without checking their output.
  The runner sources have been updated to run full counts in Lua, join paths inside
  the loop in all 20 languages, and exclude non-WyRand generators from the `rand` rank.

{stdlib_table}

### macOS x86-64 under Rosetta 2 (historical)

These historical x86-64 timings were reported under Rosetta 2 on macOS and were
not repeated in this run. The repository has no per-run samples for this
comparison. The last column divides C time by Luma time. The reported totals
differ from the sum of the rounded rows by 0.01 ms.

| Kernel | Luma x86_64 | C x86_64 (`clang -O3 -flto` + SSSE3 + CommonCrypto) | Speedup |
| --- | ---: | ---: | ---: |
| `crypto.sha256` (10 MB) | `24.84 ms` | `26.07 ms` | 1.05× faster |
| `crypto.md5` (10 MB) | `16.54 ms` | `18.89 ms` | 1.14× faster |
| `crypto.hmacSha256` (20K) | `25.01 ms` | `27.46 ms` | 1.10× faster |
| `encoding.base64Encode` (10 MB) | `1.06 ms` | `1.34 ms` | 1.26× faster |
| `encoding.base64Decode` (14 MB) | `1.72 ms` | `1.95 ms` | 1.13× faster |
| `encoding.hexEncode/Decode` (22.5 MB) | `1.74 ms` | `1.73 ms` | `0.99×` |
| `rand.u64` (5M draws) | `1.17 ms` | `1.42 ms` | 1.21× faster |
| `time.nowNs` (2M calls) | `14.19 ms` | `17.56 ms` | 1.24× faster |
| `path.*` (800K ops) | `4.33 ms` | `4.18 ms` | `0.97×` |
| Total (All 9 Kernels) | `90.61 ms` | `100.61 ms` | 1.11× (7 of 9 faster) |

## Memory and compiler footprint (22 languages)

{memory_text}

{memory_table}

## Production crypto, GZIP and CRC32

Languages use their production crypto and compression stacks: OpenSSL and zlib
for C and C++, the Rust standard library and OpenSSL, CryptoKit and zlib for
Swift, and the language's own standard library elsewhere. Luma uses its
zero-dependency built-ins. Missing measurements are excluded, so a language that
skipped a test can rank above one that ran every test.

**GZIP compression levels and sizes:** Different implementations trade compression
ratio for speed, and each language decodes its own compressed stream. Compression
levels for the entries below: {gzip_levels_text}. The historical recorded timings
used only a 63-byte repeated phrase padded to 64 KiB (where Luma wrote `841 B` vs
`292 B` for zlib level 6 and `521 B` for zlib level 1). The updated runner also
benchmarks a non-repeated 64 KiB synthetic log/text fixture (zlib level 6 output
`23,935 B`, ~2.7:1 ratio) alongside a `C (zlib -1)` row and verifies every output
digest and decoded stream.

**X25519 key derivation:** In the recorded historical run below, **Java**, **Bun**,
**Node.js**, and **Deno** generated random X25519 key pairs on each iteration,
whereas **Luma**, **C**, **C++**, **Rust**, **Zig**, **Go**, and **Swift** derived
the public key from one fixed private key. The updated runner derives and verifies
the RFC 7748 test-vector public key from the same fixed private key across all
languages.

{crypto_text}

{crypto_table}

## Self-hosted compiler

{selfhost_text}

{selfhost_table}

## HTTP frameworks

The [HTTP/1.1 benchmark](bench_frameworks/results_frameworks.json) used 64
connections, 4 load-generator threads and 2 seconds per endpoint. Each request
rate is in responses per second. The last column measures JSON responses with a
pipeline depth of 16. The other columns use keep-alive with one request at a
time per connection. {fw_err_text} {fw_methodology}

{framework_text}

{framework_table}

## Compiler latency and binary size (quick check)

`bench/desktop.py` builds the same hello and fib programs and reports the
compiler's own size, the produced binaries and 50 warm builds. Recorded output:

```text
{quick_text}
```

Build time and binary size for the compute program from the original run follow.
The self-hosted build used the default profile.

{quick_table}

## Reproducing the suite

From the repository root (see [bench/bench_frameworks/README.md](bench_frameworks/README.md)
for pinned HTTP framework dependency setup):

```sh
make
make dist-compilers
build/luma -V
build/dist/luma-macos-arm64 -V
python3 bench/bench20/bench_compute_dev.py --output /tmp/compute_dev.json
python3 bench/bench20/bench_io_net.py --output /tmp/io_net.json
python3 bench/bench20/bench_memory_all.py --output /tmp/memory_22langs.json
python3 bench/bench_stdlib/bench_stdlib_20langs.py --output /tmp/stdlib.json
python3 bench/bench_stdlib/bench_prod_crypto_gzip.py --output /tmp/crypto.json
python3 bench/bench_frameworks/run_bench_frameworks.py --work /tmp/fw_bench --output /tmp/frameworks.json
python3 bench/desktop.py --luma build/luma > bench/bench20/results_compiler_quick.txt
```

Run each suite on an otherwise idle machine. Record the actual CPU, full compiler
base, local changes, both compiler versions, run notes, and input digests in
`bench/macos-run.json` before running `python3 bench/make_results.py`.
Rendering the checked-in results requires only Python and the recorded inputs.
"""

    return doc


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Regenerate or check bench/results.md from recorded benchmark results."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify bench/results.md matches the recorded inputs without writing.",
    )
    args = parser.parse_args(argv)
    doc = render()
    if args.check:
        if not OUT.exists():
            raise SystemExit(f"{OUT} is missing. Run python3 bench/make_results.py.")
        if OUT.read_text() != doc:
            raise SystemExit(
                f"{OUT} does not match recorded inputs. Run python3 bench/make_results.py."
            )
        print(f"OK: {OUT} matches recorded inputs ({len(doc.splitlines())} lines)")
        return
    OUT.write_text(doc)
    print(f"Wrote {OUT} ({len(doc.splitlines())} lines)")


if __name__ == "__main__":
    main()
