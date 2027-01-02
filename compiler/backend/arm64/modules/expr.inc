# compiler/backend/arm64/modules/expr.inc — Expressions, closures, methods & calls
# --- Expressions (result in x0) ---
a64_emit_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lae_zero
    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;        je .Lae_int
    cmp eax, NODE_FLOAT;      je .Lae_int
    cmp eax, NODE_BOOL;       je .Lae_bool
    cmp eax, NODE_STR;        je .Lae_str
    cmp eax, NODE_IDENT;      je .Lae_ident
    cmp eax, NODE_UNARY;      je .Lae_unary
    cmp eax, NODE_CAST;       je .Lae_cast
    cmp eax, NODE_BINARY;     je .Lae_binary
    cmp eax, NODE_CALL;       je .Lae_call
    cmp eax, NODE_INDEX;      je .Lae_index
    cmp eax, NODE_LEN;        je .Lae_arr_len
    cmp eax, NODE_ENUM_VAL;   je .Lae_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lae_struct_lit
    cmp eax, NODE_FIELD;      je .Lae_field
    cmp eax, NODE_NULL;       je .Lae_null
    cmp eax, NODE_OPT_WRAP;   je .Lae_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lae_opt_unwrap
    cmp eax, NODE_COALESCE;   je .Lae_coalesce
    cmp eax, NODE_RES_OK;     je .Lae_res_ctor
    cmp eax, NODE_RES_ERR;    je .Lae_res_ctor
    cmp eax, NODE_TRY_OP;     je .Lae_try_op
    cmp eax, NODE_METHOD;     je .Lae_method
    cmp eax, NODE_CLOSURE;    je .Lae_closure
    cmp eax, NODE_CAP_LOAD;   je .Lae_cap_load
    cmp eax, NODE_CALL_IND;   je .Lae_call_ind
    cmp eax, NODE_MATCH;      je .Lae_match
    cmp eax, NODE_AWAIT;      je .Lae_await
.Lae_zero:
    call a64_zero_x0
    jmp .Lae_ret

.Lae_match:
    mov rdi, r12
    call a64_emit_switch
    jmp .Lae_ret

.Lae_await:
    call a64_expr_a
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lae_ret                            # fused direct call: result already in x0!
    WORD_PAIR 0xAA0003E1, 0xD2800020  # mov x1, x0 (handle) ; mov x0, #1 (op=1: join)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lae_int:
.Lae_bool:
    xor edi, edi
    mov rsi, qword ptr [r12 + NODE_OFF_A]
    call a64_mov_imm64
    jmp .Lae_ret

.Lae_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_add_rodata
    xor edi, edi
    mov esi, eax
    call a64_emit_adr_rodata
    jmp .Lae_ret

.Lae_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    mov edi, eax
    call ty_sret_size
    test eax, eax
    jz .Lae_ident_scalar
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var
    jmp .Lae_ret
.Lae_ident_scalar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var
    jmp .Lae_ret

.Lae_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ev_agg
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_mov_imm64
    jmp .Lae_ret
.Lae_ev_agg:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # temp slot var_id
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_mov_imm64                      # x0 = tag
    mov edi, r13d
    call a64_lea_var_x3  # x3 = &temp_slot
    mov edi, 0xF9000060; call a64_emit32    # str x0, [x3, #0]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov r15d, 1                             # slot 1..4
.Lae_ev_loop:
    cmp r14, -1
    je .Lae_ev_done
    mov rdi, r14
    call a64_emit_expr
    mov edi, r13d
    call a64_lea_var_x3  # x3 = &temp_slot
    mov edi, r15d
    shl edi, 10
    or edi, 0xF9000060                      # str x0, [x3, #8*slot]
    call a64_emit32
    inc r15d
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lae_ev_loop
.Lae_ev_done:
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # return &temp_slot in x0
    jmp .Lae_ret

.Lae_struct_lit:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM] # temp slot var_id
    mov rdi, r12
    mov esi, r13d
    xor edx, edx
    call a64_emit_struct_lit_into
    mov edi, r13d
    xor esi, esi
    call a64_lea_var                        # return &temp_slot in x0
    jmp .Lae_ret

.Lae_field:
    call a64_expr_a  # x0 = struct ptr
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_add_reg_imm                    # x0 = &struct.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ret                            # nested aggregate: return pointer in x0
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call a64_load_x3
    jmp .Lae_ret

.Lae_null:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_lea_var_x3  # x3 = &temp_slot
    WORD_PAIR 0xF900007F, 0xF900047F  # str xzr, [x3, #0] ; str xzr, [x3, #8]
    mov edi, 0xAA0303E0; call a64_emit32  # mov x0, x3
    jmp .Lae_ret

.Lae_opt_wrap:
    call a64_expr_a  # x0 = scalar val or agg ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    mov ebx, eax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jnz .Lae_ow_agg
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_lea_var_x3  # x3 = &temp_slot
    WORD_PAIR 0xF9000460, 0xD2800020  # str x0, [x3, #8] ; movz x0, #1
    WORD_PAIR 0xF9000060, 0xAA0303E0  # str x0, [x3, #0] ; mov x0, x3
    jmp .Lae_ret
.Lae_ow_agg:
    call a64_mov_x1_x0    # mov x1, x0 (src)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_lea_var_x2  # x2 = &temp_slot
    WORD_PAIR 0xD2800020, 0xF9000040  # movz x0, #1 ; str x0, [x2, #0] (tag = 1)
    mov edi, 0x91002042; call a64_emit32  # add x2, x2, #8 (dst = &temp_slot.val)
    mov edi, ebx
    call ty_exact_size
    mov edi, eax
    call a64_emit_agg_copy_bytes
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var                        # x0 = &temp_slot
    jmp .Lae_ret

.Lae_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_lea_var                        # x0 = &local_opt
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = byref_opt_ptr
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
3:  mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
    jmp .Lae_ret

# --- Closure Construction on ARM64 (`NODE_CLOSURE`: 16B `{ fn_ptr, env_ptr }`) ---
.Lae_closure:
    xor edi, edi
    mov esi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_emit_fn_addr                   # x0 = target_fn
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var                        # x9 = &closure_slot
    mov edi, 0xF9000120; call a64_emit32    # str x0, [x9, #0]

    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    test r14d, r14d
    jnz .Lae_cl_capturing
    mov edi, 0xF900053F; call a64_emit32    # str xzr, [x9, #8]
    jmp .Lae_cl_ret

.Lae_cl_capturing:
    dec r14d
    imul r15, r14, CAP_ENTRY_SIZE
    lea rax, [rip + g_captures]
    add r15, rax
    xor edi, edi
    mov esi, dword ptr [r15 + 4]            # env_bytes
    call a64_mov_imm64
    mov edi, HELPER_STR_ALLOC
    call a64_helper_direct  # x0 = env_ptr
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var
    mov edi, 0xF9000520; call a64_emit32    # str x0, [x9, #8]

    xor ebx, ebx
.Lae_cl_loop:
    cmp ebx, dword ptr [r15 + 0]
    jae .Lae_cl_ret
    mov edi, dword ptr [r15 + 48 + rbx * 4] # cap_ty
    call ty_agg_size
    test eax, eax
    jnz .Lae_cl_agg
    # 8-byte scalar / f64 / f32 / str / bool / unit-enum capture
    mov edi, dword ptr [r15 + 16 + rbx * 4] # outer var_id (a64_load_var handles freg via fmov!)
    xor esi, esi
    call a64_load_var                       # x0 = captured value
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 9
    call a64_lea_var
    mov edi, 0xF9400529; call a64_emit32    # ldr x9, [x9, #8] (env_ptr)
    mov esi, dword ptr [r15 + 80 + rbx * 4] # env_off
    test esi, esi
    jz 1f
    mov edi, 9
    call a64_add_reg_imm
1:  mov edi, 0xF9000120; call a64_emit32    # str x0, [x9]
    jmp .Lae_cl_next
.Lae_cl_agg:
    push rax                                # agg_sz
    mov edi, dword ptr [r15 + 16 + rbx * 4]
    mov esi, 1
    call a64_emit_vec_ptr                   # x1 = src addr (handles VMETA_BYREF!)
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call a64_lea_var_x2
    mov edi, 0xF9400442; call a64_emit32    # ldr x2, [x2, #8] (env_ptr)
    mov esi, dword ptr [r15 + 80 + rbx * 4]
    test esi, esi
    jz 2f
    mov edi, 2
    call a64_add_reg_imm
2:  pop rdi                                 # agg_sz
    call a64_emit_agg_copy_bytes
.Lae_cl_next:
    inc ebx
    jmp .Lae_cl_loop

.Lae_cl_ret:
    mov edi, dword ptr [r12 + NODE_OFF_D]
    xor esi, esi
    call a64_lea_var                        # x0 = &{fn_ptr, env_ptr}
    jmp .Lae_ret

# --- Captured Variable Load on ARM64 (`NODE_CAP_LOAD`) ---
.Lae_cap_load:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var                       # x0 = env_ptr
    mov esi, dword ptr [r12 + NODE_OFF_EXTRA]
    test esi, esi
    jz 1f
    xor edi, edi
    call a64_add_reg_imm
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lae_ret                            # aggregate: return pointer in x0
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0]
    jmp .Lae_ret

# --- Indirect Closure Call on ARM64 (`NODE_CALL_IND`, native AAPCS64 d0..d3 for f64!) ---
.Lae_call_ind:
    sub rsp, 32                             # [0..15]=push_is_fp[16], [16..31]=push_reg[16]
    # Free previous temp Vec/SB/Map/Set slot if returning an owned container
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
1:  # Evaluate callee -> x0 = &{fn_ptr, env_ptr}
    call a64_expr_a
    # Push fn_ptr: ldr x1, [x0, #0]; str x1, [sp, #-16]!
    WORD_PAIR 0xF9400001, 0xF81F0FE1

    xor r14d, r14d                          # total pushed ABI args
    xor r15d, r15d                          # int reg index (ix)
    xor ebx, ebx                            # f64 reg index (fx)
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 2f
    # Aggregate return: save env_ptr in x10, push &sret_temp (x0), then push env_ptr (x1)
    mov edi, 0xF940040A; call a64_emit32    # ldr x10, [x0, #8]
    mov edi, dword ptr [r12 + NODE_OFF_D]; xor esi, esi; call a64_lea_var
    call a64_push_x0
    mov byte ptr [rsp + r14], 0
    mov byte ptr [rsp + 16 + r14], r15b
    inc r14d; inc r15d
    mov edi, 0xAA0A03E0; call a64_emit32    # mov x0, x10
    jmp 3f
2:  mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
3:  call a64_push_x0                        # push env_ptr
    mov byte ptr [rsp + r14], 0
    mov byte ptr [rsp + 16 + r14], r15b
    inc r14d; inc r15d

    # Look up FnType param types to route TY_F64 args into d0..d3
    mov eax, dword ptr [r12 + NODE_OFF_C]
    sub eax, TY_FN_BASE
    shl rax, FNTYPE_SHIFT
    lea rcx, [rip + g_fntypes]
    add rax, rcx
    push rax                                # [rsp+0]=fnt_ptr (shifts stack by +8!)
    mov r13, qword ptr [r12 + NODE_OFF_B]   # arg cursor
    xor ecx, ecx                            # user arg idx k
4:  cmp r13, -1
    je 5f
    push rcx
    call a64_expr_r13_push
    pop rcx
    mov rax, qword ptr [rsp]                # fnt_ptr
    mov edx, dword ptr [rax + FNTYPE_OFF_PTYPES + rcx * 4]
    cmp edx, TY_F64
    je 41f
    mov byte ptr [rsp + 8 + r14], 0
    mov byte ptr [rsp + 24 + r14], r15b
    inc r15d
    jmp 42f
41: mov byte ptr [rsp + 8 + r14], 1
    mov byte ptr [rsp + 24 + r14], bl
    inc ebx
42: inc r14d
    inc ecx
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp 4b
5:  add rsp, 8                              # drop fnt_ptr

    # Pop args in reverse order into x0..x5 / d0..d3
    dec r14d
6:  cmp r14d, 0
    jl 7f
    cmp byte ptr [rsp + r14], 0
    jne 61f
    movzx edi, byte ptr [rsp + 16 + r14]
    call a64_pop
    jmp 62f
61: mov edi, 16
    call a64_pop                            # pop into x16
    movzx edi, byte ptr [rsp + 16 + r14]
    or edi, 0x9E670200                      # fmov d<reg>, x16
    call a64_emit32
62: dec r14d
    jmp 6b
7:  # Pop fn_ptr into x16 and blr x16
    mov edi, 16; call a64_pop
    mov edi, 0xD63F0200; call a64_emit32    # blr x16
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F64
    jne 8f
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
8:  add rsp, 32
    jmp .Lae_ret

.Lae_coalesce:
    call a64_expr_a  # x0 = opt_ptr
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    mov edi, 1
    call a64_emit_cbz_ph                    # cbz x1, .fallback
    mov r13, rax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jnz 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 15f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp 2f
15: mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
2:  call a64_emit_b_ph                      # b .done
    mov r14, rax
    mov edi, r13d
    call a64_patch_b19_here
    call a64_expr_b
    mov edi, r14d
    call a64_patch_b26_here
    jmp .Lae_ret

.Lae_res_ctor:
    mov r13d, dword ptr [r12 + NODE_OFF_SYM]
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    sub eax, TY_RES_BASE
    shl rax, RES_SHIFT
    lea rcx, [rip + g_results]
    xor r14d, r14d                          # tag 0 = ok
    mov r15d, dword ptr [rcx + rax + RES_OFF_OK_TY]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_RES_OK
    je 1f
    mov r14d, 1                             # tag 1 = err
    mov r15d, dword ptr [rcx + rax + RES_OFF_ERR_TY]
1:  call a64_expr_a
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz 2f
    mov edi, r13d
    call a64_lea_var_x3  # x3 = &temp_slot
    mov edi, 0xF9000460; call a64_emit32    # str x0, [x3, #8]
    jmp 3f
2:  push rax                                # agg_size
    call a64_mov_x1_x0    # mov x1, x0
    mov edi, r13d
    call a64_lea_var_x2  # x2 = &temp_slot
    mov edi, 0x91002042; call a64_emit32    # add x2, x2, #8
    pop rdi
    call a64_emit_agg_copy
    mov edi, r13d
    call a64_lea_var_x3  # x3 = &temp_slot
3:  xor edi, edi
    mov esi, r14d
    call a64_mov_imm64                      # x0 = tag
    WORD_PAIR 0xF9000060, 0xAA0303E0  # str x0, [x3, #0] ; mov x0, x3
    jmp .Lae_ret

.Lae_try_op:
    call a64_expr_a  # x0 = res_ptr
    mov edi, 0xF9400001; call a64_emit32    # ldr x1, [x0, #0]
    mov edi, 1
    call a64_emit_cbz_ph                    # cbz x1, .ok
    mov r13, rax

    mov r14d, dword ptr [r12 + NODE_OFF_AUX] # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lae_to_catch

    # Propagate via hidden sret_ptr (var_id 0)
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi
    call a64_load_var_x2  # x2 = sret_ptr
    WORD_PAIR 0xD2800024, 0xF9000044  # movz x4, #1 ; str x4, [x2, #0]
    WORD_PAIR 0x91002021, 0x91002042  # add x1, x1, #8 ; add x2, x2, #8
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 1f
    WORD_PAIR 0xF9400024, 0xF9000044  # ldr x4, [x1, #0] ; str x4, [x2, #0]
    jmp 2f
1:  mov edi, eax
    call a64_emit_agg_copy
2:  xor edi, edi
    xor esi, esi
    call a64_load_var                       # x0 = sret_ptr
    call a64_emit_deferred_return
    call a64_emit_epilogue
    jmp .Lae_to_ok

.Lae_to_catch:
    mov r15, qword ptr [rip + a64_try_frame]
    mov ebx, dword ptr [r15 + 8]
    cmp ebx, -1
    je .Lae_to_jmp
    mov edi, r14d
    call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    mov edi, ebx
    xor esi, esi
    call a64_store_var
    jmp .Lae_to_jmp
3:  push rax
    mov edi, 0x91002001; call a64_emit32    # add x1, x0, #8
    mov edi, ebx
    call a64_lea_var_x2  # x2 = &catch_err_var
    pop rdi
    call a64_emit_agg_copy
.Lae_to_jmp:
    mov rsi, r15
    mov edi, DEFER_EXIT_CATCH
    call backend_emit_deferred
    # Link pending error branches through the word reserved for each B.
    mov eax, dword ptr [rip + g_code_len]
    mov edi, dword ptr [r15 + 24]
    mov dword ptr [r15 + 24], eax
    call a64_emit32

.Lae_to_ok:
    mov edi, r13d
    call a64_patch_b19_here
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 4f
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
4:  mov edi, 0x91002000; call a64_emit32    # add x0, x0, #8
    jmp .Lae_ret

.Lae_unary:
    call a64_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, TOK_MINUS; je .Lae_neg
    cmp eax, TOK_BANG;  je .Lae_not
    cmp eax, TOK_TILDE; je .Lae_bnot
    jmp .Lae_ret
.Lae_neg:
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]
    cmp r14d, TY_F64; je .Lae_neg_f64
    cmp r14d, TY_F32; je .Lae_neg_f32
    cmp r14d, TY_I64
    jne 1f
    mov edi, 0xEB0003E0; call a64_emit32    # negs x0, x0
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lae_ret
    mov rdi, r12
    call a64_set_loc
    mov edi, 6                              # b.vs
    call a64_trap_ne
    jmp .Lae_ret
.Lae_neg_f64:
    WORD_PAIR 0x9E670000, 0x1E614000  # fmov d0, x0 ; fneg d0, d0
    mov edi, 0x9E660000; call a64_emit32  # fmov x0, d0
    jmp .Lae_ret
.Lae_neg_f32:
    WORD_PAIR 0x1E270000, 0x1E214000  # fmov s0, w0 ; fneg s0, s0
    mov edi, 0x1E260000; call a64_emit32  # fmov w0, s0
    jmp .Lae_ret
1:  mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0
    mov rdi, r12
    call a64_set_loc
    mov edi, r14d
    call a64_emit_norm_check
    jmp .Lae_ret
.Lae_not:
    WORD_PAIR 0xF100001F, 0x9A9F17E0  # cmp x0, #0 ; cset x0, eq (csinc x0, xzr, xzr, ne)
    jmp .Lae_ret
.Lae_bnot:
    mov edi, 0xAA2003E0; call a64_emit32    # mvn x0, x0
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_emit_wrap
    jmp .Lae_ret

.Lae_cast:
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]   # src type
    mov r14d, dword ptr [r12 + NODE_OFF_TYPE]  # dst type
    cmp r13d, r14d
    jne 90f
    call a64_expr_a
    jmp .Lae_ret
90: cmp r13d, TY_F64
    jne 91f
    cmp r14d, TY_F32
    je 91f
    # Fast direct f64 -> int cast (zero fmov d0, x0!)
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into
    cmp r14d, TY_U64; je 7f
    mov edi, 0x9E780000; call a64_emit32    # fcvtzs x0, d0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
91: call a64_expr_a
    cmp r14d, TY_F32; je .Lae_cast_to_flt
    cmp r14d, TY_F64; je .Lae_cast_to_flt
    cmp r13d, TY_F32; je .Lae_cast_from_flt
    cmp r13d, TY_F64; je .Lae_cast_from_flt
    cmp r14d, TY_BOOL
    je 1f
    mov edi, r14d
    call a64_emit_wrap
    jmp .Lae_ret
1:
    WORD_PAIR 0xF100001F, 0x9A9F07E0  # cmp x0, #0 ; cset x0, ne
    jmp .Lae_ret
.Lae_cast_to_flt:
    cmp r13d, TY_F64; je .Lae_c_f64_f32
    cmp r13d, TY_F32; je .Lae_c_f32_f64
    cmp r14d, TY_F32; je .Lae_c_int_f32
    cmp r13d, TY_U64; je 2f
    mov edi, 0x9E620000; call a64_emit32    # scvtf d0, x0
    jmp 3f
2:  mov edi, 0x9E630000; call a64_emit32    # ucvtf d0, x0
3:  mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret
.Lae_c_int_f32:
    cmp r13d, TY_U64; je 4f
    mov edi, 0x9E220000; call a64_emit32    # scvtf s0, x0
    jmp 5f
4:  mov edi, 0x9E230000; call a64_emit32    # ucvtf s0, x0
5:  mov edi, 0x1E260000; call a64_emit32    # fmov w0, s0
    jmp .Lae_ret
.Lae_c_f64_f32:
    WORD_PAIR 0x9E670000, 0x1E624000  # fmov d0, x0 ; fcvt s0, d0
    mov edi, 0x1E260000; call a64_emit32  # fmov w0, s0
    jmp .Lae_ret
.Lae_c_f32_f64:
    WORD_PAIR 0x1E270000, 0x1E22C000  # fmov s0, w0 ; fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32  # fmov x0, d0
    jmp .Lae_ret
.Lae_cast_from_flt:
    cmp r13d, TY_F32; je 6f
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    cmp r14d, TY_U64; je 7f
    mov edi, 0x9E780000; call a64_emit32    # fcvtzs x0, d0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
7:  mov edi, 0x9E790000; call a64_emit32    # fcvtzu x0, d0
    jmp .Lae_ret
6:  mov edi, 0x1E270000; call a64_emit32    # fmov s0, w0
    cmp r14d, TY_U64; je 8f
    mov edi, 0x9E380000; call a64_emit32    # fcvtzs x0, s0
    mov edi, r14d; call a64_emit_wrap
    jmp .Lae_ret
8:  mov edi, 0x9E390000; call a64_emit32    # fcvtzu x0, s0
    jmp .Lae_ret

.Lae_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp ebx, TOK_AND; je .Lae_and
    cmp ebx, TOK_OR;  je .Lae_or
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_NULL
    je .Lae_null_cmp
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lae_str_op

    # Native f64 path (zero stack push/pop, zero intermediate int<->FP fmov!)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_F64
    jne .Lae_bin_nonf64
    cmp ebx, TOK_EQ; jb .Lae_bin_f64_arith
    cmp ebx, TOK_GE; ja .Lae_bin_f64_arith
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call a64_emit_fcmp_pair
    jmp .Lae_fcmp_cc
.Lae_bin_f64_arith:
    mov rdi, r12
    sub rdi, qword ptr [rip + g_nodes]
    shr rdi, NODE_SHIFT
    xor esi, esi; xor edx, edx
    call a64_emit_fexpr_into
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret

.Lae_bin_nonf64:
    # Direct register-immediate & register-register ARM64 ALU (zero mov/stack glue!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je .Lae_bin_fast_chk
    cmp eax, TY_U64; je .Lae_bin_fast_chk
    cmp eax, TY_PTR; jne .Lae_bin_std
.Lae_bin_fast_chk:
    # Check if RHS is NODE_INT for direct ARM64 immediate instruction (add/sub/cmp/lsl/asr/lsr/and-mask)
    mov r14, qword ptr [r12 + NODE_OFF_B]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_try_rr
    mov r15, qword ptr [r14 + NODE_OFF_A]   # r15 = imm64
    # Fast +/- with 12-bit imm (0..4095)
    cmp ebx, TOK_PLUS;       je .Lae_bf_addsub_imm
    cmp ebx, TOK_MINUS;      je .Lae_bf_addsub_imm
    cmp ebx, TOK_PLUS_WRAP;  je .Lae_bf_addsub_imm
    cmp ebx, TOK_MINUS_WRAP; je .Lae_bf_addsub_imm
    # Fast cmp with 12-bit imm (0..4095)
    cmp ebx, TOK_EQ; jb .Lae_bf_chk_shift
    cmp ebx, TOK_GE; ja .Lae_bf_chk_shift
    cmp r15, 4095; ja .Lae_bin_std
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10
    or edi, eax; or edi, 0xF100001F         # cmp xRn, #imm12
    call a64_emit32
    jmp .Lae_cmp_finish
.Lae_bf_addsub_imm:
    cmp r15, 4095; ja .Lae_bin_std
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10; or edi, eax
    cmp ebx, TOK_PLUS_WRAP;  je 2f
    cmp ebx, TOK_MINUS_WRAP; je 2f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 2f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 2f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 3f
    or edi, 0xF1000000; call a64_emit32     # subs x0, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 4f; mov edi, 3
4:  call a64_trap_ne; jmp .Lae_ret
3:  or edi, 0xB1000000; call a64_emit32     # adds x0, xRn, #imm12
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 5f; mov edi, 2
5:  call a64_trap_ne; jmp .Lae_ret
2:  cmp ebx, TOK_PLUS; je 6f
    cmp ebx, TOK_PLUS_WRAP; je 6f
    or edi, 0xD1000000; call a64_emit32; jmp .Lae_ret # sub x0, xRn, #imm12
6:  or edi, 0x91000000; call a64_emit32; jmp .Lae_ret # add x0, xRn, #imm12

.Lae_bf_chk_shift:
    cmp ebx, TOK_SLASH; je .Lae_bf_chk_div
    cmp ebx, TOK_PERCENT; je .Lae_bf_chk_div
    cmp ebx, TOK_STAR; je .Lae_bf_chk_mul
    cmp ebx, TOK_STAR_WRAP; je .Lae_bf_chk_mul
    cmp ebx, TOK_SHL; je .Lae_bf_shl_imm
    cmp ebx, TOK_SHR; je .Lae_bf_shr_imm
    cmp ebx, TOK_AMP; jne .Lae_bin_std
    jmp .Lae_bf_and_imm
.Lae_bf_chk_mul:
    mov rdi, r12; call a64_set_loc
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r15
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    xor r8d, r8d
    call a64_try_const_mul
    test eax, eax
    jnz .Lae_ret
    jmp .Lae_bin_std
.Lae_bf_chk_div:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_I64; je 1f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne .Lae_bin_std
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, r15
    mov edx, ebx
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    xor r8d, r8d
    call a64_try_const_divmod
    test eax, eax
    jnz .Lae_ret
    jmp .Lae_bin_std
.Lae_bf_and_imm:
    # Fast `x & ((1<<bits)-1)` (1..63 bits: 0xFF, 0x7F, 0x3F, 0xFFFF, 0x7FFFFFFF, 0xFFFFFFFF!)
    test r15, r15; jle .Lae_bin_std
    lea rax, [r15 + 1]
    mov rcx, rax; dec rcx; test rax, rcx; jnz .Lae_bin_std
    bsf r15, rax                            # r15 = bits (1..63)
    dec r15d                                # imms = bits - 1
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  shl eax, 5
    mov edi, r15d; shl edi, 10; or edi, eax; or edi, 0x92400000 # and x0, xRn, #mask
    call a64_emit32
    jmp .Lae_ret
.Lae_bf_shl_imm:
    cmp r15, 63; ja .Lae_bin_std
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  test r15d, r15d; jnz 2f
    test eax, eax; jz .Lae_ret
    xor edi, edi; mov esi, eax; call a64_mov_rr; jmp .Lae_ret
2:  shl eax, 5
    mov ecx, 64; sub ecx, r15d; and ecx, 63; shl ecx, 16 # immr
    mov edx, 63; sub edx, r15d; shl edx, 10              # imms
    mov edi, 0xD3400000; or edi, ecx; or edi, edx; or edi, eax # lsl x0, xRn, #k
    call a64_emit32
    jmp .Lae_ret
.Lae_bf_shr_imm:
    cmp r15, 63; ja .Lae_bin_std
    call a64_ireg_a
    cmp eax, 0; jge 1f
    call a64_expr_a
    xor eax, eax
1:  test r15d, r15d; jnz 2f
    test eax, eax; jz .Lae_ret
    xor edi, edi; mov esi, eax; call a64_mov_rr; jmp .Lae_ret
2:  shl eax, 5
    mov ecx, r15d; shl ecx, 16
    mov edi, 0x9340FC00                     # asr x0, xRn, #k (i64)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    jne 3f
    mov edi, 0xD340FC00                     # lsr x0, xRn, #k (u64)
3:  or edi, ecx; or edi, eax
    call a64_emit32
    jmp .Lae_ret

.Lae_bin_try_rr:
    # Fast reg-reg direct ALU when BOTH lhs and rhs live in registers (0 movs, 0 stack!)
    call a64_ireg_a; mov r14d, eax
    cmp r14d, 0; jl .Lae_bin_std
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg; mov r15d, eax
    cmp r15d, 0; jl .Lae_bin_std
    # Comparisons: cmp xRn, xRm
    cmp ebx, TOK_EQ; jb .Lae_bf_rr_alu
    cmp ebx, TOK_GE; ja .Lae_bf_rr_alu
    mov edi, r15d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xEB00001F         # cmp xRn, xRm
    call a64_emit32
    jmp .Lae_cmp_finish
.Lae_bf_rr_alu:
    mov edi, r15d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax
    cmp ebx, TOK_AMP;        jne 1f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
1:  cmp ebx, TOK_PIPE;       jne 2f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
2:  cmp ebx, TOK_CARET;      jne 3f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
3:  cmp ebx, TOK_PLUS_WRAP;  jne 31f; or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
31: cmp ebx, TOK_MINUS_WRAP; jne 32f; or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
32: cmp ebx, TOK_STAR_WRAP;  jne 33f; or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret
33: cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 39f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 39f
    cmp ebx, TOK_PLUS;  je 34f
    cmp ebx, TOK_MINUS; jne .Lae_bin_std
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    or edi, 0xEB000000; call a64_emit32     # subs x0, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 35f; mov edi, 3
35: call a64_trap_ne; jmp .Lae_ret
34: push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    or edi, 0xAB000000; call a64_emit32     # adds x0, xRn, xRm
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 36f; mov edi, 2
36: call a64_trap_ne; jmp .Lae_ret
39: cmp ebx, TOK_PLUS;  jne 4f; or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
4:  cmp ebx, TOK_MINUS; jne 5f; or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
5:  cmp ebx, TOK_STAR;  jne .Lae_bin_std; or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret

.Lae_bin_std:
    # Standard fast integer/f32 binary path: skip push/pop if rhs OR lhs is register ident or int literal
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_ireg
    cmp eax, 0
    jl .Lae_bin_chk_imm
    push rax
    call a64_expr_a
    pop rsi
    mov edi, 1
    call a64_mov_rr                         # mov x1, x<rhs>
    jmp .Lae_bin_have_ops
.Lae_bin_chk_imm:
    mov rax, qword ptr [r12 + NODE_OFF_B]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_chk_klen
    push qword ptr [rax + NODE_OFF_A]
    call a64_expr_a
    pop rsi
    mov edi, 1
    call a64_mov_imm64                      # x1 = rhs imm
    jmp .Lae_bin_have_ops
.Lae_bin_chk_klen:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_klen_off
    test eax, eax; jz .Lae_bin_chk_lhs_reg
    push rax
    call a64_expr_a
    pop rax
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A1; or edi, eax        # ldur x1, [x29, #-klen_off] (0 calls, 0 spills!)
    call a64_emit32
    jmp .Lae_bin_have_ops
.Lae_bin_chk_lhs_reg:
    # Zero-stack fast path: `reg_lhs <op> complex_rhs`!
    call a64_ireg_a
    cmp eax, 0
    jl .Lae_bin_chk_lhs_imm
    push rax
    call a64_expr_b  # x0 = rhs
    pop r14                                 # r14d = x<lhs>
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 10f
    cmp eax, TY_U64; je 10f
    cmp eax, TY_PTR; jne 19f
10: cmp ebx, TOK_EQ; jb 11f
    cmp ebx, TOK_GE; ja 11f
    mov edi, r14d; shl edi, 5
    or edi, 0xEB00001F                      # cmp x<lhs>, x0
    call a64_emit32
    jmp .Lae_cmp_finish
11: mov edi, r14d; shl edi, 5
    cmp ebx, TOK_AMP;        jne 12f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
12: cmp ebx, TOK_PIPE;       jne 13f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
13: cmp ebx, TOK_CARET;      jne 14f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
14: cmp ebx, TOK_PLUS_WRAP;  je 161f
    cmp ebx, TOK_MINUS_WRAP; je 16f
    cmp ebx, TOK_PLUS;       je 15f
    cmp ebx, TOK_MINUS;      jne 19f
15: cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 160f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 160f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 151f
    or edi, 0xEB000000; call a64_emit32     # subs x0, x<lhs>, x0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 152f; mov edi, 3
152: call a64_trap_ne; jmp .Lae_ret
151: or edi, 0xAB000000; call a64_emit32    # adds x0, x<lhs>, x0
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 153f; mov edi, 2
153: call a64_trap_ne; jmp .Lae_ret
160: cmp ebx, TOK_PLUS; je 161f
16: or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret # sub x0, x<lhs>, x0
161: or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret # add x0, x<lhs>, x0
19: call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_rr
    jmp .Lae_bin_have_ops
.Lae_bin_chk_lhs_imm:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_bin_chk_shift_rhs
    push qword ptr [rax + NODE_OFF_A]
    call a64_expr_b
    call a64_mov_x1_x0    # mov x1, x0
    pop rsi
    xor edi, edi; call a64_mov_imm64        # x0 = lhs imm
    jmp .Lae_bin_have_ops
.Lae_bin_chk_shift_rhs:
    # Hardware shifted-register RHS: `expr <op> (xRm <<|>> #k)` (ZERO stack ops, 1 insn!)
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 30f
    cmp eax, TY_U64; je 30f
    cmp eax, TY_PTR; jne .Lae_bin_push
30: mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_shifted_ireg
    cmp eax, 0; jl .Lae_bin_push
    # Check op is supported by shifted-register instruction
    cmp ebx, TOK_AMP;        je 31f
    cmp ebx, TOK_PIPE;       je 31f
    cmp ebx, TOK_CARET;      je 31f
    cmp ebx, TOK_PLUS;       je 31f
    cmp ebx, TOK_MINUS;      je 31f
    cmp ebx, TOK_PLUS_WRAP;  je 31f
    cmp ebx, TOK_MINUS_WRAP; je 31f
    cmp ebx, TOK_EQ;  jb .Lae_bin_push
    cmp ebx, TOK_GE;  ja .Lae_bin_push
31: push rax; push rcx
    call a64_expr_a
    pop rcx; pop r14                        # r14d = xRm, ecx = shift_field
    mov edi, r14d; shl edi, 16; or edi, ecx # Rn=x0(0), Rd=x0(0)
    cmp ebx, TOK_EQ; jb 32f
    cmp ebx, TOK_GE; ja 32f
    or edi, 0xEB00001F; call a64_emit32     # cmp x0, xRm, shift #k
    jmp .Lae_cmp_finish
32: cmp ebx, TOK_AMP;        jne 33f; or edi, 0x8A000000; call a64_emit32; jmp .Lae_ret
33: cmp ebx, TOK_PIPE;       jne 34f; or edi, 0xAA000000; call a64_emit32; jmp .Lae_ret
34: cmp ebx, TOK_CARET;      jne 35f; or edi, 0xCA000000; call a64_emit32; jmp .Lae_ret
35: cmp ebx, TOK_PLUS_WRAP;  je 38f
    cmp ebx, TOK_MINUS_WRAP; je 39f
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_PTR; je 37f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 37f
    push rdi; mov rdi, r12; call a64_set_loc; pop rdi
    cmp ebx, TOK_PLUS; je 36f
    or edi, 0xEB000000; call a64_emit32     # subs x0, x0, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 361f; mov edi, 3
361: call a64_trap_ne; jmp .Lae_ret
36: or edi, 0xAB000000; call a64_emit32     # adds x0, x0, xRm, shift #k
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 362f; mov edi, 2
362: call a64_trap_ne; jmp .Lae_ret
37: cmp ebx, TOK_PLUS; je 38f
39: or edi, 0xCB000000; call a64_emit32; jmp .Lae_ret
38: or edi, 0x8B000000; call a64_emit32; jmp .Lae_ret
.Lae_bin_push:
    # Zero-spill scratch register stack (x6, x7) for nested call-free integer/memRead exprs
    mov rcx, qword ptr [rip + a64_x67_depth]
    cmp rcx, 2; jae .Lae_bin_do_push
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_F32; je .Lae_bin_do_push
    cmp eax, TY_F64; je .Lae_bin_do_push
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_x67_safe
    test eax, eax; jz .Lae_bin_do_push
    call a64_expr_a
    mov rcx, qword ptr [rip + a64_x67_depth]
    lea r14d, [ecx + 6]                     # x6 (depth 0) or x7 (depth 1)
    inc rcx
    mov qword ptr [rip + a64_x67_depth], rcx
    push r14
    mov edi, r14d; xor esi, esi; call a64_mov_rr # mov x6/x7, x0
    call a64_expr_b
    pop r14
    dec qword ptr [rip + a64_x67_depth]
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_mov_rr # mov x0, x6/x7
    jmp .Lae_bin_have_ops
.Lae_bin_do_push:
    call a64_args_to_x1_x0  # mov x1, x0 ; x0 = lhs
.Lae_bin_have_ops:

    cmp ebx, TOK_EQ;  jb .Lae_arith
    cmp ebx, TOK_GE;  ja .Lae_arith

    # Comparison -> bool (0/1) in x0
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_F64; je .Lae_fcmp64
    cmp eax, TY_F32; je .Lae_fcmp32
    mov edi, 0xEB01001F; call a64_emit32    # cmp x0, x1
.Lae_cmp_finish:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    lea rcx, [rip + g_ty_unsigned]
    cmp byte ptr [rcx + rax], 0
    jne .Lae_cmp_u
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 11; je .Lae_cset
    cmp ebx, TOK_LE;  mov edx, 13; je .Lae_cset
    cmp ebx, TOK_GT;  mov edx, 12; je .Lae_cset
    mov edx, 10                             # ge
    jmp .Lae_cset
.Lae_fcmp64:
    WORD_PAIR 0x9E670000, 0x9E670021  # fmov d0, x0 ; fmov d1, x1
    mov edi, 0x1E612000; call a64_emit32  # fcmp d0, d1
    jmp .Lae_fcmp_cc
.Lae_fcmp32:
    WORD_PAIR 0x1E270000, 0x1E270021  # fmov s0, w0 ; fmov s1, w1
    mov edi, 0x1E212000; call a64_emit32  # fcmp s0, s1
.Lae_fcmp_cc:
    # ARM64 fcmp sets NZCV=0011 on NaN: eq(0)/ne(1)/mi(4)/ls(9)/gt(12)/ge(10) are all NaN-safe
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 4;  je .Lae_cset   # mi (N=1)
    cmp ebx, TOK_LE;  mov edx, 9;  je .Lae_cset   # ls (C=0 || Z=1)
    cmp ebx, TOK_GT;  mov edx, 12; je .Lae_cset   # gt (Z=0 && N==V)
    mov edx, 10                                    # ge (N==V)
    jmp .Lae_cset
.Lae_cmp_u:
    cmp ebx, TOK_EQ;  mov edx, 0;  je .Lae_cset
    cmp ebx, TOK_NEQ; mov edx, 1;  je .Lae_cset
    cmp ebx, TOK_LT;  mov edx, 3;  je .Lae_cset   # lo/cc
    cmp ebx, TOK_LE;  mov edx, 9;  je .Lae_cset   # ls
    cmp ebx, TOK_GT;  mov edx, 8;  je .Lae_cset   # hi
    mov edx, 2                                    # hs/cs
.Lae_cset:
    # cset x0, cond == csinc x0, xzr, xzr, invert(cond)
    xor edx, 1
    shl edx, 12
    or edx, 0x9A9F07E0
    mov edi, edx
    call a64_emit32
    jmp .Lae_ret

.Lae_arith:
    mov rdi, r12
    mov rcx, qword ptr [rip + a64_tre_return]
    test rcx, rcx; jz 1f
    mov rax, qword ptr [rcx + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp rax, r12; jne 1f
    mov rdi, rcx
1:  call a64_set_loc
    mov edi, ebx
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    call a64_emit_binop
    jmp .Lae_ret

.Lae_null_cmp:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, r13
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
1:  call a64_emit_expr                      # x0 = opt_ptr
    WORD_PAIR 0xF9400000, 0xF100001F  # ldr x0, [x0, #0] ; cmp x0, #0
    mov edi, 0x9A9F17E0                     # cset x0, eq (== null)
    cmp ebx, TOK_EQ
    je 2f
    mov edi, 0x9A9F07E0                     # cset x0, ne (!= null)
2:  call a64_emit32
    jmp .Lae_ret

.Lae_str_op:
    # Zero-stack fast paths when RHS is NODE_STR / xReg or LHS is xReg
    mov r14, qword ptr [r12 + NODE_OFF_B]
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    # text + integer.toString(): the helper for the integer also copies the text
    cmp ebx, TOK_PLUS; jne .Lae_str_two
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_METHOD; jne .Lae_str_two
    cmp dword ptr [r14 + NODE_OFF_SYM], BUILTIN_TO_STRING; jne .Lae_str_two
    mov eax, dword ptr [r14 + NODE_OFF_AUX]
    cmp eax, TY_STR;  je .Lae_str_two
    cmp eax, TY_BOOL; je .Lae_str_two
    cmp eax, TY_F32;  je .Lae_str_two
    cmp eax, TY_F64;  je .Lae_str_two
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_STR; jne 2f
    mov rdi, qword ptr [r13 + NODE_OFF_A]   # a zero byte would end the text early
    mov rcx, qword ptr [r13 + NODE_OFF_B]
1:  dec rcx; js 1f
    cmp byte ptr [rdi + rcx], 0; jne 1b
    jmp 2f
1:  mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    mov rsi, qword ptr [r13 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata # adr x1, text
    mov rsi, qword ptr [r13 + NODE_OFF_B]
    mov edi, 2; call a64_mov_imm64          # x2 = length
    jmp 4f
2:  call a64_ireg_a
    cmp eax, 0; jl 3f
    mov r13d, eax
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; mov esi, r13d; call a64_mov_rr
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1 (length not known)
    jmp 4f
3:  call a64_expr_a_push
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    call a64_pop_x1                # x1 = text
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1
4:  mov edi, HELPER_I64_TO_STR
    cmp dword ptr [r14 + NODE_OFF_AUX], TY_U64; jne 5f
    mov edi, HELPER_U64_TO_STR
5:  call a64_helper_direct
    jmp .Lae_ret
.Lae_str_two:
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_STR
    jne .Lae_str_chk_rreg
    call a64_expr_a
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, qword ptr [r14 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata # adr x1, ro_off
    jmp .Lae_str_have_ops
.Lae_str_chk_rreg:
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call a64_try_ireg
    cmp eax, 0; jl .Lae_str_chk_lreg
    push rax
    call a64_expr_a
    pop rsi
    mov edi, 1; call a64_mov_rr
    jmp .Lae_str_have_ops
.Lae_str_chk_lreg:
    call a64_ireg_a
    cmp eax, 0; jl .Lae_str_push
    push rax
    call a64_expr_b
    call a64_mov_x1_x0    # mov x1, x0
    pop rsi
    xor edi, edi; call a64_mov_rr
    jmp .Lae_str_have_ops
.Lae_str_push:
    call a64_args_to_x1_x0  # mov x1, x0 ; pop x0
.Lae_str_have_ops:
    cmp ebx, TOK_PLUS
    je .Lae_str_concat
    mov edi, HELPER_STR_EQ; mov esi, HBIT_STR_EQ; call a64_emit_bl_helper
    cmp ebx, TOK_EQ
    je .Lae_ret
    WORD_PAIR 0xF100001F, 0x9A9F17E0  # cmp x0, #0 ; cset x0, eq
    jmp .Lae_ret
.Lae_str_concat:
    mov edi, HELPER_STR_CONCAT; call a64_helper_direct
    jmp .Lae_ret

.Lae_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_STR_LEN, .Lam_str_len
    CASE ebx, BUILTIN_STR_SLICE, .Lam_str_slice
    CASE ebx, BUILTIN_STR_STARTS, .Lam_str_starts
    CASE ebx, BUILTIN_STR_ENDS, .Lam_str_ends
    CASE ebx, BUILTIN_STR_CONTAINS, .Lam_str_contains
    CASE ebx, BUILTIN_STR_INDEX_OF, .Lam_str_indexof
    CASE ebx, BUILTIN_TO_STRING, .Lam_to_string
    CASE ebx, BUILTIN_STR_SPLIT, .Lam_str_split
    CASE ebx, BUILTIN_VEC_PUSH, .Lam_vec_push
    CASE ebx, BUILTIN_VEC_POP, .Lam_vec_pop
    CASE ebx, BUILTIN_VEC_LEN, .Lam_vec_len
    CASE ebx, BUILTIN_VEC_CAP, .Lam_vec_cap
    CASE ebx, BUILTIN_VEC_IS_EMPTY, .Lam_vec_is_empty
    CASE ebx, BUILTIN_VEC_CLEAR, .Lam_vec_clear
    CASE ebx, BUILTIN_SB_APPEND, .Lam_sb_append
    CASE ebx, BUILTIN_SB_APPEND_BYTE, .Lam_sb_app_byte
    CASE ebx, BUILTIN_SB_APPEND_INT, .Lam_sb_app_int
    CASE ebx, BUILTIN_SB_CLEAR, .Lam_vec_clear
    CASE ebx, BUILTIN_SB_TO_STR, .Lam_sb_to_str
    CASE ebx, BUILTIN_MAP_SET, .Lam_map_set
    CASE ebx, BUILTIN_SET_ADD, .Lam_set_add
    CASE ebx, BUILTIN_MAP_GET, .Lam_map_get
    CASE ebx, BUILTIN_MAP_HAS, .Lam_map_has
    CASE ebx, BUILTIN_MAP_REMOVE, .Lam_map_rem
    CASE ebx, BUILTIN_MAP_CLEAR, .Lam_map_clear
    CASE ebx, BUILTIN_STR_TRIM, .Lam_str_trim
    CASE ebx, BUILTIN_STR_REPLACE, .Lam_str_replace
    CASE ebx, BUILTIN_STR_UPPER, .Lam_str_upper
    CASE ebx, BUILTIN_STR_LOWER, .Lam_str_lower
    CASE ebx, BUILTIN_VEC_SORT, .Lam_vec_sort
    CASE ebx, BUILTIN_VEC_REVERSE, .Lam_vec_reverse
    CASE ebx, BUILTIN_VEC_FILL, .Lam_vec_fill
    CASE ebx, BUILTIN_VEC_SUM, .Lam_vec_sum
    SWITCH_END
    cmp ebx, BUILTIN_STR_TRIM_START
    jb .Lae_ret
    cmp ebx, BUILTIN_STR_CHAR_CODE_AT
    jbe .Lam_str_ext
    jmp .Lae_ret

.Lam_map_set:
    call a64_expr_a_push  # push &map
    mov r13, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_r13_push  # push key
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0 (val)
    call a64_pop_x1                # x1 = key
    xor edi, edi; call a64_pop              # x0 = &map
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_SET; call a64_helper_direct
    jmp .Lae_ret

.Lam_set_add:
    call a64_args_to_x1_x0  # mov x1, x0 (key) ; x0 = &set
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_SET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_get:
    call a64_args_to_x1_x0  # mov x1, x0 (key) ; x0 = &map
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2 # x2 = &out_opt
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_has:
    call a64_args_to_x1_x0
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 -> returns bool
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_rem:
    call a64_args_to_x1_x0
    mov edi, 2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_REMOVE; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_clear:
    call a64_expr_a
    mov edi, HELPER_VEC_FREE; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_trim:
    call a64_expr_a
    mov edi, HELPER_STR_TRIM; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_upper:
    mov r14d, 1; jmp 1f
.Lam_str_lower:
    xor r14d, r14d
1:  call a64_expr_a
    mov edi, 1; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_STR_CASE; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_replace:
    call a64_expr_a_push
    mov r13, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    call a64_mov_x2_x0    # x2 = to
    call a64_pop_x1                # x1 = from
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_REPLACE; call a64_helper_direct
    jmp .Lae_ret

.Lam_vec_push:
    call a64_emit_inline_vec_push
    test eax, eax
    jnz .Lae_ret
    call a64_args_to_x1_x0  # push &vec ; mov x1, x0 (val or &item) ; x0 = &vec
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lam_vec_push_agg
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov esi, eax
    mov edi, 2; call a64_mov_imm64          # x2 = elem_size
    mov edi, HELPER_VEC_PUSH; call a64_helper_direct
    jmp .Lae_ret

.Lam_vec_push_agg:
    # x0 = &vec, x1 = &item; snapshot item on stack during cold grow (safe even for v.push(v[0])!)
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax                           # elem_sz
    lea r14d, [r13d + 15]
    and r14d, -16                           # aligned_sz
    WORD_PAIR 0xF9400409, 0xF940080A  # ldr x9, [x0, #8] (len) ; ldr x10, [x0, #16] (cap)
    mov edi, 0xEB0A013F; call a64_word_b_lo  # cmp x9, x10 ; b.lo .fast
    mov r15, rax
    # Cold grow path: save &vec, allocate snapshot on stack, copy [x1] -> [sp]
    mov edi, 0xA9BF7FE0; call a64_emit32    # stp x0, xzr, [sp, #-16]!
    cmp r14d, 4095
    ja 11f
    mov edi, r14d; shl edi, 10; or edi, 0xD10003FF; call a64_emit32 # sub sp, sp, #aligned_sz
    jmp 12f
11: mov edi, 9; mov esi, r14d; call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
12: mov edi, 0x910003E2; call a64_emit32    # mov x2, sp (dst)
    mov edi, r13d; call a64_emit_agg_copy_bytes
    # Reload &vec into x0 from [sp + aligned_sz]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    xor edi, edi; mov esi, r14d; call a64_add_reg_imm
    WORD_PAIR 0xF9400000, 0xF9400409  # ldr x0, [x0] (&vec) ; ldr x9, [x0, #8] (len)
    mov edi, 0x91000521; call a64_emit32  # add x1, x9, #1
    mov edi, 2; mov esi, r13d; call a64_mov_imm64 # x2 = elem_sz
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    # Reload &vec into x10, copy snapshot [sp] -> data + len * elem_sz
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 10; mov esi, r14d; call a64_add_reg_imm
    WORD_PAIR 0xF940014A, 0x910003E1  # ldr x10, [x10] (&vec) ; mov x1, sp (src = snapshot)
    WORD_PAIR 0xF9400142, 0xF9400549  # ldr x2, [x10, #0] (data) ; ldr x9, [x10, #8] (len)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    mov edi, 0x9B0B0922; call a64_emit32    # madd x2, x9, x11, x2
    mov edi, r13d; call a64_emit_agg_copy_bytes
    WORD_PAIR 0x91000529, 0xF9000549  # add x9, x9, #1 ; str x9, [x10, #8]
    lea esi, [r14d + 16]
    cmp esi, 4095
    ja 13f
    mov edi, esi; shl edi, 10; or edi, 0x910003FF; call a64_emit32 # add sp, sp, #(aligned_sz+16)
    jmp 14f
13: mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B2963FF; call a64_emit32    # add sp, sp, x9
14: call a64_emit_b_ph                      # b .done
    mov rbx, rax
    # Patch b.lo -> .fast
    mov edi, r15d; call a64_patch_b19_here
    # Fast path (len < cap): x0 = &vec, x1 = &item, x9 = len
    WORD_PAIR 0xAA0003EA, 0xF9400142  # mov x10, x0 (&vec) ; ldr x2, [x10, #0] (data)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    mov edi, 0x9B0B0922; call a64_emit32    # madd x2, x9, x11, x2
    mov edi, r13d; call a64_emit_agg_copy_bytes
    WORD_PAIR 0x91000529, 0xF9000549  # add x9, x9, #1 ; str x9, [x10, #8]
    mov edi, ebx; call a64_patch_b26_here
    jmp .Lae_ret

.Lam_vec_pop:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1 # x1 = &out_opt
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lam_vec_pop_agg
    mov edi, 2; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64 # x2 = elem_ty
    mov edi, HELPER_VEC_POP; call a64_helper_direct
    jmp .Lae_ret

.Lam_vec_pop_agg:
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax
    WORD_PAIR 0xAA0103EA, 0xF9400409  # mov x10, x1 (&out_opt) ; ldr x9, [x0, #8] (len)
    call a64_cbz_x9        # cbz x9, .none
    mov r14, rax
    WORD_PAIR 0xD1000529, 0xF9000409  # sub x9, x9, #1 ; str x9, [x0, #8]
    mov edi, 0xF9400001; call a64_emit32  # ldr x1, [x0, #0] (data)
    mov edi, 11; mov esi, r13d; call a64_mov_imm64
    WORD_PAIR 0x9B0B0521, 0xD280002B  # madd x1, x9, x11, x1 (src) ; movz x11, #1
    WORD_PAIR 0xF900014B, 0x91002142  # str x11, [x10, #0] (tag = 1) ; add x2, x10, #8 (dst = &out_opt.val)
    mov edi, r13d; call a64_emit_agg_copy_bytes
    mov edi, 0xAA0A03E0; call a64_word_b    # mov x0, x10 (&out_opt) ; b .done
    mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xF900015F, 0xAA0A03E0  # str xzr, [x10, #0] (tag = 0) ; mov x0, x10 (&out_opt)
    mov edi, r15d; call a64_patch_b26_here
    jmp .Lae_ret

.Lam_vec_len:
    call a64_expr_a
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret

.Lam_vec_cap:
    call a64_expr_a
    mov edi, 0xF9400800; call a64_emit32    # ldr x0, [x0, #16]
    jmp .Lae_ret

.Lam_vec_is_empty:
    call a64_expr_a
    WORD_PAIR 0xF9400400, 0xF100001F  # ldr x0, [x0, #8] ; cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32  # cset x0, eq
    jmp .Lae_ret

.Lam_vec_clear:
    call a64_expr_a
    mov edi, 0xF900041F; call a64_emit32    # str xzr, [x0, #8]
    jmp .Lae_ret

.Lam_sb_append:
    # Fast path: 1-byte string literal (e.g. sb.append(" "), sb.append("\n"), sb.append(";")) -> HELPER_SB_APPEND_BYTE!
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je .Lam_sb_app_str
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_STR; jne .Lam_sb_app_str
    cmp qword ptr [rax + NODE_OFF_B], 1; jne .Lam_sb_app_str
    mov rax, qword ptr [rax + NODE_OFF_A]
    movzx r15d, byte ptr [rax]
    call a64_expr_a
    mov edi, 1; mov esi, r15d; call a64_mov_imm64
    mov edi, HELPER_SB_APPEND_BYTE; call a64_helper_direct
    jmp .Lae_ret
.Lam_sb_app_str:
    mov r14d, HELPER_SB_APPEND; jmp .Lam_sb_2arg
.Lam_sb_app_byte:
    mov r14d, HELPER_SB_APPEND_BYTE; jmp .Lam_sb_2arg
.Lam_sb_app_int:
    mov r14d, HELPER_SB_APPEND_INT
.Lam_sb_2arg:
    # Zero-push path when receiver is a StringBuilder NODE_IDENT (fixed frame addr or byref reg!)
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lam_str_2arg
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lam_str_2arg
    call a64_expr_b
    call a64_mov_x1_x0    # mov x1, x0
    call a64_expr_a # x0 = &sb
    mov edi, r14d; call a64_helper_direct
    jmp .Lae_ret

.Lam_sb_to_str:
    call a64_expr_a
    mov edi, HELPER_SB_TO_STR; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_split:
    call a64_args_to_x1_x0  # mov x1, x0 (delim) ; x0 = s
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2 # x2 = &out_vec
    mov edi, HELPER_STR_SPLIT; call a64_helper_direct
    jmp .Lae_ret

# a64_try_klen_off(rdi=node_idx) -> eax = stack offset (>0) if node is `v.len()` or `(v.len() as i64/u64)` for known-len str var v
a64_try_klen_off:
    cmp rdi, -1; je .Latko_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_CAST
    jne 1f
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_I64; je 2f
    cmp ecx, TY_U64; jne .Latko_no
2:  mov rdi, qword ptr [rax + NODE_OFF_A]
    cmp rdi, -1; je .Latko_no
    mov rax, rdi; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
1:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_LEN
    jne 3f
    cmp dword ptr [rax + NODE_OFF_AUX], TY_STR; jne .Latko_no
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    jmp 4f
3:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_METHOD; jne .Latko_no
    cmp dword ptr [rax + NODE_OFF_SYM], BUILTIN_STR_LEN; jne .Latko_no
    mov rdx, qword ptr [rax + NODE_OFF_A]
    cmp rdx, -1; je .Latko_no
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Latko_no
    cmp byte ptr [rdx + NODE_OFF_TYPE], TY_STR; jne .Latko_no
    mov ecx, dword ptr [rdx + NODE_OFF_SYM]
4:  cmp ecx, A64_MAX_VARS; jae .Latko_no
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    ret
.Latko_no:
    xor eax, eax
    ret

.Lam_str_len:
    mov rax, qword ptr [r12 + NODE_OFF_A]
    cmp rax, -1; je .Lam_str_len_slow
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lam_str_len_slow
    mov ecx, dword ptr [rax + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS; jae .Lam_str_len_slow
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    test eax, eax; jz .Lam_str_len_slow
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A0; or edi, eax        # ldur x0, [x29, #-klen_off]
    call a64_emit32
    jmp .Lae_ret
.Lam_str_len_slow:
    call a64_expr_a
    call a64_emit_str_length
    jmp .Lae_ret

.Lam_str_slice:
    call a64_expr_a_push  # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_r13_push  # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0 (end)
    call a64_pop_x1                # x1 = start
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_SLICE; call a64_helper_direct
    mov rdi, r12; call a64_set_loc
    call a64_cbz_x0      # cbz x0, trap_index (x1=bad_idx, x2=len)
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    jmp .Lae_ret

.Lam_str_starts:
    mov r14d, HELPER_STR_STARTS
    jmp .Lam_str_2arg
.Lam_str_ends:
    mov r14d, HELPER_STR_ENDS
.Lam_str_2arg:
    call a64_args_to_x1_x0
    mov edi, r14d; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_contains:
    call a64_args_to_x1_x0
    mov edi, HELPER_STR_INDEX_OF; call a64_helper_direct
    WORD_PAIR 0xF100001F, 0x9A9FB7E0  # cmp x0, #0 ; cset x0, ge
    jmp .Lae_ret

.Lam_str_indexof:
    call a64_args_to_x1_x0
    mov edi, HELPER_STR_INDEX_OF; call a64_helper_direct
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call a64_lea_var_x3  # x3 = &temp_opt_slot
    WORDS
    .long 0xF9000460         # str x0, [x3, #8]
    .long 0xF100001F         # cmp x0, #0
    .long 0x9A9FB7E1         # cset x1, ge
    .long 0xF9000061         # str x1, [x3, #0]
    .long 0xAA0303E0         # mov x0, x3
    WORDS_END
    jmp .Lae_ret

.Lam_str_ext:
    # (x0=op 0..7, x1=s, x2=arg1, x3=arg2) -> HELPER_STR_EXT (wrapper sets x4=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_STR_TRIM_START        # op = 0..7
    call a64_expr_a
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    test r15d, r15d
    jnz .Lam_se_a1
    WORD_PAIR 0xAA0003E1, 0xD2800002  # mov x1, x0 ; mov x2, #0
    mov edi, 0xD2800003; call a64_emit32  # mov x3, #0
    jmp .Lam_se_call
.Lam_se_a1:
    call a64_push_x0                        # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call a64_emit_expr
    cmp r15d, 1
    jne .Lam_se_a2
    WORD_PAIR 0xAA0003E2, 0xD2800003  # mov x2, x0 (arg1) ; mov x3, #0
    call a64_pop_x1                # x1 = s
    jmp .Lam_se_call
.Lam_se_a2:
    call a64_push_x0                        # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0 (arg2)
    call a64_pop_x2                # x2 = arg1
    call a64_pop_x1                # x1 = s
.Lam_se_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_STR_EXT; mov esi, HBIT2_STR_EXT; call a64_emit_bl_helper2
    cmp ebx, BUILTIN_STR_LAST_INDEX_OF
    jne .Lae_ret
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call a64_lea_var_x3  # x3 = &temp_opt_slot
    WORDS
    .long 0xF9000460         # str x0, [x3, #8]
    .long 0xF100001F         # cmp x0, #0
    .long 0x9A9FB7E1         # cset x1, ge
    .long 0xF9000061         # str x1, [x3, #0]
    .long 0xAA0303E0         # mov x0, x3
    WORDS_END
    jmp .Lae_ret

.Lam_vec_sort:
    # (x0=&vec, x1=kind(0=i64,1=u64,2=f64), x2=0) -> HELPER_VEC_SORT
    call a64_expr_a
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    xor esi, esi
    cmp eax, TY_U64; jne 1f; mov esi, 1; jmp 2f
1:  cmp eax, TY_F64; jne 2f; mov esi, 2
2:  mov edi, 1; call a64_mov_imm64          # x1 = kind
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 (op=sort)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_reverse:
    # (x0=&vec, x1=elem_sz, x2=1) -> HELPER_VEC_SORT
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov esi, eax; mov edi, 1; call a64_mov_imm64 # x1 = elem_sz
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1 (op=reverse)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_fill:
    # (x0=&vec, x1=val, x2=(elem_sz<<8)|2) -> HELPER_VEC_SORT
    call a64_args_to_x1_x0  # x1 = val ; x0 = &vec
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    shl eax, 8; or eax, 2
    mov esi, eax; mov edi, 2; call a64_mov_imm64
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_vec_sum:
    call a64_expr_a
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lam_vec_sum_wrap
    mov rdi, r12; call a64_set_loc
    WORD_PAIR 0xA9400801, 0xD2800000  # ldp x1, x2, [x0] (data, len) ; mov x0, #0 (sum)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    mov edi, 6; jne 1f                      # b.vs for signed overflow
    mov edi, 2                              # b.cs for unsigned overflow
1:  call a64_emit_vec_sum64
    jmp .Lae_ret

.Lam_vec_sum_wrap:
    # The NEON reduction can reorder additions when overflow wraps.
    WORD_PAIR 0xD2800001, 0xD2800062  # mov x1, #0 ; mov x2, #3 (op=sum)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lam_to_string:
    call a64_expr_a
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR;  je .Lae_ret
    cmp r13d, TY_BOOL; je .Lam_ts_bool
    cmp r13d, TY_U64;  je .Lam_ts_u64
    cmp r13d, TY_F32;  je .Lam_ts_f32
    cmp r13d, TY_F64;  je .Lam_ts_f64
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0 (no text in front)
    mov edi, HELPER_I64_TO_STR; call a64_helper_direct
    jmp .Lae_ret
.Lam_ts_u64:
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, HELPER_U64_TO_STR; call a64_helper_direct
    jmp .Lae_ret
.Lam_ts_f32:
    WORD_PAIR 0x1E270000, 0x1E22C000  # fmov s0, w0 ; fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32  # fmov x0, d0
.Lam_ts_f64:
    mov edi, HELPER_F64_TO_STR; call a64_helper_direct
    jmp .Lae_ret
.Lam_ts_bool:
    lea rdi, [rip + .La64_s_true];  mov esi, 4; call a64_add_rodata; mov r14d, eax
    lea rdi, [rip + .La64_s_false]; mov esi, 5; call a64_add_rodata; mov r15d, eax
    mov edi, 1; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 2; mov esi, r15d; call a64_emit_adr_rodata
    WORD_PAIR 0xF100001F, 0x9A821020  # cmp x0, #0 ; csel x0, x1, x2, ne
    jmp .Lae_ret

.Lae_and:
    call a64_expr_a
    call a64_cbz_x0
    mov r13, rax
    call a64_expr_b
    WORD_PAIR 0xF100001F, 0x9A9F07E0  # cset x0, ne
    mov edi, r13d
    call a64_patch_b19_here
    jmp .Lae_ret

.Lae_or:
    call a64_expr_a
    call a64_cbnz_x0
    mov r13, rax
    call a64_expr_b
    WORD_PAIR 0xF100001F, 0x9A9F07E0  # cset x0, ne
    call a64_emit_b_ph
    mov r14, rax
    mov edi, r13d
    call a64_patch_b19_here
    mov edi, 0xD2800020; call a64_emit32    # movz x0, #1
    mov edi, r14d
    call a64_patch_b26_here
    jmp .Lae_ret

.Lae_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lae_idx_str
    # Bare-metal --fast direct constant-offset slice load: `slice[K]` -> 1 instruction `ldr(b) x0, [xPtr, #K*sz]`!
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je .Lae_idx_std
    mov ecx, dword ptr [r12 + NODE_OFF_AUX]
    movzx eax, cl
    cmp eax, TY_SLICE_BASE; jb .Lae_idx_std
    cmp eax, TY_ARRAY_BASE; jae .Lae_idx_std
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lae_idx_fast_reg
    mov r14, qword ptr [rax + NODE_OFF_A]
    cmp r14, 4095; ja .Lae_idx_std
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lae_idx_std
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rdi * 4]
    cmp r15d, 0; jl .Lae_idx_std
    cmp r15d, 31; jge .Lae_idx_std
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_U8; jne 11f
    mov edi, r14d; shl edi, 10; shl r15d, 5; or edi, r15d; or edi, 0x39400000 # ldrb w0, [xRn, #K]
    call a64_emit32; jmp .Lae_ret
11: cmp eax, TY_I64; je 12f
    cmp eax, TY_U64; jne .Lae_idx_std
12: mov edi, r14d; shl edi, 10; shl r15d, 5; or edi, r15d; or edi, 0xF9400000 # ldr x0, [xRn, #K*8]
    call a64_emit32; jmp .Lae_ret
.Lae_idx_fast_reg:
    # Direct 1-instruction `slice[reg_idx]` -> `ldrb w0, [xRn, xRm]` / `ldr x0, [xRn, xRm, lsl #3]`!
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, A64_MAX_VARS; jae .Lae_idx_std
    mov rcx, qword ptr [rip + a64_var_loc]
    mov r15d, dword ptr [rcx + rdi * 4]
    cmp r15d, 0; jl .Lae_idx_std
    cmp r15d, 31; jge .Lae_idx_std
    call a64_ireg_a
    cmp eax, 0; jl .Lae_idx_std
    mov r14d, eax
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_U8; jne 13f
    mov edi, r14d; shl edi, 16; shl r15d, 5; or edi, r15d; or edi, 0x38606800 # ldrb w0, [xRn, xRm]
    call a64_emit32; jmp .Lae_ret
13: cmp eax, TY_I64; je 14f
    cmp eax, TY_U64; jne .Lae_idx_std
14: mov edi, r14d; shl edi, 16; shl r15d, 5; or edi, r15d; or edi, 0xF8607800 # ldr x0, [xRn, xRm, lsl #3]
    call a64_emit32; jmp .Lae_ret
.Lae_idx_std:
    call a64_emit_fast_idx_load
    test eax, eax
    jnz .Lae_ret
    call a64_expr_a  # x0 = index
    mov rdi, r12
    call a64_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call a64_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3 (agg elem ptr)
    jmp .Lae_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call a64_load_x3
    jmp .Lae_ret
.Lae_idx_str:
    # Safe indexing inside `for (i of 0..s.len())` on an immutable string param:
    # 0 <= i < s.len() is guaranteed, so skip the length lookup and trap branch.
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    inc rax
    cmp rax, qword ptr [rip + a64_safe_str_var]
    jne .Lae_idx_str_std
    mov r14, qword ptr [r12 + NODE_OFF_A]
    shl r14, NODE_SHIFT
    add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_IDENT
    jne .Lae_idx_str_std
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    inc rdi
    cmp rdi, qword ptr [rip + a64_safe_idx_var]
    jne .Lae_idx_str_std
    mov edi, dword ptr [r14 + NODE_OFF_SYM]
    mov esi, 4
    call a64_load_var                       # x4 = i (x4 is scratch, never a var)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_load_var_x3  # x3 = s (x3 is scratch, never a var)
    mov edi, 0x38646860; call a64_emit32    # ldrb w0, [x3, x4]
    jmp .Lae_ret
.Lae_idx_str_std:
    call a64_expr_a
    cmp qword ptr [rip + g_no_bounds_checks], 0
    je 1f
    call a64_mov_x1_x0    # mov x1, x0 (idx)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call a64_load_var_x3 # x3 = s
    mov edi, 0x38616860; call a64_emit32    # ldrb w0, [x3, x1]
    jmp .Lae_ret
1:  call a64_push_x0                        # push idx
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; xor esi, esi; call a64_load_var
    call a64_push_x0                        # push s
    call a64_emit_str_length
    call a64_mov_x2_x0    # mov x2, x0 (len)
    mov edi, 3; call a64_pop                # x3 = s
    call a64_pop_x1                # x1 = idx
    mov edi, 0xEB02003F; call a64_emit32    # cmp x1, x2
    mov rdi, r12; call a64_set_loc
    mov edi, 2; mov esi, TRAP_INDEX; call a64_emit_bcond_trap # b.hs trap_index
    mov edi, 0x38616860; call a64_emit32    # ldrb w0, [x3, x1]
    jmp .Lae_ret

.Lae_arr_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR
    je .Lae_len_str
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lae_len_vec
    cmp ecx, TY_ARRAY_BASE
    jb 1f
    xor edi, edi
    mov esi, eax
    shr esi, 16
    call a64_mov_imm64
    jmp .Lae_ret
.Lae_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_emit_vec_ptr
    mov edi, 0xF9400400; call a64_emit32    # ldr x0, [x0, #8]
    jmp .Lae_ret
.Lae_len_str:
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ecx, A64_MAX_VARS; jae 10f
    mov r8, qword ptr [rip + a64_var_klen_off]
    mov eax, dword ptr [r8 + rcx * 4]
    test eax, eax; jz 10f
    neg eax; and eax, 0x1FF; shl eax, 12
    mov edi, 0xF84003A0; or edi, eax        # ldur x0, [x29, #-klen_off] (0 calls!)
    call a64_emit32
    jmp .Lae_ret
10: mov edi, dword ptr [r12 + NODE_OFF_SYM]
    xor esi, esi
    call a64_load_var
    call a64_emit_str_length
    jmp .Lae_ret
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    xor esi, esi
    call a64_load_var
    jmp .Lae_ret

# --- Calls & Builtins ---
.Lae_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_PRINT, .Lac_print
    CASE ebx, BUILTIN_PRINTLN, .Lac_println
    CASE ebx, BUILTIN_PANIC, .Lac_panic
    CASE ebx, BUILTIN_ASSERT, .Lac_assert
    CASE ebx, BUILTIN_INT_PARSE, .Lac_int_parse
    CASE ebx, BUILTIN_MEM_READ, .Lac_mread64
    CASE ebx, BUILTIN_MEM_WRITE, .Lac_mwrite64
    CASE ebx, BUILTIN_MEM_READ8, .Lac_mread8
    CASE ebx, BUILTIN_MEM_READ16, .Lac_mread16
    CASE ebx, BUILTIN_MEM_READ32, .Lac_mread32
    CASE ebx, BUILTIN_MEM_WRITE8, .Lac_mwrite8
    CASE ebx, BUILTIN_MEM_WRITE16, .Lac_mwrite16
    CASE ebx, BUILTIN_MEM_WRITE32, .Lac_mwrite32
    CASE ebx, BUILTIN_STR_EQ, .Lac_str_eq
    CASE ebx, BUILTIN_NET_TCP_LISTEN, .Lac_net_listen
    CASE ebx, BUILTIN_NET_TCP_LISTEN_REUSE, .Lac_net_listen_reuse
    CASE ebx, BUILTIN_NET_WAIT, .Lac_net_wait
    CASE ebx, BUILTIN_NET_TCP_ACCEPT, .Lac_net_accept
    CASE ebx, BUILTIN_NET_TCP_CONNECT, .Lac_net_connect
    CASE ebx, BUILTIN_NET_SEND, .Lac_net_send
    CASE ebx, BUILTIN_NET_RECV, .Lac_net_recv
    CASE ebx, BUILTIN_NET_CLOSE, .Lac_net_close
    CASE ebx, BUILTIN_NET_UDP_BIND, .Lac_net_udp_bind
    CASE ebx, BUILTIN_NET_UDP_SENDTO, .Lac_net_udp_sendto
    CASE ebx, BUILTIN_NET_UDP_RECV, .Lac_net_recv
    CASE ebx, BUILTIN_FS_READ_FILE, .Lac_fs_read_file
    CASE ebx, BUILTIN_FS_WRITE_FILE, .Lac_fs_write_file
    CASE ebx, BUILTIN_FS_EXISTS, .Lac_fs_exists
    CASE ebx, BUILTIN_FS_REMOVE, .Lac_fs_remove
    CASE ebx, BUILTIN_FS_READ_LINE, .Lac_fs_read_line
    CASE ebx, BUILTIN_NET_RECV_BYTES, .Lac_fs_read_bytes
    CASE ebx, BUILTIN_NET_SEND_BYTES, .Lac_fs_write_bytes
    CASE ebx, BUILTIN_NET_COPY_BYTES, .Lac_net_copy_bytes
    CASE ebx, BUILTIN_NET_FIND_HDR, .Lac_net_find_hdr
    CASE ebx, BUILTIN_NET_UDP_RECV_FROM, .Lac_net_udp_recv_from
    CASE ebx, BUILTIN_NET_UDP_SEND_BYTES, .Lac_net_udp_send_bytes
    CASE ebx, BUILTIN_NET_UDP_RECV_BATCH, .Lac_net_udp_recv_batch
    CASE ebx, BUILTIN_NET_UDP_SEND_BATCH, .Lac_net_udp_send_batch
    CASE ebx, BUILTIN_NET_READ_U32BE, .Lac_net_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U32BE, .Lac_net_write_u32be
    CASE ebx, BUILTIN_NET_READ_U64BE, .Lac_net_read_u64be
    CASE ebx, BUILTIN_NET_WRITE_U64BE, .Lac_net_write_u64be
    CASE ebx, BUILTIN_NET_EQ_BYTES, .Lac_net_eq_bytes
    CASE ebx, BUILTIN_FS_READ_BYTES, .Lac_fs_read_bytes
    CASE ebx, BUILTIN_FS_WRITE_BYTES, .Lac_fs_write_bytes
    CASE ebx, BUILTIN_FS_WRITE_EXEC, .Lac_fs_write_exec
    CASE ebx, BUILTIN_VEC_NEW, .Lac_vec_new
    CASE ebx, BUILTIN_VEC_ZEROED, .Lac_vec_zeroed
    CASE ebx, BUILTIN_SB_NEW, .Lac_vec_new
    CASE ebx, BUILTIN_OS_ARGC, .Lac_os_argc
    CASE ebx, BUILTIN_OS_ARG, .Lac_os_arg
    CASE ebx, BUILTIN_OS_ARG_STR, .Lac_os_arg_str
    CASE ebx, BUILTIN_OS_ENV, .Lac_os_env
    CASE ebx, BUILTIN_OS_NOW_MS, .Lac_os_now_ms
    CASE ebx, BUILTIN_OS_EXIT, .Lac_os_exit
    CASE ebx, BUILTIN_UEFI_ARCH, .Lac_uefi_arch
    CASE ebx, BUILTIN_UEFI_VENDOR, .Lac_uefi_vendor
    CASE ebx, BUILTIN_UEFI_SPEC_MAJ, .Lac_uefi_spec_maj
    CASE ebx, BUILTIN_UEFI_SPEC_MIN, .Lac_uefi_spec_min
    CASE ebx, BUILTIN_UEFI_FW_REV, .Lac_uefi_fw_rev
    CASE ebx, BUILTIN_UEFI_MEM_BYTES, .Lac_uefi_mem_bytes
    CASE ebx, BUILTIN_UEFI_SYSTAB, .Lac_uefi_systab
    CASE ebx, BUILTIN_UEFI_IMGH, .Lac_uefi_imgh
    CASE ebx, BUILTIN_UEFI_CLEAR, .Lac_uefi_clear
    CASE ebx, BUILTIN_UEFI_SETCOLOR, .Lac_uefi_setcolor
    CASE ebx, BUILTIN_UEFI_SETCURSOR, .Lac_uefi_setcursor
    CASE ebx, BUILTIN_UEFI_EN_CURSOR, .Lac_uefi_en_cursor
    CASE ebx, BUILTIN_UEFI_READ_KEY, .Lac_uefi_read_key
    CASE ebx, BUILTIN_UEFI_WAIT_KEY, .Lac_uefi_wait_key
    CASE ebx, BUILTIN_UEFI_SLEEP_MS, .Lac_uefi_sleep_ms
    CASE ebx, BUILTIN_UEFI_REBOOT, .Lac_uefi_reboot
    CASE ebx, BUILTIN_UEFI_SHUTDOWN, .Lac_uefi_shutdown
    CASE ebx, BUILTIN_UEFI_FEXISTS, .Lac_uefi_fexists
    CASE ebx, BUILTIN_UEFI_FSIZE, .Lac_uefi_fsize
    CASE ebx, BUILTIN_UEFI_READFILE, .Lac_uefi_readfile
    CASE ebx, BUILTIN_UEFI_CMDLINE, .Lac_uefi_cmdline
    CASE ebx, BUILTIN_UEFI_BOOTIMG, .Lac_uefi_bootimg
    CASE ebx, BUILTIN_UEFI_GOP_W, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_H, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_STRIDE, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_FMT, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_FB, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_SIZE, .Lac_uefi_gop_q
    CASE ebx, BUILTIN_UEFI_GOP_RECT, .Lac_uefi_gop_rect
    CASE ebx, BUILTIN_UEFI_ALLOC_PG, .Lac_uefi_alloc_pg
    CASE ebx, BUILTIN_UEFI_FREE_PG, .Lac_uefi_free_pg
    CASE ebx, BUILTIN_UEFI_EXIT_BS, .Lac_uefi_exit_bs
    CASE ebx, BUILTIN_UEFI_EXIT_BS_MAP, .Lac_uefi_exit_bs_map
    CASE ebx, BUILTIN_UEFI_LOC_PROTO, .Lac_uefi_loc_proto
    CASE ebx, BUILTIN_UEFI_TIME_Y, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_TIME_MO, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_TIME_D, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_TIME_H, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_TIME_MI, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_TIME_S, .Lac_uefi_time_q
    CASE ebx, BUILTIN_UEFI_WRITEFILE, .Lac_uefi_writefile
    CASE ebx, BUILTIN_UEFI_REMOVEFILE, .Lac_uefi_removefile
    CASE ebx, BUILTIN_UEFI_MKDIR, .Lac_uefi_mkdir
    CASE ebx, BUILTIN_UEFI_LISTDIR, .Lac_uefi_listdir
    CASE ebx, BUILTIN_UEFI_READ_BYTES, .Lac_uefi_read_bytes
    CASE ebx, BUILTIN_UEFI_READ_BYTES_AT, .Lac_uefi_read_bytes_at
    CASE ebx, BUILTIN_UEFI_WRITE_BYTES, .Lac_uefi_write_bytes
    CASE ebx, BUILTIN_UEFI_CON_COLS, .Lac_uefi_con_cols
    CASE ebx, BUILTIN_UEFI_CON_ROWS, .Lac_uefi_con_rows
    CASE ebx, BUILTIN_UEFI_GOP_MCNT, .Lac_uefi_gop_mcnt
    CASE ebx, BUILTIN_UEFI_GOP_MODE, .Lac_uefi_gop_mode
    CASE ebx, BUILTIN_UEFI_GOP_MW, .Lac_uefi_gop_mw
    CASE ebx, BUILTIN_UEFI_GOP_MH, .Lac_uefi_gop_mh
    CASE ebx, BUILTIN_UEFI_GOP_SETM, .Lac_uefi_gop_setm
    CASE ebx, BUILTIN_UEFI_GETVAR, .Lac_uefi_getvar
    CASE ebx, BUILTIN_UEFI_SETVAR, .Lac_uefi_setvar
    CASE ebx, BUILTIN_UEFI_DELVAR, .Lac_uefi_delvar
    CASE ebx, BUILTIN_UEFI_SECBOOT, .Lac_uefi_secboot
    CASE ebx, BUILTIN_UEFI_CFGTAB, .Lac_uefi_cfgtab
    CASE ebx, BUILTIN_UEFI_WATCHDOG, .Lac_uefi_watchdog
    CASE ebx, BUILTIN_UEFI_TIME, .Lac_uefi_time_all
    CASE ebx, BUILTIN_FS_MKDIR, .Lac_fs_mkdir
    CASE ebx, BUILTIN_FS_RMDIR, .Lac_fs_rmdir
    CASE ebx, BUILTIN_FS_IS_DIR, .Lac_fs_is_dir
    CASE ebx, BUILTIN_FS_IS_FILE, .Lac_fs_is_file
    CASE ebx, BUILTIN_FS_FILE_SIZE, .Lac_fs_file_size
    CASE ebx, BUILTIN_FS_RENAME, .Lac_fs_rename
    CASE ebx, BUILTIN_FS_LIST_DIR, .Lac_fs_list_dir
    CASE ebx, BUILTIN_MATH_SQRT, .Lac_math
    CASE ebx, BUILTIN_MATH_ABS, .Lac_math
    CASE ebx, BUILTIN_MATH_FLOOR, .Lac_math_rnd
    CASE ebx, BUILTIN_MATH_CEIL, .Lac_math_rnd
    CASE ebx, BUILTIN_MATH_ROUND, .Lac_math_rnd
    CASE ebx, BUILTIN_MATH_TRUNC, .Lac_math_rnd
    CASE ebx, BUILTIN_MATH_MIN, .Lac_math_minmax
    CASE ebx, BUILTIN_MATH_MAX, .Lac_math_minmax
    CASE ebx, BUILTIN_MATH_PI, .Lac_math_pi
    CASE ebx, BUILTIN_MATH_E, .Lac_math_e
    CASE ebx, BUILTIN_MATH_IS_NAN, .Lac_math_isnan
    CASE ebx, BUILTIN_MATH_IS_INF, .Lac_math_isinf
    CASE ebx, BUILTIN_MATH_SIN, .Lac_math_u
    CASE ebx, BUILTIN_MATH_COS, .Lac_math_u
    CASE ebx, BUILTIN_MATH_TAN, .Lac_math_u
    CASE ebx, BUILTIN_MATH_EXP, .Lac_math_u
    CASE ebx, BUILTIN_MATH_LN, .Lac_math_u
    CASE ebx, BUILTIN_MATH_LOG2, .Lac_math_u
    CASE ebx, BUILTIN_MATH_LOG10, .Lac_math_u
    CASE ebx, BUILTIN_MATH_ATAN, .Lac_math_u
    CASE ebx, BUILTIN_MATH_ASIN, .Lac_math_u
    CASE ebx, BUILTIN_MATH_ACOS, .Lac_math_u
    CASE ebx, BUILTIN_MATH_FMOD, .Lac_math_b
    CASE ebx, BUILTIN_MATH_POW, .Lac_math_b
    CASE ebx, BUILTIN_MATH_ATAN2, .Lac_math_b
    CASE ebx, BUILTIN_OS_PID, .Lac_os_pid
    CASE ebx, BUILTIN_OS_FORK, .Lac_os_fork
    CASE ebx, BUILTIN_OS_SLEEP_MS, .Lac_os_sleep_ms
    CASE ebx, BUILTIN_OS_CWD, .Lac_os_cwd
    CASE ebx, BUILTIN_OS_CHDIR, .Lac_os_chdir
    CASE ebx, BUILTIN_OS_EXEC, .Lac_os_exec
    CASE ebx, BUILTIN_OS_EXEC_OUT, .Lac_os_exec_out
    CASE ebx, BUILTIN_OS_STR_MARK, .Lac_os_str_mark
    CASE ebx, BUILTIN_OS_STR_REWIND, .Lac_os_str_rewind
    CASE ebx, BUILTIN_OS_STR_ALLOC, .Lac_os_str_alloc
    CASE ebx, BUILTIN_OS_PTR_TO_STR, .Lac_os_ptr_to_str
    CASE ebx, BUILTIN_ADDR_OF, .Lac_addr_of
    CASE ebx, BUILTIN_FN_PTR, .Lac_fn_ptr
    CASE ebx, BUILTIN_ASM, .Lac_asm
    CASE ebx, BUILTIN_NET_SET_NONBLOCK, .Lac_net_set_nb
    CASE ebx, BUILTIN_NET_PEER_IPV4, .Lac_net_peer_ipv4
    CASE ebx, BUILTIN_NET_EPOLL_CREATE, .Lac_net_ep_create
    CASE ebx, BUILTIN_NET_EPOLL_ADD, .Lac_net_ep_add
    CASE ebx, BUILTIN_NET_EPOLL_MOD, .Lac_net_ep_mod
    CASE ebx, BUILTIN_NET_EPOLL_DEL, .Lac_net_ep_del
    CASE ebx, BUILTIN_NET_EPOLL_WAIT, .Lac_net_ep_wait
    CASE ebx, BUILTIN_SYNC_SPAWN, .Lac_sync_spawn
    CASE ebx, BUILTIN_SYNC_JOIN, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_NEW, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_LOAD, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_ATOMIC_STORE, .Lac_sync_2
    CASE ebx, BUILTIN_SYNC_ATOMIC_ADD, .Lac_sync_2
    CASE ebx, BUILTIN_SYNC_ATOMIC_CAS, .Lac_sync_3
    CASE ebx, BUILTIN_SYNC_ATOMIC_FREE, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_MUTEX_NEW, .Lac_sync_0
    CASE ebx, BUILTIN_SYNC_MUTEX_LOCK, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_MUTEX_UNLOCK, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_MUTEX_FREE, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_CHAN_NEW, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_CHAN_SEND, .Lac_sync_2
    CASE ebx, BUILTIN_SYNC_CHAN_RECV, .Lac_sync_chan_recv
    CASE ebx, BUILTIN_SYNC_CHAN_CLOSE, .Lac_sync_1
    CASE ebx, BUILTIN_SYNC_CHAN_FREE, .Lac_sync_1
    SWITCH_END
    cmp ebx, BUILTIN_JSON_VALIDATE
    jb .Lac_not_jr
    cmp ebx, BUILTIN_JSON_COUNT_MATCHES
    jbe .Lac_json_op
    cmp ebx, BUILTIN_REGEX_TEST
    jb .Lac_not_jr
    cmp ebx, BUILTIN_REGEX_SPLIT
    jbe .Lac_regex_op
    SWITCH_BUILTIN ebx
    CASE ebx, BUILTIN_NET_SHUTDOWN, .Lac_net_shutdown
    CASE ebx, BUILTIN_OS_CPU_COUNT, .Lac_os_cpu_count
    CASE ebx, BUILTIN_OS_PLATFORM, .Lac_os_platform
    CASE ebx, BUILTIN_OS_ARCH, .Lac_os_arch
    CASE ebx, BUILTIN_OS_KILL, .Lac_os_kill
    CASE ebx, BUILTIN_OS_TEMP_DIR, .Lac_os_temp_dir
    CASE ebx, BUILTIN_CRYPTO_SHA256, .Lac_se_1arg
    CASE ebx, BUILTIN_CRYPTO_SHA256_B, .Lac_se_buf_len
    CASE ebx, BUILTIN_CRYPTO_MD5, .Lac_se_1arg
    CASE ebx, BUILTIN_CRYPTO_MD5_B, .Lac_se_buf_len
    CASE ebx, BUILTIN_CRYPTO_HMAC256, .Lac_se_2arg
    CASE ebx, BUILTIN_CRYPTO_RAND_B, .Lac_se_buf_len
    CASE ebx, BUILTIN_ENC_B64_ENC, .Lac_se_1arg
    CASE ebx, BUILTIN_ENC_B64_DEC, .Lac_se_1arg_opt
    CASE ebx, BUILTIN_ENC_HEX_ENC, .Lac_se_1arg
    CASE ebx, BUILTIN_ENC_HEX_DEC, .Lac_se_1arg_opt
    CASE ebx, BUILTIN_TIME_NOW_NS, .Lac_time_now_ns
    CASE ebx, BUILTIN_TIME_UNIX_MS, .Lac_se_0arg
    CASE ebx, BUILTIN_TIME_UNIX_SEC, .Lac_se_0arg
    CASE ebx, BUILTIN_TIME_SLEEP_US, .Lac_se_1arg
    CASE ebx, BUILTIN_RAND_SEED, .Lac_se_1arg
    CASE ebx, BUILTIN_RAND_U64, .Lac_se_0arg
    CASE ebx, BUILTIN_RAND_I64, .Lac_se_0arg
    CASE ebx, BUILTIN_RAND_RANGE, .Lac_se_2arg
    CASE ebx, BUILTIN_RAND_F64, .Lac_se_0arg
    CASE ebx, BUILTIN_RAND_SECURE_U64, .Lac_se_0arg
    CASE ebx, BUILTIN_PATH_JOIN, .Lac_se_2arg
    CASE ebx, BUILTIN_PATH_BASENAME, .Lac_se_1arg
    CASE ebx, BUILTIN_PATH_DIRNAME, .Lac_se_1arg
    CASE ebx, BUILTIN_PATH_EXT, .Lac_se_1arg
    SWITCH_END
    cmp ebx, BUILTIN_BITS_POPCOUNT;   jb .Lac_chk_prod
    cmp ebx, BUILTIN_BITS_IS_POW2;    jbe .Lac_bits_ext
.Lac_chk_prod:
    cmp ebx, BUILTIN_ENC_B64U_DEC;    je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_ENC_BASE32_DEC;  je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_ENC_URL_DEC;     je .Lac_se_1arg_opt
    cmp ebx, BUILTIN_PROD_BASE;       jb .Lac_not_jr
    cmp ebx, BUILTIN_PROD_LAST;       jbe .Lac_prod_ext
.Lac_not_jr:

    # User function call (native AAPCS64 d0..d6 for f64, zero-push direct args)
    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lac_extern_err
    # Non-fused call to `async function`: spawn concurrent OS task -> Future<T> handle!
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Lac_sync_user_call
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jnz .Lac_sync_user_call
    mov rdi, r12
    mov esi, ebx
    call a64_emit_async_call
    jmp .Lae_ret

# a64_emit_async_call(rdi=NODE_CALL ptr, esi=fn_idx) -> x0 = Future<T> handle
# Packs all arguments (int/scalar, f64, slices, unlimited count) into a 16B-aligned
# stack buffer and spawns `fn_idx`'s async thunk via HELPER_SYNC_OP(0, thunk, nwords, sp).
a64_emit_async_call:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                             # [rsp+0]=total_words, [rsp+8]=frame_bytes, [rsp+16]=fn_idx, [rsp+24]=sym, [rsp+32]=var_ty
    mov r12, rdi
    mov ebx, esi
    mov qword ptr [rsp + 16], rbx

    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_NODE]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov r14, qword ptr [rax + NODE_OFF_A]   # param cursor
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg cursor

    # Count total 64-bit argument words (slices take 2)
    xor r15d, r15d
    mov r8, r13
    mov r9, r14
.Laac_cnt:
    cmp r8, -1; je .Laac_cnt_done
    xor ecx, ecx
    cmp r9, -1; je 1f
    mov rax, r9; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r9, dword ptr [rax + NODE_OFF_NEXT]
1:  inc r15d
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb 2f
    cmp edx, TY_ARRAY_BASE; jae 2f
    inc r15d
2:  mov rax, r8; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r8, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laac_cnt
.Laac_cnt_done:
    mov qword ptr [rsp + 0], r15
    test r15d, r15d
    jz .Laac_no_args

    mov rax, r15
    shl rax, 3
    add rax, 15
    and rax, -16
    mov qword ptr [rsp + 8], rax            # frame_bytes
    cmp rax, 4095; ja 3f
    mov edi, eax; shl edi, 10; or edi, 0xD10003FF; call a64_emit32 # sub sp, sp, #frame_bytes
    jmp 4f
3:  mov edi, 9; mov rsi, rax; call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
4:  xor r15d, r15d                          # slot = 0

.Laac_pack:
    cmp r13, -1; je .Laac_spawn_args
    xor ecx, ecx
    cmp r14, -1; je 10f
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
10: movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Laac_scalar
    cmp edx, TY_ARRAY_BASE; jae .Laac_scalar
    # Slice arg: emit ptr into slot, len into slot+1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    mov dword ptr [rsp + 24], edi
    call a64_var_type
    mov qword ptr [rsp + 32], rax
    mov edi, dword ptr [rsp + 24]
    movzx edx, al
    cmp edx, TY_SLICE_BASE; jb .Laac_slice_vec
    cmp edx, TY_ARRAY_BASE; jb .Laac_slice_fwd
    xor esi, esi; call a64_lea_var
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    xor edi, edi; mov esi, dword ptr [rsp + 32]; shr esi, 16; call a64_mov_imm64
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    jmp .Laac_next
.Laac_slice_vec:
    mov esi, 9; call a64_emit_vec_ptr
    mov edi, 0xF9400120; call a64_emit32    # ldr x0, [x9] (ptr)
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    mov edi, dword ptr [rsp + 24]; mov esi, 9; call a64_emit_vec_ptr
    mov edi, 0xF9400520; call a64_emit32    # ldr x0, [x9, #8] (len)
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    jmp .Laac_next
.Laac_slice_fwd:
    xor esi, esi; call a64_load_var
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    mov edi, dword ptr [rsp + 24]; inc edi; xor esi, esi; call a64_load_var
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    jmp .Laac_next
.Laac_scalar:
    cmp ecx, TY_F64; je .Laac_f64
    mov rdi, r13; call a64_emit_expr
    mov edi, r15d; call a64_sp_store_x0; inc r15d
    jmp .Laac_next
.Laac_f64:
    mov rdi, r13; xor esi, esi; xor edx, edx; call a64_emit_fexpr_into
    mov edi, r15d; call a64_sp_store_d0; inc r15d
.Laac_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Laac_pack

.Laac_spawn_args:
    mov edi, 2; mov rsi, qword ptr [rsp + 0]; call a64_mov_imm64 # x2 = total_words
    mov edi, 0x910003E3; call a64_emit32    # mov x3, sp
    mov edi, 1; mov esi, dword ptr [rsp + 16]; call a64_emit_async_thunk_addr # x1 = async_thunk
    call a64_zero_x0                        # x0 = 0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    mov rax, qword ptr [rsp + 8]
    cmp rax, 4095; ja 5f
    mov edi, eax; shl edi, 10; or edi, 0x910003FF; call a64_emit32 # add sp, sp, #frame_bytes
    jmp .Laac_done
5:  mov edi, 9; mov rsi, rax; call a64_mov_imm64
    mov edi, 0x8B2963FF; call a64_emit32    # add sp, sp, x9
    jmp .Laac_done

.Laac_no_args:
    WORD_PAIR 0xD2800002, 0xD2800003        # mov x2, #0 ; mov x3, #0
    mov edi, 1; mov esi, dword ptr [rsp + 16]; call a64_emit_async_thunk_addr # x1 = async_thunk
    call a64_zero_x0                        # x0 = 0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2

.Laac_done:
    add rsp, 40
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

.Lac_sync_user_call:
    push rax
    mov rdi, r12
    mov esi, -1
    xor edx, edx
    call a64_emit_user_call
    pop rax
    cmp dword ptr [rax + FN_OFF_RET_TYPE], TY_F64
    jne .Lae_ret
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0 (expr expects int reg x0)
    jmp .Lae_ret

.Lac_extern_err:
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x94000000
    call a64_emit32
    mov edi, r8d
    mov esi, PATCH_EXTERN
    mov edx, ebx
    call patch_add_plain
    jmp .Lae_ret

.Lac_print:
    xor r14d, r14d
    jmp .Lac_do_print
.Lac_println:
    mov r14d, 1
.Lac_do_print:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    cmp r13, -1
    je .Lac_pr_nl
    mov rdi, r13
    call a64_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je .Lac_pr_str
    cmp eax, TY_BOOL; je .Lac_pr_bool
    cmp eax, TY_U64;  je .Lac_pr_u64
    cmp eax, TY_F64;  je .Lac_pr_f64
    cmp eax, TY_F32;  je .Lac_pr_f32
    mov edi, HELPER_PRINT_I64;  mov esi, HBIT_PRINT_I64;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_f32:
    WORD_PAIR 0x1E270000, 0x1E22C000  # fmov s0, w0 ; fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32  # fmov x0, d0
.Lac_pr_f64:
    mov edi, HELPER_PRINT_F64;  mov esi, HBIT_PRINT_F64;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_str:
    mov edi, HELPER_PRINT_STR;  mov esi, HBIT_PRINT_STR;  call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_bool:
    mov edi, HELPER_PRINT_BOOL; mov esi, HBIT_PRINT_BOOL; call a64_emit_bl_helper; jmp .Lac_pr_nl
.Lac_pr_u64:
    mov edi, HELPER_PRINT_U64;  mov esi, HBIT_PRINT_U64;  call a64_emit_bl_helper
.Lac_pr_nl:
    test r14d, r14d
    jz .Lae_ret
    mov edi, HELPER_PRINT_NL;   mov esi, HBIT_PRINT_NL;   call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_panic:
    call a64_expr_a
    mov edi, HELPER_PANIC
    mov esi, HBIT_PANIC
    call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_assert:
    call a64_expr_a
    call a64_cbnz_x0
    mov r13, rax
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    jmp 2f
1:  lea rdi, [rip + .La64_s_assert]; mov esi, 16; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata
2:  mov edi, HELPER_PANIC; mov esi, HBIT_PANIC; call a64_emit_bl_helper
    mov edi, r13d
    call a64_patch_b19_here
    jmp .Lae_ret

.Lac_int_parse:
    call a64_expr_a_push  # push s
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    mov edi, 1; lea rax, [rip + g_ty_min]; mov rsi, qword ptr [rax + r13 * 8]; call a64_mov_imm64
    mov edi, 2; lea rax, [rip + g_ty_max]; mov rsi, qword ptr [rax + r13 * 8]; call a64_mov_imm64
    mov edi, 3; lea rax, [rip + g_ty_unsigned]; movzx esi, byte ptr [rax + r13]; call a64_mov_imm64
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 4; call a64_lea_var
    xor edi, edi; call a64_pop              # x0 = s
    mov edi, HELPER_STR_PARSE_INT; call a64_helper_direct
    jmp .Lae_ret

# a64_unwrap_ptr64(rdi=node_idx) -> rax=unwrapped node_idx across no-op 64-bit casts (ptr/i64/u64)
a64_unwrap_ptr64:
    mov rax, rdi
1:  cmp rax, -1; je 9f
    mov rcx, rax; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_CAST; jne 9f
    mov edx, dword ptr [rcx + NODE_OFF_TYPE]
    cmp edx, TY_PTR; je 2f
    cmp edx, TY_I64; je 2f
    cmp edx, TY_U64; jne 9f
2:  mov r10, qword ptr [rcx + NODE_OFF_A]
    cmp r10, -1; je 9f
    mov r11, r10; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    mov edx, dword ptr [r11 + NODE_OFF_TYPE]
    cmp edx, TY_PTR; je 3f
    cmp edx, TY_I64; je 3f
    cmp edx, TY_U64; jne 9f
3:  mov rax, r10
    jmp 1b
9:  ret

# a64_parse_mem_addr(rdi=addr_node_idx, esi=width_shift_0..3) ->
#   eax = mode (0=fallback, 1=[xBase, #pimm_scaled], 2=[xBase, xIdx]), r8d=base_reg, r9d=imm12_or_idx_reg
a64_parse_mem_addr:
    push rbx
    push r12
    mov ebx, esi                            # shift (0..3)
    call a64_unwrap_ptr64
    mov r12, rax
    cmp r12, -1; je .Lapma_no
    mov rdi, r12; call a64_try_ireg
    cmp eax, 0; jl .Lapma_chk_add
    mov r8d, eax; xor r9d, r9d; mov eax, 1  # [xBase, #0]
    pop r12; pop rbx; ret
.Lapma_chk_add:
    mov rcx, r12; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lapma_no
    mov edx, dword ptr [rcx + NODE_OFF_EXTRA]
    cmp edx, TOK_PLUS_WRAP; je 1f
    cmp edx, TOK_PLUS; jne .Lapma_no
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_PTR; je 1f
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Lapma_no
1:  mov rdi, qword ptr [rcx + NODE_OFF_A]; push rcx; call a64_unwrap_ptr64; pop rcx; mov r10, rax
    mov rdi, qword ptr [rcx + NODE_OFF_B]; push r10; call a64_unwrap_ptr64; pop r10; mov r11, rax
    # Try LHS as xBase
    mov rdi, r10; push r10; push r11; call a64_try_ireg; pop r11; pop r10
    cmp eax, 0; jl .Lapma_try_swap
    mov r8d, eax
    mov rcx, r11; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_try_idx
    mov rax, qword ptr [rcx + NODE_OFF_A]
    test rax, rax; js .Lapma_no
    mov ecx, ebx
    mov edx, 1; shl edx, cl; dec edx        # align mask = (1<<shift)-1
    test rax, rdx; jnz .Lapma_no
    shr rax, cl
    cmp rax, 4095; ja .Lapma_no
    mov r9d, eax; mov eax, 1                # [xBase, #imm]
    pop r12; pop rbx; ret
.Lapma_try_idx:
    mov rdi, r11; push r8; call a64_try_ireg; pop r8
    cmp eax, 0; jl .Lapma_no
    mov r9d, eax; mov eax, 2                # [xBase, xIdx]
    pop r12; pop rbx; ret
.Lapma_try_swap:
    # Commutative: imm + xBase
    mov rcx, r10; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_no
    mov rdi, r11; push rcx; call a64_try_ireg; pop rcx
    cmp eax, 0; jl .Lapma_no
    mov r8d, eax
    mov rax, qword ptr [rcx + NODE_OFF_A]
    test rax, rax; js .Lapma_no
    mov ecx, ebx
    mov edx, 1; shl edx, cl; dec edx
    test rax, rdx; jnz .Lapma_no
    shr rax, cl
    cmp rax, 4095; ja .Lapma_no
    mov r9d, eax; mov eax, 1
    pop r12; pop rbx; ret
.Lapma_no:
    xor eax, eax
    pop r12; pop rbx; ret

.Lac_mread64:
    mov r14d, 3; jmp .Lac_mread_do
.Lac_mread8:
    xor r14d, r14d; jmp .Lac_mread_do
.Lac_mread16:
    mov r14d, 1; jmp .Lac_mread_do
.Lac_mread32:
    mov r14d, 2
.Lac_mread_do:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov esi, r14d
    call a64_parse_mem_addr
    mov edi, r14d; shl edi, 30
    cmp eax, 1; je .Lac_mr_uimm
    cmp eax, 2; je .Lac_mr_reg
    push rdi
    call a64_expr_a
    pop rdi
    or edi, 0x39400000                      # ldr{b,h,w,x} x0, [x0]
    call a64_emit32
    jmp .Lae_ret
.Lac_mr_uimm:
    shl r9d, 10; shl r8d, 5
    or edi, 0x39400000; or edi, r9d; or edi, r8d
    call a64_emit32
    jmp .Lae_ret
.Lac_mr_reg:
    shl r9d, 16; shl r8d, 5
    or edi, 0x38606800; or edi, r9d; or edi, r8d
    call a64_emit32
    jmp .Lae_ret

.Lac_mwrite64:
    mov r14d, 3; jmp .Lac_mwrite_do
.Lac_mwrite8:
    xor r14d, r14d; jmp .Lac_mwrite_do
.Lac_mwrite16:
    mov r14d, 1; jmp .Lac_mwrite_do
.Lac_mwrite32:
    mov r14d, 2
.Lac_mwrite_do:
    mov r13, qword ptr [r12 + NODE_OFF_A]   # addr arg
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r15, dword ptr [rax + NODE_OFF_NEXT] # val arg
    mov rdi, r13; mov esi, r14d
    call a64_parse_mem_addr
    test eax, eax
    jz .Lac_mw_complex_addr
    # Address lives purely in (eax=mode, r8d=base, r9d=imm12/idx): zero stack push/pop!
    push rax; push r8; push r9
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 1f
    cmp qword ptr [rcx + NODE_OFF_A], 0; jne 1f
    mov ebx, 31                             # xzr/wzr!
    jmp 2f
1:  mov rdi, r15; call a64_try_ireg
    cmp eax, 0; jl 11f
    mov ebx, eax
    jmp 2f
11: mov rdi, r15; call a64_emit_expr
    xor ebx, ebx                            # x0
2:  pop r9; pop r8; pop rax
    mov edi, r14d; shl edi, 30
    or edi, ebx
    shl r8d, 5; or edi, r8d
    cmp eax, 2; je 3f
    shl r9d, 10; or edi, r9d; or edi, 0x39000000 # str{b,h,w,x} Rt, [xBase, #imm]
    call a64_emit32
    jmp .Lae_ret
3:  shl r9d, 16; or edi, r9d; or edi, 0x38206800 # str{b,h,w,x} Rt, [xBase, xIdx]
    call a64_emit32
    jmp .Lae_ret

.Lac_mw_complex_addr:
    # Complex addr: still avoid push/pop if val is 0, xReg, or NODE_INT!
    mov rcx, r15; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne 4f
    mov r8, qword ptr [rcx + NODE_OFF_A]
    push r8
    mov rdi, r13; call a64_emit_expr        # x0 = addr
    pop rsi
    test rsi, rsi; jnz 41f
    mov edi, r14d; shl edi, 30; or edi, 0x3900001F # str{b,h,w,x} xzr, [x0]
    call a64_emit32; jmp .Lae_ret
41: mov edi, 1; call a64_mov_imm64          # x1 = imm
    mov edi, r14d; shl edi, 30; or edi, 0x39000001 # str{b,h,w,x} x1, [x0]
    call a64_emit32; jmp .Lae_ret
4:  mov rdi, r15; call a64_try_ireg
    cmp eax, 0; jl 5f
    push rax
    mov rdi, r13; call a64_emit_expr        # x0 = addr
    pop rbx
    mov edi, r14d; shl edi, 30; or edi, 0x39000000; or edi, ebx # str{b,h,w,x} xVal, [x0]
    call a64_emit32; jmp .Lae_ret
5:  call a64_expr_r13_push
    mov rdi, r15; call a64_emit_expr
    call a64_pop_x1                # x1 = addr
    mov edi, r14d; shl edi, 30; or edi, 0x39000020 # str{b,h,w,x} x0, [x1]
    call a64_emit32
    jmp .Lae_ret

.Lac_str_eq:
    mov r14d, HELPER_STR_EQ; mov r15d, HBIT_STR_EQ
.Lac_net_2arg:
    call a64_sym_r13_push  # push arg0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_binary_args  # mov x1, x0 ; pop x0 (arg0)
    mov edi, r14d; mov esi, r15d
    cmp edi, HELPER_NET_WAIT; je 1f
    call a64_emit_bl_helper
    jmp .Lae_ret
1:  call a64_emit_bl_helper2
    jmp .Lae_ret

