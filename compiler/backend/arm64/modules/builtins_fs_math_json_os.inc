# compiler/backend/arm64/modules/builtins_fs_math_json_os.inc — Builtins: fs ext, math, json, regex & os
.Lac_fs_mkdir:
    mov r14d, 0; jmp .Lac_fs_path_1arg
.Lac_fs_rmdir:
    mov r14d, 1; jmp .Lac_fs_path_1arg
.Lac_os_chdir:
    mov r14d, 3
.Lac_fs_path_1arg:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2   # x2 = &out_res
    mov edi, 3; mov esi, r14d; call a64_mov_imm64                         # x3 = op
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_rename:
    call a64_sym_r13_push  # push from
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_binary_args  # mov x1, x0 (to) ; pop x0 (from)
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x2   # x2 = &out_res
    mov edi, 0xD2800043; call a64_emit32                                  # mov x3, #2
    mov edi, HELPER_FS_PATH_OP; mov esi, HBIT2_FS_PATH_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_is_dir:
    mov r14d, 0; jmp .Lac_fs_stat_bool
.Lac_fs_is_file:
    mov r14d, 1
.Lac_fs_stat_bool:
    call a64_expr_a
    mov edi, 2; mov esi, r14d; call a64_mov_imm64                         # x2 = op
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_file_size:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1   # x1 = &out_res
    mov edi, 0xD2800042; call a64_emit32                                  # mov x2, #2
    mov edi, HELPER_FS_STAT_OP; mov esi, HBIT2_FS_STAT_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_fs_list_dir:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1   # x1 = &out_vec
    mov edi, HELPER_FS_LIST_DIR; mov esi, HBIT2_FS_LIST_DIR; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_math:
    call a64_expr_a
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E21C000                     # fsqrt s0, s0
    cmp ebx, BUILTIN_MATH_SQRT; je 1f
    mov edi, 0x1E20C000                     # fabs s0, s0
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32    # fmov x0, d0
    jmp .Lae_ret

.Lac_math_rnd:
    call a64_expr_a
    mov edi, 0x9E670000; call a64_emit32    # fmov d0, x0
    mov edi, 0x1E254000                     # frintm (floor)
    cmp ebx, BUILTIN_MATH_FLOOR; je 1f
    mov edi, 0x1E24C000                     # frintp (ceil)
    cmp ebx, BUILTIN_MATH_CEIL;  je 1f
    mov edi, 0x1E264000                     # frinta (round)
    cmp ebx, BUILTIN_MATH_ROUND; je 1f
    mov edi, 0x1E25C000                     # frintz (trunc)
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_minmax:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    mov edi, 0xF81F0FE0; call a64_emit32    # str x0, [sp, #-16]!
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # x0 = b
    WORD_PAIR 0xF84107E1, 0x9E670020  # ldr x1, [sp], #16 (a) ; fmov d0, x1 (a)
    mov edi, 0x9E670001; call a64_emit32  # fmov d1, x0 (b)
    mov edi, 0x1E215800                     # fmin s0, s0, s1
    cmp ebx, BUILTIN_MATH_MIN; je 1f
    mov edi, 0x1E214800                     # fmax s0, s0, s1
1:  cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; je 2f
    or edi, 0x00400000                      # double precision
2:  call a64_emit32
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_pi:
    xor edi, edi; movabs rsi, 0x400921FB54442D18; call a64_mov_imm64
    jmp .Lae_ret
.Lac_math_e:
    xor edi, edi; movabs rsi, 0x4005BF0A8B145769; call a64_mov_imm64
    jmp .Lae_ret

.Lac_math_isnan:
.Lac_math_isinf:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    shl r14, NODE_SHIFT; add r14, qword ptr [rip + g_nodes]
    cmp dword ptr [r14 + NODE_OFF_TYPE], TY_F32; je 1f
    mov edi, 0x9240F800; call a64_emit32    # and x0, x0, #0x7fffffffffffffff
    mov edi, 9; movabs rsi, 0x7FF0000000000000; call a64_mov_imm64
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    jmp 2f
1:  mov edi, 0x12007800; call a64_emit32    # and w0, w0, #0x7fffffff
    mov edi, 9; mov esi, 0x7F800000; call a64_mov_imm64
    mov edi, 0x6B09001F; call a64_emit32    # cmp w0, w9
2:  mov edi, 0x9A9F97E0                     # cset x0, hi (isNaN)
    cmp ebx, BUILTIN_MATH_IS_NAN; je 3f
    mov edi, 0x9A9F17E0                     # cset x0, eq (isInf)
3:  call a64_emit32
    jmp .Lae_ret

.Lac_math_u:
    call a64_expr_a
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    WORD_PAIR 0x9E670000, 0x1E22C000  # fcvt d0, s0
    mov edi, 0x9E660000; call a64_emit32
1:
    WORD_PAIR 0xAA0003E1, 0xD2800002  # mov x1, x0 (a) ; mov x2, #0
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    WORD_PAIR 0x9E670000, 0x1E624000  # fcvt s0, d0
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

.Lac_math_b:
    mov r14, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r14; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 1f
    WORD_PAIR 0x9E670000, 0x1E22C000
    mov edi, 0x9E660000; call a64_emit32
1:  mov edi, 0xF81F0FE0; call a64_emit32    # push a
    mov rax, r14; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne 2f
    WORD_PAIR 0x9E670000, 0x1E22C000
    mov edi, 0x9E660000; call a64_emit32
2:
    WORD_PAIR 0xAA0003E2, 0xF84107E1  # mov x2, x0 (b) ; pop x1 (a)
    call .Lac_math_op_id
    xor edi, edi; mov esi, eax; call a64_mov_imm64
    mov edi, HELPER_MATH_OP; mov esi, HBIT2_MATH_OP; call a64_emit_bl_helper2
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_F32; jne .Lae_ret
    WORD_PAIR 0x9E670000, 0x1E624000
    mov edi, 0x9E660000; call a64_emit32
    jmp .Lae_ret

# Ops 0..3 (floor/ceil/round/trunc) are emitted inline in .Lac_math_rnd above;
# math_blob.s retains ops 0..3 only for the self-hosted ARM64 compiler (#818).
.Lac_math_op_id:
    mov eax, 4;  cmp ebx, BUILTIN_MATH_FMOD;  je 9f
    mov eax, 5;  cmp ebx, BUILTIN_MATH_SIN;   je 9f
    mov eax, 6;  cmp ebx, BUILTIN_MATH_COS;   je 9f
    mov eax, 7;  cmp ebx, BUILTIN_MATH_TAN;   je 9f
    mov eax, 8;  cmp ebx, BUILTIN_MATH_EXP;   je 9f
    mov eax, 9;  cmp ebx, BUILTIN_MATH_LN;    je 9f
    mov eax, 10; cmp ebx, BUILTIN_MATH_LOG2;  je 9f
    mov eax, 11; cmp ebx, BUILTIN_MATH_LOG10; je 9f
    mov eax, 12; cmp ebx, BUILTIN_MATH_POW;   je 9f
    mov eax, 13; cmp ebx, BUILTIN_MATH_ATAN;  je 9f
    mov eax, 14; cmp ebx, BUILTIN_MATH_ATAN2; je 9f
    mov eax, 15; cmp ebx, BUILTIN_MATH_ASIN;  je 9f
    mov eax, 16
9:  ret

.Lac_json_op:
    # HELPER_JSON_OP(x0=op 0..12, x1=s, x2=arg1, x3=arg2, x4=out_opt) -> x0 (wrapper sets x5=alloc_fn)
    mov r14d, ebx
    sub r14d, BUILTIN_JSON_VALIDATE         # op = 0..12
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call a64_emit_expr        # s
    cmp r15d, 1
    jne .Lac_jo_a2
    WORD_PAIR 0xAA0003E1, 0xD2800002  # x1 = s ; x2 = 0
    mov edi, 0xD2800003; call a64_emit32  # x3 = 0
    jmp .Lac_jo_opt
.Lac_jo_a2:
    call a64_push_x0                        # push s
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # arg1
    cmp r15d, 2
    jne .Lac_jo_a3
    WORD_PAIR 0xAA0003E2, 0xD2800003  # x2 = arg1 ; x3 = 0
    call a64_pop_x1                # x1 = s
    jmp .Lac_jo_opt
.Lac_jo_a3:
    call a64_push_x0                        # push arg1
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # arg2
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = arg2
    call a64_pop_x2                # x2 = arg1
    call a64_pop_x1                # x1 = s
.Lac_jo_opt:
    # Ops returning Optional<T> at NODE_OFF_D: 2,3,4,5,6,7,9 (mask = 0x02FC)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x02FC
    jz .Lac_jo_noopt
    mov edi, dword ptr [r12 + NODE_OFF_D]
    mov esi, 4
    call a64_lea_var                        # x4 = &temp_opt
    jmp .Lac_jo_call
.Lac_jo_noopt:
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
.Lac_jo_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_JSON_OP; mov esi, HBIT2_JSON_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_regex_op:
    # HELPER_REGEX_OP(x0=op 0..7, x1=pat, x2=text, x3=arg3) -> x0 (wrapper sets x4=alloc, x5=vec_push)
    mov r14d, ebx
    sub r14d, BUILTIN_REGEX_TEST            # op = 0..7
    mov r15d, dword ptr [r12 + NODE_OFF_EXTRA]
    call a64_sym_r13_push  # pat
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    mov rdi, r13; call a64_emit_expr        # text
    cmp r15d, 3
    jne .Lac_ro_2
    call a64_push_x0                        # push text
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # repl
    mov edi, 0xAA0003E3; call a64_emit32    # x3 = repl
    call a64_pop_x2                # x2 = text
    call a64_pop_x1                # x1 = pat
    jmp .Lac_ro_call
.Lac_ro_2:
    call a64_mov_x2_x0    # x2 = text
    call a64_pop_x1                # x1 = pat
    # Ops using NODE_OFF_D (out_opt / out_vec): 1,2,4,7 (mask = 0x96)
    mov eax, 1
    mov ecx, r14d
    shl eax, cl
    test eax, 0x96
    jz .Lac_ro_noout
    mov edi, dword ptr [r12 + NODE_OFF_D]
    call a64_lea_var_x3  # x3 = &temp_slot
    jmp .Lac_ro_call
.Lac_ro_noout:
    mov edi, 0xD2800003; call a64_emit32    # x3 = 0
.Lac_ro_call:
    xor edi, edi; mov esi, r14d; call a64_mov_imm64 # x0 = op
    mov edi, HELPER_REGEX_OP; mov esi, HBIT2_REGEX_OP; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_pid:
    mov edi, 0xD2800001; call a64_emit32                                  # mov x1, #0
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_fork:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 1f
    WORDS
    .long 0xD2800220         # mov x0, #17 (SIGCHLD)
    .long 0xD2800001         # mov x1, #0
    .long 0xD2800002         # mov x2, #0
    .long 0xD2800003         # mov x3, #0
    .long 0xD2800004         # mov x4, #0
    WORDS_END
    mov edi, 220; xor esi, esi; call a64_emit_syscall   # Linux SYS_clone
    jmp .Lae_ret
1:  xor edi, edi; mov esi, 2; call a64_emit_syscall     # Darwin SYS_fork
    WORDS
    .long 0x54000063         # b.cc +12
    .long 0xCB0003E0         # neg x0, x0
    .long 0xD2800001         # mov x1, #0
    .long 0xB4000041         # cbz x1, +8
    .long 0xD2800000         # mov x0, #0 (child)
    WORDS_END
    jmp .Lae_ret

.Lac_os_str_mark:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    WORDS
    .long 0xAA0103E2         # mov x2, x1 (len -> x2 for TRAP_INDEX)
    .long 0xD2800061         # mov x1, #3 (last accessed index -> x1 for TRAP_INDEX)
    .long 0xF100105F         # cmp x2, #4
    WORDS_END
    mov edi, 3; mov esi, TRAP_INDEX; call a64_emit_bcond_trap   # b.lo trap_index
    or qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE
    mov r14, qword ptr [rip + g_code_len]
    call a64_adrp_x8    # adrp x8, bss_page
    mov edi, r14d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x91404108         # add x8, x8, #0x10000
    .long 0xA9402909         # ldp x9, x10, [x8]
    .long 0xA9002809         # stp x9, x10, [x0]
    .long 0xF9400909         # ldr x9, [x8, #16]
    .long 0xA9012009         # stp x9, x8, [x0, #16]
    WORDS_END
    jmp .Lae_ret

.Lac_os_str_rewind:
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 91f
    mov qword ptr [rip + g_bss_size], 0x61000
91: mov rdi, qword ptr [r12 + NODE_OFF_A]; call .Lac_load_u8buf_x0_x1
    mov rdi, r12; call a64_set_loc
    WORDS
    .long 0xAA0103E2         # mov x2, x1 (len -> x2 for TRAP_INDEX)
    .long 0xD2800061         # mov x1, #3 (last accessed index -> x1 for TRAP_INDEX)
    .long 0xF100105F         # cmp x2, #4
    WORDS_END
    mov edi, 3; mov esi, TRAP_INDEX; call a64_emit_bcond_trap   # b.lo trap_index
    # Restore a nonempty mark inline while its slab is still active.
    WORDS
    .long 0xA9402809         # ldp x9, x10, [x0] (saved cur, rem)
    .long 0xA941200B         # ldp x11, x8, [x0, #16] (saved slab, &hdr)
    .long 0xF940090C         # ldr x12, [x8, #16] (cur slab)
    # Before the first allocation the mark is (0, 0), so the range test
    # below cannot identify reused addresses. Clear all keys in that case.
    .long 0xF100013F         # cmp x9, #0
    .long 0xFA4B1180         # ccmp x12, x11, #0, ne
    WORDS_END
    call a64_b_ne; mov r13, rax # b.ne slow_free
    mov edi, 0xA9002909; call a64_emit32    # stp x9, x10, [x8]
    # Invalidate output str-len cache slots 0..3; range-check input slots 4..5 against [cur, cur+rem)
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0x9000000C; call a64_emit32    # adrp x12, bss_page
    mov edi, r15d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x9141818C         # add x12, x12, #0x60, lsl #12
    .long 0x9105018C         # add x12, x12, #0x140
    .long 0xF900019F         # str xzr, [x12, #0]  (GPR store: 0 SIMD-to-GPR stall!)
    .long 0xF900099F         # str xzr, [x12, #16]
    .long 0xF900119F         # str xzr, [x12, #32]
    .long 0xF900199F         # str xzr, [x12, #48]
    .long 0xF900319F         # str xzr, [x12, #96]  (clear last-slash cache!)
    .long 0xF900399F         # str xzr, [x12, #112] (clear ext-len cache!)
    .long 0xF940218D         # ldr x13, [x12, #64]
    .long 0xCB0901AE         # sub x14, x13, x9
    .long 0xEB0A01DF         # cmp x14, x10
    .long 0x54000042         # b.hs +8
    .long 0xF900219F         # str xzr, [x12, #64]
    .long 0xF940298D         # ldr x13, [x12, #80]
    .long 0xCB0901AE         # sub x14, x13, x9
    .long 0xEB0A01DF         # cmp x14, x10
    .long 0x54000042         # b.hs +8
    .long 0xF900299F         # str xzr, [x12, #80]
    WORDS_END
    call a64_emit_b_ph; mov r14, rax        # b done_rewind
    # Slow path: free extra slabs via HELPER_STR_SCOPE and clear ALL 6 str-len cache slots
    mov edi, r13d; call a64_patch_b19_here
    WORD_PAIR 0xA9BE2BE9, 0xA90123EB  # stp x9, x10, [sp, #-32]! ; stp x11, x8, [sp, #16]
    mov edi, HELPER_STR_SCOPE
    mov esi, HBIT2_STR_SCOPE
    call a64_emit_bl_helper2
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    # HELPER_STR_SCOPE already resets all shared string and path keys.
    mov edi, r14d; call a64_patch_b26_here
    jmp .Lae_ret

.Lac_os_str_alloc:
    call a64_expr_a
    mov rdi, r12
    call a64_set_loc
    # Trap with source location if size < 0 or size > 0x7FFFFFFFFFFFFFF0 (#742)
    mov edi, 2; movabs rsi, 0x7FFFFFFFFFFFFFF0; call a64_mov_imm64 # x2 = max valid size (len for TRAP_INDEX)
    WORD_PAIR 0xAA0003E1, 0xEB02001F        # mov x1, x0 (index for TRAP_INDEX) ; cmp x0, x2
    mov edi, 8; mov esi, TRAP_INDEX; call a64_emit_bcond_trap     # b.hi trap_index
    # Map size 0 -> 1 so os.strAlloc(0) returns a valid nonzero pointer (#742)
    WORD_PAIR 0xB5000040, 0xD2800020        # cbnz x0, +8 ; mov x0, #1
    mov edi, HELPER_STR_ALLOC
    call a64_helper_direct
    jmp .Lae_ret

.Lac_os_ptr_to_str:
    call a64_expr_a
    jmp .Lae_ret

.Lac_os_sleep_ms:
    call a64_expr_a
    mov edi, 0xD2800021; call a64_emit32                                  # mov x1, #1
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_cwd:
    mov edi, 0xD2800041; call a64_emit32                                  # mov x1, #2
    mov edi, HELPER_OS_MISC; mov esi, HBIT2_OS_MISC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec:
    call a64_expr_a
    mov edi, 0xD2800002; call a64_emit32                                  # mov x2, #0
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_os_exec_out:
    call a64_expr_a
    mov edi, dword ptr [r12 + NODE_OFF_D]; call a64_lea_var_x1   # x1 = &out_res
    mov edi, 0xD2800022; call a64_emit32                                  # mov x2, #1
    mov edi, HELPER_OS_EXEC; mov esi, HBIT2_OS_EXEC; call a64_emit_bl_helper2
    jmp .Lae_ret

.Lac_addr_of:
    mov r13, qword ptr [r12 + NODE_OFF_A]
    shl r13, NODE_SHIFT
    add r13, qword ptr [rip + g_nodes]
    mov eax, dword ptr [r13 + NODE_OFF_KIND]
    cmp eax, NODE_FIELD; je .Lac_ao_field
    cmp eax, NODE_INDEX; je .Lac_ao_index
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    push rdi
    call a64_var_type
    pop rdi
    movzx ecx, al
    cmp ecx, TY_ARRAY_BASE; jb 1f
    cmp ecx, TY_ARRAY_BASE + 16; jb .Lac_ao_lea
1:  test eax, VMETA_BYREF; jnz .Lac_ao_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_ao_lea
    cmp ecx, TY_ARRAY_BASE; jb .Lac_ao_ld
.Lac_ao_lea:
    xor esi, esi; call a64_lea_var
    jmp .Lae_ret
.Lac_ao_ld:
    xor esi, esi; call a64_load_var
    jmp .Lae_ret
.Lac_ao_field:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov esi, dword ptr [r13 + NODE_OFF_EXTRA]
    test esi, esi; jz .Lae_ret
    mov edi, 9; call a64_mov_imm64
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret
.Lac_ao_index:
    mov rdi, qword ptr [r13 + NODE_OFF_A]; call a64_emit_expr
    mov ecx, dword ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_STR; je 1f
    cmp cl, TY_VEC_AGG; jne .Lac_aoi_sc
    mov edi, ecx; call ty_vec_elem
    mov edi, eax; call ty_elem_stride
    mov esi, eax; mov edi, 9; call a64_mov_imm64
    mov edi, 0x9B097C00; call a64_emit32    # mul x0, x0, x9
    jmp 1f
.Lac_aoi_sc:
    and ecx, 15
    lea rdx, [rip + .La64_size_log]
    movzx ecx, byte ptr [rdx + rcx]
    test ecx, ecx; jz 1f
    mov edi, 9; mov esi, ecx; call a64_mov_imm64
    mov edi, 0x9AC92000; call a64_emit32    # lsl x0, x0, x9
1:  call a64_push_x0
    mov edi, dword ptr [r13 + NODE_OFF_SYM]
    movzx ecx, byte ptr [r13 + NODE_OFF_AUX]
    cmp ecx, TY_VEC_BASE + 1; jb .Lac_aoi_ld
    cmp ecx, TY_SLICE_BASE; jb .Lac_aoi_vec
    cmp ecx, TY_ARRAY_BASE; jb .Lac_aoi_ld
    cmp ecx, TY_ARRAY_BASE + 16; jae .Lac_aoi_ld
    xor esi, esi; call a64_lea_var; jmp 2f
.Lac_aoi_vec:
    xor esi, esi; call a64_emit_vec_ptr
    mov edi, 0xF9400000; call a64_emit32    # ldr x0, [x0, #0] (data ptr)
    jmp 2f
.Lac_aoi_ld:
    xor esi, esi; call a64_load_var
2:  mov edi, 9; call a64_pop
    mov edi, 0x8B090000; call a64_emit32    # add x0, x0, x9
    jmp .Lae_ret

.Lac_fn_ptr:
    xor edi, edi; mov esi, dword ptr [r12 + NODE_OFF_AUX]; call a64_emit_fn_addr
    jmp .Lae_ret

