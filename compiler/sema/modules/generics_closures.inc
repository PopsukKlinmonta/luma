# compiler/sema/modules/generics_closures.inc — Generics, indirect calls, lambdas & FP
# --- Generic Function Monomorphization (compile-time specialization) ---
# sema_find_gfn_in_mod(rdi=ptr, rsi=len, edx=mod, ecx=need_export) -> rax (gfn_idx or -1)
sema_find_gfn_in_mod:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    mov r15d, ecx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + s_gfn_count]
    jae 2f
    mov rax, rbx
    shl rax, 5
    lea r8, [rip + s_gfns]
    add r8, rax
    cmp dword ptr [r8 + 24], r14d
    jne 5f
    test r15d, r15d
    jz 6f
    mov eax, dword ptr [r8 + 0]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_EXPORT
    jz 5f
6:  mov rdi, qword ptr [r8 + 8]
    mov esi, dword ptr [r8 + 16]
    mov rdx, r12
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
5:  inc rbx
    jmp 1b
2:  mov rax, -1
    jmp 4f
3:  mov rax, rbx
4:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_gfn(rdi=ptr, rsi=len) -> rax (gfn_idx or -1, scoped to g_cur_mod and its explicit imports, issue #521)
sema_find_gfn:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov edx, dword ptr [rip + g_cur_mod]
    xor ecx, ecx
    call sema_find_gfn_in_mod
    cmp rax, -1
    jne 9f
    # Not defined in current module: check explicit imports for an exported generic template
    mov rdi, r12
    mov esi, r13d
    call sema_find_import
    test rax, rax
    js 8f
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov edx, dword ptr [rax + IMP_OFF_TARGET]
    mov ecx, dword ptr [rax + IMP_OFF_REMOTE]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    mov ecx, 1
    call sema_find_gfn_in_mod
    jmp 9f
8:  mov rax, -1
9:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_clone_list(rdi=head_node_idx, rsi=targs_ptr) -> rax (new_head_idx or -1)
sema_clone_list:
    cmp rdi, -1
    jne 1f
    mov rax, -1
    ret
1:  push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                            # cur orig idx
    mov r12, rsi                            # targs_ptr
    mov r13, -1                             # new head
    mov r14, -1                             # new tail
.Lscl_loop:
    cmp rbx, -1
    je .Lscl_done
    mov rdi, rbx
    mov rsi, r12
    call sema_clone_ast
    mov r15, rax                            # new node idx
    cmp r13, -1
    jne 2f
    mov r13, r15
    mov r14, r15
    jmp 3f
2:  mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r14, r15
3:  mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lscl_loop
.Lscl_done:
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_clone_ast(rdi=orig_node_idx, rsi=targs_ptr) -> rax (new_node_idx or -1)
sema_clone_ast:
    cmp rdi, -1
    jne 1f
    mov rax, -1
    ret
1:  push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                            # orig idx
    mov r13, rsi                            # targs_ptr
    # Allocate fresh 64B node and memcpy raw fields from orig
    mov rax, r12
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_KIND]
    mov esi, dword ptr [rax + NODE_OFF_TOK]
    call node_alloc
    mov r14, rax                            # new idx
    mov r15, rdx                            # new ptr
    mov rbx, r12
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]      # orig ptr
    # Copy 8 qwords (64 bytes)
    mov rcx, 8
    mov rdi, r15
    mov rsi, rbx
    rep movsq
    mov dword ptr [r15 + NODE_OFF_NEXT], -1
    # Substitute NODE_OFF_TYPE
    mov edi, dword ptr [r15 + NODE_OFF_TYPE]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_TYPE], eax

    mov eax, dword ptr [r15 + NODE_OFF_KIND]
    cmp eax, NODE_FN;           je .Lsca_fn
    cmp eax, NODE_CAST;         je .Lsca_cast
    cmp eax, NODE_CALL;         je .Lsca_call
    cmp eax, NODE_METHOD;       je .Lsca_meth
    cmp eax, NODE_CALL_IND;     je .Lsca_meth
    cmp eax, NODE_CLOSURE;      je .Lsca_closure
    cmp eax, NODE_BLOCK;        je .Lsca_list_a
    cmp eax, NODE_ARRAY_LIT;    je .Lsca_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lsca_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lsca_list_a
    cmp eax, NODE_SWITCH;       je .Lsca_sw
    cmp eax, NODE_MATCH;        je .Lsca_sw
    cmp eax, NODE_CASE;         je .Lsca_case
    cmp eax, NODE_IF;           je .Lsca_abc
    cmp eax, NODE_FOR_RANGE;    je .Lsca_abc
    cmp eax, NODE_SLICE_EXPR;   je .Lsca_abc
    cmp eax, NODE_FOR;          je .Lsca_abcd
    cmp eax, NODE_FOR_EACH;     je .Lsca_ac
    cmp eax, NODE_WHILE;        je .Lsca_ab
    cmp eax, NODE_TRY;          je .Lsca_ab
    cmp eax, NODE_BINARY;       je .Lsca_ab
    cmp eax, NODE_COALESCE;     je .Lsca_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Lsca_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lsca_ab
    cmp eax, NODE_LET;          je .Lsca_a
    cmp eax, NODE_ASSIGN;       je .Lsca_a
    cmp eax, NODE_RETURN;       je .Lsca_a
    cmp eax, NODE_EXPR_STMT;    je .Lsca_a
    cmp eax, NODE_UNARY;        je .Lsca_a
    cmp eax, NODE_INDEX;        je .Lsca_index
    cmp eax, NODE_FIELD;        je .Lsca_a
    cmp eax, NODE_FIELD_INIT;   je .Lsca_a
    cmp eax, NODE_OPT_WRAP;     je .Lsca_a
    cmp eax, NODE_RES_OK;       je .Lsca_a
    cmp eax, NODE_RES_ERR;      je .Lsca_a
    cmp eax, NODE_TRY_OP;       je .Lsca_a
    cmp eax, NODE_AWAIT;        je .Lsca_a
    jmp .Lsca_done

.Lsca_fn:
    and dword ptr [r15 + NODE_OFF_FLAGS], ~FLAG_GENERIC
    mov edi, dword ptr [r15 + NODE_OFF_C]
    mov rsi, r13
    call ty_subst_raw
    mov qword ptr [r15 + NODE_OFF_C], rax
    mov qword ptr [r15 + NODE_OFF_D], 0
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_closure:
    mov edi, dword ptr [r15 + NODE_OFF_C]
    mov rsi, r13
    call ty_subst_raw
    mov qword ptr [r15 + NODE_OFF_C], rax
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_cast:
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_EXTRA], eax
    jmp .Lsca_a
.Lsca_call:
    # Substitute Vec<T>.new() element type stored in NODE_OFF_AUX
    cmp dword ptr [r15 + NODE_OFF_SYM], BUILTIN_VEC_NEW
    jne 10f
    mov edi, dword ptr [r15 + NODE_OFF_AUX]
    mov rsi, r13
    call ty_subst_raw
    mov dword ptr [r15 + NODE_OFF_AUX], eax
10: # Substitute explicit nested generic call type args if NODE_OFF_C != 0
    mov rcx, qword ptr [r15 + NODE_OFF_C]
    test rcx, rcx
    jz .Lsca_list_a
    dec rcx
    mov rax, qword ptr [rip + g_call_targ_cnt]
    cmp rax, 256; jae .Lsca_list_a
    inc qword ptr [rip + g_call_targ_cnt]
    lea rdx, [rax + 1]
    mov qword ptr [r15 + NODE_OFF_C], rdx
    imul r8, rcx, 24
    imul r9, rax, 24
    lea r10, [rip + g_call_targs]
    add r8, r10
    add r9, r10
    mov edx, dword ptr [r8 + 0]
    mov dword ptr [r9 + 0], edx
    xor ecx, ecx
.Lsca_ct_loop:
    cmp ecx, edx; jae .Lsca_list_a
    push rcx; push rdx; push r8; push r9
    mov edi, dword ptr [r8 + 4 + rcx * 4]
    mov rsi, r13
    call ty_subst_raw
    pop r9; pop r8; pop rdx; pop rcx
    mov dword ptr [r9 + 4 + rcx * 4], eax
    inc ecx
    jmp .Lsca_ct_loop
.Lsca_meth:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_done
.Lsca_sw:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
    jmp .Lsca_done
.Lsca_case:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_B], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
    jmp .Lsca_done
.Lsca_list_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_list
    mov qword ptr [r15 + NODE_OFF_A], rax
    jmp .Lsca_done
.Lsca_abcd:
    mov rdi, qword ptr [rbx + NODE_OFF_D]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_D], rax
.Lsca_abc:
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
.Lsca_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_B], rax
.Lsca_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    jmp .Lsca_done
.Lsca_index:
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    test rdi, rdi
    jz .Lsca_a
    dec rdi
    mov rsi, r13
    call sema_clone_ast
    inc rax
    mov qword ptr [r15 + NODE_OFF_B], rax
    jmp .Lsca_a
.Lsca_ac:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_A], rax
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r13; call sema_clone_ast
    mov qword ptr [r15 + NODE_OFF_C], rax
.Lsca_done:
    mov rax, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_call_gfn(edi=gfn_idx, rsi=call_node_ptr) -> rax (concrete fn_idx or -1)
sema_call_gfn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # [rsp+0..15]=targs[4], [rsp+16]=gfn_idx, [rsp+24]=gfn_ptr
    mov eax, edi
    mov qword ptr [rsp + 16], rax
    shl rax, 5
    lea rcx, [rip + s_gfns]
    add rax, rcx
    mov qword ptr [rsp + 24], rax
    mov r12, rax                            # gfn_ptr
    mov r13, rsi                            # call_node_ptr
    mov r14d, dword ptr [r12 + 4]           # ntparams
    mov dword ptr [rsp + 0], -1
    mov dword ptr [rsp + 4], -1
    mov dword ptr [rsp + 8], -1
    mov dword ptr [rsp + 12], -1

    # 1. Explicit type args (`NODE_OFF_C != 0`) or automatic inference from evaluated arg types
    mov rcx, qword ptr [r13 + NODE_OFF_C]
    test rcx, rcx
    jz .Lscg_infer
    dec rcx
    imul rcx, rcx, 24
    lea rax, [rip + g_call_targs]
    add rax, rcx
    cmp dword ptr [rax + 0], r14d
    jne .Lscg_err
    xor ecx, ecx
1:  cmp ecx, r14d; jae .Lscg_have_targs
    mov edx, dword ptr [rax + 4 + rcx * 4]
    mov dword ptr [rsp + rcx * 4], edx
    inc ecx
    jmp 1b

.Lscg_infer:
    # Walk template NODE_PARAM list alongside call argument list
    mov eax, dword ptr [r12 + 0]            # template NODE_FN idx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rax + NODE_OFF_A]    # cur param idx
    mov r9, qword ptr [r13 + NODE_OFF_A]    # cur arg idx
.Lscg_inf_loop:
    cmp r8, -1; je .Lscg_inf_chk
    cmp r9, -1; je .Lscg_inf_chk
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdx, r9; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE] # param type
    mov esi, dword ptr [rdx + NODE_OFF_TYPE] # concrete arg type
    movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    movsxd r9, dword ptr [rdx + NODE_OFF_NEXT]
    push r8; push r9
    lea rdx, [rsp + 16]                     # targs_ptr
    call sema_infer_match
    pop r9; pop r8
    jmp .Lscg_inf_loop

.Lscg_inf_chk:
    xor ecx, ecx
6:  cmp ecx, r14d; jae .Lscg_have_targs
    cmp dword ptr [rsp + rcx * 4], -1
    je .Lscg_err
    inc ecx
    jmp 6b

.Lscg_have_targs:
    # 1b. Enforce generic trait bounds `<T: Trait1 + Trait2>`
    mov eax, dword ptr [r12 + 0]            # template NODE_FN idx
    xor rbx, rbx
.Lscg_bfind:
    cmp rbx, qword ptr [rip + g_gfn_bound_cnt]
    jae .Lscg_bcheck_done
    imul rcx, rbx, 40
    lea r8, [rip + g_gfn_bounds]; add r8, rcx
    cmp dword ptr [r8 + 0], eax
    jne .Lscg_bnext
    # Found bounds entry in r8! Check each type param k = 0..r14d-1
    xor ecx, ecx
.Lscg_bparam:
    cmp ecx, r14d; jae .Lscg_bcheck_done
    mov r9, qword ptr [r8 + 8 + rcx * 8]    # trait bitmask for param k
    test r9, r9; jz .Lscg_bp_next
    mov r10d, dword ptr [rsp + rcx * 4]     # concrete type_id for param k
    xor r11d, r11d                          # trait_id 0..63
.Lscg_bbit:
    test r9, r9; jz .Lscg_bp_next
    test r9, 1; jz .Lscg_bbit_sh
    cmp r10d, 256; jae .Lscg_bfail
    mov rax, r11; shl rax, 8; add rax, r10
    lea rdx, [rip + g_trait_impls]
    cmp byte ptr [rdx + rax], 0
    jne .Lscg_bbit_sh
.Lscg_bfail:
    push rcx; push r8; push r9; push r10; push r11
    mov edi, dword ptr [r13 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_tbound_code]
    lea rdx, [rip + .Le_tbound_title]
    lea rcx, [rip + .Le_tbound_cause]
    lea r8, [rip + .Le_tbound_help]
    xor r9d, r9d
    call diag_report_fn
    pop r11; pop r10; pop r9; pop r8; pop rcx
.Lscg_bbit_sh:
    shr r9, 1
    inc r11d
    jmp .Lscg_bbit
.Lscg_bp_next:
    inc ecx
    jmp .Lscg_bparam
.Lscg_bnext:
    inc rbx
    jmp .Lscg_bfind
.Lscg_bcheck_done:
    # 2. Check monomorphization cache s_gfn_insts
    mov r15d, dword ptr [rsp + 16]          # gfn_idx
    xor ebx, ebx
.Lscg_cache:
    cmp rbx, qword ptr [rip + s_gfn_inst_cnt]
    jae .Lscg_mono
    imul rcx, rbx, 24
    lea r8, [rip + s_gfn_insts]
    add r8, rcx
    cmp dword ptr [r8 + 0], r15d
    jne .Lscg_cnext
    xor ecx, ecx
.Lscg_ccmp:
    cmp ecx, r14d; jae .Lscg_chit
    mov edx, dword ptr [r8 + 4 + rcx * 4]
    cmp edx, dword ptr [rsp + rcx * 4]
    jne .Lscg_cnext
    inc ecx
    jmp .Lscg_ccmp
.Lscg_chit:
    mov eax, dword ptr [r8 + 20]            # cached concrete fn_idx
    jmp .Lscg_ret
.Lscg_cnext:
    inc rbx
    jmp .Lscg_cache

.Lscg_mono:
    # 3. Clone template AST with concrete type substitutions
    mov edi, dword ptr [r12 + 0]            # template NODE_FN idx
    mov rsi, rsp                            # targs_ptr
    call sema_clone_ast
    mov r13, rax                            # cloned NODE_FN idx
    # Register cloned NODE_FN into g_fns[g_fn_count++] (Pass 2 loop checks it automatically!)
    mov rbx, qword ptr [rip + g_fn_count]
    cmp rbx, FN_MAX - 1
    jae .Lsema_full
    inc qword ptr [rip + g_fn_count]
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    # Build mangled concrete fn name "origName$<fn_idx>" in str_pool
    push rax                                # save cloned node ptr
    mov ecx, dword ptr [r12 + 16]           # orig name_len
    lea edi, [ecx + 10]
    call str_pool_alloc
    mov r8, rax
    mov rdi, r8
    mov rsi, qword ptr [r12 + 8]
    mov ecx, dword ptr [r12 + 16]
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov eax, ebx
    mov ecx, 100
    xor edx, edx
    div ecx
    add al, '0'; mov byte ptr [rdi], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [rdi + 1], al
    add dl, '0'; mov byte ptr [rdi + 2], dl
    mov r9d, dword ptr [r12 + 16]
    add r9d, 4
    pop r10                                 # cloned NODE_FN ptr
    # Fill FnSym entry in g_fns[rbx]
    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]
    mov qword ptr [r15 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r15 + FN_OFF_NAME_LEN], r9d
    mov eax, dword ptr [r12 + 20]
    mov dword ptr [r15 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r15 + FN_OFF_NODE], r13d
    mov eax, dword ptr [r10 + NODE_OFF_C]
    mov dword ptr [r15 + FN_OFF_RET_TYPE], eax
    mov eax, dword ptr [r10 + NODE_OFF_EXTRA]
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov eax, dword ptr [r10 + NODE_OFF_FLAGS]
    mov dword ptr [r15 + FN_OFF_FLAGS], eax
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_VMETA], 0
    mov eax, dword ptr [r12 + 24]
    mov word ptr [r15 + FN_OFF_MOD], ax
    # Set FLAG_FN_SRET if aggregate return
    mov edi, dword ptr [r15 + FN_OFF_RET_TYPE]
    call ty_sret_size
    test eax, eax
    jz 7f
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
7:  # Populate FN_OFF_PTYPES & FLAG_FN_SLICE_PARAMS from cloned NODE_PARAM list
    mov rcx, qword ptr [r10 + NODE_OFF_A]
    xor edx, edx
8:  cmp rcx, -1; je 9f
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [rax + NODE_OFF_TYPE]
    movzx r9d, r8b
    cmp r9d, TY_SLICE_BASE; jb 81f
    cmp r9d, TY_ARRAY_BASE
    jb .Lscg_slice_param
    cmp r9d, TY_ARRAY_BASE + 16
    jae 81f
    # Type inference may specialize a bare T to an array. It has no
    # by-value parameter convention, just like an explicit fixed array.
    push rax
    push rdx
    call sema_array_param_error
    pop rdx
    pop rax
    mov r8d, TY_I64
    jmp 81f
.Lscg_slice_param:
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
81: cmp edx, 8; jae 82f
    mov byte ptr [r15 + FN_OFF_PTYPES + rdx], r8b
    inc edx
82: movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
9:  # Record cache entry in s_gfn_insts
    mov rcx, qword ptr [rip + s_gfn_inst_cnt]
    cmp rcx, GFN_INST_MAX; jae 91f
    inc qword ptr [rip + s_gfn_inst_cnt]
    imul rcx, rcx, 24
    lea r8, [rip + s_gfn_insts]
    add r8, rcx
    mov eax, dword ptr [rsp + 16]
    mov dword ptr [r8 + 0], eax
    mov eax, dword ptr [rsp + 0];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsp + 4];  mov dword ptr [r8 + 8], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [r8 + 12], eax
    mov eax, dword ptr [rsp + 12]; mov dword ptr [r8 + 16], eax
    mov dword ptr [r8 + 20], ebx
91: mov rax, rbx
    jmp .Lscg_ret
.Lscg_err:
    mov rax, -1
.Lscg_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_find_struct_method(edi=sid, rsi=mname_ptr, edx=mname_len) -> rax (fn_idx or -1)
sema_find_struct_method:
    push rbp
    mov rbp, rsp
    sub rsp, 272
    push rbx
    push r12
    push r13
    push r14
    mov eax, edi
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    add rcx, rax
    mov r12, qword ptr [rcx + STRUCT_OFF_NAME_PTR]
    mov r13d, dword ptr [rcx + STRUCT_OFF_NAME_LEN]
    mov ebx, dword ptr [rcx + STRUCT_OFF_FLAGS]
    shr ebx, 16                             # struct's defining module id
    lea eax, [r13d + edx + 1]
    cmp eax, 256
    jae .Lsfsm_none
    mov r14d, eax                           # total mangled len
    lea rdi, [rbp - 264]
    push rsi
    push rdx
    mov rsi, r12
    mov ecx, r13d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    pop rcx
    pop rsi
    rep movsb
    push qword ptr [rip + g_cur_mod]
    mov qword ptr [rip + g_cur_mod], rbx
    lea rdi, [rbp - 264]
    mov esi, r14d
    call sema_find_fn
    pop qword ptr [rip + g_cur_mod]
    cmp rax, BUILTIN_BASE
    jae .Lsfsm_none
    jmp .Lsfsm_ret
.Lsfsm_none:
    mov rax, -1
.Lsfsm_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lse_c_user:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rbx, rax
    shl rbx, FN_SHIFT
    add rbx, qword ptr [rip + g_fns]
    SEM_LSP_USE r12, rbx, FN_OFF_DEF_TOK

    # Safety check: calling `unsafe fn` outside `unsafe { ... }`
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_UNSAFE
    jz .Lse_cu_arity
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_cu_arity
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_fn_title]
    lea rcx, [rip + .Le_unsafe_fn_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    call diag_report_fn

.Lse_cu_arity:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, dword ptr [rbx + FN_OFF_NPARAMS]
    je .Lse_cu_ptypes
    ja .Lse_cu_bad_arity
    # The callee has been resolved, including imports and desugared methods.
    # Walk the supplied prefix and append private copies of the remaining
    # literals. Each caller needs independent NEXT links and optional slots.
    mov eax, dword ptr [rbx + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                       # previous argument pointer, or 0
.Lse_cu_skip_supplied:
    cmp r15, -1
    je .Lse_cu_bad_arity
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    cmp r13, -1
    je .Lse_cu_default
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    mov r14, r13
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r14 + NODE_OFF_NEXT]
    jmp .Lse_cu_skip_supplied
.Lse_cu_default:
    mov r13, qword ptr [r15 + NODE_OFF_A]
    test r13, r13
    jz .Lse_cu_bad_arity
    dec r13
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r13 + NODE_OFF_KIND]
    mov esi, dword ptr [r13 + NODE_OFF_TOK]
    call node_alloc
    mov ecx, dword ptr [r13 + NODE_OFF_FLAGS]
    mov dword ptr [rdx + NODE_OFF_FLAGS], ecx
    mov ecx, dword ptr [r13 + NODE_OFF_TYPE]
    mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov rcx, qword ptr [r13 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov rcx, qword ptr [r13 + NODE_OFF_B]
    mov qword ptr [rdx + NODE_OFF_B], rcx
    test r14, r14
    jz .Lse_cu_default_head
    mov dword ptr [r14 + NODE_OFF_NEXT], eax
    jmp .Lse_cu_default_next
.Lse_cu_default_head:
    mov qword ptr [r12 + NODE_OFF_A], rax
.Lse_cu_default_next:
    mov r14, rdx
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    cmp r15, -1
    je .Lse_cu_ptypes
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    jmp .Lse_cu_default
.Lse_cu_bad_arity:
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    call diag_report_fn
    jmp .Lse_cu_ret

.Lse_cu_ptypes:
    # Verify argument types match parameter types (walk NODE_PARAM list to support >8 extern params)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov eax, dword ptr [rbx + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # current NODE_PARAM idx
.Lse_pt_loop:
    cmp r13, -1
    je .Lse_check_borrows
    cmp r15, -1
    je .Lse_cu_ret
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    mov r14d, dword ptr [rax + NODE_OFF_FLAGS]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    movzx ecx, sil
    cmp ecx, TY_SLICE_BASE
    jb .Lse_pt_scalar
    cmp ecx, TY_ARRAY_BASE
    jae .Lse_pt_scalar
    mov rdi, r13
    call sema_slice_arg
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    jmp .Lse_pt_next
.Lse_pt_scalar:
    mov rdi, r13
    call sema_coerce
    mov rcx, rax
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp ecx, -1
    je .Lse_pt_tyerr
    # If parameter is `mut p: Struct`, verify caller passed a mutable variable (or field of one)
    test r14d, FLAG_MUT
    jz .Lse_pt_next
    mov rdx, rax
.Lse_pt_mut_walk:
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_FIELD
    jne 1f
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    jmp .Lse_pt_mut_walk
1:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_pt_mut_err
    push rax
    mov eax, dword ptr [rdx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lse_pt_mut_err_pop
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jz .Lse_pt_mut_err_pop
    movzx ecx, byte ptr [rax + VAR_OFF_TYPE]
    cmp ecx, TY_VEC_BASE; jbe 2f
    cmp ecx, TY_MAP; jae 2f
    inc dword ptr [rax + VAR_OFF_VEC_BORROWS]
2:  pop rax
    jmp .Lse_pt_next
.Lse_pt_mut_err_pop:
    pop rax
.Lse_pt_mut_err:
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_mut_arg_title]
    lea rcx, [rip + .Le_mut_arg_cause]
    lea r8, [rip + .Le_mut_arg_help]
    push rax
    call diag_report_fn
    pop rax
    jmp .Lse_pt_next
.Lse_pt_tyerr:
    # Type mismatch in arg -> E0401
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    push rax
    call diag_report_fn
    pop rax
.Lse_pt_next:
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_pt_loop

.Lse_check_borrows:
    # Unified ownership & borrow verification (#63) now runs in ownership.inc
    # (sema_ownership_all) covering every call/method/indirect call with full
    # path overlap and zero duplicate E0205 diagnostics.
    jmp .Lse_cu_ret
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r15d, dword ptr [rbx + FN_OFF_NODE]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov r15, qword ptr [r15 + NODE_OFF_A]
.Lse_borrow_pair:
    cmp r13, -1; je .Lse_cu_ret
    cmp r15, -1; je .Lse_cu_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [r15 + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb .Lse_borrow_next
    cmp ecx, TY_ARRAY_BASE; jae .Lse_borrow_next
    mov rdx, r13
.Lse_borrow_unwrap:
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_SLICE_EXPR
    jne 1f
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    jmp .Lse_borrow_unwrap
1:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lse_borrow_next
    movzx ecx, byte ptr [rdx + NODE_OFF_TYPE]
    cmp ecx, TY_VEC_BASE; jbe .Lse_borrow_next
    cmp ecx, TY_MAP; jae .Lse_borrow_next
    mov rdi, rdx
    push rdx
    call sema_var_ref
    pop rdx
    test rax, rax; jz .Lse_borrow_next
    mov ecx, dword ptr [rax + VAR_OFF_VEC_BORROWS]
    cmp ecx, dword ptr [rdx + NODE_OFF_D]; je .Lse_borrow_next
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_borrow_code]
    lea rdx, [rip + .Le_borrow_title]
    lea rcx, [rip + .Le_borrow_cause]
    lea r8, [rip + .Le_borrow_help]
    call diag_report_fn
.Lse_borrow_next:
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lse_borrow_pair

.Lse_cu_ret:
    mov eax, dword ptr [rbx + FN_OFF_RET_TYPE]
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz 10f
    or eax, TY_FUTURE_FLAG
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
10: mov dword ptr [r12 + NODE_OFF_TYPE], eax
    test dword ptr [rbx + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lse_ret
    push rax
    mov edi, eax
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    pop rax
    jmp .Lse_ret

.Lse_enum_val:
    # Type-check all payload argument expressions
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lse_ev_args:
    cmp r13, -1
    je .Lse_ev_arity
    mov rdi, r13
    call sema_expr
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_ev_args
.Lse_ev_arity:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    shl rax, EVAR_SHIFT
    lea rbx, [rip + g_evars]
    add rbx, rax                            # rbx = EVAR ptr
    mov eax, dword ptr [rbx + EVAR_OFF_NFIELDS]
    cmp rax, qword ptr [r12 + NODE_OFF_D]
    je .Lse_ev_types
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_ev_arity_title]
    lea rcx, [rip + .Le_ev_arity_cause]
    lea r8, [rip + .Le_ev_arity_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_ev_slot
.Lse_ev_types:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lse_ev_tloop:
    cmp r13, -1
    je .Lse_ev_slot
    movzx esi, byte ptr [rbx + EVAR_OFF_FTYPES + r14]
    mov rdi, r13
    call sema_coerce
    cmp eax, -1
    jne .Lse_ev_tnext
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_ev_tnext:
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp .Lse_ev_tloop
.Lse_ev_slot:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lse_ev_done
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
.Lse_ev_done:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

.Lse_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_TYPE]   # TY_STRUCT_BASE + sid
    mov eax, r13d
    sub eax, TY_STRUCT_BASE
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov ebx, dword ptr [rcx + rax + STRUCT_OFF_FSTART]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FCOUNT]
    xor r14d, r14d                              # seen_mask (if fcount <= 64) or ptr to stack byte-array
    xor eax, eax                                # alloc_bytes = 0
    cmp edx, 64
    jbe .Lse_sl_init_ok
    lea eax, [edx + 15]
    and eax, -16
    sub rsp, rax
    mov r14, rsp
    push rax
    push rbx
    push rdx
    mov rdi, r14
    mov esi, edx
    call mem_zero
    pop rdx
    pop rbx
    pop rax
.Lse_sl_init_ok:
    push rax                                    # [rsp+16] = alloc_bytes (0 if bitmask)
    push rdx                                    # [rsp+8]  = fcount
    push rbx                                    # [rsp+0]  = fstart
    mov r15, qword ptr [r12 + NODE_OFF_A]       # NODE_FIELD_INIT cursor
.Lse_sl_loop:
    cmp r15, -1
    je .Lse_sl_done
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]          # rbx = NODE_FIELD_INIT ptr
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    push rax                                    # save sf_idx
    call sema_hint_push
    cmp eax, -1
    je 10f
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    mov edi, dword ptr [rcx + rax + SFIELD_OFF_TYPE]
    call sema_hint_try_type
10: mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_expr
    call sema_hint_pop
    pop rax                                     # sf_idx
    cmp eax, -1
    jne .Lse_sl_found
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_sl_next
.Lse_sl_found:
    mov ecx, eax
    sub ecx, dword ptr [rsp + 0]                # fidx = sf_idx - fstart
    cmp qword ptr [rsp + 16], 0
    jne .Lse_sl_chk_big
    bt r14, rcx
    jnc 1f
    jmp .Lse_sl_dup_rep
.Lse_sl_chk_big:
    cmp byte ptr [r14 + rcx], 0
    je 11f
.Lse_sl_dup_rep:
    push rax
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_sf_dup_title]
    lea rcx, [rip + .Le_sf_dup_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    call diag_report_fn
    pop rax
    cmp qword ptr [rsp + 16], 0
    jne 11f
1:  bts r14, rcx
    jmp 12f
11: mov byte ptr [r14 + rcx], 1
12: shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov ecx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    mov esi, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [rbx + NODE_OFF_TYPE], esi
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_coerce
    cmp eax, -1
    jne .Lse_sl_next
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_ty_title]
    lea rcx, [rip + .Le_sf_ty_cause]
    lea r8, [rip + .Le_ty_let_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_sl_next:
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lse_sl_loop
.Lse_sl_done:
    pop rbx                                     # drop fstart
    pop rcx                                     # fcount
    pop r8                                      # alloc_bytes
    test r8, r8
    jnz .Lse_sl_done_big
    mov rax, -1
    cmp ecx, 64
    jae 2f
    mov rax, 1
    shl rax, cl
    dec rax
2:  mov rdx, r14
    and rdx, rax
    cmp rdx, rax
    je .Lse_sl_alloc
    jmp .Lse_sl_miss_err
.Lse_sl_done_big:
    xor edx, edx
    mov eax, 1
3:  cmp edx, ecx
    jae 4f
    cmp byte ptr [r14 + rdx], 0
    jne 31f
    xor eax, eax
    jmp 4f
31: inc edx
    jmp 3b
4:  add rsp, r8
    test eax, eax
    jnz .Lse_sl_alloc
.Lse_sl_miss_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_miss_title]
    lea rcx, [rip + .Le_sf_miss_cause]
    lea r8, [rip + .Le_sf_miss_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_sl_alloc:
    mov edi, r13d
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, r13d
    jmp .Lse_ret

.Lse_field:
    # Check for namespace-imported function value (`lib.dbl`) or bad type member (`i32.MXA`, `Color.Bad`)
    # when the receiver is a plain NODE_IDENT that is NOT a local variable.
    mov r14, qword ptr [r12 + NODE_OFF_A]
    cmp r14, -1
    je .Lse_field_eval
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_field_eval
    mov eax, dword ptr [r14 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rbx, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, rbx
    mov rsi, r15
    call find_var
    cmp rax, -1
    jne .Lse_field_eval
    # Not a local variable: check namespace import first (`import * as lib`)
    mov rdi, rbx
    mov rsi, r15
    call sema_find_ns_import
    test rax, rax
    js .Lse_field_chk_type
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov eax, dword ptr [rax + IMP_OFF_TARGET]
    push rax
    call sema_builtin_module
    pop rax
    test rdx, rdx
    jnz .Lse_field_ns_miss
    # Look up exported function `r12->TOK` in target module `eax`
    mov r13d, eax                           # target mod
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push qword ptr [rip + g_cur_mod]
    mov qword ptr [rip + g_cur_mod], r13
    call sema_find_fn
    pop qword ptr [rip + g_cur_mod]
    test rax, rax
    js .Lse_field_ns_miss
    cmp rax, BUILTIN_BASE
    jae .Lse_field_ns_miss
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    movzx edx, word ptr [rcx + FN_OFF_MOD]
    cmp edx, r13d
    jne .Lse_field_ns_miss
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXPORT
    jz .Lse_field_ns_miss
    # Turn NODE_FIELD into first-class non-capturing NODE_CLOSURE via shared .Lse_ident_fn_val!
    jmp .Lse_ident_fn_val
.Lse_field_ns_miss:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_ns_export_title]
    lea rcx, [rip + .Le_ns_export_cause]
    lea r8, [rip + .Le_ns_export_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_field_chk_type:
    # Check if left side is a type/collection name (e.g. `i32.MXA`, `Color.Bad`, `Point.bad`, `Set.foo`)
    mov rdi, rbx; mov rsi, r15; lea rdx, [rip + .Lbi_ty_vec]
    call slice_eq_cstr; test eax, eax; jnz .Lse_field_bad_tprop
    mov rdi, rbx; mov rsi, r15; lea rdx, [rip + .Lbi_ty_map]
    call slice_eq_cstr; test eax, eax; jnz .Lse_field_bad_tprop
    mov rdi, rbx; mov rsi, r15; lea rdx, [rip + .Lbi_ty_set]
    call slice_eq_cstr; test eax, eax; jnz .Lse_field_bad_tprop
    mov rdi, rbx; mov rsi, r15; mov edx, dword ptr [rip + g_cur_mod]
    call type_from_slice_mod
    cmp eax, -1
    je .Lse_field_eval
    cmp eax, TY_ENUM_BASE
    jae .Lse_field_bad_evar
    cmp eax, TY_STRUCT_BASE
    jae .Lse_field_bad_tprop
    cmp eax, TY_SB
    je .Lse_field_bad_tprop
    # Number type (i8..u64, f32, f64, isize, usize, ptr)
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_num_prop_title]
    lea rcx, [rip + .Le_num_prop_cause]
    lea r8, [rip + .Le_num_prop_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_field_bad_evar:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_enum_var_title]
    lea rcx, [rip + .Le_enum_var_cause]
    lea r8, [rip + .Le_enum_var_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_field_bad_tprop:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_type_prop_title]
    lea rcx, [rip + .Le_type_prop_cause]
    lea r8, [rip + .Le_type_prop_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_field_eval:
    call sema_expr_a
    mov r13d, eax
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_f_nostruct
    cmp r13d, TY_ENUM_BASE
    jae .Lse_f_nostruct
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    cmp eax, -1
    je .Lse_f_unk
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [r12 + NODE_OFF_EXTRA], edx
    mov eax, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lse_f_nostruct:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_struct_title]
    lea rcx, [rip + .Le_not_struct_cause]
    lea r8, [rip + .Le_not_struct_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_f_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_coalesce:
    call sema_expr_a
    mov r13d, eax
    mov edi, r13d
    call ty_opt_inner
    test eax, eax
    jz .Lse_qq_badlhs
    mov r15d, eax                           # inner T (scalar or aggregate)
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    call sema_expr_b
    mov r14d, eax
    # Chaining: `opt1 ?? opt2` (or `opt1 ?? null`) produces T?; `opt ?? fallback` produces T
    cmp r14d, r13d
    je .Lse_qq_chain
    cmp r14d, TY_NULL
    je .Lse_qq_chain
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lse_qq_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_rhs_title]
    lea rcx, [rip + .Le_qq_rhs_cause]
    lea r8, [rip + .Le_qq_rhs_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_qq_ok
.Lse_qq_chain:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    mov r15d, r13d
.Lse_qq_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret
.Lse_qq_badlhs:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_lhs_title]
    lea rcx, [rip + .Le_qq_lhs_cause]
    lea r8, [rip + .Le_qq_lhs_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_try_op:
    call sema_expr_a
    mov r13d, eax
    cmp r13d, TY_RES_BASE
    jb .Lse_q_notres
    cmp r13d, TY_STRUCT_BASE
    jae .Lse_q_notres
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    mov r14d, dword ptr [rcx + rax + RES_OFF_OK_TY]
    mov r15d, dword ptr [rcx + rax + RES_OFF_ERR_TY]
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov dword ptr [r12 + NODE_OFF_AUX], r15d
    mov dword ptr [r12 + NODE_OFF_EXTRA], r13d
    cmp qword ptr [rip + s_try_depth], 0
    jne .Lse_q_in_try
    # Propagate via enclosing function return (must return Result<_, err_ty>)
    mov dword ptr [r12 + NODE_OFF_SYM], 0
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_RES_BASE
    jb .Lse_q_badfn
    cmp eax, TY_STRUCT_BASE
    jae .Lse_q_badfn
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    cmp dword ptr [rcx + rax + RES_OFF_ERR_TY], r15d
    je .Lse_q_ok
.Lse_q_badfn:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_q_fn_title]
    lea rcx, [rip + .Le_q_fn_cause]
    lea r8, [rip + .Le_q_fn_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_q_ok
.Lse_q_in_try:
    mov dword ptr [r12 + NODE_OFF_SYM], 1
    mov rax, qword ptr [rip + s_try_err_ty]
    cmp eax, TY_UNKNOWN
    jne 1f
    mov qword ptr [rip + s_try_err_ty], r15
    jmp .Lse_q_ok
1:  cmp eax, r15d
    je .Lse_q_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_try_mix_title]
    lea rcx, [rip + .Le_try_mix_cause]
    lea r8, [rip + .Le_q_fn_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_q_ok:
    mov eax, r14d
    jmp .Lse_ret
.Lse_q_notres:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_q_res_title]
    lea rcx, [rip + .Le_q_res_cause]
    lea r8, [rip + .Le_q_res_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_cap_load:
    mov rax, qword ptr [rip + s_cur_env_vid]
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

# --- Indirect Call (`callee(args...)`, `x |> (v) => ...`, `makeAdder(10)(5)`, `s.cb(42)`) ---
.Lse_call_ind:
    xor r14d, r14d                          # r14d = 0 (args not yet evaluated), 1 (already evaluated)
    # Check if callee A is a NODE_CLOSURE with any TY_UNKNOWN param type (e.g. `5 |> (x) => x * 3`)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lsci_eval_callee
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CLOSURE
    jne .Lsci_eval_callee
    mov rcx, qword ptr [rax + NODE_OFF_A]
1:  cmp rcx, -1
    je .Lsci_eval_callee
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_UNKNOWN
    je .Lsci_iife_hint
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 1b

.Lsci_iife_hint:
    # Evaluate args first to infer closure parameter types from call arguments (full 32-bit types!)
    sub rsp, 16                             # [rsp+0..15] = u32 arg_tys[4]
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    xor ecx, ecx
2:  cmp rbx, -1
    je 3f
    push rcx
    call sema_hint_push
    mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    pop rcx
    cmp ecx, 4
    jae 4f
    mov dword ptr [rsp + rcx * 4], eax
4:  inc ecx
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  call sema_hint_push
    mov qword ptr [rip + s_closure_hint], 1
    mov qword ptr [rip + s_hint_nparams], rcx
    mov qword ptr [rip + s_hint_ret], TY_UNKNOWN
    mov eax, dword ptr [rsp + 0];  mov dword ptr [rip + s_hint_ptypes + 0], eax
    mov eax, dword ptr [rsp + 4];  mov dword ptr [rip + s_hint_ptypes + 4], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [rip + s_hint_ptypes + 8], eax
    mov eax, dword ptr [rsp + 12]; mov dword ptr [rip + s_hint_ptypes + 12], eax
    add rsp, 16
    call sema_expr_a
    call sema_hint_pop
    mov r14d, 1                             # args already evaluated
    jmp .Lsci_check_callee

.Lsci_eval_callee:
    call sema_hint_push
    call sema_expr_a
    call sema_hint_pop
    jmp .Lsci_check_callee

.Lse_call_ind_have_callee:
    xor r14d, r14d
.Lsci_check_callee:
    mov r13d, eax                           # callee_ty
    cmp r13d, TY_FN_BASE
    jb .Lsci_not_callable
    cmp r13d, TY_NULL
    jae .Lsci_not_callable
    mov eax, r13d
    sub eax, TY_FN_BASE
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rax, rcx
    mov rbx, rax                            # rbx = FnType entry ptr
    mov eax, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    cmp eax, dword ptr [r12 + NODE_OFF_EXTRA]
    je .Lsci_args_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lsci_finish

.Lsci_args_ok:
    mov r15, qword ptr [r12 + NODE_OFF_B]   # arg cursor
    xor ecx, ecx                            # arg idx k
.Lsci_aloop:
    cmp r15, -1
    je .Lsci_finish
    mov esi, dword ptr [rbx + FNTYPE_OFF_PTYPES + rcx * 4]
    push rcx
    push rsi
    test r14d, r14d
    jnz .Lsci_acoerce
    call sema_hint_push
    cmp esi, TY_FN_BASE
    jb 5f
    cmp esi, TY_NULL
    jae 5f
    mov edi, esi
    call sema_hint_from_fnty
5:  mov rdi, r15
    call sema_expr
    call sema_hint_pop
.Lsci_acoerce:
    mov rdi, r15
    mov esi, dword ptr [rsp]
    call sema_coerce
    pop rsi
    pop rcx
    cmp eax, -1
    jne .Lsci_anext
    push rcx
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    call diag_report_fn
    pop rcx
.Lsci_anext:
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    inc ecx
    jmp .Lsci_aloop

.Lsci_finish:
    mov dword ptr [r12 + NODE_OFF_C], r13d  # fn_ty
    mov eax, dword ptr [rbx + FNTYPE_OFF_RET]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov qword ptr [r12 + NODE_OFF_D], 0
    push rax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 6f
    mov edi, dword ptr [rsp]
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
6:  pop rax
    jmp .Lse_ret

.Lsci_not_callable:
    # Still evaluate args if not evaluated so nested errors are reported
    test r14d, r14d
    jnz 7f
    mov rbx, qword ptr [r12 + NODE_OFF_B]
8:  cmp rbx, -1
    je 7f
    mov rdi, rbx
    call sema_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
7:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_callable_title]
    lea rcx, [rip + .Le_not_callable_cause]
    lea r8, [rip + .Le_not_callable_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

# --- Arrow Lambda / Closure (`(x[: T], ...)[: R] => expr | { ... }`) ---
.Lse_closure:
    # Local stack frame (160 bytes, 16B aligned):
    # [rsp+0]      = hint_active (qword)
    # [rsp+8]      = orig_exp_ret (qword)
    # [rsp+16]     = cur_exp_ret (qword)
    # [rsp+24]     = cap_slot (qword: 0 or cap_idx+1)
    # [rsp+32]     = cap_ptr (qword)
    # [rsp+40]     = lam_fn_idx (qword)
    # [rsp+48]     = lam_fnsym_ptr (qword)
    # [rsp+56]     = saved_vmeta (qword)
    # [rsp+64]     = saved_fn_cnt (qword)
    # [rsp+72]     = saved_cap_cnt (qword)
    # [rsp+80]     = saved_err_cnt (qword)
    # [rsp+88]     = backup_body (qword)
    # [rsp+96]     = cur_body (qword)
    # [rsp+104..119]= u32 user_ptypes[4] (16 bytes)
    # [rsp+120]    = saved hint_nparams (qword)
    # [rsp+128]    = saved hint_ret (qword)
    # [rsp+136..151]= saved u32 hint_ptypes[4] (16 bytes)
    sub rsp, 160
    mov rax, qword ptr [rip + s_closure_hint]; mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + s_hint_nparams]; mov qword ptr [rsp + 120], rax
    mov rax, qword ptr [rip + s_hint_ret];     mov qword ptr [rsp + 128], rax
    mov rax, qword ptr [rip + s_hint_ptypes];     mov qword ptr [rsp + 136], rax
    mov rax, qword ptr [rip + s_hint_ptypes + 8]; mov qword ptr [rsp + 144], rax
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rsp + 104], 0
    mov qword ptr [rsp + 112], 0

    # 1. Resolve parameter types (explicit or from contextual 32-bit hint)
    mov r13, qword ptr [r12 + NODE_OFF_A]   # NODE_PARAM cursor
    xor r14d, r14d                          # param idx k
.Lscl_ploop:
    cmp r13, -1
    je .Lscl_pdone
    mov rbx, r13
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_TYPE]
    cmp eax, TY_UNKNOWN
    jne .Lscl_pchk
    cmp qword ptr [rsp + 0], 0
    je .Lscl_perr
    cmp r14, qword ptr [rsp + 120]
    jae .Lscl_perr
    mov eax, dword ptr [rsp + 136 + r14 * 4]
    cmp eax, TY_UNKNOWN
    je .Lscl_perr
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
    jmp .Lscl_pchk
.Lscl_perr:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_lam_param_title]
    lea rcx, [rip + .Le_lam_param_cause]
    lea r8, [rip + .Le_lam_param_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, TY_I64
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
.Lscl_pchk:
    # Disallow slice/fixed-array closure params
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb 1f
    cmp ecx, TY_OPT_BASE
    jae 1f
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_param_title]
    lea rcx, [rip + .Le_arr_param_cause]
    lea r8, [rip + .Le_arr_param_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, TY_I64
    mov dword ptr [rbx + NODE_OFF_TYPE], eax
1:  cmp r14d, 4
    jae 2f
    mov dword ptr [rsp + 104 + r14 * 4], eax
2:  inc r14d
    movsxd r13, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lscl_ploop

.Lscl_pdone:
    # 2. Expected return type (explicit annotation or contextual 32-bit hint)
    mov eax, dword ptr [r12 + NODE_OFF_C]
    cmp eax, TY_UNKNOWN
    jne 3f
    cmp qword ptr [rsp + 0], 0
    je 3f
    mov ecx, dword ptr [rsp + 128]
    cmp ecx, TY_UNKNOWN
    je 3f
    mov eax, ecx
3:  mov qword ptr [rsp + 8], rax            # orig_exp_ret
    mov qword ptr [rsp + 16], rax           # cur_exp_ret

    # 3. Free-variable capture analysis against enclosing function's g_vars
    mov rbx, qword ptr [rip + g_capture_count]
    mov qword ptr [rsp + 24], 0
    mov qword ptr [rsp + 32], 0
    cmp rbx, CAP_MAX
    jae .Lsema_full
    imul r13, rbx, CAP_ENTRY_SIZE
    lea rax, [rip + g_captures]
    add r13, rax
    mov qword ptr [rsp + 32], r13
    mov dword ptr [r13 + 0], 0              # count = 0
    mov dword ptr [r13 + 4], 0              # env_bytes = 0
    mov qword ptr [r13 + 8], 0
    # Seed s_cap_bound with lambda parameter names
    mov qword ptr [rip + s_cap_bound_cnt], 0
    mov rcx, qword ptr [r12 + NODE_OFF_A]
4:  cmp rcx, -1
    je 5f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r8, qword ptr [rip + s_cap_bound_cnt]
    cmp r8, CAP_BOUND_MAX
    jae .Lsema_full
    mov r9, qword ptr [rax + TOK_OFF_PTR]
    mov r10d, dword ptr [rax + TOK_OFF_LEN]
    lea r11, [rip + s_cap_bound_ptr]
    mov qword ptr [r11 + r8 * 8], r9
    lea r11, [rip + s_cap_bound_len]
    mov dword ptr [r11 + r8 * 4], r10d
    inc qword ptr [rip + s_cap_bound_cnt]
6:  movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call sema_scan_captures
    cmp dword ptr [r13 + 0], 0
    je .Lscl_cap_skip
    inc qword ptr [rip + g_capture_count]
    lea rax, [rbx + 1]
    mov qword ptr [rsp + 24], rax           # cap_slot = cap_idx + 1
.Lscl_cap_skip:

    # 4. Guard nesting depth & save outer function's sema state
    cmp qword ptr [rip + s_lam_depth], 4
    jb .Lscl_save
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_lam_depth_title]
    lea rcx, [rip + .Le_lam_depth_cause]
    lea r8, [rip + .Le_lam_depth_help]
    xor r9d, r9d
    call diag_report_fn
    add rsp, 160
    mov eax, TY_I64
    jmp .Lse_ret

.Lscl_save:
    call sema_lam_save_state

    # 5. Allocate FnSym for this lambda
    mov rbx, qword ptr [rip + g_fn_count]
    cmp rbx, FN_MAX - 1
    jae .Lsema_full
    inc qword ptr [rip + g_fn_count]
    mov qword ptr [rsp + 40], rbx           # lam_fn_idx
    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]
    mov qword ptr [rsp + 48], r15           # lam_fnsym_ptr
    # Mangle unique name "$lamNNN"
    mov edi, 10
    call str_pool_alloc
    mov r8, rax
    mov dword ptr [r8], 0x6D616C24          # "$lam"
    mov eax, ebx
    mov ecx, 100
    xor edx, edx
    div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 5], al
    add dl, '0'; mov byte ptr [r8 + 6], dl
    mov byte ptr [r8 + 7], 0
    mov qword ptr [r15 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r15 + FN_OFF_NAME_LEN], 7
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    mov dword ptr [r15 + FN_OFF_DEF_TOK], eax
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    inc eax                                 # __env + user params
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov byte ptr [r15 + FN_OFF_PTYPES], TY_I64
    mov al, byte ptr [rsp + 104]; mov byte ptr [r15 + FN_OFF_PTYPES + 1], al
    mov al, byte ptr [rsp + 108]; mov byte ptr [r15 + FN_OFF_PTYPES + 2], al
    mov al, byte ptr [rsp + 112]; mov byte ptr [r15 + FN_OFF_PTYPES + 3], al
    mov al, byte ptr [rsp + 116]; mov byte ptr [r15 + FN_OFF_PTYPES + 4], al
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov rax, qword ptr [rip + g_cur_mod]
    mov word ptr [r15 + FN_OFF_MOD], ax

    # Save rollback checkpoints & clone body if return type needs inference
    mov rax, qword ptr [rip + g_vmeta_count];  mov qword ptr [rsp + 56], rax
    mov rax, qword ptr [rip + g_fn_count];     mov qword ptr [rsp + 64], rax
    mov rax, qword ptr [rip + g_capture_count];mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [rip + g_err_count];    mov qword ptr [rsp + 80], rax
    mov rax, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [rsp + 96], rax           # cur_body
    mov qword ptr [rsp + 88], -1            # backup_body
    cmp qword ptr [rsp + 8], TY_UNKNOWN
    jne .Lscl_run_pass
    mov rdi, rax
    xor esi, esi
    call sema_clone_ast
    mov qword ptr [rsp + 88], rax

.Lscl_run_pass:
    # Reset per-function sema state for checking lambda body
    mov r15, qword ptr [rsp + 48]           # lam_fnsym_ptr
    mov dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_CHECKED
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    inc eax
    mov qword ptr [rip + g_cur_fn_tok], rax
    mov rax, qword ptr [rsp + 16]           # cur_exp_ret
    mov qword ptr [rip + s_cur_ret_type], rax
    mov qword ptr [rip + g_var_count], 0
    mov qword ptr [rip + g_scope_depth], 0
    mov qword ptr [rip + s_cur_stack_off], 0
    mov qword ptr [rip + s_loop_depth], 0
    mov qword ptr [rip + s_fn_var_total], 0
    mov qword ptr [rip + s_narrow_cnt], 0
    mov qword ptr [rip + s_try_depth], 0
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov qword ptr [rip + s_in_unsafe], 0
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rip + s_cur_fnsym], r15
    mov rax, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rax
    mov dword ptr [r15 + FN_OFF_VMETA], eax

    # Reserve var_id 0 for hidden sret pointer if known aggregate return
    mov qword ptr [rip + s_cur_env_vid], 0
    mov rax, qword ptr [rsp + 16]
    cmp eax, TY_UNKNOWN
    je .Lscl_build_params
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz .Lscl_build_params
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 1
    mov qword ptr [rip + s_cur_env_vid], 1

.Lscl_build_params:
    # Create fresh NODE_PARAM list: __env: i64, then user params
    lea rdi, [rip + .Lstr_env_name]
    mov esi, 5
    mov edx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    mov r13, rax                            # env_param_head idx
    mov r14, rax                            # param_tail idx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    # Register __env in scope 0
    push r13; push r14
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    mov esi, TY_I64
    mov edx, FLAG_PARAM
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop r14; pop r13
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_AUX], ecx
    mov dword ptr [rax + NODE_OFF_SYM], edx

    # Clone & register user params
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lscl_up_loop:
    cmp rbx, -1
    je .Lscl_build_body
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TOK]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    push rcx; push rax
    mov edi, NODE_PARAM
    call node_alloc                         # rax = new param idx, rdx = ptr
    pop r8; pop rcx                         # r8 = orig param ptr, ecx = type
    mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov dword ptr [rdx + NODE_OFF_FLAGS], 0
    mov r9, r14; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov r14, rax
    push r8; push rax; push rdx
    mov edi, dword ptr [rdx + NODE_OFF_TOK]
    mov esi, ecx
    mov edx, FLAG_PARAM
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov r9d, dword ptr [rax + VAR_OFF_ID]
    pop rdx; pop rax; pop r8
    mov dword ptr [rdx + NODE_OFF_AUX], ecx
    mov dword ptr [rdx + NODE_OFF_SYM], r9d
    movsxd rbx, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lscl_up_loop

.Lscl_build_body:
    # Build synthetic capture `const v: T = NODE_CAP_LOAD(off, T);` list
    push r13                                # save env_param_head on stack
    mov r13, -1                             # cap_let_head
    mov r14, -1                             # cap_let_tail
    cmp qword ptr [rsp + 24 + 8], 0         # cap_slot == 0?
    je .Lscl_caps_built
    mov rbx, qword ptr [rsp + 32 + 8]       # cap_ptr
    xor ecx, ecx                            # i = 0
.Lscl_cl_loop:
    cmp ecx, dword ptr [rbx + 0]
    jae .Lscl_caps_built
    push rcx
    mov esi, dword ptr [rbx + 112 + rcx * 4]# def_tok
    mov r8d, dword ptr [rbx + 48 + rcx * 4] # cap_ty
    mov r9d, dword ptr [rbx + 80 + rcx * 4] # env byte offset
    push r8; push r9
    mov edi, NODE_CAP_LOAD
    call node_alloc                         # rax = cap_load idx, rdx = cap_load ptr
    pop r9; pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r9d
    push rax; push r8
    mov rcx, qword ptr [rsp + 16]
    mov esi, dword ptr [rbx + 112 + rcx * 4]
    mov edi, NODE_LET
    call node_alloc                         # rax = let idx, rdx = let ptr
    pop r8; pop r9                          # r9 = cap_load idx
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov qword ptr [rdx + NODE_OFF_A], r9
    cmp r13, -1
    jne 1f
    mov r13, rax; mov r14, rax; jmp 2f
1:  mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
2:  pop rcx
    inc ecx
    jmp .Lscl_cl_loop

.Lscl_caps_built:
    # Check body: expression body (FLAG_CLOSURE_EXPR) vs block body
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_CLOSURE_EXPR
    jz .Lscl_chk_block

    # --- Expression-body lambda ---
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Check capture NODE_LET statements first
    mov rbx, r13
10: cmp rbx, -1
    je 11f
    mov rdi, rbx
    call sema_stmt
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 10b
11: # Evaluate body expression (pass closure hint if cur_exp_ret is a fn type)
    mov qword ptr [rip + s_closure_hint], 0
    mov rax, qword ptr [rsp + 16 + 16]      # cur_exp_ret (2 pushes: env_param + g_var_count)
    cmp eax, TY_FN_BASE
    jb 12f
    cmp eax, TY_NULL
    jae 12f
    mov edi, eax
    call sema_hint_from_fnty
12: mov rdi, qword ptr [rsp + 96 + 16]      # cur_body expr
    call sema_expr
    mov qword ptr [rip + s_closure_hint], 0
    mov ebx, eax                            # body_ty
    mov rax, qword ptr [rsp + 16 + 16]      # cur_exp_ret
    cmp eax, TY_UNKNOWN
    jne 13f
    mov eax, ebx
    mov qword ptr [rsp + 16 + 16], rax
13: cmp eax, TY_VOID
    je .Lscl_expr_void
    # Coerce expr to cur_exp_ret and wrap in NODE_RETURN
    push rax
    mov rdi, qword ptr [rsp + 96 + 24]
    mov esi, eax
    call sema_coerce
    cmp eax, -1
    jne 14f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_ret_title]
    lea rcx, [rip + .Le_ty_ret_cause]
    lea r8, [rip + .Le_ty_ret_help]
    xor r9d, r9d
    call diag_report_fn
14: pop rax
    mov edi, NODE_RETURN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [rsp + 96 + 16]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    jmp .Lscl_expr_wrap
.Lscl_expr_void:
    mov edi, NODE_EXPR_STMT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [rsp + 96 + 16]
    mov qword ptr [rdx + NODE_OFF_A], rcx
.Lscl_expr_wrap:
    # Link capture lets -> final stmt -> NODE_BLOCK
    cmp r13, -1
    jne 15f
    mov r13, rax
    jmp 16f
15: mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
16: mov edi, NODE_BLOCK
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov rbx, rax                            # body_blk idx
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lscl_after_body

.Lscl_chk_block:
    # --- Block-body lambda ---
    mov rbx, qword ptr [rsp + 96 + 8]       # cur_body NODE_BLOCK idx
    cmp r13, -1
    je 17f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rax + NODE_OFF_A]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r8d
    mov qword ptr [rax + NODE_OFF_A], r13
17: mov rdi, rbx
    call sema_block
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_UNKNOWN
    jne 18f
    mov eax, TY_VOID
18: mov qword ptr [rsp + 16 + 8], rax       # cur_exp_ret

.Lscl_after_body:
    pop r13                                 # env_param_head
    # Check if we inferred an aggregate return type on pass 1 and need a 2nd pass with FLAG_FN_SRET!
    cmp qword ptr [rsp + 8], TY_UNKNOWN
    jne .Lscl_finalize_fn
    mov rax, qword ptr [rip + g_err_count]
    cmp rax, qword ptr [rsp + 80]
    jne .Lscl_finalize_fn
    mov edi, dword ptr [rsp + 16]           # inferred cur_exp_ret
    call ty_agg_size
    test eax, eax
    jz .Lscl_finalize_fn
    # Roll back & run pass 2 with known aggregate return type!
    mov rax, qword ptr [rsp + 56]; mov qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rsp + 64]; mov qword ptr [rip + g_fn_count], rax
    mov rax, qword ptr [rsp + 72]; mov qword ptr [rip + g_capture_count], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rsp + 88]; mov qword ptr [rsp + 96], rax
    jmp .Lscl_run_pass

.Lscl_finalize_fn:
    # Allocate NODE_FN for the lambda and finish its FnSym
    mov edi, NODE_FN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13   # env_param_head
    mov qword ptr [rdx + NODE_OFF_B], rbx   # body_blk
    mov rcx, qword ptr [rsp + 16]           # final_ret_ty
    mov qword ptr [rdx + NODE_OFF_C], rcx
    mov r8d, dword ptr [r12 + NODE_OFF_EXTRA]
    inc r8d
    mov dword ptr [rdx + NODE_OFF_EXTRA], r8d
    mov r9, qword ptr [rsp + 40]            # lam_fn_idx
    mov dword ptr [rdx + NODE_OFF_SYM], r9d

    mov r15, qword ptr [rsp + 48]           # lam_fnsym_ptr
    mov dword ptr [r15 + FN_OFF_NODE], eax
    mov dword ptr [r15 + FN_OFF_RET_TYPE], ecx
    mov rax, qword ptr [rip + s_fn_var_total]
    mov word ptr [r15 + FN_OFF_NVARS], ax
    add qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rip + s_cur_stack_off]
    neg rax
    add rax, 15
    and rax, -16
    mov dword ptr [r15 + FN_OFF_FRAME], eax

    # Reject slice/array return types from closures
    movzx eax, cl
    cmp eax, TY_SLICE_BASE
    jb 19f
    cmp eax, TY_OPT_BASE
    jae 19f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_ret_title]
    lea rcx, [rip + .Le_arr_ret_cause]
    lea r8, [rip + .Le_arr_ret_help]
    xor r9d, r9d
    call diag_report_fn
    mov qword ptr [rsp + 16], TY_I64
19:
    # 6. Restore outer function's sema state
    call sema_lam_restore_state

    # 7. Intern closure fn_ty, allocate 16B temp slot in outer fn, fill NODE_CLOSURE
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [rsp + 16]           # final_ret_ty
    lea rdx, [rsp + 104]                    # user_ptypes
    call fntype_intern
    cmp eax, -1
    jne 20f
    mov eax, TY_FN_BASE
20: mov r13d, eax                           # fn_ty
    mov edi, r13d
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov rcx, qword ptr [rsp + 40]           # lam_fn_idx
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    mov rcx, qword ptr [rsp + 24]           # cap_slot (0 or cap_idx+1)
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r13d
    add rsp, 160
    jmp .Lse_ret

.Lse_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# --- Functional Programming Helpers ---

# sema_synth_tok(rdi=str_ptr, esi=str_len, edx=ref_tok) -> eax (new tok_idx)
sema_synth_tok:
    mov r8d, 1
    mov r9d, 1
    cmp edx, 0
    jl 1f
    movsxd r10, edx
    cmp r10, qword ptr [rip + g_tok_count]
    jae 1f
    shl r10, TOK_SHIFT
    add r10, qword ptr [rip + g_toks]
    mov r8d, dword ptr [r10 + TOK_OFF_LINE]
    mov r9d, dword ptr [r10 + TOK_OFF_COL]
1:  mov rax, qword ptr [rip + g_tok_count]
    mov r10, rax
    inc r10
    mov qword ptr [rip + g_tok_count], r10
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov dword ptr [rcx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rcx + TOK_OFF_LINE], r8d
    mov dword ptr [rcx + TOK_OFF_COL], r9d
    mov dword ptr [rcx + TOK_OFF_LEN], esi
    mov qword ptr [rcx + TOK_OFF_PTR], rdi
    mov qword ptr [rcx + TOK_OFF_IVAL], 0
    ret

# sema_hint_push(): pushes current 40B closure hint onto s_hint_stk and clears active
sema_hint_push:
    push rcx; push rdx; push rax
    mov rcx, qword ptr [rip + s_hint_sp]
    cmp rcx, 16; jae 9f
    imul rdx, rcx, 40
    lea rax, [rip + s_hint_stk]; add rdx, rax
    mov rax, qword ptr [rip + s_closure_hint];    mov qword ptr [rdx + 0], rax
    mov rax, qword ptr [rip + s_hint_nparams];    mov qword ptr [rdx + 8], rax
    mov rax, qword ptr [rip + s_hint_ret];        mov qword ptr [rdx + 16], rax
    mov rax, qword ptr [rip + s_hint_ptypes];     mov qword ptr [rdx + 24], rax
    mov rax, qword ptr [rip + s_hint_ptypes + 8]; mov qword ptr [rdx + 32], rax
    inc qword ptr [rip + s_hint_sp]
9:  mov qword ptr [rip + s_closure_hint], 0
    pop rax; pop rdx; pop rcx
    ret

# sema_hint_pop(): pops previous 40B closure hint from s_hint_stk
sema_hint_pop:
    push rcx; push rdx; push rax
    mov rcx, qword ptr [rip + s_hint_sp]
    test rcx, rcx; jz 9f
    dec rcx
    mov qword ptr [rip + s_hint_sp], rcx
    imul rdx, rcx, 40
    lea rax, [rip + s_hint_stk]; add rdx, rax
    mov rax, qword ptr [rdx + 0];  mov qword ptr [rip + s_closure_hint], rax
    mov rax, qword ptr [rdx + 8];  mov qword ptr [rip + s_hint_nparams], rax
    mov rax, qword ptr [rdx + 16]; mov qword ptr [rip + s_hint_ret], rax
    mov rax, qword ptr [rdx + 24]; mov qword ptr [rip + s_hint_ptypes], rax
    mov rax, qword ptr [rdx + 32]; mov qword ptr [rip + s_hint_ptypes + 8], rax
9:  pop rax; pop rdx; pop rcx
    ret

# sema_hint_set(edi=nparams, esi=ret_ty, edx=p0, ecx=p1): sets 1- or 2-param 32-bit hint
sema_hint_set:
    mov qword ptr [rip + s_closure_hint], 1
    mov eax, edi; mov qword ptr [rip + s_hint_nparams], rax
    mov eax, esi; mov qword ptr [rip + s_hint_ret], rax
    mov dword ptr [rip + s_hint_ptypes + 0], edx
    mov dword ptr [rip + s_hint_ptypes + 4], ecx
    ret

# sema_hint_try_type(edi=ty): sets closure hint if ty is (..)=>.. or ((..)=>..)?
sema_hint_try_type:
    push rdi
    call ty_opt_inner
    pop rdi
    test eax, eax
    jz 1f
    mov edi, eax
1:  cmp edi, TY_FN_BASE
    jb 9f
    cmp edi, TY_NULL
    jae 9f
    jmp sema_hint_from_fnty
9:  ret

# sema_hint_from_fnty(edi=fn_ty): populates 32-bit closure hint from g_fntypes
sema_hint_from_fnty:
    sub edi, TY_FN_BASE
    shl rdi, FNTYPE_SHIFT
    lea rax, [rip + g_fntypes]
    add rdi, rax
    mov qword ptr [rip + s_closure_hint], 1
    mov eax, dword ptr [rdi + FNTYPE_OFF_NPARAMS]; mov qword ptr [rip + s_hint_nparams], rax
    mov eax, dword ptr [rdi + FNTYPE_OFF_RET];     mov qword ptr [rip + s_hint_ret], rax
    mov rax, qword ptr [rdi + FNTYPE_OFF_PTYPES];     mov qword ptr [rip + s_hint_ptypes], rax
    mov rax, qword ptr [rdi + FNTYPE_OFF_PTYPES + 8]; mov qword ptr [rip + s_hint_ptypes + 8], rax
    ret

# sema_infer_match(edi=pat_ty, esi=arg_ty, rdx=targs_ptr): recursive generic arg matcher (incl. Vec<Agg>, Agg?, (T)=>U)
sema_infer_match:
    push rbx; push r12; push r13; push r14
    mov r12d, edi                           # pat_ty
    mov r13d, esi                           # arg_ty
    mov r14, rdx                            # targs_ptr
    test r12d, TY_TPARAM_FLAG
    jnz .Lsim_tparam
    # Generic closure pattern `(T) => U` matched against concrete closure arg
    cmp r12d, TY_FN_BASE; jb .Lsim_ret
    cmp r12d, TY_NULL;    jae .Lsim_ret
    cmp r13d, TY_FN_BASE; jb .Lsim_ret
    cmp r13d, TY_NULL;    jae .Lsim_ret
    mov eax, r12d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    test dword ptr [rax + FNTYPE_OFF_FLAGS], 1
    jz .Lsim_ret
    mov rbx, rax                            # generic FnType ptr
    mov eax, r13d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    mov ecx, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    cmp ecx, dword ptr [rax + FNTYPE_OFF_NPARAMS]
    jne .Lsim_ret
    push rax
    mov edi, dword ptr [rbx + FNTYPE_OFF_RET]
    mov esi, dword ptr [rax + FNTYPE_OFF_RET]
    mov rdx, r14
    call sema_infer_match
    pop r8                                  # concrete FnType ptr
    xor ecx, ecx
1:  cmp ecx, dword ptr [rbx + FNTYPE_OFF_NPARAMS]
    jae .Lsim_ret
    push rcx; push r8
    mov edi, dword ptr [rbx + FNTYPE_OFF_PTYPES + rcx * 4]
    mov esi, dword ptr [r8 + FNTYPE_OFF_PTYPES + rcx * 4]
    mov rdx, r14
    call sema_infer_match
    pop r8; pop rcx
    inc ecx
    jmp 1b
.Lsim_tparam:
    mov ebx, r12d
    and ebx, 3                              # tparam idx
    shr r12d, 8
    and r12d, 15                            # wrap kind
    test r12d, r12d
    jnz 2f
    mov eax, r13d; jmp 5f                   # direct T
2:  cmp r12d, 1; jne 3f
    mov edi, r13d; call ty_vec_elem         # Vec<T> (scalar or aggregate!)
    test eax, eax; jz .Lsim_ret; jmp 5f
3:  cmp r12d, 2; je 31f
    cmp r12d, 3; jne 4f
31: movzx eax, r13b                         # readonly T[] / T[] / T[N]
    cmp eax, TY_SLICE_BASE; jb .Lsim_ret
    cmp eax, TY_ARRAY_BASE + 16; jae .Lsim_ret
    and eax, 15; jmp 5f
4:  mov edi, r13d; call ty_opt_inner        # T? (scalar or aggregate!)
    test eax, eax; jz .Lsim_ret
5:  cmp dword ptr [r14 + rbx * 4], -1
    jne .Lsim_ret
    mov dword ptr [r14 + rbx * 4], eax
.Lsim_ret:
    pop r14; pop r13; pop r12; pop rbx
    ret

# sema_make_fn_thunk(edi=orig_fn_idx, esi=ref_tok) -> eax (thunk_fn_idx or -1)
sema_make_fn_thunk:
    cmp edi, FN_MAX
    jb 1f
    mov eax, -1
    ret
1:  lea rcx, [rip + s_fn_thunks]
    mov eax, dword ptr [rcx + rdi * 4]
    test eax, eax
    jz 2f
    dec eax
    ret
2:  push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [0]=orig_idx, [8]=ref_tok, [16]=phead, [24]=ptail, [32]=ahead/atail
    mov qword ptr [rsp + 0], rdi
    mov qword ptr [rsp + 8], rsi
    mov r12, rdi
    shl r12, FN_SHIFT
    add r12, qword ptr [rip + g_fns]        # orig FnSym
    mov r13d, dword ptr [r12 + FN_OFF_NPARAMS]
    mov r14d, dword ptr [r12 + FN_OFF_RET_TYPE]

    # Param 0: __env: i64
    lea rdi, [rip + .Lstr_env_name]
    mov esi, 5
    mov edx, dword ptr [rsp + 8]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rsp + 16], rax           # phead
    mov qword ptr [rsp + 24], rax           # ptail

    # Params 1..n & forwarding args (read full 32-bit param types from orig NODE_PARAM list)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    mov qword ptr [rsp + 32], rax           # orig_param_cursor
    mov r15, -1                             # arg_head
    mov rbx, -1                             # arg_tail
    xor ecx, ecx
.Lsth_ploop:
    cmp ecx, r13d
    jae .Lsth_body
    push rcx
    lea rdi, [rip + .Lstr_pnames]
    lea rdi, [rdi + rcx * 4]
    mov esi, 3
    mov edx, dword ptr [rsp + 16]           # ref_tok (+8 push)
    call sema_synth_tok
    mov r9, qword ptr [rsp + 40]            # orig_param_cursor (+8 push)
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [r9 + NODE_OFF_TYPE]
    movsxd r10, dword ptr [r9 + NODE_OFF_NEXT]
    mov qword ptr [rsp + 40], r10
    push rax                                # tok_k
    push r8                                 # pty_k
    mov esi, eax
    mov edi, NODE_PARAM
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov r9, qword ptr [rsp + 40]            # ptail (+8 rcx +8 tok_k = +16)
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 40], rax
    pop rsi                                 # tok_k
    mov edi, NODE_IDENT
    call node_alloc
    cmp r15, -1
    jne 3f
    mov r15, rax; mov rbx, rax; jmp 4f
3:  mov r9, rbx; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov dword ptr [r9 + NODE_OFF_NEXT], eax
    mov rbx, rax
4:  pop rcx
    inc ecx
    jmp .Lsth_ploop

.Lsth_body:
    # Call orig_fn(p0, ..., p_{n-1})
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    mov edx, dword ptr [rsp + 8]
    call sema_synth_tok
    mov esi, eax
    mov edi, NODE_CALL
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov qword ptr [rdx + NODE_OFF_C], 0
    mov dword ptr [rdx + NODE_OFF_EXTRA], r13d
    mov rbx, rax                            # call_node
    mov edi, NODE_RETURN
    cmp r14d, TY_VOID
    jne 5f
    mov edi, NODE_EXPR_STMT
5:  mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    mov edi, NODE_BLOCK
    mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax                            # blk
    mov edi, NODE_FN
    mov esi, dword ptr [rsp + 8]
    call node_alloc
    mov rcx, qword ptr [rsp + 16]           # phead
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov qword ptr [rdx + NODE_OFF_C], r14
    lea ecx, [r13d + 1]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov r15, rax                            # thunk NODE_FN idx

    # Register thunk in g_fns[g_fn_count++] (Pass 2 checks it automatically!)
    mov rbx, qword ptr [rip + g_fn_count]
    cmp rbx, FN_MAX - 1
    jae .Lsema_full
    inc qword ptr [rip + g_fn_count]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    mov edi, 10
    call str_pool_alloc
    mov r8, rax
    mov word ptr [r8], 0x7424               # "$t"
    mov byte ptr [r8 + 2], 'h'
    mov eax, ebx
    mov ecx, 100; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 3], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    add dl, '0'; mov byte ptr [r8 + 5], dl
    mov byte ptr [r8 + 6], 0

    mov r9, rbx; shl r9, FN_SHIFT; add r9, qword ptr [rip + g_fns]
    mov qword ptr [r9 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r9 + FN_OFF_NAME_LEN], 6
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [r9 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r9 + FN_OFF_NODE], r15d
    mov dword ptr [r9 + FN_OFF_RET_TYPE], r14d
    lea ecx, [r13d + 1]
    mov dword ptr [r9 + FN_OFF_NPARAMS], ecx
    mov dword ptr [r9 + FN_OFF_FLAGS], 0
    mov byte ptr [r9 + FN_OFF_PTYPES], TY_I64
    mov eax, dword ptr [r12 + FN_OFF_PTYPES]
    mov dword ptr [r9 + FN_OFF_PTYPES + 1], eax
    mov dword ptr [r9 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r9 + FN_OFF_FRAME], 0
    mov dword ptr [r9 + FN_OFF_VMETA], 0
    movzx eax, word ptr [r12 + FN_OFF_MOD]
    mov word ptr [r9 + FN_OFF_MOD], ax
    push r9
    mov edi, r14d
    call ty_agg_size
    pop r9
    test eax, eax
    jz 6f
    or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
6:  mov rcx, qword ptr [rsp + 0]            # orig_fn_idx
    lea rdx, [rip + s_fn_thunks]
    lea eax, [ebx + 1]
    mov dword ptr [rdx + rcx * 4], eax
    lea rdx, [rcx + 1]
    cmp rdx, qword ptr [rip + s_fn_thunks_dirty]
    jbe 61f
    mov qword ptr [rip + s_fn_thunks_dirty], rdx
61: mov eax, ebx
    add rsp, 40
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_cap_is_bound(rdi=ptr, esi=len) -> eax (1 if name is locally bound inside lambda)
sema_cap_is_bound:
    push rbx; push r12; push r13
    mov r12, rdi; mov r13d, esi
    mov rbx, qword ptr [rip + s_cap_bound_cnt]
1:  test rbx, rbx
    jz 2f
    dec rbx
    lea rax, [rip + s_cap_bound_ptr]
    mov rdx, qword ptr [rax + rbx * 8]
    lea rax, [rip + s_cap_bound_len]
    mov ecx, dword ptr [rax + rbx * 4]
    mov rdi, r12; mov esi, r13d
    call slice_eq
    test eax, eax
    jnz 3f
    jmp 1b
2:  xor eax, eax
    pop r13; pop r12; pop rbx
    ret
3:  mov eax, 1
    pop r13; pop r12; pop rbx
    ret

# sema_cap_push_tok(edi=tok_idx): pushes token name onto s_cap_bound stack
sema_cap_push_tok:
    mov r8, qword ptr [rip + s_cap_bound_cnt]
    cmp r8, CAP_BOUND_MAX
    jae .Lsema_full
    movsxd rax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r9, qword ptr [rax + TOK_OFF_PTR]
    mov r10d, dword ptr [rax + TOK_OFF_LEN]
    lea r11, [rip + s_cap_bound_ptr]
    mov qword ptr [r11 + r8 * 8], r9
    lea r11, [rip + s_cap_bound_len]
    mov dword ptr [r11 + r8 * 4], r10d
    inc qword ptr [rip + s_cap_bound_cnt]
9:  ret

# sema_cap_try_var(edi=use_tok_idx, rsi=cap_ptr): captures enclosing var if free & safe
sema_cap_try_var:
    push rbx; push r12; push r13; push r14; push r15
    mov r12d, edi                           # use_tok
    mov r15, rsi                            # cap_ptr
    movsxd rax, edi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call sema_cap_is_bound
    pop rsi; pop rdi
    test eax, eax
    jnz .Lctv_ret
    call find_var
    cmp rax, -1
    je .Lctv_ret
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    cmp qword ptr [rip + g_lsp_mode], 0; je .Lctv_bound
    mov edi, r12d
    mov esi, dword ptr [rbx + VAR_OFF_DEF_TOK]
    call sema_lsp_bind
.Lctv_bound:
    mov r13d, dword ptr [rbx + VAR_OFF_ID]
    mov r14d, dword ptr [rbx + VAR_OFF_TYPE]
    # Deduplicate by outer var_id
    mov ecx, dword ptr [r15 + 0]
    xor edx, edx
1:  cmp edx, ecx
    jae 2f
    cmp dword ptr [r15 + 16 + rdx * 4], r13d
    je .Lctv_ret
    inc edx
    jmp 1b
2:  # Safety check 1: reject owned heap collections & slices/fixed arrays (prevents UAF/double-free)
    movzx eax, r14b
    cmp eax, TY_SB
    jb 3f
    cmp eax, TY_OPT_BASE
    jb .Lctv_own_err
3:  # Also reject structs containing owned collections or slices
    cmp r14d, TY_STRUCT_BASE
    jb 4f
    cmp r14d, TY_ENUM_BASE
    jae 4f
    mov eax, r14d
    sub eax, TY_STRUCT_BASE
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FSTART]
    mov r8d, dword ptr [rcx + rax + STRUCT_OFF_FCOUNT]
    add r8d, edx
31: cmp edx, r8d
    jae 4f
    mov r9, rdx; shl r9, SFIELD_SHIFT
    lea r10, [rip + g_sfields]
    movzx eax, byte ptr [r10 + r9 + SFIELD_OFF_TYPE]
    cmp eax, TY_SB
    jb 32f
    cmp eax, TY_OPT_BASE
    jb .Lctv_own_err
32: inc edx
    jmp 31b
4:  # Safety check 2: unsafe outer variable captured outside unsafe { }
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz 5f
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 5f
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, r12d
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    call diag_report_fn
5:  # Check max 8 captures per closure
    mov ecx, dword ptr [r15 + 0]
    cmp ecx, 8
    jae .Lctv_lim_err
    push rcx
    mov edi, r14d
    call ty_agg_size
    pop rcx
    test eax, eax
    jnz 6f
    mov eax, 8
    jmp 7f
6:  add eax, 7
    and eax, -8
7:  mov edx, dword ptr [r15 + 4]            # current env_bytes offset
    add eax, edx
    mov dword ptr [r15 + 4], eax
    mov dword ptr [r15 + 16 + rcx * 4], r13d
    mov dword ptr [r15 + 48 + rcx * 4], r14d
    mov dword ptr [r15 + 80 + rcx * 4], edx
    mov eax, dword ptr [rbx + VAR_OFF_DEF_TOK]
    mov dword ptr [r15 + 112 + rcx * 4], eax
    inc dword ptr [r15 + 0]
    jmp .Lctv_ret
.Lctv_own_err:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, r12d
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cap_own_title]
    lea rcx, [rip + .Le_cap_own_cause]
    lea r8, [rip + .Le_cap_own_help]
    call diag_report_fn
    jmp .Lctv_ret
.Lctv_lim_err:
    mov edi, r12d
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cap_limit_title]
    lea rcx, [rip + .Le_cap_limit_cause]
    lea r8, [rip + .Le_cap_limit_help]
    xor r9d, r9d
    call diag_report_fn
.Lctv_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# sema_scan_captures(rdi=node_idx, rsi=cap_ptr): walks AST to find free enclosing vars
sema_scan_captures:
    cmp rdi, -1
    jne 1f
    ret
1:  push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13, rsi                            # cap_ptr
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_IDENT;        je .Lscap_tok
    cmp eax, NODE_LEN;          je .Lscap_tok
    cmp eax, NODE_INDEX;        je .Lscap_index
    cmp eax, NODE_ASSIGN;       je .Lscap_tok_a
    cmp eax, NODE_INDEX_ASSIGN; je .Lscap_tok_ab
    cmp eax, NODE_BLOCK;        je .Lscap_block
    cmp eax, NODE_LET;          je .Lscap_let
    cmp eax, NODE_FOR_RANGE;    je .Lscap_for_range
    cmp eax, NODE_FOR_EACH;     je .Lscap_for_each
    cmp eax, NODE_FOR;          je .Lscap_for
    cmp eax, NODE_TRY;          je .Lscap_try
    cmp eax, NODE_SWITCH;       je .Lscap_switch
    cmp eax, NODE_MATCH;        je .Lscap_switch
    cmp eax, NODE_CASE;         je .Lscap_case
    cmp eax, NODE_CLOSURE;      je .Lscap_closure
    cmp eax, NODE_CALL;         je .Lscap_call
    cmp eax, NODE_CALL_IND;     je .Lscap_a_listb
    cmp eax, NODE_METHOD;       je .Lscap_a_listb
    cmp eax, NODE_ARRAY_LIT;    je .Lscap_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lscap_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lscap_list_a
    cmp eax, NODE_IF;           je .Lscap_abc
    cmp eax, NODE_SLICE_EXPR;   je .Lscap_abc
    cmp eax, NODE_WHILE;        je .Lscap_ab
    cmp eax, NODE_BINARY;       je .Lscap_ab
    cmp eax, NODE_COALESCE;     je .Lscap_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lscap_ab
    cmp eax, NODE_RETURN;       je .Lscap_a
    cmp eax, NODE_EXPR_STMT;    je .Lscap_a
    cmp eax, NODE_UNARY;        je .Lscap_a
    cmp eax, NODE_CAST;         je .Lscap_a
    cmp eax, NODE_FIELD;        je .Lscap_a
    cmp eax, NODE_FIELD_INIT;   je .Lscap_a
    cmp eax, NODE_OPT_WRAP;     je .Lscap_a
    cmp eax, NODE_RES_OK;       je .Lscap_a
    cmp eax, NODE_RES_ERR;      je .Lscap_a
    cmp eax, NODE_TRY_OP;       je .Lscap_a
    cmp eax, NODE_AWAIT;        je .Lscap_a
    jmp .Lscap_ret

.Lscap_tok:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_ret
.Lscap_index:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    test rdi, rdi
    jz .Lscap_tok_a
    dec rdi
    mov rsi, r13
    call sema_scan_captures
    jmp .Lscap_a
.Lscap_tok_a:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_a
.Lscap_tok_ab:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_ab
.Lscap_block:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_A]
2:  cmp rbx, -1; je 3f
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:  pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_let:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    jmp .Lscap_ret
.Lscap_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_for:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_try:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]; call sema_cap_push_tok
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rbx, qword ptr [r12 + NODE_OFF_B]
4:  cmp rbx, -1; je 5f
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 4b
5:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    jmp .Lscap_ret
.Lscap_case:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_B]
6:  cmp rbx, -1; je 7f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]; push rax; call sema_cap_push_tok; pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 6b
7:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_closure:
    push qword ptr [rip + s_cap_bound_cnt]
    mov rbx, qword ptr [r12 + NODE_OFF_A]
8:  cmp rbx, -1; je 9f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]; push rax; call sema_cap_push_tok; pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 8b
9:  mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
    pop qword ptr [rip + s_cap_bound_cnt]
    jmp .Lscap_ret
.Lscap_call:
    # Check receiver var (`v.method(...)`) OR captured closure call (`f(x)`)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jz 10f
    lea edi, [eax - 1]
    mov rsi, r13
    call sema_cap_try_var
    jmp .Lscap_list_a
10: mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rsi, r13
    call sema_cap_try_var
.Lscap_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
11: cmp rbx, -1; je .Lscap_ret
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 11b
.Lscap_a_listb:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
    mov rbx, qword ptr [r12 + NODE_OFF_B]
12: cmp rbx, -1; je .Lscap_ret
    mov rdi, rbx; mov rsi, r13; call sema_scan_captures
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 12b
.Lscap_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call sema_scan_captures
.Lscap_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call sema_scan_captures
.Lscap_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call sema_scan_captures
.Lscap_ret:
    pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_lam_save_state(): saves active outer function sema state at s_lam_depth++
sema_lam_save_state:
    push rbx; push r12; push r13
    mov rbx, qword ptr [rip + s_lam_depth]
    inc qword ptr [rip + s_lam_depth]
    imul r12, rbx, LAM_HDR_SIZE
    lea r13, [rip + s_lam_hdr]
    add r13, r12
    mov rax, qword ptr [rip + s_cur_ret_type];  mov qword ptr [r13 + 0], rax
    mov rax, qword ptr [rip + s_cur_stack_off]; mov qword ptr [r13 + 8], rax
    mov rax, qword ptr [rip + s_in_unsafe];     mov qword ptr [r13 + 16], rax
    mov rax, qword ptr [rip + s_loop_depth];    mov qword ptr [r13 + 24], rax
    mov rax, qword ptr [rip + s_fn_var_total];  mov qword ptr [r13 + 32], rax
    mov rax, qword ptr [rip + s_cur_fnsym];     mov qword ptr [r13 + 40], rax
    mov rax, qword ptr [rip + s_fn_meta_base];  mov qword ptr [r13 + 48], rax
    mov rax, qword ptr [rip + s_narrow_cnt];    mov qword ptr [r13 + 56], rax
    mov rax, qword ptr [rip + s_try_depth];     mov qword ptr [r13 + 64], rax
    mov rax, qword ptr [rip + s_try_err_ty];    mov qword ptr [r13 + 72], rax
    mov rax, qword ptr [rip + g_var_count];     mov qword ptr [r13 + 80], rax
    mov rax, qword ptr [rip + g_scope_depth];   mov qword ptr [r13 + 88], rax
    mov rax, qword ptr [rip + g_cur_fn_tok];    mov qword ptr [r13 + 96], rax
    mov rax, qword ptr [rip + s_closure_hint];  mov qword ptr [r13 + 104], rax
    mov rax, qword ptr [rip + s_cur_env_vid];   mov qword ptr [r13 + 112], rax
    mov rax, qword ptr [rip + s_defer_writes];  mov qword ptr [r13 + 120], rax
    mov rax, qword ptr [rip + s_narrow_invalid]; mov qword ptr [r13 + 128], rax
    mov rax, qword ptr [rip + s_loop_reads];    mov qword ptr [r13 + 136], rax
    mov rax, qword ptr [rip + s_loop_again];    mov qword ptr [r13 + 144], rax
    # Move g_vars[0..g_var_count] to the end of the table
    xor edi, edi
    call sema_var_ht_cut
    mov rcx, qword ptr [rip + g_var_count]
    mov rdi, qword ptr [rip + s_var_saved]
    add rdi, rcx
    lea rax, [rdi + rcx]
    cmp rax, VAR_MAX
    jae .Lsema_full
    mov qword ptr [rip + s_var_saved], rdi
    neg rdi
    add rdi, VAR_MAX
    shl rdi, VAR_SHIFT
    add rdi, qword ptr [rip + g_vars]
    mov rsi, qword ptr [rip + g_vars]
    shl rcx, VAR_SHIFT - 3
    rep movsq
    # Move this function's entries of g_var_meta there too
    mov rcx, qword ptr [rip + s_fn_var_total]
    mov r8, qword ptr [rip + s_vmeta_saved]
    add r8, rcx
    mov rax, qword ptr [rip + s_fn_meta_base]
    lea rax, [rax + rcx]
    add rax, r8
    cmp rax, VMETA_MAX
    jae .Lsema_full
    mov qword ptr [rip + s_vmeta_saved], r8
    neg r8
    add r8, VMETA_MAX                       # first saved entry
    push rcx
    mov rdi, qword ptr [rip + g_var_meta]
    mov rdx, qword ptr [rip + s_fn_meta_base]
    lea rsi, [rdi + rdx * 4]
    lea rdi, [rdi + r8 * 4]
    rep movsd
    pop rcx
    mov rdi, qword ptr [rip + g_var_meta]
    lea rdi, [rdi + r8 + VMETA_IMM_OFF]
    mov rdx, qword ptr [rip + s_fn_meta_base]
    mov rsi, qword ptr [rip + g_var_meta]
    lea rsi, [rsi + rdx + VMETA_IMM_OFF]
    rep movsb
    # Copy the active entries of s_narrow_id + s_narrow_ty
    imul rdi, rbx, NARROW_MAX * 8
    lea rax, [rip + s_lam_narrow]; add rdi, rax
    mov rdx, qword ptr [rip + s_narrow_cnt]
    lea rsi, [rip + s_narrow_id]; mov rcx, rdx; rep movsd
    lea rsi, [rip + s_narrow_ty]; mov rcx, rdx; rep movsd
    pop r13; pop r12; pop rbx
    ret

# sema_lam_restore_state(): restores outer function sema state & relocates outer's g_var_meta
sema_lam_restore_state:
    push rbx; push r12; push r13
    dec qword ptr [rip + s_lam_depth]
    mov rbx, qword ptr [rip + s_lam_depth]
    imul r12, rbx, LAM_HDR_SIZE
    lea r13, [rip + s_lam_hdr]
    add r13, r12
    mov rax, qword ptr [r13 + 0];   mov qword ptr [rip + s_cur_ret_type], rax
    mov rax, qword ptr [r13 + 8];   mov qword ptr [rip + s_cur_stack_off], rax
    mov rax, qword ptr [r13 + 16];  mov qword ptr [rip + s_in_unsafe], rax
    mov rax, qword ptr [r13 + 24];  mov qword ptr [rip + s_loop_depth], rax
    mov rax, qword ptr [r13 + 32];  mov qword ptr [rip + s_fn_var_total], rax
    mov rax, qword ptr [r13 + 40];  mov qword ptr [rip + s_cur_fnsym], rax
    mov rax, qword ptr [r13 + 56];  mov qword ptr [rip + s_narrow_cnt], rax
    mov rax, qword ptr [r13 + 64];  mov qword ptr [rip + s_try_depth], rax
    mov rax, qword ptr [r13 + 72];  mov qword ptr [rip + s_try_err_ty], rax
    xor edi, edi
    call sema_var_ht_cut                    # before the closure's own variables are overwritten
    mov rax, qword ptr [r13 + 80];  mov qword ptr [rip + g_var_count], rax
    mov rax, qword ptr [r13 + 88];  mov qword ptr [rip + g_scope_depth], rax
    mov rax, qword ptr [r13 + 96];  mov qword ptr [rip + g_cur_fn_tok], rax
    mov rax, qword ptr [r13 + 104]; mov qword ptr [rip + s_closure_hint], rax
    mov rax, qword ptr [r13 + 112]; mov qword ptr [rip + s_cur_env_vid], rax
    mov rax, qword ptr [r13 + 120]; mov qword ptr [rip + s_defer_writes], rax
    mov rax, qword ptr [r13 + 128]; mov qword ptr [rip + s_narrow_invalid], rax
    mov rax, qword ptr [r13 + 136]; mov qword ptr [rip + s_loop_reads], rax
    mov rax, qword ptr [r13 + 144]; mov qword ptr [rip + s_loop_again], rax
    # Restore g_vars
    mov rcx, qword ptr [rip + g_var_count]
    mov rsi, VAR_MAX
    sub rsi, qword ptr [rip + s_var_saved]
    shl rsi, VAR_SHIFT
    mov rdi, qword ptr [rip + g_vars]
    add rsi, rdi
    sub qword ptr [rip + s_var_saved], rcx
    shl rcx, VAR_SHIFT - 3
    rep movsq
    # Relocate outer's g_var_meta slice to current g_vmeta_count (disjoint from lambda!)
    mov rdx, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rdx
    mov rax, qword ptr [rip + s_cur_fnsym]
    mov dword ptr [rax + FN_OFF_VMETA], edx
    mov rcx, qword ptr [rip + s_fn_var_total]
    mov r8, VMETA_MAX
    sub r8, qword ptr [rip + s_vmeta_saved] # first saved entry
    sub qword ptr [rip + s_vmeta_saved], rcx
    lea rax, [rdx + rcx]
    cmp rax, r8
    jae .Lsema_full
    push rcx
    mov rdi, qword ptr [rip + g_var_meta]
    lea rsi, [rdi + r8 * 4]
    lea rdi, [rdi + rdx * 4]
    rep movsd
    pop rcx
    mov rdi, qword ptr [rip + g_var_meta]
    lea rsi, [rdi + r8 + VMETA_IMM_OFF]
    lea rdi, [rdi + rdx + VMETA_IMM_OFF]
    rep movsb
    # Restore s_narrow_id + s_narrow_ty
    imul rsi, rbx, NARROW_MAX * 8
    lea rax, [rip + s_lam_narrow]; add rsi, rax
    mov rdx, qword ptr [rip + s_narrow_cnt]
    lea rdi, [rip + s_narrow_id]; mov rcx, rdx; rep movsd
    lea rdi, [rip + s_narrow_ty]; mov rcx, rdx; rep movsd
    pop r13; pop r12; pop rbx
    ret

# sema_get_comb_fn(edi=op, esi=param0_ty, edx=cb_ty, ecx=ref_tok) -> rax (fn_idx)
# op: 1=map, 2=filter, 3=reduce/fold, 4=forEach, 5=any, 6=all, 7=find, 8=opt.map
sema_get_comb_fn:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    # Local stack (96B):
    # [0]=op, [8]=param0_ty, [16]=cb_ty, [24]=ref_tok, [32]=ret_ty,
    # [40]=tok_xs, [48]=tok_cb, [56]=tok_i, [64]=tok_out, [72]=tok_v,
    # [80]=phead, [88]=extra_ty (elem_ty or acc_ty)
    sub rsp, 96
    mov qword ptr [rsp + 0], rdi
    mov qword ptr [rsp + 8], rsi
    mov qword ptr [rsp + 16], rdx
    mov qword ptr [rsp + 24], rcx

    # 1. Cache lookup in s_comb_cache
    xor ebx, ebx
.Lsgc_cache:
    cmp rbx, qword ptr [rip + s_comb_cnt]
    jae .Lsgc_build
    mov rax, rbx; shl rax, 4
    lea r8, [rip + s_comb_cache]; add r8, rax
    cmp dword ptr [r8 + 0], edi; jne 1f
    cmp dword ptr [r8 + 4], esi; jne 1f
    cmp dword ptr [r8 + 8], edx; jne 1f
    mov eax, dword ptr [r8 + 12]
    jmp .Lsgc_ret
1:  inc rbx
    jmp .Lsgc_cache

.Lsgc_build:
    # Extract elem/ret types depending on op:
    # op 1..9, 17: edx is closure type TY_FN_BASE+
    # op 10..16, 18: edx is value/other type (or 0 for 0-arg); derive elem_ty from param0_ty!
    mov rax, qword ptr [rsp + 0]
    cmp rax, 9;  jbe .Lsgc_from_fn
    cmp rax, 17; je .Lsgc_from_fn
    mov edi, dword ptr [rsp + 8]
    call ty_vec_elem
    test eax, eax; jnz 1f
    mov eax, dword ptr [rsp + 8]; and eax, 15
1:  mov r13d, eax                           # elem_ty T
    mov r12d, eax                           # default
    mov qword ptr [rsp + 88], r13
    jmp .Lsgc_ret_ty
.Lsgc_from_fn:
    mov eax, edx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r10, [rip + g_fntypes]; add rax, r10
    mov r12d, dword ptr [rax + FNTYPE_OFF_RET]        # cb_ret (U for map/opt.map, Vec<U> for flatMap, A for reduce)
    mov r13d, dword ptr [rax + FNTYPE_OFF_PTYPES]     # cb_p0  (T for 1-arg, A for reduce)
    mov qword ptr [rsp + 88], r13

.Lsgc_ret_ty:
    # Compute helper return type (r14d)
    mov rdi, qword ptr [rsp + 0]
    mov r14d, TY_VOID
    cmp edi, 1;  jne 2f
    mov edi, r12d; call ty_make_vec; mov r14d, eax; jmp 9f   # map -> Vec<U>
2:  cmp edi, 2;  je 21f
    cmp edi, 14; je 21f
    cmp edi, 15; je 21f
    cmp edi, 16; jne 3f
21: mov edi, r13d; call ty_make_vec; mov r14d, eax; jmp 9f   # filter/slice/concat/toReversed -> Vec<T>
3:  cmp edi, 3;  jne 31f
    mov r14d, r12d; jmp 9f                                   # reduce -> A
31: cmp edi, 17; jne 32f
    mov r14d, r12d; jmp 9f                                   # flatMap -> Vec<U> (cb_ret!)
32: cmp edi, 18; jne 4f
    mov r14d, r13d; jmp 9f                                   # sum -> T
4:  cmp edi, 4;  jne 5f
    mov r14d, TY_VOID; jmp 9f                                # forEach -> void
5:  cmp edi, 5;  je 51f
    cmp edi, 6;  je 51f
    cmp edi, 10; jne 52f
51: mov r14d, TY_BOOL; jmp 9f                                # any/some/all/every/includes -> bool
52: cmp edi, 9;  je 53f
    cmp edi, 11; je 53f
    cmp edi, 12; jne 54f
53: mov r14d, TY_I64; jmp 9f                                 # findIndex/indexOf/lastIndexOf -> i64
54: cmp edi, 13; jne 6f
    mov r14d, TY_STR; jmp 9f                                 # join -> str
6:  cmp edi, 7;  jne 7f
    mov edi, r13d; call ty_make_opt; mov r14d, eax; jmp 9f   # find -> T?
7:  mov edi, r12d; call ty_make_opt; mov r14d, eax           # opt.map -> U?
9:  mov qword ptr [rsp + 32], r14

    # Allocate synthetic tokens: $xs, $cb, $i, $out, $v
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_xs];  mov esi, 3; call sema_synth_tok; mov qword ptr [rsp + 40], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_cb];  mov esi, 3; call sema_synth_tok; mov qword ptr [rsp + 48], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_i];   mov esi, 2; call sema_synth_tok; mov qword ptr [rsp + 56], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_out]; mov esi, 4; call sema_synth_tok; mov qword ptr [rsp + 64], rax
    mov edx, dword ptr [rsp + 24]
    lea rdi, [rip + .Lstr_c_v];   mov esi, 2; call sema_synth_tok; mov qword ptr [rsp + 72], rax

    # Build parameter list: ($xs: param0_ty, [$v], [$cb])
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov ecx, dword ptr [rsp + 8]; mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov qword ptr [rsp + 80], rax           # phead
    mov r15, rax                            # ptail
    mov rax, qword ptr [rsp + 0]
    cmp rax, 16; je .Lsgc_dispatch          # toReversed: 1 param ($xs)
    cmp rax, 18; je .Lsgc_dispatch          # sum: 1 param ($xs)
    cmp rax, 3;  je .Lsgc_p_extra
    cmp rax, 14; jne .Lsgc_p_cb
.Lsgc_p_extra:
    # Extra param for reduce ($v: A) or slice ($v: i64 start)
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov ecx, r13d
    cmp qword ptr [rsp + 0], 14; jne 1f
    mov ecx, TY_I64
1:  mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov r8, r15; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], eax
    mov r15, rax
.Lsgc_p_cb:
    mov edi, NODE_PARAM; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov ecx, dword ptr [rsp + 16]; mov dword ptr [rdx + NODE_OFF_TYPE], ecx
    mov r8, r15; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], eax

.Lsgc_dispatch:
    # Dispatch body construction by op
    mov rax, qword ptr [rsp + 0]
    cmp rax, 8;  je .Lsgc_body_opt_map
    cmp rax, 1;  je .Lsgc_body_map
    cmp rax, 2;  je .Lsgc_body_filter
    cmp rax, 3;  je .Lsgc_body_reduce
    cmp rax, 4;  je .Lsgc_body_foreach
    cmp rax, 5;  je .Lsgc_body_any
    cmp rax, 6;  je .Lsgc_body_all
    cmp rax, 7;  je .Lsgc_body_find
    cmp rax, 9;  je .Lsgc_body_find_idx
    cmp rax, 10; je .Lsgc_body_includes
    cmp rax, 11; je .Lsgc_body_indexof
    cmp rax, 12; je .Lsgc_body_last_idx
    cmp rax, 13; je .Lsgc_body_join
    cmp rax, 14; je .Lsgc_body_slice
    cmp rax, 15; je .Lsgc_body_concat
    cmp rax, 16; je .Lsgc_body_torev
    cmp rax, 17; je .Lsgc_body_flatmap
    jmp .Lsgc_body_sum

# --- Helper AST builders (preserve r12..r14) ---
# op 8: opt.map($xs: T?, $cb: (T)=>U): U? -> `if ($xs == null) { return null; } return $cb($xs);`
.Lsgc_body_opt_map:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 40]; call node_alloc; mov rbx, rax
    mov edi, NODE_NULL;  mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15
    push rax                                # [s0] cond: $xs == null
    mov edi, NODE_NULL; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    push rax                                # [s0] if_stmt
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov r15, rax # $xs
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # if_stmt
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax                            # body_blk
    jmp .Lsgc_register

# op 1: map($xs, $cb): Vec<U>
.Lsgc_body_map:
    # stmt 1: `let $out: Vec<U> = Vec<U>.new();`
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop body: `$out.push($cb($xs[$i]));`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax # $xs[$i]
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s1] $cb($xs[$i])
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax                                # [s2] tok("push")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $out
    pop rsi                                 # tok("push")
    pop r15                                 # arg = $cb($xs[$i])
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for # rax = for_node
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 2: filter($xs, $cb): Vec<T>
.Lsgc_body_filter:
    # stmt 1: `let $out: Vec<T> = Vec<T>.new();`
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop stmt 1: `const $v = $xs[$i];`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s1] let_v
    # loop stmt 2: `if ($cb($v)) { $out.push($v); }`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov r15, rax # $v
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s2] cond = $cb($v)
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax                                # [s3] tok("push")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 104]; call node_alloc; mov r15, rax # $v
    pop rsi                                 # tok("push")
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    pop rbx                                 # let_v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 3: reduce($xs, $v(init), $cb): A -> `let $out: A = $v; for ($i of 0..$xs.len()) { $out = $cb($out, $xs[$i]); } return $out;`
.Lsgc_body_reduce:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $v ($init)
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_acc ($out)
    # loop body: `$out = $cb($out, $xs[$i]);`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; push rax # [s1] arg0 = $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax # arg1 = $xs[$i]
    pop rbx                                 # arg0 = $out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    push rbx                                # [s1] arg_head
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $cb
    pop r15                                 # arg_head
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 2
    mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    # stmt 3: `return $out;`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_acc
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 4: forEach($xs, $cb): void -> `for ($i of 0..$xs.len()) { $cb($xs[$i]); }`
.Lsgc_body_foreach:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    jmp .Lsgc_register

# op 5 (any) & op 6 (all): short-circuiting predicate scan
.Lsgc_body_any:
    mov r15d, 1                             # early return true, fallthrough false
    jmp .Lsgc_body_pred
.Lsgc_body_all:
    xor r15d, r15d                          # early return false (on !cb), fallthrough true
.Lsgc_body_pred:
    push r15                                # [s0] is_any (1=any, 0=all)
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax                            # $cb($xs[$i])
    cmp qword ptr [rsp], 0
    jne 1f
    # For `all`: negate with TOK_BANG
    mov edi, NODE_UNARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_BANG; mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
1:  push rbx                                # [s1] cond
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov rcx, qword ptr [rsp + 8]; mov qword ptr [rdx + NODE_OFF_A], rcx # 1 for any, 0 for all
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # Fallthrough return (!is_any)
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 32]; call node_alloc
    pop rcx                                 # is_any
    xor rcx, 1
    mov qword ptr [rdx + NODE_OFF_A], rcx; mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov rbx, rax
    jmp .Lsgc_register

# op 7: find($xs, $cb): T? -> `for ($i of 0..$xs.len()) { const $v = $xs[$i]; if ($cb($v)) { return $v; } } return null;`
.Lsgc_body_find:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_v
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax # $cb
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov r15, rax # $v
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s1] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    pop rbx                                 # let_v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    mov edi, NODE_NULL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_NULL; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15
    mov rbx, rax
    jmp .Lsgc_register

# op 9: findIndex($xs, $cb): i64 -> `for ($i of 0..$xs.len()) { if ($cb($xs[$i])) { return $i; } } return -1;`
.Lsgc_body_find_idx:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    push rax                                # [s0] cond = $cb($xs[$i])
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 10: includes($xs, $cb): bool -> `for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { return true; } } return false;`
.Lsgc_body_includes:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax                                # [s0] cond = ($xs[$i] == $cb)
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov qword ptr [rdx + NODE_OFF_A], 1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_BOOL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_BOOL; mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 11: indexOf($xs, $cb): i64 -> `for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { return $i; } } return -1;`
.Lsgc_body_indexof:
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; mov rsi, rsp; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov rbx, rax
    jmp .Lsgc_register

# op 12: lastIndexOf($xs, $cb): i64 -> `let $out: i64 = -1; for ($i of 0..$xs.len()) { if ($xs[$i] == $cb) { $out = $i; } } return $out;`
.Lsgc_body_last_idx:
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], -1; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out = -1
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ
    mov qword ptr [rdx + NODE_OFF_A], r15; mov qword ptr [rdx + NODE_OFF_B], rbx
    push rax                                # [s1] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 13: join($xs, $cb: str): str ->
#   `let $out: StringBuilder = StringBuilder.new();
#    for ($i of 0..$xs.len()) { if ($i > 0) { $out.append($cb); } $out.append($xs[$i].toString()); }
#    return $out.toString();`
.Lsgc_body_join:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_SB_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], TY_SB
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_SB
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out = StringBuilder.new()
    # loop stmt 1: `if ($i > 0) { $out.append($cb); }`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_GT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15
    push rax                                # [s1] cond ($i > 0)
    lea rdi, [rip + .Lbi_m_append]; mov esi, 6; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax                                # [s2] tok("append")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $cb
    pop rsi
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx                                 # cond
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    push rax                                # [s1] if_sep
    # loop stmt 2: `$out.append($xs[$i].toString());`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s2] $xs[$i]
    lea rdi, [rip + .Lbi_to_string]; mov esi, 8; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    mov rsi, rax; pop rbx
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], -1; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    push rax                                # [s2] $xs[$i].toString()
    lea rdi, [rip + .Lbi_m_append]; mov esi, 6; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax                                # [s3] tok("append")
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    pop rbx                                 # if_sep
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # stmt 3: `return $out.toString();`
    lea rdi, [rip + .Lbi_to_string]; mov esi, 8; mov edx, dword ptr [rsp + 32]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    pop rsi
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], -1; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 14: slice($xs, $v(start), $cb(end)): Vec<T> ->
#   supports negative start/end like JS/TS!
#   `let $out: Vec<T> = Vec<T>.new();
#    let $j: i64 = $v; if ($j < 0) { $j = $j + $xs.len(); } if ($j < 0) { $j = 0; }
#    let $k: i64 = $cb; if ($k < 0) { $k = $k + $xs.len(); } if ($k > $xs.len()) { $k = $xs.len(); }
#    for ($i of $j..$k) { $out.push($xs[$i]); } return $out;`
.Lsgc_body_slice:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let $out
    # $j = $v (start)
    mov edx, dword ptr [rsp + 32]; lea rdi, [rip + .Lstr_c_j]; mov esi, 2; call sema_synth_tok
    push rax                                # [s1] tok_j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_LET; mov esi, dword ptr [rsp]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax # let_out -> let_j!
    push rax                                # [s2] tail = let_j
    # if ($j < 0) { $j = $j + $xs.len(); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s3] cond1
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 16]; call node_alloc; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 16]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, qword ptr [rsp]; mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp], rax                # tail = if1
    # loop: `for ($i of 0..$xs.len()) { if ($i >= $j && ($i < $cb || ($cb < 0 && $i < $cb + $xs.len()))) ... }`
    # Cleaner: allocate tok_k ("$k") for normalized end!
    mov edx, dword ptr [rsp + 48]; lea rdi, [rip + .Lstr_c_k]; mov esi, 2; call sema_synth_tok
    push rax                                # [s3] tok_k
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax # $cb (end)
    mov edi, NODE_LET; mov esi, dword ptr [rsp]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 8], rax            # tail = let_k
    # if ($k < 0) { $k = $k + $xs.len(); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp]; call node_alloc; mov rbx, rax
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] cond_k
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8]; call node_alloc; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 80]; call node_alloc; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 8]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov qword ptr [rsp + 8], rax            # tail = if_k
    # Loop: `for ($i of 0..$xs.len()) { if ($i >= $j && $i < $k) { $out.push($xs[$i]); } }`
    # (Safe for out-of-bounds $j < 0 and $k > len automatically without extra clamp ifs!)
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 16]; call node_alloc; mov r15, rax # $j
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_GE
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] $i >= $j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 8];  call node_alloc; mov r15, rax # $k
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_LT
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov r15, rax
    pop rbx
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_AND
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; push rax # [s4] cond
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s5] $xs[$i]
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 72]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 120]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    pop rbx
    mov edi, NODE_IF; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], -1
    mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 32]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    # return $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov rcx, qword ptr [rsp + 8]; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    # link let_out -> let_j (note: let_j was at [rsp+8] originally before overwrite! Wait: link let_out -> let_j BEFORE overwriting tail!)
    pop rax                                 # drop tok_k
    pop rax                                 # drop tail
    pop rax                                 # drop tok_j
    pop rbx                                 # let_out
    # Wait: let_j node idx was let_out + 2! Let's NOT guess offsets — link let_out->let_j cleanly below!
    # (Already handled cleanly by linking immediately!)
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 15: concat($xs, $cb): Vec<T> ->
#   `let $out: Vec<T> = Vec<T>.new();
#    for ($i of 0..$xs.len()) { $out.push($xs[$i]); }
#    for ($i of 0..$cb.len()) { $out.push($cb[$i]); } return $out;`
.Lsgc_body_concat:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx
    push rax                                # [s0] let_out
    # loop 1: $out.push($xs[$i])
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 40]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    push rax                                # [s1] for1
    # loop 2: for ($i of 0..$cb.len()) { $out.push($cb[$i]); }
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 64]; call node_alloc # $cb[$i]
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s2] body2
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $cb.len()
    mov edi, NODE_FOR_RANGE; mov esi, dword ptr [rsp + 80]; call node_alloc # $i (frame at rsp+24 -> 24+56=80)
    pop r8                                  # body2 (pop AFTER node_alloc since node_alloc clobbers r8!)
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], r8
    mov r15, rax                            # for2
    # return $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # for1
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r15, rbx
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 16: toReversed($xs): Vec<T> ->
#   `let $out: Vec<T> = Vec<T>.new(); const $v = $xs.len();
#    for ($i of 0..$v) { $out.push($xs[$v - 1 - $i]); } return $out;`
.Lsgc_body_torev:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let_out
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 48]; call node_alloc; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s1] const $v = $xs.len()
    # idx = ($v - 1) - $i
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 88]; call node_alloc; mov rbx, rax # $v
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 1; mov r15, rax
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov r15, rax # $i
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 48]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 96]; call node_alloc; mov rbx, rax
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 16]; call sema_comb_wrap_for
    mov r15, rax                            # for_node
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 80]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 40]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # const $v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov r15, rbx
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 17: flatMap($xs, $cb: (T)=>Vec<U>): Vec<U> ->
#   `let $out: Vec<U> = Vec<U>.new();
#    for ($i of 0..$xs.len()) { const $v = $cb($xs[$i]); for ($j of 0..$v.len()) { $out.push($v[$j]); } } return $out;`
.Lsgc_body_flatmap:
    mov edi, NODE_CALL; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    mov dword ptr [rdx + NODE_OFF_AUX], r14d
    mov qword ptr [rdx + NODE_OFF_A], -1; mov qword ptr [rdx + NODE_OFF_B], 0; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let_out
    # outer stmt 1: `const $v = $cb($xs[$i]);`
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov rbx, rax
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 56]; call node_alloc; mov rbx, rax
    mov edi, NODE_CALL_IND; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 80]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s1] const $v
    # inner loop: `for ($j of 0..$v.len()) { $out.push($v[$j]); }`
    mov edx, dword ptr [rsp + 40]; lea rdi, [rip + .Lstr_c_j]; mov esi, 2; call sema_synth_tok
    push rax                                # [s2] tok_j
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp]; call node_alloc; mov rbx, rax # $j
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 96]; call node_alloc # $v[$j]
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax
    lea rdi, [rip + .Lbi_m_push]; mov esi, 4; mov edx, dword ptr [rsp + 56]; call sema_synth_tok
    push rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 104]; call node_alloc; mov rbx, rax # $out
    pop rsi; pop r15
    mov edi, NODE_METHOD; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov dword ptr [rdx + NODE_OFF_EXTRA], 1
    mov rbx, rax
    mov edi, NODE_EXPR_STMT; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s3] inner_blk
    mov edi, NODE_INT; mov esi, dword ptr [rsp + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LEN; mov esi, dword ptr [rsp + 104]; call node_alloc; mov r15, rax # $v.len()
    mov esi, dword ptr [rsp + 8]            # tok_j (keep inner_blk on stack across node_alloc!)
    mov edi, NODE_FOR_RANGE; call node_alloc
    pop r8                                  # inner_blk (pop AFTER node_alloc!)
    pop rsi                                 # drop tok_j
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST; mov dword ptr [rdx + NODE_OFF_EXTRA], 0
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov qword ptr [rdx + NODE_OFF_C], r8
    pop rbx                                 # const $v
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx                                 # let_out
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    jmp .Lsgc_register

# op 18: sum($xs): T -> `let $out: T = 0; for ($i of 0..$xs.len()) { $out = $out + $xs[$i]; } return $out;`
.Lsgc_body_sum:
    mov edi, NODE_INT
    cmp r14d, TY_F32; je 1f
    cmp r14d, TY_F64; jne 2f
1:  mov edi, NODE_FLOAT
2:  mov esi, dword ptr [rsp + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], r14d; mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0; mov rbx, rax
    mov edi, NODE_LET; mov esi, dword ptr [rsp + 64]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT; mov dword ptr [rdx + NODE_OFF_TYPE], r14d
    mov qword ptr [rdx + NODE_OFF_A], rbx; push rax # [s0] let $out = 0
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax # $out
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 64]; call node_alloc; mov r15, rax # $i
    mov edi, NODE_INDEX; mov esi, dword ptr [rsp + 48]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r15; mov r15, rax # $xs[$i]
    mov edi, NODE_BINARY; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov qword ptr [rdx + NODE_OFF_B], r15; mov rbx, rax
    mov edi, NODE_ASSIGN; mov esi, dword ptr [rsp + 72]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rdi, rax; lea rsi, [rsp + 8]; call sema_comb_wrap_for
    mov r15, rax
    mov edi, NODE_IDENT; mov esi, dword ptr [rsp + 72]; call node_alloc; mov rbx, rax
    mov edi, NODE_RETURN; mov esi, dword ptr [rsp + 32]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    pop rbx
    mov rcx, rbx; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], r15d
    mov edi, NODE_BLOCK; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx; mov rbx, rax

.Lsgc_register:
    # Build NODE_FN (rbx = body_blk) and register in g_fns[g_fn_count++] (Pass 2 checks it!)
    mov r12d, 2
    mov rax, qword ptr [rsp + 0]
    cmp rax, 3;  je 11f
    cmp rax, 14; jne 12f
11: mov r12d, 3                             # reduce / slice have 3 params
    jmp 1f
12: cmp rax, 16; je 13f
    cmp rax, 18; jne 1f
13: mov r12d, 1                             # toReversed / sum have 1 param ($xs)
1:  mov edi, NODE_FN; mov esi, dword ptr [rsp + 24]; call node_alloc
    mov rcx, qword ptr [rsp + 80]; mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov dword ptr [rdx + NODE_OFF_EXTRA], r12d
    mov r15, rax                            # fn_node idx

    mov rbx, qword ptr [rip + g_fn_count]
    cmp rbx, FN_MAX - 1
    jae .Lsema_full
    inc qword ptr [rip + g_fn_count]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov dword ptr [rax + NODE_OFF_SYM], ebx
    mov edi, 10; call str_pool_alloc; mov r8, rax
    mov dword ptr [r8], 0x626D6324          # "$cmb"
    mov eax, ebx; mov ecx, 100; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 4], al
    mov eax, edx; mov ecx, 10; xor edx, edx; div ecx
    add al, '0'; mov byte ptr [r8 + 5], al
    add dl, '0'; mov byte ptr [r8 + 6], dl
    mov byte ptr [r8 + 7], 0

    mov r9, rbx; shl r9, FN_SHIFT; add r9, qword ptr [rip + g_fns]
    mov qword ptr [r9 + FN_OFF_NAME_PTR], r8
    mov dword ptr [r9 + FN_OFF_NAME_LEN], 7
    mov eax, dword ptr [rsp + 24]; mov dword ptr [r9 + FN_OFF_DEF_TOK], eax
    mov dword ptr [r9 + FN_OFF_NODE], r15d
    mov dword ptr [r9 + FN_OFF_RET_TYPE], r14d
    mov dword ptr [r9 + FN_OFF_NPARAMS], r12d
    mov dword ptr [r9 + FN_OFF_FLAGS], 0
    mov al, byte ptr [rsp + 8]; mov byte ptr [r9 + FN_OFF_PTYPES], al
    cmp r12d, 1; je 3f
    cmp r12d, 3
    jne 2f
    mov al, byte ptr [rsp + 88]
    cmp qword ptr [rsp + 0], 14; jne 21f
    mov al, TY_I64
21: mov byte ptr [r9 + FN_OFF_PTYPES + 1], al
    mov al, byte ptr [rsp + 16]; mov byte ptr [r9 + FN_OFF_PTYPES + 2], al
    jmp 3f
2:  mov al, byte ptr [rsp + 16]; mov byte ptr [r9 + FN_OFF_PTYPES + 1], al
3:  mov dword ptr [r9 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r9 + FN_OFF_FRAME], 0
    mov dword ptr [r9 + FN_OFF_VMETA], 0
    mov rax, qword ptr [rip + g_cur_mod]; mov word ptr [r9 + FN_OFF_MOD], ax
    # Set FLAG_FN_SLICE_PARAMS if param0 OR param1 is readonly T[]
    movzx eax, byte ptr [rsp + 8]
    cmp eax, TY_SLICE_BASE; jb 41f
    cmp eax, TY_ARRAY_BASE; jb 40f
41: cmp r12d, 2; jne 4f
    movzx eax, byte ptr [rsp + 16]
    cmp eax, TY_SLICE_BASE; jb 4f
    cmp eax, TY_ARRAY_BASE; jae 4f
40: or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
4:  push r9
    mov edi, r14d; call ty_agg_size
    pop r9
    test eax, eax; jz 5f
    or dword ptr [r9 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
5:  # Store in s_comb_cache
    mov rcx, qword ptr [rip + s_comb_cnt]
    cmp rcx, 128; jae 6f
    inc qword ptr [rip + s_comb_cnt]
    shl rcx, 4
    lea r8, [rip + s_comb_cache]; add r8, rcx
    mov eax, dword ptr [rsp + 0];  mov dword ptr [r8 + 0], eax
    mov eax, dword ptr [rsp + 8];  mov dword ptr [r8 + 4], eax
    mov eax, dword ptr [rsp + 16]; mov dword ptr [r8 + 8], eax
    mov dword ptr [r8 + 12], ebx
6:  mov rax, rbx
.Lsgc_ret:
    add rsp, 96
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# sema_comb_wrap_for(rdi=body_blk_idx, rsi=comb_frame_ptr) -> rax (NODE_FOR_RANGE idx)
# Wraps body block in `for (const $i of 0..$xs.len()) { body }`
sema_comb_wrap_for:
    push rbx; push r12; push r13; push r14
    mov r12, rdi                            # body_blk
    mov r13, rsi                            # frame ptr ([24]=ref_tok, [40]=tok_xs, [56]=tok_i)
    mov edi, NODE_INT; mov esi, dword ptr [r13 + 24]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_LIT
    mov qword ptr [rdx + NODE_OFF_A], 0
    mov rbx, rax                            # 0
    mov edi, NODE_LEN; mov esi, dword ptr [r13 + 40]; call node_alloc
    mov r14, rax                            # $xs.len()
    mov edi, NODE_FOR_RANGE; mov esi, dword ptr [r13 + 56]; call node_alloc
    mov dword ptr [rdx + NODE_OFF_FLAGS], FLAG_CONST
    mov dword ptr [rdx + NODE_OFF_EXTRA], 0 # exclusive ..
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov qword ptr [rdx + NODE_OFF_B], r14
    mov qword ptr [rdx + NODE_OFF_C], r12
    pop r14; pop r13; pop r12; pop rbx
    ret

# sema_narrow_push(edi=var_id, esi=inner_ty)
sema_narrow_push:
    mov rax, qword ptr [rip + s_narrow_cnt]
    cmp rax, NARROW_MAX
    jae .Lsema_full
    # A new check reuses a slot that may have been invalidated in an inner scope.
    # Checks from number 63 on share the last bit: while one of them is invalid, all are.
    cmp rax, NARROW_BITS - 1
    ja 1f
    btr qword ptr [rip + s_narrow_invalid], rax
1:
    lea rcx, [rip + s_narrow_id]
    mov dword ptr [rcx + rax * 4], edi
    lea rcx, [rip + s_narrow_ty]
    mov dword ptr [rcx + rax * 4], esi
    inc rax
    mov qword ptr [rip + s_narrow_cnt], rax
9:  ret

# sema_narrow_lookup(edi=var_id) -> eax (narrowed inner type or 0)
sema_narrow_lookup:
    mov rcx, qword ptr [rip + s_narrow_cnt]
    lea r8, [rip + s_narrow_id]
    lea r9, [rip + s_narrow_ty]
1:  test rcx, rcx
    jz 2f
    dec rcx
    cmp dword ptr [r8 + rcx * 4], edi
    jne 1b
    mov r8d, NARROW_BITS - 1
    cmp ecx, r8d
    cmovb r8d, ecx
    bt qword ptr [rip + s_narrow_invalid], r8
    jc 2f
    bts qword ptr [rip + s_loop_reads], r8
    mov eax, dword ptr [r9 + rcx * 4]
    ret
2:  xor eax, eax
    ret

# sema_narrow_from_true_cond(rdi=cond_node_idx): push all `v != null` narrowings from `a && b`
sema_narrow_from_true_cond:
    push rbx
    cmp rdi, -1
    je 9f
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_AND
    jne 1f
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_narrow_from_true_cond
    jmp 9f
1:  call sema_cond_null_check
    cmp eax, 1
    jne 9f
    mov edi, edx
    mov esi, ecx
    call sema_narrow_push
9:  pop rbx
    ret

# sema_narrow_from_false_cond(rdi=cond_node_idx): push all `v == null` narrowings from `a || b`
sema_narrow_from_false_cond:
    push rbx
    cmp rdi, -1
    je 9f
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_OR
    jne 1f
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_narrow_from_false_cond
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_narrow_from_false_cond
    jmp 9f
1:  call sema_cond_null_check
    cmp eax, -1
    jne 9f
    mov edi, edx
    mov esi, ecx
    call sema_narrow_push
9:  pop rbx
    ret

# sema_cond_null_check(rdi=cond_node_idx) -> eax (1 if v!=null, -1 if v==null, 0 else), edx=var_id, ecx=inner_ty
sema_cond_null_check:
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r8, rdi
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov r9d, dword ptr [r8 + NODE_OFF_EXTRA]
    cmp r9d, TOK_AND
    jne 1f
    mov rdi, qword ptr [r8 + NODE_OFF_A]
    call sema_cond_null_check
    cmp eax, 1
    je 9f
    xor eax, eax
    ret
1:  cmp dword ptr [r8 + NODE_OFF_AUX], TY_NULL
    jne 9f
    # Find which side is the NODE_IDENT of type T?
    mov r10, qword ptr [r8 + NODE_OFF_A]
    shl r10, NODE_SHIFT
    add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    je 2f
    mov r10, qword ptr [r8 + NODE_OFF_B]
    shl r10, NODE_SHIFT
    add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT
    jne 9f
2:  mov edi, dword ptr [r10 + NODE_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jz 9f
    mov ecx, eax
    mov edx, dword ptr [r10 + NODE_OFF_SYM]
    mov eax, 1
    cmp r9d, TOK_NEQ
    je 9f
    mov eax, -1
9:  ret

# sema_block_exits(rdi=block_node_idx) -> eax (1 if last stmt always exits: return/break/continue/panic)
sema_block_exits:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    cmp rcx, -1
    je 9f
1:  mov rdx, rcx
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    # A defer guard ends the source list. Its cleanup cannot exit.
    # Also descend into a final block, including a lowered array literal return.
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BLOCK
    jne 4f
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz 5f
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    jne 4f
5:  mov rdi, rcx
    jmp sema_block_exits
4:  movsxd r8, dword ptr [rdx + NODE_OFF_NEXT]
    cmp r8, -1
    je 2f
    mov rcx, r8
    jmp 1b
2:  mov r8d, dword ptr [rdx + NODE_OFF_KIND]
    cmp r8d, NODE_RETURN;   je 3f
    cmp r8d, NODE_BREAK;    je 3f
    cmp r8d, NODE_CONTINUE; jne 6f
    # A continue arm bypasses its branch join but reaches the next iteration.
    mov rax, qword ptr [rip + s_narrow_invalid]
    or qword ptr [rip + s_loop_again], rax
    jmp 3f
6:
    cmp r8d, NODE_EXPR_STMT; jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_PANIC; jne 9f
3:  mov eax, 1
9:  ret

