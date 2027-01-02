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
    cmp eax, TY_U64; jne .Lae_bin_std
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
    mov edi, r15d; shl edi, 10; or edi, eax; or edi, 0x91000000
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    mov rcx, r12
    call a64_emit_addsub_fast
    jmp .Lae_ret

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
    cmp ebx, TOK_STAR; jne .Lae_bf_cmul_try
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne .Lae_bf_cmul_try
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 10f
    cmp eax, TY_U64; jne .Lae_bf_cmul_try
10: cmp r15, 2; je .Lae_bf_cmul_2
    cmp r15, 3; jne .Lae_bf_cmul_try
    cmp eax, TY_I64; jne .Lae_bf_cmul_try
    # Checked i64 x * 3 (#639: set trap location AFTER evaluating LHS)
    call a64_ireg_a
    cmp eax, 0; jge 11f
    call a64_expr_a
    xor eax, eax
11: mov r14d, eax                           # callee-saved xR across a64_set_loc and traps
    mov rdi, r12; call a64_set_loc
    mov edi, r14d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xAB000002         # adds x2, xR, xR
    call a64_emit32
    mov edi, 6; call a64_trap_ne
    mov edi, r14d; shl edi, 16
    or edi, 0xAB000040                      # adds x0, x2, xR
    call a64_emit32
    mov edi, 6; call a64_trap_ne
    jmp .Lae_ret
.Lae_bf_cmul_2:
    # Checked i64/u64 x * 2 (#639: set trap location AFTER evaluating LHS)
    call a64_ireg_a
    cmp eax, 0; jge 12f
    call a64_expr_a
    xor eax, eax
12: mov r14d, eax
    mov rdi, r12; call a64_set_loc
    mov edi, r14d; shl edi, 16
    mov eax, r14d; shl eax, 5
    or edi, eax; or edi, 0xAB000000         # adds x0, xR, xR
    call a64_emit32
    mov edi, 6                              # b.vs for i64
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64; jne 13f
    mov edi, 2                              # b.cs for u64
13: call a64_trap_ne
    jmp .Lae_ret
.Lae_bf_cmul_try:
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
3:  cmp ebx, TOK_STAR_WRAP;  jne 31f; or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret
31: cmp ebx, TOK_STAR;       jne 32f
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Lae_bin_std
    or edi, 0x9B007C00; call a64_emit32; jmp .Lae_ret
32: cmp ebx, TOK_PLUS;       je 33f
    cmp ebx, TOK_MINUS;      je 33f
    cmp ebx, TOK_PLUS_WRAP;  je 33f
    cmp ebx, TOK_MINUS_WRAP; jne .Lae_bin_std
33: or edi, 0x8B000000
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    mov rcx, r12
    call a64_emit_addsub_fast
    jmp .Lae_ret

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
    cmp eax, TY_U64; jne 19f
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
14: cmp ebx, TOK_PLUS;       je 15f
    cmp ebx, TOK_MINUS;      je 15f
    cmp ebx, TOK_PLUS_WRAP;  je 15f
    cmp ebx, TOK_MINUS_WRAP; jne 19f
15: or edi, 0x8B000000
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    mov rcx, r12
    call a64_emit_addsub_fast
    jmp .Lae_ret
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
    cmp eax, TY_U64; jne .Lae_bin_push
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
35: or edi, 0x8B000000
    mov esi, ebx
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    mov rcx, r12
    call a64_emit_addsub_fast
    jmp .Lae_ret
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
    cmp ebx, TOK_PLUS; jne .Lae_str_two
    # 3-part / suffix single-alloc fusion: i.toString() + "suffix" or prefix + i.toString() + "suffix"
    cmp dword ptr [r14 + NODE_OFF_KIND], NODE_STR; jne .Lae_str_pfx2
    mov rdi, qword ptr [r14 + NODE_OFF_A]   # a zero byte in suffix would end it early
    mov rcx, qword ptr [r14 + NODE_OFF_B]
1:  dec rcx; js 1f
    cmp byte ptr [rdi + rcx], 0; jne 1b
    jmp .Lae_str_two
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT; add r13, qword ptr [rip + g_nodes]
    # Case A: i.toString() + "suffix"
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_METHOD; jne .Lae_str3_chk_b
    cmp dword ptr [r13 + NODE_OFF_SYM], BUILTIN_TO_STRING; jne .Lae_str_two
    mov eax, dword ptr [r13 + NODE_OFF_AUX]
    cmp eax, TY_STR;  je .Lae_str_two
    cmp eax, TY_BOOL; je .Lae_str_two
    cmp eax, TY_F32;  je .Lae_str_two
    cmp eax, TY_F64;  je .Lae_str_two
    mov r15, r13
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_emit_expr # x0 = val
    WORD_PAIR 0xD2800001, 0xD2E80002        # mov x1, #0 ; movz x2, #0x4000, lsl #48 (plen=0 | 1<<62)
    jmp .Lae_str3_sfx
.Lae_str3_chk_b:
    # Case B: (prefix + i.toString()) + "suffix"
    cmp dword ptr [r13 + NODE_OFF_KIND], NODE_BINARY; jne .Lae_str_two
    cmp dword ptr [r13 + NODE_OFF_EXTRA], TOK_PLUS; jne .Lae_str_two
    cmp dword ptr [r13 + NODE_OFF_AUX], TY_STR; jne .Lae_str_two
    mov r15, qword ptr [r13 + NODE_OFF_B]
    shl r15, NODE_SHIFT; add r15, qword ptr [rip + g_nodes]
    cmp dword ptr [r15 + NODE_OFF_KIND], NODE_METHOD; jne .Lae_str_two
    cmp dword ptr [r15 + NODE_OFF_SYM], BUILTIN_TO_STRING; jne .Lae_str_two
    mov eax, dword ptr [r15 + NODE_OFF_AUX]
    cmp eax, TY_STR;  je .Lae_str_two
    cmp eax, TY_BOOL; je .Lae_str_two
    cmp eax, TY_F32;  je .Lae_str_two
    cmp eax, TY_F64;  je .Lae_str_two
    mov rbx, qword ptr [r13 + NODE_OFF_A]
    shl rbx, NODE_SHIFT; add rbx, qword ptr [rip + g_nodes]
    cmp dword ptr [rbx + NODE_OFF_KIND], NODE_STR; jne .Lae_str3_dyn
    mov rdi, qword ptr [rbx + NODE_OFF_A]   # a zero byte in prefix would end it early
    mov rcx, qword ptr [rbx + NODE_OFF_B]
2:  dec rcx; js 2f
    cmp byte ptr [rdi + rcx], 0; jne 2b
    jmp .Lae_str3_dyn
2:  mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_emit_expr # x0 = val
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov rsi, qword ptr [rbx + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 1; mov esi, eax; call a64_emit_adr_rodata        # x1 = prefix
    mov rsi, qword ptr [rbx + NODE_OFF_B]
    mov rax, 1; shl rax, 62; or rsi, rax
    mov edi, 2; call a64_mov_imm64                            # x2 = plen | (1 << 62)
    jmp .Lae_str3_sfx
.Lae_str3_dyn:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_try_ireg
    cmp eax, 0; jl .Lae_str3_push
    mov ebx, eax
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_emit_expr # x0 = val
    mov edi, 1; mov esi, ebx; call a64_mov_rr                 # x1 = prefix (xReg)
    mov edi, 0x92800022; call a64_emit32                      # mov x2, #-2
    jmp .Lae_str3_sfx
.Lae_str3_push:
    # Strict left-to-right evaluation: evaluate prefix before val
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr # x0 = prefix
    call a64_push_x0
    mov rdi, qword ptr [r15 + NODE_OFF_A]; call a64_emit_expr # x0 = val
    call a64_pop_x1                                           # x1 = prefix
    mov edi, 0x92800022; call a64_emit32                      # mov x2, #-2
.Lae_str3_sfx:
    mov rdi, qword ptr [r14 + NODE_OFF_A]
    mov rsi, qword ptr [r14 + NODE_OFF_B]
    call a64_add_rodata
    mov edi, 3; mov esi, eax; call a64_emit_adr_rodata        # x3 = suffix
    mov rsi, qword ptr [r14 + NODE_OFF_B]
    mov edi, 4; call a64_mov_imm64                            # x4 = slen
    mov r14, r15
    jmp .Lae_str_int_call
.Lae_str_pfx2:
    # text + integer.toString(): the helper for the integer also copies the text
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
    jmp .Lae_str_int_call
2:  call a64_ireg_a
    cmp eax, 0; jl 3f
    mov r13d, eax
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    mov edi, 1; mov esi, r13d; call a64_mov_rr
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1 (length not known)
    jmp .Lae_str_int_call
3:  call a64_expr_a_push
    mov rdi, qword ptr [r14 + NODE_OFF_A]; call a64_emit_expr
    call a64_pop_x1                # x1 = text
    mov edi, 0x92800002; call a64_emit32    # mov x2, #-1
.Lae_str_int_call:
    mov edi, HELPER_I64_TO_STR
    cmp dword ptr [r14 + NODE_OFF_AUX], TY_U64; jne 5f
    mov edi, HELPER_U64_TO_STR
5:  call a64_helper_direct
    jmp .Lae_ret
.Lae_str_two:
    call a64_eval_ab_x0_x1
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
    CASE ebx, BUILTIN_VEC_RESERVE, .Lam_vec_reserve
    CASE ebx, BUILTIN_VEC_RESIZE, .Lam_vec_resize
    CASE ebx, BUILTIN_VEC_EXTEND, .Lam_vec_extend
    CASE ebx, BUILTIN_FLOAT_TO_BITS, .Lam_float_to_bits
    CASE ebx, BUILTIN_STR_CHAR_AT, .Lam_str_char_at
    CASE ebx, BUILTIN_STR_CHAR_CODE_AT, .Lam_str_char_code_at
    SWITCH_END
    cmp ebx, BUILTIN_STR_TRIM_START
    jb .Lae_ice_builtin
    cmp ebx, BUILTIN_STR_CHAR_CODE_AT
    jbe .Lam_str_ext
    jmp .Lae_ice_builtin

.Lam_str_char_code_at:
    call a64_expr_a_push
    call a64_expr_b
    call a64_push_x0
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16] (s)
    call a64_emit_str_length                # x0 = cached len
    call a64_pop_x1                         # x1 = idx
    mov edi, 3; call a64_pop                # x3 = s
    mov edi, 0xEB00003F; call a64_word_b_hs # cmp x1, x0 ; b.hs .Lneg1
    mov r13, rax
    mov edi, 0x38616860; call a64_word_b    # ldrb w0, [x3, x1] ; b .Ldone
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    mov edi, r14d; call a64_patch_b26_here
    jmp .Lae_ret

.Lam_str_char_at:
    call a64_expr_a_push
    call a64_expr_b
    call a64_push_x0
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16] (s)
    call a64_emit_str_length                # x0 = cached len
    call a64_pop_x1                         # x1 = idx
    mov edi, 3; call a64_pop                # x3 = s
    mov edi, 0xEB00003F; call a64_word_b_hs # cmp x1, x0 ; b.hs .Lempty
    mov r13, rax
    mov edi, 0x38616861; call a64_word_b    # ldrb w1, [x3, x1] ; b .Ltbl
    mov r14, rax
    mov edi, r13d; call a64_patch_b19_here
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0 (entry 0 is {0, 0} == "")
    mov edi, r14d; call a64_patch_b26_here
    lea rdi, [rip + .La64_char_tab]; mov esi, 512; call a64_add_rodata
    xor edi, edi; mov esi, eax; call a64_emit_adr_rodata # x0 = &char_tab[0]
    mov edi, 0x8B010400; call a64_emit32    # add x0, x0, x1, lsl #1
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
    call a64_eval_ab_x0_x1  # x0 = &set, x1 = key
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_SET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_get:
    call a64_eval_ab_x0_x1  # x0 = &map, x1 = key
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2 # x2 = &out_opt
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_has:
    call a64_eval_ab_x0_x1
    mov edi, 0xD2800002; call a64_emit32    # x2 = 0 -> returns bool
    mov edi, 3; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_mov_imm64
    mov edi, HELPER_MAP_GET; call a64_helper_direct
    jmp .Lae_ret

.Lam_map_rem:
    call a64_eval_ab_x0_x1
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
    call a64_eval_ab_x0_x1  # x0 = &vec, x1 = val or &item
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

.Lam_vec_reserve:
    call a64_eval_ab_x0_x1                  # x0 = &vec, x1 = min_cap
    mov edi, 0xF100003F; call a64_word_b_le # cmp x1, #0 ; b.le .done
    mov r13, rax
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov esi, eax
    mov edi, 2; call a64_mov_imm64          # x2 = elem_size
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    mov edi, r13d; call a64_patch_b19_here
    jmp .Lae_ret

.Lam_vec_resize:
    call a64_expr_a_push                    # push &vec
    mov r13, qword ptr [r12 + NODE_OFF_B]
    call a64_expr_r13_push                  # push newLen
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr                      # x0 = fillVal (or &fillVal for agg)
    mov edi, 0xAA0003E3; call a64_emit32    # mov x3, x0
    call a64_pop_x1                         # x1 = newLen
    xor edi, edi; call a64_pop              # x0 = &vec
    # Trap on newLen < 0 (#66); compare against oldLen
    mov rdi, r12; call a64_set_loc
    mov edi, 0xF100003F; call a64_word_b_lt # cmp x1, #0 ; b.lt trap_index
    mov edi, eax; mov esi, TRAP_INDEX; call a64_record_trap
    WORDS
    .long 0xF9400409         # ldr x9, [x0, #8] (oldLen)
    .long 0xEB09003F         # cmp x1, x9
    WORDS_END
    call a64_b_hi; mov r13, rax             # b.hi .grow
    mov edi, 0xF9000401; call a64_word_b    # str x1, [x0, #8] ; b .done
    push rax                                # [done_b]
    mov edi, r13d; call a64_patch_b19_here
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r14d, eax                           # elem_size
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lam_vr_agg
    # Scalar resize grow: save &vec, newLen, fillVal, oldLen across HELPER_VEC_GROW
    WORD_PAIR 0xA9BF07E0, 0xA9BF27E3        # stp x0, x1, [sp, #-16]! ; stp x3, x9, [sp, #-16]!
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    WORDS
    .long 0xA8C127E3         # ldp x3, x9, [sp], #16 (fillVal, oldLen)
    .long 0xA8C107E0         # ldp x0, x1, [sp], #16 (&vec, newLen)
    .long 0xF9000401         # str x1, [x0, #8]
    .long 0xF940000A         # ldr x10, [x0, #0] (data)
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF8297943                     # str x3, [x10, x9, lsl #3]
    cmp r14d, 8; je 1f
    mov edi, 0xB8297943                     # str w3, [x10, x9, lsl #2]
    cmp r14d, 4; je 1f
    mov edi, 0x78297943                     # strh w3, [x10, x9, lsl #1]
    cmp r14d, 2; je 1f
    mov edi, 0x38296943                     # strb w3, [x10, x9]
1:  call a64_emit32
    WORD_PAIR 0x91000529, 0xEB01013F        # add x9, x9, #1 ; cmp x9, x1
    call a64_b_lo; call a64_patch_b19_r13
    pop rdi; call a64_patch_b26_here
    jmp .Lae_ret
.Lam_vr_agg:
    # Aggregate resize grow: snapshot fillVal on stack before HELPER_VEC_GROW (safe for v.resize(n, v[0])!)
    lea r15d, [r14d + 15]
    and r15d, -16                           # aligned_sz
    WORD_PAIR 0xA9BF07E0, 0xA9BF7FE9        # stp x0, x1, [sp, #-16]! ; stp x9, xzr, [sp, #-16]!
    cmp r15d, 4095; ja 11f
    mov edi, r15d; shl edi, 10; or edi, 0xD10003FF; call a64_emit32 # sub sp, sp, #aligned_sz
    jmp 12f
11: mov edi, 9; mov esi, r15d; call a64_mov_imm64
    mov edi, 0xCB2963FF; call a64_emit32    # sub sp, sp, x9
12: WORD_PAIR 0xAA0303E1, 0x910003E2        # mov x1, x3 (src) ; mov x2, sp (dst)
    mov edi, r14d; call a64_emit_agg_copy_bytes
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    xor edi, edi; lea esi, [r15d + 16]; call a64_add_reg_imm
    mov edi, 0xA9400400; call a64_emit32    # ldp x0, x1, [x0] (&vec, newLen)
    mov edi, 2; mov esi, r14d; call a64_mov_imm64
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    mov edi, 0x910003E9; call a64_emit32    # mov x9, sp
    mov edi, 9; mov esi, r15d; call a64_add_reg_imm
    WORDS
    .long 0xF940012C         # ldr x12, [x9, #0] (oldLen)
    .long 0xA9412D2A         # ldp x10, x11, [x9, #16] (&vec, newLen)
    .long 0xF900054B         # str x11, [x10, #8]
    .long 0xF940014E         # ldr x14, [x10, #0] (data)
    WORDS_END
    mov edi, 13; mov esi, r14d; call a64_mov_imm64 # x13 = elem_size
    mov r13, qword ptr [rip + g_code_len]
    WORD_PAIR 0x910003E1, 0x9B0D3982        # mov x1, sp ; madd x2, x12, x13, x14
    mov edi, r14d; call a64_emit_agg_copy_bytes
    WORD_PAIR 0x9100058C, 0xEB0B019F        # add x12, x12, #1 ; cmp x12, x11
    call a64_b_lo; call a64_patch_b19_r13
    lea esi, [r15d + 32]
    cmp esi, 4095; ja 13f
    mov edi, esi; shl edi, 10; or edi, 0x910003FF; call a64_emit32 # add sp, sp, #(aligned_sz+32)
    jmp 14f
13: mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B2963FF; call a64_emit32    # add sp, sp, x9
14: pop rdi; call a64_patch_b26_here
    jmp .Lae_ret

.Lam_vec_extend:
    call a64_expr_a_push                    # push &vec
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    xor esi, esi; mov edx, 1
    call a64_load_slice_pair                # x0 = src_ptr, x1 = src_len (supports array, slice, Vec, x[a..b]!)
    WORD_PAIR 0xAA0003E3, 0xAA0103E4        # mov x3, x0 (src_ptr) ; mov x4, x1 (src_len)
    xor edi, edi; call a64_pop              # x0 = &vec
    mov edi, 4; call a64_emit_cbz_ph; mov r13, rax # cbz x4, .done
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r14d, eax                           # elem_size
    mov edi, 12; mov esi, r14d; call a64_mov_imm64 # x12 = elem_size
    WORDS
    .long 0xF940000A         # ldr x10, [x0, #0] (old_data)
    .long 0xF940040B         # ldr x11, [x0, #8] (old_len)
    .long 0x8B040161         # add x1, x11, x4 (new_len = old_len + src_len)
    .long 0x9B0C7D6D         # mul x13, x11, x12 (old_bytes)
    .long 0xCB0A006E         # sub x14, x3, x10 (src_ptr - old_data)
    .long 0xEB0D01DF         # cmp x14, x13 (aliased if unsigned < old_bytes)
    .long 0x9280000F         # mov x15, #-1
    .long 0x9A8F31CE         # csel x14, x14, x15, lo (alias_off or -1)
    .long 0xA9BF07E0         # stp x0, x1, [sp, #-16]!
    .long 0xA9BF13E3         # stp x3, x4, [sp, #-16]!
    .long 0xA9BF3BED         # stp x13, x14, [sp, #-16]!
    WORDS_END
    mov edi, 2; mov esi, r14d; call a64_mov_imm64 # x2 = elem_size
    mov edi, HELPER_VEC_GROW; call a64_helper_direct
    mov edi, 12; mov esi, r14d; call a64_mov_imm64 # x12 = elem_size
    WORDS
    .long 0xA8C13BED         # ldp x13, x14, [sp], #16 (old_bytes, alias_off)
    .long 0xA8C113E3         # ldp x3, x4, [sp], #16 (src_ptr, src_len)
    .long 0xA8C12BE9         # ldp x9, x10, [sp], #16 (&vec, new_len)
    .long 0xF900052A         # str x10, [x9, #8] (vec.len = new_len)
    .long 0xF9400120         # ldr x0, [x9, #0] (new_data)
    .long 0xB10005DF         # cmn x14, #1
    .long 0x8B0E000F         # add x15, x0, x14
    .long 0x9A8F0061         # csel x1, x3, x15, eq (fix src_ptr if aliased)
    .long 0x8B0D0000         # add x0, x0, x13 (dst = new_data + old_bytes)
    .long 0x9B0C7C82         # mul x2, x4, x12 (copy_bytes = src_len * elem_size)
    WORDS_END
    call a64_emit_memcpy_x0_x1_x2
    mov edi, r13d; call a64_patch_b19_here
    jmp .Lae_ret

.Lam_float_to_bits:
    call a64_expr_a                         # f64/f32 raw bits already in x0
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I32
    jne .Lae_ret                            # f64: 0-insn no-op!
    mov edi, 0x93407C00; call a64_emit32    # sxtw x0, w0 (f32 -> i32)
    jmp .Lae_ret

.Lac_float_from_bits:
    call a64_expr_a                         # f64/f32 raw bits already in x0
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32
    jne .Lae_ret                            # f64: 0-insn no-op!
    mov edi, 0x2A0003E0; call a64_emit32    # mov w0, w0 (zero-extend f32 bits)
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
    call a64_eval_ab_x0_x1  # x0 = s, x1 = delim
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
    call a64_eval_ab_x0_x1
    mov edi, r14d; call a64_helper_direct
    jmp .Lae_ret

.Lam_str_contains:
    call a64_eval_ab_x0_x1
    mov edi, HELPER_STR_INDEX_OF; call a64_helper_direct
    WORD_PAIR 0xF100001F, 0x9A9FB7E0  # cmp x0, #0 ; cset x0, ge
    jmp .Lae_ret

.Lam_str_indexof:
    call a64_eval_ab_x0_x1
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
    call a64_eval_ab_x0_x1  # x0 = &vec, x1 = val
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
    cmp ebx, BUILTIN_PRINT
    jb .Lac_user_call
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
    CASE ebx, BUILTIN_NET_COPY_RANGE, .Lac_net_copy_range
    CASE ebx, BUILTIN_NET_FIND_HDR, .Lac_net_find_hdr
    CASE ebx, BUILTIN_NET_UDP_RECV_FROM, .Lac_net_udp_recv_from
    CASE ebx, BUILTIN_NET_UDP_SEND_BYTES, .Lac_net_udp_send_bytes
    CASE ebx, BUILTIN_NET_UDP_RECV_BATCH, .Lac_net_udp_recv_batch
    CASE ebx, BUILTIN_NET_UDP_SEND_BATCH, .Lac_net_udp_send_batch
    CASE ebx, BUILTIN_NET_READ_U16LE, .Lac_net_read_u16le
    CASE ebx, BUILTIN_NET_WRITE_U16LE, .Lac_net_write_u16le
    CASE ebx, BUILTIN_NET_READ_U16BE, .Lac_net_read_u16be
    CASE ebx, BUILTIN_NET_WRITE_U16BE, .Lac_net_write_u16be
    CASE ebx, BUILTIN_NET_READ_U32LE, .Lac_net_read_u32le
    CASE ebx, BUILTIN_NET_WRITE_U32LE, .Lac_net_write_u32le
    CASE ebx, BUILTIN_NET_READ_U32BE, .Lac_net_read_u32be
    CASE ebx, BUILTIN_NET_WRITE_U32BE, .Lac_net_write_u32be
    CASE ebx, BUILTIN_NET_READ_U64LE, .Lac_net_read_u64le
    CASE ebx, BUILTIN_NET_WRITE_U64LE, .Lac_net_write_u64le
    CASE ebx, BUILTIN_NET_READ_U64BE, .Lac_net_read_u64be
    CASE ebx, BUILTIN_NET_WRITE_U64BE, .Lac_net_write_u64be
    CASE ebx, BUILTIN_FLOAT_FROM_BITS, .Lac_float_from_bits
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
    CASE ebx, BUILTIN_NET_LOCAL_PORT, .Lac_net_local_port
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
    jb .Lae_ice_builtin
    cmp ebx, BUILTIN_JSON_COUNT_MATCHES
    jbe .Lac_json_op
    cmp ebx, BUILTIN_REGEX_TEST
    jb .Lae_ice_builtin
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
    cmp ebx, BUILTIN_PROD_BASE;       jb .Lae_ice_builtin
    cmp ebx, BUILTIN_PROD_LAST;       jbe .Lac_prod_ext
.Lae_ice_builtin:
    mov edi, STDERR_FD
    lea rsi, [rip + .Lae_ice_bmsg]
    call write_cstr
    mov edi, STDERR_FD
    mov esi, ebx
    call write_u64
    mov edi, STDERR_FD
    lea rsi, [rip + .Lae_ice_bnl]
    call write_cstr
    mov edi, 1
    call sys_exit
SEC_RODATA
.Lae_ice_bmsg: .asciz "internal compiler error: unhandled ARM64 builtin id "
.Lae_ice_bnl:  .asciz "\n"
SEC_TEXT
.Lac_user_call:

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
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA] # argc
    cmp r14d, 0; je .Lac_as_0
    cmp r14d, 1; je .Lac_as_1
    # Multi-arg (2..6 args): pack into 48B stack buffer, pass x3 = sp
    mov edi, 0xD100C3FF; call a64_emit32    # sub sp, sp, #48
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
.Lac_as_mloop:
    cmp r13, -1; je .Lac_as_mgo
    cmp r15d, 6; jae .Lac_as_mgo
    mov rdi, r13; call a64_emit_expr
    mov edi, r15d; shl edi, 10; or edi, 0xF90003E0; call a64_emit32 # str x0, [sp, #k*8]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lac_as_mloop
.Lac_as_mgo:
    WORD_PAIR 0xF94003E2, 0x910003E3  # ldr x2, [sp, #0] ; mov x3, sp
    jmp .Lac_as_do
.Lac_as_0:
    WORD_PAIR 0xD2800002, 0xD2800003  # mov x2, #0 ; mov x3, #0
    jmp .Lac_as_do
.Lac_as_1:
    call a64_expr_a
    WORD_PAIR 0xAA0003E2, 0xD2800003  # mov x2, x0 ; mov x3, #0
.Lac_as_do:
    mov edi, 1; mov esi, ebx; call a64_emit_fn_addr # x1 = async_fn
    call a64_zero_x0    # mov x0, #0 (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call a64_emit_bl_helper2
    cmp r14d, 2; jb .Lae_ret
    mov edi, 0x9100C3FF; call a64_emit32    # add sp, sp, #48
    jmp .Lae_ret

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
    # Report unsupported extern "C" call immediately at the call node (#532)
    mov edi, dword ptr [r12 + NODE_OFF_TOK]
    lea rsi, [rip + .La64_e0501]
    lea rdx, [rip + .La64_ext_linux]
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64; jne 1f
    lea rdx, [rip + .La64_ext_macos]; jmp 4f
1:  cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64; jne 2f
    lea rdx, [rip + .La64_ext_fbsd]; jmp 4f
2:  cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64; jne 3f
    lea rdx, [rip + .La64_ext_win]; jmp 4f
3:  cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64; jne 4f
    lea rdx, [rip + .La64_ext_uefi]
4:  lea rcx, [rip + .La64_ext_cause]
    lea r8, [rip + .La64_ext_help]
    call diag_report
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
    mov edi, 0xD2800001                     # mov x1, #0 (no newline)
    test r14d, r14d
    jz 1f
    mov edi, 0xD2800021                     # mov x1, #1 (append newline atomically, #171)
1:  call a64_emit32
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR;  je .Lac_pr_str
    cmp eax, TY_BOOL; je .Lac_pr_bool
    cmp eax, TY_U64;  je .Lac_pr_u64
    cmp eax, TY_F64;  je .Lac_pr_f64
    cmp eax, TY_F32;  je .Lac_pr_f32
    mov edi, HELPER_PRINT_I64;  mov esi, HBIT_PRINT_I64;  call a64_emit_bl_helper; jmp .Lae_ret
.Lac_pr_f32:
    WORD_PAIR 0x1E270000, 0x1E22C000  # fmov s0, w0 ; fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32  # fmov x0, d0
.Lac_pr_f64:
    mov edi, HELPER_PRINT_F64;  mov esi, HBIT_PRINT_F64;  call a64_emit_bl_helper; jmp .Lae_ret
.Lac_pr_str:
    mov edi, HELPER_PRINT_STR;  mov esi, HBIT_PRINT_STR;  call a64_emit_bl_helper; jmp .Lae_ret
.Lac_pr_bool:
    mov edi, HELPER_PRINT_BOOL; mov esi, HBIT_PRINT_BOOL; call a64_emit_bl_helper; jmp .Lae_ret
.Lac_pr_u64:
    mov edi, HELPER_PRINT_U64;  mov esi, HBIT_PRINT_U64;  call a64_emit_bl_helper; jmp .Lae_ret
.Lac_pr_nl:
    test r14d, r14d
    jz .Lae_ret
    mov edi, HELPER_PRINT_NL;   mov esi, HBIT_PRINT_NL;   call a64_emit_bl_helper
    jmp .Lae_ret

.Lac_panic:
    call a64_expr_a
    call .Lac_emit_panic_call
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
2:  call .Lac_emit_panic_call
    mov edi, r13d
    call a64_patch_b19_here
    jmp .Lae_ret

# Emit call to HELPER_PANIC(x0=msg, x1=packed_loc, x2=file_path, x3=fn_name_or_0) (#547)
# Preserves r12 (call node ptr) and r13 (.Lac_assert patch offset).
.Lac_emit_panic_call:
    push rbx
    push r14
    cmp qword ptr [rip + g_release], 0
    jne 1f
    mov rdi, r12
    call a64_set_loc
    mov esi, dword ptr [rip + a64_trap_loc]
    mov edi, 1
    call a64_mov_imm64                      # x1 = packed_loc
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    jmp 2f
1:  mov r14, qword ptr [rip + a64_cur_fn_idx]
    shl r14, FN_SHIFT
    add r14, qword ptr [rip + g_fns]
    mov edi, dword ptr [r14 + FN_OFF_DEF_TOK]
    call a64_set_loc_tok
    mov esi, dword ptr [rip + a64_trap_loc]
    or esi, TRAP_REL_FLAG
    mov edi, 1
    call a64_mov_imm64                      # x1 = packed_loc | TRAP_REL_FLAG
    mov rdi, qword ptr [r14 + FN_OFF_NAME_PTR]
    mov esi, dword ptr [r14 + FN_OFF_NAME_LEN]
    call a64_add_rodata_fn_name
    mov edi, 3
    mov esi, eax
    call a64_emit_adr_rodata                # x3 = fn_name
2:  cmp qword ptr [rip + g_mod_count], 1
    jbe 3f
    mov rax, qword ptr [rip + a64_cur_fn_idx]
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    movzx eax, word ptr [rax + FN_OFF_MOD]
    shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    jmp 4f
3:  mov rdi, qword ptr [rip + g_src_path]
4:  test rdi, rdi
    jnz 5f
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    jmp 6f
5:  mov rbx, rdi
    call cstr_len
    mov rsi, rax
    mov rdi, rbx
    call a64_add_rodata
    mov edi, 2
    mov esi, eax
    call a64_emit_adr_rodata                # x2 = file_path
6:  mov edi, HELPER_PANIC
    mov esi, HBIT_PANIC
    call a64_emit_bl_helper
    pop r14
    pop rbx
    ret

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

# a64_emit_addsub_fast(edi=add_base|operand_bits, esi=op_tok, edx=aux_type, rcx=node_ptr)
# Emits checked or wrapping ARM64 64-bit add/sub (imm12, reg-reg, or shifted-reg) into x0.
a64_emit_addsub_fast:
    cmp esi, TOK_MINUS;      je 1f
    cmp esi, TOK_MINUS_WRAP; jne 2f
1:  or edi, 0x40000000                      # bit 30 = 1 -> sub/subs
2:  cmp esi, TOK_PLUS_WRAP;  je 3f
    cmp esi, TOK_MINUS_WRAP; je 3f
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne 3f
    push rdi
    push rsi
    push rdx
    mov rdi, rcx
    call a64_set_loc
    pop rdx
    pop rsi
    pop rdi
    or edi, 0x20000000                      # bit 29 = 1 -> adds/subs
    call a64_emit32
    mov edi, 6                              # b.vs (signed i64 overflow)
    cmp edx, TY_U64
    jne 4f
    mov edi, 2                              # b.cs (unsigned u64 add overflow)
    cmp esi, TOK_PLUS
    je 4f
    mov edi, 3                              # b.cc (unsigned u64 sub borrow)
4:  jmp a64_trap_ne
3:  jmp a64_emit32

# a64_eval_ab_x0_x1(): evaluate r12->A into x0 and r12->B into x1, avoiding stack push/pop
# whenever B is a string/int literal or register variable, or A is a register variable.
a64_eval_ab_x0_x1:
    mov rax, qword ptr [r12 + NODE_OFF_B]
    cmp rax, -1; je a64_args_to_x1_x0
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_STR; je .Laeab_rstr
    cmp ecx, NODE_INT; je .Laeab_rint
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_try_ireg
    cmp eax, 0; jl .Laeab_chk_lreg
    push rax
    call a64_expr_a
    pop rsi
    mov edi, 1
    jmp a64_mov_rr
.Laeab_rstr:
    push rbx
    mov rbx, rax
    call a64_expr_a
    mov rdi, qword ptr [rbx + NODE_OFF_A]
    mov rsi, qword ptr [rbx + NODE_OFF_B]
    call a64_add_rodata
    pop rbx
    mov edi, 1; mov esi, eax
    jmp a64_emit_adr_rodata
.Laeab_rint:
    push qword ptr [rax + NODE_OFF_A]
    call a64_expr_a
    pop rsi
    mov edi, 1
    jmp a64_mov_imm64
.Laeab_chk_lreg:
    call a64_ireg_a
    cmp eax, 0; jl a64_args_to_x1_x0
    push rax
    call a64_expr_b
    call a64_mov_x1_x0
    pop rsi
    xor edi, edi
    jmp a64_mov_rr

# a64_try_scaled_idx(rdi=node_idx, esi=width_shift_1..3) -> eax = idx_reg (>=0) or -1
# Matches 64-bit `xIdx << shift`, `xIdx *% (1<<shift)`, `(1<<shift) *% xIdx`, or unchecked `*`.
a64_try_scaled_idx:
    push rbx
    push r12
    mov ebx, esi
    test ebx, ebx; jz .Latscx_no
    call a64_unwrap_ptr64
    cmp rax, -1; je .Latscx_no
    mov r12, rax; shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    cmp dword ptr [r12 + NODE_OFF_KIND], NODE_BINARY; jne .Latscx_no
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_I64; je 1f
    cmp eax, TY_U64; je 1f
    cmp eax, TY_PTR; jne .Latscx_no
1:  mov edx, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp edx, TOK_SHL; je .Latscx_shl
    cmp edx, TOK_STAR_WRAP; je .Latscx_mul
    cmp edx, TOK_STAR; jne .Latscx_no
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Latscx_no
.Latscx_mul:
    mov ecx, ebx
    mov eax, 1; shl eax, cl                 # scale = 2, 4, or 8
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Latscx_no
    mov r9, r8; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latscx_mul_swap
    cmp qword ptr [r9 + NODE_OFF_A], rax; jne .Latscx_no
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_unwrap_ptr64
    mov rdi, rax; call a64_try_ireg
    pop r12; pop rbx; ret
.Latscx_mul_swap:
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Latscx_no
    mov r9, r8; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latscx_no
    cmp qword ptr [r9 + NODE_OFF_A], rax; jne .Latscx_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call a64_unwrap_ptr64
    mov rdi, rax; call a64_try_ireg
    pop r12; pop rbx; ret
.Latscx_shl:
    mov r8, qword ptr [r12 + NODE_OFF_B]
    cmp r8, -1; je .Latscx_no
    mov r9, r8; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne .Latscx_no
    mov eax, ebx
    cmp qword ptr [r9 + NODE_OFF_A], rax; jne .Latscx_no
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call a64_unwrap_ptr64
    mov rdi, rax; call a64_try_ireg
    pop r12; pop rbx; ret
.Latscx_no:
    mov eax, -1
    pop r12; pop rbx; ret

# a64_parse_mem_addr(rdi=addr_node_idx, esi=width_shift_0..3) ->
#   eax = mode (0=fallback, 1=[xBase, #pimm_scaled], 2=[xBase, xIdx],
#               3=[xBase, xIdx, lsl #shift], 4=[xBase, #simm9] ldur/stur),
#   r8d=base_reg, r9d=imm12_or_idx_reg_or_simm9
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
    # Only fold 64-bit sums so 32-bit u32/i32 wrapping additions keep a64_emit_wrap (#138)
    mov eax, dword ptr [rcx + NODE_OFF_AUX]
    cmp eax, TY_I64; je 0f
    cmp eax, TY_U64; je 0f
    cmp eax, TY_PTR; jne .Lapma_no
0:  mov edx, dword ptr [rcx + NODE_OFF_EXTRA]
    cmp edx, TOK_MINUS_WRAP; je .Lapma_sub
    cmp edx, TOK_MINUS; je .Lapma_sub_chk
    cmp edx, TOK_PLUS_WRAP; je 1f
    cmp edx, TOK_PLUS; jne .Lapma_no
    cmp eax, TY_PTR; je 1f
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
    jmp .Lapma_finish_imm
.Lapma_try_idx:
    mov rdi, r11; push r8; push r11; call a64_try_ireg; pop r11; pop r8
    cmp eax, 0; jl .Lapma_try_sidx
    mov r9d, eax; mov eax, 2                # [xBase, xIdx]
    pop r12; pop rbx; ret
.Lapma_try_sidx:
    mov rdi, r11; mov esi, ebx; push r8; call a64_try_scaled_idx; pop r8
    cmp eax, 0; jl .Lapma_no
    mov r9d, eax; mov eax, 3                # [xBase, xIdx, lsl #shift]
    pop r12; pop rbx; ret
.Lapma_try_swap:
    # Commutative: imm + xBase or scaled_idx + xBase
    mov rdi, r11; push r10; call a64_try_ireg; pop r10
    cmp eax, 0; jl .Lapma_no
    mov r8d, eax
    mov rcx, r10; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_swap_sidx
    mov rax, qword ptr [rcx + NODE_OFF_A]
    jmp .Lapma_finish_imm
.Lapma_swap_sidx:
    mov rdi, r10; mov esi, ebx; push r8; call a64_try_scaled_idx; pop r8
    cmp eax, 0; jl .Lapma_no
    mov r9d, eax; mov eax, 3                # [xBase, xIdx, lsl #shift]
    pop r12; pop rbx; ret
.Lapma_sub_chk:
    cmp eax, TY_PTR; je .Lapma_sub
    cmp qword ptr [rip + g_no_ovf_checks], 0; je .Lapma_no
.Lapma_sub:
    mov rdi, qword ptr [rcx + NODE_OFF_A]; push rcx; call a64_unwrap_ptr64; pop rcx; mov r10, rax
    mov rdi, qword ptr [rcx + NODE_OFF_B]; push r10; call a64_unwrap_ptr64; pop r10; mov r11, rax
    mov rdi, r10; push r11; call a64_try_ireg; pop r11
    cmp eax, 0; jl .Lapma_no
    mov r8d, eax
    mov rcx, r11; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lapma_no
    mov rax, qword ptr [rcx + NODE_OFF_A]
    neg rax
    jo .Lapma_no
.Lapma_finish_imm:
    test rax, rax; js .Lapma_simm9
    mov ecx, ebx
    mov edx, 1; shl edx, cl; dec edx        # align mask = (1<<shift)-1
    test rax, rdx; jnz .Lapma_simm9
    mov rdx, rax; shr rdx, cl
    cmp rdx, 4095; ja .Lapma_simm9
    mov r9d, edx; mov eax, 1                # [xBase, #pimm_scaled]
    pop r12; pop rbx; ret
.Lapma_simm9:
    cmp rax, -256; jl .Lapma_no
    cmp rax, 255; jg .Lapma_no
    and eax, 0x1FF
    mov r9d, eax; mov eax, 4                # [xBase, #simm9] (ldur/stur)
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
    cmp eax, 3; je .Lac_mr_sreg
    cmp eax, 4; je .Lac_mr_simm9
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
.Lac_mr_sreg:
    shl r9d, 16; shl r8d, 5
    or edi, 0x38607800; or edi, r9d; or edi, r8d # ldr{b,h,w,x} x0, [xBase, xIdx, lsl #shift]
    call a64_emit32
    jmp .Lae_ret
.Lac_mr_simm9:
    shl r9d, 12; shl r8d, 5
    or edi, 0x38400000; or edi, r9d; or edi, r8d # ldur{b,h,w,x} x0, [xBase, #simm9]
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
    # Address lives purely in (eax=mode, r8d=base, r9d=imm/idx): zero stack push/pop!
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
    cmp eax, 3; je 31f
    cmp eax, 4; je 32f
    shl r9d, 10; or edi, r9d; or edi, 0x39000000 # str{b,h,w,x} Rt, [xBase, #imm]
    call a64_emit32
    jmp .Lae_ret
3:  shl r9d, 16; or edi, r9d; or edi, 0x38206800 # str{b,h,w,x} Rt, [xBase, xIdx]
    call a64_emit32
    jmp .Lae_ret
31: shl r9d, 16; or edi, r9d; or edi, 0x38207800 # str{b,h,w,x} Rt, [xBase, xIdx, lsl #shift]
    call a64_emit32
    jmp .Lae_ret
32: shl r9d, 12; or edi, r9d; or edi, 0x38000000 # stur{b,h,w,x} Rt, [xBase, #simm9]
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
5:  mov rcx, qword ptr [rip + a64_x67_depth]
    cmp rcx, 2; jae 51f
    mov rdi, r15; call a64_expr_x67_safe
    test eax, eax; jz 51f
    mov rdi, r13; call a64_emit_expr        # x0 = addr
    mov rcx, qword ptr [rip + a64_x67_depth]
    lea rbx, [rcx + 6]                      # x6 (depth 0) or x7 (depth 1)
    inc rcx
    mov qword ptr [rip + a64_x67_depth], rcx
    push rbx
    mov edi, ebx; xor esi, esi; call a64_mov_rr # mov x6/x7, x0
    mov rdi, r15; call a64_emit_expr        # x0 = val
    pop rbx
    dec qword ptr [rip + a64_x67_depth]
    mov edi, r14d; shl edi, 30
    shl ebx, 5; or edi, ebx; or edi, 0x39000000 # str{b,h,w,x} x0, [x6/x7]
    call a64_emit32
    jmp .Lae_ret
51: call a64_expr_r13_push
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

SEC_RODATA
.La64_char_tab:
    .byte 0x00,0,0x01,0,0x02,0,0x03,0,0x04,0,0x05,0,0x06,0,0x07,0,0x08,0,0x09,0,0x0a,0,0x0b,0,0x0c,0,0x0d,0,0x0e,0,0x0f,0
    .byte 0x10,0,0x11,0,0x12,0,0x13,0,0x14,0,0x15,0,0x16,0,0x17,0,0x18,0,0x19,0,0x1a,0,0x1b,0,0x1c,0,0x1d,0,0x1e,0,0x1f,0
    .byte 0x20,0,0x21,0,0x22,0,0x23,0,0x24,0,0x25,0,0x26,0,0x27,0,0x28,0,0x29,0,0x2a,0,0x2b,0,0x2c,0,0x2d,0,0x2e,0,0x2f,0
    .byte 0x30,0,0x31,0,0x32,0,0x33,0,0x34,0,0x35,0,0x36,0,0x37,0,0x38,0,0x39,0,0x3a,0,0x3b,0,0x3c,0,0x3d,0,0x3e,0,0x3f,0
    .byte 0x40,0,0x41,0,0x42,0,0x43,0,0x44,0,0x45,0,0x46,0,0x47,0,0x48,0,0x49,0,0x4a,0,0x4b,0,0x4c,0,0x4d,0,0x4e,0,0x4f,0
    .byte 0x50,0,0x51,0,0x52,0,0x53,0,0x54,0,0x55,0,0x56,0,0x57,0,0x58,0,0x59,0,0x5a,0,0x5b,0,0x5c,0,0x5d,0,0x5e,0,0x5f,0
    .byte 0x60,0,0x61,0,0x62,0,0x63,0,0x64,0,0x65,0,0x66,0,0x67,0,0x68,0,0x69,0,0x6a,0,0x6b,0,0x6c,0,0x6d,0,0x6e,0,0x6f,0
    .byte 0x70,0,0x71,0,0x72,0,0x73,0,0x74,0,0x75,0,0x76,0,0x77,0,0x78,0,0x79,0,0x7a,0,0x7b,0,0x7c,0,0x7d,0,0x7e,0,0x7f,0
    .byte 0x80,0,0x81,0,0x82,0,0x83,0,0x84,0,0x85,0,0x86,0,0x87,0,0x88,0,0x89,0,0x8a,0,0x8b,0,0x8c,0,0x8d,0,0x8e,0,0x8f,0
    .byte 0x90,0,0x91,0,0x92,0,0x93,0,0x94,0,0x95,0,0x96,0,0x97,0,0x98,0,0x99,0,0x9a,0,0x9b,0,0x9c,0,0x9d,0,0x9e,0,0x9f,0
    .byte 0xa0,0,0xa1,0,0xa2,0,0xa3,0,0xa4,0,0xa5,0,0xa6,0,0xa7,0,0xa8,0,0xa9,0,0xaa,0,0xab,0,0xac,0,0xad,0,0xae,0,0xaf,0
    .byte 0xb0,0,0xb1,0,0xb2,0,0xb3,0,0xb4,0,0xb5,0,0xb6,0,0xb7,0,0xb8,0,0xb9,0,0xba,0,0xbb,0,0xbc,0,0xbd,0,0xbe,0,0xbf,0
    .byte 0xc0,0,0xc1,0,0xc2,0,0xc3,0,0xc4,0,0xc5,0,0xc6,0,0xc7,0,0xc8,0,0xc9,0,0xca,0,0xcb,0,0xcc,0,0xcd,0,0xce,0,0xcf,0
    .byte 0xd0,0,0xd1,0,0xd2,0,0xd3,0,0xd4,0,0xd5,0,0xd6,0,0xd7,0,0xd8,0,0xd9,0,0xda,0,0xdb,0,0xdc,0,0xdd,0,0xde,0,0xdf,0
    .byte 0xe0,0,0xe1,0,0xe2,0,0xe3,0,0xe4,0,0xe5,0,0xe6,0,0xe7,0,0xe8,0,0xe9,0,0xea,0,0xeb,0,0xec,0,0xed,0,0xee,0,0xef,0
    .byte 0xf0,0,0xf1,0,0xf2,0,0xf3,0,0xf4,0,0xf5,0,0xf6,0,0xf7,0,0xf8,0,0xf9,0,0xfa,0,0xfb,0,0xfc,0,0xfd,0,0xfe,0,0xff,0
SEC_TEXT

