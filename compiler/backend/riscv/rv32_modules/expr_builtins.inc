# compiler/backend/riscv/rv32_modules/expr_builtins.inc — Expressions, calls & builtins
# --- Expressions ---
r32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lr32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .Lr32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .Lr32e_unsupported
    SWITCH_SMALL eax
    CASE eax, NODE_INT, .Lr32e_int
    CASE eax, NODE_BOOL, .Lr32e_int
    CASE eax, NODE_STR, .Lr32e_str
    CASE eax, NODE_IDENT, .Lr32e_ident
    CASE eax, NODE_STRUCT_LIT, .Lr32e_struct_lit
    CASE eax, NODE_FIELD, .Lr32e_field
    CASE eax, NODE_ENUM_VAL, .Lr32e_enum_val
    CASE eax, NODE_RES_OK, .Lr32e_res_ctor
    CASE eax, NODE_RES_ERR, .Lr32e_res_ctor
    CASE eax, NODE_TRY_OP, .Lr32e_try_op
    CASE eax, NODE_UNARY, .Lr32e_unary
    CASE eax, NODE_BINARY, .Lr32e_binary
    CASE eax, NODE_CAST, .Lr32e_cast
    CASE eax, NODE_INDEX, .Lr32e_index
    CASE eax, NODE_LEN, .Lr32e_len
    CASE eax, NODE_METHOD, .Lr32e_method
    CASE eax, NODE_CALL, .Lr32e_call
    SWITCH_END
    jmp .Lr32e_unsupported

.Lr32e_int:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jz 1f
    mov edi, R32_A0; mov esi, R32_A1; mov rdx, qword ptr [r12 + NODE_OFF_A]; call r32_li64; jmp .Lr32e_ret
1:  mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_A]; call r32_li; jmp .Lr32e_ret

.Lr32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr; jmp .Lr32e_ret

.Lr32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call r32_var_type; mov ebx, eax
    mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_lea_var; jmp .Lr32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call r32_load_var_typed; jmp .Lr32e_ret

.Lr32e_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    jmp .Lr32e_ret
1:  mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, R32_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    RV_S 0x23, 2, R32_T2, R32_A0, 0
    mov r14, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
2:  cmp r14, -1; je 3f
    mov rdi, r14; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    lea r8d, [r15d * 8 + 8]
    push r8
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A0; call r32_s
    pop r8
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax; push r8
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call r32_is_64
    pop r8; pop rax
    test eax, eax; jz 20f
    add r8d, 4
    push rax
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A1; call r32_s
    pop rax
20: inc r15d
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  mov edi, r13d; mov esi, R32_A0; call r32_lea_var
    jmp .Lr32e_ret

.Lr32e_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call r32_emit_expr
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    mov edi, R32_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call r32_li
    RV_R 0x33, 0, 0, R32_T2, R32_T2, R32_T0
    mov edi, dword ptr [r15 + NODE_OFF_TYPE]; call r32_store_field
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; mov esi, R32_A0; call r32_lea_var; jmp .Lr32e_ret

.Lr32e_field:
    call r32_expr_a
    mov edi, R32_T0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call r32_li
    RV_R 0x33, 0, 0, R32_T2, R32_A0, R32_T0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jz 1f
    RV32_ADDI R32_A0, R32_T2, 0                # nested aggregate lives in its parent
    jmp .Lr32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2
    jmp .Lr32e_ret

.Lr32e_res_ctor:
    xor r14d, r14d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r14b
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    call r32_expr_a
    mov rcx, qword ptr [r12 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rcx + NODE_OFF_TYPE]
    cmp r15d, TY_SB; je .Lr32e_unsupported
    mov edi, r15d; call r32_copy_size
    test eax, eax; jnz 1f
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
    RV_S 0x23, 2, R32_T2, R32_A0, 8
    mov edi, r15d; call r32_is_64
    test eax, eax; jz 2f
    RV_S 0x23, 2, R32_T2, R32_A1, 12
    jmp 2f
1:  push rax
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, r13d; mov esi, R32_A2; call r32_lea_var
    RV_I 0x13, 0, R32_A2, R32_A2, 8
    pop rdi; call r32_emit_copy_bytes
    mov edi, r13d; mov esi, R32_T2; call r32_lea_var
2:  mov edi, 0x13; xor esi, esi; mov edx, R32_T0; xor ecx, ecx; mov r8d, r14d; call r32_i
    RV_S 0x23, 2, R32_T2, R32_T0, 0
    RV_I 0x13, 0, R32_A0, R32_T2, 0
    jmp .Lr32e_ret

.Lr32e_try_op:
    call r32_expr_a
    RV_I 0x03, 2, R32_T0, R32_A0, 0
    mov edi, 0; mov esi, R32_T0; call r32_branch_zero
    mov r13, rax                                # ok branch
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]    # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lr32e_to_catch
    # Propagate Err via sret (var_id 0)
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    xor edi, edi; mov esi, R32_A2; call r32_load_var
    WORDS
    RV_I 0x13, 0, R32_T0, 0, 1
    RV_S 0x23, 2, R32_A2, R32_T0, 0
    RV_I 0x13, 0, R32_A1, R32_A1, 8
    RV_I 0x13, 0, R32_A2, R32_A2, 8
    WORDS_END
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 1f
    WORDS
    RV_I 0x03, 2, R32_T1, R32_A1, 0
    RV_S 0x23, 2, R32_A2, R32_T1, 0
    RV_I 0x03, 2, R32_T1, R32_A1, 4
    RV_S 0x23, 2, R32_A2, R32_T1, 4
    WORDS_END
    jmp 2f
1:  mov edi, eax; call r32_emit_copy_bytes
2:  xor edi, edi; mov esi, R32_A0; call r32_load_var
    call r32_emit_epilogue
    jmp .Lr32e_to_ok
.Lr32e_to_catch:
    mov r15, qword ptr [rip + r32_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1; je 4f
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 3f
    mov edi, r14d; call r32_is_64; test eax, eax; jnz 30f
    RV_I 0x03, 2, R32_A0, R32_A0, 8
    mov edi, ebx; mov esi, R32_A0; call r32_store_var
    jmp 4f
30: RV_I 0x03, 2, R32_A1, R32_A0, 12
    RV_I 0x03, 2, R32_A0, R32_A0, 8
    mov edi, ebx; mov esi, R32_A0; mov edx, R32_A1; call r32_store_var64
    jmp 4f
3:  push rax
    RV_I 0x13, 0, R32_A1, R32_A0, 8
    mov edi, ebx; mov esi, R32_A2; call r32_lea_var
    pop rdi; call r32_emit_copy_bytes
4:  lea rdi, [r15 + 12]; call riscv_link_exit
.Lr32e_to_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size; test eax, eax; jnz 5f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64; test eax, eax; jz 6f
    RV_I 0x03, 2, R32_A1, R32_A0, 12
6:  RV_I 0x03, 2, R32_A0, R32_A0, 8
    jmp .Lr32e_ret
5:  RV_I 0x13, 0, R32_A0, R32_A0, 8
    jmp .Lr32e_ret

.Lr32e_unary:
    call r32_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64; test eax, eax; jnz 3f
    RV_R 0x33, 0, 0x20, R32_A0, R32_ZERO, R32_A0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_wrap; jmp .Lr32e_ret
3:  mov rdi, r12; call r32_set_loc
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0 # sltu t1, zero, a0
    RV32_SUB R32_T2, R32_ZERO, R32_A1
    RV32_SUB R32_T2, R32_T2, R32_T1
    WORDS_END
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 4f
    RV_R 0x33, 7, 0, R32_T1, R32_A1, R32_T2 # and t1, a1, t2
    mov edi, 4; mov esi, R32_T1; mov edx, R32_ZERO; mov ecx, TRAP_OVERFLOW; call r32_emit_b_trap
4:  RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T2, 0
    jmp .Lr32e_ret
1:  RV_I 0x13, 3, R32_A0, R32_A0, 1
    jmp .Lr32e_ret
2:  RV_I 0x13, 4, R32_A0, R32_A0, -1
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_is_64; test eax, eax; jnz 5f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_emit_wrap; jmp .Lr32e_ret
5:  RV_I 0x13, 4, R32_A1, R32_A1, -1
    jmp .Lr32e_ret

.Lr32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lr32e_and
    cmp ebx, TOK_OR;  je .Lr32e_or
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_ENUM_BASE; jb 0f
    cmp eax, TY_FN_BASE; jae 0f
    mov r13d, TY_I32
0:  mov edi, r13d; call r32_is_64; test eax, eax; jnz .Lr32e_binary64
    call r32_expr_a
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, ebx; mov esi, r13d; mov rdx, qword ptr [r12 + NODE_OFF_B]; mov rcx, r12
    call r32_fix_shift_cnt
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; jne 3f
    mov edi, HELPER_STR_CONCAT; call r32_emit_call_helper; jmp .Lr32e_ret
3:
    cmp ebx, TOK_EQ; je 2f
    cmp ebx, TOK_NEQ; jne .Lr32e_unsupported
2:
    mov edi, HELPER_STR_EQ; call r32_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lr32e_ret
    RV_I 0x13, 4, R32_A0, R32_A0, 1
    jmp .Lr32e_ret
1:  mov rdi, r12; call r32_set_loc
    mov edi, ebx; mov esi, r13d; call r32_emit_binop; jmp .Lr32e_ret

.Lr32e_binary64:
    call r32_expr_a
    call r32_push_a0a1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    mov edi, ebx; mov esi, r13d; mov rdx, qword ptr [r12 + NODE_OFF_B]; mov rcx, r12
    call r32_fix_shift_cnt
    RV32_ADDI R32_A2, R32_A0, 0
    RV32_ADDI R32_A3, R32_A1, 0
    mov edi, R32_A0; mov esi, R32_A1; call r32_pop_pair
    mov rdi, r12; call r32_set_loc
    mov edi, ebx; mov esi, r13d; call r32_emit_binop64; jmp .Lr32e_ret

.Lr32e_and:
    call r32_expr_a
    mov edi, 0; mov esi, R32_A0; call r32_branch_zero; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    RV_R 0x33, 3, 0, R32_A0, R32_ZERO, R32_A0
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32e_or:
    call r32_expr_a
    mov edi, 1; mov esi, R32_A0; call r32_branch_zero; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    RV_R 0x33, 3, 0, R32_A0, R32_ZERO, R32_A0
    call r32_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV_I 0x13, 0, R32_A0, 0, 1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32e_cast:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, r15d; call r32_is_64; test eax, eax; jnz 1f
    mov edi, r15d; call r32_emit_wrap; jmp .Lr32e_ret
1:  mov edi, r14d; call r32_is_64; test eax, eax; jnz .Lr32e_ret
    cmp r14d, TY_I8;  je 2f
    cmp r14d, TY_I16; je 2f
    cmp r14d, TY_I32; je 2f
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
2:  RV_I 0x13, 5, R32_A1, R32_A0, 0x41F # srai a1, a0, 31
    jmp .Lr32e_ret

.Lr32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lr32e_idx_str
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call r32_is_64; push rax
    mov rdi, r12; call r32_set_loc
    pop rcx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call r32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call r32_load_t2; jmp .Lr32e_ret
.Lr32e_idx_str:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jz 1f
    mov rdi, r12; call r32_set_loc
    mov edi, 1; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_INDEX; call r32_emit_b_trap
1:  call r32_push_a0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    RV_I 0x13, 0, R32_A2, R32_A0, 0
    mov edi, R32_T2; call r32_pop
    mov edi, R32_A1; call r32_pop
    mov rdi, r12; call r32_set_loc
    mov edi, 7; mov esi, R32_A1; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
    RV_R 0x33, 0, 0, R32_T2, R32_T2, R32_A1
    RV_I 0x03, 4, R32_A0, R32_T2, 0
    jmp .Lr32e_ret

.Lr32e_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    cmp eax, TY_SB; je .Lr32e_len_sb
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    mov edi, R32_A0; mov esi, eax; shr esi, 16; call r32_li
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, R32_A0; call r32_load_var
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper; jmp .Lr32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; mov esi, R32_A0; call r32_load_var
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret

.Lr32e_len_sb:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    push rdi; call r32_var_type; pop rdi
    mov esi, R32_A0
    test eax, VMETA_BYREF; jnz 1f
    call r32_lea_var; jmp 2f
1:  call r32_load_var
2:  RV32_LW R32_A0, R32_A0, 8
    RV32_ADDI R32_A1, R32_ZERO, 0
    jmp .Lr32e_ret

.Lr32e_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_SB_APPEND, .Lr32m_sb_append
    CASE ebx, BUILTIN_SB_APPEND_INT, .Lr32m_sb_append
    CASE ebx, BUILTIN_SB_APPEND_BYTE, .Lr32m_sb_append
    CASE ebx, BUILTIN_SB_CLEAR, .Lr32m_sb_clear
    CASE ebx, BUILTIN_SB_TO_STR, .Lr32m_sb_to_str
    CASE ebx, BUILTIN_VEC_LEN, .Lr32m_sb_len
    CASE ebx, BUILTIN_VEC_IS_EMPTY, .Lr32m_sb_len
    CASE ebx, BUILTIN_STR_SLICE, .Lr32m_slice
    CASE ebx, BUILTIN_STR_TRIM, .Lr32m_trim
    CASE ebx, BUILTIN_TO_STRING, .Lr32m_to_str
    SWITCH_END
    mov r14d, HELPER_STR_STARTS
    cmp ebx, BUILTIN_STR_STARTS; je .Lr32m_affix
    mov r14d, HELPER_STR_ENDS
    cmp ebx, BUILTIN_STR_ENDS; je .Lr32m_affix
    cmp ebx, BUILTIN_STR_LEN; jne .Lr32e_unsupported
    call r32_expr_a
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32m_affix:
    call r32_expr_a
    call r32_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call r32_emit_expr
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    mov edi, r14d; call r32_emit_call_helper
    jmp .Lr32e_ret

.Lr32m_sb_append:
    call r32_expr_a; call r32_push_a0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call r32_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    mov edi, r14d; call r32_is_64; test eax, eax; jnz 10f
    mov edi, r14d; call r32_is_unsigned; test eax, eax; jnz 11f
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F
    jmp 10f
11: RV32_ADDI R32_A1, R32_ZERO, 0
10: mov edi, r14d; call r32_is_unsigned
    mov edi, R32_A2; mov esi, eax; call r32_li
    mov edi, HELPER_I64_TO_STR; call r32_emit_call_helper
1:  RV32_ADDI R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    xor esi, esi; cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, R32_A2; call r32_li                  # 1 for a single byte, 0 for text
    mov edi, HELPER_SB_APPEND; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_sb_clear:
    call r32_expr_a
    RV32_SW R32_ZERO, R32_A0, 8
    jmp .Lr32e_ret
.Lr32m_sb_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; jne .Lr32e_unsupported
    call r32_expr_a
    RV32_LW R32_A0, R32_A0, 8
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je 1f
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
1:  RV_I 0x13, 3, R32_A0, R32_A0, 1
    jmp .Lr32e_ret
.Lr32m_sb_to_str:
    call r32_expr_a
    mov edi, HELPER_SB_TO_STR; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_trim:
    call r32_expr_a
    mov edi, HELPER_STR_TRIM; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32m_slice:
    call r32_expr_a; call r32_push_a0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call r32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jz 1f
    mov rdi, r12; call r32_set_loc
    mov edi, 1; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_INDEX; call r32_emit_b_trap
1:  call r32_push_a0
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    mov rdi, r14; call r32_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jz 2f
    mov rdi, r12; call r32_set_loc
    mov edi, 1; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_INDEX; call r32_emit_b_trap
2:  RV32_ADDI R32_A2, R32_A0, 0
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    mov edi, HELPER_STR_SLICE; call r32_emit_call_helper
    mov rdi, r12; call r32_set_loc
    xor edi, edi; mov esi, R32_A0; xor edx, edx; mov ecx, TRAP_INDEX; call r32_emit_b_trap
    jmp .Lr32e_ret

.Lr32m_to_str:
    call r32_expr_a
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; je .Lr32e_ret
    cmp r13d, TY_BOOL; je 1f
    cmp r13d, TY_I64; je 2f
    cmp r13d, TY_I8; jb .Lr32e_unsupported
    cmp r13d, TY_U64; ja .Lr32e_unsupported
2:  mov edi, r13d; call r32_is_unsigned; mov r14d, eax
    mov edi, r13d; call r32_is_64; test eax, eax; jnz 3f
    test r14d, r14d; jnz 4f
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F
    jmp 3f
4:  RV32_ADDI R32_A1, R32_ZERO, 0
3:  mov edi, R32_A2; mov esi, r14d; call r32_li
    mov edi, HELPER_I64_TO_STR; call r32_emit_call_helper
    jmp .Lr32e_ret
1:  lea rdi, [rip + .Lr32_s_true];  mov esi, 4; call r32_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lr32_s_false]; mov esi, 5; call r32_add_rodata; mov r15d, eax
    mov edi, R32_T0; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, R32_T1; mov esi, PATCH_RODATA; mov edx, r15d; call r32_emit_adr
    WORDS
    RV_B 0, R32_A0, R32_ZERO, 12 # beq a0, x0, +12
    RV_I 0x13, 0, R32_A0, R32_T0, 0
    .long 0x0080006F         # jal x0, +8
    RV_I 0x13, 0, R32_A0, R32_T1, 0
    WORDS_END
    jmp .Lr32e_ret

.Lr32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_SB_NEW, .Lr32c_sb_new
    CASE ebx, BUILTIN_PRINT, .Lr32c_print
    CASE ebx, BUILTIN_PRINTLN, .Lr32c_println
    CASE ebx, BUILTIN_PANIC, .Lr32c_panic
    CASE ebx, BUILTIN_ASSERT, .Lr32c_assert
    CASE ebx, BUILTIN_STR_EQ, .Lr32c_str_eq
    CASE ebx, BUILTIN_MEM_READ, .Lr32c_mread64
    CASE ebx, BUILTIN_MEM_WRITE, .Lr32c_mwrite64
    CASE ebx, BUILTIN_MEM_READ8, .Lr32c_mread8
    CASE ebx, BUILTIN_MEM_READ16, .Lr32c_mread16
    CASE ebx, BUILTIN_MEM_READ32, .Lr32c_mread32
    CASE ebx, BUILTIN_MEM_WRITE8, .Lr32c_mwrite8
    CASE ebx, BUILTIN_MEM_WRITE16, .Lr32c_mwrite16
    CASE ebx, BUILTIN_MEM_WRITE32, .Lr32c_mwrite32
    CASE ebx, BUILTIN_OS_NOW_MS, .Lr32c_os_now_ms
    CASE ebx, BUILTIN_OS_SLEEP_MS, .Lr32c_sleep_ms
    CASE ebx, BUILTIN_OS_PID, .Lr32c_os_pid
    CASE ebx, BUILTIN_FS_WRITE_FILE, .Lr32c_fs_write_file
    CASE ebx, BUILTIN_FS_READ_BYTES, .Lr32c_fs_read_bytes
    CASE ebx, BUILTIN_FS_WRITE_BYTES, .Lr32c_fs_write_bytes
    CASE ebx, BUILTIN_FS_WRITE_EXEC, .Lr32c_fs_write_exec
    CASE ebx, BUILTIN_FS_EXISTS, .Lr32c_fs_exists
    CASE ebx, BUILTIN_FS_IS_DIR, .Lr32c_fs_is_dir
    CASE ebx, BUILTIN_FS_IS_FILE, .Lr32c_fs_is_file
    CASE ebx, BUILTIN_FS_FILE_SIZE, .Lr32c_fs_file_size
    CASE ebx, BUILTIN_FS_RMDIR, .Lr32c_fs_rmdir
    CASE ebx, BUILTIN_FS_RENAME, .Lr32c_fs_rename
    CASE ebx, BUILTIN_FS_REMOVE, .Lr32c_fs_remove
    CASE ebx, BUILTIN_FS_MKDIR, .Lr32c_fs_mkdir
    CASE ebx, BUILTIN_OS_CHDIR, .Lr32c_os_chdir
    CASE ebx, BUILTIN_OS_ARGC, .Lr32c_os_argc
    CASE ebx, BUILTIN_OS_ARG_STR, .Lr32c_os_arg_str
    CASE ebx, BUILTIN_OS_EXIT, .Lr32c_os_exit
    CASE ebx, BUILTIN_OS_EXEC, .Lr32c_os_exec
    CASE ebx, BUILTIN_ADDR_OF, .Lr32c_addr_of
    CASE ebx, BUILTIN_FN_PTR, .Lr32c_fn_ptr
    CASE ebx, BUILTIN_ASM, .Lr32c_asm
    SWITCH_END
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lr32e_unsupported

    # User function call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Lr32c_extern_err
    xor r15d, r15d
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jz 1f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_A0; call r32_lea_var
    call r32_push_a0
    pop rax; mov r15d, 1
1:  mov eax, dword ptr [rax + FN_OFF_NODE]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lr32c_arg_loop:
    cmp r13, -1; je .Lr32c_pop_args
    xor ecx, ecx
    cmp r14, -1; je 2f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
2:  cmp ecx, TY_SLICE_BASE; jb .Lr32c_arg_sc
    cmp ecx, TY_ARRAY_BASE; jae .Lr32c_arg_sc
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call r32_var_type; pop rdi; push rax
    movzx edx, al; cmp edx, TY_ARRAY_BASE; jb 3f
    mov esi, R32_A0; call r32_lea_var; call r32_push_a0
    pop rax; mov edi, R32_A0; mov esi, eax; shr esi, 16; call r32_li; call r32_push_a0
    add r15d, 2; jmp .Lr32c_arg_next
3:  push rdi; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    pop rdi; pop rax; inc edi; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    add r15d, 2; jmp .Lr32c_arg_next
.Lr32c_arg_sc:
    mov rdi, r13; call r32_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jnz 30f
    call r32_push_a0
    inc r15d; jmp .Lr32c_arg_next
30: call r32_push_a0
    RV32_ADDI R32_A0, R32_A1, 0
    call r32_push_a0
    add r15d, 2
.Lr32c_arg_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lr32c_arg_loop
.Lr32c_pop_args:
    cmp r15d, 8; ja .Lr32c_many_args
    mov r13d, r15d
4:  test r13d, r13d; jz 5f
    dec r13d; lea edi, [r13d + R32_A0]; call r32_pop; jmp 4b
5:  mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x00000F97; call r32_emit32
    mov edi, 0x000F80E7; call r32_emit32
    mov edi, r14d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    jmp .Lr32e_ret
.Lr32c_many_args:
    # Slots 0..7 -> a0..a7; slots 8..N-1 -> contiguous stack args at 0(sp), 4(sp), ...
    # Allocate stack_bytes below the N*16 temp pushes so source and destination never overlap.
    mov r13d, r15d; sub r13d, 8                 # extra slots
    lea r14d, [r13d * 4 + 15]; and r14d, -16    # r14d = stack_bytes (16B aligned)
    mov edi, R32_T0; mov esi, r14d; neg esi; call r32_li
    RV32_ADD R32_SP, R32_SP, R32_T0             # sp -= stack_bytes
    # Copy extra slots s = 8..N-1 from ((N-1-s)*16 + stack_bytes)(sp) to ((s-8)*4)(sp)
    mov ecx, 8
6:  cmp ecx, r15d; jae 7f
    push rcx
    mov r8d, r15d; dec r8d; sub r8d, ecx; shl r8d, 4
    add r8d, r14d                               # src_off = (N-1-s)*16 + stack_bytes
    cmp r8d, 2048; jae 61f
    mov edi, 0x03; mov esi, 2; mov edx, R32_T0; mov ecx, R32_SP; call r32_i
    jmp 62f
61: mov edi, R32_T1; mov esi, r8d; call r32_li
    RV32_ADD R32_T1, R32_SP, R32_T1
    RV32_LW R32_T0, R32_T1, 0
62: mov rcx, qword ptr [rsp]
    sub ecx, 8; lea r8d, [ecx * 4]              # dst_off = (s-8)*4
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_T0; call r32_s
    pop rcx; inc ecx; jmp 6b
7:  # Load slots 0..7 into a0..a7
    xor ecx, ecx
8:  cmp ecx, 8; jae 9f
    push rcx
    mov r8d, r15d; dec r8d; sub r8d, ecx; shl r8d, 4
    add r8d, r14d
    lea edx, [ecx + R32_A0]
    cmp r8d, 2048; jae 81f
    mov edi, 0x03; mov esi, 2; mov ecx, R32_SP; call r32_i
    jmp 82f
81: push rdx
    mov edi, R32_T1; mov esi, r8d; call r32_li
    RV32_ADD R32_T1, R32_SP, R32_T1
    pop rdx
    mov edi, 0x03; mov esi, 2; mov ecx, R32_T1; xor r8d, r8d; call r32_i
82: pop rcx; inc ecx; jmp 8b
9:  mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x00000F97; call r32_emit32
    mov edi, 0x000F80E7; call r32_emit32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    mov esi, r15d; shl esi, 4; add esi, r14d    # total = N*16 + stack_bytes
    mov edi, R32_T0; call r32_li
    RV32_ADD R32_SP, R32_SP, R32_T0
    jmp .Lr32e_ret

.Lr32c_print:
    xor r14d, r14d; jmp 1f
.Lr32c_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    cmp r15d, TY_STR;  je 2f
    cmp r15d, TY_BOOL; je 3f
    cmp r15d, TY_U64;  je 4f
    cmp r15d, TY_I64;  je 6f
    mov edi, r15d; call r32_is_unsigned; test eax, eax; jnz 40f
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F # srai a1, a0, 31
6:  mov edi, HELPER_PRINT_I64; call r32_emit_call_helper; jmp 5f
40: RV32_ADDI R32_A1, R32_ZERO, 0
4:  mov edi, HELPER_PRINT_U64; call r32_emit_call_helper; jmp 5f
2:  mov edi, HELPER_PRINT_STR; call r32_emit_call_helper; jmp 5f
3:  mov edi, HELPER_PRINT_BOOL; call r32_emit_call_helper
5:  test r14d, r14d; jz .Lr32e_ret
    mov edi, HELPER_PRINT_NL; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_panic:
    call r32_expr_a
    mov edi, HELPER_PANIC; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_assert:
    call r32_expr_a
    mov edi, 1; mov esi, R32_A0; call r32_branch_zero; mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr; jmp 2f
1:  lea rdi, [rip + .Lr32_s_assert]; mov esi, 16; call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
2:  mov edi, HELPER_PANIC; call r32_emit_call_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j; jmp .Lr32e_ret

.Lr32c_sb_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_A0; call r32_lea_var
    # Keep the creating loop's mark beside the pointer in the 24-byte
    # descriptor. Only a buffer born in this iteration can be rewound.
    cmp qword ptr [rip + g_bss_size], 0x10040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x10040
1:  mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    WORDS
    RV32_LW R32_T1, R32_T0, 24
    RV32_SW R32_ZERO, R32_A0, 0
    RV32_SW R32_T1, R32_A0, 4
    RV32_SW R32_ZERO, R32_A0, 8
    RV32_SW R32_ZERO, R32_A0, 16
    WORDS_END
    jmp .Lr32e_ret

.Lr32c_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    mov edi, HELPER_STR_EQ; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_mread64:
    call r32_expr_a
    RV_I 0x03, 2, R32_A1, R32_A0, 4                 # lw a1, 4(a0)
    RV_I 0x03, 2, R32_A0, R32_A0, 0                 # lw a0, 0(a0)
    jmp .Lr32e_ret
.Lr32c_mread8:
    call r32_expr_a
    RV_I 0x03, 4, R32_A0, R32_A0, 0
    jmp .Lr32e_ret
.Lr32c_mread16:
    call r32_expr_a
    RV_I 0x03, 5, R32_A0, R32_A0, 0
    jmp .Lr32e_ret
.Lr32c_mread32:
    call r32_expr_a
    RV_I 0x03, 2, R32_A0, R32_A0, 0
    jmp .Lr32e_ret
.Lr32c_mwrite64:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r15; call r32_emit_expr
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov edi, r15d; call r32_is_64; test eax, eax; jnz 1f
    mov edi, r15d; call r32_is_unsigned; test eax, eax; jnz 2f
    cmp r15d, TY_BOOL; je 2f
    cmp r15d, TY_PTR; je 2f
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F; jmp 1f     # srai a1, a0, 31
2:  RV32_ADDI R32_A1, R32_ZERO, 0
1:  mov edi, R32_T2; call r32_pop
    mov edi, TY_I64; call r32_store_t2; jmp .Lr32e_ret
.Lr32c_mwrite8:
    xor r14d, r14d; jmp 1f
.Lr32c_mwrite16:
    mov r14d, 1; jmp 1f
.Lr32c_mwrite32:
    mov r14d, 2
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    mov edi, R32_T2; call r32_pop
    mov edi, 0x23; mov esi, r14d; mov edx, R32_T2; mov ecx, R32_A0; xor r8d, r8d; call r32_s; jmp .Lr32e_ret

.Lr32c_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_os_argc:
    mov edi, HELPER_OS_ARGC; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_os_arg_str:
    call r32_expr_a
    mov edi, HELPER_OS_ARG; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_sleep_ms:
    call r32_expr_a
    mov edi, HELPER_OS_MISC; call r32_emit_call_helper; jmp .Lr32e_ret
.Lr32c_os_pid:
    mov edi, R32_A7; mov esi, 172; call r32_li    # getpid
    mov edi, 0x00000073; call r32_emit32
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret

.Lr32c_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
    mov edi, HELPER_FS_WRITE_FILE; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lr32c_push_u8buf
    mov edi, R32_A2; call r32_pop
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    RV_I 0x13, 0, R32_A3, 0, 0
    mov edi, HELPER_FS_RAW_IO; call r32_emit_call_helper
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F
    jmp .Lr32e_ret
.Lr32c_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lr32c_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lr32c_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr # a1:a0 = len
    mov edi, R32_A2; call r32_pop                # a2 = cap
    WORDS
    RV32_B 5, R32_A1, R32_ZERO, 12 # bge a1, 0 -> check hi==0
    RV32_ADDI R32_A2, R32_ZERO, 0 # negative -> 0
    RV32_B 0, R32_ZERO, R32_ZERO, 16 # done clamp
    RV32_B 1, R32_A1, R32_ZERO, 12 # hi > 0 -> keep cap
    RV32_B 7, R32_A0, R32_A2, 8 # a0 >=u cap -> keep cap
    RV32_ADDI R32_A2, R32_A0, 0
    WORDS_END
    mov edi, R32_A1; call r32_pop
    mov edi, R32_A0; call r32_pop
    mov edi, R32_A3; mov esi, r15d; call r32_li
    mov edi, HELPER_FS_RAW_IO; call r32_emit_call_helper
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F
    jmp .Lr32e_ret
.Lr32c_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    lea edi, [ebx + 1]; mov esi, R32_A0; call r32_load_var; call r32_push_a0
    pop r12; pop rbx; ret
1:  push rcx; mov edi, ebx; mov esi, R32_A0; call r32_lea_var; call r32_push_a0
    pop rcx; shr ecx, 16; mov edi, R32_A0; mov esi, ecx; call r32_li; call r32_push_a0
    pop r12; pop rbx; ret

.Lr32c_os_exit:
    call r32_expr_a
    RV_I 0x13, 0, R32_A7, 0, 94
    mov edi, 0x00000073; call r32_emit32; jmp .Lr32e_ret

.Lr32c_os_exec:
    call r32_expr_a
    mov edi, HELPER_OS_EXEC; call r32_emit_call_helper
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F
    jmp .Lr32e_ret

.Lr32c_fs_exists:
    call r32_expr_a
    mov edi, HELPER_FS_EXISTS; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_is_dir:
    mov r14d, 4; jmp .Lr32c_fs_stat               # S_IFDIR >> 12
.Lr32c_fs_is_file:
    mov r14d, 8; jmp .Lr32c_fs_stat               # S_IFREG >> 12
.Lr32c_fs_file_size:
    xor r14d, r14d
.Lr32c_fs_stat:
    call r32_expr_a
    test r14d, r14d; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
1:  mov edi, R32_T1; mov esi, r14d; call r32_li
    mov edi, HELPER_FS_STAT_OP; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call r32_emit_expr; call r32_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call r32_emit_expr
    RV_I 0x13, 0, R32_A3, R32_A0, 0
    mov edi, R32_A0; call r32_pop
    mov edi, R32_A4; xor esi, esi; call r32_li
    mov r14d, 276; mov r15d, -100; jmp .Lr32c_fs_path # renameat2, AT_FDCWD
.Lr32c_fs_remove:
    mov r14d, 35; xor r15d, r15d; jmp .Lr32c_fs_one # unlinkat
.Lr32c_fs_rmdir:
    mov r14d, 35; mov r15d, 512; jmp .Lr32c_fs_one  # unlinkat, AT_REMOVEDIR
.Lr32c_fs_mkdir:
    mov r14d, 34; mov r15d, 0755; jmp .Lr32c_fs_one # mkdirat
.Lr32c_os_chdir:
    mov r14d, 49; xor r15d, r15d
.Lr32c_fs_one:
    call r32_expr_a
.Lr32c_fs_path:
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, R32_T0; call r32_lea_var
    mov edi, R32_A2; movsxd rsi, r15d; call r32_li
    mov edi, R32_A7; mov esi, r14d; call r32_li
    mov edi, HELPER_FS_PATH_OP; call r32_emit_call_helper; jmp .Lr32e_ret

.Lr32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX; je .Lr32c_ao_index
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_FIELD; je .Lr32c_ao_field
    # A borrowed aggregate or slice already holds the caller's pointer.
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    call r32_var_type
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, R32_A0
    test eax, VMETA_BYREF; jnz 2f
    cmp al, TY_SLICE_BASE; jb 1f
    cmp al, TY_ARRAY_BASE; jb 2f
1:  call r32_lea_var
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
2:  call r32_load_var
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
.Lr32c_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call r32_emit_expr
    mov edi, R32_T0; mov esi, dword ptr [r13 + NODE_OFF_EXTRA]; call r32_li
    RV32_ADD R32_A0, R32_A0, R32_T0
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
.Lr32c_ao_index:
    # Evaluate the index once. Like x86-64, addrOf forms a raw pointer
    # without loading the element, so a one-past address is valid.
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call r32_emit_expr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, dword ptr [r13 + NODE_OFF_AUX]
    cmp esi, TY_STR; je 1f
    xor edx, edx; xor ecx, ecx
    call r32_emit_elem_addr
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
1:  mov esi, R32_T2; call r32_load_var
    RV32_ADD R32_A0, R32_T2, R32_A0
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret
.Lr32c_fn_ptr:
    mov edi, R32_A0; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; call r32_emit_adr
    RV32_ADDI R32_A1, R32_ZERO, 0; jmp .Lr32e_ret

.Lr32c_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Lr32a_loop:
    cmp rbx, r15; jae .Lr32e_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lr32a_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Lr32a_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]; mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_r32_tab]
8:  mov rdx, qword ptr [r13]; test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr; test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call r32_emit32; jmp .Lr32a_loop
9:  add rsp, 16
    mov edi, TEXT_ERR_ASM_RISCV32; call text_err
    inc qword ptr [rip + g_err_count]; jmp .Lr32e_ret

.Lr32c_extern_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Lr32_ext_code]
    lea rdx, [rip + .Lr32_ext_title]
    lea rcx, [rip + .Lr32_ext_cause]
    lea r8,  [rip + .Lr32_ext_help]
    call diag_report
    jmp .Lr32e_ret
.Lr32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lr32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

r32_emit_strings:
    # StringBuilder stores a buffer, byte count and capacity. Reuse it on
    # clear and grow geometrically. The trailing NUL occupies one byte.
    bt rbx, HELPER_SB_APPEND; jnc .Lr32h_str_snapshot
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    WORDS
    RV32_ADDI R32_SP, R32_SP, -48
    RV32_SW R32_RA, R32_SP, 40
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 8
    RV32_B 0, R32_A2, R32_ZERO, 20 # append(str)
    RV32_SB R32_A1, R32_SP, 32 # appendByte(u8)
    RV32_ADDI R32_A1, R32_SP, 32
    RV32_SW R32_A1, R32_SP, 8
    RV32_B 0, R32_ZERO, R32_ZERO, 20
    RV32_ADDI R32_A0, R32_A1, 0
    WORDS_END
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    WORDS
    RV32_ADDI R32_A2, R32_A0, 0
    RV32_SW R32_A2, R32_SP, 16
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_ADD R32_T2, R32_T1, R32_A2
    RV32_B 7, R32_T2, R32_T1, 8
    .long 0x00100073
    RV32_ADDI R32_T2, R32_T2, 1
    RV32_B 4, R32_ZERO, R32_T2, 8
    .long 0x00100073         # length overflow
    RV32_LW R32_T3, R32_T0, 16
    WORDS_END
    mov edi, 7; mov esi, R32_T3; mov edx, R32_T2; call r32_emit_b_long; push rax
    WORDS
    RV32_ADD R32_A0, R32_T3, R32_T3
    RV32_B 5, R32_A0, R32_ZERO, 8
    RV32_ADDI R32_A0, R32_T2, 0 # doubling exceeds a signed word
    RV32_B 1, R32_A0, R32_ZERO, 8
    RV32_ADDI R32_A0, R32_ZERO, 64
    RV32_B 7, R32_A0, R32_T2, 8
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_SW R32_A0, R32_SP, 24
    RV32_LW R32_A1, R32_SP, 0
    WORDS_END
    mov edi, HELPER_VEC_GROW; call r32_emit_call_helper
    WORDS
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_LW R32_T2, R32_T0, 0
    RV32_LW R32_T3, R32_SP, 24
    RV32_SW R32_T3, R32_T0, 16
    RV32_SW R32_A0, R32_T0, 0
    RV32_COPY R32_A0, R32_T2, R32_T1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV32_LW R32_T1, R32_T0, 8
    RV32_LW R32_T2, R32_T0, 0
    RV32_ADD R32_T2, R32_T2, R32_T1
    RV32_LW R32_A1, R32_SP, 8
    RV32_LW R32_A2, R32_SP, 16
    RV32_ADD R32_T1, R32_T1, R32_A2
    RV32_SW R32_T1, R32_T0, 8
    RV32_COPY R32_T2, R32_A1, R32_A2
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 40
    RV32_ADDI R32_SP, R32_SP, 48
    .long 0x00008067
    WORDS_END

    # Snapshots, slices and trims share the same length-delimited copy.
.Lr32h_str_snapshot:
    mov r13d, -1
    bt rbx, HELPER_SB_TO_STR; jnc .Lr32h_str_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    RV32_LW R32_A1, R32_A0, 8
    RV32_LW R32_A0, R32_A0, 0
    call r32_emit_j_ph; mov r13, rax
.Lr32h_str_slice:
    mov r14d, -1
    bt rbx, HELPER_STR_SLICE; jnc .Lr32h_str_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    # Require 0 <= start <= end and stop at the first NUL. A null
    # result causes an index trap at the caller's source location.
    WORDS
    RV32_B 6, R32_A2, R32_A1, 36
    RV32_ADDI R32_T0, R32_A0, 0
    RV32_ADDI R32_T1, R32_ZERO, 0
    RV32_B 0, R32_T1, R32_A2, 32
    RV32_LBU R32_T2, R32_T0, 0
    RV32_B 0, R32_T2, R32_ZERO, 16
    RV32_ADDI R32_T0, R32_T0, 1
    RV32_ADDI R32_T1, R32_T1, 1
    RV32_B 0, R32_ZERO, R32_ZERO, -20
    RV32_ADDI R32_A0, R32_ZERO, 0
    .long 0x00008067
    RV32_ADD R32_A0, R32_A0, R32_A1
    RV32_SUB R32_A1, R32_A2, R32_A1
    WORDS_END
    call r32_emit_j_ph; mov r14, rax
.Lr32h_str_trim:
    bt rbx, HELPER_STR_TRIM; jnc .Lr32h_str_copy
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    # Track the first byte and the byte after the last non-whitespace byte.
    WORDS
    RV32_ADDI R32_T0, R32_A0, 0
    RV32_ADDI R32_A1, R32_A0, 0
    RV32_LBU R32_T1, R32_T0, 0
    RV32_B 0, R32_T1, R32_ZERO, 64
    RV32_ADDI R32_T2, R32_ZERO, 32
    RV32_B 0, R32_T1, R32_T2, 36
    RV32_ADDI R32_T2, R32_ZERO, 9
    RV32_B 0, R32_T1, R32_T2, 28
    RV32_ADDI R32_T2, R32_ZERO, 10
    RV32_B 0, R32_T1, R32_T2, 20
    RV32_ADDI R32_T2, R32_ZERO, 13
    RV32_B 0, R32_T1, R32_T2, 12
    RV32_ADDI R32_A1, R32_T0, 1
    RV32_B 0, R32_ZERO, R32_ZERO, 16
    RV32_B 1, R32_T0, R32_A0, 12
    RV32_ADDI R32_A0, R32_A0, 1
    RV32_ADDI R32_A1, R32_A0, 0
    RV32_ADDI R32_T0, R32_T0, 1
    RV32_B 0, R32_ZERO, R32_ZERO, -64
    RV32_SUB R32_A1, R32_A1, R32_A0
    WORDS_END
.Lr32h_str_copy:
    cmp r13d, -1; jne 1f
    cmp r14d, -1; jne 2f
    bt rbx, HELPER_STR_TRIM; jnc .Lr32h_str_done
    jmp 3f
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    cmp r14d, -1; je 3f
2:  mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
3:
    WORDS
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 24
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 8
    RV32_ADDI R32_A0, R32_A1, 1
    WORDS_END
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    WORDS
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_SP, 8
    RV32_ADDI R32_T2, R32_A0, 0
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 24
    RV32_ADDI R32_SP, R32_SP, 32
    .long 0x00008067
    WORDS_END
.Lr32h_str_done:

    # Concat saves both inputs and byte lengths before requesting storage.
    bt rbx, HELPER_STR_CONCAT; jnc .Lr32h_itoa
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    WORDS
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 28
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 4
    WORDS_END
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    RV32_SW R32_A0, R32_SP, 8
    RV32_LW R32_A0, R32_SP, 4
    mov edi, HELPER_STR_LEN; call r32_emit_call_helper
    WORDS
    RV32_SW R32_A0, R32_SP, 12
    RV32_LW R32_T0, R32_SP, 8
    RV32_ADD R32_A0, R32_A0, R32_T0
    RV32_B 7, R32_A0, R32_T0, 8
    .long 0x00100073
    RV32_ADDI R32_A0, R32_A0, 1
    RV32_B 4, R32_ZERO, R32_A0, 8
    .long 0x00100073
    WORDS_END
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    WORDS
    RV32_ADDI R32_T2, R32_A0, 0
    RV32_LW R32_T0, R32_SP, 0
    RV32_LW R32_T1, R32_SP, 8
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_LW R32_T0, R32_SP, 4
    RV32_LW R32_T1, R32_SP, 12
    RV32_COPY R32_T2, R32_T0, R32_T1
    RV32_SB R32_ZERO, R32_T2, 0
    RV32_LW R32_RA, R32_SP, 28
    RV32_ADDI R32_SP, R32_SP, 32
    .long 0x00008067
    WORDS_END

    # a1:a0 is the 64-bit integer, a2 selects unsigned conversion. Format directly
    # into a 24-byte allocation backwards, including i64.MIN and u64.MAX.
.Lr32h_itoa:
    bt rbx, HELPER_I64_TO_STR; jnc .Lr32h_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    WORDS
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 28
    RV32_SW R32_S1, R32_SP, 24
    RV32_SW R32_S2, R32_SP, 20
    RV32_SW R32_A0, R32_SP, 0
    RV32_SW R32_A1, R32_SP, 4
    RV32_SW R32_A2, R32_SP, 8
    RV32_ADDI R32_A0, R32_ZERO, 24
    WORDS_END
    mov edi, HELPER_STR_ALLOC; call r32_emit_call_helper
    WORDS
    RV32_ADDI R32_S1, R32_A0, 23 # s1 = cursor at end
    RV32_SB R32_ZERO, R32_S1, 0
    RV32_LW R32_A0, R32_SP, 0
    RV32_LW R32_A1, R32_SP, 4
    RV32_LW R32_T0, R32_SP, 8 # unsigned?
    RV32_ADDI R32_S2, R32_ZERO, 0 # s2 = is_neg
    RV32_B 1, R32_T0, R32_ZERO, 32 # unsigned -> skip neg
    RV32_B 5, R32_A1, R32_ZERO, 28 # >= 0 -> skip neg
    RV32_ADDI R32_S2, R32_ZERO, 1
    RV32_SUB R32_T1, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T2, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T2
    RV32_ADDI R32_A0, R32_T1, 0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV32_ADDI R32_A2, R32_ZERO, 10
    RV32_ADDI R32_A3, R32_ZERO, 0
    RV32_ADDI R32_A4, R32_ZERO, 1 # unsigned quot in a1:a0, rem in a3:a2
    WORDS_END
    mov edi, R32_HELPER_DIVMOD64; call r32_emit_call_helper
    WORDS
    RV32_ADDI R32_A2, R32_A2, 48
    RV32_ADDI R32_S1, R32_S1, -1
    RV32_SB R32_A2, R32_S1, 0
    RV_R 0x33, 6, 0, R32_T0, R32_A0, R32_A1
    WORDS_END
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero
    mov edi, eax; mov esi, r13d; call r32_patch_j
    WORDS
    RV32_B 0, R32_S2, R32_ZERO, 16
    RV32_ADDI R32_T0, R32_ZERO, 45
    RV32_ADDI R32_S1, R32_S1, -1
    RV32_SB R32_T0, R32_S1, 0
    RV32_ADDI R32_A0, R32_S1, 0
    RV32_LW R32_S2, R32_SP, 20
    RV32_LW R32_S1, R32_SP, 24
    RV32_LW R32_RA, R32_SP, 28
    RV32_ADDI R32_SP, R32_SP, 32
    .long 0x00008067
    WORDS_END

.Lr32h_scope:
    # The mark saves the allocation cursor, remaining bytes, slab head and
    # previous mark. Preserve a0 and a1 in case this runs at a function return.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .Lr32h_no_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    RV32_ADDI R32_T6, R32_A0, 0
    RV32_ADDI R32_T5, R32_A1, 0
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    WORDS
    RV32_LW R32_T1, R32_SP, 16
    RV32_LW R32_T2, R32_T0, 16
    RV32_B 0, R32_T2, R32_T1, 28
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_LW R32_A1, R32_T2, 8
    RV32_LW R32_T2, R32_T2, 0
    RV32_ADDI R32_A7, R32_ZERO, 215 # munmap
    .long 0x00000073
    RV32_B 0, R32_ZERO, R32_ZERO, -24
    RV32_SW R32_T1, R32_T0, 16
    RV32_LW R32_T2, R32_SP, 0
    RV32_SW R32_T2, R32_T0, 0
    RV32_LW R32_T2, R32_SP, 8
    RV32_SW R32_T2, R32_T0, 8
    RV32_LW R32_T2, R32_SP, 24
    RV32_SW R32_T2, R32_T0, 24
    RV32_ADDI R32_SP, R32_SP, 32
    RV32_ADDI R32_A0, R32_T6, 0
    RV32_ADDI R32_A1, R32_T5, 0
    .long 0x00008067
    WORDS_END
.Lr32h_no_scope:

    # HELPER_STR_ALLOC(a0=size): use the original BSS slab, then map fresh
    # storage. Returned strings can outlive the function that created them.
.Lr32h_salloc:
    bt rbx, HELPER_STR_ALLOC; jnc .Lr32h_str_return
    cmp qword ptr [rip + g_bss_size], 0x60000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    # Buffers owned by another scope must survive rewinds.
    # Route their capacity growth through a second, persistent cursor.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 1f
    bt rbx, HELPER_SB_APPEND; jnc 1f
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    WORDS
    RV32_LW R32_T1, R32_T0, 24
    RV32_B 0, R32_T1, R32_ZERO, 16
    RV32_LW R32_T2, R32_A1, 4
    RV32_B 0, R32_T2, R32_T1, 8
    RV32_ADDI R32_T0, R32_T0, 32
    WORDS_END
    call r32_emit_j_ph; push rax
    jmp 3f
1:  push -1
3:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    pop rdi; cmp rdi, -1; je 4f
    mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
4:  # Guard the signed byte count before adding alignment and slab metadata.
    mov edi, R32_T4; mov esi, 0x7fffffe8; call r32_li
    WORDS
    RV32_B 7, R32_T4, R32_A0, 8
    .long 0x00100073
    RV32_ADDI R32_T1, R32_A0, 7
    RV_I 0x13, 7, R32_T1, R32_T1, -8
    RV32_LW R32_T2, R32_T0, 0 # next byte
    RV32_LW R32_T3, R32_T0, 8 # remaining bytes
    WORDS_END
    mov edi, 1; mov esi, R32_T2; call r32_branch_zero; push rax
    RV_I 0x13, 7, R32_T4, R32_T0, 32
    mov edi, 1; mov esi, R32_T4; call r32_branch_zero; push rax
    RV32_ADDI R32_T2, R32_T0, 64
    mov edi, R32_T3; mov esi, 0x4ffc0; call r32_li
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, 7; mov esi, R32_T3; mov edx, R32_T1; call r32_emit_b_long; push rax
    # mmap2(NULL, max(aligned_size, 64 KiB), READ|WRITE, PRIVATE|ANON, -1, 0)
    mov edi, R32_T3; mov esi, 65536; call r32_li
    WORDS
    RV32_B 7, R32_T3, R32_T1, 8
    RV32_ADDI R32_T3, R32_T1, 0
    RV32_ADDI R32_A0, R32_ZERO, 0
    RV32_ADDI R32_A1, R32_T3, 16 # previous slab and mapping size
    RV32_ADDI R32_A2, R32_ZERO, 3
    RV32_ADDI R32_A3, R32_ZERO, 34
    RV32_ADDI R32_A4, R32_ZERO, -1
    RV32_ADDI R32_A5, R32_ZERO, 0
    RV32_ADDI R32_A7, R32_ZERO, 222
    .long 0x00000073
    WORDS_END
    # RV32 mappings may use bit 31. Only the Linux errno range is invalid.
    mov edi, R32_T4; mov esi, -4095; call r32_li
    WORDS
    RV32_B 0, R32_A0, R32_ZERO, 8
    RV32_B 6, R32_A0, R32_T4, 8
    .long 0x00100073         # allocation failed
    RV32_LW R32_T4, R32_T0, 16
    RV32_SW R32_T4, R32_A0, 0
    RV32_SW R32_A1, R32_A0, 8
    RV32_SW R32_A0, R32_T0, 16
    RV32_ADDI R32_T2, R32_A0, 16
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV32_ADDI R32_A0, R32_T2, 0
    RV32_ADD R32_T2, R32_T2, R32_T1
    RV32_SUB R32_T3, R32_T3, R32_T1
    RV32_SW R32_T2, R32_T0, 0
    RV32_SW R32_T3, R32_T0, 8
    .long 0x00008067
    WORDS_END

.Lr32h_str_return:
    ret

