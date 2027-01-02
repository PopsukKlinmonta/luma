# compiler/common/arena.s - Flat mmap Arenas & Global Compiler State
.intel_syntax noprefix
.include "compiler/common/defs.inc"

SEC_DATA
.p2align 3
.global g_test_fn_idx
g_test_fn_idx:  .quad -1        # -1 = normal (entry = main); >=0 = luma test entry fn_idx

SEC_BSS
.p2align 3

.global g_envp
g_envp:         .quad 0

.global g_src_path
g_src_path:     .quad 0
.global g_src_buf
g_src_buf:      .quad 0
.global g_src_len
g_src_len:      .quad 0

.global g_toks
g_toks:         .quad 0
.global g_tok_count
g_tok_count:    .quad 0

.global g_nodes
g_nodes:        .quad 0
.global g_node_count
g_node_count:   .quad 0
.global g_root_node
g_root_node:    .quad 0

.global g_fns
g_fns:          .quad 0
.global g_fns_raw
g_fns_raw:      .quad 0
g_fns_gen:      .quad 0
.global g_fn_count
g_fn_count:     .quad 0

.global g_vars
g_vars:         .quad 0
.global g_var_count
g_var_count:    .quad 0
.global g_scope_depth
g_scope_depth:  .quad 0

.global g_code_buf
g_code_buf:     .quad 0
.global g_code_len
g_code_len:     .quad 0

.global g_rodata_buf
g_rodata_buf:   .quad 0
.global g_rodata_len
g_rodata_len:   .quad 0
.global g_bss_size
g_bss_size:     .quad 0

.global g_out_buf
g_out_buf:      .quad 0
.global g_out_len
g_out_len:      .quad 0

.global g_str_pool
g_str_pool:     .quad 0
.global g_str_pool_len
g_str_pool_len: .quad 0

.global g_patches
g_patches:      .quad 0
.global g_patch_count
g_patch_count:  .quad 0

.global g_var_meta
g_var_meta:     .quad 0     # u32 type per (function var base + var_id), used by codegen for layout
.global g_vmeta_count
g_vmeta_count:  .quad 0

.global g_err_count
g_err_count:    .quad 0
.global g_limit_msg
g_limit_msg:    .quad 0     # a table is full: the next error says so instead of its own title
.global g_parse_floor
g_parse_floor:  .quad 0     # the parser stops when the stack pointer gets below this
.global g_block_floor
g_block_floor:  .quad 0     # the same where a statement starts
.global g_target
g_target:       .quad 0
.global g_single_core
g_single_core:  .quad 0
.global g_libc_used
g_libc_used:    .quad 0      # the program calls a C library builtin
.global g_libc_ssl
g_libc_ssl:     .quad 0      # one of them needs OpenSSL
.global g_cpu_count
g_cpu_count:    .quad 0
.global g_release
g_release:      .quad 0
.global g_no_ovf_checks
g_no_ovf_checks: .quad 0
.global g_no_bounds_checks
g_no_bounds_checks: .quad 0
.global g_no_kernels
g_no_kernels:   .quad 0
.global g_tcp_spin
g_tcp_spin:     .quad 0     # Linux x86-64: probe count before a blocking TCP read (-1 for auto)
.global g_used_helpers
g_used_helpers: .quad 0
.global g_used_helpers2
g_used_helpers2:.quad 0
.global g_os_used
g_os_used:      .quad 0     # bit 0 for environment/exec, bit 1 for program arguments
.global g_cur_fn_tok
g_cur_fn_tok:   .quad 0     # token idx of current enclosing function (for 'used by:' diagnostics)

.global g_enum_count
g_enum_count:   .quad 0
.global g_evar_count
g_evar_count:   .quad 0
.global g_struct_count
g_struct_count: .quad 0
.global g_sfield_count
g_sfield_count: .quad 0
.global g_result_count
g_result_count: .quad 0
.global g_fntype_count
g_fntype_count: .quad 0
.global g_capture_count
g_capture_count:.quad 0

# Place the large tables after the counters so empty programs fault in
# only the pages containing the counters.
.global g_helper_offs
g_helper_offs:  .space 1024 # 128 x qword code offsets for emitted helpers
.global g_enums
g_enums:        .space ENUM_MAX * ENUM_SIZE
.global g_evars
g_evars:        .space EVAR_MAX * EVAR_SIZE
.global g_structs
g_structs:      .space STRUCT_MAX * STRUCT_SIZE
.global g_sfields
g_sfields:      .space SFIELD_MAX * SFIELD_SIZE
.global g_results
g_results:      .space RES_MAX * RES_SIZE
.global g_fntypes
g_fntypes:      .space FNTYPE_MAX * FNTYPE_SIZE
.global g_captures
g_captures:     .space CAP_MAX * CAP_ENTRY_SIZE

SEC_TEXT

# Linux x86-64 tries one reservation first and falls back here when
# the address space is fragmented. Other hosts always map separately.
.if HOST_DARWIN + HOST_WIN64 + HOST_ARM64 + HOST_FREEBSD
.global arena_init
arena_init:
.endif
.global arena_init_independent
arena_init_independent:
    mov rdi, SRC_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_src_buf], rax

    mov rdi, TOK_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_toks], rax

    mov rdi, NODE_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_nodes], rax

    mov rdi, FN_BUF_CAP + 65536
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_fns_raw], rax
    mov qword ptr [rip + g_fns], rax

    mov rdi, VAR_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_vars], rax

    mov rdi, CODE_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_code_buf], rax

    mov rdi, RODATA_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_rodata_buf], rax

    mov rdi, OUT_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_out_buf], rax

    mov rdi, STR_POOL_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_str_pool], rax

    mov rdi, PATCH_BUF_CAP
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_patches], rax

    mov rdi, VMETA_CAP * 2
    call sys_mmap_anon
    test rax, rax; js .Lai_fail
    mov qword ptr [rip + g_var_meta], rax

    xor eax, eax
    ret
.Lai_fail:
    mov rax, -1
    ret

# analysis_begin(rdi=start_target, rsi=single_core_flag)
# Single entrypoint that initializes per-analysis target, single-core mode, and counters (#292).
.global analysis_begin
analysis_begin:
    push rdi
    push rsi
    call arena_reset
    pop rax
    mov qword ptr [rip + g_single_core], rax
    pop rax
    mov qword ptr [rip + g_target], rax
    ret

# arena_reset() - resets per-compilation counters for instant reuse (#292)
.global arena_reset
arena_reset:
    xor eax, eax
    mov qword ptr [rip + g_src_len], rax
    mov qword ptr [rip + g_tok_count], rax
    mov qword ptr [rip + g_node_count], rax
    mov qword ptr [rip + g_root_node], rax
    mov qword ptr [rip + g_fn_count], rax
    mov qword ptr [rip + g_var_count], rax
    mov qword ptr [rip + g_vmeta_count], rax
    mov qword ptr [rip + g_scope_depth], rax
    mov qword ptr [rip + g_code_len], rax
    mov qword ptr [rip + g_rodata_len], rax
    mov qword ptr [rip + g_bss_size], rax
    mov qword ptr [rip + g_out_len], rax
    mov qword ptr [rip + g_str_pool_len], rax
    mov qword ptr [rip + g_patch_count], rax
    mov qword ptr [rip + g_err_count], rax
    mov qword ptr [rip + g_limit_msg], rax
    mov qword ptr [rip + g_libc_used], rax
    mov qword ptr [rip + g_libc_ssl], rax
    mov qword ptr [rip + g_recv_used], rax
    mov qword ptr [rip + g_used_helpers], rax
    mov qword ptr [rip + g_used_helpers2], rax
    mov qword ptr [rip + g_os_used], rax
    mov qword ptr [rip + g_cur_fn_tok], rax
    mov qword ptr [rip + g_enum_count], rax
    mov qword ptr [rip + g_fntype_count], rax
    mov qword ptr [rip + g_capture_count], rax
    mov qword ptr [rip + g_evar_count], rax
    mov qword ptr [rip + g_struct_count], rax
    mov qword ptr [rip + g_sfield_count], rax
    mov qword ptr [rip + g_result_count], rax
    mov qword ptr [rip + g_mod_count], rax
    mov qword ptr [rip + g_imp_count], rax
    mov qword ptr [rip + g_cur_mod], rax
    mov qword ptr [rip + g_trait_count], rax
    mov qword ptr [rip + g_trait_meth_cnt], rax
    mov qword ptr [rip + g_gfn_bound_cnt], rax
    mov qword ptr [rip + g_gstruct_count], rax
    mov qword ptr [rip + g_call_targ_cnt], rax
    mov qword ptr [rip + g_lsp_diag_cnt], rax
    # In LSP mode, reset per-document @singleCore state between analyses
    cmp qword ptr [rip + g_lsp_mode], 0
    je 1f
    mov qword ptr [rip + g_single_core], rax
1:  # Rotate g_fns across 1024 64-byte slots so sema_find_fn invalidates its cached table (#292)
    mov rcx, qword ptr [rip + g_fns_raw]
    test rcx, rcx
    jz 2f
    mov rdx, qword ptr [rip + g_fns_gen]
    inc rdx
    and edx, 1023
    mov qword ptr [rip + g_fns_gen], rdx
    shl rdx, FN_SHIFT
    add rcx, rdx
    mov qword ptr [rip + g_fns], rcx
2:  ret

# arena_release_after_sema() - release dead sema symbol table pages immediately
.global arena_release_after_sema
arena_release_after_sema:
    cmp qword ptr [rip + g_test_fn_idx], -1
    jne 1f
    mov rdi, qword ptr [rip + g_vars]
    mov rsi, qword ptr [rip + g_var_count]
    shl rsi, VAR_SHIFT
    call sys_release_mem
1:  ret

# arena_release_after_codegen() - release dead frontend/AST/token/patch pages before binary emission
.global arena_release_after_codegen
arena_release_after_codegen:
    cmp qword ptr [rip + g_test_fn_idx], -1
    jne 1f
    mov rdi, qword ptr [rip + g_src_buf]
    mov rsi, qword ptr [rip + g_src_len]
    call sys_release_mem
    mov rdi, qword ptr [rip + g_toks]
    mov rsi, qword ptr [rip + g_tok_count]
    shl rsi, TOK_SHIFT
    call sys_release_mem
    mov rdi, qword ptr [rip + g_nodes]
    mov rsi, qword ptr [rip + g_node_count]
    shl rsi, NODE_SHIFT
    call sys_release_mem
    mov rdi, qword ptr [rip + g_var_meta]
    mov rsi, qword ptr [rip + g_vmeta_count]
    shl rsi, 2
    call sys_release_mem
    mov rdi, qword ptr [rip + g_var_meta]
    add rdi, VMETA_IMM_OFF
    mov rsi, qword ptr [rip + g_vmeta_count]
    call sys_release_mem
    mov rdi, qword ptr [rip + g_str_pool]
    mov rsi, qword ptr [rip + g_str_pool_len]
    call sys_release_mem
    mov rdi, qword ptr [rip + g_patches]
    mov rsi, qword ptr [rip + g_patch_count]
    shl rsi, PATCH_SHIFT
    call sys_release_mem
1:  ret

# ty_sret_size(edi=type) -> eax: caller-owned result slot size.
# Both hosted backends align array slots to 8 bytes. Keep arrays distinct
# from ordinary aggregates for element initialization and slice conversion.
.global ty_sret_size
ty_sret_size:
    movzx ecx, dil
    cmp ecx, TY_ARRAY_BASE
    jb ty_agg_size
    cmp ecx, TY_ARRAY_BASE + 16
    jae ty_agg_size
    and ecx, 15
    lea rax, [rip + g_ty_size]
    movzx eax, byte ptr [rax + rcx]
    shr edi, 16
    imul eax, edi
    add eax, 7
    and eax, -8
    ret

# ty_agg_size(edi=type or vmeta) -> eax: inline byte size (multiple of 8) for optionals,
# Results, structs & data-carrying enums; 0 for scalars, unit enums, slices, arrays, and VMETA_BYREF params.
.global ty_agg_size
ty_agg_size:
    test edi, VMETA_BYREF | TY_FUTURE_FLAG
    jnz .Ltas_zero
    movzx ecx, dil
    cmp ecx, TY_SB
    jb .Ltas_zero
    cmp ecx, TY_SLICE_BASE
    jb .Ltas_vec
    cmp ecx, TY_OPT_BASE
    jb .Ltas_zero
    cmp ecx, TY_NULL
    jae .Ltas_zero
    cmp ecx, TY_RES_BASE
    jb .Ltas_opt
    cmp ecx, TY_STRUCT_BASE
    jb .Ltas_res
    cmp ecx, TY_FN_BASE
    jae .Ltas_opt                           # closure/fn value = 16 bytes { fn_ptr, env_ptr }
    cmp ecx, TY_ENUM_BASE
    jae .Ltas_enum
    sub ecx, TY_STRUCT_BASE
    cmp rcx, qword ptr [rip + g_struct_count]
    jae .Ltas_zero
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    mov eax, dword ptr [rax + rcx + STRUCT_OFF_SIZE]
    add eax, 7
    and eax, -8
    test eax, eax
    jnz 1f
    mov eax, 8
1:  ret
.Ltas_vec:
    mov eax, 24
    ret
.Ltas_opt:
    cmp ecx, TY_OPT_AGG
    jne .Ltas_opt16
    mov edi, edi
    shr edi, 16
    test edi, edi
    jz .Ltas_opt16
    call ty_agg_size
    test eax, eax
    jnz 1f
    mov eax, 8                              # unit enum optional: 8 + 8 = 16
1:  add eax, 15
    and eax, -8                             # align(8 + agg_sz, 8)
    ret
.Ltas_opt16:
    mov eax, 16
    ret
.Ltas_res:
    sub ecx, TY_RES_BASE
    cmp rcx, qword ptr [rip + g_result_count]
    jae .Ltas_zero
    shl rcx, RES_SHIFT
    lea rax, [rip + g_results]
    mov eax, dword ptr [rax + rcx + RES_OFF_SIZE]
    ret
.Ltas_enum:
    sub ecx, TY_ENUM_BASE
    cmp rcx, qword ptr [rip + g_enum_count]
    jae .Ltas_zero
    shl rcx, ENUM_SHIFT
    lea rax, [rip + g_enums]
    mov eax, dword ptr [rax + rcx + ENUM_OFF_MAX_FIELDS]
    test eax, eax
    jz .Ltas_zero
    inc eax
    shl eax, 3
    ret
.Ltas_zero:
    xor eax, eax
    ret

# result_intern(edi=ok_ty, esi=err_ty) -> eax (TY_RES_BASE + rid, or -1 if full)
.global result_intern
result_intern:
    push rbx
    push r12
    push r13
    mov r12d, edi
    mov r13d, esi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_result_count]
    jae 2f
    mov rax, rbx
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    cmp dword ptr [rcx + rax + RES_OFF_OK_TY], r12d
    jne 3f
    cmp dword ptr [rcx + rax + RES_OFF_ERR_TY], r13d
    je 4f
3:  inc rbx
    jmp 1b
4:  lea eax, [ebx + TY_RES_BASE]
    jmp 9f
2:  cmp rbx, RES_MAX
    jae 7f
    inc qword ptr [rip + g_result_count]
    mov edi, r12d
    call ty_agg_size
    mov edx, eax
    cmp edx, 8
    jae 5f
    mov edx, 8
5:  push rdx
    mov edi, r13d
    call ty_agg_size
    pop rdx
    cmp eax, edx
    jbe 6f
    mov edx, eax
6:  mov rax, rbx
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    mov dword ptr [rcx + rax + RES_OFF_OK_TY], r12d
    mov dword ptr [rcx + rax + RES_OFF_ERR_TY], r13d
    mov dword ptr [rcx + rax + RES_OFF_PAY_SZ], edx
    add edx, 8
    mov dword ptr [rcx + rax + RES_OFF_SIZE], edx
    lea eax, [ebx + TY_RES_BASE]
    jmp 9f
7:  lea rax, [rip + .Lar_res_full]
    mov qword ptr [rip + g_limit_msg], rax
    mov eax, -1
9:  pop r13
    pop r12
    pop rbx
    ret

# fntype_intern(edi=nparams(0..4), esi=ret_ty(u32), rdx=ptypes_u32_ptr) -> eax (TY_FN_BASE + fid, or -1)
.global fntype_intern
fntype_intern:
    push rbx
    push r12
    push r13
    push r14
    mov r12d, edi
    mov r13d, esi
    mov r14, rdx
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_fntype_count]
    jae 2f
    mov rax, rbx
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rcx, rax
    cmp dword ptr [rcx + FNTYPE_OFF_NPARAMS], r12d; jne 3f
    cmp dword ptr [rcx + FNTYPE_OFF_RET], r13d; jne 3f
    xor r8d, r8d
11: cmp r8d, r12d; jae 4f
    mov eax, dword ptr [rcx + FNTYPE_OFF_PTYPES + r8 * 4]
    cmp eax, dword ptr [r14 + r8 * 4]; jne 3f
    inc r8d
    jmp 11b
3:  inc rbx
    jmp 1b
4:  lea eax, [ebx + TY_FN_BASE]
    jmp 9f
2:  cmp rbx, FNTYPE_MAX
    jb 7f
    lea rax, [rip + .Lar_fnty_full]
    mov qword ptr [rip + g_limit_msg], rax
    jmp 8f
7:  inc qword ptr [rip + g_fntype_count]
    mov rax, rbx
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rcx, rax
    mov dword ptr [rcx + FNTYPE_OFF_NPARAMS], r12d
    mov dword ptr [rcx + FNTYPE_OFF_RET], r13d
    xor r9d, r9d                            # has_tparam bitmask
    test r13d, TY_TPARAM_FLAG
    jz 20f
    mov r9d, 1
20: cmp r13d, TY_FN_BASE; jb 201f
    cmp r13d, TY_NULL; jae 201f
    mov eax, r13d; sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT
    lea r10, [rip + g_fntypes]
    or r9d, dword ptr [r10 + rax + FNTYPE_OFF_FLAGS]
201: xor r8d, r8d
21: cmp r8d, r12d; jae 22f
    mov eax, dword ptr [r14 + r8 * 4]
    mov dword ptr [rcx + FNTYPE_OFF_PTYPES + r8 * 4], eax
    test eax, TY_TPARAM_FLAG
    jz 211f
    mov r9d, 1
211: cmp eax, TY_FN_BASE; jb 212f
    cmp eax, TY_NULL; jae 212f
    sub eax, TY_FN_BASE; shl rax, FNTYPE_SHIFT
    lea r10, [rip + g_fntypes]
    or r9d, dword ptr [r10 + rax + FNTYPE_OFF_FLAGS]
212: inc r8d
    jmp 21b
22: mov dword ptr [rcx + FNTYPE_OFF_FLAGS], r9d
    lea eax, [ebx + TY_FN_BASE]
    jmp 9f
8:  mov eax, -1
9:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# ty_opt_inner(edi=type) -> eax (inner type T if optional T?, else 0)
.global ty_opt_inner
ty_opt_inner:
    movzx eax, dil
    cmp eax, TY_OPT_AGG
    jne 1f
    mov eax, edi
    shr eax, 16
    ret
1:  cmp eax, TY_OPT_BASE
    jb 2f
    cmp eax, TY_RES_BASE
    jae 2f
    sub eax, TY_OPT_BASE
    ret
2:  xor eax, eax
    ret

# ty_make_opt(edi=inner_ty) -> eax (optional type T?)
.global ty_make_opt
ty_make_opt:
    cmp edi, TY_F64
    ja 1f
    lea eax, [rdi + TY_OPT_BASE]
    ret
1:  mov eax, edi
    shl eax, 16
    or eax, TY_OPT_AGG
    ret

# ty_vec_elem(edi=type) -> eax (element type T if Vec<T>, else 0)
.global ty_vec_elem
ty_vec_elem:
    movzx eax, dil
    cmp eax, TY_VEC_AGG
    jne 1f
    mov eax, edi
    shr eax, 16
    ret
1:  cmp eax, TY_VEC_BASE + 1
    jb 2f
    cmp eax, TY_MAP
    jae 2f
    sub eax, TY_VEC_BASE
    ret
2:  xor eax, eax
    ret

# ty_make_vec(edi=elem_ty) -> eax (Vec<T> type)
.global ty_make_vec
ty_make_vec:
    cmp edi, TY_F64
    ja 1f
    lea eax, [rdi + TY_VEC_BASE]
    ret
1:  mov eax, edi
    shl eax, 16
    or eax, TY_VEC_AGG
    ret

# ty_elem_stride(edi=elem_ty) -> eax: element byte size in Vec<T> (1..N)
.global ty_elem_stride
ty_elem_stride:
    cmp edi, TY_F64
    ja 1f
    lea rcx, [rip + g_ty_size]
    movzx eax, byte ptr [rcx + rdi]
    ret
1:  call ty_exact_size
    test eax, eax
    jnz 2f
    mov eax, 8                              # unit enum = 8-byte scalar
2:  ret

# enum_find(rdi=ptr, rsi=len) -> eax (enum_id 0..31 [ENUM_MAX - 1], or -1)
.global enum_find
enum_find:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_enum_count]
    jae 2f
    mov rax, rbx
    shl rax, ENUM_SHIFT
    lea rcx, [rip + g_enums]
    mov ecx, dword ptr [rcx + rax + ENUM_OFF_NAME_LEN]
    cmp r13d, ecx
    jne 10f
    lea r8, [rip + g_enums]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + ENUM_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz 3f
10: inc rbx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r13
    pop r12
    pop rbx
    ret

# enum_find_variant(edi=enum_id, rsi=ptr, rdx=len) -> eax (ev_idx in g_evars, or -1)
.global enum_find_variant
enum_find_variant:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    mov eax, edi
    shl rax, ENUM_SHIFT
    lea rcx, [rip + g_enums]
    mov ebx, dword ptr [rcx + rax + ENUM_OFF_VSTART]
    mov r14d, dword ptr [rcx + rax + ENUM_OFF_VCOUNT]
    add r14d, ebx
1:  cmp ebx, r14d
    jae 2f
    mov rax, rbx
    shl rax, EVAR_SHIFT
    lea r8, [rip + g_evars]
    mov ecx, dword ptr [r8 + rax + EVAR_OFF_NAME_LEN]
    cmp r13d, ecx
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + EVAR_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz 3f
10: inc ebx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# struct_find(rdi=ptr, rsi=len) -> eax (struct_id 0..63, or -1)
.global struct_find
struct_find:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
1:  cmp rbx, qword ptr [rip + g_struct_count]
    jae 2f
    mov rax, rbx
    shl rax, STRUCT_SHIFT
    lea r8, [rip + g_structs]
    mov ecx, dword ptr [r8 + rax + STRUCT_OFF_NAME_LEN]
    cmp r13d, ecx
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + STRUCT_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz 3f
10: inc rbx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r13
    pop r12
    pop rbx
    ret

# struct_find_field(edi=struct_id, rsi=ptr, rdx=len) -> eax (sfield_idx in g_sfields, or -1)
.global struct_find_field
struct_find_field:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rsi
    mov r13, rdx
    mov eax, edi
    shl rax, STRUCT_SHIFT
    lea rcx, [rip + g_structs]
    mov ebx, dword ptr [rcx + rax + STRUCT_OFF_FSTART]
    mov r14d, dword ptr [rcx + rax + STRUCT_OFF_FCOUNT]
    add r14d, ebx
1:  cmp ebx, r14d
    jae 2f
    mov rax, rbx
    shl rax, SFIELD_SHIFT
    lea r8, [rip + g_sfields]
    mov ecx, dword ptr [r8 + rax + SFIELD_OFF_NAME_LEN]
    cmp r13d, ecx
    jne 10f
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [r8 + rax + SFIELD_OFF_NAME_PTR]
    call slice_eq
    test eax, eax
    jnz 3f
10: inc ebx
    jmp 1b
3:  mov eax, ebx
    jmp 4f
2:  mov eax, -1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# ty_exact_size(edi=type) -> eax: exact byte size for structs/enums/optionals/results
.global ty_exact_size
ty_exact_size:
    test edi, VMETA_BYREF
    jnz 2f
    movzx ecx, dil
    cmp ecx, TY_OPT_BASE
    jb 2f
    cmp ecx, TY_NULL
    jae 2f
    cmp ecx, TY_STRUCT_BASE
    jb ty_agg_size
    cmp ecx, TY_ENUM_BASE
    jae ty_agg_size
    sub ecx, TY_STRUCT_BASE
    cmp rcx, qword ptr [rip + g_struct_count]
    jae 2f
    shl rcx, STRUCT_SHIFT
    lea rax, [rip + g_structs]
    mov eax, dword ptr [rax + rcx + STRUCT_OFF_SIZE]
    ret
2:  xor eax, eax
    ret

# node_alloc(rdi=kind, rsi=tok_idx) -> rax (new node idx), rdx (node ptr)
.global node_alloc
node_alloc:
    mov rax, qword ptr [rip + g_node_count]
    mov rcx, rax
    inc rcx
    cmp rcx, NODE_MAX
    ja .Lna_full
    mov qword ptr [rip + g_node_count], rcx

    mov rdx, rax
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]

    # Zero-initialize 64 bytes (8 qwords)
    xor r8d, r8d
    mov qword ptr [rdx + 0], r8
    mov qword ptr [rdx + 8], r8
    mov qword ptr [rdx + 16], r8
    mov qword ptr [rdx + 24], r8
    mov qword ptr [rdx + 32], r8
    mov qword ptr [rdx + 40], r8
    mov qword ptr [rdx + 48], r8
    mov qword ptr [rdx + 56], r8

    mov dword ptr [rdx + NODE_OFF_KIND], edi
    mov dword ptr [rdx + NODE_OFF_TOK], esi
    mov dword ptr [rdx + NODE_OFF_TYPE], TY_UNKNOWN
    mov dword ptr [rdx + NODE_OFF_NEXT], -1
    mov dword ptr [rdx + NODE_OFF_SYM], -1
    ret

.Lna_full:
    jmp fatal_too_large

# fatal_too_large(): a table with a fixed size is full. There is no way to go on.
.global fatal_too_large
fatal_too_large:
    mov edi, TEXT_ERR_TOO_LARGE
    call text_get
    mov rsi, rax
# fatal_error(rsi=message)
.global fatal_error
fatal_error:
    mov edi, STDERR_FD
    call write_cstr
    mov edi, 1
    call sys_exit
.Lar_res_full:  .asciz "too many different Result types (the limit is 32)"
.Lar_fnty_full: .asciz "too many different function types (the limit is 30)"
.p2align 4

# str_pool_alloc(rdi=len) -> rax (ptr into g_str_pool)
.global str_pool_alloc
str_pool_alloc:
    mov rcx, qword ptr [rip + g_str_pool_len]
    mov rax, qword ptr [rip + g_str_pool]
    add rax, rcx
    add rcx, rdi
    inc rcx                 # keep space for trailing NUL
    mov qword ptr [rip + g_str_pool_len], rcx
    ret

# patch_add(edi=code_off, esi=kind, edx=target_idx, ecx=extra)
.global patch_add_plain
patch_add_plain:                            # extra = 0
    xor ecx, ecx
.global patch_add
patch_add:
    mov rax, qword ptr [rip + g_patch_count]
    mov r8, rax
    inc r8
    cmp r8, PATCH_MAX
    ja .Lna_full
    mov qword ptr [rip + g_patch_count], r8

    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov dword ptr [rax + PATCH_OFF_CODE], edi
    mov dword ptr [rax + PATCH_OFF_KIND], esi
    mov dword ptr [rax + PATCH_OFF_TARGET], edx
    mov dword ptr [rax + PATCH_OFF_EXTRA], ecx
    ret

.if HOST_ARM64 == 0
# switch_REG(rcx=table, the caller's rcx on the stack), see SWITCH_SMALL in defs.inc: change the
# return address if a case fits.
.macro SWITCH_ROUTINE name, source, base
.global \name
\name:
    push rax
    push rdx
    mov edx, \source
    sub edx, \base
    jmp switch_find
.endm
SWITCH_ROUTINE switch_eax, eax, 0
SWITCH_ROUTINE switch_ebx, ebx, 0
SWITCH_ROUTINE switch_builtin_ebx, ebx, (BUILTIN_PRINT & ~0xFFF)
SWITCH_ROUTINE switch_builtin_ecx, "dword ptr [rsp + 24]", (BUILTIN_PRINT & ~0xFFF)
SWITCH_ROUTINE switch_builtin_edx, edx, (BUILTIN_PRINT & ~0xFFF)
switch_find:
    cmp edx, 0xFFF
    ja 2f
    shl edx, 20
1:  mov eax, dword ptr [rcx]
    add rcx, 4
    test eax, eax
    jz 2f
    sub eax, edx
    cmp eax, 0x100000
    jae 1b
    sub rax, 0x80000
    add qword ptr [rsp + 16], rax
2:  pop rdx
    pop rax
    mov rcx, qword ptr [rsp + 8]
    ret 8
.endif

# text_err(edi=TEXT_*): print a text to stderr
.global text_err
text_err:
    call text_get
    mov rsi, rax
    mov edi, STDERR_FD
    jmp write_cstr

# text_get(edi=TEXT_*) -> rax=a text of compiler/texts, with a 0 at the end
.global text_get
text_get:
    push rbx
    mov ebx, edi
    lea rsi, [rip + text_buf]
    cmp byte ptr [rsi], 0
    jne 1f
    lea rdi, [rip + text_blob]
    call lz_unpack
1:  lea rax, [rip + text_buf]
2:  dec ebx
    js 4f
3:  inc rax
    cmp byte ptr [rax - 1], 0
    jne 3b
    jmp 2b
4:  pop rbx
    ret

SEC_RODATA
text_blob:
.include "compiler/common/texts.lz.inc"
SEC_BSS
text_buf:       .zero TEXT_BYTES
SEC_TEXT

# emit_words(rdi=32-bit words, 0 at the end): append them to the code. See WORDS in defs.inc.
.global emit_words
emit_words:
    mov rcx, qword ptr [rip + g_code_buf]
    add rcx, qword ptr [rip + g_code_len]
1:  mov eax, dword ptr [rdi]
    add rdi, 4
    test eax, eax
    jz 2f
    mov dword ptr [rcx], eax
    add rcx, 4
    jmp 1b
2:  sub rcx, qword ptr [rip + g_code_buf]
    mov qword ptr [rip + g_code_len], rcx
    ret

# emit_word(edi): append 4 bytes
.global emit_word
emit_word:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rax], edi
    add rax, 4
    mov qword ptr [rip + g_code_len], rax
    ret

# emit_word_pair(rdi): append 8 bytes
.global emit_word_pair
emit_word_pair:
    mov rax, qword ptr [rip + g_code_len]
    mov rcx, qword ptr [rip + g_code_buf]
    mov qword ptr [rcx + rax], rdi
    add rax, 8
    mov qword ptr [rip + g_code_len], rax
    ret

# emit_lz_code(rdi=src): decode a blob packed by tools/huff_lz.py, where the format is
# described, into g_code_buf + g_code_len.
# r8 = next input, rbx = unread bits from the top, ebp = how many, r12 = bytes written,
# r13 = their start, r14 = the size, r15d = 3 for ARM64 code and 0 for x86-64,
# r11d = last distance
.equ LZ_SYMBOLS, 280
.equ LZ_SLOTS,   36
.equ LZ_REPEAT,  34
.equ LZ_BITS,    12                         # longest code; each table has 2^12 entries

SEC_BSS
.p2align 3
lz_lengths:     .zero LZ_SYMBOLS + 280
lz_tables:      .zero 5 << (LZ_BITS + 1)    # symbol * 16 + code length; the last one: distances

SEC_TEXT
.macro LZ_REFILL
    mov rax, qword ptr [r8]
    bswap rax
    mov ecx, ebp
    shr rax, cl
    or rbx, rax
    mov eax, 63
    sub eax, ebp
    shr eax, 3
    add r8, rax
    or ebp, 56
.endm
# Drop the ecx bits at the top
.macro LZ_DROP
    shl rbx, cl
    sub ebp, ecx
.endm

.global emit_lz_code
emit_lz_code:
    mov rsi, qword ptr [rip + g_code_buf]
    add rsi, qword ptr [rip + g_code_len]
    mov eax, dword ptr [rdi]
    and eax, 0x7FFFFFFF
    add qword ptr [rip + g_code_len], rax
# lz_unpack(rdi=src, rsi=destination)
lz_unpack:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov r14d, dword ptr [rdi]
    lea r8, [rdi + 4]
    xor ebx, ebx
    xor ebp, ebp
    mov r15d, r14d
    sar r15d, 31
    and r15d, 3
    and r14d, 0x7FFFFFFF
    mov r13, rsi

    lea r12, [rip + lz_tables]
    lea r11d, [r15 + 1]                     # tables of LZ_SYMBOLS
1:  mov r10d, LZ_SYMBOLS
    call lz_read_table
    add r12, 2 << LZ_BITS
    dec r11d
    jnz 1b
    lea r12, [rip + lz_tables + (4 * 2 << LZ_BITS)]
    mov r10d, LZ_SLOTS
    call lz_read_table

    lea r9, [rip + lz_tables]
    xor r12d, r12d
.Lelz_loop:
    cmp r12, r14
    jae .Lelz_done
    LZ_REFILL
    mov ecx, r12d
    and ecx, r15d
    shl ecx, LZ_BITS
    mov rax, rbx
    shr rax, 64 - LZ_BITS
    add eax, ecx
    movzx eax, word ptr [r9 + rax * 2]
    mov ecx, eax
    and ecx, 15
    LZ_DROP
    shr eax, 4
    cmp eax, 256
    jae .Lelz_match
    mov byte ptr [r13 + r12], al
    inc r12
    jmp .Lelz_loop
.Lelz_match:
    sub eax, 256
    call lz_number
    mov ecx, r15d
    and ecx, 1
    lea r10d, [rax + rcx + 2]               # length; ARM64 code starts at 3
    mov rax, rbx
    shr rax, 64 - LZ_BITS
    movzx eax, word ptr [r9 + rax * 2 + (4 * 2 << LZ_BITS)]
    mov ecx, eax
    and ecx, 15
    LZ_DROP
    shr eax, 4
    cmp eax, LZ_REPEAT
    je 1f
    call lz_number
    lea r11d, [rax + 1]
    test r15d, r15d
    jz 1f
    shl r11d, 2
1:  lea rdi, [r13 + r12]
    mov rsi, rdi
    sub rsi, r11
    add r12, r10
2:  movzx eax, byte ptr [rsi]
    inc rsi
    mov byte ptr [rdi], al
    inc rdi
    dec r10d
    jnz 2b
    jmp .Lelz_loop
.Lelz_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# eax = slot -> eax = number. Clobbers rcx, rdx.
lz_number:
    cmp eax, 4
    jb 1f
    mov edx, eax
    and edx, 1
    or edx, 2
    shr eax, 1
    lea ecx, [rax - 1]                      # bits that follow
    shl edx, cl
    mov rax, rbx
    LZ_DROP
    neg ecx                                 # the shift counts modulo 64
    shr rax, cl
    add eax, edx
1:  ret

# Code lengths of r10d symbols -> table at r12. Clobbers rax, rcx, rdx, rdi, rsi, r9.
lz_read_table:
    lea rsi, [rip + lz_lengths]
    xor r9d, r9d                            # symbols read
1:  LZ_REFILL
    mov rdx, rbx
    shr rdx, 60
    mov ecx, 4
    LZ_DROP
    mov edi, 1
    cmp edx, 13
    jb 3f
    mov rdi, rbx
    cmp edx, 15
    je 2f
    shr rdi, 60
    LZ_DROP
    add edi, 2
    cmp edx, 14
    mov edx, 0
    jne 3f
    movzx edx, byte ptr [rsi + r9 - 1]
    jmp 3f
2:  shr rdi, 56
    mov ecx, 8
    LZ_DROP
    add edi, 18
    xor edx, edx
3:  mov byte ptr [rsi + r9], dl
    inc r9d
    dec edi
    jnz 3b
    cmp r9d, r10d
    jb 1b

    # A code of n bits has 2^(12 - n) entries. Shorter codes come first, then lower symbols.
    mov rdi, r12
    mov edx, 1                              # n
4:  xor r9d, r9d
5:  movzx eax, byte ptr [rsi + r9]
    cmp eax, edx
    jne 7f
    mov ecx, LZ_BITS
    sub ecx, edx
    mov eax, 1
    shl eax, cl
    mov ecx, eax
    mov eax, r9d
    shl eax, 4
    or eax, edx
6:  mov word ptr [rdi], ax
    add rdi, 2
    dec ecx
    jnz 6b
7:  inc r9d
    cmp r9d, r10d
    jb 5b
    inc edx
    cmp edx, LZ_BITS
    jbe 4b
    ret
