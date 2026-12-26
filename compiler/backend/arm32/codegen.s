# compiler/backend/arm32/codegen.s - Pure x86_64 ASM -> Native 32-bit ARM (ARMv7-A A32) Codegen
# Emits direct ARMv7-A A32 machine code for Linux ARM32 EABI static ELF32 (e_machine = 40, EF_ARM_EABI_VER5).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ A32_MAX_VARS,   512
.equ A32_MAX_JUMPS,  256
.equ A32_MAX_TRAPS,  2048
.equ A32_HELPER_DIVMOD, HELPER_MEM_READ

# ARM32 A32 condition codes
.equ CC_EQ, 0x0
.equ CC_NE, 0x1
.equ CC_CS, 0x2     # unsigned >= (HS)
.equ CC_CC, 0x3     # unsigned <  (LO)
.equ CC_MI, 0x4     # negative
.equ CC_PL, 0x5     # non-negative
.equ CC_VS, 0x6     # signed overflow
.equ CC_HI, 0x8     # unsigned >
.equ CC_LS, 0x9     # unsigned <=
.equ CC_GE, 0xA     # signed >=
.equ CC_LT, 0xB     # signed <
.equ CC_GT, 0xC     # signed >
.equ CC_LE, 0xD     # signed <=
.equ CC_AL, 0xE

SEC_BSS
.p2align 3
a32_var_off:      .space A32_MAX_VARS * 4       # positive byte offset below fp (r11)
a32_frame_sz:     .quad 0
a32_cur_vmeta:    .quad 0
a32_cur_fn_idx:   .quad 0
a32_loop_depth:   .quad 0
a32_brk_cnt:      .quad 0
a32_cnt_cnt:      .quad 0
a32_brk_offs:     .space A32_MAX_JUMPS * 4
a32_brk_depths:   .space A32_MAX_JUMPS * 4
a32_cnt_offs:     .space A32_MAX_JUMPS * 4
a32_cnt_depths:   .space A32_MAX_JUMPS * 4
a32_trap_cnt:     .quad 0
a32_trap_tab:     .space A32_MAX_TRAPS * 16     # { b_off(4), trap_code(4), pad(8) }

SEC_TEXT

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
    mov esi, r12d; mov edx, r13d; xor ecx, ecx
    call patch_add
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
    mov esi, PATCH_HELPER; mov edx, ebx; xor ecx, ecx
    call patch_add
    pop rbx
    ret

# a32_emit_b_trap(edi=cond, esi=trap_code)
a32_emit_b_trap:
    push rbx
    mov ebx, esi
    call a32_emit_b_ph
    mov rcx, qword ptr [rip + a32_trap_cnt]
    cmp rcx, A32_MAX_TRAPS; jae 1f
    lea rdx, [rip + a32_trap_tab]
    shl rcx, 4
    mov dword ptr [rdx + rcx + 0], eax
    mov dword ptr [rdx + rcx + 4], ebx
    inc qword ptr [rip + a32_trap_cnt]
1:  pop rbx
    ret

a32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + a32_trap_cnt]
    test r12, r12; jz .La32ft_done
    xor r13d, r13d
.La32ft_loop:
    cmp r13, r12; jae .La32ft_done
    lea rbx, [rip + a32_trap_tab]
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
    lea rax, [rip + a32_var_off]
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

# a32_load_var(edi=var_id, esi=dst_reg): dst_reg = [fp - off]
a32_load_var:
    push rbx; push r12
    mov ebx, esi
    lea rax, [rip + a32_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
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

# a32_store_var(edi=var_id, esi=src_reg): [fp - off] = src_reg
a32_store_var:
    push rbx; push r12
    mov ebx, esi
    lea rax, [rip + a32_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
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

# a32_load_r2(edi=elem_ty): r0 = [r2]
a32_load_r2:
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

# a32_store_r2(edi=elem_ty): [r2] = r0
a32_store_r2:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0xE5820000; jmp a32_emit32             # str r0, [r2]
1:  mov edi, 0xE5C20000; jmp a32_emit32             # strb r0, [r2]
2:  mov edi, 0xE1C200B0; jmp a32_emit32             # strh r0, [r2]

a32_is_unsigned:
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    cmp edi, TY_U32; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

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

# a32_emit_elem_addr(edi=var_id, esi=arr_or_slice_ty, edx=check_bounds)
# Input: r0 = index. Output: r2 = &base[index]
a32_emit_elem_addr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    movzx eax, r12b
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
    mov edi, 0xE0822100; call a32_emit32            # add r2, r2, r0, lsl #2
    pop r13; pop r12; pop rbx; ret
2:  mov edi, 0xE0822080; call a32_emit32            # add r2, r2, r0, lsl #1
    pop r13; pop r12; pop rbx; ret
3:  mov edi, 0xE0822000; call a32_emit32            # add r2, r2, r0
    pop r13; pop r12; pop rbx; ret

# a32_emit_memcpy_r1_to_r2(edi=byte_count): copies r1 -> r2 (clobbers r0, r1, r2, r3)
a32_emit_memcpy:
    test edi, edi; jz 9f
    push r12
    mov esi, edi; mov edi, 3; call a32_mov_imm32    # r3 = count
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE4D10001; call a32_emit32            # ldrb r0, [r1], #1
    mov edi, 0xE4C20001; call a32_emit32            # strb r0, [r2], #1
    mov edi, 0xE2433001; call a32_emit32            # sub r3, r3, #1
    mov edi, CC_AL; call a32_emit_b_ph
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
    mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_ARRAY_LIT; jne 10f
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .La32ia_rep
    jmp .La32ia_lit
10: # Copy from expression returning pointer in r0
    mov rdi, r12; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0
    mov edi, ebx; mov esi, 2; call a32_lea_var      # r2 = dst
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE + 16; jae 1f
    and eax, 15
    lea rcx, [rip + .La32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    mov ecx, r13d; shr ecx, 16; imul eax, ecx; jmp 2f
1:  mov edi, r13d; call ty_agg_size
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
    xor edi, edi; call a32_push                     # push fill_val
    mov edi, ebx; mov esi, 2; call a32_lea_var      # r2 = base
    mov edi, 3; mov esi, r13d; shr esi, 16; call a32_mov_imm32 # r3 = count
    xor edi, edi; call a32_pop                      # pop r0 = fill_val
    mov r15d, r13d; and r15d, 15
    lea rsi, [rip + .La32_ty_size]
    movzx r13d, byte ptr [rsi + r15]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xE3530000; call a32_emit32            # cmp r3, #0
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, r15d; call a32_store_r2
    mov edi, 0xE2822000; or edi, r13d; call a32_emit32 # add r2, r2, #elem_sz
    mov edi, 0xE2433001; call a32_emit32            # sub r3, r3, #1
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r14d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
.La32ia_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# ==============================================================================
# Entry Point: arm32_codegen() -> 0 ok, -1 err
# ==============================================================================
.global arm32_codegen
arm32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + a32_loop_depth], 0
    mov qword ptr [rip + a32_brk_cnt], 0
    mov qword ptr [rip + a32_cnt_cnt], 0
    mov qword ptr [rip + a32_trap_cnt], 0

    lea rdi, [rip + .La32_s_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .La32_has_main
    mov edi, STDERR_FD; lea rsi, [rip + .La32_e_nomain]; call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .La32_ret

.La32_has_main:
    mov rbx, rax
    cmp qword ptr [rip + g_os_used], 0; je .La32_start_call
    cmp qword ptr [rip + g_bss_size], 0x60040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60040
1:  # r0 = BSS+0x60000; r1 = [sp] (argc); r2 = sp + 4 (argv); [r0]=r1; [r0+4]=r2
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    mov edi, 0xE59D1000; call a32_emit32            # ldr r1, [sp]
    mov edi, 0xE28D2004; call a32_emit32            # add r2, sp, #4
    mov edi, 0xE5801000; call a32_emit32            # str r1, [r0]
    mov edi, 0xE5802004; call a32_emit32            # str r2, [r0, #4]

.La32_start_call:
    # bl main; mov r0, #0; mov r7, #248 (SYS_exit_group); svc #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB000000; call a32_emit32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, 0xE3A070F8; call a32_emit32            # mov r7, #248
    mov edi, 0xEF000000; call a32_emit32            # svc #0

    xor r12d, r12d
.La32_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .La32_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call a32_emit_fn
1:  inc r12; jmp .La32_fn_loop

.La32_helpers:
    call a32_emit_runtime_helpers

    # Resolve patches: ELF32 base_vaddr = 0x10000, hdr = 84 or 116
    mov r8d, 84
    cmp qword ptr [rip + g_bss_size], 0; je 1f
    mov r8d, 116
1:  lea r14d, [r8d + 0x10000]                       # text_va
    mov rax, qword ptr [rip + g_code_len]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, r8
    add rax, 0xFFF; and rax, -0x1000
    lea r15d, [eax + 0x10000]                       # bss_va

    xor r12d, r12d
.La32_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .La32_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .La32p_fn
    cmp eax, PATCH_HELPER;  je .La32p_helper
    cmp eax, PATCH_RODATA;  je .La32p_rodata
    cmp eax, PATCH_BSS;     je .La32p_bss
    jmp .La32p_next

.La32p_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]
    and eax, 0x0F000000
    cmp eax, 0x0B000000; jne 1f                     # BL?
    mov edi, ecx; call a32_patch_b; jmp .La32p_next
1:  add esi, r14d; mov edi, ecx; call a32_patch_movwt; jmp .La32p_next

.La32p_helper:
    lea rax, [rip + g_helper_offs]
    mov esi, dword ptr [rax + rdx * 8]
    mov edi, ecx; call a32_patch_b; jmp .La32p_next

.La32p_rodata:
    mov rax, qword ptr [rip + g_code_len]
    lea esi, [eax + r14d]
    add esi, edx
    mov edi, ecx; call a32_patch_movwt; jmp .La32p_next

.La32p_bss:
    lea esi, [r15d + edx]
    mov edi, ecx; call a32_patch_movwt

.La32p_next:
    inc r12; jmp .La32_ploop

.La32_pdone:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .La32_ret
    mov rax, -1
.La32_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# a32_patch_movwt(edi=code_off, esi=abs_val32): patches movw+movt pair
a32_patch_movwt:
    mov r8, qword ptr [rip + g_code_buf]
    # Low 16 bits into movw at [r8 + rdi]
    mov eax, esi; and eax, 0xF000; shl eax, 4
    mov edx, esi; and edx, 0xFFF; or eax, edx
    or dword ptr [r8 + rdi], eax
    # High 16 bits into movt at [r8 + rdi + 4]
    shr esi, 16
    mov eax, esi; and eax, 0xF000; shl eax, 4
    mov edx, esi; and edx, 0xFFF; or eax, edx
    or dword ptr [r8 + rdi + 4], eax
    ret

# --- Function Emitter ---

a32_emit_epilogue:
    mov edi, 0xE1A0D00B; call a32_emit32            # mov sp, fp
    mov edi, 0xE8BD8800; jmp a32_emit32             # pop {fp, pc}

a32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + a32_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + a32_cur_vmeta], rdx

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out locals below fp
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + a32_var_off]
    mov rsi, qword ptr [rip + a32_cur_vmeta]
.La32f_layout:
    cmp r8d, r13d; jae .La32f_ldone
    cmp r8d, A32_MAX_VARS; jae .La32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .La32f_lscalar
    cmp edx, TY_SLICE_BASE; jb .La32f_lagg
    cmp edx, TY_ARRAY_BASE; jb .La32f_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .La32f_lagg
    and edx, 15
    lea rdi, [rip + .La32_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .La32f_lnext
.La32f_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .La32f_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .La32f_lnext
.La32f_lscalar:
    add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.La32f_lnext:
    inc r8d; jmp .La32f_layout

.La32f_ldone:
    add r9d, 7; and r9d, -8
    mov qword ptr [rip + a32_frame_sz], r9

    # Prologue: push {fp, lr}; mov fp, sp; sub sp, sp, frame
    mov edi, 0xE92D4800; call a32_emit32
    mov edi, 0xE1A0B00D; call a32_emit32            # mov fp, sp
    test r9d, r9d; jz .La32f_params
    cmp r9d, 256; jae 1f
    mov edi, 0xE24DD000; or edi, r9d; call a32_emit32
    jmp .La32f_params
1:  mov edi, 12; mov esi, r9d; call a32_mov_imm32
    mov edi, 0xE04DD00C; call a32_emit32            # sub sp, sp, r12

.La32f_params:
    # Convention: all args passed on stack [fp + 8 + slot*4] (simple, supports any param count!)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .La32f_ploop
    mov edi, 0xE59B0008; call a32_emit32            # ldr r0, [fp, #8]
    xor edi, edi; xor esi, esi; call a32_store_var
    mov ebx, 1
.La32f_ploop:
    cmp r14, -1; je .La32f_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    lea r15d, [ebx * 4 + 8]
    mov edi, 0xE59B0000; or edi, r15d; call a32_emit32 # ldr r0, [fp, #(8+slot*4)]
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0xE59B0000; or edi, r15d; call a32_emit32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; xor esi, esi; call a32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .La32f_ploop

.La32f_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call a32_emit_block
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    call a32_emit_epilogue
    call a32_flush_traps

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Statements ---

a32_emit_block:
    cmp rdi, -1; je 1f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp a32_emit_stmts
1:  ret

a32_emit_stmts:
    push rbx; mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call a32_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx; ret

a32_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .La32s_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;          je .La32s_let
    cmp eax, NODE_ASSIGN;       je .La32s_assign
    cmp eax, NODE_INDEX_ASSIGN; je .La32s_idx_assign
    cmp eax, NODE_FIELD_ASSIGN; je .La32s_field_assign
    cmp eax, NODE_IF;           je .La32s_if
    cmp eax, NODE_WHILE;        je .La32s_while
    cmp eax, NODE_FOR;          je .La32s_for
    cmp eax, NODE_FOR_RANGE;    je .La32s_for_range
    cmp eax, NODE_FOR_EACH;     je .La32s_for_each
    cmp eax, NODE_SWITCH;       je .La32s_switch
    cmp eax, NODE_BREAK;        je .La32s_break
    cmp eax, NODE_CONTINUE;     je .La32s_continue
    cmp eax, NODE_RETURN;       je .La32s_return
    cmp eax, NODE_EXPR_STMT;    je .La32s_expr
    cmp eax, NODE_BLOCK;        je .La32s_block
    jmp .La32s_ret

.La32s_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .La32s_let_sc
    cmp ecx, TY_SLICE_BASE; jb .La32s_let_agg
    cmp ecx, TY_ARRAY_BASE; jb .La32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .La32s_let_agg
.La32s_let_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call a32_emit_init_agg; jmp .La32s_ret
.La32s_let_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, ebx; xor esi, esi; call a32_store_var; jmp .La32s_ret

.La32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .La32s_as_sc
    cmp ecx, TY_SLICE_BASE; jb .La32s_as_agg
    cmp ecx, TY_ARRAY_BASE; jb .La32s_as_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .La32s_as_agg
.La32s_as_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call a32_emit_init_agg; jmp .La32s_ret
.La32s_as_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, ebx; xor esi, esi; call a32_store_var; jmp .La32s_ret

.La32s_idx_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a32_emit_elem_addr
    mov edi, 2; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 2; call a32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    xor edi, edi; call a32_push                     # push rhs
    mov edi, 2; call a32_push                       # push ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2
    mov edi, 2; call a32_pop
    mov edi, 1; call a32_pop                        # r1 = rhs
    mov edi, 2; call a32_push
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a32_emit_binop
    mov edi, 2; call a32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_store_r2
    jmp .La32s_ret

.La32s_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    test ecx, ecx; jz 1f
    mov edi, 1; mov esi, ecx; call a32_mov_imm32
    mov edi, 0xE0800001; call a32_emit32
1:  xor edi, edi; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 2; call a32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 2f
    xor edi, edi; call a32_push
    mov edi, 2; call a32_push
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2
    mov edi, 2; call a32_pop
    mov edi, 1; call a32_pop
    mov edi, 2; call a32_push
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a32_emit_binop
    mov edi, 2; call a32_pop
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 3f; mov edi, TY_I32
3:  call a32_store_r2; jmp .La32s_ret

.La32s_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, CC_EQ; call a32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32s_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32s_ret

.La32s_while:
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_block
    mov rdi, r13; call a32_patch_continues
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_stmt
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_stmt
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, r15d; call a32_patch_b
2:  mov rdi, r15; call a32_patch_breaks
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call a32_store_var
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 1; call a32_load_var
    mov edi, 0xE1500001; call a32_emit32            # cmp r0, r1
    mov edi, CC_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, CC_GT
1:  call a32_emit_b_ph; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov edi, 0xE2800001; call a32_emit32            # add r0, r0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call a32_var_type; mov r15d, eax
    mov edi, 0xE3A00000; call a32_emit32
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call a32_store_var
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call a32_load_var
    movzx ecx, r15b
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, 1; mov esi, r15d; shr esi, 16; call a32_mov_imm32
    jmp 2f
1:  lea edi, [ebx + 1]; mov esi, 1; call a32_load_var
2:  mov edi, 0xE1500001; call a32_emit32
    mov edi, CC_CS; call a32_emit_b_ph; mov r14, rax
    mov edi, ebx; mov esi, r15d; xor edx, edx; call a32_emit_elem_addr
    mov edi, r15d; and edi, 15; call a32_load_r2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax; mov edi, eax; xor esi, esi; call a32_load_var
    mov edi, 0xE2800001; call a32_emit32
    pop rdi; xor esi, esi; call a32_store_var
    mov edi, CC_AL; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    xor edi, edi; call a32_push
    sub rsp, 512
    xor ebx, ebx
    mov r13, qword ptr [r12 + NODE_OFF_B]
1:  cmp r13, -1; je 4f
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_EXTRA], 0; jne 2f
    mov edi, 0xE59D0000; call a32_emit32            # ldr r0, [sp]
    mov edi, 1; mov esi, dword ptr [r14 + NODE_OFF_A]; call a32_mov_imm32
    mov edi, 0xE1500001; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov rdi, qword ptr [r14 + NODE_OFF_B]; call a32_emit_block
    mov edi, CC_AL; call a32_emit_b_ph
    cmp ebx, 64; jae 10f
    mov qword ptr [rsp + 8 + rbx * 8], rax; inc ebx
10: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp 3f
2:  mov rdi, qword ptr [r14 + NODE_OFF_B]; call a32_emit_block
    mov edi, CC_AL; call a32_emit_b_ph
    cmp ebx, 64; jae 3f
    mov qword ptr [rsp + rbx * 8], rax; inc ebx
3:  movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]; jmp 1b
4:  mov r15, qword ptr [rip + g_code_len]
    xor ecx, ecx
5:  cmp ecx, ebx; jae 6f
    push rcx; mov rdi, qword ptr [rsp + 8 + rcx * 8]; mov esi, r15d; call a32_patch_b; pop rcx
    inc ecx; jmp 5b
6:  add rsp, 512
    mov edi, 0xE28DD004; call a32_emit32            # add sp, sp, #4
    jmp .La32s_ret

.La32s_break:
    mov edi, CC_AL; call a32_emit_b_ph
    mov rcx, qword ptr [rip + a32_brk_cnt]
    cmp rcx, A32_MAX_JUMPS; jae .La32s_ret
    lea rdx, [rip + a32_brk_offs];   mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + a32_brk_depths]; mov eax, dword ptr [rip + a32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a32_brk_cnt]; jmp .La32s_ret

.La32s_continue:
    mov edi, CC_AL; call a32_emit_b_ph
    mov rcx, qword ptr [rip + a32_cnt_cnt]
    cmp rcx, A32_MAX_JUMPS; jae .La32s_ret
    lea rdx, [rip + a32_cnt_offs];   mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + a32_cnt_depths]; mov eax, dword ptr [rip + a32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a32_cnt_cnt]; jmp .La32s_ret

.La32s_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 2f
    mov rax, qword ptr [rip + a32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz 1f
    call a32_emit_expr; jmp 3f
1:  push rax; call a32_emit_expr; pop rcx
    mov edi, 0xE1A01000; call a32_emit32            # r1 = src
    push rcx
    xor edi, edi; mov esi, 2; call a32_load_var     # r2 = sret_ptr
    pop rcx
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]; call ty_agg_size
    mov edi, eax; call a32_emit_memcpy
    xor edi, edi; xor esi, esi; call a32_load_var; jmp 3f
2:  mov edi, 0xE3A00000; call a32_emit32
3:  call a32_emit_epilogue; jmp .La32s_ret

.La32s_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr; jmp .La32s_ret
.La32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_stmts
.La32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

a32_patch_breaks:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + a32_loop_depth]
    mov rbx, qword ptr [rip + a32_brk_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    lea rax, [rip + a32_brk_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    lea rax, [rip + a32_brk_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call a32_patch_b
    mov qword ptr [rip + a32_brk_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

a32_patch_continues:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + a32_loop_depth]
    mov rbx, qword ptr [rip + a32_cnt_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    lea rax, [rip + a32_cnt_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    lea rax, [rip + a32_cnt_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call a32_patch_b
    mov qword ptr [rip + a32_cnt_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

# --- Binary Operations (r0 = lhs, r1 = rhs -> r0 = result) ---
a32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .La32b_add
    cmp ebx, TOK_MINUS;      je .La32b_sub
    cmp ebx, TOK_STAR;       je .La32b_mul
    cmp ebx, TOK_SLASH;      je .La32b_div
    cmp ebx, TOK_PERCENT;    je .La32b_rem
    cmp ebx, TOK_AMP;        je .La32b_and
    cmp ebx, TOK_PIPE;       je .La32b_or
    cmp ebx, TOK_CARET;      je .La32b_xor
    cmp ebx, TOK_SHL;        je .La32b_shl
    cmp ebx, TOK_SHR;        je .La32b_shr
    cmp ebx, TOK_EQ;         je .La32b_eq
    cmp ebx, TOK_NEQ;        je .La32b_neq
    cmp ebx, TOK_LT;         je .La32b_lt
    cmp ebx, TOK_LE;         je .La32b_le
    cmp ebx, TOK_GT;         je .La32b_gt
    cmp ebx, TOK_GE;         je .La32b_ge
    cmp ebx, TOK_PLUS_WRAP;  je .La32b_addw
    cmp ebx, TOK_MINUS_WRAP; je .La32b_subw
    cmp ebx, TOK_STAR_WRAP;  je .La32b_mulw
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
    mov edi, 0xE0020190; call a32_emit32            # mul r2, r0, r1
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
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
    mov edi, 0xE0C32190; call a32_emit32            # smull r2, r3, r0, r1
    mov edi, 0xE1A00002; call a32_emit32            # mov r0, r2
    mov edi, 0xE1530FC0; call a32_emit32            # cmp r3, r0, asr #31
    mov edi, CC_NE; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
2:  # umull r2, r3, r0, r1 -> r2=lo, r3=hi; mov r0, r2; cmp r3, #0; bne trap
    mov edi, 0xE0832190; call a32_emit32
    mov edi, 0xE1A00002; call a32_emit32
    mov edi, 0xE3530000; call a32_emit32
    mov edi, CC_NE; mov esi, TRAP_OVERFLOW; call a32_emit_b_trap; jmp .La32b_ret
1:  mov edi, 0xE0020190; call a32_emit32            # mul r2, r0, r1
    mov edi, 0xE1A00002; call a32_emit32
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
    mov edi, 0xE1500002; call a32_emit32            # cmp r0, MIN
    mov edi, CC_NE; call a32_emit_b_ph; push rax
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
    mov edi, 0xE1500001; call a32_emit32            # cmp r0, r1
    mov edi, 0xE3A00000; call a32_emit32            # mov r0, #0
    mov edi, ebx; shl edi, 28; or edi, 0x03A00001; call a32_emit32 # mov<cc> r0, #1
.La32b_ret:
    pop r12; pop rbx; ret

# --- Expressions (result in r0) ---
a32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .La32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .La32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .La32e_unsupported
    cmp eax, NODE_INT;        je .La32e_int
    cmp eax, NODE_BOOL;       je .La32e_int
    cmp eax, NODE_STR;        je .La32e_str
    cmp eax, NODE_IDENT;      je .La32e_ident
    cmp eax, NODE_STRUCT_LIT; je .La32e_struct_lit
    cmp eax, NODE_FIELD;      je .La32e_field
    cmp eax, NODE_ENUM_VAL;   je .La32e_enum_val
    cmp eax, NODE_UNARY;      je .La32e_unary
    cmp eax, NODE_BINARY;     je .La32e_binary
    cmp eax, NODE_CAST;       je .La32e_cast
    cmp eax, NODE_INDEX;      je .La32e_index
    cmp eax, NODE_LEN;        je .La32e_len
    cmp eax, NODE_METHOD;     je .La32e_method
    cmp eax, NODE_CALL;       je .La32e_call
    jmp .La32e_ret

.La32e_int:
    mov rdi, r12
    call backend_check_word
    test eax, eax; jz .La32e_unsupported
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_A]; call a32_mov_imm32; jmp .La32e_ret

.La32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs; jmp .La32e_ret

.La32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a32_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_lea_var; jmp .La32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var; jmp .La32e_ret

.La32e_enum_val:
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call a32_mov_imm32; jmp .La32e_ret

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
10: mov edi, dword ptr [r15 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 11f; mov edi, TY_I32
11: call a32_store_r2
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; xor esi, esi; call a32_lea_var; jmp .La32e_ret

.La32e_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE1A02000; call a32_emit32
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 1f
    mov edi, 3; mov esi, ecx; call a32_mov_imm32
    mov edi, 0xE0822003; call a32_emit32
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call a32_load_r2; jmp .La32e_ret

.La32e_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, 0xE2600000; call a32_emit32            # rsb r0, r0, #0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_emit_wrap; jmp .La32e_ret
1:  mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0x03A00001; call a32_emit32            # moveq r0, #1
    jmp .La32e_ret
2:  mov edi, 0xE1E00000; call a32_emit32            # mvn r0, r0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_emit_wrap; jmp .La32e_ret

.La32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .La32e_and
    cmp ebx, TOK_OR;  je .La32e_or
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    xor edi, edi; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32            # mov r1, r0 (rhs)
    xor edi, edi; call a32_pop                      # pop r0 (lhs)
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    mov edi, HELPER_STR_EQ; call a32_emit_bl_helper
    cmp ebx, TOK_NEQ; jne .La32e_ret
    mov edi, 0xE2200001; call a32_emit32            # eor r0, r0, #1
    jmp .La32e_ret
1:  mov edi, ebx; mov esi, r13d; call a32_emit_binop; jmp .La32e_ret

.La32e_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0x13A00001; call a32_emit32            # movne r0, #1
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32e_ret

.La32e_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0x13A00001; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32e_ret

.La32e_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call a32_emit_wrap; jmp .La32e_ret

.La32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .La32e_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call a32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2; jmp .La32e_ret

.La32e_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    xor edi, edi; call a32_push                     # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    xor edi, edi; call a32_push                     # push ptr
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper # r0 = len
    mov edi, 2; call a32_pop                        # r2 = ptr
    mov edi, 1; call a32_pop                        # r1 = idx
    mov edi, 0xE1510000; call a32_emit32            # cmp r1, r0
    mov edi, CC_CS; mov esi, TRAP_INDEX; call a32_emit_b_trap
    mov edi, 0xE7D20001; call a32_emit32            # ldrb r0, [r2, r1]
    jmp .La32e_ret

.La32e_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    xor edi, edi; mov esi, eax; shr esi, 16; call a32_mov_imm32; jmp .La32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper; jmp .La32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; xor esi, esi; call a32_load_var; jmp .La32e_ret

.La32e_method:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .La32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, HELPER_STR_LEN; call a32_emit_bl_helper; jmp .La32e_ret

# --- Calls & Builtins ---
.La32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;          je .La32c_print
    cmp ebx, BUILTIN_PRINTLN;        je .La32c_println
    cmp ebx, BUILTIN_PANIC;          je .La32c_panic
    cmp ebx, BUILTIN_ASSERT;         je .La32c_assert
    cmp ebx, BUILTIN_STR_EQ;         je .La32c_str_eq
    cmp ebx, BUILTIN_MEM_READ;       je .La32c_mrd32
    cmp ebx, BUILTIN_MEM_READ8;      je .La32c_mrd8
    cmp ebx, BUILTIN_MEM_READ16;     je .La32c_mrd16
    cmp ebx, BUILTIN_MEM_READ32;     je .La32c_mrd32
    cmp ebx, BUILTIN_MEM_WRITE;      je .La32c_mwr32
    cmp ebx, BUILTIN_MEM_WRITE8;     je .La32c_mwr8
    cmp ebx, BUILTIN_MEM_WRITE16;    je .La32c_mwr16
    cmp ebx, BUILTIN_MEM_WRITE32;    je .La32c_mwr32
    cmp ebx, BUILTIN_ADDR_OF;        je .La32c_addr_of
    cmp ebx, BUILTIN_FN_PTR;         je .La32c_fn_ptr
    cmp ebx, BUILTIN_ASM;            je .La32c_asm
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .La32c_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .La32c_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .La32c_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .La32c_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;      je .La32c_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .La32c_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .La32c_os_chdir
    cmp ebx, BUILTIN_OS_ARGC;        je .La32c_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;     je .La32c_os_arg_str
    cmp ebx, BUILTIN_OS_EXIT;        je .La32c_os_exit
    cmp ebx, BUILTIN_OS_EXEC;        je .La32c_os_exec

    # User function call: push args right-to-left on stack
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .La32e_unsupported
    mov r14, rbx; shl r14, FN_SHIFT; add r14, qword ptr [rip + g_fns]
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .La32e_unsupported
    sub rsp, 256
    xor r15d, r15d
    mov r13, qword ptr [r12 + NODE_OFF_A]
1:  cmp r13, -1; je 2f
    cmp r15d, 32; jae 2f
    mov qword ptr [rsp + r15 * 8], r13; inc r15d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]; jmp 1b
2:  xor ecx, ecx
    mov r8d, r15d
3:  test r8d, r8d; jz 4f
    dec r8d
    push rcx; push r8
    mov r13, qword ptr [rsp + 16 + r8 * 8]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movzx esi, dl
    cmp esi, TY_ARRAY_BASE; jb 31f
    cmp esi, TY_ARRAY_BASE + 16; jae 31f
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    xor edi, edi; mov esi, edx; shr esi, 16; call a32_mov_imm32
    xor edi, edi; call a32_push
    pop rdi; xor esi, esi; call a32_lea_var
    xor edi, edi; call a32_push
    pop r8; pop rcx; add ecx, 2; jmp 3b
31: cmp esi, TY_SLICE_BASE; jb 32f
    cmp esi, TY_ARRAY_BASE; jae 32f
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    lea edi, [r9d + 1]; xor esi, esi; call a32_load_var
    xor edi, edi; call a32_push
    pop rdi; xor esi, esi; call a32_load_var
    xor edi, edi; call a32_push
    pop r8; pop rcx; add ecx, 2; jmp 3b
32: mov rdi, r13; call a32_emit_expr
    xor edi, edi; call a32_push
    pop r8; pop rcx; inc ecx; jmp 3b
4:  test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 5f
    push rcx
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a32_lea_var
    xor edi, edi; call a32_push
    pop rcx; inc ecx
5:  add rsp, 256
    push rcx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB000000; call a32_emit32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    pop rcx
    test ecx, ecx; jz .La32e_ret
    shl ecx, 2
    cmp ecx, 256; jae 6f
    mov edi, 0xE28DD000; or edi, ecx; call a32_emit32
    jmp .La32e_ret
6:  mov edi, 12; mov esi, ecx; call a32_mov_imm32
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
    mov edi, HELPER_PRINT_I64;  call a32_emit_bl_helper; jmp 3f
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
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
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

.La32c_mrd8:  mov r14d, TY_U8;  jmp .La32c_mrd
.La32c_mrd16: mov r14d, TY_U16; jmp .La32c_mrd
.La32c_mrd32: mov r14d, TY_U32
.La32c_mrd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE1A02000; call a32_emit32
    mov edi, r14d; call a32_load_r2; jmp .La32e_ret

.La32c_mwr8:  mov r14d, TY_U8;  jmp .La32c_mwr
.La32c_mwr16: mov r14d, TY_U16; jmp .La32c_mwr
.La32c_mwr32: mov r14d, TY_U32
.La32c_mwr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr; xor edi, edi; call a32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a32_emit_expr
    mov edi, 2; call a32_pop
    mov edi, r14d; call a32_store_r2; jmp .La32e_ret

.La32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; xor esi, esi; call a32_lea_var; jmp .La32e_ret

.La32c_fn_ptr:
    xor edi, edi; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call a32_mov_abs; jmp .La32e_ret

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

.La32c_os_argc:
    mov edi, HELPER_OS_ARGC; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, HELPER_OS_ARG; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, 0xE3A070F8; call a32_emit32            # mov r7, #248
    mov edi, 0xEF000000; call a32_emit32            # svc #0
    jmp .La32e_ret

.La32c_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, HELPER_OS_EXEC; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, HELPER_FS_EXISTS; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_fs_remove:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a32_lea_var
    mov edi, HELPER_FS_REMOVE; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_fs_mkdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a32_lea_var
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0 (mkdir)
    mov edi, HELPER_FS_PATH_OP; call a32_emit_bl_helper; jmp .La32e_ret

.La32c_os_chdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call a32_lea_var
    mov edi, 0xE3A02003; call a32_emit32            # r2 = 3 (chdir)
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
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a32_emit_expr # r0 = len
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xB3A00000; call a32_emit32            # movlt r0, #0
    mov edi, 2; call a32_pop                        # r2 = cap
    mov edi, 0xE1500002; call a32_emit32            # cmp r0, r2
    mov edi, 0x31A02000; call a32_emit32            # movlo r2, r0
    mov edi, 1; call a32_pop                        # r1 = ptr
    xor edi, edi; call a32_pop                      # r0 = path
    mov edi, 3; mov esi, r15d; call a32_mov_imm32   # r3 = mode
    mov edi, HELPER_FS_RAW_IO; call a32_emit_bl_helper
    jmp .La32e_ret
.La32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.La32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# ==============================================================================
# Runtime Helpers (Linux ARM32 EABI svc #0)
# ==============================================================================
a32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    # If HELPER_PRINT_I64 is used, it uses A32_HELPER_DIVMOD (divmod by 10)
    bt rbx, HELPER_PRINT_I64; jnc 1f
    mov rax, 1; mov cl, A32_HELPER_DIVMOD; shl rax, cl; or rbx, rax
    mov qword ptr [rip + g_used_helpers], rbx
1:  lea r12, [rip + g_helper_offs]

    # --- A32_HELPER_DIVMOD: Universal ARM32 32-bit divmod(r0=num, r1=den, r2=is_unsigned) -> r0=quot, r1=rem ---
    bt rbx, A32_HELPER_DIVMOD; jnc .La32h_pnl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + A32_HELPER_DIVMOD * 8], rax
    # push {r4, r5, r6, lr} (0xE92D4070)
    mov edi, 0xE92D4070; call a32_emit32
    mov edi, 0xE3A04000; call a32_emit32            # r4 = q_neg = 0
    mov edi, 0xE3A05000; call a32_emit32            # r5 = r_neg = 0
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0 (unsigned?)
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] unsigned -> skip sign
    mov edi, 0xE3500000; call a32_emit32            # cmp r0, #0
    mov edi, 0xB2600000; call a32_emit32            # rsblt r0, r0, #0
    mov edi, 0xB2244001; call a32_emit32            # eorlt r4, r4, #1
    mov edi, 0xB3A05001; call a32_emit32            # movlt r5, #1
    mov edi, 0xE3510000; call a32_emit32            # cmp r1, #0
    mov edi, 0xB2611000; call a32_emit32            # rsblt r1, r1, #0
    mov edi, 0xB2244001; call a32_emit32            # eorlt r4, r4, #1
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    # Binary restoring unsigned division: r0=num, r1=den -> r2=quot, r3=rem, r6=bit(32)
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0 (quot)
    mov edi, 0xE3A03000; call a32_emit32            # r3 = 0 (rem)
    mov edi, 0xE3A06020; call a32_emit32            # r6 = 32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1B00080; call a32_emit32            # lsls r0, r0, #1 (C = top bit of num)
    mov edi, 0xE0A33003; call a32_emit32            # adc r3, r3, r3 (rem = (rem<<1) | C)
    mov edi, 0xE1A02082; call a32_emit32            # lsl r2, r2, #1
    mov edi, 0xE1530001; call a32_emit32            # cmp r3, r1
    mov edi, 0x20433001; call a32_emit32            # subhs r3, r3, r1
    mov edi, 0x22822001; call a32_emit32            # addhs r2, r2, #1
    mov edi, 0xE2566001; call a32_emit32            # subs r6, r6, #1
    mov edi, CC_NE; call a32_emit_b_ph
    mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE1A00002; call a32_emit32            # r0 = quot
    mov edi, 0xE1A01003; call a32_emit32            # r1 = rem
    mov edi, 0xE3540000; call a32_emit32            # cmp r4, #0
    mov edi, 0x12600000; call a32_emit32            # rsbne r0, r0, #0
    mov edi, 0xE3550000; call a32_emit32            # cmp r5, #0
    mov edi, 0x12611000; call a32_emit32            # rsbne r1, r1, #0
    mov edi, 0xE8BD8070; call a32_emit32            # pop {r4, r5, r6, pc}

    # --- HELPER_PRINT_NL ---
.La32h_pnl:
    bt rbx, HELPER_PRINT_NL; jnc .La32h_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE3A0000A; call a32_emit32            # mov r0, #10
    xor edi, edi; call a32_push
    mov edi, 0xE3A00001; call a32_emit32            # r0 = 1 (stdout)
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp
    mov edi, 0xE3A02001; call a32_emit32            # r2 = 1
    mov edi, 0xE3A07004; call a32_emit32            # r7 = 4 (SYS_write)
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE28DD004; call a32_emit32
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

    # --- HELPER_PRINT_STR (r0 = cstr) ---
.La32h_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .La32h_pint
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE1A01000; call a32_emit32            # r1 = ptr
    mov edi, 0xE3A02000; call a32_emit32            # r2 = len = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D13002; call a32_emit32            # ldrb r3, [r1, r2]
    mov edi, 0xE3530000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE2822001; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_PRINT_I64 (r0 = signed i32) ---
.La32h_pint:
    bt rbx, HELPER_PRINT_I64; jnc .La32h_pbool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0xE92D40F0; call a32_emit32            # push {r4, r5, r6, r7, lr}
    mov edi, 0xE24DD020; call a32_emit32            # sub sp, sp, #32
    mov edi, 0xE28D401F; call a32_emit32            # r4 = sp + 31 (cursor)
    mov edi, 0xE3A05000; call a32_emit32            # r5 = neg = 0
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xB2600000; call a32_emit32            # rsblt r0, r0, #0
    mov edi, 0xB3A05001; call a32_emit32            # movlt r5, #1
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE3A0100A; call a32_emit32            # r1 = 10
    mov edi, 0xE3A02001; call a32_emit32            # r2 = 1 (unsigned divmod!)
    mov edi, A32_HELPER_DIVMOD; call a32_emit_bl_helper # r0=q, r1=rem
    mov edi, 0xE2811030; call a32_emit32            # add r1, r1, #'0'
    mov edi, 0xE5641001; call a32_emit32            # strb r1, [r4, #-1]!
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3550000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE3A0102D; call a32_emit32            # '-'
    mov edi, 0xE5641001; call a32_emit32            # strb r1, [r4, #-1]!
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE28D201F; call a32_emit32            # r2 = sp + 31
    mov edi, 0xE0422004; call a32_emit32            # r2 = len = (sp+31) - r4
    mov edi, 0xE1A01004; call a32_emit32            # r1 = r4
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE28DD020; call a32_emit32
    mov edi, 0xE8BD80F0; call a32_emit32

    # --- HELPER_PRINT_BOOL (r0 = b) ---
.La32h_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .La32h_trap
    lea rdi, [rip + .La32_s_true];  mov esi, 4; call a32_add_rodata; mov r13d, eax
    lea rdi, [rip + .La32_s_false]; mov esi, 5; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xE92D4080; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    mov edi, 0xE3A02004; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE3A02005; call a32_emit32
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE8BD8080; call a32_emit32

    # --- HELPER_TRAP ---
.La32h_trap:
    bt rbx, HELPER_TRAP; jnc .La32h_streq
    lea rdi, [rip + .La32_s_trap]; mov esi, 14; call a32_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0xE3A00002; call a32_emit32            # stderr
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call a32_mov_abs
    mov edi, 0xE3A0200E; call a32_emit32            # len = 14
    mov edi, 0xE3A07004; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3A00065; call a32_emit32            # exit 101
    mov edi, 0xE3A070F8; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32

    # --- HELPER_STR_EQ (r0 = s1, r1 = s2) -> r0 (0/1) ---
.La32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .La32h_slen
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE4D02001; call a32_emit32            # ldrb r2, [r0], #1
    mov edi, 0xE4D13001; call a32_emit32            # ldrb r3, [r1], #1
    mov edi, 0xE1520003; call a32_emit32            # cmp r2, r3
    mov edi, CC_NE; call a32_emit_b_ph; push rax
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    mov edi, 0xE3A00001; call a32_emit32
    mov edi, 0xE12FFF1E; call a32_emit32            # bx lr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_STR_LEN (r0 = s) -> r0 ---
.La32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .La32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0xE1A01000; call a32_emit32            # r1 = s
    mov edi, 0xE3A00000; call a32_emit32            # r0 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE7D12000; call a32_emit32            # ldrb r2, [r1, r0]
    mov edi, 0xE3520000; call a32_emit32
    mov edi, CC_EQ; call a32_emit_b_ph; push rax
    mov edi, 0xE2800001; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_ARGC() -> r0 ---
.La32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .La32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    mov edi, 0xE5900000; call a32_emit32
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_OS_ARG(r0 = idx) -> r0 (cstr or "") ---
.La32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .La32h_fs_raw
    lea rdi, [rip + .La32_s_empty]; xor esi, esi; call a32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax
    mov edi, 1; mov esi, PATCH_BSS; mov edx, 0x60000; call a32_mov_abs
    mov edi, 0xE5912000; call a32_emit32            # r2 = argc
    mov edi, 0xE1500002; call a32_emit32
    mov edi, CC_GE; call a32_emit_b_ph; push rax
    mov edi, 0xE5912004; call a32_emit32            # r2 = argv
    mov edi, 0xE7920100; call a32_emit32            # ldr r0, [r2, r0, lsl #2]
    mov edi, 0xE12FFF1E; call a32_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call a32_mov_abs
    mov edi, 0xE12FFF1E; call a32_emit32

    # --- HELPER_FS_RAW_IO(r0=path, r1=ptr, r2=len, r3=mode) -> r0 ---
.La32h_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .La32h_fsex
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    # push {r4, r5, r6, r7, r8, lr} (0xE92D41F0)
    mov edi, 0xE92D41F0; call a32_emit32
    mov edi, 0xE1A04000; call a32_emit32            # r4 = path
    mov edi, 0xE1A05001; call a32_emit32            # r5 = ptr
    mov edi, 0xE1A06002; call a32_emit32            # r6 = len
    mov edi, 0xE1A08003; call a32_emit32            # r8 = mode
    mov edi, 0xE3580000; call a32_emit32
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [1] mode!=0 -> write

    # Read: open(r4, 0, 0) -> syscall 5
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE3A01000; call a32_emit32
    mov edi, 0xE3A02000; call a32_emit32
    mov edi, 0xE3A07005; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [2] err
    mov edi, 0xE1A04000; call a32_emit32            # r4 = fd
    mov edi, 0xE3A08000; call a32_emit32            # r8 = total = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1580006; call a32_emit32            # cmp r8, r6
    mov edi, CC_CS; call a32_emit_b_ph; push rax    # [3] rdone
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE0851008; call a32_emit32            # r1 = ptr + total
    mov edi, 0xE0462008; call a32_emit32            # r2 = len - total
    mov edi, 0xE3A07003; call a32_emit32            # SYS_read = 3
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LE; call a32_emit_b_ph; push rax    # [4] rdone
    mov edi, 0xE0888000; call a32_emit32            # total += r0
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [3]
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE3A07006; call a32_emit32            # SYS_close = 6
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE1A00008; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; push rax    # [5] jmp ret

    # Write: open(r4, 0x241, r8) -> syscall 5
    pop r15                                         # [5]
    pop r14                                         # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    push r15; push r14
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 1; mov esi, 0x241; call a32_mov_imm32
    mov edi, 0xE1A02008; call a32_emit32
    mov edi, 0xE3A07005; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [6] err
    mov edi, 0xE1A04000; call a32_emit32
    mov edi, 0xE3A08000; call a32_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xE1580006; call a32_emit32
    mov edi, CC_CS; call a32_emit_b_ph; push rax    # [7] wdone
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE0851008; call a32_emit32
    mov edi, 0xE0462008; call a32_emit32
    mov edi, 0xE3A07004; call a32_emit32            # SYS_write = 4
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [8] werr
    mov edi, 0xE0888000; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; mov edi, eax; mov esi, r13d; call a32_patch_b
    pop r13                                         # [8]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [7]
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE3A07006; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE1A00008; call a32_emit32
    mov edi, CC_AL; call a32_emit_b_ph; push rax    # [9] jmp ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [8]
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE3A07006; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    # err:
    pop r15                                         # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    mov edi, 0xE3E00000; call a32_emit32            # mvn r0, #0 (-1)
    # ret:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b       # [5]
    mov edi, 0xE8BD81F0; call a32_emit32            # pop {r4, r5, r6, r7, r8, pc}

    # --- HELPER_FS_EXISTS(r0=path) -> r0=0/1 ---
.La32h_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .La32h_fsrm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0xE92D4080; call a32_emit32            # push {r7, lr}
    mov edi, 0xE3A01000; call a32_emit32            # r1 = 0 (F_OK)
    mov edi, 0xE3A07021; call a32_emit32            # SYS_access = 33
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0x03A00001; call a32_emit32            # moveq r0, #1
    mov edi, 0xE8BD8080; call a32_emit32            # pop {r7, pc}

    # --- HELPER_FS_REMOVE(r0=path, r1=out_res) -> r0=out_res ---
.La32h_fsrm:
    bt rbx, HELPER_FS_REMOVE; jnc .La32h_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    mov edi, 0xE92D4090; call a32_emit32            # push {r4, r7, lr}
    mov edi, 0xE1A04001; call a32_emit32            # r4 = out_res
    mov edi, 0xE3A0700A; call a32_emit32            # SYS_unlink = 10
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0xB3A00001; call a32_emit32            # movlt r0, #1
    mov edi, 0xE5840000; call a32_emit32            # str r0, [r4]
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE8BD8090; call a32_emit32

    # --- HELPER_FS_PATH_OP(r0=path, r1=out_res, r2=op: 0=mkdir, 3=chdir) ---
.La32h_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .La32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0xE92D4090; call a32_emit32
    mov edi, 0xE1A04001; call a32_emit32
    mov edi, 0xE3520000; call a32_emit32            # cmp r2, #0
    mov edi, 0x1A000002; call a32_emit32            # bne chdir (+16: 3 insns? check exact!)
    mov edi, 1; mov esi, 0755; call a32_mov_imm32   # 1 insn (movw r1, #0755)
    mov edi, 0xE3A07027; call a32_emit32            # SYS_mkdir = 39
    mov edi, 0xEA000000; call a32_emit32            # b +8 (skip 1 insn)
    mov edi, 0xE3A0700C; call a32_emit32            # SYS_chdir = 12
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, 0xE3A00000; call a32_emit32
    mov edi, 0xB3A00001; call a32_emit32
    mov edi, 0xE5840000; call a32_emit32
    mov edi, 0xE1A00004; call a32_emit32
    mov edi, 0xE8BD8090; call a32_emit32

    # --- HELPER_OS_EXEC(r0=cmd) -> r0=exit_code ---
.La32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .La32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0xE92D4090; call a32_emit32            # push {r4, r7, lr}
    mov edi, 0xE1A04000; call a32_emit32            # r4 = cmd
    mov edi, 0xE3A07002; call a32_emit32            # SYS_fork = 2
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3500000; call a32_emit32
    mov edi, CC_LT; call a32_emit_b_ph; push rax    # [1] err
    mov edi, CC_NE; call a32_emit_b_ph; push rax    # [2] parent
    # child: argv on stack = {"/bin/sh", "-c", cmd, NULL}
    mov edi, 0xE24DD010; call a32_emit32            # sub sp, sp, #16
    lea rdi, [rip + .La32_s_sh]; mov esi, 7; call a32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D0000; call a32_emit32            # [sp+0] = "/bin/sh"
    lea rdi, [rip + .La32_s_dashc]; mov esi, 2; call a32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call a32_mov_abs
    mov edi, 0xE58D1004; call a32_emit32            # [sp+4] = "-c"
    mov edi, 0xE58D4008; call a32_emit32            # [sp+8] = cmd
    mov edi, 0xE3A02000; call a32_emit32            # r2 = 0
    mov edi, 0xE58D200C; call a32_emit32            # [sp+12] = NULL
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (argv)
    mov edi, 0xE3A0700B; call a32_emit32            # SYS_execve = 11
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE3A0007F; call a32_emit32            # exit(127)
    mov edi, 0xE3A070F8; call a32_emit32
    mov edi, 0xEF000000; call a32_emit32
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [2]
    mov edi, 0xE24DD008; call a32_emit32            # sub sp, sp, #8
    mov edi, 0xE1A0100D; call a32_emit32            # r1 = sp (&status)
    mov edi, 0xE3A02000; call a32_emit32
    mov edi, 0xE3A03000; call a32_emit32
    mov edi, 0xE3A07072; call a32_emit32            # SYS_wait4 = 114
    mov edi, 0xEF000000; call a32_emit32
    mov edi, 0xE59D0000; call a32_emit32            # r0 = status
    mov edi, 0xE28DD008; call a32_emit32
    mov edi, 0xE1A00420; call a32_emit32            # lsr r0, r0, #8
    mov edi, 0xE20000FF; call a32_emit32            # and r0, r0, #0xFF
    mov edi, CC_AL; call a32_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b # [1]
    mov edi, 0xE3E00000; call a32_emit32            # mov r0, #-1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov edi, 0xE8BD8090; call a32_emit32

.La32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.La32_s_main:   .asciz "main"
.La32_s_true:   .asciz "true"
.La32_s_false:  .asciz "false"
.La32_s_empty:  .asciz ""
.La32_s_sh:     .asciz "/bin/sh"
.La32_s_dashc:  .asciz "-c"
.La32_s_trap:   .asciz "runtime error\n"
.La32_s_nop:    .asciz "nop"
.La32_s_wfi:    .asciz "wfi"
.La32_s_dmb:    .asciz "dmb"
.La32_e_nomain: .asciz "error[E0501]: no 'main' function found for ARM 32-bit target\n"
.La32_ty_size:
    .byte 0, 4, 4, 1, 4, 1, 2, 4, 1, 2, 4, 4, 4, 4, 0, 0
