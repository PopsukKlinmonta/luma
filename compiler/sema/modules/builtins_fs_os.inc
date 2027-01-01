# compiler/sema/modules/builtins_fs_os.inc — Builtins: fs & os (file/dir/exec/strArena)
# --- Built-in "fs" and "os" module type checking ---
.Lsbf_check_hosted:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_ESP32S3_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    cmp rax, TARGET_UEFI;       je .Lsbf_freestand
    cmp rax, TARGET_UEFI_ARM64; je .Lsbf_freestand
    ret
.Lsbf_check_alloc:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_ESP32S3_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL_C;   je .Lsbf_freestand
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    ret
.Lsbf_freestand:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_fsos_title]
    lea rcx, [rip + .Le_fsos_cause]
    lea r8, [rip + .Le_fsos_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    ret

# fs.readFile(path: str): Result<str, i64>
.Lsbf_read_file:
    call .Lsbf_check_hosted
    mov edi, TY_STR; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.writeFile(path: str, data: str): Result<i64, i64>
.Lsbf_write_file:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.exists(path: str): bool
.Lsbf_exists:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# fs.remove(path: str): Result<i64, i64>
.Lsbf_remove:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.readLine(): str?
.Lsbf_read_line:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

# fs.listDir(path: str): Vec<str>
.Lsbf_list_dir:
    call .Lsbf_check_hosted
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# Persistent byte streams currently use Linux x86_64 syscalls.
.Lsbf_stream_target:
    cmp qword ptr [rip + g_target], TARGET_X86_64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_stream_title]
    lea rcx, [rip + .Le_stream_cause]
    lea r8, [rip + .Le_stream_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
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
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_stream_bounds
    cmp ecx, TY_SLICE_BASE + TY_U8; jne 1f
    cmp ebx, BUILTIN_FS_WRITE; je .Lsbf_stream_bounds
    jmp .Lsbn_tyerr
1:  cmp ecx, TY_ARRAY_BASE + TY_U8; je 2f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
2:  cmp ebx, BUILTIN_FS_WRITE; je .Lsbf_stream_bounds
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz .Lsbf_stream_bounds
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
.Lsbf_stream_bounds:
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

# fs.readBytes(path: str, buf: u8[]): i64
.Lsbf_read_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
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
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_rb_ok
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbf_rb_chk_mut
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
.Lsbf_rb_chk_mut:
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz .Lsbf_rb_ok
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
.Lsbf_rb_ok:
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbf_replace_bytes:
    cmp qword ptr [rip + g_target], TARGET_X86_64; je .Lsbf_write_bytes
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_replace_title]
    lea rcx, [rip + .Le_replace_cause]
    lea r8, [rip + .Le_stream_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

# fs.writeBytes(path: str, buf: readonly u8[], len: i64): i64
# fs.writeExec(path: str, buf: readonly u8[], len: i64): i64
.Lsbf_write_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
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

# Vec<T>.new() / Vec.new()
.Lse_bi_vec_new:
    call .Lsbf_check_alloc
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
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
    mov esi, TY_I64
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  cmp r15d, TY_UNKNOWN
    je 2f
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
2:  mov eax, r15d
    jmp .Lse_ret

# StringBuilder.new()
.Lse_bi_sb_new:
    call .Lsbf_check_alloc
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
    jmp 3f
2:  xor r9d, r9d
3:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# str.split(delim: str): Vec<str>
.Lse_m_str_split:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SPLIT
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR; call sema_coerce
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
    mov rdi, rbx; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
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
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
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
    mov rdi, rbx; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_last_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LAST_INDEX_OF
    mov r15d, TY_OPT_BASE + TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r15d; jmp .Lse_ret
.Lse_m_str_char_at:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_char_code_at:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_CHAR_CODE_AT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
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
    cmp eax, -1; jne .Lse_ret_void
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_mm_get:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_GET
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    add r15d, TY_OPT_BASE                               # V?
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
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
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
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
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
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
    jmp .Lsbn_tyerr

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
1:  mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_MACOS_ARM64; je 2f
    cmp rax, TARGET_LINUX_ARM64; je 2f
    cmp rax, TARGET_WINDOWS_ARM64; je 2f
    cmp rax, TARGET_MACOS_X64; je 2f
    cmp rax, TARGET_FREEBSD_X64; je 2f
    cmp rax, TARGET_FREEBSD_ARM64; je 2f
    cmp rax, TARGET_X86_64; je 2f
    cmp rax, TARGET_OBJ; je 2f
    cmp rax, TARGET_WINDOWS_X64; je 2f
    cmp rax, TARGET_UEFI; je 2f
    cmp rax, TARGET_UEFI_ARM64; je 2f
    jmp .Lse_mv_sum_fb
2:  mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SUM
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov dword ptr [r12 + NODE_OFF_AUX], r14d
    mov eax, r14d
    jmp .Lse_ret
.Lse_mv_sum_fb:
    mov ebx, 18
    jmp .Lse_m_comb_go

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
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_byte:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_BYTE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_int:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_INT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void
.Lsbo_argc:
    call .Lsbf_check_hosted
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
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.argStr(index: i64): str
.Lsbo_arg_str:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 2
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# os.env(name: str): str?
.Lsbo_env:
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 1
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.fork(): i64
# os.strMark(mark: i64[]) / os.strRewind(mark: i64[]): void
.Lsbo_str_scope:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_I64; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_I64; je 1f
    cmp ecx, TY_VEC_BASE + TY_I64; jne .Lsbn_tyerr
1:  mov eax, TY_VOID
    jmp .Lse_ret

# os.strAlloc(n: i64): ptr
.Lsbo_str_alloc:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.ptrToStr(p: ptr): str
.Lsbo_ptr_to_str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_STR
    jmp .Lse_ret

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lsbn_i64_0_unchecked

# os.nowMs(): i64
.Lsbo_now_ms:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.exit(code: i64): void / os.sleepMs(ms: i64): void
.Lsbo_exit:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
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
    call .Lsbf_check_hosted
    or qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.execOutput(cmd: str): Result<str, i64>
.Lsbo_exec_out:
    or qword ptr [rip + g_os_used], 1
    jmp .Lsbf_read_file

