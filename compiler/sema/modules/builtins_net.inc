# compiler/sema/modules/builtins_net.inc — Builtins: net (TCP/UDP/epoll/kqueue/peer)
# Check the operation before dispatching to signatures shared with fs,
# sync and os. Pure byte helpers do not require a socket implementation.
.Lsbn_windows:
    # These two runtime bundles and cpuCount require POSIX helpers on
    # ARM64. Keep check and build in agreement until Windows ports exist.
    cmp eax, TARGET_WINDOWS_ARM64
    jne 1f
    cmp ebx, BUILTIN_OS_CPU_COUNT
    je .Lsbn_no_windows_api
    lea ecx, [rbx - BUILTIN_CRYPTO_SHA256]
    cmp ecx, BUILTIN_CRYPTO_MD5_B - BUILTIN_CRYPTO_SHA256
    jbe .Lsbn_no_windows_api
    lea ecx, [rbx - BUILTIN_PROD_BASE]
    cmp ecx, BUILTIN_PROD_LAST - BUILTIN_PROD_BASE
    jbe .Lsbn_no_windows_api
1:
    cmp ebx, BUILTIN_OS_KILL;        je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_SHUTDOWN;   je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_UDP_RECV_FROM;  je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_UDP_SEND_BYTES; je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_UDP_RECV_BATCH; je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_UDP_SEND_BATCH; je .Lsbn_no_windows_api
    lea ecx, [rbx - BUILTIN_NET_SET_NONBLOCK]
    cmp ecx, BUILTIN_NET_EPOLL_WAIT - BUILTIN_NET_SET_NONBLOCK
    jbe .Lsbn_no_windows_api
    lea ecx, [rbx - BUILTIN_NET_RESOLVE]
    cmp ecx, BUILTIN_NET_UDP_RECV6 - BUILTIN_NET_RESOLVE
    jbe .Lsbn_no_windows_api
    # Only Windows x64 has WinSock helpers. waitReadable and recvBytes
    # have their own target diagnostics below.
    cmp eax, TARGET_WINDOWS_X64; je .Lse_builtin_args
    cmp ebx, BUILTIN_NET_SEND_BYTES; je .Lsbn_no_windows_api
    cmp ebx, BUILTIN_NET_TCP_LISTEN_REUSE; je .Lsbn_no_windows_api
    lea ecx, [rbx - BUILTIN_NET_TCP_LISTEN]
    cmp ecx, BUILTIN_NET_UDP_RECV - BUILTIN_NET_TCP_LISTEN
    ja .Lse_builtin_args
.Lsbn_no_windows_api:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_win_api_title]
    lea rcx, [rip + .Le_win_api_cause]
    lea r8, [rip + .Le_win_api_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_builtin_args

# (port: i64) OR (ip: str, port: i64) -> i64
.Lsbn_listen_bind:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1
    je .Lsbn_i64_1
    cmp r13d, 2
    je .Lsbn_str_i64
    jmp .Lse_arity_err_bi

# (a: i64) -> i64
.Lsbn_accept:
    # A parallel accept loop can move the body to a separate worker frame.
    mov qword ptr [rip + g_recv_used], 1
.Lsbs_i64_1:
.Lsbn_i64_1:
    call .Lsbf_check_hosted
.Lsbn_i64_1_unchecked:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.epollCreate(): i64 / sync.mutexNew(): i64
.Lsbs_i64_0:
.Lsbn_i64_0:
    call .Lsbf_check_hosted
.Lsbn_i64_0_unchecked:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbn_wait:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64;        je .Lsbn_socket_args
    cmp rax, TARGET_OBJ;           je .Lsbn_socket_args
    cmp rax, TARGET_LINUX_ARM64;   je .Lsbn_socket_args
    cmp rax, TARGET_MACOS_X64;     je .Lsbn_socket_args
    cmp rax, TARGET_MACOS_ARM64;   je .Lsbn_socket_args
    cmp rax, TARGET_FREEBSD_X64;   je .Lsbn_socket_args
    cmp rax, TARGET_FREEBSD_ARM64; je .Lsbn_socket_args
    cmp rax, TARGET_WINDOWS_X64;   je .Lsbn_socket_args
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_wait_title]
    lea rcx, [rip + .Le_wait_cause]
    cmp ebx, BUILTIN_NET_RECV_BYTES; jne 1f
    lea rdx, [rip + .Le_recv_bytes_title]
    lea rcx, [rip + .Le_recv_bytes_cause]
1:  lea r8, [rip + .Le_wait_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsbn_socket_args:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_NET_RECV_BYTES
    jne .Lsbn_i64_2_unchecked
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lsbf_mut_bytes

# net.sendBytes(fd: i64, buf: readonly u8[], len: i64): i64
.Lsbn_send_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.copyBytes(dst: u8[], dstOff: i64, src: readonly u8[], len: i64): i64
.Lsbn_copy_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.findHeaderEnd(buf: readonly u8[], start: i64, limit: i64): i64
.Lsbn_find_hdr:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.udpRecvFrom(fd: i64, buf: u8[], peer: u8[]): i64
.Lsbn_udp_recv_from:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov eax, TY_I64
    jmp .Lse_ret

# net.udpSendToBytes(fd: i64, buf: readonly u8[], len: i64, peer: readonly u8[]): i64
.Lsbn_udp_send_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov eax, TY_I64
    jmp .Lse_ret

# net.udpRecvBatch(fd: i64, bufs: u8[], peers: u8[], lens: i64[], stride: i64): i64
.Lsbn_udp_recv_batch:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 5; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 3f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
3:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.udpSendBatch(fd: i64, bufs: readonly u8[], peers: readonly u8[], lens: readonly i64[], count: i64, stride: i64): i64
.Lsbn_udp_send_batch:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 6; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 2f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 3f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 3f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
3:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.readU32BE(buf: readonly u8[], off: i64): i64
.Lsbn_read_u32be:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.writeU32BE(buf: u8[], off: i64, val: i64): void
.Lsbn_write_u32be:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# net.eqBytes(buf: readonly u8[], offA: i64, offB: i64, len: i64): bool
.Lsbn_eq_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# (a: i64, b: i64) -> i64
.Lsbs_i64_2:
.Lsbn_i64_2:
    call .Lsbf_check_hosted
.Lsbn_i64_2_unchecked:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (a: i64, b: i64, c: i64) -> i64
.Lsbn_i64_3:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# net.epollWait(ep: i64, outFds: i64[], timeoutMs: i64): i64
.Lsbn_epoll_wait:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1: outFds
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 10f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
10: cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT] # arg2: timeoutMs
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# sync void(i64) / void(i64, i64) / bool(i64, i64) / bool(i64, i64, i64) / i64?(i64)
.Lsbs_void_1:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret
.Lsbs_void_2:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret
.Lsbs_bool_2:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbs_bool_3:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbs_chan_recv:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# sync.spawn(workerFn, arg: i64): i64 — safe compile-time checked OS thread spawn!
.Lse_bi_sync_spawn:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SYNC_SPAWN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg0: workerFn ident
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_fp_bad
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1: i64 arg
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    push rax
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    pop rcx
    test rax, rax; js .Lse_fp_undef
    cmp rax, 0x10000; jae .Lse_fp_undef
    mov rdx, rax; shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE
    jnz .Lse_fp_bad
    cmp dword ptr [rdx + FN_OFF_NPARAMS], 1; jne .Lse_fp_bad
    cmp byte ptr [rdx + FN_OFF_PTYPES], TY_I64; jne .Lse_fp_bad
    cmp dword ptr [rdx + FN_OFF_RET_TYPE], TY_I64; jne .Lse_fp_bad
    inc dword ptr [rdx + FN_OFF_CALLED]
    mov dword ptr [r12 + NODE_OFF_AUX], eax # worker fn_idx
    mov qword ptr [r12 + NODE_OFF_A], r14   # replace arg list with arg1
    mov qword ptr [r12 + NODE_OFF_B], 0
    mov rdi, r14; call sema_expr
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (ip: str, port: i64) -> i64
.Lsbn_str_i64:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, data: str) -> i64
.Lsbn_i64_str:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, maxBytes: i64) -> str
.Lsbn_recv:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_recv_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# (fd: i64, ip: str, port: i64, msg: str) -> i64
.Lsbn_udp_sendto:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

