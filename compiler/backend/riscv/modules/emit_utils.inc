# compiler/backend/riscv/modules/emit_utils.inc — Low-level RV64 instruction & reg utils

# --- Low-Level RV64 Instruction Emitters ---

# rv_emit32(edi=insn)
.global riscv_emit32
riscv_emit32:
rv_emit32:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

# rv_add_rodata(rdi=ptr, rsi=len) -> rax (offset in g_rodata_buf, NUL-terminated)
rv_add_rodata:
    push rbx
    push r12
    push r13
    mov r13, rdi
    mov r12, rsi
    mov rbx, qword ptr [rip + g_rodata_len]
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rdi, [rax + rbx]
    mov rsi, r13
    mov rdx, r12
    call mem_copy
    mov rax, qword ptr [rip + g_rodata_buf]
    lea rcx, [rbx + r12]
    mov byte ptr [rax + rcx], 0
    inc rcx
    mov qword ptr [rip + g_rodata_len], rcx
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

# rv_r(edi=op, esi=f3, edx=f7, ecx=rd, r8d=rs1, r9d=rs2)
rv_r:
    shl edx, 25
    shl r9d, 20
    shl r8d, 15
    shl esi, 12
    shl ecx, 7
    or edi, edx
    or edi, r9d
    or edi, r8d
    or edi, esi
    or edi, ecx
    jmp rv_emit32

# rv_i(edi=op, esi=f3, edx=rd, ecx=rs1, r8d=imm12)
rv_i:
    and r8d, 0xFFF
    shl r8d, 20
    shl ecx, 15
    shl esi, 12
    shl edx, 7
    or edi, r8d
    or edi, ecx
    or edi, esi
    or edi, edx
    jmp rv_emit32

# rv_s(edi=op, esi=f3, edx=rs1, ecx=rs2, r8d=imm12)
rv_s:
    mov eax, r8d
    and eax, 0x1F
    shl eax, 7
    or edi, eax
    mov eax, r8d
    shr eax, 5
    and eax, 0x7F
    shl eax, 25
    or edi, eax
    shl ecx, 20
    shl edx, 15
    shl esi, 12
    or edi, ecx
    or edi, edx
    or edi, esi
    jmp rv_emit32

# rv_u(edi=op, esi=rd, edx=imm20_shifted_or_top20): top 20 bits in edx[31:12]
rv_u:
    and edx, 0xFFFFF000
    shl esi, 7
    or edi, edx
    or edi, esi
    jmp rv_emit32

# Both XLENs encode a signed 21-bit, even byte displacement. Check before
# splitting it into fields so an oversized jump cannot wrap backwards.
.global riscv_encode_jal
riscv_encode_jal:                               # edi = rd, esi = target - pc
    lea eax, [esi + 0x100000]
    cmp eax, 0x200000
    jae .Lrv_bad_jump
    test esi, 1
    jnz .Lrv_bad_jump
    mov eax, esi
    shr eax, 20
    and eax, 1
    shl eax, 31
    mov ecx, esi
    shr ecx, 1
    and ecx, 0x3FF
    shl ecx, 21
    or eax, ecx
    mov ecx, esi
    shr ecx, 11
    and ecx, 1
    shl ecx, 20
    or eax, ecx
    mov ecx, esi
    and ecx, 0xFF000
    or eax, ecx
    shl edi, 7
    or eax, edi
    or eax, 0x6F
    ret

.Lrv_bad_jump:
    cmp qword ptr [rip + g_err_count], 0
    jne 1f
    mov edi, STDERR_FD
    lea rsi, [rip + .Lrv_jump_err]
    call write_cstr
    inc qword ptr [rip + g_err_count]
1:  mov eax, 0x0000006F                         # placeholder, build will fail
    ret

# rv_patch_j(edi=code_off, esi=target_off): patches J-type jal keeping its original rd
rv_patch_j:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rax + rdi]
    shr ecx, 7
    and ecx, 0x1F                               # original rd
    sub esi, edi                                # rel = target - pc
    push rdi
    mov edi, ecx
    call riscv_encode_jal
    pop rdi
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], eax
    ret

# Chain switch and try exits in the code buffer. Each pending jal
# temporarily holds the previous exit's code offset (-1 ends the list).
# Both RISC-V targets emit the same 32-bit jal x0 instruction.
.global riscv_link_exit
riscv_link_exit:                                # rdi = address of list head
    mov ecx, dword ptr [rdi]
    mov eax, dword ptr [rip + g_code_len]
    mov dword ptr [rdi], eax
    mov edi, ecx
    jmp rv_emit32

.global riscv_patch_exits
riscv_patch_exits:                              # edi = head, target = current pc
    push rbx
    mov ebx, edi
1:  cmp ebx, -1; je 2f
    xor edi, edi
    mov esi, dword ptr [rip + g_code_len]; sub esi, ebx
    call riscv_encode_jal
    mov rcx, qword ptr [rip + g_code_buf]
    mov edx, dword ptr [rcx + rbx]
    mov dword ptr [rcx + rbx], eax
    mov ebx, edx; jmp 1b
2:  pop rbx; ret

# rv_emit_j_ph() -> rax (code_off of `jal x0, 0`)
rv_emit_j_ph:
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x0000006F
    call rv_emit32
    pop rax
    ret

# rv_emit_b_long(edi=funct3, esi=rs1, edx=rs2) -> rax (code_off of jal placeholder)
# Emits `b<!cond> rs1, rs2, +8; jal x0, target` (±1 MiB range!)
rv_emit_b_long:
    xor edi, 1                                  # invert branch condition
    shl edx, 20
    shl esi, 15
    shl edi, 12
    or edi, edx
    or edi, esi
    or edi, 0x0463                              # imm=+8, opcode=0x63
    call rv_emit32
    jmp rv_emit_j_ph

# rv_emit_b_short(edi=funct3, esi=rs1, edx=rs2, ecx=byte_off)
rv_emit_b_short:
    mov eax, ecx
    shr eax, 12
    and eax, 1
    shl eax, 31
    mov r8d, ecx
    shr r8d, 5
    and r8d, 0x3F
    shl r8d, 25
    or eax, r8d
    mov r8d, ecx
    and r8d, 0x1E
    shl r8d, 7
    or eax, r8d
    mov r8d, ecx
    shr r8d, 11
    and r8d, 1
    shl r8d, 7
    or eax, r8d
    shl edx, 20
    shl esi, 15
    shl edi, 12
    or edi, edx
    or edi, esi
    or edi, eax
    or edi, 0x63
    jmp rv_emit32

# rv_emit_call_helper(edi=helper_id)
rv_emit_call_helper:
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
    mov edi, 0x00000F97                         # auipc t6, 0 (±2 GiB range!)
    call rv_emit32
    mov edi, 0x000F80E7                         # jalr ra, t6, 0
    call rv_emit32
    pop rdi
    mov esi, PATCH_HELPER
    mov edx, ebx
    call patch_add_plain
    pop rbx
    ret

# rv_emit_adr(edi=rd, esi=patch_kind, edx=target)
# Emits 2 insns: `auipc rd, 0; addi rd, rd, 0` patched with hi20/lo12
rv_emit_adr:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x17                               # auipc rd, 0
    mov esi, ebx
    xor edx, edx
    call rv_u
    mov edi, 0x13                               # addi rd, rd, 0
    xor esi, esi
    mov edx, ebx
    mov ecx, ebx
    xor r8d, r8d
    call rv_i
    pop rdi
    mov esi, r12d
    mov edx, r13d
    call patch_add_plain
    pop r13
    pop r12
    pop rbx
    ret

# rv_li(edi=rd, rsi=imm64): loads any 64-bit signed/unsigned immediate into x<rd>
rv_li:
    push rbx
    push r12
    mov ebx, edi
    mov r12, rsi
    # Case 1: fits signed 12-bit (-2048 .. 2047)
    cmp r12, -2048
    jl .Lrvli_chk32
    cmp r12, 2047
    jg .Lrvli_chk32
    mov edi, 0x13; xor esi, esi; mov edx, ebx; xor ecx, ecx; mov r8d, r12d
    call rv_i                                   # addi rd, x0, imm12
    jmp .Lrvli_done
.Lrvli_chk32:
    # Case 2: fits signed 32-bit without hi20 overflow (-0x80000000 .. 0x7FFFF7FF)
    mov rax, -0x80000000
    cmp r12, rax
    jl .Lrvli_64
    mov rax, 0x7FFFF7FF
    cmp r12, rax
    jg .Lrvli_64
    lea eax, [r12d + 0x800]
    and eax, 0xFFFFF000
    mov edi, 0x37; mov esi, ebx; mov edx, eax
    call rv_u                                   # lui rd, hi20
    mov eax, r12d
    and eax, 0xFFF
    test eax, eax
    jz .Lrvli_done
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, ebx; mov r8d, eax
    call rv_i                                   # addi rd, rd, lo12
    jmp .Lrvli_done
.Lrvli_64:
    # General 64-bit: top 9 signed bits + 5 chunks of 11 unsigned bits
    push r12                                    # save full 64-bit imm on stack
    mov rax, r12
    sar rax, 55
    mov edi, 0x13; xor esi, esi; mov edx, ebx; xor ecx, ecx; mov r8d, eax
    call rv_i                                   # addi rd, x0, top9
    mov r12d, 44
.Lrvli_64_loop:
    mov edi, 0x13; mov esi, 1; mov edx, ebx; mov ecx, ebx; mov r8d, 11
    call rv_i                                   # slli rd, rd, 11
    mov rax, qword ptr [rsp]
    mov ecx, r12d
    shr rax, cl
    and eax, 0x7FF
    test eax, eax
    jz 1f
    mov edi, 0x13; mov esi, 6; mov edx, ebx; mov ecx, ebx; mov r8d, eax
    call rv_i                                   # ori rd, rd, chunk11
1:  sub r12d, 11
    jns .Lrvli_64_loop
    pop r12
.Lrvli_done:
    pop r12
    pop rbx
    ret

# rv_push_a0() / rv_pop(edi=rd): 16-byte aligned stack push/pop
rv_push_a0:
    RV_I 0x13, 0, RV_SP, RV_SP, -16  # addi sp, sp, -16
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_A0; xor r8d, r8d
    jmp rv_s                                    # sd a0, 0(sp)

rv_pop:
    push rdi
    mov edx, edi
    mov edi, 0x03; mov esi, 3; mov ecx, RV_SP; xor r8d, r8d
    call rv_i                                   # ld rd, 0(sp)
    pop rdi
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 16
    jmp rv_i                                    # addi sp, sp, 16

# rv_var_type(edi=var_id) -> eax
rv_var_type:
    mov rcx, qword ptr [rip + rv_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    ret

# rv_lea_var(edi=var_id, esi=rd): x<rd> = s0 - backend_var_off[var_id]
rv_lea_var:
    push rbx
    push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi                                # rd
    cmp r12d, -2048
    jl 3f
    mov edi, 0x13; xor esi, esi; mov edx, ebx; mov ecx, RV_S0; mov r8d, r12d
    call rv_i                                   # addi rd, s0, -off
    pop r12
    pop rbx
    ret
3:  mov edi, RV_T6
    movsxd rsi, r12d
    call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, ebx; mov r8d, RV_S0; mov r9d, RV_T6
    call rv_r                                   # add rd, s0, t6
    pop r12
    pop rbx
    ret

# rv_load_var(edi=var_id, esi=rd): x<rd> = [s0 - off]
rv_load_var:
    push rbx
    push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048
    jl 1f
    mov edi, 0x03; mov esi, 3; mov edx, ebx; mov ecx, RV_S0; mov r8d, r12d
    call rv_i                                   # ld rd, -off(s0)
    pop r12
    pop rbx
    ret
1:  mov edi, RV_T6
    movsxd rsi, r12d
    call rv_li
    RV_R 0x33, 0, 0, RV_T6, RV_S0, RV_T6
    mov edi, 0x03; mov esi, 3; mov edx, ebx; mov ecx, RV_T6; xor r8d, r8d
    call rv_i                                   # ld rd, 0(t6)
    pop r12
    pop rbx
    ret

# rv_store_var(edi=var_id, esi=rs): [s0 - off] = x<rs>
rv_store_var:
    push rbx
    push r12
    lea rax, [rip + backend_var_off]
    mov r12d, dword ptr [rax + rdi * 4]
    neg r12d
    mov ebx, esi
    cmp r12d, -2048
    jl 1f
    mov edi, 0x23; mov esi, 3; mov edx, RV_S0; mov ecx, ebx; mov r8d, r12d
    call rv_s                                   # sd rs, -off(s0)
    pop r12
    pop rbx
    ret
1:  mov edi, RV_T6
    movsxd rsi, r12d
    call rv_li
    RV_R 0x33, 0, 0, RV_T6, RV_S0, RV_T6
    mov edi, 0x23; mov esi, 3; mov edx, RV_T6; mov ecx, ebx; xor r8d, r8d
    call rv_s                                   # sd rs, 0(t6)
    pop r12
    pop rbx
    ret

# rv_set_loc(rdi=node_ptr) / rv_set_loc_tok(edi=tok_idx)
rv_set_loc:
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
rv_set_loc_tok:
    cmp edi, 0
    jl 1f
    mov eax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LINE]
    cmp ecx, TRAP_LINE_MAX
    jbe 2f
    mov ecx, TRAP_LINE_MAX
2:  shl ecx, 12
    mov edx, dword ptr [rax + TOK_OFF_COL]
    cmp edx, 0xFFF
    jbe 3f
    mov edx, 0xFFF
3:  or ecx, edx
    mov dword ptr [rip + rv_trap_loc], ecx
1:  ret

# rv_record_trap(edi=jal_off, esi=trap_kind)
rv_record_trap:
    mov rax, qword ptr [rip + rv_trap_cnt]
    mov r8, rax
    inc rax
    mov qword ptr [rip + rv_trap_cnt], rax
    shl r8, 4
    mov r9, qword ptr [rip + rv_trap_tab]
    add r9, r8
    mov dword ptr [r9 + 0], edi
    lea eax, [esi - 1]
    shl eax, TRAP_KIND_SHIFT
    cmp qword ptr [rip + g_release], 0
    je 1f
    or eax, TRAP_REL_FLAG
    or eax, dword ptr [rip + rv_fn_loc]
    jmp 2f
1:  or eax, dword ptr [rip + rv_trap_loc]
2:  mov dword ptr [r9 + 4], eax
    # A full table needs a new batch. Skip over the trap handlers on the
    # normal path and patch every pending jump before reusing the table.
    cmp qword ptr [rip + rv_trap_cnt], RV_MAX_TRAPS
    jb 9f
    call rv_emit_j_ph; push rax
    call rv_flush_traps
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; jmp rv_patch_j
9:  ret

# rv_emit_b_trap(edi=funct3, esi=rs1, edx=rs2, ecx=trap_kind)
rv_emit_b_trap:
    push rcx
    call rv_emit_b_long
    pop rsi
    mov edi, eax
    jmp rv_record_trap

# rv_flush_traps()
rv_flush_traps:
    push rbx
    push r12
    push r13
    mov r12, qword ptr [rip + rv_trap_cnt]
    test r12, r12
    jz .Lrvft_done
    xor ebx, ebx
.Lrvft_loop:
    cmp rbx, r12
    jae .Lrvft_reset
    mov rax, rbx
    shl rax, 4
    mov r13, qword ptr [rip + rv_trap_tab]
    add r13, rax
    mov edi, dword ptr [r13 + 0]
    mov rsi, qword ptr [rip + g_code_len]
    call rv_patch_j
    mov edi, RV_A0
    mov esi, dword ptr [r13 + 4]
    call rv_li
    mov edi, HELPER_TRAP
    call rv_emit_call_helper
    inc rbx
    jmp .Lrvft_loop
.Lrvft_reset:
    mov qword ptr [rip + rv_trap_cnt], 0
.Lrvft_done:
    pop r13
    pop r12
    pop rbx
    ret

# rv_emit_wrap(edi=type): normalize a0 to narrow type width
rv_emit_wrap:
    cmp edi, TY_I8;  je 1f
    cmp edi, TY_I16; je 2f
    cmp edi, TY_I32; je 3f
    cmp edi, TY_U8;  je 4f
    cmp edi, TY_U16; je 5f
    cmp edi, TY_U32; je 6f
    ret
1:  RV_I 0x13, 1, RV_A0, RV_A0, 56 # slli a0, a0, 56
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0x438; jmp rv_i # srai a0, a0, 56
2:  RV_I 0x13, 1, RV_A0, RV_A0, 48
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0x430; jmp rv_i
3:  mov edi, 0x1B; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; jmp rv_i # addiw a0, a0, 0
4:  mov edi, 0x13; mov esi, 7; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0xFF; jmp rv_i # andi a0, a0, 0xFF
5:  RV_I 0x13, 1, RV_A0, RV_A0, 48
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 48; jmp rv_i # srli a0, a0, 48
6:  RV_I 0x13, 1, RV_A0, RV_A0, 32
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 32; jmp rv_i

# rv_emit_norm_check(edi=type): trap TRAP_OVERFLOW if a0 out of narrow type range
rv_emit_norm_check:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne rv_emit_wrap
    cmp edi, TY_I8; jb 9f
    cmp edi, TY_U32; ja 9f
    push rbx
    mov ebx, edi
    # Copy a0 -> t0, wrap t0, compare a0 != t0 -> trap
    RV_I 0x13, 0, RV_T0, RV_A0, 0
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_I16; je 2f
    cmp ebx, TY_I32; je 3f
    cmp ebx, TY_U8;  je 4f
    cmp ebx, TY_U16; je 5f
    # TY_U32
    RV_I 0x13, 1, RV_T0, RV_T0, 32
    RV_I 0x13, 5, RV_T0, RV_T0, 32
    jmp 7f
1:  RV_I 0x13, 1, RV_T0, RV_T0, 56
    RV_I 0x13, 5, RV_T0, RV_T0, 0x438
    jmp 7f
2:  RV_I 0x13, 1, RV_T0, RV_T0, 48
    RV_I 0x13, 5, RV_T0, RV_T0, 0x430
    jmp 7f
3:  RV_I 0x1B, 0, RV_T0, RV_T0, 0
    jmp 7f
4:  RV_I 0x13, 7, RV_T0, RV_T0, 0xFF
    jmp 7f
5:  RV_I 0x13, 1, RV_T0, RV_T0, 48
    RV_I 0x13, 5, RV_T0, RV_T0, 48
7:  mov edi, 1; mov esi, RV_A0; mov edx, RV_T0; mov ecx, TRAP_OVERFLOW # bne a0, t0, trap
    call rv_emit_b_trap
    pop rbx
9:  ret

# rv_emit_clamp(edi=type): saturate a0 into [g_ty_min[type], g_ty_max[type]] for narrow types
rv_emit_clamp:
    cmp edi, TY_I8; jb 9f
    cmp edi, TY_U32; ja 9f
    push rbx
    mov ebx, edi
    lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + rbx * 8]
    mov edi, RV_T0; call rv_li
    RV_B 5, RV_A0, RV_T0, 8 # bge a0, min, +8
    RV_I 0x13, 0, RV_A0, RV_T0, 0 # mv a0, min
    lea rax, [rip + g_ty_max]; mov rsi, qword ptr [rax + rbx * 8]
    mov edi, RV_T0; call rv_li
    RV_B 5, RV_T0, RV_A0, 8 # bge max, a0, +8
    RV_I 0x13, 0, RV_A0, RV_T0, 0 # mv a0, max
    pop rbx
9:  ret

# rv_emit_elem_addr(edi=base var_id, esi=arr_or_slice_or_vec_type, edx=1 to bounds-check)
# Input: a0 = index. Output: t2 = element address. Clobbers a1, a2, t0, t1, t2, t6.
rv_emit_elem_addr:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    movzx eax, r12b
    cmp eax, TY_SLICE_BASE
    jb .Lrvea_vec
    cmp eax, TY_ARRAY_BASE
    jb .Lrvea_slice

    # Fixed array [T; N]
    test r13d, r13d
    jz .Lrvea_arr_addr
    mov edi, RV_A2
    mov esi, r12d
    shr esi, 16                                 # N
    call rv_li
    RV_I 0x13, 0, RV_A1, RV_A0, 0 # a1 = idx
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A2; mov ecx, TRAP_INDEX # bgeu a0, a2, trap
    call rv_emit_b_trap
.Lrvea_arr_addr:
    mov edi, ebx
    mov esi, RV_T2
    call rv_lea_var
    jmp .Lrvea_scale

.Lrvea_vec:
    RV64_ADDI RV_A1, RV_A0, 0
    mov edi, ebx; call rv_emit_vec_addr
    test r13d, r13d; jz 1f
    RV64_LD RV_A2, RV_A0, 8
    mov edi, 7; mov esi, RV_A1; mov edx, RV_A2; mov ecx, TRAP_INDEX; call rv_emit_b_trap
1:  RV64_LD RV_T2, RV_A0, 0
    RV64_ADDI RV_A0, RV_A1, 0
    cmp r12b, TY_VEC_AGG; jne .Lrvea_scale
    mov edi, r12d; and edi, ~VMETA_BYREF; call ty_vec_elem
    mov edi, eax; call ty_agg_size; test eax, eax; jnz 2f
    mov eax, 8
2:  mov edi, RV_T0; mov esi, eax; call rv_li
    RV_R 0x33, 0, 1, RV_T0, RV_A0, RV_T0
    RV64_ADD RV_T2, RV_T2, RV_T0
    pop r13; pop r12; pop rbx; ret

.Lrvea_slice:
    test r13d, r13d
    jz .Lrvea_slice_ptr
    lea edi, [ebx + 1]
    mov esi, RV_A2
    call rv_load_var                            # a2 = len
    RV_I 0x13, 0, RV_A1, RV_A0, 0
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A2; mov ecx, TRAP_INDEX # bgeu a0, a2, trap
    call rv_emit_b_trap
.Lrvea_slice_ptr:
    mov edi, ebx
    mov esi, RV_T2
    call rv_load_var                            # t2 = ptr

.Lrvea_scale:
    movzx eax, r12b
    and eax, 15
    lea rcx, [rip + .Lrv_size_log]
    movzx r8d, byte ptr [rcx + rax]
    mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_A0; call rv_i # slli t0, a0, shift
    RV_R 0x33, 0, 0, RV_T2, RV_T2, RV_T0  # add t2, t2, t0
    pop r13
    pop r12
    pop rbx
    ret

# rv_load_t2(edi=elem_type): a0 = [t2]
rv_load_t2:
    mov esi, 3                                  # ld
    cmp edi, TY_I8;   jne 1f; mov esi, 0; jmp 8f # lb
1:  cmp edi, TY_I16;  jne 2f; mov esi, 1; jmp 8f # lh
2:  cmp edi, TY_I32;  jne 3f; mov esi, 2; jmp 8f # lw
3:  cmp edi, TY_U8;   je  4f
    cmp edi, TY_BOOL; jne 5f
4:  mov esi, 4; jmp 8f                           # lbu
5:  cmp edi, TY_U16;  jne 6f; mov esi, 5; jmp 8f # lhu
6:  cmp edi, TY_U32;  je  7f
    cmp edi, TY_F32;  jne 8f
7:  mov esi, 6                                   # lwu
8:  mov edi, 0x03; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d
    jmp rv_i

# rv_store_t2(edi=elem_type): [t2] = a0
rv_store_t2:
    mov esi, 3                                  # sd
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    cmp edi, TY_I32;  je 3f
    cmp edi, TY_U32;  je 3f
    cmp edi, TY_F32;  je 3f
    jmp 8f
1:  mov esi, 0; jmp 8f                           # sb
2:  mov esi, 1; jmp 8f                           # sh
3:  mov esi, 2                                   # sw
8:  mov edi, 0x23; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d
    jmp rv_s

# rv_emit_agg_copy(edi=byte_size multiple of 8): copies [a1] -> [a2] using t0, t1
rv_emit_agg_copy:
    push rbx
    mov ebx, edi
    shr ebx, 3
    mov edi, RV_T0; mov esi, ebx; call rv_li
    # loop: ld t1, 0(a1); sd t1, 0(a2); addi a1, a1, 8; addi a2, a2, 8; addi t0, t0, -1; bne t0, x0, -20
    WORDS
    RV_I 0x03, 3, RV_T1, RV_A1, 0
    RV_S 0x23, 3, RV_A2, RV_T1, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 8
    RV_I 0x13, 0, RV_A2, RV_A2, 8
    RV_I 0x13, 0, RV_T0, RV_T0, -1
    RV_B 1, RV_T0, RV_ZERO, -20
    WORDS_END
    pop rbx
    ret

# Move a 24-byte collection descriptor from [a1] to [a2] and zero [a1].
# If edi != 0, first free [a2] (skipping everything on self-assignment).
rv_emit_col_move:
    test edi, edi; jz 1f
    mov edi, 0; mov esi, RV_A1; mov edx, RV_A2; call rv_emit_b_long; push rax
    WORDS
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_A1, RV_SP, 0
    RV64_SD RV_A2, RV_SP, 8
    RV64_ADDI RV_A0, RV_A2, 0
    WORDS_END
    mov edi, HELPER_VEC_FREE; call rv_emit_call_helper
    WORDS
    RV64_LD RV_A1, RV_SP, 0
    RV64_LD RV_A2, RV_SP, 8
    RV64_ADDI RV_SP, RV_SP, 16
    RV64_LD RV_T0, RV_A1, 0
    RV64_LD RV_T1, RV_A1, 8
    RV64_LD RV_T2, RV_A1, 16
    RV64_SD RV_T0, RV_A2, 0
    RV64_SD RV_T1, RV_A2, 8
    RV64_SD RV_T2, RV_A2, 16
    RV64_SD RV_ZERO, RV_A1, 0
    RV64_SD RV_ZERO, RV_A1, 8
    RV64_SD RV_ZERO, RV_A1, 16
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; jmp rv_patch_j
1:
    WORDS
    RV64_LD RV_T0, RV_A1, 0
    RV64_LD RV_T1, RV_A1, 8
    RV64_LD RV_T2, RV_A1, 16
    RV64_SD RV_T0, RV_A2, 0
    RV64_SD RV_T1, RV_A2, 8
    RV64_SD RV_T2, RV_A2, 16
    RV64_SD RV_ZERO, RV_A1, 0
    RV64_SD RV_ZERO, RV_A1, 8
    RV64_SD RV_ZERO, RV_A1, 16
    WORDS_END
    ret

# rv_res_col_mask(edi=type) -> eax: bit 0 = ok_ty is collection, bit 1 = err_ty is collection
rv_res_col_mask:
    movzx ecx, dil
    xor eax, eax
    cmp ecx, TY_RES_BASE; jb 9f
    cmp ecx, TY_STRUCT_BASE; jae 9f
    sub ecx, TY_RES_BASE
    shl rcx, RES_SHIFT
    lea rdx, [rip + g_results]
    movzx esi, byte ptr [rdx + rcx + RES_OFF_OK_TY]
    cmp esi, TY_SB; jb 1f
    cmp esi, TY_SLICE_BASE; jae 1f
    or eax, 1
1:  movzx esi, byte ptr [rdx + rcx + RES_OFF_ERR_TY]
    cmp esi, TY_SB; jb 9f
    cmp esi, TY_SLICE_BASE; jae 9f
    or eax, 2
9:  ret

# rv_node_is_byref(rdi=node_idx) -> eax (1 if expr reads from a VMETA_BYREF var)
rv_node_is_byref:
1:  cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_TRY_OP; jne 2f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp 1b
2:  cmp ecx, NODE_IDENT; jne 9f
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    call rv_var_type
    test eax, VMETA_BYREF; jz 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# rv_emit_res_free(edi=mask): free active collection payload in Result at [a0]
rv_emit_res_free:
    cmp edi, 3; je 3f
    cmp edi, 1; jne 2f
    WORDS
    RV64_LD RV_T0, RV_A0, 0
    RV64_B 1, RV_T0, RV_ZERO, 16
    RV64_ADDI RV_A0, RV_A0, 8
    WORDS_END
    mov edi, HELPER_VEC_FREE; jmp rv_emit_call_helper
2:  WORDS
    RV64_LD RV_T0, RV_A0, 0
    RV64_B 0, RV_T0, RV_ZERO, 16
    RV64_ADDI RV_A0, RV_A0, 8
    WORDS_END
    mov edi, HELPER_VEC_FREE; jmp rv_emit_call_helper
3:  RV64_ADDI RV_A0, RV_A0, 8
    mov edi, HELPER_VEC_FREE; jmp rv_emit_call_helper

# rv_emit_drop_var(edi=var_id): free var if it owns a collection or Result<Collection>
rv_emit_drop_var:
    push rbx
    mov ebx, edi
    call rv_var_type
    test eax, VMETA_BYREF; jnz 9f
    movzx ecx, al
    cmp ecx, TY_SB; jb 1f
    cmp ecx, TY_SLICE_BASE; jae 1f
    mov edi, ebx; mov esi, RV_A0; call rv_lea_var
    mov edi, HELPER_VEC_FREE; call rv_emit_call_helper
    jmp 9f
1:  mov edi, eax; call rv_res_col_mask
    test eax, eax; jz 9f
    push rax
    mov edi, ebx; mov esi, RV_A0; call rv_lea_var
    pop rdi
    call rv_emit_res_free
9:  pop rbx
    ret

# Move a Result holding an owned collection from [a1] to [a2] and empty [a1]'s payload.
# edi=free_dst, esi=res_size (multiple of 8), edx=mask (1=ok, 2=err, 3=both).
rv_emit_res_move:
    push rbx; push r12; push r13
    mov ebx, esi
    mov r12d, edx
    mov r13, -1
    test edi, edi; jz 1f
    mov edi, 0; mov esi, RV_A1; mov edx, RV_A2; call rv_emit_b_long
    mov r13, rax
    WORDS
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_A1, RV_SP, 0
    RV64_SD RV_A2, RV_SP, 8
    RV64_ADDI RV_A0, RV_A2, 0
    WORDS_END
    mov edi, r12d; call rv_emit_res_free
    WORDS
    RV64_LD RV_A1, RV_SP, 0
    RV64_LD RV_A2, RV_SP, 8
    RV64_ADDI RV_SP, RV_SP, 16
    WORDS_END
1:  RV64_ADDI RV_T2, RV_A1, 0
    mov edi, ebx; call rv_emit_agg_copy
    cmp r12d, 3; je 3f
    cmp r12d, 1; jne 2f
    WORDS
    RV64_LD RV_T0, RV_T2, 0
    RV64_B 1, RV_T0, RV_ZERO, 16
    RV64_SD RV_ZERO, RV_T2, 8
    RV64_SD RV_ZERO, RV_T2, 16
    RV64_SD RV_ZERO, RV_T2, 24
    WORDS_END
    jmp 4f
2:  WORDS
    RV64_LD RV_T0, RV_T2, 0
    RV64_B 0, RV_T0, RV_ZERO, 16
    RV64_SD RV_ZERO, RV_T2, 8
    RV64_SD RV_ZERO, RV_T2, 16
    RV64_SD RV_ZERO, RV_T2, 24
    WORDS_END
    jmp 4f
3:  WORDS
    RV64_SD RV_ZERO, RV_T2, 8
    RV64_SD RV_ZERO, RV_T2, 16
    RV64_SD RV_ZERO, RV_T2, 24
    WORDS_END
4:  cmp r13, -1; je 5f
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
5:  pop r13; pop r12; pop rbx
    ret

# Assignment and return of a collection (or Result holding one) transfers ownership
# and frees the previous destination buffer. The source descriptor is emptied afterwards.
rv_emit_assign_copy:
    movzx eax, r14b
    cmp eax, TY_SB; jb 20f
    cmp eax, TY_SLICE_BASE; jae 20f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    test eax, eax; jnz 3f                      # borrowed sources need a clone
    mov edi, 1; jmp rv_emit_col_move
20: mov edi, r14d; call rv_res_col_mask
    test eax, eax; jz 2f
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_node_is_byref
    pop rdx
    test eax, eax; jnz 3f                      # borrowed Result<Collection> needs a clone
    mov edi, 1; mov esi, r13d; jmp rv_emit_res_move
2:  mov edi, r13d; jmp rv_emit_agg_copy
3:  mov rdi, r12; jmp backend_unsupported_expr

# rv_emit_agg_copy_bytes(edi=exact_bytes): copies [a1] -> [a2] byte-by-byte
rv_emit_agg_copy_bytes:
    push rbx
    mov ebx, edi
    mov edi, RV_T0; mov esi, ebx; call rv_li
    WORDS
    RV_I 0x03, 4, RV_T1, RV_A1, 0 # lbu t1, 0(a1)
    RV_S 0x23, 0, RV_A2, RV_T1, 0 # sb t1, 0(a2)
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    RV_I 0x13, 0, RV_A2, RV_A2, 1
    RV_I 0x13, 0, RV_T0, RV_T0, -1
    RV_B 1, RV_T0, RV_ZERO, -20
    WORDS_END
    pop rbx
    ret

