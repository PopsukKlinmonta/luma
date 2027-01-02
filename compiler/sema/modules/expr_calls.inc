# compiler/sema/modules/expr_calls.inc — Expression, call, method & builtin dispatch
# sema_expr(rdi=expr_node_idx) -> eax (type_id)
sema_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lse_i64

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT
    je .Lse_int
    cmp eax, NODE_FLOAT
    je .Lse_float
    cmp eax, NODE_CAST
    je .Lse_cast
    cmp eax, NODE_INDEX
    je .Lse_index
    cmp eax, NODE_LEN
    je .Lse_len
    cmp eax, NODE_ARRAY_LIT
    je .Lse_arrlit
    cmp eax, NODE_STR
    je .Lse_str
    cmp eax, NODE_BOOL
    je .Lse_bool
    cmp eax, NODE_IDENT
    je .Lse_ident
    cmp eax, NODE_UNARY
    je .Lse_unary
    cmp eax, NODE_BINARY
    je .Lse_binary
    cmp eax, NODE_CALL
    je .Lse_call
    cmp eax, NODE_ENUM_VAL
    je .Lse_enum_val
    cmp eax, NODE_STRUCT_LIT
    je .Lse_struct_lit
    cmp eax, NODE_FIELD
    je .Lse_field
    cmp eax, NODE_NULL
    je .Lse_null
    cmp eax, NODE_OPT_WRAP
    je .Lse_typed
    cmp eax, NODE_RES_OK
    je .Lse_typed
    cmp eax, NODE_RES_ERR
    je .Lse_typed
    cmp eax, NODE_COALESCE
    je .Lse_coalesce
    cmp eax, NODE_TRY_OP
    je .Lse_try_op
    cmp eax, NODE_METHOD
    je .Lse_method
    cmp eax, NODE_CLOSURE
    je .Lse_closure
    cmp eax, NODE_CALL_IND
    je .Lse_call_ind
    cmp eax, NODE_CAP_LOAD
    je .Lse_cap_load
    cmp eax, NODE_MATCH
    je .Lse_match
    cmp eax, NODE_AWAIT
    je .Lse_await
    cmp eax, NODE_SLICE_EXPR
    je .Lse_slice_expr
    jmp .Lse_i64

.Lse_match:
    mov rdi, r12
    call sema_switch
    jmp .Lse_ret

.Lse_await:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13
    call sema_expr
.Lse_await_typed:
    # For arrays, the upper 16 bits (including bit 29) hold the length.
    cmp al, TY_ARRAY_BASE
    jb .Lse_await_future
    cmp al, TY_ARRAY_BASE + 16
    jb 1f
.Lse_await_future:
    test eax, TY_FUTURE_FLAG
    jz 1f
    and eax, ~TY_FUTURE_FLAG
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    # Zero-cost immediate-await fusion: `await asyncFn(...)` calls asyncFn directly without spawning a thread!
    mov r14, r13
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL
    jne .Lse_ret
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_BASE
    jae .Lse_ret
    mov dword ptr [r12 + NODE_OFF_EXTRA], 1
    or dword ptr [r14 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    # If async fn returns aggregate sret, allocate sret temp slot on inner NODE_CALL
    mov ecx, dword ptr [r14 + NODE_OFF_SYM]
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lse_ret
    push rax
    mov edi, eax
    call sema_alloc_temp_var
    mov qword ptr [r14 + NODE_OFF_D], rax
    pop rax
    jmp .Lse_ret
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov dword ptr [r12 + NODE_OFF_EXTRA], 1
    jmp .Lse_ret

.Lse_null:  mov eax, dword ptr [r12 + NODE_OFF_TYPE]; jmp .Lse_ret
.Lse_typed: mov eax, dword ptr [r12 + NODE_OFF_TYPE]; jmp .Lse_ret

.Lse_i64:  mov eax, TY_I64;  jmp .Lse_ret

# Literals start as i64 (or u64 when >= 2^63) and adapt to context via sema_coerce;
# typed constants such as i32.MAX keep their preset type.
.Lse_int:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lse_int_typed
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT_NEGBIG
    jz .Lse_int_nb
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_lit_code]
    lea rdx, [rip + .Le_lit_title]
    lea rcx, [rip + .Le_lit_cause]
    lea r8, [rip + .Le_lit_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_int_nb:
    mov eax, TY_I64
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jz .Lse_int_set
    mov eax, TY_U64
.Lse_int_set:
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret
.Lse_int_typed:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

.Lse_float:
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    jmp .Lse_ret

# eax = full type, ecx = low-byte kind for indexing, slicing and iteration.
# A future is not a collection. Fixed arrays use bit 29 for their length.
sema_index_kind:
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE
    jae 1f
    test eax, TY_FUTURE_FLAG
    jz 1f
    mov ecx, TY_VOID
1:  ret

# `xs[i]` or `expr[i]` (array, slice, Vec, or str byte index -> u8)
.Lse_index:
    cmp qword ptr [r12 + NODE_OFF_B], 0
    jne .Lse_index_expr_base
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lse_i64
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    cmp eax, TY_STR
    je .Lse_index_str
    call sema_index_kind
    cmp ecx, TY_VEC_BASE + 1
    jb .Lse_noindex
    cmp ecx, TY_MAP
    jb 10f
    cmp ecx, TY_SLICE_BASE
    jb .Lse_noindex
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
10: mov rdi, r12
    call sema_index_expr
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_vec_elem
    test eax, eax
    jnz 11f
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
11: mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret

# Postfix indexing on an arbitrary expression: `words[0][1]`, `p.name[1]`, `word()[1]`.
# Desugar in-place into NODE_MATCH(A=base_expr, B=-1, C=NODE_INDEX(SYM=tmp, A=idx), SYM=tmp)
# so every 64-bit backend evaluates base once into tmp and bounds-checks tmp[idx].
.Lse_index_expr_base:
    mov r14, qword ptr [r12 + NODE_OFF_B]
    dec r14                                 # base_expr node idx
    mov rdi, r14
    call sema_expr
    mov r13d, eax                           # base_ty
    cmp r13d, TY_STR
    je .Lse_ieb_str
    call sema_index_kind
    cmp ecx, TY_VEC_BASE + 1
    jb .Lse_ieb_chk_slice
    cmp ecx, TY_MAP
    jb .Lse_ieb_vec
.Lse_ieb_chk_slice:
    cmp ecx, TY_SLICE_BASE
    jb .Lse_noindex
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
    # Slices/fixed arrays are multi-word or address-taken: give one clear error
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_idx_expr_title]
    lea rcx, [rip + .Le_idx_expr_cause]
    lea r8, [rip + .Le_idx_expr_help]
    jmp .Lse_noindex_report
.Lse_ieb_str:
    mov rax, qword ptr [rip + s_cur_fnsym]
    test rax, rax
    jz 1f
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
1:  mov r15d, TY_U8                         # elem_ty
    jmp .Lse_ieb_finish
.Lse_ieb_vec:
    mov edi, r13d
    call ty_vec_elem
    mov r15d, eax                           # elem_ty
.Lse_ieb_finish:
    mov rdi, r12
    call sema_index_expr                    # checks NODE_OFF_A (index expr)
    mov edi, r13d
    call sema_alloc_temp_var
    mov ebx, eax                            # tmp_var_id
    # Allocate inner NODE_INDEX(SYM=tmp_var_id, A=idx_expr, AUX=base_ty, TYPE=elem_ty)
    mov r8, qword ptr [r12 + NODE_OFF_A]    # idx_expr
    push r8
    mov edi, NODE_INDEX
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop r8
    mov qword ptr [rdx + NODE_OFF_A], r8
    mov qword ptr [rdx + NODE_OFF_B], 0
    mov dword ptr [rdx + NODE_OFF_SYM], ebx
    mov dword ptr [rdx + NODE_OFF_AUX], r13d
    mov dword ptr [rdx + NODE_OFF_TYPE], r15d
    push rax                                # inner_idx node idx
    # If elem_ty is an aggregate, allocate result temp slot for NODE_MATCH.D
    xor ecx, ecx
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jz 2f
    mov edi, r15d
    call sema_alloc_temp_var
    mov ecx, eax
2:  pop rax                                 # inner_idx node idx
    # Rewrite r12 in-place into NODE_MATCH
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_MATCH
    mov qword ptr [r12 + NODE_OFF_A], r14   # base_expr
    mov qword ptr [r12 + NODE_OFF_B], -1    # 0 cases -> go straight to default arm C
    mov qword ptr [r12 + NODE_OFF_C], rax   # inner NODE_INDEX
    mov qword ptr [r12 + NODE_OFF_D], rcx   # res temp slot (if agg)
    mov dword ptr [r12 + NODE_OFF_SYM], ebx # tmp_var_id
    mov dword ptr [r12 + NODE_OFF_AUX], r13d# base_ty
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret
.Lse_index_str:
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    mov rdi, r12
    call sema_index_expr
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U8
    mov eax, TY_U8
    jmp .Lse_ret
.Lse_noindex:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_noindex_title]
    lea rcx, [rip + .Le_noindex_cause]
    lea r8, [rip + .Le_noindex_help]
.Lse_noindex_report:
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

# `xs[start..end]` zero-copy subslice (#68): A=base_node, B=start, C=end
.Lse_slice_expr:
    call sema_expr_a
    mov r13d, eax                           # base_ty
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    call sema_index_kind
    cmp ecx, TY_VEC_BASE + 1
    jb .Lse_noindex
    cmp ecx, TY_MAP
    jb .Lse_sl_vec
    cmp ecx, TY_SLICE_BASE
    jb .Lse_noindex
    cmp ecx, TY_MSLICE_BASE
    jb .Lse_sl_ro
    cmp ecx, TY_ARRAY_BASE
    jb .Lse_sl_mut
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
    jmp .Lse_sl_chk_var_mut
.Lse_sl_vec:
    cmp ecx, TY_VEC_AGG
    je .Lse_noindex
.Lse_sl_chk_var_mut:
    mov r14d, r13d
    and r14d, 15                            # elem_ty
    mov rdx, qword ptr [r12 + NODE_OFF_A]
    cmp rdx, -1
    je .Lse_sl_ro_elem
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
.Lse_sl_mut_walk:
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_FIELD
    jne 1f
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    jmp .Lse_sl_mut_walk
1:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_sl_ro_elem
    mov eax, dword ptr [rdx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lse_sl_ro_elem
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jz .Lse_sl_ro_elem
    add r14d, TY_MSLICE_BASE
    jmp .Lse_sl_bounds
.Lse_sl_ro:
    mov r14d, r13d
    and r14d, 15
.Lse_sl_ro_elem:
    add r14d, TY_SLICE_BASE
    jmp .Lse_sl_bounds
.Lse_sl_mut:
    mov r14d, r13d
    and r14d, 15
    add r14d, TY_MSLICE_BASE
.Lse_sl_bounds:
    call sema_expr_b
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_want_i64
    cmp eax, -1
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_idx_type_title]
    lea rcx, [rip + .Le_idx_type_cause]
    lea r8, [rip + .Le_idx_type_help]
    xor r9d, r9d
    call diag_report_fn
1:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_expr
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_want_i64
    cmp eax, -1
    jne 2f
    mov rax, qword ptr [r12 + NODE_OFF_C]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_idx_type_title]
    lea rcx, [rip + .Le_idx_type_cause]
    lea r8, [rip + .Le_idx_type_help]
    xor r9d, r9d
    call diag_report_fn
2:  mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov eax, r14d
    jmp .Lse_ret

# `xs.len()` -> i64 (array, slice, str, collection, struct method, or namespace fn)
.Lse_len:
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call find_var
    pop rsi
    pop rdi
    cmp rax, -1
    jne .Lse_len_have_var
    # Not a local variable: check if it is a namespace import `lib.len()`
    call sema_find_ns_import
    test rax, rax
    js .Lse_len_var_ref
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    lea ecx, [eax + 1]
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], rcx   # ns_tok + 1
    add eax, 2
    mov dword ptr [r12 + NODE_OFF_TOK], eax # ident '.' len
    mov qword ptr [r12 + NODE_OFF_A], -1
    mov qword ptr [r12 + NODE_OFF_C], 0
    mov dword ptr [r12 + NODE_OFF_EXTRA], 0
    jmp .Lse_call
.Lse_len_have_var:
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_TYPE]
    cmp ecx, TY_STRUCT_BASE
    jb .Lse_len_var_ref
    cmp ecx, TY_ENUM_BASE
    jae .Lse_len_var_ref
    # User struct variable with a `.len()` method -> rewrite to NODE_METHOD
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    add dword ptr [r12 + NODE_OFF_TOK], 2   # ident '.' len
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], -1
    mov dword ptr [r12 + NODE_OFF_EXTRA], 0
    jmp .Lse_method
.Lse_len_var_ref:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lse_i64
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    cmp eax, TY_OPT_BASE + TY_STR
    jne .Lse_len_plain
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    call sema_narrow_lookup
    cmp eax, TY_STR
    jne .Lse_len_optional
    # The compact NODE_LEN reads a variable directly. A narrowed str?
    # must first load the payload, just like any other string method.
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    add dword ptr [r12 + NODE_OFF_TOK], 2      # ident '.' len
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], -1
    jmp .Lse_method
.Lse_len_optional:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_optlen_title]
    lea rcx, [rip + .Le_optlen_cause]
    lea r8, [rip + .Le_optlen_help]
    jmp .Lse_noindex_report
.Lse_len_plain:
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    cmp eax, TY_STR
    jne 1f
    call sema_cache_loop_len
    jmp .Lse_len_ok
1:
    movzx ecx, al
    cmp ecx, TY_SB
    jb .Lse_noindex
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lse_noindex
.Lse_len_ok:
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_arrlit:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrlit_title]
    lea rcx, [rip + .Le_arrlit_cause]
    lea r8, [rip + .Le_arrlit_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_i64

.Lse_cast:
    call sema_expr_a
    mov r13d, eax
    mov dword ptr [r12 + NODE_OFF_AUX], r13d    # record source type for float/int codegen
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r14d
    call ty_is_float
    test eax, eax
    jz .Lse_cast_err
1:  cmp r13d, TY_BOOL
    je .Lse_cast_ok
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jnz .Lse_cast_ok
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jnz .Lse_cast_ok
.Lse_cast_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_cast_title]
    lea rcx, [rip + .Le_cast_cause]
    lea r8, [rip + .Le_cast_help]
    xor r9d, r9d
    call diag_report_fn
    mov r14d, TY_I64
.Lse_cast_ok:
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    mov eax, r14d
    jmp .Lse_ret
.Lse_str:  mov eax, TY_STR;  jmp .Lse_ret
.Lse_bool: mov eax, TY_BOOL; jmp .Lse_ret

.Lse_ident:
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call find_var
    pop rsi
    pop rdi
    cmp rax, -1
    jne .Lse_id_found

    # First-class named function value: `const f = double; apply(5, double);`
    call sema_find_fn
    cmp rax, -1
    je .Lse_id_undef
    cmp rax, BUILTIN_BASE
    jae .Lse_id_undef
.Lse_ident_fn_val:
    mov r13, rax                            # fn_idx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r14, rax                            # FnSym ptr
    SEM_LSP_USE r12, r14, FN_OFF_DEF_TOK
    test dword ptr [r14 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_UNSAFE | FLAG_FN_SLICE_PARAMS | 0xFF000000
    jnz .Lse_id_undef
    cmp dword ptr [r14 + FN_OFF_NPARAMS], 4
    ja .Lse_id_undef
    # Collect full 32-bit param types from orig fn's NODE_PARAM list
    sub rsp, 16
    mov eax, dword ptr [r14 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    xor edx, edx
11: cmp rcx, -1; je 12f
    cmp edx, 4; jae 12f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TYPE]
    mov dword ptr [rsp + rdx * 4], eax
    inc edx
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 11b
12: mov edi, dword ptr [r14 + FN_OFF_NPARAMS]
    mov esi, dword ptr [r14 + FN_OFF_RET_TYPE]
    mov rdx, rsp
    call fntype_intern
    add rsp, 16
    cmp eax, -1
    je .Lse_id_undef
    mov r15d, eax                           # fn_ty (TY_FN_BASE + fid)
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_make_fn_thunk
    cmp eax, -1
    je .Lse_id_undef
    mov r13d, eax                           # thunk_fn_idx
    mov edi, r15d
    call sema_alloc_temp_var
    # Rewrite NODE_IDENT in-place to non-capturing NODE_CLOSURE
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CLOSURE
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov dword ptr [r12 + NODE_OFF_SYM], r13d
    mov dword ptr [r12 + NODE_OFF_AUX], 0
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, r15d
    jmp .Lse_ret

.Lse_id_undef:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_id_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    SEM_LSP_USE r12, rbx, VAR_OFF_DEF_TOK
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rbx + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    # Arguments are evaluated left to right before parameter checks. Record
    # the current count in case this identifier becomes a slice argument.
    cmp al, TY_VEC_BASE; jbe .Lse_id_narrow
    cmp al, TY_MAP; jae .Lse_id_narrow
    mov ecx, dword ptr [rbx + VAR_OFF_VEC_BORROWS]
    mov dword ptr [r12 + NODE_OFF_D], ecx
.Lse_id_narrow:
    # Check active TypeScript-style null narrowing (e.g. inside `if (p != null)`)
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    call sema_narrow_lookup
    test eax, eax
    jz 1f
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_OPT_UNWRAP
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp 2f
1:  mov eax, dword ptr [rbx + VAR_OFF_TYPE]
2:

    # Safety Check: reading `unsafe let` variable outside `unsafe { ... }`!
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lse_ret
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_ret
    push rax
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    call diag_report_fn
    pop rax
    jmp .Lse_ret

.Lse_unary:
    call sema_expr_a
    mov r13d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_BANG
    je .Lse_un_bool
    cmp ecx, TOK_MINUS
    jne 1f
    mov edi, r13d
    call ty_is_float
    test eax, eax
    jnz .Lse_un_typed
1:  mov edi, r13d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS
    jne .Lse_un_typed
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + r13], 0
    je .Lse_un_typed
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_neg_title]
    lea rcx, [rip + .Le_neg_cause]
    lea r8, [rip + .Le_neg_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_un_typed:
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov eax, r13d
    jmp .Lse_ret
.Lse_un_bool:
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_binary:
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_AND
    je .Lse_bin_logic
    cmp ecx, TOK_OR
    je .Lse_bin_logic
    call sema_expr_a
    mov r13d, eax           # lhs type
    call sema_expr_b
    mov r14d, eax           # rhs type

    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_SHL
    je .Lse_bin_shift
    cmp ecx, TOK_SHR
    je .Lse_bin_shift

    # Optional null check: `opt == null`, `opt != null`, `null == opt`, `null != opt`
    cmp ecx, TOK_EQ
    je .Lse_chk_null_cmp
    cmp ecx, TOK_NEQ
    jne .Lse_bin_unify
.Lse_chk_null_cmp:
    cmp r13d, TY_NULL
    je .Lse_nc_a_null
    cmp r14d, TY_NULL
    jne .Lse_bin_unify
    mov edi, r13d; call ty_opt_inner
    test eax, eax; jz .Lse_bin_unify
    mov dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    jmp .Lse_bin_bool
.Lse_nc_a_null:
    mov edi, r14d; call ty_opt_inner
    test eax, eax; jz .Lse_bin_unify
    mov dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    jmp .Lse_bin_bool

.Lse_bin_unify:
    # Both operands must share a type: literals adapt, smaller types widen losslessly
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    mov edx, r13d
    mov ecx, r14d
    call sema_unify
    mov r15d, eax
    cmp eax, -1
    jne .Lse_bin_typed
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_mix_title]
    lea rcx, [rip + .Le_ty_mix_cause]
    lea r8, [rip + .Le_ty_mix_help]
    xor r9d, r9d
    call diag_report_fn
    mov r15d, r13d
.Lse_bin_typed:
    mov dword ptr [r12 + NODE_OFF_AUX], r15d     # operand type (drives signed/unsigned codegen)
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jb .Lse_bin_arith
    cmp ecx, TOK_GE
    ja .Lse_bin_arith
    # Comparison
    cmp r15d, TY_STR
    jne .Lse_bin_cmp_notstr
    cmp ecx, TOK_EQ
    je .Lse_bin_bool
    cmp ecx, TOK_NEQ
    je .Lse_bin_bool
    jmp .Lse_bin_strerr
.Lse_bin_cmp_notstr:
    cmp r15d, TY_BOOL
    jne .Lse_bin_cmp_int
    cmp ecx, TOK_EQ
    je .Lse_bin_bool
    cmp ecx, TOK_NEQ
    je .Lse_bin_bool
    jmp .Lse_bin_tyerr
.Lse_bin_cmp_int:
    mov edi, r15d
    call ty_is_int
    test eax, eax
    jnz .Lse_bin_bool
    mov edi, r15d
    call ty_is_float
    test eax, eax
    jnz .Lse_bin_bool
    # Unit enums support == and != (compared as i64 tags)
    cmp r15d, TY_ENUM_BASE
    jb .Lse_bin_tyerr
    cmp r15d, TY_FN_BASE
    jae .Lse_bin_tyerr
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz .Lse_bin_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    je 1f
    cmp ecx, TOK_NEQ
    jne .Lse_bin_tyerr
1:  mov dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jmp .Lse_bin_bool
.Lse_bin_arith:
    cmp r15d, TY_STR
    jne 2f
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_PLUS
    je 1f
    jmp .Lse_bin_tyerr
2:  mov edi, r15d
    call ty_is_int
    test eax, eax
    jnz 1f
    mov edi, r15d
    call ty_is_float
    test eax, eax
    jz .Lse_bin_tyerr
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je 1f
    cmp ecx, TOK_MINUS; je 1f
    cmp ecx, TOK_STAR;  je 1f
    cmp ecx, TOK_SLASH; je 1f
    jmp .Lse_bin_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret

.Lse_bin_shift:
    mov edi, r13d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    mov edi, r14d
    call ty_is_int
    test eax, eax
    jz .Lse_bin_tyerr
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov eax, r13d
    jmp .Lse_ret

.Lse_bin_logic:
    call sema_expr_a
    mov r13d, eax
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    # In `a && b && c` the checks found in `a` are still on the stack, just above its end.
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp rax, qword ptr [rip + s_narrow_node]
    jne 3f
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    jne 3f
    mov rcx, qword ptr [rip + s_narrow_top]
    mov qword ptr [rip + s_narrow_cnt], rcx
    mov rdi, qword ptr [rax + NODE_OFF_B]
3:  cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_AND
    jne 2f
    call sema_narrow_from_true_cond
    jmp 1f
2:  call sema_narrow_from_false_cond
1:  push qword ptr [rip + s_narrow_cnt]
    push 0                                  # keep the stack aligned
    call sema_expr_b
    mov r14d, eax
    mov qword ptr [rip + s_narrow_node], r12
    mov rax, qword ptr [rsp + 8]
    mov qword ptr [rip + s_narrow_top], rax
    add rsp, 16
    pop qword ptr [rip + s_narrow_cnt]
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
    mov edi, r14d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call sema_check_bool_cond
    jmp .Lse_bin_bool

# sema_check_bool_cond(edi=type, esi=tok_idx): report E0401 unless type is TY_BOOL or TY_UNKNOWN
sema_check_bool_cond:
    cmp edi, TY_BOOL
    je 1f
    cmp edi, TY_UNKNOWN
    je 1f
    mov edi, esi
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_cond_title]
    lea rcx, [rip + .Le_ty_cond_cause]
    lea r8, [rip + .Le_ty_cond_help]
    xor r9d, r9d
    jmp diag_report_fn
1:  ret
.Lse_bin_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_op_title]
    lea rcx, [rip + .Le_ty_op_cause]
    lea r8, [rip + .Le_ty_op_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_bin_cmp:
    # Comparisons and logical ops on str would compare addresses; reject until supported
    cmp r13d, TY_STR
    je .Lse_bin_strerr
    cmp r14d, TY_STR
    jne .Lse_bin_bool
.Lse_bin_strerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_strcmp_title]
    lea rcx, [rip + .Le_ty_strcmp_cause]
    lea r8, [rip + .Le_ty_strcmp_help]
    xor r9d, r9d
    call diag_report_fn
.Lse_bin_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

# --- Function Call Resolution & Safety Gate ---
.Lse_call:
    # Intercept `fnPtr(funcName)` and `sync.spawn(workerFn, arg)` before evaluating arg 0 as variable
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_c_args_start
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FLOAT_FROM_BITS
    je .Lse_c_args_start
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp qword ptr [r12 + NODE_OFF_B], 0
    jne .Lse_c_chk_ns_spawn
    push rdi; push rsi
    lea rdx, [rip + .Lbi_fn_ptr]
    call slice_eq_cstr
    pop rsi; pop rdi
    test eax, eax
    jnz .Lse_bi_fn_ptr
    # Named import `import { spawn } from "sync"; spawn(worker, arg)`
    call sema_find_fn
    cmp rax, BUILTIN_SYNC_SPAWN
    je .Lse_bi_sync_spawn_pre
    jmp .Lse_c_pre_args
.Lse_c_chk_ns_spawn:
    # Qualified `sync.spawn(worker, arg)`
    lea rdx, [rip + .Lbi_sync_sp]
    call slice_eq_cstr
    test eax, eax
    jz .Lse_c_pre_args
    mov rax, qword ptr [r12 + NODE_OFF_B]
    dec rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_ns_import
    test rax, rax
    js .Lse_c_pre_args
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    cmp dword ptr [rcx + rax + IMP_OFF_TARGET], MOD_BUILTIN_SYNC
    jne .Lse_c_pre_args
.Lse_bi_sync_spawn_pre:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SYNC_SPAWN
    jmp .Lse_bi_sync_spawn

.Lse_c_pre_args:
    # 1. If `ident.method(args)` and `ident` is a local variable (not ns/struct),
    #    convert to NODE_METHOD BEFORE evaluating args so combinators/methods can hint closures!
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jz .Lse_c_chk_varcall
    dec rax
    mov rbx, rax                            # ns_tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call sema_find_ns_import
    pop rsi; pop rdi
    test rax, rax
    jns .Lse_c_args_start
    push rdi; push rsi
    call find_var
    pop rsi; pop rdi
    cmp rax, -1
    jne .Lse_c_var_method
    push rdi; push rsi
    mov edx, dword ptr [rip + g_cur_mod]
    call struct_find_mod
    pop rsi; pop rdi
    cmp eax, -1
    jne .Lse_c_args_start
    jmp .Lse_c_args_start
.Lse_c_var_method:
    mov r8, qword ptr [r12 + NODE_OFF_A]    # unevaluated arg list
    push r8
    mov edi, NODE_IDENT
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], r8
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_method

.Lse_c_chk_varcall:
    # 2. If plain `f(args)` and `f` is a local variable of closure type -> NODE_CALL_IND!
    cmp qword ptr [r12 + NODE_OFF_C], 0
    jne .Lse_c_args_start
    cmp dword ptr [r12 + NODE_OFF_SYM], -1
    jne .Lse_c_args_start
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi; push rsi
    call find_var
    pop rsi; pop rdi
    cmp rax, -1
    je .Lse_c_peek_fn
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_TYPE]
    push rdi; push rsi; push rcx
    mov edi, dword ptr [rax + VAR_OFF_ID]
    call sema_narrow_lookup
    pop rcx; pop rsi; pop rdi
    test eax, eax
    jz 1f
    mov ecx, eax
1:  cmp ecx, TY_FN_BASE
    jb .Lse_c_peek_fn
    cmp ecx, TY_NULL
    jae .Lse_c_peek_fn
    mov r8, qword ptr [r12 + NODE_OFF_A]
    push r8
    mov edi, NODE_IDENT
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL_IND
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov qword ptr [r12 + NODE_OFF_B], r8
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_call_ind

.Lse_c_peek_fn:
    # 3. Peek user FnSym so closure arguments get parameter-type hints!
    call sema_find_fn
    xor r15d, r15d
    cmp rax, -1
    je .Lse_c_args_with_hint
    cmp rax, BUILTIN_BASE
    jae .Lse_c_args_with_hint
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r15, rax
    jmp .Lse_c_args_with_hint

.Lse_c_args_start:
    xor r15d, r15d
.Lse_c_args_with_hint:
    # Type-check all argument expressions (r15 = optional FnSym for closure hints)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                          # arg index k
.Lse_c_args:
    cmp r13, -1
    je .Lse_c_lookup
    call sema_hint_push
    test r15, r15
    jz 1f
    cmp r14d, dword ptr [r15 + FN_OFF_NPARAMS]
    jae 1f
    cmp r14d, 8
    jae 1f
    movzx edi, byte ptr [r15 + FN_OFF_PTYPES + r14]
    cmp edi, TY_FN_BASE
    jb 1f
    cmp edi, TY_NULL
    jae 1f
    call sema_hint_from_fnty
1:  mov rdi, r13
    call sema_expr
    call sema_hint_pop
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp .Lse_c_args

.Lse_c_lookup:
    # Type-qualified `T.parse(s)`, `f64/f32.fromBits(bits)`, `Vec<T>.new()`, `StringBuilder.new()` pre-tagged by parser
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_bi_int_parse
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FLOAT_FROM_BITS
    je .Lse_bi_float_from_bits
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_NEW
    je .Lse_bi_vec_new
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_ZEROED
    je .Lse_bi_vec_zeroed
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_NEW
    je .Lse_bi_sb_new

    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # Qualified namespace call: `ns.method(...)` (NODE_OFF_B == ns_tok + 1)
    mov rax, qword ptr [r12 + NODE_OFF_B]
    test rax, rax
    jnz .Lse_c_ns

    # Builtin: print
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_print]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_print

    # Builtin: println
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_println]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_println

    # Builtin: strEq(a: str, b: str): bool
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_str_eq]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_str_eq

    # Builtin: toString(x): str
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_to_string]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_to_string

    # Builtin: panic(msg: str)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_panic]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_panic

    # Builtin: assert(cond: bool [, msg: str])
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_assert]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_assert

    # Builtin Result constructors: ok(val) and err(e)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_ok]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_ok
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_err]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_err

    # Builtin: mem_read (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_read]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_read

    # Builtin: mem_write (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_write]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_write

    # Builtin: addrOf(lvalue): ptr (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_addr_of]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_addr_of

    # Builtin: x86 bare-metal port I/O inb(port: u16): u8 and outb(port: u16, val: u8): void (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_inb]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_inb
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_outb]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_outb
    # Builtin: inline assembly asm("...") (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_asm]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_asm

    # Table-driven unsafe builtins (memRead8/16/32, memWrite8/16/32)
    lea rbx, [rip + .Lbi_unsafe_tab]
.Lse_bi_utab:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Lse_bi_utab_done
    mov rdi, r14
    mov rsi, r15
    call slice_eq_cstr
    test eax, eax
    jnz .Lse_bi_unsafe_hit
    add rbx, 24
    jmp .Lse_bi_utab
.Lse_bi_utab_done:

    # User-defined function or imported builtin (e.g. `import { tcpListen } from "net"`)
    cmp qword ptr [r12 + NODE_OFF_C], 0
    jne .Lse_c_try_gfn
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    cmp rax, -1
    je .Lse_c_try_gfn
    cmp rax, BUILTIN_BASE
    jae .Lse_bi_net
    jmp .Lse_c_user

.Lse_c_try_gfn:
    # Monomorphize generic function call (`maxOf<i64>(a, b)` or inferred `maxOf(a, b)`)
    mov rdi, r14
    mov rsi, r15
    call sema_find_gfn
    cmp rax, -1
    je .Lse_c_libc
    mov edi, eax
    mov rsi, r12
    call sema_call_gfn
    cmp rax, -1
    je .Lse_c_undef
    mov qword ptr [r12 + NODE_OFF_C], 0
    jmp .Lse_c_user

.Lse_c_libc:
    # C and POSIX functions the compiler provides
    cmp qword ptr [r12 + NODE_OFF_C], 0; jne .Lse_c_undef
    call sema_libc_builtin
    cmp rax, -1
    jne .Lse_c_user

.Lse_c_maybe_await:
    # A declared callable named `await` takes precedence. For the operator
    # form the argument has already been checked by the ordinary call path.
    cmp qword ptr [r12 + NODE_OFF_C], 0; jne .Lse_c_undef
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_c_undef
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_await]
    call slice_eq_cstr
    test eax, eax; jz .Lse_c_undef
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_AWAIT
    mov dword ptr [r12 + NODE_OFF_EXTRA], 0
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    jmp .Lse_await_typed

.Lse_c_ns:
    dec rax                                 # ns_tok
    mov rbx, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call sema_find_ns_import
    pop rsi
    pop rdi
    test rax, rax
    jns 10f
    # Static associated struct method: `StructName.method(...)`
    mov edx, dword ptr [rip + g_cur_mod]
    call struct_find_mod
    cmp eax, -1
    je .Lse_c_ns_undef
    mov edi, eax
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_c_undef
    mov qword ptr [r12 + NODE_OFF_B], 0
    jmp .Lse_c_user
10: shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov rcx, rax
    mov eax, dword ptr [rcx + IMP_OFF_TARGET]
    call sema_builtin_module
    test rdx, rdx
    jnz .Lse_c_ns_builtin
    mov eax, dword ptr [rcx + IMP_OFF_TARGET]
    # User file module namespace: look up exported function in target module
    push qword ptr [rip + g_cur_mod]
    mov qword ptr [rip + g_cur_mod], rax
    mov ebx, eax
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    pop qword ptr [rip + g_cur_mod]
    test rax, rax
    js .Lse_c_undef
    cmp rax, BUILTIN_BASE
    jae .Lse_c_undef
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    movzx edx, word ptr [rcx + FN_OFF_MOD]
    cmp edx, ebx
    jne .Lse_c_undef
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXPORT
    jnz .Lse_c_user
    jmp .Lse_c_undef
.Lse_c_ns_builtin:
    mov rdi, r14
    mov rsi, r15
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_undef:
    # Not a namespace import: check if `ns` is a local variable -> convert to NODE_METHOD!
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je .Lse_c_ns_err
    mov r8, qword ptr [r12 + NODE_OFF_A]    # save already-checked arg list
    push r8
    mov edi, NODE_IDENT
    mov esi, ebx                            # receiver ident tok
    call node_alloc
    pop r8
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_A], rax   # receiver = NODE_IDENT(ns_tok)
    mov qword ptr [r12 + NODE_OFF_B], r8    # args = old NODE_OFF_A
    jmp .Lse_method_after_args
.Lse_c_ns_err:
    # If `ns` is a type or collection name (Vec/Map/Set/StringBuilder/enum/int/float),
    # report the error at the member/method name token rather than "undeclared variable".
    mov rax, rbx
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_ty_vec]
    call slice_eq_cstr; test eax, eax; jnz .Lse_c_bad_ctor
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_ty_map]
    call slice_eq_cstr; test eax, eax; jnz .Lse_c_bad_ctor
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_ty_set]
    call slice_eq_cstr; test eax, eax; jnz .Lse_c_bad_ctor
    mov rdi, r14; mov rsi, r15; mov edx, dword ptr [rip + g_cur_mod]
    call type_from_slice_mod
    cmp eax, -1
    je .Lse_c_ns_undef_var
    cmp eax, TY_SB
    je .Lse_c_bad_ctor
    cmp eax, TY_ENUM_BASE
    jae .Lse_c_bad_enum_var
    jmp .Lse_c_bad_ctor
.Lse_c_bad_enum_var:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_enum_var_title]
    lea rcx, [rip + .Le_enum_var_cause]
    lea r8, [rip + .Le_enum_var_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_c_bad_ctor:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_ctor_title]
    lea rcx, [rip + .Le_ctor_cause]
    lea r8, [rip + .Le_ctor_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_c_ns_undef_var:
    mov edi, ebx
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_c_undef:
    # Undeclared function -> E0302
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_undef_fn_title]
    lea rcx, [rip + .Le_undef_fn_cause]
    lea r8, [rip + .Le_undef_fn_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_print:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINT
    jmp .Lse_bi_print_common

.Lse_bi_println:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINTLN
.Lse_bi_print_common:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    cmp edi, TY_BOOL
    je .Lse_ret_void
    cmp edi, TY_STR
    je .Lse_ret_void
    call ty_is_int
    test eax, eax
    jnz .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TYPE]
    call ty_is_float
    test eax, eax
    jnz .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_print_title]
    cmp ecx, TY_SLICE_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE + 16; jb 2f
1:  cmp ecx, TY_VEC_BASE + 1; jb 3f
    cmp ecx, TY_MAP; jae 3f
2:  lea rcx, [rip + .Le_print_cause]
    lea r8, [rip + .Le_print_help]
    jmp 4f
3:  lea rcx, [rip + .Le_print_other_cause]
    lea r8, [rip + .Le_print_other_help]
4:  xor r9d, r9d
    call diag_report_fn
    jmp .Lse_ret_void

.Lse_bi_str_eq:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_EQ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call sema_want_str
    cmp eax, -1; je .Lse_bse_tyerr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call sema_want_str
    cmp eax, -1; jne .Lse_bse_ok
.Lse_bse_tyerr:
    call sema_err_arg
.Lse_bse_ok:
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_bi_panic:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PANIC
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_want_str
    cmp eax, -1
    jne .Lse_ret_void
    call sema_err_arg
    jmp .Lse_ret_void

.Lse_bi_assert:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ASSERT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov r13d, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp r13d, 1; je 1f
    cmp r13d, 2; jne .Lse_arity_err_bi
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_BOOL
    call sema_coerce
    cmp eax, -1; je 2f
    cmp r13d, 2; jne .Lse_ret_void
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_str
    cmp eax, -1; jne .Lse_ret_void
2:  call sema_err_arg
    jmp .Lse_ret_void

.Lse_bi_x86_check:
    mov rcx, qword ptr [rip + g_target]
    cmp rcx, 23; jae 1f
    mov eax, 1; shl eax, cl
    test eax, TMASK_X86_PORT
    jnz 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_port_title]
    lea rcx, [rip + .Le_port_cause]
    lea r8, [rip + .Le_port_help]
    xor r9d, r9d
    call diag_report_fn
2:  ret

.Lse_bi_inb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U8
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  call .Lse_bi_x86_check
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_U16; call sema_coerce
    cmp eax, -1; jne 2f
    call sema_err_arg
2:  mov eax, TY_U8
    jmp .Lse_ret

.Lse_bi_outb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_OUTB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  call .Lse_bi_x86_check
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_U16; call sema_coerce
    cmp eax, -1; je 2f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
2:  call sema_err_arg
    jmp .Lse_ret_void

.Lse_bi_asm:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ASM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    call sema_err_unsafe
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR
    je .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_asm_title]
    lea rcx, [rip + .Le_asm_cause]; lea r8, [rip + .Le_asm_help]
    xor r9d, r9d; call diag_report_fn
    jmp .Lse_ret_void

.Lse_bi_int_parse:
    call .Lsbf_check_rv64
    # T.parse(s: str): Result<T, str>; AUX = target int type
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r14d
    mov esi, TY_STR
    call result_intern
    mov r15d, eax                           # res_ty = Result<T, str>
    call sema_temp_for
    mov qword ptr [r12 + NODE_OFF_D], rax   # hidden Result temp slot
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_want_str
    cmp eax, -1
    jne 1f
    call sema_err_arg
1:  mov eax, r15d
    jmp .Lse_ret

# f64.fromBits(bits: i64 | u64): f64; f32.fromBits(bits: i32 | u32): f32 (#67)
.Lse_bi_float_from_bits:
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1
    je .Lse_bfb_ok
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    cmp r14d, TY_F32
    je .Lse_bfb_f32
    cmp ecx, TY_I64
    je .Lse_bfb_ok
    cmp ecx, TY_U64
    je .Lse_bfb_ok
    call sema_err_arg
    jmp .Lse_bfb_ok
.Lse_bfb_f32:
    cmp ecx, TY_I32
    je .Lse_bfb_ok
    cmp ecx, TY_U32
    je .Lse_bfb_ok
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lse_bfb_err
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lse_bfb_err
    mov rbx, rax
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, TY_I32
    mov edx, dword ptr [rbx + NODE_OFF_FLAGS]
    call ty_fits
    test eax, eax
    jz 1f
    mov dword ptr [rbx + NODE_OFF_TYPE], TY_I32
    jmp .Lse_bfb_ok
1:  mov rdi, r13
    mov esi, TY_U32
    call sema_coerce
    cmp eax, -1
    jne .Lse_bfb_ok
.Lse_bfb_err:
    call sema_err_arg
.Lse_bfb_ok:
    mov eax, r14d
    jmp .Lse_ret

.Lse_bi_to_string:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r13d, dword ptr [rax + NODE_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_METHOD
    mov qword ptr [r12 + NODE_OFF_B], -1
    mov dword ptr [r12 + NODE_OFF_EXTRA], 0
    jmp .Lse_m_to_string_chk

# --- Method Call Resolution (`expr.method(args...)`) ---
.Lse_method:
    # Evaluate receiver FIRST so combinators, optionals, and struct methods can hint closures
    call sema_expr_a
    mov r13d, eax                           # receiver type

    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    jne 10f
    lea r14, [rip + .Lbi_to_string]
    mov r15d, 8
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_m_eval_rest
    cmp r13d, TY_ENUM_BASE
    jae .Lse_m_eval_rest
    jmp .Lse_m_struct_pre
10: mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # 1. Struct instance methods & closure-field calls (`s.cb(...)`)
    cmp r13d, TY_STRUCT_BASE
    jb 11f
    cmp r13d, TY_ENUM_BASE
    jb .Lse_m_struct_pre
11:
    # 2. Optional T? combinators hook (.map, .unwrapOr) — works for both scalar & Struct?/Enum?/Fn?
    mov edi, r13d
    call ty_opt_inner
    test eax, eax
    jnz .Lse_m_opt
12:
    # 3. Collection combinators hook (Vec<T>, slices, fixed arrays)
    movzx eax, r13b
    cmp eax, TY_VEC_BASE + 1
    jb .Lse_m_eval_rest
    cmp eax, TY_MAP
    jb .Lse_m_chk_comb
    cmp eax, TY_SLICE_BASE
    jb .Lse_m_eval_rest
    cmp eax, TY_OPT_BASE
    jb .Lse_m_chk_comb

.Lse_m_opt:
    # Optional T? combinators: `.unwrapOr(def)` and `.map(cb)`
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_unwrap_or]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_opt_unwrap_or
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_map]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_opt_map
    jmp .Lse_m_eval_rest

.Lse_m_opt_unwrap_or:
    # `opt.unwrapOr(def)` -> desugar in-place to NODE_COALESCE(opt, def) without re-evaluating opt!
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rbx, qword ptr [r12 + NODE_OFF_B]   # def expr
    mov rdi, rbx
    call sema_expr
    mov r14d, eax                           # def type
    cmp r14d, r13d
    je .Lse_mou_chain
    cmp r14d, TY_NULL
    je .Lse_mou_chain
    mov edi, r13d
    call ty_opt_inner
    mov r15d, eax                           # inner T
    mov rdi, rbx
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lse_mou_ok
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_qq_rhs_title]
    lea rcx, [rip + .Le_qq_rhs_cause]
    lea r8, [rip + .Le_qq_rhs_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lse_mou_ok
.Lse_mou_chain:
    mov rdi, rbx
    mov esi, r13d
    call sema_coerce
    mov r15d, r13d
.Lse_mou_ok:
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_COALESCE
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov eax, r15d
    jmp .Lse_ret

.Lse_m_opt_map:
    # `opt.map(cb)` -> synthesize cached `$cmbNNN($o: T?, $cb: (T) => U): U?`
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edi, r13d
    call ty_opt_inner
    mov ebx, eax                            # inner T (scalar or struct/enum/fn)
    call sema_hint_push
    mov edi, 1; mov esi, TY_UNKNOWN; mov edx, ebx; xor ecx, ecx
    call sema_hint_set
    call sema_expr_b
    call sema_hint_pop
    mov r14d, eax                           # cb_ty
    cmp r14d, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp r14d, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, r14d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea rcx, [rip + g_fntypes]; add rax, rcx
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 1; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES], ebx; jne .Lse_m_comb_badcb
    mov edx, dword ptr [rax + FNTYPE_OFF_RET] # U
    cmp edx, 1; jb .Lse_m_comb_badcb
    cmp edx, TY_PTR; je .Lse_m_comb_badcb
    cmp edx, TY_F64; jbe 19f
    cmp edx, TY_STRUCT_BASE; jb .Lse_m_comb_badcb
    cmp edx, TY_NULL; jae .Lse_m_comb_badcb
19: # Get or synthesize optional-map helper (op = 8)
    mov edi, 8
    mov esi, r13d                           # param0_ty = T?
    mov edx, r14d                           # cb_ty = (T) => U
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_chk_comb:
    # Check collection combinator names on Vec<T>, readonly T[], T[], T[N]
    # op: 1=map,2=filter,3=reduce/fold,4=forEach,5=any/some,6=all/every,7=find,
    #     9=findIndex,10=includes,11=indexOf,12=lastIndexOf,13=join,14=slice,
    #     15=concat,16=toReversed,17=flatMap,18=sum
    xor ebx, ebx
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_map]
    call slice_eq_cstr; test eax, eax; jnz 21f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_filter]
    call slice_eq_cstr; test eax, eax; jnz 22f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_reduce]
    call slice_eq_cstr; test eax, eax; jnz 23f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_fold]
    call slice_eq_cstr; test eax, eax; jnz 23f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_foreach]
    call slice_eq_cstr; test eax, eax; jnz 24f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_any]
    call slice_eq_cstr; test eax, eax; jnz 25f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_some]
    call slice_eq_cstr; test eax, eax; jnz 25f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_all]
    call slice_eq_cstr; test eax, eax; jnz 26f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_every]
    call slice_eq_cstr; test eax, eax; jnz 26f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_find]
    call slice_eq_cstr; test eax, eax; jnz 27f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_find_idx]
    call slice_eq_cstr; test eax, eax; jnz 271f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_includes]
    call slice_eq_cstr; test eax, eax; jnz 272f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_indexof]
    call slice_eq_cstr; test eax, eax; jnz 273f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_last_idx]
    call slice_eq_cstr; test eax, eax; jnz 274f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_join]
    call slice_eq_cstr; test eax, eax; jnz 275f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_slice]
    call slice_eq_cstr; test eax, eax; jnz 276f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_concat]
    call slice_eq_cstr; test eax, eax; jnz 277f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_torev]
    call slice_eq_cstr; test eax, eax; jnz 278f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_flatmap]
    call slice_eq_cstr; test eax, eax; jnz 279f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_sum]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_comb_sum_fast
    jmp .Lse_m_eval_rest
21: mov ebx, 1; jmp .Lse_m_comb_go
22: mov ebx, 2; jmp .Lse_m_comb_go
23: mov ebx, 3; jmp .Lse_m_comb_go
24: mov ebx, 4; jmp .Lse_m_comb_go
25: mov ebx, 5; jmp .Lse_m_comb_go
26: mov ebx, 6; jmp .Lse_m_comb_go
27: mov ebx, 7; jmp .Lse_m_comb_go
271: mov ebx, 9; jmp .Lse_m_comb_go
272: mov ebx, 10; jmp .Lse_m_comb_go
273: mov ebx, 11; jmp .Lse_m_comb_go
274: mov ebx, 12; jmp .Lse_m_comb_go
275: mov ebx, 13; jmp .Lse_m_comb_go
276: mov ebx, 14; jmp .Lse_m_comb_go
277: mov ebx, 15; jmp .Lse_m_comb_go
278: mov ebx, 16; jmp .Lse_m_comb_go
279: mov ebx, 17; jmp .Lse_m_comb_go
.Lse_m_comb_sum_fast:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne 280f
    mov edi, r13d; call ty_vec_elem
    test eax, eax; jz 280f
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; jne 280f
1:  mov rcx, qword ptr [rip + g_target]
    cmp rcx, 23; jae 280f
    mov edx, 1; shl edx, cl
    test edx, TMASK_FULL64_ALLOC
    jz 280f
2:  mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_SUM
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    jmp .Lse_ret
280: mov ebx, 18

.Lse_m_comb_go:
    # Determine elem_ty (r14d) and helper param0_ty (r15d: Vec<T> or readonly T[])
    mov edi, r13d
    call ty_vec_elem
    test eax, eax
    jz 28f
    mov r14d, eax                           # Vec<T> elem_ty (scalar, str, struct, enum, closure, T?, Result)
    mov r15d, r13d                          # param0_ty = Vec<T>
    jmp 29f
28: mov r14d, r13d
    and r14d, 15                            # slice/array elem_ty
    lea r15d, [r14d + TY_SLICE_BASE]        # param0_ty = readonly T[]
29:
    cmp ebx, 3;  je .Lse_m_comb_reduce
    cmp ebx, 10; je .Lse_m_comb_val
    cmp ebx, 11; je .Lse_m_comb_val
    cmp ebx, 12; je .Lse_m_comb_val
    cmp ebx, 13; je .Lse_m_comb_join
    cmp ebx, 14; je .Lse_m_comb_slice
    cmp ebx, 15; je .Lse_m_comb_concat
    cmp ebx, 16; je .Lse_m_comb_0arg
    cmp ebx, 18; je .Lse_m_comb_0arg

    # 1-arg closure combinators: map(1), filter(2), forEach(4), any/some(5), all/every(6), find(7), findIndex(9), flatMap(17)
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov edx, TY_BOOL
    cmp ebx, 1;  jne 30f; mov edx, TY_UNKNOWN; jmp 31f
30: cmp ebx, 17; jne 301f; mov edx, TY_UNKNOWN; jmp 31f
301: cmp ebx, 4; jne 31f; mov edx, TY_VOID
31: call sema_hint_push
    mov edi, 1; mov esi, edx; mov edx, r14d; xor ecx, ecx
    call sema_hint_set
    call sema_expr_b
    call sema_hint_pop
    mov ecx, eax                            # cb_ty
    cmp ecx, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp ecx, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, ecx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r8, [rip + g_fntypes]; add rax, r8
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 1; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES], r14d; jne .Lse_m_comb_badcb
    mov edx, dword ptr [rax + FNTYPE_OFF_RET]
    cmp ebx, 17; jne 315f
    # flatMap: return type must be Vec<U>
    mov edi, edx; call ty_vec_elem
    test eax, eax; jz .Lse_m_comb_badcb
    jmp 33f
315: cmp ebx, 1; jne 32f
    # map: return elem type U must be valid Vec<U> element (1..TY_F64 excl ptr, or struct/enum/fn/opt/res)
    cmp edx, 1; jb .Lse_m_comb_badcb
    cmp edx, TY_PTR; je .Lse_m_comb_badcb
    cmp edx, TY_F64; jbe 33f
    movzx r8d, dl
    cmp r8d, TY_OPT_BASE; jb .Lse_m_comb_badcb
    cmp r8d, TY_NULL; jae .Lse_m_comb_badcb
    jmp 33f
32: cmp ebx, 4; je 33f                      # forEach accepts any return type (ignored)
    # filter, any/some, all/every, find, findIndex require bool predicate
    cmp edx, TY_BOOL; jne .Lse_m_comb_badcb
33: mov edi, ebx                            # op
    mov esi, r15d                           # param0_ty
    mov edx, ecx                            # cb_ty
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_val:
    # 1-arg value combinators: includes(10), indexOf(11), lastIndexOf(12) -> arg0: elem_ty
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    call sema_expr_b
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, ebx; mov esi, r15d; mov edx, r14d
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_join:
    # join(sep: str): str
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    call sema_expr_b
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call sema_want_str
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 13; mov esi, r15d; mov edx, TY_STR
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_slice:
    # slice(start: i64, end: i64): Vec<T>
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r8, qword ptr [r12 + NODE_OFF_B]
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
    push r8; push r9
    mov rdi, r8; call sema_expr
    mov rdi, qword ptr [rsp + 8]; call sema_want_i64
    cmp eax, -1; je 1f
    mov rdi, qword ptr [rsp]; call sema_expr
    mov rdi, qword ptr [rsp]; call sema_want_i64
1:  pop r9; pop r8
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 14; mov esi, r15d; mov edx, TY_I64
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_concat:
    # concat(other: Vec<T> | readonly T[] | T[N]): Vec<T>
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    call sema_expr_b
    mov ecx, eax                            # other_ty
    mov edi, ecx; call ty_vec_elem
    test eax, eax; jz 1f
    cmp eax, r14d; jne .Lse_m_comb_badcb
    mov edx, ecx                            # param1_ty = Vec<T>
    jmp 2f
1:  movzx eax, cl
    cmp eax, TY_SLICE_BASE; jb .Lse_m_comb_badcb
    cmp eax, TY_OPT_BASE; jae .Lse_m_comb_badcb
    and eax, 15
    cmp eax, r14d; jne .Lse_m_comb_badcb
    lea edx, [r14d + TY_SLICE_BASE]         # param1_ty = readonly T[]
2:  mov edi, 15; mov esi, r15d
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_0arg:
    # 0-arg combinators: toReversed(16): Vec<T>, sum(18): T
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    cmp ebx, 18; jne 1f
    mov edi, r14d; call ty_is_int; test eax, eax; jnz 1f
    mov edi, r14d; call ty_is_float; test eax, eax; jz .Lse_m_comb_badcb
1:  mov edi, ebx; mov esi, r15d; xor edx, edx
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn
    jmp .Lse_m_comb_rewrite

.Lse_m_comb_reduce:
    # 2-arg combinator: `xs.reduce(init, cb)` / `xs.fold(init, cb)`
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r8, qword ptr [r12 + NODE_OFF_B]    # arg0 = init
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT] # arg1 = cb
    push r8; push r9
    mov rdi, r8
    call sema_expr
    pop r9; pop r8
    mov ecx, eax                            # init_ty
    # Build closure hint: (init_ty, elem_ty) => init_ty
    push r8; push r9; push rcx
    call sema_hint_push
    mov edi, 2; mov esi, ecx; mov edx, ecx; mov ecx, r14d
    call sema_hint_set
    mov rdi, r9
    call sema_expr
    call sema_hint_pop
    pop rcx; pop r9; pop r8
    mov edx, eax                            # cb_ty
    cmp edx, TY_FN_BASE; jb .Lse_m_comb_badcb
    cmp edx, TY_NULL; jae .Lse_m_comb_badcb
    mov eax, edx; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT; lea r10, [rip + g_fntypes]; add rax, r10
    cmp dword ptr [rax + FNTYPE_OFF_NPARAMS], 2; jne .Lse_m_comb_badcb
    mov ecx, dword ptr [rax + FNTYPE_OFF_PTYPES]        # A = p0
    cmp dword ptr [rax + FNTYPE_OFF_PTYPES + 4], r14d; jne .Lse_m_comb_badcb
    cmp dword ptr [rax + FNTYPE_OFF_RET], ecx; jne .Lse_m_comb_badcb
    # Coerce init expr to A (handles e.g. `xs.reduce(0, (a: i32, x: i32) => a + x)`)
    push rdx
    mov rdi, r8
    mov esi, ecx
    call sema_coerce
    pop rdx
    cmp eax, -1; je .Lse_m_comb_badcb
    mov edi, 3                              # op = reduce
    mov esi, r15d                           # param0_ty
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    call sema_get_comb_fn

.Lse_m_comb_rewrite:
    # Rewrite NODE_METHOD -> NODE_CALL calling synthesized combinator fn_idx (rax)
    mov rcx, qword ptr [r12 + NODE_OFF_A]   # recv node idx
    mov rdx, qword ptr [r12 + NODE_OFF_B]   # orig arg list head
    mov r8, rcx; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    mov qword ptr [r12 + NODE_OFF_C], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user

.Lse_m_comb_badcb:
    call sema_err_arg
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_eval_rest:
    # Evaluate method arguments for built-in methods (hinting Vec<Fn>.push((x) => ...))
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    cmp rbx, -1
    je .Lse_method_dispatch
    cmp r13b, TY_VEC_AGG
    jne 13f
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_push]
    call slice_eq_cstr
    test eax, eax
    jz 13f
    call sema_hint_push
    mov edi, r13d
    call ty_vec_elem
    mov edi, eax
    call sema_hint_try_type
    mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
13: cmp rbx, -1
    je .Lse_method_dispatch
    mov rdi, rbx
    call sema_expr
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 13b

.Lse_method_after_args:
    call sema_expr_a
    mov r13d, eax                           # receiver type
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    jne 14f
    lea r14, [rip + .Lbi_to_string]
    mov r15d, 8
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_m_to_string
    cmp r13d, TY_ENUM_BASE
    jae .Lse_m_to_string
    jmp .Lse_m_struct
14: mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, TY_STRUCT_BASE
    jb .Lse_method_dispatch
    cmp r13d, TY_ENUM_BASE
    jb .Lse_m_struct

.Lse_method_dispatch:
    # .toString() on StringBuilder, int, float, bool, str
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_to_string]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_to_string

    # .toBits() on f64 -> i64, f32 -> i32 (#67)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_to_bits]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_to_bits

    # StringBuilder methods (TY_SB)
    cmp r13d, TY_SB
    je .Lse_m_sb

    # Map<K, V> & Set<T> methods
    movzx eax, r13b
    cmp eax, TY_MAP
    je .Lse_m_map
    cmp eax, TY_SET
    je .Lse_m_set

    # Vec<T> methods (TY_VEC_BASE+1 .. TY_MAP-1, including TY_VEC_AGG | (agg << 16))
    movzx eax, r13b
    cmp eax, TY_VEC_BASE + 1
    jb .Lse_m_chk_str
    cmp eax, TY_MAP
    jb .Lse_m_vec
    jmp .Lse_m_chk_str

.Lse_m_struct_pre:
    # Struct instance method (hinting closure args) OR calling a closure field `s.cb(...)`
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_m_struct_field_chk
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    cmp dword ptr [rcx + FN_OFF_NPARAMS], 0
    je .Lse_m_struct_field_chk
    movzx edx, byte ptr [rcx + FN_OFF_PTYPES]
    cmp edx, r13d
    jne .Lse_m_struct_field_chk
    # Evaluate args with hints from method params[1..]
    push rax                                # save fn_idx
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov r14d, 1                             # param index (0 = self)
    mov r15, rcx                            # FnSym
15: cmp rbx, -1
    je 17f
    call sema_hint_push
    cmp r14d, dword ptr [r15 + FN_OFF_NPARAMS]
    jae 16f
    cmp r14d, 8
    jae 16f
    movzx edi, byte ptr [r15 + FN_OFF_PTYPES + r14]
    cmp edi, TY_FN_BASE
    jb 16f
    cmp edi, TY_NULL
    jae 16f
    call sema_hint_from_fnty
16: mov rdi, rbx
    call sema_expr
    call sema_hint_pop
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    inc r14d
    jmp 15b
17: pop rax                                 # fn_idx
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov r8, rcx
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user

.Lse_m_struct_field_chk:
    # Check if `s.cb(args)` calls a closure-typed field on struct `s`
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    je .Lse_m_to_string
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call struct_find_field
    cmp eax, -1
    je .Lse_m_struct_miss_eval
    shl rax, SFIELD_SHIFT
    lea rcx, [rip + g_sfields]
    add rax, rcx
    mov edx, dword ptr [rax + SFIELD_OFF_TYPE]
    cmp edx, TY_FN_BASE
    jb .Lse_m_struct_miss_eval
    cmp edx, TY_NULL
    jae .Lse_m_struct_miss_eval
    mov ecx, dword ptr [rax + SFIELD_OFF_OFFSET]
    push rcx                                # field byte offset
    push rdx                                # field fn_ty
    mov edi, NODE_FIELD
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call node_alloc
    pop r8                                  # field fn_ty
    pop rcx                                 # field byte offset
    mov r9, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rdx + NODE_OFF_A], r9
    mov dword ptr [rdx + NODE_OFF_EXTRA], ecx
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL_IND
    mov qword ptr [r12 + NODE_OFF_A], rax
    mov eax, r8d                            # callee_ty already known
    jmp .Lse_call_ind_have_callee

.Lse_m_struct_miss_eval:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
18: cmp rbx, -1
    je .Lse_m_unknown
    mov rdi, rbx
    call sema_expr
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 18b

.Lse_m_struct:
    # Struct instance methods: `s.method(args...)` -> desugar in-place to `StructName$method(s, args...)`
    lea edi, [r13d - TY_STRUCT_BASE]
    mov rsi, r14
    mov edx, r15d
    call sema_find_struct_method
    test rax, rax
    js .Lse_m_struct_miss
    # Verify method takes receiver struct as param 0 (not a static associated method)
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    cmp dword ptr [rcx + FN_OFF_NPARAMS], 0
    je .Lse_m_struct_miss
    movzx edx, byte ptr [rcx + FN_OFF_PTYPES]
    cmp edx, r13d
    jne .Lse_m_struct_miss
    # Rewrite NODE_METHOD -> NODE_CALL with receiver prepended to argument list
    mov rcx, qword ptr [r12 + NODE_OFF_A]   # recv node idx
    mov rdx, qword ptr [r12 + NODE_OFF_B]   # orig arg list head
    mov r8, rcx
    shl r8, NODE_SHIFT
    add r8, qword ptr [rip + g_nodes]
    mov dword ptr [r8 + NODE_OFF_NEXT], edx
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_CALL
    mov qword ptr [r12 + NODE_OFF_B], 0
    inc dword ptr [r12 + NODE_OFF_EXTRA]
    jmp .Lse_c_user
.Lse_m_struct_miss:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    je .Lse_m_to_string
    jmp .Lse_m_unknown

.Lse_m_chk_str:
    # Remaining methods require `str` receiver
    cmp r13d, TY_STR
    jne .Lse_m_unknown

    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_slice]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_slice
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_starts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_starts
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_ends]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_ends
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_contains]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_contains
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_includes]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_contains
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_indexof]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_indexof
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_last_idx]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_last_indexof
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_split]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_split
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim_start]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim_start
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim_end]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim_end
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_replace]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_replace
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_replace_all]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_replace
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_upper]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_upper
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_upper_ts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_upper
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_lower]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_lower
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_lower_ts]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_lower
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_repeat]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_repeat
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pad_start]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_pad_start
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pad_end]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_pad_end
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_char_at]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_char_at
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_char_code_at]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_char_code_at

.Lse_m_unknown:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_m_undef_title]
    lea rcx, [rip + .Le_m_undef_cause]
    lea r8, [rip + .Le_m_undef_help]
    xor r9d, r9d
    call diag_report_fn
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_to_string:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    cmp r13d, TY_SB
    jne .Lse_m_to_string_chk
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_TO_STR
    mov dword ptr [r12 + NODE_OFF_AUX], TY_SB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    mov eax, TY_STR
    jmp .Lse_ret
.Lse_m_to_string_chk:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_TO_STRING
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, TY_BOOL; je 1f
    cmp r13d, TY_STR;  je 1f
    mov edi, r13d; call ty_is_int; test eax, eax; jnz 1f
    mov edi, r13d; call ty_is_float; test eax, eax; jnz 1f
    call sema_err_arg
1:  mov eax, TY_STR
    jmp .Lse_ret

# f64.toBits(): i64; f32.toBits(): i32 (#67)
.Lse_m_to_bits:
    cmp r13d, TY_F64
    je 1f
    cmp r13d, TY_F32
    jne .Lse_m_unknown
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FLOAT_TO_BITS
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    mov eax, TY_I64
    cmp r13d, TY_F32
    jne 2f
    mov eax, TY_I32
2:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret

# A single length read needs no cache. Repeated .len() calls in a loop
# can reuse the same checked entry as a string subscript.
sema_cache_loop_len:
    cmp qword ptr [rip + s_loop_depth], 0
    je 1f
    mov rax, qword ptr [rip + s_cur_fnsym]
    or dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
1:  ret

.Lse_m_str_len:
    call sema_cache_loop_len
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_m_str_slice:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SLICE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call sema_want_i64
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

.Lse_m_str_starts:
    mov eax, BUILTIN_STR_STARTS
    jmp .Lse_m_str_pred
.Lse_m_str_ends:
    mov eax, BUILTIN_STR_ENDS
    jmp .Lse_m_str_pred
.Lse_m_str_contains:
    mov eax, BUILTIN_STR_CONTAINS
.Lse_m_str_pred:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_want_str
    cmp eax, -1
    jne 1f
    call sema_err_arg
1:  mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_m_str_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_INDEX_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_OPT_BASE + TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_want_str
    cmp eax, -1
    jne 1f
    call sema_err_arg
1:  mov edi, TY_OPT_BASE + TY_I64
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax   # temp 16B i64? slot
    mov eax, TY_OPT_BASE + TY_I64
    jmp .Lse_ret

.Lse_bi_ok:
    mov eax, NODE_RES_OK
    jmp .Lse_bi_res_ctor
.Lse_bi_err:
    mov eax, NODE_RES_ERR
.Lse_bi_res_ctor:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov dword ptr [r12 + NODE_OFF_KIND], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_UNKNOWN
    mov dword ptr [r12 + NODE_OFF_SYM], -1
    mov eax, TY_UNKNOWN
    jmp .Lse_ret

# Built-in "net" module function type-checking (eax = BUILTIN_NET_*)
.Lse_bi_net:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov ebx, eax                            # builtin id
    mov r13d, dword ptr [r12 + NODE_OFF_EXTRA] # argc
    mov r14, qword ptr [r12 + NODE_OFF_A]   # arg0
    # These runtime bundles have no Windows ARM64 implementation.
    # Reject them in check, before reaching the emitter's missing-helper guard.
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Lse_builtin_switch
    cmp ebx, BUILTIN_OS_CPU_COUNT
    je .Lse_win_arm64_unavailable
    lea ecx, [rbx - BUILTIN_CRYPTO_SHA256]
    cmp ecx, BUILTIN_CRYPTO_MD5_B - BUILTIN_CRYPTO_SHA256
    ja .Lse_builtin_switch
.Lse_win_arm64_unavailable:
    call .Lsbf_freestand
.Lse_builtin_switch:
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_FS_OPEN_READ, .Lsbf_stream_open
    CASE ebx, BUILTIN_FS_OPEN_WRITE, .Lsbf_stream_open
    CASE ebx, BUILTIN_FS_OPEN_APPEND, .Lsbf_stream_open
    CASE ebx, BUILTIN_FS_READ, .Lsbf_stream_io
    CASE ebx, BUILTIN_FS_WRITE, .Lsbf_stream_io
    CASE ebx, BUILTIN_FS_CLOSE, .Lsbf_stream_close
    CASE ebx, BUILTIN_MATH_SQRT, .Lsbm_unary_basic
    CASE ebx, BUILTIN_MATH_ABS, .Lsbm_unary_basic
    CASE ebx, BUILTIN_MATH_FLOOR, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_CEIL, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_ROUND, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_TRUNC, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_SIN, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_COS, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_TAN, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_EXP, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_LN, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_LOG2, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_LOG10, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_ATAN, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_ASIN, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_ACOS, .Lsbm_unary
    CASE ebx, BUILTIN_MATH_IS_NAN, .Lsbm_unary_bool
    CASE ebx, BUILTIN_MATH_IS_INF, .Lsbm_unary_bool
    CASE ebx, BUILTIN_MATH_MIN, .Lsbm_binary
    CASE ebx, BUILTIN_MATH_MAX, .Lsbm_binary
    CASE ebx, BUILTIN_MATH_FMOD, .Lsbm_binary
    CASE ebx, BUILTIN_MATH_POW, .Lsbm_binary
    CASE ebx, BUILTIN_MATH_ATAN2, .Lsbm_binary
    CASE ebx, BUILTIN_MATH_PI, .Lsbm_const
    CASE ebx, BUILTIN_MATH_E, .Lsbm_const
    CASE ebx, BUILTIN_NET_TCP_LISTEN, .Lsbn_listen_bind
    CASE ebx, BUILTIN_NET_TCP_LISTEN_REUSE, .Lsbn_listen_bind
    CASE ebx, BUILTIN_NET_UDP_BIND, .Lsbn_listen_bind
    CASE ebx, BUILTIN_NET_RECV_BYTES, .Lsbn_wait
    CASE ebx, BUILTIN_NET_SEND_BYTES, .Lsbn_send_bytes
    CASE ebx, BUILTIN_NET_COPY_BYTES, .Lsbn_copy_bytes
    CASE ebx, BUILTIN_NET_COPY_RANGE, .Lsbn_copy_range
    CASE ebx, BUILTIN_NET_FIND_HDR, .Lsbn_find_hdr
    CASE ebx, BUILTIN_NET_UDP_RECV_FROM, .Lsbn_udp_recv_from
    CASE ebx, BUILTIN_NET_UDP_SEND_BYTES, .Lsbn_udp_send_bytes
    CASE ebx, BUILTIN_NET_UDP_RECV_BATCH, .Lsbn_udp_recv_batch
    CASE ebx, BUILTIN_NET_UDP_SEND_BATCH, .Lsbn_udp_send_batch
    CASE ebx, BUILTIN_NET_READ_U32BE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U32BE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_READ_U64BE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U64BE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_READ_U32LE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U32LE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_READ_U64LE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U64LE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_READ_U16LE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U16LE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_READ_U16BE, .Lsbn_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U16BE, .Lsbn_write_u32be
    CASE ebx, BUILTIN_NET_EQ_BYTES, .Lsbn_eq_bytes
    CASE ebx, BUILTIN_NET_WAIT, .Lsbn_wait
    CASE ebx, BUILTIN_NET_TCP_ACCEPT, .Lsbn_accept
    CASE ebx, BUILTIN_NET_CLOSE, .Lsbn_i64_1
    CASE ebx, BUILTIN_NET_TCP_CONNECT, .Lsbn_str_i64
    CASE ebx, BUILTIN_NET_SEND, .Lsbn_i64_str
    CASE ebx, BUILTIN_NET_RECV, .Lsbn_recv
    CASE ebx, BUILTIN_NET_UDP_RECV, .Lsbn_recv
    CASE ebx, BUILTIN_NET_UDP_SENDTO, .Lsbn_udp_sendto
    CASE ebx, BUILTIN_FS_READ_FILE, .Lsbf_read_file
    CASE ebx, BUILTIN_FS_WRITE_FILE, .Lsbf_write_file
    CASE ebx, BUILTIN_FS_EXISTS, .Lsbf_exists
    CASE ebx, BUILTIN_FS_REMOVE, .Lsbf_remove
    CASE ebx, BUILTIN_FS_READ_LINE, .Lsbf_read_line
    CASE ebx, BUILTIN_FS_READ_BYTES, .Lsbf_read_bytes
    CASE ebx, BUILTIN_FS_WRITE_BYTES, .Lsbf_write_bytes
    CASE ebx, BUILTIN_FS_REPLACE_BYTES, .Lsbf_replace_bytes
    CASE ebx, BUILTIN_FS_WRITE_EXEC, .Lsbf_write_bytes
    CASE ebx, BUILTIN_FS_MKDIR, .Lsbf_remove
    CASE ebx, BUILTIN_FS_RMDIR, .Lsbf_remove
    CASE ebx, BUILTIN_FS_IS_DIR, .Lsbf_exists
    CASE ebx, BUILTIN_FS_IS_FILE, .Lsbf_exists
    CASE ebx, BUILTIN_FS_FILE_SIZE, .Lsbf_remove
    CASE ebx, BUILTIN_FS_RENAME, .Lsbf_write_file
    CASE ebx, BUILTIN_FS_LIST_DIR, .Lsbf_list_dir
    CASE ebx, BUILTIN_OS_ARGC, .Lsbo_argc
    CASE ebx, BUILTIN_OS_ARG, .Lsbo_arg
    CASE ebx, BUILTIN_OS_ARG_STR, .Lsbo_arg_str
    CASE ebx, BUILTIN_OS_ENV, .Lsbo_env
    CASE ebx, BUILTIN_OS_NOW_MS, .Lsbo_now_ms_basic
    CASE ebx, BUILTIN_OS_EXIT, .Lsbo_exit_basic
    CASE ebx, BUILTIN_UEFI_ARCH, .Lsbu_str
    CASE ebx, BUILTIN_UEFI_VENDOR, .Lsbu_str
    CASE ebx, BUILTIN_UEFI_CMDLINE, .Lsbu_str
    CASE ebx, BUILTIN_UEFI_SPEC_MAJ, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_SPEC_MIN, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_FW_REV, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_MEM_BYTES, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_READ_KEY, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_WAIT_KEY, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_SYSTAB, .Lsbu_unsafe_i64
    CASE ebx, BUILTIN_UEFI_IMGH, .Lsbu_unsafe_i64
    CASE ebx, BUILTIN_UEFI_CLEAR, .Lsbu_void_0
    CASE ebx, BUILTIN_UEFI_REBOOT, .Lsbu_void_0
    CASE ebx, BUILTIN_UEFI_SHUTDOWN, .Lsbu_void_0
    CASE ebx, BUILTIN_UEFI_SLEEP_MS, .Lsbu_void_i64
    CASE ebx, BUILTIN_UEFI_EN_CURSOR, .Lsbu_void_bool
    CASE ebx, BUILTIN_UEFI_SETCOLOR, .Lsbu_void_2i64
    CASE ebx, BUILTIN_UEFI_SETCURSOR, .Lsbu_void_2i64
    CASE ebx, BUILTIN_UEFI_FEXISTS, .Lsbu_bool_str
    CASE ebx, BUILTIN_UEFI_FSIZE, .Lsbu_i64_str
    CASE ebx, BUILTIN_UEFI_READFILE, .Lsbu_optstr_str
    CASE ebx, BUILTIN_UEFI_BOOTIMG, .Lsbu_i64_2str
    CASE ebx, BUILTIN_UEFI_GOP_W, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_H, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_STRIDE, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_FMT, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_SIZE, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_FB, .Lsbu_unsafe_i64
    CASE ebx, BUILTIN_UEFI_GOP_RECT, .Lsbu_void_5i64
    CASE ebx, BUILTIN_UEFI_ALLOC_PG, .Lsbu_unsafe_i64_1i64
    CASE ebx, BUILTIN_UEFI_FREE_PG, .Lsbu_unsafe_void_2i64
    CASE ebx, BUILTIN_UEFI_EXIT_BS, .Lsbu_unsafe_i64
    CASE ebx, BUILTIN_UEFI_EXIT_BS_MAP, .Lsbu_exit_bs_map
    CASE ebx, BUILTIN_UEFI_LOC_PROTO, .Lsbu_unsafe_i64_2i64
    CASE ebx, BUILTIN_UEFI_TIME_Y, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_TIME_MO, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_TIME_D, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_TIME_H, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_TIME_MI, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_TIME_S, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_WRITEFILE, .Lsbu_bool_2str
    CASE ebx, BUILTIN_UEFI_REMOVEFILE, .Lsbu_bool_str
    CASE ebx, BUILTIN_UEFI_MKDIR, .Lsbu_bool_str
    CASE ebx, BUILTIN_UEFI_LISTDIR, .Lsbu_list_dir
    CASE ebx, BUILTIN_UEFI_READ_BYTES, .Lsbu_read_bytes
    CASE ebx, BUILTIN_UEFI_READ_BYTES_AT, .Lsbu_read_bytes_at
    CASE ebx, BUILTIN_UEFI_WRITE_BYTES, .Lsbu_write_bytes
    CASE ebx, BUILTIN_UEFI_CON_COLS, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_CON_ROWS, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_MCNT, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_MODE, .Lsbu_i64
    CASE ebx, BUILTIN_UEFI_GOP_MW, .Lsbu_i64_i64
    CASE ebx, BUILTIN_UEFI_GOP_MH, .Lsbu_i64_i64
    CASE ebx, BUILTIN_UEFI_GOP_SETM, .Lsbu_bool_i64
    CASE ebx, BUILTIN_UEFI_GETVAR, .Lsbu_optstr_str
    CASE ebx, BUILTIN_UEFI_SETVAR, .Lsbu_bool_2str
    CASE ebx, BUILTIN_UEFI_DELVAR, .Lsbu_bool_str
    CASE ebx, BUILTIN_UEFI_SECBOOT, .Lsbu_bool_0
    CASE ebx, BUILTIN_UEFI_CFGTAB, .Lsbu_unsafe_i64_2i64
    CASE ebx, BUILTIN_UEFI_WATCHDOG, .Lsbu_bool_i64
    CASE ebx, BUILTIN_UEFI_TIME, .Lsbu_time_all
    CASE ebx, BUILTIN_OS_PID, .Lsbo_now_ms_basic
    CASE ebx, BUILTIN_OS_FORK, .Lsbo_fork
    CASE ebx, BUILTIN_OS_SLEEP_MS, .Lsbo_exit_basic
    CASE ebx, BUILTIN_OS_CWD, .Lsbo_cwd
    CASE ebx, BUILTIN_OS_CHDIR, .Lsbf_remove
    CASE ebx, BUILTIN_OS_EXEC, .Lsbo_exec
    CASE ebx, BUILTIN_OS_EXEC_OUT, .Lsbo_exec_out
    CASE ebx, BUILTIN_OS_STR_MARK, .Lsbo_str_scope
    CASE ebx, BUILTIN_OS_STR_REWIND, .Lsbo_str_scope
    CASE ebx, BUILTIN_OS_STR_ALLOC, .Lsbo_str_alloc
    CASE ebx, BUILTIN_OS_PTR_TO_STR, .Lsbo_ptr_to_str
    CASE ebx, BUILTIN_NET_SET_NONBLOCK, .Lsbn_epoll_i64_1
    CASE ebx, BUILTIN_NET_PEER_IPV4, .Lsbn_i64_1
    CASE ebx, BUILTIN_NET_LOCAL_PORT, .Lsbn_i64_1
    CASE ebx, BUILTIN_NET_EPOLL_CREATE, .Lsbn_epoll_0
    CASE ebx, BUILTIN_NET_EPOLL_ADD, .Lsbn_epoll_3
    CASE ebx, BUILTIN_NET_EPOLL_MOD, .Lsbn_epoll_3
    CASE ebx, BUILTIN_NET_EPOLL_DEL, .Lsbn_epoll_2
    CASE ebx, BUILTIN_NET_EPOLL_WAIT, .Lsbn_epoll_wait
    SWITCH_END
    # Only handle operations dereference the first argument. Constructors
    # take ordinary integers and join takes a worker ID.
    cmp ebx, BUILTIN_SYNC_ATOMIC_LOAD
    jb .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_CHAN_FREE
    ja .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_MUTEX_NEW
    je .Lsync_dispatch
    cmp ebx, BUILTIN_SYNC_CHAN_NEW
    je .Lsync_dispatch
    mov rdi, r12
    call sema_sync_arg
    test rax, rax
    jz .Lsync_dispatch
    cmp dword ptr [rax + SEM_SYNC_FREED], 0
    je .Lsync_dispatch
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9d
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    lea rsi, [rip + .Le_sync_lifetime_code]
    lea rdx, [rip + .Le_sync_lifetime_title]
    lea rcx, [rip + .Le_sync_lifetime_cause]
    lea r8, [rip + .Le_sync_lifetime_help]
    call diag_report_fn
.Lsync_dispatch:
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_SYNC_JOIN, .Lsbs_i64_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_NEW, .Lsbs_i64_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_LOAD, .Lsbs_i64_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_STORE, .Lsbs_void_2
    CASE ebx, BUILTIN_SYNC_ATOMIC_ADD, .Lsbs_i64_2
    CASE ebx, BUILTIN_SYNC_ATOMIC_CAS, .Lsbs_bool_3
    CASE ebx, BUILTIN_SYNC_ATOMIC_FREE, .Lsbs_void_1
    CASE ebx, BUILTIN_SYNC_MUTEX_NEW, .Lsbs_i64_0
    CASE ebx, BUILTIN_SYNC_MUTEX_LOCK, .Lsbs_void_1
    CASE ebx, BUILTIN_SYNC_MUTEX_UNLOCK, .Lsbs_void_1
    CASE ebx, BUILTIN_SYNC_MUTEX_FREE, .Lsbs_void_1
    CASE ebx, BUILTIN_SYNC_CHAN_NEW, .Lsbs_i64_1
    CASE ebx, BUILTIN_SYNC_CHAN_SEND, .Lsbs_bool_2
    CASE ebx, BUILTIN_SYNC_CHAN_RECV, .Lsbs_chan_recv
    CASE ebx, BUILTIN_SYNC_CHAN_CLOSE, .Lsbs_void_1
    CASE ebx, BUILTIN_SYNC_CHAN_FREE, .Lsbs_void_1
    CASE ebx, BUILTIN_JSON_VALIDATE, .Lsbj_bool_1str
    CASE ebx, BUILTIN_JSON_HAS, .Lsbj_bool_2str
    CASE ebx, BUILTIN_JSON_GET_STR, .Lsbj_optstr_2str
    CASE ebx, BUILTIN_JSON_GET_INT, .Lsbj_opti64_2str
    CASE ebx, BUILTIN_JSON_GET_FLOAT, .Lsbj_optf64_2str
    CASE ebx, BUILTIN_JSON_GET_BOOL, .Lsbj_optbool_2str
    CASE ebx, BUILTIN_JSON_GET_RAW, .Lsbj_optstr_2str
    CASE ebx, BUILTIN_JSON_GET_PATH, .Lsbj_optstr_2str
    CASE ebx, BUILTIN_JSON_ARRAY_LEN, .Lsbj_i64_1str
    CASE ebx, BUILTIN_JSON_ARRAY_GET, .Lsbj_optstr_str_i64
    CASE ebx, BUILTIN_JSON_STRINGIFY_STR, .Lsbj_str_1str
    CASE ebx, BUILTIN_JSON_MINIFY, .Lsbj_str_1str
    CASE ebx, BUILTIN_JSON_COUNT_MATCHES, .Lsbj_i64_3str
    CASE ebx, BUILTIN_REGEX_TEST, .Lsbr_bool_2str
    CASE ebx, BUILTIN_REGEX_FIND, .Lsbr_optstr_2str
    CASE ebx, BUILTIN_REGEX_FIND_INDEX, .Lsbr_opti64_2str
    CASE ebx, BUILTIN_REGEX_COUNT, .Lsbr_i64_2str
    CASE ebx, BUILTIN_REGEX_FIND_ALL, .Lsbr_vecstr_2str
    CASE ebx, BUILTIN_REGEX_REPLACE, .Lsbr_str_3str
    CASE ebx, BUILTIN_REGEX_REPLACE_ALL, .Lsbr_str_3str
    CASE ebx, BUILTIN_REGEX_SPLIT, .Lsbr_vecstr_2str
    CASE ebx, BUILTIN_NET_SHUTDOWN, .Lsbn_posix_i64_2
    CASE ebx, BUILTIN_OS_CPU_COUNT, .Lsbo_now_ms
    CASE ebx, BUILTIN_OS_PLATFORM, .Lsbx_str_0
    CASE ebx, BUILTIN_OS_ARCH, .Lsbx_str_0
    CASE ebx, BUILTIN_OS_KILL, .Lsbn_posix_i64_2
    CASE ebx, BUILTIN_OS_TEMP_DIR, .Lsbx_str_0
    CASE ebx, BUILTIN_CRYPTO_SHA256, .Lsbj_str_1str
    CASE ebx, BUILTIN_CRYPTO_SHA256_B, .Lsbx_str_u8buf_i64
    CASE ebx, BUILTIN_CRYPTO_MD5, .Lsbj_str_1str
    CASE ebx, BUILTIN_CRYPTO_MD5_B, .Lsbx_str_u8buf_i64
    CASE ebx, BUILTIN_CRYPTO_HMAC256, .Lsbx_str_2str
    CASE ebx, BUILTIN_CRYPTO_RAND_B, .Lsbx_i64_mu8buf_i64
    CASE ebx, BUILTIN_ENC_B64_ENC, .Lsbj_str_1str
    CASE ebx, BUILTIN_ENC_B64_DEC, .Lsbx_optstr_1str
    CASE ebx, BUILTIN_ENC_HEX_ENC, .Lsbj_str_1str
    CASE ebx, BUILTIN_ENC_HEX_DEC, .Lsbx_optstr_1str
    CASE ebx, BUILTIN_TIME_NOW_NS, .Lsbo_now_ms
    CASE ebx, BUILTIN_TIME_UNIX_MS, .Lsbo_now_ms
    CASE ebx, BUILTIN_TIME_UNIX_SEC, .Lsbo_now_ms
    CASE ebx, BUILTIN_TIME_SLEEP_US, .Lsbo_exit
    CASE ebx, BUILTIN_RAND_SEED, .Lsbx_void_1i64
    CASE ebx, BUILTIN_RAND_U64, .Lsbx_u64_0
    CASE ebx, BUILTIN_RAND_I64, .Lsbx_i64_0
    CASE ebx, BUILTIN_RAND_RANGE, .Lsbx_i64_2
    CASE ebx, BUILTIN_RAND_F64, .Lsbm_const
    CASE ebx, BUILTIN_RAND_SECURE_U64, .Lsbx_u64_0_hosted
    CASE ebx, BUILTIN_PATH_JOIN, .Lsbx_str_2str
    CASE ebx, BUILTIN_PATH_BASENAME, .Lsbj_str_1str
    CASE ebx, BUILTIN_PATH_DIRNAME, .Lsbj_str_1str
    CASE ebx, BUILTIN_PATH_EXT, .Lsbj_str_1str
    SWITCH_END
    cmp ebx, BUILTIN_BITS_POPCOUNT;    jb .Lse_bi_chk_prod
    cmp ebx, BUILTIN_BITS_IS_POW2;     jbe .Lsbx_bits_ext
.Lse_bi_chk_prod:
    cmp ebx, BUILTIN_PROD_BASE;        jb .Lse_bi_chk_enc
    cmp ebx, BUILTIN_PROD_LAST;        jbe .Lsbx_prod_ext
.Lse_bi_chk_enc:
    cmp ebx, BUILTIN_ENC_B64U_DEC;     jb .Lse_arity_err_bi
    cmp ebx, BUILTIN_ENC_URL_DEC;      jbe .Lsbx_optstr_1str
    jmp .Lse_arity_err_bi

