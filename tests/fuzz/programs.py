#!/usr/bin/env python3
"""Random valid programs with known answers.

Every program is generated twice: as Luma, and as a Python model with the same integer
widths, overflow checks and bounds checks. Each build of the Luma program has to print what
the model prints and stop with the same error.

Usage: programs.py COMPILER [--count N] [--seed N] [--target T] [--runner CMD] [--bundle N] [--keep DIR] [--jobs N]

--bundle puts N programs in one executable, for systems where starting a new file is slow.
A failure prints the seed of its program: `--seed S --count 1` makes it again.
"""
import argparse
import os
import platform
import random
import re
import shlex
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

INTS = {"i8": (8, True), "i16": (16, True), "i32": (32, True), "i64": (64, True),
        "u8": (8, False), "u16": (16, False), "u32": (32, False), "u64": (64, False)}
LIMIT = {t: ((-(1 << b - 1), (1 << b - 1) - 1) if s else (0, (1 << b) - 1)) for t, (b, s) in INTS.items()}


# ---- The model --------------------------------------------------------------------------------
class Trap(Exception):
    pass


class TooLong(Exception):
    pass


class Thrown(Exception):
    """What `?` sends to the nearest catch"""


def may(bad, v):
    if bad:
        raise Thrown(v)
    return v


def wrap(t, v):
    bits, signed = INTS[t]
    v &= (1 << bits) - 1
    return v - (1 << bits) if signed and v >> bits - 1 else v


def chk(t, v):
    lo, hi = LIMIT[t]
    if not lo <= v <= hi:
        raise Trap("integer overflow")
    return v


def sat(t, v):
    lo, hi = LIMIT[t]
    return min(max(v, lo), hi)


def div(t, a, b):
    if b == 0:
        raise Trap("division by zero")
    q = abs(a) // abs(b)
    return chk(t, -q if (a < 0) != (b < 0) else q)


def rem(t, a, b):
    if b == 0:
        raise Trap("division by zero")
    r = abs(a) % abs(b)
    return -r if a < 0 else r


def shl(t, a, b):
    if not 0 <= b < INTS[t][0]:
        raise Trap("shift amount out of range")
    return wrap(t, a << b)


def shr(t, a, b):
    if not 0 <= b < INTS[t][0]:
        raise Trap("shift amount out of range")
    return a >> b


def idx(a, i):
    if not 0 <= i < len(a):
        raise Trap("index out of bounds")
    return i


def cut(s, a, b):
    if not 0 <= a <= b <= len(s):
        raise Trap("index out of bounds")
    return s[a:b]


def cat(a, b):
    if len(a) + len(b) > 3000:
        raise TooLong
    return a + b


class Out:
    def __init__(self):
        self.lines, self.steps = [], 0

    def show(self, v):
        self.lines.append("true" if v is True else "false" if v is False else str(v))

    def tick(self):
        self.steps += 1
        if self.steps > 60_000:
            raise TooLong


# ---- The generator ----------------------------------------------------------------------------
class Gen:
    def __init__(self, seed, prefix):
        self.quiet = False
        self.tries = random.Random(~seed).random() < .5
        self.r, self.p = random.Random(seed), prefix
        self.n = 0
        self.lm, self.py = [], []
        self.fns = []                  # (name, [(type, mode)], return type)
        self.structs = []              # (name, [(field, type)])

    def name(self, kind):
        self.n += 1
        return f"{self.p}{kind}{self.n}"

    def out(self, d, lm, py):
        if lm is not None:
            self.lm.append("    " * d + lm)
        if py is not None:
            self.py.append("    " * d + py)

    def pick_int(self):
        return self.r.choices(list(INTS), [1, 1, 3, 12, 3, 1, 2, 5])[0]

    def number(self, t):
        r, (lo, hi) = self.r, LIMIT[t]
        k = r.random()
        if k < .55:
            v = r.randint(0, 12)
        elif k < .7:
            v = r.randint(-20, 20)
        elif k < .8:
            v = r.choice([1 << r.randrange(63), (1 << r.randrange(1, 63)) - 1, -(1 << r.randrange(63))])
        elif k < .86:
            v = r.choice([lo, hi, lo + 1, hi - 1])
        else:
            v = r.randint(-5000, 5000)
        return wrap(t, v)

    def lit(self, t):
        v = self.number(t)
        lo, hi = LIMIT[t]
        if v == lo and lo < 0:
            return f"{t}.MIN", str(v)
        if v == hi and self.r.random() < .5:
            return f"{t}.MAX", str(v)
        return (f"({v} as {t})" if v >= 0 else f"(({v}) as {t})"), f"({v})"

    def expr(self, t, env, depth):
        """-> (Luma, Python)"""
        r = self.r
        vars_ = [v for v in env if v[1] == t]
        if depth <= 0 or r.random() < .12:
            if vars_ and r.random() < .8:
                v = r.choice(vars_)
                return v[0], v[2]
            if t == "bool":
                b = r.random() < .5
                return ("true" if b else "false"), str(b)
            if t == "str":
                s = "".join(r.choice("abcxyz 0123") for _ in range(r.choice([0, 1, 2, 3, 5, 8, 15, 16, 17, 33])))
                return f'"{s}"', repr(s)
            return self.lit(t)
        sub = lambda u=t, d=1: self.expr(u, env, depth - d)
        if t == "bool":
            k = r.random()
            if k < .5:
                u = self.pick_int()
                a, b = sub(u), sub(u)
                op = r.choice(["==", "!=", "<", "<=", ">", ">="])
                return f"({a[0]} {op} {b[0]})", f"({a[1]} {op} {b[1]})"
            if k < .68:
                a, b = sub("str"), sub("str")
                op = r.choice(["==", "!="])
                return f"({a[0]} {op} {b[0]})", f"({a[1]} {op} {b[1]})"
            if k < .9:
                a, b = sub(), sub()
                op, py = r.choice([("&&", "and"), ("||", "or")])
                return f"({a[0]} {op} {b[0]})", f"({a[1]} {py} {b[1]})"
            a = sub()
            return f"(!{a[0]})", f"(not {a[1]})"
        if t == "str":
            k = r.random()
            if k < .45:
                a, b = sub(), sub()
                return f"({a[0]} + {b[0]})", f"cat({a[1]}, {b[1]})"
            if k < .7 and not self.quiet:
                u = self.pick_int()
                a = sub(u)
                return f"({a[0]}).toString()", f"str({a[1]})"
            if k < .82 and vars_:
                v = r.choice(vars_)
                a, b = sorted((r.randint(0, 4), r.randint(0, 5)))
                return f"{v[0]}.slice({a}, {b})", f"cut({v[2]}, {a}, {b})"
            if vars_ and not self.quiet:
                v = r.choice(vars_)
                m = r.choice([("toUpper()", "upper()"), ("trim()", "strip()")])
                return f"{v[0]}.{m[0]}", f"{v[2]}.{m[1]}"
            return self.expr(t, env, 0)
        bits, signed = INTS[t]
        k = r.random()
        arrays = [v for v in env if v[1] in ("[]" + t, "V" + t)]
        structs = [(v, f) for v in env if v[1].startswith("S:") for f, ft in dict(self.structs)[v[1][2:]] if ft == t]
        if arrays and k < .14:
            v = r.choice(arrays)
            i = self.index(env, depth, v)
            return f"{v[0]}[{i[0]}]", f"(lambda a: a[idx(a, {i[1]})])({v[2]})"
        if structs and k < .22:
            v, f = r.choice(structs)
            return f"{v[0]}.{f}", f"{v[2]}['{f}']"
        if t == "i64" and k < .26:
            vs = [v for v in env if v[1] == "str" or v[1][0] in "[V"]
            if vs:
                v = r.choice(vs)
                return f"({v[0]}.len() as i64)", f"len({v[2]})"
        if t == "u8" and k < .3:
            vs = [v for v in env if v[1] == "str"]
            if vs:
                v = r.choice(vs)
                i = self.index(env, depth, v)
                return f"{v[0]}[{i[0]}]", f"(lambda a: ord(a[idx(a, {i[1]})]))({v[2]})"
        fns = [f for f in self.fns if f[2] == t and not self.quiet]
        if fns and k < .36:
            c = self.call(r.choice(fns), env, depth)
            if c:
                return c
        if k < .44:
            u = self.pick_int()
            a = sub(u)
            return f"({a[0]} as {t})", f"wrap('{t}', {a[1]})"
        if k < .48:
            a = sub()
            if signed and r.random() < .5:
                return f"(-{a[0]})", f"chk('{t}', -{a[1]})"
            return f"(~{a[0]})", f"wrap('{t}', ~{a[1]})"
        a = sub()
        k = r.random()
        if k < .3:                                       # constants on one side, as in real code
            v = abs(self.number(t)) or 1
            v = min(v, LIMIT[t][1])
            op = r.choice(["+", "-", "*", "/", "%", "%", "/", "+%", "-%", "*%", "&", "|", "^"])
            b = (str(v), str(v))
            if op in "+-*^&|" and r.random() < .2:
                a, b = (f"({v} as {t})", str(v)), a
        elif k < .42:
            op = r.choice(["<<", ">>"])
            s = r.randint(0, bits - 1)
            b = (str(s), str(s)) if r.random() < .7 else (f"({sub()[0]} & {bits - 1})", None)
            if b[1] is None:
                e = sub()
                b = (f"({e[0]} & {bits - 1})", f"({e[1]} & {bits - 1})")
            elif r.random() < .03:
                e = sub()
                b = e
        else:
            op = r.choice(["+", "-", "*", "/", "%", "+%", "-%", "*%", "+%", "-%", "&", "|", "^", "+|", "-|", "*|"])
            b = sub()
        x, y = a[1], b[1]
        py = {"+": f"chk('{t}', {x} + {y})", "-": f"chk('{t}', {x} - {y})", "*": f"chk('{t}', {x} * {y})",
              "+%": f"wrap('{t}', {x} + {y})", "-%": f"wrap('{t}', {x} - {y})", "*%": f"wrap('{t}', {x} * {y})",
              "+|": f"sat('{t}', {x} + {y})", "-|": f"sat('{t}', {x} - {y})", "*|": f"sat('{t}', {x} * {y})",
              "/": f"div('{t}', {x}, {y})", "%": f"rem('{t}', {x}, {y})", "<<": f"shl('{t}', {x}, {y})", ">>": f"shr('{t}', {x}, {y})",
              "&": f"({x} & {y})", "|": f"({x} | {y})", "^": f"({x} ^ {y})"}[op]
        return f"({a[0]} {op} {b[0]})", py

    def index(self, env, depth, v):
        r = self.r
        loops = [x for x in env if x[1] == "i64" and x[3] == "loop"]
        if loops and r.random() < .6:
            i = r.choice(loops)
            if r.random() < .5:
                n = f"({v[0]}.len() as i64)"
                return f"({i[0]} % {n})", f"rem('i64', {i[2]}, len({v[2]}))"
            return i[0], i[2]
        if v[3] and isinstance(v[3], int) and r.random() < .95:
            e = self.expr("u8", env, min(depth - 1, 1))
            return f"(({e[0]} % {v[3]}) as i64)", f"rem('u8', {e[1]}, {v[3]})"
        e = self.expr("i64", env, 0)
        n = f"({v[0]}.len() as i64)"
        if r.random() < .9:
            return f"(({e[0]} & 1023) % {n})", f"rem('i64', {e[1]} & 1023, len({v[2]}))"
        return e

    def call(self, f, env, depth):
        r, name = self.r, f[0]
        lm, py, used = [], [], set()
        for t, mode in f[1]:
            if mode in ("slice", "mut"):
                want = "[]" + t
                vs = [v for v in env if (v[1] == want or v[1] == "V" + t) and v[0] not in used and (mode == "slice" or v[4])]
                if not vs:
                    return None
                v = r.choice(vs)
                used.add(v[0])
                lm.append(v[0]); py.append(v[2])
            elif mode == "struct":
                vs = [v for v in env if v[1] == t and v[0] not in used]
                if not vs:
                    return None
                v = r.choice(vs)
                used.add(v[0])
                lm.append(v[0]); py.append(v[2])
            elif mode == "fuel":
                n = r.randint(0, 6)
                lm.append(str(n)); py.append(str(n))
            else:
                e = self.expr(t, env, min(depth - 1, 2))
                lm.append(e[0]); py.append(e[1])
        return f"{name}({', '.join(lm)})", f"{name}({', '.join(py)})"

    def may(self, d, env):
        """A call that fails when its condition holds. `?` leaves the nearest try block."""
        c, v = self.expr("bool", env, 1), self.expr("i64", env, 1)
        self.out(d, f"{self.p}may({c[0]}, {v[0]})?;", f"may({c[1]}, {v[1]})")

    def divided(self, env, longs):
        r = self.r
        x, y = r.choice(longs), r.choice(longs)
        c = r.choice([1, 2, 3, 5, 7, 8, 10, 13, 64, 97, 1000, 1024, 641, 1 << 40, 1 << 62, (1 << 63) - 1, r.randrange(2, 1 << 62)])
        op = r.choice("/%")
        q = f"{x[0]} {op} {c}", f"{'div' if op == '/' else 'rem'}('i64', {x[2]}, {c})"
        k = r.random()
        if k < .25:
            return q
        o = r.choice(["+", "-", "^", "&", "|", "+%", "-%"])
        e = f"{y[2]} {o[0]} {q[1]}"
        return f"{y[0]} {o} ({q[0]})", f"chk('i64', {e})" if o in "+-" else f"wrap('i64', {e})"

    def block(self, d, env, budget, loop, ret):
        """Statements; env entries are (Luma, type, Python, info, writable)"""
        r = self.r
        env = list(env)
        for _ in range(r.randint(1, 4)):
            if budget <= 0:
                break
            k = r.random()
            writable = [v for v in env if v[4] and (v[1] in INTS or v[1] in ("bool", "str")) and v[3] != "loop"]
            if k < .22 or not writable:
                t = r.choices([self.pick_int(), "bool", "str"], [8, 1, 2])[0]
                e = self.expr(t, env, r.randint(1, 3))
                v = self.name("v")
                mut = r.random() < .75
                self.out(d, f"{'let' if mut else 'const'} {v}: {t} = {e[0]};", f"{v} = {e[1]}")
                env.append((v, t, v, None, mut))
            elif k < .46:
                v = r.choice(writable)
                t = v[1]
                e = self.expr(t, env, r.randint(1, 3))
                if t in INTS and r.random() < .45:
                    op = r.choice(["+", "-", "^", "|", "&", "+", "*"])
                    val = f"{v[2]} {op} {e[1]}"
                    self.out(d, f"{v[0]} {op}= {e[0]};", f"{v[2]} = " + (f"chk('{t}', {val})" if op in "+-*" else val))
                elif t in INTS and r.random() < .4:
                    m = r.choice([7, 13, 100, 97])
                    self.out(d, f"{v[0]} = {e[0]} % {m};", f"{v[2]} = rem('{t}', {e[1]}, {m})")
                else:
                    self.out(d, f"{v[0]} = {e[0]};", f"{v[2]} = {e[1]}")
            elif k < .53:
                t = r.choice(["i64", "i64", "u8", "i32", "u64"])
                size = r.choice([1, 2, 3, 4, 7, 8, 16, 17, 33])
                v = self.name("a")
                if r.random() < .6:
                    x = self.number(t)
                    self.out(d, f"let {v}: {t}[{size}] = [{x}; {size}];", f"{v} = [{x}] * {size}")
                    env.append((v, "[]" + t, v, size, True))
                else:
                    xs = [self.expr(t, env, 1) for _ in range(min(size, 5))]
                    self.out(d, f"let {v} = Vec<{t}>.new();", f"{v} = []")
                    for x in xs:
                        self.out(d, f"{v}.push({x[0]});", f"{v}.append({x[1]})")
                    env.append((v, "V" + t, v, None, True))
            elif k < .6:
                vs = [v for v in env if v[1][0] in "[V" and v[4]]
                if vs:
                    v = r.choice(vs)
                    t = v[1].lstrip("[]V")
                    i = self.index(env, 2, v)
                    e = self.expr(t, env, 2)
                    if r.random() < .35:
                        op = r.choice(["+", "^", "-"])
                        q = self.name("q")
                        x = f"{v[2]}[{q}] {op} {e[1]}"
                        self.out(d, f"{v[0]}[{i[0]}] {op}= {e[0]};", f"{q} = idx({v[2]}, {i[1]}); {v[2]}[{q}] = " + (f"chk('{t}', {x})" if op != "^" else x))
                    else:
                        # The index is worked out and checked before the value.
                        q = self.name("q")
                        self.out(d, f"{v[0]}[{i[0]}] = {e[0]};", f"{q} = idx({v[2]}, {i[1]}); w = {e[1]}; {v[2]}[{q}] = w")
            elif k < .64 and self.structs:
                s, fs = r.choice(self.structs)
                xs = [(f, *self.expr(t, env, 1)) for f, t in fs]
                v = self.name("s")
                self.out(d, f"let {v} = {s} {{ {', '.join(f'{f}: {a}' for f, a, _ in xs)} }};", f"{v} = {{{', '.join(f'{f!r}: {b}' for f, _, b in xs)}}}")
                env.append((v, "S:" + s, v, None, True))
            elif k < .67:
                vs = [v for v in env if v[1].startswith("S:") and v[4]]
                if vs:
                    v = r.choice(vs)
                    f, t = r.choice(dict(self.structs)[v[1][2:]])
                    e = self.expr(t, env, 2)
                    self.out(d, f"{v[0]}.{f} = {e[0]};", f"{v[2]}['{f}'] = {e[1]}")
            elif k < .695 and not self.quiet and self.tries:
                self.out(d, "try {", "try:")
                inner = self.block(d + 1, env, budget - 1, loop, ret)
                self.may(d + 1, inner)
                self.block(d + 1, env, budget - 1, loop, ret)
                e = self.name("e")
                self.out(d, f"}} catch ({e}) {{", f"except Thrown as {e}_:")
                self.out(d + 1, f"println({e});", f"{e} = {e}_.args[0]; o.show({e})")
                self.block(d + 1, env + [(e, "i64", e, None, False)], 1, loop, ret)
                self.out(d, "}", None)
            elif k < .79:
                c = self.expr("bool", env, r.randint(1, 2))
                ints = [v for v in writable if v[1] in INTS]
                if ints and r.random() < .45:            # one assignment on each side: compiled without a branch
                    v = r.choice([v for v in ints if v[1] == "i64"] or ints)
                    w = v if r.random() < .6 else r.choice(ints)
                    a, b = self.expr(v[1], env, r.randint(0, 2)), self.expr(w[1], env, r.randint(0, 2))
                    longs = [x for x in env if x[1] == "i64"]
                    if longs and r.random() < .4:        # odd or even, with a division on either side
                        x = r.choice(longs)
                        n = r.choice([0, 0, 0, 1])
                        c = f"{x[0]} % 2 == {n}", f"rem('i64', {x[2]}, 2) == {n}"
                        if v[1] == w[1] == "i64":
                            a, b = self.divided(env, longs), self.divided(env, longs)
                    if r.random() < .7:
                        self.out(d, f"if ({c[0]}) {{ {v[0]} = {a[0]}; }} else {{ {w[0]} = {b[0]}; }}", f"if {c[1]}: {v[2]} = {a[1]}")
                        self.out(d, None, f"else: {w[2]} = {b[1]}")
                    else:
                        self.out(d, f"if ({c[0]}) {{ {v[0]} = {a[0]}; }}", f"if {c[1]}: {v[2]} = {a[1]}")
                    continue
                self.out(d, f"if ({c[0]}) {{", f"if {c[1]}:")
                self.block(d + 1, env, budget - 1, loop, ret)
                if r.random() < .5:
                    self.out(d, "} else {", "else:")
                    self.block(d + 1, env, budget - 1, loop, ret)
                self.out(d, "}", None)
            elif k < .93 and budget > 1:
                self.loop(d, env, budget - 1, ret)
            elif k < .95 and loop:
                c = self.expr("bool", env, 1)
                word = r.choice(["break", "continue"])
                self.out(d, f"if ({c[0]}) {{ {word}; }}", f"if {c[1]}: {loop[0] if word == 'continue' else ''}{word}")
            elif k < .965 and ret:
                c, e = self.expr("bool", env, 1), self.expr(ret, env, 2)
                self.out(d, f"if ({c[0]}) {{ return {e[0]}; }}", f"if {c[1]}: return {e[1]}")
            elif not self.quiet:
                t = r.choice([self.pick_int(), "bool", "str"])
                e = self.expr(t, env, 2)
                self.out(d, f"println({e[0]});", f"o.show({e[1]})")
        self.out(d, None, "pass")
        return env

    def loop(self, d, env, budget, ret):
        r, i = self.r, self.name("i")
        n = r.choice([0, 1, 2, 3, 5, 8, 9, 16, 17, 40])
        k = r.random()
        if k < .35:
            a = r.randint(-3, 3)
            inc = r.random() < .3
            self.out(d, f"for (const {i} of ({a})..{'=' if inc else ''}{a + n}) {{", f"for {i} in range({a}, {a + n + inc}):")
            self.out(d + 1, None, "o.tick()")
            self.block(d + 1, env + [(i, "i64", i, "loop", False)], budget, ("",), ret)
        elif k < .75:
            step = r.choice([1, 1, 1, 2, 3, 7])
            a = r.randint(-2, 4)
            if r.random() < .3:
                self.out(d, f"for (let {i}: i64 = {a + n}; {i} > {a}; {i} -= {step}) {{", f"{i} = {a + n + step}")
                self.out(d, None, "while True:")
                self.out(d + 1, None, f"{i} -= {step}")
                self.out(d + 1, None, f"if not {i} > {a}: break")
            else:
                self.out(d, f"for (let {i}: i64 = {a}; {i} < {a + n}; {i} += {step}) {{", f"{i} = {a - step}")
                self.out(d, None, "while True:")
                self.out(d + 1, None, f"{i} += {step}")
                self.out(d + 1, None, f"if not {i} < {a + n}: break")
            self.out(d + 1, None, "o.tick()")
            self.block(d + 1, env + [(i, "i64", i, "loop", False)], budget, ("",), ret)
        elif k < .87:
            self.out(d, f"let {i}: i64 = 0;", f"{i} = 0")
            self.out(d, f"while ({i} < {n}) {{", f"while {i} < {n}:")
            self.out(d + 1, f"{i} += 1;", f"{i} += 1; o.tick()")
            self.block(d + 1, env + [(i, "i64", i, "loop", False)], budget, ("",), ret)
        else:
            vs = [v for v in env if v[1][0] in "[V"]
            if not vs:
                return
            v = r.choice(vs)
            t = v[1].lstrip("[]V")
            # The array itself is left alone inside the loop.
            inner = [x for x in env if x is not v]
            self.out(d, f"for (const {i} of {v[0]}) {{", f"for {i} in {v[2]}:")
            self.out(d + 1, None, "o.tick()")
            self.block(d + 1, inner + [(i, t, i, None, False)], budget, ("",), ret)
        self.out(d, "}", None)

    def function(self):
        r = self.r
        ret = r.choices([self.pick_int(), "str", "bool"], [8, 1, 1])[0]
        name = self.name("f")
        params, env, regs = [], [], 0
        recursive = r.random() < .3
        self.quiet = not recursive and r.random() < .4  # no visible call: variables may stay in any register
        if recursive:
            params.append(("i64", "fuel"))
            env.append(("n", "i64", "n", None, False))
            regs = 1
        for _ in range(r.randint(1, 4)):
            v = self.name("p")
            k = r.random()
            if k < .2 and regs <= 3:
                t = r.choice(["i64", "u8", "i32", "u64"])
                mut = r.random() < .5
                params.append((t, "mut" if mut else "slice"))
                env.append((v, "[]" + t, v, None, mut))
                regs += 2
            elif k < .3 and self.structs and regs <= 4:
                s = r.choice(self.structs)[0]
                params.append(("S:" + s, "struct"))
                env.append((v, "S:" + s, v, None, False))
                regs += 1
            elif regs <= 4:
                t = r.choices([self.pick_int(), "str", "bool"], [8, 1, 1])[0]
                params.append((t, "value"))
                env.append((v, t, v, None, False))
                regs += 1
        show = lambda v, mode: f"{v[0]}: " + ("readonly " if mode == "slice" else "") + (v[1][2:] + "[]" if v[1][0] == "[" else v[1][2:] if v[1][0] == "S" else v[1])
        lm = ", ".join(show(v, p[1]) for v, p in zip(env, params))
        self.out(0, f"function {name}({lm}): {ret} {{", f"def {name}({', '.join(v[2] for v in env)}):")
        self.out(1, None, "o.tick()")
        if recursive:
            base = self.expr(ret, env, 1)
            k = r.random()
            if k < .7:
                self.out(1, f"if (n <= 0) {{ return {base[0]}; }}", f"if n <= 0: return {base[1]}")
            else:
                # A plain comparison first, so that the early exit before the stack frame is tested too.
                g = [v for v in env if v[1] in INTS and v[0] != "n"]
                if g:
                    v = r.choice(g)
                    c = self.lit(v[1])
                    op = r.choice(["<", ">", "==", "<=", ">=", "!="])
                    self.out(1, f"if ({v[0]} {op} {c[0]}) {{ return {base[0]}; }}", f"if {v[2]} {op} {c[1]}: return {base[1]}")
                self.out(1, f"if (n <= 0) {{ return {base[0]}; }}", f"if n <= 0: return {base[1]}")
        env = self.block(1, env, 3, None, ret)
        if recursive:
            args = []
            for (t, mode), v in zip(params, env):
                if mode == "fuel":
                    args.append(("n - 1", "n - 1"))
                elif mode == "value":
                    args.append(self.expr(t, env, 1))
                else:
                    args.append((v[0], v[2]))
            call = f"{name}({', '.join(a[0] for a in args)})", f"{name}({', '.join(a[1] for a in args)})"
            if ret in INTS and r.random() < .6:
                e = self.expr(ret, env, 1)
                op = r.choice(["+%", "^", "-%"])
                self.out(1, f"return {e[0]} {op} {call[0]};", f"return wrap('{ret}', {e[1]} {op[0]} {call[1]})")
            else:
                self.out(1, f"return {call[0]};", f"return {call[1]}")
        else:
            e = self.expr(ret, env, 2)
            self.out(1, f"return {e[0]};", f"return {e[1]}")
        self.out(0, "}", None)
        self.quiet = False
        self.fns.append((name, params, ret))

    def program(self):
        r = self.r
        for _ in range(r.randint(0, 2)):
            s = self.name("S")
            fs = [(f"f{j}", self.pick_int()) for j in range(r.randint(1, 5))]
            self.structs.append((s, fs))
            self.out(0, f"struct {s} {{ {', '.join(f'{f}: {t}' for f, t in fs)} }}", None)
        if self.tries:
            self.out(0, f"function {self.p}may(bad: bool, v: i64): Result<i64, i64> {{ if (bad) {{ return err(v); }} return ok(v); }}", None)
        for _ in range(r.randint(1, 4)):
            self.function()
        self.out(0, f"function {self.p}main() {{", f"def {self.p}main():")
        env = self.block(1, [], 4, None, None)
        for f in self.fns:
            c = self.call(f, env, 2)
            if c:
                self.out(1, f"println({c[0]});", f"o.show({c[1]})")
        for v in env:
            if v[1] in INTS or v[1] in ("str", "bool"):
                self.out(1, f"println({v[0]});", f"o.show({v[2]})")
            elif v[1][0] in "[V":
                self.out(1, f"for (const x of {v[0]}) {{ println(x); }}", f"for x in {v[2]}: o.show(x)")
        self.out(1, None, "pass")
        self.out(0, "}", None)
        return "\n".join(self.lm), "\n".join(self.py)


def expected(py, prefix):
    """-> (printed lines, error) or None when the program runs for too long"""
    o = Out()
    scope = {"o": o, "chk": chk, "wrap": wrap, "sat": sat, "div": div, "rem": rem, "shl": shl, "shr": shr, "idx": idx, "cut": cut, "cat": cat, "may": may, "Thrown": Thrown, "Trap": Trap}
    try:
        exec(compile(py, "model", "exec"), scope)
        scope[prefix + "main"]()
        return o.lines, None
    except Trap as t:
        return o.lines, str(t)
    except (TooLong, RecursionError, MemoryError):
        return None


MODES = {"debug": [], "release": ["--release"], "single": ["--release", "--single-core"], "fast": ["--fast"]}


def check(seeds, a):
    """Build and run one executable with these programs in every mode -> (programs, runs, traps, failures)"""
    made = []
    for s in seeds:
        g = Gen(s, f"p{len(made)}")
        lm, py = g.program()
        want = expected(py, g.p)
        if want and sum(map(len, want[0])) < 200_000:
            made.append((s, lm, want))
    if not made:
        return 0, 0, 0, []
    text = 'import * as os from "os";\n' + "\n".join(m[1] for m in made)
    pick = "".join(f'    if (k == "{i}") {{ p{i}main(); }}\n' for i in range(len(made)))
    text += f"\nfunction main() {{\n    const k = os.argStr(1);\n{pick}}}\n"
    fails, runs = [], 0
    with tempfile.TemporaryDirectory(prefix="luma-fuzz-", dir=a.tmp) as d:
        src = Path(d, "t.lm")
        src.write_text(text)
        for mode, flags in MODES.items():
            if a.modes and mode not in a.modes.split(","):
                continue
            # Only ARM64 implements bounds-check elision. Still exercise
            # unchecked arithmetic for the same seeds on every other target.
            target = a.target or platform.machine()
            if mode == "fast" and "arm64" not in target and "aarch64" not in target:
                flags = ["--release", "--no-overflow-checks"]
            exe = Path(d, mode)
            b = subprocess.run([a.compiler, "build", *flags, *(["--target", a.target] if a.target else []), "-o", str(exe), str(src)],
                               capture_output=True, text=True, timeout=60)
            if b.returncode:
                if len(seeds) > 1:                       # find the program that does not build
                    parts = [check([s], a) for s in seeds]
                    return tuple(sum((p[i] for p in parts), type(parts[0][i])()) for i in range(4))
                fails.append((seeds[0], mode, f"does not build (exit {b.returncode}): " + (b.stdout + b.stderr)[:700]))
                continue
            for i, (s, _, (lines, trap)) in enumerate(made):
                if mode == "fast" and trap:
                    continue
                try:
                    p = subprocess.run([*shlex.split(a.runner or ""), str(exe), str(i)], capture_output=True, timeout=20)
                except subprocess.TimeoutExpired:
                    fails.append((s, mode, "does not end"))
                    continue
                runs += 1
                got, err = p.stdout.decode("latin1"), p.stderr.decode("latin1")
                want = "".join(x + "\n" for x in lines)
                if trap:
                    good = p.returncode == 101 and got == want and trap in err
                else:
                    good = p.returncode == 0 and got == want and not err
                if not good:
                    at = next((j for j, (x, y) in enumerate(zip(got.splitlines(), lines)) if x != y), min(len(got.splitlines()), len(lines)))
                    fails.append((s, mode, f"exit {p.returncode}, line {at + 1}: {got.splitlines()[at:at + 1]} instead of {lines[at:at + 1]}; expected error {trap}, got {err.strip()[:160]!r}"))
    return len(made), runs, sum(1 for m in made if m[2][1]), fails


def worker(job):
    return check(*job)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("compiler")
    p.add_argument("--count", type=int, default=200)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--target")
    p.add_argument("--runner")
    p.add_argument("--bundle", type=int, default=1)
    p.add_argument("--modes", help="some of debug,release,single,fast")
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count()))
    p.add_argument("--tmp")
    p.add_argument("--keep", help="write the failing programs to this directory")
    p.add_argument("--show", action="store_true", help="print the program and its expected output")
    a = p.parse_args()
    a.compiler = str(Path(a.compiler).resolve())
    if a.show:
        g = Gen(a.seed, "p0")
        lm, py = g.program()
        print(lm, py, expected(py, "p0"), sep="\n\n// ----\n\n")
        return
    seeds = list(range(a.seed, a.seed + a.count))
    jobs = [(seeds[i:i + a.bundle], a) for i in range(0, len(seeds), a.bundle)]
    done = runs = traps = 0
    fails = []
    with ProcessPoolExecutor(a.jobs) as pool:
        for n, r, t, f in pool.map(worker, jobs, chunksize=max(1, len(jobs) // (a.jobs * 20))):
            done += n; runs += r; traps += t; fails += f
    bad = sorted({f[0] for f in fails})
    for s, mode, why in fails[:12]:
        print(f"seed {s} {mode}: {why}")
    if a.keep and bad:
        Path(a.keep).mkdir(parents=True, exist_ok=True)
        for s in bad:
            lm, py = Gen(s, "p0").program()
            Path(a.keep, f"{s}.lm").write_text(lm + "\nfunction main() { p0main(); }\n")
    print(f"programs: {'FAIL' if fails else 'PASS'}: {done} programs, {runs} runs, {traps} end in a checked error, {len(bad)} wrong"
          + (f" (seeds {bad[:20]})" if bad else ""))
    sys.exit(bool(fails))


if __name__ == "__main__":
    main()
