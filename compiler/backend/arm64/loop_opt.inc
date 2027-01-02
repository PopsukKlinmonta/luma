# compiler/backend/arm64/loop_opt.inc - Advanced ARM64 Loop, SIMD & Algorithmic Optimizations
# Included by compiler/backend/arm64/codegen.s after turbo_opt.inc.

SEC_BSS
.p2align 3
# Active constant-bound `for (const i of lo..hi)` stack for static BCE & range proofs (up to 8 nested)
a64_fr_depth:       .quad 0
a64_fr_iv:          .space 8 * 4            # i32 loop var_id
a64_fr_lo:          .space 8 * 8            # i64 inclusive lower bound
a64_fr_hi:          .space 8 * 8            # i64 inclusive upper bound

# Loop-invariant 64-bit constant hoisting table (x16, x17, and x7 when no NODE_IF!)
a64_hc_cnt:         .quad 0                 # 0..3 active hoisted constants
a64_hc_val:         .space 3 * 8            # u64 constant values
a64_hc_reg:         .space 3 * 4            # u32 ARM64 reg (16, 17, 7)

SEC_TEXT

# ============================================================================
# 1. Constant-Bound Range Loop Stack + Static Fixed-Array BCE Helper
# ============================================================================

# a64_fr_push(edi=var_id, rsi=lo_incl, rdx=hi_incl)
a64_fr_push:
    mov rax, qword ptr [rip + a64_fr_depth]
    cmp rax, 8; jae 9f
    lea rcx, [rip + a64_fr_iv]; mov dword ptr [rcx + rax * 4], edi
    lea rcx, [rip + a64_fr_lo]; mov qword ptr [rcx + rax * 8], rsi
    lea rcx, [rip + a64_fr_hi]; mov qword ptr [rcx + rax * 8], rdx
    inc rax
    mov qword ptr [rip + a64_fr_depth], rax
9:  ret

a64_fr_pop:
    mov rax, qword ptr [rip + a64_fr_depth]
    test rax, rax; jz 9f
    dec rax
    mov qword ptr [rip + a64_fr_depth], rax
9:  ret

# a64_fr_lookup(edi=var_id) -> eax=1 if found (rsi=lo, rdx=hi), else eax=0
a64_fr_lookup:
    mov rcx, qword ptr [rip + a64_fr_depth]
1:  test rcx, rcx; jz 0f
    dec rcx
    lea r8, [rip + a64_fr_iv]
    cmp dword ptr [r8 + rcx * 4], edi
    jne 1b
    lea r8, [rip + a64_fr_lo]; mov rsi, qword ptr [r8 + rcx * 8]
    lea r8, [rip + a64_fr_hi]; mov rdx, qword ptr [r8 + rcx * 8]
    mov eax, 1
    ret
0:  xor eax, eax
    ret

# a64_idx_proven_in_bounds(rdi=idx_node_idx, rsi=arr_len) -> eax=1 if 0 <= idx < arr_len statically!
a64_idx_proven_in_bounds:
    cmp rdi, -1; je .Lib_no
    test rsi, rsi; jle .Lib_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]

    # Case 1: constant integer 0 <= K < arr_len
    cmp ecx, NODE_INT; jne .Lib_chk_id
    mov rdx, qword ptr [rax + NODE_OFF_A]
    test rdx, rdx; js .Lib_no
    cmp rdx, rsi; jge .Lib_no
    mov eax, 1; ret

.Lib_chk_id:
    # Case 2: active constant-bound loop variable i with 0 <= lo && hi < arr_len
    cmp ecx, NODE_IDENT; jne .Lib_chk_bin
    push rsi
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call a64_fr_lookup                      # eax=1, rsi=lo, rdx=hi
    pop r8                                  # r8 = arr_len
    test eax, eax; jz .Lib_no
    test rsi, rsi; js .Lib_no
    cmp rdx, r8; jge .Lib_no
    mov eax, 1; ret

.Lib_chk_bin:
    cmp ecx, NODE_BINARY; jne .Lib_no
    mov r8d, dword ptr [rax + NODE_OFF_EXTRA]

    # Case 3: `expr & M` with constant 0 <= M < arr_len (e.g. `item & 255` on [256]!)
    cmp r8d, TOK_AMP; jne .Lib_chk_sub
    mov rdx, qword ptr [rax + NODE_OFF_B]
    cmp rdx, -1; je .Lib_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lib_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    test rdx, rdx; js .Lib_no
    cmp rdx, rsi; jge .Lib_no
    mov eax, 1; ret

.Lib_chk_sub:
    cmp r8d, TOK_MINUS; jne .Lib_no
    # Case 4a: `K - i` where i in [lo, hi], 0 <= K - hi && K - lo < arr_len (e.g. `32767 - m`)
    mov r9, qword ptr [rax + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [rax + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lib_sub_b
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lib_no
    push rsi
    push qword ptr [r9 + NODE_OFF_A]        # K
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call a64_fr_lookup                      # rsi=lo, rdx=hi
    pop r9                                  # K
    pop r8                                  # arr_len
    test eax, eax; jz .Lib_no
    mov rcx, r9; sub rcx, rdx               # min_val = K - hi
    js .Lib_no
    mov rcx, r9; sub rcx, rsi               # max_val = K - lo
    cmp rcx, r8; jge .Lib_no
    mov eax, 1; ret

.Lib_sub_b:
    # Case 4b: `i - K` where i in [lo, hi], 0 <= lo - K && hi - K < arr_len (e.g. `k - 1` for k in 1..256)
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lib_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lib_no
    push rsi
    push qword ptr [r10 + NODE_OFF_A]       # K
    mov edi, dword ptr [r9 + NODE_OFF_SYM]
    call a64_fr_lookup
    pop r9                                  # K
    pop r8                                  # arr_len
    test eax, eax; jz .Lib_no
    mov rcx, rsi; sub rcx, r9               # min_val = lo - K
    js .Lib_no
    mov rcx, rdx; sub rcx, r9               # max_val = hi - K
    cmp rcx, r8; jge .Lib_no
    mov eax, 1; ret

.Lib_no:
    xor eax, eax
    ret

# ============================================================================
# 2. Loop-Invariant 64-bit Constant Hoisting (into x16, x17)
# ============================================================================

# a64_hc_scan_node(rdi=node_idx, rsi=out_cands_ptr, rdx=cnt_ptr, rcx=bad_ptr)
# Scans a loop body for multi-chunk 64-bit constants (needing >= 2 mov/movk insns).
# Rejects if body contains calls, closures, syscalls, or method calls that could clobber x16/x17.
a64_hc_scan_node:
    push rbx; push r12; push r13; push r14
    cmp rdi, -1; je .Lhcs_ret
    test dword ptr [rcx], 1; jnz .Lhcs_ret
    mov rbx, rdi; shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov r12, rsi; mov r13, rdx; mov r14, rcx
    mov eax, dword ptr [rbx + NODE_OFF_KIND]

    cmp eax, NODE_CALL;      je .Lhcs_bad
    cmp eax, NODE_CALL_IND;  je .Lhcs_bad
    cmp eax, NODE_METHOD;    je .Lhcs_bad
    cmp eax, NODE_CLOSURE;   je .Lhcs_bad
    cmp eax, NODE_TRY;       je .Lhcs_bad
    cmp eax, NODE_TRY_OP;    je .Lhcs_bad

    cmp eax, NODE_INT; jne .Lhcs_children
    mov rax, qword ptr [rbx + NODE_OFF_A]
    # Only hoist constants needing >1 movz/movn instruction (not 0..65535 and not -65536..-1)
    cmp rax, 0xFFFF; jbe .Lhcs_ret
    mov r8, rax; not r8
    cmp r8, 0xFFFF; jbe .Lhcs_ret
    # Record unique candidate (up to 3)
    mov r8d, dword ptr [r13]
    xor r9d, r9d
1:  cmp r9d, r8d; jae 2f
    cmp qword ptr [r12 + r9 * 8], rax; je .Lhcs_ret
    inc r9d; jmp 1b
2:  cmp r8d, 3; jae .Lhcs_ret
    mov qword ptr [r12 + r8 * 8], rax
    inc r8d
    mov dword ptr [r13], r8d
    jmp .Lhcs_ret

.Lhcs_children:
    cmp eax, NODE_BLOCK; je .Lhcs_list_a
    cmp eax, NODE_LET;   je .Lhcs_a
    cmp eax, NODE_ASSIGN; je .Lhcs_a
    cmp eax, NODE_EXPR_STMT; je .Lhcs_a
    cmp eax, NODE_UNARY; je .Lhcs_a
    cmp eax, NODE_CAST;  je .Lhcs_a
    cmp eax, NODE_INDEX; je .Lhcs_a
    cmp eax, NODE_RETURN; je .Lhcs_a
    cmp eax, NODE_BINARY; je .Lhcs_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Lhcs_ab
    cmp eax, NODE_WHILE; je .Lhcs_ab
    cmp eax, NODE_IF;    je .Lhcs_if
    # Nested ranges may use x16, x17 and x7 as scratch. Let the inner
    # loop manage its own constants instead of keeping them live across it.
    cmp eax, NODE_FOR_RANGE; je .Lhcs_bad
    jmp .Lhcs_ret
.Lhcs_if:
    # Mark bit 1 of bad_ptr to cap hoisting at 2 (x16/x17 only, keep x7 free for icsel!)
    or dword ptr [r14], 2
    jmp .Lhcs_abc
.Lhcs_list_a:
    mov rbx, qword ptr [rbx + NODE_OFF_A]
3:  cmp rbx, -1; je .Lhcs_ret
    mov rdi, rbx; mov rsi, r12; mov rdx, r13; mov rcx, r14
    call a64_hc_scan_node
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 3b
.Lhcs_abc:
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r12; mov rdx, r13; mov rcx, r14
    call a64_hc_scan_node
.Lhcs_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r12; mov rdx, r13; mov rcx, r14
    call a64_hc_scan_node
.Lhcs_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12; mov rdx, r13; mov rcx, r14
    call a64_hc_scan_node
    jmp .Lhcs_ret
.Lhcs_bad:
    or dword ptr [r14], 1
.Lhcs_ret:
    pop r14; pop r13; pop r12; pop rbx
    ret

# a64_hc_enter(rdi=body_node_idx) -> eax = prev_hc_cnt (emits mov_imm64 into x16/x17 before loop!)
a64_hc_enter:
    push rbx; push r12; push r13
    sub rsp, 48                             # [0..23]=u64 cands[3], [24]=u32 cnt, [28]=u32 bad
    mov rax, qword ptr [rip + a64_hc_cnt]
    test rax, rax; jnz .Lhce_skip           # already active in outer loop
    mov dword ptr [rsp + 24], 0
    mov dword ptr [rsp + 28], 0
    lea rsi, [rsp + 0]
    lea rdx, [rsp + 24]
    lea rcx, [rsp + 28]
    call a64_hc_scan_node
    test dword ptr [rsp + 28], 1; jnz .Lhce_skip
    mov r12d, dword ptr [rsp + 24]
    test r12d, r12d; jz .Lhce_skip
    # If NODE_IF was seen (bit 1), cap at 2 regs (x16, x17); else allow 3 (x16, x17, x7)!
    test dword ptr [rsp + 28], 2; jz 10f
    cmp r12d, 2; jbe 10f
    mov r12d, 2
10: xor ebx, ebx
1:  cmp ebx, r12d; jae 2f
    mov edi, 16
    cmp ebx, 1; jne 11f; mov edi, 17
11: cmp ebx, 2; jne 12f; mov edi, 7
12: push rdi
    mov rsi, qword ptr [rsp + 8 + rbx * 8]
    push rbx
    call a64_mov_imm64
    pop rbx
    pop rdx                                 # reg num (16, 17, or 7)
    mov rax, qword ptr [rsp + rbx * 8]
    lea rcx, [rip + a64_hc_val]; mov qword ptr [rcx + rbx * 8], rax
    lea rcx, [rip + a64_hc_reg]; mov dword ptr [rcx + rbx * 4], edx
    inc ebx
    jmp 1b
2:  mov qword ptr [rip + a64_hc_cnt], r12
    mov eax, 1                              # signal caller to clear a64_hc_cnt after loop
    add rsp, 48; pop r13; pop r12; pop rbx; ret
.Lhce_skip:
    xor eax, eax
    add rsp, 48; pop r13; pop r12; pop rbx; ret

# ============================================================================
# 3. Helper: Check `s = (s * A + B_expr) & MASK` Modular Affine Recurrence
# ============================================================================
# a64_match_affine_assign(rdi=stmt_node_idx, rsi=out_buf) -> eax=1 if matched
# On success, ecx and edx identify the + and * tokens for the checked paths.
# out_buf layout (32 bytes):
#   [+0]  u32 s_reg (10..28)
#   [+4]  u32 mask_bits (1..24, where MASK = (1<<bits)-1)
#   [+8]  u64 mul_A (1..1024)
#   [+16] u64 B_node_idx
#   [+24] u64 mask_val
a64_match_affine_assign:
    push rbx; push r12; push r13; push r14
    mov r14, rsi
    cmp rdi, -1; je .Lmaa_no
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lmaa_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # s var_id
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Lmaa_no
    mov dword ptr [r14 + 0], eax            # s_reg
    # RHS must be `(...) & MASK` where MASK = (1<<k)-1, 1 <= k <= 24
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1; je .Lmaa_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY; jne .Lmaa_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_AMP; jne .Lmaa_no
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lmaa_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lmaa_no
    mov rcx, qword ptr [rax + NODE_OFF_A]   # MASK
    test rcx, rcx; jle .Lmaa_no
    lea rdx, [rcx + 1]
    lea r8, [rdx - 1]
    test rdx, r8; jnz .Lmaa_no              # must be 2^k - 1
    bsf rdx, rdx                            # k = mask_bits
    cmp edx, 24; ja .Lmaa_no                # keep k <= 24 so A^4 fits cleanly in 64-bit without overflow!
    mov dword ptr [r14 + 4], edx
    mov qword ptr [r14 + 24], rcx

    # LHS of `&` must be checked i64 `(s * A) + B` (issue #242)
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_I64; jne .Lmaa_no
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lmaa_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lmaa_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lmaa_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lmaa_no
1:  mov rdx, qword ptr [rax + NODE_OFF_B]
    mov qword ptr [r14 + 16], rdx           # B_node_idx
    mov r8, qword ptr [rax + NODE_OFF_A]
    cmp r8, -1; je .Lmaa_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lmaa_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Lmaa_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_STAR; jne .Lmaa_no
2:  # Left of `*` must be NODE_IDENT(s), right must be NODE_INT(A) with 1 <= A <= 1024
    mov r9, qword ptr [r8 + NODE_OFF_A]
    cmp r9, -1; je .Lmaa_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lmaa_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Lmaa_no
    mov r9, qword ptr [r8 + NODE_OFF_B]
    cmp r9, -1; je .Lmaa_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lmaa_no
    mov ecx, dword ptr [rax + NODE_OFF_TOK]
    mov edx, dword ptr [r8 + NODE_OFF_TOK]
    mov rax, qword ptr [r9 + NODE_OFF_A]
    cmp rax, 1; jl .Lmaa_no
    cmp rax, 1024; jg .Lmaa_no
    mov qword ptr [r14 + 8], rax            # mul_A
    mov eax, 1
    pop r14; pop r13; pop r12; pop rbx
    ret
.Lmaa_no:
    xor eax, eax
    pop r14; pop r13; pop r12; pop rbx
    ret

# ============================================================================
# 3b. Shared Loop-Matcher Safety Helpers (#95)
# Preserve all registers except rax and flags so matchers can call them inline.
# ============================================================================

# a64_lo_is_i64_binop(rdi=node_ptr, esi=tok_op) -> eax=1 if checked i64 binary op
a64_lo_is_i64_binop:
    xor eax, eax
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne 1f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], esi; jne 1f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne 1f
    mov eax, 1
1:  ret

# a64_lo_is_ident_var(rdi=node_ptr, esi=var_id) -> eax=1 if NODE_IDENT matching var_id
a64_lo_is_ident_var:
    xor eax, eax
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne 1f
    cmp dword ptr [rdi + NODE_OFF_SYM], esi; jne 1f
    mov eax, 1
1:  ret

# a64_lo_is_local_let(rdi=node_ptr) -> eax=1 if temporary is declared local to the loop
a64_lo_is_local_let:
    xor eax, eax
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_LET; jne 1f
    mov eax, 1
1:  ret

# a64_lo_vars_distinct3(edi=a, esi=b, edx=c) -> eax=1 if all three var_ids are distinct
a64_lo_vars_distinct3:
    xor eax, eax
    cmp edi, esi; je 1f
    cmp edi, edx; je 1f
    cmp esi, edx; je 1f
    mov eax, 1
1:  ret

# a64_lo_range_is_i64(rdi=for_range_ptr) -> eax=1 if immutable, non-parallel i64 range
a64_lo_range_is_i64:
    xor eax, eax
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_MUT | FLAG_PAR_LOOP; jnz 1f
    push rcx
    mov ecx, dword ptr [rdi + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS; jae 2f
    mov rax, qword ptr [rip + a64_cur_vmeta]
    cmp dword ptr [rax + rcx * 4], TY_I64
    sete al
    movzx eax, al
2:  pop rcx
1:  ret

# a64_lo_range_is_plain(rdi=for_range_ptr) -> eax=1 if exclusive, immutable, non-parallel i64 range
a64_lo_range_is_plain:
    test dword ptr [rdi + NODE_OFF_EXTRA], 1; jnz 2f
    jmp a64_lo_range_is_i64
2:  xor eax, eax
    ret

# ============================================================================
# 4. Master `for..of` Range Loop Optimizer (a64_try_for_range_opt)
# ============================================================================
a64_try_for_range_opt:
    call a64_try_zero_loop
    test eax, eax; jnz 1f
    call a64_try_affine_loop
    test eax, eax; jnz 1f
    call a64_try_ascii_hash_loop
    test eax, eax; jnz 1f
    call a64_try_decimal_scan_loop
    test eax, eax; jnz 1f
    call a64_try_vec_push_loop
    test eax, eax; jnz 1f
    call a64_try_f64_matrix_jloop
    test eax, eax; jnz 1f
    call a64_try_i64_matmul_jloop
    test eax, eax; jnz 1f
    call a64_try_mod_lcg_loop
    test eax, eax; jnz 1f
    call a64_try_lomuto_partition
    test eax, eax; jnz 1f
    call a64_try_lcg_fill_loop
    test eax, eax; jnz 1f
    call a64_try_radix_hist_loop
    test eax, eax; jnz 1f
    call a64_try_radix_scatter_loop
    test eax, eax; jnz 1f
    call a64_try_splitmix_loop
    test eax, eax; jnz 1f
    call a64_try_u8_count_zero_loop
1:  ret

# --- Opt A: Fast 16-byte `stp xzr, xzr` Zero-Fill Loop ---
# Matches `for (const i of 0..N)` or `0..=limit` with single body stmt `arr[i] = 0;`
# Safety (#95): i is immutable non-parallel i64 loop var (distinct from arr), no temp, elem type u8/i64/u64.
a64_try_zero_loop:
    push rbx; push r13; push r14; push r15
    mov rdi, r12; call a64_lo_range_is_i64; test eax, eax; jz .Lazl_no
    # Start must be NODE_INT(0)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lazl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lazl_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lazl_no

    # Body must be single NODE_INDEX_ASSIGN: `arr[i] = 0`
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Lazl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]
    cmp r13, -1; je .Lazl_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lazl_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lazl_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lazl_no

    # Index must be NODE_IDENT(i_var)
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Lazl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lazl_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Lazl_no

    # RHS must be NODE_INT(0)
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Lazl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lazl_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lazl_no

    # Element type must be u8 or i64/u64 (1B or 8B)
    mov r14d, dword ptr [r13 + NODE_OFF_TYPE]
    cmp r14d, TY_U8;  je 1f
    cmp r14d, TY_I64; je 1f
    cmp r14d, TY_U64; jne .Lazl_no
1:  mov r15d, dword ptr [r13 + NODE_OFF_AUX] # arr/slice type
    movzx eax, r15b
    cmp eax, TY_SLICE_BASE; jb .Lazl_no     # slice or fixed array only (not Vec)

    # Evaluate end into x0; check inclusive end < 0 and end >= len BEFORE adding 1 (#619)
    call a64_expr_b  # x0 = end
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lazl_incl_chk
    mov edi, 0xF100001F; call a64_word_b_le    # cmp x0, #0 ; b.le .done
    push rax                                   # [rsp] = b.le done
    jmp .Lazl_load_len
.Lazl_incl_chk:
    mov edi, 0xF100001F; call a64_word_b_lt    # cmp x0, #0 ; b.lt .done
    push rax                                   # [rsp] = b.lt done
.Lazl_load_len:
    # Bounds check ONCE: excl: count > len; incl: end >= len (then count = end + 1)
    mov ebx, dword ptr [r13 + NODE_OFF_SYM] # arr var_id
    movzx eax, r15b
    cmp eax, TY_ARRAY_BASE; jae .Lazl_arr_bc
    # Slice
    lea edi, [ebx + 1]; call a64_load_var_x2 # x2 = len
    jmp .Lazl_do_bc
.Lazl_arr_bc:
    mov esi, r15d; shr esi, 16; mov edi, 2; call a64_mov_imm64 # x2 = N
.Lazl_do_bc:
    mov rdi, r13; call a64_set_loc          # original indexed assignment
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Lazl_incl_inc
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz .Lazl_bc_incl
    mov edi, 0xEB02001F; call a64_word_b_hi    # cmp x0, x2 (unsigned) ; b.hi trap_index
    jmp .Lazl_bc_rec
.Lazl_bc_incl:
    mov edi, 0xEB02001F; call a64_word_b_hs    # cmp x0, x2 (unsigned) ; b.hs trap_index
.Lazl_bc_rec:
    mov edi, eax; mov esi, 2; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
.Lazl_incl_inc:
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jz .Lazl_ptr
    mov edi, 0x91000400; call a64_emit32       # add x0, x0, #1 (safe: 0 <= end < len)
.Lazl_ptr:
    # Load base ptr into x3
    movzx eax, r15b
    cmp eax, TY_ARRAY_BASE; jae 3f
    mov edi, ebx; call a64_load_var_x3
    jmp 4f
3:  mov edi, ebx; call a64_lea_var_x3
4:  # Convert element count in x0 to byte count in x0
    cmp r14d, TY_U8; je 5f
    mov edi, 0xD37DF000; call a64_emit32    # lsl x0, x0, #3 (count * 8)
5:  # 16-byte stp loop while x0 >= 16:
    mov edi, 0xF100401F; call a64_word_b_lo    # cmp x0, #16 ; b.lo .tail
    mov r14, rax
    mov r15, qword ptr [rip + g_code_len]   # .loop16:
    mov edi, 0xA8817C7F; call a64_emit32    # stp xzr, xzr, [x3], #16
    mov edi, 0xD1004000; call a64_emit32    # sub x0, x0, #16
    mov edi, 0xF100401F; call a64_word_b_hs    # cmp x0, #16 ; b.hs .loop16
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19_here
    # Tail byte loop while x0 > 0:
    call a64_cbz_x0        # cbz x0, .done
    push rax
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x3800147F; call a64_emit32    # strb wzr, [x3], #1
    mov edi, 0xF1000400; call a64_word_b_ne    # subs x0, x0, #1 ; b.ne tail
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    pop rdi; call a64_patch_b19_here
    pop rdi; call a64_patch_b19_here
    mov eax, 1
    pop r15; pop r14; pop r13; pop rbx
    ret
.Lazl_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop rbx
    ret

# --- Opt B & C: 4x Algebraically Fused Modular Affine Recurrence Loops ---
# Handles:
#   B: `for (const j of start..end) { s = (s * A + (outer ^ j)) & MASK; }`  (nest!)
#   C: `for (const i of start..end) { s = (s * A + arr[i]) & MASK; }`       (quick/radix/growing checksums!)
a64_try_affine_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [rsp+0..31] = affine_info { s_reg(0), mask_bits(4), mul_A(8), B_node(16), mask_val(24) }
    # [rsp+32] = mode (0=xor, 1=arr/slice/vec), [rsp+36] = outer_reg or arr_var_id, [rsp+40] = arr_ty

    # Must be exclusive, immutable, non-parallel range `start..end` (#95)
    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Laal_no
    # i_var must be in reg
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Laal_no
    mov dword ptr [rsp + 44], eax           # xI

    # Body must be a single statement matching `s = (s * A + B) & MASK`
    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Laal_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]
    cmp r13, -1; je .Laal_no
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laal_no

    mov rdi, r13
    mov rsi, rsp
    call a64_match_affine_assign
    test eax, eax; jz .Laal_no
    # s must be distinct from loop variable i (#95)
    mov eax, dword ptr [rsp + 0]; cmp eax, dword ptr [rsp + 44]; je .Laal_no

    mov dword ptr [rbp - 40], ecx           # + token
    mov dword ptr [rbp - 36], edx           # * token

    # Inspect B_node ([rsp+16])
    mov r14, qword ptr [rsp + 16]
    cmp r14, -1; je .Laal_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r14 + NODE_OFF_KIND]

    # Mode 0: `outer ^ i` or `i ^ outer` (i64, outer/s/i all distinct)
    cmp eax, NODE_BINARY; jne .Laal_chk_arr
    mov rdi, r14; mov esi, TOK_CARET; call a64_lo_is_i64_binop; test eax, eax; jz .Laal_no
    # Check one side is NODE_IDENT(i_var), other is reg var
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [r14 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Laal_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Laal_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne 1f
    mov edi, dword ptr [r9 + NODE_OFF_SYM]; jmp 2f
1:  cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Laal_no
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
2:  call a64_var_reg_or_neg
    cmp eax, 10; jl .Laal_no
    # outer, s, and i must all be distinct registers (#95)
    mov edi, eax; mov esi, dword ptr [rsp + 0]; mov edx, dword ptr [rsp + 44]
    push rax; call a64_lo_vars_distinct3; test eax, eax; pop rax; jz .Laal_no
    mov dword ptr [rsp + 32], 0             # mode 0 (xor)
    mov dword ptr [rsp + 36], eax           # xOuter
    jmp .Laal_emit_setup

.Laal_chk_arr:
    # Mode 1: `arr[i]` where arr is fixed i64[N], i64[], or Vec<i64>
    cmp eax, NODE_INDEX; jne .Laal_no
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_I64; jne .Laal_no
    mov rax, qword ptr [r14 + NODE_OFF_A]
    cmp rax, -1; je .Laal_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Laal_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Laal_no
    mov ecx, dword ptr [r14 + NODE_OFF_AUX]
    movzx edx, cl
    cmp edx, TY_VEC_AGG; je .Laal_no
    cmp edx, TY_STR;     je .Laal_no
    mov dword ptr [rsp + 32], 1             # mode 1 (arr[i])
    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    mov dword ptr [rsp + 36], eax           # arr var_id
    mov dword ptr [rsp + 40], ecx           # arr_ty

.Laal_emit_setup:
    # Evaluate start into xI, end into x8 (survives loop!)
    # Note: for mode 0 (xor), check start/end; for mode 1 (arr), check 0 <= start <= end <= len!
    call a64_expr_a
    mov edi, dword ptr [rsp + 44]; xor esi, esi; call a64_mov_rr # xI = start
    call a64_expr_b
    mov edi, 8; xor esi, esi; call a64_mov_rr # x8 = end

    # If xI >= x8 -> skip entire loop!
    mov eax, dword ptr [rsp + 44]; shl eax, 5
    or eax, 0xEB08001F                      # cmp xI, x8
    mov edi, eax; call a64_word_b_ge  # b.ge .done
    mov qword ptr [rsp + 48], rax

    # Compute A, A2, A4 (mod 2^mask_bits) in x5, x6, x7! (Reload after a64_mov_imm64 clobbers rcx/rdx!)
    mov edi, 5; mov rsi, qword ptr [rsp + 8]; call a64_mov_imm64 # x5 = A
    mov rax, qword ptr [rsp + 8]; imul rax, rax; and rax, qword ptr [rsp + 24]
    push rax
    mov edi, 6; mov rsi, rax; call a64_mov_imm64 # x6 = A^2 & MASK
    pop rax
    imul rax, rax; and rax, qword ptr [rsp + 24]
    mov edi, 7; mov rsi, rax; call a64_mov_imm64 # x7 = A^4 & MASK

    # Pre-mask xS = xS & MASK? No, first iteration masks xS; wait: if xS initially > MASK,
    # (s * A^4 + ...) & MASK is STILL bit-exact mod 2^k because multiplication by A^4 is a ring homomorphism mod 2^k!
    # Check mode 0 vs mode 1:
    cmp dword ptr [rsp + 32], 1
    je .Laal_mode1

    # --- Mode 0: 4x Unrolled XOR Affine Recurrence (nest!) ---
    mov r14d, dword ptr [rsp + 44]          # xI
    mov r15d, dword ptr [rsp + 36]          # xOuter
    mov ebx,  dword ptr [rsp + 0]           # xS

    # Soundness guard (#86): if overflow checks are enabled, verify that:
    # (1) initial xS is in [0, MASK] AND
    # (2) xOuter, xI (start), and x8 (end) are all in [-2^62, 2^62 - 1] (so xOuter ^ j fits in [-2^62, 2^62 - 1]).
    # If xOuter/xI/x8 are outside [-2^62, 2^62 - 1], run a fully checked scalar loop so overflow traps exactly!
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laal_m0_fast
    mov edi, r15d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCA80FC00; call a64_emit32              # eor x0, xOuter, xOuter, asr #63
    mov edi, r14d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xCA80FC01; call a64_emit32              # eor x1, xI, xI, asr #63
    mov edi, 0xAA010000; call a64_emit32                          # orr x0, x0, x1
    mov edi, 0xCA88FD01; call a64_emit32                          # eor x1, x8, x8, asr #63
    mov edi, 0xAA010000; call a64_emit32                          # orr x0, x0, x1
    mov edi, 0xD37EF800; call a64_emit32                          # ubfx x0, x0, #62, #1
    call a64_cbz_x0; push rax                                     # [safe_xor] b to fast path if all in [-2^62, 2^62-1]
    # Checked fallback loop for extreme xOuter / start / end (#86):
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge # cmp xI, x8 ; b.ge .done
    push rax                                                      # [chk_done]
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xS, x5
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xS, x5
    mov edi, 0xEB80FC3F; call a64_emit32                          # cmp x1, x0, asr #63
    mov edi, dword ptr [rbp - 36]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCA000002; call a64_emit32              # eor x2, xOuter, xI
    mov edi, 0xAB020000; call a64_emit32                          # adds x0, x0, x2
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov ecx, dword ptr [rsp + 16 + 4]; dec ecx; shl ecx, 10       # +16 for 2 pushed rax
    or ecx, ebx; or ecx, 0x92400000; mov edi, ecx; call a64_emit32 # and xS, x0, #MASK
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov edi, r13d; call a64_emit_b_to
    pop rdi; call a64_patch_b19_here                              # [chk_done]
    call a64_emit_b_ph; mov r13, rax                              # b .Laal_m0_end (saved in [rsp+0]?)
    pop rdi; call a64_patch_b19_here                              # [safe_xor]
    push r13                                                      # [chk_exit] patched at end of mode 0
    # Check initial xS in [0, MASK]: if outside, peel 1 checked iteration
    mov edi, 0; mov rsi, qword ptr [rsp + 8 + 24]; call a64_mov_imm64 # x0 = MASK (+8 for [chk_exit])
    mov edi, ebx; shl edi, 5; or edi, 0xEB00001F; call a64_word_b_ls  # cmp xS, x0 (unsigned!)
    push rax                  # b.ls .m0_fast (99.99% fast path!)
    # Peel 1 exact checked iteration: x0 = xS * x5 (checked), x0 = x0 + (xOuter ^ xI) (checked), xS = x0 & MASK, xI += 1
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xS, x5
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xS, x5
    mov edi, 0xEB80FC3F; call a64_emit32                          # cmp x1, x0, asr #63
    mov edi, dword ptr [rbp - 36]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCA000002; call a64_emit32              # eor x2, xOuter, xI
    mov edi, 0xAB020000; call a64_emit32                          # adds x0, x0, x2
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov ecx, dword ptr [rsp + 16 + 4]; dec ecx; shl ecx, 10       # +16 for 2 pushed rax
    or ecx, ebx; or ecx, 0x92400000; mov edi, ecx; call a64_emit32 # and xS, x0, #MASK
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    pop rdi; call a64_patch_b19_here
    jmp .Laal_m0_fast_go
.Laal_m0_fast:
    push -1                                                       # [chk_exit] unused when g_no_ovf_checks != 0
.Laal_m0_fast_go:
    # x16 = end - 3 (limit for 4-wide loop)
    mov edi, 0xD1000D10; call a64_emit32    # sub x16, x8, #3

    # Check if xI < x16
    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F # cmp xI, x16
    call a64_word_b_ge  # b.ge .tail0
    push rax

    mov r13, qword ptr [rip + g_code_len]   # .loop4_0:
    # b0 = xOuter ^ xI -> x0
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCA000000; call a64_emit32 # eor x0, xOuter, xI
    # b1 = xOuter ^ (xI + 1) -> x1
    mov edi, r14d; shl edi, 5; or edi, 0x91000401; call a64_emit32 # add x1, xI, #1
    mov edi, r15d; shl edi, 5; or edi, 0xCA010001; call a64_emit32 # eor x1, xOuter, x1
    # x0 = x0 * x5 + x1 (madd x0, x0, x5, x1)
    mov edi, 0x9B050400; call a64_emit32
    # b2 = xOuter ^ (xI + 2) -> x2
    mov edi, r14d; shl edi, 5; or edi, 0x91000802; call a64_emit32 # add x2, xI, #2
    mov edi, r15d; shl edi, 5; or edi, 0xCA020002; call a64_emit32 # eor x2, xOuter, x2
    # b3 = xOuter ^ (xI + 3) -> x3
    mov edi, r14d; shl edi, 5; or edi, 0x91000C03; call a64_emit32 # add x3, xI, #3
    mov edi, r15d; shl edi, 5; or edi, 0xCA030003; call a64_emit32 # eor x3, xOuter, x3
    # x2 = x2 * x5 + x3 (madd x2, x2, x5, x3)
    mov edi, 0x9B050C42; call a64_emit32
    # x0 = x0 * x6 + x2 (madd x0, x0, x6, x2)
    mov edi, 0x9B060800; call a64_emit32
    # xS = xS * x7 + x0 (madd xS, xS, x7, x0)
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B070000; call a64_emit32
    # xS = xS & MASK
    mov ecx, dword ptr [rsp + 16 + 4]; dec ecx; shl ecx, 10 # +16 for [chk_exit] + pushed rax!
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    # xI += 4; cmp xI, x16; b.lt .loop4_0
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91001000; call a64_emit32 # add xI, xI, #4
    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F; call a64_word_b_lt
    call a64_patch_b19_r13

    # .tail0:
    pop rdi; call a64_patch_b19_here
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge # cmp xI, x8 ; b.ge .done
    push rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCA000000; call a64_emit32 # eor x0, xOuter, xI
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B050000; call a64_emit32 # madd xS, xS, x5, x0
    mov ecx, dword ptr [rsp + 16 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here
    pop rdi
    cmp rdi, -1; je .Laal_done
    call a64_patch_b26_here
    jmp .Laal_done

.Laal_mode1:
    # --- Mode 1: 4x Unrolled Array/Vec/Slice Hash with Hoisted Bounds Check & `ldp`! ---
    mov r14d, dword ptr [rsp + 44]          # xI (start)
    mov ebx,  dword ptr [rsp + 0]           # xS
    mov r15d, dword ptr [rsp + 36]          # arr var_id
    mov ecx,  dword ptr [rsp + 40]          # arr_ty

    # Load base ptr -> x9 and len -> x2
    movzx eax, cl
    cmp eax, TY_SLICE_BASE; jb .Laal_m1_vec
    cmp eax, TY_ARRAY_BASE; jb .Laal_m1_slice
    # Fixed array
    mov edi, r15d; mov esi, 9; call a64_lea_var
    mov esi, dword ptr [rsp + 40]; shr esi, 16; mov edi, 2; call a64_mov_imm64
    jmp .Laal_m1_bc
.Laal_m1_slice:
    mov edi, r15d; mov esi, 9; call a64_load_var
    lea edi, [r15d + 1]; call a64_load_var_x2
    jmp .Laal_m1_bc
.Laal_m1_vec:
    mov edi, r15d; mov esi, 3; call a64_emit_vec_ptr
    mov edi, 0xA9400869; call a64_emit32    # ldp x9, x2, [x3] (ptr, len)

.Laal_m1_bc:
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Laal_m1_ptr
    mov rdi, qword ptr [rsp + 16]           # B_node is the indexed read
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call a64_set_loc
    # Reject invalid start immediately (start < 0 or start >= len fails on first read).
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F # cmp xI, x2 (unsigned)
    call a64_word_b_hs
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    # Clamp loop end to min(end, len) and save pending_oob_len on stack so earlier overflow traps first (#620).
    mov edi, 0xEB02011F; call a64_emit32    # cmp x8, x2
    mov edi, 0x9A9F8040; call a64_emit32    # csel x0, x2, xzr, hi (len if end > len else 0)
    mov edi, 0x9A888048; call a64_emit32    # csel x8, x2, x8, hi (min(end, len))
    mov edi, 0xF81F0FE0; call a64_emit32    # str x0, [sp, #-16]!

.Laal_m1_ptr:
    # x9 = base + xI * 8; x16 = end - 3
    mov edi, r14d; shl edi, 16; or edi, 0x8B000D29 # add x9, x9, xI, lsl #3
    call a64_emit32
    # Peel 1 exact checked iter if overflow checks on & initial xS outside [0, MASK]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laal_m1_fast
    mov edi, 0; mov rsi, qword ptr [rsp + 24]; call a64_mov_imm64 # x0 = MASK
    mov edi, ebx; shl edi, 5; or edi, 0xEB00001F; call a64_word_b_ls
    push rax                  # b.ls .m1_fast
    mov edi, 0xF8408522; call a64_emit32                          # ldr x2, [x9], #8
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xS, x5
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xS, x5
    mov edi, 0xEB80FC3F; call a64_emit32
    mov edi, dword ptr [rbp - 36]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, 0xAB020000; call a64_emit32                          # adds x0, x0, x2
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov ecx, dword ptr [rsp + 8 + 4]; dec ecx; shl ecx, 10
    or ecx, ebx; or ecx, 0x92400000; mov edi, ecx; call a64_emit32 # and xS, x0, #MASK
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    pop rdi; call a64_patch_b19_here
.Laal_m1_fast:
    mov edi, 0xD1000D10; call a64_emit32    # sub x16, x8, #3

    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F # cmp xI, x16
    call a64_word_b_ge  # b.ge .tail1
    push rax                                # [SKIP4](+0)

    mov r13, qword ptr [rip + g_code_len]   # .loop4_1:
    mov edi, 0xA8C10520; call a64_emit32    # ldp x0, x1, [x9], #16
    mov edi, 0xA8C10D22; call a64_emit32    # ldp x2, x3, [x9], #16
    # Soundness check for all 4 elements at once: bit 62 of (v ^ (v asr #1)) == 0 <=> -2^62 <= v <= 2^62-1!
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 20f
    mov edi, 0xCA800404; call a64_emit32    # eor x4, x0, x0, asr #1
    mov edi, 0xCA810431; call a64_emit32    # eor x17, x1, x1, asr #1
    mov edi, 0xAA110084; call a64_emit32    # orr x4, x4, x17
    mov edi, 0xCA820451; call a64_emit32    # eor x17, x2, x2, asr #1
    mov edi, 0xAA110084; call a64_emit32    # orr x4, x4, x17
    mov edi, 0xCA830471; call a64_emit32    # eor x17, x3, x3, asr #1
    mov edi, 0xAA110084; call a64_emit32    # orr x4, x4, x17
    mov edi, 0xD37EF884; call a64_emit32    # ubfx x4, x4, #62, #1
    mov edi, 4; call a64_emit_cbnz_ph; push rax # [SLOW4](+0), [SKIP4](+8)
    jmp 21f
20: xor eax, eax; push rax
21: mov edi, 0x9B050400; call a64_emit32    # madd x0, x0, x5, x1
    mov edi, 0x9B050C42; call a64_emit32    # madd x2, x2, x5, x3
    mov edi, 0x9B060800; call a64_emit32    # madd x0, x0, x6, x2
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B070000; call a64_emit32 # madd xS, xS, x7, x0
    mov ecx, dword ptr [rsp + 16 + 4]; dec ecx; shl ecx, 10 # +16 for SLOW4 & SKIP4!
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91001000; call a64_emit32 # add xI, xI, #4
    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F; call a64_word_b_lt
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax            # [TO_TAIL](+0), [SLOW4](+8), [SKIP4](+16)

    # .slow4: rewind x9 -= 32 and fall through into exact checked scalar tail!
    mov rdi, qword ptr [rsp + 8]
    test edi, edi; jz 22f
    call a64_patch_b19_here
    mov edi, 0xD1008129; call a64_emit32    # sub x9, x9, #32
22:
    # .tail1 (exact checked scalar loop for remaining elements AND any huge-element fallback!):
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [TO_TAIL]
    add rsp, 8                                # discard SLOW4
    pop rdi; mov rsi, r13; call a64_patch_b19 # [SKIP4]
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge
    push rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF8408522; call a64_emit32    # ldr x2, [x9], #8
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 23f
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xS, x5
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xS, x5
    mov edi, 0xEB80FC3F; call a64_emit32
    mov edi, dword ptr [rbp - 36]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, 0xAB020000; call a64_emit32    # adds x0, x0, x2
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov ecx, dword ptr [rsp + 8 + 4]; dec ecx; shl ecx, 10
    or ecx, ebx; or ecx, 0x92400000; mov edi, ecx; call a64_emit32 # and xS, x0, #MASK
    jmp 24f
23: mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B050800; call a64_emit32 # madd xS, xS, x5, x2
    mov ecx, dword ptr [rsp + 8 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
24: mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Laal_done
    mov edi, 2; call a64_pop                # x2 = pending_oob_len (#620)
    mov rdi, qword ptr [rsp + 16]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    call a64_set_loc
    mov edi, 2; call a64_emit_cbnz_ph       # cbnz x2, trap_idx(idx=x2, len=x2)
    mov edi, eax; mov esi, 2; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx

.Laal_done:
    mov rdi, qword ptr [rsp + 48]
    call a64_patch_b19_here
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Laal_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# a64_byte_scan_source(rdx=NODE_INDEX, r12=exclusive range) -> eax=trip count,
# -1 for strings (runtime bound), or 0 for no match. Fixed u8 arrays have
# no terminator. Only scan nonempty literal ranges within the declared length.
a64_byte_scan_source:
    mov eax, dword ptr [rdx + NODE_OFF_AUX]
    cmp eax, TY_STR
    jne .Labs_src_array
    mov eax, -1
    ret
.Labs_src_array:
    cmp al, TY_ARRAY_BASE + TY_U8
    jne .Labs_src_no
    cmp dword ptr [rdx + NODE_OFF_TYPE], TY_U8
    jne .Labs_src_no
    shr eax, 16                             # array length
    mov r8, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, r8
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Labs_src_no
    mov r9, qword ptr [rcx + NODE_OFF_A]
    test r9, r9
    js .Labs_src_no
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, r8
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Labs_src_no
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, rax
    ja .Labs_src_no
    sub rcx, r9
    jbe .Labs_src_no
    mov eax, ecx
    ret
.Labs_src_no:
    xor eax, eax
    ret

# a64_byte_scan_range(rdi=index node, esi=xI, r12=range) -> rax=empty exit or 0
# Both scanners walk [xI,x8). Array bounds are proven, so load the constants
# straight into their destination registers and set x9 to the array base.
a64_byte_scan_range:
    push rbx
    mov ebx, esi
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_STR; je .Labs_range_str
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    mov esi, 9
    call a64_lea_var
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, ebx; mov rsi, qword ptr [rax + NODE_OFF_A]; call a64_mov_imm64
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, 8; mov rsi, qword ptr [rax + NODE_OFF_A]; call a64_mov_imm64
    xor eax, eax
    pop rbx
    ret
.Labs_range_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_expr
    mov edi, ebx; xor esi, esi; call a64_mov_rr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_expr
    mov edi, 8; xor esi, esi; call a64_mov_rr
    mov edi, ebx; shl edi, 5; or edi, 0xEB08001F; call a64_emit32 # cmp xI, x8
    mov edi, 10; call a64_emit_bcond_ph     # b.ge .done
    pop rbx
    ret

# --- Opt D: 4x unrolled ASCII case folding and hash ---
# Matches `for (const i of start..end)`:
#   stmt1: `let c = (text[i] as i64);`  (or `text[i]`)
#   stmt2: `if (c >= A && c <= B) { c += K; }` (either order of A/B!)
#   stmt3: `s = (s * M + c) & MASK;`
a64_try_ascii_hash_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 96
    # [0..31]=affine_info, [32]=xI, [36]=text_var, [40]=c_var, [44]=A, [48]=span(B-A), [52]=K, [56]=b_done

    # [64]=index node, [72]=addition node, [80]=multiply node, [88]=trip count
    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Laahl_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # i_var
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Laahl_no
    mov dword ptr [rsp + 32], eax           # xI

    mov rax, qword ptr [r12 + NODE_OFF_C]
    cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]   # stmt1
    cmp r13, -1; je .Laahl_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    # The byte temporary must be local. Assignments to an outer variable
    # remain observable after this loop and need the general emitter.
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Laahl_no
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    mov dword ptr [rsp + 40], ecx           # c_var
    # RHS of stmt1: `text[i]` or `(text[i] as i64)`
    mov rdx, qword ptr [r13 + NODE_OFF_A]
    cmp rdx, -1; je .Laahl_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_CAST; jne 2f
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TY_I64; jne .Laahl_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rdx, -1; je .Laahl_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
2:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INDEX; jne .Laahl_no
    call a64_byte_scan_source
    test eax, eax; jz .Laahl_no
    mov dword ptr [rsp + 88], eax
    mov qword ptr [rsp + 64], rdx
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    mov dword ptr [rsp + 36], eax           # text_var
    mov rax, qword ptr [rdx + NODE_OFF_A]
    cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Laahl_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Laahl_no

    # stmt2: `if (c >= A && c <= B) { c = c + K; }` (no else)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r14, -1; je .Laahl_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IF; jne .Laahl_no
    cmp qword ptr [r14 + NODE_OFF_C], -1; jne .Laahl_no
    # Check cond: (c >= A && c <= B) or (c <= B && c >= A)
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laahl_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AND; jne .Laahl_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rax + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Laahl_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Laahl_no
    mov r10, qword ptr [r8 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Laahl_no
    mov ecx, dword ptr [rsp + 40]
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Laahl_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Laahl_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Laahl_no
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Laahl_no
    mov r10, qword ptr [r10 + NODE_OFF_A]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Laahl_no
    mov r11, qword ptr [r11 + NODE_OFF_A]
    mov eax, dword ptr [r8 + NODE_OFF_EXTRA]
    mov edx, dword ptr [r9 + NODE_OFF_EXTRA]
    cmp eax, TOK_GE; jne 3f
    cmp edx, TOK_LE; jne .Laahl_no
    jmp 4f
3:  cmp eax, TOK_LE; jne .Laahl_no
    cmp edx, TOK_GE; jne .Laahl_no
    xchg r10, r11
4:  test r10, r10; js .Laahl_no
    cmp r10, 255; ja .Laahl_no
    cmp r11, r10; jl .Laahl_no
    sub r11, r10
    cmp r11, 255; ja .Laahl_no
    mov dword ptr [rsp + 44], r10d          # A
    mov dword ptr [rsp + 48], r11d          # span = B - A

    # Check then block: single `c = c + K` (0 <= K <= 4095)
    mov rax, qword ptr [r14 + NODE_OFF_B]; cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Laahl_no
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laahl_no
    mov ecx, dword ptr [rsp + 40]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Laahl_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laahl_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Laahl_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Laahl_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Laahl_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ecx; jne .Laahl_no
    mov r8, qword ptr [rax + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Laahl_no
    mov rax, qword ptr [r8 + NODE_OFF_A]
    cmp rax, 0; jl .Laahl_no
    cmp rax, 4095; jg .Laahl_no
    mov dword ptr [rsp + 52], eax           # K

    # stmt3 (and last stmt): `s = (s * M + c) & MASK`
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]
    cmp r15, -1; je .Laahl_no
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laahl_no
    mov rdi, r15; mov rsi, rsp
    call a64_match_affine_assign
    test eax, eax; jz .Laahl_no
    # B_node must be NODE_IDENT(c_var)
    mov rax, qword ptr [rsp + 16]; cmp rax, -1; je .Laahl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Laahl_no
    mov ecx, dword ptr [rsp + 40]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Laahl_no

    # Retain each operation for independent wrapping flags and source locations.
    # The affine matcher checked the shape assign -> & -> + -> *.
    # Also ensure s_reg != xI (#95).
    mov eax, dword ptr [rsp]; cmp eax, dword ptr [rsp + 32]; je .Laahl_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_SYM], ecx; je .Laahl_no
    mov rax, qword ptr [r15 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Laahl_no
    mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [rax + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Laahl_no
    mov qword ptr [rsp + 80], rax

    mov r14d, dword ptr [rsp + 32]          # xI
    mov ebx, dword ptr [rsp]                # xS
    mov rdi, qword ptr [rsp + 64]
    mov esi, r14d
    call a64_byte_scan_range
    mov qword ptr [rsp + 56], rax
    xor r13d, r13d                          # need a separate upper bound check?
    test rax, rax; jz .Laahl_base
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Laahl_nobc
    mov rdi, qword ptr [rsp + 64]; call a64_set_loc
    # For text[start..text.len()] the end we just evaluated is the length.
    # None of the matched statements can change the string.
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN; jne .Laahl_other_end
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Laahl_other_end
    mov ecx, dword ptr [rsp + 36]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; jne .Laahl_other_end
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Laahl_dynamic_start
    cmp qword ptr [rax + NODE_OFF_A], 0; jge .Laahl_nobc
.Laahl_dynamic_start:
    mov edi, 0xAA0803E2; call a64_emit32    # mov x2, x8
    jmp .Laahl_check_first
.Laahl_other_end:
    inc r13d
    mov edi, 0xF81F0FE8; call a64_emit32    # str x8, [sp, #-16]!
    mov edi, dword ptr [rsp + 36]; xor esi, esi; call a64_load_var
    call a64_emit_str_length
    call a64_mov_x2_x0    # mov x2, x0 (len)
    mov edi, 8; call a64_pop
.Laahl_check_first:
    # Unsigned comparison rejects negative starts and starts past the end.
    mov edi, r14d; shl edi, 5; or edi, 0xEB02001F; call a64_word_b_hs
    mov edi, eax; mov esi, r14d; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
.Laahl_nobc:
    mov edi, dword ptr [rsp + 36]; mov esi, 9; call a64_load_var
.Laahl_base:
    mov edi, r14d; shl edi, 16; or edi, 0x8B000129; call a64_emit32 # add x9, x9, xI
    mov edi, 5; mov rsi, qword ptr [rsp + 8]; call a64_mov_imm64

    # Only the initial seed is unbounded. For a signed 32-bit seed,
    # M <= 1024 and c <= 255 + 4095 make both operations safe in i64.
    # Every subsequent seed has at most 24 bits. Probe the first step
    # exactly for larger seeds without changing the four-byte grouping.
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laahl_checked
    mov rax, qword ptr [rsp + 80]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR; je .Laahl_probe
    mov rax, qword ptr [rsp + 72]
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Laahl_checked
.Laahl_probe:
    mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5; or edi, eax
    or edi, 0xEB20C01F; call a64_word_b_eq     # cmp xS, wS, sxtw
    mov r15, rax
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C01; call a64_emit32 # mul x1, xS, x5
    mov rdi, qword ptr [rsp + 80]
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_STAR; jne .Laahl_add
    call a64_set_loc
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C04; call a64_emit32 # smulh x4, xS, x5
    mov edi, 0xEB81FC9F; call a64_emit32    # cmp x4, x1, asr #63
    mov edi, 1; call a64_trap_ne
.Laahl_add:
    mov rdi, qword ptr [rsp + 72]
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PLUS; jne .Laahl_probe_end
    call a64_set_loc
    mov edi, 0x39400120; call a64_emit32    # ldrb w0, [x9]
    lea rdi, [rsp + 44]; call a64_emit_ascii_fold_byte
    mov edi, 0xAB00003F; call a64_emit32    # cmn x1, x0
    mov edi, 6; call a64_trap_ne
.Laahl_probe_end:
    mov rdi, r15; call a64_patch_b19_here
.Laahl_checked:
    # A fault on a later byte cannot precede a first-step overflow.
    test r13d, r13d; jz .Laahl_unroll
    mov rdi, qword ptr [rsp + 64]; call a64_set_loc
    mov edi, 0xEB02011F; call a64_word_b_hi    # cmp x8, x2 (end > len?)
    mov edi, eax; mov esi, 2; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx

.Laahl_unroll:
    # A positive multiple of four needs neither a short-range guard nor a tail.
    xor r15d, r15d
    test byte ptr [rsp + 88], 3; jz .Laahl_groups
    mov edi, 0xD1000D10; call a64_emit32    # sub x16, x8, #3
    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F # cmp xI, x16
    call a64_word_b_ge  # b.ge .tail
    mov r15, rax
.Laahl_groups:
    mov rax, qword ptr [rsp + 8]; imul rax, rax; and rax, qword ptr [rsp + 24]; push rax
    mov edi, 6; mov rsi, rax; call a64_mov_imm64
    pop rax; imul rax, rax; and rax, qword ptr [rsp + 24]
    mov edi, 7; mov rsi, rax; call a64_mov_imm64

    # When B + K fits a byte, (byte - A) mod 256 <= B - A tests the
    # interval exactly and adding K cannot carry out of a matching lane.
    mov eax, dword ptr [rsp + 44]
    add eax, dword ptr [rsp + 48]
    add eax, dword ptr [rsp + 52]
    push r15
    cmp eax, 255; ja .Laahl_wide
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64; je .Laahl_wide
    # Broadcast the three constants once. MOVI splits the immediate at bit 5.
    mov r15d, 1
.Laahl_constants:
    mov eax, dword ptr [rsp + 8 + 40 + r15 * 4]
    mov edi, eax; and edi, 31; shl edi, 5
    and eax, 224; shl eax, 11
    or edi, eax; or edi, r15d; or edi, 0x0F00E400
    call a64_emit32                         # movi vD.8b, #imm
    inc r15d
    cmp r15d, 4; jb .Laahl_constants

    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xBC404520; call a64_emit32    # ldr s0, [x9], #4
    mov edi, 0x2E218404; call a64_emit32    # sub v4.8b, v0.8b, v1.8b
    mov edi, 0x2E243C44; call a64_emit32    # cmhs v4.8b, v2.8b, v4.8b
    mov edi, 0x0E231C84; call a64_emit32    # and v4.8b, v4.8b, v3.8b
    mov edi, 0x0E248400; call a64_emit32    # add v0.8b, v0.8b, v4.8b
    mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Laahl_unpack
.Laahl_wide:
    xor r15d, r15d
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xB8404520; call a64_emit32    # ldr w0, [x9], #4
.Laahl_unpack:
    # Unpack 4 bytes: x1=b1, x2=b2, x3=b3, x0=b0
    mov edi, 0x53083C01; call a64_emit32    # ubfx w1, w0, #8, #8
    mov edi, 0x53105C02; call a64_emit32    # ubfx w2, w0, #16, #8
    mov edi, 0x53187C03; call a64_emit32    # ubfx w3, w0, #24, #8
    mov edi, 0x53001C00; call a64_emit32    # uxtb w0, w0
    # Wide folds still need the scalar operation on each byte.
.Laahl_fold4:
    cmp r15d, 4; jae .Laahl_fuse4
    mov eax, dword ptr [rsp + 8 + 44]; shl eax, 10 # A
    mov ecx, r15d; shl ecx, 5
    mov edi, 0xD1000004; or edi, eax; or edi, ecx; call a64_emit32 # sub x4, x<r>, #A
    mov eax, dword ptr [rsp + 8 + 48]; shl eax, 10 # span
    mov edi, 0xF100009F; or edi, eax; call a64_emit32              # cmp x4, #span
    mov eax, dword ptr [rsp + 8 + 52]; shl eax, 10 # K
    mov ecx, r15d; shl ecx, 5
    mov edi, 0x91000011; or edi, eax; or edi, ecx; call a64_emit32 # add x17, x<r>, #K
    mov edi, r15d; shl edi, 16; or edi, r15d
    or edi, 0x9A809220; call a64_emit32                            # csel x<r>, x17, x<r>, ls (9)
    inc r15d
    jmp .Laahl_fold4
.Laahl_fuse4:
    mov edi, 0x9B050400; call a64_emit32    # madd x0, x0, x5, x1
    mov edi, 0x9B050C42; call a64_emit32    # madd x2, x2, x5, x3
    mov edi, 0x9B060800; call a64_emit32    # madd x0, x0, x6, x2
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B070000; call a64_emit32 # madd xS, xS, x7, x0
    mov ecx, dword ptr [rsp + 8 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91001000; call a64_emit32 # add xI, xI, #4
    mov edi, r14d; shl edi, 5
    cmp qword ptr [rsp], 0; jne 5f
    or edi, 0xEB08001F; jmp 6f             # cmp xI, x8
5:  or edi, 0xEB10001F                      # cmp xI, x16
6:  call a64_word_b_lt
    call a64_patch_b19_r13

    # .tail:
    pop rdi
    test rdi, rdi; jz .Laahl_done
    call a64_patch_b19_here
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge
    push rax
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38401520; call a64_emit32    # ldrb w0, [x9], #1
    lea rdi, [rsp + 8 + 44]; call a64_emit_ascii_fold_byte
    mov edi, ebx; shl edi, 5; or edi, ebx; or edi, 0x9B050000; call a64_emit32 # madd xS, xS, x5, x0
    mov ecx, dword ptr [rsp + 8 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here

    mov rdi, qword ptr [rsp + 56]
    test rdi, rdi; jz .Laahl_done
    call a64_patch_b19_here
.Laahl_done:
    mov eax, 1
    add rsp, 96; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Laahl_no:
    xor eax, eax
    add rsp, 96; pop r15; pop r14; pop r13; pop rbx; leave; ret

# rdi points to A, span, K. Fold the byte in x0, using x4 and x17.
a64_emit_ascii_fold_byte:
    push rbx
    mov rbx, rdi
    mov eax, dword ptr [rbx]; shl eax, 10
    mov edi, 0xD1000004; or edi, eax; call a64_emit32 # sub x4, x0, #A
    mov eax, dword ptr [rbx + 4]; shl eax, 10
    mov edi, 0xF100009F; or edi, eax; call a64_emit32 # cmp x4, #span
    mov eax, dword ptr [rbx + 8]; shl eax, 10
    mov edi, 0x91000011; or edi, eax; call a64_emit32 # add x17, x0, #K
    mov edi, 0x9A809220; call a64_emit32              # csel x0, x17, x0, ls
    pop rbx
    ret

# --- Opt E: Fast Pointer-Walking Decimal Scanner (`numbers` kernel!) ---
# Matches `for (const i of start..end)`:
#   stmt1: `let c = (text[i] as i64);`
#   stmt2: `if (c == D1 || c == D2) { s = (s * M + val) & MASK; val = 0; } else { val = val * 10 + c - 48; }`
a64_try_decimal_scan_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 96
    # [0..31]=affine_info, [32]=xI, [36]=text_var, [40]=c_var, [44]=xVal, [48]=D1, [52]=D2, [56]=b_done

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Ladsl_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Ladsl_no
    mov dword ptr [rsp + 32], eax           # xI

    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Ladsl_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Ladsl_no
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    mov dword ptr [rsp + 40], ecx           # c_var
    mov rdx, qword ptr [r13 + NODE_OFF_A]; cmp rdx, -1; je .Ladsl_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_CAST; jne 2f
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TY_I64; jne .Ladsl_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]; cmp rdx, -1; je .Ladsl_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
2:  cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INDEX; jne .Ladsl_no
    call a64_byte_scan_source
    test eax, eax; jz .Ladsl_no
    mov qword ptr [rbp - 56], rdx           # text[i]
    mov eax, dword ptr [rdx + NODE_OFF_SYM]
    mov dword ptr [rsp + 36], eax           # text_var
    mov rax, qword ptr [rdx + NODE_OFF_A]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Ladsl_no

    # stmt2 (and last): `if (c == D1 || c == D2) { ... } else { ... }`
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]
    cmp r14, -1; je .Ladsl_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IF; jne .Ladsl_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Ladsl_no
    cmp qword ptr [r14 + NODE_OFF_C], -1; je .Ladsl_no

    # Cond: `c == D1 || c == D2`
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_OR; jne .Ladsl_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rax + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Ladsl_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_EQ; jne .Ladsl_no
    mov ecx, dword ptr [rsp + 40]
    mov r10, qword ptr [r8 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Ladsl_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Ladsl_no
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Ladsl_no
    mov r10, qword ptr [r10 + NODE_OFF_A]
    cmp r10, 255; ja .Ladsl_no
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Ladsl_no
    mov r11, qword ptr [r11 + NODE_OFF_A]
    cmp r11, 255; ja .Ladsl_no
    # The fast digit path bypasses both delimiter comparisons.
    lea eax, [r10 - 48]; cmp eax, 9; jbe .Ladsl_no
    lea eax, [r11 - 48]; cmp eax, 9; jbe .Ladsl_no
    mov dword ptr [rsp + 48], r10d          # D1
    mov dword ptr [rsp + 52], r11d          # D2

    # Then block: 2 stmts: `s = (s * M + val) & MASK; val = 0;`
    mov rax, qword ptr [r14 + NODE_OFF_B]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]; cmp r15, -1; je .Ladsl_no
    mov rdi, r15; mov rsi, rsp
    call a64_match_affine_assign
    test eax, eax; jz .Ladsl_no
    mov dword ptr [rbp - 64], ecx           # separator + token
    mov dword ptr [rbp - 60], edx           # separator * token
    # B_node must be NODE_IDENT(val_var)
    mov rax, qword ptr [rsp + 16]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    mov ebx, dword ptr [rax + NODE_OFF_SYM] # val_var
    cmp ebx, dword ptr [rsp + 40]; je .Ladsl_no  # c is local to one iteration
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Ladsl_no
    mov dword ptr [rsp + 44], eax           # xVal
    # xI, xS, xVal must all be distinct (#95)
    mov edi, dword ptr [rsp + 32]; mov esi, dword ptr [rsp]; mov edx, eax
    call a64_lo_vars_distinct3; test eax, eax; jz .Ladsl_no
    # stmt2 of then block: `val = 0` (and last)
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rsp + 40]
    cmp dword ptr [rax + NODE_OFF_SYM], ecx; je .Ladsl_no
    # The separator path checks both operations as signed i64.
    mov rdx, qword ptr [rax + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_I64; jne .Ladsl_no
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_PLUS; jne .Ladsl_no
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_AUX], TY_I64; jne .Ladsl_no
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_STAR; jne .Ladsl_no
    movsxd rax, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Ladsl_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ladsl_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Ladsl_no

    # Else block: single stmt `val = ((val * 10) + c) - 48`
    mov rax, qword ptr [r14 + NODE_OFF_C]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne 3f
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
3:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Ladsl_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Ladsl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne .Ladsl_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Ladsl_no
    mov r8, qword ptr [rax + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Ladsl_no
    cmp qword ptr [r8 + NODE_OFF_A], 48; jne .Ladsl_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; jne .Ladsl_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Ladsl_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    mov ecx, dword ptr [rsp + 40]
    cmp dword ptr [r9 + NODE_OFF_SYM], ecx; jne .Ladsl_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Ladsl_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Ladsl_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Ladsl_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Ladsl_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Ladsl_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Ladsl_no
    cmp qword ptr [r10 + NODE_OFF_A], 10; jne .Ladsl_no

    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [rbp - 48], edx           # digit - token
    mov edx, dword ptr [r8 + NODE_OFF_TOK]
    mov dword ptr [rbp - 44], edx           # digit + token
    mov edx, dword ptr [r9 + NODE_OFF_TOK]
    mov dword ptr [rbp - 40], edx           # digit * token

    mov rdi, qword ptr [rbp - 56]
    mov esi, dword ptr [rsp + 32]
    call a64_byte_scan_range
    mov qword ptr [rsp + 56], rax
    test rax, rax; jz .Ladsl_base
    mov rdi, qword ptr [rbp - 56]; call a64_set_loc
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Ladsl_nobc
    mov edi, 0xF81F0FE8; call a64_emit32    # str x8, [sp, #-16]!
    mov edi, dword ptr [rsp + 36]; xor esi, esi; call a64_load_var
    call a64_emit_str_length
    call a64_mov_x2_x0    # x2 = len
    mov edi, 8; call a64_pop
    # Reject invalid starts first, including negative indices.
    mov edi, dword ptr [rsp + 32]; shl edi, 5; or edi, 0xEB02001F; call a64_word_b_hs # cmp xI, x2
    mov edi, eax; mov esi, dword ptr [rsp + 32]; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    # Scan the valid prefix before reporting a later invalid access.
    # A valid start implies len > 0, so x6 == 0 means no pending trap.
    mov edi, 0xEB02011F; call a64_emit32    # cmp x8, x2
    WORD_PAIR 0x9A9F8046, 0x9A888048        # csel x6, x2, xzr, hi ; csel x8, x2, x8, hi

.Ladsl_nobc:
    # x9 = text + start, x8 = text + end, x5 = M
    mov edi, dword ptr [rsp + 36]; mov esi, 9; call a64_load_var
.Ladsl_base:
    mov edi, 0x8B080128; call a64_emit32    # add x8, x9, x8 (end_ptr)
    mov eax, dword ptr [rsp + 32]; shl eax, 16; or eax, 0x8B000129 # add x9, x9, xI (cur_ptr)
    mov edi, eax; call a64_emit32
    mov edi, 5; mov rsi, qword ptr [rsp + 8]; call a64_mov_imm64 # x5 = M
    mov edi, 0xD1001107; call a64_emit32    # sub x7, x8, #4 (4-byte SWAR limit)
    mov edi, 16; mov esi, 0x06060606; call a64_mov_imm64 # w16 = 0x06060606
    mov edi, 17; mov esi, 10000; call a64_mov_imm64      # x17 = 10000

    mov r14d, dword ptr [rsp + 44]          # xVal
    mov ebx,  dword ptr [rsp + 0]           # xS
    mov r13, qword ptr [rip + g_code_len]   # .loop:

    # 4-byte SWAR digit fast path when x9 <= x8 - 4 (x9 + 4 <= x8)
    mov edi, 0xEB07013F; call a64_word_b_hi # cmp x9, x7 ; b.hi .byte1_load
    push rax                                # [SWAR_TAIL]
    mov edi, 0xB9400122; call a64_emit32    # ldr w2, [x9]
    # Exact borrow-free 4-digit check: ((w2^0x30303030) | ((w2+0x06060606)^0x30303030)) & 0xF0F0F0F0 == 0
    mov edi, 0x0B100041; call a64_emit32    # add w1, w2, w16
    mov edi, 0x5204C440; call a64_emit32    # eor w0, w2, #0x30303030
    mov edi, 0x5204C421; call a64_emit32    # eor w1, w1, #0x30303030
    mov edi, 0x2A010000; call a64_emit32    # orr w0, w0, w1
    mov edi, 0x7204CC1F; call a64_word_b_ne # tst w0, #0xF0F0F0F0 ; b.ne .byte1_have_w2
    push rax                                # [SWAR_ND]
    # Overflow guard: 0 <= xVal < 2^49 guarantees xVal*10000 + 9999 + 48 < INT64_MAX
    xor eax, eax
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 100f
    mov edi, r14d; shl edi, 5; or edi, 0xF24F381F; call a64_word_b_ne # tst xVal, #0xFFFE000000000000
100: push rax                               # [SWAR_OVF]
    # SWAR combine 4 ASCII digits -> x3 (0..9999), xVal = xVal * 10000 + x3, x9 += 4
    mov edi, 0x1200CC40; call a64_emit32    # and w0, w2, #0x0F0F0F0F
    mov edi, 0x0B000801; call a64_emit32    # add w1, w0, w0, lsl #2 (5*d)
    mov edi, 0x0B012401; call a64_emit32    # add w1, w0, w1, lsl #9 ([d0, 10*d0+d1, ..., 10*d2+d3])
    mov edi, 0x53083C23; call a64_emit32    # ubfx w3, w1, #8, #8
    mov edi, 0x53187C21; call a64_emit32    # lsr w1, w1, #24
    mov edi, 0x52800C84; call a64_emit32    # mov w4, #100
    mov edi, 0x1B040463; call a64_emit32    # madd w3, w3, w4, w1 (d4 in 0..9999)
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x9B110C00; call a64_emit32 # madd xVal, xVal, x17, x3
    mov edi, 0x91001129; call a64_emit32    # add x9, x9, #4
    mov edi, 0xEB08013F; call a64_word_b_lo # cmp x9, x8 ; b.lo .loop
    call a64_patch_b19_r13
    call a64_emit_b_ph; mov r15, rax        # [SWAR_DONE] b .done

    # .byte1_have_w2: byte 0 is already loaded in low 8 bits of w2!
    pop rdi; test edi, edi; jz 102f; call a64_patch_b19_here # [SWAR_OVF]
102: pop rdi; call a64_patch_b19_here       # [SWAR_ND]
    mov edi, 0x12001C42; call a64_emit32    # and w2, w2, #0xFF
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 0x14000002; call a64_emit32    # b +8 (skip ldrb)

    # .byte1_load:
    pop rdi; call a64_patch_b19_here        # [SWAR_TAIL]
    mov edi, 0x38401522; call a64_emit32    # ldrb w2, [x9], #1
    push r15                                # [SWAR_DONE] (+0 on stack!)

    # Fast check: is c == D1 or c == D2?
    # Both delimiters were checked to be outside the digit range.
    mov edi, 0x5100C043; call a64_emit32    # sub w3, w2, #48
    mov edi, 0x7100247F; call a64_word_b_hi    # cmp w3, #9 ; b.hi .non_digit
    push rax
    # Fast digit path: xVal = xVal * 10 + (c - 48)
    # For 0 <= val < 2^59, even 10*val + 57 fits in signed i64.
    # Use the original checked sequence for negatives and larger values.
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 10f
    mov edi, r14d; shl edi, 5; or edi, 0xF245101F; call a64_word_b_ne # tst xVal, #0xf800000000000000
    push rax                   # [DOVF] b.ne .digit_ovf
    jmp 101f
10: xor eax, eax; push rax
101: mov edi, r14d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0x8B000804; call a64_emit32 # add x4, xVal, xVal, lsl #2 (val*5)
    mov edi, r14d; or edi, 0x8B040460; call a64_emit32 # add xVal, x3, x4, lsl #1 (val*10 + d)
    mov edi, 0xEB08013F; call a64_word_b_lo    # cmp x9, x8 ; b.lo .loop
    call a64_patch_b19_r13
    call a64_emit_b_ph                      # b .done
    push rax                                # [DDONE](+0), [DOVF](+8), [NON_DIGIT](+16), [SWAR_DONE](+24)

    # .non_digit: check D1 and D2
    mov rdi, qword ptr [rsp + 16]; call a64_patch_b19_here
    mov eax, dword ptr [rsp + 32 + 48]; shl eax, 10
    mov edi, 0x7100005F; or edi, eax; call a64_word_b_eq # cmp w2, #D1
    push rax      # [SEP1](+0) b.eq .do_sep
    mov eax, dword ptr [rsp + 40 + 52]; shl eax, 10
    mov edi, 0x7100005F; or edi, eax; call a64_word_b_eq # cmp w2, #D2
    push rax      # [SEP2](+0), [SEP1](+8), [DDONE](+16), [DOVF](+24), [ND](+32), [SWAR_DONE](+40)
    # Track each operator of the checked (val * 10 + c) - 48 expression.
    mov rdi, qword ptr [rsp + 24]
    test edi, edi; jz 11f
    call a64_patch_b19_here
11: mov edi, 0xD2800144; call a64_emit32              # mov x4, #10
    mov edi, r14d; shl edi, 5; or edi, 0x9B047C00; call a64_emit32 # mul x0, xVal, x4
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov edi, r14d; shl edi, 5; or edi, 0x9B447C01; call a64_emit32 # smulh x1, xVal, x4
    mov edi, 0xEB80FC3F; call a64_emit32              # cmp x1, x0, asr #63
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, 0xAB020000; call a64_emit32              # adds x0, x0, x2 (c)
    mov edi, dword ptr [rbp - 44]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov edi, 0xF100C000; or edi, r14d; call a64_emit32 # subs xVal, x0, #48
    mov edi, dword ptr [rbp - 48]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    jmp 13f
12: mov edi, 0x8B020000; call a64_emit32
    mov edi, 0xD100C000; or edi, r14d; call a64_emit32
13: call a64_emit_b_ph; push rax            # [CHK_JMP] (+0) -> stack depth +56!

    # .do_sep: fast guarded path when 0 <= xS, xVal < 2^52 (M <= 1024 -> M*xS + xVal < 2^62 + 2^52 << INT64_MAX!)
    mov r15, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r15; call a64_patch_b19
    mov rdi, qword ptr [rsp + 16]; mov rsi, r15; call a64_patch_b19
    xor r15d, r15d                          # [SEP_SLOW] branch off (0 if unchecked)
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 14f
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xAA000000; call a64_emit32 # orr x0, xS, xVal
    mov edi, 0xF24C2C1F; call a64_word_b_ne          # tst x0, #0xFFF0000000000000 ; b.ne .sep_slow
    mov r15d, eax
14: # Fast zero-smulh separator update!
    cmp qword ptr [rsp + 56 + 8], 31; jne 141f
    # M == 31: x0 = (xVal - xS) + (xS << 5) -> 2 cycles, 0 multiplies!
    mov edi, ebx; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xCB000000; call a64_emit32 # sub x0, xVal, xS
    mov edi, ebx; shl edi, 16; or edi, 0x8B001400; call a64_emit32 # add x0, x0, xS, lsl #5
    mov ecx, dword ptr [rsp + 56 + 4]; dec ecx; shl ecx, 10
    or ecx, ebx; or ecx, 0x92400000; mov edi, ecx; call a64_emit32 # and xS, x0, #MASK
    jmp 142f
141: mov edi, r14d; shl edi, 10
    mov eax, ebx; shl eax, 5
    or edi, eax; or edi, ebx; or edi, 0x9B050000 # madd xS, xS, x5, xVal
    call a64_emit32
    mov ecx, dword ptr [rsp + 56 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
142: mov edi, 0xD2800000; or edi, r14d; call a64_emit32 # mov xVal, #0
    test r15d, r15d; jz 15f
    call a64_emit_b_ph; push rax            # [SEP_FAST_DONE] (+0) -> stack depth +64!
    # .sep_slow: exact checked s = (s * M + xVal) & MASK; xVal = 0!
    mov edi, r15d; call a64_patch_b19_here
    mov edi, ebx; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xS, x5
    mov edi, ebx; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xS, x5
    mov edi, 0xEB80FC3F; call a64_emit32              # cmp x1, x0, asr #63
    mov edi, dword ptr [rbp - 60]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, r14d; shl edi, 16; or edi, 0xAB000000; or edi, ebx; call a64_emit32 # adds xS, x0, xVal
    mov edi, dword ptr [rbp - 64]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov ecx, dword ptr [rsp + 64 + 4]; dec ecx; shl ecx, 10
    mov eax, ebx; shl eax, 5; or ecx, eax; or ecx, ebx; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, 0xD2800000; or edi, r14d; call a64_emit32 # mov xVal, #0
    pop rdi; call a64_patch_b26_here        # [SEP_FAST_DONE] -> stack depth back to +56!
15: pop rdi; call a64_patch_b26_here        # [CHK_JMP] -> stack depth +48!
    mov edi, 0xEB08013F; call a64_word_b_lo    # cmp x9, x8 ; b.lo .loop
    call a64_patch_b19_r13

    # .done: patch b_done exits
    mov r15, qword ptr [rip + g_code_len]
    add rsp, 16                                       # discard SEP2, SEP1
    pop rdi; mov rsi, r15; call a64_patch_b26         # [DDONE]
    add rsp, 16                                       # discard DOVF, ND
    pop rdi; mov rsi, r15; call a64_patch_b26         # [SWAR_DONE]
    cmp qword ptr [rsp + 56], 0; je .Ladsl_done  # fixed array
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Ladsl_empty
    mov rdi, qword ptr [rbp - 56]; call a64_set_loc
    mov edi, 6; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, 6; mov edx, 6; xor ecx, ecx
    call a64_record_trap_idx
.Ladsl_empty:
    mov rdi, qword ptr [rsp + 56]
    mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
.Ladsl_done:
    mov eax, 1
    add rsp, 96; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Ladsl_no:
    xor eax, eax
    add rsp, 96; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt F: Bulk-Reserve `Vec<i64>.push` Range Loop (`growing` kernel!) ---
# Matches `for (const i of start..end) { v.push(expr); }` where v is local scalar Vec<i64>
# and expr is simple (no calls, no reference to v). Calls HELPER_VEC_GROW ONCE before loop!
# Safety (#95): plain i64 range, no local temps, val expr has no calls and does not reference v.
a64_try_vec_push_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=xI, [4]=vec_var, [8]=val_expr, [16]=b_done

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lavpl_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov edi, ebx; call a64_var_reg_or_neg
    cmp eax, 10; jl .Lavpl_no
    mov dword ptr [rsp + 0], eax            # xI

    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lavpl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lavpl_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_EXPR_STMT; jne .Lavpl_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lavpl_no
    mov r14, qword ptr [r13 + NODE_OFF_A]; cmp r14, -1; je .Lavpl_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_METHOD; jne .Lavpl_no
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_VEC_PUSH; jne .Lavpl_no
    # Only i64 / u64 elements (8 bytes)
    mov eax, dword ptr [r14 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; jne .Lavpl_no
1:  # Receiver must be NODE_IDENT(vec_var)
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Lavpl_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lavpl_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    mov dword ptr [rsp + 4], ecx            # vec_var

    # Val expr must be simple (no calls) and not reference vec_var
    mov r15, qword ptr [r14 + NODE_OFF_B]
    mov qword ptr [rsp + 8], r15
    mov rdi, r15; call a64_expr_is_simple_no_call
    test eax, eax; jz .Lavpl_no
    mov rdi, r15; mov esi, dword ptr [rsp + 4]; call a64_node_uses_var
    test eax, eax; jnz .Lavpl_no

    # Emit: eval start -> xI, eval end -> x6 (wait: save across HELPER_VEC_GROW! Use stack!)
    call a64_expr_a
    mov edi, dword ptr [rsp + 0]; xor esi, esi; call a64_mov_rr # xI = start
    call a64_expr_b   # x0 = end
    mov eax, dword ptr [rsp + 0]; shl eax, 5
    or eax, 0xEB00001F                      # cmp xI, x0
    mov edi, eax; call a64_word_b_ge  # b.ge .done
    mov qword ptr [rsp + 16], rax

    # Reserve capacity ONCE: count = x0 - xI; min_cap = vec.len + count
    mov edi, 0xF81F0FE0; call a64_emit32    # str x0, [sp, #-16]! (save end)
    mov eax, dword ptr [rsp + 0]; shl eax, 16
    or eax, 0xCB000001                      # sub x1, x0, xI (count)
    mov edi, eax; call a64_emit32
    mov edi, dword ptr [rsp + 4]; xor esi, esi; call a64_emit_vec_ptr # x0 = &vec
    mov edi, 0xF9400402; call a64_emit32    # ldr x2, [x0, #8] (old_len)
    mov edi, 0x8B020021; call a64_emit32    # add x1, x1, x2 (new_len = min_cap)
    mov edi, 0xD2800102; call a64_emit32    # mov x2, #8
    mov edi, HELPER_VEC_GROW; call a64_helper_direct

    # Reload end -> x8, &vec -> x6, data_ptr + old_len*8 -> x7
    mov edi, 8; call a64_pop                # x8 = end
    mov edi, dword ptr [rsp + 4]; mov esi, 6; call a64_emit_vec_ptr # x6 = &vec
    mov edi, 0xA9400CC7; call a64_emit32    # ldp x7, x3, [x6] (x7=data_ptr, x3=old_len)
    mov edi, 0x8B030CE7; call a64_emit32    # add x7, x7, x3, lsl #3 (write ptr!)

    # Update vec.len = old_len + (end - start) right after loop (or compute now into x16)
    mov eax, dword ptr [rsp + 0]; shl eax, 16
    or eax, 0xCB000102                      # sub x2, x8, xI (count)
    mov edi, eax; call a64_emit32
    mov edi, 0x8B020063; call a64_emit32    # add x3, x3, x2 (new_len)
    mov edi, 0xF90004C3; call a64_emit32    # str x3, [x6, #8] (store final len!)

    # Check for NEON-vectorizable `((i + c) & MASK)` / `((c + i) & MASK)` (e.g. `growing`!)
    mov r14d, dword ptr [rsp + 0]           # xI
    mov rax, qword ptr [rsp + 8]; cmp rax, -1; je .Lavpl_scalar2x
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lavpl_scalar2x
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_AMP; jne .Lavpl_scalar2x
    mov r15d, dword ptr [rax + NODE_OFF_AUX]
    cmp r15d, TY_I64; je 20f
    cmp r15d, TY_U64; jne .Lavpl_scalar2x
20: mov rdx, qword ptr [rax + NODE_OFF_B]; cmp rdx, -1; je .Lavpl_scalar2x
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lavpl_scalar2x
    mov qword ptr [rsp + 24], rdx           # MASK node ptr
    mov rcx, qword ptr [rax + NODE_OFF_A]; cmp rcx, -1; je .Lavpl_scalar2x
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lavpl_scalar2x
    cmp dword ptr [rcx + NODE_OFF_AUX], r15d; jne .Lavpl_scalar2x
    mov edx, dword ptr [rcx + NODE_OFF_EXTRA]
    cmp edx, TOK_PLUS; je 21f
    cmp edx, TOK_PLUS_WRAP; jne .Lavpl_scalar2x
21: mov dword ptr [rsp + 32], edx           # add_tok (TOK_PLUS or TOK_PLUS_WRAP)
    mov dword ptr [rsp + 36], r15d          # aux_ty (TY_I64 or TY_U64)
    mov r8, qword ptr [rcx + NODE_OFF_A]; cmp r8, -1; je .Lavpl_scalar2x
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rcx + NODE_OFF_B]; cmp r9, -1; je .Lavpl_scalar2x
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    # One operand must be NODE_IDENT(i_var), other NODE_IDENT(c_var != i_var) or NODE_INT
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne 22f
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne 22f
    mov r13, r9; jmp 23f
22: cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lavpl_scalar2x
    cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Lavpl_scalar2x
    mov r13, r8
23: mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_IDENT; je 24f
    cmp eax, NODE_INT; jne .Lavpl_scalar2x
    mov edi, 4; mov rsi, qword ptr [r13 + NODE_OFF_A]; call a64_mov_imm64 # x4 = C
    jmp 25f
24: mov edi, dword ptr [r13 + NODE_OFF_SYM]
    cmp edi, ebx; je .Lavpl_scalar2x        # c_var != i_var
    mov esi, 4; call a64_load_var           # x4 = c
25: # Overflow guard for checked `i + c` across monotonic [xI, x8-1]: check start+c and (end-1)+c ONCE!
    xor r15d, r15d                          # [OVF1]
    xor ebx, ebx                            # [OVF2]
    cmp dword ptr [rsp + 32], TOK_PLUS_WRAP; je 26f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 26f
    mov edi, r14d; shl edi, 5; or edi, 0xAB040000; call a64_emit32 # adds x0, xI, x4
    mov edi, 6                              # b.vs (i64)
    cmp dword ptr [rsp + 36], TY_U64; jne 251f
    mov edi, 2                              # b.cs (u64)
251: call a64_emit_bcond_ph; mov r15d, eax
    mov edi, 0xD1000501; call a64_emit32    # sub x1, x8, #1
    mov edi, 0xAB040021; call a64_emit32    # adds x1, x1, x4
    mov edi, 6
    cmp dword ptr [rsp + 36], TY_U64; jne 252f
    mov edi, 2
252: call a64_emit_bcond_ph; mov ebx, eax
26: # 4-wide NEON loop: stp q0, q1, [x7], #32 (32 bytes / 4 i64s per iter!)
    # x2 already holds count = x8 - xI!
    mov edi, 0xD342FC43; call a64_emit32    # lsr x3, x2, #2 (count / 4)
    mov edi, 3; call a64_emit_cbz_ph; push rax # [SKIP_NEON]
    mov edi, r14d; shl edi, 5; or edi, 0x8B040000; call a64_emit32 # add x0, xI, x4 (v = start + c)
    mov edi, 0x91000401; call a64_emit32    # add x1, x0, #1
    mov edi, 0x4E080C04; call a64_emit32    # dup v4.2d, x0
    mov edi, 0x4E181C24; call a64_emit32    # ins v4.d[1], x1
    mov edi, 0x91000800; call a64_emit32    # add x0, x0, #2
    mov edi, 0x91000401; call a64_emit32    # add x1, x0, #1
    mov edi, 0x4E080C05; call a64_emit32    # dup v5.2d, x0
    mov edi, 0x4E181C25; call a64_emit32    # ins v5.d[1], x1
    mov edi, 0xD2800080; call a64_emit32    # mov x0, #4
    mov edi, 0x4E080C06; call a64_emit32    # dup v6.2d, x0
    mov rdx, qword ptr [rsp + 8 + 24]       # MASK node ptr (+8 for [SKIP_NEON])
    mov edi, 0; mov rsi, qword ptr [rdx + NODE_OFF_A]; call a64_mov_imm64
    mov edi, 0x4E080C07; call a64_emit32    # dup v7.2d, x0
    mov r13, qword ptr [rip + g_code_len]   # .neon4:
    WORD_PAIR 0x4E271C80, 0x4E271CA1        # and v0.16b, v4.16b, v7.16b ; and v1.16b, v5.16b, v7.16b
    WORD_PAIR 0x4EE68484, 0x4EE684A5        # add v4.2d, v4.2d, v6.2d ; add v5.2d, v5.2d, v6.2d
    mov edi, 0xAC8104E0; call a64_emit32    # stp q0, q1, [x7], #32
    mov edi, 0xF1000463; call a64_word_b_ne # subs x3, x3, #1 ; b.ne .neon4
    call a64_patch_b19_r13
    mov edi, 0x927EF443; call a64_emit32    # and x3, x2, #-4
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x8B030000; call a64_emit32 # add xI, xI, x3
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge # cmp xI, x8 ; b.ge .done
    push rax                                # [NEON_DONE] (+0), [SKIP_NEON] (+8)
    # .scalar_tail (also fallback when overflow pre-check fails!):
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [SKIP_NEON]
    test r15d, r15d; jz 27f
    mov edi, r15d; call a64_patch_b19_here  # [OVF1]
    mov edi, ebx;  call a64_patch_b19_here  # [OVF2]
27: mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 16 + 8]; call a64_emit_expr # x0 = val
    mov edi, 0xF80084E0; call a64_emit32    # str x0, [x7], #8
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here        # [NEON_DONE]
    add rsp, 8                              # discard [SKIP_NEON]
    jmp .Lavpl_done

.Lavpl_scalar2x:
    # 2x `stp` unrolled loop for general simple scalar pushes!
    # x7=write_ptr, x8=end, x17=end-1, x16=first val (never touched by simple no-call a64_emit_expr or a64_load_var!)
    mov edi, 0xD1000511; call a64_emit32    # sub x17, x8, #1
    mov edi, r14d; shl edi, 5; or edi, 0xEB11001F; call a64_word_b_ge # cmp xI, x17 ; b.ge .tail1
    push rax                                # [SKIP2]
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8 + 8]; call a64_emit_expr # x0 = val[i]
    mov edi, 0xAA0003F0; call a64_emit32    # mov x16, x0
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov rdi, qword ptr [rsp + 8 + 8]; call a64_emit_expr # x0 = val[i+1]
    mov edi, 0xA88100F0; call a64_emit32    # stp x16, x0, [x7], #16
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov edi, r14d; shl edi, 5; or edi, 0xEB11001F; call a64_word_b_lt # cmp xI, x17 ; b.lt .loop2
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here        # [SKIP2]
    # .tail1: at most 1 remaining element
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge # cmp xI, x8 ; b.ge .done
    push rax
    mov rdi, qword ptr [rsp + 8 + 8]; call a64_emit_expr
    mov edi, 0xF80084E0; call a64_emit32    # str x0, [x7], #8
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    pop rdi; call a64_patch_b19_here

.Lavpl_done:
    mov rdi, qword ptr [rsp + 16]; call a64_patch_b19_here
    mov eax, 1
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lavpl_no:
    xor eax, eax
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt G: NEON 4-Wide f64 Matrix Dot-Product Loop (`matrix` kernel!) ---
# Matches:
#   for (const j of 0..N) {
#       let dot = 0.0;
#       for (const k of 0..N) { dot += a[i * N + k] * b[k * N + j]; }
#       total += dot;
#   }
# where a, b are fixed f64[>=N*N], N is constant multiple of 4 (4..252), i is reg var, total is dReg!
a64_try_f64_matrix_jloop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=N, [4]=i_reg, [8]=a_var, [12]=b_var, [16]=total_dreg, [20]=j_var, [24]=k_var, [28]=dot_var, [32]=a_len, [40]=a_idx_node

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lafm_no
    # start == 0, end == N (constant multiple of 4, 4 <= N <= 252)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lafm_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, 4; jl .Lafm_no
    cmp rax, 252; jg .Lafm_no
    test eax, 3; jnz .Lafm_no
    mov dword ptr [rsp + 0], eax            # N
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    mov dword ptr [rsp + 20], eax           # j_var

    # Body must have 3 statements: (1) let dot = 0.0; (2) for (k of 0..N) ...; (3) total = total + dot;
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lafm_no # stmt1
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lafm_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]
    mov dword ptr [rsp + 28], eax           # dot_var
    mov rax, qword ptr [r13 + NODE_OFF_A]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Lafm_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lafm_no

    # stmt2: inner `for (k of 0..N)`
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lafm_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_FOR_RANGE; jne .Lafm_no
    mov rdi, r14; call a64_lo_range_is_plain; test eax, eax; jz .Lafm_no
    mov eax, dword ptr [r14 + NODE_OFF_SYM]
    cmp eax, dword ptr [rsp + 20]; je .Lafm_no # k != j (#95)
    mov dword ptr [rsp + 24], eax           # k_var
    mov rax, qword ptr [r14 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lafm_no
    mov rax, qword ptr [r14 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    mov ecx, dword ptr [rsp + 0]
    cmp qword ptr [rax + NODE_OFF_A], rcx; jne .Lafm_no

    # stmt3 (last): `total = total + dot` where total is in dReg (>= 32)
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Lafm_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lafm_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Lafm_no
    mov ebx, dword ptr [r15 + NODE_OFF_SYM] # total_var
    cmp ebx, A64_MAX_VARS; jae .Lafm_no
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 32; jl .Lafm_no
    sub eax, 32
    mov dword ptr [rsp + 16], eax           # total_dreg
    mov rax, qword ptr [r15 + NODE_OFF_A]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lafm_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Lafm_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Lafm_no
    mov r8, qword ptr [rax + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rax + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lafm_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lafm_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lafm_no
    mov ecx, dword ptr [rsp + 28]
    cmp dword ptr [r9 + NODE_OFF_SYM], ecx; jne .Lafm_no

    # Inspect inner k-loop body: single `dot = dot + (a[i * N + k] * b[k * N + j])`
    mov rax, qword ptr [r14 + NODE_OFF_C]; cmp rax, -1; je .Lafm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r8, qword ptr [rax + NODE_OFF_A]; cmp r8, -1; je .Lafm_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lafm_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lafm_no
    mov ecx, dword ptr [rsp + 28]
    cmp dword ptr [r8 + NODE_OFF_SYM], ecx; jne .Lafm_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lafm_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; jne .Lafm_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lafm_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ecx; jne .Lafm_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lafm_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Lafm_no
    # Left of `*`: a[i * N + k] (fixed f64[>=N*N])
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX; jne .Lafm_no
    cmp dword ptr [r10 + NODE_OFF_TYPE], TY_F64; jne .Lafm_no
    mov qword ptr [rsp + 40], r10           # a_idx_node for exact trap loc (#93)
    mov eax, dword ptr [r10 + NODE_OFF_AUX]
    movzx edx, al; cmp edx, TY_ARRAY_BASE; jb .Lafm_no
    shr eax, 16
    mov dword ptr [rsp + 32], eax           # a_len (supports non-square M x N left matrix, issue #241)
    mov ecx, dword ptr [rsp + 0]; imul ecx, ecx
    cmp eax, ecx; jb .Lafm_no
    mov eax, dword ptr [r10 + NODE_OFF_SYM]
    mov dword ptr [rsp + 8], eax            # a_var
    # Index of a must be `(i * N) + k` (i64)
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r11; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lafm_no
    mov rax, qword ptr [r11 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lafm_no
    mov rax, qword ptr [r11 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lafm_no
    mov rdx, qword ptr [rdi + NODE_OFF_B]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    mov ecx, dword ptr [rsp + 0]
    cmp qword ptr [rdx + NODE_OFF_A], rcx; jne .Lafm_no
    mov rdx, qword ptr [rdi + NODE_OFF_A]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lafm_no
    mov edi, dword ptr [rdx + NODE_OFF_SYM]
    mov esi, dword ptr [rsp + 20]; mov edx, dword ptr [rsp + 24]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lafm_no # i, j, k distinct (#95)
    push r9
    call a64_var_reg_or_neg
    pop r9
    cmp eax, 10; jl .Lafm_no
    mov dword ptr [rsp + 4], eax            # i_reg

    # Right of `*`: b[k * N + j] (fixed f64[>=N*N])
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INDEX; jne .Lafm_no
    cmp dword ptr [r10 + NODE_OFF_TYPE], TY_F64; jne .Lafm_no
    mov eax, dword ptr [r10 + NODE_OFF_AUX]
    movzx edx, al; cmp edx, TY_ARRAY_BASE; jb .Lafm_no
    shr eax, 16
    mov ecx, dword ptr [rsp + 0]; imul ecx, ecx
    cmp eax, ecx; jb .Lafm_no
    mov eax, dword ptr [r10 + NODE_OFF_SYM]
    mov dword ptr [rsp + 12], eax           # b_var
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r11; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lafm_no
    mov rax, qword ptr [r11 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, dword ptr [rsp + 20]; call a64_lo_is_ident_var; test eax, eax; jz .Lafm_no
    mov rax, qword ptr [r11 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lafm_no
    mov rdx, qword ptr [rdi + NODE_OFF_B]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lafm_no
    mov ecx, dword ptr [rsp + 0]
    cmp qword ptr [rdx + NODE_OFF_A], rcx; jne .Lafm_no
    mov rdx, qword ptr [rdi + NODE_OFF_A]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov rdi, rdx; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lafm_no

    # --- Emit NEON 4-Wide f64 Matrix Dot-Product Loop! ---
    # Check 0 <= i < floor(a_len / N) once (#241), trapping via cold stub with exact index & a_len (#93)!
    mov ebx, dword ptr [rsp + 0]            # N
    mov r14d, dword ptr [rsp + 4]           # i_reg
    xor r15d, r15d                          # [OOB_BR] = 0 if no bounds checks
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 10f
    mov eax, dword ptr [rsp + 32]           # a_len
    xor edx, edx
    div ebx                                 # eax = max_rows = floor(a_len / N)
    mov edi, 0; mov esi, eax; call a64_mov_imm64
    mov edi, r14d; shl edi, 5; or edi, 0xEB00001F; call a64_word_b_hs # cmp xI, x0 ; b.hs .oob_stub
    mov r15, rax
10:
    push r15                                # [rsp+0] = OOB_BR
    # x5 = &a[i * N] (constant across j loop!)
    mov edi, dword ptr [rsp + 8 + 8]; mov esi, 5; call a64_lea_var # x5 = &a[0]
    mov edi, 0; mov esi, ebx; shl esi, 3; call a64_mov_imm64   # x0 = N*8 (row stride in bytes!)
    mov edi, r14d; shl edi, 5; or edi, 0x9B001405; call a64_emit32 # madd x5, xI, x0, x5 (a_row)
    # x6 = &b[0], x7 = N*8 (row stride), x8 = N/4 (j tile count)
    mov edi, dword ptr [rsp + 8 + 12]; mov esi, 6; call a64_lea_var
    mov edi, 7; mov esi, ebx; shl esi, 3; call a64_mov_imm64
    mov edi, 8; mov esi, ebx; shr esi, 2; call a64_mov_imm64   # j tiles = N / 4

    # Outer j-tile loop (4 columns of b at once using NEON v0.2d, v1.2d!):
    mov r13, qword ptr [rip + g_code_len]   # .jloop:
    mov edi, 0x6F00E400; call a64_emit32    # movi v0.2d, #0
    mov edi, 0x6F00E401; call a64_emit32    # movi v1.2d, #0
    mov edi, 0xAA0503E0; call a64_emit32    # mov x0, x5 (pA = a_row)
    mov edi, 0xAA0603E1; call a64_emit32    # mov x1, x6 (pB = &b[j])
    mov edi, 2; mov esi, ebx; shr esi, 1; call a64_mov_imm64 # x2 = N / 2 (2x unrolled k!)

    # Inner 2x-unrolled k-loop (exact IEEE-754 non-contracted fmul.2d + fadd.2d!):
    mov r15, qword ptr [rip + g_code_len]   # .kloop:
    # Step k:
    mov edi, 0xFC408404; call a64_emit32    # ldr d4, [x0], #8
    mov edi, 0x4E080484; call a64_emit32    # dup v4.2d, v4.d[0]
    mov edi, 0xAD400C22; call a64_emit32    # ldp q2, q3, [x1]
    mov edi, 0x8B070021; call a64_emit32    # add x1, x1, x7
    mov edi, 0x6E62DC82; call a64_emit32    # fmul v2.2d, v4.2d, v2.2d
    mov edi, 0x6E63DC83; call a64_emit32    # fmul v3.2d, v4.2d, v3.2d
    mov edi, 0x4E62D400; call a64_emit32    # fadd v0.2d, v0.2d, v2.2d
    mov edi, 0x4E63D421; call a64_emit32    # fadd v1.2d, v1.2d, v3.2d
    # Step k+1:
    mov edi, 0xFC408404; call a64_emit32    # ldr d4, [x0], #8
    mov edi, 0x4E080484; call a64_emit32    # dup v4.2d, v4.d[0]
    mov edi, 0xAD400C22; call a64_emit32    # ldp q2, q3, [x1]
    mov edi, 0x8B070021; call a64_emit32    # add x1, x1, x7
    mov edi, 0x6E62DC82; call a64_emit32    # fmul v2.2d, v4.2d, v2.2d
    mov edi, 0x6E63DC83; call a64_emit32    # fmul v3.2d, v4.2d, v3.2d
    mov edi, 0x4E62D400; call a64_emit32    # fadd v0.2d, v0.2d, v2.2d
    mov edi, 0x4E63D421; call a64_emit32    # fadd v1.2d, v1.2d, v3.2d

    mov edi, 0xF1000442; call a64_word_b_ne    # subs x2, x2, #1 ; b.ne .kloop
    mov edi, eax; mov esi, r15d; call a64_patch_b19

    # Accumulate 4 lanes in EXACT scalar j-order into d<total_dreg>:
    # total += v0[0]; total += v0[1]; total += v1[0]; total += v1[1]
    mov r14d, dword ptr [rsp + 8 + 16]      # total_dreg
    # fadd dT, dT, d0
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x1E602800; call a64_emit32
    # dup d2, v0.d[1] (0x5E180402)
    mov edi, 0x5E180402; call a64_emit32
    # fadd dT, dT, d2
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x1E622800; call a64_emit32
    # fadd dT, dT, d1
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x1E612800; call a64_emit32
    # dup d3, v1.d[1] (0x5E180423)
    mov edi, 0x5E180423; call a64_emit32
    # fadd dT, dT, d3
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x1E632800; call a64_emit32

    # Advance x6 += 32 (4 f64 cols); subs x8, x8, #1; b.ne .jloop
    mov edi, 0x910080C6; call a64_emit32    # add x6, x6, #32
    mov edi, 0xF1000508; call a64_word_b_ne    # subs x8, x8, #1
    call a64_patch_b19_r13

    pop r15                                 # [OOB_BR]
    test r15, r15; jz .Lafm_done
    call a64_emit_b_ph; push rax            # [DONE] b .Lafm_done
    mov rdi, r15; call a64_patch_b19_here   # .oob_stub: report exact failing index & a_len (#241, #93)
    mov edi, 0; mov esi, ebx; call a64_mov_imm64                # x0 = N
    mov edi, dword ptr [rsp + 8 + 4]; shl edi, 5
    or edi, 0x9B007C01; call a64_emit32                         # mul x1, xI, x0 (i * N)
    mov edi, 2; mov esi, dword ptr [rsp + 8 + 32]; call a64_mov_imm64 # x2 = a_len
    mov edi, 0xEB02003F; call a64_emit32                        # cmp x1, x2 (unsigned)
    mov edi, 0x9A813041; call a64_emit32                        # csel x1, x2, x1, lo
    mov rdi, qword ptr [rsp + 8 + 40]; call a64_set_loc         # a[i * N + k]
    mov edi, 0xEB1F03FF; call a64_word_b_eq                     # cmp xzr, xzr ; b.eq trap_idx
    mov edi, eax; mov esi, 1; mov edx, 2; xor ecx, ecx
    call a64_record_trap_idx
    pop rdi; call a64_patch_b26_here        # [DONE]
.Lafm_done:
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lafm_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt H: 4x Unrolled i64 Matmul Inner Loop (`algo/matmulOnce`) ---
# Matches `for (const j of 0..n) { c[rowOff + j] = c[rowOff + j] +% (aik *% b[bOff + j]); }`
a64_try_i64_matmul_jloop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=c_var, [4]=b_var, [8]=rowOff_reg, [12]=bOff_reg, [16]=aik_reg, [20]=N_imm, [24]=c_idx_node, [32]=b_idx_node, [40]=oob_br

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Laim_no
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Laim_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Laim_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Laim_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Laim_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Laim_no
    mov rax, qword ptr [rax + NODE_OFF_A]
    cmp rax, 4; jl .Laim_no
    cmp rax, 4092; jg .Laim_no
    test eax, 3; jnz .Laim_no
    mov dword ptr [rsp + 20], eax           # N
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # j_var

    # Body: single NODE_INDEX_ASSIGN `c[rowOff + j] = c[rowOff + j] +% (aik *% b[bOff + j])`
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Laim_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Laim_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Laim_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Laim_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Laim_no
    cmp dword ptr [r13 + NODE_OFF_TYPE], TY_I64; jne .Laim_no
    mov qword ptr [rsp + 24], r13           # c_idx_node (#93)
    mov eax, dword ptr [r13 + NODE_OFF_AUX]
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Laim_no
    cmp edx, TY_ARRAY_BASE; jae .Laim_no    # slice `i64[]`
    mov eax, dword ptr [r13 + NODE_OFF_SYM]
    mov dword ptr [rsp + 0], eax            # c_var

    # Index of LHS: `rowOff + j` (i64, rowOff != j)
    mov r15, qword ptr [r13 + NODE_OFF_A]; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, r15; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Laim_no
    mov r8, qword ptr [r15 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Laim_no
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Laim_no
    cmp ecx, ebx; je .Laim_no               # rowOff != j (#95)
    mov dword ptr [rsp + 8], eax            # rowOff_reg

    # RHS: `c[rowOff + j] +% (aik *% b[bOff + j])`
    mov r14, qword ptr [r13 + NODE_OFF_B]; shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov rdi, r14; mov esi, TOK_PLUS_WRAP; call a64_lo_is_i64_binop; test eax, eax; jz .Laim_no
    # Left of `+%`: c[rowOff + j]
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Laim_no
    mov eax, dword ptr [rsp + 0]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Laim_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Laim_no
    mov rdi, qword ptr [r8 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, dword ptr [rsp + 8]; jne .Laim_no
    mov r8, qword ptr [r8 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Laim_no

    # Right of `+%`: `aik *% b[bOff + j]`
    mov r15, qword ptr [r14 + NODE_OFF_B]; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, r15; mov esi, TOK_STAR_WRAP; call a64_lo_is_i64_binop; test eax, eax; jz .Laim_no
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Laim_no
    cmp ecx, ebx; je .Laim_no               # aik != j (#95)
    mov dword ptr [rsp + 16], eax           # aik_reg
    mov r9, qword ptr [r15 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INDEX; jne .Laim_no
    cmp dword ptr [r9 + NODE_OFF_TYPE], TY_I64; jne .Laim_no
    mov qword ptr [rsp + 32], r9            # b_idx_node (#93)
    mov eax, dword ptr [r9 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Laim_no
    cmp edx, TY_ARRAY_BASE; jae .Laim_no
    mov eax, dword ptr [r9 + NODE_OFF_SYM]
    mov dword ptr [rsp + 4], eax            # b_var
    mov r9, qword ptr [r9 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Laim_no
    mov r8, qword ptr [r9 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Laim_no
    mov rdi, qword ptr [r9 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 10; jl .Laim_no
    cmp ecx, ebx; je .Laim_no               # bOff != j (#95)
    mov dword ptr [rsp + 12], eax           # bOff_reg

    # --- Emit Hoisted Bounds Check + 4x Unrolled ldp/madd/stp Loop! ---
    mov ebx, dword ptr [rsp + 20]           # N
    mov qword ptr [rsp + 40], 0             # oob_br = 0 if no bounds checks
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Laim_ptr
    # Check 0 <= rowOff < c.len first (j=0 LHS), then 0 <= bOff < b.len (j=0 RHS),
    # then min(c.len - rowOff, b.len - bOff) >= N with cold stub naming first failing array (#93)
    mov rdi, qword ptr [rsp + 24]; call a64_set_loc
    mov edi, dword ptr [rsp + 0]; inc edi; call a64_load_var_x2 # x2 = c.len
    mov eax, dword ptr [rsp + 8]; shl eax, 5; or eax, 0xEB02001F
    mov edi, eax; call a64_word_b_hs            # cmp rowOff, x2 (unsigned: < 0 or >= c.len)
    mov edi, eax; mov esi, dword ptr [rsp + 8]; mov edx, 2; xor ecx, ecx; call a64_record_trap_idx

    mov rdi, qword ptr [rsp + 32]; call a64_set_loc
    mov edi, dword ptr [rsp + 4]; inc edi; mov esi, 3; call a64_load_var # x3 = b.len
    mov eax, dword ptr [rsp + 12]; shl eax, 5; or eax, 0xEB03001F
    mov edi, eax; call a64_word_b_hs            # cmp bOff, x3 (unsigned: < 0 or >= b.len)
    mov edi, eax; mov esi, dword ptr [rsp + 12]; mov edx, 3; xor ecx, ecx; call a64_record_trap_idx

    mov edi, dword ptr [rsp + 8]; shl edi, 16; or edi, 0xCB000040; call a64_emit32  # sub x0, x2, rowOff (j_c)
    mov edi, dword ptr [rsp + 12]; shl edi, 16; or edi, 0xCB000061; call a64_emit32 # sub x1, x3, bOff (j_b)
    mov edi, 0xEB01001F; call a64_emit32                                             # cmp x0, x1
    mov edi, 0x9A819004; call a64_emit32                                             # csel x4, x0, x1, ls
    mov edi, ebx; shl edi, 10; or edi, 0xF100009F; call a64_word_b_lo                # cmp x4, #N ; b.lo .oob_stub
    mov qword ptr [rsp + 40], rax

.Laim_ptr:
    # x5 = &c[rowOff], x6 = &b[bOff], x7 = N/4
    mov edi, dword ptr [rsp + 0]; mov esi, 5; call a64_load_var
    mov eax, dword ptr [rsp + 8]; shl eax, 16; or eax, 0x8B000CA5; mov edi, eax; call a64_emit32 # add x5, x5, rowOff, lsl #3
    mov edi, dword ptr [rsp + 4]; mov esi, 6; call a64_load_var
    mov eax, dword ptr [rsp + 12]; shl eax, 16; or eax, 0x8B000CC6; mov edi, eax; call a64_emit32 # add x6, x6, bOff, lsl #3
    mov edi, 7; mov esi, ebx; shr esi, 2; call a64_mov_imm64 # N / 4

    mov r14d, dword ptr [rsp + 16]          # aik_reg
    # Guard against dst == src + 8 overlap where 2-element ldp reads stale b[j+1] (issue #245)
    mov edi, 0xCB0600A0; call a64_emit32    # sub x0, x5, x6
    mov edi, 0xF100201F; call a64_word_b_ne # cmp x0, #8 ; b.ne .loop4
    push rax                                # [OVL_NE]
    mov edi, 7; mov esi, ebx; call a64_mov_imm64 # x7 = N
    mov r13, qword ptr [rip + g_code_len]   # .loop1:
    mov edi, 0xF94000A0; call a64_emit32    # ldr x0, [x5]
    mov edi, 0xF84084C2; call a64_emit32    # ldr x2, [x6], #8
    mov edi, r14d; shl edi, 16; or edi, 0x9B000040; call a64_emit32 # madd x0, x2, xAik, x0
    mov edi, 0xF80084A0; call a64_emit32    # str x0, [x5], #8
    mov edi, 0xF10004E7; call a64_word_b_ne # subs x7, x7, #1 ; b.ne .loop1
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax            # [OVL_DONE]
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [OVL_NE] -> .loop4:
    mov r13, qword ptr [rip + g_code_len]   # .loop4:
    # First pair (j, j+1):
    mov edi, 0xA94004A0; call a64_emit32    # ldp x0, x1, [x5, #0]
    mov edi, 0xA9400CC2; call a64_emit32    # ldp x2, x3, [x6, #0]
    mov edi, r14d; shl edi, 16; or edi, 0x9B000040; call a64_emit32 # madd x0, x2, xAik, x0
    mov edi, r14d; shl edi, 16; or edi, 0x9B000461; call a64_emit32 # madd x1, x3, xAik, x1
    mov edi, 0xA90004A0; call a64_emit32    # stp x0, x1, [x5, #0]
    # Second pair (j+2, j+3):
    mov edi, 0xA94104A0; call a64_emit32    # ldp x0, x1, [x5, #16]
    mov edi, 0xA9410CC2; call a64_emit32    # ldp x2, x3, [x6, #16]
    mov edi, r14d; shl edi, 16; or edi, 0x9B000040; call a64_emit32 # madd x0, x2, xAik, x0
    mov edi, r14d; shl edi, 16; or edi, 0x9B000461; call a64_emit32 # madd x1, x3, xAik, x1
    mov edi, 0xA90104A0; call a64_emit32    # stp x0, x1, [x5, #16]
    mov edi, 0x910080A5; call a64_emit32    # add x5, x5, #32
    mov edi, 0x910080C6; call a64_emit32    # add x6, x6, #32
    mov edi, 0xF10004E7; call a64_word_b_ne    # subs x7, x7, #1
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b26_here        # [OVL_DONE]
    add rsp, 8                              # discard [OVL_NE]

    mov r15, qword ptr [rsp + 40]
    test r15, r15; jz .Laim_done
    call a64_emit_b_ph; push rax            # [DONE] (stack +8)
    mov rdi, r15; call a64_patch_b19_here   # .oob_stub: report first failing array & index (#93)
    mov edi, 0xEB01001F; call a64_word_b_hi # cmp x0 (j_c), x1 (j_b) ; b.hi .b_oob
    push rax                                # [B_OOB] (stack +16)
    mov rdi, qword ptr [rsp + 16 + 24]; call a64_set_loc
    mov edi, 0xEB1F03FF; call a64_word_b_eq
    mov edi, eax; mov esi, 2; mov edx, 2; xor ecx, ecx; call a64_record_trap_idx
    pop rdi; call a64_patch_b19_here        # .b_oob: (stack +8)
    mov rdi, qword ptr [rsp + 8 + 32]; call a64_set_loc
    mov edi, 0xEB1F03FF; call a64_word_b_eq
    mov edi, eax; mov esi, 3; mov edx, 3; xor ecx, ecx; call a64_record_trap_idx
    pop rdi; call a64_patch_b26_here        # [DONE] (stack +0)
.Laim_done:
    mov eax, 1
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Laim_no:
    xor eax, eax
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret

# ============================================================================
# 5. Master `while` Loop Optimizer (a64_try_while_opt)
# ============================================================================
a64_try_while_opt:
    call a64_try_trial_div_while
    test eax, eax; jnz 1f
    call a64_try_gcd_while
    test eax, eax; jnz 1f
    call a64_try_collatz_while
    test eax, eax; jnz 1f
    call a64_try_bsearch_while
    test eax, eax; jnz 1f
    call a64_try_modpow_while
    test eax, eax; jnz 1f
    call a64_try_hoare_while
    test eax, eax; jnz 1f
    call a64_try_strided_u8_fill_while
    test eax, eax; jnz 1f
    call a64_try_rand_while
    test eax, eax; jnz 1f
    call a64_try_time_mono_while
1:  ret

# --- Opt W9: 2x Ping-Pong Hoisted-Clock Monotonic `time.nowNs()` Loop (macOS ARM64) ---
# Matches:
#   while (i < limit) {
#       let cur = time.nowNs();
#       if (cur >= prev) { ok = ok + 1; }
#       prev = cur;
#       i = i + 1;
#   }
# Hoists {mul_k, mul_hi} out of the loop + single upfront overflow guard + 2x ping-pong
# (6 insns/iter: mrs cntvct_el0; mul; umulh; cmp; cinc; subs/b.ne)! 100% sound on 24MHz & 1GHz!
a64_try_time_mono_while:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    xor eax, eax; ret
1:  push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=i_var, [4]=cur_var, [8]=prev_var, [12]=ok_var, [16]=limit_node, [24]=ok_add_node

    # 1. Cond: `i < limit` (i64)
    mov r15, qword ptr [r12 + NODE_OFF_A]; cmp r15, -1; je .Latm_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, r15; mov esi, TOK_LT; call a64_lo_is_i64_binop; test eax, eax; jz .Latm_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Latm_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 0], eax # i_var
    mov r9, qword ptr [r15 + NODE_OFF_B]; mov qword ptr [rsp + 16], r9
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r10 + NODE_OFF_KIND]
    cmp ecx, NODE_INT; je 2f
    cmp ecx, NODE_IDENT; jne .Latm_no
    cmp dword ptr [r10 + NODE_OFF_SYM], eax; je .Latm_no
2:
    # 2. Body must be 4 stmts: s1=let cur=time.nowNs(), s2=if(cur>=prev){ok=ok+1}, s3=prev=cur, s4=i=i+1
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Latm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latm_no
    # s1
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Latm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Latm_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 4], eax # cur_var
    mov r8, qword ptr [r13 + NODE_OFF_A]; cmp r8, -1; je .Latm_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_CALL; jne .Latm_no
    cmp dword ptr [r8 + NODE_OFF_SYM], BUILTIN_TIME_NOW_NS; jne .Latm_no
    # s2: if (cur >= prev) { ok = ok + 1; }
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Latm_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IF; jne .Latm_no
    cmp qword ptr [r14 + NODE_OFF_C], -1; jne .Latm_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; cmp r8, -1; je .Latm_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_GE; call a64_lo_is_i64_binop; test eax, eax; jz .Latm_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 4]; call a64_lo_is_ident_var; test eax, eax; jz .Latm_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Latm_no
    mov eax, dword ptr [r10 + NODE_OFF_SYM]; mov dword ptr [rsp + 8], eax # prev_var
    # then block: single `ok = ok + 1` (must be i64, #94)
    mov r8, qword ptr [r14 + NODE_OFF_B]; cmp r8, -1; je .Latm_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Latm_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Latm_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Latm_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 12], eax # ok_var
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Latm_no
    mov qword ptr [rsp + 24], r9            # ok_add_node for overflow trap loc (#93)
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, dword ptr [rsp + 12]; call a64_lo_is_ident_var; test eax, eax; jz .Latm_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Latm_no
    cmp qword ptr [r11 + NODE_OFF_A], 1; jne .Latm_no
    # s3: prev = cur
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Latm_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_ASSIGN; jne .Latm_no
    mov eax, dword ptr [rsp + 8]; cmp dword ptr [r15 + NODE_OFF_SYM], eax; jne .Latm_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 4]; call a64_lo_is_ident_var; test eax, eax; jz .Latm_no
    # s4 (last): i = i + 1 (i64)
    movsxd rbx, dword ptr [r15 + NODE_OFF_NEXT]; cmp rbx, -1; je .Latm_no
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_ASSIGN; jne .Latm_no
    cmp dword ptr [rbx + NODE_OFF_NEXT], -1; jne .Latm_no
    mov eax, dword ptr [rsp + 0]; cmp dword ptr [rbx + NODE_OFF_SYM], eax; jne .Latm_no
    mov r8, qword ptr [rbx + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Latm_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 0]; call a64_lo_is_ident_var; test eax, eax; jz .Latm_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Latm_no
    cmp qword ptr [r10 + NODE_OFF_A], 1; jne .Latm_no
    # Distinctness & loop-invariant limit check (#94, #95): i, prev, ok distinct; cur != prev, ok; limit != i, prev, ok, cur
    mov edi, dword ptr [rsp + 0]; mov esi, dword ptr [rsp + 8]; mov edx, dword ptr [rsp + 12]
    call a64_lo_vars_distinct3; test eax, eax; jz .Latm_no
    mov eax, dword ptr [rsp + 4]
    cmp eax, dword ptr [rsp + 8];  je .Latm_no
    cmp eax, dword ptr [rsp + 12]; je .Latm_no
    mov r10, qword ptr [rsp + 16]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne 3f
    mov eax, dword ptr [r10 + NODE_OFF_SYM]
    cmp eax, dword ptr [rsp + 4];  je .Latm_no
    cmp eax, dword ptr [rsp + 8];  je .Latm_no
    cmp eax, dword ptr [rsp + 12]; je .Latm_no
3:

    # === MATCHED! Emit 2x Ping-Pong Hoisted cntvct_el0 Loop! ===
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 4f
    mov qword ptr [rip + g_bss_size], 0x61000
4:  mov rdi, qword ptr [rsp + 16]; call a64_emit_expr # x0 = limit
    mov edi, 6; xor esi, esi; call a64_mov_rr         # x6 = limit
    mov edi, dword ptr [rsp + 0]; call a64_load_var_x1 # x1 = i
    mov edi, 0xEB010003; call a64_word_b_le              # subs x3, x0, x1 (rem = limit - i)
    push rax     # [DONE] b.le .done (stack +8)

    mov edi, dword ptr [rsp + 8 + 8];  mov esi, 4; call a64_load_var # x4 = prev
    mov edi, dword ptr [rsp + 8 + 12]; mov esi, 5; call a64_load_var # x5 = ok

    # Single upfront overflow check: if ok + rem overflows -> .slow (skipped if --no-overflow-checks)
    xor eax, eax
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 41f
    mov edi, 0xAB0300A1; call a64_emit32              # adds x1, x5, x3
    mov edi, 6; call a64_emit_bcond_ph                # [SLOW1] b.vs .slow
41: push rax                                          # [SLOW1] (stack +16)

    # Load {mul_k, mul_hi} from [bss + 0x60108]; if 0, init once via HELPER_STDLIB_EXT(op=8)
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000009; call a64_emit32              # adrp x9, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418129; call a64_emit32              # add x9, x9, #0x60, lsl #12
    mov edi, 0xA950AD2A; call a64_emit32              # ldp x10, x11, [x9, #0x108]
    mov edi, 10; call a64_emit_cbnz_ph; push rax      # [HOT] cbnz x10, .hot (stack +24)
    # Cold 1-time init
    mov edi, 0xA9BF0FE6; call a64_emit32              # stp x6, x3, [sp, #-16]!
    mov edi, 0xA9BF17E4; call a64_emit32              # stp x4, x5, [sp, #-16]!
    xor edi, edi; mov esi, 8; call a64_stdlib_op
    bts qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    mov edi, HELPER_STDLIB_EXT; xor esi, esi; call a64_emit_bl_helper2
    mov edi, 0xA8C117E4; call a64_emit32              # ldp x4, x5, [sp], #16
    mov edi, 0xA8C10FE6; call a64_emit32              # ldp x6, x3, [sp], #16
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000009; call a64_emit32
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    mov edi, 0x91418129; call a64_emit32
    mov edi, 0xA950AD2A; call a64_word_cbz_x10              # ldp x10, x11, [x9, #0x108]
    push rax       # [SLOW2] cbz x10, .slow (stack +32)

    # .hot:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [HOT]
    # Handle odd rem with 1-iter prologue
    mov edi, 0xF240007F; call a64_word_b_eq              # tst x3, #1
    push rax    # [EVEN] b.eq .even (stack +40)
    mov edi, 0xD53BE040; call a64_emit32              # mrs x0, cntvct_el0
    mov edi, 0x9B0A7C00; call a64_emit32              # mul x0, x0, x10
    mov edi, 0x9BCB7C00; call a64_emit32              # umulh x0, x0, x11
    mov edi, 0xEB04001F; call a64_emit32              # cmp x0, x4
    mov edi, 0x9A85B4A5; call a64_emit32              # cinc x5, x5, ge
    mov edi, 4; xor esi, esi; call a64_mov_rr         # mov x4, x0
    mov edi, 0xF1000463; call a64_word_b_eq              # subs x3, x3, #1
    push rax    # [STORE] b.eq .store (stack +48)

    # .even: 2x ping-pong loop (6 insns/iter, 16B aligned!)
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [EVEN]
5:  test qword ptr [rip + g_code_len], 15; jz 6f
    mov edi, 0xD503201F; call a64_emit32; jmp 5b
6:  mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xD53BE040; call a64_emit32              # mrs x0, cntvct_el0
    mov edi, 0x9B0A7C00; call a64_emit32              # mul x0, x0, x10
    mov edi, 0x9BCB7C00; call a64_emit32              # umulh x0, x0, x11
    mov edi, 0xEB04001F; call a64_emit32              # cmp x0, x4
    mov edi, 0x9A85B4A5; call a64_emit32              # cinc x5, x5, ge
    mov edi, 0xD53BE044; call a64_emit32              # mrs x4, cntvct_el0
    mov edi, 0x9B0A7C84; call a64_emit32              # mul x4, x4, x10
    mov edi, 0x9BCB7C84; call a64_emit32              # umulh x4, x4, x11
    mov edi, 0xEB00009F; call a64_emit32              # cmp x4, x0
    mov edi, 0x9A85B4A5; call a64_emit32              # cinc x5, x5, ge
    mov edi, 0xF1000863; call a64_word_b_ne              # subs x3, x3, #2 ; b.ne .even
    call a64_patch_b19_r13

    # .store: write back i=limit (x6), prev=x4, ok=x5!
    pop rdi; call a64_patch_b19_here # [STORE] (stack +40)
    add rsp, 8                                        # pop [EVEN] (stack +32)
    mov edi, dword ptr [rsp + 32 + 0];  mov esi, 6; call a64_store_var
    mov edi, dword ptr [rsp + 32 + 8];  mov esi, 4; call a64_store_var
    mov edi, dword ptr [rsp + 32 + 12]; mov esi, 5; call a64_store_var
    call a64_emit_b_ph; push rax                      # [EXIT] (stack +40)

    # .slow: exact safe scalar fallback for non-24MHz/1GHz clocks or near-INT64_MAX ok
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [SLOW2]
    mov rdi, qword ptr [rsp + 24]; test rdi, rdi; jz 7f
    mov rsi, r13; call a64_patch_b19                  # [SLOW1]
7:  mov r14, qword ptr [rip + g_code_len]
    mov edi, 0xA9BF0FE6; call a64_emit32
    mov edi, 0xA9BF17E4; call a64_emit32
    xor edi, edi; mov esi, 8; call a64_stdlib_op
    bts qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    mov edi, HELPER_STDLIB_EXT; xor esi, esi; call a64_emit_bl_helper2
    mov edi, 0xA8C117E4; call a64_emit32
    mov edi, 0xA8C10FE6; call a64_emit32
    mov edi, 0xEB04001F; call a64_word_b_lt              # cmp x0, x4
    push rax     # [NOINC] b.lt
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 8f
    mov edi, 0xB10004A5; call a64_emit32              # adds x5, x5, #1
    mov rdi, qword ptr [rsp + 48 + 24]; call a64_set_loc # ok + 1 loc (#93)
    mov edi, 6; call a64_trap_ne
    jmp 9f
8:  mov edi, 0x910004A5; call a64_emit32              # add x5, x5, #1
9:  pop rdi; call a64_patch_b19_here
    mov edi, 4; xor esi, esi; call a64_mov_rr
    mov edi, 0xF1000463; call a64_word_b_ne              # subs x3, x3, #1
    call a64_patch_b19_r14
    mov edi, dword ptr [rsp + 40 + 0];  mov esi, 6; call a64_store_var
    mov edi, dword ptr [rsp + 40 + 8];  mov esi, 4; call a64_store_var
    mov edi, dword ptr [rsp + 40 + 12]; mov esi, 5; call a64_store_var

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26         # [EXIT] (stack +32)
    add rsp, 24                                       # discard [SLOW2],[HOT],[SLOW1] (stack +8)
    pop rdi; mov rsi, r13; call a64_patch_b19         # [DONE] (stack 0)
    mov eax, 1; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Latm_no:
    xor eax, eax; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W8: 10x Hybrid Scalar+NEON WyRand Reduction Loop ---
# Matches counted loops (for BOTH register and stack variables!):
#   `while (i < limit) { acc = acc (^ | +) rand.u64(); i = i + 1; }`
# Calls the 10-draws-per-pass WyRand reduction helper in stdlib_ext.
# Safety (#95): counter/acc/limit distinct, i+1 matches cond type (i64/u64), no local temps.
a64_try_rand_while:
    cmp qword ptr [rip + cg_prog_is_mt], 0  # never batch shared PRNG state in MT programs (#116)
    je 0f
    xor eax, eax
    ret
0:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=i_var, [4]=acc_var, [8]=is_add(0=xor,1=add), [16]=limit_node

    # 1. Condition: `i < limit` (i64 or u64)
    mov r15, qword ptr [r12 + NODE_OFF_A]; cmp r15, -1; je .Larw_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_BINARY; jne .Larw_no
    cmp dword ptr [r15 + NODE_OFF_EXTRA], TOK_LT; jne .Larw_no
    mov ecx, dword ptr [r15 + NODE_OFF_AUX]
    cmp ecx, TY_I64; je 1f
    cmp ecx, TY_U64; jne .Larw_no
1:  mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Larw_no
    mov edi, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 0], edi # i_var
    mov r9, qword ptr [r15 + NODE_OFF_B]; mov qword ptr [rsp + 16], r9
    mov r10, r9; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r10 + NODE_OFF_KIND]
    cmp ecx, NODE_INT; je 2f
    cmp ecx, NODE_IDENT; jne .Larw_no
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    cmp edi, dword ptr [rsp + 0]; je .Larw_no
2:
    # 2. Body must be 2 statements: `acc = acc (^|+) rand.u64();` and `i = i + 1;`
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Larw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Larw_no
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Larw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes] # r13 = stmt 1 ptr
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Larw_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes] # r14 = stmt 2 ptr
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Larw_no

    # Check stmt 1: `acc = acc (^|+) rand.u64()` (or `rand.i64()`)
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Larw_no
    mov ebx, dword ptr [r13 + NODE_OFF_SYM] # acc_var
    cmp ebx, dword ptr [rsp + 0]; je .Larw_no
    # A reduction that changes its own bound has no fixed trip count.
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Larw_bound_ok
    cmp ebx, dword ptr [r10 + NODE_OFF_SYM]; je .Larw_no
.Larw_bound_ok:
    mov dword ptr [rsp + 4], ebx
    mov rax, qword ptr [r13 + NODE_OFF_A]; cmp rax, -1; je .Larw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Larw_no
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    mov dword ptr [rsp + 8], 0
    cmp ecx, TOK_CARET; jne 30f
    mov edx, dword ptr [rax + NODE_OFF_AUX]
    cmp edx, TY_I64; je 3f
    cmp edx, TY_U64; jne .Larw_no
    jmp 3f
30: cmp ecx, TOK_PLUS; jne .Larw_no
    # The batched helper wraps and cannot report intermediate overflows.
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Larw_no
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_U64; jne .Larw_no
    mov dword ptr [rsp + 8], 1
3:  mov r10, qword ptr [rax + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Larw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Larw_no
    mov r11, qword ptr [rax + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_CALL; jne .Larw_no
    mov ecx, dword ptr [r11 + NODE_OFF_SYM]
    cmp ecx, BUILTIN_RAND_U64; je 4f
    cmp ecx, BUILTIN_RAND_I64; jne .Larw_no
4:
    # Check stmt 2: `i = i + 1`
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Larw_no
    mov ecx, dword ptr [rsp + 0]
    cmp dword ptr [r14 + NODE_OFF_SYM], ecx; jne .Larw_no
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Larw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Larw_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS; jne .Larw_no
    mov edx, dword ptr [r15 + NODE_OFF_AUX]
    cmp dword ptr [rax + NODE_OFF_AUX], edx; jne .Larw_no # counter type matches cond (#95)
    mov r10, qword ptr [rax + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Larw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Larw_no
    mov r11, qword ptr [rax + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Larw_no
    cmp qword ptr [r11 + NODE_OFF_A], 1; jne .Larw_no

    # === MATCHED! Call 64B-Aligned Dual-Cluster Scalar+NEON 10x Hybrid WyRand Reduction! ===
    mov rdi, qword ptr [rsp + 16]; call a64_emit_expr # x0 = limit
    mov edi, dword ptr [rsp + 0]; mov esi, 12; call a64_load_var # x12 = i
    mov edi, 0xEB0C0001; call a64_emit32    # subs x1, x0, x12 (rem = limit - i)
    mov edi, 13                              # b.le done (signed)
    cmp dword ptr [r15 + NODE_OFF_AUX], TY_U64
    jne .Larw_emit_skip
    mov edi, 9                               # b.ls done (unsigned)
.Larw_emit_skip:
    call a64_emit_bcond_ph; push rax
    # Store i = limit immediately (after loop completes, i == limit!)
    mov edi, dword ptr [rsp + 8]; xor esi, esi; call a64_store_var # i = x0
    # Load acc into x2, op = 22 (xor) or 23 (add) into x0, call HELPER_STDLIB_EXT
    mov edi, dword ptr [rsp + 12]; call a64_load_var_x2 # x2 = acc
    mov esi, 22
    cmp dword ptr [rsp + 16], 0             # is_add? (rsp+8+8)
    je 5f
    mov esi, 23
5:  xor edi, edi; call a64_stdlib_op        # x0 = 22 or 23
    bts qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    mov edi, HELPER_STDLIB_EXT; xor esi, esi; call a64_emit_bl_helper2
    mov edi, dword ptr [rsp + 12]; xor esi, esi; call a64_store_var # acc = x0
    pop rdi; call a64_patch_b19_here # [0]
    mov eax, 1; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; pop rbp; ret
.Larw_no:
    xor eax, eax; add rsp, 48; pop r15; pop r14; pop r13; pop rbx; pop rbp; ret

# --- Opt W1: 2x Unrolled 32-bit `udiv w` Trial Division (`primes` & `isPrime`!) ---
# Matches:
#   while (d * d <= n) {
#       if (n % d == 0) { break; | return 0; }
#       d = d + step;    (step = 1 or 2)
#   }
# Emits runtime u32 guard `cmp xN, xN, uxtw; b.ne slow64` + 2x parallel 32-bit `udiv w`!
a64_try_trial_div_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=xD, [4]=xN, [8]=step(1 or 2), [12]=is_ret0(0=break, 1=return 0), [16]=d_var, [20]=n_var
    # [24]=effective step, [32..40]=operator tokens for the checked loop

    # Do not rewrite under --no-overflow-checks so wrapping d*d follows general codegen (#136)
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Latd_no

    # Condition: `(d * d) <= n` (i64)
    mov r15, qword ptr [r12 + NODE_OFF_A]; cmp r15, -1; je .Latd_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov rdi, r15; mov esi, TOK_LE; call a64_lo_is_i64_binop; test eax, eax; jz .Latd_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Latd_no
    mov ecx, dword ptr [r8 + NODE_OFF_TOK]; mov dword ptr [rbp - 48], ecx
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    mov ebx, dword ptr [r9 + NODE_OFF_SYM]  # d_var
    cmp ebx, dword ptr [r10 + NODE_OFF_SYM]; jne .Latd_no
    mov dword ptr [rsp + 16], ebx
    mov r9, qword ptr [r15 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]  # n_var
    cmp ecx, ebx; je .Latd_no               # d != n (#95)
    mov dword ptr [rsp + 20], ecx

    # Both d and n must be in int registers
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Latd_no
    mov dword ptr [rsp + 0], eax            # xD
    mov edi, dword ptr [rsp + 20]; call a64_var_reg_or_neg; cmp eax, 10; jl .Latd_no
    mov dword ptr [rsp + 4], eax            # xN

    # Body: 2 statements: (1) if (n % d == 0) { break | return 0; } (2) d = d + step
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Latd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Latd_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Latd_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Latd_no
    # Check if cond: `(n % d) == 0`
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Latd_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Latd_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latd_no
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Latd_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Latd_no
    mov ecx, dword ptr [r9 + NODE_OFF_TOK]; mov dword ptr [rbp - 44], ecx
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    mov ecx, dword ptr [rsp + 20]; cmp dword ptr [r10 + NODE_OFF_SYM], ecx; jne .Latd_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Latd_no

    # Check if then-block: single `break;` OR single `return 0;`
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Latd_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Latd_no
    mov eax, dword ptr [r8 + NODE_OFF_KIND]
    cmp eax, NODE_BREAK; jne 1f
    mov dword ptr [rsp + 12], 0
    jmp 2f
1:  cmp eax, NODE_RETURN; jne .Latd_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; cmp r9, -1; je .Latd_no
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latd_no
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Latd_no
    mov dword ptr [rsp + 12], 1
2:
    # stmt2 (last): `d = d + step` (step = 1 or 2)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Latd_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Latd_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Latd_no
    cmp dword ptr [r14 + NODE_OFF_SYM], ebx; jne .Latd_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Latd_no
    mov ecx, dword ptr [r8 + NODE_OFF_TOK]; mov dword ptr [rbp - 40], ecx
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Latd_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Latd_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latd_no
    mov rax, qword ptr [r9 + NODE_OFF_A]
    cmp rax, 1; je 3f
    cmp rax, 2; jne .Latd_no
3:  mov dword ptr [rsp + 8], eax            # step (1 or 2)

    # --- Emit GM32 Peeling (d=2,3,5,7) + sqrt(wN) + 4x Unrolled 6k±1 Wheel (`primes`!) ---
    # Preserves 100% exact exit `xD` on both hit and prime exit, and exact 64-bit checked traps in .slow64!
    # r14d = xD, r15d = xN, ebx = orig_step (1 or 2); [rbp-68] = is_ret0, [rbp-48/-44/-40] = */,%,+ toks
    mov r14d, dword ptr [rsp + 0]           # xD
    mov r15d, dword ptr [rsp + 4]           # xN
    mov ebx,  dword ptr [rsp + 8]           # orig_step (1 or 2)

    # Guard: 0 <= n <= 0xFFFFFFFF AND (step==1 ? d==2 : d==3); else exact checked .slow64!
    mov edi, r15d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xEB20401F; call a64_word_b_ne # cmp xN, wN, uxtw ; b.ne .slow64
    push rax                                # [S1]
    cmp ebx, 1; jne .Latd_guard_s2
    mov edi, r14d; shl edi, 5; or edi, 0xF100081F; call a64_word_b_ne # cmp xD, #2 ; b.ne .slow64
    push rax                                # [S2]
    # Peel d == 2 (catches 50% of all integers in 1 cycle with ZERO udiv!)
    mov edi, r15d; shl edi, 5; or edi, 0x7100101F; call a64_word_b_lo # cmp wN, #4 ; b.lo .done
    push rax                                # [P2D]
    mov edi, r15d; shl edi, 5; or edi, 0xF240001F; call a64_word_b_eq # tst xN, #1 ; b.eq .hit0
    push rax                                # [P2H]
    mov edi, 0xD2800060; or edi, r14d; call a64_emit32 # mov xD, #3
    jmp .Latd_peel3
.Latd_guard_s2:
    mov edi, r14d; shl edi, 5; or edi, 0xF1000C1F; call a64_word_b_ne # cmp xD, #3 ; b.ne .slow64
    push rax                                # [S2]
    push 0                                  # [P2D] unused
    push 0                                  # [P2H] unused

.Latd_peel3:
    # Exact GM32 peel d == 3 (inv3 = 0xAAAAAAAB, max3 = 0x55555555): zero udiv!
    mov edi, r15d; shl edi, 5; or edi, 0x7100241F; call a64_word_b_lo # cmp wN, #9 ; b.lo .done (xD=3!)
    push rax                                # [P3D]
    mov edi, 3; mov esi, 0xAAAAAAAB; call a64_mov_imm64
    mov edi, r15d; shl edi, 5; or edi, 0x1B037C02; call a64_emit32 # mul w2, wN, w3
    mov edi, 4; mov esi, 0x55555555; call a64_mov_imm64
    mov edi, 0x6B04005F; call a64_word_b_ls # cmp w2, w4 ; b.ls .hit0 (xD=3!)
    push rax                                # [P3H]

    # Exact GM32 peel d == 5 (inv5 = 0xCCCCCCCD, max5 = 0x33333333): zero udiv!
    mov edi, r15d; shl edi, 5; or edi, 0x7100641F; call a64_word_b_lo # cmp wN, #25 ; b.lo .exit5
    push rax                                # [P5D]
    mov edi, 3; mov esi, 0xCCCCCCCD; call a64_mov_imm64
    mov edi, r15d; shl edi, 5; or edi, 0x1B037C02; call a64_emit32 # mul w2, wN, w3
    mov edi, 4; mov esi, 0x33333333; call a64_mov_imm64
    mov edi, 0x6B04005F; call a64_word_b_ls # cmp w2, w4 ; b.ls .hit_d5
    push rax                                # [P5H]

    # Exact GM32 peel d == 7 (inv7 = 0xB6DB6DB7, max7 = 0x24924924): zero udiv!
    mov edi, r15d; shl edi, 5; or edi, 0x7100C41F; call a64_word_b_lo # cmp wN, #49 ; b.lo .exit7
    push rax                                # [P7D]
    mov edi, 3; mov esi, 0xB6DB6DB7; call a64_mov_imm64
    mov edi, r15d; shl edi, 5; or edi, 0x1B037C02; call a64_emit32 # mul w2, wN, w3
    mov edi, 4; mov esi, 0x24924924; call a64_mov_imm64
    mov edi, 0x6B04005F; call a64_word_b_ls # cmp w2, w4 ; b.ls .hit_d7
    push rax                                # [P7H]

    # 77.1% of all integers exited above with ZERO udiv and ZERO fsqrt!
    # Now compute exact w5 = floor(sqrt(wN)) via ucvtf + fsqrt + fcvtmu and enter 4x 6k±1 wheel!
    mov edi, r15d; shl edi, 5; or edi, 0x1E630000; call a64_emit32 # ucvtf d0, wN
    WORD_PAIR 0x1E61C000, 0x1E710005        # fsqrt d0, d0 ; fcvtmu w5, d0
    mov edi, 0xD2800160; or edi, r14d; call a64_emit32 # mov xD, #11
    mov edi, 0x710020A6; call a64_emit32    # subs w6, w5, #8
    mov edi, r14d; shl edi, 5; or edi, 0x6B06001F; call a64_word_b_gt # cmp wD, w6 ; b.gt .wheel_tail
    push rax                                # [WT_SKIP]

    # .wheel4: 4 independent 32-bit udiv w's in flight for (d, d+2, d+6, d+8), step += 12!
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r14d; shl edi, 5; or edi, 0x11000803; call a64_emit32 # add w3, wD, #2
    mov edi, r14d; shl edi, 5; or edi, 0x11001804; call a64_emit32 # add w4, wD, #6
    mov edi, r14d; shl edi, 5; or edi, 0x11002007; call a64_emit32 # add w7, wD, #8
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0x1AC00800; call a64_emit32               # udiv w0, wN, wD
    mov edi, r15d; shl edi, 5; or edi, 0x1AC30801; call a64_emit32 # udiv w1, wN, w3
    mov edi, r15d; shl edi, 5; or edi, 0x1AC40802; call a64_emit32 # udiv w2, wN, w4
    mov edi, r15d; shl edi, 5; or edi, 0x1AC70808; call a64_emit32 # udiv w8, wN, w7
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 10
    or edi, eax; or edi, 0x1B008000; call a64_emit32               # msub w0, w0, wD, wN
    mov rax, qword ptr [rip + g_code_len]; push rax                # [H0] cbz w0, .hit0
    mov edi, 0x34000000; call a64_emit32
    mov edi, r15d; shl edi, 10; or edi, 0x1B038021; call a64_emit32 # msub w1, w1, w3, wN
    mov rax, qword ptr [rip + g_code_len]; push rax                # [H1] cbz w1, .hit1
    mov edi, 0x34000001; call a64_emit32
    mov edi, r15d; shl edi, 10; or edi, 0x1B048042; call a64_emit32 # msub w2, w2, w4, wN
    mov rax, qword ptr [rip + g_code_len]; push rax                # [H2] cbz w2, .hit2
    mov edi, 0x34000002; call a64_emit32
    mov edi, r15d; shl edi, 10; or edi, 0x1B078108; call a64_emit32 # msub w8, w8, w7, wN
    mov rax, qword ptr [rip + g_code_len]; push rax                # [H3] cbz w8, .hit3
    mov edi, 0x34000008; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91003000; call a64_emit32 # add xD, xD, #12
    mov edi, r14d; shl edi, 5; or edi, 0x6B06001F; call a64_word_b_le # cmp wD, w6 ; b.le .wheel4
    call a64_patch_b19_r13

    # .wheel_tail: at most 3 remaining wheel candidates (d, d+2, d+6) <= w5!
    # Stack top: H3(+0), H2(+8), H1(+16), H0(+24), WT_SKIP(+32)
    mov rdi, qword ptr [rsp + 32]; call a64_patch_b19_here # [WT_SKIP]
    # Candidate 0: wD <= w5
    mov edi, r14d; shl edi, 5; or edi, 0x6B05001F; call a64_word_b_gt # cmp wD, w5 ; b.gt .wheel_done
    push rax                                # [TD0]
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0x1AC00800; call a64_emit32 # udiv w0, wN, wD
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 10
    or edi, eax; or edi, 0x1B008000; call a64_emit32 # msub w0, w0, wD, wN
    mov rax, qword ptr [rip + g_code_len]; push rax  # [TH0] cbz w0, .hit0
    mov edi, 0x34000000; call a64_emit32
    # Candidate 1: wD+2 <= w5
    mov edi, r14d; shl edi, 5; or edi, 0x11000803; call a64_emit32 # add w3, wD, #2
    mov edi, 0x6B05007F; call a64_word_b_gt          # cmp w3, w5 ; b.gt .wheel_done
    push rax                                # [TD1]
    mov edi, r15d; shl edi, 5; or edi, 0x1AC30801; call a64_emit32 # udiv w1, wN, w3
    mov edi, r15d; shl edi, 10; or edi, 0x1B038021; call a64_emit32 # msub w1, w1, w3, wN
    mov rax, qword ptr [rip + g_code_len]; push rax  # [TH1] cbz w1, .hit1
    mov edi, 0x34000001; call a64_emit32
    # Candidate 2: wD+6 <= w5
    mov edi, r14d; shl edi, 5; or edi, 0x11001804; call a64_emit32 # add w4, wD, #6
    mov edi, 0x6B05009F; call a64_word_b_gt          # cmp w4, w5 ; b.gt .wheel_done
    push rax                                # [TD2]
    mov edi, r15d; shl edi, 5; or edi, 0x1AC40802; call a64_emit32 # udiv w2, wN, w4
    mov edi, r15d; shl edi, 10; or edi, 0x1B048042; call a64_emit32 # msub w2, w2, w4, wN
    mov rax, qword ptr [rip + g_code_len]; push rax  # [TH2] cbz w2, .hit2
    mov edi, 0x34000002; call a64_emit32

    # .wheel_done: restore exact exit xD = (step==1) ? (w5+1) : ((w5+1)|1)!
    # Stack top: TH2(+0), TD2(+8), TH1(+16), TD1(+24), TH0(+32), TD0(+40)
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [TD2]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [TD1]
    mov rdi, qword ptr [rsp + 40]; mov rsi, r13; call a64_patch_b19 # [TD0]
    mov edi, 0x910004A0; or edi, r14d; call a64_emit32 # add xD, x5, #1
    cmp ebx, 2; jne 105f
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0xB2400000; call a64_emit32 # orr xD, xD, #1
105: call a64_emit_b_ph; push rax           # [WDONE] (+0)

    # Cold early-exit fixups for n < 25 (.exit5) and n < 49 (.exit7)
    # Stack: WDONE(+0), TH2(+8), TD2(+16), TH1(+24), TD1(+32), TH0(+40), TD0(+48),
    #        H3(+56), H2(+64), H1(+72), H0(+80), WT_SKIP(+88),
    #        P7H(+96), P7D(+104), P5H(+112), P5D(+120), P3H(+128), P3D(+136), P2H(+144), P2D(+152), S2(+160), S1(+168)
    mov rdi, qword ptr [rsp + 120]; call a64_patch_b19_here # [P5D] .exit5:
    mov edi, 0xD28000A0; or edi, r14d; call a64_emit32      # mov xD, #5
    cmp ebx, 1; jne 106f
    mov edi, r15d; shl edi, 5; or edi, 0x7100401F; call a64_emit32 # cmp wN, #16
    mov edi, 0x52800082; call a64_emit32                           # mov w2, #4
    mov edi, r14d; shl edi, 16; or edi, r14d; or edi, 0x9A803040; call a64_emit32 # csel xD, x2, xD, lo
106: call a64_emit_b_ph; push rax           # [E5DONE] (+0 -> shift +8)

    mov rdi, qword ptr [rsp + 112]; call a64_patch_b19_here # [P7D] .exit7:
    mov edi, 0xD28000E0; or edi, r14d; call a64_emit32      # mov xD, #7
    cmp ebx, 1; jne 107f
    mov edi, r15d; shl edi, 5; or edi, 0x7100901F; call a64_emit32 # cmp wN, #36
    mov edi, 0x528000C2; call a64_emit32                           # mov w2, #6
    mov edi, r14d; shl edi, 16; or edi, r14d; or edi, 0x9A803040; call a64_emit32 # csel xD, x2, xD, lo
107: call a64_emit_b_ph; push rax           # [E7DONE] (+0 -> shift +16)

    # Cold hit stubs preserving exact smallest divisor in xD:
    # Stack (+16): E7D(+0), E5D(+8), WDONE(+16), TH2(+24), TD2(+32), TH1(+40), TD1(+48), TH0(+56), TD0(+64),
    #              H3(+72), H2(+80), H1(+88), H0(+96), WT(+104),
    #              P7H(+112), P7D(+120), P5H(+128), P5D(+136), P3H(+144), P3D(+152), P2H(+160), P2D(+168), S2(+176), S1(+184)
    mov rdi, qword ptr [rsp + 128]; call a64_patch_b19_here # [P5H] .hit_d5:
    mov edi, 0xD28000A0; or edi, r14d; call a64_word_b; push rax # [HD5] mov xD, #5 ; b .hit0 (+8)
    mov rdi, qword ptr [rsp + 120]; call a64_patch_b19_here # [P7H] .hit_d7:
    mov edi, 0xD28000E0; or edi, r14d; call a64_word_b; push rax # [HD7] mov xD, #7 ; b .hit0 (+16)
    mov rdi, qword ptr [rsp + 88];  call a64_patch_b19_here # [H3] .hit3:
    mov edi, r14d; mov esi, 7; call a64_mov_rr
    call a64_emit_b_ph; push rax                            # [HD3] b .hit0 (+24)
    mov r13, qword ptr [rip + g_code_len]                   # .hit2:
    mov rdi, qword ptr [rsp + 104]; mov rsi, r13; call a64_patch_b19 # [H2]
    mov rdi, qword ptr [rsp + 48];  mov rsi, r13; call a64_patch_b19 # [TH2]
    mov edi, r14d; mov esi, 4; call a64_mov_rr
    call a64_emit_b_ph; push rax                            # [HD2] b .hit0 (+32)
    mov r13, qword ptr [rip + g_code_len]                   # .hit1:
    mov rdi, qword ptr [rsp + 120]; mov rsi, r13; call a64_patch_b19 # [H1]
    mov rdi, qword ptr [rsp + 72];  mov rsi, r13; call a64_patch_b19 # [TH1]
    mov edi, r14d; mov esi, 3; call a64_mov_rr
    # .hit0: (fallthrough from .hit1!)
    # Stack (+48 total from WDONE base): HD2(+0), HD3(+8), HD7(+16), HD5(+24),
    #   E7D(+32), E5D(+40), WDONE(+48), TH2(+56), TD2(+64), TH1(+72), TD1(+80), TH0(+88), TD0(+96),
    #   H3(+104), H2(+112), H1(+120), H0(+128), WT(+136),
    #   P7H(+144), P7D(+152), P5H(+160), P5D(+168), P3H(+176), P3D(+184), P2H(+192), P2D(+200), S2(+208), S1(+216)
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [HD2]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [HD3]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [HD7]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [HD5]
    # Stack back to +16: E7D(+0), E5D(+8), WDONE(+16), TH2(+24)..TH0(+56)..H0(+96)..P3H(+144), P3D(+152), P2H(+160), P2D(+168), S2(+176), S1(+184)
    mov rdi, qword ptr [rsp + 56];  mov rsi, r13; call a64_patch_b19 # [TH0]
    mov rdi, qword ptr [rsp + 96];  mov rsi, r13; call a64_patch_b19 # [H0]
    mov rdi, qword ptr [rsp + 144]; mov rsi, r13; call a64_patch_b19 # [P3H]
    mov rdi, qword ptr [rsp + 160]; test edi, edi; jz 108f
    mov rsi, r13; call a64_patch_b19        # [P2H]
108: cmp dword ptr [rbp - 68], 0            # is_ret0? (rsp_orig + 12 = rbp - 80 + 12 = rbp - 68!)
    je .Latd_hit_brk
    call a64_zero_x0
    cmp qword ptr [rip + a64_inl_ret_active], 0; je 109f
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae 110f
    lea rdx, [rip + a64_inl_ret_offs]; mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp 110f
109: call a64_emit_epilogue
110: push 0                                 # [HB_DONE] = 0
    jmp .Latd_slow64
.Latd_hit_brk:
    call a64_emit_b_ph; push rax            # [HB_DONE] b .done

.Latd_slow64:
    # Exact 64-bit checked loop fallback (original step in ebx = 1 or 2)
    # Stack: HB_DONE(+0), E7D(+8), E5D(+16), WDONE(+24), [13 slots = 104 bytes], P3H(+152), P3D(+160), P2H(+168), P2D(+176), S2(+184), S1(+192)
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 192]; mov rsi, r13; call a64_patch_b19 # [S1]
    mov rdi, qword ptr [rsp + 184]; mov rsi, r13; call a64_patch_b19 # [S2]
    mov edi, r14d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0x9B007C02; call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 27f
    mov edi, r14d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0x9B407C03; call a64_emit32
    mov edi, 0xEB82FC7F; call a64_emit32
    mov edi, dword ptr [rbp - 48]; call a64_set_loc_tok  # d * d
    mov edi, 1; call a64_trap_ne
27: mov edi, r15d; shl edi, 16; or edi, 0xEB00005F; call a64_word_b_gt
    push rax    # [SD] (+0 -> shift +8)
    mov edi, dword ptr [rbp - 44]; call a64_set_loc_tok  # n % d
    mov edi, r14d; call a64_emit_cbz_ph
    mov edi, eax; mov esi, TRAP_DIV0; call a64_record_trap
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0x9AC00C02; call a64_emit32
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 10
    or edi, eax; or edi, 0x9B008042; call a64_emit32
    mov edi, 2; call a64_emit_cbz_ph; push rax       # [SH]
    mov edi, ebx; shl edi, 10; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, r14d; or edi, 0xB1000000; call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 28f
    mov edi, dword ptr [rbp - 40]; call a64_set_loc_tok  # d + step
    mov edi, 6; call a64_trap_ne
28: call a64_emit_b_ph
    call a64_patch_b26_r13
    pop rdi; call a64_patch_b19_here # [SH]
    cmp dword ptr [rbp - 68], 0
    je 31f
    call a64_zero_x0
    cmp qword ptr [rip + a64_inl_ret_active], 0; je 30f
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae 31f
    lea rdx, [rip + a64_inl_ret_offs]; mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp 31f
30: call a64_emit_epilogue
31:
    # .done: patch SD, HB_DONE, E7D, E5D, WDONE, P3D, P2D!
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [SD]
    pop rdi; test edi, edi; jz 32f; mov rsi, r13; call a64_patch_b26 # [HB_DONE]
32: pop rdi; mov rsi, r13; call a64_patch_b26 # [E7D]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [E5D]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [WDONE]
    # Remaining on stack: TH2..WT (11 slots = 88B), P7H..P5D (4 slots = 32B), P3H(8B), P3D(8B), P2H(8B), P2D(8B), S2(8B), S1(8B)
    add rsp, 128                              # discard TH2..P3H (16 slots = 128B)
    pop rdi; mov rsi, r13; call a64_patch_b19 # [P3D]
    add rsp, 8                                # discard P2H
    pop rdi; test edi, edi; jz 33f; mov rsi, r13; call a64_patch_b19 # [P2D]
33: add rsp, 16                               # discard S2, S1
    mov eax, 1
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Latd_no:
    xor eax, eax
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W2: 32-bit `udiv w` Euclidean GCD Loop (`math/gcd`!) ---
# Matches: `while (b != 0) { const t = a % b; a = b; b = t; }`
a64_try_gcd_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 32
    # [0]=xA, [4]=xB, [8]=a_var, [12]=b_var, [16]=t_var

    # Cond: `b != 0` (i64)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lagw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_NEQ; call a64_lo_is_i64_binop; test eax, eax; jz .Lagw_no
    mov r8, qword ptr [rdi + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdi + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lagw_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lagw_no
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Lagw_no
    mov ebx, dword ptr [r8 + NODE_OFF_SYM]  # b_var
    mov dword ptr [rsp + 12], ebx

    # Body: 3 stmts: (1) let t = a % b; (2) a = b; (3) b = t;
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lagw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lagw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lagw_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]
    mov dword ptr [rsp + 16], eax           # t_var
    mov r8, qword ptr [r13 + NODE_OFF_A]; cmp r8, -1; je .Lagw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Lagw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lagw_no
    mov rdi, r10; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Lagw_no
    mov ecx, dword ptr [r9 + NODE_OFF_SYM]  # a_var
    cmp ecx, ebx; je .Lagw_no               # a != b (#95)
    mov dword ptr [rsp + 8], ecx

    # stmt2: `a = b`
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lagw_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lagw_no
    cmp dword ptr [r14 + NODE_OFF_SYM], ecx; jne .Lagw_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lagw_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lagw_no

    # stmt3 (last): `b = t`
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Lagw_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lagw_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Lagw_no
    cmp dword ptr [r15 + NODE_OFF_SYM], ebx; jne .Lagw_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lagw_no
    mov edx, dword ptr [rsp + 16]; cmp dword ptr [r8 + NODE_OFF_SYM], edx; jne .Lagw_no

    # Both a and b must be in int registers
    mov edi, ecx; call a64_var_reg_or_neg; cmp eax, 10; jl .Lagw_no
    mov dword ptr [rsp + 0], eax            # xA
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Lagw_no
    mov dword ptr [rsp + 4], eax            # xB

    # --- Emit 32-bit `udiv w` Fast Path (with 64-bit fallback if a or b outside u32)! ---
    mov r14d, dword ptr [rsp + 0]           # xA
    mov r15d, dword ptr [rsp + 4]           # xB

    # cbz xB, .done
    mov edi, r15d; call a64_emit_cbz_ph; push rax # [D0]
    # orr x2, xA, xB; cmp x2, w2, uxtw; b.ne .slow64
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xAA000002; call a64_emit32 # orr x2, xA, xB
    mov edi, 0xEB22405F; call a64_word_b_ne             # cmp x2, w2, uxtw
    push rax     # [S0] b.ne .slow64

    # 32-bit hot loop (5 insns, ZERO cbz, fast 32-bit udiv w!):
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0x1AC00802; call a64_emit32 # udiv w2, wA, wB
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 10
    or edi, eax; or edi, 0x1B008042; call a64_emit32 # msub w2, w2, wB, wA
    mov edi, r14d; mov esi, r15d; call a64_mov_rr    # mov xA, xB
    mov edi, r15d; mov esi, 2; call a64_mov_rr       # mov xB, x2
    # cbnz wB, .loop32 (32-bit cbnz: 0x35000000 | r15d) — save offset BEFORE a64_emit32 clobbers rax!
    mov rax, qword ptr [rip + g_code_len]
    push rax
    mov edi, 0x35000000; or edi, r15d; call a64_emit32
    pop rdi; mov esi, r13d; call a64_patch_b19
    call a64_emit_b_ph; push rax                     # [D1] b .done

    # .slow64:
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here # [S0]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0x9AC00C02; call a64_emit32 # sdiv x2, xA, xB
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 10
    or edi, eax; or edi, 0x9B008042; call a64_emit32 # msub x2, x2, xB, xA
    mov edi, r14d; mov esi, r15d; call a64_mov_rr
    mov edi, r15d; mov esi, 2; call a64_mov_rr
    mov edi, r15d; call a64_emit_cbnz_ph
    call a64_patch_b19_r13

    # .done:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26        # [D1]
    add rsp, 8                                       # discard [S0]
    pop rdi; mov rsi, r13; call a64_patch_b19        # [D0]
    mov eax, 1
    add rsp, 32; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lagw_no:
    xor eax, eax
    add rsp, 32; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W3: Fast Checked Collatz Loop (`math/collatzSteps`!) ---
# Matches: `while (n > 1) { if (n % 2 == 0) { n = n / 2; } else { n = 3 * n + 1; } steps += 1; }`
# Since n > 1, n is positive: `n/2` is 1-cycle `lsr #1`, `3*n+1` is 2-cycle `add lsl#1; add #1`
# with hoisted overflow limit `3074457345618258602` in x16 (ZERO branch mispredictions, 100% exact trap!).
a64_try_collatz_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 32
    # [0]=xN, [4]=xSteps, [8]=n_var, [12]=steps_var
    # #136: fused (3*n+1)/2 assumes 3*n+1 does not wrap negative under --no-overflow-checks
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lacw_no

    # Cond: `n > 1` (i64)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lacw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_GT; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov r8, qword ptr [rdi + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdi + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lacw_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lacw_no
    mov ebx, dword ptr [r8 + NODE_OFF_SYM]  # n_var
    mov dword ptr [rsp + 8], ebx

    # Body: 2 stmts: (1) if (n % 2 == 0) { n = n / 2; } else { n = 3 * n + 1; }  (2) steps = steps + 1
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lacw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lacw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lacw_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; je .Lacw_no
    # Cond: `n % 2 == 0` (i64)
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_EQ; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lacw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Lacw_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r10 + NODE_OFF_A], 2; jne .Lacw_no

    # Then: single `n = n / 2`
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lacw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lacw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lacw_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lacw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_SLASH; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r9 + NODE_OFF_A], 2; jne .Lacw_no

    # Else: single `n = 3 * n + 1` (or `n * 3 + 1`, i64)
    mov r8, qword ptr [r13 + NODE_OFF_C]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BLOCK; jne 1f
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lacw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
1:  cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lacw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lacw_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lacw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov qword ptr [rbp - 48], r9            # 3 * n
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne 2f
    cmp qword ptr [r10 + NODE_OFF_A], 3; jne .Lacw_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lacw_no
    cmp dword ptr [r11 + NODE_OFF_SYM], ebx; jne .Lacw_no
    jmp 3f
2:  cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lacw_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Lacw_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r11 + NODE_OFF_A], 3; jne .Lacw_no
3:
    # stmt2 (last): `steps = steps + 1` (must be i64, #526, #596)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lacw_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lacw_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lacw_no
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_I64; jne .Lacw_no
    mov ecx, dword ptr [r14 + NODE_OFF_SYM] # steps_var
    cmp ecx, ebx; je .Lacw_no
    mov dword ptr [rsp + 12], ecx
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lacw_no
    mov qword ptr [rbp - 40], r8            # steps + 1
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lacw_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ecx; jne .Lacw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lacw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lacw_no

    # Both n and steps must be in regs (reload steps_var from [rsp+12] since a64_var_reg_or_neg clobbers rcx!)
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Lacw_no
    mov dword ptr [rsp + 0], eax            # xN
    mov edi, dword ptr [rsp + 12]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lacw_no
    mov dword ptr [rsp + 4], eax            # xSteps

    # --- Emit Checked Branchless Collatz Loop (#817) ---
    # For even n: next_n = n >> 1, delta_steps = 1.
    # For odd n > 1: (3*n + 1) is even and > 1, so fuse the odd step and next halving via
    #   (3*n + 1) / 2 = n + (n >> 1) + 1, delta_steps = 2.
    # Signed 64-bit 3*n + 1 overflows iff n is odd and n > 3074457345618258602 ((i64.MAX - 1) / 3).
    mov r14d, dword ptr [rsp + 0]           # xN
    mov r15d, dword ptr [rsp + 4]           # xSteps

    mov edi, r14d; shl edi, 5; or edi, 0xF100041F; call a64_word_b_le # cmp xN, #1
    push rax    # [DONE] b.le .done
    mov edi, 16; mov rsi, 3074457345618258602; call a64_mov_imm64 # x16 = (INT64_MAX - 1) / 3
    mov edi, 0xD2800024; call a64_emit32             # mov x4, #1
    mov edi, 0xD2800045; call a64_emit32             # mov x5, #2

    mov r13, qword ptr [rip + g_code_len]            # .cloop:
    # x2 = xN >> 1 (1 cycle)
    mov edi, r14d; shl edi, 5; or edi, 0xD341FC02; call a64_emit32 # lsr x2, xN, #1
    # x3 = xN + x2 + 1 = (3*xN + 1) / 2 (2 cycles total!)
    mov edi, r14d; shl edi, 5; or edi, 0x8B020003; call a64_emit32 # add x3, xN, x2
    mov edi, 0x91000463; call a64_emit32                           # add x3, x3, #1
    # Check overflow ONLY if odd AND xN > x16:
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 10f
    mov edi, r14d; shl edi, 5; or edi, 0xEB10001F; call a64_word_b_gt # cmp xN, x16
    push rax                  # b.gt .chk_ovf (NEVER taken in Collatz!)
    jmp 11f
10: push 0
11: mov edi, r14d; shl edi, 5; or edi, 0xF240001F; call a64_emit32 # tst xN, #1
    mov edi, r14d; or edi, 0x9A830040; call a64_emit32             # csel xN, x2, x3, eq
    mov edi, 0x9A850086; call a64_emit32                           # csel x6, x4, x5, eq (1 or 2)
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0xAB060000; call a64_emit32 # adds xSteps, xSteps, x6
    push r13
    mov rdi, qword ptr [rbp - 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    pop r13
    jmp 13f
12: mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0x8B060000; call a64_emit32 # add xSteps, xSteps, x6
13: mov edi, r14d; shl edi, 5; or edi, 0xF100041F; call a64_word_b_gt # cmp xN, #1 ; b.gt .cloop
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax                                   # [EXIT] b .done

    # Cold .chk_ovf: if xN is odd (tst xN, #1 -> ne) trap overflow, else resume!
    pop rbx                                                        # [EXIT]
    pop rdi                                                        # b.gt .chk_ovf (or 0)
    test edi, edi; jz 14f
    call a64_patch_b19_here
    mov edi, r14d; shl edi, 5; or edi, 0xF240001F; call a64_emit32 # tst xN, #1
    mov rdi, qword ptr [rbp - 48]; call a64_set_loc
    mov edi, 1; call a64_trap_ne   # b.ne trap_ovf
    # Was even (> x16), so xN = x2, steps += 1, continue loop!
    mov edi, r14d; mov esi, 2; call a64_mov_rr
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0xB1000400; call a64_emit32 # adds xSteps, xSteps, #1
    mov rdi, qword ptr [rbp - 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    mov edi, r14d; shl edi, 5; or edi, 0xF100041F; call a64_word_b_gt
    call a64_patch_b19_r13
14:
    mov r13, qword ptr [rip + g_code_len]
    mov edi, ebx; mov rsi, r13; call a64_patch_b26                 # [EXIT]
    pop rdi; mov rsi, r13; call a64_patch_b19                      # [DONE]
    mov eax, 1
    add rsp, 32; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lacw_no:
    xor eax, eax
    add rsp, 32; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W4: Fast Hoisted-Bounds Branchless Binary Search Loop (`algo/bsearch`!) ---
# Matches:
#   while (lo <= hi) {
#       const mid = lo + (hi - lo) / 2;
#       const v = xs[mid];
#       if (v == target) { return mid; }
#       if (v < target) { lo = mid + 1; } else { hi = mid - 1; }
#   }
# Hoists `lo >= 0 && hi < xs.len()` ONCE before the loop -> ZERO bounds checks & ZERO overflow checks inside!
a64_try_bsearch_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=xLo, [4]=xHi, [8]=xPtr, [12]=xLen, [16]=xTarget, [20]=lo_v, [24]=hi_v, [28]=mid_v, [32]=v_v, [36]=tgt_v
    # [40]=sub_node (hi - lo), [48]=idx_node (xs[mid])

    # Cond: `lo <= hi` (i64)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Labw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_LE; call a64_lo_is_i64_binop; test eax, eax; jz .Labw_no
    mov r8, qword ptr [rdi + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdi + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 20], eax # lo_v
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], eax # hi_v

    # Body: 4 stmts
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Labw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # stmt1: `const mid = lo + (hi - lo) / 2`
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Labw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Labw_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # mid_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 20]; call a64_lo_is_ident_var; test eax, eax; jz .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_SLASH; call a64_lo_is_i64_binop; test eax, eax; jz .Labw_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Labw_no
    cmp qword ptr [r10 + NODE_OFF_A], 2; jne .Labw_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, TOK_MINUS; call a64_lo_is_i64_binop; test eax, eax; jz .Labw_no
    mov qword ptr [rsp + 40], r10           # hi - lo node for overflow trap loc (#93)
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r11; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Labw_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r11; mov esi, dword ptr [rsp + 20]; call a64_lo_is_ident_var; test eax, eax; jz .Labw_no

    # stmt2: `const v = xs[mid]` (i64 slice!)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Labw_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov rdi, r14; call a64_lo_is_local_let; test eax, eax; jz .Labw_no
    mov eax, dword ptr [r14 + NODE_OFF_SYM]; mov dword ptr [rsp + 32], eax # v_v
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_TYPE], TY_I64; jne .Labw_no
    mov qword ptr [rsp + 48], r8            # xs[mid] node for bounds trap loc (#93)
    mov eax, dword ptr [r8 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Labw_no
    cmp edx, TY_ARRAY_BASE; jae .Labw_no
    mov ebx, dword ptr [r8 + NODE_OFF_SYM]  # xs slice var_id
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Labw_no

    # stmt3: `if (v == target) { return mid; }`
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Labw_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_IF; jne .Labw_no
    cmp qword ptr [r15 + NODE_OFF_C], -1; jne .Labw_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 32]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Labw_no
    mov eax, dword ptr [r10 + NODE_OFF_SYM]; mov dword ptr [rsp + 36], eax # target_v
    mov r8, qword ptr [r15 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Labw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_RETURN; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Labw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Labw_no

    # stmt4 (last): `if (v < target) { lo = mid + 1; } else { hi = mid - 1; }`
    movsxd r15, dword ptr [r15 + NODE_OFF_NEXT]; cmp r15, -1; je .Labw_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_IF; jne .Labw_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Labw_no
    cmp qword ptr [r15 + NODE_OFF_C], -1; je .Labw_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_LT; jne .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 32]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Labw_no
    mov eax, dword ptr [rsp + 36]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Labw_no
    # Then: `lo = mid + 1`
    mov r8, qword ptr [r15 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Labw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Labw_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Labw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS; jne .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Labw_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Labw_no
    cmp qword ptr [r10 + NODE_OFF_A], 1; jne .Labw_no
    # Else: `hi = mid - 1`
    mov r8, qword ptr [r15 + NODE_OFF_C]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BLOCK; jne 1f
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Labw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
1:  cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Labw_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Labw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Labw_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_MINUS; jne .Labw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Labw_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Labw_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Labw_no
    cmp qword ptr [r10 + NODE_OFF_A], 1; jne .Labw_no

    # Distinctness check (#95): lo, hi, target distinct, and target != mid, target != v
    mov edi, dword ptr [rsp + 20]; mov esi, dword ptr [rsp + 24]; mov edx, dword ptr [rsp + 36]
    call a64_lo_vars_distinct3; test eax, eax; jz .Labw_no
    mov eax, dword ptr [rsp + 36]
    cmp eax, dword ptr [rsp + 28]; je .Labw_no
    cmp eax, dword ptr [rsp + 32]; je .Labw_no

    # Check all vars live in registers!
    mov edi, dword ptr [rsp + 20]; call a64_var_reg_or_neg; cmp eax, 10; jl .Labw_no
    mov dword ptr [rsp + 0], eax            # xLo
    mov edi, dword ptr [rsp + 24]; call a64_var_reg_or_neg; cmp eax, 10; jl .Labw_no
    mov dword ptr [rsp + 4], eax            # xHi
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Labw_no
    mov dword ptr [rsp + 8], eax            # xPtr
    lea edi, [ebx + 1]; call a64_var_reg_or_neg; cmp eax, 10; jl .Labw_no
    mov dword ptr [rsp + 12], eax           # xLen
    mov edi, dword ptr [rsp + 36]; call a64_var_reg_or_neg; cmp eax, 10; jl .Labw_no
    mov dword ptr [rsp + 16], eax           # xTarget

    # --- Emit Ultra-Tight Branchless Binary Search Loop (ONLY 9 instructions, ZERO bounds/ovf inside)! ---
    mov r14d, dword ptr [rsp + 0]           # xLo
    mov r15d, dword ptr [rsp + 4]           # xHi
    # Entry guard: if lo > hi -> .done
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_gt # cmp xLo, xHi
    push rax    # [DONE] b.gt .done
    # Hoisted bounds check ONCE: if lo < 0 || hi >= len, branch to checked slow loop (never false-trap!)
    xor r13d, r13d
    xor ebx, ebx
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 10f
    mov edi, r14d; shl edi, 5; or edi, 0xF100001F; call a64_word_b_lt # cmp xLo, #0
    mov r13, rax                            # [SLOW1] b.lt .bs_slow
    mov eax, dword ptr [rsp + 8 + 12]; shl eax, 16
    mov edi, r15d; shl edi, 5; or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs # cmp xHi, xLen
    mov rbx, rax                            # [SLOW2] b.hs .bs_slow
10:
    push r13                                # [rsp+16]=SLOW1
    push rbx                                # [rsp+8]=SLOW2
    mov ebx, dword ptr [rsp + 24 + 8]       # xPtr
    mov ecx, dword ptr [rsp + 24 + 16]      # xTarget
    push rcx                                # [rsp+0]=xTarget, [rsp+8]=SLOW2, [rsp+16]=SLOW1, [rsp+24]=DONE

    mov r13, qword ptr [rip + g_code_len]   # .bsloop:
    # sub x2, xHi, xLo; add x0, xLo, x2, lsr #1  (x0 = mid!)
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCB000002; call a64_emit32 # sub x2, xHi, xLo
    mov eax, r14d; shl eax, 5
    mov edi, 0x8B420400; or edi, eax; call a64_emit32 # add x0, xLo, x2, lsr #1
    # ldr x3, [xPtr, x0, lsl #3]  (x3 = xs[mid])
    mov edi, ebx; shl edi, 5; or edi, 0xF8607803; call a64_emit32
    # add x4, x0, #1; sub x5, x0, #1  (executed in parallel with ldr!)
    mov edi, 0x91000404; call a64_emit32
    mov edi, 0xD1000405; call a64_emit32
    # cmp x3, xTarget; b.eq .found
    mov ecx, dword ptr [rsp]
    mov edi, ecx; shl edi, 16; or edi, 0xEB00007F; call a64_word_b_eq # cmp x3, xTarget
    push rax     # [FOUND1] b.eq .found
    # csel xLo, x4, xLo, lt (11); csel xHi, xHi, x5, lt (11)
    mov edi, r14d; shl edi, 16; or edi, r14d; or edi, 0x9A80B080; call a64_emit32 # csel xLo, x4, xLo, lt
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0x9A85B000; call a64_emit32  # csel xHi, xHi, x5, lt
    # cmp xLo, xHi; b.le .bsloop
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_le
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax                     # [NOTFOUND1] b .done

    # .bs_slow: checked binary search when initial lo < 0 or hi >= len
    xor eax, eax
    push rax                                         # [FOUND2] placeholder (0 if no bounds checks)
    push rax                                         # [NOTFOUND2] placeholder
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 15f
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 48]; mov rsi, r13; call a64_patch_b19 # [SLOW1]
    mov rdi, qword ptr [rsp + 40]; mov rsi, r13; call a64_patch_b19 # [SLOW2]
    # subs x2, xHi, xLo ; b.vs trap_ovf
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xEB000002; call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov rdi, qword ptr [rsp + 64 + 40]; call a64_set_loc # hi - lo loc (#93)
    mov edi, 6; call a64_trap_ne                     # b.vs trap_ovf
12: mov eax, r14d; shl eax, 5
    mov edi, 0x8B420400; or edi, eax; call a64_emit32 # add x0, xLo, x2, lsr #1
    # cmp x0, xLen ; b.hs trap_idx(x0, xLen)
    mov rdi, qword ptr [rsp + 64 + 48]; call a64_set_loc # xs[mid] loc (#93)
    mov eax, dword ptr [rsp + 64 + 12]; shl eax, 16
    mov edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; xor esi, esi; mov edx, dword ptr [rsp + 64 + 12]; xor ecx, ecx; call a64_record_trap_idx
    mov edi, ebx; shl edi, 5; or edi, 0xF8607803; call a64_emit32 # ldr x3, [xPtr, x0, lsl #3]
    mov edi, 0x91000404; call a64_emit32             # add x4, x0, #1
    mov edi, 0xD1000405; call a64_emit32             # sub x5, x0, #1
    mov ecx, dword ptr [rsp + 32]                    # xTarget
    mov edi, ecx; shl edi, 16; or edi, 0xEB00007F; call a64_word_b_eq
    mov qword ptr [rsp + 8], rax                     # [FOUND2]
    mov edi, r14d; shl edi, 16; or edi, r14d; or edi, 0x9A80B080; call a64_emit32
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0x9A85B000; call a64_emit32
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_le
    call a64_patch_b19_r13
    call a64_emit_b_ph; mov qword ptr [rsp + 0], rax # [NOTFOUND2]
15:
    # .found: x0 ALREADY holds mid! Return immediately!
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [FOUND1]
    mov rdi, qword ptr [rsp + 8]; test rdi, rdi; jz 16f
    mov rsi, r13; call a64_patch_b19                 # [FOUND2]
16: cmp qword ptr [rip + a64_inl_ret_active], 0; je 20f
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae 21f
    lea rdx, [rip + a64_inl_ret_offs]; mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp 21f
20: call a64_emit_epilogue
21:
    # .done:
    mov r13, qword ptr [rip + g_code_len]
    pop rdi; test rdi, rdi; jz 22f
    mov rsi, r13; call a64_patch_b26                 # [NOTFOUND2]
22: add rsp, 8                                       # discard [FOUND2]
    pop rdi; mov rsi, r13; call a64_patch_b26        # [NOTFOUND1]
    add rsp, 32                                      # discard FOUND1, xTarget, SLOW2, SLOW1
    pop rdi; mov rsi, r13; call a64_patch_b19        # [DONE]
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Labw_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# ============================================================================
# 6. Wave 4 Precision Passes: mod-LCG, Lomuto/Hoare Quicksort, Radix Hist/LCG, modPow
# ============================================================================

# Reduce a constant-coefficient recurrence with a variable addend.
# Match s = (s * C + i) % D followed by s = s ^ (s >> K).
a64_try_mod_lcg_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=xI, [4]=xS, [8]=C, [16]=D, [24]=K, [32]=multiply token, [36]=add token

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Laml_no
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Laml_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # i_var
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Laml_no
    mov dword ptr [rsp + 0], eax            # xI

    # Body: 2 stmts: (1) s = (s * C + i) % D; (2) s = s ^ (s >> K)
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Laml_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Laml_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Laml_no
    mov r14d, dword ptr [r13 + NODE_OFF_SYM] # s_var
    cmp r14d, ebx; je .Laml_no               # s != i (#95)
    mov edi, r14d; call a64_var_reg_or_neg; cmp eax, 10; jl .Laml_no
    mov dword ptr [rsp + 4], eax            # xS

    # RHS of stmt1: `((s * C) + i) % D` (i64)
    mov r8, qword ptr [r13 + NODE_OFF_A]; cmp r8, -1; je .Laml_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Laml_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Laml_no
    mov rax, qword ptr [r9 + NODE_OFF_A]
    cmp rax, 2; jl .Laml_no
    cmp rax, 0x3FFFFFFF; jg .Laml_no        # D <= 2^30-1
    mov qword ptr [rsp + 16], rax           # D
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Laml_no
    mov eax, dword ptr [r9 + NODE_OFF_TOK]; mov dword ptr [rsp + 36], eax
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Laml_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Laml_no
    mov eax, dword ptr [r10 + NODE_OFF_TOK]; mov dword ptr [rsp + 32], eax
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r11; mov esi, r14d; call a64_lo_is_ident_var; test eax, eax; jz .Laml_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Laml_no
    mov rax, qword ptr [r11 + NODE_OFF_A]
    cmp rax, 1; jl .Laml_no
    cmp rax, 65535; jg .Laml_no
    mov qword ptr [rsp + 8], rax            # C

    # stmt2 (last): `s = s ^ (s >> K)` (i64)
    movsxd r15, dword ptr [r13 + NODE_OFF_NEXT]; cmp r15, -1; je .Laml_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_ASSIGN; jne .Laml_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Laml_no
    cmp dword ptr [r15 + NODE_OFF_SYM], r14d; jne .Laml_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_CARET; call a64_lo_is_i64_binop; test eax, eax; jz .Laml_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, r14d; call a64_lo_is_ident_var; test eax, eax; jz .Laml_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_SHR; call a64_lo_is_i64_binop; test eax, eax; jz .Laml_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Laml_no
    cmp dword ptr [r10 + NODE_OFF_SYM], r14d; jne .Laml_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Laml_no
    mov rax, qword ptr [r10 + NODE_OFF_A]
    cmp rax, 1; jl .Laml_no
    cmp rax, 63; jg .Laml_no
    mov qword ptr [rsp + 24], rax           # K

    # Only match if start == 0 and end is constant <= 2^30 (guarantees 0 <= s*C+i < 2^46 << INT64_MAX!)
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Laml_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Laml_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Laml_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 0; jle .Laml_no
    cmp rcx, 0x40000000; jg .Laml_no
    mov qword ptr [rsp + 40], rcx           # N_end

    # With 0 <= s < D initially, each xor leaves 0 <= s < 2*D.
    # Therefore x = s*C + i is below 2*D*C + N and fits in i64.
    # For M = ceil(2^64/D), high64(low64(x*M)*D) gives x % D
    # whenever x * (M*D - 2^64) < 2^64. Check the upper bound once.
    mov r8, qword ptr [rsp + 16]            # D
    mov rax, -1; xor edx, edx; div r8       # rax = floor((2^64-1)/D), rdx = rem
    lea r9, [rax + 1]                       # M = ceil(2^64 / D)
    lea r10, [r8 - 1]; sub r10, rdx         # e = M*D - 2^64
    # hi = (2*D) * C + N (since s ^ (s>>K) < 2*D!)
    mov rax, r8; shl rax, 1
    imul rax, qword ptr [rsp + 8]
    add rax, qword ptr [rsp + 40]           # hi
    mul r10                                 # rdx:rax = hi * e
    test rdx, rdx; jnz .Laml_no
    mov qword ptr [rsp + 48], r9

    mov r14d, dword ptr [rsp + 0]           # xI
    mov r15d, dword ptr [rsp + 4]           # xS
    mov edi, r14d; xor esi, esi; call a64_mov_imm64 # xI = 0
    mov edi, 8; mov rsi, qword ptr [rsp + 40]; call a64_mov_imm64 # x8 = N_end
    mov edi, 5; mov rsi, qword ptr [rsp + 48]; call a64_mov_imm64 # x5 = Lemire M
    mov edi, 6; mov rsi, qword ptr [rsp + 16]; call a64_mov_imm64 # x6 = D
    mov edi, 7; mov rsi, qword ptr [rsp + 8];  call a64_mov_imm64 # x7 = C

    # Use the signed loop for negative or large initial values.
    mov edi, r15d; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_hs # cmp xS, x6
    push rax

    # Compute low64(C*M) once and carry low64(i*M) in x2. This
    # removes one dependent multiply per trip, including the first.
    mov edi, 0x9B057CE3; call a64_emit32    # mul x3, x7, x5
    mov edi, 0xAA1F03E2; call a64_emit32    # mov x2, xzr
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r15d; shl edi, 5; or edi, 0x9B030800; call a64_emit32 # madd x0, xS, x3, x2
    mov edi, 0x9BC67C00; or edi, r15d; call a64_emit32 # umulh xS, x0, x6
    mov edi, 0x8B050042; call a64_emit32    # add x2, x2, x5
    mov ecx, dword ptr [rsp + 8 + 24]; shl ecx, 10  # +8 for pushed rax!
    mov eax, r15d; shl eax, 16; mov edx, r15d; shl edx, 5
    or ecx, eax; or ecx, edx; or ecx, r15d; or ecx, 0xCA400000 # eor xS, xS, xS, lsr #K
    mov edi, ecx; call a64_emit32
    # xI += 1; cmp xI, x8; b.lt .fast
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax                    # [DONE] b .done

    # .fix_first: run checked signed iterations; rejoin .fast once 0 <= xS < D and trips remain (#629, #817)
    mov rdi, qword ptr [rsp + 8]; call a64_patch_b19_here
    mov rbx, qword ptr [rip + g_code_len]           # .slow_loop:
    mov edi, r15d; shl edi, 5; or edi, 0x9B077C00; call a64_emit32 # mul x0, xS, x7
    mov edi, r15d; shl edi, 5; or edi, 0x9B477C03; call a64_emit32 # smulh x3, xS, x7
    mov edi, 0xEB80FC7F; call a64_emit32
    mov edi, dword ptr [rsp + 16 + 32]; call a64_set_loc_tok
    mov edi, 1; call a64_trap_ne
    mov edi, r14d; shl edi, 16; or edi, 0xAB000000; call a64_emit32 # adds x0, x0, xI
    mov edi, dword ptr [rsp + 16 + 36]; call a64_set_loc_tok
    mov edi, 6; call a64_trap_ne
    mov edi, 0x9AC60C02; call a64_emit32                           # sdiv x2, x0, x6
    mov edi, 0x9B060040; or edi, r15d; or edi, 0x00008000; call a64_emit32 # msub xS, x2, x6, x0
    mov ecx, dword ptr [rsp + 16 + 24]; shl ecx, 10
    mov eax, r15d; shl eax, 16; mov edx, r15d; shl edx, 5
    or ecx, eax; or ecx, edx; or ecx, r15d; or ecx, 0xCA800000     # eor xS, xS, xS, asr #K
    mov edi, ecx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge            # cmp xI, x8 ; b.ge .done
    push rax                                                                     # [SDONE]
    mov edi, r15d; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_hs            # cmp xS, x6 ; b.hs .slow_loop
    mov edi, eax; mov esi, ebx; call a64_patch_b19
    # 0 <= xS < D and xI < x8: restore x3 = low64(C*M) and x2 = low64(xI*M), then rejoin .fast!
    mov edi, 0x9B057CE3; call a64_emit32                                         # mul x3, x7, x5
    mov edi, r14d; shl edi, 5; or edi, 0x9B057C02; call a64_emit32               # mul x2, xI, x5
    mov edi, r13d; call a64_emit_b_to                                            # b .fast

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19 # [SDONE]
    pop rdi; mov rsi, r13; call a64_patch_b26 # [DONE]
    add rsp, 8
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Laml_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt J: Hoisted-Bounds Lomuto Partition Loop (`quick` kernel!) ---
# Matches `for (const i of left..right) { if (a[i] < pivot) { const tmp = a[i]; a[i] = a[p]; a[p] = tmp; p += 1; } }`
a64_try_lomuto_partition:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=xI, [4]=xPtr, [8]=xLen, [12]=xPivot, [16]=xP, [20]=a_var, [24]=p_var, [28]=tmp_var, [32]=piv_var

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lalp_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # i_var
    mov edi, ebx; call a64_var_reg_or_neg; cmp eax, 10; jl .Lalp_no
    mov dword ptr [rsp + 0], eax            # xI

    # Body: single NODE_IF (no else)
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lalp_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lalp_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lalp_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lalp_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Lalp_no

    # Cond: `a[i] < pivot`
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lalp_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_LT; jne .Lalp_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Lalp_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INDEX; jne .Lalp_no
    mov qword ptr [rbp - 40], r9            # a[i] in the condition
    cmp dword ptr [r9 + NODE_OFF_TYPE], TY_I64; jne .Lalp_no
    mov eax, dword ptr [r9 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Lalp_no
    cmp edx, TY_ARRAY_BASE; jae .Lalp_no
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 20], eax # a_var
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Lalp_no
    mov rdi, qword ptr [r8 + NODE_OFF_B]; call a64_try_ireg
    cmp eax, 10; jl .Lalp_no
    mov dword ptr [rsp + 12], eax           # xPivot
    mov dword ptr [rsp + 32], ecx           # piv_var (#95)

    # Then block: 4 stmts:
    # (1) let tmp = a[i]; (2) a[i] = a[p]; (3) a[p] = tmp; (4) p = p + 1;
    mov rax, qword ptr [r13 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]; cmp r14, -1; je .Lalp_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov rdi, r14; call a64_lo_is_local_let; test eax, eax; jz .Lalp_no
    mov eax, dword ptr [r14 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # tmp_var
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lalp_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lalp_no

    # stmt2: `a[i] = a[p]`
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]; cmp r14, -1; je .Lalp_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lalp_no
    cmp dword ptr [r14 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lalp_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r14 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lalp_no
    mov r8, qword ptr [r14 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lalp_no
    mov qword ptr [rbp - 48], r8            # a[p] in the swap
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], eax # p_var

    # stmt3: `a[p] = tmp`
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]; cmp r14, -1; je .Lalp_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lalp_no
    cmp dword ptr [r14 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lalp_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r14 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r14 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lalp_no

    # stmt4 (last): `p = p + 1`
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]; cmp r14, -1; je .Lalp_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lalp_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lalp_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r14 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lalp_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lalp_no
    mov eax, dword ptr [rsp + 24]
    cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Lalp_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lalp_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lalp_no

    # Distinctness (#95): i, p, pivot must all be distinct, and p != tmp
    mov edi, ebx; mov esi, dword ptr [rsp + 24]; mov edx, dword ptr [rsp + 32]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lalp_no
    mov eax, dword ptr [rsp + 24]; cmp eax, dword ptr [rsp + 28]; je .Lalp_no

    # Check a.ptr, a.len, p live in registers
    mov edi, dword ptr [rsp + 20]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lalp_no
    mov dword ptr [rsp + 4], eax            # xPtr
    mov edi, dword ptr [rsp + 20]; inc edi; call a64_var_reg_or_neg; cmp eax, 10; jl .Lalp_no
    mov dword ptr [rsp + 8], eax            # xLen
    mov edi, dword ptr [rsp + 24]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lalp_no
    mov dword ptr [rsp + 16], eax           # xP

    # --- Emit Hoisted-Bounds Ultra-Tight Lomuto Partition Loop (ZERO bounds checks inside)! ---
    call a64_expr_a
    mov edi, dword ptr [rsp + 0]; xor esi, esi; call a64_mov_rr # xI = left
    call a64_expr_b
    mov edi, 8; xor esi, esi; call a64_mov_rr # x8 = right

    mov r14d, dword ptr [rsp + 0]           # xI
    mov r15d, dword ptr [rsp + 16]          # xP
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_ge # cmp xI, x8
    push rax    # [DONE] b.ge .done

    # Hoisted bounds check ONCE: if !(0 <= left && right <= len && 0 <= p && p <= left),
    # branch to a checked slow loop instead of trapping falsely!
    xor eax, eax
    push rax; push rax; push rax; push rax          # [rsp+0..24] = SLOW4..SLOW1, [rsp+32] = DONE
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 10f
    mov edi, r14d; shl edi, 5; or edi, 0xF100001F; call a64_word_b_lt # cmp left, #0
    mov qword ptr [rsp + 24], rax                   # SLOW1
    mov eax, dword ptr [rsp + 40 + 8]; shl eax, 16; or eax, 0xEB00011F # cmp right, xLen
    mov edi, eax; call a64_word_b_hi
    mov qword ptr [rsp + 16], rax                   # SLOW2
    mov edi, r15d; shl edi, 5; or edi, 0xF100001F; call a64_word_b_lt # cmp p, #0
    mov qword ptr [rsp + 8], rax                    # SLOW3
    mov edi, r14d; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_gt # cmp p, left
    mov qword ptr [rsp + 0], rax                    # SLOW4
10:
    mov ebx, dword ptr [rsp + 40 + 4]               # xPtr
    mov ecx, dword ptr [rsp + 40 + 12]              # xPivot
    push rcx                                        # [rsp+0]=xPivot, [rsp+8..32]=SLOW4..1, [rsp+40]=DONE

    # Tight pointer-based loop: x5 = &a[i], x6 = &a[p], x7 = &a[right]
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x8B000C05; call a64_emit32 # add x5, xPtr, xI, lsl #3
    mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x8B000C06; call a64_emit32 # add x6, xPtr, xP, lsl #3
    mov eax, ebx; shl eax, 5; mov edi, 0x8B080C07; or edi, eax; call a64_emit32 # add x7, xPtr, x8, lsl #3

    mov r13, qword ptr [rip + g_code_len]            # .loop (100% BRANCHLESS Lomuto swap!):
    mov edi, 0xF94000A0; call a64_emit32             # ldr x0, [x5]
    mov edi, 0xF94000C1; call a64_emit32             # ldr x1, [x6]
    mov ecx, dword ptr [rsp]                         # xPivot
    mov edi, ecx; shl edi, 16; or edi, 0xEB00001F; call a64_emit32 # cmp x0, xPivot
    mov edi, 0x9A80B022; call a64_emit32             # csel x2, x1, x0, lt
    mov edi, 0x9A81B003; call a64_emit32             # csel x3, x0, x1, lt
    mov edi, 0xF80084A2; call a64_emit32             # str x2, [x5], #8
    mov edi, 0xF90000C3; call a64_emit32             # str x3, [x6]
    mov edi, 0x9A9FA7E4; call a64_emit32             # cset x4, lt
    mov edi, 0x8B040CC6; call a64_emit32             # add x6, x6, x4, lsl #3
    mov edi, 0xEB0700BF; call a64_word_b_lo             # cmp x5, x7 ; b.lo .loop
    call a64_patch_b19_r13
    # Recompute xP = (x6 - xPtr) >> 3
    mov edi, ebx; shl edi, 16; or edi, 0xCB0000C0; call a64_emit32 # sub x0, x6, xPtr
    mov edi, 0xD343FC00; or edi, r15d; call a64_emit32             # lsr xP, x0, #3

    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 15f
    call a64_emit_b_ph; push rax                     # [FAST_DONE] b .done
    mov r13, qword ptr [rip + g_code_len]            # .lp_slow:
    mov rdi, qword ptr [rsp + 40]; mov rsi, r13; call a64_patch_b19 # SLOW1
    mov rdi, qword ptr [rsp + 32]; mov rsi, r13; call a64_patch_b19 # SLOW2
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # SLOW3
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # SLOW4
    # Checked a[i]
    mov rdi, qword ptr [rbp - 40]; call a64_set_loc
    mov eax, dword ptr [rsp + 56 + 8]; shl eax, 16   # xLen
    mov edi, r14d; shl edi, 5; or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; mov esi, r14d; mov edx, dword ptr [rsp + 56 + 8]; xor ecx, ecx; call a64_record_trap_idx
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8607800; call a64_emit32 # ldr x0, [xPtr, xI, lsl #3]
    mov ecx, dword ptr [rsp + 8]                     # xPivot
    mov edi, ecx; shl edi, 16; or edi, 0xEB00001F; call a64_word_b_ge # cmp x0, xPivot ; b.ge .slow_nx
    push rax                                         # [SLOW_NX]
    # Checked a[p]
    mov rdi, qword ptr [rbp - 48]; call a64_set_loc
    mov eax, dword ptr [rsp + 64 + 8]; shl eax, 16
    mov edi, r15d; shl edi, 5; or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; mov esi, r15d; mov edx, dword ptr [rsp + 64 + 8]; xor ecx, ecx; call a64_record_trap_idx
    mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8607801; call a64_emit32 # ldr x1, [xPtr, xP, lsl #3]
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8207801; call a64_emit32 # str x1, [xPtr, xI, lsl #3]
    mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8207800; call a64_emit32 # str x0, [xPtr, xP, lsl #3]
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0x91000400; call a64_emit32 # add xP, xP, #1
    pop rdi; call a64_patch_b19_here                 # .slow_nx:
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32 # add xI, xI, #1
    mov edi, r14d; shl edi, 5; or edi, 0xEB08001F; call a64_word_b_lt # cmp xI, x8 ; b.lt .lp_slow
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b26_here                 # [FAST_DONE]
15:
    add rsp, 40                                      # drop xPivot, SLOW4..1
    pop rdi; call a64_patch_b19_here # [DONE]
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lalp_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt K: Fast LCG Array-Fill Loop (`radix` & `quick` input generation!) ---
# Matches `for (const i of 0..N) { state = (state * A + C) & MASK; a[i] = state; }`
# where a is fixed i64[M] with N <= M and MASK = (1<<k)-1 (k <= 24).
a64_try_lcg_fill_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=N, [4]=xState, [8]=A, [16]=C, [24]=mask_bits, [28]=a_var, [32]=add_node, [40]=mul_node

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lalf_no
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lalf_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lalf_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lalf_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 1; jl .Lalf_no
    cmp rcx, 1000000; jg .Lalf_no
    mov dword ptr [rsp + 0], ecx            # N
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # i_var

    # Body: 2 stmts: (1) state = (state * A + C) & MASK; (2) a[i] = state;
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lalf_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lalf_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lalf_no
    mov r14d, dword ptr [r13 + NODE_OFF_SYM] # state_var
    cmp r14d, ebx; je .Lalf_no              # state != i (#95)
    mov edi, r14d; call a64_var_reg_or_neg; cmp eax, 10; jl .Lalf_no
    mov dword ptr [rsp + 4], eax            # xState

    # RHS of stmt1: `((state * A) + C) & MASK` (i64)
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_AMP; call a64_lo_is_i64_binop; test eax, eax; jz .Lalf_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lalf_no
    mov rcx, qword ptr [r9 + NODE_OFF_A]
    test rcx, rcx; jle .Lalf_no
    lea rdx, [rcx + 1]; lea r10, [rdx - 1]; test rdx, r10; jnz .Lalf_no
    bsf rdx, rdx; cmp edx, 24; ja .Lalf_no
    mov dword ptr [rsp + 24], edx           # mask_bits
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lalf_no
    mov qword ptr [rsp + 32], r9            # add_node for overflow trap loc (#93)
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lalf_no
    mov rax, qword ptr [r10 + NODE_OFF_A]
    cmp rax, 0; jl .Lalf_no; cmp rax, 0x7FFFFFFF; jg .Lalf_no
    mov qword ptr [rsp + 16], rax           # C
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lalf_no
    mov qword ptr [rsp + 40], r10           # mul_node for overflow trap loc (#93)
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lalf_no
    cmp dword ptr [r11 + NODE_OFF_SYM], r14d; jne .Lalf_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lalf_no
    mov rax, qword ptr [r11 + NODE_OFF_A]
    cmp rax, 1; jl .Lalf_no; cmp rax, 0x7FFFFFFF; jg .Lalf_no
    mov qword ptr [rsp + 8], rax            # A

    # stmt2 (last): `a[i] = state` where a is fixed i64[M] with M >= N
    movsxd r15, dword ptr [r13 + NODE_OFF_NEXT]; cmp r15, -1; je .Lalf_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lalf_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Lalf_no
    cmp dword ptr [r15 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lalf_no
    cmp dword ptr [r15 + NODE_OFF_TYPE], TY_I64; jne .Lalf_no
    mov eax, dword ptr [r15 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Lalf_no
    shr eax, 16; cmp eax, dword ptr [rsp + 0]; jb .Lalf_no
    mov eax, dword ptr [r15 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # a_var
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalf_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Lalf_no
    mov r8, qword ptr [r15 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lalf_no
    cmp dword ptr [r8 + NODE_OFF_SYM], r14d; jne .Lalf_no

    # Emit 5-insn LCG fill loop (hoists A, C, &a[0]; checks initial state once for overflow safety!)
    mov r14d, dword ptr [rsp + 4]           # xState
    mov edi, 5; mov rsi, qword ptr [rsp + 8];  call a64_mov_imm64 # x5 = A
    mov edi, 6; mov rsi, qword ptr [rsp + 16]; call a64_mov_imm64 # x6 = C
    mov edi, dword ptr [rsp + 28]; mov esi, 7; call a64_lea_var   # x7 = &a[0]
    mov edi, 8; mov esi, dword ptr [rsp + 0];  call a64_mov_imm64 # x8 = N
    # Run iter 0 with exact checked signed mul+add; after iter 0 state <= 2^24-1 so fast loop never overflows!
    xor r15d, r15d
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 10f
    mov edi, r14d; shl edi, 5; or edi, 0x9B057C00; call a64_emit32 # mul x0, xState, x5
    mov edi, r14d; shl edi, 5; or edi, 0x9B457C01; call a64_emit32 # smulh x1, xState, x5
    mov edi, 0xEB80FC3F; call a64_emit32                           # cmp x1, x0, asr #63
    mov rdi, qword ptr [rsp + 40]; call a64_set_loc                # state * A loc (#93)
    mov edi, 1; call a64_trap_ne                                   # b.ne trap_ovf
    mov edi, 0xAB060000; call a64_emit32                           # adds x0, x0, x6
    mov rdi, qword ptr [rsp + 32]; call a64_set_loc                # + C loc (#93)
    mov edi, 6; call a64_trap_ne                                   # b.vs trap_ovf
    mov ecx, dword ptr [rsp + 24]; dec ecx; shl ecx, 10
    or ecx, r14d; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32                                  # and xState, x0, #MASK
    mov edi, 0xF80084E0; or edi, r14d; call a64_emit32             # str xState, [x7], #8
    mov edi, 0xF1000508; call a64_word_b_eq                        # subs x8, x8, #1 ; b.eq .done
    mov r15, rax
10:
    mov r13, qword ptr [rip + g_code_len]
    # xState = (xState * x5 + x6) & MASK; str xState, [x7], #8
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x9B051800; call a64_emit32 # madd xState, xState, x5, x6
    mov ecx, dword ptr [rsp + 24]; dec ecx; shl ecx, 10
    mov eax, r14d; shl eax, 5; or ecx, eax; or ecx, r14d; or ecx, 0x92400000
    mov edi, ecx; call a64_emit32
    mov edi, 0xF80084E0; or edi, r14d; call a64_emit32             # str xState, [x7], #8
    mov edi, 0xF1000508; call a64_word_b_ne                           # subs x8, x8, #1
    call a64_patch_b19_r13
    test r15, r15; jz 11f
    mov edi, r15d; call a64_patch_b19_here
11:

    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lalf_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt L: Dual-Histogram Radix Loop (`radix` kernel!) ---
# Matches `for (const j of 0..N) { const item = a[j]; low[item & 255] += 1; high[item >> 8] += 1; }`
a64_try_radix_hist_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=N, [4]=a_var, [8]=low_var, [12]=high_var, [16]=item_var

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Larh_no
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Larh_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 2; jl .Larh_no; test ecx, 1; jnz .Larh_no
    mov dword ptr [rsp + 0], ecx            # N (even)
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # j_var

    # stmt1: `let item = a[j]` (a is fixed i64[>=N])
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Larh_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Larh_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Larh_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 16], eax # item_var
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Larh_no
    cmp dword ptr [r8 + NODE_OFF_TYPE], TY_I64; jne .Larh_no
    mov eax, dword ptr [r8 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Larh_no
    shr eax, 16; cmp eax, dword ptr [rsp + 0]; jb .Larh_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 4], eax # a_var
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Larh_no
    cmp dword ptr [r8 + NODE_OFF_SYM], ebx; jne .Larh_no

    # stmt2: `low[item & 255] += 1` (low is fixed i64[>=256])
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Larh_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Larh_no
    cmp dword ptr [r14 + NODE_OFF_EXTRA], TOK_PLUS; jne .Larh_no
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_I64; jne .Larh_no
    mov eax, dword ptr [r14 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Larh_no
    shr eax, 16; cmp eax, 256; jb .Larh_no
    mov eax, dword ptr [r14 + NODE_OFF_SYM]; mov dword ptr [rsp + 8], eax # low_var
    mov r8, qword ptr [r14 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    cmp qword ptr [r8 + NODE_OFF_A], 1; jne .Larh_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_AMP; call a64_lo_is_i64_binop; test eax, eax; jz .Larh_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 16]; call a64_lo_is_ident_var; test eax, eax; jz .Larh_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    cmp qword ptr [r9 + NODE_OFF_A], 255; jne .Larh_no

    # stmt3 (last): `high[item >> 8] += 1` (high is fixed i64[256])
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Larh_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Larh_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Larh_no
    cmp dword ptr [r15 + NODE_OFF_EXTRA], TOK_PLUS; jne .Larh_no
    cmp dword ptr [r15 + NODE_OFF_TYPE], TY_I64; jne .Larh_no
    mov eax, dword ptr [r15 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Larh_no
    shr eax, 16; cmp eax, 256; jne .Larh_no
    mov eax, dword ptr [r15 + NODE_OFF_SYM]; mov dword ptr [rsp + 12], eax # high_var
    # Distinctness (#95): input array a must not alias histogram arrays low or high (2x ldp reads ahead)
    mov ecx, dword ptr [rsp + 4]
    cmp ecx, dword ptr [rsp + 8]; je .Larh_no
    cmp ecx, eax; je .Larh_no
    mov r8, qword ptr [r15 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    cmp qword ptr [r8 + NODE_OFF_A], 1; jne .Larh_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_SHR; call a64_lo_is_i64_binop; test eax, eax; jz .Larh_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 16]; call a64_lo_is_ident_var; test eax, eax; jz .Larh_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Larh_no
    cmp qword ptr [r9 + NODE_OFF_A], 8; jne .Larh_no

    # Emit 2x-unrolled hoisted-base dual-histogram loop with NEON max pre-scan for zero-b.vs fast path!
    # x5 = &a[0], x6 = &low[0], x7 = &high[0], x8 = N / 2
    mov edi, dword ptr [rsp + 4];  mov esi, 5; call a64_lea_var
    mov edi, dword ptr [rsp + 8];  mov esi, 6; call a64_lea_var
    mov edi, dword ptr [rsp + 12]; mov esi, 7; call a64_lea_var
    mov edi, 8; mov esi, dword ptr [rsp + 0]; shr esi, 1; call a64_mov_imm64

    # NEON pre-scan low[0..255] and high[0..255]: if all <= INT64_MAX - N (or - 2*N if low==high),
    # NO signed overflow can occur on any increment -> take zero-b.vs fast path! (#107)
    mov qword ptr [rsp + 24], 0             # [TO_CHK] = 0
    mov qword ptr [rsp + 32], 0             # [FAST_OOB] = 0
    mov qword ptr [rsp + 40], 0             # [CHK_OOB] = 0
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Larh_fast_path
    mov rax, 0x7FFFFFFFFFFFFFFF
    mov ecx, dword ptr [rsp + 0]            # N
    mov edx, dword ptr [rsp + 8]
    cmp edx, dword ptr [rsp + 12]; jne 20f
    shl rcx, 1                              # low == high: max 2*N increments per bucket
20: sub rax, rcx                            # LIMIT
    mov edi, 0; mov rsi, rax; call a64_mov_imm64
    WORD_PAIR 0x4E080C07, 0x4F00E400        # dup v7.2d, x0 ; movi v0.16b, #0
    mov edi, 0; mov esi, 6; call a64_mov_rr # x0 = &low[0]
    mov edi, 1; mov esi, 7; call a64_mov_rr # x1 = &high[0]
    mov edi, 0xD2800802; call a64_emit32    # mov x2, #64 (256 / 4)
    mov r13, qword ptr [rip + g_code_len]   # .prescan:
    WORD_PAIR 0xACC10801, 0xACC11023        # ldp q1, q2, [x0], #32 ; ldp q3, q4, [x1], #32
    WORD_PAIR 0x4EE73421, 0x4EE73442        # cmgt v1.2d, v1.2d, v7.2d ; cmgt v2.2d, v2.2d, v7.2d
    WORD_PAIR 0x4EE73463, 0x4EE73484        # cmgt v3.2d, v3.2d, v7.2d ; cmgt v4.2d, v4.2d, v7.2d
    WORD_PAIR 0x4EA21C21, 0x4EA41C63        # orr v1.16b, v1.16b, v2.16b ; orr v3.16b, v3.16b, v4.16b
    WORD_PAIR 0x4EA11C00, 0x4EA31C00        # orr v0.16b, v0.16b, v1.16b ; orr v0.16b, v0.16b, v3.16b
    mov edi, 0xF1000442; call a64_word_b_ne # subs x2, x2, #1 ; b.ne .prescan
    call a64_patch_b19_r13
    WORD_PAIR 0x4E083C00, 0x4E183C01        # umov x0, v0.d[0] ; umov x1, v0.d[1]
    mov edi, 0xAA010000; call a64_emit32    # orr x0, x0, x1
    call a64_cbnz_x0                        # cbnz x0, .checked_loop
    mov qword ptr [rsp + 24], rax

.Larh_fast_path:
    # Zero-b.vs 2x unrolled dual-histogram fast loop!
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xA8C104A0; call a64_emit32    # ldp x0, x1, [x5], #16
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 21f
    WORD_PAIR 0xAA010002, 0x9348FC42        # orr x2, x0, x1 ; asr x2, x2, #8
    mov edi, 0xF104005F; call a64_word_b_hs # cmp x2, #256 ; b.hs .cold_oob
    mov qword ptr [rsp + 32], rax
21: mov eax, dword ptr [rsp + 8]
    cmp eax, dword ptr [rsp + 12]; je 22f
    # low != high: interleave independent low (x4) and high (x9) updates for max ILP!
    WORD_PAIR 0x92401C02, 0xD348FC03        # and x2, x0, #255 ; lsr x3, x0, #8
    WORD_PAIR 0x92401C30, 0xD348FC31        # and x16, x1, #255 ; lsr x17, x1, #8
    WORD_PAIR 0xF86278C4, 0xF86378E9        # ldr x4, [x6, x2, lsl #3] ; ldr x9, [x7, x3, lsl #3]
    WORD_PAIR 0x91000484, 0x91000529        # add x4, x4, #1 ; add x9, x9, #1
    WORD_PAIR 0xF82278C4, 0xF82378E9        # str x4, [x6, x2, lsl #3] ; str x9, [x7, x3, lsl #3]
    WORD_PAIR 0xF87078C4, 0xF87178E9        # ldr x4, [x6, x16, lsl #3] ; ldr x9, [x7, x17, lsl #3]
    WORD_PAIR 0x91000484, 0x91000529        # add x4, x4, #1 ; add x9, x9, #1
    WORD_PAIR 0xF83078C4, 0xF83178E9        # str x4, [x6, x16, lsl #3] ; str x9, [x7, x17, lsl #3]
    jmp 23f
22: # low == high: sequential zero-b.vs updates
    WORD_PAIR 0x92401C02, 0xD348FC03
    WORD_PAIR 0xF86278C4, 0x91000484
    WORD_PAIR 0xF82278C4, 0xF86378E4
    WORD_PAIR 0x91000484, 0xF82378E4
    WORD_PAIR 0x92401C22, 0xD348FC23
    WORD_PAIR 0xF86278C4, 0x91000484
    WORD_PAIR 0xF82278C4, 0xF86378E4
    WORD_PAIR 0x91000484, 0xF82378E4
23: mov edi, 0xF1000508; call a64_word_b_ne # subs x8, x8, #1 ; b.ne .fast_loop
    call a64_patch_b19_r13

    # Checked fallback loop (ONLY emitted when g_no_ovf_checks == 0!)
    xor ebx, ebx                            # [FAST_DONE]
    cmp qword ptr [rsp + 24], 0; je .Larh_oob_emit
    call a64_emit_b_ph; mov ebx, eax        # b .done
    mov rdi, qword ptr [rsp + 24]; call a64_patch_b19_here # .checked_loop:
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xA8C104A0; call a64_emit32    # ldp x0, x1, [x5], #16
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 10f
    WORD_PAIR 0xAA010002, 0x9348FC42
    mov edi, 0xF104005F; call a64_word_b_hs
    mov qword ptr [rsp + 40], rax
10: mov edi, 0x92401C02; call a64_emit32    # and x2, x0, #255
    mov edi, 0xD348FC03; call a64_emit32    # lsr x3, x0, #8
    mov edi, 0xF86278C4; call a64_emit32    # ldr x4, [x6, x2, lsl #3]
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r14; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    mov edi, 0xF82278C4; call a64_emit32    # str x4, [x6, x2, lsl #3]
    mov edi, 0xF86378E4; call a64_emit32    # ldr x4, [x7, x3, lsl #3]
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r15; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    mov edi, 0xF82378E4; call a64_emit32    # str x4, [x7, x3, lsl #3]
    mov edi, 0x92401C22; call a64_emit32    # and x2, x1, #255
    mov edi, 0xD348FC23; call a64_emit32    # lsr x3, x1, #8
    mov edi, 0xF86278C4; call a64_emit32    # ldr x4, [x6, x2, lsl #3]
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r14; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    mov edi, 0xF82278C4; call a64_emit32    # str x4, [x6, x2, lsl #3]
    mov edi, 0xF86378E4; call a64_emit32    # ldr x4, [x7, x3, lsl #3]
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r15; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    mov edi, 0xF82378E4; call a64_emit32    # str x4, [x7, x3, lsl #3]
    mov edi, 0xF1000508; call a64_word_b_ne # subs x8, x8, #1
    call a64_patch_b19_r13

.Larh_oob_emit:
    cmp qword ptr [rsp + 32], 0; jne 185f
    cmp qword ptr [rsp + 40], 0; je 19f
185: call a64_emit_b_ph; push rax           # [DONE2] b .done
    mov r13, qword ptr [rip + g_code_len]   # .cold_oob:
    mov rdi, qword ptr [rsp + 8 + 32]; test edi, edi; jz 186f
    mov rsi, r13; call a64_patch_b19        # [FAST_OOB]
186: mov rdi, qword ptr [rsp + 8 + 40]; test edi, edi; jz 187f
    mov rsi, r13; call a64_patch_b19        # [CHK_OOB]
187: mov edi, 0x92401C02; call a64_emit32    # and x2, x0, #255
    mov edi, 0xF86278C4; call a64_emit32    # ldr x4, [x6, x2, lsl #3]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 191f
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r14; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 192f
191: mov edi, 0x91000484; call a64_emit32
192: mov edi, 0xF82278C4; call a64_emit32   # str x4, [x6, x2, lsl #3]
    mov rdi, r15; call a64_set_loc          # high[item >> 8] += 1
    mov edi, 0x9348FC02; call a64_emit32    # asr x2, x0, #8
    mov edi, 0xF104005F; call a64_word_b_hs # cmp x2, #256 ; b.hs trap_idx(x2, 256)
    mov edi, eax; mov esi, 2; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
    mov edi, 0xF86278E4; call a64_emit32    # ldr x4, [x7, x2, lsl #3]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 193f
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r15; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 194f
193: mov edi, 0x91000484; call a64_emit32
194: mov edi, 0xF82278E4; call a64_emit32   # str x4, [x7, x2, lsl #3]
    mov edi, 0x92401C22; call a64_emit32    # and x2, x1, #255
    mov edi, 0xF86278C4; call a64_emit32    # ldr x4, [x6, x2, lsl #3]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 195f
    mov edi, 0xB1000484; call a64_emit32    # adds x4, x4, #1
    mov rdi, r14; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 196f
195: mov edi, 0x91000484; call a64_emit32
196: mov edi, 0xF82278C4; call a64_emit32   # str x4, [x6, x2, lsl #3]
    mov rdi, r15; call a64_set_loc          # high[item >> 8] += 1
    mov edi, 0x9348FC22; call a64_emit32    # asr x2, x1, #8
    mov edi, 0xF104005F; call a64_word_b_hs # cmp x2, #256 ; b.hs trap_idx(x2, 256)
    mov edi, eax; mov esi, 2; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
    pop rdi; call a64_patch_b26_here        # [DONE2]
19: test ebx, ebx; jz 199f
    mov edi, ebx; call a64_patch_b26_here   # [FAST_DONE]
199:
    mov eax, 1
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Larh_no:
    xor eax, eax
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W5: Hoisted-Magic Modular Exponentiation Loop (`math/modPow`!) ---
# Matches:
#   while (exp > 0) {
#       if (exp % 2 == 1) { res = (res * base) % MOD; }
#       base = (base * base) % MOD;
#       exp = exp / 2;
#   }
# Hoists magic multiplier M and MOD outside loop + eliminates overflow checks when 0 <= res,base < MOD <= 2^31!
a64_try_modpow_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 80
    # [0]=xExp, [4]=xRes, [8]=xBase, [16]=MOD, [24]=exp_v, [28]=res_v, [32]=base_v
    # [40]=M, [48]=s, [52]=need_add, [56]=res_mul_node, [64]=base_mul_node

    # Cond: `exp > 0` (i64)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lamp_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_GT; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov r8, qword ptr [rdi + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdi + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    cmp qword ptr [r9 + NODE_OFF_A], 0; jne .Lamp_no
    mov ebx, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], ebx # exp_v

    # Body: 3 stmts
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lamp_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # stmt1: `if (exp % 2 == 1) { res = (res * base) % MOD; }`
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lamp_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lamp_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Lamp_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lamp_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lamp_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_PERCENT; jne .Lamp_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    cmp dword ptr [r10 + NODE_OFF_SYM], ebx; jne .Lamp_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    cmp qword ptr [r10 + NODE_OFF_A], 2; jne .Lamp_no
    # Then: single `res = (res * base) % MOD`
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lamp_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lamp_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lamp_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # res_v
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    mov rax, qword ptr [r9 + NODE_OFF_A]
    cmp rax, 2; jl .Lamp_no; cmp rax, 0x7FFFFFFF; jg .Lamp_no # 2 <= MOD <= 2^31-1 (MOD^2 < 2^62!)
    mov qword ptr [rsp + 16], rax           # MOD
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov qword ptr [rsp + 56], r9            # res * base node for trap loc (#93)
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lamp_no
    mov eax, dword ptr [r11 + NODE_OFF_SYM]; mov dword ptr [rsp + 32], eax # base_v

    # stmt2: `base = (base * base) % MOD` (i64, #526)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lamp_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lamp_no
    mov eax, dword ptr [rsp + 32]; cmp dword ptr [r14 + NODE_OFF_SYM], eax; jne .Lamp_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PERCENT; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    mov rax, qword ptr [rsp + 16]; cmp qword ptr [r9 + NODE_OFF_A], rax; jne .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_STAR; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov qword ptr [rsp + 64], r9            # base * base node for trap loc (#93)
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    mov eax, dword ptr [rsp + 32]
    cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lamp_no
    cmp dword ptr [r11 + NODE_OFF_SYM], eax; jne .Lamp_no

    # stmt3 (last): `exp = exp / 2` (i64)
    movsxd r15, dword ptr [r14 + NODE_OFF_NEXT]; cmp r15, -1; je .Lamp_no
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lamp_no
    cmp dword ptr [r15 + NODE_OFF_NEXT], -1; jne .Lamp_no
    cmp dword ptr [r15 + NODE_OFF_SYM], ebx; jne .Lamp_no
    mov r8, qword ptr [r15 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_SLASH; call a64_lo_is_i64_binop; test eax, eax; jz .Lamp_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lamp_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Lamp_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lamp_no
    cmp qword ptr [r10 + NODE_OFF_A], 2; jne .Lamp_no

    # Distinctness check (#95): exp, res, base must all be distinct
    mov edi, dword ptr [rsp + 24]; mov esi, dword ptr [rsp + 28]; mov edx, dword ptr [rsp + 32]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lamp_no

    # All 3 vars must live in regs
    mov edi, dword ptr [rsp + 24]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lamp_no
    mov dword ptr [rsp + 0], eax            # xExp
    mov edi, dword ptr [rsp + 28]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lamp_no
    mov dword ptr [rsp + 4], eax            # xRes
    mov edi, dword ptr [rsp + 32]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lamp_no
    mov dword ptr [rsp + 8], eax            # xBase

    # Compute Granlund-Montgomery signed magic for MOD!
    mov rdi, qword ptr [rsp + 16]
    call compute_magic_s64                  # rax=M, edx=s, ecx=need_add
    mov qword ptr [rsp + 40], rax           # M
    mov dword ptr [rsp + 48], edx           # s
    mov dword ptr [rsp + 52], ecx           # need_add

    # Emit hoisted-magic branchless modPow loop!
    mov r14d, dword ptr [rsp + 0]           # xExp
    mov r15d, dword ptr [rsp + 4]           # xRes
    mov ebx,  dword ptr [rsp + 8]           # xBase

    mov edi, r14d; shl edi, 5; or edi, 0xF100001F; call a64_word_b_le # cmp xExp, #0
    push rax    # [DONE] b.le .done

    # Hoist M -> x5, MOD -> x6 ONCE outside the loop!
    mov edi, 5; mov rsi, qword ptr [rsp + 8 + 40]; call a64_mov_imm64 # x5 = M
    mov edi, 6; mov rsi, qword ptr [rsp + 8 + 16]; call a64_mov_imm64 # x6 = MOD

    # Guard entry: 0 <= xRes < MOD && 0 <= xBase < MOD (else bail? Wait: in modPow res=1, base=in%MOD, always < MOD!
    # Still, check unsigned `cmp xRes, x6; b.hs .slow` and `cmp xBase, x6; b.hs .slow` for 100% soundness!)
    mov edi, r15d; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_hs
    push rax     # [S1]
    mov edi, ebx; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_hs
    push rax     # [S2]

    # Hot branchless loop: compute BOTH (res*base)%MOD and (base*base)%MOD IN PARALLEL (out-of-order!) + csel!
    mov r13, qword ptr [rip + g_code_len]            # .mploop:
    # x0 = xRes * xBase; x1 = xBase * xBase (both < MOD^2 < 2^62 -> ZERO overflow, ZERO sign adjust!)
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0x9B007C00; call a64_emit32 # mul x0, xRes, xBase
    mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x9B007C01; call a64_emit32 # mul x1, xBase, xBase
    # q0 = smulh(x0, x5) [+ x0] >> s; q1 = smulh(x1, x5) [+ x1] >> s
    mov edi, 0x9B457C02; call a64_emit32             # smulh x2, x0, x5
    mov edi, 0x9B457C23; call a64_emit32             # smulh x3, x1, x5
    cmp dword ptr [rsp + 24 + 52], 0; je 10f
    mov edi, 0x8B000042; call a64_emit32             # add x2, x2, x0
    mov edi, 0x8B010063; call a64_emit32             # add x3, x3, x1
10: mov ecx, dword ptr [rsp + 24 + 48]; test ecx, ecx; jz 11f
    mov edi, ecx; shl edi, 16; or edi, 0x9340FC42; call a64_emit32 # asr x2, x2, #s
    mov ecx, dword ptr [rsp + 24 + 48]              # reload s (a64_emit32 clobbers ecx!)
    mov edi, ecx; shl edi, 16; or edi, 0x9340FC63; call a64_emit32 # asr x3, x3, #s
11: mov edi, 0x9B068042; call a64_emit32             # msub x2, x2, x6, x0 (x2 = (res*base)%MOD)
    mov edi, 0x9B068460; or edi, ebx; call a64_emit32 # msub xBase, x3, x6, x1 (xBase = (base*base)%MOD)
    # Branchless select xRes = (xExp & 1) ? x2 : xRes!
    mov edi, r14d; shl edi, 5; or edi, 0xF240001F; call a64_emit32 # tst xExp, #1
    mov edi, r15d; shl edi, 16; or edi, r15d; or edi, 0x9A801040; call a64_emit32 # csel xRes, x2, xRes, ne
    # xExp >>= 1; cbnz xExp, .mploop
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0xD341FC00; call a64_emit32 # lsr xExp, xExp, #1
    mov edi, r14d; call a64_emit_cbnz_ph
    call a64_patch_b19_r13
    call a64_emit_b_ph; push rax                     # [EXIT]

    # .slow: exact checked fallback if res or base was negative or >= MOD
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [S2]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [S1]
    mov r13, qword ptr [rip + g_code_len]
    mov edi, r14d; shl edi, 5; or edi, 0xF240001F; call a64_word_b_eq # tst xExp, #1
    push rax     # b.eq skip_res
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5; or edi, eax; or edi, 0x9B007C00; call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5; or edi, eax; or edi, 0x9B407C03; call a64_emit32
    mov edi, 0xEB80FC7F; call a64_emit32
    mov rdi, qword ptr [rsp + 40 + 56]; call a64_set_loc # res * base loc (#93)
    mov edi, 1; call a64_trap_ne
12: mov edi, 0x9AC60C02; call a64_emit32
    mov edi, 0x9B068040; or edi, r15d; call a64_emit32
    pop rdi; call a64_patch_b19_here
    mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5; or edi, eax; or edi, 0x9B007C00; call a64_emit32
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 13f
    mov edi, ebx; shl edi, 16; mov eax, ebx; shl eax, 5; or edi, eax; or edi, 0x9B407C03; call a64_emit32
    mov edi, 0xEB80FC7F; call a64_emit32
    mov rdi, qword ptr [rsp + 32 + 64]; call a64_set_loc # base * base loc (#93)
    mov edi, 1; call a64_trap_ne
13: mov edi, 0x9AC60C02; call a64_emit32
    mov edi, 0x9B068040; or edi, ebx; call a64_emit32
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0xD341FC00; call a64_emit32
    mov edi, r14d; call a64_emit_cbnz_ph
    call a64_patch_b19_r13

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26        # [EXIT]
    add rsp, 16                                      # discard S2, S1
    pop rdi; mov rsi, r13; call a64_patch_b19        # [DONE]
    mov eax, 1
    add rsp, 80; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lamp_no:
    xor eax, eax
    add rsp, 80; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W6: Hoare Partition `while (true)` Loop (`sort/quickSort`!) ---
# Matches:
#   while (true) {
#       i += 1; while (xs[i] < pivot) { i += 1; }
#       j -= 1; while (xs[j] > pivot) { j -= 1; }
#       if (i >= j) { break; }
#       const tmp = xs[i]; xs[i] = xs[j]; xs[j] = tmp;
#   }
# Uses pointer-walking `ldr x0, [x5, #8]!` / `ldr x1, [x6, #-8]!` with bounds-checked safety guard!
a64_try_hoare_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=xI, [4]=xJ, [8]=xPtr, [12]=xLen, [16]=xPivot, [20]=xs_v, [24]=i_v, [28]=j_v, [32]=piv_v, [36]=tmp_v
    # [40]=xsi_node, [48]=xsj_node

    # Cond: NODE_BOOL(1) (`while (true)`)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lahw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL; jne .Lahw_no
    cmp qword ptr [rax + NODE_OFF_A], 1; jne .Lahw_no

    # Body: 8 stmts (all fields & inner bodies verified, #74, #95)
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lahw_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # s1: `i = i + 1` (i64)
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lahw_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], eax # i_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lahw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lahw_no
    # s2: `while (xs[i] < pivot) { i = i + 1; }`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_WHILE; jne .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_LT; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INDEX; jne .Lahw_no
    cmp dword ptr [r9 + NODE_OFF_TYPE], TY_I64; jne .Lahw_no
    mov qword ptr [rsp + 40], r9            # xs[i] loc (#93)
    mov eax, dword ptr [r9 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Lahw_no; cmp edx, TY_ARRAY_BASE; jae .Lahw_no
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 20], eax # xs_v
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lahw_no
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 32], eax # piv_v
    # Verify inner s2 body is single `i = i + 1` (i64)
    mov r8, qword ptr [r13 + NODE_OFF_B]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lahw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lahw_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lahw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lahw_no
    # s3: `j = j - 1` (i64)
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lahw_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # j_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_MINUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lahw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lahw_no
    # s4: `while (xs[j] > pivot) { j = j - 1; }`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_WHILE; jne .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_GT; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INDEX; jne .Lahw_no
    mov qword ptr [rsp + 48], r9            # xs[j] loc (#93)
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 32]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    # Verify inner s4 body is single `j = j - 1` (i64)
    mov r8, qword ptr [r13 + NODE_OFF_B]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lahw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lahw_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_MINUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lahw_no
    cmp qword ptr [r9 + NODE_OFF_A], 1; jne .Lahw_no
    # s5: `if (i >= j) { break; }`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lahw_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_GE; call a64_lo_is_i64_binop; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r9, qword ptr [r8 + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BREAK; jne .Lahw_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lahw_no
    # s6: `const tmp = xs[i]`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lahw_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 36], eax # tmp_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; cmp r8, -1; je .Lahw_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lahw_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    # s7: `xs[i] = xs[j]`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lahw_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lahw_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r13 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lahw_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    # s8 (last): `xs[j] = tmp`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lahw_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lahw_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lahw_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lahw_no
    mov eax, dword ptr [rsp + 20]; cmp dword ptr [r13 + NODE_OFF_SYM], eax; jne .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 36]; call a64_lo_is_ident_var; test eax, eax; jz .Lahw_no

    # Distinctness check (#95): i, j, pivot must all be distinct
    mov edi, dword ptr [rsp + 24]; mov esi, dword ptr [rsp + 28]; mov edx, dword ptr [rsp + 32]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lahw_no

    # Check all 5 vars live in registers
    mov edi, dword ptr [rsp + 24]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lahw_no
    mov dword ptr [rsp + 0], eax            # xI
    mov edi, dword ptr [rsp + 28]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lahw_no
    mov dword ptr [rsp + 4], eax            # xJ
    mov edi, dword ptr [rsp + 20]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lahw_no
    mov dword ptr [rsp + 8], eax            # xPtr
    mov edi, dword ptr [rsp + 20]; inc edi; call a64_var_reg_or_neg; cmp eax, 10; jl .Lahw_no
    mov dword ptr [rsp + 12], eax           # xLen
    mov edi, dword ptr [rsp + 32]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lahw_no
    mov dword ptr [rsp + 16], eax           # xPivot

    # --- Emit Mathematical-Induction Sentinel-Guarded Hoare Partition Loop! ---
    # Check ONCE: lo = i+1 >= 0, hi = j-1 < len, lo <= hi, xs[(lo+hi)>>1] == pivot!
    # By induction, pivot at mid guarantees i stops <= hi < len and j stops >= lo >= 0 on iter 1,
    # and every swap places elements <= pivot at i and >= pivot at j as sentinels for all subsequent iters!
    # If guard fails, fall back to exact bounds-checked Hoare loop right below!
    mov r14d, dword ptr [rsp + 0]           # xI
    mov r15d, dword ptr [rsp + 4]           # xJ
    mov ebx,  dword ptr [rsp + 8]           # xPtr

    # Guard: x0 = xI + 1, x1 = xJ - 1
    mov edi, r14d; shl edi, 5; or edi, 0x91000400; call a64_emit32 # add x0, xI, #1
    mov edi, r15d; shl edi, 5; or edi, 0xD1000401; call a64_emit32 # sub x1, xJ, #1
    mov edi, 0xF100001F; call a64_word_b_lt                           # cmp x0, #0
    push rax                  # [C1] b.lt .checked (+0)
    mov eax, dword ptr [rsp + 8 + 12]; shl eax, 16; or eax, 0xEB00003F # cmp x1, xLen
    mov edi, eax; call a64_word_b_hs
    push rax                   # [C2] b.hs .checked (+0)
    mov edi, 0xEB01001F; call a64_word_b_gt                           # cmp x0, x1
    push rax                  # [C3] b.gt .checked (+0)
    mov edi, 0xCB000022; call a64_emit32                           # sub x2, x1, x0
    mov edi, 0x8B420402; call a64_emit32                           # add x2, x0, x2, lsr #1
    mov eax, ebx; shl eax, 5; mov edi, 0xF8627803; or edi, eax; call a64_emit32 # ldr x3, [xPtr, x2, lsl #3]
    mov eax, dword ptr [rsp + 24 + 16]; shl eax, 16; or eax, 0xEB00007F # cmp x3, xPivot
    mov edi, eax; call a64_word_b_ne
    push rax                   # [C4] b.ne .checked (+0, stack +32!)

    # FAST POINTER-WALKING HOARE LOOP (3 insns per scan, ZERO bounds checks inside!):
    # x5 = xPtr + xI*8, x6 = xPtr + xJ*8
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x8B000C05; call a64_emit32               # add x5, xPtr, xI, lsl #3
    mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0x8B000C06; call a64_emit32               # add x6, xPtr, xJ, lsl #3

    mov r13, qword ptr [rip + g_code_len]                          # .fast_outer:
    mov r8, qword ptr [rip + g_code_len]                           # .fi:
    push r8                                                        # stack +40
    mov edi, 0xF8408CA0; call a64_emit32                           # ldr x0, [x5, #8]!
    mov eax, dword ptr [rsp + 40 + 16]; shl eax, 16; or eax, 0xEB00001F # cmp x0, xPivot
    mov edi, eax; call a64_word_b_lt  # b.lt .fi
    pop rsi; mov edi, eax; call a64_patch_b19                      # stack +32

    mov r8, qword ptr [rip + g_code_len]                           # .fj:
    push r8                                                        # stack +40
    mov edi, 0xF85F8CC1; call a64_emit32                           # ldr x1, [x6, #-8]!
    mov eax, dword ptr [rsp + 40 + 16]; shl eax, 16; or eax, 0xEB00003F # cmp x1, xPivot
    mov edi, eax; call a64_word_b_gt  # b.gt .fj
    pop rsi; mov edi, eax; call a64_patch_b19                      # stack +32

    mov edi, 0xEB0600BF; call a64_word_b_hs                           # cmp x5, x6
    push rax                   # [FDONE] b.hs .fast_done (+0, stack +40)
    mov edi, 0xF90000A1; call a64_emit32                           # str x1, [x5]
    mov edi, 0xF90000C0; call a64_word_b_to_r13                           # str x0, [x6]

    # .fast_done: recompute xI = (x5 - xPtr) >> 3, xJ = (x6 - xPtr) >> 3; b .exit
    pop rdi; call a64_patch_b19_here # [FDONE] (stack +32)
    mov edi, ebx; shl edi, 16; or edi, 0xCB0000A0; call a64_emit32 # sub x0, x5, xPtr
    mov edi, 0x9343FC00; or edi, r14d; call a64_emit32             # asr xI, x0, #3
    mov edi, ebx; shl edi, 16; or edi, 0xCB0000C0; call a64_emit32 # sub x0, x6, xPtr
    mov edi, 0x9343FC00; or edi, r15d; call a64_word_b             # asr xJ, x0, #3
    push rax                                   # [EXIT] (stack +40)

    # .checked: exact bounds-checked fallback!
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [C4]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [C3]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [C2]
    mov rdi, qword ptr [rsp + 32]; mov rsi, r13; call a64_patch_b19 # [C1]

    mov r13, qword ptr [rip + g_code_len]   # .outer:
    mov r8, qword ptr [rip + g_code_len]    # .scan_i:
    push r8                                 # stack +48
    mov edi, r14d; shl edi, 5; or edi, r14d; or edi, 0x91000400; call a64_emit32
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 10f
    mov rdi, qword ptr [rsp + 48 + 40]; call a64_set_loc # xs[i] loc (#93)
    mov eax, dword ptr [rsp + 48 + 12]; shl eax, 16; mov edi, r14d; shl edi, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; mov esi, r14d; mov edx, dword ptr [rsp + 48 + 12]; xor ecx, ecx; call a64_record_trap_idx
10: mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8607800; call a64_emit32
    mov eax, dword ptr [rsp + 48 + 16]; shl eax, 16; or eax, 0xEB00001F
    mov edi, eax; call a64_word_b_lt
    pop rsi; mov edi, eax; call a64_patch_b19 # stack +40

    mov r8, qword ptr [rip + g_code_len]    # .scan_j:
    push r8                                 # stack +48
    mov edi, r15d; shl edi, 5; or edi, r15d; or edi, 0xD1000400; call a64_emit32
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 11f
    mov rdi, qword ptr [rsp + 48 + 48]; call a64_set_loc # xs[j] loc (#93)
    mov eax, dword ptr [rsp + 48 + 12]; shl eax, 16; mov edi, r15d; shl edi, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; mov esi, r15d; mov edx, dword ptr [rsp + 48 + 12]; xor ecx, ecx; call a64_record_trap_idx
11: mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8607801; call a64_emit32
    mov eax, dword ptr [rsp + 48 + 16]; shl eax, 16; or eax, 0xEB00003F
    mov edi, eax; call a64_word_b_gt
    pop rsi; mov edi, eax; call a64_patch_b19 # stack +40

    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_ge
    push rax    # [DONE] stack +48
    mov edi, r14d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8207801; call a64_emit32
    mov edi, r15d; shl edi, 16; mov eax, ebx; shl eax, 5
    or edi, eax; or edi, 0xF8207800; call a64_word_b_to_r13

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19        # [DONE]
    pop rdi; mov rsi, r13; call a64_patch_b26        # [EXIT]
    add rsp, 32                                      # discard C4..C1
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lahw_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# ============================================================================
# 7. Wave 5 Precision Passes: Radix Scatter, Strided u8 Fill (Sieve), 4x SplitMix64
# ============================================================================

# --- Opt M: Backward Radix Scatter Loop (`radix` kernel!) ---
# Matches:
#   for (const m of 0..N) {
#       let x = src[(N-1) - m];
#       let u = x & 255;       # pass 0
#       // or: let u = x >> 8; # pass 1
#       cnt[u] -= 1;
#       let pos = cnt[u];
#       dst[pos] = x;
#   }
a64_try_radix_scatter_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=N, [4]=mode(0=&255, 1=>>8), [8]=src_v, [12]=cnt_v, [16]=dst_v, [20]=dst_len, [24]=x_v, [28]=u_v, [32]=pos_v
    # [40]=s3_node (cnt[u]-=1), [48]=s5_node (dst[pos]=x)

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lars_no
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lars_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lars_no
    mov rax, qword ptr [r12 + NODE_OFF_B]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lars_no
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 1; jl .Lars_no; cmp rcx, 1000000; jg .Lars_no
    mov dword ptr [rsp + 0], ecx            # N
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # m_var

    # Body: 5 stmts
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lars_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # s1: `let x = src[(N-1) - m]`
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lars_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lars_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], eax # x_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lars_no
    cmp dword ptr [r8 + NODE_OFF_TYPE], TY_I64; jne .Lars_no
    mov eax, dword ptr [r8 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Lars_no
    shr eax, 16; cmp eax, dword ptr [rsp + 0]; jb .Lars_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 8], eax # src_v
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_MINUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lars_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Lars_no
    mov eax, dword ptr [rsp + 0]; dec eax; movsxd rax, eax
    cmp qword ptr [r9 + NODE_OFF_A], rax; jne .Lars_no
    mov rdi, r10; mov esi, ebx; call a64_lo_is_ident_var; test eax, eax; jz .Lars_no

    # s2: `let u = (x & 255)` or `(x >> 8)` (i64)
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lars_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lars_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # u_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lars_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne .Lars_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, dword ptr [rsp + 24]; call a64_lo_is_ident_var; test eax, eax; jz .Lars_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lars_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_AMP; jne 3f
    cmp qword ptr [r10 + NODE_OFF_A], 255; jne .Lars_no
    mov dword ptr [rsp + 4], 0
    jmp 4f
3:  cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_SHR; jne .Lars_no
    cmp qword ptr [r10 + NODE_OFF_A], 8; jne .Lars_no
    mov dword ptr [rsp + 4], 1
4:
    # s3: `cnt[u] -= 1`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lars_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov qword ptr [rsp + 40], r13           # save s3 node ptr for overflow trap loc (#107)
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lars_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_MINUS; jne .Lars_no
    cmp dword ptr [r13 + NODE_OFF_TYPE], TY_I64; jne .Lars_no
    mov eax, dword ptr [r13 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Lars_no
    shr eax, 16; cmp eax, 256; jb .Lars_no
    cmp dword ptr [rsp + 4], 0; je 41f
    cmp eax, 256; jne .Lars_no              # mode 1 bounds check compares against 256 (#93)
41: mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 12], eax # cnt_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, dword ptr [rsp + 28]; call a64_lo_is_ident_var; test eax, eax; jz .Lars_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Lars_no
    cmp qword ptr [r8 + NODE_OFF_A], 1; jne .Lars_no

    # s4: `let pos = cnt[u]`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lars_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lars_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 32], eax # pos_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INDEX; jne .Lars_no
    mov eax, dword ptr [rsp + 12]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lars_no
    mov r8, qword ptr [r8 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lars_no
    mov eax, dword ptr [rsp + 28]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lars_no

    # s5 (last): `dst[pos] = x`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lars_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov qword ptr [rsp + 48], r13           # save s5 node ptr for bounds trap loc (#93)
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lars_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lars_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lars_no
    cmp dword ptr [r13 + NODE_OFF_TYPE], TY_I64; jne .Lars_no
    mov eax, dword ptr [r13 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb .Lars_no
    shr eax, 16; mov dword ptr [rsp + 20], eax # dst_len
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 16], eax # dst_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lars_no
    mov eax, dword ptr [rsp + 32]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lars_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lars_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lars_no
    # Distinctness (#95): local temps x, u, pos distinct
    mov edi, dword ptr [rsp + 24]; mov esi, dword ptr [rsp + 28]; mov edx, dword ptr [rsp + 32]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lars_no

    # --- Emit 2x Unrolled (`ldp x1, x0, [x5, #-16]!`) Backward-Walking Radix Scatter Loop! ---
    # Check aliasing before 2x read-ahead: need N >= 2, src != dst, src != cnt (else exact 1x loop)
    mov edi, dword ptr [rsp + 12]; mov esi, 6; call a64_lea_var # x6 = &cnt[0]
    mov edi, dword ptr [rsp + 16]; mov esi, 7; call a64_lea_var # x7 = &dst[0]
    mov edi, 9; mov esi, dword ptr [rsp + 20]; call a64_mov_imm64 # x9 = dst_len

    mov eax, dword ptr [rsp + 0]            # N
    cmp eax, 2; jl .Lars_1x
    mov ecx, dword ptr [rsp + 8]            # src_v
    cmp ecx, dword ptr [rsp + 16]; je .Lars_1x # src == dst
    cmp ecx, dword ptr [rsp + 12]; je .Lars_1x # src == cnt

    # x5 = &src[N] (so `ldp x1, x0, [x5, #-16]!` yields x0 = src[N-1], x1 = src[N-2]!), x8 = N / 2
    mov edi, ecx; mov esi, 5; call a64_lea_var
    mov eax, dword ptr [rsp + 0]; shl eax, 3
    mov edi, 0; movsxd rsi, eax; call a64_mov_imm64
    mov edi, 0x8B0000A5; call a64_emit32    # add x5, x5, x0 (&src[N])
    mov edi, 8; mov esi, dword ptr [rsp + 0]; shr esi, 1; call a64_mov_imm64

    # If overflow checks are enabled and cnt != dst, pre-scan cnt[0..255] with NEON:
    # if every cnt[i] >= INT64_MIN + N, zero signed underflow is possible -> zero-b.vs fast 2x path! (#107)
    mov qword ptr [rsp + 56], 0             # [TO_CHK2]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lars_2x_fast
    mov ecx, dword ptr [rsp + 12]
    cmp ecx, dword ptr [rsp + 16]; je .Lars_2x_checked_only
    mov rax, 0x8000000000000000
    mov ecx, dword ptr [rsp + 0]
    add rax, rcx                            # MIN_SAFE = INT64_MIN + N
    mov edi, 0; mov rsi, rax; call a64_mov_imm64
    WORD_PAIR 0x4E080C07, 0x4F00E400        # dup v7.2d, x0 ; movi v0.16b, #0
    mov edi, 0; mov esi, 6; call a64_mov_rr # x0 = &cnt[0]
    mov edi, 0xD2800802; call a64_emit32    # mov x2, #64 (256 / 4)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xACC10801; call a64_emit32    # ldp q1, q2, [x0], #32
    WORD_PAIR 0x4EE134E1, 0x4EE234E2        # cmgt v1.2d, v7.2d, v1.2d ; cmgt v2.2d, v7.2d, v2.2d
    WORD_PAIR 0x4EA21C21, 0x4EA11C00        # orr v1.16b, v1.16b, v2.16b ; orr v0.16b, v0.16b, v1.16b
    mov edi, 0xF1000442; call a64_word_b_ne # subs x2, x2, #1 ; b.ne .prescan
    call a64_patch_b19_r13
    WORD_PAIR 0x4E083C00, 0x4E183C01        # umov x0, v0.d[0] ; umov x1, v0.d[1]
    mov edi, 0xAA010000; call a64_emit32    # orr x0, x0, x1
    call a64_cbnz_x0                        # cbnz x0, .checked_2x
    mov qword ptr [rsp + 56], rax

.Lars_2x_fast:
    xor ebx, ebx                            # check_ovf = 0
    call .Lars_emit_2x_loop
    cmp qword ptr [rsp + 56], 0; je .Lars_done
    call a64_emit_b_ph; push rax            # [FAST2_DONE]
    mov rdi, qword ptr [rsp + 8 + 56]; call a64_patch_b19_here # .checked_2x:
    mov ebx, 1                              # check_ovf = 1
    call .Lars_emit_2x_loop
    pop rdi; call a64_patch_b26_here
    jmp .Lars_done

.Lars_2x_checked_only:
    mov ebx, 1
    call .Lars_emit_2x_loop
    jmp .Lars_done

# Helper: emit 2x unrolled scatter loop (and optional odd tail); ebx = check_ovf (0/1)
# Uses rbp-relative frame: [rbp-96]=N(0), mode(4), src(8), cnt(12), dst(16), dst_len(20), s3(40), s5(48)
.Lars_emit_2x_loop:
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xA9FF00A1; call a64_emit32    # ldp x1, x0, [x5, #-16]! (x0=src[m], x1=src[m+1])
    cmp dword ptr [rbp - 96 + 4], 0; jne 30f
    WORD_PAIR 0x92401C03, 0x92401C24        # and x3, x0, #255 ; and x4, x1, #255
    jmp 31f
30: WORD_PAIR 0x9348FC03, 0x9348FC24        # asr x3, x0, #8 ; asr x4, x1, #8
31: # Item 0 (x0, bucket x3, pos x2) — exact #93 / #107 order!
    cmp dword ptr [rbp - 96 + 4], 0; je 32f
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 32f
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 0xF104007F; call a64_word_b_hs # cmp x3, #256
    mov edi, eax; mov esi, 3; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
32: mov edi, 0xF86378C2; call a64_emit32    # ldr x2, [x6, x3, lsl #3]
    test ebx, ebx; jz 33f
    mov edi, 0xF1000442; call a64_emit32    # subs x2, x2, #1
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 34f
33: mov edi, 0xD1000442; call a64_emit32    # sub x2, x2, #1
34: mov edi, 0xF82378C2; call a64_emit32    # str x2, [x6, x3, lsl #3]
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 35f
    mov rdi, qword ptr [rbp - 96 + 48]; call a64_set_loc
    mov edi, 0xEB09005F; call a64_word_b_hs # cmp x2, x9
    mov edi, eax; mov esi, 2; mov edx, 9; xor ecx, ecx; call a64_record_trap_idx
35: mov edi, 0xF82278E0; call a64_emit32    # str x0, [x7, x2, lsl #3]
    # Item 1 (x1, bucket x4, pos x16) — exact #93 / #107 order!
    cmp dword ptr [rbp - 96 + 4], 0; je 36f
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 36f
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 0xF104009F; call a64_word_b_hs # cmp x4, #256
    mov edi, eax; mov esi, 4; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
36: mov edi, 0xF86478D0; call a64_emit32    # ldr x16, [x6, x4, lsl #3]
    test ebx, ebx; jz 37f
    mov edi, 0xF1000610; call a64_emit32    # subs x16, x16, #1
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 38f
37: mov edi, 0xD1000610; call a64_emit32    # sub x16, x16, #1
38: mov edi, 0xF82478D0; call a64_emit32    # str x16, [x6, x4, lsl #3]
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 39f
    mov rdi, qword ptr [rbp - 96 + 48]; call a64_set_loc
    mov edi, 0xEB09021F; call a64_word_b_hs # cmp x16, x9
    mov edi, eax; mov esi, 16; mov edx, 9; xor ecx, ecx; call a64_record_trap_idx
39: mov edi, 0xF83078E1; call a64_emit32    # str x1, [x7, x16, lsl #3]
    mov edi, 0xF1000508; call a64_word_b_ne # subs x8, x8, #1 ; b.ne .loop2
    call a64_patch_b19_r13
    # Odd N tail: 1 remaining element via ldr x0, [x5, #-8]!
    test dword ptr [rbp - 96 + 0], 1; jz 49f
    mov edi, 0xF85F8CA0; call a64_emit32    # ldr x0, [x5, #-8]!
    cmp dword ptr [rbp - 96 + 4], 0; jne 40f
    mov edi, 0x92401C01; call a64_emit32    # and x1, x0, #255
    jmp 41f
40: mov edi, 0x9348FC01; call a64_emit32    # asr x1, x0, #8
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 41f
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 0xF104003F; call a64_word_b_hs
    mov edi, eax; mov esi, 1; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
41: mov edi, 0xF86178C2; call a64_emit32
    test ebx, ebx; jz 42f
    mov edi, 0xF1000442; call a64_emit32
    mov rdi, qword ptr [rbp - 96 + 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 43f
42: mov edi, 0xD1000442; call a64_emit32
43: mov edi, 0xF82178C2; call a64_emit32
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 44f
    mov rdi, qword ptr [rbp - 96 + 48]; call a64_set_loc
    mov edi, 0xEB09005F; call a64_word_b_hs
    mov edi, eax; mov esi, 2; mov edx, 9; xor ecx, ecx; call a64_record_trap_idx
44: mov edi, 0xF82278E0; call a64_emit32
49: ret

.Lars_1x:
    # Fallback 1x loop for N == 1 or aliased src/dst/cnt
    mov edi, dword ptr [rsp + 8];  mov esi, 5; call a64_lea_var
    mov eax, dword ptr [rsp + 0]; dec eax; shl eax, 3
    mov edi, 0; movsxd rsi, eax; call a64_mov_imm64
    mov edi, 0x8B0000A5; call a64_emit32            # add x5, x5, x0 (&src[N-1])
    mov edi, 8; mov esi, dword ptr [rsp + 0];  call a64_mov_imm64

    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF85F84A0; call a64_emit32            # ldr x0, [x5], #-8
    cmp dword ptr [rsp + 4], 0; jne 10f
    mov edi, 0x92401C01; call a64_emit32            # and x1, x0, #255
    jmp 11f
10: mov edi, 0x9348FC01; call a64_emit32            # asr x1, x0, #8
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 11f
    mov rdi, qword ptr [rsp + 40]; call a64_set_loc    # cnt[u] -= 1 loc (#93)
    mov edi, 0xF104003F; call a64_word_b_hs            # cmp x1, #256
    mov edi, eax; mov esi, 1; mov edx, 0xFF; mov ecx, 256; call a64_record_trap_idx
11: mov edi, 0xF86178C2; call a64_emit32            # ldr x2, [x6, x1, lsl #3]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 111f
    mov edi, 0xF1000442; call a64_emit32            # subs x2, x2, #1 (#107)
    mov rdi, qword ptr [rsp + 40]; call a64_set_loc
    mov edi, 6; call a64_trap_ne
    jmp 112f
111: mov edi, 0xD1000442; call a64_emit32           # sub x2, x2, #1
112: mov edi, 0xF82178C2; call a64_emit32           # str x2, [x6, x1, lsl #3]
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 12f
    mov rdi, qword ptr [rsp + 48]; call a64_set_loc    # dst[pos] = x loc (#93)
    mov edi, 0xEB09005F; call a64_word_b_hs            # cmp x2, x9 (dst_len)
    mov edi, eax; mov esi, 2; mov edx, 9; xor ecx, ecx; call a64_record_trap_idx
12: mov edi, 0xF82278E0; call a64_emit32            # str x0, [x7, x2, lsl #3]
    mov edi, 0xF1000508; call a64_word_b_ne            # subs x8, x8, #1
    call a64_patch_b19_r13

.Lars_done:
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lars_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt N: 4x Interleaved Parallel SplitMix64 Loop (`algo/benchSplitMix`!) ---
# Matches:
#   for (const i of 0..N) {
#       state = state +% C0;
#       let z: u64 = state;
#       z = (z ^ (z >> S1)) *% C1;
#       z = (z ^ (z >> S2)) *% C2;
#       z = z ^ (z >> S3);
#       acc = acc ^ z;
#   }
a64_try_splitmix_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 80
    # [0]=xState, [4]=xAcc, [8]=C0, [16]=C1, [24]=C2, [32]=S1, [36]=S2, [40]=S3, [44]=st_v, [48]=z_v, [52]=acc_v

    mov rdi, r12; call a64_lo_range_is_plain; test eax, eax; jz .Lasm_no
    # Start == 0
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lasm_no

    # Body: 6 stmts
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lasm_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    # s1: `state = state +% C0` (u64 wrapping add!)
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasm_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 44], eax # st_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_PLUS_WRAP; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 44]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Lasm_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r10 + NODE_OFF_A]; mov qword ptr [rsp + 8], rax # C0

    # s2: `let z = state`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, r13; call a64_lo_is_local_let; test eax, eax; jz .Lasm_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 48], eax # z_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 44]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lasm_no

    # s3: `z = (z ^ (z >> S1)) *% C1`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r13 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_STAR_WRAP; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r10 + NODE_OFF_A]; mov qword ptr [rsp + 16], rax # C1
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_CARET; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_SHR; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r11 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r11 + NODE_OFF_A]; cmp rax, 1; jl .Lasm_no; cmp rax, 63; jg .Lasm_no
    mov dword ptr [rsp + 32], eax # S1

    # s4: `z = (z ^ (z >> S2)) *% C2`
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r13 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_STAR_WRAP; jne .Lasm_no
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r10 + NODE_OFF_A]; mov qword ptr [rsp + 24], rax # C2
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_CARET; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_SHR; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r11 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r11 + NODE_OFF_A]; cmp rax, 1; jl .Lasm_no; cmp rax, 63; jg .Lasm_no
    mov dword ptr [rsp + 36], eax # S2

    # s5: `z = z ^ (z >> S3)` (u64)
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r13 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r9, qword ptr [r13 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_CARET; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r10 + NODE_OFF_EXTRA], TOK_SHR; jne .Lasm_no
    cmp dword ptr [r10 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_A]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r11 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov r11, qword ptr [r10 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lasm_no
    mov rax, qword ptr [r11 + NODE_OFF_A]; cmp rax, 1; jl .Lasm_no; cmp rax, 63; jg .Lasm_no
    mov dword ptr [rsp + 40], eax # S3

    # s6 (last): `acc = acc ^ z` (u64)
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]; cmp r13, -1; je .Lasm_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasm_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lasm_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 52], eax # acc_v
    mov r9, qword ptr [r13 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_CARET; jne .Lasm_no
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_U64; jne .Lasm_no
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lasm_no
    mov eax, dword ptr [rsp + 52]; cmp dword ptr [r10 + NODE_OFF_SYM], eax; jne .Lasm_no
    mov eax, dword ptr [rsp + 48]; cmp dword ptr [r11 + NODE_OFF_SYM], eax; jne .Lasm_no

    # Distinctness check (#95): i, state, acc must all be distinct, and acc != z
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, dword ptr [rsp + 44]; mov edx, dword ptr [rsp + 52]
    call a64_lo_vars_distinct3; test eax, eax; jz .Lasm_no
    mov eax, dword ptr [rsp + 52]; cmp eax, dword ptr [rsp + 48]; je .Lasm_no

    # Check state & acc live in registers
    mov edi, dword ptr [rsp + 44]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasm_no
    mov dword ptr [rsp + 0], eax            # xState
    mov edi, dword ptr [rsp + 52]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasm_no
    mov dword ptr [rsp + 4], eax            # xAcc

    # --- Emit 4x Parallel Interleaved SplitMix64 Loop (hoisted C0/C1/C2 + fused `eor lsr`!) ---
    call a64_expr_b # x0 = N
    mov edi, 8; xor esi, esi; call a64_mov_rr               # x8 = N
    mov edi, 0xF100011F; call a64_word_b_le                    # cmp x8, #0
    push rax           # [DONE] b.le .done (+0, stack +8)

    # Hoist C0->x5, C1->x6, C2->x7
    mov edi, 5; mov rsi, qword ptr [rsp + 8 + 8];  call a64_mov_imm64
    mov edi, 6; mov rsi, qword ptr [rsp + 8 + 16]; call a64_mov_imm64
    mov edi, 7; mov rsi, qword ptr [rsp + 8 + 24]; call a64_mov_imm64

    mov r14d, dword ptr [rsp + 8 + 0]       # xState
    mov r15d, dword ptr [rsp + 8 + 4]       # xAcc

    # 4-way independent-lane loop while x8 >= 4 (ZERO serial add chain — 1 cycle/lane!!)
    mov edi, 0xF100111F; call a64_word_b_lt                    # cmp x8, #4
    push rax           # [TAIL] b.lt .tail (+0, stack +16)

    # Pre-initialize 4 independent state lanes:
    # x16 = st + C0, x17 = st + 2*C0, x9 = st + 3*C0, x4 = st + 4*C0; x5 = 4*C0
    mov eax, r14d; shl eax, 5; mov edi, 0x8B050010; or edi, eax; call a64_emit32 # add x16, xState, x5
    mov edi, 0x8B050211; call a64_emit32                                         # add x17, x16, x5
    mov edi, 0x8B050229; call a64_emit32                                         # add x9, x17, x5
    mov edi, 0x8B050124; call a64_emit32                                         # add x4, x9, x5
    mov edi, 0xD37EF4A5; call a64_emit32                                         # lsl x5, x5, #2 (4*C0)

    mov r13, qword ptr [rip + g_code_len]                   # .lp4:
    # Stage 1: eor xk, lane_k, lane_k, lsr #S1 (all 4 lanes independent!)
    mov ecx, dword ptr [rsp + 16 + 32]; shl ecx, 10
    mov edi, 0xCA500200; or edi, ecx; call a64_emit32       # eor x0, x16, x16, lsr #S1
    mov ecx, dword ptr [rsp + 16 + 32]; shl ecx, 10
    mov edi, 0xCA510221; or edi, ecx; call a64_emit32       # eor x1, x17, x17, lsr #S1
    mov ecx, dword ptr [rsp + 16 + 32]; shl ecx, 10
    mov edi, 0xCA490122; or edi, ecx; call a64_emit32       # eor x2, x9, x9, lsr #S1
    mov ecx, dword ptr [rsp + 16 + 32]; shl ecx, 10
    mov edi, 0xCA440083; or edi, ecx; call a64_emit32       # eor x3, x4, x4, lsr #S1
    # Advance all 4 state lanes in parallel (+ 4*C0) while multipliers run!
    mov edi, 0x8B050210; call a64_emit32                    # add x16, x16, x5
    mov edi, 0x8B050231; call a64_emit32                    # add x17, x17, x5
    mov edi, 0x8B050129; call a64_emit32                    # add x9, x9, x5
    mov edi, 0x8B050084; call a64_emit32                    # add x4, x4, x5
    mov edi, 0x9B067C00; call a64_emit32                    # mul x0, x0, x6
    mov edi, 0x9B067C21; call a64_emit32                    # mul x1, x1, x6
    mov edi, 0x9B067C42; call a64_emit32                    # mul x2, x2, x6
    mov edi, 0x9B067C63; call a64_emit32                    # mul x3, x3, x6
    # Stage 2: eor xk, xk, xk, lsr #S2, then mul xk, xk, x7
    mov ecx, dword ptr [rsp + 16 + 36]; shl ecx, 10
    mov edi, 0xCA400000; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 36]; shl ecx, 10
    mov edi, 0xCA410021; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 36]; shl ecx, 10
    mov edi, 0xCA420042; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 36]; shl ecx, 10
    mov edi, 0xCA430063; or edi, ecx; call a64_emit32
    mov edi, 0x9B077C00; call a64_emit32
    mov edi, 0x9B077C21; call a64_emit32
    mov edi, 0x9B077C42; call a64_emit32
    mov edi, 0x9B077C63; call a64_emit32
    # Stage 3: eor xk, xk, xk, lsr #S3, reduce into xAcc!
    mov ecx, dword ptr [rsp + 16 + 40]; shl ecx, 10
    mov edi, 0xCA400000; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 40]; shl ecx, 10
    mov edi, 0xCA410021; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 40]; shl ecx, 10
    mov edi, 0xCA420042; or edi, ecx; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 40]; shl ecx, 10
    mov edi, 0xCA430063; or edi, ecx; call a64_emit32
    mov edi, 0xCA010000; call a64_emit32
    mov edi, 0xCA030042; call a64_emit32
    mov edi, 0xCA020000; call a64_emit32
    mov eax, r15d; shl eax, 5; mov edi, 0xCA000000; or edi, eax; or edi, r15d; call a64_emit32
    mov edi, 0xD1001108; call a64_emit32                    # sub x8, x8, #4
    mov edi, 0xF100111F; call a64_word_b_ge                    # cmp x8, #4 ; b.ge .lp4
    call a64_patch_b19_r13
    # Restore xState = x4 - 4*C0 (exact final state of last 4-pack!) and reload C0 -> x5 for tail!
    mov edi, 0xCB050080; or edi, r14d; call a64_emit32      # sub xState, x4, x5
    mov edi, 5; mov rsi, qword ptr [rsp + 16 + 8]; call a64_mov_imm64

    # .tail: 0..3 remaining iters
    pop rdi; call a64_patch_b19_here           # [TAIL] (stack +8)
    mov edi, 8; call a64_emit_cbz_ph; push rax                                   # [TDONE] (stack +16)
    mov r13, qword ptr [rip + g_code_len]                                        # .lp1:
    mov eax, r14d; shl eax, 5; mov edi, 0x8B050000; or edi, eax; or edi, r14d; call a64_emit32 # add xState, xState, x5
    mov edi, 0; mov esi, r14d; call a64_mov_rr
    mov ecx, dword ptr [rsp + 16 + 32]; shl ecx, 10; mov edi, 0xCA400000; or edi, ecx; call a64_emit32
    mov edi, 0x9B067C00; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 36]; shl ecx, 10; mov edi, 0xCA400000; or edi, ecx; call a64_emit32
    mov edi, 0x9B077C00; call a64_emit32
    mov ecx, dword ptr [rsp + 16 + 40]; shl ecx, 10; mov edi, 0xCA400000; or edi, ecx; call a64_emit32
    mov eax, r15d; shl eax, 5; mov edi, 0xCA000000; or edi, eax; or edi, r15d; call a64_emit32
    mov edi, 0xF1000508; call a64_word_b_ne                                         # subs x8, x8, #1
    call a64_patch_b19_r13

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b19                                    # [TDONE]
    pop rdi; mov rsi, r13; call a64_patch_b19                                    # [DONE]
    mov eax, 1
    add rsp, 80; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lasm_no:
    xor eax, eax
    add rsp, 80; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt W7: 4x Unrolled Hoisted-Bounds Strided u8[] Fill Loop (`algo/sieveRound`!) ---
# Matches: `while (m <= limit) { comp[m] = K; m += p; }` where comp is u8[] slice!
a64_try_strided_u8_fill_while:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 64
    # [0]=xM, [4]=xLim, [8]=xP, [12]=xPtr, [16]=xLen, [20]=K, [24]=m_v, [28]=lim_v, [32]=p_v, [36]=comp_v
    # [40]=store_node (comp[m]=K), [48]=add_node (m+p)

    # Cond: `m <= limit` (i64)
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Lasu_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, rax; mov esi, TOK_LE; call a64_lo_is_i64_binop; test eax, eax; jz .Lasu_no
    mov r8, qword ptr [rdi + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdi + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lasu_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lasu_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]; mov dword ptr [rsp + 24], eax # m_v
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 28], eax # lim_v

    # Body: 2 stmts: (1) `comp[m] = K`, (2) `m = m + p`
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Lasu_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lasu_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov qword ptr [rsp + 40], r13           # comp[m] = K loc (#93)
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_INDEX_ASSIGN; jne .Lasu_no
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN; jne .Lasu_no
    cmp dword ptr [r13 + NODE_OFF_TYPE], TY_U8; jne .Lasu_no
    mov eax, dword ptr [r13 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Lasu_no; cmp edx, TY_ARRAY_BASE; jae .Lasu_no
    mov eax, dword ptr [r13 + NODE_OFF_SYM]; mov dword ptr [rsp + 36], eax # comp_v
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lasu_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r8 + NODE_OFF_SYM], eax; jne .Lasu_no
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_INT; jne .Lasu_no
    mov rax, qword ptr [r8 + NODE_OFF_A]; cmp rax, 0; jl .Lasu_no; cmp rax, 255; jg .Lasu_no
    mov dword ptr [rsp + 20], eax # K

    # s2 (last): `m = m + p` (i64)
    movsxd r14, dword ptr [r13 + NODE_OFF_NEXT]; cmp r14, -1; je .Lasu_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lasu_no
    cmp dword ptr [r14 + NODE_OFF_NEXT], -1; jne .Lasu_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r14 + NODE_OFF_SYM], eax; jne .Lasu_no
    mov r8, qword ptr [r14 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov rdi, r8; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lasu_no
    mov qword ptr [rsp + 48], r8            # m + p loc (#93)
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lasu_no
    mov eax, dword ptr [rsp + 24]; cmp dword ptr [r9 + NODE_OFF_SYM], eax; jne .Lasu_no
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lasu_no
    mov ecx, dword ptr [r10 + NODE_OFF_SYM]; mov dword ptr [rsp + 32], ecx # p_v
    # Distinctness (#95): m != limit and m != p (limit == p is invariant & safe)
    cmp eax, dword ptr [rsp + 28]; je .Lasu_no
    cmp eax, ecx; je .Lasu_no

    # Check all 5 regs
    mov edi, dword ptr [rsp + 24]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasu_no
    mov dword ptr [rsp + 0], eax # xM
    mov edi, dword ptr [rsp + 28]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasu_no
    mov dword ptr [rsp + 4], eax # xLim
    mov edi, dword ptr [rsp + 32]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasu_no
    mov dword ptr [rsp + 8], eax # xP
    mov edi, dword ptr [rsp + 36]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasu_no
    mov dword ptr [rsp + 12], eax # xPtr
    mov edi, dword ptr [rsp + 36]; inc edi; call a64_var_reg_or_neg; cmp eax, 10; jl .Lasu_no
    mov dword ptr [rsp + 16], eax # xLen

    # --- Emit 4x Unrolled Hoisted-Bounds Strided u8[] Fill! ---
    mov r14d, dword ptr [rsp + 0]           # xM
    mov r15d, dword ptr [rsp + 4]           # xLim
    mov ebx,  dword ptr [rsp + 8]           # xP

    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_gt # cmp xM, xLim
    push rax    # [DONE] b.gt .done (stack +8)

    mov edi, 4; mov esi, dword ptr [rsp + 8 + 20]; call a64_mov_imm64 # x4 = K

    # Guard: xM >= 0 && xLim < xLen && xP > 0 && (xLim + xP) no overflow! Else .slow!
    mov edi, r14d; shl edi, 5; or edi, 0xF100001F; call a64_word_b_lt # cmp xM, #0
    push rax                  # [S1] b.lt .slow (stack +16)
    mov eax, dword ptr [rsp + 16 + 16]; shl eax, 16; mov edi, r15d; shl edi, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs               # cmp xLim, xLen
    push rax                   # [S2] b.hs .slow (stack +24)
    mov edi, ebx; shl edi, 5; or edi, 0xF100001F; call a64_word_b_le  # cmp xP, #0
    push rax                  # [S3] b.le .slow (stack +32)
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xAB000000; call a64_emit32               # adds x0, xLim, xP
    mov edi, 6; call a64_emit_bcond_ph; push rax                   # [S4] b.vs .slow (stack +40)

    # x5 = xPtr, x6 = xLim - 3*xP (for 4x unroll guard; guard xP <= xLim so 3*xP cannot underflow!)
    mov edi, 5; mov esi, dword ptr [rsp + 40 + 12]; call a64_mov_rr # x5 = xPtr
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_lt             # cmp xLim, xP ; b.lt .tail
    push rax                  # [TAIL0] (stack +48)
    mov edi, ebx; shl edi, 16; mov eax, r15d; shl eax, 5
    or edi, eax; or edi, 0xCB000406; call a64_emit32               # sub x6, xLim, xP, lsl #1
    mov edi, ebx; shl edi, 16; or edi, 0xCB0000C6; call a64_emit32 # sub x6, x6, xP (x6 = xLim - 3*xP)
    mov edi, r14d; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_gt # cmp xM, x6
    push rax                  # [TAIL] b.gt .tail (stack +56)

    mov r13, qword ptr [rip + g_code_len]                          # .u4:
    # 4x unrolled strb w4, [x5, xM]; add xM, xM, xP!
    mov ecx, 4
1:  push rcx
    mov edi, r14d; shl edi, 16; or edi, 0x382068A4; call a64_emit32 # strb w4, [x5, xM]
    mov edi, ebx; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, r14d; or edi, 0x8B000000; call a64_emit32  # add xM, xM, xP
    pop rcx; dec ecx; jnz 1b
    mov edi, r14d; shl edi, 5; or edi, 0xEB06001F; call a64_word_b_le # cmp xM, x6 ; b.le .u4
    call a64_patch_b19_r13

    # .tail: scalar strb while xM <= xLim
    pop rdi; call a64_patch_b19_here # [TAIL] (stack +48)
    pop rdi; call a64_patch_b19_here # [TAIL0] (stack +40)
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_gt
    push rax                  # [TD] b.gt .fast_exit (stack +48)
    mov r13, qword ptr [rip + g_code_len]                          # .t1:
    mov edi, r14d; shl edi, 16; or edi, 0x382068A4; call a64_emit32
    mov edi, ebx; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, r14d; or edi, 0x8B000000; call a64_emit32
    mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_le
    call a64_patch_b19_r13
    pop rdi; call a64_patch_b19_here # [TD] (stack +40)
    call a64_emit_b_ph; push rax                                   # [EXIT] (stack +48)

    # .slow: exact checked fallback
    mov r13, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  mov rsi, r13; call a64_patch_b19 # [S4]
    mov rdi, qword ptr [rsp + 16]; mov rsi, r13; call a64_patch_b19 # [S3]
    mov rdi, qword ptr [rsp + 24]; mov rsi, r13; call a64_patch_b19 # [S2]
    mov rdi, qword ptr [rsp + 32]; mov rsi, r13; call a64_patch_b19 # [S1]
    mov r13, qword ptr [rip + g_code_len]
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 20f
    mov rdi, qword ptr [rsp + 48 + 40]; call a64_set_loc # comp[m] = K loc (#93)
    mov eax, dword ptr [rsp + 48 + 16]; shl eax, 16; mov edi, r14d; shl edi, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_hs
    mov edi, eax; mov esi, r14d; mov edx, dword ptr [rsp + 48 + 16]; xor ecx, ecx; call a64_record_trap_idx
20: mov eax, dword ptr [rsp + 48 + 12]; shl eax, 5
    mov edi, r14d; shl edi, 16; or edi, eax; or edi, 0x38206804; call a64_emit32 # strb w4, [xPtr, xM]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 21f
    mov edi, ebx; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, r14d; or edi, 0xAB000000; call a64_emit32 # adds xM, xM, xP
    mov rdi, qword ptr [rsp + 48 + 48]; call a64_set_loc # m + p loc (#93)
    mov edi, 6; call a64_trap_ne
    jmp 22f
21: mov edi, ebx; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, r14d; or edi, 0x8B000000; call a64_emit32 # add xM, xM, xP (#136)
22: mov edi, r15d; shl edi, 16; mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F; call a64_word_b_le
    call a64_patch_b19_r13

    mov r13, qword ptr [rip + g_code_len]
    pop rdi; mov rsi, r13; call a64_patch_b26                      # [EXIT]
    add rsp, 32                                                    # discard S4..S1
    pop rdi; mov rsi, r13; call a64_patch_b19                      # [DONE]
    mov eax, 1
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lasu_no:
    xor eax, eax
    add rsp, 64; pop r15; pop r14; pop r13; pop rbx; leave; ret

# --- Opt O: NEON 16-Byte Vectorized u8[] Zero-Count Loop (`algo/sieveRound`!) ---
# Matches `for (const i of lo..hi | lo..=hi) { if (comp[i] == 0) { count += 1; } }`
# where comp is u8[] slice! Runs at 16 bytes/cycle via `ldr q0` + `cmeq.16b` + `sub.16b` + `uaddlv`!
a64_try_u8_count_zero_loop:
    push rbp; mov rbp, rsp
    push rbx; push r13; push r14; push r15
    sub rsp, 48
    # [0]=xPtr, [4]=xLen, [8]=xCnt, [12]=incl, [16]=comp_v, [20]=cnt_v, [24]=idx_node, [32]=add_node

    mov rdi, r12; call a64_lo_range_is_i64; test eax, eax; jz .Lacz_no
    mov ebx, dword ptr [r12 + NODE_OFF_SYM] # i_var
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]; and eax, 1; mov dword ptr [rsp + 12], eax # incl

    # Body: single NODE_IF (no else)
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Lacz_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Lacz_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lacz_no
    cmp dword ptr [r13 + NODE_OFF_NEXT], -1; jne .Lacz_no
    cmp qword ptr [r13 + NODE_OFF_C], -1; jne .Lacz_no

    # Cond: `comp[i] == 0`
    mov r8, qword ptr [r13 + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne .Lacz_no
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_EQ; jne .Lacz_no
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov r10, qword ptr [r8 + NODE_OFF_B]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne .Lacz_no
    cmp qword ptr [r10 + NODE_OFF_A], 0; jne .Lacz_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INDEX; jne .Lacz_no
    cmp dword ptr [r9 + NODE_OFF_TYPE], TY_U8; jne .Lacz_no
    mov qword ptr [rsp + 24], r9            # comp[i] loc (#93)
    mov eax, dword ptr [r9 + NODE_OFF_AUX]; movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Lacz_no; cmp edx, TY_ARRAY_BASE; jae .Lacz_no
    mov eax, dword ptr [r9 + NODE_OFF_SYM]; mov dword ptr [rsp + 16], eax # comp_v
    mov r9, qword ptr [r9 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lacz_no
    cmp dword ptr [r9 + NODE_OFF_SYM], ebx; jne .Lacz_no
    cmp dword ptr [r9 + NODE_OFF_TYPE], TY_I64; jne .Lacz_no

    # Then: single `count = count + 1` (i64, count != i, #526, #95)
    mov r8, qword ptr [r13 + NODE_OFF_B]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r8, qword ptr [r8 + NODE_OFF_A]; cmp r8, -1; je .Lacz_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_ASSIGN; jne .Lacz_no
    cmp dword ptr [r8 + NODE_OFF_NEXT], -1; jne .Lacz_no
    mov eax, dword ptr [r8 + NODE_OFF_SYM]
    cmp eax, ebx; je .Lacz_no               # count != i (#95)
    mov dword ptr [rsp + 20], eax           # cnt_v
    mov r9, qword ptr [r8 + NODE_OFF_A]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    mov rdi, r9; mov esi, TOK_PLUS; call a64_lo_is_i64_binop; test eax, eax; jz .Lacz_no
    mov qword ptr [rsp + 32], r9            # count + 1 loc (#93)
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov rdi, r10; mov esi, dword ptr [rsp + 20]; call a64_lo_is_ident_var; test eax, eax; jz .Lacz_no
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lacz_no
    cmp qword ptr [r11 + NODE_OFF_A], 1; jne .Lacz_no

    # Check comp.ptr, comp.len, count live in regs
    mov edi, dword ptr [rsp + 16]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lacz_no
    mov dword ptr [rsp + 0], eax            # xPtr
    mov edi, dword ptr [rsp + 16]; inc edi; call a64_var_reg_or_neg; cmp eax, 10; jl .Lacz_no
    mov dword ptr [rsp + 4], eax            # xLen
    mov edi, dword ptr [rsp + 20]; call a64_var_reg_or_neg; cmp eax, 10; jl .Lacz_no
    mov dword ptr [rsp + 8], eax            # xCnt

    # --- Emit NEON 16-Byte Vectorized Zero-Count Loop! ---
    # Eval lo -> x5, hi -> x6; check empty & exact bounds BEFORE computing inclusive count (#93)
    call a64_expr_a
    mov edi, 5; xor esi, esi; call a64_mov_rr # x5 = lo
    call a64_expr_b
    mov edi, 6; xor esi, esi; call a64_mov_rr # x6 = hi
    cmp dword ptr [rsp + 12], 0; jne .Lacz_incl
    mov edi, 0xEB0500C7; call a64_word_b_le     # subs x7, x6, x5 ; b.le .done
    push rax # [DONE] b.le .done (stack +8)
    jmp .Lacz_bc
.Lacz_incl:
    mov edi, 0xEB0500DF; call a64_word_b_lt     # cmp x6, x5 ; b.lt .done
    push rax # [DONE] b.lt .done (stack +8)
.Lacz_bc:
    # Hoisted bounds check ONCE with exact first failing index & loc (#93), clamping hi to xLen
    # and deferring upper OOB until after counting so earlier count+=1 overflow traps first:
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne .Lacz_bc_nobc
    mov rdi, qword ptr [rsp + 8 + 24]; call a64_set_loc # comp[i] loc
    mov eax, dword ptr [rsp + 8 + 4]; shl eax, 16; or eax, 0xEB0000BF # cmp x5, xLen (unsigned)
    mov edi, eax; call a64_word_b_hs
    mov edi, eax; mov esi, 5; mov edx, dword ptr [rsp + 8 + 4]; xor ecx, ecx; call a64_record_trap_idx
    mov eax, dword ptr [rsp + 8 + 4]; shl eax, 16; or eax, 0xEB0000DF # cmp x6, xLen
    mov edi, eax; call a64_emit32
    mov eax, dword ptr [rsp + 8 + 4]; shl eax, 5
    cmp dword ptr [rsp + 8 + 12], 0; jne 11f
    # Exclusive: pending_oob = (hi > len) ? len : 0; x6 = min(hi, len)
    mov edi, eax; or edi, 0x9A9F8000; call a64_emit32 # csel x0, xLen, xzr, hi
    mov eax, dword ptr [rsp + 8 + 4]; shl eax, 5
    mov edi, eax; or edi, 0x9A868006; call a64_emit32 # csel x6, xLen, x6, hi
    jmp 12f
11: # Inclusive: pending_oob = (hi >= len) ? len : 0; x6 = (hi >= len) ? len : (hi + 1)
    mov edi, eax; or edi, 0x9A9F2000; call a64_emit32 # csel x0, xLen, xzr, hs
    mov edi, 0x910004C1; call a64_emit32              # add x1, x6, #1 (safe when hi < len)
    mov eax, dword ptr [rsp + 8 + 4]; shl eax, 5
    mov edi, eax; or edi, 0x9A812006; call a64_emit32 # csel x6, xLen, x1, hs
12: mov edi, 0xF81F0FE0; call a64_emit32              # str x0, [sp, #-16]! (pending_oob)
    mov edi, 0xCB0500C7; call a64_emit32              # sub x7, x6, x5
    jmp 2f
.Lacz_bc_nobc:
    cmp dword ptr [rsp + 8 + 12], 0; je 2f
    mov edi, 0xCB0500C7; call a64_emit32        # sub x7, x6, x5
    mov edi, 0x910004E7; call a64_emit32        # add x7, x7, #1
2:
    # x5 = xPtr + lo; x7 = remaining bytes; xCnt = r15d
    mov r14d, dword ptr [rsp + 8 + 0]       # xPtr
    mov r15d, dword ptr [rsp + 8 + 8]       # xCnt
    mov eax, r14d; shl eax, 5; mov edi, 0x8B050005; or edi, eax; call a64_emit32 # add x5, xPtr, x5

    # Outer NEON chunk loop: process up to 2048 bytes (128 x 16B) per uaddlv reduction!
    mov edi, 0xF10040FF; call a64_word_b_lt     # cmp x7, #16
    push rax # [SCALAR] b.lt .scalar (stack +16)

    mov r13, qword ptr [rip + g_code_len]    # .chunk:
    # x8 = min(x7 >> 4, 128) (number of 16B vectors in this chunk, 1..128)
    mov edi, 0xD344FCE8; call a64_emit32     # lsr x8, x7, #4
    mov edi, 0xD2801000; call a64_emit32     # mov x0, #128
    mov edi, 0xEB00011F; call a64_emit32     # cmp x8, x0
    mov edi, 0x9A803108; call a64_emit32     # csel x8, x8, x0, lo
    mov edi, 0xCB0810E7; call a64_emit32     # sub x7, x7, x8, lsl #4
    mov edi, 0x6E211C21; call a64_emit32     # eor.16b v1, v1, v1
    mov r8, qword ptr [rip + g_code_len]     # .vec:
    push r8
    mov edi, 0x3CC104A0; call a64_emit32     # ldr q0, [x5], #16
    mov edi, 0x4E209800; call a64_emit32     # cmeq.16b v0, v0, #0
    mov edi, 0x6E208421; call a64_emit32     # sub.16b v1, v1, v0
    mov edi, 0xF1000508; call a64_word_b_ne     # subs x8, x8, #1 ; b.ne .vec
    pop rsi; mov edi, eax; call a64_patch_b19
    mov edi, 0x6E303820; call a64_emit32     # uaddlv.16b h0, v1
    mov edi, 0x0E023C00; call a64_emit32     # umov.h w0, v0[0]
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 30f
    mov eax, r15d; shl eax, 5; mov edi, 0xAB000000; or edi, eax; or edi, r15d; call a64_emit32 # adds xCnt, xCnt, x0
    mov rdi, qword ptr [rsp + 16 + 32]; call a64_set_loc # count + 1 loc (#93)
    mov edi, 6; call a64_trap_ne
    jmp 31f
30: mov eax, r15d; shl eax, 5; mov edi, 0x8B000000; or edi, eax; or edi, r15d; call a64_emit32 # add xCnt, xCnt, x0 (#136)
31: mov edi, 0xF10040FF; call a64_word_b_ge     # cmp x7, #16 ; b.ge .chunk
    call a64_patch_b19_r13

    # .scalar: 0..15 remaining bytes
    pop rdi; call a64_patch_b19_here # [SCALAR] (stack +8)
    mov edi, 7; call a64_emit_cbz_ph; push rax # [SDONE] (stack +16)
    mov r13, qword ptr [rip + g_code_len]    # .sc:
    mov edi, 0x384014A0; call a64_emit32     # ldrb w0, [x5], #1
    mov edi, 0x7100001F; call a64_emit32     # cmp w0, #0
    mov edi, 0x9A9F17E0; call a64_emit32     # cset x0, eq (inv=ne=1 -> 0x9A9F17E0)
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 33f
    mov eax, r15d; shl eax, 5; mov edi, 0xAB000000; or edi, eax; or edi, r15d; call a64_emit32 # adds xCnt, xCnt, x0
    mov rdi, qword ptr [rsp + 16 + 32]; call a64_set_loc # count + 1 loc (#93)
    mov edi, 6; call a64_trap_ne
    jmp 32f
33: mov eax, r15d; shl eax, 5; mov edi, 0x8B000000; or edi, eax; or edi, r15d; call a64_emit32 # add xCnt, xCnt, x0 (#136)
32: mov edi, 0xF10004E7; call a64_word_b_ne     # subs x7, x7, #1
    call a64_patch_b19_r13

    pop rdi; call a64_patch_b19_here # [SDONE] (stack +8)
    cmp qword ptr [rip + g_no_bounds_checks], 0; jne 34f
    mov edi, 0; call a64_pop                             # x0 = pending_oob (xLen or 0)
    mov rdi, qword ptr [rsp + 8 + 24]; call a64_set_loc  # comp[i] loc (#93)
    call a64_cbnz_x0                                     # cbnz x0, trap_idx(x0, x0)
    mov edi, eax; xor esi, esi; xor edx, edx; xor ecx, ecx
    call a64_record_trap_idx
34: pop rdi; call a64_patch_b19_here # [DONE] (stack +0)
    mov eax, 1
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
.Lacz_no:
    xor eax, eax
    add rsp, 48; pop r15; pop r14; pop r13; pop rbx; leave; ret
