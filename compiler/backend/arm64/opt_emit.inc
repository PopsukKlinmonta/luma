# compiler/backend/arm64/opt_emit.inc - Optimizing ARM64 Register Allocator, Native FP/FMA Evaluator & Fused Branching
# Included directly by compiler/backend/arm64/codegen.s.

SEC_BSS
.p2align 3
a64_var_loc:        .quad 0                     # i32: 0..31=xReg, 32..63=dReg, <0=stack ([x29 - a64_var_off[v]])
a64_var_weight:     .quad 0                     # u32 loop-weighted reference count
a64_var_first:      .quad 0                     # i32 first AST preorder timestamp (-1=unused)
a64_var_last:       .quad 0                     # i32 last AST preorder timestamp (-1=unused)
a64_var_flags:      .quad 0                     # u8 bit0: addrOf, bit1: reassigned, bit2: klen stdlib init, bit3: ptr escaped
a64_var_klen_off:   .quad 0                     # i32 stack offset below x29 for shadow str len (0=none)
a64_var_tried:      .quad 0                     # u8 scratch flag during interval regalloc
.p2align 3
a64_scan_pos:       .quad 0                     # monotonic AST timestamp during a64_scan_node
a64_klen_barrier:   .quad 0                     # last scan position before a potential string rewind
a64_hoist_f64_on:   .quad 0                     # 1 when d6 holds a loop-hoisted f64 constant
a64_hoist_f64_bits: .quad 0                     # IEEE-754 bits hoisted into d6
a64_div1_var:       .quad 0                     # var_id known == 1.0 (or -1) for x / 1.0 -> x fold
a64_div2_num:       .quad 0                     # var_id X when den == X * 0.5 (or -1) for X / den -> 2.0 fold
a64_div2_den:       .quad 0                     # var_id den == X * 0.5 (or -1)
.p2align 3
a64_fn_is_leaf:     .quad 0                     # 1 if function makes zero calls
a64_fn_has_ext:     .quad 0                     # 1 if function calls extern or target is Windows/UEFI
a64_used_int_mask:  .quad 0                     # bits 0..9 => x19..x28
a64_used_fp_mask:   .quad 0                     # bits 0..23 => d8..d31
a64_save_bytes:     .quad 0                     # bytes pushed by callee-saved stp pairs
a64_has_frame:      .quad 0                     # 0 only for true zero-frame leaf functions
a64_has_spill_params: .quad 0                   # 1 if function receives >7 int/slice or >7 f64 params on stack
a64_f64_cnt:        .quad 0                     # deduplicated f64 .rodata literal pool
a64_f64_vals:       .space 4096 * 8
a64_f64_offs:       .space 4096 * 4
a64_inl_depth:      .quad 0                     # inline expansion nesting depth (0..2)
a64_inl_x_cur:      .quad 0                     # next free scratch xReg for inlining (10..16)
a64_inl_d_cur:      .quad 0                     # next free scratch dReg for inlining (20..32)
a64_inl_ret_active: .quad 0                     # 1 while emitting an inlined callee body
a64_inl_ret_cnt:    .quad 0                     # count of pending b .inline_end jumps
a64_inl_ret_offs:   .space 64 * 4               # u32 code offsets of inline return branches
a64_inl_budget:     .quad 0                     # per-function inline count guard
a64_inl_active_fn:  .space 4 * 4                # u32 active callee fn_idx stack (cycle guard)
a64_nrvo_var:       .quad 0                     # var_id aliased to sret_ptr (var 0), or -1

SEC_TEXT

# --- f64 immediate & literal pool helpers ---

# a64_try_fmov_imm8(rdi=bits64) -> eax (0..255 if representable by `fmov d, #imm8`, else -1)
a64_try_fmov_imm8:
    mov rax, rdi
    shl rax, 16
    test rax, rax
    jnz .Laf8_no
    mov rax, rdi
    shr rax, 48
    mov ecx, eax
    shr ecx, 4
    and ecx, 0x7FF                          # exp
    cmp ecx, 0x3FC
    jb .Laf8_no
    cmp ecx, 0x403
    ja .Laf8_no
    mov edx, eax
    shr edx, 15
    shl edx, 7                              # a << 7
    mov r8d, ecx
    shr r8d, 10
    and r8d, 1
    xor r8d, 1
    shl r8d, 6                              # b << 6
    mov r9d, ecx
    and r9d, 3
    shl r9d, 4                              # cd << 4
    and eax, 15                             # efgh
    or eax, edx
    or eax, r8d
    or eax, r9d
    ret
.Laf8_no:
    mov eax, -1
    ret

# a64_add_rodata_f64(rdi=bits64) -> eax (rodata offset, deduplicated)
a64_add_rodata_f64:
    mov rcx, qword ptr [rip + a64_f64_cnt]
    lea r8, [rip + a64_f64_vals]
    lea r9, [rip + a64_f64_offs]
    xor edx, edx
1:  cmp rdx, rcx
    jae 2f
    cmp qword ptr [r8 + rdx * 8], rdi
    jne 3f
    mov eax, dword ptr [r9 + rdx * 4]
    ret
3:  inc rdx
    jmp 1b
2:  mov rax, qword ptr [rip + g_rodata_len]
    mov r10, qword ptr [rip + g_rodata_buf]
    mov qword ptr [r10 + rax], rdi
    lea r11, [rax + 8]
    mov qword ptr [rip + g_rodata_len], r11
    cmp rcx, 4096
    jae 4f
    mov qword ptr [r8 + rcx * 8], rdi
    mov dword ptr [r9 + rcx * 4], eax
    inc qword ptr [rip + a64_f64_cnt]
4:  ret

# a64_emit_fmov_imm(edi=dst_dreg, rsi=bits64)
a64_emit_fmov_imm:
    push rbx
    push r12
    mov ebx, edi
    and ebx, 31
    mov r12, rsi
    test r12, r12
    jnz 1f
    mov edi, 0x2F00E400                     # movi d<dst>, #0
    or edi, ebx
    call a64_emit32
    pop r12; pop rbx; ret
1:  mov rdi, r12
    call a64_try_fmov_imm8
    cmp eax, 0
    jl 2f
    shl eax, 13
    or eax, 0x1E601000                      # fmov d<dst>, #imm8
    or eax, ebx
    mov edi, eax
    call a64_emit32
    pop r12; pop rbx; ret
2:  mov rdi, r12
    call a64_add_rodata_f64
    mov esi, eax
    mov edi, 9
    call a64_emit_adr_rodata                # adr x9, ro_off
    mov edi, 0xFD400120                     # ldr d<dst>, [x9]
    or edi, ebx
    call a64_emit32
    pop r12; pop rbx; ret

# --- FP variable load/store & register query helpers ---

# a64_try_freg(rdi=node_idx) -> eax (0..31 if NODE_IDENT in dReg or hoisted NODE_FLOAT in d6, else -1)
a64_try_freg:
    cmp rdi, -1
    je .Latf_no
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_KIND]
    cmp edx, NODE_IDENT
    je .Latf_ident
    cmp edx, NODE_FLOAT
    jne .Latf_no
    cmp qword ptr [rip + a64_hoist_f64_on], 0
    je .Latf_no
    mov rcx, qword ptr [rip + a64_hoist_f64_bits]
    cmp qword ptr [rax + NODE_OFF_A], rcx
    jne .Latf_no
    mov eax, 6                              # d6 holds the hoisted constant!
    ret
.Latf_ident:
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS
    jae .Latf_no
    mov rdx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rdx + rcx * 4]
    cmp eax, 32
    jl .Latf_no
    sub eax, 32
    ret
.Latf_no:
    mov eax, -1
    ret

# a64_try_ireg(rdi=node_idx) -> eax (0..31 if NODE_IDENT allocated to xReg, else -1)
a64_try_ireg:
    cmp rdi, -1
    je .Lati_no
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lati_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS
    jae .Lati_no
    mov rdx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rdx + rcx * 4]
    cmp eax, 0
    jl .Lati_no
    cmp eax, 32
    jge .Lati_no
    ret
.Lati_no:
    mov eax, -1
    ret

# a64_load_fvar(edi=var_id, esi=dst_dreg)
a64_load_fvar:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Lalfv_stk
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Lalfv_stk
    cmp eax, 32
    jl .Lalfv_xreg
    sub eax, 32
    cmp eax, r12d
    je .Lalfv_ret
    shl eax, 5
    or eax, 0x1E604000                      # fmov d<dst>, d<src>
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lalfv_ret
.Lalfv_xreg:
    shl eax, 5
    or eax, 0x9E670000                      # fmov d<dst>, x<src>
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lalfv_ret
.Lalfv_stk:
    mov rcx, qword ptr [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Lalfv_big
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xFC4003A0                      # ldur d<dst>, [x29, #-off]
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lalfv_ret
.Lalfv_big:
    mov edi, ebx
    mov esi, 9
    call a64_lea_var
    mov edi, 0xFD400120                     # ldr d<dst>, [x9]
    or edi, r12d
    call a64_emit32
.Lalfv_ret:
    pop r12; pop rbx; ret

# a64_store_fvar(edi=var_id, esi=src_dreg)
a64_store_fvar:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    and r12d, 31
    cmp ebx, A64_MAX_VARS
    jae .Lasfv_stk
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0
    jl .Lasfv_stk
    cmp eax, 32
    jl .Lasfv_xreg
    sub eax, 32
    cmp eax, r12d
    je .Lasfv_ret
    mov edi, r12d
    shl edi, 5
    or edi, 0x1E604000                      # fmov d<dst>, d<src>
    or edi, eax
    call a64_emit32
    jmp .Lasfv_ret
.Lasfv_xreg:
    mov edi, r12d
    shl edi, 5
    or edi, 0x9E660000                      # fmov x<dst>, d<src>
    or edi, eax
    call a64_emit32
    jmp .Lasfv_ret
.Lasfv_stk:
    mov rcx, qword ptr [rip + a64_var_off]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 255
    ja .Lasfv_big
    neg eax
    and eax, 0x1FF
    shl eax, 12
    or eax, 0xFC0003A0                      # stur d<src>, [x29, #-off]
    or eax, r12d
    mov edi, eax
    call a64_emit32
    jmp .Lasfv_ret
.Lasfv_big:
    mov edi, ebx
    mov esi, 9
    call a64_lea_var
    mov edi, 0xFD000120                     # str d<src>, [x9]
    or edi, r12d
    call a64_emit32
.Lasfv_ret:
    pop r12; pop rbx; ret

# --- AST Scanner & Register Allocator ---

# a64_add_weight(edi=var_id, esi=w): records weight AND live-interval timestamp [first, last]
a64_add_weight:
    cmp edi, A64_MAX_VARS
    jae 9f
    mov rcx, qword ptr [rip + a64_var_weight]
    mov eax, dword ptr [rcx + rdi * 4]
    add eax, esi
    cmp eax, 0x3FFFFFFF
    jbe 1f
    mov eax, 0x3FFFFFFF
1:  mov dword ptr [rcx + rdi * 4], eax
    mov r8, qword ptr [rip + a64_scan_pos]
    inc r8
    mov qword ptr [rip + a64_scan_pos], r8
    mov rcx, qword ptr [rip + a64_var_first]
    cmp dword ptr [rcx + rdi * 4], -1
    jne 2f
    mov dword ptr [rcx + rdi * 4], r8d
    jmp 3f
2:  # A use after a possible rewind disqualifies a saved length. Calls
    # have no timestamp of their own, so equality also crosses the barrier.
    mov eax, dword ptr [rip + a64_klen_barrier]
    cmp dword ptr [rcx + rdi * 4], eax
    ja 3f
    mov rcx, qword ptr [rip + a64_var_flags]
    and byte ptr [rcx + rdi], ~4
3:  mov rcx, qword ptr [rip + a64_var_last]
    cmp r8d, dword ptr [rcx + rdi * 4]
    jle 9f
    mov dword ptr [rcx + rdi * 4], r8d
9:  ret

# In a rewind-only program, a loop back edge or a call can reuse storage.
# References are scanned in order, so only the most recent barrier matters.
a64_add_boundary:
    cmp qword ptr [rip + cg_str_may_change], 0
    je 1f
    mov rax, qword ptr [rip + a64_scan_pos]
    mov qword ptr [rip + a64_klen_barrier], rax
1:  ret

# a64_extend_loop_live(edi=loop_start, esi=loop_end): extend loop-carried vars across back-edge
a64_extend_loop_live:
    mov r8, qword ptr [rip + a64_var_first]
    mov r9, qword ptr [rip + a64_var_last]
    xor ecx, ecx
1:  cmp ecx, A64_REG_VARS
    jae 2f
    mov eax, dword ptr [r8 + rcx * 4]
    cmp eax, -1; je 3f
    cmp eax, edi; jge 3f                    # defined inside loop -> not loop-carried
    mov edx, dword ptr [r9 + rcx * 4]
    cmp edx, edi; jl 3f                     # dead before loop
    cmp edx, esi; jge 3f
    mov dword ptr [r9 + rcx * 4], esi       # live throughout loop!
3:  inc ecx
    jmp 1b
2:  ret

# a64_scan_list(rdi=first_node_idx, esi=weight)
a64_scan_list:
    push rbx
    push r12
    mov rbx, rdi
    mov r12d, esi
1:  cmp rbx, -1
    je 2f
    mov rdi, rbx
    mov esi, r12d
    call a64_scan_node
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
2:  pop r12; pop rbx; ret

# a64_scan_node(rdi=node_idx, esi=weight): populates var weights, addrOf flags, leaf/ext flags
a64_scan_node:
    cmp rdi, -1
    je .Lasn_quick_ret
    push rbx
    push r12
    push r13
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13d, esi                           # weight
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;       je .Lasn_block
    cmp eax, NODE_LET;         je .Lasn_let_asg
    cmp eax, NODE_ASSIGN;      je .Lasn_let_asg
    cmp eax, NODE_IDENT;       je .Lasn_ident
    cmp eax, NODE_RETURN;      je .Lasn_a
    cmp eax, NODE_EXPR_STMT;   je .Lasn_a
    cmp eax, NODE_UNARY;       je .Lasn_a
    cmp eax, NODE_CAST;        je .Lasn_a
    cmp eax, NODE_OPT_WRAP;    je .Lasn_a
    cmp eax, NODE_RES_OK;      je .Lasn_a
    cmp eax, NODE_RES_ERR;     je .Lasn_a
    cmp eax, NODE_TRY_OP;      je .Lasn_a
    cmp eax, NODE_AWAIT;       je .Lasn_await
    cmp eax, NODE_FIELD;       je .Lasn_a
    cmp eax, NODE_FIELD_INIT;  je .Lasn_a
    cmp eax, NODE_FIELD_ASSIGN;je .Lasn_ab
    cmp eax, NODE_COALESCE;    je .Lasn_ab
    cmp eax, NODE_BINARY;      je .Lasn_binary
    cmp eax, NODE_IF;          je .Lasn_if
    cmp eax, NODE_WHILE;       je .Lasn_while
    cmp eax, NODE_FOR;         je .Lasn_for
    cmp eax, NODE_FOR_RANGE;   je .Lasn_for_range
    cmp eax, NODE_FOR_EACH;    je .Lasn_for_each
    cmp eax, NODE_SWITCH;      je .Lasn_switch
    cmp eax, NODE_MATCH;       je .Lasn_switch
    cmp eax, NODE_TRY;         je .Lasn_try
    cmp eax, NODE_CALL;        je .Lasn_call
    cmp eax, NODE_METHOD;      je .Lasn_method
    cmp eax, NODE_CALL_IND;    je .Lasn_indirect
    cmp eax, NODE_CLOSURE;     je .Lasn_closure
    cmp eax, NODE_CAP_LOAD;    je .Lasn_ident
    cmp eax, NODE_INDEX;       je .Lasn_index
    cmp eax, NODE_INDEX_ASSIGN;je .Lasn_idx_asg
    cmp eax, NODE_LEN;         je .Lasn_len
    cmp eax, NODE_ARRAY_LIT;   je .Lasn_list_a
    cmp eax, NODE_STRUCT_LIT;  je .Lasn_list_a
    cmp eax, NODE_ENUM_VAL;    je .Lasn_list_a
    cmp eax, NODE_OPT_UNWRAP;  je .Lasn_ident
    jmp .Lasn_ret

.Lasn_block:
.Lasn_list_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_list
    jmp .Lasn_ret

.Lasn_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, r13d
    call a64_add_weight
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lasn_ret
    mov rdx, qword ptr [rip + a64_var_flags]
    or byte ptr [rdx + rdi], 8              # pointer/value escapes beyond .len()!
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    test eax, TY_FUTURE_FLAG; jnz .Lasn_ret
    movzx eax, al
    cmp eax, TY_SLICE_BASE; jb .Lasn_ret
    cmp eax, TY_ARRAY_BASE; jae .Lasn_ret
    inc edi; mov esi, r13d; call a64_add_weight # slice len var (sym + 1)!
    jmp .Lasn_ret

.Lasn_let_asg:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, r13d
    call a64_add_weight
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lasn_a
    # Track known-length single-assignment strings (bit 1 = reassigned, bit 2 = known-len stdlib init)
    mov rdx, qword ptr [rip + a64_var_flags]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_ASSIGN
    jne .Lasn_chk_klen_let
    or byte ptr [rdx + rdi], 2
    jmp .Lasn_la_slice
.Lasn_chk_klen_let:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lasn_la_slice
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL; jne .Lasn_la_slice
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    SWITCH_BUILTIN ecx
    CASE ecx, BUILTIN_PATH_JOIN, .Lasn_mark_klen
    CASE ecx, BUILTIN_PATH_BASENAME, .Lasn_mark_klen
    CASE ecx, BUILTIN_PATH_DIRNAME, .Lasn_mark_klen
    CASE ecx, BUILTIN_PATH_EXT, .Lasn_mark_klen
    CASE ecx, BUILTIN_ENC_B64_ENC, .Lasn_mark_klen
    CASE ecx, BUILTIN_ENC_HEX_ENC, .Lasn_mark_klen
    CASE ecx, BUILTIN_CRYPTO_SHA256, .Lasn_mark_klen
    CASE ecx, BUILTIN_CRYPTO_SHA256_B, .Lasn_mark_klen
    CASE ecx, BUILTIN_CRYPTO_HMAC256, .Lasn_mark_klen
    CASE ecx, BUILTIN_CRYPTO_MD5, .Lasn_mark_klen
    SWITCH_END
    cmp ecx, BUILTIN_CRYPTO_MD5_B;  jne .Lasn_la_slice
.Lasn_mark_klen:
    or byte ptr [rdx + rdi], 4
.Lasn_la_slice:
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    test eax, TY_FUTURE_FLAG; jnz .Lasn_a
    movzx eax, al
    cmp eax, TY_SB; jb .Lasn_a
    cmp eax, TY_SLICE_BASE; jae 1f
    # Assigning through a borrowed parameter can call free/clone.
    mov qword ptr [rip + a64_fn_is_leaf], 0
    jmp .Lasn_a
1:
    cmp eax, TY_ARRAY_BASE; jae .Lasn_a
    inc edi; mov esi, r13d; call a64_add_weight # slice len var (sym + 1)!
.Lasn_await:
    mov qword ptr [rip + a64_fn_is_leaf], 0
.Lasn_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    jmp .Lasn_ret

.Lasn_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call a64_scan_node
    jmp .Lasn_ret

.Lasn_binary:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne .Lasn_ab
    mov qword ptr [rip + a64_fn_is_leaf], 0
    jmp .Lasn_ab

.Lasn_if:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, r13d
    call a64_scan_node
    jmp .Lasn_ret

.Lasn_while:
    inc qword ptr [rip + a64_scan_pos]
    call a64_add_boundary
    push qword ptr [rip + a64_scan_pos]     # loop_start (strictly > all prior defs!)
    mov ebx, r13d
    shl ebx, 3
    cmp ebx, 8192
    jbe 1f
    mov ebx, 8192
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, ebx
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, ebx
    call a64_scan_node
    pop rdi                                 # loop_start
    mov rsi, qword ptr [rip + a64_scan_pos] # loop_end
    call a64_extend_loop_live
    jmp .Lasn_ret

.Lasn_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    inc qword ptr [rip + a64_scan_pos]
    call a64_add_boundary
    push qword ptr [rip + a64_scan_pos]     # loop_start
    mov ebx, r13d
    shl ebx, 3
    cmp ebx, 8192
    jbe 1f
    mov ebx, 8192
1:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, ebx
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, ebx
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov esi, ebx
    call a64_scan_node
    pop rdi
    mov rsi, qword ptr [rip + a64_scan_pos]
    call a64_extend_loop_live
    jmp .Lasn_ret

.Lasn_for_range:
    mov rdi, r12
    call a64_can_unroll_range
    test eax, eax
    jnz .Lasn_fr_unrolled
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    # Codegen stores i = start BEFORE evaluating B (end), so touch i BEFORE scanning B!
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, r13d
    call a64_add_weight
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call a64_scan_node
    inc qword ptr [rip + a64_scan_pos]
    call a64_add_boundary
    push qword ptr [rip + a64_scan_pos]     # loop_start
    mov ebx, r13d
    shl ebx, 3
    cmp ebx, 8192
    jbe 1f
    mov ebx, 8192
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, ebx
    call a64_add_weight
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    mov esi, ebx
    call a64_add_weight
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, ebx
    call a64_scan_node
    # Touch i_var and end_var at loop end too
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_add_weight
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32; mov edi, eax; xor esi, esi; call a64_add_weight
    pop rdi
    mov rsi, qword ptr [rip + a64_scan_pos]
    call a64_extend_loop_live
    jmp .Lasn_ret
.Lasn_fr_unrolled:
    inc qword ptr [rip + a64_scan_pos]
    call a64_add_boundary
    push qword ptr [rip + a64_scan_pos]
    mov ebx, r13d
    shl ebx, 3
    cmp ebx, 8192; jbe 2f
    mov ebx, 8192
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, ebx
    call a64_scan_node
    pop rdi
    mov rsi, qword ptr [rip + a64_scan_pos]
    call a64_extend_loop_live
    jmp .Lasn_ret

.Lasn_for_each:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    inc qword ptr [rip + a64_scan_pos]
    call a64_add_boundary
    push qword ptr [rip + a64_scan_pos]     # loop_start
    mov ebx, r13d
    shl ebx, 3
    cmp ebx, 8192
    jbe 1f
    mov ebx, 8192
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, ebx
    call a64_add_weight
    mov rax, qword ptr [r12 + NODE_OFF_D]
    shr rax, 32
    mov edi, eax
    mov esi, ebx
    call a64_add_weight
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, ebx
    call a64_scan_node
    # Touch container (and slice len sym+1) + loop vars at loop end
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je 3f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi
    xor esi, esi; call a64_add_weight
    pop rdi
    inc edi; xor esi, esi; call a64_add_weight
3:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_add_weight
    mov rax, qword ptr [r12 + NODE_OFF_D]; shr rax, 32; mov edi, eax; xor esi, esi; call a64_add_weight
    pop rdi
    mov rsi, qword ptr [rip + a64_scan_pos]
    call a64_extend_loop_live
    jmp .Lasn_ret

.Lasn_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, r13d
    call a64_add_weight
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1
    je 2f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_add_weight
    # Touch all enum destructuring bindings in NODE_CASE.B BEFORE scanning case body!
    push r14
    mov rax, qword ptr [rsp + 8]
    mov r14, qword ptr [rax + NODE_OFF_B]
10: cmp r14, -1; je 11f
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    push rcx
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    cmp edi, -1; je 12f
    mov esi, r13d; call a64_add_weight
12: pop rcx
    movsxd r14, dword ptr [rcx + NODE_OFF_NEXT]
    jmp 10b
11: pop r14
    mov rax, qword ptr [rsp]
    mov rdi, qword ptr [rax + NODE_OFF_C]
    mov esi, r13d
    call a64_scan_node
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, r13d
    call a64_scan_node
    jmp .Lasn_ret

.Lasn_try:
    # A leaf can unwrap a Result parameter without local spills.
    mov qword ptr [rip + a64_has_frame], 1
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1
    je 1f
    mov esi, r13d
    call a64_add_weight
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, r13d; call a64_scan_node
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1; je 2f
    xor esi, esi; call a64_add_weight
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, r13d; call a64_scan_node
    jmp .Lasn_ret

.Lasn_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_OS_STR_REWIND; je .Lasn_call_bnd
    cmp rbx, qword ptr [rip + g_fn_count]; jb .Lasn_call_bnd
    jmp .Lasn_call_go
.Lasn_call_bnd:
    call a64_add_boundary
.Lasn_call_go:
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_ADDR_OF, .Lasn_addrof
    CASE ebx, BUILTIN_FN_PTR, .Lasn_ret
    CASE ebx, BUILTIN_ASM, .Lasn_ret
    CASE ebx, BUILTIN_MEM_READ, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_WRITE, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_READ8, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_WRITE8, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_READ16, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_WRITE16, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_READ32, .Lasn_call_args
    CASE ebx, BUILTIN_MEM_WRITE32, .Lasn_call_args
    SWITCH_END
    mov qword ptr [rip + a64_fn_is_leaf], 0
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lasn_call_args
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz .Lasn_call_args
    mov qword ptr [rip + a64_fn_has_ext], 1
.Lasn_call_args:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_list
    jmp .Lasn_ret

.Lasn_addrof:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lasn_ret
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lasn_call_args
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS
    jae .Lasn_call_args
    mov rdx, qword ptr [rip + a64_var_flags]
    or byte ptr [rdx + rcx], 1              # addrOf taken -> force stack slot
    jmp .Lasn_call_args

.Lasn_indirect:
    call a64_add_boundary
.Lasn_method:
    mov qword ptr [rip + a64_fn_is_leaf], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call a64_scan_node
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call a64_scan_list
    jmp .Lasn_ret

.Lasn_closure:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    test eax, eax
    jz .Lasn_ret
    mov qword ptr [rip + a64_fn_is_leaf], 0
    dec eax
    imul rbx, rax, CAP_ENTRY_SIZE
    lea rcx, [rip + g_captures]
    add rbx, rcx
    xor r12d, r12d
1:  cmp r12d, dword ptr [rbx + 0]
    jae .Lasn_ret
    mov edi, dword ptr [rbx + 16 + r12 * 4]
    cmp edi, A64_MAX_VARS; jae 2f
    mov rdx, qword ptr [rip + a64_var_flags]
    or byte ptr [rdx + rdi], 8
2:  mov esi, r13d
    call a64_add_weight
    inc r12d
    jmp 1b

.Lasn_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    jne 1f
    mov qword ptr [rip + a64_fn_is_leaf], 0
1:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae 2f
    mov rdx, qword ptr [rip + a64_var_flags]
    or byte ptr [rdx + rdi], 8
2:  mov esi, r13d
    call a64_add_weight
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SLICE_BASE; jb .Lasn_a
    cmp eax, TY_ARRAY_BASE; jae .Lasn_a
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    mov esi, r13d
    call a64_add_weight
    jmp .Lasn_a

.Lasn_idx_asg:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae 2f
    mov rdx, qword ptr [rip + a64_var_flags]
    or byte ptr [rdx + rdi], 8
2:  mov esi, r13d
    call a64_add_weight
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_SLICE_BASE; jb .Lasn_ab
    cmp eax, TY_ARRAY_BASE; jae .Lasn_ab
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    mov esi, r13d
    call a64_add_weight
    jmp .Lasn_ab

.Lasn_len:
    # Only a slice keeps its length in a second variable. A string reads
    # its own pointer and calls a helper, so keep that pointer live.
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    movzx eax, byte ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR
    jne 1f
    mov qword ptr [rip + a64_fn_is_leaf], 0
1:  cmp eax, TY_SLICE_BASE
    jb 2f
    cmp eax, TY_ARRAY_BASE
    jae 2f
    inc edi
2:
    mov esi, r13d
    call a64_add_weight
    jmp .Lasn_ret

.Lasn_ret:
    pop r13; pop r12; pop rbx
.Lasn_quick_ret:
    ret

# a64_var_is_scalar_eligible(edi=var_id) -> eax (0=must_stack, 1=int_reg, 2=f64_reg)
a64_var_is_scalar_eligible:
    cmp edi, A64_MAX_VARS
    jae .Lave_stk
    mov rcx, qword ptr [rip + a64_var_flags]
    test byte ptr [rcx + rdi], 1
    jnz .Lave_stk                           # addrOf taken -> must stay on stack
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rdi * 4]
    movzx edx, al
    cmp edx, TY_ARRAY_BASE
    jb 1f
    cmp edx, TY_ARRAY_BASE + 16
    jb .Lave_stk                            # fixed array (upper 16 bits = N, not VMETA_BYREF!)
1:  test eax, VMETA_BYREF | TY_FUTURE_FLAG
    jnz .Lave_int                           # byref pointer or Future<T> handle -> int register
    push rdx
    mov edi, eax
    call ty_agg_size
    pop rdx
    test eax, eax
    jnz .Lave_stk                           # struct/enum/opt/res/vec/sb/map -> stack
    cmp edx, TY_F64
    je .Lave_f64
.Lave_int:
    mov eax, 1
    ret
.Lave_f64:
    mov eax, 2
    ret
.Lave_stk:
    xor eax, eax
    ret

# a64_analyze_fn(rdi=FnSym ptr): runs scan, regalloc, and 3-pass stack layout
a64_analyze_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    # Initialize just the slots used by this function.
    test r13d, r13d
    jz .Laaf_tables_done
    mov rdi, qword ptr [rip + a64_var_weight]; mov esi, r13d; shl esi, 2; call mem_zero
    mov rdi, qword ptr [rip + a64_var_flags];  mov esi, r13d;             call mem_zero
    mov rdi, qword ptr [rip + a64_var_tried];  mov esi, r13d;             call mem_zero
    mov rdi, qword ptr [rip + a64_var_klen_off]; mov esi, r13d; shl esi, 2; call mem_zero
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r8, qword ptr [rip + a64_var_first]
    mov r9, qword ptr [rip + a64_var_last]
    xor eax, eax
2:  cmp eax, r13d
    jae .Laaf_tables_done
    mov dword ptr [rcx + rax * 4], -1
    mov dword ptr [r8  + rax * 4], -1
    mov dword ptr [r9  + rax * 4], -1
    inc eax
    jmp 2b
.Laaf_tables_done:
    mov qword ptr [rip + a64_klen_barrier], 0
    mov qword ptr [rip + a64_scan_pos], 0
    mov qword ptr [rip + a64_hoist_f64_on], 0
    mov qword ptr [rip + a64_div1_var], -1
    mov qword ptr [rip + a64_div2_num], -1
    mov qword ptr [rip + a64_div2_den], -1
    mov qword ptr [rip + a64_fn_is_leaf], 1
    mov qword ptr [rip + a64_has_frame], 0
    mov qword ptr [rip + a64_has_spill_params], 0
    mov qword ptr [rip + a64_fn_has_ext], 0
    mov qword ptr [rip + a64_used_int_mask], 0
    mov qword ptr [rip + a64_used_fp_mask], 0
    mov qword ptr [rip + a64_cur_fn_has_drop], 0
    mov qword ptr [rip + a64_nrvo_var], -1
    mov rdi, r12
    call a64_detect_nrvo
    mov qword ptr [rip + a64_nrvo_var], rax
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je .Laaf_ext
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    jne .Laaf_chk_drop
.Laaf_ext:
    mov qword ptr [rip + a64_fn_has_ext], 1
.Laaf_chk_drop:
    # A generated clone on return also needs a saved link register.
    movzx eax, byte ptr [r12 + FN_OFF_RET_TYPE]
    sub eax, TY_SB
    cmp eax, TY_SLICE_BASE - TY_SB
    jae 1f
    mov qword ptr [rip + a64_fn_is_leaf], 0
1:
    # Detect owned Vec/SB/Map/Set locals requiring drop in epilogue
    xor ebx, ebx
.Laaf_dloop:
    cmp ebx, r13d
    jae .Laaf_scan
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, VMETA_BYREF | TY_FUTURE_FLAG
    jnz .Laaf_dnext
    movzx edx, al
    cmp edx, TY_SB; jb .Laaf_dnext
    cmp edx, TY_SLICE_BASE; jae .Laaf_dnext
    mov qword ptr [rip + a64_cur_fn_has_drop], 1
    mov qword ptr [rip + a64_fn_is_leaf], 0
.Laaf_dnext:
    inc ebx
    jmp .Laaf_dloop

.Laaf_scan:
    # Incoming sret_ptr and params are all live simultaneously at function entry (first=0, last>=1)
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, rax                            # NODE_FN ptr
    # Detect stack-spilled incoming parameters (>7 int/slice words or >7 f64 params) -> force x29 frame
    xor ecx, ecx                            # x_total
    xor edx, edx                            # f_total
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 10f
    mov ecx, 1
10: mov r8, qword ptr [r14 + NODE_OFF_A]
11: cmp r8, -1; je 12f
    mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r9d, dword ptr [rax + NODE_OFF_TYPE]
    cmp r9d, TY_F64
    jne 111f
    inc edx
    jmp 112f
111:inc ecx
    movzx r9d, r9b
    cmp r9d, TY_SLICE_BASE; jb 112f
    cmp r9d, TY_ARRAY_BASE; jae 112f
    inc ecx
112:movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    jmp 11b
12: cmp ecx, 7; ja 13f
    cmp edx, 7; jbe 14f
13: mov qword ptr [rip + a64_has_spill_params], 1
    mov qword ptr [rip + a64_has_frame], 1
14:
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 1f
    xor edi, edi; mov esi, 2; call a64_add_weight
    mov rax, qword ptr [rip + a64_var_first]
    mov dword ptr [rax], 0
    mov rax, qword ptr [rip + a64_var_last]
    mov dword ptr [rax], 0x3FFFFFFF # sret_ptr live until every return!
1:  mov rbx, qword ptr [r14 + NODE_OFF_A]
2:  cmp rbx, -1
    je 3f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi
    mov esi, 2
    call a64_add_weight
    pop rcx
    cmp ecx, A64_MAX_VARS; jae 20f
    mov rdx, qword ptr [rip + a64_var_first]; mov dword ptr [rdx + rcx * 4], 0
    mov rdx, qword ptr [rip + a64_var_last];  mov dword ptr [rdx + rcx * 4], 1
20: mov rax, qword ptr [rsp]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE; jb 21f
    cmp ecx, TY_ARRAY_BASE; jae 21f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    push rdi
    mov esi, 2
    call a64_add_weight
    pop rcx
    cmp ecx, A64_MAX_VARS; jae 21f
    mov rdx, qword ptr [rip + a64_var_first]; mov dword ptr [rdx + rcx * 4], 0
    mov rdx, qword ptr [rip + a64_var_last];  mov dword ptr [rdx + rcx * 4], 1
21: pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
3:
    mov qword ptr [rip + a64_scan_pos], 2
    mov rdi, qword ptr [r14 + NODE_OFF_B]
    mov esi, 1
    call a64_scan_node

    # If NRVO matched a local struct V, transfer its access weight to var 0 (sret_ptr)
    mov rax, qword ptr [rip + a64_nrvo_var]
    cmp rax, 0
    jl .Laaf_fp_alloc
    mov rcx, qword ptr [rip + a64_var_weight]
    mov esi, dword ptr [rcx + rax * 4]
    xor edi, edi
    call a64_add_weight

    # --- Interval-Coloring Register Allocation: FP (f64) pool ---
    # Picks highest-weight unallocated f64 var and assigns the first pool dReg with no live-interval overlap!
.Laaf_fp_alloc:
    # Later variables keep their stack locations. Bound the conflict scans.
    mov eax, A64_REG_VARS
    cmp r13d, eax
    cmova r13d, eax
    cmp qword ptr [rip + a64_fn_is_leaf], 0
    jne .Laaf_fp_leaf
    cmp qword ptr [rip + a64_fn_has_ext], 0
    jne .Laaf_fp_std
    lea r14, [rip + .La64_fp_pool_all]
    mov r15d, 12                            # d8..d19 (Luma callee-saved)
    jmp .Laaf_fp_loop_init
.Laaf_fp_std:
    lea r14, [rip + .La64_fp_pool_std]
    mov r15d, 8                             # d8..d15 (strict AAPCS64)
    jmp .Laaf_fp_loop_init
.Laaf_fp_leaf:
    lea r14, [rip + .La64_fp_pool_leaf]
    mov r15d, 24                            # d20..d31 (free) then d8..d19 (callee-saved)
.Laaf_fp_loop_init:
.Laaf_fpl:
    # Find highest-weight untried f64 scalar var
    mov r8d, -1                             # best var
    xor r9d, r9d                            # best weight
    xor r10d, r10d                          # v
.Laaf_fp_find:
    cmp r10d, r13d
    jae .Laaf_fp_pick
    mov rcx, qword ptr [rip + a64_var_tried]
    cmp byte ptr [rcx + r10], 0
    jne .Laaf_fp_fn
    mov rcx, qword ptr [rip + a64_var_weight]
    mov eax, dword ptr [rcx + r10 * 4]
    cmp eax, r9d
    jbe .Laaf_fp_fn
    push rax; push r8; push r9; push r10
    mov edi, r10d
    call a64_var_is_scalar_eligible
    mov edx, eax
    pop r10; pop r9; pop r8; pop rax
    cmp edx, 2
    jne .Laaf_fp_fn
    mov r8d, r10d
    mov r9d, eax
.Laaf_fp_fn:
    inc r10d
    jmp .Laaf_fp_find
.Laaf_fp_pick:
    cmp r8d, -1
    je .Laaf_int_start
    mov rcx, qword ptr [rip + a64_var_tried]
    mov byte ptr [rcx + r8], 1
    # Find first pool dReg whose assigned vars do NOT overlap [first[r8], last[r8]]
    xor ebx, ebx                            # pool idx
.Laaf_fp_tryreg:
    cmp ebx, r15d
    jae .Laaf_fpl                           # all pool regs conflict -> stays spilled
    movzx eax, byte ptr [r14 + rbx]         # dreg (8..31)
    lea ecx, [eax + 32]                     # encoded loc
    push rax; push rcx; push r8
    mov edi, r8d; mov esi, ecx; mov edx, r13d
    call a64_reg_conflicts
    mov edx, eax
    pop r8; pop rcx; pop rax
    test edx, edx
    jz .Laaf_fp_assign
    inc ebx
    jmp .Laaf_fp_tryreg
.Laaf_fp_assign:
    mov rdx, qword ptr [rip + a64_var_loc]
    mov dword ptr [rdx + r8 * 4], ecx
    cmp eax, 20
    jae .Laaf_fpl
    sub eax, 8
    bts qword ptr [rip + a64_used_fp_mask], rax
    jmp .Laaf_fpl

    # --- Interval-Coloring Register Allocation: Integer / Pointer pool ---
.Laaf_int_start:
    cmp qword ptr [rip + a64_fn_is_leaf], 0
    jne .Laaf_int_leaf
    lea r14, [rip + .La64_int_pool_cs]
    mov r15d, 10
    jmp .Laaf_int_alloc
.Laaf_int_leaf:
    lea r14, [rip + .La64_int_pool_leaf]
    mov r15d, 16

.Laaf_int_alloc:
.Laaf_il:
    mov r8d, -1
    xor r9d, r9d
    xor r10d, r10d
.Laaf_int_find:
    cmp r10d, r13d
    jae .Laaf_int_pick
    mov rcx, qword ptr [rip + a64_var_tried]
    cmp byte ptr [rcx + r10], 0
    jne .Laaf_int_fn
    mov rcx, qword ptr [rip + a64_var_weight]
    mov eax, dword ptr [rcx + r10 * 4]
    cmp eax, r9d
    jbe .Laaf_int_fn
    push rax; push r8; push r9; push r10
    mov edi, r10d
    call a64_var_is_scalar_eligible
    mov edx, eax
    pop r10; pop r9; pop r8; pop rax
    cmp edx, 1
    jne .Laaf_int_fn
    mov r8d, r10d
    mov r9d, eax
.Laaf_int_fn:
    inc r10d
    jmp .Laaf_int_find
.Laaf_int_pick:
    cmp r8d, -1
    je .Laaf_save_calc
    mov rcx, qword ptr [rip + a64_var_tried]
    mov byte ptr [rcx + r8], 1
    xor ebx, ebx
.Laaf_int_tryreg:
    cmp ebx, r15d
    jae .Laaf_il
    movzx eax, byte ptr [r14 + rbx]         # xreg
    push rax; push r8
    mov edi, r8d; mov esi, eax; mov edx, r13d
    call a64_reg_conflicts
    mov edx, eax
    pop r8; pop rax
    test edx, edx
    jz .Laaf_int_assign
    inc ebx
    jmp .Laaf_int_tryreg
.Laaf_int_assign:
    mov rdx, qword ptr [rip + a64_var_loc]
    mov dword ptr [rdx + r8 * 4], eax
    cmp eax, 19
    jb .Laaf_il
    sub eax, 19
    bts qword ptr [rip + a64_used_int_mask], rax
    jmp .Laaf_il

    # --- Compute save_bytes = (used int pairs + used fp pairs) * 16 ---
.Laaf_save_calc:
    movzx r13d, word ptr [r12 + FN_OFF_NVARS]
    xor r14d, r14d                          # pair count
    mov rax, qword ptr [rip + a64_used_int_mask]
    xor ecx, ecx
1:  cmp ecx, 5
    jae 2f
    test rax, 3
    jz 3f
    inc r14d
3:  shr rax, 2
    inc ecx
    jmp 1b
2:  mov rax, qword ptr [rip + a64_used_fp_mask]
    xor ecx, ecx
4:  cmp ecx, 12
    jae 5f
    test rax, 3
    jz 6f
    inc r14d
6:  shr rax, 2
    inc ecx
    jmp 4b
5:  shl r14d, 4
    mov qword ptr [rip + a64_save_bytes], r14

    # --- 4-Pass Stack Layout: (0) spilled scalars, (1) hot aggregates, (2) cold/temp aggregates, (3) arrays ---
    # Placing hot user aggregates (weight > 0) before elided temp structs keeps them inside [-256, 0] for 1-insn ldur/stur!
    xor r9d, r9d                            # local_bytes
    mov qword ptr [rip + a64_str_cache_off], 0
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_STR_INDEX
    jz 1f
    cmp qword ptr [rip + cg_str_may_change], 0
    jne 1f
    mov r9d, 16
    lea rax, [r14 + 16]
    mov qword ptr [rip + a64_str_cache_off], rax
1:
    # Untracked writes and shared inputs can change outside a rewind.
    # For explicit rewinds the scan already discarded stale lengths.
    cmp qword ptr [rip + cg_str_reset_shared], 0
    jne .Laaf_klen_done
    xor r8d, r8d
.Laaf_klen_loop:
    cmp r8d, r13d; jae .Laaf_klen_done
    mov rcx, qword ptr [rip + a64_var_flags]
    movzx eax, byte ptr [rcx + r8]
    and eax, 7
    cmp eax, 4; jne .Laaf_klen_next
    mov rsi, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rsi + r8 * 4]
    test eax, VMETA_BYREF | TY_FUTURE_FLAG; jnz .Laaf_klen_next
    cmp al, TY_STR; jne .Laaf_klen_next
    lea rax, [r14 + r9 + 8]
    cmp rax, 255; ja .Laaf_klen_done
    add r9d, 8
    mov rdx, qword ptr [rip + a64_var_klen_off]
    mov dword ptr [rdx + r8 * 4], eax
.Laaf_klen_next:
    inc r8d; jmp .Laaf_klen_loop
.Laaf_klen_done:
    xor r15d, r15d                          # pass 0, 1, 2, 3
.Laaf_pass:
    cmp r15d, 4
    jae .Laaf_ldone
    xor r8d, r8d
.Laaf_vloop:
    cmp r8d, r13d
    jae .Laaf_pnext
    cmp r8d, dword ptr [rip + a64_nrvo_var]
    je .Laaf_vnext                          # NRVO var lives directly in caller's sret_ptr!
    mov rcx, qword ptr [rip + a64_var_loc]
    cmp dword ptr [rcx + r8 * 4], -1
    jne .Laaf_vnext                         # already in hardware register
    mov rsi, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rsi + r8 * 4]
    movzx edx, al
    # Classify variable into pass 0 (scalar), 1 (hot agg), 2 (cold/temp agg), or 3 (array)
    cmp edx, TY_ARRAY_BASE
    jb 1f
    cmp edx, TY_ARRAY_BASE + 16
    jb .Laaf_cls_array
1:  test eax, VMETA_BYREF
    jnz .Laaf_cls_scalar
    push rax; push rdx; push r8; push r9
    mov edi, eax
    call ty_agg_size
    mov ecx, eax
    pop r9; pop r8; pop rdx; pop rax
    test ecx, ecx
    jnz .Laaf_cls_agg
.Laaf_cls_scalar:
    cmp r15d, 0
    jne .Laaf_vnext
    add r9d, 8
    lea eax, [r9d + r14d]
    mov rcx, qword ptr [rip + a64_var_off]
    mov dword ptr [rcx + r8 * 4], eax
    jmp .Laaf_vnext
.Laaf_cls_agg:
    mov rsi, qword ptr [rip + a64_var_weight]
    cmp dword ptr [rsi + r8 * 4], 0
    je .Laaf_cls_agg_cold
    cmp r15d, 1
    jne .Laaf_vnext
    jmp .Laaf_cls_agg_place
.Laaf_cls_agg_cold:
    cmp r15d, 2
    jne .Laaf_vnext
.Laaf_cls_agg_place:
    add r9d, ecx
    lea eax, [r9d + r14d]
    mov rcx, qword ptr [rip + a64_var_off]
    mov dword ptr [rcx + r8 * 4], eax
    jmp .Laaf_vnext
.Laaf_cls_array:
    cmp r15d, 3
    jne .Laaf_vnext
    and edx, 15
    lea rdi, [rip + g_ty_size]
    movzx edx, byte ptr [rdi + rdx]
    shr eax, 16
    imul eax, edx
    add eax, 7
    and eax, -8
    add r9d, eax
    cmp eax, 64
    jb 10f
    lea ecx, [r9d + r14d + 63]
    and ecx, -64
    sub ecx, r14d
    mov r9d, ecx
10: lea eax, [r9d + r14d]
    mov rcx, qword ptr [rip + a64_var_off]
    mov dword ptr [rcx + r8 * 4], eax
.Laaf_vnext:
    inc r8d
    jmp .Laaf_vloop
.Laaf_pnext:
    inc r15d
    jmp .Laaf_pass

.Laaf_ldone:
    add r9d, 15
    and r9d, -16
    mov qword ptr [rip + a64_frame_sz], r9

    # Only leaves without handlers, locals or saved registers can omit x29.
    cmp qword ptr [rip + a64_has_frame], 0
    jne 9f
    mov qword ptr [rip + a64_has_frame], 1
    cmp qword ptr [rip + a64_fn_is_leaf], 0
    je 9f
    test r9d, r9d
    jnz 9f
    test r14d, r14d
    jnz 9f
    mov qword ptr [rip + a64_has_frame], 0
9:  pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Fast direct struct field address classifier ---
# a64_field_root(rdi=NODE_FIELD ptr) -> eax = base_reg (0..31), or -1 (x29-relative signed off in edx), or -2 (complex)
#                                       edx = byte offset (non-negative if base_reg >= 0; signed if -1)
# Clobbers only x9 if loading spilled BYREF pointer; NEVER touches d0..d31.
a64_field_root:
    push rbx
    push r12
    xor ebx, ebx                            # accumulated field offset
    mov r12, rdi
1:  add ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1
    je .Lafr_cpx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FIELD
    jne 2f
    mov r12, rax
    jmp 1b
2:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lafr_cpx
    mov r12d, dword ptr [rax + NODE_OFF_SYM]
    cmp r12d, A64_MAX_VARS
    jae .Lafr_cpx
    cmp r12d, dword ptr [rip + a64_nrvo_var]
    jne 21f
    xor r12d, r12d                          # NRVO var -> treat as BYREF var 0 (sret_ptr)!
    jmp .Lafr_byref
21: mov edi, r12d
    call a64_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jnz .Lafr_local
.Lafr_byref:
    # BYREF struct pointer: either in xReg or on stack
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + r12 * 4]
    cmp eax, 0
    jl 3f
    cmp eax, 32
    jge .Lafr_cpx
    mov edx, ebx
    pop r12; pop rbx; ret
3:  mov edi, r12d
    mov esi, 9
    call a64_load_var                       # x9 = byref struct ptr
    mov eax, 9
    mov edx, ebx
    pop r12; pop rbx; ret
.Lafr_local:
    mov rcx, qword ptr [rip + a64_var_off]
    mov edx, ebx
    sub edx, dword ptr [rcx + r12 * 4]      # signed offset from x29: field_off - var_off
    mov eax, -1
    pop r12; pop rbx; ret
.Lafr_cpx:
    mov eax, -2
    pop r12; pop rbx; ret

# --- Pure FP-tree check & Native ARM64 f64 Expression Evaluator ---

# a64_fexpr_pure(rdi=node_idx, esi=budget): returns 1 iff subtree is pure FP and fits in `esi` temp d-regs
a64_fexpr_pure:
    cmp rdi, -1
    je .Lafp_no
    cmp esi, 1
    jl .Lafp_no
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_FLOAT;  je .Lafp_yes
    cmp ecx, NODE_IDENT;  je .Lafp_yes
    cmp ecx, NODE_UNARY;  je .Lafp_unary
    cmp ecx, NODE_BINARY; je .Lafp_bin
    cmp ecx, NODE_CAST;   je .Lafp_cast
    cmp ecx, NODE_FIELD;  je .Lafp_field
.Lafp_no:
    xor eax, eax
    ret
.Lafp_yes:
    mov eax, 1
    ret
.Lafp_unary:
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS
    jne .Lafp_no
    mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp a64_fexpr_pure
.Lafp_cast:
    mov edx, dword ptr [rax + NODE_OFF_AUX]
    cmp edx, TY_F64
    je 1f
    cmp edx, TY_F32
    je .Lafp_no
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1
    je .Lafp_no
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lafp_yes
    cmp ecx, NODE_INT;   je .Lafp_yes
    jmp .Lafp_no
1:  mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp a64_fexpr_pure
.Lafp_field:
2:  mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1
    je .Lafp_no
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lafp_yes
    cmp ecx, NODE_FIELD; jne .Lafp_no
    mov rax, rdx
    jmp 2b
.Lafp_bin:
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je 3f
    cmp ecx, TOK_MINUS; je 3f
    cmp ecx, TOK_STAR;  je 3f
    cmp ecx, TOK_SLASH; je 3f
    jmp .Lafp_no
3:  push rbx
    push r12
    mov rbx, rax
    mov r12d, esi                           # budget for lhs
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov esi, r12d
    call a64_fexpr_pure
    test eax, eax
    jz 4f
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call a64_try_freg
    cmp eax, 0
    jge 5f                                  # rhs is in a pinned dReg -> uses 0 temps!
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    lea esi, [r12d - 1]                     # rhs uses remaining budget - 1
    call a64_fexpr_pure
    jmp 4f
5:  mov eax, 1
4:  pop r12; pop rbx; ret

# a64_is_f64_zero(rdi=node_idx) -> eax (1 if NODE_FLOAT == +0.0)
a64_is_f64_zero:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT
    jne 9f
    cmp qword ptr [rax + NODE_OFF_A], 0
    jne 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# a64_is_f64_mul(rdi=node_idx) -> eax (1 if NODE_BINARY TOK_STAR TY_F64)
a64_is_f64_mul:
    cmp rdi, -1
    je 9f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR
    jne 9f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64
    jne 9f
    mov eax, 1
    ret
9:  xor eax, eax
    ret

# a64_emit_fexpr_into(rdi=node_idx, esi=dst_dreg, edx=tmp_base)
# Evaluates TY_F64 node into d<dst_dreg> using only temps d<tmp_base>..d6.
a64_emit_fexpr_into:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r13d, esi                           # dst_dreg
    mov r14d, edx                           # tmp_base
    cmp rdi, -1
    je .Lafe_zero
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_FLOAT;  je .Lafe_float
    cmp eax, NODE_IDENT;  je .Lafe_ident
    cmp eax, NODE_FIELD;  je .Lafe_field
    cmp eax, NODE_INDEX;  je .Lafe_index
    cmp eax, NODE_UNARY;  je .Lafe_unary
    cmp eax, NODE_CAST;   je .Lafe_cast
    cmp eax, NODE_BINARY; je .Lafe_binary
    cmp eax, NODE_CALL;   je .Lafe_call
    jmp .Lafe_fallback

.Lafe_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rbx, qword ptr [rip + g_fn_count]
    jae .Lafe_fallback
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lafe_fallback
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz 1f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Lafe_fallback
1:  mov rdi, r12
    mov esi, -1
    xor edx, edx
    call a64_emit_user_call                 # f64 result already in d0!
    test r13d, r13d
    jz .Lafe_ret
    mov edi, 0x1E604000                     # fmov d<dst>, d0
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_zero:
    mov edi, 0x2F00E400
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_float:
    mov edi, r13d
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_emit_fmov_imm
    jmp .Lafe_ret

.Lafe_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, r13d
    call a64_load_fvar
    jmp .Lafe_ret

.Lafe_field:
    mov rdi, r12
    call a64_field_root                     # eax = base_reg / -1 / -2, edx = off
    cmp eax, -2
    je .Lafe_field_cpx
    cmp eax, -1
    je .Lafe_field_x29
    # Positive offset from x<eax>: if multiple of 8 and <= 32760 -> single ldr d<dst>, [xBase, #off]
    test edx, 7
    jnz .Lafe_field_add
    cmp edx, 32760
    ja .Lafe_field_add
    shr edx, 3
    shl edx, 10
    shl eax, 5
    or eax, edx
    or eax, 0xFD400000                      # ldr d<dst>, [xBase, #off]
    or eax, r13d
    mov edi, eax
    call a64_emit32
    jmp .Lafe_ret
.Lafe_field_add:
    push rdx
    mov esi, eax
    mov edi, 9
    call a64_mov_rr
    pop rsi
    mov edi, 9
    call a64_add_reg_imm
    mov edi, 0xFD400120                     # ldr d<dst>, [x9]
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret
.Lafe_field_x29:
    cmp edx, -256
    jl .Lafe_field_x29_big
    cmp edx, 255
    jg .Lafe_field_x29_big
    and edx, 0x1FF
    shl edx, 12
    or edx, 0xFC4003A0                      # ldur d<dst>, [x29, #signed_off]
    or edx, r13d
    mov edi, edx
    call a64_emit32
    jmp .Lafe_ret
.Lafe_field_x29_big:
    # x9 = x29 + signed_off (edx < 0 -> sub x9, x29, #-edx)
    neg edx
    cmp edx, 4095; ja 1f
    mov edi, edx; shl edi, 10; or edi, 0xD10003A9; call a64_emit32 # sub x9, x29, #imm12
    jmp 2f
1:  mov edi, 9
    mov esi, edx
    call a64_mov_imm64
    mov edi, 0xCB0903A9; call a64_emit32    # sub x9, x29, x9
2:  mov edi, 0xFD400120
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret
.Lafe_field_cpx:
    call a64_expr_a
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_add_reg_imm
    mov edi, 0xFD400000                     # ldr d<dst>, [x0]
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_index:
    call a64_ireg_a
    cmp eax, 0
    jl 1f
    xor edi, edi
    mov esi, eax
    call a64_mov_rr
    jmp 2f
1:  call a64_expr_a
2:  mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a64_emit_elem_addr                 # x3 = elem addr
    mov edi, 0xFD400060                     # ldr d<dst>, [x3]
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_unary:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_MINUS
    jne .Lafe_fallback
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_try_freg
    cmp eax, 0
    jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    mov edx, r14d
    call a64_emit_fexpr_into
    mov eax, r14d
1:  shl eax, 5
    or eax, 0x1E614000                      # fneg d<dst>, d<src>
    or eax, r13d
    mov edi, eax
    call a64_emit32
    jmp .Lafe_ret

.Lafe_cast:
    mov ebx, dword ptr [r12 + NODE_OFF_AUX]
    cmp ebx, TY_F64
    je .Lafe_cast_noop
    cmp ebx, TY_F32
    je .Lafe_cast_f32
    # Integer -> f64 direct scvtf/ucvtf
    call a64_ireg_a
    cmp eax, 0
    jge 1f
    call a64_expr_a
    xor eax, eax
1:  shl eax, 5
    cmp ebx, TY_U64
    je 2f
    or eax, 0x9E620000                      # scvtf d<dst>, x<src>
    jmp 3f
2:  or eax, 0x9E630000                      # ucvtf d<dst>, x<src>
3:  or eax, r13d
    mov edi, eax
    call a64_emit32
    jmp .Lafe_ret
.Lafe_cast_noop:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    mov edx, r14d
    call a64_emit_fexpr_into
    jmp .Lafe_ret
.Lafe_cast_f32:
    call a64_expr_a
    mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    mov edi, 0x1E22C000
    or edi, r13d
    call a64_emit32                         # fcvt d<dst>, s0
    jmp .Lafe_ret

.Lafe_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    # Special: x / v where v == 1.0 -> x, OR X / v where v == X * 0.5 (X > 1.0) -> 2.0 (IEEE-754 exact!)
    cmp ebx, TOK_SLASH
    jne .Lafe_chk_neg0
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lafe_chk_neg0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lafe_chk_neg0
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, dword ptr [rip + a64_div1_var]
    jne .Lafe_chk_div2
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d; mov edx, r14d
    call a64_emit_fexpr_into
    jmp .Lafe_ret
.Lafe_chk_div2:
    cmp ecx, dword ptr [rip + a64_div2_den]
    jne .Lafe_chk_neg0
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lafe_chk_neg0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lafe_chk_neg0
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, dword ptr [rip + a64_div2_num]
    jne .Lafe_chk_neg0
    mov edi, 0x1E601000                     # fmov d<dst>, #2.0 (imm8=0x00 -> 2.0!)
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_chk_neg0:
    # Special: 0.0 - x -> fneg
    cmp ebx, TOK_MINUS
    jne .Lafe_chk_fma
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_is_f64_zero
    test eax, eax
    jz .Lafe_chk_fma
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_freg
    cmp eax, 0
    jge 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r14d
    mov edx, r14d
    call a64_emit_fexpr_into
    mov eax, r14d
1:  shl eax, 5
    or eax, 0x1E614000                      # fneg d<dst>, d<src>
    or eax, r13d
    mov edi, eax
    call a64_emit32
    jmp .Lafe_ret

.Lafe_chk_fma:
    # FMA fusion when tmp_base <= 4 and all 3 operands are pure FP trees:
    #   (a*b) + c  -> fmadd  d<dst>, dA, dB, dC  (0x1F400000)
    #   c + (a*b)  -> fmadd  d<dst>, dA, dB, dC  (0x1F400000)
    #   c - (a*b)  -> fmsub  d<dst>, dA, dB, dC  (0x1F408000)
    #   (a*b) - c  -> fnmsub d<dst>, dA, dB, dC  (0x1F608000)
    cmp r14d, 4
    ja .Lafe_bin_std
    cmp ebx, TOK_PLUS
    je .Lafe_fma_plus
    cmp ebx, TOK_MINUS
    jne .Lafe_bin_std
    # Check c - (a * b) -> fmsub
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_is_f64_mul
    test eax, eax
    jz .Lafe_fma_sub_lhs
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, qword ptr [rax + NODE_OFF_B]
    mov rdx, qword ptr [r12 + NODE_OFF_A]
    mov ecx, 0x1F408000                     # fmsub
    jmp .Lafe_try_emit_fma
.Lafe_fma_sub_lhs:
    # Check (a * b) - c -> fnmsub
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_is_f64_mul
    test eax, eax
    jz .Lafe_bin_std
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, qword ptr [rax + NODE_OFF_B]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov ecx, 0x1F608000                     # fnmsub
    jmp .Lafe_try_emit_fma
.Lafe_fma_plus:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_is_f64_mul
    test eax, eax
    jz .Lafe_fma_plus_rhs
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, qword ptr [rax + NODE_OFF_B]
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    mov ecx, 0x1F400000                     # fmadd
    jmp .Lafe_try_emit_fma
.Lafe_fma_plus_rhs:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_is_f64_mul
    test eax, eax
    jz .Lafe_bin_std
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, qword ptr [rax + NODE_OFF_B]
    mov rdx, qword ptr [r12 + NODE_OFF_A]
    mov ecx, 0x1F400000                     # fmadd

.Lafe_try_emit_fma:
    # rdi=nA, rsi=nB, rdx=nC, ecx=base_opcode
    sub rsp, 48
    mov qword ptr [rsp + 0], rdi
    mov qword ptr [rsp + 8], rsi
    mov qword ptr [rsp + 16], rdx
    mov dword ptr [rsp + 24], ecx
    # Check temp budgets: nA has (7 - r14d), nB has (6 - r14d), nC has (5 - r14d)
    mov esi, 7; sub esi, r14d; call a64_fexpr_pure
    test eax, eax; jz .Lafe_fma_abort
    mov rdi, qword ptr [rsp + 8];  mov esi, 6; sub esi, r14d; call a64_fexpr_pure
    test eax, eax; jz .Lafe_fma_abort
    mov rdi, qword ptr [rsp + 16]; mov esi, 5; sub esi, r14d; call a64_fexpr_pure
    test eax, eax; jz .Lafe_fma_abort

    # Evaluate nA, nB, nC using at most 3 temps starting at r14d (r14d <= 4 => max d6!)
    mov r15d, r14d                          # next free temp reg
    mov rdi, qword ptr [rsp + 0]; call a64_try_freg
    cmp eax, 0; jge 1f
    mov eax, r15d; inc r15d
    push rax
    mov rdi, qword ptr [rsp + 8]; mov esi, eax; mov edx, eax; call a64_emit_fexpr_into
    pop rax
1:  mov dword ptr [rsp + 28], eax           # regA
    # Deduplicate identical field square (e.g. `s.r * s.r`) -> reuse regA with zero second load!
    mov rdi, qword ptr [rsp + 0]; mov rsi, qword ptr [rsp + 8]
    call a64_same_simple_field
    test eax, eax; jz 11f
    mov eax, dword ptr [rsp + 28]
    jmp 2f
11: mov rdi, qword ptr [rsp + 8]; call a64_try_freg
    cmp eax, 0; jge 2f
    mov eax, r15d; inc r15d
    push rax
    mov rdi, qword ptr [rsp + 16]; mov esi, eax; mov edx, eax; call a64_emit_fexpr_into
    pop rax
2:  mov dword ptr [rsp + 32], eax           # regB
    mov rdi, qword ptr [rsp + 16]; call a64_try_freg
    cmp eax, 0; jge 3f
    mov eax, r15d; inc r15d
    push rax
    mov rdi, qword ptr [rsp + 24]; mov esi, eax; mov edx, eax; call a64_emit_fexpr_into
    pop rax
3:  # eax = regC, [rsp+28]=regA, [rsp+32]=regB, [rsp+24]=base_op
    mov edi, dword ptr [rsp + 24]
    mov ecx, dword ptr [rsp + 32]; shl ecx, 16; or edi, ecx  # Rm = regB
    shl eax, 10; or edi, eax                                 # Ra = regC
    mov ecx, dword ptr [rsp + 28]; shl ecx, 5;  or edi, ecx  # Rn = regA
    or edi, r13d                                             # Rd = dst_dreg
    call a64_emit32
    add rsp, 48
    jmp .Lafe_ret

.Lafe_fma_abort:
    add rsp, 48

.Lafe_bin_std:
    # Standard f64 binary op: +, -, *, /
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call a64_try_freg; mov r15d, eax # regA or -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_freg; mov ecx, eax  # regB or -1
    cmp r15d, 0
    jl .Lafe_b_lhs_eval
    cmp ecx, 0
    jge .Lafe_b_emit                        # BOTH in d-regs!
    # lhs in d-reg (r15d), eval rhs into d<r14d>
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r14d
    mov edx, r14d
    call a64_emit_fexpr_into
    mov ecx, r14d
    jmp .Lafe_b_emit

.Lafe_b_lhs_eval:
    cmp ecx, 0
    jl .Lafe_b_both_eval
    # rhs in d-reg (ecx), eval lhs into d<r14d>
    push rcx
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    mov edx, r14d
    call a64_emit_fexpr_into
    pop rcx
    mov r15d, r14d
    jmp .Lafe_b_emit

.Lafe_b_both_eval:
    # Neither in d-reg: check if rhs fits in remaining temp budget (6 - r14d)
    cmp r14d, 6
    jae .Lafe_b_spill
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, 6
    sub esi, r14d                           # budget for d<r14d+1>..d6
    call a64_fexpr_pure
    test eax, eax
    jz .Lafe_b_spill
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    mov edx, r14d
    call a64_emit_fexpr_into
    lea eax, [r14d + 1]
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, eax
    mov edx, eax
    call a64_emit_fexpr_into
    mov r15d, r14d
    lea ecx, [r14d + 1]
    jmp .Lafe_b_emit

.Lafe_b_spill:
    # Impure rhs (or deep nesting): tmp_base == 0 invariant holds; spill lhs to stack
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi
    xor edx, edx
    call a64_emit_fexpr_into
    mov edi, 0x1E604001; call a64_emit32    # fmov d1, d0
    mov edi, 0xFC4107E0; call a64_emit32    # ldr d0, [sp], #16
    xor r15d, r15d
    mov ecx, 1

.Lafe_b_emit:
    # r15d = regA, ecx = regB, ebx = op, r13d = dst_dreg
    mov edi, 0x1E602800                     # fadd
    cmp ebx, TOK_PLUS;  je 1f
    mov edi, 0x1E603800                     # fsub
    cmp ebx, TOK_MINUS; je 1f
    mov edi, 0x1E600800                     # fmul
    cmp ebx, TOK_STAR;  je 1f
    mov edi, 0x1E601800                     # fdiv
1:  shl ecx, 16
    shl r15d, 5
    or edi, ecx
    or edi, r15d
    or edi, r13d
    call a64_emit32
    jmp .Lafe_ret

.Lafe_fallback:
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call a64_emit_expr
    mov edi, 0x9E670000                     # fmov d<dst>, x0
    or edi, r13d
    call a64_emit32

.Lafe_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Fused Conditional Branch Emitter (zero cset/cbz overhead) ---

# a64_emit_fcmp_pair(rdi=lhs_idx, rsi=rhs_idx) -> emits `fcmp dA, dB` or `fcmp dA, #0.0`
a64_emit_fcmp_pair:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rdi, r12
    call a64_is_f64_zero
    test eax, eax
    jz 1f
    mov rdi, rbx; call a64_try_freg
    cmp eax, 0; jge 2f
    mov rdi, rbx; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    xor eax, eax
2:  shl eax, 5
    or eax, 0x1E602008                      # fcmp dA, #0.0
    mov edi, eax; call a64_emit32
    pop r13; pop r12; pop rbx; ret
1:  mov rdi, rbx; call a64_try_freg; mov r13d, eax
    mov rdi, r12; call a64_try_freg; mov ecx, eax
    cmp r13d, 0; jl 3f
    cmp ecx, 0; jge 6f
    mov rdi, r12; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    xor ecx, ecx
    jmp 6f
3:  cmp ecx, 0; jl 4f
    push rcx
    mov rdi, rbx; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    pop rcx
    xor r13d, r13d
    jmp 6f
4:  mov rdi, r12; mov esi, 6; call a64_fexpr_pure
    test eax, eax; jz 5f
    mov rdi, rbx; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    mov rdi, r12; mov esi, 1; mov edx, 1; call a64_emit_fexpr_into
    xor r13d, r13d; mov ecx, 1
    jmp 6f
5:  mov rdi, rbx; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    mov rdi, r12; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    mov edi, 0x1E604001; call a64_emit32    # fmov d1, d0
    mov edi, 0xFC4107E0; call a64_emit32    # ldr d0, [sp], #16
    xor r13d, r13d; mov ecx, 1
6:  shl ecx, 16
    shl r13d, 5
    mov edi, 0x1E602000                     # fcmp dA, dB
    or edi, ecx
    or edi, r13d
    call a64_emit32
    pop r13; pop r12; pop rbx; ret

# a64_emit_branch_false(rdi=cond_idx, rsi=patch_buf_u32, rdx=patch_cnt_ptr)
# Emits branch(es) to jump when cond is FALSE, appending insn_offs into patch_buf (cap 16).
a64_emit_branch_false:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r13, rsi                            # patch_buf
    mov r14, rdx                            # patch_cnt_ptr
    cmp rdi, -1
    je .Labf_fb
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_UNARY
    je .Labf_unary
    cmp eax, NODE_BINARY
    jne .Labf_fb

    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    # Short-circuit `a && b` -> both false paths jump directly to false target!
    cmp ebx, TOK_AND
    jne .Labf_bin_cmp
    mov rcx, qword ptr [r14]
    cmp rcx, 14
    jae .Labf_fb
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    mov rdx, r14
    call a64_emit_branch_false
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    mov rdx, r14
    call a64_emit_branch_false
    jmp .Labf_ret

.Labf_bin_cmp:
    cmp ebx, TOK_EQ; jb .Labf_fb
    cmp ebx, TOK_GE; ja .Labf_fb
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_NULL; je .Labf_fb
    cmp eax, TY_STR;  je .Labf_fb
    cmp eax, TY_F32;  je .Labf_fb
    cmp eax, TY_F64;  je .Labf_f64

    # `x % pow2 == 0` / `!= 0` -> single `tst x, #(pow2-1)` (bit-exact for two's complement!)
    cmp ebx, TOK_EQ; je .Labf_mod_chk
    cmp ebx, TOK_NEQ; jne .Labf_no_mod
.Labf_mod_chk:
    cmp eax, TY_I64; je 101f
    cmp eax, TY_U64; je 101f
    cmp eax, TY_U8;  jb .Labf_no_mod
    cmp eax, TY_U32; ja .Labf_no_mod
101: mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Labf_no_mod
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PERCENT; jne .Labf_no_mod
    mov ecx, dword ptr [rdi + NODE_OFF_AUX]
    cmp ecx, eax; jne .Labf_no_mod
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    shl rsi, NODE_SHIFT; add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT; jne .Labf_no_mod
    cmp qword ptr [rsi + NODE_OFF_A], 0; jne .Labf_no_mod
    mov r9, qword ptr [rdi + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Labf_no_mod
    mov r10, qword ptr [r9 + NODE_OFF_A]
    test r10, r10; jle .Labf_no_mod
    lea r11, [r10 - 1]
    test r10, r11; jnz .Labf_odd_mod
    # pow2 in r10 (1..2^63); decompose lhs into a base reg or x0
    push r10
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0; jge 102f
    mov rdi, qword ptr [rsp]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call a64_emit_expr
    xor eax, eax
102: pop rdi
    pop r10
    bsf r11, r10                             # k = log2(pow2) (1..63)
    # logical immediate: N=1, immr=0, imms=k-1 -> mask (1<<k)-1
    mov ecx, eax; shl ecx, 5
    lea esi, [r11d - 1]; shl esi, 10
    mov edi, 0xF240001F                      # tst xN, #imm (Rd=31)
    or edi, ecx; or edi, esi
    call a64_emit32
    # EQ: false when Z==0 -> b.ne(1); NEQ: false when Z==1 -> b.eq(0)
    cmp ebx, TOK_EQ
    mov edi, 1
    je 103f
    xor edi, edi
103: call a64_emit_bcond_ph
    jmp .Labf_rec

# Lemire divisibility test for odd constant c >= 3 on u8/u16/u32:
#   x % c == 0  <==>  (u32)(x * c^-1 mod 2^32) <= floor(0xFFFFFFFF / c)
.Labf_odd_mod:
    cmp eax, TY_U8;  jb .Labf_no_mod
    cmp eax, TY_U32; ja .Labf_no_mod
    cmp r10, 3; jl .Labf_no_mod
    cmp r10, 0x7FFFFFFF; jg .Labf_no_mod
    test r10d, 1; jz .Labf_no_mod
    # Compute inv = c^-1 mod 2^32 (4 Newton steps)
    mov eax, r10d
    mov r8d, 4
104: mov edx, r10d
    imul edx, eax
    mov esi, 2
    sub esi, edx
    imul eax, esi
    dec r8d
    jnz 104b
    push rax                                # inverse; r14 holds the branch patch count pointer
    mov eax, 0xFFFFFFFF
    xor edx, edx
    div r10d
    mov r15d, eax                            # lim = floor(0xFFFFFFFF / c)
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call a64_try_ireg
    cmp eax, 0; jge 105f
    mov rdi, qword ptr [rsp]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call a64_emit_expr
    xor eax, eax
105: pop rdi
    pop rsi                                 # inverse
    push rax
    mov edi, 1; call a64_mov_imm64           # w1 = inv
    pop rax
    shl eax, 5
    mov edi, 0x1B017C00; or edi, eax         # mul w0, wN, w1
    call a64_emit32
    mov edi, 1; mov esi, r15d; call a64_mov_imm64 # w1 = lim
    mov edi, 0x6B01001F; call a64_emit32     # cmp w0, w1
    cmp ebx, TOK_EQ
    mov edi, 8                               # b.hi (false when == 0)
    je 106f
    mov edi, 9                               # b.ls (false when != 0)
106: call a64_emit_bcond_ph
    jmp .Labf_rec
.Labf_no_mod:

    # Integer comparison: try fast reg/imm cmp (both <=4095 inline AND >4095 direct x1, ZERO stack push!)
    call a64_ireg_a; mov r15d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Labf_int_reg
    mov rcx, qword ptr [rax + NODE_OFF_A]
    cmp rcx, 4095
    ja .Labf_int_bigimm
    cmp r15d, 0; jge 1f
    push rcx
    call a64_expr_a
    pop rcx
    xor r15d, r15d
1:  mov edi, ecx; shl edi, 10
    shl r15d, 5
    or edi, r15d
    or edi, 0xF100001F                      # cmp xA, #imm12
    call a64_emit32
    jmp .Labf_int_bcond
.Labf_int_bigimm:
    cmp r15d, 0; jge 11f
    push rcx
    call a64_expr_a
    pop rcx
    xor r15d, r15d
11: mov edi, 1; mov rsi, rcx; call a64_mov_imm64 # x1 = big imm (0 stack pushes!)
    shl r15d, 5
    mov edi, 0xEB01001F; or edi, r15d       # cmp xA, x1
    call a64_emit32
    jmp .Labf_int_bcond

.Labf_int_reg:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg; mov ecx, eax
    cmp r15d, 0; jl 2f
    cmp ecx, 0; jge 4f
    call a64_expr_b
    xor ecx, ecx
    jmp 4f
2:  cmp ecx, 0; jl 3f
    push rcx
    call a64_expr_a
    pop rcx
    xor r15d, r15d
    jmp 4f
3:  call a64_args_to_x1_x0
    xor r15d, r15d; mov ecx, 1
4:  shl ecx, 16
    shl r15d, 5
    mov edi, 0xEB00001F                     # cmp xA, xB
    or edi, ecx
    or edi, r15d
    call a64_emit32

.Labf_int_bcond:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rax], 0
    jne 5f
    cmp ebx, TOK_EQ;  mov edi, 0;  je 6f
    cmp ebx, TOK_NEQ; mov edi, 1;  je 6f
    cmp ebx, TOK_LT;  mov edi, 11; je 6f
    cmp ebx, TOK_LE;  mov edi, 13; je 6f
    cmp ebx, TOK_GT;  mov edi, 12; je 6f
    mov edi, 10
    jmp 6f
5:  cmp ebx, TOK_EQ;  mov edi, 0;  je 6f
    cmp ebx, TOK_NEQ; mov edi, 1;  je 6f
    cmp ebx, TOK_LT;  mov edi, 3;  je 6f
    cmp ebx, TOK_LE;  mov edi, 9;  je 6f
    cmp ebx, TOK_GT;  mov edi, 8;  je 6f
    mov edi, 2
6:  xor edi, 1                              # invert cond -> branch when FALSE!
    call a64_emit_bcond_ph
    jmp .Labf_rec

.Labf_f64:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_fcmp_pair
    cmp ebx, TOK_EQ;  mov edi, 0;  je 7f
    cmp ebx, TOK_NEQ; mov edi, 1;  je 7f
    cmp ebx, TOK_LT;  mov edi, 4;  je 7f    # mi -> inv pl (NaN-safe!)
    cmp ebx, TOK_LE;  mov edi, 9;  je 7f    # ls -> inv hi (NaN-safe!)
    cmp ebx, TOK_GT;  mov edi, 12; je 7f    # gt -> inv le (NaN-safe!)
    mov edi, 10                             # ge -> inv lt (NaN-safe!)
7:  xor edi, 1
    call a64_emit_bcond_ph
    jmp .Labf_rec

.Labf_unary:
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_BANG
    jne .Labf_fb
    call a64_expr_a
    call a64_cbnz_x0  # !x is false when x != 0
    jmp .Labf_rec

.Labf_fb:
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    call a64_emit_expr
    call a64_cbz_x0

.Labf_rec:
    mov rcx, qword ptr [r14]
    cmp rcx, 16
    jae .Labf_ret
    mov dword ptr [r13 + rcx * 4], eax
    inc qword ptr [r14]

.Labf_ret:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.La64_fp_pool_leaf:
    .byte 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    .byte 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19
.La64_fp_pool_all:
    .byte 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19
.La64_fp_pool_std:
    .byte 8, 9, 10, 11, 12, 13, 14, 15
.La64_int_pool_leaf:
    .byte 10, 11, 12, 13, 14, 15
    .byte 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
.La64_int_pool_cs:
    .byte 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
SEC_TEXT

# --- Direct store helpers, copy elision, native f64 call ABI, loop unrolling ---

# a64_store_d0_at(edi=dst_var, esi=byte_off, edx=is_ptr_var): stores d0 at dst + byte_off
a64_store_d0_at:
    push rbx
    push r12
    mov ebx, edi
    mov r12d, esi
    test edx, edx
    jnz .Lasd_ptr
    mov rcx, qword ptr [rip + a64_var_off]
    mov edx, r12d
    sub edx, dword ptr [rcx + rbx * 4]
    cmp edx, -256; jl .Lasd_loc_big
    cmp edx, 255;  jg .Lasd_loc_big
    and edx, 0x1FF; shl edx, 12; or edx, 0xFC0003A0 # stur d0, [x29, #signed_off]
    mov edi, edx; call a64_emit32
    pop r12; pop rbx; ret
.Lasd_loc_big:
    mov edi, ebx; mov esi, 9; call a64_lea_var
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32            # str d0, [x9]
    pop r12; pop rbx; ret
.Lasd_ptr:
    cmp ebx, A64_MAX_VARS; jae .Lasd_ptr_ld
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl .Lasd_ptr_ld
    cmp eax, 32; jge .Lasd_ptr_ld
    jmp .Lasd_ptr_have
.Lasd_ptr_ld:
    mov edi, ebx; mov esi, 9; call a64_load_var
    mov eax, 9
.Lasd_ptr_have:
    test r12d, 7; jnz .Lasd_ptr_add
    cmp r12d, 32760; ja .Lasd_ptr_add
    mov edi, r12d; shr edi, 3; shl edi, 10
    shl eax, 5
    or edi, eax; or edi, 0xFD000000                 # str d0, [xBase, #off]
    call a64_emit32
    pop r12; pop rbx; ret
.Lasd_ptr_add:
    mov edi, 9; mov esi, eax; call a64_mov_rr
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xFD000120; call a64_emit32            # str d0, [x9]
    pop r12; pop rbx; ret

# a64_store_xzr_at(edi=dst_var, esi=byte_off, edx=is_ptr_var, ecx=is_byte)
a64_store_xzr_at:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, ecx
    test edx, edx
    jnz .Lasz_ptr
    mov rcx, qword ptr [rip + a64_var_off]
    mov edx, r12d
    sub edx, dword ptr [rcx + rbx * 4]
    cmp edx, -256; jl .Lasz_loc_big
    cmp edx, 255;  jg .Lasz_loc_big
    and edx, 0x1FF; shl edx, 12
    test r13d, r13d
    jnz 1f
    or edx, 0xF80003BF                              # stur xzr, [x29, #signed_off]
    jmp 2f
1:  or edx, 0x380003BF                              # sturb wzr, [x29, #signed_off]
2:  mov edi, edx; call a64_emit32
    pop r13; pop r12; pop rbx; ret
.Lasz_loc_big:
    mov edi, ebx; mov esi, 9; call a64_lea_var
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xF900013F                             # str xzr, [x9]
    test r13d, r13d; jz 3f
    mov edi, 0x3900013F                             # strb wzr, [x9]
3:  call a64_emit32
    pop r13; pop r12; pop rbx; ret
.Lasz_ptr:
    cmp ebx, A64_MAX_VARS; jae .Lasz_ptr_ld
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl .Lasz_ptr_ld
    cmp eax, 32; jge .Lasz_ptr_ld
    jmp .Lasz_ptr_have
.Lasz_ptr_ld:
    mov edi, ebx; mov esi, 9; call a64_load_var
    mov eax, 9
.Lasz_ptr_have:
    test r13d, r13d
    jnz .Lasz_ptr_b
    test r12d, 7; jnz .Lasz_ptr_add
    cmp r12d, 32760; ja .Lasz_ptr_add
    mov edi, r12d; shr edi, 3; shl edi, 10
    shl eax, 5
    or edi, eax; or edi, 0xF900001F                 # str xzr, [xBase, #off]
    call a64_emit32
    pop r13; pop r12; pop rbx; ret
.Lasz_ptr_b:
    cmp r12d, 4095; ja .Lasz_ptr_add
    mov edi, r12d; shl edi, 10
    shl eax, 5
    or edi, eax; or edi, 0x3900001F                 # strb wzr, [xBase, #off]
    call a64_emit32
    pop r13; pop r12; pop rbx; ret
.Lasz_ptr_add:
    mov edi, 9; mov esi, eax; call a64_mov_rr
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xF900013F
    test r13d, r13d; jz 4f
    mov edi, 0x3900013F
4:  call a64_emit32
    pop r13; pop r12; pop rbx; ret

# a64_store_x0_at(edi=dst_var, esi=byte_off, edx=is_ptr_var, ecx=val_ty)
a64_store_x0_at:
    push rbx
    push r12
    push r13
    push r14
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    mov r14d, ecx
    cmp r14d, TY_ENUM_BASE; jae .Lasx_qword
    cmp r14d, TY_I64; je .Lasx_qword
    cmp r14d, TY_U64; je .Lasx_qword
    cmp r14d, TY_PTR; je .Lasx_qword
    cmp r14d, TY_STR; je .Lasx_qword
    cmp r14d, TY_F64; je .Lasx_qword
    # Narrow scalar (bool, i8..u32, f32): compute addr in x3 and call a64_store_x3
    test r13d, r13d
    jnz 1f
    mov edi, ebx; call a64_lea_var_x3
    jmp 2f
1:  mov edi, ebx; call a64_load_var_x3
2:  mov edi, 3; mov esi, r12d; call a64_add_reg_imm
    mov edi, r14d; call a64_store_x3
    pop r14; pop r13; pop r12; pop rbx; ret
.Lasx_qword:
    test r13d, r13d
    jnz .Lasx_ptr
    mov rcx, qword ptr [rip + a64_var_off]
    mov edx, r12d
    sub edx, dword ptr [rcx + rbx * 4]
    cmp edx, -256; jl .Lasx_loc_big
    cmp edx, 255;  jg .Lasx_loc_big
    and edx, 0x1FF; shl edx, 12; or edx, 0xF80003A0 # stur x0, [x29, #signed_off]
    mov edi, edx; call a64_emit32
    pop r14; pop r13; pop r12; pop rbx; ret
.Lasx_loc_big:
    mov edi, ebx; mov esi, 9; call a64_lea_var
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xF9000120; call a64_emit32            # str x0, [x9]
    pop r14; pop r13; pop r12; pop rbx; ret
.Lasx_ptr:
    cmp ebx, A64_MAX_VARS; jae .Lasx_ptr_ld
    mov rcx, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [rcx + rbx * 4]
    cmp eax, 0; jl .Lasx_ptr_ld
    cmp eax, 32; jge .Lasx_ptr_ld
    jmp .Lasx_ptr_have
.Lasx_ptr_ld:
    mov edi, ebx; mov esi, 9; call a64_load_var
    mov eax, 9
.Lasx_ptr_have:
    test r12d, 7; jnz .Lasx_ptr_add
    cmp r12d, 32760; ja .Lasx_ptr_add
    mov edi, r12d; shr edi, 3; shl edi, 10
    shl eax, 5
    or edi, eax; or edi, 0xF9000000                 # str x0, [xBase, #off]
    call a64_emit32
    pop r14; pop r13; pop r12; pop rbx; ret
.Lasx_ptr_add:
    mov edi, 9; mov esi, eax; call a64_mov_rr
    mov edi, 9; mov esi, r12d; call a64_add_reg_imm
    mov edi, 0xF9000120; call a64_emit32            # str x0, [x9]
    pop r14; pop r13; pop r12; pop rbx; ret

# a64_emit_enum_val_into(rdi=NODE_ENUM_VAL ptr, esi=dst_var, edx=field_off, ecx=is_ptr_var)
# Emits tagged enum construction directly into dst + field_off (zero temp slot, zero copy!)
a64_emit_enum_val_into:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
    mov r12, rdi                            # NODE_ENUM_VAL ptr
    mov ebx, esi                            # dst_var
    mov r13d, edx                           # field_off
    mov dword ptr [rsp + 0], ecx            # is_ptr_var

    # Store tag at field_off + 0
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    test eax, eax
    jnz .Laevi_tag_nz
    mov edi, ebx; mov esi, r13d; mov edx, dword ptr [rsp + 0]; xor ecx, ecx
    call a64_store_xzr_at
    jmp .Laevi_payload
.Laevi_tag_nz:
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, ebx; mov esi, r13d; mov edx, dword ptr [rsp + 0]; mov ecx, TY_I64
    call a64_store_x0_at

.Laevi_payload:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov r15d, 1                             # slot 1..4
.Laevi_loop:
    cmp r14, -1
    je .Laevi_done
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_F64
    jne .Laevi_int
    mov rdi, r14; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    lea esi, [r13d + r15d * 8]
    mov edi, ebx; mov edx, dword ptr [rsp + 0]
    call a64_store_d0_at
    jmp .Laevi_next
.Laevi_int:
    mov rdi, r14; call a64_emit_expr
    lea esi, [r13d + r15d * 8]
    mov edi, ebx; mov edx, dword ptr [rsp + 0]; mov ecx, TY_I64
    call a64_store_x0_at
.Laevi_next:
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laevi_loop
.Laevi_done:
    add rsp, 16
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_emit_struct_lit_into(rdi=NODE_STRUCT_LIT ptr, esi=dst_var, edx=is_ptr_var)
# Constructs struct fields directly into local dst_var (is_ptr_var=0) or *dst_var (is_ptr_var=1).
a64_emit_struct_lit_into:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
    mov r12, rdi                            # NODE_STRUCT_LIT ptr
    mov r13d, esi                           # dst_var
    mov dword ptr [rsp + 0], edx            # is_ptr_var

    mov r14, qword ptr [r12 + NODE_OFF_A]   # NODE_FIELD_INIT list
.Lasli_loop:
    cmp r14, -1
    je .Lasli_done
    mov r15, r14; shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r15 + NODE_OFF_TYPE]
    cmp ebx, TY_F64
    jne .Lasli_nonf64
    # Fast path: literal +0.0 -> single str xzr / stur xzr!
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call a64_is_f64_zero
    test eax, eax
    jz .Lasli_f64_eval
    mov edi, r13d; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edx, dword ptr [rsp + 0]; xor ecx, ecx
    call a64_store_xzr_at
    jmp .Lasli_next
.Lasli_f64_eval:
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into
    mov edi, r13d; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edx, dword ptr [rsp + 0]
    call a64_store_d0_at
    jmp .Lasli_next

.Lasli_nonf64:
    # Fast path: bool false -> single strb wzr / sturb wzr!
    cmp ebx, TY_BOOL
    jne .Lasli_chk_agg
    mov rax, qword ptr [r15 + NODE_OFF_A]
    cmp rax, -1; je .Lasli_chk_agg
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL
    jne .Lasli_chk_agg
    cmp qword ptr [rax + NODE_OFF_A], 0
    jne .Lasli_chk_agg
    mov edi, r13d; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edx, dword ptr [rsp + 0]; mov ecx, 1
    call a64_store_xzr_at
    jmp .Lasli_next

.Lasli_chk_agg:
    mov edi, ebx; call ty_agg_size
    test eax, eax
    jnz .Lasli_agg
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call a64_emit_expr
    mov edi, r13d; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edx, dword ptr [rsp + 0]; mov ecx, ebx
    call a64_store_x0_at
    jmp .Lasli_next

.Lasli_agg:
    # Check if aggregate field initializer is NODE_ENUM_VAL -> direct emit (zero temp copy!)
    mov rax, qword ptr [r15 + NODE_OFF_A]
    cmp rax, -1; je .Lasli_agg_std
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ENUM_VAL
    jne .Lasli_agg_std
    mov rdi, rax
    mov esi, r13d
    mov edx, dword ptr [r15 + NODE_OFF_EXTRA]
    mov ecx, dword ptr [rsp + 0]
    call a64_emit_enum_val_into
    jmp .Lasli_next
.Lasli_agg_std:
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call a64_emit_expr                      # x0 = src agg ptr
    call a64_mov_x1_x0    # mov x1, x0
    cmp dword ptr [rsp + 0], 0
    jne 1f
    mov edi, r13d; call a64_lea_var_x2
    jmp 2f
1:  mov edi, r13d; call a64_load_var_x2
2:  mov edi, 2; mov esi, dword ptr [r15 + NODE_OFF_EXTRA]; call a64_add_reg_imm
    mov edi, ebx; call ty_exact_size
    mov edi, eax; call a64_emit_agg_copy_bytes
.Lasli_next:
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lasli_loop
.Lasli_done:
    add rsp, 16
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Native AAPCS64 User Function Call Emitter (d0..d6 for f64, zero-push direct args) ---

# a64_arg_is_trivial(rdi=arg_node_idx, esi=param_ty) -> eax (1 if loadable directly without clobbering x0..x7/d0..d7)
a64_arg_is_trivial:
    cmp rdi, -1; je .Lait_no
    # Allow trivial slice args (NODE_IDENT of fixed array, slice, or Vec)
    movzx eax, sil
    cmp eax, TY_SLICE_BASE; jb 1f
    cmp eax, TY_ARRAY_BASE; jae 1f
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lait_yes
    jmp .Lait_no
1:  mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp esi, TY_F64
    je .Lait_f64
    cmp ecx, NODE_IDENT; je .Lait_yes
    cmp ecx, NODE_INT;   je .Lait_yes
    cmp ecx, NODE_BOOL;  je .Lait_yes
    cmp ecx, NODE_STR;   je .Lait_yes
    cmp ecx, NODE_FIELD; jne .Lait_no
    # Field arg: trivial if root is NODE_IDENT and field is aggregate (ptr) or 64-bit scalar
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    push rax; push rdx
    mov edi, edx; call ty_agg_size
    pop rdx; pop r8
    test eax, eax; jnz .Lait_fchain
    cmp edx, TY_I64; je .Lait_fchain
    cmp edx, TY_U64; je .Lait_fchain
    cmp edx, TY_PTR; je .Lait_fchain
    cmp edx, TY_STR; je .Lait_fchain
    jmp .Lait_no
.Lait_f64:
    cmp ecx, NODE_IDENT; je .Lait_yes
    cmp ecx, NODE_FLOAT; je .Lait_yes
    cmp ecx, NODE_FIELD; je .Lait_f64_f
    # Also allow pure FP arithmetic trees that never touch x0..x7 (using budget passed in edx!)
    mov esi, edx
    jmp a64_fexpr_pure_nox
.Lait_f64_f:
    mov r8, rax
.Lait_fchain:
    mov rax, r8
2:  mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Lait_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lait_yes
    cmp ecx, NODE_FIELD; jne .Lait_no
    mov rax, rdx
    jmp 2b
.Lait_yes:
    mov eax, 1
    ret
.Lait_no:
    xor eax, eax
    ret

# a64_emit_trivial_arg(rdi=arg_node_idx, esi=param_ty, edx=dst_reg): loads trivial arg directly into x<dst> or d<dst>
# Uses ONLY x9 as scratch; NEVER touches x0..x7 or d0..d7 except target reg!
a64_emit_trivial_arg:
    push rbx
    push r12
    push r13
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, esi                            # param_ty
    mov r13d, edx                           # dst_reg (xReg or dReg)
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp ebx, TY_F64
    je .Laeta_f64

    # Non-f64 target in x<r13d>
    cmp eax, NODE_INT;  je .Laeta_int
    cmp eax, NODE_BOOL; je .Laeta_int
    cmp eax, NODE_STR;  je .Laeta_str
    cmp eax, NODE_IDENT; je .Laeta_ident
    # NODE_FIELD (agg ptr or 64-bit scalar)
    mov rdi, r12
    call a64_field_root                     # eax = base_reg or -1, edx = off
    push rax; push rdx
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]; call ty_agg_size
    mov ecx, eax
    pop rdx; pop rax
    test ecx, ecx
    jnz .Laeta_field_addr
    # 64-bit scalar field load into x<r13d>
    cmp eax, -1; je .Laeta_fx29_ld
    test edx, 7; jnz .Laeta_freg_add_ld
    cmp edx, 32760; ja .Laeta_freg_add_ld
    shr edx, 3; shl edx, 10; shl eax, 5
    or eax, edx; or eax, 0xF9400000; or eax, r13d # ldr x<dst>, [xBase, #off]
    mov edi, eax; call a64_emit32
    jmp .Laeta_ret
.Laeta_freg_add_ld:
    push rdx; mov esi, eax; mov edi, 9; call a64_mov_rr
    pop rsi; mov edi, 9; call a64_add_reg_imm
    mov edi, 0xF9400120; or edi, r13d; call a64_emit32
    jmp .Laeta_ret
.Laeta_fx29_ld:
    cmp edx, -256; jl .Laeta_fx29_big_ld
    cmp edx, 255;  jg .Laeta_fx29_big_ld
    and edx, 0x1FF; shl edx, 12; or edx, 0xF84003A0; or edx, r13d # ldur x<dst>, [x29, #off]
    mov edi, edx; call a64_emit32
    jmp .Laeta_ret
.Laeta_fx29_big_ld:
    neg edx
    cmp edx, 4095; ja 11f
    mov edi, edx; shl edi, 10; or edi, 0xD10003A9; call a64_emit32 # sub x9, x29, #imm12
    jmp 12f
11: mov edi, 9; mov esi, edx; call a64_mov_imm64
    mov edi, 0xCB0903A9; call a64_emit32
12: mov edi, 0xF9400120; or edi, r13d; call a64_emit32
    jmp .Laeta_ret
.Laeta_field_addr:
    # Nested aggregate field pointer -> x<r13d>
    cmp eax, -1; je .Laeta_fa_x29
    test edx, edx; jnz 1f
    mov edi, r13d; mov esi, eax; call a64_mov_rr
    jmp .Laeta_ret
1:  cmp edx, 4095; ja 2f
    shl edx, 10; shl eax, 5; or eax, edx; or eax, 0x91000000; or eax, r13d # add x<dst>, xBase, #off
    mov edi, eax; call a64_emit32
    jmp .Laeta_ret
2:  push rdx; mov edi, r13d; mov esi, eax; call a64_mov_rr
    pop rsi; mov edi, r13d; call a64_add_reg_imm
    jmp .Laeta_ret
.Laeta_fa_x29:
    # x<dst> = x29 + edx (edx <= 0)
    neg edx
    cmp edx, 4095; ja 3f
    shl edx, 10; or edx, 0xD10003A0; or edx, r13d # sub x<dst>, x29, #(-off)
    mov edi, edx; call a64_emit32
    jmp .Laeta_ret
3:  mov edi, r13d; mov esi, edx; call a64_mov_imm64
    mov edi, r13d; shl edi, 16; or edi, 0xCB0003A0; or edi, r13d # sub x<dst>, x29, x<dst>
    call a64_emit32
    jmp .Laeta_ret

.Laeta_int:
    mov edi, r13d; mov rsi, qword ptr [r12 + NODE_OFF_A]; call a64_mov_imm64
    jmp .Laeta_ret
.Laeta_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, r13d; mov esi, eax; call a64_emit_adr_rodata
    jmp .Laeta_ret
.Laeta_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a64_var_type
    mov edi, eax; call ty_agg_size
    test eax, eax; jz 4f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r13d; call a64_lea_var
    jmp .Laeta_ret
4:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r13d; call a64_load_var
    jmp .Laeta_ret

.Laeta_f64:
    cmp eax, NODE_FLOAT; je 5f
    cmp eax, NODE_IDENT; je 6f
    # NODE_FIELD or pure FP tree -> evaluate directly into d<r13d> with tmp_base=r13d (touches ONLY x9 and d<r13d>..d6!)
    mov rdi, r12; sub rdi, qword ptr [rip + g_nodes]; shr rdi, NODE_SHIFT
    mov esi, r13d; mov edx, r13d; call a64_emit_fexpr_into
    jmp .Laeta_ret
5:  mov edi, r13d; mov rsi, qword ptr [r12 + NODE_OFF_A]; call a64_emit_fmov_imm
    jmp .Laeta_ret
6:  mov edi, dword ptr [r12 + NODE_OFF_SYM]; mov esi, r13d; call a64_load_fvar
.Laeta_ret:
    pop r13; pop r12; pop rbx; ret

# a64_load_sret_x0(rdi=NODE_CALL ptr, esi=sret_dst_var_or_neg1, edx=sret_is_ptr_var)
a64_load_sret_x0:
    cmp esi, 0
    jge 1f
    mov edi, dword ptr [rdi + NODE_OFF_D]; xor esi, esi; jmp a64_lea_var
1:  test edx, edx
    jnz 2f
    mov edi, esi; xor esi, esi; jmp a64_lea_var
2:  mov edi, esi; xor esi, esi; jmp a64_load_var

# Stack-spilled incoming parameter loaders for ARM64 (>7 int/slice or >7 f64 params)
# a64_load_spill_x8(edi=sidx): ldr x8, [x29, #(16 + sidx*8)]
a64_load_spill_x8:
    shl edi, 3
    add edi, 16
    cmp edi, 32760
    ja 1f
    shr edi, 3
    shl edi, 10
    or edi, 0xF94003A8                      # ldr x8, [x29, #off]
    jmp a64_emit32
1:  mov esi, edi
    mov edi, 8
    call a64_mov_imm64
    mov edi, 0x8B0803A8; call a64_emit32    # add x8, x29, x8
    mov edi, 0xF9400108; jmp a64_emit32     # ldr x8, [x8]

# a64_load_spill_d7(edi=sidx): ldr d7, [x29, #(16 + sidx*8)]
a64_load_spill_d7:
    shl edi, 3
    add edi, 16
    cmp edi, 32760
    ja 1f
    shr edi, 3
    shl edi, 10
    or edi, 0xFD4003A7                      # ldr d7, [x29, #off]
    jmp a64_emit32
1:  mov esi, edi
    mov edi, 8
    call a64_mov_imm64
    mov edi, 0x8B0803A8; call a64_emit32    # add x8, x29, x8
    mov edi, 0xFD400107; jmp a64_emit32     # ldr d7, [x8]

# a64_sp_store_x0(edi=slot_idx): str x0, [sp, #(slot_idx*8)] (clobbers x9 if off > 32760)
a64_sp_store_x0:
    shl edi, 3
    cmp edi, 32760
    ja 1f
    shr edi, 3
    shl edi, 10
    or edi, 0xF90003E0                      # str x0, [sp, #off]
    jmp a64_emit32
1:  mov esi, edi
    mov edi, 9
    call a64_mov_imm64
    mov edi, 0x8B2963E9; call a64_emit32    # add x9, sp, x9
    mov edi, 0xF9000120; jmp a64_emit32     # str x0, [x9]

# a64_sp_store_d0(edi=slot_idx): str d0, [sp, #(slot_idx*8)] (clobbers x9 if off > 32760)
a64_sp_store_d0:
    shl edi, 3
    cmp edi, 32760
    ja 1f
    shr edi, 3
    shl edi, 10
    or edi, 0xFD0003E0                      # str d0, [sp, #off]
    jmp a64_emit32
1:  mov esi, edi
    mov edi, 9
    call a64_mov_imm64
    mov edi, 0x8B2963E9; call a64_emit32    # add x9, sp, x9
    mov edi, 0xFD000120; jmp a64_emit32     # str d0, [x9]

# a64_sp_load_x(edi=reg, esi=slot_idx): ldr x<reg>, [sp, #(slot_idx*8)] (clobbers x9 if off > 32760)
a64_sp_load_x:
    and edi, 31
    shl esi, 3
    cmp esi, 32760
    ja 1f
    shr esi, 3
    shl esi, 10
    or edi, esi
    or edi, 0xF94003E0                      # ldr x<reg>, [sp, #off]
    jmp a64_emit32
1:  push rdi
    mov edi, 9
    call a64_mov_imm64
    mov edi, 0x8B2963E9; call a64_emit32    # add x9, sp, x9
    pop rdi
    or edi, 0xF9400120                      # ldr x<reg>, [x9]
    jmp a64_emit32

# a64_sp_load_d(edi=reg, esi=slot_idx): ldr d<reg>, [sp, #(slot_idx*8)] (clobbers x9 if off > 32760)
a64_sp_load_d:
    and edi, 31
    shl esi, 3
    cmp esi, 32760
    ja 1f
    shr esi, 3
    shl esi, 10
    or edi, esi
    or edi, 0xFD4003E0                      # ldr d<reg>, [sp, #off]
    jmp a64_emit32
1:  push rdi
    mov edi, 9
    call a64_mov_imm64
    mov edi, 0x8B2963E9; call a64_emit32    # add x9, sp, x9
    pop rdi
    or edi, 0xFD400120                      # ldr d<reg>, [x9]
    jmp a64_emit32

# a64_emit_user_call(rdi=NODE_CALL ptr, esi=sret_dst_var_or_neg1, edx=sret_is_ptr_var)
# Emits user function call using native AAPCS64 ABI (d0..d6 for f64, x0..x6 for int/ptr/sret, plus unlimited stack spill).
# Leaves f64 result in d0, non-f64 result in x0.
a64_emit_user_call:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 96
    # [rsp+0]=sret_dst_var, [rsp+4]=sret_is_ptr, [rsp+8]=fn_ptr, [rsp+16]=is_sret
    # [rsp+24]=arg_count, [rsp+32..47]=u8 push_is_fp[16], [rsp+48..63]=u8 push_reg[16]
    # [rsp+64]=x_total, [rsp+72]=f_total, [rsp+80]=frame_bytes, [rsp+88]=n_spill
    mov r12, rdi
    mov dword ptr [rsp + 0], esi
    mov dword ptr [rsp + 4], edx
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov qword ptr [rsp + 8], rax

    xor ecx, ecx
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    setnz cl
    mov qword ptr [rsp + 16], rcx

    # If sret returns Vec/SB/Map into a temp slot (sret_dst_var < 0), free previous temp first
    test ecx, ecx; jz .Laeuc_chk_fast
    cmp dword ptr [rsp + 0], 0; jge .Laeuc_chk_fast
    mov edx, dword ptr [rax + FN_OFF_RET_TYPE]
    movzx edx, dl
    cmp edx, TY_SB; jb .Laeuc_chk_fast
    cmp edx, TY_SLICE_BASE; jae .Laeuc_chk_fast
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    mov edi, HELPER_VEC_FREE; call a64_helper_direct

.Laeuc_chk_fast:
    mov rax, qword ptr [rsp + 8]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # param cursor
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg cursor

    # Count args, total int/fp ABI slots, & check if all args are trivial leaves
    xor r15d, r15d                          # arg count
    mov r8d, 1                              # all_trivial = 1
    xor r11d, r11d                          # f_total
    mov rax, qword ptr [rsp + 16]
    mov qword ptr [rsp + 64], rax           # x_total = is_sret
    mov r9, r13                             # arg scan
    mov r10, r14                            # param scan
.Laeuc_scan:
    cmp r9, -1; je .Laeuc_scan_done
    inc r15d
    xor esi, esi
    cmp r10, -1; je 1f
    mov rax, r10; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r10, dword ptr [rax + NODE_OFF_NEXT]
1:  mov edx, 7
    sub edx, r11d
    cmp esi, TY_F64; jne 10f
    inc r11d
    jmp 11f
10: inc qword ptr [rsp + 64]
    movzx eax, sil
    cmp eax, TY_SLICE_BASE; jb 11f
    cmp eax, TY_ARRAY_BASE; jae 11f
    inc qword ptr [rsp + 64]
11: test r8d, r8d; jz 2f
    cmp r11d, 7; ja 12f
    cmp qword ptr [rsp + 64], 7; jbe 13f
12: xor r8d, r8d
    jmp 2f
13: push r8; push r9; push r10; push r11
    mov rdi, r9
    call a64_arg_is_trivial
    pop r11; pop r10; pop r9; pop r8
    and r8d, eax
2:  mov rax, r9; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_scan
.Laeuc_scan_done:
    mov qword ptr [rsp + 24], r15
    mov qword ptr [rsp + 72], r11
    cmp qword ptr [rsp + 64], 7
    ja .Laeuc_many_args
    cmp r11d, 7
    ja .Laeuc_many_args

    # Fast Path A: ALL args are trivial (0..6 args) -> direct register load, ZERO stack push/pop!
    test r8d, r8d
    jnz .Laeuc_fast_triv

    # Fast Path B: arg 0 is arbitrary (non-slice), and ALL remaining args (if any) are trivial!
    # Eliminates stack push/pop on 1-arg calls AND on `traceRay(makeCameraRay(u, v), sc)`!
    cmp r15d, 1
    jb .Laeuc_general
    # Check if arg 1..N-1 are all trivial (skip if arg 0 is slice)
    xor esi, esi
    mov r10, r14
    cmp r10, -1; je 3f
    mov rax, r10; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r10, dword ptr [rax + NODE_OFF_NEXT]
3:  movzx eax, sil
    cmp eax, TY_SLICE_BASE; jb 4f
    cmp eax, TY_ARRAY_BASE; jb .Laeuc_general
4:  push rsi                                # save param0_ty
    # Verify remaining args (arg1..N-1) are trivial
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
    xor r11d, r11d
    cmp esi, TY_F64; jne 40f
    mov r11d, 1                             # fidx starts at 1 if arg0 was f64
40: mov r8d, 1
41: cmp r9, -1; je 42f
    xor esi, esi
    cmp r10, -1; je 43f
    mov rax, r10; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r10, dword ptr [rax + NODE_OFF_NEXT]
43: mov edx, 7; sub edx, r11d
    cmp esi, TY_F64; jne 44f
    inc r11d
44: push r8; push r9; push r10; push r11
    mov rdi, r9; call a64_arg_is_trivial
    pop r11; pop r10; pop r9; pop r8
    and r8d, eax
    test r8d, r8d; jz 42f
    mov rax, r9; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
    jmp 41b
42: pop rsi                                 # param0_ty
    test r8d, r8d; jz .Laeuc_general
    # Evaluate arg 0 first into d0 or x0 (or x1 if sret), then load remaining trivial args directly!
    mov r15d, dword ptr [rsp + 16]          # xidx = 1 if sret else 0
    xor r8d, r8d                            # fidx = 0
    cmp esi, TY_F64
    jne .Laeuc_b2_int
    push r15
    mov rdi, r13; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into # d0 = arg0
    pop r15
    mov r8d, 1
    jmp .Laeuc_b2_rest
.Laeuc_b2_int:
    push r15
    mov rdi, r13; call a64_emit_expr        # x0 = arg0
    pop r15
    test r15d, r15d; jz 45f
    push r15
    call a64_mov_x1_x0    # mov x1, x0 (make room for sret in x0)
    pop r15
45: inc r15d
    xor r8d, r8d
.Laeuc_b2_rest:
    # Advance r13, r14 past arg0 and reuse .Laeuc_triv_loop + .Laeuc_triv_sret!
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    cmp r14, -1; je .Laeuc_triv_loop
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_triv_loop

.Laeuc_fast_triv:
    mov r15d, dword ptr [rsp + 16]          # xidx = 1 if sret else 0
    xor r8d, r8d                            # fidx = 0
.Laeuc_triv_loop:
    cmp r13, -1; je .Laeuc_triv_sret
    xor esi, esi
    cmp r14, -1; je 1f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
1:  movzx eax, sil
    cmp eax, TY_SLICE_BASE; jb 10f
    cmp eax, TY_ARRAY_BASE; jae 10f
    # Trivial slice arg -> load ptr into x<r15d> and len into x<r15d+1> directly (ZERO stack ops!)
    push r8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call a64_var_type; pop rdi
    push rax
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb 101f
    cmp edx, TY_ARRAY_BASE; jb 102f
    # Fixed array -> lea ptr, mov imm len
    mov esi, r15d; call a64_lea_var
    pop rax; lea edi, [r15d + 1]; mov esi, eax; shr esi, 16; call a64_mov_imm64
    jmp 103f
101: # Vec -> ldp ptr, len from &vec!
    pop rax; mov esi, 9; call a64_emit_vec_ptr
    mov edi, r15d; mov esi, 9; mov edx, 0; call a64_emit_ldr_x9_off0
    lea edi, [r15d + 1]; call a64_emit_ldr_x9_off8
    jmp 103f
102: # Forwarded slice -> load ptr var, load len var
    push rdi; mov esi, r15d; call a64_load_var
    pop rdi; pop rax; inc edi; lea esi, [r15d + 1]; call a64_load_var
103: pop r8
    add r15d, 2
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_triv_loop
10: cmp esi, TY_F64
    je 2f
    mov edx, r15d; inc r15d
    jmp 3f
2:  mov edx, r8d; inc r8d
3:  push r8
    mov rdi, r13
    call a64_emit_trivial_arg
    pop r8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_triv_loop
.Laeuc_triv_sret:
    cmp qword ptr [rsp + 16], 0; je .Laeuc_do_bl
    mov rdi, r12; mov esi, dword ptr [rsp + 0]; mov edx, dword ptr [rsp + 4]
    call a64_load_sret_x0
    jmp .Laeuc_do_bl

.Laeuc_general:
    # General multi-arg path with native d0..d6 pushes/pops (ZERO int<->fp fmov!)
    xor r15d, r15d                          # push_cnt
    mov r8d, dword ptr [rsp + 16]           # xidx = 1 if sret else 0
    xor r9d, r9d                            # fidx = 0
.Laeuc_gloop:
    cmp r13, -1; je .Laeuc_gpop
    xor ecx, ecx
    cmp r14, -1; je 1f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
1:  movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Laeuc_gscalar
    cmp edx, TY_ARRAY_BASE; jae .Laeuc_gscalar
    # Slice arg: push ptr then len (both int slots)
    push r8; push r9
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call a64_var_type; pop rdi
    push rax
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Laeuc_gslice_vec
    cmp edx, TY_ARRAY_BASE; jb .Laeuc_gslice_fwd
    xor esi, esi; call a64_lea_var; call a64_push_x0
    pop rax; xor edi, edi; mov esi, eax; shr esi, 16; call a64_mov_imm64; call a64_push_x0
    jmp .Laeuc_gslice_rec
.Laeuc_gslice_vec:
    pop rax; mov esi, 9; call a64_emit_vec_ptr
    mov edi, 0xF9400120; call a64_emit32; call a64_push_x0
    mov edi, 0xF9400520; call a64_emit32; call a64_push_x0
    jmp .Laeuc_gslice_rec
.Laeuc_gslice_fwd:
    push rdi; xor esi, esi; call a64_load_var; call a64_push_x0
    pop rdi; pop rax; inc edi; xor esi, esi; call a64_load_var; call a64_push_x0
.Laeuc_gslice_rec:
    pop r9; pop r8
    mov byte ptr [rsp + 32 + r15], 0; mov byte ptr [rsp + 48 + r15], r8b; inc r8d; inc r15d
    mov byte ptr [rsp + 32 + r15], 0; mov byte ptr [rsp + 48 + r15], r8b; inc r8d; inc r15d
    jmp .Laeuc_gnext

.Laeuc_gscalar:
    cmp ecx, TY_F64
    je .Laeuc_gf64
    push r8; push r9
    call a64_expr_r13_push
    pop r9; pop r8
    mov byte ptr [rsp + 32 + r15], 0; mov byte ptr [rsp + 48 + r15], r8b; inc r8d; inc r15d
    jmp .Laeuc_gnext
.Laeuc_gf64:
    push r8; push r9
    mov rdi, r13; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    mov edi, 0xFC1F0FE0; call a64_emit32    # str d0, [sp, #-16]!
    pop r9; pop r8
    mov byte ptr [rsp + 32 + r15], 1; mov byte ptr [rsp + 48 + r15], r9b; inc r9d; inc r15d

.Laeuc_gnext:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_gloop

.Laeuc_gpop:
    mov ecx, r15d
.Laeuc_gpop_loop:
    test ecx, ecx; jz .Laeuc_gsret
    dec ecx
    push rcx
    movzx edi, byte ptr [rsp + 56 + rcx]    # reg num (note +8 for pushed rcx)
    cmp byte ptr [rsp + 40 + rcx], 0
    jne 1f
    call a64_pop                            # ldr x<reg>, [sp], #16
    jmp 2f
1:  or edi, 0xFC4107E0; call a64_emit32     # ldr d<reg>, [sp], #16
2:  pop rcx
    jmp .Laeuc_gpop_loop

.Laeuc_gsret:
    cmp qword ptr [rsp + 16], 0; je .Laeuc_do_bl
    mov rdi, r12; mov esi, dword ptr [rsp + 0]; mov edx, dword ptr [rsp + 4]
    call a64_load_sret_x0

.Laeuc_do_bl:
    # Try general register-space inlining right here (args are already in x0..x6 / d0..d6!)
    mov edi, ebx
    call a64_try_inline_body
    test eax, eax
    jnz .Laeuc_done
    mov edi, ebx
    call a64_emit_guarded_call
    test eax, eax
    jnz .Laeuc_done

    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_CALL_FN
    mov edx, ebx
    call patch_add_plain
    jmp .Laeuc_done

.Laeuc_many_args:
    # Unlimited arguments path (>7 int/slice words or >7 f64 args):
    # Layout on caller sp:
    #   [sp + 0 .. (n_spill-1)*8]                    = stack-spilled args (callee reads [x29, #16 + sidx*8])
    #   [sp + (n_spill + 0..reg_x-1)*8]              = staged int reg args x(is_sret..reg_x-1)
    #   [sp + (n_spill + reg_x + 0..reg_f-1)*8]      = staged f64 reg args d(0..reg_f-1)
    mov rax, qword ptr [rsp + 64]           # x_total
    mov rcx, rax
    cmp rcx, 7; jbe 1f; mov ecx, 7
1:  mov qword ptr [rsp + 32], rcx           # reg_x = min(7, x_total)
    sub rax, rcx                            # x_spill = max(0, x_total - 7)
    mov rdx, qword ptr [rsp + 72]           # f_total
    mov r8, rdx
    cmp r8, 7; jbe 2f; mov r8d, 7
2:  mov qword ptr [rsp + 40], r8            # reg_f = min(7, f_total)
    sub rdx, r8                             # f_spill = max(0, f_total - 7)
    add rax, rdx
    mov qword ptr [rsp + 88], rax           # n_spill
    add rax, rcx
    add rax, r8                             # total_slots = n_spill + reg_x + reg_f
    shl rax, 3
    add rax, 15
    and rax, -16                            # frame_bytes (16B aligned)
    mov qword ptr [rsp + 80], rax
    # Reserve call frame on sp
    cmp rax, 4095; ja 3f
    mov edi, eax; shl edi, 10; or edi, 0xD10003FF; call a64_emit32 # sub sp, sp, #frame_bytes
    jmp 4f
3:  mov edi, 9; mov rsi, rax; call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
4:  mov qword ptr [rsp + 48], 0             # sidx = 0
    mov r8d, dword ptr [rsp + 16]           # xidx = is_sret
    xor r9d, r9d                            # fidx = 0
.Laeuc_mloop:
    cmp r13, -1; je .Laeuc_mload
    xor ecx, ecx
    cmp r14, -1; je 1f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
1:  movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Laeuc_mscalar
    cmp edx, TY_ARRAY_BASE; jae .Laeuc_mscalar
    # Slice arg: emit ptr -> store slot, then len -> store slot
    push r8; push r9
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    push rdi; call a64_var_type; pop rdi
    push rax
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Laeuc_mslice_vec
    cmp edx, TY_ARRAY_BASE; jb .Laeuc_mslice_fwd
    # Fixed array
    xor esi, esi; call a64_lea_var          # x0 = &arr
    mov r8, qword ptr [rsp + 16]            # xidx (stack: +0=type, +8=r9, +16=r8)
    cmp r8d, 7; jae 51f
    mov edi, dword ptr [rsp + 88 + 24]; add edi, r8d; jmp 52f
51: mov edi, dword ptr [rsp + 48 + 24]; inc qword ptr [rsp + 48 + 24]
52: call a64_sp_store_x0
    inc qword ptr [rsp + 16]                # xidx++
    pop rax; xor edi, edi; mov esi, eax; shr esi, 16; call a64_mov_imm64 # x0 = len
    jmp .Laeuc_mslice_len
.Laeuc_mslice_vec:
    pop rax; mov esi, 9; call a64_emit_vec_ptr
    mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9] (ptr)
    mov r8, qword ptr [rsp + 8]             # xidx (stack: +0=r9, +8=r8)
    cmp r8d, 7; jae 53f
    mov edi, dword ptr [rsp + 88 + 16]; add edi, r8d; jmp 54f
53: mov edi, dword ptr [rsp + 48 + 16]; inc qword ptr [rsp + 48 + 16]
54: call a64_sp_store_x0
    inc qword ptr [rsp + 8]
    # Reload vec ptr into x9 in case a64_sp_store_x0 clobbered x9
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, 9; call a64_emit_vec_ptr
    mov edi, 0xF9400520; call a64_emit32    # ldr x0, [x9, #8] (len)
    jmp .Laeuc_mslice_len
.Laeuc_mslice_fwd:
    push rdi; xor esi, esi; call a64_load_var
    mov r8, qword ptr [rsp + 24]            # xidx (+0=rdi, +8=type, +16=r9, +24=r8)
    cmp r8d, 7; jae 55f
    mov edi, dword ptr [rsp + 88 + 32]; add edi, r8d; jmp 56f
55: mov edi, dword ptr [rsp + 48 + 32]; inc qword ptr [rsp + 48 + 32]
56: call a64_sp_store_x0
    inc qword ptr [rsp + 24]
    pop rdi; pop rax; inc edi; xor esi, esi; call a64_load_var
.Laeuc_mslice_len:
    pop r9; pop r8
    cmp r8d, 7; jae 57f
    mov edi, dword ptr [rsp + 88]; add edi, r8d; jmp 58f
57: mov edi, dword ptr [rsp + 48]; inc qword ptr [rsp + 48]
58: push r8; push r9; call a64_sp_store_x0; pop r9; pop r8
    inc r8d
    jmp .Laeuc_mnext
.Laeuc_mscalar:
    cmp ecx, TY_F64
    je .Laeuc_mf64
    push r8; push r9
    mov rdi, r13; call a64_emit_expr        # x0 = arg
    pop r9; pop r8
    cmp r8d, 7; jae 61f
    mov edi, dword ptr [rsp + 88]; add edi, r8d; jmp 62f
61: mov edi, dword ptr [rsp + 48]; inc qword ptr [rsp + 48]
62: push r8; push r9; call a64_sp_store_x0; pop r9; pop r8
    inc r8d
    jmp .Laeuc_mnext
.Laeuc_mf64:
    push r8; push r9
    mov rdi, r13; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into # d0 = arg
    pop r9; pop r8
    cmp r9d, 7; jae 63f
    mov edi, dword ptr [rsp + 88]
    add edi, dword ptr [rsp + 32]           # n_spill + reg_x
    add edi, r9d
    jmp 64f
63: mov edi, dword ptr [rsp + 48]; inc qword ptr [rsp + 48]
64: push r8; push r9; call a64_sp_store_d0; pop r9; pop r8
    inc r9d
.Laeuc_mnext:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laeuc_mloop

.Laeuc_mload:
    # Load int reg args x(is_sret .. reg_x-1)
    mov r8d, dword ptr [rsp + 16]           # k = is_sret
.Laeuc_mld_x:
    cmp r8, qword ptr [rsp + 32]; jae .Laeuc_mld_f_init
    mov edi, r8d
    mov esi, dword ptr [rsp + 88]; add esi, r8d
    push r8; call a64_sp_load_x; pop r8
    inc r8d
    jmp .Laeuc_mld_x
.Laeuc_mld_f_init:
    xor r8d, r8d                            # j = 0
.Laeuc_mld_f:
    cmp r8, qword ptr [rsp + 40]; jae .Laeuc_msret
    mov edi, r8d
    mov esi, dword ptr [rsp + 88]
    add esi, dword ptr [rsp + 32]
    add esi, r8d
    push r8; call a64_sp_load_d; pop r8
    inc r8d
    jmp .Laeuc_mld_f
.Laeuc_msret:
    cmp qword ptr [rsp + 16], 0; je .Laeuc_mbl
    mov rdi, r12; mov esi, dword ptr [rsp + 0]; mov edx, dword ptr [rsp + 4]
    call a64_load_sret_x0
.Laeuc_mbl:
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_CALL_FN
    mov edx, ebx
    call patch_add_plain
    # Release call frame on sp (preserves x0/d0 return value)
    mov rax, qword ptr [rsp + 80]
    cmp rax, 4095; ja 7f
    mov edi, eax; shl edi, 10; or edi, 0x910003FF; call a64_emit32 # add sp, sp, #frame_bytes
    jmp .Laeuc_done
7:  mov edi, 9; mov rsi, rax; call a64_mov_imm64
    mov edi, 0x8B2963FF; call a64_emit32    # add sp, sp, x9
    jmp .Laeuc_done

.Laeuc_done:
    add rsp, 96
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- Small Constant-Bound Range Loop Unroll Checker ---
# a64_unroll_scan(rdi=node_idx, esi=i_var, rdx=cnt_ptr) -> eax (1=ok, 0=reject)
a64_unroll_scan:
    cmp rdi, -1; je .Laus_ok
    mov eax, dword ptr [rdx]
    inc eax
    cmp eax, 16; ja .Laus_no
    mov dword ptr [rdx], eax
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_BREAK;    je .Laus_no
    cmp ecx, NODE_CONTINUE; je .Laus_no
    cmp ecx, NODE_IDENT;    je .Laus_ident
    cmp ecx, NODE_BLOCK;    je .Laus_list
    cmp ecx, NODE_ASSIGN;   je .Laus_asg
    cmp ecx, NODE_LET;      je .Laus_asg
    cmp ecx, NODE_EXPR_STMT; je .Laus_a
    cmp ecx, NODE_UNARY;    je .Laus_a
    cmp ecx, NODE_CAST;     je .Laus_a
    cmp ecx, NODE_FIELD;    je .Laus_a
    cmp ecx, NODE_BINARY;   je .Laus_ab
    cmp ecx, NODE_INT;      je .Laus_ok
    cmp ecx, NODE_FLOAT;    je .Laus_ok
    cmp ecx, NODE_BOOL;     je .Laus_ok
    jmp .Laus_no
.Laus_ident:
    cmp dword ptr [rax + NODE_OFF_SYM], esi; je .Laus_no
    jmp .Laus_ok
.Laus_asg:
    cmp dword ptr [rax + NODE_OFF_SYM], esi; je .Laus_no
.Laus_a:
    mov rdi, qword ptr [rax + NODE_OFF_A]
    jmp a64_unroll_scan
.Laus_ab:
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_A]
    call a64_unroll_scan
    pop rcx
    test eax, eax; jz .Laus_no
    mov rdi, qword ptr [rcx + NODE_OFF_B]
    jmp a64_unroll_scan
.Laus_list:
    push rbx; push r12; push r13
    mov rbx, qword ptr [rax + NODE_OFF_A]
    mov r12d, esi
    mov r13, rdx
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; mov esi, r12d; mov rdx, r13
    call a64_unroll_scan
    test eax, eax; jz 3f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, 1; pop r13; pop r12; pop rbx; ret
3:  xor eax, eax; pop r13; pop r12; pop rbx; ret
.Laus_ok:
    mov eax, 1; ret
.Laus_no:
    xor eax, eax; ret

# a64_can_unroll_range(rdi=NODE_FOR_RANGE ptr) -> eax (trip count 1..16 if safe to unroll, else 0)
a64_can_unroll_range:
    test dword ptr [rdi + NODE_OFF_EXTRA], 1; jnz .Lacur_no
    mov rax, qword ptr [rdi + NODE_OFF_A]
    cmp rax, -1; je .Lacur_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lacur_no
    mov r8, qword ptr [rax + NODE_OFF_A]    # start
    mov rax, qword ptr [rdi + NODE_OFF_B]
    cmp rax, -1; je .Lacur_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lacur_no
    mov r9, qword ptr [rax + NODE_OFF_A]    # end
    sub r9, r8
    cmp r9, 1; jl .Lacur_no
    cmp r9, 16; jg .Lacur_no
    push r9
    sub rsp, 8
    mov dword ptr [rsp], 0
    mov esi, dword ptr [rdi + NODE_OFF_SYM]
    mov rdi, qword ptr [rdi + NODE_OFF_C]
    mov rdx, rsp
    call a64_unroll_scan
    add rsp, 8
    pop r9
    test eax, eax; jz .Lacur_no
    mov eax, r9d
    ret
.Lacur_no:
    xor eax, eax
    ret

# --- Depth-3 register-space function inliner (x10..x15 + d20..d31) ---
# Inlines small functions directly at call sites using the free scratch pool
# (x10..x15, d20..d31) with zero stack frame and zero register conflict with
# non-leaf callers (which only use x19..x28 and d8..d19).
#
# InlCtx struct (64 bytes on host stack):
#   [0..31]  u8  used_mask[32]
#   [32..35] u32 ncnt
#   [36..39] u32 sub_x
#   [40..43] u32 sub_d
#   [44..47] u32 depth
#   [48..51] u32 fn_is_sret
#   [52..55] u32 fn_idx

# a64_inl_scan_list(rdi=first_idx, rsi=InlCtx*) -> eax (1=ok, 0=reject)
a64_inl_scan_list:
    push rbx; push r12
    mov rbx, rdi
    mov r12, rsi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; mov rsi, r12
    call a64_inl_scan_node
    test eax, eax; jz 3f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, 1; pop r12; pop rbx; ret
3:  xor eax, eax; pop r12; pop rbx; ret

# a64_inl_scan_struct_inits(rdi=NODE_STRUCT_LIT ptr, rsi=InlCtx*) -> eax (1=ok, 0=reject)
a64_inl_scan_struct_inits:
    push rbx; push r12; push r13
    mov rbx, qword ptr [rdi + NODE_OFF_A]   # NODE_FIELD_INIT list
    mov r12, rsi
.Laisi_loop:
    cmp rbx, -1; je .Laisi_ok
    mov eax, dword ptr [r12 + 32]; inc eax
    cmp eax, 128; ja .Laisi_no
    mov dword ptr [r12 + 32], eax
    mov r13, rbx; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    cmp rdi, -1; je .Laisi_next
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ENUM_VAL
    jne .Laisi_std
    # Tagged enum directly inside elided struct literal -> scan payload exprs only
    mov rdi, qword ptr [rax + NODE_OFF_A]
    mov rsi, r12
    call a64_inl_scan_list
    test eax, eax; jz .Laisi_no
    jmp .Laisi_next
.Laisi_std:
    mov rsi, r12
    call a64_inl_scan_node
    test eax, eax; jz .Laisi_no
.Laisi_next:
    movsxd rbx, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Laisi_loop
.Laisi_ok:
    mov eax, 1; pop r13; pop r12; pop rbx; ret
.Laisi_no:
    xor eax, eax; pop r13; pop r12; pop rbx; ret

# a64_inl_scan_node(rdi=node_idx, rsi=InlCtx*) -> eax (1=ok, 0=reject)
a64_inl_scan_node:
    cmp rdi, -1; je .Laisn_ok_quick
    push rbx; push r12; push r13
    mov r12, rsi                            # InlCtx*
    mov eax, dword ptr [r12 + 32]; inc eax
    cmp eax, 128; ja .Laisn_no
    mov dword ptr [r12 + 32], eax

    mov r13, rdi; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]

    cmp eax, NODE_INT;          je .Laisn_ok
    cmp eax, NODE_FLOAT;        je .Laisn_ok
    cmp eax, NODE_BOOL;         je .Laisn_ok
    cmp eax, NODE_STR;          je .Laisn_ok
    cmp eax, NODE_BREAK;        je .Laisn_ok
    cmp eax, NODE_CONTINUE;     je .Laisn_ok
    cmp eax, NODE_IDENT;        je .Laisn_ident
    cmp eax, NODE_LET;          je .Laisn_let_asg
    cmp eax, NODE_ASSIGN;       je .Laisn_let_asg
    cmp eax, NODE_BLOCK;        je .Laisn_block
    cmp eax, NODE_EXPR_STMT;    je .Laisn_a
    cmp eax, NODE_UNARY;        je .Laisn_a
    cmp eax, NODE_CAST;         je .Laisn_a
    cmp eax, NODE_FIELD;        je .Laisn_a
    cmp eax, NODE_BINARY;       je .Laisn_binary
    cmp eax, NODE_IF;           je .Laisn_if
    cmp eax, NODE_WHILE;        je .Laisn_ab
    cmp eax, NODE_FOR;          je .Laisn_for
    cmp eax, NODE_FOR_RANGE;    je .Laisn_for_range
    cmp eax, NODE_RETURN;       je .Laisn_return
    cmp eax, NODE_FIELD_ASSIGN; je .Laisn_fassign
    cmp eax, NODE_ENUM_VAL;     je .Laisn_enum
    cmp eax, NODE_CALL;         je .Laisn_call
    jmp .Laisn_no

.Laisn_ident:
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    cmp ecx, 32; jae .Laisn_no
    mov byte ptr [r12 + rcx], 1
    jmp .Laisn_ok

.Laisn_let_asg:
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    cmp ecx, 32; jae .Laisn_no
    mov byte ptr [r12 + rcx], 1
.Laisn_a:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12
    call a64_inl_scan_node
    jmp .Laisn_ret_eax

.Laisn_block:
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12
    call a64_inl_scan_list
    jmp .Laisn_ret_eax

.Laisn_binary:
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR;  je .Laisn_no
    cmp ecx, TY_NULL; je .Laisn_no
.Laisn_ab:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_B]; mov rsi, r12; call a64_inl_scan_node
    jmp .Laisn_ret_eax

.Laisn_if:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_B]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_C]; mov rsi, r12; call a64_inl_scan_node
    jmp .Laisn_ret_eax

.Laisn_for:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_B]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_C]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_D]; mov rsi, r12; call a64_inl_scan_node
    jmp .Laisn_ret_eax

.Laisn_for_range:
    mov rdi, r13; call a64_can_unroll_range
    test eax, eax; jnz .Laisn_fr_unroll
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    cmp ecx, 32; jae .Laisn_no
    mov byte ptr [r12 + rcx], 1
    mov rax, qword ptr [r13 + NODE_OFF_D]; shr rax, 32
    cmp eax, 32; jae .Laisn_no
    mov byte ptr [r12 + rax], 1
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
    mov rdi, qword ptr [r13 + NODE_OFF_B]; mov rsi, r12; call a64_inl_scan_node
    test eax, eax; jz .Laisn_no
.Laisn_fr_unroll:
    mov rdi, qword ptr [r13 + NODE_OFF_C]; mov rsi, r12; call a64_inl_scan_node
    jmp .Laisn_ret_eax

.Laisn_return:
    cmp dword ptr [r12 + 48], 0             # fn_is_sret?
    je .Laisn_a
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    cmp rdi, -1; je .Laisn_ok
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STRUCT_LIT
    jne .Laisn_ret_chk_call
    mov rdi, rax; mov rsi, r12
    call a64_inl_scan_struct_inits
    jmp .Laisn_ret_eax
.Laisn_ret_chk_call:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL
    jne .Laisn_a
    # Forwarded sret tail call inside return: scan with allow_sret=1
    mov r13, rax
    mov ebx, 1
    jmp .Laisn_call_common

.Laisn_fassign:
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_ASSIGN
    jne .Laisn_ab
    mov rax, qword ptr [r13 + NODE_OFF_B]
    cmp rax, -1; je .Laisn_ab
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ENUM_VAL
    jne .Laisn_ab
    mov rbx, rax
    mov rax, qword ptr [r13 + NODE_OFF_A]
    cmp rax, -1; je .Laisn_ab
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Laisn_ab
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, 32; jae .Laisn_no
    mov byte ptr [r12 + rcx], 1
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12
    call a64_inl_scan_list
    jmp .Laisn_ret_eax

.Laisn_enum:
    mov edi, dword ptr [r13 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax; jnz .Laisn_no            # tagged enum needs stack temp unless elided
    jmp .Laisn_ok

.Laisn_call:
    xor ebx, ebx                            # allow_sret = 0
.Laisn_call_common:
    mov ecx, dword ptr [r13 + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + g_fn_count]; jae .Laisn_no
    cmp ecx, dword ptr [r12 + 52]; je .Laisn_no # no self-recursion
    mov rax, rcx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Laisn_no
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz 10f
    test dword ptr [r13 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Laisn_no                            # non-fused async spawn calls HELPER_SYNC_OP
10: test ebx, ebx; jnz 1f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz .Laisn_no
1:  mov edx, dword ptr [r12 + 44]           # depth
    cmp edx, 2; jae .Laisn_no               # max nested inline depth = 3 (0 -> 1 -> 2 -> 3)
    # Scan call arguments first
    push rcx
    mov rdi, qword ptr [r13 + NODE_OFF_A]; mov rsi, r12
    call a64_inl_scan_list
    pop rdi                                 # child fn_idx
    test eax, eax; jz .Laisn_no
    # Check child callee eligibility & register requirements
    sub rsp, 48                             # [rsp+0..31]=child_mask, [rsp+32]=cx, [rsp+36]=cd
    mov esi, dword ptr [r12 + 44]; inc esi  # depth + 1
    lea rdx, [rsp + 32]
    lea rcx, [rsp + 36]
    mov r8, rsp
    call a64_inl_check_fn
    test eax, eax; jz 2f
    mov eax, dword ptr [rsp + 32]
    cmp eax, dword ptr [r12 + 36]; jbe 3f
    mov dword ptr [r12 + 36], eax
3:  mov eax, dword ptr [rsp + 36]
    cmp eax, dword ptr [r12 + 40]; jbe 4f
    mov dword ptr [r12 + 40], eax
4:  add rsp, 48
    jmp .Laisn_ok
2:  add rsp, 48
    jmp .Laisn_no

.Laisn_ok:
    mov eax, 1
.Laisn_ret_eax:
    pop r13; pop r12; pop rbx; ret
.Laisn_no:
    xor eax, eax
    pop r13; pop r12; pop rbx; ret
.Laisn_ok_quick:
    mov eax, 1
    ret

# a64_inl_check_fn(edi=fn_idx, esi=depth, rdx=out_x_ptr, rcx=out_d_ptr, r8=out_mask32) -> eax (1=ok, 0=no)
a64_inl_check_fn:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 88
    # [rsp+0..63]=InlCtx, [rsp+64]=out_x_ptr, [rsp+72]=out_d_ptr, [rsp+80]=out_mask32
    mov qword ptr [rsp + 64], rdx
    mov qword ptr [rsp + 72], rcx
    mov qword ptr [rsp + 80], r8

    # Guard rails
    cmp qword ptr [rip + a64_fn_is_leaf], 0; jne .Laic_no
    cmp esi, 3; jae .Laic_no
    cmp qword ptr [rip + a64_inl_budget], 64; jae .Laic_no
    cmp rdi, qword ptr [rip + a64_cur_fn_idx]; je .Laic_no
    cmp rdi, qword ptr [rip + g_fn_count]; jae .Laic_no
    # Check active inline stack for indirect recursion
    mov r9, qword ptr [rip + a64_inl_depth]
    xor eax, eax
1:  cmp rax, r9; jae 2f
    lea rcx, [rip + a64_inl_active_fn]
    cmp edi, dword ptr [rcx + rax * 4]; je .Laic_no
    inc rax; jmp 1b
2:
    mov r12, rdi; shl r12, FN_SHIFT; add r12, qword ptr [rip + g_fns]
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_EXTERN; jnz .Laic_no
    cmp dword ptr [r12 + FN_OFF_NPARAMS], 7; ja .Laic_no
    movzx eax, word ptr [r12 + FN_OFF_NVARS]
    cmp eax, 32; ja .Laic_no
    # Same module check (preserves exact module name on traps)
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    movzx ecx, word ptr [rax + FN_OFF_MOD]
    cmp cx, word ptr [r12 + FN_OFF_MOD]; jne .Laic_no
    # Reject owned Vec/SB/Map return type
    mov eax, dword ptr [r12 + FN_OFF_RET_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 3f
    cmp eax, TY_SLICE_BASE; jb .Laic_no
3:
    # Zero InlCtx
    mov r13, rdi                            # fn_idx
    mov r14d, esi                           # depth
    mov rdi, rsp; mov esi, 64; call mem_zero
    mov dword ptr [rsp + 44], r14d
    mov dword ptr [rsp + 52], r13d
    xor eax, eax
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET
    setnz al
    mov dword ptr [rsp + 48], eax
    test eax, eax; jz 4f
    mov byte ptr [rsp + 0], 1               # var 0 = sret_ptr
4:
    # Mark params in used_mask and reject slice params
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, rax                            # NODE_FN ptr
    mov rbx, qword ptr [r15 + NODE_OFF_A]
5:  cmp rbx, -1; je 6f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, 32; jae .Laic_no
    mov byte ptr [rsp + rcx], 1
    movzx edx, byte ptr [rax + NODE_OFF_TYPE]
    cmp edx, TY_SLICE_BASE; jb 51f
    cmp edx, TY_ARRAY_BASE; jb .Laic_no
51: movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 5b
6:
    # Scan callee body
    mov rdi, qword ptr [r15 + NODE_OFF_B]
    mov rsi, rsp
    call a64_inl_scan_node
    test eax, eax; jz .Laic_no

    # Count needed xRegs and dRegs from used_mask; reject local aggregates/arrays
    mov eax, dword ptr [r12 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea r15, [rcx + rax * 4]                # callee vmeta
    movzx r14d, word ptr [r12 + FN_OFF_NVARS]
    xor ebx, ebx                            # v
    xor r8d, r8d                            # my_x
    xor r9d, r9d                            # my_d
.Laic_vloop:
    cmp ebx, r14d; jae .Laic_vdone
    cmp byte ptr [rsp + rbx], 0; je .Laic_vnext
    mov eax, dword ptr [r15 + rbx * 4]
    movzx edx, al
    cmp edx, TY_ARRAY_BASE; jb 7f
    cmp edx, TY_ARRAY_BASE + 16; jb .Laic_no # fixed array -> reject
7:  test eax, VMETA_BYREF | TY_FUTURE_FLAG; jnz .Laic_vx
    push r8; push r9; push rdx
    mov edi, eax; call ty_agg_size
    pop rdx; pop r9; pop r8
    test eax, eax; jnz .Laic_no             # local struct/enum/vec -> reject
    cmp edx, TY_F64; je .Laic_vd
.Laic_vx:
    inc r8d; jmp .Laic_vnext
.Laic_vd:
    inc r9d
.Laic_vnext:
    inc ebx; jmp .Laic_vloop

.Laic_vdone:
    add r8d, dword ptr [rsp + 36]           # total_x = my_x + sub_x
    add r9d, dword ptr [rsp + 40]           # total_d = my_d + sub_d
    # Check against currently available scratch regs
    mov rax, qword ptr [rip + a64_inl_x_cur]
    add eax, r8d
    cmp eax, 16; ja .Laic_no
    mov rax, qword ptr [rip + a64_inl_d_cur]
    add eax, r9d
    cmp eax, 32; ja .Laic_no

    # Write outputs and return 1
    mov rdx, qword ptr [rsp + 64]; mov dword ptr [rdx], r8d
    mov rcx, qword ptr [rsp + 72]; mov dword ptr [rcx], r9d
    mov rdi, qword ptr [rsp + 80]; mov rsi, rsp; mov edx, 32; call mem_copy
    mov eax, 1
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
.Laic_no:
    xor eax, eax
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# a64_try_inline_body(edi=callee_fn_idx) -> eax (1 if inlined, 0 if caller should emit bl)
# Precondition: call arguments are already loaded in x0..x6 / d0..d6 (and sret in x0).
a64_try_inline_body:
    push rbp
    mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 480
    # Host stack frame layout:
    #   [rsp+0..31]    u8  used_mask[32]
    #   [rsp+32]       u32 need_x
    #   [rsp+36]       u32 need_d
    #   [rsp+40]       u64 saved_cur_fn_idx
    #   [rsp+48]       u64 saved_cur_vmeta
    #   [rsp+56]       u64 saved_inl_depth
    #   [rsp+64]       u64 saved_inl_x_cur
    #   [rsp+72]       u64 saved_inl_d_cur
    #   [rsp+80]       u64 saved_inl_ret_active
    #   [rsp+88]       u64 saved_inl_ret_cnt
    #   [rsp+96..223]  i32 saved_var_loc[32] (128B)
    #   [rsp+224..479] u32 saved_ret_offs[64] (256B)
    mov r12d, edi                           # callee_fn_idx
    mov esi, dword ptr [rip + a64_inl_depth]
    lea rdx, [rsp + 32]
    lea rcx, [rsp + 36]
    mov r8, rsp
    call a64_inl_check_fn
    test eax, eax; jz .Latib_no

    # Save caller state
    inc qword ptr [rip + a64_inl_budget]
    mov rax, qword ptr [rip + a64_nrvo_var];       push rax
    mov qword ptr [rip + a64_nrvo_var], -1
    mov rax, qword ptr [rip + a64_cur_fn_idx];     mov qword ptr [rsp + 48], rax
    mov rax, qword ptr [rip + a64_cur_vmeta];      mov qword ptr [rsp + 56], rax
    mov rax, qword ptr [rip + a64_inl_depth];      mov qword ptr [rsp + 64], rax
    mov rax, qword ptr [rip + a64_inl_x_cur];      mov qword ptr [rsp + 72], rax
    mov rax, qword ptr [rip + a64_inl_d_cur];      mov qword ptr [rsp + 80], rax
    mov rax, qword ptr [rip + a64_inl_ret_active]; mov qword ptr [rsp + 88], rax
    mov rax, qword ptr [rip + a64_inl_ret_cnt];    mov qword ptr [rsp + 96], rax
    lea rdi, [rsp + 104]; mov rsi, qword ptr [rip + a64_var_loc]; mov edx, 128; call mem_copy
    cmp qword ptr [rsp + 88], 0; je 1f
    lea rdi, [rsp + 232]; lea rsi, [rip + a64_inl_ret_offs]; mov edx, 256; call mem_copy
1:
    # Record active callee, bump depth
    mov rax, qword ptr [rsp + 64]
    lea rcx, [rip + a64_inl_active_fn]
    mov dword ptr [rcx + rax * 4], r12d
    inc rax
    mov qword ptr [rip + a64_inl_depth], rax

    # Switch active function to callee
    mov qword ptr [rip + a64_cur_fn_idx], r12
    mov r13, r12; shl r13, FN_SHIFT; add r13, qword ptr [rip + g_fns]
    mov eax, dword ptr [r13 + FN_OFF_VMETA]
    mov rcx, qword ptr [rip + g_var_meta]
    lea rdx, [rcx + rax * 4]
    mov qword ptr [rip + a64_cur_vmeta], rdx
    mov qword ptr [rip + a64_inl_ret_active], 1
    mov qword ptr [rip + a64_inl_ret_cnt], 0

    # Assign scratch xRegs (a64_inl_x_cur..) and dRegs (a64_inl_d_cur..) to callee's used vars
    movzx r14d, word ptr [r13 + FN_OFF_NVARS]
    xor ebx, ebx
.Latib_alloc:
    cmp ebx, r14d; jae .Latib_params
    mov rcx, qword ptr [rip + a64_var_loc]
    mov dword ptr [rcx + rbx * 4], -1
    cmp byte ptr [rsp + 8 + rbx], 0; je .Latib_anext
    mov rsi, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rsi + rbx * 4]
    test eax, VMETA_BYREF | TY_FUTURE_FLAG; jnz .Latib_ax
    movzx edx, al
    cmp edx, TY_F64; je .Latib_ad
.Latib_ax:
    mov rax, qword ptr [rip + a64_inl_x_cur]
    mov dword ptr [rcx + rbx * 4], eax
    inc rax
    mov qword ptr [rip + a64_inl_x_cur], rax
    jmp .Latib_anext
.Latib_ad:
    mov rax, qword ptr [rip + a64_inl_d_cur]
    lea edx, [eax + 32]
    mov dword ptr [rcx + rbx * 4], edx
    inc rax
    mov qword ptr [rip + a64_inl_d_cur], rax
.Latib_anext:
    inc ebx; jmp .Latib_alloc

.Latib_params:
    # Move incoming x0..x6 / d0..d6 directly into callee's scratch param regs (zero swap hazard!)
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, rax                            # NODE_FN ptr
    mov r15, qword ptr [r14 + NODE_OFF_A]   # param cursor
    xor ebx, ebx                            # xidx
    xor ecx, ecx                            # fidx
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Latib_ploop
    push rcx
    xor edi, edi; xor esi, esi; call a64_store_var # var 0 = x0 (sret_ptr)
    pop rcx
    mov ebx, 1
.Latib_ploop:
    cmp r15, -1; je .Latib_body
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax; push rcx
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_F64
    je .Latib_pf64
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, ebx; call a64_store_var
    inc ebx
    pop rcx; pop rax
    jmp .Latib_pnext
.Latib_pf64:
    mov edi, dword ptr [rax + NODE_OFF_SYM]; mov esi, ecx; call a64_store_fvar
    pop rcx; inc ecx
    pop rax
.Latib_pnext:
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Latib_ploop

.Latib_body:
    mov rdi, qword ptr [r14 + NODE_OFF_B]
    call a64_emit_block

    # Patch all inline return branches to current g_code_len (and trim trailing dead `b +4`!)
    mov r14, qword ptr [rip + a64_inl_ret_cnt]
    test r14, r14; jz .Latib_restore
    lea rcx, [rip + a64_inl_ret_offs]
    mov eax, dword ptr [rcx + r14 * 4 - 4]
    mov r15, qword ptr [rip + g_code_len]
    sub r15, 4
    cmp eax, r15d; jne .Latib_patch_go
    mov qword ptr [rip + g_code_len], r15   # drop redundant trailing `b .+4`!
    dec r14
.Latib_patch_go:
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
.Latib_patch:
    cmp rbx, r14; jae .Latib_restore
    lea rcx, [rip + a64_inl_ret_offs]
    mov edi, dword ptr [rcx + rbx * 4]
    mov esi, r15d
    call a64_patch_b26
    inc rbx; jmp .Latib_patch

.Latib_restore:
    # Restore caller state completely
    mov rdi, qword ptr [rip + a64_var_loc]; lea rsi, [rsp + 104]; mov edx, 128; call mem_copy
    cmp qword ptr [rsp + 88], 0; je 2f
    lea rdi, [rip + a64_inl_ret_offs]; lea rsi, [rsp + 232]; mov edx, 256; call mem_copy
2:  mov rax, qword ptr [rsp + 48]; mov qword ptr [rip + a64_cur_fn_idx], rax
    mov rax, qword ptr [rsp + 56]; mov qword ptr [rip + a64_cur_vmeta], rax
    mov rax, qword ptr [rsp + 64]; mov qword ptr [rip + a64_inl_depth], rax
    mov rax, qword ptr [rsp + 72]; mov qword ptr [rip + a64_inl_x_cur], rax
    mov rax, qword ptr [rsp + 80]; mov qword ptr [rip + a64_inl_d_cur], rax
    mov rax, qword ptr [rsp + 88]; mov qword ptr [rip + a64_inl_ret_active], rax
    mov rax, qword ptr [rsp + 96]; mov qword ptr [rip + a64_inl_ret_cnt], rax
    pop rax; mov qword ptr [rip + a64_nrvo_var], rax

    mov eax, 1
    add rsp, 480
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret
.Latib_no:
    xor eax, eax
    add rsp, 480
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

# --- NRVO detection, struct-lit alias check, pure-FP-noX, fcsel if-conversion ---

# a64_fexpr_pure_nox(rdi=node_idx, esi=budget) -> eax (1 if pure f64 tree NEVER touching x0..x7)
a64_fexpr_pure_nox:
    cmp rdi, -1; je .Lafpn_no
    cmp esi, 1; jl .Lafpn_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_FLOAT;  je .Lafpn_yes
    cmp ecx, NODE_IDENT;  je .Lafpn_yes
    cmp ecx, NODE_UNARY;  je .Lafpn_un
    cmp ecx, NODE_BINARY; je .Lafpn_bin
    cmp ecx, NODE_FIELD;  je .Lafpn_fld
.Lafpn_no:
    xor eax, eax; ret
.Lafpn_yes:
    mov eax, 1; ret
.Lafpn_un:
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne .Lafpn_no
    mov rdi, qword ptr [rax + NODE_OFF_A]; jmp a64_fexpr_pure_nox
.Lafpn_fld:
1:  mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Lafpn_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lafpn_yes
    cmp ecx, NODE_FIELD; jne .Lafpn_no
    mov rax, rdx; jmp 1b
.Lafpn_bin:
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je 2f
    cmp ecx, TOK_MINUS; je 2f
    cmp ecx, TOK_STAR;  je 2f
    cmp ecx, TOK_SLASH; je 2f
    jmp .Lafpn_no
2:  push rbx; push r12
    mov rbx, rax; mov r12d, esi
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov esi, r12d; call a64_fexpr_pure_nox
    test eax, eax; jz 4f
    mov rdi, qword ptr [rbx + NODE_OFF_B]; call a64_try_freg
    cmp eax, 0; jge 3f
    mov rdi, qword ptr [rbx + NODE_OFF_B]; lea esi, [r12d - 1]; call a64_fexpr_pure_nox
    jmp 4f
3:  mov eax, 1
4:  pop r12; pop rbx; ret

# a64_fexpr_nodiv_pure(rdi=node_idx, esi=budget) -> eax (1 if pure FP tree with NO fdiv, safe for speculative fcsel)
a64_fexpr_nodiv_pure:
    cmp rdi, -1; je .Lafnd_no
    cmp esi, 1; jl .Lafnd_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_FLOAT;  je .Lafnd_yes
    cmp ecx, NODE_IDENT;  je .Lafnd_yes
    cmp ecx, NODE_UNARY;  je .Lafnd_un
    cmp ecx, NODE_BINARY; je .Lafnd_bin
    cmp ecx, NODE_FIELD;  je .Lafnd_fld
.Lafnd_no:
    xor eax, eax; ret
.Lafnd_yes:
    mov eax, 1; ret
.Lafnd_un:
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_MINUS; jne .Lafnd_no
    mov rdi, qword ptr [rax + NODE_OFF_A]; jmp a64_fexpr_nodiv_pure
.Lafnd_fld:
1:  mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Lafnd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdx + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lafnd_yes
    cmp ecx, NODE_FIELD; jne .Lafnd_no
    mov rax, rdx; jmp 1b
.Lafnd_bin:
    mov ecx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;  je 2f
    cmp ecx, TOK_MINUS; je 2f
    cmp ecx, TOK_STAR;  je 2f
    jmp .Lafnd_no                           # reject fdiv for speculative eval
2:  push rbx; push r12
    mov rbx, rax; mov r12d, esi
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov esi, r12d; call a64_fexpr_nodiv_pure
    test eax, eax; jz 4f
    mov rdi, qword ptr [rbx + NODE_OFF_B]; call a64_try_freg
    cmp eax, 0; jge 3f
    mov rdi, qword ptr [rbx + NODE_OFF_B]; lea esi, [r12d - 1]; call a64_fexpr_nodiv_pure
    jmp 4f
3:  mov eax, 1
4:  pop r12; pop rbx; ret

# a64_fcmp_cond_code(edi=tok_op) -> eax (ARM64 cond code for fcmp, or -1 if not cmp)
a64_fcmp_cond_code:
    cmp edi, TOK_EQ;  mov eax, 0;  je 9f
    cmp edi, TOK_NEQ; mov eax, 1;  je 9f
    cmp edi, TOK_LT;  mov eax, 4;  je 9f    # mi
    cmp edi, TOK_LE;  mov eax, 9;  je 9f    # ls
    cmp edi, TOK_GT;  mov eax, 12; je 9f    # gt
    cmp edi, TOK_GE;  mov eax, 10; je 9f    # ge
    mov eax, -1
9:  ret

# a64_try_if_fcsel(rdi=NODE_IF ptr) -> eax (1 if emitted branchless fcsel for `if (fcmp) { v=e1; } else { v=e2; }`)
a64_try_if_fcsel:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    mov r12, rdi
    # Must have an else block (NODE_BLOCK)
    mov r14, qword ptr [r12 + NODE_OFF_B]   # then block
    mov r15, qword ptr [r12 + NODE_OFF_C]   # else block
    cmp r14, -1; je .Laif_no
    cmp r15, -1; je .Laif_no
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_BLOCK; jne .Laif_no
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_BLOCK; jne .Laif_no
    # Each block must contain exactly 1 statement, both NODE_ASSIGN to the SAME f64 register var
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Laif_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laif_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Laif_no
    mov r14, rax                            # then_asg
    mov rax, qword ptr [r15 + NODE_OFF_A]; cmp rax, -1; je .Laif_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laif_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Laif_no
    mov r15, rax                            # else_asg
    mov ebx, dword ptr [r14 + NODE_OFF_SYM]
    cmp ebx, dword ptr [r15 + NODE_OFF_SYM]; jne .Laif_no
    cmp ebx, A64_MAX_VARS; jae .Laif_no
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r13d, dword ptr [rcx + rbx * 4]
    cmp r13d, 32; jl .Laif_no
    sub r13d, 32                            # target dReg

    # Condition must be TY_F64 comparison
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Laif_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laif_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Laif_no
    mov edi, dword ptr [rax + NODE_OFF_EXTRA]; call a64_fcmp_cond_code
    cmp eax, 0; jl .Laif_no
    mov ebx, eax                            # cond code
    mov r12, qword ptr [r12 + NODE_OFF_A]
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes] # cond NODE_BINARY ptr

    # Check both RHS exprs are cheap leaves (NODE_IDENT or NODE_FLOAT) - never speculate fmul/fadd!
    mov rax, qword ptr [r14 + NODE_OFF_A]; cmp rax, -1; je .Laif_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je 10f
    cmp ecx, NODE_FLOAT; jne .Laif_no
10: mov rax, qword ptr [r15 + NODE_OFF_A]; cmp rax, -1; je .Laif_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je 11f
    cmp ecx, NODE_FLOAT; jne .Laif_no
11: # Also ensure cond operands are pure FP trees (so a64_emit_fcmp_pair only uses d0..d1!)
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov esi, 2; call a64_fexpr_pure
    test eax, eax; jz .Laif_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov esi, 2; call a64_fexpr_pure
    test eax, eax; jz .Laif_no

    # Emit: e1 -> d2, e2 -> d3, fcmp (uses d0..d1), fcsel d<v>, d2, d3, cond!
    mov rdi, qword ptr [r14 + NODE_OFF_A]; mov esi, 2; mov edx, 2; call a64_emit_fexpr_into
    mov rdi, qword ptr [r15 + NODE_OFF_A]; mov esi, 3; mov edx, 3; call a64_emit_fexpr_into
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_fcmp_pair
    # fcsel d<r13d>, d2, d3, <ebx>
    mov edi, 0x1E600C00
    or edi, (3 << 16)                       # Rm = d3
    mov ecx, ebx; shl ecx, 12; or edi, ecx  # cond
    or edi, (2 << 5)                        # Rn = d2
    or edi, r13d                            # Rd = d<v>
    call a64_emit32
    mov eax, 1
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
.Laif_no:
    xor eax, eax
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret

# a64_is_f64_guard_ret(rdi=node_idx, rsi=out_cond_ptr, rdx=out_expr_idx_ptr) -> eax (cond_code or -1)
# Checks if node is `if (f64_cmp) { return pure_nodiv_fexpr; }` with no else branch
a64_is_f64_guard_ret:
    cmp rdi, -1; je .Laigr_no
    push rbx; push r12; push r13
    mov r12, rsi; mov r13, rdx
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IF; jne .Laigr_fail
    cmp qword ptr [rax + NODE_OFF_C], -1; jne .Laigr_fail
    mov rbx, rax
    mov rax, qword ptr [rbx + NODE_OFF_A]; cmp rax, -1; je .Laigr_fail
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Laigr_fail
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Laigr_fail
    mov qword ptr [r12], rax
    mov edi, dword ptr [rax + NODE_OFF_EXTRA]; call a64_fcmp_cond_code
    cmp eax, 0; jl .Laigr_fail
    push rax                                # cond code
    # Check cond operands fit in d0..d1
    mov rax, qword ptr [r12]
    mov rdi, qword ptr [rax + NODE_OFF_A]; mov esi, 2; call a64_fexpr_pure
    test eax, eax; jz .Laigr_fail_p
    mov rax, qword ptr [r12]
    mov rdi, qword ptr [rax + NODE_OFF_B]; mov esi, 2; call a64_fexpr_pure
    test eax, eax; jz .Laigr_fail_p
    # Check then block is single `return pure_nodiv_fexpr;`
    mov rax, qword ptr [rbx + NODE_OFF_B]; cmp rax, -1; je .Laigr_fail_p
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Laigr_fail_p
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Laigr_fail_p
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laigr_fail_p
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_RETURN; jne .Laigr_fail_p
    mov rdi, qword ptr [rax + NODE_OFF_A]; cmp rdi, -1; je .Laigr_fail_p
    mov qword ptr [r13], rdi
    mov esi, 4; call a64_fexpr_nodiv_pure
    test eax, eax; jz .Laigr_fail_p
    pop rax
    pop r13; pop r12; pop rbx; ret
.Laigr_fail_p:
    pop rax
.Laigr_fail:
    pop r13; pop r12; pop rbx
.Laigr_no:
    mov eax, -1; ret

# a64_try_fcsel_ret_chain(rdi=stmt_idx) -> rax (next_stmt_idx after consumed chain, or -2 if not matched)
# Converts 1-guard (`absF`) or 2-guard (`clamp01`) f64 return chains into branchless ARM64 fcsel!
a64_try_fcsel_ret_chain:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 48
    # [rsp+0]=cond1_ptr, [rsp+8]=expr1_idx, [rsp+16]=cond2_ptr, [rsp+24]=expr2_idx, [rsp+32]=cc1, [rsp+36]=cc2
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET; jnz .Lafrc_no
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_F64; jne .Lafrc_no

    mov r12, rdi
    lea rsi, [rsp + 0]; lea rdx, [rsp + 8]
    call a64_is_f64_guard_ret
    cmp eax, 0; jl .Lafrc_no
    mov dword ptr [rsp + 32], eax           # cc1

    # Check next statement (stmt2)
    mov rax, r12; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    cmp r13, -1; je .Lafrc_no
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_RETURN
    je .Lafrc_1guard

    # Try 2-guard chain: disable speculative 2-guard fcsel (branch prediction beats 8-insn serial fcsel on clamp01!)
    jmp .Lafrc_no

.Lafrc_1guard:
    mov r15, qword ptr [rax + NODE_OFF_A]; cmp r15, -1; je .Lafrc_no
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r15; mov esi, 4; call a64_fexpr_nodiv_pure
    test eax, eax; jz .Lafrc_no
    # Emit 1-guard branchless fcsel: d2 = expr1, d3 = expr2 (or pinned dReg!), fcmp, fcsel d0, d2, rm, cc1
    mov rdi, qword ptr [rsp + 8]; mov esi, 2; mov edx, 2; call a64_emit_fexpr_into
    mov rdi, r15; call a64_try_freg
    cmp eax, 0; jge 1f
    mov rdi, r15; mov esi, 3; mov edx, 3; call a64_emit_fexpr_into
    mov eax, 3
1:  mov r14d, eax                           # Rm
    mov rax, qword ptr [rsp + 0]
    mov rdi, qword ptr [rax + NODE_OFF_A]; mov rsi, qword ptr [rax + NODE_OFF_B]
    call a64_emit_fcmp_pair
    mov edi, 0x1E600C00 | (2 << 5) | 0
    shl r14d, 16; or edi, r14d              # Rm
    mov ecx, dword ptr [rsp + 32]; shl ecx, 12; or edi, ecx
    call a64_emit32                         # fcsel d0, d2, d<Rm>, cc1

.Lafrc_finish:
    # Emit inline return jump (if inlined & not at end) or epilogue
    cmp qword ptr [rip + a64_inl_ret_active], 0
    je 2f
    # If this chain ends the block (rbx == -1), check if we're at top-level or just emit b .inline_end
    call a64_emit_b_ph
    mov rcx, qword ptr [rip + a64_inl_ret_cnt]
    cmp rcx, 64; jae 3f
    lea rdx, [rip + a64_inl_ret_offs]
    mov dword ptr [rdx + rcx * 4], eax
    inc qword ptr [rip + a64_inl_ret_cnt]
    jmp 3f
2:  call a64_emit_epilogue
3:  mov rax, rbx
    add rsp, 48
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
.Lafrc_no:
    mov rax, -2
    add rsp, 48
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret

# --- NRVO Detector: a64_detect_nrvo(rdi=FnSym ptr) -> rax (var_id > 0 or -1) ---
# State struct on stack (16 bytes): [0]=cand_var (i32, -1=none, -2=conflict), [4]=ret_cnt (u32), [8]=bad_asg_mask?
# Checks: sret non-Vec/SB/Map fn, all returns are `return V;` for same local struct V (not param, no NODE_ASSIGN to V).
a64_nrvo_scan_list:
    push rbx; push r12
    mov rbx, rdi; mov r12, rsi
1:  cmp rbx, -1; je 2f
    mov rdi, rbx; mov rsi, r12; call a64_nrvo_scan
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  pop r12; pop rbx; ret

a64_nrvo_scan:
    cmp rdi, -1; je .Lanrs_q
    push rbx; push r12
    mov r12, rsi                            # state*
    mov rbx, rdi; shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_RETURN; je .Lanrs_ret
    cmp eax, NODE_ASSIGN; je .Lanrs_asg
    cmp eax, NODE_BLOCK;  je .Lanrs_blk
    cmp eax, NODE_IF;     je .Lanrs_if
    cmp eax, NODE_WHILE;  je .Lanrs_ab
    cmp eax, NODE_FOR;    je .Lanrs_for
    cmp eax, NODE_FOR_RANGE; je .Lanrs_c
    cmp eax, NODE_FOR_EACH;  je .Lanrs_c
    cmp eax, NODE_SWITCH; je .Lanrs_sw
    cmp eax, NODE_MATCH;  je .Lanrs_sw
    cmp eax, NODE_TRY;    je .Lanrs_ab
    jmp .Lanrs_done
.Lanrs_ret:
    inc dword ptr [r12 + 4]
    mov rax, qword ptr [rbx + NODE_OFF_A]
    cmp rax, -1; je .Lanrs_bad
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lanrs_bad
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    mov edx, dword ptr [r12 + 0]
    cmp edx, -2; je .Lanrs_done
    cmp edx, -1; jne 1f
    mov dword ptr [r12 + 0], ecx
    jmp .Lanrs_done
1:  cmp edx, ecx; je .Lanrs_done
.Lanrs_bad:
    mov dword ptr [r12 + 0], -2
    jmp .Lanrs_done
.Lanrs_asg:
    # Record if this assigns to candidate (checked in pass 2)
    mov eax, dword ptr [rbx + NODE_OFF_SYM]
    cmp eax, dword ptr [r12 + 8]; jne .Lanrs_done
    mov dword ptr [r12 + 12], 1             # candidate was reassigned!
    jmp .Lanrs_done
.Lanrs_blk:
    # Cleanup may mutate the local after the result has been copied.
    test dword ptr [rbx + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jnz .Lanrs_bad
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12; call a64_nrvo_scan_list
    jmp .Lanrs_done
.Lanrs_if:
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r12; call a64_nrvo_scan
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r12; call a64_nrvo_scan
    jmp .Lanrs_done
.Lanrs_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12; call a64_nrvo_scan
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r12; call a64_nrvo_scan
    jmp .Lanrs_done
.Lanrs_for:
    mov rdi, qword ptr [rbx + NODE_OFF_D]; mov rsi, r12; call a64_nrvo_scan
    jmp .Lanrs_done
.Lanrs_c:
    mov rdi, qword ptr [rbx + NODE_OFF_C]; mov rsi, r12; call a64_nrvo_scan
    jmp .Lanrs_done
.Lanrs_sw:
    push qword ptr [rbx + NODE_OFF_C]
    mov rbx, qword ptr [rbx + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]; mov rsi, r12; call a64_nrvo_scan
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  pop rdi; mov rsi, r12; call a64_nrvo_scan
    jmp .Lanrs_done
.Lanrs_done:
    pop r12; pop rbx
.Lanrs_q:
    ret

a64_detect_nrvo:
    push rbx; push r12; push r13
    sub rsp, 16
    mov r12, rdi
    test dword ptr [r12 + FN_OFF_FLAGS], FLAG_FN_SRET; jz .Ladn_no
    mov eax, dword ptr [r12 + FN_OFF_RET_TYPE]
    movzx edx, al
    cmp edx, TY_SB; jb 1f
    cmp edx, TY_SLICE_BASE; jb .Ladn_no     # skip Vec/SB/Map
1:  cmp edx, TY_ARRAY_BASE
    jb .Ladn_candidate
    cmp edx, TY_ARRAY_BASE + 16
    jb .Ladn_no                             # array operations require a local slot
.Ladn_candidate:
    mov dword ptr [rsp + 0], -1             # cand_var
    mov dword ptr [rsp + 4], 0              # ret_cnt
    mov dword ptr [rsp + 8], -1             # check_asg_var
    mov dword ptr [rsp + 12], 0             # has_asg
    mov eax, dword ptr [r12 + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FN ptr
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    mov rsi, rsp
    call a64_nrvo_scan
    mov ebx, dword ptr [rsp + 0]
    cmp ebx, 1; jl .Ladn_no                 # must be local var > 0 (not -1/-2/0)
    cmp ebx, A64_MAX_VARS; jae .Ladn_no
    cmp dword ptr [rsp + 4], 0; je .Ladn_no
    # Ensure candidate is NOT a param and has local aggregate vmeta == ret_type (not VMETA_BYREF)
    mov rcx, qword ptr [rip + a64_cur_vmeta]
    mov eax, dword ptr [rcx + rbx * 4]
    test eax, VMETA_BYREF; jnz .Ladn_no
    cmp eax, dword ptr [r12 + FN_OFF_RET_TYPE]; jne .Ladn_no
    # Ensure candidate is not reassigned via NODE_ASSIGN
    mov dword ptr [rsp + 8], ebx
    mov dword ptr [rsp + 12], 0
    mov rdi, qword ptr [r13 + NODE_OFF_B]
    mov rsi, rsp
    call a64_nrvo_scan
    cmp dword ptr [rsp + 12], 0; jne .Ladn_no
    # Ensure candidate is initialized via a top-level NODE_LET (not inside loop!) -> always initialized once
    mov eax, ebx
    add rsp, 16; pop r13; pop r12; pop rbx; ret
.Ladn_no:
    mov rax, -1
    add rsp, 16; pop r13; pop r12; pop rbx; ret

# a64_node_uses_var(rdi=node_idx, esi=var_id) -> eax (1 if node subtree references var_id, else 0)
a64_node_uses_var:
    cmp rdi, -1; je .Lanuv_no
    push rbx; push r12
    mov rbx, rdi; shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov r12d, esi
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_IDENT; je .Lanuv_sym
    cmp eax, NODE_INDEX; je .Lanuv_sym_a
    cmp eax, NODE_LEN;   je .Lanuv_sym
    cmp eax, NODE_FIELD_INIT; je .Lanuv_a
    cmp eax, NODE_FIELD; je .Lanuv_a
    cmp eax, NODE_UNARY; je .Lanuv_a
    cmp eax, NODE_CAST;  je .Lanuv_a
    cmp eax, NODE_BINARY; je .Lanuv_ab
    cmp eax, NODE_STRUCT_LIT; je .Lanuv_list
    cmp eax, NODE_ENUM_VAL;   je .Lanuv_list
    cmp eax, NODE_CALL;       je .Lanuv_list
    cmp eax, NODE_BLOCK;      je .Lanuv_list
    cmp eax, NODE_ASSIGN;     je .Lanuv_sym_a
    cmp eax, NODE_INT;   je .Lanuv_0
    cmp eax, NODE_FLOAT; je .Lanuv_0
    cmp eax, NODE_BOOL;  je .Lanuv_0
    cmp eax, NODE_STR;   je .Lanuv_0
    mov eax, 1; pop r12; pop rbx; ret       # conservative: assume yes for unknown nodes
.Lanuv_sym:
    xor eax, eax
    cmp dword ptr [rbx + NODE_OFF_SYM], r12d; sete al
    pop r12; pop rbx; ret
.Lanuv_sym_a:
    cmp dword ptr [rbx + NODE_OFF_SYM], r12d; je .Lanuv_1
.Lanuv_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov esi, r12d; call a64_node_uses_var
    pop r12; pop rbx; ret
.Lanuv_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov esi, r12d; call a64_node_uses_var
    test eax, eax; jnz .Lanuv_1
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov esi, r12d; call a64_node_uses_var
    pop r12; pop rbx; ret
.Lanuv_list:
    mov rbx, qword ptr [rbx + NODE_OFF_A]
1:  cmp rbx, -1; je .Lanuv_0
    mov rdi, rbx; mov esi, r12d; call a64_node_uses_var
    test eax, eax; jnz .Lanuv_1
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lanuv_1:
    mov eax, 1; pop r12; pop rbx; ret
.Lanuv_0:
    xor eax, eax; pop r12; pop rbx; ret
.Lanuv_no:
    xor eax, eax; ret

# --- Interval conflict checker, unrolled constant hoisting, peeled div-fold ---

# a64_reg_conflicts(edi=var_v, esi=encoded_loc, edx=nvars) -> eax (1 if any var already in loc overlaps v)
a64_reg_conflicts:
    mov r8, qword ptr [rip + a64_var_first]
    mov r9, qword ptr [rip + a64_var_last]
    mov r10, qword ptr [rip + a64_var_loc]
    mov eax, dword ptr [r8 + rdi * 4]       # first[v]
    mov r11d, dword ptr [r9 + rdi * 4]      # last[v]
    xor ecx, ecx
1:  cmp ecx, edx; jae 2f
    cmp dword ptr [r10 + rcx * 4], esi; jne 3f
    # Overlap iff first[v] <= last[u] && first[u] <= last[v]
    cmp eax, dword ptr [r9 + rcx * 4]; jg 3f
    cmp dword ptr [r8 + rcx * 4], r11d; jg 3f
    mov eax, 1; ret
3:  inc ecx; jmp 1b
2:  xor eax, eax; ret

# a64_find_first_f64_lit(rdi=node_idx, rsi=out_bits_ptr) -> eax (1 if found non-zero f64 literal)
a64_find_first_f64_lit:
    cmp rdi, -1; je .Laffl_no
    push rbx; push r12
    mov rbx, rdi; shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    mov r12, rsi
    mov eax, dword ptr [rbx + NODE_OFF_KIND]
    cmp eax, NODE_FLOAT; je .Laffl_flt
    cmp eax, NODE_BLOCK; je .Laffl_list
    cmp eax, NODE_ASSIGN; je .Laffl_a
    cmp eax, NODE_LET;    je .Laffl_a
    cmp eax, NODE_UNARY;  je .Laffl_a
    cmp eax, NODE_BINARY; je .Laffl_ab
    jmp .Laffl_0
.Laffl_flt:
    mov rax, qword ptr [rbx + NODE_OFF_A]
    test rax, rax; jz .Laffl_0
    mov qword ptr [r12], rax
    mov eax, 1; pop r12; pop rbx; ret
.Laffl_a:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12; call a64_find_first_f64_lit
    pop r12; pop rbx; ret
.Laffl_ab:
    mov rdi, qword ptr [rbx + NODE_OFF_A]; mov rsi, r12; call a64_find_first_f64_lit
    test eax, eax; jnz .Laffl_1
    mov rdi, qword ptr [rbx + NODE_OFF_B]; mov rsi, r12; call a64_find_first_f64_lit
    pop r12; pop rbx; ret
.Laffl_list:
    mov rbx, qword ptr [rbx + NODE_OFF_A]
1:  cmp rbx, -1; je .Laffl_0
    mov rdi, rbx; mov rsi, r12; call a64_find_first_f64_lit
    test eax, eax; jnz .Laffl_1
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Laffl_1:
    mov eax, 1; pop r12; pop rbx; ret
.Laffl_0:
    xor eax, eax; pop r12; pop rbx; ret
.Laffl_no:
    xor eax, eax; ret

# a64_emit_unrolled_body(rdi=block_idx, esi=trip_count): emits body N times with hoisted d6 constant if pure FP!
a64_emit_unrolled_body:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13
    sub rsp, 24
    # [rsp+0]=bits, [rsp+8]=saved_on, [rsp+16]=saved_bits
    mov r12, rdi                            # block_idx
    mov ebx, esi                            # count
    mov rax, qword ptr [rip + a64_hoist_f64_on];   mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rip + a64_hoist_f64_bits]; mov qword ptr [rsp + 16], rax
    # Try hoisting a non-zero f64 literal into d6 if count >= 3 and body is a single pure f64 assign (budget <= 5 -> d6 free!)
    cmp ebx, 3; jl .Laeub_loop
    mov rax, r12; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Laeub_loop
    mov r13, qword ptr [rax + NODE_OFF_A]; cmp r13, -1; je .Laeub_loop
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Laeub_loop
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Laeub_loop
    mov edi, dword ptr [rax + NODE_OFF_SYM]; cmp edi, A64_MAX_VARS; jae .Laeub_loop
    mov rcx, qword ptr [rip + a64_var_loc]; cmp dword ptr [rcx + rdi * 4], 32; jl .Laeub_loop
    mov rdi, qword ptr [rax + NODE_OFF_A]; mov esi, 5; call a64_fexpr_pure
    test eax, eax; jz .Laeub_loop
    mov rdi, r12; lea rsi, [rsp + 0]; call a64_find_first_f64_lit
    test eax, eax; jz .Laeub_loop
    # Hoist [rsp+0] into d6!
    mov edi, 6; mov rsi, qword ptr [rsp + 0]; call a64_emit_fmov_imm
    mov qword ptr [rip + a64_hoist_f64_on], 1
    mov rax, qword ptr [rsp + 0]; mov qword ptr [rip + a64_hoist_f64_bits], rax
.Laeub_loop:
    test ebx, ebx; jz .Laeub_done
    mov rdi, r12; call a64_emit_block
    dec ebx; jmp .Laeub_loop
.Laeub_done:
    mov rax, qword ptr [rsp + 8];  mov qword ptr [rip + a64_hoist_f64_on], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rip + a64_hoist_f64_bits], rax
    add rsp, 24
    pop r13; pop r12; pop rbx; leave; ret

# a64_try_peel_div1(rdi=stmt_idx) -> rax (next_stmt_idx after consumed if+for_range, or -2 if not matched)
# Detects `if (cond) { v = e1; } else { v = 1.0; }; for (0..N) { body }` (N >= 2, pure f64 body):
# Threads the else branch (`v = 1.0`) through iteration 0 so `x / 1.0` folds to `x` (zero fdiv, IEEE-754 exact!),
# then emits the remaining N-1 unrolled iterations with hoisted constant in d6!
a64_try_peel_div1:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 88
    # [rsp+0..63]=false_offs[16], [rsp+64]=false_cnt, [rsp+72]=v_id, [rsp+80]=trip_cnt
    mov r12, rdi; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF; jne .Latpd_no
    mov r14, qword ptr [r12 + NODE_OFF_B]
    mov r15, qword ptr [r12 + NODE_OFF_C]
    cmp r14, -1; je .Latpd_no
    cmp r15, -1; je .Latpd_no
    # Next stmt must be an unrollable NODE_FOR_RANGE with trip_count >= 2
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r13, -1; je .Latpd_no
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FOR_RANGE; jne .Latpd_no
    mov rdi, rax; call a64_can_unroll_range
    cmp eax, 2; jl .Latpd_no
    mov dword ptr [rsp + 80], eax           # trip_count >= 2
    # Loop body must be a single statement (so v == 1.0 holds throughout iteration 0's RHS!)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_C]; cmp rax, -1; je .Latpd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latpd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latpd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Latpd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Latpd_no
    # Check else block is single `v = 1.0;` where v is an f64 register var
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latpd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latpd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Latpd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Latpd_no
    mov ebx, dword ptr [rax + NODE_OFF_SYM]
    cmp ebx, A64_MAX_VARS; jae .Latpd_no
    mov rcx, qword ptr [rip + a64_var_loc]; cmp dword ptr [rcx + rbx * 4], 32; jl .Latpd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latpd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Latpd_no
    movabs rcx, 0x3FF0000000000000          # 1.0
    cmp qword ptr [rax + NODE_OFF_A], rcx; jne .Latpd_no
    mov dword ptr [rsp + 72], ebx           # v_id

    # Emit: if (cond) { then; iter0; } else { v = 1.0; iter0_with_div1_fold; } + (N-1) hoisted unrolled iters!
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r13, rax                            # NODE_FOR_RANGE ptr
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp; lea rdx, [rsp + 64]
    call a64_emit_branch_false
    # then branch: original then + iteration 0
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_block
    mov rdi, qword ptr [r13 + NODE_OFF_C]; call a64_emit_block
    call a64_emit_b_ph; mov r14, rax        # b -> rest
    # Patch false branches to else
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]; jae 2f
    mov edi, dword ptr [rsp + rbx * 4]; mov esi, r15d; call a64_patch_b19
    inc rbx; jmp 1b
2:  # else branch: v = 1.0 + iteration 0 with a64_div1_var = v_id!
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_emit_block
    mov eax, dword ptr [rsp + 72]; mov dword ptr [rip + a64_div1_var], eax
    mov rdi, qword ptr [r13 + NODE_OFF_C]; call a64_emit_block
    mov qword ptr [rip + a64_div1_var], -1
    # Patch b -> rest
    mov edi, r14d; call a64_patch_b26_here
    # Emit remaining (N - 1) unrolled iterations with hoisted d6 constant!
    mov rdi, qword ptr [r13 + NODE_OFF_C]
    mov esi, dword ptr [rsp + 80]; dec esi
    call a64_emit_unrolled_body

    movsxd rax, dword ptr [r13 + NODE_OFF_NEXT]
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
.Latpd_no:
    mov rax, -2
    add rsp, 88
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret

# a64_same_simple_field(rdi=nA_idx, rsi=nB_idx) -> eax (1 if both are identical NODE_FIELD of same NODE_IDENT)
a64_same_simple_field:
    cmp rdi, -1; je .Lassf_no
    cmp rsi, -1; je .Lassf_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, rsi; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FIELD; jne .Lassf_no
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_FIELD; jne .Lassf_no
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp edx, dword ptr [rcx + NODE_OFF_EXTRA]; jne .Lassf_no
    mov r8, qword ptr [rax + NODE_OFF_A]; cmp r8, -1; je .Lassf_no
    mov r9, qword ptr [rcx + NODE_OFF_A]; cmp r9, -1; je .Lassf_no
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lassf_no
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lassf_no
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    cmp edx, dword ptr [r9 + NODE_OFF_SYM]; jne .Lassf_no
    mov eax, 1; ret
.Lassf_no:
    xor eax, eax; ret

# a64_try_peel_half_div(rdi=stmt_idx) -> rax (next_stmt_idx after consumed let+if+for_range, or -2)
# Detects `let v = X; if (v > 1.0) { v = v * 0.5; } else { v = 1.0; }; for (0..N) { v = ... X / v ... }`:
#   - On `then` (X > 1.0, v = X * 0.5): iteration 0 folds `X / v` -> `2.0` (IEEE-754 exact for all normal X > 1.0!)
#   - On `else` (v = 1.0): iteration 0 folds `X / v` -> `X` (IEEE-754 exact!)
#   - Remaining (N - 1) unrolled iterations execute with hoisted constant in d6!
a64_try_peel_half_div:
    push rbp; mov rbp, rsp
    push rbx; push r12; push r13; push r14; push r15
    sub rsp, 104
    # [rsp+0..63]=false_offs[16], [rsp+64]=false_cnt, [rsp+72]=v_id, [rsp+76]=X_id, [rsp+80]=trip_cnt, [rsp+88]=s0_ptr
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_LET; jne .Latphd_no
    mov qword ptr [rsp + 88], rax
    mov ebx, dword ptr [rax + NODE_OFF_SYM] # v_id
    cmp ebx, A64_MAX_VARS; jae .Latphd_no
    mov rcx, qword ptr [rip + a64_var_loc]; cmp dword ptr [rcx + rbx * 4], 32; jl .Latphd_no
    mov rdx, qword ptr [rax + NODE_OFF_A]; cmp rdx, -1; je .Latphd_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Latphd_no
    mov r8d, dword ptr [rdx + NODE_OFF_SYM] # X_id
    cmp r8d, ebx; je .Latphd_no
    cmp r8d, A64_MAX_VARS; jae .Latphd_no
    cmp dword ptr [rcx + r8 * 4], 32; jl .Latphd_no
    mov dword ptr [rsp + 72], ebx
    mov dword ptr [rsp + 76], r8d

    # S1 must be `if (v > 1.0) { v = v * 0.5; } else { v = 1.0; }`
    movsxd r12, dword ptr [rax + NODE_OFF_NEXT]; cmp r12, -1; je .Latphd_no
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF; jne .Latphd_no
    mov rax, qword ptr [r12 + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_AUX], TY_F64; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_GT; jne .Latphd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]; cmp rcx, -1; je .Latphd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Latphd_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Latphd_no
    mov rcx, qword ptr [rax + NODE_OFF_B]; cmp rcx, -1; je .Latphd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_FLOAT; jne .Latphd_no
    movabs rdx, 0x3FF0000000000000          # 1.0
    cmp qword ptr [rcx + NODE_OFF_A], rdx; jne .Latphd_no

    # Check then block is single `v = v * 0.5;`
    mov rax, qword ptr [r12 + NODE_OFF_B]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latphd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Latphd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_STAR; jne .Latphd_no
    mov rcx, qword ptr [rax + NODE_OFF_A]; cmp rcx, -1; je .Latphd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Latphd_no
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx; jne .Latphd_no
    mov rcx, qword ptr [rax + NODE_OFF_B]; cmp rcx, -1; je .Latphd_no
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_FLOAT; jne .Latphd_no
    movabs rdx, 0x3FE0000000000000          # 0.5
    cmp qword ptr [rcx + NODE_OFF_A], rdx; jne .Latphd_no

    # Check else block is single `v = 1.0;`
    mov rax, qword ptr [r12 + NODE_OFF_C]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latphd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_SYM], ebx; jne .Latphd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_FLOAT; jne .Latphd_no
    movabs rdx, 0x3FF0000000000000          # 1.0
    cmp qword ptr [rax + NODE_OFF_A], rdx; jne .Latphd_no

    # S2 must be an unrollable single-stmt NODE_FOR_RANGE (N >= 2)
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]; cmp r13, -1; je .Latphd_no
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_FOR_RANGE; jne .Latphd_no
    mov rdi, r13; call a64_can_unroll_range
    cmp eax, 2; jl .Latphd_no
    mov dword ptr [rsp + 80], eax
    mov rax, qword ptr [r13 + NODE_OFF_C]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK; jne .Latphd_no
    mov rax, qword ptr [rax + NODE_OFF_A]; cmp rax, -1; je .Latphd_no
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_NEXT], -1; jne .Latphd_no
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_ASSIGN; jne .Latphd_no

    # Emit S0 (`let v = X`), then peeled if/else + hoisted (N - 1) unrolled iterations!
    mov rdi, qword ptr [rsp + 88]
    sub rdi, qword ptr [rip + g_nodes]; shr rdi, NODE_SHIFT
    call a64_emit_stmt
    mov qword ptr [rsp + 64], 0
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp; lea rdx, [rsp + 64]
    call a64_emit_branch_false
    # then branch: v = v * 0.5 + iteration 0 with X / v -> 2.0!
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_emit_block
    mov eax, dword ptr [rsp + 76]; mov dword ptr [rip + a64_div2_num], eax
    mov eax, dword ptr [rsp + 72]; mov dword ptr [rip + a64_div2_den], eax
    mov rdi, qword ptr [r13 + NODE_OFF_C]; call a64_emit_block
    mov qword ptr [rip + a64_div2_num], -1
    mov qword ptr [rip + a64_div2_den], -1
    call a64_emit_b_ph; mov r14, rax
    # Patch false branches to else
    mov r15, qword ptr [rip + g_code_len]
    xor ebx, ebx
1:  cmp rbx, qword ptr [rsp + 64]; jae 2f
    mov edi, dword ptr [rsp + rbx * 4]; mov esi, r15d; call a64_patch_b19
    inc rbx; jmp 1b
2:  # else branch: v = 1.0 + iteration 0 with X / v -> X!
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call a64_emit_block
    mov eax, dword ptr [rsp + 72]; mov dword ptr [rip + a64_div1_var], eax
    mov rdi, qword ptr [r13 + NODE_OFF_C]; call a64_emit_block
    mov qword ptr [rip + a64_div1_var], -1
    mov edi, r14d; call a64_patch_b26_here
    # Emit remaining (N - 1) unrolled iterations with hoisted constant in d6!
    mov rdi, qword ptr [r13 + NODE_OFF_C]
    mov esi, dword ptr [rsp + 80]; dec esi
    call a64_emit_unrolled_body

    movsxd rax, dword ptr [r13 + NODE_OFF_NEXT]
    add rsp, 104
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
.Latphd_no:
    mov rax, -2
    add rsp, 104
    pop r15; pop r14; pop r13; pop r12; pop rbx; leave; ret
