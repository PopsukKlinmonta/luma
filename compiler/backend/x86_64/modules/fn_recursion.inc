# compiler/backend/x86_64/modules/fn_recursion.inc — Compile-time recursion, shrink-wrap, and parallel wrappers (#848)

# cg_tre_shape(rdi=body block idx) -> rax = the tail return of a body shaped
# `if (c) { ... } return x + f(...);` (the if without else), else 0
cg_tre_shape:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IF
    jne 9f
    cmp qword ptr [rcx + NODE_OFF_C], -1
    jne 9f
    movsxd rdx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rdx, -1
    je 9f
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_RETURN
    jne 9f
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz 9f
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov rax, rdx
9:  ret

# cg_inl_check(rdi=body block idx): for a shrink-wrapped additive tail-recursive function of one
# variable shaped `if (c) { return base; } return f(a) + f(b);`, mark the return so that f(a)
# runs as an inlined copy of the body in r12 (the variable) and r13 (its accumulator)
cg_inl_check:
    cmp qword ptr [rip + cg_sw_done], 0
    je 9f
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rdx, rax
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov esi, dword ptr [rcx + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_EXTRA], 1
    jne 9f
    mov qword ptr [rip + cg_inl_ret], rdx
    or qword ptr [rip + cg_used_callee_mask], 6 # r12, r13
9:  ret

# cg_emit_inl_self(rdi=self call idx) -> the call's value in rax, computed by a copy of the
# function body: m = a; acc2 = 0; if (!c(m)) { do { acc2 += f(a(m)); m = b(m); } while (!c(m)); }
# rax = base(m) + acc2. The same nodes are emitted, so every check and trap location matches.
cg_emit_inl_self:
    push rbx
    push r12
    push r13
    push r14
    push r15
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_emit_expr                       # a, with the caller's variable
    mov rcx, qword ptr [rip + cg_var_loc]
    mov ebx, dword ptr [rcx]
    mov dword ptr [rcx], 5                  # the variable now lives in r12
    mov edi, 12
    call cg_rax_take
    mov edi, 6
    xor esi, esi
    call emit_mov_reg_imm64                 # acc2 = 0
    mov qword ptr [rip + cg_rax_end], -1
    mov r14, qword ptr [rip + cg_fact_n]
    xor edi, edi
    call cg_fact_kill
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    xor byte ptr [rcx + rax - 1], 1         # jump to base(m) when c(m) holds
    mov r15, rax
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    mov esi, 1
    call cg_fact_cond
    push qword ptr [rip + cg_tre_rot_off]
    push qword ptr [rip + cg_tre_rot_then]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    mov qword ptr [rip + cg_tre_rot_then], -1
    mov qword ptr [rip + cg_tre_acc], 6
    mov qword ptr [rip + cg_inl_active], 1
    mov rdi, qword ptr [rip + cg_inl_ret]
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_emit_stmt
    mov rax, qword ptr [rip + cg_tre_rot_then]
    lea rcx, [r15 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r15], eax
    mov qword ptr [rip + cg_inl_active], 0
    mov qword ptr [rip + cg_tre_acc], TRE_ACC_REG
    pop qword ptr [rip + cg_tre_rot_then]
    pop qword ptr [rip + cg_tre_rot_off]
    mov rdi, r14
    call cg_fact_undo
    mov rcx, qword ptr [rip + cg_var_loc]
    mov dword ptr [rcx], ebx
    mov qword ptr [rip + cg_rax_end], -1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_emit_shrinkwrap(rdi=body_block_idx)
# Emits a zero-push early return guard when first stmt is `if (p0 <=|<|== imm8) { return p0|imm; }`.
# Return from a simple base case before any register is saved (rdi = function)
cg_emit_entry_guard:
    push rbx
    push r12
    call entry_guard
    mov r12d, eax
    test eax, eax
    jz 9f
    mov ebx, dword ptr [rip + eg_lhs + 8]
    cmp qword ptr [rip + eg_rhs], 1
    je 1f
    mov esi, 0x83                           # cmp a, imm8
    mov edi, ebx
    mov edx, 7
    call cg_eg_rr
    mov edi, dword ptr [rip + eg_rhs + 8]
    call emit_u8
    jmp 2f
1:  lea rcx, [rip + .Labi_hw]
    mov eax, dword ptr [rip + eg_rhs + 8]
    movzx edx, byte ptr [rcx + rax]
    mov esi, 0x39                           # cmp a, b
    mov edi, ebx
    call cg_eg_rr
2:  mov ecx, dword ptr [rip + eg_op]
    lea rax, [rip + .Leg_inverse]
    movzx edi, byte ptr [rax + rcx - TOK_EQ]
    call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi
    call emit_u8
    cmp qword ptr [rip + eg_ret], 1
    je 3f
    mov rdi, qword ptr [rip + eg_ret + 8]
    call emit_load_imm_rax
    jmp 4f
3:  mov edi, 0x48                           # mov rax, c
    mov eax, dword ptr [rip + eg_ret + 8]
    lea rcx, [rip + .Labi_hw]
    movzx edx, byte ptr [rcx + rax]
    push rdx
    cmp edx, 8
    jb 31f
    mov edi, 0x4C
31: call emit_u8
    mov edi, 0x89
    call emit_u8
    pop rdi
    and edi, 7
    shl edi, 3
    or edi, 0xC0
    call emit_u8
4:  mov edi, 0xC3                           # ret
    call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rbx
    dec eax
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + rbx], al
    cmp r12d, 1
    jne 9f
    mov qword ptr [rip + cg_sw_done], 1     # the body need not test it again
9:  pop r12
    pop rbx
    ret

# REX.W opcode modrm: edi = argument number (rm), esi = opcode, edx = reg field
cg_eg_rr:
    lea rcx, [rip + .Labi_hw]
    mov eax, edi
    movzx eax, byte ptr [rcx + rax]
    mov edi, 0x48
    cmp eax, 8
    jb 1f
    or edi, 1
1:  cmp edx, 8
    jb 2f
    or edi, 4
2:  and eax, 7
    and edx, 7
    shl edx, 3
    or eax, edx
    or eax, 0xC0
    push rax
    push rsi
    call emit_u8
    pop rdi
    call emit_u8
    pop rdi
    jmp emit_u8

SEC_RODATA
.Leg_inverse:  .byte 0x75, 0x74, 0x7D, 0x7F, 0x7E, 0x7C # jne, je, jge, jg, jle, jl
SEC_TEXT

# cg_sw_inv_jcc(edi=op (TOK_LE|TOK_LT|TOK_EQ), esi=operand_type) -> eax = x86-64 0F 8x opcode
# Maps a leading guard operator and operand type to its inverted conditional jump opcode (#593).
cg_sw_inv_jcc:
    cmp edi, TOK_LE
    je 1f
    cmp edi, TOK_LT
    je 2f
    mov eax, 0x85                           # == -> jne
    ret
1:  mov eax, 0x8F                           # <= -> jg (signed)
    mov ecx, 0x87                           # <= -> ja (unsigned)
    jmp 3f
2:  mov eax, 0x8D                           # <  -> jge (signed)
    mov ecx, 0x83                           # <  -> jae (unsigned)
3:  cmp esi, TY_U8
    jb 4f
    cmp esi, TY_U64
    ja 4f
    mov eax, ecx
4:  ret

# cg_sw_emit_cmp_jcc(edi=cmp_u24 (0xFF8348|0xFB8348), esi=imm8, edx=tok_op, ecx=operand_type) -> rax=rel32_patch_off
# Shared compare + inverted conditional branch emitter for shrink-wrap and par-binrec (#593, #848).
cg_sw_emit_cmp_jcc:
    push rbx; push r12; push r13
    mov ebx, esi                            # imm8
    mov r12d, edx                           # tok_op
    mov r13d, ecx                           # operand_type
    call emit_u24                           # cmp reg, imm8 (48 83 <modrm>)
    mov edi, ebx; call emit_u8              # <imm8>
    mov edi, 0x0F; call emit_u8
    mov edi, r12d; mov esi, r13d
    call cg_sw_inv_jcc
    mov edi, eax; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, rbx
    pop r13; pop r12; pop rbx
    ret

cg_try_emit_shrinkwrap:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    push rdi                                # [rbp - 40] body block
    cmp rdi, -1; je .Lsw_ret
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first stmt
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF
    jne .Lsw_ret
    cmp qword ptr [r12 + NODE_OFF_C], -1    # must have no else
    jne .Lsw_ret

    # Check condition: `NODE_BINARY(NODE_IDENT(var 0), <=|<|==, NODE_INT(imm8))`
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je .Lsw_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lsw_ret
    mov ebx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp ebx, TOK_LE; je .Lsw_op_ok
    cmp ebx, TOK_LT; je .Lsw_op_ok
    cmp ebx, TOK_EQ; jne .Lsw_ret
.Lsw_op_ok:
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lsw_ret
    cmp dword ptr [rax + NODE_OFF_SYM], 0   # param 0 (in rdi)
    jne .Lsw_ret
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lsw_ret
    mov r14, qword ptr [rax + NODE_OFF_A]   # imm value
    movsx rcx, r14b
    cmp rcx, r14
    jne .Lsw_ret                            # keep simple imm8

    # Check then-block: single stmt `NODE_RETURN(NODE_IDENT(0) or NODE_INT(imm))`
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lsw_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]   # first stmt in then
    cmp rcx, -1; je .Lsw_ret
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lsw_ret
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1 # single stmt only
    jne .Lsw_ret
    mov r12, qword ptr [rcx + NODE_OFF_A]   # return expr idx
    cmp r12, -1; je .Lsw_ret
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r12 + NODE_OFF_KIND]
    cmp edx, NODE_INT; je .Lsw_emit
    cmp edx, NODE_IDENT; jne .Lsw_ret
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lsw_ret

.Lsw_emit:
    mov qword ptr [rip + cg_sw_done], 1
    # Emit: cmp rdi, imm8 (48 83 FF <imm8>) -> j<inv_cc> .fall_to_prologue
    mov edi, 0xFF8348
    mov esi, r14d
    mov edx, ebx
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    call cg_sw_emit_cmp_jcc
    mov r13, rax

    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    je .Lsw_ret_imm
    # mov rax, rdi (48 89 F8); ret (C3)
    mov edi, 0xC3F88948; call emit_u32
    jmp .Lsw_patch
.Lsw_ret_imm:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call emit_load_imm_rax
    mov edi, 0xC3; call emit_u8
.Lsw_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    cmp ebx, TOK_EQ
    je .Lsw_ret
    mov rdi, qword ptr [rbp - 40]
    mov esi, ebx
    mov rdx, r14
    mov rcx, r12
    call cg_sw_second

.Lsw_ret:
    mov r14, qword ptr [rbp - 32]
    mov r13, qword ptr [rbp - 24]
    mov r12, qword ptr [rbp - 16]
    mov rbx, qword ptr [rbp - 8]
    leave
    ret

# For pure f(n) = f(n-a) + f(n-b) above a signed threshold K, fold a
# bounded prefix into a position-independent lookup before the prologue.
# The guard already returned for n <= K. Both positive steps lead strictly
# backwards into either that base case or an earlier entry. Stop at the
# first overflow so runtime trap order and source locations stay intact.
.equ SW_PREFIX, 12                          # table + lookup fits a short jump
cg_sw_second:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                            # K: n <= K takes the base case
    cmp esi, TOK_LT
    jne 1f
    dec r12
1:  mov r13, rcx
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne 9f
    cmp qword ptr [rip + cg_cur_nparams], 1
    jne 9f
    xor edi, edi
    call cg_var_type
    cmp eax, TY_I64
    jne 9f
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    test rax, rax
    jz 9f
    mov rax, qword ptr [rax + NODE_OFF_A]   # f(n - c1) + f(n - c2)
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne 9f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64
    jne 9f
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_sw_self_minus
    mov r14, rax                            # c1
    pop rax
    test r14, r14
    jz 9f
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_sw_self_minus
    mov r15, rax                            # c2
    test r15, r15
    jz 9f
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    jne 1f
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9f
1:  sub rsp, SW_PREFIX * 8
    xor ebx, ebx
.Lsw_fold:
    mov rax, rbx
    sub rax, r14
    call .Lsw_value
    mov rdx, rax
    mov rax, rbx
    sub rax, r15
    call .Lsw_value
    add rax, rdx
    jo .Lsw_emit_prefix
    mov qword ptr [rsp + rbx * 8], rax
    inc ebx
    cmp ebx, SW_PREFIX
    jb .Lsw_fold
.Lsw_emit_prefix:
    test ebx, ebx
    jz .Lsw_free
    mov edi, 0xFF8148; call emit_u24
    lea edi, [r12 + rbx]; call emit_u32    # cmp rdi, K + count
    mov edi, 0x7F; call emit_u8
    lea edi, [rbx * 8 + 12]; call emit_u8  # jg prologue
    mov edi, 0x58D48; call emit_u24
    lea edi, [r12 * 8 + 3]
    neg edi; call emit_u32                 # lea rax, [rip + 5 - 8*(K+1)]
    mov edi, 0xF8048B48; call emit_u32     # mov rax, [rax + rdi*8]
    mov edi, 0xC3; call emit_u8
    mov rdi, rsp
    lea esi, [rbx * 8]
    call emit_bytes
    mov qword ptr [rip + cg_rax_end], -1
.Lsw_free:
    add rsp, SW_PREFIX * 8
    jmp 9f
.Lsw_value:
    test rax, rax
    js 1f
    mov rax, qword ptr [rsp + rax * 8 + 8] # skip return address
    ret
1:  lea rax, [rax + r12 + 1]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    jne 2f
    mov rax, qword ptr [r13 + NODE_OFF_A]
2:  ret
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_sw_self_minus(rdi=expr idx) -> rax = c when the expression is `f(n - c)`, a call of the
# current function with its first variable minus a constant 1..64; else 0
cg_sw_self_minus:
    xor eax, eax
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + cg_cur_fn_idx]
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], 1
    jne 9f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_MINUS
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], 0
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne 9f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, 1
    jl 9f
    cmp rcx, 64
    jg 9f
    mov rax, rcx
9:  ret

# cg_emit_par_binrec_wrapper(rdi=FnSym_ptr)
# Emits parallel entry stub + step_fn(v, &pair), then aligns and sets cg_cur_seq_off
cg_emit_par_binrec_wrapper:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                # FnSym ptr

    # Entry stub:
    #   lea rsi, [rip + step_disp32]   (48 8D 35 <disp32>)
    #   lea rdx, [rip + seq_disp32]    (48 8D 15 <disp32>)
    #   call __rt_par_binrec; ret
    mov edi, 0x358D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]   # step_lea_off
    xor edi, edi; call emit_u32

    mov edi, 0x158D48; call emit_u24
    mov r14, qword ptr [rip + g_code_len]   # seq_lea_off
    xor edi, edi; call emit_u32

    mov edi, HELPER_PAR_BINREC
    mov esi, HBIT_PAR_BINREC | HBIT_PAR_FOR
    call emit_call_helper
    # rdx != 0 means a partial sum overflowed while combining results, in the + of the return
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    mov rdi, rax
    call cg_set_loc
    mov edi, 0xD28548; call emit_u24
    mov edi, 0x74
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    mov edi, 0xC3; call emit_u8             # ret

    # --- Emit step_fn(rdi=v, rsi=pair_ptr) -> eax(0=base in rdx, 1=split) ---
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax           # patch step_lea_off

    # Temporarily map var_id 0 -> rbx (reg_id 4) so cg_emit_expr evaluates e1, e2 using rbx
    mov rax, qword ptr [rip + cg_var_loc]
    mov dword ptr [rax], 4

    # push rbx (53); push r12 (41 54); mov rbx, rdi (48 89 FB); mov r12, rsi (49 89 F4)
    movabs rdi, 0x8949FB8948544153; call emit_u64; mov edi, 0xF4; call emit_u8

    # Locate stmt1 (NODE_IF) and stmt2 (NODE_RETURN)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # stmt1 idx (NODE_IF)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]

    # Condition: cmp rbx, imm8 (48 83 FB <imm8>) -> j<inv> .split
    mov rax, qword ptr [r15 + NODE_OFF_A]   # cond binary
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rax + NODE_OFF_EXTRA] # op (LE, LT, EQ)
    mov r13d, dword ptr [rax + NODE_OFF_AUX]  # operand type (#593)
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rcx + NODE_OFF_A]   # imm8
    mov edi, 0xFB8348
    mov esi, edx
    mov edx, ebx
    mov ecx, r13d
    call cg_sw_emit_cmp_jcc
    mov rbx, rax                            # jcc_to_split_off

    # Base case: load base_val into rdx, return eax=0
    mov rax, qword ptr [r15 + NODE_OFF_B]   # then block
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_RETURN
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]   # base expr (var 0 or imm)
    call cg_emit_expr
    # mov rdx, rax (48 89 C2); xor eax, eax (31 C0); pop r12 (41 5C); pop rbx (5B); ret (C3)
    movabs rdi, 0x5B5C41C031C28948; call emit_u64; mov edi, 0xC3; call emit_u8

    # .split: patch jcc_to_split_off
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rbx + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + rbx], eax

    # The split path only runs when the base-case condition is false
    mov r13, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond

    # Locate stmt2's binary '+' -> LHS call arg (e1), RHS call arg (e2)
    movsxd rax, dword ptr [r15 + NODE_OFF_NEXT]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # NODE_BINARY '+'
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # call1 idx
    mov r15, qword ptr [rax + NODE_OFF_B]   # call2 idx

    # Eval e1 -> mov [r12 + 0], rax (49 89 04 24)
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x24048949; call emit_u32

    # Eval e2 -> mov [r12 + 8], rax (49 89 44 24 08)
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x24448949; call emit_u32; mov edi, 0x8; call emit_u8
    mov rdi, r13
    call cg_fact_undo

    # mov eax, 1 (B8 01 00 00 00); pop r12; pop rbx; ret
    movabs rdi, 0x5B5C4100000001B8; call emit_u64; mov edi, 0xC3; call emit_u8

    # Align sequential f_seq entry to 16 bytes & patch seq_lea_off
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    lea rcx, [r14 + 4]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r14], eax

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Shared per-function state reset used by cg_emit_par_slice_dc_wrapper (and cg_emit_fn, #847).
cg_reset_fn_state:
    mov qword ptr [rip + cg_tail_void_stmt], -1
    mov qword ptr [rip + cg_tail_void_cnt], 0
    mov qword ptr [rip + cg_tail_direct_ok], 0
    mov qword ptr [rip + cg_par_acc_id], -1
    mov qword ptr [rip + cg_void_sw_done], 0
    mov qword ptr [rip + cg_sw_done], 0
    mov qword ptr [rip + cg_inl_ret], 0
    mov qword ptr [rip + cg_tre_add_ret], 0
    mov qword ptr [rip + cg_tre_acc], TRE_ACC_REG
    mov qword ptr [rip + cg_used_callee_mask], 0
    mov qword ptr [rip + cg_has_frame], 0
    mov qword ptr [rip + cg_spill_param_base], 0
    mov qword ptr [rip + cg_cur_fn_has_drop], 0
    mov qword ptr [rip + cg_pad_rsp], 0
    mov qword ptr [rip + cg_str_mark_slots], 0
    mov qword ptr [rip + cg_str_mark_off], 0
    mov qword ptr [rip + cg_str_active], 0
    ret

# cg_emit_par_slice_dc_wrapper(rdi=FnSym ptr)
# Emits parallel entry stub + leaf part_fn, then aligns and sets cg_cur_seq_off for seq_fn.
cg_emit_par_slice_dc_wrapper:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 56                         # [rsp+0..32] j1,j2,j3,lea_part,lea_seq; +40 elem_shift

    mov r12, rdi
    # Determine elem_shift from param 0 type
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx eax, byte ptr [rax + NODE_OFF_TYPE]
    and eax, 15
    lea rcx, [rip + .Lsize_log]
    movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 40], rax

    # Entry stub: if (lo < 0 || hi >= len || hi - lo < 1024) jmp seq_fn
    # test rdx, rdx (48 85 D2); js seq (0F 88 <rel32>)
    mov edi, 0xFD28548; call emit_u32; mov edi, 0x88; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 0], rax
    xor edi, edi; call emit_u32
    # cmp rcx, rsi (48 39 F1); jge seq (0F 8D <rel32>)
    mov edi, 0xFF13948; call emit_u32; mov edi, 0x8D; call emit_u8
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 8], rax
    xor edi, edi; call emit_u32
    # mov rax, rcx (48 89 C8); sub rax, rdx (48 29 D0); cmp rax, 1024 (48 3D 00 04 00 00); jl seq
    movabs rdi, 0x3D48D02948C88948; call emit_u64; mov edi, 0x400; call emit_u32; mov edi, 0x8C0F; call emit_u16
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 16], rax
    xor edi, edi; call emit_u32
    # lea r8, [rip + part_fn] (4C 8D 05 <disp32>); lea r9, [rip + seq_fn] (4C 8D 0D <disp32>)
    mov edi, 0x58D4C; call emit_u24
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 24], rax
    xor edi, edi; call emit_u32; mov edi, 0xD8D4C; call emit_u24
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rsp + 32], rax
    xor edi, edi; call emit_u32
    # mov r10d, elem_shift (41 BA <u32>); sub rsp, 8; call __rt_par_slice_dc; add rsp, 8; ret
    mov edi, 0xBA41; call emit_u16
    mov edi, dword ptr [rsp + 40]; call emit_u32
    mov edi, 0x8EC8348; call emit_u32
    mov edi, HELPER_PAR_SLICE_DC
    mov esi, HBIT_PAR_SLICE_DC | HBIT_PAR_FOR
    call emit_call_helper
    mov edi, 0x8C48348; call emit_u32; mov edi, 0xC3; call emit_u8

    # --- Emit leaf part_fn(rdi=xs_ptr, rsi=xs_len, rdx=lo, rcx=hi) -> rax=mid ---
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov r9, qword ptr [rsp + 24]
    lea rcx, [r9 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r9], eax

    call cg_facts_reset
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov qword ptr [rip + cg_cur_fn_node], r13
    mov qword ptr [rip + cg_cur_nparams], 3
    mov qword ptr [rip + cg_cur_tre_kind], 0
    call cg_reset_fn_state
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    mov rcx, qword ptr [rip + g_par_sdc_split]
    mov rax, qword ptr [rcx + rax * 8]
    mov qword ptr [rip + cg_sdc_stop_stmt], rax

    # Allocate all vars in leaf9 pool (zero calls inside partition phase)
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d; xor r11d, r11d
    lea rbx, [rip + .Lpool_leaf9]
    mov r10, qword ptr [rip + cg_var_loc]
.Lpfs_av:
    cmp r8d, r14d; jae .Lpfs_av_done
    cmp r11d, 9; jae .Lpfs_spill
    movzx eax, byte ptr [rbx + r11]
    inc r11d
    mov dword ptr [r10 + r8 * 4], eax
    cmp eax, 4; jb .Lpfs_anext
    sub eax, 4
    mov rdx, 1; mov ecx, eax; shl rdx, cl
    or qword ptr [rip + cg_used_callee_mask], rdx
    jmp .Lpfs_anext
.Lpfs_spill:
    add r9d, 8; mov eax, r9d; neg eax
    mov dword ptr [r10 + r8 * 4], eax
.Lpfs_anext:
    inc r8d; jmp .Lpfs_av
.Lpfs_av_done:
    # Push used callee-saved regs + optional frame
    xor r10d, r10d; xor ebx, ebx
.Lpfs_push:
    cmp ebx, 5; jae .Lpfs_frame
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx; jnc 1f
    push r9; push r10
    lea edi, [ebx + 4]; call emit_push_reg
    pop r10; pop r9
    inc r10d
1:  inc ebx; jmp .Lpfs_push
.Lpfs_frame:
    test r9d, r9d; jz .Lpfs_params
    mov qword ptr [rip + cg_has_frame], 1
    push r9; push r10
    mov edi, 0xE5894855; call emit_u32
    pop r10; pop r9
    inc r10d
    add r9d, 15; and r9d, -16
    test r10d, 1; jnz 2f
    add r9d, 8
2:  mov qword ptr [rip + cg_frame_bytes], r9
    mov edi, 0xEC8148; call emit_u24
    mov edi, r9d; call emit_u32
.Lpfs_params:
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
.Lpfs_pl:
    cmp r14, -1; je .Lpfs_body
    cmp ebx, 6; jae .Lpfs_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 3f
    cmp ecx, TY_ARRAY_BASE; jae 3f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; mov esi, ebx
    call cg_copy_abi_param
    inc ebx
3:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lpfs_pl
.Lpfs_body:
    # Emit partition statements S1 .. S_{k-3} (stopping at cg_sdc_stop_stmt)
    mov rax, qword ptr [r13 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]   # S0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT] # S1
    call cg_emit_stmts
    mov qword ptr [rip + cg_sdc_stop_stmt], -1
    # Return mid_sym in RAX
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    mov rcx, qword ptr [rip + g_par_sdc_mid]
    mov edi, dword ptr [rcx + rax * 8]
    call cg_load_var_rax
    call cg_emit_epilogue
    call cg_flush_traps
    call cg_facts_reset

    # Align sequential seq_fn entry to 16 bytes & patch j1, j2, j3, lea_seq
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_cur_seq_off], rax
    mov r8, qword ptr [rip + g_code_buf]
    mov r9, qword ptr [rsp + 0];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 8];  lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 16]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rsp + 32]; lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + r9], edx

    add rsp, 56
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
