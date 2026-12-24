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
.global g_target
g_target:       .quad 0
.global g_single_core
g_single_core:  .quad 0
.global g_cpu_count
g_cpu_count:    .quad 0
.global g_release
g_release:      .quad 0
.global g_no_ovf_checks
g_no_ovf_checks: .quad 0
.global g_used_helpers
g_used_helpers: .quad 0
.global g_used_helpers2
g_used_helpers2:.quad 0
.global g_os_used
g_os_used:      .quad 0     # 1 when os.argc/arg/env/exec is referenced (saves argv/envp at _start)
.global g_helper_offs
g_helper_offs:  .space 1024 # 128 x qword code offsets for emitted helpers
.global g_cur_fn_tok
g_cur_fn_tok:   .quad 0     # token idx of current enclosing function (for 'used by:' diagnostics)

.global g_enums
g_enums:        .space ENUM_MAX * ENUM_SIZE
.global g_enum_count
g_enum_count:   .quad 0
.global g_evars
g_evars:        .space EVAR_MAX * EVAR_SIZE
.global g_evar_count
g_evar_count:   .quad 0
.global g_structs
g_structs:      .space STRUCT_MAX * STRUCT_SIZE
.global g_struct_count
g_struct_count: .quad 0
.global g_sfields
g_sfields:      .space SFIELD_MAX * SFIELD_SIZE
.global g_sfield_count
g_sfield_count: .quad 0
.global g_results
g_results:      .space RES_MAX * RES_SIZE
.global g_result_count
g_result_count: .quad 0

SEC_TEXT

# arena_init() -> rax (0 ok, -1 err)
.global arena_init
arena_init:
    mov rdi, SRC_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_src_buf], rax

    mov rdi, TOK_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_toks], rax

    mov rdi, NODE_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_nodes], rax

    mov rdi, FN_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_fns], rax

    mov rdi, VAR_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_vars], rax

    mov rdi, CODE_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_code_buf], rax

    mov rdi, RODATA_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_rodata_buf], rax

    mov rdi, OUT_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_out_buf], rax

    mov rdi, STR_POOL_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_str_pool], rax

    mov rdi, PATCH_BUF_CAP
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_patches], rax

    mov rdi, VMETA_CAP * 2
    call sys_mmap_anon
    test rax, rax
    js .Lai_fail
    mov qword ptr [rip + g_var_meta], rax

    xor eax, eax
    ret
.Lai_fail:
    mov rax, -1
    ret

# arena_reset() - resets per-compilation counters for instant reuse
.global arena_reset
arena_reset:
    xor eax, eax
    mov qword ptr [rip + g_src_len], rax
    mov qword ptr [rip + g_tok_count], rax
    mov qword ptr [rip + g_node_count], rax
    mov qword ptr [rip + g_root_node], rax
    mov qword ptr [rip + g_fn_count], rax
    mov qword ptr [rip + g_var_count], rax
    mov qword ptr [rip + g_scope_depth], rax
    mov qword ptr [rip + g_code_len], rax
    mov qword ptr [rip + g_rodata_len], rax
    mov qword ptr [rip + g_out_len], rax
    mov qword ptr [rip + g_str_pool_len], rax
    mov qword ptr [rip + g_patch_count], rax
    mov qword ptr [rip + g_err_count], rax
    mov qword ptr [rip + g_used_helpers], rax
    mov qword ptr [rip + g_os_used], rax
    mov qword ptr [rip + g_cur_fn_tok], rax
    mov qword ptr [rip + g_enum_count], rax
    mov qword ptr [rip + g_evar_count], rax
    mov qword ptr [rip + g_struct_count], rax
    mov qword ptr [rip + g_sfield_count], rax
    mov qword ptr [rip + g_result_count], rax
    ret

# ty_agg_size(edi=type or vmeta) -> eax: inline byte size (multiple of 8) for optionals,
# Results, structs & data-carrying enums; 0 for scalars, unit enums, slices, arrays, and VMETA_BYREF params.
.global ty_agg_size
ty_agg_size:
    test edi, VMETA_BYREF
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
    jae 8f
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
8:  mov eax, -1
9:  pop r13
    pop r12
    pop rbx
    ret

# enum_find(rdi=ptr, rsi=len) -> eax (enum_id 0..61, or -1)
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
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + rax + ENUM_OFF_NAME_PTR]
    mov ecx, dword ptr [rcx + rax + ENUM_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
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
    lea rcx, [rip + g_evars]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + rax + EVAR_OFF_NAME_PTR]
    mov ecx, dword ptr [rcx + rax + EVAR_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz 3f
    inc ebx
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
    lea rcx, [rip + g_structs]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + rax + STRUCT_OFF_NAME_PTR]
    mov ecx, dword ptr [rcx + rax + STRUCT_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz 3f
    inc rbx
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
    lea rcx, [rip + g_sfields]
    mov rdi, r12
    mov rsi, r13
    mov rdx, qword ptr [rcx + rax + SFIELD_OFF_NAME_PTR]
    mov ecx, dword ptr [rcx + rax + SFIELD_OFF_NAME_LEN]
    call slice_eq
    test eax, eax
    jnz 3f
    inc ebx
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
.global patch_add
patch_add:
    mov rax, qword ptr [rip + g_patch_count]
    mov r8, rax
    inc r8
    mov qword ptr [rip + g_patch_count], r8

    shl rax, PATCH_SHIFT
    add rax, qword ptr [rip + g_patches]
    mov dword ptr [rax + PATCH_OFF_CODE], edi
    mov dword ptr [rax + PATCH_OFF_KIND], esi
    mov dword ptr [rax + PATCH_OFF_TARGET], edx
    mov dword ptr [rax + PATCH_OFF_EXTRA], ecx
    ret
