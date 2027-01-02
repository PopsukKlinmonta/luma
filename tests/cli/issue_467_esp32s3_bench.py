#!/usr/bin/env python3
"""Host build test for bench/esp32s3 and optional smoke render for bench/race (#467)."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import types

ROOT = Path(__file__).resolve().parents[2]
ESP_DIR = ROOT / "bench/esp32s3"
MAIN_DIR = ESP_DIR / "main"


def load_summarize():
    """Import bench/esp32s3/run.py summarize() even when pyserial is not installed."""
    injected = False
    if "serial" not in sys.modules:
        try:
            __import__("serial")
        except ImportError:
            sys.modules["serial"] = types.ModuleType("serial")
            injected = True
    try:
        spec = importlib.util.spec_from_file_location("esp32s3_run", ESP_DIR / "run.py")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.summarize
    finally:
        if injected:
            sys.modules.pop("serial", None)


def write_stubs(stub_dir: Path):
    (stub_dir / "freertos").mkdir(parents=True, exist_ok=True)
    (stub_dir / "esp_cpu.h").write_text(
        "#ifndef ESP_CPU_H\n"
        "#define ESP_CPU_H\n"
        "#include <stdint.h>\n"
        "static inline uint32_t esp_cpu_get_cycle_count(void) {\n"
        "    static uint32_t tick = 1000;\n"
        "    tick += 17;\n"
        "    return tick;\n"
        "}\n"
        "#endif\n"
    )
    (stub_dir / "freertos/FreeRTOS.h").write_text(
        "#ifndef FREERTOS_H\n"
        "#define FREERTOS_H\n"
        "#define pdMS_TO_TICKS(ms) (ms)\n"
        "#endif\n"
    )
    (stub_dir / "freertos/task.h").write_text(
        "#ifndef FREERTOS_TASK_H\n"
        "#define FREERTOS_TASK_H\n"
        "static inline void vTaskDelay(unsigned int ticks) { (void)ticks; }\n"
        "#endif\n"
    )


def build_and_run_bench(luma: Path, work: Path, audio_src: Path) -> str:
    stubs = work / "stubs"
    write_stubs(stubs)

    audio_text = audio_src.read_text()
    portable_lm = work / "portable.lm"
    portable_lm.write_text(audio_text.replace("function process16(", "function portable16("))

    audio_c = work / "audio.c"
    portable_c = work / "portable.c"
    checks_c = work / "checks.c"

    subprocess.run(
        [str(luma), "build", "--release", "--target", "esp32s3-c", str(audio_src), "-o", str(audio_c)],
        check=True, stdout=subprocess.DEVNULL, timeout=30,
    )
    subprocess.run(
        [str(luma), "build", "--release", "--target", "linux-kernel-c", str(portable_lm), "-o", str(portable_c)],
        check=True, stdout=subprocess.DEVNULL, timeout=30,
    )
    subprocess.run(
        [str(luma), "build", "--release", "--target", "esp32s3-c", str(MAIN_DIR / "checks.lm"), "-o", str(checks_c)],
        check=True, stdout=subprocess.DEVNULL, timeout=30,
    )

    plain_src = (MAIN_DIR / "plain.c").read_text()
    plain_host = work / "plain_host.c"
    plain_host.write_text(
        plain_src.replace(
            '__asm__("clamps %0, %1, 15" : "=a"(x) : "a"(x));',
            "x = clip(x);",
        )
    )

    host_main = work / "host_main.c"
    host_main.write_text("extern void app_main(void);\nint main(void) { app_main(); return 0; }\n")

    exe = work / "bench_host"
    subprocess.run(
        [
            "cc", "-O3", "-Wno-unknown-attributes",
            "-DCONFIG_IDF_TARGET_ESP32S3=1",
            "-DCONFIG_APP_BUILD_TYPE_RAM=1",
            "-DCONFIG_ESP_DEFAULT_CPU_FREQ_MHZ=240",
            f"-I{stubs}",
            str(MAIN_DIR / "bench.c"),
            str(plain_host),
            str(host_main),
            str(audio_c),
            str(portable_c),
            str(checks_c),
            "-o", str(exe),
        ],
        check=True, timeout=30,
    )
    res = subprocess.run([str(exe)], capture_output=True, text=True, check=True, timeout=15)
    return res.stdout


def check_esp32s3(luma: Path):
    summarize = load_summarize()
    with tempfile.TemporaryDirectory(prefix="luma_esp32s3_bench_") as tmp:
        work = Path(tmp)
        out = build_and_run_bench(luma, work / "good", MAIN_DIR / "audio.lm")
        assert "MISMATCH" not in out, out
        assert "LUMA_S3_OK" in out, out
        start = out.index("LUMA_S3 samples=")
        end = out.index("LUMA_S3_OK")
        lines = out[start:end].strip().splitlines()

        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            summarize(lines)
        assert "LUMA_S3_OK" in buf.getvalue()

        # Dropping one `cycles` line must be rejected by summarize().
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                summarize(lines[:-1])
        except ValueError:
            pass
        else:
            raise AssertionError("summarize() accepted output missing a cycles line")

        # Verify a broken audio.lm is caught by bench.c.
        bad_audio = work / "bad_audio.lm"
        bad_audio.write_text((MAIN_DIR / "audio.lm").read_text().replace("+|", "-|"))
        bad_out = build_and_run_bench(luma, work / "bad", bad_audio)
        assert "MISMATCH luma_s3" in bad_out and "LUMA_S3_OK" not in bad_out, bad_out


def check_race_film():
    missing = []
    for pkg in ("PIL", "numpy"):
        try:
            __import__(pkg)
        except ImportError:
            missing.append(pkg)
    if missing:
        print(f"SKIP race film render: missing Python package(s): {', '.join(missing)}")
        return

    from PIL import Image, ImageFont
    sys.path.insert(0, str(ROOT / "bench/race"))
    sys.path.insert(0, str(ROOT / "bench/compare"))
    import art as race_art
    import results as race_results
    import titles as race_titles

    with tempfile.TemporaryDirectory(prefix="luma_race_film_") as tmp:
        out = Path(tmp)
        assets = out / "assets"
        assets.mkdir()
        (out / "machine.json").write_text(json.dumps({"cpu": "Host Test CPU"}))
        compute = {lang: [[1.0 + i * 0.1] * 3 for i in range(15)] for lang in race_results.LANGS}
        network = {lang: [[[1000.0, 50.0]] * 3 for _ in range(5)] for lang in race_results.LANGS}
        (out / "compute.json").write_text(json.dumps(compute))
        (out / "network.json").write_text(json.dumps(network))
        for logo in race_results.LOGOS.values():
            Image.new("RGBA", (32, 32), (100, 120, 240, 255)).save(assets / f"{logo}.png")

        race = race_results.Race(out)
        orig_font = race_art.Art.font
        try:
            if not (assets / "Outfit.ttf").exists():
                race_art.Art.font = lambda self, size, weight: ImageFont.load_default()
            for wide in (False, True):
                a = race_art.Art(race, wide=wide, dark=wide)
                frame = a.track(0)(0.5)
                assert frame.size == (a.w * a.s, a.h * a.s)
                title_frame = race_titles.opening(a)(0.5)
                assert title_frame.size == (a.w * a.s, a.h * a.s)
        finally:
            race_art.Art.font = orig_font
    print("PASS race film frame render")


def main():
    luma = Path(sys.argv[1]).resolve()
    check_esp32s3(luma)
    check_race_film()
    print("PASS esp32s3 benchmark host build and summarize check")


if __name__ == "__main__":
    main()
