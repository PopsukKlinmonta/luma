"""Validate a completed Healthcheck soak and print a Markdown report."""

import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile


def read_samples(lines, expected):
    rows = []
    end = None
    end_line = None
    previous_time = previous_restart = 0
    for n, line in enumerate(lines, 1):
        try:
            row = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ValueError(f"line {n}: invalid JSON: {exc.msg}") from None
        if not isinstance(row, dict):
            raise ValueError(f"line {n}: expected a JSON object")
        if end is not None:
            raise ValueError(f"line {n} follows the completion record")
        if row.get("complete") is True:
            end = row
            end_line = n
            continue
        try:
            duration = row["active_seconds"] - previous_time
            if duration <= 0 or not math.isfinite(row["seconds"]) or row["seconds"] <= 0 or row["seconds"] < duration - .001:
                raise ValueError(f"invalid window duration on line {n}")
            if row["restarts"] not in (previous_restart, previous_restart + 1) or (not rows and row["restarts"]):
                raise ValueError(f"invalid restart number on line {n}")
            if not 0 < row["connections"] <= row["requests"]:
                raise ValueError(f"invalid counts on line {n}")
            if not math.isfinite(row["p99_us"]) or row["p99_us"] < 0:
                raise ValueError(f"invalid latency on line {n}")
            for side in ("first", "last"):
                for role in ("watcher", "reader"):
                    values = row[side][role]
                    if min(values["rss_kib"], values["fds"]) < 0:
                        raise ValueError(f"invalid resource count on line {n}")
            _ = row["target"]
        except KeyError as exc:
            raise ValueError(f"line {n}: missing field {exc.args[0]}") from None
        except TypeError as exc:
            raise ValueError(f"line {n}: invalid field type: {exc}") from None
        previous_time, previous_restart = row["active_seconds"], row["restarts"]
        rows.append(row)
    if not rows or not end:
        raise ValueError("incomplete run, missing windows or completion record")
    if expected is not None and previous_time != expected:
        raise ValueError(f"expected {expected} active seconds, found {previous_time}")
    try:
        for key in ("requests", "connections"):
            if end[key] != sum(row[key] for row in rows):
                raise ValueError(f"{key} total differs from the completion record")
        if end["restarts"] != previous_restart or any(row["target"] != end["target"] for row in rows):
            raise ValueError("restart count or target mismatch")
        if not math.isfinite(end["wall_seconds"]) or end["wall_seconds"] <= 0 or end["wall_seconds"] < previous_time - .001:
            raise ValueError("invalid total wall time")
    except KeyError as exc:
        raise ValueError(f"line {end_line}: missing field {exc.args[0]}") from None
    except TypeError as exc:
        raise ValueError(f"line {end_line}: invalid field type: {exc}") from None
    return rows, end


def report(rows, end):
    active = rows[-1]["active_seconds"]
    wall = end["wall_seconds"]
    p99s = [row["p99_us"] for row in rows]
    groups = defaultdict(list)
    for row in rows:
        groups[row["restarts"]].append(row)
    yield f'# Healthcheck load test on {end["target"]}'
    yield ''
    yield (f'{end["requests"]:,} verified replies over {end["connections"]:,} connections '
           f'with {end["restarts"]} service restart{"s" if end["restarts"] != 1 else ""}. '
           f'The test ran for {active:,} active seconds '
           f'and {wall:,.3f} seconds including restarts.')
    yield ''
    yield (f'Throughput was {end["requests"]/wall:.3f} requests/s including restarts. '
           f'The median window p99 was {statistics.median(p99s):,.1f} µs. '
           f'The highest window p99 was {max(p99s):,.1f} µs.')
    yield ''
    yield 'Each row covers one pair of processes. Memory and open descriptors are first → last samples with a connection open.'
    yield ''
    yield '| Restarts | Requests/s while active | Worst window p99 (µs) | Watcher KiB | Reader KiB | Watcher FDs | Reader FDs |'
    yield '| ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    for restart, windows in groups.items():
        rate = sum(w["requests"] for w in windows) / sum(w["seconds"] for w in windows)
        peak = max(w["p99_us"] for w in windows)
        first, last = windows[0]["first"], windows[-1]["last"]
        values = [f'{first[role][key]} → {last[role][key]}'
                  for key in ("rss_kib", "fds") for role in ("watcher", "reader")]
        yield f'| {restart} | {rate:.3f} | {peak:,.1f} | ' + ' | '.join(values) + ' |'
    yield ''
    yield ('The request rate is paced. Each window stores its own p99. '
           'A whole-run latency percentile requires the individual latencies or a mergeable histogram.')


def self_test():
    sample_row = {
        "target": "x86_64", "restarts": 0, "active_seconds": 2, "seconds": 2.0,
        "requests": 20, "connections": 2, "p99_us": 120.5,
        "first": {"watcher": {"rss_kib": 100, "fds": 4}, "reader": {"rss_kib": 120, "fds": 5}},
        "last": {"watcher": {"rss_kib": 100, "fds": 4}, "reader": {"rss_kib": 120, "fds": 5}},
    }
    second_missing = dict(sample_row, active_seconds=4)
    del second_missing["p99_us"]
    second_valid = dict(sample_row, active_seconds=4)
    complete = {
        "complete": True, "target": "x86_64", "requests": 40,
        "connections": 4, "restarts": 0, "wall_seconds": 4.05,
    }
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name, content, expected_tokens in (
            ("list.jsonl", "[]\n", ("line 1", "JSON object")),
            ("null.jsonl", "null\n", ("line 1", "JSON object")),
            ("int.jsonl", "7\n", ("line 1", "JSON object")),
            ("missing_p99.jsonl",
             json.dumps(sample_row) + "\n" + json.dumps(second_missing) + "\n",
             ("line 2", "p99_us")),
            ("bad_json.jsonl", json.dumps(sample_row) + "\n{bad\n", ("line 2", "invalid JSON")),
            ("bad_type.jsonl",
             json.dumps(dict(sample_row, p99_us="fast")) + "\n",
             ("line 1", "invalid field type")),
        ):
            path = root / name
            path.write_text(content, encoding="utf-8")
            result = subprocess.run([sys.executable, __file__, str(path)],
                                    capture_output=True, text=True)
            assert result.returncode == 2, (name, result)
            assert "Traceback" not in result.stderr, (name, result.stderr)
            for token in expected_tokens:
                assert token in result.stderr, (name, token, result.stderr)
        valid = root / "valid.jsonl"
        valid.write_text("\n".join(json.dumps(r) for r in (sample_row, second_valid, complete)) + "\n",
                         encoding="utf-8")
        result = subprocess.run([sys.executable, __file__, str(valid), "--seconds", "4"],
                                capture_output=True, text=True)
        assert result.returncode == 0, result
        assert result.stdout.startswith("# Healthcheck load test on x86_64"), result.stdout
    print("PASS soak_report self-test")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", nargs="?", type=Path)
    parser.add_argument("--seconds", type=int, help="require this many active seconds")
    parser.add_argument("--self-test", action="store_true", help="verify error handling on malformed logs")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        raise SystemExit(0)
    if args.log is None:
        parser.error("the following arguments are required: log")
    try:
        with args.log.open(encoding="utf-8") as source:
            result = read_samples(source, args.seconds)
        print("\n".join(report(*result)))
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.error(str(exc))
