# compiler/backend/riscv/modules/runtime.inc — RV64 Linux runtime helpers & rodata
# --- RV64 Runtime Helpers (Linux RV64 ecall syscalls: write=64, exit_group=94, clock_gettime=113) ---
rv_emit_runtime_helpers:
    push rbp; mov rbp, rsp
    sub rsp, 16
    mov dword ptr [rbp - 4], -1                # allocation size overflow
    mov dword ptr [rbp - 8], -1                # failed mmap
    push rbx; push r12; push r13; push r14; push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # Transitive dependencies
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz 7f
    bts rbx, HELPER_STR_ALLOC
7:
    bt rbx, HELPER_MAP_SET; jnc 4f
    bts rbx, HELPER_VEC_PUSH
4:  bt rbx, HELPER_STR_SPLIT; jnc 5f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_STR_ALLOC
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
5:  bt rbx, HELPER_SB_APPEND; jnc 6f
    bts rbx, HELPER_STR_LEN
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
6:  bt rbx, HELPER_VEC_PUSH; jnc 3f
    bts rbx, HELPER_VEC_GROW
    bts rbx, HELPER_VEC_FREE
3:  bt rbx, HELPER_SB_TO_STR; jc 1f
    bt rbx, HELPER_STR_SLICE; jc 1f
    bt rbx, HELPER_STR_TRIM; jc 1f
    bt rbx, HELPER_STR_CONCAT; jc 1f
    bt rbx, HELPER_I64_TO_STR; jnc 2f
1:  bts rbx, HELPER_STR_ALLOC
2:  mov qword ptr [rip + g_used_helpers], rbx

    # HELPER_VEC_FREE(a0=&desc): release collection buffer and zero descriptor.
    # Also exposes internal ptr-only entry at [rbp - 16] for growth paths.
    bt rbx, HELPER_VEC_FREE; jnc .Lrvh_vgrow
    cmp qword ptr [rip + g_bss_size], 0x62000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x62000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_FREE * 8], rax
    WORDS
    RV64_LD RV_T0, RV_A0, 0
    RV64_SD RV_ZERO, RV_A0, 0
    RV64_SD RV_ZERO, RV_A0, 8
    RV64_SD RV_ZERO, RV_A0, 16
    RV64_ADDI RV_A0, RV_T0, 0
    WORDS_END
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [rbp - 16], rax
    WORDS
    RV64_B 1, RV_A0, RV_ZERO, 8
    .long 0x00008067
    RV64_ADDI RV_A0, RV_A0, -16
    RV64_LD RV_A1, RV_A0, 0
    WORDS_END
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x61000; call rv_emit_adr
    mov edi, RV_T1; mov esi, 4096; call rv_li
    mov edi, 7; mov esi, RV_A1; mov edx, RV_T1; call rv_emit_b_long; push rax
    # Sub-page small block (64..2048 B): push onto size-class free list.
    WORDS
    RV64_ADDI RV_T2, RV_ZERO, 64
    RV64_ADDI RV_T3, RV_ZERO, 0
    RV64_B 0, RV_A1, RV_T2, 16
    RV_I 0x13, 1, RV_T2, RV_T2, 1
    RV64_ADDI RV_T3, RV_T3, 8
    RV64_B 0, RV_ZERO, RV_ZERO, -12
    RV64_ADD RV_T4, RV_T0, RV_T3
    RV64_LD RV_T5, RV_T4, 0
    RV64_SD RV_T5, RV_A0, 8
    RV64_SD RV_A0, RV_T4, 0
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # Page-aligned mapping: keep largest <= 4 MiB in 1-slot cache, munmap rest.
    mov edi, RV_T1; mov esi, 4194304; call rv_li
    WORDS
    RV64_B 6, RV_T1, RV_A1, 40
    RV64_LD RV_T2, RV_T0, 0x40
    RV64_LD RV_T3, RV_T0, 0x48
    RV64_B 7, RV_T3, RV_A1, 28
    RV64_SD RV_A0, RV_T0, 0x40
    RV64_SD RV_A1, RV_T0, 0x48
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_ADDI RV_A1, RV_T3, 0
    RV64_B 1, RV_A0, RV_ZERO, 8
    .long 0x00008067
    RV64_ADDI RV_A7, RV_ZERO, 215 # munmap
    .long 0x00000073
    .long 0x00008067
    WORDS_END

    # HELPER_VEC_GROW(a0=byte_size) -> a0=data_ptr with 16-byte header at a0-16.
.Lrvh_vgrow:
    bt rbx, HELPER_VEC_GROW; jnc .Lrvh_vpush
    cmp qword ptr [rip + g_bss_size], 0x62000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x62000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_GROW * 8], rax
    mov edi, RV_T4; mov rsi, 0x7FFFFFFFFFFFEFF0; call rv_li
    RV64_B 7, RV_T4, RV_A0, 8
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_ADDI RV_T1, RV_A0, 16
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x61000; call rv_emit_adr
    mov edi, RV_T2; mov esi, 2048; call rv_li
    mov edi, 6; mov esi, RV_T2; mov edx, RV_T1; call rv_emit_b_long; push rax
    # Sub-page slab classes 64..2048 B
    WORDS
    RV64_ADDI RV_T2, RV_ZERO, 64
    RV64_ADDI RV_T3, RV_ZERO, 0
    RV64_B 7, RV_T2, RV_T1, 16
    RV_I 0x13, 1, RV_T2, RV_T2, 1
    RV64_ADDI RV_T3, RV_T3, 8
    RV64_B 0, RV_ZERO, RV_ZERO, -12
    RV64_ADD RV_T4, RV_T0, RV_T3
    RV64_LD RV_A0, RV_T4, 0
    RV64_B 0, RV_A0, RV_ZERO, 20
    RV64_LD RV_T5, RV_A0, 8
    RV64_SD RV_T5, RV_T4, 0
    RV64_ADDI RV_A0, RV_A0, 16
    .long 0x00008067
    RV64_LD RV_A0, RV_T0, 0x30
    RV64_LD RV_T5, RV_T0, 0x38
    RV64_ADD RV_T6, RV_A0, RV_T2
    RV64_B 6, RV_T5, RV_T6, 20
    RV64_SD RV_T6, RV_T0, 0x30
    RV64_SD RV_T2, RV_A0, 0
    RV64_ADDI RV_A0, RV_A0, 16
    .long 0x00008067
    RV64_ADDI RV_A0, RV_ZERO, 0
    WORDS_END
    mov edi, RV_A1; mov esi, 16384; call rv_li
    WORDS
    RV64_ADDI RV_A2, RV_ZERO, 3
    RV64_ADDI RV_A3, RV_ZERO, 34
    RV64_ADDI RV_A4, RV_ZERO, -1
    RV64_ADDI RV_A5, RV_ZERO, 0
    RV64_ADDI RV_A7, RV_ZERO, 222 # mmap
    .long 0x00000073
    RV64_B 4, RV_ZERO, RV_A0, 8
    WORDS_END
    lea rdi, [rbp - 8]; call riscv_link_exit
    mov edi, RV_T5; mov esi, 16384; call rv_li
    WORDS
    RV64_ADD RV_T5, RV_A0, RV_T5
    RV64_ADD RV_T6, RV_A0, RV_T2
    RV64_SD RV_T6, RV_T0, 0x30
    RV64_SD RV_T5, RV_T0, 0x38
    RV64_SD RV_T2, RV_A0, 0
    RV64_ADDI RV_A0, RV_A0, 16
    .long 0x00008067
    WORDS_END
    # Page-aligned mapping (> 2048 B)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_T2; mov esi, 4095; call rv_li
    WORDS
    RV64_ADD RV_T1, RV_T1, RV_T2
    RV_I 0x13, 4, RV_T2, RV_T2, -1
    RV_R 0x33, 7, 0, RV_T2, RV_T1, RV_T2
    RV64_LD RV_A0, RV_T0, 0x40
    RV64_B 0, RV_A0, RV_ZERO, 36
    RV64_LD RV_T3, RV_T0, 0x48
    RV64_B 6, RV_T3, RV_T2, 28
    RV_I 0x13, 1, RV_T4, RV_T2, 2
    RV64_B 6, RV_T4, RV_T3, 20
    RV64_SD RV_ZERO, RV_T0, 0x40
    RV64_SD RV_ZERO, RV_T0, 0x48
    RV64_ADDI RV_A0, RV_A0, 16
    .long 0x00008067
    RV64_ADDI RV_A0, RV_ZERO, 0
    RV64_ADDI RV_A1, RV_T2, 0
    RV64_ADDI RV_A2, RV_ZERO, 3
    RV64_ADDI RV_A3, RV_ZERO, 34
    RV64_ADDI RV_A4, RV_ZERO, -1
    RV64_ADDI RV_A5, RV_ZERO, 0
    RV64_ADDI RV_A7, RV_ZERO, 222 # mmap
    .long 0x00000073
    RV64_B 4, RV_ZERO, RV_A0, 8
    WORDS_END
    lea rdi, [rbp - 8]; call riscv_link_exit
    WORDS
    RV64_SD RV_T2, RV_A0, 0
    RV64_ADDI RV_A0, RV_A0, 16
    .long 0x00008067
    WORDS_END

    # Push one element by copying its complete value. Scalars and aggregates
    # have the same interface: a0=descriptor, a1=source, a2=byte stride.
.Lrvh_vpush:
    bt rbx, HELPER_VEC_PUSH; jnc .Lrvh_set
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_VEC_PUSH * 8], rax
    RV64_LD RV_T0, RV_A0, 8
    RV64_LD RV_T1, RV_A0, 16
    mov edi, 6; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax
    WORDS
    RV64_ADDI RV_SP, RV_SP, -48
    RV64_SD RV_RA, RV_SP, 40
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_SD RV_A2, RV_SP, 16
    RV64_ADD RV_T1, RV_T1, RV_T1
    RV64_B 5, RV_T1, RV_ZERO, 8
    WORDS_END
    lea rdi, [rbp - 4]; call riscv_link_exit
    WORDS
    RV64_B 1, RV_T1, RV_ZERO, 8
    RV64_ADDI RV_T1, RV_ZERO, 8
    RV64_SD RV_T1, RV_SP, 24
    RV_R 0x33, 3, 1, RV_T2, RV_T1, RV_A2 # mulhu
    RV64_B 0, RV_T2, RV_ZERO, 8
    WORDS_END
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV_R 0x33, 0, 1, RV_A0, RV_T1, RV_A2
    mov edi, HELPER_VEC_GROW; call rv_emit_call_helper
    WORDS
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_A2, RV_SP, 16
    RV64_LD RV_T1, RV_SP, 24
    RV64_LD RV_T2, RV_T0, 0
    RV64_SD RV_A0, RV_T0, 0
    RV64_SD RV_T1, RV_T0, 16
    RV64_SD RV_T2, RV_SP, 32
    RV64_LD RV_T3, RV_T0, 8
    RV_R 0x33, 0, 1, RV_T3, RV_T3, RV_A2
    RV64_COPY RV_A0, RV_T2, RV_T3
    RV64_LD RV_A1, RV_SP, 8
    RV64_COPY RV_A0, RV_A1, RV_A2
    RV64_LD RV_T1, RV_T0, 8
    RV64_ADDI RV_T1, RV_T1, 1
    RV64_SD RV_T1, RV_T0, 8
    RV64_LD RV_A0, RV_SP, 32
    WORDS_END
    mov edi, RV_RA
    mov rsi, qword ptr [rbp - 16]
    sub rsi, qword ptr [rip + g_code_len]
    call riscv_encode_jal
    mov edi, eax; call rv_emit32
    WORDS
    RV64_LD RV_RA, RV_SP, 40
    RV64_ADDI RV_SP, RV_SP, 48
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV64_LD RV_T0, RV_A0, 8
    RV64_LD RV_T1, RV_A0, 0
    RV_R 0x33, 0, 1, RV_T2, RV_T0, RV_A2
    RV64_ADD RV_T1, RV_T1, RV_T2
    RV64_COPY RV_T1, RV_A1, RV_A2
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_SD RV_T0, RV_A0, 8
    .long 0x00008067
    WORDS_END

.Lrvh_set:
    # Set.add checks an existing key by value, including the bytes of str
    # keys. Distinct keys are appended to the same 8-byte element storage.
    bt rbx, HELPER_MAP_SET; jnc .Lrvh_set_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_MAP_SET * 8], rax
    WORDS
    RV64_LD RV_T0, RV_A0, 0
    RV64_LD RV_T1, RV_A0, 8
    RV64_B 0, RV_T1, RV_ZERO, 68 # insert
    RV64_LD RV_T2, RV_T0, 0
    RV64_B 0, RV_T2, RV_A1, 52 # duplicate
    RV64_B 0, RV_A2, RV_ZERO, 36 # next key
    RV64_ADDI RV_T3, RV_A1, 0
    RV64_LBU RV_T4, RV_T2, 0
    RV64_LBU RV_T5, RV_T3, 0
    RV64_B 1, RV_T4, RV_T5, 20 # next key
    RV64_B 0, RV_T4, RV_ZERO, 28 # duplicate
    RV64_ADDI RV_T2, RV_T2, 1
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -24 # compare key
    RV64_ADDI RV_T0, RV_T0, 8
    RV64_ADDI RV_T1, RV_T1, -1
    RV64_B 0, RV_ZERO, RV_ZERO, -56 # find key
    RV64_ADDI RV_A0, RV_ZERO, 0
    .long 0x00008067
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_SD RV_RA, RV_SP, 8
    RV64_SD RV_A1, RV_SP, 0
    RV64_ADDI RV_A1, RV_SP, 0
    RV64_ADDI RV_A2, RV_ZERO, 8
    WORDS_END
    mov edi, HELPER_VEC_PUSH; call rv_emit_call_helper
    WORDS
    RV64_LD RV_RA, RV_SP, 8
    RV64_ADDI RV_SP, RV_SP, 16
    RV64_ADDI RV_A0, RV_ZERO, 1
    .long 0x00008067
    WORDS_END
.Lrvh_set_done:

    # T.parse(str). a1/a2 hold the target integer bounds, a3 the result.
    bt rbx, HELPER_STR_PARSE_INT; jnc .Lrvh_parse_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_PARSE_INT * 8], rax
    lea rdi, [rip + .Lrv_bad_int]; mov esi, 15; call rv_add_rodata
    mov edi, RV_A4; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    lea rdi, [rip + .Lrv_int_ovf]; mov esi, 16; call rv_add_rodata
    mov edi, RV_A5; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    mov edi, RV_T5; mov rsi, 1844674407370955161; call rv_li  # u64.MAX / 10
    WORDS
    RV64_ADDI RV_T0, RV_ZERO, 0
    RV64_ADDI RV_T1, RV_ZERO, 0
    RV64_ADDI RV_T2, RV_ZERO, 10
    RV64_LBU RV_T3, RV_A0, 0
    RV64_ADDI RV_T4, RV_ZERO, 45
    RV64_B 1, RV_T3, RV_T4, 20 # check plus
    RV64_B 0, RV_A1, RV_ZERO, 92 # invalid
    RV64_SUB RV_A2, RV_ZERO, RV_A1
    RV64_ADDI RV_T1, RV_ZERO, 1
    RV64_B 0, RV_ZERO, RV_ZERO, 12 # skip sign
    RV64_ADDI RV_T4, RV_ZERO, 43
    RV64_B 1, RV_T3, RV_T4, 12 # digit
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_LBU RV_T3, RV_A0, 0
    RV64_ADDI RV_T3, RV_T3, -48
    RV64_B 7, RV_T3, RV_T2, 56 # invalid
    RV64_B 6, RV_T5, RV_T0, 48 # overflow
    RV_R 0x33, 0, 1, RV_T0, RV_T0, RV_T2
    RV64_ADD RV_T0, RV_T0, RV_T3
    RV64_B 6, RV_T0, RV_T3, 36 # overflow
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_LBU RV_T3, RV_A0, 0
    RV64_B 1, RV_T3, RV_ZERO, -32 # digit
    RV64_B 6, RV_A2, RV_T0, 20 # overflow
    RV64_B 0, RV_T1, RV_ZERO, 8
    RV64_SUB RV_T0, RV_ZERO, RV_T0
    RV64_SD RV_ZERO, RV_A3, 0
    RV64_B 0, RV_ZERO, RV_ZERO, 20 # done
    RV64_ADDI RV_A4, RV_A5, 0
    RV64_ADDI RV_T0, RV_A4, 0
    RV64_ADDI RV_T1, RV_ZERO, 1
    RV64_SD RV_T1, RV_A3, 0
    RV64_SD RV_T0, RV_A3, 8
    RV64_ADDI RV_A0, RV_A3, 0
    .long 0x00008067
    WORDS_END
.Lrvh_parse_done:

    # A split of n bytes yields at most n+1 pointers in collection storage
    # and 2n+1 bytes of NUL-terminated fields in the string arena.
    bt rbx, HELPER_STR_SPLIT; jnc .Lrvh_split_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SPLIT * 8], rax
    WORDS
    RV64_ADDI RV_SP, RV_SP, -64
    RV64_SD RV_RA, RV_SP, 48
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_SD RV_A2, RV_SP, 16
    RV64_ADDI RV_A0, RV_A2, 0
    WORDS_END
    mov edi, HELPER_VEC_FREE; call rv_emit_call_helper
    RV64_LD RV_A0, RV_SP, 0
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    WORDS
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_SD RV_A0, RV_SP, 24
    RV64_ADDI RV_T1, RV_ZERO, 8
    RV_R 0x33, 3, 1, RV_T2, RV_A0, RV_T1
    RV64_B 0, RV_T2, RV_ZERO, 8
    WORDS_END
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_ADD RV_A0, RV_A0, RV_A0
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    WORDS
    RV64_SD RV_A0, RV_SP, 32
    RV64_LD RV_A0, RV_SP, 24
    RV_I 0x13, 1, RV_A0, RV_A0, 3
    WORDS_END
    mov edi, HELPER_VEC_GROW; call rv_emit_call_helper
    WORDS
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_SP, 8
    RV64_LD RV_T2, RV_SP, 16
    RV64_LD RV_T3, RV_SP, 24
    RV64_SD RV_A0, RV_T2, 0
    RV64_SD RV_T3, RV_T2, 16
    RV64_LD RV_T3, RV_SP, 32 # field bytes
    RV64_LD RV_RA, RV_SP, 48
    RV64_ADDI RV_SP, RV_SP, 64
    RV64_ADDI RV_T4, RV_A0, 0 # output pointers
    RV64_LBU RV_T5, RV_T1, 0
    RV64_B 1, RV_T5, RV_ZERO, 40 # start field
    RV64_LBU RV_T5, RV_T0, 0
    RV64_B 0, RV_T5, RV_ZERO, 120 # split done
    RV64_SD RV_T3, RV_T4, 0
    RV64_ADDI RV_T4, RV_T4, 8
    RV64_SB RV_T5, RV_T3, 0
    RV64_SB RV_ZERO, RV_T3, 1
    RV64_ADDI RV_T3, RV_T3, 2
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -32 # single byte
    RV64_SD RV_T3, RV_T4, 0
    RV64_ADDI RV_T4, RV_T4, 8
    RV64_LBU RV_T5, RV_T0, 0
    RV64_B 0, RV_T5, RV_ZERO, 72 # final field
    RV64_ADDI RV_A1, RV_T1, 0
    RV64_ADDI RV_A2, RV_T0, 0
    RV64_LBU RV_A3, RV_A1, 0
    RV64_B 0, RV_A3, RV_ZERO, 40 # matched
    RV64_LBU RV_A4, RV_A2, 0
    RV64_B 1, RV_A3, RV_A4, 16 # copy byte
    RV64_ADDI RV_A1, RV_A1, 1
    RV64_ADDI RV_A2, RV_A2, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -24 # delimiter
    RV64_SB RV_T5, RV_T3, 0
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -56 # next byte
    RV64_ADDI RV_T0, RV_A2, 0
    RV64_SB RV_ZERO, RV_T3, 0
    RV64_ADDI RV_T3, RV_T3, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -80 # start field
    RV64_SB RV_ZERO, RV_T3, 0
    RV64_SUB RV_T4, RV_T4, RV_A0
    RV_I 0x13, 5, RV_T4, RV_T4, 3
    RV64_SD RV_T4, RV_T2, 8
    RV64_ADDI RV_A0, RV_T2, 0
    .long 0x00008067
    WORDS_END
.Lrvh_split_done:

    # StringBuilder stores a buffer, byte count and capacity. Reuse it on
    # clear and grow geometrically. The trailing NUL occupies one byte.
    bt rbx, HELPER_SB_APPEND; jnc .Lrvh_str_snapshot
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_APPEND * 8], rax
    WORDS
    RV64_ADDI RV_SP, RV_SP, -48
    RV64_SD RV_RA, RV_SP, 40
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_B 0, RV_A2, RV_ZERO, 20 # append(str)
    RV64_SB RV_A1, RV_SP, 32 # appendByte(u8)
    RV64_ADDI RV_A1, RV_SP, 32
    RV64_SD RV_A1, RV_SP, 8
    RV64_B 0, RV_ZERO, RV_ZERO, 20
    RV64_ADDI RV_A0, RV_A1, 0
    WORDS_END
    mov edi, HELPER_STR_LEN; call rv_emit_call_helper
    WORDS
    RV64_ADDI RV_A2, RV_A0, 0
    RV64_SD RV_A2, RV_SP, 16
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_T0, 8
    RV64_ADD RV_T2, RV_T1, RV_A2
    RV64_ADDI RV_T2, RV_T2, 1
    RV64_B 4, RV_ZERO, RV_T2, 8
    WORDS_END
    lea rdi, [rbp - 4]; call riscv_link_exit
    RV64_LD RV_T3, RV_T0, 16
    mov edi, 7; mov esi, RV_T3; mov edx, RV_T2; call rv_emit_b_long; push rax
    WORDS
    RV64_ADD RV_A0, RV_T3, RV_T3
    RV64_B 1, RV_A0, RV_ZERO, 8
    RV64_ADDI RV_A0, RV_ZERO, 64
    RV64_B 5, RV_A0, RV_T2, 8 # use exact size if doubling overflows
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_SD RV_A0, RV_SP, 24
    WORDS_END
    mov edi, HELPER_VEC_GROW; call rv_emit_call_helper
    WORDS
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_T0, 8
    RV64_LD RV_T2, RV_T0, 0
    RV64_LD RV_T3, RV_SP, 24
    RV64_SD RV_T3, RV_T0, 16
    RV64_SD RV_A0, RV_T0, 0
    RV64_SD RV_T2, RV_SP, 24
    RV64_COPY RV_A0, RV_T2, RV_T1
    RV64_LD RV_A0, RV_SP, 24
    WORDS_END
    mov edi, RV_RA
    mov rsi, qword ptr [rbp - 16]
    sub rsi, qword ptr [rip + g_code_len]
    call riscv_encode_jal
    mov edi, eax; call rv_emit32
    RV64_LD RV_T0, RV_SP, 0
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV64_LD RV_T1, RV_T0, 8
    RV64_LD RV_T2, RV_T0, 0
    RV64_ADD RV_T2, RV_T2, RV_T1
    RV64_LD RV_A1, RV_SP, 8
    RV64_LD RV_A2, RV_SP, 16
    RV64_ADD RV_T1, RV_T1, RV_A2
    RV64_SD RV_T1, RV_T0, 8
    RV64_COPY RV_T2, RV_A1, RV_A2
    RV64_SB RV_ZERO, RV_T2, 0
    RV64_LD RV_RA, RV_SP, 40
    RV64_ADDI RV_SP, RV_SP, 48
    .long 0x00008067
    WORDS_END

    # Snapshots, slices and trims share the same length-delimited copy.
.Lrvh_str_snapshot:
    mov r13d, -1
    bt rbx, HELPER_SB_TO_STR; jnc .Lrvh_str_slice
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_SB_TO_STR * 8], rax
    RV64_LD RV_A1, RV_A0, 8
    RV64_LD RV_A0, RV_A0, 0
    call rv_emit_j_ph; mov r13, rax
.Lrvh_str_slice:
    mov r14d, -1
    bt rbx, HELPER_STR_SLICE; jnc .Lrvh_str_trim
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SLICE * 8], rax
    # Require 0 <= start <= end and stop at the first NUL. A null
    # result causes an index trap at the caller's source location.
    WORDS
    RV64_B 6, RV_A2, RV_A1, 36
    RV64_ADDI RV_T0, RV_A0, 0
    RV64_ADDI RV_T1, RV_ZERO, 0
    RV64_B 0, RV_T1, RV_A2, 32
    RV64_LBU RV_T2, RV_T0, 0
    RV64_B 0, RV_T2, RV_ZERO, 16
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_ADDI RV_T1, RV_T1, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -20
    RV64_ADDI RV_A0, RV_ZERO, 0
    .long 0x00008067
    RV64_ADD RV_A0, RV_A0, RV_A1
    RV64_SUB RV_A1, RV_A2, RV_A1
    WORDS_END
    call rv_emit_j_ph; mov r14, rax
.Lrvh_str_trim:
    bt rbx, HELPER_STR_TRIM; jnc .Lrvh_str_copy
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_TRIM * 8], rax
    # Track the first byte and the byte after the last non-whitespace byte.
    WORDS
    RV64_ADDI RV_T0, RV_A0, 0
    RV64_ADDI RV_A1, RV_A0, 0
    RV64_LBU RV_T1, RV_T0, 0
    RV64_B 0, RV_T1, RV_ZERO, 64
    RV64_ADDI RV_T2, RV_ZERO, 32
    RV64_B 0, RV_T1, RV_T2, 36
    RV64_ADDI RV_T2, RV_ZERO, 9
    RV64_B 0, RV_T1, RV_T2, 28
    RV64_ADDI RV_T2, RV_ZERO, 10
    RV64_B 0, RV_T1, RV_T2, 20
    RV64_ADDI RV_T2, RV_ZERO, 13
    RV64_B 0, RV_T1, RV_T2, 12
    RV64_ADDI RV_A1, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, 16
    RV64_B 1, RV_T0, RV_A0, 12
    RV64_ADDI RV_A0, RV_A0, 1
    RV64_ADDI RV_A1, RV_A0, 0
    RV64_ADDI RV_T0, RV_T0, 1
    RV64_B 0, RV_ZERO, RV_ZERO, -64
    RV64_SUB RV_A1, RV_A1, RV_A0
    WORDS_END
.Lrvh_str_copy:
    cmp r13d, -1; jne 1f
    cmp r14d, -1; jne 2f
    bt rbx, HELPER_STR_TRIM; jnc .Lrvh_str_done
    jmp 3f
1:  mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    cmp r14d, -1; je 3f
2:  mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
3:
    WORDS
    RV64_ADDI RV_SP, RV_SP, -32
    RV64_SD RV_RA, RV_SP, 24
    RV64_SD RV_A0, RV_SP, 0
    RV64_SD RV_A1, RV_SP, 8
    RV64_ADDI RV_A0, RV_A1, 1
    WORDS_END
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    WORDS
    RV64_LD RV_T0, RV_SP, 0
    RV64_LD RV_T1, RV_SP, 8
    RV64_ADDI RV_T2, RV_A0, 0
    RV64_COPY RV_T2, RV_T0, RV_T1
    RV64_SB RV_ZERO, RV_T2, 0
    RV64_LD RV_RA, RV_SP, 24
    RV64_ADDI RV_SP, RV_SP, 32
    .long 0x00008067
    WORDS_END
.Lrvh_str_done:

    # nanosleep accepts a timespec. Retry EINTR with the remaining time.
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_MISC; jz .Lrvh_sleep_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_MISC * 8], rax
    WORDS
    RV64_B 4, RV_ZERO, RV_A0, 8
    .long 0x00008067
    RV64_ADDI RV_SP, RV_SP, -16
    RV64_ADDI RV_T0, RV_ZERO, 1000
    RV_R 0x33, 5, 1, RV_T1, RV_A0, RV_T0
    RV_R 0x33, 7, 1, RV_T2, RV_A0, RV_T0
    WORDS_END
    mov edi, RV_T0; mov esi, 1000000; call rv_li
    WORDS
    RV_R 0x33, 0, 1, RV_T2, RV_T2, RV_T0
    RV64_SD RV_T1, RV_SP, 0
    RV64_SD RV_T2, RV_SP, 8
    RV64_ADDI RV_A7, RV_ZERO, 101
    RV64_ADDI RV_A1, RV_SP, 0
    RV64_ADDI RV_T0, RV_ZERO, -4
    RV64_ADDI RV_A0, RV_SP, 0
    .long 0x00000073
    RV64_B 0, RV_A0, RV_T0, -8
    RV64_ADDI RV_SP, RV_SP, 16
    .long 0x00008067
    WORDS_END
.Lrvh_sleep_done:
    test ebx, HBIT_STR_STARTS | HBIT_STR_ENDS
    jz 1f
    call riscv_emit_str_affixes
1:
    # HELPER_PRINT_STR(a0=cstr)
    bt rbx, HELPER_PRINT_STR; jnc .Lrvh_nl
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    RV_I 0x13, 0, RV_A1, RV_A0, 0 # a1 = s
    RV_I 0x13, 0, RV_A2, 0, 0   # a2 = 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, RV_T0, RV_A1, RV_A2
    RV_I 0x03, 4, RV_T1, RV_T0, 0 # lbu t1, 0(t0)
    RV_B 0, RV_T1, RV_ZERO, 12 # beq t1, x0, +12
    RV_I 0x13, 0, RV_A2, RV_A2, 1
    WORDS_END
    call rv_j_to_r13
    WORDS
    RV_I 0x13, 0, RV_A0, 0, 1 # fd = 1
    RV_I 0x13, 0, RV_A7, 0, 64 # SYS_write
    .long 0x00000073
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_NL()
.Lrvh_nl:
    bt rbx, HELPER_PRINT_NL; jnc .Lrvh_i64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_I 0x13, 0, RV_T0, 0, 10
    RV_S 0x23, 0, RV_SP, RV_T0, 0
    RV_I 0x13, 0, RV_A0, 0, 1
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_I 0x13, 0, RV_A2, 0, 1
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_SP, RV_SP, 16
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_I64(a0=val)
.Lrvh_i64:
    bt rbx, HELPER_PRINT_I64; jnc .Lrvh_u64
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -32
    RV_I 0x13, 0, RV_A1, RV_SP, 32 # cursor = sp+32
    RV_I 0x13, 0, RV_T3, 0, 0 # neg = 0
    RV_I 0x13, 0, RV_T4, 0, 10 # base = 10
    RV_B 5, RV_A0, RV_ZERO, 12 # bge a0, 0, +12
    RV_I 0x13, 0, RV_T3, 0, 1
    RV_R 0x33, 0, 0x20, RV_A0, RV_ZERO, RV_A0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_A0, RV_T4 # divu
    RV_R 0x33, 7, 1, RV_T1, RV_A0, RV_T4 # remu
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_A0, RV_T0, 0
    WORDS_END
    mov edi, 1; mov esi, RV_A0; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    WORDS
    RV_B 0, RV_T3, RV_ZERO, 16
    RV_I 0x13, 0, RV_T1, 0, 45 # '-'
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_A2, RV_SP, 32
    RV_R 0x33, 0, 0x20, RV_A2, RV_A2, RV_A1
    RV_I 0x13, 0, RV_A0, 0, 1
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_SP, RV_SP, 32
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_U64(a0=val)
.Lrvh_u64:
    bt rbx, HELPER_PRINT_U64; jnc .Lrvh_bool
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -32
    RV_I 0x13, 0, RV_A1, RV_SP, 32
    RV_I 0x13, 0, RV_T4, 0, 10
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_A0, RV_T4
    RV_R 0x33, 7, 1, RV_T1, RV_A0, RV_T4
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_A0, RV_T0, 0
    WORDS_END
    mov edi, 1; mov esi, RV_A0; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    WORDS
    RV_I 0x13, 0, RV_A2, RV_SP, 32
    RV_R 0x33, 0, 0x20, RV_A2, RV_A2, RV_A1
    RV_I 0x13, 0, RV_A0, 0, 1
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_SP, RV_SP, 32
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_BOOL(a0=b)
.Lrvh_bool:
    bt rbx, HELPER_PRINT_BOOL; jnc .Lrvh_f64
    lea rdi, [rip + .Lrv_s_true];  mov esi, 4; call rv_add_rodata; mov r14d, eax
    lea rdi, [rip + .Lrv_s_false]; mov esi, 5; call rv_add_rodata; mov r15d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    mov edi, 0; mov esi, RV_A0; call rv_branch_zero; mov r13, rax
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 4
    call rv_emit_j_ph; push rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r15d; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 5
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV_I 0x13, 0, RV_A0, 0, 1
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    .long 0x00008067
    WORDS_END

    # HELPER_PRINT_F64(a0=f64_bits): exact IEEE-754 parity with x86_64/ARM64
    # Handles NaN, +/-Infinity, -0 -> 0, scientific notation (>=1e15 or <1e-4), 6-digit rounding
.Lrvh_f64:
    bt rbx, HELPER_PRINT_F64; jnc .Lrvh_panic
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -128
    RV_S 0x23, 3, RV_SP, RV_RA, 72
    RV_S 0x23, 3, RV_SP, RV_S1, 80
    RV_S 0x23, 3, RV_SP, RV_S2, 88
    RV_S 0x23, 3, RV_SP, RV_S3, 96
    RV_S 0x23, 3, RV_SP, RV_S4, 104
    RV_S 0x23, 3, RV_SP, RV_S5, 112
    RV_I 0x13, 0, RV_S1, RV_SP, 0 # s1 = out cursor
    # Check exp == 0x7FF (NaN / Inf)
    RV_I 0x13, 5, RV_T0, RV_A0, 52 # srli t0, a0, 52
    RV_I 0x13, 7, RV_T0, RV_T0, 0x7FF
    WORDS_END
    mov edi, RV_T1; mov esi, 0x7FF; call rv_li
    mov edi, 1; mov esi, RV_T0; mov edx, RV_T1; call rv_emit_b_long; push rax # bne not_special
    RV_I 0x13, 1, RV_T2, RV_A0, 12 # slli t2, a0, 12
    mov edi, 0; mov esi, RV_T2; call rv_branch_zero; push rax # beq is_inf
    # NaN
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 78
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_T0, 0, 97
    RV_S 0x23, 0, RV_S1, RV_T0, 1
    RV_I 0x13, 0, RV_T0, 0, 78
    RV_S 0x23, 0, RV_S1, RV_T0, 2
    RV_I 0x13, 0, RV_S1, RV_S1, 3
    WORDS_END
    call rv_emit_j_ph; mov r14, rax # r14 = j write (NaN)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # is_inf
    WORDS
    RV_B 5, RV_A0, RV_ZERO, 16 # bge a0, 0, +16
    RV_I 0x13, 0, RV_T0, 0, 45
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    # "Infinity"
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 73
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_T0, 0, 110
    RV_S 0x23, 0, RV_S1, RV_T0, 1
    RV_I 0x13, 0, RV_T0, 0, 102
    RV_S 0x23, 0, RV_S1, RV_T0, 2
    RV_I 0x13, 0, RV_T0, 0, 105
    RV_S 0x23, 0, RV_S1, RV_T0, 3
    RV_I 0x13, 0, RV_T0, 0, 110
    RV_S 0x23, 0, RV_S1, RV_T0, 4
    RV_I 0x13, 0, RV_T0, 0, 105
    RV_S 0x23, 0, RV_S1, RV_T0, 5
    RV_I 0x13, 0, RV_T0, 0, 116
    RV_S 0x23, 0, RV_S1, RV_T0, 6
    RV_I 0x13, 0, RV_T0, 0, 121
    RV_S 0x23, 0, RV_S1, RV_T0, 7
    RV_I 0x13, 0, RV_S1, RV_S1, 8
    WORDS_END
    call rv_emit_j_ph; mov r13, rax # r13 = j write (Inf)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_special
    # Check +/-0.0: (a0 << 1) == 0 -> emit '0' and write
    RV_I 0x13, 1, RV_T0, RV_A0, 1
    mov edi, 1; mov esi, RV_T0; call rv_branch_zero; push rax # bne not_zero
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 48
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    call rv_emit_j_ph; mov r15, rax # r15 = j write (Zero)
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # not_zero
    # Negative sign
    WORDS
    RV_B 5, RV_A0, RV_ZERO, 24 # bge a0, 0, +24
    RV_I 0x13, 0, RV_T0, 0, 45
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    RV_I 0x13, 1, RV_A0, RV_A0, 1
    RV_I 0x13, 5, RV_A0, RV_A0, 1
    # fa0 = |x|; s2 = use_sci = 0; s3 = exp10 = 0
    RV_R 0x53, 0, 0x79, 10, RV_A0, 0
    RV_I 0x13, 0, RV_S2, 0, 0
    RV_I 0x13, 0, RV_S3, 0, 0
    WORDS_END
    # Scientific notation if fa0 >= 1e15 or fa0 < 1e-4
    mov edi, RV_T0; mov rsi, 0x430C6BF526340000; call rv_li # 1e15
    RV_R 0x53, 0, 0x79, 11, RV_T0, 0
    RV_R 0x53, 0, 0x51, RV_T0, 11, 10 # fle fa1<=fa0
    mov edi, 1; mov esi, RV_T0; call rv_branch_zero; push rax # bne do_sci
    mov edi, RV_T0; mov rsi, 0x3F1A36E2EB1C432D; call rv_li # 1e-4
    RV_R 0x53, 0, 0x79, 11, RV_T0, 0
    RV_R 0x53, 1, 0x51, RV_T0, 10, 11 # flt fa0<fa1
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; push rax # beq skip_sci
    # do_sci: patch first branch here
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    RV_I 0x13, 0, RV_S2, 0, 1 # use_sci = 1
    mov edi, RV_T0; mov rsi, 0x4024000000000000; call rv_li # 10.0 -> fa1
    RV_R 0x53, 0, 0x79, 11, RV_T0, 0
    mov edi, RV_T0; mov rsi, 0x3FF0000000000000; call rv_li # 1.0 -> fa2
    RV_R 0x53, 0, 0x79, 12, RV_T0, 0
    mov edi, RV_T0; mov rsi, 0x4197D78400000000; call rv_li # 1e8 -> fa3
    RV_R 0x53, 0, 0x79, 13, RV_T0, 0
    mov edi, RV_T0; mov rsi, 0x3E45798EE2308C3A; call rv_li # 1e-8 -> fa4
    RV_R 0x53, 0, 0x79, 14, RV_T0, 0
    push r13; push r14; push r15
    # while fa0 >= 1e8: fa0 /= 1e8; s3 += 8
    mov r13, qword ptr [rip + g_code_len]
    RV_R 0x53, 0, 0x51, RV_T0, 13, 10
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; mov r14, rax
    RV_R 0x53, 0, 0x0D, 10, 10, 13
    RV_I 0x13, 0, RV_S3, RV_S3, 8
    call rv_j_to_r13
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 >= 10.0: fa0 /= 10.0; s3 += 1
    mov r13, qword ptr [rip + g_code_len]
    RV_R 0x53, 0, 0x51, RV_T0, 11, 10
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; mov r14, rax
    RV_R 0x53, 0, 0x0D, 10, 10, 11
    RV_I 0x13, 0, RV_S3, RV_S3, 1
    call rv_j_to_r13
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1e-8: fa0 *= 1e8; s3 -= 8
    mov r13, qword ptr [rip + g_code_len]
    RV_R 0x53, 1, 0x51, RV_T0, 10, 14
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; mov r14, rax
    RV_R 0x53, 0, 0x09, 10, 10, 13
    RV_I 0x13, 0, RV_S3, RV_S3, -8
    call rv_j_to_r13
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # while fa0 < 1.0: fa0 *= 10.0; s3 -= 1
    mov r13, qword ptr [rip + g_code_len]
    RV_R 0x53, 1, 0x51, RV_T0, 10, 12
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; mov r14, rax
    RV_R 0x53, 0, 0x09, 10, 10, 11
    RV_I 0x13, 0, RV_S3, RV_S3, -1
    call rv_j_to_r13
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # skip_sci
    pop rax
    # Split fa0 -> s4 = floor(fa0), s5 = round((fa0 - s4) * 1e6)
    WORDS
    RV_R 0x53, 1, 0x61, RV_S4, 10, 3 # fcvt.lu.d
    RV_R 0x53, 0, 0x69, 11, RV_S4, 3 # fcvt.d.lu
    RV_R 0x53, 0, 0x05, 10, 10, 11 # fsub.d
    WORDS_END
    mov edi, RV_T0; mov rsi, 0x412E848000000000; call rv_li # 1e6
    RV_R 0x53, 0, 0x79, 11, RV_T0, 0
    RV_R 0x53, 0, 0x09, 10, 10, 11 # fmul.d
    mov edi, RV_T0; mov rsi, 0x3FE0000000000000; call rv_li # 0.5
    WORDS
    RV_R 0x53, 0, 0x79, 11, RV_T0, 0
    RV_R 0x53, 0, 0x01, 10, 10, 11 # fadd.d
    RV_R 0x53, 1, 0x61, RV_S5, 10, 3 # fcvt.lu.d
    WORDS_END
    # Carry if s5 >= 1000000
    mov edi, RV_T0; mov esi, 1000000; call rv_li
    mov edi, 4; mov esi, RV_S5; mov edx, RV_T0; call rv_emit_b_long; push rax # blt no_carry
    RV_R 0x33, 0, 0x20, RV_S5, RV_S5, RV_T0
    RV_I 0x13, 0, RV_S4, RV_S4, 1
    mov edi, 0; mov esi, RV_S2; call rv_branch_zero; push rax # beq not_sci_carry
    RV_I 0x13, 0, RV_T1, 0, 10
    mov edi, 4; mov esi, RV_S4; mov edx, RV_T1; call rv_emit_b_long; push rax # blt s4<10
    WORDS
    RV_I 0x13, 0, RV_S4, 0, 1
    RV_I 0x13, 0, RV_S5, 0, 0
    RV_I 0x13, 0, RV_S3, RV_S3, 1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # Format s4 (int_part) into [sp+32..sp+64), copy to s1
    push r13; push r14; push r15
    RV_I 0x13, 0, RV_A1, RV_SP, 64
    RV_I 0x13, 0, RV_T4, 0, 10
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_S4, RV_T4
    RV_R 0x33, 7, 1, RV_T1, RV_S4, RV_T4
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_S4, RV_T0, 0
    WORDS_END
    mov edi, 1; mov esi, RV_S4; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    RV_I 0x13, 0, RV_T2, RV_SP, 64
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_A1, RV_T2, 24
    RV_I 0x03, 4, RV_T0, RV_A1, 0
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    call rv_j_to_r13
    # If s5 (frac_part) != 0, append '.' + trimmed 6 digits
    mov edi, 0; mov esi, RV_S5; call rv_branch_zero; mov r14, rax
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 46
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    RV_I 0x13, 0, RV_A1, RV_SP, 64
    RV_I 0x13, 0, RV_T2, 0, 6
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_S5, RV_T4
    RV_R 0x33, 7, 1, RV_T1, RV_S5, RV_T4
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_S5, RV_T0, 0
    RV_I 0x13, 0, RV_T2, RV_T2, -1
    WORDS_END
    mov edi, 1; mov esi, RV_T2; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    RV_I 0x13, 0, RV_T2, RV_SP, 64
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_I 0x03, 4, RV_T0, RV_T2, -1
    RV_I 0x13, 0, RV_T1, 0, 48
    RV_B 1, RV_T0, RV_T1, 12
    RV_I 0x13, 0, RV_T2, RV_T2, -1
    WORDS_END
    call rv_j_to_r13
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_A1, RV_T2, 24
    RV_I 0x03, 4, RV_T0, RV_A1, 0
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    call rv_j_to_r13
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    # If s2 (use_sci) != 0, append 'e' + sign + exp10 (zero-padded to >=2 digits)
    mov edi, 0; mov esi, RV_S2; call rv_branch_zero; mov r15, rax
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 101 # 'e'
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    mov edi, 5; mov esi, RV_S3; call rv_branch_zero; push rax # bge pos_exp
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 45 # '-'
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    RV_R 0x33, 0, 0x20, RV_S3, RV_ZERO, RV_S3
    WORDS_END
    call rv_emit_j_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 43 # '+'
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rax
    WORDS
    RV_I 0x13, 0, RV_T0, 0, 10
    RV_B 5, RV_S3, RV_T0, 16 # bge s3, 10, +16
    RV_I 0x13, 0, RV_T0, 0, 48
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    RV_I 0x13, 0, RV_A1, RV_SP, 64
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_S3, RV_T4
    RV_R 0x33, 7, 1, RV_T1, RV_S3, RV_T4
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_S3, RV_T0, 0
    WORDS_END
    mov edi, 1; mov esi, RV_S3; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    RV_I 0x13, 0, RV_T2, RV_SP, 64
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_A1, RV_T2, 24
    RV_I 0x03, 4, RV_T0, RV_A1, 0
    RV_S 0x23, 0, RV_S1, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    RV_I 0x13, 0, RV_S1, RV_S1, 1
    WORDS_END
    call rv_j_to_r13
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop r15; pop r14; pop r13
    # Patch NaN / Inf / Zero jumps to write syscall
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_R 0x33, 0, 0x20, RV_A2, RV_S1, RV_SP
    RV_I 0x13, 0, RV_A0, 0, 1
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x03, 3, RV_RA, RV_SP, 72
    RV_I 0x03, 3, RV_S1, RV_SP, 80
    RV_I 0x03, 3, RV_S2, RV_SP, 88
    RV_I 0x03, 3, RV_S3, RV_SP, 96
    RV_I 0x03, 3, RV_S4, RV_SP, 104
    RV_I 0x03, 3, RV_S5, RV_SP, 112
    RV_I 0x13, 0, RV_SP, RV_SP, 128
    .long 0x00008067
    WORDS_END

    # HELPER_PANIC(a0=msg): prints "error: panic: <msg>\n" to stderr, exits 101
.Lrvh_panic:
    bt rbx, HELPER_PANIC; jnc .Lrvh_trap
    lea rdi, [rip + .Lrv_s_panic]; mov esi, 14; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_PANIC * 8], rax
    RV_I 0x13, 0, RV_S1, RV_A0, 0 # s1 = msg
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    WORDS
    RV_I 0x13, 0, RV_A2, 0, 14
    RV_I 0x13, 0, RV_A0, 0, 2
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    # strlen(s1)
    RV_I 0x13, 0, RV_A2, 0, 0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, RV_T0, RV_S1, RV_A2
    RV_I 0x03, 4, RV_T1, RV_T0, 0
    RV_B 0, RV_T1, RV_ZERO, 12
    RV_I 0x13, 0, RV_A2, RV_A2, 1
    WORDS_END
    call rv_j_to_r13
    WORDS
    RV_I 0x13, 0, RV_A1, RV_S1, 0
    RV_I 0x13, 0, RV_A0, 0, 2
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_SP, RV_SP, -16
    RV_I 0x13, 0, RV_T0, 0, 10
    RV_S 0x23, 0, RV_SP, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_I 0x13, 0, RV_A2, 0, 1
    RV_I 0x13, 0, RV_A0, 0, 2
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_A0, 0, 101
    RV_I 0x13, 0, RV_A7, 0, 94
    .long 0x00000073
    WORDS_END

    # HELPER_TRAP(a0=packed_code): prints error message to stderr, exits 101
.Lrvh_trap:
    bt rbx, HELPER_TRAP; jnc .Lrvh_streq
    lea rdi, [rip + .Lrv_t_ovf]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_idx]; mov esi, 27; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_div]; mov esi, 24; call rv_add_rodata; push rax
    lea rdi, [rip + .Lrv_t_shf]; mov esi, 33; call rv_add_rodata; push rax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_TRAP * 8], rax
    # kind = (a0 >> 30) & 3 -> 0=ovf, 1=idx, 2=div0, 3=shf
    WORDS
    RV_I 0x13, 5, RV_T0, RV_A0, 30
    RV_I 0x13, 7, RV_T0, RV_T0, 3
    RV_I 0x13, 0, RV_T1, 0, 1
    WORDS_END
    mov edi, 0; mov esi, RV_T0; call rv_branch_zero; push rax  # [0]=ovf
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [1]=idx
    RV_I 0x13, 0, RV_T1, 0, 2
    mov edi, 0; mov esi, RV_T0; mov edx, RV_T1;   call rv_emit_b_long; push rax  # [2]=div
    # shf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 33
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # div
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 24
    call rv_emit_j_ph; mov r14, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # idx
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 27
    call rv_emit_j_ph; mov r13, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # ovf
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov rdx, qword ptr [rsp + 24]; call rv_emit_adr
    RV_I 0x13, 0, RV_A2, 0, 24
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    add rsp, 32
    WORDS
    RV_I 0x13, 0, RV_A0, 0, 2
    RV_I 0x13, 0, RV_A7, 0, 64
    .long 0x00000073
    RV_I 0x13, 0, RV_A0, 0, 101
    RV_I 0x13, 0, RV_A7, 0, 94
    .long 0x00000073
    WORDS_END

    # HELPER_STR_EQ(a0=s1, a1=s2) -> a0 (0/1)
.Lrvh_streq:
    bt rbx, HELPER_STR_EQ; jnc .Lrvh_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_EQ * 8], rax
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_I 0x03, 4, RV_T0, RV_A0, 0
    RV_I 0x03, 4, RV_T1, RV_A1, 0
    RV_B 1, RV_T0, RV_T1, 28 # bne -> ret 0
    RV_B 0, RV_T0, RV_ZERO, 16 # beq 0 -> ret 1
    RV_I 0x13, 0, RV_A0, RV_A0, 1
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    WORDS_END
    call rv_j_to_r13
    WORDS
    RV_I 0x13, 0, RV_A0, 0, 1
    .long 0x00008067
    RV_I 0x13, 0, RV_A0, 0, 0
    .long 0x00008067
    WORDS_END

.Lrvh_scope:
    # The mark saves the allocation cursor, remaining bytes, slab head and
    # previous mark. Preserve a0 in case this runs at a function return.
    test qword ptr [rip + g_used_helpers2], HBIT2_STR_SCOPE; jz .Lrvh_no_scope
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_SCOPE * 8], rax
    RV64_ADDI RV_T6, RV_A0, 0
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    WORDS
    RV64_LD RV_T1, RV_SP, 16
    RV64_LD RV_T2, RV_T0, 16
    RV64_B 0, RV_T2, RV_T1, 28
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_LD RV_A1, RV_T2, 8
    RV64_LD RV_T2, RV_T2, 0
    RV64_ADDI RV_A7, RV_ZERO, 215 # munmap
    .long 0x00000073
    RV64_B 0, RV_ZERO, RV_ZERO, -24
    RV64_SD RV_T1, RV_T0, 16
    RV64_LD RV_T2, RV_SP, 0
    RV64_SD RV_T2, RV_T0, 0
    RV64_LD RV_T2, RV_SP, 8
    RV64_SD RV_T2, RV_T0, 8
    RV64_LD RV_T2, RV_SP, 24
    RV64_SD RV_T2, RV_T0, 24
    RV64_ADDI RV_SP, RV_SP, 32
    RV64_ADDI RV_A0, RV_T6, 0
    .long 0x00008067
    WORDS_END
.Lrvh_no_scope:

    # HELPER_STR_ALLOC(a0=size): use the original BSS slab, then map fresh
    # storage. Returned strings can outlive the function that created them.
.Lrvh_salloc:
    bt rbx, HELPER_STR_ALLOC; jnc .Lrvh_slen
    cmp qword ptr [rip + g_bss_size], 0x60000; jae 1f
    mov qword ptr [rip + g_bss_size], 0x60000
1:  mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_ALLOC * 8], rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x10000; call rv_emit_adr
    # Include alignment padding and the slab header in the signed size.
    WORDS
    RV64_ADDI RV_T4, RV_ZERO, -48
    RV_I 0x13, 5, RV_T4, RV_T4, 1 # srli: INT64_MAX - 23
    RV64_B 7, RV_T4, RV_A0, 8
    WORDS_END
    lea rdi, [rbp - 4]; call riscv_link_exit
    WORDS
    RV64_ADDI RV_T1, RV_A0, 7
    RV_I 0x13, 7, RV_T1, RV_T1, -8
    RV64_LD RV_T2, RV_T0, 0  # next byte
    RV64_LD RV_T3, RV_T0, 8  # remaining bytes
    WORDS_END
    mov edi, 1; mov esi, RV_T2; call rv_branch_zero; push rax
    RV64_ADDI RV_T2, RV_T0, 64
    mov edi, RV_T3; mov esi, 0x4ffc0; call rv_li
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, 7; mov esi, RV_T3; mov edx, RV_T1; call rv_emit_b_long; push rax
    # mmap(NULL, max(aligned_size, 64 KiB), READ|WRITE, PRIVATE|ANON, -1, 0)
    mov edi, RV_T3; mov esi, 65536; call rv_li
    WORDS
    RV64_B 7, RV_T3, RV_T1, 8
    RV64_ADDI RV_T3, RV_T1, 0
    RV64_ADDI RV_A0, RV_ZERO, 0
    RV64_ADDI RV_A1, RV_T3, 16 # previous slab and mapping size
    RV64_ADDI RV_A2, RV_ZERO, 3
    RV64_ADDI RV_A3, RV_ZERO, 34
    RV64_ADDI RV_A4, RV_ZERO, -1
    RV64_ADDI RV_A5, RV_ZERO, 0
    RV64_ADDI RV_A7, RV_ZERO, 222
    .long 0x00000073
    RV64_B 4, RV_ZERO, RV_A0, 8
    WORDS_END
    lea rdi, [rbp - 8]; call riscv_link_exit
    WORDS
    RV64_LD RV_T4, RV_T0, 16
    RV64_SD RV_T4, RV_A0, 0
    RV64_SD RV_A1, RV_A0, 8
    RV64_SD RV_A0, RV_T0, 16
    RV64_ADDI RV_T2, RV_A0, 16
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV64_ADDI RV_A0, RV_T2, 0
    RV64_ADD RV_T2, RV_T2, RV_T1
    RV64_SUB RV_T3, RV_T3, RV_T1
    RV64_SD RV_T2, RV_T0, 0
    RV64_SD RV_T3, RV_T0, 8
    .long 0x00008067
    WORDS_END

    # HELPER_STR_LEN(a0=s) -> a0=len
.Lrvh_slen:
    bt rbx, HELPER_STR_LEN; jnc .Lrvh_scat
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_LEN * 8], rax
    RV_I 0x13, 0, RV_T0, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, RV_T1, RV_A0, RV_T0
    RV_I 0x03, 4, RV_T2, RV_T1, 0
    RV_B 0, RV_T2, RV_ZERO, 12
    RV_I 0x13, 0, RV_T0, RV_T0, 1
    WORDS_END
    call rv_j_to_r13
    RV_I 0x13, 0, RV_A0, RV_T0, 0
    mov edi, 0x00008067; call rv_emit32

    # HELPER_STR_CONCAT(a0=s1, a1=s2) -> a0=new str
.Lrvh_scat:
    bt rbx, HELPER_STR_CONCAT; jnc .Lrvh_i2s
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_STR_CONCAT * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -48
    RV_S 0x23, 3, RV_SP, RV_RA, 40
    RV_S 0x23, 3, RV_SP, RV_S1, 32
    RV_S 0x23, 3, RV_SP, RV_S2, 24
    RV_S 0x23, 3, RV_SP, RV_S3, 16
    RV_S 0x23, 3, RV_SP, RV_S4, 8
    RV_I 0x13, 0, RV_S1, RV_A0, 0
    RV_I 0x13, 0, RV_S2, RV_A1, 0
    # len1 in s3, len2 in s4
    RV_I 0x13, 0, RV_S3, 0, 0
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, RV_T0, RV_S1, RV_S3
    RV_I 0x03, 4, RV_T1, RV_T0, 0
    RV_B 0, RV_T1, RV_ZERO, 12
    RV_I 0x13, 0, RV_S3, RV_S3, 1
    WORDS_END
    call rv_j_to_r13
    RV_I 0x13, 0, RV_S4, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 0, 0, RV_T0, RV_S2, RV_S4
    RV_I 0x03, 4, RV_T1, RV_T0, 0
    RV_B 0, RV_T1, RV_ZERO, 12
    RV_I 0x13, 0, RV_S4, RV_S4, 1
    WORDS_END
    call rv_j_to_r13
    RV_R 0x33, 0, 0, RV_A0, RV_S3, RV_S4
    RV_I 0x13, 0, RV_A0, RV_A0, 1
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    RV_I 0x13, 0, RV_T2, RV_A0, 0 # dst cursor
    # Copy s1 (s3 bytes)
    RV_I 0x13, 0, RV_T3, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_T3, RV_S3, 28
    RV_R 0x33, 0, 0, RV_T0, RV_S1, RV_T3
    RV_I 0x03, 4, RV_T1, RV_T0, 0
    RV_S 0x23, 0, RV_T2, RV_T1, 0
    RV_I 0x13, 0, RV_T2, RV_T2, 1
    RV_I 0x13, 0, RV_T3, RV_T3, 1
    WORDS_END
    call rv_j_to_r13
    # Copy s2 (s4 bytes)
    RV_I 0x13, 0, RV_T3, 0, 0
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_T3, RV_S4, 28
    RV_R 0x33, 0, 0, RV_T0, RV_S2, RV_T3
    RV_I 0x03, 4, RV_T1, RV_T0, 0
    RV_S 0x23, 0, RV_T2, RV_T1, 0
    RV_I 0x13, 0, RV_T2, RV_T2, 1
    RV_I 0x13, 0, RV_T3, RV_T3, 1
    WORDS_END
    call rv_j_to_r13
    WORDS
    RV_S 0x23, 0, RV_T2, RV_ZERO, 0
    RV_I 0x03, 3, RV_S4, RV_SP, 8
    RV_I 0x03, 3, RV_S3, RV_SP, 16
    RV_I 0x03, 3, RV_S2, RV_SP, 24
    RV_I 0x03, 3, RV_S1, RV_SP, 32
    RV_I 0x03, 3, RV_RA, RV_SP, 40
    RV_I 0x13, 0, RV_SP, RV_SP, 48
    .long 0x00008067
    WORDS_END

    # HELPER_I64_TO_STR(a0=n, a1=unsigned) -> a0=str
.Lrvh_i2s:
    bt rbx, HELPER_I64_TO_STR; jnc .Lrvh_os_ac
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_I64_TO_STR * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -48
    RV_S 0x23, 3, RV_SP, RV_RA, 40
    RV_S 0x23, 3, RV_SP, RV_S1, 32
    RV_I 0x13, 0, RV_S1, RV_A0, 0
    RV_I 0x13, 0, RV_A0, 0, 32
    RV64_SD RV_A1, RV_SP, 24
    WORDS_END
    mov edi, HELPER_STR_ALLOC; call rv_emit_call_helper
    WORDS
    RV64_LD RV_T5, RV_SP, 24
    RV_I 0x13, 0, RV_T2, RV_A0, 0 # dst
    RV_I 0x13, 0, RV_A1, RV_SP, 32 # tmp end
    RV_I 0x13, 0, RV_T3, 0, 0
    RV_I 0x13, 0, RV_T4, 0, 10
    RV64_B 1, RV_T5, RV_ZERO, 16
    RV_B 5, RV_S1, RV_ZERO, 12
    RV_I 0x13, 0, RV_T3, 0, 1
    RV_R 0x33, 0, 0x20, RV_S1, RV_ZERO, RV_S1
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_R 0x33, 5, 1, RV_T0, RV_S1, RV_T4
    RV_R 0x33, 7, 1, RV_T1, RV_S1, RV_T4
    RV_I 0x13, 0, RV_T1, RV_T1, 48
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_S1, RV_T0, 0
    WORDS_END
    mov edi, 1; mov esi, RV_S1; call rv_branch_zero
    mov edi, eax; mov esi, r13d; call rv_patch_j
    WORDS
    RV_B 0, RV_T3, RV_ZERO, 16
    RV_I 0x13, 0, RV_T1, 0, 45
    RV_I 0x13, 0, RV_A1, RV_A1, -1
    RV_S 0x23, 0, RV_A1, RV_T1, 0
    RV_I 0x13, 0, RV_T3, RV_SP, 32
    WORDS_END
    mov r13, qword ptr [rip + g_code_len]
    WORDS
    RV_B 5, RV_A1, RV_T3, 24
    RV_I 0x03, 4, RV_T0, RV_A1, 0
    RV_S 0x23, 0, RV_T2, RV_T0, 0
    RV_I 0x13, 0, RV_A1, RV_A1, 1
    RV_I 0x13, 0, RV_T2, RV_T2, 1
    WORDS_END
    call rv_j_to_r13
    WORDS
    RV_S 0x23, 0, RV_T2, RV_ZERO, 0
    RV_I 0x03, 3, RV_S1, RV_SP, 32
    RV_I 0x03, 3, RV_RA, RV_SP, 40
    RV_I 0x13, 0, RV_SP, RV_SP, 48
    .long 0x00008067
    WORDS_END

    # HELPER_OS_ARGC() -> a0
.Lrvh_os_ac:
    bt rbx, HELPER_OS_ARGC; jnc .Lrvh_os_nm
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARGC * 8], rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    RV_I 0x03, 3, RV_A0, RV_T0, 0
    mov edi, 0x00008067; call rv_emit32

    # HELPER_OS_NOW_MS() -> a0
.Lrvh_os_nm:
    bt rbx, HELPER_OS_NOW_MS; jnc .Lrvh_os_arg
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_NOW_MS * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -32
    RV_I 0x13, 0, RV_A0, 0, 0
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_I 0x13, 0, RV_A7, 0, 113
    .long 0x00000073
    RV_I 0x03, 3, RV_T0, RV_SP, 0
    RV_I 0x03, 3, RV_T1, RV_SP, 8
    RV_I 0x13, 0, RV_SP, RV_SP, 32
    WORDS_END
    mov edi, RV_T2; mov rsi, 1000; call rv_li
    RV_R 0x33, 0, 1, RV_T0, RV_T0, RV_T2
    mov edi, RV_T2; mov rsi, 1000000; call rv_li
    WORDS
    RV_R 0x33, 5, 1, RV_T1, RV_T1, RV_T2
    RV_R 0x33, 0, 0, RV_A0, RV_T0, RV_T1
    .long 0x00008067
    WORDS_END

    # HELPER_OS_ARG(a0=idx) -> a0=argv[idx] or ""
.Lrvh_os_arg:
    bt rbx, HELPER_OS_ARG; jnc .Lrvh_fs_raw
    lea rdi, [rip + .Lrv_empty_s]; xor esi, esi; call rv_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_ARG * 8], rax
    mov edi, 4; mov esi, RV_A0; call rv_branch_zero; push rax
    mov edi, RV_T0; mov esi, PATCH_BSS; mov edx, 0x60000; call rv_emit_adr
    RV_I 0x03, 3, RV_T1, RV_T0, 0 # argc
    mov edi, 5; mov esi, RV_A0; mov edx, RV_T1; call rv_emit_b_long; push rax
    WORDS
    RV_I 0x03, 3, RV_T2, RV_T0, 8 # argv
    RV_I 0x13, 1, RV_A0, RV_A0, 3
    RV_R 0x33, 0, 0, RV_T2, RV_T2, RV_A0
    RV_I 0x03, 3, RV_A0, RV_T2, 0
    .long 0x00008067
    WORDS_END
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, r14d; call rv_emit_adr
    mov edi, 0x00008067; call rv_emit32

.Lrvh_fs_raw:
    mov edi, 3; call riscv_emit_fs_helpers

.Lrvh_osexec:
    test qword ptr [rip + g_used_helpers2], HBIT2_OS_EXEC; jz .Lrvh_done
    mov rax, qword ptr [rip + g_code_len]; mov qword ptr [r12 + HELPER_OS_EXEC * 8], rax
    WORDS
    RV_I 0x13, 0, RV_SP, RV_SP, -48
    RV_S 0x23, 3, RV_SP, RV_S1, 40
    RV_I 0x13, 0, RV_S1, RV_A0, 0 # s1 = cmd
    # clone(SIGCHLD=17, 0, 0, 0, 0)
    RV_I 0x13, 0, RV_A0, 0, 17
    RV_I 0x13, 0, RV_A1, 0, 0
    RV_I 0x13, 0, RV_A2, 0, 0
    RV_I 0x13, 0, RV_A3, 0, 0
    RV_I 0x13, 0, RV_A4, 0, 0
    RV_I 0x13, 0, RV_A7, 0, 220
    .long 0x00000073
    WORDS_END
    mov edi, 4; mov esi, RV_A0; call rv_branch_zero; push rax # [1] err
    mov edi, 1; mov esi, RV_A0; call rv_branch_zero; push rax # [2] parent
    # child: argv at [sp+0..24] = {"/bin/sh", "-c", cmd, NULL}
    lea rdi, [rip + .Lrv_s_sh]; mov esi, 7; call rv_add_rodata
    mov edi, RV_A0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    RV_S 0x23, 3, RV_SP, RV_A0, 0
    lea rdi, [rip + .Lrv_s_dashc]; mov esi, 2; call rv_add_rodata
    mov edi, RV_T0; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    WORDS
    RV_S 0x23, 3, RV_SP, RV_T0, 8
    RV_S 0x23, 3, RV_SP, RV_S1, 16
    RV_S 0x23, 3, RV_SP, RV_ZERO, 24
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_I 0x13, 0, RV_A2, 0, 0
    RV_I 0x13, 0, RV_A7, 0, 221 # execve
    .long 0x00000073
    RV_I 0x13, 0, RV_A0, 0, 127
    RV_I 0x13, 0, RV_A7, 0, 94
    .long 0x00000073
    WORDS_END
    # parent:
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [2]
    WORDS
    RV_I 0x13, 0, RV_A1, RV_SP, 0
    RV_I 0x13, 0, RV_A2, 0, 0
    RV_I 0x13, 0, RV_A3, 0, 0
    RV_I 0x13, 0, RV_A7, 0, 260 # wait4
    .long 0x00000073
    RV_I 0x03, 2, RV_A0, RV_SP, 0 # lw a0, 0(sp)
    RV_I 0x13, 5, RV_A0, RV_A0, 8 # srli a0, a0, 8
    RV_I 0x13, 7, RV_A0, RV_A0, 0xFF
    WORDS_END
    call rv_emit_j_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j # [1]
    RV_I 0x13, 0, RV_A0, 0, -1
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV_I 0x03, 3, RV_S1, RV_SP, 40
    RV_I 0x13, 0, RV_SP, RV_SP, 48
    .long 0x00008067
    WORDS_END

.Lrvh_done:
    # Safety checks and mmap failures share one Linux stderr/exit_group
    # path. No return through a partially initialized descriptor.
    bt rbx, HELPER_STR_ALLOC; jc 1f
    bt rbx, HELPER_VEC_GROW; jnc .Lrvh_cleanup
1:  mov edi, dword ptr [rbp - 4]; call riscv_patch_exits
    lea rdi, [rip + .Lrv_alloc_ovf]; mov esi, 32; call rv_add_rodata
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    RV64_ADDI RV_A2, RV_ZERO, 32
    call rv_emit_j_ph; push rax
    mov edi, dword ptr [rbp - 8]; call riscv_patch_exits
    lea rdi, [rip + .Lrv_alloc_fail]; mov esi, 25; call rv_add_rodata
    mov edi, RV_A1; mov esi, PATCH_RODATA; mov edx, eax; call rv_emit_adr
    RV64_ADDI RV_A2, RV_ZERO, 25
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call rv_patch_j
    WORDS
    RV64_ADDI RV_A0, RV_ZERO, 2
    RV64_ADDI RV_A7, RV_ZERO, 64
    .long 0x00000073
    RV64_ADDI RV_A0, RV_ZERO, 101
    RV64_ADDI RV_A7, RV_ZERO, 94
    .long 0x00000073
    WORDS_END
.Lrvh_cleanup:
    pop r15; pop r14; pop r13; pop r12; pop rbx
    leave
    ret

SEC_RODATA
.Lrv_size_log: .byte 0, 3, 0, 3, 3, 0, 1, 2, 0, 1, 2, 3, 2, 3
.Lrv_main:     .asciz "main"
.Lrv_empty_s:  .asciz ""
.Lrv_s_sh:     .asciz "/bin/sh"
.Lrv_s_dashc:  .asciz "-c"
.Lrv_no_main:  .asciz "error: no 'main' function found in program\n"
.Lrv_s_true:   .ascii "true"
.Lrv_alloc_ovf:  .ascii "error: allocation size overflow\n"
.Lrv_alloc_fail: .ascii "error: allocation failed\n"
.Lrv_bad_int:  .ascii "invalid integer"
.Lrv_int_ovf:  .ascii "integer overflow"
.Lrv_s_false:  .ascii "false"
.Lrv_s_panic:  .ascii "error: panic: "
.Lrv_s_assert: .ascii "assertion failed"
.Lrv_t_ovf:    .ascii "error: integer overflow\n"
.Lrv_t_idx:    .ascii "error: index out of bounds\n"
.Lrv_t_div:    .ascii "error: division by zero\n"
.Lrv_t_shf:    .ascii "error: shift amount out of range\n"
.Lrv_asm_err:  .asciz "error[E0501]: unknown or unsupported inline asm instruction for RISC-V\n"
.Lrv_jump_err: .asciz "error[E0501]: RISC-V jump exceeds the signed 21-bit range of jal\n"
.Lrva_s_nop:   .asciz "nop"
.Lrva_s_wfi:   .asciz "wfi"
.Lrva_s_ebrk:  .asciz "ebreak"
.Lrva_s_ecall: .asciz "ecall"
.Lrva_s_fence: .asciz "fence"
.Lrva_s_ret:   .asciz "ret"
SEC_RELRO
.p2align 3
.Lasm_rv_tab:
    .quad .Lrva_s_nop;   .long 0x00000013, 0
    .quad .Lrva_s_wfi;   .long 0x10500073, 0
    .quad .Lrva_s_ebrk;  .long 0x00100073, 0
    .quad .Lrva_s_ecall; .long 0x00000073, 0
    .quad .Lrva_s_fence; .long 0x0FF0000F, 0
    .quad .Lrva_s_ret;   .long 0x00008067, 0
    .quad 0, 0
