# compiler/backend/x86_64/modules/stmt.inc — Statements, loops, parallel-for & arrays
cg_emit_deferred_return:
    cmp qword ptr [rip + backend_defer_frame], 0
    je 1f
    # Save the evaluated result across calls, preserving stack alignment.
    mov edi, 0x50; call emit_u8
    mov edi, 0x50; call emit_u8
    mov edi, DEFER_EXIT_RETURN
    call cg_emit_deferred
    mov edi, 0x58; call emit_u8
    mov edi, 0x58; call emit_u8
1:  ret

cg_emit_deferred:
    cmp qword ptr [rip + backend_defer_frame], 0
    je 1f
    push qword ptr [rip + cg_list_stmt]
    push qword ptr [rip + cg_fact_n]
    call backend_emit_deferred
    # Facts from the exiting branch cannot be used on a ? success path.
    pop rdi
    call cg_fact_undo
    call cg_bchk_clear
    pop qword ptr [rip + cg_list_stmt]
1:  ret

# cg_tok_alu_op(edi=token) -> eax = x86-64 r/m64, r64 ALU opcode
cg_tok_alu_op:
    mov eax, 0x01
    cmp edi, TOK_PLUS;       je 1f
    cmp edi, TOK_PLUS_WRAP;  je 1f
    mov eax, 0x29
    cmp edi, TOK_MINUS;      je 1f
    cmp edi, TOK_MINUS_WRAP; je 1f
    mov eax, 0x21
    cmp edi, TOK_AMP;        je 1f
    mov eax, 0x09
    cmp edi, TOK_PIPE;       je 1f
    mov eax, 0x31
1:  ret

cg_emit_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 16
    mov dword ptr [rbp - 40], 0             # this loop owns an arena mark
    mov qword ptr [rip + cg_rax_end], -1    # a statement may start at a jump target

    cmp rdi, -1
    je .Lcs_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lcs_block
    cmp eax, NODE_LET;       je .Lcs_let_or_assign
    cmp eax, NODE_ASSIGN;    je .Lcs_let_or_assign
    cmp eax, NODE_RETURN;    je .Lcs_return
    cmp eax, NODE_IF;        je .Lcs_if
    cmp eax, NODE_WHILE;     je .Lcs_while
    cmp eax, NODE_FOR;       je .Lcs_for
    cmp eax, NODE_FOR_RANGE; je .Lcs_for_range
    cmp eax, NODE_BREAK;     je .Lcs_break
    cmp eax, NODE_CONTINUE;  je .Lcs_continue
    cmp eax, NODE_INDEX_ASSIGN; je .Lcs_index_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lcs_field_assign
    cmp eax, NODE_FOR_EACH;  je .Lcs_for_each
    cmp eax, NODE_SWITCH;    je .Lcs_switch
    cmp eax, NODE_TRY;       je .Lcs_try
    cmp eax, NODE_EXPR_STMT; je .Lcs_expr
    jmp .Lcs_ret

.Lcs_switch:
    mov rdi, r12
    call cg_emit_switch
    jmp .Lcs_ret

.Lcs_try:
    mov rdi, r12
    call cg_emit_try
    jmp .Lcs_ret

.Lcs_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jz 1f
    mov rsi, qword ptr [rip + cg_loop_depth]
    mov rdx, qword ptr [rip + cg_try_frame]
    lea rcx, [rip + cg_emit_block]
    call backend_emit_defer_scope
    jmp .Lcs_ret
1:  call cg_emit_block
    jmp .Lcs_ret

# --- Optimized Let / Assignment (Direct reg moves, imm loads, in-place += / -= / ++) ---
.Lcs_let_or_assign:
    # A declaration can execute again with new bytes at the same address.
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_local_len]
    mov edi, dword ptr [rcx + rax * 4]
    test edi, edi; jns 1f
    push rdi
    call cg_clear_length_cache
    pop rdi
    add edi, 8
    call cg_clear_length_cache
1:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    push rax
    mov edi, eax
    call ty_agg_size
    pop rcx
    test eax, eax
    jnz .Lcs_agg_assign
    test ecx, VMETA_BYREF
    jnz .Lcs_byref_assign
    mov eax, ecx
    movzx ecx, cl
    cmp ecx, TY_ARRAY_BASE
    jb .Lcs_scalar_assign
    cmp ecx, TY_ARRAY_BASE + 16
    jb .Lcs_arr_init
.Lcs_scalar_assign:
    # The new range comes from the old facts, so take it before emitting anything
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    push rdx
    push rax
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # dst var_id
    mov edi, ebx
    call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lcs_as_dead
    # Fast path 0: non-escaping thin fs.readFile wrapper (`const s = load(path)`)
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; jne .Lcs_as_chk_reg
    cmp ebx, CG_MAX_VARS; jae .Lcs_as_chk_reg
    # Fast path 0b: non-escaping `const s = expr.toLower()` / `toUpper()` -> recycled Vec<u8> scratch
    mov r8, qword ptr [rip + cg_case_buf]
    mov edx, dword ptr [r8 + rbx * 4]
    test edx, edx; jns .Lcs_as_chk_wrap
    mov r14, qword ptr [r12 + NODE_OFF_A]
    cmp r14, -1; je .Lcs_as_chk_wrap
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_METHOD; jne .Lcs_as_chk_wrap
    mov r9d, dword ptr [rcx + NODE_OFF_SYM]
    xor r8d, r8d
    cmp r9d, BUILTIN_STR_LOWER; je 10f
    mov r8d, 1
    cmp r9d, BUILTIN_STR_UPPER; jne .Lcs_as_chk_wrap
10: push rax                                # var loc (unused, cg_store_var_rax uses ebx)
    push rdx                                # negative Vec<u8> stack offset
    push r8                                 # mode (0=lower, 1=upper)
    mov rdi, qword ptr [rcx + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0xBEC78948; call emit_u32  # mov rdi, rax
    pop rdi; call emit_u32                  # mov esi, mode
    pop rsi
    mov edi, 2; call cg_emit_lea_rbp        # rdx = &local_vec
    call cg_clear_str_cache
11: mov edi, HELPER_STR_CASE; call cg_helper_direct
    pop rcx
    mov edi, ebx; call cg_store_var_rax
    add rsp, 16                             # drop saved [lo, hi]
    mov edi, ebx; call cg_fact_kill
    jmp .Lcs_ret
.Lcs_as_chk_wrap:
    mov r8, qword ptr [rip + cg_wrap_buf]
    mov edx, dword ptr [r8 + rbx * 4]
    test edx, edx; jns .Lcs_as_chk_reg
    mov r14, qword ptr [r12 + NODE_OFF_A]
    cmp r14, -1; je .Lcs_as_chk_reg
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lcs_as_chk_reg
    push rax
    push rdx                                # negative stack offset of (Vec<u8> + Result)
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_match_read_wrapper
    pop rdx
    mov rcx, rax
    pop rax
    cmp rcx, -1; je .Lcs_as_chk_reg
    push rcx                                # panic msg NODE_STR idx
    push rdx                                # off
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_emit_expr
    call emit_mov_rdi_rax  # mov rdi, rax
    mov esi, dword ptr [rsp]
    add esi, 24
    mov edi, 6; call cg_emit_lea_rbp        # rsi = &out_res
    mov esi, dword ptr [rsp]
    mov edi, 2; call cg_emit_lea_rbp        # rdx = &local_vec
    call cg_clear_str_cache
1:  mov edi, HELPER_FS_READ_FILE; call cg_helper_direct
    # cmp qword ptr [rax], 0 (48 83 38 00); jz .ok (0F 84 rel32)
    mov edi, 0x388348; call emit_u32; call emit_je_op
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32
    mov rdi, qword ptr [rsp + 8]            # panic msg NODE_STR
    call cg_emit_expr
    call emit_mov_rdi_rax
    call .Lcc_emit_panic_call
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], eax
    # mov rax, qword ptr [rax + 8] (48 8B 40 08)
    mov edi, 0x8408B48; call emit_u32
    add rsp, 16
    mov edi, ebx; call cg_store_var_rax
    jmp .Lcs_as_done
.Lcs_as_chk_reg:
    cmp eax, 0
    jl .Lcs_as_spilled
    mov r13d, eax                           # dst hardware reg_id

    mov r14, qword ptr [r12 + NODE_OFF_A]   # rhs node idx
    cmp r14, -1; je .Lcs_as_generic
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]

    # Check whether partial sums preserve the sequential result.
    cmp rbx, qword ptr [rip + cg_par_acc_id]
    je .Lcs_as_par_mod
.Lcs_as_after_pm:

.Lcs_as_chk_imm:
    # Fast path 1: `dst = imm`
    cmp ecx, NODE_INT
    je .Lcs_as_imm
    cmp ecx, NODE_BOOL
    jne .Lcs_as_chk_ident
.Lcs_as_imm:
    mov edi, r13d
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_reg_imm64
    jmp .Lcs_as_done

.Lcs_as_chk_ident:
    # Fast path 2: `dst = src_reg`
    cmp ecx, NODE_IDENT
    jne .Lcs_as_chk_idx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcs_as_generic
    cmp eax, r13d
    je .Lcs_as_done                         # no-op self-move
    mov edi, r13d
    mov esi, eax
    call emit_mov_rr
    jmp .Lcs_as_done

.Lcs_as_chk_idx:
    # Fast path 2b: `dst_reg = xs[idx_reg]` direct 1-insn load into dst_reg (zero rax)
    cmp ecx, NODE_INDEX
    jne .Lcs_as_chk_bin
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lcs_as_generic
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lcs_as_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    push rcx
    push rdx
    push r8
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lcs_as_generic
    push rcx                                # ptr_reg
    push rdx                                # len_reg (save across cg_set_loc!)
    push rax                                # idx_reg
    push r8
    push r9
    mov rdi, r8
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg
    add rsp, 8                              # drop len_reg
    pop rdx                                 # ptr_reg
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + r13]          # dst_hw
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 0x8B                           # mov dst_hw, [ptr_hw + idx_hw*8]
    call emit_sib8_op
    jmp .Lcs_as_done

.Lcs_as_chk_bin:
    # Fast path 3: `dst = dst op rhs` (i64/u64: +%, -%, &, |, ^; i64: +, -)
    cmp ecx, NODE_BINARY
    jne .Lcs_as_generic
    mov r8d, dword ptr [rax + NODE_OFF_AUX]
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp r8d, TY_I64
    je .Lcs_as_bin_i64
    cmp r8d, TY_U64
    jne .Lcs_as_generic
    cmp edx, TOK_PLUS_WRAP;  je .Lcs_as_bw_chk
    cmp edx, TOK_MINUS_WRAP; je .Lcs_as_bw_chk
    cmp edx, TOK_AMP;        je .Lcs_as_bw_chk
    cmp edx, TOK_PIPE;       je .Lcs_as_bw_chk
    cmp edx, TOK_CARET;      je .Lcs_as_bw_chk
    jmp .Lcs_as_generic
.Lcs_as_bin_i64:
    cmp edx, TOK_PLUS;       je .Lcs_as_inc_chk
    cmp edx, TOK_MINUS;      je .Lcs_as_inc_chk
    cmp edx, TOK_PLUS_WRAP;  je .Lcs_as_bw_chk
    cmp edx, TOK_MINUS_WRAP; je .Lcs_as_bw_chk
    cmp edx, TOK_AMP;        je .Lcs_as_bw_chk
    cmp edx, TOK_PIPE;       je .Lcs_as_bw_chk
    cmp edx, TOK_CARET;      je .Lcs_as_bw_chk
    jmp .Lcs_as_chk_scale
.Lcs_as_bw_chk:
    # In-place 1-instruction `dst = dst (+% | -% | & | | | ^) rhs_reg` (zero push/pop, no trap!)
    mov r8, qword ptr [rax + NODE_OFF_A]
    cmp r8, -1; je .Lcs_as_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx
    jne .Lcs_as_generic
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_bw_expr
    push rdx
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    cmp eax, 0
    jl .Lcs_as_bw_expr
    # Direct `op dst_reg(r13d), src_reg(eax)` via opcode 01/29/21/09/31 (r/m64=dst, r64=src)
    mov r8d, eax                            # src_reg
    mov edi, edx
    call cg_tok_alu_op
    mov edi, eax
    mov esi, r13d
    mov edx, r8d
    call emit_op_rr
    jmp .Lcs_as_done
.Lcs_as_bw_expr:
    push rdx
    mov rdi, r9
    call cg_emit_expr
    pop rdi
    call cg_tok_alu_op
    mov edi, eax
    mov esi, r13d
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcs_as_done
.Lcs_as_inc_chk:
    mov r8, qword ptr [rax + NODE_OFF_A]
    cmp r8, -1; je .Lcs_as_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx  # lhs == dst var_id?
    jne .Lcs_as_src_imm

    # Inspect rhs of `dst +/- rhs`
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_inplace_expr
    mov rsi, qword ptr [r10 + NODE_OFF_A]
    movsxd rcx, esi
    cmp rcx, rsi
    jne .Lcs_as_generic
    mov edi, r13d
    cmp edx, TOK_PLUS
    jne .Lcs_as_sub_imm
    call emit_add_reg_imm
    jmp .Lcs_as_inplace_chk
.Lcs_as_sub_imm:
    call emit_sub_reg_imm
.Lcs_as_inplace_chk:
    mov rdi, r14
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    push rdi
    call cg_bin_range
    pop rdi
    test eax, eax
    jnz .Lcs_as_done                        # proven in range
    call cg_store_checked
    jmp .Lcs_as_done

.Lcs_as_chk_scale:
    # In-place multiply, constant shifts and power-of-two division/remainder.
    mov r8, qword ptr [rax + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_generic
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx
    jne .Lcs_as_generic
    mov r9, qword ptr [rax + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_generic
    mov rsi, qword ptr [r9 + NODE_OFF_A]
    movsxd rcx, esi
    cmp rcx, rsi
    jne .Lcs_as_generic
    lea rcx, [rip + .Lreg_hw]
    movzx ebx, byte ptr [rcx + r13]         # dst hardware reg (keep reg_id in r13d)
    cmp edx, TOK_STAR; je .Lcs_as_imul
    cmp edx, TOK_SHR; je .Lcs_as_shift
    cmp edx, TOK_SHL; je .Lcs_as_shift
    # Only division and remainder can use the divisor as a power of two.
    cmp edx, TOK_SLASH; je 1f
    cmp edx, TOK_PERCENT; jne .Lcs_as_generic
1:  cmp rsi, 2
    jl .Lcs_as_generic
    lea rcx, [rsi - 1]
    test rcx, rsi
    jnz .Lcs_as_generic
    cmp rsi, 0x40000000
    ja .Lcs_as_generic
    push rdx
    push rsi
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_expr_range
    pop rsi
    pop rdx
    test rax, rax
    js .Lcs_as_generic
    cmp edx, TOK_SLASH
    je .Lcs_as_sar
    # and r32, 2^k - 1
    dec esi
    push rsi
    cmp ebx, 8
    jb 1f
    mov edi, 0x41; call emit_u8
1:  pop rsi
    cmp esi, 0x7F
    ja 2f
    push rsi
    mov edi, 0x83; call emit_u8
    mov edi, ebx; and edi, 7; or edi, 0xE0; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_done
2:  push rsi
    mov edi, 0x81; call emit_u8
    mov edi, ebx; and edi, 7; or edi, 0xE0; call emit_u8
    pop rdi; call emit_u32
    jmp .Lcs_as_done
.Lcs_as_sar:
    bsf rsi, rsi
.Lcs_as_shift:
    cmp rsi, 63; ja .Lcs_as_generic         # preserve the shift-count trap
    test esi, esi; jz .Lcs_as_done
    push rsi
    mov edi, ebx
    shr edi, 3
    or edi, 0x48
    and ebx, 7
    cmp edx, TOK_SHL; je 1f
    or ebx, 0x18                            # SAR /7, also for nonnegative division
1:  or ebx, 0xE0                            # SHL /4
    call emit_u8
    cmp qword ptr [rsp], 1
    je 2f
    mov edi, 0xC1; call emit_u8
    mov edi, ebx; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_done
2:  pop rsi
    mov edi, 0xD1; call emit_u8
    mov edi, ebx; call emit_u8
    jmp .Lcs_as_done
.Lcs_as_imul:
    # imul dst, dst, imm (REX.W R B, 6B ib / 69 id)
    push rsi
    mov edi, ebx
    shr edi, 3
    lea edi, [rdi * 4 + rdi + 0x48]
    call emit_u8
    pop rsi
    push rsi
    movsx rcx, sil
    cmp rcx, rsi
    jne 1f
    mov edi, 0x6B; call emit_u8
    mov edi, ebx; and edi, 7; lea edi, [rdi * 8 + rdi + 0xC0]; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcs_as_inplace_chk
1:  mov edi, 0x69; call emit_u8
    mov edi, ebx; and edi, 7; lea edi, [rdi * 8 + rdi + 0xC0]; call emit_u8
    pop rdi; call emit_u32
    jmp .Lcs_as_inplace_chk

.Lcs_as_inplace_expr:
    # Fast path: `dst += src_reg` / `dst -= src_reg` -> 1-instruction `add/sub r_dst, r_src`
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_as_ie_general
    push rdx
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    test eax, eax; jns 1f
    # add/sub dst, [rbp+disp]. The overflow check uses the same flags.
    mov edi, 0x03
    cmp edx, TOK_PLUS; je 2f
    mov edi, 0x2B
2:  lea rcx, [rip + .Lreg_hw]
    movzx esi, byte ptr [rcx + r13]
    mov edx, eax
    call emit_frame_op
    jmp .Lcs_as_inplace_chk
1:  mov r8d, eax                            # src_reg_id
    mov edi, edx
    call cg_tok_alu_op
    mov edi, eax
    mov esi, r13d
    mov edx, r8d
    call emit_op_rr
    jmp .Lcs_as_inplace_chk
.Lcs_as_ie_general:
    # `dst += expr` or `dst -= expr` -> eval expr into RAX, then `add/sub r_dst, rax`!
    push rdx
    mov rdi, r9
    call cg_emit_expr
    pop rdi
    call cg_tok_alu_op
    mov edi, eax
    mov esi, r13d
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcs_as_inplace_chk

.Lcs_as_src_imm:
    # Fast path 3b: `dst_reg = src_reg +/- imm8` -> 1-insn `lea` (when safe/no-ovf) or `mov + add + jo`
    mov r9, qword ptr [rax + NODE_OFF_B]
    cmp r9, -1; je .Lcs_as_generic
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT
    jne .Lcs_as_generic
    mov rsi, qword ptr [r10 + NODE_OFF_A]
    cmp edx, TOK_MINUS
    jne 1f
    neg rsi
1:  cmp rsi, -127; jl .Lcs_as_generic
    cmp rsi, 127;  jg .Lcs_as_generic
    push rsi
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rsi
    cmp eax, 0; jl .Lcs_as_generic
    mov r8d, eax                            # src_reg_id
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lcs_as_lea
    push rsi
    push r8
    mov rdi, r14
    call cg_expr_safe
    pop r8
    pop rsi
    test eax, eax
    jnz .Lcs_as_lea
    # Overflow checks ON and not proven safe: `mov dst, src; add dst, imm8; jo trap`
    push rsi
    mov edi, r13d
    mov esi, r8d
    call emit_mov_rr
    pop rsi
    mov edi, r13d
    call emit_add_reg_imm
    mov rdi, r14
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    call cg_store_checked
    jmp .Lcs_as_done
.Lcs_as_lea:
    # Emit 1-instruction `lea dst_hw, [src_hw + disp8]` via emit_lea_hw
    lea rcx, [rip + .Lreg_hw]
    movzx edi, byte ptr [rcx + r13]         # dst_hw
    mov rdx, rsi                            # disp8
    movzx esi, byte ptr [rcx + r8]          # src_hw
    call emit_lea_hw
    jmp .Lcs_as_done

.Lcs_as_par_mod:
    # opt_check_par_body verified acc + term or (acc + term) % C.
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne .Lpm_modulus
    push 0
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    jmp .Lpm_term
.Lpm_modulus:
    mov r8, qword ptr [rax + NODE_OFF_B]
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rax + NODE_OFF_A]
    shl r9, NODE_SHIFT
    add r9, qword ptr [rip + g_nodes]
    # Save C and inner_plus node ptr; evaluate expr -> rax
    push qword ptr [r8 + NODE_OFF_A]
    push r9
    mov rdi, qword ptr [r9 + NODE_OFF_B]
.Lpm_term:
    call cg_emit_expr
    # A sum of nonnegative terms is monotone. With modulus C the
    # largest preceding residue is C-1. Replay any other case in order.
    cmp qword ptr [rsp + 8], 0
    je .Lpm_plain
    mov edi, 0xB948; call emit_u16  # movabs rcx, 2^63 - C
    mov rdi, 0x8000000000000000
    sub rdi, qword ptr [rsp + 8]
    call emit_u64
    mov edi, 0xC83948; call emit_u24  # cmp rax, rcx
    mov edi, 0x76                           # jbe safe
    jmp .Lpm_checked
.Lpm_plain:
    mov edi, 0xC08548; call emit_u24  # test rax, rax
    mov edi, 0x79                           # jns safe
.Lpm_checked:
    call emit_u8
    mov edi, .Lpm_retry_end - .Lpm_retry
    call emit_u8
    call cg_emit_reduction_retry
    pop rdi
    call cg_set_loc
    mov edi, 0x03; mov esi, r13d; xor edx, edx; call emit_rex_op_rm # add rax, acc
    # Overflow inside a chunk may be an artifact of starting at zero.
    # Only sequential replays (mode -1 exclusive, -2 inclusive #220) can trap on behalf of the original loop.
    mov edi, 0x71; call emit_u8             # jno done
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    call cg_emit_reduction_retry
    mov edi, 0x28798348; call emit_u32; mov edi, 0x00; call emit_u8  # cmp qword [rcx + 40], 0
    mov edi, 0x7D                                                   # jge: skip trap when mode >= 0
    mov esi, TRAP_OVERFLOW
    call cg_emit_skip_trap
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rcx
    dec rax
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + rcx], al
    pop rdi
    test rdi, rdi
    jz .Lpm_store
    mov esi, 1
    xor edx, edx
    mov rcx, 0x7FFFFFFFFFFFFFFF
    call cg_emit_magic_divmod
.Lpm_store:
    mov edi, 0x89; mov esi, r13d; xor edx, edx; call emit_rex_op_rm
    jmp .Lcs_as_done

.Lcs_as_dead:
    # Dead 0-read scalar local: skip pure literals/idents, still eval side-effecting/trapping exprs
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Lcs_as_done
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_INT;   je .Lcs_as_done
    cmp ecx, NODE_BOOL;  je .Lcs_as_done
    cmp ecx, NODE_IDENT; je .Lcs_as_done
    cmp ecx, NODE_STR;   je .Lcs_as_done
    call cg_emit_expr
    jmp .Lcs_as_done

.Lcs_as_spilled:
    # `x = x + constant` in the frame: one instruction
    mov r13d, eax                           # frame offset
    cmp eax, -0x1000000; je .Lcs_as_generic
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rbx * 4], TY_I64; jne .Lcs_as_generic
    cmp rbx, qword ptr [rip + cg_par_acc_id]; je .Lcs_as_generic
    mov r14, qword ptr [r12 + NODE_OFF_A]
    cmp r14, -1; je .Lcs_as_generic
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lcs_as_generic
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lcs_as_generic
    xor esi, esi                            # /0 = add
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; je 1f
    mov esi, 5                              # /5 = sub
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne .Lcs_as_generic
1:  mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lcs_as_generic
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lcs_as_generic
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Lcs_as_generic
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Lcs_as_generic
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lcs_as_generic
    mov r15, qword ptr [rcx + NODE_OFF_A]
    movsxd rax, r15d
    cmp rax, r15; jne .Lcs_as_generic
    mov edx, r13d
    mov edi, 0x83
    movsx rax, r15b
    cmp rax, r15; je 2f
    mov edi, 0x81
    call emit_frame_op
    mov edi, r15d; call emit_u32
    jmp .Lcs_as_inplace_chk
2:  call emit_frame_op
    mov edi, r15d; call emit_u8
    jmp .Lcs_as_inplace_chk
.Lcs_as_generic:
    call cg_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax
.Lcs_as_done:
    pop rsi
    pop rdx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_fact_assign
    jmp .Lcs_ret

# --- Return (including Direct & Additive Tail-Recursion Loop Jumps) ---
.Lcs_return:
    mov qword ptr [rbp - 48], -1            # optional inlined-self fallback exit patch (#205)
    cmp qword ptr [rip + backend_defer_frame], 0
    jne .Lcs_ret_normal                     # cleanup must follow the recursive call
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Lcs_ret_normal
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    je .Lcs_ret_normal

    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    je .Lcs_ret_tre_add

    # Direct Tail Recursion: `return self(a0, ...)`
    mov r13, qword ptr [r12 + NODE_OFF_A]   # NODE_CALL idx
    jmp .Lcs_ret_tre_jump

.Lcs_ret_tre_add:
    # Additive Tail Recursion: `return lhs + self(a0, ...)`
    mov rax, qword ptr [r12 + NODE_OFF_A]   # NODE_BINARY '+'
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_B]   # self NODE_CALL idx
    mov rdi, qword ptr [rax + NODE_OFF_A]   # lhs expr idx
    mov rax, qword ptr [rip + cg_inl_ret]
    cmp rax, r12
    jne 1f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 1f
    call cg_emit_inl_self
    jmp 2f
1:  call cg_emit_expr
2:  cmp qword ptr [rip + g_no_ovf_checks], 0
    je .Lcs_tre_add_checked
    # Wrapping addition is associative: acc += lhs directly.
    mov edi, 0x01
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcs_ret_tre_jump

.Lcs_tre_add_checked:
    # Preserve source-order overflow checks (#205):
    # Accumulate in O(1) stack while all nonzero terms keep one sign and fit in i64.
    # On opposite sign or partial-sum overflow, fall back to a real recursive call so
    # `acc + (lhs + self(...))` traps if and only if source order traps.
    # test rax, rax; jz .Ltre_add_done
    mov edi, 0xC08548; call emit_u24
    mov edi, 0x840F; call emit_u16
    mov rbx, qword ptr [rip + g_code_len]   # patch1: jz .Ltre_add_done
    call emit_zero32
    # cmp acc, 0; jz +8 (skip opposite-sign check when acc == 0)
    mov edi, 0x83
    mov rsi, qword ptr [rip + cg_tre_acc]
    mov edx, 7
    call emit_rex_op_rm
    xor edi, edi; call emit_u8
    mov edi, 0x0874; call emit_u16
    # mov rcx, acc (3B); xor rcx, rax (3B); js +12 (2B) -> 8B total
    mov edi, 0x8B
    mov rsi, qword ptr [rip + cg_tre_acc]
    mov edx, 1
    call emit_rex_op_rm
    mov edi, 0xC13148; call emit_u24
    mov edi, 0x0C78; call emit_u16
    # add acc, rax (3B); jno .Ltre_add_done (6B); sub acc, rax (3B) -> 12B total
    mov edi, 0x01
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    mov edi, 0x810F; call emit_u16
    mov r14, qword ptr [rip + g_code_len]   # patch2: jno .Ltre_add_done
    call emit_zero32
    mov edi, 0x29
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    # Cold fallback: push acc; push rax (16B aligned); call self(...); rax = old_acc + (lhs + rax)
    mov rdi, qword ptr [rip + cg_tre_acc]
    call emit_push_reg
    mov edi, 0x50; call emit_u8
    push qword ptr [rip + cg_fact_n]
    mov qword ptr [rip + cg_rax_end], -1
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov rdi, r13
    call cg_emit_expr
    pop rdi
    call cg_fact_undo
    call cg_bchk_clear
    mov edi, 0x59; call emit_u8             # pop rcx (lhs)
    mov edi, 0xC80148; call emit_u24        # add rax, rcx
    mov rdi, r12
    call cg_store_checked
    mov edi, 0x59; call emit_u8             # pop rcx (old_acc)
    mov edi, 0xC80148; call emit_u24        # add rax, rcx
    mov rdi, r12
    call cg_store_checked
    cmp qword ptr [rip + cg_inl_active], 0
    jne 3f
    call cg_emit_epilogue
    jmp 4f
3:  call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 48], rax
    call emit_zero32
4:  # .Ltre_add_done: patch jz (rbx) and jno (r14) to here
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    lea rcx, [rbx + 4]; mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + rbx], r8d
    lea rcx, [r14 + 4]; mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r14], r8d
    mov qword ptr [rip + cg_rax_end], -1
    mov qword ptr [rip + cg_rax_copy_end], -1

.Lcs_ret_tre_jump:
    # Evaluate self_call args and store into param var_ids 0..k-1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # arg head
    mov ebx, dword ptr [rax + NODE_OFF_EXTRA] # arg count
    cmp ebx, 1
    jne .Lcs_tre_multi
    # 1-arg fast path (e.g., `n = n - 2`): eval directly into param 0
    mov rdi, r14
    call cg_emit_expr
    xor edi, edi
    call cg_store_var_rax
    xor edi, edi
    call cg_fact_kill
    jmp .Lcs_tre_jmp_top

.Lcs_tre_multi:
    xor ebx, ebx
.Lcs_tre_push:
    cmp r14, -1; je .Lcs_tre_pop
    mov rdi, r14; call cg_emit_expr
    inc ebx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    cmp r14, -1; je 1f                      # the last value stays in rax
    call emit_push_rax             # push rax
    jmp .Lcs_tre_push
.Lcs_tre_pop:
    dec ebx
    js .Lcs_tre_jmp_top
    mov edi, 0x58; call emit_u8             # pop rax
    jmp 2f
1:  dec ebx
2:  mov edi, ebx;  call cg_store_var_rax
    mov edi, ebx;  call cg_fact_kill
    jmp .Lcs_tre_pop

.Lcs_tre_jmp_top:
    mov rsi, qword ptr [rip + cg_tre_rot_off]
    cmp rsi, -1
    je 1f
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    call cg_emit_branch_back_if_false
    mov rdi, qword ptr [rip + cg_tre_rot_then]
    cmp rdi, -1
    je 2f
    call cg_emit_jmp_back
    jmp .Lcs_tre_done
2:  mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_then], rax
    mov rbx, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [rip + cg_tre_rot_blk]
    call cg_emit_block
    mov rdi, rbx
    call cg_fact_undo
    jmp .Lcs_tre_done
1:  # jmp cg_fn_tre_top (E9 <rel32>)
    mov rdi, qword ptr [rip + cg_fn_tre_top]
    call cg_emit_jmp_back
.Lcs_tre_done:
    mov rcx, qword ptr [rbp - 48]
    cmp rcx, -1
    je .Lcs_ret
    mov rax, qword ptr [rip + g_code_len]
    lea r8, [rcx + 4]
    sub rax, r8
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    jmp .Lcs_ret

.Lcs_ret_normal:
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lcs_ret_sret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lcs_ret_zero
    # Backend direct self tail call for non-i64/non-TRE returns (e.g. f64, #622)
    cmp qword ptr [rip + cg_tail_direct_ok], 0
    je 90f
    cmp qword ptr [rip + backend_defer_frame], 0
    jne 90f
    cmp qword ptr [rip + cg_try_frame], 0
    jne 90f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 90f
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL
    jne 90f
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + cg_cur_fn_idx]
    jne 90f
    push rdi
    call cg_emit_void_tail_call
    pop rdi
    test eax, eax
    jnz .Lcs_ret
90: call cg_emit_expr
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcs_ret_epil
    # add rax, acc (base_val + acc): it finishes the + of a tail return
    mov edi, 0x03
    mov rsi, qword ptr [rip + cg_tre_acc]
    xor edx, edx
    call emit_rex_op_rm
    mov rdi, qword ptr [rip + cg_tre_add_ret]
    test rdi, rdi
    cmovz rdi, r12
    call cg_store_checked
    jmp .Lcs_ret_epil
.Lcs_ret_zero:
    mov edi, 0xC031; call emit_u16
.Lcs_ret_epil:
    cmp qword ptr [rip + cg_inl_active], 0
    jne .Lcs_ret                            # the inlined copy's result stays in rax
    call cg_emit_deferred_return
    call cg_emit_epilogue
    jmp .Lcs_ret

# cg_vec_elem_size(edi=vec_or_sb_or_map_ty) -> eax (byte size of one element/bucket)
cg_vec_elem_size:
    movzx eax, dil
    cmp eax, TY_SB
    jne 1f
    mov eax, 1
    ret
1:  cmp eax, TY_VEC_AGG
    jne 15f
    call ty_vec_elem
    mov edi, eax
    jmp ty_elem_stride
15: cmp eax, TY_MAP
    jb 2f
    mov eax, 24
    ret
2:  and eax, 15
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    ret

# cg_rhs_is_byref_vec(rdi=rhs_node_idx) -> eax (1 if NODE_IDENT of VMETA_BYREF param)
cg_rhs_is_byref_vec:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_var_type
    test eax, VMETA_BYREF
    jz 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# cg_emit_vec_assign_body(edi=vec_ty, rsi=rhs_node_idx)
# Emits transfer from rsi (&src) to rdi (&dst): frees old dst, clones if byref else moves + zeroes src.
cg_emit_vec_assign_body:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12, rsi
    # cmp rsi, rdi (48 39 FE); je .skip (74 <rel8>)
    mov edi, 0x74FE3948; call emit_u32
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    # push rsi (56); push rdi (57) -> 16B aligned; call HELPER_VEC_FREE(rdi); pop rdi (5F); pop rsi (5E)
    mov edi, 0x5756; call emit_u16
    mov edi, HELPER_VEC_FREE; call cg_helper_direct
    mov edi, 0x5E5F; call emit_u16
    mov rdi, r12
    call cg_rhs_is_byref_vec
    test eax, eax
    jnz .Lvab_clone
    # Move 24 bytes [rsi] -> [rdi] and zero [rsi]
    movabs rdi, 0x8B48078948068B48; call emit_u64; movabs rdi, 0x8B48084789480846; call emit_u64; movabs rdi, 0xC031104789481046; call emit_u64; movabs rdi, 0x4808468948068948; call emit_u64; mov edi, 0x104689; call emit_u24
    jmp .Lvab_patch
.Lvab_clone:
    # mov edx, elem_size | (is_map_or_set << 31); call HELPER_VEC_CLONE (#535)
    mov edi, ebx
    call cg_vec_elem_size
    movzx ecx, bl
    cmp ecx, TY_MAP; jb 1f
    or eax, 0x80000000
1:  push rax
    call emit_mov_edx_op
    pop rdi; call emit_u32
    mov edi, HELPER_VEC_CLONE; call cg_helper_direct
.Lvab_patch:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 1]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + r13], al
    pop r13
    pop r12
    pop rbx
    ret

# Direct construction is safe only for a fresh destination with the exact
# struct type. Nested expressions keep their own temps. Reassignments can
# read the old value and handles can require clone/drop, so retain their copies.
# edi = destination offset (0 for sret), r12 = statement, r14d = type.
cg_try_construct:
    cmp r14d, TY_STRUCT_BASE; jb .Lconstruct_no
    cmp r14d, TY_ENUM_BASE; jae .Lconstruct_no
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    mov rcx, rsi
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], r14d; jne .Lconstruct_no
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_STRUCT_LIT; je .Lconstruct_ok
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne .Lconstruct_no
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + g_fn_count]; jae .Lconstruct_no
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Lconstruct_no
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Lconstruct_no
.Lconstruct_ok:
    mov qword ptr [rip + cg_dest_node], rcx
    mov dword ptr [rip + cg_dest_off], edi
    mov rdi, rsi
    call cg_emit_expr
    mov qword ptr [rip + cg_dest_node], 0
    mov eax, 1
    ret
.Lconstruct_no:
    xor eax, eax
    ret

.Lcs_agg_assign:
    mov r13d, eax                           # byte size (multiple of 8)
    mov r14d, ecx                           # full dst vmeta type
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; jne .Lcs_agg_copy
    call cg_sym_loc
    test eax, eax; jns .Lcs_agg_copy
    mov edi, eax
    call cg_try_construct
    test eax, eax; jnz .Lcs_ret
.Lcs_agg_copy:
    call cg_expr_a  # rax = src aggregate ptr
    # mov rsi, rax (48 89 C6)
    call emit_mov_rsi_rax
    call cg_sym_loc
    mov esi, eax
    mov edi, 7                              # rdi = &dst_slot
    call cg_emit_lea_rbp
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp .Lcs_ret
1:  mov edi, r13d
    call cg_emit_rep_movsq
    jmp .Lcs_ret

.Lcs_byref_assign:
    # Reassigning a `mut p: Struct/Vec/StringBuilder` parameter copies or transfers into *p
    mov r14d, ecx
    call cg_expr_a_push  # rax = src aggregate ptr ; push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax                    # rax = dst aggregate ptr (*p)
    # mov rdi, rax (48 89 C7); pop rsi (5E)
    mov edi, 0x5EC78948; call emit_u32
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp .Lcs_ret
1:  # A mutable parameter can refer to a field with no slot padding.
    mov edi, r14d
    and edi, ~VMETA_BYREF
    call ty_exact_size
    mov edi, eax
    test edi, 7; jz 2f
    call cg_emit_rep_movsb
    jmp .Lcs_ret
2:  call cg_emit_rep_movsq
    jmp .Lcs_ret

.Lcs_ret_sret:
    mov r14d, dword ptr [rax + FN_OFF_RET_TYPE]
    xor edi, edi
    call cg_try_construct
    test eax, eax; jnz .Lcs_ret_epil
    mov edi, r14d
    call ty_sret_size
    mov r13d, eax
    call cg_expr_a  # rax = src aggregate ptr
    # mov rsi, rax (48 89 C6)
    call emit_mov_rsi_rax
    xor edi, edi
    call cg_load_var_rax                    # rax = sret_ptr (var_id 0)
    # mov rdi, rax (48 89 C7)
    call emit_mov_rdi_rax
    movzx eax, r14b
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, r14d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_vec_assign_body
    jmp 2f
1:  mov edi, r13d
    call cg_emit_rep_movsq
2:  xor edi, edi
    call cg_load_var_rax                    # return sret_ptr in rax
    jmp .Lcs_ret_epil

# --- If / Else (Fused Branch) ---
# Facts learned inside a branch stay there; variables assigned in it get the union of the
# ranges at the end of each branch that falls through
.Lcs_if:
    cmp qword ptr [rip + backend_defer_frame], 0
    jne .Lcs_if_normal                      # fused exits would skip cleanup
    # Single-branch fast path for `if (cond) { break; }` and `if (cond) { continue; }`
    cmp qword ptr [r12 + NODE_OFF_C], -1
    jne .Lcs_if_normal
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lcs_if_normal
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lcs_if_normal
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lcs_if_normal
    mov edx, dword ptr [rcx + NODE_OFF_KIND]
    cmp edx, NODE_RETURN; je .Lcs_if_return
    cmp edx, NODE_BREAK; je .Lcs_if_bc
    cmp edx, NODE_CONTINUE; jne .Lcs_if_normal
.Lcs_if_bc:
    push rdx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_true_guard
    pop rdx
    cmp edx, NODE_BREAK
    jne 1f
    mov rcx, qword ptr [rip + cg_brk_cnt]
    cmp rcx, JUMPS_MAX; jae .Lcs_jumps_full
    mov r8, qword ptr [rip + cg_brk_offs];   mov dword ptr [r8 + rcx * 4], eax
    mov r8, qword ptr [rip + cg_brk_depths]
    mov r9, qword ptr [rip + cg_loop_depth]
    mov r10, qword ptr [rip + cg_sw_depth]
    test r10, r10; jz 10f
    cmp r10, 64; jae 10f
    lea r11, [rip + cg_sw_lstack]
    cmp r9, qword ptr [r11 + r10 * 8]; jne 10f
    mov r9d, r10d; or r9d, 0x40000000
10: mov dword ptr [r8 + rcx * 4], r9d
    inc rcx; mov qword ptr [rip + cg_brk_cnt], rcx
    jmp 2f
1:  mov rcx, qword ptr [rip + cg_cnt_cnt]
    cmp rcx, JUMPS_MAX; jae .Lcs_jumps_full
    mov r8, qword ptr [rip + cg_cnt_offs];   mov dword ptr [r8 + rcx * 4], eax
    mov r8, qword ptr [rip + cg_cnt_depths]; mov r9, qword ptr [rip + cg_loop_depth]
    mov dword ptr [r8 + rcx * 4], r9d
    inc rcx; mov qword ptr [rip + cg_cnt_cnt], rcx
2:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    jmp .Lcs_ret

.Lcs_if_return:
    # Let the usual case fall through. Only a literal boolean with no
    # cleanup at this site can use the shared epilogue after the body.
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_sdc_stop_stmt], -1; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_try_frame], 0; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_loop_depth], 0; je .Lcs_if_normal
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_cur_tre_kind], 0; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0; jne .Lcs_if_normal
    cmp qword ptr [rip + cg_str_active], 0; jne .Lcs_if_normal
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_BOOL; jne .Lcs_if_normal
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je .Lcs_if_normal
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BOOL; jne .Lcs_if_normal
    mov rbx, qword ptr [rcx + NODE_OFF_A]
    cmp rbx, 1; ja .Lcs_if_normal
    lea rcx, [rip + cg_loop_bool_ret]
    lea rbx, [rcx + rbx * 8]
    mov rsi, qword ptr [rbx]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov edx, 1
    call cg_emit_guard_part
    mov qword ptr [rbx], rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    call cg_bchk_clear
    jmp .Lcs_ret

.Lcs_if_normal:
    # Preserve the reduction checks on both arms of speculative worker code.
    cmp qword ptr [rip + cg_par_acc_id], -1
    jne .Lcs_if_branches
    mov rdi, r12
    call cg_try_ifconv
    test eax, eax
    jnz .Lcs_ret
    mov rdi, r12
    call cg_try_ifconv2
    test eax, eax
    jnz .Lcs_ret
.Lcs_if_branches:
    mov rax, qword ptr [rip + cg_js_top]
    push rax
    push rax                                # [rsp] = frame base
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, rax
    call cg_collect_asg
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, qword ptr [rsp]
    call cg_collect_asg
    # Keep consecutive comparisons of the same value together inside a loop.
    # A nonmatching value falls through every test to the final else.
    cmp qword ptr [rip + cg_loop_depth], 0
    je .Lcs_if_pair
    mov rdi, r12
    call cg_case_var
    test eax, eax
    js .Lcs_if_pair
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    call cg_case_var
    cmp eax, r13d
    jne .Lcs_if_pair
    mov rbx, qword ptr [rsp]
    mov qword ptr [rbp - 48], 0            # head of jumps to a shared join
    call .Lcs_cases
    mov rdi, qword ptr [rbp - 48]
    call cg_patch_guard
    jmp .Lcs_if_join

.Lcs_if_pair:
    mov rbx, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_guard
    mov r13, rax                            # guard exits
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_if_then_off], rax

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_if_block
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jnz 1f
    mov rdi, qword ptr [rsp]
    call cg_js_union
1:  mov rdi, rbx
    call cg_fact_undo
    call cg_bchk_clear

    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1
    je .Lcs_if_no_else

    call emit_jmp_op
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32

    mov rdi, r13
    call cg_patch_guard

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov qword ptr [rip + cg_rax_end], -1
    call cg_emit_if_block
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_block_exits
    test eax, eax
    jnz 1f
    mov rdi, qword ptr [rsp]
    call cg_js_union
1:  mov rdi, rbx
    call cg_fact_undo

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], eax
    jmp .Lcs_if_join

.Lcs_if_no_else:
    mov rdi, r13
    call cg_patch_guard
    # `if (cond) { ...; return; }`: the rest of the enclosing block runs only when !cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jz 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
1:  mov rdi, qword ptr [rsp]
    call cg_js_union
.Lcs_if_join:
    call cg_bchk_clear
    pop rdi
    pop rdi
    call cg_js_apply
    jmp .Lcs_ret

# cg_case_var(rdi=node ptr) -> eax=variable in `if (x == integer) ... else ...`, or -1.
cg_case_var:
    mov eax, -1
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IF
    jne 9f
    cmp qword ptr [rdi + NODE_OFF_C], -1
    je 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_EQ
    jne 9f
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    cmp rdx, -1
    je 9f
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT
    jne 9f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1
    je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
9:  ret

# r12 = current if, r13d = compared variable, rbx = assigned-variable frame.
# Emit matching arms in reverse order. Each contributes to the same range
# union and jumps directly to the join, even for a long chain of tests.
.Lcs_cases:
    push r12
    push r14
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_true_guard
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    call cg_case_var
    cmp eax, r13d
    jne .Lcs_case_default
    mov r12, rdi
    call .Lcs_cases
    mov r12, qword ptr [rsp + 16]
    jmp .Lcs_case_match

.Lcs_case_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call .Lcs_case_arm
.Lcs_case_match:
    mov rdi, qword ptr [rsp]
    call cg_fact_undo
    call cg_bchk_clear
    call emit_jmp_op             # jmp join
    mov edi, dword ptr [rbp - 48]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 48], rax
    call emit_u32
    mov rdi, r14
    call cg_patch_guard
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call .Lcs_case_arm
    mov rdi, qword ptr [rsp]
    call cg_fact_undo
    add rsp, 8
    pop r14
    pop r12
    ret

.Lcs_case_arm:
    push rdi
    mov qword ptr [rip + cg_rax_end], -1
    call cg_emit_if_block
    mov rdi, qword ptr [rsp]
    call cg_block_exits
    test eax, eax
    jnz 1f
    mov rdi, rbx
    call cg_js_union
1:  pop rdi
    ret

# cg_par_accept_var_ok(edi=var_id) -> eax=1 if var needs no [rbp] frame slot in par-accept worker
cg_par_accept_var_ok:
    cmp edi, 0; jl .Lpav_no
    cmp edi, CG_MAX_VARS; jae .Lpav_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdi], 0; jne .Lpav_no
    mov rcx, qword ptr [rip + cg_local_len]
    cmp dword ptr [rcx + rdi * 4], 0; jne .Lpav_no
    mov rcx, qword ptr [rip + cg_case_buf]
    cmp dword ptr [rcx + rdi * 4], 0; jne .Lpav_no
    mov rcx, qword ptr [rip + cg_read_buf]
    cmp dword ptr [rcx + rdi * 4], 0; jne .Lpav_no
    mov rcx, qword ptr [rip + cg_wrap_buf]
    cmp dword ptr [rcx + rdi * 4], 0; jne .Lpav_no
    mov rcx, qword ptr [rip + cg_var_loc]
    mov eax, dword ptr [rcx + rdi * 4]
    cmp eax, -0x1000000; je .Lpav_yes
    test eax, eax; js .Lpav_no
.Lpav_yes:
    mov eax, 1
    ret
.Lpav_no:
    xor eax, eax
    ret

# cg_par_accept_no_spills(rdi=node_idx) -> eax=1 if subtree uses no spilled [rbp] slots
cg_par_accept_no_spills:
    cmp rdi, -1
    jne 1f
    mov eax, 1
    ret
1:  push rbx
    push r12
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;       je .Lpns_yes
    cmp eax, NODE_FLOAT;     je .Lpns_yes
    cmp eax, NODE_BOOL;      je .Lpns_yes
    cmp eax, NODE_STR;       je .Lpns_yes
    cmp eax, NODE_BREAK;     je .Lpns_yes
    cmp eax, NODE_CONTINUE;  je .Lpns_yes
    cmp eax, NODE_IDENT;     je .Lpns_sym
    cmp eax, NODE_LEN;       je .Lpns_sym
    cmp eax, NODE_LET;       je .Lpns_sym_a
    cmp eax, NODE_INDEX;     je .Lpns_sym_a
    cmp eax, NODE_FOR_RANGE; je .Lpns_fr
    cmp eax, NODE_BLOCK;     je .Lpns_list_a
    cmp eax, NODE_CALL;      je .Lpns_list_a
    cmp eax, NODE_METHOD;    je .Lpns_method
    cmp eax, NODE_EXPR_STMT; je .Lpns_a
    cmp eax, NODE_UNARY;     je .Lpns_a
    cmp eax, NODE_CAST;      je .Lpns_a
    cmp eax, NODE_BINARY;    je .Lpns_ab
    cmp eax, NODE_WHILE;     je .Lpns_ab
    cmp eax, NODE_IF;        je .Lpns_abc
    jmp .Lpns_no
.Lpns_sym:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_par_accept_var_ok
    jmp .Lpns_ret
.Lpns_sym_a:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_par_accept_var_ok
    test eax, eax; jz .Lpns_ret
    jmp .Lpns_a
.Lpns_fr:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_par_accept_var_ok
    test eax, eax; jz .Lpns_ret
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_par_accept_var_ok
    test eax, eax; jz .Lpns_ret
    jmp .Lpns_abc
.Lpns_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_par_accept_no_spills
    test eax, eax; jz .Lpns_ret
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp .Lpns_list
.Lpns_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lpns_list:
    cmp rbx, -1; je .Lpns_yes
    mov rdi, rbx
    call cg_par_accept_no_spills
    test eax, eax; jz .Lpns_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lpns_list
.Lpns_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_par_accept_no_spills
    test eax, eax; jz .Lpns_ret
.Lpns_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_par_accept_no_spills
    test eax, eax; jz .Lpns_ret
.Lpns_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_par_accept_no_spills
    jmp .Lpns_ret
.Lpns_yes:
    mov eax, 1
    jmp .Lpns_ret
.Lpns_no:
    xor eax, eax
.Lpns_ret:
    pop r12
    pop rbx
    ret

# --- While (rotated: guard once, then the condition sits at the bottom) ---
.Lcs_while:
    # Default multi-core worker pool for pure infinite `while (true) { net.tcpAccept(...); ... }`
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT
    jz .Lcs_while_chk_true
    cmp qword ptr [rip + cg_has_frame], 0
    je .Lcs_while_par_ok
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_par_accept_no_spills
    test eax, eax
    jz .Lcs_while_chk_true
.Lcs_while_par_ok:
    # Snapshot callee-saved regs (rbx, r12..r15), dispatch up to 8 accept workers via __rt_par_accept
    lea rdi, [rip + .Lpar_snap_save_start]
    mov esi, .Lpar_snap_save_end - .Lpar_snap_save_start
    call emit_bytes
    # lea rdi, [rip + worker_disp32] (48 8D 3D <disp32>); mov rsi, rsp (48 89 E6)
    mov edi, 0x3D8D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]
    call emit_zero32; mov edi, 0xE68948; call emit_u24
    mov edi, HELPER_PAR_ACCEPT
    mov esi, HBIT_PAR_ACCEPT
    call emit_call_helper
    # add rsp, 48; jmp .after_worker
    mov edi, 0x30C48348; call emit_u32; call emit_jmp_op
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32
    # Outlined accept worker(rdi=snap)
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], eax
    # mov rdx, rdi (48 89 FA) so .Lpar_wpro_start restores rbx..r15 from snap
    mov edi, 0xFA8948; call emit_u24
    lea rdi, [rip + .Lpar_wpro_start]
    mov esi, .Lpar_wpro_end - .Lpar_wpro_start
    call emit_bytes
    push qword ptr [rip + cg_str_cache_off]
    mov qword ptr [rip + cg_str_cache_off], 0
    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12
    call cg_loop_enter
    push rax
    call cg_bchk_clear
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    call cg_bchk_clear
    mov rdi, r13
    call cg_emit_jmp_back
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_brk_offs]
    mov rdx, qword ptr [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    pop qword ptr [rip + cg_str_cache_off]
    lea rdi, [rip + .Lpar_wepi_start]
    mov esi, .Lpar_wepi_end - .Lpar_wepi_start
    call emit_bytes
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]; sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r14], eax
    jmp .Lcs_ret

.Lcs_while_chk_true:
    call cg_try_rand_while
    test eax, eax
    jnz .Lcs_ret
    # Zero-branch fast path for `while (true) { ... }`
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lcs_while_norm
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL
    jne .Lcs_while_norm
    cmp qword ptr [rax + NODE_OFF_A], 1
    jne .Lcs_while_norm
    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12; call cg_begin_str_scope
    mov dword ptr [rbp - 40], eax
    mov r14, -1
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    call cg_bchk_clear
    mov rdi, r12
    call cg_align_body
    mov r13, qword ptr [rip + g_code_len]
    cmp dword ptr [rbp - 40], 0; je 11f
    mov edi, 1; call cg_emit_str_scope_op
11: mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    call cg_bchk_clear
    mov rdi, r13
    call cg_emit_jmp_back
    jmp .Lcs_loop_exit

.Lcs_while_norm:
    call cg_try_rem_loop
    test eax, eax; jnz .Lcs_ret
    mov rdi, r12; call cg_begin_str_scope
    mov dword ptr [rbp - 40], eax
    test eax, eax; jz 11f
    inc qword ptr [rip + cg_loop_depth]
    push -1
    jmp 12f
11: mov rdi, r12
    call cg_sink_pick
    push rax                                # statement to run at the top of the next iteration
    inc qword ptr [rip + cg_loop_depth]
12: mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_guard
    mov r14, rax                            # guard jcc patch off
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    pop rax
    cmp rax, -1
    je 1f
    push rax
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [rsp + 8]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_expr_safe
    pop rdi
    push rax
    call cg_fact_undo
    pop rax
    test eax, eax
    pop rax
    jnz .Lcs_while_sink
1:  mov rdi, r12
    call cg_align_body
    mov r13, qword ptr [rip + g_code_len]   # body start
    cmp dword ptr [rbp - 40], 0; je 13f
    mov edi, 1; call cg_emit_str_scope_op
13:

    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo

    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit

# The body ends with `v = e; t`, e cannot trap and v is dead after the loop: v = e moves to
# the top of the next iteration, behind the loop test, so the last iteration skips it.
.Lcs_while_sink:
    push rax
    call emit_jmp_op
    push qword ptr [rip + g_code_len]       # entry jump to the rest of the body
    call emit_zero32
    mov rdi, r12
    call cg_align_body
    mov r13, qword ptr [rip + g_code_len]
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 24]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo                       # the rest of the body also starts from the loop head
    mov rcx, qword ptr [rsp + 8]
    mov rax, qword ptr [rip + g_code_len]
    lea rdx, [rcx + 4]
    sub rax, rdx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
1:  cmp rdi, qword ptr [rsp + 16]
    je 2f
    push rdi
    call cg_emit_stmt
    pop rdi
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    jmp 1b
2:  shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rdi + NODE_OFF_NEXT]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    add rsp, 16
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit

# --- Classic `for (init; cond; step) { body }` ---
.Lcs_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je .Lcs_for_enter
    call cg_emit_stmt
.Lcs_for_enter:
    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12; call cg_begin_str_scope
    mov dword ptr [rbp - 40], eax
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je .Lcs_for_body
    call cg_emit_guard
    mov r14, rax
.Lcs_for_body:
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax
    mov rdi, r12
    call cg_align_body
    mov r13, qword ptr [rip + g_code_len]
    cmp dword ptr [rbp - 40], 0; je 11f
    mov edi, 1; call cg_emit_str_scope_op
11: push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_emit_block
    # A `continue` reaches the step with the head ranges, not the ones at the end of the body
    bt rbx, 33
    jnc 1f
    mov rdi, qword ptr [rsp]
    call cg_fact_undo

1:  mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lcs_for_back
    call cg_emit_stmt
.Lcs_for_back:
    pop rdi
    call cg_fact_undo
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    cmp rdi, -1; je .Lcs_for_inf
    call cg_emit_branch_back_if_true
    jmp .Lcs_loop_exit
.Lcs_for_inf:
    mov rdi, r13
    call cg_emit_jmp_back

# Shared loop exit: r14 = guard jcc patch offset (or -1); patch it and the breaks to here
.Lcs_loop_exit:
    mov qword ptr [rip + cg_rax_copy_end], -1
    cmp r14, -1; je .Lcs_for_brks
    mov rdi, r14
    call cg_patch_guard
.Lcs_for_brks:
    push qword ptr [rip + cg_brk_cnt]
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_brk_offs]
    mov rdx, qword ptr [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    pop rax
    cmp rax, qword ptr [rip + cg_brk_cnt]
    jne 1f                                  # a break jumped here -> drop loop-cond bchk facts
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE
    jne 1f
    cmp r14, -1
    jne 2f                                  # normal while with 0 breaks -> keep loop-cond bchk facts!
1:  call cg_bchk_clear
2:  cmp dword ptr [rbp - 40], 0; je 3f
    cmp dword ptr [rbp - 40], 2; je 4f      # keep last iteration's live string
    mov edi, 1; call cg_emit_str_scope_op
4:  dec qword ptr [rip + cg_str_active]
3:  dec qword ptr [rip + cg_loop_depth]
    mov rdi, r12
    mov rsi, rbx
    call cg_loop_leave
    jmp .Lcs_ret

# cg_par_uses_stack_outer(rdi=node_idx, esi=iv_id) -> eax=1 if any read var < iv_id is stack-allocated (issue #761)
cg_par_uses_stack_outer:
    cmp rdi, -1; je .Lpuso_no
    push rbx; push r12; push r13
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT; je .Lpuso_ident
    cmp eax, NODE_BLOCK; je .Lpuso_list_a
    cmp eax, NODE_CALL;  je .Lpuso_list_a
    cmp eax, NODE_METHOD; je .Lpuso_ab_list
    cmp eax, NODE_IF;    je .Lpuso_abc
    cmp eax, NODE_FOR;   je .Lpuso_abcd
    cmp eax, NODE_FOR_RANGE; je .Lpuso_abc
    cmp eax, NODE_SLICE_EXPR; je .Lpuso_abc
    cmp eax, NODE_WHILE; je .Lpuso_ab
    cmp eax, NODE_BINARY; je .Lpuso_ab
    cmp eax, NODE_INDEX; je .Lpuso_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Lpuso_ab
    cmp eax, NODE_UNARY; je .Lpuso_a
    cmp eax, NODE_CAST;  je .Lpuso_a
    cmp eax, NODE_LET;   je .Lpuso_a
    cmp eax, NODE_ASSIGN; je .Lpuso_a
    cmp eax, NODE_RETURN; je .Lpuso_a
    cmp eax, NODE_EXPR_STMT; je .Lpuso_a
    cmp eax, NODE_FIELD; je .Lpuso_a
    jmp .Lpuso_done_no
.Lpuso_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, r13d; jae .Lpuso_done_no
    call cg_get_var_loc
    test eax, eax; jns .Lpuso_done_no
    mov eax, 1; pop r13; pop r12; pop rbx; ret
.Lpuso_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_par_uses_stack_outer
    pop r13; pop r12; pop rbx; ret
.Lpuso_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_par_uses_stack_outer
    pop r13; pop r12; pop rbx; ret
.Lpuso_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_par_uses_stack_outer
    pop r13; pop r12; pop rbx; ret
.Lpuso_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, r13d; call cg_par_uses_stack_outer
    pop r13; pop r12; pop rbx; ret
.Lpuso_ab_list:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rbx, qword ptr [r12 + NODE_OFF_B]; jmp 1f
.Lpuso_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lpuso_done_no
    mov rdi, rbx; mov esi, r13d; call cg_par_uses_stack_outer
    test eax, eax; jnz .Lpuso_yes
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lpuso_yes:
    mov eax, 1; pop r13; pop r12; pop rbx; ret
.Lpuso_done_no:
    pop r13; pop r12; pop rbx
.Lpuso_no:
    xor eax, eax; ret

# cg_range_is_unsigned(rdi=NODE_FOR_RANGE ptr) -> eax=1 if loop variable is unsigned (#145)
cg_range_is_unsigned:
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    call cg_var_type
    movzx eax, al
    cmp eax, 14
    jae 1f
    lea rcx, [rip + g_ty_unsigned]
    movzx eax, byte ptr [rcx + rax]
    ret
1:  xor eax, eax
    ret

# --- Register-Allocated Safe Range `for (let i of start..[=]end) { body }` ---
.Lcs_for_range:
    # Unsigned ranges (e.g. u64) must use unsigned comparisons and skip signed-only rewrites (#145).
    mov rdi, r12
    call cg_range_is_unsigned
    test eax, eax
    jz 0f
    mov qword ptr [rbp - 48], -1
    jmp .Lfr_scalar
0:
    # If marked FLAG_PAR_LOOP (default multi-core, provably pure reduction), emit parallel worker
    # only when iv, end, acc, and all outer vars read in the body are register-allocated (issue #761).
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz 1f
    call cg_sym_loc
    test eax, eax; js 1f
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call cg_get_var_loc
    test eax, eax; js 1f
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call cg_get_var_loc
    test eax, eax; js 1f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_par_uses_stack_outer
    test eax, eax; jz .Lcs_for_range_par
1:

    mov rdi, r12
    mov qword ptr [rbp - 48], -1
    call cg_try_range_fold
    cmp eax, 2; jne 2f
    mov qword ptr [rbp - 48], rdx
    jmp .Lfr_scalar
2:  test eax, eax; jnz .Lcs_ret

    # Hardware ERMS `rep stosb`/`rep stosq` for `for (i of 0..[=]end) { s[i] = 0; }`
    mov rdi, r12
    call cg_try_for_zero_fill
    test eax, eax
    jnz .Lcs_ret

    # Branchless CMOV conditional slice-element swap (e.g. Lomuto partition / in-place filter)
    mov rdi, r12
    call cg_try_range_cond_swap
    test eax, eax
    jnz .Lcs_ret

    # SSE2 8-byte string ASCII range-add + pmaddwd Horner rolling hash
    mov rdi, r12
    call cg_try_str_hash
    test eax, eax
    jnz .Lcs_ret

    # Hoisted-bounds SWAR 4-digit delimited decimal accumulator
    mov rdi, r12
    call cg_try_delim_dec
    test eax, eax
    jnz .Lcs_ret

    # Branchless SSE2/SWAR signed delimited decimal accumulator (`0..text.len()`)
    mov rdi, r12
    call cg_try_signed_dec
    test eax, eax
    jnz .Lcs_ret

    # Single-pass 8-byte-aligned NUL-checked wrapping byte hash (`0..s.len()`)
    mov rdi, r12
    call cg_try_str_byte_hash
    test eax, eax
    jnz .Lcs_ret

    # First-iteration peeling + inductive non-negative range specialization
    mov rdi, r12
    call cg_try_peel_range
    test eax, eax
    jnz .Lcs_ret

.Lfr_scalar:
    # var_id of `i` = NODE_OFF_SYM; var_id of hidden `end` = high 32 bits of NODE_OFF_D
    call cg_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax

    mov rdi, r12
    call cg_fr_const_end
    test eax, eax
    jnz .Lfr_end_done
    call cg_expr_b
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32                             # end_var_id
    mov edi, eax
    call cg_store_var_rax
.Lfr_end_done:
    mov rdi, r12
    call cg_loop_enter
    mov rbx, rax

    inc qword ptr [rip + cg_loop_depth]
    mov rdi, r12; call cg_begin_str_scope
    mov dword ptr [rbp - 40], eax
    # Guarded vector loops have a positive constant count. Reuse the
    # empty-loop exit fixup to jump over this ordinary scalar fallback.
    mov r14, qword ptr [rbp - 48]
    cmp r14, -1; jne .Lfr_body
    mov rdi, r12
    call cg_emit_range_cmp
    mov rdi, r12
    call cg_range_is_unsigned
    push rax
    mov edi, 0x0F; call emit_u8
    cmp qword ptr [rsp], 0
    jne 10f
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0x8D                           # jge (signed exclusive)
    jz 1f
    mov edi, 0x8F                           # jg  (signed inclusive)
    jmp 1f
10: test dword ptr [r12 + NODE_OFF_EXTRA], 1
    mov edi, 0x83                           # jae (unsigned exclusive, #145)
    jz 1f
    mov edi, 0x87                           # ja  (unsigned inclusive, #145)
1:  call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32
    pop rax
    test eax, eax
    jnz .Lfr_body                           # skip signed-range vector/string guards (#145)
    call cg_try_vec_sum
    test eax, eax; jnz .Lcs_loop_exit
    call cg_try_vec_append
    test eax, eax; jnz .Lcs_loop_exit
    mov rdi, r14
    call cg_guard_vec_sum_loop
    mov r14, rax
    mov rdi, r14
    call cg_guard_str_bytes
    mov r14, rax
.Lfr_body:
    mov rdi, r12
    call cg_align_body
    mov r13, qword ptr [rip + g_code_len]   # body start
    cmp dword ptr [rbp - 40], 0; je 11f
    mov edi, 1; call cg_emit_str_scope_op
11: push qword ptr [rip + cg_fact_n]
    mov rdi, r12
    call cg_range_is_unsigned
    test eax, eax
    jnz 12f                                 # unsigned bounds cannot use signed range facts (#145)
    mov rdi, r12
    call cg_range_loop_facts
12: # A short continue can jump directly to this body. Save the outer
    # frame across nested ranges. The depth excludes other inner loops.
    push qword ptr [rip + cg_range_head]
    push r12                                # +24 range node
    push r13                                # +16 body offset
    push qword ptr [rip + cg_loop_depth]     # +8 loop depth
    push 0                                  # +0 optional exit jump
    mov qword ptr [rip + cg_range_head], rsp
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop qword ptr [rbp - 48]                # the guard fixup is already in r14
    add rsp, 24
    pop qword ptr [rip + cg_range_head]
    pop rdi
    call cg_fact_undo

    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    call .Lfr_step
    mov rdi, qword ptr [rbp - 48]
    test rdi, rdi; jz .Lcs_loop_exit
    call cg_patch_guard
    jmp .Lcs_loop_exit
.Lfr_step:
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lfr_step_incl
    # Exclusive `..`: increment `i` by 1, then compare `i < end`
    call cg_sym_loc
    cmp eax, 0
    jl .Lfr_inc_stack
    mov edi, eax
    mov esi, 1
    call emit_add_reg_imm
    jmp .Lfr_back
.Lfr_inc_stack:
    push rax
    mov edi, 0x858348; call emit_u24
    pop rdi; call emit_u32
    mov edi, 0x01; call emit_u8

.Lfr_back:
    mov rdi, r12
    call cg_emit_range_cmp
    mov rdi, r12
    call cg_range_is_unsigned
    mov edi, 0xC                            # jl (signed)
    test eax, eax
    jz 1f
    mov edi, 0x2                            # jb (unsigned, #145)
1:  mov rsi, r13
    jmp cg_emit_jcc_back

.Lfr_step_incl:
    # Inclusive `..=`: compare `i >= end` BEFORE incrementing so `end == i64.MAX`/`u64.MAX` never wraps (#219, #145)
    mov rdi, r12
    call cg_emit_range_cmp
    mov rdi, r12
    call cg_range_is_unsigned
    mov edi, 0x8D0F                         # jge .Lfr_incl_done (signed)
    test eax, eax
    jz 10f
    mov edi, 0x830F                         # jae .Lfr_incl_done (unsigned, #145)
10: call emit_u16
    push qword ptr [rip + g_code_len]
    call emit_zero32
    call cg_sym_loc
    cmp eax, 0
    jl 1f
    mov edi, eax
    mov esi, 1
    call emit_add_reg_imm
    jmp 2f
1:  push rax
    mov edi, 0x858348; call emit_u24
    pop rdi; call emit_u32
    mov edi, 0x01; call emit_u8
2:  call emit_jmp_op                        # jmp r13 (body)
    mov rax, r13
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 4
    mov edi, eax
    call emit_u32
    pop rdx                                 # patch jge -> here (fallthrough = loop done)
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rdx
    sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rdx], eax
    ret

# --- Default Multi-Core Parallel `for (let i of start..[=]end)` Reduction ---
.Lcs_for_range_par:
    mov rdi, r12
    call cg_loop_enter
    push rax
    push rax
    mov qword ptr [rip + cg_par_fb_initial], -1
    mov qword ptr [rip + cg_par_fb_jne], -1
    mov qword ptr [rip + cg_par_fb_call], -1
    mov qword ptr [rip + cg_par_fb_skip], -1

    # 1. Snapshot parent's 5 callee-saved regs (rbx, r12, r13, r14, r15) on stack
    # +40 replay mode, +48 start, +56 end_excl
    lea rdi, [rip + .Lpar_snap_save_mod_start]
    mov esi, .Lpar_snap_save_mod_end - .Lpar_snap_save_mod_start
    call emit_bytes

.Lpar_eval_bounds:
    # 2. Evaluate start -> push; evaluate end (+1 if inclusive) -> rsi; pop rdi
    mov qword ptr [rbp - 48], -1            # optional inclusive i64.MAX overflow jmp patch
    call cg_expr_a_push  # push start
    call cg_expr_b
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lpar_end_ready
    # add rax, 1 (convert inclusive `..=` to exclusive end_excl)
    mov edi, 0x1C08348; call emit_u32
    # If end == i64.MAX, add rax, 1 overflows (OF=1) -> run inclusive sequential fallback (#220)
    # jno +28 (71 1C)
    mov edi, 0x1C71; call emit_u16
    # dec rax (48 FF C8); pop rdi (5F)
    mov edi, 0x5FC8FF48; call emit_u32
    # mov [rsp+48], rdi (48 89 7C 24 30); mov [rsp+56], rax (48 89 44 24 38)
    movabs rdi, 0x44894830247C8948; call emit_u64
    mov edi, 0x3824; call emit_u16
    # mov qword ptr [rsp+40], -2 (48 C7 44 24 28 FE FF FF FF)
    mov edi, 0x2444C748; call emit_u32; mov edi, 0x28; call emit_u8
    mov edi, -2; call emit_u32
    # jmp .Lpar_fb_run_worker (E9 <rel32>)
    call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 48], rax
    call emit_zero32
.Lpar_end_ready:
    # mov rsi, rax (48 89 C6); pop rdi (5F); mov r8, rsp (49 89 E0)
    mov edi, 0x5FC68948; call emit_u32; mov edi, 0xE08949; call emit_u24

    # Save start & end_excl into [rsp+48], [rsp+56] for exact sequential fallback if any term < 0
    movabs rdi, 0x74894830247C8948; call emit_u64; mov edi, 0x3824; call emit_u16
    # A nonzero initial value may change prefix overflow or the first residue.
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x83; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    mov edi, 0x850F00; call emit_u24
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_initial], rax
    call emit_zero32

    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_MOD
    jz .Lpar_mod_zero
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    shr eax, 16
    lea rdx, [rip + g_par_mod_vals]
    mov rdi, qword ptr [rdx + rax * 8]
    push rdi
    # movabs rcx, mod_const (48 B9 <imm64>)
    mov edi, 0xB948; call emit_u16
    pop rdi; call emit_u64
    jmp .Lpar_lea_worker
.Lpar_mod_zero:
    # xor ecx, ecx (31 C9)
    mov edi, 0xC931; call emit_u16

.Lpar_lea_worker:
    # 4. lea rdx, [rip + worker_disp32] (48 8D 15 <disp32>)
    mov edi, 0x158D48; call emit_u24
    mov r13, qword ptr [rip + g_code_len]   # worker_lea_patch_off
    call emit_zero32

    # 5. call __rt_par_for(rdi=start, rsi=end_excl, rdx=worker, rcx=mod_const, r8=snap)
    mov edi, HELPER_PAR_FOR
    mov esi, HBIT_PAR_FOR
    call emit_call_helper

    # Replay on either a suspect term or overflow while merging chunks.
    mov edi, 0x24540B48; call emit_u32; mov edi, 0x850F28; call emit_u24  # or rdx, [rsp + 40]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_jne], rax
    call emit_zero32
    # add rsp, 64 (48 83 C4 40)
    mov edi, 0x40C48348; call emit_u32
    # The initial value was zero and the pool already applied any modulus.
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x89; mov esi, eax; xor edx, edx; call emit_rex_op_rm
    # 8. jmp .after_worker (E9 <rel32>)
    call emit_jmp_op
    mov r14, qword ptr [rip + g_code_len]   # skip_jmp_patch_off
    call emit_zero32

    # Replay with the real initial value and original iteration order.
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    mov r9, qword ptr [rip + cg_par_fb_initial]
    lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx
    mov r9, qword ptr [rip + cg_par_fb_jne]
    lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx
    # mov qword ptr [rsp + 40], -1 (48 C7 44 24 28 FF FF FF FF)
    mov edi, 0x2444C748; call emit_u32; mov edi, 0x28; call emit_u8
    mov edi, -1; call emit_u32
    # .Lpar_fb_run_worker: patch inclusive i64.MAX overflow jump here (#220)
    mov r9, qword ptr [rbp - 48]
    cmp r9, -1
    je 1f
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r9 + 4]; mov rdx, rax; sub rdx, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r9], edx
1:  # mov rdi, [rsp + 48]; mov rsi, [rsp + 56]; mov rdx, rsp
    movabs rdi, 0x748B4830247C8B48; call emit_u64; mov edi, 0x89483824; call emit_u32; mov edi, 0xE2; call emit_u8
    # call worker (E8 <rel32>)
    mov edi, 0xE8; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_call], rax
    call emit_zero32
    # add rsp, 64 (48 83 C4 40); mov r_acc, rax; jmp .after_worker
    mov edi, 0x40C48348; call emit_u32
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, 0x89; mov esi, eax; xor edx, edx; call emit_rex_op_rm
    call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_par_fb_skip], rax
    call emit_zero32

.Lpar_emit_worker:
    # --- Outlined Worker Function: worker(rdi=chunk_start, rsi=chunk_end_excl, rdx=snap) -> rax ---
    mov rax, qword ptr [rip + g_code_len]   # worker_start
    # Patch `lea rdx, [rip + disp32]` at r13 and optional fallback `call worker`
    lea rcx, [r13 + 4]
    mov rdx, rax; sub rdx, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov dword ptr [r8 + r13], edx
    mov r9, qword ptr [rip + cg_par_fb_call]
    cmp r9, -1
    je .Lpar_w_pro
    lea rcx, [r9 + 4]
    mov rdx, rax; sub rdx, rcx
    mov dword ptr [r8 + r9], edx

.Lpar_w_pro:
    # Worker prologue: push rbx, r12..r15 (40B -> rsp % 16 == 0) + optional rbp frame
    lea rdi, [rip + .Lpar_wpro_start]
    mov esi, .Lpar_wpro_end - .Lpar_wpro_start
    call emit_bytes

    # Always establish rbp frame and save snap (rdx) at [rbp - snap_off]
    mov edi, 0xE5894855; call emit_u32
    mov rcx, 8
    cmp qword ptr [rip + cg_has_frame], 0
    je 1f
    mov rcx, qword ptr [rip + cg_frame_bytes]
    add rcx, 8
1:  mov qword ptr [rip + cg_par_snap_off], rcx
    add rcx, 15; and rcx, -16; add rcx, 8
    push rcx
    mov edi, 0xEC8148; call emit_u24
    pop rdi; call emit_u32
    # mov qword ptr [rbp - snap_off], rdx (48 89 95 <-snap_off>)
    mov edi, 0x958948; call emit_u24
    mov rax, qword ptr [rip + cg_par_snap_off]
    neg rax
    mov edi, eax; call emit_u32

.Lpar_w_init:
    # Copy chunk_start (rdi) -> iv_reg, chunk_end_excl (rsi) -> end_reg, zero acc_reg
    call cg_sym_loc  # iv_reg_id (0..8)
    push rax
    # mov iv_reg, rdi (89 /r with reg=7(rdi))
    mov edi, 0x89; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    pop rbx                                 # rbx = iv_reg_id

    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    call cg_get_var_loc                     # end_reg_id
    push rax
    # mov end_reg, rsi (89 /r with reg=6(rsi))
    mov edi, 0x89; mov esi, eax; mov edx, 6; call emit_rex_op_rm
    pop r13                                 # r13 = end_reg_id

    # Zero private accumulator reg (skipped when [snap+40] < 0 sequential fallback: -1 exclusive, -2 inclusive #220)
    # cmp qword ptr [rdx + 40], 0 (48 83 7A 28 00); jl <disp8> (7C)
    mov edi, 0x287A8348; call emit_u32; mov edi, 0x7C00; call emit_u16
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_get_var_loc
    mov edi, eax
    xor esi, esi
    call emit_mov_reg_imm64
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r15 + 1]
    sub rax, rcx
    mov r8, qword ptr [rip + g_code_buf]
    mov byte ptr [r8 + r15], al
.Lpar_w_loop:
    # Worker loop: while (iv_reg < end_reg) [or iv_reg == end_reg when [snap+40]==-2] { body; iv_reg += 1; }
    inc qword ptr [rip + cg_loop_depth]
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_start

    mov edi, ebx
    mov esi, r13d
    call emit_cmp_rr                        # cmp iv_reg, end_reg
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lpar_w_cmp_incl
    # jge .wdone (0F 8D <rel32>)
    mov edi, 0x8D0F; call emit_u16
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_exit1
    call emit_zero32
    push -1                                 # no exit2
    jmp .Lpar_w_body_enter
.Lpar_w_cmp_incl:
    # jg .wdone (0F 8F <rel32>)
    mov edi, 0x8F0F; call emit_u16
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_exit1
    call emit_zero32
    # jne +18 (75 12): skip [snap+40]==-2 check on normal iv < end
    mov edi, 0x1275; call emit_u16
    # mov rax, [rbp - snap_off] (48 8B 85 <disp32>) (7B)
    mov edi, 0x858B48; call emit_u24
    mov rax, qword ptr [rip + cg_par_snap_off]; neg rax
    mov edi, eax; call emit_u32
    # cmp qword ptr [rax + 40], -2 (48 83 78 28 FE) (5B)
    mov edi, 0x28788348; call emit_u32; mov edi, 0xFE; call emit_u8
    # jne .wdone (0F 85 <rel32>) (6B) -> 7+5+6 = 18B
    mov edi, 0x850F; call emit_u16
    mov rax, qword ptr [rip + g_code_len]
    push rax                                # save wloop_exit2
    call emit_zero32
.Lpar_w_body_enter:

    push r13                                # preserve end_reg_id across body
    push rbx                                # preserve iv_reg_id across body
    push qword ptr [rip + cg_fact_n]
    mov rdi, r12
    call cg_range_loop_facts
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    mov qword ptr [rip + cg_par_acc_id], rax
.Lpar_w_emit_body:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    mov qword ptr [rip + cg_par_acc_id], -1
    pop rdi
    call cg_fact_undo
    pop rbx
    pop r13

    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps

    mov qword ptr [rbp - 48], -1
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz 1f
    # Inclusive safety: if iv_reg == end_reg (i64.MAX in -2 mode), exit before iv_reg += 1 (#220)
    mov edi, ebx
    mov esi, r13d
    call emit_cmp_rr
    mov edi, 0x840F; call emit_u16          # je .wdone
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 48], rax
    call emit_zero32
1:  mov edi, ebx; mov esi, 1; call emit_add_reg_imm

    pop r15                                 # wloop_exit2 (or -1)
    pop r13                                 # wloop_exit1
    pop rax                                 # wloop_start
    # jmp wloop_start
    mov rdi, rax
    call cg_emit_jmp_back

    # Patch wloop_exit1, wloop_exit2, and optional bottom je -> .wdone
    mov rax, qword ptr [rip + g_code_len]
    mov rdx, qword ptr [rip + g_code_buf]
    lea rcx, [r13 + 4]; mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r13], r8d
    cmp r15, -1; je 2f
    lea rcx, [r15 + 4]; mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r15], r8d
2:  mov r9, qword ptr [rbp - 48]
    cmp r9, -1; je 3f
    lea rcx, [r9 + 4]; mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r9], r8d
3:

    mov rdi, rax
    mov rsi, qword ptr [rip + cg_brk_offs]
    mov rdx, qword ptr [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]

    # Return private acc_reg in RAX
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_load_var_rax

    mov edi, 0xC9; call emit_u8             # leave
.Lpar_w_epi:
    lea rdi, [rip + .Lpar_wepi_start]
    mov esi, .Lpar_wepi_end - .Lpar_wepi_start
    call emit_bytes

    # Patch skip_jmp_patch_off (r14) and optional fallback skip -> .after_worker
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    mov r8, rax; sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], r8d
    mov r9, qword ptr [rip + cg_par_fb_skip]
    cmp r9, -1
    je .Lpar_done_clean
    lea rcx, [r9 + 4]
    mov r8, rax; sub r8, rcx
    mov dword ptr [rdx + r9], r8d
.Lpar_done_clean:
    pop rsi
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret

# --- Array variable initialization / assignment ---
.Lcs_arr_init:
    mov r13d, eax                           # array type
    mov eax, r13d
    and eax, 15
    mov qword ptr [rip + cg_arr_elem], rax
    call cg_sym_loc
    mov r14d, eax                           # base offset from rbp
    mov rbx, qword ptr [r12 + NODE_OFF_A]   # rhs node idx
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lcs_arr_copy
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_ARR_REPEAT
    jnz .Lcs_arr_fill
    # [a, b, c]: store each element in place
    mov rbx, qword ptr [rax + NODE_OFF_A]
.Lcs_arr_elem:
    cmp rbx, -1
    je .Lcs_ret
    mov rdi, rbx
    call cg_emit_expr
    mov edi, 6
    mov esi, r14d
    call cg_emit_lea_rbp                    # lea rsi, [rbp + offset]
    mov rdi, qword ptr [rip + cg_arr_elem]
    call cg_emit_store_rsi
    mov rax, qword ptr [rip + cg_arr_elem]
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rax]
    add r14d, eax
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcs_arr_elem
.Lcs_arr_fill:
    # [0; N] fast zero-fill via `rep stosq` / `rep stosb`
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Lcs_arr_fill_loop
    mov rcx, rdx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rcx + NODE_OFF_KIND]
    cmp esi, NODE_INT;   je 1f
    cmp esi, NODE_FLOAT; je 1f
    cmp esi, NODE_BOOL;  jne .Lcs_arr_fill_loop
1:  cmp qword ptr [rcx + NODE_OFF_A], 0
    jne .Lcs_arr_fill_loop
    # Zero-fill: xor eax, eax; lea rdi, [rbp + off]; mov ecx, count; rep stosq / rep stosb
    mov edi, 0xC031; call emit_u16
    mov edi, 7; mov esi, r14d; call cg_emit_lea_rbp
    mov eax, r13d; shr eax, 16              # element count N
    mov rcx, qword ptr [rip + cg_arr_elem]
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    imul eax, ecx                           # total_bytes
    test eax, 7
    jnz 2f
    shr eax, 3
    push rax
    call emit_mov_ecx_op; pop rdi; call emit_u32
    mov edi, 0xAB48F3; call emit_u24
    jmp .Lcs_ret
2:  push rax
    call emit_mov_ecx_op; pop rdi; call emit_u32
    mov edi, 0xAAF3; call emit_u16
    jmp .Lcs_ret
.Lcs_arr_fill_loop:
    # [value; N]: evaluate once, then store N times
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 6
    mov esi, r14d
    call cg_emit_lea_rbp
    call emit_mov_ecx_op             # mov ecx, N
    mov edi, r13d
    shr edi, 16
    call emit_u32
    mov rbx, qword ptr [rip + g_code_len]   # loop start
    mov rdi, qword ptr [rip + cg_arr_elem]
    call cg_emit_store_rsi
    mov edi, 0xC68348; call emit_u24
    mov rax, qword ptr [rip + cg_arr_elem]
    lea rcx, [rip + g_ty_size]
    movzx edi, byte ptr [rcx + rax]
    call emit_u8                            # add rsi, element size
    mov edi, 0x75C9FF; call emit_u24
    mov rax, rbx
    sub rax, qword ptr [rip + g_code_len]
    sub rax, 1
    mov edi, eax
    call emit_u8                            # jnz loop start
    jmp .Lcs_ret
.Lcs_arr_copy:
    # A local or an array-valued call yields a pointer to its own slot.
    mov rdi, rbx
    call cg_emit_expr
    call emit_mov_rsi_rax
    mov edi, 7
    mov esi, r14d
    call cg_emit_lea_rbp                    # lea rdi, [rbp + dst]
    call emit_mov_ecx_op             # mov ecx, byte count
    mov eax, r13d
    shr eax, 16
    mov ecx, r13d
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    imul eax, ecx
    mov edi, eax
    call emit_u32
    mov edi, 0xA4F3; call emit_u16
    jmp .Lcs_ret

# --- `xs[i] = v` / `xs[i] op= v` ---
.Lcs_index_assign:
    # Fast path 1a: `comp[idx_reg] = imm8` on 1-byte slice in regs (3 instructions)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Lcs_ia_generic
    mov rdi, r12
    call cg_try_slice1_info
    test eax, eax
    jz .Lcs_ia_try8
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lcs_ia_generic
    mov r9, qword ptr [r12 + NODE_OFF_B]
    cmp r9, -1; je .Lcs_ia_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r9 + NODE_OFF_KIND]
    cmp eax, NODE_INT;  je 1f
    cmp eax, NODE_BOOL; je 1f
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_MSLICE_BASE + TY_U8
    je .Lcs_ia_var_idx
    jmp .Lcs_ia_generic
1:  push rcx; push rdx; push r8; push r9
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r9; pop r8; pop rdx; pop rcx
    cmp eax, 0; jl .Lcs_ia_generic
    push rcx; push rdx; push rax; push r8; push r9
    mov rdi, r12; call cg_set_loc
    pop r9; pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    push r9
    call cg_emit_slice_bchk_var
    pop r9
    pop rcx; add rsp, 8; pop rdx
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    xor edi, edi                            # mov byte [ptr+idx], imm8
    mov esi, dword ptr [r9 + NODE_OFF_A]
    call emit_sib1_op
    jmp .Lcs_ret

.Lcs_ia_try8:
    # Fast path 1b: `xs[idx_reg] = rhs` on an 8-byte slice in regs (zero push/pop, 1-insn store)
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lcs_ia_generic
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_try8_accum
.Lcs_ia_var_idx:
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lcs_ia_generic
    mov r13d, eax                           # idx_reg
    mov r14d, ecx                           # ptr_reg
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_MSLICE_BASE + TY_U8
    je .Lcs_ia_fast_expr
    # Sub-case A: rhs is a reg-allocated NODE_IDENT -> direct `mov [ptr + idx*8], rhs_reg`
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Lcs_ia_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_fast_expr
    push rdx                                # len_reg
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop rdx
    cmp eax, 0
    jl .Lcs_ia_fast_expr
    push rax                                # rhs_reg
    push rdx                                # len_reg
    mov rdi, r12
    call cg_set_loc
    mov r8, qword ptr [r12 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov edi, r13d
    pop rsi                                 # len_reg
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rsi                                 # rhs_reg
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + rsi]
    movzx edx, byte ptr [r8 + r14]
    movzx ecx, byte ptr [r8 + r13]
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret
.Lcs_ia_fast_expr:
    # Check the destination before the RHS. With no calls and all address
    # operands in registers, the store can use them directly after evaluation.
    push rdx
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_node_has_call
    pop rdx
    test eax, eax
    jnz .Lcs_ia_generic
    push rdx
    mov rdi, r12
    call cg_set_loc
    mov r8, qword ptr [r12 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov edi, r13d
    pop rsi
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    call cg_expr_b
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax = hw 0
    movzx edx, byte ptr [r8 + r14]
    movzx ecx, byte ptr [r8 + r13]
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_MSLICE_BASE + TY_U8
    je 1f
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret
1:  mov edi, 3
    call emit_sib1_op
    jmp .Lcs_ret

.Lcs_ia_try8_accum:
    # Fast path 1c: `c[u + v] = c[u + v] +% expr` (8-byte slice in regs, call-free expr)
    # Single bounds check + `lea rdi, [ptr + idx*8]` + eval expr + `add [rdi], rax`
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lcs_ia_generic
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lcs_ia_generic
    mov r9, qword ptr [r12 + NODE_OFF_B]
    cmp r9, -1; je .Lcs_ia_generic
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY;      jne .Lcs_ia_generic
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_PLUS_WRAP;   jne .Lcs_ia_generic
    mov r10, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je .Lcs_ia_generic
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX; jne .Lcs_ia_generic
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lcs_ia_generic
    # Verify both index expressions are `IDENT(u) + IDENT(v)` with identical (u, v)
    mov r11, qword ptr [r10 + NODE_OFF_A]
    cmp r11, -1; je .Lcs_ia_generic
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_BINARY; jne .Lcs_ia_generic
    cmp dword ptr [r11 + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lcs_ia_generic
    push rcx; push rdx; push r9
    mov rax, qword ptr [r8 + NODE_OFF_A];  shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [r11 + NODE_OFF_A]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov rax, qword ptr [r8 + NODE_OFF_B];  shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [r11 + NODE_OFF_B]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov rdi, qword ptr [r9 + NODE_OFF_B]
    call cg_node_has_call
    test eax, eax; jnz 9f
    pop r9; pop r14; pop r13                # r13 = ptr_reg, r14 = len_reg, r9 = rhs binary ptr
    push r9
    call cg_expr_a  # idx -> rax
    mov rdi, r12; call cg_set_loc
    mov esi, r14d
    call cg_emit_slice_bchk_rax
    # lea rdi, [ptr_hw + rax*8]
    lea r8, [rip + .Lreg_hw]
    mov edi, 0x8D; mov esi, 7
    movzx edx, byte ptr [r8 + r13]
    xor ecx, ecx                            # rax = hw 0
    call emit_sib8_op
    pop r9
    mov rdi, qword ptr [r9 + NODE_OFF_B]
    call cg_emit_expr                       # addend -> rax (rdi preserved)
    # add qword ptr [rdi], rax (48 01 07)
    mov edi, 0x70148; call emit_u24
    jmp .Lcs_ret
9:  pop r9; pop rdx; pop rcx

.Lcs_ia_generic:
    # A local i64 counter updated by a small literal needs no RHS spill.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; je 1f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS; jne .Lcs_ia_mov
1:  mov rdi, r12; call cg_counter_imm
    test eax, eax; jz .Lcs_ia_slow
    mov r13d, edx
    call cg_expr_a
    mov rdi, r12; call cg_set_loc
    mov rdi, r12; call cg_check_fixed_index
    mov edi, 0xC5848348                      # add [rbp + rax*8 + disp32], imm8
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; je 2f
    mov edi, 0xC5AC8348                      # sub [rbp + rax*8 + disp32], imm8
2:  call cg_emit_fixed_i64
    mov edi, r13d; call emit_u8
    call cg_jno_trap
    jmp .Lcs_ret
.Lcs_ia_mov:
    # If either slice component spilled to the stack, the address helper
    # can still store a register source without pushing it onto the stack.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Lcs_ia_slow
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcs_ia_slow
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lcs_ia_slow
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 8; jne .Lcs_ia_slow
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Lcs_ia_slow
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lcs_ia_slow
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl .Lcs_ia_slow
    mov r13d, eax                           # rhs_reg
    call cg_expr_a  # index -> rax
    mov rdi, r12
    call cg_set_loc
    # Store directly through a register slice with the computed index in rax.
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lcs_ia_addr
    mov r14d, ecx
    mov esi, edx
    call cg_emit_slice_bchk_rax
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + r13]
    movzx edx, byte ptr [r8 + r14]
    xor ecx, ecx
    mov edi, 0x89
    call emit_sib8_op
    jmp .Lcs_ret
.Lcs_ia_addr:
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE + TY_I64
    jne .Lcs_ia_addr_gen
    mov rdi, r12; call cg_check_fixed_index
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r13]
    shl edi, 2                              # REX.R
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r13]
    shl eax, 19                             # ModRM.reg
    or edi, eax; or edi, 0xC5848948
    call cg_emit_fixed_i64
    jmp .Lcs_ret
.Lcs_ia_addr_gen:
    call cg_emit_index_store_addr
    # Direct `mov qword ptr [rsi], rhs_reg`: REX(0x48|(rhs_hi<<2)) 89 (0x06|(rhs_r3<<3))
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r13]
    shl edi, 2; or edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r13]
    shl edi, 3; or edi, 0x06; call emit_u8
    jmp .Lcs_ret

.Lcs_ia_slow:
    call cg_expr_a  # index -> rax
    mov rdi, r12
    call cg_set_loc
    call cg_emit_index_store_addr
    mov edi, 0x56; call emit_u8             # push rsi
    call cg_expr_b  # rhs -> rax
    mov edi, 0x5E; call emit_u8             # pop rsi
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lcs_ia_agg
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je .Lcs_ia_store
    mov edi, 0xC18948; call emit_u24
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 2f
    mov edi, TY_I64
2:  call cg_emit_load_rsi                   # rax = old value, rcx = rhs
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_binop_rc
.Lcs_ia_store:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 3f
    mov edi, TY_I64
3:  call cg_emit_store_rsi
    jmp .Lcs_ret
.Lcs_ia_agg:
    # mov rdi, rsi (48 89 F7); mov rsi, rax (48 89 C6); rep movsb
    mov edi, 0x48F78948; call emit_u32; mov edi, 0xC689; call emit_u16
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_elem_stride
    mov edi, eax
    call cg_emit_rep_movsb
    jmp .Lcs_ret

.Lcs_field_assign:
    call cg_expr_a  # rax = base struct ptr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_emit_add_rax_imm32              # rax = &base.field
    call emit_push_rax             # push field addr
    call cg_expr_b  # rax = rhs value or agg ptr
    mov edi, 0x5E; call emit_u8             # pop rsi (= &base.field)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lcs_fa_agg
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    je .Lcs_fa_store
    # Compound assignment on scalar field: rcx = rhs, rax = old value
    mov edi, 0xC18948; call emit_u24
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_load_rsi
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_binop_rc
.Lcs_fa_store:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_store_rsi
    jmp .Lcs_ret
.Lcs_fa_agg:
    # mov rdi, rsi (48 89 F7); mov rsi, rax (48 89 C6); rep movsb
    mov edi, 0x48F78948; call emit_u32; mov edi, 0xC689; call emit_u16
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_exact_size
    mov edi, eax
    call cg_emit_rep_movsb
    jmp .Lcs_ret

# --- `for (let v of xs) { body }` ---
.Lcs_for_each:
    mov rdi, r12
    call cg_loop_enter
    push rax
    # Only reduce a single wrapping add or XOR on a plain i64 slice.
    # A checked sum must keep its sequential intermediate overflow checks.
    cmp qword ptr [rip + g_target], TARGET_X86_64; je .Lfe_check
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je .Lfe_check
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je .Lfe_check
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; jne .Lfe_normal
.Lfe_check:
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SLICE_BASE + TY_I64; je 1f
    cmp eax, TY_MSLICE_BASE + TY_I64; jne .Lfe_normal
1:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, -1; call cg_if_single_asg
    cmp rax, -1; je .Lfe_normal
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lfe_normal
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lfe_normal
    mov r14d, dword ptr [rax + NODE_OFF_EXTRA]
    cmp r14d, TOK_PLUS_WRAP; je 1f
    cmp r14d, TOK_CARET; jne .Lfe_normal
1:  mov r13d, edx
    cmp r13d, CG_MAX_VARS; jae .Lfe_normal
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r13], 0; jne .Lfe_normal
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lfe_normal
    cmp dword ptr [rcx + NODE_OFF_SYM], r13d; jne .Lfe_normal
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lfe_normal
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, r13d; je .Lfe_normal
    cmp dword ptr [rcx + NODE_OFF_SYM], eax; jne .Lfe_normal
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    mov edi, ebx; call cg_load_var_rax
    call emit_mov_rsi_rax
    lea edi, [rbx + 1]; call cg_load_var_rax
    mov edi, 0xC18948; call emit_u24
    mov edi, r13d; call cg_load_var_rax
    lea rdi, [rip + .Lfold_sum]
    mov esi, .Lfold_sum_end - .Lfold_sum
    cmp r14d, TOK_PLUS_WRAP; je 2f
    lea rdi, [rip + .Lfold_xor]
    mov esi, .Lfold_xor_end - .Lfold_xor
2:  call emit_bytes
    mov edi, r13d; call cg_store_var_rax
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret
.Lfe_normal:
    push qword ptr [rsp]
    # idx = 0
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov ebx, eax                            # hidden index var id
    # Fast reg-allocated path for 8-byte slice `for (const v of xs)` (zero rax/rsi churn!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcs_fe_slow
    cmp ecx, TY_ARRAY_BASE; jae .Lcs_fe_slow
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    cmp byte ptr [rdx + rcx], 8; jne .Lcs_fe_slow
    mov edi, ebx; call cg_get_var_loc; cmp eax, 0; jl .Lcs_fe_slow
    push rax                                # [rsp+24] idx_reg
    call cg_sym_loc; cmp eax, 0; jl .Lcs_fe_slow1
    push rax                                # [rsp+16] v_reg
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; push rdi; call cg_get_var_loc; pop rdi; cmp eax, 0; jl .Lcs_fe_slow2
    push rax                                # [rsp+8] ptr_reg
    inc edi; call cg_get_var_loc; cmp eax, 0; jl .Lcs_fe_slow3
    push rax                                # [rsp+0] len_reg
    # Emit: xor idx_reg, idx_reg -> loop: cmp idx, len; jge exit; mov v_reg, [ptr+idx*8]; body; add idx, 1; jmp loop
    mov edi, dword ptr [rsp + 24]
    xor esi, esi
    call emit_mov_reg_imm64
    inc qword ptr [rip + cg_loop_depth]
    call cg_align_loop
    mov r13, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rsp + 24]
    mov esi, dword ptr [rsp + 0]
    call emit_cmp_rr
    mov edi, 0x8D0F; call emit_u16
    mov r14, qword ptr [rip + g_code_len]
    call emit_zero32
    lea r8, [rip + .Lreg_hw]
    mov eax, dword ptr [rsp + 16]; movzx esi, byte ptr [r8 + rax] # v_hw
    mov eax, dword ptr [rsp + 8];  movzx edx, byte ptr [r8 + rax] # ptr_hw
    mov eax, dword ptr [rsp + 24]; movzx ecx, byte ptr [r8 + rax] # idx_hw
    mov edi, 0x8B
    call emit_sib8_op
    push rbx
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rbx
    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    mov edi, dword ptr [rsp + 24]
    mov esi, 1
    call emit_add_reg_imm
    mov rdi, r13
    call cg_emit_jmp_back
    add rsp, 32
    jmp .Lcs_fe_exit
.Lcs_fe_slow3: add rsp, 8
.Lcs_fe_slow2: add rsp, 8
.Lcs_fe_slow1: add rsp, 8
.Lcs_fe_slow:
    mov edi, 0xC031; call emit_u16
    mov edi, ebx
    call cg_store_var_rax
    inc qword ptr [rip + cg_loop_depth]
    mov r13, qword ptr [rip + g_code_len]   # loop start
    mov edi, ebx
    call cg_load_var_rax
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lcs_fe_vec_len
    cmp ecx, TY_ARRAY_BASE
    jb .Lcs_fe_slice_len
    mov edi, 0x3D48; call emit_u16
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    shr edi, 16
    call emit_u32                           # cmp rax, N
    jmp .Lcs_fe_jcc
.Lcs_fe_vec_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_emit_vec_ptr_rsi                # rsi = &vec (rax = idx intact)
    mov edi, 0x8463B48; call emit_u32  # cmp rax, [rsi + 8]
    jmp .Lcs_fe_jcc
.Lcs_fe_slice_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcs_fe_len_stack
    mov edi, 0x3B
    mov esi, eax
    xor edx, edx
    call emit_rex_op_rm                     # cmp rax, len_reg
    jmp .Lcs_fe_jcc
.Lcs_fe_len_stack:
    push rax
    mov edi, 0x853B48; call emit_u24
    pop rdi
    call emit_u32                           # cmp rax, [rbp + len]
.Lcs_fe_jcc:
    mov edi, 0x8D0F; call emit_u16
    mov r14, qword ptr [rip + g_code_len]   # exit jump patch offset
    call emit_zero32
    # element = xs[idx] (rax still holds idx; in range by construction)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    xor edx, edx
    call cg_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    cmp dil, TY_VEC_AGG
    jne 1f
    shr edi, 16
    jmp 2f
1:  and edi, 15
2:  push rdi
    call ty_agg_size
    test eax, eax
    jnz .Lcs_fe_agg
    pop rdi
    cmp edi, TY_ENUM_BASE
    jb 3f
    mov edi, TY_I64
3:  call cg_emit_load_rsi
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_store_var_rax
    jmp .Lcs_fe_body
.Lcs_fe_agg:
    call cg_sym_loc
    mov esi, eax
    mov edi, 7                              # rdi = lea [rbp + loc]
    call cg_emit_lea_rbp
    pop rdi
    call ty_elem_stride
    mov edi, eax
    call cg_emit_rep_movsb
.Lcs_fe_body:

    push rbx
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_emit_block
    pop rdi
    call cg_fact_undo
    pop rbx

    mov rdi, qword ptr [rip + g_code_len]
    mov rsi, qword ptr [rip + cg_cnt_offs]
    mov rdx, qword ptr [rip + cg_cnt_depths]
    lea rcx, [rip + cg_cnt_cnt]
    call cg_patch_loop_jumps
    # idx += 1
    mov edi, ebx
    call cg_load_var_rax
    mov edi, 0x1C08348; call emit_u32
    mov edi, ebx
    call cg_store_var_rax
    mov rdi, r13
    call cg_emit_jmp_back
.Lcs_fe_exit:
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r14 + 4]
    mov r8, rax
    sub r8, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r14], r8d
    mov rdi, rax
    mov rsi, qword ptr [rip + cg_brk_offs]
    mov rdx, qword ptr [rip + cg_brk_depths]
    lea rcx, [rip + cg_brk_cnt]
    call cg_patch_loop_jumps
    dec qword ptr [rip + cg_loop_depth]
    pop rsi
    pop rsi
    mov rdi, r12
    call cg_loop_leave
    jmp .Lcs_ret

.Lcs_jumps_full:
    call backend_too_many_jumps
.Lcs_break:
    mov rdx, qword ptr [rip + cg_loop_depth]
    mov r9, qword ptr [rip + cg_sw_depth]
    test r9, r9; jz 1f
    cmp r9, 64; jae 1f
    lea r10, [rip + cg_sw_lstack]
    cmp rdx, qword ptr [r10 + r9 * 8]; jne 1f
    mov edx, r9d; or edx, 0x40000000
    jmp 2f
1:  push rdx
    mov rsi, rdx
    mov edi, DEFER_EXIT_LOOP
    call cg_emit_deferred
    pop rdx
2:  push rdx
    call emit_jmp_op
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    pop rdx
    mov rax, qword ptr [rip + cg_brk_cnt]
    cmp rax, JUMPS_MAX; jae .Lcs_jumps_full
    mov rcx, qword ptr [rip + cg_brk_offs];   mov dword ptr [rcx + rax * 4], ebx
    mov rcx, qword ptr [rip + cg_brk_depths]
    mov dword ptr [rcx + rax * 4], edx
    inc rax; mov qword ptr [rip + cg_brk_cnt], rax
    jmp .Lcs_ret

.Lcs_continue:
    mov rsi, qword ptr [rip + cg_loop_depth]
    mov edi, DEFER_EXIT_LOOP
    call cg_emit_deferred
    # Duplicate the normal increment and test once near the top of a
    # range. This avoids a forward jump on each pass through a common
    # early continue. Only exhaustion jumps forward to the shared exit.
    mov rbx, qword ptr [rip + cg_range_head]
    test rbx, rbx; jz 1f
    mov rax, qword ptr [rip + cg_loop_depth]
    cmp qword ptr [rbx + 8], rax; jne 1f
    cmp qword ptr [rbx], 0; jne 1f
    mov rax, qword ptr [rip + g_code_len]
    sub rax, qword ptr [rbx + 16]
    cmp rax, 96; ja 1f                      # leave room for a short backedge
    mov r12, qword ptr [rbx + 24]
    mov r13, qword ptr [rbx + 16]
    call .Lfr_step
    call emit_jmp_op
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbx], rax
    call emit_zero32
    jmp .Lcs_ret
1:  call emit_jmp_op
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov rax, qword ptr [rip + cg_cnt_cnt]
    cmp rax, JUMPS_MAX; jae .Lcs_jumps_full
    mov rcx, qword ptr [rip + cg_cnt_offs];   mov dword ptr [rcx + rax * 4], ebx
    mov rcx, qword ptr [rip + cg_cnt_depths]; mov rdx, qword ptr [rip + cg_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
    inc rax; mov qword ptr [rip + cg_cnt_cnt], rax
    jmp .Lcs_ret

.Lcs_expr:
    cmp qword ptr [rip + cg_tail_void_cnt], 0
    je 1f
    cmp qword ptr [rip + backend_defer_frame], 0
    jne 1f
    cmp qword ptr [rip + cg_try_frame], 0
    jne 1f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 1f
    mov rax, r12
    sub rax, qword ptr [rip + g_nodes]
    shr rax, NODE_SHIFT
    lea rcx, [rip + cg_tail_void_set]
    mov rdx, qword ptr [rip + cg_tail_void_cnt]
    xor esi, esi
2:  cmp rsi, rdx; jae 1f
    cmp dword ptr [rcx + rsi * 4], eax
    je 3f
    inc rsi
    jmp 2b
3:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_void_tail_call
    test eax, eax
    jnz .Lcs_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rip + cg_unused_call], rax
    call cg_emit_expr

.Lcs_ret:
    add rsp, 16
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# cg_fp_tree(rdi=node ptr, esi=xmm index, edx=0 validate / 1 emit) -> eax=success.
# Keep arithmetic subtrees in volatile XMM0..5. Validate before emitting so calls,
# checks, casts, and deep trees can use normal left-to-right code generation.
cg_fp_tree:
    cmp esi, 6
    jae .Lfpt_reject
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    mov r15d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r15d, TY_F64
    je .Lfpt_node
    cmp r15d, TY_F32
    jne .Lfpt_no
.Lfpt_node:
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    je .Lfpt_var
    cmp eax, NODE_FLOAT
    je .Lfpt_leaf
    cmp eax, NODE_FIELD
    je .Lfpt_field
    cmp eax, NODE_BINARY
    jne .Lfpt_no
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    mov ebx, 0x58                           # add
    cmp eax, TOK_PLUS
    je .Lfpt_op
    mov ebx, 0x5C                           # sub
    cmp eax, TOK_MINUS
    je .Lfpt_op
    mov ebx, 0x59                           # mul
    cmp eax, TOK_STAR
    je .Lfpt_op
    mov ebx, 0x5E                           # div
    cmp eax, TOK_SLASH
    jne .Lfpt_no
.Lfpt_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_TYPE], r15d
    jne .Lfpt_no
    call cg_fp_tree
    test eax, eax
    jz .Lfpt_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_TYPE], r15d
    jne .Lfpt_no
    lea esi, [r13 + 1]
    mov edx, r14d
    call cg_fp_tree
    test eax, eax
    jz .Lfpt_no
    test r14d, r14d
    jz .Lfpt_yes
    mov edi, 0xF2
    cmp r15d, TY_F64
    je 1f
    inc edi
1:  call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, ebx; call emit_u8
    imul edi, r13d, 9
    add edi, 0xC1                           # xmmN, xmmN+1
    call emit_u8
    jmp .Lfpt_yes

.Lfpt_field:
    mov rbx, r12
1:  mov rbx, qword ptr [rbx + NODE_OFF_A]
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FIELD
    je 1b
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IDENT
    jne .Lfpt_no
.Lfpt_leaf:
    test r14d, r14d
    jz .Lfpt_yes
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call cg_emit_expr
    xor ebx, ebx                            # rax
    jmp .Lfpt_transfer
.Lfpt_var:
    test r14d, r14d
    jz .Lfpt_yes
    call cg_sym_loc
    test eax, eax
    js .Lfpt_leaf
    lea rcx, [rip + .Lreg_hw]
    movzx ebx, byte ptr [rcx + rax]
.Lfpt_transfer:
    mov edi, 0x66; call emit_u8
    mov edi, ebx
    shr edi, 3
    cmp r15d, TY_F32
    je 1f
    or edi, 8
1:  test edi, edi
    jz 2f
    or edi, 0x40
    call emit_u8
2:  mov edi, 0x6E0F; call emit_u16
    and ebx, 7
    lea edi, [rbx + r13 * 8 + 0xC0]         # movd/movq xmmN, reg
    call emit_u8
.Lfpt_yes:
    mov eax, 1
    jmp .Lfpt_done
.Lfpt_no:
    xor eax, eax
.Lfpt_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lfpt_reject:
    xor eax, eax
    ret

# Optimizing Expression Emitter (Result in RAX)
