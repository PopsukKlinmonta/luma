# compiler/backend/ext_link.s - Links the extension runtimes into a program
#
# stdlib_ext and prod_ext hold many independent operations. A program gets only
# the operations it calls and the sections those reach. The packed format is
# described in tools/build_ext_blobs.py.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ EXT_MAX_SECTIONS, 400
.equ EXT_SEC,     6                         # section table: after three counts
.equ EXT_ENTRY,   6                         # bytes in one table entry
.equ EXT_ALWAYS,  0x4000                    # bits in the alignment of a section
.equ EXT_COMPARE, 0x8000

SEC_BSS
.p2align 3
# Operations in use, in order of first use: count, then one byte each
.global g_stdlib_ops
g_stdlib_ops:   .zero 8 + 128
.global g_prod_ops
g_prod_ops:     .zero 8 + 128
ext_pos:        .zero EXT_MAX_SECTIONS * 4  # 0 = not wanted, later the code offset

SEC_TEXT

# ext_use(rdi = operation list, esi = operation) -> eax = its index in the list
.global ext_use
ext_use:
    mov rcx, qword ptr [rdi]
    xor eax, eax
1:  cmp rax, rcx
    jae 2f
    movzx edx, byte ptr [rdi + rax + 8]
    cmp edx, esi
    je 3f
    inc rax
    jmp 1b
2:  mov byte ptr [rdi + rcx + 8], sil
    inc rcx
    mov qword ptr [rdi], rcx
3:  ret

# ext_link(rdi = packed runtime, esi = its size, rdx = operation list,
#          ecx = 0 for x86-64, 1 for ARM64)
# Appends the runtime at g_code_len. Its entry point comes first.
.global ext_link
ext_link:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 72
    mov qword ptr [rbp - 48], rdx           # operation list
    mov qword ptr [rbp - 56], rcx           # architecture
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 64], rax           # where the runtime starts
    # Unpack past that point; sections then only ever move down.
    add rax, 127
    and rax, -64
    cmp rax, CODE_BUF_CAP
    ja .Lext_code_full
    mov qword ptr [rbp - 72], rax
    mov qword ptr [rip + g_code_len], rax
    call emit_lz_code
    mov rbx, qword ptr [rip + g_code_buf]
    mov rax, qword ptr [rip + g_code_len]
    mov eax, dword ptr [rbx + rax - 4]      # size of the code
    add rax, qword ptr [rbp - 72]
    lea r12, [rbx + rax]                    # tables
    movzx eax, word ptr [r12]
    mov qword ptr [rbp - 80], rax           # sections
    inc rax
    imul rax, rax, EXT_ENTRY
    lea r13, [r12 + rax + EXT_SEC]          # operations
    movzx eax, word ptr [r12 + 2]
    imul rax, rax, EXT_ENTRY
    add rax, r13
    mov qword ptr [rbp - 88], rax           # references
    xor ecx, ecx
    movzx eax, word ptr [r13]
    cmp eax, 0xFFFF
    jne 1f
    mov ecx, 1
1:  mov qword ptr [rbp - 96], rcx           # section 1 is a branch table

    # Mark the entry, the branch table and the operations in use.
    lea rdi, [rip + ext_pos]
    mov esi, EXT_MAX_SECTIONS * 4
    call mem_zero
    lea rbx, [rip + ext_pos]
    mov dword ptr [rbx], 2                  # its references are all to operations
    cmp qword ptr [rbp - 96], 0
    je 2f
    mov dword ptr [rbx + 4], 2
2:  mov rdx, r13
3:  cmp rdx, qword ptr [rbp - 88]
    jae 6f
    movzx eax, word ptr [rdx]
    mov r8, qword ptr [rbp - 48]
    mov rcx, qword ptr [r8]
4:  test rcx, rcx
    jz 5f
    dec rcx
    movzx esi, byte ptr [r8 + rcx + 8]
    cmp esi, eax
    jne 4b
    movzx eax, word ptr [rdx + 2]
    cmp dword ptr [rbx + rax * 4], 0
    jne 5f
    mov dword ptr [rbx + rax * 4], 1
5:  add rdx, EXT_ENTRY
    jmp 3b

6:  # The parts of a dispatcher between its comparisons
    xor r15d, r15d
    lea rdx, [r12 + EXT_SEC]
60: cmp r15, qword ptr [rbp - 80]
    jae 6f
    test word ptr [rdx + 2], EXT_ALWAYS
    jz 61f
    mov dword ptr [rbx + r15 * 4], 2
61: add rdx, EXT_ENTRY
    inc r15
    jmp 60b

6:  # Add everything they refer to.
    xor r14d, r14d                          # changed
    xor r15d, r15d
7:  cmp r15, qword ptr [rbp - 80]
    jae 10f
    cmp dword ptr [rbx + r15 * 4], 1
    jne 9f
    mov dword ptr [rbx + r15 * 4], 2
    call ext_refs
8:  cmp rdx, rcx
    jae 9f
    movzx eax, word ptr [rdx + 2]
    add rdx, EXT_ENTRY
    cmp dword ptr [rbx + rax * 4], 0
    jne 8b
    mov dword ptr [rbx + rax * 4], 1
    mov r14d, 1
    jmp 8b
9:  inc r15
    jmp 7b
10: test r14d, r14d
    jnz 6b

    # A comparison belongs to the program if the operation it finds does.
    xor r15d, r15d
    lea r14, [r12 + EXT_SEC]
62: cmp r15, qword ptr [rbp - 80]
    jae 64f
    test word ptr [r14 + 2], EXT_COMPARE
    jz 63f
    call ext_refs
    movzx eax, word ptr [rdx + 2]
    mov eax, dword ptr [rbx + rax * 4]
    mov dword ptr [rbx + r15 * 4], eax
63: add r14, EXT_ENTRY
    inc r15
    jmp 62b
64:
    # Slide the wanted sections together.
    mov r8, qword ptr [rbp - 72]            # from
    mov r9, qword ptr [rbp - 64]            # to
    mov r10, qword ptr [rip + g_code_buf]
    xor r15d, r15d
    lea rdx, [r12 + EXT_SEC]
11: cmp r15, qword ptr [rbp - 80]
    jae 18f
    movzx ecx, word ptr [rdx]               # size
    movzx eax, word ptr [rdx + 2]           # alignment
    and eax, 0xFFF
    neg rax
    sub r8, rax
    dec r8
    and r8, rax
    lea r11, [r8 + rcx]                     # next section
    cmp dword ptr [rbx + r15 * 4], 0
    je 17f
    test r15, r15
    jz 14f                                  # the caller falls into the entry
    neg rax
    dec rax
12: test r9, rax
    jz 14f
    mov byte ptr [r10 + r9], 0
    inc r9
    jmp 12b
14: mov dword ptr [rbx + r15 * 4], r9d
    cmp r15, 1
    jne 15f
    cmp qword ptr [rbp - 96], 0
    je 15f
    mov rax, qword ptr [rbp - 48]
    mov rcx, qword ptr [rax]
    shl rcx, 2
    cmp qword ptr [rbp - 56], 0
    jne 15f
    shl rcx, 1
15: test rcx, rcx
    jz 17f
16: movzx eax, byte ptr [r10 + r8]
    mov byte ptr [r10 + r9], al
    inc r8
    inc r9
    dec rcx
    jnz 16b
17: mov r8, r11
    add rdx, EXT_ENTRY
    inc r15
    jmp 11b
18: test r9, 3
    jz 19f
    mov byte ptr [r10 + r9], 0
    inc r9
    jmp 18b
19: mov qword ptr [rip + g_code_len], r9

    # Resolve the references.
    xor r15d, r15d
20: cmp r15, qword ptr [rbp - 80]
    jae 24f
    mov r14d, dword ptr [rbx + r15 * 4]
    test r14d, r14d
    jz 23f
    cmp r15, 1
    jne 21f
    cmp qword ptr [rbp - 96], 0
    jne 23f
21: call ext_refs
    mov r10, qword ptr [rip + g_code_buf]
22: cmp rdx, rcx
    jae 23f
    movzx edi, word ptr [rdx]
    add rdi, r14                            # site
    movzx eax, word ptr [rdx + 2]
    movsx rsi, word ptr [rdx + 4]
    add rdx, EXT_ENTRY
    mov eax, dword ptr [rbx + rax * 4]
    test eax, eax
    jz 22b                                  # an operation that is not in use
    add rax, rsi
    sub rax, rdi
    call ext_reloc
    jmp 22b
23: inc r15
    jmp 20b

24: # Branch table: one jump for each operation, in order of first use
    cmp qword ptr [rbp - 96], 0
    je 28f
    mov r10, qword ptr [rip + g_code_buf]
    mov r14d, dword ptr [rbx + 4]
    mov r8, qword ptr [rbp - 48]
    xor r15d, r15d
25: cmp r15, qword ptr [r8]
    jae 28f
    movzx ecx, byte ptr [r8 + r15 + 8]
    mov rdx, r13
26: add rdx, EXT_ENTRY
    movzx eax, word ptr [rdx]
    cmp eax, ecx
    jne 26b
    movzx eax, word ptr [rdx + 2]
    mov eax, dword ptr [rbx + rax * 4]
    movzx esi, word ptr [rdx + 4]
    add rax, rsi
    sub rax, r14                            # distance
    mov rdi, r14
    cmp qword ptr [rbp - 56], 0
    jne 27f
    mov dword ptr [r10 + rdi], 0xCCCCCCE9
    mov dword ptr [r10 + rdi + 4], 0xCCCCCCCC
    inc rdi
    sub rax, 5
    call ext_reloc
    add r14, 8
    inc r15
    jmp 25b
27: mov dword ptr [r10 + rdi], 0x14000000
    call ext_reloc
    add r14, 4
    inc r15
    jmp 25b

28: add rsp, 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

# r15 = section -> rdx = its references, rcx = their end
ext_refs:
    imul rax, r15, EXT_ENTRY
    add rax, r12
    movzx edx, word ptr [rax + EXT_SEC + 4]
    movzx ecx, word ptr [rax + EXT_SEC + EXT_ENTRY + 4]
    imul rdx, rdx, EXT_ENTRY
    imul rcx, rcx, EXT_ENTRY
    add rdx, qword ptr [rbp - 88]
    add rcx, qword ptr [rbp - 88]
    ret

# Write distance rax at code offset rdi (r10 = code buffer). Clobbers rax, rsi, r9, r11.
ext_reloc:
    cmp qword ptr [rbp - 56], 0
    jne 1f
    mov dword ptr [r10 + rdi], eax
    ret
1:  mov esi, dword ptr [r10 + rdi]
    mov r9d, esi
    and r9d, 0x7C000000
    cmp r9d, 0x14000000                     # b, bl
    jne 2f
    sar rax, 2
    and eax, 0x03FFFFFF
    jmp 5f
2:  mov r9d, esi
    and r9d, 0x1F000000
    cmp r9d, 0x10000000                     # adr
    jne 3f
    mov r11d, eax
    and r11d, 3
    shl r11d, 29
    or esi, r11d
    sar rax, 2
    jmp 4f
3:  sar rax, 2
    mov r9d, esi
    and r9d, 0x7E000000
    cmp r9d, 0x36000000                     # tbz, tbnz
    jne 4f
    and eax, 0x3FFF
4:  and eax, 0x7FFFF                        # b.cond, cbz, ldr literal
    shl eax, 5
5:  or esi, eax
    mov dword ptr [r10 + rdi], esi
    ret

.Lext_code_full:
    call fatal_code_too_large
