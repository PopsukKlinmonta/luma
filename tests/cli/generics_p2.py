#!/usr/bin/env python3
"""Issue #332: Generic trait bounds (E0405), 130+ bounded generic functions,
wrong type argument count, uninferable type arguments, and null/ok/err generic calls."""

from pathlib import Path
import subprocess
import sys
import tempfile


def check_cmd(compiler, src, *, expect_ok=False, expect_code=None):
    res = subprocess.run([compiler, "check", src], capture_output=True, text=True, timeout=20)
    log = res.stdout + res.stderr
    if expect_ok:
        assert res.returncode == 0, (src.name, log)
    else:
        assert res.returncode != 0, f"{src.name} unexpectedly succeeded:\n{src.read_text()}"
        if expect_code:
            assert f"error[{expect_code}]" in log, (src.name, expect_code, log)


def main():
    compiler = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="luma_generics_p2_") as tmp:
        root = Path(tmp)

        # 1. Plain call with a type that lacks the required trait -> E0405
        p1 = root / "plain_bound_fail.lm"
        p1.write_text("""
trait Area { function area(self): i64; }
struct Box { w: i64; }
function measure<T: Area>(x: T): i64 { return x.area(); }
function main() {
    const b = Box { w: 3 };
    println(measure(b));
}
""")
        check_cmd(compiler, p1, expect_code="E0405")

        # 2. 130 generic functions with trait bound T: Area -> call #129 & #130 with non-conforming type -> E0405
        fns = [f"function m{i}<T: Area>(x: T): i64 {{ return x.area() + {i}; }}" for i in range(130)]
        for idx in (0, 127, 128, 129):
            p2 = root / f"bound_{idx}.lm"
            p2.write_text(
                "trait Area { function area(self): i64; }\n"
                "struct Plain { w: i64; }\n"
                + "\n".join(fns)
                + f"\nfunction main() {{ const p = Plain {{ w: 1 }}; println(m{idx}(p)); }}\n"
            )
            check_cmd(compiler, p2, expect_code="E0405")

        # 3. Valid call to the 130th bounded generic function succeeds
        p2_ok = root / "bound_129_ok.lm"
        p2_ok.write_text(
            "trait Area { function area(self): i64; }\n"
            "struct Rect { w: i64; }\n"
            "impl Area for Rect { function area(self): i64 { return self.w * 2; } }\n"
            + "\n".join(fns)
            + "\nfunction main() { const r = Rect { w: 5 }; println(m129(r)); }\n"
        )
        check_cmd(compiler, p2_ok, expect_ok=True)

        # 4. Wrong number of explicit type arguments
        p3 = root / "wrong_targs.lm"
        p3.write_text("""
function id<T>(x: T): T { return x; }
function main() { println(id<i64, str>(1)); }
""")
        check_cmd(compiler, p3)

        # 5. Type argument that cannot be inferred from call arguments
        p4 = root / "uninferable.lm"
        p4.write_text("""
function unit<T>(): i64 { return 1; }
function main() { println(unit()); }
""")
        check_cmd(compiler, p4)

        # 6. Calling generic function with bare null, ok(1), err("x")
        for name, expr in (
            ("call_null", "id(null)"),
            ("call_ok", "id(ok(1))"),
            ("call_err", 'id(err("x"))'),
        ):
            p5 = root / f"{name}.lm"
            p5.write_text(f"""
function id<T>(x: T): T {{ return x; }}
function main() {{ const v = {expr}; }}
""")
            # Bare null/ok/err have no concrete type for T unless annotated; must be rejected cleanly (no crash)
            res = subprocess.run([compiler, "check", p5], capture_output=True, text=True, timeout=15)
            assert res.returncode in (0, 1), (name, res.returncode, res.stderr)
            assert res.returncode == 1, f"{name} expected clean rejection for untyped {expr}"

        # 7. Calling generic function with typed optional / Result values succeeds and runs
        p6 = root / "typed_opt_res.lm"
        p6.write_text("""
function wrap<T>(x: T): T { return x; }
function main() {
    const a: i64? = null;
    const b: i64? = 42;
    const r1: Result<i64, str> = ok(7);
    const r2: Result<i64, str> = err("nope");
    println(wrap<i64?>(a) ?? -1);
    println(wrap<i64?>(b) ?? -1);
    switch (wrap<Result<i64, str>>(r1)) {
        case ok(v): { println(v); }
        case err(e): { println(e); }
    }
    switch (wrap<Result<i64, str>>(r2)) {
        case ok(v): { println(v); }
        case err(e): { println(e); }
    }
}
""")
        exe = root / "typed_opt_res"
        subprocess.run([compiler, "build", p6, "-o", exe], check=True, stdout=subprocess.DEVNULL, timeout=15)
        out = subprocess.check_output([exe], text=True, timeout=10)
        assert out == "-1\n42\n7\nnope\n", out

    print("PASS generics_p2 (E0405, 130 bounded generics, arity/inference, null/ok/err)")


if __name__ == "__main__":
    main()
