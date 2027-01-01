# compiler/backend/arm32/win_arm32.s - Pure x86_64 ASM -> Native Windows ARM32 (ARMNT Thumb-2) Codegen
# Emits direct ARMv7-A Thumb-2 machine code for Windows ARM32 Console PE32 (.exe, Machine 0x01C4):
#   - 100% 32-bit Thumb-2 + aligned 16-bit pairs (zero A32 instructions, Windows ARMNT compliant)
#   - Direct kernel32.dll 32-bit IAT calls via movw/movt r12; ldr r12,[r12]; blx r12
#   - Hardware sdiv/udiv/mls, >4KB Windows stack guard probe loop, runtime safety traps (exit 101)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ WA32_MAX_JUMPS,  16384
.equ WA32_MAX_TRAPS,  65536
.equ WA32_HELPER_DIVMOD64, HELPER_PAR_FOR
.equ WA32_HELPER_MUL64,    HELPER_PAR_BINREC
.equ WA32_HELPER_SH64,     HELPER_PAR_SLICE_DC

# ARM condition codes
.equ W_EQ, 0x0
.equ W_NE, 0x1
.equ W_CS, 0x2
.equ W_CC, 0x3
.equ W_MI, 0x4
.equ W_PL, 0x5
.equ W_VS, 0x6
.equ W_VC, 0x7
.equ W_HI, 0x8
.equ W_LS, 0x9
.equ W_GE, 0xA
.equ W_LT, 0xB
.equ W_GT, 0xC
.equ W_LE, 0xD
.equ W_AL, 0xE

SEC_BSS
.p2align 3
wa32_frame_sz:     .quad 0
wa32_cur_vmeta:    .quad 0
wa32_cur_fn_idx:   .quad 0
wa32_loop_depth:   .quad 0
wa32_catch_off:    .quad 0
wa32_mark_bytes:   .quad 0
wa32_brk_cnt:      .quad 0
wa32_cnt_cnt:      .quad 0
wa32_brk_offs:     .quad 0
wa32_brk_depths:   .quad 0
wa32_cnt_offs:     .quad 0
wa32_cnt_depths:   .quad 0
wa32_trap_cnt:     .quad 0
wa32_trap_tab:     .quad 0                      # { b_off(4), trap_code(4), cond(4), pad(4) }

SEC_TEXT

wa32_ensure_bufs:
    cmp qword ptr [rip + wa32_brk_offs], 0
    jne 1f
    mov rdi, (WA32_MAX_JUMPS * 4) * 4 + (WA32_MAX_TRAPS * 16)
    call sys_mmap_anon
    mov qword ptr [rip + wa32_brk_offs], rax
    add rax, WA32_MAX_JUMPS * 4
    mov qword ptr [rip + wa32_brk_depths], rax
    add rax, WA32_MAX_JUMPS * 4
    mov qword ptr [rip + wa32_cnt_offs], rax
    add rax, WA32_MAX_JUMPS * 4
    mov qword ptr [rip + wa32_cnt_depths], rax
    add rax, WA32_MAX_JUMPS * 4
    mov qword ptr [rip + wa32_trap_tab], rax
1:  ret

# --- Low-Level Thumb-2 Instruction Emitters ---

# wa32_t2(edi=hw1, esi=hw2): emit 32-bit Thumb-2 instruction (4 bytes)
wa32_t2:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    mov word ptr [rcx + rax + 2], si
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

# wa32_mov_rr(edi=rd, esi=rm): 16-bit mov rd, rm + nop (4 bytes, works for all r0..r15)
wa32_mov_rr:
    mov eax, edi; and eax, 8; shl eax, 4        # D bit at bit 7
    and edi, 7; or eax, edi
    shl esi, 3; or eax, esi
    or eax, 0x4600
    mov edi, eax
    mov esi, 0xBF00                             # nop
    jmp wa32_t2

wa32_add_rodata:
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

# wa32_enc_movwt(edi=rd, esi=imm16, edx=is_movt) -> eax=hw1, edx=hw2
wa32_enc_movwt:
    mov r8d, esi; shr r8d, 12; and r8d, 0xF     # imm4
    mov r9d, esi; shr r9d, 11; and r9d, 1       # i
    mov r10d, esi; shr r10d, 8; and r10d, 7     # imm3
    mov r11d, esi; and r11d, 0xFF               # imm8
    mov eax, 0xF240
    test edx, edx; jz 1f
    mov eax, 0xF2C0
1:  shl r9d, 10; or eax, r9d; or eax, r8d
    shl r10d, 12; shl edi, 8
    mov edx, r10d; or edx, edi; or edx, r11d
    ret

wa32_movw:
    xor edx, edx; call wa32_enc_movwt
    mov edi, eax; mov esi, edx; jmp wa32_t2

wa32_movt:
    mov edx, 1; call wa32_enc_movwt
    mov edi, eax; mov esi, edx; jmp wa32_t2

wa32_mov_imm32:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    mov edi, ebx; mov esi, r12d; and esi, 0xFFFF; call wa32_movw
    mov esi, r12d; shr esi, 16
    test esi, esi; jz 1f
    mov edi, ebx; call wa32_movt
1:  pop r12; pop rbx; ret

wa32_mov_imm64:
    push rbx
    mov rbx, rdi
    xor edi, edi; mov esi, ebx; call wa32_mov_imm32
    mov edi, 1; mov rax, rbx; shr rax, 32; mov esi, eax; call wa32_mov_imm32
    pop rbx; ret

wa32_mov_imm64_regs:
    push rbx; push r12
    mov ebx, esi; mov r12, rdx
    mov esi, r12d; call wa32_mov_imm32
    mov edi, ebx; mov rax, r12; shr rax, 32; mov esi, eax; call wa32_mov_imm32
    pop r12; pop rbx; ret

# wa32_mov_abs(edi=rd, esi=PATCH_*, edx=target): movw rd, #0; movt rd, #0 + patch
wa32_mov_abs:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, ebx; xor esi, esi; call wa32_movw
    mov edi, ebx; xor esi, esi; call wa32_movt
    pop rdi
    mov esi, r12d; mov edx, r13d; xor ecx, ecx
    call patch_add
    pop r13; pop r12; pop rbx; ret

# wa32_patch_movwt(edi=code_off, esi=abs_val32): patches movw+movt pair preserving rd
wa32_patch_movwt:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi
    mov r13, qword ptr [rip + g_code_buf]
    movzx edi, word ptr [r13 + rbx + 2]
    shr edi, 8; and edi, 0xF                    # extract rd
    push rdi
    mov esi, r12d; and esi, 0xFFFF; xor edx, edx; call wa32_enc_movwt
    mov word ptr [r13 + rbx + 0], ax
    mov word ptr [r13 + rbx + 2], dx
    pop rdi
    mov esi, r12d; shr esi, 16; mov edx, 1; call wa32_enc_movwt
    mov word ptr [r13 + rbx + 4], ax
    mov word ptr [r13 + rbx + 6], dx
    pop r13; pop r12; pop rbx; ret

# wa32_push(edi=reg): str.w reg, [sp, #-4]!
wa32_push:
    shl edi, 12; or edi, 0x0D04
    mov esi, edi; mov edi, 0xF84D; jmp wa32_t2

# wa32_pop(edi=reg): ldr.w reg, [sp], #4
wa32_pop:
    shl edi, 12; or edi, 0x0B04
    mov esi, edi; mov edi, 0xF85D; jmp wa32_t2

# wa32_call_iat(edi=WIN_IAT_*): movw/movt r12, IAT[slot]; ldr.w r12, [r12]; blx r12; nop
wa32_call_iat:
    push rbx
    mov ebx, edi
    mov edi, 12; mov esi, PATCH_IAT; mov edx, ebx; call wa32_mov_abs
    mov edi, 0xF8DC; mov esi, 0xC000; call wa32_t2 # ldr.w r12, [r12, #0]
    mov edi, 0x47E0; mov esi, 0xBF00; call wa32_t2 # blx r12; nop
    pop rbx; ret

# wa32_emit_b_ph(edi=cond): emits placeholder T4 b.w (if W_AL) or T3 b<cond>.w -> eax=insn_off
wa32_emit_b_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    cmp edi, W_AL; je 1f
    shl edi, 6; or edi, 0xF000
    mov esi, 0x8000
    call wa32_t2
    pop rax; ret
1:  mov edi, 0xF000; mov esi, 0x9000
    call wa32_t2
    pop rax; ret

# wa32_patch_b_uncond(edi=off, esi=target, edx=is_bl): patches T4 b.w (edx=0) or T1 bl (edx=1)
wa32_patch_b_uncond:
    push rbx
    mov rbx, qword ptr [rip + g_code_buf]
    sub esi, edi; sub esi, 4                    # rel = target - (pc + 4)
    sar esi, 1                                  # halfword offset
    mov r8d, esi; shr r8d, 23; and r8d, 1       # S
    mov r9d, esi; shr r9d, 22; and r9d, 1       # I1
    mov r10d, esi; shr r10d, 21; and r10d, 1    # I2
    xor r9d, r8d; xor r9d, 1                    # J1 = ~(I1 ^ S)
    xor r10d, r8d; xor r10d, 1                  # J2 = ~(I2 ^ S)
    mov r11d, esi; shr r11d, 11; and r11d, 0x3FF # imm10
    and esi, 0x7FF                              # imm11
    mov eax, 0xF000; shl r8d, 10; or eax, r8d; or eax, r11d
    mov ecx, 0x9000
    test edx, edx; jz 1f
    mov ecx, 0xD000
1:  shl r9d, 13; shl r10d, 11; or ecx, r9d; or ecx, r10d; or ecx, esi
    mov word ptr [rbx + rdi + 0], ax
    mov word ptr [rbx + rdi + 2], cx
    pop rbx; ret

wa32_patch_here:
    mov rsi, qword ptr [rip + g_code_len]
    jmp wa32_patch_b

# wa32_patch_b(edi=off, esi=target): auto-detects T4 b.w vs T3 b<cond>.w and patches
wa32_patch_b:
    mov rax, qword ptr [rip + g_code_buf]
    movzx edx, word ptr [rax + rdi + 2]
    test edx, 0x1000
    jz .Lwpb_cond
    xor edx, edx
    jmp wa32_patch_b_uncond
.Lwpb_cond:
    # T3 b<cond>.w: preserve cond (bits 9:6 of hw1), encode S:J2:J1:imm6:imm11
    push rbx
    mov rbx, rax
    movzx r8d, word ptr [rbx + rdi + 0]
    and r8d, 0x03C0                             # cond << 6
    sub esi, edi; sub esi, 4
    sar esi, 1
    mov r9d, esi; shr r9d, 19; and r9d, 1       # S
    mov r10d, esi; shr r10d, 18; and r10d, 1    # J2
    mov r11d, esi; shr r11d, 17; and r11d, 1    # J1
    mov ecx, esi; shr ecx, 11; and ecx, 0x3F    # imm6
    and esi, 0x7FF                              # imm11
    mov eax, 0xF000; shl r9d, 10; or eax, r9d; or eax, r8d; or eax, ecx
    mov edx, 0x8000; shl r11d, 13; shl r10d, 11; or edx, r11d; or edx, r10d; or edx, esi
    mov word ptr [rbx + rdi + 0], ax
    mov word ptr [rbx + rdi + 2], dx
    pop rbx; ret

# wa32_emit_bl_helper(edi=helper_id)
wa32_emit_bl_helper:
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
    mov edi, 0xF000; mov esi, 0xD000; call wa32_t2
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; xor ecx, ecx
    call patch_add
    pop rbx; ret

# wa32_emit_b_trap(edi=cond, esi=trap_code)
wa32_emit_b_trap:
    push rbx
    mov ebx, esi
    call wa32_emit_b_ph
    mov rcx, qword ptr [rip + wa32_trap_cnt]
    mov rdx, qword ptr [rip + wa32_trap_tab]
    shl rcx, 4
    mov dword ptr [rdx + rcx + 0], eax
    mov dword ptr [rdx + rcx + 4], ebx
    inc qword ptr [rip + wa32_trap_cnt]
    cmp qword ptr [rip + wa32_trap_cnt], WA32_MAX_TRAPS
    jb 1f
    # Patch this batch before reusing the table. Normal execution skips it.
    mov edi, W_AL; call wa32_emit_b_ph; push rax
    call wa32_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
1:  pop rbx; ret

wa32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + wa32_trap_cnt]
    test r12, r12; jz .Lwft_done
    xor r13d, r13d
.Lwft_loop:
    cmp r13, r12; jae .Lwft_done
    mov rbx, qword ptr [rip + wa32_trap_tab]
    mov rax, r13; shl rax, 4
    mov edi, dword ptr [rbx + rax + 0]
    mov esi, dword ptr [rbx + rax + 4]
    push rsi
    mov rsi, qword ptr [rip + g_code_len]
    call wa32_patch_b
    pop rsi
    xor edi, edi; call wa32_mov_imm32
    mov edi, HELPER_TRAP; call wa32_emit_bl_helper
    inc r13; jmp .Lwft_loop
.Lwft_done:
    mov qword ptr [rip + wa32_trap_cnt], 0
    pop r13; pop r12; pop rbx; ret

# --- Local Variable Access (below fp = r11) ---

wa32_var_type:
    mov rax, qword ptr [rip + wa32_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# wa32_lea_off(edi=off, esi=dst_reg): dst_reg = fp - off
wa32_lea_off:
    push rbx; push r12
    mov ebx, esi; mov r12d, edi
    cmp r12d, 4096; jae 1f
    # subw dst, r11, #off
    mov eax, r12d; shr eax, 11; and eax, 1; shl eax, 10; or eax, 0xF2AB
    mov ecx, r12d; shr ecx, 8; and ecx, 7; shl ecx, 12
    shl ebx, 8; or ecx, ebx
    and r12d, 0xFF; or ecx, r12d
    mov edi, eax; mov esi, ecx; call wa32_t2
    pop r12; pop rbx; ret
1:  mov edi, 12; mov esi, r12d; call wa32_mov_imm32
    # sub.w dst, r11, r12
    mov edi, 0xEBAB; shl ebx, 8; mov esi, ebx; or esi, 12; call wa32_t2
    pop r12; pop rbx; ret

# wa32_lea_var(edi=var_id, esi=dst_reg): dst_reg = fp - off
wa32_lea_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp wa32_lea_off

# wa32_load_var_off(edi=off, esi=dst_reg): dst_reg = [fp - off]
wa32_load_var_off:
    push rbx; push r12
    mov ebx, esi; mov r12d, edi
    cmp r12d, 256; jae 1f
    # ldr.w dst, [r11, #-off]
    mov edi, 0xF85B
    mov esi, ebx; shl esi, 12; or esi, 0x0C00; or esi, r12d
    call wa32_t2
    pop r12; pop rbx; ret
1:  mov edi, r12d; mov esi, 12; call wa32_lea_off
    mov edi, 0xF8DC
    mov esi, ebx; shl esi, 12
    call wa32_t2
    pop r12; pop rbx; ret

# wa32_store_var_off(edi=off, esi=src_reg): [fp - off] = src_reg
wa32_store_var_off:
    push rbx; push r12
    mov ebx, esi; mov r12d, edi
    cmp r12d, 256; jae 1f
    # str.w src, [r11, #-off]
    mov edi, 0xF84B
    mov esi, ebx; shl esi, 12; or esi, 0x0C00; or esi, r12d
    call wa32_t2
    pop r12; pop rbx; ret
1:  mov edi, r12d; mov esi, 12; call wa32_lea_off
    mov edi, 0xF8CC
    mov esi, ebx; shl esi, 12
    call wa32_t2
    pop r12; pop rbx; ret

# wa32_load_var(edi=var_id, esi=dst_reg): dst_reg = [fp - off]
wa32_load_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp wa32_load_var_off

# wa32_store_var(edi=var_id, esi=src_reg): [fp - off] = src_reg
wa32_store_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp wa32_store_var_off

wa32_is_64:
    cmp edi, TY_I64; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# wa32_load_var64(edi=var_id, esi=lo_reg, edx=hi_reg)
wa32_load_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call wa32_load_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call wa32_load_var_off
    pop r12; pop rbx; ret

# wa32_store_var64(edi=var_id, esi=lo_reg, edx=hi_reg)
wa32_store_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call wa32_store_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call wa32_store_var_off
    pop r12; pop rbx; ret

wa32_load_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call wa32_is_64; test eax, eax; jz 1f
    mov edi, ebx; xor esi, esi; mov edx, 1; call wa32_load_var64
    pop rbx; ret
1:  mov edi, ebx; xor esi, esi; call wa32_load_var
    pop rbx; ret

wa32_store_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call wa32_is_64; test eax, eax; jz 1f
    mov edi, ebx; xor esi, esi; mov edx, 1; call wa32_store_var64
    pop rbx; ret
1:  mov edi, ebx; xor esi, esi; call wa32_store_var
    pop rbx; ret

# wa32_load_r2(edi=elem_ty): r1:r0 (or r0) = [r2]
wa32_load_r2:
    cmp edi, TY_I64;  je 5f
    cmp edi, TY_U64;  je 5f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    mov edi, 0xF8D2; xor esi, esi; jmp wa32_t2      # ldr.w r0, [r2, #0]
1:  mov edi, 0xF992; xor esi, esi; jmp wa32_t2      # ldrsb.w r0, [r2, #0]
2:  mov edi, 0xF892; xor esi, esi; jmp wa32_t2      # ldrb.w r0, [r2, #0]
3:  mov edi, 0xF9B2; xor esi, esi; jmp wa32_t2      # ldrsh.w r0, [r2, #0]
4:  mov edi, 0xF8B2; xor esi, esi; jmp wa32_t2      # ldrh.w r0, [r2, #0]
5:  mov edi, 0xF8D2; xor esi, esi; call wa32_t2     # ldr.w r0, [r2, #0]
    mov edi, 0xF8D2; mov esi, 0x1004; jmp wa32_t2   # ldr.w r1, [r2, #4]

# wa32_store_r2(edi=elem_ty): [r2] = r1:r0 (or r0)
wa32_store_r2:
    cmp edi, TY_I64;  je 3f
    cmp edi, TY_U64;  je 3f
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0xF8C2; xor esi, esi; jmp wa32_t2      # str.w r0, [r2, #0]
1:  mov edi, 0xF882; xor esi, esi; jmp wa32_t2      # strb.w r0, [r2, #0]
2:  mov edi, 0xF8A2; xor esi, esi; jmp wa32_t2      # strh.w r0, [r2, #0]
3:  mov edi, 0xF8C2; xor esi, esi; call wa32_t2     # str.w r0, [r2, #0]
    mov edi, 0xF8C2; mov esi, 0x1004; jmp wa32_t2   # str.w r1, [r2, #4]

wa32_is_unsigned:
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    cmp edi, TY_U32; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

wa32_emit_wrap:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    ret
1:  mov edi, 0xFA4F; mov esi, 0xF080; jmp wa32_t2   # sxtb.w r0, r0
2:  mov edi, 0xFA5F; mov esi, 0xF080; jmp wa32_t2   # uxtb.w r0, r0
3:  mov edi, 0xFA0F; mov esi, 0xF080; jmp wa32_t2   # sxth.w r0, r0
4:  mov edi, 0xFA1F; mov esi, 0xF080; jmp wa32_t2   # uxth.w r0, r0

wa32_emit_norm_check:
    push rbx; mov ebx, edi
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 2f
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_U8;  je 1f
    cmp ebx, TY_I16; je 1f
    cmp ebx, TY_U16; je 1f
    pop rbx; ret
1:  mov edi, 12; xor esi, esi; call wa32_mov_rr     # mov r12, r0
    mov edi, ebx; call wa32_emit_wrap
    mov edi, 0xEBB0; mov esi, 0x0F0C; call wa32_t2  # cmp.w r0, r12
    mov edi, W_NE; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    pop rbx; ret
2:  mov edi, ebx; call wa32_emit_wrap
    pop rbx; ret

wa32_emit_elem_addr:
    push rbx; push r12; push r13; push r14
    mov ebx, edi; mov r12d, esi; mov r13d, edx; mov r14d, ecx
    test r13d, r13d; jz 0f
    test r14d, r14d; jz 0f
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_NE; mov esi, TRAP_INDEX; call wa32_emit_b_trap
0:  movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .Lwea_slice
    test r13d, r13d; jz 1f
    mov edi, 2; mov esi, r12d; shr esi, 16; call wa32_mov_imm32
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2  # cmp.w r0, r2
    mov edi, W_CS; mov esi, TRAP_INDEX; call wa32_emit_b_trap
1:  mov edi, ebx; mov esi, 2; call wa32_lea_var
    jmp .Lwea_scale
.Lwea_slice:
    test r13d, r13d; jz 1f
    lea edi, [ebx + 1]; mov esi, 2; call wa32_load_var
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2
    mov edi, W_CS; mov esi, TRAP_INDEX; call wa32_emit_b_trap
1:  mov edi, ebx; mov esi, 2; call wa32_load_var
.Lwea_scale:
    mov eax, r12d; and eax, 15
    lea rcx, [rip + .Lwa32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    cmp eax, 1; je 3f
    cmp eax, 2; je 2f
    cmp eax, 8; je 4f
    mov edi, 0xEB02; mov esi, 0x0280; call wa32_t2  # add.w r2, r2, r0, lsl #2
    pop r14; pop r13; pop r12; pop rbx; ret
4:  mov edi, 0xEB02; mov esi, 0x02C0; call wa32_t2  # add.w r2, r2, r0, lsl #3
    pop r14; pop r13; pop r12; pop rbx; ret
2:  mov edi, 0xEB02; mov esi, 0x0240; call wa32_t2  # add.w r2, r2, r0, lsl #1
    pop r14; pop r13; pop r12; pop rbx; ret
3:  mov edi, 0xEB02; mov esi, 0x0200; call wa32_t2  # add.w r2, r2, r0
    pop r14; pop r13; pop r12; pop rbx; ret

wa32_emit_memcpy:
    test edi, edi; jz 9f
    push r12
    mov esi, edi; mov edi, 3; call wa32_mov_imm32
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xF811; mov esi, 0x0B01; call wa32_t2  # ldrb.w r0, [r1], #1
    mov edi, 0xF802; mov esi, 0x0B01; call wa32_t2  # strb.w r0, [r2], #1
    mov edi, 0xF1A3; mov esi, 0x0301; call wa32_t2  # sub.w r3, r3, #1
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r12d; call wa32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    pop r12
9:  ret

wa32_emit_init_agg:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov ebx, esi; mov r13d, edx
    cmp r12, -1; je .Lwia_ret
    mov r14, r12; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_ARRAY_LIT; jne 10f
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lwia_rep
    jmp .Lwia_lit
10: mov rdi, r12; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    mov edi, ebx; mov esi, 2; call wa32_lea_var
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE + 16; jae 1f
    and eax, 15
    lea rcx, [rip + .Lwa32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    mov ecx, r13d; shr ecx, 16; imul eax, ecx; jmp 2f
1:  mov edi, r13d; call ty_agg_size
2:  mov edi, eax; call wa32_emit_memcpy
    jmp .Lwia_ret
.Lwia_lit:
    mov r15d, r13d; and r15d, 15
    lea rax, [rip + .Lwa32_ty_size]
    movzx r13d, byte ptr [rax + r15]
    mov r14, qword ptr [r14 + NODE_OFF_A]
    xor ecx, ecx
.Lwia_lloop:
    cmp r14, -1; je .Lwia_ret
    push rcx
    mov rdi, r14; call wa32_emit_expr
    mov edi, ebx; mov esi, 2; call wa32_lea_var
    pop rcx
    push rcx
    test ecx, ecx; jz 1f
    mov esi, ecx; imul esi, r13d
    mov edi, 3; call wa32_mov_imm32
    mov edi, 0xEB02; mov esi, 0x0203; call wa32_t2  # add.w r2, r2, r3
1:  mov edi, r15d; call wa32_store_r2
    pop rcx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx; jmp .Lwia_lloop
.Lwia_rep:
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xE92D; mov esi, 0x0003; call wa32_t2  # push.w {r0, r1}
    mov edi, ebx; mov esi, 2; call wa32_lea_var
    mov edi, 3; mov esi, r13d; shr esi, 16; call wa32_mov_imm32
    mov edi, 0xE8BD; mov esi, 0x0003; call wa32_t2  # pop.w {r0, r1}
    mov r15d, r13d; and r15d, 15
    lea rsi, [rip + .Lwa32_ty_size]
    movzx r13d, byte ptr [rsi + r15]
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, r15d; call wa32_store_r2
    mov edi, 0xF102; mov esi, 0x0200; or esi, r13d; call wa32_t2 # add.w r2, r2, #elem_sz
    mov edi, 0xF1A3; mov esi, 0x0301; call wa32_t2  # sub.w r3, r3, #1
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r14d; call wa32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
.Lwia_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# ==============================================================================
# Entry Point: win_arm32_codegen() -> 0 ok, -1 err
# ==============================================================================
.global win_arm32_codegen
win_arm32_codegen:
    push rbp; mov rbp, rsp
    sub rsp, 16                                     # [rbp-8] = idata_va
    push rbx; push r12; push r13; push r14; push r15

    call wa32_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + wa32_loop_depth], 0
    mov qword ptr [rip + wa32_mark_bytes], 0
    call cg_detect_prog_mt
    mov qword ptr [rip + wa32_brk_cnt], 0
    mov qword ptr [rip + wa32_cnt_cnt], 0
    mov qword ptr [rip + wa32_trap_cnt], 0

    lea rdi, [rip + .Lwa32_s_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .Lwa32_has_main
    mov edi, STDERR_FD; lea rsi, [rip + .Lwa32_e_nomain]; call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .Lwa32_ret

.Lwa32_has_main:
    mov rbx, rax
    # _start: bl main; mov r0, #0; call ExitProcess
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xF000; mov esi, 0xD000; call wa32_t2
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    xor edi, edi; xor esi, esi; call wa32_mov_imm32
    mov edi, WIN_IAT_EXIT_PROCESS; call wa32_call_iat

    xor r12d, r12d
.Lwa32_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .Lwa32_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call wa32_emit_fn
1:  inc r12; jmp .Lwa32_fn_loop

.Lwa32_helpers:
    call wa32_emit_runtime_helpers

    # Resolve patches for PE32: ImageBase=0x00400000, .text RVA=0x1000
    mov r14d, 0x00401000                            # text_va
    mov rax, qword ptr [rip + g_code_len]
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax; jnz 1f; mov eax, 1
1:  add rax, 0xFFF; and rax, -0x1000
    lea r15d, [eax + 0x00401000]                    # data_va (.data/.bss)
    mov r9, qword ptr [rip + g_bss_size]
    add r9, 64 + 0xFFF; and r9, -0x1000
    cmp r9, 0x1000; jae 2f; mov r9d, 0x1000
2:  lea eax, [r15d + r9d]                           # idata_va (.idata)
    mov dword ptr [rbp - 8], eax

    xor r12d, r12d
.Lwa32_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .Lwa32_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lwa32p_fn
    cmp eax, PATCH_HELPER;  je .Lwa32p_helper
    cmp eax, PATCH_RODATA;  je .Lwa32p_rodata
    cmp eax, PATCH_BSS;     je .Lwa32p_bss
    cmp eax, PATCH_IAT;     je .Lwa32p_iat
    jmp .Lwa32p_next

.Lwa32p_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov r8, qword ptr [rip + g_code_buf]
    movzx eax, word ptr [r8 + rcx]
    and eax, 0xF800
    cmp eax, 0xF000; jne 1f                         # BL?
    mov edi, ecx; mov edx, 1; call wa32_patch_b_uncond; jmp .Lwa32p_next
1:  # Function pointer (Thumb bit 0 = 1!)
    lea esi, [esi + r14d + 1]
    mov edi, ecx; call wa32_patch_movwt; jmp .Lwa32p_next

.Lwa32p_helper:
    lea rax, [rip + g_helper_offs]
    mov esi, dword ptr [rax + rdx * 8]
    mov edi, ecx; mov edx, 1; call wa32_patch_b_uncond; jmp .Lwa32p_next

.Lwa32p_rodata:
    mov rax, qword ptr [rip + g_code_len]
    lea esi, [eax + r14d]
    add esi, edx
    mov edi, ecx; call wa32_patch_movwt; jmp .Lwa32p_next

.Lwa32p_bss:
    lea esi, [r15d + edx]
    mov edi, ecx; call wa32_patch_movwt; jmp .Lwa32p_next

.Lwa32p_iat:
    mov esi, dword ptr [rbp - 8]
    lea esi, [esi + edx * 4]
    mov edi, ecx; call wa32_patch_movwt

.Lwa32p_next:
    inc r12; jmp .Lwa32_ploop

.Lwa32_pdone:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .Lwa32_ret
    mov rax, -1
.Lwa32_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Function Emitter ---

wa32_emit_epilogue:
    # Early scalar returns skip the loop tail. Rewind the outermost mark
    # in this frame, preserving r0 and any caller-owned arena allocations.
    cmp qword ptr [rip + wa32_mark_bytes], 0; je 1f
    mov esi, dword ptr [rip + wa32_frame_sz]; add esi, 16
    mov edi, 12; call wa32_mov_imm32
    mov edi, 0xEBAB; mov esi, 0x030C; call wa32_t2  # sub.w r3, r11, r12
    mov edi, 0xE92D; mov esi, 0x0003; call wa32_t2  # push.w {r0, r1}
    mov edi, HELPER_STR_SCOPE; call wa32_emit_bl_helper
    mov edi, 0xE8BD; mov esi, 0x0003; call wa32_t2  # pop.w {r0, r1}
1:
    mov edi, 13; mov esi, 11; call wa32_mov_rr      # mov sp, fp
    mov edi, 0xE8BD; mov esi, 0x8800; jmp wa32_t2   # pop.w {fp, pc}

wa32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + wa32_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + wa32_cur_vmeta], rdx

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + wa32_cur_vmeta]
.Lwf_layout:
    cmp r8d, r13d; jae .Lwf_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lwf_lscalar
    cmp edx, TY_SLICE_BASE; jb .Lwf_lagg
    cmp edx, TY_ARRAY_BASE; jb .Lwf_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lwf_lagg
    and edx, 15
    lea rdi, [rip + .Lwa32_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lwf_lnext
.Lwf_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .Lwf_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lwf_lnext
.Lwf_lscalar:
    cmp edx, TY_I64; je 10f
    cmp edx, TY_U64; jne 11f
10: add r9d, 8
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lwf_lnext
11: add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lwf_lnext:
    inc r8d; jmp .Lwf_layout

.Lwf_ldone:
    add r9d, 7; and r9d, -8
    mov qword ptr [rip + wa32_frame_sz], r9

    # Prologue: push.w {fp, lr}; mov fp, sp; sub sp, sp, frame (with >4KB Windows guard probe!)
    mov edi, 0xE92D; mov esi, 0x4800; call wa32_t2  # push.w {fp, lr}
    mov edi, 11; mov esi, 13; call wa32_mov_rr      # mov fp, sp
    test r9d, r9d; jz .Lwf_params
    cmp r9d, 4096; ja .Lwf_probe
    mov edi, 12; mov esi, r9d; call wa32_mov_imm32
    mov edi, 0xEBAD; mov esi, 0x0D0C; call wa32_t2  # sub.w sp, sp, r12
    jmp .Lwf_params
.Lwf_probe:
    # Windows ARM32 >4KB stack guard page probe loop (r0 = remaining, r12 = 4096)
    xor edi, edi; mov esi, r9d; call wa32_mov_imm32
    mov edi, 12; mov esi, 4096; call wa32_mov_imm32
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xEBB0; mov esi, 0x0F0C; call wa32_t2  # cmp.w r0, r12
    mov edi, W_LS; call wa32_emit_b_ph; mov r15, rax
    mov edi, 0xEBAD; mov esi, 0x0D0C; call wa32_t2  # sub.w sp, sp, r12 (4096)
    mov edi, 0xF8CD; xor esi, esi; call wa32_t2     # str.w r0, [sp, #0] (probe page)
    mov edi, 0xEBA0; mov esi, 0x000C; call wa32_t2  # sub.w r0, r0, r12
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r14d; call wa32_patch_b
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xEBAD; mov esi, 0x0D00; call wa32_t2  # sub.w sp, sp, r0
    mov edi, 0xF8CD; xor esi, esi; call wa32_t2     # str.w r0, [sp, #0]

.Lwf_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lwf_ploop
    mov edi, 0xF8DB; mov esi, 0x0008; call wa32_t2  # ldr.w r0, [fp, #8]
    xor edi, edi; xor esi, esi; call wa32_store_var
    mov ebx, 1
.Lwf_ploop:
    cmp r14, -1; je .Lwf_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 2f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0xF8DB; mov esi, r15d; call wa32_t2    # ldr.w r0, [fp, #(8+slot*4)]
    lea r15d, [ebx * 4 + 12]
    mov edi, 0xF8DB; mov esi, r15d; or esi, 0x1000; call wa32_t2 # ldr.w r1, [fp, #(12+slot*4)]
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_store_var64
    add ebx, 2; jmp 1f
2:  lea r15d, [ebx * 4 + 8]
    mov edi, 0xF8DB; mov esi, r15d; call wa32_t2    # ldr.w r0, [fp, #(8+slot*4)]
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; xor esi, esi; call wa32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0xF8DB; mov esi, r15d; call wa32_t2
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; xor esi, esi; call wa32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lwf_ploop

.Lwf_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call wa32_emit_block
    xor edi, edi; xor esi, esi; call wa32_mov_imm32
    mov edi, 1; xor esi, esi; call wa32_mov_imm32
    call wa32_emit_epilogue
    call wa32_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# Each eligible loop saves the current string arena on the guest stack.
# A catch outside the loop could bypass cleanup. Keep such loops unmarked.
wa32_mark_strings:
    xor eax, eax
    cmp qword ptr [rip + wa32_catch_off], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + wa32_cur_fn_idx]
    mov rdx, qword ptr [rip + wa32_cur_vmeta]
    call cg_check_str_loop
    cmp eax, 1; jne 1f                    # only plain rewind (no HELPER_STR_EVAC here)
    # Reserve a zero-initialized first block in .data. Even a zero-trip
    # loop needs no VirtualAlloc call. Existing allocations remain intact.
    mov edi, 3; mov esi, PATCH_BSS; xor edx, edx; call wa32_mov_abs
    mov edi, 0xE893; mov esi, 0x0007; call wa32_t2  # ldm.w r3, {r0-r2}
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF103; mov esi, 24; call wa32_t2      # add.w r0, r3, #24
    mov edi, 1; mov esi, 65536; call wa32_mov_imm32
    mov edi, 0xE883; mov esi, 0x0003; call wa32_t2  # stm.w r3, {r0-r1}
    pop rdi; call wa32_patch_here
    mov edi, 0xE92D; mov esi, 0x000F; call wa32_t2  # push.w {r0-r3}
    add qword ptr [rip + wa32_mark_bytes], 16
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# Continue and normal fall-through share cleanup before the next iteration.
wa32_next_iteration:
    push rdi
    mov rdi, qword ptr [rip + g_code_len]; call wa32_patch_continues
    pop rdi
    test edi, edi; jz 1f
    mov edi, 3; mov esi, 13; call wa32_mov_rr
    mov edi, HELPER_STR_SCOPE; jmp wa32_emit_bl_helper
1:  ret

wa32_end_strings:
    test edi, edi; jz 1f
    mov edi, 3; mov esi, 13; call wa32_mov_rr
    mov edi, HELPER_STR_SCOPE; call wa32_emit_bl_helper
    mov edi, 0xF10D; mov esi, 0x0D10; call wa32_t2  # add.w sp, sp, #16
    sub qword ptr [rip + wa32_mark_bytes], 16
1:  ret

# --- Statements ---

wa32_emit_block:
    cmp rdi, -1; je 1f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp wa32_emit_stmts
1:  ret

wa32_emit_stmts:
    push rbx; mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call wa32_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx; ret

wa32_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lws_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;          je .Lws_let
    cmp eax, NODE_ASSIGN;       je .Lws_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lws_idx_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lws_field_assign
    cmp eax, NODE_IF;           je .Lws_if
    cmp eax, NODE_WHILE;        je .Lws_while
    cmp eax, NODE_FOR;          je .Lws_for
    cmp eax, NODE_FOR_RANGE;    je .Lws_for_range
    cmp eax, NODE_FOR_EACH;     je .Lws_for_each
    cmp eax, NODE_SWITCH;       je .Lws_switch
    cmp eax, NODE_TRY;          je .Lws_try
    cmp eax, NODE_BREAK;        je .Lws_break
    cmp eax, NODE_CONTINUE;     je .Lws_continue
    cmp eax, NODE_RETURN;       je .Lws_return
    cmp eax, NODE_EXPR_STMT;    je .Lws_expr
    cmp eax, NODE_BLOCK;        je .Lws_block
    jmp .Lws_ret

.Lws_let:
.Lws_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call wa32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .Lws_sc
    cmp ecx, TY_SLICE_BASE; jb .Lws_agg
    cmp ecx, TY_ARRAY_BASE; jb .Lws_sc
    cmp ecx, TY_ENUM_BASE; jb .Lws_agg
    mov edi, r14d; call ty_agg_size
    test eax, eax; jz .Lws_sc                       # unit enum
.Lws_agg:
    # A shallow copy would let two mutable builders share the same storage.
    cmp r14b, TY_SB; jne 1f
    test r14d, VMETA_BYREF; jnz .Lws_unsupported
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lws_unsupported
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lws_unsupported
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_SB_NEW; jne .Lws_unsupported
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call wa32_emit_init_agg; jmp .Lws_ret
.Lws_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, ebx; mov esi, r14d; call wa32_store_var_typed; jmp .Lws_ret

.Lws_idx_assign:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call wa32_is_64; mov ecx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1; call wa32_emit_elem_addr
    mov edi, 2; call wa32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 2; call wa32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jnz 10f
    xor edi, edi; call wa32_push
    mov edi, 2; call wa32_push
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_load_r2
    mov edi, 2; call wa32_pop
    mov edi, 1; call wa32_pop
    mov edi, 2; call wa32_push
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call wa32_emit_binop
    mov edi, 2; call wa32_pop
    jmp 1f
10: mov edi, 0xE92D; mov esi, 0x0007; call wa32_t2  # push.w {r0, r1, r2}
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_load_r2
    mov edi, 0xE8BD; mov esi, 0x000C; call wa32_t2  # pop.w {r2, r3}
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call wa32_emit_binop64
    mov edi, 2; call wa32_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_store_r2
    jmp .Lws_ret

.Lws_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    test ecx, ecx; jz 1f
    mov edi, 1; mov esi, ecx; call wa32_mov_imm32
    mov edi, 0xEB00; mov esi, 0x0001; call wa32_t2
1:  xor edi, edi; call wa32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 2; call wa32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jnz 10f
    xor edi, edi; call wa32_push
    mov edi, 2; call wa32_push
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_load_r2
    mov edi, 2; call wa32_pop
    mov edi, 1; call wa32_pop
    mov edi, 2; call wa32_push
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call wa32_emit_binop
    mov edi, 2; call wa32_pop
    jmp 2f
10: mov edi, 0xE92D; mov esi, 0x0007; call wa32_t2  # push.w {r0, r1, r2}
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_load_r2
    mov edi, 0xE8BD; mov esi, 0x000C; call wa32_t2  # pop.w {r2, r3}
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call wa32_emit_binop64
    mov edi, 2; call wa32_pop
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 3f; mov edi, TY_I32
3:  call wa32_store_r2; jmp .Lws_ret

.Lws_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2  # cmp.w r0, #0
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call wa32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lws_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lws_ret

.Lws_while:
    call wa32_mark_strings; push rax
    inc qword ptr [rip + wa32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_block
    mov edi, dword ptr [rsp]; call wa32_next_iteration
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call wa32_patch_b
    mov rdi, r15; call wa32_patch_breaks
    pop rdi; call wa32_end_strings
    dec qword ptr [rip + wa32_loop_depth]
    jmp .Lws_ret

.Lws_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_stmt
    call wa32_mark_strings; push rax
    inc qword ptr [rip + wa32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call wa32_emit_block
    mov edi, dword ptr [rsp]; call wa32_next_iteration
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call wa32_emit_stmt
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, r15d; call wa32_patch_b
2:  mov rdi, r15; call wa32_patch_breaks
    pop rdi; call wa32_end_strings
    dec qword ptr [rip + wa32_loop_depth]
    jmp .Lws_ret

.Lws_for_range:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call wa32_var_type; mov ebx, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call wa32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, ebx; call wa32_store_var_typed
    call wa32_mark_strings; push rax
    inc qword ptr [rip + wa32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, ebx; call wa32_is_64; test eax, eax; jnz .Lwfr_cmp64
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 1; call wa32_load_var
    mov edi, 0xEBB0; mov esi, 0x0F01; call wa32_t2
    mov edi, ebx; call wa32_is_unsigned; test eax, eax; jnz 10f
    mov edi, W_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, W_GT; jmp 1f
10: mov edi, W_CS
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, W_HI
1:  call wa32_emit_b_ph; mov r14, rax
    jmp .Lwfr_body
.Lwfr_cmp64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_load_var64
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 2; mov edx, 3; call wa32_load_var64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 11f
    mov edi, 0xEBB0; mov esi, 0x0C02; call wa32_t2  # subs.w r12, r0, r2
    mov edi, 0xEB71; mov esi, 0x0C03; call wa32_t2  # sbcs.w r12, r1, r3
    mov edi, W_GE
    cmp ebx, TY_U64; jne 12f
    mov edi, W_CS; jmp 12f
11: mov edi, 0xEBB2; mov esi, 0x0C00; call wa32_t2  # subs.w r12, r2, r0
    mov edi, 0xEB73; mov esi, 0x0C01; call wa32_t2  # sbcs.w r12, r3, r1
    mov edi, W_LT
    cmp ebx, TY_U64; jne 12f
    mov edi, W_CC
12: call wa32_emit_b_ph; mov r14, rax
.Lwfr_body:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call wa32_emit_block
    mov edi, dword ptr [rsp]; call wa32_next_iteration
    mov edi, ebx; call wa32_is_64; test eax, eax; jnz 13f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2  # add.w r0, r0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_store_var
    jmp 14f
13: mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_load_var64
    mov edi, 0xF110; mov esi, 0x0001; call wa32_t2  # adds.w r0, r0, #1
    mov edi, 0xF141; mov esi, 0x0100; call wa32_t2  # adc.w r1, r1, #0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_store_var64
14: mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call wa32_patch_b
    mov rdi, r15; call wa32_patch_breaks
    pop rdi; call wa32_end_strings
    dec qword ptr [rip + wa32_loop_depth]
    jmp .Lws_ret

.Lws_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call wa32_var_type; mov r15d, eax
    xor edi, edi; xor esi, esi; call wa32_mov_imm32
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call wa32_store_var
    inc qword ptr [rip + wa32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call wa32_load_var
    movzx ecx, r15b
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, 1; mov esi, r15d; shr esi, 16; call wa32_mov_imm32; jmp 2f
1:  lea edi, [ebx + 1]; mov esi, 1; call wa32_load_var
2:  mov edi, 0xEBB0; mov esi, 0x0F01; call wa32_t2
    mov edi, W_CS; call wa32_emit_b_ph; mov r14, rax
    mov edi, ebx; mov esi, r15d; xor edx, edx; xor ecx, ecx; call wa32_emit_elem_addr
    mov edi, r15d; and edi, 15; call wa32_load_r2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r15d; and esi, 15; call wa32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call wa32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call wa32_patch_continues
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax; mov edi, eax; xor esi, esi; call wa32_load_var
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    pop rdi; xor esi, esi; call wa32_store_var
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call wa32_patch_b
    mov rdi, r15; call wa32_patch_breaks
    dec qword ptr [rip + wa32_loop_depth]
    jmp .Lws_ret

.Lws_try:
    # Emit the handler first so every failing ? can branch directly to it.
    # Discard pending expression operands before entering the catch block.
    mov edi, W_AL; call wa32_emit_b_ph; mov r13, rax
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 13; mov esi, 11; call wa32_mov_rr
    mov esi, dword ptr [rip + wa32_frame_sz]
    add esi, dword ptr [rip + wa32_mark_bytes]      # retain the enclosing loop marks
    mov edi, 12; call wa32_mov_imm32
    mov edi, 0xEBAD; mov esi, 0x0D0C; call wa32_t2  # sub.w sp, sp, r12
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call wa32_bind_payload
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_block
    mov edi, W_AL; call wa32_emit_b_ph; mov r15, rax
    mov edi, r13d; call wa32_patch_here
    mov r13, qword ptr [rip + wa32_catch_off]
    mov qword ptr [rip + wa32_catch_off], r14
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_block
    mov qword ptr [rip + wa32_catch_off], r13
    mov edi, r15d; call wa32_patch_here
    jmp .Lws_ret

.Lws_switch:
    # Save the scrutinee once in its assigned slot. A break or continue in
    # a case can then jump directly to the enclosing loop.
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    test eax, eax; jnz 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call wa32_store_var_typed; jmp 11f
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_store_var
11: xor ebx, ebx
    mov r13, qword ptr [r12 + NODE_OFF_B]
.Lws_case:
    cmp r13, -1; je .Lws_default
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_CASE_ENUM; jnz 1f
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call wa32_is_64
    test eax, eax; jnz .Lws_case64
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov r13, qword ptr [r14 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov esi, dword ptr [r13 + NODE_OFF_A]
    jmp 3f
.Lws_case64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_load_var64
    mov r13, qword ptr [r14 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [r13 + NODE_OFF_A]
    mov edi, 2; mov esi, 3; call wa32_mov_imm64_regs
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2  # cmp.w r0, r2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xEBB1; mov esi, 0x0F03; call wa32_t2  # cmp.w r1, r3
    mov edi, W_NE; call wa32_emit_b_ph; mov r15, rax
    mov rdi, qword ptr [r14 + NODE_OFF_C]; call wa32_emit_block
    mov edi, W_AL; call wa32_emit_b_ph; mov r13, rax
    pop rdi; call wa32_patch_here
    mov edi, r15d; call wa32_patch_here
    push r13; inc ebx
    movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lws_case
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    test eax, eax; jz 2f
    mov edi, 0xF8D0; xor esi, esi; call wa32_t2     # ldr.w r0, [r0] (tag)
2:  mov esi, dword ptr [r14 + NODE_OFF_EXTRA]
3:  mov edi, 1; call wa32_mov_imm32
    mov edi, 0xEBB0; mov esi, 0x0F01; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r15, rax

    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_CASE_ENUM; jz .Lws_case_body
    mov r13, qword ptr [r14 + NODE_OFF_B]
    cmp r13, -1; je .Lws_case_body
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_ENUM_BASE; jae .Lws_enum_bind
    # A Result stores one payload word/qword or an inline aggregate after its 8-byte header.
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, dword ptr [r13 + NODE_OFF_TYPE]
    call wa32_bind_payload
    jmp .Lws_case_body
.Lws_enum_bind:
    # Tagged enum fields occupy 8-byte slots. Wildcards still consume a slot.
    push r15
    mov r15d, 8
1:  shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_SYM], -1; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; call wa32_var_type
    mov edi, eax; call wa32_is_64; test eax, eax; jnz 10f
    mov edi, 0xF8D0; mov esi, r15d; call wa32_t2    # ldr.w r0, [r0, #offset]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; xor esi, esi; call wa32_store_var
    jmp 2f
10: mov edi, 0xF8D0; mov esi, r15d; or esi, 0x2000; call wa32_t2 # ldr.w r2, [r0, #offset]
    lea esi, [r15d + 4]; or esi, 0x1000
    mov edi, 0xF8D0; call wa32_t2                   # ldr.w r1, [r0, #(offset+4)]
    xor edi, edi; mov esi, 2; call wa32_mov_rr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call wa32_store_var64
2:  add r15d, 8
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r13, -1; jne 1b
    pop r15
.Lws_case_body:
    mov rdi, qword ptr [r14 + NODE_OFF_C]; call wa32_emit_block
    mov edi, W_AL; call wa32_emit_b_ph; push rax; inc ebx
    mov edi, r15d; call wa32_patch_here
    movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lws_case
.Lws_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call wa32_emit_block
1:  test ebx, ebx; jz .Lws_ret
    pop rdi; call wa32_patch_here
    dec ebx; jmp 1b

.Lws_break:
    mov edi, W_AL; call wa32_emit_b_ph
    mov rcx, qword ptr [rip + wa32_brk_cnt]
    cmp rcx, WA32_MAX_JUMPS; jae .Lws_too_many_jumps
    mov rdx, qword ptr [rip + wa32_brk_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + wa32_brk_depths]; mov eax, dword ptr [rip + wa32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + wa32_brk_cnt]; jmp .Lws_ret

.Lws_continue:
    mov edi, W_AL; call wa32_emit_b_ph
    mov rcx, qword ptr [rip + wa32_cnt_cnt]
    cmp rcx, WA32_MAX_JUMPS; jae .Lws_too_many_jumps
    mov rdx, qword ptr [rip + wa32_cnt_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + wa32_cnt_depths]; mov eax, dword ptr [rip + wa32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + wa32_cnt_cnt]; jmp .Lws_ret

.Lws_too_many_jumps:
    mov rdi, r12; call backend_unsupported_expr
    jmp .Lws_ret

.Lws_unsupported:
    mov rdi, r12; call backend_unsupported_expr; jmp .Lws_ret

.Lws_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 2f
    mov rax, qword ptr [rip + wa32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_SB; je .Lws_unsupported
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz 1f
    call wa32_emit_expr; jmp 3f
1:  mov r13, rax; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; mov esi, 2; call wa32_load_var
    mov edi, dword ptr [r13 + FN_OFF_RET_TYPE]; call ty_agg_size
    mov edi, eax; call wa32_emit_memcpy
    xor edi, edi; xor esi, esi; call wa32_load_var; jmp 3f
2:  xor edi, edi; xor esi, esi; call wa32_mov_imm32
    mov edi, 1; xor esi, esi; call wa32_mov_imm32
3:  call wa32_emit_epilogue; jmp .Lws_ret

.Lws_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr; jmp .Lws_ret
.Lws_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_stmts
.Lws_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# Bind the payload of the Result in r0 (at +8) to local edi, type esi.
wa32_bind_payload:
    cmp edi, -1; je 2f
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    mov edi, r12d; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r12d; call wa32_is_64
    test eax, eax; jnz 3f
    mov edi, 0xF8D0; mov esi, 8; call wa32_t2       # ldr.w r0, [r0, #8]
    mov edi, ebx; xor esi, esi; call wa32_store_var
    pop r12; pop rbx; ret
3:  mov edi, 0xF8D0; mov esi, 0x100C; call wa32_t2  # ldr.w r1, [r0, #12]
    mov edi, 0xF8D0; mov esi, 0x0008; call wa32_t2  # ldr.w r0, [r0, #8]
    mov edi, ebx; xor esi, esi; mov edx, 1; call wa32_store_var64
    pop r12; pop rbx; ret
1:  push rax
    mov edi, ebx; mov esi, 2; call wa32_lea_var
    mov edi, 0xF100; mov esi, 0x0108; call wa32_t2  # add.w r1, r0, #8
    pop rdi; call wa32_emit_memcpy
    pop r12; pop rbx
2:  ret

wa32_patch_breaks:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + wa32_loop_depth]
    mov rbx, qword ptr [rip + wa32_brk_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + wa32_brk_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + wa32_brk_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call wa32_patch_b
    mov qword ptr [rip + wa32_brk_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

wa32_patch_continues:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + wa32_loop_depth]
    mov rbx, qword ptr [rip + wa32_cnt_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + wa32_cnt_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + wa32_cnt_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call wa32_patch_b
    mov qword ptr [rip + wa32_cnt_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

# --- Binary Operations (r0 = lhs, r1 = rhs -> r0) ---
wa32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .Lwb_add
    cmp ebx, TOK_MINUS;      je .Lwb_sub
    cmp ebx, TOK_STAR;       je .Lwb_mul
    cmp ebx, TOK_SLASH;      je .Lwb_div
    cmp ebx, TOK_PERCENT;    je .Lwb_rem
    cmp ebx, TOK_AMP;        je .Lwb_and
    cmp ebx, TOK_PIPE;       je .Lwb_or
    cmp ebx, TOK_CARET;      je .Lwb_xor
    cmp ebx, TOK_SHL;        je .Lwb_shl
    cmp ebx, TOK_SHR;        je .Lwb_shr
    cmp ebx, TOK_EQ;         je .Lwb_eq
    cmp ebx, TOK_NEQ;        je .Lwb_neq
    cmp ebx, TOK_LT;         je .Lwb_lt
    cmp ebx, TOK_LE;         je .Lwb_le
    cmp ebx, TOK_GT;         je .Lwb_gt
    cmp ebx, TOK_GE;         je .Lwb_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lwb_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lwb_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lwb_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lwb_sat
    cmp ebx, TOK_MINUS_SAT;  je .Lwb_sat
    cmp ebx, TOK_STAR_SAT;   jne .Lwb_ret
    cmp r12d, TY_U32; je .Lwb_umul
    cmp r12d, TY_U64; je .Lwb_umul

# Align the N-bit value to the top of a 64-bit word, so saturation
# at either endpoint also gives the N-bit endpoint after shifting back.
# Scale both add/sub operands, but only one factor for multiplication.
.Lwb_sat:
    push r13
    lea rax, [rip + g_ty_width]
    movzx ecx, byte ptr [rax + r12]
    mov r13d, 32
    sub r13d, ecx
    shl r13d, 10                                    # Thumb-2 shift of 0, 16 or 24
    cmp ebx, TOK_STAR_SAT; je 1f
    mov edi, 0xEA4F; mov esi, 0x0301; or esi, r13d; call wa32_t2 # lsl.w r3, r1, shift
    mov edi, 2; xor esi, esi; call wa32_movw
    jmp 3f
1:  mov edi, 2; mov esi, 1; call wa32_mov_rr
    cmp r12d, TY_U8; jae 2f
    mov edi, 0xEA4F; mov esi, 0x73E1; call wa32_t2  # asr.w r3, r1, #31
    jmp 3f
2:  mov edi, 3; xor esi, esi; call wa32_movw
3:  mov edi, 0xEA4F; mov esi, 0x0100; or esi, r13d; call wa32_t2 # lsl.w r1, r0, shift
    xor edi, edi; xor esi, esi; call wa32_movw
    mov esi, TY_I64
    cmp r12d, TY_U8; jb 4f
    mov esi, TY_U64
4:  mov edi, ebx; call wa32_emit_binop64
    mov esi, 1                                      # mov.w r0, r1 if shift is zero
    test r13d, r13d; jz 5f
    mov esi, 0x21; cmp r12d, TY_U8; jb 5f           # asr.w r0, r1, shift
    mov esi, 0x11                                    # lsr.w r0, r1, shift
5:  mov edi, 0xEA4F; or esi, r13d; call wa32_t2
    pop r13
    jmp .Lwb_ret

.Lwb_addw:
    mov edi, 0xEB00; mov esi, 0x0001; call wa32_t2
    mov edi, r12d; call wa32_emit_wrap; jmp .Lwb_ret
.Lwb_subw:
    mov edi, 0xEBA0; mov esi, 0x0001; call wa32_t2
    mov edi, r12d; call wa32_emit_wrap; jmp .Lwb_ret
.Lwb_mulw:
    mov edi, 0xFB00; mov esi, 0xF001; call wa32_t2  # mul r0, r0, r1
    mov edi, r12d; call wa32_emit_wrap; jmp .Lwb_ret

.Lwb_add:
    mov edi, 0xEB10; mov esi, 0x0001; call wa32_t2  # adds.w r0, r0, r1
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, W_VS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
2:  mov edi, W_CS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
1:  mov edi, r12d; call wa32_emit_norm_check; jmp .Lwb_ret

.Lwb_sub:
    mov edi, 0xEBB0; mov esi, 0x0001; call wa32_t2  # subs.w r0, r0, r1
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, W_VS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
2:  mov edi, W_CC; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
1:  mov edi, r12d; call wa32_emit_norm_check; jmp .Lwb_ret

.Lwb_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je .Lwb_umul
    cmp r12d, TY_U64; je .Lwb_umul
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0xFB80; mov esi, 0x2301; call wa32_t2  # smull r2, r3, r0, r1
    xor edi, edi; mov esi, 2; call wa32_mov_rr
    mov edi, 0xEBB3; mov esi, 0x7FE0; call wa32_t2  # cmp.w r3, r0, asr #31
    mov edi, W_NE; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
.Lwb_umul:
    mov edi, 0xFBA0; mov esi, 0x2301; call wa32_t2  # umull r2, r3, r0, r1
    xor edi, edi; mov esi, 2; call wa32_mov_rr
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    cmp ebx, TOK_STAR_SAT; jne 2f
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xF06F; xor esi, esi; call wa32_t2     # mvn.w r0, #0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lwb_ret
2:  mov edi, W_NE; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap; jmp .Lwb_ret
1:  mov edi, 0xFB00; mov esi, 0xF001; call wa32_t2
    mov edi, r12d; call wa32_emit_norm_check; jmp .Lwb_ret

.Lwb_div:
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_EQ; mov esi, TRAP_DIV0; call wa32_emit_b_trap
    mov edi, r12d; call wa32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: mov edi, 2; call wa32_mov_imm32
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF111; mov esi, 0x0F01; call wa32_t2  # cmn.w r1, #1
    mov edi, W_EQ; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
1:  mov edi, 0xFB90; mov esi, 0xF0F1; call wa32_t2  # sdiv r0, r0, r1
    jmp .Lwb_ret
2:  mov edi, 0xFBB0; mov esi, 0xF0F1; call wa32_t2  # udiv r0, r0, r1
    jmp .Lwb_ret

.Lwb_rem:
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; mov esi, TRAP_DIV0; call wa32_emit_b_trap
    mov edi, r12d; call wa32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xFB90; mov esi, 0xF2F1; call wa32_t2  # sdiv r2, r0, r1
    jmp 2f
1:  mov edi, 0xFBB0; mov esi, 0xF2F1; call wa32_t2  # udiv r2, r0, r1
2:  mov edi, 0xFB02; mov esi, 0x0011; call wa32_t2  # mls r0, r2, r1, r0
    jmp .Lwb_ret

.Lwb_and: mov edi, 0xEA00; mov esi, 0x0001; call wa32_t2; jmp .Lwb_ret
.Lwb_or:  mov edi, 0xEA40; mov esi, 0x0001; call wa32_t2; jmp .Lwb_ret
.Lwb_xor: mov edi, 0xEA80; mov esi, 0x0001; call wa32_t2; jmp .Lwb_ret

.Lwb_shl:
    lea rax, [rip + .Lwa32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, 0xF1B1; or esi, 0x0F00; call wa32_t2   # cmp.w r1, #width
    mov edi, W_CS; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov edi, 0xFA00; mov esi, 0xF001; call wa32_t2  # lsl.w r0, r0, r1
    mov edi, r12d; call wa32_emit_wrap; jmp .Lwb_ret

.Lwb_shr:
    lea rax, [rip + .Lwa32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, 0xF1B1; or esi, 0x0F00; call wa32_t2
    mov edi, W_CS; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov edi, r12d; call wa32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xFA40; mov esi, 0xF001; call wa32_t2; jmp .Lwb_ret # asr.w r0, r0, r1
1:  mov edi, 0xFA20; mov esi, 0xF001; call wa32_t2; jmp .Lwb_ret # lsr.w r0, r0, r1

.Lwb_eq:  mov ebx, W_EQ; jmp .Lwb_cmp
.Lwb_neq: mov ebx, W_NE; jmp .Lwb_cmp
.Lwb_lt:  mov edi, r12d; call wa32_is_unsigned; mov ebx, W_LT; test eax, eax; jz .Lwb_cmp; mov ebx, W_CC; jmp .Lwb_cmp
.Lwb_le:  mov edi, r12d; call wa32_is_unsigned; mov ebx, W_LE; test eax, eax; jz .Lwb_cmp; mov ebx, W_LS; jmp .Lwb_cmp
.Lwb_gt:  mov edi, r12d; call wa32_is_unsigned; mov ebx, W_GT; test eax, eax; jz .Lwb_cmp; mov ebx, W_HI; jmp .Lwb_cmp
.Lwb_ge:  mov edi, r12d; call wa32_is_unsigned; mov ebx, W_GE; test eax, eax; jz .Lwb_cmp; mov ebx, W_CS
.Lwb_cmp:
    # cmp.w r0, r1; mov r0, #1; b<cc>.w +4; mov r0, #0
    mov edi, 0xEBB0; mov esi, 0x0F01; call wa32_t2
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, ebx; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
.Lwb_ret:
    pop r12; pop rbx; ret

# --- 64-bit Binary Operations (r1:r0 = lhs, r3:r2 = rhs -> r1:r0 or r0 bool) ---
wa32_emit_binop64:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .Lwb64_add
    cmp ebx, TOK_PLUS_SAT;   je .Lwb64_add
    cmp ebx, TOK_MINUS;      je .Lwb64_sub
    cmp ebx, TOK_MINUS_SAT;  je .Lwb64_sub
    cmp ebx, TOK_STAR;       je .Lwb64_mul
    cmp ebx, TOK_STAR_SAT;   je .Lwb64_mul
    cmp ebx, TOK_SLASH;      je .Lwb64_div
    cmp ebx, TOK_PERCENT;    je .Lwb64_rem
    cmp ebx, TOK_AMP;        je .Lwb64_and
    cmp ebx, TOK_PIPE;       je .Lwb64_or
    cmp ebx, TOK_CARET;      je .Lwb64_xor
    cmp ebx, TOK_SHL;        je .Lwb64_shl
    cmp ebx, TOK_SHR;        je .Lwb64_shr
    cmp ebx, TOK_EQ;         je .Lwb64_eq
    cmp ebx, TOK_NEQ;        je .Lwb64_neq
    cmp ebx, TOK_LT;         je .Lwb64_lt
    cmp ebx, TOK_LE;         je .Lwb64_le
    cmp ebx, TOK_GT;         je .Lwb64_gt
    cmp ebx, TOK_GE;         je .Lwb64_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lwb64_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lwb64_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lwb64_mulw
    jmp .Lwb64_ret

.Lwb64_addw:
    mov edi, 0xEB10; mov esi, 0x0002; call wa32_t2  # adds.w r0, r0, r2
    mov edi, 0xEB41; mov esi, 0x0103; call wa32_t2  # adc.w r1, r1, r3
    jmp .Lwb64_ret

.Lwb64_subw:
    mov edi, 0xEBB0; mov esi, 0x0002; call wa32_t2  # subs.w r0, r0, r2
    mov edi, 0xEB61; mov esi, 0x0103; call wa32_t2  # sbc.w r1, r1, r3
    jmp .Lwb64_ret

.Lwb64_mulw:
    mov edi, 12; mov esi, 2; call wa32_movw
    mov edi, WA32_HELPER_MUL64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_add:
    mov edi, 0xEB10; mov esi, 0x0002; call wa32_t2  # adds.w r0, r0, r2
    mov edi, 0xEB51; mov esi, 0x0103; call wa32_t2  # adcs.w r1, r1, r3
    cmp ebx, TOK_PLUS_SAT; je .Lwb64_sat
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lwb64_ret
    mov edi, W_VS
    cmp r12d, TY_U64; jne 1f
    mov edi, W_CS
1:  mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    jmp .Lwb64_ret

.Lwb64_sub:
    mov edi, 0xEBB0; mov esi, 0x0002; call wa32_t2  # subs.w r0, r0, r2
    mov edi, 0xEB71; mov esi, 0x0103; call wa32_t2  # sbcs.w r1, r1, r3
    cmp ebx, TOK_MINUS_SAT; je .Lwb64_sat
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lwb64_ret
    mov edi, W_VS
    cmp r12d, TY_U64; jne 1f
    mov edi, W_CC
1:  mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    jmp .Lwb64_ret

# On signed overflow, a negative wrapped result clamps to i64.MAX.
.Lwb64_sat:
    cmp r12d, TY_U64; je 1f
    mov edi, W_VC; call wa32_emit_b_ph; push rax
    mov edi, 0xEA4F; mov esi, 0x70E1; call wa32_t2  # asr.w r0, r1, #31
    mov edi, 0xF080; mov esi, 0x4100; call wa32_t2  # eor.w r1, r0, #0x80000000
    jmp 3f
1:  cmp ebx, TOK_MINUS_SAT; je 2f
    mov edi, W_CC; call wa32_emit_b_ph; push rax
    mov edi, 0xF06F; xor esi, esi; call wa32_t2     # mvn.w r0, #0
    jmp 4f
2:  mov edi, W_CS; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
4:  mov edi, 1; xor esi, esi; call wa32_mov_rr
3:  pop rdi; call wa32_patch_here
    jmp .Lwb64_ret

.Lwb64_mul:
    cmp ebx, TOK_STAR_SAT; je 2f
    mov esi, 2
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
2:  xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp ebx, TOK_STAR_SAT; jne 1f
    or esi, 8
1:  mov edi, 12; call wa32_movw
    mov edi, WA32_HELPER_MUL64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_div:
    xor esi, esi
    cmp r12d, TY_U64; sete sil
    cmp qword ptr [rip + g_no_ovf_checks], 0; je 1f
    or esi, 4
1:  mov edi, 12; call wa32_movw
    mov edi, WA32_HELPER_DIVMOD64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_rem:
    mov esi, 2
    cmp r12d, TY_U64; jne 1f
    or esi, 1
1:  mov edi, 12; call wa32_movw
    mov edi, WA32_HELPER_DIVMOD64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_and:
    mov edi, 0xEA00; mov esi, 0x0002; call wa32_t2  # and.w r0, r0, r2
    mov edi, 0xEA01; mov esi, 0x0103; call wa32_t2  # and.w r1, r1, r3
    jmp .Lwb64_ret

.Lwb64_or:
    mov edi, 0xEA40; mov esi, 0x0002; call wa32_t2  # orr.w r0, r0, r2
    mov edi, 0xEA41; mov esi, 0x0103; call wa32_t2  # orr.w r1, r1, r3
    jmp .Lwb64_ret

.Lwb64_xor:
    mov edi, 0xEA80; mov esi, 0x0002; call wa32_t2  # eor.w r0, r0, r2
    mov edi, 0xEA81; mov esi, 0x0103; call wa32_t2  # eor.w r1, r1, r3
    jmp .Lwb64_ret

.Lwb64_shl:
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_NE; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov edi, 0xF1B2; mov esi, 0x0F40; call wa32_t2  # cmp.w r2, #64
    mov edi, W_CS; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, WA32_HELPER_SH64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_shr:
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_NE; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov edi, 0xF1B2; mov esi, 0x0F40; call wa32_t2  # cmp.w r2, #64
    mov edi, W_CS; mov esi, TRAP_SHIFT; call wa32_emit_b_trap
    mov esi, 1
    cmp r12d, TY_U64; jne 1f
    mov esi, 2
1:  mov edi, 12; call wa32_movw
    mov edi, WA32_HELPER_SH64; call wa32_emit_bl_helper
    jmp .Lwb64_ret

.Lwb64_eq:
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2  # cmp.w r0, r2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xEBB1; mov esi, 0x0F03; call wa32_t2  # cmp.w r1, r3
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, W_AL; call wa32_emit_b_ph; mov r12, rax
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, r12d; call wa32_patch_here
    jmp .Lwb64_ret

.Lwb64_neq:
    mov edi, 0xEBB0; mov esi, 0x0F02; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xEBB1; mov esi, 0x0F03; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, W_AL; call wa32_emit_b_ph; mov r12, rax
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, r12d; call wa32_patch_here
    jmp .Lwb64_ret

.Lwb64_lt:
    mov edi, 0xEBB0; mov esi, 0x0C02; call wa32_t2  # subs.w r12, r0, r2
    mov edi, 0xEB71; mov esi, 0x0C03; call wa32_t2  # sbcs.w r12, r1, r3
    mov ebx, W_LT
    cmp r12d, TY_U64; jne .Lwb64_setcc
    mov ebx, W_CC; jmp .Lwb64_setcc

.Lwb64_ge:
    mov edi, 0xEBB0; mov esi, 0x0C02; call wa32_t2
    mov edi, 0xEB71; mov esi, 0x0C03; call wa32_t2
    mov ebx, W_GE
    cmp r12d, TY_U64; jne .Lwb64_setcc
    mov ebx, W_CS; jmp .Lwb64_setcc

.Lwb64_gt:
    mov edi, 0xEBB2; mov esi, 0x0C00; call wa32_t2  # subs.w r12, r2, r0
    mov edi, 0xEB73; mov esi, 0x0C01; call wa32_t2  # sbcs.w r12, r3, r1
    mov ebx, W_LT
    cmp r12d, TY_U64; jne .Lwb64_setcc
    mov ebx, W_CC; jmp .Lwb64_setcc

.Lwb64_le:
    mov edi, 0xEBB2; mov esi, 0x0C00; call wa32_t2
    mov edi, 0xEB73; mov esi, 0x0C01; call wa32_t2
    mov ebx, W_GE
    cmp r12d, TY_U64; jne .Lwb64_setcc
    mov ebx, W_CS
.Lwb64_setcc:
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, ebx; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
    pop rdi; call wa32_patch_here
.Lwb64_ret:
    pop r12; pop rbx; ret

# --- Expressions ---
wa32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lwe_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .Lwe_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .Lwe_unsupported
    cmp eax, NODE_INT;        je .Lwe_int
    cmp eax, NODE_BOOL;       je .Lwe_int
    cmp eax, NODE_STR;        je .Lwe_str
    cmp eax, NODE_IDENT;      je .Lwe_ident
    cmp eax, NODE_STRUCT_LIT; je .Lwe_struct_lit
    cmp eax, NODE_FIELD;      je .Lwe_field
    cmp eax, NODE_ENUM_VAL;   je .Lwe_enum_val
    cmp eax, NODE_TRY_OP;     je .Lwe_try_op
    cmp eax, NODE_RES_OK;     je .Lwe_result
    cmp eax, NODE_RES_ERR;    je .Lwe_result
    cmp eax, NODE_UNARY;      je .Lwe_unary
    cmp eax, NODE_BINARY;     je .Lwe_binary
    cmp eax, NODE_CAST;       je .Lwe_cast
    cmp eax, NODE_INDEX;      je .Lwe_index
    cmp eax, NODE_LEN;        je .Lwe_len
    cmp eax, NODE_METHOD;     je .Lwe_method
    cmp eax, NODE_CALL;       je .Lwe_call
    jmp .Lwe_unsupported

.Lwe_int:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_mov_imm64; jmp .Lwe_ret
1:  xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_A]; call wa32_mov_imm32; jmp .Lwe_ret
.Lwe_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call wa32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs; jmp .Lwe_ret
.Lwe_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call wa32_var_type; mov ebx, eax
    # A fixed array used as a copy source evaluates to its base address.
    cmp al, TY_ARRAY_BASE; jb 2f
    cmp al, TY_ARRAY_BASE + 16; jb 3f
2:  mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
3:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_lea_var; jmp .Lwe_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call wa32_load_var_typed; jmp .Lwe_ret
.Lwe_enum_val:
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call wa32_mov_imm32
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jz .Lwe_ret                      # unit enum is just the tag
    # Materialize the tag and each scalar field in the enum's temporary.
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; mov esi, 2; call wa32_lea_var
    mov edi, 0xF8C2; xor esi, esi; call wa32_t2     # str.w r0, [r2, #0] (tag)
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov r15d, 8
1:  cmp r14, -1; je 2f
    mov rdi, r14; call wa32_emit_expr
    mov edi, r13d; mov esi, 2; call wa32_lea_var
    mov edi, 0xF8C2; mov esi, r15d; call wa32_t2    # str.w r0, [r2, #offset]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 3f
    lea esi, [r15d + 4]; or esi, 0x1000
    mov edi, 0xF8C2; call wa32_t2                   # str.w r1, [r2, #(offset+4)]
3:  add r15d, 8
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    jmp 1b
2:  mov edi, r13d; xor esi, esi; call wa32_lea_var
    jmp .Lwe_ret

.Lwe_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF8D0; mov esi, 0x1000; call wa32_t2  # ldr.w r1, [r0]
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_SYM], 0; je 1f
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, dword ptr [rip + wa32_catch_off]; call wa32_patch_b
    jmp 3f
1:  # Copy only the error tag and payload. The caller's ok type may differ.
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; mov esi, 2; call wa32_load_var
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    test eax, eax; jnz 2f
    mov eax, 8
2:  lea edi, [eax + 8]; call wa32_emit_memcpy
    xor edi, edi; xor esi, esi; call wa32_load_var
    call wa32_emit_epilogue
3:  mov edi, r13d; call wa32_patch_here
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 4f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 5f
    mov edi, 0xF8D0; mov esi, 0x100C; call wa32_t2  # ldr.w r1, [r0, #12]
5:  mov edi, 0xF8D0; mov esi, 8; call wa32_t2       # ldr.w r0, [r0, #8]
    jmp .Lwe_ret
4:  mov edi, 0xF100; mov esi, 8; call wa32_t2       # add.w r0, r0, #8
    jmp .Lwe_ret

.Lwe_result:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; je .Lwe_unsupported
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call wa32_emit_expr
    mov edi, r13d; mov esi, 2; call wa32_lea_var
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, 0xF8C2; mov esi, 8; call wa32_t2       # str.w r0, [r2, #8]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 2f
    mov edi, 0xF8C2; mov esi, 0x100C; call wa32_t2  # str.w r1, [r2, #12]
2:  xor esi, esi
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete sil
    mov edi, 1; call wa32_movw
    mov edi, 0xF8C2; mov esi, 0x1000; call wa32_t2  # str.w r1, [r2, #0]
    xor edi, edi; mov esi, 2; call wa32_mov_rr
    jmp .Lwe_ret
1:  push rax
    xor esi, esi
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete sil
    mov edi, 1; call wa32_movw
    mov edi, 0xF8C2; mov esi, 0x1000; call wa32_t2  # str.w r1, [r2, #0]
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    mov edi, 0xF102; mov esi, 0x0208; call wa32_t2  # add.w r2, r2, #8
    pop rdi; call wa32_emit_memcpy
    mov edi, r13d; xor esi, esi; call wa32_lea_var
    jmp .Lwe_ret

.Lwe_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, r13d; mov esi, 2; call wa32_lea_var
    mov ecx, dword ptr [r15 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 10f
    mov edi, 3; mov esi, ecx; call wa32_mov_imm32
    mov edi, 0xEB02; mov esi, 0x0203; call wa32_t2
10: mov edi, dword ptr [r15 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 11f; mov edi, TY_I32
11: call wa32_store_r2
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; xor esi, esi; call wa32_lea_var; jmp .Lwe_ret

.Lwe_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 2; xor esi, esi; call wa32_mov_rr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 1f
    mov edi, 3; mov esi, ecx; call wa32_mov_imm32
    mov edi, 0xEB02; mov esi, 0x0203; call wa32_t2
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call wa32_load_r2; jmp .Lwe_ret

.Lwe_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jnz 3f
    mov edi, 0xF1C0; xor esi, esi; call wa32_t2     # rsb.w r0, r0, #0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_emit_wrap; jmp .Lwe_ret
3:  mov edi, 12; xor esi, esi; call wa32_movw       # movw r12, #0
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2     # rsbs.w r0, r0, #0
    mov edi, 0xEB7C; mov esi, 0x0101; call wa32_t2  # sbcs.w r1, r12, r1
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lwe_ret
    mov edi, W_VS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    jmp .Lwe_ret
1:  mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2  # cmp.w r0, #0
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lwe_ret
2:  mov edi, 0xEA6F; xor esi, esi; call wa32_t2     # mvn.w r0, r0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jnz 4f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_emit_wrap; jmp .Lwe_ret
4:  mov edi, 0xEA6F; mov esi, 0x0101; call wa32_t2  # mvn.w r1, r1
    jmp .Lwe_ret

.Lwe_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lwe_and
    cmp ebx, TOK_OR;  je .Lwe_or
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r13d; call wa32_is_64; test eax, eax; jnz .Lwe_binary64
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    xor edi, edi; call wa32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; call wa32_pop
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; jne 3f
    mov edi, HELPER_STR_CONCAT; call wa32_emit_bl_helper; jmp .Lwe_ret
3:  cmp ebx, TOK_EQ; je 2f
    cmp ebx, TOK_NEQ; jne .Lwe_unsupported
2:
    mov edi, HELPER_STR_EQ; call wa32_emit_bl_helper
    cmp ebx, TOK_NEQ; jne .Lwe_ret
    mov edi, 0xF080; mov esi, 0x0001; call wa32_t2  # eor.w r0, r0, #1
    jmp .Lwe_ret
1:  mov edi, ebx; mov esi, r13d; call wa32_emit_binop; jmp .Lwe_ret

.Lwe_binary64:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xE92D; mov esi, 0x0003; call wa32_t2  # push.w {r0, r1}
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 2; xor esi, esi; call wa32_mov_rr      # r2 = rhs lo
    mov edi, 3; mov esi, 1; call wa32_mov_rr        # r3 = rhs hi
    mov edi, 0xE8BD; mov esi, 0x0003; call wa32_t2  # pop.w {r0, r1}
    mov edi, ebx; mov esi, r13d; call wa32_emit_binop64; jmp .Lwe_ret

.Lwe_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lwe_ret

.Lwe_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, W_AL; call wa32_emit_b_ph; mov r15, rax
    mov edi, r13d; call wa32_patch_here
    mov edi, r14d; call wa32_patch_here
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    jmp .Lwe_ret

.Lwe_cast:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, r15d; call wa32_is_64; test eax, eax; jnz 1f
    mov edi, r15d; call wa32_emit_wrap; jmp .Lwe_ret
1:  mov edi, r14d; call wa32_is_64; test eax, eax; jnz .Lwe_ret
    cmp r14d, TY_I8;  je 2f
    cmp r14d, TY_I16; je 2f
    cmp r14d, TY_I32; je 2f
    mov edi, 1; xor esi, esi; call wa32_movw; jmp .Lwe_ret
2:  mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2; jmp .Lwe_ret # asr.w r1, r0, #31

.Lwe_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lwe_idx_str
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call wa32_is_64; mov ecx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call wa32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call wa32_load_r2; jmp .Lwe_ret

.Lwe_idx_str:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 1f
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_NE; mov esi, TRAP_INDEX; call wa32_emit_b_trap
1:  xor edi, edi; call wa32_push
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    xor edi, edi; call wa32_push
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 2; call wa32_pop
    mov edi, 1; call wa32_pop
    mov edi, 0xEBB1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, r0
    mov edi, W_CS; mov esi, TRAP_INDEX; call wa32_emit_b_trap
    mov edi, 0xF812; mov esi, 0x0001; call wa32_t2  # ldrb.w r0, [r2, r1]
    jmp .Lwe_ret

.Lwe_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SB; jne 3f
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; call wa32_var_type
    mov edi, r13d; xor esi, esi
    test eax, VMETA_BYREF; jnz 4f
    call wa32_lea_var; jmp 5f
4:  call wa32_load_var
5:  mov edi, 0xF8D0; mov esi, 8; call wa32_t2       # builder length
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret
3:  cmp eax, TY_STR; je 1f
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    xor edi, edi; mov esi, eax; shr esi, 16; call wa32_mov_imm32
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call wa32_load_var
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper; jmp .Lwe_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; xor esi, esi; call wa32_load_var
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret

.Lwe_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_TO_STRING; je .Lwm_to_string
    cmp ebx, BUILTIN_SB_APPEND; je .Lwm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_INT; je .Lwm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lwm_sb_append
    cmp ebx, BUILTIN_SB_CLEAR; je .Lwm_sb_clear
    cmp ebx, BUILTIN_SB_TO_STR; je .Lwm_sb_string
    cmp ebx, BUILTIN_VEC_LEN; je .Lwm_sb_len
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lwm_sb_len
    cmp ebx, BUILTIN_STR_SLICE; je .Lwm_slice
    cmp ebx, BUILTIN_STR_TRIM; je .Lwm_trim
    mov r14d, HELPER_STR_STARTS
    cmp ebx, BUILTIN_STR_STARTS; je .Lwm_affix
    mov r14d, HELPER_STR_ENDS
    cmp ebx, BUILTIN_STR_ENDS; je .Lwm_affix
    cmp ebx, BUILTIN_STR_LEN; jne .Lwe_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwm_to_string:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; je .Lwe_ret
    cmp r13d, TY_BOOL; je .Lwm_bool_string
    cmp r13d, TY_U64; ja .Lwe_unsupported
    mov edi, r13d; call wa32_is_unsigned; mov r14d, eax
    mov edi, r13d; call wa32_is_64; test eax, eax; jnz 1f
    test r14d, r14d; jnz 2f
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2; jmp 1f # asr.w r1, r0, #31
2:  mov edi, 1; xor esi, esi; call wa32_movw
1:  mov edi, 2; mov esi, r14d; call wa32_movw
    mov edi, HELPER_I64_TO_STR; call wa32_emit_bl_helper; jmp .Lwe_ret
.Lwm_bool_string:
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    lea rdi, [rip + .Lwa32_s_true]; mov esi, 4; call wa32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; call wa32_patch_here
    lea rdi, [rip + .Lwa32_s_false]; mov esi, 5; call wa32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, r14d; call wa32_patch_here
    jmp .Lwe_ret

.Lwm_sb_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_SB; jne .Lwe_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF8D0; mov esi, 8; call wa32_t2       # ldr.w r0, [r0, #8]
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je 1f
    mov edi, 1; xor esi, esi; call wa32_movw        # i64 hi = 0
    jmp .Lwe_ret
1:  mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, r13d; call wa32_patch_here
    jmp .Lwe_ret
.Lwm_sb_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, 0xF8C0; mov esi, 0x1008; call wa32_t2
    jmp .Lwe_ret
.Lwm_sb_string:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_SB_TO_STR; call wa32_emit_bl_helper; jmp .Lwe_ret
.Lwm_sb_append:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    xor edi, edi; call wa32_push
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call wa32_emit_expr
    cmp ebx, BUILTIN_SB_APPEND_INT; jne 1f
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    mov edi, r14d; call wa32_is_64; test eax, eax; jnz 10f
    mov edi, r14d; call wa32_is_unsigned; test eax, eax; jnz 11f
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2; jmp 10f # asr.w r1, r0, #31
11: mov edi, 1; xor esi, esi; call wa32_movw
10: mov edi, r14d; call wa32_is_unsigned
    mov edi, 2; mov esi, eax; call wa32_movw
    mov edi, HELPER_I64_TO_STR; call wa32_emit_bl_helper
1:  mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; call wa32_pop
    xor esi, esi
    cmp ebx, BUILTIN_SB_APPEND_BYTE; sete sil
    mov edi, 2; call wa32_movw
    mov edi, HELPER_SB_APPEND; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwm_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_STR_TRIM; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwm_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    xor edi, edi; call wa32_push
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call wa32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 1f
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; mov esi, TRAP_INDEX; call wa32_emit_b_trap
1:  xor edi, edi; call wa32_push
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    mov rdi, r14; call wa32_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_TYPE]; call wa32_is_64
    test eax, eax; jz 2f
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; mov esi, TRAP_INDEX; call wa32_emit_b_trap
2:  mov edi, 2; xor esi, esi; call wa32_mov_rr
    mov edi, 1; call wa32_pop
    xor edi, edi; call wa32_pop
    mov edi, HELPER_STR_SLICE; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwm_affix:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    xor edi, edi; call wa32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; call wa32_pop
    mov edi, r14d; call wa32_emit_bl_helper
    jmp .Lwe_ret

# --- Calls & Builtins ---
.Lwe_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;          je .Lwc_print
    cmp ebx, BUILTIN_PRINTLN;        je .Lwc_println
    cmp ebx, BUILTIN_PANIC;          je .Lwc_panic
    cmp ebx, BUILTIN_ASSERT;         je .Lwc_assert
    cmp ebx, BUILTIN_SB_NEW;         je .Lwc_sb_new
    cmp ebx, BUILTIN_STR_EQ;         je .Lwc_str_eq
    cmp ebx, BUILTIN_MEM_READ;       je .Lwc_mrd32
    cmp ebx, BUILTIN_MEM_READ8;      je .Lwc_mrd8
    cmp ebx, BUILTIN_MEM_READ16;     je .Lwc_mrd16
    cmp ebx, BUILTIN_MEM_READ32;     je .Lwc_mrd32
    cmp ebx, BUILTIN_MEM_WRITE;      je .Lwc_mwr32
    cmp ebx, BUILTIN_MEM_WRITE8;     je .Lwc_mwr8
    cmp ebx, BUILTIN_MEM_WRITE16;    je .Lwc_mwr16
    cmp ebx, BUILTIN_MEM_WRITE32;    je .Lwc_mwr32
    cmp ebx, BUILTIN_ADDR_OF;        je .Lwc_addr_of
    cmp ebx, BUILTIN_FN_PTR;         je .Lwc_fn_ptr
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lwc_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lwc_fs_write_file
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lwc_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lwc_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lwc_fs_exists
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lwc_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lwc_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lwc_fs_file_size
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lwc_fs_rmdir
    cmp ebx, BUILTIN_FS_RENAME;      je .Lwc_fs_rename
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lwc_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lwc_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lwc_os_chdir
    cmp ebx, BUILTIN_OS_NOW_MS;      je .Lwc_os_now_ms
    cmp ebx, BUILTIN_OS_SLEEP_MS;    je .Lwc_sleep_ms
    cmp ebx, BUILTIN_OS_PID;         je .Lwc_os_pid
    cmp ebx, BUILTIN_OS_ARGC;        je .Lwc_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lwc_os_arg_str
    cmp ebx, BUILTIN_OS_EXIT;        je .Lwc_os_exit
    cmp ebx, BUILTIN_OS_EXEC;        je .Lwc_os_exec

    # User function call (stack args right-to-left)
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lwe_unsupported
    mov r14, rbx; shl r14, FN_SHIFT; add r14, qword ptr [rip + g_fns]
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lwe_unsupported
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
    xor edi, edi; mov esi, edx; shr esi, 16; call wa32_mov_imm32
    xor edi, edi; call wa32_push
    pop rdi; xor esi, esi; call wa32_lea_var
    xor edi, edi; call wa32_push
    pop r8; pop rcx; add ecx, 2; jmp 3b
31: cmp esi, TY_SLICE_BASE; jb 32f
    cmp esi, TY_ARRAY_BASE; jae 32f
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    lea edi, [r9d + 1]; xor esi, esi; call wa32_load_var
    xor edi, edi; call wa32_push
    pop rdi; xor esi, esi; call wa32_load_var
    xor edi, edi; call wa32_push
    pop r8; pop rcx; add ecx, 2; jmp 3b
32: push rdx
    mov rdi, r13; call wa32_emit_expr
    pop rdi; call wa32_is_64; test eax, eax; jnz 33f
    xor edi, edi; call wa32_push
    pop r8; pop rcx; inc ecx; jmp 3b
33: mov edi, 0xE92D; mov esi, 0x0003; call wa32_t2  # push.w {r0, r1}
    pop r8; pop rcx; add ecx, 2; jmp 3b
4:  test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 5f
    push rcx
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call wa32_lea_var
    xor edi, edi; call wa32_push
    pop rcx; inc ecx
5:  add rsp, 256
    push rcx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF000; mov esi, 0xD000; call wa32_t2
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    pop rcx
    test ecx, ecx; jz .Lwe_ret
    shl ecx, 2
    mov edi, 12; mov esi, ecx; call wa32_mov_imm32
    mov edi, 0xEB0D; mov esi, 0x0D0C; call wa32_t2  # add.w sp, sp, r12
    jmp .Lwe_ret

.Lwc_print:   xor r14d, r14d; jmp 1f
.Lwc_println: mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je 3f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov rdi, r13; call wa32_emit_expr
    cmp r15d, TY_STR;  je 21f
    cmp r15d, TY_BOOL; je 22f
    cmp r15d, TY_U64;  je 23f
    cmp r15d, TY_I64;  je 24f
    mov edi, r15d; call wa32_is_unsigned; test eax, eax; jnz 25f
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2  # asr.w r1, r0, #31
24: mov edi, HELPER_PRINT_I64;  call wa32_emit_bl_helper; jmp 3f
25: mov edi, 1; xor esi, esi; call wa32_movw
23: mov edi, HELPER_PRINT_U64;  call wa32_emit_bl_helper; jmp 3f
21: mov edi, HELPER_PRINT_STR;  call wa32_emit_bl_helper; jmp 3f
22: mov edi, HELPER_PRINT_BOOL; call wa32_emit_bl_helper
3:  test r14d, r14d; jz .Lwe_ret
    mov edi, HELPER_PRINT_NL; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; cmp rdi, -1; je 1f
    call wa32_emit_expr
    mov edi, HELPER_PRINT_STR; call wa32_emit_bl_helper
    mov edi, HELPER_PRINT_NL;  call wa32_emit_bl_helper
1:  xor edi, edi; xor esi, esi; call wa32_mov_imm32
    mov edi, HELPER_TRAP; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; xor esi, esi; call wa32_emit_b_trap; jmp .Lwe_ret

.Lwc_sb_new:
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call wa32_lea_var
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, 0xF8C0; mov esi, 0x1000; call wa32_t2  # data
    mov edi, 0xF8C0; mov esi, 0x1008; call wa32_t2  # length
    mov edi, 0xF8C0; mov esi, 0x1010; call wa32_t2  # capacity
    jmp .Lwe_ret

.Lwc_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr; xor edi, edi; call wa32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; call wa32_pop
    mov edi, HELPER_STR_EQ; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_mrd8:  mov r14d, TY_U8;  jmp .Lwc_mrd
.Lwc_mrd16: mov r14d, TY_U16; jmp .Lwc_mrd
.Lwc_mrd32: mov r14d, TY_U32
.Lwc_mrd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 2; xor esi, esi; call wa32_mov_rr
    mov edi, r14d; call wa32_load_r2
    cmp ebx, BUILTIN_MEM_READ; jne .Lwe_ret
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret

.Lwc_mwr8:  mov r14d, TY_U8;  jmp .Lwc_mwr
.Lwc_mwr16: mov r14d, TY_U16; jmp .Lwc_mwr
.Lwc_mwr32: mov r14d, TY_U32
.Lwc_mwr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr; xor edi, edi; call wa32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call wa32_emit_expr
    mov edi, 2; call wa32_pop
    mov edi, r14d; call wa32_store_r2; jmp .Lwe_ret

.Lwc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    # A field carries an offset, not a variable id. Fold nested offsets
    # before resolving the base address. Never load the field value.
    xor r14d, r14d
.Lwc_ao_base:
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_FIELD; jne 1f
    add r14d, dword ptr [r13 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r13 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    jmp .Lwc_ao_base
1:  cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX; je .Lwc_ao_index
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IDENT; jne .Lwe_unsupported
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; call wa32_var_type
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    xor esi, esi
    test eax, VMETA_BYREF; jnz 2f
    cmp al, TY_SLICE_BASE; jb 1f
    cmp al, TY_ARRAY_BASE; jb 2f
1:  call wa32_lea_var; jmp .Lwc_ao_offset
2:  call wa32_load_var; jmp .Lwc_ao_offset
.Lwc_ao_index:
    # Evaluate the index once. Taking a one-past address is allowed.
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    mov esi, dword ptr [r13 + NODE_OFF_AUX]
    cmp esi, TY_STR; je 1f
    xor edx, edx; xor ecx, ecx
    call wa32_emit_elem_addr
    mov edi, 0xEA4F; mov esi, 2; call wa32_t2            # mov r0, r2
    jmp .Lwc_ao_offset
1:  mov esi, 2; call wa32_load_var
    mov edi, 0xEB00; mov esi, 2; call wa32_t2            # add r0, r0, r2
.Lwc_ao_offset:
    test r14d, r14d; jz 1f
    mov edi, 3; mov esi, r14d; call wa32_mov_imm32
    mov edi, 0xEB00; mov esi, 3; call wa32_t2            # add r0, r0, r3
1:  mov edi, 1; xor esi, esi; call wa32_movw            # mov r1, #0
    jmp .Lwe_ret

.Lwc_fn_ptr:
    xor edi, edi; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call wa32_mov_abs
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret

.Lwc_os_now_ms:
    mov edi, 0xB082; mov esi, 0x4668; call wa32_t2  # sub sp, #8; mov r0, sp
    mov edi, WIN_IAT_SYSTEM_FILETIME; call wa32_emit_api_call
    mov edi, 0x9800; mov esi, 0x9901; call wa32_t2  # ldr r0, [sp]; ldr r1, [sp, #4]
    mov edi, 0xB002; mov esi, 0xBF00; call wa32_t2  # add sp, #8; nop
    mov edi, 2; mov esi, 10000; call wa32_movw
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 12; mov esi, 1; call wa32_movw         # unsigned quotient
    mov edi, WA32_HELPER_DIVMOD64; call wa32_emit_bl_helper
    mov edi, 2; mov esi, 3; mov rdx, 11644473600000; call wa32_mov_imm64_regs
    mov edi, 0xEBB0; mov esi, 0x0002; call wa32_t2  # subs.w r0, r0, r2
    mov edi, 0xEB61; mov esi, 0x0103; call wa32_t2  # sbc.w r1, r1, r3
    jmp .Lwe_ret

.Lwc_os_argc:
    mov edi, HELPER_OS_ARGC; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_OS_ARG; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, WIN_IAT_EXIT_PROCESS; call wa32_call_iat; jmp .Lwe_ret

.Lwc_sleep_ms:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_OS_MISC; call wa32_emit_bl_helper
    jmp .Lwe_ret

.Lwc_os_pid:
    mov edi, WIN_IAT_GET_CUR_PID; call wa32_emit_api_call
    mov edi, 1; xor esi, esi; call wa32_movw
    jmp .Lwe_ret

.Lwc_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, HELPER_OS_EXEC; call wa32_emit_bl_helper
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2  # asr.w r1, r0, #31
    jmp .Lwe_ret

.Lwc_fs_exists:  mov r13d, 1;  jmp .Lwc_fs_test
.Lwc_fs_is_dir:  mov r13d, 16; jmp .Lwc_fs_test
.Lwc_fs_is_file: xor r13d, r13d
.Lwc_fs_test:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, 1; mov esi, r13d; call wa32_movw
    mov edi, HELPER_FS_EXISTS; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_fs_file_size:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call wa32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 1; call wa32_lea_var
    mov edi, HELPER_FS_STAT_OP; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_fs_mkdir:  mov r13d, WIN_IAT_CREATE_DIR_A;  jmp .Lwc_fs_path
.Lwc_fs_rmdir:  mov r13d, WIN_IAT_REMOVE_DIR_A;  jmp .Lwc_fs_path
.Lwc_fs_remove: mov r13d, WIN_IAT_DELETE_FILE_A; jmp .Lwc_fs_path
.Lwc_os_chdir:  mov r13d, WIN_IAT_SET_CUR_DIR_A; jmp .Lwc_fs_path
.Lwc_fs_rename: mov r13d, WIN_IAT_MOVE_FILE_A
.Lwc_fs_path:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call wa32_emit_expr
    cmp r13d, WIN_IAT_MOVE_FILE_A; je 1f
    mov edi, 1; xor esi, esi; call wa32_movw       # CreateDirectoryA security attributes = NULL
    jmp 2f
1:  xor edi, edi; call wa32_push
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r14 + NODE_OFF_NEXT]; call wa32_emit_expr
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    xor edi, edi; call wa32_pop
2:  mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call wa32_lea_var
    mov edi, 3; mov esi, PATCH_IAT; mov edx, r13d; call wa32_mov_abs
    mov edi, HELPER_FS_PATH_OP; call wa32_emit_bl_helper; jmp .Lwe_ret

.Lwc_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; xor esi, esi; call wa32_load_var; xor edi, edi; call wa32_push
    lea edi, [ebx + 1]; xor esi, esi; call wa32_load_var; xor edi, edi; call wa32_push
    pop r12; pop rbx; ret
1:  shr ecx, 16; mov r12d, ecx
    mov edi, ebx; xor esi, esi; call wa32_lea_var; xor edi, edi; call wa32_push
    xor edi, edi; mov esi, r12d; call wa32_mov_imm32; xor edi, edi; call wa32_push
    pop r12; pop rbx; ret

.Lwc_fs_write_file:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr
    xor edi, edi; call wa32_push
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [r13 + NODE_OFF_NEXT]; call wa32_emit_expr
    xor edi, edi; call wa32_push
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 2; xor esi, esi; call wa32_mov_rr
    mov edi, 1; call wa32_pop
    xor edi, edi; call wa32_pop
    mov edi, 3; mov esi, 1; call wa32_movw
    mov edi, HELPER_FS_RAW_IO; call wa32_emit_bl_helper
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 2; call wa32_lea_var
    mov edi, 0xF110; mov esi, 0x0F01; call wa32_t2  # cmn r0, #1
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    xor edi, edi; mov esi, 1; call wa32_mov_rr      # r0 = error
    mov edi, 1; mov esi, 1; call wa32_movw
    mov edi, r13d; call wa32_patch_here
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 0xF8C2; mov esi, 0x1000; call wa32_t2  # [r2+0] = tag
    mov edi, 0xF8C2; mov esi, 0x3004; call wa32_t2  # [r2+4] = 0
    mov edi, 0xF8C2; mov esi, 0x0008; call wa32_t2  # [r2+8] = bytes/err
    mov edi, 0xF8C2; mov esi, 0x300C; call wa32_t2  # [r2+12] = 0
    xor edi, edi; mov esi, 2; call wa32_mov_rr
    jmp .Lwe_ret

.Lwc_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr; xor edi, edi; call wa32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lwc_push_u8buf
    mov edi, 2; call wa32_pop
    mov edi, 1; call wa32_pop
    xor edi, edi; call wa32_pop
    mov edi, 3; xor esi, esi; call wa32_mov_imm32
    mov edi, HELPER_FS_RAW_IO; call wa32_emit_bl_helper
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2  # asr.w r1, r0, #31
    jmp .Lwe_ret

.Lwc_fs_write_bytes:
.Lwc_fs_write_exec:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call wa32_emit_expr; xor edi, edi; call wa32_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lwc_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call wa32_emit_expr # r1:r0 = len
    mov edi, 12; call wa32_pop                      # r12 = cap
    mov edi, 2; call wa32_pop                       # r2 = ptr
    mov edi, 3; call wa32_pop                       # r3 = path
    # Clamp 64-bit signed len (r1:r0) to [0..r12] in r12
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 12; xor esi, esi; call wa32_movw       # negative -> 0
    mov edi, W_AL; call wa32_emit_b_ph; mov r13, rax
    pop rdi; call wa32_patch_here
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # >2^32 -> keep cap
    mov edi, 0xEBB0; mov esi, 0x0F0C; call wa32_t2  # cmp.w r0, r12
    mov edi, W_CS; call wa32_emit_b_ph; push rax    # >= cap -> keep cap
    mov edi, 12; xor esi, esi; call wa32_mov_rr     # r12 = r0
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    mov edi, r13d; call wa32_patch_here
    # r0=path(r3), r1=ptr(r2), r2=len(r12), r3=1(write)
    xor edi, edi; mov esi, 3; call wa32_mov_rr      # r0 = path
    mov edi, 1; mov esi, 2; call wa32_mov_rr        # r1 = ptr
    mov edi, 2; mov esi, 12; call wa32_mov_rr       # r2 = len
    mov edi, 3; mov esi, 1; call wa32_movw          # r3 = 1 (write)
    mov edi, HELPER_FS_RAW_IO; call wa32_emit_bl_helper
    mov edi, 0xEA4F; mov esi, 0x71E0; call wa32_t2  # asr.w r1, r0, #31
    jmp .Lwe_ret
.Lwe_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lwe_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Windows ARM32 Thumb-2 Runtime Helpers ---

# wa32_emit_write_fd(edi=std_handle: -11 stdout, -12 stderr): writes (r1=buf, r2=len)
wa32_emit_write_fd:
    push rbx; mov ebx, edi
    mov edi, 0xE92D; mov esi, 0x4030; call wa32_t2  # push.w {r4, r5, lr}
    mov edi, 0xF1AD; mov esi, 0x0D14; call wa32_t2  # sub.w sp, sp, #20 (8B aligned: 12+20=32)
    mov edi, 4; mov esi, 1; call wa32_mov_rr        # r4 = buf
    mov edi, 5; mov esi, 2; call wa32_mov_rr        # r5 = len
    xor edi, edi; mov esi, ebx; call wa32_mov_imm32 # r0 = std_handle
    mov edi, WIN_IAT_GET_STD_HANDLE; call wa32_call_iat
    mov edi, 1; mov esi, 4; call wa32_mov_rr        # r1 = buf
    mov edi, 2; mov esi, 5; call wa32_mov_rr        # r2 = len
    mov edi, 0xF10D; mov esi, 0x0308; call wa32_t2  # add.w r3, sp, #8 (&written)
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF8CD; mov esi, 0xC000; call wa32_t2  # str.w r12, [sp, #0] (lpOverlapped=NULL)
    mov edi, WIN_IAT_WRITE_FILE; call wa32_call_iat
    mov edi, 0xF10D; mov esi, 0x0D14; call wa32_t2  # add.w sp, sp, #20
    mov edi, 0xE8BD; mov esi, 0x4030; call wa32_t2  # pop.w {r4, r5, lr}
    pop rbx; ret

# Luma expressions may leave a word on the stack. Align SP for the Win32 ABI
# and restore the exact incoming SP even when called with stacked arguments.
wa32_emit_api_enter:
    mov edi, 0xE92D; mov esi, 0x4070; call wa32_t2  # push.w {r4-r6, lr}
    mov edi, 6; mov esi, 13; call wa32_mov_rr
    mov edi, 0xF026; mov esi, 0x0C07; call wa32_t2  # bic.w r12, r6, #7
    mov edi, 13; mov esi, 12; jmp wa32_mov_rr

# Inlined calls with register arguments must also preserve the caller's SP.
wa32_emit_api_call:
    push rdi
    call wa32_emit_api_enter
    pop rdi; call wa32_call_iat
    mov edi, 13; mov esi, 6; call wa32_mov_rr
    mov edi, 0xE8BD; mov esi, 0x4070; jmp wa32_t2   # pop.w {r4-r6, lr}

wa32_emit_api_leave:
    mov edi, 13; mov esi, 6; call wa32_mov_rr
    mov edi, 0xE8BD; mov esi, 0x8070; jmp wa32_t2  # pop.w {r4-r6, pc}

# r4 = Result address, r1 = tag, r0 = lo (value or Win32 error code), r2 = hi
wa32_emit_api_result:
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 0xF8C4; mov esi, 0x1000; call wa32_t2  # [r4+0] = tag
    mov edi, 0xF8C4; mov esi, 0x3004; call wa32_t2  # [r4+4] = 0
    mov edi, 0xF8C4; mov esi, 0x0008; call wa32_t2  # [r4+8] = lo
    mov edi, 0xF8C4; mov esi, 0x200C; call wa32_t2  # [r4+12] = hi
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    jmp wa32_emit_api_leave

# Emit a byte copy from r1 to r0. r0 advances by r2, r2 becomes zero.
wa32_emit_copy_span:
    push r13; push r14
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF811; mov esi, 0x3B01; call wa32_t2  # ldrb.w r3, [r1], #1
    mov edi, 0xF800; mov esi, 0x3B01; call wa32_t2  # strb.w r3, [r0], #1
    mov edi, 0xF1B2; mov esi, 0x0201; call wa32_t2  # subs.w r2, r2, #1
    mov edi, W_NE; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, r14d; call wa32_patch_here
    pop r14; pop r13; ret

wa32_alloc_text:
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, HELPER_STR_ALLOC; jmp wa32_emit_bl_helper

# Emit a fresh NUL-terminated string from r4 (source) and r5 (byte count).
wa32_emit_string_copy:
    xor edi, edi; mov esi, 5; call wa32_mov_rr
    call wa32_alloc_text
    mov edi, 6; xor esi, esi; call wa32_mov_rr
    mov edi, 1; mov esi, 4; call wa32_mov_rr
    mov edi, 2; mov esi, 5; call wa32_mov_rr
    call wa32_emit_copy_span
    xor edi, edi; mov esi, 6; jmp wa32_mov_rr

# Write 64-bit decimal digits backwards from r6. r1:r0 = magnitude, r5 = sign.
wa32_emit_digits:
    push r13
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 2; mov esi, 10; call wa32_movw
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 12; mov esi, 1; call wa32_movw         # unsigned quot, rem in r3:r2
    mov edi, WA32_HELPER_DIVMOD64; call wa32_emit_bl_helper
    mov edi, 0xF102; mov esi, 0x0230; call wa32_t2  # add.w r2, r2, #'0'
    mov edi, 0xF1A6; mov esi, 0x0601; call wa32_t2  # sub.w r6, r6, #1
    mov edi, 0xF886; mov esi, 0x2000; call wa32_t2  # strb.w r2, [r6, #0]
    mov edi, 0xEA50; mov esi, 0x0C01; call wa32_t2  # orrs.w r12, r0, r1
    mov edi, W_NE; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, 0xF1B5; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 1; mov esi, 45; call wa32_movw         # '-'
    mov edi, 0xF1A6; mov esi, 0x0601; call wa32_t2
    mov edi, 0xF886; mov esi, 0x1000; call wa32_t2
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    pop r13; ret

wa32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov rbx, qword ptr [rip + g_used_helpers]
    bt rbx, HELPER_PRINT_I64; jc 1f
    bt rbx, HELPER_PRINT_U64; jc 1f
    bt rbx, HELPER_I64_TO_STR; jnc 2f
1:  bts rbx, WA32_HELPER_DIVMOD64
2:  bt rbx, WA32_HELPER_MUL64; jc 3f
    bt rbx, WA32_HELPER_DIVMOD64; jnc 4f
3:  bts rbx, HELPER_TRAP
4:  mov qword ptr [rip + g_used_helpers], rbx
    lea r12, [rip + g_helper_offs]

    # --- WA32_HELPER_MUL64(r1:r0=a, r3:r2=b, r12=mode: 0=signed,1=unsigned,2=wrap,bit3=saturate) -> r1:r0 ---
.Lwh_mul64:
    bt rbx, WA32_HELPER_MUL64; jnc .Lwh_divmod64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + WA32_HELPER_MUL64 * 8], rax
    mov edi, 0xE92D; mov esi, 0x41F0; call wa32_t2  # push.w {r4..r8, lr}
    mov edi, 8; mov esi, 12; call wa32_mov_rr       # r8 = mode
    mov edi, 0xF018; mov esi, 0x0F03; call wa32_t2  # tst.w r8, #3 (signed?)
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [1] not signed
    mov edi, 0xEA81; mov esi, 0x0703; call wa32_t2  # eor.w r7, r1, r3
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2     # rsbs.w r0, r0, #0
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2  # sbc.w r1, r12, r1
    pop rdi; call wa32_patch_here
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D2; mov esi, 0x0200; call wa32_t2  # rsbs.w r2, r2, #0
    mov edi, 0xEB6C; mov esi, 0x0303; call wa32_t2  # sbc.w r3, r12, r3
    pop rdi; call wa32_patch_here
    mov edi, 0xF007; mov esi, 0x4700; call wa32_t2  # and.w r7, r7, #0x80000000
    mov edi, 0xEA48; mov esi, 0x0807; call wa32_t2  # orr.w r8, r8, r7
    mov edi, 0xF048; mov esi, 0x0804; call wa32_t2  # orr.w r8, r8, #4 (signed flag)
    pop rdi; call wa32_patch_here                   # [1]
    mov edi, 0xFBA0; mov esi, 0x4502; call wa32_t2  # umull r4, r5, r0, r2
    mov edi, 0xFBA0; mov esi, 0x6703; call wa32_t2  # umull r6, r7, r0, r3
    mov edi, 0xEB15; mov esi, 0x0506; call wa32_t2  # adds.w r5, r5, r6
    mov edi, 0xF147; mov esi, 0x0700; call wa32_t2  # adc.w r7, r7, #0
    mov edi, 0xFBA1; mov esi, 0x6C02; call wa32_t2  # umull r6, r12, r1, r2
    mov edi, 0xEB15; mov esi, 0x0506; call wa32_t2  # adds.w r5, r5, r6
    mov edi, 0xF14C; mov esi, 0x0C00; call wa32_t2  # adc.w r12, r12, #0
    mov edi, 0xEA47; mov esi, 0x070C; call wa32_t2  # orr.w r7, r7, r12
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xEA47; mov esi, 0x0703; call wa32_t2  # orr.w r7, r7, r3
    pop rdi; call wa32_patch_here
    mov edi, 0xF1B8; mov esi, 0x0F02; call wa32_t2  # cmp.w r8, #2 (wrap?)
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [2] wrap done
    mov edi, 0xF1B7; mov esi, 0x0F00; call wa32_t2  # cmp.w r7, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [3] trap
    mov edi, 0xF018; mov esi, 0x0F04; call wa32_t2  # tst.w r8, #4 (signed?)
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [4] unsigned done
    mov edi, 0xF1B8; mov esi, 0x0F00; call wa32_t2  # cmp.w r8, #0 (neg_sign?)
    mov edi, W_MI; call wa32_emit_b_ph; push rax    # [5] negative result
    mov edi, 0xF1B5; mov esi, 0x0F00; call wa32_t2  # cmp.w r5, #0
    mov edi, W_MI; call wa32_emit_b_ph; push rax    # [6] trap
    mov edi, W_AL; call wa32_emit_b_ph; push rax    # [7] done
    pop r15                                         # [7]
    pop r14                                         # [6]
    pop rdi; call wa32_patch_here                   # [5]
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D4; mov esi, 0x0400; call wa32_t2  # rsbs.w r4, r4, #0
    mov edi, 0xEB6C; mov esi, 0x0505; call wa32_t2  # sbc.w r5, r12, r5
    mov edi, 0xF1B5; mov esi, 0x0F00; call wa32_t2  # cmp.w r5, #0
    mov edi, W_MI; call wa32_emit_b_ph; push rax    # [8] done
    mov edi, 0xEA54; mov esi, 0x0C05; call wa32_t2  # orrs.w r12, r4, r5
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [9] done (0)
    mov edi, r14d; call wa32_patch_here             # [6]
    mov rdi, qword ptr [rsp + 24]; call wa32_patch_here # [3]
    mov edi, 0xF018; mov esi, 0x0F08; call wa32_t2  # tst.w r8, #8
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, HELPER_TRAP; call wa32_emit_bl_helper
    pop rdi; call wa32_patch_here
    mov edi, 0xEA6F; mov esi, 0x74E8; call wa32_t2  # mvn.w r4, r8, asr #31
    mov edi, 0xF084; mov esi, 0x4500; call wa32_t2  # eor.w r5, r4, #0x80000000
    mov edi, 0xF018; mov esi, 0x0F01; call wa32_t2  # tst.w r8, #1 (unsigned?)
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xF06F; mov esi, 0x0500; call wa32_t2  # mvn.w r5, #0
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here                   # [9]
    pop rdi; call wa32_patch_here                   # [8]
    mov edi, r15d; call wa32_patch_here             # [7]
    pop rdi; call wa32_patch_here                   # [4]
    pop rdi                                         # discard [3]
    pop rdi; call wa32_patch_here                   # [2]
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, 1; mov esi, 5; call wa32_mov_rr
    mov edi, 0xE8BD; mov esi, 0x81F0; call wa32_t2  # pop.w {r4..r8, pc}

    # --- WA32_HELPER_DIVMOD64(r1:r0=a, r3:r2=b, r12=flags) -> r1:r0=q/r (also r3:r2=urem when quot) ---
.Lwh_divmod64:
    bt rbx, WA32_HELPER_DIVMOD64; jnc .Lwh_sh64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + WA32_HELPER_DIVMOD64 * 8], rax
    mov edi, 0xE92D; mov esi, 0x47F0; call wa32_t2  # push.w {r4..r10, lr}
    mov edi, 8; mov esi, 12; call wa32_mov_rr       # r8 = flags
    mov edi, 0xEA52; mov esi, 0x0403; call wa32_t2  # orrs.w r4, r2, r3
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax # [trap1: div0]
    mov edi, 9; xor esi, esi; call wa32_movw        # r9 = q_neg
    mov edi, 10; xor esi, esi; call wa32_movw       # r10 = r_neg
    mov edi, 0xF018; mov esi, 0x0F01; call wa32_t2  # tst.w r8, #1 (unsigned?)
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [1] unsigned
    mov edi, 0xF018; mov esi, 0x0F06; call wa32_t2  # tst.w r8, #6
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [1b] skip min check
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2  # cmp.w r0, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF1B1; mov esi, 0x4F00; call wa32_t2  # cmp.w r1, #0x80000000
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF112; mov esi, 0x0F01; call wa32_t2  # cmn.w r2, #1
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF113; mov esi, 0x0F01; call wa32_t2  # cmn.w r3, #1
    mov edi, W_EQ; call wa32_emit_b_ph; mov r15, rax # [trap2: min/-1]
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here                   # [1b]
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2     # rsbs.w r0, r0, #0
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2  # sbc.w r1, r12, r1
    mov edi, 0xF089; mov esi, 0x0901; call wa32_t2  # eor.w r9, r9, #1
    mov edi, 10; mov esi, 1; call wa32_movw
    pop rdi; call wa32_patch_here
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D2; mov esi, 0x0200; call wa32_t2  # rsbs.w r2, r2, #0
    mov edi, 0xEB6C; mov esi, 0x0303; call wa32_t2  # sbc.w r3, r12, r3
    mov edi, 0xF089; mov esi, 0x0901; call wa32_t2  # eor.w r9, r9, #1
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here                   # [1]
    mov edi, 4; xor esi, esi; call wa32_movw
    mov edi, 5; xor esi, esi; call wa32_movw
    mov edi, 7; mov esi, 64; call wa32_movw
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB10; mov esi, 0x0000; call wa32_t2  # adds.w r0, r0, r0
    mov edi, 0xEB51; mov esi, 0x0101; call wa32_t2  # adcs.w r1, r1, r1
    mov edi, 0xEB54; mov esi, 0x0404; call wa32_t2  # adcs.w r4, r4, r4
    mov edi, 0xEB55; mov esi, 0x0505; call wa32_t2  # adcs.w r5, r5, r5
    mov edi, 6; xor esi, esi; call wa32_movw
    mov edi, 0xF146; mov esi, 0x0600; call wa32_t2  # adc.w r6, r6, #0
    mov edi, 0xEBB4; mov esi, 0x0C02; call wa32_t2  # subs.w r12, r4, r2
    mov edi, 0xEB75; mov esi, 0x0C03; call wa32_t2  # sbcs.w r12, r5, r3
    mov edi, 0xF176; mov esi, 0x0C00; call wa32_t2  # sbcs.w r12, r6, #0
    mov edi, W_CC; call wa32_emit_b_ph; push rax
    mov edi, 0xEBB4; mov esi, 0x0402; call wa32_t2  # subs.w r4, r4, r2
    mov edi, 0xEB65; mov esi, 0x0503; call wa32_t2  # sbc.w r5, r5, r3
    mov edi, 0xF040; mov esi, 0x0001; call wa32_t2  # orr.w r0, r0, #1
    pop rdi; call wa32_patch_here
    mov edi, 0xF1B7; mov esi, 0x0701; call wa32_t2  # subs.w r7, r7, #1
    mov edi, W_NE; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, 0xF018; mov esi, 0x0F02; call wa32_t2  # tst.w r8, #2 (want_rem?)
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [2] want_rem
    mov edi, 2; mov esi, 4; call wa32_mov_rr
    mov edi, 3; mov esi, 5; call wa32_mov_rr
    mov edi, 0xF1B9; mov esi, 0x0F00; call wa32_t2  # cmp.w r9, #0
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [3] done
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; push rax    # [4] done
    pop r13                                         # [4]
    mov rdi, qword ptr [rsp + 8]; call wa32_patch_here # [2]
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, 1; mov esi, 5; call wa32_mov_rr
    mov edi, 0xF1BA; mov esi, 0x0F00; call wa32_t2  # cmp.w r10, #0
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [5] done
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2
    pop rdi; call wa32_patch_here                   # [5]
    pop rdi; call wa32_patch_here                   # [3]
    pop rdi                                         # discard [2]
    mov edi, r13d; call wa32_patch_here             # [4]
    mov edi, 0xE8BD; mov esi, 0x87F0; call wa32_t2  # pop.w {r4..r10, pc}
    mov edi, r14d; call wa32_patch_here
    mov edi, r15d; call wa32_patch_here
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, HELPER_TRAP; call wa32_emit_bl_helper

    # --- WA32_HELPER_SH64(r1:r0=val, r2=cnt 0..63, r12=mode: 0=shl,1=sar,2=shr) -> r1:r0 ---
.Lwh_sh64:
    bt rbx, WA32_HELPER_SH64; jnc .Lwh_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + WA32_HELPER_SH64 * 8], rax
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2  # cmp.w r2, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2  # bx lr; nop
    pop rdi; call wa32_patch_here
    mov edi, 0xF1BC; mov esi, 0x0F00; call wa32_t2  # cmp.w r12, #0 (shl?)
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [1] not shl
    mov edi, 0xF1D2; mov esi, 0x0320; call wa32_t2  # rsbs.w r3, r2, #32
    mov edi, W_LE; call wa32_emit_b_ph; push rax
    mov edi, 0xFA01; mov esi, 0xF102; call wa32_t2  # lsl.w r1, r1, r2
    mov edi, 0xFA20; mov esi, 0xFC03; call wa32_t2  # lsr.w r12, r0, r3
    mov edi, 0xEA41; mov esi, 0x010C; call wa32_t2  # orr.w r1, r1, r12
    mov edi, 0xFA00; mov esi, 0xF002; call wa32_t2  # lsl.w r0, r0, r2
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    pop rdi; call wa32_patch_here
    mov edi, 0xF1A2; mov esi, 0x0320; call wa32_t2  # sub.w r3, r2, #32
    mov edi, 0xFA00; mov esi, 0xF103; call wa32_t2  # lsl.w r1, r0, r3
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    pop rdi; call wa32_patch_here                   # [1]
    mov edi, 0xF1BC; mov esi, 0x0F02; call wa32_t2  # cmp.w r12, #2 (unsigned shr?)
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [2] signed sar
    mov edi, 0xF1D2; mov esi, 0x0320; call wa32_t2  # rsbs.w r3, r2, #32
    mov edi, W_LE; call wa32_emit_b_ph; push rax
    mov edi, 0xFA20; mov esi, 0xF002; call wa32_t2  # lsr.w r0, r0, r2
    mov edi, 0xFA01; mov esi, 0xFC03; call wa32_t2  # lsl.w r12, r1, r3
    mov edi, 0xEA40; mov esi, 0x000C; call wa32_t2  # orr.w r0, r0, r12
    mov edi, 0xFA21; mov esi, 0xF102; call wa32_t2  # lsr.w r1, r1, r2
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    pop rdi; call wa32_patch_here
    mov edi, 0xF1A2; mov esi, 0x0320; call wa32_t2  # sub.w r3, r2, #32
    mov edi, 0xFA21; mov esi, 0xF003; call wa32_t2  # lsr.w r0, r1, r3
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    pop rdi; call wa32_patch_here                   # [2]
    mov edi, 0xF1D2; mov esi, 0x0320; call wa32_t2
    mov edi, W_LE; call wa32_emit_b_ph; push rax
    mov edi, 0xFA20; mov esi, 0xF002; call wa32_t2
    mov edi, 0xFA01; mov esi, 0xFC03; call wa32_t2
    mov edi, 0xEA40; mov esi, 0x000C; call wa32_t2
    mov edi, 0xFA41; mov esi, 0xF102; call wa32_t2  # asr.w r1, r1, r2
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    pop rdi; call wa32_patch_here
    mov edi, 0xF1A2; mov esi, 0x0320; call wa32_t2
    mov edi, 0xFA41; mov esi, 0xF003; call wa32_t2  # asr.w r0, r1, r3
    mov edi, 0xEA4F; mov esi, 0x71E1; call wa32_t2  # asr.w r1, r1, #31
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2

    # --- HELPER_PRINT_STR(r0=cstr) ---
.Lwh_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .Lwh_nl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0xE92D; mov esi, 0x4010; call wa32_t2  # push.w {r4, lr}
    mov edi, 1; xor esi, esi; call wa32_mov_rr      # r1 = cstr
    mov edi, 2; xor esi, esi; call wa32_movw        # r2 = len = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF811; mov esi, 0x3002; call wa32_t2  # ldrb.w r3, [r1, r2]
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xF102; mov esi, 0x0201; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, -11; call wa32_emit_write_fd
    mov edi, 0xE8BD; mov esi, 0x8010; call wa32_t2  # pop.w {r4, pc}

.Lwh_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lwh_pint
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0xE92D; mov esi, 0x4010; call wa32_t2
    mov edi, 0xF1AD; mov esi, 0x0D08; call wa32_t2  # sub.w sp, sp, #8
    xor edi, edi; mov esi, 10; call wa32_movw
    mov edi, 0xF88D; xor esi, esi; call wa32_t2     # strb.w r0, [sp, #0]
    mov edi, 1; mov esi, 13; call wa32_mov_rr       # r1 = sp
    mov edi, 2; mov esi, 1; call wa32_movw          # r2 = 1
    mov edi, -11; call wa32_emit_write_fd
    mov edi, 0xF10D; mov esi, 0x0D08; call wa32_t2
    mov edi, 0xE8BD; mov esi, 0x8010; call wa32_t2

.Lwh_pint:
    bt rbx, HELPER_PRINT_I64; jc 1f
    bt rbx, HELPER_PRINT_U64; jnc .Lwh_pbool
1:  bt rbx, HELPER_PRINT_I64; jnc 2f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 2; xor esi, esi; call wa32_movw        # r2 = 0 (signed)
    bt rbx, HELPER_PRINT_U64; jnc 3f
    mov edi, W_AL; call wa32_emit_b_ph; push rax
2:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 2; mov esi, 1; call wa32_movw          # r2 = 1 (unsigned)
    bt rbx, HELPER_PRINT_I64; jnc 3f
    pop rdi; call wa32_patch_here
3:  mov edi, 0xE92D; mov esi, 0x40F0; call wa32_t2  # push.w {r4, r5, r6, r7, lr}
    mov edi, 0xF1AD; mov esi, 0x0D24; call wa32_t2  # sub.w sp, sp, #36 (20+36=56 -> 8B aligned)
    mov edi, 5; xor esi, esi; call wa32_movw        # r5 = is_neg = 0
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2  # cmp.w r2, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_GE; call wa32_emit_b_ph; push rax
    mov edi, 5; mov esi, 1; call wa32_movw
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2     # rsbs.w r0, r0, #0
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2  # sbc.w r1, r12, r1
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    mov edi, 0xF10D; mov esi, 0x0620; call wa32_t2  # add.w r6, sp, #32 (cursor)
    call wa32_emit_digits
    mov edi, 1; mov esi, 6; call wa32_mov_rr        # r1 = buf
    mov edi, 0xF10D; mov esi, 0x0220; call wa32_t2  # r2 = sp + 32
    mov edi, 0xEBA2; mov esi, 0x0206; call wa32_t2  # sub.w r2, r2, r6 (len)
    mov edi, -11; call wa32_emit_write_fd
    mov edi, 0xF10D; mov esi, 0x0D24; call wa32_t2
    mov edi, 0xE8BD; mov esi, 0x80F0; call wa32_t2  # pop.w {r4..r7, pc}

.Lwh_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lwh_concat
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xE92D; mov esi, 0x4010; call wa32_t2
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    lea rdi, [rip + .Lwa32_s_true]; mov esi, 4; call wa32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, 2; mov esi, 4; call wa32_movw
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    lea rdi, [rip + .Lwa32_s_false]; mov esi, 5; call wa32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, 2; mov esi, 5; call wa32_movw
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, -11; call wa32_emit_write_fd
    mov edi, 0xE8BD; mov esi, 0x8010; call wa32_t2

.Lwh_concat:
    bt rbx, HELPER_STR_CONCAT; jnc .Lwh_slice
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    mov edi, 0xE92D; mov esi, 0x41F0; call wa32_t2  # push.w {r4-r8, lr}
    mov edi, 4; xor esi, esi; call wa32_mov_rr
    mov edi, 5; mov esi, 1; call wa32_mov_rr
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 6; xor esi, esi; call wa32_mov_rr      # left length
    xor edi, edi; mov esi, 5; call wa32_mov_rr
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 7; xor esi, esi; call wa32_mov_rr      # right length
    mov edi, 0xEB16; mov esi, 0x0007; call wa32_t2  # adds.w r0, r6, r7
    mov edi, W_CS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    call wa32_alloc_text
    mov edi, 8; xor esi, esi; call wa32_mov_rr
    mov edi, 1; mov esi, 4; call wa32_mov_rr
    mov edi, 2; mov esi, 6; call wa32_mov_rr
    call wa32_emit_copy_span
    mov edi, 1; mov esi, 5; call wa32_mov_rr
    mov edi, 2; mov esi, 7; call wa32_mov_rr
    call wa32_emit_copy_span
    xor edi, edi; mov esi, 8; call wa32_mov_rr
    mov edi, 0xE8BD; mov esi, 0x81F0; call wa32_t2

.Lwh_slice:
    # Validate 0 <= start <= end <= byte length with unsigned comparisons.
    bt rbx, HELPER_STR_SLICE; jnc .Lwh_trim
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    mov edi, 0xE92D; mov esi, 0x4070; call wa32_t2
    mov edi, 0xEBB2; mov esi, 0x0501; call wa32_t2  # subs.w r5, r2, r1
    mov edi, W_CC; mov esi, TRAP_INDEX; call wa32_emit_b_trap
    mov edi, 0xEB00; mov esi, 0x0401; call wa32_t2  # add.w r4, r0, r1
    mov edi, 6; mov esi, 2; call wa32_mov_rr
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 0xEBB0; mov esi, 0x0F06; call wa32_t2  # cmp.w r0, r6
    mov edi, W_CC; mov esi, TRAP_INDEX; call wa32_emit_b_trap
    call wa32_emit_string_copy
    mov edi, 0xE8BD; mov esi, 0x8070; call wa32_t2

.Lwh_trim:
    # Track the first and last non-whitespace bytes in a single pass.
    bt rbx, HELPER_STR_TRIM; jnc .Lwh_number
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    mov edi, 0xE92D; mov esi, 0x4070; call wa32_t2
    mov edi, 4; xor esi, esi; call wa32_movw
    mov edi, 5; xor esi, esi; call wa32_movw
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF890; mov esi, 0x1000; call wa32_t2  # ldrb.w r1, [r0]
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    .irp byte, 9,10,13,32
        mov edi, 0xF1B1; mov esi, 0x0F00 + \byte; call wa32_t2
        mov edi, W_EQ; call wa32_emit_b_ph; push rax
    .endr
    mov edi, 0xF1B4; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r15, rax
    mov edi, 4; xor esi, esi; call wa32_mov_rr
    mov edi, r15d; call wa32_patch_here
    mov edi, 0xF100; mov esi, 0x0501; call wa32_t2  # add.w r5, r0, #1
    .rept 4
        pop rdi; call wa32_patch_here
    .endr
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, r14d; call wa32_patch_here
    mov edi, 0xEBA5; mov esi, 0x0504; call wa32_t2  # sub.w r5, r5, r4
    call wa32_emit_string_copy
    mov edi, 0xE8BD; mov esi, 0x8070; call wa32_t2

.Lwh_number:
    # r1:r0 = 64-bit value, r2 = unsigned. 21 bytes fit "-9223372036854775808" and "18446744073709551615".
    bt rbx, HELPER_I64_TO_STR; jnc .Lwh_sb_append
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    mov edi, 0xE92D; mov esi, 0x40F0; call wa32_t2  # push.w {r4, r5, r6, r7, lr}
    mov edi, 5; xor esi, esi; call wa32_movw        # r5 = is_neg = 0
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2  # cmp.w r2, #0 (signed?)
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_GE; call wa32_emit_b_ph; mov r15, rax
    mov edi, 5; mov esi, 1; call wa32_movw
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF1D0; xor esi, esi; call wa32_t2     # rsbs.w r0, r0, #0
    mov edi, 0xEB6C; mov esi, 0x0101; call wa32_t2  # sbc.w r1, r12, r1
    mov edi, r14d; call wa32_patch_here
    mov edi, r15d; call wa32_patch_here
    mov edi, 4; xor esi, esi; call wa32_mov_rr      # save lo in r4
    mov edi, 7; mov esi, 1; call wa32_mov_rr        # save hi in r7
    xor edi, edi; mov esi, 21; call wa32_movw
    call wa32_alloc_text
    mov edi, 0xF100; mov esi, 0x0615; call wa32_t2  # r6 = r0 + 21 (end)
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, 1; mov esi, 7; call wa32_mov_rr
    call wa32_emit_digits
    xor edi, edi; mov esi, 6; call wa32_mov_rr
    mov edi, 0xE8BD; mov esi, 0x80F0; call wa32_t2

.Lwh_sb_append:
    # r0 = builder, r1 = string or byte, r2 = 1 for a byte.
    bt rbx, HELPER_SB_APPEND; jnc .Lwh_sb_string
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    mov edi, 0xE92D; mov esi, 0x45F2; call wa32_t2  # push.w {r1, r4-r8, r10, lr}
    mov edi, 4; xor esi, esi; call wa32_mov_rr
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    mov edi, 5; mov esi, 13; call wa32_mov_rr       # address of saved low byte
    mov edi, 7; mov esi, 1; call wa32_movw
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; call wa32_patch_here
    mov edi, 5; mov esi, 1; call wa32_mov_rr
    xor edi, edi; mov esi, 1; call wa32_mov_rr
    mov edi, HELPER_STR_LEN; call wa32_emit_bl_helper
    mov edi, 7; xor esi, esi; call wa32_mov_rr
    mov edi, r14d; call wa32_patch_here

    mov edi, 0xF8D4; mov esi, 0x6008; call wa32_t2  # r6 = old length
    mov edi, 0xEB16; mov esi, 0x0807; call wa32_t2  # adds.w r8, r6, r7
    mov edi, W_CS; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, W_MI; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, 0xF8D4; mov esi, 0xA010; call wa32_t2  # r10 = old capacity
    mov edi, 0xEBB8; mov esi, 0x0F0A; call wa32_t2
    mov edi, W_LS; call wa32_emit_b_ph; mov r13, rax

    # Grow geometrically, falling back to the requested size near INT_MAX.
    mov edi, 0xEB1A; mov esi, 0x0A0A; call wa32_t2  # adds.w r10, r10, r10
    mov edi, W_MI; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1BA; mov esi, 0x0F40; call wa32_t2
    mov edi, W_CS; call wa32_emit_b_ph; mov r15, rax
    mov edi, 10; mov esi, 64; call wa32_movw
    mov edi, r15d; call wa32_patch_here
    mov edi, 0xEBBA; mov esi, 0x0F08; call wa32_t2
    mov edi, W_CS; call wa32_emit_b_ph; mov r15, rax
    mov edi, r14d; call wa32_patch_here
    mov edi, 10; mov esi, 8; call wa32_mov_rr
    mov edi, r15d; call wa32_patch_here
    xor edi, edi; mov esi, 10; call wa32_mov_rr
    mov edi, 1; mov esi, 12; call wa32_movw        # builder arena survives string rewinds
    mov edi, HELPER_STR_ALLOC; call wa32_emit_bl_helper
    mov edi, 0xF8D4; mov esi, 0x1000; call wa32_t2  # r1 = old data
    mov edi, 0xF8C4; xor esi, esi; call wa32_t2     # new data
    mov edi, 0xF8C4; mov esi, 0xA010; call wa32_t2  # new capacity
    mov edi, 2; mov esi, 6; call wa32_mov_rr
    call wa32_emit_copy_span

    mov edi, r13d; call wa32_patch_here
    mov edi, 0xF8D4; xor esi, esi; call wa32_t2
    mov edi, 0xEB00; mov esi, 0x0006; call wa32_t2  # data + old length
    mov edi, 1; mov esi, 5; call wa32_mov_rr
    mov edi, 2; mov esi, 7; call wa32_mov_rr
    call wa32_emit_copy_span
    mov edi, 0xF8C4; mov esi, 0x8008; call wa32_t2
    mov edi, 0xE8BD; mov esi, 0x85F2; call wa32_t2

.Lwh_sb_string:
    # toString takes a snapshot. Further appends or clear() cannot change it.
    bt rbx, HELPER_SB_TO_STR; jnc .Lwh_alloc
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    mov edi, 0xE92D; mov esi, 0x4070; call wa32_t2
    mov edi, 0xF8D0; mov esi, 0x4000; call wa32_t2
    mov edi, 0xF8D0; mov esi, 0x5008; call wa32_t2
    call wa32_emit_string_copy
    mov edi, 0xE8BD; mov esi, 0x8070; call wa32_t2

.Lwh_alloc:
    # HELPER_STR_ALLOC(r0 = length excluding NUL, r1 = arena offset).
    # Builder buffers can outlive a temporary string passed to append().
    # Each arena tracks its cursor, remaining byte count and current block.
    mov eax, 24
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 1f
    add eax, 65536
    jmp 2f
1:  bt rbx, HELPER_OS_ARG; jc 2f
    test qword ptr [rip + g_used_helpers], HBIT_STR_ALLOC; jz .Lwh_trap
2:  cmp qword ptr [rip + g_bss_size], rax; jae 3f
    mov qword ptr [rip + g_bss_size], rax
3:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    call wa32_emit_api_enter
    mov edi, 0xF100; mov esi, 0x0401; call wa32_t2  # add.w r4, r0, #1
    mov edi, 0xF1B4; mov esi, 0x0F01; call wa32_t2  # signed length + NUL must be positive
    mov edi, W_LT; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, 5; mov esi, PATCH_BSS; xor edx, edx; call wa32_mov_abs
    mov edi, 0xEB05; mov esi, 0x0501; call wa32_t2  # add.w r5, r5, r1
    mov edi, 0xF8D5; mov esi, 0x1004; call wa32_t2
    mov edi, 0xEBB1; mov esi, 0x0F04; call wa32_t2  # cmp.w r1, r4
    mov edi, W_CS; call wa32_emit_b_ph; mov r13, rax
    mov edi, 0xF114; mov esi, 0x0104; call wa32_t2  # adds.w r1, r4, #4 (block link)
    mov edi, W_MI; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, 12; mov esi, 65536; call wa32_mov_imm32
    mov edi, 0xEBB1; mov esi, 0x0F0C; call wa32_t2
    mov edi, W_CS; call wa32_emit_b_ph; mov r14, rax
    mov edi, 1; mov esi, 12; call wa32_mov_rr
    mov edi, r14d; call wa32_patch_here
    mov edi, 0xF8C5; mov esi, 0x1004; call wa32_t2  # remember size across the API call
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 2; mov esi, 0x3000; call wa32_movw     # MEM_RESERVE | MEM_COMMIT
    mov edi, 3; mov esi, 4; call wa32_movw          # PAGE_READWRITE
    mov edi, WIN_IAT_VIRTUAL_ALLOC; call wa32_call_iat
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, 0xF8D5; mov esi, 0x2008; call wa32_t2  # r2 = previous block
    mov edi, 0xF8C0; mov esi, 0x2000; call wa32_t2  # link it from the new block
    mov edi, 0xF8C5; mov esi, 8; call wa32_t2
    mov edi, 0xF100; mov esi, 4; call wa32_t2       # skip the link
    mov edi, 0xF8C5; xor esi, esi; call wa32_t2
    mov edi, 0xF8D5; mov esi, 0x1004; call wa32_t2
    mov edi, 0xF1A1; mov esi, 0x0104; call wa32_t2
    mov edi, r13d; call wa32_patch_here
    mov edi, 0xF8D5; xor esi, esi; call wa32_t2     # ldr.w r0, [r5]
    mov edi, 0xEB00; mov esi, 0x0204; call wa32_t2  # add.w r2, r0, r4
    mov edi, 0xEBA1; mov esi, 0x0104; call wa32_t2  # sub.w r1, r1, r4
    mov edi, 0xF8C5; mov esi, 0x2000; call wa32_t2
    mov edi, 0xF8C5; mov esi, 0x1004; call wa32_t2
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 0xF802; mov esi, 0x3C01; call wa32_t2  # explicitly terminate reused bytes
    call wa32_emit_api_leave

    # r3 points at the saved cursor, remaining bytes, block and arena address.
    # Free only blocks added after the mark, then restore its allocation cursor.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .Lwh_flush_str
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    call wa32_emit_api_enter
    mov edi, 4; mov esi, 3; call wa32_mov_rr
    mov edi, 0xF8D4; mov esi, 0x500C; call wa32_t2  # r5 = arena
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF8D5; mov esi, 8; call wa32_t2       # r0 = current block
    mov edi, 0xF8D4; mov esi, 0x1008; call wa32_t2  # r1 = saved block
    mov edi, 0xEBB0; mov esi, 0x0F01; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF8D0; mov esi, 0x1000; call wa32_t2  # r1 = previous block
    mov edi, 0xF8C5; mov esi, 0x1008; call wa32_t2
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, 2; mov esi, 0x8000; call wa32_movw     # MEM_RELEASE
    mov edi, WIN_IAT_VIRTUAL_FREE; call wa32_call_iat
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; mov esi, TRAP_OVERFLOW; call wa32_emit_b_trap
    mov edi, W_AL; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, r14d; call wa32_patch_here
    mov edi, 0xE894; mov esi, 0x0007; call wa32_t2  # ldm.w r4, {r0-r2}
    mov edi, 0xE885; mov esi, 0x0007; call wa32_t2  # stm.w r5, {r0-r2}
    call wa32_emit_api_leave
.Lwh_flush_str:
    call wa32_flush_traps

.Lwh_trap:
    mov rbx, qword ptr [rip + g_used_helpers]
    bt rbx, HELPER_TRAP; jnc .Lwh_slen
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_TRAP * 8], rax
    call wa32_emit_api_enter
    lea rdi, [rip + .Lwa32_s_trap]; mov esi, 20; call wa32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, 2; mov esi, 20; call wa32_movw
    mov edi, -12; call wa32_emit_write_fd
    xor edi, edi; mov esi, 101; call wa32_movw
    mov edi, WIN_IAT_EXIT_PROCESS; call wa32_call_iat

.Lwh_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lwh_affix
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 1; xor esi, esi; call wa32_movw        # r1 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF810; mov esi, 0x2001; call wa32_t2  # ldrb.w r2, [r0, r1]
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax
    mov edi, 0xF101; mov esi, 0x0101; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    xor edi, edi; mov esi, 1; call wa32_mov_rr
    mov edi, 1; xor esi, esi; call wa32_movw        # i64 hi = 0
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2  # bx lr; nop

# r0=text, r1=prefix or suffix. Both paths compare unsigned bytes and
# return a boolean in r0. Only volatile registers are touched.
.Lwh_affix:
    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS; jz .Lwh_seq
    bt rbx, HELPER_STR_ENDS; jnc .Lwh_prefix
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_ENDS * 8], rax

    # Advance r2 by the suffix length, stopping if the text is shorter.
    mov edi, 2; xor esi, esi; call wa32_mov_rr
    mov edi, 3; mov esi, 1; call wa32_mov_rr
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF813; mov esi, 0xCB01; call wa32_t2  # ldrb.w r12, [r3], #1
    mov edi, 0xF1BC; mov esi, 0x0F00; call wa32_t2  # cmp.w r12, #0
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF812; mov esi, 0xCB01; call wa32_t2  # ldrb.w r12, [r2], #1
    mov edi, 0xF1BC; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2

    # Keep the two cursors this far apart until r0 points at the tail.
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF812; mov esi, 0x3B01; call wa32_t2  # ldrb.w r3, [r2], #1
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2  # cmp.w r3, #0
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2  # add.w r0, r0, #1
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b

.Lwh_prefix:
    # The empty pattern succeeds before reading a byte of the text.
    mov r13, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_STARTS * 8], r13
    mov edi, 0xF811; mov esi, 0x3B01; call wa32_t2  # ldrb.w r3, [r1], #1
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF810; mov esi, 0x2B01; call wa32_t2  # ldrb.w r2, [r0], #1
    mov edi, 0xEBB2; mov esi, 0x0F03; call wa32_t2  # cmp.w r2, r3
    mov edi, W_EQ; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2

.Lwh_seq:
    bt rbx, HELPER_STR_EQ; jnc .Lwh_argc
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF810; mov esi, 0x2B01; call wa32_t2  # ldrb.w r2, [r0], #1
    mov edi, 0xF811; mov esi, 0x3B01; call wa32_t2  # ldrb.w r3, [r1], #1
    mov edi, 0xEBB2; mov esi, 0x0F03; call wa32_t2  # cmp.w r2, r3
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2

.Lwh_argc:
    bt rbx, HELPER_OS_ARGC; jnc .Lwh_arg
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, 0xE92D; mov esi, 0x4010; call wa32_t2  # push.w {r4, lr}
    mov edi, WIN_IAT_GET_CMD_LINE_A; call wa32_emit_api_call
    mov edi, 1; xor esi, esi; call wa32_movw        # r1 = count = 0
    mov r13, qword ptr [rip + g_code_len]           # skip_ws:
    mov edi, 0xF890; mov esi, 0x2000; call wa32_t2  # ldrb.w r2, [r0, #0]
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [1] done
    mov edi, 0xF1B2; mov esi, 0x0F20; call wa32_t2  # ' '
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1B2; mov esi, 0x0F09; call wa32_t2  # '\t'
    mov edi, W_NE; call wa32_emit_b_ph; mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    # tok:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xF101; mov esi, 0x0101; call wa32_t2  # count++
    mov edi, 0xF1B2; mov esi, 0x0F22; call wa32_t2  # '"'
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xF890; mov esi, 0x2000; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [2] done
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F22; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r15d; call wa32_patch_b
    # unq:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xF890; mov esi, 0x2000; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [3] done
    mov edi, 0xF1B2; mov esi, 0x0F20; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, 0xF1B2; mov esi, 0x0F09; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, 0xF100; mov esi, 0x0001; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r15d; call wa32_patch_b
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    xor edi, edi; mov esi, 1; call wa32_mov_rr
    mov edi, 1; xor esi, esi; call wa32_movw        # i64 hi = 0
    mov edi, 0xE8BD; mov esi, 0x8010; call wa32_t2

.Lwh_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lwh_fsraw
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 0xE92D; mov esi, 0x41F0; call wa32_t2  # push.w {r4..r8, lr}
    mov edi, 4; xor esi, esi; call wa32_mov_rr      # r4 = target_idx
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # [0] hi != 0 -> empty
    mov edi, 0xF1B4; mov esi, 0x0F00; call wa32_t2
    mov edi, W_LT; call wa32_emit_b_ph; push rax    # [1] empty
    mov edi, WIN_IAT_GET_CMD_LINE_A; call wa32_emit_api_call
    mov edi, 5; xor esi, esi; call wa32_mov_rr      # r5 = p
    mov edi, 6; xor esi, esi; call wa32_movw        # r6 = cur_idx = 0
    mov r13, qword ptr [rip + g_code_len]           # skip_ws:
    mov edi, 0xF895; mov esi, 0x2000; call wa32_t2  # ldrb.w r2, [r5]
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [2] empty
    mov edi, 0xF1B2; mov esi, 0x0F20; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1B2; mov esi, 0x0F09; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r15, rax
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xF105; mov esi, 0x0501; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    # tok: r7 = start, scan -> r8 = end
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xF1B2; mov esi, 0x0F22; call wa32_t2  # '"'
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF105; mov esi, 0x0501; call wa32_t2
    mov edi, 7; mov esi, 5; call wa32_mov_rr
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xF895; mov esi, 0x2000; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [3] q_nul
    mov edi, 0xF1B2; mov esi, 0x0F22; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [4] q_end
    mov edi, 0xF105; mov esi, 0x0501; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r15d; call wa32_patch_b
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b # [4]
    mov edi, 8; mov esi, 5; call wa32_mov_rr
    mov edi, 0xF105; mov esi, 0x0501; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; push rax    # [5] have
    pop r15; pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b # [3]
    mov edi, 8; mov esi, 5; call wa32_mov_rr
    mov edi, W_AL; call wa32_emit_b_ph; push rax    # [6] have
    # unq:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 7; mov esi, 5; call wa32_mov_rr
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF895; mov esi, 0x2000; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [7]
    mov edi, 0xF1B2; mov esi, 0x0F20; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [8]
    mov edi, 0xF1B2; mov esi, 0x0F09; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # [9]
    mov edi, 0xF105; mov esi, 0x0501; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r14d; call wa32_patch_b
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    mov edi, 8; mov esi, 5; call wa32_mov_rr
    # have:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b # [6]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xEBB6; mov esi, 0x0F04; call wa32_t2  # cmp r6, r4
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF106; mov esi, 0x0601; call wa32_t2
    mov edi, W_AL; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    # Copy [r7..r8) into the same stable storage used by other strings.
    mov edi, r14d; call wa32_patch_here
    mov edi, 4; mov esi, 7; call wa32_mov_rr
    mov edi, 0xEBA8; mov esi, 0x0507; call wa32_t2  # sub.w r5, r8, r7
    call wa32_emit_string_copy
    mov edi, W_AL; call wa32_emit_b_ph; mov r15, rax
    # empty:
    pop rdi; call wa32_patch_here                   # [2]
    pop rdi; call wa32_patch_here                   # [1]
    pop rdi; call wa32_patch_here                   # [0]
    lea rdi, [rip + .Lwa32_s_empty]; xor esi, esi; call wa32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 0xE8BD; mov esi, 0x81F0; call wa32_t2  # pop.w {r4..r8, pc}

.Lwh_fsraw:
    bt rbx, HELPER_FS_RAW_IO; jnc .Lwh_fsex
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    # r0 = path, r1 = buffer, r2 = length, r3 = mode (0 read, 1 write).
    # Return (bytes, 0) or (-1, Win32 error). Preserve a failed transfer's
    # original error across CloseHandle and retry short successful writes.
    call wa32_emit_api_enter
    mov edi, 0xE92D; mov esi, 0x0580; call wa32_t2  # push.w {r7, r8, r10}
    mov edi, 0xF1AD; mov esi, 0x0D14; call wa32_t2  # stack args, IAT slot, transferred
    mov edi, 5; mov esi, 1; call wa32_mov_rr        # r5 = buffer
    mov edi, 7; mov esi, 2; call wa32_mov_rr        # r7 = length
    mov edi, 10; mov esi, 3; call wa32_mov_rr       # r10 = mode
    mov edi, 8; xor esi, esi; call wa32_movw        # r8 = total
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    mov edi, 1; mov esi, 0x80000000; call wa32_mov_imm32
    mov edi, 2; mov esi, .Lwin_read_share; call wa32_movw
    mov edi, 3; mov esi, PATCH_IAT; mov edx, WIN_IAT_READ_FILE; call wa32_mov_abs
    mov edi, 12; mov esi, 3; call wa32_movw         # OPEN_EXISTING
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; call wa32_patch_here
    mov edi, 1; mov esi, 0x40000000; call wa32_mov_imm32
    mov edi, 2; xor esi, esi; call wa32_movw
    mov edi, 3; mov esi, PATCH_IAT; mov edx, WIN_IAT_WRITE_FILE; call wa32_mov_abs
    mov edi, 12; mov esi, 2; call wa32_movw         # CREATE_ALWAYS
    mov edi, r14d; call wa32_patch_here
    mov edi, 0xF8CD; mov esi, 0xC000; call wa32_t2
    mov edi, 0xF8CD; mov esi, 0x300C; call wa32_t2  # [sp+12] = IAT slot
    mov edi, 12; mov esi, 0x80; call wa32_movw      # FILE_ATTRIBUTE_NORMAL
    mov edi, 0xF8CD; mov esi, 0xC004; call wa32_t2
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, 0xF8CD; mov esi, 0x3008; call wa32_t2
    mov edi, WIN_IAT_CREATE_FILE_A; call wa32_call_iat
    mov edi, 0xF110; mov esi, 0x0F01; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; push rax    # open error
    mov edi, 4; xor esi, esi; call wa32_mov_rr      # r4 = handle
    mov edi, 12; xor esi, esi; call wa32_movw
    mov edi, 0xF8CD; mov esi, 0xC000; call wa32_t2  # lpOverlapped = NULL

    mov r13, qword ptr [rip + g_code_len]           # transfer loop
    mov edi, 0xEBB8; mov esi, 0x0F07; call wa32_t2  # cmp.w r8, r7
    mov edi, W_CS; call wa32_emit_b_ph; mov r14, rax
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, 0xEB05; mov esi, 0x0108; call wa32_t2  # r1 = buffer + total
    mov edi, 0xEBA7; mov esi, 0x0208; call wa32_t2  # r2 = length - total
    mov edi, 0xF10D; mov esi, 0x0310; call wa32_t2  # r3 = &transferred
    mov edi, 0xF8DD; mov esi, 0xC00C; call wa32_t2
    mov edi, 0xF8DC; mov esi, 0xC000; call wa32_t2
    mov edi, 0x47E0; mov esi, 0xBF00; call wa32_t2  # blx ReadFile/WriteFile
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r15, rax
    mov edi, 0xF8DD; mov esi, 0x1010; call wa32_t2
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2
    mov edi, 0xEB08; mov esi, 0x0801; call wa32_t2  # add.w r8, r8, r1 (flags unchanged)
    mov edi, W_NE; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, 0xF1BA; mov esi, 0x0F00; call wa32_t2  # zero bytes: EOF or stalled write
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    xor edi, edi; mov esi, 29; call wa32_movw       # ERROR_WRITE_FAULT
    mov edi, W_AL; call wa32_emit_b_ph; push rax
    mov edi, r15d; call wa32_patch_here
    mov edi, WIN_IAT_GET_LAST_ERROR; call wa32_call_iat
    pop rdi; call wa32_patch_here
    mov edi, 8; xor esi, esi; call wa32_mov_rr
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, WIN_IAT_CLOSE_HANDLE; call wa32_call_iat
    mov edi, 1; mov esi, 8; call wa32_mov_rr
    mov edi, W_AL; call wa32_emit_b_ph; mov r15, rax

    mov edi, r13d; call wa32_patch_here             # EOF
    mov edi, r14d; call wa32_patch_here             # full read/write
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, WIN_IAT_CLOSE_HANDLE; call wa32_call_iat
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    xor edi, edi; mov esi, 8; call wa32_mov_rr
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, W_NE; call wa32_emit_b_ph; mov r14, rax
    pop rdi; call wa32_patch_here                   # open or close error
    mov edi, WIN_IAT_GET_LAST_ERROR; call wa32_call_iat
    mov edi, 1; xor esi, esi; call wa32_mov_rr
    mov edi, r15d; call wa32_patch_here
    xor edi, edi; mov esi, -1; call wa32_mov_imm32
    mov edi, r14d; call wa32_patch_here
    mov edi, 0xF10D; mov esi, 0x0D14; call wa32_t2
    mov edi, 0xE8BD; mov esi, 0x0580; call wa32_t2
    call wa32_emit_api_leave

.Lwh_fsex:
    # r0 = path, r1 = desired directory bit (0 or 16), or 1 for either
    bt rbx, HELPER_FS_EXISTS; jnc .Lwh_fssize
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    call wa32_emit_api_enter
    mov edi, 4; mov esi, 1; call wa32_mov_rr
    mov edi, WIN_IAT_GET_FILE_ATTR; call wa32_call_iat
    mov edi, 0xF110; mov esi, 0x0F01; call wa32_t2  # cmn r0, #1 (INVALID_FILE_ATTRIBUTES)
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    mov edi, 0xF000; mov esi, 0x0010; call wa32_t2  # and.w r0, r0, #16
    mov edi, 0xEBB0; mov esi, 0x0F04; call wa32_t2  # cmp.w r0, r4
    xor edi, edi; mov esi, 1; call wa32_movw
    mov edi, W_EQ; call wa32_emit_b_ph; mov r14, rax
    mov edi, 0xF1B4; mov esi, 0x0F01; call wa32_t2  # cmp.w r4, #1
    mov edi, W_EQ; call wa32_emit_b_ph; mov r15, rax
    mov edi, r13d; call wa32_patch_here
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, r14d; call wa32_patch_here
    mov edi, r15d; call wa32_patch_here
    call wa32_emit_api_leave

.Lwh_fssize:
    # GetFileAttributesExA(path, GetFileExInfoStandard, &data)
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_STAT_OP; jz .Lwh_fspath
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_STAT_OP * 8], rax
    call wa32_emit_api_enter
    mov edi, 4; mov esi, 1; call wa32_mov_rr
    mov edi, 0xF1AD; mov esi, 0x0D28; call wa32_t2  # 36-byte WIN32_FILE_ATTRIBUTE_DATA, aligned
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, 2; mov esi, 13; call wa32_mov_rr
    mov edi, WIN_IAT_PE32_GET_FILE_ATTR_EX; call wa32_call_iat
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    mov edi, WIN_IAT_GET_LAST_ERROR; call wa32_call_iat
    mov edi, W_AL; call wa32_emit_b_ph; push rax
    mov edi, r13d; call wa32_patch_here
    mov edi, 0xF8DD; mov esi, 0x1000; call wa32_t2  # ldr.w r1, [sp]
    mov edi, 0xF011; mov esi, 0x0F10; call wa32_t2  # tst.w r1, #FILE_ATTRIBUTE_DIRECTORY
    xor edi, edi; mov esi, 267; call wa32_movw      # ERROR_DIRECTORY
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    # Full 64-bit file size (nFileSizeHigh:nFileSizeLow).
    mov edi, 0xF8DD; mov esi, 0x201C; call wa32_t2  # r2 = nFileSizeHigh
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2  # signed i64 overflow (>= 2^63)?
    mov edi, W_MI; call wa32_emit_b_ph; mov r13, rax
    mov edi, 0xF8DD; mov esi, 0x0020; call wa32_t2  # r0 = nFileSizeLow
    mov edi, 1; xor esi, esi; call wa32_movw        # tag = 0 (Ok)
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; call wa32_patch_here
    xor edi, edi; mov esi, 534; call wa32_movw      # ERROR_ARITHMETIC_OVERFLOW
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    mov edi, 1; mov esi, 1; call wa32_movw          # tag = 1 (Err)
    mov edi, 2; xor esi, esi; call wa32_movw        # hi = 0
    mov edi, r14d; call wa32_patch_here
    call wa32_emit_api_result

.Lwh_fspath:
    # r0 = path, r1 = destination or NULL, r2 = Result, r3 = IAT slot
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .Lwh_sleep
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    call wa32_emit_api_enter
    mov edi, 4; mov esi, 2; call wa32_mov_rr
    mov edi, 0xF8D3; mov esi, 0xC000; call wa32_t2  # ldr.w r12, [r3]
    mov edi, 0x47E0; mov esi, 0xBF00; call wa32_t2  # blx r12
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    xor edi, edi; xor esi, esi; call wa32_movw
    mov edi, 1; xor esi, esi; call wa32_movw
    mov edi, W_NE; call wa32_emit_b_ph; mov r13, rax
    mov edi, WIN_IAT_GET_LAST_ERROR; call wa32_call_iat
    mov edi, 1; mov esi, 1; call wa32_movw
    mov edi, r13d; call wa32_patch_here
    mov edi, 2; xor esi, esi; call wa32_movw
    call wa32_emit_api_result

.Lwh_sleep:
    # 64-bit sleepMs(r1:r0 = ms) via chunked Sleep(DWORD <= 0x7FFFFFFF)
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lwh_osexec
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    mov edi, 0xF1B1; mov esi, 0x0F00; call wa32_t2  # cmp.w r1, #0
    mov edi, W_LT; call wa32_emit_b_ph; push rax
    mov edi, W_GT; call wa32_emit_b_ph; push rax
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2  # cmp.w r0, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax
    pop r14; pop r13; pop rdi; call wa32_patch_here
    mov edi, 0x4770; mov esi, 0xBF00; call wa32_t2  # bx lr; nop
    mov edi, r13d; call wa32_patch_here
    mov edi, r14d; call wa32_patch_here
    call wa32_emit_api_enter
    mov edi, 4; xor esi, esi; call wa32_mov_rr      # r4 = ms lo
    mov edi, 5; mov esi, 1; call wa32_mov_rr        # r5 = ms hi
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF1B5; mov esi, 0x0F00; call wa32_t2  # cmp.w r5, #0
    mov edi, W_NE; call wa32_emit_b_ph; push rax    # chunk
    mov edi, 0xF1B4; mov esi, 0x0F00; call wa32_t2  # cmp.w r4, #0 (signed < 0 means >= 2^31)
    mov edi, W_LT; call wa32_emit_b_ph; push rax    # chunk
    xor edi, edi; mov esi, 4; call wa32_mov_rr
    mov edi, WIN_IAT_SLEEP; call wa32_call_iat
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    pop rdi; call wa32_patch_here
    pop rdi; call wa32_patch_here
    xor edi, edi; mov esi, 0x7FFFFFFF; call wa32_mov_imm32
    mov edi, WIN_IAT_SLEEP; call wa32_call_iat
    mov edi, 2; mov esi, 0x7FFFFFFF; call wa32_mov_imm32
    mov edi, 0xEBB4; mov esi, 0x0402; call wa32_t2  # subs.w r4, r4, r2
    mov edi, 0xF165; mov esi, 0x0500; call wa32_t2  # sbc.w r5, r5, #0
    mov edi, 0xEA54; mov esi, 0x0C05; call wa32_t2  # orrs.w r12, r4, r5
    mov edi, W_NE; call wa32_emit_b_ph
    mov edi, eax; mov esi, r13d; call wa32_patch_b
    mov edi, r14d; call wa32_patch_here
    call wa32_emit_api_leave

.Lwh_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lwh_done
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    # r0=cmd -> CreateProcessA(NULL, "cmd.exe /c "+cmd, NULL, NULL, 0, 0, NULL, NULL, &si, &pi)
    # Reserve 640B on stack: [sp+0..23]=args4..9, [sp+24..91]=STARTUPINFOA(68B),
    # [sp+96..111]=PROCESS_INFORMATION(16B), [sp+112]=exit_code, [sp+128..639]=cmdline(512B)
    mov edi, 0xE92D; mov esi, 0x4030; call wa32_t2  # push.w {r4, r5, lr}
    mov edi, 12; mov esi, 644; call wa32_mov_imm32  # 12+644=656 (8B aligned)
    mov edi, 0xEBAD; mov esi, 0x0D0C; call wa32_t2
    mov edi, 4; xor esi, esi; call wa32_mov_rr      # r4 = cmd
    # Zero [sp..sp+128)
    mov edi, 1; mov esi, 13; call wa32_mov_rr
    mov edi, 2; mov esi, 128; call wa32_movw
    mov edi, 3; xor esi, esi; call wa32_movw
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF801; mov esi, 0x3B01; call wa32_t2  # strb r3, [r1], #1
    mov edi, 0xF1A2; mov esi, 0x0201; call wa32_t2
    mov edi, 0xF1B2; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    # Copy "cmd.exe /c " + cmd into [sp+128]
    mov edi, 0xF10D; mov esi, 0x0580; call wa32_t2  # add.w r5, sp, #128
    lea rdi, [rip + .Lwa32_s_cmd]; mov esi, 11; call wa32_add_rodata
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, eax; call wa32_mov_abs
    mov edi, 2; mov esi, 5; call wa32_mov_rr
    mov edi, 11; call wa32_emit_memcpy
    mov r13, qword ptr [rip + g_code_len]           # copy cmd
    mov edi, 0xF814; mov esi, 0x3B01; call wa32_t2
    mov edi, 0xF802; mov esi, 0x3B01; call wa32_t2
    mov edi, 0xF1B3; mov esi, 0x0F00; call wa32_t2
    mov edi, W_NE; call wa32_emit_b_ph; mov edi, eax; mov esi, r13d; call wa32_patch_b
    # STARTUPINFOA.cb = 68 at [sp+24]
    mov edi, 12; mov esi, 68; call wa32_movw
    mov edi, 0xF8CD; mov esi, 0xC018; call wa32_t2
    # args 4..9 at [sp+0..20]: 0, 0, 0, 0, &si(sp+24), &pi(sp+96)
    mov edi, 0xF10D; mov esi, 0x0C18; call wa32_t2  # r12 = sp+24
    mov edi, 0xF8CD; mov esi, 0xC010; call wa32_t2  # [sp+16] = &si
    mov edi, 0xF10D; mov esi, 0x0C60; call wa32_t2  # r12 = sp+96
    mov edi, 0xF8CD; mov esi, 0xC014; call wa32_t2  # [sp+20] = &pi
    xor edi, edi; xor esi, esi; call wa32_movw      # r0 = NULL
    mov edi, 1; mov esi, 5; call wa32_mov_rr        # r1 = cmdline
    mov edi, 2; xor esi, esi; call wa32_movw
    mov edi, 3; xor esi, esi; call wa32_movw
    mov edi, WIN_IAT_CREATE_PROC_A; call wa32_call_iat
    mov edi, 0xF1B0; mov esi, 0x0F00; call wa32_t2
    mov edi, W_EQ; call wa32_emit_b_ph; mov r13, rax
    mov edi, 0xF8DD; mov esi, 0x0060; call wa32_t2  # r0 = pi.hProcess
    mov edi, 1; mov esi, -1; call wa32_mov_imm32    # INFINITE
    mov edi, WIN_IAT_WAIT_SINGLE; call wa32_call_iat
    mov edi, 0xF8DD; mov esi, 0x0060; call wa32_t2
    mov edi, 0xF10D; mov esi, 0x0170; call wa32_t2  # r1 = sp+112 (&exit_code)
    mov edi, WIN_IAT_GET_EXIT_CODE; call wa32_call_iat
    mov edi, 0xF8DD; mov esi, 0x0060; call wa32_t2
    mov edi, WIN_IAT_CLOSE_HANDLE; call wa32_call_iat
    mov edi, 0xF8DD; mov esi, 0x0064; call wa32_t2  # pi.hThread
    mov edi, WIN_IAT_CLOSE_HANDLE; call wa32_call_iat
    mov edi, 0xF8DD; mov esi, 0x0070; call wa32_t2  # r0 = exit_code
    mov edi, W_AL; call wa32_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    xor edi, edi; mov esi, -1; call wa32_mov_imm32
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call wa32_patch_b
    mov edi, 12; mov esi, 644; call wa32_mov_imm32
    mov edi, 0xEB0D; mov esi, 0x0D0C; call wa32_t2
    mov edi, 0xE8BD; mov esi, 0x8030; call wa32_t2

.Lwh_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lwa32_ty_size: .byte 0, 8, 1, 4, 4, 1, 2, 4, 1, 2, 4, 8, 4, 4, 0, 0
.Lwa32_s_main:  .asciz "main"
.Lwa32_s_true:  .asciz "true"
.Lwa32_s_false: .asciz "false"
.Lwa32_s_empty: .asciz ""
.Lwa32_s_cmd:   .asciz "cmd.exe /c "
.Lwa32_s_trap:  .asciz "error: runtime trap\n"
.Lwa32_e_nomain:.asciz "error: no 'main' function found for windows-arm32\n"
