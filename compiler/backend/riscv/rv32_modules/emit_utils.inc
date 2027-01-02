# compiler/backend/riscv/rv32_modules/emit_utils.inc — Low-level RV32IM instruction emitters

# --- Low-Level RV32IM Instruction Emitters ---

r32_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

r32_add_rodata:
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

# r32_r(edi=op, esi=f3, edx=f7, ecx=rd, r8d=rs1, r9d=rs2)
r32_r:
    shl edx, 25; shl r9d, 20; shl r8d, 15; shl esi, 12; shl ecx, 7
    or edi, edx; or edi, r9d; or edi, r8d; or edi, esi; or edi, ecx
    jmp r32_emit32

# r32_i(edi=op, esi=f3, edx=rd, ecx=rs1, r8d=imm12)
r32_i:
    and r8d, 0xFFF; shl r8d, 20; shl ecx, 15; shl esi, 12; shl edx, 7
    or edi, r8d; or edi, ecx; or edi, esi; or edi, edx
    jmp r32_emit32

# r32_s(edi=op, esi=f3, edx=rs1, ecx=rs2, r8d=imm12)
r32_s:
    mov eax, r8d; and eax, 0x1F; shl eax, 7; or edi, eax
    mov eax, r8d; shr eax, 5; and eax, 0x7F; shl eax, 25; or edi, eax
    shl ecx, 20; shl edx, 15; shl esi, 12
    or edi, ecx; or edi, edx; or edi, esi
    jmp r32_emit32

# r32_u(edi=op, esi=rd, edx=top20)
r32_u:
    and edx, 0xFFFFF000; shl esi, 7; or edi, edx; or edi, esi
    jmp r32_emit32

r32_patch_j:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rax + rdi]
    shr ecx, 7; and ecx, 0x1F
    sub esi, edi
    push rdi
    mov edi, ecx
    call riscv_encode_jal
    pop rdi
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], eax
    ret

r32_emit_j_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x0000006F
    call r32_emit32
    pop rax
    ret

r32_emit_b_long:
    xor edi, 1
    shl edx, 20; shl esi, 15; shl edi, 12
    or edi, edx; or edi, esi; or edi, 0x0463
    call r32_emit32
    jmp r32_emit_j_ph

r32_emit_b_short:
    mov eax, ecx; shr eax, 12; and eax, 1; shl eax, 31
    mov r8d, ecx; shr r8d, 5; and r8d, 0x3F; shl r8d, 25; or eax, r8d
    mov r8d, ecx; and r8d, 0x1E; shl r8d, 7; or eax, r8d
    mov r8d, ecx; shr r8d, 11; and r8d, 1; shl r8d, 7; or eax, r8d
    shl edx, 20; shl esi, 15; shl edi, 12
    or edi, edx; or edi, esi; or edi, eax; or edi, 0x63
    jmp r32_emit32

r32_emit_call_helper:
    push rbx
    mov ebx, edi
    cmp ebx, 64; jae 1f
    mov eax, edi
    bts qword ptr [rip + g_used_helpers], rax
    jmp 2f
1:  mov ecx, ebx; sub ecx, 64; mov rax, 1; shl rax, cl
    or qword ptr [rip + g_used_helpers2], rax
2:  mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x00000F97                         # auipc t6, 0
    call r32_emit32
    mov edi, 0x000F80E7                         # jalr ra, t6, 0
    call r32_emit32
    pop rdi
    mov esi, PATCH_HELPER; mov edx, ebx; call patch_add_plain
    pop rbx
    ret

r32_emit_adr:
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi; mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x17; mov esi, ebx; xor edx, edx; call r32_u     # auipc rd, 0
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, ebx; xor r8d, r8d; call r32_i
    pop rdi
    mov esi, r12d; mov edx, r13d; call patch_add_plain
    pop r13; pop r12; pop rbx
    ret

# r32_li(edi=rd, esi=imm32): loads any 32-bit immediate into x<rd> in 1 or 2 insns
r32_li:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    cmp r12d, -2048
    jl 1f
    cmp r12d, 2047
    jg 1f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; xor ecx, ecx; mov r8d, r12d
    call r32_i                                  # addi rd, x0, imm12
    pop r12; pop rbx; ret
1:  lea eax, [r12d + 0x800]
    and eax, 0xFFFFF000
    mov edi, 0x37; mov esi, ebx; mov edx, eax
    call r32_u                                  # lui rd, hi20
    mov eax, r12d; and eax, 0xFFF
    test eax, eax; jz 2f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, ebx; mov r8d, eax
    call r32_i                                  # addi rd, rd, lo12
2:  pop r12; pop rbx; ret

# r32_li64(edi=lo_reg, esi=hi_reg, rdx=imm64)
r32_li64:
    push rbx; push r12
    mov ebx, esi; mov r12, rdx
    mov esi, r12d; call r32_li
    mov edi, ebx; mov rax, r12; shr rax, 32; mov esi, eax; call r32_li
    pop r12; pop rbx; ret

r32_is_64:
    cmp edi, TY_I64; je 1f
    cmp edi, TY_U64; je 1f
    xor eax, eax; ret
1:  mov eax, 1; ret

# r32_push_a0() / r32_pop(edi=rd): 16-byte aligned stack push/pop (4-byte sw/lw)
r32_push_a0:
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_A0; xor r8d, r8d; jmp r32_s

r32_push_a0a1:
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_S 0x23, 2, R32_SP, R32_A0, 0
    mov edi, 0x23; mov esi, 2; mov edx, R32_SP; mov ecx, R32_A1; mov r8d, 4; jmp r32_s

r32_pop:
    push rdi
    mov edx, edi
    mov edi, 0x03; mov esi, 2; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    pop rdi
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; jmp r32_i

r32_pop_pair:
    push rsi
    mov edx, edi
    mov edi, 0x03; mov esi, 2; mov ecx, R32_SP; xor r8d, r8d; call r32_i
    pop rdx
    mov edi, 0x03; mov esi, 2; mov ecx, R32_SP; mov r8d, 4; call r32_i
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_SP; mov r8d, 16; jmp r32_i

r32_var_type:
    mov rcx, qword ptr [rip + r32_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

r32_lea_var:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, R32_S0; mov r8d, r12d
    call r32_i
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, ebx; mov r8d, R32_S0; mov r9d, R32_T6
    call r32_r
    pop r12; pop rbx; ret

r32_load_var_off:
    push rbx; push r12
    mov r12d, edi; neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x03; mov esi, 2; mov edx, ebx; mov ecx, R32_S0; mov r8d, r12d
    call r32_i                                  # lw rd, -off(s0)
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    RV_R 0x33, 0, 0, R32_T6, R32_S0, R32_T6
    mov edi, 0x03; mov esi, 2; mov edx, ebx; mov ecx, R32_T6; xor r8d, r8d
    call r32_i
    pop r12; pop rbx; ret

r32_store_var_off:
    push rbx; push r12
    mov r12d, edi; neg r12d
    mov ebx, esi
    cmp r12d, -2048; jl 1f
    mov edi, 0x23; mov esi, 2; mov edx, R32_S0; mov ecx, ebx; mov r8d, r12d
    call r32_s                                  # sw rs, -off(s0)
    pop r12; pop rbx; ret
1:  mov edi, R32_T6; mov esi, r12d; call r32_li
    RV_R 0x33, 0, 0, R32_T6, R32_S0, R32_T6
    mov edi, 0x23; mov esi, 2; mov edx, R32_T6; mov ecx, ebx; xor r8d, r8d
    call r32_s
    pop r12; pop rbx; ret

r32_load_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp r32_load_var_off

r32_store_var:
    lea rax, [rip + backend_var_off]
    mov edi, dword ptr [rax + rdi * 4]
    jmp r32_store_var_off

r32_load_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call r32_load_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call r32_load_var_off
    pop r12; pop rbx; ret

r32_store_var64:
    push rbx; push r12
    lea rax, [rip + backend_var_off]
    mov ebx, dword ptr [rax + rdi * 4]
    mov r12d, edx
    mov edi, ebx; call r32_store_var_off
    lea edi, [ebx - 4]; mov esi, r12d; call r32_store_var_off
    pop r12; pop rbx; ret

r32_load_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call r32_is_64; test eax, eax; jz 1f
    mov edi, ebx; mov esi, R32_A0; mov edx, R32_A1; call r32_load_var64
    pop rbx; ret
1:  mov edi, ebx; mov esi, R32_A0; call r32_load_var
    pop rbx; ret

r32_store_var_typed:
    push rbx; mov ebx, edi
    mov edi, esi; call r32_is_64; test eax, eax; jz 1f
    mov edi, ebx; mov esi, R32_A0; mov edx, R32_A1; call r32_store_var64
    pop rbx; ret
1:  mov edi, ebx; mov esi, R32_A0; call r32_store_var
    pop rbx; ret

r32_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
r32_set_loc_tok:
    cmp edi, 0; jl 1f
    mov eax, edi; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    cmp ecx, TRAP_LINE_MAX; jbe 2f; mov ecx, TRAP_LINE_MAX
2:  shl ecx, 12
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp edx, 0xFFF; jbe 3f; mov edx, 0xFFF
3:  or ecx, edx
    mov dword ptr [rip + r32_trap_loc], ecx
1:  ret

r32_record_trap:
    mov rax, qword ptr [rip + r32_trap_cnt]
    mov r8, rax; inc rax; mov qword ptr [rip + r32_trap_cnt], rax
    shl r8, 4; mov r9, qword ptr [rip + r32_trap_tab]; add r9, r8
    mov dword ptr [r9 + 0], edi
    lea eax, [esi - 1]; shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0; je 1f
    or eax, TRAP_REL_FLAG; or eax, dword ptr [rip + r32_fn_loc]; jmp 2f
1:  or eax, dword ptr [rip + r32_trap_loc]
2:  mov dword ptr [r9 + 4], eax
    # Flush the batch before the next trap can overwrite or drop an entry.
    cmp qword ptr [rip + r32_trap_cnt], R32_MAX_TRAPS; jb 9f
    call r32_emit_j_ph; push rax
    call r32_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; jmp r32_patch_j
9:  ret

r32_emit_b_trap:
    push rcx
    call r32_emit_b_long
    pop rsi
    mov edi, eax
    jmp r32_record_trap

r32_flush_traps:
    push rbx; push r12; push r13
    mov r12, qword ptr [rip + r32_trap_cnt]
    test r12, r12; jz .Lr32ft_done
    xor ebx, ebx
.Lr32ft_loop:
    cmp rbx, r12; jae .Lr32ft_rst
    mov rax, rbx; shl rax, 4; mov r13, qword ptr [rip + r32_trap_tab]; add r13, rax
    mov edi, dword ptr [r13 + 0]
    mov rsi, qword ptr [rip + g_code_len]
    call r32_patch_j
    mov edi, R32_A0; mov esi, dword ptr [r13 + 4]; call r32_li
    mov edi, HELPER_TRAP; call r32_emit_call_helper
    inc rbx; jmp .Lr32ft_loop
.Lr32ft_rst:
    mov qword ptr [rip + r32_trap_cnt], 0
.Lr32ft_done:
    pop r13; pop r12; pop rbx
    ret

# r32_emit_wrap(edi=type): normalize 32-bit a0 to i8/i16/u8/u16
r32_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_U8;  je 3f
    cmp edi, TY_U16; je 4f
    ret
1:  RV_I 0x13, 1, R32_A0, R32_A0, 24
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0x418; jmp r32_i
2:  RV_I 0x13, 1, R32_A0, R32_A0, 16
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0x410; jmp r32_i
3:  mov edi, 0x13; mov esi, 7; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 0xFF; jmp r32_i
4:  RV_I 0x13, 1, R32_A0, R32_A0, 16
    mov edi, 0x13; mov esi, 5; mov edx, R32_A0; mov ecx, R32_A0; mov r8d, 16; jmp r32_i

r32_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne r32_emit_wrap
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 1f
    cmp edi, TY_U8;  je 1f
    cmp edi, TY_U16; je 1f
    ret
1:  push rbx
    mov ebx, edi
    RV_I 0x13, 0, R32_T0, R32_A0, 0
    cmp ebx, TY_I8;  je 2f
    cmp ebx, TY_I16; je 3f
    cmp ebx, TY_U8;  je 4f
    RV_I 0x13, 1, R32_T0, R32_T0, 16
    RV_I 0x13, 5, R32_T0, R32_T0, 16
    jmp 5f
2:  RV_I 0x13, 1, R32_T0, R32_T0, 24
    RV_I 0x13, 5, R32_T0, R32_T0, 0x418
    jmp 5f
3:  RV_I 0x13, 1, R32_T0, R32_T0, 16
    RV_I 0x13, 5, R32_T0, R32_T0, 0x410
    jmp 5f
4:  RV_I 0x13, 7, R32_T0, R32_T0, 0xFF
5:  mov edi, 1; mov esi, R32_A0; mov edx, R32_T0; mov ecx, TRAP_OVERFLOW
    call r32_emit_b_trap
    pop rbx; ret

r32_is_unsigned:
    xor eax, eax
    cmp edi, TY_U8; jb 1f
    cmp edi, TY_U64; ja 1f
    mov eax, 1
1:  ret

# r32_fix_shift_cnt(edi=op, esi=lhs_ty, rdx=rhs_node_idx, rcx=loc_node_ptr):
# align shift count width with LHS width right after emitting RHS into a0 (or a1:a0).
r32_fix_shift_cnt:
    cmp edi, TOK_SHL; je 1f
    cmp edi, TOK_SHR; jne 9f
1:  push rbx; push r12; push r13; push r14
    mov ebx, esi; mov r14, rcx
    mov rax, rdx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r12d, dword ptr [rax + NODE_OFF_TYPE]
    mov edi, ebx; call r32_is_64; mov r13d, eax
    mov edi, r12d; call r32_is_64
    cmp r13d, eax; je 8f
    test r13d, r13d; jz 2f
    # 64-bit value with narrower count: zero- or sign-extend count into a1
    mov edi, r12d; call r32_is_unsigned
    test eax, eax; jnz 3f
    RV_I 0x13, 5, R32_A1, R32_A0, 0x41F             # srai a1, a0, 31
    jmp 8f
3:  RV32_ADDI R32_A1, R32_ZERO, 0
    jmp 8f
2:  # Narrow value with 64-bit count: trap if high word != 0
    mov rdi, r14; call r32_set_loc
    mov edi, 1; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_SHIFT
    call r32_emit_b_trap
8:  pop r14; pop r13; pop r12; pop rbx
9:  ret

# r32_emit_elem_addr(edi=base var_id, esi=arr_or_slice_type, edx=1 to bounds-check, ecx=idx_is_64)
# Input: a0 (or a1:a0) = index. Output: t2 = element address.
r32_emit_elem_addr:
    push rbx; push r12; push r13; push r14
    mov ebx, edi; mov r12d, esi; mov r13d, edx; mov r14d, ecx
    test r13d, r13d; jz 0f
    test r14d, r14d; jz 0f
    mov edi, 1; mov esi, R32_A1; mov edx, R32_ZERO; mov ecx, TRAP_INDEX; call r32_emit_b_trap
0:  movzx eax, r12b
    cmp eax, TY_ARRAY_BASE; jb .Lr32ea_slice
    test r13d, r13d; jz .Lr32ea_arr
    mov edi, R32_A2; mov esi, r12d; shr esi, 16; call r32_li
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
.Lr32ea_arr:
    mov edi, ebx; mov esi, R32_T2; call r32_lea_var
    jmp .Lr32ea_scale
.Lr32ea_slice:
    test r13d, r13d; jz .Lr32ea_sptr
    lea edi, [ebx + 1]; mov esi, R32_A2; call r32_load_var
    mov edi, 7; mov esi, R32_A0; mov edx, R32_A2; mov ecx, TRAP_INDEX; call r32_emit_b_trap
.Lr32ea_sptr:
    mov edi, ebx; mov esi, R32_T2; call r32_load_var
.Lr32ea_scale:
    movzx eax, r12b; and eax, 15
    lea rcx, [rip + .Lr32_size_log]
    movzx r8d, byte ptr [rcx + rax]
    mov edi, 0x13; mov esi, 1; mov edx, R32_T0; mov ecx, R32_A0; call r32_i
    RV_R 0x33, 0, 0, R32_T2, R32_T2, R32_T0
    pop r14; pop r13; pop r12; pop rbx
    ret

r32_load_t2:
    cmp edi, TY_I64; je 9f
    cmp edi, TY_U64; je 9f
    mov esi, 2                                  # lw (default 32-bit)
    cmp edi, TY_I8;   jne 1f; mov esi, 0; jmp 8f # lb
1:  cmp edi, TY_I16;  jne 2f; mov esi, 1; jmp 8f # lh
2:  cmp edi, TY_U8;   je  3f
    cmp edi, TY_BOOL; jne 4f
3:  mov esi, 4; jmp 8f                           # lbu
4:  cmp edi, TY_U16;  jne 8f; mov esi, 5         # lhu
8:  mov edi, 0x03; mov edx, R32_A0; mov ecx, R32_T2; xor r8d, r8d
    jmp r32_i
9:  RV_I 0x03, 2, R32_A0, R32_T2, 0
    mov edi, 0x03; mov esi, 2; mov edx, R32_A1; mov ecx, R32_T2; mov r8d, 4; jmp r32_i

r32_store_t2:
    cmp edi, TY_I64; je 9f
    cmp edi, TY_U64; je 9f
    mov esi, 2                                  # sw
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    jmp 8f
1:  mov esi, 0; jmp 8f                           # sb
2:  mov esi, 1                                   # sh
8:  mov edi, 0x23; mov edx, R32_T2; mov ecx, R32_A0; xor r8d, r8d
    jmp r32_s
9:  RV_S 0x23, 2, R32_T2, R32_A0, 0
    mov edi, 0x23; mov esi, 2; mov edx, R32_T2; mov ecx, R32_A1; mov r8d, 4; jmp r32_s

# r32_copy_size(edi=type) -> eax=bytes in the value, zero for scalars.
# A nested struct can end immediately before another field. Its stack
# slot is rounded to eight bytes, but its inline representation is not.
r32_copy_size:
    cmp dil, TY_STRUCT_BASE; jb ty_agg_size
    jmp ty_exact_size

# r32_store_field(edi=type): store a0 into the field at t2.
# Aggregate expressions return an address. Copy the value it points to.
r32_store_field:
    push rdi
    call r32_copy_size
    pop rdi
    test eax, eax; jz r32_store_t2
    push rax
    RV32_ADDI R32_A1, R32_A0, 0
    RV32_ADDI R32_A2, R32_T2, 0
    pop rdi
    jmp r32_emit_copy_bytes

r32_emit_copy_bytes:
    push rbx
    mov ebx, edi
    mov edi, R32_T0; mov esi, ebx; call r32_li
    WORDS
    RV_I 0x03, 4, R32_T1, R32_A1, 0
    RV_S 0x23, 0, R32_A2, R32_T1, 0
    RV_I 0x13, 0, R32_A1, R32_A1, 1
    RV_I 0x13, 0, R32_A2, R32_A2, 1
    RV_I 0x13, 0, R32_T0, R32_T0, -1
    RV_B 1, R32_T0, R32_ZERO, -20
    WORDS_END
    pop rbx; ret

