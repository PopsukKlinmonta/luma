# compiler/sema/modules/ownership.inc — Unified Ownership, Borrow, Sync & Async Verifier (#63)
# Runs after Pass 2 over EVERY defined function, generic instantiation, combinator, and closure:
#   1. Local owning container moves & use-after-move (E0206); parameter containers clone.
#   2. Sync handle lifetimes across const/let, aliases, branches, loops, and interprocedural calls (E0204).
#   3. Control-flow state merges: if/else, switch/match, 2-pass loop fixed point, try/catch/?, defer.
#   4. Unified call & argument overlap checking across NODE_CALL, NODE_METHOD, NODE_CALL_IND (E0205).
#   5. Async task borrows: unfused async calls borrowing by-ref args must be awaited before mutation/exit (E0205).

.ifndef NODE_SLICE_EXPR
.equ NODE_SLICE_EXPR, 51
.endif

.equ OWN_ST_LIVE,     0
.equ OWN_ST_MOVED,    1
.equ OWN_ST_MMOVED,   2
.equ OWN_ST_FREED,    3
.equ OWN_ST_MFREED,   4

.equ OWN_K_NONE,      0
.equ OWN_K_CONT,      1
.equ OWN_K_SYNC,      2
.equ OWN_K_TASK,      3

# Call argument record (40 bytes each; up to 32 entries per call):
#   +0:  i32 root_vid (-1 if rvalue/none)
#   +4:  u32 depth    (0..4 field offsets)
#   +8:  u32 fields[4] (16 bytes; 0xFFFFFFFF = wildcard index)
#   +24: u8  kind     (0=by-value, 1=shared borrow, 2=mut borrow)
#   +25: u8  is_slice (1 if slice param, else 0)
#   +28: u32 tok      (argument token for diagnostic location)
#   +32: i64 node_idx (AST node index of the argument)
.equ OWN_ARG_ROOT,    0
.equ OWN_ARG_DEPTH,   4
.equ OWN_ARG_FIELDS,  8
.equ OWN_ARG_KIND,    24
.equ OWN_ARG_SLICE,   25
.equ OWN_ARG_TOK,     28
.equ OWN_ARG_NODE,    32
.equ OWN_ARG_SIZE,    40
.equ OWN_MAX_ARGS,    32

SEC_TEXT

# ==============================================================================
# Part 1: Interprocedural Sync-Free Summary (`sema_compute_sync_frees`)
# Computes g_fn_frees_mask[fn_idx]: bit k (0..7) = 1 iff param k may be freed.
# ==============================================================================
sema_compute_sync_frees:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r14, qword ptr [rip + g_fn_count]
    test r14, r14
    jz .Lscf_done
    cmp r14, FN_MAX
    jbe 1f
    mov r14, FN_MAX
1:  lea rdi, [rip + g_fn_frees_mask]
    mov rsi, r14
    call mem_zero

    mov r15d, 16                            # fixed-point iteration cap
.Lscf_iter:
    xor ebx, ebx                            # changed = 0
    xor r12d, r12d                          # fn_idx
.Lscf_fn:
    cmp r12, r14
    jae .Lscf_iter_end
    mov r13, r12
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]
    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lscf_fn_next

    movzx ecx, word ptr [r13 + FN_OFF_NVARS]
    cmp ecx, OWN_MAX_VARS
    jbe 2f
    mov ecx, OWN_MAX_VARS
2:  mov qword ptr [rip + own_nvars], rcx
    test ecx, ecx
    jz .Lscf_fn_next
    lea rdi, [rip + own_sync_pbit]
    mov rsi, rcx
    call mem_zero

    # Seed param bitmasks from NODE_FN.A (NODE_PARAM list, up to 8 params)
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]
    jae .Lscf_fn_next
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rax + NODE_OFF_A]   # first NODE_PARAM
    xor ecx, ecx                            # param index 0..7
    lea r8, [rip + own_sync_pbit]
.Lscf_ploop:
    cmp rdx, -1
    je .Lscf_pbody
    cmp ecx, 8
    jae .Lscf_pbody
    cmp rdx, qword ptr [rip + g_node_count]
    jae .Lscf_pbody
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rdx + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + own_nvars]
    jae 3f
    mov eax, 1
    shl eax, cl
    mov byte ptr [r8 + rsi], al
3:  inc ecx
    movsxd rdx, dword ptr [rdx + NODE_OFF_NEXT]
    jmp .Lscf_ploop

.Lscf_pbody:
    mov qword ptr [rip + own_sync_mask], 0
    mov eax, dword ptr [r13 + FN_OFF_NODE]
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [rax + NODE_OFF_B]
    call own_sync_scan

    mov rax, qword ptr [rip + own_sync_mask]
    lea rcx, [rip + g_fn_frees_mask]
    movzx edx, byte ptr [rcx + r12]
    or eax, edx
    cmp eax, edx
    je .Lscf_fn_next
    mov byte ptr [rcx + r12], al
    mov ebx, 1
.Lscf_fn_next:
    inc r12
    jmp .Lscf_fn

.Lscf_iter_end:
    test ebx, ebx
    jz .Lscf_done
    dec r15d
    jnz .Lscf_iter

.Lscf_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_sync_scan(rdi=node_idx): walks AST collecting freed param bits into own_sync_mask
own_sync_scan:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    cmp rdi, -1
    je .Loss_ret
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Loss_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;        je .Loss_list_a
    cmp eax, NODE_ARRAY_LIT;    je .Loss_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Loss_list_a
    cmp eax, NODE_ENUM_VAL;     je .Loss_list_a
    cmp eax, NODE_LET;          je .Loss_bind
    cmp eax, NODE_ASSIGN;       je .Loss_bind
    cmp eax, NODE_CALL;         je .Loss_call
    cmp eax, NODE_RETURN;       je .Loss_a
    cmp eax, NODE_EXPR_STMT;    je .Loss_a
    cmp eax, NODE_UNARY;        je .Loss_a
    cmp eax, NODE_CAST;         je .Loss_a
    cmp eax, NODE_INDEX;        je .Loss_a
    cmp eax, NODE_FIELD;        je .Loss_a
    cmp eax, NODE_FIELD_INIT;   je .Loss_a
    cmp eax, NODE_OPT_WRAP;     je .Loss_a
    cmp eax, NODE_RES_OK;       je .Loss_a
    cmp eax, NODE_RES_ERR;      je .Loss_a
    cmp eax, NODE_TRY_OP;       je .Loss_a
    cmp eax, NODE_AWAIT;        je .Loss_a
    cmp eax, NODE_BINARY;       je .Loss_ab
    cmp eax, NODE_WHILE;        je .Loss_ab
    cmp eax, NODE_INDEX_ASSIGN; je .Loss_ab
    cmp eax, NODE_FIELD_ASSIGN; je .Loss_ab
    cmp eax, NODE_COALESCE;     je .Loss_ab
    cmp eax, NODE_TRY;          je .Loss_ab
    cmp eax, NODE_IF;           je .Loss_abc
    cmp eax, NODE_FOR_RANGE;    je .Loss_abc
    cmp eax, NODE_FOR_EACH;     je .Loss_abc
    cmp eax, NODE_SLICE_EXPR;   je .Loss_abc
    cmp eax, NODE_FOR;          je .Loss_abcd
    cmp eax, NODE_METHOD;       je .Loss_method
    cmp eax, NODE_CALL_IND;     je .Loss_method
    cmp eax, NODE_SWITCH;       je .Loss_switch
    cmp eax, NODE_MATCH;        je .Loss_switch
    cmp eax, NODE_CASE;         je .Loss_case
    jmp .Loss_ret

.Loss_bind:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_sync_scan
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Loss_ret
    cmp rax, qword ptr [rip + g_node_count]; jae .Loss_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Loss_ret
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + own_nvars]; jae .Loss_ret
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + own_nvars]; jae .Loss_ret
    lea r8, [rip + own_sync_pbit]
    movzx eax, byte ptr [r8 + rcx]
    or byte ptr [r8 + rdx], al
    jmp .Loss_ret

.Loss_call:
    # Walk arguments first
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je 2f
    cmp rbx, qword ptr [rip + g_node_count]; jae 2f
    mov rdi, rbx; call own_sync_scan
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, BUILTIN_SYNC_ATOMIC_FREE; je .Loss_direct_free
    cmp eax, BUILTIN_SYNC_MUTEX_FREE;  je .Loss_direct_free
    cmp eax, BUILTIN_SYNC_CHAN_FREE;   je .Loss_direct_free
    cmp rax, qword ptr [rip + g_fn_count]
    jae .Loss_ret
    cmp rax, FN_MAX
    jae .Loss_ret
    lea rcx, [rip + g_fn_frees_mask]
    movzx r13d, byte ptr [rcx + rax]        # callee frees mask
    test r13d, r13d
    jz .Loss_ret
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor ecx, ecx                            # arg index k = 0..7
.Loss_carg:
    cmp rbx, -1; je .Loss_ret
    cmp ecx, 8; jae .Loss_ret
    cmp rbx, qword ptr [rip + g_node_count]; jae .Loss_ret
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, 1
    shl edx, cl
    test r13d, edx
    jz .Loss_cnext
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Loss_cnext
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + own_nvars]; jae .Loss_cnext
    lea r8, [rip + own_sync_pbit]
    movzx edx, byte ptr [r8 + rsi]
    or qword ptr [rip + own_sync_mask], rdx
.Loss_cnext:
    inc ecx
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Loss_carg

.Loss_direct_free:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Loss_ret
    cmp rax, qword ptr [rip + g_node_count]; jae .Loss_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Loss_ret
    mov esi, dword ptr [rax + NODE_OFF_SYM]
    cmp rsi, qword ptr [rip + own_nvars]; jae .Loss_ret
    lea r8, [rip + own_sync_pbit]
    movzx edx, byte ptr [r8 + rsi]
    or qword ptr [rip + own_sync_mask], rdx
    jmp .Loss_ret

.Loss_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Loss_ret
    cmp rbx, qword ptr [rip + g_node_count]; jae .Loss_ret
    mov rdi, rbx; call own_sync_scan
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Loss_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan; jmp .Loss_ret
.Loss_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_sync_scan; jmp .Loss_ret
.Loss_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call own_sync_scan; jmp .Loss_ret
.Loss_abcd:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call own_sync_scan
    mov rdi, qword ptr [r12 + NODE_OFF_D]; call own_sync_scan; jmp .Loss_ret
.Loss_method:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Loss_ret
    cmp rbx, qword ptr [rip + g_node_count]; jae .Loss_ret
    mov rdi, rbx; call own_sync_scan
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Loss_switch:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_sync_scan
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    cmp rbx, qword ptr [rip + g_node_count]; jae 2f
    mov rdi, rbx; call own_sync_scan
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; call own_sync_scan; jmp .Loss_ret
.Loss_case:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call own_sync_scan
.Loss_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Part 2: Snapshot Pool Helpers (own_state[N], own_sync_grp[N], own_async_task[N])
# ==============================================================================

# own_snap_alloc() -> rax (snapshot ptr in own_snap_pool, or 0 if pool full/N=0)
own_snap_alloc:
    mov rcx, qword ptr [rip + own_nvars]
    test rcx, rcx
    jz .Losa_none
    lea rdx, [rcx + rcx * 4]                # 5 * N bytes
    add rdx, 7
    and rdx, -8
    mov rax, qword ptr [rip + own_snap_sp]
    lea r8, [rax + rdx]
    cmp r8, OWN_SNAP_POOL_CAP
    ja .Losa_none
    mov qword ptr [rip + own_snap_sp], r8
    lea rcx, [rip + own_snap_pool]
    add rax, rcx
    ret
.Losa_none:
    xor eax, eax
    ret

# own_snap_save(rdi=snap_ptr): copy live state -> snap_ptr
own_snap_save:
    test rdi, rdi
    jz .Losv_ret
    mov rcx, qword ptr [rip + own_nvars]
    test rcx, rcx
    jz .Losv_ret
    lea rsi, [rip + own_state]
    xor edx, edx
1:  cmp rdx, rcx; jae 2f
    movzx eax, byte ptr [rsi + rdx]
    mov byte ptr [rdi + rdx], al
    inc rdx
    jmp 1b
2:  add rdi, rcx
    lea rsi, [rip + own_sync_grp]
    xor edx, edx
3:  cmp rdx, rcx; jae 4f
    movzx eax, word ptr [rsi + rdx * 2]
    mov word ptr [rdi + rdx * 2], ax
    inc rdx
    jmp 3b
4:  lea rdi, [rdi + rcx * 2]
    lea rsi, [rip + own_async_task]
    xor edx, edx
5:  cmp rdx, rcx; jae .Losv_ret
    movzx eax, word ptr [rsi + rdx * 2]
    mov word ptr [rdi + rdx * 2], ax
    inc rdx
    jmp 5b
.Losv_ret:
    ret

# own_snap_restore(rdi=snap_ptr): copy snap_ptr -> live state
own_snap_restore:
    test rdi, rdi
    jz .Losr_ret
    mov rcx, qword ptr [rip + own_nvars]
    test rcx, rcx
    jz .Losr_ret
    lea rsi, [rip + own_state]
    xor edx, edx
1:  cmp rdx, rcx; jae 2f
    movzx eax, byte ptr [rdi + rdx]
    mov byte ptr [rsi + rdx], al
    inc rdx
    jmp 1b
2:  add rdi, rcx
    lea rsi, [rip + own_sync_grp]
    xor edx, edx
3:  cmp rdx, rcx; jae 4f
    movzx eax, word ptr [rdi + rdx * 2]
    mov word ptr [rsi + rdx * 2], ax
    inc rdx
    jmp 3b
4:  lea rdi, [rdi + rcx * 2]
    lea rsi, [rip + own_async_task]
    xor edx, edx
5:  cmp rdx, rcx; jae .Losr_ret
    movzx eax, word ptr [rdi + rdx * 2]
    mov word ptr [rsi + rdx * 2], ax
    inc rdx
    jmp 5b
.Losr_ret:
    ret

# own_join_byte(al=a, dl=b) -> al = lattice join(a, b)
own_join_byte:
    cmp al, dl
    je 9f
    cmp al, OWN_ST_MOVED;  je 1f
    cmp dl, OWN_ST_MOVED;  je 1f
    cmp al, OWN_ST_MMOVED; je 1f
    cmp dl, OWN_ST_MMOVED; je 1f
    cmp al, OWN_ST_FREED;  je 2f
    cmp dl, OWN_ST_FREED;  je 2f
    cmp al, OWN_ST_MFREED; je 2f
    cmp dl, OWN_ST_MFREED; je 2f
    xor eax, eax
    ret
1:  mov eax, OWN_ST_MMOVED
    ret
2:  mov eax, OWN_ST_MFREED
9:  ret

# own_snap_join_into_cur(rdi=snap_ptr) -> eax (1 if live state changed, 0 if unchanged)
own_snap_join_into_cur:
    xor r9d, r9d                            # changed = 0
    test rdi, rdi
    jz .Losj_ret
    mov rcx, qword ptr [rip + own_nvars]
    test rcx, rcx
    jz .Losj_ret
    lea rsi, [rip + own_state]
    xor r8d, r8d
1:  cmp r8, rcx; jae 2f
    movzx eax, byte ptr [rsi + r8]
    mov r10d, eax
    movzx edx, byte ptr [rdi + r8]
    call own_join_byte
    cmp eax, r10d
    je 11f
    mov byte ptr [rsi + r8], al
    mov r9d, 1
11: inc r8
    jmp 1b
2:  add rdi, rcx
    lea rsi, [rip + own_sync_grp]
    xor r8d, r8d
3:  cmp r8, rcx; jae 4f
    movzx eax, word ptr [rsi + r8 * 2]
    test eax, eax
    jnz 31f
    movzx edx, word ptr [rdi + r8 * 2]
    test edx, edx
    jz 31f
    mov word ptr [rsi + r8 * 2], dx
    mov r9d, 1
31: inc r8
    jmp 3b
4:  lea rdi, [rdi + rcx * 2]
    lea rsi, [rip + own_async_task]
    xor r8d, r8d
5:  cmp r8, rcx; jae .Losj_ret
    movzx eax, word ptr [rsi + r8 * 2]
    test eax, eax
    jnz 51f
    movzx edx, word ptr [rdi + r8 * 2]
    test edx, edx
    jz 51f
    mov word ptr [rsi + r8 * 2], dx
    mov r9d, 1
51: inc r8
    jmp 5b
.Losj_ret:
    mov eax, r9d
    ret

# own_join_cur_into_snap(rdi=snap_ptr, rsi=hit_flag_ptr):
# If *hit_flag_ptr == 0: *hit_flag_ptr = 1; snap = cur;
# Else: snap = join(snap, cur).
own_join_cur_into_snap:
    test rdi, rdi
    jz .Lojc_ret
    cmp qword ptr [rsi], 0
    jne .Lojc_merge
    mov qword ptr [rsi], 1
    jmp own_snap_save
.Lojc_merge:
    mov rcx, qword ptr [rip + own_nvars]
    test rcx, rcx
    jz .Lojc_ret
    lea rsi, [rip + own_state]
    xor r8d, r8d
1:  cmp r8, rcx; jae 2f
    movzx eax, byte ptr [rdi + r8]
    movzx edx, byte ptr [rsi + r8]
    call own_join_byte
    mov byte ptr [rdi + r8], al
    inc r8
    jmp 1b
2:  add rdi, rcx
    lea rsi, [rip + own_sync_grp]
    xor r8d, r8d
3:  cmp r8, rcx; jae 4f
    movzx eax, word ptr [rdi + r8 * 2]
    test eax, eax
    jnz 31f
    movzx edx, word ptr [rsi + r8 * 2]
    mov word ptr [rdi + r8 * 2], dx
31: inc r8
    jmp 3b
4:  lea rdi, [rdi + rcx * 2]
    lea rsi, [rip + own_async_task]
    xor r8d, r8d
5:  cmp r8, rcx; jae .Lojc_ret
    movzx eax, word ptr [rdi + r8 * 2]
    test eax, eax
    jnz 51f
    movzx edx, word ptr [rsi + r8 * 2]
    mov word ptr [rdi + r8 * 2], dx
51: inc r8
    jmp 5b
.Lojc_ret:
    ret

# ==============================================================================
# Part 3: Diagnostic Reporting & Variable State Helpers
# ==============================================================================

# own_report_moved(edi=use_tok, esi=move_tok_or_neg1) -> E0206
own_report_moved:
    cmp qword ptr [rip + own_silent], 0
    jne 1f
    xor r9d, r9d
    cmp esi, -1
    je 2f
    lea r9d, [esi + 1]
2:  lea rsi, [rip + .Le_moved_code]
    lea rdx, [rip + .Le_moved_title]
    lea rcx, [rip + .Le_moved_cause]
    lea r8, [rip + .Le_moved_help]
    jmp diag_report_fn
1:  ret

# own_report_sync_freed(edi=use_tok, esi=owner_def_tok_or_neg1) -> E0204
own_report_sync_freed:
    cmp qword ptr [rip + own_silent], 0
    jne 1f
    xor r9d, r9d
    cmp esi, -1
    je 2f
    lea r9d, [esi + 1]
2:  lea rsi, [rip + .Le_sync_lifetime_code]
    lea rdx, [rip + .Le_sync_lifetime_title]
    lea rcx, [rip + .Le_sync_lifetime_cause]
    lea r8, [rip + .Le_sync_lifetime_help]
    jmp diag_report_fn
1:  ret

# own_report_borrow(edi=site_tok, esi=var_def_tok_or_neg1) -> E0205
own_report_borrow:
    cmp qword ptr [rip + own_silent], 0
    jne 1f
    xor r9d, r9d
    cmp esi, -1
    je 2f
    lea r9d, [esi + 1]
2:  lea rsi, [rip + .Le_borrow_code]
    lea rdx, [rip + .Le_borrow_title]
    lea rcx, [rip + .Le_borrow_cause]
    lea r8, [rip + .Le_borrow_help]
    jmp diag_report_fn
1:  ret

# own_check_use_var(edi=vid, esi=use_tok): report E0206 if local owning container is moved/maybe-moved
own_check_use_var:
    cmp rdi, qword ptr [rip + own_nvars]
    jae 1f
    lea rax, [rip + own_kind]
    cmp byte ptr [rax + rdi], OWN_K_CONT
    jne 1f
    lea rax, [rip + own_state]
    movzx ecx, byte ptr [rax + rdi]
    cmp ecx, OWN_ST_MOVED;  je 2f
    cmp ecx, OWN_ST_MMOVED; jne 1f
2:  lea rdx, [rip + own_tok]
    mov eax, dword ptr [rdx + rdi * 4]
    mov edi, esi
    mov esi, eax
    jmp own_report_moved
1:  ret

# own_mark_moved_if_local(rdi=rhs_node_idx, rsi=skip_vid_or_neg1):
# If rhs is NODE_IDENT of a local owning container (and vid != skip_vid), mark MOVED.
own_mark_moved_if_local:
    cmp rdi, -1
    je 1f
    cmp rdi, qword ptr [rip + g_node_count]
    jae 1f
    mov rax, rdi
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne 1f
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + own_nvars]
    jae 1f
    cmp rcx, rsi
    je 1f
    lea rdx, [rip + own_kind]
    cmp byte ptr [rdx + rcx], OWN_K_CONT
    jne 1f
    lea rdx, [rip + own_state]
    cmp byte ptr [rdx + rcx], OWN_ST_LIVE
    jne 2f
    mov r8d, dword ptr [rax + NODE_OFF_TOK]
    lea r9, [rip + own_tok]
    mov dword ptr [r9 + rcx * 4], r8d
2:  mov byte ptr [rdx + rcx], OWN_ST_MOVED
1:  ret

# own_check_mut_async(edi=vid, esi=mut_tok): report E0205 if vid is borrowed by an unawaited task
own_check_mut_async:
    cmp rdi, qword ptr [rip + own_nvars]
    jae 1f
    lea rax, [rip + own_async_task]
    movzx ecx, word ptr [rax + rdi * 2]
    test ecx, ecx
    jz 1f
    cmp ecx, 0xFFFE
    je 1f
    lea rdx, [rip + own_def_tok]
    mov eax, dword ptr [rdx + rdi * 4]
    mov edi, esi
    mov esi, eax
    jmp own_report_borrow
1:  ret

# own_check_exit_async(): report E0205 for any local still borrowed by an unawaited async task
own_check_exit_async:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    xor ebx, ebx
    mov r12, qword ptr [rip + own_nvars]
.Lcea_loop:
    cmp rbx, r12
    jae .Lcea_done
    lea rax, [rip + own_async_task]
    movzx ecx, word ptr [rax + rbx * 2]
    test ecx, ecx
    jz .Lcea_next
    cmp ecx, 0xFFFE
    je .Lcea_next
    lea rdx, [rip + own_async_tok]
    mov edi, dword ptr [rdx + rbx * 4]
    lea rdx, [rip + own_def_tok]
    mov esi, dword ptr [rdx + rbx * 4]
    call own_report_borrow
    cmp qword ptr [rip + own_silent], 0
    jne .Lcea_next
    lea rax, [rip + own_async_task]
    mov word ptr [rax + rbx * 2], 0xFFFE
.Lcea_next:
    inc rbx
    jmp .Lcea_loop
.Lcea_done:
    pop r12
    pop rbx
    leave
    ret

# own_check_reassign_task(edi=lhs_vid, esi=assign_tok, rdx=rhs_node_idx):
# Report E0205 if reassigning a Future<T> variable that still holds active async borrows.
own_check_reassign_task:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    cmp rdi, qword ptr [rip + own_nvars]
    jae .Lcrt_done
    # Skip self-assignment `t = t`
    cmp rdx, -1
    je .Lcrt_scan
    cmp rdx, qword ptr [rip + g_node_count]
    jae .Lcrt_scan
    mov rax, rdx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lcrt_scan
    cmp dword ptr [rax + NODE_OFF_SYM], edi
    je .Lcrt_done
.Lcrt_scan:
    lea r12d, [edi + 1]
    mov r13d, esi
    mov r14, qword ptr [rip + own_nvars]
    xor ebx, ebx
.Lcrt_loop:
    cmp rbx, r14
    jae .Lcrt_done
    lea rax, [rip + own_async_task]
    movzx ecx, word ptr [rax + rbx * 2]
    cmp ecx, r12d
    jne .Lcrt_next
    mov edi, r13d
    lea rdx, [rip + own_def_tok]
    mov esi, dword ptr [rdx + rbx * 4]
    call own_report_borrow
    lea rax, [rip + own_async_task]
    mov word ptr [rax + rbx * 2], 0xFFFF
    cmp qword ptr [rip + own_silent], 0
    jne .Lcrt_next
    mov word ptr [rax + rbx * 2], 0xFFFE
.Lcrt_next:
    inc rbx
    jmp .Lcrt_loop
.Lcrt_done:
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_retag_pending_task(edi=lhs_vid): commit pending 0xFFFD async borrows to lhs_vid + 1
own_retag_pending_task:
    mov rcx, qword ptr [rip + own_nvars]
    cmp rdi, rcx; jae 9f
    lea edx, [edi + 1]
    lea r9, [rip + own_async_task]
    xor eax, eax
1:  cmp rax, rcx; jae 9f
    cmp word ptr [r9 + rax * 2], 0xFFFD
    jne 2f
    mov word ptr [r9 + rax * 2], dx
2:  inc rax
    jmp 1b
9:  ret

# own_transfer_task(edi=src_vid, esi=dst_vid): move task handle ownership src -> dst
own_transfer_task:
    mov rcx, qword ptr [rip + own_nvars]
    cmp rdi, rcx; jae 9f
    cmp rsi, rcx; jae 9f
    lea rax, [rip + own_kind]
    cmp byte ptr [rax + rdi], OWN_K_TASK
    jne 9f
    mov byte ptr [rax + rsi], OWN_K_TASK
    lea edx, [edi + 1]
    lea r8d, [esi + 1]
    lea r9, [rip + own_async_task]
    xor eax, eax
1:  cmp rax, rcx; jae 9f
    cmp word ptr [r9 + rax * 2], dx
    jne 2f
    mov word ptr [r9 + rax * 2], r8w
2:  inc rax
    jmp 1b
9:  ret

# ==============================================================================
# Part 4: Path Extraction, Disjoint-Field Overlap & Mutability Classification
# ==============================================================================

# own_extract_path(rdi=expr_node_idx, rsi=out_24b)
# Unwraps NODE_SLICE_EXPR, NODE_FIELD, NODE_INDEX down to NODE_IDENT/NODE_OPT_UNWRAP.
own_extract_path:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    sub rsp, 32                             # tmp stack of up to 8 field offsets (32 bytes)

    mov r12, rsi                            # out_24b
    mov dword ptr [r12 + OWN_ARG_ROOT], -1
    mov dword ptr [r12 + OWN_ARG_DEPTH], 0
    xor r13d, r13d                          # collected field count (outer-to-inner)
    mov rbx, rdi

.Loep_walk:
    cmp rbx, -1
    je .Loep_done
    cmp rbx, qword ptr [rip + g_node_count]
    jae .Loep_done
    mov rax, rbx
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]

    cmp ecx, NODE_SLICE_EXPR
    je .Loep_unwrap_a
    cmp ecx, NODE_FIELD
    je .Loep_field
    cmp ecx, NODE_INDEX
    je .Loep_index
    cmp ecx, NODE_IDENT
    je .Loep_ident
    cmp ecx, NODE_OPT_UNWRAP
    je .Loep_ident
    jmp .Loep_done

.Loep_unwrap_a:
    # x[a..b] accesses elements of x (wildcard depth = 0 overlaps whole x)
    xor r13d, r13d
    mov rbx, qword ptr [rax + NODE_OFF_A]
    jmp .Loep_walk

.Loep_field:
    cmp r13d, 8
    jae 1f
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    mov dword ptr [rsp + r13 * 4], edx
    inc r13d
1:  mov rbx, qword ptr [rax + NODE_OFF_A]
    jmp .Loep_walk

.Loep_index:
    # NODE_INDEX directly stores root array/vec/slice var_id in SYM
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + own_nvars]
    jae .Loep_done
    mov dword ptr [r12 + OWN_ARG_ROOT], edx
    # Indexing is dynamic, so push a wildcard offset (overlaps whole container & other indices)
    mov dword ptr [r12 + OWN_ARG_DEPTH], 1
    mov dword ptr [r12 + OWN_ARG_FIELDS], 0xFFFFFFFF
    jmp .Loep_done

.Loep_ident:
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp rdx, qword ptr [rip + own_nvars]
    jae .Loep_done
    mov dword ptr [r12 + OWN_ARG_ROOT], edx
    # Reverse collected offsets (rsp[r13-1 .. 0]) into out->fields[0..min(r13,4)-1]
    xor ecx, ecx
.Loep_rev:
    test r13d, r13d
    jz .Loep_rev_done
    cmp ecx, 4
    jae .Loep_rev_done
    dec r13d
    mov edx, dword ptr [rsp + r13 * 4]
    mov dword ptr [r12 + OWN_ARG_FIELDS + rcx * 4], edx
    inc ecx
    jmp .Loep_rev
.Loep_rev_done:
    mov dword ptr [r12 + OWN_ARG_DEPTH], ecx

.Loep_done:
    add rsp, 32
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_paths_overlap(rdi=path1, rsi=path2) -> eax (1 if overlapping, 0 if disjoint)
own_paths_overlap:
    mov eax, dword ptr [rdi + OWN_ARG_ROOT]
    cmp eax, -1
    je .Lopo_no
    cmp eax, dword ptr [rsi + OWN_ARG_ROOT]
    jne .Lopo_no
    mov ecx, dword ptr [rdi + OWN_ARG_DEPTH]
    mov edx, dword ptr [rsi + OWN_ARG_DEPTH]
    cmp ecx, edx
    cmova ecx, edx                          # n = min(d1, d2)
    xor r8d, r8d
.Lopo_loop:
    cmp r8d, ecx
    jae .Lopo_yes
    mov eax, dword ptr [rdi + OWN_ARG_FIELDS + r8 * 4]
    cmp eax, 0xFFFFFFFF
    je .Lopo_next
    mov edx, dword ptr [rsi + OWN_ARG_FIELDS + r8 * 4]
    cmp edx, 0xFFFFFFFF
    je .Lopo_next
    cmp eax, edx
    jne .Lopo_no
.Lopo_next:
    inc r8d
    jmp .Lopo_loop
.Lopo_yes:
    mov eax, 1
    ret
.Lopo_no:
    xor eax, eax
    ret

# own_is_mut_method(edi=BUILTIN_* sym) -> eax (1 if method mutates receiver, else 0)
own_is_mut_method:
    cmp edi, BUILTIN_VEC_PUSH;       je 1f
    cmp edi, BUILTIN_VEC_POP;        je 1f
    cmp edi, BUILTIN_VEC_CLEAR;      je 1f
    cmp edi, BUILTIN_VEC_SORT;       je 1f
    cmp edi, BUILTIN_VEC_REVERSE;    je 1f
    cmp edi, BUILTIN_VEC_FILL;       je 1f
    cmp edi, BUILTIN_VEC_RESERVE;    je 1f
    cmp edi, BUILTIN_VEC_RESIZE;     je 1f
    cmp edi, BUILTIN_VEC_EXTEND;     je 1f
    cmp edi, BUILTIN_SB_APPEND;      je 1f
    cmp edi, BUILTIN_SB_APPEND_BYTE; je 1f
    cmp edi, BUILTIN_SB_APPEND_INT;  je 1f
    cmp edi, BUILTIN_SB_CLEAR;       je 1f
    cmp edi, BUILTIN_MAP_SET;        je 1f
    cmp edi, BUILTIN_MAP_REMOVE;     je 1f
    cmp edi, BUILTIN_MAP_CLEAR;      je 1f
    cmp edi, BUILTIN_SET_ADD;        je 1f
    xor eax, eax
    ret
1:  mov eax, 1
    ret

# own_is_byref_type(edi=type_id) -> eax (1 if passed by reference/slice, 0 if scalar by value)
own_is_byref_type:
    movzx ecx, dil
    cmp ecx, TY_SLICE_BASE
    jb 1f
    cmp ecx, TY_ARRAY_BASE + 16
    jb 2f                                   # slice or fixed array
1:  call ty_agg_size
    test eax, eax
    jz 3f
2:  mov eax, 1
    ret
3:  xor eax, eax
    ret

# own_builtin_arg_kind(edi=BUILTIN_* sym, esi=arg_idx) -> eax (0=val, 1=shared, 2=mut)
own_builtin_arg_kind:
    cmp edi, BUILTIN_PROD_BASE
    jb .Lbak_nonprod
    cmp edi, BUILTIN_PROD_LAST
    ja .Lbak_nonprod
    cmp esi, 6
    jae .Lbak_zero
    sub edi, BUILTIN_PROD_BASE
    shl rdi, 3
    lea rcx, [rip + .Lprod_sema_tab]
    add rdi, rcx
    movzx eax, byte ptr [rdi + rsi + 2]
    cmp eax, 4; je .Lbak_mut
    cmp eax, 3; je .Lbak_sh
    jmp .Lbak_zero
.Lbak_nonprod:
    cmp edi, BUILTIN_NET_RECV_BYTES;     je .Lbak_mut1
    cmp edi, BUILTIN_FS_READ;            je .Lbak_mut1
    cmp edi, BUILTIN_FS_READ_BYTES;      je .Lbak_mut1
    cmp edi, BUILTIN_UEFI_READ_BYTES;    je .Lbak_mut1
    cmp edi, BUILTIN_NET_EPOLL_WAIT;     je .Lbak_mut1
    cmp edi, BUILTIN_NET_WRITE_U32BE;    je .Lbak_mut0
    cmp edi, BUILTIN_NET_WRITE_U64BE;    je .Lbak_mut0
    cmp edi, BUILTIN_NET_UDP_RECV_FROM;  je .Lbak_mut12
    cmp edi, BUILTIN_NET_UDP_RECV_BATCH; je .Lbak_mut123
    cmp edi, BUILTIN_NET_SEND_BYTES;     je .Lbak_sh1
    cmp edi, BUILTIN_FS_WRITE;           je .Lbak_sh1
    cmp edi, BUILTIN_FS_WRITE_BYTES;     je .Lbak_sh1
    cmp edi, BUILTIN_FS_WRITE_EXEC;      je .Lbak_sh1
    cmp edi, BUILTIN_NET_FIND_HDR;       je .Lbak_sh0
    cmp edi, BUILTIN_NET_READ_U32BE;     je .Lbak_sh0
    cmp edi, BUILTIN_NET_READ_U64BE;     je .Lbak_sh0
    cmp edi, BUILTIN_NET_EQ_BYTES;       je .Lbak_sh0
    cmp edi, BUILTIN_NET_UDP_SEND_BYTES; je .Lbak_sh13
    cmp edi, BUILTIN_NET_UDP_SEND_BATCH; je .Lbak_sh123
    jmp .Lbak_zero
.Lbak_mut0:
    test esi, esi; jz .Lbak_mut; jmp .Lbak_zero
.Lbak_mut1:
    cmp esi, 1; je .Lbak_mut; jmp .Lbak_zero
.Lbak_mut12:
    cmp esi, 1; je .Lbak_mut
    cmp esi, 2; je .Lbak_mut
    jmp .Lbak_zero
.Lbak_mut123:
    cmp esi, 1; je .Lbak_mut
    cmp esi, 2; je .Lbak_mut
    cmp esi, 3; je .Lbak_mut
    jmp .Lbak_zero
.Lbak_sh0:
    test esi, esi; jz .Lbak_sh; jmp .Lbak_zero
.Lbak_sh1:
    cmp esi, 1; je .Lbak_sh; jmp .Lbak_zero
.Lbak_sh13:
    cmp esi, 1; je .Lbak_sh
    cmp esi, 3; je .Lbak_sh
    jmp .Lbak_zero
.Lbak_sh123:
    cmp esi, 1; je .Lbak_sh
    cmp esi, 2; je .Lbak_sh
    cmp esi, 3; je .Lbak_sh
    jmp .Lbak_zero
.Lbak_mut:
    mov eax, 2
    ret
.Lbak_sh:
    mov eax, 1
    ret
.Lbak_zero:
    xor eax, eax
    ret

# own_scan_nested_mut(rdi=expr_node_idx, rsi=target_path_ptr) -> eax (1 if nested mut overlaps target)
own_scan_nested_mut:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # 24B scratch path

    cmp rdi, -1
    je .Lsnm_no
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Lsnm_no

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov r13, rsi                            # target_path_ptr
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_CALL;         je .Lsnm_call
    cmp eax, NODE_METHOD;       je .Lsnm_method
    cmp eax, NODE_CALL_IND;     je .Lsnm_call_ind
    cmp eax, NODE_UNARY;        je .Lsnm_a
    cmp eax, NODE_CAST;         je .Lsnm_a
    cmp eax, NODE_INDEX;        je .Lsnm_a
    cmp eax, NODE_FIELD;        je .Lsnm_a
    cmp eax, NODE_FIELD_INIT;   je .Lsnm_a
    cmp eax, NODE_OPT_WRAP;     je .Lsnm_a
    cmp eax, NODE_RES_OK;       je .Lsnm_a
    cmp eax, NODE_RES_ERR;      je .Lsnm_a
    cmp eax, NODE_TRY_OP;       je .Lsnm_a
    cmp eax, NODE_AWAIT;        je .Lsnm_a
    cmp eax, NODE_BINARY;       je .Lsnm_ab
    cmp eax, NODE_COALESCE;     je .Lsnm_ab
    cmp eax, NODE_SLICE_EXPR;   je .Lsnm_abc
    cmp eax, NODE_ARRAY_LIT;    je .Lsnm_list_a
    cmp eax, NODE_STRUCT_LIT;   je .Lsnm_list_a
    cmp eax, NODE_ENUM_VAL;     je .Lsnm_list_a
    cmp eax, NODE_MATCH;        je .Lsnm_match
    cmp eax, NODE_CASE;         je .Lsnm_c
    jmp .Lsnm_no

.Lsnm_call:
    mov r14d, dword ptr [r12 + NODE_OFF_SYM]
    cmp r14, qword ptr [rip + g_fn_count]
    jae .Lsnm_call_bi
    # User/extern function call: check every MUT param arg against target_path
    mov rax, r14
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lsnm_list_a
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # NODE_PARAM idx
    mov rbx, qword ptr [r12 + NODE_OFF_A]   # arg idx
.Lsnm_cu_loop:
    cmp rbx, -1; je .Lsnm_list_a
    cmp r15, -1; je .Lsnm_list_a
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lsnm_list_a
    cmp r15, qword ptr [rip + g_node_count]; jae .Lsnm_list_a
    mov rdx, r15; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    test dword ptr [rdx + NODE_OFF_FLAGS], FLAG_MUT
    jnz .Lsnm_cu_chk
    movzx ecx, byte ptr [rdx + NODE_OFF_TYPE]
    cmp ecx, TY_MSLICE_BASE; jb .Lsnm_cu_next
    cmp ecx, TY_ARRAY_BASE;  jae .Lsnm_cu_next
.Lsnm_cu_chk:
    mov rdi, rbx
    mov rsi, rsp
    call own_extract_path
    mov rdi, rsp
    mov rsi, r13
    call own_paths_overlap
    test eax, eax
    jnz .Lsnm_yes
.Lsnm_cu_next:
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsnm_cu_loop

.Lsnm_call_bi:
    # Builtin call: check any arg with own_builtin_arg_kind == 2
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d                          # arg_idx
.Lsnm_bi_loop:
    cmp rbx, -1; je .Lsnm_list_a
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lsnm_list_a
    mov edi, r14d
    mov esi, r15d
    call own_builtin_arg_kind
    cmp eax, 2
    jne .Lsnm_bi_next
    mov rdi, rbx
    mov rsi, rsp
    call own_extract_path
    mov rdi, rsp
    mov rsi, r13
    call own_paths_overlap
    test eax, eax
    jnz .Lsnm_yes
.Lsnm_bi_next:
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lsnm_bi_loop

.Lsnm_method:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call own_is_mut_method
    test eax, eax
    jz .Lsnm_m_rec
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    call own_extract_path
    mov rdi, rsp
    mov rsi, r13
    call own_paths_overlap
    test eax, eax
    jnz .Lsnm_yes
.Lsnm_m_rec:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je .Lsnm_no
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lsnm_no
    mov rdi, rbx; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Lsnm_call_ind:
    mov eax, dword ptr [r12 + NODE_OFF_C]
    sub eax, TY_FN_BASE
    cmp eax, FNTYPE_MAX
    jae .Lsnm_m_rec
    shl rax, FNTYPE_SHIFT
    lea r14, [rip + g_fntypes]
    add r14, rax
    mov rbx, qword ptr [r12 + NODE_OFF_B]
    xor r15d, r15d
.Lsnm_ci_loop:
    cmp rbx, -1; je .Lsnm_m_rec
    cmp r15d, dword ptr [r14 + FNTYPE_OFF_NPARAMS]; jae .Lsnm_m_rec
    cmp r15d, 4; jae .Lsnm_m_rec
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lsnm_m_rec
    movzx ecx, byte ptr [r14 + FNTYPE_OFF_PTYPES + r15 * 4]
    cmp ecx, TY_MSLICE_BASE; jb .Lsnm_ci_next
    cmp ecx, TY_ARRAY_BASE;  jae .Lsnm_ci_next
    mov rdi, rbx; mov rsi, rsp; call own_extract_path
    mov rdi, rsp; mov rsi, r13; call own_paths_overlap
    test eax, eax; jnz .Lsnm_yes
.Lsnm_ci_next:
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lsnm_ci_loop

.Lsnm_list_a:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lsnm_no
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lsnm_no
    mov rdi, rbx; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
.Lsnm_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call own_scan_nested_mut
    jmp .Lsnm_ret
.Lsnm_c:
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call own_scan_nested_mut
    jmp .Lsnm_ret
.Lsnm_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call own_scan_nested_mut
    jmp .Lsnm_ret
.Lsnm_abc:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call own_scan_nested_mut
    jmp .Lsnm_ret
.Lsnm_match:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    cmp rbx, qword ptr [rip + g_node_count]; jae 2f
    mov rdi, rbx; mov rsi, r13; call own_scan_nested_mut
    test eax, eax; jnz .Lsnm_yes
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b
2:  mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call own_scan_nested_mut
    jmp .Lsnm_ret
.Lsnm_yes:
    mov eax, 1
    jmp .Lsnm_ret
.Lsnm_no:
    xor eax, eax
.Lsnm_ret:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Part 5: Unified Call Overlap, Sync & Async Checks
# ==============================================================================

# own_verify_args_array(rdi=args_buf, esi=argc, edx=flags)
# flags bit 0 (1): skip direct pairwise overlap (memmove-safe builtins)
# flags bit 1 (2): skip nested-MUT scan (NODE_METHOD two-phase borrow)
# Checks pairwise argument overlap (unless bit 0 set) AND nested MUT calls in later args
# (unless bit 1 set), plus async-borrow mutation checks for all MUT args.
own_verify_args_array:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 32                             # [rsp+0]=reported_mask, [rsp+8]=flags

    mov r12, rdi                            # args_buf
    mov r13d, esi                           # argc
    mov qword ptr [rsp + 0], 0              # reported_mask (bits 0..31)
    mov qword ptr [rsp + 8], rdx

    test edx, 1
    jnz .Lvaa_nested

    # 1. Direct pairwise overlap check
    xor r14d, r14d                          # i = 0
.Lvaa_i:
    cmp r14d, r13d
    jae .Lvaa_nested
    imul rax, r14, OWN_ARG_SIZE
    lea rbx, [r12 + rax]                    # &args[i]
    cmp byte ptr [rbx + OWN_ARG_KIND], 0
    je .Lvaa_inext
    cmp dword ptr [rbx + OWN_ARG_ROOT], -1
    je .Lvaa_inext

    lea r15d, [r14d + 1]                    # j = i + 1
.Lvaa_j:
    cmp r15d, r13d
    jae .Lvaa_inext
    imul rax, r15, OWN_ARG_SIZE
    lea rcx, [r12 + rax]                    # &args[j]
    cmp byte ptr [rcx + OWN_ARG_KIND], 0
    je .Lvaa_jnext
    cmp dword ptr [rcx + OWN_ARG_ROOT], -1
    je .Lvaa_jnext
    # At least one of i, j must be MUT (kind == 2)
    cmp byte ptr [rbx + OWN_ARG_KIND], 2
    je .Lvaa_chk_ov
    cmp byte ptr [rcx + OWN_ARG_KIND], 2
    jne .Lvaa_jnext
.Lvaa_chk_ov:
    push rcx
    mov rdi, rbx
    mov rsi, rcx
    call own_paths_overlap
    pop rcx
    test eax, eax
    jz .Lvaa_jnext
    # Conflict! Choose diagnostic token: prefer slice arg token (matches vec_borrow_fail & selfhost_diagnostics),
    # otherwise the second conflicting argument token.
    movzx eax, byte ptr [rbx + OWN_ARG_SLICE]
    movzx edx, byte ptr [rcx + OWN_ARG_SLICE]
    mov edi, dword ptr [rcx + OWN_ARG_TOK]
    test eax, eax
    jz 1f
    test edx, edx
    jnz 1f
    mov edi, dword ptr [rbx + OWN_ARG_TOK]
1:  mov eax, dword ptr [rbx + OWN_ARG_ROOT]
    lea rdx, [rip + own_def_tok]
    mov esi, dword ptr [rdx + rax * 4]
    call own_report_borrow
    bts qword ptr [rsp + 0], r14
    bts qword ptr [rsp + 0], r15
.Lvaa_jnext:
    inc r15d
    jmp .Lvaa_j
.Lvaa_inext:
    inc r14d
    jmp .Lvaa_i

    # 2. Nested MUT call in later argument j > i overlapping earlier borrowed arg i
.Lvaa_nested:
    mov rax, qword ptr [rsp + 8]
    test eax, 2
    jnz .Lvaa_async_mut
    xor r14d, r14d
.Lvaa_ni:
    cmp r14d, r13d
    jae .Lvaa_async_mut
    bt qword ptr [rsp + 0], r14
    jc .Lvaa_ninext                         # already reported conflict on arg i
    imul rax, r14, OWN_ARG_SIZE
    lea rbx, [r12 + rax]
    cmp byte ptr [rbx + OWN_ARG_KIND], 0
    je .Lvaa_ninext
    mov eax, dword ptr [rbx + OWN_ARG_ROOT]
    cmp eax, -1
    je .Lvaa_ninext
    # Only heap-backed containers (Vec/Map/Set/StringBuilder) can reallocate while evaluating a later argument;
    # fixed-length slices (e.g. ir: i64[], mem: u8[]) keep stable {ptr, len} across nested calls.
    cmp rax, qword ptr [rip + own_nvars]
    jae .Lvaa_ninext
    lea rcx, [rip + own_kind]
    cmp byte ptr [rcx + rax], OWN_K_CONT
    jne .Lvaa_ninext
    lea r15d, [r14d + 1]
.Lvaa_nj:
    cmp r15d, r13d
    jae .Lvaa_ninext
    imul rax, r15, OWN_ARG_SIZE
    mov rdi, qword ptr [r12 + rax + OWN_ARG_NODE]
    mov rsi, rbx
    call own_scan_nested_mut
    test eax, eax
    jz .Lvaa_njnext
    mov edi, dword ptr [rbx + OWN_ARG_TOK]
    mov eax, dword ptr [rbx + OWN_ARG_ROOT]
    lea rdx, [rip + own_def_tok]
    mov esi, dword ptr [rdx + rax * 4]
    call own_report_borrow
    jmp .Lvaa_ninext
.Lvaa_njnext:
    inc r15d
    jmp .Lvaa_nj
.Lvaa_ninext:
    inc r14d
    jmp .Lvaa_ni

    # 3. Rule 5: any MUT arg mutating a variable borrowed by an unawaited async task
.Lvaa_async_mut:
    xor r14d, r14d
.Lvaa_am:
    cmp r14d, r13d
    jae .Lvaa_done
    imul rax, r14, OWN_ARG_SIZE
    lea rbx, [r12 + rax]
    cmp byte ptr [rbx + OWN_ARG_KIND], 2
    jne .Lvaa_amnext
    mov edi, dword ptr [rbx + OWN_ARG_ROOT]
    cmp edi, -1
    je .Lvaa_amnext
    mov esi, dword ptr [rbx + OWN_ARG_TOK]
    call own_check_mut_async
.Lvaa_amnext:
    inc r14d
    jmp .Lvaa_am

.Lvaa_done:
    add rsp, 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_check_call_node(rdi=NODE_CALL ptr)
own_check_call_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 32  # [rsp+0..1279]=args, [rsp+1280]=saved_bind_task

    mov r12, rdi
    # Consume outer own_bind_task before walking argument subexpressions!
    mov rax, qword ptr [rip + own_bind_task]
    mov qword ptr [rsp + OWN_MAX_ARGS * OWN_ARG_SIZE], rax
    mov qword ptr [rip + own_bind_task], -1

    # 1. Walk all argument expressions left-to-right (use-after-move, nested calls, sync ops)
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lccn_walk:
    cmp rbx, -1; je .Lccn_collect
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lccn_collect
    mov rdi, rbx
    call own_walk_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lccn_walk

.Lccn_collect:
    mov r14d, dword ptr [r12 + NODE_OFF_SYM]
    xor r13d, r13d                          # argc = 0
    cmp r14, qword ptr [rip + g_fn_count]
    jae .Lccn_col_bi

    # --- User / method / generic / pipeline / imported / recursive / async / extern "C" call ---
    mov rax, r14; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lccn_done
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r15, qword ptr [rax + NODE_OFF_A]   # NODE_PARAM idx
    mov rbx, qword ptr [r12 + NODE_OFF_A]   # arg idx
.Lccn_cu_loop:
    cmp rbx, -1; je .Lccn_cu_verify
    cmp r13d, OWN_MAX_ARGS; jae .Lccn_cu_verify
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lccn_cu_verify
    imul rax, r13, OWN_ARG_SIZE
    lea rcx, [rsp + rax]                    # &args[r13]
    mov qword ptr [rcx + OWN_ARG_NODE], rbx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [rcx + OWN_ARG_TOK], edx
    mov byte ptr [rcx + OWN_ARG_KIND], 0
    mov byte ptr [rcx + OWN_ARG_SLICE], 0
    mov dword ptr [rcx + OWN_ARG_ROOT], -1
    mov dword ptr [rcx + OWN_ARG_DEPTH], 0

    cmp r15, -1; je .Lccn_cu_next
    cmp r15, qword ptr [rip + g_node_count]; jae .Lccn_cu_next
    mov rdx, r15; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rdx + NODE_OFF_TYPE]
    mov esi, dword ptr [rdx + NODE_OFF_FLAGS]
    # Check slice param
    movzx eax, dil
    cmp eax, TY_SLICE_BASE; jb .Lccn_cu_nsl
    cmp eax, TY_ARRAY_BASE; jae .Lccn_cu_nsl
    mov byte ptr [rcx + OWN_ARG_SLICE], 1
    cmp eax, TY_MSLICE_BASE; jb .Lccn_cu_sh
    jmp .Lccn_cu_mut
.Lccn_cu_nsl:
    test esi, FLAG_MUT
    jnz .Lccn_cu_mut
    push rcx
    call own_is_byref_type
    pop rcx
    test eax, eax
    jz .Lccn_cu_next
.Lccn_cu_sh:
    mov byte ptr [rcx + OWN_ARG_KIND], 1
    jmp .Lccn_cu_path
.Lccn_cu_mut:
    mov byte ptr [rcx + OWN_ARG_KIND], 2
.Lccn_cu_path:
    push rcx
    mov rdi, rbx
    mov rsi, rcx
    call own_extract_path
    pop rcx
.Lccn_cu_next:
    inc r13d
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    cmp r15, -1; je .Lccn_cu_loop
    mov rax, r15; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lccn_cu_loop

.Lccn_cu_verify:
    mov rdi, rsp
    mov esi, r13d
    xor edx, edx                            # do NOT skip direct overlap for user/extern calls
    call own_verify_args_array

    # Rule 2: interprocedural sync handle frees via g_fn_frees_mask[r14]
    cmp r14, FN_MAX
    jae .Lccn_cu_async
    lea rax, [rip + g_fn_frees_mask]
    movzx r15d, byte ptr [rax + r14]
    test r15d, r15d
    jz .Lccn_cu_async
    mov rbx, qword ptr [r12 + NODE_OFF_A]
    xor ecx, ecx
.Lccn_sf_loop:
    cmp rbx, -1; je .Lccn_cu_async
    cmp ecx, 8; jae .Lccn_cu_async
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lccn_cu_async
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, 1; shl edx, cl
    test r15d, edx
    jz .Lccn_sf_next
    push rax
    push rcx
    mov rdi, rax
    mov esi, 1                              # is_free = 1
    call own_sync_use_arg
    pop rcx
    pop rax
.Lccn_sf_next:
    inc ecx
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lccn_sf_loop

.Lccn_cu_async:
    # Rule 5: unfused async call borrowing by-ref arguments
    mov rax, r14; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Lccn_done
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jnz .Lccn_done                          # fused `await asyncFn(...)` -> synchronous!
    mov r15, qword ptr [rsp + OWN_MAX_ARGS * OWN_ARG_SIZE]  # saved_bind_task (-1 if unbound)
    xor ebx, ebx
.Lccn_as_loop:
    cmp ebx, r13d
    jae .Lccn_done
    imul rax, rbx, OWN_ARG_SIZE
    lea rcx, [rsp + rax]
    cmp byte ptr [rcx + OWN_ARG_KIND], 0
    je .Lccn_as_next
    mov eax, dword ptr [rcx + OWN_ARG_ROOT]
    cmp eax, -1
    je .Lccn_as_next
    cmp rax, qword ptr [rip + own_nvars]
    jae .Lccn_as_next
    cmp r15, -1
    je .Lccn_as_unbound
    # Bind borrowed var `eax` to pending sentinel 0xFFFD (or preserve existing lhs borrow for Rule 5b)
    mov ecx, r15d
    and ecx, 0xFFFF
    inc ecx                                 # lhs_vid + 1
    lea r8, [rip + own_async_task]
    movzx edx, word ptr [r8 + rax * 2]
    cmp edx, ecx
    je .Lccn_as_next                        # keep lhs_vid + 1 intact so own_check_reassign_task reports E0205
    mov word ptr [r8 + rax * 2], 0xFFFD
    mov edx, dword ptr [r12 + NODE_OFF_TOK]
    lea r8, [rip + own_async_tok]
    mov dword ptr [r8 + rax * 4], edx
    jmp .Lccn_as_next
.Lccn_as_unbound:
    mov edi, dword ptr [rcx + OWN_ARG_TOK]
    lea r8, [rip + own_def_tok]
    mov esi, dword ptr [r8 + rax * 4]
    call own_report_borrow
.Lccn_as_next:
    inc ebx
    jmp .Lccn_as_loop

    # --- Builtin call (SYM >= BUILTIN_BASE) ---
.Lccn_col_bi:
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lccn_bi_loop:
    cmp rbx, -1; je .Lccn_bi_verify
    cmp r13d, OWN_MAX_ARGS; jae .Lccn_bi_verify
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lccn_bi_verify
    imul rax, r13, OWN_ARG_SIZE
    lea rcx, [rsp + rax]
    mov qword ptr [rcx + OWN_ARG_NODE], rbx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [rcx + OWN_ARG_TOK], edx
    mov byte ptr [rcx + OWN_ARG_SLICE], 0
    mov dword ptr [rcx + OWN_ARG_ROOT], -1
    mov dword ptr [rcx + OWN_ARG_DEPTH], 0
    push rcx
    mov edi, r14d
    mov esi, r13d
    call own_builtin_arg_kind
    pop rcx
    mov byte ptr [rcx + OWN_ARG_KIND], al
    test al, al
    jz .Lccn_bi_next
    push rcx
    mov rdi, rbx
    mov rsi, rcx
    call own_extract_path
    pop rcx
.Lccn_bi_next:
    inc r13d
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lccn_bi_loop

.Lccn_bi_verify:
    # Stream operations evaluate the scalar offset/count before taking
    # the buffer address. The emitter reloads Vec storage at that point.
    mov edx, 2
    cmp r14d, BUILTIN_FS_READ;  je .Lccn_bi_do_ov
    cmp r14d, BUILTIN_FS_WRITE; je .Lccn_bi_do_ov
    xor edx, edx
    # Memmove-safe & in-place XOR builtins exempt from direct arg-vs-arg overlap
    cmp r14d, BUILTIN_NET_COPY_BYTES;        je .Lccn_bi_skip_ov
.ifndef BUILTIN_NET_COPY_RANGE
.else
    cmp r14d, BUILTIN_NET_COPY_RANGE;        je .Lccn_bi_skip_ov
.endif
    cmp r14d, BUILTIN_BYTES_COPY;            je .Lccn_bi_skip_ov
    cmp r14d, BUILTIN_CRYPTO_AES128_CTR_XOR; je .Lccn_bi_skip_ov
    cmp r14d, BUILTIN_CRYPTO_AES256_CTR_XOR; je .Lccn_bi_skip_ov
    jmp .Lccn_bi_do_ov
.Lccn_bi_skip_ov:
    mov edx, 1
.Lccn_bi_do_ov:
    mov rdi, rsp
    mov esi, r13d
    call own_verify_args_array

    # Rule 2: sync builtin operations (check use-after-free & record free)
    cmp r14d, BUILTIN_SYNC_ATOMIC_LOAD; jb .Lccn_done
    cmp r14d, BUILTIN_SYNC_CHAN_FREE;   ja .Lccn_done
    cmp r14d, BUILTIN_SYNC_MUTEX_NEW;   je .Lccn_done
    cmp r14d, BUILTIN_SYNC_CHAN_NEW;    je .Lccn_done
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lccn_done
    cmp rax, qword ptr [rip + g_node_count]; jae .Lccn_done
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    xor esi, esi
    cmp r14d, BUILTIN_SYNC_ATOMIC_FREE; je 1f
    cmp r14d, BUILTIN_SYNC_MUTEX_FREE;  je 1f
    cmp r14d, BUILTIN_SYNC_CHAN_FREE;   jne 2f
1:  mov esi, 1
2:  mov rdi, rax
    call own_sync_use_arg

.Lccn_done:
    add rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 32
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_sync_use_arg(rdi=arg_node_ptr, esi=is_free)
own_sync_use_arg:
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_IDENT
    jne .Lsua_ret
    mov eax, dword ptr [rdi + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + own_nvars]
    jae .Lsua_ret
    lea rcx, [rip + own_sync_grp]
    movzx edx, word ptr [rcx + rax * 2]
    test edx, edx
    jz .Lsua_ret
    dec edx                                 # root_vid
    cmp rdx, qword ptr [rip + own_nvars]
    jae .Lsua_ret
    lea r8, [rip + own_state]
    movzx ecx, byte ptr [r8 + rdx]
    cmp ecx, OWN_ST_FREED;  je .Lsua_err
    cmp ecx, OWN_ST_MFREED; je .Lsua_err
    test esi, esi
    jz .Lsua_ret
    mov byte ptr [r8 + rdx], OWN_ST_FREED
    mov eax, dword ptr [rdi + NODE_OFF_TOK]
    lea r9, [rip + own_tok]
    mov dword ptr [r9 + rdx * 4], eax
    ret
.Lsua_err:
    push rdx
    push rdi
    push rsi
    mov edi, dword ptr [rdi + NODE_OFF_TOK]
    lea r9, [rip + own_def_tok]
    mov esi, dword ptr [r9 + rdx * 4]
    call own_report_sync_freed
    pop rsi
    pop rdi
    pop rdx
    test esi, esi
    jz .Lsua_ret
    lea r8, [rip + own_state]
    mov byte ptr [r8 + rdx], OWN_ST_FREED
.Lsua_ret:
    ret

# own_check_method_node(rdi=NODE_METHOD ptr)
own_check_method_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 8

    mov r12, rdi
    mov qword ptr [rip + own_bind_task], -1

    # Walk receiver A and args B left-to-right
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    cmp rbx, qword ptr [rip + g_node_count]; jae 2f
    mov rdi, rbx; call own_walk_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

2:  # Slot 0 = receiver
    mov r13d, 1
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov qword ptr [rsp + OWN_ARG_NODE], rax
    mov edx, dword ptr [r12 + NODE_OFF_TOK]
    cmp rax, -1; je 3f
    cmp rax, qword ptr [rip + g_node_count]; jae 3f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TOK]
3:  mov dword ptr [rsp + OWN_ARG_TOK], edx
    mov byte ptr [rsp + OWN_ARG_SLICE], 0
    mov dword ptr [rsp + OWN_ARG_ROOT], -1
    mov dword ptr [rsp + OWN_ARG_DEPTH], 0
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call own_is_mut_method
    mov r14d, eax
    test eax, eax
    jnz .Lcmn_mut
    mov byte ptr [rsp + OWN_ARG_KIND], 1
    jmp .Lcmn_path
.Lcmn_mut:
    mov byte ptr [rsp + OWN_ARG_KIND], 2
.Lcmn_path:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    call own_extract_path

    # Remaining slots = args. For NODE_METHOD, all arguments evaluate completely
    # before the method mutates the receiver (two-phase borrow): only slice/container
    # args (e.g. `v.extend(v)`) alias the receiver during the call, while nested
    # calls inside scalar args (e.g. `xs.push(addPair(xs, i as i16))`) finish first.
    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lcmn_args:
    cmp rbx, -1; je .Lcmn_verify
    cmp r13d, OWN_MAX_ARGS; jae .Lcmn_verify
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lcmn_verify
    imul rax, r13, OWN_ARG_SIZE
    lea r15, [rsp + rax]
    mov qword ptr [r15 + OWN_ARG_NODE], rbx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [r15 + OWN_ARG_TOK], edx
    mov byte ptr [r15 + OWN_ARG_KIND], 0
    mov byte ptr [r15 + OWN_ARG_SLICE], 0
    mov dword ptr [r15 + OWN_ARG_ROOT], -1
    mov dword ptr [r15 + OWN_ARG_DEPTH], 0
    cmp dword ptr [r12 + NODE_OFF_SYM], BUILTIN_VEC_EXTEND
    je .Lcmn_arg_borrow
    mov edx, dword ptr [rax + NODE_OFF_TYPE]
    movzx esi, dl
    cmp esi, TY_SLICE_BASE
    jb .Lcmn_arg_chk_cont
    cmp esi, TY_ARRAY_BASE + 16
    jb .Lcmn_arg_borrow
    jmp .Lcmn_arg_next
.Lcmn_arg_chk_cont:
    test edx, TY_FUTURE_FLAG
    jnz .Lcmn_arg_next
    cmp esi, TY_SB
    jb .Lcmn_arg_next
.Lcmn_arg_borrow:
    mov byte ptr [r15 + OWN_ARG_KIND], 1
    mov byte ptr [r15 + OWN_ARG_SLICE], 1
    mov rdi, rbx
    mov rsi, r15
    call own_extract_path
.Lcmn_arg_next:
    inc r13d
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcmn_args

.Lcmn_verify:
    mov rdi, rsp
    mov esi, r13d
    mov edx, 2                              # check direct overlap & async mut; skip nested-mut (two-phase borrow)
    call own_verify_args_array

    add rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_check_call_ind_node(rdi=NODE_CALL_IND ptr)
own_check_call_ind_node:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 8

    mov r12, rdi
    mov qword ptr [rip + own_bind_task], -1

    # Walk callee A and args B
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov rbx, qword ptr [r12 + NODE_OFF_B]
1:  cmp rbx, -1; je 2f
    cmp rbx, qword ptr [rip + g_node_count]; jae 2f
    mov rdi, rbx; call own_walk_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

2:  xor r14d, r14d                          # FnType ptr or 0
    mov eax, dword ptr [r12 + NODE_OFF_C]
    sub eax, TY_FN_BASE
    cmp eax, FNTYPE_MAX
    jae 3f
    shl rax, FNTYPE_SHIFT
    lea r14, [rip + g_fntypes]
    add r14, rax
3:  xor r13d, r13d                          # argc
    mov rbx, qword ptr [r12 + NODE_OFF_B]
.Lcin_loop:
    cmp rbx, -1; je .Lcin_verify
    cmp r13d, OWN_MAX_ARGS; jae .Lcin_verify
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lcin_verify
    imul rax, r13, OWN_ARG_SIZE
    lea rcx, [rsp + rax]
    mov qword ptr [rcx + OWN_ARG_NODE], rbx
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [rcx + OWN_ARG_TOK], edx
    mov byte ptr [rcx + OWN_ARG_KIND], 0
    mov byte ptr [rcx + OWN_ARG_SLICE], 0
    mov dword ptr [rcx + OWN_ARG_ROOT], -1
    mov dword ptr [rcx + OWN_ARG_DEPTH], 0
    test r14, r14; jz .Lcin_next
    cmp r13d, dword ptr [r14 + FNTYPE_OFF_NPARAMS]; jae .Lcin_next
    cmp r13d, 4; jae .Lcin_next
    mov edi, dword ptr [r14 + FNTYPE_OFF_PTYPES + r13 * 4]
    movzx eax, dil
    cmp eax, TY_SLICE_BASE; jb 4f
    cmp eax, TY_ARRAY_BASE; jae 4f
    mov byte ptr [rcx + OWN_ARG_SLICE], 1
    cmp eax, TY_MSLICE_BASE; jb 5f
    mov byte ptr [rcx + OWN_ARG_KIND], 2
    jmp 6f
4:  push rcx
    call own_is_byref_type
    pop rcx
    test eax, eax; jz .Lcin_next
5:  mov byte ptr [rcx + OWN_ARG_KIND], 1
6:  push rcx
    mov rdi, rbx; mov rsi, rcx; call own_extract_path
    pop rcx
.Lcin_next:
    inc r13d
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcin_loop

.Lcin_verify:
    mov rdi, rsp
    mov esi, r13d
    xor edx, edx
    call own_verify_args_array

    add rsp, OWN_MAX_ARGS * OWN_ARG_SIZE + 8
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Part 6: Expression & Statement Control-Flow Walkers
# ==============================================================================

# own_walk_expr(rdi=node_idx)
own_walk_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    cmp rdi, -1
    je .Lowe_ret
    cmp rdi, qword ptr [rip + g_node_count]
    jae .Lowe_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_CALL;       je .Lowe_call
    cmp eax, NODE_METHOD;     je .Lowe_method
    cmp eax, NODE_CALL_IND;   je .Lowe_call_ind
    cmp eax, NODE_IDENT;      je .Lowe_ident
    cmp eax, NODE_OPT_UNWRAP; je .Lowe_ident
    cmp eax, NODE_INDEX;      je .Lowe_index
    cmp eax, NODE_LEN;        je .Lowe_len
    cmp eax, NODE_AWAIT;      je .Lowe_await
    cmp eax, NODE_TRY_OP;     je .Lowe_try_op
    cmp eax, NODE_MATCH;      je .Lowe_match
    cmp eax, NODE_SLICE_EXPR; je .Lowe_abc
    cmp eax, NODE_UNARY;      je .Lowe_a
    cmp eax, NODE_CAST;       je .Lowe_a
    cmp eax, NODE_FIELD;      je .Lowe_a
    cmp eax, NODE_FIELD_INIT; je .Lowe_a
    cmp eax, NODE_OPT_WRAP;   je .Lowe_a
    cmp eax, NODE_RES_OK;     je .Lowe_a
    cmp eax, NODE_RES_ERR;    je .Lowe_a
    cmp eax, NODE_BINARY;     je .Lowe_ab
    cmp eax, NODE_COALESCE;   je .Lowe_ab
    cmp eax, NODE_ARRAY_LIT;  je .Lowe_list_a
    cmp eax, NODE_STRUCT_LIT; je .Lowe_list_a
    cmp eax, NODE_ENUM_VAL;   je .Lowe_list_a
    jmp .Lowe_ret

.Lowe_call:
    mov rdi, r12
    call own_check_call_node
    jmp .Lowe_ret

.Lowe_method:
    mov rdi, r12
    call own_check_method_node
    jmp .Lowe_ret

.Lowe_call_ind:
    mov rdi, r12
    call own_check_call_ind_node
    jmp .Lowe_ret

.Lowe_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_use_var
    jmp .Lowe_ret

.Lowe_index:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_use_var
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    jmp .Lowe_ret

.Lowe_len:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_use_var
    jmp .Lowe_ret

.Lowe_await:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lowe_ret                           # fused direct call
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lowe_ret
    cmp rax, qword ptr [rip + g_node_count]; jae .Lowe_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lowe_ret
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    inc edx                                 # task_vid + 1
    xor ecx, ecx
    mov r8, qword ptr [rip + own_nvars]
    lea r9, [rip + own_async_task]
1:  cmp rcx, r8; jae .Lowe_ret
    cmp word ptr [r9 + rcx * 2], dx
    jne 2f
    mov word ptr [r9 + rcx * 2], 0
2:  inc rcx
    jmp 1b

.Lowe_try_op:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    cmp dword ptr [r12 + NODE_OFF_SYM], 1
    jne .Lowe_try_fn
    # `?` inside `try { ... }`: join current state into catch entry snapshot!
    mov rdi, qword ptr [rip + own_catch_ptr]
    lea rsi, [rip + own_catch_hit]
    call own_join_cur_into_snap
    # Also join into active defer snapshot if inside a defer inside try
    mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    jmp .Lowe_ret
.Lowe_try_fn:
    # `?` propagating out of function: join into defer and check async borrows
    mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    cmp qword ptr [rip + own_defer_depth], 0
    jne .Lowe_ret
    call own_check_exit_async
    jmp .Lowe_ret

.Lowe_match:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, r12
    mov esi, 1                              # is_match = 1
    call own_walk_switch_match
    jmp .Lowe_ret

.Lowe_a:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    jmp .Lowe_ret

.Lowe_ab:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_walk_expr
    jmp .Lowe_ret

.Lowe_abc:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_C]; call own_walk_expr
    jmp .Lowe_ret

.Lowe_list_a:
    mov qword ptr [rip + own_bind_task], -1
    mov rbx, qword ptr [r12 + NODE_OFF_A]
1:  cmp rbx, -1; je .Lowe_ret
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lowe_ret
    mov rdi, rbx; call own_walk_expr
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp 1b

.Lowe_ret:
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_sync_rhs_kind(rdi=rhs_node_idx) -> eax:
#   0 = ordinary value, 1 = sync.*New constructor, 2 = NODE_IDENT (edx = src_vid)
own_sync_rhs_kind:
    cmp rdi, -1; je .Lsrk_none
    cmp rdi, qword ptr [rip + g_node_count]; jae .Lsrk_none
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT
    je .Lsrk_ident
    cmp ecx, NODE_CALL
    jne .Lsrk_none
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    cmp edx, BUILTIN_SYNC_ATOMIC_NEW; je .Lsrk_new
    cmp edx, BUILTIN_SYNC_MUTEX_NEW;  je .Lsrk_new
    cmp edx, BUILTIN_SYNC_CHAN_NEW;   je .Lsrk_new
.Lsrk_none:
    xor eax, eax
    ret
.Lsrk_new:
    mov eax, 1
    ret
.Lsrk_ident:
    mov edx, dword ptr [rax + NODE_OFF_SYM]
    mov eax, 2
    ret

# own_walk_block(rdi=block_node_idx): walks statement list, handling FLAG_DEFER_SCOPE pairs
own_walk_block:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 64
    # locals for defer scope:
    # [rsp+0]=old_sp, [rsp+8]=old_defer_ptr, [rsp+16]=old_defer_hit,
    # [rsp+24]=s_norm, [rsp+32]=div_norm, [rsp+40]=cleanup_node, [rsp+48]=tmp_hit, [rsp+56]=saved_silent

    cmp rdi, -1; je .Lowb_ret
    cmp rdi, qword ptr [rip + g_node_count]; jae .Lowb_ret
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rbx, qword ptr [rax + NODE_OFF_A]

.Lowb_loop:
    cmp rbx, -1; je .Lowb_ret
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lowb_ret
    cmp qword ptr [rip + own_diverged], 0
    jne .Lowb_ret

    mov r12, rbx; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BLOCK
    jne .Lowb_plain
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE
    jz .Lowb_plain

    # --- Guarded defer scope: rbx = remainder block, r12->NEXT = cleanup block D ---
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]     # D
    mov qword ptr [rsp + 40], r13
    mov rax, qword ptr [rip + own_snap_sp]
    mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + own_defer_ptr]
    mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rip + own_defer_hit]
    mov qword ptr [rsp + 16], rax

    call own_snap_alloc
    mov r14, rax                            # defer_join_snap
    mov qword ptr [rip + own_defer_ptr], r14
    mov qword ptr [rip + own_defer_hit], 0
    inc qword ptr [rip + own_defer_depth]

    # Walk remainder body
    mov rdi, rbx
    call own_walk_block

    dec qword ptr [rip + own_defer_depth]
    mov r15, qword ptr [rip + own_defer_hit] # early_exit_hit (0 or 1)
    mov rax, qword ptr [rip + own_diverged]
    mov qword ptr [rsp + 32], rax           # div_norm

    # Restore outer defer join pointers BEFORE running D (and propagate early exits upward)
    mov rcx, qword ptr [rsp + 8]
    mov qword ptr [rip + own_defer_ptr], rcx
    mov rcx, qword ptr [rsp + 16]
    mov qword ptr [rip + own_defer_hit], rcx

    # Save S_norm if !div_norm
    mov qword ptr [rsp + 24], 0
    cmp qword ptr [rsp + 32], 0
    jne .Lowb_def_check
    test r15, r15
    jz .Lowb_def_simple                     # no early exits -> just run D from current S_norm!
    call own_snap_alloc
    mov qword ptr [rsp + 24], rax           # S_norm
    mov rdi, rax
    call own_snap_save
    # Join S_norm into defer_join_snap
    mov rdi, r14
    lea rsi, [rsp + 48]
    mov qword ptr [rsp + 48], 1
    call own_join_cur_into_snap

.Lowb_def_check:
    # Run D from defer_join_snap (checks D against ALL exit paths: return/break/continue/?/normal)
    test r15, r15
    jz .Lowb_def_after
    mov rdi, r14
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    mov rdi, qword ptr [rsp + 40]
    call own_walk_stmt
    # Propagate post-D early-exit state into outer defer scope (for nested defers)
    mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    # If remainder diverged and we're at outermost defer, check async borrows now after D ran!
    cmp qword ptr [rsp + 32], 0
    je .Lowb_def_norm_run
    cmp qword ptr [rip + own_defer_depth], 0
    jne .Lowb_def_div_out
    call own_check_exit_async
.Lowb_def_div_out:
    mov qword ptr [rip + own_diverged], 1
    jmp .Lowb_def_after
.Lowb_def_norm_run:
    # Recompute exact normal-fallthrough post-state by running D silently from S_norm
    mov rdi, qword ptr [rsp + 24]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    mov rax, qword ptr [rip + own_silent]
    mov qword ptr [rsp + 56], rax
    mov qword ptr [rip + own_silent], 1
    mov rdi, qword ptr [rsp + 40]
    call own_walk_stmt
    mov rax, qword ptr [rsp + 56]
    mov qword ptr [rip + own_silent], rax
    jmp .Lowb_def_after

.Lowb_def_simple:
    # No early exits inside remainder: just run D once from current S_norm!
    mov qword ptr [rip + own_diverged], 0
    mov rdi, qword ptr [rsp + 40]
    call own_walk_stmt

.Lowb_def_after:
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + own_snap_sp], rax
    # Skip past BOTH remainder (rbx) and cleanup D (rsp+40)
    mov rax, qword ptr [rsp + 40]
    cmp rax, -1; je .Lowb_ret
    cmp rax, qword ptr [rip + g_node_count]; jae .Lowb_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lowb_loop

.Lowb_plain:
    # A second guard on the same stable local must see the corresponding
    # predecessor, not the union of mutually exclusive releases. Only pair
    # adjacent statements. Never reuse an address-taken or reassigned local.
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF
    je .Lowb_pair
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR_RANGE
    jne .Lowb_single
.Lowb_pair:
    movsxd r13, dword ptr [r12 + NODE_OFF_NEXT]
    cmp r13, qword ptr [rip + g_node_count]; jae .Lowb_single
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_IF; jne .Lowb_single
    mov rax, qword ptr [rip + own_cur_fn]
    shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ADDR_TAKEN; jnz .Lowb_single
    mov rax, qword ptr [r12 + NODE_OFF_A]
    mov rdx, qword ptr [r13 + NODE_OFF_A]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lowb_single
    cmp rdx, qword ptr [rip + g_node_count]; jae .Lowb_single
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_IF; je .Lowb_compare_guards
    # for (const i of 0..n) cannot run when the next if tests n == 0.
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz .Lowb_single
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lowb_single
    cmp qword ptr [rax + NODE_OFF_A], 0; jne .Lowb_single
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Lowb_single
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_EQ; jne .Lowb_single
    mov rcx, qword ptr [rdx + NODE_OFF_B]
    cmp rcx, qword ptr [rip + g_node_count]; jae .Lowb_single
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lowb_single
    cmp qword ptr [rcx + NODE_OFF_A], 0; jne .Lowb_single
    mov rax, qword ptr [r12 + NODE_OFF_B]
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    cmp rax, qword ptr [rip + g_node_count]; jae .Lowb_single
    cmp rdx, qword ptr [rip + g_node_count]; jae .Lowb_single
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
.Lowb_compare_guards:
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lowb_single
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lowb_single
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, dword ptr [rdx + NODE_OFF_SYM]; jne .Lowb_single
    cmp rcx, qword ptr [rip + own_nvars]; jae .Lowb_single
    add rcx, qword ptr [rip + own_vmeta_base]
    cmp rcx, VMETA_MAX; jae .Lowb_single
    mov rax, qword ptr [rip + g_var_meta]
    cmp byte ptr [rax + rcx + VMETA_IMM_OFF], 1; jne .Lowb_single
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_FOR_RANGE; je .Lowb_range_guard
    mov rdi, rbx
    mov rsi, r13
    call .Lows_paired
    jmp .Lowb_skip_pair

.Lowb_range_guard:
    mov r14, qword ptr [rip + own_snap_sp]
    call own_snap_alloc
    mov r15, rax
    mov rdi, rax; call own_snap_save
    mov rdi, rbx; call own_walk_stmt
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call own_walk_expr
    # The nonzero edge keeps the normal (possibly empty) loop exit.
    mov rdi, qword ptr [r13 + NODE_OFF_C]; call own_walk_stmt
    mov rbx, qword ptr [rip + own_diverged]
    call own_snap_alloc
    mov r12, rax
    mov rdi, rax; call own_snap_save
    mov rdi, r15; call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    mov rdi, qword ptr [r13 + NODE_OFF_B]; call own_walk_block
    test rbx, rbx; jnz 2f
    mov rdi, r12
    cmp qword ptr [rip + own_diverged], 0; jne 1f
    call own_snap_join_into_cur
    jmp 2f
1:  call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
2:  mov qword ptr [rip + own_snap_sp], r14
.Lowb_skip_pair:
    movsxd rbx, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Lowb_loop

.Lowb_single:
    mov rdi, rbx
    call own_walk_stmt
    movsxd rbx, dword ptr [r12 + NODE_OFF_NEXT]
    jmp .Lowb_loop

.Lowb_ret:
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_walk_stmt(rdi=node_idx)
own_walk_stmt:
    xor esi, esi
.Lows_paired:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1; je .Lows_ret
    cmp rdi, qword ptr [rip + g_node_count]; jae .Lows_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_BLOCK;        je .Lows_block
    cmp eax, NODE_LET;          je .Lows_let
    cmp eax, NODE_ASSIGN;       je .Lows_assign
    cmp eax, NODE_RETURN;       je .Lows_return
    mov rbx, rsi                            # optional second if, only used by .Lows_if
    cmp eax, NODE_IF;           je .Lows_if
    cmp eax, NODE_WHILE;        je .Lows_while
    cmp eax, NODE_FOR;          je .Lows_for
    cmp eax, NODE_FOR_RANGE;    je .Lows_for_range
    cmp eax, NODE_FOR_EACH;     je .Lows_for_each
    cmp eax, NODE_BREAK;        je .Lows_break
    cmp eax, NODE_CONTINUE;     je .Lows_continue
    cmp eax, NODE_INDEX_ASSIGN; je .Lows_index_assign
    cmp eax, NODE_FIELD_ASSIGN; je .Lows_field_assign
    cmp eax, NODE_SWITCH;       je .Lows_switch
    cmp eax, NODE_TRY;          je .Lows_try
    cmp eax, NODE_EXPR_STMT;    je .Lows_expr_stmt
    jmp .Lows_ret

.Lows_block:
    mov rdi, rdi
    call own_walk_block
    jmp .Lows_ret

.Lows_let:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # lhs var_id
    # Allow direct RHS unfused async call to bind to pending sentinel for lhs task var_id;
    # walk RHS BEFORE Rule 5b so `await t` in RHS clears any prior binding first.
    mov qword ptr [rip + own_bind_task], -1
    cmp r13, qword ptr [rip + own_nvars]
    jae 1f
    lea rax, [rip + own_kind]
    cmp byte ptr [rax + r13], OWN_K_TASK
    jne 1f
    mov rax, r13
    or rax, 0x10000
    mov qword ptr [rip + own_bind_task], rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov qword ptr [rip + own_bind_task], -1

    # Rule 5b: re-entering `let t = ...` in a loop while `t` still holds unawaited borrows -> E0205
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    mov rdx, qword ptr [r12 + NODE_OFF_A]
    call own_check_reassign_task
    mov edi, r13d
    call own_retag_pending_task

    # Rule 1: move local owning container if RHS is direct NODE_IDENT
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, -1
    call own_mark_moved_if_local

    cmp r13, qword ptr [rip + own_nvars]
    jae .Lows_ret
    # Record declaration token & reset LIVE state
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    lea rcx, [rip + own_def_tok]
    mov dword ptr [rcx + r13 * 4], eax
    lea rcx, [rip + own_state]
    mov byte ptr [rcx + r13], OWN_ST_LIVE

    # Rule 2: sync handle binding / aliasing (both const AND let!)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_sync_rhs_kind
    cmp eax, 1
    je .Lows_let_snew
    cmp eax, 2
    jne .Lows_ret
    # Check sync alias or task alias
    cmp rdx, qword ptr [rip + own_nvars]; jae .Lows_ret
    lea rcx, [rip + own_sync_grp]
    movzx eax, word ptr [rcx + rdx * 2]
    test eax, eax
    jz .Lows_let_chk_task
    mov word ptr [rcx + r13 * 2], ax
    lea rcx, [rip + own_kind]
    mov byte ptr [rcx + r13], OWN_K_SYNC
    jmp .Lows_ret
.Lows_let_chk_task:
    mov edi, edx
    mov esi, r13d
    call own_transfer_task
    jmp .Lows_ret
.Lows_let_snew:
    lea eax, [r13d + 1]
    lea rcx, [rip + own_sync_grp]
    mov word ptr [rcx + r13 * 2], ax
    lea rcx, [rip + own_kind]
    mov byte ptr [rcx + r13], OWN_K_SYNC
    jmp .Lows_ret

.Lows_assign:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    # Rule 5: mutating a variable borrowed by an unawaited async task -> E0205
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_mut_async

    # Allow direct RHS unfused async call to bind to pending sentinel for lhs task var_id;
    # walk RHS BEFORE Rule 5b so `t = step(xs, await t)` clears old `t` first.
    mov qword ptr [rip + own_bind_task], -1
    cmp r13, qword ptr [rip + own_nvars]
    jae 1f
    lea rax, [rip + own_kind]
    cmp byte ptr [rax + r13], OWN_K_TASK
    jne 1f
    mov rax, r13
    or rax, 0x10000
    mov qword ptr [rip + own_bind_task], rax
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov qword ptr [rip + own_bind_task], -1

    # Rule 5b: reassigning a Future<T> that still holds active async borrows -> E0205
    mov edi, r13d
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    mov rdx, qword ptr [r12 + NODE_OFF_A]
    call own_check_reassign_task
    mov edi, r13d
    call own_retag_pending_task

    # Rule 1: move RHS local owning container (skip if self-assignment lhs == rhs)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r13
    call own_mark_moved_if_local

    cmp r13, qword ptr [rip + own_nvars]
    jae .Lows_ret
    # Reassignment restores LIVE state!
    lea rcx, [rip + own_state]
    mov byte ptr [rcx + r13], OWN_ST_LIVE

    # Rule 2: sync handle reassignment / aliasing
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_sync_rhs_kind
    cmp eax, 1
    je .Lows_as_snew
    cmp eax, 2
    jne .Lows_as_sclear
    cmp rdx, qword ptr [rip + own_nvars]; jae .Lows_as_sclear
    lea rcx, [rip + own_sync_grp]
    movzx eax, word ptr [rcx + rdx * 2]
    test eax, eax
    jz .Lows_as_chk_task
    mov word ptr [rcx + r13 * 2], ax
    lea rcx, [rip + own_kind]
    mov byte ptr [rcx + r13], OWN_K_SYNC
    jmp .Lows_ret
.Lows_as_chk_task:
    mov edi, edx
    mov esi, r13d
    call own_transfer_task
    jmp .Lows_as_sclear
.Lows_as_snew:
    lea eax, [r13d + 1]
    lea rcx, [rip + own_sync_grp]
    mov word ptr [rcx + r13 * 2], ax
    lea rcx, [rip + own_kind]
    mov byte ptr [rcx + r13], OWN_K_SYNC
    mov eax, dword ptr [r12 + NODE_OFF_TOK]
    lea rcx, [rip + own_def_tok]
    mov dword ptr [rcx + r13 * 4], eax
    jmp .Lows_ret
.Lows_as_sclear:
    lea rcx, [rip + own_sync_grp]
    mov word ptr [rcx + r13 * 2], 0
    jmp .Lows_ret

.Lows_return:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je 1f
    call own_walk_expr
1:  mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1
    je 3f
    mov rsi, -1
    call own_mark_moved_if_local
3:  cmp qword ptr [rip + own_defer_depth], 0
    jne 2f
    call own_check_exit_async
2:  mov qword ptr [rip + own_diverged], 1
    jmp .Lows_ret

.Lows_expr_stmt:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lows_ret
    cmp rax, qword ptr [rip + g_node_count]; jae .Lows_ret
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CALL
    jne .Lows_ret
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_PANIC
    jne .Lows_ret
    mov qword ptr [rip + own_diverged], 1
    jmp .Lows_ret

.Lows_index_assign:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_use_var
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_mut_async
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_walk_expr
    jmp .Lows_ret

.Lows_field_assign:
    sub rsp, 32                             # 24B scratch path
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, rsp
    call own_extract_path
    mov edi, dword ptr [rsp + OWN_ARG_ROOT]
    cmp edi, -1
    je 1f
    mov esi, dword ptr [r12 + NODE_OFF_TOK]
    call own_check_mut_async
1:  add rsp, 32
    jmp .Lows_ret

.Lows_break:
    mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    mov rdi, qword ptr [rip + own_break_ptr]
    lea rsi, [rip + own_break_hit]
    call own_join_cur_into_snap
    mov qword ptr [rip + own_diverged], 1
    jmp .Lows_ret

.Lows_continue:
    mov rdi, qword ptr [rip + own_defer_ptr]
    lea rsi, [rip + own_defer_hit]
    call own_join_cur_into_snap
    mov rdi, qword ptr [rip + own_cont_ptr]
    lea rsi, [rip + own_cont_hit]
    call own_join_cur_into_snap
    mov qword ptr [rip + own_diverged], 1
    jmp .Lows_ret

.Lows_if:
    # Walk condition in entry state
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr

    push qword ptr [rip + own_snap_sp]      # [rsp+0] = old_sp
    call own_snap_alloc
    mov r13, rax                            # S_in
    mov rdi, r13
    call own_snap_save

    # Walk then block B
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call own_walk_block
    test rbx, rbx; jz 1f
    cmp qword ptr [rip + own_diverged], 0; jne 1f
    mov rdi, qword ptr [rbx + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [rbx + NODE_OFF_B]; call own_walk_block
1:  mov r14, qword ptr [rip + own_diverged] # div_then
    call own_snap_alloc
    mov r15, rax                            # S_then
    mov rdi, r15
    call own_snap_save

    # Restore S_in for else branch
    mov rdi, r13
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je 1f
    call own_walk_stmt
1:  test rbx, rbx; jz .Lows_if_merge
    cmp qword ptr [rip + own_diverged], 0; jne .Lows_if_merge
    mov rdi, qword ptr [rbx + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [rbx + NODE_OFF_C]; call own_walk_stmt

.Lows_if_merge:
    mov rax, qword ptr [rip + own_diverged] # div_else
    test r14, r14
    jnz .Lows_if_then_div
    test rax, rax
    jnz .Lows_if_else_div
    # Neither diverged: cur = join(cur, S_then)
    mov rdi, r15
    call own_snap_join_into_cur
    mov qword ptr [rip + own_diverged], 0
    jmp .Lows_if_done
.Lows_if_then_div:
    # Then diverged: keep else state (and its own_diverged)
    jmp .Lows_if_done
.Lows_if_else_div:
    # Else diverged, then fell through: restore S_then
    mov rdi, r15
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
.Lows_if_done:
    pop qword ptr [rip + own_snap_sp]
    jmp .Lows_ret

.Lows_while:
    # 2-pass loop fixed point: cond = A, body = B, step = -1
    mov rdi, r12
    mov esi, 0                              # kind = while
    call own_walk_loop
    jmp .Lows_ret

.Lows_for:
    # Init A runs once before loop
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    cmp rdi, -1; je 1f
    call own_walk_stmt
1:  mov rdi, r12
    mov esi, 1                              # kind = for (cond=B, step=C, body=D)
    call own_walk_loop
    jmp .Lows_ret

.Lows_for_range:
    # Bounds A, B run once before loop
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call own_walk_expr
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + own_nvars]; jae 1f
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    lea rdx, [rip + own_def_tok]
    mov dword ptr [rdx + rax * 4], ecx
1:  mov esi, 2                              # ordinary range, may repeat
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, qword ptr [rip + g_node_count]; jae 4f
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 4f
    mov rdx, qword ptr [r12 + NODE_OFF_B]
    cmp rdx, qword ptr [rip + g_node_count]; jae 4f
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne 4f
    mov rax, qword ptr [rax + NODE_OFF_A]
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    # Compare first. Subtracting the bounds could overflow for a wide range.
    cmp rax, rdx; jg .Lows_ret
    jl 2f
    test dword ptr [r12 + NODE_OFF_EXTRA], 1; jz .Lows_ret
    jmp 3f
2:  test dword ptr [r12 + NODE_OFF_EXTRA], 1; jnz 4f
    inc rax                                 # first < last, so first + 1 fits
    cmp rax, rdx; jne 4f
3:  test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_MUT; jnz 4f
    mov esi, 3                              # one iteration, no back edge
4:  mov rdi, r12
    call own_walk_loop
    jmp .Lows_ret

.Lows_for_each:
    # Iterable A runs once before loop (catches use-after-move!)
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call own_walk_expr
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + own_nvars]; jae 1f
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    lea rdx, [rip + own_def_tok]
    mov dword ptr [rdx + rax * 4], ecx
1:  mov rdi, r12
    mov esi, 2                              # kind = for_each (body=C)
    call own_walk_loop
    jmp .Lows_ret

.Lows_switch:
    mov rdi, r12
    xor esi, esi                            # is_match = 0
    call own_walk_switch_match
    jmp .Lows_ret

.Lows_try:
    sub rsp, 48
    # [rsp+0]=old_sp, [rsp+8]=old_catch_ptr, [rsp+16]=old_catch_hit, [rsp+24]=S_try_out, [rsp+32]=div_try, [rsp+40]=S_catch
    mov rax, qword ptr [rip + own_snap_sp];   mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + own_catch_ptr]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rip + own_catch_hit]; mov qword ptr [rsp + 16], rax

    call own_snap_alloc
    mov qword ptr [rsp + 40], rax           # S_catch
    mov qword ptr [rip + own_catch_ptr], rax
    mov qword ptr [rip + own_catch_hit], 0

    # Walk try block A
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_block

    mov rax, qword ptr [rip + own_diverged]
    mov qword ptr [rsp + 32], rax           # div_try
    call own_snap_alloc
    mov qword ptr [rsp + 24], rax           # S_try_out
    mov rdi, rax
    call own_snap_save

    # Restore outer catch pointers BEFORE checking catch block B
    mov r14, qword ptr [rip + own_catch_hit]
    mov rax, qword ptr [rsp + 8];  mov qword ptr [rip + own_catch_ptr], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rip + own_catch_hit], rax

    # Check catch block B from S_catch (if any `?` hit it, else from S_try_out)
    test r14, r14
    jz 1f
    mov rdi, qword ptr [rsp + 40]
    call own_snap_restore
1:  mov qword ptr [rip + own_diverged], 0
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp rax, qword ptr [rip + own_nvars]; jae 2f
    mov ecx, dword ptr [r12 + NODE_OFF_TOK]
    lea rdx, [rip + own_def_tok]
    mov dword ptr [rdx + rax * 4], ecx
2:  mov rdi, qword ptr [r12 + NODE_OFF_B]
    call own_walk_block

    # Merge S_try_out (div_try) and current catch state (own_diverged)
    mov r14, qword ptr [rsp + 32]           # div_try
    mov rax, qword ptr [rip + own_diverged] # div_catch
    test r14, r14
    jnz .Lows_try_tdiv
    test rax, rax
    jnz .Lows_try_cdiv
    mov rdi, qword ptr [rsp + 24]
    call own_snap_join_into_cur
    mov qword ptr [rip + own_diverged], 0
    jmp .Lows_try_done
.Lows_try_tdiv:
    jmp .Lows_try_done
.Lows_try_cdiv:
    mov rdi, qword ptr [rsp + 24]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
.Lows_try_done:
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + own_snap_sp], rax
    add rsp, 48
    jmp .Lows_ret

.Lows_ret:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_walk_loop(rdi=loop_node_ptr, esi=kind: 0=while, 1=for, 2=range/each, 3=single iteration)
# 2-pass fixed point: Pass 1 silent discovers back-edge moves/frees; Pass 2 diagnoses from fixed-point header.
own_walk_loop:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 96
    # [rsp+0]=old_sp, [rsp+8]=old_brk_ptr, [rsp+16]=old_brk_hit,
    # [rsp+24]=old_cnt_ptr, [rsp+32]=old_cnt_hit, [rsp+40]=old_silent,
    # [rsp+48]=S_entry, [rsp+56]=S_hdr2, [rsp+64]=S_brk, [rsp+72]=S_cnt, [rsp+80]=kind

    mov r12, rdi
    mov qword ptr [rsp + 80], rsi
    mov rax, qword ptr [rip + own_snap_sp];   mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + own_break_ptr]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rip + own_break_hit]; mov qword ptr [rsp + 16], rax
    mov rax, qword ptr [rip + own_cont_ptr];  mov qword ptr [rsp + 24], rax
    mov rax, qword ptr [rip + own_cont_hit];  mov qword ptr [rsp + 32], rax
    mov rax, qword ptr [rip + own_silent];    mov qword ptr [rsp + 40], rax

    call own_snap_alloc; mov qword ptr [rsp + 48], rax  # S_entry
    mov rdi, rax; call own_snap_save
    call own_snap_alloc; mov qword ptr [rsp + 56], rax  # S_hdr2
    call own_snap_alloc; mov qword ptr [rsp + 64], rax  # S_brk
    call own_snap_alloc; mov qword ptr [rsp + 72], rax  # S_cnt

    # --- Pass 1 (with caller's silent mode): discover back-edge state & emit diagnostics ---
    mov rax, qword ptr [rsp + 64]; mov qword ptr [rip + own_break_ptr], rax
    mov qword ptr [rip + own_break_hit], 0
    mov rax, qword ptr [rsp + 72]; mov qword ptr [rip + own_cont_ptr], rax
    mov qword ptr [rip + own_cont_hit], 0
    mov qword ptr [rip + own_diverged], 0

    mov rdi, r12
    mov rsi, qword ptr [rsp + 80]
    call own_loop_run_one

    # A single iteration always enters the body. Its normal, continue and
    # break paths exit directly. Preserve moves and do not revisit the body.
    cmp qword ptr [rsp + 80], 3
    jne .Lowl_repeating
    cmp qword ptr [rip + own_cont_hit], 0
    je .Lowl_break_exit
    mov rdi, qword ptr [rsp + 72]; call own_snap_restore
    cmp qword ptr [rip + own_break_hit], 0
    je 1f
    mov rdi, qword ptr [rsp + 64]; call own_snap_join_into_cur
1:  mov qword ptr [rip + own_diverged], 0
    jmp .Lowl_done
.Lowl_repeating:
    # Compute S_hdr2 = join(S_entry, back_edge); skip Pass 2 if fixed point already reached (prevents 2^N blowup on nested loops!)
    mov rdi, qword ptr [rsp + 48]
    call own_snap_restore
    xor ebx, ebx                            # changed = 0
    cmp qword ptr [rip + own_cont_hit], 0
    je 1f
    mov rdi, qword ptr [rsp + 72]
    call own_snap_join_into_cur
    mov ebx, eax
1:  mov rdi, qword ptr [rsp + 56]
    call own_snap_save
    test ebx, ebx
    jz .Lowl_after_pass2

    # --- Pass 2 (only when back-edge changed ownership/sync/async state) ---
    mov rax, qword ptr [rsp + 40]
    mov qword ptr [rip + own_silent], rax
    mov qword ptr [rip + own_break_hit], 0
    mov qword ptr [rip + own_cont_hit], 0
    mov qword ptr [rip + own_diverged], 0

    mov rdi, r12
    mov rsi, qword ptr [rsp + 80]
    call own_loop_run_one
.Lowl_after_pass2:

    # Compute loop exit state:
    # Check if `while (true)` (infinite loop only exited via break)
    xor r14d, r14d                          # is_while_true = 0
    cmp qword ptr [rsp + 80], 0
    jne .Lowl_norm_exit
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lowl_norm_exit
    cmp rax, qword ptr [rip + g_node_count]; jae .Lowl_norm_exit
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BOOL; jne .Lowl_norm_exit
    cmp qword ptr [rax + NODE_OFF_A], 1; jne .Lowl_norm_exit
    mov r14d, 1

.Lowl_norm_exit:
    test r14d, r14d
    jz .Lowl_finite_exit
.Lowl_break_exit:
    # `while (true)`: exits ONLY via break
    cmp qword ptr [rip + own_break_hit], 0
    je .Lowl_inf_div
    mov rdi, qword ptr [rsp + 64]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    jmp .Lowl_done
.Lowl_inf_div:
    mov qword ptr [rip + own_diverged], 1
    jmp .Lowl_done

.Lowl_finite_exit:
    # Finite loop exit = join(S_hdr2, S_brk if break_hit)
    mov rdi, qword ptr [rsp + 56]
    call own_snap_restore
    cmp qword ptr [rip + own_cont_hit], 0
    je 2f
    mov rdi, qword ptr [rsp + 72]
    call own_snap_join_into_cur
2:  cmp qword ptr [rip + own_break_hit], 0
    je 3f
    mov rdi, qword ptr [rsp + 64]
    call own_snap_join_into_cur
3:  mov qword ptr [rip + own_diverged], 0

.Lowl_done:
    mov rax, qword ptr [rsp + 8];  mov qword ptr [rip + own_break_ptr], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rip + own_break_hit], rax
    mov rax, qword ptr [rsp + 24]; mov qword ptr [rip + own_cont_ptr], rax
    mov rax, qword ptr [rsp + 32]; mov qword ptr [rip + own_cont_hit], rax
    mov rax, qword ptr [rsp + 40]; mov qword ptr [rip + own_silent], rax
    mov rax, qword ptr [rsp + 0];  mov qword ptr [rip + own_snap_sp], rax
    add rsp, 96
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# own_loop_run_one(rdi=loop_node_ptr, rsi=kind): executes 1 iteration and records back-edge in own_cont_ptr
own_loop_run_one:
    push rbp
    mov rbp, rsp
    push r12
    sub rsp, 8
    mov r12, rdi
    cmp esi, 0; je .Lro_while
    cmp esi, 1; je .Lro_for
    # kind == 2: for_range / for_each (body = C)
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call own_walk_block
    cmp qword ptr [rip + own_diverged], 0
    jne .Lro_done
    mov rdi, qword ptr [rip + own_cont_ptr]
    lea rsi, [rip + own_cont_hit]
    call own_join_cur_into_snap
    jmp .Lro_done

.Lro_while:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call own_walk_block
    cmp qword ptr [rip + own_diverged], 0
    jne .Lro_done
    mov rdi, qword ptr [rip + own_cont_ptr]
    lea rsi, [rip + own_cont_hit]
    call own_join_cur_into_snap
    jmp .Lro_done

.Lro_for:
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    cmp rdi, -1; je 1f
    call own_walk_expr
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]
    call own_walk_block
    cmp qword ptr [rip + own_diverged], 0
    jne 2f
    mov rdi, qword ptr [rip + own_cont_ptr]
    lea rsi, [rip + own_cont_hit]
    call own_join_cur_into_snap
2:  # If any path reached continue/end-of-body, run step C before looping back
    cmp qword ptr [rip + own_cont_hit], 0
    je .Lro_done
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1; je .Lro_done
    mov rdi, qword ptr [rip + own_cont_ptr]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    call own_walk_stmt
    mov rdi, qword ptr [rip + own_cont_ptr]
    call own_snap_save
.Lro_done:
    add rsp, 8
    pop r12
    leave
    ret

# own_walk_switch_match(rdi=NODE_SWITCH/NODE_MATCH ptr, esi=is_match)
own_walk_switch_match:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 64
    # [rsp+0]=old_sp, [rsp+8]=old_brk_ptr, [rsp+16]=old_brk_hit,
    # [rsp+24]=S_in, [rsp+32]=S_join, [rsp+40]=join_hit, [rsp+48]=is_match, [rsp+56]=join_hit_ptr

    mov r12, rdi
    mov qword ptr [rsp + 48], rsi

    # Walk scrutinee A
    mov qword ptr [rip + own_bind_task], -1
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call own_walk_expr

    mov rax, qword ptr [rip + own_snap_sp];   mov qword ptr [rsp + 0], rax
    mov rax, qword ptr [rip + own_break_ptr]; mov qword ptr [rsp + 8], rax
    mov rax, qword ptr [rip + own_break_hit]; mov qword ptr [rsp + 16], rax

    call own_snap_alloc; mov qword ptr [rsp + 24], rax  # S_in
    mov rdi, rax; call own_snap_save
    call own_snap_alloc; mov qword ptr [rsp + 32], rax  # S_join
    mov qword ptr [rsp + 40], 0                         # join_hit
    lea rax, [rsp + 40]
    mov qword ptr [rsp + 56], rax                       # default hit flag ptr for match

    # Inside switch (not match), `break` and normal arm exits share S_join and own_break_hit
    cmp qword ptr [rsp + 48], 0
    jne 1f
    mov rax, qword ptr [rsp + 32]
    mov qword ptr [rip + own_break_ptr], rax
    mov qword ptr [rip + own_break_hit], 0
    lea rax, [rip + own_break_hit]
    mov qword ptr [rsp + 56], rax

1:  mov rbx, qword ptr [r12 + NODE_OFF_B]   # first NODE_CASE
.Lwsm_case:
    cmp rbx, -1; je .Lwsm_default
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lwsm_default
    mov r13, rbx; shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]

    mov rdi, qword ptr [rsp + 24]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0

    # Record def_tok for any enum/Result payload bindings in case.B
    mov r14, qword ptr [r13 + NODE_OFF_B]
2:  cmp r14, -1; je 3f
    cmp r14, qword ptr [rip + g_node_count]; jae 3f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, qword ptr [rip + own_nvars]; jae 21f
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    lea r8, [rip + own_def_tok]
    mov dword ptr [r8 + rcx * 4], edx
21: movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp 2b

3:  # Walk arm body/expr C
    mov rdi, qword ptr [r13 + NODE_OFF_C]
    cmp qword ptr [rsp + 48], 0
    jne 4f
    call own_walk_stmt
    jmp 5f
4:  call own_walk_expr
5:  cmp qword ptr [rip + own_diverged], 0
    jne .Lwsm_cnext
    mov rdi, qword ptr [rsp + 32]
    mov rsi, qword ptr [rsp + 56]
    call own_join_cur_into_snap
.Lwsm_cnext:
    movsxd rbx, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Lwsm_case

.Lwsm_default:
    mov rdi, qword ptr [r12 + NODE_OFF_C]
    cmp rdi, -1
    je .Lwsm_no_def
    push rdi
    mov rdi, qword ptr [rsp + 32]           # rsp+24 shifted by +8 = S_in
    call own_snap_restore
    pop rdi
    mov qword ptr [rip + own_diverged], 0
    cmp qword ptr [rsp + 48], 0
    jne 6f
    call own_walk_stmt
    jmp 7f
6:  call own_walk_expr
7:  cmp qword ptr [rip + own_diverged], 0
    jne .Lwsm_finish
    mov rdi, qword ptr [rsp + 32]
    mov rsi, qword ptr [rsp + 56]
    call own_join_cur_into_snap
    jmp .Lwsm_finish

.Lwsm_no_def:
    # If non-exhaustive scalar switch (not enum/Result), fallthrough with S_in is possible
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_RES_BASE; jb 8f
    cmp eax, TY_STRUCT_BASE; jb .Lwsm_finish
    cmp eax, TY_ENUM_BASE; jb 8f
    cmp eax, TY_FN_BASE; jb .Lwsm_finish
8:  mov rdi, qword ptr [rsp + 24]
    call own_snap_restore
    mov rdi, qword ptr [rsp + 32]
    mov rsi, qword ptr [rsp + 56]
    call own_join_cur_into_snap

.Lwsm_finish:
    mov rsi, qword ptr [rsp + 56]
    mov rcx, qword ptr [rsi]
    cmp qword ptr [rsp + 48], 0
    jne 9f
    mov rax, qword ptr [rsp + 8];  mov qword ptr [rip + own_break_ptr], rax
    mov rax, qword ptr [rsp + 16]; mov qword ptr [rip + own_break_hit], rax
9:  test rcx, rcx
    jz .Lwsm_all_div
    mov rdi, qword ptr [rsp + 32]
    call own_snap_restore
    mov qword ptr [rip + own_diverged], 0
    jmp .Lwsm_ret
.Lwsm_all_div:
    mov qword ptr [rip + own_diverged], 1
.Lwsm_ret:
    mov rax, qword ptr [rsp + 0]
    mov qword ptr [rip + own_snap_sp], rax
    add rsp, 64
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# ==============================================================================
# Part 7: Top-Level Driver (`sema_ownership_all` / `sema_ownership_fn`)
# ==============================================================================

# sema_ownership_fn(rdi=fn_idx)
sema_ownership_fn:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8

    mov qword ptr [rip + own_cur_fn], rdi
    mov r13, rdi
    shl r13, FN_SHIFT
    add r13, qword ptr [rip + g_fns]        # FnSym ptr

    test dword ptr [r13 + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lofn_ret

    mov eax, dword ptr [r13 + FN_OFF_NODE]
    cmp rax, qword ptr [rip + g_node_count]
    jae .Lofn_ret
    mov r14, rax
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]      # NODE_FN ptr

    # Set current module & enclosing function token for diagnostics
    movzx edi, word ptr [r13 + FN_OFF_MOD]
    call mod_set
    mov eax, dword ptr [r13 + FN_OFF_DEF_TOK]
    inc eax
    mov qword ptr [rip + g_cur_fn_tok], rax

    # Initialize per-function arrays for 0..own_nvars-1
    movzx r12d, word ptr [r13 + FN_OFF_NVARS]
    cmp r12d, OWN_MAX_VARS
    jbe 1f
    mov r12d, OWN_MAX_VARS
1:  mov qword ptr [rip + own_nvars], r12
    mov eax, dword ptr [r13 + FN_OFF_VMETA]
    mov qword ptr [rip + own_vmeta_base], rax

    test r12, r12
    jz .Lofn_walk
    lea rdi, [rip + own_state];      mov rsi, r12; call mem_zero
    lea rdi, [rip + own_kind];       mov rsi, r12; call mem_zero
    lea rdi, [rip + own_sync_grp];   lea rsi, [r12 * 2]; call mem_zero
    lea rdi, [rip + own_async_task]; lea rsi, [r12 * 2]; call mem_zero

    # Fill own_def_tok with -1 and classify own_kind from g_var_meta
    mov r8, qword ptr [rip + g_var_meta]
    mov r9, qword ptr [rip + own_vmeta_base]
    lea r10, [rip + own_kind]
    lea r11, [rip + own_def_tok]
    xor ecx, ecx
.Lofn_init_v:
    cmp rcx, r12
    jae .Lofn_params
    mov dword ptr [r11 + rcx * 4], -1
    lea rax, [r9 + rcx]
    cmp rax, VMETA_MAX
    jae .Lofn_iv_next
    mov edx, dword ptr [r8 + rax * 4]       # vmeta
    # Check Future<T> (bit 29 set, excluding fixed arrays whose upper 16 bits hold length)
    movzx eax, dl
    cmp eax, TY_ARRAY_BASE; jb 2f
    cmp eax, TY_ARRAY_BASE + 16; jb .Lofn_iv_next
2:  test edx, TY_FUTURE_FLAG
    jz 3f
    mov byte ptr [r10 + rcx], OWN_K_TASK
    jmp .Lofn_iv_next
3:  # Local owning container: TY_SB..TY_SET and NOT VMETA_BYREF
    test edx, VMETA_BYREF
    jnz .Lofn_iv_next
    cmp eax, TY_SB; jb .Lofn_iv_next
    cmp eax, TY_SLICE_BASE; jae .Lofn_iv_next
    mov byte ptr [r10 + rcx], OWN_K_CONT
.Lofn_iv_next:
    inc rcx
    jmp .Lofn_init_v

.Lofn_params:
    # Record parameter declaration tokens from NODE_FN.A (NODE_PARAM list)
    mov rbx, qword ptr [r14 + NODE_OFF_A]
    lea r11, [rip + own_def_tok]
.Lofn_ploop:
    cmp rbx, -1; je .Lofn_walk
    cmp rbx, qword ptr [rip + g_node_count]; jae .Lofn_walk
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp rcx, r12; jae 4f
    mov edx, dword ptr [rax + NODE_OFF_TOK]
    mov dword ptr [r11 + rcx * 4], edx
4:  movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lofn_ploop

.Lofn_walk:
    mov qword ptr [rip + own_diverged], 0
    mov qword ptr [rip + own_silent], 0
    mov qword ptr [rip + own_defer_depth], 0
    mov qword ptr [rip + own_bind_task], -1
    mov qword ptr [rip + own_break_ptr], 0
    mov qword ptr [rip + own_break_hit], 0
    mov qword ptr [rip + own_cont_ptr], 0
    mov qword ptr [rip + own_cont_hit], 0
    mov qword ptr [rip + own_catch_ptr], 0
    mov qword ptr [rip + own_catch_hit], 0
    mov qword ptr [rip + own_defer_ptr], 0
    mov qword ptr [rip + own_defer_hit], 0
    mov qword ptr [rip + own_snap_sp], 0

    mov rdi, qword ptr [r14 + NODE_OFF_B]
    call own_walk_block

    cmp qword ptr [rip + own_diverged], 0
    jne .Lofn_ret
    call own_check_exit_async

.Lofn_ret:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# sema_ownership_all(): runs ownership & borrow verification on every defined function in g_fns
sema_ownership_all:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    sub rsp, 8

    xor ebx, ebx
    mov r12, qword ptr [rip + g_fn_count]
.Loa_loop:
    cmp rbx, r12
    jae .Loa_done
    mov rdi, rbx
    call sema_ownership_fn
    inc rbx
    jmp .Loa_loop

.Loa_done:
    add rsp, 8
    pop r12
    pop rbx
    leave
    ret
