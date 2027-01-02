# compiler/frontend/parser/types.inc — Token helpers, types & string decoding

# peek_kind() -> eax (kind of token at p_pos)
peek_kind:
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret

# peek_kind_n(rdi=offset) -> eax
peek_kind_n:
    mov rax, qword ptr [rip + p_pos]
    add rax, rdi
    cmp rax, qword ptr [rip + g_tok_count]
    jae .Lpkn_eof
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov eax, dword ptr [rax + TOK_OFF_KIND]
    ret
.Lpkn_eof:
    xor eax, eax
    ret

# advance() -> eax (previous token index)
advance:
    mov rax, qword ptr [rip + p_pos]
.Ladv_current:
    mov rcx, rax
    inc rcx
    cmp rcx, qword ptr [rip + g_tok_count]
    jae .Ladv_ret
    mov qword ptr [rip + p_pos], rcx
.Ladv_ret:
    ret

# expect(edi=kind, rsi=expected_msg_cstr) -> eax (tok_idx or -1)
expect:
    mov rax, qword ptr [rip + p_pos]
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], edi
    je .Ladv_current
    # Emit rich E0002 diagnostic
    mov rdi, rax
    mov rdx, rsi
    lea rsi, [rip + .Lerr_p_code]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    xor r9d, r9d            # def_tok = 0
    push 0                  # used_fn = 0
    call diag_report_tok
    add rsp, 8
    mov eax, -1
    ret

# imp_find_ns_target(rdi=ptr, rsi=len, edx=cur_mod) -> eax (target_mod or -1)
# Scans g_imp_tab[g_mod_imp_start[cur_mod]..g_imp_count) for namespace imports
# (IMP_OFF_MOD == cur_mod && IMP_OFF_REMOTE == -1) matching (ptr, len).
.global imp_find_ns_target
imp_find_ns_target:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    cmp qword ptr [rip + g_imp_tab], 0
    je .Lifnt_none
    cmp r14, qword ptr [rip + g_mod_count]
    jae .Lifnt_none
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + r14 * 4]
.Lifnt_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lifnt_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    cmp dword ptr [rax + IMP_OFF_MOD], r14d
    jne .Lifnt_none
    cmp dword ptr [rax + IMP_OFF_REMOTE], -1
    jne .Lifnt_next
    mov ecx, dword ptr [rax + IMP_OFF_LOCAL]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp r13d, dword ptr [rcx + TOK_OFF_LEN]
    jne .Lifnt_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + TOK_OFF_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz .Lifnt_found
.Lifnt_next:
    inc rbx
    jmp .Lifnt_loop
.Lifnt_found:
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov eax, dword ptr [rax + IMP_OFF_TARGET]
    jmp .Lifnt_ret
.Lifnt_none:
    mov eax, -1
.Lifnt_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# gstruct_find_in_mod(rdi=ptr, rsi=len, edx=mod) -> eax (gsid or -1)
.global gstruct_find_in_mod
gstruct_find_in_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_gstruct_count]
    jae 2f
    mov rax, rbx
    shl rax, GSTRUCT_SHIFT
    lea r8, [rip + g_gstructs]
    cmp dword ptr [r8 + rax + 28], r14d
    jne 10f
    cmp r13d, dword ptr [r8 + rax + 8]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + 0]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
10: inc rbx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# gstruct_export_info(edi=gsid) -> eax (1 if exported else 0), edx (def_tok)
.global gstruct_export_info
gstruct_export_info:
    mov eax, edi
    shl rax, GSTRUCT_SHIFT
    lea rcx, [rip + g_gstructs]
    mov edx, dword ptr [rcx + rax + 12]     # def_tok
    mov r8d, dword ptr [rcx + rax + 28]     # mod
    shl r8, MOD_SHIFT
    lea r9, [rip + g_mod_tab]
    mov r9d, dword ptr [r9 + r8 + MOD_OFF_TOK0]
    add r9d, 2
    cmp edx, r9d
    jb 1f
    mov r8d, edx
    sub r8d, 2
    shl r8, TOK_SHIFT
    add r8, qword ptr [rip + g_toks]
    cmp dword ptr [r8 + TOK_OFF_KIND], TOK_EXPORT
    jne 1f
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# gstruct_find_mod(rdi=ptr, rsi=len, edx=mod) -> eax (gsid or -1)
# Searches cur_mod first, then ONLY named imports (IMP_OFF_REMOTE != -1) with exported check.
gstruct_find_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    call gstruct_find_in_mod
    cmp eax, -1
    jne 4f
    cmp qword ptr [rip + g_imp_tab], 0
    je 2f
    cmp r14, qword ptr [rip + g_mod_count]
    jae 2f
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + r14 * 4]
1:  cmp rbx, qword ptr [rip + g_imp_count]
    jae 2f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    cmp dword ptr [rax + IMP_OFF_MOD], r14d
    jne 2f
    cmp dword ptr [rax + IMP_OFF_REMOTE], -1
    je 10f
    mov ecx, dword ptr [rax + IMP_OFF_LOCAL]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp r13d, dword ptr [rcx + TOK_OFF_LEN]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + TOK_OFF_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jz 10f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov ecx, dword ptr [rax + IMP_OFF_REMOTE]
    mov edx, dword ptr [rax + IMP_OFF_TARGET]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    call gstruct_find_in_mod
    cmp eax, -1
    je 10f
    push rax
    mov edi, eax
    call gstruct_export_info
    pop rcx
    test eax, eax
    jz 10f
    mov eax, ecx
    jmp 4f
10: inc rbx
    jmp 1b
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# enum_find_in_mod(rdi=ptr, rsi=len, edx=mod) -> eax (enum_id or -1)
.global enum_find_in_mod
enum_find_in_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_enum_count]
    jae 2f
    mov rax, rbx
    shl rax, ENUM_SHIFT
    lea r8, [rip + g_enums]
    cmp dword ptr [r8 + rax + ENUM_OFF_MOD], r14d
    jne 10f
    cmp r13d, dword ptr [r8 + rax + ENUM_OFF_NAME_LEN]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + ENUM_OFF_NAME_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
10: inc rbx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# enum_find_mod(rdi=ptr, rsi=len, edx=mod) -> eax (enum_id or -1)
# First searches cur_mod, then ONLY named imports (IMP_OFF_REMOTE != -1) with exported check.
.global enum_find_mod
enum_find_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    call enum_find_in_mod
    cmp eax, -1
    jne 4f
    cmp qword ptr [rip + g_imp_tab], 0
    je 2f
    cmp r14, qword ptr [rip + g_mod_count]
    jae 2f
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + r14 * 4]
1:  cmp rbx, qword ptr [rip + g_imp_count]
    jae 2f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    cmp dword ptr [rax + IMP_OFF_MOD], r14d
    jne 2f
    cmp dword ptr [rax + IMP_OFF_REMOTE], -1
    je 10f
    mov ecx, dword ptr [rax + IMP_OFF_LOCAL]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp r13d, dword ptr [rcx + TOK_OFF_LEN]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + TOK_OFF_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jz 10f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov ecx, dword ptr [rax + IMP_OFF_REMOTE]
    mov edx, dword ptr [rax + IMP_OFF_TARGET]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    call enum_find_in_mod
    cmp eax, -1
    je 10f
    mov ecx, eax
    lea r9, [rip + g_enum_exported]
    cmp byte ptr [r9 + rcx], 0
    jne 4f
10: inc rbx
    jmp 1b
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# struct_find_in_mod(rdi=ptr, rsi=len, edx=mod) -> eax (struct_id or -1)
.global struct_find_in_mod
struct_find_in_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_struct_count]
    jae 2f
    mov rax, rbx
    shl rax, STRUCT_SHIFT
    lea r8, [rip + g_structs]
    mov ecx, dword ptr [r8 + rax + STRUCT_OFF_FLAGS]
    shr ecx, 16
    cmp ecx, r14d
    jne 10f
    cmp r13d, dword ptr [r8 + rax + STRUCT_OFF_NAME_LEN]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + STRUCT_OFF_NAME_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jnz 3f
10: inc rbx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# struct_find_mod(rdi=ptr, rsi=len, edx=mod) -> eax (struct_id or -1)
# First searches cur_mod, then ONLY named imports (IMP_OFF_REMOTE != -1) with exported check.
.global struct_find_mod
struct_find_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    call struct_find_in_mod
    cmp eax, -1
    jne 4f
    cmp qword ptr [rip + g_imp_tab], 0
    je 2f
    cmp r14, qword ptr [rip + g_mod_count]
    jae 2f
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + r14 * 4]
1:  cmp rbx, qword ptr [rip + g_imp_count]
    jae 2f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    cmp dword ptr [rax + IMP_OFF_MOD], r14d
    jne 2f
    cmp dword ptr [rax + IMP_OFF_REMOTE], -1
    je 10f
    mov ecx, dword ptr [rax + IMP_OFF_LOCAL]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp r13d, dword ptr [rcx + TOK_OFF_LEN]
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + TOK_OFF_PTR]
    mov ecx, r13d
    call slice_eq
    test eax, eax
    jz 10f
    mov rax, rbx
    shl rax, IMP_SHIFT
    add rax, qword ptr [rip + g_imp_tab]
    mov ecx, dword ptr [rax + IMP_OFF_REMOTE]
    mov edx, dword ptr [rax + IMP_OFF_TARGET]
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rcx + TOK_OFF_PTR]
    mov esi, dword ptr [rcx + TOK_OFF_LEN]
    call struct_find_in_mod
    cmp eax, -1
    je 10f
    mov ecx, eax
    lea r9, [rip + g_struct_exported]
    cmp byte ptr [r9 + rcx], 0
    jne 4f
10: inc rbx
    jmp 1b
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# type_from_slice(rdi=ptr, rsi=len) -> eax (type id, or -1 if not a type name; uses p_mod)
.global type_from_slice
type_from_slice:
    mov edx, dword ptr [rip + p_mod]
# type_from_slice_mod(rdi=ptr, rsi=len, edx=mod) -> eax (type id, or -1 if not a type name)
.global type_from_slice_mod
type_from_slice_mod:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14d, edx
    lea rbx, [rip + .Lty_tab]
.Ltfs_loop:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Ltfs_none
    mov rdi, r12
    mov rsi, r13
    call slice_eq_cstr
    test eax, eax
    jnz .Ltfs_found
    add rbx, 16
    jmp .Ltfs_loop
.Ltfs_found:
    mov eax, dword ptr [rbx + 8]
    jmp .Ltfs_ret
.Ltfs_none:
    mov rdi, r12
    mov rsi, r13
    mov edx, r14d
    call enum_find_mod
    cmp eax, -1
    je .Ltfs_try_struct
    add eax, TY_ENUM_BASE
    jmp .Ltfs_ret
.Ltfs_try_struct:
    mov rdi, r12
    mov rsi, r13
    mov edx, r14d
    call struct_find_mod
    cmp eax, -1
    je .Ltfs_ret
    add eax, TY_STRUCT_BASE
.Ltfs_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parse_type_name() -> eax (type id; TypeScript-style T, T[N], T[], readonly T[])
parse_type_name:
    cmp rsp, qword ptr [rip + g_parse_floor]
    jb .Lp_too_deep
    push rbx
    push r12
    call peek_kind
    cmp eax, TOK_LPAREN
    je .Lpt_fn_type
    cmp eax, TOK_READONLY
    je .Lpt_readonly
    cmp eax, TOK_IDENT
    jne .Lpt_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    # Namespace-qualified imported type: `ns.TypeName`
    push rdi
    push rsi
    call peek_kind
    cmp eax, TOK_DOT
    jne .Lpt_not_qual
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp + 0]
    mov edx, dword ptr [rip + p_mod]
    call imp_find_ns_target
    test eax, eax
    js .Lpt_not_qual
    add rsp, 16
    mov ebx, eax                            # target_mod
    call advance                            # consume '.'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpt_qual_err_ret
    mov r12d, eax                           # tok2
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    mov edx, ebx
    call struct_find_in_mod
    cmp eax, -1
    je .Lpt_qual_enum
    add rsp, 16
    mov ecx, eax
    lea r8, [rip + g_struct_exported]
    cmp byte ptr [r8 + rcx], 0
    je .Lpt_qual_struct_priv
    add eax, TY_STRUCT_BASE
    jmp .Lpt_after_base
.Lpt_qual_struct_priv:
    shl rcx, STRUCT_SHIFT
    lea r8, [rip + g_structs]
    mov r9d, dword ptr [r8 + rcx + STRUCT_OFF_DEF_TOK]
    jmp .Lpt_qual_priv
.Lpt_qual_enum:
    mov rdi, qword ptr [rsp + 8]
    mov rsi, qword ptr [rsp + 0]
    mov edx, ebx
    call enum_find_in_mod
    cmp eax, -1
    je .Lpt_qual_gstruct
    add rsp, 16
    mov ecx, eax
    lea r8, [rip + g_enum_exported]
    cmp byte ptr [r8 + rcx], 0
    je .Lpt_qual_enum_priv
    add eax, TY_ENUM_BASE
    jmp .Lpt_after_base
.Lpt_qual_enum_priv:
    shl rcx, ENUM_SHIFT
    lea r8, [rip + g_enums]
    mov r9d, dword ptr [r8 + rcx + ENUM_OFF_DEF_TOK]
    jmp .Lpt_qual_priv
.Lpt_qual_gstruct:
    pop rsi
    pop rdi
    mov edx, ebx
    call gstruct_find_in_mod
    cmp eax, -1
    je .Lpt_err_prev
    mov ebx, eax                            # gsid
    mov edi, eax
    call gstruct_export_info                # eax = 1 if exported, edx = def_tok
    test eax, eax
    jz .Lpt_qual_gstruct_priv
    mov eax, ebx
    jmp .Lpt_gstruct
.Lpt_qual_gstruct_priv:
    mov r9d, edx
.Lpt_qual_priv:
    inc r9d
    mov edi, r12d
    lea rsi, [rip + .Lerr_priv_ty_code]
    lea rdx, [rip + .Lerr_priv_ty_title]
    lea rcx, [rip + .Lerr_priv_ty_cause]
    lea r8, [rip + .Lerr_priv_ty_help]
    push 0
    call diag_report_tok
    add rsp, 8
.Lpt_qual_err_ret:
    mov eax, TY_I64
    jmp .Lpt_ret
.Lpt_not_qual:
    pop rsi
    pop rdi
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_result]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_result
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_vec]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_vec
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_map]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_map
    push rdi
    push rsi
    lea rdx, [rip + .Lstr_set]
    call slice_eq_cstr
    pop rsi
    pop rdi
    test eax, eax
    jnz .Lpt_set
    # Active generic type parameter? (e.g. T -> TY_TPARAM_FLAG | idx)
    push rdi
    push rsi
    call p_tparam_find
    pop rsi
    pop rdi
    cmp eax, -1
    je 10f
    or eax, TY_TPARAM_FLAG
    jmp .Lpt_after_base
10: push rdi
    push rsi
    call type_from_slice
    pop rsi
    pop rdi
    cmp eax, -1
    jne .Lpt_after_base
    # Generic struct instantiation: Pair<i64, str>
    mov edx, dword ptr [rip + p_mod]
    call gstruct_find_mod
    cmp eax, -1
    jne .Lpt_gstruct
.Lpt_err_prev:
    mov rdi, qword ptr [rip + p_pos]
    dec rdi                         # point diagnostic at the consumed bad type name without rewinding
    jmp .Lpt_err_at
.Lpt_err:
    mov rdi, qword ptr [rip + p_pos]
.Lpt_err_at:
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_type_help]
    call diag_report
    mov eax, TY_I64
.Lpt_ret:
    pop r12
    pop rbx
    ret

# Check for trailing `?` (optional T?), `[]` (mutable slice), or `[N]` (fixed array)
.Lpt_after_base:
    mov ebx, eax
    call peek_kind
    cmp eax, TOK_QUESTION
    je .Lpt_opt
    cmp eax, TOK_LBRACKET
    jne .Lpt_ret_base
    call pt_check_elem
    call advance                    # consume '['
    call peek_kind
    cmp eax, TOK_RBRACKET
    jne .Lpt_arr_len
    call advance                    # consume ']'
    test ebx, TY_TPARAM_FLAG
    jz 1f
    lea eax, [rbx + 0x300]          # T[] generic placeholder
    jmp .Lpt_ret
1:  lea eax, [rbx + TY_MSLICE_BASE] # T[] = mutable slice
    jmp .Lpt_ret
.Lpt_opt:
    # Allow optional on scalars, type params, structs, enums, and closures (`Point?`, `((i64) => i64)?`)
    test ebx, TY_TPARAM_FLAG
    jnz 2f
    cmp ebx, TY_F64
    jbe 1f
    cmp ebx, TY_STRUCT_BASE
    jb 1f
    cmp ebx, TY_NULL
    jb 2f
1:  call pt_check_elem
2:  call advance                    # consume '?'
    test ebx, TY_TPARAM_FLAG
    jz 3f
    lea eax, [rbx + 0x400]          # T? generic placeholder
    jmp .Lpt_ret
3:  mov edi, ebx
    call ty_make_opt
    jmp .Lpt_ret
.Lpt_gstruct:
    # Pair<A, B> -> instantiate concrete struct TY_STRUCT_BASE + sid
    mov ebx, eax                    # gsid
    sub rsp, 32                     # [rsp+0..15] = targs[4]
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_gs_err
    xor r12d, r12d                  # ntargs
1:  cmp r12d, 4
    jae .Lpt_gs_err
    call parse_type_name
    mov dword ptr [rsp + r12 * 4], eax
    inc r12d
    call peek_kind
    cmp eax, TOK_COMMA
    jne 2f
    call advance
    jmp 1b
2:  call expect_gt
    mov edi, ebx
    mov rsi, rsp
    mov edx, r12d
    call gstruct_instantiate
    add rsp, 32
    cmp eax, -1
    je .Lpt_err
    jmp .Lpt_after_base
.Lpt_gs_err:
    add rsp, 32
    jmp .Lpt_err
.Lpt_fn_type:
    # Function / closure type: `(T1, T2) => R` or `() => R` (full 32-bit param/ret types incl. T/Struct?/Vec<Struct>)
    call advance                    # consume '('
    sub rsp, 32                     # [rsp+0..15] = u32 ptypes[4]
    xor ebx, ebx                    # nparams
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpt_ft_close
.Lpt_ft_loop:
    call parse_type_name
    mov dword ptr [rsp + rbx * 4], eax
    inc ebx
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpt_ft_close
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpt_ft_close
    cmp ebx, 4
    jb .Lpt_ft_loop
    # 5th parameter type after 4: report one clear error and skip to matching ')' (#617)
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_lam_maxp]
    lea rcx, [rip + .Lerr_lam_maxp_cause]
    lea r8, [rip + .Lerr_lam_maxp_help]
    call diag_report
    mov ecx, 1
.Lpt_ft_skip:
    call peek_kind
    cmp eax, TOK_EOF; je .Lpt_ft_close
    cmp eax, TOK_LPAREN; jne 31f
    inc ecx; jmp 33f
31: cmp eax, TOK_RPAREN; jne 32f
    dec ecx
    jz .Lpt_ft_close
    jmp 33f
32: cmp ecx, 1; jne 33f
    cmp eax, TOK_SEMI; je .Lpt_ft_close
    cmp eax, TOK_RBRACE; je .Lpt_ft_close
33: push rcx; call advance; pop rcx
    jmp .Lpt_ft_skip
.Lpt_ft_close:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    cmp eax, -1; je .Lpt_ft_err
    # Parenthesized type `(T)` (e.g. `((i64) => i64)?`) when 1 element and not followed by `=>`
    cmp ebx, 1
    jne 1f
    call peek_kind
    cmp eax, TOK_FAT_ARROW
    je 1f
    mov eax, dword ptr [rsp]
    add rsp, 32
    jmp .Lpt_after_base
1:  mov edi, TOK_FAT_ARROW
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    cmp eax, -1; je .Lpt_ft_err
    call parse_type_name
    mov esi, eax                    # ret_ty
    mov edi, ebx                    # nparams
    mov rdx, rsp                    # &u32 ptypes
    call fntype_intern
    add rsp, 32
    cmp eax, -1
    je .Lpt_err
    jmp .Lpt_after_base
.Lpt_ft_err:
    add rsp, 32
    jmp .Lpt_err
.Lpt_result:
    # Result<T, E>
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax                    # ok_ty
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov r12d, eax                   # err_ty
    call expect_gt
    mov edi, ebx
    mov esi, r12d
    call result_intern
    cmp eax, -1
    jne .Lpt_ret
    jmp .Lpt_err
.Lpt_vec:
    # Vec<T> (supports scalars, str, structs, enums, closures, optionals, Results, and generic T)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_vec_elem
    call expect_gt
    test ebx, TY_TPARAM_FLAG
    jz 1f
    lea eax, [rbx + 0x100]          # Vec<T> generic placeholder
    jmp .Lpt_ret
1:  mov edi, ebx
    call ty_make_vec
    jmp .Lpt_ret

# pt_check_vec_elem(ebx=elem_ty): accepts scalars, str, type params, structs, enums, closures, T?, Result
pt_check_vec_elem:
    test ebx, TY_TPARAM_FLAG
    jnz 9f
    cmp ebx, TY_VOID; je 8f
    cmp ebx, TY_PTR;  je 8f
    cmp ebx, TY_F64;  jbe 9f
    cmp ebx, 65536;   jae 8f
    movzx eax, bl
    cmp eax, TY_OPT_BASE; jb 8f
    cmp eax, TY_NULL;     jb 9f
8:  jmp pt_check_elem
9:  ret
.Lpt_map:
    # Map<K, V> -> TY_MAP | (K << 16) | (V << 24)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_elem
    mov r12d, ebx                   # K
    mov edi, TOK_COMMA
    lea rsi, [rip + .Lerr_exp_comma]
    call expect
    call parse_type_name
    mov ebx, eax
    call pt_check_elem              # V in ebx
    call expect_gt
    shl r12d, 16
    shl ebx, 24
    mov eax, TY_MAP
    or eax, r12d
    or eax, ebx
    jmp .Lpt_ret
.Lpt_set:
    # Set<T> -> TY_SET | (T << 16)
    mov edi, TOK_LT
    lea rsi, [rip + .Lerr_exp_lt]
    call expect
    cmp eax, -1
    je .Lpt_err
    call parse_type_name
    mov ebx, eax
    call pt_check_elem
    call expect_gt
    shl ebx, 16
    mov eax, TY_SET
    or eax, ebx
    jmp .Lpt_ret
.Lpt_ret_base:
    mov eax, ebx
    jmp .Lpt_ret

# `readonly T[]`
.Lpt_readonly:
    call advance                    # consume 'readonly'
    call peek_kind
    cmp eax, TOK_IDENT
    jne .Lpt_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call p_tparam_find
    pop rsi
    pop rdi
    cmp eax, -1
    je 10f
    or eax, TY_TPARAM_FLAG
    jmp 1f
10: call type_from_slice
    cmp eax, -1
    jne 1f
    jmp .Lpt_err_prev
1:  mov ebx, eax
    call pt_check_elem
    mov edi, TOK_LBRACKET
    lea rsi, [rip + .Lerr_exp_lbrack]
    call expect
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    test ebx, TY_TPARAM_FLAG
    jz 2f
    lea eax, [rbx + 0x200]          # readonly T[] generic placeholder
    jmp .Lpt_ret
2:  lea eax, [rbx + TY_SLICE_BASE]  # readonly T[] = read-only slice
    jmp .Lpt_ret

# `T[N]` (after consuming `T` and `[`)
.Lpt_arr_len:
    # A fixed array uses all 16 high bits for its length. A type parameter
    # would overwrite the length before generic substitution.
    test ebx, TY_TPARAM_FLAG
    jz .Lpt_arr_count
    mov rdi, qword ptr [rip + p_pos]
    sub rdi, 2
    lea rdx, [rip + .Lerr_arr_generic]
    lea r8, [rip + .Lerr_arr_generic_help]
    call .Lpce_report
.Lpt_arr_count:
    call peek_kind
    cmp eax, TOK_INT
    jne .Lpt_len_err
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, qword ptr [rax + TOK_OFF_IVAL]
    cmp r12, 1
    jl .Lpt_len_err_prev
    cmp r12, 65535
    jg .Lpt_len_err_prev
    mov edi, TOK_RBRACKET
    lea rsi, [rip + .Lerr_exp_rbrack]
    call expect
    mov eax, r12d
    shl eax, 16
    lea ecx, [rbx + TY_ARRAY_BASE]
    or eax, ecx
    jmp .Lpt_ret
.Lpt_len_err_prev:
    dec qword ptr [rip + p_pos]
.Lpt_len_err:
    mov rdi, qword ptr [rip + p_pos]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_arr_len]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_arr_len_help]
    call diag_report
    lea eax, [rbx + TY_ARRAY_BASE]
    or eax, 0x10000
    jmp .Lpt_ret

# pt_check_elem(ebx = element type): array/slice elements must be integers, bool or str
pt_check_elem:
    test ebx, TY_TPARAM_FLAG
    jnz 1f
    cmp ebx, TY_VOID
    je .Lpce_bad
    cmp ebx, TY_PTR
    je .Lpce_bad
    cmp ebx, TY_F64
    ja .Lpce_bad
1:  ret
.Lpce_bad:
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rdx, [rip + .Lerr_arr_elem]
    lea r8, [rip + .Lerr_arr_elem_help]
.Lpce_report:
    lea rsi, [rip + .Lerr_p_code]
    lea rcx, [rip + .Lerr_p_cause]
    call diag_report
    mov ebx, TY_I64
    ret

# decode_string_tok(rdi=tok_idx) -> rax=decoded_ptr, rdx=decoded_len
decode_string_tok:
    push rbx
    push r12
    push r13
    push r14

    mov rbx, rdi
    shl rbx, TOK_SHIFT
    add rbx, qword ptr [rip + g_toks]
    mov r12, qword ptr [rbx + TOK_OFF_PTR]
    mov r13d, dword ptr [rbx + TOK_OFF_LEN]
    inc r12                 # skip opening ", `, or }
    sub r13, 2              # exclude opening + closing char
    mov eax, dword ptr [rbx + TOK_OFF_KIND]
    cmp eax, TOK_TPL_HEAD; je 1f
    cmp eax, TOK_TPL_MID;  jne 2f
1:  dec r13                 # exclude extra '$' before '{'
2:

    mov rdi, r13
    call str_pool_alloc
    mov r14, rax            # dst ptr

    xor ecx, ecx            # src idx
    xor edx, edx            # dst idx
.Lds_loop:
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, 92                          # '\\'
    jne .Lds_store
    inc rcx
    cmp rcx, r13
    jae .Lds_done
    movzx eax, byte ptr [r12 + rcx]
    cmp al, 'n';  je .Lds_n
    cmp al, 'r';  je .Lds_r
    cmp al, 't';  je .Lds_t
    cmp al, '0';  je .Lds_0
    cmp al, 'b';  je .Lds_b
    cmp al, 'f';  je .Lds_f
    cmp al, 'v';  je .Lds_v
    cmp al, 'e';  je .Lds_e
    cmp al, 'x';  je .Lds_x
    jmp .Lds_store
.Lds_n: mov al, 10; jmp .Lds_store
.Lds_r: mov al, 13; jmp .Lds_store
.Lds_t: mov al, 9;  jmp .Lds_store
.Lds_0: xor al, al; jmp .Lds_store
.Lds_b: mov al, 8;  jmp .Lds_store
.Lds_f: mov al, 12; jmp .Lds_store
.Lds_v: mov al, 11; jmp .Lds_store
.Lds_e: mov al, 27; jmp .Lds_store
.Lds_x:
    lea r8, [rcx + 2]
    cmp r8, r13
    jae .Lds_store
    movzx r9d, byte ptr [r12 + rcx + 1]
    call .Lds_hex_nib
    test r10d, r10d
    js .Lds_store
    mov r11d, r10d
    movzx r9d, byte ptr [r12 + rcx + 2]
    call .Lds_hex_nib
    test r10d, r10d
    js .Lds_store
    shl r11d, 4
    or r11d, r10d
    mov eax, r11d
    add rcx, 2
.Lds_store:
    mov byte ptr [r14 + rdx], al
    inc rcx
    inc rdx
    jmp .Lds_loop
.Lds_hex_nib:
    mov r10d, -1
    cmp r9d, '0'; jb 1f
    cmp r9d, '9'; ja 2f
    lea r10d, [r9d - '0']; ret
2:  cmp r9d, 'a'; jb 3f
    cmp r9d, 'f'; ja 1f
    lea r10d, [r9d - 'a' + 10]; ret
3:  cmp r9d, 'A'; jb 1f
    cmp r9d, 'F'; ja 1f
    lea r10d, [r9d - 'A' + 10]
1:  ret
.Lds_done:
    mov byte ptr [r14 + rdx], 0
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SEC_RODATA
.Lerr_priv_ty_code:  .asciz "E0103"
.Lerr_priv_ty_title: .asciz "type is not exported"
.Lerr_priv_ty_cause: .asciz "structs and enums are private to their file unless declared with 'export'"
.Lerr_priv_ty_help:  .asciz "add 'export' before 'struct' or 'enum' where the type is defined"
SEC_TEXT

