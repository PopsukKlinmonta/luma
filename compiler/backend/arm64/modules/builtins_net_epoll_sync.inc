# compiler/backend/arm64/modules/builtins_net_epoll_sync.inc — Builtins: net epoll/kqueue & sync
# --- Non-blocking epoll networking builtins (ARM64) ---
.Lac_net_set_nb:
    xor r14d, r14d; jmp .Lac_ep_1
.Lac_net_peer_ipv4:
    call a64_expr_a # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    jmp .Lae_ret
1:
    WORDS
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0x52800209         # mov w9, #16
    .long 0xB90013E9         # str w9, [sp, #16]
    .long 0x910003E1         # mov x1, sp
    .long 0x910043E2         # add x2, sp, #16
    WORDS_END
    mov edi, 205; mov esi, 31; call a64_emit_syscall_checked # getpeername(fd, &sa, &len)
    WORDS
    .long 0xF100001F         # cmp x0, #0
    .long 0x5400006B         # b.lt +12 (err)
    .long 0xB94007E0         # ldr w0, [sp, #4] (sin_addr.s_addr)
    .long 0x14000002         # b +8 (done)
    .long 0x92800000         # mov x0, #-1
    .long 0x910083FF         # add sp, sp, #32
    WORDS_END
    jmp .Lae_ret
.Lac_net_local_port:
    call a64_expr_a # x0 = fd
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne 1f
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    jmp .Lae_ret
1:
    WORDS
    .long 0xD10083FF         # sub sp, sp, #32
    .long 0x52800389         # mov w9, #28 (covers sockaddr_in & sockaddr_in6)
    .long 0xB9001FE9         # str w9, [sp, #28]
    .long 0x910003E1         # mov x1, sp
    .long 0x910073E2         # add x2, sp, #28
    WORDS_END
    mov edi, 204; mov esi, 32; call a64_emit_syscall_checked # getsockname(fd, &sa, &len)
    WORDS
    .long 0xF100001F         # cmp x0, #0
    .long 0x540000AB         # b.lt +20 (err)
    .long 0x794007E0         # ldrh w0, [sp, #2] (sin_port / sin6_port)
    .long 0x5AC00400         # rev16 w0, w0
    .long 0x53003C00         # uxth w0, w0
    .long 0x14000002         # b +8 (done)
    .long 0x92800000         # mov x0, #-1
    .long 0x910083FF         # add sp, sp, #32
    WORDS_END
    jmp .Lae_ret
.Lac_net_ep_create:
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_net_ep_del:
    mov r14d, 4; jmp .Lac_ep_2
.Lac_net_ep_add:
    mov r14d, 2; jmp .Lac_ep_3
.Lac_net_ep_mod:
    mov r14d, 3; jmp .Lac_ep_3
.Lac_ep_1:
    call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_ep_2:
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0
    call a64_pop_x1                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_ep_3:
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call a64_expr_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x2                # x2 = a2
    call a64_pop_x1                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_net_ep_wait:
    # (ep: i64, outFds: i64[], timeoutMs: i64) -> HELPER_NET_EPOLL(5, ep, ptr, len, timeoutMs)
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lac_push_u8buf      # pushes ptr, then len
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (timeoutMs)
    mov edi, 3; call a64_pop                # x3 = len
    call a64_pop_x2                # x2 = ptr
    call a64_pop_x1                # x1 = ep
    mov edi, 0xD28000A0; call a64_emit32    # mov x0, #5
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call a64_emit_bl_helper2
    jmp .Lae_ret

# --- Concurrency ("sync") builtins (ARM64) -> HELPER_SYNC_OP(x0=op, x1=a1, x2=a2, x3=a3) ---
.Lac_sync_spawn:
    call a64_expr_a
    call a64_mov_x2_x0    # mov x2, x0 (arg)
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_emit_fn_addr # x0 = worker_fn
    WORD_PAIR 0xAA0003E1, 0xD2800003  # mov x1, x0 (fn_ptr) ; mov x3, #0 (single-arg spawn)
    call a64_zero_x0  # mov x0, #0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_0:
    lea esi, [ebx - BUILTIN_SYNC_SPAWN]
    xor edi, edi; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_1:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_2:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0
    call a64_pop_x1                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_3:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call a64_expr_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x2                # x2 = a2
    call a64_pop_x1                # x1 = a1
    xor edi, edi; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret
.Lac_sync_chan_recv:
    call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0 (ch)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2 # x2 = &out_opt
    mov edi, 0xD28001C0; call a64_emit32    # mov x0, #14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]
    mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Laa_loop:
    cmp rbx, r15; jb 0f
    test qword ptr [rip + g_code_len], 3; jz .Lae_ret
    jmp .Laa_err_part
0:  movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Laa_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Laa_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    call asm_dotbyte
    cmp eax, -1; je 70f
    test eax, eax; js .Laa_err_item
    add rsp, 16
    mov edi, eax; call emit_u8
    jmp .Laa_loop
70: test qword ptr [rip + g_code_len], 3; jz 71f
    add rsp, 16
    jmp .Laa_err_part
71: mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call .La64_dotinst
    cmp rax, -1; je 72f
    test rax, rax; js .Laa_err_item
    add rsp, 16
    mov edi, eax; call a64_emit32
    jmp .Laa_loop
72: lea r13, [rip + .Lasm_a64_tab]
8:  mov rdx, qword ptr [r13]
    test rdx, rdx; jz .Laa_err_item
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call a64_emit32
    jmp .Laa_loop
.Laa_err_item:
    pop r15
    pop r14
    sub rsp, 256
    lea rdi, [rsp]
    lea rsi, [rip + .Laa_cause_pfx]
90: mov al, byte ptr [rsi]
    test al, al; jz 91f
    mov byte ptr [rdi], al
    inc rsi; inc rdi; jmp 90b
91: cmp r15, 220; jbe 92f
    mov r15, 220
92: xor ecx, ecx
93: cmp rcx, r15; jae 94f
    mov al, byte ptr [r14 + rcx]
    mov byte ptr [rdi + rcx], al
    inc rcx; jmp 93b
94: mov byte ptr [rdi + rcx], 39
    mov byte ptr [rdi + rcx + 1], 0
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Laa_code]
    lea rdx, [rip + .Laa_title]
    mov rcx, rsp
    lea r8, [rip + .Laa_help]
    call diag_report
    add rsp, 256
    and qword ptr [rip + g_code_len], -4
    jmp .Lae_ret
.Laa_err_part:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Laa_code]
    lea rdx, [rip + .Laa_part_title]
    xor ecx, ecx
    lea r8, [rip + .Laa_part_help]
    call diag_report
    and qword ptr [rip + g_code_len], -4
    jmp .Lae_ret

.Lae_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# .La64_dotinst(rdi=item, rsi=length) -> rax = 32-bit word (0..0xFFFFFFFF),
# -1 when not `.inst `, -2 when missing, malformed, or > 0xFFFFFFFF
.La64_dotinst:
    mov rax, -1
    cmp rsi, 6; jb 9f
    push rdi; push rsi
    mov esi, 6; lea rdx, [rip + .Laa_dotinst_s]; call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax; mov rax, -1; jz 9f
    add rdi, 6; sub rsi, 6
    mov rax, -2
1:  test rsi, rsi; jz 9f
    movzx edx, byte ptr [rdi]
    cmp edx, 32; je 11f
    cmp edx, 9; jne 2f
11: inc rdi; dec rsi; jmp 1b
2:  xor ecx, ecx
    mov r8d, 10
    cmp rsi, 3; jb 3f
    cmp byte ptr [rdi], '0'; jne 3f
    movzx edx, byte ptr [rdi + 1]
    or edx, 32
    cmp edx, 'x'; jne 3f
    add rdi, 2; sub rsi, 2
    mov r8d, 16
3:  movzx edx, byte ptr [rdi]
    sub edx, '0'
    cmp edx, 9; jbe 4f
    add edx, '0'
    or edx, 32
    sub edx, 'a' - 10
    cmp edx, 10; jb 9f
4:  cmp edx, r8d; jae 9f
    imul rcx, r8
    add rcx, rdx
    mov r9, rcx
    shr r9, 32
    test r9, r9; jnz 9f
    inc rdi; dec rsi; jnz 3b
    mov rax, rcx
9:  ret

SEC_RODATA
.Laa_dotinst_s:  .asciz ".inst "
.Laa_code:       .asciz "E0501"
.Laa_title:      .asciz "unknown or unsupported inline asm instruction for ARM64"
.Laa_cause_pfx:  .asciz "unsupported item '"
.Laa_help:       .asciz "use supported ARM64 instructions (nop, wfi, wfe, sev, yield, isb, dsb sy, dmb sy, brk, ret, .byte 0xNN, or .inst 0xNNNNNNNN)"
.Laa_part_title: .asciz "inline asm `.byte` values must form whole 4-byte instructions on ARM64"
.Laa_part_help:  .asciz "emit groups of four `.byte 0xNN` items or use `.inst 0xNNNNNNNN`"
SEC_TEXT

