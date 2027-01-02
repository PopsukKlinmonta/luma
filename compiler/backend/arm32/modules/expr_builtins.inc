# compiler/backend/arm32/modules/expr_builtins.inc — Binary ops, expressions & builtins
# --- Binary Operations (r0 = lhs, r1 = rhs -> r0 = result) ---
a32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .La32b_add
    CASE ebx, TOK_MINUS, .La32b_sub
    CASE ebx, TOK_STAR, .La32b_mul
    CASE ebx, TOK_SLASH, .La32b_div
    CASE ebx, TOK_PERCENT, .La32b_rem
    CASE ebx, TOK_AMP, .La32b_and
    CASE ebx, TOK_PIPE, .La32b_or
    CASE ebx, TOK_CARET, .La32b_xor
    CASE ebx, TOK_SHL, .La32b_shl
    CASE ebx, TOK_SHR, .La32b_shr
    CASE ebx, TOK_EQ, .La32b_eq
    CASE ebx, TOK_NEQ, .La32b_neq
    CASE ebx, TOK_LT, .La32b_lt
    CASE ebx, TOK_LE, .La32b_le
    CASE ebx, TOK_GT, .La32b_gt
    CASE ebx, TOK_GE, .La32b_ge
    CASE ebx, TOK_PLUS_WRAP, .La32b_addw
    CASE ebx, TOK_MINUS_WRAP, .La32b_subw
    CASE ebx, TOK_STAR_WRAP, .La32b_mulw
    CASE ebx, TOK_PLUS_SAT, .La32b_sat
    CASE ebx, TOK_MINUS_SAT, .La32b_sat
    SWITCH_END
    cmp ebx, TOK_STAR_SAT;   jne .La32b_ret
    cmp r12d, TY_U32; je 1f
    cmp r12d, TY_U64; jne .La32b_sat
1:
    WORD_PAIR 0xE0832190, 0xE3530000  # umull r2, r3, r0, r1 ; cmp r3, #0
    WORD_PAIR 0x01A00002, 0x13E00000  # moveq r0, r2 ; mvnne r0, #0
    jmp .La32b_ret

# Align the N-bit value to the top of a 64-bit word, so saturation
# at either endpoint also gives the N-bit endpoint after shifting back.
# Scale both add/sub operands, but only one factor for multiplication.
.La32b_sat:
    push r13
    lea rax, [rip + g_ty_width]
    movzx ecx, byte ptr [rax + r12]
    mov r13d, 32
    sub r13d, ecx
    shl r13d, 7                                     # ARM shift immediate
    cmp ebx, TOK_STAR_SAT; je 1f
    mov edi, 0xE1A03001; or edi, r13d; call a32_emit32 # lsl r3, r1, shift
    mov edi, 0xE3A02000; call a32_emit32             # mov r2, #0
    jmp 3f
1:  mov edi, 0xE1A02001; call a32_emit32             # mov r2, r1
    mov edi, 0xE1A03FC1; cmp r12d, TY_U8; jb 2f     # asr r3, r1, #31
    mov edi, 0xE3A03000                              # mov r3, #0
2:  call a32_emit32
3:  mov edi, 0xE1A01000; or edi, r13d; call a32_emit32 # lsl r1, r0, shift
    mov edi, 0xE3A00000; call a32_emit32             # mov r0, #0
    mov esi, TY_I64
    cmp r12d, TY_U8; jb 4f
    mov esi, TY_U64
4:  mov edi, ebx; call a32_emit_binop64
    mov edi, 0xE1A00001                              # mov r0, r1 if shift is zero
    test r13d, r13d; jz 5f
    mov edi, 0xE1A00041; cmp r12d, TY_U8; jb 5f     # asr r0, r1, shift
    mov edi, 0xE1A00021                              # lsr r0, r1, shift
5:  or edi, r13d; call a32_emit32
    pop r13
    jmp .La32b_ret

.La32b_addw:
    mov edi, 0xE0800001; call a32_emit32
    mov edi, r12d; call a32_emit_wrap; jmp .La32b_ret
.La32b_subw:
    mov edi, 0xE0400001; call a32_emit32
    mov edi, r12d; call a32_emit_wrap; jmp .La32b_ret
.La32b_mulw:
    mov edi, 0xE0000190; call a32_emit32            # mul r0, r0, r1 (Wait: Rd=r0, Rn=r0, Rm=r1 -> use r2!)
    # Note: on older ARM Rd==Rn unpredictable; use mul r2, r0, r1; mov r0, r2
    mov rax, qword ptr [rip + g_code_len]; sub rax, 4; mov qword ptr [rip + g_code_len], rax
    WORD_PAIR 0xE0020190, 0xE1A00002  # mul r2, r0, r1 ; mov r0, r2
    mov edi, r12d; call a32_emit_wrap; jmp .La32b_ret

.La32b_add:
    mov edi, 0xE0900001; call a32_emit32            # adds r0, r0, r1
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, CC_VS; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
2:  mov edi, CC_CS; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
1:  mov edi, r12d; call a32_emit_norm_check; jmp .La32b_ret

.La32b_sub:
    mov edi, 0xE0500001; call a32_emit32            # subs r0, r0, r1
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, CC_VS; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
2:  mov edi, CC_CC; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret # borrow = !C
1:  mov edi, r12d; call a32_emit_norm_check; jmp .La32b_ret

.La32b_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  # smull r2, r3, r0, r1 -> r2=lo, r3=hi; mov r0, r2; cmp r3, r0, asr #31; bne trap
    WORD_PAIR 0xE0C32190, 0xE1A00002  # smull r2, r3, r0, r1 ; mov r0, r2
    mov edi, 0xE1530FC0; call a32_emit32  # cmp r3, r0, asr #31
    mov edi, CC_NE; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
2:  # umull r2, r3, r0, r1 -> r2=lo, r3=hi; mov r0, r2; cmp r3, #0; bne trap
    WORD_PAIR 0xE0832190, 0xE1A00002
    mov edi, 0xE3530000; call a32_emit32
    mov edi, CC_NE; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
1:
    WORD_PAIR 0xE0020190, 0xE1A00002  # mul r2, r0, r1
    mov edi, r12d; call a32_emit_norm_check; jmp .La32b_ret

.La32b_div:
    # Div0 check + universal ARMv7/ARMv6 software divmod via A32_HELPER_DIVMOD (reused as A32 divmod!)
    # Helper contract: r0=num, r1=den, r2=is_unsigned -> r0=quot, r1=rem
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_EQ; mov esi, TRAP_DIV0; call a32_emit_b_trap
    mov edi, r12d; call a32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: mov edi, 2; call a32_mov_imm32
    mov edi, 0xE1500002; call a32_word_b_ne            # cmp r0, MIN
    push rax
    mov edi, 0xE3710001; call a32_emit32            # cmn r1, #1 (cmp r1, #-1)
    mov edi, CC_EQ; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
1:  mov edi, 0xE3A02000; call a32_emit32            # r2 = 0 (signed)
    mov edi, A32_HELPER_DIVMOD; call a32_emit_bl_helper; jmp .La32b_ret
2:  mov edi, 0xE3A02001; call a32_emit32            # r2 = 1 (unsigned)
    mov edi, A32_HELPER_DIVMOD; call a32_emit_bl_helper; jmp .La32b_ret

.La32b_rem:
    mov edi, 0xE3510000; call a32_emit32
    mov edi, CC_EQ; mov esi, TRAP_DIV0; call a32_emit_b_trap
    mov edi, r12d; call a32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0 (signed)
    jmp 2f
1:  mov edi, 0xE3A02001; call a32_emit32            # r2 = 1 (unsigned)
2:  mov edi, A32_HELPER_DIVMOD; call a32_emit_bl_helper
    mov edi, 0xE1A00001; call a32_emit32            # mov r0, r1 (rem)
    jmp .La32b_ret

.La32b_and:
    mov edi, 0xE0000001; call a32_emit32; jmp .La32b_ret
.La32b_or:
    mov edi, 0xE1800001; call a32_emit32; jmp .La32b_ret
.La32b_xor:
    mov edi, 0xE0200001; call a32_emit32; jmp .La32b_ret

.La32b_shl:
    lea rax, [rip + .La32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, 0xE3510000; or edi, esi; call a32_emit32 # cmp r1, #width
    mov edi, CC_CS; mov esi, TRAP_SHIFT; call a32_emit_b_trap
    mov edi, 0xE1A00110; call a32_emit32            # lsl r0, r0, r1
    mov edi, r12d; call a32_emit_wrap; jmp .La32b_ret

.La32b_shr:
    lea rax, [rip + .La32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, 0xE3510000; or edi, esi; call a32_emit32
    mov edi, CC_CS; mov esi, TRAP_SHIFT; call a32_emit_b_trap
    mov edi, r12d; call a32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xE1A00150; call a32_emit32; jmp .La32b_ret # asr r0, r0, r1
1:  mov edi, 0xE1A00130; call a32_emit32; jmp .La32b_ret # lsr r0, r0, r1

.La32b_eq:  mov ebx, CC_EQ; jmp .La32b_cmp
.La32b_neq: mov ebx, CC_NE; jmp .La32b_cmp
.La32b_lt:
    mov edi, r12d; call a32_is_unsigned; mov ebx, CC_LT; test eax, eax; jz .La32b_cmp; mov ebx, CC_CC; jmp .La32b_cmp
.La32b_le:
    mov edi, r12d; call a32_is_unsigned; mov ebx, CC_LE; test eax, eax; jz .La32b_cmp; mov ebx, CC_LS; jmp .La32b_cmp
.La32b_gt:
    mov edi, r12d; call a32_is_unsigned; mov ebx, CC_GT; test eax, eax; jz .La32b_cmp; mov ebx, CC_HI; jmp .La32b_cmp
.La32b_ge:
    mov edi, r12d; call a32_is_unsigned; mov ebx, CC_GE; test eax, eax; jz .La32b_cmp; mov ebx, CC_CS
.La32b_cmp:
    WORD_PAIR 0xE1500001, 0xE3A00000  # cmp r0, r1 ; mov r0, #0
    mov edi, ebx; shl edi, 28; or edi, 0x03A00001; call a32_emit32 # mov<cc> r0, #1
.La32b_ret:
    pop r12; pop rbx; ret

# --- 64-bit Binary Operations (r1:r0 = lhs, r3:r2 = rhs -> r1:r0 or r0 bool) ---
a32_emit_binop64:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .La32b64_add
    CASE ebx, TOK_PLUS_SAT, .La32b64_add
    CASE ebx, TOK_MINUS, .La32b64_sub
    CASE ebx, TOK_MINUS_SAT, .La32b64_sub
    CASE ebx, TOK_STAR, .La32b64_mul
    CASE ebx, TOK_STAR_SAT, .La32b64_mul
    CASE ebx, TOK_SLASH, .La32b64_div
    CASE ebx, TOK_PERCENT, .La32b64_rem
    CASE ebx, TOK_AMP, .La32b64_and
    CASE ebx, TOK_PIPE, .La32b64_or
    CASE ebx, TOK_CARET, .La32b64_xor
    CASE ebx, TOK_SHL, .La32b64_shl
    CASE ebx, TOK_SHR, .La32b64_shr
    CASE ebx, TOK_EQ, .La32b64_eq
    CASE ebx, TOK_NEQ, .La32b64_neq
    CASE ebx, TOK_LT, .La32b64_lt
    CASE ebx, TOK_LE, .La32b64_le
    CASE ebx, TOK_GT, .La32b64_gt
    CASE ebx, TOK_GE, .La32b64_ge
    CASE ebx, TOK_PLUS_WRAP, .La32b64_addw
    CASE ebx, TOK_MINUS_WRAP, .La32b64_subw
    CASE ebx, TOK_STAR_WRAP, .La32b64_mulw
    SWITCH_END
    jmp .La32b64_ret

.La32b64_addw:
    WORD_PAIR 0xE0900002, 0xE0A11003  # adds r0, r0, r2 ; adc r1, r1, r3
    jmp .La32b64_ret

.La32b64_subw:
    WORD_PAIR 0xE0500002, 0xE0C11003  # subs r0, r0, r2 ; sbc r1, r1, r3
    jmp .La32b64_ret

.La32b64_mulw:
    mov edi, 0xE3A0C002; call a32_emit32            # mov r12, #2 (wrapping)
    mov edi, A32_HELPER_MUL64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_add:
    WORD_PAIR 0xE0900002, 0xE0B11003  # adds r0, r0, r2 ; adcs r1, r1, r3
    cmp ebx, TOK_PLUS_SAT; je .La32b64_sat
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .La32b64_ret
    mov edi, CC_VS
    cmp r12d, TY_U64; jne 1f
    mov edi, CC_CS
1:  mov esi, TRAP_OVERFLOW; call a32_emit_b_trap
    jmp .La32b64_ret

.La32b64_sub:
    WORD_PAIR 0xE0500002, 0xE0D11003  # subs r0, r0, r2 ; sbcs r1, r1, r3
    cmp ebx, TOK_MINUS_SAT; je .La32b64_sat
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .La32b64_ret
    mov edi, CC_VS
    cmp r12d, TY_U64; jne 1f
    mov edi, CC_CC
1:  mov esi, TRAP_OVERFLOW; call a32_emit_b_trap
    jmp .La32b64_ret

# If a signed add/sub overflows, clamp according to the inverted result sign.
.La32b64_sat:
    cmp r12d, TY_U64; je 1f
    WORD_PAIR 0x61A00FC1, 0x62201102  # movvs r0, r1, asr #31 ; eorvs r1, r0, #0x80000000
    jmp .La32b64_ret
1:  cmp ebx, TOK_MINUS_SAT; je 2f
    WORD_PAIR 0x23E00000, 0x23E01000  # mvncs r0, #0 ; mvncs r1, #0
    jmp .La32b64_ret
2:
    WORD_PAIR 0x33A00000, 0x33A01000  # movcc r0, #0 ; movcc r1, #0
    jmp .La32b64_ret

.La32b64_mul:
    cmp ebx, TOK_STAR_SAT; je 2f
    mov esi, 2
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
2:  xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp ebx, TOK_STAR_SAT; jne 1f
    or esi, 8
1:  mov edi, 0xE3A0C000; or edi, esi; call a32_emit32 # mov r12, #mode
    mov edi, A32_HELPER_MUL64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_div:
    xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp qword ptr [rip + g_no_ovf_checks], 0; je 1f
    or esi, 4
1:  mov edi, 0xE3A0C000; or edi, esi; call a32_emit32 # mov r12, #flags
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_rem:
    mov esi, 2
    cmp r12d, TY_U64; jne 1f
    or esi, 1
1:  mov edi, 0xE3A0C000; or edi, esi; call a32_emit32 # mov r12, #flags
    mov edi, A32_HELPER_DIVMOD64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_and:
    WORD_PAIR 0xE0000002, 0xE0011003  # and r0, r0, r2 ; and r1, r1, r3
    jmp .La32b64_ret

.La32b64_or:
    WORD_PAIR 0xE1800002, 0xE1811003  # orr r0, r0, r2 ; orr r1, r1, r3
    jmp .La32b64_ret

.La32b64_xor:
    WORD_PAIR 0xE0200002, 0xE0211003  # eor r0, r0, r2 ; eor r1, r1, r3
    jmp .La32b64_ret

.La32b64_shl:
    WORD_PAIR 0xE3530000, 0x03520040  # cmp r3, #0 ; cmpeq r2, #64
    mov edi, CC_CS; mov esi, TRAP_SHIFT; call a32_emit_b_trap
    mov edi, 0xE3A0C000; call a32_emit32            # mov r12, #0 (shl)
    mov edi, A32_HELPER_SH64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_shr:
    WORD_PAIR 0xE3530000, 0x03520040  # cmp r3, #0 ; cmpeq r2, #64
    mov edi, CC_CS; mov esi, TRAP_SHIFT; call a32_emit_b_trap
    mov esi, 1
    cmp r12d, TY_U64; jne 1f
    mov esi, 2
1:  mov edi, 0xE3A0C000; or edi, esi; call a32_emit32 # mov r12, #1(sar)/#2(shr)
    mov edi, A32_HELPER_SH64; call a32_emit_bl_helper
    jmp .La32b64_ret

.La32b64_eq:
    WORD_PAIR 0xE1500002, 0x01510003  # cmp r0, r2 ; cmpeq r1, r3
    WORD_PAIR 0xE3A00000, 0x03A00001  # mov r0, #0 ; moveq r0, #1
    jmp .La32b64_ret

.La32b64_neq:
    WORD_PAIR 0xE1500002, 0x01510003  # cmp r0, r2 ; cmpeq r1, r3
    WORD_PAIR 0xE3A00000, 0x13A00001  # mov r0, #0 ; movne r0, #1
    jmp .La32b64_ret

.La32b64_lt:
    WORD_PAIR 0xE050C002, 0xE0D1C003  # subs r12, r0, r2 ; sbcs r12, r1, r3
    mov ebx, CC_LT
    cmp r12d, TY_U64; jne .La32b64_setcc
    mov ebx, CC_CC; jmp .La32b64_setcc

.La32b64_ge:
    WORD_PAIR 0xE050C002, 0xE0D1C003  # subs r12, r0, r2 ; sbcs r12, r1, r3
    mov ebx, CC_GE
    cmp r12d, TY_U64; jne .La32b64_setcc
    mov ebx, CC_CS; jmp .La32b64_setcc

.La32b64_gt:
    WORD_PAIR 0xE052C000, 0xE0D3C001  # subs r12, r2, r0 ; sbcs r12, r3, r1
    mov ebx, CC_LT
    cmp r12d, TY_U64; jne .La32b64_setcc
    mov ebx, CC_CC; jmp .La32b64_setcc

.La32b64_le:
    WORD_PAIR 0xE052C000, 0xE0D3C001  # subs r12, r2, r0 ; sbcs r12, r3, r1
    mov ebx, CC_GE
    cmp r12d, TY_U64; jne .La32b64_setcc
    mov ebx, CC_CS
.La32b64_setcc:
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, ebx; shl edi, 28; or edi, 0x03A00001; call a32_emit32 # mov<cc> r0, #1
.La32b64_ret:
    pop r12; pop rbx; ret

# --- Expressions (result in r0) ---
a32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .La32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_SB; jne 1f
    cmp eax, NODE_IDENT; jne .La32e_unsupported
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .La32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .La32e_unsupported
    SWITCH_SMALL eax
    CASE eax, NODE_INT, .La32e_int
    CASE eax, NODE_BOOL, .La32e_int
    CASE eax, NODE_STR, .La32e_str
    CASE eax, NODE_IDENT, .La32e_ident
    CASE eax, NODE_STRUCT_LIT, .La32e_struct_lit
    CASE eax, NODE_FIELD, .La32e_field
    CASE eax, NODE_ENUM_VAL, .La32e_enum_val
    CASE eax, NODE_RES_OK, .La32e_result
    CASE eax, NODE_RES_ERR, .La32e_result
    CASE eax, NODE_TRY_OP, .La32e_try_op
    CASE eax, NODE_UNARY, .La32e_unary
    CASE eax, NODE_BINARY, .La32e_binary
    CASE eax, NODE_CAST, .La32e_cast
    CASE eax, NODE_INDEX, .La32e_index
    CASE eax, NODE_LEN, .La32e_len
    CASE eax, NODE_METHOD, .La32e_method
    CASE eax, NODE_CALL, .La32e_call
    SWITCH_END
    jmp .La32e_unsupported

.La32e_int:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_mov_imm64; jmp .La32e_ret
1:  xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_A]; call a32_mov_imm32; jmp .La32e_ret

.La32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs; jmp .La32e_ret

.La32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a32_var_type; mov ebx, eax
    # A fixed array used as a copy source evaluates to its base address.
    cmp al, TY_ARRAY_BASE; jb 2f
    cmp al, TY_ARRAY_BASE + 16; jb 3f
2:  mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
3:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_lea_var; jmp .La32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call a32_load_var_typed; jmp .La32e_ret

.La32e_enum_val:
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz .La32e_tagged
    xor edi, edi; mov esi, r15d; call a32_mov_imm32; jmp .La32e_ret

.La32e_result:
    xor r15d, r15d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r15b
.La32e_tagged:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov ebx, 8
.La32e_payload:
    cmp r14, -1; je .La32e_tag
    mov rdi, r14; call a32_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, r13d; mov esi, 2; call a32_lea_var
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_SB; je .La32e_unsupported
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, 0xE5820000; or edi, ebx; call a32_emit32   # str r0, [r2, #off]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 2f
    lea eax, [ebx + 4]
    mov edi, 0xE5821000; or edi, eax; call a32_emit32   # str r1, [r2, #(off+4)]
    jmp 2f
1:  cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ENUM_VAL; je .La32e_unsupported
    push rax
    WORD_PAIR 0xE1A01000, 0xE2822008  # mov r1, r0 ; add r2, r2, #8
    pop rdi; call a32_emit_memcpy
2:  add ebx, 8
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .La32e_payload
.La32e_tag:
    mov edi, r13d; xor esi, esi; call a32_lea_var
    mov edi, 1; mov esi, r15d; call a32_mov_imm32
    mov edi, 0xE5801000; call a32_emit32            # str r1, [r0]
    jmp .La32e_ret

.La32e_try_op:
    call a32_expr_a
    WORD_PAIR 0xE5901000, 0xE3510000  # ldr r1, [r0] ; cmp r1, #0
    call a32_b_eq; mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_SYM], 0; je 1f
    call a32_b_al
    mov edi, eax; mov esi, dword ptr [rip + a32_catch_off]; call a32_patch_b
    jmp 2f
1:  # Only copy tag and error payload. The caller's ok type may differ.
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    xor edi, edi; mov esi, 2; call a32_load_var     # hidden return pointer
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    mov edi, 8; test eax, eax; cmovnz edi, eax
    add edi, 8; call a32_emit_memcpy
    xor edi, edi; xor esi, esi; call a32_load_var
    call a32_emit_epilogue
2:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 3f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 4f
    mov edi, 0xE590100C; call a32_emit32            # ldr r1, [r0, #12]
4:  mov edi, 0xE5900008; call a32_emit32            # ldr r0, [r0, #8]
    jmp .La32e_ret
3:  mov edi, 0xE2800008; call a32_emit32            # add r0, r0, #8
    jmp .La32e_ret

.La32e_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a32_emit_expr
    mov edi, r13d; mov esi, 2; call a32_lea_var
    mov ecx, dword ptr [r15 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 10f
    mov edi, 3; mov esi, ecx; call a32_mov_imm32
    mov edi, 0xE0822003; call a32_emit32
10: mov edi, dword ptr [r15 + NODE_OFF_TYPE]
    cmp edi, TY_SB; je .La32e_unsupported
    cmp edi, TY_ENUM_BASE; jb 11f; mov edi, TY_I32
11: call a32_store_r2
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; xor esi, esi; call a32_lea_var; jmp .La32e_ret

.La32e_field:
    call a32_expr_a
    mov edi, 0xE1A02000; call a32_emit32
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 1f
    mov edi, 3; mov esi, ecx; call a32_mov_imm32
    mov edi, 0xE0822003; call a32_emit32
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call a32_load_r2; jmp .La32e_ret

.La32e_unary:
    call a32_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jnz 3f
    mov edi, 0xE2600000; call a32_emit32            # rsb r0, r0, #0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_emit_wrap; jmp .La32e_ret
3:
    WORD_PAIR 0xE2700000, 0xE2F11000  # rsbs r0, r0, #0 ; rscs r1, r1, #0
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .La32e_ret
    mov edi, CC_VS; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap
    jmp .La32e_ret
1:
    WORD_PAIR 0xE3500000, 0xE3A00000  # cmp r0, #0
    mov edi, 0x3A00001; call a32_emit32  # moveq r0, #1
    jmp .La32e_ret
2:  mov edi, 0xE1E00000; call a32_emit32            # mvn r0, r0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jnz 4f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_emit_wrap; jmp .La32e_ret
4:  mov edi, 0xE1E01001; call a32_emit32            # mvn r1, r1
    jmp .La32e_ret

.La32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .La32e_and
    cmp ebx, TOK_OR;  je .La32e_or
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_ENUM_BASE; jb 0f
    cmp eax, TY_FN_BASE; jae 0f
    mov r13d, TY_I32
0:  mov edi, r13d; call a32_is_64; test eax, eax; jnz .La32e_binary64
    call a32_expr_a
    xor edi, edi; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, ebx; mov esi, r13d; mov rdx, qword ptr [r12 + NODE_OFF_B]; call a32_fix_shift_cnt
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0 (rhs)
    xor edi, edi; call a32_pop                      # pop r0 (lhs)
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; jne 3f
    mov edi, HELPER_STR_CONCAT; call a32_emit_bl_helper; jmp .La32e_ret
3:
    cmp ebx, TOK_EQ; je 2f
    cmp ebx, TOK_NEQ; jne .La32e_unsupported
2:  mov edi, HELPER_STR_EQ; call a32_emit_bl_helper
    cmp ebx, TOK_NEQ; jne .La32e_ret
    mov edi, 0xE2200001; call a32_emit32            # eor r0, r0, #1
    jmp .La32e_ret
1:  mov edi, ebx; mov esi, r13d; call a32_emit_binop; jmp .La32e_ret

.La32e_binary64:
    call a32_expr_a
    mov edi, 0xE92D0003; call a32_emit32            # push {r0, r1} (lhs)
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, ebx; mov esi, r13d; mov rdx, qword ptr [r12 + NODE_OFF_B]; call a32_fix_shift_cnt
    WORD_PAIR 0xE1A02000, 0xE1A03001  # mov r2, r0 (rhs lo) ; mov r3, r1 (rhs hi)
    mov edi, 0xE8BD0003; call a32_emit32  # pop {r0, r1} (lhs)
    mov edi, ebx; mov esi, r13d; call a32_emit_binop64; jmp .La32e_ret

.La32e_and:
    call a32_expr_a
    mov edi, 0xE3500000; call a32_word_b_eq
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    WORD_PAIR 0xE3500000, 0xE3A00000
    mov edi, 0x13A00001; call a32_emit32  # movne r0, #1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32e_ret

.La32e_or:
    call a32_expr_a
    mov edi, 0xE3500000; call a32_word_b_ne
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    WORD_PAIR 0xE3500000, 0xE3A00000
    mov edi, 0x13A00001; call a32_word_b_al
    mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32e_ret

.La32e_cast:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]       # src_ty
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]      # dst_ty
    mov edi, r15d; call a32_is_64; test eax, eax; jnz 1f
    # Narrowing or 32->32
    mov edi, r15d; call a32_emit_wrap; jmp .La32e_ret
1:  # dst is 64-bit: if src is already 64-bit, no-op; else widen
    mov edi, r14d; call a32_is_64; test eax, eax; jnz .La32e_ret
    cmp r14d, TY_I8;  je 2f
    cmp r14d, TY_I16; je 2f
    cmp r14d, TY_I32; je 2f
    mov edi, 0xE3A01000; call a32_emit32; jmp .La32e_ret # mov r1, #0
2:  mov edi, 0xE1A01FC0; call a32_emit32; jmp .La32e_ret # mov r1, r0, asr #31

.La32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .La32e_idx_str
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call a32_is_64; mov ecx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call a32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2; jmp .La32e_ret

.La32e_idx_str:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 1f
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; mov esi, TRAP_INDEX; call a32_emit_b_trap
1:  xor edi, edi; call a32_push                     # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    xor edi, edi; call a32_push                     # push ptr
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper # r0 = len
    mov edi, 2; call a32_pop                        # r2 = ptr
    mov edi, 1; call a32_pop                        # r1 = idx
    mov edi, 0xE1510000; call a32_emit32            # cmp r1, r0
    mov edi, CC_CS; mov esi, TRAP_INDEX; call a32_emit_b_trap
    mov edi, 0xE7D20001; call a32_emit32            # ldrb r0, [r2, r1]
    jmp .La32e_ret

.La32e_sb_len:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a32_var_type
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi
    test eax, VMETA_BYREF; jnz 1f
    call a32_lea_var; jmp 2f
1:  call a32_load_var
2:
    WORD_PAIR 0xE5900008, 0xE3A01000  # ldr r0, [r0, #8] ; mov r1, #0
    jmp .La32e_ret

.La32e_len:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_SB; je .La32e_sb_len
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    xor edi, edi; mov esi, eax; shr esi, 16; call a32_mov_imm32
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp .La32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper; jmp .La32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; xor esi, esi; call a32_load_var
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp .La32e_ret

.La32e_two_args:
    call a32_expr_a
    xor edi, edi; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32             # mov r1, r0
    xor edi, edi; call a32_pop
    mov edi, r14d; call a32_emit_bl_helper
    jmp .La32e_ret

.La32e_slice:
    call a32_expr_a
    xor edi, edi; call a32_push
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 1f
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; mov esi, TRAP_INDEX; call a32_emit_b_trap
1:  xor edi, edi; call a32_push
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    mov rdi, r14; call a32_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 2f
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; mov esi, TRAP_INDEX; call a32_emit_b_trap
2:  mov edi, 0xE1A02000; call a32_emit32            # mov r2, r0 (end)
    mov edi, 1; call a32_pop                        # start
    xor edi, edi; call a32_pop                      # string
    mov edi, HELPER_STR_SLICE; call a32_emit_bl_helper; jmp .La32e_ret

.La32e_builder:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov r14d, HELPER_SB_APPEND
    cmp ebx, BUILTIN_SB_APPEND; je .La32e_two_args
    mov r14d, HELPER_SB_APPEND_BYTE
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .La32e_two_args
    cmp ebx, BUILTIN_SB_APPEND_INT; je .La32e_sb_append_int
    mov r14d, HELPER_SB_TO_STR
    cmp ebx, BUILTIN_SB_TO_STR; je .La32e_string_unary
    call a32_expr_a
    cmp ebx, BUILTIN_SB_CLEAR; jne 1f
    WORD_PAIR 0xE3A01000, 0xE5801008  # mov r1, #0 ; str r1, [r0, #8]
    jmp .La32e_ret
1:  mov edi, 0xE5900008; call a32_emit32            # ldr r0, [r0, #8]
    cmp ebx, BUILTIN_VEC_LEN; jne 2f
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp .La32e_ret
2:  cmp ebx, BUILTIN_VEC_IS_EMPTY; jne .La32e_unsupported
    WORD_PAIR 0xE3500000, 0x03A00001  # cmp r0, #0 ; moveq r0, #1
    mov edi, 0x13A00000; call a32_emit32  # movne r0, #0
    jmp .La32e_ret

.La32e_sb_append_int:
    call a32_expr_a
    xor edi, edi; call a32_push                     # push sb ptr
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r13 + NODE_OFF_TYPE]
    mov edi, ebx; call a32_is_64; test eax, eax; jnz 1f
    mov edi, ebx; call a32_is_unsigned; test eax, eax; jnz 2f
    mov edi, 0xE1A01FC0; call a32_emit32; jmp 1f    # mov r1, r0, asr #31
2:  mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
1:
    WORD_PAIR 0xE1A02000, 0xE1A03001  # mov r2, r0 (val lo) ; mov r3, r1 (val hi)
    xor edi, edi; call a32_pop                      # pop r0 (sb ptr)
    mov edi, HELPER_SB_APPEND_INT; call a32_emit_bl_helper
    jmp .La32e_ret

.La32e_to_string:
    call a32_expr_a
    mov ebx, dword ptr [r12 + NODE_OFF_AUX]
    cmp ebx, TY_STR; je .La32e_ret
    cmp ebx, TY_BOOL; je .La32e_bool_string
    mov edi, ebx; call ty_is_int
    test eax, eax; jz .La32e_unsupported
    mov edi, ebx; call a32_is_unsigned; mov r14d, eax
    mov edi, ebx; call a32_is_64; test eax, eax; jnz 1f
    test r14d, r14d; jnz 2f
    mov edi, 0xE1A01FC0; call a32_emit32; jmp 1f    # mov r1, r0, asr #31
2:  mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
1:  mov edi, 2; mov esi, r14d; call a32_mov_imm32   # r2 = is_unsigned
    mov edi, HELPER_I64_TO_STR; call a32_emit_bl_helper; jmp .La32e_ret

.La32e_bool_string:
    # Share a single pair of NUL-terminated constants across all conversions.
    cmp qword ptr [rip + a32_bool_offset], -1; jne 1f
    lea rdi, [rip + .La32_bools]; mov esi, 10; call a32_add_rodata
    mov qword ptr [rip + a32_bool_offset], rax
1:  mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, dword ptr [rip + a32_bool_offset]; call a32_mov_abs
    mov edi, 0x02800005; call a32_emit32            # addeq r0, r0, #5
    jmp .La32e_ret

.La32e_method:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING; je .La32e_to_string
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; je .La32e_builder
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SLICE; je .La32e_slice
    mov r14d, HELPER_STR_STARTS
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_STARTS; je .La32e_two_args
    mov r14d, HELPER_STR_ENDS
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_ENDS; je .La32e_two_args
    mov r14d, HELPER_STR_TRIM
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM; je .La32e_string_unary
    mov r14d, HELPER_STR_LEN
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .La32e_unsupported
.La32e_string_unary:
    call a32_expr_a
    mov edi, r14d; call a32_emit_bl_helper; jmp .La32e_ret

# --- Calls & Builtins ---
.La32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_PRINT, .La32c_print
    CASE ebx, BUILTIN_PRINTLN, .La32c_println
    CASE ebx, BUILTIN_PANIC, .La32c_panic
    CASE ebx, BUILTIN_ASSERT, .La32c_assert
    CASE ebx, BUILTIN_STR_EQ, .La32c_str_eq
    CASE ebx, BUILTIN_MEM_READ, .La32c_mrd64
    CASE ebx, BUILTIN_MEM_READ8, .La32c_mrd8
    CASE ebx, BUILTIN_MEM_READ16, .La32c_mrd16
    CASE ebx, BUILTIN_MEM_READ32, .La32c_mrd32
    CASE ebx, BUILTIN_MEM_WRITE, .La32c_mwr64
    CASE ebx, BUILTIN_MEM_WRITE8, .La32c_mwr8
    CASE ebx, BUILTIN_MEM_WRITE16, .La32c_mwr16
    CASE ebx, BUILTIN_MEM_WRITE32, .La32c_mwr32
    CASE ebx, BUILTIN_ADDR_OF, .La32c_addr_of
    CASE ebx, BUILTIN_FN_PTR, .La32c_fn_ptr
    CASE ebx, BUILTIN_ASM, .La32c_asm
    CASE ebx, BUILTIN_FS_WRITE_FILE, .La32c_fs_write_file
    CASE ebx, BUILTIN_FS_READ_BYTES, .La32c_fs_read_bytes
    CASE ebx, BUILTIN_FS_WRITE_BYTES, .La32c_fs_write_bytes
    CASE ebx, BUILTIN_FS_WRITE_EXEC, .La32c_fs_write_exec
    CASE ebx, BUILTIN_FS_EXISTS, .La32c_fs_exists
    CASE ebx, BUILTIN_FS_IS_FILE, .La32c_fs_is_file
    CASE ebx, BUILTIN_FS_IS_DIR, .La32c_fs_is_dir
    CASE ebx, BUILTIN_FS_FILE_SIZE, .La32c_fs_file_size
    CASE ebx, BUILTIN_FS_RENAME, .La32c_fs_rename
    CASE ebx, BUILTIN_FS_RMDIR, .La32c_fs_rmdir
    CASE ebx, BUILTIN_FS_REMOVE, .La32c_fs_remove
    CASE ebx, BUILTIN_FS_MKDIR, .La32c_fs_mkdir
    CASE ebx, BUILTIN_OS_CHDIR, .La32c_os_chdir
    CASE ebx, BUILTIN_OS_NOW_MS, .La32c_os_now_ms
    CASE ebx, BUILTIN_OS_SLEEP_MS, .La32c_sleep_ms
    CASE ebx, BUILTIN_OS_PID, .La32c_os_pid
    CASE ebx, BUILTIN_OS_ARGC, .La32c_os_argc
    CASE ebx, BUILTIN_OS_ARG_STR, .La32c_os_arg_str
    CASE ebx, BUILTIN_OS_EXIT, .La32c_os_exit
    CASE ebx, BUILTIN_OS_EXEC, .La32c_os_exec
    SWITCH_END

    # User function call: reserve outgoing stack area, evaluate args left-to-right
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .La32e_unsupported
    mov r14, rbx; shl r14, FN_SHIFT; add r14, qword ptr [rip + g_fns]
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .La32e_unsupported
    # Pass 1: count total 4-byte outgoing slots
    xor r15d, r15d
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 1f
    inc r15d
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
2:  cmp r13, -1; je 3f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movzx esi, dl
    cmp esi, TY_SLICE_BASE; jb 21f
    cmp esi, TY_ARRAY_BASE + 16; jae 21f
    add r15d, 2; jmp 22f
21: mov edi, edx; call a32_is_64
    test eax, eax; jz 23f
    add r15d, 2; jmp 22f
23: inc r15d
22: mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]; jmp 2b
3:  shl r15d, 2                                     # r15d = outgoing bytes
    test r15d, r15d; jz 4f
    cmp r15d, 256; jae 30f
    mov edi, 0xE24DD000; or edi, r15d; call a32_emit32 # sub sp, sp, #bytes
    jmp 4f
30: mov edi, 12; mov esi, r15d; call a32_mov_imm32
    mov edi, 0xE04DD00C; call a32_emit32            # sub sp, sp, r12
4:  # Pass 2: store sret ptr (if any) at [sp], then evaluate args left-to-right
    xor ecx, ecx
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 40f
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a32_lea_var
    xor edi, edi; xor esi, esi; call a32_store_sp_off
    mov ecx, 4
40: mov r14d, ecx                                   # r14d = cur_off
    mov r13, qword ptr [r12 + NODE_OFF_A]
41: cmp r13, -1; je 5f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movzx esi, dl
    cmp esi, TY_ARRAY_BASE; jb 42f
    cmp esi, TY_ARRAY_BASE + 16; jae 42f
    push rdx
    mov edi, dword ptr [rax + NODE_OFF_SYM]; xor esi, esi; call a32_lea_var
    xor edi, edi; mov esi, r14d; call a32_store_sp_off
    pop rdx
    xor edi, edi; mov esi, edx; shr esi, 16; call a32_mov_imm32
    xor edi, edi; lea esi, [r14d + 4]; call a32_store_sp_off
    add r14d, 8; jmp 45f
42: cmp esi, TY_SLICE_BASE; jb 43f
    cmp esi, TY_ARRAY_BASE; jae 43f
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    push rax
    mov edi, eax; xor esi, esi; call a32_load_var
    xor edi, edi; mov esi, r14d; call a32_store_sp_off
    pop rax
    lea edi, [eax + 1]; xor esi, esi; call a32_load_var
    xor edi, edi; lea esi, [r14d + 4]; call a32_store_sp_off
    add r14d, 8; jmp 45f
43: push rdx
    mov rdi, r13; call a32_emit_expr
    pop rdi; call a32_is_64; test eax, eax; jnz 44f
    xor edi, edi; mov esi, r14d; call a32_store_sp_off
    add r14d, 4; jmp 45f
44: xor edi, edi; mov esi, r14d; call a32_store_sp_off
    mov edi, 1; lea esi, [r14d + 4]; call a32_store_sp_off
    add r14d, 8
45: mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]; jmp 41b
5:  mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB000000; call a32_emit32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    test r15d, r15d; jz .La32e_ret
    cmp r15d, 256; jae 6f
    mov edi, 0xE28DD000; or edi, r15d; call a32_emit32
    jmp .La32e_ret
6:  mov edi, 12; mov esi, r15d; call a32_mov_imm32
    mov edi, 0xE08DD00C; call a32_emit32
    jmp .La32e_ret

.La32c_print:
    xor r14d, r14d; jmp 1f
.La32c_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je 3f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov rdi, r13; call a32_emit_expr
    cmp r15d, TY_STR;  je 21f
    cmp r15d, TY_BOOL; je 22f
    cmp r15d, TY_U64;  je 23f
    cmp r15d, TY_I64;  je 24f
    mov edi, r15d; call a32_is_unsigned; test eax, eax; jnz 25f
    mov edi, 0xE1A01FC0; call a32_emit32            # mov r1, r0, asr #31
24: mov edi, HELPER_PRINT_I64;  call a32_emit_bl_helper; jmp 3f
25: mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
23: mov edi, HELPER_PRINT_U64;  call a32_emit_bl_helper; jmp 3f
21: mov edi, HELPER_PRINT_STR;  call a32_emit_bl_helper; jmp 3f
22: mov edi, HELPER_PRINT_BOOL; call a32_emit_bl_helper
3:  test r14d, r14d; jz .La32e_ret
    mov edi, HELPER_PRINT_NL; call a32_emit_bl_helper
    jmp .La32e_ret

.La32c_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call a32_emit_expr
    mov edi, HELPER_PRINT_STR; call a32_emit_bl_helper
    mov edi, HELPER_PRINT_NL;  call a32_emit_bl_helper
1:  mov edi, 0xE3A00000; call a32_emit32
    mov edi, HELPER_TRAP; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_assert:
    call a32_expr_a
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; xor esi, esi; call a32_emit_b_trap; jmp .La32e_ret

.La32c_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr; xor edi, edi; call a32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32
    xor edi, edi; call a32_pop
    mov edi, HELPER_STR_EQ; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_mrd64: mov r14d, TY_I64; jmp .La32c_mrd
.La32c_mrd8:  mov r14d, TY_U8;  jmp .La32c_mrd
.La32c_mrd16: mov r14d, TY_U16; jmp .La32c_mrd
.La32c_mrd32: mov r14d, TY_U32
.La32c_mrd:
    call a32_expr_a
    mov edi, 0xE1A02000; call a32_emit32
    mov edi, r14d; call a32_load_r2
    jmp .La32e_ret

.La32c_mwr64: mov r14d, TY_I64; jmp .La32c_mwr
.La32c_mwr8:  mov r14d, TY_U8;  jmp .La32c_mwr
.La32c_mwr16: mov r14d, TY_U16; jmp .La32c_mwr
.La32c_mwr32: mov r14d, TY_U32
.La32c_mwr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr; xor edi, edi; call a32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r15; call a32_emit_expr
    cmp r14d, TY_I64; jne 1f
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov edi, r15d; call a32_is_64; test eax, eax; jnz 1f
    mov edi, r15d; call a32_is_unsigned; test eax, eax; jnz 2f
    cmp r15d, TY_BOOL; je 2f
    cmp r15d, TY_PTR; je 2f
    mov edi, 0xE1A01FC0; call a32_emit32; jmp 1f    # mov r1, r0, asr #31
2:  mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
1:  mov edi, 2; call a32_pop
    mov edi, r14d; call a32_store_r2; jmp .La32e_ret

.La32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    # A field carries an offset, not a variable id. Fold nested offsets
    # before resolving the base address. Never load the field value.
    xor r14d, r14d
.La32c_ao_base:
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_FIELD; jne 1f
    add r14d, dword ptr [r13 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r13 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    jmp .La32c_ao_base
1:  cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX; je .La32c_ao_index
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IDENT; jne .La32e_unsupported
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; call a32_var_type
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    xor esi, esi
    test eax, VMETA_BYREF; jnz 2f
    cmp al, TY_SLICE_BASE; jb 1f
    cmp al, TY_ARRAY_BASE; jb 2f
1:  call a32_lea_var; jmp .La32c_ao_offset
2:  call a32_load_var; jmp .La32c_ao_offset
.La32c_ao_index:
    # Evaluate the index once. Taking a one-past address is allowed.
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, dword ptr [r13 + NODE_OFF_AUX]
    cmp esi, TY_STR; je 1f
    xor edx, edx; xor ecx, ecx
    call a32_emit_elem_addr
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    jmp .La32c_ao_offset
1:  mov esi, 2; call a32_load_var
    mov edi, 0xE0800002; call a32_emit32            # add r0, r0, r2
.La32c_ao_offset:
    test r14d, r14d; jz 1f
    mov edi, 3; mov esi, r14d; call a32_mov_imm32
    mov edi, 0xE0800003; call a32_emit32            # add r0, r0, r3
1:  mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp .La32e_ret

.La32c_fn_ptr:
    xor edi, edi; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call a32_mov_abs
    mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp .La32e_ret

.La32c_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .La32_s_nop]; call slice_eq_cstr
    test eax, eax; jz 1f
    mov edi, 0xE320F000; call a32_emit32; jmp .La32e_ret # nop
1:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .La32_s_wfi]; call slice_eq_cstr
    test eax, eax; jz 2f
    mov edi, 0xE320F003; call a32_emit32; jmp .La32e_ret # wfi
2:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .La32_s_dmb]; call slice_eq_cstr
    test eax, eax; jz .La32e_ret
    mov edi, 0xF57FF05F; call a32_emit32; jmp .La32e_ret # dmb sy

.La32c_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_argc:
    mov edi, HELPER_OS_ARGC; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_arg_str:
    call a32_expr_a
    mov edi, HELPER_OS_ARG; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_sleep_ms:
    call a32_expr_a
    mov edi, HELPER_OS_MISC; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_pid:
    WORDS
    .long 0xE1A0C007         # mov r12, r7
    .long 0xE3A07014         # SYS_getpid = 20
    .long 0xEF000000         # svc #0
    .long 0xE1A0700C         # mov r7, r12
    .long 0xE3A01000         # mov r1, #0
    WORDS_END
    jmp .La32e_ret

.La32c_os_exit:
    call a32_expr_a
    WORD_PAIR 0xE3A070F8, 0xEF000000  # mov r7, #248 ; svc #0
    jmp .La32e_ret

.La32c_os_exec:
    call a32_expr_a
    mov edi, HELPER_OS_EXEC; call a32_emit_bl_helper
    mov edi, 0xE1A01FC0; call a32_emit32            # mov r1, r0, asr #31
    jmp .La32e_ret

.La32c_fs_exists:
    call a32_expr_a
    mov edi, HELPER_FS_EXISTS; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_fs_is_file:
    mov r14d, 0x8000; jmp .La32c_stat            # S_IFREG
.La32c_fs_is_dir:
    mov r14d, 0x4000; jmp .La32c_stat            # S_IFDIR
.La32c_fs_file_size:
    xor r14d, r14d
.La32c_stat:
    call a32_expr_a
    test r14d, r14d; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 3; call a32_lea_var
1:  mov edi, 2; mov esi, r14d; call a32_mov_imm32
    mov edi, HELPER_FS_STAT_OP; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_fs_write_file:
.La32c_fs_rename:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr
    xor edi, edi; call a32_push
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r13 + NODE_OFF_NEXT]; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0 (new path or data)
    xor edi, edi; call a32_pop                      # r0 = old path
    cmp ebx, BUILTIN_FS_RENAME; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call a32_lea_var
    mov edi, HELPER_FS_WRITE_FILE; call a32_emit_bl_helper; jmp .La32e_ret
1:  mov r14d, 38; jmp .La32c_path_call             # SYS_rename
.La32c_fs_remove:
    mov r14d, 10; jmp .La32c_path                  # SYS_unlink
.La32c_fs_rmdir:
    mov r14d, 40; jmp .La32c_path                  # SYS_rmdir
.La32c_os_chdir:
    mov r14d, 12; jmp .La32c_path                  # SYS_chdir
.La32c_fs_mkdir:
    mov r14d, 39                                   # SYS_mkdir
.La32c_path:
    call a32_expr_a
    cmp r14d, 39; jne .La32c_path_call
    mov edi, 1; mov esi, 0755; call a32_mov_imm32
.La32c_path_call:
    mov edi, 2; mov esi, r14d; call a32_mov_imm32
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 3; call a32_lea_var
    mov edi, HELPER_FS_PATH_OP; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; xor esi, esi; call a32_load_var; xor edi, edi; call a32_push
    lea edi, [ebx + 1]; xor esi, esi; call a32_load_var; xor edi, edi; call a32_push
    pop r12; pop rbx; ret
1:  shr ecx, 16; mov r12d, ecx
    mov edi, ebx; xor esi, esi; call a32_lea_var; xor edi, edi; call a32_push
    xor edi, edi; mov esi, r12d; call a32_mov_imm32; xor edi, edi; call a32_push
    pop r12; pop rbx; ret

.La32c_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr; xor edi, edi; call a32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .La32c_push_u8buf
    mov edi, 2; call a32_pop                        # r2 = cap
    mov edi, 1; call a32_pop                        # r1 = ptr
    xor edi, edi; call a32_pop                      # r0 = path
    mov edi, 0xE3A03000; call a32_emit32            # mov r3, #0 (read)
    mov edi, HELPER_FS_RAW_IO; call a32_emit_bl_helper
    mov edi, 0xE1A01FC0; call a32_emit32            # mov r1, r0, asr #31
    jmp .La32e_ret

.La32c_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.La32c_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr; xor edi, edi; call a32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .La32c_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a32_emit_expr # r1:r0 = len
    mov edi, 2; call a32_pop                        # r2 = cap
    WORD_PAIR 0xE3510000, 0xB3A02000  # cmp r1, #0 ; movlt r2, #0
    WORD_PAIR 0x01500002, 0x31A02000  # cmpeq r0, r2 ; movlo r2, r0
    mov edi, 1; call a32_pop                        # r1 = ptr
    xor edi, edi; call a32_pop                      # r0 = path
    mov edi, 3; mov esi, r15d; call a32_mov_imm32   # r3 = mode
    mov edi, HELPER_FS_RAW_IO; call a32_emit_bl_helper
    mov edi, 0xE1A01FC0; call a32_emit32            # mov r1, r0, asr #31
    jmp .La32e_ret
.La32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.La32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

