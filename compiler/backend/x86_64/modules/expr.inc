# compiler/backend/x86_64/modules/expr.inc — Expressions, closures, binops & calls
cg_emit_expr:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp rdi, -1
    je .Lce_ret

    mov r12, rdi
    shl r12, NODE_SHIFT
    add r12, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r12 + NODE_OFF_KIND]

    cmp eax, NODE_INT;    je .Lce_int
    cmp eax, NODE_FLOAT;  je .Lce_int
    cmp eax, NODE_BOOL;   je .Lce_int
    cmp eax, NODE_STR;    je .Lce_str
    cmp eax, NODE_IDENT;  je .Lce_ident
    cmp eax, NODE_UNARY;  je .Lce_unary
    cmp eax, NODE_BINARY; je .Lce_binary
    cmp eax, NODE_CALL;   je .Lce_call
    cmp eax, NODE_CAST;   je .Lce_cast
    cmp eax, NODE_INDEX;  je .Lce_index
    cmp eax, NODE_LEN;    je .Lce_len
    cmp eax, NODE_ENUM_VAL; je .Lce_enum_val
    cmp eax, NODE_STRUCT_LIT; je .Lce_struct_lit
    cmp eax, NODE_FIELD;  je .Lce_field
    cmp eax, NODE_NULL;   je .Lce_null
    cmp eax, NODE_OPT_WRAP; je .Lce_opt_wrap
    cmp eax, NODE_OPT_UNWRAP; je .Lce_opt_unwrap
    cmp eax, NODE_COALESCE; je .Lce_coalesce
    cmp eax, NODE_RES_OK; je .Lce_res_ctor
    cmp eax, NODE_RES_ERR; je .Lce_res_ctor
    cmp eax, NODE_TRY_OP; je .Lce_try_op
    cmp eax, NODE_METHOD; je .Lce_method
    cmp eax, NODE_CLOSURE; je .Lce_closure
    cmp eax, NODE_CAP_LOAD; je .Lce_cap_load
    cmp eax, NODE_CALL_IND; je .Lce_call_ind
    cmp eax, NODE_MATCH;    je .Lce_match
    cmp eax, NODE_AWAIT;    je .Lce_await
    jmp .Lce_ret

.Lce_match:
    mov rdi, r12
    call cg_emit_switch
    jmp .Lce_ret

.Lce_await:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 0
    jne .Lce_ret                            # fused direct call: result already in rax!
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    mov edi, 0xBF; call emit_u8; mov edi, 1; call emit_u32 # mov edi, 1 (op=1: join)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    jmp .Lce_ret

.Lce_index:
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR
    je .Lce_idx_str
    # Fast path: 1-instruction `[ptr + idx*8]` load for 8-byte slices in registers
    mov rdi, r12
    call cg_try_slice8_info
    test eax, eax
    jz .Lce_idx_generic
    mov r13d, ecx                           # ptr_reg
    mov r14d, edx                           # len_reg
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lce_idx_generic
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT
    jne .Lce_idx_expr_fast
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lce_idx_expr_fast
    mov r15d, eax                           # idx_reg
    push r8
    mov rdi, r12
    call cg_set_loc
    pop r8
    mov edi, r15d
    mov esi, r14d
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax = hw 0
    movzx edx, byte ptr [r8 + r13]
    movzx ecx, byte ptr [r8 + r15]
    mov edi, 0x8B
    call emit_sib8_op
    jmp .Lce_ret
.Lce_idx_expr_fast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # index -> rax
    mov rdi, r12
    call cg_set_loc
    # The index has already run, including its arithmetic checks.
    # For xs[i - k], the active range may also prove the index valid.
    mov r8, qword ptr [r12 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_BINARY; jne 1f
    cmp dword ptr [r8 + NODE_OFF_AUX], TY_I64; jne 1f
    cmp dword ptr [r8 + NODE_OFF_EXTRA], TOK_MINUS; jne 1f
    mov r9, qword ptr [r8 + NODE_OFF_B]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_INT; jne 1f
    test dword ptr [r9 + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz 1f
    mov r11, qword ptr [r9 + NODE_OFF_A]
    mov r8, qword ptr [r8 + NODE_OFF_A]
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne 1f
    cmp dword ptr [r8 + NODE_OFF_TYPE], TY_I64; jne 1f
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_slice_counter_safe
    test eax, eax; jnz 2f
1:  mov edi, 0x3B
    mov esi, r14d
    xor edx, edx
    call emit_rex_op_rm                     # cmp rax, len_reg
    push qword ptr [rip + g_code_len]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x8B; mov esi, r14d; mov edx, 1; call emit_rex_op_rm
    mov edi, 0x72; mov esi, TRAP_INDEX; pop rdx; call cg_emit_skip_trap_px
2:  lea r8, [rip + .Lreg_hw]
    xor esi, esi                            # rax
    movzx edx, byte ptr [r8 + r13]          # ptr_hw
    xor ecx, ecx                            # idx = rax (hw 0)
    mov edi, 0x8B
    call emit_sib8_op
    jmp .Lce_ret
.Lce_idx_generic:
    # Fast path: 1-instruction `movzx eax, byte ptr [ptr + idx]` on 1-byte u8[]/bool[] slice
    mov rdi, r12
    call cg_try_slice1_info
    test eax, eax; jz .Lce_idx_slow
    cmp r8d, TY_U8;   je 1f
    cmp r8d, TY_BOOL; jne .Lce_idx_slow
1:  mov r13d, ecx; mov r14d, edx
    mov r8, qword ptr [r12 + NODE_OFF_A]
    cmp r8, -1; je .Lce_idx_slow
    shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lce_idx_slow
    push r8
    mov edi, dword ptr [r8 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    cmp eax, 0; jl .Lce_idx_slow
    mov r15d, eax
    push r8
    mov rdi, r12; call cg_set_loc
    pop r8
    mov edi, r15d; mov esi, r14d
    mov edx, dword ptr [r8 + NODE_OFF_SYM]
    mov ecx, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_slice_bchk_var
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + r13]
    movzx ecx, byte ptr [r8 + r15]
    mov edi, 2                              # movzx eax, byte [ptr+idx]
    xor esi, esi
    call emit_sib1_op
    jmp .Lce_ret
.Lce_idx_slow:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov rdi, r12
    call cg_set_loc
    # A fixed byte array already has a frame-relative base. Keep the
    # normal bounds check and fold the address into the load.
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_U8; jne 4f
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE + TY_U8; jne 1f
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call cg_array_check
    mov edi, 0x0584B60F; call emit_u32      # movzx eax, byte ptr [rbp + rax + disp32]
    mov edi, dword ptr [r12 + NODE_OFF_SYM]; call cg_get_var_loc
    mov edi, eax; call emit_u32
    jmp .Lce_ret
4:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_I64; jne 1f
    cmp byte ptr [r12 + NODE_OFF_AUX], TY_ARRAY_BASE + TY_I64; jne 1f
    mov rdi, r12; call cg_check_fixed_index
    mov edi, 0xC5848B48; call cg_emit_fixed_i64
    jmp .Lce_ret
1:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    mov esi, dword ptr [r12 + NODE_OFF_AUX]
    mov edx, 1
    call cg_emit_elem_addr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 2f
    # Aggregate element: return pointer in rax (mov rax, rsi = 48 89 F0)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF0; call emit_u8
    jmp .Lce_ret
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 3f
    mov edi, TY_I64
3:  call cg_emit_load_rsi
    jmp .Lce_ret

.Lce_idx_str:
    cmp qword ptr [rip + cg_par_acc_id], -1; jne .Lce_str_general
    cmp dword ptr [rip + cg_str_cache_off], 0; je .Lce_str_general
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS; jae .Lce_str_general
    call cg_get_var_loc
    mov r14d, eax
    mov rdi, r12
    call cg_str_record_index
    test eax, eax; js .Lce_str_plain
    mov ebx, eax                            # byte displacement
    test edi, edi; js .Lce_str_expr
    call cg_get_var_loc
    test eax, eax; js .Lce_str_expr
    mov r15d, eax
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    jmp .Lce_str_proven
.Lce_str_expr:
    test r14d, r14d; js .Lce_str_general
    mov rdi, rsi
    call cg_emit_expr                       # inline product or spilled base -> rax
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + r14]
    xor ecx, ecx                            # index = rax
    jmp .Lce_str_emit
.Lce_str_plain:
    xor ebx, ebx
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lce_str_general
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64; jne .Lce_str_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    cmp edi, CG_MAX_VARS; jae .Lce_str_general
    call cg_get_var_loc
    test eax, eax; js .Lce_str_general
    mov r15d, eax
    # Match variable IDs, since sibling counters can share a register.
    # Check address-taking after the full function has been visited.
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    mov rcx, qword ptr [rip + cg_str_range]
    mov eax, dword ptr [rcx + rdi * 4]
    dec eax
    cmp eax, edx; jne .Lce_str_cached
    mov rcx, qword ptr [rip + cg_var_addr]
    cmp byte ptr [rcx + rdi], 0; jne .Lce_str_cached
    cmp byte ptr [rcx + rdx], 0; jne .Lce_str_cached
    cmp qword ptr [rip + cg_guard], 0; jne .Lce_str_cached
    cmp qword ptr [rip + cg_inl_active], 0; jne .Lce_str_cached
.Lce_str_proven:
    test r14d, r14d; jns .Lce_str_load
    mov edi, edx; call cg_load_var_rax
    lea r8, [rip + .Lreg_hw]
    xor edx, edx                            # spilled string base now in rax
    jmp .Lce_str_load_idx
.Lce_str_cached:
    # Otherwise, check the index against a private length, cleared on
    # every declaration. Compute it lazily, preserving the trap arguments.
    cmp r14d, 4; jl .Lce_str_general
    cmp r15d, 4; jl .Lce_str_general
    mov rcx, qword ptr [rip + cg_local_len]
    mov r13d, dword ptr [rcx + rdx * 4]
    test r13d, r13d; jns .Lce_str_general
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r15]
    lea edi, [rdi * 4 + 0x48]; call emit_u8
    mov edi, 0x3B; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r15]
    lea edi, [rdi * 8 + 0x85]; call emit_u8
    lea edi, [r13 + 8]; call emit_u32       # cmp index, [rbp + length]
    mov edi, 0x72; call emit_u8             # jb load
    push qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u8
    mov edi, 0x8B; mov esi, r14d; mov edx, 7; call emit_rex_op_rm
    mov edi, HELPER_STR_LEN; xor esi, esi; call emit_call_helper
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0x85; call emit_u8
    lea edi, [r13 + 8]; call emit_u32       # mov [rbp + length], rax
    mov edi, 0x8B; mov esi, r15d; mov edx, 2; call emit_rex_op_rm
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC1; call emit_u8             # mov rcx, rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xCA; call emit_u8             # cmp rdx, rcx
    mov rdi, r12; call cg_set_loc
    mov edi, 0x72; mov esi, TRAP_INDEX; call cg_emit_skip_trap
    pop rcx
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rcx
    dec eax
    mov rdx, qword ptr [rip + g_code_buf]
    mov byte ptr [rdx + rcx], al
.Lce_str_load:
    lea r8, [rip + .Lreg_hw]
    movzx edx, byte ptr [r8 + r14]
.Lce_str_load_idx:
    movzx ecx, byte ptr [r8 + r15]
.Lce_str_emit:
    mov edi, 2; mov esi, ebx; call emit_sib1_op
    jmp .Lce_ret
.Lce_str_general:
    # Bounds-checked UTF-8 byte indexing `s[i] -> u8`: TRAP_INDEX expects rdx=idx, rcx=len
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8             # mov rdx, rax (index)
    mov edi, 0x89; call emit_u8
    mov edi, 0xC2; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax                    # rax = s
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    call cg_emit_str_length
    # Both length helpers and the cache probe preserve rdi and rdx.
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xCA; call emit_u8
    mov rdi, r12; call cg_set_loc
    mov edi, 0x72                           # jb ok
    mov esi, TRAP_INDEX
    call cg_emit_skip_trap
    mov edi, 0x1704B60F; call emit_u32      # movzx eax, byte ptr [rdi + rdx]
    jmp .Lce_ret

.Lce_len:
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    cmp eax, TY_STR
    je .Lce_len_str
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE
    jb .Lce_len_vec
    cmp ecx, TY_ARRAY_BASE
    jb .Lce_len_slice
    shr eax, 16
    mov edi, eax
    call emit_load_imm_rax
    jmp .Lce_ret
.Lce_len_vec:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_emit_vec_ptr_rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x46; call emit_u8; mov edi, 0x08; call emit_u8 # mov rax, [rsi + 8]
    jmp .Lce_ret
.Lce_len_str:
    # Non-escaping toLower/toUpper stores its exact first-NUL length in vec.len ([rbp+off+8]).
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, CG_MAX_VARS; jae 1f
    mov rcx, qword ptr [rip + cg_case_buf]
    mov edx, dword ptr [rcx + rax * 4]
    test edx, edx; jns 1f
    push rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; add edi, 8; call emit_u32      # mov rax, [rbp + case_buf_off + 8]
    jmp .Lce_ret
1:
    # Immutable string literals live in .rodata and keep the same first-NUL
    # byte count at every use across all x86-64 targets.
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    call cg_known_binding_len
    test eax, eax; jns .Lce_known_len
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    call cg_emit_str_length
    jmp .Lce_ret
.Lce_known_len:
    mov edi, eax
    call emit_load_imm_rax
    jmp .Lce_ret
.Lce_len_slice:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    inc edi
    call cg_load_var_rax
    jmp .Lce_ret

.Lce_cast:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]   # src type
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA] # dst type
    cmp r13d, r14d
    je .Lce_ret
    cmp r14d, TY_F32; je .Lce_cast_to_flt
    cmp r14d, TY_F64; je .Lce_cast_to_flt
    cmp r13d, TY_F32; je .Lce_cast_from_flt
    cmp r13d, TY_F64; je .Lce_cast_from_flt
    mov edi, r14d
    call cg_emit_wrap
    jmp .Lce_ret
.Lce_cast_to_flt:
    cmp r13d, TY_F64; je .Lce_f64_to_f32
    cmp r13d, TY_F32; je .Lce_f32_to_f64
    cmp r13d, TY_U64; je .Lce_u64_to_flt
    cmp r14d, TY_F32; je 1f
    lea rdi, [rip + .Lmb_si_f64]; mov esi, 10; call emit_bytes
    jmp .Lce_ret
1:  lea rdi, [rip + .Lmb_si_f32]; mov esi, 9; call emit_bytes
    jmp .Lce_ret
.Lce_u64_to_flt:
    cmp r14d, TY_F32; je 2f
    lea rdi, [rip + .Lmb_u64_f64]; mov esi, .Lmb_u64_f64_end - .Lmb_u64_f64; call emit_bytes
    jmp .Lce_ret
2:  lea rdi, [rip + .Lmb_u64_f32]; mov esi, .Lmb_u64_f32_end - .Lmb_u64_f32; call emit_bytes
    jmp .Lce_ret
.Lce_f64_to_f32:
    lea rdi, [rip + .Lmb_f64_f32]; mov esi, 13; call emit_bytes
    jmp .Lce_ret
.Lce_f32_to_f64:
    lea rdi, [rip + .Lmb_f32_f64]; mov esi, 13; call emit_bytes
    jmp .Lce_ret
.Lce_cast_from_flt:
    cmp r13d, TY_F32; je 3f
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 5; call emit_bytes
    jmp 4f
3:  lea rdi, [rip + .Lmb_f32_to_x0]; mov esi, 8; call emit_bytes
4:  cmp r14d, TY_U64; je 5f
    lea rdi, [rip + .Lmb_f64_si]; mov esi, 5; call emit_bytes
    mov edi, r14d
    call cg_emit_wrap
    jmp .Lce_ret
5:  lea rdi, [rip + .Lmb_f64_u64]; mov esi, .Lmb_f64_u64_end - .Lmb_f64_u64; call emit_bytes
    jmp .Lce_ret

.Lce_int:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call emit_load_imm_rax
    jmp .Lce_ret

.Lce_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    mov rsi, qword ptr [r12 + NODE_OFF_B]
    call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_RODATA; mov edx, ebx; xor ecx, ecx
    call patch_add
    jmp .Lce_ret

.Lce_ident:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    mov edi, eax
    call ty_sret_size
    test eax, eax
    jz .Lce_ident_scalar
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    xor edi, edi
    call cg_emit_lea_rbp
    jmp .Lce_ret
.Lce_ident_scalar:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
    jmp .Lce_ret

.Lce_enum_val:
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lce_ev_agg
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call emit_load_imm_rax
    jmp .Lce_ret
.Lce_ev_agg:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp slot disp32 from rbp
    # Store tag at [rbp + r13d]
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    # Evaluate and store each payload argument at [rbp + r13d + 8*(k+1)]
    mov r14, qword ptr [r12 + NODE_OFF_A]
    lea r15d, [r13d + 8]
.Lce_ev_loop:
    cmp r14, -1
    je .Lce_ev_done
    mov rdi, r14
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r15d; call emit_u32
    add r15d, 8
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lce_ev_loop
.Lce_ev_done:
    xor edi, edi
    mov esi, r13d
    call cg_emit_lea_rbp                    # return &temp_slot in rax
    jmp .Lce_ret

.Lce_struct_lit:
    mov r13d, dword ptr [rip + cg_dest_off]
    cmp r12, qword ptr [rip + cg_dest_node]
    je .Lce_sl_init
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp slot disp32 from rbp
.Lce_sl_init:
    mov r14, qword ptr [r12 + NODE_OFF_A]   # NODE_FIELD_INIT list
.Lce_sl_loop:
    cmp r14, -1
    je .Lce_sl_done
    mov r15, r14
    shl r15, NODE_SHIFT
    add r15, qword ptr [rip + g_nodes]
    mov rdi, qword ptr [r15 + NODE_OFF_A]
    call cg_emit_expr                       # rax = field value or nested agg ptr
    mov ebx, dword ptr [r15 + NODE_OFF_TYPE]
    mov edi, ebx
    call ty_agg_size
    test eax, eax
    jnz .Lce_sl_agg
    test r13d, r13d; jnz .Lce_sl_local
    mov edi, 0x50; call emit_u8             # preserve field across sret address load
    xor edi, edi; call cg_load_var_rax
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]; call cg_emit_add_rax_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x58; call emit_u8
    jmp .Lce_sl_store
.Lce_sl_local:
    mov esi, r13d
    add esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edi, 6                              # lea rsi, [rbp + temp + foff]
    call cg_emit_lea_rbp
.Lce_sl_store:
    mov edi, ebx
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_store_rsi
    jmp .Lce_sl_next
.Lce_sl_agg:
    # mov rsi, rax (48 89 C6); lea rdi, [rbp + temp + foff]; rep movsb
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    test r13d, r13d; jnz .Lce_sl_agg_local
    xor edi, edi; call cg_load_var_rax
    mov edi, dword ptr [r15 + NODE_OFF_EXTRA]; call cg_emit_add_rax_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    jmp .Lce_sl_copy
.Lce_sl_agg_local:
    mov esi, r13d
    add esi, dword ptr [r15 + NODE_OFF_EXTRA]
    mov edi, 7                              # rdi = dst field addr
    call cg_emit_lea_rbp
.Lce_sl_copy:
    mov edi, ebx
    call ty_exact_size
    mov edi, eax
    call cg_emit_rep_movsb
.Lce_sl_next:
    movsxd r14, dword ptr [r15 + NODE_OFF_NEXT]
    jmp .Lce_sl_loop
.Lce_sl_done:
    test r13d, r13d; jnz 1f
    xor edi, edi; call cg_load_var_rax
    jmp .Lce_ret
1:
    xor edi, edi
    mov esi, r13d
    call cg_emit_lea_rbp                    # return &temp_slot in rax
    jmp .Lce_ret

.Lce_field:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = struct ptr
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]
    call cg_emit_add_rax_imm32              # rax = &struct.field
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lce_ret                            # nested aggregate: return pointer in rax
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    cmp edi, TY_ENUM_BASE
    jb 1f
    mov edi, TY_I64
1:  call cg_emit_load_rsi
    jmp .Lce_ret

.Lce_null:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    # xor eax, eax (31 C0); mov [rbp+off], rax; mov [rbp+off+8], rax
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_opt_wrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    mov ebx, eax
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jnz .Lce_ow_agg
    # Store scalar/unit-enum value at [rbp + r13d + 8], tag 1 at [rbp + r13d]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    jmp .Lce_ow_tag
.Lce_ow_agg:
    # mov rsi, rax (48 89 C6); lea rdi, [rbp + r13d + 8]; rep movsb(ty_exact_size(inner))
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 7
    lea esi, [r13d + 8]
    call cg_emit_lea_rbp
    mov edi, ebx
    call ty_exact_size
    mov edi, eax
    call cg_emit_rep_movsb
.Lce_ow_tag:
    mov edi, 1; call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_opt_unwrap:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_var_type
    mov edi, eax
    call ty_agg_size
    test eax, eax
    jz 1f
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
1:  mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_load_var_rax
2:  mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 3f
    # Scalar/unit-enum inner: mov rax, qword ptr [rax + 8] (48 8B 40 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret
3:  # Aggregate inner (Struct/Enum/Fn): add rax, 8 (48 83 C0 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret

# --- Closure Construction (`NODE_CLOSURE`: 16B `{ fn_ptr, env_ptr }`) ---
.Lce_closure:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov r13d, eax                           # negative [rbp + r13d] offset of 16B closure slot
    # lea rax, [rip + target_fn] (PATCH_CALL_FN)
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, dword ptr [r12 + NODE_OFF_SYM]
    xor ecx, ecx
    call patch_add
    # mov qword ptr [rbp + r13d], rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32

    mov r14d, dword ptr [r12 + NODE_OFF_AUX]
    test r14d, r14d
    jnz .Lce_cl_capturing
    # Non-capturing: mov qword ptr [rbp + r13d + 8], 0
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    xor edi, edi; call emit_u32
    jmp .Lce_cl_ret

.Lce_cl_capturing:
    dec r14d
    imul r15, r14, CAP_ENTRY_SIZE
    lea rax, [rip + g_captures]
    add r15, rax                            # r15 = CapEntry ptr
    # Allocate immutable capture env on heap via HELPER_STR_ALLOC(env_bytes)
    mov edi, 0xBF; call emit_u8             # mov edi, imm32
    mov edi, dword ptr [r15 + 4]; call emit_u32
    mov edi, HELPER_STR_ALLOC
    xor esi, esi
    call emit_call_helper                   # rax = env_ptr
    # mov qword ptr [rbp + r13d + 8], rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32

    # Snapshot every captured outer variable into [env + off]
    xor ebx, ebx
.Lce_cl_loop:
    cmp ebx, dword ptr [r15 + 0]
    jae .Lce_cl_ret
    mov edi, dword ptr [r15 + 48 + rbx * 4] # cap_ty
    call ty_agg_size
    test eax, eax
    jnz .Lce_cl_agg
    # 8-byte scalar / float / bool / str / unit-enum capture
    mov edi, dword ptr [r15 + 16 + rbx * 4] # outer var_id
    call cg_load_var_rax
    # mov rcx, qword ptr [rbp + r13d + 8]
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x8D; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    # mov qword ptr [rcx + env_off], rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x81; call emit_u8
    mov edi, dword ptr [r15 + 80 + rbx * 4]; call emit_u32
    jmp .Lce_cl_next
.Lce_cl_agg:
    push rax                                # save agg_sz
    mov edi, dword ptr [r15 + 16 + rbx * 4] # outer var_id
    push rdi
    call cg_var_type
    pop rdi
    test eax, VMETA_BYREF
    jz 1f
    call cg_load_var_rax                    # rax = byref ptr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax
    jmp 2f
1:  call cg_get_var_loc
    mov esi, eax
    mov edi, 6                              # rsi = lea [rbp + loc]
    call cg_emit_lea_rbp
2:  # mov rdi, qword ptr [rbp + r13d + 8]
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xBD; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    mov eax, dword ptr [r15 + 80 + rbx * 4] # env_off
    test eax, eax
    jz 3f
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC7; call emit_u8 # add rdi, imm32
    pop rdi; call emit_u32
3:  pop rdi                                 # agg_sz
    call cg_emit_rep_movsb
.Lce_cl_next:
    inc ebx
    jmp .Lce_cl_loop

.Lce_cl_ret:
    xor edi, edi
    mov esi, r13d
    call cg_emit_lea_rbp                    # rax = &{fn_ptr, env_ptr}
    jmp .Lce_ret

# --- Captured Variable Load inside Lambda (`NODE_CAP_LOAD`) ---
.Lce_cap_load:
    mov edi, dword ptr [r12 + NODE_OFF_SYM] # __env var_id (0 or 1 if sret)
    call cg_load_var_rax                    # rax = env_ptr
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz .Lce_cap_agg
    # Scalar / float / str: mov rax, qword ptr [rax + env_off]
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x80; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_EXTRA]; call emit_u32
    jmp .Lce_ret
.Lce_cap_agg:
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    test eax, eax
    jz .Lce_ret
    mov edi, eax
    call cg_emit_add_rax_imm32
    jmp .Lce_ret

# --- Indirect Closure Call (`NODE_CALL_IND`) ---
.Lce_call_ind:
    # Free previous temp Vec/SB/Map/Set slot if returning an owned container
    mov eax, dword ptr [r12 + NODE_OFF_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
1:  # Evaluate callee -> rax = &{fn_ptr, env_ptr}
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # push qword ptr [rax] (fn_ptr); mov rcx, qword ptr [rax + 8] (env_ptr)
    mov edi, 0xFF; call emit_u8; mov edi, 0x30; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x48; call emit_u8; mov edi, 0x08; call emit_u8
    xor r14d, r14d                          # pushed ABI arg count
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jz 2f
    # Aggregate return: push &sret_temp as ABI arg 0 (does not clobber rcx)
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    mov edi, 0x50; call emit_u8             # push rax (&sret)
    inc r14d
2:  # Push env_ptr (rcx) as next ABI arg
    mov edi, 0x51; call emit_u8             # push rcx (env_ptr)
    inc r14d
    # Evaluate & push user args left-to-right
    mov r13, qword ptr [r12 + NODE_OFF_B]
3:  cmp r13, -1
    je 4f
    mov rdi, r13
    call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax
    inc r14d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp 3b
4:  # Pop ABI regs in reverse order: r14d-1 down to 0
    dec r14d
5:  cmp r14d, 0
    jl 6f
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    call emit_pop_hw
    dec r14d
    jmp 5b
6:  # pop r11 (41 5B); call r11 (41 FF D3)
    mov edi, 0x41; call emit_u8; mov edi, 0x5B; call emit_u8
    call .Lcc_obj_frame
    mov edi, 0x41; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xD3; call emit_u8
    jmp .Lcc_obj_return

.Lce_coalesce:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = opt_ptr
    # cmp qword ptr [rax], 0 (48 83 38 00); je .fallback (0F 84 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Present path: if result is T? (chaining), keep opt_ptr; else agg -> +8, scalar -> [rax + 8]
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_opt_inner
    test eax, eax
    jnz 2f
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 15f
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    jmp 2f
15: mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8; mov edi, 0x08; call emit_u8
2:  # jmp .done (E9 <rel32>)
    mov edi, 0xE9; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Patch je -> .fallback
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r13; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r13], eax
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_emit_expr
    # Patch jmp -> .done
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r14; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r14], eax
    mov qword ptr [rip + cg_rax_end], -1
    jmp .Lce_ret

.Lce_res_ctor:
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call cg_get_var_loc
    mov r13d, eax                           # temp_off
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
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, r15d
    call ty_agg_size
    test eax, eax
    jnz 2f
    # Scalar payload at [rbp + r13d + 8]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    jmp 3f
2:  # Aggregate payload copied into [rbp + r13d + 8]
    push rax                                # agg_size
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    lea esi, [r13d + 8]; mov edi, 7; call cg_emit_lea_rbp
    pop rdi
    call cg_emit_rep_movsq
3:  mov edi, r14d; call emit_load_imm_rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lce_try_op:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr                       # rax = res_ptr
    # cmp qword ptr [rax], 0 (48 83 38 00); je .ok (0F 84 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]   # je_off
    xor edi, edi; call emit_u32

    # --- Err path (rax holds res_ptr) ---
    mov r14d, dword ptr [r12 + NODE_OFF_AUX] # err_ty
    cmp dword ptr [r12 + NODE_OFF_SYM], 0
    jne .Lce_to_catch

    # Propagate via enclosing function's hidden sret_ptr (var_id 0)
    # mov rsi, rax (48 89 C6)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    xor edi, edi; call cg_load_var_rax
    # mov rdi, rax (48 89 C7); mov qword ptr [rdi], 1 (48 C7 07 01 00 00 00)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0x07; call emit_u8
    mov edi, 1; call emit_u32
    # add rsi, 8 (48 83 C6 08); add rdi, 8 (48 83 C7 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC6; call emit_u8; mov edi, 8; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 8; call emit_u8
    mov edi, r14d; call ty_agg_size
    test eax, eax
    jnz 1f
    # mov rcx, [rsi] (48 8B 0E); mov [rdi], rcx (48 89 0F)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x0E; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x0F; call emit_u8
    jmp 2f
1:  mov edi, eax; call cg_emit_rep_movsq
2:  xor edi, edi; call cg_load_var_rax
    call cg_emit_deferred_return
    call cg_emit_epilogue
    jmp .Lce_to_ok

.Lce_to_catch:
    mov r15, qword ptr [rip + cg_try_frame]
    mov ebx, dword ptr [r15 + 8]            # catch err_var_id (-1 if _)
    cmp ebx, -1
    je .Lce_to_jmp
    mov edi, r14d; call ty_agg_size
    test eax, eax
    jnz 3f
    mov edi, ebx; call cg_get_var_loc
    cmp eax, -0x1000000
    je .Lce_to_jmp
    # mov rax, [rax + 8] (48 8B 40 08); store into catch err_var
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, ebx; call cg_store_var_rax
    jmp .Lce_to_jmp
3:  push rax                                # agg_size
    # lea rsi, [rax + 8] (48 8D 70 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8
    mov edi, 0x70; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, ebx; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    pop rdi; call cg_emit_rep_movsq
.Lce_to_jmp:
    mov rsi, r15
    mov edi, DEFER_EXIT_CATCH
    call cg_emit_deferred
    # Chain unresolved jumps through their rel32 fields until catch is emitted.
    mov edi, 0xE9; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov edi, dword ptr [r15 + 24]
    mov dword ptr [r15 + 24], eax
    call emit_u32

.Lce_to_ok:
    # Patch je -> .ok (rax still holds res_ptr)
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r13; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r13], eax
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call ty_agg_size
    test eax, eax
    jnz 5f
    # mov rax, qword ptr [rax + 8] (48 8B 40 08)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret
5:  # add rax, 8 (48 83 C0 08) -> pointer to ok aggregate payload
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0; call emit_u8; mov edi, 0x08; call emit_u8
    jmp .Lce_ret

.Lce_unary:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_BANG
    je .Lce_un_bang
    cmp dword ptr [r12 + NODE_OFF_EXTRA], TOK_TILDE
    je .Lce_un_not
    mov ecx, dword ptr [r12 + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je .Lce_un_neg_f64
    cmp ecx, TY_F32; je .Lce_un_neg_f32
    # neg rax, then overflow check (-i64.MIN, -i8(-128), ...)
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xD8; call emit_u8
    mov rdi, r12
    call cg_set_loc
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    xor esi, esi
    call cg_emit_arith_check
    jmp .Lce_ret
.Lce_un_neg_f64:
    # btc rax, 63 (48 0F BA F8 3F) - flips IEEE-754 sign bit
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xBA; call emit_u8; mov edi, 0xF8; call emit_u8; mov edi, 0x3F; call emit_u8
    jmp .Lce_ret
.Lce_un_neg_f32:
    # xor eax, 0x80000000 (35 00 00 00 80)
    mov edi, 0x35; call emit_u8; mov edi, 0x80000000; call emit_u32
    jmp .Lce_ret
.Lce_un_not:
    mov edi, 0x48; call emit_u8
    mov edi, 0xF7; call emit_u8
    mov edi, 0xD0; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_TYPE]
    call cg_emit_wrap
    jmp .Lce_ret
.Lce_un_bang:
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x94; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

# --- Binary Expressions ---
# r15d = operand type (set by sema). Signed i64 and narrow types use the fast paths below,
# u64 and the newer operators use the generic path. Every arithmetic result is checked.
.Lce_binary:
    mov ebx, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]   # lhs idx
    mov r14, qword ptr [r12 + NODE_OFF_B]   # rhs idx
    mov r15d, dword ptr [r12 + NODE_OFF_AUX]

    cmp ebx, TOK_AND
    je .Lsc_and
    cmp ebx, TOK_OR
    je .Lsc_or
    cmp r15d, TY_NULL; je .Lb_null_cmp
    cmp r15d, TY_STR;  je .Lb_str_op
    cmp r15d, TY_F32
    je .Lb_fp_tree
    cmp r15d, TY_F64
    jne .Lb_int_tree
.Lb_fp_tree:
    mov rdi, r12
    xor esi, esi
    xor edx, edx
    call cg_fp_tree
    test eax, eax
    jz .Lb_general
    mov rdi, r12
    xor esi, esi
    mov edx, 1
    call cg_fp_tree
    lea rdi, [rip + .Lmb_f64_out]
    mov esi, 5
    cmp r15d, TY_F64
    je 1f
    lea rdi, [rip + .Lmb_f32_out]
    mov esi, 4
1:  call emit_bytes
    jmp .Lce_ret
.Lb_int_tree:
    # Zero-push fast paths for bitwise, shift, and wrapping ops
    cmp ebx, TOK_AMP
    jb .Lb_not_bw
    cmp r15d, TY_I64; je .Lb_try_bw
    cmp r15d, TY_U64; je .Lb_try_bw
    # Bitwise &, |, ^ never overflow/wrap for narrow integer types (i8..u32)
    cmp r15d, TY_I8;  jb .Lb_general
    cmp r15d, TY_U32; ja .Lb_general
    cmp ebx, TOK_AMP;   je .Lb_bw_ok
    cmp ebx, TOK_PIPE;  je .Lb_bw_ok
    cmp ebx, TOK_CARET; je .Lb_bw_ok
    jmp .Lb_general
.Lb_try_bw:
    cmp ebx, TOK_AMP;        je .Lb_bw_ok
    cmp ebx, TOK_PIPE;       je .Lb_bw_ok
    cmp ebx, TOK_CARET;      je .Lb_bw_ok
    cmp ebx, TOK_SHL;        je .Lb_bw_shift
    cmp ebx, TOK_SHR;        je .Lb_bw_shift
    cmp ebx, TOK_PLUS_WRAP;  je .Lb_bw_ok
    cmp ebx, TOK_MINUS_WRAP; je .Lb_bw_ok
    cmp ebx, TOK_STAR_WRAP;  je .Lb_bw_ok
    jmp .Lb_general
.Lb_bw_shift:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne .Lb_general
    mov r14, qword ptr [rax + NODE_OFF_A]
    cmp r14, 63; ja .Lb_general_reload      # negative or >= 64 -> fall back to runtime trap
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    mov edi, 0x48; call emit_u8
    cmp r14, 1; jne 1f
    mov edi, 0xD1; call emit_u8
    jmp 2f
1:  mov edi, 0xC1; call emit_u8
2:  mov edi, 0xE0                           # shl rax, imm
    cmp ebx, TOK_SHL; je 3f
    mov edi, 0xE8                           # shr rax, imm (u64 logical)
    cmp r15d, TY_U64; je 3f
    mov edi, 0xF8                           # sar rax, imm (i64 arithmetic)
3:  call emit_u8
    cmp r14, 1; je .Lce_ret
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
.Lb_bw_ok:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; je .Lb_bw_const
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; je .Lb_bw_reg
    # Commutative: `reg_lhs (+%, *%, &, |, ^) complex_rhs` -> eval rhs then op rax, reg_lhs
    cmp ebx, TOK_MINUS_WRAP; je .Lb_general
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl .Lb_general
    xchg r13, r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
.Lb_bw_reg:
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    cmp eax, 0; jl .Lb_general
    mov r14d, eax                           # rhs reg_id
    mov rdi, r13; call cg_emit_expr         # lhs in RAX
    cmp ebx, TOK_STAR_WRAP; je .Lb_bw_reg_mul
    mov edi, 0x03                           # add rax, r_rhs
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0x2B                           # sub rax, r_rhs
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0x23                           # and rax, r_rhs
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0x0B                           # or rax, r_rhs
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0x33                           # xor rax, r_rhs
1:  mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    jmp .Lce_ret
.Lb_bw_reg_mul:
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + r14]; or edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xAF; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lb_bw_const:
    mov r14, qword ptr [rax + NODE_OFF_A]   # constant value c (any 64-bit imm)
    mov rdi, r13; call cg_emit_expr         # lhs in RAX
    # A 32-bit AND zeroes the high half, exactly matching a u32 mask.
    cmp ebx, TOK_AMP; jne 2f
    mov eax, r14d
    cmp rax, r14; jne 2f
    cmp eax, 127; ja 3f
    mov edi, 0x83; call emit_u8
    mov edi, 0xE0; call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
3:  mov edi, 0x25; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
2:
    # Fits signed imm32?
    movsxd rax, r14d; cmp rax, r14; jne .Lb_bw_imm64
    cmp ebx, TOK_STAR_WRAP; je .Lb_bw_mul32
    movsx rax, r14b; cmp rax, r14; jne .Lb_bw_imm32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0xC0                           # add rax, imm8
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0xE8                           # sub rax, imm8
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0xE0                           # and rax, imm8
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0xC8                           # or rax, imm8
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0xF0                           # xor rax, imm8
1:  call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lce_ret
.Lb_bw_imm32:
    mov edi, 0x48; call emit_u8
    mov edi, 0x05                           # add rax, imm32
    cmp ebx, TOK_PLUS_WRAP;  je 1f
    mov edi, 0x2D                           # sub rax, imm32
    cmp ebx, TOK_MINUS_WRAP; je 1f
    mov edi, 0x25                           # and rax, imm32
    cmp ebx, TOK_AMP;        je 1f
    mov edi, 0x0D                           # or rax, imm32
    cmp ebx, TOK_PIPE;       je 1f
    mov edi, 0x35                           # xor rax, imm32
1:  call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
.Lb_bw_mul32:
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lce_ret
.Lb_bw_imm64:
    # Full 64-bit constant: movabs rcx, imm64 (48 B9 <imm64>) + 1-insn op rax, rcx (no push/pop)
    mov edi, 0x48; call emit_u8; mov edi, 0xB9; call emit_u8
    mov rdi, r14; call emit_u64
    cmp ebx, TOK_STAR_WRAP; je 10f
    mov edi, 0x48; call emit_u8
    mov edi, 0x01                           # add rax, rcx
    cmp ebx, TOK_PLUS_WRAP;  je 11f
    mov edi, 0x29                           # sub rax, rcx
    cmp ebx, TOK_MINUS_WRAP; je 11f
    mov edi, 0x21                           # and rax, rcx
    cmp ebx, TOK_AMP;        je 11f
    mov edi, 0x09                           # or rax, rcx
    cmp ebx, TOK_PIPE;       je 11f
    mov edi, 0x31                           # xor rax, rcx
11: call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lce_ret
10: mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8; mov edi, 0xC1; call emit_u8
    jmp .Lce_ret

.Lb_not_bw:
    cmp r15d, TY_U64
    je .Lb_general

    # -1 - x is ~x for every signed i64, including both endpoints.
    cmp ebx, TOK_MINUS; jne 1f
    cmp r15d, TY_I64; jne 1f
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 1f
    cmp qword ptr [rax + NODE_OFF_A], -1; jne 1f
    mov rdi, r14; call cg_emit_expr
    jmp .Lce_un_not
1:
    # Exact midpoint fusion: `a + (b - a) / 2` when `0 <= a <= b` -> `lea rax, [r_a + r_b]; shr rax, 1`
    cmp ebx, TOK_PLUS; jne .Lb_nb_after_mid
    cmp r15d, TY_I64; jne .Lb_nb_after_mid
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 10f
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; je 11f
10: xchg rax, rcx
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_BINARY; jne .Lb_nb_after_mid
11: cmp dword ptr [rcx + NODE_OFF_EXTRA], TOK_SLASH; jne .Lb_nb_after_mid
    cmp dword ptr [rcx + NODE_OFF_AUX], TY_I64; jne .Lb_nb_after_mid
    mov rdx, qword ptr [rcx + NODE_OFF_B]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_INT; jne .Lb_nb_after_mid
    cmp qword ptr [rdx + NODE_OFF_A], 2; jne .Lb_nb_after_mid
    mov rdx, qword ptr [rcx + NODE_OFF_A]; shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_BINARY; jne .Lb_nb_after_mid
    cmp dword ptr [rdx + NODE_OFF_EXTRA], TOK_MINUS; jne .Lb_nb_after_mid
    mov r8, qword ptr [rdx + NODE_OFF_A]; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [rdx + NODE_OFF_B]; shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r8 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_after_mid
    mov ecx, dword ptr [rax + NODE_OFF_SYM] # a
    cmp ecx, dword ptr [r9 + NODE_OFF_SYM]; jne .Lb_nb_after_mid
    cmp rcx, qword ptr [rip + cg_rel_le_a]; jne .Lb_nb_after_mid
    mov edx, dword ptr [r8 + NODE_OFF_SYM]  # b
    cmp rdx, qword ptr [rip + cg_rel_le_b]; jne .Lb_nb_after_mid
    # Verify a >= 0 from known range facts (0 <= a <= b <= i64.MAX => (a+b) >>> 1 is exact)
    mov r10, qword ptr [rip + cg_fact_lo]
    cmp qword ptr [r10 + rcx * 8], 0; jl .Lb_nb_after_mid
    push rdx
    mov edi, ecx; call cg_get_var_loc
    pop rdx
    cmp eax, 0; jl .Lb_nb_after_mid
    push rax
    mov edi, edx; call cg_get_var_loc
    pop rcx
    cmp eax, 0; jl .Lb_nb_after_mid
    lea r10, [rip + .Lreg_hw]
    movzx edi, byte ptr [r10 + rcx]         # hw(a)
    movzx esi, byte ptr [r10 + rax]         # hw(b)
    call emit_lea_sum_rax                   # lea rax, [r_a + r_b]
    mov edi, 0x48; call emit_u8; mov edi, 0xD1; call emit_u8; mov edi, 0xE8; call emit_u8 # shr rax, 1
    jmp .Lce_ret

.Lb_nb_after_mid:
    # 1-instruction `lea rax, [r1 + r2]` for non-overflowing reg + reg
    cmp ebx, TOK_PLUS; jne .Lb_nb_std
    cmp r15d, TY_I64; jne .Lb_nb_std
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_std
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_nb_std
    push rax; push rcx
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    pop rcx; pop r8
    cmp eax, 0; jl .Lb_nb_std
    push rax
    mov edi, dword ptr [rcx + NODE_OFF_SYM]; call cg_get_var_loc
    pop r8
    cmp eax, 0; jl .Lb_nb_std
    push r8; push rax
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 12f
    mov rdi, r12; call cg_bin_range
    test eax, eax; jnz 12f
    add rsp, 16
    jmp .Lb_nb_std
12: pop rsi; pop rdi
    lea r10, [rip + .Lreg_hw]
    movzx edi, byte ptr [r10 + rdi]
    movzx esi, byte ptr [r10 + rsi]
    call emit_lea_sum_rax
    jmp .Lce_ret

.Lb_nb_std:
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    je .Lb_rhs_const
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    je .Lb_chk_rhs_reg
    # Commutative fast path: `local_lhs (+ or *) complex_rhs` -> eval complex_rhs then op rax, local_lhs
    cmp ebx, TOK_PLUS
    je 1f
    cmp ebx, TOK_STAR
    jne .Lb_general
1:  mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lb_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jge 2f
    cmp r15d, TY_I64
    jne .Lb_general
    mov rdi, r14; call cg_node_has_call
    test eax, eax
    jnz .Lb_general
2:  xchg r13, r14
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    jmp .Lb_chk_rhs_reg

# --- Short-circuit `&&` / `||` (rhs is evaluated only when needed) ---
.Lsc_and:
    mov rdi, r13; call cg_emit_expr
    # test rax, rax; jz .end  (rax is already 0 on that path)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    push qword ptr [rip + cg_fact_n]
    mov rdi, r14; call cg_emit_expr
    pop rdi; call cg_fact_undo
    # test rax, rax; setne al; movzx rax, al
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x95; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lsc_patch

.Lsc_or:
    mov rdi, r13; call cg_emit_expr
    # test rax, rax; jnz .true  (flags carry ZF=0 into setne)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    push qword ptr [rip + cg_fact_n]
    mov rdi, r14; call cg_emit_expr
    pop rdi; call cg_fact_undo
    call cg_bchk_clear
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    # .true: patch jnz here, then normalize to 0/1
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    mov edi, 0x0F; call emit_u8; mov edi, 0x95; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lsc_patch:
    call cg_bchk_clear
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]
    sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    jmp .Lce_ret

# --- Constant RHS Fast Paths ---
.Lb_rhs_const:
    mov r14, qword ptr [rax + NODE_OFF_A]   # constant value c

    cmp ebx, TOK_PLUS;    je .Lbc_add
    cmp ebx, TOK_MINUS;   je .Lbc_sub
    cmp ebx, TOK_STAR;    je .Lbc_mul
    cmp ebx, TOK_SLASH;   je .Lbc_div
    cmp ebx, TOK_PERCENT; je .Lbc_mod
    jmp .Lb_general_reload

.Lbc_add:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rsi, r14
    call cg_try_lea
    test eax, eax; jnz .Lce_ret
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    # 32-bit `add eax, imm; jc trap` for checked u32 (2 insns vs 4 insns!)
    cmp r15d, TY_U32; jne 1f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    test r14, r14; js 1f
    movsx rax, r14b; cmp rax, r14; jne 2f
    mov edi, 0x83; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u8
    jmp 3f
2:  mov edi, 0x05; call emit_u8; mov edi, r14d; call emit_u32
3:  mov rdi, r12; call cg_set_loc
    mov edi, 0x73; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    jmp .Lce_ret
1:  movsx rax, r14b; cmp rax, r14; jne .Lbc_add32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u8; jmp .Lbc_addsub_chk
.Lbc_add32:
    mov edi, 0x48; call emit_u8; mov edi, 0x05; call emit_u8
    mov edi, r14d; call emit_u32
.Lbc_addsub_chk:
    BIN_CHECK 0
    jmp .Lce_ret

.Lbc_sub:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rsi, r14
    neg rsi
    call cg_try_lea
    test eax, eax; jnz .Lce_ret
    mov rdi, r13; call cg_emit_expr
    test r14, r14; jz .Lce_ret
    movsx rax, r14b; cmp rax, r14; jne .Lbc_sub32
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xE8; call emit_u8
    mov edi, r14d; call emit_u8; jmp .Lbc_addsub_chk
.Lbc_sub32:
    mov edi, 0x48; call emit_u8; mov edi, 0x2D; call emit_u8
    mov edi, r14d; call emit_u32
    jmp .Lbc_addsub_chk

.Lbc_mul:
    movsxd rax, r14d; cmp rax, r14; jne .Lb_general_reload
    mov rdi, r13; call cg_emit_expr
    cmp r14, 0; je .Lbc_m0
    cmp r14, 1; je .Lce_ret
    cmp r15d, TY_I64; jne .Lbc_m_narrow
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lbc_m_narrow
    mov rdi, r12; call cg_bin_range
    test eax, eax; jnz .Lbc_m_narrow       # proven in range: any form works, no check
    cmp r14, 2; je .Lbc_m2                  # add rax, rax sets an exact overflow flag
    mov rdi, r14; call cg_mul_form
    test eax, eax; jz .Lbc_m_imm
    push rax
    push rax
    call cg_mul_bound_check
    test eax, eax; jnz 3f
    add rsp, 16
    jmp .Lbc_m_imm                          # single `imul rax, rax, c; jo` instead of duplicate imul+lea
3:  pop rdi
    pop rax
    call cg_emit_mul_form
    jmp .Lce_ret
.Lbc_m_narrow:
    # The exact product fits in 64 bits (narrow types) or is proven in range, so cheaper forms work
    cmp r14, 2; je .Lbc_m2
    mov rdi, r14; call cg_mul_form
    test eax, eax; jz .Lbc_m_imm
    mov edi, eax
    call cg_emit_mul_form
    jmp .Lbc_m_chk
.Lbc_m0:
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8; jmp .Lce_ret
.Lbc_m2:
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lbc_m_chk
.Lbc_m_imm:
    movsx rax, r14b
    cmp rax, r14; jne 1f
    mov edi, 0xC06B48; mov eax, r14d
    shl eax, 24; or edi, eax; call emit_u32 # imul rax, rax, signed imm8
    jmp .Lbc_m_chk
1:
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, r14d; call emit_u32
.Lbc_m_chk:
    BIN_CHECK 1
    jmp .Lce_ret

.Lbc_div:
    cmp r14, 1; jl .Lb_general_reload
    je .Lbc_div1
    mov rdi, r13; call cg_emit_expr
    lea rax, [r14 - 1]; test rax, r14; jnz .Lbc_div_magic
    mov rdi, r13; call cg_expr_range
    test rax, rax; jns .Lbc_div_shift
    cmp r14, 2; je .Lbc_div2
    # Power-of-2 signed div: (r14 & (r14-1)) == 0
    bsf rcx, r14
    mov eax, 64; sub eax, ecx               # 64 - k
    push rcx
    push rax
    # cqo (48 99); shr rdx, 64-k (48 C1 EA <64-k>); add rax, rdx (48 01 D0); sar rax, k (48 C1 F8 <k>)
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xEA; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xF8; call emit_u8
    pop rdi; call emit_u8
    jmp .Lce_ret
.Lbc_div1:
    mov rdi, r13; call cg_emit_expr; jmp .Lce_ret
.Lbc_div2:
.Lbc_mod2:
    # cqo; sub rax, rdx biases a negative dividend by one for truncation.
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD0; call emit_u8
    cmp ebx, TOK_SLASH; jne 1f
    # sar rax, 1
    mov edi, 0x48; call emit_u8; mov edi, 0xD1; call emit_u8; mov edi, 0xF8; call emit_u8
    jmp .Lce_ret
1:  # and eax, 1; add rax, rdx undoes the bias for signed remainder.
    mov edi, 0x83; call emit_u8; mov edi, 0xE0; call emit_u8; mov edi, 0x01; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8
    jmp .Lce_ret
.Lbc_div_shift:
    # Nonnegative dividend: a plain arithmetic shift, no rounding fixup
    bsf rcx, r14
    push rcx
    mov edi, 0x48; call emit_u8
    pop rcx
    cmp ecx, 1; je 1f
    push rcx
    mov edi, 0xC1; call emit_u8; mov edi, 0xF8; call emit_u8
    pop rdi; call emit_u8
    jmp .Lce_ret
1:  mov edi, 0xD1; call emit_u8; mov edi, 0xF8; call emit_u8
    jmp .Lce_ret
.Lbc_div_magic:
    mov rdi, r13; call cg_expr_range
    mov rcx, rdx
    xor edx, edx
    test rax, rax
    setns dl                                # nonnegative dividend: no sign fixup
    mov rdi, r14
    xor esi, esi                            # is_mod = 0
    call cg_emit_magic_divmod
    jmp .Lce_ret

.Lbc_mod:
    cmp r14, 1; jl .Lb_general_reload
    je .Lbc_mod1
    call cg_try_affine_remainder
    test eax, eax; jnz .Lce_ret
    mov rdi, r13; call cg_emit_expr
    # Power-of-2 check: if power of 2 and (c-1) fits imm32 (up to 2^31 = 0x80000000), fast bitmask
    lea rax, [r14 - 1]; test rax, r14; jnz .Lbc_mod_magic
    mov eax, 0x80000000
    cmp r14, rax; ja .Lbc_mod_magic
    mov rdi, r13; call cg_expr_range
    test rax, rax; jns .Lbc_mod_mask
    cmp r14, 2; je .Lbc_mod2
    bsf rcx, r14
    mov eax, 64; sub eax, ecx
    push rax
    # cqo; shr rdx, 64-k; add rax, rdx; and rax, c-1 (48 25 <imm32>); sub rax, rdx
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xC1; call emit_u8; mov edi, 0xEA; call emit_u8
    pop rdi; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x01; call emit_u8; mov edi, 0xD0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x25; call emit_u8
    lea edi, [r14d - 1]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x29; call emit_u8; mov edi, 0xD0; call emit_u8
    jmp .Lce_ret
.Lbc_mod1:
    mov rdi, r13
    call cg_emit_expr                       # Even x % 1 must evaluate x and its traps.
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8; jmp .Lce_ret
.Lbc_mod_mask:
    # Nonnegative dividend: and eax, c-1 (zero-extends; the mask is below 2^30)
    cmp r14, 0x80; ja 1f
    mov edi, 0x83; call emit_u8; mov edi, 0xE0; call emit_u8
    lea edi, [r14d - 1]; call emit_u8
    jmp .Lce_ret
1:  mov edi, 0x25; call emit_u8
    lea edi, [r14d - 1]; call emit_u32
    jmp .Lce_ret
.Lbc_mod_magic:
    mov rdi, r13; call cg_expr_range
    mov rcx, rdx
    xor edx, edx
    test rax, rax
    setns dl                                # nonnegative dividend: no sign fixup
    mov rdi, r14
    mov esi, 1                              # is_mod = 1
    call cg_emit_magic_divmod
    jmp .Lce_ret

# --- Direct Register RHS Fast Path (Zero push/pop) ---
.Lb_chk_rhs_reg:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lbr_frame

    mov r14d, eax                           # r_rhs hardware reg_id
    mov rdi, r13
    call cg_emit_expr                       # lhs in RAX

    cmp ebx, TOK_PLUS;    je .Lbr_add
    cmp ebx, TOK_MINUS;   je .Lbr_sub
    cmp ebx, TOK_STAR;    je .Lbr_mul
    cmp ebx, TOK_SLASH;   je .Lbr_div
    cmp ebx, TOK_PERCENT; je .Lbr_div
    # Comparisons against r_rhs
    mov edi, 0x3B; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    jmp .Lb_cmp_select

.Lbr_frame:
    # Read a spilled i64 directly. Keep evaluation order when the left
    # expression mutates an address-taken right operand.
    cmp r15d, TY_I64; jne .Lb_general
    cmp ebx, TOK_PLUS; je 1f
    cmp ebx, TOK_MINUS; je 1f
    cmp ebx, TOK_STAR; jne .Lb_general
1:  mov r14d, eax
    mov rdi, r13; call cg_emit_expr
    cmp ebx, TOK_STAR; je 2f
    mov edi, 0x03
    cmp ebx, TOK_PLUS; je 3f
    mov edi, 0x2B
3:  xor esi, esi
    mov edx, r14d
    call emit_frame_op
    BIN_CHECK 0
    jmp .Lce_ret
2:  mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0xAF; call emit_u8
    mov edi, 0x85
    mov esi, r14d
    call emit_frame_disp
    BIN_CHECK 1
    jmp .Lce_ret

.Lbr_add:
    mov edi, 0x03; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    BIN_CHECK 0
    jmp .Lce_ret
.Lbr_sub:
    mov edi, 0x2B; mov esi, r14d; xor edx, edx; call emit_rex_op_rm
    BIN_CHECK 0
    jmp .Lce_ret
.Lbr_mul:
    # 32-bit `mul r32; jc trap` for checked u32 (2 insns vs 4 insns, zero-extends eax -> rax!)
    cmp r15d, TY_U32; jne 1f
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + r14]
    test edi, edi; jz 2f
    or edi, 0x40; call emit_u8
2:  mov edi, 0xF7; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xE0; call emit_u8
    mov rdi, r12; call cg_set_loc
    mov edi, 0x73; mov esi, TRAP_OVERFLOW; call cg_emit_skip_trap
    jmp .Lce_ret
1:  # imul rax, r_rhs: REX(0x48|hi) 0F AF (0xC0|r3)
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + r14]; or edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xAF; call emit_u8
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xC0; call emit_u8
    BIN_CHECK 1
    jmp .Lce_ret
.Lbr_div:
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    test rax, rax; jg .Lbr_div_nz           # divisor proven nonzero
    test rdx, rdx; jl .Lbr_div_nz
    mov rdi, r12
    call cg_set_loc
    mov edi, r14d
    call emit_test_rr
    mov edi, 0x75
    mov esi, TRAP_DIV0
    call cg_emit_skip_trap
.Lbr_div_nz:
    # Unsigned narrow types (u8/u16/u32): both operands already fit u32 and zero was checked.
    # Emit direct 32-bit `xor edx, edx; div r32` (~12 cycles vs 40-90 cycles for 64-bit idiv!).
    cmp r15d, TY_U8; jb .Lbr_div_not_u32
    cmp r15d, TY_U32; ja .Lbr_div_not_u32
    mov edi, 0x31; call emit_u8
    mov edi, 0xD2; call emit_u8             # xor edx, edx
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r14]
    test edi, edi; jz 1f
    or edi, 0x40; call emit_u8              # REX.B only when r8d..r15d
1:  mov edi, 0xF7; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r14]; or edi, 0xF0; call emit_u8 # div r32
    cmp ebx, TOK_PERCENT
    jne .Lce_ret
    mov edi, 0x89; call emit_u8
    mov edi, 0xD0; call emit_u8             # mov eax, edx (zero-extends to rax)
    jmp .Lce_ret
.Lbr_div_not_u32:
    push -1                                 # optional narrow-path exit fixup
    # For hot signed division use the narrow unsigned instruction
    # when both operands fit u32. Zero was already checked above.
    cmp qword ptr [rip + cg_loop_depth], 0; je .Lbr_div_wide
    cmp r15d, TY_I64; jne .Lbr_div_wide
    # Products often exceed u32 and would pay for both paths.
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lbr_div_wide
    mov edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    mov edi, 0xC1; call emit_u8             # mov rcx, rax
    mov edi, 0x0B; mov esi, r14d; mov edx, 1; call emit_rex_op_rm
    mov edi, 0x20E9C148; call emit_u32      # shr rcx, 32
    mov edi, 0xD2310775; call emit_u32      # jnz wide / xor edx, edx
    lea rcx, [rip + .Lreg_hi]
    movzx edi, byte ptr [rcx + r14]
    or edi, 0x40; call emit_u8              # REX.B selects the high registers
    mov edi, 0xF7; call emit_u8
    lea rcx, [rip + .Lreg_r3]
    movzx edi, byte ptr [rcx + r14]; or edi, 0xF0; call emit_u8
    mov edi, 0xEB; call emit_u8
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rsp], rax
    xor edi, edi; call emit_u8
.Lbr_div_wide:
    cmp r15d, TY_I64; jne .Lbr_idiv
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 1f
    mov rdi, qword ptr [r12 + NODE_OFF_B]
    call cg_expr_range
    test rax, rax; jns .Lbr_idiv
    cmp rdx, -1; jl .Lbr_idiv
    mov rdi, r13
    call cg_expr_range
    mov rcx, 0x8000000000000000
    cmp rax, rcx; jne .Lbr_idiv
1:  mov rdi, r12; call cg_set_loc
    mov edi, ebx
    mov esi, r14d
    call cg_emit_div_minus_one
.Lbr_idiv:
    mov edi, 0x48; call emit_u8; mov edi, 0x99; call emit_u8   # cqo
    mov edi, 0xF7; mov esi, r14d; mov edx, 7; call emit_rex_op_rm # idiv r_rhs
    pop rcx
    cmp rcx, -1; je 2f
    call .Ldiv_patch_short
2:  cmp ebx, TOK_PERCENT
    je .Lbr_mod_res
    BIN_CHECK 2
    jmp .Lce_ret
.Lbr_mod_res:
    mov edi, 2
    call cg_rax_from_hw                     # mov rax, rdx
    jmp .Lce_ret

# --- General Binary Path: rax = lhs, rcx = rhs ---
.Lb_general_reload:
    mov r14, qword ptr [r12 + NODE_OFF_B]
.Lb_general:
    # Reg-LHS zero-push fast path: if LHS is a register-allocated local variable and
    # RHS is a complex call-free integer expression, evaluate RHS first to avoid push/pop!
    cmp r15d, TY_F32; je .Lb_gen_eval_lhs
    cmp r15d, TY_F64; je .Lb_gen_eval_lhs
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_eval_lhs
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; je .Lb_gen_eval_lhs
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; je .Lb_gen_eval_lhs
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl .Lb_gen_eval_lhs
    push rax                                # save lhs reg_id
    mov rdi, r14; call cg_node_has_call
    test eax, eax; jnz .Lb_gen_lhs_pop
    mov rdi, r14; call cg_emit_expr         # rhs in rax
    pop rsi                                 # lhs reg_id
    cmp ebx, TOK_EQ; jb 1f
    cmp ebx, TOK_GE; ja 1f
    # Comparison: `cmp r_lhs, rax` directly (2 instructions, 0 stack traffic!)
    push rsi
    mov rdi, r12; call cg_set_loc
    pop rsi
    mov edi, 0x39; xor edx, edx; call emit_rex_op_rm
    jmp .Lb_cmp_select
1:  # Arithmetic/div/mod/shift: `mov rcx, rax; mov rax, r_lhs`
    push rsi
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    pop rsi
    mov edi, 0x8B; xor edx, edx; call emit_rex_op_rm
    jmp .Lb_gen_ready
.Lb_gen_lhs_pop:
    pop rax
.Lb_gen_eval_lhs:
    mov rdi, r13; call cg_emit_expr
    # A scalar right operand can go straight to rcx after evaluating lhs.
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT; jne 3f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    mov edi, 1                              # mov rcx, imm
    call emit_mov_hw_imm
    jmp .Lb_gen_ready
3:  cmp dword ptr [rax + NODE_OFF_KIND], NODE_INDEX; je .Lb_gen_index
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_BINARY; je .Lb_gen_pair
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    cmp r15d, TY_I64; je 1f
    cmp r15d, TY_U64; jne .Lb_gen_push
1:  mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    test eax, eax; js 2f
    mov esi, eax; mov edi, 0x8B; mov edx, 1; call emit_rex_op_rm
    jmp .Lb_gen_ready
2:  mov edx, eax
    mov edi, 0x8B
    mov esi, 1
    call emit_frame_op
    jmp .Lb_gen_ready
.Lb_gen_index:
    cmp r15d, TY_I64; jne .Lb_gen_push
    cmp dword ptr [rax + NODE_OFF_AUX], TY_VEC_BASE + TY_I64
    je .Lb_gen_vec
    cmp byte ptr [rax + NODE_OFF_AUX], TY_ARRAY_BASE + TY_I64; jne .Lb_gen_push
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    mov rdi, rax; call cg_counter_in_bounds
    test eax, eax; jz .Lb_gen_push
    mov r14, rdi
    mov rcx, qword ptr [r14 + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rcx + NODE_OFF_SYM]; call cg_get_var_loc
    test eax, eax; js 1f
    mov esi, eax; mov edi, 0x8B; mov edx, 1; call emit_rex_op_rm
    jmp 2f
1:  push rax
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x8D; call emit_u8
    pop rdi; call emit_u32
2:  mov edi, 0xCD8C8B48; call emit_u32      # mov rcx, [rbp + rcx*8 + disp32]
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_get_var_loc
    mov edi, eax; call emit_u32
    jmp .Lb_gen_ready
.Lb_gen_vec:
    # The left operand stays in rax. A plain register index cannot call
    # out or change the vector. Keep the index and length in trap order.
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    cmp dword ptr [rcx + NODE_OFF_TYPE], TY_I64; jne .Lb_gen_push
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax; js .Lb_gen_push
    mov esi, eax; mov edi, 0x8B; mov edx, 2; call emit_rex_op_rm
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov edi, dword ptr [r14 + NODE_OFF_SYM]; call cg_emit_vec_ptr_rsi
    mov edi, 0x084E8B48; call emit_u32      # mov rcx, [rsi + 8]
    mov edi, 0x48; call emit_u8
    mov edi, 0x39; call emit_u8
    mov edi, 0xCA; call emit_u8             # cmp rdx, rcx
    mov rdi, r14; call cg_set_loc
    mov edi, 0x72; mov esi, TRAP_INDEX; call cg_emit_skip_trap
    mov edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    mov edi, 0x36; call emit_u8             # mov rsi, [rsi]
    mov edi, 0xD60C8B48; call emit_u32      # mov rcx, [rsi + rdx*8]
    jmp .Lb_gen_ready
.Lb_gen_pair:
    # Form a full-width RHS in rcx without spilling the LHS.
    cmp r15d, TY_I64; jne .Lb_gen_push
    cmp dword ptr [rax + NODE_OFF_AUX], TY_I64; jne .Lb_gen_push
    mov edx, dword ptr [rax + NODE_OFF_EXTRA]
    cmp edx, TOK_PLUS; je .Lb_gen_const
    cmp edx, TOK_MINUS; je .Lb_gen_const
    cmp edx, TOK_STAR; je .Lb_gen_const
    mov r8d, 0x33
    cmp edx, TOK_CARET; je 1f
    mov r8d, 0x23
    cmp edx, TOK_AMP; je 1f
    mov r8d, 0x0B
    cmp edx, TOK_PIPE; je 1f
    mov r8d, 0x03
    cmp edx, TOK_PLUS_WRAP; je 1f
    mov r8d, 0x2B
    cmp edx, TOK_MINUS_WRAP; jne .Lb_gen_push
1:  mov rdx, qword ptr [rax + NODE_OFF_B]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax; js .Lb_gen_push
    mov esi, eax
    mov edi, dword ptr [rdx + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax; js .Lb_gen_push
    push r8
    push rax
    mov edi, 0x8B; mov edx, 1; call emit_rex_op_rm
    pop rsi
    pop rdi
    mov edx, 1; call emit_rex_op_rm
    jmp .Lb_gen_ready
.Lb_gen_const:
    mov rcx, qword ptr [rax + NODE_OFF_B]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_INT; jne .Lb_gen_push
    test dword ptr [rcx + NODE_OFF_FLAGS], FLAG_LIT_BIG | FLAG_LIT_NEGBIG; jnz .Lb_gen_push
    mov rsi, qword ptr [rcx + NODE_OFF_A]
    cmp edx, TOK_STAR; je .Lb_gen_scale
    cmp edx, TOK_MINUS; jne 1f
    neg rsi
1:  push r12
    mov r12, rax
    call cg_lea_operand
    pop r12
    test eax, eax; jz .Lb_gen_2x_disp
    mov rdx, rsi
    mov esi, edi
    mov edi, 1
    call emit_lea_hw
    jmp .Lb_gen_ready
.Lb_gen_2x_disp:
    # Fast 1-instruction `lea rcx, [r_x + r_x + disp8]` for proven-safe `(2*x +/- c)` (e.g. `2*x - 39`)
    movsx rcx, sil
    cmp rcx, rsi; jne .Lb_gen_push
    mov r8, r14; shl r8, NODE_SHIFT; add r8, qword ptr [rip + g_nodes]
    mov r9, qword ptr [r8 + NODE_OFF_A]
    shl r9, NODE_SHIFT; add r9, qword ptr [rip + g_nodes]
    cmp dword ptr [r9 + NODE_OFF_KIND], NODE_BINARY; jne .Lb_gen_push
    cmp dword ptr [r9 + NODE_OFF_EXTRA], TOK_STAR; jne .Lb_gen_push
    cmp dword ptr [r9 + NODE_OFF_AUX], TY_I64; jne .Lb_gen_push
    mov r10, qword ptr [r9 + NODE_OFF_A]; shl r10, NODE_SHIFT; add r10, qword ptr [rip + g_nodes]
    mov r11, qword ptr [r9 + NODE_OFF_B]; shl r11, NODE_SHIFT; add r11, qword ptr [rip + g_nodes]
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_INT; jne 2f
    cmp qword ptr [r10 + NODE_OFF_A], 2; jne .Lb_gen_push
    cmp dword ptr [r11 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    mov r10, r11
    jmp 3f
2:  cmp dword ptr [r11 + NODE_OFF_KIND], NODE_INT; jne .Lb_gen_push
    cmp qword ptr [r11 + NODE_OFF_A], 2; jne .Lb_gen_push
    cmp dword ptr [r10 + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
3:  push rsi
    push r8
    push r9
    mov edi, dword ptr [r10 + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r9
    pop r8
    pop rsi
    cmp eax, 0; jl .Lb_gen_push
    lea rcx, [rip + .Lreg_r3]
    cmp byte ptr [rcx + rax], 4             # rsp/r12 cannot be SIB index
    je .Lb_gen_push
    push rax                                # reg_id
    push rsi                                # disp8
    cmp qword ptr [rip + g_no_ovf_checks], 0; jne 4f
    push r8
    mov rdi, r9; call cg_bin_range          # verify `2*x` is proven non-overflowing
    pop r8
    test eax, eax; jz 5f
    mov rdi, r8; call cg_bin_range          # verify `(2*x) +/- c` is proven non-overflowing
    test eax, eax; jz 5f
4:  pop rsi                                 # disp8
    pop r8                                  # reg_id
    push rsi
    push r8
    lea rcx, [rip + .Lreg_hi]
    movzx eax, byte ptr [rcx + r8]
    lea edi, [rax * 2 + rax + 0x48]         # REX.W | REX.X | REX.B
    call emit_u8
    mov edi, 0x8D; call emit_u8             # lea
    mov edi, 0x4C; call emit_u8             # ModRM: rcx, [SIB + disp8]
    pop r8
    lea rcx, [rip + .Lreg_r3]
    movzx eax, byte ptr [rcx + r8]
    lea edi, [rax * 8 + rax]                # SIB: scale=1, index=r, base=r
    call emit_u8
    pop rdi                                 # disp8
    call emit_u8
    jmp .Lb_gen_ready
5:  add rsp, 16
    jmp .Lb_gen_push
.Lb_gen_scale:
    # Read x after lhs in lhs +/- x * c. Check each operator at its own site.
    cmp ebx, TOK_PLUS; je 1f
    cmp ebx, TOK_MINUS; jne .Lb_gen_push
1:  movsxd r13, esi
    cmp r13, rsi; jne .Lb_gen_push
    mov rcx, qword ptr [rax + NODE_OFF_A]
    shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT; jne .Lb_gen_push
    mov r14, rax
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    mov edi, 0x69                           # imul rcx, r/m64, imm32
    movsx ecx, r13b
    cmp ecx, r13d; jne 2f
    mov edi, 0x6B                           # imul rcx, r/m64, imm8
2:  test eax, eax; js 3f
    mov esi, eax; mov edx, 1; call emit_rex_op_rm
    jmp 4f
3:  mov edx, eax; mov esi, 1; call emit_frame_op
4:  mov edi, r13d
    movsx ecx, r13b
    cmp ecx, r13d; jne 5f
    call emit_u8
    jmp 6f
5:  call emit_u32
6:  mov rdi, r14
    mov esi, 1
    mov edx, TY_I64
    call cg_bin_check
    mov edi, 0x48; call emit_u8
    mov edi, 0x01                           # add rax, rcx
    cmp ebx, TOK_PLUS; je 7f
    mov edi, 0x29                           # sub rax, rcx
7:  call emit_u8
    mov edi, 0xC8; call emit_u8
    jmp .Lbc_addsub_chk
.Lb_gen_push:
    # Zero-stack-spill fast path: if RHS is a leaf-level scalar expression that never
    # clobbers rdi and never recurses into .Lb_gen_push, keep LHS in rdi instead of push/pop!
    cmp qword ptr [rip + cg_rdi_busy], 0; jne .Lb_gen_do_push
    mov rdi, r14; call cg_expr_rdi_safe
    test eax, eax; jz .Lb_gen_do_push
    mov qword ptr [rip + cg_rdi_busy], 1
    mov edi, 0xC78948; call emit_u24        # mov rdi, rax
    mov rdi, r14; call cg_emit_expr
    mov qword ptr [rip + cg_rdi_busy], 0
    mov edi, 0xC18948; call emit_u24        # mov rcx, rax
    mov edi, 0xF88948; call emit_u24        # mov rax, rdi
    jmp .Lb_gen_ready
.Lb_gen_do_push:
    mov edi, 0x50; call emit_u8
    mov rdi, r14; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x58; call emit_u8
.Lb_gen_ready:
    mov rdi, r12
    call cg_set_loc

    cmp ebx, TOK_EQ
    jb .Lb_gen_arith
    cmp ebx, TOK_GE
    jbe .Lb_gen_cmp
.Lb_gen_arith:
    mov edi, ebx
    mov esi, r15d
    call cg_emit_binop_rc
    jmp .Lce_ret
.Lb_gen_cmp:
    cmp r15d, TY_F32; je .Lb_fcmp
    cmp r15d, TY_F64; je .Lb_fcmp
    jmp .Lb_gen_icmp
.Lb_fcmp:
    cmp r15d, TY_F32; je 1f
    lea rdi, [rip + .Lmb_f64_in]; mov esi, 10; call emit_bytes
    jmp 2f
1:  lea rdi, [rip + .Lmb_f32_in]; mov esi, 8; call emit_bytes
2:  cmp r15d, TY_F32; je 3f
    mov edi, 0x66; call emit_u8
3:  mov edi, 0x0F; call emit_u8; mov edi, 0x2E; call emit_u8
    mov edi, 0xC1
    cmp ebx, TOK_LT; je 4f
    cmp ebx, TOK_LE; jne 5f
4:  mov edi, 0xC8
5:  call emit_u8
    cmp ebx, TOK_EQ;  je .Lb_fcmp_eq
    cmp ebx, TOK_NEQ; je .Lb_fcmp_neq
    mov edi, 0x0F; call emit_u8
    mov edi, 0x97
    cmp ebx, TOK_GT; je 6f
    cmp ebx, TOK_LT; je 6f
    mov edi, 0x93
6:  call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lb_fcmp_eq:
    lea rdi, [rip + .Lmb_fcmp_eq]; mov esi, 11; call emit_bytes
    jmp .Lce_ret
.Lb_fcmp_neq:
    lea rdi, [rip + .Lmb_fcmp_neq]; mov esi, 11; call emit_bytes
    jmp .Lce_ret
.Lb_gen_icmp:

    mov edi, 0x48; call emit_u8; mov edi, 0x39; call emit_u8; mov edi, 0xC8; call emit_u8
.Lb_cmp_select:
    cmp r15d, TY_U64
    je .Lb_cmp_unsigned
    cmp ebx, TOK_EQ;  je .Lb_eq
    cmp ebx, TOK_NEQ; je .Lb_neq
    cmp ebx, TOK_LT;  je .Lb_lt
    cmp ebx, TOK_LE;  je .Lb_le
    cmp ebx, TOK_GT;  je .Lb_gt
    mov r13d, 0x9D; jmp .Lb_setcc
.Lb_cmp_unsigned:
    cmp ebx, TOK_EQ;  je .Lb_eq
    cmp ebx, TOK_NEQ; je .Lb_neq
    mov r13d, 0x92
    cmp ebx, TOK_LT;  je .Lb_setcc
    mov r13d, 0x96
    cmp ebx, TOK_LE;  je .Lb_setcc
    mov r13d, 0x97
    cmp ebx, TOK_GT;  je .Lb_setcc
    mov r13d, 0x93
    jmp .Lb_setcc
.Lb_eq:  mov r13d, 0x94; jmp .Lb_setcc
.Lb_neq: mov r13d, 0x95; jmp .Lb_setcc
.Lb_lt:  mov r13d, 0x9C; jmp .Lb_setcc
.Lb_le:  mov r13d, 0x9E; jmp .Lb_setcc
.Lb_gt:  mov r13d, 0x9F
.Lb_setcc:
    mov edi, 0x0F; call emit_u8; mov edi, r13d; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret


.Lb_null_cmp:
    # Evaluate the non-null optional operand to opt_ptr in rax, then compare [rax] vs 0
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov rdi, r13
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_NULL
    jne 1f
    mov rdi, r14
1:  call cg_emit_expr
    # cmp qword ptr [rax], 0 (48 83 38 00)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x38; call emit_u8; xor edi, edi;  call emit_u8
    mov edi, 0x0F; call emit_u8
    mov edi, 0x94                           # sete al (== null)
    cmp ebx, TOK_EQ
    je 2f
    mov edi, 0x95                           # setne al (!= null)
2:  call emit_u8
    mov edi, 0xC0; call emit_u8
    # movzx eax, al (0F B6 C0)
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lb_str_op:
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push rax (s1)
    mov rdi, r14; call cg_emit_expr
    # mov rsi, rax (48 89 C6); pop rdi (5F)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    cmp ebx, TOK_PLUS
    je .Lb_str_concat
    mov edi, HELPER_STR_EQ; mov esi, HBIT_STR_EQ; call emit_call_helper
    cmp ebx, TOK_EQ
    je .Lce_ret
    # xor eax, 1 (83 F0 01)
    mov edi, 0x83; call emit_u8; mov edi, 0xF0; call emit_u8; mov edi, 1; call emit_u8
    jmp .Lce_ret
.Lb_str_concat:
    mov edi, HELPER_STR_CONCAT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lce_method:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_STR_LEN;      je .Lcm_str_len
    cmp ebx, BUILTIN_STR_SLICE;    je .Lcm_str_slice
    cmp ebx, BUILTIN_STR_STARTS;   je .Lcm_str_starts
    cmp ebx, BUILTIN_STR_ENDS;     je .Lcm_str_ends
    cmp ebx, BUILTIN_STR_CONTAINS; je .Lcm_str_contains
    cmp ebx, BUILTIN_STR_INDEX_OF; je .Lcm_str_indexof
    cmp ebx, BUILTIN_TO_STRING;    je .Lcm_to_string
    cmp ebx, BUILTIN_STR_SPLIT;    je .Lcm_str_split
    cmp ebx, BUILTIN_VEC_PUSH;     je .Lcm_vec_push
    cmp ebx, BUILTIN_VEC_POP;      je .Lcm_vec_pop
    cmp ebx, BUILTIN_VEC_LEN;      je .Lcm_vec_len
    cmp ebx, BUILTIN_VEC_CAP;      je .Lcm_vec_cap
    cmp ebx, BUILTIN_VEC_IS_EMPTY; je .Lcm_vec_is_empty
    cmp ebx, BUILTIN_VEC_CLEAR;    je .Lcm_vec_clear
    cmp ebx, BUILTIN_SB_APPEND;    je .Lcm_sb_append
    cmp ebx, BUILTIN_SB_APPEND_BYTE; je .Lcm_sb_app_byte
    cmp ebx, BUILTIN_SB_APPEND_INT;  je .Lcm_sb_app_int
    cmp ebx, BUILTIN_SB_CLEAR;     je .Lcm_vec_clear
    cmp ebx, BUILTIN_SB_TO_STR;    je .Lcm_sb_to_str
    cmp ebx, BUILTIN_MAP_SET;      je .Lcm_map_set
    cmp ebx, BUILTIN_SET_ADD;      je .Lcm_set_add
    cmp ebx, BUILTIN_MAP_GET;      je .Lcm_map_get
    cmp ebx, BUILTIN_MAP_HAS;      je .Lcm_map_has
    cmp ebx, BUILTIN_MAP_REMOVE;   je .Lcm_map_rem
    cmp ebx, BUILTIN_MAP_CLEAR;    je .Lcm_map_clear
    cmp ebx, BUILTIN_STR_TRIM;     je .Lcm_str_trim
    cmp ebx, BUILTIN_STR_REPLACE;  je .Lcm_str_replace
    cmp ebx, BUILTIN_STR_UPPER;    je .Lcm_str_upper
    cmp ebx, BUILTIN_STR_LOWER;    je .Lcm_str_lower
    cmp ebx, BUILTIN_VEC_SORT;     je .Lcm_vec_sort
    cmp ebx, BUILTIN_VEC_REVERSE;  je .Lcm_vec_reverse
    cmp ebx, BUILTIN_VEC_FILL;     je .Lcm_vec_fill
    cmp ebx, BUILTIN_VEC_SUM;      je .Lcm_vec_sum
    cmp ebx, BUILTIN_STR_TRIM_START
    jb .Lce_ret
    cmp ebx, BUILTIN_STR_CHAR_CODE_AT
    jbe .Lcm_str_ext
    jmp .Lce_ret

.Lcm_map_set:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &map
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push key
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    # rdx=val, rsi=key, rdi=&map, ecx=is_str
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    mov edi, 0x5E; call emit_u8             # pop rsi (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&map)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_SET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_set_add:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &set
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&set)
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx (val=0)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_SET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_get:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &map
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, rax (key)
    mov edi, 0x5F; call emit_u8             # pop rdi (&map)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp # rdx = &out_opt
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_GET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_has:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, key
    mov edi, 0x5F; call emit_u8
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx (out_opt = 0 -> returns bool)
    mov edi, 0xB9; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_GET; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_rem:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, 0xBA; call emit_u8; mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_MAP_REMOVE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_map_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_trim:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_STR_TRIM; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_upper:
    mov r14d, 1; jmp 1f
.Lcm_str_lower:
    xor r14d, r14d
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx (arena alloc)
    mov edi, HELPER_STR_CASE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_replace:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, to
    mov edi, 0x5E; call emit_u8             # pop rsi (from)
    mov edi, 0x5F; call emit_u8             # pop rdi (s)
    mov edi, HELPER_STR_REPLACE; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_vec_push:
    # A local vector header has a fixed frame address. Materialize it
    # after evaluating the item instead of spilling it across the RHS.
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne .Lcm_push_general
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_var_type
    test eax, VMETA_BYREF; jnz .Lcm_push_general
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 6; call cg_rax_take
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    jmp .Lcm_push_ready
.Lcm_push_general:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &vec
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    # mov rsi, rax (48 89 C6); pop rdi (5F); mov edx, elem_size (BA <imm32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
.Lcm_push_ready:
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lcm_push_agg
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    cmp qword ptr [rip + cg_loop_depth], 0; je .Lcm_push_call
    cmp eax, 8; je .Lcm_push8
    cmp eax, 4; je .Lcm_push4
    cmp eax, 2; je .Lcm_push2
    cmp eax, 1; je .Lcm_push1
.Lcm_push_call:
    push rax
    mov edi, 0xBA; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_push_agg:
    # rdi = &vec, rsi = &item; snapshot item on stack during cold grow (safe even for v.push(v[0])!)
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax                           # elem_sz
    lea r14d, [r13d + 15]
    and r14d, -16                           # aligned_sz (16B-aligned stack snapshot size)
    # mov rcx, [rdi + 8] (48 8B 4F 08); cmp rcx, [rdi + 16] (48 3B 4F 10); jb .fast (0F 82 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x3B; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x10; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x82; call emit_u8
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Cold grow path: push rdi; push rdi (16B aligned); sub rsp, aligned_sz
    mov edi, 0x57; call emit_u8; mov edi, 0x57; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    mov edi, r14d; call emit_u32
    # Copy [rsi] -> [rsp] before grow: mov rdi, rsp (48 89 E7); rep movsb(elem_sz)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE7; call emit_u8
    mov edi, r13d; call cg_emit_rep_movsb
    # mov rdi, [rsp + aligned_sz] (48 8B BC 24 <imm32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xBC; call emit_u8; mov edi, 0x24; call emit_u8
    mov edi, r14d; call emit_u32
    # mov rcx, [rdi + 8]; lea rsi, [rcx + 1] (48 8D 71 01); mov edx, elem_sz; call HELPER_VEC_GROW
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x71; call emit_u8; mov edi, 0x01; call emit_u8
    mov edi, 0xBA; call emit_u8; mov edi, r13d; call emit_u32
    mov edi, HELPER_VEC_GROW; xor esi, esi; call emit_call_helper
    # Reload &vec into rdi, snapshot ptr into rsi (rsp), compute dst = [rdi] + [rdi+8]*elem_sz
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xBC; call emit_u8; mov edi, 0x24; call emit_u8
    mov edi, r14d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE6; call emit_u8 # mov rsi, rsp
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x08; call emit_u8 # mov rcx, [rdi+8]
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC9; call emit_u8; mov edi, r13d; call emit_u32 # imul rcx, rcx, elem_sz
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x0F; call emit_u8 # add rcx, [rdi]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xCF; call emit_u8 # mov rdi, rcx
    mov edi, r13d; call cg_emit_rep_movsb
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xBC; call emit_u8; mov edi, 0x24; call emit_u8
    mov edi, r14d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0x47; call emit_u8; mov edi, 0x08; call emit_u8 # inc qword ptr [rdi+8]
    # add rsp, aligned_sz + 16 (48 81 C4 <imm32>); jmp .done (E9 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    lea edi, [r14d + 16]; call emit_u32
    mov edi, 0xE9; call emit_u8
    mov rbx, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Patch jb -> .fast
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r15; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r15], eax
    # Fast path (len < cap): push rdi; dst = [rdi] + rcx * elem_sz; rep movsb; pop rdi; inc [rdi+8]
    mov edi, 0x57; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC9; call emit_u8; mov edi, r13d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x0F; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xCF; call emit_u8
    mov edi, r13d; call cg_emit_rep_movsb
    mov edi, 0x5F; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0x47; call emit_u8; mov edi, 0x08; call emit_u8
    # Patch jmp -> .done
    mov rax, qword ptr [rip + g_code_len]
    sub rax, rbx; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + rbx], eax
    jmp .Lce_ret

# Specialize the store and index scale at compile time. Read the header
# after evaluating the item, which may itself push to the same vector.
.macro X64_VEC_PUSH size, width, item
.Lcm_push\size:
    .set .Lpush\size\()_prefix, .Lpush\size\()_call - .Lpush\size
    .set .Lpush\size\()_suffix, .Lpush\size\()_end - .Lpush\size\()_after
    lea rdi, [rip + .Lpush\size]
    mov esi, offset .Lpush\size\()_prefix; call emit_bytes
    mov edi, HELPER_VEC_GROW; xor esi, esi; call emit_call_helper
    lea rdi, [rip + .Lpush\size\()_after]
    mov esi, offset .Lpush\size\()_suffix; call emit_bytes
    jmp .Lce_ret
.Lpush\size:
    mov rcx, qword ptr [rdi + 8]
    cmp rcx, qword ptr [rdi + 16]
    jb .Lpush\size\()_store
    push rdi
    push rsi
    lea rsi, [rcx + 1]
    mov edx, \size
.Lpush\size\()_call:
    .byte 0xE8
    .long 0
.Lpush\size\()_after:
    pop rsi
    pop rdi
    mov rcx, qword ptr [rdi + 8]
.Lpush\size\()_store:
    mov rax, qword ptr [rdi]
    mov \width ptr [rax + rcx * \size], \item
    inc rcx
    mov qword ptr [rdi + 8], rcx
.Lpush\size\()_end:
.endm
X64_VEC_PUSH 8, qword, rsi
X64_VEC_PUSH 4, dword, esi
X64_VEC_PUSH 2, word, si
X64_VEC_PUSH 1, byte, sil

.Lcm_vec_pop:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 6; call cg_emit_lea_rbp  # rsi = &out_opt
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_agg_size
    test eax, eax
    jnz .Lcm_pop_agg
    mov edi, 0xBA; call emit_u8
    mov edi, dword ptr [r12 + NODE_OFF_AUX]; call emit_u32
    mov edi, HELPER_VEC_POP; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_pop_agg:
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    mov r13d, eax
    # mov rcx, [rdi + 8] (48 8B 4F 08); test rcx, rcx (48 85 C9); jz .none (0F 84 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x84; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # dec rcx (48 FF C9); mov [rdi + 8], rcx (48 89 4F 08)
    mov edi, 0x48; call emit_u8; mov edi, 0xFF; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x4F; call emit_u8; mov edi, 0x08; call emit_u8
    # imul rcx, rcx, elem_sz (48 69 C9 <imm32>); add rcx, [rdi] (48 03 0F)
    mov edi, 0x48; call emit_u8; mov edi, 0x69; call emit_u8; mov edi, 0xC9; call emit_u8; mov edi, r13d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x03; call emit_u8; mov edi, 0x0F; call emit_u8
    # mov qword ptr [rsi], 1 (48 C7 06 01 00 00 00); push rsi (56)
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0x06; call emit_u8; mov edi, 1; call emit_u32
    mov edi, 0x56; call emit_u8
    # lea rdi, [rsi + 8] (48 8D 7E 08); mov rsi, rcx (48 89 CE); rep movsb; pop rax (58); jmp .done
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0x08; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xCE; call emit_u8
    mov edi, r13d; call cg_emit_rep_movsb
    mov edi, 0x58; call emit_u8
    mov edi, 0xE9; call emit_u8
    mov r15, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    # Patch jz -> .none
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r14; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r14], eax
    # mov qword ptr [rsi], 0; mov rax, rsi (48 89 F0)
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8; mov edi, 0x06; call emit_u8; xor edi, edi; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xF0; call emit_u8
    # Patch jmp -> .done
    mov rax, qword ptr [rip + g_code_len]
    sub rax, r15; sub rax, 4
    mov rcx, qword ptr [rip + g_code_buf]
    mov dword ptr [rcx + r15], eax
    jmp .Lce_ret

.Lcm_vec_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8 # mov rax, [rax + 8]
    jmp .Lce_ret

.Lcm_vec_cap:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x10; call emit_u8 # mov rax, [rax + 16]
    jmp .Lce_ret

.Lcm_vec_is_empty:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8
    mov edi, 0x78; call emit_u8; mov edi, 0x08; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x94; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcm_vec_clear:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, 0x40; call emit_u8; mov edi, 0x08; call emit_u8
    xor edi, edi; call emit_u32                             # mov qword ptr [rax + 8], 0
    jmp .Lce_ret

.Lcm_sb_append:
    mov r14d, HELPER_SB_APPEND
    jmp .Lcm_str_2arg
.Lcm_sb_app_byte:
    mov r14d, HELPER_SB_APPEND_BYTE
    jmp .Lcm_str_2arg
.Lcm_sb_app_int:
    mov r14d, HELPER_SB_APPEND_INT
    jmp .Lcm_str_2arg

.Lcm_sb_to_str:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8 # mov rdi, rax
    mov edi, HELPER_SB_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_split:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8 # mov rsi, delim
    mov edi, 0x5F; call emit_u8             # pop rdi (s)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_get_var_loc
    mov esi, eax; mov edi, 2; call cg_emit_lea_rbp  # rdx = &out_vec
    mov edi, HELPER_STR_SPLIT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_len:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    shl rdi, NODE_SHIFT; add rdi, qword ptr [rip + g_nodes]
    cmp qword ptr [rip + g_target], TARGET_X86_64; jne 1f
    cmp dword ptr [rdi + NODE_OFF_KIND], NODE_CALL; jne 1f
    cmp dword ptr [rdi + NODE_OFF_SYM], BUILTIN_NET_RECV; jne 1f
    call cg_emit_recv_len
    jmp .Lce_ret
1:  call cg_known_cstr_len
    test eax, eax; jns .Lce_known_len
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    call cg_emit_str_length
    jmp .Lce_ret

.Lcm_str_slice:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push start
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr                       # rax = end
    # mov rdx, rax (48 89 C2); pop rsi (5E = start); pop rdi (5F = s)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8
    mov edi, 0x5E; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_SLICE; xor esi, esi; call emit_call_helper
    # test rax, rax (48 85 C0); jnz ok (0x75) else TRAP_INDEX (rdx=bad_idx, rcx=len already set!)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov rdi, r12; call cg_set_loc
    mov edi, 0x75; mov esi, TRAP_INDEX; call cg_emit_skip_trap
    jmp .Lce_ret

.Lcm_str_starts:
    mov r14d, HELPER_STR_STARTS
    jmp .Lcm_str_2arg
.Lcm_str_ends:
    mov r14d, HELPER_STR_ENDS
.Lcm_str_2arg:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, r14d; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcm_str_contains:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call emit_call_helper
    # cmp rax, 0 (48 83 F8 00); setge al (0F 9D C0); movzx eax, al (0F B6 C0)
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xF8; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x9D; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcm_str_indexof:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC6; call emit_u8
    mov edi, 0x5F; call emit_u8
    mov edi, HELPER_STR_INDEX_OF; xor esi, esi; call emit_call_helper
    # Wrap idx in temp 16B i64? slot at NODE_OFF_D
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov r13d, eax
    # mov [rbp+off+8], rax (48 89 85 <disp32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x85; call emit_u8
    lea edi, [r13d + 8]; call emit_u32
    # xor ecx, ecx (31 C9); cmp rax, 0 (48 83 F8 00); setge cl (0F 9D C1); mov [rbp+off], rcx (48 89 8D <disp32>)
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xF8; call emit_u8; xor edi, edi; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x9D; call emit_u8; mov edi, 0xC1; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x8D; call emit_u8
    mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lcm_str_ext:
    # (rdi=op 0..7, rsi=s, rdx=arg1, rcx=arg2) -> HELPER_STR_EXT (wrapper sets r8=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_STR_TRIM_START
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    test r15d, r15d
    jnz .Lcm_se_a1
    # mov rsi, rax (48 89 C6); xor edx, edx (31 D2); xor ecx, ecx (31 C9)
    mov edi, 0xC68948; call emit_u24
    mov edi, 0xD231; call emit_u16
    mov edi, 0xC931; call emit_u16
    jmp .Lcm_se_call
.Lcm_se_a1:
    mov edi, 0x50; call emit_u8             # push s
    mov r13, qword ptr [r12 + NODE_OFF_B]
    mov rdi, r13; call cg_emit_expr
    cmp r15d, 1
    jne .Lcm_se_a2
    mov edi, 0xC28948; call emit_u24        # mov rdx, rax (arg1)
    mov edi, 0xC931; call emit_u16          # xor ecx, ecx
    mov edi, 0x5E; call emit_u8             # pop rsi (s)
    jmp .Lcm_se_call
.Lcm_se_a2:
    mov edi, 0x50; call emit_u8             # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    mov edi, 0xC18948; call emit_u24        # mov rcx, rax (arg2)
    mov edi, 0x5A; call emit_u8             # pop rdx (arg1)
    mov edi, 0x5E; call emit_u8             # pop rsi (s)
.Lcm_se_call:
    mov edi, 0xBF; call emit_u8; mov edi, r14d; call emit_u32 # mov edi, op
    mov edi, HELPER_STR_EXT; mov esi, HBIT2_STR_EXT; call emit_call_helper2
    cmp ebx, BUILTIN_STR_LAST_INDEX_OF
    jne .Lce_ret
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov r13d, eax
    mov edi, 0x858948; call emit_u24; lea edi, [r13d + 8]; call emit_u32
    mov edi, 0xC931; call emit_u16
    mov edi, 0x00F88348; call emit_u32
    mov edi, 0xC19D0F; call emit_u24
    mov edi, 0x8D8948; call emit_u24; mov edi, r13d; call emit_u32
    xor edi, edi; mov esi, r13d; call cg_emit_lea_rbp
    jmp .Lce_ret

.Lcm_vec_sort:
    # (rdi=&vec, rsi=kind(0=i64,1=u64,2=f64), rdx=0) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC78948; call emit_u24        # mov rdi, rax
    mov eax, dword ptr [r12 + NODE_OFF_AUX]
    xor esi, esi
    cmp eax, TY_U64; jne 1f; mov esi, 1; jmp 2f
1:  cmp eax, TY_F64; jne 2f; mov esi, 2
2:  mov edi, 0xBE; call emit_u8; mov edi, esi; call emit_u32 # mov esi, kind
    mov edi, 0xD231; call emit_u16          # xor edx, edx (op=0)
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call emit_call_helper2
    jmp .Lce_ret

.Lcm_vec_reverse:
    # (rdi=&vec, rsi=elem_sz, rdx=1) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0xC78948; call emit_u24        # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    push rax
    mov edi, 0xBE; call emit_u8; pop rdi; call emit_u32 # mov esi, elem_sz
    mov edi, 0xBA; call emit_u8; mov edi, 1; call emit_u32 # mov edx, 1
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call emit_call_helper2
    jmp .Lce_ret

.Lcm_vec_fill:
    # (rdi=&vec, rsi=val, rdx=(elem_sz<<8)|2) -> HELPER_VEC_SORT
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x50; call emit_u8             # push &vec
    mov rdi, qword ptr [r12 + NODE_OFF_B]; call cg_emit_expr
    mov edi, 0xC68948; call emit_u24        # mov rsi, rax (val)
    mov edi, 0x5F; call emit_u8             # pop rdi (&vec)
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    call ty_elem_stride
    shl eax, 8; or eax, 2
    push rax
    mov edi, 0xBA; call emit_u8; pop rdi; call emit_u32
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call emit_call_helper2
    jmp .Lce_ret

.Lcm_vec_sum:
    cmp qword ptr [rip + g_no_ovf_checks], 0
    jne .Lcm_vec_sum_wrap
    # A local vector stores its length and data pointer in the frame.
    # Other expressions need to evaluate the receiver exactly once.
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lcm_sum_expr
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_try_load_local_vec
    test eax, eax
    jnz .Lcm_sum_loaded
.Lcm_sum_expr:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    lea rdi, [rip + .Lsum_header]; mov esi, .Lsum_header_end - .Lsum_header; call emit_bytes
.Lcm_sum_loaded:
    mov rdi, r12; call cg_set_loc
    mov rbx, qword ptr [rip + g_code_len]
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_U64
    je 1f
    lea rdi, [rip + .Lsum_signed]; mov esi, .Lsum_unsigned - .Lsum_signed; call emit_bytes
    lea edi, [rbx + .Lsum_call_signed - .Lsum_signed]
    jmp 2f
1:  lea rdi, [rip + .Lsum_unsigned]; mov esi, .Lsum_end - .Lsum_unsigned; call emit_bytes
    lea edi, [rbx + .Lsum_call_unsigned - .Lsum_unsigned]
2:  bts qword ptr [rip + g_used_helpers2], SUM_PREFIX_BIT
    mov esi, PATCH_HELPER; mov edx, HELPER_SUM_PREFIX; xor ecx, ecx; call patch_add
    mov edi, dword ptr [r12 + NODE_OFF_AUX]
    xor esi, esi
    call cg_emit_arith_check
    jmp .Lce_ret
.Lcm_vec_sum_wrap:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    # SSE2 can reassociate additions when arithmetic wraps.
    mov edi, 0xC78948; call emit_u24        # mov rdi, rax
    mov edi, 0xF631; call emit_u16          # xor esi, esi
    mov edi, 0xBA; call emit_u8; mov edi, 3; call emit_u32 # mov edx, 3
    mov edi, HELPER_VEC_SORT; mov esi, HBIT2_VEC_SORT; call emit_call_helper2
    jmp .Lce_ret

.Lcm_to_string:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov r13d, dword ptr [r12 + NODE_OFF_AUX]
    cmp r13d, TY_STR;  je .Lce_ret
    cmp r13d, TY_BOOL; je .Lcm_ts_bool
    cmp r13d, TY_U64;  je .Lcm_ts_u64
    cmp r13d, TY_F32;  je .Lcm_ts_f32
    cmp r13d, TY_F64;  je .Lcm_ts_f64
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_I64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_u64:
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_U64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_f32:
    # movd xmm0, eax (66 0F 6E C0); cvtss2sd xmm0, xmm0 (F3 0F 5A C0); movq rdi, xmm0 (66 48 0F 7E C7)
    mov edi, 0x66; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x6E; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0xF3; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x5A; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_F64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_f64:
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_F64_TO_STR; xor esi, esi; call emit_call_helper
    jmp .Lce_ret
.Lcm_ts_bool:
    lea rdi, [rip + .Lcg_s_true];  mov esi, 4; call add_rodata_cstr; mov r14d, eax
    lea rdi, [rip + .Lcg_s_false]; mov esi, 5; call add_rodata_cstr; mov r15d, eax
    # test rax, rax (48 85 C0); lea rcx, [rip + false]; lea rax, [rip + true]; cmovz rax, rcx (48 0F 44 C1)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x0D; call emit_u8
    mov r8, qword ptr [rip + g_code_len]; xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_RODATA; mov edx, r15d; xor ecx, ecx; call patch_add
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x05; call emit_u8
    mov r8, qword ptr [rip + g_code_len]; xor edi, edi; call emit_u32
    mov edi, r8d; mov esi, PATCH_RODATA; mov edx, r14d; xor ecx, ecx; call patch_add
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x44; call emit_u8; mov edi, 0xC1; call emit_u8
    jmp .Lce_ret

# --- Function & Builtin Calls (Fast Direct Arg Loading) ---
.Lce_call:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_PRINT;       je .Lcc_print
    cmp ebx, BUILTIN_PRINTLN;     je .Lcc_println
    cmp ebx, BUILTIN_PANIC;       je .Lcc_panic
    cmp ebx, BUILTIN_ASSERT;      je .Lcc_assert
    cmp ebx, BUILTIN_INT_PARSE;   je .Lcc_int_parse
    cmp ebx, BUILTIN_MEM_READ;    je .Lcc_mem_read
    cmp ebx, BUILTIN_MEM_WRITE;   je .Lcc_mem_write
    cmp ebx, BUILTIN_MEM_READ8;   je .Lcc_mem_read8
    cmp ebx, BUILTIN_MEM_READ16;  je .Lcc_mem_read16
    cmp ebx, BUILTIN_MEM_READ32;  je .Lcc_mem_read32
    cmp ebx, BUILTIN_MEM_WRITE8;  je .Lcc_mem_write
    cmp ebx, BUILTIN_MEM_WRITE16; je .Lcc_mem_write
    cmp ebx, BUILTIN_MEM_WRITE32; je .Lcc_mem_write
    cmp ebx, BUILTIN_STR_EQ;      je .Lcc_str_eq
    cmp ebx, BUILTIN_NET_TCP_LISTEN;  je .Lcc_net_listen
    cmp ebx, BUILTIN_NET_TCP_LISTEN_REUSE; je .Lcc_net_listen_reuse
    cmp ebx, BUILTIN_NET_WAIT;        je .Lcc_net_wait
    cmp ebx, BUILTIN_NET_TCP_ACCEPT;  je .Lcc_net_accept
    cmp ebx, BUILTIN_NET_TCP_CONNECT; je .Lcc_net_connect
    cmp ebx, BUILTIN_NET_SEND;        je .Lcc_net_send
    cmp ebx, BUILTIN_NET_RECV;        je .Lcc_net_recv
    cmp ebx, BUILTIN_NET_CLOSE;       je .Lcc_net_close
    cmp ebx, BUILTIN_NET_UDP_BIND;    je .Lcc_net_udp_bind
    cmp ebx, BUILTIN_NET_UDP_SENDTO;  je .Lcc_net_udp_sendto
    cmp ebx, BUILTIN_NET_UDP_RECV;    je .Lcc_net_recv
    cmp ebx, BUILTIN_FS_READ_FILE;    je .Lcc_fs_read_file
    cmp ebx, BUILTIN_FS_WRITE_FILE;   je .Lcc_fs_write_file
    cmp ebx, BUILTIN_FS_EXISTS;       je .Lcc_fs_exists
    cmp ebx, BUILTIN_FS_REMOVE;       je .Lcc_fs_remove
    cmp ebx, BUILTIN_FS_READ_LINE;    je .Lcc_fs_read_line
    cmp ebx, BUILTIN_NET_RECV_BYTES; je .Lcc_fs_read_bytes
    cmp ebx, BUILTIN_NET_SEND_BYTES; je .Lcc_fs_write_bytes
    cmp ebx, BUILTIN_NET_COPY_BYTES; je .Lcc_net_copy_bytes
    cmp ebx, BUILTIN_NET_FIND_HDR;   je .Lcc_net_find_hdr
    cmp ebx, BUILTIN_NET_UDP_RECV_FROM; je .Lcc_net_udp_recv_from
    cmp ebx, BUILTIN_NET_UDP_SEND_BYTES; je .Lcc_net_udp_send_bytes
    cmp ebx, BUILTIN_NET_UDP_RECV_BATCH; je .Lcc_net_udp_recv_batch
    cmp ebx, BUILTIN_NET_UDP_SEND_BATCH; je .Lcc_net_udp_send_batch
    cmp ebx, BUILTIN_NET_READ_U32BE;  je .Lcc_net_read_u32be
    cmp ebx, BUILTIN_NET_WRITE_U32BE; je .Lcc_net_write_u32be
    cmp ebx, BUILTIN_NET_READ_U64BE;  je .Lcc_net_read_u64be
    cmp ebx, BUILTIN_NET_WRITE_U64BE; je .Lcc_net_write_u64be
    cmp ebx, BUILTIN_NET_EQ_BYTES;    je .Lcc_net_eq_bytes
    cmp ebx, BUILTIN_FS_READ_BYTES;   je .Lcc_fs_read_bytes
    cmp ebx, BUILTIN_FS_OPEN_READ;    je .Lcc_stream_open
    cmp ebx, BUILTIN_FS_OPEN_WRITE;   je .Lcc_stream_open
    cmp ebx, BUILTIN_FS_OPEN_APPEND;  je .Lcc_stream_open
    cmp ebx, BUILTIN_FS_READ;         je .Lcc_stream_io
    cmp ebx, BUILTIN_FS_WRITE;        je .Lcc_stream_io
    cmp ebx, BUILTIN_FS_CLOSE;        je .Lcc_stream_close
    cmp ebx, BUILTIN_FS_WRITE_BYTES;  je .Lcc_fs_write_bytes
    cmp ebx, BUILTIN_FS_REPLACE_BYTES; je .Lcc_fs_write_bytes
    cmp ebx, BUILTIN_FS_WRITE_EXEC;   je .Lcc_fs_write_exec
    cmp ebx, BUILTIN_VEC_NEW;         je .Lcc_vec_new
    cmp ebx, BUILTIN_VEC_ZEROED;      je .Lcc_vec_zeroed
    cmp ebx, BUILTIN_SB_NEW;          je .Lcc_vec_new
    cmp ebx, BUILTIN_OS_ARGC;         je .Lcc_os_argc
    cmp ebx, BUILTIN_OS_ARG;          je .Lcc_os_arg
    cmp ebx, BUILTIN_OS_ARG_STR;      je .Lcc_os_arg_str
    cmp ebx, BUILTIN_OS_ENV;          je .Lcc_os_env
    cmp ebx, BUILTIN_OS_NOW_MS;       je .Lcc_os_now_ms
    cmp ebx, BUILTIN_OS_EXIT;         je .Lcc_os_exit
    cmp ebx, BUILTIN_UEFI_ARCH;       je .Lcc_uefi_arch
    cmp ebx, BUILTIN_UEFI_VENDOR;     je .Lcc_uefi_vendor
    cmp ebx, BUILTIN_UEFI_SPEC_MAJ;   je .Lcc_uefi_spec_maj
    cmp ebx, BUILTIN_UEFI_SPEC_MIN;   je .Lcc_uefi_spec_min
    cmp ebx, BUILTIN_UEFI_FW_REV;     je .Lcc_uefi_fw_rev
    cmp ebx, BUILTIN_UEFI_MEM_BYTES;  je .Lcc_uefi_mem_bytes
    cmp ebx, BUILTIN_UEFI_SYSTAB;     je .Lcc_uefi_systab
    cmp ebx, BUILTIN_UEFI_IMGH;       je .Lcc_uefi_imgh
    cmp ebx, BUILTIN_UEFI_CLEAR;      je .Lcc_uefi_clear
    cmp ebx, BUILTIN_UEFI_SETCOLOR;   je .Lcc_uefi_setcolor
    cmp ebx, BUILTIN_UEFI_SETCURSOR;  je .Lcc_uefi_setcursor
    cmp ebx, BUILTIN_UEFI_EN_CURSOR;  je .Lcc_uefi_en_cursor
    cmp ebx, BUILTIN_UEFI_READ_KEY;   je .Lcc_uefi_read_key
    cmp ebx, BUILTIN_UEFI_WAIT_KEY;   je .Lcc_uefi_wait_key
    cmp ebx, BUILTIN_UEFI_SLEEP_MS;   je .Lcc_uefi_sleep_ms
    cmp ebx, BUILTIN_UEFI_REBOOT;     je .Lcc_uefi_reboot
    cmp ebx, BUILTIN_UEFI_SHUTDOWN;   je .Lcc_uefi_shutdown
    cmp ebx, BUILTIN_UEFI_FEXISTS;    je .Lcc_uefi_fexists
    cmp ebx, BUILTIN_UEFI_FSIZE;      je .Lcc_uefi_fsize
    cmp ebx, BUILTIN_UEFI_READFILE;   je .Lcc_uefi_readfile
    cmp ebx, BUILTIN_UEFI_CMDLINE;    je .Lcc_uefi_cmdline
    cmp ebx, BUILTIN_UEFI_BOOTIMG;    je .Lcc_uefi_bootimg
    cmp ebx, BUILTIN_UEFI_GOP_W;      je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_H;      je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_STRIDE; je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FMT;    je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_FB;     je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_SIZE;   je .Lcc_uefi_gop_q
    cmp ebx, BUILTIN_UEFI_GOP_RECT;   je .Lcc_uefi_gop_rect
    cmp ebx, BUILTIN_UEFI_ALLOC_PG;   je .Lcc_uefi_alloc_pg
    cmp ebx, BUILTIN_UEFI_FREE_PG;    je .Lcc_uefi_free_pg
    cmp ebx, BUILTIN_UEFI_EXIT_BS;    je .Lcc_uefi_exit_bs
    cmp ebx, BUILTIN_UEFI_LOC_PROTO;  je .Lcc_uefi_loc_proto
    cmp ebx, BUILTIN_UEFI_TIME_Y;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MO;    je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_D;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_H;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_MI;    je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_TIME_S;     je .Lcc_uefi_time_q
    cmp ebx, BUILTIN_UEFI_WRITEFILE;  je .Lcc_uefi_writefile
    cmp ebx, BUILTIN_UEFI_REMOVEFILE; je .Lcc_uefi_removefile
    cmp ebx, BUILTIN_UEFI_MKDIR;      je .Lcc_uefi_mkdir
    cmp ebx, BUILTIN_UEFI_LISTDIR;    je .Lcc_uefi_listdir
    cmp ebx, BUILTIN_UEFI_READ_BYTES; je .Lcc_uefi_read_bytes
    cmp ebx, BUILTIN_UEFI_WRITE_BYTES;je .Lcc_uefi_write_bytes
    cmp ebx, BUILTIN_UEFI_CON_COLS;   je .Lcc_uefi_con_cols
    cmp ebx, BUILTIN_UEFI_CON_ROWS;   je .Lcc_uefi_con_rows
    cmp ebx, BUILTIN_UEFI_GOP_MCNT;   je .Lcc_uefi_gop_mcnt
    cmp ebx, BUILTIN_UEFI_GOP_MODE;   je .Lcc_uefi_gop_mode
    cmp ebx, BUILTIN_UEFI_GOP_MW;     je .Lcc_uefi_gop_mw
    cmp ebx, BUILTIN_UEFI_GOP_MH;     je .Lcc_uefi_gop_mh
    cmp ebx, BUILTIN_UEFI_GOP_SETM;   je .Lcc_uefi_gop_setm
    cmp ebx, BUILTIN_UEFI_GETVAR;     je .Lcc_uefi_getvar
    cmp ebx, BUILTIN_UEFI_SETVAR;     je .Lcc_uefi_setvar
    cmp ebx, BUILTIN_UEFI_DELVAR;     je .Lcc_uefi_delvar
    cmp ebx, BUILTIN_UEFI_SECBOOT;    je .Lcc_uefi_secboot
    cmp ebx, BUILTIN_UEFI_CFGTAB;     je .Lcc_uefi_cfgtab
    cmp ebx, BUILTIN_UEFI_WATCHDOG;   je .Lcc_uefi_watchdog
    cmp ebx, BUILTIN_FS_MKDIR;        je .Lcc_fs_mkdir
    cmp ebx, BUILTIN_FS_RMDIR;        je .Lcc_fs_rmdir
    cmp ebx, BUILTIN_FS_IS_DIR;       je .Lcc_fs_is_dir
    cmp ebx, BUILTIN_FS_IS_FILE;      je .Lcc_fs_is_file
    cmp ebx, BUILTIN_FS_FILE_SIZE;    je .Lcc_fs_file_size
    cmp ebx, BUILTIN_FS_RENAME;       je .Lcc_fs_rename
    cmp ebx, BUILTIN_FS_LIST_DIR;     je .Lcc_fs_list_dir
    cmp ebx, BUILTIN_MATH_SQRT;       je .Lcc_sqrt
    cmp ebx, BUILTIN_MATH_ABS;        je .Lcc_abs
    cmp ebx, BUILTIN_MATH_PI;         je .Lcc_math_pi
    cmp ebx, BUILTIN_MATH_E;          je .Lcc_math_e
    cmp ebx, BUILTIN_MATH_IS_NAN;     je .Lcc_math_isnan
    cmp ebx, BUILTIN_MATH_IS_INF;     je .Lcc_math_isinf
    cmp ebx, BUILTIN_MATH_MIN;        je .Lcc_math_minmax
    cmp ebx, BUILTIN_MATH_MAX;        je .Lcc_math_minmax
    cmp ebx, BUILTIN_MATH_FLOOR;      je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_CEIL;       je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_ROUND;      je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_TRUNC;      je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_SIN;        je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_COS;        je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_TAN;        je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_EXP;        je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_LN;         je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_LOG2;       je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_LOG10;      je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_ATAN;       je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_ASIN;       je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_ACOS;       je .Lcc_math_u
    cmp ebx, BUILTIN_MATH_FMOD;       je .Lcc_math_b
    cmp ebx, BUILTIN_MATH_POW;        je .Lcc_math_b
    cmp ebx, BUILTIN_MATH_ATAN2;      je .Lcc_math_b
    cmp ebx, BUILTIN_OS_PID;          je .Lcc_os_pid
    cmp ebx, BUILTIN_OS_FORK;         je .Lcc_os_fork
    cmp ebx, BUILTIN_OS_SLEEP_MS;     je .Lcc_os_sleep_ms
    cmp ebx, BUILTIN_OS_CWD;          je .Lcc_os_cwd
    cmp ebx, BUILTIN_OS_CHDIR;        je .Lcc_os_chdir
    cmp ebx, BUILTIN_OS_EXEC;         je .Lcc_os_exec
    cmp ebx, BUILTIN_OS_EXEC_OUT;     je .Lcc_os_exec_out
    cmp ebx, BUILTIN_OS_STR_MARK;     je .Lcc_os_str_mark
    cmp ebx, BUILTIN_OS_STR_REWIND;   je .Lcc_os_str_rewind
    cmp ebx, BUILTIN_OS_STR_ALLOC;    je .Lcc_os_str_alloc
    cmp ebx, BUILTIN_OS_PTR_TO_STR;   je .Lcc_os_ptr_to_str
    cmp ebx, BUILTIN_ADDR_OF;         je .Lcc_addr_of
    cmp ebx, BUILTIN_FN_PTR;          je .Lcc_fn_ptr
    cmp ebx, BUILTIN_INB;             je .Lcc_inb
    cmp ebx, BUILTIN_OUTB;            je .Lcc_outb
    cmp ebx, BUILTIN_ASM;             je .Lcc_asm
    cmp ebx, BUILTIN_NET_SET_NONBLOCK;je .Lcc_net_set_nb
    cmp ebx, BUILTIN_NET_PEER_IPV4;   je .Lcc_net_peer_ipv4
    cmp ebx, BUILTIN_NET_EPOLL_CREATE;je .Lcc_net_ep_create
    cmp ebx, BUILTIN_NET_EPOLL_ADD;   je .Lcc_net_ep_add
    cmp ebx, BUILTIN_NET_EPOLL_MOD;   je .Lcc_net_ep_mod
    cmp ebx, BUILTIN_NET_EPOLL_DEL;   je .Lcc_net_ep_del
    cmp ebx, BUILTIN_NET_EPOLL_WAIT;  je .Lcc_net_ep_wait
    cmp ebx, BUILTIN_SYNC_SPAWN;      je .Lcc_sync_spawn
    cmp ebx, BUILTIN_SYNC_JOIN;       je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_NEW; je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_LOAD;je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_ATOMIC_STORE;je .Lcc_sync_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_ADD; je .Lcc_sync_2
    cmp ebx, BUILTIN_SYNC_ATOMIC_CAS; je .Lcc_sync_3
    cmp ebx, BUILTIN_SYNC_ATOMIC_FREE;je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_NEW;  je .Lcc_sync_0
    cmp ebx, BUILTIN_SYNC_MUTEX_LOCK; je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_UNLOCK;je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_MUTEX_FREE; je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_NEW;   je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_SEND;  je .Lcc_sync_2
    cmp ebx, BUILTIN_SYNC_CHAN_RECV;  je .Lcc_sync_chan_recv
    cmp ebx, BUILTIN_SYNC_CHAN_CLOSE; je .Lcc_sync_1
    cmp ebx, BUILTIN_SYNC_CHAN_FREE;  je .Lcc_sync_1
    cmp ebx, BUILTIN_JSON_VALIDATE
    jb .Lcc_not_jr
    cmp ebx, BUILTIN_JSON_COUNT_MATCHES
    jbe .Lcc_json_op
    cmp ebx, BUILTIN_REGEX_TEST
    jb .Lcc_not_jr
    cmp ebx, BUILTIN_REGEX_SPLIT
    jbe .Lcc_regex_op
    cmp ebx, BUILTIN_NET_SHUTDOWN;    je .Lcc_net_shutdown
    cmp ebx, BUILTIN_OS_CPU_COUNT;    je .Lcc_se_0arg
    cmp ebx, BUILTIN_OS_PLATFORM;     je .Lcc_os_platform
    cmp ebx, BUILTIN_OS_ARCH;         je .Lcc_os_arch
    cmp ebx, BUILTIN_OS_KILL;         je .Lcc_os_kill
    cmp ebx, BUILTIN_OS_TEMP_DIR;     je .Lcc_os_temp_dir
    cmp ebx, BUILTIN_CRYPTO_SHA256;   je .Lcc_se_1arg
    cmp ebx, BUILTIN_CRYPTO_SHA256_B; je .Lcc_se_buf_len
    cmp ebx, BUILTIN_CRYPTO_MD5;      je .Lcc_se_1arg
    cmp ebx, BUILTIN_CRYPTO_MD5_B;    je .Lcc_se_buf_len
    cmp ebx, BUILTIN_CRYPTO_HMAC256;  je .Lcc_se_2arg
    cmp ebx, BUILTIN_CRYPTO_RAND_B;   je .Lcc_se_buf_len
    cmp ebx, BUILTIN_ENC_B64_ENC;     je .Lcc_se_1arg
    cmp ebx, BUILTIN_ENC_B64_DEC;     je .Lcc_se_1arg_opt
    cmp ebx, BUILTIN_ENC_HEX_ENC;     je .Lcc_se_1arg
    cmp ebx, BUILTIN_ENC_HEX_DEC;     je .Lcc_se_1arg_opt
    cmp ebx, BUILTIN_TIME_NOW_NS;     je .Lcc_se_0arg
    cmp ebx, BUILTIN_TIME_UNIX_MS;    je .Lcc_se_0arg
    cmp ebx, BUILTIN_TIME_UNIX_SEC;   je .Lcc_se_0arg
    cmp ebx, BUILTIN_TIME_SLEEP_US;   je .Lcc_se_1arg
    cmp ebx, BUILTIN_RAND_SEED;       je .Lcc_se_1arg
    cmp ebx, BUILTIN_RAND_U64;        je .Lcc_se_0arg
    cmp ebx, BUILTIN_RAND_I64;        je .Lcc_se_0arg
    cmp ebx, BUILTIN_RAND_RANGE;      je .Lcc_se_2arg
    cmp ebx, BUILTIN_RAND_F64;        je .Lcc_se_0arg
    cmp ebx, BUILTIN_RAND_SECURE_U64; je .Lcc_se_0arg
    cmp ebx, BUILTIN_PATH_JOIN;       je .Lcc_se_2arg
    cmp ebx, BUILTIN_PATH_BASENAME;   je .Lcc_se_1arg
    cmp ebx, BUILTIN_PATH_DIRNAME;    je .Lcc_se_1arg
    cmp ebx, BUILTIN_PATH_EXT;        je .Lcc_se_1arg
    cmp ebx, BUILTIN_PROD_BASE;       jb .Lcc_not_jr
    cmp ebx, BUILTIN_PROD_LAST;       jbe .Lcc_prod_ext
.Lcc_not_jr:

    mov rax, rbx
    shl rax, FN_SHIFT
    add rax, qword ptr [rip + g_fns]
    # Non-fused call to `async function`: spawn concurrent OS task -> Future<T> handle!
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_ASYNC
    jz .Lcc_sync_user_call
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_FN_ASYNC
    jnz .Lcc_sync_user_call
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA] # argc
    cmp r14d, 0; je .Lcc_as_0
    cmp r14d, 1; je .Lcc_as_1
    # Multi-arg (2..6 args): pack into 48B stack buffer, pass rcx = rsp
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8; mov edi, 48; call emit_u8
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r15d, r15d
.Lcc_as_mloop:
    cmp r13, -1; je .Lcc_as_mgo
    cmp r15d, 6; jae .Lcc_as_mgo
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r15d * 8]; call emit_u8       # mov [rsp + k*8], rax
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lcc_as_mloop
.Lcc_as_mgo:
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x14; call emit_u8; mov edi, 0x24; call emit_u8 # mov rdx, [rsp]
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xE1; call emit_u8 # mov rcx, rsp
    jmp .Lcc_as_do
.Lcc_as_0:
    mov edi, 0x31; call emit_u8; mov edi, 0xD2; call emit_u8 # xor edx, edx
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8 # xor ecx, ecx
    jmp .Lcc_as_do
.Lcc_as_1:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC2; call emit_u8 # mov rdx, rax
    mov edi, 0x31; call emit_u8; mov edi, 0xC9; call emit_u8 # xor ecx, ecx
.Lcc_as_do:
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x35; call emit_u8 # lea rsi, [rip + fn]
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx; call patch_add
    mov edi, 0x31; call emit_u8; mov edi, 0xFF; call emit_u8 # xor edi, edi (op=0: spawn)
    mov edi, HELPER_SYNC_OP; mov esi, HBIT2_SYNC_OP; call emit_call_helper2
    cmp r14d, 2; jb .Lce_ret
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8; mov edi, 48; call emit_u8
    jmp .Lce_ret

.Lcc_sync_user_call:
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcc_extern_call
    # Count total ABI words (sret + params, slices take 2) -> if > 6, use unlimited stack-spill path!
    xor ecx, ecx
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jz 1f
    mov ecx, 1
1:  mov edx, dword ptr [rax + FN_OFF_NODE]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rdx + NODE_OFF_A]
2:  cmp rdx, -1; je 3f
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    inc ecx
    movzx r8d, byte ptr [rdx + NODE_OFF_TYPE]
    # A direct call to a scalar C export must use the same XMM register
    # sequence as a native caller. Integer-only calls keep the fast path.
    cmp r8d, TY_F32; jb 21f
    cmp r8d, TY_F64; ja 22f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXPORT_C
    jz 21f
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET | FLAG_FN_SLICE_PARAMS
    jz .Lcc_sysv_call
    jmp 21f
22: cmp r8d, TY_SLICE_BASE; jb 21f
    cmp r8d, TY_ARRAY_BASE; jae 21f
    inc ecx
21: movsxd rdx, dword ptr [rdx + NODE_OFF_NEXT]
    jmp 2b
3:  cmp ecx, 6
    ja .Lcc_many_args
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jnz .Lcc_args_sret
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SLICE_PARAMS
    jnz .Lcc_args_slices
    mov eax, dword ptr [r12 + NODE_OFF_EXTRA]
    cmp eax, 0; je .Lcc_emit_call
    cmp eax, 1; je .Lcc_arg1_fast
    cmp eax, 2; je .Lcc_arg2_try
    jmp .Lcc_args_stack

.Lcc_extern_call:
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_X64
    jne .Lcc_sysv_call
    # The PE writer groups referenced declarations by DLL before patching.
    mov dword ptr [rax + FN_OFF_CODE_OFF], -1
    lea rdi, [rip + .Lwin_call_frame]
    mov esi, .Lwin_call_frame_end - .Lwin_call_frame
    call emit_bytes
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                          # argument position
    xor r15d, r15d                          # positions using XMM registers
.Lcc_win_eval:
    cmp r13, -1
    je .Lcc_win_regs
    mov rdi, r13
    call cg_emit_expr
    # Evaluate left to right into home slots 0..3 and stack slots 4..15.
    mov edi, 0x24448948                     # mov [rsp + disp8], rax
    call emit_u32
    lea edi, [r14 * 8]
    call emit_u8
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_TYPE]
    cmp eax, TY_F32; je 1f
    cmp eax, TY_F64; jne 2f
1:  bts r15d, r14d
2:  inc r14d
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp .Lcc_win_eval
.Lcc_win_regs:
    xor r13d, r13d
.Lcc_win_load:
    cmp r13d, r14d
    jae .Lcc_win_call
    cmp r13d, 4
    jae .Lcc_win_call
    bt r15d, r13d
    jc .Lcc_win_xmm
    lea rax, [rip + .Lwin_arg_loads]
    mov edi, dword ptr [rax + r13 * 4]
    call emit_u32
    jmp .Lcc_win_disp
.Lcc_win_xmm:
    mov edi, 0x447E0FF3                     # movq xmmN, [rsp + disp8]
    mov eax, r13d
    shl eax, 27
    or edi, eax
    call emit_u32
    mov edi, 0x24
    call emit_u8
.Lcc_win_disp:
    lea edi, [r13 * 8]
    call emit_u8
    inc r13d
    jmp .Lcc_win_load
.Lcc_win_call:
    mov edi, 0xFF; call emit_u8             # call qword ptr [rip + IAT slot]
    mov edi, 0x15; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r14d; mov esi, PATCH_EXTERN; mov edx, ebx; xor ecx, ecx
    call patch_add
    lea rdi, [rip + .Lwin_call_restore]
    mov esi, .Lwin_call_restore_end - .Lwin_call_restore
    call emit_bytes
    jmp .Lcc_ext_ret_ext

# System V AMD64: independent integer and floating-point register sequences.
.Lcc_sysv_call:
    call .Lcc_obj_frame
    mov r14d, dword ptr [r12 + NODE_OFF_EXTRA]  # N = arg count
    test r14d, r14d
    jz .Lcc_ext_do_call_0

    # Pass 1: count int_regs (<=6), flt_regs (<=8), and stack overflow args (stk_cnt)
    xor r8d, r8d                            # int_cnt
    xor r9d, r9d                            # flt_cnt
    xor r10d, r10d                          # stk_cnt
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_ext_cnt_loop:
    cmp r13, -1; je .Lcc_ext_cnt_done
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_F64; je 1f
    cmp ecx, TY_F32; je 1f
    cmp r8d, 6; jae 2f
    inc r8d; jmp 3f
1:  cmp r9d, 8; jae 2f
    inc r9d; jmp 3f
2:  inc r10d
3:  movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_cnt_loop
.Lcc_ext_cnt_done:
    # stk_even = (stk_cnt + 1) & ~1; total_slots = (stk_even + int_cnt + flt_cnt + 1) & ~1
    lea r15d, [r10d + 1]
    and r15d, -2                            # r15d = stk_even
    lea eax, [r15d + r8d]
    add eax, r9d
    inc eax
    and eax, -2
    shl eax, 3                              # eax = total_bytes (16B aligned)

    # Use the aligned call frame size for temporary argument offsets.
    # A C export called from Luma may have more than 16 parameters.
    sub rsp, rax
    push r10                                # [rsp+24] = stk_cnt
    push r9                                 # [rsp+16] = flt_cnt
    push r8                                 # [rsp+8]  = int_cnt
    push rax                                # [rsp+0]  = total_bytes

    lea r11, [rsp + 32]
    xor ecx, ecx                            # i
    xor edx, edx                            # cur_int
    xor r10d, r10d                          # cur_flt
    xor r14d, r14d                          # cur_stk
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_ext_off_loop:
    cmp r13, -1; je .Lcc_ext_off_done
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    cmp esi, TY_F64; je 1f
    cmp esi, TY_F32; je 1f
    cmp edx, 6; jae 2f
    lea esi, [r15d + edx]
    inc edx; jmp 3f
1:  cmp r10d, 8; jae 2f
    lea esi, [r15d + r8d]
    add esi, r10d
    inc r10d; jmp 3f
2:  mov esi, r14d
    inc r14d
3:  shl esi, 3
    mov dword ptr [r11 + rcx * 4], esi
    inc ecx
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_off_loop
.Lcc_ext_off_done:
    # Emit: sub rsp, total_bytes
    mov eax, dword ptr [rsp]
    cmp eax, 128; jae .Lcc_ext_sub32
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xEC; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcc_ext_eval_init
.Lcc_ext_sub32:
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    pop rdi; call emit_u32

.Lcc_ext_eval_init:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d                          # i = 0
.Lcc_ext_eval_loop:
    cmp r13, -1; je .Lcc_ext_load_regs
    push r14
    mov rdi, r13
    call cg_emit_expr
    pop r14
    mov eax, dword ptr [rsp + 32 + r14 * 4]
    cmp eax, 128; jae .Lcc_ext_st32
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x44; call emit_u8; mov edi, 0x24; call emit_u8
    pop rdi; call emit_u8
    jmp .Lcc_ext_enext
.Lcc_ext_st32:
    push rax
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x84; call emit_u8; mov edi, 0x24; call emit_u8
    pop rdi; call emit_u32
.Lcc_ext_enext:
    inc r14d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ext_eval_loop

.Lcc_ext_load_regs:
    pop r13                                 # total_bytes
    pop r14                                 # int_cnt (0..6)
    pop r8                                  # flt_cnt (0..8)
    pop r9                                  # stk_cnt
    add rsp, r13
    push r9                                 # [rsp+16] = stk_cnt
    push r8                                 # [rsp+8]  = flt_cnt
    push r13                                # [rsp+0]  = total_bytes

    # Load int_cnt integer register args into rdi..r9
    xor ecx, ecx
.Lcc_ext_ld_loop:
    cmp ecx, r14d; jae .Lcc_ext_ld_xmm
    push rcx
    lea eax, [r15d + ecx]
    shl eax, 3
    push rax
    lea rdx, [rip + .Lext_reg_rex]
    movzx edi, byte ptr [rdx + rcx]
    call emit_u8
    mov edi, 0x8B; call emit_u8
    pop rax
    pop rcx
    push rcx
    push rax
    lea rdx, [rip + .Lext_reg_mod]
    movzx edi, byte ptr [rdx + rcx]
    cmp eax, 128; jb 1f
    add edi, 0x40
1:  call emit_u8
    mov edi, 0x24; call emit_u8
    pop rax
    cmp eax, 128; jae 2f
    mov edi, eax; call emit_u8
    jmp 3f
2:  mov edi, eax; call emit_u32
3:  pop rcx
    inc ecx
    jmp .Lcc_ext_ld_loop

    # Load flt_cnt float register args into xmm0..xmm7 via movq xmmJ, [rsp + disp]
.Lcc_ext_ld_xmm:
    mov r8, qword ptr [rsp + 8]             # flt_cnt
    xor ecx, ecx
.Lcc_ext_lx_loop:
    cmp ecx, r8d; jae .Lcc_ext_pre_call
    push rcx
    push r8
    lea eax, [r15d + r14d]
    add eax, ecx
    shl eax, 3                              # disp = (stk_even + int_cnt + j) * 8
    push rax
    mov edi, 0xF3; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8
    mov eax, dword ptr [rsp]
    mov edi, dword ptr [rsp + 16]; shl edi, 3; or edi, 0x44
    cmp eax, 128; jb 1f
    add edi, 0x40
1:  call emit_u8
    mov edi, 0x24; call emit_u8
    pop rax
    cmp eax, 128; jae 2f
    mov edi, eax; call emit_u8
    jmp 3f
2:  mov edi, eax; call emit_u32
3:  pop r8
    pop rcx
    inc ecx
    jmp .Lcc_ext_lx_loop

.Lcc_ext_pre_call:
    pop r13                                 # total_bytes
    pop r8                                  # flt_cnt
    pop r14                                 # stk_cnt
    test r14d, r14d
    jnz .Lcc_ext_call_with_stack
    cmp r13d, 128; jae 1f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u8
    jmp .Lcc_ext_do_call
1:  mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u32
    jmp .Lcc_ext_do_call

.Lcc_ext_call_with_stack:
    push r8
    mov edi, 0xB8; call emit_u8             # mov eax, flt_cnt (variadic ABI)
    pop rdi; call emit_u32
    call .Lcc_sysv_emit_call
    cmp r13d, 128; jae 1f
    mov edi, 0x48; call emit_u8; mov edi, 0x83; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u8
    jmp .Lcc_sysv_restore
1:  mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, r13d; call emit_u32
    jmp .Lcc_sysv_restore

.Lcc_ext_do_call_0:
    xor r8d, r8d
.Lcc_ext_do_call:
    test r8d, r8d
    jnz 1f
    mov edi, 0x31; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp 2f
1:  push r8
    mov edi, 0xB8; call emit_u8
    pop rdi; call emit_u32
2:  call .Lcc_sysv_emit_call
    jmp .Lcc_sysv_restore

.Lcc_sysv_emit_call:
    mov edi, 0xE8; call emit_u8
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, PATCH_CALL_FN
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz 1f
    mov esi, PATCH_EXTERN
1:  mov edi, r14d; mov edx, ebx; xor ecx, ecx
    jmp patch_add

.Lcc_sysv_restore:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne .Lcc_ext_ret_ext
    mov edi, 0x5C; call emit_u8             # pop rsp
.Lcc_ext_ret_ext:
    # Sign/zero-extend narrow integer returns or move float return from xmm0 -> rax
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    cmp eax, TY_F64;  je .Lce_ret_f64
    cmp eax, TY_F32;  je .Lce_ret_f32
    cmp eax, TY_I8;   je .Lce_ret_i8
    cmp eax, TY_I16;  je .Lce_ret_i16
    cmp eax, TY_I32;  je .Lce_ret_i32
    cmp eax, TY_U8;   je .Lce_ret_u8
    cmp eax, TY_BOOL; je .Lce_ret_u8
    cmp eax, TY_U16;  je .Lce_ret_u16
    cmp eax, TY_U32;  je .Lce_ret_u32
    jmp .Lce_ret
.Lce_ret_f64:
    # movq rax, xmm0 (66 48 0F 7E C0)
    mov edi, 0x66; call emit_u8; mov edi, 0x48; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_f32:
    # movd eax, xmm0 (66 0F 7E C0)
    mov edi, 0x66; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x7E; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i8:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xBE; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i16:
    mov edi, 0x48; call emit_u8; mov edi, 0x0F; call emit_u8; mov edi, 0xBF; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_i32:
    mov edi, 0x48; call emit_u8; mov edi, 0x63; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u8:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u16:
    mov edi, 0x0F; call emit_u8; mov edi, 0xB7; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret
.Lce_ret_u32:
    mov edi, 0x89; call emit_u8; mov edi, 0xC0; call emit_u8
    jmp .Lce_ret

.Lcc_arg1_fast:
    # 1-arg zero-push call: eval arg0 -> mov rdi, rax -> call
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    mov edi, 7
    call cg_rax_take                        # mov rdi, rax
    jmp .Lcc_emit_call

.Lcc_arg2_try:
    # 2-arg zero-push call if arg1 is a register-allocated ident or int
    mov r13, qword ptr [r12 + NODE_OFF_A]   # arg0 idx
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r14, dword ptr [rax + NODE_OFF_NEXT] # arg1 idx
    mov rcx, r14; shl rcx, NODE_SHIFT; add rcx, qword ptr [rip + g_nodes]
    cmp dword ptr [rcx + NODE_OFF_KIND], NODE_IDENT
    jne .Lcc_args_stack
    mov edi, dword ptr [rcx + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0
    jl .Lcc_args_stack
    push rax                                # r_arg1
    mov rdi, r13; call cg_emit_expr
    mov edi, 7
    call cg_rax_take                        # mov rdi, rax
    pop rsi                                 # r_arg1 -> mov rsi, r_arg1 (8B /r with reg=6(rsi))
    mov edi, 0x8B; mov edx, 6; call emit_rex_op_rm
    jmp .Lcc_emit_call

.Lcc_args_slices:
    # Fast zero-push path: reg-allocated slices, fixed stack arrays, callee-saved scalars, spilled
    # scalars, integer constants, and up to ONE call-free scalar expression moved directly into rdi..r9
    sub rsp, 16                             # [rsp+0] = expr_node_idx (-1), [rsp+8] = expr_abi_idx
    mov qword ptr [rsp + 0], -1
    mov qword ptr [rsp + 8], -1
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_asf_chk:
    cmp r13, -1; je .Lcc_asf_emit
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov edx, dword ptr [rax + NODE_OFF_KIND]
    cmp edx, NODE_INT; je .Lcc_asf_chk_imm
    cmp edx, NODE_IDENT; jne .Lcc_asf_chk_expr
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1; jb 11f
    cmp edx, TY_SLICE_BASE; jb .Lcc_asf_fail
11: cmp edx, TY_ARRAY_BASE
    jae .Lcc_asf_chk_arr
    cmp edx, TY_SLICE_BASE
    jae .Lcc_asf_chk_sl
    # Scalar ident in callee-saved reg (4..8) or stack slot (< 0, not dead)?
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    pop r8
    cmp eax, -0x1000000; je .Lcc_asf_fail
    cmp eax, 0; jl .Lcc_asf_sc_ok
    cmp eax, 4; jl .Lcc_asf_fail
.Lcc_asf_sc_ok:
    inc r14d
    cmp r14d, 6; ja .Lcc_asf_fail
    movsxd r13, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_expr:
    # Allow at most 1 call-free scalar expression (evaluated first into its ABI reg)
    cmp qword ptr [rsp + 0], -1; jne .Lcc_asf_fail
    movzx edx, byte ptr [rax + NODE_OFF_TYPE]
    cmp edx, TY_I64; jb .Lcc_asf_fail
    cmp edx, TY_F64; ja .Lcc_asf_fail
    push rax
    mov rdi, r13; call cg_node_has_call
    pop r8
    test eax, eax; jnz .Lcc_asf_fail
    cmp r14d, 6; jae .Lcc_asf_fail
    mov qword ptr [rsp + 0], r13
    mov qword ptr [rsp + 8], r14
    inc r14d
    movsxd r13, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_imm:
    inc r14d
    cmp r14d, 6; ja .Lcc_asf_fail
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_arr:
    cmp edx, TY_ARRAY_BASE + 16; jae .Lcc_asf_fail
    add r14d, 2
    cmp r14d, 6; ja .Lcc_asf_fail
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
.Lcc_asf_chk_sl:
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 4; jl 1f
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    cmp eax, 4; jl 1f
    pop r8
    add r14d, 2
    cmp r14d, 6; ja .Lcc_asf_fail
    movsxd r13, dword ptr [r8 + NODE_OFF_NEXT]
    jmp .Lcc_asf_chk
1:  pop r8
.Lcc_asf_fail:
    add rsp, 16
    jmp .Lcc_as_slow

.Lcc_asf_emit:
    # Evaluate the single expression arg (if any) FIRST before populating other ABI regs
    mov rdi, qword ptr [rsp + 0]
    cmp rdi, -1; je .Lcc_asf_e_start
    call cg_emit_expr
    mov r14, qword ptr [rsp + 8]
    # mov abi_reg(r14), rax (REX(48|abi_hi) 89 (C0|abi_r3))
    lea rcx, [rip + .Labi_hi]; movzx edi, byte ptr [rcx + r14]; or edi, 0x48; call emit_u8
    mov edi, 0x89; call emit_u8
    lea rcx, [rip + .Labi_r3]; movzx edi, byte ptr [rcx + r14]; or edi, 0xC0; call emit_u8
.Lcc_asf_e_start:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_asf_el:
    cmp r13, -1; je .Lcc_asf_done
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    push rax
    cmp r13, qword ptr [rsp + 8]            # skip already-evaluated expr arg (rsp shifted +8)
    jne 13f
    inc r14d
    jmp 2f
13: cmp dword ptr [rax + NODE_OFF_KIND], NODE_INT
    jne .Lcc_asf_e_id
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_hw_imm
    inc r14d
    jmp 2f
.Lcc_asf_e_id:
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1; jb 11f
    cmp edx, TY_SLICE_BASE; jb .Lcc_asf_e_abort
11: cmp edx, TY_ARRAY_BASE
    jae .Lcc_asf_e_arr
    cmp edx, TY_SLICE_BASE
    jae .Lcc_asf_e_sl
    # Scalar ident (reg 4..8 or stack slot [rbp + off])
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl .Lcc_asf_e_stk
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
    jmp 2f
.Lcc_asf_e_stk:
    # mov abi_hw, qword ptr [rbp + off] (REX 8B ModRM(mod=10, reg=abi_r3, rm=5) disp32)
    push rax
    lea rcx, [rip + .Labi_hi]; movzx edi, byte ptr [rcx + r14]; shl edi, 2; or edi, 0x48
    call emit_u8
    mov edi, 0x8B; call emit_u8
    lea rcx, [rip + .Labi_r3]; movzx edi, byte ptr [rcx + r14]; shl edi, 3; or edi, 0x85
    call emit_u8
    pop rdi; call emit_u32
    inc r14d
    jmp 2f
.Lcc_asf_e_arr:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    lea rcx, [rip + .Labi_hw]; movzx edi, byte ptr [rcx + r14]
    call cg_emit_lea_rbp
    inc r14d
    mov rax, qword ptr [rsp]
    mov esi, dword ptr [rax + NODE_OFF_TYPE]
    shr esi, 16
    lea rcx, [rip + .Labi_hw]; movzx edi, byte ptr [rcx + r14]
    call emit_mov_hw_imm
    inc r14d
    jmp 2f
.Lcc_asf_e_sl:
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
    mov rax, qword ptr [rsp]
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_get_var_loc
    mov edi, r14d
    mov esi, eax
    call emit_mov_abi_from_reg
    inc r14d
2:  pop rax
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_asf_el
.Lcc_asf_e_abort:
    pop rax
    jmp .Lcc_asf_fail
.Lcc_asf_done:
    add rsp, 16
    jmp .Lcc_emit_call

.Lcc_args_sret:
    # If callee returns Vec<T>/StringBuilder/Map/Set, free any previous temp slot buffer before call
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb 1f
    cmp eax, TY_SLICE_BASE; jae 1f
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper
1:  cmp r12, qword ptr [rip + cg_dest_node]; jne .Lcc_sret_temp
    mov esi, dword ptr [rip + cg_dest_off]
    test esi, esi; jnz .Lcc_sret_local
    xor edi, edi; call cg_load_var_rax
    jmp .Lcc_sret_push
.Lcc_sret_temp:
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax
.Lcc_sret_local:
    xor edi, edi
    call cg_emit_lea_rbp
.Lcc_sret_push:
    mov edi, 0x50; call emit_u8             # push &sret_temp as arg 0
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov r14d, 1
    xor r15d, r15d
    jmp .Lcc_as_loop

.Lcc_as_slow:
    # Arrays/Vecs passed to slice params become (ptr, len); slices forward (ptr, len)
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
    xor r15d, r15d
.Lcc_as_loop:
    cmp r13, -1
    je .Lcc_pop_args
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_VEC_BASE + 1
    jb .Lcc_as_scalar
    cmp edx, TY_SLICE_BASE
    jb .Lcc_as_chk_vec
    cmp edx, TY_ARRAY_BASE + 16
    jae .Lcc_as_scalar
    cmp edx, TY_ARRAY_BASE
    jb .Lcc_as_slice
    push rcx
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    mov esi, eax
    xor edi, edi
    call cg_emit_lea_rbp                    # lea rax, [rbp + array]
    mov edi, 0x50; call emit_u8
    mov edi, 0xB8; call emit_u8             # mov eax, N
    pop rdi
    shr edi, 16
    call emit_u32
    mov edi, 0x50; call emit_u8
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_chk_vec:
    cmp r15d, 8
    jae .Lcc_as_scalar
    mov r8, rbx; shl r8, FN_SHIFT; add r8, qword ptr [rip + g_fns]
    movzx r8d, byte ptr [r8 + FN_OFF_PTYPES + r15]
    cmp r8d, TY_SLICE_BASE; jb .Lcc_as_scalar
    cmp r8d, TY_ARRAY_BASE; jae .Lcc_as_scalar
    # Coerce Vec<T> -> slice (ptr, len)
    mov rdi, r13; call cg_emit_expr         # rax = &vec
    mov edi, 0xFF; call emit_u8; mov edi, 0x30; call emit_u8             # push [rax] (ptr)
    mov edi, 0xFF; call emit_u8; mov edi, 0x70; call emit_u8; mov edi, 0x08; call emit_u8 # push [rax+8] (len)
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_slice:
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_load_var_rax
    mov edi, 0x50; call emit_u8
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    inc edi
    call cg_load_var_rax
    mov edi, 0x50; call emit_u8
    add r14d, 2
    jmp .Lcc_as_next
.Lcc_as_scalar:
    mov rdi, r13
    call cg_emit_expr
    mov edi, 0x50; call emit_u8
    inc r14d
.Lcc_as_next:
    inc r15d
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_as_loop

.Lcc_args_stack:
    # Arguments up to the last one that needs code are evaluated in order: all but that last
    # one are pushed, it goes straight to its register. Remaining arguments
    # are simple moves from constants, registers or scalar frame slots.
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 6
    ja .Lcc_args_push_all
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
    xor r15d, r15d                          # number of arguments up to the last complex one
1:  cmp r13, -1
    je 2f
    inc r14d
    mov rdi, r13
    call cg_arg_simple
    test eax, eax
    jnz 3f
    mov r15d, r14d
3:  shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 1b
2:  mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
4:  cmp r14d, r15d
    jae 5f
    mov rdi, r13
    call cg_emit_expr
    lea eax, [r14 + 1]
    cmp eax, r15d
    je 6f
    call cg_rax_push
    jmp 7f
6:  lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    call cg_rax_take
7:  inc r14d
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 4b
5:  lea r14d, [r15 - 2]
1:  test r14d, r14d
    js 2f
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    call emit_pop_hw
    dec r14d
    jmp 1b
2:  mov r14d, r15d
1:  cmp r13, -1
    je .Lcc_emit_call
    lea rcx, [rip + .Labi_hw]
    movzx edi, byte ptr [rcx + r14]
    mov rax, r13
    shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    je 3f
    mov rsi, qword ptr [rax + NODE_OFF_A]
    call emit_mov_hw_imm
    jmp 4f
3:  push rdi
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax; jns 6f
    mov edx, eax
    pop rsi
    mov edi, 0x8B
    call emit_frame_op                       # mov abi, [rbp + spill]
    jmp 4f
6:  lea rcx, [rip + .Lreg_hw]
    movzx esi, byte ptr [rcx + rax]
    pop rdi
    call emit_mov_hw
4:  inc r14d
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [r13 + NODE_OFF_NEXT]
    jmp 1b

.Lcc_args_push_all:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    xor r14d, r14d
.Lcc_push_loop:
    cmp r13, -1; je .Lcc_pop_args
    mov rdi, r13; call cg_emit_expr
    call cg_rax_push
    inc r14d
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_push_loop
.Lcc_pop_args:
    dec r14d
.Lcc_pop_loop:
    cmp r14d, 0; jl .Lcc_emit_call
    cmp r14d, 0; je .Lp_rdi
    cmp r14d, 1; je .Lp_rsi
    cmp r14d, 2; je .Lp_rdx
    cmp r14d, 3; je .Lp_rcx
    cmp r14d, 4; je .Lp_r8
    cmp r14d, 5; je .Lp_r9
    jmp .Lcc_pop_next
.Lp_rdi: mov edi, 0x5F; call emit_u8; jmp .Lcc_pop_next
.Lp_rsi: mov edi, 0x5E; call emit_u8; jmp .Lcc_pop_next
.Lp_rdx: mov edi, 0x5A; call emit_u8; jmp .Lcc_pop_next
.Lp_rcx: mov edi, 0x59; call emit_u8; jmp .Lcc_pop_next
.Lp_r8:  mov edi, 0x41; call emit_u8; mov edi, 0x58; call emit_u8; jmp .Lcc_pop_next
.Lp_r9:  mov edi, 0x41; call emit_u8; mov edi, 0x59; call emit_u8
.Lcc_pop_next:
    dec r14d
    jmp .Lcc_pop_loop

.Lcc_many_args:
    # Unlimited x86_64 arguments (>6 ABI words: sret/int/ptr/f64/slice):
    # ecx = total_words (>6), rax = FnSym ptr, rbx = fn_idx, r12 = NODE_CALL ptr
    # Caller stack layout (16-byte aligned):
    #   [rsp + 0 .. (n_spill-1)*8]       = stack args (words 6 .. total_words-1)
    #   [rsp + (n_spill + 0..5)*8]       = staged register args rdi, rsi, rdx, rcx, r8, r9
    sub rsp, 32
    # [rsp+0]=n_spill, [rsp+8]=frame_bytes, [rsp+16]=param_cursor, [rsp+24]=word_idx
    lea edx, [ecx - 6]
    mov qword ptr [rsp + 0], rdx            # n_spill = total_words - 6
    mov r8d, ecx
    shl r8d, 3
    add r8d, 15
    and r8d, -16
    mov qword ptr [rsp + 8], r8             # frame_bytes (16B aligned)
    mov edx, dword ptr [rax + FN_OFF_NODE]
    shl rdx, NODE_SHIFT; add rdx, qword ptr [rip + g_nodes]
    mov rdx, qword ptr [rdx + NODE_OFF_A]
    mov qword ptr [rsp + 16], rdx           # param_cursor
    mov qword ptr [rsp + 24], 0             # word_idx = 0

    # If sret returns Vec/SB/Map into a temp slot, free previous temp before sub rsp
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcc_ma_sub
    mov eax, dword ptr [rax + FN_OFF_RET_TYPE]
    movzx eax, al
    cmp eax, TY_SB; jb .Lcc_ma_sub
    cmp eax, TY_SLICE_BASE; jae .Lcc_ma_sub
    mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 7; call cg_emit_lea_rbp
    mov edi, HELPER_VEC_FREE; xor esi, esi; call emit_call_helper

.Lcc_ma_sub:
    call .Lcc_obj_frame
    # sub rsp, frame_bytes (48 81 EC <imm32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xEC; call emit_u8
    mov edi, dword ptr [rsp + 8]; call emit_u32

    # If sret, compute &sret -> rax and store at slot(0) = n_spill * 8
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_FN_SRET
    jz .Lcc_ma_args_init
    cmp r12, qword ptr [rip + cg_dest_node]; jne 1f
    mov esi, dword ptr [rip + cg_dest_off]
    test esi, esi; jnz 2f
    xor edi, edi; call cg_load_var_rax
    jmp 3f
1:  mov rdi, qword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax
2:  xor edi, edi; call cg_emit_lea_rbp
3:  mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x84; call emit_u8; mov edi, 0x24; call emit_u8
    mov edi, dword ptr [rsp + 0]; shl edi, 3; call emit_u32 # mov [rsp + n_spill*8], rax
    mov qword ptr [rsp + 24], 1             # word_idx = 1

.Lcc_ma_args_init:
    mov r13, qword ptr [r12 + NODE_OFF_A]
.Lcc_ma_loop:
    cmp r13, -1; je .Lcc_ma_load_regs
    xor r15d, r15d                          # param_ty
    mov r14, qword ptr [rsp + 16]
    cmp r14, -1; je 1f
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    mov r15d, dword ptr [r14 + NODE_OFF_TYPE]
    movsxd r14, dword ptr [r14 + NODE_OFF_NEXT]
    mov qword ptr [rsp + 16], r14
1:  movzx edx, r15b
    cmp edx, TY_SLICE_BASE; jb .Lcc_ma_scalar
    cmp edx, TY_ARRAY_BASE; jae .Lcc_ma_scalar
    # Slice parameter: coerce fixed array / Vec / slice into two words (ptr, len)
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_TYPE]
    movzx edx, cl
    cmp edx, TY_SLICE_BASE; jb .Lcc_ma_vec
    cmp edx, TY_ARRAY_BASE; jb .Lcc_ma_slice
    # Fixed array
    push rcx
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    mov rdi, qword ptr [rsp + 32]; mov rsi, qword ptr [rsp + 8]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 32]
    mov edi, 0xB8; call emit_u8
    pop rdi; shr edi, 16; call emit_u32
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rsp + 0]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 24]
    jmp .Lcc_ma_next
.Lcc_ma_vec:
    mov rdi, r13; call cg_emit_expr         # rax = &vec
    # Save &vec in r11 (49 89 C3 -> mov r11, rax? no, 49 89 C3 is mov r11, rax! Wait: 49 89 C3 = REX.WB 89 C3 -> mov r11, rax!)
    # Better: push rax; mov rax, [rax]; store ptr; pop rax; mov rax, [rax+8]; store len!
    # Wait: push/pop shifts rsp by 8, so load [rax] into rcx, [rax+8] into rdx, or save in r11 (49 89 C3)!
    mov edi, 0x49; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC3; call emit_u8 # mov r11, rax
    mov edi, 0x49; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x03; call emit_u8 # mov rax, [r11]
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rsp + 0]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 24]
    mov edi, 0x49; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x43; call emit_u8; mov edi, 8; call emit_u8 # mov rax, [r11+8]
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rsp + 0]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 24]
    jmp .Lcc_ma_next
.Lcc_ma_slice:
    push rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; call cg_load_var_rax
    mov rdi, qword ptr [rsp + 32]; mov rsi, qword ptr [rsp + 8]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 32]
    pop rax
    mov edi, dword ptr [rax + NODE_OFF_SYM]; inc edi; call cg_load_var_rax
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rsp + 0]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 24]
    jmp .Lcc_ma_next
.Lcc_ma_scalar:
    mov rdi, r13; call cg_emit_expr
    mov rdi, qword ptr [rsp + 24]; mov rsi, qword ptr [rsp + 0]; call .Lcc_ma_store_rax
    inc qword ptr [rsp + 24]
.Lcc_ma_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lcc_ma_loop

.Lcc_ma_store_rax:
    # Helper: rdi = word_idx, rsi = n_spill -> emit `mov [rsp + off], rax`
    cmp edi, 6; jae 1f
    add edi, esi; jmp 2f
1:  sub edi, 6
2:  shl edi, 3
    push rdi
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8
    mov edi, 0x84; call emit_u8; mov edi, 0x24; call emit_u8
    pop rdi; jmp emit_u32

.Lcc_ma_load_regs:
    # Load rdi, rsi, rdx, rcx, r8, r9 from [rsp + (n_spill + 0..5)*8]
    mov r14d, dword ptr [rsp + 0]; shl r14d, 3
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xBC; call emit_u8; mov edi, 0x24; call emit_u8
    mov edi, r14d; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0xB4; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r14d + 8]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x94; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r14d + 16]; call emit_u32
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x8C; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r14d + 24]; call emit_u32
    mov edi, 0x4C; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x84; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r14d + 32]; call emit_u32
    mov edi, 0x4C; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x8C; call emit_u8; mov edi, 0x24; call emit_u8
    lea edi, [r14d + 40]; call emit_u32
    # Emit call target_fn
    mov edi, 0xE8; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r13d; mov esi, PATCH_CALL_FN; mov edx, ebx; xor ecx, ecx
    call patch_add
    # add rsp, frame_bytes (48 81 C4 <imm32>) — preserves rax return value
    mov edi, 0x48; call emit_u8; mov edi, 0x81; call emit_u8; mov edi, 0xC4; call emit_u8
    mov edi, dword ptr [rsp + 8]; call emit_u32
    add rsp, 32
    jmp .Lcc_obj_return

# Object files can cross the SysV boundary in either direction. Align before
# reserving spill slots so argument seven remains immediately above the return
# address. Standalone executables keep their existing private calling convention.
.Lcc_obj_frame:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    je .Lcc_align_stack
    ret
.Lcc_align_stack:
    lea rdi, [rip + .Lsysv_call_frame]
    mov esi, .Lsysv_call_frame_end - .Lsysv_call_frame
    jmp emit_bytes

.Lcc_emit_call:
    call .Lcc_obj_frame
    mov edi, 0xE8; call emit_u8
    # If calling self inside a parallel binary-rec fn, jump straight to fast f_seq
    cmp rbx, qword ptr [rip + cg_cur_fn_idx]
    jne .Lcc_call_patch
    mov rax, qword ptr [rip + cg_cur_seq_off]
    cmp rax, -1
    je .Lcc_call_patch
    mov rcx, qword ptr [rip + g_code_len]
    add rcx, 4
    sub rax, rcx
    mov edi, eax
    call emit_u32
    jmp .Lcc_obj_return
.Lcc_call_patch:
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi;  call emit_u32
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    mov esi, PATCH_CALL_FN
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jz 1f
    mov esi, PATCH_EXTERN
1:  mov edi, r13d; mov edx, ebx; xor ecx, ecx
    call patch_add
    mov rax, rbx; shl rax, FN_SHIFT; add rax, qword ptr [rip + g_fns]
    test dword ptr [rax + FN_OFF_FLAGS], FLAG_EXTERN
    jnz .Lcc_ext_ret_ext
.Lcc_obj_return:
    cmp qword ptr [rip + g_target], TARGET_OBJ
    jne .Lce_ret
    mov edi, 0x5C; call emit_u8             # pop rsp
    jmp .Lce_ret

.Lcc_print:
    xor r14d, r14d; jmp .Lcc_print_common
.Lcc_println:
    mov r14d, 1
.Lcc_print_common:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov eax, dword ptr [rax + NODE_OFF_TYPE]
    cmp eax, TY_STR
    je .Lcc_p_str
    cmp eax, TY_BOOL
    je .Lcc_p_bool
    cmp eax, TY_U64
    je .Lcc_p_u64
    cmp eax, TY_F64
    je .Lcc_p_f64
    cmp eax, TY_F32
    je .Lcc_p_f32
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_OBJ; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; jne 2f
1:  mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, HELPER_PRINT_I64; mov esi, HBIT_PRINT_I64; call emit_call_helper
    jmp .Lce_ret
2:  mov edi, HELPER_PRINT_I64; mov esi, HBIT_PRINT_I64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_f32:
    lea rdi, [rip + .Lmb_edi_f32_f64]; mov esi, 13; call emit_bytes
.Lcc_p_f64:
    mov edi, HELPER_PRINT_F64; mov esi, HBIT_PRINT_F64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_bool:
    mov edi, HELPER_PRINT_BOOL; mov esi, HBIT_PRINT_BOOL; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_u64:
    cmp qword ptr [rip + g_target], TARGET_X86_64; je 1f
    cmp qword ptr [rip + g_target], TARGET_OBJ; je 1f
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64; je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64; jne 2f
1:  mov edi, 0xBE; call emit_u8; mov edi, r14d; call emit_u32
    mov edi, HELPER_PRINT_U64; mov esi, HBIT_PRINT_U64; call emit_call_helper
    jmp .Lce_ret
2:  mov edi, HELPER_PRINT_U64; mov esi, HBIT_PRINT_U64; call emit_call_helper
    jmp .Lcc_p_nl
.Lcc_p_str:
    mov edi, HELPER_PRINT_STR; mov esi, HBIT_PRINT_STR; call emit_call_helper
.Lcc_p_nl:
    test r14d, r14d; jz .Lce_ret
    mov edi, HELPER_PRINT_NL; mov esi, HBIT_PRINT_NL; call emit_call_helper
    jmp .Lce_ret

.Lcc_mem_read:
    cmp qword ptr [rip + g_target], TARGET_KERNEL
    je 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT; jne 1f
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    cmp eax, 0; jl 1f
    # Direct `mov rax, [r_base]` (1 instruction instead of mov+mov)
    push rax
    lea rcx, [rip + .Lreg_hi]; movzx edi, byte ptr [rcx + rax]; or edi, 0x48; call emit_u8
    mov edi, 0x8B; call emit_u8
    pop rax
    lea rcx, [rip + .Lreg_r3]; movzx edi, byte ptr [rcx + rax]
    cmp edi, 4; je 2f
    cmp edi, 5; je 3f
    call emit_u8
    jmp .Lce_ret
2:  mov edi, 0x04; call emit_u8; mov edi, 0x24; call emit_u8
    jmp .Lce_ret
3:  mov edi, 0x45; call emit_u8; xor edi, edi; call emit_u8
    jmp .Lce_ret
1:  mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    # mov rax, [rax]
    mov edi, 0x48; call emit_u8; mov edi, 0x8B; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_read8:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x0F; call emit_u8; mov edi, 0xB6; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_read16:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x0F; call emit_u8; mov edi, 0xB7; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_read32:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call cg_emit_expr
    mov edi, 0x8B; call emit_u8; mov edi, 0x00; call emit_u8
    jmp .Lce_ret

.Lcc_mem_write:
    # Compute the address first. A value already in a register can be
    # stored straight to [rax]. Other expressions can call or trap.
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call cg_emit_expr
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    cmp dword ptr [rax + NODE_OFF_KIND], NODE_IDENT
    jne .Lcc_store_expr
    cmp dword ptr [rax + NODE_OFF_TYPE], TY_I64
    jne .Lcc_store_expr
    mov edi, dword ptr [rax + NODE_OFF_SYM]
    call cg_get_var_loc
    test eax, eax
    js .Lcc_store_expr
    lea rcx, [rip + .Lreg_hw]
    movzx r14d, byte ptr [rcx + rax]
    mov r15d, r14d
    and r14d, 7
    shl r14d, 3                             # ModRM = (reg & 7) << 3, base rax
    shr r15d, 3
    shl r15d, 2                             # REX.R for r8..r15, only rbx is low
    jmp .Lcc_store_width
.Lcc_store_expr:
    mov edi, 0x50; call emit_u8             # push rax
    mov rdi, r13; call cg_emit_expr
    mov edi, 0x5F; call emit_u8             # pop rdi
    mov r14d, 7                             # ModRM = rax to [rdi]
    xor r15d, r15d
.Lcc_store_width:
    mov ebx, dword ptr [r12 + NODE_OFF_SYM]
    cmp ebx, BUILTIN_MEM_WRITE16; jne 1f
    mov edi, 0x66; call emit_u8
1:  cmp ebx, BUILTIN_MEM_WRITE; jne 2f
    or r15d, 8                              # REX.W for 64-bit stores
2:  test r15d, r15d; jz 3f
    lea edi, [r15 + 0x40]; call emit_u8
3:  mov edi, 0x89                           # mov [base], reg
    cmp ebx, BUILTIN_MEM_WRITE8; jne 4f
    mov edi, 0x88                           # mov [base], reg8
4:  call emit_u8
    mov edi, r14d; call emit_u8
    jmp .Lce_ret

.Lcc_panic:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # mov rdi, rax (48 89 C7); call __rt_panic
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov edi, HELPER_PANIC
    mov esi, HBIT_PANIC
    call emit_call_helper
    jmp .Lce_ret

.Lcc_assert:
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # test rax, rax (48 85 C0); jnz .ok (0F 85 <rel32>)
    mov edi, 0x48; call emit_u8; mov edi, 0x85; call emit_u8; mov edi, 0xC0; call emit_u8
    mov edi, 0x0F; call emit_u8; mov edi, 0x85; call emit_u8
    mov r13, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    cmp dword ptr [r12 + NODE_OFF_EXTRA], 2
    jne 1f
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_emit_expr
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    jmp 2f
1:  lea rdi, [rip + .Lcg_s_assert]; mov esi, 16; call add_rodata_cstr
    mov rbx, rax
    mov edi, 0x48; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x3D; call emit_u8 # lea rdi, [rip + disp32]
    mov r14, qword ptr [rip + g_code_len]
    xor edi, edi; call emit_u32
    mov edi, r14d; mov esi, PATCH_RODATA; mov edx, ebx; xor ecx, ecx; call patch_add
2:  mov edi, HELPER_PANIC; mov esi, HBIT_PANIC; call emit_call_helper
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [r13 + 4]; sub rax, rcx
    mov rdx, qword ptr [rip + g_code_buf]
    mov dword ptr [rdx + r13], eax
    mov qword ptr [rip + cg_rax_end], -1
    jmp .Lce_ret

.Lcc_int_parse:
    # T.parse(s: str) -> Result<T, str> in temp slot NODE_OFF_D
    mov rdi, qword ptr [r12 + NODE_OFF_A]
    call cg_emit_expr
    # mov rdi, rax (48 89 C7)
    mov edi, 0x48; call emit_u8; mov edi, 0x89; call emit_u8; mov edi, 0xC7; call emit_u8
    mov r13d, dword ptr [r12 + NODE_OFF_AUX] # target int type
    # movabs rsi, g_ty_min[r13] (48 BE <imm64>)
    mov edi, 0x48; call emit_u8; mov edi, 0xBE; call emit_u8
    lea rcx, [rip + g_ty_min]; mov rdi, qword ptr [rcx + r13 * 8]; call emit_u64
    # movabs rdx, g_ty_max[r13] (48 BA <imm64>)
    mov edi, 0x48; call emit_u8; mov edi, 0xBA; call emit_u8
    lea rcx, [rip + g_ty_max]; mov rdi, qword ptr [rcx + r13 * 8]; call emit_u64
    # mov ecx, g_ty_unsigned[r13] (B9 <imm32>)
    mov edi, 0xB9; call emit_u8
    lea rcx, [rip + g_ty_unsigned]; movzx edi, byte ptr [rcx + r13]; call emit_u32
    # lea r8, [rbp + slot_off] (4C 8D 85 <disp32>)
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    push rax
    mov edi, 0x4C; call emit_u8; mov edi, 0x8D; call emit_u8; mov edi, 0x85; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_STR_PARSE_INT; xor esi, esi; call emit_call_helper
    jmp .Lce_ret

.Lcc_str_eq:
    mov r14d, HELPER_STR_EQ
    mov r15d, HBIT_STR_EQ
    jmp .Lcc_net_2arg_common
