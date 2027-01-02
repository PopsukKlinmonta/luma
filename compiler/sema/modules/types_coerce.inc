# compiler/sema/modules/types_coerce.inc — Type predicates, coercion, unify & arrays
# ty_is_int(edi=type) -> eax (1 for i8..u64)
.global ty_is_int
ty_is_int:
    cmp edi, TY_I64
    je .Ltii_yes
    cmp edi, TY_I8
    jb .Ltii_no
    cmp edi, TY_U64
    ja .Ltii_no
.Ltii_yes:
    mov eax, 1
    ret
.Ltii_no:
    xor eax, eax
    ret

# ty_is_float(edi=type) -> eax (1 for f32, f64)
.global ty_is_float
ty_is_float:
    xor eax, eax
    cmp edi, TY_F32
    je 1f
    cmp edi, TY_F64
    jne 2f
1:  mov eax, 1
2:  ret

# ty_can_widen(edi=from, esi=to) -> eax (1 if every `from` value fits in `to`)
.global ty_can_widen
ty_can_widen:
    cmp edi, esi
    je .Ltcw_yes
    cmp edi, TY_U64
    ja .Ltcw_no
    cmp esi, TY_U64
    ja .Ltcw_no
    cmp edi, TY_PTR
    je .Ltcw_no
    cmp esi, TY_PTR
    je .Ltcw_no
    lea rcx, [rip + g_ty_width]
    movzx eax, byte ptr [rcx + rdi]
    movzx edx, byte ptr [rcx + rsi]
    test eax, eax
    jz .Ltcw_no
    test edx, edx
    jz .Ltcw_no
    cmp eax, edx
    jae .Ltcw_no
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rdi], 0
    jne .Ltcw_yes                   # unsigned -> any wider integer
    cmp byte ptr [rcx + rsi], 0
    jne .Ltcw_no                    # signed -> unsigned loses negatives
.Ltcw_yes:
    mov eax, 1
    ret
.Ltcw_no:
    xor eax, eax
    ret

# ty_fits(rdi=value, esi=type, edx=literal flags) -> eax (1 if the value is in range)
.global ty_fits
ty_fits:
    test edx, FLAG_LIT_NEGBIG
    jnz .Ltf_no
    test edx, FLAG_LIT_BIG
    jz .Ltf_small
    cmp esi, TY_U64
    je .Ltf_yes
    jmp .Ltf_no
.Ltf_small:
    cmp esi, TY_U64
    jne .Ltf_signed
    test rdi, rdi
    jns .Ltf_yes
    jmp .Ltf_no
.Ltf_signed:
    cmp esi, TY_I64
    je .Ltf_yes
    cmp esi, TY_I8
    jb .Ltf_no
    cmp esi, TY_U32
    ja .Ltf_no
    lea rcx, [rip + g_ty_min]
    cmp rdi, qword ptr [rcx + rsi * 8]
    jl .Ltf_no
    lea rcx, [rip + g_ty_max]
    cmp rdi, qword ptr [rcx + rsi * 8]
    jg .Ltf_no
.Ltf_yes:
    mov eax, 1
    ret
.Ltf_no:
    xor eax, eax
    ret

# is_lit_node(rdi=node_idx) -> eax (1 if an integer or float literal)
is_lit_node:
    xor eax, eax
    cmp rdi, -1
    je .Lisl_ret
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 1f
    cmp ecx, NODE_FLOAT
    jne .Lisl_ret
1:  test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT
    setnz al
.Lisl_ret:
    ret

# Validate a default even when no call omits the argument. For an optional
# check only the payload here. The wrapper and its stack slot belong to the
# caller and are created by ordinary argument coercion on each literal copy.
# rdi = NODE_PARAM pointer
sema_check_default:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, qword ptr [rbx + NODE_OFF_A]
    dec r12
    mov rdi, r12
    call sema_expr
    mov edi, dword ptr [rbx + NODE_OFF_TYPE]
    call ty_opt_inner
    mov esi, dword ptr [rbx + NODE_OFF_TYPE]
    test eax, eax
    jz .Ldefault_coerce
    mov esi, eax
    mov rcx, r12
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_NULL
    je .Ldefault_done
.Ldefault_coerce:
    mov rdi, r12
    call sema_coerce
    cmp eax, -1
    jne .Ldefault_done
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_default_title]
    lea rcx, [rip + .Le_default_cause]
    lea r8, [rip + .Le_default_help]
    mov r9d, dword ptr [rbx + NODE_OFF_TOK]
    inc r9
    push 0
    call diag_report_tok
    add rsp, 8
.Ldefault_done:
    pop r12
    pop rbx
    ret

# sema_coerce(rdi=expr_idx, esi=target_type) -> eax
#   0 = ok (literals are retyped to the target), -1 = type mismatch (caller reports),
#   -2 = literal out of range (already reported as E0402)
sema_coerce:
    push rbx
    push r12
    cmp rdi, -1
    je .Lco_ok
    mov rbx, rdi
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov r12d, esi
    cmp dword ptr [rbx + NODE_OFF_TYPE], r12d
    je .Lco_ok
    # Contextual Result constructors: ok(v) and err(e)
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_RES_OK
    je .Lco_res_ctor
    cmp eax, NODE_RES_ERR
    je .Lco_res_ctor
    # Contextual `Vec.new()` / `Vec.zeroed(n)` / `Map.new()` / `Set.new()` constructor: adopt expected collection type
    cmp eax, NODE_CALL
    jne .Lco_not_vnew
    cmp dword ptr [rbx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    je 1f
    cmp dword ptr [rbx + NODE_OFF_SYM], BUILTIN_VEC_ZEROED
    jne .Lco_not_vnew
1:  cmp dword ptr [rbx + NODE_OFF_TYPE], TY_UNKNOWN
    jne .Lco_not_vnew
    movzx ecx, r12b
    cmp ecx, TY_VEC_BASE + 1
    jb .Lco_not_vnew
    cmp ecx, TY_SLICE_BASE
    jae .Lco_not_vnew
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov dword ptr [rbx + NODE_OFF_AUX], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov qword ptr [rbx + NODE_OFF_D], rax
    jmp .Lco_ok
.Lco_not_vnew:
    # Target is optional T? (scalar or aggregate Struct?/Enum?/Fn?): accept null or wrap inner T in-place
    push rdi
    mov edi, r12d
    call ty_opt_inner
    pop rdi
    test eax, eax
    jz .Lco_not_opt
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_NULL
    je .Lco_opt_null
    # Wrap inner expr in-place into NODE_OPT_WRAP
    push rdi                                # save expr_idx
    mov esi, eax
    call sema_coerce
    pop rdi                                 # expr_idx
    test eax, eax
    js .Lco_ret
    push rdi
    xor edi, edi
    xor esi, esi
    call node_alloc                         # rax = copy_idx, rdx = copy_ptr
    pop rcx                                 # expr_idx
    # Copy 64 bytes from rbx (orig) to rdx (copy)
    mov r8, qword ptr [rbx + 0];  mov qword ptr [rdx + 0],  r8
    mov r8, qword ptr [rbx + 8];  mov qword ptr [rdx + 8],  r8
    mov r8, qword ptr [rbx + 16]; mov qword ptr [rdx + 16], r8
    mov r8, qword ptr [rbx + 24]; mov qword ptr [rdx + 24], r8
    mov r8, qword ptr [rbx + 32]; mov qword ptr [rdx + 32], r8
    mov r8, qword ptr [rbx + 40]; mov qword ptr [rdx + 40], r8
    mov r8, qword ptr [rbx + 48]; mov qword ptr [rdx + 48], r8
    mov r8, qword ptr [rbx + 56]; mov qword ptr [rdx + 56], r8
    mov dword ptr [rdx + NODE_OFF_NEXT], -1
    # Turn original node rbx into NODE_OPT_WRAP (preserving NODE_OFF_NEXT & NODE_OFF_TOK)
    mov dword ptr [rbx + NODE_OFF_KIND], NODE_OPT_WRAP
    mov dword ptr [rbx + NODE_OFF_FLAGS], 0
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_opt_null:
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_res_ctor:
    cmp r12d, TY_RES_BASE
    jb .Lco_bad
    cmp r12d, TY_STRUCT_BASE
    jae .Lco_bad
    mov ecx, r12d
    sub ecx, TY_RES_BASE
    shl rcx, RES_SHIFT
    lea rdx, [rip + g_results]
    mov esi, dword ptr [rdx + rcx + RES_OFF_OK_TY]
    cmp eax, NODE_RES_OK
    je 2f
    mov esi, dword ptr [rdx + rcx + RES_OFF_ERR_TY]
2:  mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_coerce
    test eax, eax
    js .Lco_ret
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    mov edi, r12d
    call sema_alloc_temp_var
    mov dword ptr [rbx + NODE_OFF_SYM], eax
    jmp .Lco_ok
.Lco_not_opt:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_FLOAT
    jne 1f
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lco_bad
    cmp r12d, TY_F64
    je .Lco_ok
    cmp r12d, TY_F32
    jne .Lco_bad
    # Exact single-rounded decimal-to-f32 conversion (#609) and f32 overflow check (#691)
    mov rcx, qword ptr [rbx + NODE_OFF_A]
    mov rdx, rcx
    shr rcx, 63
    shl ecx, 31                             # ecx = f32 sign bit (0 or 0x80000000)
    shl rdx, 1
    jz .Lco_f32_store_zero                  # +/-0.0, underflow, or already-errored f64 overflow
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    test eax, eax
    js .Lco_f32_fallback
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_FLOAT
    jne .Lco_f32_fallback
    push rcx                                # preserve sign bit across call
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_parse_f32_exact               # eax = IEEE-754 f32 magnitude bits (0x7F800000 on overflow)
    pop rcx
    jmp .Lco_f32_chk_ovf
.Lco_f32_fallback:
    movq xmm0, qword ptr [rbx + NODE_OFF_A]
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    and eax, 0x7FFFFFFF
.Lco_f32_chk_ovf:
    cmp eax, 0x7F800000
    je .Lco_f32_ovf
    or eax, ecx
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov dword ptr [rbx + NODE_OFF_TYPE], TY_F32
    jmp .Lco_ok
.Lco_f32_store_zero:
    mov eax, ecx
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov dword ptr [rbx + NODE_OFF_TYPE], TY_F32
    jmp .Lco_ok
.Lco_f32_ovf:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_f32_ovf_code]
    lea rdx, [rip + .Le_f32_ovf_title]
    lea rcx, [rip + .Le_f32_ovf_cause]
    lea r8, [rip + .Le_f32_ovf_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, -2
    jmp .Lco_ret
1:  cmp dword ptr [rbx + NODE_OFF_KIND], NODE_INT
    jne .Lco_widen
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT
    jz .Lco_widen
    mov edi, r12d
    call ty_is_int
    test eax, eax
    jz .Lco_bad
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, r12d
    mov edx, dword ptr [rbx + NODE_OFF_FLAGS]
    call ty_fits
    test eax, eax
    jz .Lco_range
    mov dword ptr [rbx + NODE_OFF_TYPE], r12d
    jmp .Lco_ok
.Lco_range:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_lit_code]
    lea rdx, [rip + .Le_lit_title]
    lea rcx, [rip + .Le_lit_cause]
    lea r8, [rip + .Le_lit_help]
    xor r9d, r9d
    call diag_report_fn
    mov eax, -2
    jmp .Lco_ret
.Lco_widen:
    mov edi, dword ptr [rbx + NODE_OFF_TYPE]
    mov esi, r12d
    call ty_can_widen
    test eax, eax
    jz .Lco_bad
    mov rdi, rbx
    mov esi, r12d
    call sema_widen_word_pair
    jmp .Lco_ok
.Lco_bad:
    mov eax, -1
    jmp .Lco_ret
.Lco_ok:
    xor eax, eax
.Lco_ret:
    pop r12
    pop rbx
    ret

# A 32-bit target needs both a sign/zero extension and the extra argument
# slot when a narrow expression is widened to a register pair. Reuse the
# explicit cast path so expression evaluation still uses the original type.
# rdi = expression node pointer, esi = wider type
sema_widen_word_pair:
    cmp esi, TY_I64
    je 1f
    cmp esi, TY_U64
    jne 3f
1:  mov eax, dword ptr [rip + g_target]
    cmp eax, TARGET_RISCV32
    je 2f
    cmp eax, TARGET_LINUX_X86
    je 2f
    cmp eax, TARGET_WINDOWS_X86
    je 2f
    cmp eax, TARGET_LINUX_ARM32
    je 2f
    cmp eax, TARGET_WINDOWS_ARM32
    jne 3f
2:  push rbx
    mov rbx, rdi
    push rsi
    xor edi, edi
    xor esi, esi
    call node_alloc
    mov rsi, rbx
    mov rdi, rdx
    mov ecx, 8
    rep movsq
    mov dword ptr [rdx + NODE_OFF_NEXT], -1
    pop rsi
    mov ecx, dword ptr [rbx + NODE_OFF_TYPE]
    mov dword ptr [rbx + NODE_OFF_AUX], ecx
    mov dword ptr [rbx + NODE_OFF_KIND], NODE_CAST
    mov dword ptr [rbx + NODE_OFF_FLAGS], 0
    mov dword ptr [rbx + NODE_OFF_TYPE], esi
    mov dword ptr [rbx + NODE_OFF_EXTRA], esi
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov dword ptr [rbx + NODE_OFF_SYM], -1
    pop rbx
3:  ret

# sema_unify(rdi=a_idx, rsi=b_idx, edx=a_type, ecx=b_type) -> eax (common type or -1)
sema_unify:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    mov r15d, ecx
    mov rdi, r12
    call is_lit_node
    mov ebx, eax
    mov rdi, r13
    call is_lit_node
    test ebx, ebx
    jz .Lsu_a_typed
    test eax, eax
    jnz .Lsu_both_lit
    # literal op typed -> literal takes the other side's type
    mov rdi, r12
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    je .Lsu_fail
    mov eax, r15d
    jmp .Lsu_ret
.Lsu_a_typed:
    test eax, eax
    jz .Lsu_no_lit
    mov rdi, r13
    mov esi, r14d
    call sema_coerce
    cmp eax, -1
    je .Lsu_fail
    mov eax, r14d
    jmp .Lsu_ret
.Lsu_both_lit:
    cmp r14d, TY_F64
    je .Lsu_bl_flt
    cmp r15d, TY_F64
    je .Lsu_fail
    cmp r14d, TY_F32
    je .Lsu_bl_flt
    cmp r15d, TY_F32
    je .Lsu_fail
    mov eax, TY_I64
    cmp r14d, TY_U64
    je .Lsu_bl_u64
    cmp r15d, TY_U64
    jne .Lsu_ret
.Lsu_bl_u64:
    mov rdi, r12
    mov esi, TY_U64
    call sema_coerce
    mov rdi, r13
    mov esi, TY_U64
    call sema_coerce
    mov eax, TY_U64
    jmp .Lsu_ret
.Lsu_bl_flt:
    cmp r15d, TY_F64
    je 1f
    cmp r15d, TY_F32
    jne .Lsu_fail
1:  mov eax, TY_F64
    jmp .Lsu_ret
.Lsu_no_lit:
    mov eax, r14d
    cmp r14d, r15d
    je .Lsu_ret
    mov edi, r14d
    mov esi, r15d
    call ty_can_widen
    test eax, eax
    jz .Lsu_try_rev
    mov rdi, r12
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov esi, r15d
    call sema_widen_word_pair
    mov eax, r15d
    jmp .Lsu_ret
.Lsu_try_rev:
    mov edi, r15d
    mov esi, r14d
    call ty_can_widen
    test eax, eax
    jz .Lsu_fail
    mov rdi, r13
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov esi, r14d
    call sema_widen_word_pair
    mov eax, r14d
    jmp .Lsu_ret
.Lsu_fail:
    mov eax, -1
.Lsu_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_var_ref(rdi=node_ptr) -> rax = var ptr for the node's identifier token, or 0 after
# reporting E0301. Also enforces that `unsafe let` variables are only used inside unsafe code.
sema_var_ref:
    push rbx
    push r12
    mov r12, rdi
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    jne .Lsvr_found
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    call diag_report_fn
    xor eax, eax
    jmp .Lsvr_ret
.Lsvr_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    SEM_LSP_USE r12, rbx, VAR_OFF_DEF_TOK
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsvr_ok
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lsvr_ok
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_var_title]
    lea rcx, [rip + .Le_unsafe_var_cause]
    lea r8, [rip + .Le_unsafe_var_help]
    call diag_report_fn
.Lsvr_ok:
    mov rax, rbx
.Lsvr_ret:
    pop r12
    pop rbx
    ret

# sema_index_expr(rdi=node_ptr with AUX = array/slice type, A = index expr)
# The index must be an integer; a constant index into an array is checked at compile time (E0403).
sema_index_expr:
    push rbx
    push r12
    mov r12, rdi
    call sema_expr_a
    mov edi, eax
    call ty_is_int
    test eax, eax
    jnz .Lsie_int
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_idx_type_title]
    lea rcx, [rip + .Le_idx_type_cause]
    lea r8, [rip + .Le_idx_type_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lsie_ret
.Lsie_int:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE
    jb .Lsie_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call is_lit_node
    test eax, eax
    jz .Lsie_ret
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_LIT_BIG
    jnz .Lsie_oob
    mov rdx, qword ptr [rbx + NODE_OFF_A]
    test rdx, rdx
    js .Lsie_oob
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    shr ecx, 16
    cmp rdx, rcx
    jl .Lsie_ret
.Lsie_oob:
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_oob_code]
    lea rdx, [rip + .Le_oob_title]
    lea rcx, [rip + .Le_oob_cause]
    lea r8, [rip + .Le_oob_help]
    xor r9d, r9d
    call diag_report_fn
.Lsie_ret:
    pop r12
    pop rbx
    ret

# sema_array_lit(rdi=lit_idx, esi=declared type or TY_UNKNOWN) -> eax (array type, or -1 on mismatch)
sema_array_lit:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]  # element count
    cmp r14d, 1
    jl .Lsal_len_err
    cmp r14d, 65535
    jg .Lsal_len_err

    mov r15d, TY_UNKNOWN                        # element type
    cmp r13d, TY_UNKNOWN
    je .Lsal_elems
    movzx eax, r13b
    cmp eax, TY_ARRAY_BASE
    jb .Lsal_mismatch
    cmp eax, TY_ARRAY_BASE + 16
    jae .Lsal_mismatch
    mov r15d, r13d
    and r15d, 15
    mov eax, r13d
    shr eax, 16
    cmp eax, r14d
    je .Lsal_elems
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrlen_title]
    lea rcx, [rip + .Le_arrlen_cause]
    lea r8, [rip + .Le_arrlen_help]
    xor r9d, r9d
    call diag_report_fn
    jmp .Lsal_mismatch_reported

.Lsal_elems:
    # Check every element; an untyped literal list defaults to i64
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsal_e1:
    cmp rbx, -1
    je .Lsal_e1_done
    mov rdi, rbx
    call sema_expr
    cmp r15d, TY_UNKNOWN
    jne .Lsal_e1_next
    push rax
    mov rdi, rbx
    call is_lit_node
    mov ecx, eax
    pop rax
    test ecx, ecx
    jnz .Lsal_e1_next
    mov r15d, eax
.Lsal_e1_next:
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsal_e1
.Lsal_e1_done:
    cmp r15d, TY_UNKNOWN
    jne .Lsal_have_elem
    mov r15d, TY_I64
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lsal_have_elem
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Lsal_have_elem
    mov r15d, TY_F64
.Lsal_have_elem:
    cmp r15d, TY_VOID
    je .Lsal_elem_err
    cmp r15d, TY_PTR
    je .Lsal_elem_err
    cmp r15d, TY_F64
    ja .Lsal_elem_err
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsal_e2:
    cmp rbx, -1
    je .Lsal_ok
    mov rdi, rbx
    mov esi, r15d
    call sema_coerce
    cmp eax, -1
    jne .Lsal_e2_next
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    call diag_report_fn
.Lsal_e2_next:
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsal_e2
.Lsal_ok:
    mov eax, r14d
    shl eax, 16
    lea ecx, [r15 + TY_ARRAY_BASE]
    or eax, ecx
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lsal_ret
.Lsal_elem_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_elem_title]
    lea rcx, [rip + .Le_elem_cause]
    lea r8, [rip + .Le_elem_help]
    xor r9d, r9d
    call diag_report_fn
    mov r15d, TY_I64
    jmp .Lsal_ok
.Lsal_len_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrcount_title]
    lea rcx, [rip + .Le_arrcount_cause]
    lea r8, [rip + .Le_arrcount_help]
    xor r9d, r9d
    call diag_report_fn
    mov r14d, 1
    mov dword ptr [r12 + NODE_OFF_EXTRA], 1
    jmp .Lsal_elems
.Lsal_mismatch_reported:
    mov eax, r13d
    jmp .Lsal_ret
.Lsal_mismatch:
    mov eax, -1
.Lsal_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_slice_arg(rdi=arg_idx, esi=slice parameter type): the argument must be an array or slice
# variable with the same element type; `mut [T]` additionally needs a `let mut` array or a mut slice.
sema_slice_arg:
    push rbx
    push r12
    push r13
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IDENT
    je 5f
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_SLICE_EXPR
    jne .Lssa_bad
5:  mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    movzx ecx, al
    cmp ecx, TY_VEC_BASE + 1
    jb .Lssa_bad
    cmp ecx, TY_MAP
    jb 10f
    cmp ecx, TY_SLICE_BASE
    jb .Lssa_bad
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Lssa_bad
10: mov edx, eax
    and edx, 15
    mov r8d, r13d
    and r8d, 15
    cmp edx, r8d
    jne .Lssa_bad
    cmp r13d, TY_MSLICE_BASE
    jb .Lssa_ok
    # mutable slice parameter
    cmp ecx, TY_SLICE_BASE
    jb .Lssa_chk_mut_var                    # Vec<T> -> T[] requires mutable Vec
    cmp ecx, TY_ARRAY_BASE
    jb .Lssa_slice_src
.Lssa_chk_mut_var:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lssa_ok
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lssa_ok
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    jmp .Lssa_immut
.Lssa_slice_src:
    cmp ecx, TY_MSLICE_BASE
    jae .Lssa_ok
    xor r9d, r9d
.Lssa_immut:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_mutarg_title]
    lea rcx, [rip + .Le_mutarg_cause]
    lea r8, [rip + .Le_mutarg_help]
    call diag_report_fn
    jmp .Lssa_ok
.Lssa_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_slicearg_title]
    lea rcx, [rip + .Le_slicearg_cause]
    lea r8, [rip + .Le_slicearg_help]
    xor r9d, r9d
    call diag_report_fn
.Lssa_ok:
    pop r13
    pop r12
    pop rbx
    ret

# ============================================================================
# Exact IEEE-754 Round-to-Nearest-Even Decimal-to-f32 Converter (#609, #691)
# sema_parse_f32_exact(rdi=src_ptr, rsi=len) -> eax=ieee754_u32_bits (0x7F800000 on overflow)
# Uses two 64-limb (2048-bit) stack big-ints N and M (zero heap, zero tables).
# ============================================================================
.Lsf32_mul_add:
    xor r8d, r8d                    # i = 0
    mov r9, rcx                     # carry = add_u32
1:  cmp r8, rsi
    jae 2f
    mov eax, dword ptr [rdi + r8 * 4]
    imul rax, rdx
    add rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 32
    mov r9, rax
    inc r8
    jmp 1b
2:  test r9, r9
    jz 3f
    cmp rsi, 64
    jae 3f
    mov dword ptr [rdi + rsi * 4], r9d
    inc rsi
3:  mov rax, rsi
    ret

.Lsf32_shl:
    test rsi, rsi
    jz 9f
    test rdx, rdx
    jz 9f
    mov r8, rdx
    shr r8, 5                       # word_shift
    and edx, 31                     # bit_shift (0..31)
    test r8, r8
    jz 3f
    mov r9, rsi
    dec r9                          # i = len - 1
1:  mov r10, r9
    add r10, r8
    cmp r10, 64
    jae 2f
    mov eax, dword ptr [rdi + r9 * 4]
    mov dword ptr [rdi + r10 * 4], eax
2:  dec r9
    jns 1b
    xor r9d, r9d
21: cmp r9, r8
    jae 22f
    cmp r9, 64
    jae 22f
    mov dword ptr [rdi + r9 * 4], 0
    inc r9
    jmp 21b
22: add rsi, r8
    cmp rsi, 64
    jbe 3f
    mov rsi, 64
3:  test edx, edx
    jz 9f
    xor r8d, r8d                    # i = 0
    xor r9d, r9d                    # carry = 0
    mov ecx, edx
4:  cmp r8, rsi
    jae 5f
    mov eax, dword ptr [rdi + r8 * 4]
    shl rax, cl
    or rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 32
    mov r9, rax
    inc r8
    jmp 4b
5:  test r9, r9
    jz 9f
    cmp rsi, 64
    jae 9f
    mov dword ptr [rdi + rsi * 4], r9d
    inc rsi
9:  mov rax, rsi
    ret

.Lsf32_cmp:
    cmp rsi, rcx
    ja 1f
    jb 2f
    test rsi, rsi
    jz 3f
    mov r8, rsi
    dec r8
4:  mov eax, dword ptr [rdi + r8 * 4]
    mov r9d, dword ptr [rdx + r8 * 4]
    cmp eax, r9d
    ja 1f
    jb 2f
    dec r8
    jns 4b
3:  xor eax, eax
    ret
1:  mov eax, 1
    ret
2:  mov eax, -1
    ret

.Lsf32_cmp_2n_m:
    mov r8, rsi                     # nlen2 = nlen
    test rsi, rsi
    jz 10f
    mov eax, dword ptr [rdi + rsi * 4 - 4]
    shr eax, 31
    add r8, rax
10: cmp r8, rcx
    ja 1f
    jb 2f
    test rcx, rcx
    jz 3f
    mov r9, rcx
    dec r9                          # i = mlen - 1
4:  xor eax, eax
    cmp r9, rsi
    jae 5f
    mov eax, dword ptr [rdi + r9 * 4]
    shl eax, 1
5:  test r9, r9
    jz 6f
    mov r10d, dword ptr [rdi + r9 * 4 - 4]
    shr r10d, 31
    or eax, r10d
6:  mov r11d, dword ptr [rdx + r9 * 4]
    cmp eax, r11d
    ja 1f
    jb 2f
    dec r9
    jns 4b
3:  xor eax, eax
    ret
1:  mov eax, 1
    ret
2:  mov eax, -1
    ret

.Lsf32_sub:
    xor r8d, r8d                    # i = 0
    xor r9d, r9d                    # borrow = 0
1:  cmp r8, rsi
    jae 3f
    mov eax, dword ptr [rdi + r8 * 4]
    xor r10d, r10d
    cmp r8, rcx
    jae 2f
    mov r10d, dword ptr [rdx + r8 * 4]
2:  sub rax, r10
    sub rax, r9
    mov dword ptr [rdi + r8 * 4], eax
    shr rax, 63
    mov r9, rax
    inc r8
    jmp 1b
3:  test rsi, rsi
    jz 4f
    cmp dword ptr [rdi + rsi * 4 - 4], 0
    jne 4f
    dec rsi
    jmp 3b
4:  mov rax, rsi
    ret

.Lsf32_bitlen:
    test rsi, rsi
    jz 1f
    mov eax, dword ptr [rdi + rsi * 4 - 4]
    bsr eax, eax
    inc eax
    lea rcx, [rsi - 1]
    shl rcx, 5
    add rax, rcx
    ret
1:  xor eax, eax
    ret

.Lsf32_mul_pow10:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov rbx, rsi
    mov r13, rdx
1:  cmp r13, 9
    jb 2f
    mov rdi, r12
    mov rsi, rbx
    mov edx, 1000000000
    xor ecx, ecx
    call .Lsf32_mul_add
    mov rbx, rax
    sub r13, 9
    jmp 1b
2:  test r13, r13
    jz 3f
    mov rdi, r12
    mov rsi, rbx
    mov edx, 10
    xor ecx, ecx
    call .Lsf32_mul_add
    mov rbx, rax
    dec r13
    jmp 2b
3:  mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

sema_parse_f32_exact:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 552                    # [rbp-296..-41]=N[64], [rbp-552..-297]=M[64], locals at [rbp-576..-553]
    mov r12, rdi                    # src ptr
    mov r13, rsi                    # len
    xor ebx, ebx                    # idx = 0
    xor r14d, r14d                  # sig_count = 0
    xor r15d, r15d                  # e10 = 0 (signed)
    mov qword ptr [rbp - 560], 0    # nlen = 0
    mov dword ptr [rbp - 572], 0    # in_frac = 0
    mov dword ptr [rbp - 576], 0    # trunc_sticky = 0

.Lsf32_scan:
    cmp rbx, r13
    jae .Lsf32_after_exp
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '_'
    je .Lsf32_scan_nx
    cmp al, '.'
    jne 1f
    mov dword ptr [rbp - 572], 1
    jmp .Lsf32_scan_nx
1:  cmp al, 'e'
    je .Lsf32_exp
    cmp al, 'E'
    je .Lsf32_exp
    cmp al, '0'
    jb .Lsf32_after_exp
    cmp al, '9'
    ja .Lsf32_after_exp
    sub eax, '0'
    test r14d, r14d
    jnz 2f
    test eax, eax
    jnz 2f
    cmp dword ptr [rbp - 572], 0
    je .Lsf32_scan_nx
    dec r15
    jmp .Lsf32_scan_nx
2:  cmp r14d, 256
    jae 3f
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov edx, 10
    mov ecx, eax
    call .Lsf32_mul_add
    mov qword ptr [rbp - 560], rax
    inc r14d
    cmp dword ptr [rbp - 572], 0
    je .Lsf32_scan_nx
    dec r15
    jmp .Lsf32_scan_nx
3:  cmp dword ptr [rbp - 572], 0
    jne 4f
    inc r15
4:  test eax, eax
    jz .Lsf32_scan_nx
    mov dword ptr [rbp - 576], 1
.Lsf32_scan_nx:
    inc rbx
    jmp .Lsf32_scan

.Lsf32_exp:
    inc rbx
    xor ecx, ecx                    # exp_neg
    xor edx, edx                    # exp_mag
    cmp rbx, r13
    jae .Lsf32_after_exp
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '+'
    je 1f
    cmp al, '-'
    jne 2f
    mov ecx, 1
1:  inc rbx
2:  cmp rbx, r13
    jae 3f
    movzx eax, byte ptr [r12 + rbx]
    cmp al, '_'
    je 21f
    cmp al, '0'
    jb 3f
    cmp al, '9'
    ja 3f
    sub eax, '0'
    cmp edx, 100000
    jae 21f
    imul edx, edx, 10
    add edx, eax
21: inc rbx
    jmp 2b
3:  test ecx, ecx
    jz 4f
    sub r15, rdx
    jmp .Lsf32_after_exp
4:  add r15, rdx

.Lsf32_after_exp:
    test r14d, r14d
    jz .Lsf32_ret_zero
    cmp dword ptr [rbp - 576], 0
    je 1f
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov edx, 10
    mov ecx, 1
    call .Lsf32_mul_add
    mov qword ptr [rbp - 560], rax
    dec r15
    inc r14d
1:  # e_sci = e10 + sig_count - 1
    lea rax, [r15 + r14 - 1]
    cmp rax, 39
    jg .Lsf32_ret_inf
    cmp rax, -47
    jl .Lsf32_ret_zero

    # M = 1
    mov dword ptr [rbp - 552], 1
    mov qword ptr [rbp - 568], 1

    # Apply 10^e10 to N (if e10 > 0) or M (if e10 < 0)
    test r15, r15
    jz .Lsf32_scale2
    js 2f
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov rdx, r15
    call .Lsf32_mul_pow10
    mov qword ptr [rbp - 560], rax
    jmp .Lsf32_scale2
2:  neg r15
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 568]
    mov rdx, r15
    call .Lsf32_mul_pow10
    mov qword ptr [rbp - 568], rax

.Lsf32_scale2:
    # e2_hi = bitlen(N) - bitlen(M), clamped to >= -125 (f32 emin + 1)
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    call .Lsf32_bitlen
    mov rbx, rax
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 568]
    call .Lsf32_bitlen
    sub rbx, rax                    # rbx = e2_hi
    cmp rbx, -125
    jge 1f
    mov rbx, -125
1:  test rbx, rbx
    jz .Lsf32_norm1
    js 2f
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 568]
    mov rdx, rbx
    call .Lsf32_shl
    mov qword ptr [rbp - 568], rax
    jmp .Lsf32_norm1
2:  lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov rdx, rbx
    neg rdx
    call .Lsf32_shl
    mov qword ptr [rbp - 560], rax

.Lsf32_norm1:
    # While N >= M: M <<= 1; e2_hi++
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    lea rdx, [rbp - 552]
    mov rcx, qword ptr [rbp - 568]
    call .Lsf32_cmp
    test eax, eax
    js .Lsf32_norm2
    lea rdi, [rbp - 552]
    mov rsi, qword ptr [rbp - 568]
    mov edx, 1
    call .Lsf32_shl
    mov qword ptr [rbp - 568], rax
    inc rbx
    jmp .Lsf32_norm1

.Lsf32_norm2:
    # While e2_hi > -125 and 2*N < M: N <<= 1; e2_hi--
    cmp rbx, -125
    jle .Lsf32_div
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    lea rdx, [rbp - 552]
    mov rcx, qword ptr [rbp - 568]
    call .Lsf32_cmp_2n_m
    test eax, eax
    jns .Lsf32_div
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov edx, 1
    call .Lsf32_shl
    mov qword ptr [rbp - 560], rax
    dec rbx
    jmp .Lsf32_norm2

.Lsf32_div:
    # Extract 24 bits of quotient q in r14
    xor r14d, r14d
    mov r15d, 24
.Lsf32_div_lp:
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov edx, 1
    call .Lsf32_shl
    mov qword ptr [rbp - 560], rax
    shl r14, 1
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    lea rdx, [rbp - 552]
    mov rcx, qword ptr [rbp - 568]
    call .Lsf32_cmp
    test eax, eax
    js 1f
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    lea rdx, [rbp - 552]
    mov rcx, qword ptr [rbp - 568]
    call .Lsf32_sub
    mov qword ptr [rbp - 560], rax
    or r14, 1
1:  dec r15d
    jnz .Lsf32_div_lp

    # Round to nearest, ties to even: compare 2*rem with M
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    mov edx, 1
    call .Lsf32_shl
    mov qword ptr [rbp - 560], rax
    lea rdi, [rbp - 296]
    mov rsi, qword ptr [rbp - 560]
    lea rdx, [rbp - 552]
    mov rcx, qword ptr [rbp - 568]
    call .Lsf32_cmp
    test eax, eax
    js .Lsf32_pack_ieee
    jg 2f
    test r14, 1
    jz .Lsf32_pack_ieee
2:  inc r14
    cmp r14, 0x1000000
    jne .Lsf32_pack_ieee
    shr r14, 1
    inc rbx

.Lsf32_pack_ieee:
    cmp r14, 0x800000
    jae 1f
    # Subnormal (biased exp = 0)
    mov eax, r14d
    jmp .Lsf32_ret
1:  add rbx, 126                    # biased exp = (e2_hi - 1) + 127
    cmp rbx, 255
    jge .Lsf32_ret_inf
    shl ebx, 23
    and r14d, 0x7FFFFF
    or r14d, ebx
    mov eax, r14d
    jmp .Lsf32_ret

.Lsf32_ret_zero:
    xor eax, eax
    jmp .Lsf32_ret
.Lsf32_ret_inf:
    mov eax, 0x7F800000
.Lsf32_ret:
    lea rsp, [rbp - 40]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

SEC_RODATA
.Le_f32_ovf_code:  .asciz "E0001"
.Le_f32_ovf_title: .asciz "float literal is too large"
.Le_f32_ovf_cause: .asciz "the literal overflows IEEE-754 f32 (largest finite value is 3.4028235e38)"
.Le_f32_ovf_help:  .asciz "use a smaller value, f32.MAX, or f64"
SEC_TEXT


