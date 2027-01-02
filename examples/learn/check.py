"""Exercise the learning guide in scratch projects, or prepare a fresh practice directory."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def edit(path, old, new):
    text = path.read_text(encoding="utf8")
    if text.count(old) != 1:
        raise RuntimeError(f"Update the exercise for {path}. Expected one occurrence of {old!r}")
    path.write_text(text.replace(old, new), encoding="utf8")


def prepare(work, projects):
    shutil.copyfile(HERE / "first.lm", work / "first.lm")
    for name in ("pace", "report", "boxes"):
        shutil.copytree(HERE / name, work / name, ignore=shutil.ignore_patterns("build", ".luma"))
    if not projects:
        return

    # Keep learners' copies independent of the checkout, including its cached builds.
    for project, paths in {
        "healthcheck": ("src", "luma.toml", "sample.conf", "tests/basic.lm"),
        "chat": ("main.lm", "Makefile", "live/src/search.lm"),
        "mini_os": ("src", "boot.s", "image.ld", "boot_test.py", "Makefile"),
    }.items():
        for name in paths:
            src = HERE.parent / project / name
            dst = work / project / name
            dst.parent.mkdir(exist_ok=True, parents=True)
            if src.is_dir():
                shutil.copytree(src, dst)
            else:
                shutil.copyfile(src, dst)

    # One regression and two new acceptance tests. Leave the originals alone.
    edit(work / "healthcheck/src/rules.lm",
         '"heartbeat" && value < threshold', '"heartbeat" && value <= threshold')
    edit(work / "chat/main.lm", "line_count(buffer) == 201", "line_count(buffer) == 51")
    edit(work / "mini_os/boot_test.py", "if cell == bytes([expected, 14]):",
         'assert cell[1] == 10, ("spinner color", cell[1])\n'
         '            if cell == bytes([expected, 10]):')


def run(cwd, *cmd, code=0, contains=None, output=None):
    done = subprocess.run(cmd, cwd=cwd, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=45)
    if (done.returncode != code or (contains and contains not in done.stdout)
            or (output is not None and output != done.stdout)):
        raise RuntimeError(f"{cmd} in {cwd} returned {done.returncode}, expected {code}, "
                           f"wanted {contains or output!r}\n{done.stdout}")


def snippet(marker):
    guide = (ROOT / "docs/human/learn/README.md").read_text(encoding="utf8")
    blocks = [part.split("\n```", 1)[0] for part in guide.split("```typescript\n")[1:]]
    match, = [code for code in blocks if marker in code]
    return match + "\n"


def course(work, luma):
    run(work, luma, "first.lm", output="2\n")
    edit(work / "first.lm", "const after = 9;", "const after = 9;\nafter += 1;")
    run(work, luma, "check", "first.lm", code=1, contains="E0201")
    edit(work / "first.lm", "const after", "let after")
    run(work, luma, "first.lm", output="3\n")
    print("PASS first script and immutable binding diagnostic")

    report = work / "report"
    run(report, luma, "check")
    run(report, luma, "test", contains="3 passed")
    with (report / "tests/basic.lm").open("a", encoding="utf8") as tests:
        tests.write("\n" + snippet("function staysStill()"))
    run(report, luma, "test", contains="4 passed")
    run(report, luma, "run", "--", "7", "9", "9", "12", output="jobs=5\non pace\n")
    run(report, luma, "build", "--release")
    binary = report / "build/release/report"
    for readings, code, text in (
        (["7", "9", "9", "12"], 0, "jobs=5\non pace"),
        (["7", "7"], 0, "jobs=0\nstalled"),
        (["7", "8"], 0, "jobs=1\nslow"),
        (["7", "2", "11"], 2, "counter reset"),
        (["7"], 2, "need at least two readings"),
        (["7", "-2"], 2, "negative reading"),
        (["7", "oops"], 2, "invalid reading: oops"),
        (["0", "9223372036854775807"], 0, "jobs=9223372036854775807\non pace"),
    ):
        run(report, binary, *readings, code=code, output=text + "\n")
    edit(report / "src/readings.lm", "for (const i", "samples[0] = 0;\n    for (const i")
    run(report, luma, "check", code=1, contains="E0201")
    edit(report / "src/readings.lm", "samples[0] = 0;\n    for (const i", "for (const i")
    run(report, luma, "check")
    print("PASS readings, resets, invalid input and the read-only slice")

    run(work, luma, "new", "viewer")
    viewer = work / "viewer"
    (viewer / "src/main.lm").write_text(snippet("println(status("), encoding="utf8")
    run(viewer, luma, "check", code=1, contains="E0305")
    run(viewer, luma, "install", "--path", "../pace")
    run(viewer, luma, "run", output="on pace\n")
    run(viewer, luma, "test", contains="1 passed")
    (viewer / "tests/basic.lm").write_text(snippet("function exactlyOnTarget()"), encoding="utf8")
    run(viewer, luma, "test", contains="1 passed")
    edit(work / "pace/src/main.lm", 'return "on pace";', 'return "ready";')
    run(viewer, luma, "run", output="ready\n")
    run(viewer, luma, "test", code=1, contains="1 failed")
    edit(work / "pace/src/main.lm", 'return "ready";', 'return "on pace";')
    run(viewer, luma, "test", contains="1 passed")
    run(report, luma, "test", contains="4 passed")
    print("PASS offline installation, package regression and repair in both applications")

    boxes = work / "boxes"
    run(boxes, luma, "check")
    run(boxes, luma, "test", contains="6 passed")
    run(boxes, luma, "run", "--", "17", "8", output="3\n")
    run(boxes, luma, "build", "--release")
    binary = boxes / "build/release/boxes"
    run(boxes, binary, "16", "8", output="2\n")
    run(boxes, binary, "5", "0", code=2, output="capacity must be positive\n")
    run(boxes, binary, str(2**63 - 1), "2", output="4611686018427387904\n")
    print("PASS whole and partial boxes, capacity errors and maximum item count")

    find = HERE / "find.lm"
    run(ROOT, luma, find, "integer division", contains="docs/human/learn/reference.md:")
    run(ROOT, luma, find, "getPath", contains="docs/human/learn/builtins.md:")
    run(ROOT, luma, find, "WAITREADABLE", contains="docs/ai/parts/modules.md:")
    run(ROOT, luma, find, "sqlite", contains="docs/human/learn/reference.md:")
    run(ROOT, luma, find, "NoSuchLookupKey", code=1, contains="No matching reference entries")
    run(ROOT, luma, find, code=2, contains="Usage")
    print("PASS local API and package search")


def project_tests(work, luma):
    service = work / "healthcheck"
    run(service, luma, "test", code=1, contains="1 failed")
    edit(service / "src/rules.lm", '"heartbeat" && value <= threshold',
         '"heartbeat" && value < threshold')
    run(service, luma, "test", contains="3 passed")
    run(service, luma, "run", "--", "--check", "sample.conf", output="valid config, 4 checks\n")
    print("PASS Healthcheck threshold regression and repair")

    chat = work / "chat"
    command = ("make", "-s", f"LUMA={luma}", "test")
    run(chat, *command, code=2, contains="assertion failed")
    edit(chat / "main.lm", "lines > 201", "lines > 51")
    edit(chat / "main.lm", "lines - 201", "lines - 51")
    run(chat, *command, contains="Chat self-test passed")
    print("PASS 50-message history in GTK")

    kernel = work / "mini_os"
    run(kernel, *command, code=2, contains="('spinner color', 14)")
    edit(kernel / "src/main.lm", "0x0e00", "0x0a00")
    run(kernel, *command)
    print("PASS green spinner and timer interrupt in QEMU")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--luma", type=Path, default=ROOT / "build/luma")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--projects", action="store_true", help="include the GTK and QEMU exercises")
    mode.add_argument("--prepare", type=Path, help="copy the exercises to a new directory and exit")
    args = parser.parse_args()
    if args.prepare:
        if args.prepare.exists():
            parser.error("choose a new directory to keep your existing files intact")
        args.prepare.mkdir(parents=True)
        prepare(args.prepare, True)
        print(f"Practice projects ready in {args.prepare}")
        return
    luma = args.luma.resolve()
    if args.projects and os.getenv("PYTHONOPTIMIZE"):
        parser.error("enable Python assertions for the QEMU boot test")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        prepare(work, args.projects)
        course(work, luma)
        if args.projects:
            project_tests(work, luma)


if __name__ == "__main__":
    main()
