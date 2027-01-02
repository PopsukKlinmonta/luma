# SPDX-License-Identifier: GPL-3.0-or-later
# Hash operations use the full compiler's map descriptor and 24-byte buckets.
# rdi = descriptor, rsi = key or source, rdx = value or optional output,
# ecx = string key flag, r8d = operation.
    test r8d, r8d
    jz .Lrt_map_set_start
    cmp r8d, 2
    jbe .Lrt_map_get_start
    cmp r8d, 3
    jne 1f
    mov edx, ecx
    jmp .Lrt_map_rem_start
1:  cmp r8d, 4
    je map_free
    # Clone all occupied buckets and tombstones without sharing storage.
    cmp qword ptr [rsi+16], 0
    je map_empty
    push rsi
    mov rsi, [rsi+16]
    call map_alloc
    pop rsi
    mov rcx, [rsi+16]
    mov [rdi+16], rcx
    mov rax, [rsi+8]
    mov [rdi+8], rax
    mov rdi, [rdi]
    mov rsi, [rsi]
    lea rcx, [rcx+rcx*2]
    rep movsq
    ret
map_alloc:
    push rdi
    imul rsi, rsi, 24
    xor edi, edi
    mov edx, 3
    mov r10d, 34
    mov r8, -1
    xor r9d, r9d
    mov eax, 9
    syscall
    pop rdi
    test rax, rax
    js map_error
    mov [rdi], rax
    ret
map_error:
    mov edi, 2
    lea rsi, [rip + .Loom_msg]
    mov edx, 21
    mov eax, 1
    syscall
    mov edi, 101
    mov eax, 231
    syscall
    ud2
.Loom_msg:
    .ascii "error: out of memory\n"
map_free:
    cmp qword ptr [rdi], 0
    je map_empty
    push rdi
    imul rsi, [rdi+16], 24
    mov rdi, [rdi]
    mov eax, 11
    syscall
    pop rdi
map_empty:
    xor eax, eax
    mov [rdi], rax
    mov [rdi+8], rax
    mov [rdi+16], rax
    ret
