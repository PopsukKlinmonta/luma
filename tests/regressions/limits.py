#!/usr/bin/env python3
"""Programs that are very large, very deep, or at the limit of a compiler table.

Each one has to run with the right output, or stop with the error named here. Every case was
a crash, a hang, a false syntax error or a wrong result before.

Usage: limits.py COMPILER [--target T] [--runner CMD] [--jobs N]
"""
import argparse
import os
import shlex
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def rep(n, f):
    return "".join(f(i) for i in range(n))


def body(text):
    return "function main() {\n" + text + "}\n"


ONE = body("println(1);")
AP = "function ap(f: (i64) => i64, x: i64): i64 { return f(x); }\n"
LARGE = "a function is too large for ARM64"
RUNS = []       # name, source, output, exit code, error that is accepted instead
STOPS = []      # name, source, part of the error


def runs(name, src, out, code=0, or_error=None):
    RUNS.append((name, src, out, code, or_error))


def stops(name, src, error):
    STOPS.append((name, src, error))


# ---- Depth ----------------------------------------------------------------------------------
runs("parentheses 50", body("println(" + "(" * 50 + "1" + ")" * 50 + ");"), "1\n")
for what, text in (
        ("parentheses", "println(" + "(" * 2000000 + "1" + ")" * 2000000 + ");"),
        ("calls", "println(" + "f(" * 2000000 + "1" + ")" * 2000000 + ");"),
        ("indexes", "let a = [0, 0]; println(" + "a[" * 2000000 + "0" + "]" * 2000000 + ");"),
        ("ifs", "if (true) {" * 200000 + "}" * 200000),
        ("loops", "while (true) {" * 200000 + "}" * 200000),
        ("blocks", "{" * 2000000 + "}" * 2000000)):
    stops("nested " + what, "function f(a: i64): i64 { return a; }\n" + body(text), "nested too deeply")
runs("parentheses 150000", body("println(" + "(" * 150000 + "1" + ")" * 150000 + ");"), "1\n")
stops("nested match 200000", body("println(" + "match(" * 200000 + "1" + ")" * 200000 + ");"), "error")
runs("long sum", body("let a = 1; println(a" + " +% a" * 20000 + ");"), "20001\n")
runs("operators 1000000", body("let a = true; println(" + "!" * 1000000 + "a);"), "true\n")
runs("long &&", body("let a = true; println(a" + " && a" * 20000 + ");"), "true\n")

TERMS = "return x + 3 * y" + " + y + 5 * x + y" * 20000 + ";"
runs("long checked sum", "function f(x: i64, y: i64): i64 { " + TERMS + " }\n" + body("println(f(1, 2));"),
     f"{1 + 6 + 20000 * 9}\n", 0, LARGE)

# ---- Tables ---------------------------------------------------------------------------------
runs("explicit generic calls 300", "function id<T>(a: T): T { return a; }\n" +
     body(rep(300, lambda i: f"println(id<i64>({i}));\n")), rep(300, lambda i: f"{i}\n"))
runs("generic functions 3000", rep(3000, lambda i: f"function g{i}<T>(a: T): T {{ return a; }}\n") +
     body('println(g2999(5)); println(g0("x"));'), "5\nx\n")
runs("generic structs 40", rep(40, lambda i: f"struct G{i}<T> {{ a: T }}\n") +
     body("const g = G39<i64> { a: 7 }; println(g.a);"), "7\n")
runs("trait methods 300", "trait T { " + rep(300, lambda i: f"function m{i}(self): i64; ") + "}\n" + ONE, "1\n")
runs("bounded functions 300", "trait T { function m(self): i64; }\n" +
     rep(300, lambda i: f"function f{i}<A: T>(a: A): i64 {{ return 1; }}\n") + ONE, "1\n")
runs("closures 8200", AP + body("let s: i64 = 0; const k = 3;\n" +
     rep(8200, lambda i: f"s += ap((x) => x + k, {i});\n") + "println(s);"), f"{sum(range(8200)) + 3 * 8200}\n")
runs("null checks 70", "function f(a: i64?): i64 {\n" + rep(70, lambda i: f"const v{i}: i64? = {i};\n") +
     "if (" + " && ".join(f"v{i} != null" for i in range(70)) + ") { return v69 + 1; } return 0; }\n" +
     body("println(f(1));"), "70\n")
stops("null check 70 no longer valid", "function f(a: i64?): i64 {\n" + rep(70, lambda i: f"let v{i}: i64? = {i};\n") +
      "if (" + " && ".join(f"v{i} != null" for i in range(70)) + ") { v69 = null; return v69 + 1; } return 0; }\n" +
      body("println(f(1));"), "error")
runs("null check 70 renewed", "function f(a: i64?): i64 {\n" + rep(70, lambda i: f"let v{i}: i64? = {i};\n") +
     "if (" + " && ".join(f"v{i} != null" for i in range(70)) + ") { v3 = 9; if (v3 != null) { return v3 + v69; } } return 0; }\n" +
     body("println(f(1));"), "78\n")
stops("traits 65", rep(65, lambda i: f"trait T{i} {{ function m{i}(self): i64; }}\n") + ONE, "too many traits")
STRUCT_CHAIN_18 = "struct L0 { a: i64, b: i64 }\n" + rep(18, lambda i: f"struct L{i + 1} {{ a: L{i}, b: L{i} }}\n")
stops("struct size over 6 MiB", STRUCT_CHAIN_18 + "struct L19 { a: L18, b: L18 }\n" + ONE, "struct size exceeds the maximum")
stops("generic struct size over 6 MiB", STRUCT_CHAIN_18 + "struct Pair<T> { a: T, b: T }\nstruct Wrap { p: Pair<L18> }\n" + ONE, "struct size exceeds the maximum")
runs("struct size at 6 MiB", STRUCT_CHAIN_18 + "struct Max { a: L18, b: L17 }\n" + body("println(Max.SIZE);"), "6291456\n")
stops("functions 300000", rep(300000, lambda i: f"function f{i}() {{ }}\n") + ONE, "too large for one build")
stops("errors in a long line", "function main() { " + "x = 1; " * 50000 + "}\n", "100")
stops("errors 5000", body(rep(5000, lambda i: f"x{i} = 1;\n")), "100")

# ---- Function numbers used to meet the numbers of built-in functions, from 65,536 up ---------
runs("function values 66000", rep(66000, lambda i: f"function f{i}(x: i64): i64 {{ return x + {i}; }}\n") + AP +
     body("println(ap(f65999, 1)); println(ap(f65700, 1)); println(ap(f3, 1));"), "66000\n65701\n4\n")

# ---- Many variables around a closure: their types were lost, and the output was wrong --------
KINDS = (lambda i: (f'let v{i} = "s{i}";', f"s{i}"), lambda i: (f"let v{i}: u8 = {i % 200};", f"{i % 200}"),
         lambda i: (f"let v{i} = {i}.5;", f"{i}.5"), lambda i: (f"let v{i}: i32 = -{i + 1};", f"-{i + 1}"),
         lambda i: (f"let v{i} = {'true' if i % 2 else 'false'};", "true" if i % 2 else "false"))
for n in (300, 520, 2000):
    made = [KINDS[i % 5](i) for i in range(n)]
    decl, want = [a + "\n" for a, _ in made], "7\n" + "".join(b + "\n" for _, b in made)
    use = rep(n, lambda i: f"println(v{i});\n")
    runs(f"variables {n}, closure", AP + body("".join(decl) + "println(ap((x) => x + 3, 4));\n" + use), want)
    runs(f"variables {n} around a closure", AP + body("".join(decl[:n // 2]) + "println(ap((x) => x + 3, 4));\n" +
         "".join(decl[n // 2:]) + use), want)
    runs(f"closure with {n} variables", AP + body("".join(decl) + "println(ap((x) => { " +
         rep(n, lambda i: f"const w{i} = x + {i}; ") + f"return w{n - 1} - {n - 4}; }}, 4));\n" + use), want)

# ---- Large functions: ARM64 branches reach 1 MiB ---------------------------------------------
n = 33000
runs("variables in use 33000", "function f(a: i64): i64 {\n" + rep(n, lambda i: f"let v{i} = a + {i};\n") +
     "let s = 0;\n" + rep(n, lambda i: f"s += v{i};\n") + "return s; }\n" + body("println(f(1));"),
     f"{n + n * (n - 1) // 2}\n")
n = 120000
s = 0
for _ in range(n):
    s = (s ^ 1) + 2
runs("checks 120000", "function f(a: i64, b: i64): i64 { let s: i64 = 0;\n" + "s = (s ^ a) + b;\n" * n +
     "return s; }\n" + body("println(f(1, 2)); println(f(1, 9223372036854775807));"), f"{s}\n", 101)
x = 0
for i in range(n):
    x ^= i * 7919 & 0x7fffffff
steps = rep(n, lambda i: f"s ^= {i * 7919 & 0x7fffffff};\n")
runs("loop body 120000", "function f(a: i32): i32 { let s = a; let k = 0; while (k < 3) {\n" + steps +
     "k += 1; } return s; }\n" + body("println(f(1));"), f"{1 ^ x}\n", 0, LARGE)
runs("if body 120000", "function f(a: i32): i32 { let s = a; if (a == 2) {\n" + steps + "} return s; }\n" +
     body("println(f(1));"), "1\n", 0, LARGE)
runs("repeated by its last call 120000", "function f(n: i64, a: i64): i64 { if (n <= 0) { return a; } let s = a;\n" + steps +
     "return f(n - 1, s); }\n" + body("println(f(3, 1));"), f"{1 ^ x}\n")
stops("variables 70000", body(rep(70000, lambda i: f"let v{i}: i64 = {i};\n")), "more than 65,536 variables")
for word in ("break", "continue"):
    def loop(n):
        return body("let i: i64 = 0; let s: i64 = 0; while (i < 3) { i += 1;\n" +
                    rep(n, lambda k: f"if (s == {k + 7}) {{ {word}; }}\n") +
                    f"if (s == 2) {{ {word}; }} s += 1; }} println(s); println(i);")
    runs(f"{word} 20000", loop(20000), "2\n3\n")
    stops(f"{word} 70000", loop(70000), "more than 65,536 break or continue")

# ---- Large programs: an ARM64 address of a function reaches 1 MiB too ------------------------
many = rep(20000, lambda i: f"function f{i}(a: i64, b: i64): i64 {{ let s = a; for (let i: i64 = 0; i < b; i += 1) "
           f"{{ s = (s * 3 + {i}) % 1000003; }} return s; }}\n")
runs("far function values", AP + "function early(x: i64): i64 { const k = 5; return ap((y) => y * k, x); }\n"
     "function early2(x: i64): i64 { return ap(last, x); }\n" + many +
     "function last(x: i64): i64 { return x + 2; }\n" + body("let s: i64 = 1;\n" +
     rep(20000, lambda i: f"s = f{i}(s, 2);\n") + "println(s > 0); println(early(3)); println(early2(3));"),
     "true\n15\n5\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compiler")
    ap.add_argument("--target")
    ap.add_argument("--runner", default="")
    ap.add_argument("--jobs", type=int, default=min(4, os.cpu_count() or 1))
    a = ap.parse_args()
    luma = str(Path(a.compiler).resolve())
    to = ["--target", a.target] if a.target else []

    with tempfile.TemporaryDirectory() as tmp:
        def build(k, src, flags):
            p = Path(tmp, f"{k}.lm")
            p.write_text(src)
            exe = Path(tmp, f"{k}.exe")
            r = subprocess.run([luma, "build", str(p), "-o", str(exe), *to, *flags], capture_output=True,
                               text=True, errors="replace", timeout=60)
            return r.returncode, r.stdout + r.stderr, exe

        def one(job):
            k, flags, (name, src, *want) = job
            where = f"{name}{' --release' if flags else ''}"
            try:
                code, text, exe = build(k, src, flags)
                if len(want) == 1:
                    if code not in (1, 2) or want[0] not in text or len(text) > 100000:
                        return f"{where}: exit {code}, expected the error '{want[0]}', got {text[:200]!r}"
                    return None
                out, rc, or_error = want
                if code:
                    if or_error and code in (1, 2) and or_error in text:
                        return None
                    return f"{where}: the build failed with {code}: {text[:200]!r}"
                r = subprocess.run([*shlex.split(a.runner), str(exe)], capture_output=True, text=True,
                                   errors="replace", timeout=60)
                exe.unlink()
                if (r.stdout, r.returncode) != (out, rc):
                    return f"{where}: exit {r.returncode}, output ends {r.stdout[-60:]!r}, expected {rc}, {out[-60:]!r}"
            except subprocess.TimeoutExpired:
                return f"{where}: no end after 60 s"
            return None

        jobs = [(f, c) for c in RUNS + STOPS for f in ([], ["--release"])]
        with ThreadPoolExecutor(a.jobs) as pool:
            bad = [r for r in pool.map(one, [(k, f, c) for k, (f, c) in enumerate(jobs)]) if r]
    for line in bad:
        print("  " + line)
    print(f"limits: {len(jobs) - len(bad)} of {len(jobs)} builds right")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
