# compiler/backend/x86_64/modules/fn_epilogue.inc — Function prologue, regalloc & epilogue
# Function Prologue / Register Allocation / Epilogue

# Round to eight entries to keep every column aligned. The range and
# alias passes still use the actual count in cg_tracked_vars.
.macro CG_COLUMN name, width
    mov qword ptr [rip + \name], rdi
    lea rdi, [rdi + rax * \width]
.endm

cg_prepare_vars:
    add eax, 7
    and eax, -8
    lea rdi, [rip + cg_var_scratch]
    CG_COLUMN cg_var_init, 8
    CG_COLUMN cg_read_buf, 4
    CG_COLUMN cg_wrap_buf, 4
    CG_COLUMN cg_case_buf, 4
    CG_COLUMN cg_local_len, 4
    CG_COLUMN cg_str_range, 4
    CG_COLUMN cg_str_stride, 4
    CG_COLUMN cg_var_weight, 4
    CG_COLUMN cg_var_order, 2
    CG_COLUMN cg_var_is_param, 1
    CG_COLUMN cg_var_call_live, 1
    CG_COLUMN cg_var_read, 1
    CG_COLUMN cg_var_addr, 1
    CG_COLUMN cg_range_level, 1
    mov rsi, rdi
    lea rdi, [rip + cg_range_reg]
    sub rsi, rdi
    jmp mem_zero

# cg_var_is_owned(edi=var_id) -> eax=1 if var is an owned local Vec<T>/StringBuilder
cg_var_is_owned:
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    test eax, VMETA_BYREF
    jnz 1f
    movzx eax, al
    cmp eax, TY_SB
    jb 1f
    cmp eax, TY_SLICE_BASE
    jae 1f
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# cg_var_agg_size(edi=var_id) -> eax=8B-aligned aggregate byte size, or 0 if scalar
cg_var_agg_size:
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    movzx edx, al
    cmp edx, TY_SB; jb 9f
    cmp edx, TY_SLICE_BASE; jb 2f
    cmp edx, TY_ARRAY_BASE; jb 9f
    cmp edx, TY_ARRAY_BASE + 16; jae 2f
    and edx, 15
    lea rcx, [rip + g_ty_size]
    movzx edx, byte ptr [rcx + rdx]
    shr eax, 16
    imul eax, edx
    add eax, 7
    and eax, -8
    ret
2:  mov edi, eax
    jmp ty_agg_size
9:  xor eax, eax
    ret

# cg_layout_agg_block(rdi=node_idx, esi=cur_off, rdx=&max_off) -> eax=updated cur_off
# Assign stack slots for deferred non-owned local aggregates with block-level reuse.
cg_layout_agg_block:
    cmp rdi, -1
    jne 1f
    mov eax, esi
    ret
1:  push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov r14, rdx
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_LET;       je .Llab_let
    cmp eax, NODE_BLOCK;     je .Llab_block
    cmp eax, NODE_IF;        je .Llab_if
    cmp eax, NODE_WHILE;     je .Llab_b
    cmp eax, NODE_FOR;       je .Llab_for
    cmp eax, NODE_FOR_RANGE; je .Llab_c
    cmp eax, NODE_FOR_EACH;  je .Llab_c
    cmp eax, NODE_TRY;       je .Llab_try
    cmp eax, NODE_SWITCH;    je .Llab_sw
    cmp eax, NODE_MATCH;     je .Llab_sw
    jmp .Llab_ret
.Llab_let:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, CG_MAX_VARS; jae .Llab_ret
    mov r10, qword ptr [rip + cg_var_loc]
    cmp dword ptr [r10 + rbx * 4], 0x7FFFFFFF; jne .Llab_ret
    mov edi, ebx
    call cg_var_agg_size
    add r13d, eax
    mov eax, r13d
    neg eax
    mov r10, qword ptr [rip + cg_var_loc]
    mov dword ptr [r10 + rbx * 4], eax
    cmp r13d, dword ptr [r14]; jbe .Llab_ret
    mov dword ptr [r14], r13d
    jmp .Llab_ret
.Llab_block:
    mov r15d, r13d                          # save block-entry offset
    mov rbx, qword ptr [r12 + NODE_OFF_A]
2:  cmp rbx, -1; je 3f
    mov rdi, rbx
    mov esi, r13d
    mov rdx, r14
    call cg_layout_agg_block
    mov r13d, eax
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  mov r13d, r15d                          # restore block-entry offset on block exit
    jmp .Llab_ret
.Llab_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    jmp .Llab_ret
.Llab_for:
    mov r15d, r13d
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    mov esi, eax
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov rdx, r14; call cg_layout_agg_block
    mov r13d, r15d
    jmp .Llab_ret
.Llab_try:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
.Llab_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    jmp .Llab_ret
.Llab_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    jmp .Llab_ret
.Llab_sw:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    mov rbx, qword ptr [r12 + NODE_OFF_B]
4:  cmp rbx, -1; je .Llab_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]; mov esi, r13d; mov rdx, r14; call cg_layout_agg_block
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 4b
.Llab_ret:
    mov eax, r13d
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_BSS
.p2align 3
cg_epi_head: .quad 0                        # head rel32 offset of jmp chain to shared drop epilogue (#634)
SEC_TEXT

cg_emit_epilogue:
    push rbx
    cmp qword ptr [rip + cg_str_active], 0
    je .Lepi_no_sscope
    mov edi, 2
    call cg_emit_str_scope_op
.Lepi_no_sscope:
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0
    je .Lepi_no_drop
    cmp qword ptr [rip + cg_has_frame], 0
    je .Lepi_no_drop
    # Jump to per-function shared drop epilogue; link rel32 slot into cg_epi_head (#634)
    mov edi, 0xE9
    call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rip + cg_epi_head]
    call emit_u32
    mov qword ptr [rip + cg_epi_head], rbx
    pop rbx
    ret

cg_emit_drop_epilogue:
    push rbx
    push r12
    push r13
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx r12d, word ptr [rax + FN_OFF_NVARS]
    xor r13d, r13d
2:  cmp r13d, r12d
    jae 4f
    cmp r13d, CG_MAX_VARS
    jae .Lepi_check_owned
    mov rcx, qword ptr [rip + cg_wrap_buf]
    mov esi, dword ptr [rcx + r13 * 4]
    test esi, esi; jns 20f
    mov edi, 7
    call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE
    call cg_helper_direct
20: mov rcx, qword ptr [rip + cg_case_buf]
    mov esi, dword ptr [rcx + r13 * 4]
    test esi, esi; jns 21f
    mov edi, 7
    call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE
    call cg_helper_direct
21: mov rcx, qword ptr [rip + cg_read_buf]
    mov esi, dword ptr [rcx + r13 * 4]
    test esi, esi; js .Lepi_free_slot
.Lepi_check_owned:
    mov edi, r13d
    call cg_var_is_owned
    test eax, eax
    jz 3f
    mov edi, r13d
    call cg_get_var_loc
    mov esi, eax
.Lepi_free_slot:
    mov edi, 7                              # lea rdi, [rbp + slot]
    call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE
    call cg_helper_direct
3:  inc r13d
    jmp 2b
4:  pop r13
    pop r12
.Lepi_no_drop:
    # Exported functions returning f32/f64 populate xmm0 AFTER cleanup calls (VirtualFree clobbers xmm0, #614)
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT | FLAG_EXPORT_C
    jz .Lepi_no_xmm
    mov ecx, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp ecx, TY_F64; je 10f
    cmp ecx, TY_F32; jne .Lepi_no_xmm
10: # movq xmm0, rax (66 48 0F 6E C0)
    mov edi, 0x6E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8
.Lepi_no_xmm:
    cmp qword ptr [rip + cg_has_frame], 0
    je .Lepi_chk_pad
    mov edi, 0xC9           # leave
    call emit_u8
    jmp .Lepi_pops
.Lepi_chk_pad:
    cmp qword ptr [rip + cg_pad_rsp], 0
    je .Lepi_pops
    # add rsp, 8 (48 83 C4 08)
    mov edi, 0x8C48348; call emit_u32
.Lepi_pops:
    # Pop callee-saved regs in reverse: r15(8), r14(7), r13(6), r12(5), rbx(4)
    mov ebx, 4
.Lepi_pop_loop:
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx
    jnc .Lepi_pop_next
    lea edi, [ebx + 4]
    call emit_pop_reg
.Lepi_pop_next:
    dec ebx
    jns .Lepi_pop_loop
    mov edi, 0xC3           # ret
    call emit_u8
    pop rbx
    ret

cg_emit_fn:
    mov qword ptr [rip + cg_loop_bool_ret], 0
    mov qword ptr [rip + cg_loop_bool_ret + 8], 0
    mov qword ptr [rip + cg_str_cache_off], 0
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                              # [rbp - 48] = incoming ABI word count

    mov qword ptr [rip + cg_cur_fn_idx], rdi
    mov qword ptr [rip + cg_cur_seq_off], -1

    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]

    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + cg_cur_vmeta], rdx
    movzx eax, word ptr [r12 + FN_OFF_NVARS]
    cmp eax, CG_MAX_VARS
    jbe 1f
    mov eax, CG_MAX_VARS
1:  mov qword ptr [rip + cg_tracked_vars], rax
    call cg_prepare_vars
    call cg_facts_reset
    mov edi, dword ptr [r12 + FN_OFF_DEF_TOK]
    call cg_set_loc_tok
    mov eax, dword ptr [rip + cg_trap_loc]
    mov dword ptr [rip + cg_fn_loc], eax

    # Align function entry to 16 bytes with NOPs for optimal Zen/Intel I-cache fetch
    call cg_align16
    mov rax, qword ptr [rip + g_code_len]
    mov dword ptr [r12 + FN_OFF_CODE_OFF], eax

    # A linked program enters main through the system startup code.
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne 1f
    cmp qword ptr [rip + g_os_used], 0
    je 1f
    cmp dword ptr [r12 + FN_OFF_NAME_LEN], 4
    jne 1f
    mov rax, qword ptr [r12 + FN_OFF_NAME_PTR]
    cmp dword ptr [rax], 0x6e69616d     # main
    jne 1f
    call cg_save_main_args
1:
    # Select register pool based on is_leaf, nparams, and tre_kind
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    movzx r14d, byte ptr [r12 + FN_OFF_IS_LEAF]
    movzx r15d, byte ptr [r12 + FN_OFF_TRE_KIND]

    # If pure binary recursive (tre_kind == 3), emit parallel fork-join wrapper + step_fn,
    # then emit fast sequential additive-TRE body (`tre_kind = 2`) at cg_cur_seq_off
    cmp r15d, 3
    jne .Lcf_not_par_binrec
    mov rdi, r12
    call cg_emit_par_binrec_wrapper         # sets cg_cur_seq_off to aligned f_seq entry
    mov r15d, 2                             # f_seq runs as additive TRE
.Lcf_not_par_binrec:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    jz .Lcf_not_par_sdc
    mov rdi, r12
    call cg_emit_par_slice_dc_wrapper       # emits parallel entry + part_fn + sets cg_cur_seq_off
.Lcf_not_par_sdc:

    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov qword ptr [rip + cg_cur_fn_node], rax
    call cg_reset_fn_state
    mov qword ptr [rip + cg_sdc_stop_stmt], -1
    mov qword ptr [rip + cg_epi_head], 0

    mov eax, dword ptr [r12 + FN_OFF_NPARAMS]
    mov qword ptr [rip + cg_cur_nparams], rax
    # #205: with overflow checks enabled, additive TRE (tre_kind==2) reorders partial sums;
    # keep it only when all added terms and base returns are proven same-sign (>= 0).
    cmp r15d, 2
    jne 101f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 101f
    mov rdi, r12
    call cg_tre2_same_sign
    test eax, eax
    jnz 101f
    xor r15d, r15d
101:
    mov qword ptr [rip + cg_cur_tre_kind], r15
    cmp r15d, 2
    jne 1f
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_tre_shape
    mov qword ptr [rip + cg_tre_add_ret], rax
1:
    # Detect >6 incoming ABI words (int/ptr/slice/sret) -> force rbp frame, disable leaf/TRE/shrink-wrap
    xor eax, eax
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 90f
    mov eax, 1
90: mov rcx, qword ptr [rip + cg_cur_fn_node]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
91: cmp rcx, -1; je 92f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    inc eax
    movzx edx, byte ptr [rcx + NODE_OFF_TYPE]
    cmp edx, TY_SLICE_BASE; jb 911f
    cmp edx, TY_ARRAY_BASE; jae 911f
    inc eax
911:movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 91b
92: mov dword ptr [rbp - 48], eax
    cmp eax, 6; jbe 93f
    mov qword ptr [rip + cg_has_frame], 1
    xor r14d, r14d
    xor r15d, r15d
    mov qword ptr [rip + cg_cur_tre_kind], 0
93:
    # Function-scope string arena rewind for non-string-returning helpers (#223)
    cmp qword ptr [rip + cg_cur_seq_off], -1
    jne 95f
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 94f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 94f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; je 94f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64; je 94f
    cmp qword ptr [rip + g_target], TARGET_OBJ; jne 95f
94: mov rdi, qword ptr [rip + cg_cur_fn_idx]
    mov rsi, qword ptr [rip + cg_cur_vmeta]
    call cg_check_str_fn
    test eax, eax
    jz 95f
    mov qword ptr [rip + cg_str_mark_slots], 1
    mov qword ptr [rip + cg_str_active], 1
    mov qword ptr [rip + cg_has_frame], 1
    xor r14d, r14d
    xor r15d, r15d
    mov qword ptr [rip + cg_cur_tre_kind], 0
    mov qword ptr [rip + cg_tre_add_ret], 0
95:
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_fn_scan_str_scope
    cmp qword ptr [rip + cg_str_mark_slots], 0
    je 10f
    xor r14d, r14d                          # non-leaf: calls HELPER_STR_SCOPE
10:

    # Detect owned local Vec<T>/StringBuilder vars: require auto-drop + non-leaf allocation
    xor r8d, r8d
.Lcf_drop_scan:
    cmp r8d, r13d
    jae .Lcf_drop_done
    mov edi, r8d
    call cg_var_is_owned
    test eax, eax
    jz .Lcf_drop_next
    mov qword ptr [rip + cg_cur_fn_has_drop], 1
    xor r14d, r14d
    jmp .Lcf_drop_done
.Lcf_drop_next:
    inc r8d
    jmp .Lcf_drop_scan
.Lcf_drop_done:

    # Choose pool pointer (rbx) and max hardware reg count (ecx)
    # For non-leaf non-TRE functions, also allocate variables not live across calls into caller-saved regs!
    xor edx, edx                            # max caller-saved regs for non-leaf (0 unless enabled)
    test r14d, r14d
    jz .Lcf_pool_nonleaf
    # Reuse incoming ABI word count from [rbp - 48]; if > 4, r8/r9 carry params
    cmp dword ptr [rbp - 48], 4
    ja .Lcf_pool_leaf_hi
    lea rbx, [rip + .Lpool_leaf9]
    mov ecx, 9
    jmp .Lcf_alloc_vars
.Lcf_pool_leaf_hi:
    lea rbx, [rip + .Lpool_leaf9_hi]
    mov ecx, 9
    jmp .Lcf_alloc_vars
.Lcf_pool_nonleaf:
    lea rbx, [rip + .Lpool_nonleaf5]
    mov ecx, 5
    cmp r15d, 2             # additive TRE reserves r15 (slot 4) for acc
    jne .Lcf_nl_cl
    mov ecx, 4
    or qword ptr [rip + cg_used_callee_mask], 16 # bit 4 = r15
    jmp .Lcf_alloc_vars
.Lcf_nl_cl:
    test r15d, r15d
    jnz .Lcf_alloc_vars
    # Analyze which variables in this non-leaf function are live across calls
    push rbx
    push rcx
    # Mark all param slots call-live; reuse incoming ABI word count from [rbp - 48]
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rax, qword ptr [rax + NODE_OFF_A]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcf_pabi
    push rax
    xor edi, edi
    call cg_mark_var_cl
    pop rax
.Lcf_pabi:
    cmp rax, -1; je .Lcf_pabi_done
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_mark_var_cl
    pop rax
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcf_pabi
.Lcf_pabi_done:
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    xor esi, esi
    call cg_walk_call_live
    mov edx, 4                              # r10, r11, r8, r9 available when abi_params <= 4
    cmp dword ptr [rbp - 48], 4
    jbe 2f
    mov edx, 2                              # only r10, r11 when r8/r9 carry incoming params
2:  pop rcx
    pop rbx

.Lcf_alloc_vars:
    # Mark every referenced variable and accumulate loop-depth weights; dead 0-read vars get 0 regs/stack
    push rbx; push rcx; push rdx
    mov qword ptr [rip + cg_range_depth], 0
    mov qword ptr [rip + cg_body_calls], 0
    mov qword ptr [rip + cg_has_addr], 0
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    mov rcx, qword ptr [rip + cg_var_read]
    mov r8, qword ptr [rip + cg_var_is_param]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 9f
    mov byte ptr [rcx], 1
    mov byte ptr [r8], 1
9:  # Keep params forced-live only for TRE / parallel-slice-DC functions; normal functions drop dead params
    xor r9d, r9d
    test r15d, r15d; jnz 10f
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC; jz 1f
10: mov r9d, 1
1:  cmp rbx, -1; je 2f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 3f
    mov byte ptr [r8 + rax], 1
    test r9d, r9d; jz 11f
    mov byte ptr [rcx + rax], 1
11: movzx edx, byte ptr [rbx + NODE_OFF_TYPE]
    cmp edx, TY_SLICE_BASE; jb 3f
    cmp edx, TY_ARRAY_BASE; jae 3f
    inc eax; cmp eax, CG_MAX_VARS; jae 3f
    mov byte ptr [r8 + rax], 1
    test r9d, r9d; jz 3f
    mov byte ptr [rcx + rax], 1
3:  movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, 1
    call cg_mark_var_reads
    pop rdx; pop rcx; pop rbx

    # Pass 1: assign fixed arrays to stack, dead vars to -0x1000000, collect live scalars in cg_var_order
    push rdx                                # [rsp + 8] = max_caller (non-leaf caller-saved quota)
    push 0                                  # [rsp + 0] = next caller-saved reg index
    xor r8d, r8d                            # var_id
    xor r9d, r9d                            # spill_bytes
    xor r11d, r11d                          # live_cnt
    mov r10, qword ptr [rip + cg_var_loc]
    mov esi, dword ptr [r12 + FN_OFF_VMETA]
    shl rsi, 2
    add rsi, qword ptr [rip + g_var_meta]
    mov qword ptr [rip + cg_cur_vmeta], rsi
.Lcf_av_scan:
    cmp r8d, r13d; jae .Lcf_av_sort
    cmp r8d, CG_MAX_VARS; jae .Lcf_av_type
    # Give each proven local read its own Vec<u8> header. Its temporary
    # result ID is distinct from the binding, even inside nested loops.
    mov rdi, qword ptr [rip + cg_read_buf]
    mov eax, dword ptr [rdi + r8 * 4]
    test eax, eax; jle 11f
    mov dword ptr [rdi + r8 * 4], 0
    add r9d, 24
    mov edx, r9d
    neg edx
    mov dword ptr [rdi + rax * 4 - 4], edx
    mov qword ptr [rip + cg_cur_fn_has_drop], 1
11: mov rdi, qword ptr [rip + cg_wrap_buf]
    cmp dword ptr [rdi + r8 * 4], 0; jle 12f
    add r9d, 40                             # 24B Vec<u8> at off + 16B Result at off+24
    mov edx, r9d
    neg edx
    mov dword ptr [rdi + r8 * 4], edx
    mov qword ptr [rip + cg_cur_fn_has_drop], 1
12: mov rdi, qword ptr [rip + cg_case_buf]
    cmp dword ptr [rdi + r8 * 4], 0; jle 1f
    mov rax, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rax + r8], 0; jne 13f
    mov rax, qword ptr [rip + cg_var_read]
    cmp byte ptr [rax + r8], 0; je 13f
    add r9d, 24                             # 24B Vec<u8> scratch buffer (freed/recycled on epilogue)
    mov edx, r9d
    neg edx
    mov dword ptr [rdi + r8 * 4], edx
    mov qword ptr [rip + cg_cur_fn_has_drop], 1
    jmp 1f
13: mov dword ptr [rdi + r8 * 4], 0
1:  mov rdi, qword ptr [rip + cg_local_len]
    cmp dword ptr [rdi + r8 * 4], 0; je 2f
    mov rax, qword ptr [rip + cg_var_addr]
    mov dword ptr [rdi + r8 * 4], 0
    cmp byte ptr [rax + r8], 0; jne 2f
    add r9d, 16
    mov edx, r9d
    neg edx
    mov dword ptr [rdi + r8 * 4], edx
2:
.Lcf_av_type:
    push rcx
    mov edi, r8d
    call cg_var_agg_size
    test eax, eax
    jz .Lcf_av_sc_pop
    # Non-owned, non-param, non-address-taken local aggregates share stack slots across disjoint blocks (#723).
    cmp r8d, CG_MAX_VARS; jae .Lcf_av_agg_perm
    mov rdi, qword ptr [rip + cg_var_is_param]
    cmp byte ptr [rdi + r8], 0; jne .Lcf_av_agg_perm
    mov rdi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rdi + r8], 0; jne .Lcf_av_agg_perm
    push rax
    mov edi, r8d
    call cg_var_is_owned
    test eax, eax
    pop rax
    jnz .Lcf_av_agg_perm
    pop rcx
    mov dword ptr [r10 + r8 * 4], 0x7FFFFFFF
    jmp .Lcf_av_sc_next
.Lcf_av_agg_perm:
    pop rcx
    add r9d, eax
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_sc_next
.Lcf_av_sc_pop:
    pop rcx
.Lcf_av_sc_chk:
    # Variables outside the optimizer's tables always get a stack slot.
    cmp r8d, CG_MAX_VARS
    jae .Lcf_av_stack
    mov rdi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rdi + r8], 0
    je 3f
.Lcf_av_stack:
    add r9d, 8
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_sc_next
3:  mov rdi, qword ptr [rip + cg_var_read]
    cmp byte ptr [rdi + r8], 0
    jne 4f
    mov dword ptr [r10 + r8 * 4], -0x1000000
    jmp .Lcf_av_sc_next
4:  mov rdi, qword ptr [rip + cg_var_order]
    mov word ptr [rdi + r11 * 2], r8w
    inc r11d
.Lcf_av_sc_next:
    inc r8d
    jmp .Lcf_av_scan

.Lcf_av_sort:
    # Assign stack slots for deferred block-scoped local aggregates with high-water mark reuse (#723).
    push rcx
    push r11
    push r9                                 # [rsp] = max_off
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, r9d
    mov rdx, rsp
    call cg_layout_agg_block
    pop r9                                  # r9d = max_off across all blocks
    # Safety fallback: any deferred aggregate not declared via NODE_LET gets a permanent slot.
    mov r10, qword ptr [rip + cg_var_loc]
    xor r8d, r8d
1:  cmp r8d, r13d; jae 2f
    cmp dword ptr [r10 + r8 * 4], 0x7FFFFFFF; jne 3f
    mov edi, r8d
    call cg_var_agg_size
    add r9d, eax
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
3:  inc r8d
    jmp 1b
2:  pop r11
    pop rcx
    # Stable insertion-sort cg_var_order[0..r11d-1] by cg_var_weight[v] descending (normal fns)
    test r15d, r15d; jnz .Lcf_av_assign
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC; jnz .Lcf_av_assign
    cmp r11d, 2; jb .Lcf_av_assign
    mov rdi, qword ptr [rip + cg_var_order]
    mov rsi, qword ptr [rip + cg_var_weight]
    mov r8d, 1                              # i = 1
.Lcf_is_out:
    cmp r8d, r11d; jae .Lcf_av_assign
    movzx eax, word ptr [rdi + r8 * 2]      # key_var
    mov edx, dword ptr [rsi + rax * 4]      # key_w
    push r8
.Lcf_is_in:
    test r8d, r8d; jz .Lcf_is_ins
    movzx r10d, word ptr [rdi + r8 * 2 - 2] # prev_var
    cmp dword ptr [rsi + r10 * 4], edx
    jae .Lcf_is_ins                         # stable: stop when prev_w >= key_w
    mov word ptr [rdi + r8 * 2], r10w
    dec r8d
    jmp .Lcf_is_in
.Lcf_is_ins:
    mov word ptr [rdi + r8 * 2], ax
    pop r8
    inc r8d
    jmp .Lcf_is_out

.Lcf_av_assign:
    # Pass 2: assign hottest live scalars first to hardware registers
    # For .Lpool_leaf9_hi (abi_params > 4), give locals r8/r9 (slots 7..8) first so the 7
    # param-safe slots (0..6: r10,r11,rbx,r12..r15) stay available for hot slice/scalar params
    push 0                                  # [rsp + 8] = leaf_hi local-only count (0..2)
    push r11                                # [rsp + 0] = live_cnt, +16 = caller_idx, +24 = max_caller
    xor r11d, r11d                          # next primary pool reg index
    xor esi, esi                            # order_idx k = 0..live_cnt-1
    mov r10, qword ptr [rip + cg_var_loc]
.Lcf_av_loop:
    cmp rsi, qword ptr [rsp + 0]
    jae .Lcf_av_done2
    mov rdi, qword ptr [rip + cg_var_order]
    movzx r8d, word ptr [rdi + rsi * 2]     # var_id
    # Sibling range counters have disjoint lexical lifetimes. In a leaf
    # function they also have identical register constraints. Never share
    # counters whose address escapes or counters at different depths.
    lea rdi, [rip + .Lpool_leaf9]
    cmp rbx, rdi; jne .Lcf_av_caller
    mov rdi, qword ptr [rip + cg_range_level]
    movzx edx, byte ptr [rdi + r8]
    test edx, edx; jz .Lcf_av_caller
    mov rdi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rdi + r8], 0; jne .Lcf_av_caller
    lea rdi, [rip + cg_range_reg]
    movzx eax, byte ptr [rdi + rdx]
    test eax, eax; jnz 1f
    cmp r11d, ecx; jae .Lcf_av_spill
    movzx eax, byte ptr [rbx + r11]
    inc eax
    mov byte ptr [rdi + rdx], al
    jmp .Lcf_av_norm
1:  dec eax
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_next
.Lcf_av_caller:
    # Non-leaf caller-saved fast path: if var is NOT live across any call (0 or 2), assign r10/r11/r8/r9!
    mov rax, qword ptr [rsp + 24]           # max_caller
    test eax, eax
    jz .Lcf_av_primary
    mov rdi, qword ptr [rip + cg_var_call_live]
    cmp byte ptr [rdi + r8], 1
    je .Lcf_av_primary
    mov rdx, qword ptr [rsp + 16]           # caller_idx
    cmp edx, eax
    jae .Lcf_av_primary
    lea rdi, [rip + .Lpool_caller4]
    movzx eax, byte ptr [rdi + rdx]
    inc qword ptr [rsp + 16]
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_next
.Lcf_av_primary:
    lea rdi, [rip + .Lpool_leaf9_hi]
    cmp rbx, rdi; jne .Lcf_av_norm
    mov rdi, qword ptr [rip + cg_var_is_param]
    cmp byte ptr [rdi + r8], 0; jne .Lcf_av_hi_param
    mov rax, qword ptr [rsp + 8]            # leaf_hi local-only count (0 -> r8(2), 1 -> r9(3))
    cmp eax, 2; jae .Lcf_av_hi_param
    inc qword ptr [rsp + 8]
    add eax, 2                              # reg_id 2 (r8) or 3 (r9), caller-saved
    mov dword ptr [r10 + r8 * 4], eax
    jmp .Lcf_av_next
.Lcf_av_hi_param:
    cmp r11d, 7; jae .Lcf_av_spill          # param-safe slots 0..6 only
    jmp 5f
.Lcf_av_norm:
    cmp r11d, ecx
    jae .Lcf_av_spill
5:  movzx eax, byte ptr [rbx + r11]
    inc r11d
    mov dword ptr [r10 + r8 * 4], eax
    cmp eax, 4
    jb .Lcf_av_next
    sub eax, 4
    mov rdx, 1
    push rcx
    mov ecx, eax
    shl rdx, cl
    pop rcx
    or qword ptr [rip + cg_used_callee_mask], rdx
    jmp .Lcf_av_next
.Lcf_av_spill:
    add r9d, 8
    mov eax, r9d
    neg eax
    mov dword ptr [r10 + r8 * 4], eax
.Lcf_av_next:
    inc esi
    jmp .Lcf_av_loop

.Lcf_av_done2:
    add rsp, 16
.Lcf_av_done:
    add rsp, 16
    # Shrink-wrap early base-case exit for non-leaf functions (eliminates pushes on base calls)
    mov qword ptr [rip + cg_sw_done], 0
    test r14d, r14d
    jnz .Lcf_do_pushes
    # Early guards assume Luma registers and full-width arguments. C
    # parameters must first be normalized or copied from XMM registers.
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_EXPORT_C
    jnz .Lcf_do_pushes
    cmp qword ptr [rip + cg_has_frame], 0
    jne .Lcf_do_pushes
    cmp qword ptr [rip + cg_cur_nparams], 1
    jb .Lcf_do_pushes
    push r9
    mov rax, qword ptr [rip + cg_cur_fn_node]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    push rdi
    call cg_try_emit_shrinkwrap
    pop rdi
    cmp r13d, 1
    jne 1f
    call cg_inl_check
1:  cmp qword ptr [rip + cg_sw_done], 0
    jne 2f
    mov rdi, r12
    call cg_emit_entry_guard
    test r15d, r15d
    jnz 2f
    mov rdi, r12
    call cg_try_emit_void_sw
2:  pop r9

.Lcf_do_pushes:
    # Count pushed callee-saved regs (r10d)
    xor r10d, r10d
    xor ebx, ebx
.Lcf_push_loop:
    cmp ebx, 5
    jae .Lcf_after_pushes
    mov rax, qword ptr [rip + cg_used_callee_mask]
    bt rax, rbx
    jnc .Lcf_push_next
    push r9
    push r10
    lea edi, [ebx + 4]
    call emit_push_reg
    pop r10
    pop r9
    inc r10d
.Lcf_push_next:
    inc ebx
    jmp .Lcf_push_loop

.Lcf_after_pushes:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    jz .Lcf_frame
    cmp qword ptr [rip + cg_str_may_change], 0
    jne .Lcf_frame
    add r9d, 32
    mov eax, r9d
    neg eax
    mov dword ptr [rip + cg_str_cache_off], eax
.Lcf_frame:
    cmp qword ptr [rip + cg_str_mark_slots], 0
    je 1f
    lea eax, [r9 + 24]
    neg eax
    mov dword ptr [rip + cg_str_mark_off], eax
    imul eax, dword ptr [rip + cg_str_mark_slots], 24
    add r9d, eax
1:
    # Catch handlers also need a fixed base when all locals fit in registers.
    test r9d, r9d
    jnz .Lcf_need_frame
    cmp qword ptr [rip + cg_has_frame], 0
    jz .Lcf_no_frame
.Lcf_need_frame:
    mov qword ptr [rip + cg_has_frame], 1
    # push rbp (55); mov rbp, rsp (48 89 E5)
    push r9
    push r10
    mov edi, 0xE5894855; call emit_u32
    pop r10
    pop r9
    inc r10d                # include push rbp in push count
    lea eax, [r10d + 1]
    shl eax, 3
    mov qword ptr [rip + cg_spill_param_base], rax # [rbp + (r10d+1)*8] = caller stack arg 0
    # Align sub rsp so rsp % 16 == 0 (call pushed 8, so odd pushes => already aligned)
    add r9d, 15
    and r9d, -16
    test r10d, 1
    jnz .Lcf_sub_emit
    add r9d, 8
.Lcf_sub_emit:
    mov qword ptr [rip + cg_frame_bytes], r9
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lcf_sub_direct
    cmp r9d, 4096
    jb .Lcf_sub_direct
    # Windows x64 stack guard probe (touch every 4096-byte page)
    mov edi, 0xB8; call emit_u8; mov edi, r9d; call emit_u32
    movabs rdi, 0xF600001000EC8148; call emit_u64; movabs rdi, 0x10002D002404; call emit_u64; movabs rdi, 0x48E973000010003D; call emit_u64; mov edi, 0xC429; call emit_u16
    jmp .Lcf_params
.Lcf_sub_direct:
    mov edi, 0xEC8148; call emit_u24
    mov edi, r9d;  call emit_u32
    jmp .Lcf_params

.Lcf_no_frame:
    # If non-leaf and even number of pushes (rsp % 16 == 8), align stack with sub rsp, 8
    test r14d, r14d
    jnz .Lcf_params
    test r10d, 1
    jnz .Lcf_params
    mov qword ptr [rip + cg_pad_rsp], 1
    mov edi, 0x8EC8348; call emit_u32

.Lcf_params:
    call cg_clear_str_cache
.Lcf_copy_params:
    # Copy incoming SysV ABI params (rdi, rsi, rdx, rcx, r8, r9) into their variables;
    # a slice parameter arrives as (pointer, length) in two consecutive registers
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # param node idx
    mov r13d, dword ptr [rip + cg_spill_param_base]
    xor ebx, ebx                            # int ABI register index 0..5
    xor r15d, r15d                          # xmm ABI register index 0..7 (for export "C")
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcf_ploop
    xor edi, edi
    xor esi, esi
    call cg_copy_abi_param
    mov ebx, 1

.Lcf_ploop:
    cmp r14, -1
    je .Lcf_tre_init
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    push rax
    # export "C" receives f32/f64 parameters in xmm0..xmm7 per System V ABI
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXPORT_C
    jz .Lcf_ploop_int
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_F32; je .Lcf_ploop_xmm
    cmp ecx, TY_F64; je .Lcf_ploop_xmm
    cmp ecx, TY_BOOL; je .Lcf_ploop_narrow
    sub ecx, TY_I8
    cmp ecx, TY_U32 - TY_I8; ja .Lcf_ploop_int
.Lcf_ploop_narrow:
    # System V C callers need only supply the declared low bits. In
    # particular, a negative short in edi can have a zero high dword.
    # Normalize before using the value as a full-width Luma integer.
    cmp ebx, 6
    jae .Lcf_ploop_spill
    call .Lcf_param_loc
    cmp eax, -0x1000000
    je .Lcf_ploop_w1_done
    lea rax, [rip + .Labi_hw]
    movzx edi, byte ptr [rax + rbx]
    call cg_rax_from_hw
    jmp .Lcf_ploop_rax
.Lcf_ploop_xmm:
    cmp r15d, 8; jae .Lcf_xmm_spill
    call .Lcf_param_loc
    cmp eax, -0x1000000
    je .Lcf_xmm_done
    # movq rax, xmm<r15d> (66 48 0F 7E /r); an f32 is the low half only: movd eax, xmm<r15d>
    mov rax, qword ptr [rsp]
    cmp byte ptr [rax + NODE_OFF_TYPE], TY_F32
    mov edi, 0x7E0F4866
    jne 2f
    mov edi, 0x7E0F66; call emit_u24
    jmp 3f
2:  call emit_u32
3:
    mov edi, r15d; shl edi, 3; or edi, 0xC0; call emit_u8
.Lcf_xmm_store:
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_store_var_rax
.Lcf_xmm_done:
    inc r15d
    jmp .Lcf_pnext
.Lcf_xmm_spill:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call .Lcf_load_spill
    test eax, eax
    jz .Lcf_xmm_done
    jmp .Lcf_xmm_store
.Lcf_ploop_int:
    cmp ebx, 6
    jae .Lcf_ploop_spill
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov esi, ebx
    call cg_copy_abi_param
    jmp .Lcf_ploop_w1_done
.Lcf_ploop_spill:
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call .Lcf_load_spill
    test eax, eax
    jz .Lcf_ploop_w1_done
.Lcf_ploop_rax:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXPORT_C
    jz 1f
    mov rax, qword ptr [rsp]
    movzx eax, byte ptr [rax + NODE_OFF_TYPE]
    call cg_narrow_rax
1:  mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_store_var_rax
.Lcf_ploop_w1_done:
    inc ebx
    mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE
    jb .Lcf_pnext
    cmp ecx, TY_ARRAY_BASE
    jae .Lcf_pnext
    cmp ebx, 6
    jae .Lcf_ploop_sl_spill
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    mov esi, ebx
    call cg_copy_abi_param
    jmp .Lcf_ploop_sl_done
.Lcf_ploop_sl_spill:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call .Lcf_load_spill
    test eax, eax
    jz .Lcf_ploop_sl_done
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_store_var_rax
.Lcf_ploop_sl_done:
    inc ebx
.Lcf_pnext:
    pop rax
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcf_ploop

# The parameter node is on top of the caller's stack -> eax = its place, -0x1000000 if unused
.Lcf_param_loc:
    mov rax, qword ptr [rsp + 8]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    jmp cg_get_var_loc

# Integer and XMM registers run out independently, but their stack slots
# are interleaved in source order. Consume a slot even for an unused word.
# edi = variable id, r13d = next rbp offset -> eax = 1 if a load was emitted, 0 if unused.
.Lcf_load_spill:
    add r13d, 8
    call cg_get_var_loc
    cmp eax, -0x1000000
    je 1f
    mov edi, 0x858B48; call emit_u24
    lea edi, [r13d - 8]; call emit_u32
    mov eax, 1
    ret
1:  xor eax, eax
    ret

.Lcf_tre_init:
    mov r13, qword ptr [rip + cg_cur_fn_node]
    # Zero-initialize owned local Vec<T>/StringBuilder {ptr, len, cap} slots so early returns are safe
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0
    je .Lcf_zvec_done
    mov edi, 0xC031; call emit_u16  # xor eax, eax
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor ebx, ebx
2:  cmp ebx, r14d
    jae .Lcf_zvec_done
    cmp ebx, CG_MAX_VARS
    jae .Lcf_check_owned
    mov rcx, qword ptr [rip + cg_wrap_buf]
    mov r15d, dword ptr [rcx + rbx * 4]
    test r15d, r15d; jns 20f
    call emit_store_slot
    mov edi, r15d; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 8]; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 16]; call emit_u32
20: mov rcx, qword ptr [rip + cg_case_buf]
    mov r15d, dword ptr [rcx + rbx * 4]
    test r15d, r15d; jns 21f
    call emit_store_slot
    mov edi, r15d; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 8]; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 16]; call emit_u32
21: mov rcx, qword ptr [rip + cg_read_buf]
    mov r15d, dword ptr [rcx + rbx * 4]
    test r15d, r15d; js .Lcf_zero_slot
.Lcf_check_owned:
    mov edi, ebx
    call cg_var_is_owned
    test eax, eax
    jz 3f
    mov edi, ebx
    call cg_get_var_loc
    mov r15d, eax
.Lcf_zero_slot:
    call emit_store_slot
    mov edi, r15d; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 8]; call emit_u32
    call emit_store_slot
    lea edi, [r15d + 16]; call emit_u32
3:  inc ebx
    jmp 2b
.Lcf_zvec_done:
    # Function-scope string arena mark (outermost slot 0) for non-string-returning helpers (#223)
    cmp qword ptr [rip + cg_str_active], 0
    je 1f
    xor edi, edi
    call cg_emit_str_scope_op
1:
    # If additive TRE: zero accumulator r15 (xor r15d, r15d)
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcf_tre_label
    mov edi, TRE_ACC_REG
    xor esi, esi
    call emit_mov_reg_imm64

.Lcf_tre_label:
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_fn_tre_top], rax

    # Detect void self-tail-calls and backend direct self-tail-calls (e.g. f64 return, #622)
    cmp qword ptr [rip + cg_str_active], 0
    jne 10f
    cmp qword ptr [rip + cg_cur_fn_has_drop], 0
    jne 10f
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    jne 10f
    cmp qword ptr [rip + cg_sw_done], 0
    jne 10f
    cmp dword ptr [rbp - 48], 6
    ja 10f
    cmp qword ptr [rip + cg_void_sw_done], 0
    je 9f
    mov edi, dword ptr [rip + cg_void_sw_a]; call cg_get_var_loc
    test eax, eax; js 10f
    mov edi, dword ptr [rip + cg_void_sw_b]; call cg_get_var_loc
    test eax, eax; js 10f
9:  mov rdi, r12
    call cg_find_void_tail_stmt
    mov qword ptr [rip + cg_tail_void_stmt], rax
    cmp qword ptr [rip + cg_void_sw_done], 0
    jne 10f
    cmp qword ptr [rip + cg_cur_seq_off], -1
    jne 10f
    cmp dword ptr [r12 + FN_OFF_RET_TYPE], TY_VOID
    je 10f
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz 10f
    mov qword ptr [rip + cg_tail_direct_ok], 1
10:

    # Emit function body. A tail-recursive body that starts with `if (c) { return ...; }`
    # loops back past that test when c is false, so each iteration tests c once.
    mov qword ptr [rip + cg_tre_rot_off], -1
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    mov rax, qword ptr [rip + cg_cur_tre_kind]
    or rax, qword ptr [rip + cg_sw_done]
    jz .Lcf_body
    cmp rdi, -1
    je .Lcf_body
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rdi + NODE_OFF_A]   # first statement
    cmp rbx, -1
    je .Lcf_body_reload
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF
    jne .Lcf_body_reload
    cmp qword ptr [rax + NODE_OFF_C], -1
    jne .Lcf_body_reload
    push rax
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call cg_block_exits
    pop rcx
    pop rcx
    test eax, eax
    jz .Lcf_body_reload
    mov rax, qword ptr [rcx + NODE_OFF_A]
    mov qword ptr [rip + cg_tre_rot_cond], rax
    cmp qword ptr [rip + cg_sw_done], 0
    je 1f
    # c was already found false before the prologue: the loop starts right here, and the if's
    # body goes after the first loop-back test
    mov rax, qword ptr [rcx + NODE_OFF_B]
    mov qword ptr [rip + cg_tre_rot_blk], rax
    mov qword ptr [rip + cg_tre_rot_then], -1
    mov rdi, qword ptr [rip + cg_tre_rot_cond]
    mov esi, 1
    call cg_fact_cond
    cmp qword ptr [rip + cg_cur_tre_kind], 0
    je 2f
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    jmp 2f
1:  mov rdi, rbx
    call cg_emit_stmt
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_tre_rot_off], rax
    mov rax, qword ptr [rip + cg_if_then_off]
    mov qword ptr [rip + cg_tre_rot_then], rax
2:    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_stmts
    jmp .Lcf_body_done
.Lcf_body_reload:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
.Lcf_body:
    cmp qword ptr [rip + cg_void_sw_done], 0
    je .Lcf_body_plain
    cmp rdi, -1; je .Lcf_body_plain
    # Mode 1: `if (a cmp b) return;` already checked before prologue -> skip stmt 0!
    # Mode 2: single wrapping `if (a cmp b) { body }` already checked before prologue -> enter then-block!
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Lcf_body_plain
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp qword ptr [rip + cg_void_sw_done], 2
    je .Lcf_body_vsw_wrap
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_fn_tre_top], rax
    call cg_emit_stmts
    jmp .Lcf_body_done
.Lcf_body_vsw_wrap:
    mov rdi, qword ptr [rax + NODE_OFF_B]
    cmp rdi, -1; je .Lcf_body_done
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rip + cg_fn_tre_top], rax
    call cg_emit_stmts
    jmp .Lcf_body_done
.Lcf_body_plain:
    call cg_emit_block
.Lcf_body_done:
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call cg_block_exits
    test eax, eax
    jnz .Lcf_no_fall

    # Implicit fall-through return 0 (+ acc if additive TRE)
    cmp qword ptr [rip + cg_cur_tre_kind], 2
    jne .Lcf_fall_zero
    mov edi, 0x8B
    mov esi, TRE_ACC_REG
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lcf_fall_epi
.Lcf_fall_zero:
    mov edi, 0xC031; call emit_u16
.Lcf_fall_epi:
    call cg_emit_epilogue
.Lcf_no_fall:
    # Share simple boolean returns outside the hot path of a loop.
    xor ebx, ebx
1:  lea rcx, [rip + cg_loop_bool_ret]
    mov rdi, qword ptr [rcx + rbx * 8]
    test rdi, rdi; jz 2f
    call cg_patch_guard
    mov edi, ebx
    call emit_load_imm_rax
    call cg_emit_epilogue
2:  inc ebx
    cmp ebx, 2; jb 1b
    # Emit shared drop epilogue once and patch all return jumps to it (#634)
    mov rbx, qword ptr [rip + cg_epi_head]
    test rbx, rbx
    jz .Lcf_no_shared_epi
    mov qword ptr [rip + cg_epi_head], 0
    lea rax, [rbx + 4]
    cmp rax, qword ptr [rip + g_code_len]
    jne .Lcf_epi_patch
    mov rdx, qword ptr [rip + g_code_buf]
    mov ebx, dword ptr [rdx + rbx]
    sub qword ptr [rip + g_code_len], 5
.Lcf_epi_patch:
    test rbx, rbx
    jz .Lcf_epi_emit
    mov edi, ebx
    call cg_patch_guard
.Lcf_epi_emit:
    call cg_emit_drop_epilogue
.Lcf_no_shared_epi:
    mov qword ptr [rip + cg_str_active], 0
    call cg_flush_traps

    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Block & Statement Codegen
# Blocks keep the facts learned inside them: each construct that branches undoes its own
cg_emit_block:
    cmp rdi, -1
    je 1f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp cg_emit_stmts
1:  ret

# cg_same_step_assign(rdi=stmt1_idx, rsi=stmt2_idx) -> eax=1 if both are identical `v = v +/- imm`
cg_same_step_assign:
    cmp rdi, -1; je 9f
    cmp rsi, -1; je 9f
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, rsi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne 9f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_ASSIGN; jne 9f
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, dword ptr [rcx + NODE_OFF_SYM]; jne 9f
    mov r8, qword ptr [rax + NODE_OFF_A]
    mov r9, qword ptr [rcx + NODE_OFF_A]
    cmp r8, -1; je 9f
    cmp r9, -1; je 9f
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne 9f
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne 9f
    mov eax, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp eax, dword ptr [r9 + NODE_OFF_EXTRA]; jne 9f
    cmp eax, TOK_PLUS; je 1f
    cmp eax, TOK_MINUS; jne 9f
1:  mov r10, qword ptr [r8 + NODE_OFF_A]
    mov r11, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je 9f
    cmp r11, -1; je 9f
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [r10 + NODE_OFF_SYM], edx; jne 9f
    cmp dword ptr [r11 + NODE_OFF_SYM], edx; jne 9f
    mov r10, qword ptr [r8 + NODE_OFF_B]
    mov r11, qword ptr [r9 + NODE_OFF_B]
    cmp r10, -1; je 9f
    cmp r11, -1; je 9f
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne 9f
    mov rax, qword ptr [r10 + NODE_OFF_A]
    cmp rax, qword ptr [r11 + NODE_OFF_A]; jne 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# cg_counter_imm(rdi=index assignment) -> eax=1, edx=sign-extended
# imm8 for a local i64 array. Slices, vectors and narrow types stay generic.
cg_counter_imm:
    xor eax, eax
    cmp byte ptr [rdi + NODE_OFF_AUX], TY_ARRAY_BASE + TY_I64; jne 9f
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_I64; jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 9f
    movsx rdx, byte ptr [rcx + NODE_OFF_A]
    cmp rdx, qword ptr [rcx + NODE_OFF_A]
    sete al
9:  ret

# Fuse adjacent a[i] +/-= literal and let x = a[i]. Only a direct local
# index can be reused. The checked update finishes before either store.
# r12 = first statement, r14 = second. Return eax=0 for normal emission.
cg_try_counter_load:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; je 1f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS; jne 9f
1:  cmp dword ptr [r14 + NODE_OFF_KIND], NODE_LET; jne 9f
    mov rdi, r12; call cg_counter_imm
    test eax, eax; jz 9f
    mov rcx, qword ptr [r14 + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INDEX; jne 9f
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, dword ptr [rcx + NODE_OFF_SYM]; jne 9f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, dword ptr [rcx + NODE_OFF_AUX]; jne 9f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 9f
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, dword ptr [rcx + NODE_OFF_SYM]; jne 9f
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rax], 0; jne 9f
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rax * 4], TY_I64; jne 9f
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    cmp dword ptr [rcx + rdi * 4], TY_I64; jne 9f
    call cg_get_var_loc
    cmp eax, -0x1000000; je 9f
    push rdx
    mov qword ptr [rip + cg_rax_end], -1
    call cg_expr_a
    mov rdi, r12; call cg_set_loc
    mov rdi, r12; call cg_check_fixed_index
    mov edi, 0xC58C8D48; call emit_u32      # lea rcx, [rbp + rax*8 + disp32]
    call cg_sym_loc
    mov edi, eax; call emit_u32
    mov edi, 0x48018B48; call emit_u32      # mov rax, [rcx] + REX.W
    mov edi, 0x83; call emit_u8
    mov edi, 0xC0
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; je 2f
    mov edi, 0xE8
2:  call emit_u8
    pop rdi; call emit_u8
    call cg_jno_trap
    mov edi, 0x18948; call emit_u24  # mov [rcx], rax
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_store_var_rax
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_fact_kill
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# A receive immediately consumed only by .len() needs no persistent
# buffer. Keep the ring helper for escaped results, unknown uses, and
# limits outside the small-stack path. Never substitute the raw byte
# count for the first NUL. r12 and r14 are adjacent statements.
cg_try_recv_len:
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne .Lrl_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT; jnz .Lrl_no
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_LET; jne .Lrl_no
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lrl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lrl_no
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_NET_RECV; jne .Lrl_no
    mov rcx, qword ptr [r14 + NODE_OFF_A]
    cmp rcx, -1; je .Lrl_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_LEN; je 1f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_METHOD; jne .Lrl_no
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .Lrl_no
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lrl_no
1:  mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, dword ptr [rcx + NODE_OFF_SYM]; jne .Lrl_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdx], 0; jne .Lrl_no
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rdi * 4], TY_I64; jne .Lrl_no
    cmp dword ptr [rcx + rdx * 4], TY_STR; jne .Lrl_no
    call cg_get_var_loc
    cmp eax, -0x1000000; je .Lrl_no
    movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]
2:  cmp r13, -1; je 3f
    mov rdi, r13
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax; jnz .Lrl_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 2b
3:  mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax
    call cg_emit_recv_len
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_store_var_rax
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_fact_kill
    mov eax, 1
    ret
.Lrl_no:
    xor eax, eax
    ret

# rdi = Linux net.recv call consumed only by .len(). Evaluate arguments
# once in source order. A known small limit needs no receive ring at all.
cg_emit_recv_len:
    push r12
    mov r12, rdi
    call cg_emit_net_args
    mov r12, rax
    mov edi, BUILTIN_NET_RECV; call cg_emit_recv_probes
    mov rax, r12; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 1f
    mov rax, qword ptr [rax + NODE_OFF_A]
    dec rax
    cmp rax, 63; jb .Lrl_short_emit
    cmp rax, 4095; jbe 2f
1:  lea rdi, [rip + .Lrl_read]; mov esi, .Lrl_call - .Lrl_read; call emit_bytes
    mov edi, HELPER_NET_RECV; mov esi, HBIT_NET_RECV; call emit_call_helper
    lea rdi, [rip + .Lrl_after]; mov esi, .Lrl_len - .Lrl_after; call emit_bytes
    mov edi, HELPER_STR_LEN; call cg_helper_direct
    lea rdi, [rip + .Lrl_skip]; mov esi, .Lrl_small - .Lrl_skip; call emit_bytes
2:  lea rdi, [rip + .Lrl_small]; mov esi, .Lrl_end - .Lrl_small; call emit_bytes
    mov edi, .Lrl_end - .Lrl_sys; call cg_patch_tcp_read
    pop r12
    ret

# A literal limit below 64 can never need the full-block loop.
.Lrl_short_emit:
    lea rdi, [rip + .Lrl_short_small]; mov esi, .Lrl_short_end - .Lrl_short_small; call emit_bytes
    mov edi, .Lrl_short_end - .Lrl_short_sys; call cg_patch_tcp_read
    pop r12
    ret

.Lrl_read:
    lea rdx, [rsi - 1]
    cmp rdx, 4095
    jbe .Lrl_small
.Lrl_call:
    .byte 0xE8; .long 0
.Lrl_after:
    mov rdi, rax
.Lrl_len:
    .byte 0xE8; .long 0
.Lrl_skip:
    jmp .Lrl_end
.macro X64_RECV_LEN prefix, full_blocks
.L\prefix\()_small:
    # Round the reservation up so even the last SSE load is in bounds.
    # Both the read syscall and the optional probe helper preserve rdx.
    mov edx, esi
    add esi, 15
    and esi, -16
    sub rsp, rsi
    mov rsi, rsp
.L\prefix\()_sys:
    xor rax, rax
    syscall
    add edx, 15
    and edx, -16
    test rax, rax
    jle 3f
    # Clamp the first NUL offset to the byte count on short reads.
    xor edi, edi
    pxor xmm0, xmm0
    .if \full_blocks
    # A zero anywhere in a full 64-byte block makes a lane minimum zero.
    # Only rescan that block or the final fragment for the first NUL.
    cmp eax, 64
    jb 1f
    lea esi, [rax - 64]
5:  movdqu xmm1, xmmword ptr [rsp + rdi]
    movdqu xmm2, xmmword ptr [rsp + rdi + 16]
    pminub xmm1, xmm2
    movdqu xmm2, xmmword ptr [rsp + rdi + 32]
    movdqu xmm3, xmmword ptr [rsp + rdi + 48]
    pminub xmm2, xmm3
    pminub xmm1, xmm2
    pcmpeqb xmm1, xmm0
    pmovmskb ecx, xmm1
    test ecx, ecx
    jnz 1f
    add edi, 64
    cmp edi, esi
    jbe 5b
    cmp edi, eax
    jae 4f
    .endif
1:  movdqu xmm1, xmmword ptr [rsp + rdi]
    pcmpeqb xmm1, xmm0
    pmovmskb ecx, xmm1
    test ecx, ecx
    jnz 2f
    add edi, 16
    cmp edi, eax
    jb 1b
    jmp 4f
2:  bsf ecx, ecx
    add ecx, edi
    cmp ecx, eax
    cmovb eax, ecx
    jmp 4f
3:  xor eax, eax
4:  add rsp, rdx
.L\prefix\()_end:
.endm
X64_RECV_LEN rl, 1
X64_RECV_LEN rl_short, 0

# cg_try_divmod_pair(r12, r14 = adjacent declarations) -> eax = 1 if fused.
# div and idiv leave both results in registers. Only pair local integer
# variables with identical operands to avoid reordering effects or traps.
cg_try_divmod_pair:
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_LET
    jne .Ldmp_no
    cmp qword ptr [rip + cg_par_acc_id], -1
    jne .Ldmp_no
    mov r8, qword ptr [r12 + NODE_OFF_A]
    mov r9, qword ptr [r14 + NODE_OFF_A]
    cmp r8, -1; je .Ldmp_no
    cmp r9, -1; je .Ldmp_no
    mov r10, qword ptr [rip + g_nodes]
    shl r8, NODE_SHIFT
    add r8, r10
    shl r9, NODE_SHIFT
    add r9, r10
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ldmp_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ldmp_no
    mov eax, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp eax, TOK_SLASH; je 1f
    cmp eax, TOK_PERCENT; jne .Ldmp_no
1:  mov ecx, TOK_SLASH + TOK_PERCENT
    sub ecx, eax
    cmp dword ptr [r9 + NODE_OFF_EXTRA], ecx
    jne .Ldmp_no
    mov r11d, dword ptr [r8 + NODE_OFF_AUX]
    cmp r11d, dword ptr [r9 + NODE_OFF_AUX]; jne .Ldmp_no
    cmp r11d, TY_I64; je 1f
    cmp r11d, TY_U64; jne .Ldmp_no
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r14 + NODE_OFF_SYM]
    cmp edi, esi; je .Ldmp_no
    mov rdx, qword ptr [rip + cg_var_loc]
    cmp edi, CG_MAX_VARS; jae .Ldmp_no
    cmp esi, CG_MAX_VARS; jae .Ldmp_no
    cmp dword ptr [rdx + rdi * 4], -0x1000000; je .Ldmp_no
    cmp dword ptr [rdx + rsi * 4], -0x1000000; je .Ldmp_no
    mov rdx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rdx + rdi * 4], r11d; jne .Ldmp_no
    cmp dword ptr [rdx + rsi * 4], r11d; jne .Ldmp_no
    mov ecx, NODE_OFF_A
.Ldmp_operand:
    mov rax, qword ptr [r8 + rcx]
    mov rdi, qword ptr [r9 + rcx]
    shl rax, NODE_SHIFT
    shl rdi, NODE_SHIFT
    add rax, r10
    add rdi, r10
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ldmp_no
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Ldmp_no
    mov eax, dword ptr [rax + NODE_OFF_SYM]
    cmp eax, dword ptr [rdi + NODE_OFF_SYM]; jne .Ldmp_no
    cmp eax, CG_MAX_VARS; jae .Ldmp_no
    cmp dword ptr [rdx + rax * 4], r11d; jne .Ldmp_no
    mov rdi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rdi + rax], 0; jne .Ldmp_no
    cmp ecx, NODE_OFF_B
    je .Ldmp_emit
    mov esi, eax                            # dividend
    mov ecx, NODE_OFF_B
    jmp .Ldmp_operand

.Ldmp_emit:
    push rbx
    push r13
    push r15
    mov rbx, r8                             # first operator owns division by zero
    mov r13d, esi
    mov r15d, r11d
    mov qword ptr [rip + cg_rax_end], -1
    mov edi, eax
    call cg_load_var_rax
    mov edi, 1
    call cg_rax_take                        # divisor in rcx
    mov edi, r13d
    call cg_load_var_rax                    # dividend in rax
    mov rdi, rbx
    call cg_set_loc
    call cg_emit_div0_rcx
    # MIN % -1 succeeds, so in a reversed pair only the following
    # quotient can trigger the overflow diagnostic.
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_SLASH; je 1f
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call cg_set_loc
1:  mov edi, TOK_SLASH
    mov esi, r15d
    call cg_emit_div_rcx
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov r15d, dword ptr [r14 + NODE_OFF_SYM]
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_SLASH
    je 1f
    xchg r13d, r15d
1:  mov edi, r13d
    call cg_store_var_rax
    mov edi, 2
    call cg_rax_from_hw                     # remainder in rdx
    mov edi, r15d
    call cg_store_var_rax
    mov edi, r13d
    call cg_fact_kill
    mov edi, r15d
    call cg_fact_kill
    pop r15
    pop r13
    pop rbx
    mov eax, 1
    ret
.Ldmp_no:
    xor eax, eax
    ret

# cg_is_var_sq(rdi=node_idx, esi=var_id) -> eax=1 if node is `var_id * var_id` (i64)
cg_is_var_sq:
    xor eax, eax
    cmp rdi, -1; je 9f
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne 9f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_STAR; jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], esi; jne 9f
    mov eax, 1
9:  ret

# cg_try_trial_div(rbx=s0_idx, r12=s0_ptr) -> rax = next_stmt_after_s2 (or -1 if not matched)
# Recognizes `let d = 2; while (d * d <= x) { if (x % d == 0) { break; } d += 1; } if (d * d > x) { body }`
# or the equivalent `while (d * d <= x && x % d != 0) { d += 1; }` when d is dead
# outside these statements. For 0 <= x <= 2^32-1 emits fast modular-inverse
# checks for 2,3,5,7 and a 6k+/-1 32-bit wheel loop; falls back to exact 64-bit code for x >= 2^32.
cg_try_trial_div:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32
    # [rsp+0]  = s0_idx
    # [rsp+8]  = s1_idx
    # [rsp+16] = s2_idx
    # [rsp+24] = next_after_s2
    mov qword ptr [rsp + 0], rbx
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; jne .Ltd_no
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # d_var
    cmp r13d, CG_MAX_VARS; jae .Ltd_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r13], 0; jne .Ltd_no
    mov edi, r13d; call cg_var_type
    cmp eax, TY_I64; jne .Ltd_no
    # s0 RHS must be literal 2
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ltd_no
    cmp qword ptr [rax + NODE_OFF_A], 2; jne .Ltd_no
    # s1 = s0->NEXT must be NODE_WHILE
    movsxd r14, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r14, -1; je .Ltd_no
    cmp r14, qword ptr [rip + cg_sdc_stop_stmt]; je .Ltd_no
    mov qword ptr [rsp + 8], r14
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_WHILE; jne .Ltd_no
    # Keep the original AST for the 64-bit fallback. Save the right
    # operand of && for the remainder check after identifying x.
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ltd_no
    mov rbx, -1
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AND
    jne .Ltd_test_square
    mov rbx, qword ptr [rax + NODE_OFF_B]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    jne .Ltd_no
.Ltd_test_square:
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Ltd_no
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rdx, qword ptr [rax + NODE_OFF_B]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_LE; je .Ltd_square
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_GE; jne .Ltd_no
    xchg rdi, rdx
.Ltd_square:
    push rdx
    mov esi, r13d; call cg_is_var_sq
    test eax, eax
    pop rax
    jz .Ltd_no
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ltd_no
    mov r15d, dword ptr [rax + NODE_OFF_SYM] # x_var
    cmp r15d, r13d; je .Ltd_no
    cmp r15d, CG_MAX_VARS; jae .Ltd_no
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + r15], 0; jne .Ltd_no
    mov edi, r15d; call cg_var_type
    cmp eax, TY_I64; jne .Ltd_no
    # s1 body: [if (x % d == 0) { break; }, d = d + 1]
    mov rax, qword ptr [r14 + NODE_OFF_B]
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Ltd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]   # b0
    cmp rcx, -1; je .Ltd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp rbx, -1
    je .Ltd_break
    mov rdx, rbx
    mov ebx, TOK_NEQ
    jmp .Ltd_remainder
.Ltd_break:
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IF; jne .Ltd_no
    cmp qword ptr [rcx + NODE_OFF_C], -1; jne .Ltd_no
    # b0 then-block: single NODE_BREAK
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    cmp rdx, -1; je .Ltd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BLOCK; jne .Ltd_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Ltd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BREAK; jne .Ltd_no
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1; jne .Ltd_no
    # A break on equality and a loop condition on inequality both
    # stop before the increment when the remainder is zero.
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    cmp rcx, -1; je .Ltd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov ebx, TOK_EQ
.Ltd_remainder:
    cmp rdx, -1; je .Ltd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Ltd_no
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_I64; jne .Ltd_no
    cmp dword ptr [rdx + NODE_OFF_EXTRA], ebx; jne .Ltd_no
    mov r8, qword ptr [rdx + NODE_OFF_A]
    mov r9, qword ptr [rdx + NODE_OFF_B]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; je 1f
    xchg r8, r9
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Ltd_no
1:  cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Ltd_no
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ltd_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Ltd_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PERCENT; jne .Ltd_no
    mov r9, qword ptr [r8 + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Ltd_no
    cmp dword ptr [r9 + NODE_OFF_SYM], r15d; jne .Ltd_no
    mov r9, qword ptr [r8 + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Ltd_no
    cmp dword ptr [r9 + NODE_OFF_SYM], r13d; jne .Ltd_no
    # The only remaining statement must be d = d + 1.
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1; jne .Ltd_no
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_ASSIGN; jne .Ltd_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r13d; jne .Ltd_no
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    cmp rdx, -1; je .Ltd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Ltd_no
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_I64; jne .Ltd_no
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS; jne .Ltd_no
    mov r8, qword ptr [rdx + NODE_OFF_A]
    mov r9, qword ptr [rdx + NODE_OFF_B]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Ltd_no
    cmp dword ptr [r8 + NODE_OFF_SYM], r13d; jne .Ltd_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Ltd_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Ltd_no
    # s2 = s1->NEXT: if (d * d > x) { body } (no else)
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    cmp rbx, -1; je .Ltd_no
    cmp rbx, qword ptr [rip + cg_sdc_stop_stmt]; je .Ltd_no
    mov qword ptr [rsp + 16], rbx
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF; jne .Ltd_no
    cmp qword ptr [rbx + NODE_OFF_C], -1; jne .Ltd_no
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ltd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Ltd_no
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rdx, qword ptr [rax + NODE_OFF_B]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_GT
    je .Ltd_finish
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_LT
    jne .Ltd_no
    xchg rdi, rdx
.Ltd_finish:
    push rdx
    mov esi, r13d
    call cg_is_var_sq
    test eax, eax
    pop rax
    jz .Ltd_no
    cmp rax, -1; je .Ltd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ltd_no
    cmp dword ptr [rax + NODE_OFF_SYM], r15d; jne .Ltd_no
    # Verify d_var is never mentioned in s2->B or any remaining stmt in this list
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov esi, r13d; call cg_mentions
    test eax, eax; jnz .Ltd_no
    movsxd r8, dword ptr [rbx + NODE_OFF_NEXT]
    mov qword ptr [rsp + 24], r8
2:  cmp r8, -1; je 3f
    mov rdi, r8; mov esi, r13d; call cg_mentions
    test eax, eax; jnz .Ltd_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    movsxd r8, dword ptr [r8 + NODE_OFF_NEXT]
    jmp 2b
3:
    # Matched! Emit fast wheel-6 primality check + exact 64-bit fallback
    mov r14, qword ptr [rip + cg_js_top]
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r14; call cg_collect_asg
    mov edi, r15d; call cg_load_var_rax     # rax = x
    # When the loop or an enclosing branch proves x <= UINT32_MAX,
    # the divisor never exceeds 65536. The negative case exits at x < 4.
    mov rcx, qword ptr [rip + cg_fact_hi]
    mov r15, qword ptr [rcx + r15 * 8]
    shr r15, 32
    jz .Ltd_narrow
    lea rdi, [rip + .Ltd_guard]
    mov esi, .Ltd_fast_start - .Ltd_guard
    call emit_bytes
.Ltd_narrow:
    mov r12, qword ptr [rip + g_code_len]
    lea rdi, [rip + .Ltd_fast_start]
    mov esi, .Ltd_fast_end - .Ltd_fast_start
    call emit_bytes
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    # Patch all six jumps to the original if body.
    lea rcx, [r12 + .Ltd_p1 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_p2 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_p3 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_p4 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_p5 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_p6 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call cg_emit_block
    pop rdi; call cg_fact_undo
    call cg_bchk_clear
    test r15, r15
    jz .Ltd_done
    call emit_jmp_op
    push qword ptr [rip + g_code_len]
    call emit_zero32
    # .slow64: exact original s0, s1, s2
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    sub rax, r12
    mov dword ptr [r8 + r12 - 4], eax      # jne at the end of .Ltd_guard
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 16]; call cg_emit_stmt    # s0
    mov rdi, qword ptr [rsp + 24]; call cg_emit_stmt    # s1
    mov rdi, qword ptr [rsp + 32]; call cg_emit_stmt    # s2
    pop rdi; call cg_fact_undo
    call cg_bchk_clear
    # .done: patch jmp and all 6 jumps to .done
    pop rbx
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    lea rcx, [rbx + 4]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rbx], edx
.Ltd_done:
    mov rax, qword ptr [rip + g_code_len]
    mov r8, qword ptr [rip + g_code_buf]
    lea rcx, [r12 + .Ltd_n1 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_n2 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_n3 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_n4 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_n5 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    lea rcx, [r12 + .Ltd_n6 - .Ltd_fast_start]; mov rdx, rax; sub rdx, rcx; mov dword ptr [r8 + rcx - 4], edx
    mov rdi, r14; call cg_js_forget
    mov qword ptr [rip + cg_js_top], r14
    mov edi, r13d; call cg_fact_kill
    mov qword ptr [rip + cg_rax_end], -1
    mov rax, qword ptr [rsp + 24]
    mov edx, 1
    jmp .Ltd_ret
.Ltd_no:
    xor edx, edx
    mov rax, -1
.Ltd_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

.Ltd_guard:
    mov rdx, rax
    shr rdx, 32
    .byte 0x0F, 0x85; .long 0
.Ltd_fast_start:
    cmp rax, 4
    .byte 0x0F, 0x8C; .long 0
.Ltd_p1:
    test al, 1
    .byte 0x0F, 0x84; .long 0
.Ltd_n1:
    cmp eax, 9
    .byte 0x0F, 0x82; .long 0
.Ltd_p2:
    mov esi, eax
    imul eax, esi, 0xAAAAAAAB
    cmp eax, 0x55555555
    .byte 0x0F, 0x86; .long 0
.Ltd_n2:
    cmp esi, 25
    .byte 0x0F, 0x82; .long 0
.Ltd_p3:
    imul eax, esi, 0xCCCCCCCD
    cmp eax, 0x33333333
    .byte 0x0F, 0x86; .long 0
.Ltd_n3:
    cmp esi, 49
    .byte 0x0F, 0x82; .long 0
.Ltd_p4:
    imul eax, esi, 0xB6DB6DB7
    cmp eax, 0x24924924
    .byte 0x0F, 0x86; .long 0
.Ltd_n4:
    mov ecx, 11
.Ltd_wloop:
    mov rax, rcx
    imul rax, rcx
    cmp rax, rsi
    .byte 0x0F, 0x87; .long 0
.Ltd_p5:
    mov eax, esi
    xor edx, edx
    div ecx
    test edx, edx
    .byte 0x0F, 0x84; .long 0
.Ltd_n5:
    add ecx, 2
    mov rax, rcx
    imul rax, rcx
    cmp rax, rsi
    .byte 0x0F, 0x87; .long 0
.Ltd_p6:
    mov eax, esi
    xor edx, edx
    div ecx
    test edx, edx
    .byte 0x0F, 0x84; .long 0
.Ltd_n6:
    add ecx, 4
    jmp .Ltd_wloop
.Ltd_fast_end:

# cg_emit_if_block(rdi=block idx, r12=if node): both arms fall through
# to the statement after the if. Do not inherit it inside a loop or call.
cg_emit_if_block:
    cmp rdi, -1
    je cg_emit_stmt
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK
    jne cg_emit_stmt                        # else if
    mov rdi, qword ptr [rax + NODE_OFF_A]
    movsxd rsi, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Lcb_enter

# cg_emit_stmts(rdi=first statement idx): a statement list linked by NODE_OFF_NEXT
cg_emit_stmts:
    mov rsi, -1
.Lcb_enter:
    push qword ptr [rip + cg_list_after]
    mov qword ptr [rip + cg_list_after], rsi
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
.Lcb_loop:
    cmp rbx, -1
    je .Lcb_ret
    cmp rbx, qword ptr [rip + cg_sdc_stop_stmt]
    je .Lcb_ret
    # Adjacent statement fusion must stay inside this statement list.
    mov r12, rbx; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_INDEX_ASSIGN
    je 2f
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne 1f
    call cg_try_trial_div
    test edx, edx; jz 2f
    mov rbx, rax
    jmp .Lcb_loop
2:
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r13, -1; je .Lcb_single
    cmp r13, qword ptr [rip + cg_sdc_stop_stmt]; je .Lcb_single
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET; je 3f
    call cg_try_counter_load
    jmp 4f
3:  call cg_try_divmod_pair
    test eax, eax; jnz 4f
    cmp qword ptr [rip + g_recv_used], 0; je .Lcb_single
    call cg_try_recv_len
4:  test eax, eax; jz .Lcb_single
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lcb_loop
    # Fuse `v += c; while (cond) { v += c; }` into a do-while loop.
1:  cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ASSIGN
    jne .Lcb_single
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r13, -1; je .Lcb_single
    mov r14, r13; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_WHILE
    jne .Lcb_single
    mov rax, qword ptr [r14 + NODE_OFF_B]
    cmp rax, -1; je .Lcb_single
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rax + NODE_OFF_A]   # first stmt of while body
    cmp rsi, -1; je .Lcb_single
    mov rcx, rsi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lcb_single
    mov rdi, rbx
    call cg_same_step_assign
    test eax, eax
    jz .Lcb_single
    # Do not fuse when the while loop needs a string reclaim scope (#613).
    mov rdi, r14
    call cg_loop_str_reclaim_ok
    test eax, eax
    jnz .Lcb_single
    # Emit fused `do { rbx; } while (r14.cond);` — 1 copy of step, 1 branch PC, full bounds checks!
    # If r14.cond always bounds-checks a slice/array/Vec index with var `v` and has no calls,
    # peel the entry step (full overflow check) and emit the back-edge step knowing 0 <= v <= 2^60-2.
    # #529: in debug mode with overflow checks, also peel so loop-step overflow reports the loop line!
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_cond_indexes_var
    test eax, eax
    jnz .Lcb_dw_idx
    cmp qword ptr [rip + g_release], 0
    jne .Lcb_dw_fused
    cmp qword ptr [rip + g_no_ovf_checks], 0
    je .Lcb_dw_peel_loc
.Lcb_dw_fused:
    mov rdi, r14
    call cg_loop_enter
    push rax                                # save cg_loop_enter token
    mov rdi, r14
    call cg_align_body
    mov r12, qword ptr [rip + g_code_len]   # do-while loop top
    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rdi, rbx
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, r12
    call cg_emit_branch_back_if_true
    pop rsi
    mov rdi, r14
    call cg_loop_leave
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_dw_peel_loc:
    # Peeled debug do-while: entry uses pre-loop stmt (rbx), back-edge uses loop-body stmt!
    mov rdi, rbx
    call cg_emit_stmt
    mov rdi, r14
    call cg_loop_enter
    push rax
    call emit_jmp_op             # jmp .Lchk
    push qword ptr [rip + g_code_len]
    call emit_zero32
    call cg_align_loop
    mov r12, qword ptr [rip + g_code_len]   # back-edge step with loop-body source loc
    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rax, qword ptr [r14 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    lea rdx, [rcx + 4]; sub rax, rdx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, r12
    call cg_emit_branch_back_if_true
    pop rsi
    mov rdi, r14
    call cg_loop_leave
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_dw_idx:
    # Checked entry step (preserves exact overflow trap if entry v is extreme)
    mov rdi, rbx
    call cg_emit_stmt
    mov rdi, r14
    call cg_loop_enter
    push rax
    call emit_jmp_op             # jmp .Lchk
    push qword ptr [rip + g_code_len]
    call emit_zero32
    call cg_align_loop
    mov r12, qword ptr [rip + g_code_len]   # back-edge step (0 <= v <= 2^60-2 proven by cond!)
    push qword ptr [rip + cg_bchk_n]
    push qword ptr [rip + cg_fact_n]
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    xor esi, esi
    mov rdx, 0x0FFFFFFFFFFFFFFE
    call cg_fact_narrow
    mov rax, qword ptr [r14 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call cg_emit_stmt
    pop rdi
    call cg_fact_undo
    pop rdi
    call cg_bchk_undo
    # Patch entry jmp -> .Lchk
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    lea rdx, [rcx + 4]; sub rax, rdx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + rcx], eax
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, r12
    call cg_emit_branch_back_if_true
    pop rsi
    mov rdi, r14
    call cg_loop_leave
    # Cond just bounds-checked xs[v] before exiting, so 0 <= v <= 2^60-2 holds after the loop!
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    xor esi, esi
    mov rdx, 0x0FFFFFFFFFFFFFFE
    call cg_fact_narrow
    movsxd rbx, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_single:
    mov qword ptr [rip + cg_list_stmt], r12
    mov rdi, rbx
    call cg_emit_stmt
    mov qword ptr [rip + cg_list_stmt], 0
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcb_loop
.Lcb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    pop qword ptr [rip + cg_list_after]
    ret

# cg_cond_indexes_var(rdi=cond node idx, esi=var_id) -> eax=1 if cond is a call-free comparison
# that unconditionally bounds-checks a slice/array/Vec using var_id as index (proving 0 <= v <= 2^60-2).
cg_cond_indexes_var:
    cmp rdi, -1; je 9f
    push rbx
    push r12
    mov ebx, esi
    mov r12, rdi
    call cg_node_has_call
    test eax, eax; jnz 8f
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY; jne 8f
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_EQ; jb 8f
    cmp eax, TOK_GE; ja 8f
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je 1f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INDEX; jne 1f
    movzx edx, byte ptr [rcx + NODE_OFF_AUX]
    cmp edx, TY_SLICE_BASE; jb 1f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je 1f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 1f
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; je 7f
1:  mov rcx, qword ptr [r12 + NODE_OFF_B]
    cmp rcx, -1; je 8f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INDEX; jne 8f
    movzx edx, byte ptr [rcx + NODE_OFF_AUX]
    cmp edx, TY_SLICE_BASE; jb 8f
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je 8f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 8f
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne 8f
7:  mov eax, 1
    pop r12
    pop rbx
    ret
8:  pop r12
    pop rbx
9:  xor eax, eax
    ret

# Match a direct i64 local and a signed immediate (rax=node index, esi=op).
# Swap a literal on the left, then convert strict integer limits to inclusive
# bounds only when the result can still be encoded as a sign-extended imm32.
# Returns rax=local node index or -1, ecx=symbol, rdx=immediate. Preserves rdi/r10.
cg_local_cmp:
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Llcmp_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Llcmp_no
    mov r9d, dword ptr [rax + NODE_OFF_EXTRA]
    mov rdx, qword ptr [rax + NODE_OFF_B]
    mov rax, qword ptr [rax + NODE_OFF_A]
    mov rcx, rax; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Llcmp_local
    sub r9d, TOK_EQ
    cmp r9d, TOK_GE - TOK_EQ; ja .Llcmp_no
    lea rcx, [rip + .Lfc_swap_tab]
    movzx r9d, byte ptr [rcx + r9]
    xchg rax, rdx
    mov rcx, rax; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
.Llcmp_local:
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Llcmp_no
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp ecx, CG_MAX_VARS; jae .Llcmp_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Llcmp_no
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Llcmp_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp r9d, esi; je .Llcmp_check
    cmp esi, TOK_GE; jne 1f
    cmp r9d, TOK_GT; jne .Llcmp_no
    inc rdx
    jmp .Llcmp_check
1:  cmp esi, TOK_LE; jne .Llcmp_no
    cmp r9d, TOK_LT; jne .Llcmp_no
    dec rdx
.Llcmp_check:
    movsxd rsi, edx
    cmp rsi, rdx; jne .Llcmp_no
    mov rsi, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rsi + rcx * 4], TY_I64; jne .Llcmp_no
    mov rsi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rsi + rcx], 0; jne .Llcmp_no
    ret
.Llcmp_no:
    mov rax, -1
    ret

# cg_local_range(rdi=AND node pointer) -> rax=local node index or -1,
# ecx=symbol, r8=lower, rdx=upper. Both comparisons must read the same
# non-address-taken local. Leave the actual AST and short-circuit order intact.
cg_local_range:
    push rbx
    push r12
    push r13
    mov rbx, qword ptr [rdi + NODE_OFF_A]
    mov r12, qword ptr [rdi + NODE_OFF_B]
    mov rax, rbx
    mov esi, TOK_GE; call cg_local_cmp
    cmp rax, -1; jne 1f
    xchg rbx, r12
    mov rax, rbx
    mov esi, TOK_GE; call cg_local_cmp
    cmp rax, -1; je .Llrange_done
1:  mov r13d, ecx
    mov r8, rdx
    mov rax, r12
    mov esi, TOK_LE; call cg_local_cmp
    cmp rax, -1; je .Llrange_done
    cmp ecx, r13d; jne .Llrange_no
    cmp rdx, r8; jge .Llrange_done
.Llrange_no:
    mov rax, -1
.Llrange_done:
    pop r13
    pop r12
    pop rbx
    ret

# Resolve the pending conditional jumps at the end of a guard. While a
# displacement is unpatched, it holds the previous rel32 offset (zero ends
# the list). A jcc always has at least two opcode bytes before its rel32.
cg_patch_guard:
    push rbx
    mov ebx, edi
    mov rdi, qword ptr [rip + g_code_len]
    mov r10, qword ptr [rip + g_code_buf]
    call cg_patch_chain
    pop rbx
    ret

# rdi = target, ebx = head, r10 = code buffer. Clobbers eax, ebx, r11d.
cg_patch_chain:
    lea eax, [rdi - 4]
    sub eax, ebx
    mov r11d, dword ptr [r10 + rbx]
    mov dword ptr [r10 + rbx], eax
    mov ebx, r11d
    test ebx, ebx
    jnz cg_patch_chain
    ret

# rdi = condition -> rax = head of jumps, edx = 1 for a split guard.
cg_emit_true_guard:
    xor esi, esi
    mov edx, 1
    jmp cg_emit_guard_part
cg_emit_guard:
    xor esi, esi
    xor edx, edx
    jmp cg_emit_guard_part

# Consumers that need one final condition code (cmov, inline recursion)
# still evaluate a complex boolean expression into a single register.
cg_emit_branch_if_false:
    mov edx, -1
# rsi = pending jumps, edx = jump on false (0), true (1), or single jcc (-1).
cg_emit_guard_part:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    push rsi                                # [rbp - 40] pending jumps
    push rdx                                # [rbp - 48] branch sense
    cmp rdi, -1
    je .Lbif_fallback

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY
    jne .Lbif_fallback

    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lbif_pair
    cmp ebx, TOK_OR;  je .Lbif_pair
    cmp ebx, TOK_EQ;  jb .Lbif_fallback
    cmp ebx, TOK_GE;  ja .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F32; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F64; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL; je .Lbif_fallback
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lbif_fallback

    # Tests of a right shift against zero, or a remainder modulo two
    # against zero or (for a nonnegative dividend) one.
    cmp ebx, TOK_EQ;  je .Lbif_chk_bits
    cmp ebx, TOK_NEQ; jne .Lbif_cmp
.Lbif_chk_bits:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14, qword ptr [r12 + NODE_OFF_B]
    cmp r13, -1; je .Lbif_cmp
    cmp r14, -1; je .Lbif_cmp
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    jne .Lbif_cmp
    cmp qword ptr [r14 + NODE_OFF_A], 1
    ja .Lbif_cmp
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lbif_cmp
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lbif_cmp
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lbif_cmp
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_SHR
    je .Lbif_shift_zero
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_PERCENT
    jne .Lbif_cmp
    cmp qword ptr [rax + NODE_OFF_A], 2
    jne .Lbif_odd_mod
    cmp qword ptr [r14 + NODE_OFF_A], 0
    je 1f
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_expr_range
    test rax, rax
    js .Lbif_cmp
    xor ebx, TOK_EQ ^ TOK_NEQ               # x % 2 == 1 is x % 2 != 0
1:
    # Emit inner expr -> test al, 1 (A8 01) -> jnz (for == 0) / jz (for != 0)
    # Direct register fast path if inner expr is a reg-allocated NODE_IDENT
    mov rax, qword ptr [r13 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_m2_eval
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_m2_eval
    # test reg_b, 1 (REX(0x40|hi) F6 (0xC0|r3) 01 - 4 bytes, zero mov to rax)
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + rax]; or edi, 0x40; call emit_u8
    mov edi, 0xF6; call emit_u8
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + rax]; or edi, 0xC0; call emit_u8
    mov edi, 0x01; call emit_u8
    jmp .Lbif_m2_jcc
.Lbif_m2_eval:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x1A8; call emit_u16
.Lbif_m2_jcc:
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_EQ
    jne .Lbif_m2_neq
    mov edi, 0x85; jmp .Lbif_emit_jcc_end   # jnz
.Lbif_m2_neq:
    mov edi, 0x84; jmp .Lbif_emit_jcc_end   # jz

# Granlund-Montgomery / Lemire divisibility test for odd constant c >= 3 on u32-bounded x:
#   x % c == 0  <==>  (u32)(x * c^-1 mod 2^32) <= floor((2^32 - 1) / c)
# Emits 2 instructions (`imul eax, r_x_32, inv; cmp eax, lim`) + 1 branch!
.Lbif_odd_mod:
    cmp qword ptr [r14 + NODE_OFF_A], 0; jne .Lbif_cmp
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 3; jl .Lbif_cmp
    cmp rcx, 0x7FFFFFFF; jg .Lbif_cmp
    test ecx, 1; jz .Lbif_cmp
    push rcx
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_expr_range
    pop rcx
    test rax, rax; js .Lbif_cmp
    mov r8d, 0xFFFFFFFF
    cmp rdx, r8; ja .Lbif_cmp
    # Compute inv = c^-1 mod 2^32 (4 Newton steps: inv *= 2 - c*inv)
    mov eax, ecx
    mov r8d, 4
1:  mov edx, ecx
    imul edx, eax
    mov esi, 2
    sub esi, edx
    imul eax, esi
    dec r8d
    jnz 1b
    mov r14d, eax                           # r14d = inv
    mov eax, 0xFFFFFFFF
    xor edx, edx
    div ecx
    push rax                                # [rsp] = lim = floor(0xFFFFFFFF / c)
    # Direct register operand if inner expr is a reg-allocated NODE_IDENT
    mov rax, qword ptr [r13 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 2f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl 2f
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + rax]
    test edi, edi; jz 3f
    or edi, 0x40; call emit_u8              # REX.B for r8d..r15d
3:  mov edi, 0x69; call emit_u8             # imul eax, r32, imm32
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + rax]; or edi, 0xC0; call emit_op_r14
    jmp 4f
2:  mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0xC069; call emit_u16  # imul eax, eax, imm32
    mov edi, r14d; call emit_u32
4:  mov edi, 0x3D; call emit_u8             # cmp eax, lim
    pop rdi; call emit_u32
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_EQ
    mov edi, 0x87                           # ja (false for == 0)
    je .Lbif_emit_jcc_end
    mov edi, 0x86                           # jbe (false for != 0)
    jmp .Lbif_emit_jcc_end

# (x >> k) == 0 iff unsigned(x) <= (1 << k) - 1 for a signed or
# unsigned 64-bit value. Keep the bound within a sign-extended imm32.
.Lbif_shift_zero:
    cmp qword ptr [r14 + NODE_OFF_A], 0; jne .Lbif_cmp
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_I64; je 1f
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_U64; jne .Lbif_cmp
1:  mov rcx, qword ptr [rax + NODE_OFF_A]
    test rcx, rcx; jz .Lbif_cmp
    cmp rcx, 31; ja .Lbif_cmp
    mov r14d, 1
    shl r14d, cl
    dec r14d
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, r14d; call emit_cmp_rax_imm
    mov edi, 0x0F; call emit_u8
    cmp ebx, TOK_EQ
    mov edi, 0x87                           # ja
    je .Lbif_emit_jcc_end
    mov edi, 0x86                           # jbe
    jmp .Lbif_emit_jcc_end

.Lbif_pair:
    cmp ebx, TOK_OR; je .Lbif_or_pair
    push rdi
    mov rdi, r12
    call cg_local_range
    pop rdi
    cmp rax, -1; je .Lbif_chain
    mov r13, r8
    mov r14, rdx
    # lo <= x <= hi iff unsigned(x - lo) <= hi - lo, even at i64 limits.
    sub r14, r13
    cmp r14, 0x7FFFFFFF; ja .Lbif_chain
    mov rdi, rax; call cg_emit_expr
    movsx rax, r13b
    cmp rax, r13; jne 1f
    mov edi, r13d; shl edi, 24
    or edi, 0xE88348; call emit_u32         # sub rax, imm8
    jmp 2f
1:
    mov edi, 0x2D48; call emit_u16
    mov edi, r13d; call emit_u32
2:  mov edi, r14d; call emit_cmp_rax_imm
    mov edi, 0x0F; call emit_u8
    mov edi, 0x87; jmp .Lbif_emit_jcc_end   # ja
.Lbif_or_pair:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lbif_chain
    mov r13, rdx
    mov r14d, ecx
    mov rax, qword ptr [r12 + NODE_OFF_B]
    mov esi, TOK_EQ; call cg_local_cmp
    cmp rax, -1; je .Lbif_chain
    cmp ecx, r14d; jne .Lbif_chain
    mov r14, rdx
    # x == a || x == b. The first match leaves ZF set, so the same
    # jcc works in both forward branches and rotated loops.
    mov rdi, rax; call cg_emit_expr
    mov edi, r13d; call emit_cmp_rax_imm
    mov edi, 0x74; call emit_u8             # je after the second compare
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    mov edi, r14d; call emit_cmp_rax_imm
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r13; dec eax
    mov rcx, qword ptr [rip + g_code_buf]
    mov byte ptr [rcx + r13], al
    mov edi, 0x0F; call emit_u8
    jmp .Lj_ne

# edi is a signed imm32. Use the shorter sign-extended imm8 where possible.
emit_cmp_rax_imm:
    movsx eax, dil
    cmp eax, edi; jne 1f
    shl edi, 24
    or edi, 0xF88348
    jmp emit_u32
1:  push rdi
    mov edi, 0x3D48; call emit_u16
    pop rdi; jmp emit_u32

.Lbif_cmp:
    # Emit fused `cmp lhs, rhs` without stack push/pop when rhs is simple
    mov r13, qword ptr [r12 + NODE_OFF_A]   # lhs idx
    mov r14, qword ptr [r12 + NODE_OFF_B]   # rhs idx
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]

    # Case A: rhs is NODE_INT / NODE_BOOL fitting imm32
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    je .Lbif_rhs_imm
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL
    jne .Lbif_chk_rhs_reg
.Lbif_rhs_imm:
    mov r14, qword ptr [rax + NODE_OFF_A]   # callee-saved imm
    movsxd rdx, r14d
    cmp rdx, r14
    jne .Lbif_rhs_complex

    # Fast direct reg-vs-imm compare when lhs is a reg-allocated NODE_IDENT
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_imm_eval_lhs
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbif_frame_imm
    # Direct cmp/test on hardware register `eax` (zero mov to rax)
    test r14, r14
    jnz .Lbif_reg_cmp_nz
    # test reg, reg (85 /r with reg=rm=r3, REX = 0x48 | (hi<<2) | hi)
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edx, byte ptr [rcx + rax]
    mov edi, edx; shl edi, 2; or edi, edx; or edi, 0x48; call emit_u8
    mov edi, 0x85; call emit_u8
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edx, byte ptr [rcx + rax]
    mov edi, edx; shl edi, 3; or edi, edx; or edi, 0xC0; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_reg_cmp_nz:
    movsx rdx, r14b
    cmp rdx, r14
    jne .Lbif_reg_cmp32
    mov edi, 0x83; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    mov edi, r14d; call emit_u8
    jmp .Lbif_jcc_op
.Lbif_reg_cmp32:
    mov edi, 0x81; mov esi, eax; mov edx, 7; call emit_rex_op_rm
    mov edi, r14d; call emit_u32
    jmp .Lbif_jcc_op

.Lbif_frame_imm:
    # Scalar locals occupy a full slot. cmp [rbp+disp], imm sets the
    # same flags as loading the slot and comparing it in rax.
    mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64
    jne .Lbif_imm_eval_lhs
    mov edx, eax
    mov esi, 7
    movsx rcx, r14b
    cmp rcx, r14; jne 1f
    mov edi, 0x83; call emit_frame_op
    mov edi, r14d; call emit_u8
    jmp .Lbif_jcc_op
1:  mov edi, 0x81; call emit_frame_op
    mov edi, r14d; call emit_u32
    jmp .Lbif_jcc_op

.Lbif_imm_eval_lhs:
    # Fast path: `comp[idx_reg] == imm8` / `!= imm8` on 1-byte u8[]/bool[] slice
    cmp ebx, TOK_EQ;  je .Lbif_chk_s1
    cmp ebx, TOK_NEQ; jne .Lbif_imm_eval_plain
.Lbif_chk_s1:
    cmp r14, 0;   jl .Lbif_imm_eval_plain
    cmp r14, 255; jg .Lbif_imm_eval_plain
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; jne .Lbif_imm_eval_plain
    push rax
    mov rdi, rax
    call cg_try_slice1_info
    pop r9
    test eax, eax; jz .Lbif_imm_eval_plain
    cmp r8d, TY_U8;   je 1f
    cmp r8d, TY_BOOL; jne .Lbif_imm_eval_plain
1:  mov r10, qword ptr [r9 + NODE_OFF_A]
    cmp r10, -1; je .Lbif_imm_eval_plain
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lbif_imm_eval_plain
    push rcx; push rdx; push r9; push r10
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r10; pop r9; pop rdx; pop rcx
    cmp eax, 0; jl .Lbif_imm_eval_plain
    push rcx; push rdx; push rax; push r9; push r10
    mov rdi, r9; call cg_set_loc
    pop r10; pop r9
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r10 + NODE_OFF_SYM]
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx; add rsp, 8; pop rdx
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 1                              # cmp byte [ptr+idx], imm8
    mov esi, r14d
    call emit_sib1_op
    jmp .Lbif_jcc_op
.Lbif_imm_eval_plain:
    call cg_expr_r13
    test r14, r14
    jnz .Lbif_cmp_imm_nz
    # test rax, rax (48 85 C0) - 3 bytes
    mov edi, 0xC08548; call emit_u24
    jmp .Lbif_jcc_op
.Lbif_cmp_imm_nz:
    mov edi, r14d; call emit_cmp_rax_imm
    jmp .Lbif_jcc_op

.Lbif_chk_rhs_reg:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rhs_complex
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jge 1f
    # cmp rax, [rbp+disp] reads the right operand after evaluating the left.
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64
    jne .Lbif_rhs_complex
    push rax
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 2f
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    test eax, eax; js 2f
    lea rcx, [rip + .Lreg_hw]
    movzx esi, byte ptr [rcx + rax]
    jmp 3f
2:  call cg_expr_r13
    xor esi, esi
3:  mov edi, 0x3B
    pop rdx
    call emit_frame_op
    jmp .Lbif_jcc_op
1:  push rax                # r_rhs
    # Fast path 1: direct reg-vs-reg `cmp r_lhs, r_rhs` (zero mov to rax)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_chk_lhs_idx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jge 2f
    mov rcx, r13; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64
    jne .Lbif_rr_eval
    pop rsi
    lea rcx, [rip + .Lreg_hw]
    movzx esi, byte ptr [rcx + rsi]
    mov edx, eax
    mov edi, 0x39                           # cmp [rbp+disp], rhs
    call emit_frame_op
    jmp .Lbif_jcc_op
2:  pop rsi
    mov edi, eax
    call emit_cmp_rr
    jmp .Lbif_jcc_op
.Lbif_chk_lhs_idx:
    # Fast path 2: direct `cmp qword ptr [ptr + idx*8], r_rhs` on 8-byte slice (e.g. xs[i] < pivot)
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    jne .Lbif_rr_eval
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lbif_rr_eval
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lbif_rr_eval
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rr_eval
    push rcx                                # ptr_reg_id
    push rdx                                # len_reg_id
    push r8                                 # lhs node ptr
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lbif_rr_eval
    # Emit bounds check directly on idx_reg (eax) vs len_reg (edx), then `cmp [ptr + idx*8], r_rhs`!
    push rcx                                # ptr_reg_id
    push rdx                                # len_reg_id (save across cg_set_loc!)
    push rax                                # idx_reg_id
    push r8                                 # lhs NODE_INDEX ptr
    push r9                                 # idx NODE_IDENT ptr
    mov rdi, r8
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg_id
    add rsp, 8                              # drop len_reg_id
    pop rdx                                 # ptr_reg_id
    pop rsi                                 # rhs_reg_id
    lea r8, [rip + .Lreg_hw]
    movzx esi, byte ptr [r8 + rsi]          # rhs_hw
    movzx edx, byte ptr [r8 + rdx]          # ptr_hw
    movzx ecx, byte ptr [r8 + rcx]          # idx_hw
    mov edi, 0x39                           # cmp qword ptr [ptr + idx*8], rhs
    call emit_sib8_op
    jmp .Lbif_jcc_op
.Lbif_rr_eval:
    call cg_expr_r13
    pop rsi                 # r_rhs
    # cmp rax, r_rhs (opcode 0x3B)
    mov edi, 0x3B
    xor edx, edx
    call emit_rex_op_rm
    jmp .Lbif_jcc_op

.Lbif_rhs_complex:
    # Fast path: `lhs <cmp> xs[idx_reg]` on 8-byte slice in regs (e.g. `xs[i - 1] > xs[i]` in isSorted)
    mov r14, qword ptr [r12 + NODE_OFF_B]
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX
    jne .Lbif_rhs_push
    push rax
    mov rdi, rax
    call cg_try_slice8_info
    pop r8
    test eax, eax
    jz .Lbif_rhs_push
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lbif_rhs_push
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT
    jne .Lbif_rhs_push
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    push r8                                 # rhs NODE_INDEX ptr
    push r9                                 # idx NODE_IDENT ptr
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r9
    pop r8
    pop rdx
    pop rcx
    cmp eax, 0
    jl .Lbif_rhs_push
    push rcx                                # ptr_reg
    push rdx                                # len_reg
    push rax                                # idx_reg
    push r8
    push r9
    call cg_expr_r13  # lhs -> rax
    mov rdi, qword ptr [rsp + 8]
    call cg_set_loc
    pop r9
    pop r8
    mov edi, dword ptr [rsp]
    mov esi, dword ptr [rsp + 8]
    mov edx, dword ptr [r9 + NODE_OFF_SYM]
    mov ecx, dword ptr [r8 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    pop rcx                                 # idx_reg
    add rsp, 8                              # len_reg
    pop rdx                                 # ptr_reg
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax (hw 0)
    movzx edx, byte ptr [r8 + rdx]
    movzx ecx, byte ptr [r8 + rcx]
    mov edi, 0x3B                           # cmp rax, qword ptr [ptr + idx*8]
    call emit_sib8_op
    jmp .Lbif_jcc_op
.Lbif_rhs_push:
    mov r14, qword ptr [r12 + NODE_OFF_B]
    # Reg-LHS zero-push fast path: if LHS is a reg-allocated local var and RHS has no calls,
    # evaluate RHS into rax and emit `cmp r_lhs, rax` directly (0 stack memory traffic!).
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl 1f
    push rax
    mov rdi, r14; call cg_node_has_call
    test eax, eax; jnz 2f
    push qword ptr [rip + g_code_len]
    mov rdi, r14; call cg_emit_expr
    pop rsi
    cmp qword ptr [rip + cg_rax_kind], 3; jne 3f
    mov rdi, rsi
    call cg_rax_undo
    test eax, eax; jz 3f
    pop rax
    lea rsi, [rip + .Lreg_hw]
    movzx esi, byte ptr [rsi + rax]
    jmp 4f                                  # cmp r_lhs, [rbp + slot]
3:  pop rsi
    mov edi, 0x39; xor edx, edx; call emit_rex_op_rm # cmp r_lhs, rax
    jmp .Lbif_jcc_op
2:  pop rax
1:  call cg_expr_r13
    push qword ptr [rip + g_code_len]
    call emit_push_rax             # push rax
    push qword ptr [rip + g_code_len]
    mov rdi, r14; call cg_emit_expr
    pop rsi
    pop rdi
    call cg_rax_undo
    test eax, eax; jz 1f
    xor esi, esi
    cmp edx, 3; je 4f
    mov edi, 1
    call cg_rax_put
    mov edi, 0xC83948; call emit_u24        # cmp rax, rcx
    jmp .Lbif_jcc_op
4:  mov edx, ecx                            # cmp esi, [rbp + slot]
    mov edi, 0x3B
    call emit_frame_op
    jmp .Lbif_jcc_op
1:  mov edi, 0x58C18948; call emit_u32; mov edi, 0xC83948; call emit_u24  # mov rcx, rax ; pop rax ; cmp rax, rcx

.Lbif_jcc_op:
    # Emit inverted jcc rel32
    mov edi, 0x0F; call emit_u8
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    jne .Lbif_jcc_signed
    cmp ebx, TOK_EQ;  je .Lj_ne
    cmp ebx, TOK_NEQ; je .Lj_e
    mov edi, 0x83                           # <  -> jae
    cmp ebx, TOK_LT;  je .Lbif_emit_jcc_end
    mov edi, 0x87                           # <= -> ja
    cmp ebx, TOK_LE;  je .Lbif_emit_jcc_end
    mov edi, 0x86                           # >  -> jbe
    cmp ebx, TOK_GT;  je .Lbif_emit_jcc_end
    mov edi, 0x82                           # >= -> jb
    jmp .Lbif_emit_jcc_end
.Lbif_jcc_signed:
    cmp ebx, TOK_EQ;  je .Lj_ne
    cmp ebx, TOK_NEQ; je .Lj_e
    cmp ebx, TOK_LT;  je .Lj_ge
    cmp ebx, TOK_LE;  je .Lj_g
    cmp ebx, TOK_GT;  je .Lj_le
    mov edi, 0x8C; jmp .Lbif_emit_jcc_end   # >= -> jl
.Lj_ne: mov edi, 0x85; jmp .Lbif_emit_jcc_end
.Lj_e:  mov edi, 0x84; jmp .Lbif_emit_jcc_end
.Lj_ge: mov edi, 0x8D; jmp .Lbif_emit_jcc_end
.Lj_g:  mov edi, 0x8F; jmp .Lbif_emit_jcc_end
.Lj_le: mov edi, 0x8E
.Lbif_emit_jcc_end:
    call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    call emit_zero32
    pop rax
    jmp .Lbif_ret

.Lbif_chain:
    cmp dword ptr [rbp - 48], -1
    je .Lbif_fallback
    # AND skips its right operand on false, OR skips it on true.
    # If this also decides the enclosing guard, link both branches to
    # its exit. Otherwise only the left jump skips the right operand.
    xor r14d, r14d
    cmp ebx, TOK_OR
    sete r14b
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov edx, r14d
    xor esi, esi
    cmp edx, dword ptr [rbp - 48]
    cmove rsi, qword ptr [rbp - 40]
    call cg_emit_guard_part
    mov r13, rax

    mov rbx, qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov edx, dword ptr [rbp - 48]
    mov rsi, qword ptr [rbp - 40]
    cmp edx, r14d
    cmove rsi, r13
    call cg_emit_guard_part
    mov r12, rax
    # The right operand may have been skipped. Forget its assumptions.
    mov rdi, rbx
    call cg_fact_undo
    call cg_bchk_clear
    cmp r14d, dword ptr [rbp - 48]
    je 1f
    mov rdi, r13
    call cg_patch_guard
1:  mov rax, r12
    mov edx, 1
    jmp .Lbif_done

.Lbif_fallback:
    call cg_emit_expr
    mov edi, 0xFC08548; call emit_u32; mov edi, 0x84; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    push rax
    call emit_zero32
    pop rax

.Lbif_ret:
    mov edx, dword ptr [rbp - 48]
    cmp edx, -1
    je .Lbif_done
    mov rcx, qword ptr [rip + g_code_buf]
    xor byte ptr [rcx + rax - 1], dl
    mov edx, dword ptr [rbp - 40]
    mov dword ptr [rcx + rax], edx
    xor edx, edx
.Lbif_done:
    add rsp, 16
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Recognize Euclid's remainder recurrence:
#   while (b != 0) { const t = a % b; a = b; b = t; }
# Both operands remain in u32 whenever they start in u32. Check the width
# once, then rotate the two values in registers. Wide signed inputs retain
# truncating remainder semantics, including MIN % -1 == 0.
cg_try_rem_loop:
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lrem_no
    mov r11, qword ptr [rip + g_nodes]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lrem_no
    shl rax, NODE_SHIFT; add rax, r11
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lrem_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_NEQ; jne .Lrem_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lrem_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    mov rdx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, r11
    shl rdx, NODE_SHIFT; add rdx, r11
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 1f
    xchg rcx, rdx
1:  cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lrem_no
    mov r9d, dword ptr [rcx + NODE_OFF_SYM]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lrem_no
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lrem_no
    cmp qword ptr [rdx + NODE_OFF_A], 0; jne .Lrem_no

    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lrem_no
    shl rax, NODE_SHIFT; add rax, r11
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Lrem_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, -1; je .Lrem_no
    shl rax, NODE_SHIFT; add rax, r11
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; jne .Lrem_no
    mov r10d, dword ptr [rax + NODE_OFF_SYM]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lrem_no
    shl rcx, NODE_SHIFT; add rcx, r11
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lrem_no
    cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_PERCENT; jne .Lrem_no
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_I64; jne .Lrem_no
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    mov rcx, qword ptr [rcx + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, r11
    shl rcx, NODE_SHIFT; add rcx, r11
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lrem_no
    mov r8d, dword ptr [rdx + NODE_OFF_SYM]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lrem_no
    cmp dword ptr [rcx + NODE_OFF_SYM], r9d; jne .Lrem_no
    cmp r8d, r9d; je .Lrem_no
    cmp r8d, r10d; je .Lrem_no
    cmp r9d, r10d; je .Lrem_no
    mov ecx, r8d
    mov edx, r9d
    call .Lrem_assign; jne .Lrem_no
    mov ecx, r9d
    mov edx, r10d
    call .Lrem_assign; jne .Lrem_no
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Lrem_no
    mov edi, r8d; call cg_fact_ok; test eax, eax; jz .Lrem_no
    mov edi, r9d; call cg_fact_ok; test eax, eax; jz .Lrem_no
    mov edi, r10d; call cg_fact_ok; test eax, eax; jz .Lrem_no

    push rbx
    push r13
    mov ebx, r8d
    mov r13d, r9d
    mov edi, r13d; call cg_load_var_rax
    mov edi, 1; call cg_rax_take
    mov edi, ebx; call cg_load_var_rax
    lea rdi, [rip + .Lrem_body]
    mov esi, .Lrem_end - .Lrem_body; call emit_bytes
    mov edi, ebx; call cg_store_var_rax
    mov edi, 0xC031; call emit_u16
    mov edi, r13d; call cg_store_var_rax
    mov edi, ebx; call cg_fact_kill
    mov edi, r13d; xor esi, esi; xor edx, edx; call cg_fact_put
    call cg_bchk_clear
    pop r13
    pop rbx
    mov eax, 1
    ret
.Lrem_no:
    xor eax, eax
    ret
# Advance one statement and set ZF only for an assignment ecx = edx.
.Lrem_assign:
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, -1; je 1f
    shl rax, NODE_SHIFT; add rax, r11
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne 2f
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne 2f
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, r11
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 2f
    cmp dword ptr [rcx + NODE_OFF_SYM], edx
2:  ret
1:  test rax, rax
    ret
.Lrem_body:
    test rcx, rcx
    jz .Lrem_end
    mov rdx, rax
    or rdx, rcx
    shr rdx, 32
    jnz .Lrem_wide
    mov edx, eax
    cmp eax, ecx
    jb .Lrem_rotate                         # a < b implies a % b == a
.Lrem_narrow:
    xor edx, edx
    div ecx
.Lrem_rotate:
    mov eax, ecx
    mov ecx, edx
    test ecx, ecx
    jnz .Lrem_narrow
    jmp .Lrem_end
.Lrem_wide:
    xor edx, edx
    cmp rcx, -1
    je 1f
    cqo
    idiv rcx
1:  mov rax, rcx
    mov rcx, rdx
    test rcx, rcx
    jnz .Lrem_wide
.Lrem_end:

