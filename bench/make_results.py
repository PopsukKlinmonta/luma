#!/usr/bin/env python3
"""Regenerate bench/results.md from the recorded benchmark JSON results.

Run every suite first (see "Reproducing the suite" in the output), then run
this script from the repository root:

    python3 bench/make_results.py
"""

import json
import hashlib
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
    ("http", "HTTP"),
]
# The average rank covers every measurement except the release build.
AVERAGED = ["compute", "check", "fix", "read", "write", "tcp", "http"]

# Recorded inputs describe the benchmark machine and the compiler that
# produced each row. A checkout used only to render the report can differ.
META = json.loads((ROOT / "macos-run.json").read_text())
SELFHOST_LABEL = f"Self-hosted Luma (`{META['selfhost']}`)"
LANG_DISPLAY = {
    "Luma": f"Luma (`{META['full']}`)",
    "Blood": "Blood 0.0.28",
    "C": "C (`clang -O3 -flto`)",
    "C++": "C++ (`-O3 -flto`)",
    "Rust": "Rust (`lto=fat`)",
    "Zig": "Zig 0.17",
    "Nim": "Nim 2.4",
    "OCaml": "OCaml 5.5",
    "Go": "Go 1.27",
    "Swift": "Swift 6.3",
    "Java": "Java 25",
    "Bun": "Bun 1.3",
    "Node.js": "Node.js 22",
    "Deno": "Deno 2",
    "LuaJIT": "LuaJIT 2.1",
    "PHP": "PHP 8.5",
    "Lua": "Lua 5.4",
    "Ruby": "Ruby 4.0",
    "Python3": "Python 3.15",
    "Perl": "Perl 5.34",
    "Luma-Selfhost": SELFHOST_LABEL,
}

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
STDLIB_DISPLAY = {
    "Luma": "Luma (`--release`)",
    "C (clang -O3)": "C (`clang -O3 -flto` + NEON)",
    "C++ (clang++ -O3)": "C++ (`clang++ -O3 -flto` + NEON)",
    "Rust (opt=3 lto=fat)": "Rust (`opt=3 lto=fat` + NEON)",
    "Swift 6.3 (-Ounchecked)": "Swift 6.3 (`-Ounchecked`)",
    "Zig 0.17 (-OReleaseFast)": "Zig 0.17 (`-OReleaseFast`)",
    "Nim 2.4 (-d:danger -flto)": "Nim 2.4 (`-d:danger -flto`)",
    "Java 25 (JVM)": "Java 25 (JVM C2)",
    "Deno": "Deno",
    "Bun 1.3": "Bun 1.3",
    "LuaJIT 2.1": "LuaJIT 2.1 (FFI)",
    "Go 1.27": "Go 1.27",
    "Blood 0.0.28 (-O3)": "Blood 0.0.28 (`-O3 --lto full`)",
    "PHP 8 (JIT)": "PHP 8 (OPcache JIT)",
    "Node.js 22": "Node.js 22",
    "Python 3": "Python 3",
    "Perl 5": "Perl 5",
    "OCaml 5.5 (-O3)": "OCaml 5.5 (`-O3`)",
    "Ruby 4.0 (YJIT)": "Ruby 4.0 (YJIT)",
    "Lua 5.4": "Lua 5.4",
}
STDLIB_PLAIN = {
    "Luma": "Luma",
    "C (clang -O3)": "C",
    "C++ (clang++ -O3)": "C++",
    "Rust (opt=3 lto=fat)": "Rust",
    "Swift 6.3 (-Ounchecked)": "Swift",
    "Zig 0.17 (-OReleaseFast)": "Zig",
    "Nim 2.4 (-d:danger -flto)": "Nim",
    "Java 25 (JVM)": "Java",
    "Deno": "Deno",
    "Bun 1.3": "Bun",
    "LuaJIT 2.1": "LuaJIT",
    "Go 1.27": "Go",
    "Blood 0.0.28 (-O3)": "Blood",
    "PHP 8 (JIT)": "PHP",
    "Node.js 22": "Node.js",
    "Python 3": "Python",
    "Perl 5": "Perl",
    "OCaml 5.5 (-O3)": "OCaml",
    "Ruby 4.0 (YJIT)": "Ruby",
    "Lua 5.4": "Lua",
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
CRYPTO_HEADERS = {
    "gz_enc": "GZIP Enc",
    "gz_dec": "GZIP Dec",
    "crc32": "CRC32",
    "aes_gcm": "AES-GCM",
    "chacha": "ChaCha20",
    "x25519": "X25519",
    "sha384": "SHA-384",
}
CRYPTO_PLAIN = {
    "Luma (--release, 0 deps)": "Luma",
    "C (clang -O3 + OpenSSL/zlib)": "C",
    "C++ (clang++ -O3 + OpenSSL/zlib)": "C++",
    "Rust (opt=3 lto=fat + OpenSSL/zlib)": "Rust",
    "Zig 0.17 (-OReleaseFast, std)": "Zig",
    "Go 1.27 (stdlib)": "Go",
    "Swift 6.3 (-Ounchecked, CryptoKit+zlib)": "Swift",
    "Java 25 (JVM C2)": "Java",
    "Bun 1.3": "Bun",
    "Node.js 22": "Node.js",
    "Deno": "Deno",
    "PHP 8 (JIT)": "PHP",
    "Ruby 4.0 (YJIT)": "Ruby",
    "Python 3": "Python",
}

MEMORY_DISPLAY = {
    "Luma": "Luma",
    "Luma-Selfhost": SELFHOST_LABEL,
    "C": "C",
    "C++": "C++",
    "Rust": "Rust",
    "Zig": "Zig",
    "Go": "Go",
    "Swift": "Swift",
    "Nim": "Nim",
    "OCaml": "OCaml",
    "Blood": "Blood",
    "Java": "Java",
    "LuaJIT": "LuaJIT",
    "Lua": "Lua",
    "Perl": "Perl",
    "Tcl": "Tcl",
    "Python": "Python",
    "Ruby": "Ruby",
    "PHP": "PHP",
    "Bun": "Bun",
    "Node.js": "Node.js",
    "Deno": "Deno",
}

SELFHOST_ROWS = [
    ("Luma", "Luma (`build/luma`)"),
    ("Luma-Selfhost", SELFHOST_LABEL),
    ("C", "C (`clang -O3 -flto`)"),
    ("Zig", "Zig 0.17 (`-OReleaseFast`)"),
    ("Rust", "Rust (`opt=3 lto=fat`)"),
    ("Swift", "Swift 6.3"),
    ("C++", "C++ (`clang++ -O3 -flto`)"),
    ("Go", "Go 1.27"),
    ("Blood", "Blood 0.0.28 (`--opt 3 --lto full`)"),
    ("OCaml", "OCaml 5.5 (`ocamlopt -O3`)"),
    ("Java", "Java 25"),
    ("Nim", "Nim 2.4"),
]


def load(name):
    return json.loads((ROOT / name).read_text())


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
    return f"{int(round(v)):,}"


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


def build_compute_table(comp, ionet):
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
            f"| {avg_ranks[name]} | {LANG_DISPLAY.get(name, name)} | `{averages[name]:.2f}` | "
            + " | ".join(cells)
            + " |"
        )
    return "\n".join(lines), values, ranked, averages, ordered


def build_stdlib_table(results):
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
        lines.append(
            f"| {avg_ranks[name]} | {STDLIB_DISPLAY.get(name, name)} | `{averages[name]:.2f}` | "
            f"`{total:,.2f}` | " + " | ".join(cells) + " |"
        )
    return "\n".join(lines), ranked, averages, ordered


def stdlib_sentence(results, ranked, averages):
    luma = "Luma"
    firsts = [m for m in STDLIB_KEY_ORDER if ranked[m].get(luma) == 1]
    seconds = [m for m in STDLIB_KEY_ORDER if ranked[m].get(luma) == 2]
    total = sum(v for v in results[luma].values() if v is not None)
    c_total = sum(v for v in results["C (clang -O3)"].values() if v is not None)
    rust_total = sum(v for v in results["Rust (opt=3 lto=fat)"].values() if v is not None)
    losses = []
    for metric in STDLIB_KEY_ORDER:
        if ranked[metric].get(luma) == 1:
            continue
        winner = min(
            (n for n in results if results[n].get(metric) is not None),
            key=lambda n: shown_metric(results[n][metric]),
        )
        margin = results[luma][metric] - results[winner][metric]
        losses.append((winner, metric, margin))
    by_winner = {}
    for winner, metric, margin in losses:
        by_winner.setdefault(winner, []).append((metric, margin))
    loss_parts = []
    for winner, items in by_winner.items():
        pieces = ", ".join(f"{METRIC_NAMES[m]} ({margin:.2f} ms)" for m, margin in items)
        loss_parts.append(f"{STDLIB_PLAIN.get(winner, winner)} led {pieces}")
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


def build_crypto_table(results):
    langs = list(results)
    shown = {m: {name: shown_metric(results[name].get(m)) for name in langs} for m in CRYPTO_METRICS}
    ranked = {m: ranks(shown[m]) for m in CRYPTO_METRICS}
    averages = {}
    for name in langs:
        got = [ranked[m][name] for m in CRYPTO_METRICS if name in ranked[m]]
        averages[name] = round(sum(got) / len(got), 2) if got else None
    ordered = sorted(
        (n for n in langs if averages[n] is not None),
        key=lambda n: (averages[n], sum(v for v in results[n].values() if v is not None), n),
    )
    avg_ranks = ranks({n: averages[n] for n in ordered})

    lines = [
        "| Rank | Language | Avg Rank ↓ | Total (ms) | "
        + " | ".join(CRYPTO_HEADERS[m] for m in CRYPTO_METRICS)
        + " |",
        "| ---: | --- | ---: | ---: | " + " | ".join("---:" for _ in CRYPTO_METRICS) + " |",
    ]
    for name in ordered:
        total = sum(v for v in results[name].values() if v is not None)
        cells = [cell(fmt_metric(results[name].get(m)), ranked[m].get(name)) for m in CRYPTO_METRICS]
        lines.append(
            f"| {avg_ranks[name]} | {name} | `{averages[name]:.2f}` | `{fmt_ms(total)}` | "
            + " | ".join(cells)
            + " |"
        )
    return "\n".join(lines), ranked, averages, ordered


def crypto_sentence(results, ranked, ordered):
    winners = {}
    for metric in CRYPTO_METRICS:
        winner = min(
            (n for n in results if results[n].get(metric) is not None),
            key=lambda n: shown_metric(results[n][metric]),
        )
        winners[metric] = winner
    grouped = {}
    for metric, winner in winners.items():
        grouped.setdefault(winner, []).append(CRYPTO_HEADERS[metric])
    parts = []
    for winner, metrics in grouped.items():
        parts.append(f"{CRYPTO_PLAIN.get(winner, winner)} led {', '.join(metrics)}")
    return "; ".join(parts) + "."


def build_memory_table(results):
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
        "| Rank | Language | Churn FP | Min FP | Churn RSS | Churn Time | Compiler Build FP | Build Time |",
        "| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for name in ordered:
        v = results[name]
        build_fp = fmt_bytes(v["build_fp_kb"] * 1024) if v.get("build_fp_kb") is not None else "—"
        build_time = f"`{fmt_ms(v['build_ms'])} ms`" if v.get("build_ms") is not None else "—"
        lines.append(
            f"| {rank[name]} | {MEMORY_DISPLAY.get(name, name)} | `{v['churn_fp_kb']:,.1f} KB` | "
            f"`{v['min_fp_kb']:,.1f} KB` | `{v['churn_rss_kb']:,.1f} KB` | "
            f"`{fmt_ms(v['churn_ms'])} ms` | `{build_fp}` | {build_time} |"
        )
    return "\n".join(lines), ordered


def build_selfhost_table(comp, ionet):
    rows = [key for key, _ in SELFHOST_ROWS]
    present = [key for key in rows if key in comp and key in ionet]
    lines = [
        "| Compiler / Language | Compute (11 kernels) | Build | Check | Fix Cycle | "
        "File Read | TCP Echo | HTTP | Binary Size |",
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
        lines.append(
            f"| {dict(SELFHOST_ROWS)[key]} | `{fmt_ms(compute)} ms` | "
            f"`{fmt_ms(c.get('build_ms'))} ms` | `{fmt_ms(c.get('check_ms'))} ms` | "
            f"`{fmt_ms(c.get('fix_cycle_ms'))} ms` | `{fmt_ms(io.get('read_ms'))} ms` | "
            f"`{fmt_rps(io['tcp_rps'])}` | `{fmt_rps(io['http_rps'])}` | {size_cell} |"
        )
    return "\n".join(lines), present


def build_framework_table(results):
    lines = [
        "| Framework | RSS Memory | Cold Start | `GET /` (Text) | `GET /json` | "
        "`GET /api/users/:id` | `POST /api/users` | Pipelined (d=16) |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for row in results:
        e = row["endpoints"]
        lines.append(
            f"| {row['name']} | `{row['rss_mb']:.2f} MB` | `{row['startup_ms']:.2f} ms` | "
            f"`{fmt_rps(e['plaintext']['rps'])}` | `{fmt_rps(e['json']['rps'])}` | "
            f"`{fmt_rps(e['param']['rps'])}` | `{fmt_rps(e['post_json']['rps'])}` | "
            f"`{fmt_rps(e['json_p16']['rps'])}` |"
        )
    return "\n".join(lines)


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


def quick_check_section(comp):
    text = QUICK_CHECK.read_text().strip() if QUICK_CHECK.exists() else "not recorded"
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
            f"| {LANG_DISPLAY.get(name, name)} | `{fmt_ms(v['build_ms'])}` | {size_cell} |"
        )
    return text, "\n".join(lines)


def main():
    for path, expected in META["inputs"].items():
        if hashlib.sha256((ROOT / path).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"{path} changed. Record the new run in bench/macos-run.json first.")
    comp = load("bench20/results_compute_dev.json")
    ionet = load("bench20/results_io_net.json")
    memory = load("bench20/results_memory_22langs.json")
    stdlib = load("bench_stdlib/results_stdlib_20langs.json")["results_ms"]
    crypto = load("bench_stdlib/results_prod_crypto_gzip.json")
    crypto = crypto.get("results_ms", crypto)  # Also accept archived flat results.
    frameworks = load("bench_frameworks/results_frameworks.json")

    compute_table, compute_values, compute_ranks, compute_avg, compute_order = build_compute_table(comp, ionet)
    stdlib_table, stdlib_ranks, stdlib_avg, _ = build_stdlib_table(stdlib)
    crypto_table, crypto_ranks, crypto_avg, crypto_order = build_crypto_table(crypto)
    memory_table, memory_order = build_memory_table(memory)
    selfhost_table, _ = build_selfhost_table(comp, ionet)
    framework_table = build_framework_table(frameworks)
    quick_text, quick_table = quick_check_section(comp)

    luma_http = ionet["Luma"]["http_rps"]
    c_http = ionet["C"]["http_rps"]
    diff = abs(luma_http - c_http) / max(luma_http, c_http) * 100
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

    host, version, commit = META["host"], META["full"], META["base"]
    if not all(comp[key].get("verified") for key in ("Luma", "Luma-Selfhost")):
        raise SystemExit("Both recorded Luma runs must pass the compute checks")
    stdlib_text = stdlib_sentence(stdlib, stdlib_ranks, stdlib_avg)
    crypto_text = crypto_sentence(crypto, crypto_ranks, crypto_order)
    framework_text = framework_sentence(frameworks)

    luma_mem = memory["Luma"]
    selfhost_mem = memory.get("Luma-Selfhost", {})
    memory_text = (
        "Peak physical memory footprint (`/usr/bin/time -l`, `peak memory footprint`) and "
        "maximum resident set size for a 200,000-iteration string-churn workload and a minimal "
        "runtime; lower is better. Ranking uses the churn footprint first, then the minimum "
        "footprint and the churn time. "
        f"Luma recorded `{luma_mem['churn_fp_kb']:,.1f} KB` on the churn workload "
        f"(`{fmt_ms(luma_mem['churn_ms'])} ms`) and `{luma_mem['min_fp_kb']:,.1f} KB` at minimum. "
        f"Its compiler build peaked at `{fmt_bytes(luma_mem['build_fp_kb'] * 1024)}` "
        f"(`{fmt_ms(luma_mem['build_ms'])} ms`)."
    )
    if selfhost_mem:
        memory_text += (
            f" The self-hosted compiler's build peaked at "
            f"`{fmt_bytes(selfhost_mem['build_fp_kb'] * 1024)}` "
            f"(`{fmt_ms(selfhost_mem['build_ms'])} ms`)."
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
    selfhost_text = (
        "This run used an older [self-hosted compiler](../compiler_selfhost/) before removal of its incorrect ARM64 optimizations. Its times cannot establish current performance. "
        "This comparison uses the same eleven compute kernels as the table above. "
        f"The self-hosted compiler recorded `{fmt_ms(sh_k)} ms` against `{fmt_ms(luma_k)} ms` "
        f"for the full compiler, and checked the source in `{fmt_ms(sh_c['check_ms'])} ms` against "
        f"`{fmt_ms(luma_c['check_ms'])} ms`. " + size_text
    )

    doc = f"""# Benchmark results on macOS

These [recorded measurements](macos-run.json) come from {host}.
The full compiler used Luma {version} based on `{commit}` with local ARM64 changes.
The self-hosted rows used **{META['selfhost']}**, including the memory, I/O and build tables.
The standard library timings predate the subsequent cache corrections.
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

The [HTTP test](bench20/results_io_net.json) used one persistent connection and
the median of three rounds. {http_compare}

### Compute, development tools, files and networking

{compute_table}

The Luma language server completed the same in-memory check and fix in
`{fmt_ms(comp['Luma'].get('lsp_fix_cycle_ms'))} ms`. The self-hosted compiler is
listed in its own section below.

## Standard library

{stdlib_text}

The [runner](bench_stdlib/bench_stdlib_20langs.py) checks eight outputs against
reference values. The random number test measures five million draws using
different generators and records the elapsed time without checking the output.
Missing measurements are excluded from the ranks and totals.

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

Best of three runs per language, all values in milliseconds. Languages use their
production crypto and compression stacks: OpenSSL and zlib for C and C++, the
Rust standard library and OpenSSL, CryptoKit and zlib for Swift, and the
language's own standard library elsewhere. Luma uses its zero-dependency
built-ins. Missing measurements are excluded, so a language that skipped a test
can rank above one that ran every test.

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
time per connection. Every framework reported zero errors.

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

From the repository root:

```sh
make
make dist-compilers
build/luma -V
build/dist/luma-macos-arm64 -V
python3 bench/bench20/bench_compute_dev.py
python3 bench/bench20/bench_io_net.py
python3 bench/bench20/bench_memory_all.py
python3 bench/bench_stdlib/bench_stdlib_20langs.py --output stdlib-new.json
python3 bench/bench_stdlib/bench_prod_crypto_gzip_tls.py --output production-new.json
python3 bench/bench_frameworks/run_bench_frameworks.py
python3 bench/desktop.py --luma build/luma > bench/bench20/results_compiler_quick.txt
```

Run each suite on an otherwise idle machine. Record the actual CPU, full compiler
base, local changes, both compiler versions and input digests in
`bench/macos-run.json` before running `python3 bench/make_results.py`.
Rendering the checked-in results requires only Python and the recorded inputs.
"""

    OUT.write_text(doc)
    print(f"Wrote {OUT} ({len(doc.splitlines())} lines)")


if __name__ == "__main__":
    main()
