#!/usr/bin/env python3
"""
Static x86_64 -> Native AArch64 (ARM64) AOT Assembly Translator for Luma's compiler.

Translates Luma's Intel-syntax x86_64 compiler sources (compiler/**/*.s) into
native AArch64 assembly for macOS ARM64 (Mach-O) and Linux ARM64 (ELF64).

Register Map (exact 1-to-1, zero spills, callee-saved aligned with AAPCS64):
  rax -> x0   rdi -> x1   rsi -> x2   rdx -> x3   rcx -> x4   r8  -> x5
  r9  -> x6   r10 -> x7   r11 -> x8   rbx -> x19  r12 -> x20  r13 -> x21
  r14 -> x22  r15 -> x23  rbp -> x29  rsp -> x28
  xmm0..7 -> v0..v7 (d0..d7 / s0..s7 / q0..q7)
  Scratch temps: x9, x10, x11, x12, x13, x14, x15, x16, x17

Return addresses:
  x86 `call` pushes the return address. Here the called function does it: a label that can be
  called starts with `str x30, [x28, #-8]!` and `ret` becomes `ldr x30, [x28], #8 ; ret`, so a
  call is one `bl` and stack offsets stay the same. Jumping or falling into such a label enters
  after that first instruction. A jump to another file takes the return address off the stack first.

Carry Flag Convention (canonical everywhere, including across call/ret):
  AArch64 C == ~x86_CF (C=0 means x86 CF=1 / borrow / bit=1; C=1 means x86 CF=0).
  This matches AArch64 `cmp`/`subs` natively so `jb`/`jc` -> `b.lo`, `jae`/`jnc` -> `b.hs`,
  `ja` -> `b.hi`, `jbe` -> `b.ls`, and `stc`/`clc`/`bt`/`bts`/`btc`/`mul` set C via `cmp xzr, bit`.
"""

import argparse
import os
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path


# ---------------------------------------------------------------------------
# Register tables
# ---------------------------------------------------------------------------

REG_INFO = {}  # name -> (arm_idx, width_bits, is_high8)

_GPRS = [
    (0,  "rax", "eax", "ax",   "al",   "ah"),
    (1,  "rdi", "edi", "di",   "dil",  None),
    (2,  "rsi", "esi", "si",   "sil",  None),
    (3,  "rdx", "edx", "dx",   "dl",   "dh"),
    (4,  "rcx", "ecx", "cx",   "cl",   "ch"),
    (5,  "r8",  "r8d", "r8w",  "r8b",  None),
    (6,  "r9",  "r9d", "r9w",  "r9b",  None),
    (7,  "r10", "r10d","r10w", "r10b", None),
    (8,  "r11", "r11d","r11w", "r11b", None),
    (19, "rbx", "ebx", "bx",   "bl",   "bh"),
    (20, "r12", "r12d","r12w", "r12b", None),
    (21, "r13", "r13d","r13w", "r13b", None),
    (22, "r14", "r14d","r14w", "r14b", None),
    (23, "r15", "r15d","r15w", "r15b", None),
    (29, "rbp", "ebp", "bp",   "bpl",  None),
    (28, "rsp", "esp", "sp",   "spl",  None),
]

for _idx, _r64, _r32, _r16, _r8l, _r8h in _GPRS:
    REG_INFO[_r64] = (_idx, 64, False)
    REG_INFO[_r32] = (_idx, 32, False)
    REG_INFO[_r16] = (_idx, 16, False)
    REG_INFO[_r8l] = (_idx, 8,  False)
    if _r8h:
        REG_INFO[_r8h] = (_idx, 8, True)

XMM_REGS = {f"xmm{i}": i for i in range(16)}

SIZE_PREFIXES = {
    "byte": 8,
    "word": 16,
    "dword": 32,
    "qword": 64,
    "xmmword": 128,
    "oword": 128,
}

# Canonical AArch64 condition codes (with C = ~x86_CF)
COND_MAP = {
    "e": "eq", "z": "eq",
    "ne": "ne", "nz": "ne",
    "l": "lt", "nge": "lt",
    "le": "le", "ng": "le",
    "g": "gt", "nle": "gt",
    "ge": "ge", "nl": "ge",
    "b": "lo", "c": "lo", "nae": "lo",
    "ae": "hs", "nc": "hs", "nb": "hs",
    "a": "hi", "nbe": "hi",
    "be": "ls", "na": "ls",
    "s": "mi",
    "ns": "pl",
    "o": "vs",
    "no": "vc",
}

# Condition codes immediately after `adds` (where C == x86_CF directly!)
CARRY_READERS = {p + c for p in ("j", "set", "cmov") for c in ("c", "nc", "b", "nb", "ae", "nae", "a", "na", "be", "nbe")} | {"adc", "sbb", "rcl", "rcr"}
COND_MAP_ADDS = dict(COND_MAP)
COND_MAP_ADDS.update({
    "b": "hs", "c": "hs", "nae": "hs",
    "ae": "lo", "nc": "lo", "nb": "lo",
})


def xr(idx): return f"x{idx}"
def wr(idx): return f"w{idx}"


# ---------------------------------------------------------------------------
# String / Statement splitting helpers
# ---------------------------------------------------------------------------

def strip_comment(line):
    i = line.find("#")
    if i < 0:
        return line
    head = line[:i]
    if '"' not in head and "'" not in head:
        return head
    out = []
    inq = False
    in_char = False
    esc = False
    for ch in line:
        if esc:
            out.append(ch)
            esc = False
            continue
        if ch == "\\" and (inq or in_char):
            out.append(ch)
            esc = True
            continue
        if ch == '"' and not in_char:
            inq = not inq
            out.append(ch)
        elif ch == "'" and not inq:
            in_char = not in_char
            out.append(ch)
        elif ch == "#" and not inq and not in_char:
            break
        else:
            out.append(ch)
    return "".join(out)


def split_semis(line):
    if ";" not in line:
        return [line]
    if '"' not in line and "'" not in line:
        return line.split(";")
    parts = []
    cur = []
    inq = False
    in_char = False
    esc = False
    for ch in line:
        if esc:
            cur.append(ch)
            esc = False
            continue
        if ch == "\\" and (inq or in_char):
            cur.append(ch)
            esc = True
            continue
        if ch == '"' and not in_char:
            inq = not inq
            cur.append(ch)
        elif ch == "'" and not inq:
            in_char = not in_char
            cur.append(ch)
        elif ch == ";" and not inq and not in_char:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    parts.append("".join(cur))
    return parts


def split_args(s):
    if '"' not in s and "'" not in s and "(" not in s:
        args = [a.strip() for a in s.split(",")]
        if all(a.count("[") == a.count("]") for a in args):
            return args if args != [""] else []
    args = []
    cur = []
    depth = 0
    inq = False
    in_char = False
    esc = False
    for ch in s:
        if esc:
            cur.append(ch)
            esc = False
            continue
        if ch == "\\" and (inq or in_char):
            cur.append(ch)
            esc = True
            continue
        if ch == '"' and not in_char:
            inq = not inq
            cur.append(ch)
        elif ch == "'" and not inq:
            in_char = not in_char
            cur.append(ch)
        elif not inq and not in_char:
            if ch in "([":
                depth += 1
                cur.append(ch)
            elif ch in ")]":
                depth -= 1
                cur.append(ch)
            elif ch == "," and depth == 0:
                args.append("".join(cur).strip())
                cur = []
            else:
                cur.append(ch)
        else:
            cur.append(ch)
    tail = "".join(cur).strip()
    if tail or args:
        args.append(tail)
    return args


RE_IDENT = re.compile(r"(?<![A-Za-z0-9_])\.?[A-Za-z_][A-Za-z0-9_]*\b", re.A)
RE_ONE_IDENT = re.compile(r"\.?[A-Za-z_][A-Za-z0-9_]*", re.A)
RE_CHAR = re.compile(r"'((?:\\.|[^'\\]))'")
RE_OCTAL = re.compile(r"\b0([0-7]+)\b")


def eval_const_expr(expr, consts, *, condition=False):
    """Evaluate an integer assembly constant expression using known .equ values.
    Returns int or None if it contains unknown/label symbols."""
    s = expr.strip()
    if not s:
        return None
    if RE_ONE_IDENT.fullmatch(s):
        return consts.get(s)
    if s.isdecimal() and s[0] != "0":
        return int(s)
    # Handle character literals like '0', '\n', '\''
    def repl_char(m):
        inner = m.group(1)
        if inner == r"\n": return "10"
        if inner == r"\r": return "13"
        if inner == r"\t": return "9"
        if inner == r"\0": return "0"
        if inner == r"\\": return "92"
        if inner == r"\'": return "39"
        if len(inner) == 1: return str(ord(inner))
        return m.group(0)
    if "'" in s:
        s = RE_CHAR.sub(repl_char, s)
    # Replace octal literals like 0755 or 0644 -> 0o755
    s = RE_OCTAL.sub(r"0o\1", s)
    # Replace identifiers from consts
    unknown = [False]
    def repl_id(m):
        name = m.group(0)
        if name.startswith("0x") or name.startswith("0X") or name.startswith("0o") or name.startswith("0b"):
            return name
        if name in consts:
            return str(consts[name])
        unknown[0] = True
        return name
    s2 = RE_IDENT.sub(repl_id, s)
    s2 = s2.replace("/", "//")
    if unknown[0]:
        return None
    # Disallow dots (labels)
    if "." in s2:
        return None
    if condition:
        # Macro flags and host constants are integers by this point. Bind !
        # to the flag before comparisons and leave != untouched.
        s2 = re.sub(r"!\s*(-?(?:0[xX][0-9a-fA-F]+|0o[0-7]+|0b[01]+|[0-9]+))\b",
                    r"(\1 == 0)", s2)
        s2 = s2.replace("&&", " and ").replace("||", " or ")
    try:
        val = eval(s2, {"__builtins__": None}, {})
        if isinstance(val, int):
            return val
    except Exception:
        pass
    return None


# ---------------------------------------------------------------------------
# Preprocessor: .include, .if/.elseif/.else/.endif, .ifndef, .equ, .macro, .irp, .rept
# ---------------------------------------------------------------------------

RE_LABEL_COND = re.compile(r"^((?:[A-Za-z0-9_.$]+:\s*)+)(\.(?:if|ifndef|elseif|else|endif)\b.*)$")


class Preprocessor:
    def __init__(self, root_dir, host_os="darwin"):
        self.root = Path(root_dir)
        self.host_os = host_os
        self.consts = {}
        self.macros = {}  # lower_name -> (params, body_lines)
        self.macro_counter = 0

    def section_directive(self, kind):
        if self.host_os == "darwin":
            return {
                "SEC_TEXT":   ".section __TEXT,__text,regular,pure_instructions",
                "SEC_RODATA": ".section __TEXT,__const",
                "SEC_RELRO":  ".section __DATA,__const",
                "SEC_DATA":   ".section __DATA,__data",
                "SEC_BSS":    ".section __DATA,__bss",
            }[kind]
        else:
            return {
                "SEC_TEXT":   ".section .text",
                "SEC_RODATA": ".section .rodata",
                "SEC_RELRO":  '.section .data.rel.ro, "aw"',
                "SEC_DATA":   ".section .data",
                "SEC_BSS":    ".section .bss",
            }[kind]

    def expand_file(self, filepath):
        p = Path(filepath)
        if not p.is_absolute():
            p = self.root / p
        lines = p.read_text().splitlines()
        return self._process_lines(lines, p)

    def _process_lines(self, lines, cur_file):
        out = []
        i = 0
        n = len(lines)
        cond_stack = []  # list of [active_branch, any_taken, parent_active]

        def is_active():
            return all(c[0] for c in cond_stack)

        def condition_holds(expr):
            val = eval_const_expr(expr, self.consts, condition=True)
            if val is None:
                raise ValueError(f"{cur_file}:{i}: cannot evaluate assembly condition: {expr}")
            return bool(val)

        while i < n:
            raw = lines[i]
            i += 1
            stripped = strip_comment(raw).strip()
            m_lc = ":" in stripped and RE_LABEL_COND.match(stripped)
            if m_lc:
                if is_active():
                    out.append(m_lc.group(1).strip())
                stripped = m_lc.group(2).strip()

            # Conditional directives
            dot = stripped.startswith(".")
            m_if = dot and re.match(r"^\.if\s+(.+)$", stripped)
            m_ifndef = dot and re.match(r"^\.ifndef\s+(\S+)$", stripped)
            m_elseif = dot and re.match(r"^\.elseif\s+(.+)$", stripped)
            if m_if:
                parent = is_active()
                take = parent and condition_holds(m_if.group(1))
                cond_stack.append([take, take, parent])
                continue
            if m_ifndef:
                parent = is_active()
                take = bool(parent and (m_ifndef.group(1) not in self.consts))
                cond_stack.append([take, take, parent])
                continue
            if m_elseif:
                top = cond_stack[-1]
                if not top[2] or top[1]:
                    top[0] = False
                else:
                    take = condition_holds(m_elseif.group(1))
                    top[0] = take
                    if take:
                        top[1] = True
                continue
            if stripped == ".else":
                top = cond_stack[-1]
                if not top[2] or top[1]:
                    top[0] = False
                else:
                    top[0] = True
                    top[1] = True
                continue
            if stripped == ".endif":
                cond_stack.pop()
                continue

            if not is_active():
                continue

            # Macro definition
            m_mac = dot and re.match(r"^\.macro\s+(\S+)(.*)$", stripped)
            if m_mac:
                mname = m_mac.group(1).lower()
                pstr = m_mac.group(2).strip()
                params = []
                if pstr:
                    for tok in re.split(r"[,\s]+", pstr):
                        tok = tok.strip()
                        if tok:
                            if "=" in tok:
                                pn, dv = tok.split("=", 1)
                                params.append((pn.strip(), dv.strip()))
                            else:
                                params.append((tok, ""))
                body = []
                depth = 1
                while i < n:
                    bl = lines[i]
                    i += 1
                    bs = strip_comment(bl).strip()
                    if re.match(r"^\.macro\b", bs):
                        depth += 1
                    elif re.match(r"^\.endm\b", bs):
                        depth -= 1
                        if depth == 0:
                            break
                    body.append(bl)
                # Keep SEC_* macros intercepted by section_directive
                if mname.upper() not in ("SEC_TEXT", "SEC_RODATA", "SEC_RELRO", "SEC_DATA", "SEC_BSS"):
                    self.macros[mname] = (params, body)
                continue

            # .irp / .rept
            m_irp = dot and re.match(r"^\.irp\s+(\S+)\s*,\s*(.+)$", stripped)
            m_rept = dot and re.match(r"^\.rept\s+(.+)$", stripped)
            if m_irp or m_rept:
                body = []
                depth = 1
                while i < n:
                    bl = lines[i]
                    i += 1
                    bs = strip_comment(bl).strip()
                    if re.match(r"^\.(irp|rept)\b", bs):
                        depth += 1
                    elif re.match(r"^\.endr\b", bs):
                        depth -= 1
                        if depth == 0:
                            break
                    body.append(bl)
                expanded = []
                if m_irp:
                    pname = m_irp.group(1)
                    vals = [v.strip() for v in m_irp.group(2).split(",")]
                    for v in vals:
                        for bl in body:
                            bl2 = bl.replace(f"\\{pname}\\()", v).replace(f"\\{pname}", v)
                            expanded.append(bl2)
                else:
                    cnt = eval_const_expr(m_rept.group(1), self.consts)
                    for _ in range(cnt):
                        expanded.extend(body)
                out.extend(self._process_lines(expanded, cur_file))
                continue

            # .include
            m_inc = dot and re.match(r'^\.include\s+"([^"]+)"$', stripped)
            if m_inc:
                inc_path = m_inc.group(1)
                # Fast-path pure byte blob .inc files (arm64/*_blob.inc, x86_64/*_blob.inc)
                if inc_path.endswith("blob.inc"):
                    out.append(f'.include "{inc_path}"')
                else:
                    out.extend(self.expand_file(inc_path))
                continue

            # .equ / .set
            m_equ = dot and re.match(r"^\.(equ|set)\s+(\.?[A-Za-z_][A-Za-z0-9_]*)\s*,\s*(.+)$", stripped)
            if m_equ:
                cname = m_equ.group(2)
                val = eval_const_expr(m_equ.group(3), self.consts)
                if val is not None:
                    self.consts[cname] = val
                out.append(f".equ {cname}, {val}" if val is not None else raw)
                continue

            # Section macro shortcuts
            if stripped in ("SEC_TEXT", "SEC_RODATA", "SEC_RELRO", "SEC_DATA", "SEC_BSS"):
                out.append(self.section_directive(stripped))
                continue

            # A macro with other statements on its line: one line each, or the last argument
            # would take in everything after the semicolon.
            if ";" in stripped:
                parts = [x.strip() for x in split_semis(stripped) if x.strip()]
                words = [re.sub(r"^(?:[A-Za-z0-9_.$]+:\s*)*", "", x).split(None, 1) for x in parts]
                if len(parts) > 1 and any(w and w[0].lower() in self.macros for w in words):
                    out.extend(self._process_lines(parts, cur_file))
                    continue

            # Check for macro invocation (may have label prefix or be on a line)
            if stripped and not stripped.startswith("."):
                lbl_pfx, rest = "", stripped
                if ":" in stripped:
                    m_lbl = re.match(r"^((?:[A-Za-z0-9_.$]+:\s*)*)(.*)$", stripped)
                    lbl_pfx = m_lbl.group(1)
                    rest = m_lbl.group(2).strip()
                if rest:
                    toks = rest.split(None, 1)
                    first = toks[0].lower()
                    if first in self.macros:
                        if lbl_pfx.strip():
                            out.append(lbl_pfx.strip())
                        arg_str = toks[1] if len(toks) > 1 else ""
                        call_args = split_args(arg_str) if arg_str else []
                        params, body = self.macros[first]
                        self.macro_counter += 1
                        uniq = str(self.macro_counter)
                        subst = {}
                        for idx, (pn, dv) in enumerate(params):
                            val = call_args[idx] if idx < len(call_args) else dv
                            # Like GNU as: quotes around an argument are not part of it
                            if len(val) > 1 and val[0] == val[-1] == '"':
                                val = val[1:-1]
                            subst[pn] = val
                        exp_body = []
                        for bl in body:
                            bl2 = bl.replace("\\@", uniq)
                            # Replace longest param names first to avoid prefix collision
                            for pn in sorted(subst.keys(), key=len, reverse=True):
                                val = subst[pn]
                                bl2 = bl2.replace(f"\\{pn}\\()", val)
                                bl2 = re.sub(r"\\" + re.escape(pn) + r"(?![A-Za-z0-9_])", lambda _, v=val: v, bl2)
                            exp_body.append(bl2)
                        out.extend(self._process_lines(exp_body, cur_file))
                        continue

            out.append(raw)
        return out


# ---------------------------------------------------------------------------
# Embedded x86 target machine-code blob extraction
# ---------------------------------------------------------------------------

def _parse_macho64_sections_and_syms(obj_bytes):
    """Parse Mach-O 64-bit relocatable object to get (sections, symbols)."""
    magic, cputype, cpusub, filetype, ncmds, sizeofcmds, flags, res = struct.unpack_from("<IIIIIIII", obj_bytes, 0)
    assert magic == 0xFEEDFACF, f"Not Mach-O 64: {hex(magic)}"
    off = 32
    sections = []  # 1-based index: (sectname, segname, addr, size, fileoff)
    symtab_info = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", obj_bytes, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", obj_bytes, off + 64)[0]
            soff = off + 72
            for _s in range(nsects):
                sectname = obj_bytes[soff:soff+16].split(b"\0", 1)[0].decode()
                segname = obj_bytes[soff+16:soff+32].split(b"\0", 1)[0].decode()
                addr, size, fileoff = struct.unpack_from("<QQI", obj_bytes, soff + 32)
                sections.append((sectname, segname, addr, size, fileoff))
                soff += 80
        elif cmd == 0x02:  # LC_SYMTAB
            symoff, nsyms, stroff, strsize = struct.unpack_from("<IIII", obj_bytes, off + 8)
            symtab_info = (symoff, nsyms, stroff, strsize)
        off += cmdsize
    assert symtab_info is not None
    symoff, nsyms, stroff, strsize = symtab_info
    syms = {}
    for k in range(nsyms):
        n_strx, n_type, n_sect, n_desc, n_value = struct.unpack_from("<IBBHQ", obj_bytes, symoff + k * 16)
        if n_sect == 0:
            continue
        end = obj_bytes.index(b"\0", stroff + n_strx)
        name = obj_bytes[stroff + n_strx:end].decode()
        syms[name] = (n_sect, n_value)
    return sections, syms


def _parse_elf64_sections_and_syms(obj_bytes):
    """Parse ELF64 relocatable object to get (sections, symbols)."""
    assert obj_bytes[:4] == b"\x7fELF"
    e_shoff = struct.unpack_from("<Q", obj_bytes, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", obj_bytes, 58)
    shdrs = []
    for k in range(e_shnum):
        sh = struct.unpack_from("<IIQQQQIIQQ", obj_bytes, e_shoff + k * e_shentsize)
        shdrs.append(sh)
    symtab_sh = None
    strtab_sh = None
    for sh in shdrs:
        if sh[1] == 2:  # SHT_SYMTAB
            symtab_sh = sh
            strtab_sh = shdrs[sh[6]]
            break
    assert symtab_sh is not None
    str_off = strtab_sh[4]
    sym_off, sym_sz, sym_ent = symtab_sh[4], symtab_sh[5], symtab_sh[9]
    syms = {}
    for o in range(0, sym_sz, sym_ent):
        st_name, st_info, st_other, st_shndx, st_value, st_size = struct.unpack_from("<IBBHQQ", obj_bytes, sym_off + o)
        if st_shndx == 0 or st_shndx >= e_shnum:
            continue
        end = obj_bytes.index(b"\0", str_off + st_name)
        name = obj_bytes[str_off + st_name:end].decode()
        if name:
            syms[name] = (st_shndx, st_value)
    return shdrs, syms


def assemble_x86_blobs(blob_chunks, consts, host_os, x86_asm_cmd=None):
    """
    Assemble extracted x86_64/x86_32/x86_16 target template chunks using an x86_64 assembler.
    blob_chunks: list of (chunk_id, mode, lines, labels_list)
      where mode is 'code64', 'code32', or 'code16'.
    Returns dict: chunk_id -> (raw_bytes, [(label_name, byte_offset), ...]).
    """
    if not blob_chunks:
        return {}

    asm_lines = [".intel_syntax noprefix"]
    for cname, cval in consts.items():
        asm_lines.append(f".equ {cname}, {cval}")

    # Always assemble blobs into ELF64 (.text/.data) so there is no Mach-O
    # subsections_via_symbols atom splitting: all internal branches & .quad diffs
    # fold to 100% exact raw bytes with zero relocations!
    asm_lines.append(".section .text")

    # Emit each chunk sequentially with NO .global labels inside __text (prevents Mach-O
    # from turning internal branches into unresolved relocations!), and record exact byte
    # offsets relative to __xb_base in a .data table of .quad differences.
    dotc = sorted(((k, v) for k, v in consts.items() if k.startswith(".")), key=lambda kv: -len(kv[0]))
    asm_lines.append(".global __xb_base")
    asm_lines.append("__xb_base:")
    asm_lines.append(".Lxb_base:")
    chunk_meta = []  # (cid, start_lbl, end_lbl, [(lname, local_anchor), ...])
    for cid, mode, clines, clabels in blob_chunks:
        asm_lines.append(f".{mode}")
        # Alignment inside a chunk counts from its start. Other chunks stay next to each other,
        # because some of them jump into the next one.
        if any(re.match(r"\s*\.(p2align|balign|align)\b", x) for x in clines):
            asm_lines.append(".p2align 4")
        slbl = f".Lxb_s_{cid}"
        elbl = f".Lxb_e_{cid}"
        asm_lines.append(f"{slbl}:")
        lbl_anchors = []
        lbl_counter = 0
        for line in clines:
            code = strip_comment(line)
            for _cn, _cv in dotc:
                if _cn in code:
                    code = re.sub(re.escape(_cn) + r"(?![A-Za-z0-9_])", str(_cv), code)
            stmts = split_semis(code)
            new_stmts = []
            for st in stmts:
                s = st.strip()
                while True:
                    m = re.match(r"^(\.?[A-Za-z_][A-Za-z0-9_]*):(.*)$", s)
                    if not m:
                        break
                    lname = m.group(1)
                    rest = m.group(2).strip()
                    albl = f".Lxb_a_{cid}_{lbl_counter}"
                    lbl_counter += 1
                    lbl_anchors.append((lname, albl))
                    asm_lines.append(f"{albl}:")
                    asm_lines.append(f"{lname}:")
                    s = rest
                if s:
                    # clang puts the operands of xchg into the instruction in the opposite order.
                    # Swap them, so that a compiler built on macOS writes the same programs.
                    if host_os == "darwin":
                        s = re.sub(r"^xchg\s+(\w+),\s*(\w+)$", r"xchg \2, \1", s)
                    new_stmts.append(s)
            if new_stmts:
                asm_lines.append("; ".join(new_stmts))
        asm_lines.append(f"{elbl}:")
        asm_lines.append(".code64")
        chunk_meta.append((cid, slbl, elbl, lbl_anchors))

    asm_lines.append(".section .data")
    asm_lines.append(".p2align 3")
    asm_lines.append(".global __xb_offs")
    asm_lines.append("__xb_offs:")
    for cid, slbl, elbl, lbl_anchors in chunk_meta:
        asm_lines.append(f"    .quad {slbl} - .Lxb_base")
        asm_lines.append(f"    .quad {elbl} - .Lxb_base")
        for _lname, albl in lbl_anchors:
            asm_lines.append(f"    .quad {albl} - .Lxb_base")

    with tempfile.TemporaryDirectory() as td:
        src_p = Path(td) / "blobs.s"
        obj_p = Path(td) / "blobs.o"
        src_p.write_text("\n".join(asm_lines) + "\n")
        if x86_asm_cmd:
            cmd = list(x86_asm_cmd) + ["-o", str(obj_p), str(src_p)]
        elif host_os == "darwin":
            cmd = ["clang", "-target", "x86_64-unknown-linux-elf", "-x", "assembler", "-c", "-o", str(obj_p), str(src_p)]
        else:
            cmd = ["x86_64-linux-gnu-as", "-64", "-o", str(obj_p), str(src_p)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"Failed assembling x86 target blobs:\n{r.stderr}")
        obj_bytes = obj_p.read_bytes()

    if obj_bytes[:4] == b"\x7fELF":
        shdrs, syms = _parse_elf64_sections_and_syms(obj_bytes)
        def get_sec_bytes(sec_idx):
            sh = shdrs[sec_idx]
            return obj_bytes[sh[4]:sh[4]+sh[5]], 0
        def lookup(name):
            return syms[name]
    else:
        sections, syms = _parse_macho64_sections_and_syms(obj_bytes)
        def get_sec_bytes(sec_idx):
            sectname, segname, addr, size, fileoff = sections[sec_idx - 1]
            return obj_bytes[fileoff:fileoff+size], addr
        def lookup(name):
            return syms[name] if name in syms else syms["_" + name]

    t_sec, t_val = lookup("__xb_base")
    text_data, text_base = get_sec_bytes(t_sec)
    t_off0 = t_val - text_base

    d_sec, d_val = lookup("__xb_offs")
    data_bytes, data_base = get_sec_bytes(d_sec)
    d_pos = d_val - data_base

    def next_q():
        nonlocal d_pos
        v = struct.unpack_from("<Q", data_bytes, d_pos)[0]
        d_pos += 8
        return v

    result = {}
    for cid, slbl, elbl, lbl_anchors in chunk_meta:
        s_rel = next_q()
        e_rel = next_q()
        raw = text_data[t_off0 + s_rel : t_off0 + e_rel]
        lbl_offs = []
        for lname, _albl in lbl_anchors:
            l_rel = next_q()
            lbl_offs.append((lname, l_rel - s_rel))
        lbl_offs.sort(key=lambda x: x[1])
        result[cid] = (raw, lbl_offs)
    return result


def detect_and_extract_x86_blobs(lines, filename, consts, host_os, x86_asm_cmd=None):
    """
    For x86_64/codegen.s, x86_32/codegen.s, and x86_16/mbr.s:
    Identify all embedded x86 target machine-code regions, assemble them as exact
    raw x86 bytes, and replace them in `lines` with SEC_RODATA `.byte` blocks
    preserving every label (and compute exact label-distance constants!).
    """
    fname = str(filename).replace("\\", "/")
    is_mbr = fname.endswith("x86_16/mbr.s")
    is_x32 = fname.endswith("x86_32/codegen.s")
    is_x64 = fname.endswith("x86_64/codegen.s")
    if not (is_mbr or is_x32 or is_x64):
        return lines, {}

    # Track section per line and label -> line_idx
    lbl_line = {}
    for idx, l in enumerate(lines):
        c = strip_comment(l)
        for st in split_semis(c):
            for m in re.finditer(r"^(\.?[A-Za-z_][A-Za-z0-9_]*):", st.strip()):
                lbl_line[m.group(1)] = idx

    spans = []  # (start_line, end_line_inclusive, mode)

    if is_mbr:
        # Everything between .code16 and next section directive (.section)
        s = None
        for idx, l in enumerate(lines):
            st = strip_comment(l).strip()
            if st == ".code16":
                s = idx
            elif s is not None and st.startswith(".section"):
                spans.append((s, idx - 1, "code16"))
                s = None
        if s is not None:
            spans.append((s, len(lines) - 1, "code16"))
    elif is_x32:
        # Everything from .code32 to end of file (or next .code64)
        s = None
        for idx, l in enumerate(lines):
            st = strip_comment(l).strip()
            if st == ".code32":
                s = idx
            elif s is not None and st == ".code64":
                spans.append((s, idx - 1, "code32"))
                s = None
        if s is not None:
            spans.append((s, len(lines) - 1, "code32"))
    elif is_x64:
        # Every span [A .. B] referenced by `B - A` where A and B are labels in this file,
        # PLUS any constant-size snippet referenced by `lea rdi, [rip + LABEL]` + `emit_bytes`
        # that isn't a string/data label!
        raw_spans = []
        for idx, l in enumerate(lines):
            c = strip_comment(l)
            for m in re.finditer(r"(\.?[A-Za-z_][A-Za-z0-9_]*)\s*-\s*(\.?[A-Za-z_][A-Za-z0-9_]*)", c):
                b, a = m.group(1), m.group(2)
                if a in lbl_line and b in lbl_line and lbl_line[a] < lbl_line[b]:
                    raw_spans.append((lbl_line[a], lbl_line[b]))
        # Also catch tiny constant-length code snippets and dual-use/unreferenced blob spans
        for lname in (".Lmb_f64_in", ".Lmb_f64_out"):
            if lname in lbl_line:
                st = lbl_line[lname]
                raw_spans.append((st, st + 1))
        for la, lb in ((".Lva_store", ".Lva_publish"),):
            if la in lbl_line and lb in lbl_line and lbl_line[la] < lbl_line[lb]:
                raw_spans.append((lbl_line[la], lbl_line[lb]))

        # Merge overlapping/adjacent spans
        raw_spans.sort()
        merged = []
        for s, e in raw_spans:
            if merged and s <= merged[-1][1] + 1:
                merged[-1] = (merged[-1][0], max(merged[-1][1], e))
            else:
                merged.append((s, e))
        # Expand end line if the end label itself is on line `e` (include line `e` ONLY for the label, not trailing code!)
        # Actually line `e` is `.Lfoo_end:` (just the label). Check if line `e` has any instruction after the label.
        _dre = re.compile(r"^(\.byte|\.long|\.word|\.quad|\.short|\.int)\b")
        def _isdata(k):
            return k < len(lines) and bool(_dre.match(strip_comment(lines[k]).strip()))
        def _islabel(k):
            return k < len(lines) and bool(re.match(r"^(\.?[A-Za-z_0-9][A-Za-z0-9_]*:\s*)+$", strip_comment(lines[k]).strip()))
        for s, e in merged:
            # include trailing raw template data (.byte/.long following the end label) and trailing .L end label
            while True:
                if _isdata(e + 1):
                    e += 1
                elif _islabel(e + 1) and _isdata(e + 2):
                    e += 2
                elif _islabel(e + 1) and strip_comment(lines[e + 1]).strip().startswith(".L") and (e + 2 >= len(lines) or not strip_comment(lines[e + 2]).strip()):
                    e += 1
                else:
                    break
            spans.append((s, e, "code64"))

    if not spans:
        return lines, {}

    # Prepare blob chunks for x86 assembler
    blob_chunks = []
    skip_lines = {}  # start_line -> (cid, end_line, trailing_stmt_on_end_line)
    in_blob = set()

    for cid, (s, e, mode) in enumerate(spans):
        clines = []
        trailing_end = ""
        for k in range(s, e + 1):
            st = strip_comment(lines[k]).strip()
            if st in (".code16", ".code32", ".code64"):
                in_blob.add(k)
                continue
            if k == e and is_x64:
                # On end line, keep only the end label(s) inside blob; any instruction after belongs to host!
                m = re.match(r"^((?:\.?[A-Za-z_][A-Za-z0-9_]*:\s*)+)(.*)$", st)
                if m and m.group(2).strip():
                    clines.append(m.group(1).strip())
                    trailing_end = m.group(2).strip()
                else:
                    clines.append(lines[k])
            else:
                clines.append(lines[k])
            in_blob.add(k)
        blob_chunks.append((cid, mode, clines, []))
        skip_lines[s] = (cid, e, trailing_end)

    assembled = assemble_x86_blobs(blob_chunks, consts, host_os, x86_asm_cmd=x86_asm_cmd)

    # Record exact byte offsets per blob label so `B - A` can be folded to exact integers!
    blob_label_pos = {}  # label -> (cid, offset)
    for cid, (raw, lbl_offs) in assembled.items():
        for lname, off in lbl_offs:
            blob_label_pos[lname] = (cid, off)

    ro_sec = ".section __TEXT,__const" if host_os == "darwin" else ".section .rodata"
    text_sec = ".section __TEXT,__text,regular,pure_instructions" if host_os == "darwin" else ".section .text"

    # Rebuild lines replacing blob ranges with raw .byte blocks in rodata (switching back to current section!)
    cur_sec = text_sec
    new_lines = []
    idx = 0
    while idx < len(lines):
        st = strip_comment(lines[idx]).strip()
        if st.startswith(".section") or st == ".text":
            cur_sec = st
        if idx in skip_lines:
            cid, e, trailing_end = skip_lines[idx]
            raw, lbl_offs = assembled[cid]
            if cur_sec != ro_sec:
                new_lines.append(ro_sec)
            # Emit labels interleaved with .byte rows
            pos = 0
            # Group labels by offset
            by_off = {}
            for lname, loff in lbl_offs:
                by_off.setdefault(loff, []).append(lname)
            sorted_offs = sorted(by_off.keys())
            for loff in sorted_offs:
                if loff > pos:
                    _emit_byte_lines(new_lines, raw[pos:loff])
                    pos = loff
                for lname in by_off[loff]:
                    new_lines.append(f"{lname}:")
            if pos < len(raw):
                _emit_byte_lines(new_lines, raw[pos:])
            if cur_sec != ro_sec:
                new_lines.append(cur_sec)
            # Dual-use host+blob: .Llcg_const falls directly through into .Llcg_pow!
            # Keep a host-labeled copy of .Llcg_pow's body so ARM64 host execution works too.
            if any(ln == ".Llcg_pow" for ln, _ in lbl_offs):
                for _cl in blob_chunks[cid][2]:
                    _cs = strip_comment(_cl).strip()
                    if _cs == ".Llcg_pow:":
                        continue
                    _cl2 = _cl.replace(".Llcg_bit", ".Llcg_bit_h").replace(".Llcg_square", ".Llcg_square_h").replace(".Llcg_pow_end", ".Llcg_pow_end_h")
                    new_lines.append(_cl2)
            if trailing_end:
                new_lines.append(trailing_end)
            idx = e + 1
        else:
            new_lines.append(lines[idx])
            idx += 1

    return new_lines, blob_label_pos


def _emit_byte_lines(out, data):
    for i in range(0, len(data), 16):
        chunk = data[i:i+16]
        out.append("    .byte " + ", ".join(f"0x{b:02x}" for b in chunk))


# ---------------------------------------------------------------------------
# Operand parser
# ---------------------------------------------------------------------------

class Operand:
    def __init__(self, kind, width=None, **kw):
        self.kind = kind      # 'reg', 'xmm', 'mem', 'imm', 'sym'
        self.width = width    # 8, 16, 32, 64, 128, or None
        for k, v in kw.items():
            setattr(self, k, v)


RE_MEM = re.compile(r"^(?:(byte|word|dword|qword|xmmword|oword)\s+ptr\s+)?\[(.+)\]$", re.I)
RE_DIFF = re.compile(r"^(\.?[A-Za-z_][A-Za-z0-9_]*)\s*-\s*(\.?[A-Za-z_][A-Za-z0-9_]*)(.*)$")
RE_RIP = re.compile(r"^rip\s*\+\s*(.+)$", re.I)
RE_SYM_OFF = re.compile(r"^([A-Za-z0-9_.$]+)\s*([+-].+)$")
RE_REG_SCALE = re.compile(r"^([a-z0-9]+)\s*\*\s*([1248])$")
RE_SCALE_REG = re.compile(r"^([1248])\s*\*\s*([a-z0-9]+)$")


def eval_with_labels(s, consts, blob_label_pos):
    """eval_const_expr where blob labels have a value too; None when `s` names none of them."""
    names = RE_IDENT.findall(s)
    if not any(k in blob_label_pos for k in names):
        return None
    known = {k: consts[k] for k in names if k in consts}
    for k in names:
        if k in blob_label_pos:
            cid, off = blob_label_pos[k]
            known[k] = cid * 10**7 + off
    v = eval_const_expr(s, known)
    return v if v is not None and abs(v) < 10**7 else None


def parse_operand(text, consts, blob_label_pos):
    s = text.strip()
    if not s:
        return None
    low = s.lower()

    # Plain GPR?
    if low in REG_INFO:
        idx, w, hi8 = REG_INFO[low]
        return Operand("reg", width=w, idx=idx, hi8=hi8, name=low)

    # XMM?
    if low in XMM_REGS:
        return Operand("xmm", width=128, idx=XMM_REGS[low], name=low)

    # Memory operand: `[size ptr] [inner]`
    m_mem = RE_MEM.match(s)
    if m_mem:
        sz = SIZE_PREFIXES[m_mem.group(1).lower()] if m_mem.group(1) else None
        inner = m_mem.group(2).strip()
        return parse_mem_inner(inner, sz, consts, blob_label_pos)

    # Strip optional `offset ` prefix
    if low.startswith("offset "):
        s = s[7:].strip()

    _v = eval_const_expr(s, consts)
    if _v is not None:
        return Operand("imm", val=_v)
    _v = eval_with_labels(s, consts, blob_label_pos)
    if _v is not None:
        return Operand("imm", val=_v)

    # Label difference `B - A` where both are in blob_label_pos -> exact integer!
    m_diff = RE_DIFF.match(s)
    if m_diff:
        b, a, rest = m_diff.group(1), m_diff.group(2), m_diff.group(3).strip()
        if a in blob_label_pos and b in blob_label_pos and blob_label_pos[a][0] == blob_label_pos[b][0]:
            d = blob_label_pos[b][1] - blob_label_pos[a][1]
            if rest:
                ev = eval_const_expr(f"({d}){rest}", consts)
                if ev is not None:
                    return Operand("imm", val=ev)
            else:
                return Operand("imm", val=d)
        elif not rest:
            return Operand("symdiff", a=a, b=b)

    # Otherwise symbol / label (including numeric `1f`, `2b`)
    return Operand("sym", name=s)


def parse_mem_inner(inner, width, consts, blob_label_pos):
    # Split inner expression into signed additive terms
    # First check RIP-relative: `rip + sym [+ off]`
    m_rip = RE_RIP.match(inner)
    if m_rip:
        expr = m_rip.group(1).strip()
        # Split into base symbol and optional integer offset
        m_so = RE_SYM_OFF.match(expr)
        if m_so:
            sym = m_so.group(1)
            off = eval_const_expr(m_so.group(2), consts)
            if off is None:
                raise ValueError(f"Cannot evaluate RIP offset in [{inner}]")
            return Operand("mem", width=width, rip_sym=sym, disp=off, base=None, index=None, scale=1)
        return Operand("mem", width=width, rip_sym=expr, disp=0, base=None, index=None, scale=1)

    # Tokenize +/- terms outside parentheses
    terms = []
    sign = 1
    cur = []
    depth = 0
    for ch in inner:
        if ch == "(":
            depth += 1
            cur.append(ch)
        elif ch == ")":
            depth -= 1
            cur.append(ch)
        elif ch in "+-" and depth == 0:
            t = "".join(cur).strip()
            if t:
                terms.append((sign, t))
            sign = 1 if ch == "+" else -1
            cur = []
        else:
            cur.append(ch)
    t = "".join(cur).strip()
    if t:
        terms.append((sign, t))

    base = None       # (arm_idx, width)
    index = None      # (arm_idx, width)
    scale = 1
    disp = 0
    sym = None
    syms = []

    for sgn, term in terms:
        tl = term.lower()
        # Plain register
        if tl in REG_INFO:
            ridx, rw, _ = REG_INFO[tl]
            assert sgn == 1
            if base is None:
                base = (ridx, rw)
            else:
                index = (ridx, rw)
                scale = 1
            continue
        # reg * scale or scale * reg
        m_sc = RE_REG_SCALE.match(tl)
        if m_sc and m_sc.group(1) in REG_INFO:
            ridx, rw, _ = REG_INFO[m_sc.group(1)]
            index = (ridx, rw)
            scale = int(m_sc.group(2))
            continue
        m_sc2 = RE_SCALE_REG.match(tl)
        if m_sc2 and m_sc2.group(2) in REG_INFO:
            ridx, rw, _ = REG_INFO[m_sc2.group(2)]
            index = (ridx, rw)
            scale = int(m_sc2.group(1))
            continue
        # Constant expression?
        v = eval_const_expr(term, consts)
        if v is not None:
            disp += sgn * v
            continue
        v = eval_with_labels(term, consts, blob_label_pos)
        if v is not None:
            disp += sgn * v
            continue
        # Otherwise symbol
        syms.append((sgn, term))

    pos = [n for g, n in syms if g == 1]
    neg = [n for g, n in syms if g == -1]
    while pos and neg:
        pn, nn = pos[0], neg[0]
        if pn in blob_label_pos and nn in blob_label_pos and blob_label_pos[pn][0] == blob_label_pos[nn][0]:
            disp += blob_label_pos[pn][1] - blob_label_pos[nn][1]
            pos.pop(0); neg.pop(0)
        else:
            break
    assert len(pos) <= 1 and not neg, f"Unsupported symbols in mem [{inner}]"
    sym = pos[0] if pos else None
    return Operand("mem", width=width, rip_sym=sym, base=base, index=index, scale=scale, disp=disp)


# ---------------------------------------------------------------------------
# AArch64 Translator
# ---------------------------------------------------------------------------

RE_LABEL = re.compile(r"^([A-Za-z0-9_.$]+):(.*)$")


class Translator:
    def __init__(self, host_os, consts, blob_label_pos):
        self.host_os = host_os
        self.consts = consts
        self.blob_label_pos = blob_label_pos
        self.out = []
        self.lbl_id = 0

    def emit(self, s):
        self.out.append(s)

    def fresh_lbl(self, pfx="tr"):
        self.lbl_id += 1
        return f".L{pfx}_{self.lbl_id}"

    def load_sym_addr(self, dst_x, sym, off=0):
        if self.host_os == "darwin":
            self.emit(f"    adrp {dst_x}, {sym}@PAGE")
            self.emit(f"    add {dst_x}, {dst_x}, {sym}@PAGEOFF")
        else:
            self.emit(f"    adrp {dst_x}, {sym}")
            self.emit(f"    add {dst_x}, {dst_x}, :lo12:{sym}")
        if off != 0:
            self.add_imm64(dst_x, dst_x, off)

    def load_imm64(self, dst_x, val):
        val &= 0xFFFFFFFFFFFFFFFF
        if val == 0:
            self.emit(f"    mov {dst_x}, #0")
            return
        if val <= 0xFFFF:
            self.emit(f"    movz {dst_x}, #{val}")
            return
        inv = (~val) & 0xFFFFFFFFFFFFFFFF
        if inv <= 0xFFFF:
            self.emit(f"    movn {dst_x}, #{inv}")
            return
        # Check if 32-bit unsigned (high 32 bits zero) -> use w-reg movz/movk (2 insns max)
        chunks = [(val >> (16 * k)) & 0xFFFF for k in range(4)]
        first = True
        for k, c in enumerate(chunks):
            if c != 0:
                sh = f", lsl #{k * 16}" if k > 0 else ""
                if first:
                    self.emit(f"    movz {dst_x}, #0x{c:x}{sh}")
                    first = False
                else:
                    self.emit(f"    movk {dst_x}, #0x{c:x}{sh}")

    def load_imm32(self, dst_w, val):
        val &= 0xFFFFFFFF
        if val == 0:
            self.emit(f"    mov {dst_w}, #0")
            return
        if val <= 0xFFFF:
            self.emit(f"    movz {dst_w}, #{val}")
            return
        inv = (~val) & 0xFFFFFFFF
        if inv <= 0xFFFF:
            self.emit(f"    movn {dst_w}, #{inv}")
            return
        lo = val & 0xFFFF
        hi = (val >> 16) & 0xFFFF
        self.emit(f"    movz {dst_w}, #0x{lo:x}")
        if hi:
            self.emit(f"    movk {dst_w}, #0x{hi:x}, lsl #16")

    def add_imm64(self, dst_x, src_x, imm, tmp_x="x15"):
        if imm == 0:
            if dst_x != src_x:
                self.emit(f"    mov {dst_x}, {src_x}")
            return
        if 0 < imm < 4096:
            self.emit(f"    add {dst_x}, {src_x}, #{imm}")
        elif -4095 <= imm < 0:
            self.emit(f"    sub {dst_x}, {src_x}, #{-imm}")
        elif 0 < imm < (4096 << 12) and (imm & 0xFFF) == 0:
            self.emit(f"    add {dst_x}, {src_x}, #{imm >> 12}, lsl #12")
        elif -(4095 << 12) <= imm < 0 and ((-imm) & 0xFFF) == 0:
            self.emit(f"    sub {dst_x}, {src_x}, #{(-imm) >> 12}, lsl #12")
        else:
            self.load_imm64(tmp_x, imm)
            self.emit(f"    add {dst_x}, {src_x}, {tmp_x}")

    def extern_call(self, name, tail):
        """Call a libSystem C function from translated code: remap x86 arg regs
        (rdi,rsi,rdx,rcx,r8,r9 = x1..x6) to AAPCS64 x0..x5."""
        name = name.replace("$INODE64", "")
        for k in range(6):
            self.emit(f"    mov x{k}, x{k + 1}")
        if name == "_open":
            self.emit("    sub sp, sp, #16")
            self.emit("    str x2, [sp]")
            self.emit(f"    bl {name}")
            self.emit("    add sp, sp, #16")
            self.emit("    sxtw x0, w0")
            if tail:
                self.emit_ret()
            return
        if tail:
            self.emit("    ldr x30, [x28], #8")
            self.emit(f"    b {name}")
        else:
            self.emit(f"    bl {name}")

    def emit_ret(self):
        self.emit("    ldr x30, [x28], #8")
        self.emit("    ret")

    def calc_ea(self, op, dst_x="x14", tmp_x="x15"):
        """Compute memory effective address into dst_x.
        Returns (base_x, imm_off) if addressable directly as [base_x, #imm_off] without extra insns,
        else emits address calculation into dst_x and returns (dst_x, 0)."""
        assert op.kind == "mem"
        if op.rip_sym is not None:
            self.load_sym_addr(dst_x, op.rip_sym, op.disp)
            return (dst_x, 0)

        # Fast path: single base reg + small disp (no index)
        if op.base is not None and op.index is None and op.base[1] == 64:
            bx = xr(op.base[0])
            if -256 <= op.disp <= 255:
                return (bx, op.disp)
            if op.disp > 0 and op.disp < 4096 and (op.width in (8, 16, 32, 64)):
                al = op.width // 8
                if (op.disp % al) == 0:
                    return (bx, op.disp)

        # General EA calculation
        has_val = False
        if op.base is not None and op.base[1] == 64 and (op.index is None or op.index[1] == 64):
            base = xr(op.base[0])
            if op.index is None:
                self.add_imm64(dst_x, base, op.disp, tmp_x=tmp_x)
                return (dst_x, 0)
            sh = {1: 0, 2: 1, 4: 2, 8: 3}[op.scale]
            self.emit(f"    add {dst_x}, {base}, {xr(op.index[0])}" + (f", lsl #{sh}" if sh else ""))
            if op.disp != 0:
                self.add_imm64(dst_x, dst_x, op.disp, tmp_x=tmp_x)
            return (dst_x, 0)
        if op.base is not None:
            bidx, bw = op.base
            if bw == 64:
                self.emit(f"    mov {dst_x}, {xr(bidx)}")
            else:
                self.emit(f"    mov w{dst_x[1:]}, {wr(bidx)}")  # zero-extend 32-bit
            has_val = True

        if op.index is not None:
            iidx, iw = op.index
            sh = {1: 0, 2: 1, 4: 2, 8: 3}[op.scale]
            if not has_val:
                if iw == 64:
                    if sh:
                        self.emit(f"    lsl {dst_x}, {xr(iidx)}, #{sh}")
                    else:
                        self.emit(f"    mov {dst_x}, {xr(iidx)}")
                else:
                    self.emit(f"    mov w{dst_x[1:]}, {wr(iidx)}")
                    if sh:
                        self.emit(f"    lsl {dst_x}, {dst_x}, #{sh}")
                has_val = True
            else:
                if iw == 64:
                    if sh:
                        self.emit(f"    add {dst_x}, {dst_x}, {xr(iidx)}, lsl #{sh}")
                    else:
                        self.emit(f"    add {dst_x}, {dst_x}, {xr(iidx)}")
                else:
                    self.emit(f"    add {dst_x}, {dst_x}, {wr(iidx)}, uxtw #{sh}")

        if not has_val:
            self.load_imm64(dst_x, op.disp)
        elif op.disp != 0:
            self.add_imm64(dst_x, dst_x, op.disp, tmp_x=tmp_x)

        return (dst_x, 0)

    def _emit_mem_load(self, dst_idx, width, base_x, off, signed=False):
        off_s = f", #{off}" if off != 0 else ""
        if width == 64:
            self.emit(f"    ldr x{dst_idx}, [{base_x}{off_s}]")
        elif width == 32:
            if signed:
                self.emit(f"    ldrsw x{dst_idx}, [{base_x}{off_s}]")
            else:
                self.emit(f"    ldr w{dst_idx}, [{base_x}{off_s}]")
        elif width == 16:
            op = "ldrsh" if signed else "ldrh"
            self.emit(f"    {op} w{dst_idx}, [{base_x}{off_s}]")
        elif width == 8:
            op = "ldrsb" if signed else "ldrb"
            self.emit(f"    {op} w{dst_idx}, [{base_x}{off_s}]")
        else:
            raise ValueError(f"Unsupported load width {width}")

    def _emit_mem_store(self, src_idx, width, base_x, off):
        off_s = f", #{off}" if off != 0 else ""
        if width == 64:
            self.emit(f"    str x{src_idx}, [{base_x}{off_s}]")
        elif width == 32:
            self.emit(f"    str w{src_idx}, [{base_x}{off_s}]")
        elif width == 16:
            self.emit(f"    strh w{src_idx}, [{base_x}{off_s}]")
        elif width == 8:
            self.emit(f"    strb w{src_idx}, [{base_x}{off_s}]")
        else:
            raise ValueError(f"Unsupported store width {width}")

    def read_op(self, op, width, dst_idx, ea_x="x14", tmp_x="x15"):
        """Load operand `op` of `width` bits into register x{dst_idx}/w{dst_idx}.
        For 8/16-bit values, result is zero-extended in w{dst_idx}.
        Returns the ARM reg index actually holding the value (may be op.idx directly for 32/64-bit reg!)."""
        if op.kind == "reg":
            if width == 64:
                return op.idx
            if width == 32:
                return op.idx
            if width == 16:
                self.emit(f"    uxth w{dst_idx}, w{op.idx}")
                return dst_idx
            if width == 8:
                if op.hi8:
                    self.emit(f"    ubfx w{dst_idx}, w{op.idx}, #8, #8")
                else:
                    self.emit(f"    uxtb w{dst_idx}, w{op.idx}")
                return dst_idx
        elif op.kind == "imm":
            if width == 64:
                self.load_imm64(f"x{dst_idx}", op.val)
            else:
                mask = (1 << width) - 1
                self.load_imm32(f"w{dst_idx}", op.val & mask)
            return dst_idx
        elif op.kind == "symdiff":
            self.load_sym_addr(f"x{dst_idx}", op.b)
            self.load_sym_addr(tmp_x, op.a)
            self.emit(f"    sub x{dst_idx}, x{dst_idx}, {tmp_x}")
            return dst_idx
        elif op.kind == "sym":
            self.load_sym_addr(f"x{dst_idx}", op.name)
            return dst_idx
        elif op.kind == "mem":
            bx, off = self.calc_ea(op, dst_x=ea_x, tmp_x=tmp_x)
            self._emit_mem_load(dst_idx, width, bx, off)
            return dst_idx
        raise ValueError(f"Cannot read operand kind {op.kind}")

    def write_reg_val(self, op, val_idx, width):
        """Write value in x{val_idx}/w{val_idx} into x86 register operand `op`."""
        assert op.kind == "reg"
        if width == 64:
            if op.idx != val_idx:
                self.emit(f"    mov x{op.idx}, x{val_idx}")
        elif width == 32:
            # Writing w-reg zero-extends to 64-bit, matching x86_64!
            self.emit(f"    mov w{op.idx}, w{val_idx}")
        elif width == 16:
            self.emit(f"    bfi x{op.idx}, x{val_idx}, #0, #16")
        elif width == 8:
            if op.hi8:
                self.emit(f"    bfi x{op.idx}, x{val_idx}, #8, #8")
            else:
                self.emit(f"    bfi x{op.idx}, x{val_idx}, #0, #8")

    def infer_width(self, *ops, default=64):
        for op in ops:
            if op is not None and op.width is not None:
                return op.width
        return default

    # ------------------------------------------------------------------
    # Main file translation
    # ------------------------------------------------------------------

    def translate_lines(self, lines):
        # Parse lines into flat list of (kind, content) so we can peek next insn!
        items = []  # ('raw', text) or ('label', lbl) or ('insn', mnem, op_strs, orig_line)
        for line in lines:
            code = strip_comment(line).strip()
            if not code:
                continue
            if code.startswith(".intel_syntax") or code.startswith(".code64"):
                continue
            # Preserve pure assembler directives as-is (except .double/.space/.quad etc. which pass through!)
            stmts = split_semis(code)
            for st in stmts:
                s = st.strip()
                if not s:
                    continue
                # Extract leading labels (both named `.Lfoo:` and numeric `1:`)
                while ":" in s:
                    m = RE_LABEL.match(s)
                    if not m:
                        break
                    lbl = m.group(1)
                    rest = m.group(2).strip()
                    items.append(("label", lbl))
                    s = rest
                if not s:
                    continue
                if s.startswith("."):
                    items.append(("dir", s))
                    continue
                # Split mnemonic and operands (handle `rep`/`repe`/`repne`/`lock` prefixes)
                toks = s.split(None, 1)
                mnem = toks[0].lower()
                rest = toks[1].strip() if len(toks) > 1 else ""
                if mnem in ("rep", "repe", "repz", "repne", "repnz", "lock"):
                    toks2 = rest.split(None, 1)
                    mnem = mnem + " " + toks2[0].lower()
                    rest = toks2[1].strip() if len(toks2) > 1 else ""
                op_strs = split_args(rest) if rest else []
                items.append(("insn", mnem, op_strs, s))

        # Translate each item with lookahead
        n = len(items)
        self.find_entries(items)
        last_flag_src = None  # 'adds' if previous flag-setter was `add`/`inc`, else None
        i = 0
        in_text = True
        data_run = False
        while i < n:
            it = items[i]
            if it[0] == "dir":
                dl = it[1].split()[0].lower()
                if dl in (".section", ".text"):
                    # An extracted x86 template can switch to rodata between
                    # inline bytes and the next host instruction. Returning
                    # to text resumes at the old, possibly unaligned offset.
                    in_text = ("__text" in it[1]) or dl == ".text" or it[1].split()[1].startswith(".text")
                elif dl in (".byte", ".word", ".long", ".quad", ".ascii", ".asciz", ".space", ".fill", ".zero", ".double") and in_text:
                    data_run = True
            elif in_text and data_run and (it[0] == "insn" or (it[0] == "label" and not re.match(r"^\d+$", it[1]))):
                self.emit("    .p2align 2")
                data_run = False
            if it[0] == "label" and it[1] == "_main" and self.host_os == "darwin":
                # dyld: x0=argc x1=argv x2=envp. Software stack x28 = initial sp; real sp moves 4 MiB down.
                self.emit("_main:")
                self.emit("    mov x28, sp")
                self.emit("    sub sp, sp, #0x400000")
                self.emit("    mov x3, x2")
                self.emit("    mov x2, x1")
                self.emit("    mov w1, w0")
                self.emit("    mov x29, #0")
                self.emit("    b luma_entry")
                i += 1
                while i < n and not (items[i][0] == "insn" and items[i][1] == "jmp"):
                    i += 1
                i += 1
                continue
            if it[0] == "label" and i in self.entry_at:
                lbl = it[1]
                last = next((l.strip() for l in reversed(self.out) if l.strip() and not l.strip().startswith((".global", ".globl", ".p2align", ".align", ".equ"))), "ret")
                falls = not (last == "ret" or last.startswith(("b ", "br ")) or (last.startswith(".") and not last.endswith(":")))
                if falls:
                    self.emit(f"    b {self.body_label(lbl)}")
                self.emit(f"{lbl}:")
                self.emit("    str x30, [x28, #-8]!")
                if falls or lbl in self.jumped:
                    self.emit(f"{self.body_label(lbl)}:")
                last_flag_src = None
                i += 1
                continue
            if it[0] == "label":
                self.emit(f"{it[1]}:")
                # Labels can be jumped to from anywhere -> reset `adds` special-case
                last_flag_src = None
                i += 1
                continue
            if it[0] == "dir" and it[1].startswith((".set", ".equ")):
                m = re.match(r"^\.(?:set|equ)\s+(\.?[A-Za-z_][A-Za-z0-9_]*)\s*,\s*(.+)$", it[1])
                if m:
                    v = eval_with_labels(m.group(2), self.consts, self.blob_label_pos)
                    if v is None:
                        v = eval_const_expr(m.group(2), self.consts)
                    if v is not None and abs(v) < 10**7:
                        self.consts[m.group(1)] = v
                        self.emit(f".equ {m.group(1)}, {v}")
                        i += 1
                        continue
            if it[0] == "dir":
                d = it[1]
                # Rewrite `.section` if needed? Already expanded by Preprocessor!
                # Handle `.quad sym2 - sym1` if both in blob_label_pos? Standard assembler handles .quad!
                self.emit(f"    {d}")
                i += 1
                continue

            _, mnem, op_strs, orig = it
            # Peek next instruction (ignoring nothing — stop at labels/dirs)
            next_mnem = None
            if i + 1 < n and items[i + 1][0] == "insn":
                next_mnem = items[i + 1][1]

            # These clear the carry flag on x86-64, but not on ARM64.
            if mnem in ("test", "and", "or", "xor") and next_mnem in CARRY_READERS:
                raise ValueError(f"cannot translate the carry flag of `{orig}` for `{next_mnem}`")
            last_flag_src = self.translate_insn(mnem, op_strs, orig, next_mnem, last_flag_src)
            i += 1

        self.out = self.peephole_arm64(self.out)
        return "\n".join(self.out) + "\n"

    @staticmethod
    def body_label(name):
        return ".Lbody$" + name.lstrip(".")

    def find_entries(self, items):
        """Find the labels that can be called: call targets, exported functions and functions whose address is taken."""
        called, taken, exported = set(), set(), set()
        self.jumped, self.defined = set(), set()
        for it in items:
            if it[0] == "label":
                self.defined.add(it[1])
            elif it[0] == "dir" and it[1].startswith((".global", ".globl")):
                exported.update(re.split(r"[\s,]+", it[1].split(None, 1)[1]))
            elif it[0] == "insn" and it[2]:
                mnem, arg = it[1], it[2][0].strip()
                if mnem == "call":
                    called.add(arg)
                elif mnem[0] == "j":
                    self.jumped.add(arg)
                elif mnem == "lea":
                    m = re.match(r"^\[\s*rip\s*\+\s*([A-Za-z_.$][\w.$]*)\s*\]$", it[2][1].strip())
                    if m:
                        taken.add(m.group(1))
        # The program starts at these; nothing calls them.
        entries = (called | taken | exported) - {"_start", "_main", "luma_entry"}
        self.entries, self.entry_at = set(), set()
        in_text, after = True, None
        following = [None] * len(items)
        for k in range(len(items) - 1, -1, -1):
            following[k] = after
            if items[k][0] == "insn" or (items[k][0] == "dir" and re.match(r"^\.(byte|2byte|word|hword|short|4byte|8byte|long|int|quad|octa|ascii|asciz|string|space|fill|zero|skip|double|float|incbin|section|text)\b", items[k][1])):
                after = items[k][0]
        for k, it in enumerate(items):
            if it[0] == "dir":
                head = it[1].split()
                if head[0] in (".section", ".text"):
                    in_text = "__text" in it[1] or head[0] == ".text" or head[1].startswith(".text")
            elif it[0] == "label" and in_text and it[1] in entries:
                if following[k] == "insn":
                    self.entries.add(it[1])
                    self.entry_at.add(k)
                elif it[1] in exported:
                    raise SystemExit(f"exported '{it[1]}' is data in the code section")
        for name in called:
            if re.match(r"^\d+[bf]$", name) or (name in self.defined and name not in self.entries):
                raise SystemExit(f"call to '{name}', which is not a function")

    def jump_to(self, name):
        """-> (label, True when the return address has to be taken off the stack first)"""
        if name in self.entries:
            return self.body_label(name), False
        return name, not (name in self.defined or name in ("luma_entry",) or re.match(r"^\d+[bf]$", name))

    def peephole_arm64(self, out_lines):
        # 100% semantics-preserving ARM64 peephole passes on translated .text sections:
        #   1) Elide redundant `ldr x30, [x28], #8` ... `str x30, [x28, #-8]!` before `bl`/`blr`
        #   2) Pair consecutive stack pushes/pops into `stp`/`ldp`
        #   3) Fold `adrp xR, sym@PAGE ; add xR, xR, sym@PAGEOFF ; ldr/str ..., [xR]` when xR is dead
        re_push = re.compile(r"^str (x\d+), \[x28, #-8\]!$")
        re_pop  = re.compile(r"^ldr (x\d+), \[x28\], #8$")
        re_adrp_darwin = re.compile(r"^adrp (x(?:12|14|15|16|17)), (\S+)@PAGE$")
        re_adrp_linux  = re.compile(r"^adrp (x(?:12|14|15|16|17)), (\S+)$")
        re_mem_base    = re.compile(r"^(ldr|str|ldrb|strb|ldrh|strh|ldrsw|ldrsh|ldrsb)\s+(\S+),\s*\[(x\d+)\]$")
        re_branch_ctrl = re.compile(r"^(b|b\.\w+|bl|blr|br|cbz|cbnz|tbz|tbnz|ret|svc|brk)\b")
        re_reg_ref     = re.compile(r"\b[xw](?:28|30)\b|\bsp\b")

        def is_text_dir(s):
            if not s.startswith("."):
                return None
            sl = s.lower()
            if sl.startswith(".text"):
                return True
            if sl.startswith(".section"):
                return ("__text" in sl) or (".text" in sl)
            return None

        def is_non_text_dir(s):
            if not s.startswith("."):
                return False
            sl = s.lower()
            if sl.startswith((".rodata", ".data", ".bss")):
                return True
            if sl.startswith(".section"):
                return not (("__text" in sl) or (".text" in sl))
            return False

        # Pass 1: Back-to-back LR spill/reload elision
        n = len(out_lines)
        keep = [True] * n
        in_text = False
        i = 0
        while i < n:
            s = out_lines[i].strip()
            td = is_text_dir(s)
            if td is True:
                in_text = True
            elif is_non_text_dir(s):
                in_text = False
            if in_text and s == "ldr x30, [x28], #8":
                j = i + 1
                found = -1
                limit = min(n - 1, i + 32)
                while j < limit:
                    t = out_lines[j].strip()
                    if t == "str x30, [x28, #-8]!":
                        nxt = out_lines[j + 1].strip() if j + 1 < n else ""
                        if nxt.startswith("bl ") or nxt.startswith("blr "):
                            found = j
                        break
                    if (not t or t.endswith(":") or t.startswith(".")
                            or re_branch_ctrl.match(t) or re_reg_ref.search(t)):
                        break
                    j += 1
                if found >= 0:
                    keep[i] = False
                    keep[found] = False
                    i = found + 1
                    continue
            i += 1
        lines = [out_lines[k] for k in range(n) if keep[k]]

        # Pass 2: Pair consecutive push (`str`) and pop (`ldr`) into `stp` / `ldp`
        n = len(lines)
        res = []
        in_text = False
        i = 0
        while i < n:
            s = lines[i].strip()
            td = is_text_dir(s)
            if td is True:
                in_text = True
            elif is_non_text_dir(s):
                in_text = False
            if in_text and i + 1 < n:
                s2 = lines[i + 1].strip()
                m1 = re_push.match(s)
                if m1:
                    m2 = re_push.match(s2)
                    if m2 and m1.group(1) != "x28" and m2.group(1) != "x28":
                        res.append(f"    stp {m2.group(1)}, {m1.group(1)}, [x28, #-16]!")
                        i += 2
                        continue
                m1 = re_pop.match(s)
                if m1:
                    m2 = re_pop.match(s2)
                    if (m2 and m1.group(1) != m2.group(1)
                            and m1.group(1) != "x28" and m2.group(1) != "x28"):
                        res.append(f"    ldp {m1.group(1)}, {m2.group(1)}, [x28], #16")
                        i += 2
                        continue
            res.append(lines[i])
            i += 1
        lines = res

        # Pass 3: Fold `adrp xR, sym@PAGE ; add xR, xR, sym@PAGEOFF ; ldr/str dst, [xR]`
        # Only fold when xR is dead after the memory op (not read before next write/branch/label).
        # For Darwin Mach-O PAGEOFF12, only fold byte ops or aligned symbols (skip .L* rodata strings
        # or unaligned symbols for multi-byte loads/stores; linker validates alignment too).
        n = len(lines)
        res = []
        in_text = False
        i = 0
        while i < n:
            s = lines[i].strip()
            td = is_text_dir(s)
            if td is True:
                in_text = True
            elif is_non_text_dir(s):
                in_text = False
            if in_text and i + 2 < n:
                s1 = lines[i + 1].strip()
                s2 = lines[i + 2].strip()
                m_a = re_adrp_darwin.match(s) if self.host_os == "darwin" else re_adrp_linux.match(s)
                if m_a:
                    reg, sym = m_a.group(1), m_a.group(2)
                    exp_add = (f"add {reg}, {reg}, {sym}@PAGEOFF" if self.host_os == "darwin"
                               else f"add {reg}, {reg}, :lo12:{sym}")
                    if s1 == exp_add:
                        m_m = re_mem_base.match(s2)
                        if m_m and m_m.group(3) == reg:
                            op, dst = m_m.group(1), m_m.group(2)
                            # Verify `reg` is not read by following insns before overwrite/block end
                            reg_num = reg[1:]
                            re_use = re.compile(rf"\b[xw]{reg_num}\b")
                            dead = (dst == reg or dst == f"w{reg_num}")
                            if not dead:
                                dead = True
                                for k in range(i + 3, min(n, i + 12)):
                                    tk = lines[k].strip()
                                    if not tk or tk.endswith(":") or tk.startswith(".") or re_branch_ctrl.match(tk):
                                        break
                                    if re_use.search(tk):
                                        # Check if it's purely overwriting reg (e.g. adrp/mov/ldr dst=reg without reading reg)
                                        parts = tk.split(None, 1)
                                        if len(parts) == 2:
                                            ops_k = parts[1].split(",", 1)
                                            lhs = ops_k[0].strip()
                                            rhs = ops_k[1] if len(ops_k) > 1 else ""
                                            if (lhs in (reg, f"w{reg_num}")
                                                    and not parts[0].startswith(("str", "st"))
                                                    and not re_use.search(rhs)):
                                                break
                                        dead = False
                                        break
                            # Multi-byte PAGEOFF12 requires symbol alignment >= access size;
                            # skip `.L*` local labels and non-aligned byte tables for non-byte accesses.
                            is_byte_op = op in ("ldrb", "strb", "ldrsb")
                            align_safe = is_byte_op or (not sym.startswith(".L") and not sym.endswith("_str"))
                            if dead and align_safe:
                                off_tok = f"{sym}@PAGEOFF" if self.host_os == "darwin" else f":lo12:{sym}"
                                res.append(lines[i])
                                res.append(f"    {op} {dst}, [{reg}, {off_tok}]")
                                i += 3
                                continue
            res.append(lines[i])
            i += 1
        return res

    def _cond(self, cc, last_flag_src):
        if last_flag_src == "adds" and cc in COND_MAP_ADDS:
            return COND_MAP_ADDS[cc]
        return COND_MAP[cc]

    def _is_flag_reader(self, mnem):
        if not mnem:
            return False
        if mnem.startswith("j") and mnem not in ("jmp", "jrcxz", "jecxz"):
            return True
        if mnem.startswith("set") or mnem.startswith("cmov"):
            return True
        if mnem in ("adc", "sbb", "ret"):
            return True
        return False

    def translate_insn(self, mnem, op_strs, orig, next_mnem, last_flag_src):
        ops = [parse_operand(o, self.consts, self.blob_label_pos) for o in op_strs]

        # --- NOP / CLD / PAUSE / MFENCE ---
        if mnem in ("nop", "cld", "pause"):
            return last_flag_src
        if mnem == "mfence":
            self.emit("    dmb ish")
            return last_flag_src
        if mnem == "ud2":
            self.emit("    brk #1")
            return last_flag_src

        # --- STC / CLC (canonical C = ~x86_CF) ---
        if mnem == "stc":
            self.emit("    mov x16, #1")
            self.emit("    cmp xzr, x16")  # C = 0 -> x86_CF = 1
            return None
        if mnem == "clc":
            self.emit("    cmp xzr, xzr")  # C = 1 -> x86_CF = 0
            return None

        # --- PUSH / POP / LEAVE ---
        if mnem == "push":
            op = ops[0]
            r = self.read_op(op, 64, 9)
            self.emit(f"    str x{r}, [x28, #-8]!")
            return last_flag_src

        if mnem == "pop":
            op = ops[0]
            if op.kind == "reg":
                self.emit(f"    ldr x{op.idx}, [x28], #8")
            else:
                self.emit("    ldr x9, [x28], #8")
                bx, off = self.calc_ea(op, dst_x="x14", tmp_x="x15")
                self._emit_mem_store(9, 64, bx, off)
            return last_flag_src

        if mnem == "leave":
            self.emit("    mov x28, x29")
            self.emit("    ldr x29, [x28], #8")
            return last_flag_src

        # --- CALL / RET / JMP ---
        if mnem == "call" and ops[0].kind == "sym" and ops[0].name.startswith("_") and self.host_os == "darwin" and not ops[0].name.startswith("_main"):
            self.extern_call(ops[0].name, tail=False)
            return None
        if mnem == "jmp" and ops[0].kind == "sym" and ops[0].name.startswith("_") and self.host_os == "darwin":
            self.extern_call(ops[0].name, tail=True)
            return None
        if mnem == "call":
            op = ops[0]
            if op.kind == "sym":
                self.emit(f"    bl {op.name}")
            else:
                r = self.read_op(op, 64, 16)
                if r != 16:
                    self.emit(f"    mov x16, x{r}")
                self.emit("    blr x16")
            return None

        if mnem == "ret":
            self.emit("    ldr x30, [x28], #8")
            if ops:
                self.add_imm64("x28", "x28", ops[0].val)
            self.emit("    ret")
            return last_flag_src

        if mnem == "jmp":
            op = ops[0]
            if op.kind == "sym":
                name, leave = self.jump_to(op.name)
                if leave:
                    self.emit("    ldr x30, [x28], #8")
                self.emit(f"    b {name}")
            else:
                r = self.read_op(op, 64, 16)
                self.emit(f"    br x{r}")
            return last_flag_src

        if mnem in ("jrcxz", "jecxz"):
            reg = "x4" if mnem == "jrcxz" else "w4"
            name, leave = self.jump_to(ops[0].name)
            if leave:
                raise SystemExit(f"{mnem} to another file: {name}")
            self.emit(f"    cbz {reg}, {name}")
            return last_flag_src

        # --- Conditional branches jcc ---
        if mnem.startswith("j") and mnem[1:] in COND_MAP:
            cc = self._cond(mnem[1:], last_flag_src)
            nm, leave = self.jump_to(ops[0].name)
            if nm.startswith(".L") or re.match(r"^\d+[bf]$", nm):
                self.emit(f"    b.{cc} {nm}")
            else:
                inv = {"eq":"ne","ne":"eq","lt":"ge","ge":"lt","le":"gt","gt":"le","lo":"hs","hs":"lo","hi":"ls","ls":"hi","mi":"pl","pl":"mi","vs":"vc","vc":"vs"}[cc]
                cid = getattr(self, "_cj_id", 0) + 1
                self._cj_id = cid
                lbl = f".Lx2a_cj_{cid}"
                self.emit(f"    b.{inv} {lbl}")
                if leave:
                    self.emit("    ldr x30, [x28], #8")
                self.emit(f"    b {nm}")
                self.emit(f"{lbl}:")
            return last_flag_src

        # --- SETcc ---
        if mnem.startswith("set") and mnem[3:] in COND_MAP:
            cc = self._cond(mnem[3:], last_flag_src)
            dst = ops[0]
            self.emit(f"    cset w9, {cc}")
            if dst.kind == "reg":
                self.write_reg_val(dst, 9, 8)
            else:
                bx, off = self.calc_ea(dst)
                self._emit_mem_store(9, 8, bx, off)
            return last_flag_src

        # --- CMOVcc ---
        if mnem.startswith("cmov") and mnem[4:] in COND_MAP:
            cc = self._cond(mnem[4:], last_flag_src)
            dst, src = ops[0], ops[1]
            w = self.infer_width(dst, src)
            sr = self.read_op(src, w, 9)
            if w == 64:
                self.emit(f"    csel x{dst.idx}, x{sr}, x{dst.idx}, {cc}")
            elif w == 32:
                self.emit(f"    csel w{dst.idx}, w{sr}, w{dst.idx}, {cc}")
            elif w == 16:
                self.emit(f"    uxth w10, w{dst.idx}")
                self.emit(f"    csel w9, w{sr}, w10, {cc}")
                self.write_reg_val(dst, 9, 16)
            return last_flag_src

        # --- MOV / MOVABS ---
        if mnem in ("mov", "movabs"):
            dst, src = ops[0], ops[1]
            w = self.infer_width(dst, src)
            if dst.kind == "reg":
                if src.kind == "mem":
                    bx, off = self.calc_ea(src)
                    if w in (32, 64):
                        self._emit_mem_load(dst.idx, w, bx, off)
                    else:
                        self._emit_mem_load(9, w, bx, off)
                        self.write_reg_val(dst, 9, w)
                elif src.kind == "imm" and w in (32, 64):
                    if w == 64:
                        self.load_imm64(f"x{dst.idx}", src.val)
                    else:
                        self.load_imm32(f"w{dst.idx}", src.val)
                else:
                    sr = self.read_op(src, w, 9)
                    self.write_reg_val(dst, sr, w)
            else:
                sr = self.read_op(src, w, 9, ea_x="x12", tmp_x="x13")
                bx, off = self.calc_ea(dst, dst_x="x14", tmp_x="x15")
                self._emit_mem_store(sr, w, bx, off)
            return last_flag_src

        # --- MOVZX / MOVSX / MOVSXD ---
        if mnem in ("movzx", "movsx", "movsxd"):
            dst, src = ops[0], ops[1]
            dw = dst.width
            sw = src.width
            signed = (mnem != "movzx")
            if sw is None:
                sw = 32 if mnem == "movsxd" else 8
            if src.kind == "mem":
                bx, off = self.calc_ea(src)
                if signed:
                    if sw == 8:
                        self.emit(f"    ldrsb {'x' if dw==64 else 'w'}{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
                    elif sw == 16:
                        self.emit(f"    ldrsh {'x' if dw==64 else 'w'}{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
                    elif sw == 32:
                        self.emit(f"    ldrsw x{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
                else:
                    # ldrb / ldrh into w-reg zero-extends all 64 bits!
                    self._emit_mem_load(dst.idx, sw, bx, off, signed=False)
            else:
                sr = self.read_op(src, sw, 9)
                if signed:
                    if sw == 8:
                        self.emit(f"    sxtb {'x' if dw==64 else 'w'}{dst.idx}, w{sr}")
                    elif sw == 16:
                        self.emit(f"    sxth {'x' if dw==64 else 'w'}{dst.idx}, w{sr}")
                    elif sw == 32:
                        self.emit(f"    sxtw x{dst.idx}, w{sr}")
                else:
                    if dw == 16:
                        self.write_reg_val(dst, sr, 16)
                    else:
                        # sr is already zero-extended in w{sr}
                        if dst.idx != sr or sw >= 32:
                            self.emit(f"    mov w{dst.idx}, w{sr}")
            return last_flag_src

        # --- LEA ---
        if mnem == "lea":
            dst, src = ops[0], ops[1]
            dw = dst.width
            # Compute in the destination itself unless a later step still needs its old value.
            used = [x[0] for x in (src.base, src.index) if x is not None]
            one_step = src.base is not None and src.base[1] == 64 and (src.index is None or src.index[1] == 64)
            target = f"x{dst.idx}" if dw == 64 and (one_step or dst.idx not in used) else "x9"
            bx, off = self.calc_ea(src, dst_x=target, tmp_x="x15")
            if off != 0:
                self.add_imm64(target, bx, off, tmp_x="x15")
                bx = target
            if dw == 64:
                if bx != f"x{dst.idx}":
                    self.emit(f"    mov x{dst.idx}, {bx}")
            elif dw == 32:
                self.emit(f"    mov w{dst.idx}, w{bx[1:]}")
            else:
                self.write_reg_val(dst, int(bx[1:]), dw)
            return last_flag_src

        # --- XCHG ---
        if mnem == "xchg":
            a, b = ops[0], ops[1]
            w = self.infer_width(a, b)
            if a.kind == "reg" and b.kind == "reg" and w == 64:
                self.emit(f"    mov x9, x{a.idx}")
                self.emit(f"    mov x{a.idx}, x{b.idx}")
                self.emit(f"    mov x{b.idx}, x9")
            else:
                ra = self.read_op(a, w, 9, ea_x="x12")
                self.emit(f"    mov x11, x{ra}")
                rb = self.read_op(b, w, 10, ea_x="x14")
                if a.kind == "reg":
                    self.write_reg_val(a, rb, w)
                else:
                    bx, off = self.calc_ea(a, dst_x="x12")
                    self._emit_mem_store(rb, w, bx, off)
                if b.kind == "reg":
                    self.write_reg_val(b, 11, w)
                else:
                    bx, off = self.calc_ea(b, dst_x="x14")
                    self._emit_mem_store(11, w, bx, off)
            return last_flag_src

        # --- CMP ---
        if mnem == "cmp":
            a, b = ops[0], ops[1]
            w = self.infer_width(a, b)
            ra = self.read_op(a, w, 9, ea_x="x12", tmp_x="x13")
            if w in (32, 64) and b.kind == "imm" and 0 <= b.val < 4096:
                reg = f"x{ra}" if w == 64 else f"w{ra}"
                self.emit(f"    cmp {reg}, #{b.val}")
                return None
            if w in (32, 64) and b.kind == "imm" and -4095 <= b.val < 0:
                reg = f"x{ra}" if w == 64 else f"w{ra}"
                self.emit(f"    cmn {reg}, #{-b.val}")
                return None
            rb = self.read_op(b, w, 10, ea_x="x14", tmp_x="x15")
            if w == 64:
                self.emit(f"    cmp x{ra}, x{rb}")
            elif w == 32:
                self.emit(f"    cmp w{ra}, w{rb}")
            elif w == 16:
                self.emit(f"    lsl w9, w{ra}, #16")
                self.emit(f"    lsl w10, w{rb}, #16")
                self.emit("    cmp w9, w10")
            elif w == 8:
                self.emit(f"    lsl w9, w{ra}, #24")
                self.emit(f"    lsl w10, w{rb}, #24")
                self.emit("    cmp w9, w10")
            return None

        # --- TEST (sets N, Z, V=0, C=1(x86_CF=0) via `cmp tmp, #0`!) ---
        if mnem == "test":
            a, b = ops[0], ops[1]
            w = self.infer_width(a, b)
            if a.kind == "reg" and b.kind == "reg" and a.name == b.name:
                if w == 64:
                    self.emit(f"    cmp x{a.idx}, #0")
                elif w == 32:
                    self.emit(f"    cmp w{a.idx}, #0")
                elif w == 16:
                    self.emit(f"    lsl w9, w{a.idx}, #16")
                    self.emit("    cmp w9, #0")
                elif w == 8:
                    ra = self.read_op(a, 8, 9)
                    self.emit(f"    lsl w9, w{ra}, #24")
                    self.emit("    cmp w9, #0")
                return None
            ra = self.read_op(a, w, 9, ea_x="x12", tmp_x="x13")
            rb = self.read_op(b, w, 10, ea_x="x14", tmp_x="x15")
            if w == 64:
                self.emit(f"    and x9, x{ra}, x{rb}")
                self.emit("    cmp x9, #0")
            elif w == 32:
                self.emit(f"    and w9, w{ra}, w{rb}")
                self.emit("    cmp w9, #0")
            elif w == 16:
                self.emit(f"    and w9, w{ra}, w{rb}")
                self.emit("    lsl w9, w9, #16")
                self.emit("    cmp w9, #0")
            elif w == 8:
                self.emit(f"    and w9, w{ra}, w{rb}")
                self.emit("    lsl w9, w9, #24")
                self.emit("    cmp w9, #0")
            return None

        # --- ADD / SUB / AND / OR / XOR ---
        if mnem in ("add", "sub", "and", "or", "xor"):
            dst, src = ops[0], ops[1]
            w = self.infer_width(dst, src)
            # Fast zeroing idiom: `xor eax, eax` / `xor rax, rax`
            if mnem == "xor" and dst.kind == "reg" and src.kind == "reg" and dst.name == src.name and w in (32, 64):
                self.emit(f"    mov x{dst.idx}, #0")
                if self._is_flag_reader(next_mnem):
                    self.emit("    cmp xzr, xzr")
                return None

            need_flags = self._is_flag_reader(next_mnem)
            # Compute destination EA once if memory
            mem_bx, mem_off = (None, 0)
            if dst.kind == "mem":
                mem_bx, mem_off = self.calc_ea(dst, dst_x="x14", tmp_x="x15")
                self._emit_mem_load(9, w, mem_bx, mem_off)
                ra = 9
            else:
                ra = self.read_op(dst, w, 9)

            # Fast immediate add/sub for 32/64-bit
            if mnem in ("add", "sub") and w in (32, 64) and src.kind == "imm" and 0 <= src.val < 4096:
                p = "x" if w == 64 else "w"
                op_arm = (mnem + "s") if need_flags else mnem
                out_idx = dst.idx if dst.kind == "reg" else 9
                self.emit(f"    {op_arm} {p}{out_idx}, {p}{ra}, #{src.val}")
                if dst.kind == "mem":
                    self._emit_mem_store(9, w, mem_bx, mem_off)
                return ("adds" if (mnem == "add" and need_flags) else last_flag_src if not need_flags else None)

            rb = self.read_op(src, w, 10, ea_x="x12", tmp_x="x13")
            out_idx = dst.idx if (dst.kind == "reg" and w in (32, 64)) else 9

            if w in (32, 64):
                p = "x" if w == 64 else "w"
                if mnem == "add":
                    self.emit(f"    {'adds' if need_flags else 'add'} {p}{out_idx}, {p}{ra}, {p}{rb}")
                    new_fl = "adds" if need_flags else last_flag_src
                elif mnem == "sub":
                    self.emit(f"    {'subs' if need_flags else 'sub'} {p}{out_idx}, {p}{ra}, {p}{rb}")
                    new_fl = None if need_flags else last_flag_src
                else:
                    arm_op = {"and": "and", "or": "orr", "xor": "eor"}[mnem]
                    self.emit(f"    {arm_op} {p}{out_idx}, {p}{ra}, {p}{rb}")
                    if need_flags:
                        self.emit(f"    cmp {p}{out_idx}, #0")
                    new_fl = None if need_flags else last_flag_src
                if dst.kind == "mem":
                    self._emit_mem_store(9, w, mem_bx, mem_off)
                return new_fl
            else:
                sh = 24 if w == 8 else 16
                if mnem in ("add", "sub"):
                    self.emit(f"    lsl w9, w{ra}, #{sh}")
                    self.emit(f"    lsl w10, w{rb}, #{sh}")
                    op_arm = (mnem + "s") if need_flags else mnem
                    self.emit(f"    {op_arm} w9, w9, w10")
                    self.emit(f"    lsr w9, w9, #{sh}")
                    new_fl = ("adds" if mnem == "add" else None) if need_flags else last_flag_src
                else:
                    arm_op = {"and": "and", "or": "orr", "xor": "eor"}[mnem]
                    self.emit(f"    {arm_op} w9, w{ra}, w{rb}")
                    if need_flags:
                        self.emit(f"    lsl w10, w9, #{sh}")
                        self.emit("    cmp w10, #0")
                    new_fl = None if need_flags else last_flag_src
                if dst.kind == "reg":
                    self.write_reg_val(dst, 9, w)
                else:
                    self._emit_mem_store(9, w, mem_bx, mem_off)
                return new_fl

        # --- INC / DEC ---
        # Note: x86 inc/dec preserve CF! Using add/sub without 's' when next doesn't read Z/S/O
        # preserves ALL flags including CF!
        if mnem in ("inc", "dec"):
            dst = ops[0]
            w = self.infer_width(dst)
            need_flags = self._is_flag_reader(next_mnem) and next_mnem not in ("ret", "adc", "sbb")
            arm_op = ("adds" if mnem == "inc" else "subs") if need_flags else ("add" if mnem == "inc" else "sub")
            if dst.kind == "reg" and w in (32, 64):
                p = "x" if w == 64 else "w"
                self.emit(f"    {arm_op} {p}{dst.idx}, {p}{dst.idx}, #1")
            elif dst.kind == "mem":
                bx, off = self.calc_ea(dst)
                self._emit_mem_load(9, w, bx, off)
                if w in (32, 64):
                    p = "x" if w == 64 else "w"
                    self.emit(f"    {arm_op} {p}9, {p}9, #1")
                else:
                    sh = 24 if w == 8 else 16
                    self.emit(f"    lsl w9, w9, #{sh}")
                    self.emit(f"    mov w10, #{1 << sh}")
                    self.emit(f"    {arm_op} w9, w9, w10")
                    self.emit(f"    lsr w9, w9, #{sh}")
                self._emit_mem_store(9, w, bx, off)
            else:
                ra = self.read_op(dst, w, 9)
                sh = 24 if w == 8 else 16
                self.emit(f"    lsl w9, w{ra}, #{sh}")
                self.emit(f"    mov w10, #{1 << sh}")
                self.emit(f"    {arm_op} w9, w9, w10")
                self.emit(f"    lsr w9, w9, #{sh}")
                self.write_reg_val(dst, 9, w)
            return ("adds" if (mnem == "inc" and need_flags) else last_flag_src if not need_flags else None)

        # --- NEG / NOT ---
        if mnem == "neg":
            dst = ops[0]
            w = self.infer_width(dst)
            need_flags = self._is_flag_reader(next_mnem)
            arm_op = "negs" if need_flags else "neg"
            if dst.kind == "reg" and w in (32, 64):
                p = "x" if w == 64 else "w"
                self.emit(f"    {arm_op} {p}{dst.idx}, {p}{dst.idx}")
            elif dst.kind == "mem":
                bx, off = self.calc_ea(dst)
                self._emit_mem_load(9, w, bx, off)
                p = "x" if w == 64 else "w"
                self.emit(f"    {arm_op} {p}9, {p}9")
                self._emit_mem_store(9, w, bx, off)
            else:
                ra = self.read_op(dst, w, 9)
                self.emit(f"    {arm_op} w9, w{ra}")
                self.write_reg_val(dst, 9, w)
            return None if need_flags else last_flag_src

        if mnem == "not":
            dst = ops[0]
            w = self.infer_width(dst)
            if dst.kind == "reg" and w in (32, 64):
                p = "x" if w == 64 else "w"
                self.emit(f"    mvn {p}{dst.idx}, {p}{dst.idx}")
            elif dst.kind == "mem":
                bx, off = self.calc_ea(dst)
                self._emit_mem_load(9, w, bx, off)
                p = "x" if w == 64 else "w"
                self.emit(f"    mvn {p}9, {p}9")
                self._emit_mem_store(9, w, bx, off)
            else:
                ra = self.read_op(dst, w, 9)
                self.emit(f"    mvn w9, w{ra}")
                self.write_reg_val(dst, 9, w)
            return last_flag_src

        # --- SHL / SHR / SAR / ROR / ROL ---
        if mnem in ("shl", "sal", "shr", "sar", "ror", "rol"):
            dst = ops[0]
            cnt = ops[1] if len(ops) > 1 else Operand("imm", val=1)
            w = self.infer_width(dst)
            need_flags = self._is_flag_reader(next_mnem)
            arm_op = {"shl": "lsl", "sal": "lsl", "shr": "lsr", "sar": "asr", "ror": "ror", "rol": "rol"}[mnem]

            mem_bx, mem_off = (None, 0)
            if dst.kind == "mem":
                mem_bx, mem_off = self.calc_ea(dst, dst_x="x14", tmp_x="x15")
                self._emit_mem_load(9, w, mem_bx, mem_off)
                ra = 9
            else:
                ra = self.read_op(dst, w, 9)
            out_idx = dst.idx if (dst.kind == "reg" and w in (32, 64)) else 9

            # jc and jnc read the last bit shifted out. cmp xzr, bit sets the ARM carry to its inverse,
            # as a subtraction would.
            carry = next_mnem in CARRY_READERS
            if carry:
                if next_mnem not in ("jc", "jnc", "jb", "jae") or dst.kind != "reg" or w < 32 or cnt.kind != "imm" or arm_op in ("ror", "rol") or not 0 < cnt.val < w:
                    raise ValueError(f"cannot translate the carry flag of `{orig}` for `{next_mnem}`")
                bit = w - cnt.val if arm_op == "lsl" else cnt.val - 1
                self.emit(f"    ubfx x15, x{ra}, #{bit}, #1")
                need_flags = False

            if w in (32, 64):
                p = "x" if w == 64 else "w"
                if cnt.kind == "imm":
                    c = cnt.val & (w - 1)
                    if arm_op == "rol":
                        c = (w - c) & (w - 1)
                        arm_op = "ror"
                    if c == 0:
                        if out_idx != ra:
                            self.emit(f"    mov {p}{out_idx}, {p}{ra}")
                    else:
                        self.emit(f"    {arm_op} {p}{out_idx}, {p}{ra}, #{c}")
                else:
                    # Shift count in cl (x4/w4)
                    if arm_op == "rol":
                        self.emit(f"    neg {p}10, {p}4")
                        self.emit(f"    ror {p}{out_idx}, {p}{ra}, {p}10")
                    else:
                        self.emit(f"    {arm_op} {p}{out_idx}, {p}{ra}, {p}4")
                if need_flags:
                    self.emit(f"    cmp {p}{out_idx}, #0")
                if dst.kind == "mem":
                    self._emit_mem_store(9, w, mem_bx, mem_off)
            else:
                # 8/16-bit shift
                if arm_op == "asr":
                    self.emit(f"    {'sxtb' if w==8 else 'sxth'} w9, w{ra}")
                    ra = 9
                if cnt.kind == "imm":
                    c = cnt.val & 31
                    if arm_op == "rol":
                        c = (w - (c % w)) % w
                        self.emit(f"    lsr w10, w{ra}, #{c}")
                        self.emit(f"    lsl w11, w{ra}, #{w - c}")
                        self.emit("    orr w9, w10, w11")
                    elif arm_op == "ror":
                        c = c % w
                        self.emit(f"    lsr w10, w{ra}, #{c}")
                        self.emit(f"    lsl w11, w{ra}, #{w - c}")
                        self.emit("    orr w9, w10, w11")
                    else:
                        self.emit(f"    {arm_op} w9, w{ra}, #{c}")
                else:
                    self.emit("    and w10, w4, #31")
                    self.emit(f"    {arm_op} w9, w{ra}, w10")
                if need_flags:
                    sh = 24 if w == 8 else 16
                    self.emit(f"    lsl w10, w9, #{sh}")
                    self.emit("    cmp w10, #0")
                if dst.kind == "reg":
                    self.write_reg_val(dst, 9, w)
                else:
                    self._emit_mem_store(9, w, mem_bx, mem_off)
            if carry:
                self.emit("    cmp xzr, x15")
                return None
            return None if need_flags else last_flag_src

        # --- IMUL ---
        if mnem == "imul":
            need_ovf = next_mnem in ("jo", "jno", "cmovo", "cmovno", "seto", "setno")
            if len(ops) == 1:
                src = ops[0]
                w = self.infer_width(src)
                sr = self.read_op(src, w, 9)
                if w == 64:
                    self.emit(f"    mul x10, x0, x{sr}")
                    self.emit(f"    smulh x3, x0, x{sr}")
                    self.emit("    mov x0, x10")
                    if need_ovf:
                        self.emit("    asr x10, x0, #63")
                        self.emit("    cmp x3, x10")
                        self.emit("    mov x11, #0x10000000")
                        self.emit("    csel x11, x11, xzr, ne")
                        self.emit("    msr nzcv, x11")
                elif w == 32:
                    self.emit(f"    smull x9, w0, w{sr}")
                    self.emit("    mov w0, w9")
                    self.emit("    lsr x3, x9, #32")
            elif len(ops) == 2:
                dst, src = ops[0], ops[1]
                w = self.infer_width(dst, src)
                sr = self.read_op(src, w, 9)
                if w == 64:
                    if need_ovf:
                        self.emit(f"    smulh x10, x{dst.idx}, x{sr}")
                        self.emit(f"    mul x{dst.idx}, x{dst.idx}, x{sr}")
                        self.emit(f"    asr x11, x{dst.idx}, #63")
                        self.emit("    cmp x10, x11")
                        self.emit("    mov x12, #0x10000000")
                        self.emit("    csel x12, x12, xzr, ne")
                        self.emit("    msr nzcv, x12")
                    else:
                        self.emit(f"    mul x{dst.idx}, x{dst.idx}, x{sr}")
                elif w == 32:
                    if need_ovf:
                        self.emit(f"    smull x10, w{dst.idx}, w{sr}")
                        self.emit(f"    mov w{dst.idx}, w10")
                        self.emit(f"    sxtw x11, w{dst.idx}")
                        self.emit("    cmp x10, x11")
                        self.emit("    mov x12, #0x10000000")
                        self.emit("    csel x12, x12, xzr, ne")
                        self.emit("    msr nzcv, x12")
                    else:
                        self.emit(f"    mul w{dst.idx}, w{dst.idx}, w{sr}")
            elif len(ops) == 3:
                dst, src, imm = ops[0], ops[1], ops[2]
                w = self.infer_width(dst, src)
                sr = self.read_op(src, w, 9)
                ir = self.read_op(imm, w, 10)
                if w == 64:
                    if need_ovf:
                        self.emit(f"    smulh x11, x{sr}, x{ir}")
                        self.emit(f"    mul x{dst.idx}, x{sr}, x{ir}")
                        self.emit(f"    asr x12, x{dst.idx}, #63")
                        self.emit("    cmp x11, x12")
                        self.emit("    mov x13, #0x10000000")
                        self.emit("    csel x13, x13, xzr, ne")
                        self.emit("    msr nzcv, x13")
                    else:
                        self.emit(f"    mul x{dst.idx}, x{sr}, x{ir}")
                else:
                    self.emit(f"    mul w{dst.idx}, w{sr}, w{ir}")
            return None if need_ovf else last_flag_src

        # --- MUL (unsigned rdx:rax = rax * src; sets canonical C = ~(rdx != 0)) ---
        if mnem == "mul":
            src = ops[0]
            w = self.infer_width(src)
            sr = self.read_op(src, w, 9)
            if w == 64:
                self.emit(f"    mul x10, x0, x{sr}")
                self.emit(f"    umulh x3, x0, x{sr}")
                self.emit("    mov x0, x10")
                self.emit("    cmp xzr, x3")  # C=0 iff x3 != 0 (x86 CF=1)
            elif w == 32:
                self.emit(f"    umull x9, w0, w{sr}")
                self.emit("    mov w0, w9")
                self.emit("    lsr x3, x9, #32")
                self.emit("    cmp xzr, x3")
            return None

        # --- CQO / CDQ / CDQE ---
        if mnem == "cqo":
            self.emit("    asr x3, x0, #63")
            return last_flag_src
        if mnem == "cdq":
            self.emit("    asr w3, w0, #31")
            return last_flag_src
        if mnem == "cdqe":
            self.emit("    sxtw x0, w0")
            return last_flag_src

        # --- DIV / IDIV ---
        if mnem in ("div", "idiv"):
            src = ops[0]
            w = self.infer_width(src)
            sr = self.read_op(src, w, 9)
            if w == 64:
                dop = "sdiv" if mnem == "idiv" else "udiv"
                self.emit(f"    {dop} x10, x0, x{sr}")
                self.emit(f"    msub x3, x10, x{sr}, x0")
                self.emit("    mov x0, x10")
            elif w == 32:
                if mnem == "div":
                    self.emit("    mov w11, w0")
                    self.emit("    orr x11, x11, x3, lsl #32")
                    self.emit(f"    mov w12, w{sr}")
                    self.emit("    udiv x10, x11, x12")
                    self.emit("    msub x3, x10, x12, x11")
                    self.emit("    mov w0, w10")
                    self.emit("    mov w3, w3")
                else:
                    self.emit("    sxtw x11, w0")
                    self.emit(f"    sxtw x12, w{sr}")
                    self.emit("    sdiv x10, x11, x12")
                    self.emit("    msub x3, x10, x12, x11")
                    self.emit("    mov w0, w10")
                    self.emit("    mov w3, w3")
            return last_flag_src

        # --- BT / BTS / BTR / BTC (sets canonical C = ~bit via `cmp xzr, bit`) ---
        if mnem in ("bt", "bts", "btr", "btc"):
            dst, bit = ops[0], ops[1]
            w = self.infer_width(dst)
            if dst.kind == "reg":
                if bit.kind == "imm":
                    b = bit.val & (w - 1)
                    self.emit(f"    ubfx x9, x{dst.idx}, #{b}, #1")
                    if mnem != "bt":
                        self.load_imm64("x10", 1 << b)
                        if mnem == "bts":
                            self.emit(f"    orr x{dst.idx}, x{dst.idx}, x10")
                        elif mnem == "btr":
                            self.emit(f"    bic x{dst.idx}, x{dst.idx}, x10")
                        elif mnem == "btc":
                            self.emit(f"    eor x{dst.idx}, x{dst.idx}, x10")
                    self.emit("    cmp xzr, x9")
                else:
                    br = self.read_op(bit, w, 10)
                    p = "x" if w == 64 else "w"
                    self.emit(f"    lsr {p}9, {p}{dst.idx}, {p}{br}")
                    self.emit("    and x9, x9, #1")
                    if mnem != "bt":
                        self.emit(f"    mov {p}11, #1")
                        self.emit(f"    lsl {p}11, {p}11, {p}{br}")
                        if mnem == "bts":
                            self.emit(f"    orr {p}{dst.idx}, {p}{dst.idx}, {p}11")
                        elif mnem == "btr":
                            self.emit(f"    bic {p}{dst.idx}, {p}{dst.idx}, {p}11")
                        elif mnem == "btc":
                            self.emit(f"    eor {p}{dst.idx}, {p}{dst.idx}, {p}11")
                    self.emit("    cmp xzr, x9")
            else:
                # Memory operand
                bx, off = self.calc_ea(dst, dst_x="x14", tmp_x="x15")
                if off != 0:
                    self.add_imm64("x14", bx, off, tmp_x="x15")
                    bx = "x14"
                if bit.kind == "imm":
                    b = bit.val
                    qoff = (b // 64) * 8
                    bpos = b % 64
                    if qoff:
                        self.add_imm64("x14", bx, qoff, tmp_x="x15")
                        bx = "x14"
                    self.emit(f"    ldr x11, [{bx}]")
                    self.emit(f"    ubfx x9, x11, #{bpos}, #1")
                    if mnem != "bt":
                        self.load_imm64("x10", 1 << bpos)
                        op_m = {"bts": "orr", "btr": "bic", "btc": "eor"}[mnem]
                        self.emit(f"    {op_m} x11, x11, x10")
                        self.emit(f"    str x11, [{bx}]")
                    self.emit("    cmp xzr, x9")
                else:
                    br = self.read_op(bit, 64, 10, ea_x="x12")
                    self.emit(f"    asr x12, x{br}, #6")
                    self.emit(f"    add x14, {bx}, x12, lsl #3")
                    self.emit("    ldr x11, [x14]")
                    self.emit(f"    and x12, x{br}, #63")
                    self.emit("    lsr x9, x11, x12")
                    self.emit("    and x9, x9, #1")
                    if mnem != "bt":
                        self.emit("    mov x13, #1")
                        self.emit("    lsl x13, x13, x12")
                        op_m = {"bts": "orr", "btr": "bic", "btc": "eor"}[mnem]
                        self.emit(f"    {op_m} x11, x11, x13")
                        self.emit("    str x11, [x14]")
                    self.emit("    cmp xzr, x9")
            return None

        # --- BSWAP / BSF / BSR ---
        if mnem == "bswap":
            dst = ops[0]
            if dst.width == 64:
                self.emit(f"    rev x{dst.idx}, x{dst.idx}")
            else:
                self.emit(f"    rev w{dst.idx}, w{dst.idx}")
            return last_flag_src

        if mnem in ("bsf", "bsr"):
            dst, src = ops[0], ops[1]
            w = self.infer_width(dst, src)
            p = "x" if w == 64 else "w"
            sr = self.read_op(src, w, 9)
            self.emit(f"    cmp {p}{sr}, #0")
            if mnem == "bsf":
                self.emit(f"    rbit {p}10, {p}{sr}")
                self.emit(f"    clz {p}10, {p}10")
            else:
                self.emit(f"    clz {p}10, {p}{sr}")
                self.emit(f"    mov {p}11, #{w - 1}")
                self.emit(f"    sub {p}10, {p}11, {p}10")
            # On x86, dst is unmodified (undefined) if src == 0; csel preserves dst when eq
            self.emit(f"    csel {p}{dst.idx}, {p}{dst.idx}, {p}10, eq")
            return None

        # --- String instructions (rep movsb/movsq/stosb/stosq, repe cmpsb, repne scasb, movsb/stosb) ---
        if mnem in ("repe scasq", "repz scasq"):
            lp, end = self.fresh_lbl("rsq"), self.fresh_lbl("rsq_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    ldr x9, [x1], #8")
            self.emit("    sub x4, x4, #1")
            self.emit("    cmp x0, x9")
            self.emit(f"    b.ne {end}")
            self.emit(f"    cbnz x4, {lp}")
            self.emit(f"{end}:")
            return None
        if mnem == "lodsq":
            self.emit("    ldr x0, [x2], #8")
            return last_flag_src
        if mnem == "stosq":
            self.emit("    str x0, [x1], #8")
            return last_flag_src
        if mnem == "rep movsd":
            lp, end = self.fresh_lbl("rmd"), self.fresh_lbl("rmd_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    ldr w9, [x2], #4")
            self.emit("    str w9, [x1], #4")
            self.emit("    subs x4, x4, #1")
            self.emit(f"    b.ne {lp}")
            self.emit(f"{end}:")
            return last_flag_src
        if mnem == "movsb":
            self.emit("    ldrb w9, [x2], #1")
            self.emit("    strb w9, [x1], #1")
            return last_flag_src
        if mnem == "stosb":
            self.emit("    strb w0, [x1], #1")
            return last_flag_src
        if mnem == "rep movsb":
            lp, end = self.fresh_lbl("rmb"), self.fresh_lbl("rmb_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    ldrb w9, [x2], #1")
            self.emit("    strb w9, [x1], #1")
            self.emit("    subs x4, x4, #1")
            self.emit(f"    b.ne {lp}")
            self.emit(f"{end}:")
            return last_flag_src
        if mnem == "rep movsq":
            lp, end = self.fresh_lbl("rmq"), self.fresh_lbl("rmq_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    ldr x9, [x2], #8")
            self.emit("    str x9, [x1], #8")
            self.emit("    subs x4, x4, #1")
            self.emit(f"    b.ne {lp}")
            self.emit(f"{end}:")
            return last_flag_src
        if mnem == "rep stosb":
            lp, end = self.fresh_lbl("rsb"), self.fresh_lbl("rsb_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    strb w0, [x1], #1")
            self.emit("    subs x4, x4, #1")
            self.emit(f"    b.ne {lp}")
            self.emit(f"{end}:")
            return last_flag_src
        if mnem == "rep stosq":
            lp, end = self.fresh_lbl("rsq"), self.fresh_lbl("rsq_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    str x0, [x1], #8")
            self.emit("    subs x4, x4, #1")
            self.emit(f"    b.ne {lp}")
            self.emit(f"{end}:")
            return last_flag_src
        if mnem in ("repe cmpsb", "repz cmpsb"):
            lp, end = self.fresh_lbl("rcb"), self.fresh_lbl("rcb_e")
            self.emit(f"    cbz x4, {end}")
            self.emit(f"{lp}:")
            self.emit("    ldrb w9, [x2], #1")
            self.emit("    ldrb w10, [x1], #1")
            self.emit("    sub x4, x4, #1")
            self.emit("    cmp w9, w10")
            self.emit(f"    b.ne {end}")
            self.emit(f"    cbnz x4, {lp}")
            self.emit(f"{end}:")
            return None
        if mnem in ("repne scasb", "repnz scasb"):
            lp, end = self.fresh_lbl("rsc"), self.fresh_lbl("rsc_e")
            self.emit(f"    cbz x4, {end}")
            self.emit("    and w10, w0, #0xff")
            self.emit(f"{lp}:")
            self.emit("    ldrb w9, [x1], #1")
            self.emit("    sub x4, x4, #1")
            self.emit("    cmp w10, w9")
            self.emit(f"    b.eq {end}")
            self.emit(f"    cbnz x4, {lp}")
            self.emit(f"{end}:")
            return None

        # --- SSE2 / Floating-point instructions ---
        if mnem == "movq":
            dst, src = ops[0], ops[1]
            if dst.kind == "xmm":
                if src.kind == "reg":
                    self.emit(f"    fmov d{dst.idx}, x{src.idx}")
                elif src.kind == "mem":
                    bx, off = self.calc_ea(src)
                    self.emit(f"    ldr d{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
                elif src.kind == "xmm":
                    self.emit(f"    fmov d{dst.idx}, d{src.idx}")
            else:
                if dst.kind == "reg":
                    self.emit(f"    fmov x{dst.idx}, d{src.idx}")
                elif dst.kind == "mem":
                    bx, off = self.calc_ea(dst)
                    self.emit(f"    str d{src.idx}, [{bx}{f', #{off}' if off else ''}]")
            return last_flag_src

        if mnem == "movd":
            dst, src = ops[0], ops[1]
            if dst.kind == "xmm":
                if src.kind == "reg":
                    self.emit(f"    fmov s{dst.idx}, w{src.idx}")
                elif src.kind == "mem":
                    bx, off = self.calc_ea(src)
                    self.emit(f"    ldr s{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
            else:
                if dst.kind == "reg":
                    self.emit(f"    fmov w{dst.idx}, s{src.idx}")
                elif dst.kind == "mem":
                    bx, off = self.calc_ea(dst)
                    self.emit(f"    str s{src.idx}, [{bx}{f', #{off}' if off else ''}]")
            return last_flag_src

        if mnem in ("movdqu", "movdqa"):
            dst, src = ops[0], ops[1]
            if dst.kind == "xmm" and src.kind == "mem":
                bx, off = self.calc_ea(src)
                self.emit(f"    ldr q{dst.idx}, [{bx}{f', #{off}' if off else ''}]")
            elif dst.kind == "mem" and src.kind == "xmm":
                bx, off = self.calc_ea(dst)
                self.emit(f"    str q{src.idx}, [{bx}{f', #{off}' if off else ''}]")
            elif dst.kind == "xmm" and src.kind == "xmm":
                self.emit(f"    mov v{dst.idx}.16b, v{src.idx}.16b")
            return last_flag_src

        if mnem in ("pxor", "xorpd"):
            dst, src = ops[0], ops[1]
            self.emit(f"    eor v{dst.idx}.16b, v{dst.idx}.16b, v{src.idx}.16b")
            return last_flag_src

        if mnem in ("mulsd", "divsd", "addsd", "subsd"):
            dst, src = ops[0], ops[1]
            fop = {"mulsd": "fmul", "divsd": "fdiv", "addsd": "fadd", "subsd": "fsub"}[mnem]
            if src.kind == "xmm":
                sreg = f"d{src.idx}"
            else:
                bx, off = self.calc_ea(src)
                self.emit(f"    ldr d16, [{bx}{f', #{off}' if off else ''}]")
                sreg = "d16"
            self.emit(f"    {fop} d{dst.idx}, d{dst.idx}, {sreg}")
            return last_flag_src

        if mnem == "cvtsi2sd":
            dst, src = ops[0], ops[1]
            w = self.infer_width(src)
            sr = self.read_op(src, w, 9)
            p = "x" if w == 64 else "w"
            self.emit(f"    scvtf d{dst.idx}, {p}{sr}")
            return last_flag_src

        if mnem == "cvtsd2ss":
            dst, src = ops[0], ops[1]
            self.emit(f"    fcvt s{dst.idx}, d{src.idx}")
            return last_flag_src

        # --- Linux inline syscall in main.s (only on Linux ARM64!) ---
        if mnem == "syscall":
            # Translate Linux x86_64 host syscalls in main.s (SYS_RMDIR, SYS_FORK, SYS_WAIT4)
            # Only reached when HOST_DARWIN==0 and HOST_WIN64==0!
            self.emit("    bl sys_linux_x64_syscall_shim")
            return last_flag_src

        UNSUPPORTED[mnem] = UNSUPPORTED.get(mnem, 0) + 1
        self.emit(f"    .error \"unsupported x86: {orig}\"")
        return None


UNSUPPORTED = {}


def translate_file(src_path, out_path, root_dir, host_os="darwin", x86_asm_cmd=None):
    pp = Preprocessor(root_dir, host_os=host_os)
    lines = pp.expand_file(src_path)
    lines, blob_label_pos = detect_and_extract_x86_blobs(lines, src_path, pp.consts, host_os, x86_asm_cmd=x86_asm_cmd)
    tr = Translator(host_os, pp.consts, blob_label_pos)
    asm_out = tr.translate_lines(lines)
    Path(out_path).parent.mkdir(parents=True, exist_ok=True)
    Path(out_path).write_text(asm_out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src", help="Input x86_64 .s file")
    ap.add_argument("-o", "--output", required=True, help="Output AArch64 .s file")
    ap.add_argument("--root", default=".", help="Workspace root directory for .include resolution")
    ap.add_argument("--os", choices=["darwin", "linux"], default="darwin")
    args = ap.parse_args()
    translate_file(args.src, args.output, args.root, host_os=args.os)
    if UNSUPPORTED:
        print("UNSUPPORTED:", dict(sorted(UNSUPPORTED.items(), key=lambda kv: -kv[1])), file=sys.stderr)


if __name__ == "__main__":
    main()
