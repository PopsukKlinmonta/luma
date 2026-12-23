# compiler/common/arena.s - Flat mmap Arenas & Global Compiler State
.intel_syntax noprefix
.include "compiler/common/defs.inc"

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
.global g_helper_offs
g_helper_offs:  .space 256  # 32 x qword code offsets for emitted helpers
.global g_cur_fn_tok
g_cur_fn_tok:   .quad 0     # token idx of current enclosing function (for 'used by:' diagnostics)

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
    mov qword ptr [rip + g_cur_fn_tok], rax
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
