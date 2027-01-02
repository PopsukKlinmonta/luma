# compiler/ir/opt.s - Fast Multi-Pass Optimizer (Pure x86_64 ASM)
# Performs general-purpose, sound optimizations in linear time:
#   1. Constant folding (+, -, *, /, %, comparisons, unary -, !)
#   2. Intra-function immutable `let` constant propagation
#   3. Whole-program constant-parameter propagation (for non-exported fns)
#   4. Leaf-function detection & Additive/Direct Tail-Recursion analysis (TRE)
.intel_syntax noprefix
.include "compiler/common/defs.inc"

.ifndef NODE_SLICE_EXPR
.equ NODE_SLICE_EXPR, 51
.endif

.equ OPT_MAX_VARS,  16384
.equ OPT_MAX_FNS,   16384

SEC_BSS
.p2align 3
opt_vconst_flag: .quad 0                        # 1 byte per var_id
opt_vconst_val:  .quad 0                        # i64 constant value
opt_pstate:      .quad 0                        # 0=unseen, 1=const, 2=varying
opt_pval:        .quad 0                        # i64 constant arg value
opt_cur_fn:      .quad 0
opt_call_cnt:    .quad 0
opt_tre_add_cnt: .quad 0
opt_tre_dir_cnt: .quad 0
opt_tre_bad:     .quad 0

# Parallel loop purity & reduction analyzer state
opt_par_ok:      .quad 0
opt_par_work:    .quad 0        # 1 if body has a call or inner loop
opt_par_iv_id:   .quad 0        # loop variable var_id (locals inside loop have id >= iv_id)
opt_par_acc_id:  .quad 0        # single outer accumulator var_id (-1 set at runtime)
opt_par_mod_c:   .quad 0        # 0 = plain `+`, >0 = `(acc + x) % C`
opt_par_inner:   .quad 0        # nesting depth of inner loops inside candidate body
opt_fn_pure_ok:  .quad 0
opt_ctx_fn:      .quad 0
opt_ctx_fnptr:   .quad 0
opt_ctx_changed: .quad 0

.global g_par_mod_vals
g_par_mod_vals:  .space 256 * 8
.global g_par_loop_cnt
g_par_loop_cnt:  .quad 0
.global g_par_sdc_mid
g_par_sdc_mid:   .quad 0
.global g_par_sdc_split
g_par_sdc_split: .quad 0

opt_sdc_ok:      .quad 0
opt_sdc_sym0:    .quad 0
opt_sdc_sym1:    .quad 0
opt_sdc_sym2:    .quad 0
opt_acc_ok:      .quad 0
opt_acc_seen:    .quad 0
opt_acc_depth:   .quad 0

# Single-expression leaf function inliner state
opt_inl_expr:    .quad 0                        # expr node_idx or -1
opt_inl_eager:   .quad 0                        # parameter is the first leaf and used once
opt_inl_args:    .space 8 * 8                   # current call-site arg node indices
opt_inl_nodes:   .quad 0
opt_inl_bad:     .quad 0
opt_inl_nparams: .quad 0
opt_inl_fn:      .quad 0
opt_inl_changed: .quad 0
opt_inl_loop_depth: .quad 0

.p2align 3
# The sum of per-function variable counts bounds every local ID.
# Keep the tables on adjacent pages for small inputs. Re-evaluate both
# limits on every compilation in case a project builds several modules.
.equ OPT_SMALL_VARS, 256
.equ OPT_SMALL_FNS, 128
.equ OPT_VAR_BYTES, 1 + 8
.equ OPT_FN_BYTES, 8 + 64 + 4 * 8
opt_small: .space OPT_SMALL_VARS * OPT_VAR_BYTES + OPT_SMALL_FNS * OPT_FN_BYTES
opt_var_limit: .quad 0
opt_fn_limit: .quad 0
opt_large: .quad 0
SEC_TEXT

opt_ensure_bufs:
    cmp qword ptr [rip + g_fn_count], OPT_SMALL_FNS
    ja .Lopt_large
    cmp qword ptr [rip + g_vmeta_count], OPT_SMALL_VARS
    ja .Lopt_large
    lea rax, [rip + opt_small]
    mov ecx, OPT_SMALL_VARS
    mov edx, OPT_SMALL_FNS
    jmp .Lopt_layout
.Lopt_large:
    mov rax, qword ptr [rip + opt_large]
    test rax, rax
    jnz .Lopt_have
    mov rdi, OPT_MAX_VARS * OPT_VAR_BYTES + OPT_MAX_FNS * OPT_FN_BYTES
    call sys_mmap_anon
    test rax, rax
    jns 9f
    jmp fatal_arena_oom
9:
    mov qword ptr [rip + opt_large], rax
.Lopt_have:
    mov ecx, OPT_MAX_VARS
    mov edx, OPT_MAX_FNS
.Lopt_layout:
    mov qword ptr [rip + opt_var_limit], rcx
    mov qword ptr [rip + opt_fn_limit], rdx
    mov qword ptr [rip + opt_vconst_flag], rax
    add rax, rcx
    mov qword ptr [rip + opt_vconst_val], rax
    lea rax, [rax + rcx * 8]
    mov qword ptr [rip + opt_pstate], rax
    lea rax, [rax + rdx * 8]
    mov qword ptr [rip + opt_pval], rax
    mov rcx, rdx
    shl rcx, 6
    add rax, rcx
    mov qword ptr [rip + g_par_sdc_mid], rax
    lea rax, [rax + rdx * 8]
    mov qword ptr [rip + g_par_sdc_split], rax
    lea rax, [rax + rdx * 8]
    mov qword ptr [rip + opt_inl_expr], rax
    lea rax, [rax + rdx * 8]
    mov qword ptr [rip + opt_inl_eager], rax
    ret

# opt_run() -> runs all optimization & analysis passes across g_fns
.global opt_run
opt_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    call opt_ensure_bufs

    # --- Phase 1: Per-function constant folding & immutable local constprop ---
    xor r12d, r12d
.Lo1_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lo1_done
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx esi, word ptr [rax + FN_OFF_NVARS]
    cmp esi, dword ptr [rip + opt_var_limit]
    jbe 1f
    mov esi, dword ptr [rip + opt_var_limit]
1:  test esi, esi
    jz 2f
    mov rdi, qword ptr [rip + opt_vconst_flag]
    call mem_zero
2:  mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]   # body block
    mov rbx, rdi
    call opt_scan_addr_of
    mov rdi, rbx
    call opt_fold_prop
    inc r12
    jmp .Lo1_loop

.Lo1_done:
    # --- Phase 2: Whole-program constant-parameter propagation ---
    mov rsi, qword ptr [rip + g_fn_count]
    cmp rsi, OPT_MAX_FNS
    jbe 1f
    mov esi, OPT_MAX_FNS
1:  shl esi, 3
    test esi, esi
    jz 2f
    mov rdi, qword ptr [rip + opt_pstate]
    call mem_zero
2:

    # Scan all calls across all functions
    xor r12d, r12d
.Lo2_scan:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lo2_apply
    mov rax, r12
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_collect_call_args
    inc r12
    jmp .Lo2_scan

.Lo2_apply:
    xor r12d, r12d
.Lo2_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lo3_start
    cmp r12, OPT_MAX_FNS
    jae .Lo3_start

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]
    # Skip exported/extern functions and functions with slice parameters or aggregate sret
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXPORT | FLAG_EXTERN | FLAG_FN_SLICE_PARAMS | FLAG_FN_SRET
    jnz .Lo2_fn_next

    # Seed opt_vconst_flag from constant params (var_id == param_idx)
    movzx esi, word ptr [r13 + FN_OFF_NVARS]
    cmp esi, dword ptr [rip + opt_var_limit]
    jbe 1f
    mov esi, dword ptr [rip + opt_var_limit]
1:  test esi, esi
    jz 2f
    mov rdi, qword ptr [rip + opt_vconst_flag]
    call mem_zero
2:
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_scan_addr_of

    mov r14d, dword ptr [r13 + FN_OFF_NPARAMS]
    cmp r14d, 8
    jbe .Lo2_np_ok
    mov r14d, 8
.Lo2_np_ok:
    xor ebx, ebx            # param idx
    xor ecx, ecx            # any_const flag
.Lo2_p_loop:
    cmp rbx, r14
    jae .Lo2_p_done
    mov rax, r12
    shl rax, 3
    add rax, rbx
    mov r8, qword ptr [rip + opt_pstate]
    cmp byte ptr [r8 + rax], 1
    jne .Lo2_p_next
    # Param rbx is constant across all call sites (skip if address-taken)
    mov r8, qword ptr [rip + opt_vconst_flag]
    cmp byte ptr [r8 + rbx], 0
    jne .Lo2_p_next
    mov r9, qword ptr [rip + opt_pval]
    mov rdx, qword ptr [r9 + rax * 8]
    mov byte ptr [r8 + rbx], 1
    mov r9, qword ptr [rip + opt_vconst_val]
    mov qword ptr [r9 + rbx * 8], rdx
    mov ecx, 1
.Lo2_p_next:
    inc rbx
    jmp .Lo2_p_loop

.Lo2_p_done:
    test ecx, ecx
    jz .Lo2_fn_next
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_fold_prop

.Lo2_fn_next:
    inc r12
    jmp .Lo2_fn_loop

    # --- Phase 2.5 & Phase 3: Leaf Function Inlining, Leaf & TRE Analysis ---
.Lo3_start:
    cmp qword ptr [rip + g_no_kernels], 0
    jne 1f
    call opt_inline_leaf_calls
1:  xor r12d, r12d
.Lo3_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lo_ret

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]

    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lo3_next

    mov qword ptr [rip + opt_cur_fn], r12
    mov qword ptr [rip + opt_call_cnt], 0
    mov qword ptr [rip + opt_tre_add_cnt], 0
    mov qword ptr [rip + opt_tre_dir_cnt], 0
    mov qword ptr [rip + opt_tre_bad], 0

    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_analyze_fn

    # Returning a borrowed container calls a clone helper even if the source
    # body contains only `return parameter;`.
    xor eax, eax
    cmp qword ptr [rip + opt_call_cnt], 0
    jne .Lo3_set_leaf
    movzx ecx, byte ptr [r13 + FN_OFF_RET_TYPE]
    sub ecx, TY_SB
    cmp ecx, TY_SLICE_BASE - TY_SB
    jb .Lo3_set_leaf
    mov eax, 1
.Lo3_set_leaf:
    mov byte ptr [r13 + FN_OFF_IS_LEAF], al

    # Tail-Recursion Eligibility (only if 1..4 params, ret_type == TY_I64, no void returns)
    mov byte ptr [r13 + FN_OFF_TRE_KIND], 0
    cmp qword ptr [rip + g_no_kernels], 0
    jne .Lo3_next
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
    jnz .Lo3_next
    cmp dword ptr [r13 + FN_OFF_NPARAMS], 1
    jb .Lo3_next
    cmp dword ptr [r13 + FN_OFF_NPARAMS], 4
    ja .Lo3_next
    cmp dword ptr [r13 + FN_OFF_RET_TYPE], TY_I64
    jne .Lo3_next
    cmp qword ptr [rip + opt_tre_bad], 0
    jne .Lo3_next

    cmp qword ptr [rip + opt_tre_add_cnt], 0
    je .Lo3_chk_dir
    mov byte ptr [r13 + FN_OFF_TRE_KIND], 2 # a direct tail call adds 0 to the accumulator
    jmp .Lo3_next

.Lo3_chk_dir:
    cmp qword ptr [rip + opt_tre_dir_cnt], 0
    je .Lo3_next
    mov byte ptr [r13 + FN_OFF_TRE_KIND], 1

.Lo3_next:
    inc r12
    jmp .Lo3_loop

.Lo_ret:
    # --- Phase 4: Function Purity & Default Multi-Core Parallel `for..of` Analysis ---
    call opt_analyze_parallel_loops
    # --- Phase 5: Post-pass AST & Optimization Invariant Verification (#204) ---
    call opt_verify_tree

    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_scan_addr_of(rdi=node_idx) - Pre-scan a function body and mark every
# variable passed to addrOf(v) with opt_vconst_flag[v] = 2 ("address-taken")
# so constant propagation never folds reads of v anywhere in the function
# (including before addrOf(v) in loops).
opt_scan_addr_of:
    push rbp
    mov rbp, rsp
    push rbx
    push r12

    cmp rdi, -1
    je .Losao_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;        je .Losao_list_a
    cmp eax, NODE_CALL;         je .Losao_call
    cmp eax, NODE_LET;          je .Losao_a
    cmp eax, NODE_ASSIGN;       je .Losao_a
    cmp eax, NODE_RETURN;       je .Losao_a
    cmp eax, NODE_EXPR_STMT;    je .Losao_a
    cmp eax, NODE_IF;           je .Losao_abc
    cmp eax, NODE_WHILE;        je .Losao_ab
    cmp eax, NODE_FOR;          je .Losao_abcd
    cmp eax, NODE_FOR_RANGE;    je .Losao_abc
    cmp eax, NODE_INDEX;        je .Losao_a
    cmp eax, NODE_INDEX_ASSIGN; je .Losao_ab
    cmp eax, NODE_FIELD;        je .Losao_a
    cmp eax, NODE_FIELD_INIT;   je .Losao_a
    cmp eax, NODE_OPT_WRAP;     je .Losao_a
    cmp eax, NODE_RES_OK;       je .Losao_a
    cmp eax, NODE_RES_ERR;      je .Losao_a
    cmp eax, NODE_TRY_OP;       je .Losao_a
    cmp eax, NODE_COALESCE;     je .Losao_ab
    cmp eax, NODE_TRY;          je .Losao_ab
    cmp eax, NODE_METHOD;       je .Losao_method
    cmp eax, NODE_CALL_IND;     je .Losao_method
    cmp eax, NODE_FIELD_ASSIGN; je .Losao_ab
    cmp eax, NODE_ARRAY_LIT;    je .Losao_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Losao_list_a
    cmp eax, NODE_FOR_EACH;     je .Losao_c
    cmp eax, NODE_SWITCH;       je .Losao_switch
    cmp eax, NODE_MATCH;        je .Losao_switch
    cmp eax, NODE_AWAIT;        je .Losao_a
    cmp eax, NODE_SLICE_EXPR;   je .Losao_abc
    cmp eax, NODE_CASE;         je .Losao_c
    cmp eax, NODE_ENUM_VAL;     je .Losao_list_a
    cmp eax, NODE_UNARY;        je .Losao_a
    cmp eax, NODE_CAST;         je .Losao_a
    cmp eax, NODE_BINARY;       je .Losao_ab
    jmp .Losao_ret

.Losao_call:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    jne .Losao_list_a
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    cmp rbx, -1; je .Losao_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Losao_list_a
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + opt_var_limit]
    jae .Losao_list_a
    mov r8, qword ptr [rip + opt_vconst_flag]
    mov byte ptr [r8 + rcx], 2
.Losao_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Losao_la_loop:
    cmp rbx, -1; je .Losao_ret
    mov rdi, rbx; call opt_scan_addr_of
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Losao_la_loop

.Losao_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_scan_addr_of
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_scan_addr_of
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_scan_addr_of
    jmp .Losao_ret

.Losao_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_scan_addr_of
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Losao_ret
    mov rdi, rbx; call opt_scan_addr_of
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Losao_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_fold_prop(rdi=node_idx) - Constant Folding + Immutable Var Substitution
opt_fold_prop:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lofp_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lofp_list_a
    cmp eax, NODE_CALL;      je .Lofp_call
    cmp eax, NODE_LET;       je .Lofp_let
    cmp eax, NODE_ASSIGN;    je .Lofp_child_a
    cmp eax, NODE_RETURN;    je .Lofp_child_a
    cmp eax, NODE_EXPR_STMT; je .Lofp_child_a
    cmp eax, NODE_IF;        je .Lofp_if
    cmp eax, NODE_WHILE;     je .Lofp_while
    cmp eax, NODE_FOR;       je .Lofp_for
    cmp eax, NODE_FOR_RANGE; je .Lofp_for_range
    cmp eax, NODE_INDEX;     je .Lofp_child_a
    cmp eax, NODE_INDEX_ASSIGN; je .Lofp_while
    cmp eax, NODE_FIELD;     je .Lofp_child_a
    cmp eax, NODE_FIELD_INIT; je .Lofp_child_a
    cmp eax, NODE_OPT_WRAP;  je .Lofp_child_a
    cmp eax, NODE_RES_OK;    je .Lofp_child_a
    cmp eax, NODE_RES_ERR;   je .Lofp_child_a
    cmp eax, NODE_TRY_OP;    je .Lofp_child_a
    cmp eax, NODE_COALESCE;  je .Lofp_while
    cmp eax, NODE_TRY;       je .Lofp_while
    cmp eax, NODE_METHOD;    je .Lofp_method
    cmp eax, NODE_CALL_IND;  je .Lofp_method
    cmp eax, NODE_FIELD_ASSIGN; je .Lofp_while
    cmp eax, NODE_ARRAY_LIT; je .Lofp_list_a
    cmp eax, NODE_STRUCT_LIT; je .Lofp_list_a
    cmp eax, NODE_FOR_EACH;  je .Lofp_for_each
    cmp eax, NODE_SWITCH;    je .Lofp_switch
    cmp eax, NODE_MATCH;     je .Lofp_switch
    cmp eax, NODE_AWAIT;     je .Lofp_child_a
    cmp eax, NODE_SLICE_EXPR; je .Lofp_if
    cmp eax, NODE_CASE;      je .Lofp_case
    cmp eax, NODE_ENUM_VAL;  je .Lofp_list_a
    cmp eax, NODE_IDENT;     je .Lofp_ident
    cmp eax, NODE_UNARY;     je .Lofp_unary
    cmp eax, NODE_CAST;      je .Lofp_child_a
    cmp eax, NODE_BINARY;    je .Lofp_binary
    jmp .Lofp_ret

.Lofp_call:
    # Never fold a direct identifier argument of addrOf(v) into NODE_INT (issue #518),
    # and keep v marked address-taken (2) since writes through addrOf(v) mutate it (#761).
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    jne .Lofp_list_a
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    cmp rbx, -1; je .Lofp_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lofp_list_a
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + opt_var_limit]
    jae .Lofp_ret
    mov r8, qword ptr [rip + opt_vconst_flag]
    mov byte ptr [r8 + rcx], 2
    jmp .Lofp_ret
.Lofp_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lofp_la_loop:
    cmp rbx, -1
    je .Lofp_ret
    mov rdi, rbx
    call opt_fold_prop
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lofp_la_loop

.Lofp_let:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_fold_prop
    # If immutable & safe & init is NODE_INT -> record constant for propagation
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT | FLAG_UNSAFE
    jnz .Lofp_ret
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lofp_ret
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lofp_ret
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + opt_var_limit]
    jae .Lofp_ret
    mov r8, qword ptr [rip + opt_vconst_flag]
    cmp byte ptr [r8 + rcx], 0
    jne .Lofp_ret
    mov rdx, qword ptr [rax + NODE_OFF_A]
    mov byte ptr [r8 + rcx], 1
    mov r9, qword ptr [rip + opt_vconst_val]
    mov qword ptr [r9 + rcx * 8], rdx
    jmp .Lofp_ret

.Lofp_ident:
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + opt_var_limit]
    jae .Lofp_ret
    mov r8, qword ptr [rip + opt_vconst_flag]
    cmp byte ptr [r8 + rcx], 1
    jne .Lofp_ret
    mov r9, qword ptr [rip + opt_vconst_val]
    mov rdx, qword ptr [r9 + rcx * 8]
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_INT    # keeps the variable's type
    mov qword ptr [r12 + NODE_OFF_A], rdx
    jmp .Lofp_ret

.Lofp_child_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_fold_prop
    jmp .Lofp_ret

.Lofp_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_while:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_fold_prop
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    jmp .Lofp_ret
.Lofp_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lofp_ret
    mov rdi, rbx; call opt_fold_prop
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Lofp_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_fold_prop
    jmp .Lofp_ret

.Lofp_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_fold_prop
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lofp_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lofp_ret
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS
    jne .Lofp_ret
    mov rdi, qword ptr [rax + NODE_OFF_A]
    neg rdi
    jo .Lofp_ret                    # -(i64.MIN): leave for the runtime overflow check
    mov rbx, rdi
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp esi, TY_U64
    je .Lofp_ret
    xor edx, edx
    call ty_fits
    test eax, eax
    jz .Lofp_ret
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], rbx
    jmp .Lofp_ret

.Lofp_binary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_fold_prop
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_fold_prop

    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14, qword ptr [r12 + NODE_OFF_B]
    cmp r13, -1; je .Lofp_ret
    cmp r14, -1; je .Lofp_ret
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]

    # Canonicalize commutative ops: put NODE_INT on RHS (`3 * n` -> `n * 3`, `1 + x` -> `x + 1`)
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INT
    jne .Lofp_chk_both
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    je .Lofp_fold_ints
    mov edx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp edx, TOK_PLUS;      je .Lofp_swap
    cmp edx, TOK_PLUS_WRAP; je .Lofp_swap
    cmp edx, TOK_STAR;      je .Lofp_swap
    cmp edx, TOK_STAR_WRAP; je .Lofp_swap
    cmp edx, TOK_AMP;       je .Lofp_swap
    cmp edx, TOK_PIPE;      je .Lofp_swap
    cmp edx, TOK_CARET;     je .Lofp_swap
    cmp edx, TOK_EQ;        je .Lofp_swap
    cmp edx, TOK_NEQ;       je .Lofp_swap
    jmp .Lofp_ret
.Lofp_swap:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    mov qword ptr [r12 + NODE_OFF_A], rcx
    mov qword ptr [r12 + NODE_OFF_B], rax
    # Re-check algebraic/strength-reduction rules with RHS=NODE_INT
    xchg r13, r14

.Lofp_chk_both:
    # Algebraic identities & power-of-two strength reduction when RHS (r14) is NODE_INT
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    jne .Lofp_ret
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_INT
    je .Lofp_fold_ints
    # Only eliminate RHS/LHS when LHS (r13) is pure (NODE_IDENT)
    mov rcx, qword ptr [r14 + NODE_OFF_A]
    mov edx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, NODE_IDENT
    jne .Lofp_sr_only
    # Identities producing LHS (x)
    test rcx, rcx
    jnz .Lofp_id_one
    cmp edx, TOK_PLUS;       je .Lofp_keep_lhs
    cmp edx, TOK_PLUS_WRAP;  je .Lofp_keep_lhs
    cmp edx, TOK_MINUS;      je .Lofp_keep_lhs
    cmp edx, TOK_MINUS_WRAP; je .Lofp_keep_lhs
    cmp edx, TOK_PIPE;       je .Lofp_keep_lhs
    cmp edx, TOK_CARET;      je .Lofp_keep_lhs
    cmp edx, TOK_SHL;        je .Lofp_keep_lhs
    cmp edx, TOK_SHR;        je .Lofp_keep_lhs
    # Identities producing 0
    cmp edx, TOK_STAR;       je .Lofp_zero
    cmp edx, TOK_STAR_WRAP;  je .Lofp_zero
    cmp edx, TOK_AMP;        je .Lofp_zero
    jmp .Lofp_ret
.Lofp_id_one:
    cmp rcx, 1
    jne .Lofp_sr_only
    cmp edx, TOK_STAR;       je .Lofp_keep_lhs
    cmp edx, TOK_STAR_WRAP;  je .Lofp_keep_lhs
    cmp edx, TOK_SLASH;      je .Lofp_keep_lhs
    cmp edx, TOK_PERCENT;    je .Lofp_zero
    jmp .Lofp_ret
.Lofp_keep_lhs:
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    mov dword ptr [r12 + NODE_OFF_KIND], eax
    mov eax, dword ptr [r13 + NODE_OFF_FLAGS]
    mov dword ptr [r12 + NODE_OFF_FLAGS], eax
    mov eax, dword ptr [r13 + NODE_OFF_TOK]
    mov dword ptr [r12 + NODE_OFF_TOK], eax
    mov rax, qword ptr [r13 + NODE_OFF_SYM]
    mov qword ptr [r12 + NODE_OFF_SYM], rax
    mov rax, qword ptr [r13 + NODE_OFF_A]
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lofp_ret
.Lofp_zero:
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], 0
    jmp .Lofp_ret
.Lofp_sr_only:
    # Power-of-two strength reduction (exact, zero overflow risk!):
    #   unsigned u / 2^k  -> u >> k
    #   unsigned u % 2^k  -> u & (2^k - 1)
    #   wrapping x *% 2^k -> x << k  (only i64/u64 with 0 < k < 64)
    test rcx, rcx; jle .Lofp_ret
    lea rax, [rcx - 1]
    test rcx, rax; jnz .Lofp_ret            # not a power of 2
    bsf r8, rcx                             # k = log2(rcx)
    test r8, r8; jz .Lofp_ret               # k == 0 handled by identity rule
    cmp edx, TOK_STAR_WRAP
    je .Lofp_sr_mul
    cmp esi, TY_U8;  je .Lofp_sr_udiv
    cmp esi, TY_U16; je .Lofp_sr_udiv
    cmp esi, TY_U32; je .Lofp_sr_udiv
    cmp esi, TY_U64; je .Lofp_sr_udiv
    jmp .Lofp_ret
.Lofp_sr_mul:
    cmp esi, TY_I64; je 1f
    cmp esi, TY_U64; jne .Lofp_ret
1:  cmp r8, 63; jae .Lofp_ret
    mov dword ptr [r12 + NODE_OFF_EXTRA], TOK_SHL
    mov qword ptr [r14 + NODE_OFF_A], r8
    jmp .Lofp_ret
.Lofp_sr_udiv:
    cmp edx, TOK_SLASH
    je 2f
    cmp edx, TOK_PERCENT
    jne .Lofp_ret
    mov dword ptr [r12 + NODE_OFF_EXTRA], TOK_AMP
    mov qword ptr [r14 + NODE_OFF_A], rax   # rcx - 1
    jmp .Lofp_ret
2:  mov dword ptr [r12 + NODE_OFF_EXTRA], TOK_SHR
    mov qword ptr [r14 + NODE_OFF_A], r8    # log2(rcx)
    jmp .Lofp_ret

.Lofp_fold_ints:
    # Fold only when the exact result is representable in the expression's type;
    # anything that would overflow is left for the runtime check.
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_U64
    je .Lofp_ret
    cmp dword ptr [r13 + NODE_OFF_TYPE], TY_U64
    je .Lofp_ret
    mov rax, qword ptr [r13 + NODE_OFF_A]
    mov rcx, qword ptr [r14 + NODE_OFF_A]
    mov edx, dword ptr [r12 + NODE_OFF_EXTRA]

    cmp edx, TOK_PLUS;    je .Lfb_add
    cmp edx, TOK_MINUS;   je .Lfb_sub
    cmp edx, TOK_STAR;    je .Lfb_mul
    cmp edx, TOK_SLASH;   je .Lfb_div
    cmp edx, TOK_PERCENT; je .Lfb_mod
    cmp edx, TOK_AMP;     je .Lfb_and
    cmp edx, TOK_PIPE;    je .Lfb_or
    cmp edx, TOK_CARET;   je .Lfb_xor
    cmp edx, TOK_EQ;      je .Lfb_eq
    cmp edx, TOK_NEQ;     je .Lfb_neq
    cmp edx, TOK_LT;      je .Lfb_lt
    cmp edx, TOK_LE;      je .Lfb_le
    cmp edx, TOK_GT;      je .Lfb_gt
    cmp edx, TOK_GE;      je .Lfb_ge
    # A signed 64-bit shift has no overflow trap. Invalid counts must
    # reach the runtime check instead of being masked by the host CPU.
    cmp edx, TOK_SHL;     je .Lfb_shift_chk
    cmp edx, TOK_SHR;     jne .Lofp_ret
.Lfb_shift_chk:
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I64; jne .Lofp_ret
    cmp rcx, 63; ja .Lofp_ret
    # Smaller targets also use TY_I64 for native word expressions.
    # Only fold shifts on backends with a 64-bit word.
    mov r8d, dword ptr [rip + g_target]
    cmp r8d, TARGET_X86_64;      je .Lfb_shift
    cmp r8d, TARGET_KERNEL;      je .Lfb_shift
    cmp r8d, TARGET_OBJ;         je .Lfb_shift
    cmp r8d, TARGET_MACOS_X64;   je .Lfb_shift
    cmp r8d, TARGET_FREEBSD_X64; je .Lfb_shift
    cmp r8d, TARGET_WINDOWS_X64; je .Lfb_shift
    cmp r8d, TARGET_UEFI;        je .Lfb_shift
    cmp r8d, TARGET_LINUX_ARM64; je .Lfb_shift
    cmp r8d, TARGET_FREEBSD_ARM64; je .Lfb_shift
    cmp r8d, TARGET_MACOS_ARM64; je .Lfb_shift
    cmp r8d, TARGET_WINDOWS_ARM64; je .Lfb_shift
    cmp r8d, TARGET_UEFI_ARM64;  je .Lfb_shift
    cmp r8d, TARGET_RISCV64;     jne .Lofp_ret
.Lfb_shift:
    cmp edx, TOK_SHL; je .Lfb_shl
    sar rax, cl
    jmp .Lfb_store
.Lfb_shl:
    shl rax, cl
    jmp .Lfb_store
.Lfb_add: add rax, rcx; jo .Lofp_ret; jmp .Lfb_store
.Lfb_sub: sub rax, rcx; jo .Lofp_ret; jmp .Lfb_store
.Lfb_mul: imul rax, rcx; jo .Lofp_ret; jmp .Lfb_store
.Lfb_div:
    test rcx, rcx; jz .Lofp_ret
    cmp rcx, -1; je .Lofp_ret
    cqo; idiv rcx; jmp .Lfb_store
.Lfb_mod:
    test rcx, rcx; jz .Lofp_ret
    cmp rcx, -1; je .Lofp_ret
    cqo; idiv rcx; mov rax, rdx; jmp .Lfb_store
.Lfb_and: and rax, rcx; jmp .Lfb_store
.Lfb_or:  or rax, rcx;  jmp .Lfb_store
.Lfb_xor: xor rax, rcx; jmp .Lfb_store
.Lfb_eq:  cmp rax, rcx; sete al;  jmp .Lfb_bool
.Lfb_neq: cmp rax, rcx; setne al; jmp .Lfb_bool
.Lfb_lt:  cmp rax, rcx; setl al;  jmp .Lfb_bool
.Lfb_le:  cmp rax, rcx; setle al; jmp .Lfb_bool
.Lfb_gt:  cmp rax, rcx; setg al;  jmp .Lfb_bool
.Lfb_ge:  cmp rax, rcx; setge al
.Lfb_bool:
    movzx eax, al
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_BOOL
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], rax
    jmp .Lofp_ret
.Lfb_store:
    mov rbx, rax
    mov rdi, rax
    mov esi, dword ptr [r12 + NODE_OFF_TYPE]
    xor edx, edx
    call ty_fits
    test eax, eax
    jz .Lofp_ret
    mov dword ptr [r12 + NODE_OFF_KIND], NODE_INT
    mov dword ptr [r12 + NODE_OFF_FLAGS], 0
    mov qword ptr [r12 + NODE_OFF_A], rbx

.Lofp_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_collect_call_args(rdi=node_idx) - Collects call-site constant arguments
opt_collect_call_args:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Loca_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Loca_list_a
    cmp eax, NODE_LET;       je .Loca_a
    cmp eax, NODE_ASSIGN;    je .Loca_a
    cmp eax, NODE_RETURN;    je .Loca_a
    cmp eax, NODE_EXPR_STMT; je .Loca_a
    cmp eax, NODE_UNARY;     je .Loca_a
    cmp eax, NODE_CAST;      je .Loca_a
    cmp eax, NODE_BINARY;    je .Loca_ab
    cmp eax, NODE_WHILE;     je .Loca_ab
    cmp eax, NODE_IF;        je .Loca_abc
    cmp eax, NODE_FOR_RANGE; je .Loca_abc
    cmp eax, NODE_INDEX;     je .Loca_a
    cmp eax, NODE_INDEX_ASSIGN; je .Loca_ab
    cmp eax, NODE_FIELD;     je .Loca_a
    cmp eax, NODE_FIELD_INIT; je .Loca_a
    cmp eax, NODE_OPT_WRAP;  je .Loca_a
    cmp eax, NODE_RES_OK;    je .Loca_a
    cmp eax, NODE_RES_ERR;   je .Loca_a
    cmp eax, NODE_TRY_OP;    je .Loca_a
    cmp eax, NODE_COALESCE;  je .Loca_ab
    cmp eax, NODE_TRY;       je .Loca_ab
    cmp eax, NODE_METHOD;    je .Loca_method
    cmp eax, NODE_CALL_IND;  je .Loca_method
    cmp eax, NODE_CLOSURE;   je .Loca_closure
    cmp eax, NODE_FIELD_ASSIGN; je .Loca_ab
    cmp eax, NODE_ARRAY_LIT; je .Loca_list_a
    cmp eax, NODE_STRUCT_LIT; je .Loca_list_a
    cmp eax, NODE_FOR_EACH;  je .Loca_abc
    cmp eax, NODE_FOR;       je .Loca_abcd
    cmp eax, NODE_SWITCH;    je .Loca_switch
    cmp eax, NODE_MATCH;     je .Loca_switch
    cmp eax, NODE_AWAIT;     je .Loca_a
    cmp eax, NODE_SLICE_EXPR; je .Loca_abc
    cmp eax, NODE_CASE;      je .Loca_case
    cmp eax, NODE_ENUM_VAL;  je .Loca_list_a
    cmp eax, NODE_CALL;      je .Loca_call
    jmp .Loca_ret

.Loca_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Loca_la_loop:
    cmp rbx, -1; je .Loca_ret
    mov rdi, rbx; call opt_collect_call_args
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Loca_la_loop

.Loca_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args; jmp .Loca_ret
.Loca_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_collect_call_args; jmp .Loca_ret
.Loca_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_collect_call_args; jmp .Loca_ret
.Loca_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_collect_call_args
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_collect_call_args; jmp .Loca_ret

.Loca_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_collect_call_args
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_collect_call_args; jmp .Loca_ret
.Loca_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_collect_call_args
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Loca_ret
    mov rdi, rbx; call opt_collect_call_args
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Loca_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_collect_call_args; jmp .Loca_ret

.Loca_closure:
    # Closure target is invoked indirectly; prevent interprocedural const-arg specialization
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    cmp r13d, dword ptr [rip + opt_fn_limit]
    jae .Loca_ret
    shl r13, 3
    mov r8, qword ptr [rip + opt_pstate]
    mov rax, 0x0202020202020202
    mov qword ptr [r8 + r13], rax
    jmp .Loca_ret

.Loca_call:
    # First recurse into arguments
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Loca_cr:
    cmp rbx, -1; je .Loca_crec
    mov rdi, rbx; call opt_collect_call_args
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Loca_cr

.Loca_crec:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    cmp r13d, BUILTIN_SYNC_SPAWN; je .Loca_fn_ref
    cmp r13d, BUILTIN_FN_PTR;     je .Loca_fn_ref
    cmp r13d, dword ptr [rip + opt_fn_limit]
    jae .Loca_ret           # builtin or out of range
    jmp .Loca_crec_args
.Loca_fn_ref:
    # sync.spawn / fnPtr passes function address indirectly -> mark all params varying (issue #519)
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, dword ptr [rip + opt_fn_limit]
    jae .Loca_ret
    shl r13, 3
    mov r8, qword ptr [rip + opt_pstate]
    mov rax, 0x0202020202020202
    mov qword ptr [r8 + r13], rax
    jmp .Loca_ret
.Loca_crec_args:

    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d          # param idx
.Loca_arg_loop:
    cmp rbx, -1; je .Loca_ret
    cmp r14d, 8; jae .Loca_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]

    mov rcx, r13
    shl rcx, 3
    add rcx, r14            # slot = fn_idx*8 + param_idx
    mov r8, qword ptr [rip + opt_pstate]
    mov r9, qword ptr [rip + opt_pval]

    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Loca_mark_var
    mov rdx, qword ptr [rax + NODE_OFF_A]
    movzx esi, byte ptr [r8 + rcx]
    test esi, esi
    jnz .Loca_chk_same
    mov byte ptr [r8 + rcx], 1
    mov qword ptr [r9 + rcx * 8], rdx
    jmp .Loca_arg_next
.Loca_chk_same:
    cmp esi, 1
    jne .Loca_arg_next
    cmp qword ptr [r9 + rcx * 8], rdx
    je .Loca_arg_next
.Loca_mark_var:
    mov byte ptr [r8 + rcx], 2
.Loca_arg_next:
    inc r14d
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Loca_arg_loop

.Loca_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_analyze_fn(rdi=node_idx) - Detects Leaf Functions & Tail-Recursion
opt_analyze_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Loaf_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_CALL;      je .Loaf_call
    cmp eax, NODE_RETURN;    je .Loaf_return
    cmp eax, NODE_BLOCK;     je .Loaf_block
    cmp eax, NODE_LET;       je .Loaf_binding
    cmp eax, NODE_ASSIGN;    je .Loaf_binding
    cmp eax, NODE_EXPR_STMT; je .Loaf_a
    cmp eax, NODE_UNARY;     je .Loaf_a
    cmp eax, NODE_CAST;      je .Loaf_a
    cmp eax, NODE_BINARY;    je .Loaf_bin
    cmp eax, NODE_WHILE;     je .Loaf_ab
    cmp eax, NODE_IF;        je .Loaf_abc
    cmp eax, NODE_FOR_RANGE; je .Loaf_abc
    cmp eax, NODE_INDEX;     je .Loaf_idx
    cmp eax, NODE_LEN;       je .Loaf_len
    cmp eax, NODE_INDEX_ASSIGN; je .Loaf_ab
    cmp eax, NODE_FIELD;     je .Loaf_a
    cmp eax, NODE_FIELD_INIT; je .Loaf_a
    cmp eax, NODE_OPT_WRAP;  je .Loaf_a
    cmp eax, NODE_RES_OK;    je .Loaf_a
    cmp eax, NODE_RES_ERR;   je .Loaf_a
    cmp eax, NODE_TRY_OP;    je .Loaf_a
    cmp eax, NODE_COALESCE;  je .Loaf_ab
    cmp eax, NODE_TRY;       je .Loaf_ab
    cmp eax, NODE_METHOD;    je .Loaf_method
    cmp eax, NODE_CALL_IND;  je .Loaf_method
    cmp eax, NODE_CLOSURE;   je .Loaf_closure
    cmp eax, NODE_FIELD_ASSIGN; je .Loaf_ab
    cmp eax, NODE_ARRAY_LIT; je .Loaf_list_a
    cmp eax, NODE_STRUCT_LIT; je .Loaf_list_a
    cmp eax, NODE_FOR_EACH;  je .Loaf_abc
    cmp eax, NODE_FOR;       je .Loaf_abcd
    cmp eax, NODE_SWITCH;    je .Loaf_switch
    cmp eax, NODE_MATCH;     je .Loaf_switch
    cmp eax, NODE_AWAIT;     je .Loaf_await
    cmp eax, NODE_SLICE_EXPR; je .Loaf_abc
    cmp eax, NODE_CASE;      je .Loaf_case
    cmp eax, NODE_ENUM_VAL;  je .Loaf_list_a
    jmp .Loaf_ret

.Loaf_await:
    # A deferred await calls the join helper even if its operand is a local.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Loaf_a
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_a

.Loaf_block:
    # The recursive call must complete before this scope's cleanup runs.
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jz .Loaf_list_a
    mov qword ptr [rip + opt_tre_bad], 1
    jmp .Loaf_list_a

.Loaf_binding:
    # Assignment through a mutable parameter can call free/clone without
    # introducing an owned local. Still visit the RHS for explicit calls.
    movzx eax, byte ptr [r12 + NODE_OFF_TYPE]
    sub eax, TY_SB
    cmp eax, TY_SLICE_BASE - TY_SB
    jae .Loaf_a
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_a

.Loaf_call:
    # The x86-64 register allocator treats inline memory accesses as leaf
    # operations. Walk their arguments anyway, as they may contain calls.
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    sub eax, BUILTIN_MEM_READ
    cmp eax, BUILTIN_MEM_WRITE32 - BUILTIN_MEM_READ
    jbe .Loaf_list_a
    inc qword ptr [rip + opt_call_cnt]
.Loaf_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Loaf_la_loop:
    cmp rbx, -1; je .Loaf_ret
    mov rdi, rbx; call opt_analyze_fn
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Loaf_la_loop

.Loaf_method:
    inc qword ptr [rip + opt_call_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    jmp .Loaf_la_loop

.Loaf_closure:
    cmp dword ptr [r12 + NODE_OFF_AUX], 0
    je .Loaf_ret
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_ret

.Loaf_bin:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Loaf_ab
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_ab

.Loaf_idx:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Loaf_a
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_a

.Loaf_len:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Loaf_ret
    inc qword ptr [rip + opt_call_cnt]
    jmp .Loaf_ret

.Loaf_return:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1
    jne .Loaf_ret_val
    mov qword ptr [rip + opt_tre_bad], 1
    jmp .Loaf_ret
.Loaf_ret_val:
    mov rdi, r13
    call opt_analyze_fn

    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]

    cmp qword ptr [rip + opt_tre_bad], 0
    jne .Loaf_ret
    # Case 1: Direct tail call `return self(...)`
    cmp ecx, NODE_CALL
    jne .Loaf_ret_chk_add
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + opt_cur_fn]
    jne .Loaf_ret
    inc qword ptr [rip + opt_tre_dir_cnt]
    or dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jmp .Loaf_ret

    # Case 2: Additive tail recursion `return lhs + self(...)` (or `self(...) + rhs`)
.Loaf_ret_chk_add:
    cmp ecx, NODE_BINARY
    jne .Loaf_ret
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne .Loaf_ret
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64
    jne .Loaf_ret
    mov rdx, qword ptr [rip + opt_cur_fn]
    shl rdx, FN_SHIFT
    add rdx, qword ptr [rip + g_fns]
    test dword ptr [rdx + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
    jnz .Loaf_ret
    cmp dword ptr [rdx + FN_OFF_NPARAMS], 1
    jb .Loaf_ret
    cmp dword ptr [rdx + FN_OFF_NPARAMS], 4
    ja .Loaf_ret
    cmp dword ptr [rdx + FN_OFF_RET_TYPE], TY_I64
    jne .Loaf_ret

    # Check if RHS is self-call
    mov rbx, qword ptr [rax + NODE_OFF_B]
    cmp rbx, -1; je .Loaf_ret
    mov r14, rbx; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL
    jne .Loaf_ret_chk_lhs
    mov edx, dword ptr [r14 + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + opt_cur_fn]
    je .Loaf_mark_add

.Loaf_ret_chk_lhs:
    # Check if LHS is self-call; only swap when RHS is a pure int literal or plain ident
    mov rbx, qword ptr [rax + NODE_OFF_A]
    cmp rbx, -1; je .Loaf_ret
    mov r14, rbx; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_CALL
    jne .Loaf_ret
    mov edx, dword ptr [r14 + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + opt_cur_fn]
    jne .Loaf_ret
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Loaf_ret
    mov rdx, rcx; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rdx + NODE_OFF_KIND]
    cmp esi, NODE_INT; je 1f
    cmp esi, NODE_IDENT; jne .Loaf_ret
1:  mov qword ptr [rax + NODE_OFF_A], rcx
    mov qword ptr [rax + NODE_OFF_B], rbx

.Loaf_mark_add:
    inc qword ptr [rip + opt_tre_add_cnt]
    or dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jmp .Loaf_ret

.Loaf_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn; jmp .Loaf_ret
.Loaf_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_analyze_fn; jmp .Loaf_ret
.Loaf_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_analyze_fn; jmp .Loaf_ret
.Loaf_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_analyze_fn
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_analyze_fn
    jmp .Loaf_ret

.Loaf_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_analyze_fn
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_analyze_fn
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_analyze_fn
    jmp .Loaf_ret

.Loaf_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_analyze_fn

.Loaf_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# Phase 4: Provably Safe Auto-Parallel `for .. of` Reduction Detection
# Respects `--single-core` and `@single_core` (`g_single_core != 0`) and
# only activates for hosted multi-core x86_64 targets.
opt_analyze_parallel_loops:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov qword ptr [rip + g_par_loop_cnt], 0

    # Opt-out check: disabled when --no-kernels, --single-core / @single_core or non-x86_64 target
    cmp qword ptr [rip + g_no_kernels], 0
    jne .Lopl_exit
    cmp qword ptr [rip + g_single_core], 0
    jne .Lopl_ret
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lopl_ret

    # Pass 4a: Initialize all user functions pure = 1, then iterate to convergence to
    # mark impure any function using unsafe/print/mem_read/mem_write or calling impure fns
    xor r12d, r12d
.Lopl_init:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lopl_pure_iter
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov byte ptr [rax + FN_OFF_IS_PURE], 1
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_UNSAFE | FLAG_FN_HAS_ARR
    jz .Lopl_inext
    mov byte ptr [rax + FN_OFF_IS_PURE], 0
.Lopl_inext:
    inc r12
    jmp .Lopl_init

.Lopl_pure_iter:
.Lopl_p_outer:
    xor r14d, r14d          # every change clears a previously set purity bit
    xor r12d, r12d
.Lopl_p_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lopl_p_outer_next
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    cmp byte ptr [r13 + FN_OFF_IS_PURE], 0
    je .Lopl_p_next
    mov qword ptr [rip + opt_fn_pure_ok], 1
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_check_fn_pure
    cmp qword ptr [rip + opt_fn_pure_ok], 0
    jne .Lopl_p_next
    mov byte ptr [r13 + FN_OFF_IS_PURE], 0
    mov r14d, 1
.Lopl_p_next:
    inc r12
    jmp .Lopl_p_loop
.Lopl_p_outer_next:
    test r14d, r14d
    jnz .Lopl_p_outer

    # Mark functions that run repeatedly (called from a loop, from recursion, or from
    # another repeatedly-run function). Parallel regions inside them would re-spawn
    # threads on every call or nest inside other regions, so they stay sequential.
    call opt_compute_loop_ctx

    # Pass 4b: Inspect top-level statements of each function
    xor r12d, r12d
.Lopl_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lopl_ret
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    # Skip tail-recursive functions (r15 is reserved) and repeatedly-run functions
    cmp byte ptr [r13 + FN_OFF_TRE_KIND], 0
    jne .Lopl_fn_next
    cmp byte ptr [r13 + FN_OFF_LOOP_CTX], 0
    jne .Lopl_fn_next
    cmp byte ptr [r13 + FN_OFF_SELF_REC], 0
    jne .Lopl_fn_next
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR
    jnz .Lopl_fn_next

    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body NODE_BLOCK
    cmp rax, -1; je .Lopl_fn_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # first stmt in fn body

.Lopl_stmt_loop:
    cmp rbx, -1; je .Lopl_fn_next
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FOR_RANGE
    jne .Lopl_stmt_next

    # Candidate outer NODE_FOR_RANGE Verify safety & single additive accumulator
    push rax
    mov rdi, rbx
    call opt_try_mark_par_loop
    pop rax
    # A parallel loop calls the runtime, which clobbers caller-saved registers.
    # Force the callee-saved register pool so loop state survives and is
    # captured in the register snapshot passed to worker threads.
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz .Lopl_stmt_next
    mov byte ptr [r13 + FN_OFF_IS_LEAF], 0

.Lopl_stmt_next:
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lopl_stmt_loop

.Lopl_fn_next:
    inc r12
    jmp .Lopl_fn_loop

.Lopl_ret:
    # Pass 4c: Detect pure 1-arg binary recursive functions (`return f(e1) + f(e2)`)
    # for default multi-core fork-join (FN_OFF_TRE_KIND = 3).
    cmp qword ptr [rip + g_single_core], 0
    jne .Lopl_exit
    cmp qword ptr [rip + g_target], TARGET_X86_64
    jne .Lopl_exit

    xor r12d, r12d
.Lopl_br_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lopl_par_extra
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    cmp byte ptr [r13 + FN_OFF_TRE_KIND], 2
    jne .Lopl_br_next
    cmp byte ptr [r13 + FN_OFF_LOOP_CTX], 0
    jne .Lopl_br_next
    cmp byte ptr [r13 + FN_OFF_IS_PURE], 1
    jne .Lopl_br_next
    cmp dword ptr [r13 + FN_OFF_NPARAMS], 1
    jne .Lopl_br_next

    # Body must have exact 2 stmts:
    #   stmt1 = NODE_IF (no else, param0 <=|<|== imm8, single return param0|imm)
    #   stmt2 = NODE_RETURN (FLAG_TRE_RET, NODE_BINARY('+', self(e1), self(e2)))
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body NODE_BLOCK
    cmp rax, -1; je .Lopl_br_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # stmt1
    cmp rbx, -1; je .Lopl_br_next
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_IF
    jne .Lopl_br_next
    cmp qword ptr [rbx + NODE_OFF_C], -1    # no else
    jne .Lopl_br_next

    # Check stmt1 condition: param0 (<=|<|==) imm8
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lopl_br_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    jne .Lopl_br_next
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_LE; je .Lbr_op_ok
    cmp ecx, TOK_LT; je .Lbr_op_ok
    cmp ecx, TOK_EQ; jne .Lopl_br_next
.Lbr_op_ok:
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lopl_br_next
    cmp dword ptr [rcx + NODE_OFF_SYM], 0
    jne .Lopl_br_next
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Lopl_br_next
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    movsx rax, dl; cmp rax, rdx; jne .Lopl_br_next

    # Check stmt1 then-block: single return (param0 | imm)
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, -1; je .Lopl_br_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN
    jne .Lopl_br_next
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1
    jne .Lopl_br_next
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; je .Lbr_chk_s2
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lopl_br_next
    cmp dword ptr [rcx + NODE_OFF_SYM], 0; jne .Lopl_br_next

.Lbr_chk_s2:
    movsxd r14, dword ptr [rbx + NODE_OFF_NEXT] # stmt2
    cmp r14, -1; je .Lopl_br_next
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_RETURN
    jne .Lopl_br_next
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1
    jne .Lopl_br_next
    test dword ptr [r14 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Lopl_br_next
    mov rax, qword ptr [r14 + NODE_OFF_A]   # NODE_BINARY '+'
    cmp rax, -1; je .Lopl_br_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # Check both LHS and RHS are self-calls to r12
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne .Lopl_br_next
    cmp dword ptr [rcx + NODE_OFF_SYM], r12d
    jne .Lopl_br_next
    mov rcx, qword ptr [rax + NODE_OFF_B]
    cmp rcx, -1; je .Lopl_br_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CALL
    jne .Lopl_br_next
    cmp dword ptr [rcx + NODE_OFF_SYM], r12d
    jne .Lopl_br_next

    mov byte ptr [r13 + FN_OFF_TRE_KIND], 3

.Lopl_br_next:
    inc r12
    jmp .Lopl_br_loop

.Lopl_par_extra:
    call opt_mark_par_slice_dc
    call opt_mark_par_accept

.Lopl_exit:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_check_fn_pure(rdi=node_idx) - clears opt_fn_pure_ok if any impure op found
opt_check_fn_pure:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    cmp rdi, -1; je .Lcfp_ret
    cmp qword ptr [rip + opt_fn_pure_ok], 0; je .Lcfp_ret

    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lcfp_block
    cmp eax, NODE_CALL;      je .Lcfp_call
    cmp eax, NODE_LET;       je .Lcfp_a
    cmp eax, NODE_ASSIGN;    je .Lcfp_a
    cmp eax, NODE_RETURN;    je .Lcfp_a
    cmp eax, NODE_EXPR_STMT; je .Lcfp_a
    cmp eax, NODE_UNARY;     je .Lcfp_a
    cmp eax, NODE_CAST;      je .Lcfp_a
    cmp eax, NODE_BINARY;    je .Lcfp_ab
    cmp eax, NODE_WHILE;     je .Lcfp_ab
    cmp eax, NODE_IF;        je .Lcfp_abc
    cmp eax, NODE_FOR_RANGE; je .Lcfp_abc
    cmp eax, NODE_INDEX;     je .Lcfp_a
    cmp eax, NODE_INDEX_ASSIGN; je .Lcfp_ab
    cmp eax, NODE_FIELD;     je .Lcfp_a
    cmp eax, NODE_FIELD_INIT; je .Lcfp_a
    cmp eax, NODE_OPT_WRAP;  je .Lcfp_a
    cmp eax, NODE_RES_OK;    je .Lcfp_a
    cmp eax, NODE_RES_ERR;   je .Lcfp_a
    cmp eax, NODE_TRY_OP;    je .Lcfp_impure
    cmp eax, NODE_METHOD;    je .Lcfp_impure
    cmp eax, NODE_CALL_IND;  je .Lcfp_impure
    cmp eax, NODE_CLOSURE;   je .Lcfp_impure
    cmp eax, NODE_CAP_LOAD;  je .Lcfp_impure
    cmp eax, NODE_COALESCE;  je .Lcfp_ab
    cmp eax, NODE_TRY;       je .Lcfp_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lcfp_impure
    cmp eax, NODE_ARRAY_LIT; je .Lcfp_list_a
    cmp eax, NODE_STRUCT_LIT; je .Lcfp_list_a
    cmp eax, NODE_FOR_EACH;  je .Lcfp_abc
    cmp eax, NODE_FOR;       je .Lcfp_abcd
    cmp eax, NODE_SWITCH;    je .Lcfp_switch
    cmp eax, NODE_MATCH;     je .Lcfp_switch
    cmp eax, NODE_AWAIT;     je .Lcfp_impure
    cmp eax, NODE_SLICE_EXPR; je .Lcfp_impure
    cmp eax, NODE_CASE;      je .Lcfp_case
    cmp eax, NODE_ENUM_VAL;  je .Lcfp_list_a
    jmp .Lcfp_ret

.Lcfp_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE | FLAG_DEFER_SCOPE
    jz .Lcfp_list_a
    mov qword ptr [rip + opt_fn_pure_ok], 0
    jmp .Lcfp_ret

.Lcfp_call:
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]
    jae .Lcfp_impure        # print, println, mem_read, mem_write are all impure
    mov rax, rcx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp byte ptr [rax + FN_OFF_IS_PURE], 0
    je .Lcfp_impure
    jmp .Lcfp_list_a
.Lcfp_impure:
    mov qword ptr [rip + opt_fn_pure_ok], 0
    jmp .Lcfp_ret

.Lcfp_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lcfp_la_loop:
    cmp rbx, -1; je .Lcfp_ret
    mov rdi, rbx; call opt_check_fn_pure
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcfp_la_loop

.Lcfp_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_fn_pure; jmp .Lcfp_ret
.Lcfp_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_fn_pure; jmp .Lcfp_ret
.Lcfp_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_fn_pure; jmp .Lcfp_ret
.Lcfp_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_fn_pure
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_check_fn_pure
    jmp .Lcfp_ret

.Lcfp_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_fn_pure
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_check_fn_pure
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_fn_pure
    jmp .Lcfp_ret

.Lcfp_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_fn_pure

.Lcfp_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_try_mark_par_loop(rdi=for_range_node_idx)
# opt_compute_loop_ctx() - sets FN_OFF_SELF_REC and FN_OFF_LOOP_CTX for all functions
opt_compute_loop_ctx:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    xor r12d, r12d
.Lclc_clr:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lclc_start
    mov rax, r12; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov byte ptr [rax + FN_OFF_LOOP_CTX], 0
    mov byte ptr [rax + FN_OFF_SELF_REC], 0
    inc r12
    jmp .Lclc_clr

.Lclc_start:
    mov r14d, 64                # fixed-point iteration cap
.Lclc_iter:
    mov qword ptr [rip + opt_ctx_changed], 0
    xor r12d, r12d
.Lclc_fn:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lclc_iter_done
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    mov qword ptr [rip + opt_ctx_fn], r12
    mov qword ptr [rip + opt_ctx_fnptr], r13
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    xor esi, esi
    call opt_ctx_walk
    inc r12
    jmp .Lclc_fn
.Lclc_iter_done:
    cmp qword ptr [rip + opt_ctx_changed], 0
    je .Lclc_ret
    dec r14d
    jnz .Lclc_iter
.Lclc_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_ctx_walk(rdi=node_idx, rsi=loop_depth)
opt_ctx_walk:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1
    je .Lcw_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov r13, rsi
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lcw_list
    cmp eax, NODE_LET;       je .Lcw_a
    cmp eax, NODE_ASSIGN;    je .Lcw_a
    cmp eax, NODE_RETURN;    je .Lcw_a
    cmp eax, NODE_EXPR_STMT; je .Lcw_a
    cmp eax, NODE_UNARY;     je .Lcw_a
    cmp eax, NODE_CAST;      je .Lcw_a
    cmp eax, NODE_BINARY;    je .Lcw_ab
    cmp eax, NODE_IF;        je .Lcw_abc
    cmp eax, NODE_WHILE;     je .Lcw_while
    cmp eax, NODE_FOR;       je .Lcw_for
    cmp eax, NODE_FOR_RANGE; je .Lcw_range
    cmp eax, NODE_INDEX;     je .Lcw_a
    cmp eax, NODE_INDEX_ASSIGN; je .Lcw_ab
    cmp eax, NODE_FIELD;     je .Lcw_a
    cmp eax, NODE_FIELD_INIT; je .Lcw_a
    cmp eax, NODE_OPT_WRAP;  je .Lcw_a
    cmp eax, NODE_RES_OK;    je .Lcw_a
    cmp eax, NODE_RES_ERR;   je .Lcw_a
    cmp eax, NODE_TRY_OP;    je .Lcw_a
    cmp eax, NODE_COALESCE;  je .Lcw_ab
    cmp eax, NODE_TRY;       je .Lcw_ab
    cmp eax, NODE_METHOD;    je .Lcw_method
    cmp eax, NODE_CALL_IND;  je .Lcw_method
    cmp eax, NODE_FIELD_ASSIGN; je .Lcw_ab
    cmp eax, NODE_ARRAY_LIT; je .Lcw_list
    cmp eax, NODE_STRUCT_LIT; je .Lcw_list
    cmp eax, NODE_FOR_EACH;  je .Lcw_range
    cmp eax, NODE_SWITCH;    je .Lcw_switch
    cmp eax, NODE_MATCH;     je .Lcw_switch
    cmp eax, NODE_AWAIT;     je .Lcw_a
    cmp eax, NODE_SLICE_EXPR; je .Lcw_abc
    cmp eax, NODE_CASE;      je .Lcw_case
    cmp eax, NODE_ENUM_VAL;  je .Lcw_list
    cmp eax, NODE_CALL;      je .Lcw_call
    jmp .Lcw_ret

.Lcw_list:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lcw_list_loop:
    cmp rbx, -1; je .Lcw_ret
    mov rdi, rbx; mov rsi, r13; call opt_ctx_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcw_list_loop

.Lcw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_while:
    lea r14, [r13 + 1]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r14; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r14; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_for:
    lea r14, [r13 + 1]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r14; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r14; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov rsi, r14; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_range:
    lea r14, [r13 + 1]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call opt_ctx_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r14; call opt_ctx_walk
    jmp .Lcw_ret

.Lcw_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; mov rsi, r13; call opt_ctx_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call opt_ctx_walk
    jmp .Lcw_ret
.Lcw_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call opt_ctx_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lcw_ret
    mov rdi, rbx; mov rsi, r13; call opt_ctx_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Lcw_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call opt_ctx_walk
    jmp .Lcw_ret

.Lcw_call:
    # Walk arguments first
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lcw_arg_loop:
    cmp rbx, -1; je .Lcw_mark
    mov rdi, rbx; mov rsi, r13; call opt_ctx_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcw_arg_loop
.Lcw_mark:
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]
    jae .Lcw_ret                # builtin
    mov r14, qword ptr [rip + opt_ctx_fnptr]
    cmp rcx, qword ptr [rip + opt_ctx_fn]
    jne .Lcw_other
    cmp byte ptr [r14 + FN_OFF_SELF_REC], 0
    jne .Lcw_ret
    mov byte ptr [r14 + FN_OFF_SELF_REC], 1
    mov qword ptr [rip + opt_ctx_changed], 1
    jmp .Lcw_ret
.Lcw_other:
    test r13, r13
    jnz .Lcw_set
    cmp byte ptr [r14 + FN_OFF_LOOP_CTX], 0
    jne .Lcw_set
    cmp byte ptr [r14 + FN_OFF_SELF_REC], 0
    je .Lcw_ret
.Lcw_set:
    shl rcx, FN_SHIFT
    add rcx, qword ptr [rip + g_fns]
    cmp byte ptr [rcx + FN_OFF_LOOP_CTX], 0
    jne .Lcw_ret
    mov byte ptr [rcx + FN_OFF_LOOP_CTX], 1
    mov qword ptr [rip + opt_ctx_changed], 1

.Lcw_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_try_mark_par_loop(rdi=for_range_node_idx)
opt_try_mark_par_loop:
    push rbp
    mov rbp, rsp
    push rbx
    push r12

    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov qword ptr [rip + opt_par_ok], 1
    mov qword ptr [rip + opt_par_work], 0
    mov qword ptr [rip + opt_par_acc_id], -1
    mov qword ptr [rip + opt_par_mod_c], 0
    mov qword ptr [rip + opt_par_inner], 0

    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, 4
    ja .Ltmp_ret            # outer vars + iv must fit in callee-saved regs (0..4)
    mov qword ptr [rip + opt_par_iv_id], rax

    # Pass 1: discover single acc_id & check purity
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call opt_check_par_body

    cmp qword ptr [rip + opt_par_ok], 0; je .Ltmp_ret
    cmp qword ptr [rip + opt_par_work], 0; je .Ltmp_ret
    mov rax, qword ptr [rip + opt_par_acc_id]
    cmp rax, -1; je .Ltmp_ret

    # Pass 2: with acc_id known, re-verify NO earlier expr read acc_id
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call opt_check_par_body
    cmp qword ptr [rip + opt_par_ok], 0; je .Ltmp_ret
    mov rax, qword ptr [rip + opt_par_acc_id]

    # Verify acc_id is never read anywhere except in its own reduction LHS
    # (already enforced by opt_check_par_expr during body walk)
    # Two nonnegative residues must fit when combined by the pool.
    cmp qword ptr [rip + opt_par_mod_c], 0
    je .Ltmp_mark
    mov rcx, 0x4000000000000000
    cmp qword ptr [rip + opt_par_mod_c], rcx
    ja .Ltmp_ret
    cmp qword ptr [rip + g_par_loop_cnt], 256
    jae .Ltmp_ret
.Ltmp_mark:
    # Mark NODE_FOR_RANGE as parallel
    or dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    mov dword ptr [r12 + NODE_OFF_AUX], eax # store acc_var_id in NODE_OFF_AUX

    mov rcx, qword ptr [rip + opt_par_mod_c]
    test rcx, rcx
    jz .Ltmp_ret
    # Store mod_const in g_par_mod_vals[slot] and pack slot in high 16 bits of NODE_OFF_EXTRA
    mov rbx, qword ptr [rip + g_par_loop_cnt]
    cmp rbx, 256; jae .Ltmp_ret
    inc qword ptr [rip + g_par_loop_cnt]
    lea rdx, [rip + g_par_mod_vals]
    mov qword ptr [rdx + rbx * 8], rcx
    or dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_MOD
    shl ebx, 16
    or dword ptr [r12 + NODE_OFF_EXTRA], ebx

.Ltmp_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_check_par_body(rdi=node_idx) - verifies loop body statements
opt_check_par_body:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    cmp rdi, -1; je .Lcpb_ret
    cmp qword ptr [rip + opt_par_ok], 0; je .Lcpb_ret

    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;     je .Lcpb_block
    cmp eax, NODE_LET;       je .Lcpb_let
    cmp eax, NODE_ASSIGN;    je .Lcpb_assign
    cmp eax, NODE_IF;        je .Lcpb_if
    cmp eax, NODE_WHILE;     je .Lcpb_while
    cmp eax, NODE_FOR;       je .Lcpb_for
    cmp eax, NODE_FOR_RANGE; je .Lcpb_for_range
    cmp eax, NODE_INDEX_ASSIGN; je .Lcpb_bad
    cmp eax, NODE_FIELD_ASSIGN; je .Lcpb_bad
    cmp eax, NODE_FOR_EACH;  je .Lcpb_bad
    cmp eax, NODE_SWITCH;    je .Lcpb_bad
    cmp eax, NODE_TRY;       je .Lcpb_bad
    cmp eax, NODE_EXPR_STMT; je .Lcpb_expr_stmt
    cmp eax, NODE_RETURN;    je .Lcpb_bad
    cmp eax, NODE_BREAK;     je .Lcpb_chk_inner
    cmp eax, NODE_CONTINUE;  je .Lcpb_ret
    jmp .Lcpb_ret

.Lcpb_chk_inner:
    cmp qword ptr [rip + opt_par_inner], 0
    je .Lcpb_bad            # outer `break` breaks parallel independence
    jmp .Lcpb_ret

.Lcpb_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE | FLAG_DEFER_SCOPE
    jnz .Lcpb_bad
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lcpb_bloop:
    cmp rbx, -1; je .Lcpb_ret
    mov rdi, rbx; call opt_check_par_body
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcpb_bloop

.Lcpb_let:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_check_par_expr
    jmp .Lcpb_ret

.Lcpb_expr_stmt:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_check_par_expr
    jmp .Lcpb_ret

.Lcpb_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_par_body
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_par_body
    jmp .Lcpb_ret

.Lcpb_while:
    mov qword ptr [rip + opt_par_work], 1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_expr
    inc qword ptr [rip + opt_par_inner]
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_par_body
    dec qword ptr [rip + opt_par_inner]
    jmp .Lcpb_ret

.Lcpb_for:
    mov qword ptr [rip + opt_par_work], 1
    inc qword ptr [rip + opt_par_inner]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_body
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_par_expr
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_par_body
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_check_par_body
    dec qword ptr [rip + opt_par_inner]
    jmp .Lcpb_ret

.Lcpb_for_range:
    mov qword ptr [rip + opt_par_work], 1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_par_expr
    inc qword ptr [rip + opt_par_inner]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_par_body
    dec qword ptr [rip + opt_par_inner]
    jmp .Lcpb_ret

.Lcpb_assign:
    # Check if mutating a private inner var (var_id > iv_id) or the single outer acc.
    # Mutating the loop induction variable itself (var_id == iv_id) changes iteration count across chunks.
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rbx, qword ptr [rip + opt_par_iv_id]
    jb .Lcpb_as_outer
    je .Lcpb_bad
    # Private inner var mutation is thread-safe
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_check_par_expr
    jmp .Lcpb_ret

.Lcpb_as_outer:
    # Outer variable mutation: MUST be the single accumulator `acc = acc + e` or `acc = (acc + e) % C`!
    # The runtime combines partial results as i64, so other accumulator types stay sequential.
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I64
    jne .Lcpb_bad
    mov rax, qword ptr [rip + opt_par_acc_id]
    cmp rax, -1
    je .Lcpb_as_set_acc
    cmp rax, rbx
    jne .Lcpb_bad           # mutates two different outer vars -> not safe
.Lcpb_as_set_acc:
    mov qword ptr [rip + opt_par_acc_id], rbx

    mov r13, qword ptr [r12 + NODE_OFF_A]   # rhs node
    cmp r13, -1; je .Lcpb_bad
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lcpb_bad

    mov ecx, dword ptr [r13 + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS
    je .Lcpb_as_plain_add
    cmp ecx, TOK_PERCENT
    jne .Lcpb_bad

    # Case 2: `(acc + expr) % C`
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lcpb_bad
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lcpb_bad
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, 1; jle .Lcpb_bad
    mov rcx, qword ptr [rip + opt_par_mod_c]
    test rcx, rcx
    jz .Lcpb_set_mod
    cmp rcx, rdx; jne .Lcpb_bad
.Lcpb_set_mod:
    mov qword ptr [rip + opt_par_mod_c], rdx

    mov r13, qword ptr [r13 + NODE_OFF_A]   # inner `(acc + expr)`
    cmp r13, -1; je .Lcpb_bad
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY
    jne .Lcpb_bad
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_PLUS
    jne .Lcpb_bad
    jmp .Lcpb_as_check_add

.Lcpb_as_plain_add:
    cmp qword ptr [rip + opt_par_mod_c], 0
    jne .Lcpb_bad           # don't mix plain add and mod add

.Lcpb_as_check_add:
    # LHS of `+` must be NODE_IDENT(acc_id), RHS must be pure & NOT reference acc_id
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lcpb_bad
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lcpb_bad
    cmp dword ptr [rax + NODE_OFF_SYM], ebx
    jne .Lcpb_bad
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    call opt_check_par_expr
    jmp .Lcpb_ret

.Lcpb_bad:
    mov qword ptr [rip + opt_par_ok], 0
.Lcpb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_check_par_expr(rdi=node_idx) - verifies expression is pure & doesn't read acc_id
opt_check_par_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    cmp rdi, -1; je .Lcpe_ret
    cmp qword ptr [rip + opt_par_ok], 0; je .Lcpe_ret

    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_IDENT;  je .Lcpe_ident
    cmp eax, NODE_UNARY;  je .Lcpe_a
    cmp eax, NODE_CAST;   je .Lcpe_a
    cmp eax, NODE_BINARY; je .Lcpe_ab
    cmp eax, NODE_CALL;   je .Lcpe_call
    cmp eax, NODE_INDEX;  je .Lcpe_bad
    cmp eax, NODE_LEN;    je .Lcpe_bad
    cmp eax, NODE_ENUM_VAL; je .Lcpe_bad
    cmp eax, NODE_STRUCT_LIT; je .Lcpe_bad
    cmp eax, NODE_FIELD;  je .Lcpe_bad
    cmp eax, NODE_NULL;   je .Lcpe_bad
    cmp eax, NODE_OPT_WRAP; je .Lcpe_bad
    cmp eax, NODE_COALESCE; je .Lcpe_bad
    cmp eax, NODE_RES_OK; je .Lcpe_bad
    cmp eax, NODE_RES_ERR; je .Lcpe_bad
    cmp eax, NODE_TRY_OP; je .Lcpe_bad
    cmp eax, NODE_METHOD; je .Lcpe_bad
    cmp eax, NODE_CALL_IND; je .Lcpe_bad
    cmp eax, NODE_MATCH;  je .Lcpe_bad
    cmp eax, NODE_AWAIT;  je .Lcpe_bad
    cmp eax, NODE_SLICE_EXPR; je .Lcpe_bad
    cmp eax, NODE_CLOSURE; je .Lcpe_bad
    cmp eax, NODE_CAP_LOAD; je .Lcpe_bad
    jmp .Lcpe_ret

.Lcpe_ident:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_par_acc_id]
    je .Lcpe_bad
    jmp .Lcpe_ret

.Lcpe_call:
    mov qword ptr [rip + opt_par_work], 1
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]
    jae .Lcpe_bad
    mov rax, rcx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp byte ptr [rax + FN_OFF_IS_PURE], 0
    je .Lcpe_bad
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lcpe_cloop:
    cmp rbx, -1; je .Lcpe_ret
    mov rdi, rbx; call opt_check_par_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcpe_cloop

.Lcpe_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_expr; jmp .Lcpe_ret
.Lcpe_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_par_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_par_expr; jmp .Lcpe_ret

.Lcpe_bad:
    mov qword ptr [rip + opt_par_ok], 0
.Lcpe_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_mark_par_slice_dc() - detect pure void divide-and-conquer slice recursion
# Pattern: fn f(xs: T[], lo: i64, hi: i64) { if (lo >= hi) { return; } <partition> f(xs, lo, m); f(xs, m + 1, hi); }
opt_mark_par_slice_dc:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40

    xor r12d, r12d
.Lsdc_fn:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lsdc_done
    cmp r12, OPT_MAX_FNS
    jae .Lsdc_done
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    cmp dword ptr [r13 + FN_OFF_RET_TYPE], TY_VOID
    jne .Lsdc_next
    cmp dword ptr [r13 + FN_OFF_NPARAMS], 3
    jne .Lsdc_next
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_UNSAFE | FLAG_EXPORT | FLAG_EXTERN
    jnz .Lsdc_next

    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, rax                            # NODE_FN ptr
    # Check 3 params: xs (mutable slice), lo (i64), hi (i64)
    mov rbx, qword ptr [r14 + NODE_OFF_A]
    cmp rbx, -1; je .Lsdc_next
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movzx eax, byte ptr [rbx + NODE_OFF_TYPE]
    cmp eax, TY_MSLICE_BASE; jb .Lsdc_next
    cmp eax, TY_ARRAY_BASE; jae .Lsdc_next
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    mov qword ptr [rip + opt_sdc_sym0], rax

    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsdc_next
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_I64; jne .Lsdc_next
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    mov qword ptr [rip + opt_sdc_sym1], rax

    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    cmp rbx, -1; je .Lsdc_next
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_I64; jne .Lsdc_next
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    mov qword ptr [rip + opt_sdc_sym2], rax

    # Check body block & S0: `if (lo >= hi) { return; }`
    mov rax, qword ptr [r14 + NODE_OFF_B]
    cmp rax, -1; je .Lsdc_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]   # S0 idx
    cmp rbx, -1; je .Lsdc_next
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_IF; jne .Lsdc_next
    cmp qword ptr [r15 + NODE_OFF_C], -1; jne .Lsdc_next
    mov rcx, qword ptr [r15 + NODE_OFF_A]
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lsdc_next
    cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_GE; jne .Lsdc_next
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    cmp rdx, -1; je .Lsdc_next
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym1]; jne .Lsdc_next
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    cmp rdx, -1; je .Lsdc_next
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym2]; jne .Lsdc_next
    # Then-block: single void return
    mov rcx, qword ptr [r15 + NODE_OFF_B]
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_RETURN; jne .Lsdc_next
    cmp dword ptr [rcx + NODE_OFF_NEXT], -1; jne .Lsdc_next
    cmp qword ptr [rcx + NODE_OFF_A], -1; jne .Lsdc_next

    # Find last two statements S_{k-2} (r14) and S_{k-1} (rbx) starting after S0
    movsxd rcx, dword ptr [r15 + NODE_OFF_NEXT] # S1 idx
    mov qword ptr [rsp + 0], rcx            # save S1 idx
    mov r14, -1                             # prev
    mov rbx, -1                             # curr
.Lsdc_find_last:
    cmp rcx, -1; je .Lsdc_got_last
    mov r14, rbx
    mov rbx, rcx
    mov rax, rcx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsdc_find_last
.Lsdc_got_last:
    cmp r14, -1; je .Lsdc_next
    cmp r14, qword ptr [rsp + 0]; je .Lsdc_next # need at least 1 partition stmt before calls
    mov qword ptr [rsp + 8], r14            # save S_{k-2} idx

    # Verify S_{k-2}: f(xs, lo, mid)
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lsdc_next
    mov r15, qword ptr [r15 + NODE_OFF_A]
    cmp r15, -1; je .Lsdc_next
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_CALL; jne .Lsdc_next
    cmp dword ptr [r15 + NODE_OFF_SYM], r12d; jne .Lsdc_next
    cmp dword ptr [r15 + NODE_OFF_EXTRA], 3; jne .Lsdc_next
    mov rcx, qword ptr [r15 + NODE_OFF_A]   # arg0
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; jne .Lsdc_next
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT] # arg1
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym1]; jne .Lsdc_next
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT] # arg2 = mid
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64; jne .Lsdc_next
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; je .Lsdc_next
    cmp rax, qword ptr [rip + opt_sdc_sym1]; je .Lsdc_next
    cmp rax, qword ptr [rip + opt_sdc_sym2]; je .Lsdc_next
    mov qword ptr [rsp + 16], rax           # save mid_sym

    # Verify S_{k-1}: f(xs, mid + 1, hi)
    mov r15, rbx; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lsdc_next
    mov r15, qword ptr [r15 + NODE_OFF_A]
    cmp r15, -1; je .Lsdc_next
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_CALL; jne .Lsdc_next
    cmp dword ptr [r15 + NODE_OFF_SYM], r12d; jne .Lsdc_next
    cmp dword ptr [r15 + NODE_OFF_EXTRA], 3; jne .Lsdc_next
    mov rcx, qword ptr [r15 + NODE_OFF_A]   # arg0
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; jne .Lsdc_next
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT] # arg1 = mid + 1
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lsdc_next
    cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_PLUS; jne .Lsdc_next
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    cmp rdx, -1; je .Lsdc_next
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    cmp rax, qword ptr [rsp + 16]; jne .Lsdc_next
    mov rdx, qword ptr [rcx + NODE_OFF_B]
    cmp rdx, -1; je .Lsdc_next
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lsdc_next
    cmp qword ptr [rdx + NODE_OFF_A], 1; jne .Lsdc_next
    movsxd rcx, dword ptr [rcx + NODE_OFF_NEXT] # arg2 = hi
    cmp rcx, -1; je .Lsdc_next
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lsdc_next
    mov eax, dword ptr [rcx + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym2]; jne .Lsdc_next

    # Verify partition statements S1 .. S_{k-3} are pure, call-free, and translation-invariant
    mov qword ptr [rip + opt_sdc_ok], 1
    mov qword ptr [rsp + 24], 0             # mid_decl_seen = 0
    mov rbx, qword ptr [rsp + 0]            # S1 idx
.Lsdc_walk:
    cmp rbx, qword ptr [rsp + 8]; je .Lsdc_walk_done
    cmp rbx, -1; je .Lsdc_next
    cmp qword ptr [rip + opt_sdc_ok], 0; je .Lsdc_next
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET
    jne 1f
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, qword ptr [rsp + 16]
    jne 1f
    mov qword ptr [rsp + 24], 1
1:  push rax
    mov rdi, rbx
    call opt_check_sdc_node
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsdc_walk

.Lsdc_walk_done:
    cmp qword ptr [rip + opt_sdc_ok], 0; je .Lsdc_next
    cmp qword ptr [rsp + 24], 0; je .Lsdc_next
    or dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    mov rax, qword ptr [rsp + 16]
    mov rcx, qword ptr [rip + g_par_sdc_mid]
    mov qword ptr [rcx + r12 * 8], rax
    mov rax, qword ptr [rsp + 8]
    mov rcx, qword ptr [rip + g_par_sdc_split]
    mov qword ptr [rcx + r12 * 8], rax

.Lsdc_next:
    inc r12
    jmp .Lsdc_fn
.Lsdc_done:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

opt_check_sdc_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    cmp rdi, -1; je .Lcsn_ret
    cmp qword ptr [rip + opt_sdc_ok], 0; je .Lcsn_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;        je .Lcsn_block
    cmp eax, NODE_CALL;         je .Lcsn_bad
    cmp eax, NODE_MATCH;        je .Lcsn_bad
    cmp eax, NODE_AWAIT;        je .Lcsn_bad
    cmp eax, NODE_SLICE_EXPR;   je .Lcsn_bad
    cmp eax, NODE_RETURN;       je .Lcsn_bad
    cmp eax, NODE_LEN;          je .Lcsn_bad
    cmp eax, NODE_FOR_EACH;     je .Lcsn_bad
    cmp eax, NODE_ARRAY_LIT;    je .Lcsn_bad
    cmp eax, NODE_ASSIGN;       je .Lcsn_assign
    cmp eax, NODE_INDEX;        je .Lcsn_index
    cmp eax, NODE_INDEX_ASSIGN; je .Lcsn_index_assign
    cmp eax, NODE_LET;          je .Lcsn_a
    cmp eax, NODE_EXPR_STMT;    je .Lcsn_a
    cmp eax, NODE_UNARY;        je .Lcsn_a
    cmp eax, NODE_CAST;         je .Lcsn_a
    cmp eax, NODE_BINARY;       je .Lcsn_ab
    cmp eax, NODE_WHILE;        je .Lcsn_ab
    cmp eax, NODE_IF;           je .Lcsn_abc
    cmp eax, NODE_FOR_RANGE;    je .Lcsn_abc
    cmp eax, NODE_FOR;          je .Lcsn_abcd
    jmp .Lcsn_ret
.Lcsn_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE | FLAG_DEFER_SCOPE
    jnz .Lcsn_bad
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lcsn_ret
    mov rdi, rbx; call opt_check_sdc_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lcsn_assign:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; je .Lcsn_bad
    cmp rax, qword ptr [rip + opt_sdc_sym1]; je .Lcsn_bad
    cmp rax, qword ptr [rip + opt_sdc_sym2]; je .Lcsn_bad
    jmp .Lcsn_a
.Lcsn_index:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; jne .Lcsn_bad
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lcsn_bad
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; je .Lcsn_bad
    jmp .Lcsn_a
.Lcsn_index_assign:
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_sdc_sym0]; jne .Lcsn_bad
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lcsn_bad
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; je .Lcsn_bad
    jmp .Lcsn_ab
.Lcsn_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_sdc_node; jmp .Lcsn_ret
.Lcsn_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_sdc_node; jmp .Lcsn_ret
.Lcsn_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_sdc_node; jmp .Lcsn_ret
.Lcsn_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_sdc_node
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_check_sdc_node; jmp .Lcsn_ret
.Lcsn_bad:
    mov qword ptr [rip + opt_sdc_ok], 0
.Lcsn_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_mark_par_accept() - detect pure infinite `while (true)` net.tcpAccept server loops
opt_mark_par_accept:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    xor r12d, r12d
.Lpa_fn:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lpa_done
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_UNSAFE
    jnz .Lpa_next
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]
    cmp rax, -1; je .Lpa_next
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]
.Lpa_stmt:
    cmp rbx, -1; je .Lpa_next
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_WHILE
    jne .Lpa_snext
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, -1; je .Lpa_snext
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BOOL; jne .Lpa_snext
    cmp qword ptr [rcx + NODE_OFF_A], 1; jne .Lpa_snext
    mov qword ptr [rip + opt_acc_ok], 1
    mov qword ptr [rip + opt_acc_seen], 0
    mov qword ptr [rip + opt_acc_depth], 0
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_check_acc_node
    pop rax
    cmp qword ptr [rip + opt_acc_ok], 1; jne .Lpa_snext
    cmp qword ptr [rip + opt_acc_seen], 1; jne .Lpa_snext
    or dword ptr [rax + NODE_OFF_FLAGS], FLAG_PAR_ACCEPT
.Lpa_snext:
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lpa_stmt
.Lpa_next:
    inc r12
    jmp .Lpa_fn
.Lpa_done:
    pop r13
    pop r12
    pop rbx
    leave
    ret

opt_check_acc_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    cmp rdi, -1; je .Lcan_ret
    cmp qword ptr [rip + opt_acc_ok], 0; je .Lcan_ret
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;        je .Lcan_block
    cmp eax, NODE_INT;          je .Lcan_ret
    cmp eax, NODE_FLOAT;        je .Lcan_ret
    cmp eax, NODE_BOOL;         je .Lcan_ret
    cmp eax, NODE_STR;          je .Lcan_ret
    cmp eax, NODE_CONTINUE;     je .Lcan_ret
    cmp eax, NODE_IDENT;        je .Lcan_ident
    cmp eax, NODE_LET;          je .Lcan_let
    cmp eax, NODE_BREAK;        je .Lcan_brk
    cmp eax, NODE_CALL;         je .Lcan_call
    cmp eax, NODE_LEN;          je .Lcan_len
    cmp eax, NODE_INDEX;        je .Lcan_index
    cmp eax, NODE_METHOD;       je .Lcan_method
    cmp eax, NODE_EXPR_STMT;    je .Lcan_a
    cmp eax, NODE_UNARY;        je .Lcan_a
    cmp eax, NODE_CAST;         je .Lcan_a
    cmp eax, NODE_BINARY;       je .Lcan_ab
    cmp eax, NODE_IF;           je .Lcan_abc
    cmp eax, NODE_WHILE;        je .Lcan_loop_ab
    cmp eax, NODE_FOR_RANGE;    je .Lcan_loop_abc
    jmp .Lcan_bad
.Lcan_ident:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_STR; je .Lcan_ret
    call opt_is_scalar_ty
    test eax, eax; jz .Lcan_bad
    jmp .Lcan_ret
.Lcan_let:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_STR; je .Lcan_a
    call opt_is_scalar_ty
    test eax, eax; jz .Lcan_bad
    jmp .Lcan_a
.Lcan_len:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Lcan_bad
    jmp .Lcan_ret
.Lcan_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Lcan_bad
    jmp .Lcan_a
.Lcan_method:
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_STR_LEN
    jne .Lcan_bad
    jmp .Lcan_a
.Lcan_brk:
    cmp qword ptr [rip + opt_acc_depth], 0
    je .Lcan_bad
    jmp .Lcan_ret
.Lcan_block:
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_UNSAFE | FLAG_DEFER_SCOPE
    jnz .Lcan_bad
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lcan_ret
    mov rdi, rbx; call opt_check_acc_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lcan_call:
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, BUILTIN_NET_TCP_ACCEPT; je .Lcan_accept
    cmp ecx, BUILTIN_NET_RECV;       je .Lcan_args
    cmp ecx, BUILTIN_NET_SEND;       je .Lcan_args
    cmp ecx, BUILTIN_NET_CLOSE;      je .Lcan_args
    cmp ecx, BUILTIN_STR_EQ;         je .Lcan_args
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Lcan_bad
    mov rax, rcx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    cmp byte ptr [rax + FN_OFF_IS_PURE], 1; jne .Lcan_bad
    jmp .Lcan_args
.Lcan_accept:
    mov qword ptr [rip + opt_acc_seen], 1
.Lcan_args:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
2:  cmp rbx, -1; je .Lcan_ret
    mov rdi, rbx; call opt_check_acc_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lcan_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_acc_node; jmp .Lcan_ret
.Lcan_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_acc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_acc_node; jmp .Lcan_ret
.Lcan_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_acc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_acc_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_acc_node; jmp .Lcan_ret
.Lcan_loop_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_acc_node
    inc qword ptr [rip + opt_acc_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_acc_node
    dec qword ptr [rip + opt_acc_depth]
    jmp .Lcan_ret
.Lcan_loop_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_check_acc_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_check_acc_node
    inc qword ptr [rip + opt_acc_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_check_acc_node
    dec qword ptr [rip + opt_acc_depth]
    jmp .Lcan_ret
.Lcan_bad:
    mov qword ptr [rip + opt_acc_ok], 0
.Lcan_ret:
    pop r12
    pop rbx
    leave
    ret

# ============================================================================
# Phase 2.5: Single-Expression Leaf Function Inliner
# Inlines small single-return scalar leaf functions (e.g. `dotRay`, `clamp`,
# math helpers) before Phase 3 leaf analysis & register allocation so callers
# avoid call overhead, become leaf functions, and gain full range/overflow opt.
# ============================================================================

# opt_is_scalar_ty(edi=type) -> eax (1 if plain register scalar, 0 otherwise)
opt_is_scalar_ty:
    cmp edi, TY_I64;  je 1f
    cmp edi, TY_BOOL; je 1f
    cmp edi, TY_I8;   jb 2f
    cmp edi, TY_F64;  jbe 1f
2:  xor eax, eax
    ret
1:  mov eax, 1
    ret

# opt_check_inline_expr(rdi=node_idx, esi=on first operand path)
opt_check_inline_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    cmp qword ptr [rip + opt_inl_bad], 0
    jne .Lcie_ret
    cmp rdi, -1
    je .Lcie_bad
    mov rax, qword ptr [rip + opt_inl_nodes]
    inc rax
    mov qword ptr [rip + opt_inl_nodes], rax
    cmp rax, 32
    ja .Lcie_bad
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_INT;   je .Lcie_ret
    cmp eax, NODE_BOOL;  je .Lcie_ret
    cmp eax, NODE_FLOAT; je .Lcie_ret
    cmp eax, NODE_IDENT; je .Lcie_ident
    cmp eax, NODE_UNARY; je .Lcie_a
    cmp eax, NODE_CAST;  je .Lcie_a
    cmp eax, NODE_BINARY; je .Lcie_ab
    cmp eax, NODE_CALL;  je .Lcie_call
    jmp .Lcie_bad
.Lcie_ident:
    cmp dword ptr [r12 + NODE_OFF_FLAGS], 0
    jne .Lcie_bad
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + opt_inl_nparams]
    jae .Lcie_bad
    mov rcx, qword ptr [rip + opt_inl_fn]
    shl rcx, 3
    add rcx, rax
    # Only the first leaf is evaluated before any short circuit or trap.
    # Every later occurrence of the same parameter clears its eligibility.
    mov rdx, qword ptr [rip + opt_inl_eager]
    mov byte ptr [rdx + rcx], sil
    jmp .Lcie_ret
.Lcie_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_check_inline_expr
    jmp .Lcie_ret
.Lcie_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_check_inline_expr
    xor esi, esi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call opt_check_inline_expr
    jmp .Lcie_ret
.Lcie_call:
    # Only allow 1-arg leaf pure memory-read builtins (zero recursion, zero side effects)
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, BUILTIN_MEM_READ;   je 1f
    cmp eax, BUILTIN_MEM_READ8;  je 1f
    cmp eax, BUILTIN_MEM_READ16; je 1f
    cmp eax, BUILTIN_MEM_READ32; jne .Lcie_bad
1:  mov rbx, qword ptr [r12 + NODE_OFF_A]
    cmp rbx, -1
    je .Lcie_bad
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1
    jne .Lcie_bad
    mov rdi, rbx
    call opt_check_inline_expr
    jmp .Lcie_ret
.Lcie_bad:
    mov qword ptr [rip + opt_inl_bad], 1
.Lcie_ret:
    pop r12
    pop rbx
    leave
    ret

# opt_clone_subst(rdi=src_node_idx) -> rax (new cloned node_idx with params substituted)
opt_clone_subst:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT
    jne .Lcsb_node

    # Substitute param p with a fresh copy of opt_inl_args[p] (preserving caller node fields)
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    lea rcx, [rip + opt_inl_args]
    mov r13, qword ptr [rcx + rax * 8]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    xor edi, edi
    xor esi, esi
    call node_alloc                         # rax = new_idx, rdx = new_ptr
    mov rcx, qword ptr [r13 + 0];  mov qword ptr [rdx + 0], rcx
    mov rcx, qword ptr [r13 + 8];  mov qword ptr [rdx + 8], rcx
    mov rcx, qword ptr [r13 + 16]; mov qword ptr [rdx + 16], rcx
    mov rcx, qword ptr [r13 + 24]; mov qword ptr [rdx + 24], rcx
    mov rcx, qword ptr [r13 + 32]; mov qword ptr [rdx + 32], rcx
    mov rcx, qword ptr [r13 + 40]; mov qword ptr [rdx + 40], rcx
    mov rcx, qword ptr [r13 + 48]; mov qword ptr [rdx + 48], rcx
    mov rcx, qword ptr [r13 + 56]; mov qword ptr [rdx + 56], rcx
    mov dword ptr [rdx + NODE_OFF_NEXT], -1
    jmp .Lcsb_ret

.Lcsb_node:
    xor edi, edi
    xor esi, esi
    call node_alloc                         # rax = new_idx, rdx = new_ptr
    mov rbx, rax
    mov r14, rdx
    mov rcx, qword ptr [r12 + 0];  mov qword ptr [r14 + 0], rcx
    mov rcx, qword ptr [r12 + 8];  mov qword ptr [r14 + 8], rcx
    mov rcx, qword ptr [r12 + 16]; mov qword ptr [r14 + 16], rcx
    mov rcx, qword ptr [r12 + 24]; mov qword ptr [r14 + 24], rcx
    mov rcx, qword ptr [r12 + 32]; mov qword ptr [r14 + 32], rcx
    mov rcx, qword ptr [r12 + 40]; mov qword ptr [r14 + 40], rcx
    mov rcx, qword ptr [r12 + 48]; mov qword ptr [r14 + 48], rcx
    mov rcx, qword ptr [r12 + 56]; mov qword ptr [r14 + 56], rcx
    mov dword ptr [r14 + NODE_OFF_NEXT], -1

    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_UNARY;  je .Lcsb_a
    cmp eax, NODE_CAST;   je .Lcsb_a
    cmp eax, NODE_CALL;   je .Lcsb_a
    cmp eax, NODE_BINARY; je .Lcsb_ab
    mov rax, rbx
    jmp .Lcsb_ret
.Lcsb_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_clone_subst
    mov qword ptr [r14 + NODE_OFF_A], rax
    mov rax, rbx
    jmp .Lcsb_ret
.Lcsb_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call opt_clone_subst
    mov qword ptr [r14 + NODE_OFF_A], rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call opt_clone_subst
    mov qword ptr [r14 + NODE_OFF_B], rax
    mov rax, rbx
.Lcsb_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_inline_walk(rdi=node_idx) — post-order walk replacing eligible NODE_CALLs in-place
opt_inline_walk:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Liw_ret
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;        je .Liw_list_a
    cmp eax, NODE_ARRAY_LIT;    je .Liw_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Liw_list_a
    cmp eax, NODE_ENUM_VAL;     je .Liw_list_a
    cmp eax, NODE_CALL;         je .Liw_call
    cmp eax, NODE_LET;          je .Liw_a
    cmp eax, NODE_ASSIGN;       je .Liw_a
    cmp eax, NODE_RETURN;       je .Liw_a
    cmp eax, NODE_EXPR_STMT;    je .Liw_a
    cmp eax, NODE_INDEX;        je .Liw_a
    cmp eax, NODE_FIELD;        je .Liw_a
    cmp eax, NODE_FIELD_INIT;   je .Liw_a
    cmp eax, NODE_OPT_WRAP;     je .Liw_a
    cmp eax, NODE_RES_OK;       je .Liw_a
    cmp eax, NODE_RES_ERR;      je .Liw_a
    cmp eax, NODE_TRY_OP;       je .Liw_a
    cmp eax, NODE_UNARY;        je .Liw_a
    cmp eax, NODE_CAST;         je .Liw_a
    cmp eax, NODE_BINARY;       je .Liw_ab
    cmp eax, NODE_WHILE;        je .Liw_while
    cmp eax, NODE_INDEX_ASSIGN; je .Liw_ab
    cmp eax, NODE_COALESCE;     je .Liw_ab
    cmp eax, NODE_TRY;          je .Liw_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Liw_ab
    cmp eax, NODE_IF;           je .Liw_abc
    cmp eax, NODE_FOR_RANGE;    je .Liw_for_range
    cmp eax, NODE_FOR;          je .Liw_for
    cmp eax, NODE_FOR_EACH;     je .Liw_for_each
    cmp eax, NODE_METHOD;       je .Liw_method
    cmp eax, NODE_CALL_IND;     je .Liw_method
    cmp eax, NODE_SWITCH;       je .Liw_switch
    cmp eax, NODE_MATCH;        je .Liw_switch
    cmp eax, NODE_AWAIT;        je .Liw_a
    cmp eax, NODE_SLICE_EXPR;   je .Liw_abc
    cmp eax, NODE_CASE;         je .Liw_c
    jmp .Liw_ret

.Liw_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Liw_ret
    mov rdi, rbx; call opt_inline_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Liw_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    jmp .Liw_ret
.Liw_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    jmp .Liw_ret
.Liw_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    jmp .Liw_ret
.Liw_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    jmp .Liw_ret
.Liw_while:
    inc qword ptr [rip + opt_inl_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    dec qword ptr [rip + opt_inl_loop_depth]
    jmp .Liw_ret
.Liw_for_range:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    inc qword ptr [rip + opt_inl_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    dec qword ptr [rip + opt_inl_loop_depth]
    jmp .Liw_ret
.Liw_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    inc qword ptr [rip + opt_inl_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_inline_walk
    dec qword ptr [rip + opt_inl_loop_depth]
    jmp .Liw_ret
.Liw_for_each:
    inc qword ptr [rip + opt_inl_loop_depth]
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    dec qword ptr [rip + opt_inl_loop_depth]
    jmp .Liw_ret
.Liw_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call opt_inline_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call opt_inline_walk
    jmp .Liw_ret
.Liw_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Liw_ret
    mov rdi, rbx; call opt_inline_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Liw_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call opt_inline_walk
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Liw_ret
    mov rdi, rbx; call opt_inline_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Liw_call:
    # First walk all arguments (post-order)
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; call opt_inline_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  # Only inline inside loops (preserves exact callee names in top-level traps & keeps hot loops fast)
    cmp qword ptr [rip + opt_inl_loop_depth], 0
    je .Liw_ret
    # Check if callee is an eligible single-expression leaf function
    movsxd r13, dword ptr [r12 + NODE_OFF_SYM]
    cmp r13, 0; jl .Liw_ret
    cmp r13, qword ptr [rip + opt_fn_limit]; jae .Liw_ret
    cmp r13, qword ptr [rip + g_fn_count]; jae .Liw_ret
    cmp r13, qword ptr [rip + opt_cur_fn]; je .Liw_ret
    mov rax, qword ptr [rip + opt_inl_expr]
    mov r14, qword ptr [rax + r13 * 8]      # expr node_idx
    cmp r14, -1; je .Liw_ret

    mov r15, r13
    shl r15, FN_SHIFT
    add r15, qword ptr [rip + g_fns]
    mov ecx, dword ptr [r15 + FN_OFF_NPARAMS]
    cmp ecx, 6; ja .Liw_ret

    # Collect args into opt_inl_args[] and verify exact arity & zero double-evaluation
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor edx, edx                            # arg count
    xor r8d, r8d                            # prior identifier argument
    lea r9, [rip + opt_inl_args]
.Liw_arg_loop:
    cmp rbx, -1; je .Liw_arg_done
    cmp edx, ecx; jae .Liw_ret              # too many args
    mov qword ptr [r9 + rdx * 8], rbx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r10d, dword ptr [rax + NODE_OFF_KIND]
    cmp r10d, NODE_IDENT; jne 1f
    mov r8d, 1
    jmp .Liw_arg_ok
1:
    cmp r10d, NODE_INT;   je .Liw_arg_ok
    cmp r10d, NODE_BOOL;  je .Liw_arg_ok
    cmp r10d, NODE_FLOAT; je .Liw_arg_ok
    # A later expression may mutate an earlier local through a pointer.
    # Substituting the expression at the first leaf would delay that read.
    test r8d, r8d
    jnz .Liw_ret
    # Substitution must preserve the eager evaluation of the argument.
    mov r11, r13; shl r11, 3; add r11, rdx
    mov r10, qword ptr [rip + opt_inl_eager]
    cmp byte ptr [r10 + r11], 1
    jne .Liw_ret
.Liw_arg_ok:
    inc edx
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Liw_arg_loop
.Liw_arg_done:
    cmp edx, ecx; jne .Liw_ret

    # Clone callee expression with params substituted and overwrite r12 in-place
    mov eax, dword ptr [r12 + NODE_OFF_NEXT]
    push rax                                # preserve caller's NODE_OFF_NEXT link
    mov rdi, r14
    call opt_clone_subst                    # rax = cloned root node_idx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rax + 0];  mov qword ptr [r12 + 0], rcx
    mov rcx, qword ptr [rax + 8];  mov qword ptr [r12 + 8], rcx
    mov rcx, qword ptr [rax + 16]; mov qword ptr [r12 + 16], rcx
    mov rcx, qword ptr [rax + 24]; mov qword ptr [r12 + 24], rcx
    mov rcx, qword ptr [rax + 32]; mov qword ptr [r12 + 32], rcx
    mov rcx, qword ptr [rax + 40]; mov qword ptr [r12 + 40], rcx
    mov rcx, qword ptr [rax + 48]; mov qword ptr [r12 + 48], rcx
    mov rcx, qword ptr [rax + 56]; mov qword ptr [r12 + 56], rcx
    pop rax
    mov dword ptr [r12 + NODE_OFF_NEXT], eax
    mov qword ptr [rip + opt_inl_changed], 1

.Liw_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_inline_leaf_calls() — identifies eligible leaf functions and inlines them
opt_inline_leaf_calls:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov r14, qword ptr [rip + g_fn_count]
    cmp r14, OPT_MAX_FNS
    jbe 1f
    mov r14, OPT_MAX_FNS
1:  test r14, r14
    jz .Loil_done

    mov rdi, qword ptr [rip + opt_inl_eager]
    mov rsi, r14
    shl rsi, 3
    call mem_zero

    # Step 1: Identify eligible single-expression leaf functions
    xor r12d, r12d
    xor ebx, ebx                            # count of eligible functions
.Loil_scan:
    cmp r12, r14
    jae .Loil_apply
    mov rax, qword ptr [rip + opt_inl_expr]
    mov qword ptr [rax + r12 * 8], -1

    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN | FLAG_FN_SLICE_PARAMS | FLAG_FN_SRET | FLAG_FN_HAS_ARR | FLAG_FN_ASYNC
    jnz .Loil_scan_next
    mov ecx, dword ptr [r13 + FN_OFF_NPARAMS]
    cmp ecx, 6
    ja .Loil_scan_next
    movzx eax, word ptr [r13 + FN_OFF_NVARS]
    cmp eax, ecx
    jne .Loil_scan_next                     # must have zero local variables
    mov edi, dword ptr [r13 + FN_OFF_RET_TYPE]
    call opt_is_scalar_ty
    test eax, eax
    jz .Loil_scan_next

    # Verify all parameter types are plain scalars
    xor edx, edx
    mov ecx, dword ptr [r13 + FN_OFF_NPARAMS]
.Loil_pt_loop:
    cmp edx, ecx
    jae .Loil_pt_ok
    movzx edi, byte ptr [r13 + FN_OFF_PTYPES + rdx]
    push rcx
    push rdx
    call opt_is_scalar_ty
    pop rdx
    pop rcx
    test eax, eax
    jz .Loil_scan_next
    inc edx
    jmp .Loil_pt_loop
.Loil_pt_ok:

    # Body must be a NODE_BLOCK containing exactly one NODE_RETURN with an expression
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]   # body block idx
    cmp rax, -1; je .Loil_scan_next
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK
    jne .Loil_scan_next
    mov rax, qword ptr [rax + NODE_OFF_A]   # first stmt idx
    cmp rax, -1; je .Loil_scan_next
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1
    jne .Loil_scan_next                     # must be single statement
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_RETURN
    jne .Loil_scan_next
    mov rdi, qword ptr [rax + NODE_OFF_A]   # return expr idx
    cmp rdi, -1; je .Loil_scan_next
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r13 + FN_OFF_RET_TYPE]
    cmp dword ptr [rax + NODE_OFF_TYPE], edx
    jne .Loil_scan_next

    mov qword ptr [rip + opt_inl_nodes], 0
    mov qword ptr [rip + opt_inl_bad], 0
    mov eax, dword ptr [r13 + FN_OFF_NPARAMS]
    mov qword ptr [rip + opt_inl_nparams], rax
    mov qword ptr [rip + opt_inl_fn], r12
    push rdi
    mov esi, 1
    call opt_check_inline_expr
    pop rdi
    cmp qword ptr [rip + opt_inl_bad], 0
    jne .Loil_scan_next

    mov rax, qword ptr [rip + opt_inl_expr]
    mov qword ptr [rax + r12 * 8], rdi
    inc rbx
.Loil_scan_next:
    inc r12
    jmp .Loil_scan

    # Step 2: Inline calls across all non-extern functions
.Loil_apply:
    test rbx, rbx
    jz .Loil_done
    xor r12d, r12d
.Loil_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Loil_done
    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Loil_fn_next
    mov qword ptr [rip + opt_cur_fn], r12
    mov qword ptr [rip + opt_inl_changed], 0
    mov qword ptr [rip + opt_inl_loop_depth], 0
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call opt_inline_walk
    cmp qword ptr [rip + opt_inl_changed], 0
    je .Loil_fn_next
    # Re-run constant folding on functions that received inlined expressions
    movzx esi, word ptr [r13 + FN_OFF_NVARS]
    cmp esi, dword ptr [rip + opt_var_limit]
    jbe 2f
    mov esi, dword ptr [rip + opt_var_limit]
2:  test esi, esi
    jz 3f
    mov rdi, qword ptr [rip + opt_vconst_flag]
    call mem_zero
3:  mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    mov rbx, rdi
    call opt_scan_addr_of
    mov rdi, rbx
    call opt_fold_prop
.Loil_fn_next:
    inc r12
    jmp .Loil_fn_loop

.Loil_done:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Phase 5: Post-Pass Optimizer AST & Invariant Verifier (#204)
# Validates structural integrity (node index bounds, node kind validity, cycle
# guard) and pass invariants (TRE return shape/types, parallel loop invariants,
# divide-and-conquer slice flags, addrOf operand preservation) after opt_run.
# ==============================================================================
.global opt_verify_tree
opt_verify_tree:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    xor r12d, r12d
.Lov_fn_loop:
    cmp r12, qword ptr [rip + g_fn_count]
    jae .Lov_done
    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lov_fn_next

    mov eax, dword ptr [r13 + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]
    jae .Lov_fail

    # Verify divide-and-conquer parallel slice metadata if flagged
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_PAR_SLICE_DC
    jz 1f
    cmp dword ptr [r13 + FN_OFF_RET_TYPE], TY_VOID
    jne .Lov_fail
    cmp dword ptr [r13 + FN_OFF_NPARAMS], 3
    jne .Lov_fail
    mov rcx, qword ptr [rip + g_par_sdc_split]
    mov rax, qword ptr [rcx + r12 * 8]
    cmp rax, qword ptr [rip + g_node_count]
    jae .Lov_fail

1:  mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    xor esi, esi                            # recursion depth = 0
    mov rdx, r12                            # cur_fn_idx
    mov rcx, r13                            # cur_fn_ptr
    call opt_verify_node

.Lov_fn_next:
    inc r12
    jmp .Lov_fn_loop

.Lov_done:
    pop r13
    pop r12
    pop rbx
    leave
    ret

# opt_verify_node(rdi=node_idx, rsi=depth, rdx=fn_idx, rcx=fn_ptr)
opt_verify_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
.Lovn_visit:
    cmp rdi, -1
    je .Lovn_ret
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Lov_fail
    # A path longer than the arena is cyclic. Valid left spines can span
    # millions of nodes, so visit them iteratively below.
    cmp rsi, qword ptr [rip + g_node_count]
    jae .Lov_fail

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    lea r13, [rsi + 1]                      # next depth
    mov r14, rdx                            # fn_idx
    mov r15, rcx                            # fn_ptr

    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, 1;          jb .Lov_fail
    cmp eax, NODE_SLICE_EXPR; ja .Lov_fail

    cmp eax, NODE_BLOCK;        je .Lovn_list_a
    cmp eax, NODE_ARRAY_LIT;    je .Lovn_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lovn_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lovn_list_a
    cmp eax, NODE_CALL;         je .Lovn_call
    cmp eax, NODE_RETURN;       je .Lovn_return
    cmp eax, NODE_FOR_RANGE;    je .Lovn_for_range
    cmp eax, NODE_LET;          je .Lovn_a
    cmp eax, NODE_ASSIGN;       je .Lovn_a
    cmp eax, NODE_EXPR_STMT;    je .Lovn_a
    cmp eax, NODE_UNARY;        je .Lovn_a
    cmp eax, NODE_CAST;         je .Lovn_a
    cmp eax, NODE_INDEX;        je .Lovn_a
    cmp eax, NODE_FIELD;        je .Lovn_a
    cmp eax, NODE_FIELD_INIT;   je .Lovn_a
    cmp eax, NODE_OPT_WRAP;     je .Lovn_a
    cmp eax, NODE_RES_OK;       je .Lovn_a
    cmp eax, NODE_RES_ERR;      je .Lovn_a
    cmp eax, NODE_TRY_OP;       je .Lovn_a
    cmp eax, NODE_AWAIT;        je .Lovn_a
    cmp eax, NODE_SLICE_EXPR;   je .Lovn_abc
    cmp eax, NODE_BINARY;       je .Lovn_binary
    cmp eax, NODE_WHILE;        je .Lovn_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Lovn_ab
    cmp eax, NODE_COALESCE;     je .Lovn_ab
    cmp eax, NODE_TRY;          je .Lovn_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Lovn_ab
    cmp eax, NODE_IF;           je .Lovn_abc
    cmp eax, NODE_FOR_EACH;     je .Lovn_c
    cmp eax, NODE_FOR;          je .Lovn_abcd
    cmp eax, NODE_METHOD;       je .Lovn_method
    cmp eax, NODE_CALL_IND;     je .Lovn_method
    cmp eax, NODE_SWITCH;       je .Lovn_switch
    cmp eax, NODE_MATCH;        je .Lovn_switch
    cmp eax, NODE_CASE;         je .Lovn_c
    jmp .Lovn_ret

.Lovn_call:
    # Invariant (#518): addrOf(v) argument must never be constant-folded to NODE_INT
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_ADDR_OF
    jne .Lovn_list_a
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lovn_list_a
    cmp rax, qword ptr [rip + g_node_count]; jae .Lov_fail
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    je .Lov_fail
    jmp .Lovn_list_a

.Lovn_return:
    # Invariant (#204): if function has active TRE kind and this return has FLAG_TRE_RET,
    # verify exact TRE return tree shape and TY_I64 type.
    movzx eax, byte ptr [r15 + FN_OFF_TRE_KIND]
    test eax, eax; jz .Lovn_a
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_TRE_RET
    jz .Lovn_a
    cmp dword ptr [r15 + FN_OFF_RET_TYPE], TY_I64; jne .Lov_fail
    cmp dword ptr [r15 + FN_OFF_NPARAMS], 1; jb .Lov_fail
    cmp dword ptr [r15 + FN_OFF_NPARAMS], 4; ja .Lov_fail
    test dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR; jnz .Lov_fail
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lov_fail
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp eax, 1; je .Lovn_tre_direct
    cmp eax, 2; je .Lovn_tre_add
    cmp eax, 3; jne .Lov_fail
    # TRE kind 3: return self(e1) + self(e2)
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY; jne .Lov_fail
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lov_fail
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_I64;      jne .Lov_fail
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lov_fail
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lov_fail
    cmp dword ptr [rax + NODE_OFF_SYM], r14d;       jne .Lov_fail
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lov_fail
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lov_fail
    cmp dword ptr [rax + NODE_OFF_SYM], r14d;       jne .Lov_fail
    jmp .Lovn_a
.Lovn_tre_add:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_CALL
    je .Lovn_tre_direct
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_BINARY; jne .Lov_fail
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_PLUS;   jne .Lov_fail
    cmp dword ptr [rbx + NODE_OFF_TYPE], TY_I64;      jne .Lov_fail
    mov rax, qword ptr [rbx + NODE_OFF_B]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lov_fail
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lov_fail
    cmp dword ptr [rax + NODE_OFF_SYM], r14d;       jne .Lov_fail
    jmp .Lovn_a
.Lovn_tre_direct:
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_CALL; jne .Lov_fail
    cmp dword ptr [rbx + NODE_OFF_SYM], r14d;       jne .Lov_fail
    jmp .Lovn_a

.Lovn_for_range:
    # Invariant (#204): parallel range loop must have valid acc < iv <= 4 and non-leaf owner
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jz .Lovn_abc
    cmp byte ptr [r15 + FN_OFF_IS_LEAF], 0; jne .Lov_fail
    test dword ptr [r15 + FN_OFF_FLAGS], FLAG_FN_HAS_ARR; jnz .Lov_fail
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, 4; ja .Lov_fail
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    cmp ecx, eax; jae .Lov_fail
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_MOD
    jz .Lovn_abc
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    shr eax, 16
    cmp rax, qword ptr [rip + g_par_loop_cnt]; jae .Lov_fail
    lea rcx, [rip + g_par_mod_vals]
    cmp qword ptr [rcx + rax * 8], 1; jle .Lov_fail
    jmp .Lovn_abc

.Lovn_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lovn_ret
    mov rdi, rbx; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lovn_binary:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; mov rdx, r14; mov rcx, r15
    call opt_verify_node
.Lovn_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15
    jmp .Lovn_visit
.Lovn_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; mov rdx, r14; mov rcx, r15
    jmp .Lovn_visit
.Lovn_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    jmp .Lovn_ret
.Lovn_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    jmp .Lovn_ret
.Lovn_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rdi, qword ptr [r12 + NODE_OFF_D]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    jmp .Lovn_ret
.Lovn_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lovn_ret
    mov rdi, rbx; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lovn_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; mov rdx, r14; mov rcx, r15; call opt_verify_node
.Lovn_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

.Lov_fail:
    lea rsi, [rip + .Lopt_verify_err]
    jmp fatal_error

SEC_RODATA
.Lopt_verify_err: .asciz "internal error: optimizer AST invariant check failed\n"

