# compiler/backend/x86_64/modules/builtins_fs_math_json_os.inc — Builtins: fs ext, math, json, regex & os
.Lcc_fs_mkdir:
    mov r14d, 0; jmp .Lcc_fs_path_1arg
.Lcc_fs_rmdir:
    mov r14d, 1; jmp .Lcc_fs_path_1arg
.Lcc_os_chdir:
    mov r14d, 3
.Lcc_fs_path_1arg:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rdx  # rdx = &out_res
    call emit_mov_ecx_op; mov edi, r14d; call emit_u32                             # mov ecx, op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_rename:
    call cg_first_arg_push  # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_to_rsi  # mov rsi, to ; pop rdi (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rdx  # rdx = &out_res
    call emit_mov_ecx_op; mov edi, 2; call emit_u32                                # mov ecx, 2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_is_dir:
    mov r14d, 0; jmp .Lcc_fs_stat_bool
.Lcc_fs_is_file:
    mov r14d, 1
.Lcc_fs_stat_bool:
    call cg_expr_a_to_rdi  # mov rdi, path
    call emit_mov_edx_op; mov edi, r14d; call emit_u32                             # mov edx, op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_file_size:
    call cg_expr_a_to_rdi  # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_res
    call emit_mov_edx_op; mov edi, 2; call emit_u32                                # mov edx, 2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_fs_list_dir:
    call cg_expr_a_to_rdi  # mov rdi, path
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call emit_call_helper2
    jmp .Lce_ret

.Lcc_abs:
    call cg_expr_a
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0xF0BA0F48; call emit_u32
    mov edi, 63; call emit_u8              # btr rax, 63
    jmp .Lce_ret
1:  call emit_and_eax_op
    mov edi, 0x7FFFFFFF; call emit_u32     # and eax, 0x7fffffff
    jmp .Lce_ret
.Lcc_sqrt:
    call cg_expr_a
    mov edi, 0x6E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq xmm0, rax
    mov edi, 0xC0510FF2                     # sqrtsd xmm0, xmm0
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    inc edi                                 # sqrtss xmm0, xmm0
1:  call emit_u32
    mov edi, 0x7E0F4866; call emit_u32
    mov edi, 0xC0; call emit_u8             # movq rax, xmm0
    jmp .Lce_ret

.Lcc_math_pi:
    mov edi, 0xB848; call emit_u16          # movabs rax, PI
    movabs rdi, 0x400921FB54442D18; call emit_u64
    jmp .Lce_ret
.Lcc_math_e:
    mov edi, 0xB848; call emit_u16          # movabs rax, E
    movabs rdi, 0x4005BF0A8B145769; call emit_u64
    jmp .Lce_ret
.Lcc_math_isnan:
.Lcc_math_isinf:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0xF0BA0F48; call emit_u32; mov edi, 63; call emit_u8 # btr rax, 63
    mov edi, 0xB948; call emit_u16; movabs rdi, 0x7FF0000000000000; call emit_u64
    mov edi, 0xC83948; call emit_u24  # cmp rax, rcx (48 39 C8)
    jmp 2f
1:  movabs rdi, 0x3D7FFFFFFF25; call emit_u64; mov edi, 0x7F80; call emit_u16
2:  mov edi, 0x970F                     # seta al
    cmp ebx, BUILTIN_MATH_IS_NAN; je 3f
    mov edi, 0x940F                     # sete al
3:  call emit_u16; mov edi, 0xC0B60FC0; call emit_u32  # movzx eax, al (0F B6 C0)
    jmp .Lce_ret
.Lcc_math_minmax:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_expr_push  # push a
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # rax = b
    movabs rdi, 0x4866C16E0F486659; call emit_u64; mov edi, 0xC86E0F; call emit_u24  # pop rcx (a) ; movq xmm0, rcx (a) ; movq xmm1, rax (b)
    # NaN-propagating, -0.0 < +0.0 min/max matching ARM64 fmin/fmax (#114)
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 3f
    cmp ebx, BUILTIN_MATH_MIN; jne 1f
    lea rdi, [rip + .Lmm_min_f64]; mov esi, .Lmm_min_f64_end - .Lmm_min_f64; jmp 5f
1:  lea rdi, [rip + .Lmm_max_f64]; mov esi, .Lmm_max_f64_end - .Lmm_max_f64; jmp 5f
3:  cmp ebx, BUILTIN_MATH_MIN; jne 4f
    lea rdi, [rip + .Lmm_min_f32]; mov esi, .Lmm_min_f32_end - .Lmm_min_f32; jmp 5f
4:  lea rdi, [rip + .Lmm_max_f32]; mov esi, .Lmm_max_f32_end - .Lmm_max_f32
5:  call emit_bytes
    mov edi, 0x7E0F4866; call emit_u32; mov edi, 0xC0; call emit_u8 # movq rax, xmm0
    jmp .Lce_ret
.Lcc_math_u:
    call cg_expr_a
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    movabs rdi, 0x5A0FF3C06E0F4866; call emit_u64; mov edi, 0xF4866C0; call emit_u32; mov edi, 0xC07E; call emit_u16  # movq xmm0, rax ; cvtss2sd xmm0, xmm0 ; movq rax, xmm0
1:  call emit_mov_rsi_rax  # mov rsi, rax (48 89 C6)
    xor edx, edx
    call .Lcc_math_op_id
    push rax
    mov edi, 0xBF; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call emit_call_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lce_ret
    movabs rdi, 0x5A0FF2C06E0F4866; call emit_u64; mov edi, 0xF4866C0; call emit_u32; mov edi, 0xC07E; call emit_u16  # movq xmm0, rax ; cvtsd2ss xmm0, xmm0 ; movq rax, xmm0
    jmp .Lce_ret
.Lcc_math_b:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    movabs rdi, 0x5A0FF3C06E0F4866; call emit_u64; mov edi, 0xF4866C0; call emit_u32; mov edi, 0xC07E; call emit_u16
1:  call emit_push_rax         # push a (f64 bits)
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    movabs rdi, 0x5A0FF3C06E0F4866; call emit_u64; mov edi, 0xF4866C0; call emit_u32; mov edi, 0xC07E; call emit_u16
2:  mov edi, 0x5EC28948; call emit_u32  # mov rdx, rax (b) ; pop rsi (a)
    call .Lcc_math_op_id
    push rax
    mov edi, 0xBF; call emit_u8
    pop rdi; call emit_u32
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call emit_call_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lce_ret
    movabs rdi, 0x5A0FF2C06E0F4866; call emit_u64; mov edi, 0xF4866C0; call emit_u32; mov edi, 0xC07E; call emit_u16
    jmp .Lce_ret
.Lcc_math_op_id:
    xor eax, eax
    cmp ebx, BUILTIN_MATH_FLOOR; je 9f
    mov eax, 1; cmp ebx, BUILTIN_MATH_CEIL;  je 9f
    mov eax, 2; cmp ebx, BUILTIN_MATH_ROUND; je 9f
    mov eax, 3; cmp ebx, BUILTIN_MATH_TRUNC; je 9f
    mov eax, 4; cmp ebx, BUILTIN_MATH_FMOD;  je 9f
    mov eax, 5; cmp ebx, BUILTIN_MATH_SIN;   je 9f
    mov eax, 6; cmp ebx, BUILTIN_MATH_COS;   je 9f
    mov eax, 7; cmp ebx, BUILTIN_MATH_TAN;   je 9f
    mov eax, 8; cmp ebx, BUILTIN_MATH_EXP;   je 9f
    mov eax, 9; cmp ebx, BUILTIN_MATH_LN;    je 9f
    mov eax, 10; cmp ebx, BUILTIN_MATH_LOG2; je 9f
    mov eax, 11; cmp ebx, BUILTIN_MATH_LOG10;je 9f
    mov eax, 12; cmp ebx, BUILTIN_MATH_POW;  je 9f
    mov eax, 13; cmp ebx, BUILTIN_MATH_ATAN; je 9f
    mov eax, 14; cmp ebx, BUILTIN_MATH_ATAN2;je 9f
    mov eax, 15; cmp ebx, BUILTIN_MATH_ASIN; je 9f
    mov eax, 16
9:  ret

.Lcc_json_op:
    # HELPER_JSON_OP(rdi=op 0..12, rsi=s, rdx=arg1, rcx=arg2, r8=out_opt) -> rax (wrapper sets r9=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_JSON_VALIDATE
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    call cg_expr_r13         # s
    cmp r15d, 1
    jne .Lcc_jo_a2
    mov edi, 0x31C68948; call emit_u32; mov edi, 0xC931D2; call emit_u24  # mov rsi, rax ; xor edx, edx ; xor ecx, ecx
    jmp .Lcc_jo_opt
.Lcc_jo_a2:
    call emit_push_rax             # push s
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13         # arg1
    cmp r15d, 2
    jne .Lcc_jo_a3
    mov edi, 0x31C28948; call emit_u32; mov edi, 0x5EC9; call emit_u16  # mov rdx, rax ; xor ecx, ecx ; pop rsi (s)
    jmp .Lcc_jo_opt
.Lcc_jo_a3:
    call emit_push_rax             # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # arg2
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5E; call emit_u8  # mov rcx, rax ; pop rdx (arg1) ; pop rsi (s)
.Lcc_jo_opt:
    mov eax, 1; mov ecx, r14d; shl eax, cl
    test eax, 0x02FC
    jz .Lcc_jo_noopt
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 8; call cg_emit_lea_rbp # lea r8, [rbp + temp_opt]
    jmp .Lcc_jo_call
.Lcc_jo_noopt:
    mov edi, 0xC03145; call emit_u24        # xor r8d, r8d
.Lcc_jo_call:
    call emit_mov_edi_r14
    mov edi, HELPER_JSON_OP; mov esi, HBIT2_JSON_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_regex_op:
    # HELPER_REGEX_OP(rdi=op 0..7, rsi=pat, rdx=text, rcx=arg3) -> rax (wrapper sets r8=alloc, r9=vpush)
    mov r14d, ebx
    sub r14d, BUILTIN_REGEX_TEST
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    call cg_first_arg_push  # pat
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    call cg_expr_r13         # text
    cmp r15d, 3
    jne .Lcc_ro_2
    call emit_push_rax             # push text
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call cg_emit_expr # repl
    mov edi, 0x5AC18948; call emit_u32; mov edi, 0x5E; call emit_u8  # mov rcx, rax (repl) ; pop rdx (text) ; pop rsi (pat)
    jmp .Lcc_ro_call
.Lcc_ro_2:
    mov edi, 0x5EC28948; call emit_u32  # mov rdx, rax (text) ; pop rsi (pat)
    mov eax, 1; mov ecx, r14d; shl eax, cl
    test eax, 0x96
    jz .Lcc_ro_noout
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call cg_get_var_loc
    mov esi, eax; mov edi, 1; call cg_emit_lea_rbp # lea rcx, [rbp + temp_slot]
    jmp .Lcc_ro_call
.Lcc_ro_noout:
    mov edi, 0xC931; call emit_u16          # xor ecx, ecx
.Lcc_ro_call:
    call emit_mov_edi_r14
    mov edi, HELPER_REGEX_OP; mov esi, HBIT2_REGEX_OP; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_pid:
    mov edi, 0xF631; call emit_u16  # xor esi, esi (op=0)
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_fork:
    lea rdi, [rip + .Llinux_fork]
    mov esi, .Llinux_fork_end - .Llinux_fork
    cmp qword ptr [rip + g_target], TARGET_MACOS_X64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_X64
    jne 1f
    lea rdi, [rip + .Lfbsd_fork]
    mov esi, .Lfbsd_fork_end - .Lfbsd_fork
    jmp 1f
2:  lea rdi, [rip + .Lmac_fork]
    mov esi, .Lmac_fork_end - .Lmac_fork
1:  call emit_bytes
    jmp .Lce_ret

.Lcc_os_str_mark:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lcc_push_u8buf
    mov edi, 0xF6315F59; call emit_u32  # pop rcx (len) ; pop rdi (ptr) ; xor esi, esi
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_str_rewind:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lcc_push_u8buf
    mov edi, 0x1BE5F59; call emit_u32; xor edi, edi; call emit_u24  # pop rcx (len) ; pop rdi (ptr) ; mov esi, 1
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call emit_call_helper2
    call cg_clear_str_cache
    jmp .Lce_ret

.Lcc_os_str_alloc:
    call cg_expr_a_to_rdi  # mov rdi, rax
    mov rdi, r12
    call cg_set_loc
    # Pass the requested size and exclusive upper bound to the index trap (#742).
    mov edi, 0xFA8948; call emit_u24        # mov rdx, rdi
    mov edi, 0xB948; call emit_u16          # movabs rcx, 0x7FFFFFFFFFFFFFF1
    movabs rdi, 0x7FFFFFFFFFFFFFF1; call emit_u64
    mov edi, 0xCF3948; call emit_u24        # cmp rdi, rcx
    mov edi, 0x72; mov esi, TRAP_INDEX; call cg_emit_skip_trap # jb ok; else trap
    # Map size 0 -> 1 so os.strAlloc(0) returns a valid nonzero pointer (#742)
    mov edi, 0xFF8548; call emit_u24        # test rdi, rdi
    mov edi, 0x0575; call emit_u16          # jnz +5
    mov edi, 0xBF; call emit_u8             # mov edi, 1
    mov edi, 1; call emit_u32
    mov edi, HELPER_STR_ALLOC
    mov esi, HBIT_STR_ALLOC
    call emit_call_helper
    jmp .Lce_ret

.Lcc_os_ptr_to_str:
    call cg_expr_a
    jmp .Lce_ret

.Lcc_os_sleep_ms:
    call cg_expr_a
    movabs rdi, 0x1BEC78948; call emit_u64  # mov rdi, ms ; mov esi, 1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_cwd:
    mov edi, 0xBE; call emit_u8; mov edi, 2; call emit_u32                                # mov esi, 2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec:
    call cg_expr_a
    mov edi, 0x31C78948; call emit_u32; mov edi, 0xD2; call emit_u8  # mov rdi, cmd ; xor edx, edx (op=0)
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

.Lcc_os_exec_out:
    call cg_expr_a_to_rdi  # mov rdi, cmd
    mov edi, dword ptr [r12 + NODE_OFF_D]; call cg_lea_var_rsi  # rsi = &out_res
    call emit_mov_edx_op; mov edi, 1; call emit_u32                                # mov edx, 1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call emit_call_helper2
    jmp .Lce_ret

# addrOf(lvalue): ptr (x86_64)
.Lcc_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lcc_ao_field
    cmp eax, NODE_INDEX; je .Lcc_ao_index
    # NODE_IDENT: if byref param or slice -> load ptr; else lea rax, [rbp + slot]
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call cg_var_type
    pop rdi
    test eax, VMETA_BYREF
    jnz .Lcc_ao_load
    movzx ecx, al
    cmp ecx, TY_SLICE_BASE; jb .Lcc_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_ao_load
.Lcc_ao_lea:
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp .Lce_ret
.Lcc_ao_load:
    call cg_load_var_rax
    jmp .Lce_ret
.Lcc_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr
    mov eax, dword ptr [r13 + NODE_OFF_EXTRA]
    test eax, eax; jz .Lce_ret
    push rax
    mov edi, 0x548; call emit_u16
    pop rdi; call emit_u32
    jmp .Lce_ret
.Lcc_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]
    call cg_emit_expr                       # rax = index
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    cmp cl, TY_VEC_AGG; jne .Lcc_aoi_sc
    mov edi, ecx; call ty_vec_elem
    mov edi, eax; call ty_elem_stride
    push rax
    mov edi, 0xC06948; call emit_u24
    pop rdi; call emit_u32                  # imul rax, rax, elem_sz
    jmp 1f
.Lcc_aoi_sc:
    and ecx, 15
    lea rdx, [rip + g_ty_size]
    movzx ecx, byte ptr [rdx + rcx]
    cmp ecx, 2; je .Lcc_aoi_s1
    cmp ecx, 4; je .Lcc_aoi_s2
    cmp ecx, 8; jne 1f
    mov edi, 0x3E0C148; call emit_u32
    jmp 1f
.Lcc_aoi_s2:
    mov edi, 0x2E0C148; call emit_u32
    jmp 1f
.Lcc_aoi_s1:
    mov edi, 0x1E0C148; call emit_u32
1:  call emit_push_rax             # push scaled index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lcc_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lcc_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lcc_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lcc_aoi_ld
    call cg_get_var_loc
    mov esi, eax; xor edi, edi; call cg_emit_lea_rbp
    jmp 2f
.Lcc_aoi_vec:
    call cg_emit_vec_ptr_rsi
    mov edi, 0x68B48; call emit_u24  # mov rax, [rsi]
    jmp 2f
.Lcc_aoi_ld:
    call cg_load_var_rax
2:  mov edi, 0xC8014859; call emit_u32  # pop rcx ; add rax, rcx
    jmp .Lce_ret

# fnPtr(func): ptr -> lea rax, [rip + PATCH_CALL_FN(fn_idx)]
.Lcc_fn_ptr:
    mov edi, 0x58D48; call emit_u24
    mov rbx, qword ptr [rip + g_code_len]
    call emit_zero32
    mov edi, ebx
    mov esi, PATCH_CALL_FN
    mov edx, dword ptr [r12 + NODE_OFF_AUX]
    call patch_add_plain
    jmp .Lce_ret

