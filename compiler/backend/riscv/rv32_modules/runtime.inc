# compiler/backend/riscv/rv32_modules/runtime.inc — RV32IM Linux runtime helpers & rodata
# --- RV32IM Runtime Helpers (Linux RV32 syscalls: write=64, exit_group=94) ---
r32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    bt rbx, HELPER_SB_APPEND; jc 1f
    bt rbx, HELPER_STR_CONCAT; jnc 2f
1:  bts rbx, HELPER_STR_LEN
    jmp 3f
2:  test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jnz 3f
    bt rbx, HELPER_SB_TO_STR; jc 3f
    bt rbx, HELPER_STR_SLICE; jc 3f
    bt rbx, HELPER_STR_TRIM; jc 3f
    bt rbx, HELPER_I64_TO_STR; jnc 4f
3:  bts rbx, HELPER_STR_ALLOC
4:  bt rbx, HELPER_PRINT_I64; jc 5f
    bt rbx, HELPER_PRINT_U64; jc 5f
    bt rbx, HELPER_I64_TO_STR; jc 5f
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz 6f
5:  bts rbx, R32_HELPER_DIVMOD64
6:  bt rbx, R32_HELPER_MUL64; jc 7f
    bt rbx, R32_HELPER_DIVMOD64; jnc 8f
7:  bts rbx, HELPER_TRAP
8:  mov qword ptr [rip + g_used_helpers], rbx
    call r32_emit_strings

    # --- R32_HELPER_MUL64(a1:a0=a, a3:a2=b, a4=mode: 0=signed,1=unsigned,2=wrap,bit3=saturate) -> a1:a0 ---
    bt rbx, R32_HELPER_MUL64; jnc .Lr32h_divmod64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + R32_HELPER_MUL64 * 8], rax
    RV32_ADDI R32_T5, R32_A4, 0                  # t5 = mode
    RV_I 0x13, 7, R32_T0, R32_T5, 3
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero; push rax # [1] not signed
    RV_R 0x33, 4, 0, R32_T5, R32_A1, R32_A3 # xor t5, a1, a3
    # abs(a)
    mov edi, 5; mov esi, R32_A1; call r32_branch_zero; push rax
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    # abs(b)
    mov edi, 5; mov esi, R32_A3; call r32_branch_zero; push rax
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A2
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A2
    RV32_SUB R32_A3, R32_ZERO, R32_A3
    RV32_SUB R32_A3, R32_A3, R32_T1
    RV32_ADDI R32_A2, R32_T0, 0
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    # t5 = (sign_bit) | 4
    mov edi, R32_T0; mov esi, 0x80000000; call r32_li
    RV_R 0x33, 7, 0, R32_T5, R32_T5, R32_T0
    RV_I 0x13, 6, R32_T5, R32_T5, 4
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1]
    # Unsigned 64x64 -> lo64 in t1:t0, overflow-nonzero flag in t4
    WORDS
    RV_R 0x33, 0, 1, R32_T0, R32_A0, R32_A2 # mul t0, a0, a2
    RV_R 0x33, 3, 1, R32_T1, R32_A0, R32_A2 # mulhu t1, a0, a2
    RV_R 0x33, 0, 1, R32_T2, R32_A0, R32_A3 # mul t2, a0, a3
    RV_R 0x33, 3, 1, R32_T4, R32_A0, R32_A3 # mulhu t4, a0, a3
    RV32_ADD R32_T1, R32_T1, R32_T2
    RV_R 0x33, 3, 0, R32_T3, R32_T1, R32_T2 # carry
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_T3
    RV_R 0x33, 0, 1, R32_T2, R32_A1, R32_A2 # mul t2, a1, a2
    RV_R 0x33, 3, 1, R32_T3, R32_A1, R32_A2 # mulhu t3, a1, a2
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_T3
    RV32_ADD R32_T1, R32_T1, R32_T2
    RV_R 0x33, 3, 0, R32_T3, R32_T1, R32_T2
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_T3
    # If a1 != 0 && a3 != 0 -> t4 |= a3
    RV32_B 0, R32_A1, R32_ZERO, 8
    RV_R 0x33, 6, 0, R32_T4, R32_T4, R32_A3
    # Wrap (t5 == 2)?
    RV32_ADDI R32_T2, R32_ZERO, 2
    WORDS_END
    mov edi, 0; mov esi, R32_T5; mov edx, R32_T2; call r32_emit_b_long; push rax # [2] wrap done
    # Checked: trap if t4 != 0
    mov edi, 1; mov esi, R32_T4; call r32_branch_zero; push rax # [3] trap
    # Unsigned (t5 & 4 == 0)?
    RV_I 0x13, 7, R32_T2, R32_T5, 4
    mov edi, 0; mov esi, R32_T2; call r32_branch_zero; push rax # [4] unsigned done
    # Signed: neg_sign (t5 < 0)?
    mov edi, 4; mov esi, R32_T5; call r32_branch_zero; push rax # [5] neg
    # Positive signed result: trap if t1 < 0
    mov edi, 4; mov esi, R32_T1; call r32_branch_zero; push rax # [6] trap
    call r32_emit_j_ph; push rax                                                  # [7] done
    pop r15; pop r14; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [5]
    # Negative signed result: negate t1:t0; valid iff t1 < 0 || (t0|t1) == 0
    WORDS
    RV32_SUB R32_T2, R32_ZERO, R32_T0
    RV_R 0x33, 3, 0, R32_T3, R32_ZERO, R32_T0
    RV32_SUB R32_T1, R32_ZERO, R32_T1
    RV32_SUB R32_T1, R32_T1, R32_T3
    RV32_ADDI R32_T0, R32_T2, 0
    WORDS_END
    mov edi, 4; mov esi, R32_T1; call r32_branch_zero; push rax # [8] done
    RV_R 0x33, 6, 0, R32_T3, R32_T0, R32_T1
    mov edi, 0; mov esi, R32_T3; call r32_branch_zero; push rax # [9] done (0)
    # Trap
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j        # [6]
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [3]
    RV_I 0x13, 7, R32_T0, R32_A4, 8 # saturating?
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero; push rax
    RV32_ADDI R32_A0, R32_ZERO, 0                # (TRAP_OVERFLOW - 1) << 30
    mov edi, HELPER_TRAP; call r32_emit_call_helper
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV_I 0x13, 5, R32_T0, R32_T5, 0x41F # srai t0, t5, 31
    RV_I 0x13, 4, R32_T0, R32_T0, -1 # not t0, t0
    mov edi, R32_T1; mov esi, 0x80000000; call r32_li
    WORDS
    RV_R 0x33, 4, 0, R32_T1, R32_T0, R32_T1
    RV_I 0x13, 7, R32_T2, R32_A4, 1 # unsigned?
    RV_B 0, R32_T2, R32_ZERO, 8
    RV32_ADDI R32_T1, R32_ZERO, -1
    WORDS_END
    # Done
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j              # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j              # [8]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j        # [7]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j              # [4]
    pop rdi                                                                       # discard [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j              # [2]
    WORDS
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T1, 0
    .long 0x00008067
    WORDS_END

    # --- R32_HELPER_DIVMOD64(a1:a0=a, a3:a2=b, a4=flags) -> a1:a0=q/r (also a3:a2=urem when quot) ---
    # flags: bit0=unsigned, bit1=want_rem, bit2=no_ovf
.Lr32h_divmod64:
    bt rbx, R32_HELPER_DIVMOD64; jnc .Lr32h_sh64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + R32_HELPER_DIVMOD64 * 8], rax
    RV_R 0x33, 6, 0, R32_T0, R32_A2, R32_A3
    mov edi, 0; mov esi, R32_T0; call r32_branch_zero; mov r14, rax # [trap_div0]
    WORDS
    RV32_ADDI R32_A5, R32_ZERO, 0 # a5 = q_neg
    RV32_ADDI R32_A6, R32_ZERO, 0 # a6 = r_neg
    RV_I 0x13, 7, R32_T0, R32_A4, 1
    WORDS_END
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero; push rax # [1] unsigned
    # Signed: check i64.MIN / -1 when !(a4 & 6)
    RV_I 0x13, 7, R32_T0, R32_A4, 6
    mov edi, 1; mov esi, R32_T0; call r32_branch_zero; push rax # [1b]
    mov edi, 1; mov esi, R32_A0; call r32_branch_zero; push rax
    mov edi, R32_T0; mov esi, 0x80000000; call r32_li
    mov edi, 1; mov esi, R32_A1; mov edx, R32_T0; call r32_emit_b_long; push rax
    RV32_ADDI R32_T0, R32_ZERO, -1
    mov edi, 1; mov esi, R32_A2; mov edx, R32_T0; call r32_emit_b_long; push rax
    mov edi, 0; mov esi, R32_A3; mov edx, R32_T0; call r32_emit_b_long; mov r15, rax # [trap_ovf]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1b]
    # Negate a if a1 < 0
    mov edi, 5; mov esi, R32_A1; call r32_branch_zero; push rax
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
    RV_I 0x13, 4, R32_A5, R32_A5, 1
    RV32_ADDI R32_A6, R32_ZERO, 1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    # Negate b if a3 < 0
    mov edi, 5; mov esi, R32_A3; call r32_branch_zero; push rax
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A2
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A2
    RV32_SUB R32_A3, R32_ZERO, R32_A3
    RV32_SUB R32_A3, R32_A3, R32_T1
    RV32_ADDI R32_A2, R32_T0, 0
    RV_I 0x13, 4, R32_A5, R32_A5, 1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1]
    # Unsigned 64-step restoring division: t1:t0 = rem, t2 = rem_carry (bit64), t3 = 64, a1:a0 = dividend->quot
    WORDS
    RV32_ADDI R32_T0, R32_ZERO, 0
    RV32_ADDI R32_T1, R32_ZERO, 0
    RV32_ADDI R32_T3, R32_ZERO, 64
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    # Shift (t2:t1:t0:a1:a0) left by 1
    WORDS
    RV_I 0x13, 5, R32_T2, R32_T1, 31 # srli t2, t1, 31 (65th bit)
    RV_I 0x13, 5, R32_T4, R32_T0, 31
    RV_I 0x13, 1, R32_T1, R32_T1, 1
    RV_R 0x33, 6, 0, R32_T1, R32_T1, R32_T4
    RV_I 0x13, 5, R32_T4, R32_A1, 31
    RV_I 0x13, 1, R32_T0, R32_T0, 1
    RV_R 0x33, 6, 0, R32_T0, R32_T0, R32_T4
    RV_I 0x13, 5, R32_T4, R32_A0, 31
    RV_I 0x13, 1, R32_A1, R32_A1, 1
    RV_R 0x33, 6, 0, R32_A1, R32_A1, R32_T4
    RV_I 0x13, 1, R32_A0, R32_A0, 1
    WORDS_END
    # Compare (t2:t1:t0) >=u (0:a3:a2): if t2 != 0 -> ge; else if t1 <u a3 -> skip; else if t1 == a3 && t0 <u a2 -> skip
    mov edi, 1; mov esi, R32_T2; call r32_branch_zero; push rax # [ge1]
    mov edi, 6; mov esi, R32_T1; mov edx, R32_A3; call r32_emit_b_long; push rax   # [skip1]
    mov edi, 1; mov esi, R32_T1; mov edx, R32_A3; call r32_emit_b_long; push rax   # [ge2]
    mov edi, 6; mov esi, R32_T0; mov edx, R32_A2; call r32_emit_b_long; push rax   # [skip2]
    # Patch ge1 & ge2 to subtract block
    pop r8                                       # [skip2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [ge2]
    pop r9                                       # [skip1]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [ge1]
    push r9; push r8
    # Subtract: t1:t0 -= a3:a2; a0 |= 1
    WORDS
    RV_R 0x33, 3, 0, R32_T4, R32_T0, R32_A2
    RV32_SUB R32_T0, R32_T0, R32_A2
    RV32_SUB R32_T1, R32_T1, R32_A3
    RV32_SUB R32_T1, R32_T1, R32_T4
    RV_I 0x13, 6, R32_A0, R32_A0, 1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [skip2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [skip1]
    RV32_ADDI R32_T3, R32_T3, -1
    mov edi, 1; mov esi, R32_T3; call r32_branch_zero
    mov edi, eax; mov esi, r13d; call r32_patch_j
    # Select quot vs rem
    RV_I 0x13, 7, R32_T4, R32_A4, 2
    mov edi, 1; mov esi, R32_T4; call r32_branch_zero; push rax # [2] want_rem
    # Return quot in a1:a0 and unsigned rem in a3:a2
    RV32_ADDI R32_A2, R32_T0, 0
    RV32_ADDI R32_A3, R32_T1, 0
    mov edi, 0; mov esi, R32_A5; call r32_branch_zero; push rax # [3] done
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
    WORDS_END
    call r32_emit_j_ph; push rax                                                   # [4] done
    pop r13                                                                        # [4]
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [2]
    RV32_ADDI R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_T1, 0
    mov edi, 0; mov esi, R32_A6; call r32_branch_zero; push rax # [5] done
    WORDS
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [5]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [3]
    pop rdi                                                                        # discard [2]
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j         # [4]
    mov edi, 0x00008067; call r32_emit32
    # Trap div0 -> TRAP_DIV0 (kind-1 = 2 -> 0x80000000)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A0; mov esi, 0x80000000; call r32_li
    mov edi, HELPER_TRAP; call r32_emit_call_helper
    # Trap min/-1 -> TRAP_OVERFLOW (kind-1 = 0 -> 0)
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    RV32_ADDI R32_A0, R32_ZERO, 0
    mov edi, HELPER_TRAP; call r32_emit_call_helper

    # --- R32_HELPER_SH64(a1:a0=val, a2=cnt 0..63, a4=mode: 0=shl,1=sra,2=srl) -> a1:a0 ---
.Lr32h_sh64:
    bt rbx, R32_HELPER_SH64; jnc .Lr32h_affixes
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + R32_HELPER_SH64 * 8], rax
    WORDS
    RV32_B 1, R32_A2, R32_ZERO, 8
    .long 0x00008067
    RV32_ADDI R32_T0, R32_ZERO, 32
    WORDS_END
    mov edi, 1; mov esi, R32_A4; call r32_branch_zero; push rax # [1] not shl
    mov edi, 5; mov esi, R32_A2; mov edx, R32_T0; call r32_emit_b_long; push rax   # cnt >= 32
    WORDS
    RV32_SUB R32_T1, R32_T0, R32_A2 # 32 - cnt
    RV_R 0x33, 1, 0, R32_A1, R32_A1, R32_A2 # sll a1, a1, a2
    RV_R 0x33, 5, 0, R32_T2, R32_A0, R32_T1 # srl t2, a0, t1
    RV_R 0x33, 6, 0, R32_A1, R32_A1, R32_T2 # or a1, a1, t2
    RV_R 0x33, 1, 0, R32_A0, R32_A0, R32_A2 # sll a0, a0, a2
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV32_SUB R32_T1, R32_A2, R32_T0
    RV_R 0x33, 1, 0, R32_A1, R32_A0, R32_T1 # sll a1, a0, t1
    RV32_ADDI R32_A0, R32_ZERO, 0
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [1]
    RV32_ADDI R32_T2, R32_ZERO, 2
    mov edi, 1; mov esi, R32_A4; mov edx, R32_T2; call r32_emit_b_long; push rax   # [2] signed sra
    mov edi, 5; mov esi, R32_A2; mov edx, R32_T0; call r32_emit_b_long; push rax
    WORDS
    RV32_SUB R32_T1, R32_T0, R32_A2
    RV_R 0x33, 5, 0, R32_A0, R32_A0, R32_A2 # srl a0, a0, a2
    RV_R 0x33, 1, 0, R32_T2, R32_A1, R32_T1 # sll t2, a1, t1
    RV_R 0x33, 6, 0, R32_A0, R32_A0, R32_T2 # or a0, a0, t2
    RV_R 0x33, 5, 0, R32_A1, R32_A1, R32_A2 # srl a1, a1, a2
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV32_SUB R32_T1, R32_A2, R32_T0
    RV_R 0x33, 5, 0, R32_A0, R32_A1, R32_T1 # srl a0, a1, t1
    RV32_ADDI R32_A1, R32_ZERO, 0
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j               # [2]
    mov edi, 5; mov esi, R32_A2; mov edx, R32_T0; call r32_emit_b_long; push rax
    WORDS
    RV32_SUB R32_T1, R32_T0, R32_A2
    RV_R 0x33, 5, 0, R32_A0, R32_A0, R32_A2 # srl a0, a0, a2
    RV_R 0x33, 1, 0, R32_T2, R32_A1, R32_T1 # sll t2, a1, t1
    RV_R 0x33, 6, 0, R32_A0, R32_A0, R32_T2 # or a0, a0, t2
    RV_R 0x33, 5, 0x20, R32_A1, R32_A1, R32_A2 # sra a1, a1, a2
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV32_SUB R32_T1, R32_A2, R32_T0
    RV_R 0x33, 5, 0x20, R32_A0, R32_A1, R32_T1 # sra a0, a1, t1
    RV_I 0x13, 5, R32_A1, R32_A1, 0x41F # srai a1, a1, 31
    .long 0x00008067
    WORDS_END

.Lr32h_affixes:

    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS
    jz 1f
    call riscv_emit_str_affixes
1:
    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lr32h_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    RV_I 0x13, 0, R32_A1, R32_A0, 0
    RV_I 0x13, 0, R32_A2, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, R32_T0, R32_A1, R32_A2
    RV_I 0x03, 4, R32_T1, R32_T0, 0
    RV_B 0, R32_T1, R32_ZERO, 12
    RV_I 0x13, 0, R32_A2, R32_A2, 1
    WORDS_END
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    WORDS
    RV_I 0x13, 0, R32_A0, 0, 1
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_NL()
.Lr32h_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lr32h_i32
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    WORDS
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_I 0x13, 0, R32_T0, 0, 10
    RV_S 0x23, 0, R32_SP, R32_T0, 0
    RV_I 0x13, 0, R32_A0, 0, 1
    RV_I 0x13, 0, R32_A1, R32_SP, 0
    RV_I 0x13, 0, R32_A2, 0, 1
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, R32_SP, R32_SP, 16
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_I64 & HELPER_PRINT_U64 (64-bit decimal in a1:a0)
.Lr32h_i32:
    bt rbx, HELPER_PRINT_I64; jc 1f
    bt rbx, HELPER_PRINT_U64; jnc .Lr32h_bool
1:  bt rbx, HELPER_PRINT_I64; jnc 2f
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    RV32_ADDI R32_A2, R32_ZERO, 0                # signed
    bt rbx, HELPER_PRINT_U64; jnc 3f
    call r32_emit_j_ph; push rax
2:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    RV32_ADDI R32_A2, R32_ZERO, 1                # unsigned
    bt rbx, HELPER_PRINT_I64; jnc 3f
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
3:
    WORDS
    RV32_ADDI R32_SP, R32_SP, -48
    RV32_SW R32_RA, R32_SP, 44
    RV32_SW R32_S1, R32_SP, 40
    RV32_SW R32_S2, R32_SP, 36
    RV32_ADDI R32_S1, R32_SP, 32 # s1 = cursor at end of 32B buf
    RV32_ADDI R32_S2, R32_ZERO, 0 # s2 = is_neg
    RV32_B 1, R32_A2, R32_ZERO, 32
    RV32_B 5, R32_A1, R32_ZERO, 28
    RV32_ADDI R32_S2, R32_ZERO, 1
    RV32_SUB R32_T0, R32_ZERO, R32_A0
    RV_R 0x33, 3, 0, R32_T1, R32_ZERO, R32_A0
    RV32_SUB R32_A1, R32_ZERO, R32_A1
    RV32_SUB R32_A1, R32_A1, R32_T1
    RV32_ADDI R32_A0, R32_T0, 0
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
    RV32_ADDI R32_A2, R32_SP, 32
    RV32_SUB R32_A2, R32_A2, R32_S1
    RV32_ADDI R32_A1, R32_S1, 0
    RV32_ADDI R32_A0, R32_ZERO, 1
    RV32_ADDI R32_A7, R32_ZERO, 64
    .long 0x00000073
    RV32_LW R32_S2, R32_SP, 36
    RV32_LW R32_S1, R32_SP, 40
    RV32_LW R32_RA, R32_SP, 44
    RV32_ADDI R32_SP, R32_SP, 48
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_BOOL
.Lr32h_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lr32h_panic
    lea rdi, [rip + .Lr32_s_true];  mov esi, 4; call r32_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lr32_s_false]; mov esi, 5; call r32_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, R32_A0; call r32_branch_zero; mov r13, rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 4
    call r32_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r15d; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 5
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV_I 0x13, 0, R32_A0, 0, 1
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    .long 0x00008067
    WORDS_END

    # HELPER_PANIC(a0=msg)
.Lr32h_panic:
    bt rbx, HELPER_PANIC; jnc .Lr32h_trap
    lea rdi, [rip + .Lr32_s_panic]; mov esi, 14; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    RV_I 0x13, 0, R32_S1, R32_A0, 0
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    WORDS
    RV_I 0x13, 0, R32_A2, 0, 14
    RV_I 0x13, 0, R32_A0, 0, 2
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, R32_A2, 0, 0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, R32_T0, R32_S1, R32_A2
    RV_I 0x03, 4, R32_T1, R32_T0, 0
    RV_B 0, R32_T1, R32_ZERO, 12
    RV_I 0x13, 0, R32_A2, R32_A2, 1
    WORDS_END
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    WORDS
    RV_I 0x13, 0, R32_A1, R32_S1, 0
    RV_I 0x13, 0, R32_A0, 0, 2
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_I 0x13, 0, R32_T0, 0, 10
    RV_S 0x23, 0, R32_SP, R32_T0, 0
    RV_I 0x13, 0, R32_A1, R32_SP, 0
    RV_I 0x13, 0, R32_A2, 0, 1
    RV_I 0x13, 0, R32_A0, 0, 2
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, R32_A0, 0, 101
    RV_I 0x13, 0, R32_A7, 0, 94
    .long 0x00000073
    WORDS_END

    # HELPER_TRAP(a0=packed_code) -> stderr + exit 101
.Lr32h_trap:
    bt rbx, HELPER_TRAP; jnc .Lr32h_streq
    lea rdi, [rip + .Lr32_t_ovf]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_idx]; mov esi, 27; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_div]; mov esi, 24; call r32_add_rodata; push rax
    lea rdi, [rip + .Lr32_t_shf]; mov esi, 33; call r32_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    WORDS
    RV_I 0x13, 5, R32_T0, R32_A0, 30
    RV_I 0x13, 7, R32_T0, R32_T0, 3
    RV_I 0x13, 0, R32_T1, 0, 1
    WORDS_END
    mov edi, 0; mov esi, R32_T0; call r32_branch_zero; push rax
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    RV_I 0x13, 0, R32_T1, 0, 2
    mov edi, 0; mov esi, R32_T0; mov edx, R32_T1;   call r32_emit_b_long; push rax
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 33
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 24
    call r32_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 27
    call r32_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call r32_emit_adr
    RV_I 0x13, 0, R32_A2, 0, 24
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    add rsp, 32
    WORDS
    RV_I 0x13, 0, R32_A0, 0, 2
    RV_I 0x13, 0, R32_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, R32_A0, 0, 101
    RV_I 0x13, 0, R32_A7, 0, 94
    .long 0x00000073
    WORDS_END

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0
.Lr32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lr32h_slen
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_I 0x03, 4, R32_T0, R32_A0, 0
    RV_I 0x03, 4, R32_T1, R32_A1, 0
    RV_B 1, R32_T0, R32_T1, 28
    RV_B 0, R32_T0, R32_ZERO, 16
    RV_I 0x13, 0, R32_A0, R32_A0, 1
    RV_I 0x13, 0, R32_A1, R32_A1, 1
    WORDS_END
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    WORDS
    RV_I 0x13, 0, R32_A0, 0, 1
    .long 0x00008067
    RV_I 0x13, 0, R32_A0, 0, 0
    .long 0x00008067
    WORDS_END

    # HELPER_STR_LEN(a0=s) -> a0
.Lr32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lr32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    RV_I 0x13, 0, R32_T0, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, R32_T1, R32_A0, R32_T0
    RV_I 0x03, 4, R32_T2, R32_T1, 0
    RV_B 0, R32_T2, R32_ZERO, 12
    RV_I 0x13, 0, R32_T0, R32_T0, 1
    WORDS_END
    call r32_emit_j_ph; mov edi, eax; mov esi, r13d; call r32_patch_j
    WORDS
    RV_I 0x13, 0, R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_ZERO, 0
    .long 0x00008067
    WORDS_END

    # HELPER_OS_ARGC
.Lr32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lr32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    WORDS
    RV_I 0x03, 2, R32_A0, R32_T0, 0
    RV32_ADDI R32_A1, R32_ZERO, 0
    .long 0x00008067
    WORDS_END

    # HELPER_OS_ARG(a1:a0=idx) -> a0=argv[idx] or ""
.Lr32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lr32h_os_now_ms
    lea rdi, [rip + .Lr32_empty_s]; xor esi, esi; call r32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 1; mov esi, R32_A1; call r32_branch_zero; push rax
    mov edi, 4; mov esi, R32_A0; call r32_branch_zero; push rax
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    RV_I 0x03, 2, R32_T1, R32_T0, 0
    mov edi, 5; mov esi, R32_A0; mov edx, R32_T1; call r32_emit_b_long; push rax
    WORDS
    RV_I 0x03, 2, R32_T2, R32_T0, 4
    RV_I 0x13, 1, R32_A0, R32_A0, 2
    RV_R 0x33, 0, 0, R32_T2, R32_T2, R32_A0
    RV_I 0x03, 2, R32_A0, R32_T2, 0
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, r14d; call r32_emit_adr
    mov edi, 0x00008067; call r32_emit32

    # HELPER_OS_NOW_MS() -> a1:a0 (64-bit Unix ms via SYS_clock_gettime64 = 403)
.Lr32h_os_now_ms:
    bt rbx, HELPER_OS_NOW_MS; jnc .Lr32h_fs_raw
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    WORDS
    RV32_ADDI R32_SP, R32_SP, -16
    RV32_ADDI R32_A0, R32_ZERO, 0 # CLOCK_REALTIME = 0
    RV32_ADDI R32_A1, R32_SP, 0 # &timespec64
    RV32_ADDI R32_A7, R32_ZERO, 403 # SYS_clock_gettime64
    .long 0x00000073
    RV32_LW R32_T0, R32_SP, 0 # sec_lo
    RV32_LW R32_T1, R32_SP, 4 # sec_hi
    RV32_LW R32_T2, R32_SP, 8 # nsec
    RV32_ADDI R32_SP, R32_SP, 16
    WORDS_END
    mov edi, R32_T3; mov esi, 1000000; call r32_li
    WORDS
    RV_R 0x33, 5, 1, R32_T2, R32_T2, R32_T3 # divu t2, t2, 1e6
    RV32_ADDI R32_T3, R32_ZERO, 1000
    RV_R 0x33, 0, 1, R32_A0, R32_T0, R32_T3 # mul a0, sec_lo, 1000
    RV_R 0x33, 3, 1, R32_T4, R32_T0, R32_T3 # mulhu t4, sec_lo, 1000
    RV_R 0x33, 0, 1, R32_A1, R32_T1, R32_T3 # mul a1, sec_hi, 1000
    RV32_ADD R32_A1, R32_A1, R32_T4
    RV32_ADD R32_T4, R32_A0, R32_T2
    RV_R 0x33, 3, 0, R32_T0, R32_T4, R32_A0 # carry
    RV32_ADDI R32_A0, R32_T4, 0
    RV32_ADD R32_A1, R32_A1, R32_T0
    .long 0x00008067
    WORDS_END

.Lr32h_fs_raw:
    mov edi, 2; call riscv_emit_fs_helpers

    # 64-bit sleepMs(a1:a0 = ms) via SYS_clock_nanosleep_time64 = 407.
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lr32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    WORDS
    RV32_B 5, R32_A1, R32_ZERO, 8
    .long 0x00008067         # negative -> ret
    RV_R 0x33, 6, 0, R32_T0, R32_A0, R32_A1
    RV32_B 1, R32_T0, R32_ZERO, 8
    .long 0x00008067         # 0 -> ret
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_SW R32_RA, R32_SP, 28
    RV32_ADDI R32_A2, R32_ZERO, 1000
    RV32_ADDI R32_A3, R32_ZERO, 0
    RV32_ADDI R32_A4, R32_ZERO, 1 # unsigned quot in a1:a0 (sec), rem in a3:a2 (ms)
    WORDS_END
    mov edi, R32_HELPER_DIVMOD64; call r32_emit_call_helper
    mov edi, R32_T0; mov esi, 1000000; call r32_li
    WORDS
    RV_R 0x33, 0, 1, R32_A2, R32_A2, R32_T0
    RV32_SW R32_A0, R32_SP, 0 # sec_lo
    RV32_SW R32_A1, R32_SP, 4 # sec_hi
    RV32_SW R32_A2, R32_SP, 8 # nsec_lo
    RV32_SW R32_ZERO, R32_SP, 12 # nsec_hi = 0
    RV32_ADDI R32_A7, R32_ZERO, 407
    RV32_ADDI R32_A1, R32_ZERO, 0
    RV32_ADDI R32_A2, R32_SP, 0
    RV32_ADDI R32_A3, R32_SP, 0 # reuse request for remaining time
    RV32_ADDI R32_T0, R32_ZERO, -4 # -EINTR
    RV32_ADDI R32_A0, R32_ZERO, 1 # CLOCK_MONOTONIC
    .long 0x00000073
    RV32_B 0, R32_A0, R32_T0, -8
    RV32_LW R32_RA, R32_SP, 28
    RV32_ADDI R32_SP, R32_SP, 32
    .long 0x00008067
    WORDS_END

.Lr32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lr32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    WORDS
    RV_I 0x13, 0, R32_SP, R32_SP, -160
    RV_S 0x23, 2, R32_SP, R32_S1, 144
    RV_I 0x13, 0, R32_S1, R32_A0, 0
    RV_I 0x13, 0, R32_A0, 0, 17
    RV_I 0x13, 0, R32_A1, 0, 0
    RV_I 0x13, 0, R32_A2, 0, 0
    RV_I 0x13, 0, R32_A3, 0, 0
    RV_I 0x13, 0, R32_A4, 0, 0
    RV_I 0x13, 0, R32_A7, 0, 220
    .long 0x00000073
    WORDS_END
    mov edi, 4; mov esi, R32_A0; call r32_branch_zero; push rax # [1] err
    mov edi, 1; mov esi, R32_A0; call r32_branch_zero; push rax # [2] parent
    lea rdi, [rip + .Lr32_s_sh]; mov esi, 7; call r32_add_rodata
    mov edi, R32_A0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    RV_S 0x23, 2, R32_SP, R32_A0, 0
    lea rdi, [rip + .Lr32_s_dashc]; mov esi, 2; call r32_add_rodata
    mov edi, R32_T0; mov esi, PATCH_RODATA; mov edx, eax; call r32_emit_adr
    WORDS
    RV_S 0x23, 2, R32_SP, R32_T0, 4
    RV_S 0x23, 2, R32_SP, R32_S1, 8
    RV_S 0x23, 2, R32_SP, R32_ZERO, 12
    RV_I 0x13, 0, R32_A1, R32_SP, 0
    RV_I 0x13, 0, R32_A2, 0, 0
    RV_I 0x13, 0, R32_A7, 0, 221
    .long 0x00000073
    RV_I 0x13, 0, R32_A0, 0, 127
    RV_I 0x13, 0, R32_A7, 0, 94
    .long 0x00000073
    WORDS_END
    # parent: waitid(P_PID=1, pid=a0, &siginfo=sp, WEXITED=4, NULL) (syscall 95 on RV32)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [2]
    WORDS
    RV_I 0x13, 0, R32_T0, R32_A0, 0 # t0 = pid
    RV_I 0x13, 0, R32_T1, 0, -4     # t1 = -EINTR
    RV_I 0x13, 0, R32_A0, 0, 1 # a0 = P_PID
    RV_I 0x13, 0, R32_A1, R32_T0, 0 # a1 = pid
    RV_I 0x13, 0, R32_A2, R32_SP, 0 # a2 = &siginfo
    RV_I 0x13, 0, R32_A3, 0, 4 # a3 = WEXITED
    RV_I 0x13, 0, R32_A4, 0, 0 # a4 = NULL
    RV_I 0x13, 0, R32_A7, 0, 95 # SYS_waitid
    .long 0x00000073
    RV_B 0, R32_A0, R32_T1, -28 # beq a0, t1, retry
    WORDS_END
    mov edi, 4; mov esi, R32_A0; call r32_branch_zero; push rax # [3] wait err
    WORDS
    RV_I 0x03, 2, R32_T0, R32_SP, 8 # lw t0, 8(sp) (si_code)
    RV_I 0x03, 2, R32_A0, R32_SP, 20 # lw a0, 20(sp) (si_status)
    RV_I 0x13, 0, R32_T1, 0, 1 # CLD_EXITED
    RV_B 0, R32_T0, R32_T1, 8 # beq t0, t1, done
    RV_I 0x13, 0, R32_A0, R32_A0, 128 # addi a0, a0, 128
    WORDS_END
    call r32_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j # [1]
    RV_I 0x13, 0, R32_A0, 0, -1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call r32_patch_j
    WORDS
    RV_I 0x03, 2, R32_S1, R32_SP, 144
    RV_I 0x13, 0, R32_SP, R32_SP, 160
    .long 0x00008067
    WORDS_END

.Lr32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lr32_size_log: .byte 0, 3, 0, 2, 2, 0, 1, 2, 0, 1, 2, 3, 2, 2
.Lr32_ty_size:  .byte 0, 8, 1, 4, 4, 1, 2, 4, 1, 2, 4, 8, 4, 4
.Lr32_main:     .asciz "main"
.Lr32_empty_s:  .asciz ""
.Lr32_s_sh:     .asciz "/bin/sh"
.Lr32_s_dashc:  .asciz "-c"
.Lr32_no_main:  .asciz "error: no 'main' function found in program\n"
.Lr32_s_true:   .ascii "true"
.Lr32_s_false:  .ascii "false"
.Lr32_s_panic:  .ascii "error: panic: "
.Lr32_s_assert: .ascii "assertion failed"
.Lr32_t_ovf:    .ascii "error: integer overflow\n"
.Lr32_t_idx:    .ascii "error: index out of bounds\n"
.Lr32_t_div:    .ascii "error: division by zero\n"
.Lr32_t_shf:    .ascii "error: shift count out of bounds\n"
.Lr32_unsup:    .asciz "error[E0501]: builtin or feature not yet supported on --target riscv32\n"

.Lasm_r32_nop:    .asciz "nop"
.Lasm_r32_wfi:    .asciz "wfi"
.Lasm_r32_ebreak: .asciz "ebreak"
.Lasm_r32_ecall:  .asciz "ecall"
.Lasm_r32_fence:  .asciz "fence"
.Lasm_r32_ret:    .asciz "ret"

SEC_RELRO
.p2align 3
.Lasm_r32_tab:
    .quad .Lasm_r32_nop,    0x00000013
    .quad .Lasm_r32_wfi,    0x10500073
    .quad .Lasm_r32_ebreak, 0x00100073
    .quad .Lasm_r32_ecall,  0x00000073
    .quad .Lasm_r32_fence,  0x0FF0000F
    .quad .Lasm_r32_ret,    0x00008067
    .quad 0, 0
