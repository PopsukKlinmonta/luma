# compiler/backend/riscv/rv32_modules/driver_fn.inc — riscv32_codegen driver & function emitter
# --- Top-Level RISC-V 32 Codegen Entrypoint ---
.global riscv32_codegen
riscv32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    call r32_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + r32_loop_depth], 0
    mov qword ptr [rip + r32_sw_depth], 0
    call cg_detect_prog_mt
    call r32_check_builder_escapes
    mov qword ptr [rip + r32_scope_active], 0
    mov qword ptr [rip + r32_try_frame], 0
    mov qword ptr [rip + r32_brk_cnt], 0
    mov qword ptr [rip + r32_cnt_cnt], 0
    mov qword ptr [rip + r32_trap_cnt], 0

    mov rax, qword ptr [rip + g_test_fn_idx]
    cmp rax, -1; jne .Lr32_has_main
    lea rdi, [rip + .Lr32_main]; mov esi, 4; call sema_find_fn
    cmp rax, -1; jne .Lr32_has_main
    mov edi, TEXT_ERR_NO_MAIN; call text_err
    inc qword ptr [rip + g_err_count]
    mov rax, -1; jmp .Lr32_ret

.Lr32_has_main:
    mov rbx, rax
    cmp qword ptr [rip + g_os_used], 0
    je .Lr32_start_call
    cmp qword ptr [rip + g_bss_size], 0x60040; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60040
1:  mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call r32_emit_adr
    WORDS
    RV_I 0x03, 2, R32_T1, R32_SP, 0 # lw argc
    RV_I 0x13, 0, R32_T2, R32_SP, 4 # argv=sp+4
    RV_S 0x23, 2, R32_T0, R32_T1, 0
    RV_S 0x23, 2, R32_T0, R32_T2, 4
    WORDS_END
.Lr32_start_call:
    # _start: call main; li a0, 0; li a7, 94; ecall
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x00000F97; call r32_emit32
    mov edi, 0x000F80E7; call r32_emit32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    WORDS
    RV_I 0x13, 0, R32_A0, 0, 0
    RV_I 0x13, 0, R32_A7, 0, 94
    .long 0x00000073
    WORDS_END

    xor r12d, r12d
.Lr32_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]; jae .Lr32_helpers
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz 1f
    mov rdi, r12; call r32_emit_fn
1:  inc r12; jmp .Lr32_fn_loop

.Lr32_helpers:
    call r32_emit_runtime_helpers

    # Resolve all patches (ELF32 headers: 84 bytes for 1 Phdr, 116 bytes for 2 Phdrs)
    mov r15d, 84
    cmp qword ptr [rip + g_bss_size], 0; je 1f
    mov r15d, 116
1:  mov r14, qword ptr [rip + g_code_len]
    mov r8, r14; add r8, qword ptr [rip + g_rodata_len]; add r8, r15
    add r8, 0xFFF; and r8, -0x1000; sub r8, r15
    push r8

    xor r12d, r12d
.Lr32_ploop:
    cmp r12, qword ptr [rip + g_patch_count]; jae .Lr32_pdone
    mov r13, r12; shl r13, PATCH_SHIFT; add r13, qword ptr [rip + g_patches]
    mov eax, dword ptr [r13 + PATCH_OFF_KIND]
    mov ecx, dword ptr [r13 + PATCH_OFF_CODE]
    mov edx, dword ptr [r13 + PATCH_OFF_TARGET]

    cmp eax, PATCH_CALL_FN; je .Lr32p_fn
    cmp eax, PATCH_HELPER;  je .Lr32p_helper
    cmp eax, PATCH_RODATA;  je .Lr32p_rodata
    cmp eax, PATCH_BSS;     je .Lr32p_bss
    jmp .Lr32p_next

.Lr32p_fn:
    mov rax, rdx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, dword ptr [rax + FN_OFF_CODE_OFF]
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]; and eax, 0x7F
    cmp eax, 0x17; je .Lr32p_auipc
    mov edi, ecx; call r32_patch_j; jmp .Lr32p_next
.Lr32p_helper:
    lea rax, [rip + g_helper_offs]; mov rsi, qword ptr [rax + rdx * 8]
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]; and eax, 0x7F
    cmp eax, 0x17; je .Lr32p_auipc
    mov edi, ecx; call r32_patch_j; jmp .Lr32p_next
.Lr32p_rodata:
    lea rsi, [r14 + rdx]; jmp .Lr32p_auipc
.Lr32p_bss:
    mov rsi, qword ptr [rsp]; add rsi, rdx
.Lr32p_auipc:
    sub rsi, rcx
    lea eax, [esi + 0x800]; and eax, 0xFFFFF000
    and esi, 0xFFF; shl esi, 20
    mov r8, qword ptr [rip + g_code_buf]
    or dword ptr [r8 + rcx], eax
    or dword ptr [r8 + rcx + 4], esi
.Lr32p_next:
    inc r12; jmp .Lr32_ploop

.Lr32_pdone:
    pop r8
    xor eax, eax
    cmp qword ptr [rip + g_err_count], 0; je .Lr32_ret
    mov rax, -1
.Lr32_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# The shared loop analysis tracks escaped strings. Collection backing also
# uses the arena here, so skip rewinds if the program moves an owning handle
# through assignment or returns one from a function.
r32_check_builder_escapes:
    mov qword ptr [rip + r32_scope_safe], 0
    mov rsi, qword ptr [rip + g_nodes]
    mov rdx, rsi
    mov rcx, qword ptr [rip + g_node_count]
1:  test rcx, rcx; jz 4f
    mov eax, dword ptr [rdx + NODE_OFF_KIND]
    cmp eax, NODE_ASSIGN; je 2f
    cmp eax, NODE_RETURN; jne 3f
2:  mov rax, qword ptr [rdx + NODE_OFF_A]
    cmp rax, -1; je 3f
    shl rax, NODE_SHIFT
    movzx eax, byte ptr [rsi + rax + NODE_OFF_TYPE]
    cmp eax, TY_SB; je 5f
3:  add rdx, NODE_SIZE; dec rcx; jmp 1b
4:  mov qword ptr [rip + r32_scope_safe], 1
5:  ret

r32_mark_loop:
    xor eax, eax
    cmp qword ptr [rip + r32_scope_safe], 0; je 1f
    cmp qword ptr [rip + r32_scope_active], 0; jne 1f
    cmp qword ptr [rip + r32_try_frame], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + r32_cur_fn_idx]
    mov rdx, qword ptr [rip + r32_cur_vmeta]
    call cg_check_str_loop
    cmp eax, 1; jne 1f                    # only plain rewind (no HELPER_STR_EVAC here)
    mov edi, R32_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call r32_emit_adr
    WORDS
    RV32_ADDI R32_SP, R32_SP, -32
    RV32_LW R32_T1, R32_T0, 0
    RV32_SW R32_T1, R32_SP, 0
    RV32_LW R32_T1, R32_T0, 8
    RV32_SW R32_T1, R32_SP, 8
    RV32_LW R32_T1, R32_T0, 16
    RV32_SW R32_T1, R32_SP, 16
    RV32_LW R32_T1, R32_T0, 24
    RV32_SW R32_T1, R32_SP, 24
    RV32_SW R32_SP, R32_T0, 24
    WORDS_END
    mov qword ptr [rip + r32_scope_active], 1
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# --- Function Emitter ---
r32_emit_epilogue:
    cmp qword ptr [rip + r32_scope_active], 0; je 1f
    call r32_emit_frame_sp
    mov edi, HELPER_STR_SCOPE; call r32_emit_call_helper
1:
    WORDS
    RV_I 0x13, 0, R32_SP, R32_S0, 0
    RV_I 0x03, 2, R32_RA, R32_SP, 12
    RV_I 0x03, 2, R32_S0, R32_SP, 8
    RV_I 0x13, 0, R32_SP, R32_SP, 16
    WORDS_END
    mov edi, 0x00008067; jmp r32_emit32

# Set sp to the bottom of the current frame, discarding any expression
# temporaries left on the stack when a '?' branches to its catch block.
r32_emit_frame_sp:
    mov r8d, dword ptr [rip + r32_frame_sz]
    cmp qword ptr [rip + r32_scope_active], 0; je 2f
    add r8d, 32
2:
    cmp r8d, 2048; ja 1f
    neg r8d
    mov edi, 0x13; xor esi, esi; mov edx, R32_SP; mov ecx, R32_S0; jmp r32_i
1:  mov edi, R32_T6; mov esi, r8d; call r32_li
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, R32_SP; mov r8d, R32_S0; mov r9d, R32_T6; jmp r32_r

# r32_load_param_slot(edi=slot_idx, esi=dst_reg): loads incoming arg slot (0..7 from a0..a7, >=8 from stack)
r32_load_param_slot:
    cmp edi, 8; jae 1f
    lea ecx, [edi + R32_A0]
    cmp ecx, esi; je 2f
    mov edx, esi; mov edi, 0x13; xor esi, esi; xor r8d, r8d; jmp r32_i
1:  sub edi, 8
    lea r8d, [edi * 4 + 16]
    mov edx, esi; mov edi, 0x03; mov esi, 2; mov ecx, R32_S0; jmp r32_i
2:  ret

r32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + r32_cur_fn_idx], rdi
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + r32_cur_vmeta], rdx

    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]; call r32_set_loc_tok
    mov eax, dword ptr [rip + r32_trap_loc]; mov dword ptr [rip + r32_fn_loc], eax

    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # Lay out local variables below s0 (4-byte scalar slots; RV32 element widths for arrays)
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r8d, r8d; xor r9d, r9d
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + r32_cur_vmeta]
.Lr32f_layout:
    cmp r8d, r13d; jae .Lr32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp edx, TY_SB; jb .Lr32f_lscalar
    cmp edx, TY_SLICE_BASE; jb .Lr32f_lagg
    cmp edx, TY_ARRAY_BASE; jb .Lr32f_lscalar
    cmp edx, TY_ARRAY_BASE + 16; jae .Lr32f_lagg
    and edx, 15
    lea rdi, [rip + .Lr32_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16; imul eax, edx
    add eax, 3; and eax, -4
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lr32f_lnext
.Lr32f_lagg:
    mov edi, eax; call ty_agg_size
    test eax, eax; jz .Lr32f_lscalar
    add r9d, eax
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lr32f_lnext
.Lr32f_lscalar:
    cmp edx, TY_I64; je 10f
    cmp edx, TY_U64; jne 11f
10: add r9d, 8
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lr32f_lnext
11: add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lr32f_lnext:
    inc r8d; jmp .Lr32f_layout

.Lr32f_ldone:
    add r9d, 15; and r9d, -16
    mov qword ptr [rip + r32_frame_sz], r9

    # Prologue: addi sp, sp, -16; sw ra, 12(sp); sw s0, 8(sp); mv s0, sp; sub sp, frame
    WORDS
    RV_I 0x13, 0, R32_SP, R32_SP, -16
    RV_S 0x23, 2, R32_SP, R32_RA, 12
    RV_S 0x23, 2, R32_SP, R32_S0, 8
    RV_I 0x13, 0, R32_S0, R32_SP, 0
    WORDS_END
    test r9d, r9d; jz .Lr32f_params
    call r32_emit_frame_sp

.Lr32f_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lr32f_ploop
    xor edi, edi; mov esi, R32_A0; call r32_store_var
    mov ebx, 1
.Lr32f_ploop:
    cmp r14, -1; je .Lr32f_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_TYPE]; call r32_is_64
    test eax, eax; jz 2f
    mov edi, ebx; mov esi, R32_T0; call r32_load_param_slot
    lea edi, [ebx + 1]; mov esi, R32_T1; call r32_load_param_slot
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_T0; mov edx, R32_T1; call r32_store_var64
    add ebx, 2; jmp 1f
2:  mov edi, ebx; mov esi, R32_T0; call r32_load_param_slot
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, R32_T0; call r32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    mov edi, ebx; mov esi, R32_T0; call r32_load_param_slot
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; mov esi, R32_T0; call r32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lr32f_ploop

.Lr32f_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call r32_emit_block
    RV_I 0x13, 0, R32_A0, 0, 0
    RV_I 0x13, 0, R32_A1, 0, 0
    call r32_emit_epilogue
    call r32_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

