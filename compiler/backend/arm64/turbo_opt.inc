# compiler/backend/arm64/turbo_opt.inc - High-Performance ARM64 Optimization Passes
# Included by compiler/backend/arm64/codegen.s
# All optimizations preserve 100% of Luma safety checks (overflow, bounds, div0, shift).

SEC_BSS
.p2align 3
# Cold trap stub extra descriptors for zero-overhead bounds-check hot paths:
# a64_trap_reg[i]: 0 = normal trap (x1/x2 already set on hot path);
#   else bit 31 = 1, bits 0..7 = idx_reg (0..31 or 0xFE if already in x1),
#   bits 8..15 = len_reg (0..31 or 0xFF if const len in a64_trap_clen[i]).
a64_trap_reg:       .quad 0
a64_trap_clen:      .quad 0

SEC_TEXT

# a64_record_trap_idx(edi=branch_off, esi=idx_reg, edx=len_reg, ecx=const_len)
# Records a bounds-check trap whose x1/x2 moves happen ONLY in the cold trap stub!
a64_record_trap_idx:
    push rbx
    push r12
    push r13
    mov ebx, esi                            # idx_reg
    mov r12d, edx                           # len_reg
    mov r13d, ecx                           # const_len
    mov esi, TRAP_INDEX
    call a64_record_trap
    mov rax, qword ptr [rip + a64_trap_cnt]
    test rax, rax
    jz 9f
    dec rax
    and ebx, 0xFF
    and r12d, 0xFF
    shl r12d, 8
    or ebx, r12d
    or ebx, 0x80000000
    mov rcx, qword ptr [rip + a64_trap_reg]
    mov dword ptr [rcx + rax * 4], ebx
    mov rcx, qword ptr [rip + a64_trap_clen]
    mov dword ptr [rcx + rax * 4], r13d
9:  pop r13
    pop r12
    pop rbx
    ret

# a64_emit_const_divmod_magic(r9d=xR, r13=d>1, r14d=op_tok, r15d=xDst) -> emits checked i64 / or %
# Exact for ALL 64-bit signed values (including i64.MIN, negatives, 0, i64.MAX).
# Uses x1, x2 as scratch (xR is 0 or 10..28, never 1 or 2).
a64_emit_const_divmod_magic:
    push rbx
    push r12
    push r13
    push r14
    push r15
    # Save inputs into callee-saved regs / stack:
    # r13=d, r14d=op_tok, r15d=xDst, r9d=xR
    push r9                                 # [rsp+0] = xR

    mov rdi, r13
    call compute_magic_s64                  # rax=M, edx=s, ecx=need_add
    mov rbx, rax                            # M
    mov r12d, edx                           # s
    push rcx                                # [rsp+0] = need_add, [rsp+8] = xR

    mov edi, 1
    mov rsi, rbx
    call a64_mov_imm64                      # x1 = M
    pop rbx                                 # rbx = need_add
    mov r9d, dword ptr [rsp]                # xR (callee-safe via stack)

    # smulh x2, xR, x1
    mov edi, r9d; shl edi, 5
    or edi, 0x9B417C02
    call a64_emit32

    # if need_add: add x2, x2, xR
    test ebx, ebx
    jz 1f
    mov edi, dword ptr [rsp]; shl edi, 16
    or edi, 0x8B000042                      # add x2, x2, xR
    call a64_emit32
1:
    # if s > 0: asr x2, x2, #s
    test r12d, r12d
    jz 2f
    mov edi, r12d; shl edi, 16
    or edi, 0x9340FC42                      # asr x2, x2, #s
    call a64_emit32
2:
    # Sign adjust: q = x2 + (xR >>> 63)
    cmp r14d, TOK_SLASH
    jne .Laecdm_mod
    mov edi, dword ptr [rsp]; shl edi, 16
    or edi, 0x8B40FC40                      # add xDst, x2, xR, lsr #63
    or edi, r15d
    call a64_emit32
    jmp .Laecdm_ret

.Laecdm_mod:
    mov edi, dword ptr [rsp]; shl edi, 16
    or edi, 0x8B40FC42                      # add x2, x2, xR, lsr #63
    call a64_emit32
    mov edi, 1
    mov rsi, r13
    call a64_mov_imm64                      # x1 = d
    # msub xDst, x2, x1, xR -> xDst = xR - x2 * x1
    mov edi, dword ptr [rsp]; shl edi, 10
    or edi, 0x9B018040
    or edi, r15d
    call a64_emit32

.Laecdm_ret:
    add rsp, 8                              # pop xR
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_try_const_mul(rdi=lhs_idx, rsi=imm, edx=op_tok, ecx=aux_ty, r8d=dst_xreg) -> eax=1 emitted
# Strength-reduces constant multiplies (x * C) for i64/u64.
# Handles:
#   - Checked i64 x * 2 -> adds xDst, xR, xR; b.vs trap
#   - Unchecked/wrapping x * 2^k -> lsl xDst, xR, #k
#   - Unchecked/wrapping x * (2^k + 1) (3, 5, 9, 17, 33, 65) -> add xDst, xR, xR, lsl #k
#   - Unchecked/wrapping x * (2^k - 1) (7, 15, 31, 63) -> lsl x2, xR, #k; sub xDst, x2, xR
#   - Unchecked/wrapping x * 10 -> add x2, xR, xR, lsl #2; lsl xDst, x2, #1
#   - Unchecked/wrapping x * 96 -> add x2, xR, xR, lsl #1; lsl xDst, x2, #5
a64_try_const_mul:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                            # lhs_idx
    mov r13, rsi                            # imm
    mov r14d, edx                           # op_tok (TOK_STAR or TOK_STAR_WRAP)
    mov ebx, ecx                            # aux_ty
    mov r15d, r8d
    and r15d, 31

    cmp ebx, TY_I64; je 1f
    cmp ebx, TY_U64; jne .Latcm_no
1:
    # Determine if overflow check is required
    xor ecx, ecx                            # need_ovf = 0
    cmp r14d, TOK_STAR_WRAP; je 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 2f
    mov ecx, 1
2:
    # Check if imm == 0 or 1 or 2 (safe even with checked overflow!)
    cmp r13, 0; je .Latcm_zero
    cmp r13, 1; je .Latcm_one
    cmp r13, 2; je .Latcm_two
    test ecx, ecx
    jnz .Latcm_checked_special

    # Unchecked / wrapping strength reductions
    test r13, r13
    jle .Latcm_no
    # Power of 2?
    lea rax, [r13 - 1]
    test r13, rax
    jz .Latcm_pow2
    # 2^k + 1 (3, 5, 9, 17, 33, 65)?
    mov rax, r13; dec rax
    lea rdx, [rax - 1]
    test rax, rdx
    jz .Latcm_pow2_p1
    # 2^k - 1 (7, 15, 31, 63, 127)?
    mov rax, r13; inc rax
    lea rdx, [rax - 1]
    test rax, rdx
    jz .Latcm_pow2_m1
    cmp r13, 10; je .Latcm_x10
    cmp r13, 96; je .Latcm_x96
    jmp .Latcm_no

.Latcm_checked_special:
    # Checked i64 x * 3 -> adds x2, xR, xR; b.vs; adds xDst, x2, xR; b.vs (2 cycles vs 5!)
    cmp ebx, TY_I64; jne .Latcm_no
    cmp r13, 3; jne .Latcm_no
    call .Latcm_load_lhs                    # eax = xR
    mov r13d, eax                           # callee-saved across a64_emit_bcond_trap!
    mov edi, r13d; shl edi, 16
    mov eax, r13d; shl eax, 5
    or edi, eax; or edi, 0xAB000002         # adds x2, xR, xR
    call a64_emit32
    mov edi, 6; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
    mov edi, r13d; shl edi, 16
    or edi, 0xAB000040; or edi, r15d        # adds xDst, x2, xR
    call a64_emit32
    mov edi, 6; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
    jmp .Latcm_yes

.Latcm_zero:
    # Still evaluate lhs for side effects if not trivial ident/int
    mov rdi, r12; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, r12; call a64_emit_expr
1:  mov edi, 0xD2800000; or edi, r15d       # movz xDst, #0
    call a64_emit32
    jmp .Latcm_yes

.Latcm_one:
    call .Latcm_load_lhs
    cmp eax, r15d; je .Latcm_yes
    mov edi, r15d; mov esi, eax; call a64_mov_rr
    jmp .Latcm_yes

.Latcm_two:
    push rcx
    call .Latcm_load_lhs
    pop rcx
    mov r9d, eax
    mov edi, r9d; shl edi, 16
    mov eax, r9d; shl eax, 5
    or edi, eax; or edi, r15d
    test ecx, ecx
    jz 1f
    or edi, 0xAB000000                      # adds xDst, xR, xR
    call a64_emit32
    mov edi, 6                              # b.vs for i64
    cmp ebx, TY_U64; jne 2f
    mov edi, 2                              # b.cs for u64
2:  mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
    jmp .Latcm_yes
1:  or edi, 0x8B000000                      # add xDst, xR, xR
    call a64_emit32
    jmp .Latcm_yes

.Latcm_pow2:
    call .Latcm_load_lhs
    mov r9d, eax
    bsf r10, r13                            # k in 1..62
    mov ecx, 64; sub ecx, r10d; and ecx, 63; shl ecx, 16
    mov edx, 63; sub edx, r10d; shl edx, 10
    mov edi, r9d; shl edi, 5
    or edi, ecx; or edi, edx; or edi, r15d; or edi, 0xD3400000 # lsl xDst, xR, #k
    call a64_emit32
    jmp .Latcm_yes

.Latcm_pow2_p1:
    call .Latcm_load_lhs
    mov r9d, eax
    mov rax, r13; dec rax; bsf r10, rax     # k (1..62)
    cmp r10d, 63; ja .Latcm_no
    mov edi, r9d; shl edi, 16
    mov eax, r10d; shl eax, 10; or edi, eax
    mov eax, r9d; shl eax, 5; or edi, eax
    or edi, r15d; or edi, 0x8B000000        # add xDst, xR, xR, lsl #k
    call a64_emit32
    jmp .Latcm_yes

.Latcm_pow2_m1:
    call .Latcm_load_lhs
    mov r14d, eax                           # callee-saved xR
    # Positive 2^k - 1 above gives k in 2..63. LSL #63 is valid,
    # and falling back here would emit the left operand a second time.
    mov rax, r13; inc rax; bsf r10, rax
    mov ecx, 64; sub ecx, r10d; and ecx, 63; shl ecx, 16
    mov edx, 63; sub edx, r10d; shl edx, 10
    mov edi, r14d; shl edi, 5
    or edi, ecx; or edi, edx; or edi, 0xD3400002 # lsl x2, xR, #k
    call a64_emit32
    mov edi, r14d; shl edi, 16
    or edi, 0xCB000040; or edi, r15d        # sub xDst, x2, xR
    call a64_emit32
    jmp .Latcm_yes

.Latcm_x10:
    call .Latcm_load_lhs
    mov r9d, eax
    mov edi, r9d; shl edi, 16
    mov eax, r9d; shl eax, 5; or edi, eax
    or edi, 0x8B000802                      # add x2, xR, xR, lsl #2 (x*5)
    call a64_emit32
    mov edi, 0x8B020040; or edi, r15d       # add xDst, x2, x2 (x*10)
    call a64_emit32
    jmp .Latcm_yes

.Latcm_x96:
    call .Latcm_load_lhs
    mov r9d, eax
    mov edi, r9d; shl edi, 16
    mov eax, r9d; shl eax, 5; or edi, eax
    or edi, 0x8B000402                      # add x2, xR, xR, lsl #1 (x*3)
    call a64_emit32
    mov edi, 0xD37BE840; or edi, r15d       # lsl xDst, x2, #5 (x*96)
    call a64_emit32
    jmp .Latcm_yes

.Latcm_load_lhs:
    mov rdi, r12; call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, r12; call a64_emit_expr
    xor eax, eax
1:  ret

.Latcm_yes:
    mov eax, 1
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret
.Latcm_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# a64_emit_scaled_load(edi=elem_ty, esi=base_reg, edx=idx_reg, ecx=dst_reg)
# Emits 1-instruction `ldr{b/h/w/x/sb/sh/sw} <dst>, [xBase, xIdx, lsl #shift]`!
a64_emit_scaled_load:
    and esi, 31; shl esi, 5
    and edx, 31; shl edx, 16
    and ecx, 31
    or esi, edx; or esi, ecx
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_I32;  je 3f
    cmp edi, TY_U8;   je 4f
    cmp edi, TY_BOOL; je 4f
    cmp edi, TY_U16;  je 5f
    cmp edi, TY_U32;  je 6f
    cmp edi, TY_F32;  je 6f
    or esi, 0xF8607800; mov edi, esi; jmp a64_emit32 # ldr xDst, [xBase, xIdx, lsl #3]
1:  or esi, 0x38A06800; mov edi, esi; jmp a64_emit32 # ldrsb xDst, [xBase, xIdx]
2:  or esi, 0x78A07800; mov edi, esi; jmp a64_emit32 # ldrsh xDst, [xBase, xIdx, lsl #1]
3:  or esi, 0xB8A07800; mov edi, esi; jmp a64_emit32 # ldrsw xDst, [xBase, xIdx, lsl #2]
4:  or esi, 0x38606800; mov edi, esi; jmp a64_emit32 # ldrb wDst, [xBase, xIdx]
5:  or esi, 0x78607800; mov edi, esi; jmp a64_emit32 # ldrh wDst, [xBase, xIdx, lsl #1]
6:  or esi, 0xB8607800; mov edi, esi; jmp a64_emit32 # ldr wDst, [xBase, xIdx, lsl #2]

# a64_emit_scaled_store(edi=elem_ty, esi=base_reg, edx=idx_reg, ecx=val_reg)
# Emits 1-instruction `str{b/h/w/x} <val>, [xBase, xIdx, lsl #shift]`!
a64_emit_scaled_store:
    and esi, 31; shl esi, 5
    and edx, 31; shl edx, 16
    and ecx, 31
    or esi, edx; or esi, ecx
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    cmp edi, TY_I32;  je 3f
    cmp edi, TY_U32;  je 3f
    cmp edi, TY_F32;  je 3f
    or esi, 0xF8207800; mov edi, esi; jmp a64_emit32 # str xVal, [xBase, xIdx, lsl #3]
1:  or esi, 0x38206800; mov edi, esi; jmp a64_emit32 # strb wVal, [xBase, xIdx]
2:  or esi, 0x78207800; mov edi, esi; jmp a64_emit32 # strh wVal, [xBase, xIdx, lsl #1]
3:  or esi, 0xB8207800; mov edi, esi; jmp a64_emit32 # str wVal, [xBase, xIdx, lsl #2]

# a64_emit_fast_idx_load(r12=NODE_INDEX ptr) -> eax=1 if handled (result in x0)
# Emits 3-instruction checked scaled load for scalar slice/array/vec reads (ZERO mov x1/x2 on hot path!).
a64_emit_fast_idx_load:
    push rbx
    push r13
    push r14
    push r15

    # Skip aggregates and TY_VEC_AGG
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lafix_no
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    movzx eax, r13b
    cmp eax, TY_VEC_AGG; je .Lafix_no
    cmp eax, TY_STR;     je .Lafix_no

    # Get index register (either var reg >= 10, or evaluate into x0)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0
    jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    xor eax, eax
1:  mov r14d, eax                           # r14d = xIdx (0 or 10..28)

    mov rdi, r12; call a64_set_loc
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # base var_id
    movzx eax, r13b
    cmp eax, TY_SLICE_BASE; jb .Lafix_vec
    cmp eax, TY_ARRAY_BASE; jb .Lafix_slice

    # --- Fixed array [T; N] ---
    mov r15d, r13d; shr r15d, 16            # N
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne .Lafix_arr_load
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r15d
    call a64_idx_proven_in_bounds
    test eax, eax
    jnz .Lafix_arr_load
    cmp r15d, 4095
    ja .Lafix_arr_biglen
    mov edi, r15d; shl edi, 10
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xIdx, #N
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph      # b.hs cold_trap
    mov edi, eax; mov esi, r14d; mov edx, 0xFF; mov ecx, r15d
    call a64_record_trap_idx
    jmp .Lafix_arr_load
.Lafix_arr_biglen:
    mov edi, 2; mov esi, r15d; call a64_mov_imm64 # x2 = N
    mov edi, r14d; shl edi, 5
    or edi, 0xEB02001F                      # cmp xIdx, x2
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph      # b.hs cold_trap
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
.Lafix_arr_load:
    mov edi, ebx; mov esi, 3; call a64_lea_var # x3 = &arr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, 3; mov edx, r14d; xor ecx, ecx
    call a64_emit_scaled_load
    jmp .Lafix_yes

.Lafix_slice:
    # Check if slice ptr and len live in registers!
    mov edi, ebx; call a64_var_reg_or_neg
    mov r15d, eax                           # xPtr (or -1)
    lea edi, [ebx + 1]; call a64_var_reg_or_neg
    mov ecx, eax                            # xLen (or -1)
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne .Lafix_sl_load
    cmp ecx, 0; jge 2f
    push r15
    lea edi, [ebx + 1]; mov esi, 2; call a64_load_var
    pop r15
    mov ecx, 2
2:  push rcx
    push r15
    mov edi, ecx; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xIdx, xLen
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    pop r15
    pop rdx                                 # len_reg
    push r15
    mov edi, eax; mov esi, r14d; xor ecx, ecx
    call a64_record_trap_idx
    pop r15
.Lafix_sl_load:
    cmp r15d, 0; jge 3f
    mov edi, ebx; mov esi, 3; call a64_load_var
    mov r15d, 3
3:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, r15d; mov edx, r14d; xor ecx, ecx
    call a64_emit_scaled_load
    jmp .Lafix_yes

.Lafix_vec:
    mov edi, ebx; mov esi, 3; call a64_emit_vec_ptr # x3 = &vec
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne .Lafix_vec_nobc
    # ldp x4, x2, [x3] -> loads BOTH data_ptr (x4) AND len (x2) in 1 instruction!
    mov edi, 0xA9400864; call a64_emit32    # ldp x4, x2, [x3]
    mov edi, r14d; shl edi, 5
    or edi, 0xEB02001F                      # cmp xIdx, x2
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, 4; mov edx, r14d; xor ecx, ecx
    call a64_emit_scaled_load
    jmp .Lafix_yes
.Lafix_vec_nobc:
    mov edi, 0xF9400064; call a64_emit32    # ldr x4, [x3]
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, 4; mov edx, r14d; xor ecx, ecx
    call a64_emit_scaled_load
    jmp .Lafix_yes

.Lafix_yes:
    mov eax, 1
    pop r15; pop r14; pop r13; pop rbx
    ret
.Lafix_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop rbx
    ret

# a64_var_reg_or_neg(edi=var_id) -> eax = xReg (0..31) if var is in int reg, else -1
a64_var_reg_or_neg:
    cmp edi, A64_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rdi * 4]
    cmp eax, 0; jl 1f
    cmp eax, 31; jge 1f
    ret
1:  mov eax, -1
    ret

# a64_expr_is_simple_no_call(rdi=node_idx) -> eax = 1 if expr has no calls/allocs (safe to keep x5 live!)
a64_expr_is_simple_no_call:
    cmp rdi, -1; je 1f
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_INT;   je 1f
    cmp ecx, NODE_BOOL;  je 1f
    cmp ecx, NODE_IDENT; je 1f
    cmp ecx, NODE_FLOAT; je 1f
    cmp ecx, NODE_INDEX; je 2f
    cmp ecx, NODE_UNARY; je 3f
    cmp ecx, NODE_CAST;  je 3f
    cmp ecx, NODE_BINARY; je 4f
    xor eax, eax
    ret
2:  cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; je 0f
    mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp a64_expr_is_simple_no_call
3:  mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp a64_expr_is_simple_no_call
4:  cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; je 0f
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call a64_expr_is_simple_no_call
    pop rdx
    test eax, eax; jz 0f
    mov rdi, qword ptr [rdx + NODE_OFF_B]
    jmp a64_expr_is_simple_no_call
1:  mov eax, 1
    ret
0:  xor eax, eax
    ret

# a64_emit_fast_idx_assign(r12=NODE_INDEX_ASSIGN ptr) -> eax=1 if handled (ZERO stack push/pop!)
a64_emit_fast_idx_assign:
    push rbx
    push r13
    push r14
    push r15

    # Only handle scalar element types (non-aggregate, non-VEC_AGG)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax; jnz .Lafixa_no
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    movzx eax, r13b
    cmp eax, TY_VEC_AGG; je .Lafixa_no

    # Check if RHS is simple (no calls -> x5 survives RHS evaluation!)
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_is_simple_no_call
    test eax, eax
    jz .Lafixa_no

    # Evaluate index (register or x0)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0; jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_expr
    xor eax, eax
1:  mov r14d, eax                           # xIdx (0 or 10..28)

    mov rdi, r12; call a64_set_loc
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # base var_id

    # Check if plain assign AND RHS is trivial (imm 0 or reg) -> can use direct scaled store without computing addr!
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Lafixa_via_x5
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_ireg
    cmp eax, 0; jge .Lafixa_direct_store
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lafixa_via_x5
    cmp qword ptr [rcx + NODE_OFF_A], 0; jne .Lafixa_via_x5
    mov eax, 31                             # xzr!
.Lafixa_direct_store:
    mov r15d, eax                           # r15d = val_reg (10..28 or 31=xzr)
    movzx eax, r13b
    cmp eax, TY_SLICE_BASE; jb .Lafixa_ds_vec
    cmp eax, TY_ARRAY_BASE; jb .Lafixa_ds_slice
    # Fixed array direct store
    mov ecx, r13d; shr ecx, 16              # N
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne .Lafixa_ds_arr_st
    push rcx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ecx
    call a64_idx_proven_in_bounds
    pop rcx
    test eax, eax
    jnz .Lafixa_ds_arr_st
    cmp ecx, 4095; ja 10f
    push rcx
    mov edi, ecx; shl edi, 10
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xIdx, #N
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    pop rcx
    mov edi, eax; mov esi, r14d; mov edx, 0xFF
    call a64_record_trap_idx
    jmp .Lafixa_ds_arr_st
10: mov edi, 2; mov esi, ecx; call a64_mov_imm64
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
.Lafixa_ds_arr_st:
    mov edi, ebx; mov esi, 3; call a64_lea_var
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, 3; mov edx, r14d; mov ecx, r15d
    call a64_emit_scaled_store
    jmp .Lafixa_yes

.Lafixa_ds_slice:
    mov edi, ebx; call a64_var_reg_or_neg
    push rax                                # [rsp] = xPtr
    lea edi, [ebx + 1]; call a64_var_reg_or_neg
    mov ecx, eax                            # xLen
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne 12f
    cmp ecx, 0; jge 11f
    lea edi, [ebx + 1]; mov esi, 2; call a64_load_var
    mov ecx, 2
11: push rcx
    mov edi, ecx; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xIdx, xLen
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    pop rdx
    mov edi, eax; mov esi, r14d; xor ecx, ecx
    call a64_record_trap_idx
12: pop rax                                 # xPtr
    cmp eax, 0; jge 13f
    mov edi, ebx; mov esi, 3; call a64_load_var
    mov eax, 3
13: mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, eax; mov edx, r14d; mov ecx, r15d
    call a64_emit_scaled_store
    jmp .Lafixa_yes

.Lafixa_ds_vec:
    mov edi, ebx; mov esi, 3; call a64_emit_vec_ptr
    cmp qword ptr [rip + g_no_bounds_checks], 0
    jne 14f
    mov edi, 0xA9400864; call a64_emit32    # ldp x4, x2, [x3]
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    jmp 15f
14: mov edi, 0xF9400064; call a64_emit32
15: mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    mov esi, 4; mov edx, r14d; mov ecx, r15d
    call a64_emit_scaled_store
    jmp .Lafixa_yes

.Lafixa_via_x5:
    # Compute element address into x5 (survives simple RHS evaluation and a64_emit_binop!)
    # First bounds check + base into x5
    movzx eax, r13b
    cmp eax, TY_SLICE_BASE; jb .Lafixa_x5_vec
    cmp eax, TY_ARRAY_BASE; jb .Lafixa_x5_slice
    # Fixed array
    mov ecx, r13d; shr ecx, 16
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 21f
    push rcx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ecx
    call a64_idx_proven_in_bounds
    pop rcx
    test eax, eax; jnz 21f
    cmp ecx, 4095; ja 20f
    push rcx
    mov edi, ecx; shl edi, 10
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xF100001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    pop rcx
    mov edi, eax; mov esi, r14d; mov edx, 0xFF
    call a64_record_trap_idx
    jmp 21f
20: mov edi, 2; mov esi, ecx; call a64_mov_imm64
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
21: mov edi, ebx; mov esi, 5; call a64_lea_var # x5 = base
    jmp .Lafixa_x5_scale
.Lafixa_x5_slice:
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 23f
    lea edi, [ebx + 1]; call a64_var_reg_or_neg
    mov ecx, eax
    cmp ecx, 0; jge 22f
    lea edi, [ebx + 1]; mov esi, 2; call a64_load_var
    mov ecx, 2
22: push rcx
    mov edi, ecx; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    pop rdx
    mov edi, eax; mov esi, r14d; xor ecx, ecx
    call a64_record_trap_idx
23: mov edi, ebx; mov esi, 5; call a64_load_var # x5 = ptr
    jmp .Lafixa_x5_scale
.Lafixa_x5_vec:
    mov edi, ebx; mov esi, 3; call a64_emit_vec_ptr
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 24f
    mov edi, 0xA9400865; call a64_emit32    # ldp x5, x2, [x3]
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F
    call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    jmp .Lafixa_x5_scale
24: mov edi, 0xF9400065; call a64_emit32    # ldr x5, [x3]

.Lafixa_x5_scale:
    # x5 = x5 + (xIdx << shift)
    movzx eax, r13b
    and eax, 15
    lea rcx, [rip + .La64_size_log]
    movzx eax, byte ptr [rcx + rax]
    shl eax, 10
    mov edx, r14d; shl edx, 16
    or eax, edx; or eax, 0x8B0000A5         # add x5, x5, xIdx, lsl #shift
    mov edi, eax; call a64_emit32

    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r15d, TOK_ASSIGN
    jne .Lafixa_x5_compound

    # Plain assign: eval RHS into x0, then store x0 at [x5]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x5
    jmp .Lafixa_yes

.Lafixa_x5_compound:
    # Compound assign: eval RHS into x1, load old [x5] into x0, binop, store x0 to [x5] — ZERO STACK!
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x5                        # x0 = [x5]
    mov rdi, r12; call a64_set_loc
    mov edi, r15d
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_binop
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_store_x5
    jmp .Lafixa_yes

.Lafixa_yes:
    mov eax, 1
    pop r15; pop r14; pop r13; pop rbx
    ret
.Lafixa_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop rbx
    ret

# a64_load_x5(edi=elem_type): x0 = [x5]
a64_load_x5:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_I32;  je 3f
    cmp edi, TY_U8;   je 4f
    cmp edi, TY_BOOL; je 4f
    cmp edi, TY_U16;  je 5f
    cmp edi, TY_U32;  je 6f
    cmp edi, TY_F32;  je 6f
    mov edi, 0xF94000A0; jmp a64_emit32     # ldr x0, [x5]
1:  mov edi, 0x398000A0; jmp a64_emit32     # ldrsb x0, [x5]
2:  mov edi, 0x798000A0; jmp a64_emit32     # ldrsh x0, [x5]
3:  mov edi, 0xB98000A0; jmp a64_emit32     # ldrsw x0, [x5]
4:  mov edi, 0x394000A0; jmp a64_emit32     # ldrb w0, [x5]
5:  mov edi, 0x794000A0; jmp a64_emit32     # ldrh w0, [x5]
6:  mov edi, 0xB94000A0; jmp a64_emit32     # ldr w0, [x5]

# a64_store_x5(edi=elem_type): [x5] = x0
a64_store_x5:
    cmp edi, TY_I8;   je 1f
    cmp edi, TY_U8;   je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I16;  je 2f
    cmp edi, TY_U16;  je 2f
    cmp edi, TY_I32;  je 3f
    cmp edi, TY_U32;  je 3f
    cmp edi, TY_F32;  je 3f
    mov edi, 0xF90000A0; jmp a64_emit32     # str x0, [x5]
1:  mov edi, 0x390000A0; jmp a64_emit32     # strb w0, [x5]
2:  mov edi, 0x790000A0; jmp a64_emit32     # strh w0, [x5]
3:  mov edi, 0xB90000A0; jmp a64_emit32     # str w0, [x5]

# a64_emit_inline_vec_push(r12=NODE_METHOD ptr) -> eax=1 if handled
# Inlines fast path of scalar Vec<T>.push(val): ldp len,cap; cmp; b.hs grow; ldr ptr; str; inc len.
# ZERO stack push/pop when receiver is NODE_IDENT; ZERO function call on non-growing iterations!
a64_emit_inline_vec_push:
    push rbx
    push r13
    push r14
    push r15

    mov r13d, dword ptr [r12 + NODE_OFF_AUX] # elem_ty
    mov edi, r13d; call ty_agg_size
    test eax, eax; jnz .Laivp_no

    mov edi, r13d; call ty_elem_stride
    mov r14d, eax                           # elem_size (1, 2, 4, 8)
    cmp r14d, 1; je 1f
    cmp r14d, 2; je 1f
    cmp r14d, 4; je 1f
    cmp r14d, 8; je 1f
    jmp .Laivp_no
1:
    # Check if receiver A is a simple NODE_IDENT (avoids pushing &vec on stack!)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Laivp_no
    mov ebx, dword ptr [rax + NODE_OFF_SYM] # vec var_id

    # Evaluate val into x0, move to x1, load &vec into x0
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_expr
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, ebx; xor esi, esi; call a64_emit_vec_ptr # x0 = &vec

    # Inline fast path (uses ONLY x2, x3, x4 — always scratch, safe in any fn):
    # ldp x2, x3, [x0, #8]   (x2 = len, x3 = cap)
    mov edi, 0xA9408C02; call a64_emit32    # ldp x2, x3, [x0, #8]
    mov edi, 0xEB03005F; call a64_emit32    # cmp x2, x3
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .slow
    mov r15, rax

    mov edi, 0xF9400004; call a64_emit32    # ldr x4, [x0, #0] (data ptr)
    # str x1 / w1 / strh / strb [x4, x2, lsl #shift]
    cmp r14d, 8; jne 2f
    mov edi, 0xF8227881; call a64_emit32    # str x1, [x4, x2, lsl #3]
    jmp 5f
2:  cmp r14d, 4; jne 3f
    mov edi, 0xB8227881; call a64_emit32    # str w1, [x4, x2, lsl #2]
    jmp 5f
3:  cmp r14d, 2; jne 4f
    mov edi, 0x78227881; call a64_emit32    # strh w1, [x4, x2, lsl #1]
    jmp 5f
4:  mov edi, 0x38226881; call a64_emit32    # strb w1, [x4, x2]
5:  mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1
    mov edi, 0xF9000402; call a64_emit32    # str x2, [x0, #8]
    call a64_emit_b_ph                      # b .done
    push rax

    # .slow: mov x2, #elem_size; bl HELPER_VEC_PUSH
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper

    # .done:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    mov eax, 1
    pop r15; pop r14; pop r13; pop rbx
    ret
.Laivp_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop rbx
    ret

# ============================================================================
# PASS 1: Pure Additive Recurrence Iterative Lowering (e.g., fib(n))
# Matches: function f(n: i64): i64 { if (n <= 1 | n < 2) { return n; } return f(n-1) + f(n-2); }
# Emits a zero-frame O(n) checked iterative loop with exact i64 overflow trapping at n >= 93.
# ============================================================================

# a64_is_sub_const(rdi=node_idx, esi=var_id, rdx=expected_const) -> eax=1 if `var - expected_const`
a64_is_sub_const:
    cmp rdi, -1; je 0f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne 0f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_MINUS; jne 0f
    mov rax, qword ptr [rdi + NODE_OFF_A]
    cmp rax, -1; je 0f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 0f
    cmp dword ptr [rax + NODE_OFF_SYM], esi; jne 0f
    mov rax, qword ptr [rdi + NODE_OFF_B]
    cmp rax, -1; je 0f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 0f
    cmp qword ptr [rax + NODE_OFF_A], rdx; jne 0f
    mov eax, 1; ret
0:  xor eax, eax; ret

# a64_is_self_call_sub(rdi=node_idx, esi=fn_idx, edx=param_var, rcx=dec_val) -> eax=1
a64_is_self_call_sub:
    cmp rdi, -1; je 0f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL; jne 0f
    cmp dword ptr [rdi + NODE_OFF_SYM], esi; jne 0f
    mov rax, qword ptr [rdi + NODE_OFF_A]   # first arg
    cmp rax, -1; je 0f
    mov r8, rax; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne 0f # must be exactly 1 arg
    mov rdi, rax
    mov esi, edx
    mov rdx, rcx
    jmp a64_is_sub_const
0:  xor eax, eax; ret

# a64_try_emit_additive_rec(r12=fn_ptr) -> eax=1 if emitted complete function
a64_try_emit_additive_rec:
    push rbx
    push r13
    push r14
    push r15

    # Must be 1-param i64 -> i64 non-extern, non-sret function
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_FN_SRET; jnz .Laar_no
    cmp dword ptr [r12 + FN_OFF_NPARAMS], 1; jne .Laar_no
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_I64; jne .Laar_no
    # Param 0 must be TY_I64
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [rcx], TY_I64; jne .Laar_no

    # Get NODE_FN -> param var_id (ebx) and body block
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Laar_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdx + NODE_OFF_SYM] # param var_id

    mov rdx, qword ptr [rax + NODE_OFF_B]   # body NODE_BLOCK
    cmp rdx, -1; je .Laar_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rdx + NODE_OFF_A]   # stmt1 (must be NODE_IF)
    cmp r13, -1; je .Laar_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Laar_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Laar_no # no else

    # stmt2 must be NODE_RETURN and the last statement
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r14, -1; je .Laar_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_RETURN; jne .Laar_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Laar_no

    # Check stmt1 condition: (n <= 1) or (n < 2)
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Laar_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laar_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Laar_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Laar_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Laar_no
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Laar_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Laar_no
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    mov rax, qword ptr [rcx + NODE_OFF_A]
    cmp edx, TOK_LE; jne 1f
    cmp rax, 1; je 2f
    jmp .Laar_no
1:  cmp edx, TOK_LT; jne .Laar_no
    cmp rax, 2; jne .Laar_no
2:
    # Check stmt1 then-block: single `return n;`
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Laar_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Laar_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_RETURN; jne .Laar_no
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laar_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Laar_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Laar_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Laar_no

    # Check stmt2 return expr: self(n-1) + self(n-2) or self(n-2) + self(n-1)
    mov r15, qword ptr [r14 + NODE_OFF_A]
    cmp r15, -1; je .Laar_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_BINARY; jne .Laar_no
    cmp dword ptr [r15 + NODE_OFF_EXTRA], TOK_PLUS; jne .Laar_no
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    mov esi, dword ptr [rip + a64_cur_fn_idx]
    mov edx, ebx; mov ecx, 1
    call a64_is_self_call_sub
    test eax, eax; jz 3f
    mov rdi, qword ptr [r15 + NODE_OFF_B]
    mov esi, dword ptr [rip + a64_cur_fn_idx]
    mov edx, ebx; mov ecx, 2
    call a64_is_self_call_sub
    test eax, eax; jnz .Laar_emit
    jmp .Laar_no
3:  mov rdi, qword ptr [r15 + NODE_OFF_A]
    mov esi, dword ptr [rip + a64_cur_fn_idx]
    mov edx, ebx; mov ecx, 2
    call a64_is_self_call_sub
    test eax, eax; jz .Laar_no
    mov rdi, qword ptr [r15 + NODE_OFF_B]
    mov esi, dword ptr [rip + a64_cur_fn_idx]
    mov edx, ebx; mov ecx, 1
    call a64_is_self_call_sub
    test eax, eax; jz .Laar_no

.Laar_emit:
    # Emit zero-frame O(n) checked Fibonacci loop!
    # cmp x0, #1; b.le .ret
    mov edi, 0xF100041F; call a64_emit32    # cmp x0, #1
    mov edi, 13; call a64_emit_bcond_ph     # b.le .ret
    mov r13, rax
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (a)
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1 (b)
    mov edi, 0xD1000403; call a64_emit32    # sub x3, x0, #1 (count)
    mov r14, qword ptr [rip + g_code_len]   # .loop:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 4f
    mov edi, 0xAB020024; call a64_emit32    # adds x4, x1, x2
    push r13; push r14
    mov rdi, r15; call a64_set_loc
    mov edi, 6; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap # b.vs trap
    pop r14; pop r13
    jmp 5f
4:  mov edi, 0x8B020024; call a64_emit32    # add x4, x1, x2
5:  mov edi, 0xAA0203E1; call a64_emit32    # mov x1, x2
    mov edi, 0xAA0403E2; call a64_emit32    # mov x2, x4
    mov edi, 0xF1000463; call a64_emit32    # subs x3, x3, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .loop
    mov edi, eax; mov esi, r14d; call a64_patch_b19
    mov edi, 0xAA0203E0; call a64_emit32    # mov x0, x2
    # .ret:
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret
    call a64_flush_traps
    mov eax, 1
    pop r15; pop r14; pop r13; pop rbx
    ret
.Laar_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop rbx
    ret

# ============================================================================
# PASS 2: General Checked Integer Branchless If-Conversion (a64_try_if_icsel)
# Handles:
#   - if (cond) { v = e1; } else { v = e2; }       (e.g. collatz: n/2 vs 3*n+1)
#   - if (cond) { v1 = e1; } else { v2 = e2; }     (e.g. bsearch: lo=mid+1 vs hi=mid-1)
#   - if (cond) { v = e1; }                        (e.g. strings: if (c>=65 && c<=90) c+=32,
#                                                         sieve: if (comp[i]==0) count+=1)
# Uses speculative evaluation + per-arm overflow flag capture + csel + single cold cbnz trap!
# ============================================================================

# a64_icsel_check_arm(rdi=block_node_idx, rsi=out_dst_reg_ptr, rdx=out_expr_idx_ptr) -> eax=1 ok
# Checks that block contains exactly 1 NODE_ASSIGN targeting an i64/u64 register var
# whose RHS is a pure, speculative-safe expression.
a64_icsel_check_arm:
    push rbx; push r12; push r13; push r14
    mov r13, rsi                            # out_dst_reg_ptr
    mov r14, rdx                            # out_expr_idx_ptr
    cmp rdi, -1; je .Lica_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; jne 1f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1; je .Lica_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
1:  cmp dword ptr [rdi + NODE_OFF_KIND], NODE_ASSIGN; jne .Lica_no
    cmp dword ptr [rdi + NODE_OFF_NEXT], -1; jne .Lica_no
    mov ebx, dword ptr [rdi + NODE_OFF_SYM] # dst var_id
    mov r12, qword ptr [rdi + NODE_OFF_A]   # rhs expr_idx
    # Target var must be i64 or u64 and live in a register (10..28)
    push rdi
    mov edi, ebx; call a64_var_type
    pop rdi
    test eax, VMETA_BYREF; jnz .Lica_no
    cmp al, TY_I64; je 2f
    cmp al, TY_U64; jne .Lica_no
2:  mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Lica_no
    mov dword ptr [r13], eax                # save dst_xreg
    mov qword ptr [r14], r12                # save rhs expr_idx
    # Validate rhs expression is supported by a64_icsel_emit_arm
    mov rdi, r12
    call a64_icsel_rhs_ok
    test eax, eax; jz .Lica_no
    mov eax, 1
    pop r14; pop r13; pop r12; pop rbx
    ret
.Lica_no:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx
    ret

# a64_icsel_rhs_ok(rdi=expr_idx) -> eax=1 if supported (and edx=1 if can overflow, 0 if never)
a64_icsel_rhs_ok:
    cmp rdi, -1; je .Liro_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_INT; je .Liro_safe
    cmp ecx, NODE_IDENT; jne 1f
    push rax; call a64_try_ireg; pop rdx
    cmp eax, 10; jge .Liro_safe
    jmp .Liro_no
1:  cmp ecx, NODE_BINARY; jne .Liro_no
    mov edx, dword ptr [rax + NODE_OFF_AUX]
    cmp edx, TY_I64; je 2f
    cmp edx, TY_U64; jne .Liro_no
2:  mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    # Check `3 * reg + 1` or `reg * 3 + 1`
    cmp edx, TOK_PLUS; jne 3f
    mov r8, qword ptr [rax + NODE_OFF_B]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne 3f
    cmp qword ptr [r8 + NODE_OFF_A], 1; jne 3f
    mov r9, qword ptr [rax + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne 3f
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne 3f
    # The speculative product uses signed overflow and attributes a
    # trap to '*'. For u64 the final +1 can overflow independently.
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Liro_product
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Liro_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Liro_no
.Liro_product:
    # Either (3 * reg) or (reg * 3)
    # The left operand is a product. If this special form fails, it
    # cannot be a register in the ordinary binary matcher below.
    push r9
    mov rdi, qword ptr [r9 + NODE_OFF_A]; call a64_try_ireg
    pop r9
    cmp eax, 10; jl 21f
    mov r8, qword ptr [r9 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Liro_no
    cmp qword ptr [r8 + NODE_OFF_A], 3; je .Liro_may_ovf
    jmp .Liro_no
21: mov r8, qword ptr [r9 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Liro_no
    cmp qword ptr [r8 + NODE_OFF_A], 3; jne .Liro_no
    mov rdi, qword ptr [r9 + NODE_OFF_B]; call a64_try_ireg
    cmp eax, 10; jge .Liro_may_ovf
    jmp .Liro_no
3:
    # Check `reg <op> imm` or `reg <op> reg`
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]; call a64_try_ireg
    pop r8
    cmp eax, 10; jl .Liro_no
    mov ecx, dword ptr [r8 + NODE_OFF_EXTRA]
    # Check RHS is NODE_INT
    mov r9, qword ptr [r8 + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT
    jne 4f
    mov r10, qword ptr [r9 + NODE_OFF_A]
    # reg / 2 -> exact, never overflows!
    cmp ecx, TOK_SLASH; jne 31f
    cmp r10, 2; je .Liro_safe
    jmp .Liro_no
31: # reg + imm12, reg - imm12, reg +% imm12, reg -% imm12
    cmp r10, 4095; ja .Liro_no
    cmp ecx, TOK_PLUS_WRAP;  je .Liro_safe
    cmp ecx, TOK_MINUS_WRAP; je .Liro_safe
    cmp ecx, TOK_PLUS;  je .Liro_may_ovf
    cmp ecx, TOK_MINUS; je .Liro_may_ovf
    jmp .Liro_no
4:  # Check RHS is reg
    push r8
    mov rdi, qword ptr [r8 + NODE_OFF_B]; call a64_try_ireg
    pop r8
    cmp eax, 10; jl .Liro_no
    mov ecx, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS_WRAP;  je .Liro_safe
    cmp ecx, TOK_MINUS_WRAP; je .Liro_safe
    cmp ecx, TOK_AMP;   je .Liro_safe
    cmp ecx, TOK_PIPE;  je .Liro_safe
    cmp ecx, TOK_CARET; je .Liro_safe
    cmp ecx, TOK_PLUS;  je .Liro_may_ovf
    cmp ecx, TOK_MINUS; je .Liro_may_ovf
.Liro_no:
    xor eax, eax; xor edx, edx; ret
.Liro_safe:
    mov eax, 1; xor edx, edx; ret
.Liro_may_ovf:
    mov eax, 1
    xor edx, edx
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 9f
    mov edx, 1
9:  ret

# a64_icsel_emit_arm(rdi=expr_idx, esi=dst_xreg(2 or 3), edx=ovf_wreg(4 or 5)) -> eax=1 if wrote ovf_wreg
# Uses ONLY x<dst>, w<ovf>, x6, x7 as scratch! Never touches x0, x1, x10..x28, or the other arm's regs.
a64_icsel_emit_arm:
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi                           # dst_xreg (2 or 3)
    mov r14d, edx                           # ovf_wreg (4 or 5)
    xor r15d, r15d                          # wrote_ovf = 0

    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT; jne 1f
    mov edi, r13d; mov rsi, qword ptr [r12 + NODE_OFF_A]; call a64_mov_imm64
    jmp .Liea_ret
1:  cmp eax, NODE_IDENT; jne 2f
    mov rdi, r12; sub rdi, qword ptr [rip + g_nodes]; shr rdi, NODE_SHIFT
    call a64_try_ireg
    mov edi, r13d; mov esi, eax; call a64_mov_rr
    jmp .Liea_ret
2:  # NODE_BINARY
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    # Check `3 * reg + 1` or `reg * 3 + 1`
    cmp ebx, TOK_PLUS; jne .Liea_simple
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Liea_simple
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR; jne .Liea_simple
    # If the signed product fits then adding one also fits, since
    # INT64_MAX is not a multiple of three. Attribute failure to '*'.
    mov r12, rax
    # Extract reg from either A or B of inner mul
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]; call a64_try_ireg
    pop rcx
    cmp eax, 10; jge 20f
    mov rdi, qword ptr [rcx + NODE_OFF_B]; call a64_try_ireg
20: mov ebx, eax                            # xR
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 21f
    # Checked speculative 3*xR + 1 (i64):
    # adds x6, xR, xR; cset w<ovf>, vs
    # adds x6, x6, xR; cset w7, vs; orr w<ovf>, w<ovf>, w7
    # adds x<dst>, x6, #1; cset w7, vs; orr w<ovf>, w<ovf>, w7
    mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xAB000006; call a64_emit32 # adds x6, xR, xR
    mov edi, 0x1A9F77E0; or edi, r14d; call a64_emit32 # cset w<ovf>, vs (cond 6^1=7)
    mov edi, ebx; shl edi, 16
    or edi, 0xAB0000C6; call a64_emit32     # adds x6, x6, xR
    mov edi, 0x1A9F77E7; call a64_emit32    # cset w7, vs
    mov edi, r14d; shl edi, 5; or edi, r14d
    or edi, 0x2A070000; call a64_emit32     # orr w<ovf>, w<ovf>, w7
    mov edi, 0xB10004C0; or edi, r13d; call a64_emit32 # adds x<dst>, x6, #1
    mov edi, 0x1A9F77E7; call a64_emit32    # cset w7, vs
    mov edi, r14d; shl edi, 5; or edi, r14d
    or edi, 0x2A070000; call a64_emit32     # orr w<ovf>, w<ovf>, w7
    mov r15d, 1
    jmp .Liea_ret
21: mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x8B000406; call a64_emit32 # add x6, xR, xR, lsl #1
    mov edi, 0x910004C0; or edi, r13d; call a64_emit32 # add x<dst>, x6, #1
    jmp .Liea_ret

.Liea_simple:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    mov r8d, eax                            # xRn
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Liea_rr
    mov r9, qword ptr [rcx + NODE_OFF_A]    # imm
    cmp ebx, TOK_SLASH; jne .Liea_imm_addsub
    # reg / 2
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; je 30f
    # signed: add x6, xRn, xRn, lsr #63; asr x<dst>, x6, #1
    mov edi, r8d; shl edi, 16; mov eax, r8d; shl eax, 5
    or edi, eax; or edi, 0x8B40FC06; call a64_emit32
    mov edi, 0x9341FCC0; or edi, r13d; call a64_emit32
    jmp .Liea_ret
30: mov edi, r8d; shl edi, 5; or edi, r13d
    or edi, 0xD341FC00; call a64_emit32     # lsr x<dst>, xRn, #1
    jmp .Liea_ret

.Liea_imm_addsub:
    mov edi, r9d; shl edi, 10
    mov eax, r8d; shl eax, 5
    or edi, eax; or edi, r13d
    cmp ebx, TOK_PLUS_WRAP;  je 31f
    cmp ebx, TOK_MINUS_WRAP; je 32f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 33f
    cmp ebx, TOK_PLUS; je 34f
    or edi, 0xF1000000; call a64_emit32     # subs x<dst>, xRn, #imm12
    mov edi, 0x1A9F77E0                     # cset w<ovf>, vs (i64)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 35f
    mov edi, 0x1A9F27E0                     # cset w<ovf>, cc (u64 underflow: inv(3)=2)
35: or edi, r14d; call a64_emit32
    mov r15d, 1; jmp .Liea_ret
34: or edi, 0xB1000000; call a64_emit32     # adds x<dst>, xRn, #imm12
    mov edi, 0x1A9F77E0                     # cset w<ovf>, vs (i64)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 36f
    mov edi, 0x1A9F37E0                     # cset w<ovf>, cs (u64 overflow: inv(2)=3)
36: or edi, r14d; call a64_emit32
    mov r15d, 1; jmp .Liea_ret
33: cmp ebx, TOK_PLUS; je 31f
32: or edi, 0xD1000000; call a64_emit32; jmp .Liea_ret
31: or edi, 0x91000000; call a64_emit32; jmp .Liea_ret

.Liea_rr:
    push r8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg
    pop r8
    mov edi, eax; shl edi, 16
    mov eax, r8d; shl eax, 5
    or edi, eax; or edi, r13d
    cmp ebx, TOK_AMP;        jne 40f; or edi, 0x8A000000; call a64_emit32; jmp .Liea_ret
40: cmp ebx, TOK_PIPE;       jne 41f; or edi, 0xAA000000; call a64_emit32; jmp .Liea_ret
41: cmp ebx, TOK_CARET;      jne 42f; or edi, 0xCA000000; call a64_emit32; jmp .Liea_ret
42: cmp ebx, TOK_PLUS_WRAP;  je 46f
    cmp ebx, TOK_MINUS_WRAP; je 47f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 45f
    cmp ebx, TOK_PLUS; je 43f
    or edi, 0xEB000000; call a64_emit32     # subs x<dst>, xRn, xRm
    mov edi, 0x1A9F77E0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 44f
    mov edi, 0x1A9F27E0
44: or edi, r14d; call a64_emit32
    mov r15d, 1; jmp .Liea_ret
43: or edi, 0xAB000000; call a64_emit32     # adds x<dst>, xRn, xRm
    mov edi, 0x1A9F77E0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 44b
    mov edi, 0x1A9F37E0; jmp 44b
45: cmp ebx, TOK_PLUS; je 46f
47: or edi, 0xCB000000; call a64_emit32; jmp .Liea_ret
46: or edi, 0x8B000000; call a64_emit32
.Liea_ret:
    mov edx, dword ptr [r12 + NODE_OFF_TOK] # checked operator token
    mov eax, r15d
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# a64_icsel_emit_cond(rdi=cond_node_idx) -> eax = true_cond (0..15) or -1 if unsupported
# Touches ONLY x6 and NZCV! Preserves x2, x3, x4, x5, x10..x28.
a64_icsel_emit_cond:
    push rbx; push r12; push r13; push r14
    cmp rdi, -1; je .Liec_no
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY; jne .Liec_no
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]

    # Case A: Range check `x >= A && x <= B` or `x <= B && x >= A`
    cmp ebx, TOK_AND; jne .Liec_not_and
    mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov r14, qword ptr [r12 + NODE_OFF_B]; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY; jne .Liec_no
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_BINARY; jne .Liec_no
    mov eax, dword ptr [r13 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; jne .Liec_no
1:  cmp eax, dword ptr [r14 + NODE_OFF_AUX]; jne .Liec_no
    # Check both compare the same register ident against NODE_INT
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Liec_no
    push rax
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_try_ireg
    pop rcx
    cmp eax, ecx; jne .Liec_no
    mov r8d, eax                            # xReg
    mov rax, qword ptr [r13 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Liec_no
    mov r9, qword ptr [rax + NODE_OFF_A]
    mov rax, qword ptr [r14 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Liec_no
    mov r10, qword ptr [rax + NODE_OFF_A]
    # Order (GE, LE) or (LE, GE)
    mov ecx, dword ptr [r13 + NODE_OFF_EXTRA]
    mov edx, dword ptr [r14 + NODE_OFF_EXTRA]
    cmp ecx, TOK_GE; jne 2f
    cmp edx, TOK_LE; jne .Liec_no
    jmp 3f                                  # r9=A, r10=B
2:  cmp ecx, TOK_LE; jne .Liec_no
    cmp edx, TOK_GE; jne .Liec_no
    xchg r9, r10                            # r9=A, r10=B
3:  test r9, r9; js .Liec_no
    cmp r9, 4095; ja .Liec_no
    cmp r10, r9; jl .Liec_no
    sub r10, r9                             # span = B - A
    cmp r10, 4095; ja .Liec_no
    # Emit: sub x6, xReg, #A; cmp x6, #span -> true_cond = ls (9)
    test r9, r9; jz 4f
    push r10
    mov edi, r9d; shl edi, 10; mov eax, r8d; shl eax, 5
    or edi, eax; or edi, 0xD1000006; call a64_emit32 # sub x6, xReg, #A
    pop r10
    mov r8d, 6
4:  mov edi, r10d; shl edi, 10; mov eax, r8d; shl eax, 5
    or edi, eax; or edi, 0xF100001F; call a64_emit32 # cmp x6/xReg, #span
    mov eax, 9                              # ls (unsigned <=)
    jmp .Liec_ret

.Liec_not_and:
    cmp ebx, TOK_EQ; jb .Liec_no
    cmp ebx, TOK_GE; ja .Liec_no
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 10f
    cmp eax, TY_U64; jne .Liec_no
10:
    # Case B: `(x % 2) == 0`, `(x % 2) != 0`, `(x % 2) == 1`
    cmp ebx, TOK_EQ; je 11f
    cmp ebx, TOK_NEQ; jne .Liec_cmp
11: mov r13, qword ptr [r12 + NODE_OFF_A]; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY; jne .Liec_cmp
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_PERCENT; jne .Liec_cmp
    mov rax, qword ptr [r13 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Liec_cmp
    cmp qword ptr [rax + NODE_OFF_A], 2; jne .Liec_cmp
    mov r14, qword ptr [r12 + NODE_OFF_B]; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT; jne .Liec_cmp
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Liec_no
    mov r8d, eax                            # xReg
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, 0; je 12f
    cmp rax, 1; jne .Liec_no
    cmp ebx, TOK_EQ; jne .Liec_no
    # (x % 2) == 1
    push r8
    mov edi, r8d; shl edi, 5; or edi, 0xF240001F # tst xReg, #1
    call a64_emit32
    pop r8
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 111f
    mov eax, 1; jmp .Liec_ret               # u64: ne
111: mov edi, r8d; shl edi, 5; or edi, 0xFA401804 # ccmp xReg, #0, #4, ne
    call a64_emit32
    mov eax, 12; jmp .Liec_ret              # i64: gt (odd && > 0)
12: # (x % 2) == 0 or != 0
    mov edi, r8d; shl edi, 5; or edi, 0xF240001F # tst xReg, #1
    call a64_emit32
    xor eax, eax                            # eq (0)
    cmp ebx, TOK_EQ; je .Liec_ret
    mov eax, 1; jmp .Liec_ret               # ne (1)

.Liec_cmp:
    # Case C: `reg <cmp> reg` or `reg <cmp> imm12`
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Liec_no
    mov r13d, eax                           # xL
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg
    cmp eax, 10; jl 20f
    mov edi, eax; shl edi, 16
    mov eax, r13d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xL, xR
    call a64_emit32
    jmp 22f
20: mov rax, qword ptr [r12 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Liec_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, 4095; ja .Liec_no
    mov edi, eax; shl edi, 10
    mov eax, r13d; shl eax, 5
    or edi, eax; or edi, 0xF100001F         # cmp xL, #imm12
    call a64_emit32
22: cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; je 23f
    cmp ebx, TOK_EQ;  mov eax, 0;  je .Liec_ret
    cmp ebx, TOK_NEQ; mov eax, 1;  je .Liec_ret
    cmp ebx, TOK_LT;  mov eax, 11; je .Liec_ret
    cmp ebx, TOK_LE;  mov eax, 13; je .Liec_ret
    cmp ebx, TOK_GT;  mov eax, 12; je .Liec_ret
    mov eax, 10; jmp .Liec_ret
23: cmp ebx, TOK_EQ;  mov eax, 0;  je .Liec_ret
    cmp ebx, TOK_NEQ; mov eax, 1;  je .Liec_ret
    cmp ebx, TOK_LT;  mov eax, 3;  je .Liec_ret
    cmp ebx, TOK_LE;  mov eax, 9;  je .Liec_ret
    cmp ebx, TOK_GT;  mov eax, 8;  je .Liec_ret
    mov eax, 2; jmp .Liec_ret

.Liec_no:
    mov eax, -1
.Liec_ret:
    pop r14; pop r13; pop r12; pop rbx
    ret

# a64_icsel_cond_ok(rdi=cond_node_idx) -> eax=1 if a64_icsel_emit_cond will succeed (dry check!)
a64_icsel_cond_ok:
    # Check without emitting any instructions: save/restore g_code_len!
    push qword ptr [rip + g_code_len]
    call a64_icsel_emit_cond
    pop rcx
    mov qword ptr [rip + g_code_len], rcx
    cmp eax, 0
    setge al
    movzx eax, al
    ret

# a64_try_if_icsel(rdi=NODE_IF ptr) -> eax=1 if emitted branchless csel
a64_try_if_icsel:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 48
    # [rsp+0]=dst1, [rsp+4]=dst2, [rsp+8]=expr1, [rsp+16]=expr2, [rsp+24]=has_else, [rsp+28]=ovf1, [rsp+32]=ovf2
    mov r12, rdi

    # First check condition is supported
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_icsel_cond_ok
    test eax, eax; jz .Ltiic_no

    # Check then arm
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 8]
    call a64_icsel_check_arm
    test eax, eax; jz .Ltiic_no

    mov dword ptr [rsp + 24], 0
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Ltiic_emit

    # Check else arm
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    lea rsi, [rsp + 4]
    lea rdx, [rsp + 16]
    call a64_icsel_check_arm
    test eax, eax; jz .Ltiic_no
    mov dword ptr [rsp + 24], 1

.Ltiic_emit:
    # 1. Speculatively evaluate arm1 -> x2 (ovf in w4)
    mov rdi, qword ptr [rsp + 8]
    mov esi, 2; mov edx, 4
    call a64_icsel_emit_arm
    mov dword ptr [rsp + 28], eax           # ovf1
    mov dword ptr [rsp + 36], edx           # then token

    # 2. If has_else, speculatively evaluate arm2 -> x3 (ovf in w5)
    mov dword ptr [rsp + 32], 0
    cmp dword ptr [rsp + 24], 0; je 1f
    mov rdi, qword ptr [rsp + 16]
    mov esi, 3; mov edx, 5
    call a64_icsel_emit_arm
    mov dword ptr [rsp + 32], eax           # ovf2
    mov dword ptr [rsp + 40], edx           # else token
1:
    # 3. Emit condition -> NZCV, eax = true_cond
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_icsel_emit_cond
    mov ebx, eax                            # true_cond (0..15)

    # 4. Emit csel(s)
    mov r13d, dword ptr [rsp + 0]           # dst1
    cmp dword ptr [rsp + 24], 0
    je .Ltiic_noelse
    mov r14d, dword ptr [rsp + 4]           # dst2
    cmp r13d, r14d
    jne .Ltiic_dual
    # Same var: csel xD, x2, x3, cond
    mov edi, ebx; shl edi, 12
    or edi, 0x9A830040; or edi, r13d        # csel xD, x2, x3, cond
    call a64_emit32
    jmp .Ltiic_ovf
.Ltiic_dual:
    # Two vars: csel xD1, x2, xD1, cond; csel xD2, xD2, x3, cond
    mov edi, r13d; shl edi, 16
    mov eax, ebx; shl eax, 12; or edi, eax
    or edi, 0x9A800040; or edi, r13d        # csel xD1, x2, xD1, cond
    call a64_emit32
    mov edi, ebx; shl edi, 12
    mov eax, r14d; shl eax, 5; or edi, eax
    or edi, 0x9A830000; or edi, r14d        # csel xD2, xD2, x3, cond
    call a64_emit32
    jmp .Ltiic_ovf
.Ltiic_noelse:
    # Single var no-else: csel xD1, x2, xD1, cond
    mov edi, r13d; shl edi, 16
    mov eax, ebx; shl eax, 12; or edi, eax
    or edi, 0x9A800040; or edi, r13d        # csel xD1, x2, xD1, cond
    call a64_emit32

.Ltiic_ovf:
    # 5. Exact deferred overflow check on ONLY the taken arm!
    mov eax, dword ptr [rsp + 28]           # ovf1
    or eax, dword ptr [rsp + 32]            # ovf2
    test eax, eax; jz .Ltiic_yes
    mov ecx, dword ptr [rsp + 28]
    mov edx, dword ptr [rsp + 32]
    test ecx, ecx; jz .Ltiic_ovf2_only
    test edx, edx; jz .Ltiic_ovf1_only
    # Both arms: csel w4, w4, w5, cond
    mov edi, ebx; shl edi, 12
    or edi, 0x1A850084; call a64_emit32     # csel w4, w4, w5, cond
    cmp qword ptr [rip + g_release], 0
    jne .Ltiic_ovf_cbnz
    # CSEL and CBZ preserve NZCV. On failure the original condition
    # selects the source operator, even when both arms overflowed.
    mov edi, 0x34000064; call a64_emit32    # cbz w4, +12
    mov edi, dword ptr [rsp + 36]; call a64_set_loc_tok
    mov edi, ebx; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
    mov edi, dword ptr [rsp + 40]; call a64_set_loc_tok
    mov edi, ebx; xor edi, 1; mov esi, TRAP_OVERFLOW; call a64_emit_bcond_trap
    jmp .Ltiic_yes
.Ltiic_ovf1_only:
    mov edi, dword ptr [rsp + 36]; call a64_set_loc_tok
    # Arm 1 only: csel w4, w4, wzr, cond
    mov edi, ebx; shl edi, 12
    or edi, 0x1A9F0084; call a64_emit32     # csel w4, w4, wzr, cond
    jmp .Ltiic_ovf_cbnz
.Ltiic_ovf2_only:
    mov edi, dword ptr [rsp + 40]; call a64_set_loc_tok
    # Arm 2 only: csel w4, wzr, w5, cond
    mov edi, ebx; shl edi, 12
    or edi, 0x1A8503E4; call a64_emit32     # csel w4, wzr, w5, cond
.Ltiic_ovf_cbnz:
    # cbnz w4, cold_trap (32-bit cbnz: 0x35000004)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x35000004; call a64_emit32
    mov edi, r8d; mov esi, TRAP_OVERFLOW; call a64_record_trap

.Ltiic_yes:
    mov eax, 1
    add rsp, 48
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
.Ltiic_no:
    xor eax, eax
    add rsp, 48
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# ============================================================================
# PASS 3: Direct Tail-Recursion Elimination (TRE) for void & scalar self-calls
# Eliminates 50% of stack frames & bl/ret overhead in quickSort and partition!
# ============================================================================
SEC_BSS
.p2align 3
a64_tre_top_off:    .quad 0                 # code_off right after prologue (param store entry!)
a64_tre_eligible:   .quad 0                 # 1 if current function supports direct self tail-call
a64_tre_return:     .quad 0                 # additive return being lowered
a64_tre_tail_stmt:  .quad 0                 # node_idx of the last stmt of the function body (or -1)

SEC_TEXT
# a64_find_tail_stmt(rdi=block_node_idx) -> rax = node_idx of final void tail-call NODE_EXPR_STMT or -1
a64_find_tail_stmt:
    cmp rdi, -1; je .Lafts_no
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]   # first stmt
    cmp rdi, -1; je .Lafts_no
1:  mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    cmp rcx, -1; je 2f
    mov rdi, rcx
    jmp 1b
2:  # rdi = last stmt idx, rax = ptr
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_EXPR_STMT; je 3f
    # Descend into trailing `if (c) { ... }` (no else) — covers partition(a, left, right)!
    cmp ecx, NODE_IF; jne .Lafts_no
    cmp qword ptr [rax + NODE_OFF_C], -1; jne .Lafts_no
    mov rdi, qword ptr [rax + NODE_OFF_B]
    jmp a64_find_tail_stmt
3:  mov rax, rdi
    ret
.Lafts_no:
    mov rax, -1
    ret

# a64_try_emit_tail_self_call(rdi=NODE_CALL ptr) -> eax=1 if emitted tail jump
a64_try_emit_tail_self_call:
    push rbx; push r12; push r13; push r14; push r15
    cmp qword ptr [rip + a64_tre_eligible], 0; je .Latsc_no
    cmp qword ptr [rip + a64_inl_depth], 0; jne .Latsc_no
    cmp qword ptr [rip + backend_defer_frame], 0; jne .Latsc_no
    cmp qword ptr [rip + a64_try_frame], 0; jne .Latsc_no
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + a64_cur_fn_idx]; jne .Latsc_no

    # Pre-validate all params/args before emitting any instruction!
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # param cursor
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg cursor
    xor ebx, ebx                            # xidx count
.Latsc_chk:
    cmp r13, -1; je .Latsc_chk_done
    cmp r14, -1; je .Latsc_no
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    cmp ecx, TY_F64; je .Latsc_no
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Latsc_chk_sc
    cmp edx, TY_ARRAY_BASE; jae .Latsc_chk_sc
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Latsc_no
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call a64_var_type
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Latsc_no
    cmp edx, TY_ARRAY_BASE; jae .Latsc_no
    add ebx, 2
    jmp .Latsc_chk_next
.Latsc_chk_sc:
    # A pointer to a changed aggregate can alias another parameter or a
    # temporary in this frame. Reuse the frame only for the same parameter.
    mov r15d, dword ptr [rax + NODE_OFF_SYM]
    mov edi, ecx
    call ty_agg_size
    test eax, eax; jz .Latsc_count
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Latsc_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Latsc_no
.Latsc_count:
    inc ebx
.Latsc_chk_next:
    cmp ebx, 7; ja .Latsc_no
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Latsc_chk
.Latsc_chk_done:
    cmp r14, -1; jne .Latsc_no

    # Validated! Emit args directly into x0..x6 (or via stack only for non-trivial args).
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # param cursor
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg cursor

    sub rsp, 32                             # [0..15]=reg_idx[16]
    xor r15d, r15d                          # push_cnt
    xor ebx, ebx                            # xidx
.Latsc_argloop:
    cmp r13, -1; je .Latsc_pop
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Latsc_scalar
    cmp edx, TY_ARRAY_BASE; jae .Latsc_scalar
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; xor esi, esi; call a64_load_var; call a64_push_x0
    pop rdi; inc edi; xor esi, esi; call a64_load_var; call a64_push_x0
    mov byte ptr [rsp + r15], bl; inc ebx; inc r15d
    mov byte ptr [rsp + r15], bl; inc ebx; inc r15d
    jmp .Latsc_next
.Latsc_scalar:
    mov rdi, r13; call a64_emit_expr
    call a64_push_x0
    mov byte ptr [rsp + r15], bl; inc ebx; inc r15d
.Latsc_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Latsc_argloop

.Latsc_pop:
    mov ecx, r15d
.Latsc_ploop:
    test ecx, ecx; jz .Latsc_jump
    dec ecx
    push rcx
    movzx edi, byte ptr [rsp + 8 + rcx]
    call a64_pop
    pop rcx
    jmp .Latsc_ploop

.Latsc_jump:
    add rsp, 32
    call a64_emit_b_ph
    mov edi, eax
    mov rsi, qword ptr [rip + a64_tre_top_off]
    call a64_patch_b26
    mov eax, 1
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

.Latsc_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# Helpers for loading [x9, #0] and [x9, #8] into x<edi>
a64_emit_ldr_x9_off0:
    and edi, 31
    or edi, 0xF9400120                      # ldr x<edi>, [x9, #0]
    jmp a64_emit32

a64_emit_ldr_x9_off8:
    and edi, 31
    or edi, 0xF9400520                      # ldr x<edi>, [x9, #8]
    jmp a64_emit32
