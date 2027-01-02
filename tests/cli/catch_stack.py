"""Check that caught errors discard pending operands even in nested handlers."""

from pathlib import Path
import platform
import resource
import subprocess
import sys
import tempfile


def host_target():
    mach = platform.machine().lower()
    if sys.platform == "darwin":
        return "macos-arm64" if mach in ("arm64", "aarch64") else "macos-x86_64"
    return "linux-arm64" if mach in ("arm64", "aarch64") else "x86_64"


def limit_stack():
    resource.setrlimit(resource.RLIMIT_STACK, (256 * 1024, 256 * 1024))


def many_sites(path):
    # The first failing site used to fall through after 64 successful ones.
    # Also check the oldest link of an inner handler and rethrow to the outer.
    successes = "        a += yes?;\n" * 64
    path.write_text(f"""function main() {{
    const yes: Result<i64, i64> = ok(1);
    const no: Result<i64, i64> = err(7);
    let a = 0;
    try {{
{successes}        a += no?;
    }} catch (e) {{ a += e; }}
    println(a);
    a = 0;
    try {{
{successes}        try {{
            a += no?;
{successes}        }} catch (inner) {{
            a += inner;
            a += no?;
        }}
        a += 1000;
    }} catch (outer) {{ a += outer; }}
    println(a);
}}
""")


def main():
    source = Path(__file__).with_suffix(".lm")
    with tempfile.TemporaryDirectory() as tmp:
        many = Path(tmp) / "many.lm"
        many_sites(many)
        target = host_target()
        exe = Path(tmp) / target
        for flags in ([], ["--release"]):
            for case, expected in [(source, b"100001\n450010\n"), (many, b"71\n78\n")]:
                subprocess.run([sys.argv[1], "build", "--target", target, *flags, case, "-o", exe],
                               check=True, timeout=15, stdout=subprocess.DEVNULL)
                output = subprocess.check_output([exe], timeout=10, preexec_fn=limit_stack)
                assert output == expected, (target, case, flags, output)
                print("PASS", target, case.name, flags)


if __name__ == "__main__":
    main()
