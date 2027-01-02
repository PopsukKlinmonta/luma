#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Refresh the standalone x86-64 compiler's position-independent runtime routines."""
from pathlib import Path
from tempfile import TemporaryDirectory

from asm_to_blob import assemble_blob

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "compiler/backend/x86_64"
OUTPUT = ROOT / "compiler_selfhost/src/backend/x86_64/numeric_blob.lm"


def section(path, first, last):
    text = (SOURCE / path).read_text()
    start = text.index(first + ":")
    return text[start:text.index(last + ":", start)]


def helper_calls(body, *targets):
    call = ".byte 0xE8; .long 0"
    if body.count(call) != len(targets):
        raise ValueError(f"Unexpected helper calls in {body.splitlines()[0]}")
    for target in targets:
        body = body.replace(call, f"call {target}", 1)
    return body


def linux_files(fs):
    # readFile always allocates the returned string in the program's
    # arena. The full compiler's optional scratch vector isn't passed.
    shared = fs[fs.index(".macro X64_LINUX_WRITE_FILE"):fs.index("X64_FS_HELPERS .Lmac, 1")]
    start = shared.index(".macro X64_FILE_BUFFER")
    end = shared.index(".endm", start)
    shared = shared[:start] + """.macro X64_FILE_BUFFER after_alloc, after_grow
    lea rdi, [r13 + 1]
    call rbp
    mov r14, rax
""" + shared[end:]
    parts = [(OUTPUT.parent / "files_linux.s").read_text(), shared]
    for name, calls in (("fs_path", ()), ("fs_stat", ()), ("os_misc", ("[rbp]",)),
                        ("fs_ld", ("[rbp]", "[rbp+24]"))):
        body = section("modules/rt_fs_os.inc", f".Llin_{name}_start", f".Llin_{name}_end")
        parts.append(helper_calls(body, *calls))
    return "\n".join(parts)


def linux_exec():
    body = section("modules/rt_fs_os.inc", ".Llin_os_exec_start", ".Llin_os_exec_end")
    body = helper_calls(body, ".Lappend", ".Lrt_sb_to_str_start", ".Lfree", ".Lfree")
    # argc and argv occupy the first two BSS words. envp follows the
    # terminating NULL in argv on the original Linux process stack.
    start = body.index(".Lloe_bss:")
    end = body.index("    mov eax, 59", start)
    body = body[:start] + """    mov rax, [rbp+32]
    mov rcx, [rax]
    mov rdx, [rax+8]
    lea rdx, [rdx+rcx*8+8]
""" + body[end:]
    for label, helper in ((".Lloe_rd:", ".LreadOutput"), (".Lloe_wait:", ".LwaitOutput")):
        syscall = body.index("    syscall", body.index(label))
        body = body[:syscall] + f"    call {helper}" + body[syscall + len("    syscall"):]
    status = "    test r15, r15"
    if body.count(status) != 1:
        raise ValueError("Unexpected execOutput status check")
    body = body.replace(status, "    or r15, [rbp+16]")
    copy = section("modules/rt_str_collections.inc", ".Lrt_sb_to_str_start", ".Lrt_sb_to_str_end")
    return "\n".join([(OUTPUT.parent / "exec_linux.s").read_text(), body,
                      helper_calls(copy, "[rbp+24]")])


def main():
    math = section("modules/rt_sync_math.inc", ".Lrt_math_op_start", ".Lrt_math_op_end")
    printer = section("modules/rt_core_uefi_win.inc", ".Lrt_print_f64_start", ".Lrt_print_f64_end")
    rand = section("stdlib_ext_blob.s", "Lxe_rand_u64_leaf", "Lxe_rand_range_leaf")
    seed = section("stdlib_ext_blob.s", "Lxe_rand_seed_leaf", "Lxe_rand_u64_leaf")
    # Start at the draw routine and put its local fallback after the return.
    chunks = {"Math": math, "PrintFloat": printer,
              "Rand": rand + seed[seed.index("Lxe_rand_autoseed:"):]}
    # The self-hosted emitter supplies the allocator in r11. Replace the
    # assembly backend's rel32 placeholders before checking relocations.
    routines = ("str_concat", "i64_to_str", "u64_to_str", "f64_to_str")
    dispatch, bodies = [], []
    for index, name in enumerate(routines):
        label = ".Lrt_" + name
        body = section("modules/rt_str_collections.inc", label + "_start", label + "_end")
        if body.count(".byte 0xE8; .long 0") != 1:
            raise ValueError(f"Unexpected allocator calls for {name}")
        dispatch.append(f"cmp edx, {index}\nje {label}_start")
        bodies.append(body.replace(".byte 0xE8; .long 0", "call r11"))
    # Use the uncached path operations. An unsafe byte store can change
    # the length of a previously observed input at the same address.
    path = section("stdlib_ext_blob.s", "Lxe_path_join", "Lxe_os_cpucount")
    path = path.replace("call Lxmemcpy", "rep movsb")
    dispatch.extend(["cmp edx, 4", "je path_join", "cmp edx, 5", "je path_dirname"])
    bodies.append("""
path_join:
    mov rdx, rsi
    mov rsi, rdi
    jmp Lxe_path_join
path_dirname:
    mov rsi, rdi
    jmp Lxe_path_dirname
Lxe_strlen:
    xor eax, eax
1:  cmp byte ptr [rdi + rax], 0
    je 2f
    inc rax
    jmp 1b
2:  ret
Lxe_ret:
    ret
Lxstr_dot:
    .asciz "."
Lxstr_slash:
    .asciz "/"
""")
    bodies.append(path.replace("qword ptr [rbp - 56]", "rsi")
                  .replace("qword ptr [rbp - 64]", "rdx")
                  .replace("qword ptr [rbp - 80]", "r11"))
    for index, (name, helpers) in enumerate((
            ("starts", ()), ("ends", ("Lxe_strlen", "Lxe_strlen")), ("indexof", ()),
            ("trim", ("Lxe_strlen", "r11")),
            ("rep", ("Lxe_strlen", "Lxe_strlen", "Lxe_strlen", "r11")),
            ("slice", ("Lxe_strlen", "r11"))), 6):
        label = ".Lrt_str_" + name
        body = section("modules/rt_str_collections.inc", label + "_start", label + "_end")
        if body.count(".byte 0xE8; .long 0") != len(helpers):
            raise ValueError(f"Unexpected string helper calls for {name}")
        for helper in helpers:
            body = body.replace(".byte 0xE8; .long 0", f"call {helper}", 1)
        if name == "slice":
            index = 12  # 11 is split_next
        dispatch.append(f"cmp edx, {index}\nje {label}_start")
        if name in {"rep", "slice"}:
            body = body.replace(label + "_start:", label + "_start:\n    mov rdx, rcx")
        bodies.append(body)
    dispatch.append("cmp edx, 11\nje split_next")
    # rdi points to a local cursor. Return one independent part per call,
    # setting the cursor to null once the final (possibly empty) part is read.
    # An empty delimiter splits one UTF-8 codepoint at a time (#644).
    bodies.append("""
split_next:
    mov r8, [rdi]
    xor ecx, ecx
    cmp byte ptr [rsi], 0
    jne split_scan
    movzx eax, byte ptr [r8]
    test al, al
    je split_end
    mov edx, 1
    cmp eax, 0xC0
    jb split_utf8_len
    cmp eax, 0xF8
    jae split_utf8_len
    mov edx, 2
    cmp eax, 0xE0
    jb split_utf8_len
    mov edx, 3
    cmp eax, 0xF0
    jb split_utf8_len
    mov edx, 4
split_utf8_len:
    mov ecx, 1
split_utf8_step:
    cmp rcx, rdx
    jae split_utf8_done
    cmp byte ptr [r8+rcx], 0
    je split_end
    inc rcx
    jmp split_utf8_step
split_utf8_done:
    cmp byte ptr [r8+rcx], 0
    je split_end
    lea rax, [r8+rcx]
    jmp split_copy
split_scan:
    cmp byte ptr [r8+rcx], 0
    je split_end
    lea r9, [r8+rcx]
    xor edx, edx
1:  mov al, [rsi+rdx]
    test al, al
    jz 2f
    cmp al, [r9+rdx]
    jne 3f
    inc rdx
    jmp 1b
2:  lea rax, [r9+rdx]
    jmp split_copy
3:  inc rcx
    jmp split_scan
split_end:
    xor eax, eax
split_copy:
    mov [rdi], rax
    push rcx
    push r8
    lea rdi, [rcx+1]
    call r11
    pop rsi
    pop rcx
    mov rdi, rax
    rep movsb
    mov byte ptr [rdi], 0
    ret
""")
    chunks["Text"] = "\n".join(dispatch + ["ud2"] + bodies)
    chunks["BoundsLinux"] = (OUTPUT.parent / "bounds_linux.s").read_text()
    # Share Linux's allocation, futex and bounded channel implementations.
    # Luma-built x64 functions read arguments from the stack and can use
    # r12 for register locals. Preserve the thread control block explicitly.
    sync = section("modules/rt_sync_math.inc", ".Lrt_sync_op_start", ".Lrt_sync_op_end")
    call = "call qword ptr [r12 + 8]"
    if sync.count(call) != 1:
        raise ValueError("Unexpected Linux thread entry")
    flags = next(line for line in (ROOT / "compiler/common/defs.inc").read_text().splitlines()
                 if line.startswith(".equ CLONE_PAR_FLAGS,"))
    # CLONE_SETTLS installs a fresh FS base in the child. The first word
    # points to its allocator state, clear of the join/argument slots.
    tls = "xor r8d, r8d                            # tls = 0"
    if sync.count(tls) != 1:
        raise ValueError("Unexpected Linux thread TLS setup")
    sync = sync.replace("mov edi, CLONE_PAR_FLAGS", "mov edi, CLONE_PAR_FLAGS | 0x80000")
    sync = sync.replace(tls, "lea r8, [rbx+512]; lea rax, [r8+8]; mov [r8], rax")
    # In a threaded process every allocation slab has a link and length.
    # At join the kernel has finished with the worker, including its FS base.
    joined = "2:  push qword ptr [rbx + 24]"
    if sync.count(joined) != 1:
        raise ValueError("Unexpected Linux thread join")
    sync = sync.replace(joined, joined + """
    mov rsi, [rbx + 528]
    mov rdi, [rbx + 536]
.Lworker_slab:
    test rdi, rdi
    jz .Lworker_done
    sub rdi, 16
    sub rsi, rdi
    mov r8, [rdi]
    mov r9, [rdi+8]
    mov eax, 11
    syscall
    mov rsi, r8
    mov rdi, r9
    jmp .Lworker_slab
.Lworker_done:
""")
    chunks["Sync"] = flags + "\n" + sync.replace(call, f"push r12; push rdi; {call}; add rsp, 8; pop r12")
    chunks["Socket"] = (OUTPUT.parent / "socket_linux.s").read_text()
    maps = [(OUTPUT.parent / "map_linux.s").read_text(),
            section("modules/rt_str_net_epoll.inc", ".Lrt_str_eq_start", ".Lrt_str_eq_end")]
    for name in ("set", "get", "rem"):
        label = ".Lrt_map_" + name
        body = section("modules/rt_str_collections.inc", label + "_start", label + "_end")
        helpers = ["map_alloc", "map_free"] if name == "set" else []
        helpers.append(".Lrt_str_eq_start")
        if body.count(".byte 0xE8; .long 0") != len(helpers):
            raise ValueError(f"Unexpected map helper calls for {name}")
        for helper in helpers:
            body = body.replace(".byte 0xE8; .long 0", f"call {helper}", 1)
        maps.append(body)
    chunks["Map"] = "\n".join(maps)
    chunks["ParseInt"] = section("modules/rt_str_collections.inc", ".Lrt_str_parse_int_start",
                                 ".Lrt_str_parse_int_end")
    # Share the full compiler's retry, truncation and close semantics. Adapt
    # the self-hosted argument order and its single error return value.
    fs = (SOURCE / "modules/rt_fs_os.inc").read_text()
    start = fs.index(".macro X64_LINUX_WRITE_FILE")
    chunks["WriteFileLinux"] = fs[start:fs.index(".endm", start)] + """.endm
    mov r8, rsi
    mov r9, rdx
    mov rsi, rdi
    mov r10, rcx
    X64_LINUX_WRITE_FILE
    test rax, rax
    jns 1f
    mov rax, -1
1:  ret
"""
    chunks["FilesLinux"] = linux_files(fs)
    chunks["ExecLinux"] = linux_exec()
    chunks["Simd"] = (SOURCE / "simd_str_blob.s").read_text()
    for name in ("Json", "Regex"):
        chunks[name] = (SOURCE / (name.lower() + "_blob.s")).read_text()
    result = ["// SPDX-License-Identifier: GPL-3.0-or-later",
              "// Generated by python3 tools/selfhost_numeric.py"]
    with TemporaryDirectory() as tmp:
        source, include, luma = (Path(tmp) / f"numeric.{ext}" for ext in ("s", "inc", "lm"))
        for name, code in chunks.items():
            source.write_text(".intel_syntax noprefix\n.text\n" + code)
            assemble_blob("x86_64", str(source), str(include), str(luma), f"emit{name}X64")
            body = luma.read_text().replace("b64Val", "numericDigit").replace("emitB64Chunk", "numericChunk")
            if name != "Math":
                body = body[body.index("export function"):]
            result.append(body.rstrip())
    OUTPUT.write_text("\n".join(result) + "\n")


if __name__ == "__main__":
    main()
