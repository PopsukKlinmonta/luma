# compiler/backend/x86_64/modules/opt_range_facts.inc — Range facts, loop analysis & if-conversion
# cg_facts_reset(): forget every known variable range (start of a function)
cg_facts_reset:
    mov r8d, dword ptr [rip + cg_tracked_vars]
    test r8d, r8d
    jz 2f
    mov rdi, qword ptr [rip + cg_fact_lo]
    mov rsi, qword ptr [rip + cg_fact_hi]
    mov rax, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    xor ecx, ecx
1:  mov qword ptr [rdi + rcx * 8], rax
    mov qword ptr [rsi + rcx * 8], rdx
    inc ecx
    cmp ecx, r8d
    jb 1b
2:  mov qword ptr [rip + cg_fact_n], 0
    mov qword ptr [rip + cg_js_top], 0
    mov qword ptr [rip + cg_rax_end], -1
    mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
    jmp cg_bchk_clear

# cg_fact_ok(edi=var_id) -> eax = 1 if var is an i64 scalar whose range is tracked
cg_fact_ok:
    xor eax, eax
    cmp edi, CG_MAX_VARS
    jae 9f
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdi], 0
    jne 9f
    mov rcx, qword ptr [rip + cg_cur_vmeta]
    cmp dword ptr [rcx + rdi * 4], TY_I64
    sete al
9:  ret

# cg_fact_put(edi=var_id, rsi=lo, rdx=hi): record a range (undone by cg_fact_undo)
cg_fact_put:
    mov eax, edi
    cmp rax, qword ptr [rip + cg_rel_le_a]
    je 7f
    cmp rax, qword ptr [rip + cg_rel_le_b]
    jne 6f
7:  mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
6:  push rsi
    push rdx
    call cg_fact_ok
    pop rdx
    pop rsi
    test eax, eax
    jz 9f
    mov rax, qword ptr [rip + cg_fact_n]
    cmp rax, CG_FACT_CAP
    jae 8f
    lea r8, [rax + rax * 2]
    mov rcx, qword ptr [rip + cg_fact_log]
    lea r8, [rcx + r8 * 8]
    mov edi, edi
    mov qword ptr [r8], rdi
    mov r9, qword ptr [rip + cg_fact_lo]
    mov rcx, qword ptr [r9 + rdi * 8]
    mov qword ptr [r8 + 8], rcx
    mov qword ptr [r9 + rdi * 8], rsi
    mov r9, qword ptr [rip + cg_fact_hi]
    mov rcx, qword ptr [r9 + rdi * 8]
    mov qword ptr [r8 + 16], rcx
    mov qword ptr [r9 + rdi * 8], rdx
    inc rax
    mov qword ptr [rip + cg_fact_n], rax
9:  ret
8:  # Log full: forget the variable instead; an unknown range is sound in every scope
    mov edi, edi
    mov rax, 0x8000000000000000
    mov rcx, qword ptr [rip + cg_fact_lo]
    mov qword ptr [rcx + rdi * 8], rax
    not rax
    mov rcx, qword ptr [rip + cg_fact_hi]
    mov qword ptr [rcx + rdi * 8], rax
    ret

# cg_fact_kill(edi=var_id): the variable may now hold any value
cg_fact_kill:
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
# Assignments, including conditional moves, invalidate the old index check.
# A range refinement alone does not change the index.
cg_fact_assign:
    cmp edi, CG_MAX_VARS
    jae cg_fact_put
    lea rcx, [rip + cg_bchk_base]
    mov dword ptr [rcx + rdi * 4], 0
    jmp cg_fact_put

cg_bchk_clear:
    mov qword ptr [rip + cg_rax_copy_end], -1
    mov qword ptr [rip + cg_bchk_n], 0
    lea rdi, [rip + cg_bchk_base]
    mov esi, dword ptr [rip + cg_tracked_vars]
    shl esi, 2
    jmp mem_zero

cg_bchk_undo:
    mov rax, qword ptr [rip + cg_bchk_n]
    lea r8, [rip + cg_bchk_log]
    lea r9, [rip + cg_bchk_base]
1:  cmp rax, rdi
    jbe 2f
    dec rax
    mov ecx, dword ptr [r8 + rax * 8]
    mov edx, dword ptr [r8 + rax * 8 + 4]
    mov dword ptr [r9 + rcx * 4], edx
    jmp 1b
2:  mov qword ptr [rip + cg_bchk_n], rax
    ret

# cg_fact_narrow(edi=var_id, rsi=lo, rdx=hi): intersect the known range of var with [lo, hi]
cg_fact_narrow:
    cmp edi, CG_MAX_VARS
    jae 9f
    mov eax, edi
    mov rcx, qword ptr [rip + cg_fact_lo]
    cmp rsi, qword ptr [rcx + rax * 8]
    cmovl rsi, qword ptr [rcx + rax * 8]
    mov rcx, qword ptr [rip + cg_fact_hi]
    cmp rdx, qword ptr [rcx + rax * 8]
    cmovg rdx, qword ptr [rcx + rax * 8]
    jmp cg_fact_put
9:  ret

# cg_fact_undo(rdi=log mark): restore ranges recorded after the mark
cg_fact_undo:
    mov rax, qword ptr [rip + cg_fact_n]
    mov r9, qword ptr [rip + cg_fact_lo]
    mov r10, qword ptr [rip + cg_fact_hi]
1:  cmp rax, rdi
    jbe 2f
    dec rax
    lea r8, [rax + rax * 2]
    mov rcx, qword ptr [rip + cg_fact_log]
    lea r8, [rcx + r8 * 8]
    mov rcx, qword ptr [r8]
    mov rdx, qword ptr [r8 + 8]
    mov qword ptr [r9 + rcx * 8], rdx
    mov rdx, qword ptr [r8 + 16]
    mov qword ptr [r10 + rcx * 8], rdx
    jmp 1b
2:  mov qword ptr [rip + cg_fact_n], rax
    mov qword ptr [rip + cg_rel_le_a], -1
    mov qword ptr [rip + cg_rel_le_b], -1
    ret

# Assigned-variable frames: the scalars a statement may write, with a joined range for each.
# An if statement unions the ranges at the end of each branch that falls through; a loop
# forgets them at its head, because a later iteration may see any value written by the body.

# cg_js_add(edi=var_id, rsi=frame base): add the variable to the frame [base, top) once
cg_js_add:
    push rdi
    push rsi
    call cg_fact_ok
    pop rsi
    pop rdi
    test eax, eax
    jz 9f
    mov rax, qword ptr [rip + cg_js_top]
    mov rcx, qword ptr [rip + cg_js_var]
    mov rdx, rsi
1:  cmp rdx, rax
    jae 2f
    cmp dword ptr [rcx + rdx * 4], edi
    je 9f
    inc rdx
    jmp 1b
2:  cmp rax, CG_JS_CAP
    jae cg_fact_kill                        # no room: forget it before the statement instead
    mov dword ptr [rcx + rax * 4], edi
    mov rdx, 0x7FFFFFFFFFFFFFFF             # empty range until a path reaches the join
    mov rcx, qword ptr [rip + cg_js_lo]
    mov qword ptr [rcx + rax * 8], rdx
    not rdx
    mov rcx, qword ptr [rip + cg_js_hi]
    mov qword ptr [rcx + rax * 8], rdx
    inc rax
    mov qword ptr [rip + cg_js_top], rax
9:  ret

# cg_collect_asg(rdi=stmt idx, rsi=frame base): add every scalar the statement may assign
cg_collect_asg:
    push rbx
    push r12
    push r13
    mov r13, rsi
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;     je .Lca_block
    cmp eax, NODE_LET;       je .Lca_var
    cmp eax, NODE_ASSIGN;    je .Lca_var
    cmp eax, NODE_IF;        je .Lca_if
    cmp eax, NODE_WHILE;     je .Lca_b
    cmp eax, NODE_FOR;       je .Lca_for
    cmp eax, NODE_FOR_RANGE; je .Lca_loopvar
    cmp eax, NODE_FOR_EACH;  je .Lca_loopvar
    cmp eax, NODE_SWITCH;    je .Lca_switch
    cmp eax, NODE_MATCH;     je .Lca_switch
    cmp eax, NODE_CASE;      je .Lca_case
    cmp eax, NODE_TRY;       je .Lca_try
    mov edi, eax
    call cg_assert_known_no_asg
    jmp 9f
.Lca_block:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov rsi, r13
    call cg_collect_asg
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lca_var:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    jmp 9f
.Lca_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_collect_asg
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov rsi, r13
    call cg_collect_asg
    jmp .Lca_c
.Lca_loopvar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    jmp .Lca_c
.Lca_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_collect_asg
.Lca_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, r13
    call cg_collect_asg
    jmp 9f
.Lca_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_collect_asg
    jmp 9f
.Lca_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, r13
    call cg_js_add
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lca_c
    mov rdi, rbx; mov rsi, r13; call cg_collect_asg
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lca_case:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je .Lca_c
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 3f
    push rax; mov rsi, r13; call cg_js_add; pop rax
3:  movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lca_try:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1; je 4f
    mov rsi, r13; call cg_js_add
4:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call cg_collect_asg
    jmp .Lca_b
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_scan_bc(rdi=stmt idx) -> eax: bit 0 = a break, bit 1 = a continue for the enclosing loop
cg_scan_bc:
    push rbx
    push r12
    push r13
    xor r13d, r13d
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BREAK
    jne 1f
    mov r13d, 1
    jmp 9f
1:  cmp eax, NODE_CONTINUE
    jne 2f
    mov r13d, 2
    jmp 9f
2:  cmp eax, NODE_IF
    jne 4f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_scan_bc
    or r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
4:  cmp eax, NODE_SWITCH
    je 40f
    cmp eax, NODE_MATCH
    jne 6f
40: mov rbx, qword ptr [r12 + NODE_OFF_B]
7:  cmp rbx, -1; je 8f
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    mov rdi, qword ptr [rax + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    pop rax
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 7b
8:  mov rdi, qword ptr [r12 + NODE_OFF_C]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
6:  cmp eax, NODE_TRY
    jne 10f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_scan_bc
    or r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_scan_bc
    or r13d, eax
    jmp 9f
10: cmp eax, NODE_BLOCK
    jne 11f
    mov rbx, qword ptr [r12 + NODE_OFF_A]
5:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    call cg_scan_bc
    or r13d, eax
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 5b
11: # Nested loops catch their own break/continue; simple statements cannot contain them.
    cmp eax, NODE_LET;       je 9f
    cmp eax, NODE_ASSIGN;    je 9f
    cmp eax, NODE_WHILE;     je 9f
    cmp eax, NODE_FOR;       je 9f
    cmp eax, NODE_FOR_RANGE; je 9f
    cmp eax, NODE_FOR_EACH;  je 9f
    cmp eax, NODE_CASE;      je 9f
    mov edi, eax
    call cg_assert_known_no_asg
9:  mov eax, r13d
    pop r13
    pop r12
    pop rbx
    ret

# cg_assert_known_no_asg(edi=node_kind): verify edi is a known statement/expression kind
# with no scalar assignment (and no break/continue), else abort with an internal error (#224).
cg_assert_known_no_asg:
    cmp edi, NODE_RETURN;       je 1f
    cmp edi, NODE_EXPR_STMT;    je 1f
    cmp edi, NODE_BREAK;        je 1f
    cmp edi, NODE_CONTINUE;     je 1f
    cmp edi, NODE_INT;          je 1f
    cmp edi, NODE_STR;          je 1f
    cmp edi, NODE_BOOL;         je 1f
    cmp edi, NODE_IDENT;        je 1f
    cmp edi, NODE_UNARY;        je 1f
    cmp edi, NODE_BINARY;       je 1f
    cmp edi, NODE_CALL;         je 1f
    cmp edi, NODE_CAST;         je 1f
    cmp edi, NODE_INDEX;        je 1f
    cmp edi, NODE_INDEX_ASSIGN; je 1f
    cmp edi, NODE_LEN;          je 1f
    cmp edi, NODE_ARRAY_LIT;    je 1f
    cmp edi, NODE_FLOAT;        je 1f
    cmp edi, NODE_ENUM_VAL;     je 1f
    cmp edi, NODE_STRUCT_LIT;   je 1f
    cmp edi, NODE_FIELD;        je 1f
    cmp edi, NODE_FIELD_ASSIGN; je 1f
    cmp edi, NODE_FIELD_INIT;   je 1f
    cmp edi, NODE_NULL;         je 1f
    cmp edi, NODE_OPT_WRAP;     je 1f
    cmp edi, NODE_COALESCE;     je 1f
    cmp edi, NODE_RES_OK;       je 1f
    cmp edi, NODE_RES_ERR;      je 1f
    cmp edi, NODE_TRY_OP;       je 1f
    cmp edi, NODE_OPT_UNWRAP;   je 1f
    cmp edi, NODE_METHOD;       je 1f
    cmp edi, NODE_CLOSURE;      je 1f
    cmp edi, NODE_CALL_IND;     je 1f
    cmp edi, NODE_CAP_LOAD;     je 1f
    cmp edi, NODE_AWAIT;        je 1f
    cmp edi, NODE_SLICE_EXPR;   je 1f
    jmp cg_ice_unknown_node
1:  ret

# cg_ice_unknown_node(edi=node_kind): abort with internal compiler error printing unknown AST node kind (#224).
cg_ice_unknown_node:
    mov ebx, edi
    and rsp, -16
    mov edi, STDERR_FD
    lea rsi, [rip + .Lorf_ice_msg]
    call write_cstr
    mov edi, STDERR_FD
    mov esi, ebx
    call write_u64
    mov edi, STDERR_FD
    lea rsi, [rip + .Lorf_ice_nl]
    call write_cstr
    mov edi, 1
    call sys_exit
SEC_RODATA
.Lorf_ice_msg: .asciz "internal compiler error: unknown AST node kind "
.Lorf_ice_nl:  .asciz "\n"
SEC_TEXT

# cg_sink_pick(rdi=while node ptr) -> rax = idx of the next to last body statement `v = e` when the
# loop is a top-level statement of the function without break or continue, the last statement
# assigns another variable without reading v, e does not read that variable, the condition does
# not read v and nothing after the loop mentions v; else -1
cg_sink_pick:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r15, -1
    cmp qword ptr [rip + cg_loop_depth], 0
    jne 9f
    cmp qword ptr [rip + cg_inl_active], 0
    jne 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1
    je 9f
    call cg_scan_bc
    test eax, eax
    jnz 9f
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BLOCK
    jne 9f
    mov rbx, qword ptr [rax + NODE_OFF_A]   # find the last two statements
    cmp rbx, -1
    je 9f
1:  mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rax + NODE_OFF_NEXT]
    cmp rcx, -1
    je 9f
    mov rdx, rcx
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_NEXT], -1
    je 2f
    mov rbx, rcx
    jmp 1b
2:  mov r13, rax                            # d = v = e
    mov r14, rdx                            # t
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    cmp edi, dword ptr [r14 + NODE_OFF_SYM]
    je 9f
    call cg_var_type
    cmp eax, TY_I64
    jne 9f
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    mov esi, dword ptr [r14 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    # The loop must be a top-level statement; the ones after it must not mention v
    mov rax, qword ptr [rip + cg_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rax, qword ptr [rax + NODE_OFF_B]
    cmp rax, -1
    je 9f
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]
3:  cmp r14, -1
    je 9f
    mov rax, r14
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    cmp rax, r12
    jne 3b
4:  cmp r14, -1
    je 5f
    mov rdi, r14
    mov esi, dword ptr [r13 + NODE_OFF_SYM]
    call cg_mentions
    test eax, eax
    jnz 9f
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    jmp 4b
5:  mov r15, r13
    sub r15, qword ptr [rip + g_nodes]
    shr r15, NODE_SHIFT
9:  mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_mentions(rdi=node idx, esi=var id) -> eax = 1 when the subtree may read or write the variable
cg_mentions:
    push rbx
    push r12
    push r13
    mov r13d, esi
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r12 + NODE_OFF_KIND]
    cmp ecx, NODE_INT;          je 9f
    cmp ecx, NODE_STR;          je 9f
    cmp ecx, NODE_BOOL;         je 9f
    cmp ecx, NODE_BREAK;        je 9f
    cmp ecx, NODE_CONTINUE;     je 9f
    cmp ecx, NODE_LEN;          je .Lmn_sym
    cmp ecx, NODE_IDENT;        je .Lmn_sym
    cmp ecx, NODE_BLOCK;        je .Lmn_list
    cmp ecx, NODE_CALL;         je .Lmn_list
    cmp ecx, NODE_ARRAY_LIT;    je .Lmn_list
    cmp ecx, NODE_UNARY;        je .Lmn_a
    cmp ecx, NODE_CAST;         je .Lmn_a
    cmp ecx, NODE_RETURN;       je .Lmn_a
    cmp ecx, NODE_EXPR_STMT;    je .Lmn_a
    cmp ecx, NODE_INDEX;        je .Lmn_sym_a
    cmp ecx, NODE_BINARY;       je .Lmn_ab
    cmp ecx, NODE_INDEX_ASSIGN; je .Lmn_sym_ab
    cmp ecx, NODE_WHILE;        je .Lmn_ab
    cmp ecx, NODE_IF;           je .Lmn_abc
    cmp ecx, NODE_SLICE_EXPR;   je .Lmn_abc
    cmp ecx, NODE_FOR;          je .Lmn_abcd
    cmp ecx, NODE_LET;          je .Lmn_sym_a
    cmp ecx, NODE_ASSIGN;       je .Lmn_sym_a
    cmp ecx, NODE_FOR_RANGE;    je .Lmn_sym_abc
    cmp ecx, NODE_FOR_EACH;     je .Lmn_sym_ac
    jmp 8f
.Lmn_sym_ab:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    jmp .Lmn_ab
.Lmn_sym:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    jmp 9f
.Lmn_list:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lmn_sym_a:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
.Lmn_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    jmp 7f
.Lmn_sym_ac:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    jmp 7f
.Lmn_sym_abc:
    cmp dword ptr [r12 + NODE_OFF_SYM], r13d
    je 8f
    jmp .Lmn_abc
.Lmn_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
.Lmn_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
.Lmn_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_mentions
    test eax, eax
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
7:  mov esi, r13d
    call cg_mentions
    jmp 9f
8:  mov eax, 1
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_expr_safe(rdi=expr idx) -> eax = 1 when the expression can neither trap nor have an effect
# with the current facts: variables, constants, comparisons, bitwise and/or/xor, i64 + - * that
# are proven to fit, and i64 / % by a divisor that is at least 1
cg_expr_safe:
    push rbx
    push r12
    xor eax, eax
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [r12 + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 8f
    cmp ecx, NODE_BOOL
    je 8f
    cmp ecx, NODE_IDENT
    je .Les_ident
    cmp ecx, NODE_BINARY
    jne 9f
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_safe
    test eax, eax
    jz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_safe
    test eax, eax
    jz 9f
    cmp ebx, TOK_EQ
    jb 1f
    cmp ebx, TOK_GE
    jbe 8f
1:  xor eax, eax
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jne 9f
    cmp ebx, TOK_AMP;     je 8f
    cmp ebx, TOK_PIPE;    je 8f
    cmp ebx, TOK_CARET;   je 8f
    cmp ebx, TOK_SLASH;   je 2f
    cmp ebx, TOK_PERCENT; je 2f
    cmp ebx, TOK_PLUS;    je 3f
    cmp ebx, TOK_MINUS;   je 3f
    cmp ebx, TOK_STAR;    jne 9f
3:  mov rdi, r12
    call cg_bin_range
    jmp 9f
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    cmp rax, 1
    setge al
    movzx eax, al
    jmp 9f
.Les_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    cmp eax, TY_I64
    je 8f
    cmp eax, TY_BOOL
    je 8f
    xor eax, eax
    jmp 9f
8:  mov eax, 1
9:  pop r12
    pop rbx
    ret

# cg_js_union(rdi=frame base): widen each entry by its variable's current range
cg_js_union:
    mov rax, qword ptr [rip + cg_js_top]
    mov r8, qword ptr [rip + cg_js_var]
    mov r9, qword ptr [rip + cg_js_lo]
    mov r10, qword ptr [rip + cg_js_hi]
    mov r11, qword ptr [rip + cg_fact_lo]
    mov rsi, qword ptr [rip + cg_fact_hi]
1:  cmp rdi, rax
    jae 9f
    mov ecx, dword ptr [r8 + rdi * 4]
    mov rdx, qword ptr [r11 + rcx * 8]
    cmp rdx, qword ptr [r9 + rdi * 8]
    jge 2f
    mov qword ptr [r9 + rdi * 8], rdx
2:  mov rdx, qword ptr [rsi + rcx * 8]
    cmp rdx, qword ptr [r10 + rdi * 8]
    jle 3f
    mov qword ptr [r10 + rdi * 8], rdx
3:  inc rdi
    jmp 1b
9:  ret

# cg_js_apply(rdi=frame base): give each variable its joined range, then pop the frame
cg_js_apply:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rdi
1:  cmp rbx, qword ptr [rip + cg_js_top]
    jae 3f
    mov rax, qword ptr [rip + cg_js_lo]
    mov rsi, qword ptr [rax + rbx * 8]
    mov rax, qword ptr [rip + cg_js_hi]
    mov rdx, qword ptr [rax + rbx * 8]
    cmp rsi, rdx
    jg 2f                                   # no path reaches the join
    mov rax, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rax + rbx * 4]
    call cg_fact_put
2:  inc rbx
    jmp 1b
3:  mov qword ptr [rip + cg_js_top], r12
    pop r12
    pop rbx
    ret

# cg_js_forget(rdi=frame base): every variable in the frame may hold any value
cg_js_forget:
    push rbx
    mov rbx, rdi
1:  cmp rbx, qword ptr [rip + cg_js_top]
    jae 2f
    mov rax, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rax + rbx * 4]
    call cg_fact_kill
    inc rbx
    jmp 1b
2:  pop rbx
    ret

# cg_loop_enter(rdi=loop node ptr) -> rax = frame base | cg_scan_bc bits << 32
# Pushes the loop's assigned-variable frame and sets the ranges that hold at the loop head.
cg_loop_enter:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov rbx, qword ptr [rip + cg_js_top]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE
    jne 1f
    mov r13, qword ptr [r12 + NODE_OFF_B]
    jmp 3f
1:  cmp eax, NODE_FOR
    jne 2f
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, rbx
    call cg_collect_asg
    mov r13, qword ptr [r12 + NODE_OFF_D]
    jmp 3f
2:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, rbx
    call cg_js_add
    mov r13, qword ptr [r12 + NODE_OFF_C]
3:  mov rdi, r13
    mov rsi, rbx
    call cg_collect_asg
    # Invalidate proven-in-bounds facts for every variable modified in this loop
    mov ecx, ebx
    mov r8, qword ptr [rip + cg_js_var]
    lea r9, [rip + cg_bchk_base]
31: cmp rcx, qword ptr [rip + cg_js_top]
    jae 32f
    mov eax, dword ptr [r8 + rcx * 4]
    cmp eax, CG_MAX_VARS
    jae 33f
    mov dword ptr [r9 + rax * 4], 0
33: inc rcx
    jmp 31b
32: mov rdi, r13
    call cg_scan_bc
    shl rax, 32
    or rbx, rax
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_WHILE
    je 4f
    cmp eax, NODE_FOR
    je 5f
    # Range loops have no explicit step node. Forget the iterator and
    # find a fixed point for the loop-carried scalars in the body.
    cmp eax, NODE_FOR_RANGE; jne 8f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_PAR_LOOP; jnz 8f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 8f
    # A call may write through a pointer that escaped from this function.
    cmp qword ptr [rip + cg_has_addr], 0
    jne 8f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_fact_kill
    mov rdx, -1
    mov rcx, -1
    jmp 7f
8:  mov edi, ebx
    call cg_js_forget
    jmp 6f
5:  mov rdx, qword ptr [r12 + NODE_OFF_C]
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    jmp 7f
4:  mov rdx, -1
    mov rcx, qword ptr [r12 + NODE_OFF_A]
7:  mov edi, ebx
    mov rsi, r13
    call cg_loop_fix
6:  mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

# cg_loop_fix(rdi=frame base, rsi=body, rdx=step statement or -1, rcx=cond or -1): give each
# variable the loop assigns a range that holds at every iteration.
cg_loop_fix:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rcx                                # [rsp] = loop cond node idx (-1 if none)
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rax, qword ptr [rip + cg_js_top]
    sub rax, rbx
    jz .Llf_ret
    add rax, qword ptr [rip + cg_fact_n]
    cmp rax, CG_FACT_CAP
    jae .Llf_forget
    # One undo entry per variable; later rounds write the ranges in place
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    mov rax, qword ptr [rip + cg_js_var]
    mov edi, dword ptr [rax + r14 * 4]
    mov rax, qword ptr [rip + cg_fact_lo]
    mov rsi, qword ptr [rax + rdi * 8]
    mov rax, qword ptr [rip + cg_fact_hi]
    mov rdx, qword ptr [rax + rdi * 8]
    call cg_fact_put
    inc r14
    jmp 1b
2:  xor r15d, r15d                          # round
.Llf_round:
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    mov rax, qword ptr [rip + cg_js_var]
    mov ecx, dword ptr [rax + r14 * 4]
    mov rax, qword ptr [rip + cg_fact_lo]
    mov rdx, qword ptr [rax + rcx * 8]
    mov rax, qword ptr [rip + cg_js_lo]
    mov qword ptr [rax + r14 * 8], rdx
    mov rax, qword ptr [rip + cg_fact_hi]
    mov rdx, qword ptr [rax + rcx * 8]
    mov rax, qword ptr [rip + cg_js_hi]
    mov qword ptr [rax + r14 * 8], rdx
    inc r14
    jmp 1b
2:  push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [rsp + 8]            # loop cond
    cmp rdi, -1
    je 21f
    xor esi, esi
    call cg_fact_cond
21: mov rdi, r12
    mov rsi, rbx
    call cg_fix_walk
    mov rdi, r13
    mov rsi, rbx
    call cg_fix_walk
    pop rdi
    call cg_fact_undo
    xor r8d, r8d                            # changed
    mov r14, rbx
1:  cmp r14, qword ptr [rip + cg_js_top]
    jae 2f
    mov rax, qword ptr [rip + cg_js_var]
    mov ecx, dword ptr [rax + r14 * 4]
    mov rax, qword ptr [rip + cg_js_lo]
    mov rsi, qword ptr [rax + r14 * 8]
    mov rax, qword ptr [rip + cg_js_hi]
    mov rdx, qword ptr [rax + r14 * 8]
    mov r9, qword ptr [rip + cg_fact_lo]
    mov r10, qword ptr [rip + cg_fact_hi]
    cmp rsi, qword ptr [r9 + rcx * 8]
    je 3f
    mov r8d, 1
    cmp r15, 2
    jb 3f
    mov rsi, 0x8000000000000000
3:  cmp rdx, qword ptr [r10 + rcx * 8]
    je 4f
    mov r8d, 1
    cmp r15, 2
    jb 4f
    mov rdx, 0x7FFFFFFFFFFFFFFF
4:  mov qword ptr [r9 + rcx * 8], rsi
    mov qword ptr [r10 + rcx * 8], rdx
    inc r14
    jmp 1b
2:  test r8d, r8d
    jz .Llf_ret
    inc r15
    cmp r15, 5
    jb .Llf_round
.Llf_forget:
    mov rdi, rbx
    call cg_js_forget
.Llf_ret:
    pop rcx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_fix_walk(rdi=stmt idx, rsi=frame base): widen the frame's ranges (cg_js_lo/hi) by every value
# the statement may store, mirroring cg_collect_asg
cg_fix_walk:
    push rbx
    push r12
    push r13
    mov r13, rsi
    cmp rdi, -1
    je 9f
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    cmp eax, NODE_BLOCK;     je .Lfw_block
    cmp eax, NODE_LET;       je .Lfw_var
    cmp eax, NODE_ASSIGN;    je .Lfw_var
    cmp eax, NODE_IF;        je .Lfw_if
    cmp eax, NODE_WHILE;     je .Lfw_b
    cmp eax, NODE_FOR;       je .Lfw_for
    cmp eax, NODE_FOR_RANGE; je .Lfw_loopvar
    cmp eax, NODE_FOR_EACH;  je .Lfw_loopvar
    cmp eax, NODE_SWITCH;    je .Lfw_switch
    cmp eax, NODE_MATCH;     je .Lfw_switch
    cmp eax, NODE_CASE;      je .Lfw_case
    cmp eax, NODE_TRY;       je .Lfw_try
    mov edi, eax
    call cg_assert_known_no_asg
    jmp 9f
.Lfw_block:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1
    je 9f
    mov rdi, rbx
    mov rsi, r13
    call cg_fix_walk
    shl rbx, NODE_SHIFT
    add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lfw_var:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    mov rsi, rax
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    push rdi
    push rsi
    push rdx
    call .Lfw_join
    pop rdx
    pop rsi
    pop rdi
    # Immutable const local inside loop body: propagate its range within this round
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_LET
    jne 9f
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT
    jnz 9f
    call cg_fact_put
    jmp 9f
.Lfw_for:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call cg_fix_walk
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    mov rsi, r13
    call cg_fix_walk
    jmp .Lfw_c
.Lfw_loopvar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    jmp .Lfw_c
.Lfw_switch:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lfw_c
    mov rdi, rbx; mov rsi, r13; call cg_fix_walk
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rbx + NODE_OFF_NEXT]
    jmp 1b
.Lfw_case:
    mov rbx, qword ptr [r12 + NODE_OFF_B]
2:  cmp rbx, -1; je .Lfw_c
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, -1; je 3f
    push rax
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
    pop rax
3:  movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b
.Lfw_try:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, -1; je 4f
    mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    call .Lfw_join
4:  mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call cg_fix_walk
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call cg_fix_walk
    jmp 9f
.Lfw_if:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_fix_walk
.Lfw_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    mov rsi, r13
    call cg_fix_walk
    jmp 9f
.Lfw_b:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov rsi, r13
    call cg_fix_walk
9:  pop r13
    pop r12
    pop rbx
    ret
# edi = var, rsi = lo, rdx = hi, r13 = frame base: widen the var's entry
.Lfw_join:
    mov rax, qword ptr [rip + cg_js_top]
    mov rcx, qword ptr [rip + cg_js_var]
    mov r8, r13
1:  cmp r8, rax
    jae 9f
    cmp dword ptr [rcx + r8 * 4], edi
    je 2f
    inc r8
    jmp 1b
2:  mov rcx, qword ptr [rip + cg_js_lo]
    cmp rsi, qword ptr [rcx + r8 * 8]
    jge 3f
    mov qword ptr [rcx + r8 * 8], rsi
3:  mov rcx, qword ptr [rip + cg_js_hi]
    cmp rdx, qword ptr [rcx + r8 * 8]
    jle 9f
    mov qword ptr [rcx + r8 * 8], rdx
9:  ret

# cg_loop_leave(rdi=loop node ptr, rsi=cg_loop_enter result): ranges after the loop, pop the frame
cg_loop_leave:
    push rbx
    push r12
    mov r12, rdi
    mov rbx, rsi
    bt rbx, 32
    jc 2f
    # Without a break the loop ends only when its condition fails
    mov eax, dword ptr [r12 + NODE_OFF_KIND]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp eax, NODE_WHILE
    je 1f
    cmp eax, NODE_FOR
    jne 3f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  mov esi, 1
    call cg_fact_cond
    jmp 3f
2:  mov edi, ebx
    call cg_js_forget
3:  mov eax, ebx
    mov qword ptr [rip + cg_js_top], rax
    pop r12
    pop rbx
    ret

# cg_range_arith(edi=op, r8=lo1, r9=hi1, r10=lo2, r11=hi2) -> eax = 1 if `x op y` can never
# overflow i64, with the result range in rsi (lo) and rdx (hi)
cg_range_arith:
    cmp edi, TOK_PLUS
    je .Lra_add
    cmp edi, TOK_MINUS
    je .Lra_sub
    cmp edi, TOK_STAR
    je .Lra_mul
    jmp .Lra_no
.Lra_add:
    mov rsi, r8
    add rsi, r10
    jo .Lra_no
    mov rdx, r9
    add rdx, r11
    jo .Lra_no
    jmp .Lra_yes
.Lra_sub:
    mov rsi, r8
    sub rsi, r11
    jo .Lra_no
    mov rdx, r9
    sub rdx, r10
    jo .Lra_no
    jmp .Lra_yes
.Lra_mul:
    mov rsi, r8
    imul rsi, r10
    jo .Lra_no
    mov rdx, rsi
    mov rax, r8
    imul rax, r11
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
    mov rax, r9
    imul rax, r10
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
    mov rax, r9
    imul rax, r11
    jo .Lra_no
    cmp rax, rsi; cmovl rsi, rax
    cmp rax, rdx; cmovg rdx, rax
.Lra_yes:
    mov eax, 1
    ret
.Lra_no:
    xor eax, eax
    ret

# cg_expr_range(rdi=node_idx) -> rax = lo, rdx = hi (i64.MIN..i64.MAX when unknown)
cg_expr_range:
    mov rax, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je .Ler_int
    push rdi
    cmp ecx, NODE_IDENT
    je .Ler_ident
    cmp ecx, NODE_LEN
    je .Ler_len
    cmp ecx, NODE_CAST
    je .Ler_cast
    cmp ecx, NODE_BINARY
    je .Ler_bin
.Ler_clamp_ty:
    pop rdi
    mov ecx, dword ptr [rdi + NODE_OFF_TYPE]
    cmp ecx, TY_I8; jb 9f
    cmp ecx, TY_U32; ja 9f
    lea r8, [rip + g_ty_min]
    mov r9, qword ptr [r8 + rcx * 8]
    lea r8, [rip + g_ty_max]
    mov r10, qword ptr [r8 + rcx * 8]
    cmp r9, rdx; jg 9f
    cmp r10, rax; jl 9f
    cmp rax, r9; jge 1f
    mov rax, r9
1:  cmp rdx, r10; jle 9f
    mov rdx, r10
9:  ret
.Ler_cast:
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TY_I64
    jne .Ler_clamp_ty
    mov ecx, dword ptr [rdi + NODE_OFF_AUX]
    cmp ecx, TY_I64
    jne 2f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    pop rcx
    jmp cg_expr_range
2:  cmp ecx, TY_I8; jb .Ler_clamp_ty
    cmp ecx, TY_U32; ja .Ler_clamp_ty
    lea r8, [rip + g_ty_min]
    mov rax, qword ptr [r8 + rcx * 8]
    lea r8, [rip + g_ty_max]
    mov rdx, qword ptr [r8 + rcx * 8]
    pop rdi
    ret
.Ler_len:
    mov eax, dword ptr [rdi + NODE_OFF_AUX]
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE
    jb 1f
    shr eax, 16
    mov edx, eax
    pop rdi
    ret
1:  xor eax, eax
    mov rdx, 0x0FFFFFFFFFFFFFFF
    pop rdi
    ret
.Ler_int:
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9b
    mov rax, qword ptr [rdi + NODE_OFF_A]
    mov rdx, rax
    ret
.Ler_ident:
    push rax
    push rdx
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    push rdi
    call cg_fact_ok
    pop rdi
    pop rdx
    mov ecx, eax
    pop rax
    test ecx, ecx
    jz .Ler_clamp_ty
    mov rcx, qword ptr [rip + cg_fact_lo]
    mov rax, qword ptr [rcx + rdi * 8]
    mov rcx, qword ptr [rip + cg_fact_hi]
    mov rdx, qword ptr [rcx + rdi * 8]
    jmp .Ler_clamp_ty
.Ler_bin:
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64
    jne .Ler_clamp_ty
    push rdi
    call cg_bin_range
    pop rdi
    test eax, eax
    jz 1f
    mov rax, rsi
    jmp .Ler_clamp_ty
1:  call cg_trap_range
    jmp .Ler_clamp_ty

# cg_trap_range(rdi=i64 binary node ptr, r8=lo_A, r9=hi_A, r10=lo_B, r11=hi_B) -> rax = lo, rdx = hi
# Uses operand bounds already computed by cg_bin_range (avoids O(2^N) re-traversal on deep trees!).
cg_trap_range:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, r8
    mov r13, r9
    mov r14, r10
    mov r15, r11
    mov r8, 0x8000000000000000
    mov r9, 0x7FFFFFFFFFFFFFFF
    mov ecx, dword ptr [rbx + NODE_OFF_EXTRA]
    cmp ecx, TOK_PLUS;    je .Ltr_add
    cmp ecx, TOK_MINUS;   je .Ltr_sub
    cmp ecx, TOK_SLASH;   je .Ltr_div
    cmp ecx, TOK_PERCENT; je .Ltr_mod
    cmp ecx, TOK_AMP;     je .Ltr_and
    cmp ecx, TOK_SHR;     je .Ltr_shr
    cmp ecx, TOK_CARET;   je .Ltr_bitor
    cmp ecx, TOK_PIPE;    je .Ltr_bitor
    cmp ecx, TOK_STAR;    je .Ltr_mul
.Ltr_sq:
    mov rdi, rbx
    call cg_is_square
    test eax, eax
    jz .Ltr_none
    xor eax, eax
    mov rdx, r9
    jmp .Ltr_ret
.Ltr_none:
    mov rax, r8
    mov rdx, r9
    jmp .Ltr_ret
.Ltr_add:
    # Saturate the bounds: an overflowing sum never completes
    mov rax, r12
    add rax, r14
    cmovo rax, r8
    mov rdx, r13
    add rdx, r15
    cmovo rdx, r9
    jmp .Ltr_ret
.Ltr_sub:
    mov rax, r12
    sub rax, r15
    cmovo rax, r8
    mov rdx, r13
    sub rdx, r14
    cmovo rdx, r9
    jmp .Ltr_ret
.Ltr_mul:
    # x * c with a constant c >= 1: a product that completes is a multiple of c inside i64
    cmp r14, r15
    jne 1f
    cmp r14, 1
    jl .Ltr_sq
    mov r10, r14
    jmp 2f
1:  cmp r12, r13
    jne .Ltr_sq
    cmp r12, 1
    jl .Ltr_sq
    mov r10, r12
    mov r12, r14
    mov r13, r15
2:  mov rax, r8; cqo; idiv r10; imul rax, r10
    mov r11, rax                            # lowest multiple of c
    mov rax, r9; cqo; idiv r10; imul rax, r10
    mov rdi, rax                            # highest multiple of c
    mov rax, r12
    imul rax, r10
    jno 3f
    mov rax, r11
    test r12, r12
    cmovns rax, rdi
3:  mov rsi, rax
    mov rdx, r13
    imul rdx, r10
    jno 4f
    mov rdx, rdi
    test r13, r13
    cmovle rdx, r11
4:  mov rax, rsi
    jmp .Ltr_ret
.Ltr_div:
    # An unreachable branch or empty loop can give an inverted interval
    # such as [1, 0]. Only divide by endpoints of a nonempty positive range.
    cmp r14, 1
    jl .Ltr_none
    cmp r15, r14
    jl .Ltr_none                            # no value at all: code that never runs
    mov rax, r12; cqo; idiv r14; mov r10, rax
    mov rax, r12; cqo; idiv r15
    cmp rax, r10; cmovg rax, r10
    mov r10, rax
    mov rax, r13; cqo; idiv r14; mov r11, rax
    mov rax, r13; cqo; idiv r15
    cmp rax, r11; cmovl rax, r11
    mov rdx, rax
    mov rax, r10
    jmp .Ltr_ret
.Ltr_mod:
    # Divisor in [lo2, hi2] with lo2 >= 1: |x % y| < hi2, with the sign of x
    cmp r14, 1
    jl .Ltr_none
    lea rdx, [r15 - 1]
    mov rax, rdx
    neg rax
    cmp r12, rax; cmovg rax, r12
    cmp r13, rdx; cmovl rdx, r13
    xor ecx, ecx
    test r12, r12; cmovns rax, rcx
    test r13, r13; cmovle rdx, rcx
    jmp .Ltr_ret
.Ltr_and:
    # A nonnegative operand bounds the result to [0, its maximum]
    test r12, r12
    js 1f
    test r14, r14
    js 2f
    cmp r13, r15; cmovg r13, r15
    jmp 2f
1:  test r14, r14
    js .Ltr_none
    mov r13, r15
2:  xor eax, eax
    mov rdx, r13
    jmp .Ltr_ret
.Ltr_shr:
    cmp r14, r15; jne .Ltr_none
    cmp r14, 0; jl .Ltr_none
    cmp r14, 63; ja .Ltr_none
    mov ecx, r14d
    mov rax, r12; sar rax, cl
    mov rdx, r13; sar rdx, cl
    jmp .Ltr_ret
.Ltr_bitor:
    test r12, r12; js .Ltr_none
    test r14, r14; js .Ltr_none
    mov rax, r13
    or rax, r15
    test rax, rax; jz 1f
    bsr rcx, rax
    cmp ecx, 62; jae .Ltr_none
    mov rdx, 2
    shl rdx, cl
    dec rdx
    xor eax, eax
    jmp .Ltr_ret
1:  xor eax, eax
    xor edx, edx
.Ltr_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_bin_range(rdi=i64 binary node ptr) -> eax = 1 if it cannot overflow; rsi/rdx = result range
cg_bin_range:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    inc dword ptr [rip + cg_bin_depth]
    cmp dword ptr [rip + cg_bin_depth], CG_RANGE_DEPTH_MAX
    ja .Lbr_deep
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    call cg_expr_range
    mov r12, rax
    mov r13, rdx
    mov rdi, qword ptr [rbx + NODE_OFF_B]
    call cg_expr_range
    mov r14, rax
    mov r15, rdx
    mov edi, dword ptr [rbx + NODE_OFF_EXTRA]
    mov r8, r12
    mov r9, r13
    mov r10, r14
    mov r11, r15
    call cg_range_arith
    test eax, eax
    jnz 20f
    mov r8, r12
    mov r9, r13
    mov r10, r14
    mov r11, r15
    jmp 1f
20: # If `b - a` and `a <= b` is currently proven, clamp lo >= 0
    cmp dword ptr [rbx + NODE_OFF_EXTRA], TOK_MINUS
    jne 2f
    mov rax, qword ptr [rbx + NODE_OFF_A]
    mov rcx, qword ptr [rbx + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 2f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne 2f
    mov r8d, dword ptr [rcx + NODE_OFF_SYM]
    cmp r8, qword ptr [rip + cg_rel_le_a]; jne 2f
    mov r8d, dword ptr [rax + NODE_OFF_SYM]
    cmp r8, qword ptr [rip + cg_rel_le_b]; jne 2f
    xor ecx, ecx
    test rsi, rsi
    cmovs rsi, rcx
2:  mov rdi, rbx
    call cg_is_square
    test eax, eax
    mov eax, 1
    jz 1f
    xor ecx, ecx
    test rsi, rsi
    cmovs rsi, rcx
1:  dec dword ptr [rip + cg_bin_depth]
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.Lbr_deep:
    # Nothing is known below this depth. Without a limit, a sum of n terms takes n * n steps.
    mov r8, 0x8000000000000000
    mov r9, 0x7FFFFFFFFFFFFFFF
    mov r10, r8
    mov r11, r9
    mov rsi, r8
    mov rdx, r9
    xor eax, eax
    jmp 1b

# cg_try_lea(rsi=disp32) -> eax = 1 after emitting `lea rax, [reg + disp]` for the i64 node in
# r12 (`reg + c` or `reg - c`) when it is proven not to overflow
cg_try_lea:
    call cg_lea_operand
    test eax, eax; jz 9f
    call cg_rax_lea
    mov eax, 1
9:  ret

# cg_lea_operand(r12=add/sub node, rsi=signed displacement) -> eax=1,
# edi=base hardware register and rsi=disp32 if LEA preserves checked semantics.
cg_lea_operand:
    xor eax, eax
    test rsi, rsi
    jz 9f
    movsxd rax, esi
    cmp rax, rsi
    mov eax, 0
    jne 9f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64
    jne 9f
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    push rbx
    push r13
    mov rbx, rsi
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    xor eax, eax
    test r13d, r13d
    js 8f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 7f
    mov rdi, r12
    call cg_bin_range
    test eax, eax
    jz 8f
7:  lea rcx, [rip + .Lreg_hw]
    movzx edi, byte ptr [rcx + r13]
    mov rsi, rbx
    mov eax, 1
8:  pop r13
    pop rbx
9:  ret

# cg_spec_ok(rdi=expr idx) -> eax = 1 when the expression may run on a path where it is not
# wanted: no calls, memory or division that can fault, its traps can be guarded, and it is small
cg_spec_ok:
    xor eax, eax
    cmp rdi, -1
    je 9f
    dec qword ptr [rip + cg_spec_budget]
    js 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_INT
    je 8f
    cmp ecx, NODE_BOOL
    je 8f
    cmp ecx, NODE_IDENT
    je .Lso_ident
    cmp ecx, NODE_UNARY
    je .Lso_unary
    cmp ecx, NODE_BINARY
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_SLASH
    je .Lso_div
    cmp ecx, TOK_PERCENT
    je .Lso_div
    cmp ecx, TOK_PLUS
    jb 9f
    cmp ecx, TOK_GE
    jbe .Lso_ab
    cmp ecx, TOK_AMP
    jb 9f
    cmp ecx, TOK_CARET
    jbe .Lso_ab
    cmp ecx, TOK_SHL
    je .Lso_ab
    cmp ecx, TOK_SHR
    je .Lso_ab
    cmp ecx, TOK_PLUS_WRAP
    jb 9f
    cmp ecx, TOK_STAR_SAT
    ja 9f
    jmp .Lso_ab
.Lso_div:
    mov rax, qword ptr [rdi + NODE_OFF_B]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    mov eax, 0
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    cmp rcx, 1                              # a constant divisor >= 1 never faults
    jl 9f
    lea rax, [rcx - 1]
    test rax, rcx
    mov eax, 0
    jz .Lso_ab
    sub qword ptr [rip + cg_spec_budget], 3 # a multiply-and-shift division costs more
    js 9f
.Lso_ab:
    push rdi
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    call cg_spec_ok
    pop rdi
    test eax, eax
    jz 9f
    mov rdi, qword ptr [rdi + NODE_OFF_B]
    jmp cg_spec_ok
.Lso_unary:
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_MINUS
    je 1f
    cmp ecx, TOK_BANG
    je 1f
    cmp ecx, TOK_TILDE
    jne 9f
1:  mov rdi, qword ptr [rdi + NODE_OFF_A]
    jmp cg_spec_ok
.Lso_ident:
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    call cg_var_type
    movzx ecx, al
    xor eax, eax
    cmp ecx, TY_STR
    je 9f
    cmp ecx, TY_VOID
    je 9f
    cmp ecx, TY_SLICE_BASE
    jae 9f
8:  mov eax, 1
9:  ret

# cg_cond_cheap(rdi=cond idx) -> eax = 1 for a comparison of variables and constants, or
# `x % 2 == 0` / `x % 2 != 0`: testing it again only reads registers or the stack and sets flags (and rax)
cg_cond_cheap:
    xor eax, eax
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    mov ecx, dword ptr [rdi + NODE_OFF_EXTRA]
    cmp ecx, TOK_EQ
    jb 9f
    cmp ecx, TOK_GE
    ja 9f
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_STR # calls a helper, which clobbers rdx and rdi
    je 9f
    mov rsi, qword ptr [rdi + NODE_OFF_B]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rsi + NODE_OFF_KIND]
    cmp edx, NODE_INT
    je 1f
    cmp edx, NODE_IDENT
    jne 9f
1:  mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rdi + NODE_OFF_KIND]
    cmp eax, NODE_INT
    je 8f
    cmp eax, NODE_IDENT
    je 8f
    xor eax, eax
    cmp ecx, TOK_NEQ                        # x % 2 ==/!= 0
    ja 9f
    cmp edx, NODE_INT
    jne 9f
    cmp qword ptr [rsi + NODE_OFF_A], 0
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PERCENT
    jne 9f
    mov rsi, qword ptr [rdi + NODE_OFF_B]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_INT
    jne 9f
    cmp qword ptr [rsi + NODE_OFF_A], 2
    jne 9f
    mov rsi, qword ptr [rdi + NODE_OFF_A]
    shl rsi, NODE_SHIFT
    add rsi, qword ptr [rip + g_nodes]
    cmp dword ptr [rsi + NODE_OFF_KIND], NODE_IDENT
    jne 9f
8:  mov eax, 1
9:  ret

# cg_emit_cond_cc(rdi=cond idx) -> eax = condition code that holds when cond is true
cg_emit_cond_cc:
    call cg_emit_branch_if_false
    mov rcx, qword ptr [rip + g_code_buf]
    movzx edx, byte ptr [rcx + rax - 1]
    sub rax, 2
    mov qword ptr [rip + g_code_len], rax
    mov eax, edx
    and eax, 15
    xor eax, 1
    ret

# emit_cmov_hw(edi=cc, esi=dst hardware reg, edx=src hardware reg) -> cmovcc dst, src
emit_cmov_hw:
    push rbx
    push r12
    push r13
    mov ebx, edi
    mov r12d, esi
    mov r13d, edx
    mov eax, r12d
    shr eax, 3
    shl eax, 2
    mov edi, r13d
    shr edi, 3
    or edi, eax
    or edi, 0x48
    call emit_u8
    mov edi, 0x0F; call emit_u8
    lea edi, [rbx + 0x40]; call emit_u8
    mov eax, r12d
    and eax, 7
    mov edi, r13d
    and edi, 7
    lea edi, [rdi + rax * 8 + 0xC0]
    call emit_u8
    pop r13
    pop r12
    pop rbx
    ret

# cg_guard_take(rdi=code offset) -> eax = 1 when the code since rdi is one cmp/test that only
# reads variable registers; it becomes the guard test (cg_guard_buf) and is removed from the code
cg_guard_take:
    mov rcx, qword ptr [rip + g_code_len]
    sub rcx, rdi                            # length
    mov rsi, qword ptr [rip + g_code_buf]
    add rsi, rdi                            # bytes
    xor eax, eax
    xor edx, edx                            # REX
    xor r8d, r8d                            # position
    movzx r9d, byte ptr [rsi]
    mov r10d, r9d
    and r10d, 0xF0
    cmp r10d, 0x40
    jne 1f
    mov edx, r9d
    inc r8d
1:  movzx r9d, byte ptr [rsi + r8]          # opcode
    movzx r10d, byte ptr [rsi + r8 + 1]     # modrm
    mov r11d, r10d
    and r11d, 0xC0
    cmp r11d, 0xC0
    jne 9f
    lea r11, [r8 + 2]                       # length without an immediate
    cmp r9d, 0x39
    je 2f
    cmp r9d, 0x3B
    je 2f
    cmp r9d, 0x85
    je 2f
    cmp r9d, 0x84
    je 2f
    mov eax, r10d
    and eax, 0x38
    cmp r9d, 0xF6
    je 3f
    cmp r9d, 0x83
    jne 8f
    cmp eax, 0x38                           # 83 /7 ib: cmp r/m64, imm8
    jne 8f
    inc r11
    jmp 4f
3:  test eax, eax                           # F6 /0 ib: test r/m8, imm8
    jnz 8f
    inc r11
    jmp 4f
2:  # both fields name registers: check the reg field too
    mov eax, r10d
    shr eax, 3
    and eax, 7
    mov r9d, edx
    shl r9d, 1
    and r9d, 8                              # REX.R
    or eax, r9d
    call .Lgt_varreg
    jz 8f
4:  mov eax, r10d
    and eax, 7
    mov r9d, edx
    and r9d, 1
    shl r9d, 3                              # REX.B
    or eax, r9d
    call .Lgt_varreg
    jz 8f
    cmp r11, rcx
    jne 8f
    cmp rcx, 8
    ja 8f
    mov qword ptr [rip + cg_guard_len], rcx
    mov rax, qword ptr [rsi]
    mov qword ptr [rip + cg_guard_buf], rax
    mov qword ptr [rip + g_code_len], rdi
    mov eax, 1
    ret
8:  xor eax, eax
9:  ret
.Lgt_varreg:                                # ZF clear when hw reg eax is not rax/rcx/rdx/rsi/rdi/rsp/rbp
    cmp eax, 3
    je 1f
    cmp eax, 8
    jae 1f
    cmp eax, eax
    ret
1:  test esp, esp
    ret

# cg_if_single_asg(rdi=block idx, esi=var id or -1) -> rax = rhs idx of the block's only statement
# when it is `var = rhs` (any var when esi = -1, returned in edx), else -1
cg_if_single_asg:
    mov rax, -1
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BLOCK
    jne 9f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_ASSIGN
    jne 9f
    cmp dword ptr [rdi + NODE_OFF_NEXT], -1
    jne 9f
    mov edx, dword ptr [rdi + NODE_OFF_SYM]
    cmp esi, -1
    je 1f
    cmp edx, esi
    jne 9f
1:  mov rax, qword ptr [rdi + NODE_OFF_A]
9:  ret

# cg_try_ifconv(rdi=NODE_IF ptr) -> eax = 1 after emitting `if (c) { v = a; } else { v = b; }`
# (or without the else) branchlessly in one of four forms:
#   1. Plain scalar copy (`if (c) { v = src; }`): evaluates c's flags, loads src (reg or rax),
#      and emits `cmovcc v, src` directly.
#   2. Counter increment (`if (c) { v += 1; }`, reg or private spilled slot): evaluates c's flags,
#      emits `setcc al; movzx eax, al; add v, rax` with overflow check.
#   3. Materialized condition cmov: saves c in sil (`setcc sil`), computes arms into rdi/v (or rdi/rdx
#      when c is cheap), guards arm traps with `test sil, sil`, and finishes with `cmovcc rdx, rdi;
#      mov v, rdx` (cheap c) or `test sil, sil; cmovnz v, rdi`.
#   4. Replayed-compare cmov: when c is a single reg-only cmp/test (captured via cg_guard_take),
#      replays those compare bytes before any arm trap and before the final `cmovcc v, rdi` (no else)
#      or `cmovcc rax, rdi; mov v, rax` (with else; no sil).
# In all forms, a trap in a or b fires only when its own side was chosen.
cg_try_ifconv:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # [rsp] lo_a, [rsp+8] hi_a, [rsp+16] lo_b, [rsp+24] hi_b
    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1
    je .Lic_no
    mov r13, rax                            # a
    mov ebx, edx                            # v
    mov r14, -1                             # b (-1: v keeps its value)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je 1f
    mov esi, ebx
    call cg_if_single_asg
    cmp rax, -1
    je .Lic_no
    mov r14, rax
1:  mov edi, ebx
    call cg_var_type
    cmp eax, TY_I64
    jne .Lic_no
    mov edi, ebx
    call cg_get_var_loc
    test eax, eax
    js .Lic_spilled
    lea rcx, [rip + .Lreg_hw]
    movzx r15d, byte ptr [rcx + rax]        # v's hardware register
    mov qword ptr [rip + cg_ic_inv], 0
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r13
    call cg_spec_ok
    test eax, eax
    jz .Lic_no
    mov rax, qword ptr [rip + cg_spec_budget]
    mov qword ptr [rip + cg_ic_cost], rax
    cmp r14, -1
    je 2f
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r14
    call cg_spec_ok
    test eax, eax
    jz .Lic_no
    mov rax, qword ptr [rip + cg_spec_budget]
    cmp rax, qword ptr [rip + cg_ic_cost]
    setl al
    movzx eax, al
    mov qword ptr [rip + cg_ic_inv], rax    # the longer side goes first
2:
    # A plain scalar copy cannot trap. Use the flags of the original
    # condition directly, even when one operand lives on the stack.
    cmp r14, -1
    jne .Lic_general
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY
    je .Lic_counter
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lic_general
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64
    jne .Lic_general
    mov r14d, dword ptr [rax + NODE_OFF_SYM]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov r12d, eax
    mov edi, r14d
    call cg_get_var_loc
    test eax, eax
    js 1f
    lea rcx, [rip + .Lreg_hw]
    movzx edx, byte ptr [rcx + rax]
    jmp 2f
1:  mov edi, r14d
    call cg_load_var_rax                    # mov preserves the comparison flags
    xor edx, edx
2:  mov edi, r12d
    mov esi, r15d
    call emit_cmov_hw
.Lic_union:
    # Either value may survive. Keep the union of the two input ranges.
    mov rdi, r13
    call cg_expr_range
    mov qword ptr [rsp], rax
    mov qword ptr [rsp + 8], rdx
    mov rcx, qword ptr [rip + cg_fact_lo]
    mov rax, qword ptr [rcx + rbx * 8]
    mov qword ptr [rsp + 16], rax
    mov rcx, qword ptr [rip + cg_fact_hi]
    mov rax, qword ptr [rcx + rbx * 8]
    mov qword ptr [rsp + 24], rax
    jmp .Lic_facts

.Lic_spilled:
    # A conditional increment can write the same value on the false
    # path only for a private slot. Exclude dead and address-taken locals.
    cmp eax, -0x1000000; je .Lic_no
    cmp r14, -1; jne .Lic_no
    mov r15d, eax                           # negative frame offset
    mov edi, ebx; call cg_fact_ok
    test eax, eax; jz .Lic_no
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; jne .Lic_no
.Lic_counter:
    # `if (cond) { v += 1; }` adds the condition as 0 or 1. Adding zero
    # cannot overflow, so a failed check belongs to the taken arm.
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64
    jne .Lic_general
    cmp dword ptr [rax + NODE_OFF_EXTRA], TOK_PLUS
    jne .Lic_general
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lic_general
    cmp dword ptr [rcx + NODE_OFF_SYM], ebx
    jne .Lic_general
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    jne .Lic_general
    cmp qword ptr [rcx + NODE_OFF_A], 1
    jne .Lic_general
    # Keep cmov for computed predicates. In particular, an increment
    # independent of a call's return value can execute before the test.
    mov rcx, qword ptr [r12 + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY
    jne .Lic_general
    mov rcx, qword ptr [rcx + NODE_OFF_A]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    je 1f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INDEX
    jne .Lic_general
1:
    mov r14, rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    shl eax, 8
    or eax, 0x900F
    mov edi, eax
    call emit_u16
    mov edi, 0xC0B60FC0; call emit_u32      # setcc al; movzx eax, al
    mov edi, ebx
    call cg_get_var_loc
    mov edi, 0x01                           # add v, rax
    test eax, eax; js 2f
    mov esi, eax
    xor edx, edx
    call emit_rex_op_rm
    jmp 3f
2:  mov edx, eax
    xor esi, esi
    call emit_frame_op
3:  mov rdi, r14
    xor esi, esi                            # add/sub
    mov edx, TY_I64
    call cg_bin_check
    jmp .Lic_union

.Lic_general:
    test r15d, r15d; js .Lic_no             # cmov requires a register destination
    # When c is one compare of variable registers, the guards and the final move test it again;
    # otherwise c goes to sil (setcc on the negation of the jcc that skips a true branch).
    # Push g_code_len twice to keep rsp 16-byte aligned across call cg_emit_cond_cc.
    push qword ptr [rip + g_code_len]
    push qword ptr [rip + g_code_len]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov qword ptr [rip + cg_ic_cc], rax
    pop rdi
    pop rdi
    call cg_guard_take
    test eax, eax
    jnz 3f
    mov qword ptr [rip + cg_guard_len], 3
    mov qword ptr [rip + cg_guard_buf], 0xF68440 # test sil, sil
    mov edi, 0xF40; call emit_u16
    mov rdi, qword ptr [rip + cg_ic_cc]
    or edi, 0x90
    call emit_u8
    mov edi, 0xC6; call emit_u8             # setcc sil
    mov qword ptr [rip + cg_ic_cc], -1
    mov qword ptr [rip + cg_ic_inv], 0
3:  cmp qword ptr [rip + cg_ic_inv], 0
    je 3f
    xchg r13, r14
3:

    # a -> rdi, with the facts of c
    push qword ptr [rip + cg_fact_n]
    push rax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [rip + cg_ic_inv]
    call cg_fact_cond
    mov rdi, r13
    call cg_expr_range
    mov qword ptr [rsp + 16], rax
    mov qword ptr [rsp + 24], rdx
    mov eax, 0x84                           # a's traps are skipped when c is false
    mov rcx, qword ptr [rip + cg_ic_cc]
    test rcx, rcx
    js 1f
    lea eax, [rcx + 0x80]
    xor rax, qword ptr [rip + cg_ic_inv]
    xor eax, 1
1:  mov qword ptr [rip + cg_guard], rax
    call cg_expr_r13
    mov qword ptr [rip + cg_guard], 0
    mov edi, 7
    call cg_rax_take
    pop rax
    pop rdi
    push rdi
    push rax
    call cg_fact_undo

    # b -> v, with the facts of !c
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    xor rsi, qword ptr [rip + cg_ic_inv]
    call cg_fact_cond
    cmp r14, -1
    jne 3f
    mov rcx, qword ptr [rip + cg_fact_lo]
    mov rax, qword ptr [rcx + rbx * 8]
    mov rcx, qword ptr [rip + cg_fact_hi]
    mov rdx, qword ptr [rcx + rbx * 8]
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    jmp 4f
3:  mov rdi, r14
    call cg_expr_range
    mov qword ptr [rsp + 32], rax
    mov qword ptr [rsp + 40], rdx
    mov eax, 0x85                           # b's traps are skipped when c is true
    mov rcx, qword ptr [rip + cg_ic_cc]
    test rcx, rcx
    js 1f
    lea eax, [rcx + 0x80]
    xor rax, qword ptr [rip + cg_ic_inv]
1:  mov qword ptr [rip + cg_guard], rax
    mov rdi, r14
    call cg_emit_expr
    mov qword ptr [rip + cg_guard], 0
    cmp qword ptr [rip + cg_ic_cc], 0
    jl 1f
    mov rax, qword ptr [rip + cg_rax_end]   # b stays in rax
    cmp rax, qword ptr [rip + g_code_len]
    jne 4f
    xor edi, edi
    call cg_rax_take
    jmp 4f
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_cond_cheap
    test eax, eax
    jz 5f
    mov edi, 2
    call cg_rax_take                        # b -> rdx
    jmp 4f
5:  mov edi, ebx
    call cg_store_var_rax
4:  pop rax
    pop rdi
    call cg_fact_undo

    mov rax, qword ptr [rip + cg_ic_cc]
    test rax, rax
    js 1f
    # test c again; cmovcc rax, rdi; mov v, rax (or cmovcc v, rdi without an else)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov rdi, rax
    xor rdi, qword ptr [rip + cg_ic_inv]
    cmp r14, -1
    je 7f
    xor esi, esi
    mov edx, 7
    call emit_cmov_hw
    mov edi, r15d
    xor esi, esi
    call emit_mov_hw
    jmp .Lic_facts
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_cond_cheap
    test eax, eax
    jz 6f
    # c is cheap to test again; then the move waits only on c's operands
    inc qword ptr [rip + cg_rdi_busy]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    dec qword ptr [rip + cg_rdi_busy]
    mov edi, eax
    cmp r14, -1
    je 7f
    mov esi, 2
    mov edx, 7
    call emit_cmov_hw                       # cmovcc rdx, rdi
    mov edi, r15d
    mov esi, 2
    call emit_mov_hw                        # mov v, rdx
    jmp .Lic_facts
7:  mov esi, r15d
    mov edx, 7
    call emit_cmov_hw                       # cmovcc v, rdi
    jmp .Lic_facts
6:  # test sil, sil; cmovnz v, rdi
    mov edi, 0xF68440; call emit_u24
    mov edi, r15d
    shr edi, 3
    lea edi, [rdi * 4 + 0x48]
    call emit_u8
    mov edi, 0x450F; call emit_u16
    mov edi, r15d
    and edi, 7
    lea edi, [rdi * 8 + 0xC7]
    call emit_u8
.Lic_facts:
    mov rsi, qword ptr [rsp]
    cmp rsi, qword ptr [rsp + 16]
    cmovg rsi, qword ptr [rsp + 16]
    mov rdx, qword ptr [rsp + 8]
    cmp rdx, qword ptr [rsp + 24]
    cmovl rdx, qword ptr [rsp + 24]
    mov edi, ebx
    call cg_fact_assign
    mov eax, 1
    jmp .Lic_ret
.Lic_no:
    xor eax, eax
.Lic_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_try_ifconv2(rdi=NODE_IF ptr) -> eax = 1 after emitting `if (c) { v1 = a; } else { v2 = b; }`
# as branchless `a -> rdi; b -> rax; cmp; cmov<cc> v1, rdi; cmov<cc^1> v2, rax`.
cg_try_ifconv2:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [rsp+0] v1, +8 v2, +16 hw1, +24 hw2, +32 saved_len
    mov r12, rdi
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1; je .Lic2_no
    mov r13, rax                            # a
    mov qword ptr [rsp + 0], rdx            # v1
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lic2_no
    mov esi, -1
    call cg_if_single_asg
    cmp rax, -1; je .Lic2_no
    mov r14, rax                            # b
    mov qword ptr [rsp + 8], rdx            # v2
    cmp rdx, qword ptr [rsp + 0]; je .Lic2_no
    mov edi, dword ptr [rsp + 0]; call cg_var_type
    cmp eax, TY_I64; jne .Lic2_no
    mov edi, dword ptr [rsp + 8]; call cg_var_type
    cmp eax, TY_I64; jne .Lic2_no
    mov edi, dword ptr [rsp + 0]; call cg_get_var_loc
    test eax, eax; js .Lic2_no
    lea rcx, [rip + .Lreg_hw]; movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 16], rax           # hw1
    mov edi, dword ptr [rsp + 8]; call cg_get_var_loc
    test eax, eax; js .Lic2_no
    lea rcx, [rip + .Lreg_hw]; movzx eax, byte ptr [rcx + rax]
    mov qword ptr [rsp + 24], rax           # hw2
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r13; call cg_spec_ok
    test eax, eax; jz .Lic2_no
    mov qword ptr [rip + cg_spec_budget], 6
    mov rdi, r14; call cg_spec_ok
    test eax, eax; jz .Lic2_no

    # Probe only simple scalar comparisons. Discarding emitted bytes cannot
    # undo the trap sites, relocations or bounds facts of a complex guard.
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_cond_cheap
    test eax, eax; jz .Lic2_no
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_AUX]
    cmp eax, TY_STR; je .Lic2_no
    cmp eax, TY_U64; ja .Lic2_no
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp + 32], rax
    push qword ptr [rip + cg_trap_cnt]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    mov r15, rax                            # cc
    pop rcx
    cmp rcx, qword ptr [rip + cg_trap_cnt]
    je 1f
    mov qword ptr [rip + cg_trap_cnt], rcx
    jmp .Lic2_rewind
1:
    mov rdi, qword ptr [rsp + 32]
    call cg_guard_take
    test eax, eax
    jz .Lic2_rewind

    # Evaluate a -> rdi (traps guarded on c == true)
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi
    call cg_fact_cond
    lea eax, [r15d + 0x80]
    xor eax, 1                              # skip trap when !c
    mov qword ptr [rip + cg_guard], rax
    call cg_expr_r13
    mov qword ptr [rip + cg_guard], 0
    mov edi, 7
    call cg_rax_take                        # a -> rdi
    pop rdi
    call cg_fact_undo

    # Evaluate b -> rax (traps guarded on c == false)
    push qword ptr [rip + cg_fact_n]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, 1
    call cg_fact_cond
    lea eax, [r15d + 0x80]                  # skip trap when c
    mov qword ptr [rip + cg_guard], rax
    inc qword ptr [rip + cg_rdi_busy]
    mov rdi, r14
    call cg_emit_expr
    dec qword ptr [rip + cg_rdi_busy]
    mov qword ptr [rip + cg_guard], 0
    mov qword ptr [rip + cg_rax_end], -1
    pop rdi
    call cg_fact_undo

    # Re-emit single compare and two conditional moves (cmov preserves RFLAGS)
    inc qword ptr [rip + cg_rdi_busy]
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_cond_cc
    dec qword ptr [rip + cg_rdi_busy]
    mov r15, rax
    mov edi, r15d
    mov esi, dword ptr [rsp + 16]           # hw1
    mov edx, 7                              # rdi
    call emit_cmov_hw
    mov edi, r15d
    xor edi, 1
    mov esi, dword ptr [rsp + 24]           # hw2
    xor edx, edx                            # rax
    call emit_cmov_hw

    # Invalidate facts & bounds-check cache for both updated variables
    mov edi, dword ptr [rsp + 0]
    call cg_fact_kill
    mov edi, dword ptr [rsp + 8]
    call cg_fact_kill
    mov qword ptr [rip + cg_rax_end], -1
    mov eax, 1
    jmp .Lic2_ret

.Lic2_rewind:
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rip + g_code_len], rax
.Lic2_no:
    xor eax, eax
.Lic2_ret:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_is_square(rdi=binary node ptr) -> eax = 1 for `x * x`, which is never negative
cg_is_square:
    xor eax, eax
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_STAR
    jne 9f
    mov rcx, qword ptr [rdi + NODE_OFF_A]
    mov r11, qword ptr [rdi + NODE_OFF_B]
    shl rcx, NODE_SHIFT
    add rcx, qword ptr [rip + g_nodes]
    shl r11, NODE_SHIFT
    add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT
    jne 9f
    mov ecx, dword ptr [rcx + NODE_OFF_SYM]
    cmp ecx, dword ptr [r11 + NODE_OFF_SYM]
    sete al
9:  ret

# cg_bin_check(rdi=binary node ptr, esi=opclass, edx=operand type): the BIN_CHECK body
cg_bin_check:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12d, esi
    mov r13d, edx
    cmp r13d, TY_I64
    jne 1f
    cmp r12d, 2
    je 1f
    call cg_bin_range
    test eax, eax
    jnz 9f
1:  mov rdi, rbx
    call cg_set_loc
    mov edi, r13d
    mov esi, r12d
    call cg_emit_arith_check
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_fact_cond(rdi=cond node idx, esi=1 to record the negation): learn ranges from a condition
cg_fact_cond:
    push rbx
    push r12
    push r13
    push r14
    cmp rdi, -1
    je .Lfc_ret
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY
    jne .Lfc_ret
    mov r13d, esi
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND
    je .Lfc_and
    cmp ebx, TOK_OR
    je .Lfc_or
    cmp ebx, TOK_EQ
    jb .Lfc_ret
    cmp ebx, TOK_GE
    ja .Lfc_ret
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov rcx, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lfc_ret
    cmp rcx, -1; je .Lfc_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lfc_swap
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT
    je .Lfc_have
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    je .Lfc_var_var
    jmp .Lfc_ret
.Lfc_var_var:
    # var1 <cmp> var2: narrow bounds mutually and record a <= b relational fact
    test r13d, r13d
    jz 1f
    lea rdx, [rip + .Lfc_inv_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
1:  mov r13d, dword ptr [rax + NODE_OFF_SYM] # v1
    mov r14d, dword ptr [rcx + NODE_OFF_SYM] # v2
    cmp ebx, TOK_LE; je .Lfc_vv_le
    cmp ebx, TOK_LT; je .Lfc_vv_lt
    cmp ebx, TOK_GE; je .Lfc_vv_ge
    cmp ebx, TOK_GT; je .Lfc_vv_gt
    jmp .Lfc_ret
.Lfc_vv_ge:
    xchg r13d, r14d
    jmp .Lfc_vv_le
.Lfc_vv_gt:
    xchg r13d, r14d
    jmp .Lfc_vv_lt
.Lfc_vv_lt:
    # v1 < v2 -> v1 <= hi(v2) - 1, v2 >= lo(v1) + 1, and v1 <= v2
    mov edi, r13d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov edi, r14d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov rcx, qword ptr [rip + cg_fact_hi]; mov rdx, qword ptr [rcx + r14 * 8]
    mov rsi, 0x8000000000000000
    cmp rdx, rsi; je 2f
    dec rdx
    mov edi, r13d; call cg_fact_narrow
2:  mov rcx, qword ptr [rip + cg_fact_lo]; mov rsi, qword ptr [rcx + r13 * 8]
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp rsi, rdx; je 3f
    inc rsi
    mov edi, r14d; call cg_fact_narrow
3:  mov eax, r13d; mov qword ptr [rip + cg_rel_le_a], rax
    mov eax, r14d; mov qword ptr [rip + cg_rel_le_b], rax
    jmp .Lfc_ret
.Lfc_vv_le:
    # v1 <= v2 -> v1 <= hi(v2), v2 >= lo(v1), and v1 <= v2
    mov edi, r13d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov edi, r14d; call cg_fact_ok; test eax, eax; jz .Lfc_ret
    mov rcx, qword ptr [rip + cg_fact_hi]; mov rdx, qword ptr [rcx + r14 * 8]
    mov rsi, 0x8000000000000000
    mov edi, r13d; call cg_fact_narrow
    mov rcx, qword ptr [rip + cg_fact_lo]; mov rsi, qword ptr [rcx + r13 * 8]
    mov rdx, 0x7FFFFFFFFFFFFFFF
    mov edi, r14d; call cg_fact_narrow
    mov eax, r13d; mov qword ptr [rip + cg_rel_le_a], rax
    mov eax, r14d; mov qword ptr [rip + cg_rel_le_b], rax
    jmp .Lfc_ret
.Lfc_swap:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lfc_ret
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lfc_ret
    xchg rax, rcx
    lea rdx, [rip + .Lfc_swap_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
.Lfc_have:
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz .Lfc_ret
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov r14, qword ptr [rcx + NODE_OFF_A]   # constant
    test r13d, r13d
    jz 1f
    lea rdx, [rip + .Lfc_inv_tab]
    movzx ebx, byte ptr [rdx + rbx - TOK_EQ]
1:  mov rsi, 0x8000000000000000
    mov rdx, 0x7FFFFFFFFFFFFFFF
    cmp ebx, TOK_EQ; je .Lfc_eq
    cmp ebx, TOK_LT; je .Lfc_lt
    cmp ebx, TOK_LE; je .Lfc_le
    cmp ebx, TOK_GT; je .Lfc_gt
    cmp ebx, TOK_GE; je .Lfc_ge
    jmp .Lfc_ret
.Lfc_eq:
    mov rsi, r14
    mov rdx, r14
    jmp .Lfc_apply
.Lfc_lt:
    cmp r14, rsi
    je .Lfc_ret
    lea rdx, [r14 - 1]
    jmp .Lfc_apply
.Lfc_le:
    mov rdx, r14
    jmp .Lfc_apply
.Lfc_gt:
    cmp r14, rdx
    je .Lfc_ret
    lea rsi, [r14 + 1]
    jmp .Lfc_apply
.Lfc_ge:
    mov rsi, r14
.Lfc_apply:
    call cg_fact_narrow
    jmp .Lfc_ret
.Lfc_and:
    test r13d, r13d
    jnz .Lfc_ret
    jmp .Lfc_both
.Lfc_or:
    test r13d, r13d
    jz .Lfc_ret
.Lfc_both:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r13d
    call cg_fact_cond
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    mov esi, r13d
    call cg_fact_cond
.Lfc_ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# cg_block_exits(rdi=stmt or block idx) -> eax = 1 if it always ends in return/break/continue
cg_block_exits:
    xor eax, eax
    cmp rdi, -1
    je 9f
    shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BLOCK
    jne 2f
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    cmp rdi, -1
    je 9f
1:  shl rdi, NODE_SHIFT
    add rdi, qword ptr [rip + g_nodes]
    movsxd rcx, dword ptr [rdi + NODE_OFF_NEXT]
    cmp rcx, -1
    je 2f
    mov rdi, rcx
    jmp 1b
2:  mov ecx, dword ptr [rdi + NODE_OFF_KIND]
    cmp ecx, NODE_RETURN
    je 8f
    cmp ecx, NODE_BREAK
    je 8f
    cmp ecx, NODE_CONTINUE
    jne 9f
8:  mov eax, 1
9:  ret

# cg_range_loop_facts(rdi=NODE_FOR_RANGE ptr): the loop variable stays within [start, end]
cg_range_loop_facts:
    push rbx
    push r12
    push r13
    mov r12, rdi
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT
    jnz 9f
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_range
    mov rbx, rax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    mov r13, rdx
    test dword ptr [r12 + NODE_OFF_EXTRA], 1
    jnz 1f
    mov rax, 0x8000000000000000
    cmp r13, rax
    je 9f
    dec r13
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov rsi, rbx
    mov rdx, r13
    call cg_fact_put
9:  pop r13
    pop r12
    pop rbx
    ret

# cg_fr_const_end(rdi=NODE_FOR_RANGE ptr) -> eax = 1 if non-parallel & end is imm32 NODE_INT (edx=imm32)
cg_fr_const_end:
    xor eax, eax
    test dword ptr [rdi + NODE_OFF_FLAGS], FLAG_PAR_LOOP
    jnz 9f
    mov rcx, qword ptr [rdi + NODE_OFF_B]
    cmp rcx, -1; je 9f
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 9f
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG
    jnz 9f
    mov rdx, qword ptr [rcx + NODE_OFF_A]
    movsxd rcx, edx
    cmp rcx, rdx; jne 9f
    mov eax, 1
9:  ret

# For a fixed f64 array, recognize an index made of one or two scaled
# range counters. rsi = inner counter id, edx = iteration count.
# Result eax = positive element stride or 0. [rcx] receives the base
# variable id, scale and array id. A zero scale means no base term.
cg_dot_operand:
    mov dword ptr [rcx + 4], 0
    xor r8d, r8d                            # inner coefficient
    xor r9d, r9d                            # maximum index
    xor r10d, r10d                          # optional second term
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_INDEX; jne .Ldot_bad
    cmp byte ptr [rdi + NODE_OFF_AUX], TY_ARRAY_BASE + TY_F64; jne .Ldot_bad
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
    mov dword ptr [rcx + 8], eax
    movzx r11d, word ptr [rdi + NODE_OFF_AUX + 2]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Ldot_term
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_PLUS; jne .Ldot_term
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Ldot_bad
    mov r10, qword ptr [rdi + NODE_OFF_B]
    shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
.Ldot_term:
    mov eax, 1
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; je .Ldot_ident
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_BINARY; jne .Ldot_bad
    cmp dword ptr [rdi + NODE_OFF_EXTRA], TOK_STAR; jne .Ldot_bad
    cmp dword ptr [rdi + NODE_OFF_AUX], TY_I64; jne .Ldot_bad
    mov rax, qword ptr [rdi + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Ldot_bad
    test dword ptr [rax + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Ldot_bad
    mov rax, qword ptr [rax + NODE_OFF_A]
    test rax, rax; jz .Ldot_bad
    cmp rax, 65535; ja .Ldot_bad
    mov rdi, qword ptr [rdi + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT; jne .Ldot_bad
.Ldot_ident:
    cmp dword ptr [rdi + NODE_OFF_TYPE], TY_I64; jne .Ldot_bad
    mov edi, dword ptr [rdi + NODE_OFF_SYM]
    cmp edi, esi; jne .Ldot_outer
    add r8d, eax
    lea edi, [rdx - 1]
    jmp .Ldot_max
.Ldot_outer:
    # Only immutable, unaliased enclosing counters with active range facts.
    push rsi
    mov rsi, qword ptr [rip + cg_range_level]
    cmp byte ptr [rsi + rdi], 0; je .Ldot_reject
    mov rsi, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rsi + rdi], 0; jne .Ldot_reject
    mov rsi, qword ptr [rip + cg_fact_lo]
    cmp qword ptr [rsi + rdi * 8], 0; jl .Ldot_reject
    mov dword ptr [rcx], edi
    mov dword ptr [rcx + 4], eax
    mov rsi, qword ptr [rip + cg_fact_hi]
    mov rdi, qword ptr [rsi + rdi * 8]
    pop rsi
    cmp rdi, 65535; ja .Ldot_bad
.Ldot_max:
    # Both factors are in [0,65535]. Thus even the intermediate
    # products and sum fit i64. Check the inclusive maximum against N.
    imul rax, rdi
    add r9, rax
    cmp r9, r11; jae .Ldot_bad
    mov rdi, r10
    xor r10d, r10d
    test rdi, rdi; jnz .Ldot_term
    mov eax, r8d
    ret
.Ldot_reject:
    pop rsi
.Ldot_bad:
    xor eax, eax
    ret

# Emit the starting pointer in rdi or rsi (esi = hardware register).
cg_dot_base:
    push rbx
    push r12
    mov rbx, rdi
    mov r12d, esi
    mov edi, dword ptr [rbx + 8]; call cg_get_var_loc
    mov esi, eax
    mov edi, r12d
    call cg_emit_lea_rbp
    cmp dword ptr [rbx + 4], 0; je 1f
    mov edi, dword ptr [rbx]; call cg_load_var_rax
    mov edi, 0xC06948; call emit_u24
    mov edi, dword ptr [rbx + 4]; shl edi, 3; call emit_u32
    mov edi, 0x148; call emit_u16
    lea edi, [r12 + 0xC0]; call emit_u8
1:  pop r12
    pop rbx
    ret
