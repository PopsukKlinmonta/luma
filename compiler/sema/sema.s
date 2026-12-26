# compiler/sema/sema.s - Type Checker & Default Memory-Safety Verifier
# Enforces:
#   - Safe & immutable bindings by default (`let x = 1;`)
#   - Explicit `let mut` for mutable bindings
#   - Explicit `unsafe { ... }` gate for `unsafe let`, `unsafe fn`, `mem_read`, `mem_write`
#   - Strict type checking, arity checking, scope resolution
#   - `@single_core` and `@target("...")` directive processing
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_BSS
.p2align 3
s_cur_ret_type:  .quad 0
s_cur_stack_off: .quad 0    # grows downward: -8, -16, ...
s_in_unsafe:     .quad 0    # nesting depth of unsafe blocks/fns
s_loop_depth:    .quad 0    # nesting depth of while/for loops
s_fn_var_total:  .quad 0    # monotonic per-function unique var_id counter
.global g_recv_used
g_recv_used:     .quad 0    # network receive buffers can be reused at the same address
s_cur_fnsym:     .quad 0    # FnSym of the function being checked
s_fn_meta_base:  .quad 0    # this function's first entry in g_var_meta
s_narrow_cnt:    .quad 0    # active null-narrowing stack depth
s_narrow_id:     .space 64 * 4
s_narrow_ty:     .space 64 * 4
s_try_depth:     .quad 0    # nesting depth of try { ... } blocks
s_try_err_ty:    .quad 0    # inferred error type E for current try block

SEC_TEXT

# find_fn(rdi=name_ptr, rsi=name_len) -> rax (fn_idx or -1)
# Sees the functions of module g_cur_mod and the functions it imports.
.global sema_find_fn
sema_find_fn:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
    mov r14, qword ptr [rip + g_fn_count]
.Lff_loop:
    cmp rbx, r14
    jae .Lff_imports
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lff_next
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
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
    lea rcx, [rip + g_imp_tab]
    movsxd rax, dword ptr [rcx + rax + IMP_OFF_FN]
    jmp .Lff_ret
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
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.Lfi_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lfi_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], 0
    jl .Lfi_next
    mov ecx, dword ptr [rax + IMP_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lfi_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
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
    pop r13
    pop r12
    pop rbx
    ret

# sema_find_ns_import(rdi=name_ptr, rsi=name_len) -> rax: namespace import index in g_imp_tab, or -1
sema_find_ns_import:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
.Lfni_loop:
    cmp rbx, qword ptr [rip + g_imp_count]
    jae .Lfni_none
    mov rax, rbx
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    add rax, rcx
    cmp dword ptr [rax + IMP_OFF_FN], -2
    jne .Lfni_next
    mov ecx, dword ptr [rax + IMP_OFF_MOD]
    cmp rcx, qword ptr [rip + g_cur_mod]
    jne .Lfni_next
    mov eax, dword ptr [rax + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + TOK_OFF_PTR]
    mov ecx, dword ptr [rax + TOK_OFF_LEN]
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
    pop r13
    pop r12
    pop rbx
    ret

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
    lea rax, [rip + g_imp_tab]
    add r12, rax                            # r12 = import entry

    # Namespace import (`import * as ns from "..."` / `import ns from "..."`)
    cmp dword ptr [r12 + IMP_OFF_REMOTE], -1
    je .Lri_ns

    # Named import from built-in "net", "fs", or "os" module
    cmp dword ptr [r12 + IMP_OFF_TARGET], MOD_BUILTIN_NET
    je .Lri_net_named
    cmp dword ptr [r12 + IMP_OFF_TARGET], MOD_BUILTIN_FS
    je .Lri_fs_named
    cmp dword ptr [r12 + IMP_OFF_TARGET], MOD_BUILTIN_OS
    je .Lri_os_named
    cmp dword ptr [r12 + IMP_OFF_TARGET], MOD_BUILTIN_MATH
    je .Lri_math_named
    cmp dword ptr [r12 + IMP_OFF_TARGET], MOD_BUILTIN_UEFI
    je .Lri_uefi_named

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
    js .Lri_missing
    cmp r13, 0x10000
    jae .Lri_missing
    mov rax, r13
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx ecx, byte ptr [rax + FN_OFF_MOD]
    cmp ecx, dword ptr [r12 + IMP_OFF_TARGET]
    jne .Lri_missing                        # imported there, not defined there
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT
    jz .Lri_private
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    test rax, rax
    jns .Lri_dup
    mov dword ptr [r12 + IMP_OFF_FN], r13d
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
    lea rcx, [rip + g_imp_tab]
    mov r9d, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    inc r9
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_imp_title]
    lea rcx, [rip + .Le_dup_imp_cause]
    lea r8, [rip + .Le_dup_imp_help]
    jmp .Lri_report

.Lri_net_named:
    lea rdx, [rip + .Lbi_net_tab]
    jmp .Lri_bi_named
.Lri_fs_named:
    lea rdx, [rip + .Lbi_fs_tab]
    jmp .Lri_bi_named
.Lri_os_named:
    lea rdx, [rip + .Lbi_os_tab]
    jmp .Lri_bi_named
.Lri_math_named:
    lea rdx, [rip + .Lbi_math_tab]
    jmp .Lri_bi_named
.Lri_uefi_named:
    lea rdx, [rip + .Lbi_uefi_tab]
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
    mov eax, dword ptr [r12 + IMP_OFF_LOCAL]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    test rax, rax
    jns .Lri_dup
    mov dword ptr [r12 + IMP_OFF_FN], r13d
    jmp .Lri_next
.Lri_dup:
    mov r13, rax
    mov edi, dword ptr [r12 + IMP_OFF_LOCAL]
    call sema_def_tok_of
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
    mov r9d, dword ptr [rax + FN_OFF_DEF_TOK]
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
    lea rcx, [rip + g_imp_tab]
    mov eax, dword ptr [rcx + rax + IMP_OFF_LOCAL]
    ret
2:  mov eax, edx
    ret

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
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + VAR_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + VAR_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz .Lfv_found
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
    mov dword ptr [rdx + VAR_OFF_USE_TOK], -1
    pop rcx
    mov dword ptr [rdx + VAR_OFF_ID], ecx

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
    call ty_agg_size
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

# sema_run() -> rax (0 ok, -1 err)
.global sema_run
sema_run:
    mov qword ptr [rip + g_recv_used], 0
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    # --- Pass 1: Process directives & register all functions ---
    mov rax, qword ptr [rip + g_root_node]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r12, qword ptr [rax + NODE_OFF_A]   # first top-level node idx

.Ls1_loop:
    cmp r12, -1
    je .Ls1_done
    mov r13, r12
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]      # r13 = node ptr

    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_DIRECTIVE
    jne .Ls1_chk_fn
    mov rdi, r13
    call process_directive
    jmp .Ls1_next

.Ls1_chk_fn:
    cmp eax, NODE_FN
    jne .Ls1_next

    mov edi, dword ptr [r13 + NODE_OFF_TOK]
    call mod_of_tok
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, dword ptr [r13 + NODE_OFF_TOK]
    mov r14, rax                            # def_tok
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    push rdi
    push rsi
    call sema_find_fn
    pop rsi
    pop rdi
    cmp rax, -1
    je .Ls1_reg_fn

    # Duplicate function error E0202
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov r9d, dword ptr [rax + FN_OFF_DEF_TOK]
    inc r9                  # def_tok_plus1
    mov rdi, r14
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_fn_title]
    lea rcx, [rip + .Le_dup_fn_cause]
    lea r8, [rip + .Le_dup_fn_help]
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Ls1_next

.Ls1_reg_fn:
    mov rbx, qword ptr [rip + g_fn_count]
    mov rcx, rbx
    inc rcx
    mov qword ptr [rip + g_fn_count], rcx

    mov dword ptr [r13 + NODE_OFF_SYM], ebx # record fn_idx on NODE_FN

    mov r15, rbx
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]        # r15 = FnSym ptr
    mov qword ptr [r15 + FN_OFF_NAME_PTR], rdi
    mov dword ptr [r15 + FN_OFF_NAME_LEN], esi
    mov dword ptr [r15 + FN_OFF_DEF_TOK], r14d
    mov dword ptr [r15 + FN_OFF_NODE], r12d
    mov eax, dword ptr [r13 + NODE_OFF_C]
    mov dword ptr [r15 + FN_OFF_RET_TYPE], eax
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov eax, dword ptr [r13 + NODE_OFF_FLAGS]
    mov dword ptr [r15 + FN_OFF_FLAGS], eax
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_VMETA], 0
    mov dword ptr [r15 + FN_OFF_CALLED], 0
    mov rax, qword ptr [rip + g_cur_mod]
    mov byte ptr [r15 + FN_OFF_MOD], al

    # Functions return scalars only for now
    mov eax, dword ptr [r15 + FN_OFF_RET_TYPE]
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Ls1_ret_ok
    cmp ecx, TY_ARRAY_BASE + 16
    jae .Ls1_ret_ok
    mov rdi, r14
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_ret_title]
    lea rcx, [rip + .Le_arr_ret_cause]
    lea r8, [rip + .Le_arr_ret_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Ls1_ret_ok:
    # Aggregate return values use a hidden sret pointer in ABI reg 0
    mov edi, dword ptr [r15 + FN_OFF_RET_TYPE]
    call ty_agg_size
    xor ebx, ebx                            # ABI slots
    test eax, eax
    jz .Ls1_no_sret
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_HAS_ARR
    mov ebx, 1
.Ls1_no_sret:

    # Copy up to 8 param types; count ABI registers (a slice uses two)
    mov rcx, qword ptr [r13 + NODE_OFF_A]   # first param node idx
    xor edx, edx
.Ls1_pt_loop:
    cmp rcx, -1
    je .Ls1_pt_done
    mov rax, rcx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r8d, dword ptr [rax + NODE_OFF_TYPE]
    inc ebx
    movzx r9d, r8b
    cmp r9d, TY_SLICE_BASE
    jb .Ls1_pt_store
    cmp r9d, TY_ARRAY_BASE + 16
    jae .Ls1_pt_store
    cmp r9d, TY_ARRAY_BASE
    jae .Ls1_pt_array
    inc ebx
    or dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
    jmp .Ls1_pt_store
.Ls1_pt_array:
    push rax
    push rcx
    push rdx
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_param_title]
    lea rcx, [rip + .Le_arr_param_cause]
    lea r8, [rip + .Le_arr_param_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
    pop rdx
    pop rcx
    pop rax
    mov r8d, TY_I64
.Ls1_pt_store:
    cmp edx, 8
    jae .Ls1_pt_next
    mov byte ptr [r15 + FN_OFF_PTYPES + rdx], r8b
    inc edx
.Ls1_pt_next:
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Ls1_pt_loop

.Ls1_pt_done:
    # Luma functions pass up to 6 register args; extern "C" functions support up to 16 scalar args
    test dword ptr [r15 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Ls1_pt_extern_chk
    cmp ebx, 6
    jbe .Ls1_next
    jmp .Ls1_pt_too_many
.Ls1_pt_extern_chk:
    cmp ebx, 16
    jbe .Ls1_next
.Ls1_pt_too_many:
    mov rdi, r14
    lea rsi, [rip + .Le_np_code]
    lea rdx, [rip + .Le_np_title]
    lea rcx, [rip + .Le_np_cause]
    lea r8, [rip + .Le_np_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8

.Ls1_next:
    movsxd r12, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Ls1_loop

.Ls1_done:
    call resolve_imports

    # --- Pass 2: Type-check & safety-check every function body ---
    xor r12d, r12d
.Ls2_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Ls2_done

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]        # r13 = FnSym ptr
    movzx edi, byte ptr [r13 + FN_OFF_MOD]
    call mod_set

    # Extern declarations have no body to check
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Ls2_next

    # Set current enclosing function for rich 'used by:' diagnostics
    mov eax, dword ptr [r13 + FN_OFF_DEF_TOK]
    inc eax
    mov qword ptr [rip + g_cur_fn_tok], rax

    mov eax, dword ptr [r13 + FN_OFF_RET_TYPE]
    mov qword ptr [rip + s_cur_ret_type], rax
    mov qword ptr [rip + g_var_count], 0
    mov qword ptr [rip + g_scope_depth], 0
    mov qword ptr [rip + s_cur_stack_off], 0
    mov qword ptr [rip + s_loop_depth], 0
    mov qword ptr [rip + s_fn_var_total], 0
    mov qword ptr [rip + s_narrow_cnt], 0
    mov qword ptr [rip + s_try_depth], 0
    mov qword ptr [rip + s_try_err_ty], TY_UNKNOWN
    mov qword ptr [rip + s_cur_fnsym], r13
    mov rax, qword ptr [rip + g_vmeta_count]
    mov qword ptr [rip + s_fn_meta_base], rax
    mov dword ptr [r13 + FN_OFF_VMETA], eax

    # If function itself is `unsafe fn`, start with s_in_unsafe = 1
    xor eax, eax
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_UNSAFE
    jz .Ls2_set_un
    mov eax, 1
.Ls2_set_un:
    mov qword ptr [rip + s_in_unsafe], rax

    # Register function parameters in scope 0
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, rax                            # r14 = NODE_FN ptr
    mov r15, qword ptr [r14 + NODE_OFF_A]   # first param node idx

    # Aggregate-returning functions reserve var_id 0 for the hidden sret pointer
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Ls2_param_loop
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + s_fn_meta_base]
    mov byte ptr [r8 + r9 + VMETA_IMM_OFF], 1

.Ls2_param_loop:
    cmp r15, -1
    je .Ls2_body
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rbx + NODE_OFF_TYPE]
    mov edx, dword ptr [rbx + NODE_OFF_FLAGS]
    and edx, FLAG_MUT
    test edx, edx
    jz 1f
    # `mut` parameters are supported for struct, Vec<T>, StringBuilder, Map<K, V>, and Set<T>
    movzx eax, sil
    cmp eax, TY_SB
    jb 2f
    cmp eax, TY_SLICE_BASE
    jb 1f
    cmp esi, TY_STRUCT_BASE
    jb 2f
    cmp esi, TY_ENUM_BASE
    jb 1f
2:  push rsi
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_mut_param_title]
    lea rcx, [rip + .Le_mut_param_cause]
    lea r8, [rip + .Le_mut_param_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rsi
    xor edx, edx
1:  or edx, FLAG_PARAM
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_STACKOFF]
    mov dword ptr [rbx + NODE_OFF_AUX], ecx # save param stack offset on NODE_PARAM
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [rbx + NODE_OFF_SYM], ecx # save unique param var_id on NODE_PARAM
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Ls2_param_loop

.Ls2_body:
    mov rdi, qword ptr [r14 + NODE_OFF_B]   # body NODE_BLOCK idx
    call sema_block

    # Compute 16-byte aligned stack frame size & store total unique var_ids
    mov rax, qword ptr [rip + s_fn_var_total]
    mov word ptr [r13 + FN_OFF_NVARS], ax
    add qword ptr [rip + g_vmeta_count], rax
    mov rax, qword ptr [rip + s_cur_stack_off]
    neg rax
    add rax, 15
    and rax, -16
    mov dword ptr [r13 + FN_OFF_FRAME], eax

.Ls2_next:
    inc r12
    jmp .Ls2_loop

.Ls2_done:
    xor edi, edi
    call mod_set
    cmp qword ptr [rip + g_err_count], 0
    jne .Ls_fail
    xor eax, eax
    jmp .Ls_ret
.Ls_fail:
    mov rax, -1
.Ls_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_block(rdi=block_node_idx)
sema_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lsb_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]

    # Save scope, var_count, and null-narrowing stack depth
    mov r13, qword ptr [rip + g_var_count]
    push qword ptr [rip + s_narrow_cnt]
    inc qword ptr [rip + g_scope_depth]

    # Track unsafe block entry
    xor r14d, r14d
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE
    jz .Lsb_walk
    mov r14d, 1
    inc qword ptr [rip + s_in_unsafe]

.Lsb_walk:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsb_loop:
    cmp rbx, -1
    je .Lsb_exit
    mov rdi, rbx
    call sema_stmt
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsb_loop

.Lsb_exit:
    test r14d, r14d
    jz .Lsb_pop_scope
    dec qword ptr [rip + s_in_unsafe]
.Lsb_pop_scope:
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + s_narrow_cnt]
    mov qword ptr [rip + g_var_count], r13
.Lsb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_stmt(rdi=stmt_node_idx)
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
    call sema_block
    jmp .Lss_ret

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
    # Evaluate init expression first
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    jmp .Lss_ret

.Lss_assign:
    # Check RHS first (array literals are checked against the variable's type later)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ARRAY_LIT
    je .Lss_as_lookup
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_as_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_as_mut:
    # Safety Check 2: immutable by default
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_as_type
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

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
    jne .Lss_ret
    jmp .Lss_as_type_err
.Lss_as_coerce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [rbx + VAR_OFF_TYPE]
    call sema_coerce
    cmp eax, -1
    je .Lss_as_type_err
    # Reassigning an optional T? invalidates any active null-narrowing for that variable
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    cmp eax, TY_OPT_BASE
    jb .Lss_ret
    cmp eax, TY_RES_BASE
    jae .Lss_ret
    mov edi, dword ptr [rbx + VAR_OFF_ID]
    xor esi, esi
    call sema_narrow_push
    jmp .Lss_ret
.Lss_as_type_err:
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_as_title]
    lea rcx, [rip + .Le_ty_as_cause]
    lea r8, [rip + .Le_ty_as_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_return:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je .Lss_ret_void
    call sema_expr
    mov r13d, eax
    mov rax, qword ptr [rip + s_cur_ret_type]
    cmp eax, TY_VOID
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_ret_void:
    jmp .Lss_ret

.Lss_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    # Then block: push all `v != null` narrowings implied when condition is true
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    pop qword ptr [rip + s_narrow_cnt]
    # Else branch: push all `v == null` narrowings implied when condition is false
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_if_guard
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_stmt
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lss_ret
.Lss_if_guard:
    # Early-exit guard: `if (p == null || q == null) { return ...; }` narrows for rest of block
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block_exits
    test eax, eax
    jz .Lss_ret
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_false_cond
    jmp .Lss_ret

.Lss_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_narrow_from_true_cond
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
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
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je .Lss_for_step
    call sema_expr
.Lss_for_step:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_for_body
    call sema_stmt
.Lss_for_body:
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call sema_block
    dec qword ptr [rip + s_loop_depth]

    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_for_range:
    # Evaluate start & end bounds in enclosing scope; the loop variable gets their common type
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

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

    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + s_loop_depth]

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
    movzx ecx, al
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lss_ret
    jmp .Lss_ia_index
.Lss_ia_array:
    test dword ptr [rbx + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_ia_index
    mov r9d, dword ptr [rbx + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ia_index
.Lss_ia_notidx:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_noindex_title]
    lea rcx, [rip + .Le_noindex_cause]
    lea r8, [rip + .Le_noindex_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_ia_index:
    mov rdi, r12
    call sema_index_expr
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    mov r13d, eax                           # element type
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_ia_coerce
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

# `for (let v of xs) { ... }`
.Lss_for_each:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lss_fe_bad
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    movzx ecx, al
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    mov esi, r13d
    and esi, 15
    mov edx, dword ptr [r12 + NODE_OFF_FLAGS]
    call add_var
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rax + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
    dec qword ptr [rip + g_scope_depth]
    pop qword ptr [rip + g_var_count]
    jmp .Lss_ret

.Lss_brk_cnt:
    cmp qword ptr [rip + s_loop_depth], 0
    jne .Lss_ret
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_loop_code]
    lea rdx, [rip + .Le_loop_title]
    lea rcx, [rip + .Le_loop_cause]
    lea r8, [rip + .Le_loop_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret

.Lss_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    jmp .Lss_ret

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
    call sema_block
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    jne .Lss_fa_notmut
    mov rdi, rbx
    call sema_var_ref
    test rax, rax
    jz .Lss_fa_base
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz .Lss_fa_base
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_fa_base
.Lss_fa_notmut:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lss_fa_base:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_ASSIGN
    je .Lss_fa_coerce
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_fa_nostruct:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_not_struct_title]
    lea rcx, [rip + .Le_not_struct_cause]
    lea r8, [rip + .Le_not_struct_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lss_ret
.Lss_fa_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lss_ret:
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
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    cmp r13d, TY_NULL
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    jae .Lsw_enum_case
    cmp r13d, TY_RES_BASE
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsw_rb_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
    jmp .Lsw_case_next

.Lsw_enum_qual:
    mov rax, qword ptr [rbx + NODE_OFF_D]
    cmp rax, -1
    je .Lsw_enum_var
    # Verify qualified enum name matches scrutinee enum
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call enum_find
    mov ecx, r13d
    sub ecx, TY_ENUM_BASE
    cmp eax, ecx
    je .Lsw_enum_var
    mov edi, dword ptr [rbx + NODE_OFF_D]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sw_enum_title]
    lea rcx, [rip + .Le_sw_enum_cause]
    lea r8, [rip + .Le_sw_pat_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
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
    bts r14, rax                            # mark variant covered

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lsw_bind_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lsw_sc_body:
    mov rdi, qword ptr [rbx + NODE_OFF_C]
    call sema_block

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
    call sema_block
    jmp .Lsw_ret

.Lsw_chk_exhaust:
    cmp r13d, TY_ENUM_BASE
    jae .Lsw_exh_enum
    cmp r13d, TY_RES_BASE
    jb .Lsw_ret
    cmp r13d, TY_STRUCT_BASE
    jae .Lsw_ret
    mov rax, 3                              # Result<T, E> requires both ok(0) and err(1)
    jmp .Lsw_exh_cmp
.Lsw_exh_enum:
    mov eax, r13d
    sub eax, TY_ENUM_BASE
    shl rax, ENUM_SHIFT
    lea rcx, [rip + g_enums]
    mov ecx, dword ptr [rcx + rax + ENUM_OFF_VCOUNT]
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
    # Non-exhaustive enum switch -> E0404
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_exh_code]
    lea rdx, [rip + .Le_exh_title]
    lea rcx, [rip + .Le_exh_cause]
    lea r8, [rip + .Le_exh_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lsw_ret:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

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
    # Contextual `Vec.new()` / `Map.new()` / `Set.new()` constructor: adopt expected collection type
    cmp eax, NODE_CALL
    jne .Lco_not_vnew
    cmp dword ptr [rbx + NODE_OFF_SYM], BUILTIN_VEC_NEW
    jne .Lco_not_vnew
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_UNKNOWN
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
    # Target is optional T? (TY_OPT_BASE..TY_RES_BASE-1): accept null or wrap inner T in-place
    cmp r12d, TY_OPT_BASE
    jb .Lco_not_opt
    cmp r12d, TY_RES_BASE
    jae .Lco_not_opt
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_NULL
    je .Lco_opt_null
    # Wrap scalar expr in-place into NODE_OPT_WRAP
    push rdi                                # save expr_idx
    mov esi, r12d
    sub esi, TY_OPT_BASE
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
    movq xmm0, qword ptr [rbx + NODE_OFF_A]
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    mov qword ptr [rbx + NODE_OFF_A], rax
    mov dword ptr [rbx + NODE_OFF_TYPE], TY_F32
    jmp .Lco_ok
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, -2
    jmp .Lco_ret
.Lco_widen:
    mov edi, dword ptr [rbx + NODE_OFF_TYPE]
    mov esi, r12d
    call ty_can_widen
    test eax, eax
    jnz .Lco_ok
.Lco_bad:
    mov eax, -1
    jmp .Lco_ret
.Lco_ok:
    xor eax, eax
.Lco_ret:
    pop r12
    pop rbx
    ret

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
    mov eax, r15d
    jmp .Lsu_ret
.Lsu_try_rev:
    mov edi, r15d
    mov esi, r14d
    call ty_can_widen
    test eax, eax
    jz .Lsu_fail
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    xor eax, eax
    jmp .Lsvr_ret
.Lsvr_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov r15d, TY_I64
    jmp .Lsal_ok
.Lsal_len_err:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arrcount_title]
    lea rcx, [rip + .Le_arrcount_cause]
    lea r8, [rip + .Le_arrcount_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    jne .Lssa_bad
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lssa_ok
.Lssa_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_slicearg_title]
    lea rcx, [rip + .Le_slicearg_cause]
    lea r8, [rip + .Le_slicearg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lssa_ok:
    pop r13
    pop r12
    pop rbx
    ret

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
    jmp .Lse_i64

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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

# `xs[i]` (array, slice, or str byte index -> u8)
.Lse_index:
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
    movzx ecx, al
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
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    and eax, 15
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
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
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

# `xs.len()` -> i64 (array, slice, or str)
.Lse_len:
    mov rdi, r12
    call sema_var_ref
    test rax, rax
    jz .Lse_i64
    mov rbx, rax
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_i64

.Lse_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    call find_var
    cmp rax, -1
    jne .Lse_id_found

    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_id_found:
    mov rbx, rax
    shl rbx, VAR_SHIFT
    add rbx, qword ptr [rip + g_vars]
    mov ecx, dword ptr [rbx + VAR_OFF_ID]
    mov dword ptr [r12 + NODE_OFF_SYM], ecx # store unique per-function var_id
    mov ecx, dword ptr [rbx + VAR_OFF_STACKOFF]
    mov dword ptr [r12 + NODE_OFF_AUX], ecx
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
    jmp .Lse_ret

.Lse_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_un_typed:
    mov dword ptr [r12 + NODE_OFF_TYPE], r13d
    mov eax, r13d
    jmp .Lse_ret
.Lse_un_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_binary:
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_AND
    je .Lse_bin_logic
    cmp ecx, TOK_OR
    je .Lse_bin_logic
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # lhs type
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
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
    cmp r13d, TY_OPT_BASE; jb .Lse_bin_unify
    cmp r13d, TY_RES_BASE; jae .Lse_bin_unify
    mov dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    jmp .Lse_bin_bool
.Lse_nc_a_null:
    cmp r14d, TY_OPT_BASE; jb .Lse_bin_unify
    cmp r14d, TY_RES_BASE; jae .Lse_bin_unify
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    cmp r15d, TY_UNKNOWN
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
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    push qword ptr [rip + s_narrow_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_AND
    jne 2f
    call sema_narrow_from_true_cond
    jmp 1f
2:  call sema_narrow_from_false_cond
1:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    pop qword ptr [rip + s_narrow_cnt]
    jmp .Lse_bin_cmp
.Lse_bin_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_op_title]
    lea rcx, [rip + .Le_ty_op_cause]
    lea r8, [rip + .Le_ty_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bin_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

# --- Function Call Resolution & Safety Gate ---
.Lse_call:
    # Intercept `fnPtr(funcName)` before evaluating args as variables
    cmp qword ptr [r12 + NODE_OFF_B], 0
    jne .Lse_c_args_start
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_c_args_start
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    lea rdx, [rip + .Lbi_fn_ptr]
    call slice_eq_cstr
    test eax, eax
    jnz .Lse_bi_fn_ptr

.Lse_c_args_start:
    # First type-check all argument expressions
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lse_c_args:
    cmp r13, -1
    je .Lse_c_lookup
    mov rdi, r13
    call sema_expr
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_c_args

.Lse_c_lookup:
    # Type-qualified `T.parse(s)`, `Vec<T>.new()`, `StringBuilder.new()` pre-tagged by parser
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INT_PARSE
    je .Lse_bi_int_parse
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_NEW
    je .Lse_bi_vec_new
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
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    cmp rax, -1
    je .Lse_c_undef
    cmp rax, 0x10000
    jae .Lse_bi_net
    jmp .Lse_c_user

.Lse_c_ns:
    dec rax                                 # ns_tok
    mov rbx, rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_ns_import
    test rax, rax
    js .Lse_c_ns_undef
    shl rax, IMP_SHIFT
    lea rcx, [rip + g_imp_tab]
    mov eax, dword ptr [rcx + rax + IMP_OFF_TARGET]
    cmp eax, MOD_BUILTIN_NET
    je .Lse_c_ns_net
    cmp eax, MOD_BUILTIN_FS
    je .Lse_c_ns_fs
    cmp eax, MOD_BUILTIN_OS
    je .Lse_c_ns_os
    cmp eax, MOD_BUILTIN_MATH
    je .Lse_c_ns_math
    cmp eax, MOD_BUILTIN_UEFI
    je .Lse_c_ns_uefi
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
    cmp rax, 0x10000
    jae .Lse_c_undef
    mov rcx, rax
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    movzx edx, byte ptr [rcx + FN_OFF_MOD]
    cmp edx, ebx
    jne .Lse_c_undef
    test dword ptr [rcx + FN_OFF_FLAGS], FLAG_EXPORT
    jnz .Lse_c_user
    jmp .Lse_c_undef
.Lse_c_ns_net:
    mov rdi, r14
    mov rsi, r15
    call sema_net_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_fs:
    mov rdi, r14
    mov rsi, r15
    call sema_fs_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_os:
    mov rdi, r14
    mov rsi, r15
    call sema_os_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_math:
    mov rdi, r14
    mov rsi, r15
    lea rdx, [rip + .Lbi_math_tab]
    call sema_tab_builtin_by_name
    test eax, eax
    jnz .Lse_bi_net
    jmp .Lse_c_undef
.Lse_c_ns_uefi:
    mov rdi, r14
    mov rsi, r15
    call sema_uefi_builtin_by_name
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
    mov edi, ebx
    lea rsi, [rip + .Le_undef_var_code]
    lea rdx, [rip + .Le_undef_var_title]
    lea rcx, [rip + .Le_undef_var_cause]
    lea r8, [rip + .Le_undef_var_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_print_title]
    lea rcx, [rip + .Le_print_cause]
    lea r8, [rip + .Le_print_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_str_eq:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_EQ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne .Lse_arity_err_bi
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lse_bse_tyerr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne .Lse_bse_ok
.Lse_bse_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bse_ok:
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_bi_panic:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PANIC
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
2:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_x86_check:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_LINUX_ARM64;   je 1f
    cmp rax, TARGET_MACOS_ARM64;   je 1f
    cmp rax, TARGET_UEFI_ARM64;    je 1f
    cmp rax, TARGET_WINDOWS_ARM64; je 1f
    cmp rax, TARGET_WINDOWS_ARM32; je 1f
    cmp rax, TARGET_RISCV64;     je 1f
    cmp rax, TARGET_RISCV32;     je 1f
    cmp rax, TARGET_ARM_CM;      je 1f
    cmp rax, TARGET_LINUX_ARM32; je 1f
    cmp rax, TARGET_XTENSA;      je 1f
    ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_port_title]
    lea rcx, [rip + .Le_port_cause]
    lea r8, [rip + .Le_port_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    ret

.Lse_bi_inb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_INB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_U8
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  call .Lse_bi_x86_check
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_U16; call sema_coerce
    cmp eax, -1; jne 2f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
2:  mov eax, TY_U8
    jmp .Lse_ret

.Lse_bi_outb:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_OUTB
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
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
2:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_asm:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ASM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]; lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]; lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR
    je .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_asm_title]
    lea rcx, [rip + .Le_asm_cause]; lea r8, [rip + .Le_asm_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_bi_int_parse:
    # T.parse(s: str): Result<T, str>; AUX = target int type
    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, r14d
    mov esi, TY_STR
    call result_intern
    mov r15d, eax                           # res_ty = Result<T, str>
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d
    call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax   # hidden Result temp slot
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, r15d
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
    mov r13, qword ptr [r12 + NODE_OFF_B]
.Lse_m_args:
    cmp r13, -1
    je .Lse_method_after_args
    mov rdi, r13
    call sema_expr
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_m_args

.Lse_method_after_args:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax                           # receiver type
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # .toString() on StringBuilder, int, float, bool, str
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_to_string]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_to_string

    # StringBuilder methods (TY_SB)
    cmp r13d, TY_SB
    je .Lse_m_sb

    # Map<K, V> & Set<T> methods
    movzx eax, r13b
    cmp eax, TY_MAP
    je .Lse_m_map
    cmp eax, TY_SET
    je .Lse_m_set

    # Vec<T> methods (TY_VEC_BASE+1 .. TY_MAP-1)
    cmp r13d, TY_VEC_BASE + 1
    jb .Lse_m_chk_str
    cmp r13d, TY_MAP
    jb .Lse_m_vec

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
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_indexof]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_indexof
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_split]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_split
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_trim]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_trim
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_replace]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_replace
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_upper]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_upper
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_lower]
    call slice_eq_cstr; test eax, eax; jnz .Lse_m_str_lower

.Lse_m_unknown:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_m_undef_title]
    lea rcx, [rip + .Le_m_undef_cause]
    lea r8, [rip + .Le_m_undef_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, TY_STR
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
    mov rdi, r13; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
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
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_m_str_indexof:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_INDEX_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_OPT_BASE + TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR
    call sema_coerce
    cmp eax, -1
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    cmp ebx, BUILTIN_MATH_SQRT;      je .Lsbm_unary
    cmp ebx, BUILTIN_MATH_ABS;       je .Lsbm_unary
    cmp ebx, BUILTIN_NET_TCP_LISTEN; je .Lsbn_listen_bind
    cmp ebx, BUILTIN_NET_UDP_BIND;   je .Lsbn_listen_bind
    cmp ebx, BUILTIN_NET_TCP_ACCEPT; je .Lsbn_accept
    cmp ebx, BUILTIN_NET_CLOSE;      je .Lsbn_i64_1
    cmp ebx, BUILTIN_NET_TCP_CONNECT;je .Lsbn_str_i64
    cmp ebx, BUILTIN_NET_SEND;       je .Lsbn_i64_str
    cmp ebx, BUILTIN_NET_RECV;       je .Lsbn_recv
    cmp ebx, BUILTIN_NET_UDP_RECV;   je .Lsbn_recv
    cmp ebx, BUILTIN_NET_UDP_SENDTO; je .Lsbn_udp_sendto
    cmp ebx, BUILTIN_FS_READ_FILE;   je .Lsbf_read_file
    cmp ebx, BUILTIN_FS_WRITE_FILE;  je .Lsbf_write_file
    cmp ebx, BUILTIN_FS_EXISTS;      je .Lsbf_exists
    cmp ebx, BUILTIN_FS_REMOVE;      je .Lsbf_remove
    cmp ebx, BUILTIN_FS_READ_LINE;   je .Lsbf_read_line
    cmp ebx, BUILTIN_FS_READ_BYTES;  je .Lsbf_read_bytes
    cmp ebx, BUILTIN_FS_WRITE_BYTES; je .Lsbf_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;  je .Lsbf_write_bytes
    cmp ebx, BUILTIN_FS_MKDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_FS_RMDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_FS_IS_DIR;      je .Lsbf_exists
    cmp ebx, BUILTIN_FS_IS_FILE;     je .Lsbf_exists
    cmp ebx, BUILTIN_FS_FILE_SIZE;   je .Lsbf_remove
    cmp ebx, BUILTIN_FS_RENAME;      je .Lsbf_write_file
    cmp ebx, BUILTIN_FS_LIST_DIR;    je .Lsbf_list_dir
    cmp ebx, BUILTIN_OS_ARGC;        je .Lsbo_argc
    cmp ebx, BUILTIN_OS_ARG;         je .Lsbo_arg
    cmp ebx, BUILTIN_OS_ARG_STR;     je .Lsbo_arg_str
    cmp ebx, BUILTIN_OS_ENV;         je .Lsbo_env
    cmp ebx, BUILTIN_OS_NOW_MS;      je .Lsbo_now_ms
    cmp ebx, BUILTIN_OS_EXIT;        je .Lsbo_exit
    cmp ebx, BUILTIN_UEFI_ARCH;      je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_VENDOR;    je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_CMDLINE;   je .Lsbu_str
    cmp ebx, BUILTIN_UEFI_SPEC_MAJ;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_SPEC_MIN;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_FW_REV;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_MEM_BYTES; je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_READ_KEY;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_WAIT_KEY;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_SYSTAB;    je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_IMGH;      je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_CLEAR;     je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_REBOOT;    je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_SHUTDOWN;  je .Lsbu_void_0
    cmp ebx, BUILTIN_UEFI_SLEEP_MS;  je .Lsbu_void_i64
    cmp ebx, BUILTIN_UEFI_EN_CURSOR; je .Lsbu_void_bool
    cmp ebx, BUILTIN_UEFI_SETCOLOR;  je .Lsbu_void_2i64
    cmp ebx, BUILTIN_UEFI_SETCURSOR; je .Lsbu_void_2i64
    cmp ebx, BUILTIN_UEFI_FEXISTS;   je .Lsbu_bool_str
    cmp ebx, BUILTIN_UEFI_FSIZE;     je .Lsbu_i64_str
    cmp ebx, BUILTIN_UEFI_READFILE;  je .Lsbu_optstr_str
    cmp ebx, BUILTIN_UEFI_BOOTIMG;   je .Lsbu_i64_2str
    cmp ebx, BUILTIN_UEFI_GOP_W;     je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_H;     je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_STRIDE;je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_FMT;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_SIZE;  je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_GOP_FB;    je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_GOP_RECT;  je .Lsbu_void_5i64
    cmp ebx, BUILTIN_UEFI_ALLOC_PG;  je .Lsbu_unsafe_i64_1i64
    cmp ebx, BUILTIN_UEFI_FREE_PG;   je .Lsbu_unsafe_void_2i64
    cmp ebx, BUILTIN_UEFI_EXIT_BS;   je .Lsbu_unsafe_i64
    cmp ebx, BUILTIN_UEFI_LOC_PROTO; je .Lsbu_unsafe_i64_2i64
    cmp ebx, BUILTIN_UEFI_TIME_Y;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_MO;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_D;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_H;    je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_MI;   je .Lsbu_i64
    cmp ebx, BUILTIN_UEFI_TIME_S;    je .Lsbu_i64
    cmp ebx, BUILTIN_OS_PID;         je .Lsbo_now_ms
    cmp ebx, BUILTIN_OS_SLEEP_MS;    je .Lsbo_exit
    cmp ebx, BUILTIN_OS_CWD;         je .Lsbo_cwd
    cmp ebx, BUILTIN_OS_CHDIR;       je .Lsbf_remove
    cmp ebx, BUILTIN_OS_EXEC;        je .Lsbo_exec
    cmp ebx, BUILTIN_OS_EXEC_OUT;    je .Lsbo_exec_out
    jmp .Lse_arity_err_bi

# math.sqrt and math.abs preserve the argument precision.
.Lsbm_unary:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_F64 # recover from bad arguments
    cmp r13d, 1; jne .Lse_arity_err_bi
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne .Lsbn_tyerr
1:  mov dword ptr [r12 + NODE_OFF_TYPE], eax
    jmp .Lse_ret

# (port: i64) OR (ip: str, port: i64) -> i64
.Lsbn_listen_bind:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1
    je .Lsbn_i64_1
    cmp r13d, 2
    je .Lsbn_str_i64
    jmp .Lse_arity_err_bi

# (a: i64) -> i64
.Lsbn_accept:
    # A parallel accept loop can move the body to a separate worker frame.
    mov qword ptr [rip + g_recv_used], 1
.Lsbn_i64_1:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (ip: str, port: i64) -> i64
.Lsbn_str_i64:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, data: str) -> i64
.Lsbn_i64_str:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# (fd: i64, maxBytes: i64) -> str
.Lsbn_recv:
    mov qword ptr [rip + g_recv_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# (fd: i64, ip: str, port: i64, msg: str) -> i64
.Lsbn_udp_sendto:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 4; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# --- Built-in "fs" and "os" module type checking ---
.Lsbf_check_hosted:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    cmp rax, TARGET_UEFI;       je .Lsbf_freestand
    cmp rax, TARGET_UEFI_ARM64; je .Lsbf_freestand
    ret
.Lsbf_check_alloc:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_KERNEL;     je .Lsbf_freestand
    cmp rax, TARGET_MBR;        je .Lsbf_freestand
    ret
.Lsbf_freestand:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_fsos_title]
    lea rcx, [rip + .Le_fsos_cause]
    lea r8, [rip + .Le_fsos_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    ret

# fs.readFile(path: str): Result<str, i64>
.Lsbf_read_file:
    call .Lsbf_check_hosted
    mov edi, TY_STR; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.writeFile(path: str, data: str): Result<i64, i64>
.Lsbf_write_file:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.exists(path: str): bool
.Lsbf_exists:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# fs.remove(path: str): Result<i64, i64>
.Lsbf_remove:
    call .Lsbf_check_hosted
    mov edi, TY_I64; mov esi, TY_I64; call result_intern
    mov r15d, eax
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.readLine(): str?
.Lsbf_read_line:
    call .Lsbf_check_hosted
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

# fs.listDir(path: str): Vec<str>
.Lsbf_list_dir:
    call .Lsbf_check_hosted
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# fs.readBytes(path: str, buf: u8[]): i64
.Lsbf_read_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    push rdi
    call sema_expr
    pop rdi
    movzx ecx, al
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lsbf_rb_ok
    cmp ecx, TY_ARRAY_BASE + TY_U8; je .Lsbf_rb_chk_mut
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
.Lsbf_rb_chk_mut:
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lsbn_tyerr
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT; add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]; mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1; je .Lsbn_tyerr
    shl rax, VAR_SHIFT; add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT; jnz .Lsbf_rb_ok
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]; inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]; lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]; lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
.Lsbf_rb_ok:
    mov eax, TY_I64
    jmp .Lse_ret

# fs.writeBytes(path: str, buf: readonly u8[], len: i64): i64
# fs.writeExec(path: str, buf: readonly u8[], len: i64): i64
.Lsbf_write_bytes:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 3; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r14; call sema_expr
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_MSLICE_BASE + TY_U8; je 1f
    cmp ecx, TY_ARRAY_BASE + TY_U8; je 1f
    cmp ecx, TY_VEC_BASE + TY_U8; jne .Lsbn_tyerr
1:  mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Vec<T>.new() / Vec.new()
.Lse_bi_vec_new:
    call .Lsbf_check_alloc
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    cmp r15d, TY_UNKNOWN
    je 1f
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
1:  mov eax, r15d
    jmp .Lse_ret

# StringBuilder.new()
.Lse_bi_sb_new:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_SB
    mov edi, TY_SB; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    mov eax, TY_SB
    jmp .Lse_ret

# Helper: verify receiver expression of NODE_METHOD (r12) is a mutable variable (let / mut param)
.Lse_m_req_mut:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 2f
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call find_var
    cmp rax, -1
    je 2f
    shl rax, VAR_SHIFT
    add rax, qword ptr [rip + g_vars]
    test dword ptr [rax + VAR_OFF_FLAGS], FLAG_MUT
    jnz 1f
    mov r9d, dword ptr [rax + VAR_OFF_DEF_TOK]
    inc r9
    jmp 3f
2:  xor r9d, r9d
3:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# str.split(delim: str): Vec<str>
.Lse_m_str_split:
    call .Lsbf_check_alloc
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_SPLIT
    mov r15d, TY_VEC_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# str.trim(): str, str.toUpper(): str, str.toLower(): str, str.replace(from, to): str
.Lse_m_str_trim:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_TRIM
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_upper:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_UPPER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_lower:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LOWER
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_STR; jmp .Lse_ret
.Lse_m_str_replace:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_REPLACE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
2:  mov eax, TY_STR; jmp .Lse_ret

# Map<K, V> methods (r13d = TY_MAP | (K << 16) | (V << 24))
.Lse_m_map:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_set]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_set
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_get]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_get
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

# Set<T> methods (r13d = TY_SET | (T << 16))
.Lse_m_set:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_add]
    call slice_eq_cstr; test eax, eax; jnz .Lse_ms_add
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_has]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_has
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_remove]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_remove
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mm_clear
    jmp .Lse_m_unknown

.Lse_mm_set:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_SET
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2; jne .Lse_arity_err_bi
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    mov rdi, rbx; mov esi, r14d; call sema_coerce
    cmp eax, -1; je 1f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rbx + NODE_OFF_NEXT]
    mov esi, r15d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
1:  mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_mm_get:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_GET
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    mov r15d, r13d; shr r15d, 24; and r15d, 127         # V
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax             # is_str_key
    add r15d, TY_OPT_BASE                               # V?
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d; jmp .Lse_ret

.Lse_mm_has:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_HAS
    mov r14d, r13d; shr r14d, 16; and r14d, 255         # K
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_remove:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_REMOVE
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_ms_add:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SET_ADD
    mov r14d, r13d; shr r14d, 16; and r14d, 255
    xor eax, eax; cmp r14d, TY_STR; sete al
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r14d; call sema_coerce
    mov r15d, TY_BOOL
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, TY_BOOL; jmp .Lse_ret

.Lse_mm_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MAP_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

# Vec<T> methods (r13d = TY_VEC_BASE + elem_ty)
.Lse_m_vec:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_push]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_push
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_pop]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_pop
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_cap]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_cap
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_clear
    jmp .Lse_m_unknown

.Lse_mv_push:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_PUSH
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    and r13d, 15
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_mv_pop:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_POP
    and r13d, 15
    mov dword ptr [r12 + NODE_OFF_AUX], r13d
    lea r15d, [r13d + TY_OPT_BASE]
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lse_arity_err_bi
    mov eax, r15d
    jmp .Lse_ret

.Lse_mv_len:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_LEN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_cap:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CAP
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_i64

.Lse_mv_isempty:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_IS_EMPTY
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_mv_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void

# StringBuilder methods (TY_SB)
.Lse_m_sb:
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_append]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_append
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_byte]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_byte
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_app_int]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_app_int
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_len]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_len
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_isempty]
    call slice_eq_cstr; test eax, eax; jnz .Lse_mv_isempty
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_m_clear]
    call slice_eq_cstr; test eax, eax; jnz .Lse_msb_clear
    jmp .Lse_m_unknown

.Lse_msb_append:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_byte:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_BYTE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_U8; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_app_int:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_APPEND_INT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1; jne .Lse_arity_err_bi
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; jne .Lse_ret_void
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]; lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]; lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d; push qword ptr [rip + g_cur_fn_tok]; call diag_report_tok; add rsp, 8
    jmp .Lse_ret_void

.Lse_msb_clear:
    call .Lse_m_req_mut
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_SB_CLEAR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0; jne .Lse_arity_err_bi
    jmp .Lse_ret_void
.Lsbo_argc:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.arg(index: i64): str?
.Lsbo_arg:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_os_used], 1
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.argStr(index: i64): str
.Lsbo_arg_str:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr_str
    mov eax, TY_STR
    jmp .Lse_ret

# os.env(name: str): str?
.Lsbo_env:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_os_used], 1
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# os.nowMs(): i64
.Lsbo_now_ms:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# os.exit(code: i64): void / os.sleepMs(ms: i64): void
.Lsbo_exit:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# os.cwd(): str
.Lsbo_cwd:
    call .Lsbf_check_hosted
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# os.exec(cmd: str): i64
.Lsbo_exec:
    call .Lsbf_check_hosted
    mov qword ptr [rip + g_os_used], 1
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# os.execOutput(cmd: str): Result<str, i64>
.Lsbo_exec_out:
    mov qword ptr [rip + g_os_used], 1
    jmp .Lsbf_read_file

# --- Built-in "uefi" module type checking ---
.Lsbu_check_uefi:
    mov rax, qword ptr [rip + g_target]
    cmp rax, TARGET_UEFI;       je 1f
    cmp rax, TARGET_UEFI_ARM64; je 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    lea rdx, [rip + .Le_uefi_title]
    lea rcx, [rip + .Le_uefi_cause]
    lea r8, [rip + .Le_uefi_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# uefi.arch() / uefi.vendor(): str
.Lsbu_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_STR
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_STR
    jmp .Lse_ret

# uefi.specMajor() / specMinor() / firmwareRev() / memoryBytes(): i64
.Lsbu_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.systemTable() / uefi.imageHandle() }: i64
.Lsbu_unsafe_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.clear() / reboot() / shutdown(): void
.Lsbu_void_0:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 0; jne .Lse_arity_err_bi
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.sleepMs(ms: i64): void
.Lsbu_void_i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.enableCursor(visible: bool): void
.Lsbu_void_bool:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_BOOL; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.setColor(fg: i64, bg: i64) / setCursor(col: i64, row: i64): void
.Lsbu_void_2i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# uefi.fileExists(path: str): bool
.Lsbu_bool_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_BOOL
    jmp .Lse_ret

# uefi.fileSize(path: str): i64
.Lsbu_i64_str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# uefi.readFile(path: str): str?
.Lsbu_optstr_str:
    call .Lsbu_check_uefi
    mov r15d, TY_OPT_BASE + TY_STR
    mov dword ptr [r12 + NODE_OFF_TYPE], r15d
    mov edi, r15d; call sema_alloc_temp_var
    mov qword ptr [r12 + NODE_OFF_D], rax
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbf_tyerr_r15
    mov eax, r15d
    jmp .Lse_ret

# uefi.bootImage(path: str, cmdline: str): i64
.Lsbu_i64_2str:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_STR; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# Helper: require unsafe { ... } for low-level UEFI operations
.Lsbu_req_unsafe:
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  ret

# uefi.gopFillRect(x, y, w, h, rgb): void
.Lsbu_void_5i64:
    call .Lsbu_check_uefi
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 5; jne .Lse_arity_err_bi
    mov rbx, r14
    mov r15d, 5
1:  mov rdi, rbx; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    dec r15d; jz 2f
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.allocatePages(pages: i64): i64 }
.Lsbu_unsafe_i64_1i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 1; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

# unsafe { uefi.freePages(addr: i64, pages: i64): void }
.Lsbu_unsafe_void_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_VOID
    jmp .Lse_ret

# unsafe { uefi.locateProtocol(guidLo: i64, guidHi: i64): i64 }
.Lsbu_unsafe_i64_2i64:
    call .Lsbu_check_uefi
    call .Lsbu_req_unsafe
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp r13d, 2; jne .Lse_arity_err_bi
    mov rdi, r14; mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    mov esi, TY_I64; call sema_coerce
    cmp eax, -1; je .Lsbn_tyerr
    mov eax, TY_I64
    jmp .Lse_ret

.Lsbf_tyerr_r15:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, r15d
    jmp .Lse_ret

.Lsbn_tyerr_str:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_STR
    jmp .Lse_ret
.Lsbn_tyerr:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_read:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_READ
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmr_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bmr_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    je .Lse_i64
    jmp .Lse_arity_err_bi

# addrOf(lvalue): ptr (UNSAFE — returns raw memory address of a local/param/field/element)
.Lse_bi_addr_of:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lse_ao_ok
    cmp ecx, NODE_FIELD; je .Lse_ao_ok
    cmp ecx, NODE_INDEX; je .Lse_ao_ok
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ao_lval_title]
    lea rcx, [rip + .Le_ao_lval_cause]
    lea r8, [rip + .Le_ao_lval_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_ao_ok:
    mov eax, TY_I64
    jmp .Lse_ret

# fnPtr(funcName): ptr (UNSAFE — returns raw code address of a defined Luma function)
.Lse_bi_fn_ptr:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_FN_PTR
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    cmp qword ptr [rip + s_in_unsafe], 0
    jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
1:  cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    jne .Lse_arity_err_bi
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lse_fp_bad
    mov eax, dword ptr [rax + NODE_OFF_TOK]
    push rax
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    call sema_find_fn
    pop rcx
    test rax, rax
    js .Lse_fp_undef
    cmp rax, 0x10000
    jae .Lse_fp_undef
    mov rdx, rax; shl rdx, FN_SHIFT; add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lse_fp_bad
    mov dword ptr [r12 + NODE_OFF_AUX], eax
    mov qword ptr [r12 + NODE_OFF_A], -1
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_undef:
    mov edi, ecx
    lea rsi, [rip + .Le_undef_fn_code]
    lea rdx, [rip + .Le_undef_fn_title]
    lea rcx, [rip + .Le_undef_fn_cause]
    lea r8, [rip + .Le_undef_fn_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_fp_bad:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_fp_bad_title]
    lea rcx, [rip + .Le_fp_bad_cause]
    lea r8, [rip + .Le_fp_bad_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_mem_write:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_MEM_WRITE
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_bmw_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_bmw_arity:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    je .Lse_ret_void
    jmp .Lse_arity_err_bi

.Lse_bi_unsafe_hit:
    # rbx -> { name_cstr(8), id(4), arity(4), ret_type(4), pad(4) }
    mov eax, dword ptr [rbx + 8]
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, dword ptr [rbx + 16]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
    cmp qword ptr [rip + s_in_unsafe], 0
    jne .Lse_buh_arity
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_buh_arity:
    mov eax, dword ptr [rbx + 12]
    cmp dword ptr [r12 + NODE_OFF_EXTRA], eax
    jne .Lse_arity_err_bi
    mov eax, dword ptr [rbx + 16]
    jmp .Lse_ret

.Lse_arity_err_bi:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_ret_void:
    mov eax, TY_VOID
    jmp .Lse_ret

.Lse_c_user:
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rbx, rax
    shl rbx, FN_SHIFT
    add rbx, qword ptr [rip + g_fns]
    inc dword ptr [rbx + FN_OFF_CALLED]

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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8

.Lse_cu_arity:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, dword ptr [rbx + FN_OFF_NPARAMS]
    je .Lse_cu_ptypes
    mov r9d, dword ptr [rbx + FN_OFF_DEF_TOK]
    inc r9
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_arity_code]
    lea rdx, [rip + .Le_arity_title]
    lea rcx, [rip + .Le_arity_cause]
    lea r8, [rip + .Le_arity_help]
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    je .Lse_cu_ret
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
    pop rax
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
.Lse_pt_next:
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_pt_loop

.Lse_cu_ret:
    mov eax, dword ptr [rbx + FN_OFF_RET_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push rdx                                    # [rsp+8] = fcount
    push rbx                                    # [rsp+0] = fstart
    xor r14d, r14d                              # seen_mask
    mov r15, qword ptr [r12 + NODE_OFF_A]       # NODE_FIELD_INIT cursor
.Lse_sl_loop:
    cmp r15, -1
    je .Lse_sl_done
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]          # rbx = NODE_FIELD_INIT ptr
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call sema_expr
    mov eax, dword ptr [rbx + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov edi, r13d
    sub edi, TY_STRUCT_BASE
    mov rsi, qword ptr [rax + TOK_OFF_PTR]
    mov edx, dword ptr [rax + TOK_OFF_LEN]
    call struct_find_field
    cmp eax, -1
    jne .Lse_sl_found
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    jmp .Lse_sl_next
.Lse_sl_found:
    mov ecx, eax
    sub ecx, dword ptr [rsp + 0]                # fidx = sf_idx - fstart
    bt r14, rcx
    jnc 1f
    push rax
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_sf_dup_title]
    lea rcx, [rip + .Le_sf_dup_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    pop rax
1:  bts r14, rcx
    shl rax, SFIELD_SHIFT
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_sl_next:
    movsxd r15, dword ptr [rbx + NODE_OFF_NEXT]
    jmp .Lse_sl_loop
.Lse_sl_done:
    pop rbx                                     # drop fstart
    pop rcx                                     # fcount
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
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_miss_title]
    lea rcx, [rip + .Le_sf_miss_cause]
    lea r8, [rip + .Le_sf_miss_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
.Lse_sl_alloc:
    mov edi, r13d
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov eax, r13d
    jmp .Lse_ret

.Lse_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64
.Lse_f_unk:
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_sf_unk_title]
    lea rcx, [rip + .Le_sf_unk_cause]
    lea r8, [rip + .Le_sf_unk_help]
    xor r9d, r9d
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax
    cmp r13d, TY_OPT_BASE
    jb .Lse_qq_badlhs
    cmp r13d, TY_RES_BASE
    jae .Lse_qq_badlhs
    mov edi, TY_I64
    call sema_alloc_temp_var
    mov dword ptr [r12 + NODE_OFF_SYM], eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax
    # Chaining: `opt1 ?? opt2` (or `opt1 ?? null`) produces T?; `opt ?? fallback` produces T
    cmp r14d, r13d
    je .Lse_qq_chain
    cmp r14d, TY_NULL
    je .Lse_qq_chain
    mov r15d, r13d
    sub r15d, TY_OPT_BASE                   # inner T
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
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
    push qword ptr [rip + g_cur_fn_tok]
    call diag_report_tok
    add rsp, 8
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jmp .Lse_i64

.Lse_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_narrow_push(edi=var_id, esi=inner_ty or 0 to invalidate)
sema_narrow_push:
    mov rax, qword ptr [rip + s_narrow_cnt]
    cmp rax, 64
    jae 9f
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
2:  mov ecx, dword ptr [r10 + NODE_OFF_TYPE]
    cmp ecx, TY_OPT_BASE
    jb 9f
    cmp ecx, TY_RES_BASE
    jae 9f
    sub ecx, TY_OPT_BASE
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
    movsxd r8, dword ptr [rdx + NODE_OFF_NEXT]
    cmp r8, -1
    je 2f
    mov rcx, r8
    jmp 1b
2:  mov r8d, dword ptr [rdx + NODE_OFF_KIND]
    cmp r8d, NODE_RETURN;   je 3f
    cmp r8d, NODE_BREAK;    je 3f
    cmp r8d, NODE_CONTINUE; je 3f
    cmp r8d, NODE_EXPR_STMT; jne 9f
    mov rcx, qword ptr [rdx + NODE_OFF_A]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL; jne 9f
    cmp dword ptr [rcx + NODE_OFF_SYM], BUILTIN_PANIC; jne 9f
3:  mov eax, 1
9:  ret

SEC_RODATA
.p2align 3
# Per-type limits and properties, indexed by type id (TY_*)
.global g_ty_min
g_ty_min:   .quad 0, 0x8000000000000000, 0, 0, 0, -128, -32768, -2147483648, 0, 0, 0, 0, 0xFF7FFFFF, 0xFFEFFFFFFFFFFFFF
.global g_ty_max
g_ty_max:   .quad 0, 0x7FFFFFFFFFFFFFFF, 0, 0, 0, 127, 32767, 2147483647, 255, 65535, 4294967295, 0xFFFFFFFFFFFFFFFF, 0x7F7FFFFF, 0x7FEFFFFFFFFFFFFF
.global g_ty_width
g_ty_width: .byte 0, 64, 0, 0, 64, 8, 16, 32, 8, 16, 32, 64, 32, 64
.global g_ty_unsigned
g_ty_unsigned: .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0
.global g_ty_size
g_ty_size:  .byte 0, 8, 1, 8, 8, 1, 2, 4, 1, 2, 4, 8, 4, 8     # bytes per array element

.Ldir_single_core:  .asciz "singleCore"
.Ldir_single_core_old: .asciz "single_core"
.Ldir_target:       .asciz "target"
.Ldir_luma:         .asciz "luma"
.Lbi_print:         .asciz "print"
.Lbi_println:       .asciz "println"
.Lbi_str_eq:        .asciz "strEq"
.Lbi_to_string:     .asciz "toString"
.Lbi_m_len:         .asciz "len"
.Lbi_m_slice:       .asciz "slice"
.Lbi_m_starts:      .asciz "startsWith"
.Lbi_m_ends:        .asciz "endsWith"
.Lbi_m_contains:    .asciz "contains"
.Lbi_m_indexof:     .asciz "indexOf"
.Lbi_panic:         .asciz "panic"
.Lbi_assert:        .asciz "assert"
.Lbi_inb:           .asciz "inb"
.Lbi_outb:          .asciz "outb"
.Lbi_asm:           .asciz "asm"
.Le_asm_title:      .asciz "asm() requires a compile-time string literal"
.Le_asm_cause:      .asciz "inline assembly templates must be known at compile time to emit native machine code"
.Le_asm_help:       .asciz "pass a string literal inside unsafe { }, e.g. unsafe { asm(\"cli; hlt\"); }"
.Le_port_title:     .asciz "x86 port I/O (inb/outb) is not supported on non-x86 targets"
.Le_port_cause:     .asciz "hardware port I/O instructions exist only on x86/x86_64 architectures"
.Le_port_help:      .asciz "compile with an x86 target (e.g. --target linux-kernel, uefi, or x86_64) or use MMIO (memRead8/memWrite8)"
.Lbi_ok:            .asciz "ok"
.Lbi_err:           .asciz "err"
.Lbi_net_tl:        .asciz "tcpListen"
.Lbi_net_ta:        .asciz "tcpAccept"
.Lbi_net_tc:        .asciz "tcpConnect"
.Lbi_net_sn:        .asciz "send"
.Lbi_net_rv:        .asciz "recv"
.Lbi_net_cl:        .asciz "close"
.Lbi_net_ub:        .asciz "udpBind"
.Lbi_net_us:        .asciz "udpSendTo"
.Lbi_net_ur:        .asciz "udpRecv"
.Lbi_mem_read:      .asciz "memRead"
.Lbi_mem_write:     .asciz "memWrite"
.Lbi_mem_read8:     .asciz "memRead8"
.Lbi_mem_read16:    .asciz "memRead16"
.Lbi_mem_read32:    .asciz "memRead32"
.Lbi_mem_write8:    .asciz "memWrite8"
.Lbi_mem_write16:   .asciz "memWrite16"
.Lbi_mem_write32:   .asciz "memWrite32"

SEC_RELRO
.p2align 3
.Lbi_unsafe_tab:
    .quad .Lbi_mem_read8;    .long BUILTIN_MEM_READ8,      1, TY_U8,   0
    .quad .Lbi_mem_read16;   .long BUILTIN_MEM_READ16,     1, TY_U16,  0
    .quad .Lbi_mem_read32;   .long BUILTIN_MEM_READ32,     1, TY_U32,  0
    .quad .Lbi_mem_write8;   .long BUILTIN_MEM_WRITE8,     2, TY_VOID, 0
    .quad .Lbi_mem_write16;  .long BUILTIN_MEM_WRITE16,    2, TY_VOID, 0
    .quad .Lbi_mem_write32;  .long BUILTIN_MEM_WRITE32,    2, TY_VOID, 0
    .quad 0, 0, 0
.Lbi_net_tab:
    .quad .Lbi_net_tl;       .long BUILTIN_NET_TCP_LISTEN, 0
    .quad .Lbi_net_ta;       .long BUILTIN_NET_TCP_ACCEPT, 0
    .quad .Lbi_net_tc;       .long BUILTIN_NET_TCP_CONNECT,0
    .quad .Lbi_net_sn;       .long BUILTIN_NET_SEND,       0
    .quad .Lbi_net_rv;       .long BUILTIN_NET_RECV,       0
    .quad .Lbi_net_cl;       .long BUILTIN_NET_CLOSE,      0
    .quad .Lbi_net_ub;       .long BUILTIN_NET_UDP_BIND,   0
    .quad .Lbi_net_us;       .long BUILTIN_NET_UDP_SENDTO, 0
    .quad .Lbi_net_ur;       .long BUILTIN_NET_UDP_RECV,   0
    .quad 0, 0
.Lbi_fs_tab:
    .quad .Lbi_fs_rf;        .long BUILTIN_FS_READ_FILE,   0
    .quad .Lbi_fs_wf;        .long BUILTIN_FS_WRITE_FILE,  0
    .quad .Lbi_fs_rb;        .long BUILTIN_FS_READ_BYTES,  0
    .quad .Lbi_fs_wb;        .long BUILTIN_FS_WRITE_BYTES, 0
    .quad .Lbi_fs_we;        .long BUILTIN_FS_WRITE_EXEC,  0
    .quad .Lbi_fs_ex;        .long BUILTIN_FS_EXISTS,      0
    .quad .Lbi_fs_rm;        .long BUILTIN_FS_REMOVE,      0
    .quad .Lbi_fs_rl;        .long BUILTIN_FS_READ_LINE,   0
    .quad .Lbi_fs_mk;        .long BUILTIN_FS_MKDIR,       0
    .quad .Lbi_fs_rd;        .long BUILTIN_FS_RMDIR,       0
    .quad .Lbi_fs_id;        .long BUILTIN_FS_IS_DIR,      0
    .quad .Lbi_fs_if;        .long BUILTIN_FS_IS_FILE,     0
    .quad .Lbi_fs_sz;        .long BUILTIN_FS_FILE_SIZE,   0
    .quad .Lbi_fs_rn;        .long BUILTIN_FS_RENAME,      0
    .quad .Lbi_fs_ld;        .long BUILTIN_FS_LIST_DIR,    0
    .quad 0, 0
.Lbi_os_tab:
    .quad .Lbi_os_ac;        .long BUILTIN_OS_ARGC,        0
    .quad .Lbi_os_ag;        .long BUILTIN_OS_ARG,         0
    .quad .Lbi_os_as;        .long BUILTIN_OS_ARG_STR,     0
    .quad .Lbi_os_ev;        .long BUILTIN_OS_ENV,         0
    .quad .Lbi_os_nm;        .long BUILTIN_OS_NOW_MS,      0
    .quad .Lbi_os_ex;        .long BUILTIN_OS_EXIT,        0
    .quad .Lbi_os_pd;        .long BUILTIN_OS_PID,         0
    .quad .Lbi_os_sl;        .long BUILTIN_OS_SLEEP_MS,    0
    .quad .Lbi_os_cw;        .long BUILTIN_OS_CWD,         0
    .quad .Lbi_os_cd;        .long BUILTIN_OS_CHDIR,       0
    .quad .Lbi_os_xc;        .long BUILTIN_OS_EXEC,        0
    .quad .Lbi_os_xo;        .long BUILTIN_OS_EXEC_OUT,    0
    .quad 0, 0
.Lbi_sqrt: .asciz "sqrt"
.Lbi_abs:  .asciz "abs"
.balign 8
.Lbi_math_tab:
    .quad .Lbi_sqrt; .long BUILTIN_MATH_SQRT, 0
    .quad .Lbi_abs;  .long BUILTIN_MATH_ABS, 0
    .quad 0, 0
.Lbi_uefi_tab:
    .quad .Lbi_uefi_arch;    .long BUILTIN_UEFI_ARCH,      0
    .quad .Lbi_uefi_vendor;  .long BUILTIN_UEFI_VENDOR,    0
    .quad .Lbi_uefi_smaj;    .long BUILTIN_UEFI_SPEC_MAJ,  0
    .quad .Lbi_uefi_smin;    .long BUILTIN_UEFI_SPEC_MIN,  0
    .quad .Lbi_uefi_fwrev;   .long BUILTIN_UEFI_FW_REV,    0
    .quad .Lbi_uefi_mem;     .long BUILTIN_UEFI_MEM_BYTES, 0
    .quad .Lbi_uefi_st;      .long BUILTIN_UEFI_SYSTAB,    0
    .quad .Lbi_uefi_ih;      .long BUILTIN_UEFI_IMGH,      0
    .quad .Lbi_uefi_clr;     .long BUILTIN_UEFI_CLEAR,     0
    .quad .Lbi_uefi_col;     .long BUILTIN_UEFI_SETCOLOR,  0
    .quad .Lbi_uefi_cur;     .long BUILTIN_UEFI_SETCURSOR, 0
    .quad .Lbi_uefi_enc;     .long BUILTIN_UEFI_EN_CURSOR, 0
    .quad .Lbi_uefi_rk;      .long BUILTIN_UEFI_READ_KEY,  0
    .quad .Lbi_uefi_wk;      .long BUILTIN_UEFI_WAIT_KEY,  0
    .quad .Lbi_uefi_slp;     .long BUILTIN_UEFI_SLEEP_MS,  0
    .quad .Lbi_uefi_reb;     .long BUILTIN_UEFI_REBOOT,    0
    .quad .Lbi_uefi_shd;     .long BUILTIN_UEFI_SHUTDOWN,  0
    .quad .Lbi_uefi_fex;     .long BUILTIN_UEFI_FEXISTS,   0
    .quad .Lbi_uefi_fsz;     .long BUILTIN_UEFI_FSIZE,     0
    .quad .Lbi_uefi_rf;      .long BUILTIN_UEFI_READFILE,  0
    .quad .Lbi_uefi_cmd;     .long BUILTIN_UEFI_CMDLINE,   0
    .quad .Lbi_uefi_boot;    .long BUILTIN_UEFI_BOOTIMG,   0
    .quad .Lbi_uefi_gw;      .long BUILTIN_UEFI_GOP_W,     0
    .quad .Lbi_uefi_gh;      .long BUILTIN_UEFI_GOP_H,     0
    .quad .Lbi_uefi_gs;      .long BUILTIN_UEFI_GOP_STRIDE,0
    .quad .Lbi_uefi_gf;      .long BUILTIN_UEFI_GOP_FMT,   0
    .quad .Lbi_uefi_gfb;     .long BUILTIN_UEFI_GOP_FB,    0
    .quad .Lbi_uefi_gsz;     .long BUILTIN_UEFI_GOP_SIZE,  0
    .quad .Lbi_uefi_grect;   .long BUILTIN_UEFI_GOP_RECT,  0
    .quad .Lbi_uefi_apg;     .long BUILTIN_UEFI_ALLOC_PG,  0
    .quad .Lbi_uefi_fpg;     .long BUILTIN_UEFI_FREE_PG,   0
    .quad .Lbi_uefi_ebs;     .long BUILTIN_UEFI_EXIT_BS,   0
    .quad .Lbi_uefi_locp;    .long BUILTIN_UEFI_LOC_PROTO, 0
    .quad .Lbi_uefi_ty;      .long BUILTIN_UEFI_TIME_Y,    0
    .quad .Lbi_uefi_tmo;     .long BUILTIN_UEFI_TIME_MO,   0
    .quad .Lbi_uefi_td;      .long BUILTIN_UEFI_TIME_D,    0
    .quad .Lbi_uefi_th;      .long BUILTIN_UEFI_TIME_H,    0
    .quad .Lbi_uefi_tmi;     .long BUILTIN_UEFI_TIME_MI,   0
    .quad .Lbi_uefi_ts;      .long BUILTIN_UEFI_TIME_S,    0
    .quad 0, 0

SEC_RODATA

.Le_unsafe_code:     .asciz "E0101"
.Le_unsafe_op_title: .asciz "memory safety violation: unsafe operation in safe context"
.Le_unsafe_op_cause: .asciz "Luma is memory-safe by default; raw memory/hardware calls are blocked outside unsafe blocks"
.Le_unsafe_op_help:  .asciz "wrap this statement inside an explicit 'unsafe { ... }' block or use a safe abstraction"
.Le_unsafe_var_title:.asciz "memory safety violation: unsafe binding accessed outside unsafe block"
.Le_unsafe_var_cause:.asciz "this variable was explicitly declared with 'unsafe const' or 'unsafe let' and cannot be touched in safe code"
.Le_unsafe_var_help: .asciz "access this binding inside 'unsafe { ... }', or re-declare it as a safe 'const' or 'let' binding"
.Le_unsafe_fn_title: .asciz "memory safety violation: calling 'unsafe function' outside unsafe block"
.Le_unsafe_fn_cause: .asciz "functions marked 'unsafe function' uphold manual safety invariants that the compiler cannot verify"

.Le_immut_code:      .asciz "E0201"
.Le_immut_title:     .asciz "cannot assign to immutable binding"
.Le_immut_cause:     .asciz "variables declared with 'const' (and function parameters) are immutable"
.Le_immut_help:      .asciz "change 'const' to 'let' if you intend to mutate this variable"

.Le_dup_code:        .asciz "E0202"
.Le_dup_var_title:   .asciz "duplicate variable declaration in the same scope"
.Le_dup_var_cause:   .asciz "a binding with this exact name already exists in the current lexical block"
.Le_dup_var_help:    .asciz "choose a distinct variable name, or reassign the existing 'let' variable"
.Le_dup_fn_title:    .asciz "duplicate function definition"
.Le_dup_fn_cause:    .asciz "another function with the same name was already defined in this module"
.Le_dup_fn_help:     .asciz "rename one of the functions or remove the duplicate definition"
.Le_dup_imp_title:   .asciz "imported name is already taken"
.Le_dup_imp_cause:   .asciz "this file already has a function or another import with this name"
.Le_dup_imp_help:    .asciz "import it under another name: import { f as other_name } from \"./file.lm\";"
.Le_imp_code:        .asciz "E0306"
.Le_imp_none_title:  .asciz "imported function does not exist"
.Le_imp_none_cause:  .asciz "the imported file defines no function with this name"
.Le_imp_none_help:   .asciz "check the spelling, or add 'export function <name>(...)' to the imported file"
.Le_imp_priv_title:  .asciz "imported function is not exported"
.Le_imp_priv_cause:  .asciz "functions are private to their file unless declared with 'export function'"
.Le_imp_priv_help:   .asciz "add 'export' before 'function' where the function is defined"

.Le_undef_var_code:  .asciz "E0301"
.Le_undef_var_title: .asciz "use of undeclared variable"
.Le_undef_var_cause: .asciz "no variable with this name is visible in the current or enclosing scope"
.Le_undef_var_help:  .asciz "declare it first with 'const <name> = <value>;' or 'let <name> = <value>;'"

.Le_undef_fn_code:   .asciz "E0302"
.Le_undef_fn_title:  .asciz "call to undeclared function"
.Le_undef_fn_cause:  .asciz "no function or builtin with this name exists in this compilation unit"
.Le_undef_fn_help:   .asciz "define 'function <name>(...) { ... }' or check built-in names (print, println, memRead, memWrite)"

.Le_arity_code:      .asciz "E0303"
.Le_arity_title:     .asciz "wrong number of arguments in function call"
.Le_arity_cause:     .asciz "the argument count passed here does not match the function parameter list"
.Le_arity_help:      .asciz "add or remove arguments so the call matches the function signature shown at 'defined at'"

.Le_ty_code:         .asciz "E0401"
.Le_ty_let_title:    .asciz "type mismatch in variable initialization"
.Le_ty_let_cause:    .asciz "the initializer expression type does not match the explicit type annotation"
.Le_ty_let_help:     .asciz "update the type annotation or change the initializer expression to match"
.Le_ty_as_title:     .asciz "type mismatch in variable assignment"
.Le_ty_as_cause:     .asciz "the right-hand value type differs from the variable's declared type"
.Le_ty_as_help:      .asciz "assign a value matching the variable's type shown at 'defined at'"
.Le_ty_ret_title:    .asciz "return expression type does not match function return type"
.Le_ty_ret_cause:    .asciz "this function declares a different return type than the expression returned here"
.Le_ty_ret_help:     .asciz "return a value of the declared type or update the function's ': <type>' signature"
.Le_ty_op_title:     .asciz "invalid operand type for this operator"
.Le_ty_op_cause:     .asciz "arithmetic, bitwise, shift and ordering operators require integer operands"
.Le_ty_op_help:      .asciz "use integer operands; bool values only support ==, !=, &&, || and !"
.Le_ty_mix_title:    .asciz "mismatched operand types"
.Le_ty_mix_cause:    .asciz "the operands have different types and neither converts to the other without losing information"
.Le_ty_mix_help:     .asciz "convert one side explicitly with `as`, e.g. `x as i64`"
.Le_neg_title:       .asciz "cannot negate an unsigned value"
.Le_neg_cause:       .asciz "unsigned integer types (u8, u16, u32, u64) cannot hold negative values"
.Le_neg_help:        .asciz "cast to a signed type first, e.g. `-(x as i64)`"
.Le_cast_title:      .asciz "invalid cast"
.Le_cast_cause:      .asciz "`as` converts integer or bool values to integer types only"
.Le_cast_help:       .asciz "check the source and target types of this conversion"
.Le_arr_ret_title:   .asciz "functions cannot return arrays or slices yet"
.Le_arr_ret_cause:   .asciz "v0.2 functions return scalar values only"
.Le_arr_ret_help:    .asciz "pass a `T[]` slice parameter and fill it in instead"
.Le_arr_param_title: .asciz "array parameters are not supported; use a slice"
.Le_arr_param_cause: .asciz "arrays are passed to functions as slices (pointer + length), not copied"
.Le_arr_param_help:  .asciz "write the parameter as `xs: readonly T[]`, or `xs: T[]` to modify the caller's array"
.Le_slice_var_title: .asciz "slices cannot be stored in variables yet"
.Le_slice_var_cause: .asciz "a slice parameter refers to the caller's array; v0.2 only allows using it directly"
.Le_slice_var_help:  .asciz "index the parameter directly, e.g. `xs[i]`, or loop with `for (const v of xs)`"
.Le_roslice_title:   .asciz "cannot modify elements through a read-only slice"
.Le_roslice_cause:   .asciz "`readonly T[]` slice parameters cannot be modified"
.Le_roslice_help:    .asciz "declare the parameter as `T[]` (without `readonly`) if the function should modify the array"
.Le_noindex_title:   .asciz "this value cannot be indexed"
.Le_noindex_cause:   .asciz "only arrays and slices support `[index]` and `.len()`"
.Le_noindex_help:    .asciz "declare an array, e.g. `const xs = [1, 2, 3];`"
.Le_idx_type_title:  .asciz "array index must be an integer"
.Le_idx_type_cause:  .asciz "elements are addressed by integer position starting at 0"
.Le_idx_type_help:   .asciz "use an integer expression as the index"
.Le_oob_code:        .asciz "E0403"
.Le_oob_title:       .asciz "array index is out of bounds"
.Le_oob_cause:       .asciz "this constant index is outside the array, whose valid indices are 0 to length - 1"
.Le_oob_help:        .asciz "use an index between 0 and the array length minus one"
.Le_elem_title:      .asciz "array element type mismatch"
.Le_elem_cause:      .asciz "every element must have the array's element type (integers, bool or str)"
.Le_elem_help:       .asciz "make all elements the same type, or convert with `as`"
.Le_arrlen_title:    .asciz "array literal length does not match the declared type"
.Le_arrlen_cause:    .asciz "the number of elements must equal N in `T[N]`"
.Le_arrlen_help:     .asciz "add or remove elements, use `[value; N]`, or change N"
.Le_arrcount_title:  .asciz "array length must be between 1 and 65535"
.Le_arrcount_cause:  .asciz "arrays have a fixed size that is stored on the stack"
.Le_arrcount_help:   .asciz "use a length from 1 to 65535"
.Le_arrlit_title:    .asciz "array literals can only initialize or assign array variables"
.Le_arrlit_cause:    .asciz "an array literal needs a variable to hold it"
.Le_arrlit_help:     .asciz "write `const xs = [1, 2, 3];` and use `xs`"
.Le_foreach_title:   .asciz "`for .. of` needs a range or an array"
.Le_foreach_cause:   .asciz "write `for (const i of a..b)` for numbers or `for (const v of xs)` for an array or slice variable"
.Le_foreach_help:    .asciz "loop over a range or an array variable"
.Le_slicearg_title:  .asciz "argument must be an array or slice with the same element type"
.Le_slicearg_cause:  .asciz "slice parameters take an array or slice variable whose element type matches exactly"
.Le_slicearg_help:   .asciz "pass an array variable of the matching element type"
.Le_mutarg_title:    .asciz "cannot pass an immutable array as `T[]`"
.Le_mutarg_cause:    .asciz "the function may modify the elements, but the array was declared with `const` or `readonly`"
.Le_mutarg_help:     .asciz "declare the array with `let` or change the parameter to `readonly T[]`"
.Le_print_title:     .asciz "print accepts integers, bool and str"
.Le_print_cause:     .asciz "arrays and slices cannot be printed directly"
.Le_print_help:      .asciz "print elements one at a time, e.g. `for (const v of xs) { println(v); }`"
.Le_lit_code:        .asciz "E0402"
.Le_lit_title:       .asciz "integer literal does not fit in the expected type"
.Le_lit_cause:       .asciz "the value is outside the range of the integer type required here"
.Le_lit_help:        .asciz "use a wider type, or check the limits with constants like u8.MAX and i32.MIN"
.Le_ty_arg_title:    .asciz "argument type mismatch in function call"
.Le_ty_strcmp_title: .asciz "ordered comparison and logical operators are not supported on 'str' values"
.Le_ty_strcmp_cause: .asciz "only '==' and '!=' are supported on str values (ordered <, <=, >, >= are not supported)"
.Le_ty_strcmp_help:  .asciz "use '==' or '!=' (or strEq(a, b)) to compare strings"
.Le_mut_param_title: .asciz "'mut' parameter modifier is only supported for struct types"
.Le_mut_param_cause: .asciz "slices already express mutability via 'T[]' vs 'readonly T[]', and scalar parameters are passed by value"
.Le_mut_param_help:  .asciz "use 'mut p: StructName' for mutable struct parameters, or 'T[]' for mutable slices"
.Le_mut_arg_title:   .asciz "cannot pass immutable value to 'mut' parameter"
.Le_mut_arg_cause:   .asciz "the callee parameter is declared 'mut' and may mutate the struct in place"
.Le_mut_arg_help:    .asciz "declare the variable with 'let' instead of 'const' (or pass a 'mut' struct parameter)"
.Le_m_undef_title:   .asciz "unknown method on this type"
.Le_m_undef_cause:   .asciz "this type does not provide the requested method"
.Le_m_undef_help:    .asciz "str supports .len(), .slice(a, b), .startsWith(s), .endsWith(s), .contains(s), .indexOf(s), .toString(); scalars support .toString()"
.Le_np_code:         .asciz "E0304"
.Le_np_title:        .asciz "function has more than 6 parameters"
.Le_np_cause:        .asciz "v0.1 passes arguments only in the 6 System V registers (rdi, rsi, rdx, rcx, r8, r9)"
.Le_np_help:         .asciz "reduce the parameter count to 6 or fewer, e.g. by splitting the function"
.Le_ty_arg_cause:    .asciz "the argument expression type does not match the parameter type in the callee signature"
.Le_ty_arg_help:     .asciz "pass a value matching the callee's parameter type shown at 'defined at'"
.Le_ty_range_title:  .asciz "range bounds in 'for .. of' must be integers"
.Le_ty_range_cause:  .asciz "start..end ranges iterate over integer indices (i64), not strings"
.Le_ty_range_help:   .asciz "use integer expressions for both bounds, e.g. 'for (const i of 0..10)'"
.Le_loop_code:       .asciz "E0203"
.Le_loop_title:      .asciz "'break' or 'continue' used outside of a loop"
.Le_loop_cause:      .asciz "loop control statements are only valid inside a 'for' or 'while' loop body"
.Le_loop_help:       .asciz "move this statement inside a loop, or use 'return' to exit a function"
.Le_ver_code:        .asciz "E0502"
.Le_ver_title:       .asciz "source file requires a newer Luma compiler version"
.Le_ver_cause:       .asciz "the '@luma(\"...\")' minimum version requirement is newer than this compiler (check 'luma --version')"
.Le_ver_help:        .asciz "upgrade the Luma compiler or lower the '@luma(\"...\")' version requirement if compatible"
.Le_exh_code:        .asciz "E0404"
.Le_exh_title:       .asciz "non-exhaustive switch on enum"
.Le_exh_cause:       .asciz "not all variants of this enum are handled and there is no 'default:' arm"
.Le_exh_help:        .asciz "add a 'case' for every missing variant, or add a 'default:' arm"
.Le_sw_scrut_title:  .asciz "switch expression must be an integer, bool, or enum"
.Le_sw_scrut_cause:  .asciz "switch supports integer types, bool, and enums"
.Le_sw_scrut_help:   .asciz "switch on an integer, bool, or enum value"
.Le_sw_pat_title:    .asciz "switch case pattern does not match the switched type"
.Le_sw_pat_cause:    .asciz "case patterns must match the type of the expression in switch(...)"
.Le_sw_pat_help:     .asciz "use integer/bool literals for scalar switches or Enum.Variant patterns for enum switches"
.Le_sw_enum_title:   .asciz "case pattern names a different enum than the switched value"
.Le_sw_enum_cause:   .asciz "the qualified enum type in this case does not match the enum being switched on"
.Le_sw_var_title:    .asciz "unknown variant in enum switch case"
.Le_sw_var_cause:    .asciz "no variant with this name exists in the switched enum"
.Le_sw_arity_title:  .asciz "wrong number of payload bindings in enum switch case"
.Le_sw_arity_cause:  .asciz "the destructuring pattern binds a different number of fields than the variant declares"
.Le_sw_arity_help:   .asciz "match the exact number of payload fields in the variant definition (use '_' to ignore a field)"
.Le_ev_arity_title:  .asciz "wrong number of payload values for enum variant"
.Le_ev_arity_cause:  .asciz "this variant expects a different number of payload arguments"
.Le_ev_arity_help:   .asciz "pass one argument per field declared on this enum variant"
.Le_not_struct_title:.asciz "field access on a non-struct value"
.Le_not_struct_cause:.asciz "only struct values have named fields"
.Le_not_struct_help: .asciz "declare a struct type or check the expression before '.'"
.Le_sf_unk_title:    .asciz "unknown field on struct"
.Le_sf_unk_cause:    .asciz "no field with this name is declared on this struct"
.Le_sf_unk_help:     .asciz "check the field names in the struct definition"
.Le_sf_dup_title:    .asciz "duplicate field in struct literal"
.Le_sf_dup_cause:    .asciz "each field in a struct literal may only be initialized once"
.Le_sf_ty_title:     .asciz "type mismatch in struct field initializer"
.Le_sf_ty_cause:     .asciz "the initializer expression does not match the field's declared type"
.Le_sf_miss_title:   .asciz "missing field in struct literal"
.Le_sf_miss_cause:   .asciz "every field declared on the struct must be initialized (Luma has no uninitialized fields)"
.Le_sf_miss_help:    .asciz "provide values for all fields of this struct"
.Le_infer_title:     .asciz "cannot infer type for 'null' or Result constructor without a type annotation"
.Le_infer_cause:     .asciz "null needs an explicit optional type (e.g. u16?), and ok()/err() need an explicit Result<T, E> type"
.Le_infer_help:      .asciz "add a type annotation, e.g. 'const p: u16? = null;' or 'const r: Result<i64, str> = ok(1);'"
.Le_qq_lhs_title:    .asciz "left operand of '??' must be an optional type (T?)"
.Le_qq_lhs_cause:    .asciz "the nullish coalescing operator '??' unwraps an optional T? with a fallback value"
.Le_qq_lhs_help:     .asciz "use an optional value of type T? on the left side of '??'"
.Le_qq_rhs_title:    .asciz "fallback type of '??' does not match the optional's inner type"
.Le_qq_rhs_cause:    .asciz "the right side of 'a ?? b' must have type T (or T?) when 'a' has type T?"
.Le_qq_rhs_help:     .asciz "provide a fallback value matching the inner type of the optional"
.Le_q_res_title:     .asciz "'?' operator requires a Result<T, E> expression"
.Le_q_res_cause:     .asciz "postfix '?' unwraps ok(v) or propagates err(e) from a Result<T, E>"
.Le_q_res_help:      .asciz "apply '?' to a function call or variable of type Result<T, E>"
.Le_q_fn_title:      .asciz "'?' outside 'try' requires the enclosing function to return a matching Result<T, E>"
.Le_q_fn_cause:      .asciz "this function does not return a Result with the same error type E as the '?' expression"
.Le_q_fn_help:       .asciz "wrap this code in 'try { ... } catch (e) { ... }', or return Result<..., E> from this function"
.Le_try_noq_title:   .asciz "'try' block contains no '?' expression"
.Le_try_noq_cause:   .asciz "the error type of 'catch (e)' is inferred from the '?' expressions inside 'try'"
.Le_try_noq_help:    .asciz "use '?' on a Result<T, E> inside 'try { ... }', or remove the unused try/catch"
.Le_try_mix_title:   .asciz "mismatched error types inside 'try' block"
.Le_try_mix_cause:   .asciz "all '?' expressions inside a single 'try' block must have the same error type E"
.Lbi_fs_rf:          .asciz "readFile"
.Lbi_fs_rb:          .asciz "readBytes"
.Lbi_fs_wb:          .asciz "writeBytes"
.Lbi_fs_we:          .asciz "writeExec"
.Lbi_fs_wf:          .asciz "writeFile"
.Lbi_fs_ex:          .asciz "exists"
.Lbi_fs_rm:          .asciz "remove"
.Lbi_fs_rl:          .asciz "readLine"
.Lbi_fs_mk:          .asciz "mkdir"
.Lbi_fs_rd:          .asciz "rmdir"
.Lbi_fs_id:          .asciz "isDir"
.Lbi_fs_if:          .asciz "isFile"
.Lbi_fs_sz:          .asciz "fileSize"
.Lbi_fs_rn:          .asciz "rename"
.Lbi_fs_ld:          .asciz "listDir"
.Lbi_m_push:         .asciz "push"
.Lbi_m_pop:          .asciz "pop"
.Lbi_m_cap:          .asciz "cap"
.Lbi_m_isempty:      .asciz "isEmpty"
.Lbi_m_clear:        .asciz "clear"
.Lbi_m_append:       .asciz "append"
.Lbi_m_app_byte:     .asciz "appendByte"
.Lbi_m_app_int:      .asciz "appendInt"
.Lbi_m_split:        .asciz "split"
.Lbi_m_set:          .asciz "set"
.Lbi_m_get:          .asciz "get"
.Lbi_m_has:          .asciz "has"
.Lbi_m_add:          .asciz "add"
.Lbi_m_remove:       .asciz "remove"
.Lbi_m_trim:         .asciz "trim"
.Lbi_m_replace:      .asciz "replace"
.Lbi_m_upper:        .asciz "toUpper"
.Lbi_m_lower:        .asciz "toLower"
.Lbi_os_ac:          .asciz "argc"
.Lbi_os_ag:          .asciz "arg"
.Lbi_os_as:          .asciz "argStr"
.Lbi_os_ev:          .asciz "env"
.Lbi_os_nm:          .asciz "nowMs"
.Lbi_os_ex:          .asciz "exit"
.Lbi_os_pd:          .asciz "pid"
.Lbi_os_sl:          .asciz "sleepMs"
.Lbi_os_cw:          .asciz "cwd"
.Lbi_os_cd:          .asciz "chdir"
.Lbi_os_xc:          .asciz "exec"
.Lbi_os_xo:          .asciz "execOutput"
.Le_fsos_code:       .asciz "E0501"
.Le_fsos_title:      .asciz "'fs' and 'os' modules require a hosted OS target"
.Le_fsos_cause:      .asciz "freestanding targets (linux-kernel, mbr, uefi) have no hosted filesystem or process environment"
.Le_fsos_help:       .asciz "compile for a hosted target (x86_64, linux-arm64, macos-arm64, macos-x86_64, or windows-x86_64)"
.Lbi_uefi_arch:      .asciz "arch"
.Lbi_uefi_vendor:    .asciz "vendor"
.Lbi_uefi_smaj:      .asciz "specMajor"
.Lbi_uefi_smin:      .asciz "specMinor"
.Lbi_uefi_fwrev:     .asciz "firmwareRev"
.Lbi_uefi_mem:       .asciz "memoryBytes"
.Lbi_uefi_st:        .asciz "systemTable"
.Lbi_uefi_ih:        .asciz "imageHandle"
.Lbi_uefi_clr:       .asciz "clear"
.Lbi_uefi_col:       .asciz "setColor"
.Lbi_uefi_cur:       .asciz "setCursor"
.Lbi_uefi_enc:       .asciz "enableCursor"
.Lbi_uefi_rk:        .asciz "readKey"
.Lbi_uefi_wk:        .asciz "waitKey"
.Lbi_uefi_slp:       .asciz "sleepMs"
.Lbi_uefi_reb:       .asciz "reboot"
.Lbi_uefi_shd:       .asciz "shutdown"
.Lbi_uefi_fex:       .asciz "fileExists"
.Lbi_uefi_fsz:       .asciz "fileSize"
.Lbi_uefi_rf:        .asciz "readFile"
.Lbi_uefi_cmd:       .asciz "cmdline"
.Lbi_uefi_boot:      .asciz "bootImage"
.Lbi_uefi_gw:        .asciz "gopWidth"
.Lbi_uefi_gh:        .asciz "gopHeight"
.Lbi_uefi_gs:        .asciz "gopStride"
.Lbi_uefi_gf:        .asciz "gopPixelFormat"
.Lbi_uefi_gfb:       .asciz "gopFramebuffer"
.Lbi_uefi_gsz:       .asciz "gopSize"
.Lbi_uefi_grect:     .asciz "gopFillRect"
.Lbi_uefi_apg:       .asciz "allocatePages"
.Lbi_uefi_fpg:       .asciz "freePages"
.Lbi_uefi_ebs:       .asciz "exitBootServices"
.Lbi_uefi_locp:      .asciz "locateProtocol"
.Lbi_uefi_ty:        .asciz "timeYear"
.Lbi_uefi_tmo:       .asciz "timeMonth"
.Lbi_uefi_td:        .asciz "timeDay"
.Lbi_uefi_th:        .asciz "timeHour"
.Lbi_uefi_tmi:       .asciz "timeMinute"
.Lbi_uefi_ts:        .asciz "timeSecond"
.Le_uefi_title:      .asciz "'uefi' module requires a UEFI target"
.Le_uefi_cause:      .asciz "UEFI firmware queries (SystemTable, BootServices, ConOut) only exist on UEFI PE32+ targets"
.Le_uefi_help:       .asciz "compile with '--target uefi' (x86_64) or '--target uefi-arm64' (AArch64)"
.Lbi_addr_of:        .asciz "addrOf"
.Lbi_fn_ptr:         .asciz "fnPtr"
.Le_ao_lval_title:   .asciz "addrOf() requires a variable, struct field, or array element"
.Le_ao_lval_cause:   .asciz "temporary expressions and literals do not have a stable memory address"
.Le_ao_lval_help:    .asciz "store the value in a variable first, then pass it to addrOf(x)"
.Le_fp_bad_title:    .asciz "fnPtr() requires the name of a defined Luma function"
.Le_fp_bad_cause:    .asciz "only non-extern Luma functions can be converted to a raw function pointer"
.Le_fp_bad_help:     .asciz "pass a defined function name, e.g. 'const cb = fnPtr(onEvent);'"
