# compiler/backend/arm32/modules/driver_fn_stmt.inc — arm32_codegen driver, fn & statements
# ==============================================================================
# Entry Point: arm32_codegen() -> 0 ok, -1 err
# ==============================================================================
.global arm32_codegen
arm32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    call a32_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + a32_loop_depth], 0
    mov qword ptr [rip + a32_sw_depth], 0
    mov qword ptr [rip + a32_brk_cnt], 0
    mov qword ptr [rip + a32_cnt_cnt], 0
    mov qword ptr [rip + a32_trap_cnt], 0

    mov qword ptr [rip + a32_bool_offset], -1
    call cg_detect_prog_mt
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
    WORD_PAIR 0xE59D1000, 0xE28D2004  # ldr r1, [sp] ; add r2, sp, #4
    WORD_PAIR 0xE5801000, 0xE5802004  # str r1, [r0] ; str r2, [r0, #4]

.La32_start_call:
    # bl main; mov r0, #0; mov r7, #248 (SYS_exit_group); svc #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB000000; call a32_emit32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    WORD_PAIR 0xE3A00000, 0xE3A070F8  # mov r0, #0 ; mov r7, #248
    mov edi, 0xEF000000; call a32_emit32  # svc #0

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

# Clear owned builders at entry, then release their mappings on every
# return path, including '?'. By-reference parameters belong to the caller.
a32_emit_builders:
    cmp qword ptr [rip + a32_has_sb], 0; je 5f
    push rbx; push r12; push r13
    mov r13d, edi
    mov rax, qword ptr [rip + a32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    movzx r12d, word ptr [rax + FN_OFF_NVARS]
    xor ebx, ebx
    mov edi, 0xE92D0003; call a32_emit32            # push {r0, r1}
1:  cmp ebx, r12d; jae 4f
    mov edi, ebx; call a32_var_type
    cmp eax, TY_SB; jne 3f
    mov edi, ebx; xor esi, esi; call a32_lea_var
    test r13d, r13d; jnz 2f
    WORD_PAIR 0xE3A01000, 0xE5801000  # mov r1, #0 ; str r1, [r0]
    WORD_PAIR 0xE5801008, 0xE5801010  # str r1, [r0, #8] ; str r1, [r0, #16]
    jmp 3f
2:  mov edi, HELPER_VEC_FREE; call a32_emit_bl_helper
3:  inc ebx; jmp 1b
4:  mov edi, 0xE8BD0003; call a32_emit32            # pop {r0, r1}
    pop r13; pop r12; pop rbx
5:  ret

a32_emit_epilogue:
    mov edi, 1; call a32_emit_builders
    # A return bypasses normal loop cleanup. The escape analysis only
    # places marks where a returned value cannot reference a temporary.
    cmp qword ptr [rip + a32_mark_bytes], 0; je 1f
    mov esi, dword ptr [rip + a32_frame_sz]; add esi, 16
    mov edi, 12; call a32_mov_imm32
    mov edi, 0xE04BD00C; call a32_emit32            # sub sp, fp, r12 (outermost mark)
    mov edi, HELPER_STR_SCOPE; call a32_emit_bl_helper
1:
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

    mov qword ptr [rip + a32_has_sb], 0
    # Lay out locals below fp
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + a32_cur_vmeta]
.La32f_layout:
    cmp r8d, r13d; jae .La32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    cmp eax, TY_SB; jne 9f
    mov qword ptr [rip + a32_has_sb], 1
9:  movzx edx, al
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
    cmp edx, TY_I64; je 10f
    cmp edx, TY_U64; jne 11f
10: add r9d, 8
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .La32f_lnext
11: add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.La32f_lnext:
    inc r8d; jmp .La32f_layout

.La32f_ldone:
    add r9d, 7; and r9d, -8
    mov qword ptr [rip + a32_frame_sz], r9

    # Prologue: push {fp, lr}; mov fp, sp; sub sp, sp, frame
    WORD_PAIR 0xE92D4800, 0xE1A0B00D  # mov fp, sp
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
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jz 2f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0xE59B0000; or edi, r15d; call a32_emit32 # ldr r0, [fp, #(8+slot*4)]
    add r15d, 4
    mov edi, 0xE59B1000; or edi, r15d; call a32_emit32 # ldr r1, [fp, #(12+slot*4)]
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call a32_store_var64
    add ebx, 2; jmp 1f
2:  lea r15d, [ebx * 4 + 8]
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
    xor edi, edi; call a32_emit_builders
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call a32_emit_block
    WORD_PAIR 0xE3A00000, 0xE3A01000  # mov r0, #0 ; mov r1, #0
    call a32_emit_epilogue
    call a32_flush_traps

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# A non-escaping loop saves its arena state on the guest stack. A catch
# outside the loop could skip cleanup, so omit marks inside a try body.
a32_mark_strings:
    xor eax, eax
    cmp qword ptr [rip + a32_catch_off], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + a32_cur_fn_idx]
    mov rdx, qword ptr [rip + a32_cur_vmeta]
    call cg_check_str_loop
    cmp eax, 1; jne 1f                    # only plain rewind (no HELPER_STR_EVAC here)
    mov edi, 3; mov esi, PATCH_BSS; xor edx, edx; call a32_mov_abs
    WORD_PAIR 0xE8930007, 0xE92D000F  # ldm r3, {r0, r1, r2} ; push {r0, r1, r2, r3}
    add qword ptr [rip + a32_mark_bytes], 16
    mov eax, 1
    ret
1:  xor eax, eax
    ret

a32_end_strings:
    test edi, edi; jz 1f
    mov edi, HELPER_STR_SCOPE; call a32_emit_bl_helper
    mov edi, 0xE28DD010; call a32_emit32            # add sp, sp, #16
    sub qword ptr [rip + a32_mark_bytes], 16
1:  ret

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

    SWITCH_SMALL eax
    CASE eax, NODE_LET, .La32s_let
    CASE eax, NODE_ASSIGN, .La32s_assign
    CASE eax, NODE_INDEX_ASSIGN, .La32s_idx_assign
    CASE eax, NODE_FIELD_ASSIGN, .La32s_field_assign
    CASE eax, NODE_IF, .La32s_if
    CASE eax, NODE_WHILE, .La32s_while
    CASE eax, NODE_FOR, .La32s_for
    CASE eax, NODE_FOR_RANGE, .La32s_for_range
    CASE eax, NODE_FOR_EACH, .La32s_for_each
    CASE eax, NODE_SWITCH, .La32s_switch
    CASE eax, NODE_TRY, .La32s_try
    CASE eax, NODE_BREAK, .La32s_break
    CASE eax, NODE_CONTINUE, .La32s_continue
    CASE eax, NODE_RETURN, .La32s_return
    CASE eax, NODE_EXPR_STMT, .La32s_expr
    CASE eax, NODE_BLOCK, .La32s_block
    SWITCH_END
    jmp .La32s_ret

.La32s_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .La32s_let_sc
    cmp ecx, TY_SLICE_BASE; jb .La32s_let_agg
    cmp ecx, TY_ARRAY_BASE; jb .La32s_let_sc
    cmp ecx, TY_ARRAY_BASE + 16; jb .La32s_let_agg
    mov edi, r14d; call ty_agg_size
    test eax, eax; jz .La32s_let_sc
.La32s_let_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call a32_emit_init_agg; jmp .La32s_ret
.La32s_let_sc:
    call a32_expr_a
    mov edi, ebx; mov esi, r14d; call a32_store_var_typed; jmp .La32s_ret

.La32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .La32s_as_sc
    cmp ecx, TY_SLICE_BASE; jb .La32s_as_agg
    cmp ecx, TY_ARRAY_BASE; jb .La32s_as_sc
    cmp ecx, TY_ARRAY_BASE + 16; jb .La32s_as_agg
    mov edi, r14d; and edi, ~VMETA_BYREF; call ty_agg_size
    test eax, eax; jz .La32s_as_sc
.La32s_as_agg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call a32_emit_init_agg; jmp .La32s_ret
.La32s_as_sc:
    call a32_expr_a
    mov edi, ebx; mov esi, r14d; call a32_store_var_typed; jmp .La32s_ret

.La32s_idx_assign:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call a32_is_64; mov ecx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a32_emit_elem_addr
    mov edi, 2; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 2; call a32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    call a32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jnz 10f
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
    jmp 1f
10: mov edi, 0xE92D0007; call a32_emit32            # push {r0, r1, r2} (rhs, ptr)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2 # lhs -> r1:r0
    mov edi, 0xE8BD000C; call a32_emit32            # pop {r2, r3} (rhs -> r3:r2; ptr stays on stack)
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a32_emit_binop64
    mov edi, 2; call a32_pop                        # r2 = ptr
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_store_r2
    jmp .La32s_ret

.La32s_field_assign:
    call a32_expr_a
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    test ecx, ecx; jz 1f
    mov edi, 1; mov esi, ecx; call a32_mov_imm32
    mov edi, 0xE0800001; call a32_emit32
1:  xor edi, edi; call a32_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov edi, 2; call a32_pop
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    call a32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_is_64
    test eax, eax; jnz 10f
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
    jmp 2f
10: mov edi, 0xE92D0007; call a32_emit32            # push {r0, r1, r2}
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call a32_load_r2
    mov edi, 0xE8BD000C; call a32_emit32            # pop {r2, r3}
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call a32_emit_binop64
    mov edi, 2; call a32_pop
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 3f; mov edi, TY_I32
3:  call a32_store_r2; jmp .La32s_ret

.La32s_if:
    call a32_expr_a
    mov edi, 0xE3500000; call a32_word_b_eq            # cmp r0, #0
    mov r13, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_block
    cmp qword ptr [r12 + NODE_OFF_C], -1; je 1f
    call a32_b_al; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_stmt
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32s_ret
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32s_ret

.La32s_while:
    call a32_mark_strings; push rax
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call a32_expr_a
    mov edi, 0xE3500000; call a32_word_b_eq
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call a32_emit_bl_helper
9:
    call a32_b_al
    call a32_patch_b_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    pop rdi; call a32_end_strings
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_stmt
    call a32_mark_strings; push rax
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call a32_emit_expr
    mov edi, 0xE3500000; call a32_word_b_eq
    mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call a32_emit_bl_helper
9:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_stmt
    call a32_b_al
    call a32_patch_b_r13
    mov r15, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, r15d; call a32_patch_b
2:  mov rdi, r15; call a32_patch_breaks
    pop rdi; call a32_end_strings
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_for_range:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a32_var_type; mov ebx, eax
    call a32_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, ebx; call a32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, ebx; call a32_store_var_typed
    call a32_mark_strings; push rax
    inc qword ptr [rip + a32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, ebx; call a32_is_64; test eax, eax; jnz .La32fr_cmp64
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 1; call a32_load_var
    mov edi, 0xE1500001; call a32_emit32            # cmp r0, r1
    mov edi, ebx; call a32_is_unsigned; test eax, eax; jnz 10f
    mov edi, CC_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, CC_GT; jmp 1f
10: mov edi, CC_CS
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, CC_HI
1:  call a32_emit_b_ph; mov r14, rax
    jmp .La32fr_body
.La32fr_cmp64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call a32_load_var64
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; mov esi, 2; mov edx, 3; call a32_load_var64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 11f
    # Exclusive .. : break if i >= end (r1:r0 - r3:r2 -> GE / CS)
    WORD_PAIR 0xE050C002, 0xE0D1C003  # subs r12, r0, r2 ; sbcs r12, r1, r3
    mov edi, CC_GE
    cmp ebx, TY_U64; jne 12f
    mov edi, CC_CS; jmp 12f
11: # Inclusive ..= : break if i > end <==> end < i (r3:r2 - r1:r0 -> LT / CC)
    WORD_PAIR 0xE052C000, 0xE0D3C001  # subs r12, r2, r0 ; sbcs r12, r3, r1
    mov edi, CC_LT
    cmp ebx, TY_U64; jne 12f
    mov edi, CC_CC
12: call a32_emit_b_ph; mov r14, rax
.La32fr_body:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call a32_emit_bl_helper
9:
    mov edi, ebx; call a32_is_64; test eax, eax; jnz 13f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov edi, 0xE2800001; call a32_emit32            # add r0, r0, #1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
    jmp 14f
13: mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call a32_load_var64
    WORD_PAIR 0xE2900001, 0xE2A11000  # adds r0, r0, #1 ; adc r1, r1, #0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call a32_store_var64
14: call a32_b_al
    call a32_patch_b_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    pop rdi; call a32_end_strings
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
2:  mov edi, 0xE1500001; call a32_word_b_hs
    mov r14, rax
    mov edi, ebx; mov esi, r15d; xor edx, edx; xor ecx, ecx; call a32_emit_elem_addr
    mov edi, r15d; and edi, 15; call a32_load_r2
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r15d; and esi, 15; call a32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call a32_patch_continues
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax; mov edi, eax; xor esi, esi; call a32_load_var
    mov edi, 0xE2800001; call a32_emit32
    pop rdi; xor esi, esi; call a32_store_var
    call a32_b_al
    call a32_patch_b_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call a32_patch_b
    mov rdi, r15; call a32_patch_breaks
    dec qword ptr [rip + a32_loop_depth]
    jmp .La32s_ret

.La32s_try:
    # Emit catch first so all '?' branches have a known destination. Restore
    # sp at handler entry in case a partial expression pushed temporaries.
    call a32_b_al; mov r13, rax
    mov r14, qword ptr [rip + g_code_len]
    mov esi, dword ptr [rip + a32_frame_sz]
    add esi, dword ptr [rip + a32_mark_bytes]
    mov edi, 12; call a32_mov_imm32
    mov edi, 0xE04BD00C; call a32_emit32            # sub sp, fp, r12
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, 8; call a32_bind_payload
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a32_emit_block
    call a32_b_al; mov r15, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    push qword ptr [rip + a32_catch_off]
    mov qword ptr [rip + a32_catch_off], r14
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_block
    pop qword ptr [rip + a32_catch_off]
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    jmp .La32s_ret

.La32s_switch:
    # Evaluate once, keeping the scalar or aggregate pointer in sema's slot.
    call a32_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    mov r13d, eax
    test r13d, r13d; jnz 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call a32_store_var_typed; jmp 11f
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_store_var
11: mov rax, qword ptr [rip + a32_sw_depth]
    inc rax
    mov qword ptr [rip + a32_sw_depth], rax
    cmp rax, 64; jae 110f
    lea rcx, [rip + a32_sw_lstack]
    mov edx, dword ptr [rip + a32_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
110: xor ebx, ebx
    mov r14, qword ptr [r12 + NODE_OFF_B]
.La32sw_case:
    cmp r14, -1; je .La32sw_default
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    test r13d, r13d; jnz 12f
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call a32_is_64
    test eax, eax; jnz .La32sw_cmp64
12: mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    test r13d, r13d; jz 1f
    mov edi, 0xE5900000; call a32_emit32            # ldr r0, [r0] (tag)
1:  mov esi, dword ptr [r14 + NODE_OFF_EXTRA]
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_CASE_ENUM; jnz 2f
    mov rax, qword ptr [r14 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_A]
2:  mov edi, 1; call a32_mov_imm32
    mov edi, 0xE1500001; call a32_word_b_ne            # cmp r0, r1
    push rax
    jmp .La32sw_after_cmp
.La32sw_cmp64:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; mov edx, 1; call a32_load_var64
    mov rax, qword ptr [r14 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rax + NODE_OFF_A]
    mov edi, 2; mov esi, 3; call a32_mov_imm64_regs
    WORD_PAIR 0xE1500002, 0x01510003  # cmp r0, r2 ; cmpeq r1, r3
    call a32_b_ne; push rax
.La32sw_after_cmp:
    test r13d, r13d; jz .La32sw_body

    # Result and tagged enum payloads begin at byte 8.
    mov r15, qword ptr [r14 + NODE_OFF_B]
    push rbx; mov ebx, 8
.La32sw_bind:
    cmp r15, -1; je .La32sw_bound
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a32_load_var
    mov edi, dword ptr [r15 + NODE_OFF_SYM]; mov esi, ebx; call a32_bind_payload
    add ebx, 8
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .La32sw_bind
.La32sw_bound:
    pop rbx
.La32sw_body:
    mov rdi, qword ptr [r14 + NODE_OFF_C]; call a32_emit_block
    call a32_b_al; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    push r15; inc ebx
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .La32sw_case
.La32sw_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a32_emit_block
1:  test ebx, ebx; jz 2f
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a32_patch_b
    dec ebx; jmp 1b
2:  mov rdi, qword ptr [rip + g_code_len]
    mov esi, dword ptr [rip + a32_sw_depth]
    or esi, 0x40000000
    call a32_patch_breaks_tag
    dec qword ptr [rip + a32_sw_depth]
    jmp .La32s_ret

.La32s_break:
    call a32_b_al
    mov rcx, qword ptr [rip + a32_brk_cnt]
    cmp rcx, A32_MAX_JUMPS; jae .La32s_too_many_jumps
    mov rdx, qword ptr [rip + a32_brk_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov eax, dword ptr [rip + a32_loop_depth]
    mov r8, qword ptr [rip + a32_sw_depth]
    test r8, r8; jz 1f
    cmp r8, 64; jae 1f
    lea r9, [rip + a32_sw_lstack]
    cmp dword ptr [r9 + r8 * 4], eax; jne 1f
    mov eax, r8d; or eax, 0x40000000
1:  mov rdx, qword ptr [rip + a32_brk_depths]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a32_brk_cnt]; jmp .La32s_ret

.La32s_continue:
    call a32_b_al
    mov rcx, qword ptr [rip + a32_cnt_cnt]
    cmp rcx, A32_MAX_JUMPS; jae .La32s_too_many_jumps
    mov rdx, qword ptr [rip + a32_cnt_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + a32_cnt_depths]; mov eax, dword ptr [rip + a32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a32_cnt_cnt]; jmp .La32s_ret

.La32s_too_many_jumps:
    call backend_too_many_jumps

.La32s_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 2f
    mov rax, qword ptr [rip + a32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_SB; jne 4f
    mov rdi, r12; call backend_unsupported_expr; jmp .La32s_ret
4:  test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz 1f
    call a32_emit_expr; jmp 3f
1:  push rax; call a32_emit_expr
    mov edi, 0xE1A01000; call a32_emit32            # r1 = src
    xor edi, edi; mov esi, 2; call a32_load_var     # r2 = sret_ptr
    pop rcx
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]; call ty_agg_size
    mov edi, eax; call a32_emit_memcpy
    xor edi, edi; xor esi, esi; call a32_load_var; jmp 3f
2:
    WORD_PAIR 0xE3A00000, 0xE3A01000
3:  call a32_emit_epilogue; jmp .La32s_ret

.La32s_expr:
    call a32_expr_a; jmp .La32s_ret
.La32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a32_emit_stmts
.La32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# Bind [r0 + esi] to local edi, including aggregate and 64-bit Result payloads.
a32_bind_payload:
    cmp edi, -1; je 2f
    push rbx; push r12; push r13
    mov ebx, edi; mov r12d, esi
    call a32_var_type; mov r13d, eax
    mov edi, r13d; call ty_agg_size
    test eax, eax; jnz 1f
    mov edi, r13d; call a32_is_64
    test eax, eax; jnz 3f
    mov edi, 0xE5900000; or edi, r12d; call a32_emit32   # ldr r0, [r0, #off]
    mov edi, ebx; xor esi, esi; call a32_store_var
    pop r13; pop r12; pop rbx; ret
3:  mov edi, 0xE5902000; or edi, r12d; call a32_emit32   # ldr r2, [r0, #off]
    lea eax, [r12d + 4]
    mov edi, 0xE5901000; or edi, eax; call a32_emit32    # ldr r1, [r0, #(off+4)]
    mov edi, 0xE1A00002; call a32_emit32                 # mov r0, r2
    mov edi, ebx; xor esi, esi; mov edx, 1; call a32_store_var64
    pop r13; pop r12; pop rbx; ret
1:  push rax
    mov edi, 0xE2801000; or edi, r12d; call a32_emit32   # add r1, r0, #off
    mov edi, ebx; mov esi, 2; call a32_lea_var
    pop rdi; call a32_emit_memcpy
    pop r13; pop r12; pop rbx
2:  ret

a32_patch_breaks:
    mov esi, dword ptr [rip + a32_loop_depth]
a32_patch_breaks_tag:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13d, esi
    mov rbx, qword ptr [rip + a32_brk_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + a32_brk_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + a32_brk_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call a32_patch_b
    mov qword ptr [rip + a32_brk_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

a32_patch_continues:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + a32_loop_depth]
    mov rbx, qword ptr [rip + a32_cnt_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + a32_cnt_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + a32_cnt_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call a32_patch_b
    mov qword ptr [rip + a32_cnt_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

