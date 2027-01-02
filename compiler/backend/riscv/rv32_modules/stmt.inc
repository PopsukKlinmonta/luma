# compiler/backend/riscv/rv32_modules/stmt.inc — Statements & binary ops
# --- Statements ---
r32_emit_block:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
r32_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call r32_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

r32_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lr32s_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    SWITCH_SMALL eax
    CASE eax, NODE_LET, .Lr32s_let
    CASE eax, NODE_ASSIGN, .Lr32s_assign
    CASE eax, NODE_INDEX_ASSIGN, .Lr32s_idx_assign
    CASE eax, NODE_FIELD_ASSIGN, .Lr32s_field_assign
    CASE eax, NODE_IF, .Lr32s_if
    CASE eax, NODE_WHILE, .Lr32s_while
    CASE eax, NODE_FOR, .Lr32s_for
    CASE eax, NODE_FOR_RANGE, .Lr32s_for_range
    CASE eax, NODE_FOR_EACH, .Lr32s_for_each
    CASE eax, NODE_TRY, .Lr32s_try
    CASE eax, NODE_SWITCH, .Lr32s_switch
    CASE eax, NODE_BREAK, .Lr32s_break
    CASE eax, NODE_CONTINUE, .Lr32s_continue
    CASE eax, NODE_RETURN, .Lr32s_return
    CASE eax, NODE_EXPR_STMT, .Lr32s_expr
    CASE eax, NODE_BLOCK, .Lr32s_block
    SWITCH_END
    jmp .Lr32s_ret

.Lr32s_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; mov r14d, eax
    mov edi, r14d; call r32_copy_size
    test eax, eax; jnz .Lr32s_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lr32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lr32s_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call r32_emit_arr_init
    jmp .Lr32s_ret
.Lr32s_let_sc:
    call r32_expr_a
    mov edi, ebx; mov esi, r14d; call r32_store_var_typed
    jmp .Lr32s_ret

.Lr32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; mov r14d, eax
    cmp r14d, TY_SB | VMETA_BYREF; je .Lr32s_unsupported
    mov edi, r14d; and edi, ~VMETA_BYREF; call r32_copy_size
    test eax, eax; jnz .Lr32s_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lr32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lr32s_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call r32_emit_arr_init
    jmp .Lr32s_ret
.Lr32s_agg_assign:
    mov r13d, eax
    # Copying an existing builder would alias its mutable buffer.
    cmp r14d, TY_SB; jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lr32s_unsupported
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lr32s_unsupported
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .Lr32s_unsupported
1:  call r32_expr_a
    RV32_ADDI R32_A1, R32_A0, 0
    mov edi, ebx; mov esi, R32_A2
    test r14d, VMETA_BYREF; jnz 2f
    call r32_lea_var
    jmp 3f
2:  call r32_load_var                           # assign through the caller's pointer
3:  mov edi, r13d; call r32_emit_copy_bytes
    jmp .Lr32s_ret

.Lr32s_idx_assign:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call r32_is_64; mov ecx, eax
    push rcx
    mov rdi, r12; call r32_set_loc
    pop rcx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call r32_emit_elem_addr
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_S 0x23, 2, R32_SP, R32_T2, 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov rcx, r12
    call r32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jnz 10f
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    mov rdi, r12; call r32_set_loc
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_S 0x23, 2, R32_SP, R32_T2, 0
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call r32_emit_binop
    mov edi, R32_T2; call r32_pop
    jmp 1f
10: RV32_ADDI R32_A2, R32_A0, 0
    RV32_ADDI R32_A3, R32_A1, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    mov rdi, r12; call r32_set_loc
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_SW R32_T2, R32_SP, 0
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call r32_emit_binop64
    mov edi, R32_T2; call r32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_store_t2
    jmp .Lr32s_ret

.Lr32s_field_assign:
    call r32_expr_a
    mov edi, R32_T0; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call r32_li
    RV_R 0x33, 0, 0, R32_A0, R32_A0, R32_T0
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov rcx, r12
    call r32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jnz 10f
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_S 0x23, 2, R32_SP, R32_T2, 0
    mov rdi, r12; call r32_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_binop
    mov edi, R32_T2; call r32_pop
    jmp 1f
10: RV32_ADDI R32_A2, R32_A0, 0
    RV32_ADDI R32_A3, R32_A1, 0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_SW R32_T2, R32_SP, 0
    mov rdi, r12; call r32_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_binop64
    mov edi, R32_T2; call r32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_store_field
    jmp .Lr32s_ret

.Lr32s_if:
    call r32_expr_a
    mov edi, 0; mov esi, R32_A0; call r32_branch_zero
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    call r32_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    jmp .Lr32s_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    jmp .Lr32s_ret

.Lr32s_while:
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    call r32_expr_a
    mov edi, 0; mov esi, R32_A0; call r32_branch_zero
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    cmp qword ptr [rsp], 0; je 1f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
1:  call r32_emit_j_ph
    mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 2f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
2:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_stmt
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je 1f
    call r32_emit_expr
    mov edi, 0; mov esi, R32_A0; call r32_branch_zero
    mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_stmt
    cmp qword ptr [rsp], 0; je 8f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
8:  call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, ebx; call r32_patch_j
2:  mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 9f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
9:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for_range:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call r32_var_type; mov ebx, eax
    call r32_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call r32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, ebx; call r32_store_var_typed
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call r32_mark_loop; push rax
    mov edi, ebx; call r32_is_64; test eax, eax; jnz .Lr32fr_cmp64
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A1; call r32_load_var
    mov edi, ebx; call r32_is_unsigned; test eax, eax; jnz 10f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 1f
    mov edi, 5; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long
    jmp 2f
1:  mov edi, 4; mov esi, R32_A1; mov edx, R32_A0; call r32_emit_b_long
    jmp 2f
10: cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 11f
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long # bgeu
    jmp 2f
11: mov edi, 6; mov esi, R32_A1; mov edx, R32_A0; call r32_emit_b_long # bltu
    jmp 2f
.Lr32fr_cmp64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; mov edx, R32_A1; call r32_load_var64
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A2; mov edx, R32_A3; call r32_load_var64
    mov edi, TOK_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 12f
    mov edi, TOK_GT
12: mov esi, ebx; call r32_emit_binop64
    mov edi, 1; mov esi, R32_A0; call r32_branch_zero # bne end
2:  mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov edi, ebx; call r32_is_64; test eax, eax; jnz 13f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    RV_I 0x13, 0, R32_A0, R32_A0, 1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    jmp 14f
13: mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; mov edx, R32_A1; call r32_load_var64
    WORDS
    RV32_ADDI R32_A0, R32_A0, 1
    RV_I 0x13, 3, R32_T0, R32_A0, 1 # sltiu t0, a0, 1
    RV32_ADD R32_A1, R32_A1, R32_T0
    WORDS_END
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; mov edx, R32_A1; call r32_store_var64
14: cmp qword ptr [rsp], 0; je 8f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
8:  call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    pop rax; test eax, eax; jz 9f
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
    mov qword ptr [rip + r32_scope_active], 0
9:  dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call r32_var_type; push rax
    RV_I 0x13, 0, R32_A0, 0, 0
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A0; call r32_store_var
    inc qword ptr [rip + r32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, R32_A0; call r32_load_var
    mov rax, qword ptr [rsp]; movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, R32_A1; mov esi, eax; shr esi, 16; call r32_li; jmp 2f
1:  lea edi, [ebx + 1]; mov esi, R32_A1; call r32_load_var
2:  mov edi, 5; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long
    mov r14, rax
    mov edi, ebx; mov rsi, qword ptr [rsp]; xor edx, edx; xor ecx, ecx; call r32_emit_elem_addr
    mov edi, dword ptr [rsp]; and edi, 15; call r32_load_t2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [rsp]; and esi, 15; call r32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call r32_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; mov esi, R32_A0; call r32_load_var
    RV_I 0x13, 0, R32_A0, R32_A0, 1
    pop rdi; mov esi, R32_A0; call r32_store_var
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    pop rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call r32_patch_j
    mov rdi, r15; call r32_patch_continues
    mov rdi, rbx; call r32_patch_breaks
    dec qword ptr [rip + r32_loop_depth]
    jmp .Lr32s_ret

.Lr32s_try:
    mov rdi, r12; call r32_emit_try; jmp .Lr32s_ret

.Lr32s_switch:
    mov rdi, r12; call r32_emit_switch; jmp .Lr32s_ret

.Lr32s_break:
    call r32_emit_j_ph
    mov rcx, qword ptr [rip + r32_brk_cnt]
    cmp rcx, R32_MAX_JUMPS; jae .Lr32s_too_many_jumps
    mov rdx, qword ptr [rip + r32_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov r8d, dword ptr [rip + r32_loop_depth]
    mov r9, qword ptr [rip + r32_sw_depth]
    test r9, r9; jz 1f
    cmp r9, 64; jae 1f
    lea r10, [rip + r32_sw_lstack]
    cmp dword ptr [r10 + r9 * 4], r8d; jne 1f
    mov r8d, r9d; or r8d, 0x40000000
1:  mov rdx, qword ptr [rip + r32_brk_depths]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + r32_brk_cnt]
    jmp .Lr32s_ret

.Lr32s_continue:
    call r32_emit_j_ph
    mov rcx, qword ptr [rip + r32_cnt_cnt]
    cmp rcx, R32_MAX_JUMPS; jae .Lr32s_too_many_jumps
    mov rdx, qword ptr [rip + r32_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + r32_cnt_depths]; mov r8, qword ptr [rip + r32_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + r32_cnt_cnt]
    jmp .Lr32s_ret

.Lr32s_too_many_jumps:
    call backend_too_many_jumps
.Lr32s_unsupported:
    mov rdi, r12; call backend_unsupported_expr
    jmp .Lr32s_ret

.Lr32s_return:
    mov rax, qword ptr [rip + r32_cur_fn_idx]; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_SB; je .Lr32s_unsupported
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz .Lr32s_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call r32_emit_expr; jmp 2f
1:  RV_I 0x13, 0, R32_A0, 0, 0
    RV_I 0x13, 0, R32_A1, 0, 0
2:  call r32_emit_epilogue; jmp .Lr32s_ret
.Lr32s_ret_sret:
    mov edi, dword ptr [rax + FN_OFF_RET_TYPE]; call r32_copy_size; mov r13d, eax
    call r32_expr_a
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    xor edi, edi; mov esi, R32_A2; call r32_load_var
    mov edi, r13d; call r32_emit_copy_bytes
    xor edi, edi; mov esi, R32_A0; call r32_load_var
    call r32_emit_epilogue; jmp .Lr32s_ret

.Lr32s_expr:
    call r32_expr_a; jmp .Lr32s_ret
.Lr32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_stmts
.Lr32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_patch_breaks:
    mov esi, dword ptr [rip + r32_loop_depth]
r32_patch_breaks_tag:
    push rbx; push r12
    mov rbx, rdi; mov r12d, esi; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + r32_brk_cnt]; jae 3f
    mov rdx, qword ptr [rip + r32_brk_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + r32_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    mov rdx, qword ptr [rip + r32_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

r32_patch_continues:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + r32_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + r32_cnt_cnt]; jae 3f
    mov rdx, qword ptr [rip + r32_cnt_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + r32_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call r32_patch_j; pop rcx
    mov rdx, qword ptr [rip + r32_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

r32_emit_arr_init:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi; mov r14d, edx
    mov eax, r14d; and eax, 15; mov r15d, eax
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT; jne 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A1; call r32_lea_var
    mov edi, r13d; mov esi, R32_A2; call r32_lea_var
    mov eax, r14d; shr eax, 16
    lea rdx, [rip + .Lr32_ty_size]; movzx edx, byte ptr [rdx + r15]
    imul eax, edx
    mov edi, eax; call r32_emit_copy_bytes; jmp .Lr32ai_done
10: test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lr32ai_rep
    mov rbx, qword ptr [r12 + NODE_OFF_A]; xor ecx, ecx
1:  cmp rbx, -1; je .Lr32ai_done
    push rcx
    mov rdi, rbx; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    lea rdx, [rip + .Lr32_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov rcx, qword ptr [rsp]; imul rcx, rdx
    mov edi, R32_T0; mov esi, ecx; call r32_li
    RV_R 0x33, 0, 0, R32_T2, R32_T2, R32_T0
    mov edi, r15d; call r32_store_t2
    pop rcx; inc rcx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lr32ai_rep:
    call r32_expr_a
    call r32_push_a0a1
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, R32_T1; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    mov edi, R32_A0; mov esi, R32_A1; call r32_pop_pair
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r15d; call r32_store_t2
    lea rdx, [rip + .Lr32_ty_size]; movzx r8d, byte ptr [rdx + r15]
    mov edi, 0x13; xor esi, esi; mov edx, R32_T2; mov ecx, R32_T2; call r32_i
    RV_I 0x13, 0, R32_T1, R32_T1, -1
    mov edi, 1; mov esi, R32_T1; call r32_branch_zero
    mov edi, eax; mov esi, ebx; call r32_patch_j
.Lr32ai_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_emit_switch:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov dword ptr [rbp - 8], -1                 # jumps to end of switch
    call r32_expr_a
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r13d; call ty_agg_size
    mov r14d, eax                               # is_agg_scrut
    test r14d, r14d; jnz 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r13d; call r32_store_var_typed; jmp 11f
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
11: mov rax, qword ptr [rip + r32_sw_depth]
    inc rax
    mov qword ptr [rip + r32_sw_depth], rax
    cmp rax, 64; jae 110f
    lea rcx, [rip + r32_sw_lstack]
    mov edx, dword ptr [rip + r32_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
110: mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lr32sw_loop:
    cmp rbx, -1; je .Lr32sw_def
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    test r14d, r14d; jnz 12f
    mov edi, r13d; call r32_is_64; test eax, eax; jnz .Lr32sw_cmp64
12: mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    test r14d, r14d; jz 1f
    RV_I 0x03, 2, R32_A0, R32_A0, 0 # lw a0, 0(a0)
1:  cmp qword ptr [r15 + NODE_OFF_A], -1
    je 2f
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 2f
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rdi + NODE_OFF_A]
    mov edi, R32_A1
    call r32_li
    jmp 3f
2:  mov edi, R32_A1; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call r32_li
3:  mov edi, 1; mov esi, R32_A0; mov edx, R32_A1; call r32_emit_b_long # bne next_case
    push rax                                    # [rsp] = next_case jal
    jmp .Lr32sw_after_cmp
.Lr32sw_cmp64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; mov edx, R32_A1; call r32_load_var64
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rdi + NODE_OFF_A]
    mov edi, R32_A2; mov esi, R32_A3; call r32_li64
    WORDS
    RV_R 0x33, 4, 0, R32_T0, R32_A0, R32_A2
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_R 0x33, 6, 0, R32_T0, R32_T0, R32_T1
    WORDS_END
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero
    push rax
.Lr32sw_after_cmp:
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
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A1; call r32_load_var
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call ty_agg_size
    mov rdx, qword ptr [rsp + 8]
    lea r8d, [edx * 8 + 8]
    test eax, eax; jnz 41f
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jnz 42f
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A1; call r32_i
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_A0; call r32_store_var
    jmp 40f
42: push r8
    mov edi, 0x03; mov esi, 2; mov edx, R32_A0; mov ecx, R32_A1; call r32_i
    pop r8; add r8d, 4
    mov edi, 0x03; mov esi, 2; mov edx, R32_A2; mov ecx, R32_A1; call r32_i
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_A0; mov edx, R32_A2; call r32_store_var64
    jmp 40f
41: push rax                                    # agg_size
    mov edi, 0x13; xor esi, esi; mov edx, R32_A1; mov ecx, R32_A1; call r32_i
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_A2; call r32_lea_var
    pop rdi; call r32_emit_copy_bytes
    pop rax
40: pop rdx; pop rcx
    inc edx
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r15 + NODE_OFF_C]; call r32_emit_block
    lea rdi, [rbp - 8]; call riscv_link_exit
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lr32sw_loop

.Lr32sw_def:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lr32sw_end
    call r32_emit_block
.Lr32sw_end:
    mov edi, dword ptr [rbp - 8]; call riscv_patch_exits
    mov rdi, qword ptr [rip + g_code_len]
    mov esi, dword ptr [rip + r32_sw_depth]
    or esi, 0x40000000
    call r32_patch_breaks_tag
    dec qword ptr [rip + r32_sw_depth]
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# r32_emit_try(rdi=node_ptr)
r32_emit_try:
    push rbp; mov rbp, rsp
    sub rsp, 16
    push rbx; push r12
    mov r12, rdi
    mov rax, qword ptr [rip + r32_try_frame]
    mov qword ptr [rbp - 16], rax               # enclosing handler
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rbp - 8], eax                # catch binding
    mov dword ptr [rbp - 4], -1                 # jumps to catch
    lea rax, [rbp - 16]
    mov qword ptr [rip + r32_try_frame], rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call r32_emit_block
    mov rax, qword ptr [rbp - 16]
    mov qword ptr [rip + r32_try_frame], rax
    call r32_emit_j_ph; mov rbx, rax             # skip handler on success
    mov edi, dword ptr [rbp - 4]; call riscv_patch_exits
    call r32_emit_frame_sp
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_block
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop r12; pop rbx
    leave; ret

# --- Binary Operations (RV32IM) ---
r32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .Lr32b_add
    CASE ebx, TOK_MINUS, .Lr32b_sub
    CASE ebx, TOK_STAR, .Lr32b_mul
    CASE ebx, TOK_SLASH, .Lr32b_div
    CASE ebx, TOK_PERCENT, .Lr32b_rem
    CASE ebx, TOK_AMP, .Lr32b_and
    CASE ebx, TOK_PIPE, .Lr32b_or
    CASE ebx, TOK_CARET, .Lr32b_xor
    CASE ebx, TOK_SHL, .Lr32b_shl
    CASE ebx, TOK_SHR, .Lr32b_shr
    CASE ebx, TOK_EQ, .Lr32b_eq
    CASE ebx, TOK_NEQ, .Lr32b_neq
    CASE ebx, TOK_LT, .Lr32b_lt
    CASE ebx, TOK_LE, .Lr32b_le
    CASE ebx, TOK_GT, .Lr32b_gt
    CASE ebx, TOK_GE, .Lr32b_ge
    CASE ebx, TOK_PLUS_WRAP, .Lr32b_addw
    CASE ebx, TOK_MINUS_WRAP, .Lr32b_subw
    CASE ebx, TOK_STAR_WRAP, .Lr32b_mulw
    CASE ebx, TOK_PLUS_SAT, .Lr32b_sat
    CASE ebx, TOK_MINUS_SAT, .Lr32b_sat
    SWITCH_END
    cmp ebx, TOK_STAR_SAT;   jne .Lr32b_ret
    cmp r12d, TY_U32; je .Lr32b_mulu32
    cmp r12d, TY_U64; je .Lr32b_mulu32

# Align the N-bit value to the top of a 64-bit word, so saturation
# at either endpoint also gives the N-bit endpoint after shifting back.
# Scale both add/sub operands, but only one factor for multiplication.
.Lr32b_sat:
    push r13
    lea rax, [rip + g_ty_width]
    movzx ecx, byte ptr [rax + r12]
    mov r13d, 32
    sub r13d, ecx
    cmp ebx, TOK_STAR_SAT; je 1f
    mov edi, 0x13; mov esi, 1; mov edx, R32_A3; mov ecx, R32_A1; mov r8d, r13d; call r32_i # slli a3, a1, shift
    RV32_ADDI R32_A2, R32_ZERO, 0
    jmp 3f
1:  RV32_ADDI R32_A2, R32_A1, 0
    cmp r12d, TY_U8; jae 2f
    RV_I 0x13, 5, R32_A3, R32_A1, 0x41F # srai a3, a1, 31
    jmp 3f
2:  RV32_ADDI R32_A3, R32_ZERO, 0
3:  mov edi, 0x13; mov esi, 1; mov edx, R32_A1; mov ecx, R32_A0; mov r8d, r13d; call r32_i # slli a1, a0, shift
    RV32_ADDI R32_A0, R32_ZERO, 0
    mov esi, TY_I64
    cmp r12d, TY_U8; jb 4f
    mov esi, TY_U64
4:  mov edi, ebx; call r32_emit_binop64
    cmp r12d, TY_U8; jae 5f
    or r13d, 0x400                                  # arithmetic right shift
5:  mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A1; mov r8d, r13d; call r32_i
    pop r13
    jmp .Lr32b_ret

.Lr32b_addw:
    RV_R 0x33, 0, 0, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret
.Lr32b_subw:
    RV_R 0x33, 0, 0x20, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret
.Lr32b_mulw:
    RV_R 0x33, 0, 1, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret

.Lr32b_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_addu32
    cmp r12d, TY_U64; je .Lr32b_addu32
    cmp r12d, TY_I32; je .Lr32b_addi32
    cmp r12d, TY_I64; jne 1f
.Lr32b_addi32:
    WORDS
    RV_R 0x33, 0, 0, R32_T2, R32_A0, R32_A1
    RV_R 0x33, 4, 0, R32_T0, R32_A0, R32_T2
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_T2
    RV_R 0x33, 7, 0, R32_T0, R32_T0, R32_T1
    WORDS_END
    mov edi, 4; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV_I 0x13, 0, R32_A0, R32_T2, 0
    jmp .Lr32b_ret
.Lr32b_addu32:
    RV_R 0x33, 0, 0, R32_T2, R32_A0, R32_A1
    mov edi, 6; mov esi, R32_T2; mov edx, R32_A0; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV_I 0x13, 0, R32_A0, R32_T2, 0
    jmp .Lr32b_ret
1:  RV_R 0x33, 0, 0, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_subu32
    cmp r12d, TY_U64; je .Lr32b_subu32
    cmp r12d, TY_I32; je .Lr32b_subi32
    cmp r12d, TY_I64; jne 1f
.Lr32b_subi32:
    WORDS
    RV_R 0x33, 0, 0x20, R32_T2, R32_A0, R32_A1
    RV_R 0x33, 4, 0, R32_T0, R32_A0, R32_A1
    RV_R 0x33, 4, 0, R32_T1, R32_A0, R32_T2
    RV_R 0x33, 7, 0, R32_T0, R32_T0, R32_T1
    WORDS_END
    mov edi, 4; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV_I 0x13, 0, R32_A0, R32_T2, 0
    jmp .Lr32b_ret
.Lr32b_subu32:
    mov edi, 6; mov esi, R32_A0; mov edx, R32_A1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV_R 0x33, 0, 0x20, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
1:  RV_R 0x33, 0, 0x20, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lr32b_mulu32
    cmp r12d, TY_U64; je .Lr32b_mulu32
    cmp r12d, TY_I32; je .Lr32b_muli32
    cmp r12d, TY_I64; jne 1f
.Lr32b_muli32:
    WORDS
    RV_R 0x33, 1, 1, R32_T0, R32_A0, R32_A1 # mulh
    RV_R 0x33, 0, 1, R32_A0, R32_A0, R32_A1 # mul
    RV_I 0x13, 5, R32_T1, R32_A0, 0x41F # srai t1, a0, 31
    WORDS_END
    mov edi, 1; mov esi, R32_T0; mov edx, R32_T1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    jmp .Lr32b_ret
.Lr32b_mulu32:
    RV_R 0x33, 3, 1, R32_T0, R32_A0, R32_A1 # mulhu
    RV_R 0x33, 0, 1, R32_A0, R32_A0, R32_A1
    cmp ebx, TOK_STAR_SAT; jne 2f
    RV_B 0, R32_T0, R32_ZERO, 8 # beq t0, zero, +8
    RV_I 0x13, 0, R32_A0, 0, -1 # li a0, -1
    jmp .Lr32b_ret
2:
    mov edi, 1; mov esi, R32_T0; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    jmp .Lr32b_ret
1:  RV_R 0x33, 0, 1, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_norm_check; jmp .Lr32b_ret

.Lr32b_div:
    mov edi, 0; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_DIV0; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: mov edi, R32_T0; call r32_li
    RV_B 1, R32_A0, R32_T0, 16
    mov edi, R32_T1; mov esi, -1; call r32_li
    mov edi, 0; mov esi, R32_A1; mov edx, R32_T1; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
1:  RV_R 0x33, 4, 1, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
2:  RV_R 0x33, 5, 1, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret

.Lr32b_rem:
    mov edi, 0; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_DIV0; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 1f
    RV_R 0x33, 6, 1, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
1:  RV_R 0x33, 7, 1, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret

.Lr32b_and:
    RV_R 0x33, 7, 0, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
.Lr32b_or:
    RV_R 0x33, 6, 0, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
.Lr32b_xor:
    RV_R 0x33, 4, 0, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret

.Lr32b_shl:
    lea rax, [rip + .Lr32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, R32_T0; call r32_li
    mov edi, 7; mov esi, R32_A1; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    RV_R 0x33, 1, 0, R32_A0, R32_A0, R32_A1
    mov edi, r12d; call r32_emit_wrap; jmp .Lr32b_ret

.Lr32b_shr:
    lea rax, [rip + .Lr32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, R32_T0; call r32_li
    mov edi, 7; mov esi, R32_A1; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov edi, r12d; call r32_is_unsigned; test eax, eax; jnz 1f
    RV_R 0x33, 5, 0x20, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret
1:  RV_R 0x33, 5, 0, R32_A0, R32_A0, R32_A1
    jmp .Lr32b_ret

.Lr32b_eq:
    RV_R 0x33, 4, 0, R32_A0, R32_A0, R32_A1
    RV_I 0x13, 3, R32_A0, R32_A0, 1
    jmp .Lr32b_ret
.Lr32b_neq:
    RV_R 0x33, 4, 0, R32_A0, R32_A0, R32_A1
    RV_R 0x33, 3, 0, R32_A0, R32_ZERO, R32_A0
    jmp .Lr32b_ret
.Lr32b_lt:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r; jmp .Lr32b_ret
.Lr32b_gt:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A1; mov r9d, R32_A0; call r32_r; jmp .Lr32b_ret
.Lr32b_le:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A1; mov r9d, R32_A0; call r32_r
    RV_I 0x13, 4, R32_A0, R32_A0, 1
    jmp .Lr32b_ret
.Lr32b_ge:
    mov edi, r12d; call r32_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_A0; mov r8d, R32_A0; mov r9d, R32_A1; call r32_r
    RV_I 0x13, 4, R32_A0, R32_A0, 1
.Lr32b_ret:
    pop r12; pop rbx; ret

# --- 64-bit Binary Operations (a1:a0 = lhs, a3:a2 = rhs -> a1:a0 or a0 bool) ---
r32_emit_binop64:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .Lr32b64_add
    CASE ebx, TOK_PLUS_SAT, .Lr32b64_add
    CASE ebx, TOK_MINUS, .Lr32b64_sub
    CASE ebx, TOK_MINUS_SAT, .Lr32b64_sub
    CASE ebx, TOK_STAR, .Lr32b64_mul
    CASE ebx, TOK_STAR_SAT, .Lr32b64_mul
    CASE ebx, TOK_SLASH, .Lr32b64_div
    CASE ebx, TOK_PERCENT, .Lr32b64_rem
    CASE ebx, TOK_AMP, .Lr32b64_and
    CASE ebx, TOK_PIPE, .Lr32b64_or
    CASE ebx, TOK_CARET, .Lr32b64_xor
    CASE ebx, TOK_SHL, .Lr32b64_shl
    CASE ebx, TOK_SHR, .Lr32b64_shr
    CASE ebx, TOK_EQ, .Lr32b64_eq
    CASE ebx, TOK_NEQ, .Lr32b64_neq
    CASE ebx, TOK_LT, .Lr32b64_lt
    CASE ebx, TOK_LE, .Lr32b64_le
    CASE ebx, TOK_GT, .Lr32b64_gt
    CASE ebx, TOK_GE, .Lr32b64_ge
    CASE ebx, TOK_PLUS_WRAP, .Lr32b64_addw
    CASE ebx, TOK_MINUS_WRAP, .Lr32b64_subw
    CASE ebx, TOK_STAR_WRAP, .Lr32b64_mulw
    SWITCH_END
    jmp .Lr32b64_ret

.Lr32b64_addw:
    WORDS
    RV32_ADD R32_T0, R32_A0, R32_A2
    RV_R 0x33, 3, 0, R32_T1, R32_T0, R32_A0 # sltu t1, t0, a0
    RV32_ADD R32_A1, R32_A1, R32_A3
    RV32_ADD R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_subw:
    WORDS
    RV_R 0x33, 3, 0, R32_T1, R32_A0, R32_A2 # sltu t1, a0, a2
    RV32_SUB R32_A0, R32_A0, R32_A2
    RV32_SUB R32_A1, R32_A1, R32_A3
    RV32_SUB R32_A1, R32_A1, R32_T1
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_mulw:
    RV32_ADDI R32_A4, R32_ZERO, 2
    mov edi, R32_HELPER_MUL64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_add:
    cmp ebx, TOK_PLUS_SAT; je 10f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lr32b64_addw
10: RV32_ADD R32_T0, R32_A0, R32_A2
    RV_R 0x33, 3, 0, R32_T1, R32_T0, R32_A0
    cmp r12d, TY_U64; je 1f
    # Signed i64 add: res_hi = a1 + a3 + carry; ovf iff ((a1^res_hi) & (a3^res_hi)) < 0
    WORDS
    RV32_ADD R32_T2, R32_A1, R32_A3
    RV32_ADD R32_T2, R32_T2, R32_T1
    RV_R 0x33, 4, 0, R32_T3, R32_A1, R32_T2
    RV_R 0x33, 4, 0, R32_T4, R32_A3, R32_T2
    RV_R 0x33, 7, 0, R32_T3, R32_T3, R32_T4
    WORDS_END
    cmp ebx, TOK_PLUS_SAT; je .Lr32b64_sat_signed
    mov edi, 4; mov esi, R32_T3; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32b64_ret
1:  # Unsigned u64 add: trap if (a1+a3) carried or (a1+a3+t1) carried
    WORDS
    RV32_ADD R32_T3, R32_A1, R32_A3
    RV_R 0x33, 3, 0, R32_T4, R32_T3, R32_A1
    RV32_ADD R32_T2, R32_T3, R32_T1
    RV_R 0x33, 3, 0, R32_T1, R32_T2, R32_T3
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_T1
    WORDS_END
    cmp ebx, TOK_PLUS_SAT; je .Lr32b64_sat_unsigned
    mov edi, 1; mov esi, R32_T4; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32b64_ret

.Lr32b64_sub:
    cmp ebx, TOK_MINUS_SAT; je 10f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lr32b64_subw
10: RV_R 0x33, 3, 0, R32_T1, R32_A0, R32_A2
    RV32_SUB R32_T0, R32_A0, R32_A2
    cmp r12d, TY_U64; je 1f
    # Signed i64 sub: res_hi = a1 - a3 - borrow; ovf iff ((a1^a3) & (a1^res_hi)) < 0
    WORDS
    RV32_SUB R32_T2, R32_A1, R32_A3
    RV32_SUB R32_T2, R32_T2, R32_T1
    RV_R 0x33, 4, 0, R32_T3, R32_A1, R32_A3
    RV_R 0x33, 4, 0, R32_T4, R32_A1, R32_T2
    RV_R 0x33, 7, 0, R32_T3, R32_T3, R32_T4
    WORDS_END
    cmp ebx, TOK_MINUS_SAT; je .Lr32b64_sat_signed
    mov edi, 4; mov esi, R32_T3; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32b64_ret
1:  # Unsigned u64 sub: trap if a1 <u a3 or (a1 - a3) <u borrow
    WORDS
    RV32_SUB R32_T3, R32_A1, R32_A3
    RV_R 0x33, 3, 0, R32_T4, R32_A1, R32_A3
    RV32_SUB R32_T2, R32_T3, R32_T1
    RV_R 0x33, 3, 0, R32_T1, R32_T3, R32_T1
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_T1
    WORDS_END
    cmp ebx, TOK_MINUS_SAT; je .Lr32b64_sat_unsigned
    mov edi, 1; mov esi, R32_T4; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32b64_ret

# t3 is negative on signed overflow. The wrapped high word t2
# then has the opposite sign to the mathematical result.
.Lr32b64_sat_signed:
    mov edi, 5; mov esi, R32_T3; call r32_branch_zero; push rax
    RV_I 0x13, 5, R32_T0, R32_T2, 0x41F # srai t0, t2, 31
    mov edi, R32_T2; mov esi, 0x80000000; call r32_li
    RV_R 0x33, 4, 0, R32_T2, R32_T0, R32_T2
    jmp 2f
.Lr32b64_sat_unsigned:
    xor edi, edi; mov esi, R32_T4; call r32_branch_zero; push rax
    xor esi, esi; cmp ebx, TOK_MINUS_SAT; sete sil; dec esi
    mov edi, R32_T0; call r32_li
    RV32_ADDI R32_T2, R32_T0, 0
2:  pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32b64_ret

.Lr32b64_mul:
    cmp ebx, TOK_STAR_SAT; je 2f
    mov esi, 2
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
2:  xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp ebx, TOK_STAR_SAT; jne 1f
    or esi, 8
1:  mov edi, R32_A4; call r32_li
    mov edi, R32_HELPER_MUL64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_div:
    xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp qword ptr [rip + g_no_ovf_checks], 0; je 1f
    or esi, 4
1:  mov edi, R32_A4; call r32_li
    mov edi, R32_HELPER_DIVMOD64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_rem:
    mov esi, 2
    cmp r12d, TY_U64; jne 1f
    or esi, 1
1:  mov edi, R32_A4; call r32_li
    mov edi, R32_HELPER_DIVMOD64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_and:
    RV_R 0x33, 7, 0, R32_A0, R32_A0, R32_A2
    RV_R 0x33, 7, 0, R32_A1, R32_A1, R32_A3
    jmp .Lr32b64_ret

.Lr32b64_or:
    RV_R 0x33, 6, 0, R32_A0, R32_A0, R32_A2
    RV_R 0x33, 6, 0, R32_A1, R32_A1, R32_A3
    jmp .Lr32b64_ret

.Lr32b64_xor:
    RV_R 0x33, 4, 0, R32_A0, R32_A0, R32_A2
    RV_R 0x33, 4, 0, R32_A1, R32_A1, R32_A3
    jmp .Lr32b64_ret

.Lr32b64_shl:
    mov edi, 1; mov esi, R32_A3; mov edx, R32_ZERO; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov edi, R32_T0; mov esi, 64; call r32_li
    mov edi, 7; mov esi, R32_A2; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    RV32_ADDI R32_A4, R32_ZERO, 0
    mov edi, R32_HELPER_SH64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_shr:
    mov edi, 1; mov esi, R32_A3; mov edx, R32_ZERO; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov edi, R32_T0; mov esi, 64; call r32_li
    mov edi, 7; mov esi, R32_A2; mov edx, R32_T0; mov ecx, TRAP_SHIFT; call r32_emit_b_trap
    mov esi, 1
    cmp r12d, TY_U64; jne 1f
    mov esi, 2
1:  mov edi, R32_A4; call r32_li
    mov edi, R32_HELPER_SH64; call r32_emit_call_helper
    jmp .Lr32b64_ret

.Lr32b64_eq:
    WORDS
    RV_R 0x33, 4, 0, R32_T0, R32_A0, R32_A2
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_R 0x33, 6, 0, R32_T0, R32_T0, R32_T1
    RV_I 0x13, 3, R32_A0, R32_T0, 1
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_neq:
    WORDS
    RV_R 0x33, 4, 0, R32_T0, R32_A0, R32_A2
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_R 0x33, 6, 0, R32_T0, R32_T0, R32_T1
    RV_R 0x33, 3, 0, R32_A0, R32_ZERO, R32_T0
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_lt:
    # (a1 < a3) | ((a1 == a3) & (a0 <u a2))
    mov esi, 2; cmp r12d, TY_U64; jne 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A1; mov r9d, R32_A3; call r32_r
    WORDS
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_I 0x13, 3, R32_T1, R32_T1, 1
    RV_R 0x33, 3, 0, R32_T2, R32_A0, R32_A2
    RV_R 0x33, 7, 0, R32_T1, R32_T1, R32_T2
    RV_R 0x33, 6, 0, R32_A0, R32_T0, R32_T1
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_ge:
    mov esi, 2; cmp r12d, TY_U64; jne 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A1; mov r9d, R32_A3; call r32_r
    WORDS
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_I 0x13, 3, R32_T1, R32_T1, 1
    RV_R 0x33, 3, 0, R32_T2, R32_A0, R32_A2
    RV_R 0x33, 7, 0, R32_T1, R32_T1, R32_T2
    RV_R 0x33, 6, 0, R32_A0, R32_T0, R32_T1
    RV_I 0x13, 4, R32_A0, R32_A0, 1
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_gt:
    mov esi, 2; cmp r12d, TY_U64; jne 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A3; mov r9d, R32_A1; call r32_r
    WORDS
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_I 0x13, 3, R32_T1, R32_T1, 1
    RV_R 0x33, 3, 0, R32_T2, R32_A2, R32_A0
    RV_R 0x33, 7, 0, R32_T1, R32_T1, R32_T2
    RV_R 0x33, 6, 0, R32_A0, R32_T0, R32_T1
    WORDS_END
    jmp .Lr32b64_ret

.Lr32b64_le:
    mov esi, 2; cmp r12d, TY_U64; jne 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, R32_T0; mov r8d, R32_A3; mov r9d, R32_A1; call r32_r
    WORDS
    RV_R 0x33, 4, 0, R32_T1, R32_A1, R32_A3
    RV_I 0x13, 3, R32_T1, R32_T1, 1
    RV_R 0x33, 3, 0, R32_T2, R32_A2, R32_A0
    RV_R 0x33, 7, 0, R32_T1, R32_T1, R32_T2
    RV_R 0x33, 6, 0, R32_A0, R32_T0, R32_T1
    RV_I 0x13, 4, R32_A0, R32_A0, 1
    WORDS_END
.Lr32b64_ret:
    pop r12; pop rbx; ret

