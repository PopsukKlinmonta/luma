# compiler/backend/riscv/codegen.s - Pure x86_64 ASM -> Native RISC-V 64 (RV64IMFD) Codegen
# Emits direct RV64IMFD machine code for Linux RISC-V 64 static ELF64 (e_machine = 243).
# Enforces Luma runtime safety traps (overflow, bounds, div0, shift) with exit code 101.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ RV_MAX_VARS,   256
.equ RV_MAX_JUMPS,  256
.equ RV_MAX_TRAPS,  2048

# RV64 register indices
.equ RV_ZERO, 0
.equ RV_RA,   1
.equ RV_SP,   2
.equ RV_T0,   5
.equ RV_T1,   6
.equ RV_T2,   7
.equ RV_S0,   8
.equ RV_S1,   9
.equ RV_A0,   10
.equ RV_A1,   11
.equ RV_A2,   12
.equ RV_A3,   13
.equ RV_A4,   14
.equ RV_A5,   15
.equ RV_A6,   16
.equ RV_A7,   17
.equ RV_S2,   18
.equ RV_S3,   19
.equ RV_S4,   20
.equ RV_S5,   21
.equ RV_T3,   28
.equ RV_T4,   29
.equ RV_T5,   30
.equ RV_T6,   31

SEC_BSS
.p2align 3
rv_var_off:       .space RV_MAX_VARS * 4        # positive byte offset below s0 (fp)
rv_frame_sz:      .quad 0
rv_cur_vmeta:     .quad 0
rv_cur_fn_idx:    .quad 0
rv_fn_loc:        .quad 0
rv_trap_loc:      .quad 0
rv_loop_depth:    .quad 0
rv_brk_cnt:       .quad 0
rv_cnt_cnt:       .quad 0
rv_brk_offs:      .space RV_MAX_JUMPS * 4
rv_brk_depths:    .space RV_MAX_JUMPS * 4
rv_cnt_offs:      .space RV_MAX_JUMPS * 4
rv_cnt_depths:    .space RV_MAX_JUMPS * 4
rv_try_frame:     .quad 0
rv_trap_cnt:      .quad 0
rv_trap_tab:      .space RV_MAX_TRAPS * 16      # { jal_off(4), code(4), pad(8) }

SEC_TEXT

# --- Low-Level RV64 Instruction Emitters ---

# rv_emit32(edi=insn)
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

# rv_encode_jal(edi=rd, esi=rel_bytes) -> eax (encoded J-type jal)
rv_encode_jal:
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

# rv_patch_j(edi=code_off, esi=target_off): patches J-type jal keeping its original rd
rv_patch_j:
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, dword ptr [rax + rdi]
    shr ecx, 7
    and ecx, 0x1F                               # original rd
    sub esi, edi                                # rel = target - pc
    push rdi
    mov edi, ecx
    call rv_encode_jal
    pop rdi
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdi], eax
    ret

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
    mov edi, 0x000000EF                         # jal ra, 0
    call rv_emit32
    pop rdi
    mov esi, PATCH_HELPER
    mov edx, ebx
    xor ecx, ecx
    call patch_add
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
    xor ecx, ecx
    call patch_add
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
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16
    call rv_i                                   # addi sp, sp, -16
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

# rv_lea_var(edi=var_id, esi=rd): x<rd> = s0 - rv_var_off[var_id]
rv_lea_var:
    push rbx
    push r12
    lea rax, [rip + rv_var_off]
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
    lea rax, [rip + rv_var_off]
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
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T6; mov r8d, RV_S0; mov r9d, RV_T6
    call rv_r
    mov edi, 0x03; mov esi, 3; mov edx, ebx; mov ecx, RV_T6; xor r8d, r8d
    call rv_i                                   # ld rd, 0(t6)
    pop r12
    pop rbx
    ret

# rv_store_var(edi=var_id, esi=rs): [s0 - off] = x<rs>
rv_store_var:
    push rbx
    push r12
    lea rax, [rip + rv_var_off]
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
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T6; mov r8d, RV_S0; mov r9d, RV_T6
    call rv_r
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
    cmp rax, RV_MAX_TRAPS
    jae 9f
    mov r8, rax
    inc rax
    mov qword ptr [rip + rv_trap_cnt], rax
    shl r8, 4
    lea r9, [rip + rv_trap_tab]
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
    lea r13, [rip + rv_trap_tab]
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
1:  mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 56; call rv_i # slli a0, a0, 56
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0x438; jmp rv_i # srai a0, a0, 56
2:  mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 48; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0x430; jmp rv_i
3:  mov edi, 0x1B; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; jmp rv_i # addiw a0, a0, 0
4:  mov edi, 0x13; mov esi, 7; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0xFF; jmp rv_i # andi a0, a0, 0xFF
5:  mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 48; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 48; jmp rv_i # srli a0, a0, 48
6:  mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 32; call rv_i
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
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    cmp ebx, TY_I8;  je 1f
    cmp ebx, TY_I16; je 2f
    cmp ebx, TY_I32; je 3f
    cmp ebx, TY_U8;  je 4f
    cmp ebx, TY_U16; je 5f
    # TY_U32
    mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 32; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 32; call rv_i
    jmp 7f
1:  mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 56; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 0x438; call rv_i
    jmp 7f
2:  mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 48; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 0x430; call rv_i
    jmp 7f
3:  mov edi, 0x1B; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    jmp 7f
4:  mov edi, 0x13; mov esi, 7; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 0xFF; call rv_i
    jmp 7f
5:  mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 48; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 48; call rv_i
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
    mov edi, 5; mov esi, RV_A0; mov edx, RV_T0; mov ecx, 8; call rv_emit_b_short # bge a0, min, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i # mv a0, min
    lea rax, [rip + g_ty_max]; mov rsi, qword ptr [rax + rbx * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 5; mov esi, RV_T0; mov edx, RV_A0; mov ecx, 8; call rv_emit_b_short # bge max, a0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i # mv a0, max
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
    cmp eax, TY_ARRAY_BASE
    jb .Lrvea_slice

    # Fixed array [T; N]
    test r13d, r13d
    jz .Lrvea_arr_addr
    mov edi, RV_A2
    mov esi, r12d
    shr esi, 16                                 # N
    call rv_li
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # a1 = idx
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A2; mov ecx, TRAP_INDEX # bgeu a0, a2, trap
    call rv_emit_b_trap
.Lrvea_arr_addr:
    mov edi, ebx
    mov esi, RV_T2
    call rv_lea_var
    jmp .Lrvea_scale

.Lrvea_slice:
    test r13d, r13d
    jz .Lrvea_slice_ptr
    lea edi, [ebx + 1]
    mov esi, RV_A2
    call rv_load_var                            # a2 = len
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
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
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0
    call rv_r                                   # add t2, t2, t0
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
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_A2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, -1; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, -20; call rv_emit_b_short
    pop rbx
    ret

# rv_emit_agg_copy_bytes(edi=exact_bytes): copies [a1] -> [a2] byte-by-byte
rv_emit_agg_copy_bytes:
    push rbx
    mov ebx, edi
    mov edi, RV_T0; mov esi, ebx; call rv_li
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i # lbu t1, 0(a1)
    mov edi, 0x23; mov esi, 0; mov edx, RV_A2; mov ecx, RV_T1; xor r8d, r8d; call rv_s # sb t1, 0(a2)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, -1; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, -20; call rv_emit_b_short
    pop rbx
    ret

# --- Top-Level RISC-V 64 Codegen Entrypoint ---
.global riscv64_codegen
riscv64_codegen:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + rv_loop_depth], 0
    mov qword ptr [rip + rv_brk_cnt], 0
    mov qword ptr [rip + rv_cnt_cnt], 0
    mov qword ptr [rip + rv_try_frame], 0
    mov qword ptr [rip + rv_trap_cnt], 0

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1
    jne .Lrv_has_main
    lea rdi, [rip + .Lrv_main]
    mov esi, 4
    call sema_find_fn
    cmp rax, -1
    jne .Lrv_has_main

    mov edi, STDERR_FD
    lea rsi, [rip + .Lrv_no_main]
    call write_cstr
    inc qword ptr [rip + g_err_count]
    mov rax, -1
    jmp .Lrv_ret

.Lrv_has_main:
    mov rbx, rax                                # main fn_idx

    # --- _start: save argc/argv/envp if g_os_used, call main(), exit_group(0) ---
    cmp qword ptr [rip + g_os_used], 0
    je .Lrv_start_call
    cmp qword ptr [rip + g_bss_size], 0x60040
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x60040
1:  mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    # Linux RV64 initial stack: [sp+0]=argc, [sp+8]=argv[0]..NULL, envp = argv + (argc+1)*8
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_SP; xor r8d, r8d; call rv_i # ld t1, 0(sp)
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 8; call rv_i # addi t2, sp, 8
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_T1; mov r8d, 1; call rv_i
    mov edi, 0x13; mov esi, 1; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 3; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T3; mov r8d, RV_T2; mov r9d, RV_T3; call rv_r
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_T2; mov r8d, 8;   call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_T3; mov r8d, 16;  call rv_s

.Lrv_start_call:
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x000000EF; call rv_emit32         # jal ra, main
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add

    # exit_group(0): a0=0, a7=94, ecall
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94;  call rv_i
    mov edi, 0x00000073; call rv_emit32

    # --- Emit every user function ---
    xor r12d, r12d
.Lrv_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lrv_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz 1f
    mov rdi, r12
    call rv_emit_fn
1:  inc r12
    jmp .Lrv_fn_loop

.Lrv_helpers:
    call rv_emit_runtime_helpers

    # --- Resolve all patches (PATCH_CALL_FN, PATCH_HELPER, PATCH_RODATA, PATCH_BSS) ---
    mov r15d, 120                               # 1 PT_LOAD header
    cmp qword ptr [rip + g_bss_size], 0
    je 1f
    mov r15d, 176                               # 2 PT_LOAD headers
1:  mov r14, qword ptr [rip + g_code_len]       # rodata start offset in text+rodata
    # BSS vaddr = 0x400000 + ((hdr + code_len + rodata_len + 0xFFF) & ~0xFFF)
    mov r8, r14
    add r8, qword ptr [rip + g_rodata_len]
    add r8, r15
    add r8, 0xFFF
    and r8, -0x1000                             # bss offset from 0x400000
    sub r8, r15                                 # bss offset relative to g_code_buf[0]
    push r8                                     # [rsp] = bss_rel_code

    xor r12d, r12d
.Lrv_ploop:
    cmp r12, qword ptr [rip + g_patch_count]
    jae .Lrv_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]    # pc offset in g_code_buf
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lrvp_fn
    cmp eax, PATCH_HELPER;  je .Lrvp_helper
    cmp eax, PATCH_RODATA;  je .Lrvp_rodata
    cmp eax, PATCH_BSS;     je .Lrvp_bss
    jmp .Lrvp_next

.Lrvp_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    # Check if instruction at ecx is `auipc` (fnPtr) or `jal` (call)
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]
    and eax, 0x7F
    cmp eax, 0x17
    je .Lrvp_auipc_target
    mov edi, ecx
    call rv_patch_j
    jmp .Lrvp_next

.Lrvp_helper:
    lea rax, [rip + g_helper_offs]
    mov rsi, qword ptr [rax + rdx * 8]
    mov edi, ecx
    call rv_patch_j
    jmp .Lrvp_next

.Lrvp_rodata:
    lea rsi, [r14 + rdx]
    jmp .Lrvp_auipc_target

.Lrvp_bss:
    mov rsi, qword ptr [rsp]
    add rsi, rdx

.Lrvp_auipc_target:
    # Patch `auipc rd, hi20; addi rd, rd, lo12` at rcx targeting offset rsi
    sub rsi, rcx                                # delta = target - pc
    lea eax, [esi + 0x800]
    and eax, 0xFFFFF000                         # hi20
    and esi, 0xFFF                              # lo12
    shl esi, 20
    mov r8, qword ptr [rip + g_code_buf]
    or dword ptr [r8 + rcx], eax
    or dword ptr [r8 + rcx + 4], esi

.Lrvp_next:
    inc r12
    jmp .Lrv_ploop

.Lrv_pdone:
    pop r8
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0
    je .Lrv_ret
    mov rax, -1
.Lrv_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- Function Emitter ---
rv_emit_epilogue:
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_S0; xor r8d, r8d; call rv_i # mv sp, s0
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 8; call rv_i     # ld ra, 8(sp)
    mov edi, 0x03; mov esi, 3; mov edx, RV_S0; mov ecx, RV_SP; xor r8d, r8d; call rv_i   # ld s0, 0(sp)
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 16; call rv_i  # addi sp, sp, 16
    mov edi, 0x00008067; jmp rv_emit32                                                   # ret

rv_emit_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov qword ptr [rip + rv_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + rv_cur_vmeta], rdx

    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    call rv_set_loc_tok
    mov eax, dword ptr [rip + rv_trap_loc]
    mov dword ptr [rip + rv_fn_loc], eax

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out local variables below s0
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d
    xor r9d, r9d
    lea r10, [rip + rv_var_off]
    mov rsi, qword ptr [rip + rv_cur_vmeta]
.Lrvf_layout:
    cmp r8d, r13d; jae .Lrvf_ldone
    cmp r8d, RV_MAX_VARS; jae .Lrvf_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lrvf_lscalar
    cmp edx, TY_SLICE_BASE; jb .Lrvf_lagg
    cmp edx, TY_ARRAY_BASE; jb .Lrvf_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lrvf_lagg
    and edx, 15
    lea rdi, [rip + g_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16
    imul eax, edx
    add eax, 7; and eax, -8
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lrvf_lnext
.Lrvf_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .Lrvf_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lrvf_lnext
.Lrvf_lscalar:
    add r9d, 8
    mov dword ptr [r10 + r8 * 4], r9d
.Lrvf_lnext:
    inc r8d
    jmp .Lrvf_layout

.Lrvf_ldone:
    add r9d, 15; and r9d, -16
    mov qword ptr [rip + rv_frame_sz], r9

    # Prologue: addi sp, sp, -16; sd ra, 8(sp); sd s0, 0(sp); mv s0, sp; sub sp, sp, frame_sz
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 8; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S0; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    test r9d, r9d
    jz .Lrvf_params
    cmp r9d, 2048
    ja 1f
    mov r8d, r9d; neg r8d
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; call rv_i
    jmp .Lrvf_params
1:  mov edi, RV_T6; mov rsi, r9; call rv_li
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_SP; mov r8d, RV_SP; mov r9d, RV_T6; call rv_r

.Lrvf_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx                                # param reg index 0..5 -> RV_A0 + ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lrvf_ploop
    xor edi, edi; mov esi, RV_A0; call rv_store_var
    mov ebx, 1
.Lrvf_ploop:
    cmp r14, -1; je .Lrvf_body
    cmp ebx, 6; jae .Lrvf_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    lea esi, [ebx + RV_A0]
    call rv_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi
    lea esi, [ebx + RV_A0]
    call rv_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lrvf_ploop

.Lrvf_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call rv_emit_block
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    call rv_emit_epilogue
    call rv_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Statements ---
rv_emit_block:
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
rv_emit_stmts:
    push rbx
    mov rbx, rdi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call rv_emit_stmt
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop rbx
9:  ret

rv_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lrvs_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_LET;          je .Lrvs_let
    cmp eax, NODE_ASSIGN;       je .Lrvs_assign
    cmp eax, NODE_INDEX_ASSIGN; je .Lrvs_idx_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lrvs_field_assign
    cmp eax, NODE_IF;           je .Lrvs_if
    cmp eax, NODE_WHILE;        je .Lrvs_while
    cmp eax, NODE_FOR;          je .Lrvs_for
    cmp eax, NODE_FOR_RANGE;    je .Lrvs_for_range
    cmp eax, NODE_FOR_EACH;     je .Lrvs_for_each
    cmp eax, NODE_SWITCH;       je .Lrvs_switch
    cmp eax, NODE_TRY;          je .Lrvs_try
    cmp eax, NODE_BREAK;        je .Lrvs_break
    cmp eax, NODE_CONTINUE;     je .Lrvs_continue
    cmp eax, NODE_RETURN;       je .Lrvs_return
    cmp eax, NODE_EXPR_STMT;    je .Lrvs_expr
    cmp eax, NODE_BLOCK;        je .Lrvs_block
    jmp .Lrvs_ret

.Lrvs_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type; mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lrvs_agg_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lrvs_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lrvs_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call rv_emit_arr_init
    jmp .Lrvs_ret
.Lrvs_let_sc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, ebx; mov esi, RV_A0; call rv_store_var
    jmp .Lrvs_ret

.Lrvs_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type; mov r14d, eax
    mov edi, r14d; call ty_agg_size
    test eax, eax; jnz .Lrvs_agg_assign
    test r14d, VMETA_BYREF; jnz .Lrvs_byref_assign
    movzx ecx, r14b
    cmp ecx, TY_ARRAY_BASE; jb .Lrvs_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lrvs_let_sc
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call rv_emit_arr_init
    jmp .Lrvs_ret
.Lrvs_byref_assign:
    mov edi, r14d; and edi, 0x7FFFFFFF; call ty_agg_size; mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, ebx; mov esi, RV_A2; call rv_load_var
    mov edi, r13d; call rv_emit_agg_copy
    jmp .Lrvs_ret
.Lrvs_agg_assign:
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, ebx; mov esi, RV_A2; call rv_lea_var
    mov edi, r13d; call rv_emit_agg_copy
    jmp .Lrvs_ret

.Lrvs_idx_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call rv_emit_elem_addr                      # t2 = elem addr
    # Push t2
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_T2; xor r8d, r8d; call rv_s
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, RV_T2; call rv_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je 1f
    # Compound op: a1 = rhs, a0 = old [t2]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    mov rdi, r12; call rv_set_loc
    # Save t2 across binop
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_T2; xor r8d, r8d; call rv_s
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call rv_emit_binop
    mov edi, RV_T2; call rv_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call rv_store_t2
    jmp .Lrvs_ret

.Lrvs_field_assign:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, RV_T0; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz .Lrvs_fa_agg
    mov edi, RV_T2; call rv_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je 1f
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_T2; xor r8d, r8d; call rv_s
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; mov esi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_binop
    mov edi, RV_T2; call rv_pop
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I64
2:  call rv_store_t2
    jmp .Lrvs_ret
.Lrvs_fa_agg:
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A2; call rv_pop
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_exact_size
    mov edi, eax; call rv_emit_agg_copy_bytes
    jmp .Lrvs_ret

.Lrvs_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long # beq a0, x0, else
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Lrvs_if_noelse
    call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvs_ret
.Lrvs_if_noelse:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvs_ret

.Lrvs_while:
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]       # continue -> top
    call rv_emit_j_ph
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r13; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_stmt
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je 1f
    call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]       # continue target = step
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_stmt
    call rv_emit_j_ph
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, ebx; call rv_patch_j
2:  mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_store_var
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A1; call rv_load_var
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne 1f
    # exclusive: exit if a0 >= a1 (bge a0, a1)
    mov edi, 5; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long
    jmp 2f
1:  # inclusive: exit if a0 > a1 (blt a1, a0)
    mov edi, 4; mov esi, RV_A1; mov edx, RV_A0; call rv_emit_b_long
2:  mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    call rv_emit_j_ph
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call rv_var_type; push rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_store_var
    inc qword ptr [rip + rv_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, RV_A0; call rv_load_var
    mov rax, qword ptr [rsp]; movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    mov edi, RV_A1; mov esi, eax; shr esi, 16; call rv_li
    jmp 2f
1:  lea edi, [ebx + 1]; mov esi, RV_A1; call rv_load_var
2:  mov edi, 5; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long # bge a0, a1, exit
    mov r14, rax
    mov edi, ebx; mov rsi, qword ptr [rsp]; xor edx, edx; call rv_emit_elem_addr
    mov edi, dword ptr [rsp]; and edi, 15; call rv_load_t2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call rv_emit_block
    mov r15, qword ptr [rip + g_code_len]
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax
    mov edi, eax; mov esi, RV_A0; call rv_load_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    pop rdi; mov esi, RV_A0; call rv_store_var
    call rv_emit_j_ph
    mov edi, eax; mov esi, r13d; call rv_patch_j
    pop rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, ebx; call rv_patch_j
    mov rdi, r15; call rv_patch_continues
    mov rdi, rbx; call rv_patch_breaks
    dec qword ptr [rip + rv_loop_depth]
    jmp .Lrvs_ret

.Lrvs_break:
    call rv_emit_j_ph
    mov rcx, qword ptr [rip + rv_brk_cnt]
    cmp rcx, RV_MAX_JUMPS; jae .Lrvs_ret
    lea rdx, [rip + rv_brk_offs]; mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + rv_brk_depths]; mov r8, qword ptr [rip + rv_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + rv_brk_cnt]
    jmp .Lrvs_ret

.Lrvs_continue:
    call rv_emit_j_ph
    mov rcx, qword ptr [rip + rv_cnt_cnt]
    cmp rcx, RV_MAX_JUMPS; jae .Lrvs_ret
    lea rdx, [rip + rv_cnt_offs]; mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rip + rv_cnt_depths]; mov r8, qword ptr [rip + rv_loop_depth]; mov dword ptr [rdx + rcx * 4], r8d
    inc qword ptr [rip + rv_cnt_cnt]
    jmp .Lrvs_ret

.Lrvs_return:
    mov rax, qword ptr [rip + rv_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lrvs_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call rv_emit_expr
    jmp 2f
1:  mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
2:  call rv_emit_epilogue
    jmp .Lrvs_ret

.Lrvs_ret_sret:
    mov edi, dword ptr [rax + FN_OFF_RET_TYPE]; call ty_agg_size; mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    xor edi, edi; mov esi, RV_A2; call rv_load_var
    mov edi, r13d; call rv_emit_agg_copy
    xor edi, edi; mov esi, RV_A0; call rv_load_var
    call rv_emit_epilogue
    jmp .Lrvs_ret

.Lrvs_switch:
    mov rdi, r12; call rv_emit_switch; jmp .Lrvs_ret
.Lrvs_try:
    mov rdi, r12; call rv_emit_try; jmp .Lrvs_ret
.Lrvs_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr; jmp .Lrvs_ret
.Lrvs_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_stmts
.Lrvs_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

rv_patch_breaks:
    push rbx; push r12
    mov rbx, rdi
    mov r12, qword ptr [rip + rv_loop_depth]
    xor ecx, ecx
1:  cmp rcx, qword ptr [rip + rv_brk_cnt]; jae 3f
    lea rdx, [rip + rv_brk_depths]
    cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx
    lea rdx, [rip + rv_brk_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call rv_patch_j
    pop rcx
    lea rdx, [rip + rv_brk_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

rv_patch_continues:
    push rbx; push r12
    mov rbx, rdi
    mov r12, qword ptr [rip + rv_loop_depth]
    xor ecx, ecx
1:  cmp rcx, qword ptr [rip + rv_cnt_cnt]; jae 3f
    lea rdx, [rip + rv_cnt_depths]
    cmp dword ptr [rdx + rcx * 4], r12d; jne 2f
    push rcx
    lea rdx, [rip + rv_cnt_offs]
    mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call rv_patch_j
    pop rcx
    lea rdx, [rip + rv_cnt_depths]; mov dword ptr [rdx + rcx * 4], -1
2:  inc rcx; jmp 1b
3:  pop r12; pop rbx; ret

# rv_emit_arr_init(rdi=init_node, esi=var_id, edx=arr_type)
rv_emit_arr_init:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi; mov r14d, edx
    mov eax, r14d; and eax, 15; mov r15d, eax
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT
    jne 10f
    # Copy fixed array from source variable
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A1; call rv_lea_var
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov eax, r14d; shr eax, 16
    lea rdx, [rip + g_ty_size]; movzx edx, byte ptr [rdx + r15]
    imul eax, edx
    mov edi, eax; call rv_emit_agg_copy_bytes
    jmp .Lrvai_done
10: test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Lrvai_rep
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor ecx, ecx
1:  cmp rbx, -1; je .Lrvai_done
    push rcx
    mov rdi, rbx; call rv_emit_expr
    mov rcx, qword ptr [rsp]
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    lea rdx, [rip + g_ty_size]; movzx edx, byte ptr [rdx + r15]
    mov rcx, qword ptr [rsp]; imul rcx, rdx
    mov edi, RV_T0; mov rsi, rcx; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    mov edi, r15d; call rv_store_t2
    pop rcx; inc rcx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lrvai_rep:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, RV_T1; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, RV_A0; call rv_pop
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, r15d; call rv_store_t2
    lea rdx, [rip + g_ty_size]; movzx r8d, byte ptr [rdx + r15]
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, -1; call rv_i
    mov edi, 1; mov esi, RV_T1; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, ebx; call rv_patch_j
.Lrvai_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# rv_emit_switch(rdi=node_ptr)
rv_emit_switch:
    push rbp; mov rbp, rsp
    sub rsp, 528                                # end_jals[64] + cnt
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    mov qword ptr [rbp - 8], 0                  # end_cnt
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r13d; call ty_agg_size
    mov r14d, eax                               # is_agg_scrut

    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lrvsw_loop:
    cmp rbx, -1; je .Lrvsw_def
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    test r14d, r14d; jz 1f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i # ld a0, 0(a0)
1:  cmp qword ptr [r15 + NODE_OFF_A], -1
    je 2f
    test dword ptr [r15 + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz 2f
    mov edi, RV_A1; mov rsi, qword ptr [r15 + NODE_OFF_A]
    shl rsi, NODE_SHIFT; add rsi, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rsi + NODE_OFF_A]
    call rv_li
    jmp 3f
2:  mov edi, RV_A1; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
3:  mov edi, 1; mov esi, RV_A0; mov edx, RV_A1; call rv_emit_b_long # bne next_case
    push rax                                    # [rsp] = next_case jal
    # Bind payload vars if enum/Result case
    test r14d, r14d; jz 5f
    mov rcx, qword ptr [r15 + NODE_OFF_B]
    xor edx, edx
4:  cmp rcx, -1; je 5f
    push rcx; push rdx
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 40f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A1; call rv_load_var
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call ty_agg_size
    mov rdx, qword ptr [rsp + 8]
    lea r8d, [edx * 8 + 8]
    test eax, eax; jnz 41f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A1; call rv_i
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, RV_A0; call rv_store_var
    jmp 40f
41: push rax                                    # agg_size
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; call rv_i
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, RV_A2; call rv_lea_var
    pop rdi; call rv_emit_agg_copy
    pop rax
40: pop rdx; pop rcx
    inc edx
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r15 + NODE_OFF_C]; call rv_emit_block
    call rv_emit_j_ph
    mov rcx, qword ptr [rbp - 8]
    cmp rcx, 64; jae 6f
    lea rdx, [rbp - 520]; mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rbp - 8]
6:  pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lrvsw_loop

.Lrvsw_def:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lrvsw_end
    call rv_emit_block
.Lrvsw_end:
    mov rbx, qword ptr [rip + g_code_len]
    xor ecx, ecx
1:  cmp rcx, qword ptr [rbp - 8]; jae 2f
    push rcx
    lea rdx, [rbp - 520]; mov edi, dword ptr [rdx + rcx * 4]; mov esi, ebx; call rv_patch_j
    pop rcx; inc rcx; jmp 1b
2:  pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# rv_emit_try(rdi=node_ptr)
rv_emit_try:
    push rbp; mov rbp, rsp
    sub rsp, 320
    push rbx; push r12
    mov r12, rdi
    mov rax, qword ptr [rip + rv_try_frame]
    mov qword ptr [rbp - 320], rax
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rbp - 312], eax
    mov qword ptr [rbp - 296], 0                # jump count
    lea rax, [rbp - 320]
    mov qword ptr [rip + rv_try_frame], rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_block
    mov rax, qword ptr [rbp - 320]
    mov qword ptr [rip + rv_try_frame], rax
    call rv_emit_j_ph; mov rbx, rax
    mov rdx, qword ptr [rip + g_code_len]
    xor ecx, ecx
1:  cmp rcx, qword ptr [rbp - 296]; jae 2f
    push rcx; push rdx
    lea rax, [rbp - 288]; mov edi, dword ptr [rax + rcx * 4]; mov esi, edx; call rv_patch_j
    pop rdx; pop rcx; inc rcx; jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_block
    mov edi, ebx; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r12; pop rbx
    leave; ret

# rv_is_unsigned(edi=type) -> eax (1 if u8/u16/u32/u64, else 0)
rv_is_unsigned:
    xor eax, eax
    cmp edi, TY_U8; jb 1f
    cmp edi, TY_U64; ja 1f
    mov eax, 1
1:  ret

# --- Binary Operations (RV64IMFD with overflow/div0/shift checks) ---
# rv_emit_binop(edi=op_tok, esi=operand_type): a0 = a0 <op> a1
rv_emit_binop:
    push rbx; push r12
    mov ebx, edi
    mov r12d, esi
    cmp r12d, TY_F64; je .Lrvb_f64
    cmp r12d, TY_F32; je .Lrvb_f32
    cmp ebx, TOK_PLUS;    je .Lrvb_add
    cmp ebx, TOK_MINUS;   je .Lrvb_sub
    cmp ebx, TOK_STAR;    je .Lrvb_mul
    cmp ebx, TOK_SLASH;   je .Lrvb_div
    cmp ebx, TOK_PERCENT; je .Lrvb_rem
    cmp ebx, TOK_AMP;     je .Lrvb_and
    cmp ebx, TOK_PIPE;    je .Lrvb_or
    cmp ebx, TOK_CARET;   je .Lrvb_xor
    cmp ebx, TOK_SHL;     je .Lrvb_shl
    cmp ebx, TOK_SHR;     je .Lrvb_shr
    cmp ebx, TOK_EQ;      je .Lrvb_eq
    cmp ebx, TOK_NEQ;     je .Lrvb_neq
    cmp ebx, TOK_LT;         je .Lrvb_lt
    cmp ebx, TOK_LE;         je .Lrvb_le
    cmp ebx, TOK_GT;         je .Lrvb_gt
    cmp ebx, TOK_GE;         je .Lrvb_ge
    cmp ebx, TOK_PLUS_WRAP;  je .Lrvb_addw
    cmp ebx, TOK_MINUS_WRAP; je .Lrvb_subw
    cmp ebx, TOK_STAR_WRAP;  je .Lrvb_mulw
    cmp ebx, TOK_PLUS_SAT;   je .Lrvb_adds
    cmp ebx, TOK_MINUS_SAT;  je .Lrvb_subs
    cmp ebx, TOK_STAR_SAT;   je .Lrvb_muls
    jmp .Lrvb_ret

.Lrvb_addw:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_subw:
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret
.Lrvb_mulw:
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap; jmp .Lrvb_ret

.Lrvb_adds:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 7; mov esi, RV_T2; mov edx, RV_A0; mov ecx, 8; call rv_emit_b_short # bgeu t2, a0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; mov r8d, -1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 5; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A1; mov r8d, 0x43F; call rv_i # srai t0, a1, 63
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_subs:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A1; mov ecx, 8; call rv_emit_b_short # bgeu a0, a1, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 5; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge t0, 0, ok
    mov edi, RV_T2; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A1; mov r8d, 0x43F; call rv_i
    mov edi, 0x13; mov esi, 4; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, -1; call rv_i
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_muls:
    cmp r12d, TY_U64; jne 1f
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulhu
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, 8; call rv_emit_b_short # beq t0, 0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i
    jmp .Lrvb_ret
1:  cmp r12d, TY_I64; jne 2f
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 1; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulh
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; mov esi, 5; mov edx, RV_T1; mov ecx, RV_A0; mov r8d, 0x43F; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # beq t0, t1, ok
    mov edi, RV_A0; mov rsi, 0x7FFFFFFFFFFFFFFF; call rv_li
    mov edi, 0x13; mov esi, 5; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 0x43F; call rv_i
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrvb_ret
2:  mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_clamp; jmp .Lrvb_ret

.Lrvb_add:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_addu64
    cmp r12d, TY_I64; jne 1f
    # Signed 64-bit add overflow: t2 = a0+a1; ((a0^t2)&(a1^t2)) < 0 -> trap
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
.Lrvb_addu64:
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 6; mov esi, RV_T2; mov edx, RV_A0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_sub:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_subu64
    cmp r12d, TY_I64; jne 1f
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 4; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrvb_ret
.Lrvb_subu64:
    mov edi, 6; mov esi, RV_A0; mov edx, RV_A1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_mul:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 1f
    cmp r12d, TY_U64; je .Lrvb_mulu64
    cmp r12d, TY_I64; jne 1f
    mov edi, 0x33; mov esi, 1; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulh
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mul
    mov edi, 0x13; mov esi, 5; mov edx, RV_T1; mov ecx, RV_A0; mov r8d, 0x43F; call rv_i # srai t1, a0, 63
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
.Lrvb_mulu64:
    mov edi, 0x33; mov esi, 3; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # mulhu
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
    jmp .Lrvb_ret
1:  mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_norm_check
    jmp .Lrvb_ret

.Lrvb_div:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz .Lrvb_divu
    # Signed MIN / -1 overflow check
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + r12 * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 1; mov esi, RV_A0; mov edx, RV_T0; mov ecx, 16; call rv_emit_b_short # bne a0, MIN, +16
    mov edi, RV_T1; mov rsi, -1; call rv_li                                       # +4 (1 insn)
    mov edi, 0; mov esi, RV_A1; mov edx, RV_T1; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap # +8 (2 insns)
1:  mov edi, 0x33; mov esi, 4; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # div
    jmp .Lrvb_ret
.Lrvb_divu:
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # divu
    jmp .Lrvb_ret

.Lrvb_rem:
    mov edi, 0; mov esi, RV_A1; mov edx, RV_ZERO; mov ecx, TRAP_DIV0; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 6; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # rem
    jmp .Lrvb_ret
1:  mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # remu
    jmp .Lrvb_ret

.Lrvb_and:
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret
.Lrvb_or:
    mov edi, 0x33; mov esi, 6; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret
.Lrvb_xor:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r; jmp .Lrvb_ret

.Lrvb_shl:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    mov edi, 0x33; mov esi, 1; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, r12d; call rv_emit_wrap
    jmp .Lrvb_ret

.Lrvb_shr:
    lea rax, [rip + g_ty_size]; movzx esi, byte ptr [rax + r12]; shl esi, 3
    mov edi, RV_T0; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T0; mov ecx, TRAP_SHIFT; call rv_emit_b_trap
    mov edi, r12d; call rv_is_unsigned; test eax, eax; jnz 1f
    mov edi, 0x33; mov esi, 5; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # sra
    jmp .Lrvb_ret
1:  mov edi, 0x33; mov esi, 5; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # srl
    jmp .Lrvb_ret

.Lrvb_eq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r # xor
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu a0, a0, 1
    jmp .Lrvb_ret
.Lrvb_neq:
    mov edi, 0x33; mov esi, 4; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r # sltu a0, x0, a0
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
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # xori 1
    jmp .Lrvb_ret
.Lrvb_ge:
    mov edi, r12d; call rv_is_unsigned; mov esi, 2; test eax, eax; jz 1f; mov esi, 3
1:  mov edi, 0x33; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_A0; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    jmp .Lrvb_ret

# RV64FD Floating-Point Binary Ops
.Lrvb_f64:
    # fmv.d.x fa0(10), a0(10); fmv.d.x fa1(11), a1(11)
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_A1; xor r9d, r9d; call rv_r
    cmp ebx, TOK_PLUS;  je 1f
    cmp ebx, TOK_MINUS; je 2f
    cmp ebx, TOK_STAR;  je 3f
    cmp ebx, TOK_SLASH; je 4f
    cmp ebx, TOK_EQ;    je 5f
    cmp ebx, TOK_NEQ;   je 6f
    cmp ebx, TOK_LT;    je 7f
    cmp ebx, TOK_LE;    je 8f
    cmp ebx, TOK_GT;    je 9f
    # >= : fle.d a0, fa1, fa0
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret
1:  mov edx, 0x01; jmp 10f
2:  mov edx, 0x05; jmp 10f
3:  mov edx, 0x09; jmp 10f
4:  mov edx, 0x0D
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrvb_ret
5:  mov edi, 0x53; mov esi, 2; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
6:  mov edi, 0x53; mov esi, 2; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i; jmp .Lrvb_ret
7:  mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
8:  mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
9:  mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret

.Lrvb_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 11; mov r8d, RV_A1; xor r9d, r9d; call rv_r
    cmp ebx, TOK_PLUS;  je 1f
    cmp ebx, TOK_MINUS; je 2f
    cmp ebx, TOK_STAR;  je 3f
    cmp ebx, TOK_SLASH; je 4f
    cmp ebx, TOK_EQ;    je 5f
    cmp ebx, TOK_NEQ;   je 6f
    cmp ebx, TOK_LT;    je 7f
    cmp ebx, TOK_LE;    je 8f
    cmp ebx, TOK_GT;    je 9f
    mov edi, 0x53; xor esi, esi; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r; jmp .Lrvb_ret
1:  mov edx, 0x00; jmp 10f
2:  mov edx, 0x04; jmp 10f
3:  mov edx, 0x08; jmp 10f
4:  mov edx, 0x0C
10: mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrvb_ret
5:  mov edi, 0x53; mov esi, 2; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
6:  mov edi, 0x53; mov esi, 2; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i; jmp .Lrvb_ret
7:  mov edi, 0x53; mov esi, 1; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
8:  mov edi, 0x53; xor esi, esi; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 10; mov r9d, 11; call rv_r; jmp .Lrvb_ret
9:  mov edi, 0x53; mov esi, 1; mov edx, 0x50; mov ecx, RV_A0; mov r8d, 11; mov r9d, 10; call rv_r

.Lrvb_ret:
    pop r12; pop rbx
    ret

# --- Expressions (result in a0) ---
rv_emit_expr:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    cmp rdi, -1; je .Lrve_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;        je .Lrve_int
    cmp eax, NODE_FLOAT;      je .Lrve_int
    cmp eax, NODE_BOOL;       je .Lrve_int
    cmp eax, NODE_STR;        je .Lrve_str
    cmp eax, NODE_IDENT;      je .Lrve_ident
    cmp eax, NODE_ENUM_VAL;   je .Lrve_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lrve_struct_lit
    cmp eax, NODE_FIELD;      je .Lrve_field
    cmp eax, NODE_NULL;       je .Lrve_null
    cmp eax, NODE_OPT_WRAP;   je .Lrve_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lrve_opt_unwrap
    cmp eax, NODE_COALESCE;   je .Lrve_coalesce
    cmp eax, NODE_RES_OK;     je .Lrve_res_ctor
    cmp eax, NODE_RES_ERR;    je .Lrve_res_ctor
    cmp eax, NODE_TRY_OP;     je .Lrve_try_op
    cmp eax, NODE_UNARY;      je .Lrve_unary
    cmp eax, NODE_BINARY;     je .Lrve_binary
    cmp eax, NODE_CAST;       je .Lrve_cast
    cmp eax, NODE_INDEX;      je .Lrve_index
    cmp eax, NODE_LEN;        je .Lrve_len
    cmp eax, NODE_METHOD;     je .Lrve_method
    cmp eax, NODE_CALL;       je .Lrve_call
    jmp .Lrve_ret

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
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_s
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
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_T0; call rv_r
    mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 10f; mov edi, TY_I64
10: call rv_store_t2
    jmp 20f
2:  mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov edi, RV_T0; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_T0; call rv_r
    mov edi, ebx; call ty_exact_size; mov edi, eax; call rv_emit_agg_copy_bytes
20: movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp 1b
3:  mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret

.Lrve_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, RV_T0; mov esi, dword ptr [r12 + NODE_OFF_EXTRA]; call rv_li
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov ebx, dword ptr [r12 + NODE_OFF_TYPE]
    mov edi, ebx; call ty_agg_size; test eax, eax; jz 1f
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
1:  mov edi, ebx; cmp edi, TY_ENUM_BASE; jb 2f; mov edi, TY_I64
2:  call rv_load_t2
    jmp .Lrve_ret

.Lrve_null:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, r13d; mov esi, RV_A0; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_A0; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_A0; mov ecx, RV_ZERO; mov r8d, 8; call rv_s
    jmp .Lrve_ret

.Lrve_opt_wrap:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 8; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call rv_var_type
    mov edi, eax; call ty_agg_size; test eax, eax; jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
2:  mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret

.Lrve_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_OPT_BASE; jb 1f
    cmp eax, TY_RES_BASE; jb 2f
1:  mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
2:  call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_res_ctor:
    xor r14d, r14d
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_ERR; sete r14b
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov rcx, qword ptr [r12 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rcx + NODE_OFF_TYPE]; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 8; call rv_s
    jmp 2f
1:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, r13d; mov esi, RV_A2; call rv_lea_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 8; call rv_i
    pop rdi; call rv_emit_agg_copy
    mov edi, r13d; mov esi, RV_T2; call rv_lea_var
2:  mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, r14d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax                                # ok branch
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]    # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lrve_to_catch
    # Propagate Err via sret (var_id 0)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    xor edi, edi; mov esi, RV_A2; call rv_load_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_A2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 8; call rv_i
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 1f
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_A2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    jmp 2f
1:  mov edi, eax; call rv_emit_agg_copy
2:  xor edi, edi; mov esi, RV_A0; call rv_load_var
    call rv_emit_epilogue
    jmp .Lrve_to_ok
.Lrve_to_catch:
    mov r15, qword ptr [rip + rv_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1; je 4f
    mov edi, r14d; call ty_agg_size; test eax, eax; jnz 3f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    mov edi, ebx; mov esi, RV_A0; call rv_store_var
    jmp 4f
3:  push rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; mov r8d, 8; call rv_i
    mov edi, ebx; mov esi, RV_A2; call rv_lea_var
    pop rdi; call rv_emit_agg_copy
4:  call rv_emit_j_ph
    mov rcx, qword ptr [r15 + 24]
    cmp rcx, 64; jae .Lrve_to_ok
    mov dword ptr [r15 + 32 + rcx * 4], eax
    inc qword ptr [r15 + 24]
.Lrve_to_ok:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size; test eax, eax; jnz 5f
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret
5:  mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i
    jmp .Lrve_ret

.Lrve_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_BANG;  je 1f
    cmp eax, TOK_TILDE; je 2f
    # TOK_MINUS
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je 3f
    cmp ecx, TY_F32; je 4f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 5f
    mov rdi, r12; call rv_set_loc
    lea rdx, [rip + g_ty_min]; mov rsi, qword ptr [rdx + rcx * 8]
    mov edi, RV_T0; call rv_li
    mov edi, 0; mov esi, RV_A0; mov edx, RV_T0; mov ecx, TRAP_OVERFLOW; call rv_emit_b_trap
5:  mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
1:  mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu 1
    jmp .Lrve_ret
2:  mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, -1; call rv_i # xori -1
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_emit_wrap
    jmp .Lrve_ret
3:  mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x11; mov ecx, 10; mov r8d, 10; mov r9d, 10; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
4:  mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x10; mov ecx, 10; mov r8d, 10; mov r9d, 10; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret

.Lrve_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lrve_and
    cmp ebx, TOK_OR;  je .Lrve_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    je .Lrve_null_cmp
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR; jne 1f
    cmp ebx, TOK_PLUS; je .Lrve_str_concat
    mov edi, HELPER_STR_EQ; call rv_emit_call_helper
    cmp ebx, TOK_NEQ; jne .Lrve_ret
    mov edi, 0x13; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    jmp .Lrve_ret
.Lrve_str_concat:
    mov edi, HELPER_STR_CONCAT; call rv_emit_call_helper
    jmp .Lrve_ret
1:  mov rdi, r12; call rv_set_loc
    mov edi, ebx; mov esi, r13d; call rv_emit_binop
    jmp .Lrve_ret

.Lrve_and:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_null_cmp:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  call rv_emit_expr                           # a0 = &opt
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i # ld a0, 0(a0)
    cmp ebx, TOK_EQ
    jne .Lrve_ret
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu 1
    jmp .Lrve_ret

.Lrve_or:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call rv_emit_expr
    mov edi, 0x33; mov esi, 3; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    call rv_emit_j_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrve_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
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
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x21; mov ecx, 10; mov r8d, 10; xor r9d, r9d; call rv_r # fcvt.d.s
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x69; mov ecx, 10; mov r8d, RV_A0; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
.Lrve_to_f32:
    cmp r13d, TY_F64; jne 1f
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x20; mov ecx, 10; mov r8d, 10; mov r9d, 1; call rv_r # fcvt.s.d
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
1:  mov r9d, 2; cmp r13d, TY_U64; jne 2f; mov r9d, 3
2:  mov edi, 0x53; xor esi, esi; mov edx, 0x68; mov ecx, 10; mov r8d, RV_A0; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x70; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret
.Lrve_from_f64:
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret
.Lrve_from_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov r9d, 2; cmp r14d, TY_U64; jne 1f; mov r9d, 3
1:  mov edi, 0x53; mov esi, 1; mov edx, 0x60; mov ecx, RV_A0; mov r8d, 10; call rv_r
    mov edi, r14d; call rv_emit_wrap
    jmp .Lrve_ret

.Lrve_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lrve_idx_str
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov rdi, r12; call rv_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call rv_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call rv_load_t2
    jmp .Lrve_ret
.Lrve_idx_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    call rv_push_a0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    call rv_push_a0
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # a2 = len
    mov edi, RV_T2; call rv_pop                 # t2 = s
    mov edi, RV_A1; call rv_pop                 # a1 = idx
    mov rdi, r12; call rv_set_loc
    mov edi, 7; mov esi, RV_A1; mov edx, RV_A2; mov ecx, TRAP_INDEX; call rv_emit_b_trap
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_A1; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

.Lrve_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je 1f
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 2f
    mov edi, RV_A0; mov esi, eax; shr esi, 16; call rv_li
    jmp .Lrve_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_load_var
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; inc edi; mov esi, RV_A0; call rv_load_var
    jmp .Lrve_ret

.Lrve_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_STR_LEN;      je .Lrvm_str_len
    cmp ebx, BUILTIN_TO_STRING;    je .Lrvm_to_str
    jmp .Lrve_unsupported
.Lrvm_str_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    jmp .Lrve_ret
.Lrvm_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR; je .Lrve_ret
    cmp eax, TY_BOOL; je 1f
    mov edi, HELPER_I64_TO_STR; call rv_emit_call_helper
    jmp .Lrve_ret
1:  lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, RV_T1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short # beq a0, x0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x0080006F; call rv_emit32         # jal x0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    jmp .Lrve_ret

# --- Calls & Builtins ---
.Lrve_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;       je .Lrvc_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lrvc_println
    cmp ebx, BUILTIN_PANIC;       je .Lrvc_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lrvc_assert
    cmp ebx, BUILTIN_STR_EQ;      je .Lrvc_str_eq
    cmp ebx, BUILTIN_MEM_READ;    je .Lrvc_mread64
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lrvc_mwrite64
    cmp ebx, BUILTIN_MEM_READ8;   je .Lrvc_mread8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lrvc_mread16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lrvc_mread32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lrvc_mwrite8
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lrvc_mwrite16
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lrvc_mwrite32
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lrvc_fs_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lrvc_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lrvc_fs_write_exec
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lrvc_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lrvc_fs_remove
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lrvc_fs_mkdir
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lrvc_os_chdir
    cmp ebx, BUILTIN_OS_EXIT;     je .Lrvc_os_exit
    cmp ebx, BUILTIN_OS_ARGC;     je .Lrvc_os_argc
    cmp ebx, BUILTIN_OS_ARG_STR;  je .Lrvc_os_arg_str
    cmp ebx, BUILTIN_OS_NOW_MS;   je .Lrvc_os_now_ms
    cmp ebx, BUILTIN_OS_EXEC;     je .Lrvc_os_exec
    cmp ebx, BUILTIN_ADDR_OF;     je .Lrvc_addr_of
    cmp ebx, BUILTIN_FN_PTR;      je .Lrvc_fn_ptr
    cmp ebx, BUILTIN_ASM;         je .Lrvc_asm
    cmp ebx, BUILTIN_MATH_SQRT;   je .Lrvc_math
    cmp ebx, BUILTIN_MATH_ABS;    je .Lrvc_math
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lrve_unsupported

    # User function call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lrve_unsupported
    xor r15d, r15d
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 1f
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A0; call rv_lea_var
    call rv_push_a0
    pop rax
    mov r15d, 1
1:  mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lrvc_arg_loop:
    cmp r13, -1; je .Lrvc_pop_args
    xor ecx, ecx
    cmp r14, -1; je 2f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
2:  cmp ecx, TY_SLICE_BASE; jb .Lrvc_arg_sc
    cmp ecx, TY_ARRAY_BASE; jae .Lrvc_arg_sc
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call rv_var_type; pop rdi; push rax
    movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb 3f
    mov esi, RV_A0; call rv_lea_var; call rv_push_a0
    pop rax; mov edi, RV_A0; mov esi, eax; shr esi, 16; call rv_li; call rv_push_a0
    add r15d, 2; jmp .Lrvc_arg_next
3:  push rdi; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    pop rdi; pop rax; inc edi; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    add r15d, 2; jmp .Lrvc_arg_next
.Lrvc_arg_sc:
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    inc r15d
.Lrvc_arg_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lrvc_arg_loop
.Lrvc_pop_args:
    mov r13d, r15d
4:  test r13d, r13d; jz 5f
    dec r13d
    lea edi, [r13d + RV_A0]; call rv_pop
    jmp 4b
5:  mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x000000EF; call rv_emit32         # jal ra, fn
    mov edi, r14d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    jmp .Lrve_ret

.Lrvc_print:
    xor r14d, r14d; jmp 1f
.Lrvc_println:
    mov r14d, 1
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je .Lrvp_s
    cmp eax, TY_BOOL; je .Lrvp_b
    cmp eax, TY_U64;  je .Lrvp_u
    cmp eax, TY_F64;  je .Lrvp_f64
    cmp eax, TY_F32;  je .Lrvp_f32
    mov edi, HELPER_PRINT_I64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_f32:
    mov edi, 0x53; xor esi, esi; mov edx, 0x78; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x21; mov ecx, 10; mov r8d, 10; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x71; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
.Lrvp_f64:
    mov edi, HELPER_PRINT_F64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_b:
    mov edi, HELPER_PRINT_BOOL; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_u:
    mov edi, HELPER_PRINT_U64; call rv_emit_call_helper; jmp .Lrvp_nl
.Lrvp_s:
    mov edi, HELPER_PRINT_STR; call rv_emit_call_helper
.Lrvp_nl:
    test r14d, r14d; jz .Lrve_ret
    mov edi, HELPER_PRINT_NL; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_PANIC; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    jmp 2f
1:  lea rdi, [rip + .Lrv_s_assert]; mov esi, 16; call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
2:  mov edi, HELPER_PANIC; call rv_emit_call_helper
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    jmp .Lrve_ret

.Lrvc_str_eq:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A0; call rv_pop
    mov edi, HELPER_STR_EQ; call rv_emit_call_helper
    jmp .Lrve_ret

.Lrvc_mread64:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread8:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 4; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread16:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mread32:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x03; mov esi, 6; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    jmp .Lrve_ret
.Lrvc_mwrite64:
    mov r14d, 3; jmp 1f
.Lrvc_mwrite8:
    xor r14d, r14d; jmp 1f
.Lrvc_mwrite16:
    mov r14d, 1; jmp 1f
.Lrvc_mwrite32:
    mov r14d, 2
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, RV_T2; call rv_pop
    mov edi, 0x23; mov esi, r14d; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_s
    jmp .Lrve_ret

.Lrvc_math:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    xor r13d, r13d
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    sete r13b                              # D format sets the low funct7 bit
    lea edx, [r13 + 0x78]                  # fmv.w.x / fmv.d.x fa0, a0
    mov edi, 0x53; xor esi, esi; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    lea edx, [r13 + 0x2C]                  # fsqrt.s / fsqrt.d fa0, fa0, rne
    xor esi, esi
    xor r9d, r9d
    cmp ebx, BUILTIN_MATH_SQRT; je 1f
    lea edx, [r13 + 0x10]                  # fsgnjx.s / fsgnjx.d fa0, fa0, fa0
    mov esi, 2
    mov r9d, 10
1:  mov edi, 0x53; mov ecx, 10; mov r8d, 10; call rv_r
    lea edx, [r13 + 0x70]                  # fmv.x.w / fmv.x.d a0, fa0
    mov edi, 0x53; xor esi, esi; mov ecx, RV_A0; mov r8d, 10; xor r9d, r9d; call rv_r
    jmp .Lrve_ret

.Lrvc_os_exit:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32
    jmp .Lrve_ret

.Lrvc_os_exec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_OS_EXEC; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_exists:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_FS_EXISTS; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_remove:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A1; call rv_lea_var
    mov edi, HELPER_FS_REMOVE; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_fs_mkdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A1; call rv_lea_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, HELPER_FS_PATH_OP; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_os_chdir:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, RV_A1; call rv_lea_var
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 3; call rv_i
    mov edi, HELPER_FS_PATH_OP; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_os_argc:
    mov edi, HELPER_OS_ARGC; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_os_arg_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call rv_emit_expr
    mov edi, HELPER_OS_ARG; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_fs_read_bytes:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call .Lrvc_push_u8buf
    mov edi, RV_A2; call rv_pop
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, HELPER_FS_RAW_IO; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_fs_write_bytes:
    mov r15d, 0644; jmp 1f
.Lrvc_fs_write_exec:
    mov r15d, 0755
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call rv_emit_expr; call rv_push_a0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call .Lrvc_push_u8buf
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call rv_emit_expr
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 8; call rv_emit_b_short # bge a0, 0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, RV_A2; call rv_pop
    mov edi, 7; mov esi, RV_A0; mov edx, RV_A2; mov ecx, 8; call rv_emit_b_short # bgeu a0, a2, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, RV_A1; call rv_pop
    mov edi, RV_A0; call rv_pop
    mov edi, RV_A3; mov esi, r15d; call rv_li
    mov edi, HELPER_FS_RAW_IO; call rv_emit_call_helper; jmp .Lrve_ret
.Lrvc_push_u8buf:
    push rbx; push r12
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    movzx edx, cl; cmp edx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    lea edi, [ebx + 1]; mov esi, RV_A0; call rv_load_var; call rv_push_a0
    pop r12; pop rbx; ret
1:  push rcx; mov edi, ebx; mov esi, RV_A0; call rv_lea_var; call rv_push_a0
    pop rcx; shr ecx, 16; mov edi, RV_A0; mov esi, ecx; call rv_li; call rv_push_a0
    pop r12; pop rbx; ret
.Lrvc_os_now_ms:
    mov edi, HELPER_OS_NOW_MS; call rv_emit_call_helper; jmp .Lrve_ret

.Lrvc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; mov esi, RV_A0; call rv_lea_var
    jmp .Lrve_ret
.Lrvc_fn_ptr:
    mov edi, RV_A0; mov esi, PATCH_CALL_FN; mov edx, dword ptr [r12 + NODE_OFF_AUX]; call rv_emit_adr
    jmp .Lrve_ret

.Lrvc_asm:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r13 + NODE_OFF_A]
    mov r15, qword ptr [r13 + NODE_OFF_B]
    xor ebx, ebx
.Lrva_loop:
    cmp rbx, r15; jae .Lrve_ret
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 32; je 1f; cmp eax, 9; je 1f; cmp eax, 59; je 1f; cmp eax, 10; je 1f; cmp eax, 13; jne 2f
1:  inc rbx; jmp .Lrva_loop
2:  mov r8, rbx
3:  cmp rbx, r15; jae 4f
    movzx eax, byte ptr [r14 + rbx]
    cmp eax, 59; je 4f; cmp eax, 10; je 4f; cmp eax, 13; je 4f
    inc rbx; jmp 3b
4:  mov r9, rbx
5:  cmp r9, r8; jbe .Lrva_loop
    movzx eax, byte ptr [r14 + r9 - 1]
    cmp eax, 32; je 6f; cmp eax, 9; jne 7f
6:  dec r9; jmp 5b
7:  lea rdi, [r14 + r8]
    mov rsi, r9; sub rsi, r8
    push rdi; push rsi
    lea r13, [rip + .Lasm_rv_tab]
8:  mov rdx, qword ptr [r13]
    test rdx, rdx; jz 9f
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rsp]
    call slice_eq_cstr
    test eax, eax; jnz 10f
    add r13, 16; jmp 8b
10: add rsp, 16
    mov edi, dword ptr [r13 + 8]; call rv_emit32
    jmp .Lrva_loop
9:  add rsp, 16
    mov edi, STDERR_FD; lea rsi, [rip + .Lrv_asm_err]; call write_cstr
    inc qword ptr [rip + g_err_count]

    jmp .Lrve_ret
.Lrve_unsupported:
    mov rdi, r12
    call backend_unsupported_expr
.Lrve_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- RV64 Runtime Helpers (Linux RV64 ecall syscalls: write=64, exit_group=94, clock_gettime=113) ---
rv_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies
    bt rbx, HELPER_STR_CONCAT; jc 1f
    bt rbx, HELPER_I64_TO_STR; jnc 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  mov qword ptr [rip + g_used_helpers], rbx

    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lrvh_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # a1 = s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i   # a2 = 0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_A1; mov r9d, RV_A2; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i   # lbu t1, 0(t0)
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short      # beq t1, x0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i     # fd = 1
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i    # SYS_write
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_NL()
.Lrvh_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lrvh_i64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_SP; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 16; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_I64(a0=val)
.Lrvh_i64:
    bt rbx, HELPER_PRINT_I64; jnc .Lrvh_u64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i  # cursor = sp+32
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i   # neg = 0
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i    # base = 10
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short      # bge a0, 0, +12
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A0; mov r8d, RV_ZERO; mov r9d, RV_A0; call rv_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r # divu
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r # remu
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0; mov esi, RV_T3; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 45; call rv_i    # '-'
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_U64(a0=val)
.Lrvh_u64:
    bt rbx, HELPER_PRINT_U64; jnc .Lrvh_bool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_A2; mov r9d, RV_A1; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_BOOL(a0=b)
.Lrvh_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lrvh_f64
    lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; mov r13, rax
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 4; call rv_i
    call rv_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 5; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PRINT_F64(a0=f64_bits): exact IEEE-754 parity with x86_64/ARM64
    # Handles NaN, +/-Infinity, -0 -> 0, scientific notation (>=1e15 or <1e-4), 6-digit rounding
.Lrvh_f64:
    bt rbx, HELPER_PRINT_F64; jnc .Lrvh_panic
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -128; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 72; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 80; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S2; mov r8d, 88; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S3; mov r8d, 96; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S4; mov r8d, 104; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S5; mov r8d, 112; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_SP; xor r8d, r8d; call rv_i # s1 = out cursor
    # Check exp == 0x7FF (NaN / Inf)
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 52; call rv_i # srli t0, a0, 52
    mov edi, 0x13; mov esi, 7; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 0x7FF; call rv_i
    mov edi, RV_T1; mov esi, 0x7FF; call rv_li
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # bne not_special
    mov edi, 0x13; mov esi, 1; mov edx, RV_T2; mov ecx, RV_A0; mov r8d, 12; call rv_i # slli t2, a0, 12
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq is_inf
    # NaN
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 78; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 97; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 1; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 78; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 2; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 3; call rv_i
    call rv_emit_j_ph; mov r14, rax # r14 = j write (NaN)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # is_inf
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short # bge a0, 0, +16
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    # "Infinity"
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 73; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 110; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 1; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 102; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 2; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 105; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 3; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 110; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 4; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 105; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 5; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 116; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 6; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 121; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; mov r8d, 7; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 8; call rv_i
    call rv_emit_j_ph; mov r13, rax # r13 = j write (Inf)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_special
    # Check +/-0.0: (a0 << 1) == 0 -> emit '0' and write
    mov edi, 0x13; mov esi, 1; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bne not_zero
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov r15, rax # r15 = j write (Zero)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_zero
    # Negative sign
    mov edi, 5; mov esi, RV_A0; mov edx, RV_ZERO; mov ecx, 24; call rv_emit_b_short # bge a0, 0, +24
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    # fa0 = |x|; s2 = use_sci = 0; s3 = exp10 = 0
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 10; mov r8d, RV_A0; xor r9d, r9d; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; xor ecx, ecx; xor r8d, r8d; call rv_i
    # Scientific notation if fa0 >= 1e15 or fa0 < 1e-4
    mov edi, RV_T0; mov rsi, 0x430C6BF526340000; call rv_li # 1e15
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 11; mov r9d, 10; call rv_r # fle fa1<=fa0
    mov edi, 1; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bne do_sci
    mov edi, RV_T0; mov rsi, 0x3F1A36E2EB1C432D; call rv_li # 1e-4
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 11; call rv_r # flt fa0<fa1
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq skip_sci
    # do_sci: patch first branch here
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; xor ecx, ecx; mov r8d, 1; call rv_i # use_sci = 1
    mov edi, RV_T0; mov rsi, 0x4024000000000000; call rv_li # 10.0 -> fa1
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x3FF0000000000000; call rv_li # 1.0 -> fa2
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 12; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x4197D78400000000; call rv_li # 1e8 -> fa3
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 13; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, RV_T0; mov rsi, 0x3E45798EE2308C3A; call rv_li # 1e-8 -> fa4
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 14; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    push r13; push r14; push r15
    # while fa0 >= 1e8: fa0 /= 1e8; s3 += 8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 13; mov r9d, 10; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x0D; mov ecx, 10; mov r8d, 10; mov r9d, 13; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 8; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 >= 10.0: fa0 /= 10.0; s3 += 1
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; xor esi, esi; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 11; mov r9d, 10; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x0D; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1e-8: fa0 *= 1e8; s3 -= 8
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 14; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 13; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, -8; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1.0: fa0 *= 10.0; s3 -= 1
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x53; mov esi, 1; mov edx, 0x51; mov ecx, RV_T0; mov r8d, 10; mov r9d, 12; call rv_r
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, -1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # skip_sci
    pop rax
    # Split fa0 -> s4 = floor(fa0), s5 = round((fa0 - s4) * 1e6)
    mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_S4; mov r8d, 10; mov r9d, 3; call rv_r # fcvt.lu.d
    mov edi, 0x53; xor esi, esi; mov edx, 0x69; mov ecx, 11; mov r8d, RV_S4; mov r9d, 3; call rv_r # fcvt.d.lu
    mov edi, 0x53; xor esi, esi; mov edx, 0x05; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fsub.d
    mov edi, RV_T0; mov rsi, 0x412E848000000000; call rv_li # 1e6
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x09; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fmul.d
    mov edi, RV_T0; mov rsi, 0x3FE0000000000000; call rv_li # 0.5
    mov edi, 0x53; xor esi, esi; mov edx, 0x79; mov ecx, 11; mov r8d, RV_T0; xor r9d, r9d; call rv_r
    mov edi, 0x53; xor esi, esi; mov edx, 0x01; mov ecx, 10; mov r8d, 10; mov r9d, 11; call rv_r # fadd.d
    mov edi, 0x53; mov esi, 1; mov edx, 0x61; mov ecx, RV_S5; mov r8d, 10; mov r9d, 3; call rv_r # fcvt.lu.d
    # Carry if s5 >= 1000000
    mov edi, RV_T0; mov esi, 1000000; call rv_li
    mov edi, 4; mov esi, RV_S5; mov edx, RV_T0; call rv_emit_b_long; push rax # blt no_carry
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S5; mov r8d, RV_S5; mov r9d, RV_T0; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_S4; mov r8d, 1; call rv_i
    mov edi, 0; mov esi, RV_S2; mov edx, RV_ZERO; call rv_emit_b_long; push rax # beq not_sci_carry
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 4; mov esi, RV_S4; mov edx, RV_T1; call rv_emit_b_long; push rax # blt s4<10
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # Format s4 (int_part) into [sp+32..sp+64), copy to s1
    push r13; push r14; push r15
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S4; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S4; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S4; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    # If s5 (frac_part) != 0, append '.' + trimmed 6 digits
    mov edi, 0; mov esi, RV_S5; mov edx, RV_ZERO; call rv_emit_b_long; mov r14, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 46; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; xor ecx, ecx; mov r8d, 6; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S5; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S5; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, -1; call rv_i
    mov edi, 1; mov esi, RV_T2; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_T2; mov r8d, -1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, -1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # If s2 (use_sci) != 0, append 'e' + sign + exp10 (zero-padded to >=2 digits)
    mov edi, 0; mov esi, RV_S2; mov edx, RV_ZERO; call rv_emit_b_long; mov r15, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 101; call rv_i # 'e'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 5; mov esi, RV_S3; mov edx, RV_ZERO; call rv_emit_b_long; push rax # bge pos_exp
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 45; call rv_i # '-'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S3; mov r8d, RV_ZERO; mov r9d, RV_S3; call rv_r
    call rv_emit_j_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 43; call rv_i # '+'
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 5; mov esi, RV_S3; mov edx, RV_T0; mov ecx, 16; call rv_emit_b_short # bge s3, 10, +16
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 48; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S3; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S3; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S3; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_SP; mov r8d, 64; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T2; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_S1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    # Patch NaN / Inf / Zero jumps to write syscall
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_S1; mov r9d, RV_SP; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 72; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 80; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S2; mov ecx, RV_SP; mov r8d, 88; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S3; mov ecx, RV_SP; mov r8d, 96; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S4; mov ecx, RV_SP; mov r8d, 104; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S5; mov ecx, RV_SP; mov r8d, 112; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 128; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_PANIC(a0=msg): prints "error: panic: <msg>\n" to stderr, exits 101
.Lrvh_panic:
    bt rbx, HELPER_PANIC; jnc .Lrvh_trap
    lea rdi, [rip + .Lrv_s_panic]; mov esi, 14; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # s1 = msg
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 14; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    # strlen(s1)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_A2; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; mov ecx, RV_A2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -16; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_SP; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 101; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32

    # HELPER_TRAP(a0=packed_code): prints error message to stderr, exits 101
.Lrvh_trap:
    bt rbx, HELPER_TRAP; jnc .Lrvh_streq
    lea rdi, [rip + .Lrv_t_ovf]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_idx]; mov esi, 27; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_div]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_shf]; mov esi, 33; call rv_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    # kind = (a0 >> 30) & 3 -> 0=ovf, 1=idx, 2=div0, 3=shf
    mov edi, 0x13; mov esi, 5; mov edx, RV_T0; mov ecx, RV_A0; mov r8d, 30; call rv_i
    mov edi, 0x13; mov esi, 7; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 3; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; call rv_emit_b_long; push rax  # [0]=ovf
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [1]=idx
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [2]=div
    # shf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 33; call rv_i
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # div
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 24; call rv_i
    call rv_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # idx
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 27; call rv_i
    call rv_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # ovf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 24; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    add rsp, 32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 2; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 101; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0 (0/1)
.Lrvh_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lrvh_salloc
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; mov ecx, 28; call rv_emit_b_short # bne -> ret 0
    mov edi, 0; mov esi, RV_T0; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short # beq 0 -> ret 1
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x00008067; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_ALLOC(a0=size) -> a0=ptr in .bss ring [0x10000..0x60000]
.Lrvh_salloc:
    bt rbx, HELPER_STR_ALLOC; jnc .Lrvh_slen
    cmp qword ptr [rip + g_bss_size], 0x60000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 7; call rv_i
    mov edi, 0x13; mov esi, 7; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, -8; call rv_i
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T1; mov r9d, RV_A0; call rv_r
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_T2; xor r8d, r8d; call rv_s
    mov edi, RV_T2; mov rsi, 0x3FFFF; call rv_li
    mov edi, 0x33; mov esi, 7; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_T1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 64; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_LEN(a0=s) -> a0=len
.Lrvh_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lrvh_scat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T1; mov r8d, RV_A0; mov r9d, RV_T0; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T2; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_T0; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_CONCAT(a0=s1, a1=s2) -> a0=new str
.Lrvh_scat:
    bt rbx, HELPER_STR_CONCAT; jnc .Lrvh_i2s
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 40; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 32; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S2; mov r8d, 24; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S3; mov r8d, 16; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S4; mov r8d, 8;  call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    # len1 in s3, len2 in s4
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_S3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_S3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S2; mov r9d, RV_S4; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0; mov esi, RV_T1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_S4; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_S3; mov r9d, RV_S4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # dst cursor
    # Copy s1 (s3 bytes)
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_T3; mov edx, RV_S3; mov ecx, 28; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_T3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    # Copy s2 (s4 bytes)
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_T3; mov edx, RV_S4; mov ecx, 28; call rv_emit_b_short
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T0; mov r8d, RV_S2; mov r9d, RV_T3; call rv_r
    mov edi, 0x03; mov esi, 4; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_T3; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x03; mov esi, 3; mov edx, RV_S4; mov ecx, RV_SP; mov r8d, 8;  call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S3; mov ecx, RV_SP; mov r8d, 16; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S2; mov ecx, RV_SP; mov r8d, 24; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_I64_TO_STR(a0=n) -> a0=str
.Lrvh_i2s:
    bt rbx, HELPER_I64_TO_STR; jnc .Lrvh_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_RA; mov r8d, 40; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 32; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 32; call rv_i
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_A0; xor r8d, r8d; call rv_i # dst
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; mov r8d, 32; call rv_i # tmp end
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T4; xor ecx, ecx; mov r8d, 10; call rv_i
    mov edi, 5; mov esi, RV_S1; mov edx, RV_ZERO; mov ecx, 12; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; xor ecx, ecx; mov r8d, 1; call rv_i
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_S1; mov r8d, RV_ZERO; mov r9d, RV_S1; call rv_r
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_S1; mov r9d, RV_T4; call rv_r
    mov edi, 0x33; mov esi, 7; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_S1; mov r9d, RV_T4; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; mov ecx, RV_T1; mov r8d, 48; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_S1; mov edx, RV_ZERO; call rv_emit_b_long
    mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0; mov esi, RV_T3; mov edx, RV_ZERO; mov ecx, 16; call rv_emit_b_short
    mov edi, 0x13; xor esi, esi; mov edx, RV_T1; xor ecx, ecx; mov r8d, 45; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, -1; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_A1; mov ecx, RV_T1; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_T3; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 5; mov esi, RV_A1; mov edx, RV_T3; mov ecx, 24; call rv_emit_b_short
    mov edi, 0x03; mov esi, 4; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_T0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A1; mov r8d, 1; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_T2; mov ecx, RV_T2; mov r8d, 1; call rv_i
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, 0x23; mov esi, 0; mov edx, RV_T2; mov ecx, RV_ZERO; xor r8d, r8d; call rv_s
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_RA; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_ARGC() -> a0
.Lrvh_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lrvh_os_nm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_NOW_MS() -> a0
.Lrvh_os_nm:
    bt rbx, HELPER_OS_NOW_MS; jnc .Lrvh_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 113; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_SP; mov r8d, 8; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, RV_T2; mov rsi, 1000; call rv_li
    mov edi, 0x33; xor esi, esi; mov edx, 1; mov ecx, RV_T0; mov r8d, RV_T0; mov r9d, RV_T2; call rv_r
    mov edi, RV_T2; mov rsi, 1000000; call rv_li
    mov edi, 0x33; mov esi, 5; mov edx, 1; mov ecx, RV_T1; mov r8d, RV_T1; mov r9d, RV_T2; call rv_r
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A0; mov r8d, RV_T0; mov r9d, RV_T1; call rv_r
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_ARG(a0=idx) -> a0=argv[idx] or ""
.Lrvh_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lrvh_fs_raw
    lea rdi, [rip + .Lrv_empty_s]; xor esi, esi; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    mov edi, 0x03; mov esi, 3; mov edx, RV_T1; mov ecx, RV_T0; xor r8d, r8d; call rv_i # argc
    mov edi, 5; mov esi, RV_A0; mov edx, RV_T1; call rv_emit_b_long; push rax
    mov edi, 0x03; mov esi, 3; mov edx, RV_T2; mov ecx, RV_T0; mov r8d, 8; call rv_i   # argv
    mov edi, 0x13; mov esi, 1; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 3; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_T2; mov r8d, RV_T2; mov r9d, RV_A0; call rv_r
    mov edi, 0x03; mov esi, 3; mov edx, RV_A0; mov ecx, RV_T2; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x00008067; call rv_emit32

    # HELPER_FS_RAW_IO(a0=path, a1=ptr, a2=len, a3=mode) -> a0 (bytes or -1)
.Lrvh_fs_raw:
    bt rbx, HELPER_FS_RAW_IO; jnc .Lrvh_fsex
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_RAW_IO * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 0;  call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S2; mov r8d, 8;  call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S3; mov r8d, 16; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S4; mov r8d, 24; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S5; mov r8d, 32; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # path
    mov edi, 0x13; xor esi, esi; mov edx, RV_S2; mov ecx, RV_A1; xor r8d, r8d; call rv_i # ptr
    mov edi, 0x13; xor esi, esi; mov edx, RV_S3; mov ecx, RV_A2; xor r8d, r8d; call rv_i # len
    mov edi, 0x13; xor esi, esi; mov edx, RV_S4; mov ecx, RV_A3; xor r8d, r8d; call rv_i # mode
    mov edi, 1; mov esi, RV_S4; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [1] write
    # Read: openat(-100, path, 0, 0)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 56; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [2] err
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # fd
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; xor ecx, ecx; xor r8d, r8d; call rv_i  # total
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 7; mov esi, RV_S5; mov edx, RV_S3; call rv_emit_b_long; mov r14, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A1; mov r8d, RV_S2; mov r9d, RV_S5; call rv_r
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_S3; mov r9d, RV_S5; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 63; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 5; mov esi, RV_ZERO; mov edx, RV_A0; call rv_emit_b_long; mov r15, rax # bge 0, a0 (a0<=0)
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_S5; mov r8d, RV_S5; mov r9d, RV_A0; call rv_r
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 57; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S5; xor r8d, r8d; call rv_i
    call rv_emit_j_ph; push rax # [3] ret
    # Write: openat(-100, path, 0x241, mode)
    mov rdi, qword ptr [rsp + 16]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [1]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 0x241; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; mov ecx, RV_S4; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 56; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [4] err
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_S5; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 7; mov esi, RV_S5; mov edx, RV_S3; call rv_emit_b_long; mov r14, rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_A1; mov r8d, RV_S2; mov r9d, RV_S5; call rv_r
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_A2; mov r8d, RV_S3; mov r9d, RV_S5; call rv_r
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 64; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; mov r15, rax # wr_err
    mov edi, 0x33; xor esi, esi; xor edx, edx; mov ecx, RV_S5; mov r8d, RV_S5; mov r9d, RV_A0; call rv_r
    call rv_emit_j_ph; mov edi, eax; mov esi, r13d; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 57; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S5; xor r8d, r8d; call rv_i
    call rv_emit_j_ph; mov r14, rax
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_S1; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 57; call rv_i
    mov edi, 0x00000073; call rv_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [4]
    pop r15                                                         # [3]
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [2]
    pop rax                                                         # [1]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 0;  call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S2; mov ecx, RV_SP; mov r8d, 8;  call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S3; mov ecx, RV_SP; mov r8d, 16; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S4; mov ecx, RV_SP; mov r8d, 24; call rv_i
    mov edi, 0x03; mov esi, 3; mov edx, RV_S5; mov ecx, RV_SP; mov r8d, 32; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fsex:
    bt rbx, HELPER_FS_EXISTS; jnc .Lrvh_fsrm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_EXISTS * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 48; call rv_i # faccessat
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; mov esi, 3; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 1; call rv_i # sltiu a0, a0, 1
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fsrm:
    bt rbx, HELPER_FS_REMOVE; jnc .Lrvh_fspath
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_REMOVE * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i # out_res
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 35; call rv_i # unlinkat
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; mov esi, 2; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i # slti a0, a0, 0
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fspath:
    test qword ptr [rip + g_used_helpers2], HBIT2_FS_PATH_OP; jz .Lrvh_osexec
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_FS_PATH_OP * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_T0; mov ecx, RV_A1; xor r8d, r8d; call rv_i
    mov edi, 1; mov esi, RV_A2; xor edx, edx; mov ecx, 24; call rv_emit_b_short # bne a2, x0, +24
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -100; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; mov r8d, 0755; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 34; call rv_i # mkdirat
    xor edi, edi; xor esi, esi; xor edx, edx; mov ecx, 8; call rv_emit_b_short # beq x0, x0, +8
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 49; call rv_i # chdir
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; mov esi, 2; mov edx, RV_A0; mov ecx, RV_A0; xor r8d, r8d; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_T0; mov ecx, RV_A0; xor r8d, r8d; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; mov ecx, RV_T0; xor r8d, r8d; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lrvh_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, -48; call rv_i
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 40; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_S1; mov ecx, RV_A0; xor r8d, r8d; call rv_i # s1 = cmd
    # clone(SIGCHLD=17, 0, 0, 0, 0)
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 17; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A4; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 220; call rv_i
    mov edi, 0x00000073; call rv_emit32
    mov edi, 4; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [1] err
    mov edi, 1; mov esi, RV_A0; mov edx, RV_ZERO; call rv_emit_b_long; push rax # [2] parent
    # child: argv at [sp+0..24] = {"/bin/sh", "-c", cmd, NULL}
    lea rdi, [rip + .Lrv_s_sh]; mov esi, 7; call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_A0; mov r8d, 0; call rv_s
    lea rdi, [rip + .Lrv_s_dashc]; mov esi, 2; call rv_add_rodata
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_T0; mov r8d, 8; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_S1; mov r8d, 16; call rv_s
    mov edi, 0x23; mov esi, 3; mov edx, RV_SP; mov ecx, RV_ZERO; mov r8d, 24; call rv_s
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 221; call rv_i # execve
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, 127; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 94; call rv_i
    mov edi, 0x00000073; call rv_emit32
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [2]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A1; mov ecx, RV_SP; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A2; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A3; xor ecx, ecx; xor r8d, r8d; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_A7; xor ecx, ecx; mov r8d, 260; call rv_i # wait4
    mov edi, 0x00000073; call rv_emit32
    mov edi, 0x03; mov esi, 2; mov edx, RV_A0; mov ecx, RV_SP; xor r8d, r8d; call rv_i # lw a0, 0(sp)
    mov edi, 0x13; mov esi, 5; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 8; call rv_i   # srli a0, a0, 8
    mov edi, 0x13; mov esi, 7; mov edx, RV_A0; mov ecx, RV_A0; mov r8d, 0xFF; call rv_i
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [1]
    mov edi, 0x13; xor esi, esi; mov edx, RV_A0; xor ecx, ecx; mov r8d, -1; call rv_i
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 0x03; mov esi, 3; mov edx, RV_S1; mov ecx, RV_SP; mov r8d, 40; call rv_i
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_SP; mov r8d, 48; call rv_i
    mov edi, 0x00008067; call rv_emit32

.Lrvh_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.Lrv_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.Lrv_main:     .asciz "main"
.Lrv_empty_s:  .asciz ""
.Lrv_s_sh:     .asciz "/bin/sh"
.Lrv_s_dashc:  .asciz "-c"
.Lrv_no_main:  .asciz "error: no 'main' function found in program\n"
.Lrv_s_true:   .ascii "true"
.Lrv_s_false:  .ascii "false"
.Lrv_s_panic:  .ascii "error: panic: "
.Lrv_s_assert: .ascii "assertion failed"
.Lrv_t_ovf:    .ascii "error: integer overflow\n"
.Lrv_t_idx:    .ascii "error: index out of bounds\n"
.Lrv_t_div:    .ascii "error: division by zero\n"
.Lrv_t_shf:    .ascii "error: shift amount out of range\n"
.Lrv_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for RISC-V\n"
.Lrva_s_nop:   .asciz "nop"
.Lrva_s_wfi:   .asciz "wfi"
.Lrva_s_ebrk:  .asciz "ebreak"
.Lrva_s_ecall: .asciz "ecall"
.Lrva_s_fence: .asciz "fence"
.Lrva_s_ret:   .asciz "ret"
SEC_RELRO
.p2align 3
.Lasm_rv_tab:
    .quad .Lrva_s_nop;   .long 0x00000013, 0
    .quad .Lrva_s_wfi;   .long 0x10500073, 0
    .quad .Lrva_s_ebrk;  .long 0x00100073, 0
    .quad .Lrva_s_ecall; .long 0x00000073, 0
    .quad .Lrva_s_fence; .long 0x0FF0000F, 0
    .quad .Lrva_s_ret;   .long 0x00008067, 0
    .quad 0, 0
