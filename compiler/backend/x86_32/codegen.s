# compiler/backend/x86_32/codegen.s - Pure x86_64 ASM -> Native 32-bit x86 (i386) Codegen
# Emits direct i386 machine code for:
#   - TARGET_LINUX_X86   (static Linux ELF32, e_machine = 3, int 0x80 syscalls)
#   - TARGET_WINDOWS_X86 (standalone Windows PE32 .exe, 32-bit kernel32.dll IAT, >4KB stack probe)
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ X32_MAX_VARS,   512
.equ X32_MAX_JUMPS,  256
.equ X32_MAX_TRAPS,  2048

SEC_BSS
.p2align 3
x32_var_off:      .space X32_MAX_VARS * 4       # positive byte offset below ebp
x32_frame_sz:     .quad 0
x32_cur_vmeta:    .quad 0
x32_cur_fn_idx:   .quad 0
x32_loop_depth:   .quad 0
x32_brk_cnt:      .quad 0
x32_cnt_cnt:      .quad 0
x32_brk_offs:     .space X32_MAX_JUMPS * 4
x32_brk_depths:   .space X32_MAX_JUMPS * 4
x32_cnt_offs:     .space X32_MAX_JUMPS * 4
x32_cnt_depths:   .space X32_MAX_JUMPS * 4
x32_trap_cnt:     .quad 0
x32_trap_tab:     .space X32_MAX_TRAPS * 16     # { jcc_disp_off(4), trap_code(4), pad(8) }

SEC_TEXT

# --- Low-Level i386 Byte Emitters ---

x32_u8:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rax], dil
    inc rax
    mov qword ptr [rip + g_code_len], rax
    ret

x32_u16:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov word ptr [rcx + rax], di
    add rax, 2
    mov qword ptr [rip + g_code_len], rax
    ret

x32_u32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

x32_add_rodata:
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

# x32_emit_jmp_ph() -> rax (offset of 4-byte disp32 to patch)
x32_emit_jmp_ph:
    mov edi, 0xE9; call x32_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call x32_u32
    pop rax
    ret

# x32_emit_jcc_ph(edi=cc_0F: 0x84=je, 0x85=jne, 0x8C=jl, 0x8D=jge, 0x8E=jle, 0x8F=jg, 0x82=jb, 0x83=jae, 0x80=jo) -> rax (disp32 off)
x32_emit_jcc_ph:
    push rdi
    mov edi, 0x0F; call x32_u8
    pop rdi; call x32_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    xor edi, edi; call x32_u32
    pop rax
    ret

# x32_patch_rel32(edi=disp_off, esi=target_off)
x32_patch_rel32:
    lea eax, [edi + 4]
    sub esi, eax
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], esi
    ret

# x32_emit_call_helper(edi=helper_id)
x32_emit_call_helper:
    push rbx
    mov ebx, edi
    cmp ebx, 64; jae 1f
    mov rax, 1; mov ecx, ebx; shl rax, cl
    or qword ptr [rip + g_used_helpers], rax
    jmp 2f
1:  mov ecx, ebx; sub ecx, 64; mov rax, 1; shl rax, cl
    or qword ptr [rip + g_used_helpers2], rax
2:  mov edi, 0xE8; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; xor ecx, ecx
    call patch_add
    pop rbx
    ret

# x32_emit_mov_reg_imm32(edi=reg 0..7, esi=imm32)
x32_emit_mov_imm:
    push rsi
    add edi, 0xB8; call x32_u8
    pop rdi; call x32_u32
    ret

# x32_emit_mov_reg_abs(edi=reg 0..7, esi=PATCH_RODATA|PATCH_BSS, edx=target_off)
x32_emit_mov_abs:
    push rsi; push rdx
    add edi, 0xB8; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi; pop rdx; pop rsi
    xor ecx, ecx
    jmp patch_add

# x32_emit_call_iat(edi=WIN_IAT_* slot): emits `call dword ptr [iat_va32]` (FF 15 <abs32>)
x32_emit_call_iat:
    push rdi
    mov edi, 0xFF; call x32_u8
    mov edi, 0x15; call x32_u8
    mov rdi, qword ptr [rip + g_code_len]
    push rdi
    xor edi, edi; call x32_u32
    pop rdi; pop rdx
    mov esi, PATCH_IAT; xor ecx, ecx
    jmp patch_add

# x32_emit_jcc_trap(edi=cc_0F, esi=trap_code)
x32_emit_jcc_trap:
    push rbx
    mov ebx, esi
    call x32_emit_jcc_ph
    mov rcx, qword ptr [rip + x32_trap_cnt]
    cmp rcx, X32_MAX_TRAPS; jae 1f
    lea rdx, [rip + x32_trap_tab]
    shl rcx, 4
    mov dword ptr [rdx + rcx + 0], eax
    mov dword ptr [rdx + rcx + 4], ebx
    inc qword ptr [rip + x32_trap_cnt]
1:  pop rbx
    ret

x32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + x32_trap_cnt]
    test r12, r12; jz .Lx32ft_done
    xor r13d, r13d
.Lx32ft_loop:
    cmp r13, r12; jae .Lx32ft_done
    lea rbx, [rip + x32_trap_tab]
    mov rax, r13; shl rax, 4
    mov edi, dword ptr [rbx + rax + 0]
    mov esi, dword ptr [rbx + rax + 4]
    push rsi
    mov rsi, qword ptr [rip + g_code_len]
    call x32_patch_rel32
    pop rsi
    xor edi, edi; call x32_emit_mov_imm             # mov eax, trap_code
    mov edi, HELPER_TRAP; call x32_emit_call_helper
    inc r13; jmp .Lx32ft_loop
.Lx32ft_done:
    mov qword ptr [rip + x32_trap_cnt], 0
    pop r13; pop r12; pop rbx
    ret

# --- Local Variable Access (below ebp) ---

x32_var_type:
    mov rax, qword ptr [rip + x32_cur_vmeta]
    mov eax, dword ptr [rax + rdi * 4]
    ret

# x32_load_var(edi=var_id) -> eax = [ebp - off]
x32_load_var:
    lea rax, [rip + x32_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_load_var_edx(edi=var_id) -> edx = [ebp - off]
x32_load_var_edx:
    lea rax, [rip + x32_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8B; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; jmp x32_u32

# x32_store_var(edi=var_id) -> [ebp - off] = eax
x32_store_var:
    lea rax, [rip + x32_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x89; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_lea_var(edi=var_id) -> eax = ebp - off
x32_lea_var:
    lea rax, [rip + x32_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8D; call x32_u8
    mov edi, 0x85; call x32_u8
    pop rdi; jmp x32_u32

# x32_lea_var_edx(edi=var_id) -> edx = ebp - off
x32_lea_var_edx:
    lea rax, [rip + x32_var_off]
    mov eax, dword ptr [rax + rdi * 4]
    neg eax
    push rax
    mov edi, 0x8D; call x32_u8
    mov edi, 0x95; call x32_u8
    pop rdi; jmp x32_u32

# x32_load_edx(edi=elem_ty): eax = [edx]
x32_load_edx:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    mov edi, 0x8B; call x32_u8; mov edi, 0x02; jmp x32_u8
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xBE; call x32_u8; mov edi, 0x02; jmp x32_u8
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x02; jmp x32_u8
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xBF; call x32_u8; mov edi, 0x02; jmp x32_u8
4:  mov edi, 0x0F; call x32_u8; mov edi, 0xB7; call x32_u8; mov edi, 0x02; jmp x32_u8

# x32_store_edx(edi=elem_ty): [edx] = eax
x32_store_edx:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    mov edi, 0x89; call x32_u8; mov edi, 0x02; jmp x32_u8
1:  mov edi, 0x88; call x32_u8; mov edi, 0x02; jmp x32_u8
2:  mov edi, 0x66; call x32_u8; mov edi, 0x89; call x32_u8; mov edi, 0x02; jmp x32_u8

x32_is_unsigned:
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    cmp edi, TY_U32; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# x32_emit_wrap(edi=ty): sign/zero-extend narrow type in eax
x32_emit_wrap:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 2f
    cmp edi, TY_BOOL; je 2f
    cmp edi, TY_I16;  je 3f
    cmp edi, TY_U16;  je 4f
    ret
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xBE; call x32_u8; mov edi, 0xC0; jmp x32_u8
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; jmp x32_u8
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xBF; call x32_u8; mov edi, 0xC0; jmp x32_u8
4:  mov edi, 0x0F; call x32_u8; mov edi, 0xB7; call x32_u8; mov edi, 0xC0; jmp x32_u8

# x32_emit_norm_check(edi=ty): wrap & trap if narrow value overflowed
x32_emit_norm_check:
    push rbx; mov ebx, edi
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 2f
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_U8;  je 1f
    cmp ebx, TY_I16; je 1f
    cmp ebx, TY_U16; je 1f
    pop rbx; ret
1:  mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, ebx; call x32_emit_wrap
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x85; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap
    pop rbx; ret
2:  mov edi, ebx; call x32_emit_wrap
    pop rbx; ret

# x32_emit_elem_addr(edi=var_id, esi=arr_or_slice_ty, edx=check_bounds)
# Input: eax = index. Output: edx = &base[index]
x32_emit_elem_addr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .Lx32ea_slice
    # Fixed array: len = r12d >> 16, elem_ty = r12d & 15
    test r13d, r13d; jz 1f
    mov edi, 0x3D; call x32_u8                      # cmp eax, imm32
    mov edi, r12d; shr edi, 16; call x32_u32
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap # jae trap
1:  mov edi, ebx; call x32_lea_var_edx              # edx = base
    jmp .Lx32ea_scale
.Lx32ea_slice:
    test r13d, r13d; jz 1f
    lea edi, [ebx + 1]; call x32_load_var_edx       # edx = len
    mov edi, 0x39; call x32_u8; mov edi, 0xD0; call x32_u8 # cmp eax, edx
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap # jae trap
1:  mov edi, ebx; call x32_load_var_edx             # edx = ptr
.Lx32ea_scale:
    mov eax, r12d; and eax, 15
    lea rcx, [rip + .Lx32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    cmp eax, 1; je 3f
    cmp eax, 2; je 2f
    # shl eax, 2 (C1 E0 02)
    mov edi, 0xC1; call x32_u8; mov edi, 0xE0; call x32_u8; mov edi, 2; call x32_u8
    jmp 3f
2:  # shl eax, 1 (D1 E0)
    mov edi, 0xD1; call x32_u8; mov edi, 0xE0; call x32_u8
3:  # add edx, eax (01 C2)
    mov edi, 0x01; call x32_u8; mov edi, 0xC2; call x32_u8
    pop r13; pop r12; pop rbx
    ret

# x32_emit_init_agg(rdi=init_node, esi=dst_var_id, edx=dst_type)
x32_emit_init_agg:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; mov ebx, esi; mov r13d, edx
    cmp r12, -1; je .Lx32ia_ret
    mov r14, r12; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_KIND]
    cmp eax, NODE_ARRAY_LIT; jne 10f
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT; jnz .Lx32ia_rep
    jmp .Lx32ia_lit
10:
    # Copy from expression returning pointer in eax
    mov rdi, r12; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # mov esi, eax
    mov edi, ebx; call x32_lea_var
    mov edi, 0x89; call x32_u8; mov edi, 0xC7; call x32_u8 # mov edi, eax
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE + 16; jae 1f
    and eax, 15
    lea rcx, [rip + .Lx32_ty_size]
    movzx eax, byte ptr [rcx + rax]
    mov ecx, r13d; shr ecx, 16; imul eax, ecx; jmp 2f
1:  mov edi, r13d; call ty_agg_size
2:  mov edi, 1; mov esi, eax; call x32_emit_mov_imm # mov ecx, bytes
    mov edi, 0xF3; call x32_u8; mov edi, 0xA4; call x32_u8 # rep movsb
    jmp .Lx32ia_ret

.Lx32ia_lit:
    mov r15d, r13d; and r15d, 15                    # elem_ty
    lea rax, [rip + .Lx32_ty_size]
    movzx r13d, byte ptr [rax + r15]                # elem_sz
    mov r14, qword ptr [r14 + NODE_OFF_A]
    xor ecx, ecx
.Lx32ia_lloop:
    cmp r14, -1; je .Lx32ia_ret
    push rcx
    mov rdi, r14; call x32_emit_expr
    mov edi, ebx; call x32_lea_var_edx
    pop rcx
    push rcx
    test ecx, ecx; jz 1f
    mov eax, ecx; imul eax, r13d
    push rax
    mov edi, 0x81; call x32_u8; mov edi, 0xC2; call x32_u8 # add edx, imm32
    pop rdi; call x32_u32
1:  mov edi, r15d; call x32_store_edx
    pop rcx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx; jmp .Lx32ia_lloop

.Lx32ia_rep:
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push fill_val
    mov edi, ebx; call x32_lea_var_edx              # edx = base
    mov edi, 1; mov esi, r13d; shr esi, 16; call x32_emit_mov_imm # ecx = count
    mov edi, 0x58; call x32_u8                      # pop eax = fill_val
    mov r15d, r13d; and r15d, 15
    lea rsi, [rip + .Lx32_ty_size]
    movzx r13d, byte ptr [rsi + r15]                # elem_sz
    mov r14, qword ptr [rip + g_code_len]           # loop_top
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8 # test ecx, ecx
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # je done
    mov edi, r15d; call x32_store_edx               # [edx] = eax
    mov edi, 0x83; call x32_u8; mov edi, 0xC2; call x32_u8; mov edi, r13d; call x32_u8 # add edx, elem_sz
    mov edi, 0x49; call x32_u8                      # dec ecx
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r14d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
.Lx32ia_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# ==============================================================================
# Entry Point: x86_32_codegen() -> 0 ok, -1 err
# ==============================================================================
.global x86_32_codegen
x86_32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + x32_loop_depth], 0
    mov qword ptr [rip + x32_brk_cnt], 0
    mov qword ptr [rip + x32_cnt_cnt], 0
    mov qword ptr [rip + x32_trap_cnt], 0

    lea rdi, [rip + .Lx32_s_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .Lx32_has_main
    mov edi, STDERR_FD; lea rsi, [rip + .Lx32_e_nomain]; call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .Lx32_ret

.Lx32_has_main:
    mov rbx, rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86
    je .Lx32_start_win

    # --- Linux i386 _start ---
    cmp qword ptr [rip + g_os_used], 0; je .Lx32_lin_call
    cmp qword ptr [rip + g_bss_size], 0x60040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60040
1:  # mov eax, BSS+0x60000; mov ecx, [esp]; mov [eax], ecx; lea edx, [esp+4]; mov [eax+4], edx
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs
    mov edi, 0x8B; call x32_u8; mov edi, 0x0C; call x32_u8; mov edi, 0x24; call x32_u8 # mov ecx, [esp]
    mov edi, 0x89; call x32_u8; mov edi, 0x08; call x32_u8 # mov [eax], ecx
    mov edi, 0x8D; call x32_u8; mov edi, 0x54; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8 # lea edx, [esp+4]
    mov edi, 0x89; call x32_u8; mov edi, 0x50; call x32_u8; mov edi, 4; call x32_u8 # mov [eax+4], edx
.Lx32_lin_call:
    mov edi, 0xE8; call x32_u8                      # call main
    mov r12, qword ptr [rip + g_code_len]
    xor edi, edi; call x32_u32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    # xor ebx, ebx; mov eax, 252 (SYS_exit_group); int 0x80
    mov edi, 0x31; call x32_u8; mov edi, 0xDB; call x32_u8
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    jmp .Lx32_fn_emit_all

.Lx32_start_win:
    # --- Windows PE32 _start ---
    cmp qword ptr [rip + g_os_used], 0; je .Lx32_win_call
    cmp qword ptr [rip + g_bss_size], 0x62000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x62000
1:
.Lx32_win_call:
    mov edi, 0xE8; call x32_u8                      # call main
    mov r12, qword ptr [rip + g_code_len]
    xor edi, edi; call x32_u32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    # push 0; call [IAT ExitProcess]
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, WIN_IAT_EXIT_PROCESS; call x32_emit_call_iat

.Lx32_fn_emit_all:
    xor r12d, r12d
.Lx32_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .Lx32_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call x32_emit_fn
1:  inc r12; jmp .Lx32_fn_loop

.Lx32_helpers:
    call x32_emit_runtime_helpers

    # --- Resolve all patches ---
    # Compute base_text_va (r14), bss_base_va (r15), idata_base_va (rbx)
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86
    je .Lx32_p_win_bases

    # Linux ELF32: vaddr_base = 0x08048000, hdr = 84 or 116
    mov r8d, 84
    cmp qword ptr [rip + g_bss_size], 0; je 1f
    mov r8d, 116
1:  lea r14d, [r8d + 0x08048000]                    # text_va
    mov rax, qword ptr [rip + g_code_len]
    add rax, qword ptr [rip + g_rodata_len]
    add rax, r8
    add rax, 0xFFF; and rax, -0x1000
    lea r15d, [eax + 0x08048000]                    # bss_va
    xor ebx, ebx
    jmp .Lx32_p_start

.Lx32_p_win_bases:
    mov r14d, 0x00401000                            # text_va = ImageBase(0x400000) + 0x1000
    mov rax, qword ptr [rip + g_code_len]
    add rax, qword ptr [rip + g_rodata_len]
    test rax, rax; jnz 1f; mov eax, 1
1:  add rax, 0xFFF; and rax, -0x1000
    lea r8d, [eax + 0x1000]                         # data_rva
    lea r15d, [r8d + 0x00400000]                    # bss_va
    mov rcx, qword ptr [rip + g_bss_size]
    add rcx, 64 + 0xFFF; and rcx, -0x1000
    cmp rcx, 0x1000; jae 2f; mov ecx, 0x1000
2:  lea ebx, [r8d + ecx + 0x00400000]               # idata_va

.Lx32_p_start:
    xor r12d, r12d
.Lx32_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .Lx32_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lx32p_fn
    cmp eax, PATCH_HELPER;  je .Lx32p_helper
    cmp eax, PATCH_RODATA;  je .Lx32p_rodata
    cmp eax, PATCH_BSS;     je .Lx32p_bss
    cmp eax, PATCH_IAT;     je .Lx32p_iat
    jmp .Lx32p_next

.Lx32p_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    # If preceded by 0xB8 (mov eax, fn_ptr), patch absolute VA; else rel32
    mov r8, qword ptr [rip + g_code_buf]
    cmp byte ptr [r8 + rcx - 1], 0xB8; je 1f
    mov edi, ecx; call x32_patch_rel32; jmp .Lx32p_next
1:  add esi, r14d
    mov dword ptr [r8 + rcx], esi; jmp .Lx32p_next

.Lx32p_helper:
    lea rax, [rip + g_helper_offs]
    mov esi, dword ptr [rax + rdx * 8]
    mov edi, ecx; call x32_patch_rel32; jmp .Lx32p_next

.Lx32p_rodata:
    mov rax, qword ptr [rip + g_code_len]
    add eax, r14d
    add eax, edx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rcx], eax; jmp .Lx32p_next

.Lx32p_bss:
    lea eax, [r15d + edx]
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rcx], eax; jmp .Lx32p_next

.Lx32p_iat:
    lea eax, [ebx + edx * 4]
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rcx], eax

.Lx32p_next:
    inc r12; jmp .Lx32_ploop

.Lx32_pdone:
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .Lx32_ret
    mov rax, -1
.Lx32_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Function Emitter ---

x32_emit_epilogue:
    mov edi, 0xC9; call x32_u8                      # leave
    mov edi, 0xC3; jmp x32_u8                       # ret

x32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + x32_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + x32_cur_vmeta], rdx

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out locals below ebp (4-byte scalar slots; i386 element widths for arrays)
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + x32_var_off]
    mov rsi, qword ptr [rip + x32_cur_vmeta]
.Lx32f_layout:
    cmp r8d, r13d; jae .Lx32f_ldone
    cmp r8d, X32_MAX_VARS; jae .Lx32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lx32f_lscalar
    cmp edx, TY_SLICE_BASE; jb .Lx32f_lagg
    cmp edx, TY_ARRAY_BASE; jb .Lx32f_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lx32f_lagg
    and edx, 15
    lea rdi, [rip + .Lx32_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lx32f_lnext
.Lx32f_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .Lx32f_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lx32f_lnext
.Lx32f_lscalar:
    add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lx32f_lnext:
    inc r8d; jmp .Lx32f_layout

.Lx32f_ldone:
    add r9d, 15; and r9d, -16
    mov qword ptr [rip + x32_frame_sz], r9

    # Prologue: push ebp; mov ebp, esp
    mov edi, 0x55; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xE5; call x32_u8
    test r9d, r9d; jz .Lx32f_params
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; jne 1f
    cmp r9d, 4096; jb 1f
    # Windows x86 stack guard probe (4 KiB steps)
    xor edi, edi; mov esi, r9d; call x32_emit_mov_imm # mov eax, frame
    mov edi, 0x3D; call x32_u8; mov edi, 4096; call x32_u32       # cmp eax, 4096
    mov edi, 0x76; call x32_u8; mov edi, 16;   call x32_u8        # jbe +16
    mov edi, 0x81; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, 4096; call x32_u32
    mov edi, 0x85; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x24; call x32_u8
    mov edi, 0x2D; call x32_u8; mov edi, 4096; call x32_u32
    mov edi, 0xEB; call x32_u8; mov edi, 0xE9; call x32_u8        # jmp -23
    mov edi, 0x29; call x32_u8; mov edi, 0xC4; call x32_u8        # sub esp, eax
    mov edi, 0x85; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x24; call x32_u8
    jmp .Lx32f_params
1:  mov edi, 0x81; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, r9d; call x32_u32

.Lx32f_params:
    # Copy cdecl args from [ebp + 8 + slot*4] into local variable slots
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lx32f_ploop
    # sret ptr at [ebp + 8] -> var 0
    mov edi, 0x8B; call x32_u8; mov edi, 0x85; call x32_u8; mov edi, 8; call x32_u32
    xor edi, edi; call x32_store_var
    mov ebx, 1
.Lx32f_ploop:
    cmp r14, -1; je .Lx32f_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    lea r15d, [ebx * 4 + 8]
    mov edi, 0x8B; call x32_u8; mov edi, 0x85; call x32_u8; mov edi, r15d; call x32_u32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call x32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0x8B; call x32_u8; mov edi, 0x85; call x32_u8; mov edi, r15d; call x32_u32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; call x32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lx32f_ploop

.Lx32f_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call x32_emit_block
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    call x32_emit_epilogue
    call x32_flush_traps

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Statements ---

x32_emit_block:
    cmp rdi, -1; je 1f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp x32_emit_stmts
1:  ret

x32_emit_stmts:
    push rbx; mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call x32_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx; ret

x32_emit_stmt:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lx32s_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;          je .Lx32s_let
    cmp eax, NODE_ASSIGN;       je .Lx32s_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lx32s_idx_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lx32s_field_assign
    cmp eax, NODE_IF;           je .Lx32s_if
    cmp eax, NODE_WHILE;        je .Lx32s_while
    cmp eax, NODE_FOR;          je .Lx32s_for
    cmp eax, NODE_FOR_RANGE;    je .Lx32s_for_range
    cmp eax, NODE_FOR_EACH;     je .Lx32s_for_each
    cmp eax, NODE_SWITCH;       je .Lx32s_switch
    cmp eax, NODE_BREAK;        je .Lx32s_break
    cmp eax, NODE_CONTINUE;     je .Lx32s_continue
    cmp eax, NODE_RETURN;       je .Lx32s_return
    cmp eax, NODE_EXPR_STMT;    je .Lx32s_expr
    cmp eax, NODE_BLOCK;        je .Lx32s_block
    jmp .Lx32s_ret

.Lx32s_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call x32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .Lx32s_let_sc
    cmp ecx, TY_SLICE_BASE; jb .Lx32s_let_agg
    cmp ecx, TY_ARRAY_BASE; jb .Lx32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lx32s_let_agg
.Lx32s_let_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call x32_emit_init_agg; jmp .Lx32s_ret
.Lx32s_let_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, ebx; call x32_store_var; jmp .Lx32s_ret

.Lx32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call x32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .Lx32s_as_sc
    cmp ecx, TY_SLICE_BASE; jb .Lx32s_as_agg
    cmp ecx, TY_ARRAY_BASE; jb .Lx32s_as_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lx32s_as_agg
.Lx32s_as_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call x32_emit_init_agg; jmp .Lx32s_ret
.Lx32s_as_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, ebx; call x32_store_var; jmp .Lx32s_ret

.Lx32s_idx_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call x32_emit_elem_addr                         # edx = &arr[idx]
    mov edi, 0x52; call x32_u8                      # push edx
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8                      # pop edx
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, 0x50; call x32_u8                      # push rhs
    mov edi, 0x52; call x32_u8                      # push ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_edx # eax = cur
    mov edi, 0x5A; call x32_u8                      # pop ptr
    mov edi, 0x59; call x32_u8                      # pop ecx = rhs
    mov edi, 0x52; call x32_u8                      # push ptr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_store_edx
    jmp .Lx32s_ret

.Lx32s_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    test ecx, ecx; jz 1f
    push rcx
    mov edi, 0x05; call x32_u8                      # add eax, imm32
    pop rdi; call x32_u32
1:  mov edi, 0x50; call x32_u8                      # push ptr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 2f
    mov edi, 0x50; call x32_u8
    mov edi, 0x52; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_edx
    mov edi, 0x5A; call x32_u8
    mov edi, 0x59; call x32_u8
    mov edi, 0x52; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop
    mov edi, 0x5A; call x32_u8
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 3f; mov edi, TY_I32
3:  call x32_store_edx; jmp .Lx32s_ret

.Lx32s_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8 # test eax, eax
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax # je else
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    call x32_emit_jmp_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32s_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32s_ret

.Lx32s_while:
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_block
    mov rdi, r13; call x32_patch_continues
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r13d; call x32_patch_rel32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_stmt
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_stmt
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r13d; call x32_patch_rel32
    mov r15, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
2:  mov rdi, r15; call x32_patch_breaks
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_store_var
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_load_var_edx
    mov edi, 0x39; call x32_u8; mov edi, 0xD0; call x32_u8 # cmp eax, edx
    mov edi, 0x8D                                   # jge (exclusive ..)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, 0x8F                                   # jg  (inclusive ..=)
1:  call x32_emit_jcc_ph; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, 0x40; call x32_u8                      # inc eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r13d; call x32_patch_rel32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call x32_var_type; mov r15d, eax
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_store_var
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_load_var
    movzx ecx, r15b
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, 2; mov esi, r15d; shr esi, 16; call x32_emit_mov_imm # mov edx, N
    jmp 2f
1:  lea edi, [ebx + 1]; call x32_load_var_edx
2:  mov edi, 0x39; call x32_u8; mov edi, 0xD0; call x32_u8 # cmp eax, edx
    mov edi, 0x83; call x32_emit_jcc_ph; mov r14, rax # jae exit
    mov edi, ebx; mov esi, r15d; xor edx, edx; call x32_emit_elem_addr
    mov edi, r15d; and edi, 15; call x32_load_edx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax; mov edi, eax; call x32_load_var
    mov edi, 0x40; call x32_u8
    pop rdi; call x32_store_var
    call x32_emit_jmp_ph
    mov edi, eax; mov esi, r13d; call x32_patch_rel32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push scrutinee
    sub rsp, 512
    xor ebx, ebx
    mov r13, qword ptr [r12 + NODE_OFF_B]
1:  cmp r13, -1; je 4f
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_EXTRA], 0; jne 2f
    mov edi, 0x8B; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x24; call x32_u8 # mov eax, [esp]
    mov edi, 0x3D; call x32_u8; mov edi, dword ptr [r14 + NODE_OFF_A]; call x32_u32 # cmp eax, imm32
    mov edi, 0x85; call x32_emit_jcc_ph; push rax   # jne next_arm
    mov rdi, qword ptr [r14 + NODE_OFF_B]; call x32_emit_block
    call x32_emit_jmp_ph
    cmp ebx, 64; jae 10f
    mov qword ptr [rsp + 8 + rbx * 8], rax; inc ebx
10: pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp 3f
2:  mov rdi, qword ptr [r14 + NODE_OFF_B]; call x32_emit_block
    call x32_emit_jmp_ph
    cmp ebx, 64; jae 3f
    mov qword ptr [rsp + rbx * 8], rax; inc ebx
3:  movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]; jmp 1b
4:  mov r15, qword ptr [rip + g_code_len]
    xor ecx, ecx
5:  cmp ecx, ebx; jae 6f
    push rcx; mov rdi, qword ptr [rsp + 8 + rcx * 8]; mov esi, r15d; call x32_patch_rel32; pop rcx
    inc ecx; jmp 5b
6:  add rsp, 512
    mov edi, 0x58; call x32_u8                      # pop scrutinee
    jmp .Lx32s_ret

.Lx32s_break:
    call x32_emit_jmp_ph
    mov rcx, qword ptr [rip + x32_brk_cnt]
    cmp rcx, X32_MAX_JUMPS; jae .Lx32s_ret
    lea rdx, [rip + x32_brk_offs];   mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + x32_brk_depths]; mov eax, dword ptr [rip + x32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + x32_brk_cnt]; jmp .Lx32s_ret

.Lx32s_continue:
    call x32_emit_jmp_ph
    mov rcx, qword ptr [rip + x32_cnt_cnt]
    cmp rcx, X32_MAX_JUMPS; jae .Lx32s_ret
    lea rdx, [rip + x32_cnt_offs];   mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + x32_cnt_depths]; mov eax, dword ptr [rip + x32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + x32_cnt_cnt]; jmp .Lx32s_ret

.Lx32s_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 2f
    mov rax, qword ptr [rip + x32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz 1f
    call x32_emit_expr; jmp 3f
1:  push rax; call x32_emit_expr; pop rcx
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # mov esi, eax
    push rcx
    xor edi, edi; call x32_load_var                 # eax = sret_ptr
    mov edi, 0x89; call x32_u8; mov edi, 0xC7; call x32_u8 # mov edi, eax
    pop rcx
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]; call ty_agg_size
    mov edi, 1; mov esi, eax; call x32_emit_mov_imm
    mov edi, 0xF3; call x32_u8; mov edi, 0xA4; call x32_u8
    xor edi, edi; call x32_load_var; jmp 3f
2:  mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8
3:  call x32_emit_epilogue; jmp .Lx32s_ret

.Lx32s_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr; jmp .Lx32s_ret
.Lx32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_stmts
.Lx32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

x32_patch_breaks:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + x32_loop_depth]
    mov rbx, qword ptr [rip + x32_brk_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    lea rax, [rip + x32_brk_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    lea rax, [rip + x32_brk_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call x32_patch_rel32
    mov qword ptr [rip + x32_brk_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

x32_patch_continues:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + x32_loop_depth]
    mov rbx, qword ptr [rip + x32_cnt_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    lea rax, [rip + x32_cnt_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    lea rax, [rip + x32_cnt_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call x32_patch_rel32
    mov qword ptr [rip + x32_cnt_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

# --- Binary Operations (eax = lhs, ecx = rhs -> eax = result) ---
x32_emit_binop:
    push rbx; push r12
    mov ebx, edi; mov r12d, esi
    cmp ebx, TOK_PLUS;       je .Lx32b_add
    cmp ebx, TOK_MINUS;      je .Lx32b_sub
    cmp ebx, TOK_STAR;       je .Lx32b_mul
    cmp ebx, TOK_SLASH;      je .Lx32b_div
    cmp ebx, TOK_PERCENT;    je .Lx32b_rem
    cmp ebx, TOK_AMP;        je .Lx32b_and
    cmp ebx, TOK_PIPE;       je .Lx32b_or
    cmp ebx, TOK_CARET;      je .Lx32b_xor
    cmp ebx, TOK_SHL;        je .Lx32b_shl
    cmp ebx, TOK_SHR;        je .Lx32b_shr
    cmp ebx, TOK_EQ;         je .Lx32b_eq
    cmp ebx, TOK_NEQ;        je .Lx32b_neq
    cmp ebx, TOK_LT;         je .Lx32b_lt
    cmp ebx, TOK_LE;         je .Lx32b_le
    cmp ebx, TOK_GT;         je .Lx32b_gt
    cmp ebx, TOK_GE;         je .Lx32b_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lx32b_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lx32b_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lx32b_mulw
    jmp .Lx32b_ret

.Lx32b_addw:
    mov edi, 0x01; call x32_u8; mov edi, 0xC8; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret
.Lx32b_subw:
    mov edi, 0x29; call x32_u8; mov edi, 0xC8; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret
.Lx32b_mulw:
    mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret

.Lx32b_add:
    mov edi, 0x01; call x32_u8; mov edi, 0xC8; call x32_u8 # add eax, ecx
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret # jo
2:  mov edi, 0x82; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret # jc
1:  mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_sub:
    mov edi, 0x29; call x32_u8; mov edi, 0xC8; call x32_u8 # sub eax, ecx
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
2:  mov edi, 0x82; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
1:  mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    cmp r12d, TY_U32; je 2f
    cmp r12d, TY_U64; je 2f
    cmp r12d, TY_I32; je 3f
    cmp r12d, TY_I64; jne 1f
3:  mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
2:  mov edi, 0xF7; call x32_u8; mov edi, 0xE1; call x32_u8 # mul ecx
    mov edi, 0x80; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap; jmp .Lx32b_ret
1:  mov edi, 0x0F; call x32_u8; mov edi, 0xAF; call x32_u8; mov edi, 0xC1; call x32_u8
    mov edi, r12d; call x32_emit_norm_check; jmp .Lx32b_ret

.Lx32b_div:
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8 # test ecx, ecx
    mov edi, 0x84; mov esi, TRAP_DIV0; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov esi, 0x80000000
    cmp r12d, TY_I8;  jne 10f; mov esi, -128; jmp 11f
10: cmp r12d, TY_I16; jne 11f; mov esi, -32768
11: push rsi
    mov edi, 0x3D; call x32_u8; pop rdi; call x32_u32 # cmp eax, MIN
    mov edi, 0x75; call x32_u8; mov edi, 9; call x32_u8 # jne +9 (3 + 6)
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; mov edi, 0xFF; call x32_u8 # cmp ecx, -1
    mov edi, 0x84; mov esi, TRAP_OVERFLOW; call x32_emit_jcc_trap
1:  mov edi, 0x99; call x32_u8                      # cdq
    mov edi, 0xF7; call x32_u8; mov edi, 0xF9; call x32_u8 # idiv ecx
    jmp .Lx32b_ret
2:  mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # xor edx, edx
    mov edi, 0xF7; call x32_u8; mov edi, 0xF1; call x32_u8 # div ecx
    jmp .Lx32b_ret

.Lx32b_rem:
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8
    mov edi, 0x84; mov esi, TRAP_DIV0; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 1f
    # Guard INT_MIN % -1 -> 0 (avoid #DE)
    mov edi, 0x3D; call x32_u8; mov edi, 0x80000000; call x32_u32
    mov edi, 0x75; call x32_u8; mov edi, 9; call x32_u8
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; mov edi, 0xFF; call x32_u8
    mov edi, 0x75; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0xEB; call x32_u8; mov edi, 5; call x32_u8
    mov edi, 0x99; call x32_u8
    mov edi, 0xF7; call x32_u8; mov edi, 0xF9; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD0; call x32_u8 # mov eax, edx
    jmp .Lx32b_ret
1:  mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8
    mov edi, 0xF7; call x32_u8; mov edi, 0xF1; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD0; call x32_u8
    jmp .Lx32b_ret

.Lx32b_and:
    mov edi, 0x21; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret
.Lx32b_or:
    mov edi, 0x09; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret
.Lx32b_xor:
    mov edi, 0x31; call x32_u8; mov edi, 0xC8; call x32_u8; jmp .Lx32b_ret

.Lx32b_shl:
    lea rax, [rip + .Lx32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    push rsi
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; pop rdi; call x32_u8 # cmp ecx, width
    mov edi, 0x83; mov esi, TRAP_SHIFT; call x32_emit_jcc_trap
    mov edi, 0xD3; call x32_u8; mov edi, 0xE0; call x32_u8 # shl eax, cl
    mov edi, r12d; call x32_emit_wrap; jmp .Lx32b_ret

.Lx32b_shr:
    lea rax, [rip + .Lx32_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    push rsi
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; pop rdi; call x32_u8
    mov edi, 0x83; mov esi, TRAP_SHIFT; call x32_emit_jcc_trap
    mov edi, r12d; call x32_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0xD3; call x32_u8; mov edi, 0xF8; call x32_u8; jmp .Lx32b_ret # sar
1:  mov edi, 0xD3; call x32_u8; mov edi, 0xE8; call x32_u8; jmp .Lx32b_ret # shr

.Lx32b_eq:  mov ebx, 0x94; jmp .Lx32b_cmp
.Lx32b_neq: mov ebx, 0x95; jmp .Lx32b_cmp
.Lx32b_lt:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9C; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x92; jmp .Lx32b_cmp
.Lx32b_le:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9E; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x96; jmp .Lx32b_cmp
.Lx32b_gt:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9F; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x97; jmp .Lx32b_cmp
.Lx32b_ge:
    mov edi, r12d; call x32_is_unsigned; mov ebx, 0x9D; test eax, eax; jz .Lx32b_cmp; mov ebx, 0x93
.Lx32b_cmp:
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x0F; call x32_u8; mov edi, ebx;  call x32_u8; mov edi, 0xC0; call x32_u8 # setcc al
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8 # movzx eax, al
.Lx32b_ret:
    pop r12; pop rbx; ret

# --- Expressions (result in eax) ---
x32_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lx32e_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je .Lx32e_unsupported
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64; je .Lx32e_unsupported
    cmp eax, NODE_INT;        je .Lx32e_int
    cmp eax, NODE_BOOL;       je .Lx32e_int
    cmp eax, NODE_STR;        je .Lx32e_str
    cmp eax, NODE_IDENT;      je .Lx32e_ident
    cmp eax, NODE_STRUCT_LIT; je .Lx32e_struct_lit
    cmp eax, NODE_FIELD;      je .Lx32e_field
    cmp eax, NODE_ENUM_VAL;   je .Lx32e_enum_val
    cmp eax, NODE_UNARY;      je .Lx32e_unary
    cmp eax, NODE_BINARY;     je .Lx32e_binary
    cmp eax, NODE_CAST;       je .Lx32e_cast
    cmp eax, NODE_INDEX;      je .Lx32e_index
    cmp eax, NODE_LEN;        je .Lx32e_len
    cmp eax, NODE_METHOD;     je .Lx32e_method
    cmp eax, NODE_CALL;       je .Lx32e_call
    jmp .Lx32e_ret

.Lx32e_int:
    mov rdi, r12
    call backend_check_word
    test eax, eax; jz .Lx32e_unsupported
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_A]; call x32_emit_mov_imm; jmp .Lx32e_ret

.Lx32e_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call x32_add_rodata
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, eax; call x32_emit_mov_abs; jmp .Lx32e_ret

.Lx32e_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_lea_var; jmp .Lx32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var; jmp .Lx32e_ret

.Lx32e_enum_val:
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call x32_emit_mov_imm; jmp .Lx32e_ret

.Lx32e_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r14, qword ptr [r12 + NODE_OFF_A]
1:  cmp r14, -1; je 2f
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call x32_emit_expr
    mov edi, r13d; call x32_lea_var_edx
    mov ecx, dword ptr [r15 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 10f
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC2; call x32_u8
    pop rdi; call x32_u32
10: mov edi, dword ptr [r15 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 11f; mov edi, TY_I32
11: call x32_store_edx
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]; jmp 1b
2:  mov edi, r13d; call x32_lea_var; jmp .Lx32e_ret

.Lx32e_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    test ecx, ecx; jz 1f
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC2; call x32_u8
    pop rdi; call x32_u32
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I32
2:  call x32_load_edx; jmp .Lx32e_ret

.Lx32e_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    mov edi, 0xF7; call x32_u8; mov edi, 0xD8; call x32_u8 # neg eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_emit_wrap; jmp .Lx32e_ret
1:  mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x94; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    jmp .Lx32e_ret
2:  mov edi, 0xF7; call x32_u8; mov edi, 0xD0; call x32_u8 # not eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_emit_wrap; jmp .Lx32e_ret

.Lx32e_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lx32e_and
    cmp ebx, TOK_OR;  je .Lx32e_or
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push lhs
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, rhs
    mov edi, 0x58; call x32_u8                      # pop eax = lhs
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    mov edi, 0x89; call x32_u8; mov edi, 0xCA; call x32_u8 # mov edx, ecx
    mov edi, HELPER_STR_EQ; call x32_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lx32e_ret
    mov edi, 0x83; call x32_u8; mov edi, 0xF0; call x32_u8; mov edi, 1; call x32_u8 # xor eax, 1
    jmp .Lx32e_ret
1:  mov edi, ebx; mov esi, r13d; call x32_emit_binop; jmp .Lx32e_ret

.Lx32e_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x95; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32e_ret

.Lx32e_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x85; call x32_emit_jcc_ph; mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x95; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    call x32_emit_jmp_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 1; call x32_emit_mov_imm
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32e_ret

.Lx32e_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call x32_emit_wrap; jmp .Lx32e_ret

.Lx32e_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lx32e_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]; mov edx, 1
    call x32_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_edx; jmp .Lx32e_ret

.Lx32e_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8                      # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, 0x50; call x32_u8                      # push ptr
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper # eax = len
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
    mov edi, 0x59; call x32_u8                      # pop ecx = idx
    mov edi, 0x39; call x32_u8; mov edi, 0xC1; call x32_u8 # cmp ecx, eax
    mov edi, 0x83; mov esi, TRAP_INDEX; call x32_emit_jcc_trap
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x0A; call x32_u8 # movzx eax, [edx+ecx]
    jmp .Lx32e_ret

.Lx32e_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al; cmp ecx, TY_ARRAY_BASE; jb 2f
    xor edi, edi; mov esi, eax; shr esi, 16; call x32_emit_mov_imm; jmp .Lx32e_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper; jmp .Lx32e_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; call x32_load_var; jmp .Lx32e_ret

.Lx32e_method:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .Lx32e_unsupported
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_STR_LEN; call x32_emit_call_helper; jmp .Lx32e_ret

# --- Calls & Builtins ---
.Lx32e_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;          je .Lx32c_print
    cmp ebx, BUILTIN_PRINTLN;        je .Lx32c_println
    cmp ebx, BUILTIN_PANIC;          je .Lx32c_panic
    cmp ebx, BUILTIN_ASSERT;         je .Lx32c_assert
    cmp ebx, BUILTIN_MEM_READ;       je .Lx32c_mrd32
    cmp ebx, BUILTIN_MEM_READ8;      je .Lx32c_mrd8
    cmp ebx, BUILTIN_MEM_READ16;     je .Lx32c_mrd16
    cmp ebx, BUILTIN_MEM_READ32;     je .Lx32c_mrd32
    cmp ebx, BUILTIN_MEM_WRITE;      je .Lx32c_mwr32
    cmp ebx, BUILTIN_MEM_WRITE8;     je .Lx32c_mwr8
    cmp ebx, BUILTIN_MEM_WRITE16;    je .Lx32c_mwr16
    cmp ebx, BUILTIN_MEM_WRITE32;    je .Lx32c_mwr32
    cmp ebx, BUILTIN_INB;            je .Lx32c_inb
    cmp ebx, BUILTIN_OUTB;           je .Lx32c_outb
    cmp ebx, BUILTIN_ADDR_OF;        je .Lx32c_addr_of
    cmp ebx, BUILTIN_FN_PTR;         je .Lx32c_fn_ptr
    cmp ebx, BUILTIN_ASM;            je .Lx32c_asm
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lx32c_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lx32c_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lx32c_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lx32c_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lx32c_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lx32c_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lx32c_os_chdir
    cmp ebx, BUILTIN_OS_ARGC;        je .Lx32c_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lx32c_os_arg_str
    cmp ebx, BUILTIN_OS_EXIT;        je .Lx32c_os_exit
    cmp ebx, BUILTIN_OS_EXEC;        je .Lx32c_os_exec
    cmp ebx, BUILTIN_STR_EQ;         je .Lx32c_str_eq

    # User function call (cdecl: push args right-to-left)
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lx32e_unsupported
    mov r14, rbx; shl r14, FN_SHIFT; add r14, qword ptr [rip + g_fns]
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lx32e_unsupported
    # Collect arg node indices into small stack array so we push right-to-left
    sub rsp, 256
    xor r15d, r15d
    mov r13, qword ptr [r12 + NODE_OFF_A]
1:  cmp r13, -1; je 2f
    cmp r15d, 32; jae 2f
    mov qword ptr [rsp + r15 * 8], r13
    inc r15d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  # Push args in reverse order (r15d-1 .. 0); slices/arrays push len then ptr
    xor ecx, ecx                                    # total 4-byte stack slots pushed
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
    # Fixed array -> push len, push ptr (2 slots)
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    xor edi, edi; mov esi, edx; shr esi, 16; call x32_emit_mov_imm
    mov edi, 0x50; call x32_u8
    pop rdi; call x32_lea_var
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; add ecx, 2; jmp 3b
31: cmp esi, TY_SLICE_BASE; jb 32f
    cmp esi, TY_ARRAY_BASE; jae 32f
    # Slice -> push len, push ptr (2 slots)
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    push r9
    lea edi, [r9d + 1]; call x32_load_var
    mov edi, 0x50; call x32_u8
    pop rdi; call x32_load_var
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; add ecx, 2; jmp 3b
32: mov rdi, r13; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    pop r8; pop rcx; inc ecx; jmp 3b
4:  # If sret, push &dst_slot as arg0
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_FN_SRET; jz 5f
    push rcx
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var
    mov edi, 0x50; call x32_u8
    pop rcx; inc ecx
5:  add rsp, 256
    push rcx
    mov edi, 0xE8; call x32_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call x32_u32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    pop rcx
    test ecx, ecx; jz .Lx32e_ret
    shl ecx, 2
    push rcx
    mov edi, 0x81; call x32_u8; mov edi, 0xC4; call x32_u8 # add esp, slots*4
    pop rdi; call x32_u32
    jmp .Lx32e_ret

.Lx32c_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov edi, 0x58; call x32_u8                             # pop eax
    mov edi, HELPER_STR_EQ; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_print:
    xor r14d, r14d; jmp 1f
.Lx32c_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je 3f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [rax + NODE_OFF_TYPE]
    mov rdi, r13; call x32_emit_expr
    cmp r15d, TY_STR;  je 21f
    cmp r15d, TY_BOOL; je 22f
    mov edi, HELPER_PRINT_I64;  call x32_emit_call_helper; jmp 3f
21: mov edi, HELPER_PRINT_STR;  call x32_emit_call_helper; jmp 3f
22: mov edi, HELPER_PRINT_BOOL; call x32_emit_call_helper
3:  test r14d, r14d; jz .Lx32e_ret
    mov edi, HELPER_PRINT_NL; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call x32_emit_expr
    mov edi, HELPER_PRINT_STR; call x32_emit_call_helper
    mov edi, HELPER_PRINT_NL;  call x32_emit_call_helper
1:  xor edi, edi; xor esi, esi; call x32_emit_mov_imm
    mov edi, HELPER_TRAP; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; xor esi, esi; call x32_emit_jcc_trap
    jmp .Lx32e_ret

.Lx32c_mrd8:  mov r14d, TY_U8;  jmp .Lx32c_mrd
.Lx32c_mrd16: mov r14d, TY_U16; jmp .Lx32c_mrd
.Lx32c_mrd32: mov r14d, TY_U32
.Lx32c_mrd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8
    mov edi, r14d; call x32_load_edx; jmp .Lx32e_ret

.Lx32c_mwr8:  mov r14d, TY_U8;  jmp .Lx32c_mwr
.Lx32c_mwr16: mov r14d, TY_U16; jmp .Lx32c_mwr
.Lx32c_mwr32: mov r14d, TY_U32
.Lx32c_mwr:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8
    mov edi, r14d; call x32_store_edx; jmp .Lx32e_ret

.Lx32c_inb:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # mov edx, eax
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0xEC; call x32_u8                             # in al, dx
    jmp .Lx32e_ret

.Lx32c_outb:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr
    mov edi, 0x5A; call x32_u8                             # pop edx = port
    mov edi, 0xEE; call x32_u8                             # out dx, al
    jmp .Lx32e_ret

.Lx32c_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; call x32_lea_var; jmp .Lx32e_ret

.Lx32c_fn_ptr:
    xor edi, edi; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call x32_emit_mov_abs; jmp .Lx32e_ret

.Lx32c_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]; mov r15, qword ptr [r13 + NODE_OFF_B]
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_nop]; call slice_eq_cstr
    test eax, eax; jz 1f
    mov edi, 0x90; call x32_u8; jmp .Lx32e_ret
1:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_pause]; call slice_eq_cstr
    test eax, eax; jz 2f
    mov edi, 0xF3; call x32_u8; mov edi, 0x90; call x32_u8; jmp .Lx32e_ret
2:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_mfence]; call slice_eq_cstr
    test eax, eax; jz 3f
    mov edi, 0x0F; call x32_u8; mov edi, 0xAE; call x32_u8; mov edi, 0xF0; call x32_u8; jmp .Lx32e_ret
3:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_hlt]; call slice_eq_cstr
    test eax, eax; jz 4f
    mov edi, 0xF4; call x32_u8; jmp .Lx32e_ret
4:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_cli]; call slice_eq_cstr
    test eax, eax; jz 5f
    mov edi, 0xFA; call x32_u8; jmp .Lx32e_ret
5:  mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lx32_s_sti]; call slice_eq_cstr
    test eax, eax; jz .Lx32e_ret
    mov edi, 0xFB; call x32_u8; jmp .Lx32e_ret

.Lx32c_os_argc:
    mov edi, HELPER_OS_ARGC; call x32_emit_call_helper; jmp .Lx32e_ret

.Lx32c_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_OS_ARG; call x32_emit_call_helper; jmp .Lx32e_ret

.Lx32c_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # mov ebx, eax
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    jmp .Lx32e_ret
1:  mov edi, 0x50; call x32_u8                             # push eax
    mov edi, WIN_IAT_EXIT_PROCESS; call x32_emit_call_iat
    jmp .Lx32e_ret

.Lx32c_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_OS_EXEC; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, HELPER_FS_EXISTS; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_remove:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # edx = out_res
    mov edi, 0x58; call x32_u8                             # eax = path
    mov edi, HELPER_FS_REMOVE; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_mkdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # edx = out_res
    mov edi, 1; xor esi, esi; call x32_emit_mov_imm        # ecx = 0 (mkdir)
    mov edi, 0x58; call x32_u8                             # eax = path
    mov edi, HELPER_FS_PATH_OP; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_os_chdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_expr
    mov edi, 0x50; call x32_u8
    mov edi, dword ptr [r12 + NODE_OFF_D]; call x32_lea_var
    mov edi, 0x89; call x32_u8; mov edi, 0xC2; call x32_u8 # edx = out_res
    mov edi, 1; mov esi, 3; call x32_emit_mov_imm          # ecx = 3 (chdir)
    mov edi, 0x58; call x32_u8                             # eax = path
    mov edi, HELPER_FS_PATH_OP; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; call x32_load_var; mov edi, 0x50; call x32_u8
    lea edi, [ebx + 1]; call x32_load_var; mov edi, 0x50; call x32_u8
    pop r12; pop rbx; ret
1:  shr ecx, 16; mov r12d, ecx
    mov edi, ebx; call x32_lea_var; mov edi, 0x50; call x32_u8
    xor edi, edi; mov esi, r12d; call x32_emit_mov_imm; mov edi, 0x50; call x32_u8
    pop r12; pop rbx; ret

.Lx32c_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lx32c_push_u8buf # push ptr, cap
    mov edi, 0x59; call x32_u8                      # pop ecx = cap
    mov edi, 0x5A; call x32_u8                      # pop edx = ptr
    mov edi, 0x58; call x32_u8                      # pop eax = path
    mov edi, 0x31; call x32_u8; mov edi, 0xF6; call x32_u8 # xor esi, esi (mode=0 read)
    mov edi, HELPER_FS_RAW_IO; call x32_emit_call_helper
    jmp .Lx32e_ret

.Lx32c_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lx32c_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr; mov edi, 0x50; call x32_u8 # push path
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lx32c_push_u8buf            # push ptr, cap
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call x32_emit_expr # eax = len
    # Clamp len to [0, cap]
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8 # test eax, eax
    mov edi, 0x79; call x32_u8; mov edi, 2; call x32_u8    # jns +2
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov edi, 0x59; call x32_u8                             # pop ecx = cap
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x73; call x32_u8; mov edi, 2; call x32_u8    # jae +2
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, 0x5A; call x32_u8                             # pop edx = ptr
    mov edi, 0x58; call x32_u8                             # pop eax = path
    mov edi, 6; mov esi, r15d; call x32_emit_mov_imm       # mov esi, mode
    mov edi, HELPER_FS_RAW_IO; call x32_emit_call_helper
    jmp .Lx32e_ret
.Lx32e_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lx32e_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# ==============================================================================
# Runtime Helpers (Linux i386 int 0x80 & Windows PE32 kernel32.dll IAT)
# ==============================================================================
# Helper to emit a platform stdout/stderr write of (ecx=buf, edx=len, r8d=is_stderr)
x32_emit_write_buf:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32wb_win
    # Linux: push ebx; mov eax, 4; mov ebx, 1/2; int 0x80; pop ebx
    mov edi, 0x53; call x32_u8
    mov edi, 3; mov esi, 1; add esi, r8d; call x32_emit_mov_imm # mov ebx, fd
    xor edi, edi; mov esi, 4; call x32_emit_mov_imm             # mov eax, 4 (SYS_write)
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x5B; jmp x32_u8
.Lx32wb_win:
    # Windows stdcall: GetStdHandle(-11/-12) -> WriteFile(h, buf, len, &written, 0)
    # Preserve ecx (buf) & edx (len) across GetStdHandle!
    push r8
    mov edi, 0x51; call x32_u8                      # push ecx (buf)
    mov edi, 0x52; call x32_u8                      # push edx (len)
    mov edi, 0x6A; call x32_u8
    pop r8
    mov edi, -11; test r8d, r8d; jz 1f; mov edi, -12
1:  and edi, 0xFF; call x32_u8                      # push -11/-12
    mov edi, WIN_IAT_GET_STD_HANDLE; call x32_emit_call_iat # eax = handle
    mov edi, 0x5A; call x32_u8                      # pop edx (len)
    mov edi, 0x59; call x32_u8                      # pop ecx (buf)
    mov edi, 0x83; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, 4; call x32_u8 # sub esp, 4 (&written)
    mov edi, 0x89; call x32_u8; mov edi, 0xE3; call x32_u8 # mov ebx, esp
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8  # push 0 (overlapped)
    mov edi, 0x53; call x32_u8                             # push ebx (&written)
    mov edi, 0x52; call x32_u8                             # push edx (len)
    mov edi, 0x51; call x32_u8                             # push ecx (buf)
    mov edi, 0x50; call x32_u8                             # push eax (handle)
    mov edi, WIN_IAT_WRITE_FILE; call x32_emit_call_iat
    mov edi, 0x83; call x32_u8; mov edi, 0xC4; call x32_u8; mov edi, 4; jmp x32_u8

x32_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # --- HELPER_PRINT_NL ---
    bt rbx, HELPER_PRINT_NL; jnc .Lx32h_pstr
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x53; call x32_u8                      # push ebx
    mov edi, 0x6A; call x32_u8; mov edi, 10; call x32_u8 # push 10 ('\n')
    mov edi, 0x89; call x32_u8; mov edi, 0xE1; call x32_u8 # mov ecx, esp
    mov edi, 2; mov esi, 1; call x32_emit_mov_imm   # mov edx, 1
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0x83; call x32_u8; mov edi, 0xC4; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_PRINT_STR (eax = cstr) ---
.Lx32h_pstr:
    bt rbx, HELPER_PRINT_STR; jnc .Lx32h_pint
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x53; call x32_u8                      # push ebx
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # xor edx, edx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x80; call x32_u8; mov edi, 0x3C; call x32_u8; mov edi, 0x11; call x32_u8; xor edi, edi; call x32_u8 # cmp byte [ecx+edx], 0
    mov edi, 0x84; call x32_emit_jcc_ph; push rax
    mov edi, 0x42; call x32_u8                      # inc edx
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x85; call x32_u8; mov edi, 0xD2; call x32_u8 # test edx, edx
    mov edi, 0x84; call x32_emit_jcc_ph; push rax
    xor r8d, r8d; call x32_emit_write_buf
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_PRINT_I64 (eax = signed i32) ---
.Lx32h_pint:
    bt rbx, HELPER_PRINT_I64; jnc .Lx32h_pbool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x55; call x32_u8; mov edi, 0x89; call x32_u8; mov edi, 0xE5; call x32_u8 # push ebp; mov ebp, esp
    mov edi, 0x83; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, 32; call x32_u8   # sub esp, 32
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8 # push ebx, esi, edi
    mov edi, 0x8D; call x32_u8; mov edi, 0x7D; call x32_u8; mov edi, 0xFF; call x32_u8 # lea edi, [ebp-1] (end of buf)
    mov edi, 0x31; call x32_u8; mov edi, 0xF6; call x32_u8                             # xor esi, esi (neg flag)
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8                             # test eax, eax
    mov edi, 0x79; call x32_u8; mov edi, 3; call x32_u8                                # jns +3
    mov edi, 0x46; call x32_u8                                                         # inc esi
    mov edi, 0xF7; call x32_u8; mov edi, 0xD8; call x32_u8                             # neg eax (u32 magnitude, handles INT_MIN!)
    mov edi, 1; mov esi, 10; call x32_emit_mov_imm                                     # mov ecx, 10
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8                             # xor edx, edx
    mov edi, 0xF7; call x32_u8; mov edi, 0xF1; call x32_u8                             # div ecx
    mov edi, 0x80; call x32_u8; mov edi, 0xC2; call x32_u8; mov edi, 48; call x32_u8   # add dl, '0'
    mov edi, 0x4F; call x32_u8                                                         # dec edi
    mov edi, 0x88; call x32_u8; mov edi, 0x17; call x32_u8                             # mov [edi], dl
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8                             # test eax, eax
    mov edi, 0x85; call x32_emit_jcc_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    mov edi, 0x85; call x32_u8; mov edi, 0xF6; call x32_u8                             # test esi, esi
    mov edi, 0x74; call x32_u8; mov edi, 4; call x32_u8                                # je +4
    mov edi, 0x4F; call x32_u8                                                         # dec edi
    mov edi, 0xC6; call x32_u8; mov edi, 0x07; call x32_u8; mov edi, 45; call x32_u8   # mov byte [edi], '-'
    mov edi, 0x89; call x32_u8; mov edi, 0xF9; call x32_u8                             # mov ecx, edi
    mov edi, 0x8D; call x32_u8; mov edi, 0x55; call x32_u8; mov edi, 0xFF; call x32_u8 # lea edx, [ebp-1]
    mov edi, 0x29; call x32_u8; mov edi, 0xFA; call x32_u8                             # sub edx, edi
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8
    mov edi, 0xC9; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_PRINT_BOOL (eax = b) ---
.Lx32h_pbool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lx32h_trap
    lea rdi, [rip + .Lx32_s_true];  mov esi, 4; call x32_add_rodata; mov r13d, eax
    lea rdi, [rip + .Lx32_s_false]; mov esi, 5; call x32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0x53; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 4; call x32_emit_mov_imm
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 5; call x32_emit_mov_imm
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor r8d, r8d; call x32_emit_write_buf
    mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_TRAP (eax = trap_code) ---
.Lx32h_trap:
    bt rbx, HELPER_TRAP; jnc .Lx32h_streq
    lea rdi, [rip + .Lx32_s_trap]; mov esi, 14; call x32_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    mov edi, 1; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs
    mov edi, 2; mov esi, 14; call x32_emit_mov_imm
    mov r8d, 1; call x32_emit_write_buf
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 3; mov esi, 101; call x32_emit_mov_imm # mov ebx, 101
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    jmp .Lx32h_streq
1:  mov edi, 0x6A; call x32_u8; mov edi, 101; call x32_u8
    mov edi, WIN_IAT_EXIT_PROCESS; call x32_emit_call_iat

    # --- HELPER_STR_EQ (eax = s1, edx = s2) -> eax (0/1) ---
.Lx32h_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lx32h_slen
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # mov esi, eax
    mov edi, 0x89; call x32_u8; mov edi, 0xD7; call x32_u8 # mov edi, edx
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x06; call x32_u8 # movzx eax, [esi]
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x0F; call x32_u8 # movzx ecx, [edi]
    mov edi, 0x39; call x32_u8; mov edi, 0xC8; call x32_u8 # cmp eax, ecx
    mov edi, 0x85; call x32_emit_jcc_ph; push rax          # jne neq
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8 # test eax, eax
    mov edi, 0x84; call x32_emit_jcc_ph; push rax          # je eq
    mov edi, 0x46; call x32_u8; mov edi, 0x47; call x32_u8 # inc esi; inc edi
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 1; call x32_emit_mov_imm
    call x32_emit_jmp_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_STR_LEN (eax = s) -> eax ---
.Lx32h_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lx32h_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0x89; call x32_u8; mov edi, 0xC1; call x32_u8 # mov ecx, eax
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8 # xor eax, eax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x80; call x32_u8; mov edi, 0x3C; call x32_u8; mov edi, 0x01; call x32_u8; xor edi, edi; call x32_u8 # cmp byte [ecx+eax], 0
    mov edi, 0x84; call x32_emit_jcc_ph; push rax
    mov edi, 0x40; call x32_u8                             # inc eax
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC3; call x32_u8

    # --- HELPER_OS_ARGC() -> eax ---
.Lx32h_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lx32h_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_ac
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs
    mov edi, 0x8B; call x32_u8; mov edi, 0x00; call x32_u8 # mov eax, [eax]
    mov edi, 0xC3; call x32_u8
    jmp .Lx32h_os_arg
.Lx32h_win_ac:
    # Lazily parse GetCommandLineA into BSS+0x60000 via HELPER_OS_ARG(-1), then read [BSS+0x60000]
    mov rax, 1; mov cl, HELPER_OS_ARG; shl rax, cl; or rbx, rax
    mov qword ptr [rip + g_used_helpers], rbx
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, HELPER_OS_ARG; call x32_emit_call_helper
    xor edi, edi; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs
    mov edi, 0x8B; call x32_u8; mov edi, 0x00; call x32_u8
    mov edi, 0xC3; call x32_u8

    # --- HELPER_OS_ARG (eax = idx) -> eax (cstr or "") ---
.Lx32h_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lx32h_fs_raw
    lea rdi, [rip + .Lx32_s_empty]; xor esi, esi; call x32_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_arg
    # Linux: if idx < 0 || idx >= argc -> ""; else argv[idx]
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8 # test eax, eax
    mov edi, 0x88; call x32_emit_jcc_ph; push rax          # js empty
    mov edi, 1; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs # mov ecx, BSS+0x60000
    mov edi, 0x3B; call x32_u8; mov edi, 0x01; call x32_u8 # cmp eax, [ecx]
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax          # jge empty
    mov edi, 0x8B; call x32_u8; mov edi, 0x51; call x32_u8; mov edi, 4; call x32_u8 # mov edx, [ecx+4] (argv)
    mov edi, 0x8B; call x32_u8; mov edi, 0x04; call x32_u8; mov edi, 0x82; call x32_u8 # mov eax, [edx+eax*4]
    mov edi, 0xC3; call x32_u8
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, 0xC3; call x32_u8
    jmp .Lx32h_fs_raw

.Lx32h_win_arg:
    # Windows PE32 command-line tokenizer -> BSS+0x60000: [0]=argc, [4]=inited, [0x10..]=argv[64], [0x200..]=strings
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8
    mov edi, 0x50; call x32_u8                      # push idx
    mov edi, 3; mov esi, PATCH_BSS; mov edx, 0x60000; call x32_emit_mov_abs # ebx = BSS+0x60000
    mov edi, 0x83; call x32_u8; mov edi, 0x7B; call x32_u8; mov edi, 4; call x32_u8; xor edi, edi; call x32_u8 # cmp dword [ebx+4], 0
    mov edi, 0x85; call x32_emit_jcc_ph; push rax   # jne lookup
    mov edi, 0xC7; call x32_u8; mov edi, 0x43; call x32_u8; mov edi, 4; call x32_u8; mov edi, 1; call x32_u32
    mov edi, WIN_IAT_GET_CMD_LINE_A; call x32_emit_call_iat
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # esi = src
    mov edi, 0x8D; call x32_u8; mov edi, 0xBB; call x32_u8; mov edi, 0x200; call x32_u32 # edi = dst
    # Loop: skip spaces/tabs; if NUL -> done; if argc>=64 -> done; record argv[argc]=edi; parse token
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x06; call x32_u8
    mov edi, 0x84; call x32_u8; mov edi, 0xC0; call x32_u8 # test al, al
    mov edi, 0x84; call x32_emit_jcc_ph; push rax          # je parse_done
    mov edi, 0x3C; call x32_u8; mov edi, 32; call x32_u8   # cmp al, ' '
    mov edi, 0x74; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x3C; call x32_u8; mov edi, 9; call x32_u8    # cmp al, '\t'
    mov edi, 0x75; call x32_u8; mov edi, 6; call x32_u8
    mov edi, 0x46; call x32_u8                             # inc esi
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    # Check argc < 64
    mov edi, 0x8B; call x32_u8; mov edi, 0x0B; call x32_u8 # mov ecx, [ebx]
    mov edi, 0x83; call x32_u8; mov edi, 0xF9; call x32_u8; mov edi, 64; call x32_u8
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax          # jge parse_done
    # argv[ecx] = edi; [ebx]++
    mov edi, 0x89; call x32_u8; mov edi, 0x7C; call x32_u8; mov edi, 0x8B; call x32_u8; mov edi, 0x10; call x32_u8
    mov edi, 0xFF; call x32_u8; mov edi, 0x03; call x32_u8 # inc dword [ebx]
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # edx = in_quote (0)
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0x06; call x32_u8
    mov edi, 0x84; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax          # je tok_end
    mov edi, 0x3C; call x32_u8; mov edi, 34; call x32_u8   # cmp al, '"'
    mov edi, 0x75; call x32_u8; mov edi, 9; call x32_u8
    mov edi, 0x83; call x32_u8; mov edi, 0xF2; call x32_u8; mov edi, 1; call x32_u8 # xor edx, 1
    mov edi, 0x46; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r15d; call x32_patch_rel32
    mov edi, 0x85; call x32_u8; mov edi, 0xD2; call x32_u8 # test edx, edx
    mov edi, 0x75; call x32_u8; mov edi, 16; call x32_u8   # jnz copy_ch
    mov edi, 0x3C; call x32_u8; mov edi, 32; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax          # je tok_end
    mov edi, 0x3C; call x32_u8; mov edi, 9; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax          # je tok_end
    # copy_ch: [edi++] = al; esi++; jmp r15
    mov edi, 0x88; call x32_u8; mov edi, 0x07; call x32_u8
    mov edi, 0x47; call x32_u8; mov edi, 0x46; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r15d; call x32_patch_rel32
    # tok_end:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xC6; call x32_u8; mov edi, 0x07; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x47; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    # parse_done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    # lookup:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x58; call x32_u8                             # pop eax = idx
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x88; call x32_emit_jcc_ph; push rax
    mov edi, 0x3B; call x32_u8; mov edi, 0x03; call x32_u8 # cmp eax, [ebx]
    mov edi, 0x8D; call x32_emit_jcc_ph; push rax
    mov edi, 0x8B; call x32_u8; mov edi, 0x44; call x32_u8; mov edi, 0x83; call x32_u8; mov edi, 0x10; call x32_u8 # mov eax, [ebx+eax*4+0x10]
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_FS_RAW_IO (eax=path, edx=ptr, ecx=len, esi=mode) -> eax (bytes or -1) ---
.Lx32h_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .Lx32h_fsex
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_fs_raw

    # Linux i386: push ebx, esi, edi, ebp; frame locals on stack: [esp+0]=ptr, [esp+4]=len, [esp+8]=mode, [esp+12]=fd
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8; mov edi, 0x55; call x32_u8
    mov edi, 0x56; call x32_u8                      # [esp+8] = mode (after 2 more pushes)
    mov edi, 0x51; call x32_u8                      # [esp+4] = len
    mov edi, 0x52; call x32_u8                      # [esp+0] = ptr
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = path
    mov edi, 0x85; call x32_u8; mov edi, 0xF6; call x32_u8 # test esi, esi
    mov edi, 0x85; call x32_emit_jcc_ph; push rax   # [1] mode!=0 -> write

    # Read: open(ebx=path, ecx=0, edx=0) -> eax=fd (syscall 5)
    xor edi, edi; mov esi, 5; call x32_emit_mov_imm
    mov edi, 0x31; call x32_u8; mov edi, 0xC9; call x32_u8
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x88; call x32_emit_jcc_ph; push rax   # [2] js err
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = fd
    mov edi, 0x31; call x32_u8; mov edi, 0xFF; call x32_u8 # edi = total = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3B; call x32_u8; mov edi, 0x7C; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8 # cmp edi, [esp+4]
    mov edi, 0x83; call x32_emit_jcc_ph; push rax   # [3] jae rdone
    mov edi, 0x8B; call x32_u8; mov edi, 0x0C; call x32_u8; mov edi, 0x24; call x32_u8 # mov ecx, [esp] (ptr)
    mov edi, 0x01; call x32_u8; mov edi, 0xF9; call x32_u8                             # add ecx, edi
    mov edi, 0x8B; call x32_u8; mov edi, 0x54; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8 # mov edx, [esp+4]
    mov edi, 0x29; call x32_u8; mov edi, 0xFA; call x32_u8                             # sub edx, edi
    xor edi, edi; mov esi, 3; call x32_emit_mov_imm                                    # SYS_read = 3
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x8E; call x32_emit_jcc_ph; push rax   # [4] jle rdone
    mov edi, 0x01; call x32_u8; mov edi, 0xC7; call x32_u8                             # add edi, eax
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [3]
    xor edi, edi; mov esi, 6; call x32_emit_mov_imm # SYS_close = 6
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xF8; call x32_u8 # mov eax, edi
    call x32_emit_jmp_ph; push rax                  # [5] jmp ret

    # Write: open(ebx=path, ecx=0x241, edx=mode)
    pop r15                                         # [5]
    pop r14                                         # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [1]
    push r15; push r14
    mov edi, 1; mov esi, 0x241; call x32_emit_mov_imm # ecx = O_WRONLY|O_CREAT|O_TRUNC
    mov edi, 0x8B; call x32_u8; mov edi, 0x54; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 8; call x32_u8 # edx = mode
    xor edi, edi; mov esi, 5; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x88; call x32_emit_jcc_ph; push rax   # [6] js err
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8
    mov edi, 0x31; call x32_u8; mov edi, 0xFF; call x32_u8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3B; call x32_u8; mov edi, 0x7C; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x83; call x32_emit_jcc_ph; push rax   # [7] jae wdone
    mov edi, 0x8B; call x32_u8; mov edi, 0x0C; call x32_u8; mov edi, 0x24; call x32_u8
    mov edi, 0x01; call x32_u8; mov edi, 0xF9; call x32_u8
    mov edi, 0x8B; call x32_u8; mov edi, 0x54; call x32_u8; mov edi, 0x24; call x32_u8; mov edi, 4; call x32_u8
    mov edi, 0x29; call x32_u8; mov edi, 0xFA; call x32_u8
    xor edi, edi; mov esi, 4; call x32_emit_mov_imm # SYS_write = 4
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x88; call x32_emit_jcc_ph; push rax   # [8] js werr
    mov edi, 0x01; call x32_u8; mov edi, 0xC7; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop r13                                         # [8]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [7]
    xor edi, edi; mov esi, 6; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xF8; call x32_u8
    call x32_emit_jmp_ph; push rax                  # [9] jmp ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [8]
    xor edi, edi; mov esi, 6; call x32_emit_mov_imm
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    # err:
    pop r15                                         # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [6]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [2]
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    # ret:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32       # [5]
    mov edi, 0x83; call x32_u8; mov edi, 0xC4; call x32_u8; mov edi, 12; call x32_u8
    mov edi, 0x5D; call x32_u8; mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8
    mov edi, 0xC3; call x32_u8
    jmp .Lx32h_fsex

.Lx32h_win_fs_raw:
    # Windows PE32 CreateFileA / ReadFile / WriteFile / CloseHandle (stdcall)
    # Stack frame: [ebp-4]=ptr, [ebp-8]=len, [ebp-12]=mode, [ebp-16]=handle, [ebp-20]=xfer
    mov edi, 0x55; call x32_u8; mov edi, 0x89; call x32_u8; mov edi, 0xE5; call x32_u8
    mov edi, 0x83; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, 24; call x32_u8
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0x55; call x32_u8; mov edi, 0xFC; call x32_u8 # [ebp-4]=ptr
    mov edi, 0x89; call x32_u8; mov edi, 0x4D; call x32_u8; mov edi, 0xF8; call x32_u8 # [ebp-8]=len
    mov edi, 0x89; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF4; call x32_u8 # [ebp-12]=mode
    mov edi, 0x85; call x32_u8; mov edi, 0xF6; call x32_u8
    mov edi, 0x85; call x32_emit_jcc_ph; push rax   # [1] mode!=0 -> write

    # Read: CreateFileA(path, 0x80000000, 1, 0, 3, 0x80, 0)
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x68; call x32_u8; mov edi, 0x80; call x32_u32
    mov edi, 0x6A; call x32_u8; mov edi, 3; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; mov edi, 1; call x32_u8
    mov edi, 0x68; call x32_u8; mov edi, 0x80000000; call x32_u32
    mov edi, 0x50; call x32_u8
    mov edi, WIN_IAT_CREATE_FILE_A; call x32_emit_call_iat
    mov edi, 0x83; call x32_u8; mov edi, 0xF8; call x32_u8; mov edi, 0xFF; call x32_u8 # cmp eax, -1
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # [2] je err
    mov edi, 0x89; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xF0; call x32_u8 # [ebp-16]=handle
    mov edi, 0x31; call x32_u8; mov edi, 0xFF; call x32_u8 # edi = total
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3B; call x32_u8; mov edi, 0x7D; call x32_u8; mov edi, 0xF8; call x32_u8 # cmp edi, len
    mov edi, 0x83; call x32_emit_jcc_ph; push rax   # [3] jae rdone
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8                              # overlapped=0
    mov edi, 0x8D; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xEC; call x32_u8 # &xfer
    mov edi, 0x50; call x32_u8
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xF8; call x32_u8 # len - edi
    mov edi, 0x29; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x50; call x32_u8
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xFC; call x32_u8 # ptr + edi
    mov edi, 0x01; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x50; call x32_u8
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF0; call x32_u8 # handle
    mov edi, WIN_IAT_READ_FILE; call x32_emit_call_iat
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # [4] je rdone
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xEC; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # [5] je rdone
    mov edi, 0x01; call x32_u8; mov edi, 0xC7; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [5]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [4]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [3]
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0x89; call x32_u8; mov edi, 0xF8; call x32_u8
    call x32_emit_jmp_ph; push rax                  # [6] jmp ret

    # Write: CreateFileA(path, 0x40000000, 0, 0, 2, 0x80, 0)
    pop r15                                         # [6]
    pop r14                                         # [2]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [1]
    push r15; push r14
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x68; call x32_u8; mov edi, 0x80; call x32_u32
    mov edi, 0x6A; call x32_u8; mov edi, 2; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x68; call x32_u8; mov edi, 0x40000000; call x32_u32
    mov edi, 0x50; call x32_u8
    mov edi, WIN_IAT_CREATE_FILE_A; call x32_emit_call_iat
    mov edi, 0x83; call x32_u8; mov edi, 0xF8; call x32_u8; mov edi, 0xFF; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # [7] je err
    mov edi, 0x89; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, 0x31; call x32_u8; mov edi, 0xFF; call x32_u8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3B; call x32_u8; mov edi, 0x7D; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x83; call x32_emit_jcc_ph; push rax   # [8] jae wdone
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x8D; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xEC; call x32_u8
    mov edi, 0x50; call x32_u8
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x29; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x50; call x32_u8
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xFC; call x32_u8
    mov edi, 0x01; call x32_u8; mov edi, 0xF8; call x32_u8
    mov edi, 0x50; call x32_u8
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, WIN_IAT_WRITE_FILE; call x32_emit_call_iat
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; push rax   # [9] je werr
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xEC; call x32_u8
    mov edi, 0x01; call x32_u8; mov edi, 0xC7; call x32_u8
    call x32_emit_jmp_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    pop r13                                         # [9]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [8]
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0x89; call x32_u8; mov edi, 0xF8; call x32_u8
    call x32_emit_jmp_ph; push rax                  # [10] jmp ret
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [9]
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    # err:
    pop r15                                         # [10]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [7]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [2]
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    # ret:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [10]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32       # [6]
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8
    mov edi, 0xC9; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_FS_EXISTS(eax=path) -> eax=0/1 ---
.Lx32h_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .Lx32h_fsrm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x53; call x32_u8                             # push ebx
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = path
    mov edi, 0x31; call x32_u8; mov edi, 0xC9; call x32_u8 # ecx = 0 (F_OK)
    xor edi, edi; mov esi, 33; call x32_emit_mov_imm       # SYS_access = 33
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x94; call x32_u8; mov edi, 0xC0; call x32_u8 # sete al
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8 # movzx eax, al
    mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8
    jmp .Lx32h_fsrm
1:  mov edi, 0x50; call x32_u8
    mov edi, WIN_IAT_GET_FILE_ATTR; call x32_emit_call_iat
    mov edi, 0x83; call x32_u8; mov edi, 0xF8; call x32_u8; mov edi, 0xFF; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x95; call x32_u8; mov edi, 0xC0; call x32_u8 # setne al
    mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0xC3; call x32_u8

    # --- HELPER_FS_REMOVE(eax=path, edx=out_res) -> eax=out_res ---
.Lx32h_fsrm:
    bt rbx, HELPER_FS_REMOVE; jnc .Lx32h_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD6; call x32_u8 # esi = out_res
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = path
    xor edi, edi; mov esi, 10; call x32_emit_mov_imm       # SYS_unlink = 10
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x98; call x32_u8; mov edi, 0xC0; call x32_u8 # sets al
    jmp 2f
1:  mov edi, 0x50; call x32_u8
    mov edi, WIN_IAT_DELETE_FILE_A; call x32_emit_call_iat
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x94; call x32_u8; mov edi, 0xC0; call x32_u8 # sete al
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0x06; call x32_u8 # [esi] = tag
    mov edi, 0x89; call x32_u8; mov edi, 0xF0; call x32_u8 # eax = out_res
    mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_FS_PATH_OP(eax=path, edx=out_res, ecx=op: 0=mkdir, 3=chdir) ---
.Lx32h_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .Lx32h_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xD6; call x32_u8 # esi = out_res
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je 1f
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = path
    mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8 # test ecx, ecx
    mov edi, 0x85; call x32_emit_jcc_ph; push rax          # jnz chdir
    mov edi, 1; mov esi, 0755; call x32_emit_mov_imm       # ecx = 0755
    xor edi, edi; mov esi, 39; call x32_emit_mov_imm       # SYS_mkdir = 39
    call x32_emit_jmp_ph; push rax
    pop rcx; pop rdi; push rcx
    mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, 12; call x32_emit_mov_imm       # SYS_chdir = 12
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x98; call x32_u8; mov edi, 0xC0; call x32_u8
    jmp 2f
1:  mov edi, 0x85; call x32_u8; mov edi, 0xC9; call x32_u8 # test ecx, ecx
    mov edi, 0x85; call x32_emit_jcc_ph; push rax
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8  # NULL
    mov edi, 0x50; call x32_u8                             # path
    mov edi, WIN_IAT_CREATE_DIR_A; call x32_emit_call_iat
    call x32_emit_jmp_ph; push rax
    pop rcx; pop rdi; push rcx
    mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x50; call x32_u8                             # path
    mov edi, WIN_IAT_SET_CUR_DIR_A; call x32_emit_call_iat
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x0F; call x32_u8; mov edi, 0x94; call x32_u8; mov edi, 0xC0; call x32_u8
2:  mov edi, 0x0F; call x32_u8; mov edi, 0xB6; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0x06; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xF0; call x32_u8
    mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8

    # --- HELPER_OS_EXEC(eax=cmd) -> eax=exit_code ---
.Lx32h_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lx32h_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; je .Lx32h_win_osexec
    # Linux i386: fork(2), child execve("/bin/sh", argv, NULL)(11), parent wait4(114)
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xC6; call x32_u8 # esi = cmd
    xor edi, edi; mov esi, 2; call x32_emit_mov_imm        # SYS_fork = 2
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x88; call x32_emit_jcc_ph; push rax          # [1] js err
    mov edi, 0x85; call x32_emit_jcc_ph; push rax          # [2] jnz parent
    # child: push 0; push cmd; push "-c"; push "/bin/sh"
    lea rdi, [rip + .Lx32_s_sh]; mov esi, 7; call x32_add_rodata; mov r13d, eax
    lea rdi, [rip + .Lx32_s_dashc]; mov esi, 2; call x32_add_rodata; mov r14d, eax
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8  # push 0
    mov edi, 0x56; call x32_u8                             # push cmd
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r14d; call x32_emit_mov_abs; mov edi, 0x50; call x32_u8
    xor edi, edi; mov esi, PATCH_RODATA; mov edx, r13d; call x32_emit_mov_abs; mov edi, 0x50; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = "/bin/sh"
    mov edi, 0x89; call x32_u8; mov edi, 0xE1; call x32_u8 # ecx = esp (argv)
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # edx = NULL
    xor edi, edi; mov esi, 11; call x32_emit_mov_imm       # SYS_execve = 11
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 3; mov esi, 127; call x32_emit_mov_imm        # ebx = 127
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm      # SYS_exit_group = 252
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [2]
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8  # status slot on stack
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = pid
    mov edi, 0x89; call x32_u8; mov edi, 0xE1; call x32_u8 # ecx = &status
    mov edi, 0x31; call x32_u8; mov edi, 0xD2; call x32_u8 # edx = 0
    mov edi, 0x31; call x32_u8; mov edi, 0xF6; call x32_u8 # esi = 0
    xor edi, edi; mov esi, 114; call x32_emit_mov_imm      # SYS_wait4 = 114
    mov edi, 0xCD; call x32_u8; mov edi, 0x80; call x32_u8
    mov edi, 0x58; call x32_u8                             # pop eax (status)
    mov edi, 0xC1; call x32_u8; mov edi, 0xE8; call x32_u8; mov edi, 8; call x32_u8 # shr eax, 8
    mov edi, 0x25; call x32_u8; mov edi, 0xFF; call x32_u32
    call x32_emit_jmp_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32 # [1]
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8; mov edi, 0xC3; call x32_u8
    jmp .Lx32h_done

.Lx32h_win_osexec:
    # Windows x86 PE32 CreateProcessA(NULL, "cmd.exe /c "+cmd, ...)
    # Frame: [ebp-68]=STARTUPINFOA(68B), [ebp-84]=PROCESS_INFO(16B), [ebp-88]=code, [ebp-600]=cmdline(512B)
    mov edi, 0x55; call x32_u8; mov edi, 0x89; call x32_u8; mov edi, 0xE5; call x32_u8
    mov edi, 0x81; call x32_u8; mov edi, 0xEC; call x32_u8; mov edi, 608; call x32_u32
    mov edi, 0x53; call x32_u8; mov edi, 0x56; call x32_u8; mov edi, 0x57; call x32_u8
    mov edi, 0x89; call x32_u8; mov edi, 0xC3; call x32_u8 # ebx = cmd
    # Zero [ebp-88..ebp)
    mov edi, 0x8D; call x32_u8; mov edi, 0x7D; call x32_u8; mov edi, 0xA8; call x32_u8 # lea edi, [ebp-88]
    mov edi, 1; mov esi, 22; call x32_emit_mov_imm
    mov edi, 0x31; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0xFC; call x32_u8; mov edi, 0xF3; call x32_u8; mov edi, 0xAB; call x32_u8 # rep stosd
    # Build "cmd.exe /c " + cmd at [ebp-600]
    lea rdi, [rip + .Lx32_s_cmd]; mov esi, 11; call x32_add_rodata
    mov edi, 6; mov esi, PATCH_RODATA; mov edx, eax; call x32_emit_mov_abs # esi = "cmd.exe /c "
    mov edi, 0x8D; call x32_u8; mov edi, 0xBD; call x32_u8; mov edi, -600; call x32_u32 # lea edi, [ebp-600]
    mov edi, 1; mov esi, 11; call x32_emit_mov_imm
    mov edi, 0xF3; call x32_u8; mov edi, 0xA4; call x32_u8 # rep movsb
    mov edi, 0x89; call x32_u8; mov edi, 0xDE; call x32_u8 # esi = cmd
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xAC; call x32_u8                             # lodsb
    mov edi, 0xAA; call x32_u8                             # stosb
    mov edi, 0x84; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x85; call x32_emit_jcc_ph; mov edi, eax; mov esi, r13d; call x32_patch_rel32
    # STARTUPINFOA.cb = 68 at [ebp-68]
    mov edi, 0xC7; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xBC; call x32_u8; mov edi, 68; call x32_u32
    # CreateProcessA(0, &cmdline, 0, 0, 0, 0, 0, 0, &si, &pi) (stdcall right-to-left)
    mov edi, 0x8D; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xAC; call x32_u8; mov edi, 0x50; call x32_u8 # &pi (-84)
    mov edi, 0x8D; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xBC; call x32_u8; mov edi, 0x50; call x32_u8 # &si (-68)
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, 0x8D; call x32_u8; mov edi, 0x85; call x32_u8; mov edi, -600; call x32_u32; mov edi, 0x50; call x32_u8
    mov edi, 0x6A; call x32_u8; xor edi, edi; call x32_u8
    mov edi, WIN_IAT_CREATE_PROC_A; call x32_emit_call_iat
    mov edi, 0x85; call x32_u8; mov edi, 0xC0; call x32_u8
    mov edi, 0x84; call x32_emit_jcc_ph; mov r13, rax      # je err
    mov edi, 0x6A; call x32_u8; mov edi, 0xFF; call x32_u8 # INFINITE (-1)
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xAC; call x32_u8 # pi.hProcess
    mov edi, WIN_IAT_WAIT_SINGLE; call x32_emit_call_iat
    mov edi, 0x8D; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xA8; call x32_u8; mov edi, 0x50; call x32_u8 # &code
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xAC; call x32_u8
    mov edi, WIN_IAT_GET_EXIT_CODE; call x32_emit_call_iat
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xAC; call x32_u8
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0xFF; call x32_u8; mov edi, 0x75; call x32_u8; mov edi, 0xB0; call x32_u8 # pi.hThread
    mov edi, WIN_IAT_CLOSE_HANDLE; call x32_emit_call_iat
    mov edi, 0x8B; call x32_u8; mov edi, 0x45; call x32_u8; mov edi, 0xA8; call x32_u8 # eax = code
    call x32_emit_jmp_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xor edi, edi; mov esi, -1; call x32_emit_mov_imm
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    mov edi, 0x5F; call x32_u8; mov edi, 0x5E; call x32_u8; mov edi, 0x5B; call x32_u8
    mov edi, 0xC9; call x32_u8; mov edi, 0xC3; call x32_u8

.Lx32h_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

SEC_RODATA
.Lx32_s_main:   .asciz "main"
.Lx32_s_true:   .asciz "true"
.Lx32_s_false:  .asciz "false"
.Lx32_s_empty:  .asciz ""
.Lx32_s_sh:     .asciz "/bin/sh"
.Lx32_s_dashc:  .asciz "-c"
.Lx32_s_cmd:    .asciz "cmd.exe /c "
.Lx32_s_trap:   .asciz "runtime error\n"
.Lx32_s_nop:    .asciz "nop"
.Lx32_s_pause:  .asciz "pause"
.Lx32_s_mfence: .asciz "mfence"
.Lx32_s_hlt:    .asciz "hlt"
.Lx32_s_cli:    .asciz "cli"
.Lx32_s_sti:    .asciz "sti"
.Lx32_e_nomain: .asciz "error[E0501]: no 'main' function found for x86 32-bit target\n"
.Lx32_ty_size:
    # 0=VOID,1=I64,2=STR,3=BOOL,4=PTR,5=I8,6=I16,7=I32,8=U8,9=U16,10=U32,11=U64,12=F32,13=F64
    .byte 0, 4, 4, 1, 4, 1, 2, 4, 1, 2, 4, 4, 4, 4, 0, 0
