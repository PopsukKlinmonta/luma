# compiler/backend/riscv/modules/expr.inc — Binary ops & expression emitters
# --- Binary Operations (RV64IMFD with overflow/div0/shift checks) ---
# rv_emit_binop(edi=op_tok, esi=operand_type): a0 = a0 <op> a1
rv_emit_binop:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    cmp r12d, TY_F64; je .Lrvb_f64
    cmp r12d, TY_F32; je .Lrvb_f32
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .Lrvb_add
    CASE ebx, TOK_MINUS, .Lrvb_sub
    CASE ebx, TOK_STAR, .Lrvb_mul
    CASE ebx, TOK_SLASH, .Lrvb_div
    CASE ebx, TOK_PERCENT, .Lrvb_rem
    CASE ebx, TOK_AMP, .Lrvb_and
    CASE ebx, TOK_PIPE, .Lrvb_or
    CASE ebx, TOK_CARET, .Lrvb_xor
    CASE ebx, TOK_SHL, .Lrvb_shl
    CASE ebx, TOK_SHR, .Lrvb_shr
    CASE ebx, TOK_EQ, .Lrvb_eq
    CASE ebx, TOK_NEQ, .Lrvb_neq
    CASE ebx, TOK_LT, .Lrvb_lt
    CASE ebx, TOK_LE, .Lrvb_le
    CASE ebx, TOK_GT, .Lrvb_gt
    CASE ebx, TOK_GE, .Lrvb_ge
    CASE ebx, TOK_PLUS_WRAP, .Lrvb_addw
    CASE ebx, TOK_MINUS_WRAP, .Lrvb_subw
    CASE ebx, TOK_STAR_WRAP, .Lrvb_mulw
    CASE ebx, TOK_PLUS_SAT, .Lrvb_adds
    CASE ebx, TOK_MINUS_SAT, .Lrvb_subs
    CASE ebx, TOK_STAR_SAT, .Lrvb_muls
    SWITCH_END
    jmp .Lrvb_ret

.Lrvb_addw:
    RV_R 0x33, 0, 0, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_subw:
    RV_R 0x33, 0, 0x20, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_mulw:
    RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret

.Lrvb_adds:
    cmp r12d, TY_U64; jne 1f
    WORDS
    RV_R 0x33, 0, 0, RV_T2, RV_A0, RV_A1
    RV_B 7, RV_T2, RV_A0, 8  # bgeu t2, a0, +8
    RV_I 0x13, 0, RV_T2, 0, -1
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    WORDS_END
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    WORDS
    RV_R 0x33, 0, 0, RV_T2, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T0, RV_A0, RV_T2
    RV_R 0x33, 4, 0, RV_T1, RV_A1, RV_T2
    RV_R 0x33, 7, 0, RV_T0, RV_T0, RV_T1
    WORDS_END
    mov edi, 5; mov esi, RV_T0; call rv_branch_zero; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    RV_I 0x13, 5, RV_T0, RV_A1, 0x43F # srai t0, a1, 63
    RV_R 0x33, 4, 0, RV_T2, RV_T2, RV_T0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrvb_ret
2:  RV_R 0x33, 0, 0, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_subs:
    cmp r12d, TY_U64; jne 1f
    WORDS
    RV_R 0x33, 0, 0x20, RV_T2, RV_A0, RV_A1
    RV_B 7, RV_A0, RV_A1, 8  # bgeu a0, a1, +8
    RV_I 0x13, 0, RV_T2, 0, 0
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    WORDS_END
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    WORDS
    RV_R 0x33, 0, 0x20, RV_T2, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T0, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T1, RV_A0, RV_T2
    RV_R 0x33, 7, 0, RV_T0, RV_T0, RV_T1
    WORDS_END
    mov edi, 5; mov esi, RV_T0; call rv_branch_zero; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    WORDS
    RV_I 0x13, 5, RV_T0, RV_A1, 0x43F
    RV_I 0x13, 4, RV_T0, RV_T0, -1
    RV_R 0x33, 4, 0, RV_T2, RV_T2, RV_T0
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrvb_ret
2:  RV_R 0x33, 0, 0x20, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_muls:
    cmp r12d, TY_U64; jne 1f
    WORDS
    RV_R 0x33, 3, 1, RV_T0, RV_A0, RV_A1 # mulhu
    RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    RV_B 0, RV_T0, RV_ZERO, 8 # beq t0, 0, +8
    RV_I 0x13, 0, RV_A0, 0, -1
    WORDS_END
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    WORDS
    RV_R 0x33, 4, 0, RV_T2, RV_A0, RV_A1
    RV_R 0x33, 1, 1, RV_T0, RV_A0, RV_A1 # mulh
    RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    RV_I 0x13, 5, RV_T1, RV_A0, 0x43F
    WORDS_END
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # beq t0, t1, ok
    mov edi, RV_A0; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    RV_I 0x13, 5, RV_T2, RV_T2, 0x43F
    RV_R 0x33, 4, 0, RV_A0, RV_A0, RV_T2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvb_ret
2:  RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    cmp r12d, TY_U32; jne 3f
    # Check the upper word before a signed clamp can misinterpret bit 63.
    WORDS
    RV_I 0x13, 5, RV_T0, RV_A0, 32 # srli t0, a0, 32
    RV_B 0, RV_T0, RV_ZERO, 12 # beq t0, zero, +12
    RV_I 0x13, 0, RV_A0, 0, -1 # li a0, -1
    RV_I 0x13, 5, RV_A0, RV_A0, 32 # srli a0, a0, 32
    WORDS_END
    jmp .Lrvb_ret
3:  mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_addu64
    cmp r12d, TY_I64; jne 1f
    # Signed 64-bit add overflow: t2 = a0+a1; ((a0^t2)&(a1^t2)) < 0 -> trap
    WORDS
    RV_R 0x33, 0, 0, RV_T2, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T0, RV_A0, RV_T2
    RV_R 0x33, 4, 0, RV_T1, RV_A1, RV_T2
    RV_R 0x33, 7, 0, RV_T0, RV_T0, RV_T1
    WORDS_END
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrvb_ret
.Lrvb_addu64:
    RV_R 0x33, 0, 0, RV_T2, RV_A0, RV_A1
    mov edi, 6; mov esi, RV_T2; mov edx, RV_A0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrvb_ret
1:  RV_R 0x33, 0, 0, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_subu64
    cmp r12d, TY_I64; jne 1f
    WORDS
    RV_R 0x33, 0, 0x20, RV_T2, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T0, RV_A0, RV_A1
    RV_R 0x33, 4, 0, RV_T1, RV_A0, RV_T2
    RV_R 0x33, 7, 0, RV_T0, RV_T0, RV_T1
    WORDS_END
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrvb_ret
.Lrvb_subu64:
    mov edi, 6; mov esi, RV_A0; mov edx, RV_A1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    RV_R 0x33, 0, 0x20, RV_A0, RV_A0, RV_A1
    jmp .Lrvb_ret
1:  RV_R 0x33, 0, 0x20, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_mulu64
    cmp r12d, TY_I64; jne 1f
    WORDS
    RV_R 0x33, 1, 1, RV_T0, RV_A0, RV_A1 # mulh
    RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1 # mul
    RV_I 0x13, 5, RV_T1, RV_A0, 0x43F # srai t1, a0, 63
    WORDS_END
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
.Lrvb_mulu64:
    RV_R 0x33, 3, 1, RV_T0, RV_A0, RV_A1 # mulhu
    RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
1:  RV_R 0x33, 0, 1, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_div:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz .Lrvb_divu
    # Signed MIN / -1 overflow check
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + r12 * 8]
    mov edi, RV_T0; call rv_li
    RV_B 1, RV_A0, RV_T0, 16 # bne a0, MIN, +16
    mov edi, RV_T1; mov rsi, -1; call rv_li                                       # +4 (1 insn)
    mov edi, 0; mov esi, RV_A1; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap # +8 (2 insns)
1:  RV_R 0x33, 4, 1, RV_A0, RV_A0, RV_A1 # div
    jmp .Lrvb_ret
.Lrvb_divu:
    RV_R 0x33, 5, 1, RV_A0, RV_A0, RV_A1 # divu
    jmp .Lrvb_ret

.Lrvb_rem:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    RV_R 0x33, 6, 1, RV_A0, RV_A0, RV_A1 # rem
    jmp .Lrvb_ret
1:  RV_R 0x33, 7, 1, RV_A0, RV_A0, RV_A1 # remu
    jmp .Lrvb_ret

.Lrvb_and:
    RV_R 0x33, 7, 0, RV_A0, RV_A0, RV_A1
    jmp .Lrvb_ret
.Lrvb_or:
    RV_R 0x33, 6, 0, RV_A0, RV_A0, RV_A1
    jmp .Lrvb_ret
.Lrvb_xor:
    RV_R 0x33, 4, 0, RV_A0, RV_A0, RV_A1
    jmp .Lrvb_ret

.Lrvb_shl:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    RV_R 0x33, 1, 0, RV_A0, RV_A0, RV_A1
    mov edi, r12d; call rv_emit_wrap
    jmp .Lrvb_ret

.Lrvb_shr:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    RV_R 0x33, 5, 0x20, RV_A0, RV_A0, RV_A1 # sra
    jmp .Lrvb_ret
1:  RV_R 0x33, 5, 0, RV_A0, RV_A0, RV_A1 # srl
    jmp .Lrvb_ret

.Lrvb_eq:
    RV_R 0x33, 4, 0, RV_A0, RV_A0, RV_A1 # xor
    RV_I 0x13, 3, RV_A0, RV_A0, 1 # sltiu a0, a0, 1
    jmp .Lrvb_ret
.Lrvb_neq:
    RV_R 0x33, 4, 0, RV_A0, RV_A0, RV_A1
    RV_R 0x33, 3, 0, RV_A0, RV_ZERO, RV_A0 # sltu a0, x0, a0
    jmp .Lrvb_ret
.Lrvb_lt:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    jmp .Lrvb_ret
.Lrvb_gt:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A1; mov r9d, RV_A0; call rv_r
    jmp .Lrvb_ret
.Lrvb_le:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A1; mov r9d, RV_A0; call rv_r
    RV_I 0x13, 4, RV_A0, RV_A0, 1 # xori 1
    jmp .Lrvb_ret
.Lrvb_ge:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    RV_I 0x13, 4, RV_A0, RV_A0, 1
    jmp .Lrvb_ret

# RV64FD Floating-Point Binary Ops
.Lrvb_f64:
    # fmv.d.x fa0(10), a0(10); fmv.d.x fa1(11), a1(11)
    RV_R 0x53, 0, 0x79, 10, RV_A0, 0
    RV_R 0x53, 0, 0x79, 11, RV_A1, 0
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, 1f
    CASE ebx, TOK_MINUS, 2f
    CASE ebx, TOK_STAR, 3f
    CASE ebx, TOK_SLASH, 4f
    CASE ebx, TOK_EQ, 5f
    CASE ebx, TOK_NEQ, 6f
    CASE ebx, TOK_LT, 7f
    CASE ebx, TOK_LE, 8f
    CASE ebx, TOK_GT, 9f
    SWITCH_END
    # >= : fle.d a0, fa1, fa0
    RV_R 0x53, 0, 0x51, RV_A0, 11, 10
    jmp .Lrvb_ret
1:  mov edx, 0x01; jmp 10f
2:  mov edx, 0x05; jmp 10f
3:  mov edx, 0x09; jmp 10f
4:  mov edx, 0x0D
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    RV_R 0x53, 0, 0x71, RV_A0, 10, 0
    jmp .Lrvb_ret
5:  RV_R 0x53, 2, 0x51, RV_A0, 10, 11
    jmp .Lrvb_ret
6:  RV_R 0x53, 2, 0x51, RV_A0, 10, 11
    RV_I 0x13, 4, RV_A0, RV_A0, 1
    jmp .Lrvb_ret
7:  RV_R 0x53, 1, 0x51, RV_A0, 10, 11
    jmp .Lrvb_ret
8:  RV_R 0x53, 0, 0x51, RV_A0, 10, 11
    jmp .Lrvb_ret
9:  RV_R 0x53, 1, 0x51, RV_A0, 11, 10
    jmp .Lrvb_ret

.Lrvb_f32:
    RV_R 0x53, 0, 0x78, 10, RV_A0, 0
    RV_R 0x53, 0, 0x78, 11, RV_A1, 0
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, 1f
    CASE ebx, TOK_MINUS, 2f
    CASE ebx, TOK_STAR, 3f
    CASE ebx, TOK_SLASH, 4f
    CASE ebx, TOK_EQ, 5f
    CASE ebx, TOK_NEQ, 6f
    CASE ebx, TOK_LT, 7f
    CASE ebx, TOK_LE, 8f
    CASE ebx, TOK_GT, 9f
    SWITCH_END
    RV_R 0x53, 0, 0x50, RV_A0, 11, 10
    jmp .Lrvb_ret
1:  mov edx, 0x00; jmp 10f
2:  mov edx, 0x04; jmp 10f
3:  mov edx, 0x08; jmp 10f
4:  mov edx, 0x0C
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    RV_R 0x53, 0, 0x70, RV_A0, 10, 0
    jmp .Lrvb_ret
5:  RV_R 0x53, 2, 0x50, RV_A0, 10, 11
    jmp .Lrvb_ret
6:  RV_R 0x53, 2, 0x50, RV_A0, 10, 11
    RV_I 0x13, 4, RV_A0, RV_A0, 1
    jmp .Lrvb_ret
7:  RV_R 0x53, 1, 0x50, RV_A0, 10, 11
    jmp .Lrvb_ret
8:  RV_R 0x53, 0, 0x50, RV_A0, 10, 11
    jmp .Lrvb_ret
9:  RV_R 0x53, 1, 0x50, RV_A0, 11, 10

.Lrvb_ret:
    pop r12; pop rbx
    ret

# --- Expressions (result in a0) ---
# Local collections live in the frame. Borrowed parameters hold an address.
rv_emit_vec_addr:
    push rdi; call rv_var_type; pop rdi
    mov esi, RV_A0
    test eax, VMETA_BYREF; jnz rv_load_var
    jmp rv_lea_var

rv_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lrve_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    SWITCH_SMALL eax
    CASE eax, NODE_INT, .Lrve_int
    CASE eax, NODE_FLOAT, .Lrve_int
    CASE eax, NODE_BOOL, .Lrve_int
    CASE eax, NODE_STR, .Lrve_str
    CASE eax, NODE_IDENT, .Lrve_ident
    CASE eax, NODE_ENUM_VAL, .Lrve_enum_val
    CASE eax, NODE_STRUCT_LIT, .Lrve_struct_lit
    CASE eax, NODE_FIELD, .Lrve_field
    CASE eax, NODE_NULL, .Lrve_null
    CASE eax, NODE_OPT_WRAP, .Lrve_opt_wrap
    CASE eax, NODE_OPT_UNWRAP, .Lrve_opt_unwrap
    CASE eax, NODE_COALESCE, .Lrve_coalesce
    CASE eax, NODE_RES_OK, .Lrve_res_ctor
    CASE eax, NODE_RES_ERR, .Lrve_res_ctor
    CASE eax, NODE_TRY_OP, .Lrve_try_op
    CASE eax, NODE_UNARY, .Lrve_unary
    CASE eax, NODE_BINARY, .Lrve_binary
    CASE eax, NODE_CAST, .Lrve_cast
    CASE eax, NODE_INDEX, .Lrve_index
    CASE eax, NODE_LEN, .Lrve_len
    CASE eax, NODE_METHOD, .Lrve_method
    CASE eax, NODE_CALL, .Lrve_call
    SWITCH_END
    jmp .Lrve_unsupported

.Lrve_int:
    mov edi, RV_A0; mov rsi, qword ptr [r12 + NODE_OFF_A]; call rv_li
    jmp .Lrve_ret

.Lrve_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    jmp .Lrve_ret

.Lrve_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    jmp .Lrve_ret

.Lrve_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, RV_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    jmp .Lrve_ret
1:  mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, RV_A0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    RV_S 0x23, 3, RV_T2, RV_A0, 0
    mov r14, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
2:  cmp r14, -1; je 3f
    mov rdi, r14; call rv_emit_expr
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    lea r8d, [r15d * 8 + 8]
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; call rv_s
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret

.Lrve_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 3f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call rv_emit_expr
    mov ebx, dword ptr [r15 + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size; test eax, eax; jnz 2f
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, RV_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
    RV_R 0x33, 0, 0, RV_T2, RV_T2, RV_T0
    mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 10f; mov edi, TY_I64
10: call rv_store_t2
    jmp 20f
2:  RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov edi, RV_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
    RV_R 0x33, 0, 0, RV_A2, RV_A2, RV_T0
    mov edi, ebx; call ty_exact_size; mov edi, eax; call rv_emit_agg_copy_bytes
20: movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp 1b
3:  mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret

.Lrve_field:
    call rv_expr_a
    mov edi, RV_T0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    RV_R 0x33, 0, 0, RV_T2, RV_A0, RV_T0
    mov ebx, dword ptr [r12 + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrve_ret
1:  mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I64
2:  call rv_load_t2
    jmp .Lrve_ret

.Lrve_null:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    RV_S 0x23, 3, RV_A0, RV_ZERO, 0
    RV_S 0x23, 3, RV_A0, RV_ZERO, 8
    jmp .Lrve_ret

.Lrve_opt_wrap:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    call rv_expr_a
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    WORDS
    RV_S 0x23, 3, RV_T2, RV_A0, 8
    RV_I 0x13, 0, RV_T0, 0, 1
    RV_S 0x23, 3, RV_T2, RV_T0, 0
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    WORDS_END
    jmp .Lrve_ret

.Lrve_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
2:  RV_I 0x03, 3, RV_A0, RV_A0, 8
    jmp .Lrve_ret

.Lrve_coalesce:
    call rv_expr_a
    RV_I 0x03, 3, RV_T0, RV_A0, 0
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero
    mov r13, rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_OPT_BASE; jb 1f
    cmp eax, TY_RES_BASE; jb 2f
1:  RV_I 0x03, 3, RV_A0, RV_A0, 8
2:  call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_res_ctor:
    xor r14d, r14d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r14b
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; call rv_emit_drop_var
    call rv_expr_a
    mov rcx, qword ptr [r12 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rcx + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    RV_S 0x23, 3, RV_T2, RV_A0, 8
    jmp 2f
1:  push rax
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    RV_I 0x13, 0, RV_A2, RV_A2, 8
    pop rdi
    movzx eax, bl
    cmp eax, TY_SB; jb 11f
    cmp eax, TY_SLICE_BASE; jae 11f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    test eax, eax; jnz .Lrve_unsupported
    xor edi, edi; call rv_emit_col_move
    jmp 12f
11: call rv_emit_agg_copy
12: mov edi, r13d; mov esi, RV_T2; call rv_lea_var
2:  mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, r14d; call rv_i
    RV_S 0x23, 3, RV_T2, RV_T0, 0
    RV_I 0x13, 0, RV_A0, RV_T2, 0
    jmp .Lrve_ret

.Lrve_try_op:
    call rv_expr_a
    RV_I 0x03, 3, RV_T0, RV_A0, 0
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero
    mov r13, rax                                # ok branch
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]    # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lrve_to_catch
    # Propagate Err via sret (var_id 0)
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    xor edi, edi; mov esi, RV_A2; call rv_load_var
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 1
    RV_S 0x23, 3, RV_A2, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 8
    RV_I 0x13, 0, RV_A2, RV_A2, 8
    WORDS_END
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 1f
    RV_I 0x03, 3, RV_T1, RV_A1, 0
    RV_S 0x23, 3, RV_A2, RV_T1, 0
    jmp 2f
1:  movzx ecx, r14b
    cmp ecx, TY_SB; jb 10f
    cmp ecx, TY_SLICE_BASE; jae 10f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    test eax, eax; jnz .Lrve_unsupported
    xor edi, edi; call rv_emit_col_move
    jmp 2f
10: push rax
    mov edi, r14d; call rv_res_col_mask
    pop rsi
    test eax, eax; jz 11f
    push rsi; push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    pop rdx; pop rsi
    test eax, eax; jnz .Lrve_unsupported
    xor edi, edi; call rv_emit_res_move
    jmp 2f
11: mov edi, esi; call rv_emit_agg_copy
2:  xor edi, edi; mov esi, RV_A0; call rv_load_var
    call rv_emit_epilogue
    jmp .Lrve_to_ok
.Lrve_to_catch:
    mov r15, qword ptr [rip + rv_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1; je 4f
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 3f
    RV_I 0x03, 3, RV_A0, RV_A0, 8
    mov edi, ebx; mov esi, RV_A0; call rv_store_var
    jmp 4f
3:  push rax
    RV_I 0x13, 0, RV_A1, RV_A0, 8
    mov edi, ebx; mov esi, RV_A2; call rv_lea_var
    pop rdi
    movzx ecx, r14b
    cmp ecx, TY_SB; jb 30f
    cmp ecx, TY_SLICE_BASE; jae 30f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    test eax, eax; jnz .Lrve_unsupported
    mov edi, 1; call rv_emit_col_move
    jmp 4f
30: push rdi
    mov edi, r14d; call rv_res_col_mask
    pop rsi
    test eax, eax; jz 31f
    push rsi; push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    pop rdx; pop rsi
    test eax, eax; jnz .Lrve_unsupported
    mov edi, 1; call rv_emit_res_move
    jmp 4f
31: mov edi, esi; call rv_emit_agg_copy
4:  mov edi, dword ptr [r15 + 16]; call rv_emit_drop_range
    lea rdi, [r15 + 12]; call riscv_link_exit
.Lrve_to_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size; test eax, eax; jnz 5f
    RV_I 0x03, 3, RV_A0, RV_A0, 8
    jmp .Lrve_ret
5:  RV_I 0x13, 0, RV_A0, RV_A0, 8
    jmp .Lrve_ret

.Lrve_unary:
    call rv_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    # TOK_MINUS
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je 3f
    cmp ecx, TY_F32; je 4f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 5f
    mov rdi, r12; call rv_set_loc
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]      # rv_set_loc clobbers ecx
    lea rdx, [rip + g_ty_min]; mov rsi, qword ptr [rdx + rcx * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 0; mov esi, RV_A0; mov edx, RV_T0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
5:  RV_R 0x33, 0, 0x20, RV_A0, RV_ZERO, RV_A0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
1:  RV_I 0x13, 3, RV_A0, RV_A0, 1 # sltiu 1
    jmp .Lrve_ret
2:  RV_I 0x13, 4, RV_A0, RV_A0, -1 # xori -1
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
3:
    WORDS
    RV_R 0x53, 0, 0x79, 10, RV_A0, 0
    RV_R 0x53, 1, 0x11, 10, 10, 10
    RV_R 0x53, 0, 0x71, RV_A0, 10, 0
    WORDS_END
    jmp .Lrve_ret
4:
    WORDS
    RV_R 0x53, 0, 0x78, 10, RV_A0, 0
    RV_R 0x53, 1, 0x10, 10, 10, 10
    RV_R 0x53, 0, 0x70, RV_A0, 10, 0
    WORDS_END
    jmp .Lrve_ret

.Lrve_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lrve_and
    cmp ebx, TOK_OR;  je .Lrve_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    je .Lrve_null_cmp
    call rv_expr_a
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; je .Lrve_str_concat
    mov edi, HELPER_STR_EQ; call rv_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lrve_ret
    RV_I 0x13, 4, RV_A0, RV_A0, 1
    jmp .Lrve_ret
.Lrve_str_concat:
    mov edi, HELPER_STR_CONCAT; call rv_emit_call_helper
    jmp .Lrve_ret
1:  mov rdi, r12; call rv_set_loc
    mov edi, ebx; mov esi, r13d; call rv_emit_binop
    jmp .Lrve_ret

.Lrve_and:
    call rv_expr_a
    mov edi, 0; mov esi, RV_A0; call rv_branch_zero
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV_R 0x33, 3, 0, RV_A0, RV_ZERO, RV_A0
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_null_cmp:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  call rv_emit_expr                           # a0 = &opt
    RV_I 0x03, 3, RV_A0, RV_A0, 0 # ld a0, 0(a0)
    cmp ebx, TOK_EQ
    jne .Lrve_ret
    RV_I 0x13, 3, RV_A0, RV_A0, 1 # sltiu 1
    jmp .Lrve_ret

.Lrve_or:
    call rv_expr_a
    mov edi, 1; mov esi, RV_A0; call rv_branch_zero
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV_R 0x33, 3, 0, RV_A0, RV_ZERO, RV_A0
    call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV_I 0x13, 0, RV_A0, 0, 1
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_cast:
    call rv_expr_a
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r13d, r14d; je .Lrve_ret
    cmp r14d, TY_F64; je .Lrve_to_f64
    cmp r14d, TY_F32; je .Lrve_to_f32
    cmp r13d, TY_F64; je .Lrve_from_f64
    cmp r13d, TY_F32; je .Lrve_from_f32
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret
.Lrve_to_f64:
    cmp r13d, TY_F32; jne 1f
    WORDS
    RV_R 0x53, 0, 0x78, 10, RV_A0, 0
    RV_R 0x53, 0, 0x21, 10, 10, 0 # fcvt.d.s
    RV_R 0x53, 0, 0x71, RV_A0, 10, 0
    WORDS_END
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x69; mov ecx, 10; mov r8d, RV_A0; call rv_r
    RV_R 0x53, 0, 0x71, RV_A0, 10, 0
    jmp .Lrve_ret
.Lrve_to_f32:
    cmp r13d, TY_F64; jne 1f
    WORDS
    RV_R 0x53, 0, 0x79, 10, RV_A0, 0
    RV_R 0x53, 0, 0x20, 10, 10, 1 # fcvt.s.d
    RV_R 0x53, 0, 0x70, RV_A0, 10, 0
    WORDS_END
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x68; mov ecx, 10; mov r8d, RV_A0; call rv_r
    RV_R 0x53, 0, 0x70, RV_A0, 10, 0
    jmp .Lrve_ret
.Lrve_from_f64:
    RV_R 0x53, 0, 0x79, 10, RV_A0, 0
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret
.Lrve_from_f32:
    RV_R 0x53, 0, 0x78, 10, RV_A0, 0
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x60; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret

.Lrve_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lrve_idx_str
    call rv_expr_a
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call rv_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jz 1f
    RV64_ADDI RV_A0, RV_T2, 0
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    jmp .Lrve_ret
.Lrve_idx_str:
    call rv_expr_a
    call rv_push_a0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    call rv_push_a0
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    RV_I 0x13, 0, RV_A2, RV_A0, 0 # a2 = len
    mov edi, RV_T2; call rv_pop                 # t2 = s
    mov edi, RV_A1; call rv_pop                 # a1 = idx
    mov rdi, r12; call rv_set_loc
    mov edi, 7; mov esi, RV_A1; mov edx, RV_A2; mov ecx, TRAP_INDEX; call rv_emit_b_trap
    RV_R 0x33, 0, 0, RV_T2, RV_T2, RV_A1
    RV_I 0x03, 4, RV_A0, RV_T2, 0
    jmp .Lrve_ret

.Lrve_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lrve_len_vec
    cmp ecx, TY_ARRAY_BASE; jb 2f
    mov edi, RV_A0; mov esi, eax; shr esi, 16; call rv_li
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; mov esi, RV_A0; call rv_load_var
    jmp .Lrve_ret

.Lrve_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_emit_vec_addr
    RV64_LD RV_A0, RV_A0, 8
    jmp .Lrve_ret

.Lrve_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_VEC_PUSH, .Lrvm_vec_push
    CASE ebx, BUILTIN_VEC_CLEAR, .Lrvm_sb_clear
    CASE ebx, BUILTIN_SET_ADD, .Lrvm_set_add
    CASE ebx, BUILTIN_STR_SPLIT, .Lrvm_split
    CASE ebx, BUILTIN_SB_APPEND, .Lrvm_sb_append
    CASE ebx, BUILTIN_SB_APPEND_INT, .Lrvm_sb_append
    CASE ebx, BUILTIN_SB_APPEND_BYTE, .Lrvm_sb_append
    CASE ebx, BUILTIN_SB_CLEAR, .Lrvm_sb_clear
    CASE ebx, BUILTIN_SB_TO_STR, .Lrvm_sb_to_str
    CASE ebx, BUILTIN_VEC_LEN, .Lrvm_vec_len
    CASE ebx, BUILTIN_VEC_IS_EMPTY, .Lrvm_vec_len
    CASE ebx, BUILTIN_STR_SLICE, .Lrvm_slice
    CASE ebx, BUILTIN_STR_TRIM, .Lrvm_trim
    SWITCH_END
    mov r14d, HELPER_STR_STARTS
    cmp ebx, BUILTIN_STR_STARTS; je .Lrvm_affix
    mov r14d, HELPER_STR_ENDS
    cmp ebx, BUILTIN_STR_ENDS; je .Lrvm_affix
    cmp ebx, BUILTIN_STR_LEN;      je .Lrvm_str_len
    cmp ebx, BUILTIN_TO_STRING;    je .Lrvm_to_str
    jmp .Lrve_unsupported
.Lrvm_affix:
    call rv_expr_a
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov edi, r14d; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvm_split:
    call rv_expr_a; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A2; call rv_lea_var
    mov edi, HELPER_STR_SPLIT; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_set_add:
    call rv_expr_a; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    mov edi, RV_A2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call rv_li
    mov edi, HELPER_MAP_SET; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_vec_push:
    call rv_expr_a; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    mov r13d, eax
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    test r13d, r13d; jnz 1f
    # Use the scalar's low bytes as the source for the generic copy.
    WORDS
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_A1, RV_SP, 0
    RV64_ADDI RV_A1, RV_SP, 0
    WORDS_END
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_elem_stride
    test eax, eax; jz .Lrve_unsupported
    cmp eax, 8; ja .Lrve_unsupported
    mov edi, RV_A2; mov esi, eax; call rv_li
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper
    RV64_ADDI RV_SP, RV_SP, 16
    jmp .Lrve_ret
1:  mov edi, RV_A2; mov esi, r13d; call rv_li
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvm_sb_append:
    call rv_expr_a; call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    RV64_ADDI RV_A1, RV_ZERO, 0
    mov edi, HELPER_I64_TO_STR; call rv_emit_call_helper
1:  RV64_ADDI RV_A1, RV_A0, 0
    mov edi, RV_A0; call rv_pop
    xor esi, esi; cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, RV_A2; call rv_li                  # 1 for a single byte, 0 for text
    mov edi, HELPER_SB_APPEND; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_sb_clear:
    call rv_expr_a
    RV64_SD RV_ZERO, RV_A0, 8
    jmp .Lrve_ret
.Lrvm_vec_len:
    call rv_expr_a
    RV64_LD RV_A0, RV_A0, 8
    cmp ebx, BUILTIN_VEC_IS_EMPTY; jne .Lrve_ret
    RV_I 0x13, 3, RV_A0, RV_A0, 1
    jmp .Lrve_ret
.Lrvm_sb_to_str:
    call rv_expr_a
    mov edi, HELPER_SB_TO_STR; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_trim:
    call rv_expr_a
    mov edi, HELPER_STR_TRIM; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvm_slice:
    call rv_expr_a; call rv_push_a0
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    RV64_ADDI RV_A2, RV_A0, 0
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, HELPER_STR_SLICE; call rv_emit_call_helper
    mov rdi, r12; call rv_set_loc
    xor edi, edi; mov esi, RV_A0; xor edx, edx; mov ecx, TRAP_INDEX; call rv_emit_b_trap
    jmp .Lrve_ret

.Lrvm_str_len:
    call rv_expr_a
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
.Lrvm_to_str:
    call rv_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je .Lrve_ret
    cmp eax, TY_BOOL; je 1f
    cmp eax, TY_I64; je 2f
    cmp eax, TY_I8; jb .Lrve_unsupported
    cmp eax, TY_U64; ja .Lrve_unsupported
2:  xor esi, esi; cmp eax, TY_U64; sete sil
    mov edi, RV_A1; call rv_li
    mov edi, HELPER_I64_TO_STR; call rv_emit_call_helper
    jmp .Lrve_ret
1:  lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, RV_T1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    WORDS
    RV_B 0, RV_A0, RV_ZERO, 12 # beq a0, x0, +12
    RV_I 0x13, 0, RV_A0, RV_T0, 0
    .long 0x0080006F         # jal x0, +8
    RV_I 0x13, 0, RV_A0, RV_T1, 0
    WORDS_END
    jmp .Lrve_ret

