# compiler/sema/modules/stmt.inc — Statement & switch type checking
# sema_block(rdi=block_node_idx) -> rax = outer owners definitely freed here.
# Returned lists are inactive until the caller takes the corresponding path.
sema_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    xor eax, eax
    cmp rdi, -1
    je .Lsb_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]

    # Save scope, var_count, and null-narrowing stack depth
    mov r13, qword ptr [rip + g_var_count]
    push qword ptr [rip + s_narrow_cnt]
    push 0                         # owners freed in this block
    xor r14d, r14d                 # narrowings invalidated before cleanup
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz .Lsb_walk                  # preserve declaration depth for the remainder
    inc qword ptr [rip + g_scope_depth]

    # Track unsafe block entry
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsb_walk
    inc qword ptr [rip + s_in_unsafe]

.Lsb_walk:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsb_loop:
    cmp rbx, -1
    je .Lsb_exit
    # Lower "defer D; rest" to a guarded remainder block followed by D.
    # The remainder's locals go out of scope before D is checked, and
    # releases in D only become active after the remainder. Repeating this
    # rewrite inside the guard puts multiple cleanups in reverse order.
    mov rcx, rbx
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BLOCK
    jne .Lsb_stmt
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_DEFER
    jz .Lsb_stmt
    push rcx
    mov edi, NODE_BLOCK
    mov esi, dword ptr [rcx + NODE_OFF_TOK]
    call node_alloc
    pop rcx
    mov rdi, qword ptr [rcx + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rdi
    movsxd rdi, dword ptr [rcx + NODE_OFF_NEXT]
    mov qword ptr [rcx + NODE_OFF_A], rdi
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov dword ptr [rcx + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE

    # A write on any exit path invalidates an optional's earlier null check
    # for this cleanup and any outer cleanups. Do not export new narrowings.
    mov r14, qword ptr [rip + s_defer_writes]
    mov qword ptr [rip + s_defer_writes], 0
    mov rdi, rbx
    call sema_stmt
    mov rcx, qword ptr [rip + s_defer_writes]
    or qword ptr [rip + s_defer_writes], r14
    mov r14, rcx
    jmp .Lsb_activate
.Lsb_stmt:
    mov rdi, rbx
    test r14, r14
    jnz .Lsb_cleanup
    call sema_stmt
    # Activate releases for subsequent statements, including nested uses.
.Lsb_activate:
    test rax, rax
    jz .Lsb_next
    mov rcx, qword ptr [rax + SEM_SYNC_NEXT]
    mov dword ptr [rax + SEM_SYNC_FREED], 1
    mov rdx, qword ptr [rsp]
    mov qword ptr [rax + SEM_SYNC_NEXT], rdx
    mov qword ptr [rsp], rax
    mov rax, rcx
    jmp .Lsb_activate
.Lsb_next:
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsb_loop

.Lsb_cleanup:
    # A cleanup also runs on early exits. Include those writes while checking
    # it, then propagate only continuing paths and the cleanup's own writes.
    push qword ptr [rip + s_narrow_invalid]
    push qword ptr [rip + s_defer_writes]
    or qword ptr [rip + s_narrow_invalid], r14
    mov qword ptr [rip + s_defer_writes], 0
    call sema_stmt
    mov rdx, qword ptr [rip + s_defer_writes]
    pop rcx
    or qword ptr [rip + s_defer_writes], rcx
    pop rcx
    or rdx, rcx
    mov qword ptr [rip + s_narrow_invalid], rdx
    xor r14d, r14d
    jmp .Lsb_activate

.Lsb_exit:
    # Undo this block's releases. Drop local constructors before their
    # slots can be reused, but retain releases through local aliases.
    pop rcx
    xor eax, eax
    test rcx, rcx
    jz .Lsb_restore_done
    mov r8, r13
    shl r8, VAR_SHIFT
    add r8, qword ptr [rip + g_vars]
.Lsb_restore:
    mov rdx, qword ptr [rcx + SEM_SYNC_NEXT]
    mov dword ptr [rcx + SEM_SYNC_FREED], 0
    cmp rcx, r8
    jae .Lsb_local
    mov qword ptr [rcx + SEM_SYNC_NEXT], rax
    mov rax, rcx
.Lsb_local:
    mov rcx, rdx
    test rcx, rcx
    jnz .Lsb_restore
.Lsb_restore_done:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsb_pop_scope
    dec qword ptr [rip + s_in_unsafe]
.Lsb_pop_scope:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz 1f
    dec qword ptr [rip + g_scope_depth]
1:  pop qword ptr [rip + s_narrow_cnt]
    mov qword ptr [rip + g_var_count], r13
.Lsb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_array_returns(rdi=stmt index) -> eax: definitely returns.
# A return in a loop alone is insufficient because the loop may not run.
sema_array_returns:
    push rbx
    mov rbx, rdi
.Lsar_next:
    xor eax, eax
    cmp rbx, -1
    je .Lsar_done
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rbx + NODE_OFF_KIND]
    cmp ecx, NODE_RETURN
    je .Lsar_yes
    cmp ecx, NODE_SWITCH
    je .Lsar_switch
    cmp ecx, NODE_EXPR_STMT
    je .Lsar_expr
    cmp ecx, NODE_TRY
    je .Lsar_try
    cmp ecx, NODE_BLOCK
    jne .Lsar_if
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_array_returns
    jmp .Lsar_test
.Lsar_if:
    cmp ecx, NODE_IF
    jne .Lsar_advance
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_array_returns
    test eax, eax
    jz .Lsar_advance
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_array_returns
.Lsar_test:
    test eax, eax
    jnz .Lsar_done
.Lsar_advance:
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lsar_next
.Lsar_expr:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    cmp rdi, -1
    je .Lsar_advance
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne .Lsar_advance
    cmp dword ptr [rdi + NODE_OFF_SYM], BUILTIN_PANIC
    je .Lsar_yes
    jmp .Lsar_advance
.Lsar_try:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_array_returns
    test eax, eax
    jz .Lsar_advance
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call sema_array_returns
    jmp .Lsar_test
.Lsar_switch:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    cmp rdi, -1
    je .Lsar_no_default
    call sema_array_returns
    test eax, eax
    jz .Lsar_advance
    jmp .Lsar_cases
.Lsar_no_default:
    # sema_switch already requires exhaustive enum and Result arms.
    mov eax, dword ptr [rbx + NODE_OFF_AUX]
    cmp eax, TY_RES_BASE
    jb .Lsar_advance
    cmp eax, TY_STRUCT_BASE
    jb .Lsar_cases
    cmp eax, TY_ENUM_BASE
    jb .Lsar_advance
    cmp eax, TY_FN_BASE
    jae .Lsar_advance
.Lsar_cases:
    mov rcx, qword ptr [rbx + NODE_OFF_B]
.Lsar_case:
    cmp rcx, -1
    je .Lsar_yes
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rcx + NODE_OFF_C]
    push rcx
    call sema_array_returns
    pop rcx
    test eax, eax
    jz .Lsar_advance
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp .Lsar_case
.Lsar_yes:
    mov eax, 1
.Lsar_done:
    pop rbx
    ret

# sema_stmt(rdi=stmt_node_idx) -> rax = definitely freed owners, as above
sema_stmt:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lss_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK
    je .Lss_block
    cmp eax, NODE_LET
    je .Lss_let
    cmp eax, NODE_ASSIGN
    je .Lss_assign
    cmp eax, NODE_RETURN
    je .Lss_return
    cmp eax, NODE_IF
    je .Lss_if
    cmp eax, NODE_WHILE
    je .Lss_while
    cmp eax, NODE_FOR
    je .Lss_for
    cmp eax, NODE_FOR_RANGE
    je .Lss_for_range
    cmp eax, NODE_BREAK
    je .Lss_brk_cnt
    cmp eax, NODE_CONTINUE
    je .Lss_brk_cnt
    cmp eax, NODE_INDEX_ASSIGN
    je .Lss_index_assign
    cmp eax, NODE_FIELD_ASSIGN
    je .Lss_field_assign
    cmp eax, NODE_FOR_EACH
    je .Lss_for_each
    cmp eax, NODE_SWITCH
    je .Lss_switch
    cmp eax, NODE_TRY
    je .Lss_try
    cmp eax, NODE_EXPR_STMT
    je .Lss_expr
    jmp .Lss_ret

.Lss_block:
    # Only a block statement list can own a cleanup (e.g. no for initializer).
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER
    jnz .Lss_bad_defer
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jz .Lss_block_check
    mov eax, dword ptr [rip + g_target]
    cmp eax, TARGET_X86_64; je .Lss_block_check
    cmp eax, TARGET_OBJ; je .Lss_block_check
    cmp eax, TARGET_FREEBSD_X64; je .Lss_block_check
    cmp eax, TARGET_MACOS_X64; je .Lss_block_check
    cmp eax, TARGET_WINDOWS_X64; je .Lss_block_check
    cmp eax, TARGET_LINUX_ARM64; je .Lss_block_check
    cmp eax, TARGET_FREEBSD_ARM64; je .Lss_block_check
    cmp eax, TARGET_MACOS_ARM64; je .Lss_block_check
    cmp eax, TARGET_WINDOWS_ARM64; je .Lss_block_check
.Lss_bad_defer:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_defer]
    lea rcx, [rip + .Le_defer_cause]
    lea r8, [rip + .Le_defer_help]
    call diag_report
    jmp .Lss_ret
.Lss_block_check:
    call sema_block
    jmp .Lss_freed

.Lss_let:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lss_let_plain
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lss_let_plain
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_array_lit
    mov r14d, eax
    cmp eax, -1
    jne .Lss_let_arr_ok
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lss_let_ty_err
.Lss_let_arr_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup

.Lss_let_plain:
    # Evaluate init expression first (pass closure hint if declared type is a function type)
    call sema_hint_push
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_hint_try_type
1:  call sema_expr_a
    call sema_hint_pop
    mov r13d, eax           # inferred init type
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lss_let_not_slice
    cmp ecx, TY_ARRAY_BASE
    jae .Lss_let_not_slice
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_slice_var_title]
    lea rcx, [rip + .Le_slice_var_cause]
    lea r8, [rip + .Le_slice_var_help]
    xor r9d, r9d
    call diag_report_fn
    mov r13d, TY_I64
.Lss_let_not_slice:

    # Determine declared vs inferred type
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r14d, TY_UNKNOWN
    jne .Lss_let_chk_ty
    cmp r13d, TY_NULL
    je .Lss_let_infer_err
    cmp r13d, TY_UNKNOWN
    je .Lss_let_infer_err
    mov r14d, r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup
.Lss_let_infer_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_infer_title]
    lea rcx, [rip + .Le_infer_cause]
    lea r8, [rip + .Le_infer_help]
    xor r9d, r9d
    call diag_report_fn
    mov r14d, TY_I64
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup

.Lss_let_chk_ty:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    call sema_coerce
    cmp eax, -1
    jne .Lss_let_dup
.Lss_let_ty_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_let_title]
    lea rcx, [rip + .Le_ty_let_cause]
    lea r8, [rip + .Le_ty_let_help]
    xor r9d, r9d
    call diag_report_fn

.Lss_let_dup:
    # Check duplicate variable in current scope
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lss_let_add
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_SCOPE]
    cmp rcx, qword ptr [rip + g_scope_depth]
    jne .Lss_let_add

    # Duplicate variable in same scope -> E0202
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_var_title]
    lea rcx, [rip + .Le_dup_var_cause]
    lea r8, [rip + .Le_dup_var_help]
    call diag_report_fn
    jmp .Lss_ret

.Lss_let_add:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov esi, r14d
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    call sema_sync_bind
    jmp .Lss_ret

.Lss_assign:
    # Check RHS first (array literals are checked against the variable's type later)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    je .Lss_as_lookup
    # Peek target var type so `f = (x) => x + 1;` gets closure parameter hints
    call sema_hint_push
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 1f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov edi, dword ptr [rax + VAR_OFF_TYPE]
    call sema_hint_try_type
1:  call sema_expr_a
    call sema_hint_pop
    mov r13d, eax           # rhs type
.Lss_as_lookup:

    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    jne .Lss_as_found

    # Undeclared variable -> E0301
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret

.Lss_as_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    SEM_LSP_USE r12, rbx, VAR_OFF_DEF_TOK
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rbx + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov ecx, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], ecx

    # Safety Check 1: unsafe let variable assigned outside unsafe { ... }
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lss_as_mut
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lss_as_mut
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    call diag_report_fn

.Lss_as_mut:
    # Safety Check 2: immutable by default
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_as_type
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    call sema_err_immut

.Lss_as_type:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    jne .Lss_as_coerce
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [rbx + VAR_OFF_TYPE]
    call sema_array_lit
    cmp eax, -1
    je .Lss_as_type_err
    # Lower `xs = [e0, e1, ...]` to `{ let tmp = [e0, e1, ...]; xs = tmp; }`
    # so elements reading `xs` see the old values before any element is overwritten (issue #522).
    mov r13d, dword ptr [rbx + VAR_OFF_TYPE]
    mov edi, r13d
    call sema_alloc_temp_var
    mov r14d, eax
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov rcx, rax                            # tmp ident idx
    push rcx
    mov edi, NODE_ASSIGN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop rcx
    mov r8d, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rdx + NODE_OFF_SYM], r8d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov rbx, rax                            # assign node idx
    mov edi, NODE_LET
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_NEXT], ebx
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_BLOCK
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lss_ret
.Lss_as_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [rbx + VAR_OFF_TYPE]
    call sema_coerce
    cmp eax, -1
    je .Lss_as_type_err
    # Reassigning an optional T? invalidates any active null-narrowing for that variable
    mov edi, dword ptr [rbx + VAR_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jz .Lss_ret
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    # Remember writes even after leaving a nested branch or loop.
    mov rcx, qword ptr [rip + s_narrow_cnt]
    lea rdx, [rip + s_narrow_id]
1:  test rcx, rcx
    jz 2f
    dec rcx
    cmp dword ptr [rdx + rcx * 4], edi
    jne 1b
    mov eax, NARROW_BITS - 1
    cmp ecx, eax
    cmovb eax, ecx
    bts qword ptr [rip + s_narrow_invalid], rax
    bts qword ptr [rip + s_defer_writes], rax
    jmp 1b
2:  jmp .Lss_ret
.Lss_as_type_err:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_as_title]
    lea rcx, [rip + .Le_ty_as_cause]
    lea r8, [rip + .Le_ty_as_help]
    call diag_report_fn
    jmp .Lss_ret

.Lss_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov r13d, dword ptr [rip + s_cur_ret_type]
    movzx ecx, r13b
    cmp ecx, TY_ARRAY_BASE
    jb .Lss_ret_normal
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lss_ret_normal
    cmp rdi, -1
    je .Lss_ret_ty_err
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    je .Lss_ret_array_lit
    call sema_expr
    cmp eax, r13d
    jne .Lss_ret_ty_err
    jmp .Lss_ret

.Lss_ret_array_lit:
    # Lower a literal to a typed, anonymous local followed by return.
    # This uses the same element checks and initialization as a binding.
    mov esi, r13d
    call sema_array_lit
    cmp eax, r13d
    jne .Lss_ret_ty_err
    mov edi, r13d
    call sema_alloc_temp_var
    mov r14d, eax

    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov rbx, rax
    mov edi, NODE_RETURN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rbx, rax
    mov edi, NODE_LET
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_NEXT], ebx
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], r13d
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_BLOCK
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lss_ret
.Lss_ret_normal:
    cmp rdi, -1
    je .Lss_ret_void
    call sema_hint_push
    mov rax, qword ptr [rip + s_cur_ret_type]
    mov edi, eax
    call sema_hint_try_type
1:  call sema_expr_a
    call sema_hint_pop
    mov r13d, eax
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_UNKNOWN
    jne 2f
    mov qword ptr [rip + s_cur_ret_type], r13
    jmp .Lss_ret
2:  cmp eax, TY_VOID
    je .Lss_ret_ty_err
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, eax
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_ret_ty_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_ret_title]
    lea rcx, [rip + .Le_ty_ret_cause]
    lea r8, [rip + .Le_ty_ret_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_ret_void:
    # A bare return constrains inferred block closures to void as well.
    cmp r13d, TY_VOID
    je .Lss_ret
    cmp r13d, TY_UNKNOWN
    jne .Lss_ret_ty_err
    mov qword ptr [rip + s_cur_ret_type], TY_VOID
    jmp .Lss_ret

.Lss_if:
    call sema_expr_a
    mov edi, eax
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
    mov r13, qword ptr [rip + s_narrow_cnt]
    mov r14, qword ptr [rip + s_narrow_invalid]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    mov qword ptr [rip + s_narrow_cnt], r13
    cmp qword ptr [r12 + NODE_OFF_C], -1
    je .Lss_if_guard

    # Check the else arm with the incoming facts. Assignments in an arm
    # that returns still affect defer, but cannot reach the next statement.
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block_exits
    test eax, eax
    pop rax
    mov rdx, qword ptr [rip + s_narrow_invalid]
    mov qword ptr [rip + s_narrow_invalid], r14
    cmovz r14, rdx
    push r14
    # Both arms may release the same owners and overwrite their NEXT links.
    # Save the first list on the stack while checking the independent else.
    mov r14, rsp
.Lss_if_save:
    test rax, rax
    jz .Lss_if_else
    sub rsp, 16
    mov qword ptr [rsp], rax
    mov rax, qword ptr [rax + SEM_SYNC_NEXT]
    jmp .Lss_if_save
.Lss_if_else:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_stmt
    mov qword ptr [rip + s_narrow_cnt], r13

    mov r13, qword ptr [r14]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rcx, rdi
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BLOCK
    jne .Lss_if_join
    push rax
    call sema_block_exits
    test eax, eax
    pop rax
    jnz .Lss_if_join_done
.Lss_if_join:
    or r13, qword ptr [rip + s_narrow_invalid]
.Lss_if_join_done:
    mov qword ptr [rip + s_narrow_invalid], r13
    cmp rsp, r14
    jne .Lss_if_owners
    pop rcx
    jmp .Lss_ret                   # no releases in the first arm
.Lss_if_owners:
    # Mark first-arm owners only after checking the else (possibly else if).
    # Intersect with the second list, then remove all temporary marks.
    mov rcx, rsp
.Lss_if_mark:
    cmp rcx, r14
    je .Lss_if_filter
    mov rdx, qword ptr [rcx]
    mov dword ptr [rdx + SEM_SYNC_FREED], 1
    add rcx, 16
    jmp .Lss_if_mark
.Lss_if_filter:
    mov rcx, rax
    xor eax, eax
.Lss_if_intersect:
    test rcx, rcx
    jz .Lss_if_unmark
    mov rdx, qword ptr [rcx + SEM_SYNC_NEXT]
    cmp dword ptr [rcx + SEM_SYNC_FREED], 0
    je .Lss_if_skip
    mov qword ptr [rcx + SEM_SYNC_NEXT], rax
    mov rax, rcx
.Lss_if_skip:
    mov rcx, rdx
    jmp .Lss_if_intersect
.Lss_if_unmark:
    cmp rsp, r14
    je .Lss_if_done
    mov rcx, qword ptr [rsp]
    add rsp, 16
    mov dword ptr [rcx + SEM_SYNC_FREED], 0
    jmp .Lss_if_unmark
.Lss_if_done:
    pop rcx
    jmp .Lss_freed
.Lss_if_guard:
    # Early-exit guard: `if (p == null || q == null) { return ...; }` narrows for rest of block
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block_exits
    test eax, eax
    jz .Lss_ret
    mov qword ptr [rip + s_narrow_invalid], r14
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    jmp .Lss_ret

# Only checks made before the loop can become stale when execution
# returns to its condition. A check made inside it runs again each time.
.macro SEM_LOOP_BEGIN
    mov r13, qword ptr [rip + s_narrow_cnt]
    mov r14, qword ptr [rip + s_loop_reads]
    mov rbx, qword ptr [rip + s_loop_again]
    mov qword ptr [rip + s_loop_reads], 0
    mov qword ptr [rip + s_loop_again], 0
.endm

.Lss_loop_body:
    push rdi
    push qword ptr [rip + s_defer_writes]
    mov qword ptr [rip + s_defer_writes], 0
    inc qword ptr [rip + s_loop_depth]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [rsp + 8]
    call sema_block_exits
    mov rdx, qword ptr [rip + s_loop_again]
    test eax, eax
    jnz 1f
    or rdx, qword ptr [rip + s_narrow_invalid]
1:  mov qword ptr [rip + s_loop_again], rbx
    mov rcx, qword ptr [rip + s_defer_writes]
    or qword ptr [rip + s_narrow_invalid], rcx
    pop rcx
    or qword ptr [rip + s_defer_writes], rcx
    pop rdi
    and rdx, qword ptr [rip + s_loop_reads]
    or qword ptr [rip + s_loop_reads], r14
    # The lowest conflicting bit must belong to an outer check.
    bsf rcx, rdx
    jz 2f
    cmp rcx, r13
    jae 2f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_loop_opt_title]
    lea rcx, [rip + .Le_loop_opt_cause]
    lea r8, [rip + .Le_loop_opt_help]
    xor r9d, r9d
    call diag_report_fn
2:  ret

.Lss_while:
    SEM_LOOP_BEGIN
    call sema_expr_a
    mov edi, eax
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call .Lss_loop_body
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lss_ret

.Lss_for:
    # Open private lexical scope for loop init variable
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lss_for_cond
    call sema_stmt
.Lss_for_cond:
    SEM_LOOP_BEGIN
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je .Lss_for_step
    call sema_expr
    mov edi, eax
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
.Lss_for_step:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_for_body
    call sema_stmt
.Lss_for_body:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call .Lss_loop_body

    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_for_range:
    # Evaluate start & end bounds in enclosing scope; the loop variable gets their common type
    call sema_expr_a
    mov r13d, eax
    call sema_expr_b
    mov ecx, eax
    mov edx, r13d
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call sema_unify
    mov r13d, eax
    cmp eax, -1
    je .Lss_fr_tyerr
    mov edi, eax
    call ty_is_int
    test eax, eax
    jnz .Lss_fr_scope
.Lss_fr_tyerr:
    mov r13d, TY_I64
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_range_title]
    lea rcx, [rip + .Le_ty_range_cause]
    lea r8, [rip + .Le_ty_range_help]
    xor r9d, r9d
    call diag_report_fn

.Lss_fr_scope:
    # Open private lexical scope for loop variable + hidden end_bound slot
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    # Allocate hidden stack slot AND unique var_id for end_bound (evaluated once)
    mov rax, qword ptr [rip + s_cur_stack_off]
    sub rax, 8
    mov qword ptr [rip + s_cur_stack_off], rax
    mov rcx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    add r9, rcx
    mov dword ptr [r8 + r9 * 4], r13d
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 0
    # Pack: low 32 bits of NODE_OFF_D = stack_off, high 32 bits = end_var_id
    mov eax, eax            # zero-extend 32-bit stack_off
    shl rcx, 32
    or rax, rcx
    mov qword ptr [r12 + NODE_OFF_D], rax

    # Register safe immutable-by-default loop variable
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov esi, r13d
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique loop var_id
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx

    SEM_LOOP_BEGIN
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call .Lss_loop_body

    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

# `xs[i] = v` / `xs[i] op= v`
.Lss_index_assign:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lss_ret
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    call sema_index_kind
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lss_ia_notidx
    cmp ecx, TY_ARRAY_BASE
    jae .Lss_ia_array
    cmp ecx, TY_MSLICE_BASE
    jae .Lss_ia_index
    cmp ecx, TY_STR
    je .Lss_ia_str_immut
    cmp ecx, TY_VEC_BASE + 1
    jb .Lss_ia_notidx
    cmp ecx, TY_MAP
    jb .Lss_ia_array                        # Vec<T>: mutable check + element index
    cmp ecx, TY_SLICE_BASE
    jb .Lss_ia_notidx                       # Map<K,V>/Set<T> are not []-indexable
    # read-only slice
.Lss_ia_str_immut:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_roslice_title]
    lea rcx, [rip + .Le_roslice_cause]
    lea r8, [rip + .Le_roslice_help]
    call diag_report_fn
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lss_ret
    jmp .Lss_ia_index
.Lss_ia_array:
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_ia_index
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    call sema_err_immut
    jmp .Lss_ia_index
.Lss_ia_notidx:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_noindex_title]
    lea rcx, [rip + .Le_noindex_cause]
    lea r8, [rip + .Le_noindex_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_ia_index:
    mov rdi, r12
    call sema_index_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_vec_elem
    test eax, eax
    jnz 10f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
10: mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov r13d, eax                           # element type
    call sema_expr_b
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_ia_coerce
    cmp r13d, TY_STR
    je .Lss_ia_str_compound
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jz .Lss_ia_type_err
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je .Lss_ia_coerce
    cmp ecx, TOK_MINUS; je .Lss_ia_coerce
    cmp ecx, TOK_STAR;  je .Lss_ia_coerce
    cmp ecx, TOK_SLASH; je .Lss_ia_coerce
    jmp .Lss_ia_type_err
1:  mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL
    je .Lss_ia_shift
    cmp ecx, TOK_SHR
    jne .Lss_ia_coerce
.Lss_ia_shift:
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lss_ia_type_err
    jmp .Lss_ret
.Lss_ia_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_ia_type_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_ia_str_compound:
    cmp ecx, TOK_PLUS
    jne .Lss_str_op_err
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    je .Lss_ia_type_err
    # Lower `xs[idx] += rhs` to `{ let $tmp = idx; xs[$tmp] = xs[$tmp] + rhs; }` (#608)
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r14d, eax
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov r13, rax
    mov edi, NODE_INDEX
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rdx + NODE_OFF_SYM], ecx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [rdx + NODE_OFF_AUX], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov rbx, rax
    mov edi, NODE_BINARY
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [rdx + NODE_OFF_B], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov dword ptr [rdx + NODE_OFF_AUX], TY_STR
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov rbx, rax
    mov edi, NODE_INDEX_ASSIGN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rdx + NODE_OFF_SYM], ecx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [rdx + NODE_OFF_AUX], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_ASSIGN
    mov rbx, rax
    mov edi, NODE_LET
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_NEXT], ebx
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_BLOCK
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lss_ret

# `for (let v of xs) { ... }`
.Lss_for_each:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lss_fe_bad
    call sema_expr_a
    mov r13d, eax
    call sema_index_kind
    cmp ecx, TY_VEC_BASE + 1
    jb .Lss_fe_bad
    cmp ecx, TY_MAP
    jb .Lss_fe_ok
    cmp ecx, TY_SLICE_BASE
    jb .Lss_fe_bad
    cmp ecx, TY_ARRAY_BASE + 16
    jb .Lss_fe_ok
.Lss_fe_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_foreach_title]
    lea rcx, [rip + .Le_foreach_cause]
    lea r8, [rip + .Le_foreach_help]
    xor r9d, r9d
    call diag_report_fn
    mov r13d, TY_ARRAY_BASE + TY_I64 + 0x10000
.Lss_fe_ok:
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Hidden index variable
    mov rcx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    shl rcx, 32
    mov qword ptr [r12 + NODE_OFF_D], rcx
    # Element variable (immutable unless `let mut`)
    mov edi, r13d
    call ty_vec_elem
    test eax, eax
    jnz 10f
    mov eax, r13d
    and eax, 15
10: mov esi, eax
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    SEM_LOOP_BEGIN
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call .Lss_loop_body
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_brk_cnt:
    cmp qword ptr [rip + s_loop_depth], 0
    jne .Lss_ret
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BREAK
    jne 1f
    cmp qword ptr [rip + s_switch_depth], 0
    jne .Lss_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_loop_code]
    lea rdx, [rip + .Le_loop_title]
    lea rcx, [rip + .Le_loop_cause]
    lea r8, [rip + .Le_loop_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret

.Lss_expr:
    call sema_expr_a

    # Only a standalone free definitely executes. Closing a channel
    # leaves its queued values readable.
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lss_ret
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL
    jne .Lss_ret
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    cmp edx, BUILTIN_SYNC_ATOMIC_FREE
    je .Lss_free
    cmp edx, BUILTIN_SYNC_MUTEX_FREE
    je .Lss_free
    cmp edx, BUILTIN_SYNC_CHAN_FREE
    jne .Lss_ret
.Lss_free:
    call sema_sync_arg
    test rax, rax
    jz .Lss_ret
    cmp dword ptr [rax + SEM_SYNC_FREED], 0
    jne .Lss_ret                  # already diagnosed, never link twice
    mov qword ptr [rax + SEM_SYNC_NEXT], 0
    jmp .Lss_freed

.Lss_switch:
    mov rdi, r12
    call sema_switch
    jmp .Lss_ret

.Lss_try:
    # try { ... } catch (e) { ... }
    push qword ptr [rip + s_try_depth]
    push qword ptr [rip + s_try_err_ty]
    inc qword ptr [rip + s_try_depth]
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    # A ? before a return can still reach catch.
    push qword ptr [rip + s_defer_writes]
    mov qword ptr [rip + s_defer_writes], 0
    call sema_block
    mov rcx, qword ptr [rip + s_defer_writes]
    or qword ptr [rip + s_narrow_invalid], rcx
    pop rcx
    or qword ptr [rip + s_defer_writes], rcx
    mov r13, qword ptr [rip + s_try_err_ty]
    pop qword ptr [rip + s_try_err_ty]
    pop qword ptr [rip + s_try_depth]
    cmp r13d, TY_UNKNOWN
    jne .Lss_try_catch
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_try_noq_title]
    lea rcx, [rip + .Le_try_noq_cause]
    lea r8, [rip + .Le_try_noq_help]
    xor r9d, r9d
    call diag_report_fn
    mov r13d, TY_I64
.Lss_try_catch:
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    # Register immutable catch error variable (skip if wildcard "_")
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov rax, rdi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_LEN], 1
    jne 1f
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rcx], 95                  # '_'
    jne 1f
    mov dword ptr [r12 + NODE_OFF_SYM], -1
    jmp 2f
1:  mov esi, r13d
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_field_assign:
    # Walk base chain (p.a.b) to verify root is a mutable variable
    mov rax, qword ptr [r12 + NODE_OFF_A]
.Lss_fa_root:
    cmp rax, -1
    je .Lss_fa_notmut
    mov rbx, rax
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FIELD
    jne .Lss_fa_chk_id
    mov rax, qword ptr [rbx + NODE_OFF_A]
    jmp .Lss_fa_root
.Lss_fa_chk_id:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IDENT
    je 10f
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INDEX
    jne .Lss_fa_notmut
10: mov rdi, rbx
    call sema_var_ref
    test rax, rax
    jz .Lss_fa_base
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_fa_base
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    call sema_err_immut
    jmp .Lss_fa_base
.Lss_fa_notmut:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    xor r9d, r9d
    call diag_report_fn
.Lss_fa_base:
    call sema_expr_a
    mov r13d, eax
    cmp r13d, TY_STRUCT_BASE
    jb .Lss_fa_nostruct
    cmp r13d, TY_ENUM_BASE
    jae .Lss_fa_nostruct
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    cmp eax, -1
    je .Lss_fa_unk
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_OFFSET]
    mov dword ptr [r12 + NODE_OFF_AUX], edx
    mov r13d, dword ptr [rax + SFIELD_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    call sema_expr_b
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_fa_coerce
    cmp r13d, TY_STR
    je .Lss_fa_str_compound
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jz .Lss_fa_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je .Lss_fa_coerce
    cmp ecx, TOK_MINUS; je .Lss_fa_coerce
    cmp ecx, TOK_STAR;  je .Lss_fa_coerce
    cmp ecx, TOK_SLASH; je .Lss_fa_coerce
    jmp .Lss_fa_tyerr
1:  mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL; je .Lss_fa_shift
    cmp ecx, TOK_SHR; jne .Lss_fa_coerce
.Lss_fa_shift:
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lss_fa_tyerr
    jmp .Lss_ret
.Lss_fa_str_compound:
    cmp ecx, TOK_PLUS
    jne .Lss_str_op_err
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    je .Lss_fa_tyerr
    # Hoist index expression if root is NODE_INDEX so side effects run once (#608)
    mov rax, qword ptr [r12 + NODE_OFF_A]
10: cmp rax, -1
    je .Lss_fa_str_plain
    mov rbx, rax
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FIELD
    jne 11f
    mov rax, qword ptr [rbx + NODE_OFF_A]
    jmp 10b
11: cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INDEX
    jne .Lss_fa_str_plain
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r14d, eax
    mov edi, NODE_IDENT
    mov esi, dword ptr [rbx + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov r13, qword ptr [rbx + NODE_OFF_A]
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov edi, NODE_FIELD
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov rbx, rax
    mov edi, NODE_BINARY
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [rdx + NODE_OFF_B], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov dword ptr [rdx + NODE_OFF_AUX], TY_STR
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov rbx, rax
    mov edi, NODE_FIELD_ASSIGN
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov qword ptr [rdx + NODE_OFF_B], rbx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [rdx + NODE_OFF_AUX], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_ASSIGN
    mov rbx, rax
    mov edi, NODE_LET
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [rdx + NODE_OFF_NEXT], ebx
    mov dword ptr [rdx + NODE_OFF_SYM], r14d
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_I64
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_BLOCK
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lss_ret
.Lss_fa_str_plain:
    # Lower `p.name += rhs` to `p.name = p.name + rhs` in-place (#608)
    mov edi, NODE_FIELD
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], rcx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov rbx, rax
    mov edi, NODE_BINARY
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], rbx
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [rdx + NODE_OFF_B], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS
    mov dword ptr [rdx + NODE_OFF_AUX], TY_STR
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_STR
    mov qword ptr [r12 + NODE_OFF_B], rax
    mov dword ptr [r12 + NODE_OFF_EXTRA], TOK_ASSIGN
    jmp .Lss_ret
.Lss_str_op_err:
    lea rdx, [rip + .Le_strop_gen_title]
    cmp ecx, TOK_MINUS
    jne 1f
    lea rdx, [rip + .Le_strop_sub_title]
    jmp 9f
1:  cmp ecx, TOK_STAR
    jne 2f
    lea rdx, [rip + .Le_strop_mul_title]
    jmp 9f
2:  cmp ecx, TOK_SLASH
    jne 3f
    lea rdx, [rip + .Le_strop_div_title]
    jmp 9f
3:  cmp ecx, TOK_PERCENT
    jne 4f
    lea rdx, [rip + .Le_strop_rem_title]
    jmp 9f
4:  cmp ecx, TOK_AMP
    jne 5f
    lea rdx, [rip + .Le_strop_and_title]
    jmp 9f
5:  cmp ecx, TOK_PIPE
    jne 6f
    lea rdx, [rip + .Le_strop_or_title]
    jmp 9f
6:  cmp ecx, TOK_CARET
    jne 7f
    lea rdx, [rip + .Le_strop_xor_title]
    jmp 9f
7:  cmp ecx, TOK_SHL
    jne 8f
    lea rdx, [rip + .Le_strop_shl_title]
    jmp 9f
8:  cmp ecx, TOK_SHR
    jne 9f
    lea rdx, [rip + .Le_strop_shr_title]
9:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rcx, [rip + .Le_strop_cause]
    lea r8, [rip + .Le_strop_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_fa_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lss_ret
.Lss_fa_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_as_title]
    lea rcx, [rip + .Le_ty_as_cause]
    lea r8, [rip + .Le_ty_as_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_fa_nostruct:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_struct_title]
    lea rcx, [rip + .Le_not_struct_cause]
    lea r8, [rip + .Le_not_struct_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lss_ret
.Lss_fa_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    call diag_report_fn

.Lss_ret:
    xor eax, eax                  # loops and other statements propagate no releases
.Lss_freed:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_switch(rdi=NODE_SWITCH ptr)
sema_switch:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24             # [rsp+0]=cur_case_idx, [rsp+8]=ev_ptr, [rsp+16]=nfields

    mov r12, rdi
    call sema_expr_a
    mov r13d, eax           # scrutinee type
    mov dword ptr [r12 + NODE_OFF_AUX], r13d

    # Scrutinee must be int, bool, enum, or Result<T, E>
    cmp r13d, TY_BOOL
    je .Lsw_scrut_ok
    cmp r13d, TY_RES_BASE
    jb 1f
    cmp r13d, TY_STRUCT_BASE
    jb .Lsw_scrut_ok
    cmp r13d, TY_ENUM_BASE
    jb 1f
    cmp r13d, TY_FN_BASE
    jb .Lsw_scrut_ok
1:  mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz .Lsw_scrut_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_scrut_title]
    lea rcx, [rip + .Le_sw_scrut_cause]
    lea r8, [rip + .Le_sw_scrut_help]
    xor r9d, r9d
    call diag_report_fn
    mov r13d, TY_I64
    mov dword ptr [r12 + NODE_OFF_AUX], r13d

.Lsw_scrut_ok:
    # Allocate hidden slot to hold evaluated scrutinee (scalar value or enum ptr)
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax

    xor r14d, r14d          # 64-bit bitmask of covered enum variants
    mov r15, qword ptr [r12 + NODE_OFF_B]   # first NODE_CASE

.Lsw_case_loop:
    cmp r15, -1
    je .Lsw_after_cases
    mov qword ptr [rsp + 0], r15
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]      # rbx = NODE_CASE ptr

    cmp r13d, TY_ENUM_BASE
    jb 10f
    cmp r13d, TY_FN_BASE
    jb .Lsw_enum_case
10: cmp r13d, TY_RES_BASE
    jb .Lsw_scalar_case
    cmp r13d, TY_STRUCT_BASE
    jae .Lsw_scalar_case

    # --- Result<T, E> switch case (`case ok(v):` / `case err(e):`) ---
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jz .Lsw_res_badpat
    cmp qword ptr [rbx + NODE_OFF_D], -1
    jne .Lsw_res_badpat
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    lea rdx, [rip + .Lbi_ok]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lsw_res_ok_arm
    lea rdx, [rip + .Lbi_err]
    call slice_eq_cstr
    test eax, eax
    jnz .Lsw_res_err_arm
.Lsw_res_badpat:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body
    jmp .Lsw_case_next
.Lsw_res_ok_arm:
    xor ecx, ecx                            # tag 0 = ok
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rax + RES_OFF_OK_TY]
    jmp .Lsw_res_bind
.Lsw_res_err_arm:
    mov ecx, 1                              # tag 1 = err
    mov eax, r13d
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rax + RES_OFF_ERR_TY]
.Lsw_res_bind:
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    bts r14, rcx                            # mark ok(0) or err(1) covered
    push rsi                                # payload type
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]
    mov r15, qword ptr [rbx + NODE_OFF_B]
    xor ecx, ecx
.Lsw_rb_loop:
    cmp r15, -1
    je .Lsw_rb_done
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    test ecx, ecx
    jnz .Lsw_rb_next
    mov esi, dword ptr [rsp + 8]            # payload type
    mov dword ptr [rax + NODE_OFF_TYPE], esi
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    mov rdx, rdi; shl rdx, TOK_SHIFT; add rdx, qword ptr [rip + g_toks]
    cmp dword ptr [rdx + TOK_OFF_LEN], 1
    jne .Lsw_rb_reg
    mov r8, qword ptr [rdx + TOK_OFF_PTR]
    cmp byte ptr [r8], 95                   # '_'
    jne .Lsw_rb_reg
    mov dword ptr [rax + NODE_OFF_SYM], -1
    jmp .Lsw_rb_next
.Lsw_rb_reg:
    push rax; push rcx
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop rcx; pop rax
    mov dword ptr [rax + NODE_OFF_SYM], edx
.Lsw_rb_next:
    inc ecx
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsw_rb_loop
.Lsw_rb_done:
    cmp ecx, 1
    je .Lsw_rb_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_sw_arity_title]
    lea rcx, [rip + .Le_sw_arity_cause]
    lea r8, [rip + .Le_sw_arity_help]
    xor r9d, r9d
    call diag_report_fn
.Lsw_rb_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    add rsp, 8                              # drop payload type
    jmp .Lsw_case_next

.Lsw_enum_case:
    # --- Enum switch case ---
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jnz .Lsw_enum_qual
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body
    jmp .Lsw_case_next

.Lsw_enum_qual:
    mov rax, qword ptr [rbx + NODE_OFF_D]
    cmp rax, -1
    je .Lsw_enum_var
    # Verify qualified enum name matches scrutinee enum (also allow exported
    # namespace-imported enum name matching scrutinee, #69)
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, dword ptr [rip + g_cur_mod]
    push rdi
    push rsi
    call enum_find_mod
    pop rsi
    pop rdi
    mov ecx, r13d
    sub ecx, TY_ENUM_BASE
    cmp eax, ecx
    je .Lsw_enum_var
    cmp eax, -1
    jne .Lsw_enum_bad
    mov rax, rcx
    shl rax, ENUM_SHIFT
    lea r8, [rip + g_enums]
    mov rdx, qword ptr [r8 + rax + ENUM_OFF_NAME_PTR]
    mov ecx, dword ptr [r8 + rax + ENUM_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz .Lsw_enum_var
.Lsw_enum_bad:
    mov edi, dword ptr [rbx + NODE_OFF_D]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_enum_title]
    lea rcx, [rip + .Le_sw_enum_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn

.Lsw_enum_var:
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_ENUM_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call enum_find_variant
    cmp eax, -1
    jne .Lsw_enum_found
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_var_title]
    lea rcx, [rip + .Le_sw_var_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body
    jmp .Lsw_case_next

.Lsw_enum_found:
    mov dword ptr [rbx + NODE_OFF_AUX], eax # ev_idx
    shl rax, EVAR_SHIFT
    lea rcx, [rip + g_evars]
    add rax, rcx
    mov qword ptr [rsp + 8], rax            # ev_ptr
    mov ecx, dword ptr [rax + EVAR_OFF_TAG]
    mov dword ptr [rbx + NODE_OFF_EXTRA], ecx
    mov edx, dword ptr [rax + EVAR_OFF_NFIELDS]
    mov qword ptr [rsp + 16], rdx           # nfields
    mov eax, ecx
    cmp eax, 64
    jae 1f
    bts r14, rax                            # mark variant covered (tags 0..63)
1:

    # Open scope for payload bindings
    push qword ptr [rip + g_var_count]
    inc qword ptr [rip + g_scope_depth]

    mov r15, qword ptr [rbx + NODE_OFF_B]   # binding list head
    xor ecx, ecx                            # binding index k
.Lsw_bind_loop:
    cmp r15, -1
    je .Lsw_bind_done
    push rcx
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]      # rax = binding NODE_IDENT ptr
    cmp rcx, qword ptr [rsp + 32]           # compare k vs nfields (2 pushes: g_var_count + rcx)
    jae .Lsw_bind_skip
    mov rdx, qword ptr [rsp + 24]           # ev_ptr
    movzx esi, byte ptr [rdx + EVAR_OFF_FTYPES + rcx]
    mov dword ptr [rax + NODE_OFF_TYPE], esi
    # Check wildcard "_"
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    mov rdx, rdi
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    cmp dword ptr [rdx + TOK_OFF_LEN], 1
    jne .Lsw_bind_reg
    mov r8, qword ptr [rdx + TOK_OFF_PTR]
    cmp byte ptr [r8], 95                   # '_'
    jne .Lsw_bind_reg
    mov dword ptr [rax + NODE_OFF_SYM], -1
    jmp .Lsw_bind_skip
.Lsw_bind_reg:
    push rax
    mov edx, FLAG_CONST
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov edx, dword ptr [rax + VAR_OFF_ID]
    pop rax
    mov dword ptr [rax + NODE_OFF_SYM], edx
.Lsw_bind_skip:
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    pop rcx
    inc rcx
    jmp .Lsw_bind_loop

.Lsw_bind_done:
    # Check k == nfields (after 1 push g_var_count, nfields is at [rsp+24])
    cmp rcx, qword ptr [rsp + 24]
    je .Lsw_bind_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_sw_arity_title]
    lea rcx, [rip + .Le_sw_arity_cause]
    lea r8, [rip + .Le_sw_arity_help]
    xor r9d, r9d
    call diag_report_fn

.Lsw_bind_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lsw_case_next

    # --- Scalar (int / bool) switch case ---
.Lsw_scalar_case:
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_CASE_ENUM
    jz .Lsw_sc_lit
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lsw_sc_body
.Lsw_sc_lit:
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_expr
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, r13d
    call sema_coerce
    cmp eax, -1
    jne .Lsw_sc_body
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_pat_title]
    lea rcx, [rip + .Le_sw_pat_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    call diag_report_fn
.Lsw_sc_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call .Lsw_arm_body

.Lsw_case_next:
    mov r15, qword ptr [rsp + 0]
    mov rax, r15
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsw_case_loop

.Lsw_after_cases:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lsw_chk_exhaust
    call .Lsw_arm_body
    jmp .Lsw_ret

# Helper: check switch arm block OR match arm expression (unifying match result type in r12->TYPE)
.Lsw_arm_body:
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    je 10f
    inc qword ptr [rip + s_switch_depth]
    call sema_block
    dec qword ptr [rip + s_switch_depth]
    ret
10: push rdi
    call sema_expr
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_UNKNOWN
    jne 1f
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    pop rdi
    ret
1:  pop rdi
    mov esi, ecx
    call sema_coerce
    cmp eax, -1
    jne 2f
    call sema_err_arg
2:  ret

.Lsw_chk_exhaust:
    cmp r13d, TY_ENUM_BASE
    jb 10f
    cmp r13d, TY_FN_BASE
    jb .Lsw_exh_enum
10: cmp r13d, TY_RES_BASE
    jb 11f
    cmp r13d, TY_STRUCT_BASE
    jae 11f
    mov rax, 3                              # Result<T, E> requires both ok(0) and err(1)
    jmp .Lsw_exh_cmp
11: cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne .Lsw_ret
    # Non-enum/non-Result match expression without wildcard `_ => ...` is non-exhaustive!
    jmp .Lsw_exh_err
.Lsw_exh_enum:
    mov eax, r13d
    sub eax, TY_ENUM_BASE
    shl rax, ENUM_SHIFT
    lea rcx, [rip + g_enums]
    mov ecx, dword ptr [rcx + rax + ENUM_OFF_VCOUNT]
    cmp ecx, 64
    ja .Lsw_exh_enum_big
    mov rax, -1
    cmp ecx, 64
    jae .Lsw_exh_cmp
    mov rax, 1
    shl rax, cl
    dec rax
.Lsw_exh_cmp:
    mov rdx, r14
    and rdx, rax
    cmp rdx, rax
    je .Lsw_ret
    jmp .Lsw_exh_err
.Lsw_exh_enum_big:
    # Exhaustiveness check for enums with >64 variants using stack byte-array
    lea r8d, [ecx + 15]
    and r8d, -16
    sub rsp, r8
    mov r9, rsp
    push rcx
    push r8
    push r9
    mov rdi, r9
    mov esi, ecx
    call mem_zero
    pop r9
    pop r8
    pop rcx
    mov rdx, qword ptr [r12 + NODE_OFF_B]
10: cmp rdx, -1
    je 11f
    mov rax, rdx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_EXTRA]
    cmp esi, ecx
    jae 101f
    mov byte ptr [r9 + rsi], 1
101:movsxd rdx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 10b
11: xor edx, edx
    mov eax, 1
12: cmp edx, ecx
    jae 13f
    cmp byte ptr [r9 + rdx], 0
    jne 121f
    xor eax, eax
    jmp 13f
121:inc edx
    jmp 12b
13: add rsp, r8
    test eax, eax
    jnz .Lsw_ret
.Lsw_exh_err:
    # Non-exhaustive enum/match -> E0404
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_exh_code]
    lea rdx, [rip + .Le_exh_title]
    lea rcx, [rip + .Le_exh_cause]
    lea r8, [rip + .Le_exh_help]
    xor r9d, r9d
    call diag_report_fn

.Lsw_ret:
    xor eax, eax
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    jne .Lsw_done_ret
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_UNKNOWN
    jne 1f
    mov eax, TY_VOID
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
1:  push rax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
2:  pop rax
.Lsw_done_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

SEC_RODATA
.Le_strop_gen_title: .asciz "compound operator is not supported on 'str'"
.Le_strop_sub_title: .asciz "operator '-=' is not supported on 'str'"
.Le_strop_mul_title: .asciz "operator '*=' is not supported on 'str'"
.Le_strop_div_title: .asciz "operator '/=' is not supported on 'str'"
.Le_strop_rem_title: .asciz "operator '%=' is not supported on 'str'"
.Le_strop_and_title: .asciz "operator '&=' is not supported on 'str'"
.Le_strop_or_title:  .asciz "operator '|=' is not supported on 'str'"
.Le_strop_xor_title: .asciz "operator '^=' is not supported on 'str'"
.Le_strop_shl_title: .asciz "operator '<<=' is not supported on 'str'"
.Le_strop_shr_title: .asciz "operator '>>=' is not supported on 'str'"
.Le_strop_cause:     .asciz "only '+=' is supported for compound assignment on 'str' values"
.Le_strop_help:      .asciz "use '+=' to concatenate strings, or '=' to assign a new string"
SEC_TEXT

