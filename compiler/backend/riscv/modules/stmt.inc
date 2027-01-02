# compiler/backend/riscv/modules/stmt.inc — Statements, switch & try
# --- Statements ---
rv_emit_block:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
rv_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call rv_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

rv_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lrvs_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    SWITCH_SMALL eax
    CASE eax, NODE_LET, .Lrvs_let
    CASE eax, NODE_ASSIGN, .Lrvs_assign
    CASE eax, NODE_INDEX_ASSIGN, .Lrvs_idx_assign
    CASE eax, NODE_FIELD_ASSIGN, .Lrvs_field_assign
    CASE eax, NODE_IF, .Lrvs_if
    CASE eax, NODE_WHILE, .Lrvs_while
    CASE eax, NODE_FOR, .Lrvs_for
    CASE eax, NODE_FOR_RANGE, .Lrvs_for_range
    CASE eax, NODE_FOR_EACH, .Lrvs_for_each
    CASE eax, NODE_SWITCH, .Lrvs_switch
    CASE eax, NODE_TRY, .Lrvs_try
    CASE eax, NODE_BREAK, .Lrvs_break
    CASE eax, NODE_CONTINUE, .Lrvs_continue
    CASE eax, NODE_RETURN, .Lrvs_return
    CASE eax, NODE_EXPR_STMT, .Lrvs_expr
    CASE eax, NODE_BLOCK, .Lrvs_block
    SWITCH_END
    jmp .Lrvs_ret

.Lrvs_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp qword ptr [rip + rv_scope_active], 0; je 1f
    cmp ebx, RV_SCOPE_VARS; jae 1f
    lea rcx, [rip + rv_scope_locals]
    mov byte ptr [rcx + rbx], 1
1:  mov edi, ebx; call rv_var_type; mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lrvs_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lrvs_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lrvs_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call rv_emit_arr_init
    jmp .Lrvs_ret
.Lrvs_let_sc:
    call rv_expr_a
    mov edi, ebx; mov esi, RV_A0; call rv_store_var
    jmp .Lrvs_ret

.Lrvs_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type; mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lrvs_agg_assign
    test r14d, VMETA_BYREF; jnz .Lrvs_byref_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lrvs_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lrvs_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call rv_emit_arr_init
    jmp .Lrvs_ret
.Lrvs_byref_assign:
    call rv_expr_a
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, ebx; mov esi, RV_A2; call rv_load_var
    # A mutable parameter can refer to a field with no slot padding.
    mov edi, r14d; and edi, ~VMETA_BYREF
    cmp r14b, TY_STRUCT_BASE; jb 1f
    call ty_exact_size
    test eax, 7; jz 2f
    mov edi, eax; call rv_emit_agg_copy_bytes
    jmp .Lrvs_ret
1:  call ty_agg_size
2:  mov r13d, eax
    call rv_emit_assign_copy
    jmp .Lrvs_ret
.Lrvs_agg_assign:
    mov r13d, eax
    call rv_expr_a
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, ebx; mov esi, RV_A2; call rv_lea_var
    call rv_emit_assign_copy
    jmp .Lrvs_ret

.Lrvs_idx_assign:
    call rv_expr_a
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call rv_emit_elem_addr                      # t2 = elem addr
    # Push t2
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_S 0x23, 3, RV_SP, RV_T2, 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, RV_T2; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jz 2f
    mov r13d, eax
    RV64_ADDI RV_A1, RV_A0, 0
    RV64_ADDI RV_A2, RV_T2, 0
    mov edi, r13d; call rv_emit_agg_copy
    jmp .Lrvs_ret
2:  cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je 1f
    # Compound op: a1 = rhs, a0 = old [t2]
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    mov rdi, r12; call rv_set_loc
    # Save t2 across binop
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_S 0x23, 3, RV_SP, RV_T2, 0
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call rv_emit_binop
    mov edi, RV_T2; call rv_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call rv_store_t2
    jmp .Lrvs_ret

.Lrvs_field_assign:
    call rv_expr_a
    mov edi, RV_T0; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call rv_li
    RV_R 0x33, 0, 0, RV_A0, RV_A0, RV_T0
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz .Lrvs_fa_agg
    mov edi, RV_T2; call rv_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je 1f
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_S 0x23, 3, RV_SP, RV_T2, 0
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_binop
    mov edi, RV_T2; call rv_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I64
2:  call rv_store_t2
    jmp .Lrvs_ret
.Lrvs_fa_agg:
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, RV_A2; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_exact_size
    mov edi, eax; call rv_emit_agg_copy_bytes
    jmp .Lrvs_ret

.Lrvs_if:
    call rv_expr_a
    mov edi, 0; mov esi, RV_A0; call rv_branch_zero # beq a0, x0, else
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Lrvs_if_noelse
    call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvs_ret
.Lrvs_if_noelse:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvs_ret

.Lrvs_while:
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call rv_mark_loop; push rax
    call rv_expr_a
    mov edi, 0; mov esi, RV_A0; call rv_branch_zero
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]
    cmp qword ptr [rsp], 0; je 1f
    mov edi, HELPER_STR_SCOPE; call rv_emit_call_helper
1:  call rv_j_to_r13
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    jmp .Lrvs_end_loop

.Lrvs_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_stmt
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call rv_mark_loop; push rax
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je 1f
    call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; call rv_branch_zero
    mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]       # continue target = step
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_stmt
    cmp qword ptr [rsp], 0; je 6f
    mov edi, HELPER_STR_SCOPE; call rv_emit_call_helper
6:  call rv_j_to_r13
    mov rbx, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, ebx; call rv_patch_j
2:  mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    jmp .Lrvs_end_loop

.Lrvs_for_range:
    call rv_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_store_var
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call rv_mark_loop; push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A1; call rv_load_var
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    movzx edi, al; call rv_is_unsigned
    test eax, eax
    jnz 10f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne 1f
    # exclusive: exit if a0 >= a1 (bge a0, a1)
    mov edi, 5; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long
    jmp 2f
1:  # inclusive: exit if a0 > a1 (blt a1, a0)
    mov edi, 4; mov esi, RV_A1; mov edx, RV_A0; call rv_emit_b_long
    jmp 2f
10: cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne 11f
    # exclusive unsigned: exit if a0 >=u a1 (bgeu a0, a1)
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long
    jmp 2f
11: # inclusive unsigned: exit if a0 >u a1 (bltu a1, a0)
    mov edi, 6; mov esi, RV_A1; mov edx, RV_A0; call rv_emit_b_long
2:  mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov rbx, -1
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    je 5f
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A1; call rv_load_var
    mov edi, 0; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long # beq a0, a1, exit
    mov rbx, rax
5:  RV_I 0x13, 0, RV_A0, RV_A0, 1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    cmp qword ptr [rsp], 0; je 6f
    mov edi, HELPER_STR_SCOPE; call rv_emit_call_helper
6:  call rv_j_to_r13
    mov rax, qword ptr [rip + g_code_len]
    cmp rbx, -1; je 7f
    push rax
    mov edi, ebx; mov esi, eax; call rv_patch_j
    pop rax
7:  mov rbx, rax
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
.Lrvs_end_loop:
    pop rax; test eax, eax; jz 2f
    mov edi, HELPER_STR_SCOPE; call rv_emit_call_helper
    mov qword ptr [rip + rv_scope_active], 0
2:  dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type; push rax
    RV_I 0x13, 0, RV_A0, 0, 0
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_store_var
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_load_var
    mov rax, qword ptr [rsp]; movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jae 3f
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, ebx; call rv_emit_vec_addr
    WORDS
    RV64_LD RV_T0, RV_A0, 8
    RV64_ADDI RV_A0, RV_A1, 0
    RV64_ADDI RV_A1, RV_T0, 0
    WORDS_END
    jmp 2f
3:  cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, RV_A1; mov esi, eax; shr esi, 16; call rv_li
    jmp 2f
1:  lea edi, [ebx + 1]; mov esi, RV_A1; call rv_load_var
2:  mov edi, 5; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long # bge a0, a1, exit
    mov r14, rax
    mov edi, ebx; mov rsi, qword ptr [rsp]; xor edx, edx; call rv_emit_elem_addr
    cmp byte ptr [rsp], TY_VEC_AGG; jne 4f
    mov edi, dword ptr [rsp]; and edi, ~VMETA_BYREF; call ty_vec_elem
    mov edi, eax; call ty_agg_size; test eax, eax; jz 4f
    push rax
    RV64_ADDI RV_A1, RV_T2, 0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A2; call rv_lea_var
    pop rdi; call rv_emit_agg_copy; jmp 5f
4:  mov edi, dword ptr [rsp]; and edi, 15; call rv_load_t2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
5:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; mov esi, RV_A0; call rv_load_var
    RV_I 0x13, 0, RV_A0, RV_A0, 1
    pop rdi; mov esi, RV_A0; call rv_store_var
    call rv_j_to_r13
    pop rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_break:
    call rv_emit_j_ph
    mov rcx, qword ptr [rip + rv_brk_cnt]
    cmp rcx, RV_MAX_JUMPS; jae .Lrvs_too_many_jumps
    mov rdx, qword ptr [rip + rv_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov r8d, dword ptr [rip + rv_loop_depth]
    mov r9, qword ptr [rip + rv_sw_depth]
    test r9, r9; jz 1f
    cmp r9, 64; jae 1f
    lea r10, [rip + rv_sw_lstack]
    cmp dword ptr [r10 + r9 * 4], r8d; jne 1f
    mov r8d, r9d; or r8d, 0x40000000
1:  mov rdx, qword ptr [rip + rv_brk_depths]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + rv_brk_cnt]
    jmp .Lrvs_ret

.Lrvs_continue:
    call rv_emit_j_ph
    mov rcx, qword ptr [rip + rv_cnt_cnt]
    cmp rcx, RV_MAX_JUMPS; jae .Lrvs_too_many_jumps
    mov rdx, qword ptr [rip + rv_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + rv_cnt_depths]; mov r8, qword ptr [rip + rv_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + rv_cnt_cnt]
    jmp .Lrvs_ret

.Lrvs_too_many_jumps:
    call backend_too_many_jumps

.Lrvs_return:
    mov rax, qword ptr [rip + rv_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lrvs_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call rv_emit_expr
    jmp 2f
1:  RV_I 0x13, 0, RV_A0, 0, 0
2:  call rv_emit_epilogue
    jmp .Lrvs_ret

.Lrvs_ret_sret:
    mov r14d, dword ptr [rax + FN_OFF_RET_TYPE]
    mov edi, r14d; call ty_agg_size; mov r13d, eax
    call rv_expr_a
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    xor edi, edi; mov esi, RV_A2; call rv_load_var
    call rv_emit_assign_copy
    xor edi, edi; mov esi, RV_A0; call rv_load_var
    call rv_emit_epilogue
    jmp .Lrvs_ret

.Lrvs_switch:
    mov rdi, r12; call rv_emit_switch; jmp .Lrvs_ret
.Lrvs_try:
    mov rdi, r12; call rv_emit_try; jmp .Lrvs_ret
.Lrvs_expr:
    call rv_expr_a; jmp .Lrvs_ret
.Lrvs_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_stmts
.Lrvs_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

rv_patch_breaks:
    mov esi, dword ptr [rip + rv_loop_depth]
rv_patch_breaks_tag:
    push rbx; push r12
    mov rbx, rdi
    mov r12d, esi
    xor ecx, ecx
1:  cmp rcx, qword ptr [rip + rv_brk_cnt]; jae 3f
    mov rdx, qword ptr [rip + rv_brk_depths]
    cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx
    mov rdx, qword ptr [rip + rv_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call rv_patch_j
    pop rcx
    mov rdx, qword ptr [rip + rv_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

rv_patch_continues:
    push rbx; push r12
    mov rbx, rdi
    mov r12, qword ptr [rip + rv_loop_depth]
    xor ecx, ecx
1:  cmp rcx, qword ptr [rip + rv_cnt_cnt]; jae 3f
    mov rdx, qword ptr [rip + rv_cnt_depths]
    cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx
    mov rdx, qword ptr [rip + rv_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call rv_patch_j
    pop rcx
    mov rdx, qword ptr [rip + rv_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

# rv_emit_arr_init(rdi=init_node, esi=var_id, edx=arr_type)
rv_emit_arr_init:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi; mov r14d, edx
    mov eax, r14d; and eax, 15; mov r15d, eax
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT
    jne 10f
    # Copy fixed array from source variable
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A1; call rv_lea_var
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov eax, r14d; shr eax, 16
    lea rdx, [rip + g_ty_size]; movzx edx, byte ptr [rdx + r15]
    imul eax, edx
    mov edi, eax; call rv_emit_agg_copy_bytes
    jmp .Lrvai_done
10: test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Lrvai_rep
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor ecx, ecx
1:  cmp rbx, -1; je .Lrvai_done
    push rcx
    mov rdi, rbx; call rv_emit_expr
    mov rcx, qword ptr [rsp]
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    lea rdx, [rip + g_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov rcx, qword ptr [rsp]; imul rcx, rdx
    mov edi, RV_T0; mov rsi, rcx; call rv_li
    RV_R 0x33, 0, 0, RV_T2, RV_T2, RV_T0
    mov edi, r15d; call rv_store_t2
    pop rcx; inc rcx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lrvai_rep:
    call rv_expr_a
    call rv_push_a0
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, RV_T1; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, RV_A0; call rv_pop
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r15d; call rv_store_t2
    lea rdx, [rip + g_ty_size]; movzx r8d, byte ptr [rdx + r15]
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; call rv_i
    RV_I 0x13, 0, RV_T1, RV_T1, -1
    mov edi, 1; mov esi, RV_T1; call rv_branch_zero
    mov edi, eax; mov esi, ebx; call rv_patch_j
.Lrvai_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# rv_emit_switch(rdi=node_ptr)
rv_emit_switch:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov dword ptr [rbp - 8], -1                 # jumps to end of switch
    call rv_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r13d; call ty_agg_size
    mov r14d, eax                               # is_agg_scrut

    mov rax, qword ptr [rip + rv_sw_depth]
    inc rax
    mov qword ptr [rip + rv_sw_depth], rax
    cmp rax, 64; jae 10f
    lea rcx, [rip + rv_sw_lstack]
    mov edx, dword ptr [rip + rv_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
10: mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lrvsw_loop:
    cmp rbx, -1; je .Lrvsw_def
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    test r14d, r14d; jz 1f
    RV_I 0x03, 3, RV_A0, RV_A0, 0 # ld a0, 0(a0)
1:  cmp qword ptr [r15 + NODE_OFF_A], -1
    je 2f
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 2f
    mov edi, RV_A1; mov rsi, qword ptr [r15 + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    call rv_li
    jmp 3f
2:  mov edi, RV_A1; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
3:  mov edi, 1; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long # bne next_case
    push rax                                    # [rsp] = next_case jal
    # Bind payload vars if enum/Result case
    test r14d, r14d; jz 5f
    mov rcx, qword ptr [r15 + NODE_OFF_B]
    xor edx, edx
4:  cmp rcx, -1; je 5f
    push rcx; push rdx
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 40f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A1; call rv_load_var
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call ty_agg_size
    mov rdx, qword ptr [rsp + 8]
    lea r8d, [edx * 8 + 8]
    test eax, eax; jnz 41f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A1; call rv_i
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    jmp 40f
41: push rax                                    # agg_size
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; call rv_i
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, RV_A2; call rv_lea_var
    pop rdi; call rv_emit_agg_copy
    pop rax
40: pop rdx; pop rcx
    inc edx
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r15 + NODE_OFF_C]; call rv_emit_block
    lea rdi, [rbp - 8]; call riscv_link_exit
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lrvsw_loop

.Lrvsw_def:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lrvsw_end
    call rv_emit_block
.Lrvsw_end:
    mov edi, dword ptr [rbp - 8]; call riscv_patch_exits
    mov rdi, qword ptr [rip + g_code_len]
    mov esi, dword ptr [rip + rv_sw_depth]
    or esi, 0x40000000
    call rv_patch_breaks_tag
    dec qword ptr [rip + rv_sw_depth]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# rv_emit_try(rdi=node_ptr)
rv_emit_try:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12
    mov r12, rdi
    mov rax, qword ptr [rip + rv_try_frame]
    mov qword ptr [rbp - 16], rax               # enclosing handler
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rbp - 8], eax                # catch binding
    mov dword ptr [rbp - 4], -1                 # jumps to catch
    lea rax, [rbp - 16]
    mov qword ptr [rip + rv_try_frame], rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_block
    mov rax, qword ptr [rbp - 16]
    mov qword ptr [rip + rv_try_frame], rax
    call rv_emit_j_ph; mov rbx, rax             # skip handler on success
    mov edi, dword ptr [rbp - 4]; call riscv_patch_exits
    call rv_emit_frame_sp
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r12; pop rbx
    leave; ret

# rv_is_unsigned(edi=type) -> eax (1 if u8/u16/u32/u64, else 0)
rv_is_unsigned:
    xor eax, eax
    cmp edi, TY_U8; jb 1f
    cmp edi, TY_U64; ja 1f
    mov eax, 1
1:  ret

