# compiler/backend/prog_str_analysis.s - Whole-program property scan and string arena analysis
#
# Shared across all backends (x86_64, arm64, x86_32, arm32, riscv64, riscv32).
# Scans functions and AST nodes to populate whole-program flags
# (cg_prog_is_mt, cg_prog_has_unsafe, cg_str_may_change, cg_str_reset_shared)
# and checks whether loops or functions can safely rewind the string arena.
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.equ CG_LSTR_MAX_VARS, 4096

SEC_BSS
.p2align 3
.global cg_prog_is_mt, cg_prog_has_unsafe, cg_str_may_change, cg_str_reset_shared
.global cg_str_conservative_reset, cg_lstr_evac_cnt, cg_lstr_evac_vars, cg_lstr_ok
cg_prog_is_mt:             .quad 0        # 1 if any parallel loop/accept/slice-dc/export-C exists in program
cg_prog_has_unsafe:        .quad 0        # 1 if any unsafe block exists in program
cg_str_may_change:         .quad 0        # same pointer can have a different length
cg_str_reset_shared:       .quad 0        # pointer keys can expire between calls
cg_str_conservative_reset: .quad 0        # set to 1 by backends that reset shared caches whenever cg_str_may_change != 0
cg_lstr_evac_cnt:          .quad 0        # count of outer plain TY_STR vars assigned in loop (0..4)
cg_lstr_evac_vars:         .space 4 * 4   # var_ids of outer plain TY_STR vars to evacuate
cg_lstr_ok:                .quad 0        # temp flag during cg_lstr_walk / cg_loop_str_reclaim_ok

cg_lstr_fn:                .quad 0
cg_lstr_vmeta:             .quad 0
cg_lstr_has_alloc:         .quad 0        # temp flag during cg_lstr_walk
cg_lstr_no_evac:           .quad 0        # 1 if loop cannot use evacuation (e.g. closure captures)
cg_lstr_seen_n:            .quad 0
cg_lstr_seen:              .space 64 * 4  # allocation-only call walk, one visit per function
cg_lstr_local:             .space CG_LSTR_MAX_VARS

SEC_TEXT

# cg_scan_prog_props()
# Scans the whole program to populate:
#   cg_prog_is_mt, cg_prog_has_unsafe, cg_str_may_change, cg_str_reset_shared.
# Backends that want conservative cache invalidation set cg_str_conservative_reset = 1
# before calling; this routine resets cg_str_conservative_reset to 0 before returning.
.global cg_scan_prog_props
cg_scan_prog_props:
    # Network receives reuse buffers. A write through an alias can also
    # change the first NUL without changing any of the string bindings.
    mov rax, qword ptr [rip + g_recv_used]
    mov qword ptr [rip + cg_str_may_change], rax
    # Untracked mutations (receives, extern calls, unsafe blocks, raw memory
    # writes, asm, pointer-to-string views) invalidate the shared caches on
    # every helper call. An explicit arena rewind already clears them at the
    # rewind site, so it only marks the program as string-mutable.
    mov qword ptr [rip + cg_str_reset_shared], rax
    mov qword ptr [rip + cg_prog_is_mt], 0
    mov qword ptr [rip + cg_prog_has_unsafe], 0
    mov rcx, qword ptr [rip + g_fn_count]
    mov rax, qword ptr [rip + g_fns]
    xor edx, edx
1:  cmp rdx, rcx; jae 2f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Ldmt_check_export
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
.Ldmt_check_export:
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT_C | FLAG_FN_ASYNC
    jnz .Ldmt_fn_mt
    cmp qword ptr [rip + g_single_core], 0
    jne 11f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    jz 11f
.Ldmt_fn_mt:
    mov qword ptr [rip + cg_prog_is_mt], 1
11: add rax, FN_SIZE; inc rdx; jmp 1b
2:  mov rcx, qword ptr [rip + g_node_count]
    mov rax, qword ptr [rip + g_nodes]
    xor edx, edx
3:  cmp rdx, rcx; jae .Ldmt_ret
    mov r8d, dword ptr [rax + NODE_OFF_KIND]
    cmp r8d, NODE_BLOCK; jne 31f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz 5f
    mov qword ptr [rip + cg_prog_has_unsafe], 1
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
    jmp 5f
31: cmp r8d, NODE_CALL; jne 32f
    mov r9d, dword ptr [rax + NODE_OFF_SYM]
    cmp r9d, BUILTIN_MEM_WRITE; je .Ldmt_write
    cmp r9d, BUILTIN_ASM; je .Ldmt_write
    cmp r9d, BUILTIN_OS_PTR_TO_STR; je .Ldmt_write
    cmp r9d, BUILTIN_OS_STR_REWIND; je .Ldmt_rewind
    cmp r9d, BUILTIN_SYNC_SPAWN; je .Ldmt_spawn
    sub r9d, BUILTIN_MEM_WRITE8
    cmp r9d, BUILTIN_MEM_WRITE32 - BUILTIN_MEM_WRITE8
    ja 5f
.Ldmt_write:
    mov qword ptr [rip + cg_str_may_change], 1
    mov qword ptr [rip + cg_str_reset_shared], 1
    jmp 5f
.Ldmt_rewind:
    mov qword ptr [rip + cg_str_may_change], 1
    jmp 5f
.Ldmt_spawn:
    mov qword ptr [rip + cg_prog_is_mt], 1
    jmp 5f
32: cmp qword ptr [rip + g_single_core], 0
    jne 5f
    cmp r8d, NODE_FOR_RANGE; jne 4f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz 5f
    mov qword ptr [rip + cg_prog_is_mt], 1
    jmp 5f
4:  cmp r8d, NODE_WHILE; jne 5f
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT
    jz 5f
    mov qword ptr [rip + cg_prog_is_mt], 1
5:  add rax, NODE_SIZE; inc rdx; jmp 3b
.Ldmt_ret:
    # A native caller can refill the same input array between exported
    # calls. Only the shared keys outlive the current stack frame.
    # Backends that clear shared string caches at every arena rewind site
    # leave cg_str_conservative_reset = 0 and need per-call resets only on
    # untracked mutations; x86-64 sets cg_str_conservative_reset = 1 so it
    # stays conservative and resets whenever cg_str_may_change is set.
    cmp qword ptr [rip + cg_str_conservative_reset], 0
    je .Ldmt_done
    mov rax, qword ptr [rip + cg_str_may_change]
    or qword ptr [rip + cg_str_reset_shared], rax
.Ldmt_done:
    mov qword ptr [rip + cg_str_conservative_reset], 0
    mov rdx, qword ptr [rip + g_target]
    xor eax, eax
    cmp edx, TARGET_OBJ
    sete al
    or rax, qword ptr [rip + cg_prog_is_mt]
    or rax, qword ptr [rip + cg_str_reset_shared]
    mov qword ptr [rip + cg_str_reset_shared], rax
    ret

# cg_ty_may_hold_str(edi=type_id) -> eax=1 if value of this type could hold/retain a `str` pointer
.global cg_ty_may_hold_str
cg_ty_may_hold_str:
    mov eax, edi
    and eax, 0xFF
    cmp eax, TY_VOID; je .Ltmhs_no
    cmp eax, TY_I64; je .Ltmhs_no
    cmp eax, TY_BOOL; je .Ltmhs_no
    cmp eax, TY_STR; je .Ltmhs_yes
    cmp eax, TY_I8; jb .Ltmhs_yes
    cmp eax, TY_F64; jbe .Ltmhs_no
    cmp eax, TY_SB; je .Ltmhs_no
    cmp eax, TY_MAP; je .Ltmhs_yes
    cmp eax, TY_SET; je .Ltmhs_yes
    cmp eax, TY_VEC_AGG; je .Ltmhs_yes
    cmp eax, TY_OPT_AGG; je .Ltmhs_yes
    cmp eax, TY_VEC_BASE + 16; jb .Ltmhs_elem
    cmp eax, TY_RES_BASE; jb .Ltmhs_elem
    sub eax, TY_RES_BASE
    cmp rax, qword ptr [rip + g_result_count]; jae .Ltmhs_yes
    cmp eax, TY_STRUCT_BASE - TY_RES_BASE; jae .Ltmhs_yes
    # A Result holds what its two types hold. Callers keep rcx and rdx.
    imul eax, eax, RES_SIZE
    push rcx
    lea rcx, [rip + g_results]
    add rcx, rax
    mov edi, dword ptr [rcx + RES_OFF_OK_TY]
    call cg_ty_may_hold_str
    test eax, eax; jnz 1f
    mov edi, dword ptr [rcx + RES_OFF_ERR_TY]
    call cg_ty_may_hold_str
1:  pop rcx
    ret
.Ltmhs_yes:
    mov eax, 1
    ret
.Ltmhs_elem:
    and eax, 15
    cmp eax, TY_STR; je .Ltmhs_yes
    cmp eax, TY_PTR; je .Ltmhs_yes
.Ltmhs_no:
    xor eax, eax
    ret

.global cg_lstr_walk
cg_lstr_walk:
    cmp rdi, -1; je .Llsw_ret
    cmp qword ptr [rip + cg_lstr_ok], 0; je .Llsw_ret
    push rbx
    push r12
    push r13
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp r13d, 3
    je .Llsw_overwrite
    cmp r13d, 1
    je .Llsw_p2
    # Pass 2 follows scalar-returning helpers for allocations only. Their
    # variable IDs belong to a different frame, so never record them here.
    cmp r13d, 2
    je 2f
    cmp eax, NODE_LET; jne 1f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_kids
    lea rcx, [rip + cg_lstr_local]
    mov byte ptr [rcx + rdx], 1
    jmp .Llsw_kids
1:  cmp eax, NODE_FOR_RANGE; je 11f
    cmp eax, NODE_FOR_EACH; je 11f
    cmp eax, NODE_TRY; jne 2f
11: mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_kids
    lea rcx, [rip + cg_lstr_local]
    mov byte ptr [rcx + rdx], 1
    jmp .Llsw_kids
2:  cmp eax, NODE_BINARY; jne 3f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS; jne .Llsw_kids
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; jne .Llsw_kids
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
3:  cmp eax, NODE_METHOD; jne 4f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN edx
    CASE edx, BUILTIN_STR_SLICE, 31f
    CASE edx, BUILTIN_STR_TRIM, 31f
    CASE edx, BUILTIN_STR_REPLACE, 31f
    CASE edx, BUILTIN_STR_UPPER, 31f
    CASE edx, BUILTIN_STR_LOWER, 31f
    CASE edx, BUILTIN_STR_SPLIT, 31f
    CASE edx, BUILTIN_TO_STRING, 31f
    CASE edx, BUILTIN_SB_TO_STR, 31f
    SWITCH_END
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_STR; jne .Llsw_kids # repeat and the rest
31: mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
4:  cmp eax, NODE_CLOSURE; jne 40f
    cmp dword ptr [r12 + NODE_OFF_AUX], 0; je .Llsw_kids
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    mov qword ptr [rip + cg_lstr_no_evac], 1
    jmp .Llsw_kids
40: cmp eax, NODE_CALL_IND; jne 401f
    mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids
401: cmp eax, NODE_CALL; jne .Llsw_kids
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_FS_READ_FILE; je 41f
    cmp edx, BUILTIN_FS_READ_LINE; je 41f
    cmp edx, BUILTIN_OS_EXEC_OUT; je 41f
    cmp edx, BUILTIN_FS_LIST_DIR; je 41f
    cmp edx, BUILTIN_OS_CWD; je 41f
    cmp edx, BUILTIN_TO_STRING; je 41f
    cmp edx, 0x10000; jb 402f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz 41f
    jmp .Llsw_kids
402: cmp rdx, qword ptr [rip + g_fn_count]; jae .Llsw_kids
    mov rcx, rdx; shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz 41f
    cmp qword ptr [rip + cg_lstr_has_alloc], 0; jne .Llsw_kids
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Llsw_kids
    # A helper can consume a string and return only its length. Follow
    # each callee once. Bound the search even for deeply recursive code.
    lea rdi, [rip + cg_lstr_seen]
    xor eax, eax
42: cmp rax, qword ptr [rip + cg_lstr_seen_n]; jae 43f
    cmp dword ptr [rdi + rax * 4], edx; je .Llsw_kids
    inc eax
    jmp 42b
43: cmp eax, 64; jae 41f
    mov dword ptr [rdi + rax * 4], edx
    inc qword ptr [rip + cg_lstr_seen_n]
    mov eax, dword ptr [rcx + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae 41f
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov esi, 2
    call cg_lstr_walk
    jmp .Llsw_kids
41: mov qword ptr [rip + cg_lstr_has_alloc], 1
    jmp .Llsw_kids

# A straight-line loop can keep its final iteration and discard all
# earlier ones if the outer string is always replaced and never read.
# Whitelist scalar expressions only. Reject branches, partial stores,
# calls, aliases and control transfers that could skip the replacement.
.Llsw_overwrite:
    cmp eax, NODE_BLOCK; je .Llsw_kids
    cmp eax, NODE_LET; je .Llsw_local_store
    cmp eax, NODE_ASSIGN; je .Llsw_local_store
    cmp eax, NODE_BINARY; je .Llsw_kids
    cmp eax, NODE_CAST; je .Llsw_kids
    cmp eax, NODE_UNARY; je .Llsw_kids
    cmp eax, NODE_INT; je .Llsw_done
    cmp eax, NODE_STR; je .Llsw_done
    cmp eax, NODE_BOOL; je .Llsw_done
    cmp eax, NODE_METHOD; je .Llsw_simple_method
    cmp eax, NODE_LEN; je .Llsw_scalar_read
    cmp eax, NODE_IDENT; jne .Llsw_bad
.Llsw_scalar_read:
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, dword ptr [rip + cg_lstr_evac_vars]; je .Llsw_bad
    jmp .Llsw_scalar
.Llsw_simple_method:
    cmp qword ptr [r12 + NODE_OFF_B], -1; jne .Llsw_bad
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_STR_LEN; je .Llsw_kids
    cmp edx, BUILTIN_TO_STRING; je .Llsw_kids
    jmp .Llsw_bad
.Llsw_local_store:
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
.Llsw_scalar:
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_bad
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_F64; ja .Llsw_bad
    jmp .Llsw_kids

.Llsw_p2:
    cmp eax, NODE_BLOCK; jne 20f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE; jnz .Llsw_bad
    jmp .Llsw_kids
20: cmp eax, NODE_RETURN; je 201f
    cmp eax, NODE_TRY_OP; jne 21f
    cmp dword ptr [r12 + NODE_OFF_SYM], 0; jne .Llsw_kids
201:
    mov rcx, qword ptr [rip + cg_lstr_fn]
    shl rcx, FN_SHIFT; add rcx, qword ptr [rip + g_fns]
    mov edi, dword ptr [rcx + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsw_bad
    jmp .Llsw_kids
21: cmp eax, NODE_ASSIGN; jne 22f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; jne .Llsw_kids
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    mov edi, dword ptr [rcx + rdx * 4]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    mov rcx, qword ptr [rip + cg_lstr_vmeta]
    cmp dword ptr [rcx + rdx * 4], TY_STR
    jne .Llsw_bad
    lea r8, [rip + cg_lstr_evac_vars]
    mov r9, qword ptr [rip + cg_lstr_evac_cnt]
    xor eax, eax
211: cmp rax, r9; jae 212f
    cmp dword ptr [r8 + rax * 4], edx; je .Llsw_kids
    inc eax; jmp 211b
212: cmp r9, 4; jae .Llsw_bad
    mov dword ptr [r8 + r9 * 4], edx
    inc r9
    mov qword ptr [rip + cg_lstr_evac_cnt], r9
    jmp .Llsw_kids
22: cmp eax, NODE_INDEX_ASSIGN; jne 23f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; jne .Llsw_kids
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsw_bad
    jmp .Llsw_kids
23: cmp eax, NODE_FIELD_ASSIGN; jne 24f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je .Llsw_bad
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Llsw_bad
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; je .Llsw_bad
    jmp .Llsw_kids
24: cmp eax, NODE_METHOD; jne 25f
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, BUILTIN_VEC_PUSH; je 241f
    cmp edx, BUILTIN_MAP_SET; je 241f
    cmp edx, BUILTIN_SET_ADD; jne .Llsw_kids
241:
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    cmp rcx, -1; je .Llsw_bad
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rcx + NODE_OFF_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jz .Llsw_kids
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Llsw_bad
    mov edx, dword ptr [rcx + NODE_OFF_SYM]
    cmp edx, CG_LSTR_MAX_VARS; jae .Llsw_bad
    lea rcx, [rip + cg_lstr_local]
    cmp byte ptr [rcx + rdx], 0; je .Llsw_bad
    jmp .Llsw_kids
25: cmp eax, NODE_CALL_IND; jne 250f
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsw_bad
    jmp .Llsw_kids
250: cmp eax, NODE_CALL; jne .Llsw_kids
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp edx, 0x10000; jb 251f
    cmp edx, BUILTIN_ADDR_OF; je .Llsw_bad
    cmp edx, BUILTIN_FN_PTR; je .Llsw_bad
    cmp edx, BUILTIN_ASM; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE8; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE16; je .Llsw_bad
    cmp edx, BUILTIN_MEM_WRITE32; je .Llsw_bad
    jmp .Llsw_kids
251:
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsw_bad
    cmp rdx, qword ptr [rip + g_fn_count]; jae .Llsw_bad
    shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_EXPORT_C | (0xFF << FN_MUT_SHIFT)
    jnz .Llsw_bad
    mov ecx, dword ptr [rdx + FN_OFF_NPARAMS]
    xor ebx, ebx
252: cmp ebx, ecx; jae .Llsw_kids
    movzx edi, byte ptr [rdx + FN_OFF_PTYPES + rbx]
    cmp edi, TY_PTR; je .Llsw_bad
    cmp edi, TY_F64; jbe 253f
    cmp edi, TY_SLICE_BASE; jb .Llsw_bad
    cmp edi, TY_MSLICE_BASE; jae .Llsw_bad
253: inc ebx; jmp 252b

.Llsw_kids:
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK; je .Llsw_list_a
    cmp eax, NODE_ARRAY_LIT; je .Llsw_list_a
    cmp eax, NODE_STRUCT_LIT; je .Llsw_list_a
    cmp eax, NODE_ENUM_VAL; je .Llsw_list_a
    cmp eax, NODE_CALL; je .Llsw_list_a
    cmp eax, NODE_METHOD; je .Llsw_meth
    cmp eax, NODE_CALL_IND; je .Llsw_meth
    cmp eax, NODE_SWITCH; je .Llsw_sw
    cmp eax, NODE_MATCH;  je .Llsw_sw
    cmp eax, NODE_IF; je .Llsw_abc
    cmp eax, NODE_FOR; je .Llsw_abcd
    cmp eax, NODE_FOR_RANGE; je .Llsw_abc
    cmp eax, NODE_FOR_EACH; je .Llsw_ac
    cmp eax, NODE_WHILE; je .Llsw_ab
    cmp eax, NODE_TRY; je .Llsw_ab
    cmp eax, NODE_BINARY; je .Llsw_ab
    cmp eax, NODE_COALESCE; je .Llsw_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Llsw_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Llsw_ab
    cmp eax, NODE_LET; je .Llsw_a
    cmp eax, NODE_ASSIGN; je .Llsw_a
    cmp eax, NODE_RETURN; je .Llsw_a
    cmp eax, NODE_EXPR_STMT; je .Llsw_a
    cmp eax, NODE_UNARY; je .Llsw_a
    cmp eax, NODE_CAST; je .Llsw_a
    cmp eax, NODE_INDEX; je .Llsw_a
    cmp eax, NODE_FIELD; je .Llsw_a
    cmp eax, NODE_FIELD_INIT; je .Llsw_a
    cmp eax, NODE_OPT_WRAP; je .Llsw_a
    cmp eax, NODE_RES_OK; je .Llsw_a
    cmp eax, NODE_RES_ERR; je .Llsw_a
    cmp eax, NODE_TRY_OP; je .Llsw_a
    cmp eax, NODE_AWAIT; je .Llsw_a
    jmp .Llsw_done
.Llsw_meth:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp .Llsw_list_loop
.Llsw_sw:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Llsw_sw_loop:
    cmp rbx, -1; je .Llsw_done
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Llsw_sw_loop
.Llsw_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Llsw_list_loop:
    cmp rbx, -1; je .Llsw_done
    mov rdi, rbx; mov esi, r13d; call cg_lstr_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Llsw_list_loop
.Llsw_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov esi, r13d; call cg_lstr_walk
.Llsw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
.Llsw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call cg_lstr_walk
.Llsw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    jmp .Llsw_done
.Llsw_ac:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, r13d; call cg_lstr_walk
    jmp .Llsw_done
.Llsw_bad:
    mov qword ptr [rip + cg_lstr_ok], 0
.Llsw_done:
    pop r13
    pop r12
    pop rbx
.Llsw_ret:
    ret

# cg_check_str_loop(rdi=loop, rsi=function index, rdx=variable types)
# Returns: 0 = cannot reclaim, 1 = plain rewind, 2 = evacuating rewind (cg_lstr_evac_cnt in 1..4)
# Caller limits: ARM64 evacuates 1..4 strings; x86-64 evacuates at most 1 (straight-line overwrite
# via cg_loop_str_reclaim_ok); x86-32, ARM32, RV32 and RV64 accept only plain rewind (1, 0 moved).
.global cg_check_str_loop
cg_check_str_loop:
    cmp qword ptr [rip + cg_prog_is_mt], 0; jne .Llsr_no
    mov qword ptr [rip + cg_lstr_fn], rsi
    mov qword ptr [rip + cg_lstr_vmeta], rdx
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE; je 2f
    cmp eax, NODE_FOR; je 3f
    cmp eax, NODE_FOR_RANGE; jne .Llsr_pop_no
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP; jnz .Llsr_pop_no
    mov rbx, qword ptr [r12 + NODE_OFF_C]
    jmp 4f
2:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT; jnz .Llsr_pop_no
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp 4f
3:  mov rbx, qword ptr [r12 + NODE_OFF_D]
4:  cmp rbx, -1; je .Llsr_pop_no
    mov rax, qword ptr [rip + cg_lstr_fn]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    movzx esi, word ptr [rax + FN_OFF_NVARS]
    cmp esi, CG_LSTR_MAX_VARS; jbe 40f
    mov esi, CG_LSTR_MAX_VARS
40: lea rdi, [rip + cg_lstr_local]
    call mem_zero
    mov qword ptr [rip + cg_lstr_seen_n], 0
    mov qword ptr [rip + cg_lstr_has_alloc], 0
    mov qword ptr [rip + cg_lstr_evac_cnt], 0
    mov qword ptr [rip + cg_lstr_no_evac], 0
    mov qword ptr [rip + cg_lstr_ok], 1
    mov rdi, rbx; xor esi, esi; call cg_lstr_walk
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE; jne 50f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; xor esi, esi; call cg_lstr_walk
    jmp 5f
50: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR; jne 5f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; xor esi, esi; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; xor esi, esi; call cg_lstr_walk
5:  cmp qword ptr [rip + cg_lstr_has_alloc], 0; je .Llsr_pop_no
    mov rdi, rbx; mov esi, 1; call cg_lstr_walk
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_WHILE; jne 60f
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, 1; call cg_lstr_walk
    jmp 6f
60: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR; jne 6f
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, 1; call cg_lstr_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov esi, 1; call cg_lstr_walk
6:  mov rax, qword ptr [rip + cg_lstr_ok]
    test eax, eax; jz 69f
    cmp qword ptr [rip + cg_lstr_evac_cnt], 0; je 69f
    cmp qword ptr [rip + cg_lstr_no_evac], 0; jne 68f
    mov eax, 2
    jmp 69f
68: xor eax, eax
69: pop r12
    pop rbx
    ret
.Llsr_pop_no:
    pop r12
    pop rbx
.Llsr_no:
    xor eax, eax
    ret

# cg_check_str_fn(rdi=fn_idx, rsi=vmeta) -> eax (1 if safe to rewind string arena on every return)
.global cg_check_str_fn
cg_check_str_fn:
    cmp qword ptr [rip + cg_prog_is_mt], 0; jne .Llsr_no
    cmp qword ptr [rip + cg_prog_has_unsafe], 0; jne .Llsr_no
    push rbx
    push r12
    mov qword ptr [rip + cg_lstr_fn], rdi
    mov qword ptr [rip + cg_lstr_vmeta], rsi
    mov r12, rdi
    shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_EXPORT_C | FLAG_FN_SRET | (0xFF << FN_MUT_SHIFT)
    jnz .Llsr_pop_no
    mov edi, dword ptr [r12 + FN_OFF_RET_TYPE]
    call cg_ty_may_hold_str
    test eax, eax; jnz .Llsr_pop_no
    # Reject functions taking mutable/pointer/aggregate parameters that could receive a string
    mov ecx, dword ptr [r12 + FN_OFF_NPARAMS]
    cmp ecx, 8; ja .Llsr_pop_no
    xor ebx, ebx
.Lcsf_pchk:
    cmp ebx, ecx; jae .Lcsf_pok
    movzx edi, byte ptr [r12 + FN_OFF_PTYPES + rbx]
    cmp edi, TY_PTR; je .Llsr_pop_no
    cmp edi, TY_F64; jbe 1f
    cmp edi, TY_SLICE_BASE; jb .Llsr_pop_no
    cmp edi, TY_MSLICE_BASE; jae .Llsr_pop_no
1:  inc ebx; jmp .Lcsf_pchk
.Lcsf_pok:
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae .Llsr_pop_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_B]   # body block
    cmp rbx, -1; je .Llsr_pop_no
    # Treat all function vars [0..nvars) as local to the function
    movzx ecx, word ptr [r12 + FN_OFF_NVARS]
    cmp ecx, CG_LSTR_MAX_VARS; jae .Llsr_pop_no
    lea rdi, [rip + cg_lstr_local]
    xor eax, eax
2:  cmp eax, ecx; jae 3f
    mov byte ptr [rdi + rax], 1
    inc eax; jmp 2b
3:  mov qword ptr [rip + cg_lstr_seen_n], 0
    mov qword ptr [rip + cg_lstr_has_alloc], 0
    mov qword ptr [rip + cg_lstr_evac_cnt], 0
    mov qword ptr [rip + cg_lstr_no_evac], 0
    mov qword ptr [rip + cg_lstr_ok], 1
    mov rdi, rbx; mov esi, 2; call cg_lstr_walk
    cmp qword ptr [rip + cg_lstr_has_alloc], 0; je .Llsr_pop_no
    mov rdi, rbx; mov esi, 1; call cg_lstr_walk
    mov rax, qword ptr [rip + cg_lstr_ok]
    pop r12
    pop rbx
    ret
