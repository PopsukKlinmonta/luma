"""Run both standalone entry points with disposable toolchains and reports."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import bench_stdlib_20langs as std


def install(path, body):
    path.write_text(f"#!{sys.executable}\n" + body)
    path.chmod(0o755)


def exercise(root, script, tracked, production):
    folder = root / "bench" / "bench_stdlib"
    folder.mkdir(parents=True)
    for name in (script, "bench_cli.py"):
        shutil.copyfile(Path(__file__).with_name(name), folder / name)
    tools = root / "bin"
    tools.mkdir()
    env = dict(os.environ, PATH=str(tools), TMPDIR=str(root))
    install(tools / "clang", 'import sys\nsys.exit("build failed")\n')
    # A partial run must never contribute a best time.
    install(tools / "node", '''import sys
from pathlib import Path
counter = Path("counter")
count = int(counter.read_text()) + 1 if counter.exists() else 1
counter.write_text(str(count))
if count == 3:
    sys.exit("third run failed")
print("crc32=1.5")
''')
    checks = [std.EXPECTED_SHA, std.EXPECTED_MD5, std.EXPECTED_HMAC, std.EXPECTED_B64E_SUM,
              std.EXPECTED_B64D_SUM, std.EXPECTED_HEX_SUM, 1, std.EXPECTED_TIME_OK,
              std.EXPECTED_PATH_SUM]
    lines = [f"{key} 1000000 {value}" for key, value in zip(std.BENCH_KEYS, checks)]
    fixture = "crc32=2" if production else "\n".join(lines)
    install(tools / "python3", f"print({fixture!r})\n")
    reference = folder / tracked
    reference.write_text("saved")
    output = root / "result.json"

    def run(*args):
        (root / "counter").unlink(missing_ok=True)
        result = subprocess.run([sys.executable, "-B", folder / script, *args], env=env,
                                cwd=root, timeout=20, capture_output=True, text=True)
        assert not list(root.glob("luma_*")), list(root.iterdir())
        assert reference.read_text() == "saved"
        return result

    assert run().returncode == 1
    assert not output.exists()
    result = run("--output", output)
    assert result.returncode == 1, result
    data = json.loads(output.read_text())
    assert "Python 3" in data["results_ms"]
    assert any(name.startswith("Rust ") for name in data["skipped"])
    failed = next(v for k, v in data["failures"].items() if k.startswith("C ("))
    assert failed["command"][0] == "clang" and failed["returncode"] == 1
    assert "build failed" in failed["stderr"]
    assert "Node.js 22" not in data["results_ms"]
    assert "third run failed" in data["failures"]["Node.js 22"]["stderr"]
    assert run("--output", reference).returncode == 2


if __name__ == "__main__":
    for script, name, production in (
        ("bench_prod_crypto_gzip_tls.py", "results_prod_crypto_gzip.json", True),
        ("bench_stdlib_20langs.py", "results_stdlib_20langs.json", False),
    ):
        with tempfile.TemporaryDirectory() as tmp:
            exercise(Path(tmp), script, name, production)
        print("PASS", script)
