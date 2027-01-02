# compiler/frontend/parser/decls.inc — Imports, directives, enum, struct, impl, fn
#   import * as ns from "net";
#   import ns from "net";
parse_import:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call advance                            # 'import'
    mov r12, qword ptr [rip + g_imp_count]  # first entry of this import
    call peek_kind
    cmp eax, TOK_STAR
    je .Lpi_star
    cmp eax, TOK_IDENT
    je .Lpi_default
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpi_fail
    jmp .Lpi_name

# `import * as ns from "...";`
.Lpi_star:
    call advance                            # consume '*'
    mov edi, TOK_AS
    lea rsi, [rip + .Lerr_exp_as]
    call expect
    cmp eax, -1
    je .Lpi_fail
# `import ns from "...";`
.Lpi_default:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r13d, eax                           # local namespace name tok
    mov rax, qword ptr [rip + g_imp_count]
    cmp rax, IMP_MAX
    jb 1f
    mov edi, TOK_EOF
    lea rsi, [rip + .Lerr_imp_max]
    call expect
    jmp .Lpi_fail
1:  shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    add rax, rcx
    mov rcx, qword ptr [rip + p_mod]
    mov dword ptr [rax + IMP_OFF_MOD], ecx
    mov dword ptr [rax + IMP_OFF_LOCAL], r13d
    mov dword ptr [rax + IMP_OFF_REMOTE], -1 # -1 = namespace import
    mov dword ptr [rax + IMP_OFF_FN], -1
    inc qword ptr [rip + g_imp_count]
    jmp .Lpi_after_spec

.Lpi_name:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpi_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov ebx, eax                            # imported name
    mov r13d, eax                           # local name
    call peek_kind
    cmp eax, TOK_AS
    jne 1f
    call advance
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r13d, eax
1:  mov rax, qword ptr [rip + g_imp_count]
    cmp rax, IMP_MAX
    jb 1f
    mov edi, TOK_EOF
    lea rsi, [rip + .Lerr_imp_max]
    call expect
    jmp .Lpi_fail
1:
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    add rax, rcx
    mov rcx, qword ptr [rip + p_mod]
    mov dword ptr [rax + IMP_OFF_MOD], ecx
    mov dword ptr [rax + IMP_OFF_LOCAL], r13d
    mov dword ptr [rax + IMP_OFF_REMOTE], ebx
    mov dword ptr [rax + IMP_OFF_FN], -1
    inc qword ptr [rip + g_imp_count]
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpi_close
    call advance
    jmp .Lpi_name
.Lpi_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpi_fail
.Lpi_after_spec:
    call peek_kind                          # `from` is only a keyword here
    cmp eax, TOK_IDENT
    jne .Lpi_from
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_from]
    call slice_eq_cstr
    test eax, eax
    jz .Lpi_from
    call advance
    mov edi, TOK_STRING
    lea rsi, [rip + .Lerr_exp_path]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov r14d, eax                           # path token
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    cmp eax, -1
    je .Lpi_fail
    mov rax, r14
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    inc rsi
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    sub edx, 2
    mov rdi, qword ptr [rip + p_mod]
    call mod_import
    test rax, rax
    js .Lpi_missing
    mov rcx, r12                            # every name of this import comes from that module
    shl rcx, IMP_SHIFT
    mov rdx, qword ptr [rip + g_imp_tab]
    add rcx, rdx
    mov rdx, qword ptr [rip + g_imp_count]
    shl rdx, IMP_SHIFT
    mov r8, qword ptr [rip + g_imp_tab]
    add rdx, r8
2:  cmp rcx, rdx
    jae 3f
    mov dword ptr [rcx + IMP_OFF_TARGET], eax
    add rcx, 1 << IMP_SHIFT
    jmp 2b
3:  xor eax, eax
    jmp .Lpi_ret
.Lpi_missing:
    mov qword ptr [rip + g_imp_count], r12
    lea rdi, [rip + p_msg_buf]
    lea rsi, [rip + .Lerr_mod_cause]
    mov rdx, qword ptr [rip + g_mod_last_path]
    call cstr_concat
    mov rdi, r14
    lea rsi, [rip + .Lerr_mod_code]
    lea rdx, [rip + .Lerr_mod_title]
    lea rcx, [rip + p_msg_buf]
    lea r8, [rip + .Lerr_mod_help]
    cmp qword ptr [rip + g_pkg_error], 0
    je 1f
    lea rdx, [rip + .Lerr_pkg_title]
    mov rcx, qword ptr [rip + g_mod_last_path]
    mov r8, qword ptr [rip + g_pkg_error]
1:  cmp qword ptr [rip + g_mod_count], MOD_MAX
    jb 1f
    lea rdx, [rip + .Lerr_files_full]
    xor ecx, ecx
    xor r8d, r8d
1:
    call diag_report
    xor eax, eax
    jmp .Lpi_ret
.Lpi_from:
    mov edi, TOK_EOF                        # report "expected 'from'" at this token
    lea rsi, [rip + .Lerr_exp_from]
    call expect
.Lpi_fail:                                  # skip the rest of the import
    call peek_kind
    cmp eax, TOK_EOF
    je 1f
    call advance
    mov rcx, rax
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    cmp dword ptr [rcx + TOK_OFF_KIND], TOK_SEMI
    jne .Lpi_fail
1:  xor eax, eax
.Lpi_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parse_directive() -> rax (node idx)
parse_directive:
    push rbx
    push r12
    push r13
    call advance            # consume '@'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpd_err
    mov rbx, rax            # directive name tok idx
    mov r12, -1             # optional arg tok idx

    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpd_make
    call advance            # consume '('
    call advance            # consume arg token (string or ident)
    mov r12, rax
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

.Lpd_make:
    mov edi, NODE_DIRECTIVE
    mov esi, ebx
    call node_alloc
    mov qword ptr [rdx + NODE_OFF_A], r12
    jmp .Lpd_ret
.Lpd_err:
    mov rax, -1
.Lpd_ret:
    pop r13
    pop r12
    pop rbx
    ret

# parse_enum() -> eax (0 ok, -1 on error)
# Syntax: enum Name { Variant, Variant2(T0, T1), ... }
parse_enum:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24             # [rsp+0]=enum_id, [rsp+8]=vcount, [rsp+16]=max_fields

    call advance            # consume 'enum'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpe_err
    mov r12, rax            # enum name tok

    # Check duplicate enum name
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, r13
    mov rsi, r14
    call enum_find
    cmp eax, -1
    jne .Lpe_dup
    mov rdi, r13
    mov rsi, r14
    call struct_find
    cmp eax, -1
    jne .Lpe_dup

    mov rbx, qword ptr [rip + g_enum_count]
    cmp rbx, ENUM_MAX
    jb 88f
    lea rdx, [rip + .Lerr_enums_full]
    jmp .Lp_fatal
88:
    mov qword ptr [rsp + 0], rbx
    mov qword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 0

    mov r15, rbx
    shl r15, ENUM_SHIFT
    lea rax, [rip + g_enums]
    add r15, rax
    mov qword ptr [r15 + ENUM_OFF_NAME_PTR], r13
    mov dword ptr [r15 + ENUM_OFF_NAME_LEN], r14d
    mov dword ptr [r15 + ENUM_OFF_DEF_TOK], r12d
    mov rax, qword ptr [rip + g_evar_count]
    mov dword ptr [r15 + ENUM_OFF_VSTART], eax
    mov dword ptr [r15 + ENUM_OFF_VCOUNT], 0
    mov dword ptr [r15 + ENUM_OFF_MAX_FIELDS], 0
    mov rax, qword ptr [rip + p_mod]
    mov dword ptr [r15 + ENUM_OFF_MOD], eax
    inc qword ptr [rip + g_enum_count]

    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpe_err

.Lpe_vloop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpe_close
    cmp eax, TOK_EOF
    je .Lpe_close
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpe_err
    mov r12, rax            # variant name tok

    # Check duplicate variant name in this enum & variant limit (<= 64)
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov edi, dword ptr [rsp + 0]
    mov rsi, r13
    mov rdx, r14
    call enum_find_variant
    cmp eax, -1
    jne .Lpe_dup_var
    cmp qword ptr [rsp + 8], EVAR_MAX
    jb 88f
    lea rdx, [rip + .Lerr_evars_full]
    jmp .Lp_fatal
88:
    mov rax, qword ptr [rip + g_evar_count]
    cmp rax, EVAR_MAX
    jb 88f
    lea rdx, [rip + .Lerr_evars_full]
    jmp .Lp_fatal
88:

    # Populate EVAR entry
    mov rbx, rax
    inc qword ptr [rip + g_evar_count]
    shl rbx, EVAR_SHIFT
    lea rcx, [rip + g_evars]
    add rbx, rcx
    mov qword ptr [rbx + EVAR_OFF_NAME_PTR], r13
    mov dword ptr [rbx + EVAR_OFF_NAME_LEN], r14d
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [rbx + EVAR_OFF_TAG], eax
    mov dword ptr [rbx + EVAR_OFF_NFIELDS], 0
    mov dword ptr [rbx + EVAR_OFF_FTYPES], 0
    mov dword ptr [rbx + EVAR_OFF_DEF_TOK], r12d
    mov eax, dword ptr [rsp + 0]
    mov dword ptr [rbx + EVAR_OFF_ENUM], eax
    inc qword ptr [rsp + 8]
    mov eax, dword ptr [rsp + 8]
    mov dword ptr [r15 + ENUM_OFF_VCOUNT], eax

    # Optional payload types: Variant(T0, T1, ...)
    call peek_kind
    cmp eax, TOK_LPAREN
    jne .Lpe_after_v
    call advance            # consume '('
    xor r13d, r13d          # field count (0..4)
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpe_v_rparen
.Lpe_floop:
    call parse_type_name
    mov r14d, eax
    # Payload fields must be 8-byte scalars (ints, floats, bool, str, or unit enums)
    cmp r14d, TY_VOID; je .Lpe_bad_field
    cmp r14d, TY_PTR; je .Lpe_bad_field
    cmp r14d, TY_F64; jbe .Lpe_field_ok
    cmp r14d, TY_ENUM_BASE; jb .Lpe_bad_field
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jz .Lpe_field_ok
.Lpe_bad_field:
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    call diag_report
    mov r14d, TY_I64
.Lpe_field_ok:
    cmp r13d, 4
    jae .Lpe_too_many_fields
    mov byte ptr [rbx + EVAR_OFF_FTYPES + r13], r14b
    inc r13d
    jmp .Lpe_fnext
.Lpe_too_many_fields:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_maxf]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    call diag_report
.Lpe_fnext:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpe_v_rparen
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpe_v_rparen
    jmp .Lpe_floop
.Lpe_v_rparen:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    mov dword ptr [rbx + EVAR_OFF_NFIELDS], r13d
    cmp r13, qword ptr [rsp + 16]
    jbe .Lpe_after_v
    mov qword ptr [rsp + 16], r13
    mov dword ptr [r15 + ENUM_OFF_MAX_FIELDS], r13d

.Lpe_after_v:
    call peek_kind
    cmp eax, TOK_COMMA
    jne .Lpe_close
    call advance
    jmp .Lpe_vloop

.Lpe_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpe_err
    cmp qword ptr [rsp + 8], 0
    jne .Lpe_ok
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_enum_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_enum_field_help]
    call diag_report
.Lpe_ok:
    xor eax, eax
    jmp .Lpe_ret

.Lpe_dup:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    call diag_report
    jmp .Lpe_err
.Lpe_dup_var:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_var]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    call diag_report
.Lpe_err:
    mov eax, -1
.Lpe_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_struct(edi=flags: FLAG_STRUCT_PACKED or 0) -> eax (0 ok, -1 on error)
# Syntax: [@packed] [export] struct Name { field: Type, ... } (commas or semicolons accepted)
parse_struct:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    # [rsp+0]  = struct_id
    # [rsp+8]  = flags (packed bit)
    # [rsp+16] = cur_byte_offset
    # [rsp+24] = max_align
    # [rsp+32] = fcount
    # [rsp+40] = size_overflowed (0 or 1)

    mov eax, edi
    mov qword ptr [rsp + 8], rax
    mov qword ptr [rsp + 16], 0
    mov qword ptr [rsp + 24], 1
    mov qword ptr [rsp + 32], 0
    mov qword ptr [rsp + 40], 0

    mov edi, TOK_STRUCT
    lea rsi, [rip + .Lerr_exp_struct]
    call expect
    cmp eax, -1
    je .Lpst_err

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpst_err
    mov r12, rax            # struct name tok

    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov r14d, dword ptr [rax + TOK_OFF_LEN]
    mov rdi, r13
    mov rsi, r14
    call struct_find
    cmp eax, -1
    jne .Lpst_dup
    mov rdi, r13
    mov rsi, r14
    call enum_find
    cmp eax, -1
    jne .Lpst_dup

    # Generic struct template: `struct Pair<A, B> { first: A, second: B }`
    call peek_kind
    cmp eax, TOK_LT
    je .Lpst_generic

    mov rbx, qword ptr [rip + g_struct_count]
    cmp rbx, STRUCT_MAX
    jae .Lp_structs_full
    mov qword ptr [rsp + 0], rbx

    mov r15, rbx
    shl r15, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    add r15, rax
    mov qword ptr [r15 + STRUCT_OFF_NAME_PTR], r13
    mov dword ptr [r15 + STRUCT_OFF_NAME_LEN], r14d
    mov dword ptr [r15 + STRUCT_OFF_DEF_TOK], r12d
    mov rax, qword ptr [rip + g_sfield_count]
    mov dword ptr [r15 + STRUCT_OFF_FSTART], eax
    mov dword ptr [r15 + STRUCT_OFF_FCOUNT], 0
    mov dword ptr [r15 + STRUCT_OFF_SIZE], 0
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], 256
    inc qword ptr [rip + g_struct_count]

    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpst_err

.Lpst_floop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpst_close
    cmp eax, TOK_EOF
    je .Lpst_close
    cmp eax, TOK_FN
    je .Lpst_methods
    cmp eax, TOK_EXPORT
    je .Lpst_methods
    cmp eax, TOK_UNSAFE
    je .Lpst_methods

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpst_err
    mov r12, rax            # field name tok

    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov r14d, eax           # field type

    # Compute field size (ecx) and alignment (edx); reject void, ptr, slices, arrays, self
    cmp r14d, TY_VOID; je .Lpst_bad_field
    cmp r14d, TY_PTR;  je .Lpst_bad_field
    cmp r14d, TY_F64
    ja .Lpst_chk_agg
    lea rax, [rip + g_ty_size]
    movzx ecx, byte ptr [rax + r14]
    mov edx, ecx
    jmp .Lpst_size_ok
.Lpst_chk_agg:
    movzx eax, r14b
    cmp eax, TY_OPT_BASE
    jb .Lpst_bad_field
    cmp eax, TY_NULL
    jae .Lpst_bad_field
    cmp eax, TY_OPT_AGG
    jne 1f
    # Disallow self-recursive optional field `struct Node { next: Node? }` (infinite size)
    mov eax, r14d; shr eax, 16
    cmp eax, TY_STRUCT_BASE; jb .Lpst_f_enum
    cmp eax, TY_ENUM_BASE; jae .Lpst_f_enum
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rsp + 0]
    je .Lpst_bad_field
    jmp .Lpst_f_enum
1:  cmp r14d, TY_STRUCT_BASE
    jb .Lpst_f_enum
    cmp r14d, TY_ENUM_BASE
    jae .Lpst_f_enum
    # Nested struct: disallow direct self-recursion (sid == current struct_id)
    mov eax, r14d
    sub eax, TY_STRUCT_BASE
    cmp rax, qword ptr [rsp + 0]
    je .Lpst_bad_field
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_FLAGS]
    shr edx, 8
    and edx, 0xFF           # inner alignment
    test edx, edx
    jnz .Lpst_align_ok
    mov edx, 1
.Lpst_align_ok:
    mov ecx, dword ptr [rcx + rax + STRUCT_OFF_SIZE]
    jmp .Lpst_size_ok
.Lpst_f_enum:
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov eax, 8              # unit enum = 8-byte i64 tag
1:  mov ecx, eax
    mov edx, 8
    jmp .Lpst_size_ok
.Lpst_bad_field:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    call diag_report
    mov r14d, TY_I64
    mov ecx, 8
    mov edx, 8

.Lpst_size_ok:
    # If @packed, alignment is 1
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jz 2f
    mov edx, 1
2:  cmp rdx, qword ptr [rsp + 24]
    jbe 3f
    mov qword ptr [rsp + 24], rdx
3:  # Align current offset: off = (off + align - 1) & ~(align - 1)
    mov rax, qword ptr [rsp + 16]
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
    mov rbx, rax            # field byte offset
    add rax, rcx
    cmp rax, STRUCT_SIZE_MAX
    jbe .Lpst_off_ok
    cmp qword ptr [rsp + 40], 0
    jne .Lpst_off_cap
    mov qword ptr [rsp + 40], 1
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_size]
    lea rcx, [rip + .Lerr_struct_size_cause]
    lea r8, [rip + .Lerr_struct_size_help]
    call diag_report
.Lpst_off_cap:
    xor ebx, ebx
    mov rax, qword ptr [rsp + 16]
.Lpst_off_ok:
    mov qword ptr [rsp + 16], rax

    # Check duplicate field name
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r13, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    push rcx
    push rbx
    mov edi, dword ptr [rsp + 16]           # struct_id ([rsp+0] + 2 pushes)
    mov rsi, r13
    mov edx, ecx
    call struct_find_field
    pop rbx
    pop rcx
    cmp eax, -1
    jne .Lpst_dup_field

    cmp qword ptr [rsp + 32], SFIELD_MAX
    jb 88f
    lea rdx, [rip + .Lerr_sfields_full]
    jmp .Lp_fatal
88:
    mov rax, qword ptr [rip + g_sfield_count]
    cmp rax, SFIELD_MAX
    jb 88f
    lea rdx, [rip + .Lerr_sfields_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_sfield_count]
    shl rax, SFIELD_SHIFT
    lea rdx, [rip + g_sfields]
    add rax, rdx
    mov qword ptr [rax + SFIELD_OFF_NAME_PTR], r13
    mov dword ptr [rax + SFIELD_OFF_NAME_LEN], ecx
    mov dword ptr [rax + SFIELD_OFF_OFFSET], ebx
    mov dword ptr [rax + SFIELD_OFF_TYPE], r14d
    mov dword ptr [rax + SFIELD_OFF_DEF_TOK], r12d
    mov edx, dword ptr [rsp + 0]
    mov dword ptr [rax + SFIELD_OFF_STRUCT], edx
    inc qword ptr [rsp + 32]
    mov edx, dword ptr [rsp + 32]
    mov dword ptr [r15 + STRUCT_OFF_FCOUNT], edx

    # Accept optional `,` or `;` separator between fields
    call peek_kind
    cmp eax, TOK_COMMA
    je 4f
    cmp eax, TOK_SEMI
    je 4f
    cmp eax, TOK_FN
    je .Lpst_methods
    cmp eax, TOK_EXPORT
    je .Lpst_methods
    cmp eax, TOK_UNSAFE
    je .Lpst_methods
    jmp .Lpst_close
4:  call advance
    jmp .Lpst_floop

.Lpst_methods:
    # Finalize struct byte size/flags before parsing inline methods so `self` knows layout
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jnz 61f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
61: cmp qword ptr [rsp + 40], 0
    jne .Lpst_msz_zero
    cmp rax, STRUCT_SIZE_MAX
    jbe .Lpst_msz_set
    mov qword ptr [rsp + 40], 1
    mov edi, dword ptr [r15 + STRUCT_OFF_DEF_TOK]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_size]
    lea rcx, [rip + .Lerr_struct_size_cause]
    lea r8, [rip + .Lerr_struct_size_help]
    call diag_report
    mov rdx, qword ptr [rsp + 24]
.Lpst_msz_zero:
    xor eax, eax
.Lpst_msz_set:
    mov dword ptr [r15 + STRUCT_OFF_SIZE], eax
    mov ecx, dword ptr [rsp + 8]
    mov eax, edx
    shl eax, 8
    or ecx, eax
    mov rax, qword ptr [rip + p_mod]
    shl eax, 16
    or ecx, eax
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], ecx
    mov rax, qword ptr [rsp + 0]
    inc rax
    mov qword ptr [rip + p_method_sid], rax
.Lpst_mloop:
    call peek_kind
    cmp eax, TOK_RBRACE
    je .Lpst_mdone
    cmp eax, TOK_EOF
    je .Lpst_mdone
    call parse_fn
    cmp rax, -1
    je .Lpst_merr
    mov rdi, rax
    call parser_extra_push
    jmp .Lpst_mloop
.Lpst_merr:
    mov qword ptr [rip + p_method_sid], 0
    jmp .Lpst_err
.Lpst_mdone:
    mov qword ptr [rip + p_method_sid], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpst_err
    xor eax, eax
    jmp .Lpst_ret

.Lpst_close:
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1
    je .Lpst_err
    cmp qword ptr [rsp + 32], 0
    jne 5f
    mov rdi, qword ptr [rip + p_pos]
    dec rdi
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_empty]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    call diag_report
5:  # Round total size to max_align (unless @packed)
    mov rax, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 24]
    test qword ptr [rsp + 8], FLAG_STRUCT_PACKED
    jnz 6f
    lea r8, [rdx - 1]
    add rax, r8
    not r8
    and rax, r8
6:  cmp qword ptr [rsp + 40], 0
    jne .Lpst_csz_zero
    cmp rax, STRUCT_SIZE_MAX
    jbe .Lpst_csz_set
    mov qword ptr [rsp + 40], 1
    mov edi, dword ptr [r15 + STRUCT_OFF_DEF_TOK]
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_struct_size]
    lea rcx, [rip + .Lerr_struct_size_cause]
    lea r8, [rip + .Lerr_struct_size_help]
    call diag_report
    mov rdx, qword ptr [rsp + 24]
.Lpst_csz_zero:
    xor eax, eax
.Lpst_csz_set:
    mov dword ptr [r15 + STRUCT_OFF_SIZE], eax
    mov ecx, dword ptr [rsp + 8]            # packed bit
    mov eax, edx                            # max_align
    shl eax, 8
    or ecx, eax
    mov rax, qword ptr [rip + p_mod]
    shl eax, 16
    or ecx, eax
    mov dword ptr [r15 + STRUCT_OFF_FLAGS], ecx
    xor eax, eax
    jmp .Lpst_ret

.Lpst_dup:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_type]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    call diag_report
    jmp .Lpst_err
.Lpst_dup_field:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_dup_field]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_p_help]
    call diag_report
.Lpst_err:
    mov eax, -1
.Lpst_ret:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lpst_generic:
    call p_parse_tparams
    cmp eax, -1
    je .Lpst_err
    mov ebx, eax                            # ntparams
    mov rax, qword ptr [rip + g_gstruct_count]
    cmp rax, GSTRUCT_MAX
    jb 88f
    lea rdx, [rip + .Lerr_gstructs_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_gstruct_count]
    shl rax, GSTRUCT_SHIFT
    lea r15, [rip + g_gstructs]
    add r15, rax                            # r15 = GStruct entry
    mov qword ptr [r15 + 0], r13            # name_ptr
    mov dword ptr [r15 + 8], r14d           # name_len
    mov dword ptr [r15 + 12], r12d          # def_tok
    mov dword ptr [r15 + 16], ebx           # ntparams
    mov dword ptr [r15 + 20], 0             # fcount
    mov eax, dword ptr [rsp + 8]            # flags
    mov dword ptr [r15 + 24], eax
    mov eax, dword ptr [rip + p_mod]
    mov dword ptr [r15 + 28], eax
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1
    je .Lpst_g_err
    xor ebx, ebx                            # field count
.Lpst_g_floop:
    call peek_kind
    cmp eax, TOK_RBRACE; je .Lpst_g_close
    cmp eax, TOK_EOF; je .Lpst_g_close
    cmp ebx, GSTRUCT_FIELDS; jb 88f
    lea rdx, [rip + .Lerr_gfields_full]
    jmp .Lp_fatal
88:
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpst_g_err
    mov dword ptr [r15 + GSTRUCT_OFF_TOKS + rbx * 4], eax # field_tok
    mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov dword ptr [r15 + GSTRUCT_OFF_TYS + rbx * 4], eax # raw field ty
    inc ebx
    mov dword ptr [r15 + 20], ebx
    call peek_kind
    cmp eax, TOK_COMMA; je 1f
    cmp eax, TOK_SEMI; jne .Lpst_g_close
1:  call advance
    jmp .Lpst_g_floop
.Lpst_g_close:
    mov qword ptr [rip + p_tparam_cnt], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1; je .Lpst_err
    xor eax, eax
    jmp .Lpst_ret
.Lpst_g_err:
    mov qword ptr [rip + p_tparam_cnt], 0
    jmp .Lpst_err

# parser_extra_push(rdi=fn_node_idx): append to (p_extra_head, p_extra_tail)
parser_extra_push:
    mov rax, qword ptr [rip + p_extra_head]
    cmp rax, -1
    jne 1f
    mov qword ptr [rip + p_extra_head], rdi
    mov qword ptr [rip + p_extra_tail], rdi
    ret
1:  mov rcx, qword ptr [rip + p_extra_tail]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], edi
    mov qword ptr [rip + p_extra_tail], rdi
    ret

# parser_make_mangled_tok(edi=orig_tok, rsi=prefix_ptr, edx=prefix_len) -> eax=new_tok
# Builds "Prefix$orig_name" in str_pool and appends a synthetic TOK_IDENT preserving line/col.
parser_make_mangled_tok:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12d, edi                           # orig_tok
    mov r13, rsi                            # prefix_ptr
    mov r14d, edx                           # prefix_len
    mov rax, r12
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r15, qword ptr [rax + TOK_OFF_PTR]  # orig_ptr
    mov ebx, dword ptr [rax + TOK_OFF_LEN]  # orig_len
    lea edi, [r14d + ebx + 1]
    call str_pool_alloc                     # rax = dst
    push rax
    mov rdi, rax
    mov rsi, r13
    mov ecx, r14d
    rep movsb
    mov byte ptr [rdi], '$'
    inc rdi
    mov rsi, r15
    mov ecx, ebx
    rep movsb
    pop r8                                  # dst ptr
    lea r9d, [r14d + ebx + 1]               # dst len
    mov rcx, r12
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov r10d, dword ptr [rcx + TOK_OFF_LINE]
    mov r11d, dword ptr [rcx + TOK_OFF_COL]
    mov rax, qword ptr [rip + g_tok_count]
    inc qword ptr [rip + g_tok_count]
    # Keep current module's [TOK0, TOK1) range covering synthetic method tokens
    mov rdx, qword ptr [rip + p_mod]
    shl rdx, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rsi, qword ptr [rip + g_tok_count]
    mov dword ptr [rcx + rdx + MOD_OFF_TOK1], esi
    mov rdx, rax
    shl rdx, TOK_SHIFT
    add rdx, qword ptr [rip + g_toks]
    mov dword ptr [rdx + TOK_OFF_KIND], TOK_IDENT
    mov dword ptr [rdx + TOK_OFF_LINE], r10d
    mov dword ptr [rdx + TOK_OFF_COL], r11d
    mov dword ptr [rdx + TOK_OFF_LEN], r9d
    mov qword ptr [rdx + TOK_OFF_PTR], r8
    mov qword ptr [rdx + TOK_OFF_IVAL], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# parse_trait() -> eax (0 ok, -1 on error): `trait Name { function m(self, ...): R; ... }`
parse_trait:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    call advance                            # consume 'trait'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lptr_err
    mov r12, rax                            # trait name tok
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1; je .Lptr_err

    mov rbx, qword ptr [rip + g_trait_count]
    cmp rbx, TRAIT_MAX; jb 88f
    lea rdx, [rip + .Lerr_traits_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_trait_count]
    mov r13, rbx; shl r13, 5
    lea rax, [rip + g_traits]; add r13, rax
    mov rax, r12; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    mov qword ptr [r13 + 0], rcx
    mov dword ptr [r13 + 8], edx
    mov dword ptr [r13 + 12], r12d
    mov rax, qword ptr [rip + g_trait_meth_cnt]
    mov dword ptr [r13 + 16], eax           # mstart
    xor r14d, r14d                          # mcnt

.Lptr_loop:
    call peek_kind
    cmp eax, TOK_RBRACE; je .Lptr_close
    cmp eax, TOK_EOF; je .Lptr_close
    cmp eax, TOK_FN
    jne 1f
    call advance                            # consume 'fn'/'function'
1:  mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lptr_err
    mov r15, rax                            # method name tok
    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect
    # Count params (excluding self) and skip param list until ')'
    xor ebx, ebx
    call peek_kind
    cmp eax, TOK_RPAREN; je .Lptr_rp
.Lptr_ploop:
    call peek_kind
    cmp eax, TOK_RPAREN; je .Lptr_rp
    cmp eax, TOK_EOF; je .Lptr_rp
    # Skip tokens until ',' or ')'
    inc ebx
.Lptr_pskip:
    call peek_kind
    cmp eax, TOK_COMMA; je .Lptr_pcomma
    cmp eax, TOK_RPAREN; je .Lptr_rp
    cmp eax, TOK_EOF; je .Lptr_rp
    call advance
    jmp .Lptr_pskip
.Lptr_pcomma:
    call advance
    jmp .Lptr_ploop
.Lptr_rp:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect
    xor eax, eax                            # ret_ty = TY_VOID
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lptr_semi
    call advance
    push rbx
    call parse_type_name
    pop rbx
.Lptr_semi:
    push rax                                # save ret_ty
    call peek_kind
    cmp eax, TOK_SEMI
    jne 2f
    call advance
    jmp 3f
2:  cmp eax, TOK_LBRACE
    jne 3f
    # Skip optional default body `{ ... }`
    call advance
    mov ecx, 1
4:  test ecx, ecx; jz 3f
    call peek_kind
    cmp eax, TOK_EOF; je 3f
    cmp eax, TOK_LBRACE; jne 5f
    inc ecx; jmp 6f
5:  cmp eax, TOK_RBRACE; jne 6f
    dec ecx
6:  push rcx; call advance; pop rcx
    jmp 4b
3:  pop rax                                 # ret_ty
    mov rcx, qword ptr [rip + g_trait_meth_cnt]
    cmp rcx, TRAIT_METH_MAX; jb 88f
    lea rdx, [rip + .Lerr_tmeths_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_trait_meth_cnt]
    imul rdx, rcx, 24
    lea r8, [rip + g_trait_meths]; add rdx, r8
    mov r9, r15; shl r9, TOK_SHIFT; add r9, qword ptr [rip + g_toks]
    mov r10, qword ptr [r9 + TOK_OFF_PTR]
    mov r11d, dword ptr [r9 + TOK_OFF_LEN]
    mov qword ptr [rdx + 0], r10
    mov dword ptr [rdx + 8], r11d
    mov dword ptr [rdx + 12], ebx
    mov dword ptr [rdx + 16], eax
    inc r14d
    jmp .Lptr_loop

.Lptr_close:
    mov dword ptr [r13 + 20], r14d          # mcnt
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    xor eax, eax
    jmp .Lptr_ret
.Lptr_err:
    mov eax, -1
.Lptr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_impl() -> eax (0 ok, -1 on error): `impl [Trait for] StructName { function m(self, ...) ... }`
parse_impl:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                             # [rsp+0]=trait_id(-1 if inherent), [rsp+8]=impl_mask, [rsp+16]=trait_tok
    mov qword ptr [rsp + 0], -1
    mov qword ptr [rsp + 8], 0
    mov qword ptr [rsp + 16], 0

    call advance                            # consume 'impl'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpim_err
    mov r12, rax                            # first ident tok (StructName or TraitName)

    # Check `impl TraitName for StructName { ... }`
    call peek_kind
    cmp eax, TOK_FOR
    jne .Lpim_find_struct
    mov qword ptr [rsp + 16], r12
    mov rax, r12; shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call trait_find
    cmp eax, -1
    jne 1f
    mov rdi, r12
    lea rsi, [rip + .Lerr_trait_code]
    lea rdx, [rip + .Lerr_trait_undef]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_trait_help]
    call diag_report
    jmp .Lpim_err
1:  mov qword ptr [rsp + 0], rax            # trait_id
    call advance                            # consume 'for'
    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1; je .Lpim_err
    mov r12, rax                            # StructName tok

.Lpim_find_struct:
    mov rax, r12
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call struct_find
    cmp eax, -1; je .Lpim_bad_struct
    mov ebx, eax                            # struct_id
    mov edi, TOK_LBRACE
    lea rsi, [rip + .Lerr_exp_lbrace]
    call expect
    cmp eax, -1; je .Lpim_err
    lea rax, [rbx + 1]
    mov qword ptr [rip + p_method_sid], rax
.Lpim_loop:
    call peek_kind
    cmp eax, TOK_RBRACE; je .Lpim_close
    cmp eax, TOK_EOF; je .Lpim_close
    call parse_fn
    cmp rax, -1; je .Lpim_merr
    mov r13, rax                            # NODE_FN idx
    # If implementing a trait, mark matching trait method bit in [rsp+8]
    mov r14, qword ptr [rsp + 0]
    cmp r14, -1; je .Lpim_push_fn
    # Extract unmangled method name after '$' from NODE_FN.TOK
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov r8, qword ptr [rax + TOK_OFF_PTR]
    mov r9d, dword ptr [rax + TOK_OFF_LEN]
    xor ecx, ecx
2:  cmp ecx, r9d; jae .Lpim_push_fn
    cmp byte ptr [r8 + rcx], '$'
    je 3f
    inc ecx; jmp 2b
3:  inc ecx
    add r8, rcx
    sub r9d, ecx                            # r8/r9d = method name slice
    mov rax, r14; shl rax, 5; lea rcx, [rip + g_traits]; add rax, rcx
    mov r15d, dword ptr [rax + 16]          # mstart
    mov r10d, dword ptr [rax + 20]          # mcnt
    xor r11d, r11d                          # k = 0..mcnt-1
4:  cmp r11d, r10d; jae .Lpim_push_fn
    lea edx, [r15d + r11d]
    imul rdx, rdx, 24
    lea rcx, [rip + g_trait_meths]; add rdx, rcx
    push r8; push r9; push r10; push r11
    mov rdi, qword ptr [rdx + 0]
    mov esi, dword ptr [rdx + 8]
    mov rdx, r8; mov ecx, r9d
    call slice_eq
    pop r11; pop r10; pop r9; pop r8
    test eax, eax; jz 5f
    mov ecx, r11d
    mov rax, 1; shl rax, cl
    or qword ptr [rsp + 8], rax
    jmp .Lpim_push_fn
5:  inc r11d; jmp 4b

.Lpim_push_fn:
    mov rdi, r13
    call parser_extra_push
    jmp .Lpim_loop
.Lpim_merr:
    mov qword ptr [rip + p_method_sid], 0
    jmp .Lpim_err
.Lpim_close:
    mov qword ptr [rip + p_method_sid], 0
    mov edi, TOK_RBRACE
    lea rsi, [rip + .Lerr_exp_rbrace]
    call expect
    cmp eax, -1; je .Lpim_err
    # If implementing a trait, verify all required trait methods were defined & record impl!
    mov r14, qword ptr [rsp + 0]
    cmp r14, -1; je .Lpim_ok
    mov rax, r14; shl rax, 5; lea rcx, [rip + g_traits]; add rax, rcx
    mov ecx, dword ptr [rax + 20]           # mcnt
    mov rax, 1; shl rax, cl; dec rax        # required bitmask
    mov rdx, qword ptr [rsp + 8]
    and rdx, rax
    cmp rdx, rax
    je .Lpim_record
    mov rdi, r12
    lea rsi, [rip + .Lerr_trait_code]
    lea rdx, [rip + .Lerr_trait_miss]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_trait_help]
    call diag_report
.Lpim_record:
    # g_trait_impls[trait_id * 256 + (TY_STRUCT_BASE + sid)] = 1
    mov rax, r14
    shl rax, 8
    lea rcx, [rbx + TY_STRUCT_BASE]
    add rax, rcx
    lea rdx, [rip + g_trait_impls]
    mov byte ptr [rdx + rax], 1
    mov qword ptr [rip + g_trait_impls_dirty], 1
.Lpim_ok:
    xor eax, eax
    jmp .Lpim_ret
.Lpim_bad_struct:
    mov rdi, r12
    lea rsi, [rip + .Lerr_p_code]
    lea rdx, [rip + .Lerr_exp_ident]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_struct_field_help]
    call diag_report
.Lpim_err:
    mov eax, -1
.Lpim_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# parse_fn() -> rax (node idx)
parse_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push 0                  # optional DLL name token (zero for the default C ABI)

    xor r12d, r12d          # flags
    call peek_kind
    cmp eax, TOK_EXTERN
    je .Lpfn_extern
    cmp eax, TOK_EXPORT
    jne .Lpfn_chk_unsafe
    or r12d, FLAG_EXPORT
    call advance
    call peek_kind
    cmp eax, TOK_STRING
    jne .Lpfn_chk_unsafe
    or r12d, FLAG_EXPORT_C
    call advance            # optional ABI string, e.g. export "C" fn ...
    call peek_kind
    jmp .Lpfn_chk_unsafe
.Lpfn_extern:
    or r12d, FLAG_EXTERN | FLAG_UNSAFE
    call advance
    call peek_kind
    cmp eax, TOK_STRING
    jne .Lpfn_chk_unsafe
    call advance
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    cmp dword ptr [rax + TOK_OFF_LEN], 3
    jne 1f
    mov rcx, qword ptr [rax + TOK_OFF_PTR]
    cmp byte ptr [rcx + 1], 'C'
    je 2f
1:  mov qword ptr [rsp], rax
2:
    call peek_kind
.Lpfn_chk_unsafe:
    cmp eax, TOK_UNSAFE
    jne .Lpfn_chk_async
    or r12d, FLAG_UNSAFE
    call advance
    call peek_kind
.Lpfn_chk_async:
    cmp eax, TOK_IDENT
    jne .Lpfn_kw
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_FN
    jne .Lpfn_kw
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_async]
    call slice_eq_cstr
    test eax, eax
    jz .Lpfn_kw
    or r12d, FLAG_FN_ASYNC
    call advance
.Lpfn_kw:
    mov edi, TOK_FN
    lea rsi, [rip + .Lerr_exp_fn]
    call expect
    cmp eax, -1
    je .Lpfn_err

    mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    je .Lpfn_err
    mov rbx, rax            # fn name tok idx

    # Inside struct/impl method: mangle name to `StructName$methodName` and inherit export flag
    mov rax, qword ptr [rip + p_method_sid]
    test rax, rax
    jz 10f
    or r12d, dword ptr [rip + p_method_flags]
    dec rax
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov rsi, qword ptr [rcx + rax + STRUCT_OFF_NAME_PTR]
    mov edx, dword ptr [rcx + rax + STRUCT_OFF_NAME_LEN]
    mov edi, ebx
    call parser_make_mangled_tok
    mov ebx, eax
10:
    # Optional generic type parameter list: `function maxOf<T, U>(...)`
    call peek_kind
    cmp eax, TOK_LT
    jne 11f
    call p_parse_tparams
    cmp eax, -1
    je .Lpfn_err
    or r12d, FLAG_GENERIC
    mov qword ptr [rsp], rax                # store ntparams in NODE_OFF_D
11:

    mov edi, TOK_LPAREN
    lea rsi, [rip + .Lerr_exp_lparen]
    call expect

    # Parse parameter list: name: type, ...
    mov r13, -1             # param head
    mov r14, -1             # param tail
    xor r15d, r15d          # param count
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params

.Lpfn_param_loop:
    xor eax, eax
    push rax                # [rsp] = param flags (0 or FLAG_MUT)
    call peek_kind
    cmp eax, TOK_IDENT
    jne 1f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_IDENT
    jne 1f
    mov rax, qword ptr [rip + p_pos]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lkw_mut_old]
    call slice_eq_cstr
    test eax, eax
    jz 1f
    call advance
    mov qword ptr [rsp], FLAG_MUT
1:  mov edi, TOK_IDENT
    lea rsi, [rip + .Lerr_exp_ident]
    call expect
    cmp eax, -1
    jne 2f
    pop rcx
    jmp .Lpfn_end_params
2:  push rax                # [rsp] = param name tok, [rsp+8] = flags
    # Support shorthand `self` or `mut self` as first parameter of struct/impl method
    mov rcx, qword ptr [rip + p_method_sid]
    test rcx, rcx
    jz 21f
    test r15d, r15d
    jnz 21f
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lstr_self]
    call slice_eq_cstr
    test eax, eax
    jz 21f
    call peek_kind
    cmp eax, TOK_COLON
    je 21f
    mov r8, qword ptr [rip + p_method_sid]
    dec r8
    add r8d, TY_STRUCT_BASE
    jmp 22f
21: mov edi, TOK_COLON
    lea rsi, [rip + .Lerr_exp_colon]
    call expect
    call parse_type_name
    mov r8d, eax            # type_id
22: pop rsi                 # param name tok
    pop r9                  # param flags
    push r8
    push r9
    mov edi, NODE_PARAM
    call node_alloc
    pop r9
    pop r8
    mov dword ptr [rdx + NODE_OFF_TYPE], r8d
    mov dword ptr [rdx + NODE_OFF_FLAGS], r9d
    inc r15d
    cmp r13, -1
    jne .Lpfn_ptail
    mov r13, rax
    mov r14, rax
    jmp .Lpfn_pnext
.Lpfn_ptail:
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov dword ptr [rcx + NODE_OFF_NEXT], eax
    mov r14, rax
    cmp qword ptr [rcx + NODE_OFF_A], 0
    je .Lpfn_pnext
    call peek_kind
    cmp eax, TOK_ASSIGN
    jne .Lpfn_default_order
.Lpfn_pnext:
    call peek_kind
    cmp eax, TOK_ASSIGN
    jne .Lpfn_param_separator
    test r12d, FLAG_GENERIC | FLAG_EXTERN | FLAG_EXPORT_C
    jnz .Lpfn_default_context
    mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_MUT
    jnz .Lpfn_default_context
    call advance
    # Only accept a single literal. parse_unary folds a leading minus,
    # including signed minima. No name resolution or evaluation at runtime.
    call peek_kind
    cmp eax, TOK_MINUS
    jne 1f
    mov edi, 1
    call peek_kind_n
    cmp eax, TOK_INT
    je 2f
    cmp eax, TOK_FLOAT
    jne .Lpfn_default_literal
    jmp 2f
1:  cmp eax, TOK_INT
    je 2f
    cmp eax, TOK_FLOAT
    je 2f
    cmp eax, TOK_STRING
    je 2f
    cmp eax, TOK_TRUE
    je 2f
    cmp eax, TOK_FALSE
    je 2f
    cmp eax, TOK_NULL
    jne .Lpfn_default_literal
2:  call parse_unary
    cmp rax, -1
    je .Lpfn_err
    mov rcx, rax
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    # String and bool parsing can consume a postfix expression.
    mov edx, dword ptr [rcx + NODE_OFF_KIND]
    cmp edx, NODE_FLOAT
    je 3f
    cmp edx, NODE_NULL
    je 3f
    sub edx, NODE_INT
    cmp edx, NODE_BOOL - NODE_INT
    ja .Lpfn_default_literal
3:  mov rcx, r14
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    inc rax
    mov qword ptr [rcx + NODE_OFF_A], rax
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params
    cmp eax, TOK_COMMA
    jne .Lpfn_default_literal
.Lpfn_param_separator:
    cmp eax, TOK_COMMA
    jne .Lpfn_end_params
    call advance
    call peek_kind
    cmp eax, TOK_RPAREN
    je .Lpfn_end_params     # allow trailing comma in parameter list
    jmp .Lpfn_param_loop

.Lpfn_end_params:
    mov edi, TOK_RPAREN
    lea rsi, [rip + .Lerr_exp_rparen]
    call expect

    # Optional return type ': type'
    mov r14d, TY_VOID
    call peek_kind
    cmp eax, TOK_COLON
    jne .Lpfn_body
    call advance
    call parse_type_name
    mov r14d, eax

.Lpfn_body:
    test r12d, FLAG_EXTERN
    jnz .Lpfn_extern_semi
    push r14                # save ret type
    xor edi, edi            # block flags = 0
    call parse_block
    pop r14
    cmp rax, -1
    je .Lpfn_err
    mov r8, rax             # body block idx
    jmp .Lpfn_make_node
.Lpfn_extern_semi:
    push r14
    mov edi, TOK_SEMI
    lea rsi, [rip + .Lerr_exp_semi]
    call expect
    pop r14
    cmp eax, -1
    je .Lpfn_err
    mov r8, -1              # no body for extern declarations
.Lpfn_make_node:
    push r8
    mov edi, NODE_FN
    mov esi, ebx
    call node_alloc
    pop r8
    mov dword ptr [rdx + NODE_OFF_FLAGS], r12d
    mov qword ptr [rdx + NODE_OFF_A], r13
    mov qword ptr [rdx + NODE_OFF_B], r8
    mov qword ptr [rdx + NODE_OFF_C], r14
    mov rcx, qword ptr [rsp]
    mov qword ptr [rdx + NODE_OFF_D], rcx
    mov dword ptr [rdx + NODE_OFF_EXTRA], r15d
    # If generic fn had trait bounds, save p_tparam_bounds[0..3] in g_gfn_bounds
    test r12d, FLAG_GENERIC
    jz .Lpfn_ret
    mov r8, qword ptr [rip + g_gfn_bound_cnt]
    cmp r8, GFN_BOUND_MAX; jb 88f
    lea rdx, [rip + .Lerr_bounds_full]
    jmp .Lp_fatal
88:
    inc qword ptr [rip + g_gfn_bound_cnt]
    imul r9, r8, 40
    lea r10, [rip + g_gfn_bounds]; add r9, r10
    mov qword ptr [r9 + 0], rax
    lea r11, [rip + p_tparam_bounds]
    mov rcx, qword ptr [r11 + 0];  mov qword ptr [r9 + 8],  rcx
    mov rcx, qword ptr [r11 + 8];  mov qword ptr [r9 + 16], rcx
    mov rcx, qword ptr [r11 + 16]; mov qword ptr [r9 + 24], rcx
    mov rcx, qword ptr [r11 + 24]; mov qword ptr [r9 + 32], rcx
    jmp .Lpfn_ret

.Lpfn_default_order:
    mov rdi, r14
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    lea rdx, [rip + .Lerr_default_order]
    jmp .Lpfn_default_error
.Lpfn_default_context:
    mov rdi, qword ptr [rip + p_pos]
    lea rdx, [rip + .Lerr_default_context]
    jmp .Lpfn_default_error
.Lpfn_default_literal:
    mov rdi, qword ptr [rip + p_pos]
    lea rdx, [rip + .Lerr_default_literal]
.Lpfn_default_error:
    lea rsi, [rip + .Lerr_p_code]
    lea rcx, [rip + .Lerr_p_cause]
    lea r8, [rip + .Lerr_default_help]
    call diag_report
.Lpfn_err:
    mov rax, -1
.Lpfn_ret:
    mov qword ptr [rip + p_tparam_cnt], 0
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

