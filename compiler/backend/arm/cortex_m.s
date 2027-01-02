# compiler/backend/arm/cortex_m.s - Pure x86_64 ASM -> Native ARM Cortex-M (ARMv7-M Thumb-2) Codegen
# Emits position-independent Thumb-2 firmware starting with a 64-byte Cortex-M vector table:
#   [0x00] = 0x20010000 (initial MSP), [0x04] = 0x00000041 (Reset_Handler | 1)
#   [0x08..0x3C] = 0x00000049 (fault_halt | 1)
#   [0x40] = Reset_Handler: bl main; wfi; b -4
# Supports UART0 MMIO print/println (0x4000C000), MMIO memRead/memWrite, arrays, loops,
# recursion, runtime bounds/div0 traps, and inline Cortex-M asm().
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ CM_MAX_VARS,   256
.equ CM_MAX_JUMPS,  JUMPS_MAX
.equ CM_MAX_TRAPS,  65536

# ARMv7-M condition codes
.equ CM_EQ, 0
.equ CM_NE, 1
.equ CM_HS, 2
.equ CM_LO, 3
.equ CM_VS, 6
.equ CM_GE, 10
.equ CM_LT, 11
.equ CM_GT, 12
.equ CM_LE, 13

# UART0 Data Register (LM3S6965EVB QEMU Cortex-M3 / standard Stellaris UART0)
.equ CM_UART0_LO, 0xC000
.equ CM_UART0_HI, 0x4000

SEC_BSS
.p2align 3
cm_var_off:       .quad 0                       # positive byte offset below r7 (fp)
cm_frame_sz:      .quad 0
cm_cur_vmeta:     .quad 0
cm_cur_fn_idx:    .quad 0
cm_loop_depth:    .quad 0
cm_brk_cnt:       .quad 0
cm_cnt_cnt:       .quad 0
cm_brk_offs:      .quad 0
cm_brk_depths:    .quad 0
cm_cnt_offs:      .quad 0
cm_cnt_depths:    .quad 0
cm_trap_cnt:      .quad 0
cm_trap_tab:      .quad 0                       # { b_off(4), kind(4) }

SEC_TEXT

cm_ensure_bufs:
    cmp qword ptr [rip + cm_var_off], 0
    jne 1f
    mov rdi, (CM_MAX_VARS * 4) + (CM_MAX_JUMPS * 4) * 4 + (CM_MAX_TRAPS * 8)
    call sys_mmap_anon
    mov qword ptr [rip + cm_var_off], rax
    add rax, CM_MAX_VARS * 4
    mov qword ptr [rip + cm_brk_offs], rax
    add rax, CM_MAX_JUMPS * 4
    mov qword ptr [rip + cm_brk_depths], rax
    add rax, CM_MAX_JUMPS * 4
    mov qword ptr [rip + cm_cnt_offs], rax
    add rax, CM_MAX_JUMPS * 4
    mov qword ptr [rip + cm_cnt_depths], rax
    add rax, CM_MAX_JUMPS * 4
    mov qword ptr [rip + cm_trap_tab], rax
1:  ret

# --- Low-Level Thumb / Thumb-2 Emitters ---

# cm_emit16(edi=hw16)
cm_emit16:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    add rax, 2
    mov qword ptr [rip + g_code_len], rax
    ret

# cm_emit32_le(edi=word32) (data word, e.g. vector table)
cm_emit32_le:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

# cm_emit_t2(edi=hw1, esi=hw2): 32-bit Thumb-2 instruction
cm_emit_t2:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    mov word ptr [rcx + rax + 2], si
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

cm_align4:
    test qword ptr [rip + g_code_len], 2
    jz 1f
    mov edi, 0xBF00                             # nop
    call cm_emit16
1:  ret

cm_add_rodata:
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

# cm_encode_movwt(edi=rd, esi=imm16, edx=is_movt) -> eax=hw1, edx=hw2
cm_encode_movwt:
    mov r8d, esi; shr r8d, 12; and r8d, 0xF     # imm4
    mov r9d, esi; shr r9d, 11; and r9d, 1       # i
    mov r10d, esi; shr r10d, 8; and r10d, 7     # imm3
    mov r11d, esi; and r11d, 0xFF               # imm8
    mov eax, 0xF240
    test edx, edx; jz 1f
    mov eax, 0xF2C0
1:  shl r9d, 10; or eax, r9d; or eax, r8d       # hw1
    shl r10d, 12; shl edi, 8
    mov edx, r10d; or edx, edi; or edx, r11d    # hw2
    ret

# cm_movw(edi=rd, esi=imm16)
cm_movw:
    xor edx, edx
    call cm_encode_movwt
    mov edi, eax; mov esi, edx
    jmp cm_emit_t2

# cm_movt(edi=rd, esi=imm16)
cm_movt:
    mov edx, 1
    call cm_encode_movwt
    mov edi, eax; mov esi, edx
    jmp cm_emit_t2

# cm_mov_imm(edi=rd, esi=imm32): loads any 32-bit immediate into r<rd> (0..7)
cm_mov_imm:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp r12d, 0; jl 1f
    cmp r12d, 255; ja 1f
    # Thumb-1 movs rd, #imm8
    mov edi, ebx; shl edi, 8; or edi, 0x2000; or edi, r12d
    call cm_emit16
    pop r12; pop rbx; ret
1:  mov edi, ebx; mov esi, r12d; and esi, 0xFFFF
    call cm_movw
    mov eax, r12d; shr eax, 16
    test eax, eax; jz 2f
    mov edi, ebx; mov esi, eax
    call cm_movt
2:  pop r12; pop rbx; ret

# cm_patch_branch(edi=code_off, esi=target_off, edx=is_bl): patches 32-bit T1 bl or T4 b.w
cm_patch_branch:
    sub esi, edi
    sub esi, 4                                  # rel = target - (pc + 4)
    mov eax, esi; shr eax, 24; and eax, 1       # S
    mov ecx, esi; shr ecx, 23; and ecx, 1       # I1
    xor ecx, eax; xor ecx, 1                    # J1 = ~(I1 ^ S)
    mov r8d, esi; shr r8d, 22; and r8d, 1       # I2
    xor r8d, eax; xor r8d, 1                    # J2 = ~(I2 ^ S)
    mov r9d, esi; shr r9d, 12; and r9d, 0x3FF   # imm10
    mov r10d, esi; shr r10d, 1; and r10d, 0x7FF # imm11
    shl eax, 10; or eax, 0xF000; or eax, r9d    # hw1
    shl ecx, 13; shl r8d, 11
    mov r11d, 0x9000                            # b.w
    test edx, edx; jz 1f
    mov r11d, 0xD000                            # bl
1:  or r11d, ecx; or r11d, r8d; or r11d, r10d   # hw2
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rdi], ax
    mov word ptr [rcx + rdi + 2], r11w
    ret

# cm_emit_b_ph() -> rax (code_off of 32-bit b.w placeholder)
cm_emit_b_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0xF000; mov esi, 0x9000; call cm_emit_t2
    pop rax
    ret

# cm_emit_bc_long(edi=cond) -> rax (code_off of b.w placeholder)
# Emits `b<!cond> +2; b.w target` (2+4=6 bytes, ±16 MiB range)
cm_emit_bc_long:
    xor edi, 1                                  # invert cond
    shl edi, 8; or edi, 0xD001                  # imm8 = +1 -> target = pc + 4 + 2 = next after b.w
    call cm_emit16
    jmp cm_emit_b_ph

# cm_emit_bl_helper(edi=helper_id)
cm_emit_bl_helper:
    push rbx
    mov ebx, edi
    mov eax, edi
    bts qword ptr [rip + g_used_helpers], rax
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0xF000; mov esi, 0xD000; call cm_emit_t2
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; call patch_add_plain
    pop rbx
    ret

# cm_emit_adr(edi=rd (0..7), esi=patch_kind, edx=target)
# Emits PIC 10-byte sequence: movw rd, #0; movt rd, #0; add rd, pc
# Patched delta = target - (movw_off + 12)
cm_emit_adr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, ebx; xor esi, esi; call cm_movw
    mov edi, ebx; xor esi, esi; call cm_movt
    mov edi, 0x4478; or edi, ebx; call cm_emit16 # add rd, pc
    pop rdi
    mov esi, r12d; mov edx, r13d; mov ecx, ebx   # EXTRA = rd
    call patch_add
    pop r13; pop r12; pop rbx
    ret

cm_push_r0:
    mov edi, 0xB401; jmp cm_emit16              # push {r0}
cm_pop_reg:
    # edi = reg (0..7)
    mov ecx, edi; mov eax, 1; shl eax, cl; or eax, 0xBC00
    mov edi, eax; jmp cm_emit16                 # pop {r<reg>}

cm_var_type:
    mov rcx, qword ptr [rip + cm_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

# cm_lea_var(edi=var_id, esi=rd (0..6)): rd = r7 - cm_var_off[var_id] (clobbers r3 if rd!=3)
cm_lea_var:
    push rbx; push r12
    mov rax, qword ptr [rip + cm_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    mov ebx, esi
    mov edi, ebx; mov esi, r12d; call cm_mov_imm
    # subs rd, r7, rd: 0x1A00 | (rd << 6) | (7 << 3) | rd
    mov edi, ebx; shl edi, 6; or edi, 0x1A38; or edi, ebx
    call cm_emit16
    pop r12; pop rbx; ret

# cm_load_var(edi=var_id, esi=rd (0..6)): rd = [r7 - off]
cm_load_var:
    push rbx; push r12
    mov rax, qword ptr [rip + cm_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    mov ebx, esi
    cmp r12d, 255; ja 1f
    # Thumb-2 ldr.w rd, [r7, #-off]
    mov edi, 0xF857
    mov esi, ebx; shl esi, 12; or esi, 0x0C00; or esi, r12d
    call cm_emit_t2
    pop r12; pop rbx; ret
1:  mov edi, ebx; mov esi, r12d; call cm_mov_imm
    mov edi, ebx; shl edi, 6; or edi, 0x1A38; or edi, ebx; call cm_emit16
    mov edi, ebx; shl edi, 3; or edi, 0x6800; or edi, ebx; call cm_emit16 # ldr rd, [rd, #0]
    pop r12; pop rbx; ret

# cm_store_var(edi=var_id, esi=rs (0..6)): [r7 - off] = rs (clobbers r3 if off>255)
cm_store_var:
    push rbx; push r12
    mov rax, qword ptr [rip + cm_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    mov ebx, esi
    cmp r12d, 255; ja 1f
    # Thumb-2 str.w rs, [r7, #-off]
    mov edi, 0xF847
    mov esi, ebx; shl esi, 12; or esi, 0x0C00; or esi, r12d
    call cm_emit_t2
    pop r12; pop rbx; ret
1:  mov edi, 3; mov esi, r12d; call cm_mov_imm
    mov edi, 0x1AF8; or edi, 3; call cm_emit16  # subs r3, r7, r3
    mov edi, 0x6018; or edi, ebx; call cm_emit16 # str rs, [r3, #0]
    pop r12; pop rbx; ret

cm_record_trap:
    # edi = b_off, esi = trap_kind
    mov rax, qword ptr [rip + cm_trap_cnt]
    cmp rax, CM_MAX_TRAPS; jae 9f
    mov r8, rax; inc rax; mov qword ptr [rip + cm_trap_cnt], rax
    mov r9, qword ptr [rip + cm_trap_tab]
    mov dword ptr [r9 + r8 * 8], edi
    mov dword ptr [r9 + r8 * 8 + 4], esi
    ret
9:  call fatal_too_large

cm_emit_bc_trap:
    # edi = cond, esi = trap_kind
    push rsi
    call cm_emit_bc_long
    pop rsi
    mov edi, eax
    jmp cm_record_trap

cm_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + cm_trap_cnt]
    test r12, r12; jz 2f
    xor ebx, ebx
1:  cmp rbx, r12; jae 3f
    mov r13, qword ptr [rip + cm_trap_tab]
    mov edi, dword ptr [r13 + rbx * 8]
    mov rsi, qword ptr [rip + g_code_len]
    xor edx, edx
    call cm_patch_branch
    mov edi, 0; mov esi, dword ptr [r13 + rbx * 8 + 4]; call cm_mov_imm
    mov edi, HELPER_TRAP; call cm_emit_bl_helper
    inc rbx; jmp 1b
3:  mov qword ptr [rip + cm_trap_cnt], 0
2:  pop r13; pop r12; pop rbx; ret

cm_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U8;  je 3f
    cmp edi, TY_U16; je 4f
    ret
1:  mov edi, 0xB240; jmp cm_emit16              # sxtb r0, r0
2:  mov edi, 0xB200; jmp cm_emit16              # sxth r0, r0
3:  mov edi, 0xB2C0; jmp cm_emit16              # uxtb r0, r0
4:  mov edi, 0xB280; jmp cm_emit16              # uxth r0, r0

# cm_emit_narrow_ovf(edi=type): traps with TRAP_OVERFLOW if r0 does not fit in i8/i16/u8/u16 (#762)
cm_emit_narrow_ovf:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U8;  je 3f
    cmp edi, TY_U16; je 4f
    ret
1:  mov edi, 0xB242; call cm_emit16; jmp 5f     # sxtb r2, r0
2:  mov edi, 0xB202; call cm_emit16; jmp 5f     # sxth r2, r0
3:  mov edi, 0xB2C2; call cm_emit16; jmp 5f     # uxtb r2, r0
4:  mov edi, 0xB282; call cm_emit16             # uxth r2, r0
5:  mov edi, 0x4290; call cm_emit16             # cmp r0, r2
    mov edi, CM_NE; mov esi, TRAP_OVERFLOW; jmp cm_emit_bc_trap

# cm_emit_shift_chk(edi=type): traps with TRAP_SHIFT if unsigned r1 >= bit width (#762)
cm_emit_shift_chk:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U16; je 2f
    mov edi, 0x2920; call cm_emit16; jmp 3f     # cmp r1, #32
1:  mov edi, 0x2908; call cm_emit16; jmp 3f     # cmp r1, #8
2:  mov edi, 0x2910; call cm_emit16             # cmp r1, #16
3:  mov edi, CM_HS; mov esi, TRAP_SHIFT; jmp cm_emit_bc_trap

# cm_emit_sdiv_ovf(edi=type): traps with TRAP_OVERFLOW on signed MIN / -1 (#762)
cm_emit_sdiv_ovf:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 9f
    push rbx; push r12
    mov ebx, edi
    mov edi, 0x1C4B; call cm_emit16             # adds r3, r1, #1
    mov edi, CM_NE; call cm_emit_bc_long; mov r12, rax
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_I16; je 2f
    # i32/i64: rsbs r3, r0, #0 sets V=1 iff r0 == -2147483648
    mov edi, 0x4243; call cm_emit16             # rsbs r3, r0, #0
    mov edi, CM_VS; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap
    jmp 3f
1:  mov edi, 3; mov esi, -128; call cm_mov_imm
    mov edi, 0x4298; call cm_emit16             # cmp r0, r3
    mov edi, CM_EQ; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap
    jmp 3f
2:  mov edi, 3; mov esi, -32768; call cm_mov_imm
    mov edi, 0x4298; call cm_emit16             # cmp r0, r3
    mov edi, CM_EQ; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap
3:  mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    pop r12; pop rbx
9:  ret

cm_is_unsigned:
    xor eax, eax
    cmp edi, TY_U8; jb 1f
    cmp edi, TY_U64; ja 1f
    mov eax, 1
1:  ret

# cm_str_len(): r1 = length of the text at r2. A str is a pointer to text with a 0 at the end
# here, so its length has to be counted. Changes r3.
cm_str_len:
    mov edi, 0x2100; call cm_emit16             # movs r1, #0
    mov edi, 0x5C53; call cm_emit16             # 1: ldrb r3, [r2, r1]
    mov edi, 0xB10B; call cm_emit16             # cbz r3, 2f
    mov edi, 0x3101; call cm_emit16             # adds r1, #1
    mov edi, 0xE7FB; jmp cm_emit16              # b 1b; 2:

# cm_emit_elem_addr(edi=base var_id, esi=arr_or_slice_type, edx=1 to bounds-check)
# Input: r0 = index. Output: r2 = element address. Clobbers r1, r2, r3.
cm_emit_elem_addr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    movzx eax, r12b; cmp eax, TY_STR; je .Lcmea_str
    cmp eax, TY_ARRAY_BASE; jb .Lcmea_slice
    test r13d, r13d; jz .Lcmea_arr
    mov edi, 1; mov esi, r12d; shr esi, 16; call cm_mov_imm # r1 = N
    mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    mov edi, CM_HS; mov esi, TRAP_INDEX; call cm_emit_bc_trap
.Lcmea_arr:
    mov edi, ebx; mov esi, 2; call cm_lea_var   # r2 = &arr
    jmp .Lcmea_scale
.Lcmea_str:
    mov edi, ebx; mov esi, 2; call cm_load_var  # r2 = text
    call cm_str_len
    mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    mov edi, CM_HS; mov esi, TRAP_INDEX; call cm_emit_bc_trap
    mov edi, 0x1812; call cm_emit16             # adds r2, r2, r0
    pop r13; pop r12; pop rbx; ret
.Lcmea_slice:
    test r13d, r13d; jz .Lcmea_sptr
    lea edi, [ebx + 1]; mov esi, 1; call cm_load_var # r1 = len
    mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    mov edi, CM_HS; mov esi, TRAP_INDEX; call cm_emit_bc_trap
.Lcmea_sptr:
    mov edi, ebx; mov esi, 2; call cm_load_var  # r2 = ptr
.Lcmea_scale:
    movzx eax, r12b; and eax, 15
    lea rcx, [rip + .Lcm_size_log]
    movzx ecx, byte ptr [rcx + rax]
    # lsls r1, r0, #shift
    mov edi, ecx; shl edi, 6; or edi, 1; call cm_emit16 # 0x0000 | (shift<<6) | (r0<<3) | r1
    # adds r2, r2, r1: 0x1800 | (1<<6) | (2<<3) | 2 = 0x1852
    mov edi, 0x1852; call cm_emit16
    pop r13; pop r12; pop rbx; ret

# cm_load_r2(edi=elem_type): r0 = [r2]
cm_load_r2:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U8;   je 3f
    cmp edi, TY_BOOL; je 3f
    cmp edi, TY_U16;  je 4f
    mov edi, 0x6810; jmp cm_emit16              # ldr r0, [r2, #0]
1:  mov edi, 0x2300; call cm_emit16             # movs r3, #0 (preserve r1 RHS for a[i] += x, issue #754)
    mov edi, 0x56D0; jmp cm_emit16              # ldrsb r0, [r2, r3]
2:  mov edi, 0x2300; call cm_emit16             # movs r3, #0
    mov edi, 0x5ED0; jmp cm_emit16              # ldrsh r0, [r2, r3]
3:  mov edi, 0x7810; jmp cm_emit16              # ldrb r0, [r2, #0]
4:  mov edi, 0x8810; jmp cm_emit16              # ldrh r0, [r2, #0]

# cm_store_r2(edi=elem_type): [r2] = r0
cm_store_r2:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0x6010; jmp cm_emit16              # str r0, [r2, #0]
1:  mov edi, 0x7010; jmp cm_emit16              # strb r0, [r2, #0]
2:  mov edi, 0x8010; jmp cm_emit16              # strh r0, [r2, #0]

# --- Top-Level ARM Cortex-M Codegen Entrypoint ---
.global cortex_m_codegen
cortex_m_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    call cm_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + cm_loop_depth], 0
    mov qword ptr [rip + cm_brk_cnt], 0
    mov qword ptr [rip + cm_cnt_cnt], 0
    mov qword ptr [rip + cm_trap_cnt], 0

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1; jne .Lcm_has_main
    lea rdi, [rip + .Lcm_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .Lcm_has_main
    mov edi, STDERR_FD; lea rsi, [rip + .Lcm_no_main]; call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .Lcm_ret

.Lcm_has_main:
    mov rbx, rax

    # --- 64-byte Cortex-M Vector Table (offset 0x00..0x3F) ---
    mov edi, 0x20010000; call cm_emit32_le      # [0x00] Initial MSP (64 KiB SRAM top)
    mov edi, 0x00000041; call cm_emit32_le      # [0x04] Reset_Handler | 1
    mov r12d, 14
1:  mov edi, 0x00000049; call cm_emit32_le      # [0x08..0x3C] fault_halt | 1
    dec r12d; jnz 1b

    # --- Reset_Handler at 0x40 (8 bytes) ---
    mov r12, qword ptr [rip + g_code_len]       # 0x40
    mov edi, 0xF000; mov esi, 0xD000; call cm_emit_t2 # bl main
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    mov edi, 0xBF30; call cm_emit16             # wfi
    mov edi, 0xE7FD; call cm_emit16             # b -4 (halt loop)

    # --- fault_halt at 0x48 (4 bytes) ---
    mov edi, 0xBF30; call cm_emit16             # wfi
    mov edi, 0xE7FD; call cm_emit16             # b -4

    # --- Emit every user function ---
    xor r12d, r12d
.Lcm_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .Lcm_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call cm_emit_fn
1:  inc r12; jmp .Lcm_fn_loop

.Lcm_helpers:
    call cm_emit_runtime_helpers
    call cm_align4

    # --- Resolve all patches ---
    mov r14, qword ptr [rip + g_code_len]       # rodata start offset
    xor r12d, r12d
.Lcm_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .Lcm_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lcmp_fn
    cmp eax, PATCH_HELPER;  je .Lcmp_helper
    cmp eax, PATCH_RODATA;  je .Lcmp_rodata
    jmp .Lcmp_next

.Lcmp_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov edi, ecx; mov edx, 1; call cm_patch_branch
    jmp .Lcmp_next

.Lcmp_helper:
    lea rax, [rip + g_helper_offs]
    mov rsi, qword ptr [rax + rdx * 8]
    mov edi, ecx; mov edx, 1; call cm_patch_branch
    jmp .Lcmp_next

.Lcmp_rodata:
    # Patch movw/movt at ecx for PC-relative `add rd, pc` at ecx + 8 (PC = ecx + 12)
    lea r8d, [r14d + edx]                       # target = code_len + rodata_off
    sub r8d, ecx
    sub r8d, 12                                 # delta = target - (movw_off + 12)
    mov r9d, dword ptr [r13 + PATCH_OFF_EXTRA]  # rd
    push rcx; push r8; push r9
    mov edi, r9d; mov esi, r8d; and esi, 0xFFFF; xor edx, edx
    call cm_encode_movwt                        # eax=hw1, edx=hw2
    mov rcx, qword ptr [rsp + 16]
    mov r10, qword ptr [rip + g_code_buf]
    mov word ptr [r10 + rcx], ax
    mov word ptr [r10 + rcx + 2], dx
    pop r9; pop r8; pop rcx
    push rcx
    mov edi, r9d; mov esi, r8d; shr esi, 16; mov edx, 1
    call cm_encode_movwt
    pop rcx
    mov r10, qword ptr [rip + g_code_buf]
    mov word ptr [r10 + rcx + 4], ax
    mov word ptr [r10 + rcx + 6], dx

.Lcmp_next:
    inc r12; jmp .Lcm_ploop

.Lcm_pdone:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .Lcm_ret
    mov rax, -1
.Lcm_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Function Emitter ---
cm_emit_epilogue:
    mov edi, 0x46BD; call cm_emit16             # mov sp, r7
    mov edi, 0xBD80; jmp cm_emit16              # pop {r7, pc}

cm_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + cm_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    call cm_align4
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + cm_cur_vmeta], rdx

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out local variables below r7 (4-byte scalar slots)
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    mov r10, qword ptr [rip + cm_var_off]
    mov rsi, qword ptr [rip + cm_cur_vmeta]
.Lcmf_layout:
    cmp r8d, r13d; jae .Lcmf_ldone
    cmp r8d, CM_MAX_VARS; jae .Lcmf_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Lcmf_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lcmf_lscalar
    and edx, 15
    lea rdi, [rip + .Lcm_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lcmf_lnext
.Lcmf_lscalar:
    add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lcmf_lnext:
    inc r8d; jmp .Lcmf_layout

.Lcmf_ldone:
    add r9d, 7; and r9d, -8
    mov qword ptr [rip + cm_frame_sz], r9

    # Prologue: push {r7, lr}; mov r7, sp; sub sp, frame
    mov edi, 0xB580; call cm_emit16             # push {r7, lr}
    mov edi, 0x466F; call cm_emit16             # mov r7, sp
    test r9d, r9d; jz .Lcmf_params
    cmp r9d, 508; ja 1f
    mov edi, r9d; shr edi, 2; or edi, 0xB080; call cm_emit16 # sub sp, #imm7*4
    jmp .Lcmf_params
1:  mov r14d, r9d
2:  cmp r14d, 508; jbe 3f
    mov edi, 0xB0FF; call cm_emit16             # sub sp, #508
    sub r14d, 508; jmp 2b
3:  test r14d, r14d; jz .Lcmf_params
    mov edi, r14d; shr edi, 2; or edi, 0xB080; call cm_emit16

.Lcmf_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx                                # arg index (0..3 in r0..r3)
.Lcmf_ploop:
    cmp r14, -1; je .Lcmf_body
    cmp ebx, 4; jae .Lcmf_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, ebx
    call cm_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    cmp ebx, 4; jae 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi
    mov esi, ebx
    call cm_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcmf_ploop

.Lcmf_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call cm_emit_block
    mov edi, 0x2000; call cm_emit16             # movs r0, #0
    call cm_emit_epilogue
    call cm_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Statements ---
cm_emit_block:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
cm_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call cm_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

cm_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lcms_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    SWITCH_SMALL eax
    CASE eax, NODE_LET, .Lcms_let
    CASE eax, NODE_ASSIGN, .Lcms_let
    CASE eax, NODE_INDEX_ASSIGN, .Lcms_idx_assign
    CASE eax, NODE_IF, .Lcms_if
    CASE eax, NODE_WHILE, .Lcms_while
    CASE eax, NODE_FOR, .Lcms_for
    CASE eax, NODE_FOR_RANGE, .Lcms_for_range
    CASE eax, NODE_FOR_EACH, .Lcms_for_each
    CASE eax, NODE_BREAK, .Lcms_break
    CASE eax, NODE_CONTINUE, .Lcms_continue
    CASE eax, NODE_RETURN, .Lcms_return
    CASE eax, NODE_EXPR_STMT, .Lcms_expr
    CASE eax, NODE_BLOCK, .Lcms_block
    SWITCH_END
    jmp .Lcms_ret

.Lcms_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call cm_var_type; mov r14d, eax
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE + 16; jae 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call cm_emit_arr_init; jmp .Lcms_ret
1:  call cm_expr_a
    mov edi, ebx; xor esi, esi; call cm_store_var
    jmp .Lcms_ret

.Lcms_idx_assign:
    call cm_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call cm_emit_elem_addr                      # r2 = elem addr
    mov edi, 0xB404; call cm_emit16             # push {r2}
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_expr
    mov edi, 2; call cm_pop_reg                 # r2 = elem addr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, 0x4601; call cm_emit16             # mov r1, r0 (rhs)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call cm_load_r2 # r0 = old
    mov edi, 0xB404; call cm_emit16             # push {r2}
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call cm_emit_binop
    mov edi, 2; call cm_pop_reg
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call cm_store_r2
    jmp .Lcms_ret

.Lcms_if:
    call cm_expr_a
    mov edi, 0x2800; call cm_emit16             # cmp r0, #0
    mov edi, CM_EQ; call cm_emit_bc_long; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    call cm_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cm_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    jmp .Lcms_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    jmp .Lcms_ret

.Lcms_while:
    inc qword ptr [rip + cm_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call cm_expr_a
    mov edi, 0x2800; call cm_emit16             # cmp r0, #0
    mov edi, CM_EQ; call cm_emit_bc_long; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_block
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; xor edx, edx; call cm_patch_branch
    mov rdi, r13; call cm_patch_continues
    mov rdi, rbx; call cm_patch_breaks
    dec qword ptr [rip + cm_loop_depth]
    jmp .Lcms_ret

.Lcms_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cm_emit_stmt
    inc qword ptr [rip + cm_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call cm_emit_expr
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_EQ; call cm_emit_bc_long; mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call cm_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cm_emit_stmt
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov rbx, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, ebx; xor edx, edx; call cm_patch_branch
2:  mov rdi, r15; call cm_patch_continues
    mov rdi, rbx; call cm_patch_breaks
    dec qword ptr [rip + cm_loop_depth]
    jmp .Lcms_ret

.Lcms_for_range:
    call cm_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call cm_store_var
    inc qword ptr [rip + cm_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 1; call cm_load_var
    mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    mov edi, CM_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, CM_GT
1:  call cm_emit_bc_long; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cm_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_load_var
    mov edi, 0x3001; call cm_emit16             # adds r0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_store_var
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; xor edx, edx; call cm_patch_branch
    mov rdi, r15; call cm_patch_continues
    mov rdi, rbx; call cm_patch_breaks
    dec qword ptr [rip + cm_loop_depth]
    jmp .Lcms_ret

.Lcms_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call cm_var_type; push rax
    mov edi, 0x2000; call cm_emit16             # movs r0, #0
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call cm_store_var
    inc qword ptr [rip + cm_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; xor esi, esi; call cm_load_var
    mov rax, qword ptr [rsp]; movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, 1; mov esi, eax; shr esi, 16; call cm_mov_imm; jmp 2f
1:  lea edi, [ebx + 1]; mov esi, 1; call cm_load_var
2:  mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    mov edi, CM_GE; call cm_emit_bc_long; mov r14, rax
    mov edi, ebx; mov rsi, qword ptr [rsp]; xor edx, edx; call cm_emit_elem_addr
    mov edi, dword ptr [rsp]; and edi, 15; call cm_load_r2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call cm_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; xor esi, esi; call cm_load_var
    mov edi, 0x3001; call cm_emit16
    pop rdi; xor esi, esi; call cm_store_var
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    pop rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; xor edx, edx; call cm_patch_branch
    mov rdi, r15; call cm_patch_continues
    mov rdi, rbx; call cm_patch_breaks
    dec qword ptr [rip + cm_loop_depth]
    jmp .Lcms_ret

.Lcms_jumps_full:
    call backend_too_many_jumps
.Lcms_break:
    call cm_emit_b_ph
    mov rcx, qword ptr [rip + cm_brk_cnt]; cmp rcx, CM_MAX_JUMPS; jae .Lcms_jumps_full
    mov rdx, qword ptr [rip + cm_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + cm_brk_depths]; mov r8, qword ptr [rip + cm_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + cm_brk_cnt]; jmp .Lcms_ret

.Lcms_continue:
    call cm_emit_b_ph
    mov rcx, qword ptr [rip + cm_cnt_cnt]; cmp rcx, CM_MAX_JUMPS; jae .Lcms_jumps_full
    mov rdx, qword ptr [rip + cm_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + cm_cnt_depths]; mov r8, qword ptr [rip + cm_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + cm_cnt_cnt]; jmp .Lcms_ret

.Lcms_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; cmp rdi, -1; je 1f
    call cm_emit_expr; jmp 2f
1:  mov edi, 0x2000; call cm_emit16
2:  call cm_emit_epilogue; jmp .Lcms_ret

.Lcms_expr:
    call cm_expr_a; jmp .Lcms_ret
.Lcms_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cm_emit_stmts
.Lcms_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

cm_patch_breaks:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + cm_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + cm_brk_cnt]; jae 3f
    mov rdx, qword ptr [rip + cm_brk_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + cm_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; xor edx, edx; call cm_patch_branch; pop rcx
    mov rdx, qword ptr [rip + cm_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

cm_patch_continues:
    push rbx; push r12
    mov rbx, rdi; mov r12, qword ptr [rip + cm_loop_depth]; xor ecx, ecx
1:  cmp rcx, qword ptr [rip + cm_cnt_cnt]; jae 3f
    mov rdx, qword ptr [rip + cm_cnt_depths]; cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx; mov rdx, qword ptr [rip + cm_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; xor edx, edx; call cm_patch_branch; pop rcx
    mov rdx, qword ptr [rip + cm_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

cm_emit_arr_init:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi; mov r14d, edx
    mov eax, r14d; and eax, 15; mov r15d, eax
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lcmai_rep
    mov rbx, qword ptr [r12 + NODE_OFF_A]; xor ecx, ecx
1:  cmp rbx, -1; je .Lcmai_done
    push rcx
    mov rdi, rbx; call cm_emit_expr
    mov edi, r13d; mov esi, 2; call cm_lea_var
    lea rdx, [rip + .Lcm_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov rcx, qword ptr [rsp]; imul rcx, rdx
    mov edi, 1; mov esi, ecx; call cm_mov_imm
    mov edi, 0x1852; call cm_emit16             # adds r2, r2, r1
    mov edi, r15d; call cm_store_r2
    pop rcx; inc rcx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lcmai_rep:
    call cm_expr_a
    call cm_push_r0
    mov edi, r13d; mov esi, 2; call cm_lea_var
    mov edi, 1; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call cm_mov_imm
    xor edi, edi; call cm_pop_reg
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r15d; call cm_store_r2
    lea rdx, [rip + .Lcm_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov edi, 0x3200; or edi, edx; call cm_emit16 # adds r2, #sz
    mov edi, 0x3901; call cm_emit16              # subs r1, #1
    mov edi, CM_NE; call cm_emit_bc_long
    mov edi, eax; mov esi, ebx; xor edx, edx; call cm_patch_branch
.Lcmai_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Binary Operations (Thumb-2: r0 = r0 <op> r1) ---
cm_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    SWITCH_SMALL ebx
    CASE ebx, TOK_PLUS, .Lcmb_add
    CASE ebx, TOK_PLUS_WRAP, .Lcmb_addw
    CASE ebx, TOK_MINUS, .Lcmb_sub
    CASE ebx, TOK_MINUS_WRAP, .Lcmb_subw
    CASE ebx, TOK_STAR, .Lcmb_mul
    CASE ebx, TOK_STAR_WRAP, .Lcmb_mulw
    CASE ebx, TOK_SLASH, .Lcmb_div
    CASE ebx, TOK_PERCENT, .Lcmb_rem
    CASE ebx, TOK_AMP, .Lcmb_and
    CASE ebx, TOK_PIPE, .Lcmb_or
    CASE ebx, TOK_CARET, .Lcmb_xor
    CASE ebx, TOK_SHL, .Lcmb_shl
    CASE ebx, TOK_SHR, .Lcmb_shr
    CASE ebx, TOK_EQ, .Lcmb_eq
    CASE ebx, TOK_NEQ, .Lcmb_neq
    CASE ebx, TOK_LT, .Lcmb_lt
    CASE ebx, TOK_LE, .Lcmb_le
    CASE ebx, TOK_GT, .Lcmb_gt
    CASE ebx, TOK_GE, .Lcmb_ge
    SWITCH_END
    jmp .Lcmb_ret

.Lcmb_addw:
    mov edi, 0x1840; call cm_emit16             # adds r0, r0, r1
    mov edi, r12d; call cm_emit_wrap; jmp .Lcmb_ret
.Lcmb_subw:
    mov edi, 0x1A40; call cm_emit16             # subs r0, r0, r1
    mov edi, r12d; call cm_emit_wrap; jmp .Lcmb_ret
.Lcmb_mulw:
    mov edi, 0x4348; call cm_emit16             # muls r0, r1, r0
    mov edi, r12d; call cm_emit_wrap; jmp .Lcmb_ret

.Lcmb_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lcmb_addw
    mov edi, 0x1840; call cm_emit16             # adds r0, r0, r1
    cmp r12d, TY_I32; je 1f
    cmp r12d, TY_I64; jne 2f
1:  mov edi, CM_VS; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
2:  cmp r12d, TY_U32; je 3f
    cmp r12d, TY_U64; jne 4f
3:  mov edi, CM_HS; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
4:  mov edi, r12d; call cm_emit_narrow_ovf; jmp .Lcmb_ret
.Lcmb_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lcmb_subw
    mov edi, 0x1A40; call cm_emit16             # subs r0, r0, r1
    cmp r12d, TY_I32; je 1f
    cmp r12d, TY_I64; jne 2f
1:  mov edi, CM_VS; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
2:  cmp r12d, TY_U32; je 3f
    cmp r12d, TY_U64; jne 4f
3:  mov edi, CM_LO; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
4:  mov edi, r12d; call cm_emit_narrow_ovf; jmp .Lcmb_ret
.Lcmb_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lcmb_mulw
    cmp r12d, TY_I32; je 1f
    cmp r12d, TY_I64; jne 2f
1:  mov edi, 0xFB80; mov esi, 0x0201; call cm_emit_t2 # smull r0, r2, r0, r1
    mov edi, 0x17C3; call cm_emit16             # asrs r3, r0, #31
    mov edi, 0x429A; call cm_emit16             # cmp r2, r3
    mov edi, CM_NE; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
2:  cmp r12d, TY_U32; je 3f
    cmp r12d, TY_U64; jne 4f
3:  mov edi, 0xFBA0; mov esi, 0x0201; call cm_emit_t2 # umull r0, r2, r0, r1
    mov edi, 0x2A00; call cm_emit16             # cmp r2, #0
    mov edi, CM_NE; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcmb_ret
4:  mov edi, 0x4348; call cm_emit16             # muls r0, r1, r0
    mov edi, r12d; call cm_emit_narrow_ovf; jmp .Lcmb_ret
.Lcmb_div:
    mov edi, 0x2900; call cm_emit16             # cmp r1, #0
    mov edi, CM_EQ; mov esi, TRAP_DIV0; call cm_emit_bc_trap
    mov edi, r12d; call cm_is_unsigned; test eax, eax; jnz 1f
    mov edi, r12d; call cm_emit_sdiv_ovf
    mov edi, 0xFB90; mov esi, 0xF0F1; call cm_emit_t2 # sdiv r0, r0, r1
    jmp .Lcmb_ret
1:  mov edi, 0xFBB0; mov esi, 0xF0F1; call cm_emit_t2 # udiv r0, r0, r1
    jmp .Lcmb_ret
.Lcmb_rem:
    mov edi, 0x2900; call cm_emit16             # cmp r1, #0
    mov edi, CM_EQ; mov esi, TRAP_DIV0; call cm_emit_bc_trap
    mov edi, r12d; call cm_is_unsigned; test eax, eax; jnz 1f
    mov edi, r12d; call cm_emit_sdiv_ovf
    mov edi, 0xFB90; mov esi, 0xF2F1; call cm_emit_t2 # sdiv r2, r0, r1
    jmp 2f
1:  mov edi, 0xFBB0; mov esi, 0xF2F1; call cm_emit_t2 # udiv r2, r0, r1
2:  mov edi, 0x434A; call cm_emit16             # muls r2, r1, r2
    mov edi, 0x1A80; call cm_emit16             # subs r0, r0, r2
    jmp .Lcmb_ret
.Lcmb_and:
    mov edi, 0x4008; call cm_emit16; jmp .Lcmb_ret # ands r0, r1
.Lcmb_or:
    mov edi, 0x4308; call cm_emit16; jmp .Lcmb_ret # orrs r0, r1
.Lcmb_xor:
    mov edi, 0x4048; call cm_emit16; jmp .Lcmb_ret # eors r0, r1
.Lcmb_shl:
    mov edi, r12d; call cm_emit_shift_chk
    mov edi, 0x4088; call cm_emit16             # lsls r0, r1
    mov edi, r12d; call cm_emit_wrap; jmp .Lcmb_ret
.Lcmb_shr:
    mov edi, r12d; call cm_emit_shift_chk
    mov edi, r12d; call cm_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x4108; call cm_emit16; jmp .Lcmb_ret # asrs r0, r1
1:  mov edi, 0x40C8; call cm_emit16; jmp .Lcmb_ret # lsrs r0, r1

.Lcmb_eq:  mov edx, CM_EQ; jmp .Lcmb_cmp
.Lcmb_neq: mov edx, CM_NE; jmp .Lcmb_cmp
.Lcmb_lt:
    mov edi, r12d; call cm_is_unsigned; mov edx, CM_LT; test eax, eax; jz .Lcmb_cmp; mov edx, CM_LO; jmp .Lcmb_cmp
.Lcmb_le:
    mov edi, r12d; call cm_is_unsigned; mov edx, CM_LE; test eax, eax; jz .Lcmb_cmp; mov edx, 9; jmp .Lcmb_cmp # LS=9
.Lcmb_gt:
    mov edi, r12d; call cm_is_unsigned; mov edx, CM_GT; test eax, eax; jz .Lcmb_cmp; mov edx, 8; jmp .Lcmb_cmp # HI=8
.Lcmb_ge:
    mov edi, r12d; call cm_is_unsigned; mov edx, CM_GE; test eax, eax; jz .Lcmb_cmp; mov edx, CM_HS
.Lcmb_cmp:
    # cmp r0, r1; movs r0, #1; b<cond> +2; movs r0, #0
    push rdx
    cmp r12d, TY_STR; je 2f
    mov edi, 0x4288; call cm_emit16             # cmp r0, r1
    jmp 3f
2:  lea rdi, [rip + .Lcm_str_eq]; mov esi, 16; call emit_bytes
3:  mov edi, 0x2001; call cm_emit16             # movs r0, #1 (note: movs clobbers flags! Do branch FIRST!)
    pop rdx
    # Wait: movs clobbers NZCV! Rewind 2 bytes and emit branch BEFORE movs!
    sub qword ptr [rip + g_code_len], 2
    # b<cond> +2 (target = pc+4+2 skips movs r0,#0 and b +0 -> wait:
    #   +0: b<cond> .Ltrue (+2 -> offset +6)
    #   +2: movs r0, #0
    #   +4: b .Lend (+0 -> offset +8)
    #   +6: movs r0, #1
    #   +8: end
    mov edi, edx; shl edi, 8; or edi, 0xD001; call cm_emit16 # b<cond> +2 (to +6)
    mov edi, 0x2000; call cm_emit16             # movs r0, #0
    mov edi, 0xE000; call cm_emit16             # b +0 (to +8)
    mov edi, 0x2001; call cm_emit16             # movs r0, #1
.Lcmb_ret:
    pop r12; pop rbx; ret

# --- Expressions (result in r0) ---
cm_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lcme_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    SWITCH_SMALL eax
    CASE eax, NODE_INT, .Lcme_int
    CASE eax, NODE_BOOL, .Lcme_int
    CASE eax, NODE_STR, .Lcme_str
    CASE eax, NODE_IDENT, .Lcme_ident
    CASE eax, NODE_UNARY, .Lcme_unary
    CASE eax, NODE_BINARY, .Lcme_binary
    CASE eax, NODE_CAST, .Lcme_cast
    CASE eax, NODE_INDEX, .Lcme_index
    CASE eax, NODE_LEN, .Lcme_len
    CASE eax, NODE_CALL, .Lcme_call
    SWITCH_END
    jmp .Lcme_ret

.Lcme_int:
    # Cortex-M keeps every scalar in a single 32-bit register; reject 64-bit
    # constants that would silently truncate or flip sign in 32 bits (issue #753).
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cm_is_unsigned
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    test eax, eax; jnz 1f
    movsxd rdx, ecx
    cmp rcx, rdx; jne .Lcme_int_bad
    jmp 2f
1:  mov edx, ecx
    cmp rcx, rdx; jne .Lcme_int_bad
2:  xor edi, edi; mov esi, ecx; call cm_mov_imm; jmp .Lcme_ret
.Lcme_int_bad:
    mov rdi, r12; call backend_unsupported_expr; jmp .Lcme_ret

.Lcme_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call cm_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call cm_emit_adr; jmp .Lcme_ret

.Lcme_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call cm_load_var; jmp .Lcme_ret

.Lcme_unary:
    call cm_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, 0x4240; call cm_emit16             # rsbs r0, r0, #0
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 3f
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I32; je 4f
    cmp eax, TY_I64; jne 5f
4:  mov edi, CM_VS; mov esi, TRAP_OVERFLOW; call cm_emit_bc_trap; jmp .Lcme_ret
5:  mov edi, eax; call cm_emit_narrow_ovf; jmp .Lcme_ret
3:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call cm_emit_wrap; jmp .Lcme_ret
1:  mov edi, 0x2800; call cm_emit16             # cmp r0, #0
    mov edi, 0xD001; call cm_emit16             # beq +2
    mov edi, 0x2000; call cm_emit16             # movs r0, #0
    mov edi, 0xE000; call cm_emit16             # b +0
    mov edi, 0x2001; call cm_emit16             # movs r0, #1
    jmp .Lcme_ret
2:  mov edi, 0x43C0; call cm_emit16             # mvns r0, r0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call cm_emit_wrap; jmp .Lcme_ret

.Lcme_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lcme_and
    cmp ebx, TOK_OR;  je .Lcme_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; jne 1f
    cmp ebx, TOK_EQ;  je 1f
    cmp ebx, TOK_NEQ; je 1f
    mov rdi, r12; call backend_unsupported_expr; jmp .Lcme_ret   # no new strings without a heap
1:  call cm_expr_a
    call cm_push_r0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_expr
    mov edi, 0x4601; call cm_emit16             # mov r1, r0
    xor edi, edi; call cm_pop_reg               # r0 = lhs
    mov edi, ebx; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call cm_emit_binop
    jmp .Lcme_ret

.Lcme_and:
    call cm_expr_a
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_EQ; call cm_emit_bc_long; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_expr
    mov edi, 0x2800; call cm_emit16
    mov edi, 0xD001; call cm_emit16
    mov edi, 0x2001; call cm_emit16
    mov edi, 0xE000; call cm_emit16
    mov edi, 0x2000; call cm_emit16
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    jmp .Lcme_ret

.Lcme_or:
    call cm_expr_a
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cm_emit_expr
    mov edi, 0x2800; call cm_emit16
    mov edi, 0xD001; call cm_emit16
    mov edi, 0x2001; call cm_emit16
    mov edi, 0xE000; call cm_emit16
    mov edi, 0x2000; call cm_emit16
    call cm_emit_b_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, 0x2001; call cm_emit16
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    jmp .Lcme_ret

.Lcme_cast:
    call cm_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call cm_emit_wrap; jmp .Lcme_ret

.Lcme_index:
    call cm_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call cm_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call cm_load_r2; jmp .Lcme_ret

.Lcme_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al; cmp ecx, TY_STR; je 2f
    cmp ecx, TY_ARRAY_BASE; jb 1f
    xor edi, edi; mov esi, eax; shr esi, 16; call cm_mov_imm; jmp .Lcme_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, 2; call cm_load_var
    call cm_str_len
    mov edi, 0x4608; call cm_emit16; jmp .Lcme_ret  # mov r0, r1
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; xor esi, esi; call cm_load_var; jmp .Lcme_ret

.Lcme_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_PRINT, .Lcmc_print
    CASE ebx, BUILTIN_PRINTLN, .Lcmc_println
    CASE ebx, BUILTIN_PANIC, .Lcmc_panic
    CASE ebx, BUILTIN_ASSERT, .Lcmc_assert
    CASE ebx, BUILTIN_MEM_READ, .Lcmc_unsup_expr
    CASE ebx, BUILTIN_MEM_WRITE, .Lcmc_unsup_expr
    CASE ebx, BUILTIN_MEM_READ8, .Lcmc_mread8
    CASE ebx, BUILTIN_MEM_READ16, .Lcmc_mread16
    CASE ebx, BUILTIN_MEM_READ32, .Lcmc_mread32
    CASE ebx, BUILTIN_MEM_WRITE8, .Lcmc_mwrite8
    CASE ebx, BUILTIN_MEM_WRITE16, .Lcmc_mwrite16
    CASE ebx, BUILTIN_MEM_WRITE32, .Lcmc_mwrite32
    CASE ebx, BUILTIN_ADDR_OF, .Lcmc_addr_of
    CASE ebx, BUILTIN_ASM, .Lcmc_asm
    SWITCH_END
    cmp ebx, BUILTIN_BASE;           jae .Lcmc_unsup

    # User function call (args 0..3 -> r0..r3)
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
.Lcmc_arg_loop:
    cmp r13, -1; je .Lcmc_pop_args
    xor ecx, ecx
    cmp r14, -1; je 2f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
2:  cmp ecx, TY_SLICE_BASE; jb .Lcmc_arg_sc
    cmp ecx, TY_ARRAY_BASE; jae .Lcmc_arg_sc
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call cm_var_type; pop rdi; push rax
    movzx edx, al; cmp edx, TY_ARRAY_BASE; jb 3f
    xor esi, esi; call cm_lea_var; call cm_push_r0
    pop rax; xor edi, edi; mov esi, eax; shr esi, 16; call cm_mov_imm; call cm_push_r0
    add r15d, 2; jmp .Lcmc_arg_next
3:  push rdi; xor esi, esi; call cm_load_var; call cm_push_r0
    pop rdi; pop rax; inc edi; xor esi, esi; call cm_load_var; call cm_push_r0
    add r15d, 2; jmp .Lcmc_arg_next
.Lcmc_arg_sc:
    mov rdi, r13; call cm_emit_expr; call cm_push_r0
    inc r15d
.Lcmc_arg_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcmc_arg_loop
.Lcmc_pop_args:
    mov r13d, r15d
4:  test r13d, r13d; jz 5f
    dec r13d; mov edi, r13d; call cm_pop_reg; jmp 4b
5:  mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xF000; mov esi, 0xD000; call cm_emit_t2 # bl fn
    mov edi, r14d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    jmp .Lcme_ret

.Lcmc_print:
    xor r14d, r14d; jmp 1f
.Lcmc_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cm_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je 2f
    cmp eax, TY_BOOL; je 3f
    cmp eax, TY_U32;  je 4f
    cmp eax, TY_U64;  je 4f
    mov edi, HELPER_PRINT_I64; call cm_emit_bl_helper; jmp 5f
2:  mov edi, HELPER_PRINT_STR; call cm_emit_bl_helper; jmp 5f
3:  mov edi, HELPER_PRINT_BOOL; call cm_emit_bl_helper; jmp 5f
4:  mov edi, HELPER_PRINT_U64; call cm_emit_bl_helper
5:  test r14d, r14d; jz .Lcme_ret
    mov edi, HELPER_PRINT_NL; call cm_emit_bl_helper; jmp .Lcme_ret

.Lcmc_panic:
    call cm_expr_a
    mov edi, HELPER_PANIC; call cm_emit_bl_helper; jmp .Lcme_ret

.Lcmc_assert:
    call cm_expr_a
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    lea rdi, [rip + .Lcm_s_assert]; mov esi, 16; call cm_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call cm_emit_adr
    mov edi, HELPER_PANIC; call cm_emit_bl_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    jmp .Lcme_ret

.Lcmc_mread8:
    call cm_expr_a
    mov edi, 0x7800; call cm_emit16; jmp .Lcme_ret # ldrb r0, [r0, #0]
.Lcmc_mread16:
    call cm_expr_a
    mov edi, 0x8800; call cm_emit16; jmp .Lcme_ret # ldrh r0, [r0, #0]
.Lcmc_mread32:
    call cm_expr_a
    mov edi, 0x6800; call cm_emit16; jmp .Lcme_ret # ldr r0, [r0, #0]
.Lcmc_mwrite8:
    mov r14d, 0x7010; jmp 1f                    # strb r0, [r2, #0]
.Lcmc_mwrite16:
    mov r14d, 0x8010; jmp 1f                    # strh r0, [r2, #0]
.Lcmc_mwrite32:
    mov r14d, 0x6010                            # str r0, [r2, #0]
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cm_emit_expr; call cm_push_r0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cm_emit_expr
    mov edi, 2; call cm_pop_reg
    mov edi, r14d; call cm_emit16; jmp .Lcme_ret

.Lcmc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IDENT; je 1f
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX; je 2f
    mov rdi, r12; call backend_unsupported_expr; jmp .Lcme_ret   # no structs on this target
2:  mov r12, r13
    call cm_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call cm_emit_elem_addr
    mov edi, 0x4610; call cm_emit16; jmp .Lcme_ret  # mov r0, r2
1:
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; xor esi, esi; call cm_lea_var; jmp .Lcme_ret

.Lcmc_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Lcma_loop:
    cmp rbx, r15; jae .Lcme_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lcma_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Lcma_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]; mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_cm_tab]
8:  mov rdx, qword ptr [r13]; test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr; test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov eax, dword ptr [r13 + 8]
    mov ecx, dword ptr [r13 + 12]
    test ecx, ecx; jnz 11f
    mov edi, eax; call cm_emit16; jmp .Lcma_loop
11: mov edi, eax; mov esi, ecx; call cm_emit_t2; jmp .Lcma_loop
9:  add rsp, 16
    mov edi, TEXT_ERR_ASM_CORTEX_M; call text_err
    inc qword ptr [rip + g_err_count]; jmp .Lcme_ret

.Lcmc_unsup_expr:
    mov rdi, r12; call backend_unsupported_expr; jmp .Lcme_ret

.Lcmc_unsup:
    mov edi, STDERR_FD; lea rsi, [rip + .Lcm_unsup]; call write_cstr
    inc qword ptr [rip + g_err_count]

.Lcme_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- ARM Cortex-M Runtime Helpers (UART0 MMIO at 0x4000C000) ---
cm_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies: PANIC, TRAP, BOOL use PRINT_STR
    bt rbx, HELPER_PANIC;      jc 1f
    bt rbx, HELPER_TRAP;       jc 1f
    bt rbx, HELPER_PRINT_BOOL; jnc 2f
1:  bts rbx, HELPER_PRINT_STR
2:  mov qword ptr [rip + g_used_helpers], rbx

    # HELPER_PRINT_STR(r0=cstr): writes NUL-terminated string to UART0 (0x4000C000)
    bt rbx, HELPER_PRINT_STR; jnc .Lcmh_nl
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 3; mov esi, CM_UART0_LO; call cm_movw
    mov edi, 3; mov esi, CM_UART0_HI; call cm_movt
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x7801; call cm_emit16             # ldrb r1, [r0, #0]
    mov edi, 0x2900; call cm_emit16             # cmp r1, #0
    mov edi, CM_EQ; call cm_emit_bc_long; mov r14, rax
    mov edi, 0x6019; call cm_emit16             # str r1, [r3, #0]
    mov edi, 0x3001; call cm_emit16             # adds r0, #1
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, 0x4770; call cm_emit16             # bx lr

    # HELPER_PRINT_NL(): writes '\n' to UART0
.Lcmh_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lcmh_i32
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 3; mov esi, CM_UART0_LO; call cm_movw
    mov edi, 3; mov esi, CM_UART0_HI; call cm_movt
    mov edi, 0x210A; call cm_emit16             # movs r1, #10
    mov edi, 0x6019; call cm_emit16             # str r1, [r3, #0]
    mov edi, 0x4770; call cm_emit16

    # HELPER_PRINT_I64(r0=signed32)
.Lcmh_i32:
    bt rbx, HELPER_PRINT_I64; jnc .Lcmh_u32
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0xB570; call cm_emit16             # push {r4, r5, r6, lr}
    mov edi, 0xB088; call cm_emit16             # sub sp, #32
    mov edi, 0x466C; call cm_emit16             # mov r4, sp
    mov edi, 0x3420; call cm_emit16             # adds r4, #32 (cursor = sp+32)
    mov edi, 0x2500; call cm_emit16             # movs r5, #0 (neg = 0)
    mov edi, 0x260A; call cm_emit16             # movs r6, #10
    mov edi, 0x2800; call cm_emit16             # cmp r0, #0
    mov edi, CM_GE; call cm_emit_bc_long; mov r14, rax
    mov edi, 0x2501; call cm_emit16             # movs r5, #1
    mov edi, 0x4240; call cm_emit16             # rsbs r0, r0, #0
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xFBB0; mov esi, 0xF1F6; call cm_emit_t2 # udiv r1, r0, r6
    mov edi, 0x460A; call cm_emit16             # mov r2, r1
    mov edi, 0x4372; call cm_emit16             # muls r2, r6, r2
    mov edi, 0x1A82; call cm_emit16             # subs r2, r0, r2 (rem)
    mov edi, 0x3230; call cm_emit16             # adds r2, #48 ('0')
    mov edi, 0x3C01; call cm_emit16             # subs r4, #1
    mov edi, 0x7022; call cm_emit16             # strb r2, [r4, #0]
    mov edi, 0x4608; call cm_emit16             # mov r0, r1
    mov edi, 0x2800; call cm_emit16             # cmp r0, #0
    mov edi, CM_NE; call cm_emit_bc_long
    mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov edi, 0x2D00; call cm_emit16             # cmp r5, #0
    mov edi, CM_EQ; call cm_emit_bc_long; mov r14, rax
    mov edi, 0x222D; call cm_emit16             # movs r2, #45 ('-')
    mov edi, 0x3C01; call cm_emit16             # subs r4, #1
    mov edi, 0x7022; call cm_emit16             # strb r2, [r4, #0]
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    # Emit bytes [r4 .. sp+32) to UART0
    mov edi, 3; mov esi, CM_UART0_LO; call cm_movw
    mov edi, 3; mov esi, CM_UART0_HI; call cm_movt
    mov edi, 0x466D; call cm_emit16             # mov r5, sp
    mov edi, 0x3520; call cm_emit16             # adds r5, #32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x42AC; call cm_emit16             # cmp r4, r5
    mov edi, CM_HS; call cm_emit_bc_long; mov r14, rax
    mov edi, 0x7821; call cm_emit16             # ldrb r1, [r4, #0]
    mov edi, 0x6019; call cm_emit16             # str r1, [r3, #0]
    mov edi, 0x3401; call cm_emit16             # adds r4, #1
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, 0xB008; call cm_emit16             # add sp, #32
    mov edi, 0xBD70; call cm_emit16             # pop {r4, r5, r6, pc}

    # HELPER_PRINT_U64(r0=unsigned32)
.Lcmh_u32:
    bt rbx, HELPER_PRINT_U64; jnc .Lcmh_bool
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0xB570; call cm_emit16
    mov edi, 0xB088; call cm_emit16
    mov edi, 0x466C; call cm_emit16
    mov edi, 0x3420; call cm_emit16
    mov edi, 0x260A; call cm_emit16
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xFBB0; mov esi, 0xF1F6; call cm_emit_t2
    mov edi, 0x460A; call cm_emit16
    mov edi, 0x4372; call cm_emit16
    mov edi, 0x1A82; call cm_emit16
    mov edi, 0x3230; call cm_emit16
    mov edi, 0x3C01; call cm_emit16
    mov edi, 0x7022; call cm_emit16
    mov edi, 0x4608; call cm_emit16
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_NE; call cm_emit_bc_long
    mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov edi, 3; mov esi, CM_UART0_LO; call cm_movw
    mov edi, 3; mov esi, CM_UART0_HI; call cm_movt
    mov edi, 0x466D; call cm_emit16
    mov edi, 0x3520; call cm_emit16
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x42AC; call cm_emit16
    mov edi, CM_HS; call cm_emit_bc_long; mov r14, rax
    mov edi, 0x7821; call cm_emit16
    mov edi, 0x6019; call cm_emit16
    mov edi, 0x3401; call cm_emit16
    call cm_emit_b_ph; mov edi, eax; mov esi, r13d; xor edx, edx; call cm_patch_branch
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, 0xB008; call cm_emit16
    mov edi, 0xBD70; call cm_emit16

    # HELPER_PRINT_BOOL(r0=b)
.Lcmh_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lcmh_panic
    lea rdi, [rip + .Lcm_s_true];  mov esi, 4; call cm_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lcm_s_false]; mov esi, 5; call cm_add_rodata; mov r15d, eax
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0xB580; call cm_emit16
    mov edi, 0x2800; call cm_emit16
    mov edi, CM_EQ; call cm_emit_bc_long; mov r13, rax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call cm_emit_adr
    call cm_emit_b_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r15d; call cm_emit_adr
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, HELPER_PRINT_STR; call cm_emit_bl_helper
    mov edi, 0xBD80; call cm_emit16

    # HELPER_PANIC(r0=msg): prints "error: panic: <msg>\n" over UART0 and halts
.Lcmh_panic:
    bt rbx, HELPER_PANIC; jnc .Lcmh_trap
    lea rdi, [rip + .Lcm_s_panic]; mov esi, 14; call cm_add_rodata; mov r14d, eax
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x4604; call cm_emit16             # mov r4, r0
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call cm_emit_adr
    mov edi, HELPER_PRINT_STR; call cm_emit_bl_helper
    mov edi, 0x4620; call cm_emit16             # mov r0, r4
    mov edi, HELPER_PRINT_STR; call cm_emit_bl_helper
    mov edi, 0xBF30; call cm_emit16             # wfi
    mov edi, 0xE7FD; call cm_emit16             # b -4

    # HELPER_TRAP(r0=trap_kind): prints specific trap message over UART0 and halts (#762)
.Lcmh_trap:
    bt rbx, HELPER_TRAP; jnc .Lcmh_done
    lea rdi, [rip + .Lcm_t_ovf];   mov esi, 24; call cm_add_rodata; push rax
    lea rdi, [rip + .Lcm_t_idx];   mov esi, 27; call cm_add_rodata; push rax
    lea rdi, [rip + .Lcm_t_div];   mov esi, 24; call cm_add_rodata; push rax
    lea rdi, [rip + .Lcm_t_shf];   mov esi, 33; call cm_add_rodata; push rax
    lea rdi, [rip + .Lcm_t_msg];   mov esi, 20; call cm_add_rodata; mov r14d, eax
    call cm_align4
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 0x4604; call cm_emit16             # mov r4, r0 (trap_kind)
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call cm_emit_adr
    # Check TRAP_SHIFT (4)
    pop r15
    mov edi, 0x2C04; call cm_emit16             # cmp r4, #4
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r15d; call cm_emit_adr
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    # Check TRAP_DIV0 (3)
    pop r15
    mov edi, 0x2C03; call cm_emit16             # cmp r4, #3
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r15d; call cm_emit_adr
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    # Check TRAP_INDEX (2)
    pop r15
    mov edi, 0x2C02; call cm_emit16             # cmp r4, #2
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r15d; call cm_emit_adr
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    # Check TRAP_OVERFLOW (1)
    pop r15
    mov edi, 0x2C01; call cm_emit16             # cmp r4, #1
    mov edi, CM_NE; call cm_emit_bc_long; mov r13, rax
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r15d; call cm_emit_adr
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; xor edx, edx; call cm_patch_branch
    mov edi, HELPER_PRINT_STR; call cm_emit_bl_helper
    mov edi, 0xBF30; call cm_emit16
    mov edi, 0xE7FD; call cm_emit16

.Lcmh_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lcm_size_log: .byte 0, 2, 0, 2, 2, 0, 1, 2, 0, 1, 2, 2, 2, 2
.Lcm_ty_size:  .byte 0, 4, 1, 4, 4, 1, 2, 4, 1, 2, 4, 4, 4, 4
.Lcm_main:     .asciz "main"
.Lcm_no_main:  .asciz "error: no 'main' function found in program\n"
.Lcm_s_true:   .ascii "true"
.Lcm_s_false:  .ascii "false"
.Lcm_s_panic:  .ascii "error: panic: "
.Lcm_s_assert: .ascii "assertion failed"
.Lcm_t_ovf:    .ascii "error: integer overflow\n"
.Lcm_t_idx:    .ascii "error: index out of bounds\n"
.Lcm_t_div:    .ascii "error: division by zero\n"
.Lcm_t_shf:    .ascii "error: shift amount out of range\n"
.Lcm_t_msg:    .ascii "error: runtime trap\n"
.Lcm_unsup:    .asciz "error[E0501]: builtin or feature not yet supported on --target arm-cortex-m\n"

.Lasm_cm_nop:   .asciz "nop"
.Lasm_cm_yield: .asciz "yield"
.Lasm_cm_wfe:   .asciz "wfe"
.Lasm_cm_wfi:   .asciz "wfi"
.Lasm_cm_sev:   .asciz "sev"
.Lasm_cm_cpsid: .asciz "cpsid i"
.Lasm_cm_cpsie: .asciz "cpsie i"
.Lasm_cm_bkpt:  .asciz "bkpt"
.Lasm_cm_dsb:   .asciz "dsb"
.Lasm_cm_dmb:   .asciz "dmb"
.Lasm_cm_isb:   .asciz "isb"

SEC_RELRO
.p2align 3
.Lasm_cm_tab:
    .quad .Lasm_cm_nop;   .long 0xBF00, 0
    .quad .Lasm_cm_yield; .long 0xBF10, 0
    .quad .Lasm_cm_wfe;   .long 0xBF20, 0
    .quad .Lasm_cm_wfi;   .long 0xBF30, 0
    .quad .Lasm_cm_sev;   .long 0xBF40, 0
    .quad .Lasm_cm_cpsid; .long 0xB672, 0
    .quad .Lasm_cm_cpsie; .long 0xB662, 0
    .quad .Lasm_cm_bkpt;  .long 0xBE00, 0
    .quad .Lasm_cm_dsb;   .long 0xF3BF, 0x8F4F
    .quad .Lasm_cm_dmb;   .long 0xF3BF, 0x8F5F
    .quad .Lasm_cm_isb;   .long 0xF3BF, 0x8F6F
    .quad 0;              .long 0, 0

.Lcm_str_eq:                                    # compares the texts at r0 and r1 like cmp does
    .short 0x7802, 0x780B                       # 1: ldrb r2, [r0]; ldrb r3, [r1]
    .short 0x3001, 0x3101                       # adds r0, #1; adds r1, #1
    .short 0x429A, 0xD101                       # cmp r2, r3; bne 2f
    .short 0x2A00, 0xD1F7                       # cmp r2, #0; bne 1b; 2:

# Calls with the arguments that occur most often
SEC_TEXT

cm_expr_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp cm_emit_expr
