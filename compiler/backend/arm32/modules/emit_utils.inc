# compiler/backend/arm32/modules/emit_utils.inc — Low-level ARM32 encoders & var/array utils

# --- Low-Level ARMv7-A A32 Instruction Emitters ---

a32_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

a32_add_rodata:
    push rbx; push r12; push r13
    mov r13, rdi; mov r12, rsi
    mov rbx, qword ptr [rip + g_rodata_len]
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdi, [rax + rbx]
    mov rsi, r13; mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r13; pop r12; pop rbx
    ret

# a32_movw(edi=rd, esi=imm16)
a32_movw:
    mov eax, esi; and eax, 0xF000; shl eax, 4
    and esi, 0xFFF; or eax, esi
    shl edi, 12; or edi, eax
    or edi, 0xE3000000
    jmp a32_emit32

# a32_movt(edi=rd, esi=imm16)
a32_movt:
    mov eax, esi; and eax, 0xF000; shl eax, 4
    and esi, 0xFFF; or eax, esi
    shl edi, 12; or edi, eax
    or edi, 0xE3400000
    jmp a32_emit32

# a32_mov_imm32(edi=rd, esi=imm32): loads any 32-bit constant into rd
a32_mov_imm32:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    test r12d, 0xFFFFFF00; jnz 1f
    # Fits in mov rd, #imm8 (single instruction!)
    shl ebx, 12; or ebx, r12d; or ebx, 0xE3A00000
    mov edi, ebx; call a32_emit32
    pop r12; pop rbx; ret
1:  mov edi, ebx; mov esi, r12d; and esi, 0xFFFF; call a32_movw
    mov esi, r12d; shr esi, 16
    test esi, esi; jz 2f
    mov edi, ebx; call a32_movt
2:  pop r12; pop rbx; ret

# a32_mov_imm64(rdi=imm64): loads 64-bit constant into r1:r0
a32_mov_imm64:
    push rbx
    mov rbx, rdi
    xor edi, edi; mov esi, ebx; call a32_mov_imm32
    mov edi, 1; mov rax, rbx; shr rax, 32; mov esi, eax; call a32_mov_imm32
    pop rbx; ret

# a32_mov_imm64_regs(edi=lo_reg, esi=hi_reg, rdx=imm64)
a32_mov_imm64_regs:
    push rbx; push r12
    mov ebx, esi; mov r12, rdx
    mov esi, r12d; call a32_mov_imm32
    mov edi, ebx; mov rax, r12; shr rax, 32; mov esi, eax; call a32_mov_imm32
    pop r12; pop rbx; ret

# a32_mov_abs(edi=rd, esi=PATCH_RODATA|PATCH_BSS|PATCH_CALL_FN, edx=target)
# Emits movw rd, #0; movt rd, #0 and registers patch at movw offset
a32_mov_abs:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, ebx; xor esi, esi; call a32_movw
    mov edi, ebx; xor esi, esi; call a32_movt
    pop rdi
    mov esi, r12d; mov edx, r13d; call patch_add_plain
    pop r13; pop r12; pop rbx
    ret

# a32_push(edi=reg): str reg, [sp, #-4]!
a32_push:
    shl edi, 12; or edi, 0xE52D0004; jmp a32_emit32

# a32_pop(edi=reg): ldr reg, [sp], #4
a32_pop:
    shl edi, 12; or edi, 0xE49D0004; jmp a32_emit32

# a32_emit_b_ph(edi=cond) -> rax (branch insn offset)
a32_emit_b_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    shl edi, 28; or edi, 0x0A000000
    call a32_emit32
    pop rax
    ret

# a32_patch_b(edi=branch_off, esi=target_off)
a32_patch_b:
    lea eax, [edi + 8]
    sub esi, eax
    sar esi, 2
    and esi, 0x00FFFFFF
    mov rcx, qword ptr [rip + g_code_buf]
    mov edx, dword ptr [rcx + rdi]
    and edx, 0xFF000000
    or edx, esi
    mov dword ptr [rcx + rdi], edx
    ret

# a32_emit_bl_helper(edi=helper_id)
a32_emit_bl_helper:
    push rbx
    mov ebx, edi
    cmp ebx, 64; jae 1f
    mov rax, 1; mov ecx, ebx; shl rax, cl
    or qword ptr [rip + g_used_helpers], rax
    jmp 2f
1:  mov ecx, ebx; sub ecx, 64; mov rax, 1; shl rax, cl
    or qword ptr [rip + g_used_helpers2], rax
2:  mov rdi, qword ptr [rip + g_code_len]
    push rdi
    mov edi, 0xEB000000; call a32_emit32
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; call patch_add_plain
    pop rbx
    ret

# a32_emit_b_trap(edi=cond, esi=trap_code)
a32_emit_b_trap:
    push rbx
    mov ebx, esi
    call a32_emit_b_ph
    mov rcx, qword ptr [rip + a32_trap_cnt]
    mov rdx, qword ptr [rip + a32_trap_tab]
    shl rcx, 4
    mov dword ptr [rdx + rcx + 0], eax
    mov dword ptr [rdx + rcx + 4], ebx
    inc qword ptr [rip + a32_trap_cnt]
    cmp qword ptr [rip + a32_trap_cnt], A32_MAX_TRAPS
    jb 1f
    # Patch this batch before reusing the table. Normal execution skips it.
    call a32_b_al; push rax
    call a32_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
1:  pop rbx
    ret

a32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + a32_trap_cnt]
    test r12, r12; jz .La32ft_done
    xor r13d, r13d
.La32ft_loop:
    cmp r13, r12; jae .La32ft_done
    mov rbx, qword ptr [rip + a32_trap_tab]
    mov rax, r13; shl rax, 4
    mov edi, dword ptr [rbx + rax + 0]
    mov esi, dword ptr [rbx + rax + 4]
    push rsi
    mov rsi, qword ptr [rip + g_code_len]
    call a32_patch_b
    pop rsi
    xor edi, edi; call a32_mov_imm32
    mov edi, HELPER_TRAP; call a32_emit_bl_helper
    inc r13; jmp .La32ft_loop
.La32ft_done:
    mov qword ptr [rip + a32_trap_cnt], 0
    pop r13; pop r12; pop rbx
    ret

# --- Local Variable Access (below fp = r11) ---

a32_var_type:
    mov rax, qword ptr [rip + a32_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# a32_lea_var(edi=var_id, esi=dst_reg): dst_reg = fp - off
a32_lea_var:
    push rbx; push r12
    mov ebx, esi
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    cmp r12d, 256; jae 1f
    # sub dst, fp, #off
    mov edi, 0xE24B0000; shl ebx, 12; or edi, ebx; or edi, r12d
    call a32_emit32
    pop r12; pop rbx; ret
1:  mov edi, 12; mov esi, r12d; call a32_mov_imm32          # r12 = off
    # sub dst, fp, r12
    mov edi, 0xE04B000C; shl ebx, 12; or edi, ebx
    call a32_emit32
    pop r12; pop rbx; ret

# a32_load_var_off(edi=off, esi=dst_reg): dst_reg = [fp - off]
a32_load_var_off:
    push rbx; push r12
    mov ebx, esi; mov r12d, edi
    cmp r12d, 4096; jae 1f
    # ldr dst, [fp, #-off] (U=0 -> 0xE51B0000)
    mov edi, 0xE51B0000; shl ebx, 12; or edi, ebx; or edi, r12d
    call a32_emit32
    pop r12; pop rbx; ret
1:  mov edi, 12; mov esi, r12d; call a32_mov_imm32
    # ldr dst, [fp, -r12] (0xE71B000C)
    mov edi, 0xE71B000C; shl ebx, 12; or edi, ebx
    call a32_emit32
    pop r12; pop rbx; ret

# a32_store_var_off(edi=off, esi=src_reg): [fp - off] = src_reg
a32_store_var_off:
    push rbx; push r12
    mov ebx, esi; mov r12d, edi
    cmp r12d, 4096; jae 1f
    # str src, [fp, #-off] (U=0 -> 0xE50B0000)
    mov edi, 0xE50B0000; shl ebx, 12; or edi, ebx; or edi, r12d
    call a32_emit32
    pop r12; pop rbx; ret
1:  mov edi, 12; mov esi, r12d; call a32_mov_imm32
    # str src, [fp, -r12] (0xE70B000C)
    mov edi, 0xE70B000C; shl ebx, 12; or edi, ebx
    call a32_emit32
    pop r12; pop rbx; ret

# a32_load_var(edi=var_id, esi=dst_reg): dst_reg = [fp - off]
a32_load_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp a32_load_var_off

# a32_store_var(edi=var_id, esi=src_reg): [fp - off] = src_reg
a32_store_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp a32_store_var_off

# a32_load_var64(edi=var_id, esi=lo_reg, edx=hi_reg)
a32_load_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call a32_load_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call a32_load_var_off
    pop r12; pop rbx; ret

# a32_store_var64(edi=var_id, esi=lo_reg, edx=hi_reg)
a32_store_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call a32_store_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call a32_store_var_off
    pop r12; pop rbx; ret

# a32_load_var_typed(edi=var_id, esi=ty): loads r1:r0 if 64-bit, else r0
a32_load_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call a32_is_64; test eax, eax; jz 1f
    mov edi, ebx; xor esi, esi; mov edx, 1; call a32_load_var64
    pop rbx; ret
1:  mov edi, ebx; xor esi, esi; call a32_load_var
    pop rbx; ret

# a32_store_var_typed(edi=var_id, esi=ty): stores r1:r0 if 64-bit, else r0
a32_store_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call a32_is_64; test eax, eax; jz 1f
    mov edi, ebx; xor esi, esi; mov edx, 1; call a32_store_var64
    pop rbx; ret
1:  mov edi, ebx; xor esi, esi; call a32_store_var
    pop rbx; ret

# a32_load_r2(edi=elem_ty): r1:r0 (or r0) = [r2]
a32_load_r2:
    cmp edi, TY_I64;  je 5f
    cmp edi, TY_U64;  je 5f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    mov edi, 0xE5920000; jmp a32_emit32             # ldr r0, [r2]
1:  mov edi, 0xE1D200D0; jmp a32_emit32             # ldrsb r0, [r2]
2:  mov edi, 0xE5D20000; jmp a32_emit32             # ldrb r0, [r2]
3:  mov edi, 0xE1D200F0; jmp a32_emit32             # ldrsh r0, [r2]
4:  mov edi, 0xE1D200B0; jmp a32_emit32             # ldrh r0, [r2]
5:  mov edi, 0xE5920000; call a32_emit32            # ldr r0, [r2]
    mov edi, 0xE5921004; jmp a32_emit32             # ldr r1, [r2, #4]

# a32_store_r2(edi=elem_ty): [r2] = r1:r0 (or r0)
a32_store_r2:
    cmp edi, TY_I64;  je 3f
    cmp edi, TY_U64;  je 3f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0xE5820000; jmp a32_emit32             # str r0, [r2]
1:  mov edi, 0xE5C20000; jmp a32_emit32             # strb r0, [r2]
2:  mov edi, 0xE1C200B0; jmp a32_emit32             # strh r0, [r2]
3:  mov edi, 0xE5820000; call a32_emit32            # str r0, [r2]
    mov edi, 0xE5821004; jmp a32_emit32             # str r1, [r2, #4]

a32_is_64:
    cmp edi, TY_I64; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

a32_is_unsigned:
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    cmp edi, TY_U32; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# a32_store_sp_off(edi=src_reg, esi=off): [sp + off] = src_reg (clobbers r12 if off>=4096)
a32_store_sp_off:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp r12d, 4096; jae 1f
    mov edi, 0xE58D0000; shl ebx, 12; or edi, ebx; or edi, r12d
    call a32_emit32
    pop r12; pop rbx; ret
1:  mov edi, 12; mov esi, r12d; call a32_mov_imm32
    mov edi, 0xE78D000C; shl ebx, 12; or edi, ebx
    call a32_emit32
    pop r12; pop rbx; ret

# a32_fix_shift_cnt(edi=op, esi=lhs_ty, rdx=rhs_node_idx): align shift count width
# with LHS width right after emitting RHS into r0 (or r1:r0).
a32_fix_shift_cnt:
    cmp edi, TOK_SHL; je 1f
    cmp edi, TOK_SHR; jne 9f
1:  push rbx; push r12; push r13
    mov ebx, esi
    mov rax, rdx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r12d, dword ptr [rax + NODE_OFF_TYPE]
    mov edi, ebx; call a32_is_64; mov r13d, eax
    mov edi, r12d; call a32_is_64
    cmp r13d, eax; je 8f
    test r13d, r13d; jz 2f
    # 64-bit value with narrower count: zero- or sign-extend count into r1
    mov edi, r12d; call a32_is_unsigned
    test eax, eax; jnz 3f
    mov edi, 0xE1A01FC0; call a32_emit32            # mov r1, r0, asr #31
    jmp 8f
3:  mov edi, 0xE3A01000; call a32_emit32            # mov r1, #0
    jmp 8f
2:  # Narrow value with 64-bit count: trap if high word != 0
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; mov esi, TRAP_SHIFT; call a32_emit_b_trap
8:  pop r13; pop r12; pop rbx
9:  ret

# a32_emit_wrap(edi=ty): normalize narrow integer in r0
a32_emit_wrap:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    ret
1:  mov edi, 0xE6AF0070; jmp a32_emit32             # sxtb r0, r0
2:  mov edi, 0xE6EF0070; jmp a32_emit32             # uxtb r0, r0
3:  mov edi, 0xE6BF0070; jmp a32_emit32             # sxth r0, r0
4:  mov edi, 0xE6FF0070; jmp a32_emit32             # uxth r0, r0

a32_emit_norm_check:
    push rbx; mov ebx, edi
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 2f
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_U8;  je 1f
    cmp ebx, TY_I16; je 1f
    cmp ebx, TY_U16; je 1f
    pop rbx; ret
1:  mov edi, 0xE1A0C000; call a32_emit32            # mov r12, r0
    mov edi, ebx; call a32_emit_wrap
    mov edi, 0xE150000C; call a32_emit32            # cmp r0, r12
    mov edi, CC_NE; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap
    pop rbx; ret
2:  mov edi, ebx; call a32_emit_wrap
    pop rbx; ret

# a32_emit_elem_addr(edi=var_id, esi=arr_or_slice_ty, edx=check_bounds, ecx=idx_is_64)
# Input: r0 (or r1:r0) = index. Output: r2 = &base[index]
a32_emit_elem_addr:
    push rbx; push r12; push r13; push r14
    mov ebx, edi; mov r12d, esi; mov r13d, edx; mov r14d, ecx
    test r13d, r13d; jz 0f
    test r14d, r14d; jz 0f
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, CC_NE; mov esi, TRAP_INDEX; call a32_emit_b_trap
0:  movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .La32ea_slice
    test r13d, r13d; jz 1f
    mov edi, 2; mov esi, r12d; shr esi, 16; call a32_mov_imm32
    mov edi, 0xE1500002; call a32_emit32            # cmp r0, r2
    mov edi, CC_CS; mov esi, TRAP_INDEX; call a32_emit_b_trap # bhs trap
1:  mov edi, ebx; mov esi, 2; call a32_lea_var
    jmp .La32ea_scale
.La32ea_slice:
    test r13d, r13d; jz 1f
    lea edi, [ebx + 1]; mov esi, 2; call a32_load_var
    mov edi, 0xE1500002; call a32_emit32
    mov edi, CC_CS; mov esi, TRAP_INDEX; call a32_emit_b_trap
1:  mov edi, ebx; mov esi, 2; call a32_load_var
.La32ea_scale:
    mov eax, r12d; and eax, 15
    lea rcx, [rip + .La32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    cmp eax, 1; je 3f
    cmp eax, 2; je 2f
    cmp eax, 8; je 4f
    mov edi, 0xE0822100; call a32_emit32            # add r2, r2, r0, lsl #2
    pop r14; pop r13; pop r12; pop rbx; ret
4:  mov edi, 0xE0822180; call a32_emit32            # add r2, r2, r0, lsl #3
    pop r14; pop r13; pop r12; pop rbx; ret
2:  mov edi, 0xE0822080; call a32_emit32            # add r2, r2, r0, lsl #1
    pop r14; pop r13; pop r12; pop rbx; ret
3:  mov edi, 0xE0822000; call a32_emit32            # add r2, r2, r0
    pop r14; pop r13; pop r12; pop rbx; ret

# a32_emit_memcpy_r1_to_r2(edi=byte_count): copies r1 -> r2 (clobbers r0, r1, r2, r3)
a32_emit_memcpy:
    test edi, edi; jz 9f
    push r12
    mov esi, edi; mov edi, 3; call a32_mov_imm32    # r3 = count
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xE3530000; call a32_word_b_eq            # cmp r3, #0
    push rax
    WORD_PAIR 0xE4D10001, 0xE4C20001  # ldrb r0, [r1], #1 ; strb r0, [r2], #1
    mov edi, 0xE2433001; call a32_word_b_al  # sub r3, r3, #1
    mov edi, eax; mov esi, r12d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop r12
9:  ret

# a32_emit_init_agg(rdi=init_node, esi=dst_var_id, edx=dst_type)
a32_emit_init_agg:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov ebx, esi; mov r13d, edx
    cmp r12, -1; je .La32ia_ret
    mov r14, r12; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp r13b, TY_SB; jne .La32ia_plain
    test r13d, VMETA_BYREF; jnz .La32ia_bad_sb
    # A declaration in a loop reuses the local's capacity. Do not shallow
    # copy a builder, as the function owns its buffer until it returns.
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL; jne .La32ia_bad_sb
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .La32ia_bad_sb
    mov edi, ebx; xor esi, esi; call a32_lea_var
    WORD_PAIR 0xE3A01000, 0xE5801008  # mov r1, #0 ; str r1, [r0, #8]
    jmp .La32ia_ret
.La32ia_bad_sb:
    mov rdi, r14; call backend_unsupported_expr; jmp .La32ia_ret
.La32ia_plain:
    mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_ARRAY_LIT; jne 10f
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .La32ia_rep
    jmp .La32ia_lit
10: # Copy from expression returning pointer in r0
    mov rdi, r12; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov edi, ebx; mov esi, 2
    test r13d, VMETA_BYREF; jnz 11f
    call a32_lea_var; jmp 12f                       # r2 = dst
11: call a32_load_var                               # r2 = *dst (byref ptr)
12: movzx eax, r13b
    cmp eax, TY_ARRAY_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE + 16; jae 1f
    and eax, 15
    lea rcx, [rip + .La32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    mov ecx, r13d; shr ecx, 16; imul eax, ecx; jmp 2f
1:  mov edi, r13d; and edi, ~VMETA_BYREF
    cmp r13b, TY_STRUCT_BASE; jb 13f
    call ty_exact_size; jmp 2f
13: call ty_agg_size
2:  mov edi, eax; call a32_emit_memcpy
    jmp .La32ia_ret

.La32ia_lit:
    mov r15d, r13d; and r15d, 15                    # elem_ty
    lea rax, [rip + .La32_ty_size]
    movzx r13d, byte ptr [rax + r15]                # elem_sz
    mov r14, qword ptr [r14 + NODE_OFF_A]
    xor ecx, ecx
.La32ia_lloop:
    cmp r14, -1; je .La32ia_ret
    push rcx
    mov rdi, r14; call a32_emit_expr
    mov edi, ebx; mov esi, 2; call a32_lea_var
    pop rcx
    push rcx
    test ecx, ecx; jz 1f
    mov esi, ecx; imul esi, r13d
    mov edi, 3; call a32_mov_imm32
    mov edi, 0xE0822003; call a32_emit32            # add r2, r2, r3
1:  mov edi, r15d; call a32_store_r2
    pop rcx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx; jmp .La32ia_lloop

.La32ia_rep:
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE92D0003; call a32_emit32            # push {r0, r1} (fill_val)
    mov edi, ebx; mov esi, 2; call a32_lea_var      # r2 = base
    mov edi, 3; mov esi, r13d; shr esi, 16; call a32_mov_imm32 # r3 = count
    mov edi, 0xE8BD0003; call a32_emit32            # pop {r0, r1}
    mov r15d, r13d; and r15d, 15
    lea rsi, [rip + .La32_ty_size]
    movzx r13d, byte ptr [rsi + r15]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xE3530000; call a32_word_b_eq            # cmp r3, #0
    push rax
    mov edi, r15d; call a32_store_r2
    mov edi, 0xE2822000; or edi, r13d; call a32_emit32 # add r2, r2, #elem_sz
    mov edi, 0xE2433001; call a32_word_b_al            # sub r3, r3, #1
    mov edi, eax; mov esi, r14d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32ia_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

