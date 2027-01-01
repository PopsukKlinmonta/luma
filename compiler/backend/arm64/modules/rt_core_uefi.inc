# compiler/backend/arm64/modules/rt_core_uefi.inc — Runtime: print/trap & UEFI helpers
# --- ARM64 Runtime Helpers (emitted directly as ARM64 machine code) ---
a64_emit_runtime_helpers:
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

    # --- HELPER_PRINT_STR(x0=cstr) ---
    test rbx, HBIT_PRINT_STR
    jz .Larh_nl
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_STR * 8], rax
    mov edi, 0xAA0003E1; call a64_emit32    # mov x1, x0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x38626823; call a64_emit32    # ldrb w3, [x1, x2]
    mov edi, 3; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0x91000442; call a64_emit32    # add x2, x2, #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_stdout_write
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_nl:
    test rbx, HBIT_PRINT_NL
    jz .Larh_i64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_NL * 8], rax
    mov edi, 0xD2800143; call a64_emit32    # mov x3, #10 ('\n')
    mov edi, 0xF81F0FE3; call a64_emit32    # str x3, [sp, #-16]!
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xD2800022; call a64_emit32    # mov x2, #1
    call a64_emit_stdout_write
    mov edi, 0x910043FF; call a64_emit32    # add sp, sp, #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_i64:
    test rbx, HBIT_PRINT_I64
    jz .Larh_u64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_I64 * 8], rax
    # sub sp, sp, #32; x1 = sp + 32 (cursor), x5 = 0 (neg flag), x6 = 10
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800005; call a64_emit32    # mov x5, #0
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 10; call a64_emit_bcond_ph     # b.ge pos
    mov r14, rax
    mov edi, 0xD2800025; call a64_emit32    # mov x5, #1
    mov edi, 0xCB0003E0; call a64_emit32    # neg x0, x0 (unsigned magnitude works for i64.MIN too!)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Digit loop (do-while using udiv so 2^63 works for i64.MIN!)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60803; call a64_emit32    # udiv x3, x0, x6
    mov edi, 0x9B068064; call a64_emit32    # msub x4, x3, x6, x0 (rem = x0 - x3*10)
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    mov edi, 0; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    # If x5 != 0, prepend '-'
    mov edi, 5; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0xD28005A4; call a64_emit32    # mov x4, #45 ('-')
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # len = (sp + 32) - x1
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xCB010042; call a64_emit32    # sub x2, x2, x1
    call a64_emit_stdout_write
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_u64:
    test rbx, HBIT_PRINT_U64
    jz .Larh_f64
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_U64 * 8], rax
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xD2800146; call a64_emit32    # mov x6, #10
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9AC60803; call a64_emit32    # udiv x3, x0, x6
    mov edi, 0x9B068064; call a64_emit32    # msub x4, x3, x6, x0
    mov edi, 0x9100C084; call a64_emit32    # add x4, x4, #'0'
    mov edi, 0x381FFC24; call a64_emit32    # strb w4, [x1, #-1]!
    mov edi, 0xAA0303E0; call a64_emit32    # mov x0, x3
    mov edi, 0; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xCB010042; call a64_emit32    # sub x2, x2, x1
    call a64_emit_stdout_write
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_f64:
    test rbx, HBIT_PRINT_F64
    jz .Larh_bool
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_F64 * 8], rax
    mov edi, 0xD10183FF; call a64_emit32    # sub sp, sp, #96
    mov edi, 0x910003E9; call a64_emit32    # mov x9, sp
    mov edi, 0xAA0003EA; call a64_emit32    # mov x10, x0
    mov edi, 0xD374FD41; call a64_emit32    # lsr x1, x10, #52
    mov edi, 0x92402821; call a64_emit32    # and x1, x1, #0x7FF
    mov edi, 0xF11FFC3F; call a64_emit32    # cmp x1, #0x7FF
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 0xD374CD42; call a64_emit32    # lsl x2, x10, #12
    mov edi, 2; call a64_emit_cbz_ph; push rax
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x61; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x4E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x49; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x66; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x6E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x69; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x74; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov esi, 0x79; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r13, rax
    pop r14
    pop rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD37FF942; call a64_emit32    # lsl x2, x10, #1
    mov edi, 2; call a64_emit_cbnz_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov r15, rax
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100015F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 1; mov rsi, 0x7FFFFFFFFFFFFFFF; call a64_mov_imm64
    mov edi, 0x8A01014A; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9E670140; call a64_emit32
    mov edi, 0xD280000B; call a64_emit32
    mov edi, 0xD280000C; call a64_emit32
    mov edi, 1; mov rsi, 0x430C6BF526340000; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov rsi, 0x3F1A36E2EB1C432D; call a64_mov_imm64
    mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280002C; call a64_emit32
    mov edi, 1; mov rsi, 0x4024000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 2; mov rsi, 0x3FF0000000000000; call a64_mov_imm64; mov edi, 0x9E670042; call a64_emit32
    mov edi, 3; mov rsi, 0x4202A05F20000000; call a64_mov_imm64; mov edi, 0x9E670063; call a64_emit32
    mov edi, 4; mov rsi, 0x3DDB7CDFD9D7BDBB; call a64_mov_imm64; mov edi, 0x9E670084; call a64_emit32
    push r13; push r14; push r15
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E632000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E631800; call a64_emit32
    mov edi, 0x9100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E612000; call a64_emit32
    mov edi, 4; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E611800; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E642000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E630800; call a64_emit32
    mov edi, 0xD100296B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x1E622000; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 0xD100056B; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rax
    mov edi, 0x9E78000D; call a64_emit32
    mov edi, 0x9E6201A1; call a64_emit32
    mov edi, 0x1E613800; call a64_emit32
    mov edi, 1; mov rsi, 0x412E848000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E610800; call a64_emit32
    mov edi, 1; mov rsi, 0x3FE0000000000000; call a64_mov_imm64; mov edi, 0x9E670021; call a64_emit32
    mov edi, 0x1E612800; call a64_emit32
    mov edi, 0x9E78000E; call a64_emit32
    mov edi, 1; mov esi, 1000000; call a64_mov_imm64
    mov edi, 0xEB0101DF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xCB0101CE; call a64_emit32
    mov edi, 0x910005AD; call a64_emit32
    mov edi, 12; call a64_emit_cbz_ph; push rax
    mov edi, 0xF10029BF; call a64_emit32
    mov edi, 11; call a64_emit_bcond_ph; push rax
    mov edi, 0xD280002D; call a64_emit32
    mov edi, 0xD280000E; call a64_emit32
    mov edi, 0x9100056B; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    push r13; push r14; push r15
    mov edi, 0xD280014F; call a64_emit32
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09A3; call a64_emit32
    mov edi, 0x9B0FB464; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303ED; call a64_emit32
    mov edi, 13; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 14; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x2E; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0x91001925; call a64_emit32
    mov edi, 0xD28000C6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF09C3; call a64_emit32
    mov edi, 0x9B0FB864; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EE; call a64_emit32
    mov edi, 0xF10004C6; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x91001929; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x385FF121; call a64_emit32
    mov edi, 0xF100C03F; call a64_emit32
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xD1000529; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 12; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 1; mov esi, 0x65; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xF100017F; call a64_emit32
    mov edi, 10; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x2D; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    mov edi, 0xCB0B03EB; call a64_emit32
    call a64_emit_b_ph; push rax
    mov rdi, qword ptr [rsp + 8]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, 0x2B; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    pop rax
    mov edi, 0xF100297F; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; push rax
    mov edi, 1; mov esi, 0x30; call a64_mov_imm64; mov edi, 0x38001521; call a64_emit32
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910143E5; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x9ACF0963; call a64_emit32
    mov edi, 0x9B0FAC64; call a64_emit32
    mov edi, 0x9100C084; call a64_emit32
    mov edi, 0x381FFCA4; call a64_emit32
    mov edi, 0xAA0303EB; call a64_emit32
    mov edi, 11; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r13d; call a64_patch_b19
    mov edi, 0x910143E6; call a64_emit32
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB0600BF; call a64_emit32
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x384014A1; call a64_emit32
    mov edi, 0x38001521; call a64_emit32
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    pop r15; pop r14; pop r13
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010122; call a64_emit32    # sub x2, x9, x1
    call a64_emit_stdout_write
    mov edi, 0x910183FF; call a64_emit32    # add sp, sp, #96
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_bool:
    test rbx, HBIT_PRINT_BOOL
    jz .Larh_panic
    lea rdi, [rip + .La64_s_true];  mov esi, 4; call a64_add_rodata; mov r13d, eax
    lea rdi, [rip + .La64_s_false]; mov esi, 5; call a64_add_rodata; mov r14d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PRINT_BOOL * 8], rax
    xor edi, edi; call a64_emit_cbz_ph
    mov r15, rax
    mov edi, 1; mov esi, r13d; call a64_emit_adr_rodata
    mov edi, 0xD2800082; call a64_emit32    # mov x2, #4
    call a64_emit_b_ph
    push rax
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 1; mov esi, r14d; call a64_emit_adr_rodata
    mov edi, 0xD28000A2; call a64_emit32    # mov x2, #5
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26
    call a64_emit_stdout_write
    mov edi, 0xD65F03C0; call a64_emit32    # ret

.Larh_panic:
    test rbx, HBIT_PANIC
    jz .Larh_trap
    lea rdi, [rip + .La64_t_panic]; mov esi, 14; call a64_add_rodata; mov r13d, eax
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [r12 + HELPER_PANIC * 8], rax
    mov edi, 0xD10843FF; call a64_emit32    # sub sp, sp, #528
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0 (msg)
    mov edi, 11; mov esi, r13d; call a64_emit_adr_rodata
    mov r14, qword ptr [rip + g_code_len]   # loop 1: copy "error: panic: "
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph
    mov r15, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9107D3ED; call a64_emit32    # add x13, sp, #500
    mov r14, qword ptr [rip + g_code_len]   # loop 2: copy msg up to 500B
    mov edi, 0x3840152C; call a64_emit32    # ldrb w12, [x9], #1
    mov edi, 12; call a64_emit_cbz_ph
    push rax
    mov edi, 0xEB0D015F; call a64_emit32    # cmp x10, x13
    mov edi, 2; call a64_emit_bcond_ph      # b.hs done
    mov r15, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r14d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r15d; call a64_patch_b19
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD280014C; call a64_emit32    # mov x12, #10 ('\n')
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010142; call a64_emit32    # sub x2, x10, x1
    call a64_emit_stderr_abort

.Larh_trap:
    test rbx, HBIT_TRAP
    jz .Larh_uefi
    call a64_emit_trap_helper

.Larh_uefi:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    jne .Larh_done
    test qword ptr [rip + g_used_helpers], HBIT_UEFI_WRITE
    jz 1f
    call a64_emit_uefi_write_helper
1:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_VENDOR
    jz 2f
    call a64_emit_uefi_vendor_helper
2:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_MEM
    jz 3f
    call a64_emit_uefi_mem_helper
3:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_CONCTL
    jz 4f
    call a64_emit_uefi_conctl_helper
4:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_KEY
    jz 5f
    call a64_emit_uefi_key_helper
5:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_STALL
    jz 6f
    call a64_emit_uefi_stall_helper
6:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_RESET
    jz 7f
    call a64_emit_uefi_reset_helper
7:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_FS
    jz 8f
    call a64_emit_uefi_fs_helper
8:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BOOT
    jz 9f
    call a64_emit_uefi_boot_helper
9:  test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_GOP
    jz 10f
    call a64_emit_uefi_gop_helper
10: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_SYS
    jz 11f
    call a64_emit_uefi_sys_helper
11: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_TIME
    jz 12f
    call a64_emit_uefi_time_helper
12: test qword ptr [rip + g_used_helpers2], HBIT2_UEFI_BLT
    jz 13f
    call a64_emit_uefi_blt_helper
13: bt qword ptr [rip + g_used_helpers2], UEFI_FS_RW_BIT
    jnc 14f
    call a64_emit_uefi_fs_rw_helper
14: bt qword ptr [rip + g_used_helpers2], UEFI_VAR_BIT
    jnc .Larh_done
    call a64_emit_uefi_var_helper

.Larh_done:
    call a64_emit_str_helpers
    call a64_emit_net_helpers
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_trap_helper(): emits __rt_trap(x0=code, x1=index, x2=len, x3=fn_name, x4=mod_path)
# Plus per-module trampolines if g_mod_count > 1.
a64_emit_trap_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96                             # rodata offsets for trap strings
    push rbx
    push r12
    push r13
    push r14
    push r15

    # Store all static trap strings in rodata
    lea rdi, [rip + .La64_t_err];  mov esi, 7;  call a64_add_rodata; mov dword ptr [rbp - 4],  eax
    lea rdi, [rip + .La64_t_ovf];  mov esi, 16; call a64_add_rodata; mov dword ptr [rbp - 8],  eax
    lea rdi, [rip + .La64_t_idx];  mov esi, 19; call a64_add_rodata; mov dword ptr [rbp - 12], eax
    lea rdi, [rip + .La64_t_div];  mov esi, 16; call a64_add_rodata; mov dword ptr [rbp - 16], eax
    lea rdi, [rip + .La64_t_shf];  mov esi, 25; call a64_add_rodata; mov dword ptr [rbp - 20], eax
    lea rdi, [rip + .La64_t_ix1];  mov esi, 8;  call a64_add_rodata; mov dword ptr [rbp - 24], eax
    lea rdi, [rip + .La64_t_ix2];  mov esi, 9;  call a64_add_rodata; mov dword ptr [rbp - 28], eax
    lea rdi, [rip + .La64_t_at];   mov esi, 4;  call a64_add_rodata; mov dword ptr [rbp - 32], eax
    lea rdi, [rip + .La64_t_fn];   mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 36], eax
    lea rdi, [rip + .La64_t_def];  mov esi, 14; call a64_add_rodata; mov dword ptr [rbp - 40], eax
    mov rdi, qword ptr [rip + g_src_path]
    call cstr_len
    mov rsi, rax
    mov rdi, qword ptr [rip + g_src_path]
    call a64_add_rodata
    mov dword ptr [rbp - 44], eax           # default single-file path

    # Emit two tiny local sub-helpers:
    #   cat(x10=dst, x11=src_cstr) -> advances x10
    mov r12, qword ptr [rip + g_code_len]   # r12 = cat_off
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph
    mov r14, rax
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    #   num(x10=dst, x11=signed_val) -> appends decimal, advances x10 (uses x12..x15, sp-32)
    mov r13, qword ptr [rip + g_code_len]   # r13 = num_off
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0x910083EC; call a64_emit32    # add x12, sp, #32 (rev cursor)
    mov edi, 0xD280014D; call a64_emit32    # mov x13, #10
    mov edi, 0xF100017F; call a64_emit32    # cmp x11, #0
    mov edi, 10; call a64_emit_bcond_ph     # b.ge pos
    mov r14, rax
    mov edi, 0xD28005AE; call a64_emit32    # mov x14, #45 ('-')
    mov edi, 0x3800154E; call a64_emit32    # strb w14, [x10], #1
    mov edi, 0xCB0B03EB; call a64_emit32    # neg x11, x11
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov r15, qword ptr [rip + g_code_len]   # digit loop
    mov edi, 0x9ACD096E; call a64_emit32    # udiv x14, x11, x13
    mov edi, 0x9B0DADCF; call a64_emit32    # msub x15, x14, x13, x11
    mov edi, 0x9100C1EF; call a64_emit32    # add x15, x15, #'0'
    mov edi, 0x381FFD8F; call a64_emit32    # strb w15, [x12, #-1]!
    mov edi, 0xAA0E03EB; call a64_emit32    # mov x11, x14
    mov edi, 11; call a64_emit_cbnz_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b19
    # Copy [x12 .. sp+32) into x10
    mov edi, 0x910083EE; call a64_emit32    # add x14, sp, #32
    mov r15, qword ptr [rip + g_code_len]
    mov edi, 0xEB0E019F; call a64_emit32    # cmp x12, x14
    mov edi, 10; call a64_emit_bcond_ph     # b.ge done
    mov r14, rax
    mov edi, 0x3840158F; call a64_emit32    # ldrb w15, [x12], #1
    mov edi, 0x3800154F; call a64_emit32    # strb w15, [x10], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r15d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    # --- __rt_trap entry ---
    # Save x0..x4 into x19..x23; allocate 1024B stack buffer (sp); x10 = sp
    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_TRAP * 8], rax
    mov qword ptr [rbp - 56], rax           # save __rt_trap entry offset

    mov edi, 0xD11003FF; call a64_emit32    # sub sp, sp, #1024
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (code)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (index)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (len)
    mov edi, 0xAA0303F6; call a64_emit32    # mov x22, x3 (fn_name)
    mov edi, 0xAA0403F7; call a64_emit32    # mov x23, x4 (mod_path)
    mov edi, 0x910003EA; call a64_emit32    # mov x10, sp

    # "error: "
    mov edi, 11; mov esi, dword ptr [rbp - 4]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # Select kind string by (x19 >> 30) & 3 -> x9
    mov edi, 0xD35E7E69; call a64_emit32    # ubfx x9, x19, #30, #2
    mov edi, 11; mov esi, dword ptr [rbp - 8];  call a64_emit_adr_rodata   # ovf
    mov edi, 0xF100053F; call a64_emit32    # cmp x9, #1
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 12]; call a64_emit_adr_rodata   # idx
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100093F; call a64_emit32    # cmp x9, #2
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 16]; call a64_emit_adr_rodata   # div
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000D3F; call a64_emit32    # cmp x9, #3
    mov edi, 1; call a64_emit_bcond_ph; push rax
    mov edi, 11; mov esi, dword ptr [rbp - 20]; call a64_emit_adr_rodata   # shf
    pop rdi; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # If kind == 1 (TRAP_INDEX - 1): append " (index <x20>, length <x21>)"
    mov edi, 0xF100053F; call a64_emit32    # cmp x9, #1
    mov edi, 1; call a64_emit_bcond_ph
    mov qword ptr [rbp - 64], rax
    mov edi, 11; mov esi, dword ptr [rbp - 24]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1403EB; call a64_emit32    # mov x11, x20
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, 11; mov esi, dword ptr [rbp - 28]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1503EB; call a64_emit32    # mov x11, x21
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, 0xD280052C; call a64_emit32    # mov x12, #41 (')')
    mov edi, 0x3800154C; call a64_emit32    # strb w12, [x10], #1
    mov edi, dword ptr [rbp - 64]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # Test TRAP_REL_FLAG (bit 29 of x19): tbz x19, #29, debug_loc
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, .
    mov qword ptr [rbp - 64], rbx
    # Release: " in function '<x22>' (defined at "
    mov edi, 11; mov esi, dword ptr [rbp - 36]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 0xAA1603EB; call a64_emit32    # mov x11, x22
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, 11; mov esi, dword ptr [rbp - 40]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    call a64_emit_b_ph
    mov qword ptr [rbp - 72], rax

    # Debug: " at "
    mov edi, dword ptr [rbp - 64]
    mov rsi, qword ptr [rip + g_code_len]
    # Patch tbz imm14
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, 11; mov esi, dword ptr [rbp - 32]; call a64_emit_adr_rodata
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # Path: single-file uses rodata path, multi-file uses x23
    cmp qword ptr [rip + g_mod_count], 1
    ja 1f
    mov edi, 11; mov esi, dword ptr [rbp - 44]; call a64_emit_adr_rodata
    jmp 2f
1:  mov edi, 0xAA1703EB; call a64_emit32    # mov x11, x23
2:  mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r12d; call a64_patch_b26

    # ':' + line ((x19 >> 12) & 0x1FFFF)
    mov edi, 0xD280074C; call a64_emit32    # mov x12, #58 (':')
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0xD34C726B; call a64_emit32    # ubfx x11, x19, #12, #17
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26

    # If release -> ')' else ':' + col (x19 & 0xFFF)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x36E80013; call a64_emit32    # tbz w19, #29, debug_col
    mov qword ptr [rbp - 64], rbx
    mov edi, 0xD280052C; call a64_emit32    # ')'
    mov edi, 0x3800154C; call a64_emit32
    call a64_emit_b_ph
    mov qword ptr [rbp - 72], rax

    mov edi, dword ptr [rbp - 64]
    mov rsi, qword ptr [rip + g_code_len]
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, 0xD280074C; call a64_emit32    # ':'
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0x92402E6B; call a64_emit32    # and x11, x19, #0xFFF
    mov rbx, qword ptr [rip + g_code_len]; mov edi, 0x94000000; call a64_emit32
    mov edi, ebx; mov esi, r13d; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b26

    # '\n', write(2, sp, x10 - sp), exit(101) (or UEFI ConOut write + EFI_ABORTED)
    mov edi, 0xD280014C; call a64_emit32    # '\n'
    mov edi, 0x3800154C; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xCB010142; call a64_emit32    # sub x2, x10, x1
    call a64_emit_stderr_abort

    # Emit per-module trap trampolines if g_mod_count > 1
    cmp qword ptr [rip + g_mod_count], 1
    jbe .Laeth_done
    xor ebx, ebx
.Laeth_mods:
    cmp rbx, qword ptr [rip + g_mod_count]
    jae .Laeth_done
    lea rax, [rip + a64_mod_trap]
    cmp dword ptr [rax + rbx * 4], 0
    je .Laeth_mnext
    mov rcx, qword ptr [rip + g_code_len]
    lea ecx, [ecx + 1]
    mov dword ptr [rax + rbx * 4], ecx
    mov rax, rbx; shl rax, MOD_SHIFT
    lea rcx, [rip + g_mod_tab]
    mov rdi, qword ptr [rcx + rax + MOD_OFF_DISP]
    push rdi
    call cstr_len
    mov rsi, rax
    pop rdi
    call a64_add_rodata
    mov edi, 4                              # x4 = mod path
    mov esi, eax
    call a64_emit_adr_rodata
    call a64_emit_b_ph
    mov edi, eax
    mov esi, dword ptr [rbp - 56]           # b __rt_trap
    call a64_patch_b26
.Laeth_mnext:
    inc rbx
    jmp .Laeth_mods

.Laeth_done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# A saved entry stack is valid until a successful ExitBootServices.
# x8 = saved sp on success. After handover only RuntimeServices remain.
a64_emit_uefi_require_boot:
    push rbx
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400D08; call a64_emit32    # ldr x8, [x8, #24] (UEFI_DATA_RSP)
    mov edi, 0xB5000088; call a64_emit32    # cbnz x8, +16
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiResetShutdown)
    mov edi, HELPER_UEFI_RESET; mov esi, HBIT2_UEFI_RESET; call a64_emit_bl_helper2
    mov edi, 0x14000000; call a64_emit32    # b . if firmware returns
    pop rbx
    ret

# Restore AAPCS64 callee-saved x19..x30 and return to UEFI.
a64_emit_uefi_epilogue:
    call a64_emit_uefi_require_boot
    mov edi, 0x9100011F; call a64_emit32    # mov sp, x8
    mov edi, 0xA94573FB; call a64_emit32    # ldp x27, x28, [sp, #80]
    mov edi, 0xA9446BF9; call a64_emit32    # ldp x25, x26, [sp, #64]
    mov edi, 0xA94363F7; call a64_emit32    # ldp x23, x24, [sp, #48]
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C67BFD; call a64_emit32    # ldp x29, x30, [sp], #96
    mov edi, 0xD65F03C0; jmp a64_emit32     # ret

# a64_emit_stdout_write(): emit write(1, x1, x2), Windows WriteFile, or UEFI ConOut write
a64_emit_stdout_write:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (stdout)
    mov edi, 64; mov esi, 4; jmp a64_emit_syscall
1:  mov edi, 0xF81F0FFE; call a64_emit32    # str x30, [sp, #-16]!
    mov edi, HELPER_UEFI_WRITE
    mov esi, HBIT_UEFI_WRITE
    call a64_emit_bl_helper                 # bl __rt_uefi_write(x1=ptr, x2=len)
    mov edi, 0xF84107FE; jmp a64_emit32     # ldr x30, [sp], #16
2:  mov edi, -11
    jmp a64_emit_win_write_fd

# a64_emit_stderr_abort(): emit write(2, x1, x2) + exit(101), Windows, or UEFI abort
a64_emit_stderr_abort:
    cmp qword ptr [rip + g_target], TARGET_UEFI_ARM64
    je 1f
    cmp qword ptr [rip + g_target], TARGET_WINDOWS_ARM64
    je 2f
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (stderr)
    mov edi, 64; mov esi, 4; call a64_emit_syscall
    mov edi, 0xD2800CA0; call a64_emit32    # mov x0, #101
    mov edi, 94; mov esi, 1; jmp a64_emit_syscall
2:  mov edi, -12
    call a64_emit_win_write_fd
    mov edi, 0xD2800CA0; call a64_emit32    # mov x0, #101
    mov edi, WIN_IAT_EXIT_PROCESS
    jmp a64_emit_win_call
1:  mov edi, HELPER_UEFI_WRITE
    mov esi, HBIT_UEFI_WRITE
    call a64_emit_bl_helper                 # bl __rt_uefi_write(x1=ptr, x2=len)
    xor edi, edi
    mov rsi, 0x8000000000000015             # EFI_ABORTED
    call a64_mov_imm64
    jmp a64_emit_uefi_epilogue

# a64_emit_uefi_write_helper(): emits __rt_uefi_write(x1=utf8_ptr, x2=byte_len)
# Converts UTF-8 (1/2/3-byte) to UTF-16LE CHAR16[128] chunks on stack, expanding bare '\n' to '\r\n',
# and calls SystemTable->ConOut->OutputString(ConOut, buf). Preserves x19..x30 and sp.
a64_emit_uefi_write_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_WRITE * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10403FF; call a64_emit32    # sub sp, sp, #256 (CHAR16[128])

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400913; call a64_emit32    # ldr x19, [x8, #16] (UEFI_DATA_CONOUT)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (cur)
    mov edi, 0x8B020035; call a64_emit32    # add x21, x1, x2 (end)
    mov edi, 0xD2800016; call a64_emit32    # mov x22, #0 (prev byte)

    # .Lchunk (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Ldone
    mov qword ptr [rbp - 16], rax
    mov edi, 0x910003E9; call a64_emit32    # mov x9, sp (dst)
    mov edi, 0x9103E3EA; call a64_emit32    # add x10, sp, #248 (limit: room for \r\n + NUL)

    # .Lfill (r13):
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lflush
    mov qword ptr [rbp - 24], rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lflush
    mov qword ptr [rbp - 32], rax
    mov edi, 0x3840168B; call a64_emit32    # ldrb w11, [x20], #1
    mov edi, 0x7100297F; call a64_emit32    # cmp w11, #10 ('\n')
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lnot_nl
    mov r14, rax
    mov edi, 0x710036DF; call a64_emit32    # cmp w22, #13 ('\r')
    mov edi, 0; call a64_emit_bcond_ph      # b.eq .Lemit_lf
    mov r15, rax
    mov edi, 0x528001AC; call a64_emit32    # mov w12, #13
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    # .Lemit_lf:
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x5280014C; call a64_emit32    # mov w12, #10
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    mov edi, 0xD2800156; call a64_emit32    # mov x22, #10
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26

    # .Lnot_nl:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0B03F6; call a64_emit32    # mov x22, x11
    mov rax, qword ptr [rip + g_code_len]
    mov qword ptr [rbp - 40], rax           # tbz w11, #7, .Lstore
    mov edi, 0x3638000B; call a64_emit32

    # 2-byte UTF-8: 110xxxxx 10xxxxxx
    mov edi, 0x121B096C; call a64_emit32    # and w12, w11, #0xE0
    mov edi, 0x7103019F; call a64_emit32    # cmp w12, #0xC0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lchk_utf3
    mov r14, rax
    mov edi, 0xEB15029F; call a64_emit32    # cmp x20, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lqmark
    mov qword ptr [rbp - 64], rax
    mov edi, 0x1200116B; call a64_emit32    # and w11, w11, #0x1F
    mov edi, 0x531A656B; call a64_emit32    # lsl w11, w11, #6
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C016B; call a64_emit32    # orr w11, w11, w12
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 48], rax

    # .Lchk_utf3: 3-byte UTF-8: 1110xxxx 10xxxxxx 10xxxxxx
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x121C0D6C; call a64_emit32    # and w12, w11, #0xF0
    mov edi, 0x7103819F; call a64_emit32    # cmp w12, #0xE0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lchk_utf4
    mov r14, rax
    mov edi, 0x9100068D; call a64_emit32    # add x13, x20, #1
    mov edi, 0xEB1501BF; call a64_emit32    # cmp x13, x21
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lqmark
    mov qword ptr [rbp - 72], rax
    mov edi, 0x12000D6B; call a64_emit32    # and w11, w11, #0x0F
    mov edi, 0x53144D6B; call a64_emit32    # lsl w11, w11, #12
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C196B; call a64_emit32    # orr w11, w11, w12, lsl #6
    mov edi, 0x3840168C; call a64_emit32    # ldrb w12, [x20], #1
    mov edi, 0x1200158C; call a64_emit32    # and w12, w12, #0x3F
    mov edi, 0x2A0C016B; call a64_emit32    # orr w11, w11, w12
    call a64_emit_b_ph                      # b .Lstore
    mov qword ptr [rbp - 56], rax

    # .Lchk_utf4: skip 3 continuation bytes of 4-byte UTF-8 and emit '?'
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x121D116C; call a64_emit32    # and w12, w11, #0xF8
    mov edi, 0x7103C19F; call a64_emit32    # cmp w12, #0xF0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lqmark
    mov qword ptr [rbp - 80], rax
    mov edi, 0x91000E8D; call a64_emit32    # add x13, x20, #3
    mov edi, 0xEB1501BF; call a64_emit32    # cmp x13, x21
    mov edi, 8; call a64_emit_bcond_ph      # b.hi .Lqmark
    mov qword ptr [rbp - 88], rax
    mov edi, 0xAA0D03F4; call a64_emit32    # mov x20, x13

    # .Lqmark:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b19
    mov edi, 0x528007EB; call a64_emit32    # mov w11, #63 ('?')

    # .Lstore:
    mov rsi, qword ptr [rip + g_code_len]
    mov rdi, qword ptr [rbp - 40]           # patch tbz imm14
    mov rax, qword ptr [rip + g_code_buf]
    mov ecx, esi; sub ecx, edi; sar ecx, 2; and ecx, 0x3FFF; shl ecx, 5
    or dword ptr [rax + rdi], ecx
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b26

    # .Lflush:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9] (NUL terminator)
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19 (This = ConOut)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp  (String = buf)
    mov edi, 0xF9400668; call a64_emit32    # ldr x8, [x19, #8] (ConOut->OutputString)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, 0x910403FF; call a64_emit32    # add sp, sp, #256
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_vendor_helper(): emits __rt_uefi_vendor() -> x0 = UTF-8 cstr in .data+64
a64_emit_uefi_vendor_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 48
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_VENDOR * 8], rax

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x91010100; call a64_emit32    # add x0, x8, #64 (UEFI_DATA_VENDOR)
    mov edi, 0x3900001F; call a64_emit32    # strb wzr, [x0]
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (UEFI_DATA_SYSTAB)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400D2A; call a64_emit32    # ldr x10, [x9, #24] (FirmwareVendor)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xAA0003EB; call a64_emit32    # mov x11, x0 (dst)
    mov edi, 0x9101F00C; call a64_emit32    # add x12, x0, #124 (limit)

    # .Lloop (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x7840254D; call a64_emit32    # ldrh w13, [x10], #2
    mov edi, 13; call a64_emit_cbz_ph       # cbz x13, .Lend
    mov qword ptr [rbp - 24], rax
    mov edi, 0xEB0C017F; call a64_emit32    # cmp x11, x12
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lend
    mov qword ptr [rbp - 32], rax
    mov edi, 0x710201BF; call a64_emit32    # cmp w13, #0x80
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lu2
    mov r14, rax
    mov edi, 0x3800156D; call a64_emit32    # strb w13, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lu2:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x712001BF; call a64_emit32    # cmp w13, #0x800
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lu3
    mov r14, rax
    mov edi, 0x53067DAE; call a64_emit32    # lsr w14, w13, #6
    mov edi, 0x321A05CE; call a64_emit32    # orr w14, w14, #0xC0
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x120015AE; call a64_emit32    # and w14, w13, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lu3:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x530C7DAE; call a64_emit32    # lsr w14, w13, #12
    mov edi, 0x321B09CE; call a64_emit32    # orr w14, w14, #0xE0
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x53067DAE; call a64_emit32    # lsr w14, w13, #6
    mov edi, 0x120015CE; call a64_emit32    # and w14, w14, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    mov edi, 0x120015AE; call a64_emit32    # and w14, w13, #0x3F
    mov edi, 0x321901CE; call a64_emit32    # orr w14, w14, #0x80
    mov edi, 0x3800156E; call a64_emit32    # strb w14, [x11], #1
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lend:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x3900017F; call a64_emit32    # strb wzr, [x11]

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_mem_helper(): emits __rt_uefi_mem_bytes() -> x0 = total RAM bytes via GetMemoryMap
a64_emit_uefi_mem_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_MEM * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64 ([0]=mapSz,[8]=key,[16]=descSz,[24]=ver,[32]=buf)

    mov edi, 0xD2800015; call a64_emit32    # mov x21, #0 (totalPages)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403133; call a64_emit32    # ldr x19, [x9, #0x60] (BootServices)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Ldone
    mov qword ptr [rbp - 16], rax

    # 1. Probe GetMemoryMap(&mapSize=0, NULL, &mapKey, &descSize, &descVer)
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401E68; call a64_emit32    # ldr x8, [x19, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8

    # 2. Add 4096 headroom and AllocatePool(EfiLoaderData=2, mapSize, &buf)
    mov edi, 0xF94003E1; call a64_emit32    # ldr x1, [sp, #0]
    mov edi, 1; call a64_emit_cbz_ph        # cbz x1, .Ldone
    mov qword ptr [rbp - 24], rax
    mov edi, 0x91400421; call a64_emit32    # add x1, x1, #4096
    mov edi, 0xF90003E1; call a64_emit32    # str x1, [sp, #0]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xF9402268; call a64_emit32    # ldr x8, [x19, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Ldone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF94013F4; call a64_emit32    # ldr x20, [sp, #32] (buf)
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Ldone
    mov qword ptr [rbp - 40], rax

    # 3. Real GetMemoryMap(&mapSize, buf, &mapKey, &descSize, &descVer)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401E68; call a64_emit32    # ldr x8, [x19, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Lfree
    mov qword ptr [rbp - 48], rax

    # 4. Sum RAM pages across types 1..7, 9..10
    mov edi, 0xF94003EA; call a64_emit32    # ldr x10, [sp, #0] (mapSize)
    mov edi, 0xF9400BEB; call a64_emit32    # ldr x11, [sp, #16] (descSize)
    mov edi, 11; call a64_emit_cbz_ph       # cbz x11, .Lfree
    mov qword ptr [rbp - 56], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0 (off)

    # .Lloop (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph      # b.hs .Lfree
    mov qword ptr [rbp - 64], rax
    mov edi, 0xB8696A8C; call a64_emit32    # ldr w12, [x20, x9] (Type)
    mov edi, 0x7100059F; call a64_emit32    # cmp w12, #1
    mov edi, 3; call a64_emit_bcond_ph      # b.lo .Lnext
    mov r13, rax
    mov edi, 0x7100299F; call a64_emit32    # cmp w12, #10
    mov edi, 8; call a64_emit_bcond_ph      # b.hi .Lnext
    mov r14, rax
    mov edi, 0x7100219F; call a64_emit32    # cmp w12, #8
    mov edi, 0; call a64_emit_bcond_ph      # b.eq .Lnext
    mov r15, rax
    mov edi, 0x8B09028D; call a64_emit32    # add x13, x20, x9
    mov edi, 0xF9400DAE; call a64_emit32    # ldr x14, [x13, #24] (NumberOfPages)
    mov edi, 0x8B0E02B5; call a64_emit32    # add x21, x21, x14

    # .Lnext:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x8B0B0129; call a64_emit32    # add x9, x9, x11
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lfree:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (buf)
    mov edi, 0xF9402668; call a64_emit32    # ldr x8, [x19, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, 0xD374CEA0; call a64_emit32    # lsl x0, x21, #12 (pages * 4096)
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_conctl_helper(): __rt_uefi_conctl(x0=op, x1=a1, x2=a2) -> x0
#   0=ClearScreen, 1=SetAttribute, 2=SetCursorPosition, 3=EnableCursor, 4=consoleCols, 5=consoleRows
a64_emit_uefi_conctl_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 80
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_CONCTL * 8], rax

    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([0]=cols,[8]=rows,[16]=op)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #16] (ConOut)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Lzero
    mov qword ptr [rbp - 8], rax
    mov edi, 0xAA0003EA; call a64_emit32    # mov x10, x0 (op)
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9  (This = ConOut)

    # op == 0: ClearScreen
    mov edi, 0xF100015F; call a64_emit32    # cmp x10, #0
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop1
    mov r14, rax
    mov edi, 0xF9401928; call a64_emit32    # ldr x8, [x9, #0x30]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 16], rax

    # op == 1: SetAttribute
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100055F; call a64_emit32    # cmp x10, #1
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop2
    mov r14, rax
    mov edi, 0x92400C21; call a64_emit32    # and x1, x1, #15
    mov edi, 0x92400842; call a64_emit32    # and x2, x2, #7
    mov edi, 0xAA021021; call a64_emit32    # orr x1, x1, x2, lsl #4
    mov edi, 0xF9401528; call a64_emit32    # ldr x8, [x9, #0x28]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 24], rax

    # op == 2: SetCursorPosition
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100095F; call a64_emit32    # cmp x10, #2
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop3
    mov r14, rax
    mov edi, 0xF9401D28; call a64_emit32    # ldr x8, [x9, #0x38]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 32], rax

    # op == 3: EnableCursor
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000D5F; call a64_emit32    # cmp x10, #3
    mov edi, 1; call a64_emit_bcond_ph      # b.ne .Lop45
    mov r14, rax
    mov edi, 0xF100003F; call a64_emit32    # cmp x1, #0
    mov edi, 0x9A9F07E1; call a64_emit32    # cset x1, ne
    mov edi, 0xF9402128; call a64_emit32    # ldr x8, [x9, #0x40]
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov qword ptr [rbp - 40], rax

    # op == 4 (consoleCols) / op == 5 (consoleRows): ConOut->QueryMode
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9000BEA; call a64_emit32    # str x10, [sp, #16] (save op)
    mov edi, 0xF940252B; call a64_emit32    # ldr x11, [x9, #0x48] (ConOut->Mode)
    mov edi, 11; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0xB9800561; call a64_emit32    # ldrsw x1, [x11, #4] (Mode->Mode)
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    mov edi, 0x910003E2; call a64_emit32    # mov x2, sp (&cols)
    mov edi, 0x910023E3; call a64_emit32    # add x3, sp, #8 (&rows)
    mov edi, 0xF9400D28; call a64_emit32    # ldr x8, [x9, #0x18] (QueryMode)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BEA; call a64_emit32    # ldr x10, [sp, #16]
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0] (cols)
    mov edi, 0xF100155F; call a64_emit32    # cmp x10, #5
    mov edi, 1; call a64_emit_bcond_ph; mov qword ptr [rbp - 64], rax
    mov edi, 0xF94007E0; call a64_emit32    # ldr x0, [sp, #8] (rows)
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 16]; call a64_patch_b26
    mov edi, dword ptr [rbp - 24]; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_key_helper(): __rt_uefi_key(x0=blocking 0/1) -> x0 = UnicodeChar or (0x10000 | ScanCode) or -1
a64_emit_uefi_key_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 64
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_KEY * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([0]=key, [8]=ev, [16]=idx)

    mov edi, 0xAA0003F5; call a64_emit32    # mov x21, x0 (blocking)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Lnone
    mov qword ptr [rbp - 8], rax
    mov edi, 0xF9401933; call a64_emit32    # ldr x19, [x9, #0x30] (ConIn)
    mov edi, 19; call a64_emit_cbz_ph       # cbz x19, .Lnone
    mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403134; call a64_emit32    # ldr x20, [x9, #0x60] (BootServices)

    # .Lretry (r12):
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp]
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0xF9400668; call a64_emit32    # ldr x8, [x19, #8] (ReadKeyStroke)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbz_ph      # cbz x0, .Lgot
    mov qword ptr [rbp - 40], rax
    mov edi, 21; call a64_emit_cbz_ph       # cbz x21, .Lnone
    mov qword ptr [rbp - 24], rax
    mov edi, 20; call a64_emit_cbz_ph       # cbz x20, .Lnone
    mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400A69; call a64_emit32    # ldr x9, [x19, #16] (WaitForKey)
    mov edi, 0xF90007E9; call a64_emit32    # str x9, [sp, #8]
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    mov edi, 0x910023E1; call a64_emit32    # add x1, sp, #8
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF9403288; call a64_emit32    # ldr x8, [x20, #0x60] (WaitForEvent)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph
    mov edi, eax; mov esi, r12d; call a64_patch_b26

    # .Lgot:
    mov edi, dword ptr [rbp - 40]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x794007E0; call a64_emit32    # ldrh w0, [sp, #2] (UnicodeChar)
    xor edi, edi; call a64_emit_cbnz_ph     # cbnz x0, .Ldone
    mov qword ptr [rbp - 48], rax
    mov edi, 0x794003E0; call a64_emit32    # ldrh w0, [sp, #0] (ScanCode)
    mov edi, 0xB2700000; call a64_emit32    # orr x0, x0, #0x10000
    call a64_emit_b_ph
    mov qword ptr [rbp - 56], rax

    # .Lnone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_stall_helper(): __rt_uefi_stall(x0=ms) -> BootServices->Stall(ms * 1000)
a64_emit_uefi_stall_helper:
    push rbx
    push r12
    push r13
    push r14

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_STALL * 8], rax

    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 13; call a64_emit_bcond_ph     # b.le .Lret
    mov r12, rax
    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov edi, 0xD2807D09; call a64_emit32    # mov x9, #1000
    mov edi, 0x9B097C00; call a64_emit32    # mul x0, x0, x9
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov r13, rax
    mov edi, 0xF940312A; call a64_emit32    # ldr x10, [x9, #0x60] (BootServices)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov r14, rax
    mov edi, 0xF9407D48; call a64_emit32    # ldr x8, [x10, #0xF8] (Stall)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_uefi_reset_helper(): __rt_uefi_reset(x0=resetType) -> RuntimeServices->ResetSystem
a64_emit_uefi_reset_helper:
    push rbx
    push r12
    push r13

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_RESET * 8], rax

    mov edi, 0xA9BF7BFD; call a64_emit32    # stp x29, x30, [sp, #-16]!
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph        # cbz x9, .Ldone
    mov r12, rax
    mov edi, 0xF9402D2A; call a64_emit32    # ldr x10, [x9, #0x58] (RuntimeServices)
    mov edi, 10; call a64_emit_cbz_ph       # cbz x10, .Ldone
    mov r13, rax
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xF9403548; call a64_emit32    # ldr x8, [x10, #0x68] (ResetSystem)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, 0xA8C17BFD; call a64_emit32    # ldp x29, x30, [sp], #16
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r13
    pop r12
    pop rbx
    ret

# a64_emit_uefi_guid_sp(rdi=q0, rsi=q1): stores 16-byte GUID at [sp+0..15] using x9, x10
a64_emit_uefi_guid_sp:
    push rsi
    mov rsi, rdi
    mov edi, 9; call a64_mov_imm64
    pop rsi
    mov edi, 10; call a64_mov_imm64
    mov edi, 0xF90003E9; call a64_emit32    # str x9, [sp, #0]
    mov edi, 0xF90007EA; jmp a64_emit32     # str x10, [sp, #8]

# a64_emit_uefi_fs_helper(): __rt_uefi_fs(x0=path, x1=out_opt, x2=op)
#   op 0: fileExists, op 1: fileSize, op 2: readFile -> str?, op 3: cmdline -> str
a64_emit_uefi_fs_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 192
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_FS * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD11203FF; call a64_emit32    # sub sp, sp, #1152

    mov edi, 0xAA0203F3; call a64_emit32    # mov x19, x2 (op)
    mov edi, 0xAA0003F4; call a64_emit32    # mov x20, x0 (path)
    mov edi, 0xAA0103F5; call a64_emit32    # mov x21, x1 (out_opt)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF9404EE8; call a64_emit32    # ldr x8, [x23, #0x98] (HandleProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (li)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # op == 3: cmdline() from LoadedImage->LoadOptions
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax # b.ne .Lopen_vol
    mov edi, 0xB9403139; call a64_emit32    # ldr w25, [x9, #48] (LoadOptionsSize)
    mov edi, 0xF9401D3A; call a64_emit32    # ldr x26, [x9, #56] (LoadOptions)
    mov edi, 0xD341FF39; call a64_emit32    # lsr x25, x25, #1 (nchars)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x91000721; call a64_emit32    # add x1, x25, #1
    mov edi, 0x910063E2; call a64_emit32    # add x2, sp, #24
    mov edi, 0xF94022E8; call a64_emit32    # ldr x8, [x23, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 64], rax
    mov edi, 0xF9400FE0; call a64_emit32    # ldr x0, [sp, #24]
    xor edi, edi; call a64_emit_cbz_ph; mov qword ptr [rbp - 72], rax
    mov edi, 0xAA0003E9; call a64_emit32    # mov x9, x0
    mov edi, 0xD280000A; call a64_emit32    # mov x10, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0xEB19015F; call a64_emit32    # cmp x10, x25
    mov edi, 2; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x786A7B4B; call a64_emit32    # ldrh w11, [x26, x10, lsl #1]
    mov edi, 11; call a64_emit_cbz_ph; mov r15, rax
    mov edi, 0x3800152B; call a64_emit32    # strb w11, [x9], #1
    mov edi, 0x9100054A; call a64_emit32    # add x10, x10, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x3900013F; call a64_emit32    # strb wzr, [x9]
    call a64_emit_b_ph; mov qword ptr [rbp - 160], rax # b .Lret

    # .Lopen_vol:
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax
    mov rdi, 0x11D26459964E5B22             # SFS_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x910063E2; call a64_emit32    # add x2, sp, #24
    mov edi, 0xF9404EE8; call a64_emit32    # ldr x8, [x23, #0x98] (HandleProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 88], rax
    mov edi, 0xF9400FE9; call a64_emit32    # ldr x9, [sp, #24] (sfs)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0x910083E1; call a64_emit32    # add x1, sp, #32
    mov edi, 0xF9400528; call a64_emit32    # ldr x8, [x9, #8] (OpenVolume)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 104], rax
    mov edi, 0xF94013F8; call a64_emit32    # ldr x24, [sp, #32] (root)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 112], rax

    # Convert path (x20) -> UTF-16LE at [sp + 64], '/' -> '\'
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64
    mov edi, 0x9107F92A; call a64_emit32    # add x10, x9, #510
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840168B; call a64_emit32    # ldrb w11, [x20], #1
    mov edi, 11; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100BD7F; call a64_emit32    # cmp w11, #47 ('/')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x52800B8B; call a64_emit32    # mov w11, #92 ('\')
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]

    # root->Open(root, &file, path16, READ=1, 0)
    mov edi, 0xF90017FF; call a64_emit32    # str xzr, [sp, #40]
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0x9100A3E1; call a64_emit32    # add x1, sp, #40
    mov edi, 0x910103E2; call a64_emit32    # add x2, sp, #64
    mov edi, 0xD2800023; call a64_emit32    # mov x3, #1
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0xF9400708; call a64_emit32    # ldr x8, [x24, #8] (Open)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 120], rax
    mov edi, 0xF94017F9; call a64_emit32    # ldr x25, [sp, #40] (file)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax

    # op == 0: fileExists -> close file & root, return 1
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov qword ptr [rbp - 168], rax

    # GetInfo(file, EFI_FILE_INFO_ID, &infoSz=512, sp+576)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov rdi, 0x11D26D3F09576E92             # EFI_FILE_INFO_ID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xD2804009; call a64_emit32    # mov x9, #512
    mov edi, 0xF9001BE9; call a64_emit32    # str x9, [sp, #48]
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x9100C3E2; call a64_emit32    # add x2, sp, #48
    mov edi, 0x910903E3; call a64_emit32    # add x3, sp, #576
    mov edi, 0xF9402328; call a64_emit32    # ldr x8, [x25, #0x40] (GetInfo)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 136], rax
    mov edi, 0xF94127FA; call a64_emit32    # ldr x26, [sp, #584] (FileSize)

    # op == 1: fileSize -> close file & root, return x26
    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov qword ptr [rbp - 176], rax

    # op == 2: AllocatePool(2, x26 + 1, sp+56) & file->Read
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9001FFF; call a64_emit32    # str xzr, [sp, #56]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x91000741; call a64_emit32    # add x1, x26, #1
    mov edi, 0x9100E3E2; call a64_emit32    # add x2, sp, #56
    mov edi, 0xF94022E8; call a64_emit32    # ldr x8, [x23, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 144], rax
    mov edi, 0xF9401FF6; call a64_emit32    # ldr x22, [sp, #56] (str_buf)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 152], rax
    mov edi, 0xF9001BFA; call a64_emit32    # str x26, [sp, #48]
    mov edi, 26; call a64_emit_cbz_ph; mov r14, rax # if fsize == 0 skip Read
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25 (file)
    mov edi, 0x9100C3E1; call a64_emit32    # add x1, sp, #48
    mov edi, 0xAA1603E2; call a64_emit32    # mov x2, x22
    mov edi, 0xF9401328; call a64_emit32    # ldr x8, [x25, #0x20] (Read)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbz_ph; mov r15, rax # cbz x0, .Lread_ok
    mov edi, 0xAA1603E0; call a64_emit32; mov edi, 0xF94026E8; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32 # FreePool
    call a64_emit_b_ph; mov r12, rax        # b .Lclose_both_fail

    # .Lread_ok:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xF9401BE9; call a64_emit32    # ldr x9, [sp, #48]
    mov edi, 0x38296ADF; call a64_emit32    # strb wzr, [x22, x9]
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF90002A9; call a64_emit32    # str x9, [x21, #0]
    mov edi, 0xF90006B6; call a64_emit32    # str x22, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21
    call a64_emit_b_ph; mov qword ptr [rbp - 184], rax

    # .Lclose_both_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b19
    mov edi, dword ptr [rbp - 152]; call a64_patch_b19
    mov edi, r12d; call a64_patch_b26
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32

    # .Lclose_root_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32

    # .Lfail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];   call a64_patch_b19
    mov edi, dword ptr [rbp - 16];  call a64_patch_b19
    mov edi, dword ptr [rbp - 24];  call a64_patch_b19
    mov edi, dword ptr [rbp - 32];  call a64_patch_b19
    mov edi, dword ptr [rbp - 40];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48];  call a64_patch_b19
    mov edi, dword ptr [rbp - 56];  call a64_patch_b19
    mov edi, dword ptr [rbp - 64];  call a64_patch_b19
    mov edi, dword ptr [rbp - 72];  call a64_patch_b19
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1
    call a64_emit_b_ph; mov r14, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0x9103FD00; call a64_emit32    # add x0, x8, #255 (always NUL)
    call a64_emit_b_ph; mov r15, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF90002BF; call a64_emit32    # str xzr, [x21, #0]
    mov edi, 0xF90006BF; call a64_emit32    # str xzr, [x21, #8]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21

    # .Lret:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 160]; call a64_patch_b26
    mov edi, dword ptr [rbp - 168]; call a64_patch_b26
    mov edi, dword ptr [rbp - 176]; call a64_patch_b26
    mov edi, dword ptr [rbp - 184]; call a64_patch_b26
    mov edi, r13d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x911203FF; call a64_emit32    # add sp, sp, #1152
    mov edi, 0xA9446BF9; call a64_emit32    # ldp x25, x26, [sp, #64]
    mov edi, 0xA94363F7; call a64_emit32    # ldp x23, x24, [sp, #48]
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C57BFD; call a64_emit32    # ldp x29, x30, [sp], #80
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_boot_helper(): __rt_uefi_boot(x0=path, x1=cmdline) -> x0 = EFI_STATUS
a64_emit_uefi_boot_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 128
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_BOOT * 8], rax

    mov edi, 0xA9BB7BFD; call a64_emit32    # stp x29, x30, [sp, #-80]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xD10A03FF; call a64_emit32    # sub sp, sp, #640

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (path)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (cmdline)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # 1. HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, sp+16) -> DeviceHandle
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xAA1603E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0x910043E2; call a64_emit32
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 64], rax # -> .Ldone
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (li)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400D38; call a64_emit32    # ldr x24, [x9, #24] (DeviceHandle)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # 2. HandleProtocol(DeviceHandle, DEVPATH_GUID, sp+24) -> baseDp
    mov rdi, 0x11D26D3F09576E91             # DEVPATH_GUID
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0x910063E2; call a64_emit32
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 72], rax
    mov edi, 0xF9400FF8; call a64_emit32    # ldr x24, [sp, #24] (baseDp)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # 3. Walk baseDp (x24) -> x26 = baseLen
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696B0A; call a64_emit32    # ldrb w10, [x24, x9]
    mov edi, 0x7101FD5F; call a64_emit32    # cmp w10, #0x7F
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x9100052B; call a64_emit32    # add x11, x9, #1
    mov edi, 0x386B6B0A; call a64_emit32    # ldrb w10, [x24, x11]
    mov edi, 0x7103FD5F; call a64_emit32    # cmp w10, #0xFF
    mov edi, 0; call a64_emit_bcond_ph; mov r14, rax # b.eq .Ldp_found
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100092B; call a64_emit32    # add x11, x9, #2
    mov edi, 0x786B6B0A; call a64_emit32    # ldrh w10, [x24, x11]
    mov edi, 0x7100115F; call a64_emit32    # cmp w10, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r15, rax # b.lo .Ldp_found
    mov edi, 0x8B0A0129; call a64_emit32    # add x9, x9, x10
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0xAA0903FA; call a64_emit32    # mov x26, x9 (baseLen)

    # 4. Convert path (x19) -> UTF-16LE at [sp + 64], '/' -> '\', x21 = pathBytes (incl. NUL)
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64
    mov edi, 0xAA0903EC; call a64_emit32    # mov x12, x9 (start)
    mov edi, 0x9107F92A; call a64_emit32    # add x10, x9, #510
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840166B; call a64_emit32    # ldrb w11, [x19], #1
    mov edi, 11; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7100BD7F; call a64_emit32    # cmp w11, #47 ('/')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x52800B8B; call a64_emit32    # mov w11, #92 ('\')
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7800252B; call a64_emit32    # strh w11, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]
    mov edi, 0xCB0C0135; call a64_emit32    # sub x21, x9, x12
    mov edi, 0x91000AB5; call a64_emit32    # add x21, x21, #2 (pathBytes)

    # 5. AllocatePool(2, x26 + x21 + 8, sp+32) -> x25 = dpBuf
    mov edi, 0xF90013FF; call a64_emit32    # str xzr, [sp, #32]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0x8B150341; call a64_emit32    # add x1, x26, x21
    mov edi, 0x91002021; call a64_emit32    # add x1, x1, #8
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32
    mov edi, 0xF94022E8; call a64_emit32    # AllocatePool
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 80], rax
    mov edi, 0xF94013F9; call a64_emit32    # ldr x25, [sp, #32] (dpBuf)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 56], rax

    # Copy baseDp + MEDIA_FILEPATH_DP + End node
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xAA1803E1; call a64_emit32    # mov x1, x24
    mov edi, 0xAA1A03E2; call a64_emit32    # mov x2, x26
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x8B1A0329; call a64_emit32    # add x9, x25, x26
    mov edi, 0x5280008A; call a64_emit32    # mov w10, #4
    mov edi, 0x3900012A; call a64_emit32    # strb w10, [x9, #0]
    mov edi, 0x3900052A; call a64_emit32    # strb w10, [x9, #1]
    mov edi, 0x110012AA; call a64_emit32    # add w10, w21, #4
    mov edi, 0x7900052A; call a64_emit32    # strh w10, [x9, #2]
    mov edi, 0x91001120; call a64_emit32    # add x0, x9, #4
    mov edi, 0x910103E1; call a64_emit32    # add x1, sp, #64
    mov edi, 0xAA1503E2; call a64_emit32    # mov x2, x21
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0x91001129; call a64_emit32    # add x9, x9, #4
    mov edi, 0x8B150129; call a64_emit32    # add x9, x9, x21
    mov edi, 0x52800FEA; call a64_emit32    # mov w10, #0x7F
    mov edi, 0x3900012A; call a64_emit32    # strb w10, [x9, #0]
    mov edi, 0x52801FEA; call a64_emit32    # mov w10, #0xFF
    mov edi, 0x3900052A; call a64_emit32    # strb w10, [x9, #1]
    mov edi, 0x5280008A; call a64_emit32    # mov w10, #4
    mov edi, 0x7900052A; call a64_emit32    # strh w10, [x9, #2]

    # 6. LoadImage(0, ImageHandle, dpBuf, NULL, 0, sp+40) & FreePool(dpBuf)
    mov edi, 0xF90017FF; call a64_emit32    # str xzr, [sp, #40]
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xAA1603E1; call a64_emit32    # mov x1, x22
    mov edi, 0xAA1903E2; call a64_emit32    # mov x2, x25
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xD2800004; call a64_emit32    # mov x4, #0
    mov edi, 0x9100A3E5; call a64_emit32    # add x5, sp, #40
    mov edi, 0xF94066E8; call a64_emit32    # ldr x8, [x23, #0xC8] (LoadImage)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (status)
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xF94026E8; call a64_emit32    # FreePool
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 26; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax

    # 7. Optional LoadOptions from cmdline (x20)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF94017F9; call a64_emit32    # ldr x25, [sp, #40] (childHandle)
    mov edi, 0xD2800018; call a64_emit32    # mov x24, #0 (optBuf = NULL)
    mov edi, 20; call a64_emit_cbz_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0x39400289; call a64_emit32    # ldrb w9, [x20]
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 104], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696A8A; call a64_emit32    # ldrb w10, [x20, x9]
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x9100053A; call a64_emit32    # add x26, x9, #1
    mov edi, 0xD37FFB5A; call a64_emit32    # lsl x26, x26, #1 (cmdBytes)
    mov edi, 0xF9001BFF; call a64_emit32    # str xzr, [sp, #48]
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2
    mov edi, 0xAA1A03E1; call a64_emit32    # mov x1, x26
    mov edi, 0x9100C3E2; call a64_emit32    # add x2, sp, #48
    mov edi, 0xF94022E8; call a64_emit32    # AllocatePool
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 112], rax
    mov edi, 0xF9401BF8; call a64_emit32    # ldr x24, [sp, #48] (optBuf)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 120], rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x38696A8A; call a64_emit32    # ldrb w10, [x20, x9]
    mov edi, 0x78297B0A; call a64_emit32    # strh w10, [x24, x9, lsl #1]
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    mov edi, 10; call a64_emit_cbnz_ph; mov edi, eax; mov esi, r12d; call a64_patch_b19
    mov rdi, 0x11D295625B1B31A1             # LOADED_IMAGE_GUID
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9001FFF; call a64_emit32    # str xzr, [sp, #56]
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25 (childHandle)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp
    mov edi, 0x9100E3E2; call a64_emit32    # add x2, sp, #56
    mov edi, 0xF9404EE8; call a64_emit32    # HandleProtocol
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xF9401FE9; call a64_emit32    # ldr x9, [sp, #56]
    mov edi, 9; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0xB900313A; call a64_emit32    # str w26, [x9, #48] (LoadOptionsSize)
    mov edi, 0xF9001D38; call a64_emit32    # str x24, [x9, #56] (LoadOptions)

    # 8. StartImage(childHandle, NULL, NULL)
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 96];  call a64_patch_b19
    mov edi, dword ptr [rbp - 104]; call a64_patch_b19
    mov edi, dword ptr [rbp - 112]; call a64_patch_b19
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32    # mov x0, x25
    mov edi, 0xD2800001; call a64_emit32    # mov x1, #0
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xF9406AE8; call a64_emit32    # ldr x8, [x23, #0xD0] (StartImage)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (status)
    mov edi, 24; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1803E0; call a64_emit32    # mov x0, x24
    mov edi, 0xF94026E8; call a64_emit32    # FreePool
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26
    call a64_emit_b_ph; mov r15, rax

    # .Lerr:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26
    mov edi, r15d; call a64_patch_b26
    mov edi, 0x910A03FF; call a64_emit32    # add sp, sp, #640
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C57BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_gop_helper(): __rt_uefi_gop(x0=op, x1=mode_arg) -> x0
#   0=w, 1=h, 2=stride, 3=fmt, 4=fb, 5=size, 6=modeCount, 7=mode, 8=modeWidth, 9=modeHeight, 10=setMode
a64_emit_uefi_gop_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 208
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_GOP * 8], rax

    mov edi, 0xA9BD7BFD; call a64_emit32    # stp x29, x30, [sp, #-48]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32 ([0..15]=GUID,[16]=gop/infoSz,[24]=qInfo)
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (op)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (mode_arg)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9403116; call a64_emit32    # ldr x22, [x8, #0x60] (BootServices)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16] (gop = NULL)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A2C9; call a64_emit32    # ldr x9, [x22, #0x140] (LocateProtocol)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0xF9400BF5; call a64_emit32    # ldr x21, [sp, #16] (gop)
    mov edi, 21; call a64_emit_cbz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400EA9; call a64_emit32    # ldr x9, [x21, #0x18] (mode)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax

    # op 6: gopModeCount() -> mode->MaxMode
    mov edi, 0xF1001A7F; call a64_emit32    # cmp x19, #6
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400120; call a64_emit32    # ldr w0, [x9, #0]
    call a64_emit_b_ph; mov qword ptr [rbp - 104], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op 7: gopMode() -> mode->Mode
    mov edi, 0xF1001E7F; call a64_emit32    # cmp x19, #7
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400520; call a64_emit32    # ldr w0, [x9, #4]
    call a64_emit_b_ph; mov qword ptr [rbp - 112], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op 8 (gopModeWidth) / op 9 (gopModeHeight): gop->QueryMode
    mov edi, 0xF100227F; call a64_emit32    # cmp x19, #8
    xor edi, edi; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xF100267F; call a64_emit32    # cmp x19, #9
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 120], rax # b.lt fail
    mov edi, 0xB940012B; call a64_emit32    # ldr w11, [x9, #0] (MaxMode)
    mov edi, 0xEB0B029F; call a64_emit32    # cmp x20, x11
    mov edi, 2; call a64_emit_bcond_ph; mov qword ptr [rbp - 128], rax  # b.hs fail
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24]
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (gop)
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20 (mode)
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16 (&infoSize)
    mov edi, 0x910063E3; call a64_emit32    # add x3, sp, #24 (&qInfo)
    mov edi, 0xF94002A8; call a64_emit32    # ldr x8, [x21, #0] (QueryMode)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 136], rax
    mov edi, 0xF9400FE9; call a64_emit32    # ldr x9, [sp, #24] (qInfo)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 144], rax
    mov edi, 0xB9400534; call a64_emit32    # ldr w20, [x9, #4] (width)
    mov edi, 0xF100267F; call a64_emit32    # cmp x19, #9
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xB9400934; call a64_emit32    # ldr w20, [x9, #8] (height)
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9
    mov edi, 0xF94026C8; call a64_emit32    # ldr x8, [x22, #0x48] (FreePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20
    call a64_emit_b_ph; mov qword ptr [rbp - 152], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op 10: gopSetMode(mode) -> bool
    mov edi, 0xF1002A7F; call a64_emit32    # cmp x19, #10
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 160], rax # b.lt fail
    mov edi, 0xB940012B; call a64_emit32    # ldr w11, [x9, #0] (MaxMode)
    mov edi, 0xEB0B029F; call a64_emit32    # cmp x20, x11
    mov edi, 2; call a64_emit_bcond_ph; mov qword ptr [rbp - 168], rax  # b.hs fail
    mov edi, 0xAA1503E0; call a64_emit32    # mov x0, x21 (gop)
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20 (mode)
    mov edi, 0xF94006A8; call a64_emit32    # ldr x8, [x21, #8] (SetMode)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 176], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF940052A; call a64_emit32    # ldr x10, [x9, #0x08] (info)
    mov edi, 10; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # op 0..5 dispatch
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400540; call a64_emit32    # ldr w0, [x10, #4] (width)
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400940; call a64_emit32    # ldr w0, [x10, #8] (height)
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000A7F; call a64_emit32    # cmp x19, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9402140; call a64_emit32    # ldr w0, [x10, #0x20] (stride)
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xB9400D40; call a64_emit32    # ldr w0, [x10, #0x0C] (pixelFormat)
    call a64_emit_b_ph; mov qword ptr [rbp - 80], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100127F; call a64_emit32    # cmp x19, #4
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF9400D20; call a64_emit32    # ldr x0, [x9, #0x18] (FrameBufferBase)
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF9401120; call a64_emit32    # ldr x0, [x9, #0x20] (FrameBufferSize)
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax

    # .Lfail: return -1 if op==3 or op==7 else 0
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];   call a64_patch_b19
    mov edi, dword ptr [rbp - 16];  call a64_patch_b19
    mov edi, dword ptr [rbp - 24];  call a64_patch_b19
    mov edi, dword ptr [rbp - 32];  call a64_patch_b19
    mov edi, dword ptr [rbp - 40];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48];  call a64_patch_b19
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b19
    mov edi, dword ptr [rbp - 160]; call a64_patch_b19
    mov edi, dword ptr [rbp - 168]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0
    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    xor edi, edi; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0xF1001E7F; call a64_emit32    # cmp x19, #7
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, dword ptr [rbp - 56];  call a64_patch_b26
    mov edi, dword ptr [rbp - 64];  call a64_patch_b26
    mov edi, dword ptr [rbp - 72];  call a64_patch_b26
    mov edi, dword ptr [rbp - 80];  call a64_patch_b26
    mov edi, dword ptr [rbp - 88];  call a64_patch_b26
    mov edi, dword ptr [rbp - 96];  call a64_patch_b26
    mov edi, dword ptr [rbp - 104]; call a64_patch_b26
    mov edi, dword ptr [rbp - 112]; call a64_patch_b26
    mov edi, dword ptr [rbp - 152]; call a64_patch_b26
    mov edi, dword ptr [rbp - 176]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA9425BF5; call a64_emit32    # ldp x21, x22, [sp, #32]
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C37BFD; call a64_emit32    # ldp x29, x30, [sp], #48
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_blt_helper(): __rt_uefi_blt(x0=x, x1=y, x2=w, x3=h, x4=rgb)
a64_emit_uefi_blt_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_BLT * 8], rax

    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (x)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (y)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (w)
    mov edi, 0xAA0303F6; call a64_emit32    # mov x22, x3 (h)
    mov edi, 0xAA0403F7; call a64_emit32    # mov x23, x4 (rgb)

    # Bounds guards: x < 0, y < 0, w <= 0, h <= 0 -> return
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 8], rax   # b.lt done
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 16], rax  # b.lt done
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax  # b.le done
    mov edi, 0xF10002DF; call a64_emit32    # cmp x22, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 32], rax  # b.le done

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF9403108; call a64_emit32    # ldr x8, [x8, #0x60] (BootServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    mov rdi, 0x4A3823DC9042A9DE
    mov rsi, 0x6A5180D0DE7AFB96
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A109; call a64_emit32    # ldr x9, [x8, #0x140] (LocateProtocol)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE8; call a64_emit32    # ldr x8, [sp, #16] (gop)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax

    # Call gop->Blt(gop, &pixel, EfiBltVideoFill=0, 0, 0, x, y, w, h, 0)
    mov edi, 0x12005EE9; call a64_emit32    # and w9, w23, #0x00FFFFFF
    mov edi, 0xB9001BE9; call a64_emit32    # str w9, [sp, #24]
    mov edi, 0xF90003F6; call a64_emit32    # str x22, [sp, #0] (Height)
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8] (Delta=0)
    mov edi, 0xAA0803E0; call a64_emit32    # mov x0, x8 (gop)
    mov edi, 0x910063E1; call a64_emit32    # add x1, sp, #24 (&pixel)
    mov edi, 0xAA1F03E2; call a64_emit32    # mov x2, xzr (EfiBltVideoFill)
    mov edi, 0xAA1F03E3; call a64_emit32    # mov x3, xzr (SourceX)
    mov edi, 0xAA1F03E4; call a64_emit32    # mov x4, xzr (SourceY)
    mov edi, 0xAA1303E5; call a64_emit32    # mov x5, x19 (DestX)
    mov edi, 0xAA1403E6; call a64_emit32    # mov x6, x20 (DestY)
    mov edi, 0xAA1503E7; call a64_emit32    # mov x7, x21 (Width)
    mov edi, 0xF9400909; call a64_emit32    # ldr x9, [x8, #0x10] (gop->Blt)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9

    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C47BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_sys_helper(): __rt_uefi_sys(x0=arg0, x1=arg1, x2=op)
#   0=allocatePages, 1=freePages, 2=exitBootServices, 3=locateProtocol, 4=configTable, 5=setWatchdog
a64_emit_uefi_sys_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 192
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_SYS * 8], rax

    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD10103FF; call a64_emit32    # sub sp, sp, #64

    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (arg0)
    mov edi, 0xAA0103F4; call a64_emit32    # mov x20, x1 (arg1)
    mov edi, 0xAA0203F5; call a64_emit32    # mov x21, x2 (op)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400116; call a64_emit32    # ldr x22, [x8, #0] (ImageHandle)
    mov edi, 0xF9400517; call a64_emit32    # ldr x23, [x8, #8] (SystemTable)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax

    # op == 4: configTable(guidLo=x19, guidHi=x20) -> VendorTable | 0 (works without BootServices too)
    mov edi, 0xF10012BF; call a64_emit32    # cmp x21, #4
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF94036E9; call a64_emit32    # ldr x9, [x23, #0x68] (NumberOfTableEntries)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 120], rax
    mov edi, 0xF9403AEA; call a64_emit32    # ldr x10, [x23, #0x70] (ConfigurationTable)
    mov edi, 10; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax
    mov r13, qword ptr [rip + g_code_len]   # .Lcfg_loop:
    mov edi, 0xF940014B; call a64_emit32    # ldr x11, [x10, #0]
    mov edi, 0xEB13017F; call a64_emit32    # cmp x11, x19
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0xF940054C; call a64_emit32    # ldr x12, [x10, #8]
    mov edi, 0xEB14019F; call a64_emit32    # cmp x12, x20
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0xF9400940; call a64_emit32    # ldr x0, [x10, #16] (VendorTable)
    call a64_emit_b_ph; mov qword ptr [rbp - 136], rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r14d; call a64_patch_b19
    mov edi, r15d; call a64_patch_b19
    mov edi, 0x9100614A; call a64_emit32    # add x10, x10, #24
    mov edi, 0xF1000529; call a64_emit32    # subs x9, x9, #1
    mov edi, 1; call a64_emit_bcond_ph
    mov edi, eax; mov esi, r13d; call a64_patch_b19
    call a64_emit_b_ph; mov qword ptr [rbp - 144], rax # b zero
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF94032F8; call a64_emit32    # ldr x24, [x23, #0x60] (BootServices)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    # op == 5: setWatchdog(seconds=x19) -> bool
    mov edi, 0xF10016BF; call a64_emit32    # cmp x21, #5
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 11; call a64_emit_bcond_ph; mov qword ptr [rbp - 152], rax # b.lt zero
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xD2A00021; call a64_emit32    # mov x1, #0x10000
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0xD2800003; call a64_emit32    # mov x3, #0
    mov edi, 0xF9408308; call a64_emit32    # ldr x8, [x24, #0x100] (SetWatchdogTimer)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xF100001F; call a64_emit32    # cmp x0, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 160], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 0: allocatePages(pages=x19) -> physAddr | 0
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 24], rax  # b.le zero
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0] (physAddr)
    mov edi, 0xAA1F03E0; call a64_emit32    # mov x0, xzr (AllocateAnyPages=0)
    mov edi, 0xD2800041; call a64_emit32    # mov x1, #2 (EfiLoaderData)
    mov edi, 0xAA1303E2; call a64_emit32    # mov x2, x19 (pages)
    mov edi, 0x910003E3; call a64_emit32    # mov x3, sp (&physAddr)
    mov edi, 0xF9401708; call a64_emit32    # ldr x8, [x24, #0x28] (AllocatePages)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF94003E0; call a64_emit32    # ldr x0, [sp, #0]
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: freePages(addr=x19, pages=x20) -> 0
    mov edi, 0xF10006BF; call a64_emit32    # cmp x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 19; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF100029F; call a64_emit32    # cmp x20, #0
    mov edi, 13; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax
    mov edi, 0xAA1303E0; call a64_emit32    # mov x0, x19
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0xF9401B08; call a64_emit32    # ldr x8, [x24, #0x30] (FreePages)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax  # jump to zero
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: exitBootServices() -> EFI_STATUS
    mov edi, 0xF1000ABF; call a64_emit32    # cmp x21, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0] (mapSize=0)
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8 (&mapKey)
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16 (&descSize)
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24 (&descVer)
    mov edi, 0xF9401F08; call a64_emit32    # ldr x8, [x24, #0x38] (GetMemoryMap)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov edi, 0xF94003F3; call a64_emit32    # ldr x19, [sp, #0]
    mov edi, 0x91400673; call a64_emit32    # add x19, x19, #4096
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiLoaderData)
    mov edi, 0xAA1303E1; call a64_emit32    # mov x1, x19
    mov edi, 0x910083E2; call a64_emit32    # add x2, sp, #32 (&mapBuf)
    mov edi, 0xF9402308; call a64_emit32    # ldr x8, [x24, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 80], rax  # err -> done
    mov edi, 0xF94013F4; call a64_emit32    # ldr x20, [sp, #32] (mapBuf)
    mov edi, 0xD2800055; call a64_emit32    # mov x21, #2 (attempts)
    mov r13, qword ptr [rip + g_code_len]   # .Lebs_loop:
    mov edi, 0xF90003F3; call a64_emit32    # str x19, [sp, #0]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1403E1; call a64_emit32    # mov x1, x20
    mov edi, 0x910023E2; call a64_emit32    # add x2, sp, #8
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, 0xF9401F08; call a64_emit32    # ldr x8, [x24, #0x38] (GetMemoryMap)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 88], rax  # err -> done
    mov edi, 0xAA1603E0; call a64_emit32    # mov x0, x22 (ImageHandle)
    mov edi, 0xF94007E1; call a64_emit32    # ldr x1, [sp, #8] (mapKey)
    mov edi, 0xF9407708; call a64_emit32    # ldr x8, [x24, #0xE8] (ExitBootServices)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    # Only a successful ExitBootServices retires ConOut and the entry stack.
    mov edi, 0xB50000A0; call a64_emit32    # cbnz x0, +20 (retry)
    mov r14, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, r14d; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF900091F; call a64_emit32    # str xzr, [x8, #16]
    mov edi, 0xF9000D1F; call a64_emit32    # str xzr, [x8, #24]
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax  # ok -> done
    mov edi, 0xF10006B5; call a64_emit32    # subs x21, x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r14, rax
    mov edi, r14d; mov rsi, r13; call a64_patch_b19
    call a64_emit_b_ph; mov qword ptr [rbp - 104], rax                  # done with x0
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 3: locateProtocol(guidLo=x19, guidHi=x20) -> ptr | 0
    mov edi, 0xF90003F3; call a64_emit32    # str x19, [sp, #0]
    mov edi, 0xF90007F4; call a64_emit32    # str x20, [sp, #8]
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16
    mov edi, 0xF940A308; call a64_emit32    # ldr x8, [x24, #0x140] (LocateProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16]
    call a64_emit_b_ph; mov qword ptr [rbp - 112], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];   call a64_patch_b19
    mov edi, dword ptr [rbp - 16];  call a64_patch_b19
    mov edi, dword ptr [rbp - 24];  call a64_patch_b19
    mov edi, dword ptr [rbp - 32];  call a64_patch_b19
    mov edi, dword ptr [rbp - 40];  call a64_patch_b19
    mov edi, dword ptr [rbp - 48];  call a64_patch_b19
    mov edi, dword ptr [rbp - 56];  call a64_patch_b19
    mov edi, dword ptr [rbp - 72];  call a64_patch_b26
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b26
    mov edi, dword ptr [rbp - 152]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 64];  call a64_patch_b26
    mov edi, dword ptr [rbp - 80];  call a64_patch_b19
    mov edi, dword ptr [rbp - 88];  call a64_patch_b19
    mov edi, dword ptr [rbp - 96];  call a64_patch_b26
    mov edi, dword ptr [rbp - 104]; call a64_patch_b26
    mov edi, dword ptr [rbp - 112]; call a64_patch_b26
    mov edi, dword ptr [rbp - 136]; call a64_patch_b26
    mov edi, dword ptr [rbp - 160]; call a64_patch_b26
    mov edi, 0x910103FF; call a64_emit32    # add sp, sp, #64
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C47BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_time_helper(): __rt_uefi_time(x0=field: 0=Y,1=Mo,2=D,3=H,4=Mi,5=S) -> x0
a64_emit_uefi_time_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 96
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_TIME * 8], rax

    mov edi, 0xA9BE7BFD; call a64_emit32    # stp x29, x30, [sp, #-32]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xD10083FF; call a64_emit32    # sub sp, sp, #32
    mov edi, 0xAA0003F3; call a64_emit32    # mov x19, x0 (field)

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400508; call a64_emit32    # ldr x8, [x8, #8] (SystemTable)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9402D08; call a64_emit32    # ldr x8, [x8, #0x58] (RuntimeServices)
    mov edi, 8; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    mov edi, 0xF90003FF; call a64_emit32    # str xzr, [sp, #0]
    mov edi, 0xF90007FF; call a64_emit32    # str xzr, [sp, #8]
    mov edi, 0x910003E0; call a64_emit32    # mov x0, sp (&time)
    mov edi, 0xAA1F03E1; call a64_emit32    # mov x1, xzr (Capabilities=NULL)
    mov edi, 0xF9400D09; call a64_emit32    # ldr x9, [x8, #0x18] (GetTime)
    mov edi, 0xD63F0120; call a64_emit32    # blr x9
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 24], rax

    mov edi, 0xF100027F; call a64_emit32    # cmp x19, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x794003E0; call a64_emit32    # ldrh w0, [sp, #0] (Year)
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100067F; call a64_emit32    # cmp x19, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x39400BE0; call a64_emit32    # ldrb w0, [sp, #2] (Month)
    call a64_emit_b_ph; mov qword ptr [rbp - 40], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000A7F; call a64_emit32    # cmp x19, #2
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x39400FE0; call a64_emit32    # ldrb w0, [sp, #3] (Day)
    call a64_emit_b_ph; mov qword ptr [rbp - 48], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF1000E7F; call a64_emit32    # cmp x19, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x394013E0; call a64_emit32    # ldrb w0, [sp, #4] (Hour)
    call a64_emit_b_ph; mov qword ptr [rbp - 56], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0xF100127F; call a64_emit32    # cmp x19, #4
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x394017E0; call a64_emit32    # ldrb w0, [sp, #5] (Minute)
    call a64_emit_b_ph; mov qword ptr [rbp - 64], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    mov edi, 0x39401BE0; call a64_emit32    # ldrb w0, [sp, #6] (Second)
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax

    # .Lzero:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 40]; call a64_patch_b26
    mov edi, dword ptr [rbp - 48]; call a64_patch_b26
    mov edi, dword ptr [rbp - 56]; call a64_patch_b26
    mov edi, dword ptr [rbp - 64]; call a64_patch_b26
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0x910083FF; call a64_emit32    # add sp, sp, #32
    mov edi, 0xA94153F3; call a64_emit32    # ldp x19, x20, [sp, #16]
    mov edi, 0xA8C27BFD; call a64_emit32    # ldp x29, x30, [sp], #32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_fs_rw_helper(): __rt_uefi_fs_rw(x0=path, x1=arg1, x2=arg2, x3=op)
#   0=writeFile, 1=removeFile, 2=mkdir, 3=listDir, 4=readFileBytes, 5=writeFileBytes
a64_emit_uefi_fs_rw_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 320
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_FS_RW * 8], rax

    # Save x19..x30 (96B) + reserve 2112B stack:
    # [0..15]=GUID, [16]=outPtr, [24]=ioSize, [64..575]=path16, [576..1599]=infoBuf, [1600..2111]=utf8Buf
    mov edi, 0xA9BA7BFD; call a64_emit32    # stp x29, x30, [sp, #-96]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xA9046BF9; call a64_emit32    # stp x25, x26, [sp, #64]
    mov edi, 0xA90573FB; call a64_emit32    # stp x27, x28, [sp, #80]
    mov edi, 0xD12103FF; call a64_emit32    # sub sp, sp, #2112

    mov edi, 0xAA0003F3; call a64_emit32    # x19 = path
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = arg1
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = arg2
    mov edi, 0xAA0303F6; call a64_emit32    # x22 = op

    # For op == 3 (listDir), free/zero out_vec upfront
    mov edi, 0xF1000EDF; call a64_emit32    # cmp x22, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_vec)
    mov edi, HELPER_VEC_FREE; xor esi, esi; call a64_emit_bl_helper
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # Load ImageHandle (x26) & BootServices (x23)
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF940011A; call a64_emit32    # ldr x26, [x8, #0] (ImageHandle)
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 9;  call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 24], rax

    # HandleProtocol(ImageHandle, LOADED_IMAGE_GUID, &li)
    mov rdi, 0x11D295625B1B31A1
    mov rsi, 0x3B7269C9A0003F8E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16]
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26 (ImageHandle)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&guid)
    mov edi, 0x910043E2; call a64_emit32    # add x2, sp, #16 (&li)
    mov edi, 0xF9404EE8; call a64_emit32    # ldr x8, [x23, #0x98] (HandleProtocol)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 32], rax
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (li)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax
    mov edi, 0xF9400D3A; call a64_emit32    # ldr x26, [x9, #0x18] (DeviceHandle)
    mov edi, 26; call a64_emit_cbz_ph; mov qword ptr [rbp - 48], rax

    # HandleProtocol(DeviceHandle, SFS_GUID, &sfs)
    mov rdi, 0x11D26459964E5B22
    mov rsi, 0x3B7269C9A000398E
    call a64_emit_uefi_guid_sp
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1A03E0; call a64_emit32    # mov x0, x26 (DeviceHandle)
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0x910043E2; call a64_emit32
    mov edi, 0xF9404EE8; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (sfs)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax

    # sfs->OpenVolume(sfs, &root)
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA0903E0; call a64_emit32    # mov x0, x9 (sfs)
    mov edi, 0x910043E1; call a64_emit32    # add x1, sp, #16 (&root)
    mov edi, 0xF9400528; call a64_emit32    # ldr x8, [x9, #8] (OpenVolume)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 72], rax
    mov edi, 0xF9400BF8; call a64_emit32    # ldr x24, [sp, #16] (root)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 80], rax

    # Convert path (x19) to UTF-16LE at [sp+64..574], '/' -> '\'
    mov edi, 0xAA1303EB; call a64_emit32    # mov x11, x19
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64 (dst)
    mov edi, 0x9108FBEA; call a64_emit32    # add x10, sp, #574 (limit)
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs done
    mov edi, 0x7100BD9F; call a64_emit32    # cmp w12, #47 ('/')
    mov edi, 1; call a64_emit_bcond_ph; mov r15, rax
    mov edi, 0x52800B8C; call a64_emit32    # mov w12, #92 ('\')
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]

    # Dispatch op (x22): 1=removeFile, 2=mkdir, 3=listDir, 4=readFileBytes, 0/5=write
    mov edi, 0xF10006DF; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov qword ptr [rbp - 88], rax
    mov edi, 0xF1000ADF; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov qword ptr [rbp - 96], rax
    mov edi, 0xF1000EDF; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov qword ptr [rbp - 104], rax
    mov edi, 0xF10012DF; call a64_emit32; xor edi, edi; call a64_emit_bcond_ph; mov qword ptr [rbp - 112], rax

    # --- op 0 (writeFile) & op 5 (writeFileBytes) ---
    mov edi, 0xF10002DF; call a64_emit32    # cmp x22, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    # Measure cstr_len(x20) -> x21
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, 0xAA1403EB; call a64_emit32    # mov x11, x20
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3869696A; call a64_emit32    # ldrb w10, [x11, x9]
    mov edi, 10; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA0903F5; call a64_emit32    # mov x21, x9
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    # Try Open(READ|WRITE) + Delete existing file for clean truncate
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32    # x0 = root
    mov edi, 0x910043E1; call a64_emit32    # x1 = &file
    mov edi, 0x910103E2; call a64_emit32    # x2 = path16
    mov edi, 0xD2800063; call a64_emit32    # x3 = 3 (READ|WRITE)
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
    mov edi, 0xF9400708; call a64_emit32    # ldr x8, [x24, #8] (Open)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    xor edi, edi; call a64_emit_cbnz_ph; mov r12, rax
    mov edi, 0xF9400BE0; call a64_emit32    # ldr x0, [sp, #16] (file)
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xF9400C08; call a64_emit32    # ldr x8, [x0, #0x18] (Delete)
    mov edi, 0xD63F0100; call a64_emit32    # blr x8
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    # Open(CREATE|WRITE|READ, 0)
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32    # x0 = root
    mov edi, 0x910043E1; call a64_emit32    # x1 = &file
    mov edi, 0x910103E2; call a64_emit32    # x2 = path16
    mov edi, 3; movabs rsi, 0x8000000000000003; call a64_mov_imm64
    mov edi, 0xD2800004; call a64_emit32    # x4 = 0
    mov edi, 0xF9400708; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 120], rax # close_root_fail
    mov edi, 0xF9400BF9; call a64_emit32    # ldr x25, [sp, #16] (file)
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 128], rax
    mov edi, 0xF9000FF5; call a64_emit32    # str x21, [sp, #24] (ioSize = len)
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1903E0; call a64_emit32    # x0 = file
    mov edi, 0x910063E1; call a64_emit32    # x1 = &ioSize
    mov edi, 0xAA1403E2; call a64_emit32    # x2 = data ptr
    mov edi, 0xF9401728; call a64_emit32    # ldr x8, [x25, #0x28] (Write)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 136], rax # close_both_fail
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9402B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32 # Flush
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32 # Close file
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32 # Close root
    mov edi, 0xF9400FE0; call a64_emit32    # ldr x0, [sp, #24] (bytes written)
    mov edi, 0xF10002DF; call a64_emit32    # cmp x22, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1 (writeFile -> true)
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    call a64_emit_b_ph; mov qword ptr [rbp - 144], rax

    # --- op 1: removeFile ---
    mov edi, dword ptr [rbp - 88]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910043E1; call a64_emit32
    mov edi, 0x910103E2; call a64_emit32
    mov edi, 0xD2800063; call a64_emit32    # READ|WRITE
    mov edi, 0xD2800004; call a64_emit32
    mov edi, 0xF9400708; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 152], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 160], rax
    mov edi, 0xAA1903E0; call a64_emit32
    mov edi, 0xF9400F28; call a64_emit32    # ldr x8, [x25, #0x18] (Delete)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA0003FA; call a64_emit32    # mov x26, x0 (status)
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xF100035F; call a64_emit32    # cmp x26, #0
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 168], rax

    # --- op 2: mkdir ---
    mov edi, dword ptr [rbp - 96]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910043E1; call a64_emit32
    mov edi, 0x910103E2; call a64_emit32
    mov edi, 3; movabs rsi, 0x8000000000000003; call a64_mov_imm64
    mov edi, 0xD2800204; call a64_emit32    # mov x4, #0x10 (EFI_FILE_DIRECTORY)
    mov edi, 0xF9400708; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 176], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 184], rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xD2800020; call a64_emit32    # mov x0, #1
    call a64_emit_b_ph; mov qword ptr [rbp - 192], rax

    # --- op 4: readFileBytes ---
    mov edi, dword ptr [rbp - 112]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910043E1; call a64_emit32
    mov edi, 0x910103E2; call a64_emit32
    mov edi, 0xD2800023; call a64_emit32    # READ
    mov edi, 0xD2800004; call a64_emit32
    mov edi, 0xF9400708; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 200], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 208], rax
    mov edi, 0xF9000FF5; call a64_emit32    # str x21, [sp, #24] (cap)
    mov edi, 21; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0xAA1903E0; call a64_emit32
    mov edi, 0x910063E1; call a64_emit32
    mov edi, 0xAA1403E2; call a64_emit32    # x2 = buf ptr
    mov edi, 0xF9401328; call a64_emit32    # ldr x8, [x25, #0x20] (Read)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 216], rax # close_both_fail
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xF9400FE0; call a64_emit32    # ldr x0, [sp, #24] (bytes read)
    call a64_emit_b_ph; mov qword ptr [rbp - 224], rax

    # --- op 3: listDir ---
    mov edi, dword ptr [rbp - 104]; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1803F9; call a64_emit32    # mov x25, x24 (dir = root)
    mov edi, 0x794083EB; call a64_emit32    # ldrh w11, [sp, #64]
    mov edi, 11; call a64_emit_cbz_ph; mov r12, rax
    mov edi, 0x7101717F; call a64_emit32    # cmp w11, #92 ('\')
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x794087EC; call a64_emit32    # ldrh w12, [sp, #66]
    mov edi, 12; call a64_emit_cbz_ph; mov r14, rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9000BFF; call a64_emit32
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0x910043E1; call a64_emit32
    mov edi, 0x910103E2; call a64_emit32
    mov edi, 0xD2800023; call a64_emit32    # READ
    mov edi, 0xD2800004; call a64_emit32
    mov edi, 0xF9400708; call a64_emit32
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 232], rax
    mov edi, 0xF9400BF9; call a64_emit32
    mov edi, 25; call a64_emit_cbz_ph; mov qword ptr [rbp - 240], rax
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    # dir->SetPosition(dir, 0)
    mov edi, 0xAA1903E0; call a64_emit32
    mov edi, 0xD2800001; call a64_emit32
    mov edi, 0xF9401F28; call a64_emit32    # ldr x8, [x25, #0x38] (SetPosition)
    mov edi, 0xD63F0100; call a64_emit32
    # Read loop
    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0xD2808009; call a64_emit32    # mov x9, #1024
    mov edi, 0xF9000FE9; call a64_emit32    # str x9, [sp, #24]
    mov edi, 0xAA1903E0; call a64_emit32    # x0 = dir
    mov edi, 0x910063E1; call a64_emit32    # x1 = &ioSize
    mov edi, 0x910903E2; call a64_emit32    # x2 = &infoBuf (sp+576)
    mov edi, 0xF9401328; call a64_emit32    # ldr x8, [x25, #0x20] (Read)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 248], rax
    mov edi, 0xF9400FE9; call a64_emit32    # ldr x9, [sp, #24] (ioSize)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 256], rax
    # Check FileName at sp + 656 (576 + 0x50)
    mov edi, 0x910A43E9; call a64_emit32    # add x9, sp, #656
    mov edi, 0x7940012B; call a64_emit32    # ldrh w11, [x9, #0]
    mov edi, 11; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19
    mov edi, 0x7100B97F; call a64_emit32    # cmp w11, #'.'
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0x7940052C; call a64_emit32    # ldrh w12, [x9, #2]
    mov edi, 12; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19 # skip "."
    mov edi, 0x7100B99F; call a64_emit32    # cmp w12, #'.'
    mov edi, 1; call a64_emit_bcond_ph; mov r13, rax
    mov edi, 0x7940092C; call a64_emit32    # ldrh w12, [x9, #4]
    mov edi, 12; call a64_emit_cbz_ph; mov edi, eax; mov esi, ebx; call a64_patch_b19 # skip ".."
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r12d; call a64_patch_b19
    mov edi, r13d; call a64_patch_b19
    # Decode UTF-16LE [x9] -> UTF-8 at [sp+1600..2106]
    mov edi, 0x911903ED; call a64_emit32    # add x13, sp, #1600 (dst)
    mov edi, 0x9120EBEE; call a64_emit32    # add x14, sp, #2106 (limit)
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x7840252A; call a64_emit32    # ldrh w10, [x9], #2
    mov edi, 10; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0E01BF; call a64_emit32    # cmp x13, x14
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax # b.hs end_dec
    mov edi, 0x7102015F; call a64_emit32    # cmp w10, #0x80
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs u2
    mov edi, 0x380015AA; call a64_emit32    # strb w10, [x13], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # u2:
    mov edi, 0x7120015F; call a64_emit32    # cmp w10, #0x800
    mov edi, 2; call a64_emit_bcond_ph; mov r15, rax # b.hs u3
    mov edi, 0x53067D4B; call a64_emit32    # lsr w11, w10, #6
    mov edi, 0x321A056B; call a64_emit32    # orr w11, w11, #0xC0
    mov edi, 0x380015AB; call a64_emit32    # strb w11, [x13], #1
    mov edi, 0x1200154C; call a64_emit32    # and w12, w10, #0x3F
    mov edi, 0x3219018C; call a64_emit32    # orr w12, w12, #0x80
    mov edi, 0x380015AC; call a64_emit32    # strb w12, [x13], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov edi, r15d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19 # u3:
    mov edi, 0x530C7D4B; call a64_emit32    # lsr w11, w10, #12
    mov edi, 0x321B096B; call a64_emit32    # orr w11, w11, #0xE0
    mov edi, 0x380015AB; call a64_emit32    # strb w11, [x13], #1
    mov edi, 0x53067D4B; call a64_emit32    # lsr w11, w10, #6
    mov edi, 0x1200156B; call a64_emit32    # and w11, w11, #0x3F
    mov edi, 0x3219016B; call a64_emit32    # orr w11, w11, #0x80
    mov edi, 0x380015AB; call a64_emit32    # strb w11, [x13], #1
    mov edi, 0x1200154C; call a64_emit32    # and w12, w10, #0x3F
    mov edi, 0x3219018C; call a64_emit32    # orr w12, w12, #0x80
    mov edi, 0x380015AC; call a64_emit32    # strb w12, [x13], #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x390001BF; call a64_emit32    # strb wzr, [x13]
    # Allocate in string arena & push onto out_vec
    mov edi, 0x911903EB; call a64_emit32    # add x11, sp, #1600
    mov edi, 0xCB0B01BA; call a64_emit32    # sub x26, x13, x11 (len)
    mov edi, 0x91000740; call a64_emit32    # add x0, x26, #1
    mov edi, HELPER_STR_ALLOC; xor esi, esi; call a64_emit_bl_helper
    mov edi, 0xAA0003FB; call a64_emit32    # mov x27, x0 (str ptr)
    mov edi, 0x911903E1; call a64_emit32    # add x1, sp, #1600 (src)
    mov edi, 0x91000742; call a64_emit32    # add x2, x26, #1 (copy len)
    call a64_emit_memcpy_x0_x1_x2
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_vec)
    mov edi, 0xAA1B03E1; call a64_emit32    # mov x1, x27 (str ptr)
    mov edi, 0xD2800102; call a64_emit32    # mov x2, #8
    mov edi, HELPER_VEC_PUSH; xor esi, esi; call a64_emit_bl_helper
    call a64_emit_b_ph; mov edi, eax; mov esi, ebx; call a64_patch_b26
    # listDir done
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 248]; call a64_patch_b19
    mov edi, dword ptr [rbp - 256]; call a64_patch_b19
    mov edi, 0xEB18033F; call a64_emit32    # cmp x25, x24
    xor edi, edi; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xAA1403E0; call a64_emit32    # return &out_vec
    call a64_emit_b_ph; mov qword ptr [rbp - 264], rax

    # .Lclose_both_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 136]; call a64_patch_b19
    mov edi, dword ptr [rbp - 216]; call a64_patch_b19
    mov edi, 0xAA1903E0; call a64_emit32; mov edi, 0xF9400B28; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32
    # .Lclose_root_fail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 120]; call a64_patch_b19
    mov edi, dword ptr [rbp - 128]; call a64_patch_b19
    mov edi, dword ptr [rbp - 152]; call a64_patch_b19
    mov edi, dword ptr [rbp - 160]; call a64_patch_b19
    mov edi, dword ptr [rbp - 176]; call a64_patch_b19
    mov edi, dword ptr [rbp - 184]; call a64_patch_b19
    mov edi, dword ptr [rbp - 200]; call a64_patch_b19
    mov edi, dword ptr [rbp - 208]; call a64_patch_b19
    mov edi, dword ptr [rbp - 232]; call a64_patch_b19
    mov edi, dword ptr [rbp - 240]; call a64_patch_b19
    mov edi, 0xAA1803E0; call a64_emit32; mov edi, 0xF9400B08; call a64_emit32; mov edi, 0xD63F0100; call a64_emit32

    # .Lfail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 32]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b19
    mov edi, dword ptr [rbp - 80]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0 (false)
    mov edi, 0xF1000EDF; call a64_emit32    # cmp x22, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_vec)
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF10012DF; call a64_emit32    # cmp x22, #4
    mov edi, 3; call a64_emit_bcond_ph; mov r14, rax # b.lo done
    mov edi, 0x92800000; call a64_emit32    # mov x0, #-1

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b26
    mov edi, r14d; call a64_patch_b19
    mov edi, dword ptr [rbp - 144]; call a64_patch_b26
    mov edi, dword ptr [rbp - 168]; call a64_patch_b26
    mov edi, dword ptr [rbp - 192]; call a64_patch_b26
    mov edi, dword ptr [rbp - 224]; call a64_patch_b26
    mov edi, dword ptr [rbp - 264]; call a64_patch_b26
    mov edi, 0x912103FF; call a64_emit32    # add sp, sp, #2112
    mov edi, 0xA94573FB; call a64_emit32
    mov edi, 0xA9446BF9; call a64_emit32
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C67BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret

# a64_emit_uefi_var_helper(): __rt_uefi_var(x0=name, x1=arg1, x2=op)
#   0=getVar, 1=setVar, 2=deleteVar, 3=secureBoot
a64_emit_uefi_var_helper:
    push rbp
    mov rbp, rsp
    sub rsp, 192
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov rax, qword ptr [rip + g_code_len]
    lea rcx, [rip + g_helper_offs]
    mov qword ptr [rcx + HELPER_UEFI_VAR * 8], rax

    # Save x19..x24, x29, x30 (64B) + reserve 576B stack:
    # [0..15]=GUID, [16]=dataSize, [24]=poolBuf/sbVal, [32..55]=L"SecureBoot", [64..575]=name16
    mov edi, 0xA9BC7BFD; call a64_emit32    # stp x29, x30, [sp, #-64]!
    mov edi, 0xA90153F3; call a64_emit32    # stp x19, x20, [sp, #16]
    mov edi, 0xA9025BF5; call a64_emit32    # stp x21, x22, [sp, #32]
    mov edi, 0xA90363F7; call a64_emit32    # stp x23, x24, [sp, #48]
    mov edi, 0xD10903FF; call a64_emit32    # sub sp, sp, #576

    mov edi, 0xAA0003F3; call a64_emit32    # x19 = name
    mov edi, 0xAA0103F4; call a64_emit32    # x20 = arg1
    mov edi, 0xAA0203F5; call a64_emit32    # x21 = op

    mov rbx, qword ptr [rip + g_code_len]
    mov edi, 0x90000008; call a64_emit32    # adrp x8, data_page
    mov edi, ebx; mov esi, PATCH_DATA; xor edx, edx; xor ecx, ecx; call patch_add
    mov edi, 0xF9400509; call a64_emit32    # ldr x9, [x8, #8] (SystemTable)
    mov edi, 9; call a64_emit_cbz_ph; mov qword ptr [rbp - 8], rax
    mov edi, 0xF9402D36; call a64_emit32    # ldr x22, [x9, #0x58] (RuntimeServices)
    mov edi, 0xF9403137; call a64_emit32    # ldr x23, [x9, #0x60] (BootServices)
    mov edi, 22; call a64_emit_cbz_ph; mov qword ptr [rbp - 16], rax

    # op == 3: secureBoot()
    mov edi, 0xF1000EBF; call a64_emit32    # cmp x21, #3
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov rdi, 0x11D293CA8BE4DF61             # EFI_GLOBAL_VARIABLE_GUID
    mov rsi, 0x8C2B0398E0000DAA
    call a64_emit_uefi_guid_sp
    mov edi, 9; movabs rsi, 0x0075006300650053; call a64_mov_imm64 # "Secu"
    mov edi, 0xF90013E9; call a64_emit32    # str x9, [sp, #32]
    mov edi, 9; movabs rsi, 0x006F004200650072; call a64_mov_imm64 # "reBo"
    mov edi, 0xF90017E9; call a64_emit32    # str x9, [sp, #40]
    mov edi, 9; movabs rsi, 0x000000000074006F; call a64_mov_imm64 # "ot\0\0"
    mov edi, 0xF9001BE9; call a64_emit32    # str x9, [sp, #48]
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000BE9; call a64_emit32    # str x9, [sp, #16] (dataSize=1)
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24] (sbVal=0)
    mov edi, 0x910083E0; call a64_emit32    # add x0, sp, #32 (L"SecureBoot")
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&EFI_GLOBAL_VARIABLE_GUID)
    mov edi, 0xD2800002; call a64_emit32    # mov x2, #0
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16 (&dataSize)
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24 (&sbVal)
    mov edi, 0xF94026C8; call a64_emit32    # ldr x8, [x22, #0x48] (GetVariable)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 24], rax
    mov edi, 0x394063E9; call a64_emit32    # ldrb w9, [sp, #24]
    mov edi, 0x7100053F; call a64_emit32    # cmp w9, #1
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 32], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # Convert name (x19) to UTF-16LE at [sp+64..574] & put LUMA_VAR_GUID at [sp+0..15]
    mov rdi, 0x464955454C756D61
    mov rsi, 0x3156414D554C108A
    call a64_emit_uefi_guid_sp
    mov edi, 0xAA1303EB; call a64_emit32    # mov x11, x19
    mov edi, 0x910103E9; call a64_emit32    # add x9, sp, #64
    mov edi, 0x9108FBEA; call a64_emit32    # add x10, sp, #574
    mov r12, qword ptr [rip + g_code_len]
    mov edi, 0x3840156C; call a64_emit32    # ldrb w12, [x11], #1
    mov edi, 12; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0xEB0A013F; call a64_emit32    # cmp x9, x10
    mov edi, 2; call a64_emit_bcond_ph; mov r14, rax
    mov edi, 0x7800252C; call a64_emit32    # strh w12, [x9], #2
    call a64_emit_b_ph; mov edi, eax; mov esi, r12d; call a64_patch_b26
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0x7900013F; call a64_emit32    # strh wzr, [x9]

    # op == 0: getVar
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 23; call a64_emit_cbz_ph; mov qword ptr [rbp - 40], rax # need BootServices
    mov edi, 0xF9000BFF; call a64_emit32    # str xzr, [sp, #16] (dataSize=0)
    mov edi, 0x910103E0; call a64_emit32    # add x0, sp, #64 (name16)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&LUMA_GUID)
    mov edi, 0xD2800002; call a64_emit32    # x2 = NULL
    mov edi, 0x910043E3; call a64_emit32    # add x3, sp, #16 (&dataSize)
    mov edi, 0xD2800004; call a64_emit32    # x4 = NULL
    mov edi, 0xF94026C8; call a64_emit32    # ldr x8, [x22, #0x48] (GetVariable)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 9; movabs rsi, 0x8000000000000005; call a64_mov_imm64 # EFI_BUFFER_TOO_SMALL
    mov edi, 0xEB09001F; call a64_emit32    # cmp x0, x9
    mov edi, 1; call a64_emit_bcond_ph; mov qword ptr [rbp - 48], rax
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xF9400BF8; call a64_emit32    # ldr x24, [sp, #16] (dataSize)
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24] (poolBuf=0)
    mov edi, 0xD2800040; call a64_emit32    # mov x0, #2 (EfiLoaderData)
    mov edi, 0x91000701; call a64_emit32    # add x1, x24, #1
    mov edi, 0x910063E2; call a64_emit32    # add x2, sp, #24 (&poolBuf)
    mov edi, 0xF94022E8; call a64_emit32    # ldr x8, [x23, #0x40] (AllocatePool)
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbnz_ph; mov qword ptr [rbp - 56], rax
    mov edi, 0xF9400FF8; call a64_emit32    # ldr x24, [sp, #24] (poolBuf)
    mov edi, 24; call a64_emit_cbz_ph; mov qword ptr [rbp - 64], rax
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16] (dataSize)
    mov edi, 9; call a64_emit_cbz_ph; mov r13, rax
    mov edi, 0x910103E0; call a64_emit32
    mov edi, 0x910003E1; call a64_emit32
    mov edi, 0xD2800002; call a64_emit32
    mov edi, 0x910043E3; call a64_emit32
    mov edi, 0xAA1803E4; call a64_emit32    # mov x4, x24 (poolBuf)
    mov edi, 0xF94026C8; call a64_emit32    # GetVariable
    mov edi, 0xD63F0100; call a64_emit32
    xor edi, edi; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0xAA1803E0; call a64_emit32
    mov edi, 0xF94026E8; call a64_emit32    # FreePool
    mov edi, 0xD63F0100; call a64_emit32
    call a64_emit_b_ph; mov qword ptr [rbp - 72], rax # b fail
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b19
    mov edi, r14d; call a64_patch_b19
    mov edi, 0xF9400BE9; call a64_emit32    # ldr x9, [sp, #16]
    mov edi, 0x38296B1F; call a64_emit32    # strb wzr, [x24, x9]
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0xF9000289; call a64_emit32    # str x9, [x20, #0]
    mov edi, 0xF9000698; call a64_emit32    # str x24, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # mov x0, x20 (&out_opt)
    call a64_emit_b_ph; mov qword ptr [rbp - 80], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 1: setVar
    mov edi, 0xF10006BF; call a64_emit32    # cmp x21, #1
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xD2800009; call a64_emit32    # mov x9, #0
    mov edi, 0xAA1403EB; call a64_emit32    # mov x11, x20 (val)
    mov r13, qword ptr [rip + g_code_len]
    mov edi, 0x3869696A; call a64_emit32    # ldrb w10, [x11, x9]
    mov edi, 10; call a64_emit_cbz_ph; mov r14, rax
    mov edi, 0x91000529; call a64_emit32    # add x9, x9, #1
    call a64_emit_b_ph; mov edi, eax; mov esi, r13d; call a64_patch_b26
    mov edi, r14d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xAA1403E4; call a64_emit32    # mov x4, x20 (Data)
    mov edi, 0xF9000FFF; call a64_emit32    # str xzr, [sp, #24] (1B NUL fallback for "")
    mov edi, 9; call a64_emit_cbnz_ph; mov r13, rax
    mov edi, 0xD2800029; call a64_emit32    # mov x9, #1
    mov edi, 0x910063E4; call a64_emit32    # add x4, sp, #24
    mov edi, r13d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0x910103E0; call a64_emit32    # add x0, sp, #64 (name16)
    mov edi, 0x910003E1; call a64_emit32    # mov x1, sp (&LUMA_GUID)
    mov edi, 0xD28000E2; call a64_emit32    # mov x2, #7 (NV|BS|RT)
    mov edi, 0xAA0903E3; call a64_emit32    # mov x3, x9 (DataSize)
    mov edi, 0xF9402EC8; call a64_emit32    # ldr x8, [x22, #0x58] (SetVariable)
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 88], rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19

    # op == 2: deleteVar
    mov edi, 0x910103E0; call a64_emit32    # name16
    mov edi, 0x910003E1; call a64_emit32    # &LUMA_GUID
    mov edi, 0xD2800002; call a64_emit32    # Attributes=0
    mov edi, 0xD2800003; call a64_emit32    # DataSize=0
    mov edi, 0xD2800004; call a64_emit32    # Data=NULL
    mov edi, 0xF9402EC8; call a64_emit32    # SetVariable
    mov edi, 0xD63F0100; call a64_emit32
    mov edi, 0xF100001F; call a64_emit32
    mov edi, 0x9A9F17E0; call a64_emit32    # cset x0, eq
    call a64_emit_b_ph; mov qword ptr [rbp - 96], rax

    # .Lfail:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, dword ptr [rbp - 8];  call a64_patch_b19
    mov edi, dword ptr [rbp - 16]; call a64_patch_b19
    mov edi, dword ptr [rbp - 24]; call a64_patch_b19
    mov edi, dword ptr [rbp - 40]; call a64_patch_b19
    mov edi, dword ptr [rbp - 48]; call a64_patch_b19
    mov edi, dword ptr [rbp - 56]; call a64_patch_b19
    mov edi, dword ptr [rbp - 64]; call a64_patch_b19
    mov edi, dword ptr [rbp - 72]; call a64_patch_b26
    mov edi, 0xF10002BF; call a64_emit32    # cmp x21, #0
    mov edi, 1; call a64_emit_bcond_ph; mov r12, rax
    mov edi, 0xF900029F; call a64_emit32    # str xzr, [x20, #0]
    mov edi, 0xF900069F; call a64_emit32    # str xzr, [x20, #8]
    mov edi, 0xAA1403E0; call a64_emit32    # return &out_opt
    call a64_emit_b_ph; mov r13, rax
    mov edi, r12d; mov rsi, qword ptr [rip + g_code_len]; call a64_patch_b19
    mov edi, 0xD2800000; call a64_emit32    # mov x0, #0

    # .Ldone:
    mov rsi, qword ptr [rip + g_code_len]
    mov edi, r13d; call a64_patch_b26
    mov edi, dword ptr [rbp - 32]; call a64_patch_b26
    mov edi, dword ptr [rbp - 80]; call a64_patch_b26
    mov edi, dword ptr [rbp - 88]; call a64_patch_b26
    mov edi, dword ptr [rbp - 96]; call a64_patch_b26
    mov edi, 0x910903FF; call a64_emit32    # add sp, sp, #576
    mov edi, 0xA94363F7; call a64_emit32
    mov edi, 0xA9425BF5; call a64_emit32
    mov edi, 0xA94153F3; call a64_emit32
    mov edi, 0xA8C47BFD; call a64_emit32
    mov edi, 0xD65F03C0; call a64_emit32    # ret

    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    leave
    ret
# application. Apply SO_NOSIGPIPE to each connected descriptor in x0.
a64_emit_no_sigpipe:
    cmp qword ptr [rip + g_target], TARGET_MACOS_ARM64
    je 2f
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 1f
2:  mov edi, 0xA9BF7FE0; call a64_emit32    # stp x0, xzr, [sp, #-16]!
    mov edi, 0x52800029; call a64_emit32    # mov w9, #1
    mov edi, 0xB9000BE9; call a64_emit32    # str w9, [sp, #8]
    mov edi, 1; mov esi, 0xFFFF; call a64_mov_imm64
    mov esi, 0x1022
    cmp qword ptr [rip + g_target], TARGET_FREEBSD_ARM64
    jne 3f
    mov esi, 0x800                          # FreeBSD SO_NOSIGPIPE
3:  mov edi, 2; call a64_mov_imm64
    mov edi, 0x910023E3; call a64_emit32    # add x3, sp, #8
    mov edi, 0xD2800084; call a64_emit32    # mov x4, #4
    mov edi, 208; mov esi, 105; call a64_emit_syscall_checked
    mov edi, 0xA8C17FE0; call a64_emit32    # ldp x0, xzr, [sp], #16
1:  ret

# a64_emit_net_helpers(): emits strEq and POSIX TCP/UDP network helpers on demand
a64_emit_net_helpers:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, qword ptr [rip + g_used_helpers]
    lea r12, [rip + g_helper_offs]

