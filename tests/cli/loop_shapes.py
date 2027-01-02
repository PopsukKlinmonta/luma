"""Check x86-64 loop selection independently of timing and execute each spelling."""

from pathlib import Path
import subprocess
import sys
import tempfile


# Short instruction sequences unique to these fast paths in the test programs.
WHEEL = bytes.fromhex("69 c6 ab aa aa aa 3d 55 55 55 55")  # divisibility by 3
SWAR = bytes.fromhex("69 f6 01 0a 00 00 c1 ee 08")  # multiply by 2561, shift
COND_SWAP = bytes.fromhex("48 89 d1 48 89 c6")  # mov rcx, rdx; mov rsi, rax in cg_try_range_cond_swap


def check(source, marker, expected, *, fast=True, trap=None, flags=()):
    src.write_text(source)
    mode = [] if trap else ["--release"]  # debug traps include the operator's location
    subprocess.run([luma, "build", *mode, "--single-core", *flags, src, "-o", exe],
                   check=True, stdout=subprocess.DEVNULL)
    result = subprocess.run([exe], capture_output=True, text=True, timeout=5)
    assert result.returncode == (101 if trap else 0), (source, result)
    if expected is not None:
        assert result.stdout.splitlines() == expected, (source, result)
    if trap:
        assert trap in result.stderr, (source, result)
    if marker is not None and (marker in exe.read_bytes()) != fast:
        misses.append(source)


def trial():
    for cond in ("d * d <= x", "x >= d * d", "observe(x) >= d * d"):
        pure = "observe" not in cond
        helper = "" if pure else "function observe(x: i64): i64 { println(x); return x; }"
        args = [2, 4, 49, 121, 127, 4294967291, 4294967297, 4294967311] if pure else [5]
        calls = "".join(f"test({x});" for x in args)
        check(f"""{helper}
function test(x: i64) {{
    let d = 2;
    while ({cond}) {{
        if (x % d == 0) {{ break; }}
        d += 1;
    }}
    if (d * d > x) {{ println(x); }}
}}
function main() {{ {calls} }}
""", WHEEL, ["2", "127", "4294967291", "4294967311"] if pure else ["5"] * 3, fast=pure)


def decimals():
    for expr in ("(v * 10 + c) - 48", "v * 10 + (c - 48)"):
        def scan(text, *, update=expr, initial=0, **kwargs):
            check(f"""function test(text: str) {{
    let s = {initial};
    let v = 0;
    for (const i of 0..19) {{
        let c = text[i] as i64;
        if (c == 44) {{
            s = (s * 31 + v) & 65535;
            v = 0;
        }} else {{
            v = {update};
        }}
    }}
    println(s);
    println(v);
}}
function observe(c: i64): i64 {{ println(c); return c; }}
function main() {{ test("{text}"); }}
""", SWAR, **kwargs)

        scan("12345,6789,00000123", expected=[str((12345 * 31 + 6789) & 65535), "123"])
        scan("123", expected=[], trap="bounds")
        scan("," * 19, initial=9223372036854775807, expected=[], trap=f"integer overflow at {src}:7:20")
        # '&' contributes -10, leaving -922337203685477580 before the final byte.
        scan("&77662796314522420(", expected=["0", "-9223372036854775808"])
        # Adding the raw byte to 9223372036854775800 overflows before subtracting 48.
        if expr.startswith("("):
            scan("9223372036854775807", expected=[], trap=f"integer overflow at {src}:10:25")
            scan("&77662796314522420!", expected=[], trap=f"integer overflow at {src}:10:30")
        else:
            scan("9223372036854775807", expected=["0", "9223372036854775807"])
            scan("9223372036854775808", expected=[], trap=f"integer overflow at {src}:10:24")
            scan("9223372036854775810", expected=[], trap=f"integer overflow at {src}:10:19")
            scan("&77662796314522420!", expected=[], trap=f"integer overflow at {src}:10:24")
            scan("," * 17 + "12", update="v * 10 + (observe(c) - 48)",
                 expected=["49", "50", "0", "12"], fast=False)
        scan("9223372036854775808", expected=["0", "-9223372036854775808"],
             flags=["--no-overflow-checks"])


def partition():
    """Issue #563: All 6 comparison operators, both swap orders, marker verification,
    and out-of-range cases isolating each of the 4 guards of cg_try_range_cond_swap."""
    swap_orders = [
        "let tmp = a[i]; a[i] = a[p]; a[p] = tmp;",
        "let tmp = a[p]; a[p] = a[i]; a[i] = tmp;",
    ]
    for op in ("<", "<=", ">", ">=", "==", "!="):
        for swap_stmt in swap_orders:
            check(f"""
function partFast(a: i64[], left: i64, right: i64, pivot: i64): i64 {{
    let p = left;
    for (const i of left..right) {{
        if (a[i] {op} pivot) {{
            {swap_stmt}
            p += 1;
        }}
    }}
    return p;
}}
function partRef(a: i64[], left: i64, right: i64, pivot: i64): i64 {{
    let p = left;
    let i = left;
    while (i < right) {{
        if (a[i] {op} pivot) {{
            {swap_stmt}
            p += 1;
        }}
        i += 1;
    }}
    return p;
}}
function main() {{
    let a = [7, 3, 5, 1, 5, 9, 2, 5, 8, 4];
    let b = [7, 3, 5, 1, 5, 9, 2, 5, 8, 4];
    const p1 = partFast(a, 1, 9, 5);
    const p2 = partRef(b, 1, 9, 5);
    assert(p1 == p2);
    for (const k of 0..10) {{ assert(a[k] == b[k]); }}
    println("ok");
}}
""", COND_SWAP, ["ok"])

    # Isolate all 4 guards in cg_try_range_cond_swap:
    # (1) negative start with short range (left < 0)
    # (2) end past length (right > len) with p starting inside [0..len)
    # (3) p starting >= len (p == len) with valid i in [0..len)
    # (4) count = end - start > avail = len - p (so p steps past len mid-loop)
    guard_cases = [
        ("neg_start", "part(a, -1, 1, 0, 5)", "index out of bounds (index -1, length 4)"),
        ("end_oob", "part(a, 0, 5, 0, 5)", "index out of bounds (index 4, length 4)"),
        ("p_ge_len", "part(a, 0, 2, 4, 10)", "index out of bounds (index 4, length 4)"),
        ("avail_oob", "part(a, 0, 3, 2, 10)", "index out of bounds (index 4, length 4)"),
    ]
    for _, call_expr, trap_msg in guard_cases:
        check(f"""
function part(a: i64[], left: i64, right: i64, p0: i64, pivot: i64): i64 {{
    let p = p0;
    for (const i of left..right) {{
        if (a[i] < pivot) {{
            let tmp = a[i];
            a[i] = a[p];
            a[p] = tmp;
            p += 1;
        }}
    }}
    return p;
}}
function main() {{
    let a = [1, 2, 3, 4];
    println({call_expr});
}}
""", COND_SWAP, [], trap=trap_msg)


def byte_hash():
    """Issue #563: cg_try_str_byte_hash with +%, negative offset, lower limit > 128,
    span > 127, and offset > 127 compared against while loops."""
    check(r"""
function hashAddFold(text: str): u64 {
    let h: u64 = 5381;
    for (const i of 0..text.len()) {
        let c = text[i] as i64;
        if (c >= 97 && c <= 122) { c -= 32; }
        h = (h +% (c as u64)) *% 33;
    }
    return h;
}
function hashAddFoldRef(text: str): u64 {
    let h: u64 = 5381;
    let i = 0;
    while (i < text.len()) {
        let c = text[i] as i64;
        if (c >= 97 && c <= 122) { c -= 32; }
        h = (h +% (c as u64)) *% 33;
        i += 1;
    }
    return h;
}
function hashHighRange(text: str): u64 {
    let h: u64 = 14695981039346656037;
    for (const i of 0..text.len()) {
        let c = text[i] as i64;
        if (c >= 130 && c <= 250) { c -= 130; }
        h = (h ^ (c as u64)) *% 1099511628211;
    }
    return h;
}
function hashHighRangeRef(text: str): u64 {
    let h: u64 = 14695981039346656037;
    let i = 0;
    while (i < text.len()) {
        let c = text[i] as i64;
        if (c >= 130 && c <= 250) { c -= 130; }
        h = (h ^ (c as u64)) *% 1099511628211;
        i += 1;
    }
    return h;
}
function hashWideSpan(text: str): u64 {
    let h: u64 = 14695981039346656037;
    for (const i of 0..text.len()) {
        let c = text[i] as i64;
        if (c >= 10 && c <= 200) { c += 150; }
        h = (h +% (c as u64)) *% 1099511628211;
    }
    return h;
}
function hashWideSpanRef(text: str): u64 {
    let h: u64 = 14695981039346656037;
    let i = 0;
    while (i < text.len()) {
        let c = text[i] as i64;
        if (c >= 10 && c <= 200) { c += 150; }
        h = (h +% (c as u64)) *% 1099511628211;
        i += 1;
    }
    return h;
}
function main() {
    let sb = StringBuilder.new();
    for (let i = 0; i < 200; i += 1) { sb.appendByte(((i * 7 + 13) & 255) as u8); }
    const s = sb.toString();
    assert(hashAddFold(s) == hashAddFoldRef(s));
    assert(hashHighRange(s) == hashHighRangeRef(s));
    assert(hashWideSpan(s) == hashWideSpanRef(s));
    println("ok");
}
""", None, ["ok"])


def signed_dec():
    """Issue #563: cg_try_signed_dec with strict bounds (c > 47 && c < 58),
    swapped comparisons (48 <= c && 57 >= c), alternate reset order, and delimiter > 127."""
    check(r"""
function decStrictSwapped(text: str): i64 {
    let sum = 0;
    let value = 0;
    let negative = false;
    for (const i of 0..text.len()) {
        const c = text[i] as i64;
        if (47 < c && 58 > c) {
            value = value * 10 + (c - 48);
        } else if (c == 45) {
            negative = true;
        } else if (c == 44 || c == 200) {
            if (negative) { sum -= value; } else { sum += value; }
            negative = false;
            value = 0;
        }
    }
    return sum * 1000 + value;
}
function decRef(text: str): i64 {
    let sum = 0;
    let value = 0;
    let negative = false;
    let i = 0;
    while (i < text.len()) {
        const c = text[i] as i64;
        if (47 < c && 58 > c) {
            value = value * 10 + (c - 48);
        } else if (c == 45) {
            negative = true;
        } else if (c == 44 || c == 200) {
            if (negative) { sum -= value; } else { sum += value; }
            negative = false;
            value = 0;
        }
        i += 1;
    }
    return sum * 1000 + value;
}
function main() {
    let sb = StringBuilder.new();
    sb.append("12,-34,5678");
    sb.appendByte(200 as u8);
    sb.append("-999,0,42");
    sb.appendByte(200 as u8);
    sb.append("7");
    const s = sb.toString();
    assert(decStrictSwapped(s) == decRef(s));
    println("ok");
}
""", None, ["ok"])


with tempfile.TemporaryDirectory() as tmp:
    luma = Path(sys.argv[1]).resolve()
    src = Path(tmp) / "test.lm"
    exe = Path(tmp) / "test"
    misses = []
    trial()
    decimals()
    partition()
    byte_hash()
    signed_dec()
    assert not misses, "\n".join(["Unexpected fast path selection:", *misses])
    print("PASS loop_shapes (trial, decimals, partition, byte_hash, signed_dec)")
