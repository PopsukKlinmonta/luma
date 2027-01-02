# compiler/backend/arm64/modules/stmt.inc — Statements, control flow & NEON loops
# Preserve both potential result registers across arbitrary cleanup calls.
a64_emit_deferred_return:
    cmp qword ptr [rip + backend_defer_frame], 0
    je 1f
    call a64_push_x0
    mov edi, 0xFD0007E0; call a64_emit32    # str d0, [sp, #8]
    mov edi, DEFER_EXIT_RETURN
    call backend_emit_deferred
    mov edi, 0xFD4007E0; call a64_emit32    # ldr d0, [sp, #8]
    xor edi, edi
    call a64_pop
1:  ret

# --- Statements ---
a64_emit_block:
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
a64_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1
    je 2f
    mov rdi, rbx
    cmp qword ptr [rip + backend_defer_frame], 0
    jne 11f                                 # fused exits would skip cleanup
    call a64_try_fcsel_ret_chain
    cmp rax, -2
    je 10f
    mov rbx, rax
    jmp 1b
10: mov rdi, rbx
    call a64_try_peel_half_div
    cmp rax, -2
    je 101f
    mov rbx, rax
    jmp 1b
101:mov rdi, rbx
    call a64_try_peel_div1
    cmp rax, -2
    je 11f
    mov rbx, rax
    jmp 1b
11: mov rdi, rbx
    call a64_emit_stmt
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

a64_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push 0                                  # [rbp - 48] this loop owns a mark

    cmp rdi, -1
    je .Las_ret
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    call a64_trap_island
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;         je .Las_let
    cmp eax, NODE_ASSIGN;      je .Las_assign
    cmp eax, NODE_INDEX_ASSIGN;je .Las_idx_assign
    cmp eax, NODE_FIELD_ASSIGN;je .Las_field_assign
    cmp eax, NODE_IF;          je .Las_if
    cmp eax, NODE_WHILE;       je .Las_while
    cmp eax, NODE_FOR;         je .Las_for
    cmp eax, NODE_FOR_RANGE;   je .Las_for_range
    cmp eax, NODE_FOR_EACH;    je .Las_for_each
    cmp eax, NODE_SWITCH;      je .Las_switch
    cmp eax, NODE_TRY;         je .Las_try
    cmp eax, NODE_BREAK;       je .Las_break
    cmp eax, NODE_CONTINUE;    je .Las_continue
    cmp eax, NODE_RETURN;      je .Las_return
    cmp eax, NODE_EXPR_STMT;   je .Las_expr
    cmp eax, NODE_BLOCK;       je .Las_block
    jmp .Las_ret

.Las_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx
    call a64_var_type
    mov r14d, eax
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz .Las_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE
    jb .Las_let_scalar
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Las_let_scalar
    # Array initialization
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r14d
    call a64_emit_arr_init
    jmp .Las_ret
.Las_let_scalar:
    test r14d, VMETA_BYREF
    jnz .Las_let_int
    cmp r14b, TY_F64
    jne .Las_let_int
    cmp ebx, A64_MAX_VARS
    jae 1f
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 32
    jl 1f
    sub eax, 32
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    xor edx, edx
    call a64_emit_fexpr_into                # evaluate f64 directly into d<var>!
    jmp .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, ebx
    xor esi, esi
    call a64_store_fvar
    jmp .Las_ret
.Las_let_int:
    cmp ebx, A64_MAX_VARS; jae .Las_let_int_std
    # Escape-free dead materialization: if `let d = path.dirname(p)` only ever uses `d.len()`,
    # compute exact dirname length via op 26 (0 alloc, 0 copy, 7 insns on last-slash cache hit!)
    mov rcx, qword ptr [rip + a64_var_flags]
    movzx eax, byte ptr [rcx + rbx]
    and eax, 15
    cmp eax, 4; jne .Las_let_int_reg
    mov rcx, qword ptr [rip + a64_var_klen_off]
    mov r14d, dword ptr [rcx + rbx * 4]
    test r14d, r14d; jz .Las_let_int_reg
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Las_let_int_reg
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Las_let_int_reg
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, BUILTIN_PATH_DIRNAME; je 1f
    cmp ecx, BUILTIN_PATH_BASENAME; je 1f
    cmp ecx, BUILTIN_PATH_EXT; jne .Las_let_int_reg
1:  mov rdi, rax
    mov esi, ecx
    mov edx, r14d
    call a64_emit_path_len_cache
    jmp .Las_ret
.Las_let_int_reg:
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rbx * 4]
    cmp r15d, 0; jl .Las_let_int_std
    cmp r15d, 32; jge .Las_let_int_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r15d
    mov edx, r14d
    call a64_emit_expr_into_xreg
    mov rcx, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, eax; jz .Las_ret
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF80003A1; or edi, eax        # stur x1, [x29, #-klen_off]
    call a64_emit32
    jmp .Las_ret
.Las_let_int_std:
    call a64_expr_a
    cmp ebx, A64_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, eax; jz 1f
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF80003A1; or edi, eax        # stur x1, [x29, #-klen_off]
    call a64_emit32
1:  mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Las_ret

.Las_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx
    call a64_var_type
    mov r14d, eax
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz .Las_agg_assign
    test r14d, VMETA_BYREF
    jnz .Las_byref_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE
    jb .Las_asg_scalar
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Las_asg_scalar
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    mov edx, r14d
    call a64_emit_arr_init
    jmp .Las_ret
# a64_vec_elem_size(edi=vec_or_sb_or_map_ty) -> eax
a64_vec_elem_size:
    movzx eax, dil
    cmp eax, TY_SB
    jne 1f
    mov eax, 1
    ret
1:  cmp eax, TY_VEC_AGG
    jne 15f
    call ty_vec_elem
    mov edi, eax
    jmp ty_elem_stride
15: cmp eax, TY_MAP
    jb 2f
    mov eax, 24
    ret
2:  and eax, 15
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    ret

# a64_rhs_is_byref_vec(rdi=rhs_node_idx) -> eax (1 if NODE_IDENT of VMETA_BYREF param)
a64_rhs_is_byref_vec:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call a64_var_type
    test eax, VMETA_BYREF
    jz 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# a64_emit_vec_assign_body(edi=vec_ty, rsi=rhs_node_idx): transfers [x1] (&src) -> [x2] (&dst)
a64_emit_vec_assign_body:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    mov edi, 0xEB02003F; call a64_word_b_eq    # cmp x1, x2 ; b.eq skip
    mov r13, rax
    WORD_PAIR 0xA9BF0BE1, 0xAA0203E0  # stp x1, x2, [sp, #-16]! ; mov x0, x2 (&dst)
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    mov edi, 0xA8C10BE1; call a64_emit32    # ldp x1, x2, [sp], #16
    mov rdi, r12
    call a64_rhs_is_byref_vec
    test eax, eax
    jnz .Lavab_clone
    # Move 24B [x1] -> [x2] and zero [x1]
    WORDS
    .long 0xF9400023         # ldr x3, [x1, #0]
    .long 0xF9000043         # str x3, [x2, #0]
    .long 0xF9400423         # ldr x3, [x1, #8]
    .long 0xF9000443         # str x3, [x2, #8]
    .long 0xF9400823         # ldr x3, [x1, #16]
    .long 0xF9000843         # str x3, [x2, #16]
    .long 0xF900003F         # str xzr, [x1, #0]
    .long 0xF900043F         # str xzr, [x1, #8]
    .long 0xF900083F         # str xzr, [x1, #16]
    WORDS_END
    jmp .Lavab_patch
.Lavab_clone:
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2 (&dst)
    mov edi, ebx; call a64_vec_elem_size
    movzx ecx, bl
    cmp ecx, TY_MAP; jb 1f
    or eax, 0x80000000                      # bit 31 marks Map/Set full-table clone (#535)
1:  mov esi, eax; mov edi, 2; call a64_mov_imm64 # x2 = elem_size | flag
    mov edi, HELPER_VEC_CLONE; call a64_helper_direct
.Lavab_patch:
    mov edi, r13d
    call a64_patch_b19_here
    pop r13
    pop r12
    pop rbx
    ret

.Las_byref_assign:
    call a64_expr_a  # x0 = src aggregate ptr
    call a64_mov_x1_x0    # mov x1, x0
    mov edi, ebx
    call a64_load_var_x2  # x2 = dst aggregate ptr (*p)
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_ret
1:  # A mutable parameter can refer to a field with no slot padding.
    mov edi, r14d
    and edi, ~VMETA_BYREF
    call ty_exact_size
    mov edi, eax
    call a64_emit_agg_copy_bytes
    jmp .Las_ret
.Las_agg_assign:
    mov r13d, eax                           # byte size (multiple of 8)
    # Copy Elision for non-Vec/SB/Map structs:
    #   let v = sret_fn(...)    -> pass &v (or sret_ptr if NRVO!) directly!
    #   let v = Struct { ... }  -> construct fields directly into &v (or sret_ptr if NRVO)!
    #   v = Struct { ... }      -> construct directly into &v when RHS doesn't read v!
    movzx eax, r14b
    cmp eax, TY_SB; jb .Las_agg_elide_chk
    cmp eax, TY_SLICE_BASE; jb .Las_agg_std
.Las_agg_elide_chk:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Las_agg_std
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_STRUCT_LIT
    jne .Las_agg_elide_call
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    je .Las_agg_do_slit
    push rdi
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx
    call a64_node_uses_var
    pop rdi
    test eax, eax; jnz .Las_agg_std         # v = Struct { ... v ... } -> must use temp!
.Las_agg_do_slit:
    mov esi, ebx; xor edx, edx
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 10f
    xor esi, esi; mov edx, 1                # NRVO -> construct directly into sret_ptr (var 0)!
10: call a64_emit_struct_lit_into
    jmp .Las_ret
.Las_agg_elide_call:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne .Las_agg_std
    cmp eax, NODE_CALL; jne .Las_agg_std
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Las_agg_std
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Las_agg_std
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Las_agg_std
    mov esi, ebx; xor edx, edx
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 11f
    xor esi, esi; mov edx, 1                # NRVO -> forward sret_ptr (var 0) directly!
11: call a64_emit_user_call
    jmp .Las_ret
.Las_agg_std:
    call a64_expr_a  # x0 = src aggregate ptr
    call a64_mov_x1_x0    # mov x1, x0
    mov edi, ebx
    call a64_lea_var_x2  # x2 = &dst_slot
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_ret
1:  mov edi, r13d
    call a64_emit_agg_copy
    jmp .Las_ret
.Las_asg_scalar:
    test r14d, VMETA_BYREF
    jnz .Las_asg_int
    cmp r14b, TY_F64
    jne .Las_asg_int
    cmp ebx, A64_MAX_VARS
    jae 1f
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 32
    jl 1f
    sub eax, 32
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    xor edx, edx
    call a64_emit_fexpr_into
    jmp .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, ebx
    xor esi, esi
    call a64_store_fvar
    jmp .Las_ret
.Las_asg_int:
    cmp ebx, A64_MAX_VARS; jae .Las_asg_int_std
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rbx * 4]
    cmp r15d, 0; jl .Las_asg_int_std
    cmp r15d, 32; jge .Las_asg_int_std
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r15d
    mov edx, r14d
    call a64_emit_expr_into_xreg
    jmp .Las_ret
.Las_asg_int_std:
    call a64_expr_a
    mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Las_ret

# a64_emit_expr_into_xreg(rdi=expr_idx, esi=dst_xreg(0..31), edx=target_ty):
# Evaluates expr directly into x<dst> without intermediate mov x<dst>, x0 or stack spills.
a64_emit_expr_into_xreg:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r13, rdi                            # expr_idx
    mov r14d, esi                           # dst_xreg
    mov r15d, edx                           # target_ty
    cmp r13, -1; je .Laer_fb
    mov r12, r13
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT; jne .Laer_chk_id
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_mov_imm64
    jmp .Laer_ret

.Laer_chk_id:
    cmp eax, NODE_IDENT; jne .Laer_chk_bin
    mov rdi, r13; call a64_try_ireg
    cmp eax, 0; jl .Laer_fb
    cmp eax, r14d; je .Laer_ret
    mov edi, r14d; mov esi, eax; call a64_mov_rr
    jmp .Laer_ret

.Laer_chk_bin:
    cmp eax, NODE_BINARY; jne .Laer_fb
    # Only specialize 64-bit i64/u64/ptr ops into 64-bit target types
    movzx eax, r15b
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; je 1f
    cmp eax, TY_PTR; jne .Laer_fb
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_U64; je 2f
    cmp eax, TY_PTR; jne .Laer_fb
2:  mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]

    # Check if RHS is NODE_INT: +/- imm12, & mask, <</>> imm6
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Laer_bin_nonimm
    mov r8, qword ptr [rcx + NODE_OFF_A]    # imm64
    cmp ebx, TOK_PLUS;       je .Laer_imm_addsub
    cmp ebx, TOK_MINUS;      je .Laer_imm_addsub
    cmp ebx, TOK_PLUS_WRAP;  je .Laer_imm_addsub
    cmp ebx, TOK_MINUS_WRAP; je .Laer_imm_addsub
    cmp ebx, TOK_SLASH;      je .Laer_imm_divmod
    cmp ebx, TOK_PERCENT;    je .Laer_imm_divmod
    cmp ebx, TOK_STAR;       je .Laer_imm_mul
    cmp ebx, TOK_STAR_WRAP;  je .Laer_imm_mul
    cmp ebx, TOK_AMP;        je .Laer_imm_and
    cmp ebx, TOK_SHL;        je .Laer_imm_shl
    cmp ebx, TOK_SHR;        je .Laer_imm_shr
    jmp .Laer_fb

.Laer_imm_mul:
    push r8
    mov rdi, r12; call a64_set_loc
    pop r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r8
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov r8d, r14d
    call a64_try_const_mul
    test eax, eax
    jnz .Laer_ret
    jmp .Laer_fb

.Laer_imm_divmod:
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r8
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov r8d, r14d
    call a64_try_const_divmod
    pop r8
    test eax, eax
    jnz .Laer_ret
    jmp .Laer_fb

.Laer_imm_addsub:
    cmp r8, 4095; ja .Laer_fb
    push r8
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov edi, r8d; shl edi, 10; or edi, eax; or edi, r14d
    cmp ebx, TOK_PLUS_WRAP;  je .Laer_ia_noovf
    cmp ebx, TOK_MINUS_WRAP; je .Laer_ia_noovf
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je .Laer_ia_noovf
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laer_ia_noovf
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 2f
    or edi, 0xF1000000; call a64_emit32     # subs xDst, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 3f; mov edi, 3
3:  call a64_trap_ne; jmp .Laer_ret
2:  or edi, 0xB1000000; call a64_emit32     # adds xDst, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 4f; mov edi, 2
4:  call a64_trap_ne; jmp .Laer_ret
.Laer_ia_noovf:
    cmp ebx, TOK_PLUS; je 5f
    cmp ebx, TOK_PLUS_WRAP; je 5f
    or edi, 0xD1000000; call a64_emit32; jmp .Laer_ret # sub xDst, xRn, #imm12
5:  or edi, 0x91000000; call a64_emit32; jmp .Laer_ret # add xDst, xRn, #imm12

.Laer_imm_and:
    test r8, r8; jle .Laer_fb
    lea rax, [r8 + 1]; mov rcx, rax; dec rcx; test rax, rcx; jnz .Laer_fb
    bsf r8, rax; dec r8d
    push r8
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov edi, r8d; shl edi, 10; or edi, eax; or edi, r14d; or edi, 0x92400000
    call a64_emit32
    jmp .Laer_ret

.Laer_imm_shl:
    cmp r8, 63; ja .Laer_fb
    test r8d, r8d; jz .Laer_fb
    push r8
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov ecx, 64; sub ecx, r8d; and ecx, 63; shl ecx, 16
    mov edx, 63; sub edx, r8d; shl edx, 10
    mov edi, 0xD3400000; or edi, ecx; or edi, edx; or edi, eax; or edi, r14d
    call a64_emit32
    jmp .Laer_ret

.Laer_imm_shr:
    cmp r8, 63; ja .Laer_fb
    test r8d, r8d; jz .Laer_fb
    push r8
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  pop r8
    shl eax, 5
    mov ecx, r8d; shl ecx, 16
    mov edi, 0x9340FC00                     # asr xDst, xRn, #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 2f
    mov edi, 0xD340FC00                     # lsr xDst, xRn, #k
2:  or edi, ecx; or edi, eax; or edi, r14d
    call a64_emit32
    jmp .Laer_ret

.Laer_bin_nonimm:
    # Supported 3-op reg-reg / reg-expr ALU ops into x<dst>
    cmp ebx, TOK_AMP;        je 1f
    cmp ebx, TOK_PIPE;       je 1f
    cmp ebx, TOK_CARET;      je 1f
    cmp ebx, TOK_PLUS;       je 1f
    cmp ebx, TOK_MINUS;      je 1f
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    cmp ebx, TOK_MINUS_WRAP; je 1f
    cmp ebx, TOK_STAR_WRAP;  je 1f
    cmp ebx, TOK_STAR;       jne .Laer_fb
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Laer_fb
1:  call a64_ireg_a; mov r8d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg; mov r9d, eax
    cmp r8d, 0; jl .Laer_bn_chk_rhs
    cmp r9d, 0; jge .Laer_bn_emit           # BOTH in regs: xRn=r8d, xRm=r9d!
    # LHS in reg (r8d), RHS is complex -> eval RHS into x0, then xDst = x<r8d> op x0!
    push r8
    call a64_expr_b
    pop r8
    xor r9d, r9d                            # xRm = x0
    jmp .Laer_bn_emit
.Laer_bn_chk_rhs:
    cmp r9d, 0; jl .Laer_bn_chk_shift
    # LHS is complex, RHS in reg (r9d) -> eval LHS into x0, then xDst = x0 op x<r9d>!
    push r9
    call a64_expr_a
    pop r9
    xor r8d, r8d                            # xRn = x0
    jmp .Laer_bn_emit
.Laer_bn_chk_shift:
    # Hardware shifted-register RHS: `dst = expr <op> (xRm <<|>> #k)` (ZERO stack ops, 1 insn!)
    cmp ebx, TOK_STAR; je .Laer_fb
    cmp ebx, TOK_STAR_WRAP; je .Laer_fb
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_shifted_ireg
    cmp eax, 0; jl .Laer_fb
    push rax                                # xRm
    push rcx                                # shift_field
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  pop rcx                                 # shift_field
    pop r9                                  # xRm
    mov edi, r9d; shl edi, 16
    shl eax, 5; or edi, eax; or edi, ecx; or edi, r14d
    cmp ebx, TOK_AMP;        jne 20f; or edi, 0x8A000000; call a64_emit32; jmp .Laer_ret
20: cmp ebx, TOK_PIPE;       jne 21f; or edi, 0xAA000000; call a64_emit32; jmp .Laer_ret
21: cmp ebx, TOK_CARET;      jne 22f; or edi, 0xCA000000; call a64_emit32; jmp .Laer_ret
22: cmp ebx, TOK_PLUS_WRAP;  je 25f
    cmp ebx, TOK_MINUS_WRAP; je 26f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 24f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 24f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 23f
    or edi, 0xEB000000; call a64_emit32     # subs xDst, xRn, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 231f; mov edi, 3
231: call a64_trap_ne; jmp .Laer_ret
23: or edi, 0xAB000000; call a64_emit32     # adds xDst, xRn, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 232f; mov edi, 2
232: call a64_trap_ne; jmp .Laer_ret
24: cmp ebx, TOK_PLUS; je 25f
26: or edi, 0xCB000000; call a64_emit32; jmp .Laer_ret
25: or edi, 0x8B000000; call a64_emit32; jmp .Laer_ret
.Laer_bn_emit:
    # Emit: op x<r14d>, x<r8d>, x<r9d>
    mov edi, r9d; shl edi, 16
    mov eax, r8d; shl eax, 5
    or edi, eax; or edi, r14d
    cmp ebx, TOK_AMP;       jne 10f; or edi, 0x8A000000; call a64_emit32; jmp .Laer_ret
10: cmp ebx, TOK_PIPE;      jne 11f; or edi, 0xAA000000; call a64_emit32; jmp .Laer_ret
11: cmp ebx, TOK_CARET;     jne 12f; or edi, 0xCA000000; call a64_emit32; jmp .Laer_ret
12: cmp ebx, TOK_STAR;      je 121f
    cmp ebx, TOK_STAR_WRAP; jne 13f
121: or edi, 0x9B007C00; call a64_emit32; jmp .Laer_ret
13: cmp ebx, TOK_PLUS_WRAP;  je 14f
    cmp ebx, TOK_MINUS_WRAP; je 15f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 131f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 131f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 132f
    or edi, 0xEB000000; call a64_emit32     # subs xDst, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 133f; mov edi, 3
133: call a64_trap_ne; jmp .Laer_ret
132: or edi, 0xAB000000; call a64_emit32    # adds xDst, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 134f; mov edi, 2
134: call a64_trap_ne; jmp .Laer_ret
131: cmp ebx, TOK_PLUS; je 14f
15: or edi, 0xCB000000; call a64_emit32; jmp .Laer_ret # sub xDst, xRn, xRm
14: or edi, 0x8B000000; call a64_emit32; jmp .Laer_ret # add xDst, xRn, xRm

.Laer_fb:
    mov rdi, r13; call a64_emit_expr
    mov edi, r14d; xor esi, esi; call a64_mov_rr
.Laer_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_try_shifted_ireg(rdi=node_idx) -> eax (xRm 0..31 if `xRm << k` or `xRm >> k`, else -1),
#                                       ecx = (shift_type << 22) | (k << 10)
a64_try_shifted_ireg:
    cmp rdi, -1; je .Latsi_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Latsi_no
    mov edx, dword ptr [rax + NODE_OFF_AUX]
    cmp edx, TY_I64; je 1f
    cmp edx, TY_U64; jne .Latsi_no
1:  mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL; je 2f
    cmp ecx, TOK_SHR; jne .Latsi_no
2:  mov r8, qword ptr [rax + NODE_OFF_B]
    cmp r8, -1; je .Latsi_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Latsi_no
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, 63; ja .Latsi_no
    push rcx; push rdx; push r9
    mov rdi, qword ptr [rax + NODE_OFF_A]; call a64_try_ireg
    pop r9; pop rdx; pop rcx
    cmp eax, 0; jl .Latsi_no
    # Encode shift_type: LSL=0, LSR=1 (u64 >>), ASR=2 (i64 >>)
    xor r8d, r8d
    cmp ecx, TOK_SHL; je 3f
    mov r8d, 2
    cmp edx, TY_U64; jne 3f
    mov r8d, 1
3:  shl r8d, 22
    mov ecx, r9d; shl ecx, 10
    or ecx, r8d
    ret
.Latsi_no:
    mov eax, -1
    ret

.Las_idx_assign:
    # Fast zero-stack path for scalar array/slice/vec assign & compound assign
    call a64_emit_fast_idx_assign
    test eax, eax
    jnz .Las_ret
    # A = index, B = rhs, SYM = base var, EXTRA = TOK_ASSIGN or op, AUX = arr/slice type, TYPE = elem type
    call a64_expr_a
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a64_emit_elem_addr                 # x3 = element address
    # Save x3 on stack (str x3, [sp, #-16]!)
    mov edi, 0xF81F0FE3; call a64_emit32
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r14d, TOK_ASSIGN
    jne .Las_idx_compound
    call a64_expr_b
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Las_idx_agg
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret
.Las_idx_agg:
    WORD_PAIR 0xAA0003E1, 0xAA0303E2  # mov x1, x0 (src) ; mov x2, x3 (dst)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_elem_stride
    mov edi, eax
    call a64_emit_agg_copy_bytes
    jmp .Las_ret
.Las_idx_compound:
    call a64_expr_b
    call a64_mov_x1_x0    # mov x1, x0 (rhs)
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3                        # x0 = old elem
    # Save x3 across binop (binop clobbers x2, x3, x4)
    mov edi, 0xF81F0FE3; call a64_emit32
    mov rdi, r12
    call a64_set_loc
    mov edi, r14d
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_binop
    mov edi, 3; call a64_pop                # x3 = addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret

.Las_if:
    # The test that ran before the prologue, and that tail calls repeat, needs no copy here.
    mov rax, qword ptr [rip + a64_guard_fn]
    cmp rax, qword ptr [rip + a64_cur_fn_idx]
    jne 1f
    cmp r12, qword ptr [rip + eg_if]
    jne 1f
    cmp qword ptr [rip + eg_if + 8], 1
    je .Las_ret                             # its block is the base case
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    jmp .Las_ret
1:  mov rdi, r12
    call a64_try_if_fcsel
    test eax, eax
    jnz .Las_ret
    mov rdi, r12
    call a64_try_if_icsel
    test eax, eax
    jnz .Las_ret
    sub rsp, 72                             # [rsp+0..63]=u32 false_offs[16], [rsp+64]=cnt
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Las_if_noelse
    call a64_emit_b_ph
    mov r14, rax                            # b -> end
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]
    jae 2f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_stmt
    mov edi, r14d
    call a64_patch_b26_here
    add rsp, 72
    jmp .Las_ret
.Las_if_noelse:
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
3:  cmp rbx, qword ptr [rsp + 64]
    jae 4f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 3b
4:  add rsp, 72
    jmp .Las_ret

.Las_while:
    cmp qword ptr [rip + backend_defer_frame], 0
    jne 1f
    call a64_try_while_opt
    test eax, eax
    jnz .Las_ret
1:  sub rsp, 72
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    test eax, eax
    jnz .Las_while_unrot

    # Rotated loop: 1 branch per iteration (`b .Lcond; .Lbody: body; .Lcond: cmp; b.true .Lbody`)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_hoist_rand_enter
    push rax                                # save hoisted_rand flag on stack!
    call a64_emit_b_ph
    mov r14, rax                            # entry b -> .Lcond
    mov rbx, qword ptr [rip + g_code_len]   # .Lbody
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    mov r13, qword ptr [rip + g_code_len]   # .Lcond (continue target!)
    mov edi, r14d; mov rsi, r13; call a64_patch_b26
    mov qword ptr [rsp + 72], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    lea rsi, [rsp + 8]
    lea rdx, [rsp + 72]
    call a64_emit_branch_false
    # If single branch at end of condition, invert it to branch directly back to .Lbody!
    cmp qword ptr [rsp + 72], 1
    jne .Las_while_rot_multi
    mov eax, dword ptr [rsp + 8]
    lea rcx, [rax + 4]
    cmp rcx, qword ptr [rip + g_code_len]
    jne .Las_while_rot_multi
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    mov esi, ecx
    and esi, 0xFF000010
    cmp esi, 0x54000000                     # b.cond?
    jne 10f
    xor ecx, 1                              # invert cond4!
    mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_while_rot_end
10: mov esi, ecx
    and esi, 0x7E000000
    cmp esi, 0x34000000                     # cbz/cbnz?
    jne .Las_while_rot_multi
    xor ecx, 0x01000000                     # invert cbz <-> cbnz!
    mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_while_rot_end
.Las_while_rot_multi:
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
11: cmp rbx, qword ptr [rsp + 72]; jae .Las_while_rot_done
    mov edi, dword ptr [rsp + 8 + rbx * 4]; mov rsi, r15; call a64_patch_b19
    inc rbx; jmp 11b
.Las_while_rot_end:
    mov r15, qword ptr [rip + g_code_len]
.Las_while_rot_done:
    pop rax
    test eax, eax; jz 12f
    call a64_hoist_rand_exit
    mov r15, qword ptr [rip + g_code_len]
12: add rsp, 72
    mov rdi, r13
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_while_unrot:
    mov r13, qword ptr [rip + g_code_len]   # continue target
    call a64_rewind_loop_strings
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block
    call a64_emit_b_ph
    call a64_patch_b26_r13
    mov r15, qword ptr [rip + g_code_len]   # end
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]
    jae 2f
    mov edi, dword ptr [rsp + rbx * 4]
    mov rsi, r15
    call a64_patch_b19
    inc rbx
    jmp 1b
2:  add rsp, 72
    mov rdi, r13
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
.Las_end_loop:
    cmp dword ptr [rbp - 48], 0; je 4f
    call a64_rewind_loop_strings            # break or condition false
    dec qword ptr [rip + a64_str_active]
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
4:  dec qword ptr [rip + a64_loop_depth]
    jmp .Las_ret

.Las_for:
    # A=init, B=cond, C=step, D=body
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je 1f
    call a64_emit_stmt
1:  sub rsp, 72
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    test eax, eax
    jnz .Las_for_unrot
    cmp qword ptr [r12 + NODE_OFF_B], -1
    je .Las_for_unrot

    # Rotated for loop: `b .Lcond; .Lbody: body; .Lstep: step; .Lcond: cmp; b.true .Lbody`
    call a64_emit_b_ph
    mov r14, rax                            # entry b -> .Lcond
    mov rbx, qword ptr [rip + g_code_len]   # .Lbody
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call a64_emit_block
    mov r15, qword ptr [rip + g_code_len]   # .Lstep (continue target!)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je 10f
    call a64_emit_stmt
10: mov r13, qword ptr [rip + g_code_len]   # .Lcond
    mov edi, r14d; mov rsi, r13; call a64_patch_b26
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
    cmp qword ptr [rsp + 64], 1
    jne .Las_for_rot_multi
    mov eax, dword ptr [rsp]
    lea rcx, [rax + 4]
    cmp rcx, qword ptr [rip + g_code_len]
    jne .Las_for_rot_multi
    mov rdx, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rdx + rax]
    mov esi, ecx; and esi, 0xFF000010
    cmp esi, 0x54000000; jne 11f
    xor ecx, 1; mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_for_rot_end
11: mov esi, ecx; and esi, 0x7E000000
    cmp esi, 0x34000000; jne .Las_for_rot_multi
    xor ecx, 0x01000000; mov dword ptr [rdx + rax], ecx
    mov edi, eax; mov rsi, rbx; call a64_patch_b19
    jmp .Las_for_rot_end
.Las_for_rot_multi:
    call a64_emit_b_ph
    mov edi, eax; mov esi, ebx; call a64_patch_b26
    mov rbx, qword ptr [rip + g_code_len]
    xor r14d, r14d
12: cmp r14, qword ptr [rsp + 64]; jae .Las_for_rot_done
    mov edi, dword ptr [rsp + r14 * 4]; mov rsi, rbx; call a64_patch_b19
    inc r14; jmp 12b
.Las_for_rot_end:
    mov rbx, qword ptr [rip + g_code_len]
.Las_for_rot_done:
    add rsp, 72
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_for_unrot:
    mov r13, qword ptr [rip + g_code_len]   # cond top
    cmp dword ptr [rbp - 48], 0; jz 5f
    call a64_rewind_loop_strings
5:  mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je 2f
    mov rsi, rsp
    lea rdx, [rsp + 64]
    call a64_emit_branch_false
2:  mov rdi, qword ptr [r12 + NODE_OFF_D]
    call a64_emit_block
    mov r15, qword ptr [rip + g_code_len]   # step target (for continue)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je 3f
    call a64_emit_stmt
3:  call a64_emit_b_ph
    call a64_patch_b26_r13
    mov rbx, qword ptr [rip + g_code_len]   # end (for break)
    xor r14d, r14d
4:  cmp r14, qword ptr [rsp + 64]
    jae 41f
    mov edi, dword ptr [rsp + r14 * 4]
    mov rsi, rbx
    call a64_patch_b19
    inc r14
    jmp 4b
41: add rsp, 72
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

# Emit x0 += sum(x1[0..x2]) in source order. The four-way unroll still
# checks each prefix, even if a later element would cancel an overflow.
# edi = trap condition (VS for i64, CS for u64).
a64_emit_vec_sum64:
    push r13
    push r14
    mov r13d, edi
    mov edi, 0xF100105F; call a64_word_b_lo                # cmp x2, #4
    push rax        # [2] b.lo tail64
    mov r14, qword ptr [rip + g_code_len]
    WORD_PAIR 0xA8C11023, 0xA8C11825  # ldp x3, x4, [x1], #16 ; ldp x5, x6, [x1], #16
    mov edi, 0xAB030000; call a64_emit32  # adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 4f
    mov edi, r13d; call a64_trap_ne
4:  mov edi, 0xAB040000; call a64_emit32                # adds x0, x0, x4
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 5f
    mov edi, r13d; call a64_trap_ne
5:  mov edi, 0xAB050000; call a64_emit32                # adds x0, x0, x5
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 6f
    mov edi, r13d; call a64_trap_ne
6:  mov edi, 0xAB060000; call a64_emit32                # adds x0, x0, x6
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 7f
    mov edi, r13d; call a64_trap_ne
7:
    WORD_PAIR 0xD1001042, 0xF100105F  # sub x2, x2, #4 ; cmp x2, #4
    call a64_b_hs                  # b.hs loop4
    call a64_patch_b19_r14
    pop rdi; call a64_patch_b19_here # [2] tail64
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [3] cbz x2, done
    mov r14, qword ptr [rip + g_code_len]
    WORD_PAIR 0xF8408423, 0xAB030000  # ldr x3, [x1], #8 ; adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 8f
    mov edi, r13d; call a64_trap_ne
8:  mov edi, 0xF1000442; call a64_word_b_ne                # subs x2, x2, #1 ; b.ne tail64_loop
    call a64_patch_b19_r14
    pop rdi; call a64_patch_b19_here # [3]
    pop r14
    pop r13
    ret

# a64_try_vec_sum(rdi=r12 range node) -> eax=1 if specialized checked Vec<i64>/Vec<i32> sum emitted
a64_try_vec_sum:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lavs_no
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lavs_no
    mov r10, qword ptr [rip + g_nodes]
    # start must be NODE_INT(0)
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Lavs_no
    test dword ptr [rsi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lavs_no
    cmp qword ptr [rsi + NODE_OFF_A], 0; jne .Lavs_no
    # end must be NODE_LEN of v_var
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_LEN; jne .Lavs_no
    mov r8d, dword ptr [rsi + NODE_OFF_SYM]             # r8d = v_var
    mov r9d, dword ptr [r12 + NODE_OFF_SYM]             # r9d = i_var
    cmp r8d, A64_MAX_VARS; jae .Lavs_no
    cmp r9d, A64_MAX_VARS; jae .Lavs_no
    # body must be a single NODE_ASSIGN statement
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lavs_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Lavs_no
    mov edx, dword ptr [rax + NODE_OFF_SYM]             # edx = acc_var
    cmp edx, A64_MAX_VARS; jae .Lavs_no
    cmp edx, r9d; je .Lavs_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_I64; jne .Lavs_no
    # rhs must be NODE_BINARY(TOK_PLUS, TY_I64, NODE_IDENT(acc), v[i] or (v[i] as i64))
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lavs_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lavs_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lavs_no
    mov rsi, qword ptr [rax + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], edx; jne .Lavs_no
    mov rsi, qword ptr [rax + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I64
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_CAST; jne 1f
    cmp dword ptr [rsi + NODE_OFF_AUX], TY_I32; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_EXTRA], TY_I64; jne .Lavs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    mov edi, TY_VEC_BASE + TY_I32
1:  mov r11d, dword ptr [rcx + r8 * 4]
    and r11d, ~VMETA_BYREF
    cmp r11d, edi; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INDEX; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_AUX], edi; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r8d; jne .Lavs_no
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, r10
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT; jne .Lavs_no
    cmp dword ptr [rsi + NODE_OFF_SYM], r9d; jne .Lavs_no
    # Bail if any unsafe block exists in current function (avoid addrOf aliasing)
    push rdx; push rdi; push r8; push r9; push rax
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_UNSAFE
    pop rax; pop r9; pop r8; pop rdi; pop rdx
    jnz .Lavs_no

    push rbx
    push r13
    push r14
    push r15
    mov ebx, edx                                        # acc_var
    mov r13d, edi                                       # vec type (17=i64, 23=i32)
    push rax                                            # binary node ptr (for exact trap loc)
    # Load &vec into x2 -> x1 = data_ptr, x2 = len
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    test dword ptr [rcx + r8 * 4], VMETA_BYREF
    jnz 2f
    mov edi, r8d; call a64_lea_var_x2
    jmp 3f
2:  mov edi, r8d; call a64_load_var_x2
3:
    WORD_PAIR 0xF9400041, 0xF9400442  # ldr x1, [x2, #0] (data_ptr) ; ldr x2, [x2, #8] (len)
    pop rdi; call a64_set_loc                           # exact line:col for overflow traps
    mov edi, ebx; xor esi, esi; call a64_load_var       # x0 = sum
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [1] cbz x2, done
    cmp r13d, TY_VEC_BASE + TY_I64; jne .Lavs_i32

    mov edi, 6                                          # b.vs for signed sums
    call a64_emit_vec_sum64
    jmp .Lavs_done

.Lavs_i32:
    # --- Vec<i32> -> i64: NEON 8x i32/iter when len in [8..2^30] and sum in [-2^62, 2^62-1] ---
    mov edi, 0xF100205F; call a64_word_b_lo                # cmp x2, #8
    push rax        # [2] b.lo tail32
    mov edi, 3; mov rsi, 0x40000000; call a64_mov_imm64
    mov edi, 0xEB03005F; call a64_word_b_hi                # cmp x2, #2^30
    push rax        # [3] b.hi tail32
    # Check sum in [-2^62, 2^62 - 1]: (sum + 2^62) <u 2^63 <=> sign bit of (sum + 2^62) is 0!
    mov edi, 3; mov rsi, 0x4000000000000000; call a64_mov_imm64
    WORD_PAIR 0x8B030004, 0xF100009F  # add x4, x0, x3 ; cmp x4, #0
    call a64_b_lt; push rax       # [4] b.lt tail32
    # NEON loop: zero v6, v7 (movi v6.2d, #0 = 0x6F00E406; movi v7.2d, #0 = 0x6F00E407)
    WORD_PAIR 0x6F00E406, 0x6F00E407  # movi v6.2d, #0 ; movi v7.2d, #0
    mov r14, qword ptr [rip + g_code_len]
    WORDS
    .long 0xACC10420         # ldp q0, q1, [x1], #32
    .long 0x0F20A402         # sxtl v2.2d, v0.2s
    .long 0x4F20A403         # sxtl2 v3.2d, v0.4s
    .long 0x0F20A424         # sxtl v4.2d, v1.2s
    .long 0x4F20A425         # sxtl2 v5.2d, v1.4s
    .long 0x4EE284C6         # add v6.2d, v6.2d, v2.2d
    .long 0x4EE384E7         # add v7.2d, v7.2d, v3.2d
    .long 0x4EE484C6         # add v6.2d, v6.2d, v4.2d
    .long 0x4EE584E7         # add v7.2d, v7.2d, v5.2d
    .long 0xD1002042         # sub x2, x2, #8
    .long 0xF100205F         # cmp x2, #8
    WORDS_END
    call a64_b_hs                  # b.hs neon32_loop
    call a64_patch_b19_r14
    WORD_PAIR 0x4EE784C6, 0x5EF1B8C6  # add v6.2d, v6.2d, v7.2d ; addp d6, v6.2d
    WORD_PAIR 0x9E6600C3, 0x8B030000  # fmov x3, d6 ; add x0, x0, x3 (proven no overflow)
    mov r15, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [4]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [3]
    pop rdi; mov rsi, r15; call a64_patch_b19           # [2]
    mov edi, 2; call a64_emit_cbz_ph; push rax          # [5] cbz x2, done
    mov r14, qword ptr [rip + g_code_len]
    WORD_PAIR 0xB8804423, 0xAB030000  # ldrsw x3, [x1], #4 ; adds x0, x0, x3
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 9f
    mov edi, 6; call a64_trap_ne
9:  mov edi, 0xF1000442; call a64_word_b_ne                # subs x2, x2, #1 ; b.ne tail32_loop
    call a64_patch_b19_r14
    pop rdi; call a64_patch_b19_here # [5]
.Lavs_done:
    pop rdi; call a64_patch_b19_here # [1]
    mov edi, ebx; xor esi, esi; call a64_store_var
    pop r15; pop r14; pop r13; pop rbx
    mov eax, 1
    ret
.Lavs_no:
    xor eax, eax
    ret

# a64_expr_x67_safe(rdi=node_idx) -> eax (1 if a64_emit_expr never clobbers x6/x7)
a64_expr_x67_safe:
    cmp rdi, -1; je .Lax67_no
    push r12
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;   je .Lax67_yes
    cmp eax, NODE_BOOL;  je .Lax67_yes
    cmp eax, NODE_IDENT; je .Lax67_ident
    cmp eax, NODE_UNARY; je .Lax67_a
    cmp eax, NODE_CAST;  je .Lax67_cast
    cmp eax, NODE_BINARY; je .Lax67_bin
    cmp eax, NODE_CALL;  je .Lax67_call
    jmp .Lax67_no_pop
.Lax67_ident:
    cmp dword ptr [r12 + NODE_OFF_FLAGS], 0; jne .Lax67_no_pop
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je .Lax67_yes
    cmp eax, TY_BOOL; je .Lax67_yes
    cmp eax, TY_I8;   jb .Lax67_no_pop
    cmp eax, TY_U64;  jbe .Lax67_yes
    jmp .Lax67_no_pop
.Lax67_a:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lax67_no_pop
    cmp eax, TY_U64;  ja .Lax67_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_expr_x67_safe
    pop r12
    ret
.Lax67_cast:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_I8;  jb .Lax67_no_pop
    cmp eax, TY_U64; ja .Lax67_no_pop
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8;  jb .Lax67_no_pop
    cmp eax, TY_U64; ja .Lax67_no_pop
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_expr_x67_safe
    pop r12
    ret
.Lax67_call:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, BUILTIN_MEM_READ;   je 1f
    cmp eax, BUILTIN_MEM_READ8;  je 1f
    cmp eax, BUILTIN_MEM_READ16; je 1f
    cmp eax, BUILTIN_MEM_READ32; jne .Lax67_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_expr_x67_safe
    pop r12
    ret
.Lax67_bin:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lax67_no_pop
    cmp eax, TY_U64;  ja .Lax67_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_expr_x67_safe
    test eax, eax; jz .Lax67_no_pop
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_x67_safe
    pop r12
    ret
.Lax67_yes:
    mov eax, 1
    pop r12
    ret
.Lax67_no_pop:
    pop r12
.Lax67_no:
    xor eax, eax
    ret

# a64_expr_pure_no_var(rdi=node_idx, esi=forbidden_var_id) -> eax (1 if pure int, no call, no v)
a64_expr_pure_no_var:
    cmp rdi, -1; je .Lapnv_no
    push rbx
    push r12
    mov ebx, esi
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;  je .Lapnv_yes
    cmp eax, NODE_BOOL; je .Lapnv_yes
    cmp eax, NODE_IDENT; je .Lapnv_ident
    cmp eax, NODE_CAST;  je .Lapnv_cast
    cmp eax, NODE_UNARY; je .Lapnv_unary
    cmp eax, NODE_BINARY; je .Lapnv_bin
    jmp .Lapnv_no_pop
.Lapnv_ident:
    cmp dword ptr [r12 + NODE_OFF_FLAGS], 0; jne .Lapnv_no_pop
    cmp dword ptr [r12 + NODE_OFF_SYM], ebx; je .Lapnv_no_pop
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je .Lapnv_yes
    cmp eax, TY_BOOL; je .Lapnv_yes
    cmp eax, TY_I8;   jb .Lapnv_no_pop
    cmp eax, TY_U64;  jbe .Lapnv_yes
    jmp .Lapnv_no_pop
.Lapnv_cast:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_I8;  jb .Lapnv_no_pop
    cmp eax, TY_U64; ja .Lapnv_no_pop
1:  mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8;  jb .Lapnv_no_pop
    cmp eax, TY_U64; ja .Lapnv_no_pop
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call a64_expr_pure_no_var
    jmp .Lapnv_ret
.Lapnv_unary:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lapnv_no_pop
    cmp eax, TY_U64;  ja .Lapnv_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call a64_expr_pure_no_var
    jmp .Lapnv_ret
.Lapnv_bin:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64;  je 1f
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I8;   jb .Lapnv_no_pop
    cmp eax, TY_U64;  ja .Lapnv_no_pop
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call a64_expr_pure_no_var
    test eax, eax; jz .Lapnv_ret
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, ebx
    call a64_expr_pure_no_var
    jmp .Lapnv_ret
.Lapnv_yes:
    mov eax, 1
    jmp .Lapnv_ret
.Lapnv_no_pop:
    xor eax, eax
.Lapnv_ret:
    pop r12
    pop rbx
    ret
.Lapnv_no:
    xor eax, eax
    ret

# a64_expr_fits_62(rdi=node_idx) -> eax (1 if provably within [-2^62, 2^62-1])
a64_expr_fits_62:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT; je 1f
    cmp eax, NODE_BOOL; je 8f
    cmp eax, NODE_CAST; je 2f
    cmp eax, NODE_BINARY; je 3f
9:  xor eax, eax
    ret
1:  test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9b
    mov rax, qword ptr [rdi + NODE_OFF_A]
    mov rcx, 0xC000000000000000
    cmp rax, rcx; jl 9b
    mov rcx, 0x3FFFFFFFFFFFFFFF
    cmp rax, rcx; jg 9b
    jmp 8f
2:  mov eax, dword ptr [rdi + NODE_OFF_AUX]
    cmp eax, TY_I64; je 21f
    cmp eax, TY_I8; jb 9b
    cmp eax, TY_U32; jbe 8f
    jmp 9b
21: mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp a64_expr_fits_62
3:  cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_AMP; jne 9b
    mov rdi, qword ptr [rdi + NODE_OFF_B]
    cmp rdi, -1; je 9b
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INT; jne 9b
    mov rax, qword ptr [rdi + NODE_OFF_A]
    test rax, rax; js 9b
    mov rcx, 0x3FFFFFFFFFFFFFFF
    cmp rax, rcx; ja 9b
8:  mov eax, 1
    ret

# a64_guard_vec_sum_loop(rdi=r12 range node) -> eax=1 if emitted
# Sound guarded tail-hoist for:
#   for (const i of start..[=]end) { v[0] = expr; acc += v.sum(); }
# Uses x16=v_ptr, x17=tail_sum, x5=saved_v0 (all preserved across pure int exprs!).
a64_guard_vec_sum_loop:
    push rbp
    mov rbp, rsp
    push rbx
    push r13
    push r14
    push r15
    sub rsp, 64
    # [rbp-40]=v_id, [rbp-48]=expr_idx, [rbp-56]=acc_var, [rbp-64]=acc_reg,
    # [rbp-72]=s1_ptr, [rbp-80]=s2_bin_ptr, [rbp-88]=i_reg, [rbp-96]=end_reg
    # [rbp-104]=need_v0_guard

    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lagv_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz .Lagv_no

    # Body must be NODE_BLOCK with exactly 2 statements: s1, s2
    mov r10, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lagv_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lagv_no
    mov r13, qword ptr [rax + NODE_OFF_A]
    cmp r13, -1; je .Lagv_no
    shl r13, NODE_SHIFT; add r13, r10       # s1 ptr
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r14, -1; je .Lagv_no
    shl r14, NODE_SHIFT; add r14, r10       # s2 ptr
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lagv_no

    # s1: `v[0] = expr` on Vec<i64>
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lagv_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lagv_no
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_VEC_BASE + TY_I64; jne .Lagv_no
    mov ebx, dword ptr [r13 + NODE_OFF_SYM] # v_id
    cmp ebx, A64_MAX_VARS; jae .Lagv_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    and eax, ~VMETA_BYREF
    cmp eax, TY_VEC_BASE + TY_I64; jne .Lagv_no
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lagv_no
    shl rax, NODE_SHIFT; add rax, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lagv_no
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lagv_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lagv_no

    mov qword ptr [rbp - 40], rbx
    mov qword ptr [rbp - 72], r13
    mov rax, qword ptr [r13 + NODE_OFF_B]
    mov qword ptr [rbp - 48], rax
    mov rdi, rax
    mov esi, ebx
    call a64_expr_pure_no_var
    test eax, eax; jz .Lagv_no

    # s2: `acc = acc + v.sum()` (or `v.sum() + acc`)
    mov r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lagv_no
    mov r15d, dword ptr [r14 + NODE_OFF_SYM] # acc_var
    cmp r15d, A64_MAX_VARS; jae .Lagv_no
    cmp r15d, dword ptr [r12 + NODE_OFF_SYM]; je .Lagv_no
    cmp r15d, ebx; je .Lagv_no
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [rcx + r15 * 4], TY_I64; jne .Lagv_no
    mov rdx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rdx + r15 * 4]
    cmp eax, 0; jl .Lagv_no
    cmp eax, 32; jge .Lagv_no
    mov qword ptr [rbp - 56], r15
    mov qword ptr [rbp - 64], rax           # acc_reg

    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1; je .Lagv_no
    shl rax, NODE_SHIFT; add rax, r10       # s2_bin_ptr
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lagv_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lagv_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lagv_no
    mov qword ptr [rbp - 80], rax

    mov r8, qword ptr [rax + NODE_OFF_A]
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r8, -1; je .Lagv_no
    cmp r9, -1; je .Lagv_no
    shl r8, NODE_SHIFT; add r8, r10
    shl r9, NODE_SHIFT; add r9, r10
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; je 1f
    xchg r8, r9
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lagv_no
1:  cmp dword ptr [r8 + NODE_OFF_SYM], r15d; jne .Lagv_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_METHOD; jne .Lagv_no
    cmp dword ptr [r9 + NODE_OFF_SYM], BUILTIN_VEC_SUM; jne .Lagv_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lagv_no
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    cmp rcx, -1; je .Lagv_no
    shl rcx, NODE_SHIFT; add rcx, r10
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lagv_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lagv_no

    # Require i_var and end_var in registers (both standard in release mode)
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, A64_MAX_VARS; jae .Lagv_no
    mov r8d, dword ptr [rcx + rax * 4]
    cmp r8d, 0; jl .Lagv_no
    cmp r8d, 32; jge .Lagv_no
    mov qword ptr [rbp - 88], r8            # i_reg

    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    cmp eax, A64_MAX_VARS; jae .Lagv_no
    mov r9d, dword ptr [rcx + rax * 4]
    cmp r9d, 0; jl .Lagv_no
    cmp r9d, 32; jge .Lagv_no
    mov qword ptr [rbp - 96], r9            # end_reg

    # Bail if any unsafe block exists in current function (avoid addrOf aliasing)
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_UNSAFE
    jnz .Lagv_no

    # Clear hoisted constant cache so x16/x17 are exclusively v_ptr/tail_sum
    mov qword ptr [rip + a64_hc_cnt], 0

    # Emit start -> i_var, end -> end_var
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_store_var
    call a64_expr_b
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call a64_store_var

    # Empty-range skip: cmp xI, xEnd; b.ge/b.gt L_done
    mov edi, dword ptr [rbp - 96]; shl edi, 16
    mov eax, dword ptr [rbp - 88]; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_emit32
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 10                             # b.ge
    jz 2f
    mov edi, 12                             # b.gt
2:  call a64_emit_bcond_ph
    push rax                                # [rsp] = empty_done_ph

    # Load &v into x2 -> x16 = v_ptr, x1 = len
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    test dword ptr [rcx + rbx * 4], VMETA_BYREF
    jnz 3f
    mov edi, ebx; call a64_lea_var_x2
    jmp 4f
3:  mov edi, ebx; call a64_load_var_x2
4:  mov edi, 0xF9400050; call a64_emit32    # ldr x16, [x2, #0] (v_ptr)
    mov edi, 0xF9400441; call a64_emit32    # ldr x1, [x2, #8]  (len)
    # Check (len - 1) <= 0x3FFFFFFF
    mov edi, 0xF1000421; call a64_emit32    # subs x1, x1, #1
    mov edi, 3; mov rsi, 0x3FFFFFFF; call a64_mov_imm64
    mov edi, 0xEB03003F; call a64_word_b_hi    # cmp x1, x3
    push rax                                # [rsp] = fb1_ph (b.hi L_fallback)

    # Compute tail_sum into x17, verifying every v[1..len-1] fits i32
    mov edi, 0xD2800011; call a64_emit32    # mov x17, #0
    mov edi, 1; call a64_emit_cbz_ph
    push rax                                # [rsp] = hot_prep_ph (len == 1)
    mov edi, 0x91002202; call a64_emit32    # add x2, x16, #8

    # 2-element unrolled check loop when x1 >= 2
    mov edi, 0xF100083F; call a64_word_b_lo    # cmp x1, #2
    push rax                                # [rsp] = tail1_ph (b.lo)
    mov r14, qword ptr [rip + g_code_len]   # loop2_head
    WORD_PAIR 0xA8C11043, 0x93407C65  # ldp x3, x4, [x2], #16 ; sxtw x5, w3
    WORD_PAIR 0x93407C86, 0xEB05007F  # sxtw x6, w4 ; cmp x3, x5
    call a64_b_ne
    push rax                                # fb2a_ph
    mov edi, 0xEB06009F; call a64_word_b_ne    # cmp x4, x6
    push rax                                # fb2b_ph
    WORD_PAIR 0x8B030231, 0x8B040231  # add x17, x17, x3 ; add x17, x17, x4
    WORD_PAIR 0xD1000821, 0xF100083F  # sub x1, x1, #2 ; cmp x1, #2
    call a64_b_hs      # b.hs loop2_head
    call a64_patch_b19_r14

    # Pop fb2b, fb2a, tail1 (save fb2a/fb2b on stack order cleanly via r13/r14)
    pop r14                                 # fb2b
    pop r13                                 # fb2a
    pop rdi                                 # tail1_ph
    call a64_patch_b19_here
    mov edi, 1; call a64_emit_cbz_ph
    push rax                                # tail1_skip_ph
    WORD_PAIR 0xF9400043, 0x93407C65  # ldr x3, [x2] ; sxtw x5, w3
    mov edi, 0xEB05007F; call a64_word_b_ne  # cmp x3, x5
    mov r15, rax                            # fb3_ph
    mov edi, 0x8B030231; call a64_emit32    # add x17, x17, x3
    pop rdi                                 # tail1_skip_ph
    call a64_patch_b19_here
    pop rdi                                 # hot_prep_ph (len == 1)
    call a64_patch_b19_here

    # --- Hot loop: 0 loads, 0 stores, 1 checked adds per iteration! ---
    push r13                                # fb2a
    push r14                                # fb2b
    push r15                                # fb3
    mov r14, qword ptr [rip + g_code_len]   # hot_head

    mov rdi, qword ptr [rbp - 48]
    call a64_emit_expr                      # x0 = v0 (x16, x17 untouched)

    mov r15, -1
    mov rdi, qword ptr [rbp - 48]
    call a64_expr_fits_62
    test eax, eax; jnz 5f
    # Runtime guard: |v0| < 2^62  <==>  `adds x1, x0, x0; b.vs L_fallback`
    mov edi, 0xAB000001; call a64_emit32    # adds x1, x0, x0
    mov edi, 6; call a64_emit_bcond_ph      # b.vs L_fallback
    mov r15, rax
5:
    WORD_PAIR 0xAA0003E5, 0x8B110000  # mov x5, x0 (save latest v0) ; add x0, x0, x17 (exact v.sum())
    mov eax, dword ptr [rbp - 64]           # acc_reg
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0xAB000000                      # adds xAcc, xAcc, x0
    call a64_emit32
    mov rdi, qword ptr [rbp - 80]; call a64_set_loc
    mov edi, 6; call a64_trap_ne

    # Latch: for inclusive ranges compare before incrementing so end == i64.MAX does not wrap (#668)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 60f
    mov eax, dword ptr [rbp - 88]
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0x91000400                      # add xI, xI, #1
    call a64_emit32
    mov edi, dword ptr [rbp - 96]; shl edi, 16
    mov eax, dword ptr [rbp - 88]; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_word_b_lt
    call a64_patch_b19_r14
    jmp 61f
60: mov edi, dword ptr [rbp - 96]; shl edi, 16
    mov eax, dword ptr [rbp - 88]; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_word_b_eq                      # b.eq hot_exit
    mov r13, rax
    mov eax, dword ptr [rbp - 88]
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0x91000400                      # add xI, xI, #1
    call a64_emit32
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, r13; call a64_patch_b19_here
61:
    # Store final v[0] = x5 once on normal loop exit!
    mov edi, 0xF9000205; call a64_word_b    # str x5, [x16] ; b L_done
    mov r14, rax                            # hot_done_jmp

    # --- Patch all fallback jumps to L_fallback ---
    mov rsi, qword ptr [rip + g_code_len]
    cmp r15, -1; je 7f
    mov rdi, r15; call a64_patch_b19
7:  pop rdi; call a64_patch_b19_here # fb3
    pop rdi; call a64_patch_b19_here # fb2b
    pop rdi; call a64_patch_b19_here # fb2a
    pop rdi; call a64_patch_b19_here # fb1

    # --- L_fallback: exact ordered scalar loop (handles len==0, wide tail, |v0|>=2^62) ---
    push r14                                # save hot_done_jmp
    mov r14, qword ptr [rip + g_code_len]   # fb_head
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    test dword ptr [rcx + rbx * 4], VMETA_BYREF
    jnz 8f
    mov edi, ebx; call a64_lea_var_x2
    jmp 9f
8:  mov edi, ebx; call a64_load_var_x2
9:  mov edi, 0xF9400442; call a64_emit32    # ldr x2, [x2, #8] (len)
    mov rdi, qword ptr [rbp - 72]; call a64_set_loc
    mov edi, 2; call a64_emit_cbz_ph         # cbz x2, trap_idx(0, len=0)
    mov edi, eax; mov esi, 31; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    mov rdi, qword ptr [rbp - 48]; call a64_emit_expr # x0 = v0
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    test dword ptr [rcx + rbx * 4], VMETA_BYREF
    jnz 10f
    mov edi, ebx; call a64_lea_var_x2
    jmp 11f
10: mov edi, ebx; call a64_load_var_x2
11:
    WORD_PAIR 0xA9400841, 0xF9000020  # ldp x1, x2, [x2] (data, len) ; str x0, [x1]
    call a64_zero_x0  # mov x0, #0
    mov rdi, qword ptr [rbp - 80]; call a64_set_loc
    mov edi, 6                              # b.vs
    call a64_emit_vec_sum64
    mov eax, dword ptr [rbp - 64]
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0xAB000000                      # adds xAcc, xAcc, x0
    call a64_emit32
    mov edi, 6; call a64_trap_ne
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 120f
    mov eax, dword ptr [rbp - 88]
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0x91000400                      # add xI, xI, #1
    call a64_emit32
    mov edi, dword ptr [rbp - 96]; shl edi, 16
    mov eax, dword ptr [rbp - 88]; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_word_b_lt
    call a64_patch_b19_r14
    jmp 121f
120: mov edi, dword ptr [rbp - 96]; shl edi, 16
    mov eax, dword ptr [rbp - 88]; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xI, xEnd
    call a64_word_b_eq                      # b.eq fb_exit
    mov r13, rax
    mov eax, dword ptr [rbp - 88]
    mov edi, eax; shl edi, 5; or edi, eax
    or edi, 0x91000400                      # add xI, xI, #1
    call a64_emit32
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rdi, r13; call a64_patch_b19_here
121:
    # --- L_done: patch hot_done_jmp and empty_done_ph ---
    pop rdi; call a64_patch_b26_here # hot_done_jmp
    pop rdi; call a64_patch_b19_here # empty_done_ph

    mov eax, 1
    jmp .Lagv_ret
.Lagv_no:
    xor eax, eax
.Lagv_ret:
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop rbx
    leave
    ret

# a64_emit_for_range_reg(r12=range_node, edi=xI, esi=cmp_word, edx=is_const_end, ecx=is_unsigned)
# Unified emitter for both register-allocated range loop forms (constant end & dynamic reg end).
# Returns: eax=str_mark, rdx=exit_b19_off, rcx=continue_off.
a64_emit_for_range_reg:
    push rbp
    mov rbp, rsp
    push rbx
    push r13
    push r14
    push r15
    sub rsp, 48
    # [rbp-40]=cmp_word, [rbp-44]=is_const_end, [rbp-48]=is_unsigned,
    # [rbp-52]=hc_owned/eq_ph, [rbp-56]=fr_pushed, [rbp-60]=str_mark
    mov ebx, edi
    mov dword ptr [rbp - 40], esi
    mov dword ptr [rbp - 44], edx
    mov dword ptr [rbp - 48], ecx

    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 60], eax

    # Entry guard: cmp xI, #end/xEnd ; b.{ge,gt,hs,hi} exit
    mov edi, dword ptr [rbp - 40]; call a64_emit32
    cmp dword ptr [rbp - 48], 0; jne 10f
    mov edi, 10                             # signed b.ge
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jz 11f
    mov edi, 12                             # signed b.gt
    jmp 11f
10: mov edi, 2                              # unsigned b.hs
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jz 11f
    mov edi, 8                              # unsigned b.hi
11: call a64_emit_bcond_ph
    mov r14, rax                            # exit_b19_off

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_hc_enter
    mov dword ptr [rbp - 52], eax           # hc_owned

    mov r13, qword ptr [rip + g_code_len]   # body top
    cmp dword ptr [rbp - 60], 0; je 1f
    call a64_rewind_loop_strings
1:  call a64_safe_str_set

    # Push signed constant range [lo, hi] onto BCE stack only if depth < 8 (#829, #145)
    mov dword ptr [rbp - 56], 0
    cmp dword ptr [rbp - 48], 0; jne 19f
    cmp qword ptr [rip + a64_fr_depth], 8; jae 19f
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je 19f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 19f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 19f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je 19f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 19f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 19f
    mov rdx, qword ptr [rax + NODE_OFF_A]
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz 18f
    dec rdx
18: mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_fr_push
    mov dword ptr [rbp - 56], 1
19: mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block
    cmp dword ptr [rbp - 56], 0; je 20f
    call a64_fr_pop
20: cmp dword ptr [rbp - 52], 0; je 21f
    mov qword ptr [rip + a64_hc_cnt], 0
21: mov qword ptr [rip + a64_safe_str_var], 0
    mov qword ptr [rip + a64_safe_idx_var], 0
    mov r15, qword ptr [rip + g_code_len]   # step target (continue)

    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lafrr_excl
    cmp dword ptr [rbp - 44], 0
    jne .Lafrr_const_incl
    # Dynamic inclusive: cmp xI, xEnd; b.eq exit; add xI, #1; b top
    mov edi, dword ptr [rbp - 40]; call a64_word_b_eq
    mov dword ptr [rbp - 52], eax
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400
    call a64_word_b_to_r13
    mov edi, dword ptr [rbp - 52]
    call a64_patch_b19_here
    jmp .Lafrr_done
.Lafrr_excl:
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400
    call a64_emit32
    mov edi, dword ptr [rbp - 40]; call a64_emit32
    mov edi, 11                             # signed b.lt
    cmp dword ptr [rbp - 48], 0; je 22f
    mov edi, 3                              # unsigned b.lo
22: call a64_emit_bcond_ph
    call a64_patch_b19_r13
    jmp .Lafrr_done
.Lafrr_const_incl:
    # Inclusive with constant end <= 4095: increment can never overflow i64 or u64
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x91000400
    call a64_emit32
    mov edi, dword ptr [rbp - 40]; call a64_emit32
    mov edi, 13                             # signed b.le
    cmp dword ptr [rbp - 48], 0; je 23f
    mov edi, 9                              # unsigned b.ls
23: call a64_emit_bcond_ph
    call a64_patch_b19_r13
.Lafrr_done:
    mov eax, dword ptr [rbp - 60]           # str_mark
    mov rdx, r14                            # exit_b19_off
    mov rcx, r15                            # continue_off
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop rbx
    leave
    ret

.Las_for_range:
    cmp qword ptr [rip + backend_defer_frame], 0
    jne .Lafr_nounroll
    # Reject signed-only range loop rewrites when loop variable is unsigned (#145)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    movzx eax, al
    cmp eax, 14; jae 0f
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rax], 0; jne .Lafr_nounroll
0:  # A=start, B=end, C=body, SYM=i_var, D>>32=end_var, EXTRA&1=inclusive
    call a64_guard_vec_sum_loop
    test eax, eax
    jnz .Las_ret
    call a64_try_vec_sum
    test eax, eax
    jnz .Las_ret
    call a64_try_for_range_opt
    test eax, eax
    jnz .Las_ret
    # Small constant-bound unroll with hoisted f64 constant in d6 (e.g. `for (const i of 0..12)` in sqrtF):
    mov rdi, r12
    call a64_can_unroll_range
    test eax, eax
    jz .Lafr_nounroll
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, eax
    call a64_emit_unrolled_body
    jmp .Las_ret
.Lafr_nounroll:
    # Fast path: i_var in xI (constant end <= 4095 or end_var in xEnd), exclusive and inclusive
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, A64_MAX_VARS; jae .Lafr_slow
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl .Lafr_slow
    cmp eax, 32; jge .Lafr_slow
    mov r13d, eax                           # r13d = xI
    call a64_expr_a
    mov edi, ebx; xor esi, esi; call a64_store_var
    # Check if B is small non-negative NODE_INT (0..4095)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lafr_fast_dyn
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz .Lafr_fast_dyn
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 4095
    ja .Lafr_fast_dyn
    # Constant end in rcx (0..4095), xI in r13d
    mov r14d, ecx; shl r14d, 10
    mov eax, r13d; shl eax, 5
    or r14d, eax; or r14d, 0xF100001F        # cmp xI, #end
    mov r15d, 1                             # is_const_end = 1
    jmp .Lafr_call_reg
.Lafr_fast_dyn:
    # Dynamic end: evaluate end into end_var; if end_var is in xEnd, emit tight register loop!
    call a64_expr_b
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov r14d, eax                           # end_var_id
    mov edi, eax; xor esi, esi; call a64_store_var
    cmp r14d, A64_MAX_VARS; jae .Lafr_dyn_stk
    mov rdx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rdx + r14 * 4]
    cmp eax, 0; jl .Lafr_dyn_stk
    cmp eax, 32; jge .Lafr_dyn_stk
    mov r14d, eax; shl r14d, 16
    mov eax, r13d; shl eax, 5
    or r14d, eax; or r14d, 0xEB00001F        # cmp xI, xEnd
    xor r15d, r15d                          # is_const_end = 0
.Lafr_call_reg:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    movzx eax, al
    xor ecx, ecx
    cmp eax, 14; jae 1f
    lea r8, [rip + g_ty_unsigned]
    movzx ecx, byte ptr [r8 + rax]
1:  mov edi, r13d                           # xI
    mov esi, r14d                           # cmp_word
    mov edx, r15d                           # is_const_end
    call a64_emit_for_range_reg
    mov dword ptr [rbp - 48], eax
    mov r14, rdx
    mov r15, rcx
    mov rbx, qword ptr [rip + g_code_len]
    jmp .Lafr_done

.Lafr_dyn_stk:
    # xI is in reg, end_var spilled: fall into standard loop body (already stored start & end!)
    jmp .Lafr_loop_entry

.Lafr_slow:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    call a64_expr_b
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_store_var

.Lafr_loop_entry:
    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    mov r13, qword ptr [rip + g_code_len]   # top
    test eax, eax; jz 1f
    call a64_rewind_loop_strings
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = i
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call a64_load_var_x1  # x1 = end
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    movzx eax, al
    xor ecx, ecx
    cmp eax, 14; jae 0f
    lea rdx, [rip + g_ty_unsigned]
    movzx ecx, byte ptr [rdx + rax]
0:  test ecx, ecx; jnz 2f
    mov edi, 10                             # b.ge (signed exclusive: i >= end -> exit)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 1f
    mov edi, 12                             # b.gt (signed inclusive: i > end -> exit)
    jmp 1f
2:  mov edi, 2                              # b.hs (unsigned exclusive: i >= end -> exit)
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 1f
    mov edi, 8                              # b.hi (unsigned inclusive: i > end -> exit)
1:  call a64_emit_bcond_ph
    mov r14, rax                            # exit branch

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block

    mov r15, qword ptr [rip + g_code_len]   # step target (continue)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = i
    # If inclusive and i == end, exit without overflowing i64.MAX
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lafr_inc
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call a64_load_var_x1  # x1 = end
    mov edi, 0xEB01001F; call a64_word_b_eq    # cmp x0, x1 ; b.eq exit
    push rax
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    call a64_patch_b26_r13
    mov rbx, qword ptr [rip + g_code_len]
    pop rdi
    mov esi, ebx
    call a64_patch_b19
    jmp .Lafr_done
.Lafr_inc:
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    call a64_patch_b26_r13
    mov rbx, qword ptr [rip + g_code_len]
.Lafr_done:
    mov edi, r14d
    mov esi, ebx
    call a64_patch_b19
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_for_each:
    # A=array ident node, C=body, SYM=elem_var, D>>32=idx_var, AUX=elem_type
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM] # base array/slice var_id
    mov edi, ebx
    call a64_var_type
    push rax                                # [rsp] = arr_or_slice_type

    # idx_var = 0
    call a64_zero_x0
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_store_var

    inc qword ptr [rip + a64_loop_depth]
    call a64_mark_loop_strings
    mov dword ptr [rbp - 48], eax
    mov r13, qword ptr [rip + g_code_len]   # loop top
    test eax, eax; jz 1f
    call a64_rewind_loop_strings
1:
    # x0 = idx
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    xor esi, esi
    call a64_load_var
    # x1 = len
    mov rax, qword ptr [rsp]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lafe_vlen
    cmp ecx, TY_ARRAY_BASE
    jb .Lafe_slen
    mov edi, 1
    mov esi, eax
    shr esi, 16
    call a64_mov_imm64
    jmp .Lafe_cmp
.Lafe_vlen:
    mov edi, ebx
    mov esi, 1
    call a64_emit_vec_ptr                   # x1 = &vec (x0 = idx preserved)
    mov edi, 0xF9400421; call a64_emit32    # ldr x1, [x1, #8]
    jmp .Lafe_cmp
.Lafe_slen:
    lea edi, [ebx + 1]
    call a64_load_var_x1
.Lafe_cmp:
    mov edi, 0xEB01001F; call a64_word_b_ge    # cmp x0, x1 ; b.ge exit
    mov r14, rax

    # elem_var = arr[idx] (no bounds check needed: 0 <= idx < len)
    mov edi, ebx
    mov rsi, qword ptr [rsp]
    xor edx, edx
    call a64_emit_elem_addr
    mov edi, dword ptr [rsp]
    cmp dil, TY_VEC_AGG
    jne 1f
    shr edi, 16
    jmp 2f
1:  and edi, 15
2:  push rdi
    call ty_agg_size
    test eax, eax
    jnz .Lafe_agg
    pop rdi
    call a64_load_x3
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    jmp .Lafe_body
.Lafe_agg:
    mov edi, 0xAA0303E1; call a64_emit32    # mov x1, x3 (src)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_lea_var_x2  # x2 = &elem_var (dst)
    pop rdi
    call ty_elem_stride
    mov edi, eax
    call a64_emit_agg_copy_bytes
.Lafe_body:

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call a64_emit_block

    mov r15, qword ptr [rip + g_code_len]   # continue target
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    push rax
    mov edi, eax
    xor esi, esi
    call a64_load_var
    mov edi, 0x91000400; call a64_emit32    # add x0, x0, #1
    pop rdi
    xor esi, esi
    call a64_store_var
    call a64_emit_b_ph
    call a64_patch_b26_r13

    pop rax                                 # discard arr_type
    mov rbx, qword ptr [rip + g_code_len]   # break/exit target
    mov edi, r14d
    mov esi, ebx
    call a64_patch_b19
    mov rdi, r15
    mov rsi, qword ptr [rip + a64_cnt_offs]
    mov rdx, qword ptr [rip + a64_cnt_depths]
    lea rcx, [rip + a64_cnt_cnt]
    call a64_patch_loop_jumps
    mov rdi, rbx
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    jmp .Las_end_loop

.Las_jumps_full:
    call backend_too_many_jumps
.Las_break:
    mov r8, qword ptr [rip + a64_loop_depth]
    mov r9, qword ptr [rip + a64_sw_depth]
    test r9, r9
    jz 1f
    cmp r9, 64
    jae 1f
    lea r10, [rip + a64_sw_lstack]
    cmp r8, qword ptr [r10 + r9 * 8]
    jne 1f
    mov r8d, r9d
    or r8d, 0x40000000
    jmp 2f
1:  push r8
    mov rsi, r8
    mov edi, DEFER_EXIT_LOOP
    call backend_emit_deferred
    pop r8
2:  push r8
    call a64_emit_b_ph
    pop r8
    mov rcx, qword ptr [rip + a64_brk_cnt]
    cmp rcx, A64_MAX_JUMPS
    jae .Las_jumps_full
    mov rdx, qword ptr [rip + a64_brk_offs]
    mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + a64_brk_depths]
    mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + a64_brk_cnt]
    jmp .Las_ret

.Las_continue:
    mov rsi, qword ptr [rip + a64_loop_depth]
    mov edi, DEFER_EXIT_LOOP
    call backend_emit_deferred
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_cnt_cnt]
    cmp rcx, A64_MAX_JUMPS
    jae .Las_jumps_full
    mov rdx, qword ptr [rip + a64_cnt_offs]
    mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + a64_cnt_depths]
    mov r8, qword ptr [rip + a64_loop_depth]
    mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + a64_cnt_cnt]
    jmp .Las_ret

.Las_return:
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Las_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_F64
    je .Las_ret_f64
    cmp rdi, -1
    je 1f
    mov rcx, rdi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    # The accumulator check for an additive recursive return belongs
    # to the return statement. Its arguments keep their own locations.
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Las_tail_call
    cmp byte ptr [rax + FN_OFF_TRE_KIND], 2
    jne .Las_tail_call
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne .Las_tail_call
    mov rax, qword ptr [rip + a64_tre_return]
    push rax
    mov qword ptr [rip + a64_tre_return], r12
    call a64_emit_expr
    pop rax
    mov qword ptr [rip + a64_tre_return], rax
    jmp .Las_ret_finish
.Las_tail_call:
    # Pass 3: Direct tail-recursion elimination for scalar `return self(...)`
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 10f
    push rdi
    mov rdi, rcx
    call a64_try_emit_tail_self_call
    pop rdi
    test eax, eax
    jnz .Las_ret
10: call a64_emit_expr
    jmp .Las_ret_finish
1:  call a64_zero_x0
    jmp .Las_ret_finish
.Las_ret_f64:
    cmp rdi, -1
    je 2f
    mov rcx, rdi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 11f
    push rdi
    mov rdi, rcx
    call a64_try_emit_tail_self_call
    pop rdi
    test eax, eax
    jnz .Las_ret
11: xor esi, esi; xor edx, edx; call a64_emit_fexpr_into # native f64 return directly in d0!
    jmp .Las_ret_finish
2:  mov edi, 0x2F00E400; call a64_emit32    # movi d0, #0
.Las_ret_finish:
    cmp qword ptr [rip + a64_inl_ret_active], 0
    je 3f
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae .Las_ret
    lea rdx, [rip + a64_inl_ret_offs]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp .Las_ret
3:  call a64_emit_deferred_return
    call a64_emit_epilogue
    jmp .Las_ret

.Las_ret_sret:
    mov r14d, dword ptr [rax + FN_OFF_RET_TYPE]
    mov edi, r14d
    call ty_sret_size
    mov r13d, eax
    # NRVO / Copy Elision for non-Vec/SB/Map returns:
    #   return Struct { ... } -> construct directly into sret_ptr (var 0)!
    #   return sret_fn(...)   -> forward our sret_ptr (var 0) directly!
    movzx eax, r14b
    cmp eax, TY_SB; jb .Las_rs_elide
    cmp eax, TY_SLICE_BASE; jb .Las_rs_std
.Las_rs_elide:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Las_rs_std
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    jne 20f
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + a64_nrvo_var]
    je .Las_rs_done                         # NRVO: result is ALREADY in caller's sret_ptr!
20: cmp eax, NODE_STRUCT_LIT
    jne .Las_rs_elide_call
    xor esi, esi; mov edx, 1
    call a64_emit_struct_lit_into
    jmp .Las_rs_done
.Las_rs_elide_call:
    cmp eax, NODE_CALL; jne .Las_rs_std
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Las_rs_std
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Las_rs_std
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Las_rs_std
    xor esi, esi; mov edx, 1
    call a64_emit_user_call
    jmp .Las_rs_done
.Las_rs_std:
    call a64_expr_a  # x0 = src aggregate ptr
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi
    call a64_load_var_x2  # x2 = sret_ptr (var_id 0)
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d; mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_vec_assign_body
    jmp .Las_rs_done
1:  mov edi, r13d
    call a64_emit_agg_copy
.Las_rs_done:
    xor edi, edi
    xor esi, esi
    call a64_load_var                       # x0 = sret_ptr
    jmp .Las_ret_finish

.Las_switch:
    mov rdi, r12
    call a64_emit_switch
    jmp .Las_ret

.Las_try:
    mov rdi, r12
    call a64_emit_try
    jmp .Las_ret

.Las_field_assign:
    # Fast direct f64 field assignment (e.g. h.px = r.ox + r.dx * t) with zero stack push/pop
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    jne .Las_fa_std
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Las_fa_std
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into                # d0 = rhs
    # Compute base address (struct ptr in x0 or register/x29)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Las_fa_f64_cpx
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 10f
    xor ebx, ebx                            # NRVO -> store directly through sret_ptr (var 0)!
    jmp 11f
10: mov edi, ebx; call a64_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax
    jnz .Las_fa_f64_local
11: # BYREF struct ptr: use register directly if allocated
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl 1f
    cmp eax, 32; jge 1f
    jmp 2f
1:  mov edi, ebx; mov esi, 9; call a64_load_var
    mov eax, 9
2:  mov edx, dword ptr [r12 + NODE_OFF_AUX]
    test edx, 7; jnz 3f
    cmp edx, 32760; ja 3f
    shr edx, 3; shl edx, 10
    shl eax, 5
    or eax, edx; or eax, 0xFD000000         # str d0, [xBase, #off]
    mov edi, eax; call a64_emit32
    jmp .Las_ret
3:  mov esi, eax; mov edi, 9; call a64_mov_rr
    mov edi, 9; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32    # str d0, [x9]
    jmp .Las_ret
.Las_fa_f64_local:
    mov rcx, qword ptr [rip + a64_var_off]
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    sub edx, dword ptr [rcx + rbx * 4]
    cmp edx, -256; jl 4f
    cmp edx, 255; jg 4f
    and edx, 0x1FF; shl edx, 12; or edx, 0xFC0003A0 # stur d0, [x29, #signed_off]
    mov edi, edx; call a64_emit32
    jmp .Las_ret
4:  mov edi, ebx; mov esi, 9; call a64_lea_var
    mov edi, 9; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32
    jmp .Las_ret
.Las_fa_f64_cpx:
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    call a64_expr_a
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_add_reg_imm
    WORD_PAIR 0xFC4107E0, 0xFD000000  # ldr d0, [sp], #16 ; str d0, [x0]
    jmp .Las_ret
.Las_fa_std:
    # Fast direct tagged-enum field assignment (e.g. `h.mat = Material.Metal(s.refl)`) - zero temp slot/copy!
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Las_fa_slow
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Las_fa_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ENUM_VAL
    jne .Las_fa_slow
    mov r15, rax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax; jz .Las_fa_slow
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Las_fa_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Las_fa_slow
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    cmp ebx, dword ptr [rip + a64_nrvo_var]
    jne 12f
    xor ebx, ebx
    mov ecx, 1                              # NRVO -> is_ptr_var = 1 on var 0
    jmp 13f
12: mov edi, ebx; call a64_var_type
    mov edi, eax; call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setz cl                                 # is_ptr_var = 1 if byref, 0 if local struct
13: mov rdi, r15
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call a64_emit_enum_val_into
    jmp .Las_ret
.Las_fa_slow:
    call a64_expr_a  # x0 = base struct ptr
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call a64_add_reg_imm                    # x0 = &base.field
    call a64_push_x0                        # save field addr
    call a64_expr_b  # x0 = rhs value or agg ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Las_fa_agg
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r14d, TOK_ASSIGN
    jne .Las_fa_compound
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call a64_store_x3
    jmp .Las_ret
.Las_fa_compound:
    call a64_mov_x1_x0    # mov x1, x0 (rhs)
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3                        # x0 = old value
    mov edi, 0xF81F0FE3; call a64_emit32    # str x3, [sp, #-16]!
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_binop                     # x0 = result
    mov edi, 3; call a64_pop                # x3 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x3
    jmp .Las_ret
.Las_fa_agg:
    call a64_mov_x1_x0    # mov x1, x0 (src agg ptr)
    call a64_pop_x2                # x2 = &base.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_exact_size
    mov edi, eax
    call a64_emit_agg_copy_bytes
    jmp .Las_ret

.Las_expr:
    # Pass 3: Direct tail-recursion elimination for trailing void self-call (all branches, #622)
    cmp qword ptr [rip + a64_tre_eligible], 0
    je 1f
    mov rdx, qword ptr [rip + a64_tre_tail_cnt]
    test rdx, rdx
    jz 1f
    mov rax, r12
    sub rax, qword ptr [rip + g_nodes]
    shr rax, NODE_SHIFT
    lea rcx, [rip + a64_tre_tail_set]
    xor esi, esi
2:  cmp rsi, rdx
    jae 1f
    cmp dword ptr [rcx + rsi * 4], eax
    je 3f
    inc rsi
    jmp 2b
3:  mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je 1f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne 1f
    mov rdi, rcx
    call a64_try_emit_tail_self_call
    test eax, eax
    jnz .Las_ret
1:  call a64_expr_a
    jmp .Las_ret

.Las_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jz 1f
    mov rsi, qword ptr [rip + a64_loop_depth]
    mov rdx, qword ptr [rip + a64_try_frame]
    lea rcx, [rip + a64_emit_block]
    call backend_emit_defer_scope
    jmp .Las_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_stmts

.Las_ret:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Named stdlib_ext cache slot offsets (relative to x6 = state + 0x100 in stdlib_ext_blob.s, #804)
.equ A64_SE_STATE_BASE,      0x100
.equ A64_SE_SLOT_STRLEN,     0x40
.equ A64_SE_SLOT_LAST_SLASH, 0xA0
.equ A64_SE_SLOT_EXT_LEN,    0xB0
.equ A64_LDP_X8_X0_X9,       0xA9400128
.equ A64_LDP_X8_X2_X9,       0xA9400928

# a64_emit_path_len_cache(rdi=call_node_ptr, esi=builtin_id, edx=klen_off)
# Unified inline cache hit + cold stdlib_ext fallback for non-escaping path.{dirname,basename,ext}.
a64_emit_path_len_cache:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov ebx, esi
    mov r14d, edx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0; jl 10f
    mov edi, 1; mov esi, eax; call a64_mov_rr
    jmp 11f
10: mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    call a64_mov_x1_x0
11: cmp qword ptr [rip + g_bss_size], 0x61000
    jae 12f
    mov qword ptr [rip + g_bss_size], 0x61000
12: mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000009; call a64_emit32    # adrp x9, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418129; call a64_emit32    # add x9, x9, #0x60, lsl #12
    cmp ebx, BUILTIN_PATH_BASENAME; je .Laplc_base
    cmp ebx, BUILTIN_PATH_EXT; je .Laplc_ext
    # path.dirname -> op 26
    mov edi, A64_SE_STATE_BASE + A64_SE_SLOT_LAST_SLASH
    shl edi, 12; or edi, A64_LDP_X8_X2_X9
    call a64_emit32                         # ldp x8, x2, [x9, #0x1A0]
    mov edi, 0xEB08003F; call a64_word_b_ne # cmp x1, x8 ; b.ne miss
    mov r13, rax
    mov r15, -1
    WORD_PAIR 0xF100045F, 0xD2800028        # cmp x2, #1 ; mov x8, #1
    mov edi, 0x9A88A041; call a64_word_b    # csel x1, x2, x8, ge ; b done
    mov ebx, 26
    jmp .Laplc_cold
.Laplc_base:
    # path.basename -> op 18
    mov edi, A64_SE_STATE_BASE + A64_SE_SLOT_LAST_SLASH
    shl edi, 12; or edi, A64_LDP_X8_X2_X9
    call a64_emit32                         # ldp x8, x2, [x9, #0x1A0]
    mov edi, 0xEB08003F; call a64_word_b_ne # cmp x1, x8 ; b.ne miss1
    mov r13, rax
    mov edi, A64_SE_STATE_BASE + A64_SE_SLOT_STRLEN
    shl edi, 12; or edi, A64_LDP_X8_X0_X9
    call a64_emit32                         # ldp x8, x0, [x9, #0x140]
    mov edi, 0xEB08003F; call a64_word_b_ne # cmp x1, x8 ; b.ne miss2
    mov r15, rax
    WORD_PAIR 0xCB020001, 0xD1000421        # sub x1, x0, x2 ; sub x1, x1, #1
    call a64_emit_b_ph                      # b done
    mov ebx, 18
    jmp .Laplc_cold
.Laplc_ext:
    # path.ext -> op 20
    mov edi, A64_SE_STATE_BASE + A64_SE_SLOT_EXT_LEN
    shl edi, 12; or edi, A64_LDP_X8_X2_X9
    call a64_emit32                         # ldp x8, x2, [x9, #0x1B0]
    mov edi, 0xEB08003F; call a64_word_b_ne # cmp x1, x8 ; b.ne miss
    mov r13, rax
    mov r15, -1
    mov edi, 0xAA0203E1; call a64_word_b    # mov x1, x2 ; b done
    mov ebx, 20
.Laplc_cold:
    mov r12, rax                            # done_ph
    mov rdi, r13; call a64_patch_b19_here
    cmp r15, -1; je 1f
    mov rdi, r15; call a64_patch_b19_here
1:  xor edi, edi; mov esi, ebx; call a64_stdlib_op
    mov edi, HELPER_STDLIB_EXT; call a64_helper_direct
    mov rdi, r12; call a64_patch_b26_here
    mov eax, r14d
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF80003A1; or edi, eax        # stur x1, [x29, #-klen_off]
    call a64_emit32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_agg_copy / a64_emit_agg_copy_bytes(edi=exact_byte_size): copies [x1] -> [x2]
# Unrolls <= 128 bytes into ldp/stp/ldr/str/ldrw/ldrh/ldrb (zero loop overhead!).
# For > 128 bytes, emits a 64-byte NEON ldp/stp q0,q1 loop + exact 32/16/8/4/2/1-byte tail (#148).
a64_emit_agg_copy:
a64_emit_agg_copy_bytes:
    test edi, edi
    jz .Laacb_ret0
    push rbx
    push r12
    mov ebx, edi                            # remaining bytes
    cmp ebx, 128
    ja .Laacb_loop
    xor r12d, r12d                          # current byte offset
.Laacb_u16:
    cmp ebx, 16
    jb .Laacb_u8
    mov edi, r12d
    shr edi, 3
    shl edi, 15
    or edi, 0xA9401023; call a64_emit32     # ldp x3, x4, [x1, #off]
    mov edi, r12d
    shr edi, 3
    shl edi, 15
    or edi, 0xA9001043; call a64_emit32     # stp x3, x4, [x2, #off]
    add r12d, 16
    sub ebx, 16
    jmp .Laacb_u16
.Laacb_u8:
    cmp ebx, 8
    jb .Laacb_u4
    mov edi, r12d
    shr edi, 3
    shl edi, 10
    or edi, 0xF9400023; call a64_emit32     # ldr x3, [x1, #off]
    mov edi, r12d
    shr edi, 3
    shl edi, 10
    or edi, 0xF9000043; call a64_emit32     # str x3, [x2, #off]
    add r12d, 8
    sub ebx, 8
.Laacb_u4:
    cmp ebx, 4
    jb .Laacb_u2
    mov edi, r12d
    shr edi, 2
    shl edi, 10
    or edi, 0xB9400023; call a64_emit32     # ldr w3, [x1, #off]
    mov edi, r12d
    shr edi, 2
    shl edi, 10
    or edi, 0xB9000043; call a64_emit32     # str w3, [x2, #off]
    add r12d, 4
    sub ebx, 4
.Laacb_u2:
    cmp ebx, 2
    jb .Laacb_u1
    mov edi, r12d
    shr edi, 1
    shl edi, 10
    or edi, 0x79400023; call a64_emit32     # ldrh w3, [x1, #off]
    mov edi, r12d
    shr edi, 1
    shl edi, 10
    or edi, 0x79000043; call a64_emit32     # strh w3, [x2, #off]
    add r12d, 2
    sub ebx, 2
.Laacb_u1:
    test ebx, 1
    jz .Laacb_done
    mov edi, r12d
    shl edi, 10
    or edi, 0x39400023; call a64_emit32     # ldrb w3, [x1, #off]
    mov edi, r12d
    shl edi, 10
    or edi, 0x39000043; call a64_emit32     # strb w3, [x2, #off]
.Laacb_done:
    pop r12; pop rbx
.Laacb_ret0:
    ret
.Laacb_loop:
    mov esi, ebx
    shr esi, 6
    mov edi, 3
    call a64_mov_imm64                      # x3 = 64-byte chunks (>= 2)
    WORDS
    .long 0xACC10420                        # ldp q0, q1, [x1], #32
    .long 0xAC810440                        # stp q0, q1, [x2], #32
    .long 0xACC10420                        # ldp q0, q1, [x1], #32
    .long 0xAC810440                        # stp q0, q1, [x2], #32
    .long 0xF1000463                        # subs x3, x3, #1
    .long 0x54FFFF61                        # b.ne -20
    WORDS_END
    and ebx, 63
    test ebx, 32
    jz .Laacb_l16
    WORD_PAIR 0xACC10420, 0xAC810440        # ldp q0, q1, [x1], #32 ; stp q0, q1, [x2], #32
.Laacb_l16:
    test ebx, 16
    jz .Laacb_l8
    WORD_PAIR 0x3CC10420, 0x3C810440        # ldr q0, [x1], #16 ; str q0, [x2], #16
.Laacb_l8:
    test ebx, 8
    jz .Laacb_l4
    WORD_PAIR 0xF8408424, 0xF8008444        # ldr x4, [x1], #8 ; str x4, [x2], #8
.Laacb_l4:
    test ebx, 4
    jz .Laacb_l2
    WORD_PAIR 0xB8404424, 0xB8004444        # ldr w4, [x1], #4 ; str w4, [x2], #4
.Laacb_l2:
    test ebx, 2
    jz .Laacb_l1
    WORD_PAIR 0x78402424, 0x78002444        # ldrh w4, [x1], #2 ; strh w4, [x2], #2
.Laacb_l1:
    test ebx, 1
    jz .Laacb_done
    WORD_PAIR 0x38401424, 0x38001444        # ldrb w4, [x1], #1 ; strb w4, [x2], #1
    pop r12; pop rbx; ret

# a64_add_reg_imm(edi=reg 0..30, esi=unsigned byte offset): x<reg> += offset
a64_add_reg_imm:
    test esi, esi
    jz 9f
    cmp esi, 4095
    ja 1f
    shl esi, 10
    mov eax, edi
    shl eax, 5
    or eax, edi
    or eax, esi
    or eax, 0x91000000                      # add x<r>, x<r>, #imm12
    mov edi, eax
    jmp a64_emit32
1:  push rdi
    cmp edi, 9
    je 2f
    mov edi, 9
    call a64_mov_imm64                      # x9 = offset
    pop rdi
    mov eax, edi
    shl eax, 5
    or eax, edi
    or eax, 0x8B090000                      # add x<r>, x<r>, x9
    mov edi, eax
    jmp a64_emit32
2:  mov edi, 16
    call a64_mov_imm64                      # x16 = offset (preserve x9!)
    pop rdi
    mov edi, 0x8B100129                     # add x9, x9, x16
    jmp a64_emit32
9:  ret

# a64_emit_switch(rdi=NODE_SWITCH ptr)
# Emits an O(1) PC-relative jump table for dense switches/matches (4..1024 span),
# or a register-cached immediate-cmp chain for sparse/small switches.
a64_emit_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    # [rbp-48]=end_head (intrusive B-placeholder chain; 0 = empty), [rbp-56]=is_tagged_enum, [rbp-64]=skip_off,
    # [rbp-72]=jt_tbl_off (-1 if linear), [rbp-80]=jt_min, [rbp-88]=jt_span, [rbp-96]=jt_def_ph
    mov r12, rdi
    mov qword ptr [rbp - 48], 0
    mov qword ptr [rbp - 72], -1

    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var

    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    xor ecx, ecx
    test eax, eax
    setnz cl
    mov qword ptr [rbp - 56], rcx

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne 10f
    inc qword ptr [rip + a64_sw_depth]
    mov rcx, qword ptr [rip + a64_sw_depth]
    cmp rcx, 64
    jae 10f
    mov rax, qword ptr [rip + a64_loop_depth]
    lea rdx, [rip + a64_sw_lstack]
    mov qword ptr [rdx + rcx * 8], rax
10:
    # Load scrutinee (or tagged enum tag) ONCE into x0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var
    cmp qword ptr [rbp - 56], 0
    je 100f
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0] (tag)
100:
    # Scan cases to decide whether an O(1) PC-relative jump table applies
    xor r9d, r9d                            # num_cases
    mov r10, 0x7FFFFFFFFFFFFFFF             # min_val
    movabs r11, -0x8000000000000000         # max_val
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lasw_scan:
    cmp r14, -1
    je .Lasw_scan_done
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 101f
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lasw_linear_start
    mov rcx, qword ptr [rax + NODE_OFF_A]
    jmp 102f
101: movsxd rcx, dword ptr [r15 + NODE_OFF_EXTRA]
102: cmp rcx, r10
    jge 103f
    mov r10, rcx
103: cmp rcx, r11
    jle 104f
    mov r11, rcx
104: inc r9d
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lasw_scan
.Lasw_scan_done:
    cmp r9d, 4
    jb .Lasw_linear_start
    mov rax, r11
    sub rax, r10
    jo .Lasw_linear_start
    cmp rax, 1023
    ja .Lasw_linear_start
    inc rax                                 # span = max - min + 1 (<= 1024)
    lea rcx, [r9 + r9 + 16]                 # require span <= 2*num_cases + 16
    cmp rax, rcx
    ja .Lasw_linear_start
    # Emit O(1) PC-relative jump table dispatch!
    mov qword ptr [rbp - 80], r10           # jt_min
    mov qword ptr [rbp - 88], rax           # jt_span
    test r10, r10
    jz 105f
    mov edi, 1
    mov rsi, r10
    call a64_mov_imm64                      # x1 = jt_min
    mov edi, 0xCB010000; call a64_emit32    # sub x0, x0, x1
105: mov edi, dword ptr [rbp - 88]
    shl edi, 10
    or edi, 0xF100001F                      # cmp x0, #span (<= 1024 fits imm12)
    call a64_emit32
    call a64_b_hs                           # b.hs default
    mov qword ptr [rbp - 96], rax           # jt_def_ph
    WORDS
    # Leaf functions may keep the scrutinee and live locals in x10/x11.
    # Limit dispatch to the expression scratch registers.
    .long 0x10000081                        # adr x1, +16 (table)
    .long 0xB8A07822                        # ldrsw x2, [x1, x0, lsl #2]
    .long 0x8B020021                        # add x1, x1, x2
    .long 0xD61F0020                        # br x1
    WORDS_END
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 72], rax           # jt_tbl_off
    mov rbx, qword ptr [rbp - 88]
107: xor edi, edi
    call a64_emit32
    dec rbx
    jnz 107b

.Lasw_linear_start:
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lasw_loop:
    cmp r14, -1
    je .Lasw_default
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]

    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lasw_tag
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    jmp .Lasw_cmp
.Lasw_tag:
    movsxd rsi, dword ptr [r15 + NODE_OFF_EXTRA]
.Lasw_cmp:
    cmp qword ptr [rbp - 72], -1
    je .Lasw_linear_cmp
    # Jump table mode: record arm_off - jt_tbl_off in table[val - jt_min] (first match wins)
    sub rsi, qword ptr [rbp - 80]
    mov rdx, qword ptr [rbp - 72]
    mov rcx, qword ptr [rip + g_code_buf]
    lea r8, [rdx + rsi * 4]
    cmp dword ptr [rcx + r8], 0
    jne .Lasw_bind_start
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rdx
    mov dword ptr [rcx + r8], eax
    jmp .Lasw_bind_start
.Lasw_linear_cmp:
    # Immediate cmp x0, #imm12 when 0 <= val <= 4095 (1 instruction instead of 2+!)
    cmp rsi, 4095
    ja 108f
    mov edi, esi
    shl edi, 10
    or edi, 0xF100001F                      # cmp x0, #imm12
    call a64_word_b_ne
    mov qword ptr [rbp - 64], rax
    jmp .Lasw_bind_start
108: mov edi, 1
    call a64_mov_imm64                      # x1 = expected
    mov edi, 0xEB01001F; call a64_word_b_ne # cmp x0, x1 ; b.ne next_case
    mov qword ptr [rbp - 64], rax

.Lasw_bind_start:
    # Destructure payload bindings for tagged enums
    cmp qword ptr [rbp - 56], 0
    je .Lasw_body
    mov rbx, qword ptr [r15 + NODE_OFF_B]
    mov r13d, 1                             # slot index 1..4 (offset = slot * 8)
.Lasw_bind_loop:
    cmp rbx, -1
    je .Lasw_body
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1
    je .Lasw_bind_next
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lasw_bind_agg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = scrut_ptr
    mov edi, r13d
    shl edi, 10
    or edi, 0xF9400000                      # ldr x0, [x0, #8*slot]
    call a64_emit32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    xor esi, esi
    call a64_store_var
    jmp .Lasw_bind_next
.Lasw_bind_agg:
    push rax                                # [rsp] = agg_size, [rsp+8] = binding node ptr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_load_var_x1  # x1 = scrut_ptr
    mov edi, 1
    mov esi, r13d
    shl esi, 3                              # byte offset = slot * 8
    call a64_add_reg_imm                    # x1 = scrut_ptr + slot * 8
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call a64_lea_var_x2  # x2 = &binding_var
    pop rdi                                 # agg_size
    call a64_emit_agg_copy
.Lasw_bind_next:
    pop rax
    inc r13d
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lasw_bind_loop

.Lasw_body:
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call .Lasw_emit_arm
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne 0f
    mov rdi, qword ptr [r15 + NODE_OFF_C]
    call a64_block_ends_in_exit
    test eax, eax
    jnz 1f
0:  mov rax, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]
    mov qword ptr [rbp - 48], rax
    call a64_emit32                         # placeholder word stores prev end_head; restored to B at .Lasw_patch
1:  cmp qword ptr [rbp - 72], -1
    jne 2f
    mov edi, dword ptr [rbp - 64]
    call a64_patch_b19_here
2:  movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lasw_loop

.Lasw_default:
    cmp qword ptr [rbp - 72], -1
    je 109f
    # Patch b.hs default + all unfilled jump-table slots to def_off
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 96]
    mov rsi, r13
    call a64_patch_b19
    mov rdx, qword ptr [rbp - 72]
    sub r13, rdx                            # def_off - jt_tbl_off
    mov rcx, qword ptr [rip + g_code_buf]
    add rcx, rdx
    mov rbx, qword ptr [rbp - 88]
1090: cmp dword ptr [rcx], 0
    jne 1091f
    mov dword ptr [rcx], r13d
1091: add rcx, 4
    dec rbx
    jnz 1090b
109: mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lasw_patch
    call .Lasw_emit_arm

.Lasw_patch:
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_code_buf]
    mov ebx, dword ptr [rbp - 48]
    test ebx, ebx
    jz .Lasw_done
.Lasw_ploop:
    mov edi, ebx
    mov ebx, dword ptr [r14 + rdi]
    mov dword ptr [r14 + rdi], 0x14000000
    mov rsi, r13
    call a64_patch_b26
    test ebx, ebx
    jnz .Lasw_ploop

.Lasw_done:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SWITCH
    jne 11f
    mov rcx, qword ptr [rip + a64_sw_depth]
    push qword ptr [rip + a64_loop_depth]
    or ecx, 0x40000000
    mov qword ptr [rip + a64_loop_depth], rcx
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + a64_brk_offs]
    mov rdx, qword ptr [rip + a64_brk_depths]
    lea rcx, [rip + a64_brk_cnt]
    call a64_patch_loop_jumps
    pop qword ptr [rip + a64_loop_depth]
    dec qword ptr [rip + a64_sw_depth]
11: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne 9f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 9f
    mov edi, dword ptr [r12 + NODE_OFF_D]
    xor esi, esi
    call a64_lea_var
9:  add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lasw_emit_arm:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne a64_emit_block
    call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 1f
    push rax
    call a64_mov_x1_x0    # mov x1, x0 (src)
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call a64_lea_var_x2  # x2 = &dst
    pop rdi
    call a64_emit_agg_copy
1:  ret

# a64_block_ends_in_exit(rdi=node_idx) -> eax=1 if block terminates (return/break/continue, #147)
a64_block_ends_in_exit:
    mov rdx, qword ptr [rip + g_nodes]
.Labe_top:
    cmp rdi, -1; je .Labe_no
    shl rdi, NODE_SHIFT; add rdi, rdx
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_RETURN; je .Labe_yes
    cmp eax, NODE_BREAK; je .Labe_yes
    cmp eax, NODE_CONTINUE; je .Labe_yes
    cmp eax, NODE_BLOCK; jne .Labe_no
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1; je .Labe_no
.Labe_last:
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, rdx
    movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    cmp r8, -1; je 1f
    mov rcx, r8; jmp .Labe_last
1:  mov rdi, rcx; jmp .Labe_top
.Labe_yes:
    mov eax, 1; ret
.Labe_no:
    xor eax, eax; ret

# a64_emit_try(rdi=NODE_TRY ptr)
a64_emit_try:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40
    # [rsp+0]=prev a64_try_frame, [rsp+8]=err_var, [rsp+16]=err_ty,
    # [rsp+24]=pending catch branch head (zero ends the chain), [rsp+32]=end_b_off
    mov r12, rdi
    mov rax, qword ptr [rip + a64_try_frame]
    mov qword ptr [rsp + 0], rax
    movsxd rax, dword ptr [r12 + NODE_OFF_SYM]
    mov qword ptr [rsp + 8], rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rip + a64_try_frame], rsp

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_block

    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + a64_try_frame], rax

    call a64_emit_b_ph                      # b try_end
    mov qword ptr [rsp + 32], rax

    # Restore the branch opcode before patching its displacement.
    mov r13, qword ptr [rip + g_code_len]
    mov r14, qword ptr [rip + g_code_buf]
    mov ebx, dword ptr [rsp + 24]
    test ebx, ebx
    jz .Latry_catch
1:  mov edi, ebx
    mov ebx, dword ptr [r14 + rdi]
    mov dword ptr [r14 + rdi], 0x14000000
    mov rsi, r13
    call a64_patch_b26
    test ebx, ebx
    jnz 1b

    # Drop partial expressions, retaining saved registers, locals and
    # the 32-byte string marks of loops enclosing the handler.
    mov rsi, qword ptr [rip + a64_str_active]
    shl rsi, 5
    add rsi, qword ptr [rip + a64_save_bytes]
    add rsi, qword ptr [rip + a64_frame_sz]
    cmp rsi, 4095
    ja .Latry_large
    mov edi, esi
    shl edi, 10
    or edi, 0xD10003BF                      # sub sp, x29, #bytes
    call a64_emit32
    jmp .Latry_catch
.Latry_large:
    mov edi, 9
    call a64_mov_imm64
    mov edi, 0xCB2963BF; call a64_emit32    # sub sp, x29, x9, uxtx
.Latry_catch:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_block

    mov edi, dword ptr [rsp + 32]
    call a64_patch_b26_here

    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_arr_init(rdi=rhs_node_idx, esi=dst_var_id, edx=arr_type)
a64_emit_arr_init:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov ebx, esi                            # dst var_id
    mov r13d, edx                           # arr_type
    movzx r14d, r13b
    and r14d, 15                            # elem_type
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_ARRAY_LIT
    jne .Laai_copy
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Laai_rep
.Laai_lit:
    mov r15, qword ptr [r12 + NODE_OFF_A]   # elem node idx
    xor ecx, ecx                            # index
.Laai_lit_loop:
    cmp r15, -1
    je .Laai_ret
    push rcx
    mov rdi, r15
    call a64_emit_expr                      # x0 = val
    pop rcx
    push rcx
    mov edi, 0xAA0003E4; call a64_emit32    # mov x4, x0 (save val across lea)
    mov edi, ebx
    call a64_lea_var_x3  # x3 = base
    pop rcx
    push rcx
    mov edi, 2
    lea rax, [rip + g_ty_size]
    movzx edx, byte ptr [rax + r14]
    mov rsi, rcx
    imul rsi, rdx
    call a64_mov_imm64                      # x2 = byte_off
    WORD_PAIR 0x8B020063, 0xAA0403E0  # add x3, x3, x2 ; mov x0, x4
    mov edi, r14d
    call a64_store_x3
    pop rcx
    inc rcx
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laai_lit_loop

.Laai_rep:
    call a64_expr_a  # x0 = fill value
    mov edi, ebx
    call a64_lea_var_x3  # x3 = dst ptr
    mov eax, r13d
    shr eax, 16                             # eax = count N
    lea rcx, [rip + g_ty_size]
    movzx edx, byte ptr [rcx + r14]         # edx = elem_size (1, 2, 4, 8)
    imul rcx, rax, 1
    imul rcx, rdx                           # rcx = total_bytes = N * elem_size
    cmp rcx, 64
    jb .Laai_rep_scalar
    cmp edx, 1; je .Laai_rep_v1
    cmp edx, 2; je .Laai_rep_v2
    cmp edx, 4; je .Laai_rep_v4
    cmp edx, 8; je .Laai_rep_v8
    jmp .Laai_rep_scalar
.Laai_rep_v1:
    mov edi, 0x4E010C00; jmp .Laai_rep_vec  # dup v0.16b, w0
.Laai_rep_v2:
    mov edi, 0x4E020C00; jmp .Laai_rep_vec  # dup v0.8h, w0
.Laai_rep_v4:
    mov edi, 0x4E040C00; jmp .Laai_rep_vec  # dup v0.4s, w0
.Laai_rep_v8:
    mov edi, 0x4E080C00                     # dup v0.2d, x0
.Laai_rep_vec:
    push rcx
    push rdx
    call a64_emit32                         # broadcast into v0
    pop rdx
    pop rcx
    # 64-byte NEON loop: stp q0,q0,[x3],#32 x2 (64x faster for u8[65535], 8x for i64[65535]!)
    push rcx
    push rdx
    mov rsi, rcx
    shr rsi, 6                              # q64 = total_bytes / 64
    mov edi, 2
    call a64_mov_imm64                      # x2 = q64
    mov r15, qword ptr [rip + g_code_len]
    WORD_PAIR 0xAC810060, 0xAC810060  # stp q0, q0, [x3], #32 ; stp q0, q0, [x3], #32
    mov edi, 0xF1000442; call a64_word_b_ne  # subs x2, x2, #1 ; b.ne loop
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    pop rdx
    pop rcx
    and rcx, 63                             # compile-time exact tail bytes (0..63)
    test rcx, 32
    jz 1f
    push rcx; push rdx
    mov edi, 0xAC810060; call a64_emit32    # stp q0, q0, [x3], #32
    pop rdx; pop rcx
1:  test rcx, 16
    jz 2f
    push rcx; push rdx
    mov edi, 0x3C810460; call a64_emit32    # str q0, [x3], #16
    pop rdx; pop rcx
2:  test rcx, 8
    jz 3f
    push rcx; push rdx
    mov edi, 0xFC008460; call a64_emit32    # str d0, [x3], #8
    pop rdx; pop rcx
3:  and rcx, 7
    test rcx, rcx
    jz .Laai_ret
    # Remaining 1..7 bytes (only happens when elem_size == 1 or 4 and N not multiple of 8/2)
    mov r15, rcx
4:  push r15
    push rdx
    mov edi, r14d; call a64_store_x3
    pop rdx
    push rdx
    mov edi, edx
    shl edi, 10
    or edi, 0x91000063                      # add x3, x3, #elem_size
    call a64_emit32
    pop rdx
    pop r15
    sub r15, rdx
    jg 4b
    jmp .Laai_ret
.Laai_rep_scalar:
    mov edi, 2
    mov esi, r13d
    shr esi, 16                             # x2 = count N
    call a64_mov_imm64
    mov r15, qword ptr [rip + g_code_len]   # fill loop top
    mov edi, r14d
    call a64_store_x3
    lea rax, [rip + g_ty_size]
    movzx edi, byte ptr [rax + r14]
    shl edi, 10
    or edi, 0x91000063                      # add x3, x3, #elem_size
    call a64_emit32
    mov edi, 0xF1000442; call a64_word_b_ne    # subs x2, x2, #1 ; b.ne loop
    mov edi, eax
    mov esi, r15d
    call a64_patch_b19
    jmp .Laai_ret

.Laai_copy:
    # rdi still holds the RHS index. Locals and calls yield an address.
    call a64_emit_expr
    mov edi, 0xAA0003E1
    call a64_emit32                         # mov x1, x0
    mov edi, ebx
    mov esi, 2
    call a64_lea_var                        # x2 = dst
    mov eax, r13d
    shr eax, 16
    lea rcx, [rip + g_ty_size]
    movzx edx, byte ptr [rcx + r14]
    imul eax, edx                           # total bytes
    mov edi, eax
    call a64_emit_agg_copy_bytes

.Laai_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

