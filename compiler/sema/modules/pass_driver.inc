# compiler/sema/modules/pass_driver.inc — Top-level sema_run passes, extern & sync
# sema_run(rdi=CLI target override or -1) -> rax (0 ok, -1 err)
.global sema_run
sema_run:
    mov qword ptr [rip + g_recv_used], 0
    mov qword ptr [rip + g_libc_used], 0
    mov qword ptr [rip + g_libc_ssl], 0
    mov qword ptr [rip + s_gfn_count], 0
    mov qword ptr [rip + s_gfn_inst_cnt], 0
    mov qword ptr [rip + s_closure_hint], 0
    mov qword ptr [rip + s_hint_sp], 0
    mov qword ptr [rip + s_lam_depth], 0
    mov qword ptr [rip + s_var_saved], 0
    mov qword ptr [rip + s_vmeta_saved], 0
    mov qword ptr [rip + s_comb_cnt], 0
    push rdi
    mov rsi, qword ptr [rip + s_fn_thunks_dirty]
    test rsi, rsi
    jz 1f
    shl rsi, 2
    lea rdi, [rip + s_fn_thunks]
    call mem_zero
    mov qword ptr [rip + s_fn_thunks_dirty], 0
1:  pop rdi
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rdi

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

    # All specializations refer back to the same source declaration.
    mov r14d, dword ptr [r13 + NODE_OFF_TOK]
    SEM_LSP_DECLARE r14d
    mov edi, r14d
    call mod_of_tok

    # Generic function template: store in s_gfns (monomorphized on demand in Pass 2)
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_GENERIC
    jz .Ls1_non_generic
    mov r15, rax                            # r15d = mod
    mov eax, r14d
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov rdi, qword ptr [rax + TOK_OFF_PTR]
    mov esi, dword ptr [rax + TOK_OFF_LEN]
    mov edx, r15d
    xor ecx, ecx
    push rdi
    push rsi
    call sema_find_gfn_in_mod
    pop rsi
    pop rdi
    cmp rax, -1
    je .Ls1_reg_gfn

    # Duplicate generic function error E0202 (#332)
    shl rax, 5
    lea rcx, [rip + s_gfns]
    mov r9d, dword ptr [rcx + rax + 20]     # existing def_tok
    inc r9                                  # def_tok_plus1
    mov rdi, r14
    lea rsi, [rip + .Le_dup_code]
    lea rdx, [rip + .Le_dup_fn_title]
    lea rcx, [rip + .Le_dup_fn_cause]
    lea r8, [rip + .Le_dup_fn_help]
    push 0
    call diag_report_tok
    add rsp, 8
    jmp .Ls1_next

.Ls1_reg_gfn:
    mov rbx, qword ptr [rip + s_gfn_count]
    cmp rbx, GFN_MAX
    jae .Lsema_full
    inc qword ptr [rip + s_gfn_count]
    shl rbx, 5                              # 32B per GFn entry
    lea rcx, [rip + s_gfns]
    add rcx, rbx
    mov dword ptr [rcx + 0], r12d           # node_idx
    mov eax, dword ptr [r13 + NODE_OFF_D]
    mov dword ptr [rcx + 4], eax            # ntparams
    mov qword ptr [rcx + 8], rdi            # name_ptr
    mov dword ptr [rcx + 16], esi           # name_len
    mov dword ptr [rcx + 20], r14d          # def_tok
    mov dword ptr [rcx + 24], r15d          # mod
    jmp .Ls1_next
.Ls1_non_generic:
    mov qword ptr [rip + g_cur_mod], rax
    mov eax, r14d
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
    cmp rbx, FN_MAX - 1
    jae .Lsema_full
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
    mov word ptr [r15 + FN_OFF_NVARS], 0   # externs skip body analysis
    mov eax, dword ptr [r13 + NODE_OFF_C]
    mov dword ptr [r15 + FN_OFF_RET_TYPE], eax
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    mov dword ptr [r15 + FN_OFF_NPARAMS], eax
    mov eax, dword ptr [r13 + NODE_OFF_FLAGS]
    mov dword ptr [r15 + FN_OFF_FLAGS], eax
    mov dword ptr [r15 + FN_OFF_CODE_OFF], 0
    mov dword ptr [r15 + FN_OFF_FRAME], 0
    mov dword ptr [r15 + FN_OFF_VMETA], 0
    mov rax, qword ptr [rip + g_cur_mod]
    mov word ptr [r15 + FN_OFF_MOD], ax

    # Aggregate return values use a hidden sret pointer in ABI reg 0
    mov edi, dword ptr [r15 + FN_OFF_RET_TYPE]
    call ty_sret_size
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
    cmp qword ptr [rax + NODE_OFF_A], 0
    je .Ls1_pt_type
    push rdx
    push rax
    mov rdi, rax
    call sema_check_default
    pop rax
    pop rdx
.Ls1_pt_type:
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
    call sema_array_param_error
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
    # Luma functions support unlimited parameters (register + stack spill); extern "C" supports up to 16 scalar args
    test dword ptr [r15 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Ls1_next
.Ls1_pt_extern_chk:
    cmp ebx, 16
    jbe .Ls1_next
    lea rdx, [rip + .Le_ext_count]
    lea rcx, [rip + .Le_ext_limit]
    lea r8, [rip + .Le_ext_reduce]
    jmp .Ls1_pt_report
.Ls1_pt_too_many:
    lea rdx, [rip + .Le_np_title]
    lea rcx, [rip + .Le_np_cause]
    lea r8, [rip + .Le_np_help]
.Ls1_pt_report:
    mov rdi, r14
    lea rsi, [rip + .Le_np_code]
    call diag_report

.Ls1_next:
    movsxd r12, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Ls1_loop

.Ls1_done:
    # Resolve --target after @target directives, before target-specific checks.
    pop rax
    cmp rax, -1
    je 1f
    mov qword ptr [rip + g_target], rax
1:
    call resolve_imports

    # --- Pass 2: Type-check & safety-check every function body ---
    xor r12d, r12d
.Ls2_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Ls2_done

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]        # r13 = FnSym ptr
    movzx edi, word ptr [r13 + FN_OFF_MOD]
    call mod_set

    # Check after resolving --target and @target. Only the hosted 64-bit
    # generators implement the internal fixed-array result convention.
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_CHECKED
    jnz .Ls2_next
    movzx eax, byte ptr [r13 + FN_OFF_RET_TYPE]
    cmp eax, TY_SLICE_BASE
    jb .Ls2_sig_ok
    cmp eax, TY_ARRAY_BASE
    jb .Ls2_bad_array                       # slices could outlive their source
    cmp eax, TY_ARRAY_BASE + 16
    jae .Ls2_sig_ok
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_EXPORT_C | FLAG_FN_ASYNC | FLAG_TEST
    jnz .Ls2_bad_array
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Ls2_bad_array
    # The executable entry point has no caller-provided result slot.
    cmp word ptr [r13 + FN_OFF_MOD], 0
    jne .Ls2_array_target
    cmp dword ptr [r13 + FN_OFF_NAME_LEN], 4
    jne .Ls2_array_target
    mov rax, qword ptr [r13 + FN_OFF_NAME_PTR]
    cmp dword ptr [rax], 0x6e69616d           # main
    je .Ls2_bad_array
.Ls2_array_target:
    mov rax, qword ptr [rip + g_target]
    cmp eax, TARGET_X86_64
    je .Ls2_sig_ok
    cmp eax, TARGET_OBJ
    jb .Ls2_bad_array
    cmp eax, TARGET_WINDOWS_X64
    jbe .Ls2_sig_ok
    cmp eax, TARGET_WINDOWS_ARM64
    je .Ls2_sig_ok
    cmp eax, TARGET_FREEBSD_X64
    je .Ls2_sig_ok
    cmp eax, TARGET_FREEBSD_ARM64
    je .Ls2_sig_ok
.Ls2_bad_array:
    mov edi, dword ptr [r13 + FN_OFF_DEF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_ret_title]
    lea rcx, [rip + .Le_arr_ret_cause]
    lea r8, [rip + .Le_arr_ret_help]
    call diag_report
    jmp .Ls2_next
.Ls2_sig_ok:
    # Extern declarations have a signature but no body.
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Ls2_defined_fn
    mov rdi, r13
    call sema_check_extern
    jmp .Ls2_next

.Ls2_defined_fn:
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
    mov qword ptr [rip + s_switch_depth], 0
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
    call diag_report_fn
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

    # Never let an array result escape with an uninitialized caller slot.
    movzx eax, byte ptr [r13 + FN_OFF_RET_TYPE]
    cmp eax, TY_ARRAY_BASE
    jb .Ls2_frame
    cmp eax, TY_ARRAY_BASE + 16
    jae .Ls2_frame
    mov rdi, qword ptr [r14 + NODE_OFF_B]
    call sema_array_returns
    test eax, eax
    jnz .Ls2_frame
    mov edi, dword ptr [r13 + FN_OFF_DEF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_no_ret]
    lea rcx, [rip + .Le_arr_no_ret_cause]
    lea r8, [rip + .Le_arr_no_ret_help]
    xor r9d, r9d
    call diag_report_fn
.Ls2_frame:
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
    call sema_compute_sync_frees
    call sema_ownership_all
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

# Errors that many checks share, at the token of the node r12 points to
sema_err_arg:                       # an argument has the wrong type
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
sema_err_arg_at:                    # the same at token edi
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_ty_arg_title]
    lea rcx, [rip + .Le_ty_arg_cause]
    lea r8, [rip + .Le_ty_arg_bi_help]
    xor r9d, r9d
    jmp diag_report_fn
sema_err_buf_var_at:                # byte buffer argument must be a named variable (at token edi)
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_buf_var_title]
    lea rcx, [rip + .Le_buf_var_cause]
    lea r8, [rip + .Le_buf_var_help]
    xor r9d, r9d
    jmp diag_report_fn
sema_err_unsafe:                    # an unsafe operation in safe code
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_unsafe_code]
    lea rdx, [rip + .Le_unsafe_op_title]
    lea rcx, [rip + .Le_unsafe_op_cause]
    lea r8, [rip + .Le_unsafe_op_help]
    xor r9d, r9d
    jmp diag_report_fn
sema_err_immut:                     # a write to an immutable variable; r9 = its token + 1
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .Le_immut_code]
    lea rdx, [rip + .Le_immut_title]
    lea rcx, [rip + .Le_immut_cause]
    lea r8, [rip + .Le_immut_help]
    jmp diag_report_fn

# sema_array_param_error(rax=NODE_PARAM ptr)
sema_array_param_error:
    mov edi, dword ptr [rax + NODE_OFF_TOK]
    lea rsi, [rip + .Le_ty_code]
    lea rdx, [rip + .Le_arr_param_title]
    lea rcx, [rip + .Le_arr_param_cause]
    lea r8, [rip + .Le_arr_param_help]
    call diag_report
    ret

# sema_check_extern(rdi=FnSym): Windows x64 imports use simple DLL basenames
# and scalar values. In particular, a slice would occupy two ABI slots.
sema_check_extern:
    mov eax, dword ptr [rdi + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rax + NODE_OFF_D]
    test rdx, rdx
    jz .Lext_types
    mov ecx, dword ptr [rdx + TOK_OFF_LEN]
    sub ecx, 2                               # strip quotes
    cmp ecx, 5
    jb .Lext_bad_name
    mov rsi, qword ptr [rdx + TOK_OFF_PTR]
    inc rsi
    mov edx, dword ptr [rsi + rcx - 4]
    or edx, 0x20202000
    cmp edx, 0x6c6c642e                      # ".dll", case insensitive
    jne .Lext_bad_name
.Lext_name_char:
    movzx edx, byte ptr [rsi]
    inc rsi
    cmp dl, '.'; je 1f
    cmp dl, '_'; je 1f
    cmp dl, '-'; je 1f
    cmp dl, '0'; jb .Lext_bad_name
    cmp dl, '9'; jbe 1f
    or dl, 32
    cmp dl, 'a'; jb .Lext_bad_name
    cmp dl, 'z'; ja .Lext_bad_name
1:  dec ecx
    jnz .Lext_name_char
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lext_bad_target
.Lext_types:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lext_ok
    cmp dword ptr [rdi + FN_OFF_RET_TYPE], TY_F64
    ja .Lext_bad_type
    mov rcx, qword ptr [rax + NODE_OFF_A]
.Lext_param:
    cmp rcx, -1
    je .Lext_ok
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rcx + NODE_OFF_TYPE]
    dec eax
    cmp eax, TY_F64 - 1
    ja .Lext_bad_type
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT]
    jmp .Lext_param
.Lext_ok:
    ret
.Lext_bad_name:
    lea rdx, [rip + .Le_dll_name]
    lea rcx, [rip + .Le_dll_chars]
    lea r8, [rip + .Le_dll_example]
    jmp .Lext_report
.Lext_bad_target:
    lea rdx, [rip + .Le_dll_target]
    lea rcx, [rip + .Le_dll_platform]
    lea r8, [rip + .Le_dll_build]
    jmp .Lext_report
.Lext_bad_type:
    lea rdx, [rip + .Le_dll_type]
    lea rcx, [rip + .Le_dll_scalar]
    lea r8, [rip + .Le_dll_ptr]
.Lext_report:
    mov edi, dword ptr [rdi + FN_OFF_DEF_TOK]
    lea rsi, [rip + .Le_fsos_code]
    call diag_report
    ret

# Legacy Pass-2 sync-lifetime hooks (superseded by unified ownership.inc pass #63).
sema_sync_owner:
sema_sync_arg:
    xor eax, eax
sema_sync_bind:
    ret

