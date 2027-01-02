# compiler/backend/arm64/modules/builtins_stdlib_ext.inc — Builtins: crypto, encoding, time, rand, path, os/net ext

# Helper: emit `bl HELPER_STDLIB_EXT` with 64-bit STDLIB_EXT_BIT set
.Lac_bl_stdlib_ext:
    bts qword ptr [rip + g_used_helpers2], STDLIB_EXT_BIT
    mov edi, HELPER_STDLIB_EXT
    xor esi, esi
    jmp a64_emit_bl_helper2

# edi = 0, esi = operation: emit `mov x0, #operation` and keep the operation
a64_stdlib_op:
    push rdi
    push rsi
    lea rdi, [rip + g_stdlib_ops]
    call ext_use
    pop rsi
    pop rdi
    jmp a64_mov_imm64

# net.shutdown(fd: i64, how: i64): i64
.Lac_net_shutdown:
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_binary_args  # mov x1, x0 (how) ; x0 = fd
    mov edi, 210; mov esi, 134; call a64_emit_syscall_checked # Linux 210 / Darwin 134
    jmp .Lae_ret

# os.kill(pid: i64, sig: i64): i64
.Lac_os_kill:
    call a64_sym_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_binary_args  # mov x1, x0 (sig) ; x0 = pid
    mov edi, 129; mov esi, 37; call a64_emit_syscall_checked # Linux 129 / Darwin 37
    jmp .Lae_ret

# os.platform(): str (compile-time constant, 0 ns!)
.Lac_os_platform:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    je 4f
    lea rdi, [rip + .La64_s_linux]; mov esi, 5; jmp 3f
1:  lea rdi, [rip + .La64_s_darwin]; mov esi, 6; jmp 3f
2:  lea rdi, [rip + .La64_s_windows]; mov esi, 7; jmp 3f
4:  lea rdi, [rip + .La64_s_freebsd]; mov esi, 7
3:  call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    jmp .Lae_ret

# os.arch(): str (compile-time constant, 0 ns!)
.Lac_os_arch:
    lea rdi, [rip + .La64_s_arm64]; mov esi, 5
    call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    jmp .Lae_ret

# os.tempDir(): str (#531: TMPDIR -> /tmp on POSIX; TMP -> TEMP -> USERPROFILE -> C:\Windows\Temp on Windows; trims trailing separator)
.Lac_os_temp_dir:
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je .Lac_otd_win
    # POSIX: try TMPDIR
    lea rdi, [rip + .La64_s_tmpdir]; mov esi, 6; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, HELPER_OS_ENV; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32    # ldr x9, [sp, #0]
    mov edi, 9; call a64_emit_cbz_ph; push rax # [1] cbz tag -> fb
    WORD_PAIR 0xF94007E9, 0x3940012A        # ldr x9, [sp, #8] ; ldrb w10, [x9]
    mov edi, 10; call a64_emit_cbz_ph; push rax # [2] cbz ch -> fb
    # trim trailing '/'
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x386A692B; call a64_emit32    # ldrb w11, [x9, x10]
    mov edi, 11; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x9100054A; call a64_word_b_to_r13 # add x10, x10, #1 ; b len_loop
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA0A03EB; call a64_emit32    # mov x11, x10 (orig len)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF100055F; call a64_word_b_ls # cmp x10, #1 ; b.ls trim_done
    mov r14, rax
    WORD_PAIR 0xD100054C, 0x386C692D        # sub x12, x10, #1 ; ldrb w13, [x9, x12]
    mov edi, 0x7100BDBF; call a64_word_b_ne # cmp w13, #'/' ; b.ne trim_done
    mov r15, rax
    mov edi, 0xAA0C03EA; call a64_word_b_to_r13 # mov x10, x12 ; b trim_loop
    mov edi, r14d; call a64_patch_b19_here
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xEB0B015F; call a64_word_b_ne # cmp x10, x11 ; b.ne copy
    mov r14, rax
    mov edi, 0xAA0903E0; call a64_word_b    # mov x0, x9 ; b done
    mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xA9012BE9, 0x91000540        # stp x9, x10, [sp, #16] ; add x0, x10, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xA9412BE9, 0xD280000C        # ldp x9, x10, [sp, #16] ; mov x12, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A019F; call a64_word_b_hs # cmp x12, x10 ; b.hs cp_done
    mov r14, rax
    WORD_PAIR 0x386C692D, 0x382C680D        # ldrb w13, [x9, x12] ; strb w13, [x0, x12]
    mov edi, 0x9100058C; call a64_word_b_to_r13 # add x12, x12, #1 ; b cp_loop
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0x382A681F; call a64_word_b    # strb wzr, [x0, x10] ; b done
    mov r14, rax
    # fb:
    pop rdi; call a64_patch_b19_here        # [2]
    pop rdi; call a64_patch_b19_here        # [1]
    lea rdi, [rip + .La64_s_tmp]; mov esi, 4; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    # done:
    mov edi, r15d; call a64_patch_b26_here
    mov edi, r14d; call a64_patch_b26_here
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    jmp .Lae_ret
.Lac_otd_win:
    # Windows ARM64: try TMP -> TEMP -> USERPROFILE -> C:\Windows\Temp
    lea rdi, [rip + .La64_s_wtmp]; mov esi, 3; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    mov edi, 0x910003E1; call a64_emit32
    mov edi, HELPER_OS_ENV; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    WORD_PAIR 0xF94007E9, 0x3940012A
    mov edi, 10; call a64_emit_cbnz_ph; push rax # [1] found -> trim
    mov edi, r13d; call a64_patch_b19_here
    lea rdi, [rip + .La64_s_wtemp]; mov esi, 4; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    mov edi, 0x910003E1; call a64_emit32
    mov edi, HELPER_OS_ENV; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    WORD_PAIR 0xF94007E9, 0x3940012A
    mov edi, 10; call a64_emit_cbnz_ph; push rax # [2] found -> trim
    mov edi, r13d; call a64_patch_b19_here
    lea rdi, [rip + .La64_s_wuprof]; mov esi, 11; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    mov edi, 0x910003E1; call a64_emit32
    mov edi, HELPER_OS_ENV; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xF94003E9; call a64_emit32
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    WORD_PAIR 0xF94007E9, 0x3940012A
    mov edi, 10; call a64_emit_cbnz_ph; push rax # [3] found -> trim
    mov edi, r13d; call a64_patch_b19_here
    lea rdi, [rip + .La64_s_wdef]; mov esi, 15; call a64_add_rodata
    mov esi, eax; xor edi, edi; call a64_emit_adr_rodata
    call a64_emit_b_ph; push rax            # [4] b wdone
    # wtrim (x9 = env value):
    mov rsi, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rsp + 8];  call a64_patch_b19 # [3]
    mov rdi, qword ptr [rsp + 16]; call a64_patch_b19 # [2]
    mov rdi, qword ptr [rsp + 24]; call a64_patch_b19 # [1]
    mov edi, 0xD280000A; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x386A692B; call a64_emit32
    mov edi, 11; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x9100054A; call a64_word_b_to_r13
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xAA0A03EB; call a64_emit32    # x11 = orig len
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xF100055F; call a64_word_b_ls # cmp x10, #1 ; b.ls wtdone
    mov r14, rax
    WORD_PAIR 0xD100054C, 0x386C692D        # sub x12, x10, #1 ; ldrb w13, [x9, x12]
    mov edi, 0x710171BF; call a64_word_b_eq # cmp w13, #'\\' ; b.eq wdec
    mov r15, rax
    mov edi, 0x7100BDBF; call a64_word_b_ne # cmp w13, #'/' ; b.ne wtdone
    push rax                                # [5]
    mov edi, r15d; call a64_patch_b19_here
    mov edi, 0xAA0C03EA; call a64_word_b_to_r13
    pop rdi; call a64_patch_b19_here        # [5]
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0xEB0B015F; call a64_word_b_ne # cmp x10, x11 ; b.ne wcopy
    mov r14, rax
    mov edi, 0xAA0903E0; call a64_word_b    # mov x0, x9 ; b wdone
    mov r15, rax
    mov edi, r14d; call a64_patch_b19_here
    WORD_PAIR 0xA9012BE9, 0x91000540
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    WORD_PAIR 0xA9412BE9, 0xD280000C
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A019F; call a64_word_b_hs
    mov r14, rax
    WORD_PAIR 0x386C692D, 0x382C680D
    mov edi, 0x9100058C; call a64_word_b_to_r13
    mov edi, r14d; call a64_patch_b19_here
    mov edi, 0x382A681F; call a64_emit32
    # wdone:
    pop rdi; call a64_patch_b26_here        # [4]
    add rsp, 24                             # discard [3],[2],[1]
    mov edi, r15d; call a64_patch_b26_here
    mov edi, 0x910083FF; call a64_emit32
    jmp .Lae_ret

# os.cpuCount(): i64 -> op 21
.Lac_os_cpu_count:
    xor edi, edi; mov esi, 21; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# time.nowNs(): i64 — ZERO-TAKEN-BRANCH 7-insn cntvct_el0 fast path on macOS ARM64 (M1/M2/M3 24MHz & M4 1GHz!)
# Cold fallback (first-call init or non-24MHz/1GHz clock) lives out-of-line after function epilogue!
# Clobbers: x0, x9..x11 (fast path); x0..x18, x30 (cold fallback call)
.Lac_time_now_ns:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    jne .Lac_tnn_call
    cmp qword ptr [rip + a64_time_cold_cnt], 8192
    jae .Lac_tnn_call
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x61000
1:  mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000009; call a64_emit32    # adrp x9, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x91418129, 0xA950AD2A  # add x9, x9, #0x60, lsl #12 ; ldp x10, x11, [x9, #0x108] ({mul_k, mul_hi})
    mov edi, 0xD53BE040; call a64_word_cbz_x10  # mrs x0, cntvct_el0 ; cbz x10, .Lcold_time_i (NOT TAKEN after 1st call!)
    push rax                                # save cbz_off across a64_emit32
    WORD_PAIR 0x9B0A7C00, 0x9BCB7C00  # mul x0, x0, x10 ; umulh x0, x0, x11
    pop r9
    mov rcx, qword ptr [rip + a64_time_cold_cnt]
    mov rdx, qword ptr [rip + a64_time_cold_tab]
    mov dword ptr [rdx + rcx * 8 + 0], r9d  # cbz_off
    mov r8, qword ptr [rip + g_code_len]
    mov dword ptr [rdx + rcx * 8 + 4], r8d  # resume_off
    inc rcx
    mov qword ptr [rip + a64_time_cold_cnt], rcx
    jmp .Lae_ret
.Lac_tnn_call:
    xor edi, edi; mov esi, 8; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# Emit out-of-line cold stubs for time.nowNs() after function epilogue (keeps hot loops 1-taken-branch!)
a64_flush_time_cold:
    mov rcx, qword ptr [rip + a64_time_cold_cnt]
    test rcx, rcx
    jz .Laftc_ret
    push rbx; push r12; push r13
    xor ebx, ebx
    mov r12, rcx
    mov r13, qword ptr [rip + a64_time_cold_tab]
.Laftc_loop:
    cmp rbx, r12; jae .Laftc_done
    mov edi, dword ptr [r13 + rbx * 8 + 0]  # cbz_off
    call a64_patch_b19_here
    xor edi, edi; mov esi, 8; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    call a64_emit_b_ph
    mov edi, eax
    mov esi, dword ptr [r13 + rbx * 8 + 4]  # resume_off
    call a64_patch_b26
    inc rbx
    jmp .Laftc_loop
.Laftc_done:
    mov qword ptr [rip + a64_time_cold_cnt], 0
    pop r13; pop r12; pop rbx
.Laftc_ret:
    ret

# Generic 0-arg stdlib_ext ops: unixMs(9), unixSec(10), rand.u64/i64(inline!), rand.f64(15), rand.secureU64(16)
.Lac_se_0arg:
    cmp ebx, BUILTIN_RAND_U64; je .Lac_rand_u64_inline
    cmp ebx, BUILTIN_RAND_I64; je .Lac_rand_u64_inline
    mov r14d, 9;  cmp ebx, BUILTIN_TIME_UNIX_MS;  je 1f
    mov r14d, 10; cmp ebx, BUILTIN_TIME_UNIX_SEC; je 1f
    mov r14d, 15; cmp ebx, BUILTIN_RAND_F64;      je 1f
    mov r14d, 16
1:  xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# INLINE WyRand PRNG (5-insn register-hoisted loop fast path OR 1-load BSS fast path!)
# Clobbers: x0, x10, x11 (hoisted, updates x13); x0, x6, x8..x11 (mem path; cold seed: full call)
.Lac_rand_u64_inline:
    cmp qword ptr [rip + a64_rand_hoisted], 0
    je .Lac_rand_u64_mem
    WORDS
    .long 0x8B0E01AD         # add x13, x13, x14
    .long 0xCA0F01AA         # eor x10, x13, x15
    .long 0x9B0A7DA0         # mul x0, x13, x10
    .long 0x9BCA7DAB         # umulh x11, x13, x10
    .long 0xCA0B0000         # eor x0, x0, x11
    WORDS_END
    jmp .Lae_ret
.Lac_rand_u64_mem:
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 1f
    mov qword ptr [rip + g_bss_size], 0x61000
1:  mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x914180C6, 0x910400C6  # add x6, x6, #0x60, lsl #12 ; add x6, x6, #0x100
    WORD_PAIR 0xF94000C8, 0xB5000088  # ldr x8, [x6] (state) ; cbnz x8, +16 (skip cold auto-seed)
    xor edi, edi; mov esi, 13; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    call a64_emit_b_ph; mov r13, rax        # b done
    WORDS
    .long 0xD28C85E9         # movz x9, #0x642f
    .long 0xF2AF17A9         # movk x9, #0x78bd, lsl #16
    .long 0xF2C3AC89         # movk x9, #0x1d64, lsl #32
    .long 0xF2F40EC9         # movk x9, #0xa076, lsl #48
    WORDS_END
    cmp qword ptr [rip + cg_prog_is_mt], 0
    jne 2f
    WORD_PAIR 0x8B090108, 0xF90000C8        # single-thread: add x8, x8, x9 ; str x8, [x6]
    jmp 3f
2:  # multi-thread (#116): atomic ldaxr/add/stlxr so two threads never read the same WyRand state
    WORDS
    .long 0xC85FFCC8         # ldaxr x8, [x6]
    .long 0x8B090108         # add x8, x8, x9
    .long 0xC80BFCC8         # stlxr w11, x8, [x6]
    .long 0x35FFFFAB         # cbnz w11, .-12
    WORDS_END
3:  WORDS
    .long 0xD2851B6A         # movz x10, #0x28db
    .long 0xF2B4168A         # movk x10, #0xa0b4, lsl #16
    .long 0xF2CFDA2A         # movk x10, #0x7ed1, lsl #32
    .long 0xF2FCE06A         # movk x10, #0xe703, lsl #48
    .long 0xCA0A010A         # eor x10, x8, x10
    .long 0x9B0A7D00         # mul x0, x8, x10
    .long 0x9BCA7D0B         # umulh x11, x8, x10
    .long 0xCA0B0000         # eor x0, x0, x11
    WORDS_END
    mov edi, r13d; call a64_patch_b26_here
    jmp .Lae_ret

# ============================================================================
# General Loop-Invariant PRNG State Hoisting (LICM for rand.u64 / rand.i64)
# Keeps WyRand 64-bit state in x13 and constants in x14, x15 across call-free loops!
# ============================================================================
# a64_scan_rand_pure(rdi=node_idx, rsi=has_rand_ptr) -> eax=1 if the subtree emits no bl calls
# other than inline rand.u64/rand.i64.
# Accepted nodes: NODE_INT, NODE_BOOL, NODE_FLOAT, NODE_IDENT, NODE_BLOCK (without FLAG_DEFER_SCOPE),
# NODE_LET/NODE_ASSIGN (excluding Vec/Map/Set/StringBuilder), NODE_EXPR_STMT, NODE_UNARY, NODE_CAST,
# NODE_INDEX (excluding TY_STR), NODE_BINARY (excluding TY_STR type/aux), NODE_INDEX_ASSIGN
# (excluding TY_STR and Vec/Map/Set/StringBuilder elements), NODE_IF, and NODE_CALL to rand.u64/i64.
a64_scan_rand_pure:
    cmp rdi, -1; jne 1f
    mov eax, 1; ret
1:  push rbx; push r12; push r13
    mov r12, rdi; mov r13, rsi
    shl r12, NODE_SHIFT; add r12, qword ptr [rip + g_nodes]
    mov ebx, dword ptr [r12 + NODE_OFF_KIND]
    cmp ebx, NODE_INT;   je .Lsrp_ok
    cmp ebx, NODE_BOOL;  je .Lsrp_ok
    cmp ebx, NODE_FLOAT; je .Lsrp_ok
    cmp ebx, NODE_IDENT; je .Lsrp_ok
    cmp ebx, NODE_BLOCK; jne .Lsrp_chk_stmt
    test dword ptr [r12 + NODE_OFF_FLAGS], FLAG_DEFER_SCOPE; jnz .Lsrp_no
    mov rbx, qword ptr [r12 + NODE_OFF_A]
.Lsrp_bl:
    cmp rbx, -1; je .Lsrp_ok
    mov rdi, rbx; mov rsi, r13; call a64_scan_rand_pure
    test eax, eax; jz .Lsrp_no
    mov rax, rbx; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rbx, dword ptr [rax + NODE_OFF_NEXT]
    jmp .Lsrp_bl
.Lsrp_chk_stmt:
    cmp ebx, NODE_LET;       je .Lsrp_var_assign
    cmp ebx, NODE_ASSIGN;    je .Lsrp_var_assign
    cmp ebx, NODE_EXPR_STMT; je .Lsrp_a
    cmp ebx, NODE_UNARY;     je .Lsrp_a
    cmp ebx, NODE_CAST;      je .Lsrp_a
    cmp ebx, NODE_INDEX;     je .Lsrp_index
    cmp ebx, NODE_BINARY;    jne .Lsrp_chk_ia
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_STR; je .Lsrp_no
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR;  je .Lsrp_no
    jmp .Lsrp_ab
.Lsrp_var_assign:
    # Vec/Map/Set/StringBuilder let/assign calls clone/free helpers via bl (#221)
    mov edi, dword ptr [r12 + NODE_OFF_SYM]
    call a64_var_type
    movzx eax, al
    cmp eax, TY_SB; jb .Lsrp_a
    cmp eax, TY_SLICE_BASE; jb .Lsrp_no
    jmp .Lsrp_a
.Lsrp_index:
    # Indexing a string calls HELPER_STR_LEN via bl (#221)
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR; je .Lsrp_no
    jmp .Lsrp_a
.Lsrp_chk_ia:
    cmp ebx, NODE_INDEX_ASSIGN; jne .Lsrp_chk_if
    cmp dword ptr [r12 + NODE_OFF_AUX], TY_STR;  je .Lsrp_no
    cmp dword ptr [r12 + NODE_OFF_TYPE], TY_STR; je .Lsrp_no
    movzx eax, byte ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_SB; jb .Lsrp_ab
    cmp eax, TY_SLICE_BASE; jb .Lsrp_no
    jmp .Lsrp_ab
.Lsrp_chk_if:
    cmp ebx, NODE_IF; jne .Lsrp_chk_call
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call a64_scan_rand_pure
    test eax, eax; jz .Lsrp_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call a64_scan_rand_pure
    test eax, eax; jz .Lsrp_no
    mov rdi, qword ptr [r12 + NODE_OFF_C]; mov rsi, r13; call a64_scan_rand_pure
    jmp .Lsrp_ret
.Lsrp_chk_call:
    cmp ebx, NODE_CALL; jne .Lsrp_no
    mov eax, dword ptr [r12 + NODE_OFF_SYM]
    cmp eax, BUILTIN_RAND_U64; je .Lsrp_hit
    cmp eax, BUILTIN_RAND_I64; jne .Lsrp_no
.Lsrp_hit:
    mov dword ptr [r13], 1
    jmp .Lsrp_ok
.Lsrp_ab:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call a64_scan_rand_pure
    test eax, eax; jz .Lsrp_no
    mov rdi, qword ptr [r12 + NODE_OFF_B]; mov rsi, r13; call a64_scan_rand_pure
    jmp .Lsrp_ret
.Lsrp_a:
    mov rdi, qword ptr [r12 + NODE_OFF_A]; mov rsi, r13; call a64_scan_rand_pure
    jmp .Lsrp_ret
.Lsrp_ok:
    mov eax, 1; jmp .Lsrp_ret
.Lsrp_no:
    xor eax, eax
.Lsrp_ret:
    pop r13; pop r12; pop rbx
    ret

# a64_hoist_rand_enter(rdi=cond_idx, rsi=body_idx) -> eax=1 if hoisted into x13/x14/x15
a64_hoist_rand_enter:
    cmp qword ptr [rip + cg_prog_is_mt], 0  # never hoist shared PRNG state in MT programs (#116)
    jne 9f
    cmp qword ptr [rip + a64_rand_hoisted], 0
    je 1f
9:  xor eax, eax; ret
1:  push rbx; push r12; sub rsp, 16
    mov r12, rsi
    mov dword ptr [rsp], 0
    lea rsi, [rsp]; call a64_scan_rand_pure
    test eax, eax; jz .Lhre_no
    mov rdi, r12; lea rsi, [rsp]; call a64_scan_rand_pure
    test eax, eax; jz .Lhre_no
    cmp dword ptr [rsp], 0; je .Lhre_no
    # Safe & beneficial: hoist BSS WyRand state into x13, constants into x14, x15!
    cmp qword ptr [rip + g_bss_size], 0x61000
    jae 2f
    mov qword ptr [rip + g_bss_size], 0x61000
2:  mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORDS
    .long 0x914180C6         # add x6, x6, #0x60, lsl #12
    .long 0x910400C6         # add x6, x6, #0x100
    .long 0xF94000CD         # ldr x13, [x6]
    .long 0xB500006D         # cbnz x13, +12
    .long 0xD53BE04D         # mrs x13, cntvct_el0
    .long 0xB24001AD         # orr x13, x13, #1
    WORDS_END
    mov edi, 14; mov rsi, 0xa0761d6478bd642f; call a64_mov_imm64
    mov edi, 15; mov rsi, 0xe7037ed1a0b428db; call a64_mov_imm64
    mov qword ptr [rip + a64_rand_hoisted], 1
    mov eax, 1; add rsp, 16; pop r12; pop rbx; ret
.Lhre_no:
    xor eax, eax; add rsp, 16; pop r12; pop rbx; ret

# a64_hoist_rand_exit(): write back x13 to [bss + 0x60100] and clear a64_rand_hoisted
a64_hoist_rand_exit:
    mov qword ptr [rip + a64_rand_hoisted], 0
    mov r8, qword ptr [rip + g_code_len]
    mov edi, 0x90000006; call a64_emit32    # adrp x6, bss_page
    mov edi, r8d; mov esi, PATCH_BSS; xor edx, edx; call patch_add_plain
    WORD_PAIR 0x914180C6, 0x910400C6  # add x6, x6, #0x60, lsl #12 ; add x6, x6, #0x100
    mov edi, 0xF90000CD; call a64_emit32  # str x13, [x6]
    ret

# 1-arg stdlib_ext ops: sha256(0), b64Enc(4), hexEnc(6), sleepUs(11), rand.seed(12), basename(18), dirname(19), ext(20)
.Lac_se_1arg:
    mov r14d, 0;  cmp ebx, BUILTIN_CRYPTO_SHA256; je 1f
    mov r14d, 24; cmp ebx, BUILTIN_CRYPTO_MD5;    je 1f
    mov r14d, 4;  cmp ebx, BUILTIN_ENC_B64_ENC;   je 1f
    mov r14d, 6;  cmp ebx, BUILTIN_ENC_HEX_ENC;   je 1f
    mov r14d, 11; cmp ebx, BUILTIN_TIME_SLEEP_US; je 1f
    mov r14d, 12; cmp ebx, BUILTIN_RAND_SEED;     je 1f
    mov r14d, 18; cmp ebx, BUILTIN_PATH_BASENAME; je 1f
    mov r14d, 19; cmp ebx, BUILTIN_PATH_DIRNAME;  je 1f
    mov r14d, 20
1:  call a64_ireg_a
    cmp eax, 0; jl 2f
    mov edi, 1; mov esi, eax; call a64_mov_rr # direct mov x1, xReg (0 redundant mov!)
    jmp 3f
2:  call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0
3:  xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# 1-arg Optional<str> ops: b64Dec(5), hexDec(7), b64uDec(28), b32Dec(29), urlDec(30)
.Lac_se_1arg_opt:
    mov r14d, 5;  cmp ebx, BUILTIN_ENC_B64_DEC;    je 1f
    mov r14d, 7;  cmp ebx, BUILTIN_ENC_HEX_DEC;    je 1f
    mov r14d, 28; cmp ebx, BUILTIN_ENC_B64U_DEC;   je 1f
    mov r14d, 29; cmp ebx, BUILTIN_ENC_BASE32_DEC; je 1f
    mov r14d, 30
1:  call a64_expr_a
    call a64_mov_x1_x0    # mov x1, x0
    mov edi, dword ptr [r12 + NODE_OFF_D]; mov esi, 4; call a64_lea_var # x4 = &temp_opt
    xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# 2-arg stdlib_ext ops: hmacSha256(2), rand.range(14), path.join(17 or 27)
.Lac_se_2arg:
    mov r14d, 2;  cmp ebx, BUILTIN_CRYPTO_HMAC256; je 1f
    mov r14d, 14; cmp ebx, BUILTIN_RAND_RANGE;     je 1f
    mov r14d, 17
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    mov ecx, dword ptr [rax + NODE_OFF_KIND]
    cmp ecx, NODE_IDENT; je .Lac_se_2arg_nospill
    cmp ecx, NODE_STR;   je .Lac_se_2arg_nospill
    call a64_expr_r13_push
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0
    call a64_pop_x1                # x1 = arg0
    xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret
.Lac_se_2arg_nospill:
    # Only immutable literal pairs have stable keys across arena rewinds.
    # Op 17 still handles all dynamic paths and programs with mutable strings.
    cmp r14d, 17
    jne 1f
    cmp ecx, NODE_STR
    jne 1f
    cmp qword ptr [rip + cg_str_reset_shared], 0
    jne 1f
    movsxd rdx, dword ptr [rax + NODE_OFF_NEXT]
    shl rdx, NODE_SHIFT
    add rdx, qword ptr [rip + g_nodes]
    cmp dword ptr [rdx + NODE_OFF_KIND], NODE_STR
    jne 1f
    mov r14d, 27
1:
    # arg0 is pure (ident/str literal): evaluate arg1 -> x2, then arg0 -> x1 (ZERO stack push/pop!)
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr
    call a64_mov_x2_x0    # mov x2, x0
    mov rdi, r13; call a64_emit_expr
    call a64_mov_x1_x0    # mov x1, x0
    xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# (buf: u8[], len: i64) ops: sha256Bytes(1), randomBytes(3), md5Bytes(25) — clamps 0 <= len <= cap
.Lac_se_buf_len:
    mov r14d, 1;  cmp ebx, BUILTIN_CRYPTO_SHA256_B; je 1f
    mov r14d, 25; cmp ebx, BUILTIN_CRYPTO_MD5_B;    je 1f
    mov r14d, 3
1:  mov r13, qword ptr [r12 + NODE_OFF_A]
    mov rdi, r13; call .Lac_push_u8buf      # pushes ptr, then cap
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]; call a64_emit_expr # x0 = req_len
    WORD_PAIR 0xF100001F, 0x9A9FA000  # cmp x0, #0 ; csel x0, x0, xzr, ge
    call a64_pop_x2                # x2 = cap
    WORD_PAIR 0xEB02001F, 0x9A823002  # cmp x0, x2 ; csel x2, x0, x2, lo (clamped len)
    call a64_pop_x1                # x1 = ptr
    xor edi, edi; mov esi, r14d; call a64_stdlib_op
    call .Lac_bl_stdlib_ext
    jmp .Lae_ret

# ----------------------------------------------------------------------------
# bits.* emitter: ProdArgs = { value, width, count }; width comes from the
# argument's static type so counts/rotates respect the declared integer width.
# ----------------------------------------------------------------------------
.Lac_bits_ext:
    mov r14d, ebx
    sub r14d, BUILTIN_PROD_BASE
    mov edi, 0xD100C3FF; call a64_emit32     # sub sp, sp, #48
    call a64_expr_a
    mov edi, 0xF90003E0; call a64_emit32     # str x0, [sp]
    mov rax, qword ptr [r12 + NODE_OFF_A]
    shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    mov r8d, 64
    cmp ecx, TY_I8;  je .Lcbi_a_w8
    cmp ecx, TY_U8;  je .Lcbi_a_w8
    cmp ecx, TY_I16; je .Lcbi_a_w16
    cmp ecx, TY_U16; je .Lcbi_a_w16
    cmp ecx, TY_I32; je .Lcbi_a_w32
    cmp ecx, TY_U32; je .Lcbi_a_w32
    jmp .Lcbi_a_wdone
.Lcbi_a_w8:  mov r8d, 8;  jmp .Lcbi_a_wdone
.Lcbi_a_w16: mov r8d, 16; jmp .Lcbi_a_wdone
.Lcbi_a_w32: mov r8d, 32
.Lcbi_a_wdone:
    xor edi, edi; mov esi, r8d; call a64_mov_imm64
    mov edi, 0xF90007E0; call a64_emit32     # str x0, [sp, #8]
    cmp ebx, BUILTIN_BITS_ROTL; je .Lcbi_a_arg1
    cmp ebx, BUILTIN_BITS_ROTR; jne .Lcbi_a_call
.Lcbi_a_arg1:
    mov rax, qword ptr [r12 + NODE_OFF_A]; shl rax, NODE_SHIFT
    add rax, qword ptr [rip + g_nodes]
    movsxd rdi, dword ptr [rax + NODE_OFF_NEXT]
    call a64_emit_expr
    mov edi, 0xF9000BE0; call a64_emit32     # str x0, [sp, #16]
.Lcbi_a_call:
    mov edi, 0x910003E1; call a64_emit32     # mov x1, sp
    lea rdi, [rip + g_prod_ops]; mov esi, r14d; call ext_use
    mov esi, eax
    xor edi, edi; call a64_mov_imm64
    # The shared extension entry emits an allocator trampoline even for bits-only programs.
    or  qword ptr [rip + g_used_helpers], HBIT_STR_ALLOC
    bts qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    mov edi, HELPER_PROD_EXT; xor esi, esi; call a64_emit_bl_helper2
    mov edi, 0x9100C3FF; call a64_emit32     # add sp, sp, #48
    movzx eax, byte ptr [r12 + NODE_OFF_TYPE]
    cmp eax, TY_I8;  je .Lcbi_a_i8
    cmp eax, TY_U8;  je .Lcbi_a_u8
    cmp eax, TY_BOOL; je .Lcbi_a_u8
    cmp eax, TY_I16; je .Lcbi_a_i16
    cmp eax, TY_U16; je .Lcbi_a_u16
    cmp eax, TY_I32; je .Lcbi_a_i32
    cmp eax, TY_U32; je .Lcbi_a_u32
    jmp .Lae_ret
.Lcbi_a_i8:  mov edi, 0x93401C00; call a64_emit32; jmp .Lae_ret
.Lcbi_a_i16: mov edi, 0x93403C00; call a64_emit32; jmp .Lae_ret
.Lcbi_a_i32: mov edi, 0x93407C00; call a64_emit32; jmp .Lae_ret
.Lcbi_a_u8:  mov edi, 0x53001C00; call a64_emit32; jmp .Lae_ret
.Lcbi_a_u16: mov edi, 0x53003C00; call a64_emit32; jmp .Lae_ret
.Lcbi_a_u32: mov edi, 0x2A0003E0; call a64_emit32; jmp .Lae_ret

# Generic dispatcher for all 47 Phase 3 & Phase 4 Production Builtins (BUILTIN_PROD_BASE..BUILTIN_PROD_LAST)
.Lac_prod_ext:
    sub ebx, BUILTIN_PROD_BASE
    mov r14d, ebx                           # op (0..46)
    mov edi, 0xD10183FF; call a64_emit32    # sub sp, sp, #96 (ProdArgs: 6 x {ptr/val, len})
    mov r13, qword ptr [r12 + NODE_OFF_A]   # cur arg node idx
    xor r15d, r15d                          # arg index i = 0..5
.Lac_pe_loop:
    cmp r13, -1; je .Lac_pe_call
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movzx ecx, byte ptr [rax + NODE_OFF_TYPE]
    cmp ecx, TY_SLICE_BASE + TY_U8;  je .Lac_pe_buf
    cmp ecx, TY_MSLICE_BASE + TY_U8; je .Lac_pe_buf
    cmp ecx, TY_ARRAY_BASE + TY_U8;  je .Lac_pe_buf
    cmp ecx, TY_VEC_BASE + TY_U8;    je .Lac_pe_buf
    mov rdi, r13; call a64_emit_expr
    mov edi, r15d; shl edi, 16              # imm7 = i*2 at bits 21:15 -> (i*2)<<15 = i<<16
    or  edi, 0xA9007FE0                     # stp x0, xzr, [sp, #(i*16)]
    call a64_emit32
    jmp .Lac_pe_next
.Lac_pe_buf:
    mov rdi, r13; call .Lac_push_u8buf      # pushes ptr, then cap/len
    call a64_pop_x1                # x1 = len
    xor edi, edi; call a64_pop              # x0 = ptr
    mov edi, r15d; shl edi, 16
    or  edi, 0xA90007E0                     # stp x0, x1, [sp, #(i*16)]
    call a64_emit32
.Lac_pe_next:
    mov rax, r13; shl rax, NODE_SHIFT; add rax, qword ptr [rip + g_nodes]
    movsxd r13, dword ptr [rax + NODE_OFF_NEXT]
    inc r15d
    jmp .Lac_pe_loop
.Lac_pe_call:
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&ProdArgs)
    lea rdi, [rip + g_prod_ops]; mov esi, r14d; call ext_use
    mov esi, eax
    xor edi, edi; call a64_mov_imm64
    or  qword ptr [rip + g_used_helpers], HBIT_STR_ALLOC
    bts qword ptr [rip + g_used_helpers2], PROD_EXT_BIT
    mov edi, HELPER_PROD_EXT; xor esi, esi; call a64_emit_bl_helper2
    mov edi, 0x910183FF; call a64_emit32    # add sp, sp, #96
    jmp .Lae_ret
