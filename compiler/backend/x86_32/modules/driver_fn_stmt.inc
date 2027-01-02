# compiler/backend/x86_32/modules/driver_fn_stmt.inc — x86_32_codegen driver, fn & statements
# ==============================================================================
# Entry Point: x86_32_codegen() -> 0 ok, -1 err
# ==============================================================================
.global x86_32_codegen
x86_32_codegen:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    call x32_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + x32_loop_depth], 0
    mov qword ptr [rip + x32_sw_depth], 0
    mov qword ptr [rip + x32_brk_cnt], 0
    mov qword ptr [rip + x32_cnt_cnt], 0
    mov qword ptr [rip + x32_trap_cnt], 0

    call cg_detect_prog_mt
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
    mov edi, 0x89240C8B; call x32_u32; mov edi, 0x24548D08; call x32_u32; mov edi, 0x4508904; call x32_u32  # mov ecx, [esp] ; mov [eax], ecx ; lea edx, [esp+4] ; mov [eax+4], edx
.Lx32_lin_call:
    mov edi, 0xE8; call x32_u8                      # call main
    mov r12, qword ptr [rip + g_code_len]
    xor edi, edi; call x32_u32
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    # xor ebx, ebx; mov eax, 252 (SYS_exit_group); int 0x80
    mov edi, 0xDB31; call x32_u16
    xor edi, edi; mov esi, 252; call x32_emit_mov_imm
    mov edi, 0x80CD; call x32_u16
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
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain
    # push 0; call [IAT ExitProcess]
    mov edi, 0x6A; call x32_u16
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

# Initialize local builders at entry and release their buffers on every
# return path. A by-reference parameter belongs to the calling function.
x32_emit_builders:
    cmp qword ptr [rip + x32_has_builder], 0; je 5f
    push rbx; push r12; push r13
    mov r13d, edi
    mov rax, qword ptr [rip + x32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    movzx r12d, word ptr [rax + FN_OFF_NVARS]
    xor ebx, ebx
    mov edi, 0x5250; call x32_u16  # preserve edx (high 32 bits of i64/u64 return)
1:  cmp ebx, r12d; jae 4f
    mov edi, ebx; call x32_var_type
    cmp eax, TY_SB; jne 3f
    mov edi, ebx; call x32_lea_var
    test r13d, r13d; jnz 2f
    mov edi, 0x1089D231; call x32_u32; mov edi, 0x89085089; call x32_u32; mov edi, 0x1050; call x32_u16  # xor edx, edx
    jmp 3f
2:  mov edi, HELPER_VEC_FREE; call x32_emit_call_helper
3:  inc ebx; jmp 1b
4:  mov edi, 0x585A; call x32_u16
    pop r13; pop r12; pop rbx
5:  ret

x32_emit_epilogue:
    # Drop unfinished expression operands before unwinding nested loop marks.
    # The helper preserves the return value in eax.
    push rbx
    mov ebx, dword ptr [rip + x32_marks]
    test ebx, ebx; jz 2f
    mov edi, 0xA58D; call x32_u16
    mov edi, dword ptr [rip + x32_frame_sz]; add edi, ebx; neg edi; call x32_u32
1:  mov edi, HELPER_STR_SCOPE; call x32_emit_call_helper
    mov edi, 0xCC483; call x32_u24
    sub ebx, 12; jnz 1b
2:  pop rbx
    mov edi, 1; call x32_emit_builders
    mov edi, 0xC9; call x32_u8                      # leave
    mov edi, 0xC3; jmp x32_u8                       # ret

x32_emit_fn:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15

    mov qword ptr [rip + x32_cur_fn_idx], rdi
    mov qword ptr [rip + x32_has_builder], 0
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
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + x32_cur_vmeta]
.Lx32f_layout:
    cmp r8d, r13d; jae .Lx32f_ldone
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    cmp eax, TY_SB; jne 9f
    mov qword ptr [rip + x32_has_builder], 1
9:  cmp edx, TY_SB; jb .Lx32f_lscalar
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
    cmp edx, TY_I64; je 8f
    cmp edx, TY_U64; jne 7f
8:  add r9d, 8
    mov dword ptr [r10 + r8 * 4], r9d
    jmp .Lx32f_lnext
7:  add r9d, 4
    mov dword ptr [r10 + r8 * 4], r9d
.Lx32f_lnext:
    inc r8d; jmp .Lx32f_layout

.Lx32f_ldone:
    add r9d, 15; and r9d, -16
    mov qword ptr [rip + x32_frame_sz], r9

    # Prologue: push ebp; mov ebp, esp
    mov edi, 0xE58955; call x32_u24
    test r9d, r9d; jz .Lx32f_params
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X86; jne 1f
    cmp r9d, 4096; jb 1f
    # Windows x86 stack guard probe (4 KiB steps)
    xor edi, edi; mov esi, r9d; call x32_emit_mov_imm # mov eax, frame
    mov edi, 0x10003D; call x32_u32; mov edi, 0x81107600; call x32_u32; mov edi, 0x1000EC; call x32_u32; mov edi, 0x24048500; call x32_u32; mov edi, 0x10002D; call x32_u32; mov edi, 0x29E9EB00; call x32_u32; mov edi, 0x240485C4; call x32_u32  # cmp eax, 4096 ; jbe +16 ; jmp -23 ; sub esp, eax
    jmp .Lx32f_params
1:  mov edi, 0xEC81; call x32_u16; mov edi, r9d; call x32_u32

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
    mov edi, 0x8858B; call x32_u32; xor edi, edi; call x32_u16
    xor edi, edi; call x32_store_var
    mov ebx, 1
.Lx32f_ploop:
    cmp r14, -1; je .Lx32f_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    cmp edx, TY_I64; je 2f
    cmp edx, TY_U64; jne 3f
2:  lea r15d, [ebx * 4 + 8]
    mov edi, 0x858B; call x32_u16; mov edi, r15d; call x32_u32
    add r15d, 4
    mov edi, 0x958B; call x32_u16; mov edi, r15d; call x32_u32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call x32_store_var64
    add ebx, 2
    jmp 1f
3:  lea r15d, [ebx * 4 + 8]
    mov edi, 0x858B; call x32_u16; mov edi, r15d; call x32_u32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call x32_store_var
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    lea r15d, [ebx * 4 + 8]
    mov edi, 0x858B; call x32_u16; mov edi, r15d; call x32_u32
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; call x32_store_var
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lx32f_ploop

.Lx32f_body:
    xor edi, edi; call x32_emit_builders
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call x32_emit_block
    mov edi, 0xD231C031; call x32_u32  # xor eax, eax ; xor edx, edx
    call x32_emit_epilogue
    call x32_flush_traps

    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

# --- Statements ---

# Save the cursor, limit and mapping chain for a loop with no escaping
# strings. An outer catch could bypass the cleanup, so skip that case.
x32_mark_strings:
    xor eax, eax
    cmp qword ptr [rip + x32_catch], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + x32_cur_fn_idx]
    mov rdx, qword ptr [rip + x32_cur_vmeta]
    call cg_check_str_loop
    cmp eax, 1; jne 1f                    # only plain rewind (no HELPER_STR_EVAC here)
    mov edi, 2; mov esi, PATCH_BSS; xor edx, edx; call x32_emit_mov_abs
    mov edi, 0xFF0872FF; call x32_u32; mov edi, 0x32FF0472; call x32_u32
    add qword ptr [rip + x32_marks], 12
    mov eax, 1
    ret
1:  xor eax, eax
    ret

x32_end_strings:
    test edi, edi; jz 1f
    mov edi, HELPER_STR_SCOPE; call x32_emit_call_helper
    mov edi, 0xCC483; call x32_u24
    sub qword ptr [rip + x32_marks], 12
1:  ret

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

    SWITCH_SMALL eax
    CASE eax, NODE_LET, .Lx32s_let
    CASE eax, NODE_ASSIGN, .Lx32s_assign
    CASE eax, NODE_INDEX_ASSIGN, .Lx32s_idx_assign
    CASE eax, NODE_FIELD_ASSIGN, .Lx32s_field_assign
    CASE eax, NODE_IF, .Lx32s_if
    CASE eax, NODE_WHILE, .Lx32s_while
    CASE eax, NODE_FOR, .Lx32s_for
    CASE eax, NODE_FOR_RANGE, .Lx32s_for_range
    CASE eax, NODE_FOR_EACH, .Lx32s_for_each
    CASE eax, NODE_SWITCH, .Lx32s_switch
    CASE eax, NODE_BREAK, .Lx32s_break
    CASE eax, NODE_CONTINUE, .Lx32s_continue
    CASE eax, NODE_RETURN, .Lx32s_return
    CASE eax, NODE_EXPR_STMT, .Lx32s_expr
    CASE eax, NODE_TRY, .Lx32s_try
    CASE eax, NODE_BLOCK, .Lx32s_block
    SWITCH_END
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
    cmp ecx, TY_ENUM_BASE; jb 1f
    mov edi, r14d; call ty_agg_size
    test eax, eax; jz .Lx32s_let_sc
1:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call x32_emit_init_agg; jmp .Lx32s_ret
.Lx32s_let_sc:
    call x32_expr_a
    mov edi, ebx; call x32_store_var_typed; jmp .Lx32s_ret

.Lx32s_assign:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call x32_var_type; mov r14d, eax
    movzx ecx, al
    cmp ecx, TY_SB; jb .Lx32s_as_sc
    cmp ecx, TY_SLICE_BASE; jb .Lx32s_as_agg
    cmp ecx, TY_ARRAY_BASE; jb .Lx32s_as_sc
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lx32s_as_agg
.Lx32s_as_agg:
    cmp ecx, TY_ENUM_BASE; jb 1f
    mov edi, r14d; and edi, ~VMETA_BYREF; call ty_agg_size
    test eax, eax; jz .Lx32s_as_sc
1:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, ebx; mov edx, r14d
    call x32_emit_init_agg; jmp .Lx32s_ret
.Lx32s_as_sc:
    call x32_expr_a
    mov edi, ebx; call x32_store_var_typed; jmp .Lx32s_ret

.Lx32s_idx_assign:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call x32_emit_expr
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]; call x32_is_64
    mov ecx, eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call x32_emit_elem_addr                         # ecx = &arr[idx]
    mov edi, 0x51; call x32_u8                      # push ecx (ptr)
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    call x32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_is_64
    test eax, eax; jnz 2f
    mov edi, 0x515059; call x32_u24  # pop ecx = ptr ; push rhs ; push ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_ecx # eax = cur
    mov edi, 0x52595A; call x32_u24  # pop edx = ptr ; pop ecx = rhs ; push ptr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop
    jmp 1f
2:  # 64-bit compound assign: [esp]=ptr, edx:eax=rhs
    mov edi, 0x52240C8B; call x32_u32; call x32_push_eax  # mov ecx, [esp] ; push rhs_hi ; push rhs_lo
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_ecx # edx:eax = cur (lhs)
    mov edi, 0x87240487; call x32_u32; mov edi, 0x42454; call x32_u24  # xchg eax, [esp] ; xchg edx, [esp+4]
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop64
1:  mov edi, 0x59; call x32_u8                      # pop ecx = ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_store_ecx
    jmp .Lx32s_ret

.Lx32s_field_assign:
    call x32_expr_a
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    test ecx, ecx; jz 1f
    push rcx
    mov edi, 0x05; call x32_u8                      # add eax, imm32
    pop rdi; call x32_u32
1:  call x32_push_eax                      # push ptr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN; je 2f
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    call x32_fix_shift_cnt
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_is_64
    test eax, eax; jnz 4f
    mov edi, 0x515059; call x32_u24  # pop ecx = ptr ; push rhs ; push ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_ecx
    mov edi, 0x52595A; call x32_u24
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop
    jmp 2f
4:  mov edi, 0x52240C8B; call x32_u32; call x32_push_eax  # mov ecx, [esp]
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call x32_load_ecx
    mov edi, 0x87240487; call x32_u32; mov edi, 0x42454; call x32_u24
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call x32_emit_binop64
2:  mov edi, 0x59; call x32_u8                      # pop ecx = ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE; jb 3f; mov edi, TY_I32
3:  call x32_store_ecx; jmp .Lx32s_ret

.Lx32s_if:
    call x32_expr_a
    mov edi, 0xC085; call x32_u16  # test eax, eax
    call x32_je; mov r13, rax # je else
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
    call x32_mark_strings; push rax
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    call x32_expr_a
    mov edi, 0xC085; call x32_u16
    call x32_je; mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call x32_emit_call_helper
9:
    call x32_jmp_to_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    pop rdi; call x32_end_strings
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_stmt
    call x32_mark_strings; push rax
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov r14, -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; cmp rdi, -1; je 1f
    call x32_emit_expr
    mov edi, 0xC085; call x32_u16
    call x32_je; mov r14, rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call x32_emit_call_helper
9:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_stmt
    call x32_jmp_to_r13
    mov r15, qword ptr [rip + g_code_len]
    cmp r14, -1; je 2f
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
2:  mov rdi, r15; call x32_patch_breaks
    pop rdi; call x32_end_strings
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for_range:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_var_type; mov ebx, eax
    call x32_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_expr
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_store_var_typed
    call x32_mark_strings; push rax
    inc qword ptr [rip + x32_loop_depth]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, ebx; call x32_is_64
    test eax, eax; jnz 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_load_var_edx
    mov edi, 0xD039; call x32_u16  # cmp eax, edx
    mov edi, 0x8D                                   # jge (exclusive ..)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 1f
    mov edi, 0x8F                                   # jg  (inclusive ..=)
1:  call x32_emit_jcc_ph; mov r14, rax
    jmp 11f
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var64
    mov edi, 0x5052; call x32_u16  # push i_hi ; push i_lo
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    mov edi, eax; call x32_load_var64
    mov edi, TOK_GE
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; je 12f
    mov edi, TOK_GT
12: mov esi, ebx; call x32_emit_binop64
    mov edi, 0xC085; call x32_u16  # test eax, eax
    mov edi, 0x85; call x32_emit_jcc_ph; mov r14, rax # jnz exit
11: mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    cmp qword ptr [rsp], 0; je 9f
    mov edi, HELPER_STR_SCOPE; call x32_emit_call_helper
9:
    mov edi, ebx; call x32_is_64
    test eax, eax; jnz 13f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, 0x40; call x32_u8                      # inc eax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var
    jmp 14f
13: mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var64
    mov edi, 0x8301C083; call x32_u32; mov edi, 0xD2; call x32_u16  # add eax, 1 ; adc edx, 0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var64
14: call x32_jmp_to_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    pop rdi; call x32_end_strings
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [rdi + NODE_OFF_SYM]
    mov edi, ebx; call x32_var_type; mov r15d, eax
    mov edi, 0xC031; call x32_u16  # xor eax, eax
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
2:  mov edi, 0xD039; call x32_u16  # cmp eax, edx
    mov edi, 0x83; call x32_emit_jcc_ph; mov r14, rax # jae exit
    mov edi, ebx; mov esi, r15d; xor edx, edx; xor ecx, ecx; call x32_emit_elem_addr
    mov edi, r15d; and edi, 15; call x32_load_ecx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_store_var_typed
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_block
    mov rdi, qword ptr [rip + g_code_len]; call x32_patch_continues
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32
    push rax; mov edi, eax; call x32_load_var
    mov edi, 0x40; call x32_u8
    pop rdi; call x32_store_var
    call x32_jmp_to_r13
    mov r15, qword ptr [rip + g_code_len]
    mov edi, r14d; mov esi, r15d; call x32_patch_rel32
    mov rdi, r15; call x32_patch_breaks
    dec qword ptr [rip + x32_loop_depth]
    jmp .Lx32s_ret

.Lx32s_try:
    # Lay out catch first. Every ? in this block can branch directly to it.
    call x32_emit_jmp_ph; mov r13, rax
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA58D; call x32_u16                    # discard pending expression operands
    mov edi, dword ptr [rip + x32_frame_sz]; add edi, dword ptr [rip + x32_marks]
    neg edi; call x32_u32
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, 8; call x32_bind_payload
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call x32_emit_block
    call x32_emit_jmp_ph; mov r15, rax
    mov rdi, r13; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    xchg r14, qword ptr [rip + x32_catch]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_block
    mov qword ptr [rip + x32_catch], r14
    mov rdi, r15; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    jmp .Lx32s_ret

.Lx32s_switch:
    # The hidden slot keeps one evaluation even across calls in case expressions.
    call x32_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call x32_is_64
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    test eax, eax; jnz 11f
    call x32_store_var; jmp 12f
11: call x32_store_var64
12: mov rax, qword ptr [rip + x32_sw_depth]
    inc rax
    mov qword ptr [rip + x32_sw_depth], rax
    cmp rax, 64; jae 120f
    lea rcx, [rip + x32_sw_lstack]
    mov edx, dword ptr [rip + x32_loop_depth]
    mov dword ptr [rcx + rax * 4], edx
120: xor ebx, ebx
    mov r13, qword ptr [r12 + NODE_OFF_B]
.Lx32s_case:
    cmp r13, -1; je .Lx32s_default
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_CASE_ENUM; jnz .Lx32s_variant
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call x32_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call x32_is_64
    test eax, eax; jnz 10f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var_edx
    mov edi, 0xD039; call x32_u16                    # cmp eax, edx
    mov edi, 0x85; call x32_emit_jcc_ph; mov r15, rax
    jmp .Lx32s_arm
10: # 64-bit switch: xor eax, [ebp-off]; xor edx, [ebp-off+4]; or eax, edx; jnz miss
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    lea rax, [rip + backend_var_off]
    mov eax, dword ptr [rax + rdi * 4]; neg eax
    push rax
    mov edi, 0x8533; call x32_u16; mov edi, dword ptr [rsp]; call x32_u32
    mov edi, 0x9533; call x32_u16; pop rdi; add edi, 4; call x32_u32
    mov edi, 0xD009; call x32_u16                    # or eax, edx
    mov edi, 0x85; call x32_emit_jcc_ph; mov r15, rax
    jmp .Lx32s_arm
.Lx32s_variant:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call ty_agg_size
    test eax, eax; jz 1f
    mov edi, 0x008B; call x32_u16                    # mov eax, [eax] (tag)
1:  mov edi, 0x3D; call x32_u8
    mov edi, dword ptr [r14 + NODE_OFF_EXTRA]; call x32_u32
    mov edi, 0x85; call x32_emit_jcc_ph; mov r15, rax
    mov r13, qword ptr [r14 + NODE_OFF_B]
    push rbx; mov ebx, 8
2:  cmp r13, -1; je 3f
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call x32_load_var
    mov edi, dword ptr [r13 + NODE_OFF_SYM]; mov esi, ebx; call x32_bind_payload
    add ebx, 8
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; jmp 2b
3:  pop rbx
.Lx32s_arm:
    mov rdi, qword ptr [r14 + NODE_OFF_C]; call x32_emit_block
    call x32_emit_jmp_ph; push rax; inc ebx
    mov rdi, r15; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]; jmp .Lx32s_case
.Lx32s_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call x32_emit_block
    test ebx, ebx; jz 2f
1:  pop rdi; mov rsi, qword ptr [rip + g_code_len]; call x32_patch_rel32
    dec ebx; jnz 1b
2:  mov rdi, qword ptr [rip + g_code_len]
    mov esi, dword ptr [rip + x32_sw_depth]
    or esi, 0x40000000
    call x32_patch_breaks_tag
    dec qword ptr [rip + x32_sw_depth]
    jmp .Lx32s_ret

.Lx32s_break:
    call x32_emit_jmp_ph
    mov rcx, qword ptr [rip + x32_brk_cnt]
    cmp rcx, X32_MAX_JUMPS; jae .Lx32s_too_many_jumps
    mov rdx, qword ptr [rip + x32_brk_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov eax, dword ptr [rip + x32_loop_depth]
    mov r8, qword ptr [rip + x32_sw_depth]
    test r8, r8; jz 1f
    cmp r8, 64; jae 1f
    lea r9, [rip + x32_sw_lstack]
    cmp dword ptr [r9 + r8 * 4], eax; jne 1f
    mov eax, r8d; or eax, 0x40000000
1:  mov rdx, qword ptr [rip + x32_brk_depths]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + x32_brk_cnt]; jmp .Lx32s_ret

.Lx32s_continue:
    call x32_emit_jmp_ph
    mov rcx, qword ptr [rip + x32_cnt_cnt]
    cmp rcx, X32_MAX_JUMPS; jae .Lx32s_too_many_jumps
    mov rdx, qword ptr [rip + x32_cnt_offs];   mov dword ptr [rdx + rcx * 4], eax
    mov rdx, qword ptr [rip + x32_cnt_depths]; mov eax, dword ptr [rip + x32_loop_depth]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + x32_cnt_cnt]; jmp .Lx32s_ret

.Lx32s_too_many_jumps:
    call backend_too_many_jumps

.Lx32s_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 2f
    mov rax, qword ptr [rip + x32_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_SB; jne 4f
    mov rdi, r12; call backend_unsupported_expr; jmp .Lx32s_ret
4:  test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz 1f
    call x32_emit_expr; jmp 3f
1:  push rax; call x32_emit_expr
    mov edi, 0xC689; call x32_u16  # mov esi, eax
    xor edi, edi; call x32_load_var                 # eax = sret_ptr
    mov edi, 0xC789; call x32_u16  # mov edi, eax
    pop rcx
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]; call ty_agg_size
    mov edi, 1; mov esi, eax; call x32_emit_mov_imm
    mov edi, 0xA4F3; call x32_u16
    xor edi, edi; call x32_load_var; jmp 3f
2:  mov edi, 0xD231C031; call x32_u32
3:  call x32_emit_epilogue; jmp .Lx32s_ret

.Lx32s_expr:
    call x32_expr_a; jmp .Lx32s_ret
.Lx32s_block:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call x32_emit_stmts
.Lx32s_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave; ret

x32_patch_breaks:
    mov esi, dword ptr [rip + x32_loop_depth]
x32_patch_breaks_tag:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13d, esi
    mov rbx, qword ptr [rip + x32_brk_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + x32_brk_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + x32_brk_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call x32_patch_rel32
    mov qword ptr [rip + x32_brk_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

x32_patch_continues:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13, qword ptr [rip + x32_loop_depth]
    mov rbx, qword ptr [rip + x32_cnt_cnt]
1:  test rbx, rbx; jz 2f
    dec rbx
    mov rax, qword ptr [rip + x32_cnt_depths]
    cmp dword ptr [rax + rbx * 4], r13d; jne 2f
    mov rax, qword ptr [rip + x32_cnt_offs]
    mov edi, dword ptr [rax + rbx * 4]; mov esi, r12d; call x32_patch_rel32
    mov qword ptr [rip + x32_cnt_cnt], rbx; jmp 1b
2:  pop r13; pop r12; pop rbx; ret

