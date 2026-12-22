# compiler/sema/sema.s - Type Checker & Default Memory-Safety Verifier
# Enforces:
#   - Safe & immutable bindings by default (`let x = 1;`)
#   - Explicit `let mut` for mutable bindings
#   - Explicit `unsafe { ... }` gate for `unsafe let`, `unsafe fn`, `mem_read`, `mem_write`
#   - Strict type checking, arity checking, scope resolution
#   - `@single_core` and `@target("...")` directive processing
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.section .bss
.align 8
s_cur_ret_type:  .quad 0
s_cur_stack_off: .quad 0    # grows downward: -8, -16, ...
s_in_unsafe:     .quad 0    # nesting depth of unsafe blocks/fns
s_loop_depth:    .quad 0    # nesting depth of while/for loops
s_fn_var_total:  .quad 0    # monotonic per-function unique var_id counter

.section .text

# find_fn(rdi=name_ptr, rsi=name_len) -> rax (fn_idx or -1)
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
    jae .Lff_none
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rax + FN_OFF_NAME_PTR]
    mov ecx, dword ptr [rax + FN_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz .Lff_found
    inc rbx
    jmp .Lff_loop
.Lff_found:
    mov rax, rbx
    jmp .Lff_ret
.Lff_none:
    mov rax, -1
.Lff_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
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

    pop r13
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

    # @single_core
    mov rdi, qword ptr [r12 + TOK_OFF_PTR]
    mov esi, dword ptr [r12 + TOK_OFF_LEN]
    lea rdx, [rip + .Ldir_single_core]
    call slice_eq_cstr
    test eax, eax
    jz .Lpd_chk_target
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
    mov dword ptr [r15 + FN_OFF_USE_TOK], -1
    mov dword ptr [r15 + FN_OFF_CALLED], 0

    # v0.1 passes arguments only in the 6 SysV registers; reject larger signatures
    cmp dword ptr [r15 + FN_OFF_NPARAMS], 6
    jbe .Ls1_np_ok
    mov rdi, r14
    lea rsi, [rip + .Le_np_code]
    lea rdx, [rip + .Le_np_title]
    lea rcx, [rip + .Le_np_cause]
    lea r8, [rip + .Le_np_help]
    xor r9d, r9d
    push 0
    call diag_report_tok
    add rsp, 8
.Ls1_np_ok:

    # Copy up to 8 param types
    mov rcx, qword ptr [r13 + NODE_OFF_A]   # first param node idx
    xor edx, edx
.Ls1_pt_loop:
    cmp rcx, -1
    je .Ls1_next
    cmp edx, 8
    jae .Ls1_next
    mov rax, rcx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r8b, byte ptr [rax + NODE_OFF_TYPE]
    mov byte ptr [r15 + FN_OFF_PTYPES + rdx], r8b
    inc edx
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Ls1_pt_loop

.Ls1_next:
    movsxd r12, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Ls1_loop

.Ls1_done:
    # --- Pass 2: Type-check & safety-check every function body ---
    xor r12d, r12d
.Ls2_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Ls2_done

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]        # r13 = FnSym ptr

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

.Ls2_param_loop:
    cmp r15, -1
    je .Ls2_body
    mov rbx, r15
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rbx + NODE_OFF_TOK]
    mov esi, dword ptr [rbx + NODE_OFF_TYPE]
    mov edx, FLAG_PARAM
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
    mov rax, qword ptr [rip + s_cur_stack_off]
    neg rax
    add rax, 15
    and rax, -16
    mov dword ptr [r13 + FN_OFF_FRAME], eax

    inc r12
    jmp .Ls2_loop

.Ls2_done:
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

    # Save scope & var_count
    mov r13, qword ptr [rip + g_var_count]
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
    cmp eax, NODE_EXPR_STMT
    je .Lss_expr
    jmp .Lss_ret

.Lss_block:
    call sema_block
    jmp .Lss_ret

.Lss_let:
    # Evaluate init expression first
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # inferred init type

    # Determine declared vs inferred type
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r14d, TY_UNKNOWN
    jne .Lss_let_chk_ty
    mov r14d, r13d
    mov dword ptr [r12 + NODE_OFF_TYPE], r14d
    jmp .Lss_let_dup

.Lss_let_chk_ty:
    cmp r14d, r13d
    je .Lss_let_dup
    # Allow ptr <-> i64 for unsafe bindings / inside unsafe blocks
    cmp r14d, TY_PTR
    jne .Lss_let_ty_err
    cmp r13d, TY_I64
    je .Lss_let_dup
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
    # Check RHS first
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # rhs type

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
    mov eax, dword ptr [rbx + VAR_OFF_TYPE]
    cmp eax, r13d
    je .Lss_ret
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
    cmp eax, r13d
    je .Lss_ret
    cmp eax, TY_VOID
    je .Lss_ret_ty_err
    cmp eax, TY_PTR
    jne .Lss_ret_ty_err
    cmp r13d, TY_I64
    je .Lss_ret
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
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lss_ret
    call sema_stmt
    jmp .Lss_ret

.Lss_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    inc qword ptr [rip + s_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_block
    dec qword ptr [rip + s_loop_depth]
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
    # Evaluate start & end bounds in enclosing scope
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    cmp eax, TY_STR
    je .Lss_fr_tyerr
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    cmp eax, TY_STR
    jne .Lss_fr_scope
.Lss_fr_tyerr:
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
    mov esi, TY_I64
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

.Lss_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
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
    je .Lse_i64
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
    jmp .Lse_i64

.Lse_i64:  mov eax, TY_I64;  jmp .Lse_ret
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
    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_BANG
    je .Lse_un_bool
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
.Lse_un_bool:
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_BOOL
    mov eax, TY_BOOL
    jmp .Lse_ret

.Lse_binary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call sema_expr
    mov r13d, eax           # lhs type
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call sema_expr
    mov r14d, eax           # rhs type

    mov ecx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jae .Lse_bin_cmp
    # Arithmetic (+ - * / %): reject str operands
    cmp r13d, TY_STR
    je .Lse_bin_tyerr
    cmp r14d, TY_STR
    je .Lse_bin_tyerr
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    mov eax, TY_I64
    jmp .Lse_ret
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
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    shl rax, TOK_SHIFT
    add rax, qword ptr [rip + g_toks]
    mov r14, qword ptr [rax + TOK_OFF_PTR]
    mov r15d, dword ptr [rax + TOK_OFF_LEN]

    # Builtin: print
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_print]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_print

    # Builtin: println
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_println]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_println

    # Builtin: mem_read (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_read]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_read

    # Builtin: mem_write (UNSAFE)
    mov rdi, r14; mov rsi, r15; lea rdx, [rip + .Lbi_mem_write]
    call slice_eq_cstr; test eax, eax; jnz .Lse_bi_mem_write

    # User-defined function
    mov rdi, r14
    mov rsi, r15
    call sema_find_fn
    cmp rax, -1
    jne .Lse_c_user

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
    mov eax, TY_I64
    jmp .Lse_ret

.Lse_bi_print:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINT
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    je .Lse_ret_void
    jmp .Lse_arity_err_bi

.Lse_bi_println:
    mov dword ptr [r12 + NODE_OFF_SYM], BUILTIN_PRINTLN
    mov dword ptr [r12 + NODE_OFF_TYPE], TY_VOID
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 1
    je .Lse_ret_void
    jmp .Lse_arity_err_bi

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
    # Verify argument types match parameter types
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lse_pt_loop:
    cmp r13, -1
    je .Lse_cu_ret
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, byte ptr [rbx + FN_OFF_PTYPES + r14]
    cmp ecx, edx
    je .Lse_pt_next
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
    inc r14d
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lse_pt_loop

.Lse_cu_ret:
    mov eax, dword ptr [rbx + FN_OFF_RET_TYPE]
    mov dword ptr [r12 + NODE_OFF_TYPE], eax

.Lse_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.section .rodata
.Ldir_single_core:  .asciz "single_core"
.Ldir_target:       .asciz "target"
.Ldir_luma:         .asciz "luma"
.Lbi_print:         .asciz "print"
.Lbi_println:       .asciz "println"
.Lbi_mem_read:      .asciz "mem_read"
.Lbi_mem_write:     .asciz "mem_write"

.Le_unsafe_code:     .asciz "E0101"
.Le_unsafe_op_title: .asciz "memory safety violation: unsafe operation in safe context"
.Le_unsafe_op_cause: .asciz "Luma is memory-safe by default; raw memory/hardware calls are blocked outside unsafe blocks"
.Le_unsafe_op_help:  .asciz "wrap this statement inside an explicit 'unsafe { ... }' block or use a safe abstraction"
.Le_unsafe_var_title:.asciz "memory safety violation: unsafe binding accessed outside unsafe block"
.Le_unsafe_var_cause:.asciz "this variable was explicitly declared with 'unsafe let' and cannot be touched in safe code"
.Le_unsafe_var_help: .asciz "access this binding inside 'unsafe { ... }', or re-declare it as a safe 'let' binding"
.Le_unsafe_fn_title: .asciz "memory safety violation: calling 'unsafe fn' outside unsafe block"
.Le_unsafe_fn_cause: .asciz "functions marked 'unsafe fn' uphold manual safety invariants that the compiler cannot verify"

.Le_immut_code:      .asciz "E0201"
.Le_immut_title:     .asciz "cannot assign to immutable binding"
.Le_immut_cause:     .asciz "variables declared with 'let' or 'const' are memory-safe and immutable by default"
.Le_immut_help:      .asciz "change the declaration to 'let mut <name> = ...;' if you intend to mutate this variable"

.Le_dup_code:        .asciz "E0202"
.Le_dup_var_title:   .asciz "duplicate variable declaration in the same scope"
.Le_dup_var_cause:   .asciz "a binding with this exact name already exists in the current lexical block"
.Le_dup_var_help:    .asciz "choose a distinct variable name, or mutate the existing variable if it is 'let mut'"
.Le_dup_fn_title:    .asciz "duplicate function definition"
.Le_dup_fn_cause:    .asciz "another function with the same name was already defined in this module"
.Le_dup_fn_help:     .asciz "rename one of the functions or remove the duplicate definition"

.Le_undef_var_code:  .asciz "E0301"
.Le_undef_var_title: .asciz "use of undeclared variable"
.Le_undef_var_cause: .asciz "no variable with this name is visible in the current or enclosing scope"
.Le_undef_var_help:  .asciz "declare it first with 'let <name> = <value>;' (or check for a spelling typo)"

.Le_undef_fn_code:   .asciz "E0302"
.Le_undef_fn_title:  .asciz "call to undeclared function"
.Le_undef_fn_cause:  .asciz "no function or builtin with this name exists in this compilation unit"
.Le_undef_fn_help:   .asciz "define 'fn <name>(...) { ... }' or check built-in names (print, println, mem_read, mem_write)"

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
.Le_ty_op_title:     .asciz "invalid operand type for arithmetic operator"
.Le_ty_op_cause:     .asciz "arithmetic operators (+, -, *, /, %) require integer operands, not strings"
.Le_ty_op_help:      .asciz "use numeric i64 operands for arithmetic expressions"
.Le_ty_arg_title:    .asciz "argument type mismatch in function call"
.Le_ty_strcmp_title: .asciz "comparison and logical operators are not supported on 'str' values yet"
.Le_ty_strcmp_cause: .asciz "str values are string-literal pointers in v0.1; comparing them would compare addresses, not contents"
.Le_ty_strcmp_help:  .asciz "compare integers or bools instead; string comparison is planned for a later version"
.Le_np_code:         .asciz "E0304"
.Le_np_title:        .asciz "function has more than 6 parameters"
.Le_np_cause:        .asciz "v0.1 passes arguments only in the 6 System V registers (rdi, rsi, rdx, rcx, r8, r9)"
.Le_np_help:         .asciz "reduce the parameter count to 6 or fewer, e.g. by splitting the function"
.Le_ty_arg_cause:    .asciz "the argument expression type does not match the parameter type in the callee signature"
.Le_ty_arg_help:     .asciz "pass a value matching the callee's parameter type shown at 'defined at'"
.Le_ty_range_title:  .asciz "range bounds in 'for .. of' must be integers"
.Le_ty_range_cause:  .asciz "start..end ranges iterate over integer indices (i64), not strings"
.Le_ty_range_help:   .asciz "use integer expressions for both bounds, e.g. 'for (let i of 0..10)'"
.Le_loop_code:       .asciz "E0203"
.Le_loop_title:      .asciz "'break' or 'continue' used outside of a loop"
.Le_loop_cause:      .asciz "loop control statements are only valid inside a 'for' or 'while' loop body"
.Le_loop_help:       .asciz "move this statement inside a loop, or use 'return' to exit a function"
.Le_ver_code:        .asciz "E0502"
.Le_ver_title:       .asciz "source file requires a newer Luma compiler version"
.Le_ver_cause:       .asciz "the '@luma(\"...\")' minimum version requirement is newer than this compiler (check 'luma --version')"
.Le_ver_help:        .asciz "upgrade the Luma compiler or lower the '@luma(\"...\")' version requirement if compatible"
