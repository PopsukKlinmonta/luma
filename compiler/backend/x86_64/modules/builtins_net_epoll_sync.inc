# compiler/backend/x86_64/modules/builtins_net_epoll_sync.inc — Builtins: net epoll/kqueue & sync
# --- Non-blocking epoll networking builtins ---
.Lcc_net_set_nb:
    xor r14d, r14d; jmp .Lcc_ep_1
.Lcc_net_peer_ipv4:
    call cg_expr_a # rax = fd
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 1f
    # mov rax, -1 (48 C7 C0 FF FF FF FF)
    mov edi, 0xC0C748; call emit_u24
    mov edi, -1; call emit_u32
    jmp .Lce_ret
1:  # sub rsp, 32 (48 83 EC 20); mov dword [rsp+16], 16 (C7 44 24 10 10 00 00 00)
    movabs rdi, 0x102444C720EC8348; call emit_u64
    mov edi, 16; call emit_u32
    # mov rdi, rax (48 89 C7); mov rsi, rsp (48 89 E6); lea rdx, [rsp+16] (48 8D 54 24 10)
    movabs rdi, 0x8D48E68948C78948; call emit_u64; mov edi, 0x102454; call emit_u24
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 21f
    # Linux: mov eax, 52 (B8 34 00 00 00); syscall (0F 05); test rax, rax (48 85 C0); js +6 (78 06)
    movabs rdi, 0x48050F00000034B8; call emit_u64; mov edi, 0x678C085; call emit_u32
    jmp 3f
2:  # macOS: mov eax, 0x0200001F; syscall; jc +6 (72 06)
    movabs rdi, 0x72050F0200001FB8; call emit_u64; mov edi, 0x6; call emit_u8
    jmp 3f
21: # FreeBSD: mov eax, 31; syscall; jc +6 (72 06)
    movabs rdi, 0x72050F0000001FB8; call emit_u64; mov edi, 0x6; call emit_u8
3:  # mov eax, dword [rsp+4] (8B 44 24 04); jmp +7 (EB 07); mov rax, -1 (48 C7 C0 FF FF FF FF); add rsp, 32 (48 83 C4 20)
    mov edi, 0x0424448B; call emit_u32
    mov edi, 0x07EB; call emit_u16
    mov edi, 0xC0C748; call emit_u24; mov edi, -1; call emit_u32
    mov edi, 0x20C48348; call emit_u32
    jmp .Lce_ret
.Lcc_net_local_port:
    call cg_expr_a # rax = fd
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne 1f
    # mov rax, -1 (48 C7 C0 FF FF FF FF)
    mov edi, 0xC0C748; call emit_u24
    mov edi, -1; call emit_u32
    jmp .Lce_ret
1:  # sub rsp, 32 (48 83 EC 20); mov dword [rsp+28], 28 (C7 44 24 1C 1C 00 00 00)
    movabs rdi, 0x1C2444C720EC8348; call emit_u64
    mov edi, 28; call emit_u32
    # mov rdi, rax (48 89 C7); mov rsi, rsp (48 89 E6); lea rdx, [rsp+28] (48 8D 54 24 1C)
    movabs rdi, 0x8D48E68948C78948; call emit_u64; mov edi, 0x1C2454; call emit_u24
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 21f
    # Linux: mov eax, 51 (B8 33 00 00 00); syscall (0F 05); test rax, rax (48 85 C0); js +11 (78 0B)
    movabs rdi, 0x48050F00000033B8; call emit_u64; mov edi, 0xB78C085; call emit_u32
    jmp 3f
2:  # macOS: mov eax, 0x02000020; syscall; jc +11 (72 0B)
    movabs rdi, 0x72050F02000020B8; call emit_u64; mov edi, 0xB; call emit_u8
    jmp 3f
21: # FreeBSD: mov eax, 32; syscall; jc +11 (72 0B)
    movabs rdi, 0x72050F00000020B8; call emit_u64; mov edi, 0xB; call emit_u8
3:  # movzx eax, word [rsp+2] (0F B7 44 24 02); rol ax, 8 (66 C1 C0 08); jmp +7 (EB 07)
    # mov rax, -1 (48 C7 C0 FF FF FF FF); add rsp, 32 (48 83 C4 20)
    movabs rdi, 0xC0C166022444B70F; call emit_u64
    mov edi, 0x07EB08; call emit_u24
    mov edi, 0xC0C748; call emit_u24; mov edi, -1; call emit_u32
    mov edi, 0x20C48348; call emit_u32
    jmp .Lce_ret
.Lcc_net_ep_create:
    mov edi, 0xBF; call emit_u8; mov edi, 1; call emit_u32
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call emit_call_helper2
    jmp .Lce_ret
.Lcc_net_ep_del:
    mov r14d, 4; jmp .Lcc_ep_2
.Lcc_net_ep_add:
    mov r14d, 2; jmp .Lcc_ep_3
.Lcc_net_ep_mod:
    mov r14d, 3; jmp .Lcc_ep_3
.Lcc_ep_1:
    call cg_expr_a
    call emit_mov_rsi_rax  # mov rsi, rax
    call emit_mov_edi_r14
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call emit_call_helper2
    jmp .Lce_ret
.Lcc_ep_2:
    call cg_first_arg_push  # push a1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5EC28948; call emit_u32  # mov rdx, rax ; pop rsi
    call emit_mov_edi_r14
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call emit_call_helper2
    jmp .Lce_ret
.Lcc_ep_3:
    call cg_first_arg_push  # push a1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13_push  # push a2
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5E; call emit_u8  # mov rcx, rax ; pop rdx ; pop rsi
    call emit_mov_edi_r14
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call emit_call_helper2
    jmp .Lce_ret
.Lcc_net_ep_wait:
    # (ep: i64, outFds: i64[], timeoutMs: i64) -> HELPER_NET_EPOLL(5, ep, ptr, len, timeoutMs)
    call cg_first_arg_push  # push ep
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lcc_push_u8buf      # pushes ptr, then len
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    movabs rdi, 0x5BF5E5A59C08949; call emit_u64; xor edi, edi; call emit_u24  # mov r8, rax (timeout) ; pop rcx (len) ; pop rdx (ptr) ; pop rsi (ep)
    mov edi, HELPER_NET_EPOLL; mov esi, HBIT2_NET_EPOLL; call emit_call_helper2
    jmp .Lce_ret

# --- Concurrency ("sync") builtins -> HELPER_SYNC_OP(rdi=op, rsi=a1, rdx=a2, rcx=a3) ---
.Lcc_sync_spawn:
    # arg in NODE_OFF_A -> rdx; worker fn_idx in NODE_OFF_AUX -> lea rsi, [rip + fn]
    call cg_expr_a
    mov edi, 0x48C28948; call emit_u32; mov edi, 0x358D; call emit_u16  # mov rdx, rax ; lea rsi, [rip + 0]
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; call patch_add_plain
    mov edi, 0xFF31C931; call emit_u32  # xor ecx, ecx (single-arg) ; xor edi, edi (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret
.Lcc_sync_0:
    # op = ebx - BUILTIN_SYNC_SPAWN
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call emit_mov_edi_r14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret
.Lcc_sync_1:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call cg_expr_a
    call emit_mov_rsi_rax  # mov rsi, rax
    call emit_mov_edi_r14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret
.Lcc_sync_2:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call cg_first_arg_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5EC28948; call emit_u32  # mov rdx, rax ; pop rsi
    call emit_mov_edi_r14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret
.Lcc_sync_3:
    lea r14d, [ebx - BUILTIN_SYNC_SPAWN]
    call cg_first_arg_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5E; call emit_u8  # mov rcx, rax ; pop rdx ; pop rsi
    call emit_mov_edi_r14
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret
.Lcc_sync_chan_recv:
    # HELPER_SYNC_OP(14, ch, &out_opt) -> rax = &out_opt
    call cg_expr_a
    call emit_mov_rsi_rax  # mov rsi, rax (ch)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rdx  # rdx = &out_opt
    mov edi, 0xBF; call emit_u8; mov edi, 14; call emit_u32
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret

# x86 bare-metal port I/O: inb/inw/inl(port: u16) -> mov edx, eax; [xor eax, eax;] in al/ax/eax, dx (#808)
.Lcc_inb:
    call cg_expr_a
    mov edi, 0xC031C289; call emit_u32; mov edi, 0xEC; call emit_u8
    jmp .Lce_ret
.Lcc_inw:
    call cg_expr_a
    mov edi, 0xC031C289; call emit_u32; mov edi, 0xED66; call emit_u16
    jmp .Lce_ret
.Lcc_inl:
    call cg_expr_a
    mov edi, 0xEDC289; call emit_u24        # mov edx, eax ; in eax, dx (zero-extends eax -> rax)
    jmp .Lce_ret

# x86 bare-metal port I/O: outb/outw/outl(port: u16, val: u8/u16/u32): void -> out dx, al/ax/eax (#808)
.Lcc_outb:
    mov r14d, 0xEE5A; mov r15d, 2; jmp .Lcc_out_common
.Lcc_outw:
    mov r14d, 0xEF665A; mov r15d, 3; jmp .Lcc_out_common
.Lcc_outl:
    mov r14d, 0xEF5A; mov r15d, 2
.Lcc_out_common:
    call cg_first_arg_push  # push port
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # al/ax/eax = val
    mov edi, r14d
    cmp r15d, 3; je 1f
    call emit_u16                           # pop rdx ; out dx, al/eax
    jmp .Lce_ret
1:  call emit_u24                           # pop rdx ; out dx, ax
    jmp .Lce_ret

# asm_dotbyte(rdi=item, rsi=length) -> eax = value of `.byte N` or `.byte 0xNN`,
# -1 when the item is something else, -2 when the value is missing, wrong or above 255
.global asm_dotbyte
asm_dotbyte:
    mov eax, -1
    cmp rsi, 6; jb 9f
    push rdi; push rsi
    mov esi, 6; lea rdx, [rip + .Lasm_dotbyte]; call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax; mov eax, -1; jz 9f
    add rdi, 6; sub rsi, 6
    mov eax, -2
1:  test rsi, rsi; jz 9f
    cmp byte ptr [rdi], 32; je 10f
    cmp byte ptr [rdi], 9; jne 2f
10: inc rdi; dec rsi; jmp 1b
2:  xor ecx, ecx
    mov r8d, 10                             # base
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
    imul ecx, r8d
    add ecx, edx
    cmp ecx, 255; ja 9f
    inc rdi; dec rsi; jnz 3b
    mov eax, ecx
9:  ret

# Inline assembly: asm("cli; hlt") / asm(".byte 0x90") on x86_64
.Lcc_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]   # str ptr
    mov r15, qword ptr [r13 + NODE_OFF_B]   # str len
    xor ebx, ebx                            # pos
.Lca_loop:
    cmp rbx, r15; jae .Lce_ret
    # Skip whitespace and separators (';', '\n', '\r', ' ', '\t')
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lca_loop
2:  mov r8, rbx                             # item start
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx                             # item end (trim trailing spaces/tabs)
5:  cmp r9, r8; jbe .Lca_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8                # slice (rdi, rsi)
    push rdi; push rsi
    call asm_dotbyte
    pop rsi; pop rdi
    cmp eax, -1; je .Lca_tab_scan
    test eax, eax; js .Lca_bad_byte
    mov edi, eax; call emit_u8
    jmp .Lca_loop
.Lca_tab_scan:
    push rdi; push rsi
    lea r13, [rip + .Lasm_x64_tab]
.Lca_tloop:
    mov rdx, qword ptr [r13]
    test rdx, rdx; jz .Lca_tmiss
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz .Lca_thit
    add r13, 16; jmp .Lca_tloop
.Lca_thit:
    add rsp, 16
    movzx ecx, byte ptr [r13 + 8]           # byte len
    lea rdi, [r13 + 9]
    mov esi, ecx
    call emit_bytes
    jmp .Lca_loop
.Lca_tmiss:
    add rsp, 16
.Lca_bad:
    mov edi, TEXT_ERR_ASM_X64
    call text_err
    inc qword ptr [rip + g_err_count]
    jmp .Lce_ret
.Lca_bad_byte:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lasm_err_byte]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    jmp .Lce_ret

SEC_RODATA
.Lasm_err_byte: .asciz "error[E0501]: inline asm `.byte` value must be an integer in range 0..255\n"
SEC_TEXT

.Lce_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Linux net.recv and net.udpRecv share the same receive helpers. Only
# opt-in TCP reads get a nonzero probe budget, passed in volatile r10d.
cg_emit_recv_probes:
    mov rsi, qword ptr [rip + g_tcp_spin]
    test rsi, rsi; jz 2f
    cmp rsi, -1; jne 3f
    mov esi, 1                              # enable adaptive TCP helper
3:  cmp edi, BUILTIN_NET_RECV; je 1f
    xor esi, esi
1:  mov edi, 10
    jmp emit_mov_hw_imm
2:  ret

# edi = distance back to the Linux read sequence. xor rax,rax; syscall
# and call rel32 are both five bytes, so local branches need no fixup.
cg_patch_tcp_read:
    cmp qword ptr [rip + g_tcp_spin], 0; je 1f
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rdi
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], 0xE8
    or qword ptr [rip + g_used_helpers2], HBIT2_TCP_READ
    lea edi, [rax + 1]
    mov esi, PATCH_HELPER
    mov edx, HELPER_TCP_READ
    xor ecx, ecx
    jmp patch_add
1:  ret

# Coalesce a final send or a header/body pair with TCP FIN. Require
# the same immutable TCP descriptor throughout, with no intervening
# evaluation that could block, trap, or consume a reply before close.
cg_tcp_send_flags:
    mov r8d, 0x4000                         # MSG_NOSIGNAL
    mov rax, qword ptr [rip + cg_list_stmt]
    test rax, rax; jz .Lts_emit
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; je 1f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lts_emit
1:  mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp rcx, r12; jne .Lts_emit
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lts_emit
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Lts_emit
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdx], 0; jne .Lts_emit
    mov rcx, qword ptr [rip + cg_var_init]
    mov rcx, qword ptr [rcx + rdx * 8]
    test rcx, rcx; jz .Lts_emit
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lts_emit
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_NET_TCP_ACCEPT; je 2f
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_NET_TCP_CONNECT; jne .Lts_emit

2:  xor r9d, r9d                            # at most one more send
.Lts_next:
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, -1; jne .Lts_check
    # At the end of an if arm only a shared close can complete the pair.
    mov rax, qword ptr [rip + cg_list_after]
    mov r9d, 1
    cmp rax, -1; je .Lts_emit
.Lts_check:
    cmp rax, qword ptr [rip + cg_sdc_stop_stmt]; je .Lts_emit
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lts_emit
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lts_emit
    mov r10d, dword ptr [rcx + NODE_OFF_SYM]
    cmp r10d, BUILTIN_NET_CLOSE; je 3f
    cmp r10d, BUILTIN_NET_SEND; jne .Lts_emit
3:  mov rcx, qword ptr [rcx + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lts_emit
    cmp edx, dword ptr [rcx + NODE_OFF_SYM]; jne .Lts_emit
    cmp r10d, BUILTIN_NET_CLOSE; je 4f
    test r9d, r9d; jnz .Lts_emit
    inc r9d
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_STR; je .Lts_next
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; je .Lts_next
    jmp .Lts_emit
4:  or r8d, 0x8000                          # MSG_MORE
.Lts_emit:
    mov edi, 0xBA41; call emit_u16  # mov r10d, imm32
    mov edi, r8d; jmp emit_u32

# cg_net_arg_reg(rdi=node) -> nonnegative callee-saved register ID or -1.
# Set SF for the caller. Spills and indirect variables use normal evaluation.
cg_net_arg_reg:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS; jae 1f
    call cg_var_type
    test eax, VMETA_BYREF; jnz 1f
    call cg_get_var_loc
    cmp eax, 4
    jl 1f
    test eax, eax
    ret
1:  mov eax, -1
    test eax, eax
    ret

# cg_patch_darwin_sys(rdi=code_off of `mov eax, imm32`, esi=darwin_sysnum)
# Also patches FreeBSD x86_64 by stripping the 0x02000000 Darwin class prefix
# (exit=1, read=3, write=4 match identically between Darwin and FreeBSD).
cg_patch_darwin_sys:
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    and esi, 0x00FFFFFF
2:  mov rax, qword ptr [rip + g_code_buf]
    mov dword ptr [rax + rdi + 1], esi
1:  ret

