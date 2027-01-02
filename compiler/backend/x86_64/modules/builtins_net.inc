# compiler/backend/x86_64/modules/builtins_net.inc — Builtins: net (TCP/UDP)
.Lcc_net_wait:
    mov r14d, HELPER_NET_WAIT
    mov r15d, HBIT2_NET_WAIT
.Lcc_net_2arg_common:
    call cg_emit_net_args
    mov rbx, rax
    jmp .Lcc_net_args_ready

# r12 = two-argument network or string call. Return the second argument's
# node index in rax for callers that inspect a constant length or payload.
cg_emit_net_args:
    push rbx; push r13; sub rsp, 8
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    # Only bypass the evaluation stack for two simple, register-safe operands.
    mov rdi, rax
    call cg_net_arg_reg
    js .Lcc_net_eval
    mov r13d, eax
    mov rdi, rbx; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT
    je .Lcc_net_imm
    call cg_net_arg_reg
    js .Lcc_net_eval
    mov esi, eax; mov edi, 1; call emit_mov_abi_from_reg
    jmp .Lcc_net_reg0
.Lcc_net_imm:
    mov rsi, qword ptr [rdi + NODE_OFF_A]
    mov eax, esi
    cmp rax, rsi
    jne .Lcc_net_eval
    mov edi, 0xBE; call emit_u8             # mov esi, imm32
    mov edi, esi; call emit_u32
.Lcc_net_reg0:
    xor edi, edi; mov esi, r13d; call emit_mov_abi_from_reg
    jmp .Lcc_net_args_done
.Lcc_net_eval:
    call cg_expr_a_push  # push rax (arg0)
    mov rdi, rbx; call cg_expr_to_rsi  # mov rsi, rax ; pop rdi (arg0)
.Lcc_net_args_done:
    mov rax, rbx
    add rsp, 8; pop r13; pop rbx
    ret
.Lcc_net_args_ready:
    cmp r14d, HELPER_NET_WAIT; jne 2f
    mov edi, r14d; mov esi, r15d; call emit_call_helper2
    jmp .Lce_ret
2:
    cmp r14d, HELPER_NET_SEND
    jne .Lcc_net_call
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    call cg_tcp_send_flags
1:  # Pass edx = byte count, or -1 for a runtime C string scan.
    mov rdi, rbx; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_known_cstr_len
    test eax, eax
    js .Lcc_net_dynamic
    mov ebx, eax
    call emit_mov_edx_op             # mov edx, imm32
    mov edi, ebx; call emit_u32
    jmp .Lcc_net_call

# cg_known_cstr_len(rdi=argument node) -> eax = length or -1. Only follow
# immutable initializers whose address cannot have been used to rebind them.
cg_known_cstr_len:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_STR
    je .Lknown_literal
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne .Lunknown_len
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
cg_known_binding_len:
    cmp eax, CG_MAX_VARS; jae .Lunknown_len
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne .Lunknown_len
    mov rcx, qword ptr [rip + cg_var_init]
    mov rdi, qword ptr [rcx + rax * 8]
    test rdi, rdi; jz .Lunknown_len
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_STR
    jne .Lunknown_len
.Lknown_literal:
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    mov rdx, rdi
    xor eax, eax
    test rcx, rcx
    jz 1f
    repne scasb
    jne 1f
    dec rdi                                 # first NUL ends the payload
1:  mov rax, rdi
    sub rax, rdx
    ret
.Lunknown_len:
    mov eax, -1
    ret
.Lcc_net_dynamic:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64;   je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 1f
    # The hosted length helper scans aligned blocks up to the first NUL.
    # It preserves the payload in rsi and the send flags in r10 on both
    # TARGET_X86_64 and TARGET_OBJ (matching .Lcg_nh_sn -> .Llin_sn_start).
    mov edi, 0xF7894857; call emit_u32      # push rdi; mov rdi, rsi
    mov edi, HELPER_STR_LEN; call cg_helper_direct
    mov edi, 0x5FC28948; call emit_u32      # mov rdx, rax; pop rdi
    jmp .Lcc_net_call
1:
    mov edi, 0xFFCA83; call emit_u24  # or edx, -1
.Lcc_net_call:
    cmp r14d, HELPER_NET_RECV
    jne .Lcc_net_helper
    # A discarded small read can use a private stack buffer on Linux.
    # Require the entire RHS to be this call and the binding to be dead.
    # Nested uses, variable limits and larger buffers keep the ring helper.
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lcc_net_helper
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_emit_recv_probes
    mov rax, qword ptr [rip + cg_list_stmt]
    test rax, rax; jz .Lcc_net_helper
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_EXPR_STMT; je 1f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; jne .Lcc_net_helper
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, CG_MAX_VARS; jae .Lcc_net_helper
    mov rcx, qword ptr [rip + cg_var_loc]
    cmp dword ptr [rcx + rdx * 4], -0x1000000; jne .Lcc_net_helper
1:  mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp rax, r12; jne .Lcc_net_helper
    mov rax, rbx
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lcc_net_helper
    mov rax, qword ptr [rax + NODE_OFF_A]
    dec rax
    cmp rax, 4095; ja .Lcc_net_helper
    lea rdi, [rip + .Llin_read_drop]
    mov esi, .Llin_read_drop_end - .Llin_read_drop
    call emit_bytes
    mov edi, .Llin_read_drop_end - .Llin_read_drop_sys; call cg_patch_tcp_read
    jmp .Lce_ret
.Lcc_net_helper:
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lcc_net_helper_call
    cmp r14d, HELPER_NET_TCP_ACCEPT
    jne 1f
    lea rdi, [rip + .Llin_ta_inl]; mov esi, .Llin_ta_inl_end - .Llin_ta_inl; call emit_bytes
    jmp .Lce_ret
1:  cmp r14d, HELPER_NET_CLOSE
    jne .Lcc_net_helper_call
    lea rdi, [rip + .Llin_cl_inl]; mov esi, .Llin_cl_inl_end - .Llin_cl_inl; call emit_bytes
    jmp .Lce_ret
.Llin_ta_inl:
    mov rax, -1
    cmp rdi, 0x7fffffff; ja 95f
    xor esi, esi; xor edx, edx; mov eax, 43; syscall
95:
.Llin_ta_inl_end:
.Llin_cl_inl:
    mov rax, -1
    cmp rdi, 0x7fffffff; ja 95f
    mov eax, 3; syscall
95:
.Llin_cl_inl_end:
.Lcc_net_helper_call:
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_listen:
    mov r14d, HELPER_NET_TCP_LISTEN
    mov r15d, HBIT_NET_TCP_LISTEN
    jmp .Lcc_net_lb_common
.Lcc_net_listen_reuse:
    mov r14d, HELPER_NET_TCP_LISTEN
    mov r15d, HBIT_NET_TCP_LISTEN
    jmp .Lcc_net_lb_common
.Lcc_net_udp_bind:
    mov r14d, HELPER_NET_UDP_BIND
    mov r15d, HBIT_NET_UDP_BIND
.Lcc_net_lb_common:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lcc_net_lb_2arg
    # 1-arg: (port) -> rdi = port, rsi = 0 (0.0.0.0), edx = reuse (0 or 1)
    call cg_expr_a_to_rdi  # mov rdi, rax
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_TCP_LISTEN_REUSE
    je 10f
    mov edi, 0xD231; call emit_u16          # xor edx, edx
    jmp 1f
10: mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32 # mov edx, 1
1:  mov edi, 0xF631; call emit_u16  # xor esi, esi
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret
.Lcc_net_lb_2arg:
    # 2-arg: (ip_str, port) -> parse_ipv4(ip) -> rsi, port -> rdi, reuse -> edx
    mov r13, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_r13
    call emit_mov_rdi_rax  # mov rdi, rax
    mov edi, HELPER_NET_PARSE_IPV4; mov esi, HBIT_NET_PARSE_IPV4; call emit_call_helper
    call emit_push_rax                     # push rax (ip_net)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    call emit_mov_rdi_rax  # mov rdi, rax (port)
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_TCP_LISTEN_REUSE
    je 11f
    mov edi, 0xD231; call emit_u16          # xor edx, edx
    jmp 1f
11: mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32 # mov edx, 1
1:  mov edi, 0x5E; call emit_u8                     # pop rsi (ip_net)
    mov edi, r14d; mov esi, r15d; call emit_call_helper
    jmp .Lce_ret

.Lcc_net_accept:
    mov r14d, HELPER_NET_TCP_ACCEPT
    mov r15d, HBIT_NET_TCP_ACCEPT
    jmp .Lcc_net_1arg_common
.Lcc_net_close:
    mov r14d, HELPER_NET_CLOSE
    mov r15d, HBIT_NET_CLOSE
.Lcc_net_1arg_common:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_net_arg_reg
    js 1f
    mov esi, eax; xor edi, edi; call emit_mov_abi_from_reg
    jmp .Lcc_net_call
1:  call cg_expr_a_to_rdi  # mov rdi, rax
    jmp .Lcc_net_call

.Lcc_net_connect:
    mov r14d, HELPER_NET_TCP_CONNECT
    mov r15d, HBIT_NET_TCP_CONNECT
    jmp .Lcc_net_2arg_common
.Lcc_net_send:
    mov r14d, HELPER_NET_SEND
    mov r15d, HBIT_NET_SEND
    jmp .Lcc_net_2arg_common
.Lcc_net_recv:
    mov r14d, HELPER_NET_RECV
    mov r15d, HBIT_NET_RECV
    jmp .Lcc_net_2arg_common

.Lcc_net_udp_sendto:
    # (fd, ip, port, msg) -> rdi, rsi, rdx, rcx
    call cg_first_arg_push  # push fd
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13_push  # push ip
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13_push  # push port
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5F5E; call emit_u16  # mov rcx, rax (msg) ; pop rdx (port) ; pop rsi (ip) ; pop rdi (fd)
    mov edi, HELPER_NET_UDP_SENDTO; mov esi, HBIT_NET_UDP_SENDTO; call emit_call_helper
    jmp .Lce_ret

