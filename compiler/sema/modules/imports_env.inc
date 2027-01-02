# compiler/sema/modules/imports_env.inc — Function/import resolution, scopes & vars
SEC_TEXT

# sema_fn_hash(rdi=ptr, rsi=len, edx=mod) -> eax (masked by s_fn_ht_mask)
sema_fn_hash:
    mov eax, 2166136261
    xor r8d, r8d
1:  cmp r8, rsi
    jae 2f
    movzx ecx, byte ptr [rdi + r8]
    xor eax, ecx
    imul eax, eax, 16777619
    inc r8
    jmp 1b
2:  imul edx, edx, 16777619
    xor eax, edx
    and eax, dword ptr [rip + s_fn_ht_mask]
    ret

# sema_sync_fn_ht(): keeps O(1) s_fn_ht_slots in sync with g_fns[0..g_fn_count]
sema_sync_fn_ht:
    push rbx; push r12; push r13; push r14; push r15
    mov r14, qword ptr [rip + g_fn_count]
    mov r15, qword ptr [rip + g_fns]
    cmp r14, 49152
    jae .Lsfht_done                         # >75% full: caller falls back to linear
    # Choose smallest power-of-2 mask with <50% load factor (4 KiB / 32 KiB / 256 KiB)
    mov eax, 1023
    cmp r14, 512
    jbe 10f
    mov eax, 8191
    cmp r14, 4096
    jbe 10f
    mov eax, 65535
10: mov rbx, qword ptr [rip + s_fn_ht_built]
    cmp r15, qword ptr [rip + s_fn_ht_base]
    jne .Lsfht_reset
    cmp rax, qword ptr [rip + s_fn_ht_mask]
    ja .Lsfht_reset
    cmp r14, rbx
    jb .Lsfht_reset
    je .Lsfht_done
    jmp .Lsfht_ins_loop
.Lsfht_reset:
    # Fresh BSS starts zeroed: only clear previously used slots on subsequent compiles/resizes!
    mov rcx, qword ptr [rip + s_fn_ht_mask]
    cmp qword ptr [rip + s_fn_ht_base], 0
    je 11f
    inc rcx
    shr rcx, 1                              # (old_mask + 1) * 4 / 8 qwords
    push rax
    lea rdi, [rip + s_fn_ht_slots]
    xor eax, eax
    cld
    rep stosq
    pop rax
11: mov qword ptr [rip + s_fn_ht_mask], rax
    mov qword ptr [rip + s_fn_ht_base], r15
    xor ebx, ebx
.Lsfht_ins_loop:
    cmp rbx, r14
    jae .Lsfht_upd
    mov r12, rbx
    shl r12, FN_SHIFT
    add r12, r15
    mov rdi, qword ptr [r12 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r12 + FN_OFF_NAME_LEN]
    movzx edx, byte ptr [r12 + FN_OFF_MOD]
    call sema_fn_hash
    mov r13d, eax
    lea r9, [rip + s_fn_ht_slots]
.Lsfht_probe:
    mov eax, dword ptr [r9 + r13 * 4]
    test eax, eax
    jz .Lsfht_store
    dec eax
    shl rax, FN_SHIFT
    add rax, r15
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    movzx edx, byte ptr [r12 + FN_OFF_MOD]
    cmp ecx, edx
    jne .Lsfht_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp ecx, dword ptr [r12 + FN_OFF_NAME_LEN]
    jne .Lsfht_next
    push r9
    mov rdi, qword ptr [rax + FN_OFF_NAME_PTR]
    mov esi, ecx
    mov rdx, qword ptr [r12 + FN_OFF_NAME_PTR]
    call slice_eq
    pop r9
    test eax, eax
    jnz .Lsfht_skip
.Lsfht_next:
    inc r13d
    and r13d, dword ptr [rip + s_fn_ht_mask]
    jmp .Lsfht_probe
.Lsfht_store:
    lea eax, [rbx + 1]
    mov dword ptr [r9 + r13 * 4], eax
.Lsfht_skip:
    inc rbx
    jmp .Lsfht_ins_loop
.Lsfht_upd:
    mov qword ptr [rip + s_fn_ht_built], r14
.Lsfht_done:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    ret

# find_fn(rdi=name_ptr, rsi=name_len) -> rax (fn_idx or -1)
# Linear scan for <=32 fns (0 bytes HT touched!), O(1) dynamic hash table above 32 fns.
.global sema_find_fn
sema_find_fn:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov r14, qword ptr [rip + g_fn_count]
    cmp r14, 32
    jbe .Lff_linear
    cmp r14, 49152
    jae .Lff_linear
    cmp r14, qword ptr [rip + s_fn_ht_built]
    jne 1f
    mov rax, qword ptr [rip + g_fns]
    cmp rax, qword ptr [rip + s_fn_ht_base]
    je 2f
1:  call sema_sync_fn_ht
2:  mov rdi, r12
    mov rsi, r13
    mov edx, dword ptr [rip + g_cur_mod]
    call sema_fn_hash
    mov ebx, eax
.Lff_ht_probe:
    lea r9, [rip + s_fn_ht_slots]
    mov eax, dword ptr [r9 + rbx * 4]
    test eax, eax
    jz .Lff_imports
    dec eax
    push rax
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lff_ht_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lff_ht_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz .Lff_ht_hit
.Lff_ht_next:
    pop rax
    inc ebx
    and ebx, dword ptr [rip + s_fn_ht_mask]
    jmp .Lff_ht_probe
.Lff_ht_hit:
    pop rax
    jmp .Lff_ret
.Lff_linear:
    xor ebx, ebx
.Lff_loop:
    cmp rbx, r14
    jae .Lff_imports
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lff_next
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lff_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz .Lff_found
.Lff_next:
    inc rbx
    jmp .Lff_loop
.Lff_found:
    mov rax, rbx
    jmp .Lff_ret
.Lff_imports:
    mov rdi, r12
    mov rsi, r13
    call sema_find_import
    test rax, rax
    js .Lff_none
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    movsxd rax, dword ptr [rcx + rax + IMP_OFF_FN]
    test rax, rax
    jns .Lff_ret
.Lff_none:
    mov rax, -1
.Lff_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_import(rdi=name_ptr, rsi=name_len) -> rax: resolved import of module g_cur_mod
# with this local name, or -1
sema_find_import:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov rax, qword ptr [rip + g_cur_mod]
    cmp rax, qword ptr [rip + g_mod_count]
    jae .Lfi_none
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + rax * 4]
    mov r14d, dword ptr [rcx + rax * 4 + 4]
.Lfi_loop:
    cmp rbx, r14
    jae .Lfi_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], -1
    je .Lfi_next
    cmp dword ptr [rax + IMP_OFF_FN], -2
    je .Lfi_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, ecx
    jne .Lfi_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    call slice_eq
    test eax, eax
    jnz .Lfi_found
.Lfi_next:
    inc rbx
    jmp .Lfi_loop
.Lfi_found:
    mov rax, rbx
    jmp .Lfi_ret
.Lfi_none:
    mov rax, -1
.Lfi_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_ns_import(rdi=name_ptr, rsi=name_len) -> rax: namespace import index in g_imp_tab, or -1
sema_find_ns_import:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    mov rax, qword ptr [rip + g_cur_mod]
    cmp rax, qword ptr [rip + g_mod_count]
    jae .Lfni_none
    lea rcx, [rip + g_mod_imp_start]
    mov ebx, dword ptr [rcx + rax * 4]
    mov r14d, dword ptr [rcx + rax * 4 + 4]
.Lfni_loop:
    cmp rbx, r14
    jae .Lfni_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], -2
    jne .Lfni_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
    cmp r13d, ecx
    jne .Lfni_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    call slice_eq
    test eax, eax
    jnz .Lfni_found
.Lfni_next:
    inc rbx
    jmp .Lfni_loop
.Lfni_found:
    mov rax, rbx
    jmp .Lfni_ret
.Lfni_none:
    mov rax, -1
.Lfni_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_builtin_module(eax=import target) -> rdx=member table or null.
.global sema_builtin_module
sema_builtin_module:
    xor edx, edx
    sub eax, MOD_BUILTIN_NET
    cmp eax, MOD_BUILTIN_TLS - MOD_BUILTIN_NET
    ja 1f
    lea rdx, [rip + .Lbi_modules]
    mov rdx, qword ptr [rdx + rax * 8]
1:  ret

# sema_tab_builtin_by_name(rdi=ptr, rsi=len, rdx=table) -> eax (BUILTIN_* or 0)
sema_tab_builtin_by_name:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
.Lsnb_loop:
    mov rdx, qword ptr [rbx]
    test rdx, rdx
    jz .Lsnb_none
    mov rdi, r12
    mov rsi, r13
    call slice_eq_cstr
    test eax, eax
    jnz .Lsnb_hit
    add rbx, 16
    jmp .Lsnb_loop
.Lsnb_hit:
    mov eax, dword ptr [rbx + 8]
    jmp .Lsnb_ret
.Lsnb_none:
    xor eax, eax
.Lsnb_ret:
    pop r13
    pop r12
    pop rbx
    ret

# sema_net_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_NET_* or 0)
sema_net_builtin_by_name:
    lea rdx, [rip + .Lbi_net_tab]
    jmp sema_tab_builtin_by_name

# sema_fs_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_FS_* or 0)
sema_fs_builtin_by_name:
    lea rdx, [rip + .Lbi_fs_tab]
    jmp sema_tab_builtin_by_name

# sema_os_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_OS_* or 0)
sema_os_builtin_by_name:
    lea rdx, [rip + .Lbi_os_tab]
    jmp sema_tab_builtin_by_name

# sema_uefi_builtin_by_name(rdi=ptr, rsi=len) -> eax (BUILTIN_UEFI_* or 0)
sema_uefi_builtin_by_name:
    lea rdx, [rip + .Lbi_uefi_tab]
    jmp sema_tab_builtin_by_name

# resolve_imports(): bind every imported name to the exported function or builtin it names
resolve_imports:
    push rbx
    push r12
    push r13
    push r14
    push r15
    xor ebx, ebx
.Lri_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lri_done
    mov r12, rbx
    shl r12, IMP_SHIFT
    mov rax, qword ptr [rip + g_imp_tab]
    add r12, rax                            # r12 = import entry

    # Namespace import (`import * as ns from "..."` / `import ns from "..."`)
    cmp dword ptr [r12 + IMP_OFF_REMOTE], -1
    je .Lri_ns

    mov eax, dword ptr [r12 + IMP_OFF_TARGET]
    call sema_builtin_module
    test rdx, rdx
    jnz .Lri_bi_named

    mov eax, dword ptr [r12 + IMP_OFF_TARGET]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_REMOTE]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    mov r13, rax
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    test r13, r13
    js .Lri_template
    cmp r13, 0x10000
    jae .Lri_missing
    mov rax, r13
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp ecx, dword ptr [r12 + IMP_OFF_TARGET]
    jne .Lri_missing                        # imported there, not defined there
    mov r14d, dword ptr [rax + FN_OFF_DEF_TOK]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT
    jz .Lri_private
    jmp .Lri_bind
.Lri_template:
    # Only a declaration in the named target can be imported. Do not
    # follow that module's own imports or expose its private helpers.
    mov eax, dword ptr [r12 + IMP_OFF_REMOTE]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, dword ptr [r12 + IMP_OFF_TARGET]
    call sema_local_gfn
    test rax, rax
    js .Lri_missing
    mov r13d, IMP_GFN_BASE
    sub r13d, eax
    shl rax, 5
    lea rcx, [rip + s_gfns]
    mov r14d, dword ptr [rcx + rax + 20]
    mov eax, dword ptr [rcx + rax]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_EXPORT
    jz .Lri_private
.Lri_bind:
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call sema_find_fn
    pop rsi
    pop rdi
    test rax, rax
    jns .Lri_dup
    call sema_find_gfn
    test rax, rax
    jns .Lri_dup_template
    mov dword ptr [r12 + IMP_OFF_FN], r13d
    cmp r14d, -1
    je .Lri_next
    cmp qword ptr [rip + g_lsp_mode], 0; je .Lri_next
    mov edi, dword ptr [r12 + IMP_OFF_REMOTE]
    mov esi, r14d
    call sema_lsp_bind
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    mov esi, r14d
    call sema_lsp_bind
    jmp .Lri_next

.Lri_ns:
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_ns_import
    test rax, rax
    jns .Lri_ns_dup
    mov dword ptr [r12 + IMP_OFF_FN], -2    # resolved namespace
    jmp .Lri_next
.Lri_ns_dup:
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    mov r9d, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    inc r9
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_imp_title]
    lea rcx, [rip + .Le_dup_imp_cause]
    lea r8, [rip + .Le_dup_imp_help]
    jmp .Lri_report

.Lri_bi_named:
    push rdx
    mov eax, dword ptr [r12 + IMP_OFF_MOD]
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r12 + IMP_OFF_REMOTE]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    pop rdx
    call sema_tab_builtin_by_name
    test eax, eax
    jz .Lri_missing
    mov r13d, eax                           # BUILTIN_*
    mov r14d, -1                           # no source declaration for a builtin
    jmp .Lri_bind
.Lri_dup_template:
    shl rax, 5
    lea rcx, [rip + s_gfns]
    mov eax, dword ptr [rcx + rax + 20]
    jmp .Lri_dup_tok
.Lri_dup:
    mov r13, rax
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    call sema_def_tok_of
.Lri_dup_tok:
    lea r9, [rax + 1]
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_imp_title]
    lea rcx, [rip + .Le_dup_imp_cause]
    lea r8, [rip + .Le_dup_imp_help]
    jmp .Lri_report
.Lri_missing:
    mov edi, dword ptr [r12 + IMP_OFF_REMOTE]
    lea rsi, [rip + .Le_imp_code]
    lea rdx, [rip + .Le_imp_none_title]
    lea rcx, [rip + .Le_imp_none_cause]
    lea r8, [rip + .Le_imp_none_help]
    xor r9d, r9d
    jmp .Lri_report
.Lri_private:
    mov r9d, r14d
    inc r9
    mov edi, dword ptr [r12 + IMP_OFF_REMOTE]
    lea rsi, [rip + .Le_imp_code]
    lea rdx, [rip + .Le_imp_priv_title]
    lea rcx, [rip + .Le_imp_priv_cause]
    lea r8, [rip + .Le_imp_priv_help]
.Lri_report:
    push 0
    push 0
    call diag_report_tok
    add rsp, 16
.Lri_next:
    inc rbx
    jmp .Lri_loop
.Lri_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# sema_def_tok_of(r13=fn idx found for a clashing name) -> rax: token to show as the earlier
# definition: the function's name, or the local name of the import it came from
sema_def_tok_of:
    cmp r13, 0x10000
    jae 2f
    mov rax, r13
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    mov edx, dword ptr [rax + FN_OFF_DEF_TOK]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne 1f
    mov eax, edx
    ret
2:  xor edx, edx
1:  push rdx
    mov rax, rdi
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_import
    pop rdx
    test rax, rax
    js 2f
    shl rax, IMP_SHIFT
    mov rcx, qword ptr [rip + g_imp_tab]
    mov eax, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    ret
2:  mov eax, edx
    ret

# Only the language server needs binding metadata. Keep the normal
# compiler path to one predictable branch per resolved name.
.macro SEM_LSP_DECLARE tok
    cmp qword ptr [rip + g_lsp_mode], 0
    je .Lskip_bind\@
    mov edi, \tok
    mov esi, \tok
    call sema_lsp_bind
.Lskip_bind\@:
.endm

.macro SEM_LSP_USE node, sym, def_offset
    cmp qword ptr [rip + g_lsp_mode], 0
    je .Lskip_use\@
    mov edi, dword ptr [\node + NODE_OFF_TOK]
    mov esi, dword ptr [\sym + \def_offset]
    call sema_lsp_bind
.Lskip_use\@:
.endm

# sema_lsp_bind(edi=use token, esi=declaration token). Keep the binding
# before variable slots are reused at scope exit or the AST is rewritten.
# Identifiers have no literal value. The lexer clears this word on every edit.
# Preserves rax, rbx, r8..r15. A token shared by different instantiations
# with conflicting resolutions has no reliable reference location.
sema_lsp_bind:
    cmp edi, dword ptr [rip + g_tok_count]; jae 2f
    cmp esi, dword ptr [rip + g_tok_count]; jae 2f
    mov rcx, qword ptr [rip + g_toks]
    shl rdi, TOK_SHIFT
    add rdi, rcx
    cmp dword ptr [rdi + TOK_OFF_KIND], TOK_IDENT; jne 2f
    mov edx, esi
    shl rdx, TOK_SHIFT
    cmp dword ptr [rcx + rdx + TOK_OFF_KIND], TOK_IDENT; jne 2f
    inc esi
    mov edx, dword ptr [rdi + TOK_OFF_BINDING]
    test edx, edx; jz 1f
    cmp edx, esi; je 2f
    mov esi, -1
1:  mov dword ptr [rdi + TOK_OFF_BINDING], esi
2:  ret

# find_var(rdi=name_ptr, rsi=name_len) -> rax (var_idx or -1, searches innermost first)
find_var:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, qword ptr [rip + g_var_count]
    dec rbx
.Lfv_loop:
    cmp rbx, 0
    jl .Lfv_none
    mov rax, rbx
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_NAME_LEN]
    cmp r13d, ecx
    jne .Lfv_next
    mov rdx, qword ptr [rax + VAR_OFF_NAME_PTR]
    test r13d, r13d
    jz .Lfv_found
    mov r8b, byte ptr [r12]
    cmp r8b, byte ptr [rdx]
    jne .Lfv_next
    mov rdi, r12
    mov rsi, r13
    call slice_eq
    test eax, eax
    jnz .Lfv_found
.Lfv_next:
    dec rbx
    jmp .Lfv_loop
.Lfv_found:
    mov rax, rbx
    jmp .Lfv_ret
.Lfv_none:
    mov rax, -1
.Lfv_ret:
    pop r13
    pop r12
    pop rbx
    ret

# add_var(rdi=tok_idx, esi=type_id, edx=flags) -> rax (var_idx)
add_var:
    push rbx
    push r12
    push r13
    mov r12, rdi            # tok_idx
    mov r13d, esi           # type_id
    mov ebx, edx            # flags

    # Allocate stack slot AND monotonic unique per-function var_id
    mov rax, qword ptr [rip + s_cur_stack_off]
    sub rax, 8
    mov qword ptr [rip + s_cur_stack_off], rax
    mov r8d, eax            # stack_off (negative)

    mov r11, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    push r11                # save unique var_id

    mov rcx, r12
    shl rcx, TOK_SHIFT
    add rcx, qword ptr [rip + g_toks]
    mov r9, qword ptr [rcx + TOK_OFF_PTR]
    mov r10d, dword ptr [rcx + TOK_OFF_LEN]

    mov rax, qword ptr [rip + g_var_count]
    mov r11, rax
    inc r11
    mov qword ptr [rip + g_var_count], r11

    mov rdx, rax
    shl rdx, VAR_SHIFT
    add rdx, qword ptr [rip + g_vars]
    mov qword ptr [rdx + VAR_OFF_NAME_PTR], r9
    mov dword ptr [rdx + VAR_OFF_NAME_LEN], r10d
    mov dword ptr [rdx + VAR_OFF_DEF_TOK], r12d
    mov dword ptr [rdx + VAR_OFF_TYPE], r13d
    mov dword ptr [rdx + VAR_OFF_FLAGS], ebx
    mov rcx, qword ptr [rip + g_scope_depth]
    mov dword ptr [rdx + VAR_OFF_SCOPE], ecx
    mov dword ptr [rdx + VAR_OFF_STACKOFF], r8d
    mov rcx, qword ptr [rip + g_cur_fn_tok]
    mov dword ptr [rdx + VAR_OFF_OWNER_FN], ecx
    mov dword ptr [rdx + VAR_OFF_VEC_BORROWS], 0
    pop rcx
    mov dword ptr [rdx + VAR_OFF_ID], ecx
    mov dword ptr [rdx + SEM_SYNC_FREED], 0
    mov qword ptr [rdx + SEM_SYNC_OWNER], 0

    # Record the type for codegen layout; slices also reserve a hidden length variable
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    add r9, rcx
    mov dword ptr [r8 + r9 * 4], r13d
    xor r10d, r10d
    test ebx, FLAG_MUT
    setz r10b
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], r10b
    # Aggregates (data enums, structs): flag function; params are passed by reference (pointer)
    push rax
    mov edi, r13d
    call ty_agg_size
    test eax, eax
    pop rax
    jz .Lav_chk_slice
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz 1f
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
1:  test ebx, FLAG_PARAM
    jz .Lav_done
    mov ecx, r13d
    or ecx, VMETA_BYREF
    mov dword ptr [r8 + r9 * 4], ecx
    jmp .Lav_done
.Lav_chk_slice:
    movzx r10d, r13b
    cmp r10d, TY_SLICE_BASE
    jb .Lav_done
    cmp r10d, TY_ARRAY_BASE + 16
    jae .Lav_done
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz .Lav_flagged
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
.Lav_flagged:
    cmp r10d, TY_ARRAY_BASE
    jae .Lav_done
    inc qword ptr [rip + s_fn_var_total]
    mov dword ptr [r8 + r9 * 4 + 4], TY_I64
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF + 1], 0
.Lav_done:
    SEM_LSP_DECLARE r12d

    pop r13
    pop r12
    pop rbx
    ret

# sema_alloc_temp_var(edi=type) -> eax (unique per-function var_id)
sema_alloc_temp_var:
    push rbx
    push r12
    mov r12d, edi
    mov rbx, qword ptr [rip + s_fn_var_total]
    inc qword ptr [rip + s_fn_var_total]
    sub qword ptr [rip + s_cur_stack_off], 8
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    add r9, rbx
    mov dword ptr [r8 + r9 * 4], r12d
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 0
    mov edi, r12d
    call ty_sret_size
    test eax, eax
    jz 1f
    mov r11, qword ptr [rip + s_cur_fnsym]
    test r11, r11
    jz 1f
    or dword ptr [r11 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
1:  mov eax, ebx
    pop r12
    pop rbx
    ret

# process_directive(rdi=node_ptr)
process_directive:
    push rbx
    push r12
    mov rbx, rdi
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r12, rax            # directive name tok

    # @singleCore (the older spelling @single_core is still accepted)
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_single_core]
    call slice_eq_cstr
    test eax, eax
    jnz .Lpd_set_single
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_single_core_old]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_chk_target
.Lpd_set_single:
    mov qword ptr [rip + g_single_core], 1
    jmp .Lpd_done

.Lpd_chk_target:
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_luma]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_chk_target2
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1
    je .Lpd_done
    push rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_STRING
    jne .Lpd_luma_chk
    inc rdi
    sub esi, 2
.Lpd_luma_chk:
    call version_check_min
    pop rdi                 # arg tok idx
    test eax, eax
    jz .Lpd_done
    # Compiler too old for @luma("...") -> E0502
    lea rsi, [rip + .Le_ver_code]
    lea rdx, [rip + .Le_ver_title]
    lea rcx, [rip + .Le_ver_cause]
    lea r8, [rip + .Le_ver_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Lpd_done

.Lpd_chk_target2:
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_target]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_done

    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1
    je .Lpd_done
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    # Strip quotes if string token
    cmp dword ptr [rax + TOK_OFF_KIND], TOK_STRING
    jne .Lpd_tcmp
    inc rdi
    sub esi, 2
.Lpd_tcmp:
    call target_parse_slice
    cmp eax, -1
    je .Lpd_done
    mov qword ptr [rip + g_target], rax
.Lpd_done:
    pop r12
    pop rbx
    ret

