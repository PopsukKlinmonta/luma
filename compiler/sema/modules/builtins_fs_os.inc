# compiler/sema/modules/builtins_fs_os.inc — Builtins: fs & os (file/dir/exec/strArena)
# Target capability bitmasks (TMASK_*) are defined in compiler/sema/sema.s before all module includes.

# .Lsbf_check_mask(edi=allowed_target_mask): reports E0501 if current g_target is unsupported
.Lsbf_check_mask:
    mov rcx, qword ptr [rip + g_target]
    cmp rcx, 23
    jae .Lsbf_freestand
    mov eax, 1
    shl eax, cl
    test edi, eax
    jz .Lsbf_freestand
    ret
.Lsbf_check_hosted:
    mov edi, TMASK_FULL64_HOSTED
    jmp .Lsbf_check_mask
.Lsbf_check_basic_hosted:
    mov edi, TMASK_BASIC_HOSTED
    jmp .Lsbf_check_mask
.Lsbf_check_posix:
    mov edi, TMASK_POSIX64
    jmp .Lsbf_check_mask
.Lsbf_check_net:
    mov edi, TMASK_NET
    jmp .Lsbf_check_mask
.Lsbf_check_epoll:
    mov edi, TMASK_EPOLL
    jmp .Lsbf_check_mask
.Lsbf_check_alloc:
    mov edi, TMASK_FULL64_ALLOC
    jmp .Lsbf_check_mask
.Lsbf_check_basic_alloc:
    mov edi, TMASK_BASIC_ALLOC
    jmp .Lsbf_check_mask
.Lsbf_check_rv64:
    mov edi, TMASK_RV_AND_64
    jmp .Lsbf_check_mask
.Lsbf_freestand:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    # net.* builtins
    cmp eax, BUILTIN_NET_TCP_LISTEN; jb 1f
    cmp eax, BUILTIN_NET_UDP_RECV; jbe .Lsbf_fs_net
1:  cmp eax, BUILTIN_NET_SET_NONBLOCK; jb 2f
    cmp eax, BUILTIN_NET_EPOLL_WAIT; jbe .Lsbf_fs_net
2:  cmp eax, BUILTIN_NET_WAIT; jb 3f
    cmp eax, BUILTIN_NET_TCP_LISTEN_REUSE; jbe .Lsbf_fs_net
3:  cmp eax, BUILTIN_NET_COPY_BYTES; jb 4f
    cmp eax, BUILTIN_NET_UDP_SEND_BATCH; jbe .Lsbf_fs_net
4:  cmp eax, BUILTIN_NET_PEER_IPV4; je .Lsbf_fs_net
    cmp eax, BUILTIN_NET_LOCAL_PORT; je .Lsbf_fs_net
    cmp eax, BUILTIN_NET_COPY_RANGE; je .Lsbf_fs_net
    cmp eax, BUILTIN_NET_READ_U32LE; jb 41f
    cmp eax, BUILTIN_NET_WRITE_U16BE; jbe .Lsbf_fs_net
41: cmp eax, BUILTIN_NET_SHUTDOWN; je .Lsbf_fs_net
    cmp eax, BUILTIN_NET_UDP_SEND_BYTES6; je .Lsbf_fs_net
    cmp eax, BUILTIN_NET_RESOLVE; jb 5f
    cmp eax, BUILTIN_NET_UDP_RECV6; jbe .Lsbf_fs_net
    # sync.* builtins
5:  cmp eax, BUILTIN_SYNC_SPAWN; jb 6f
    cmp eax, BUILTIN_SYNC_CHAN_FREE; jbe .Lsbf_fs_sync
    # Heap collections (Vec / Map / Set / StringBuilder)
6:  cmp eax, BUILTIN_VEC_NEW; je .Lsbf_fs_coll
    cmp eax, BUILTIN_VEC_ZEROED; je .Lsbf_fs_coll
    cmp eax, BUILTIN_SB_NEW; je .Lsbf_fs_coll
    # fs.* and os.* builtins
    cmp eax, BUILTIN_FS_READ_FILE; jb 7f
    cmp eax, BUILTIN_OS_EXIT; jbe .Lsbf_fs_fsos
7:  cmp eax, BUILTIN_FS_READ_LINE; je .Lsbf_fs_fsos
    cmp eax, BUILTIN_FS_READ_BYTES; jb 8f
    cmp eax, BUILTIN_OS_ARG_STR; jbe .Lsbf_fs_fsos
8:  cmp eax, BUILTIN_FS_MKDIR; jb 9f
    cmp eax, BUILTIN_OS_EXEC_OUT; jbe .Lsbf_fs_fsos
9:  cmp eax, BUILTIN_OS_FORK; je .Lsbf_fs_fsos
    cmp eax, BUILTIN_FS_OPEN_READ; jb 10f
    cmp eax, BUILTIN_FS_CLOSE; jbe .Lsbf_fs_fsos
10: cmp eax, BUILTIN_OS_STR_MARK; jb 11f
    cmp eax, BUILTIN_OS_PTR_TO_STR; jbe .Lsbf_fs_fsos
11: cmp eax, BUILTIN_OS_CPU_COUNT; jb .Lsbf_fs_other
    cmp eax, BUILTIN_OS_TEMP_DIR; jbe .Lsbf_fs_fsos
.Lsbf_fs_other:
    lea rdx, [rip + .Le_bi_tgt_title]
    lea rcx, [rip + .Le_bi_tgt_cause]
    lea r8, [rip + .Le_bi_tgt_help]
    jmp .Lsbf_fs_emit
.Lsbf_fs_net:
    lea rdx, [rip + .Le_net_tgt_title]
    lea rcx, [rip + .Le_net_tgt_cause]
    lea r8, [rip + .Le_net_tgt_help]
    jmp .Lsbf_fs_emit
.Lsbf_fs_sync:
    lea rdx, [rip + .Le_sync_tgt_title]
    lea rcx, [rip + .Le_sync_tgt_cause]
    lea r8, [rip + .Le_sync_tgt_help]
    jmp .Lsbf_fs_emit
.Lsbf_fs_coll:
    lea rdx, [rip + .Le_coll_tgt_title]
    lea rcx, [rip + .Le_coll_tgt_cause]
    lea r8, [rip + .Le_coll_tgt_help]
    jmp .Lsbf_fs_emit
.Lsbf_fs_fsos:
    lea rdx, [rip + .Le_fsos_title]
    lea rcx, [rip + .Le_fsos_cause]
    lea r8, [rip + .Le_fsos_help]
.Lsbf_fs_emit:
    # Keep the exact target in E0501 even when sema diagnoses it before lowering.
    push rdi
    mov edi, dword ptr [rip + g_target]
    call target_name
    pop rdi
    xor r9d, r9d
    call diag_report_fn
    ret

# fs.readFile(path: str): Result<str, i64>
.Lsbf_read_file:
    call .Lsbf_check_hosted
    mov edi, TY_STR; mov esi, TY_I64; call result_intern
    mov r15d, eax
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.writeFile(path: str, data: str): Result<i64, i64>
.Lsbf_write_file:
    call .Lsbf_check_basic_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.exists(path: str): bool
.Lsbf_exists:
    call .Lsbf_check_basic_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# fs.remove(path: str): Result<i64, i64>
.Lsbf_remove:
    call .Lsbf_check_basic_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.readLine(): str?
.Lsbf_read_line:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

# fs.listDir(path: str): Vec<str>
.Lsbf_list_dir:
    call .Lsbf_check_hosted
    mov r15d, TY_VEC_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# Persistent byte streams use inline syscalls on Linux x86_64 (x86_64, obj) and FreeBSD x86_64.
.Lsbf_stream_target:
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_stream_title]
    lea rcx, [rip + .Le_stream_cause]
    lea r8, [rip + .Le_stream_help]
    xor r9d, r9d
    call diag_report_fn
1:  ret

.Lsbf_stream_open:
    call .Lsbf_stream_target
    jmp .Lsbj_i64_1str
.Lsbf_stream_close:
    call .Lsbf_stream_target
    jmp .Lsbn_i64_1_unchecked

# fs.read/write(fd, buf, offset, count): i64. Reject non-identifier buffers
# because the backend reads their pointer and length from variable slots.
.Lsbf_stream_io:
    call .Lsbf_stream_target
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr_r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 3f
    cmp ecx, TY_SLICE_BASE + TY_U8; jne 1f
    cmp ebx, BUILTIN_FS_WRITE; je 3f
    jmp .Lsbn_tyerr_r14
1:  cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr_r14
2:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je 4f
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_buf_var_at
    jmp .Lsbf_stream_bounds
3:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lsbf_stream_bounds
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_buf_var_at
    jmp .Lsbf_stream_bounds
4:  cmp ebx, BUILTIN_FS_WRITE; je .Lsbf_stream_bounds
    mov rdi, r14
    call sema_check_buf_mut_arg
.Lsbf_stream_bounds:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr_r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr_r14
    mov eax, TY_I64
    jmp .Lse_ret

# sema_check_buf_mut_arg(rdi=arg_node_idx): verifies a u8[N]/i64[N]/Vec buffer
# passed to a mutating built-in is a mutable named variable (`let`), emitting E0201
# for `const` or E0401 (`sema_err_buf_var_at`) for a non-identifier temporary.
# Preserves all callee-saved registers (rbx, r12, r13, r14, r15).
sema_check_buf_mut_arg:
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 2f
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 1f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    jmp sema_err_immut
2:  mov edi, dword ptr [rax + NODE_OFF_TOK]
    jmp sema_err_buf_var_at
1:  ret

# fs.readBytes(path: str, buf: u8[]): i64
.Lsbf_read_bytes:
    call .Lsbf_check_basic_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr_r14
.Lsbf_mut_bytes:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
.Lsbf_check_mut_bytes:                       # rdi = destination buffer node index
    push rdi
    call sema_expr
    pop rdi
    movzx ecx, al
    # Both backends load the buffer from its variable slot.
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_rb_chk_id
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbf_rb_chk_mut
    cmp ecx, TY_VEC_BASE + TY_U8; je .Lsbf_rb_chk_mut
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_arg_at
    mov eax, TY_I64
    jmp .Lse_ret
.Lsbf_rb_chk_id:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lsbf_rb_ok
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    call sema_err_buf_var_at
    jmp .Lsbf_rb_ok
.Lsbf_rb_chk_mut:
    call sema_check_buf_mut_arg
.Lsbf_rb_ok:
    mov eax, TY_I64
    jmp .Lse_ret

# fs.writeBytes(path: str, buf: readonly u8[], len: i64): i64
# fs.writeExec(path: str, buf: readonly u8[], len: i64): i64
.Lsbf_write_bytes:
    call .Lsbf_check_basic_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    call sema_r14_want_str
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
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Vec<T>.new() / Map<K, V>.new() / Set<T>.new() / inferred .new()
.Lse_bi_vec_new:
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r15b, TY_MAP
    je 10f
    # Also detect inferred `Map.new()` from its token name
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lbi_ty_map]
    call slice_eq_cstr
    test eax, eax
    jnz 10f
    call .Lsbf_check_rv64
    jmp 11f
10: call .Lsbf_check_alloc
11: mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp r15d, TY_UNKNOWN
    je 1f
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
1:  mov eax, r15d
    jmp .Lse_ret

# Vec<T>.zeroed(len: i64): Vec<T>
.Lse_bi_vec_zeroed:
    call .Lsbf_check_alloc
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_want_i64
    cmp eax, -1
    jne 1f
    call sema_err_arg
1:  cmp r15d, TY_UNKNOWN
    je 2f
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
2:  mov eax, r15d
    jmp .Lse_ret

# StringBuilder.new()
.Lse_bi_sb_new:
    call .Lsbf_check_basic_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_SB
    mov edi, TY_SB; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, TY_SB
    jmp .Lse_ret

# Helper: verify receiver expression of NODE_METHOD (r12) is a mutable variable (let / mut param)
.Lse_m_req_mut:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 2f
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 2f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    call sema_err_immut
    ret
2:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_mut_recv_title]
    lea rcx, [rip + .Le_mut_recv_cause]
    lea r8, [rip + .Le_mut_recv_help]
    xor r9d, r9d
    call diag_report_fn
1:  ret

# str.split(delim: str): Vec<str>
.Lse_m_str_split:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SPLIT
    call .Lsbf_check_rv64
    mov r15d, TY_VEC_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# str.trim(): str, str.toUpper(): str, str.toLower(): str, str.replace(from, to): str
.Lse_m_str_trim:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_upper:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_UPPER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_lower:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LOWER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_replace:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_REPLACE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; call sema_want_str
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; jne 2f
1:  call sema_err_arg
2:  mov eax, TY_STR; jmp .Lse_ret

.Lse_m_str_trim_start:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM_START
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_trim_end:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM_END
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_repeat:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_REPEAT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_pad_start:
    mov eax, BUILTIN_STR_PAD_START; jmp .Lse_m_str_pad
.Lse_m_str_pad_end:
    mov eax, BUILTIN_STR_PAD_END
.Lse_m_str_pad:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_last_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LAST_INDEX_OF
    mov r15d, TY_OPT_BASE + TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r15d; jmp .Lse_ret
.Lse_m_str_char_at:
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_char_code_at:
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_CODE_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64

# Map<K, V> methods (r13d = TY_MAP | (K << 16) | (V << 24))
.Lse_m_map:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_set]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_set
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_get]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_get
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

# Set<T> methods (r13d = TY_SET | (T << 16))
.Lse_m_set:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_add]
    call slice_eq_cstr; test eax, eax; jnz .Lse_ms_add
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

# Normalize -0.0 to +0.0 for f32/f64 Map/Set keys by rewriting `key` -> `key + 0.0` (issue #717)
# edi = key type (TY_F32 or TY_F64 or other); r12 = NODE_METHOD ptr
.Lse_mm_norm_flt_key:
    cmp edi, TY_F32
    je 1f
    cmp edi, TY_F64
    jne 2f
1:  push rbx
    push r13
    mov r13d, edi
    mov edi, NODE_FLOAT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc                         # rax = zero_idx, rdx = zero_ptr
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov qword ptr [rdx + NODE_OFF_A], 0     # +0.0 bit pattern for both f32 and f64
    mov rbx, rax                            # rbx = zero_idx
    mov edi, NODE_BINARY
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc                         # rax = add_idx, rdx = add_ptr
    mov rcx, qword ptr [r12 + NODE_OFF_B]   # old key_idx
    mov r8, rcx
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov r9d, dword ptr [r8 + NODE_OFF_NEXT] # preserve next arg (val for Map.set, -1 otherwise)
    mov dword ptr [r8 + NODE_OFF_NEXT], -1
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov dword ptr [rdx + NODE_OFF_AUX], r13d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov dword ptr [rdx + NODE_OFF_NEXT], r9d
    mov qword ptr [r12 + NODE_OFF_B], rax
    pop r13
    pop rbx
2:  ret

.Lse_mm_set:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_SET
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, r14d; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, r15d; call sema_coerce
    cmp eax, -1; je 1f
    mov edi, r14d; call .Lse_mm_norm_flt_key
    jmp .Lse_ret_void
1:  call sema_err_arg
    jmp .Lse_ret_void

.Lse_mm_get:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_GET
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    add r15d, TY_OPT_BASE                               # V?
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r14d; call .Lse_mm_norm_flt_key
    mov eax, r15d; jmp .Lse_ret

.Lse_mm_has:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_HAS
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r14d; call .Lse_mm_norm_flt_key
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_remove:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_REMOVE
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r14d; call .Lse_mm_norm_flt_key
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_ms_add:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SET_ADD
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r14d; call .Lse_mm_norm_flt_key
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

# Vec<T> methods (r13d = TY_VEC_BASE + elem_ty)
.Lse_m_vec:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_push]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_push
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pop]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_pop
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_cap]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_cap
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_clear
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sort]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_sort
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_reverse]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_reverse
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_fill]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_fill
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sum]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_sum
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_reserve]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_reserve
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_resize]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_resize
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_extend]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_extend
    jmp .Lse_m_unknown

.Lse_mv_push:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_PUSH
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d
    call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

.Lse_mv_pop:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_POP
    mov edi, r13d
    call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov edi, r13d
    call ty_make_opt
    mov r15d, eax
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

.Lse_mv_len:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_LEN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_cap:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CAP
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_isempty:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_IS_EMPTY
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_mv_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

.Lse_mv_sort:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SORT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    cmp eax, TY_I64; je .Lse_ret_void
    cmp eax, TY_U64; je .Lse_ret_void
    cmp eax, TY_F64; je .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sort_elem_title]
    lea rcx, [rip + .Le_sort_elem_cause]
    lea r8, [rip + .Le_sort_elem_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_ret_void

.Lse_mv_reverse:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_REVERSE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

.Lse_mv_fill:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_FILL
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_ret_void

.Lse_mv_sum:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov edi, r13d; call ty_vec_elem
    mov r14d, eax
    cmp r14d, TY_I64; je 1f
    cmp r14d, TY_U64; jne .Lse_mv_sum_fb
1:  mov rcx, qword ptr [rip + g_target]
    cmp rcx, 23; jae .Lse_mv_sum_fb
    mov eax, 1; shl eax, cl
    test eax, TMASK_FULL64_ALLOC
    jz .Lse_mv_sum_fb
2:  mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SUM
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov dword ptr [r12 + NODE_OFF_AUX], r14d
    mov eax, r14d
    jmp .Lse_ret
.Lse_mv_sum_fb:
    mov ebx, 18
    jmp .Lse_m_comb_go

# Vec.reserve(additional: i64): void (#66)
.Lse_mv_reserve:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_RESERVE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_i64
    cmp eax, -1; jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

# Vec.resize(newLen: i64, value: T): void (#66, non-aggregate elements)
.Lse_mv_resize:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_RESIZE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov edi, r13d; call ty_agg_size
    test eax, eax; jnz .Lse_mv_resize_agg
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; call sema_want_i64
    cmp eax, -1; je .Lse_mv_resize_err
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, r13d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
.Lse_mv_resize_err:
    call sema_err_arg
    jmp .Lse_ret_void
.Lse_mv_resize_agg:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_resize_agg_title]
    lea rcx, [rip + .Le_resize_agg_cause]
    lea r8, [rip + .Le_resize_agg_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_ret_void

# Vec.extend(src: readonly T[]): void (#66)
.Lse_mv_extend:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_EXTEND
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov edi, r13d; call ty_vec_elem
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    cmp r13d, TY_F64; ja .Lse_mv_extend_bad
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    lea esi, [r13d + TY_SLICE_BASE]
    call sema_slice_arg
    jmp .Lse_ret_void
.Lse_mv_extend_bad:
    call sema_err_arg
    jmp .Lse_ret_void

# StringBuilder methods (TY_SB)
.Lse_m_sb:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_append]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_append
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_byte]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_byte
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_int]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_int
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_clear
    jmp .Lse_m_unknown

.Lse_msb_append:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_str
    cmp eax, -1; jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

.Lse_msb_app_byte:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_BYTE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

.Lse_msb_app_int:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_INT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_i64
    cmp eax, -1; jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

.Lse_msb_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

# --- Builtin "os" type-checking handlers ---
.Lsbo_argc:
    call .Lsbf_check_basic_hosted
    or qword ptr [rip + g_os_used], 2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.arg(index: i64): str?
.Lsbo_arg:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 2
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.argStr(index: i64): str
.Lsbo_arg_str:
    call .Lsbf_check_basic_hosted
    or qword ptr [rip + g_os_used], 2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# os.env(name: str): str?
.Lsbo_env:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 1
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.strMark(mark: i64[]) / os.strRewind(mark: i64[]): void
.Lsbo_str_scope:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE + TY_I64; je .Lsbo_str_scope_arr
    test eax, TY_FUTURE_FLAG; jnz .Lsbo_str_scope_tyerr
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 1f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbo_str_scope_tyerr
1:  mov eax, TY_VOID
    jmp .Lse_ret
.Lsbo_str_scope_arr:
    mov edx, eax
    shr edx, 16
    cmp edx, 4
    jae 1b
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_str_mark_len_title]
    lea rcx, [rip + .Le_str_mark_len_cause]
    lea r8, [rip + .Le_str_mark_len_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, TY_VOID
    jmp .Lse_ret
.Lsbo_str_scope_tyerr:
    call sema_err_arg
    mov eax, TY_VOID
    jmp .Lse_ret

# os.strAlloc(n: i64): ptr
.Lsbo_str_alloc:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.ptrToStr(p: ptr): str
.Lsbo_ptr_to_str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_STR
    jmp .Lse_ret

# os.fork(): i64
.Lsbo_fork:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_X86_64;      je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_OBJ;         je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_LINUX_ARM64; je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_MACOS_X64;   je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_MACOS_ARM64; je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_FREEBSD_X64; je .Lsbn_i64_0_unchecked
    cmp rax, TARGET_FREEBSD_ARM64; je .Lsbn_i64_0_unchecked
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_fork_title]
    lea rcx, [rip + .Le_fork_cause]
    lea r8, [rip + .Le_fork_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lsbn_i64_0_unchecked

# os.nowMs() / os.pid() (supported on all hosted targets including 32-bit & riscv64)
.Lsbo_now_ms_basic:
    call .Lsbf_check_basic_hosted
    jmp .Lsbo_now_ms_go
# os.cpuCount() / time.nowNs() / time.unixMs() / time.unixSec() (64-bit hosted only)
.Lsbo_now_ms:
    call .Lsbf_check_hosted
.Lsbo_now_ms_go:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.exit(code: i64) / os.sleepMs(ms: i64) (supported on all hosted targets)
.Lsbo_exit_basic:
    call .Lsbf_check_basic_hosted
    jmp .Lsbo_exit_go
# time.sleepUs(us: i64) (64-bit hosted only)
.Lsbo_exit:
    call .Lsbf_check_hosted
.Lsbo_exit_go:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_i64
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# os.cwd(): str
.Lsbo_cwd:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# os.exec(cmd: str): i64
.Lsbo_exec:
    call .Lsbf_check_basic_hosted
    or qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.execOutput(cmd: str): Result<str, i64>
.Lsbo_exec_out:
    or qword ptr [rip + g_os_used], 1
    jmp .Lsbf_read_file

SEC_RODATA
.Le_str_mark_len_title: .asciz "os.strMark / os.strRewind mark array must have at least 4 i64 elements"
.Le_str_mark_len_cause: .asciz "saving or restoring the string arena state writes 4 i64 slots (32 bytes)"
.Le_str_mark_len_help:  .asciz "use 'i64[4]' (or larger), a mutable 'i64[]' slice, or a 'Vec<i64>' with at least 4 elements"
SEC_TEXT

