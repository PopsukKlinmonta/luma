# compiler/sema/modules/builtins_json_regex_math.inc — Builtins: json, regex & math
# --- Regex literal syntax validator (#126) ---
.Lsbr_bool_2str:
    call sema_check_regex_arg0; jmp .Lsbj_bool_2str
.Lsbr_optstr_2str:
    call sema_check_regex_arg0; jmp .Lsbj_optstr_2str
.Lsbr_opti64_2str:
    call sema_check_regex_arg0; jmp .Lsbj_opti64_2str
.Lsbr_i64_2str:
    call sema_check_regex_arg0; jmp .Lsbj_i64_2str
.Lsbr_vecstr_2str:
    call sema_check_regex_arg0; jmp .Lsbj_vecstr_2str
.Lsbr_str_3str:
    call sema_check_regex_arg0; jmp .Lsbj_str_3str

# sema_check_regex_arg0(): validates r14 (arg0) if it is a NODE_STR literal
sema_check_regex_arg0:
    cmp r14, -1; je .Lscra_ok
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR; jne .Lscra_ok
    push rbx; push r12; push r13; push r14; push r15
    mov r12, qword ptr [rax + NODE_OFF_A]   # ptr
    mov r13, qword ptr [rax + NODE_OFF_B]   # len
    mov r15d, dword ptr [rax + NODE_OFF_TOK]# tok
    xor ebx, ebx                            # idx = 0
    xor r8d, r8d                            # paren_depth = 0
    xor r9d, r9d                            # has_atom = 0
.Lscra_lp:
    cmp rbx, r13; jae .Lscra_end
    movzx eax, byte ptr [r12 + rbx]
    inc rbx
    cmp al, '\\'; jne 1f
    cmp rbx, r13; jae .Lscra_err
    inc rbx
    mov r9d, 1
    jmp .Lscra_lp
1:  cmp al, '['; jne 2f
    # Character class [...]
    cmp rbx, r13; jae .Lscra_err
    cmp byte ptr [r12 + rbx], '^'; jne 10f
    inc rbx
10: cmp rbx, r13; jae .Lscra_err
    mov r10d, -1                            # prev_ch = -1
    cmp byte ptr [r12 + rbx], ']'; jne 11f
    mov r10d, ']'
    inc rbx
11: cmp rbx, r13; jae .Lscra_err
    movzx eax, byte ptr [r12 + rbx]
    inc rbx
    cmp al, ']'; je 19f
    cmp al, '\\'; jne 12f
    cmp rbx, r13; jae .Lscra_err
    inc rbx
    mov r10d, -1; jmp 11b
12: cmp al, '-'; jne 13f
    cmp r10d, -1; je 13f
    cmp rbx, r13; jae .Lscra_err
    cmp byte ptr [r12 + rbx], ']'; je 13f
    movzx ecx, byte ptr [r12 + rbx]
    inc rbx
    cmp cl, '\\'; jne 120f
    cmp rbx, r13; jae .Lscra_err
    inc rbx
    mov r10d, -1; jmp 11b
120: cmp ecx, r10d; jl .Lscra_err           # reversed range [z-a]
    mov r10d, -1
    jmp 11b
13: mov r10d, eax
    jmp 11b
19: mov r9d, 1
    jmp .Lscra_lp
2:  cmp al, '('; jne 3f
    inc r8d
    xor r9d, r9d
    cmp rbx, r13; jae .Lscra_lp
    cmp byte ptr [r12 + rbx], '?'; jne .Lscra_lp
    inc rbx
    # Skip (?: or (?ims)
21: cmp rbx, r13; jae .Lscra_err
    movzx ecx, byte ptr [r12 + rbx]
    cmp cl, ':'; je 22f
    cmp cl, ')'; je 23f
    cmp cl, 'i'; je 24f; cmp cl, 'm'; je 24f; cmp cl, 's'; je 24f
    jmp .Lscra_err
24: inc rbx; jmp 21b
22: inc rbx; jmp .Lscra_lp
23: inc rbx; dec r8d; jmp .Lscra_lp
3:  cmp al, ')'; jne 4f
    test r8d, r8d; jz .Lscra_err
    dec r8d
    mov r9d, 1
    jmp .Lscra_lp
4:  cmp al, '|'; jne 5f
    xor r9d, r9d
    jmp .Lscra_lp
5:  cmp al, '*'; je 50f
    cmp al, '+'; je 50f
    cmp al, '?'; jne 6f
50: test r9d, r9d; jz .Lscra_err
    cmp rbx, r13; jae 51f
    cmp byte ptr [r12 + rbx], '?'; jne 51f
    inc rbx
51: xor r9d, r9d
    jmp .Lscra_lp
6:  cmp al, '{'; jne 7f
    # Parse {n}, {n,}, {n,m}
    mov r10, rbx                            # save pos in case literal '{'
    xor ecx, ecx                            # n = 0
    xor edx, edx                            # has_d1
61: cmp rbx, r13; jae 69f
    movzx eax, byte ptr [r12 + rbx]
    sub eax, '0'; cmp eax, 10; jae 62f
    imul ecx, ecx, 10; add ecx, eax; mov edx, 1; inc rbx
    cmp ecx, 120; ja .Lscra_err
    jmp 61b
62: test edx, edx; jz 69f
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '}'; je 68f
    cmp al, ','; jne 69f
    inc rbx
    cmp rbx, r13; jae 69f
    cmp byte ptr [r12 + rbx], '}'; je 68f
    xor r11d, r11d                          # m = 0
    xor edx, edx
63: cmp rbx, r13; jae 69f
    movzx eax, byte ptr [r12 + rbx]
    sub eax, '0'; cmp eax, 10; jae 64f
    imul r11d, r11d, 10; add r11d, eax; mov edx, 1; inc rbx
    cmp r11d, 120; ja .Lscra_err
    jmp 63b
64: test edx, edx; jz 69f
    cmp byte ptr [r12 + rbx], '}'; jne 69f
    cmp r11d, ecx; jb .Lscra_err            # reversed {3,1}
68: test r9d, r9d; jz .Lscra_err
    inc rbx                                 # consume '}'
    cmp rbx, r13; jae 680f
    cmp byte ptr [r12 + rbx], '?'; jne 680f
    inc rbx
680: xor r9d, r9d
    jmp .Lscra_lp
69: mov rbx, r10
    mov r9d, 1
    jmp .Lscra_lp
7:  cmp al, '^'; je 70f
    cmp al, '$'; jne 71f
70: xor r9d, r9d
    jmp .Lscra_lp
71: mov r9d, 1
    jmp .Lscra_lp
.Lscra_end:
    test r8d, r8d; jnz .Lscra_err
    pop r15; pop r14; pop r13; pop r12; pop rbx
.Lscra_ok:
    ret
.Lscra_err:
    mov edi, r15d
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_regex_title]
    lea rcx, [rip + .Le_regex_cause]
    lea r8, [rip + .Le_regex_help]
    xor r9d, r9d
    call diag_report_fn
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# --- Builtin "json" & "regex" type-checking handlers ---
.Lsbj_bool_1str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_bool_2str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL; jmp .Lse_ret
.Lsbj_i64_1str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_2str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_i64_3str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr
    jmp .Lse_i64
.Lsbj_str_1str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_str_3str:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 3; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    call sema_r14_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR; jmp .Lse_ret
.Lsbj_optstr_2str:
    mov r15d, TY_OPT_BASE + TY_STR; jmp .Lsbj_opt_2str_do
.Lsbj_opti64_2str:
    mov r15d, TY_OPT_BASE + TY_I64; jmp .Lsbj_opt_2str_do
.Lsbj_optf64_2str:
    mov r15d, TY_OPT_BASE + TY_F64; jmp .Lsbj_opt_2str_do
.Lsbj_optbool_2str:
    mov r15d, TY_OPT_BASE + TY_BOOL
.Lsbj_opt_2str_do:
    call .Lsbf_check_alloc
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_optstr_str_i64:
    call .Lsbf_check_alloc
    mov r15d, TY_OPT_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret
.Lsbj_vecstr_2str:
    call .Lsbf_check_alloc
    mov r15d, TY_VEC_BASE + TY_STR
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    call sema_r14_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

# math.sqrt and math.abs work on riscv64 + 64-bit; other math.* require 64-bit x86_64/arm64.
.Lsbm_unary_basic:
    call .Lsbf_check_rv64
    jmp .Lsbm_unary_go
.Lsbm_unary:
    call .Lsbf_check_alloc
.Lsbm_unary_go:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64 # recover from bad arguments
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_unary_bool:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov eax, TY_BOOL
    jmp .Lse_ret
.Lsbm_binary:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    mov rdi, r14
    mov rsi, r15
    call sema_unify
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lsbm_const:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_F64
    jmp .Lse_ret

