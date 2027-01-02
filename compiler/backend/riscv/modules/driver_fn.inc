# compiler/backend/riscv/modules/driver_fn.inc — riscv64_codegen driver & function emitter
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

    call rv_ensure_bufs
    mov qword ptr [rip + g_code_len], 0
    mov qword ptr [rip + g_rodata_len], 0
    mov qword ptr [rip + g_bss_size], 0
    mov qword ptr [rip + g_patch_count], 0
    mov qword ptr [rip + g_used_helpers], 0
    mov qword ptr [rip + g_used_helpers2], 0
    mov qword ptr [rip + rv_loop_depth], 0
    mov qword ptr [rip + rv_sw_depth], 0
    mov qword ptr [rip + rv_brk_cnt], 0
    mov qword ptr [rip + rv_cnt_cnt], 0
    call cg_detect_prog_mt
    call rv_check_collection_escapes
    mov qword ptr [rip + rv_scope_active], 0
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

    mov edi, TEXT_ERR_NO_MAIN
    call text_err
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
    WORDS
    RV_I 0x03, 3, RV_T1, RV_SP, 0 # ld t1, 0(sp)
    RV_I 0x13, 0, RV_T2, RV_SP, 8 # addi t2, sp, 8
    RV_I 0x13, 0, RV_T3, RV_T1, 1
    RV_I 0x13, 1, RV_T3, RV_T3, 3
    RV_R 0x33, 0, 0, RV_T3, RV_T2, RV_T3
    RV_S 0x23, 3, RV_T0, RV_T1, 0
    RV_S 0x23, 3, RV_T0, RV_T2, 8
    RV_S 0x23, 3, RV_T0, RV_T3, 16
    WORDS_END

.Lrv_start_call:
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x00000F97; call rv_emit32         # auipc t6, 0
    mov edi, 0x000F80E7; call rv_emit32         # jalr ra, t6, 0
    mov edi, r12d; mov esi, PATCH_CALL_FN; mov edx, ebx; call patch_add_plain

    # exit_group(0): a0=0, a7=94, ecall
    WORDS
    RV_I 0x13, 0, RV_A0, 0, 0
    RV_I 0x13, 0, RV_A7, 0, 94
    .long 0x00000073
    WORDS_END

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
    mov r8, qword ptr [rip + g_code_buf]
    mov eax, dword ptr [r8 + rcx]
    and eax, 0x7F
    cmp eax, 0x17
    je .Lrvp_auipc_target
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

# The shared loop analysis tracks escaped strings. Collection backing also
# uses the arena here, so skip rewinds if the program moves an owning handle
# through assignment or returns one from a function.
rv_check_collection_escapes:
    mov qword ptr [rip + rv_scope_safe], 0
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
    cmp eax, TY_SB; jb 3f
    cmp eax, TY_SET; jbe 5f
3:  add rdx, NODE_SIZE; dec rcx; jmp 1b
4:  mov qword ptr [rip + rv_scope_safe], 1
5:  ret

rv_mark_loop:
    xor eax, eax
    cmp qword ptr [rip + rv_scope_safe], 0; je 1f
    cmp qword ptr [rip + rv_scope_active], 0; jne 1f
    cmp qword ptr [rip + rv_try_frame], 0; jne 1f
    mov rdi, r12
    mov rsi, qword ptr [rip + rv_cur_fn_idx]
    mov rdx, qword ptr [rip + rv_cur_vmeta]
    call cg_check_str_loop
    cmp eax, 1; jne 1f                    # only plain rewind (no HELPER_STR_EVAC here)
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    WORDS
    RV64_ADDI RV_SP, RV_SP, -32
    RV64_LD RV_T1, RV_T0, 0
    RV64_SD RV_T1, RV_SP, 0
    RV64_LD RV_T1, RV_T0, 8
    RV64_SD RV_T1, RV_SP, 8
    RV64_LD RV_T1, RV_T0, 16
    RV64_SD RV_T1, RV_SP, 16
    RV64_LD RV_T1, RV_T0, 24
    RV64_SD RV_T1, RV_SP, 24
    RV64_SD RV_SP, RV_T0, 24
    WORDS_END
    lea rdi, [rip + rv_scope_locals]; mov esi, RV_SCOPE_VARS; call mem_zero
    mov qword ptr [rip + rv_scope_active], 1
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# Pass the address of an owning descriptor in a3, or zero if its storage
# belongs to this iteration. Calls into other frames use the address check
# in the allocator. Unknown receivers conservatively keep their capacity.
rv_emit_growth_owner:
    cmp qword ptr [rip + rv_scope_active], 0; je 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 1f
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, RV_SCOPE_VARS; jae 1f
    lea rcx, [rip + rv_scope_locals]
    cmp byte ptr [rcx + rax], 0; je 1f
    RV64_ADDI RV_A3, RV_ZERO, 0
    ret
1:  RV64_ADDI RV_A3, RV_A0, 0
    ret

# --- Function Emitter ---
rv_emit_epilogue:
    cmp qword ptr [rip + rv_scope_active], 0; je 1f
    call rv_emit_frame_sp
    mov edi, HELPER_STR_SCOPE; call rv_emit_call_helper
1:
    WORDS
    RV_I 0x13, 0, RV_SP, RV_S0, 0 # mv sp, s0
    RV_I 0x03, 3, RV_RA, RV_SP, 8 # ld ra, 8(sp)
    RV_I 0x03, 3, RV_S0, RV_SP, 0 # ld s0, 0(sp)
    RV_I 0x13, 0, RV_SP, RV_SP, 16 # addi sp, sp, 16
    WORDS_END
    mov edi, 0x00008067; jmp rv_emit32                                                   # ret

# Set sp to the bottom of the current frame, discarding any expression
# temporaries left on the stack when a '?' branches to its catch block.
rv_emit_frame_sp:
    mov r8d, dword ptr [rip + rv_frame_sz]
    cmp qword ptr [rip + rv_scope_active], 0; je 2f
    add r8d, 32
2:
    cmp r8d, 2048; ja 1f
    neg r8d
    mov edi, 0x13; xor esi, esi; mov edx, RV_SP; mov ecx, RV_S0; jmp rv_i
1:  mov edi, RV_T6; mov esi, r8d; call rv_li
    mov edi, 0x33; xor esi, esi; mov edx, 0x20; mov ecx, RV_SP; mov r8d, RV_S0; mov r9d, RV_T6; jmp rv_r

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
    lea r10, [rip + backend_var_off]
    mov rsi, qword ptr [rip + rv_cur_vmeta]
.Lrvf_layout:
    cmp r8d, r13d; jae .Lrvf_ldone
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
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_S 0x23, 3, RV_SP, RV_RA, 8
    RV_S 0x23, 3, RV_SP, RV_S0, 0
    RV_I 0x13, 0, RV_S0, RV_SP, 0
    WORDS_END
    test r9d, r9d; jz .Lrvf_params
    call rv_emit_frame_sp

.Lrvf_params:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax
    mov r14, qword ptr [r13 + NODE_OFF_A]
    xor ebx, ebx                                # ABI word index, including sret and slice lengths
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lrvf_ploop
    xor edi, edi; mov esi, RV_A0; call rv_store_var
    mov ebx, 1
.Lrvf_ploop:
    cmp r14, -1; je .Lrvf_body
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call .Lrvf_store_param
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE; jae 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi
    call .Lrvf_store_param
    inc ebx
1:  pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lrvf_ploop

# edi = variable id, ebx = incoming word index. The prologue saved
# s0 and ra below the caller's stack pointer. Large offsets need a register.
.Lrvf_store_param:
    lea esi, [ebx + RV_A0]
    cmp ebx, 8
    jb rv_store_var
    push rdi
    lea r8d, [ebx * 8 - 64 + 16]
    cmp r8d, 2047
    ja 1f
    mov edi, 0x03; mov esi, 3; mov edx, RV_T0; mov ecx, RV_S0; call rv_i
    jmp 2f
1:  mov edi, RV_T0; mov esi, r8d; call rv_li
    RV64_ADD RV_T0, RV_S0, RV_T0
    RV64_LD RV_T0, RV_T0, 0
2:  pop rdi
    mov esi, RV_T0
    jmp rv_store_var

.Lrvf_body:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call rv_emit_block
    RV_I 0x13, 0, RV_A0, 0, 0
    call rv_emit_epilogue
    call rv_flush_traps
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

