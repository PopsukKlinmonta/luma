# compiler/frontend/parser/generics_module.inc — Generics & module-level driver
# parser_begin(): allocate the program root; each file is then added by parser_module
.global parser_begin
parser_begin:
    mov edi, NODE_PROGRAM
    xor esi, esi
    call node_alloc
    mov qword ptr [rip + g_root_node], rax
    mov rax, -1
    mov qword ptr [rip + p_items], rax
    mov qword ptr [rip + p_items + 8], rax
    mov qword ptr [rip + p_stmts], rax
    mov qword ptr [rip + p_stmts + 8], rax
    mov qword ptr [rip + p_method_sid], 0
    mov qword ptr [rip + p_method_flags], 0
    mov qword ptr [rip + p_extra_head], rax
    mov qword ptr [rip + p_extra_tail], rax
    mov qword ptr [rip + p_tparam_cnt], 0
    mov qword ptr [rip + g_gstruct_count], 0
    mov qword ptr [rip + g_gstruct_inst_cnt], 0
    mov qword ptr [rip + g_call_targ_cnt], 0
    mov qword ptr [rip + g_fntype_count], 0
    mov qword ptr [rip + g_capture_count], 0
    mov qword ptr [rip + g_trait_count], 0
    mov qword ptr [rip + g_trait_meth_cnt], 0
    mov qword ptr [rip + g_gfn_bound_cnt], 0
    cmp qword ptr [rip + g_trait_impls_dirty], 0
    je 1f
    lea rdi, [rip + g_trait_impls]
    xor eax, eax
    mov ecx, (64 * 256) / 8
    rep stosq
    mov qword ptr [rip + g_trait_impls_dirty], 0
1:  ret

# expect_gt(): consumes `>`, or splits `>>` / `>=` / `>>=` into `>` plus the remaining token
expect_gt:
    call peek_kind
    cmp eax, TOK_GT
    jne 1f
    jmp advance
1:  cmp eax, TOK_SHR
    jne 11f
    # Mutate current TOK_SHR in-place to TOK_GT (second `>` stays at p_pos for outer generic)
    mov edx, TOK_GT
    mov r8d, 1
    jmp 13f
11: cmp eax, TOK_GE
    jne 12f
    # Split `>=` into consumed `>` and remaining `=`
    mov edx, TOK_ASSIGN
    mov r8d, 1
    jmp 13f
12: cmp eax, TOK_SHREQ
    jne 2f
    # Split `>>=` into consumed `>` and remaining `>=` (split again by outer generic)
    mov edx, TOK_GE
    mov r8d, 2
13: mov rax, qword ptr [rip + p_pos]
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov dword ptr [rcx + TOK_OFF_KIND], edx
    mov dword ptr [rcx + TOK_OFF_LEN], r8d
    inc qword ptr [rcx + TOK_OFF_PTR]
    inc dword ptr [rcx + TOK_OFF_COL]
    ret
2:  mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    jmp expect

# p_tparam_find(rdi=ptr, rsi=len) -> eax (0..3 or -1)
p_tparam_find:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13d, esi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + p_tparam_cnt]
    jae 2f
    lea rcx, [rip + p_tparam_ptrs]
    mov rdi, qword ptr [rcx + rbx * 8]
    lea rdx, [rip + p_tparam_lens]
    mov esi, dword ptr [rdx + rbx * 4]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
    jmp 1b
2:  mov eax, -1
    jmp 4f
3:  mov eax, ebx
4:  pop r13
    pop r12
    pop rbx
    ret

# p_table_find(rdi=base, rsi=stride, rdx=count, rcx=ptr, r8d=len, r9=mod_off_or_neg1) -> eax (index or -1)
# Linear search over entries with { name_ptr at +0, name_len(u32) at +8 }.
# When r9 >= 0, also requires dword [entry + r9] == p_mod.
p_table_find:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                             # [rsp+0]=count, [rsp+8]=mod_off, [rsp+16]=pad
    mov r14, rdi                            # cur entry ptr
    mov r15, rsi                            # stride
    mov qword ptr [rsp + 0], rdx            # count
    mov r12, rcx                            # target ptr
    mov r13d, r8d                           # target len
    mov qword ptr [rsp + 8], r9             # mod_off (-1 = no module filter)
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 0]
    jae 2f
    mov rax, qword ptr [rsp + 8]
    test rax, rax
    js 5f
    add rax, r14
    mov ecx, dword ptr [rip + p_mod]
    cmp dword ptr [rax], ecx
    jne 10f
5:  mov esi, dword ptr [r14 + 8]
    cmp esi, r13d
    jne 10f
    mov rdi, qword ptr [r14 + 0]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
10: add r14, r15
    inc rbx
    jmp 1b
2:  mov eax, -1
    jmp 4f
3:  mov eax, ebx
4:  add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# trait_find(rdi=ptr, rsi=len) -> eax (0..63 or -1)
trait_find:
    mov rcx, rdi
    mov r8d, esi
    lea rdi, [rip + g_traits]
    mov esi, 32
    mov rdx, qword ptr [rip + g_trait_count]
    mov r9, -1
    jmp p_table_find

# p_parse_tparams() -> eax (count 1..4 or -1 on error): consumes `<T[: Trait1 + Trait2], U, ...>` into p_tparam_*
p_parse_tparams:
    push rbx
    push r12
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1; je .Lptp_err
    mov qword ptr [rip + p_tparam_cnt], 0
    lea r8, [rip + p_tparam_bounds]
    mov qword ptr [r8 + 0], 0
    mov qword ptr [r8 + 8], 0
    mov qword ptr [r8 + 16], 0
    mov qword ptr [r8 + 24], 0
    xor ebx, ebx
1:  cmp ebx, 4; jae .Lptp_err
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lptp_err
    mov r12, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    mov qword ptr [rip + p_tparam_cnt], rbx
    call p_tparam_find
    pop rdx
    pop rcx
    cmp eax, -1
    je .Lptp_uniq
    push rcx
    push rdx
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_tparam]
    lea rcx, [rip + .Lerr_dup_tparam_cause]
    lea r8, [rip + .Lerr_dup_tparam_help]
    call diag_report
    pop rdx
    pop rcx
.Lptp_uniq:
    lea r8, [rip + p_tparam_ptrs]
    mov qword ptr [r8 + rbx * 8], rcx
    lea r8, [rip + p_tparam_lens]
    mov dword ptr [r8 + rbx * 4], edx
    # Optional trait bounds `: Trait1 + Trait2`
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lptp_next
    call advance
.Lptp_bloop:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lptp_err
    mov r12, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call trait_find
    cmp eax, -1
    jne 5f
    mov rdi, r12
    lea rsi, [rip + .Lerr_trait_code]
    lea rdx, [rip + .Lerr_trait_undef]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_trait_help]
    call diag_report
    jmp 6f
5:  mov ecx, eax
    mov rax, 1
    shl rax, cl
    lea r8, [rip + p_tparam_bounds]
    or qword ptr [r8 + rbx * 8], rax
6:  call peek_kind
    cmp eax, TOK_PLUS
    jne .Lptp_next
    call advance
    jmp .Lptp_bloop
.Lptp_next:
    inc ebx
    call peek_kind
    cmp eax, TOK_COMMA
    jne 2f
    call advance
    jmp 1b
2:  mov edi, TOK_GT
    lea rsi, [rip + .Lerr_exp_gt]
    call expect
    cmp eax, -1; je .Lptp_err
    mov qword ptr [rip + p_tparam_cnt], rbx
    mov eax, ebx
    jmp .Lptp_ret
.Lptp_err:
    mov qword ptr [rip + p_tparam_cnt], 0
    mov eax, -1
.Lptp_ret:
    pop r12
    pop rbx
    ret

# gstruct_find(rdi=ptr, rsi=len) -> eax (gsid in current module p_mod, or -1)
gstruct_find:
    mov rcx, rdi
    mov r8d, esi
    lea rdi, [rip + g_gstructs]
    mov esi, 1
    shl esi, GSTRUCT_SHIFT
    mov rdx, qword ptr [rip + g_gstruct_count]
    mov r9d, 28
    jmp p_table_find

# ty_subst_raw(edi=ty, rsi=targs_ptr) -> eax=concrete type
.global ty_subst_raw
ty_subst_raw:
    # Bit 30 is part of the length in a concrete fixed array.
    cmp dil, TY_ARRAY_BASE
    jb .Ltsr_substitute
    cmp dil, TY_ARRAY_BASE + 16
    jb 0f
.Ltsr_substitute:
    test edi, TY_TPARAM_FLAG
    jnz 1f
    # Also substitute generic closure types `(T) => U`
    cmp edi, TY_FN_BASE; jb 0f
    cmp edi, TY_NULL;    jae 0f
    mov eax, edi; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]; add rcx, rax
    test dword ptr [rcx + FNTYPE_OFF_FLAGS], 1
    jz 0f
    push rbx; push r12; push r13; push r14
    sub rsp, 32                             # [rsp+0..15] = concrete u32 ptypes[4]
    mov r12, rcx                            # generic FnType ptr
    mov r13, rsi                            # targs_ptr
    mov r14d, dword ptr [r12 + FNTYPE_OFF_NPARAMS]
    mov edi, dword ptr [r12 + FNTYPE_OFF_RET]
    mov rsi, r13
    call ty_subst_raw
    mov ebx, eax                            # concrete ret_ty
    xor ecx, ecx
.Ltsr_fn_pl:
    cmp ecx, r14d; jae .Ltsr_fn_int
    push rcx
    mov edi, dword ptr [r12 + FNTYPE_OFF_PTYPES + rcx * 4]
    mov rsi, r13
    call ty_subst_raw
    pop rcx
    mov dword ptr [rsp + rcx * 4], eax
    inc ecx
    jmp .Ltsr_fn_pl
.Ltsr_fn_int:
    mov edi, r14d
    mov esi, ebx
    mov rdx, rsp
    call fntype_intern
    add rsp, 32
    pop r14; pop r13; pop r12; pop rbx
    ret
0:  mov eax, edi
    ret
1:  mov eax, edi
    and eax, 3
    mov ecx, dword ptr [rsi + rax * 4]      # concrete T
    mov edx, edi
    shr edx, 8
    and edx, 15
    test edx, edx
    jnz 2f
    mov eax, ecx
    ret
2:  cmp edx, 1; jne 3f
    mov edi, ecx; jmp ty_make_vec
3:  cmp edx, 2; jne 4f
    lea eax, [rcx + TY_SLICE_BASE]; ret
4:  cmp edx, 3; jne 5f
    lea eax, [rcx + TY_MSLICE_BASE]; ret
5:  mov edi, ecx; jmp ty_make_opt

# gstruct_instantiate(edi=gsid, rsi=targs_ptr, edx=ntargs) -> eax (TY_STRUCT_BASE+sid or -1)
gstruct_instantiate:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov eax, edi
    mov qword ptr [rsp + 0], rax
    mov qword ptr [rsp + 8], rsi
    shl rax, GSTRUCT_SHIFT
    lea rcx, [rip + g_gstructs]
    add rax, rcx
    mov qword ptr [rsp + 40], rax
    cmp edx, dword ptr [rax + 16]
    jne .Lgsi_err
    # Enforce trait bounds `<T: Trait1 + Trait2>` recorded on the generic struct template (#612)
    mov r12, rax                            # r12 = &g_gstructs[gsid]
    mov r13d, edx                           # r13d = ntargs
    xor ebx, ebx                            # ebx = param index k (0..ntargs-1)
.Lgsi_bparam:
    cmp ebx, r13d
    jae .Lgsi_bdone
    mov r14, qword ptr [r12 + 992 + rbx * 8]
    test r14, r14
    jz .Lgsi_bp_next
    mov rax, qword ptr [rsp + 8]
    mov r15d, dword ptr [rax + rbx * 4]
    # Bit 30 is part of length in a concrete fixed array; treat fixed arrays as concrete types
    cmp r15b, TY_ARRAY_BASE
    jb 10f
    cmp r15b, TY_ARRAY_BASE + 16
    jb .Lgsi_bconc
10: test r15d, TY_TPARAM_FLAG
    jz .Lgsi_bconc
    # Type parameter from an enclosing generic scope: check its declared trait bounds
    mov eax, r15d
    shr eax, 8
    and eax, 15
    jnz .Lgsi_bfail_once
    mov eax, r15d
    and eax, 3
    lea rcx, [rip + p_tparam_bounds]
    mov rax, qword ptr [rcx + rax * 8]
    not rax
    test r14, rax
    jz .Lgsi_bp_next
    jmp .Lgsi_bfail_once
.Lgsi_bconc:
    xor ecx, ecx                            # trait_id 0..63
.Lgsi_bbit:
    test r14, r14
    jz .Lgsi_bp_next
    test r14, 1
    jz .Lgsi_bbit_sh
    cmp r15d, 256
    jae .Lgsi_bfail
    mov rax, rcx
    shl rax, 8
    add rax, r15
    lea rdx, [rip + g_trait_impls]
    cmp byte ptr [rdx + rax], 0
    jne .Lgsi_bbit_sh
.Lgsi_bfail:
    push rcx
    mov rdi, qword ptr [rip + p_pos]
    test rdi, rdi
    jz 11f
    dec rdi
11: lea rsi, [rip + .Lerr_trait_code]
    lea rdx, [rip + .Lerr_tbound_title]
    lea rcx, [rip + .Lerr_tbound_cause]
    lea r8, [rip + .Lerr_tbound_help]
    call diag_report
    pop rcx
.Lgsi_bbit_sh:
    shr r14, 1
    inc ecx
    jmp .Lgsi_bbit
.Lgsi_bfail_once:
    mov rdi, qword ptr [rip + p_pos]
    test rdi, rdi
    jz 12f
    dec rdi
12: lea rsi, [rip + .Lerr_trait_code]
    lea rdx, [rip + .Lerr_tbound_title]
    lea rcx, [rip + .Lerr_tbound_cause]
    lea r8, [rip + .Lerr_tbound_help]
    call diag_report
.Lgsi_bp_next:
    inc ebx
    jmp .Lgsi_bparam
.Lgsi_bdone:
    mov edi, dword ptr [rsp + 0]
    mov rsi, qword ptr [rsp + 8]
    mov edx, r13d
    xor ebx, ebx
.Lgsi_cache:
    cmp rbx, qword ptr [rip + g_gstruct_inst_cnt]
    jae .Lgsi_new
    imul rcx, rbx, 24
    lea r8, [rip + g_gstruct_insts]
    add r8, rcx
    cmp dword ptr [r8 + 0], edi
    jne .Lgsi_cnext
    xor ecx, ecx
.Lgsi_ccmp:
    cmp ecx, edx
    jae .Lgsi_chit
    mov r9d, dword ptr [r8 + 4 + rcx * 4]
    cmp r9d, dword ptr [rsi + rcx * 4]
    jne .Lgsi_cnext
    inc ecx
    jmp .Lgsi_ccmp
.Lgsi_chit:
    mov eax, dword ptr [r8 + 20]
    add eax, TY_STRUCT_BASE
    jmp .Lgsi_ret
.Lgsi_cnext:
    inc rbx
    jmp .Lgsi_cache

.Lgsi_new:
    mov rbx, qword ptr [rip + g_struct_count]
    cmp rbx, STRUCT_MAX
    jae .Lp_structs_full
    mov qword ptr [rsp + 32], rbx
    inc qword ptr [rip + g_struct_count]
    mov r12, qword ptr [rsp + 40]
    mov r13d, dword ptr [r12 + 8]
    lea edi, [r13d + 8]
    call str_pool_alloc
    mov r14, rax
    mov rdi, r14
    mov rsi, qword ptr [r12 + 0]
    mov ecx, r13d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov eax, ebx
    mov ecx, 10
    xor edx, edx
    div ecx
    add al, '0'
    mov byte ptr [rdi], al
    add dl, '0'
    mov byte ptr [rdi + 1], dl
    lea r15d, [r13d + 3]
    mov rcx, rbx
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add rcx, rax
    mov qword ptr [rcx + STRUCT_OFF_NAME_PTR], r14
    mov dword ptr [rcx + STRUCT_OFF_NAME_LEN], r15d
    mov eax, dword ptr [r12 + 12]
    mov dword ptr [rcx + STRUCT_OFF_DEF_TOK], eax
    mov rax, qword ptr [rip + g_sfield_count]
    mov dword ptr [rcx + STRUCT_OFF_FSTART], eax
    mov eax, dword ptr [r12 + 20]
    mov dword ptr [rcx + STRUCT_OFF_FCOUNT], eax
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 1
    xor r13d, r13d
.Lgsi_floop:
    cmp r13d, dword ptr [r12 + 20]
    jae .Lgsi_fdone
    mov edi, dword ptr [r12 + GSTRUCT_OFF_TYS + r13 * 4]
    mov rsi, qword ptr [rsp + 8]
    call ty_subst_raw
    mov r14d, eax
    cmp r14d, TY_F64
    ja .Lgsi_fagg
    lea rax, [rip + g_ty_size]
    movzx ecx, byte ptr [rax + r14]
    mov edx, ecx
    jmp .Lgsi_fsize
.Lgsi_fagg:
    cmp r14d, TY_STRUCT_BASE
    jb .Lgsi_fother
    cmp r14d, TY_ENUM_BASE
    jae .Lgsi_fother
    lea eax, [r14d - TY_STRUCT_BASE]
    shl rax, STRUCT_SHIFT
    lea r8, [rip + g_structs]
    mov edx, dword ptr [r8 + rax + STRUCT_OFF_FLAGS]
    shr edx, 8
    and edx, 0xFF
    mov ecx, dword ptr [r8 + rax + STRUCT_OFF_SIZE]
    jmp .Lgsi_fsize
.Lgsi_fother:
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov eax, 8
1:  mov ecx, eax
    mov edx, 8
.Lgsi_fsize:
    test dword ptr [r12 + 24], FLAG_STRUCT_PACKED
    jz 2f
    mov edx, 1
2:  cmp rdx, qword ptr [rsp + 24]
    jbe 3f
    mov qword ptr [rsp + 24], rdx
3:  mov rax, qword ptr [rsp + 16]
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
    mov r15, rax
    add rax, rcx
    mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rip + g_sfield_count]
    cmp rax, SFIELD_MAX
    jb 88f
    lea rdx, [rip + .Lerr_sfields_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_sfield_count]
    shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov r8d, dword ptr [r12 + GSTRUCT_OFF_TOKS + r13 * 4]
    mov r9, r8
    shl r9, TOK_SHIFT
    add r9, qword ptr [rip + g_toks]
    mov r10, qword ptr [r9 + TOK_OFF_PTR]
    mov r11d, dword ptr [r9 + TOK_OFF_LEN]
    mov qword ptr [rax + SFIELD_OFF_NAME_PTR], r10
    mov dword ptr [rax + SFIELD_OFF_NAME_LEN], r11d
    mov dword ptr [rax + SFIELD_OFF_OFFSET], r15d
    mov dword ptr [rax + SFIELD_OFF_TYPE], r14d
    mov dword ptr [rax + SFIELD_OFF_DEF_TOK], r8d
    mov r8d, dword ptr [rsp + 32]
    mov dword ptr [rax + SFIELD_OFF_STRUCT], r8d
    inc r13d
    jmp .Lgsi_floop
.Lgsi_fdone:
    mov rbx, qword ptr [rsp + 32]
    mov rcx, rbx
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add rcx, rax
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test dword ptr [r12 + 24], FLAG_STRUCT_PACKED
    jnz 4f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
4:  mov dword ptr [rcx + STRUCT_OFF_SIZE], eax
    mov r8d, dword ptr [r12 + 24]
    mov eax, edx
    shl eax, 8
    or r8d, eax
    mov eax, dword ptr [r12 + 28]
    shl eax, 16
    or r8d, eax
    mov dword ptr [rcx + STRUCT_OFF_FLAGS], r8d
    mov rcx, qword ptr [rip + g_gstruct_inst_cnt]
    cmp rcx, 64
    jae 5f
    inc qword ptr [rip + g_gstruct_inst_cnt]
    imul rcx, rcx, 24
    lea r8, [rip + g_gstruct_insts]
    add r8, rcx
    mov eax, dword ptr [rsp + 0]
    mov dword ptr [r8 + 0], eax
    mov rsi, qword ptr [rsp + 8]
    mov eax, dword ptr [rsi + 0];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsi + 4];  mov dword ptr [r8 + 8], eax
    mov eax, dword ptr [rsi + 8];  mov dword ptr [r8 + 12], eax
    mov eax, dword ptr [rsi + 12]; mov dword ptr [r8 + 16], eax
    mov dword ptr [r8 + 20], ebx
5:  lea eax, [ebx + TY_STRUCT_BASE]
    jmp .Lgsi_ret
.Lgsi_err:
    mov eax, -1
.Lgsi_ret:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# p_is_generic_call() -> eax (1 if `<type, ...>(` starts at p_pos, 0 otherwise; no side effects)
p_is_generic_call:
    mov rcx, qword ptr [rip + p_pos]
    xor edx, edx
1:  cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_LT
    jne 2f
    inc edx
    jmp 8f
2:  cmp eax, TOK_GT
    jne 21f
    dec edx
    jz 7f
    js 9f
    jmp 8f
21: cmp eax, TOK_SHR
    jne 3f
    sub edx, 2
    jz 7f
    js 9f
    jmp 8f
3:  cmp eax, TOK_LPAREN
    jne 31f
    test edx, edx
    jz 9f
    mov r8d, 1
30: inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    cmp eax, TOK_LPAREN
    jne 32f
    inc r8d
    jmp 30b
32: cmp eax, TOK_RPAREN
    jne 30b
    dec r8d
    jnz 30b
    lea r9, [rcx + 1]
    cmp r9, qword ptr [rip + g_tok_count]
    jae 9f
    shl r9, TOK_SHIFT
    add r9, qword ptr [rip + g_toks]
    mov eax, dword ptr [r9 + TOK_OFF_KIND]
    cmp eax, TOK_FAT_ARROW; je 8f
    cmp eax, TOK_QUESTION; je 8f
    jmp 9f
31: cmp eax, TOK_IDENT; je 8f
    cmp eax, TOK_READONLY; je 8f
    cmp eax, TOK_COMMA; je 8f
    cmp eax, TOK_LBRACKET; je 8f
    cmp eax, TOK_RBRACKET; je 8f
    cmp eax, TOK_INT; je 8f
    cmp eax, TOK_FAT_ARROW; je 8f
    cmp eax, TOK_QUESTION
    jne 9f
    # `?` at top level of type_args (e.g. `i64?`, `((i64) => i64)?`) can only precede `,`, `>`, or `>>`
    lea r9, [rcx + 1]
    cmp r9, qword ptr [rip + g_tok_count]
    jae 9f
    shl r9, TOK_SHIFT
    add r9, qword ptr [rip + g_toks]
    mov eax, dword ptr [r9 + TOK_OFF_KIND]
    cmp eax, TOK_COMMA; je 8f
    cmp eax, TOK_GT; je 8f
    cmp eax, TOK_SHR; je 8f
    jmp 9f
7:  inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae 9f
    mov rax, rcx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_LPAREN
    jne 9f
    mov eax, 1
    ret
8:  inc rcx
    jmp 1b
9:  xor eax, eax
    ret

# parser_module(edi=first token, esi=module id): parse one file's top-level items
# Lists kept in registers while parsing:
#   r12 = head of top-level items (-1 if empty), r13 = tail
#   r14 = head of top-level script statements (-1 if empty), r15 = tail
.global parser_module
parser_module:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov eax, edi
    mov qword ptr [rip + p_pos], rax
    mov qword ptr [rip + p_close_end], 0
    mov eax, esi
    mov qword ptr [rip + p_mod], rax
    mov r12, qword ptr [rip + p_items]
    mov r13, qword ptr [rip + p_items + 8]
    mov r14, qword ptr [rip + p_stmts]
    mov r15, qword ptr [rip + p_stmts + 8]
    mov qword ptr [rip + p_unwind], rsp

.Ltop_loop:
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_mod_done

    # Directive: @name or @name(arg), or `@packed [export] struct ...`
    cmp eax, TOK_AT
    je .Ltop_at

    cmp eax, TOK_IMPORT
    jne 1f
    call parse_import
    test eax, eax
    jz .Ltop_loop
    jmp .Ltop_sync
1:

    # Top-level enum / struct: [export] enum/struct Name { ... }
    cmp eax, TOK_ENUM
    je .Ltop_enum
    cmp eax, TOK_STRUCT
    je .Ltop_struct

    # Top-level `trait Name { ... }` or `impl [Trait for] StructName { ... }` (contextual keywords)
    cmp eax, TOK_IDENT
    jne 10f
    mov edi, 1; call peek_kind_n
    cmp eax, TOK_IDENT; jne 10f
    mov edi, 2; call peek_kind_n
    cmp eax, TOK_LBRACE; je 11f
    cmp eax, TOK_FOR; jne 10f
11: mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lstr_impl]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax; jnz .Ltop_impl
    lea rdx, [rip + .Lstr_trait]
    call slice_eq_cstr
    test eax, eax; jnz .Ltop_trait
    call peek_kind
10:
    # Function: [extern ["C"] | export ["C"]] [unsafe] [async] fn ...
    cmp eax, TOK_FN
    je .Ltop_fn
    cmp eax, TOK_IDENT
    jne 15f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_FN
    jne 14f
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_async]
    call slice_eq_cstr
    test eax, eax
    jnz .Ltop_fn
14: call peek_kind
15: cmp eax, TOK_EXPORT
    jne 2f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_ENUM
    je .Ltop_export_enum
    cmp eax, TOK_STRUCT
    je .Ltop_export_struct
    cmp eax, TOK_IDENT
    jne .Ltop_fn
    mov edi, 2; call peek_kind_n
    cmp eax, TOK_IDENT; jne .Ltop_fn
    mov edi, 3; call peek_kind_n
    cmp eax, TOK_LBRACE; je 12f
    cmp eax, TOK_FOR; jne .Ltop_fn
12: mov rax, qword ptr [rip + p_pos]
    inc rax; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lstr_impl]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax; jnz .Ltop_export_impl
    lea rdx, [rip + .Lstr_trait]
    call slice_eq_cstr
    test eax, eax; jnz .Ltop_export_trait
    jmp .Ltop_fn
2:
    cmp eax, TOK_EXTERN
    je .Ltop_fn
    cmp eax, TOK_UNSAFE
    jne .Ltop_stmt
    # Check if next token is TOK_FN or contextual `async fn` (otherwise unsafe let / unsafe { } script stmt)
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_FN
    je .Ltop_fn
    cmp eax, TOK_IDENT
    jne .Ltop_stmt
    mov edi, 2
    call peek_kind_n
    cmp eax, TOK_FN
    jne .Ltop_stmt
    mov rax, qword ptr [rip + p_pos]
    inc rax; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_async]
    call slice_eq_cstr
    test eax, eax
    jnz .Ltop_fn
    jmp .Ltop_stmt

.Ltop_at:
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne .Ltop_directive
    mov rax, qword ptr [rip + p_pos]
    inc rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    push rax
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_packed]
    call slice_eq_cstr
    pop rcx
    test eax, eax
    jnz .Ltop_at_packed
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_test]
    call slice_eq_cstr
    test eax, eax
    jz .Ltop_directive
    call advance            # consume '@'
    call advance            # consume 'test'
    call parse_fn
    cmp rax, -1
    je .Ltop_sync
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    or dword ptr [rcx + NODE_OFF_FLAGS], FLAG_TEST
    jmp .Ltop_append_item
.Ltop_at_packed:
    call advance            # consume '@'
    call advance            # consume 'packed'
    mov qword ptr [rip + p_method_flags], 0
    call peek_kind
    cmp eax, TOK_EXPORT
    jne 3f
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
3:  mov edi, FLAG_STRUCT_PACKED
    call p_parse_struct_with_bounds
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_export_enum:
    call advance            # consume 'export'
    mov edi, 1
    jmp .Ltop_enum_go
.Ltop_enum:
    xor edi, edi
.Ltop_enum_go:
    call parse_enum
    test eax, eax
    jz .Ltop_loop
    jmp .Ltop_sync

.Ltop_export_struct:
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
    jmp .Ltop_struct_go
.Ltop_struct:
    mov qword ptr [rip + p_method_flags], 0
.Ltop_struct_go:
    xor edi, edi
    call p_parse_struct_with_bounds
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_export_trait:
    call advance            # consume 'export'
.Ltop_trait:
    call parse_trait
    test eax, eax
    jz .Ltop_loop
    jmp .Ltop_sync

.Ltop_export_impl:
    call advance            # consume 'export'
    mov qword ptr [rip + p_method_flags], FLAG_EXPORT
    jmp .Ltop_impl_go
.Ltop_impl:
    mov qword ptr [rip + p_method_flags], 0
.Ltop_impl_go:
    call parse_impl
    mov qword ptr [rip + p_method_flags], 0
    test eax, eax
    jz .Ltop_splice_extra
    jmp .Ltop_sync

.Ltop_splice_extra:
    mov rax, qword ptr [rip + p_extra_head]
    cmp rax, -1
    je .Ltop_loop
    mov rdx, qword ptr [rip + p_extra_tail]
    mov qword ptr [rip + p_extra_head], -1
    mov qword ptr [rip + p_extra_tail], -1
    cmp r12, -1
    jne 1f
    mov r12, rax
    mov r13, rdx
    jmp .Ltop_loop
1:  mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rdx
    jmp .Ltop_loop

.Ltop_directive:
    call parse_directive
    jmp .Ltop_append_item

.Ltop_fn:
    call parse_fn
    jmp .Ltop_append_item

.Ltop_append_item:
    cmp rax, -1
    je .Ltop_sync
    cmp r12, -1
    jne .Ltop_ai_tail
    mov r12, rax
    mov r13, rax
    jmp .Ltop_loop
.Ltop_ai_tail:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r13, rax
    jmp .Ltop_loop

.Ltop_stmt:
    cmp qword ptr [rip + p_mod], 0
    jne .Ltop_stmt_lib
    call parse_stmt
    cmp rax, -1
    je .Ltop_sync
    cmp r14, -1
    jne .Ltop_as_tail
    mov r14, rax
    mov r15, rax
    jmp .Ltop_loop
.Ltop_as_tail:
    mov rcx, r15
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r15, rax
    jmp .Ltop_loop

.Ltop_stmt_lib:
    push qword ptr [rip + p_pos]
    push qword ptr [rip + g_err_count]
    call parse_stmt
    pop rcx
    pop rdi
    cmp rax, -1
    je .Ltop_sync
    cmp rcx, qword ptr [rip + g_err_count]
    jne .Ltop_loop
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_lib_stmt]
    lea rcx, [rip + .Lerr_lib_stmt_cause]
    lea r8, [rip + .Lerr_lib_stmt_help]
    call diag_report
    jmp .Ltop_loop

.Ltop_sync:
    # Advance at least one token on error to guarantee termination
    call peek_kind
    cmp eax, TOK_EOF
    je .Ltop_mod_done
    call advance
    jmp .Ltop_loop

.Ltop_mod_done:
    mov qword ptr [rip + p_items], r12
    mov qword ptr [rip + p_items + 8], r13
    mov qword ptr [rip + p_stmts], r14
    mov qword ptr [rip + p_stmts + 8], r15
    jmp .Lpar_ret

# Errors that end the parse at once: unwinding level by level would report each of them again.
.Lp_too_deep:
    lea rdx, [rip + .Lerr_deep]
    lea rcx, [rip + .Lerr_deep_cause]
    lea r8, [rip + .Lerr_deep_help]
    jmp 1f
.Lp_structs_full:
    lea rdx, [rip + .Lerr_structs_full]
# rdx = title
.Lp_fatal:
    lea rcx, [rip + .Lerr_full_cause]
    lea r8, [rip + .Lerr_full_help]
1:  mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    xor r9d, r9d
    push 0
    call diag_report_tok
    mov rsp, qword ptr [rip + p_unwind]
    lea rbp, [rsp + 40]
    jmp .Lpar_fail

# parser_finish() -> rax (0 ok, -1 on error): add the implicit main of a script and link the items
.global parser_finish
parser_finish:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, qword ptr [rip + p_items]
    mov r13, qword ptr [rip + p_items + 8]
    mov r14, qword ptr [rip + p_stmts]
    mov r15, qword ptr [rip + p_stmts + 8]

.Ltop_done:
    # If there were top-level script statements (r14 != -1), synthesize an implicit fn main()
    cmp r14, -1
    je .Ltop_finish

    # Synthesize a fake token for "main" at end of g_toks
    mov rbx, qword ptr [rip + g_tok_count]
    mov rcx, rbx
    inc rcx
    mov qword ptr [rip + g_tok_count], rcx
    mov rdx, rbx
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    mov dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rdx + TOK_OFF_LINE], 1
    mov dword ptr [rdx + TOK_OFF_COL], 1
    mov dword ptr [rdx + TOK_OFF_LEN], 4
    lea rax, [rip + .Lstr_main]
    mov qword ptr [rdx + TOK_OFF_PTR], rax
    mov qword ptr [rdx + TOK_OFF_IVAL], 0

    # Create NODE_BLOCK holding r14
    mov edi, NODE_BLOCK
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r14
    mov r15, rax            # body block idx

    # Create NODE_FN for implicit main()
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], -1      # no params
    mov qword ptr [rdx + NODE_OFF_B], r15     # body block
    mov qword ptr [rdx + NODE_OFF_C], TY_VOID # ret type
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0   # 0 params

    # Append synthetic main to top-level list
    cmp r12, -1
    jne .Ltop_add_main
    mov r12, rax
    jmp .Ltop_finish
.Ltop_add_main:
    mov rcx, r13
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax

.Ltop_finish:
    mov rax, qword ptr [rip + g_root_node]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rax + NODE_OFF_A], r12

    cmp qword ptr [rip + g_err_count], 0
    jne .Lpar_fail
    xor eax, eax
    jmp .Lpar_ret
.Lpar_fail:
    mov rax, -1
.Lpar_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# p_parse_struct_with_bounds(edi=flags) -> eax (0 ok, -1 on error)
# Runs parse_struct(edi) and, when a new generic struct template is registered,
# saves its 4 trait bound bitmasks from p_tparam_bounds into g_gstructs[gsid]+992..1023 (#612).
p_parse_struct_with_bounds:
    push rbx
    mov rbx, qword ptr [rip + g_gstruct_count]
    cmp rbx, GSTRUCT_MAX
    jae 0f
    mov rcx, rbx
    shl rcx, GSTRUCT_SHIFT
    lea rdx, [rip + g_gstructs]
    add rcx, rdx
    mov qword ptr [rcx + 992], 0
    mov qword ptr [rcx + 1000], 0
    mov qword ptr [rcx + 1008], 0
    mov qword ptr [rcx + 1016], 0
0:  call parse_struct
    cmp rbx, qword ptr [rip + g_gstruct_count]
    jae 1f
    shl rbx, GSTRUCT_SHIFT
    lea rcx, [rip + g_gstructs]
    add rcx, rbx
    lea rdx, [rip + p_tparam_bounds]
    mov r8, qword ptr [rdx + 0];  mov qword ptr [rcx + 992],  r8
    mov r8, qword ptr [rdx + 8];  mov qword ptr [rcx + 1000], r8
    mov r8, qword ptr [rdx + 16]; mov qword ptr [rcx + 1008], r8
    mov r8, qword ptr [rdx + 24]; mov qword ptr [rcx + 1016], r8
1:  pop rbx
    ret

SEC_RODATA
.Lerr_dup_tparam:       .asciz "duplicate generic type parameter name"
.Lerr_dup_tparam_cause: .asciz "this generic parameter list already declares a type parameter with the same name"
.Lerr_dup_tparam_help:  .asciz "use distinct names for each generic type parameter, e.g. '<T, U>'"
.Lerr_tbound_title:     .asciz "type does not satisfy required trait bound"
.Lerr_tbound_cause:     .asciz "a generic type argument must implement every trait listed in its bound"
.Lerr_tbound_help:      .asciz "add 'impl TraitName for TypeName { ... }' for this type"
SEC_TEXT

# parse_import() -> eax (0 ok, -1 on error):
#   import { a, b as c } from "./path";
