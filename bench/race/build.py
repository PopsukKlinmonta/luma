"""Small source emitter for the common, fixed set of numerical kernels."""

import ast
import inspect
import json
import subprocess
from pathlib import Path

import kernels

ROOT = Path(__file__).resolve().parents[2]
LUMA = str(ROOT / "build/luma")
LANGS = ["Luma", "C", "Rust", "Zig", "Go", "C#", "Java", "Bun", "Node.js", "Python"]
EXT = dict(zip(LANGS, ["lm", "c", "rs", "zig", "go", "cs", "java", "js", "js", "py"]))
WARM, SAMPLES = 5, 9
HEADER = {
    "c": """#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
static unsigned char *load(const char *name) {
    FILE *f = fopen(name,"rb");
    if (!f) abort();
    fseek(f,0,SEEK_END);
    long n = ftell(f);
    rewind(f);
    unsigned char *p = malloc(n);
    if (!p || fread(p,1,n,f) != (size_t)n) abort();
    fclose(f);
    return p;
}
""",
    "go": """package main
import ("fmt"; "os")
func load(name string) []byte {
    b, err := os.ReadFile(name)
    if err != nil { panic(err) }
    return b
}
""",
    "js": 'const fs = require("node:fs");\n',
    "java": "import java.nio.file.*;\nimport java.util.*;\npublic class Race {\n",
    "cs": "using System;\nusing System.IO;\nusing System.Collections.Generic;\nclass Race {\n",
    "lm": """import * as fs from "fs";
import * as os from "os";
function load(path: str): str {
    try { return fs.readFile(path)?; } catch (e) { panic("read failed"); }
}
""",
    "rs": "#![allow(unused_parens, unused_mut, unused_variables)]\n",
    "zig": 'const std = @import("std");\nconst alloc = std.heap.c_allocator;\n',
}

MAIN = {
    "lm": "function main()",
    "c": "int main(void)",
    "rs": "fn main()",
    "zig": "pub fn main() void",
    "go": "func main()",
    "cs": "static void Main()",
    "java": "public static void main(String[] args) throws Exception",
    "js": "function main()",
}
REPORT = {
    "lm": "println(@);",
    "c": 'printf("%lld\\n", (long long)(@)); fflush(stdout);',
    "rs": 'println!("{}", @);',
    "zig": 'std.debug.print("{d}\\n", .{@});',
    "go": "fmt.Println(@)",
    "java": "System.out.println(@);",
    "cs": "Console.WriteLine(@);",
    "js": 'fs.writeSync(1,String(@)+"\\n");',
}


class Emit:
    def __init__(self, ext):
        self.e = ext
        self.num = {
            "lm": "i64",
            "c": "int64_t",
            "rs": "i64",
            "zig": "i64",
            "go": "int",
            "java": "int",
            "cs": "int",
            "js": "Number",
        }[ext]
        self.fp = {"lm": "f64", "rs": "f64", "zig": "f64", "go": "float64"}.get(ext, "double")

    def expr(self, n):
        e = self.e
        if isinstance(n, ast.Name):
            return n.id
        if isinstance(n, ast.Constant):
            return json.dumps(n.value)
        if isinstance(n, ast.Subscript):
            a, i = self.expr(n.value), self.expr(n.slice)
            if a == "data":
                if e == "java":
                    return f"data.get({i})"
                if e == "zig":
                    a = "data.items"
            if e == "rs":
                i = f"({i}) as usize"
            if e == "zig":
                i = f"@intCast({i})"
            value = f"{a}[{i}]"
            if a == "text":
                return {
                    "lm": f"({value} as i64)",
                    "go": f"int({value})",
                    "rs": f"({value} as i64)",
                    "java": f"({value} & 255)",
                    "zig": f"@as(i64, {value})",
                }.get(e, value)
            return value
        if isinstance(n, ast.Call):
            name = n.func.id
            args = [self.expr(v) for v in n.args]
            x = args[0] if args else ""
            if name in ("int", "float"):
                ty = self.num if name == "int" else self.fp
                cast = "@intFromFloat" if name == "int" else "@floatFromInt"
                return {
                    "rs": f"({x} as {ty})",
                    "lm": f"({x} as {ty})",
                    "go": f"{ty}({x})",
                    "js": x,
                    "zig": f"@as({ty}, {cast}({x}))",
                }.get(e, f"(({ty})({x}))")
            if name == "partition":
                if e == "rs" and self.name == "quick":
                    args[0] = "&mut a"
                if e == "zig" and self.name == "quick":
                    args[0] = "&a"
                if e == "go" and self.name == "quick":
                    args[0] = "a[:]"
            return name + "(" + ", ".join(args) + ")"
        if isinstance(n, ast.BoolOp):
            op = (
                ("and" if e == "zig" else "&&")
                if isinstance(n.op, ast.And)
                else ("or" if e == "zig" else "||")
            )
            return "(" + f" {op} ".join(map(self.expr, n.values)) + ")"
        if isinstance(n, ast.Compare):
            a, op, b = n.left, n.ops[0], n.comparators[0]
        else:
            a, op, b = n.left, n.op, n.right
        x, y = self.expr(a), self.expr(b)
        if e == "zig" and isinstance(op, ast.Mod):
            return f"@rem({x}, {y})"
        token = {
            ast.Lt: "<",
            ast.LtE: "<=",
            ast.Gt: ">",
            ast.GtE: ">=",
            ast.Eq: "==",
            ast.Add: "+",
            ast.Sub: "-",
            ast.Mult: "*",
            ast.Mod: "%",
            ast.RShift: ">>",
            ast.BitAnd: "&",
            ast.BitXor: "^",
        }
        return f"({x} {token[type(op)]} {y})"

    def declare(self, name, n):
        e = self.e
        call = n.func.id if isinstance(n, ast.Call) else ""
        if call in ("ints", "doubles"):
            size = n.args[0].value
            ty = self.num if call == "ints" else self.fp
            zero = "0" if call == "ints" else "0.0"
            js = "Int32Array" if call == "ints" else "Float64Array"
            return {
                "c": f"{ty} {name}[{size}] = {{0}}",
                "go": f"var {name} [{size}]{ty}",
                "rs": f"let mut {name} = [{zero}{ty}; {size}]",
                "zig": f"var {name} = [_]{ty}{{{zero}}} ** {size}",
                "js": f"const {name} = new {js}({size})",
                "lm": f"let {name} = [{zero}; {size}]",
            }.get(e, f"{ty}[] {name} = new {ty}[{size}]")
        if call == "list":
            return {
                "c": "int64_t *data = NULL; int capacity = 0",
                "rs": "let mut data = Vec::new()",
                "zig": "var data: std.ArrayList(i64) = .empty; defer data.deinit(alloc)",
                "java": "ArrayList<Integer> data = new ArrayList<>()",
                "cs": "var data = new List<int>()",
                "go": "var data []int",
                "js": "const data = []",
                "lm": "let data = Vec<i64>.new()",
            }[e]
        if call == "load":
            p = self.expr(n.args[0])
            return {
                "lm": f"const text = load({p})",
                "c": f"unsigned char *text = load({p})",
                "go": f"text := load({p})",
                "js": f"const text = fs.readFileSync({p})",
                "rs": f"let text = std::fs::read({p}).unwrap()",
                "zig": f"const text = std.fs.cwd().readFileAlloc(alloc, {p}, 2000000) catch unreachable; defer alloc.free(text)",
                "java": f"byte[] text = Files.readAllBytes(Path.of({p}))",
                "cs": f"var text = File.ReadAllBytes({p})",
            }[e]
        ty = self.fp if name in ("dot", "total") else self.num
        kw = "var" if name in self.mutable else "const"
        v = self.expr(n)
        return {
            "go": f"{name} := {v}",
            "js": f"let {name} = {v}",
            "rs": f"let mut {name}: {ty} = {v}",
            "zig": f"{kw} {name}: {ty} = {v}",
            "lm": f"let {name} = {v}",
        }.get(e, f"{ty} {name} = {v}")

    def loop(self, i, start, end):
        ty, e = self.num, self.e
        return {
            "lm": f"for (const {i} of {start}..{end})",
            "rs": f"for {i} in ({start} as i64)..{end}",
            "zig": f"var {i}: i64 = {start};\nwhile ({i} < {end}) : ({i} += 1)",
            "go": f"for {i} := {start}; {i} < {end}; {i}++",
        }.get(e, f"for ({'let' if e == 'js' else ty} {i} = {start}; {i} < {end}; {i}++)")

    def block(self, nodes, level=1):
        e, lines = self.e, []
        pad = "    " * level
        for n in nodes:
            if isinstance(n, (ast.For, ast.While, ast.If)):
                if isinstance(n, ast.For):
                    bounds = [self.expr(v) for v in n.iter.args]
                    ctrl = self.loop(n.target.id, *(["0"] * (2 - len(bounds)) + bounds))
                else:
                    kind = "if" if isinstance(n, ast.If) else ("for" if e == "go" else "while")
                    ctrl = f"{kind} {self.expr(n.test)}"
                lines.extend(pad + line for line in (ctrl + " {").splitlines())
                lines += self.block(n.body, level + 1)
                if n.orelse:
                    lines.append(pad + "} else {")
                    lines += self.block(n.orelse, level + 1)
                lines.append(pad + "}")
                if e == "c" and self.name == "files":
                    lines.insert(-1, pad + "    free(text);")
                continue
            if isinstance(n, ast.Assign):
                target = self.expr(n.targets[0])
                if isinstance(n.targets[0], ast.Name) and target not in self.declared:
                    line = self.declare(target, n.value)
                    self.declared.add(target)
                else:
                    line = target + " = " + self.expr(n.value)
            elif isinstance(n, ast.AugAssign):
                op = "+=" if isinstance(n.op, ast.Add) else "-="
                line = f"{self.expr(n.target)} {op} {self.expr(n.value)}"
            elif isinstance(n, ast.Break):
                line = "break"
            elif isinstance(n, ast.Return):
                if e == "c" and self.name in ("strings", "numbers", "growing"):
                    lines.append(pad + ("free(data);" if self.name == "growing" else "free(text);"))
                line = "return " + self.expr(n.value)
            elif isinstance(n.value.func, ast.Attribute):
                v = self.expr(n.value.args[0])
                line = {
                    "go": f"data = append(data, {v})",
                    "zig": f"data.append(alloc, {v}) catch unreachable",
                    "java": f"data.add({v})",
                    "cs": f"data.Add({v})",
                    "c": "if (i == capacity) { capacity = capacity ? capacity * 2 : 8; data = realloc(data, capacity * sizeof(*data)); if (!data) abort(); } data[i] = "
                    + v,
                }.get(e, f"data.push({v})")
            else:
                line = self.expr(n.value)
            lines.append(pad + line + ("" if e == "go" else ";"))
        return lines

    def function(self, fn):
        node = ast.parse(inspect.getsource(fn)).body[0]
        self.name = node.name
        self.declared = set()
        self.mutable = {
            v.target.id
            for v in ast.walk(node)
            if isinstance(v, ast.AugAssign) and isinstance(v.target, ast.Name)
        }
        names = [
            v.targets[0].id
            for v in ast.walk(node)
            if isinstance(v, ast.Assign) and isinstance(v.targets[0], ast.Name)
        ]
        self.mutable.update(v for v in names if names.count(v) > 1)
        e = self.e
        args = []
        for arg in node.args.args:
            a = arg.arg
            ty = (
                self.num
                if a != "a"
                else {"rs": "&mut [i64]", "zig": "[]i64", "c": "int64_t *", "go": "[]int"}.get(
                    e, self.num + "[]"
                )
            )
            args.append(
                a
                if e == "js"
                else f"{a}: {ty}"
                if e in ("rs", "lm", "zig")
                else f"{a} {ty}"
                if e == "go"
                else f"{ty} {a}"
            )
        ret = self.num if self.name != "partition" else ""
        sig = self.name + "(" + ", ".join(args) + ")"
        throws = (
            " throws Exception" if e == "java" and self.name in ("strings", "numbers", "files") else ""
        )
        head = {
            "lm": "function " + sig + (": " + ret if ret else ""),
            "js": "function " + sig,
            "rs": "fn " + sig + (" -> " + ret if ret else ""),
            "go": "func " + sig + " " + ret,
            "zig": "fn " + sig + " " + (ret or "void"),
        }.get(e, "static " + (ret or "void") + " " + sig + throws)
        return "\n".join([head + " {", *self.block(node.body), "}", ""])


def source(ext, tiny=False):
    if ext == "py":
        if tiny:
            return "print(42)\n"
        code = Path(kernels.__file__).read_text().split("def inputs():")[0]
        return (
            code
            + f"print(0, flush=True)\nfor f in TESTS:\n    for i in range(1, {WARM + SAMPLES + 1}):\n        print(f(i), flush=True)\n"
        )
    emit = Emit(ext)
    s = HEADER[ext]
    if tiny:
        s = {
            "c": "#include <stdio.h>\n",
            "go": 'package main\nimport "fmt"\n',
            "js": 'const fs = require("node:fs");\n',
            "zig": 'const std = @import("std");\n',
            "cs": "using System;\nclass Race {\n",
            "java": "public class Race {\n",
        }.get(ext, "")
    else:
        for fn in [kernels.fib, kernels.partition, *kernels.TESTS]:
            s += emit.function(fn)
    entry = (
        MAIN[ext]
        if tiny
        else {"c": "int main(int argc, char **argv)", "cs": "static void Main(string[] args)"}.get(
            ext, MAIN[ext]
        )
    )
    offset = {
        "c": "argc",
        "cs": "args.Length + 1",
        "lm": "os.argc()",
        "rs": "std::env::args().len() as i64",
        "go": "len(os.Args)",
        "java": "args.length + 1",
        "zig": "@as(i64, @intCast(std.os.argv.len))",
        "js": "process.argv.length - 1",
    }[ext]
    s += entry + " {\n    " + REPORT[ext].replace("@", "42" if tiny else "0") + "\n"
    if not tiny:
        for i, fn in enumerate(kernels.TESTS):
            var = f"sample{i}"
            s += "    " + emit.loop(var, "1", str(WARM + SAMPLES + 1)).replace("\n", "\n    ") + " {\n"
            s += (
                "        "
                + REPORT[ext].replace("@", f"{fn.__name__}({var} + ({offset}) - 1)")
                + "\n    }\n"
            )
    return s + "}\n" + {"cs": "}\n", "java": "}\n", "js": "main();\n"}.get(ext, "")


def prepare(lang, folder, program):
    folder.mkdir(exist_ok=True, parents=True)
    e = EXT[lang]
    src = "Race." + e
    (folder / src).write_text(program)
    if e == "cs":
        proj = folder / "Race.csproj"
        proj.write_text(
            '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType>'
            "<TargetFramework>net8.0</TargetFramework><NuGetAudit>false</NuGetAudit>"
            "<EnableDefaultCompileItems>false</EnableDefaultCompileItems></PropertyGroup>"
            '<ItemGroup><Compile Include="Race.cs" /></ItemGroup></Project>'
        )
        subprocess.run(
            ["dotnet", "restore", "--ignore-failed-sources"],
            cwd=folder,
            check=True,
            stdout=subprocess.DEVNULL,
        )
    compile_cmd = (
        {
            "lm": [LUMA, "build", "--release", "--single-core", src, "-o", "app"],
            "c": ["gcc", "-O3", src, "-o", "app"],
            "rs": ["rustc", "-O", src, "-o", "app"],
            "zig": ["zig", "build-exe", "-O", "ReleaseFast", "-lc", src, "-femit-bin=app"],
            "go": ["go", "build", "-o", "app", src],
            "java": ["javac", src],
            "cs": [
                "dotnet",
                "build",
                "-c",
                "Release",
                "--no-restore",
                "--no-incremental",
                # A shared compiler inherits taskset's CPU and can keep
                # running there while later programs are measured.
                "--disable-build-servers",
                "-o",
                "bin/race",
            ],
        }[e]
        if e not in ("js", "py")
        else []
    )
    runtime = {
        "Java": ["java", "-cp", str(folder), "Race"],
        "C#": ["dotnet", str(folder / "bin/race/Race.dll")],
        "Bun": ["bun", str(folder / src)],
        "Node.js": ["node", str(folder / src)],
        "Python": ["python3", str(folder / src)],
    }
    return compile_cmd, runtime.get(lang, [str(folder / "app")])
